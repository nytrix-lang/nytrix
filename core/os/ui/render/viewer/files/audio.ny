;; Bounded waveform analysis runs on the preview worker. Playback has a
;; separate owner so opening, writing and closing a device never stall a frame.
module core.os.ui.render.viewer.files.audio(decode, play, stop, poll, close)
use core
use core.math (min, max)
use core.os (thread_spawn, thread_join)
use core.os.atomic as atom
use core.os.sound.stream as stream
use core.os.sound.backend.io as device

fn decode(str path, ptr stop=0) dict {
   def item = stream.read_preview(path, 15, stop)
   if !item.contains("pcm") { return {} }
   def pcm = item.get("pcm")
   def channels = int(item.get("channels"))
   def frames = int(item.get("frames"))
   def int bins = frames < 360 ? frames : 360
   mut peaks = []
   mut i = 0
   mut int b = 0
   while b < bins {
      if stop && atom.atomic_load(stop) != 0 { return {} }
      def int end = int((b + 1) * frames / bins) * channels
      mut peak = 0
      while i < end {
         def sample = load16(pcm, i * 2)
         def magnitude = sample > 32767 ? 65536 - sample : sample
         if magnitude > peak { peak = magnitude }
         i += 1
      }
      peaks = peaks.append(float(peak) / 32768.0)
      b += 1
   }
   item["kind"] = "Audio"
   item["peaks"] = peaks
   item
}

fn _output(dict job) bool {
   def item = job.get("item")
   def context = device.connect(device.create())
   if !context { return false }
   defer { _ = device.disconnect(context) }
   if device.get_output_device_count(context) < 1 { return false }
   def target = device.get_output_device(context, device.get_default_output_device_index(context))
   if !target { return false }
   def channels = int(item.get("channels"))
   def rate = int(item.get("rate"))
   def out = device.outstream_open(device.outstream_create(target), device.FORMAT_S16LE, rate, channels, nil)
   if !out { return false }
   defer { _ = device.outstream_destroy(out) }
   if !device.outstream_start(out) { return false }
   def frames = int(item.get("frames"))
   def pcm = item.get("pcm")
   def ptr scratch = malloc(2048)
   if !scratch { return false }
   defer { free(scratch) }
   mut pos = 0
   while pos < frames && atom.atomic_load(job.get("stop")) == 0 {
      def int n = frames - pos > 512 ? 512 : frames - pos
      ;; Fixed preview gain and a short fade at both edges.
      mut i = 0
      while i < n * channels {
         def index = pos * channels + i
         def raw = load16(pcm, index * 2)
         def signed = raw > 32767 ? raw - 65536 : raw
         def edge = min(256, min(pos + int(i / channels), frames - 1 - pos - int(i / channels)))
         store16(scratch, int(signed * edge / 1024) & 65535, i * 2)
         i += 1
      }
      if !device.outstream_write_frames(out, scratch, n) { return false }
      pos += n
      atom.atomic_store(job.get("cursor"), pos)
   }
   true
}

fn _worker(dict job) {
   def ok = _output(job)
   atom.atomic_store(job.get("status"), ok ? 1 : -1)
}

fn _release(dict job) {
   for field in ["cursor", "stop", "status"] { atom.atomic_free(job.get(field)) }
}

fn play(dict item) dict {
   if item.get("kind") != "Audio" { return {} }
   def job = {"item":item, "stop":atom.atomic_i64(), "cursor":atom.atomic_i64(), "status":atom.atomic_i64()}
   if job.get("stop") && job.get("cursor") && job.get("status") {
      def thread = thread_spawn(_worker, job)
      if int(thread) > 0 { return {"thread":thread, "job":job, "cursor":0} }
   }
   _release(job)
   return {}
}

fn stop(dict state) {
   if state.get("thread", 0) { atom.atomic_store(state.get("job").get("stop"), 1) }
}

fn close(dict state) {
   if !state.get("thread", 0) { return }
   stop(state)
   _ = thread_join(state.get("thread"))
   _release(state.get("job"))
   state["thread"] = 0
}

fn poll(dict state) int {
   if !state.get("thread", 0) { return 1 }
   def job = state.get("job")
   def status = int(atom.atomic_load(job.get("status")))
   state["cursor"] = atom.atomic_load(job.get("cursor"))
   if status != 0 { close(state) }
   status
}
