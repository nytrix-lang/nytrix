;; Blocking drivers run outside the render callback. The offline device uses
;; the identical block renderer, with no connection to a system audio server.
module core.os.sound.daw.device(open,close,healthy,render,write_mix,write_stems)
use core
use core.os.sound.daw.monitor as monitor
use core.os (thread_spawn,thread_join,file_exists)
use core.os.path as path
use core.os.sound.res as res
use core.os.sound.daw.timeline as tl
use core.tbuf (f32buf_load)
use core.os.atomic as atom
use core.os.sound.backend.io as io
use core.os.sound.source as source
use core.os.sound.daw.engine as engine

fn _worker(dict device) {
   def ptr e=device.get("engine")
   def ptr block=device.get("buffer")
   def ptr flag=device.get("status")
   def stream=device.get("stream")
   def ptr meter=device.get("meter",0)
   while atom.atomic_load(flag)==1 {
      if !engine.process(e,block,512) { atom.atomic_store(flag,-1) break }
      if meter { monitor.capture(meter,block) }
      if !io.outstream_write_frames(stream,block,512) {
         atom.atomic_store(flag,-1)
         break
      }
   }
}

fn healthy(dict device) bool {
   device.len>0 && device.get("status",0) && atom.atomic_load(device.get("status"))==1
}

fn close(dict device) {
   if device.len==0 { return }
   def ptr flag=device.get("status",0)
   if flag { atom.atomic_store(flag,0) }
   if device.get("thread",0) { _=thread_join(device.get("thread")) }
   if device.get("stream",0) { io.outstream_destroy(device.get("stream")) }
   if device.get("context",0) { io.disconnect(device.get("context")) }
   monitor.release(device.get("meter",0)) device["meter"]=0
   if device.get("buffer",0) { free(device.get("buffer")) }
   if flag { atom.atomic_free(flag) }
   if device.get("engine",0) { engine.release(device.get("engine")) }
   device["thread"]=0 device["status"]=0 device["engine"]=0
   device["buffer"]=0 device["stream"]=0 device["context"]=0
}

fn open(dict doc,int rate=48000) dict {
   def e=engine.create(rate)
   if !e { return {} }
   def state={"engine":e,"meter":rate==48000 ? monitor.create() : 0,"status":atom.atomic_i64(1),"buffer":malloc(2048),"thread":0,"stream":0,"context":0}
   if !state.get("status") || !state.get("buffer") || engine.submit(e,doc)<=0 { close(state) return {} }
   def ctx=io.connect(io.create())
   state["context"]=ctx
   if !ctx || io.get_output_device_count(ctx)<1 { close(state) return {} }
   def dev=io.get_output_device(ctx,io.get_default_output_device_index(ctx))
   def stream=io.outstream_open(io.outstream_create(dev),io.FORMAT_S16LE,rate,2,nil)
   state["stream"]=stream
   if !stream || !io.outstream_start(stream) { close(state) return {} }
   state["name"]=io.get_backend_name(ctx)
   def worker=thread_spawn(_worker,state)
   if int(worker)<=0 { close(state) return {} }
   state["thread"]=worker
   state
}

fn render(ptr e,ptr out,int frames,int block=512) bool {
   if !e || !out || frames<1 || block<1 || block>8192 { return false }
   mut pos=0
   while pos<frames {
      def n=frames-pos<block ? frames-pos : block
      if !engine.process(e,ptr_add(out,4*pos),n,false) { return false }
      pos+=n
   }
   true
}

fn _master(ptr e,ptr pcm,int frames,bool normalize,bool dither) bool {
   ;; Work in float until the final round, then compact in place. The output
   ;; cursor is always behind the input. Fixed seed makes TPDF reproducible.
   mut pos=0
   mut high=0.0
   while pos<frames {
      def n=frames-pos<512 ? frames-pos : 512
      if !engine.process(e,ptr_add(pcm,pos*8),n,false,true) { return false }
      pos+=n
   }
   mut i=0
   if normalize {
      while i<frames*2 {
         def x=float(f32buf_load(pcm,i))
         if x>high { high=x } elif x< -high { high= -x }
         i+=1
      }
   }
   def gain=normalize && high>0.0000001 ? 32112.0/high : 32767.0
   mut seed=83457
   i=0
   while i<frames*2 {
      mut v=float(f32buf_load(pcm,i))*gain
      if dither {
         seed=(seed*1664525+1013904223)&2147483647
         def r=seed
         seed=(seed*1664525+1013904223)&2147483647
         v+=float(r-seed)/2147483648.0
      }
      store16(pcm,v>=32767.0 ? 32767 : (v<= -32768.0 ? -32768 : int(v+(v>=0.0 ? 0.5 : -0.5))),i*2)
      i+=1
   }
   true
}

fn write_mix(dict doc,str file,int rate=48000,int tail_ms=1000,bool normalize=false,bool dither=false) bool {
   def ext=path.extname(file)
   if (ext!=".wav" && ext!=".flac" && ext!=".ogg") || file_exists(file) || tail_ms<0 || tail_ms>10000 { return false }
   def e=engine.create(rate)
   if !e { return false }
   defer { engine.release(e) }
   def n=engine.submit(e,doc)
   if n<1 || !engine.command(e,engine.PLAY) { return false }
   def total=n+int(tail_ms*rate/1000)
   def mastering=normalize || dither
   def ptr pcm=malloc((mastering ? 8 : 4)*total)
   if !pcm { return false }
   defer { free(pcm) }
   if mastering {
      if !_master(e,pcm,total,normalize,dither) { return false }
   } elif !render(e,pcm,total) { return false }
   if ext!=".wav" { return res.write_encoded(file,pcm,total,rate,ext==".ogg") }
   source.write_wav(source.make_memory_source(pcm,4*total,2,rate,16),file)
}

fn write_stems(dict doc,str file,int rate=48000,int tail_ms=1000,bool normalize=false,bool dither=false) bool {
   "Render one post-fader stem per track, including its own effect return."
   def parts=path.splitext(file)
   def song=tl.decode(tl.encode(doc))
   if song.len==0 { return false }
   mut files=[]
   for i in range(tl.TRACKS) {
      def name=parts[0]+"-"+to_str(i+1)+parts[1]
      if file_exists(name) { return false }
      files=files.append(name)
   }
   for i in range(tl.TRACKS) {
      for j in range(tl.TRACKS) {
         def t=song["tracks"][j]
         t["solo"]=i==j
         t["mute"]=false
      }
      if !write_mix(song,files[i],rate,tail_ms,normalize,dither) { return false }
   }
   true
}
