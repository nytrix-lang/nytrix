;; Blocking drivers run outside the render callback. The offline device uses
;; the identical block renderer, with no connection to a system audio server.
module core.os.sound.daw.device(open,close,healthy,pending,output_name,cancel_startup_tone,service,insert_status,parameter,save_insert,insert_event,insert_latency,insert_parameters,insert_instance,send_ump,reset_ump,render,write_mix,write_stems)
use core
use core.common as common
use core.os.sound.daw.monitor as monitor
use core.os (os,msleep,ticks,thread_spawn,thread_join,file_exists)
use core.os.path as path
use core.os.sound.res as res
use core.os.sound.daw.timeline as tl
use core.tbuf (f32buf_load)
use core.os.atomic as atom
use core.os.sound.backend.io as io
use core.os.sound.source as source
use core.os.sound.daw.engine as engine
use core.os.sound.daw.plugin.insert as insert
use core.os.sound.daw.plugin.chain as graph
use core.os.sound.daw.plugin.config as plugin_config
use core.os.sound.daw.plugin.block as fx_block
use core.os.sound.daw.plugin.notes as notes
use core.os.sound.daw.plugin.trackbuffer as trackbuf
use core.os.sound.daw.startup as tone

fn _render_rack(ptr e,ptr raw,ptr pcm,ptr captured,ptr clock,ptr tracks) bool {
   if !tracks {
      if !engine.process(e,pcm,512,true,true,captured,clock) { return false }
      graph.process(raw,pcm,512,captured,clock)
      return true
   }
   mut int first=0
   while first<512 {
      def ptr slice=ptr_add(pcm,8*first)
      mut ptr timing=0
      if clock { timing=ptr_add(clock,4*first) }
      if !engine.process(e,slice,trackbuf.frames,true,true,captured,timing,tracks) { return false }
      graph.finish_tracks(raw,tracks,captured,first)
      first+=trackbuf.frames
   }
   graph.align_master_clock(raw,clock,512)
   graph.process(raw,pcm,512,0,clock)
   true
}

fn _worker(dict device) {
   def ptr e=device.get("engine")
   def ptr block=device.get("buffer")
   def ptr flag=device.get("status")
   def ptr meter=device.get("meter",0)
   def int rate=int(device.get("rate",48000))
   def list choices=device.get("choices",[""])
   mut context=nil
   mut stream=nil
   for choice in choices {
      if atom.atomic_load(flag)!=2 { break }
      def ctx=choice=="" ? io.connect(io.create()) : io.connect_backend(io.create(),choice)
      if !ctx { continue }
      if atom.atomic_load(flag)!=2 || io.get_output_device_count(ctx)<1 { io.disconnect(ctx) continue }
      def dev=io.get_output_device(ctx,io.get_default_output_device_index(ctx))
      def opened=io.outstream_open(io.outstream_create(dev),io.FORMAT_S16LE,rate,2,nil)
      if opened && io.outstream_start(opened) {
         context=ctx stream=opened
         break
      }
      if opened { io.outstream_destroy(opened) }
      io.disconnect(ctx)
   }
   if !stream { atom.atomic_store(flag,-1) return }
   defer { io.outstream_destroy(stream) io.disconnect(context) }
   atom.atomic_store(flag,int(context.get("backend",0)),8)
   def dict effects=device.get("chain",{})
   def ptr chain=effects.get("raw",0)
   def ptr scratch=device.get("insert_pcm",0)
   def ptr clock=device.get("automation_clock",0)
   def ptr captured=device.get("instrument",0)
   def ptr tracks=graph.track_buffer(chain)
   graph.start(chain)
   if !atom.atomic_compare_exchange(flag,2,1) { graph.stop(chain) return }
   mut int tone_at=0
   while atom.atomic_load(flag)==1 {
      if chain {
         mut ptr active_notes=0
         if captured && graph.status(effects)==1 { active_notes=captured }
         if !_render_rack(e,chain,scratch,active_notes,clock,tracks) { atom.atomic_store(flag,-1) break }
         fx_block.pcm16(scratch,block,512)
      } elif !engine.process(e,block,512) { atom.atomic_store(flag,-1) break }
      if atom.atomic_load(flag,16)==1 {
         tone_at=tone.mix(block,rate,tone_at,512)
         if tone_at>=tone.frames(rate) { atom.atomic_store(flag,0,16) }
      }
      if meter { monitor.capture(meter,block) }
      if !io.outstream_write_frames(stream,block,512) {
         atom.atomic_store(flag,-1)
         break
      }
   }
   graph.stop(chain)
}

fn healthy(dict device) bool {
   device.len>0 && device.get("status",0) && atom.atomic_load(device.get("status"))==1
}

fn pending(dict device) bool {
   device.len>0 && device.get("status",0) && atom.atomic_load(device.get("status"))==2
}

fn output_name(dict device) str {
   def names=["none","pulse","alsa","winmm","jack","pipewire","coreaudio","wasapi"]
   def ptr flag=device.get("status",0)
   flag ? names.get(int(atom.atomic_load(flag,8)),"none") : "none"
}

fn cancel_startup_tone(dict device) {
   def ptr flag=device.get("status",0)
   if flag { atom.atomic_store(flag,0,16) }
}

fn service(dict device) {
   if device.len==0 { return }
   for handle in device.get("chain",{}).get("handles",[]) { insert.service(handle) }
}

fn insert_status(dict device,int slot_index=0) int { device.len==0 ? 0 : graph.status(device.get("chain",{}),slot_index) }

fn insert_latency(dict device) int { device.len==0 ? 0 : graph.latency(device.get("chain",{})) }

fn insert_event(dict device,int slot_index=0) dict { device.len==0 ? {} : insert.event(graph.slot(device.get("chain",{}),slot_index)) }

fn insert_parameters(dict device,int index) list {
   if device.len==0 { return [] }
   insert.parameters(graph.slot(device.get("chain",{}),index))
}

fn insert_instance(dict device,int index) ptr {
   if device.len==0 { return 0 }
   def handle=graph.slot(device.get("chain",{}),index)
   if handle.len==0 || !handle.get("vst",false) { return 0 }
   handle.get("instance",0)
}

fn send_ump(dict device,list words) bool {
   if device.len==0 { return false }
   device.get("instrument",0) && insert_status(device,0)==1 && insert.send_ump(device["insert"],words)
}

fn reset_ump(dict device) {
   if device.len==0 { return }
   if device.get("instrument",0) { insert.reset_ump(device["insert"]) }
}

fn parameter(dict device,int id,f64 value,int slot_index=0) bool {
   insert_status(device,slot_index)==1 && insert.parameter(graph.slot(device.get("chain",{}),slot_index),id,value)
}

fn save_insert(dict device,str path,int slot_index=0) bool {
   if device.len==0 { return false }
   def handle=graph.slot(device.get("chain",{}),slot_index)
   if handle.len==0 { return false }
   def int deadline=ticks()+1000000000
   while healthy(device) && insert_status(device,slot_index)==1 && insert.parameter_pending(handle) && ticks()<deadline { msleep(2) }
   healthy(device) && insert_status(device,slot_index)==1 && !insert.parameter_pending(handle) && insert.save_state(handle,path)
}

fn close(dict device) {
   if device.len==0 { return }
   def ptr flag=device.get("status",0)
   if flag { atom.atomic_store(flag,0) }
   if device.get("thread",0) { _=thread_join(device.get("thread")) }
   graph.close(device.get("chain",{}))
   def ptr clock=device.get("automation_clock",0)
   if clock { free(clock) device["automation_clock"]=0 }
   def ptr scratch=device.get("insert_pcm",0)
   if scratch { free(scratch) device["insert_pcm"]=0 }
   def ptr captured=device.get("instrument",0)
   if captured { free(captured) device["instrument"]=0 }
   monitor.release(device.get("meter",0)) device["meter"]=0
   if device.get("buffer",0) { free(device.get("buffer")) }
   if flag { free(flag) }
   if device.get("engine",0) { engine.release(device.get("engine")) }
   device["thread"]=0 device["status"]=0 device["engine"]=0
   device["buffer"]=0
}

fn open(dict doc,int rate=48000,str plugin_file="",str plugin_id="",str plugin_state="",int instrument=-1,list plugins=[],bool wait_ready=true,bool startup_tone=false) dict {
   mut list settings=plugins
   if plugin_file!="" {
      if settings.len>0 { return {} }
      settings=[{"file":plugin_file,"id":plugin_id,"state":plugin_state,"track":instrument}]
   }
   if !plugin_config.valid(settings) || (instrument>=0 && settings.len==0) { return {} }
   if settings.len>0 { instrument=int(settings[0].get("track",-1)) }
   def e=engine.create(rate)
   if !e { return {} }
   def forced=common.env_lower("NY_AUDIO_BACKEND")
   mut list choices=[""]
   if !forced || forced=="auto" {
      def platform=os()
      if platform=="linux" { choices=["pipewire","pulse","alsa","jack"] }
      elif platform=="windows" { choices=["wasapi","winmm"] }
      elif platform=="macos" { choices=["coreaudio"] }
   }
   mut dict effect={}
   if settings.len>0 {
      effect=graph.open(settings,rate)
      if !effect.get("raw",0) { engine.release(e) return {} }
   }
   def ptr flag=zalloc(24)
   def state={"engine":e,"meter":rate==48000 ? monitor.create() : 0,"status":flag,
      "buffer":malloc(2048),"thread":0,"rate":rate,"choices":choices,"chain":effect,
      "insert":graph.slot(effect,0),"automation_clock":effect.get("automated",false) ? malloc(2048) : 0,"insert_pcm":effect.len>0 ? malloc(4096) : 0,
      "instrument":instrument>=0 ? notes.create(instrument) : 0}
   if !flag || !state.get("buffer") || (effect.len>0 && !state.get("insert_pcm")) ||
   (instrument>=0 && !state.get("instrument")) ||
   (effect.get("automated",false) && !state.get("automation_clock")) || engine.submit(e,doc)<=0 { close(state) return {} }
   atom.atomic_store(flag,2)
   if startup_tone { atom.atomic_store(flag,1,16) }
   def worker=thread_spawn(_worker,state)
   if int(worker)<=0 { close(state) return {} }
   state["thread"]=worker
   if !wait_ready { return state }
   def int deadline=ticks()+4000000000
   while atom.atomic_load(flag)==2 && ticks()<deadline { msleep(2) }
   if !healthy(state) { close(state) return {} }
   state["name"]=output_name(state)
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
