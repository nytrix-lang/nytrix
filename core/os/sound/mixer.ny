;; Keywords: sound mixer os
;; Sound mixer state and channel-level mixing operations.
;; References:
;; - core.os.sound
;; - core.os
module core.os.sound.mixer(dynamics,status,meters,sample_at, mix_sounds, clamp_s16, load16_s, set_fx_enabled, fx_enabled, set_fx_param, get_fx_param, reset_fx, fx_preset)
use core
use core.math
use core.reflect as reflect
use core.os (mutex_lock, mutex_unlock)
use core.os.sound.buses as buses
use core.os.sound.spatial as spatial

mut ?ptr _acc_buf = 0
mut _acc_frames = 0
mut _fx_enabled = true
mut _fx_drive = 0.08
mut _fx_comp = 0.20
mut _fx_hpf = 28.0
mut _fx_lpf = 16000.0
mut _fx_delay = 0.0
mut _fx_delay_time = 0.22
mut _fx_delay_fb = 0.18
mut _fx_reverb = 0.0
mut _fx_chorus = 0.12
mut _fx_flanger = 0.0
mut _fx_crush = 0.0
mut _fx_trem = 0.0
mut _fx_pan = 0.0
mut _fx_tone = 0.58
mut _fx_lp_l = 0.0
mut _fx_lp_r = 0.0
mut _fx_hp_l = 0.0
mut _fx_hp_r = 0.0
mut ?ptr _fx_delay_buf = 0
mut _fx_delay_frames = 0
mut _fx_delay_pos = 0
mut ?ptr _fx_mod_buf = 0
mut _fx_mod_frames = 0
mut _fx_mod_pos = 0
mut _fx_mod_phase = 0.0
mut _fx_motion_phase = 0.0
mut _fx_comp_env_l = 0.0
mut _fx_comp_env_r = 0.0
mut _fx_delay_lp_l = 0.0
mut _fx_delay_lp_r = 0.0
mut _fx_hold_l = 0.0
mut _fx_hold_r = 0.0
mut _fx_hold_i = 0
mut _fx_delay_active = false
mut _fx_mod_active = false
def SAMPLE_FMT_S16 = 1
def SAMPLE_FMT_U8 = 2
def SAMPLE_FMT_S24 = 3
def SAMPLE_FMT_S32 = 4
def SAMPLE_FMT_F32 = 5

fn _lock(any mtx) any { if mtx { mutex_lock(mtx) } }

fn _unlock(any mtx) any { if mtx { mutex_unlock(mtx) } }

fn _ensure_acc(any frames) ?ptr {
   if frames <= 0 { return 0 }
   if _acc_buf != 0 && _acc_frames >= frames { return _acc_buf }
   def bytes = frames * 2 * 4 * 4
   def next = _acc_buf == 0 ? malloc(bytes) : realloc(_acc_buf, bytes)
   if !next { return 0 }
   _acc_buf = next
   _acc_frames = frames
   _acc_buf
}

fn _fmt_from_meta(any bits, any format_tag, any sample_fmt) int {
   if sample_fmt != 0 { return sample_fmt }
   if format_tag == 3 && bits == 32 { return SAMPLE_FMT_F32 }
   if bits == 16 { return SAMPLE_FMT_S16 }
   if bits == 8 { return SAMPLE_FMT_U8 }
   if bits == 24 { return SAMPLE_FMT_S24 }
   if bits == 32 { return SAMPLE_FMT_S32 }
   SAMPLE_FMT_S16
}

fn _load24_s(?ptr p, int off) int {
   def b0, b1 = load8(p, off), load8(p, off + 1)
   def b2 = load8(p, off + 2)
   mut v = b0 | (b1 << 8) | (b2 << 16)
   if (v & 8388608) != 0 { v = v - 16777216 }
   v
}

fn _load32_s(?ptr p, int off) int {
   def int v = load32(p, off)
   if v > 2147483647 { return v - 4294967296 }
   v
}

fn sample_at(?ptr p, int frame_idx, int channel_idx, int channels, int sample_fmt, int bits) f64 {
   ;; Typed on purpose: with `any` parameters the byte offset reached
   ;; load32_f32 still tagged (0 read as 1), so every f32 sample was read one
   ;; byte late and float sources (Vorbis/Opus decodes) played as noise.
   def int sb = _sample_bytes(sample_fmt, bits)
   def int off = ((frame_idx * channels) + channel_idx) * sb
   if sample_fmt == SAMPLE_FMT_U8 { return (load8(p, off) - 128) / 128.0 }
   if sample_fmt == SAMPLE_FMT_S16 { return load16_s(p, off) / 32768.0 }
   if sample_fmt == SAMPLE_FMT_S24 { return _load24_s(p, off) / 8388608.0 }
   if sample_fmt == SAMPLE_FMT_S32 { return _load32_s(p, off) / 2147483648.0 }
   if sample_fmt == SAMPLE_FMT_F32 { return load32_f32(p, off) }
   load16_s(p, off) / 32768.0
}

fn _sample_bytes(int fmt, int bits) int {
   if fmt == SAMPLE_FMT_U8 { return 1 }
   if fmt == SAMPLE_FMT_S16 { return 2 }
   if fmt == SAMPLE_FMT_S24 { return 3 }
   if fmt == SAMPLE_FMT_S32 || fmt == SAMPLE_FMT_F32 { return 4 }
   mut int b = bits / 8
   if b <= 0 { b = 2 }
   b
}

fn _read_cursor(any inst) f64 {
   def raw = inst.get(1)
   float(raw)
}

fn _write_cursor(any inst, any val) any { inst[1] = float(val) }

;; The mixer runs on its own thread for as long as a sound loops. Everything in
;; these loops is typed: one boxed number a sample is 9 MB a second.
fn _mix_one_s16(?ptr acc, ?ptr s_ptr, int s_channels, int total_frames, f64 cursor_start, int period_frames, bool looping, f64 gain_l, f64 gain_r, bool unit_gain) f64 {
   mut int idx = __flt_to_int(cursor_start)
   mut int f = 0
   while f < period_frames {
      if idx >= total_frames { if looping { while idx >= total_frames { idx = idx - total_frames } } else { break } }
      def ai = f * 2
      def al_off = ai * 4
      def ar_off = (ai + 1) * 4
      mut int s_l = load16_s(s_ptr, idx * s_channels * 2)
      mut int s_r = s_l
      if s_channels > 1 { s_r = load16_s(s_ptr, (idx * s_channels + 1) * 2) }
      mut int add_l = s_l
      mut int add_r = s_r
      if !unit_gain {
         add_l = __flt_to_int(float(s_l) * gain_l)
         add_r = __flt_to_int(float(s_r) * gain_r)
      }
      store32(acc, _load32_s(acc, al_off) + add_l, al_off)
      store32(acc, _load32_s(acc, ar_off) + add_r, ar_off)
      idx += 1
      f += 1
   }
   float(idx)
}

fn _mix_one_f32(?ptr acc, ?ptr s_ptr, int s_channels, int total_frames, f64 cursor_start, int period_frames, bool looping, f64 gain_l, f64 gain_r) f64 {
   mut int idx = __flt_to_int(cursor_start)
   mut int f = 0
   while f < period_frames {
      if idx >= total_frames { if looping { while idx >= total_frames { idx = idx - total_frames } } else { break } }
      def ai = f * 2
      def al_off = ai * 4
      def ar_off = (ai + 1) * 4
      mut f64 s_l = load32_f32(s_ptr, idx * s_channels * 4)
      mut f64 s_r = s_l
      if s_channels > 1 { s_r = load32_f32(s_ptr, (idx * s_channels + 1) * 4) }
      def add_l = __flt_to_int(s_l * gain_l * 32767.0)
      def add_r = __flt_to_int(s_r * gain_r * 32767.0)
      store32(acc, _load32_s(acc, al_off) + add_l, al_off)
      store32(acc, _load32_s(acc, ar_off) + add_r, ar_off)
      idx += 1
      f += 1
   }
   float(idx)
}

fn _mix_one_generic(?ptr acc, ?ptr s_ptr, int s_channels, int s_fmt, int s_bits, int total_frames, f64 cursor_start, int period_frames, bool looping, f64 step, f64 gain_l, f64 gain_r) f64 {
   mut f64 current = cursor_start
   def f64 total_f = float(total_frames)
   mut int f = 0
   while f < period_frames {
      if current >= total_f { if looping { while current >= total_f { current = current - total_f } } else { break } }
      def int idx = __flt_to_int(current)
      mut int idx_next = idx + 1
      if idx_next >= total_frames { idx_next = looping ? 0 : (total_frames - 1) }
      def f64 frac = current - float(idx)
      def f64 l0 = sample_at(s_ptr, idx, 0, s_channels, s_fmt, s_bits)
      def f64 l1 = sample_at(s_ptr, idx_next, 0, s_channels, s_fmt, s_bits)
      def f64 left = l0 + (l1 - l0) * frac
      mut f64 right = left
      if s_channels > 1 {
         def f64 r0 = sample_at(s_ptr, idx, 1, s_channels, s_fmt, s_bits)
         def f64 r1 = sample_at(s_ptr, idx_next, 1, s_channels, s_fmt, s_bits)
         right = r0 + (r1 - r0) * frac
      }
      def ai = f * 2
      def al_off = ai * 4
      def ar_off = (ai + 1) * 4
      def add_l = __flt_to_int(left * gain_l * 32767.0)
      def add_r = __flt_to_int(right * gain_r * 32767.0)
      store32(acc, _load32_s(acc, al_off) + add_l, al_off)
      store32(acc, _load32_s(acc, ar_off) + add_r, ar_off)
      current = current + step
      f += 1
   }
   current
}

;; Updates the fx enabled and returns the resulting state.
fn set_fx_enabled(bool enabled=true) any { _fx_enabled = enabled }

;; Returns true when fx enabled.
fn fx_enabled() bool { _fx_enabled }

;; Returns the result of the `reset_fx` operation.
fn reset_fx() any {
   _fx_enabled = true
   _fx_drive = 0.08
   _fx_comp = 0.20
   _fx_hpf = 28.0
   _fx_lpf = 16000.0
   _fx_delay = 0.0
   _fx_delay_time = 0.22
   _fx_delay_fb = 0.18
   _fx_reverb = 0.0
   _fx_chorus = 0.12
   _fx_flanger = 0.0
   _fx_crush = 0.0
   _fx_trem = 0.0
   _fx_pan = 0.0
   _fx_tone = 0.58
   _fx_lp_l = 0.0
   _fx_lp_r = 0.0
   _fx_hp_l = 0.0
   _fx_hp_r = 0.0
   _fx_mod_phase = 0.0
   _fx_motion_phase = 0.0
   _fx_comp_env_l = 0.0
   _fx_comp_env_r = 0.0
   _fx_delay_lp_l = 0.0
   _fx_delay_lp_r = 0.0
   _fx_hold_i = 0
   _fx_delay_active = false
   _fx_mod_active = false
}

;; Updates the fx param and returns the resulting state.
fn set_fx_param(str name, any value) any {
   def v = value + 0.0
   match name {
      "drive", "saturation", "distortion" -> { _fx_drive = clamp01(v) }
      "compress", "compression", "comp" -> { _fx_comp = clamp01(v) }
      "hpf", "highpass", "high_pass" -> { _fx_hpf = clamp(v, 10.0, 12000.0) }
      "lpf", "lowpass", "low_pass" -> { _fx_lpf = clamp(v, 200.0, 22000.0) }
      "delay", "echo" -> { _fx_delay = clamp01(v) }
      "delay_time", "echo_time" -> { _fx_delay_time = clamp(v, 0.025, 1.50) }
      "delay_fb", "feedback" -> { _fx_delay_fb = clamp(v, 0.0, 0.92) }
      "reverb", "space" -> { _fx_reverb = clamp01(v) }
      "chorus" -> { _fx_chorus = clamp01(v) }
      "flanger", "flange" -> { _fx_flanger = clamp01(v) }
      "bitcrush", "crush", "bitcrusher" -> { _fx_crush = clamp01(v) }
      "tremolo", "trem" -> { _fx_trem = clamp01(v) }
      "autopan", "pan_lfo" -> { _fx_pan = clamp01(v) }
      "tone", "air" -> { _fx_tone = clamp01(v) }
      _ -> nil
   }
}

;; Returns the fx param.
fn get_fx_param(str name) f64 {
   match name {
      "drive", "saturation", "distortion" -> _fx_drive
      "compress", "compression", "comp" -> _fx_comp
      "hpf", "highpass", "high_pass" -> _fx_hpf
      "lpf", "lowpass", "low_pass" -> _fx_lpf
      "delay", "echo" -> _fx_delay
      "delay_time", "echo_time" -> _fx_delay_time
      "delay_fb", "feedback" -> _fx_delay_fb
      "reverb", "space" -> _fx_reverb
      "chorus" -> _fx_chorus
      "flanger", "flange" -> _fx_flanger
      "bitcrush", "crush", "bitcrusher" -> _fx_crush
      "tremolo", "trem" -> _fx_trem
      "autopan", "pan_lfo" -> _fx_pan
      "tone", "air" -> _fx_tone
      _ -> 0.0
   }
}

;; Returns the result of the `fx_preset` operation.
fn fx_preset(str name) any {
   match name {
      "clean" -> {
         _fx_drive = 0.04
         _fx_comp = 0.14
         _fx_hpf = 24.0
         _fx_lpf = 18000.0
         _fx_delay = 0.0
         _fx_reverb = 0.0
         _fx_chorus = 0.04
         _fx_flanger = 0.0
         _fx_crush = 0.0
         _fx_trem = 0.0
         _fx_pan = 0.0
      }
      "wide" -> {
         _fx_drive = 0.08
         _fx_comp = 0.18
         _fx_hpf = 34.0
         _fx_lpf = 15500.0
         _fx_delay = 0.04
         _fx_delay_time = 0.18
         _fx_delay_fb = 0.16
         _fx_reverb = 0.08
         _fx_chorus = 0.28
         _fx_flanger = 0.0
         _fx_crush = 0.0
         _fx_trem = 0.0
         _fx_pan = 0.12
      }
      "echo" -> {
         _fx_drive = 0.07
         _fx_comp = 0.22
         _fx_hpf = 42.0
         _fx_lpf = 13000.0
         _fx_delay = 0.32
         _fx_delay_time = 0.26
         _fx_delay_fb = 0.36
         _fx_reverb = 0.05
         _fx_chorus = 0.14
         _fx_flanger = 0.0
         _fx_crush = 0.0
         _fx_trem = 0.0
         _fx_pan = 0.06
      }
      "space" -> {
         _fx_drive = 0.05
         _fx_comp = 0.18
         _fx_hpf = 55.0
         _fx_lpf = 11500.0
         _fx_delay = 0.18
         _fx_delay_time = 0.34
         _fx_delay_fb = 0.30
         _fx_reverb = 0.34
         _fx_chorus = 0.22
         _fx_flanger = 0.0
         _fx_crush = 0.0
         _fx_trem = 0.0
         _fx_pan = 0.12
      }
      "lofi" -> {
         _fx_drive = 0.20
         _fx_comp = 0.36
         _fx_hpf = 85.0
         _fx_lpf = 5200.0
         _fx_delay = 0.08
         _fx_delay_time = 0.18
         _fx_delay_fb = 0.22
         _fx_reverb = 0.08
         _fx_chorus = 0.10
         _fx_flanger = 0.0
         _fx_crush = 0.36
         _fx_trem = 0.08
         _fx_pan = 0.0
      }
      "crush" -> {
         _fx_drive = 0.28
         _fx_comp = 0.42
         _fx_hpf = 120.0
         _fx_lpf = 4200.0
         _fx_delay = 0.0
         _fx_reverb = 0.0
         _fx_chorus = 0.02
         _fx_flanger = 0.0
         _fx_crush = 0.62
         _fx_trem = 0.0
         _fx_pan = 0.0
      }
      "flange" -> {
         _fx_drive = 0.10
         _fx_comp = 0.22
         _fx_hpf = 40.0
         _fx_lpf = 13500.0
         _fx_delay = 0.06
         _fx_delay_time = 0.16
         _fx_delay_fb = 0.18
         _fx_reverb = 0.04
         _fx_chorus = 0.06
         _fx_flanger = 0.50
         _fx_crush = 0.0
         _fx_trem = 0.0
         _fx_pan = 0.10
      }
      _ -> reset_fx()
   }
}

fn _fx_ensure_delay(int rate) any {
   mut frames = rate * 3
   if frames < 4096 { frames = 4096 }
   if _fx_delay_buf != 0 && _fx_delay_frames >= frames { return nil }
   def bytes = frames * 2 * 4 * 4
   def next = _fx_delay_buf == 0 ? malloc(bytes) : realloc(_fx_delay_buf, bytes)
   if next {
      _fx_delay_buf = next
      _fx_delay_frames = frames
      _fx_delay_pos = 0
      memset(_fx_delay_buf, 0, bytes) }
}

fn _fx_ensure_mod(int rate) any {
   mut frames = rate / 8
   if frames < 2048 { frames = 2048 }
   if _fx_mod_buf != 0 && _fx_mod_frames >= frames { return nil }
   def bytes = frames * 2 * 4 * 4
   def next = _fx_mod_buf == 0 ? malloc(bytes) : realloc(_fx_mod_buf, bytes)
   if next {
      _fx_mod_buf = next
      _fx_mod_frames = frames
      _fx_mod_pos = 0
      memset(_fx_mod_buf, 0, bytes) }
}

fn _fx_alpha(f64 hz, f64 rate) f64 {
   def h = clamp(hz, 1.0, rate * 0.45)
   def rc = 1.0 / (6.283185307179586 * h)
   def dt = 1.0 / rate
   clamp01(dt / (rc + dt))
}

fn _fit(f64 x, f64 low, f64 high) f64 { x < low ? low : (x > high ? high : x) }

fn _size_of(f64 x) f64 { x < 0.0 ? 0.0 - x : x }

fn _fx_soft(f64 x) f64 { x / (1.0 + _size_of(x) * 0.72) }

fn _fx_quant(f64 x, f64 crush) f64 {
   if crush <= 0.0001 { return x }
   mut bits = int(16.0 - crush * 12.0)
   if bits < 4 { bits = 4 }
   if bits > 16 { bits = 16 }
   def levels = pow(2.0, bits + 0.0) * 0.5 - 1.0
   if levels <= 1.0 { return x }
   def q = x * levels
   __flt_to_int(q + ((q >= 0.0) ? 0.5 : (0.0 - 0.5))) / levels
}

fn _fx_wrap_pos(int pos, int frames) int {
   mut p = pos
   while p < 0 { p += frames }
   while p >= frames { p -= frames }
   p
}

fn _fx_read_delay(?ptr buf, int frames, f64 pos, int ch) f64 {
   if !buf || frames <= 1 { return 0.0 }
   mut f64 p = pos
   def f64 ff = float(frames)
   while p < 0.0 { p += ff }
   while p >= ff { p -= ff }
   def int i0 = __flt_to_int(p)
   mut int i1 = i0 + 1
   if i1 >= frames { i1 = 0 }
   def f64 t = p - float(i0)
   def off = ch * 4
   def f64 a = load32_f32(buf, i0 * 8 + off)
   def f64 b = load32_f32(buf, i1 * 8 + off)
   a + (b - a) * t
}

fn _fx_clear_delay() {
   if _fx_delay_buf && _fx_delay_frames > 0 { memset(_fx_delay_buf, 0, _fx_delay_frames * 8) }
   _fx_delay_lp_l = 0.0
   _fx_delay_lp_r = 0.0
   _fx_delay_active = false
   return
}

fn _fx_clear_mod() {
   if _fx_mod_buf && _fx_mod_frames > 0 { memset(_fx_mod_buf, 0, _fx_mod_frames * 8) }
   _fx_mod_active = false
   return
}

fn _fx_comp_gain(f64 env, f64 amt) f64 {
   if amt <= 0.0001 { return 1.0 }
   def thr = 0.78 - amt * 0.42
   if env <= thr || env <= 0.000001 { return 1.0 }
   def ratio = 1.0 + amt * 6.0
   (thr + (env - thr) / ratio) / env
}

fn _unit(f64 x) f64 { x < 0.0 ? 0.0 : (x > 1.0 ? 1.0 : x) }

fn _fx_apply(?ptr acc, int period_frames, int out_rate) any {
   if !_fx_enabled { return nil }
   def f64 rate = max(1000.0, out_rate + 0.0)
   def f64 hp_a = _fx_alpha(_fx_hpf, rate)
   def f64 lp_hz = _fit(_fx_lpf * (0.70 + _fx_tone * 0.45), 200.0, rate * 0.46)
   def lp_on = lp_hz < rate * 0.44
   def f64 lp_a = _fx_alpha(lp_hz, rate)
   def use_delay = _fx_delay > 0.0001 || _fx_reverb > 0.0001
   def use_mod = _fx_chorus > 0.0001 || _fx_flanger > 0.0001
   def use_crush = _fx_crush > 0.0001
   if use_delay {
      _fx_ensure_delay(out_rate)
      _fx_delay_active = true
   } elif _fx_delay_active {
      _fx_clear_delay()
   }
   if use_mod {
      _fx_ensure_mod(out_rate)
      _fx_mod_active = true
   } elif _fx_mod_active {
      _fx_clear_mod()
   }
   if !use_crush { _fx_hold_i = 0 }
   def f64 comp_att = 1.0 - exp((0.0 - 1.0) / (max(0.002, 0.004 + _fx_comp * 0.010) * rate))
   def f64 comp_rel = 1.0 - exp((0.0 - 1.0) / (max(0.020, 0.060 + _fx_comp * 0.160) * rate))
   ;; Module state lives in locals for the period and is written back once.
   mut f64 v_hp_l = float(_fx_hp_l)
   mut f64 v_hp_r = float(_fx_hp_r)
   mut f64 v_lp_l = float(_fx_lp_l)
   mut f64 v_lp_r = float(_fx_lp_r)
   mut f64 v_hold_l = float(_fx_hold_l)
   mut f64 v_hold_r = float(_fx_hold_r)
   mut f64 v_mod_phase = float(_fx_mod_phase)
   mut f64 v_motion_phase = float(_fx_motion_phase)
   mut f64 v_delay_lp_l = float(_fx_delay_lp_l)
   mut f64 v_delay_lp_r = float(_fx_delay_lp_r)
   mut f64 v_comp_env_l = float(_fx_comp_env_l)
   mut f64 v_comp_env_r = float(_fx_comp_env_r)
   def f64 v_drive = float(_fx_drive)
   def f64 v_comp = float(_fx_comp)
   def f64 v_crush = float(_fx_crush)
   def f64 v_chorus = float(_fx_chorus)
   def f64 v_flanger = float(_fx_flanger)
   def f64 v_trem = float(_fx_trem)
   def f64 v_pan = float(_fx_pan)
   def f64 v_delay = float(_fx_delay)
   def f64 v_delay_time = float(_fx_delay_time)
   def f64 v_delay_fb = float(_fx_delay_fb)
   def f64 v_reverb = float(_fx_reverb)
   mut int v_hold_i = int(_fx_hold_i)
   mut int v_mod_pos = int(_fx_mod_pos)
   mut int v_delay_pos = int(_fx_delay_pos)
   def int v_mod_frames = int(_fx_mod_frames)
   def int v_delay_frames = int(_fx_delay_frames)
   def f64 drive_pre = 1.0 + v_drive * 3.2
   def f64 drive_post = 1.0 / (1.0 + v_drive * 1.15)
   def f64 mod_step = (0.045 + v_chorus * 0.12 + v_flanger * 0.32) / rate
   def f64 motion_step = (0.42 + v_trem * 4.20 + v_pan * 0.56) / rate
   def f64 mod_base = 0.0048 + v_chorus * 0.010 + v_flanger * 0.0010
   def f64 mod_depth = v_chorus * 0.0075 + v_flanger * 0.0028
   def f64 mod_wet = _unit(v_chorus * 0.18 + v_flanger * 0.24)
   def f64 mod_fb = _fit(v_flanger * 0.16, 0.0, 0.24)
   def f64 dtime = _fit(v_delay_time, 0.025, 1.5)
   def f64 d_off = dtime * rate
   def f64 h_off = max(1.0, dtime * 0.43 * rate)
   def f64 q_off = max(1.0, dtime * 0.67 * rate)
   def f64 d_wet = _unit(v_delay) * 0.55
   def f64 d_rv = _unit(v_reverb) * 0.62
   def f64 d_fb = _fit(v_delay_fb * 0.55 + d_rv * 0.16, 0.0, 0.62)
   mut int crush_hold = int(1.0 + v_crush * v_crush * 20.0)
   if crush_hold < 1 { crush_hold = 1 }
   mut int f = 0
   while f < period_frames {
      def int loff = f * 8
      def int roff = loff + 4
      ;; Typed on purpose: untyped float locals reassigned from module f64
      ;; globals inside a branch (`l = v_lp_l`) came back boxed, and the
      ;; next `l * 1.025` read the box pointer as a double (4.8e-310), which
      ;; silenced or garbled every period whenever fx were on (the default).
      mut f64 l = _load32_s(acc, loff) / 32768.0
      mut f64 r = _load32_s(acc, roff) / 32768.0
      ;; Cleanup EQ: DC/high-pass first, musical one-pole low-pass after.
      v_hp_l += hp_a * (l - v_hp_l)
      v_hp_r += hp_a * (r - v_hp_r)
      l = l - v_hp_l
      r = r - v_hp_r
      if lp_on {
         v_lp_l += lp_a * (l - v_lp_l)
         v_lp_r += lp_a * (r - v_lp_r)
         l = v_lp_l
         r = v_lp_r
      } else {
         v_lp_l = l
         v_lp_r = r
      }
      ;; Character stage: soft drive with makeup compensation, not harsh clipping.
      if v_drive > 0.0001 {
         l = _fx_soft(l * drive_pre) * drive_post
         r = _fx_soft(r * drive_pre) * drive_post
      }
      ;; Bitcrush is intentionally conservative: fewer DC jumps, sane hold times.
      if use_crush {
         if v_hold_i <= 0 {
            v_hold_l = _fx_quant(l, v_crush * 0.86)
            v_hold_r = _fx_quant(r, v_crush * 0.86)
            v_hold_i = crush_hold
         }
         l = v_hold_l
         r = v_hold_r
         v_hold_i -= 1
      }
      v_mod_phase += mod_step
      v_motion_phase += motion_step
      while v_mod_phase >= 1.0 { v_mod_phase -= 1.0 }
      while v_motion_phase >= 1.0 { v_motion_phase -= 1.0 }
      ;; Chorus/flanger: fractional short delay, very damped feedback.
      if use_mod && _fx_mod_buf != 0 && v_mod_frames > 1 {
         def f64 ph = v_mod_phase * 6.283185307179586
         def f64 m1 = (sin(ph) + 1.0) * 0.5
         def f64 m2 = (sin(ph + 3.141592653589793) + 1.0) * 0.5
         def f64 dl = _fx_read_delay(_fx_mod_buf, v_mod_frames, (v_mod_pos + 0.0) - (mod_base + m1 * mod_depth) * rate, 0)
         def f64 dr = _fx_read_delay(_fx_mod_buf, v_mod_frames, (v_mod_pos + 0.0) - (mod_base + m2 * mod_depth) * rate, 1)
         store32_f32(_fx_mod_buf, l + dl * mod_fb, v_mod_pos * 8)
         store32_f32(_fx_mod_buf, r + dr * mod_fb, v_mod_pos * 8 + 4)
         l = l * (1.0 - mod_wet) + dl * mod_wet
         r = r * (1.0 - mod_wet) + dr * mod_wet
         v_mod_pos += 1
         if v_mod_pos >= v_mod_frames { v_mod_pos = 0 }
      }
      ;; Echo/space: damped feedback path with crossfeed and lower wet ceiling.
      if use_delay && _fx_delay_buf != 0 && v_delay_frames > 1 {
         def f64 dpos = (v_delay_pos + 0.0) - d_off
         def f64 hpos = (v_delay_pos + 0.0) - h_off
         def f64 qpos = (v_delay_pos + 0.0) - q_off
         def f64 el = _fx_read_delay(_fx_delay_buf, v_delay_frames, dpos, 0)
         def f64 er = _fx_read_delay(_fx_delay_buf, v_delay_frames, dpos, 1)
         def f64 hl = _fx_read_delay(_fx_delay_buf, v_delay_frames, hpos, 0)
         def f64 hr = _fx_read_delay(_fx_delay_buf, v_delay_frames, hpos, 1)
         def f64 ql = _fx_read_delay(_fx_delay_buf, v_delay_frames, qpos, 0)
         def f64 qr = _fx_read_delay(_fx_delay_buf, v_delay_frames, qpos, 1)
         v_delay_lp_l += 0.11 * ((el * 0.68 + hl * 0.20 + qr * 0.12) - v_delay_lp_l)
         v_delay_lp_r += 0.11 * ((er * 0.68 + hr * 0.20 + ql * 0.12) - v_delay_lp_r)
         def f64 feed_l = _fx_soft(v_delay_lp_l * d_fb)
         def f64 feed_r = _fx_soft(v_delay_lp_r * d_fb)
         store32_f32(_fx_delay_buf, l + feed_l, v_delay_pos * 8)
         store32_f32(_fx_delay_buf, r + feed_r, v_delay_pos * 8 + 4)
         l = l + el * d_wet + (hl * 0.24 + qr * 0.14) * d_rv
         r = r + er * d_wet + (hr * 0.24 + ql * 0.14) * d_rv
         v_delay_pos += 1
         if v_delay_pos >= v_delay_frames { v_delay_pos = 0 }
      }
      ;; Motion after spatial FX, equal-power-ish autopan and gentle tremolo.
      if v_trem > 0.0001 || v_pan > 0.0001 {
         def f64 ph = v_motion_phase * 6.283185307179586
         def f64 trem = (sin(ph) + 1.0) * 0.5
         def f64 amp = 1.0 - v_trem * trem * 0.36
         def f64 pan = sin(ph * 0.73) * v_pan * 0.48
         def f64 lg = sqrt(_unit(0.5 - pan * 0.5)) * 1.41421356
         def f64 rg = sqrt(_unit(0.5 + pan * 0.5)) * 1.41421356
         l = l * amp * lg
         r = r * amp * rg
      }
      ;; Smooth compressor and safety limiter.
      if v_comp > 0.0001 {
         def f64 al = _size_of(l)
         def f64 ar = _size_of(r)
         v_comp_env_l += (al > v_comp_env_l ? comp_att : comp_rel) * (al - v_comp_env_l)
         v_comp_env_r += (ar > v_comp_env_r ? comp_att : comp_rel) * (ar - v_comp_env_r)
         l = l * _fx_comp_gain(v_comp_env_l, v_comp)
         r = r * _fx_comp_gain(v_comp_env_r, v_comp)
      }
      l = _fx_soft(l * 1.025)
      r = _fx_soft(r * 1.025)
      l = _fit(l, -0.985, 0.985)
      r = _fit(r, -0.985, 0.985)
      store32(acc, __flt_to_int(l * 32767.0), loff)
      store32(acc, __flt_to_int(r * 32767.0), roff)
      f += 1
   }
   _fx_hp_l = v_hp_l
   _fx_hp_r = v_hp_r
   _fx_lp_l = v_lp_l
   _fx_lp_r = v_lp_r
   _fx_hold_l = v_hold_l
   _fx_hold_r = v_hold_r
   _fx_mod_phase = v_mod_phase
   _fx_motion_phase = v_motion_phase
   _fx_delay_lp_l = v_delay_lp_l
   _fx_delay_lp_r = v_delay_lp_r
   _fx_comp_env_l = v_comp_env_l
   _fx_comp_env_r = v_comp_env_r
   _fx_hold_i = v_hold_i
   _fx_mod_pos = v_mod_pos
   _fx_delay_pos = v_delay_pos
}

mut f64 _master_peak=0.0
mut f64 _master_mean=0.0
mut int _master_clips=0

fn meters() list {
   "Pre-normalization peak and 300 ms RMS, then overload count before limiting."
   [_master_peak,sqrt(_master_mean),_master_clips]
}

mut bool _limit=false
mut f64 _attenuation=1.0
mut f64 _makeup=1.0

fn dynamics(bool limiter,f64 duck=0.0) {
   "Reset the buses and master between sessions."
   _limit=limiter _attenuation=1.0 _makeup=1.0 _master_mean=0.0 _master_peak=0.0 _master_clips=0
   buses.reset(duck)
}

fn status() dict {
   def info=buses.status()
   info["limiter"]=_limit info["attenuation"]=_attenuation info["meters"]=meters()
   info
}

fn mix_sounds(?ptr mix_buf, int buf_size, any active_sounds, any master_vol, any mtx, any out_rate=44100, any out_format=1, bool in_place=false) list {
   "Mix one period. The device may compact its exclusively owned queue in place."
   def frame_bytes = (out_format == 2) ? 8 : 4
   def period_frames = buf_size / frame_bytes
   if period_frames <= 0 { return [] }
   def acc = _ensure_acc(period_frames)
   if acc == 0 {
      memset(mix_buf, 0, buf_size)
      return []
   }
   memset(acc, 0, period_frames * 32)
   _lock(mtx)
   mut bool routed=false
   mut list new_actives = in_place ? active_sounds : list()
   mut int keep=0
   mut i = 0
   mut out_rate_f = out_rate + 0.0
   if out_rate_f < 1000.0 { out_rate_f = 44100.0 }
   def PI_HALF = 1.570796
   while i < active_sounds.len {
      def inst = active_sounds.get(i)
      def sound = inst.get(0)
      def cursor_i = _read_cursor(inst)
      ;; Typed: abs() on the boxed `any` pan read -0.5 as 0, so pan was
      ;; silently ignored for every sound.
      def f64 pitch = float(get_item(inst, 2, 1.0))
      def f64 vol = float(get_item(inst, 3, 1.0))
      def bool looping = bool(get_item(inst, 4, false))
      def f64 pan = float(get_item(inst, 5, 0.0))
      mut ?ptr s_ptr = 0
      mut total_frames = 0
      mut s_channels = 2
      mut s_bits = 16
      mut f64 s_rate = 44100.0
      mut s_fmt = SAMPLE_FMT_S16
      if is_list(sound) && eq(sound.get(0), "SOUND_SOURCE") {
         def data = sound.get(1)
         s_ptr = data.get("ptr")
         total_frames = data.get("total_frames")
         s_channels = data.get("channels")
         s_bits = data.get("bits")
         s_rate = data.get("rate", 44100) + 0.0
         s_fmt = _fmt_from_meta(s_bits, data.get("format_tag", 1), data.get("sample_fmt", 0))
      } else {
         s_ptr = get_item(sound, 4, 0)
         total_frames = get_item(sound, 5, 0) / 4
         s_channels = 2
         s_bits = 16
         s_rate = 44100.0
         s_fmt = SAMPLE_FMT_S16
      }
      if s_ptr == 0 || total_frames <= 0 { i += 1 continue }
      if s_channels <= 0 { s_channels = 1 }
      def gain = vol * master_vol
      mut f64 gain_l = gain
      mut f64 gain_r = gain
      if abs(pan) > 0.000001 {
         def pan_norm = (pan + 1.0) * 0.5
         gain_l = gain * cos(pan_norm * PI_HALF)
         gain_r = gain * sin(pan_norm * PI_HALF)
      }
      mut step = (pitch + 0.0) * (s_rate / out_rate_f)
      if step <= 0.000001 { step = 0.000001 }
      def fast_s16 = (s_fmt == SAMPLE_FMT_S16) && (s_channels <= 2) && (abs(step - 1.0) < 0.000001)
      def fast_f32 = (s_fmt == SAMPLE_FMT_F32) && (s_channels <= 2) && (abs(step - 1.0) < 0.000001)
      def unit_gain = (abs(gain_l - 1.0) < 0.000001) && (abs(gain_r - 1.0) < 0.000001)
      mut new_cursor = cursor_i
      ;; Spatial voices (eighth entry: a spatial.ny slab) run the band, head
      ;; and reverb-send path instead of the plain pan.
      def ?ptr room = inst.len > 7 ? inst.get(7, 0) : 0
      def int bus=inst.len>8 ? int(inst[8]) : 0
      def int route=bus>=0 && bus<=3 ? bus : 0
      if route!=0 { routed=true }
      def ptr dst=acc+route*period_frames*8
      if room && s_fmt == SAMPLE_FMT_S16 && s_channels <= 2 {
         new_cursor = spatial.mix(dst, s_ptr, s_channels, total_frames, cursor_i, period_frames, looping, step, room, master_vol, int(out_rate_f),buses.fader(route))
      } elif fast_s16 { new_cursor = _mix_one_s16(dst, s_ptr, s_channels, total_frames, cursor_i, period_frames, looping, gain_l, gain_r, unit_gain) } elif fast_f32 {
         new_cursor = _mix_one_f32(dst, s_ptr, s_channels, total_frames, cursor_i, period_frames, looping, gain_l, gain_r)
      } else {
         new_cursor = _mix_one_generic(dst, s_ptr, s_channels, s_fmt, s_bits, total_frames, cursor_i, period_frames, looping, step, gain_l, gain_r)
      }
      if looping || new_cursor < total_frames {
         _write_cursor(inst, new_cursor)
         if in_place {
            if keep!=i { new_actives[keep]=inst }
            keep+=1
         } else { new_actives = new_actives.append(inst) }
      }
      i += 1
   }
   if in_place {
      while new_actives.len>keep {
         new_actives[new_actives.len-1]=0
         _=reflect.pop(new_actives)
      }
   }
   _unlock(mtx)
   buses.process(acc,period_frames,out_rate_f,routed)
   spatial.reverb_process(acc, period_frames, int(out_rate_f))
   mut f64 trim=_makeup
   _makeup=buses.trim(_master_mean,float(period_frames)/out_rate_f)
   def f64 delta=(_makeup-trim)/float(period_frames)
   _fx_apply(acc, period_frames, int(out_rate_f))
   mut s = 0
   mut f64 power=0.0,maximum=0.0
   mut int clipped=0
   def total_samples = period_frames * 2
   while s < total_samples {
      def off = s * 4
      mut int x = _load32_s(acc, off)
      def f64 normalized=float(x)/32768.0
      power+=normalized*normalized
      if _size_of(normalized)>maximum { maximum=_size_of(normalized) }
      if s%2==0 { trim+=delta }
      x=int(float(x)*trim)
      if x>32767 || x< -32768 { clipped+=1 }
      if _limit {
         if s%2==0 {
            def f64 l=_size_of(float(x)),r=_size_of(float(_load32_s(acc,off+4))*trim)
            def f64 peak=l>r ? l : r
            _attenuation+=(1.0-_attenuation)/(0.08*out_rate_f)
            if peak*_attenuation>32440.0 { _attenuation=32440.0/peak }
         }
         x=int(float(x)*_attenuation)
      }
      if out_format == 2 {
         mut f64 fv = float(x) / 32768.0
         if fv > 1.0 { fv = 1.0 }
         if fv < -1.0 { fv = -1.0 }
         store32_f32(mix_buf, fv, s * 4)
      } else {
         store16(mix_buf, clamp_s16(x), s * 2)
      }
      s += 1
   }
   _master_peak=maximum _master_clips=clipped
   _master_mean+=(power/float(total_samples)-_master_mean)*float(period_frames)/(0.3*out_rate_f+float(period_frames))
   new_actives
}

fn get_item(any lst, int idx, any defval) any {
   "Gets item."
   if is_list(lst) && lst.len > idx { return lst.get(idx) }
   defval
}

fn clamp_s16(int v) int {
   "Implements `clamp_s16`."
   if v > 32767 { return 32767 }
   if v < -32768 { return -32768 }
   v
}

fn load16_s(?ptr p, int off) int {
   "Implements `load16_s`."
   def v = load16(p, off)
   if v > 32767 { return v - 65536 }
   v
}
