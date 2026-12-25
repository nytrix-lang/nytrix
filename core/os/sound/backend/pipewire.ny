;; Native PipeWire playback. The writer and graph callback share a bounded
;; SPSC ring in whole frames. Only the producer sleeps when the ring is full.
module core.os.sound.backend.pipewire(is_available,init,stream_open,stream_start,stream_stop,write,underruns)
use core
use core.common as common
use core.os.time (msleep)
use core.os.prim (arch)
use core.os.atomic as atom
use core.os.sound.backend.shared as shared

#linux {
   #link "libpipewire-0.3.so.0"
   extern "pipewire-0.3" {
      fn pw_init(ptr argc,ptr argv)
      fn pw_thread_loop_new(ptr name,ptr props) ptr
      fn pw_thread_loop_get_loop(ptr loop) ptr
      fn pw_thread_loop_start(ptr loop) i32
      fn pw_thread_loop_stop(ptr loop)
      fn pw_thread_loop_destroy(ptr loop)
      fn pw_thread_loop_lock(ptr loop)
      fn pw_thread_loop_unlock(ptr loop)
      fn pw_properties_new_dict(ptr dict) ptr
      fn pw_stream_new_simple(ptr loop,ptr name,ptr props,ptr events,ptr data) ptr
      fn pw_stream_connect(ptr stream,i32 direction,u32 target,u32 flags,ptr params,u32 count) i32
      fn pw_stream_get_state(ptr stream,ptr error) i32
      fn pw_stream_destroy(ptr stream)
      fn pw_stream_dequeue_buffer(ptr stream) ptr
      fn pw_stream_queue_buffer(ptr stream,ptr buffer) i32
   }
   def int ring_frames=16384
   ;; State: 0 loop, 8 stream, 16 stride, 24 head, 32 tail, 40 underruns,
   ;; 48 format|channels<<8, 56 starved, 64.. events, 160/168 the last
   ;; frame written (left, right as s16), 176 played, then the ring.
   def int ring_at=208
   fn _copy_in(ptr st,ptr input,int offset,int frames,int stride) {
      def int first=offset+frames<=ring_frames ? frames : ring_frames-offset
      memcpy(ptr_add(st,ring_at+offset*stride),input,first*stride)
      if first<frames { memcpy(ptr_add(st,ring_at),ptr_add(input,first*stride),(frames-first)*stride) }
   }
   fn _copy_out(ptr st,ptr output,int offset,int frames,int stride) {
      def int first=offset+frames<=ring_frames ? frames : ring_frames-offset
      memcpy(output,ptr_add(st,ring_at+offset*stride),first*stride)
      if first<frames { memcpy(ptr_add(output,first*stride),ptr_add(st,ring_at),(frames-first)*stride) }
   }
   ;; These run on PipeWire's realtime thread: integers only, nothing that
   ;; allocates (no boxed floats). s16 decays; f32 falls back to silence.
   fn _s16(ptr at,int off) int {
      mut int v=load16(at,off)
      if v>32767 { v-=65536 }
      v
   }
   fn _remember_last(ptr st,ptr dst,int count,int stride) {
      if (load64(st,48)&255)!=1 { return }
      def int channels=load64(st,48)>>8
      def ptr last=ptr_add(dst,(count-1)*stride)
      store64(st,_s16(last,0),160)
      store64(st,channels>1 ? _s16(last,2) : 0,168)
   }
   fn _decay(ptr st,ptr out,int frames,int stride) {
      if (load64(st,48)&255)!=1 {
         memset(out,0,frames*stride)
         return
      }
      ;; x 29/32 per frame: about -40 dB in 1 ms at 48 kHz, then silence.
      def int channels=load64(st,48)>>8
      mut int l=load64(st,160)
      mut int r=load64(st,168)
      for i in range(frames) {
         l=(l*29)/32
         r=(r*29)/32
         def ptr at=ptr_add(out,i*stride)
         store16(at,l&65535,0)
         if channels>1 { store16(at,r&65535,2) }
      }
      store64(st,l,160)
      store64(st,r,168)
   }
   fn underruns(dict stream) int {
      "Times the graph found the ring empty after it had been playing."
      def ptr st=stream.get("handle",0)
      st ? int(atom.atomic_load(st,40)) : 0
   }
   fn _process(ptr st) {
      def ptr stream=load64(st,8)
      def ptr buf=pw_stream_dequeue_buffer(stream)
      if !buf { return }
      def ptr spa=load64(buf)
      if spa && load32(spa,4)>0 {
         def ptr d=load64(spa,16)
         if d {
            def ptr dst=load64(d,24)
            def ptr chunk=load64(d,32)
            def int stride=load64(st,16)
            def int max_frames=int(load32(d,20))/stride
            def int requested=load64(buf,24)
            def int frames=requested>0 && requested<max_frames ? requested : max_frames
            if dst && chunk && frames>0 {
               def int head=atom.atomic_load(st,24)
               def int available=int(atom.atomic_load(st,32))-head
               def int count=available<frames ? available : frames
               if count>0 {
                  _copy_out(st,dst,head&(ring_frames-1),count,stride)
                  atom.atomic_store(st,head+count,24)
                  ;; Coming out of initial silence or starvation: ramp up over
                  ;; 64 frames (~1.3 ms @ 48 kHz) with integers only so there
                  ;; is never a step/chip edge.
                  if load64(st,56)!=0 && (load64(st,48)&255)==1 {
                     def int channels=load64(st,48)>>8
                     def int ramp=count<64 ? count : 64
                     mut int ri=0
                     while ri<ramp {
                        def ptr at=ptr_add(dst,ri*stride)
                        store16(at,((_s16(at,0)*ri)/64)&65535,0)
                        if channels>1 { store16(at,((_s16(at,2)*ri)/64)&65535,2) }
                        ri+=1
                     }
                  }
                  _remember_last(st,dst,count,stride)
                  store64(st,0,56)
                  store64(st,1,176)
               }
               if count<frames {
                  ;; Starved (the writer stalled, often a GC pause). Never cut
                  ;; to zero: a step from the last sample is a click, and a
                  ;; stream of them is the crackle. Decay from it instead.
                  ;; Only count underruns after playback has actually begun.
                  if load64(st,176)!=0 && load64(st,56)==0 { _=atom.atomic_add(st,1,40) }
                  store64(st,1,56)
                  _decay(st,ptr_add(dst,count*stride),frames-count,stride)
               }
               store32(chunk,0,0)
               store32(chunk,frames*stride,4)
               store32(chunk,stride,8)
               store32(chunk,0,12)
               store64(buf,frames,16)
            }
         }
      }
      _=pw_stream_queue_buffer(stream,buf)
   }
   fn _format(ptr pod,int rate,int format,int channels) {
      ;; SPA Object/Format EnumFormat, then mediaType, mediaSubtype, audio
      ;; format/rate/channels. Mono and stereo get explicit channel maps.
      def int tag=format==2 ? 283 : 259
      def int position=channels==1 ? 2 : 3
      def words=[160,15,262147,3,1,0,4,3,1,0,2,0,4,3,1,0,65537,0,
         4,3,tag,0,65539,0,4,4,rate,0,65540,0,4,4,channels,0,65541,0,channels==1 ? 12 : 16,13,4,3,position,channels==1 ? 0 : 4]
      for i in range(words.len) { store32(pod,int(words.get(i)),4*i) }
   }
   fn _destroy(ptr st,bool started) {
      def ptr loop=load64(st,0)
      def ptr stream=load64(st,8)
      if started { pw_thread_loop_stop(loop) }
      if stream { pw_stream_destroy(stream) }
      if loop { pw_thread_loop_destroy(loop) }
      free(st)
   }
   fn is_available() bool {
      (arch()=="x86_64" || arch()=="aarch64" || arch()=="arm64") && shared.probe_linux_library("libpipewire-0.3.so.0","pw_stream_new_simple")==1
   }
   fn init(dict ctx) any {
      shared.init_output_device(ctx,is_available(),"PipeWire Default","pipewire_default")
   }
   fn stream_open(dict stream) any {
      if !is_available() { return false }
      def int rate=int(stream.get("sample_rate",0))
      def int channels=int(stream.get("channels",0))
      def int format=int(stream.get("format",0))
      if channels<1 || channels>2 || rate<8000 || rate>192000 || (format!=1 && format!=2) { return false }
      def int stride=channels*(format==2 ? 4 : 2)
      def ptr st=zalloc(ring_at+ring_frames*stride)
      if !st { return false }
      pw_init(0,0)
      def ptr loop=pw_thread_loop_new(cstr("nytrix-playback"),0)
      store64(st,loop,0)
      if !loop { _destroy(st,false) return false }
      store64(st,stride,16)
      atom.atomic_store(st,0,24)
      atom.atomic_store(st,0,32)
      atom.atomic_store(st,0,40)
      store64(st,format|(channels<<8),48)
      store64(st,1,56)
      store64(st,0,176)
      ;; pw_stream_events v0 lives as long as the stream.
      def ptr events=ptr_add(st,64)
      store64(events,_process,64)
      ;; spa_dict, laid out on the control thread. A node name lets clients
      ;; select a real alternate sink without changing the desktop default.
      def str target=common.env_trim("NY_AUDIO_PIPEWIRE_TARGET")
      def ptr props_mem=zalloc(80)
      if !props_mem { _destroy(st,false) return false }
      store32(props_mem,target=="" ? 3 : 4,4)
      store64(props_mem,ptr_add(props_mem,16),8)
      store64(props_mem,cstr("media.type"),16) store64(props_mem,cstr("Audio"),24)
      store64(props_mem,cstr("media.category"),32) store64(props_mem,cstr("Playback"),40)
      store64(props_mem,cstr("media.role"),48) store64(props_mem,cstr("Music"),56)
      if target!="" { store64(props_mem,cstr("target.object"),64) store64(props_mem,cstr(target),72) }
      def ptr props=pw_properties_new_dict(props_mem)
      free(props_mem)
      if !props { _destroy(st,false) return false }
      def ptr pw=pw_stream_new_simple(pw_thread_loop_get_loop(loop),cstr("Nytrix"),props,events,st)
      store64(st,pw,8)
      if !pw { _destroy(st,false) return false }
      def ptr param=zalloc(176)
      if !param { _destroy(st,false) return false }
      store64(param,ptr_add(param,8),0)
      _format(ptr_add(param,8),rate,format,channels)
      ;; Output, any target, autoconnect + mapped buffers + realtime process.
      def int rc=pw_stream_connect(pw,1,4294967295,21,param,1)
      free(param)
      if rc<0 || pw_thread_loop_start(loop)<0 { _destroy(st,false) return false }
      stream["handle"]=st
      stream
   }
   fn stream_start(dict stream) bool {
      def ptr st=stream.get("handle",0)
      if !st { return false }
      def ptr loop=load64(st,0)
      def ptr pw=load64(st,8)
      for attempt in range(500) {
         pw_thread_loop_lock(loop)
         def int state=pw_stream_get_state(pw,0)
         pw_thread_loop_unlock(loop)
         if state>=2 { return true }
         if state<1 { return false }
         msleep(2)
      }
      false
   }
   fn stream_stop(dict stream) {
      def ptr st=stream.get("handle",0)
      if !st { return }
      stream["handle"]=0
      _destroy(st,true)
   }
   fn write(ptr st,ptr buf,int frames,int stride) bool {
      if !st || !buf || frames<0 || stride!=load64(st,16) { return false }
      mut int written=0
      mut int stalls=0
      while written<frames {
         def int tail=atom.atomic_load(st,32)
         def int room=ring_frames-(tail-int(atom.atomic_load(st,24)))
         if room<=0 {
            stalls+=1
            if stalls>=250 { return false }
            msleep(2)
            continue
         }
         def int count=frames-written<room ? frames-written : room
         _copy_in(st,ptr_add(buf,written*stride),tail&(ring_frames-1),count,stride)
         atom.atomic_store(st,tail+count,32)
         written+=count
         stalls=0
      }
      true
   }
} #else {
   fn is_available() bool { false }
   fn init(dict ctx) any { 0 }
   fn stream_open(dict stream) any { false }
   fn stream_start(dict stream) bool { false }
   fn underruns(dict stream) int { 0 }
   fn stream_stop(dict stream) {}
   fn write(ptr st,ptr buf,int frames,int stride) bool { false }
}

#endif
