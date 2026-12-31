;; Keywords: sound backend pulse jack io input output stream alsa shared winmm os
;; Sound backend facade for ALSA, PulseAudio, JACK, WinMM, and shared backend selection.
;; References:
;; - core.os.sound
;; - core.os
module core.os.sound.backend(init, shutdown, play, play_group, play_spatial, stop, stop_all, is_playing, set_master_volume, get_master_volume, get_backend_name, available_backends, is_ready, set_fx_enabled, fx_enabled, set_fx_param, get_fx_param, reset_fx, fx_preset)
use core
use core.math (abs)
use core.os
use core.os.thread
use core.os.time
use core.str
use core.common as common
use core.os.sound.diag as sound_debug
use core.os.sound.backend.io (
   create as audio_create, connect, connect_backend, disconnect, get_output_device_count, get_output_device, get_default_output_device_index,
   outstream_create, outstream_open, outstream_start, outstream_write_frames as audio_write_frames, outstream_underruns, outstream_destroy,
   FORMAT_S16LE, FORMAT_FLOAT32LE, get_backend_name as io_backend_name,
)

use core.os.sound.backend.alsa as alsa
use core.os.sound.backend.jack as jack
use core.os.sound.backend.pipewire as pipewire
use core.os.sound.backend.pulse as pulse
use core.os.sound.backend.winmm as winmm
use core.os.sound.backend.coreaudio as coreaudio
use core.os.sound.backend.wasapi as wasapi
use core.os.sound.mixer as mixer
use core.os.sound.buses as buses

mut any _ctx = 0
mut any _stream = 0
mut str _active_backend_name = "none"
mut _running = false
mut _thread = 0
mut _mtx = 0
mut _active_sounds = []
mut _master_vol = 1.0
mut _master_vol_initialized = false
mut _debug_mix = -1
mut _async_mode = -1
mut _period_frames = 0
mut _out_rate = 0
mut _out_format = FORMAT_S16LE
mut _prime_periods = -1
mut _idle_sleep_ms = 0
mut _next_inst_id = 1
mut int _fade_frames_done = 0
mut int _fade_frames_total = 0

;; Stall gate: when the device keeps running dry (DRY_LIMIT times within a
;; second, as while a scene loads), stay quiet until writes have been on
;; time for a while, then fade back in, rather than stuttering. A lone dry
;; period passes: the backend already decays and ramps across the gap, and
;; muting for it swallowed half a second of shots and impacts.
def int DRY_LIMIT = 4
mut int _dry_count = 0
mut int _dry_window = 0
mut int _seen_underruns = 0
mut int _quiet_frames = 0

fn _is_debug() bool { sound_debug.enabled() }

fn _ensure_master_volume() any {
   if !_master_vol_initialized {
      _master_vol = 1.0
      _master_vol_initialized = true
   }
}

fn _is_mix_debug() bool {
   _debug_mix = common.cached_env_present(_debug_mix, "NY_AUDIO_DEBUG_MIX")
   _debug_mix == 1
}

fn _env_lower(str name) str {
   def v = common.env_lower(name)
   v ? to_str(v) : ""
}

fn _is_async_mode() bool {
   if _async_mode == -1 {
      def v = _env_lower("NY_AUDIO_ASYNC")
      if v.len == 0 {
         if eq(_active_backend_name, "pulse") { _async_mode = 0 } else { _async_mode = 1 }
      } else {
         match v {
            "0", "false", "off", "no" -> { _async_mode = 0 }
            _ -> { _async_mode = 1 }
         }
      }
   }
   _async_mode == 1
}

fn _get_period_frames() int {
   if _period_frames > 0 { return _period_frames }
   mut pf = 512
   if _ctx && eq(io_backend_name(_ctx), "jack") { pf = 128 }
   pf = common.env_int_clamped("NY_AUDIO_PERIOD_FRAMES", pf, 64, 4096)
   _period_frames = pf
   _period_frames
}

fn _get_output_rate() int {
   if _out_rate > 0 { return _out_rate }
   mut r = 48000
   mut v = common.env_trim("NY_AUDIO_SAMPLE_RATE")
   if !v { v = "" }
   if v.len == 0 { v = common.env_trim("NY_AUDIO_RATE") }
   if !v { v = "" }
   if v.len > 0 {
      def n = atoi(v)
      if n >= 8000 && n <= 192000 { r = n }
   }
   _out_rate = r
   _out_rate
}

fn _get_output_format_pref() int {
   def s = _env_lower("NY_AUDIO_FORMAT")
   match s {
      "", "s16", "s16le", "int16" -> FORMAT_S16LE
      "f32", "float32", "float32le" -> FORMAT_FLOAT32LE
      _ -> FORMAT_S16LE
   }
}

fn _frame_bytes() int {
   if _out_format == FORMAT_FLOAT32LE { return 8 }
   4
}

fn _get_prime_periods() int {
   if _prime_periods >= 0 { return _prime_periods }
   _prime_periods = common.env_int_clamped("NY_AUDIO_PRIME_PERIODS", 6, 0, 8)
   _prime_periods
}

fn _get_idle_sleep_ms() int {
   if _idle_sleep_ms > 0 { return _idle_sleep_ms }
   _idle_sleep_ms = common.env_int_clamped("NY_AUDIO_IDLE_SLEEP_MS", 2, 1, 50)
   _idle_sleep_ms
}

fn _prime_stream() any {
   def primes = _get_prime_periods()
   if primes <= 0 { return nil }
   def period_frames = _get_period_frames()
   def buf_size = period_frames * _frame_bytes()
   def mix_buf = malloc(buf_size)
   if !mix_buf { return nil }
   memset(mix_buf, 0, buf_size)
   mut i = 0
   while i < primes {
      if !outstream_write_frames(_stream, mix_buf, period_frames) { break }
      i += 1
   }
   free(mix_buf)
}

fn _start_mixer_thread() bool {
   if _thread { return true }
   ;; WASAPI is opened on this control thread. Its COM interfaces and
   ;; CoUninitialize must remain on the owning apartment. The DAW has a
   ;; separate device worker which opens and closes its own WASAPI stream.
   if _active_backend_name=="wasapi" { return false }
   def period_frames = _get_period_frames()
   def mix_buf = malloc(period_frames * _frame_bytes())
   if !mix_buf { return false }
   if _mtx == 0 {
      _mtx = mutex_new()
      if !_mtx {
         free(mix_buf)
         return false
      }
      _active_sounds = []
   }
   _fade_frames_done = 0
   _fade_frames_total = (_get_output_rate() * 250) / 1000
   _seen_underruns = _stream ? outstream_underruns(_stream) : 0
   _quiet_frames = 0
   _running = true
   _thread = thread_spawn(_audio_thread, mix_buf)
   if !_thread {
      _running = false
      free(mix_buf)
      if _mtx { mutex_free(_mtx) _mtx = 0 }
      _active_sounds = []
      return false
   }
   true
}

fn _cleanup_partial() any {
   _running = false
   if _thread { thread_join(_thread) _thread = 0 }
   if _stream { outstream_destroy(_stream) _stream = 0 }
   if _ctx { disconnect(_ctx) _ctx = 0 }
   if _mtx { mutex_free(_mtx) _mtx = 0 }
   _active_sounds = []
   _active_backend_name = "none"
   _period_frames = 0
   _out_rate = 0
   _out_format = FORMAT_S16LE
   _debug_mix = -1
   _async_mode = -1
   _prime_periods = -1
   _idle_sleep_ms = 0
   _fade_frames_done = 0
   _fade_frames_total = 0
   _seen_underruns = 0
   _quiet_frames = 0
}

fn _backend_try_order() list {
   def forced = _env_lower("NY_AUDIO_BACKEND")
   if forced.len > 0 && forced != "auto" && forced != "default" {
      if forced == "pa" || forced == "portaudio" || forced == "soundio" || forced == "libsoundio" || forced == "miniaudio" {
         return _backend_try_order_for_os(true)
      }
      return [forced]
   }
   _backend_try_order_for_os(false)
}

fn _backend_try_order_for_os(bool full) list {
   def name = to_str(os())
   if eq(name, "windows") { return ["winmm"] }
   if eq(name,"macos") { return ["coreaudio"] }
   if eq(name, "linux") {
      if full || common.env_truthy("NY_AUDIO_ALLOW_JACK") { return ["pipewire", "pulse", "alsa", "jack"] }
      return ["pipewire", "pulse", "alsa"]
   }
   if full { return ["pipewire", "pulse", "alsa", "jack", "winmm"] }
   ["pipewire", "pulse", "alsa", "winmm"]
}

fn _open_current_stream(any ctx) bool {
   def count = get_output_device_count(ctx)
   if _is_debug() { print("Sound: Found " + to_str(count) + " output devices for " + io_backend_name(ctx) + ".") }
   if count == 0 { return false }
   def dev = get_output_device(ctx, get_default_output_device_index(ctx))
   if !dev { return false }
   mut stream = outstream_create(dev)
   if !stream { return false }
   mut out_format = _get_output_format_pref()
   def out_rate = _get_output_rate()
   mut nstream = outstream_open(stream, out_format, out_rate, 2, nil)
   if !nstream {
      out_format = FORMAT_S16LE
      nstream = outstream_open(stream, out_format, out_rate, 2, nil)
   }
   if !nstream {
      if _is_debug() { print("Sound: Failed to open output stream for " + io_backend_name(ctx) + ".") }
      outstream_destroy(stream)
      return false
   }
   stream = nstream
   _out_format = out_format
   if !outstream_start(stream) {
      if _is_debug() { print("Sound: Failed to start output stream for " + io_backend_name(ctx) + ".") }
      outstream_destroy(stream)
      _stream = 0
      return false
   }
   _stream = stream
   true
}

fn _try_backend(str name) bool {
   def ctx = audio_create()
   def nctx = connect_backend(ctx, name)
   if !nctx {
      if _is_debug() { print("Sound: backend " + name + " unavailable.") }
      if ctx { disconnect(ctx) }
      return false
   }
   _ctx = nctx
   if _is_debug() { print("Sound: trying backend " + name + "...") }
   def opened = _open_current_stream(nctx)
   if opened {
      _active_backend_name = name
      return true
   }
   _cleanup_partial()
   false
}

fn _do_init(bool force_async=false) bool {
   _ensure_master_volume()
   if _ctx != 0 { return true }
   if _is_debug() { print("Sound: Initializing auto backend...") }
   def order = _backend_try_order()
   mut i = 0
   while i < order.len {
      if _try_backend(order.get(i)) {
         _prime_stream()
         def async_mode = _is_async_mode()
         if force_async || async_mode {
            if !_start_mixer_thread() && _is_debug() { print("Sound: Failed to spawn mixer thread; falling back to sync mode.") }
         }
         if _is_debug() {
            def fmt = (_out_format == FORMAT_FLOAT32LE) ? "f32" : "s16"
            print(f"Sound: Backend '{_active_backend_name}' ready @ {_get_output_rate()}Hz format={fmt} period={_get_period_frames()} prime={_get_prime_periods()}.")
         }
         return true
      }
      i += 1
   }
   if _is_debug() { print("Sound: Failed to open any output backend.") }
   false
}

fn init(bool force_async=false) bool {
   "Initializes module state."
   if os() == "web" {
      if _active_backend_name == "web-audio" { return true }
      if __sound_init(force_async) {
         _active_backend_name = "web-audio"
         return true
      }
      return false
   }
   _do_init(force_async)
}

fn _make_inst(any sound, any pitch, any vol, bool looping, any pan) list {
   mut inst = list()
   inst = inst.append(sound)
   inst = inst.append(0.0)
   inst = inst.append(pitch + 0.0)
   inst = inst.append(vol + 0.0)
   inst = inst.append(looping)
   inst = inst.append(pan + 0.0)
   inst = inst.append(_next_inst_id)
   _next_inst_id += 1
   inst
}

fn _play_sync(any sound, any pitch=1.0, any vol=1.0, bool looping=false, any pan=0.0, int bus=0) any {
   if looping && _is_debug() { print("Sound: sync mode ignores looping=true") }
   def period_frames = _get_period_frames()
   def buf_size = period_frames * _frame_bytes()
   def mix_buf = malloc(buf_size)
   if !mix_buf { return 0 }
   mut actives = list()
   mut inst = _make_inst(sound, pitch, vol, false, pan)
   if bus!=0 { inst=inst.append(0).append(bus) }
   actives = actives.append(inst)
   def output_stream = _stream
   mut write_failed = false
   while actives.len > 0 {
      actives = mixer.mix_sounds(mix_buf, buf_size, actives, _master_vol, 0, _get_output_rate(), _out_format,true)
      if !audio_write_frames(output_stream, mix_buf, period_frames) {
         write_failed = true
         break
      }
   }
   free(mix_buf)
   if write_failed { return 0 }
   inst
}

fn stop_all() any {
   "Stops all active sounds."
   if !_mtx || !_thread { return nil }
   mutex_lock(_mtx)
   _active_sounds = []
   mutex_unlock(_mtx)
}

fn set_fx_enabled(bool enabled=true) any { mixer.set_fx_enabled(enabled) }

fn fx_enabled() bool { mixer.fx_enabled() }

fn set_fx_param(str name, any value) any { mixer.set_fx_param(name, value) }

fn get_fx_param(str name) f64 { mixer.get_fx_param(name) }

fn reset_fx() any { mixer.reset_fx() }

fn fx_preset(str name) any { mixer.fx_preset(name) }

fn shutdown() any {
   "Shuts down module state."
   if _is_debug() { print("Sound: Shutting down...") }
   if _active_backend_name == "web-audio" {
      __sound_shutdown()
      _active_backend_name = "none"
   } else {
      _cleanup_partial()
   }
}

fn _audio_thread(any arg) int {
   def period_frames = _get_period_frames()
   def buf_size = period_frames * _frame_bytes()
   def out_rate = _get_output_rate()
   def idle_sleep = _get_idle_sleep_ms()
   def mix_buf = arg
   if !mix_buf { return 1 }
   if _is_debug() { print("Sound: Background thread started.") }
   while _running {
      mutex_lock(_mtx)
      mut actives = _active_sounds
      if !is_list(actives) { actives = [] _active_sounds = [] }
      if actives.len > 0 || buses.pending() {
         _active_sounds = mixer.mix_sounds(mix_buf, buf_size, actives, _master_vol, 0, out_rate, _out_format,true)
         actives = _active_sounds
      } else { memset(mix_buf, 0, buf_size) }
      mutex_unlock(_mtx)
      def int underruns = outstream_underruns(_stream)
      _dry_window -= period_frames
      if _dry_window <= 0 { _dry_window = 0 _dry_count = 0 }
      if underruns != _seen_underruns {
         if _dry_window == 0 { _dry_window = out_rate }
         _dry_count += underruns - _seen_underruns
         _seen_underruns = underruns
         if _dry_count >= DRY_LIMIT { _quiet_frames = (out_rate * 300) / 1000 }
      }
      if _quiet_frames > 0 {
         memset(mix_buf, 0, buf_size)
         _quiet_frames -= period_frames
         if _quiet_frames <= 0 {
            _quiet_frames = 0
            _fade_frames_done = 0
            _fade_frames_total = (out_rate * 250) / 1000
         }
      } elif actives.len > 0 && _fade_frames_done < _fade_frames_total && _fade_frames_total > 0 {
         def int tot = _fade_frames_total
         mut int done = _fade_frames_done
         mut int i = 0
         if _out_format == FORMAT_FLOAT32LE {
            while i < period_frames && done < tot {
               def f64 t = float(done) / float(tot)
               def f64 g = t * t
               def int off = i * 8
               store32_f32(mix_buf, load32_f32(mix_buf, off) * g, off)
               store32_f32(mix_buf, load32_f32(mix_buf, off + 4) * g, off + 4)
               done += 1
               i += 1
            }
         } else {
            while i < period_frames && done < tot {
               def f64 t = float(done) / float(tot)
               def f64 g = t * t
               def int off = i * 4
               mut int l = load16(mix_buf, off)
               if l > 32767 { l -= 65536 }
               mut int r = load16(mix_buf, off + 2)
               if r > 32767 { r -= 65536 }
               store16(mix_buf, __flt_to_int(float(l) * g) & 65535, off)
               store16(mix_buf, __flt_to_int(float(r) * g) & 65535, off + 2)
               done += 1
               i += 1
            }
         }
         _fade_frames_done = done
      }
      if _is_mix_debug() {
         mut probe = 0
         mut has_signal = false
         mut peak = 0.0
         if _out_format == FORMAT_FLOAT32LE {
            while probe < buf_size {
               def x = load32_f32(mix_buf, probe)
               def ax = abs(x)
               if ax > peak { peak = ax }
               if ax > 0.000001 { has_signal = true }
               probe += 4
            }
         } else {
            while probe < buf_size {
               mut x = load16(mix_buf, probe)
               if x > 32767 { x = x - 65536 }
               def ax = (x < 0) ? (0 - x) : x
               def fx = ax + 0.0
               if fx > peak { peak = fx }
               if x != 0 { has_signal = true }
               probe += 2
            }
         }
         if peak > 0.0 { print(f"Sound: mix probe active={actives.len} signal={has_signal} peak={peak}") }
      }
      if !outstream_write_frames(_stream, mix_buf, period_frames) {
         if _is_debug() { print("Sound: Write error, device might be busy or lost.") }
         msleep(10)
      }
   }
   free(mix_buf)
   if _is_debug() { print("Sound: Background thread exiting.") }
   0
}

fn play(any sound, any pitch=1.0, any vol=1.0, bool looping=false, any pan=0.0, int bus=0) any {
   "Implements `play`."
   if !_ctx && !_do_init() { return 0 }
   if !_thread && looping { if !_start_mixer_thread() && _is_debug() { print("Sound: looping requested but mixer thread start failed; using sync mode.") } }
   if !_thread { return _play_sync(sound, pitch, vol, looping, pan,bus) }
   mutex_lock(_mtx)
   mut inst = _make_inst(sound, pitch, vol, looping, pan)
   if bus!=0 { inst=inst.append(0).append(bus) }
   if !is_list(_active_sounds) { _active_sounds = [] }
   _active_sounds = _active_sounds.append(inst)
   if _is_debug() { print("Sound: queued sound") }
   mutex_unlock(_mtx)
   inst
}

fn play_group(list sounds) list {
   "Launch phase-aligned silent looping stems in one mixer period."
   if sounds.len<1 || sounds.len>8 || (!_ctx && !_do_init()) || (!_thread && !_start_mixer_thread()) { return [] }
   mut list handles=[]
   mutex_lock(_mtx)
   if !is_list(_active_sounds) { _active_sounds=[] }
   for clip in sounds {
      def voice=_make_inst(clip,1.0,0.0,true,0.0).append(0).append(1)
      _active_sounds=_active_sounds.append(voice)
      handles=handles.append(voice)
   }
   mutex_unlock(_mtx)
   handles
}

fn play_spatial(any sound, ?ptr room, f64 pitch=1.0, bool looping=false,int bus=0) any {
   "Play a voice through the spatial path: room is a core.os.sound.spatial slab the caller updates and frees after the voice ends. Needs the mixer thread."
   if !room { return 0 }
   if !_ctx && !_do_init() { return 0 }
   if !_thread && !_start_mixer_thread() { return 0 }
   mutex_lock(_mtx)
   mut inst = _make_inst(sound, pitch, 1.0, looping, 0.0)
   inst = inst.append(room).append(bus)
   if !is_list(_active_sounds) { _active_sounds = [] }
   _active_sounds = _active_sounds.append(inst)
   mutex_unlock(_mtx)
   inst
}

fn stop(any inst_or_sound) any {
   "Implements `stop`."
   if !_mtx || !_thread { return nil }
   mutex_lock(_mtx)
   if !is_list(_active_sounds) { _active_sounds = [] }
   mut new_list = list()
   mut i = 0
   mut target_id = 0
   if is_list(inst_or_sound) && inst_or_sound.len > 6 { target_id = int(inst_or_sound.get(6, 0)) }
   while i < _active_sounds.len {
      def inst = _active_sounds.get(i)
      def same_inst = target_id != 0 && inst.len > 6 && int(inst.get(6, 0)) == target_id
      if !same_inst && inst.get(0) != inst_or_sound { new_list = new_list.append(inst) }
      i += 1
   }
   _active_sounds = new_list
   mutex_unlock(_mtx)
}

fn is_playing(any inst) bool {
   "Returns whether playing."
   if !_mtx || !_thread { return false }
   mut target_id = 0
   if is_list(inst) && inst.len > 6 { target_id = int(inst.get(6, 0)) }
   mutex_lock(_mtx)
   if !is_list(_active_sounds) { _active_sounds = [] }
   mut i, playing = 0, false
   while i < _active_sounds.len {
      def cur = _active_sounds.get(i)
      if target_id != 0 && is_list(cur) && cur.len > 6 && int(cur.get(6, 0)) == target_id { playing = true break }
      if target_id == 0 && cur == inst { playing = true break }
      i += 1
   }
   mutex_unlock(_mtx)
   playing
}

fn set_master_volume(any vol) any {
   "Sets master volume."
   _master_vol = vol + 0.0
   _master_vol_initialized = true
}

fn get_master_volume() f64 {
   "Gets master volume."
   _ensure_master_volume()
   _master_vol
}

fn get_backend_name() str {
   "Gets backend name."
   if !_ctx { return "none" }
   if !_active_backend_name || _active_backend_name.len == 0 { return "none" }
   _active_backend_name
}

fn available_backends() list {
   "Lists drivers whose host library/API probe succeeds; this does not imply a device is ready."
   mut out = list()
   if pipewire.is_available() { out = out.append("pipewire") }
   if pulse.is_available() { out = out.append("pulse") }
   if alsa.is_available() { out = out.append("alsa") }
   if jack.is_available() { out = out.append("jack") }
   if winmm.is_available() { out = out.append("winmm") }
   if coreaudio.is_available() { out=out.append("coreaudio") }
   if wasapi.is_available() { out=out.append("wasapi") }
   out
}

fn is_ready() bool {
   "Reports whether an output stream has been opened and started."
   _ctx != 0 && _stream != 0
}

#main {
   assert(is_bool(alsa.is_available()) && is_bool(jack.is_available()) && is_bool(pulse.is_available()) && is_bool(winmm.is_available()), "sound backend availability")
   assert(get_backend_name() == "none", "sound backend initial name")
   assert(get_master_volume() == 1.0, "sound backend master volume default")
   set_master_volume(0.5)
   assert(get_master_volume() == 0.5, "sound backend master volume set")
   assert(!is_playing(0), "sound backend not playing")
   stop(0)
   shutdown()
   print("✓ core.os.sound.backend self-test passed")
}
