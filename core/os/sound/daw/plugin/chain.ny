;; The control thread builds the chain and the audio worker owns its raw
;; runtime state. An insert's dry branch always carries the processor delay.
module core.os.sound.daw.plugin.chain(open,close,start,stop,process,status,slot,latency,total_slots,track_buffer,finish_tracks,align_master_clock)
use core
use core.os.sound.daw.plugin.config (valid,limit)
use core.os.atomic as atom
use core.os.sound.daw.plugin.insert as insert
use core.os.sound.daw.plugin.block as audio
use core.os.sound.daw.plugin.automation as automation
use core.os.sound.daw.plugin.trackbuffer as trackbuf
use core.os.sound.daw.plugin.notes as notes

def int max_latency=262144
def int stride=88

;; 24: track staging, 32: clock history, 40: clock delay/cursor,
;; 48: six track compensation records (pointer, length, cursor).
def int header=144

fn _track_align(ptr raw,int lane) ptr { ptr_add(raw,48+lane*16) }

fn track_buffer(ptr raw) ptr { raw ? load64(raw,24) : 0 }

fn _at(ptr chain,int i) ptr { ptr_add(chain,header+i*stride) }

fn slot(dict chain,int index) dict {
   if chain.len==0 || index<0 { return {} }
   def list handles=chain.get("handles",[])
   if index>=handles.len { return {} }
   handles[index]
}

fn total_slots(dict chain) int { chain.get("handles",[]).len }

fn latency(dict chain) int { int(chain.get("latency",0)) }

fn close(dict chain) {
   if chain.len==0 { return }
   def ptr raw=chain.get("raw",0)
   if !raw { return }
   chain["raw"]=0
   for handle in chain.get("handles",[]) { insert.close(handle) }
   for i in range(load32(raw,0)) {
      def ptr p=_at(raw,i)
      def ptr delay=load64(p,8)
      def ptr lane=load64(p,56)
      if delay { free(delay) }
      if lane { free(lane) }
      def ptr alignment=load64(p,64)
      if alignment { free(alignment) }
   }
   def ptr dry=load64(raw,8)
   if dry { free(dry) }
   def ptr branch=load64(raw,16)
   if branch { free(branch) }
   def ptr tracks=track_buffer(raw)
   if tracks {
      for lane in range(trackbuf.lanes) {
         def ptr history=load64(_track_align(raw,lane))
         if history { free(history) }
      }
      free(tracks)
   }
   def ptr clock=load64(raw,32)
   if clock { free(clock) }
   free(raw)
}

fn open(list settings,int rate) dict {
   if !valid(settings) || settings.len==0 { return {} }
   def ptr raw=zalloc(header+settings.len*stride)
   if !raw { return {} }
   def dict result={"raw":raw,"handles":[],"latency":0}
   def ptr dry=malloc(8*audio.frames)
   if !dry { close(result) return {} }
   store64(raw,dry,8)
   for entry in settings {
      if int(entry.get("effect_track",-1))>=0 {
         def ptr tracks=trackbuf.create()
         if !tracks { close(result) return {} }
         store64(raw,tracks,24)
         break
      }
   }
   for i in range(settings.len) {
      def entry=settings[i]
      def int track=int(entry.get("track",-1))
      def dict handle=insert.open(entry["file"],entry["id"],rate,entry.get("state",""),track>=0)
      if handle.len==0 { close(result) return {} }
      def ptr instance=handle.get("instance",0)
      if !instance { close(result) return {} }
      result["handles"]=result["handles"].append(handle)
      def int delay=int(handle.get("latency",0))
      if delay<0 || delay>max_latency { close(result) return {} }
      def ptr p=_at(raw,i)
      store64(p,instance,0)
      store32(p,handle.get("vst",false) ? 1 : 0,16)
      store32(p,delay,20)
      store32(p,track>=0 ? 1 : 0,28)
      def int dest=int(entry.get("effect_track",-1))
      store32(p,(track>=0 && track_buffer(raw) ? track : dest)+1,80)
      store32(p,int(entry.get("parallel",0)),52)
      store64_f64(p,float(entry.get("wet",1.0)),32)
      atom.atomic_store(p,0,40)
      store32(raw,i+1,0)
      if delay>0 {
         def ptr history=zalloc(delay*8)
         if !history { close(result) return {} }
         store64(p,history,8)
      }
      def dict lane=entry.get("automation",{})
      if lane.len>0 {
         def ptr baked=automation.bake(handle,lane,rate)
         if !baked { close(result) return {} }
         store64(p,baked,56)
         result["automated"]=true
      }
   }
   def int total=_route_latency(raw)
   if total<0 { close(result) return {} }
   result["latency"]=total
   result
}

fn _route_latency(ptr raw) int {
   def ptr totals=zalloc(7*4)
   if !totals { return -1 }
   defer { free(totals) }
   if !_align_groups(raw,totals) { return -1 }
   def int master=load32(totals)
   if !track_buffer(raw) { return master }
   mut int longest=0
   for lane in range(trackbuf.lanes) { longest=max(longest,int(load32(totals,(lane+1)*4))) }
   for lane in range(trackbuf.lanes) {
      def int samples=longest-load32(totals,(lane+1)*4)
      if samples==0 { continue }
      def ptr history=zalloc(samples*8)
      if !history { return -1 }
      def ptr record=_track_align(raw,lane)
      store64(record,history)
      store32(record,samples,8)
   }
   def int staged=trackbuf.frames+longest
   def ptr clock=zalloc(staged*4)
   if !clock { return -1 }
   store64(raw,clock,32) store32(raw,staged,40)
   master+staged
}

fn _align_groups(ptr raw,ptr totals) bool {
   def int count=load32(raw,0)
   mut int i=0
   while i<count {
      def ptr p=_at(raw,i)
      def int group=load32(p,52)
      def int delay=load32(p,20)
      def int bus=4*load32(p,80)
      if group==0 {
         store32(totals,load32(totals,bus)+delay,bus)
         i+=1
         continue
      }
      if !load64(raw,16) {
         def ptr scratch=malloc(16*audio.frames)
         if !scratch { return false }
         store64(raw,scratch,16)
      }
      mut int last=i
      mut int longest=0
      while last<count && load32(_at(raw,last),52)==group {
         def int samples=load32(_at(raw,last),20)
         if samples>longest { longest=samples }
         last+=1
      }
      store32(totals,load32(totals,bus)+longest,bus)
      while i<last {
         def ptr stage=_at(raw,i)
         def int extra=longest-load32(stage,20)
         store32(stage,extra,72)
         if extra>0 {
            def ptr history=zalloc(extra*8)
            if !history { return false }
            store64(stage,history,64)
         }
         i+=1
      }
   }
   true
}

fn status(dict chain,int index=0) int {
   if chain.len==0 { return 0 }
   def ptr raw=chain.get("raw",0)
   if !raw || index<0 || index>=load32(raw,0) { return 0 }
   int(atom.atomic_load(_at(raw,index),40))
}

fn start(ptr raw) {
   if !raw { return }
   for i in range(load32(raw,0)) {
      def ptr p=_at(raw,i)
      def bool started=insert.start(load64(p,0),load32(p,16)!=0)
      store32(p,started ? 1 : 0,48)
      atom.atomic_store(p,started ? 1 : -1,40)
   }
}

fn stop(ptr raw) {
   if !raw { return }
   mut int i=load32(raw,0)
   while i>0 {
      i-=1
      def ptr p=_at(raw,i)
      if load32(p,48)!=0 {
         insert.stop(load64(p,0),load32(p,16)!=0)
         store32(p,0,48)
         atom.atomic_store(p,0,40)
      }
   }
}

fn _blend(ptr wet,ptr dry,int count,f64 mix) {
   if mix>=1.0 { return }
   if mix<=0.0 { memcpy(wet,dry,count*8) return }
   mut int i=0
   while i<count*2 {
      def f64 a=load32_f32(dry,4*i)
      def f64 b=load32_f32(wet,4*i)
      store32_f32(wet,a*(1.0-mix)+b*mix,4*i)
      i+=1
   }
}

fn _effect(ptr p,ptr pcm,int count,ptr notes,ptr clock,int block_offset) bool {
   def ptr instance=load64(p,0)
   def bool vst_format=load32(p,16)!=0
   def ptr lane=load64(p,56)
   if !lane || !clock { return insert.process(instance,vst_format,pcm,count,notes,block_offset) }
   ;; Slice at parameter changes. Each invocation gets its point at sample 0,
   ;; including multiple changes within a device block and mid-block wraps.
   mut int first=0
   while first<count {
      def int point=automation.at(lane,int(load32(clock,4*first))-1)
      if point!=automation.applied(lane) {
         if point>=0 { insert.automatic(instance,vst_format,automation.point(lane,point)) }
         automation.mark(lane,point)
      }
      mut int end=first+1
      while end<count && automation.at(lane,int(load32(clock,4*end))-1)==point { end+=1 }
      if !insert.process(instance,vst_format,ptr_add(pcm,8*first),end-first,0,block_offset+first) { return false }
      first=end
   }
   true
}

fn _process_slot(ptr p,ptr pcm,ptr dry,int count,ptr captured,ptr clock,int block_offset) {
   def bool instrument=load32(p,28)!=0
   def int cursor=trackbuf.align(load64(p,8),load32(p,20),load32(p,24),pcm,dry,count)
   store32(p,cursor,24)
   if instrument { memcpy(pcm,dry,count*8) }
   if int(atom.atomic_load(p,40))!=1 {
      if !instrument { memcpy(pcm,dry,count*8) }
      return
   }
   mut ptr notes=0
   if instrument { notes=captured }
   if !_effect(p,pcm,count,notes,clock,block_offset) {
      atom.atomic_store(p,-1,40)
      memcpy(pcm,dry,count*8)
   } elif !instrument { _blend(pcm,dry,count,load64_f64(p,32)) }
}

fn _accumulate(ptr sum,ptr branch,int count) {
   mut int j=0
   while j<count*2 {
      def f64 old=load32_f32(sum,4*j)
      def f64 current=load32_f32(branch,4*j)
      store32_f32(sum,old+current,4*j)
      j+=1
   }
}

fn _process_bus(ptr raw,ptr pcm,int count,ptr captured,ptr clock,int bus,int block_offset=0) {
   if !raw || !pcm || count<1 || count>audio.frames { return }
   def ptr dry=load64(raw,8)
   def int slots=load32(raw,0)
   mut int i=0
   while i<slots {
      def ptr p=_at(raw,i)
      if load32(p,80)!=bus { i+=1 continue }
      def int group=load32(p,52)
      if group==0 {
         _process_slot(p,pcm,dry,count,captured,clock,block_offset)
         i+=1
         continue
      }
      def ptr branch=load64(raw,16)
      def ptr sum=ptr_add(branch,8*audio.frames)
      memset(sum,0,count*8)
      def int first=i
      while i<slots && load32(_at(raw,i),52)==group {
         def ptr stage=_at(raw,i)
         memcpy(branch,pcm,count*8)
         _process_slot(stage,branch,dry,count,0,clock,block_offset)
         def int cursor=trackbuf.align(load64(stage,64),load32(stage,72),load32(stage,76),branch,branch,count)
         store32(stage,cursor,76)
         _accumulate(sum,branch,count)
         i+=1
      }
      def f64 gain=1.0/float(i-first)
      mut int j=0
      while j<count*2 {
         store32_f32(pcm,load32_f32(sum,4*j)*gain,4*j)
         j+=1
      }
   }
}

fn process(ptr raw,ptr pcm,int count,ptr captured=0,ptr clock=0) {
   _process_bus(raw,pcm,count,captured,clock,0)
}

fn finish_tracks(ptr raw,ptr tracks,ptr captured,int block_offset=0) {
   def ptr clock=trackbuf.clock(tracks)
   mut int lane=0
   while lane<trackbuf.lanes {
      def ptr input=trackbuf.input(tracks,lane)
      def ptr output=trackbuf.output(tracks,lane)
      mut ptr events=0
      if captured && notes.lane(captured)==lane { events=captured }
      _process_bus(raw,input,trackbuf.frames,events,clock,lane+1,block_offset)
      def ptr record=_track_align(raw,lane)
      def int next=trackbuf.align(load64(record),load32(record,8),load32(record,12),input,output,trackbuf.frames)
      store32(record,next,12)
      lane+=1
   }
}

fn align_master_clock(ptr raw,ptr clock,int count) {
   if !clock || !track_buffer(raw) { return }
   def int next=trackbuf.align_clock(load64(raw,32),load32(raw,40),load32(raw,44),clock,count)
   store32(raw,next,44)
}
