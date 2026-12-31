;; Keywords: sound backend alsa os
;; ALSA sound backend for Linux audio playback.
;; References:
;; - core.os.sound.backend
;; - core.os
module core.os.sound.backend.alsa(input_open,input_close,input_read,is_available, init, shutdown, stream_open, stream_start, stream_stop, write)
use core
use core.mem (cstr)
use core.dict
use core.common as common
use core.os.sound.diag as sound_debug
use core.os.sound.backend.shared as backend_shared

#linux {
   #link "libasound.so"
   extern "asound" {
      fn snd_pcm_open(ptr pcmp, ptr name, i32 stream, i32 mode) i32
      fn snd_pcm_set_params(ptr pcm, i32 format, i32 access, u32 channels, u32 rate, i32 soft_resample, u32 latency) i32
      fn snd_pcm_close(ptr pcm) i32
      fn snd_pcm_prepare(ptr pcm) i32
      fn snd_pcm_drain(ptr pcm) i32
      fn snd_pcm_readi(ptr pcm, ptr buffer, u64 size) i64
      fn snd_pcm_writei(ptr pcm, ptr buffer, u64 size) i64
      fn snd_pcm_recover(ptr pcm, i32 err, i32 silent) i32
   }
} #else {
   fn snd_pcm_open(..._args) int {
      "Runs the snd pcm open operation."
      return -1
   }
   fn snd_pcm_set_params(..._args) int {
      "Runs the snd pcm set params operation."
      return -1
   }
   fn snd_pcm_close(any _pcm) int {
      "Runs the snd pcm close operation."
      0
   }
   fn snd_pcm_prepare(any _pcm) int {
      "Runs the snd pcm prepare operation."
      return -1
   }
   fn snd_pcm_drain(any _pcm) int {
      "Runs the snd pcm drain operation."
      0
   }
   fn snd_pcm_writei(..._args) int {
      "Runs the snd pcm writei operation."
      return -1
   }
   fn snd_pcm_recover(..._args) int {
      "Runs the snd pcm recover operation."
      return -1
   }
} #endif
def SND_PCM_STREAM_PLAYBACK = 0
def SND_PCM_FORMAT_S16_LE = 2
def SND_PCM_FORMAT_FLOAT_LE = 14
def SND_PCM_ACCESS_RW_INTERLEAVED = 3

fn is_available() bool {
   "Returns whether the ALSA backend is available on this host."
   backend_shared.probe_linux_library("libasound.so", "snd_pcm_open") == 1
}

fn _push_unique(list lst, any item) list {
   if !is_str(item) || item.len == 0 { return lst }
   mut i = 0
   while i < lst.len {
      if eq(lst.get(i), item) { return lst }
      i += 1
   }
   lst = lst.append(item)
   lst
}

fn _build_candidates(any dev_id) list {
   mut out = list()
   out = _push_unique(out, dev_id)
   out = _push_unique(out, "pipewire")
   out = _push_unique(out, "pulse")
   out = _push_unique(out, "default")
   out = _push_unique(out, "sysdefault")
   out = _push_unique(out, "front")
   out = _push_unique(out, "plughw:0,0")
   out = _push_unique(out, "hw:0,0")
   out
}

fn _latency_us() int { common.env_int_clamped("NY_AUDIO_ALSA_LATENCY_MS", 120, 20, 2000) * 1000 }

fn init(any ctx) any {
   "Registers the ALSA backend in the shared audio context."
   backend_shared.init_output_device(ctx, is_available(), "ALSA Default", "default")
}

fn shutdown(any ctx) any {
   "Shuts down ALSA backend state stored in `ctx`."
   if ctx { return ctx }
   0
}

fn stream_open(any stream) any {
   "Opens an ALSA playback stream for the provided stream dictionary."
   if !is_available() { return false }
   def device = stream.get("device")
   mut dev_id = common.env_trim("NY_AUDIO_ALSA_DEVICE")
   if !dev_id { dev_id = "" }
   if dev_id.len == 0 {
      dev_id = is_dict(device) ? device.get("id", "") : ""
      if !is_str(dev_id) || dev_id.len == 0 || eq(dev_id, "default") { dev_id = "" }
   }
   def format = stream.get("format", 1)
   mut alsa_fmt = SND_PCM_FORMAT_S16_LE
   mut bits = 16
   if format != 1 {
      alsa_fmt = SND_PCM_FORMAT_FLOAT_LE
      bits = 32
   }
   def rate = stream.get("sample_rate")
   def channels = stream.get("channels")
   def pcm_ptr = malloc(8)
   if !pcm_ptr { return false }
   mut ?ptr opened = 0
   mut chosen = ""
   mut tries = _build_candidates(dev_id)
   mut i = 0
   while i < tries.len && opened == 0 {
      def cand = tries.get(i)
      def cand_c = cstr(cand)
      if !cand_c {
         i += 1
         continue
      }
      if sound_debug.enabled() { print(f"ALSA: trying device '{cand}' (ptr={pcm_ptr})") }
      def rc = snd_pcm_open(pcm_ptr, cand_c, SND_PCM_STREAM_PLAYBACK, 0)
      if sound_debug.enabled() { print(f"ALSA: snd_pcm_open returned {rc}") }
      if rc >= 0 {
         mut ?ptr pcm = load64(pcm_ptr, 0)
         if sound_debug.enabled() { print(f"ALSA: pcm handle = {pcm}") }
         if pcm != 0 {
            def serr = snd_pcm_set_params(pcm, alsa_fmt, SND_PCM_ACCESS_RW_INTERLEAVED, channels, rate, 1, _latency_us())
            if serr >= 0 {
               opened = pcm
               chosen = cand
            } else {
               if sound_debug.enabled() { print(f"ALSA: snd_pcm_set_params failed for '{cand}': {serr}") }
               snd_pcm_close(pcm)
            }
         }
      } else {
         if sound_debug.enabled() { print(f"ALSA: snd_pcm_open failed for '{cand}': {rc}") }
      }
      i += 1
   }
   free(pcm_ptr)
   if opened == 0 { return false }
   if sound_debug.enabled() { print(f"ALSA: opened '{chosen}' @ {rate}Hz ch={channels}") }
   stream = stream.set("handle", opened)
   stream = stream.set("alsa_device", chosen)
   stream = stream.set("bits_per_sample", bits)
   stream
}

fn stream_start(any stream) bool {
   "Prepares an ALSA playback stream for writes."
   mut ?ptr pcm = stream.get("handle")
   if !pcm { return false }
   snd_pcm_prepare(pcm) >= 0
}

fn stream_stop(any stream) any {
   "Drains and closes an ALSA playback stream."
   mut ?ptr pcm = stream.get("handle")
   if pcm { snd_pcm_drain(pcm) }
   if pcm { snd_pcm_close(pcm) }
   stream = stream.set("handle", 0)
}

fn write(any pcm, any buf, int frames, int frame_bytes=4) bool {
   "Writes interleaved audio frames to ALSA, recovering transient write errors when possible."
   if !pcm { return false }
   mut ?ptr pcm_handle = pcm
   mut ptr = buf
   mut left = frames
   mut fb = frame_bytes
   if fb <= 0 { fb = 4 }
   while left > 0 {
      def written = snd_pcm_writei(pcm_handle, ptr, left)
      if written < 0 {
         def rec = snd_pcm_recover(pcm_handle, int(written), 0)
         if rec < 0 { return false }
         continue
      }
      if written == 0 { return false }
      left = left - written
      if left > 0 { ptr = ptr_add(ptr, written * fb) }
   }
   true
}

;; Nonblocking capture for 20 ms mono speech packets. No stream is opened
;; until the caller explicitly requests it.
fn input_open(str device="default",int rate=16000) ptr {
   if rate!=16000 && rate!=48000 { return 0 }
   #linux {
      def ptr out=zalloc(8)
      if !out { return 0 }
      defer { free(out) }
      if snd_pcm_open(out,cstr(device),1,1)<0 { return 0 }
      def ptr pcm=load64(out,0)
      if !pcm { return 0 }
      if snd_pcm_set_params(pcm,SND_PCM_FORMAT_S16_LE,SND_PCM_ACCESS_RW_INTERLEAVED,1,rate,1,60000)<0 {
         _=snd_pcm_close(pcm)
         return 0
      }
      return pcm
   } #endif
   0
}

fn input_read(ptr pcm,ptr buffer,int frames) int {
   if !pcm || !buffer || frames<1 || frames>320 { return -1 }
   #linux {
      def int read=int(snd_pcm_readi(pcm,buffer,frames))
      if read== -11 { return 0 }
      if read<0 && snd_pcm_recover(pcm,read,1)>=0 { return 0 }
      return read
   } #endif
   -1
}

fn input_close(ptr pcm) {
   #linux { if pcm { _=snd_pcm_close(pcm) } } #endif
}
