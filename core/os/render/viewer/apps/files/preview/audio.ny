;; Bounded waveform analysis runs on the preview worker. Playback has a
;; separate owner so opening, writing and closing a device never stall a frame.
module core.os.render.viewer.apps.files.preview.audio(decode, play, stop, poll, close, export_clip, poll_export)
use core
use core.math (min, max)
use core.os (thread_spawn, thread_join)
use core.os.atomic as atom
use core.os.sound.stream as stream
use core.os.sound.source as source
use core.os.render.viewer.apps.files.ops.staging as stage
use core.os.path as path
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

fn _render_samples(ptr target,any pcm,int pos,int count,int channels,int first,int last,f64 gain) {
   for i in range(count*channels) {
      def raw=load16(pcm,(pos*channels+i)*2)
      def signed=raw>32767 ? raw-65536 : raw
      def at=pos+int(i/channels)
      def fade=min(256,min(at-first,last-1-at))
      store16(target,int(signed*fade*gain)&65535,i*2)
   }
}

fn _clip(dict item,int first,int last,f64 gain) dict {
   def total=int(item.get("frames",0))
   def channels=int(item.get("channels",0))
   def end=last<0 ? total : min(total,last)
   if item.get("kind")!="Audio" || (channels!=1 && channels!=2) || first<0 || first>=end ||
   !(gain>=0.0 && gain<=1.0) || total>item.get("pcm","").len/(channels*2) { return {} }
   {"item":item,"start":first,"end":end,"gain":gain}
}

fn _write_clip(dict job) str {
   def item=job["item"]
   def channels=int(item["channels"])
   def first=int(job["start"]),last=int(job["end"])
   def size=(last-first)*channels*2
   def ptr pcm=malloc(size)
   if !pcm { return "" }
   defer { free(pcm) }
   _render_samples(pcm,item["pcm"],first,last-first,channels,first,last,float(job["gain"])/256.0)
   def wav=source.wav_bytes(source.make_memory_source(pcm,size,channels,int(item["rate"]),16))
   if wav.len==0 { return "" }
   def parts=path.splitext(job["file"])
   stage.write_new(to_str(parts[0])+" (edit).wav",wav)
}

fn _export_worker(dict job) {
   job["output"]=_write_clip(job)
   atom.atomic_store(job["done"],1)
}

fn export_clip(str file,dict item,int first,int last,f64 gain) dict {
   def job=_clip(item,first,last,gain)
   if job.len==0 || file=="" { return {} }
   def done=atom.atomic_i64()
   if !done { return {} }
   job["done"]=done
   job["file"]=file
   def thread=thread_spawn(_export_worker,job)
   if int(thread)>0 { return {"thread":thread,"job":job} }
   atom.atomic_free(done)
   {}
}

fn poll_export(dict state,bool wait=false) list {
   if !state.get("thread",0) { return [] }
   def job=state["job"]
   if !wait && atom.atomic_load(job["done"])==0 { return [] }
   _=thread_join(state["thread"])
   atom.atomic_free(job["done"])
   state["thread"]=0
   [job.get("output","")]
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
   def frames = int(job.get("end"))
   def start = int(job.get("start"))
   def gain = float(job.get("gain")) / 256.0
   def pcm = item.get("pcm")
   def ptr scratch = malloc(2048)
   if !scratch { return false }
   defer { free(scratch) }
   mut pos = start
   while pos < frames && atom.atomic_load(job.get("stop")) == 0 {
      def int n = frames - pos > 512 ? 512 : frames - pos
      _render_samples(scratch,pcm,pos,n,channels,start,frames,gain)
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

fn play(dict item,int first=0,int last=-1,f64 gain=0.25) dict {
   def job=_clip(item,first,last,gain)
   if job.len==0 { return {} }
   for key in ["stop","cursor","status"] { job[key]=atom.atomic_i64() }
   if job.get("stop") && job.get("cursor") && job.get("status") {
      atom.atomic_store(job.get("cursor"),first)
      def thread = thread_spawn(_worker, job)
      if int(thread) > 0 { return {"thread":thread, "job":job, "cursor":first} }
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
