;; Shared-mode WASAPI renderer. The device worker owns its COM apartment,
;; interfaces and event for their entire lifetime.
module core.os.sound.backend.wasapi(is_available,init,stream_open,stream_start,stream_stop,write)
use core
use core.os.ffi as ffi
use core.os.time (ticks)
use core.os.sound.backend.shared as shared

#windows {
   #link "ole32.dll"
   #link "kernel32.dll"
   extern "ole32" {
      fn CoInitializeEx(ptr reserved,u32 mode) i32
      fn CoUninitialize()
      fn CoCreateInstance(ptr clsid,ptr outer,u32 context,ptr iid,ptr out) i32
   }
   extern "kernel32" {
      fn CreateEventW(ptr attributes,i32 manual,i32 signaled,ptr name) ptr
      fn WaitForSingleObject(ptr handle,u32 timeout_ms) u32
      fn CloseHandle(ptr handle) i32
   }
} #endif

fn _method(ptr object,int index) any {
   #windows {
      def ptr vtable=load64(object)
      def ptr address=load64(vtable,8*index)
      if (int(address)&7)==6 { return ptr_add(0,int(address)*8+6) }
      __tag_native(address)
   } #else { return 0 } #endif
}

fn _ok(any status) bool {
   #windows {
      (int(status)&2147483648)==0
   } #else { return false } #endif
}

fn _release(ptr object) {
   #windows {
      if object { _=ffi.any1(_method(object,2),object) }
   } #else {  } #endif
}

fn _guid(ptr out,int a,int b,int c,int d) {
   #windows {
      store32(out,a,0) store32(out,b,4) store32(out,c,8) store32(out,d,12)
   } #else {  } #endif
}

fn _init_endpoint(ptr st,ptr tmp,int rate,int channels,int stride,int format) bool {
   #windows {
      def ptr out=ptr_add(tmp,64)
      def ptr enum_id=tmp
      def ptr client_id=ptr_add(tmp,16)
      def ptr render_id=ptr_add(tmp,32)
      def ptr wave=ptr_add(tmp,72)
      ;; The first 32 bytes initially hold the enumerator CLSID and IID.
      _guid(enum_id,0xbcde0395,0x467ce52f,0x57c43d8e,0x2e699192)
      _guid(client_id,0xa95664d2,0x4f359614,0x8dde46a7,0xe61736b6)
      if CoCreateInstance(enum_id,0,1,client_id,out)<0 { return false }
      def ptr enumerator=load64(out)
      if !enumerator { return false }
      defer { _release(enumerator) }
      store64(out,0)
      ;; eRender=0, eMultimedia=1.
      if !_ok(ffi.any4(_method(enumerator,4),enumerator,0,1,out)) { return false }
      def ptr endpoint=load64(out)
      if !endpoint { return false }
      defer { _release(endpoint) }
      _guid(client_id,0x1cb9ad4c,0x4c32dbfa,0xf5c278b1,0xb203a768)
      _guid(render_id,0xf294acfc,0x44833146,0xdcadbfa7,0xe260c2a7)
      store64(out,0)
      if !_ok(ffi.any5(_method(endpoint,3),endpoint,client_id,1,0,out)) { return false }
      def ptr client=load64(out)
      if !client { return false }
      store64(st,client,0)
      store16(wave,format==2 ? 3 : 1,0)
      store16(wave,channels,2)
      store32(wave,rate,4)
      store32(wave,rate*stride,8)
      store16(wave,stride,12)
      store16(wave,stride*8/channels,14)
      ;; Event callback, automatic PCM conversion, high-quality resampler.
      if !_ok(ffi.any7(_method(client,3),client,0,0x88040000,0,0,wave,0)) { return false }
      if !_ok(ffi.any2(_method(client,4),client,ptr_add(st,24))) || load32(st,24)==0 { return false }
      store64(out,0)
      if !_ok(ffi.any3(_method(client,14),client,render_id,out)) { return false }
      def ptr render=load64(out)
      if !render { return false }
      store64(st,render,8)
      def ptr event=CreateEventW(0,0,0,0)
      if !event { return false }
      store64(st,event,16)
      _ok(ffi.any2(_method(client,13),client,event))
   } #else { return false } #endif
}

fn _destroy(ptr st) {
   #windows {
      def ptr client=load64(st,0)
      if client && load32(st,40)!=0 { _=ffi.any1(_method(client,11),client) }
      _release(load64(st,8))
      _release(client)
      def ptr event=load64(st,16)
      if event { _=CloseHandle(event) }
      CoUninitialize()
      free(st)
   } #else {  } #endif
}

fn is_available() bool {
   #windows {
      true
   } #else { return false } #endif
}

fn init(dict ctx) any {
   #windows {
      shared.init_output_device(ctx,true,"WASAPI Default","wasapi_default")
   } #else { return 0 } #endif
}

fn stream_open(dict stream) any {
   #windows {
      def int rate=int(stream.get("sample_rate",0))
      def int channels=int(stream.get("channels",0))
      def int format=int(stream.get("format",0))
      if rate<8000 || rate>192000 || channels<1 || channels>2 || (format!=1 && format!=2) { return false }
      def ptr st=zalloc(56)
      if !st { return false }
      if CoInitializeEx(0,2)<0 { free(st) return false }
      def ptr tmp=zalloc(96)
      if !tmp { _destroy(st) return false }
      def int stride=channels*(format==2 ? 4 : 2)
      store32(st,stride,28)
      def ok=_init_endpoint(st,tmp,rate,channels,stride,format)
      free(tmp)
      if !ok { _destroy(st) return false }
      stream["handle"]=st
      stream
   } #else { return false } #endif
}

fn _packet(ptr st,ptr source,int frames) bool {
   #windows {
      def ptr render=load64(st,8)
      def ptr out=ptr_add(st,32)
      if !_ok(ffi.any3(_method(render,3),render,frames,out)) { return false }
      def ptr data=load64(out)
      if source && data { memcpy(data,source,frames*int(load32(st,28))) }
      _ok(ffi.any3(_method(render,4),render,frames,source && data ? 0 : 2))
   } #else { return false } #endif
}

fn stream_start(dict stream) bool {
   #windows {
      def ptr st=stream.get("handle",0)
      if !st { return false }
      def ptr client=load64(st)
      if !_packet(st,0,load32(st,24)) || !_ok(ffi.any1(_method(client,10),client)) { return false }
      store32(st,1,40)
      true
   } #else { return false } #endif
}

fn stream_stop(dict stream) {
   #windows {
      def ptr st=stream.get("handle",0)
      if !st { return }
      stream["handle"]=0
      _destroy(st)
   } #else {  } #endif
}

fn write(ptr st,ptr data,int frames,int stride) bool {
   #windows {
      if !st || !data || frames<0 || stride!=int(load32(st,28)) { return false }
      def ptr client=load64(st)
      def ptr scratch=ptr_add(st,44)
      def int capacity=load32(st,24)
      mut int written=0
      mut int deadline=ticks()+500000000
      while written<frames {
         if !_ok(ffi.any2(_method(client,6),client,scratch)) { return false }
         def int room=capacity-int(load32(scratch))
         if room<=0 {
            if ticks()>=deadline || WaitForSingleObject(load64(st,16),100)>258 { return false }
            continue
         }
         def int count=frames-written<room ? frames-written : room
         if !_packet(st,ptr_add(data,written*stride),count) { return false }
         written+=count
         deadline=ticks()+500000000
      }
      true
   } #else { return false } #endif
}
