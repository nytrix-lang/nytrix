;; Core Audio Audio Queue output. The callback only hands a buffer back
;; to the producer. AudioQueueDispose synchronously retires all callbacks.
module core.os.sound.backend.coreaudio(is_available,init,stream_open,stream_start,stream_stop,write)
use core
use core.os.atomic as atom
use core.os.time (msleep,ticks)
use core.os.sound.backend.shared as shared

#macos {
   #link "-framework AudioToolbox"
   extern "AudioToolbox" {
      fn AudioQueueNewOutput(ptr format,fnptr callback,ptr state,ptr loop,ptr mode,u32 flags,ptr queue) i32
      fn AudioQueueAllocateBuffer(ptr queue,u32 cap,ptr buffer) i32
      fn AudioQueueEnqueueBuffer(ptr queue,ptr buffer,u32 packets,ptr desc) i32
      fn AudioQueueStart(ptr queue,ptr time) i32
      fn AudioQueueDispose(ptr queue,u8 immediate) i32
   }
} #endif

def int queue_buffers=3

fn _returned(ptr st,ptr queue,ptr buffer) {
   #macos {
      mut int i=0
      while i<queue_buffers {
         if load64(st,24+8*i)==buffer {
            atom.atomic_store(st,1,48+8*i)
            return
         }
         i+=1
      }
   } #else {  } #endif
}

fn _enqueue(ptr st,ptr src,int bytes,int slot) bool {
   #macos {
      def ptr buffer=load64(st,24+8*slot)
      def ptr data=load64(buffer,8)
      if !data || bytes>int(load32(buffer,0)) { return false }
      if src { memcpy(data,src,bytes) } else { memset(data,0,bytes) }
      store32(buffer,bytes,16)
      atom.atomic_store(st,0,48+8*slot)
      if AudioQueueEnqueueBuffer(load64(st),buffer,0,0)==0 { return true }
      atom.atomic_store(st,1,48+8*slot)
      false
   } #else { return false } #endif
}

fn is_available() bool {
   #macos {
      true
   } #else { return false } #endif
}

fn init(dict ctx) any {
   #macos {
      shared.init_output_device(ctx,true,"Core Audio Default","coreaudio_default")
   } #else { return 0 } #endif
}

@effects(all)
fn stream_open(dict stream) any {
   #macos {
      def int rate=int(stream.get("sample_rate",0))
      def int channels=int(stream.get("channels",0))
      def int format=int(stream.get("format",0))
      if rate<8000 || rate>192000 || channels<1 || channels>2 || (format!=1 && format!=2) { return false }
      def int bytes_per_sample=format==2 ? 4 : 2
      def int stride=bytes_per_sample*channels
      def ptr st=zalloc(96)
      def ptr asbd=zalloc(40)
      if !st || !asbd { if st { free(st) } if asbd { free(asbd) } return false }
      store64_f64(asbd,float(rate),0)
      store32(asbd,1819304813,8) ;; kAudioFormatLinearPCM ('lpcm')
      store32(asbd,format==2 ? 9 : 12,12) ;; packed float or packed signed integer
      store32(asbd,stride,16)
      store32(asbd,1,20)
      store32(asbd,stride,24)
      store32(asbd,channels,28)
      store32(asbd,bytes_per_sample*8,32)
      def int rc=AudioQueueNewOutput(asbd,_returned,st,0,0,0,st)
      free(asbd)
      if rc!=0 || !load64(st) { free(st) return false }
      store64(st,stride,8)
      store64(st,1024*stride,16)
      for i in range(queue_buffers) {
         if AudioQueueAllocateBuffer(load64(st),1024*stride,ptr_add(st,24+8*i))!=0 {
            if AudioQueueDispose(load64(st),1)==0 { free(st) }
            return false
         }
         atom.atomic_store(st,1,48+8*i)
      }
      stream["handle"]=st
      stream
   } #else { return false } #endif
}

fn stream_start(dict stream) bool {
   #macos {
      def ptr st=stream.get("handle",0)
      if !st { return false }
      if !_enqueue(st,0,512*int(load64(st,8)),0) { return false }
      AudioQueueStart(load64(st),0)==0
   } #else { return false } #endif
}

fn stream_stop(dict stream) {
   #macos {
      def ptr st=stream.get("handle",0)
      if !st { return }
      stream["handle"]=0
      if AudioQueueDispose(load64(st),1)==0 { free(st) }
   } #else {  } #endif
}

fn write(ptr st,ptr data,int bytes) bool {
   #macos {
      if !st || !data || bytes<0 || bytes%int(load64(st,8))!=0 { return false }
      mut int written=0
      while written<bytes {
         def int deadline=ticks()+500000000
         mut int slot=-1
         while slot<0 {
            for i in range(queue_buffers) {
               if atom.atomic_load(st,48+8*i)==1 { slot=i break }
            }
            if slot<0 {
               if ticks()>=deadline { return false }
               msleep(2)
            }
         }
         def int capacity=load64(st,16)
         def int count=bytes-written<capacity ? bytes-written : capacity
         if !_enqueue(st,ptr_add(data,written),count,slot) { return false }
         written+=count
      }
      true
   } #else { return false } #endif
}
