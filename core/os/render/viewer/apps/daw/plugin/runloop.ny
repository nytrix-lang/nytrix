;; VST3 Linux editors register their own X connection and timers through
;; IRunLoop. Studio pumps them on the UI thread alongside its native events.
module core.os.render.viewer.apps.daw.plugin.runloop(create,release,pump)
use core
use core.os (ticks)
use core.os.ffi as ffi
use core.os.sound.daw.plugin.descriptor (native_method)

#linux {
   extern "" { fn _runloop_poll(ptr fds,u64 count,i32 timeout) i32 as "poll" }
} #endif
def int handler_capacity=32
def int registration_base=96
def int bytes_per_slot=32

fn _entry(ptr loop,int i) ptr { ptr_add(loop,registration_base+i*bytes_per_slot) }

fn _ref(ptr loop) u32 { 1 }

fn _query(ptr loop,ptr id,ptr out) i32 {
   if !out || !id { return -1 }
   store64(out,0)
   if memcmp(id,ptr_add(loop,8),16)!=0 && memcmp(id,ptr_add(loop,24),16)!=0 { return -1 }
   store64(out,loop)
   0
}

fn _reference(ptr handler,int index) {
   def method=native_method(load64(handler),8*index)
   if method { _=ffi.int64one(method,int(handler)) }
}

fn _register(ptr loop,ptr handler,int fd,int period) i32 {
   if !handler || !native_method(load64(handler),24) { return 2 }
   mut ptr entry=0
   for i in range(handler_capacity) {
      def ptr candidate=_entry(loop,i)
      def ptr current=load64(candidate)
      if current==handler && (load32(candidate,8)==0)==(period==0) &&
      (period!=0 || load32(candidate,12)==fd) { return 1 }
      if !current && !entry { entry=candidate }
   }
   if !entry { return 3 }
   _reference(handler,1)
   store32(entry,period,8)
   store32(entry,fd,12)
   store64_i(entry,period==0 ? 0 : ticks()+period*1000000,16)
   store64(entry,handler)
   0
}

fn _remove(ptr loop,ptr handler,bool timer) i32 {
   if !handler { return 2 }
   mut bool found=false
   for i in range(handler_capacity) {
      def ptr entry=_entry(loop,i)
      if load64(entry)==handler && (load32(entry,8)>0)==timer {
         store64(entry,0)
         _reference(handler,2)
         found=true
      }
   }
   found ? 0 : 1
}

fn _register_fd(ptr loop,ptr handler,i32 fd) i32 {
   fd<0 ? 2 : _register(loop,handler,int(fd),0)
}

fn _register_timer(ptr loop,ptr handler,u64 milliseconds) i32 {
   milliseconds<1 || milliseconds>86400000 ? 2 : _register(loop,handler,-1,int(milliseconds))
}

fn _remove_fd(ptr loop,ptr handler) i32 { _remove(loop,handler,false) }

fn _remove_timer(ptr loop,ptr handler) i32 { _remove(loop,handler,true) }

fn create() ptr {
   def ptr loop=zalloc(registration_base+handler_capacity*bytes_per_slot)
   if !loop { return 0 }
   def list<int> ids=[0x18,0xc3,0x53,0x66,0x97,0x76,0x4f,0x1a,0x9c,0x5b,0x83,0x85,0x7a,0x87,0x13,0x89,
      0,0,0,0,0,0,0,0,0xc0,0,0,0,0,0,0,0x46]
   for i in range(ids.len) { store8(loop,ids[i],8+i) }
   ;; The vtable occupies bytes 40–95. Store it separately from registrations.
   store64(loop,ptr_add(loop,40))
   store64(loop,_query,40) store64(loop,_ref,48) store64(loop,_ref,56)
   store64(loop,_register_fd,64) store64(loop,_remove_fd,72)
   store64(loop,_register_timer,80) store64(loop,_remove_timer,88)
   loop
}

fn release(ptr loop) {
   if !loop { return }
   for i in range(handler_capacity) {
      def ptr entry=_entry(loop,i)
      def ptr handler=load64(entry)
      if handler { store64(entry,0) _reference(handler,2) }
   }
   free(loop)
}

fn _readable(ptr entry) bool {
   #linux {
      ;; The end of a registration is scratch storage for struct pollfd.
      def ptr fd=ptr_add(entry,24)
      store32(fd,load32(entry,12),0)
      store16(fd,1,4) store16(fd,0,6)
      _runloop_poll(fd,1,0)>0 && (load16(fd,6)&25)!=0
   } #else { false } #endif
}

fn pump(ptr loop) {
   if !loop { return }
   def int now=ticks()
   for i in range(handler_capacity) {
      def ptr entry=_entry(loop,i)
      def ptr handler=load64(entry)
      if !handler { continue }
      def int period=load32(entry,8)
      if period>0 {
         if now<load64_i(entry,16) { continue }
         store64_i(entry,now+period*1000000,16)
      } elif !_readable(entry) { continue }
      def callback=native_method(load64(handler),24)
      if callback {
         _reference(handler,1)
         if period>0 { ffi.void1(callback,int(handler)) }
         else { _=ffi.any2(callback,handler,load32(entry,12)) }
         _reference(handler,2)
      }
   }
}
