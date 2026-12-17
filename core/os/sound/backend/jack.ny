;; Keywords: sound backend jack os
;; JACK sound backend probing and playback integration.
;; References:
;; - core.os.sound.backend
;; - core.os
module core.os.sound.backend.jack(is_available, init, shutdown, stream_open, stream_start, stream_stop, write)
use core
use core.mem (cstr)
use core.dict
use core.os.time
use core.common as common
use core.os.sound.backend.shared as backend_shared

#linux {
   #link "libjack.so.0"
   extern "jack" {
      fn jack_set_callback(ptr client,fnptr cb,ptr userdata) i32 as "jack_set_process_callback"
      fn jack_ringbuffer_free(ptr ring)
      fn jack_get_buffer_size(ptr client) u32
      fn jack_get_sample_rate(ptr client) u32
      fn jack_ringbuffer_create(u64 bytes) ptr
      fn jack_get_ports(ptr client,ptr names,ptr types,u64 flags) ptr
      fn jack_port_name(ptr port) ptr
      fn jack_connect(ptr client,ptr source,ptr target) i32
      fn jack_free(ptr value)
      fn jack_ringbuffer_read_space(ptr ring) u64
      fn jack_ringbuffer_read(ptr ring,ptr dest,u64 bytes) u64
      fn jack_port_get_buffer(ptr port,u32 frames) ptr
      fn jack_client_open(ptr name,u32 options,ptr status) ptr
      fn jack_client_close(ptr client) i32
      fn jack_port_register(ptr client,ptr name,ptr audio_type,u64 flags,u64 bytes) ptr
      fn jack_activate(ptr client) i32
      fn jack_deactivate(ptr client) i32
      fn jack_ringbuffer_write_space(ptr ring) u64
      fn jack_ringbuffer_write(ptr ring,ptr src,u64 bytes) u64
   }
} #else {
   fn jack_set_callback(..._args) i32 { -1 }
   fn jack_ringbuffer_free(any _rb) any {
      "Runs the jack ringbuffer free operation."
      0
   }
   fn jack_get_buffer_size(any _client) int {
      "Runs the jack get buffer size operation."
      0
   }
   fn jack_ringbuffer_create(any _bytes) any {
      "Runs the jack ringbuffer create operation."
      0
   }
   fn jack_get_ports(..._args) any {
      "Runs the jack get ports operation."
      0
   }
   fn jack_port_name(any _port) any {
      "Runs the jack port name operation."
      0
   }
   fn jack_connect(..._args) int {
      "Runs the jack connect operation."
      return -1
   }
   fn jack_free(any _ptr) any {
      "Runs the jack free operation."
      0
   }
   fn jack_ringbuffer_read_space(any _rb) int {
      "Runs the jack ringbuffer read space operation."
      0
   }
   fn jack_ringbuffer_read(..._args) int {
      "Runs the jack ringbuffer read operation."
      0
   }
   fn jack_port_get_buffer(..._args) any {
      "Runs the jack port get buffer operation."
      0
   }
   fn jack_client_open(..._args) any {
      "Runs the jack client open operation."
      0
   }
   fn jack_client_close(any _client) int {
      "Runs the jack client close operation."
      0
   }
   fn jack_port_register(..._args) any {
      "Runs the jack port register operation."
      0
   }
   fn jack_activate(any _client) int {
      "Runs the jack activate operation."
      return -1
   }
   fn jack_deactivate(any _client) int {
      "Runs the jack deactivate operation."
      0
   }
   fn jack_ringbuffer_write_space(any _rb) int {
      "Runs the jack ringbuffer write space operation."
      0
   }
   fn jack_ringbuffer_write(..._args) int {
      "Runs the jack ringbuffer write operation."
      0
   }
   fn jack_get_sample_rate(any _client) int { 0 }
}

#endif
def JACK_NO_START_SERVER = 0x01
def JACK_PORT_IS_INPUT = 0x1
def JACK_PORT_IS_OUTPUT = 0x2
def JACK_PORT_IS_PHYSICAL = 0x4
def JACK_DEFAULT_AUDIO_TYPE = "32 bit float mono audio"
def FORMAT_S16LE = 1
def FORMAT_FLOAT32LE = 2
def _ST_CLIENT = 0
def _ST_RB = 8
def _ST_PORTS = 16
def _ST_CHANNELS = 24
def _ST_FORMAT = 32
def _ST_SCRATCH = 40
def _ST_SCRATCH_SAMPLES = 48
def _ST_WRITE_TMP = 56
def _ST_WRITE_TMP_SAMPLES = 64
def _ST_SIZE = 72
def _WRITE_TMP_SAMPLES = 4096
def _RB_MIN_BYTES = 16384
mut _lib = 0
mut _avail = -1

fn _state_free(any st) any {
   if st == 0 { return nil }
   def rb = load64(st, _ST_RB)
   if rb != 0 { jack_ringbuffer_free(rb) }
   def ports = load64(st, _ST_PORTS)
   if ports != 0 { free(ports) }
   def scratch = load64(st, _ST_SCRATCH)
   if scratch != 0 { free(scratch) }
   def write_tmp = load64(st, _ST_WRITE_TMP)
   if write_tmp != 0 { free(write_tmp) }
   free(st)
}

fn _state_new(any client, int channels, int format) any {
   def st = malloc(_ST_SIZE)
   if st == 0 { return 0 }
   memset(st, 0, _ST_SIZE)
   store64(st, client, _ST_CLIENT)
   store64(st, channels, _ST_CHANNELS)
   store64(st, format, _ST_FORMAT)
   def ports = malloc(channels * 8)
   if ports == 0 {
      free(st)
      return 0
   }
   memset(ports, 0, channels * 8)
   store64(st, ports, _ST_PORTS)
   mut period = jack_get_buffer_size(client)
   if period < 64 { period = 1024 }
   mut rb_bytes = period * channels * 4 * 16
   if rb_bytes < _RB_MIN_BYTES { rb_bytes = _RB_MIN_BYTES }
   def rb = jack_ringbuffer_create(rb_bytes)
   if rb == 0 {
      _state_free(st)
      return 0
   }
   store64(st, rb, _ST_RB)
   def scratch_samples = (period<8192 ? 8192 : period) * channels
   def scratch = malloc(scratch_samples * 4)
   if scratch == 0 {
      _state_free(st)
      return 0
   }
   store64(st, scratch, _ST_SCRATCH)
   store64(st, scratch_samples, _ST_SCRATCH_SAMPLES)
   def write_tmp = malloc(_WRITE_TMP_SAMPLES * 4)
   if write_tmp == 0 {
      _state_free(st)
      return 0
   }
   store64(st, write_tmp, _ST_WRITE_TMP)
   store64(st, _WRITE_TMP_SAMPLES, _ST_WRITE_TMP_SAMPLES)
   st
}

fn _connect_outputs(ptr client, ptr st) any {
   if client == 0 || st == 0 { return nil }
   mut targets = jack_get_ports(client, 0, 0, JACK_PORT_IS_PHYSICAL | JACK_PORT_IS_INPUT)
   if targets == 0 { targets = jack_get_ports(client, 0, 0, JACK_PORT_IS_INPUT) }
   if targets == 0 { return nil }
   def channels = load64(st, _ST_CHANNELS)
   def ports = load64(st, _ST_PORTS)
   mut ch = 0
   while ch < channels {
      def dst = load64(targets, ch * 8)
      if dst == 0 { break }
      def port = load64(ports, ch * 8)
      if port == 0 { break }
      def src_name = jack_port_name(port)
      if src_name != 0 { jack_connect(client, src_name, dst) }
      ch += 1
   }
   jack_free(targets)
}

fn _process_cb(u32 nframes, ptr st) i32 {
   if !st { return 0 }
   def int channels = load64(st, _ST_CHANNELS)
   if channels <= 0 { return 0 }
   def ptr ports = load64(st, _ST_PORTS)
   if ports == 0 { return 0 }
   def int frames = int(nframes)
   if frames <= 0 { return 0 }
   def ptr rb = load64(st, _ST_RB)
   def ptr scratch = load64(st, _ST_SCRATCH)
   def int total_samples = frames * channels
   def int want_bytes = total_samples * 4
   if total_samples>load64(st,_ST_SCRATCH_SAMPLES) {
      mut channel=0
      while channel<channels {
         def ptr buffer=jack_port_get_buffer(load64(ports,channel*8),nframes)
         if buffer { memset(buffer,0,frames*4) }
         channel+=1
      }
      return 0
   }
   mut int read_bytes = 0
   if rb != 0 && scratch != 0 {
      read_bytes = jack_ringbuffer_read_space(rb)
      if read_bytes > want_bytes { read_bytes = want_bytes }
      if read_bytes > 0 { jack_ringbuffer_read(rb, scratch, read_bytes) }
      if read_bytes < want_bytes { memset(ptr_add(scratch, read_bytes), 0, want_bytes - read_bytes) }
   }
   mut int ch = 0
   while ch < channels {
      def ptr port = load64(ports, ch * 8)
      if port != 0 {
         def ptr out = jack_port_get_buffer(port, frames)
         if out != 0 {
            if scratch == 0 || read_bytes == 0 { memset(out, 0, frames * 4) } else {
               mut int f = 0
               while f < frames {
                  def int in_off = ((f * channels) + ch) * 4
                  store32_f32(out, load32_f32(scratch, in_off), f * 4)
                  f += 1
               }
            }
         }
      }
      ch += 1
   }
   0
}

fn is_available() bool {
   "Returns whether the JACK backend is available on this host."
   def state = backend_shared.probe_linux_library_once(_avail, _lib, "libjack.so.0", "jack_client_open")
   _avail, _lib = state.get(0), state.get(1)
   _avail == 1
}

fn init(any ctx) any {
   "Initializes JACK backend and appends default JACK device."
   backend_shared.init_output_device(ctx, is_available(), "JACK Default", "jack")
}

fn shutdown(any ctx) any {
   "Shuts down JACK backend global state."
   if ctx { return 0 }
   0
}

fn stream_open(any stream) any {
   "Opens JACK client, registers output ports, and installs process callback."
   if !is_available() { return false }
   mut channels = stream.get("channels", 2)
   if channels <= 0 { channels = 2 }
   if channels > 8 { channels = 8 }
   mut format = stream.get("format", FORMAT_S16LE)
   if format != FORMAT_FLOAT32LE { format = FORMAT_S16LE }
   def rate = stream.get("sample_rate", 48000)
   mut name = common.env_trim("NY_AUDIO_JACK_CLIENT")
   if !name || name.len == 0 { name = "nytrix" }
   def status_ptr = malloc(8)
   if status_ptr == 0 { return false }
   store32(status_ptr, 0, 0)
   def client = jack_client_open(cstr(name), JACK_NO_START_SERVER, status_ptr)
   free(status_ptr)
   if client == 0 { return false }
   if jack_get_sample_rate(client)!=rate { jack_client_close(client) return false }
   def st = _state_new(client, channels, format)
   if st == 0 {
      jack_client_close(client)
      return false
   }
   if jack_set_callback(client, _process_cb, st) != 0 {
      _state_free(st)
      jack_client_close(client)
      return false
   }
   def ports = load64(st, _ST_PORTS)
   mut i = 0
   while i < channels {
      def pname = f"out_{i + 1}"
      def port = jack_port_register(client, cstr(pname), cstr(JACK_DEFAULT_AUDIO_TYPE), JACK_PORT_IS_OUTPUT, 0)
      if port == 0 {
         _state_free(st)
         jack_client_close(client)
         return false
      }
      store64(ports, port, i * 8)
      i += 1
   }
   stream = stream.set("handle", st)
   stream = stream.set("bits_per_sample", (format == FORMAT_FLOAT32LE) ? 32 : 16)
   stream = stream.set("sample_rate", rate)
   stream
}

fn stream_start(any stream) bool {
   "Activates JACK processing and auto-connects output ports."
   def ptr st=stream.get("handle",0)
   if !st { return false }
   def ptr client=load64(st,_ST_CLIENT)
   if jack_activate(client)!=0 { return false }
   _connect_outputs(client,st)
   true
}

fn stream_stop(any stream) {
   "Deactivates and closes JACK stream resources."
   def ptr st=stream.get("handle",0)
   if !st { return }
   stream["handle"]=0
   def ptr client=load64(st,_ST_CLIENT)
   _=jack_deactivate(client)
   _=jack_client_close(client)
   _state_free(st)
}

fn write(ptr st,ptr buf,int frames,int frame_bytes=4) bool {
   "Converts interleaved S16/F32 frames to float and writes into JACK ringbuffer."
   if !st || !buf { return false }
   if frames<=0 { return true }
   def ptr rb = load64(st, _ST_RB)
   def int channels = load64(st, _ST_CHANNELS)
   def int format = load64(st, _ST_FORMAT)
   def ptr tmp = load64(st, _ST_WRITE_TMP)
   def int tmp_samples = load64(st, _ST_WRITE_TMP_SAMPLES)
   if rb == 0 || channels <= 0 || tmp == 0 || tmp_samples <= 0 || frame_bytes!=channels*(format==FORMAT_FLOAT32LE ? 4 : 2) { return false }
   def int total_samples = frames * channels
   mut int done = 0
   mut int deadline=0
   while done < total_samples {
      def int writable = int(jack_ringbuffer_write_space(rb)) / 4
      if writable<=0 {
         def int now=ticks()
         if deadline==0 { deadline=now+500000000 }
         if now>=deadline { return false }
         msleep(2)
         continue
      }
      deadline=0
      mut int chunk = total_samples - done
      if chunk > writable { chunk = writable }
      if chunk > tmp_samples { chunk = tmp_samples }
      mut int i = 0
      if format == FORMAT_FLOAT32LE {
         while i < chunk {
            def x = load32_f32(buf, (done + i) * 4)
            store32_f32(tmp, x, i * 4)
            i += 1
         }
      } else {
         while i < chunk {
            mut int s = load16(buf, (done + i) * 2)
            if s > 32767 { s = s - 65536 }
            store32_f32(tmp, (s + 0.0) / 32768.0, i * 4)
            i += 1
         }
      }
      def int need = chunk * 4
      def int wrote = jack_ringbuffer_write(rb, tmp, need)
      if wrote<=0 || wrote%4!=0 { return false }
      done += wrote / 4
   }
   true
}
