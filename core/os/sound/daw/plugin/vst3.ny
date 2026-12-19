;; Desktop 64-bit VST3 component and realtime float processor. Vtable indices
;; follow Steinberg's VST3 C API. The control thread owns COM references.
module core.os.sound.daw.plugin.vst3(open,close,start,stop,process,parameter,parameter_pending,save_state,prepare_parameter,automatic,parameters,create_view,release_view,attach_view,detach_view,view_size,resize_view,view_focus,view_frame)
use core
use core.os.ffi as ffi
use core.os.atomic as atom
use core.os.prim as os
use core.str as str
use core.os.sound.daw.plugin.descriptor as descriptor
use core.os.sound.daw.plugin.block as audio
use core.os.sound.daw.plugin.stateio as state_io

fn _method(ptr object,int index) any {
   if !object { return 0 }
   def ptr table=load64(object)
   descriptor.native_method(table,index*8)
}

fn _uid(ptr dst,int a,int b,int c,int d) {
   if os.IS_WINDOWS {
      store32(dst,a,0)
      store16(dst,b>>16,4)
      store16(dst,b&65535,6)
      store32(dst,0,8)
      for j in range(4) {
         store8(dst,(c>>(24-8*j))&255,8+j)
         store8(dst,(d>>(24-8*j))&255,12+j)
      }
      return
   }
   def list<int> words=[a,b,c,d]
   for i in range(4) {
      def int word=words[i]
      for j in range(4) { store8(dst,(word>>(24-8*j))&255,4*i+j) }
   }
}

fn _no_interface() i32 { os.IS_WINDOWS ? -2147467262 : -1 }
fn _invalid_argument() i32 { os.IS_WINDOWS ? -2147024809 : 2 }
fn _not_implemented() i32 { os.IS_WINDOWS ? -2147467263 : 3 }

;; Nytrix-owned VST3 snapshot: magic + canonical class id + component
;; length + controller length (0xffffffff means absent), then the two opaque
;; payloads. This is not a Steinberg .vstpreset interchange file.
def int _state_limit=16777216
def int _state_header=48

;; Synchronous, bounded IBStream with the native VST3 vtable. Layout:
;; table, payload, capacity, length, cursor, writable/error, two IIDs,
;; then seven function pointers. The caller owns the stream for the call.
fn _stream_error(ptr stream) i32 {
   store32(stream,1,44)
   _invalid_argument()
}

fn _stream_read(ptr stream,ptr target,i32 requested,ptr done) i32 {
   if done { store32(done,0) }
   if requested<0 || (!target && requested>0) { return _stream_error(stream) }
   def int cursor=load64_i(stream,32)
   def int n=min(int(requested),max(0,load64_i(stream,24)-cursor))
   if n>0 { memcpy(target,ptr_add(load64(stream,8),cursor),n) }
   store64(stream,cursor+n,32)
   if done { store32(done,n) }
   0
}

fn _stream_write(ptr stream,ptr source,i32 requested,ptr done) i32 {
   if done { store32(done,0) }
   def int cursor=load64_i(stream,32)
   def int length=load64_i(stream,24)
   if load32(stream,40)==0 || requested<0 || (!source && requested>0) ||
      requested>load64_i(stream,16)-cursor { return _stream_error(stream) }
   if requested>0 {
      def ptr data=load64(stream,8)
      if cursor>length { memset(ptr_add(data,length),0,cursor-length) }
      memcpy(ptr_add(data,cursor),source,requested)
      store64(stream,cursor+requested,32)
      store64(stream,max(length,cursor+requested),24)
   }
   if done { store32(done,requested) }
   0
}

fn _stream_seek(ptr stream,i64 offset,i32 mode,ptr result) i32 {
   if mode<0 || mode>2 { return _stream_error(stream) }
   def int base=mode==0 ? 0 : (mode==1 ? load64_i(stream,32) : load64_i(stream,24))
   if offset< -base || offset>load64_i(stream,16)-base { return _stream_error(stream) }
   def int next=base+int(offset)
   store64(stream,next,32)
   if result { store64(result,next) }
   0
}

fn _stream_tell(ptr stream,ptr result) i32 {
   if !result { return _stream_error(stream) }
   store64(result,load64_i(stream,32))
   0
}

fn _stream_query(ptr stream,ptr iid,ptr out) i32 {
   if !out || !iid { return _no_interface() }
   store64(out,0)
   if memcmp(iid,ptr_add(stream,48),16)!=0 && memcmp(iid,ptr_add(stream,64),16)!=0 { return _no_interface() }
   store64(out,stream)
   0
}

fn _stream_ref(ptr stream) u32 { 1 }

fn _stream_setup(ptr stream,ptr data,int length,bool writable) {
   memset(stream,0,136)
   store64(stream,ptr_add(stream,80),0)
   store64(stream,data,8)
   store64(stream,writable ? _state_limit : length,16)
   store64(stream,length,24)
   store32(stream,writable ? 1 : 0,40)
   _uid(ptr_add(stream,48),0xc3bf6ea2,0x30994752,0x9b6bf990,0x1ee33e9b)
   _uid(ptr_add(stream,64),0,0,0xc0000000,0x46)
   store64(stream,_stream_query,80)
   store64(stream,_stream_ref,88) store64(stream,_stream_ref,96)
   store64(stream,_stream_read,104) store64(stream,_stream_write,112)
   store64(stream,_stream_seek,120) store64(stream,_stream_tell,128)
}

fn _state_call(ptr object,int index,ptr stream) int {
   def method=_method(object,index)
   method ? (int(ffi.any2(method,object,stream))&4294967295) : (int(_not_implemented())&4294967295)
}

fn _state_optional(int result) bool {
   result==(int(_not_implemented())&4294967295)
}

fn save_state(ptr instance,str file) bool {
   if !instance || parameter_pending(instance) { return false }
   def ptr data=malloc(_state_header+2*_state_limit)
   def ptr stream=zalloc(136)
   defer { if data { free(data) } if stream { free(stream) } }
   if !data || !stream { return false }
   memcpy(data,cstr("NYVST3S1"),8)
   memcpy(ptr_add(data,8),ptr_add(instance,480),32)
   def ptr component=load64(instance,176)
   def ptr controller=load64(instance,440)
   _stream_setup(stream,ptr_add(data,_state_header),0,true)
   if _state_call(component,13,stream)!=0 || load32(stream,44)!=0 { return false }
   def int component_bytes=load64_i(stream,24)
   store32(data,component_bytes,40)
   mut int controller_bytes=0
   store32(data,-1,44)
   if controller {
      _stream_setup(stream,ptr_add(data,_state_header+component_bytes),0,true)
      def int result=_state_call(controller,7,stream)
      if result==0 && load32(stream,44)==0 {
         controller_bytes=load64_i(stream,24)
         store32(data,controller_bytes,44)
      } elif !_state_optional(result) || load32(stream,44)!=0 { return false }
   }
   state_io.save(file,data,_state_header+component_bytes+controller_bytes)
}

fn _restore_state(ptr instance,str file) bool {
   def int capacity=_state_header+2*_state_limit+1
   def ptr data=malloc(capacity)
   def ptr stream=zalloc(136)
   defer { if data { free(data) } if stream { free(stream) } }
   if !data || !stream { return false }
   def int size=state_io.read(file,data,capacity)
   if size<_state_header || size>=capacity || memcmp(data,cstr("NYVST3S1"),8)!=0 ||
      memcmp(ptr_add(data,8),ptr_add(instance,480),32)!=0 { return false }
   def int component_bytes=load32(data,40)&4294967295
   def int raw_controller=load32(data,44)&4294967295
   def bool has_controller=raw_controller!=4294967295
   def int controller_bytes=has_controller ? raw_controller : 0
   if component_bytes>_state_limit || controller_bytes>_state_limit ||
      size!=_state_header+component_bytes+controller_bytes { return false }
   def ptr component=load64(instance,176)
   def ptr controller=load64(instance,440)
   if has_controller && !controller { return false }
   _stream_setup(stream,ptr_add(data,_state_header),component_bytes,false)
   if _state_call(component,12,stream)!=0 || load32(stream,44)!=0 { return false }
   if controller {
      _stream_setup(stream,ptr_add(data,_state_header),component_bytes,false)
      def int result=_state_call(controller,5,stream)
      if (result!=0 && !_state_optional(result)) || load32(stream,44)!=0 { return false }
      if has_controller {
         _stream_setup(stream,ptr_add(data,_state_header+component_bytes),controller_bytes,false)
         if _state_call(controller,6,stream)!=0 || load32(stream,44)!=0 { return false }
      }
   }
   true
}

fn _host_query(ptr host,ptr iid,ptr out) i32 {
   if !iid || !out { return _no_interface() }
   store64(out,0)
   if memcmp(iid,ptr_add(host,48),16)!=0 && memcmp(iid,ptr_add(host,64),16)!=0 { return _no_interface() }
   store64(out,host)
   0
}

fn _host_ref(ptr host) u32 { 1 }

fn _host_name(ptr host,ptr name) i32 {
   if !name { return _invalid_argument() }
   memset(name,0,256)
   def str label="Nytrix DAW"
   for i in range(label.len) { store16(name,load8(label,i),2*i) }
   0
}

fn _host_create(ptr host,ptr cid,ptr iid,ptr out) i32 {
   if out { store64(out,0) }
   _no_interface()
}

fn _make_host() ptr {
   def ptr host=zalloc(80)
   if !host { return 0 }
   store64(host,ptr_add(host,8),0)
   store64(host,_host_query,8)
   store64(host,_host_ref,16)
   store64(host,_host_ref,24)
   store64(host,_host_name,32)
   store64(host,_host_create,40)
   _uid(ptr_add(host,48),0x58e595cc,0xdb2d4969,0x8b6aaf8c,0x36a664e5)
   _uid(ptr_add(host,64),0,0,0xc0000000,0x46)
   host
}

fn _channels(ptr component,int direction,ptr info) int {
   if ffi.any3(_method(component,7),component,0,direction)!=1 { return 0 }
   if ffi.any5(_method(component,8),component,0,direction,0,info)!=0 { return 0 }
   def int count=load32(info,8)
   if load32(info,268)!=0 || count<1 || count>2 { return 0 }
   count
}

fn _setup(ptr component,ptr processor,ptr temp,int rate,int input,int output) bool {
   store64(temp,input==2 ? 3 : 524288,0)
   store64(temp,output==2 ? 3 : 524288,8)
   if ffi.any5(_method(processor,3),processor,temp,1,ptr_add(temp,8),1)!=0 { return false }
   if ffi.any2(_method(processor,5),processor,0)!=0 { return false }
   memset(temp,0,24)
   store32(temp,audio.frames,8)
   store64_f64(temp,float(rate),16)
   if ffi.any2(_method(processor,7),processor,temp)!=0 { return false }
   if ffi.any5(_method(component,10),component,0,0,0,1)!=0 { return false }
   if ffi.any5(_method(component,10),component,0,1,0,1)!=0 { return false }
   ffi.any2(_method(component,11),component,1)==0
}

fn _parameter_query(ptr object,ptr iid,ptr out) i32 {
   if !out || !iid { return _no_interface() }
   store64(out,0)
   def ptr ids=load64(object,16)
   if memcmp(iid,ids,16)!=0 && memcmp(iid,ptr_add(ids,16),16)!=0 { return _no_interface() }
   store64(out,object)
   0
}

fn _one(ptr object) i32 { 1 }

fn _queue(ptr changes,i32 index) ptr { index==0 ? load64(changes,8) : 0 }

fn _no_queue(ptr changes,ptr id,ptr index) ptr { 0 }

fn _id(ptr queue) u32 { load32(queue,8) }

fn _point(ptr queue,i32 index,ptr sample,ptr value) i32 {
   if index!=0 || !sample || !value { return _invalid_argument() }
   store32(sample,0)
   store64(value,load64(queue,24))
   0
}

fn _no_point(ptr queue,i32 sample,f64 value,ptr index) i32 { _not_implemented() }

fn _setup_parameter_queue(ptr instance) {
   ;; Input-only parameter interfaces, valid for the duration of process.
   def ptr changes=ptr_add(instance,216)
   def ptr queue=ptr_add(instance,240)
   store64(changes,ptr_add(instance,272),0)
   store64(changes,queue,8)
   store64(changes,ptr_add(instance,376),16)
   store64(queue,ptr_add(instance,320),0)
   store64(queue,ptr_add(instance,408),16)
   store64(instance,_parameter_query,272)
   store64(instance,_host_ref,280) store64(instance,_host_ref,288)
   store64(instance,_one,296) store64(instance,_queue,304) store64(instance,_no_queue,312)
   store64(instance,_parameter_query,320)
   store64(instance,_host_ref,328) store64(instance,_host_ref,336)
   store64(instance,_id,344) store64(instance,_one,352)
   store64(instance,_point,360) store64(instance,_no_point,368)
   _uid(ptr_add(instance,376),0xa4779663,0x0bb64a56,0xb44384a8,0x466feb9d)
   _uid(ptr_add(instance,392),0,0,0xc0000000,0x46)
   _uid(ptr_add(instance,408),0x01263a18,0xed074f6f,0x98c9d356,0x4686f9ba)
   _uid(ptr_add(instance,424),0,0,0xc0000000,0x46)
   atom.atomic_store(instance,0,192)
}

;; Controller calls have mixed integer/floating ABIs; the audio thread never
;; invokes libffi setup. The helper is private to one control-thread call.
fn _controller_abi() dict {
   def list libraries=os.IS_WINDOWS ? ["libffi-8.dll","libffi-7.dll","libffi.dll"] : (os.IS_MACOS ? ["/usr/lib/libffi.dylib","libffi.dylib"] : ["libffi.so.8"])
   mut any lib=0
   for name in libraries {
      lib=ffi.dlopen(name,ffi.RTLD_NOW())
      if lib { break }
   }
   if !lib { return {} }
   def prep=ffi.dlsym(lib,"ffi_prep_cif")
   def call=ffi.dlsym(lib,"ffi_call")
   def ptr p=__ffi_untag_ptr(ffi.dlsym(lib,"ffi_type_pointer"))
   def ptr u=__ffi_untag_ptr(ffi.dlsym(lib,"ffi_type_uint32"))
   def ptr d=__ffi_untag_ptr(ffi.dlsym(lib,"ffi_type_double"))
   def ptr i=__ffi_untag_ptr(ffi.dlsym(lib,"ffi_type_sint32"))
   if !prep || !call || !p || !u || !d || !i { _=ffi.dlclose(lib) return {} }
   def ptr mem=zalloc(224)
   if !mem { _=ffi.dlclose(lib) return {} }
   def ptr types=ptr_add(mem,128)
   store64(types,p,0) store64(types,u,8) store64(types,d,16)
   def int convention=os.IS_WINDOWS ? 1 : (os.IS_X86_64 ? 2 : 1)
   if ffi.any5(prep,mem,convention,2,d,types)!=0 ||
      ffi.any5(prep,ptr_add(mem,64),convention,3,i,types)!=0 {
      free(mem) _=ffi.dlclose(lib) return {}
   }
   def ptr args=ptr_add(mem,152)
   store64(args,ptr_add(mem,176),0)
   store64(args,ptr_add(mem,184),8)
   store64(args,ptr_add(mem,192),16)
   {"lib":lib,"call":call,"mem":mem}
}

fn _release_abi(dict abi) {
   if abi.len==0 { return }
   free(abi["mem"])
   _=ffi.dlclose(abi["lib"])
}

fn _controller_get(dict abi,ptr controller,int id,f64 fallback) f64 {
   if abi.len==0 || !_method(controller,14) { return fallback }
   def ptr mem=abi["mem"]
   store64(mem,controller,176) store32(mem,id,184)
   ffi.void4(abi["call"],mem,load64(load64(controller),14*8),ptr_add(mem,200),ptr_add(mem,152))
   def f64 value=load64_f64(mem,200)
   value>=0.0 && value<=1.0 ? value : fallback
}

fn _controller_set(ptr controller,int id,f64 value) bool {
   if !controller || !_method(controller,15) { return true }
   def dict abi=_controller_abi()
   if abi.len==0 { return false }
   defer { _release_abi(abi) }
   def ptr mem=abi["mem"]
   store64(mem,controller,176) store32(mem,id,184) store64_f64(mem,value,192)
   ffi.void4(abi["call"],ptr_add(mem,64),load64(load64(controller),15*8),ptr_add(mem,200),ptr_add(mem,152))
   load32(mem,200)==0
}

fn _editable(ptr instance,int id) bool {
   if !instance { return true }
   def ptr controller=load64(instance,440)
   ;; Processor-only effects can still accept explicit IDs.
   if !controller { return true }
   def count=_method(controller,8), info_at=_method(controller,9)
   if !count || !info_at { return false }
   def int n=int(ffi.int64one(count,int(controller)))&4294967295
   if n<1 || n>65536 { return false }
   def ptr info=zalloc(792)
   if !info { return false }
   defer { free(info) }
   for i in range(n) {
      if ffi.pointer3uint64pointerint32(info_at,controller,i,info)==0 &&
         (load32(info,0)&4294967295)==id { return (load32(info,788)&2)==0 }
   }
   false
}

fn prepare_parameter(ptr dst,int id,f64 value,ptr instance=0) bool {
   if id<0 || id>=4294967295 || !(value>=0.0 && value<=1.0) || !_editable(instance,id) { return false }
   store32(dst,id,0)
   store64_f64(dst,value,8)
   true
}

fn automatic(ptr instance,ptr point) {
   store32(instance,load32(point,0),248)
   store64(instance,load64(point,8),264)
   store32(instance,1,252)
}

fn _queue_parameter(ptr instance,int id,f64 value,bool from_editor) bool {
   if !instance || id<0 || id>=4294967295 || !(value>=0.0 && value<=1.0) ||
      int(atom.atomic_load(instance,192))!=0 || !_editable(instance,id) { return false }
   ;; A host-originated edit updates the controller as well as the processor.
   ;; The controller's own performEdit callback must not feed back into it.
   if !from_editor && !_controller_set(load64(instance,440),id,value) { return false }
   store32(instance,id,200)
   store64_f64(instance,value,208)
   atom.atomic_store(instance,1,192)
   true
}

fn parameter(ptr instance,int id,f64 value) bool { _queue_parameter(instance,id,value,false) }

fn parameter_pending(ptr instance) bool { instance && int(atom.atomic_load(instance,192))!=0 }

fn _edit_begin(ptr handler,u32 id) i32 { 0 }

fn _edit_value(ptr handler,u32 id,f64 value) i32 {
   if _queue_parameter(load64(handler,8),int(id),value,true) { return 0 }
   1
}

fn _restart(ptr handler,i32 flags) i32 { _not_implemented() }

fn _handler(ptr instance) ptr {
   def ptr handler=zalloc(112)
   if !handler { return 0 }
   store64(handler,instance,8)
   ;; The query callback also supports FUnknown, beside the handler IID.
   _uid(ptr_add(handler,24),0x93a0bea3,0x0bd045db,0x8e890b0c,0xc1e46ac6)
   _uid(ptr_add(handler,40),0,0,0xc0000000,0x46)
   store64(handler,ptr_add(handler,24),16)
   store64(handler,ptr_add(handler,56),0)
   store64(handler,_parameter_query,56)
   store64(handler,_host_ref,64) store64(handler,_host_ref,72)
   store64(handler,_edit_begin,80) store64(handler,_edit_value,88)
   store64(handler,_edit_begin,96) store64(handler,_restart,104)
   handler
}

fn _interface(ptr object,ptr scratch) ptr {
   def query=_method(object,0)
   if !query { return 0 }
   store64(scratch,0,16)
   if ffi.any3(query,object,scratch,ptr_add(scratch,16))!=0 { return 0 }
   load64(scratch,16)
}

fn _connect_controller(ptr instance,ptr component,ptr controller,ptr temp) {
   _uid(temp,0x70a4156f,0x6e6e4026,0x989148bf,0xaa60d8d1)
   def ptr audio_connection=_interface(component,temp)
   if !audio_connection { return }
   def ptr edit_connection=_interface(controller,temp)
   mut bool connected=false
   defer {
      if !connected {
         _=ffi.int64one(_method(audio_connection,2),int(audio_connection))
         if edit_connection { _=ffi.int64one(_method(edit_connection,2),int(edit_connection)) }
      }
   }
   if !edit_connection || !_method(audio_connection,3) || !_method(audio_connection,4) ||
   !_method(edit_connection,3) || !_method(edit_connection,4) { return }
   if ffi.any2(_method(audio_connection,3),audio_connection,edit_connection)!=0 { return }
   if ffi.any2(_method(edit_connection,3),edit_connection,audio_connection)!=0 {
      _=ffi.any2(_method(audio_connection,4),audio_connection,edit_connection)
      return
   }
   connected=true
   store64(instance,audio_connection,464) store64(instance,edit_connection,472)
}

fn _controller(ptr instance,ptr factory,ptr temp) {
   def ptr component=load64(instance,176)
   def ptr host=load64(instance,184)
   _uid(temp,0xdcd7bbe3,0x7742448d,0xa874aacc,0x979c759e)
   mut ptr controller=_interface(component,temp)
   mut bool separate=false
   if !controller {
      def get_class=_method(component,5)
      if !get_class || ffi.any2(get_class,component,ptr_add(temp,32))!=0 { return }
      store64(temp,0,16)
      if ffi.pointer4pointerpointerpointerint32(_method(factory,6),factory,ptr_add(temp,32),temp,ptr_add(temp,16))!=0 { return }
      controller=load64(temp,16)
      if !controller || !_method(controller,2) { return }
      def initialize=_method(controller,3)
      if !initialize || !_method(controller,4) || ffi.any2(initialize,controller,host)!=0 {
         _=ffi.int64one(_method(controller,2),int(controller))
         return
      }
      separate=true
   }
   store64(instance,controller,440)
   store32(instance,separate ? 1 : 0,448)
   if separate { _connect_controller(instance,component,controller,temp) }
   def set_handler=_method(controller,16)
   if set_handler {
      def ptr handler=_handler(instance)
      if handler {
         if ffi.any2(set_handler,controller,handler)==0 { store64(instance,handler,456) }
         else { free(handler) }
      }
   }
}

fn _release_controller(ptr instance) {
   def ptr controller=load64(instance,440)
   if !controller { return }
   def ptr handler=load64(instance,456)
   if handler { _=ffi.any2(_method(controller,16),controller,0) }
   def ptr audio_connection=load64(instance,464)
   if audio_connection {
      def ptr edit_connection=load64(instance,472)
      _=ffi.any2(_method(audio_connection,4),audio_connection,edit_connection)
      _=ffi.any2(_method(edit_connection,4),edit_connection,audio_connection)
      _=ffi.int64one(_method(audio_connection,2),int(audio_connection))
      _=ffi.int64one(_method(edit_connection,2),int(edit_connection))
   }
   if load32(instance,448)!=0 { _=ffi.int64one(_method(controller,4),int(controller)) }
   _=ffi.int64one(_method(controller,2),int(controller))
   if handler { free(handler) }
}

fn _name(ptr ptr_text) str {
   mut str out=""
   mut int i=0
   while i<128 {
      def int a=load16(ptr_text,2*i)
      if a==0 { break }
      mut int point=a
      if a>=0xd800 && a<=0xdbff && i+1<128 {
         def int b=load16(ptr_text,2*i+2)
         if b>=0xdc00 && b<=0xdfff { point=65536+((a-0xd800)<<10)+b-0xdc00 i+=1 }
      }
      if point>=0xd800 && point<=0xdfff { point=0xfffd }
      out+=str.chr(point)
      i+=1
   }
   out
}

fn parameters(ptr instance) list {
   def ptr controller=load64(instance,440)
   def count=_method(controller,8)
   def info_at=_method(controller,9)
   if !count || !info_at { return [] }
   def int n=int(ffi.int64one(count,int(controller)))&4294967295
   if n<1 || n>65536 { return [] }
   def ptr info=zalloc(792)
   if !info { return [] }
   defer { free(info) }
   def dict abi=_controller_abi()
   defer { _release_abi(abi) }
   mut rows=[]
   for i in range(min(n,256)) {
      if ffi.pointer3uint64pointerint32(info_at,controller,i,info)!=0 || (load32(info,788)&2)!=0 { continue }
      def int id=load32(info,0)&4294967295
      def str title=_name(ptr_add(info,4))
      def f64 initial=load64_f64(info,776)
      def f64 value=_controller_get(abi,controller,id,initial)
      rows=rows.append({"id":id,"name":title,"default":initial,"value":value,"min":0.0,"max":1.0})
   }
   rows
}

fn _view_type() str {
   os.IS_WINDOWS ? "HWND" : (os.IS_MACOS ? "NSView" : "X11EmbedWindowID")
}

fn create_view(ptr instance) ptr {
   def ptr controller=load64(instance,440)
   def create=_method(controller,17)
   if !create { return 0 }
   def ptr view=__ffi_untag_ptr(ffi.pointer2(create,controller,cstr("editor")))
   if !view || !_method(view,2) { return 0 }
   def supports=_method(view,3)
   if !supports || !_method(view,4) || !_method(view,5) ||
   !_method(view,9) || !_method(view,10) ||
   ffi.any2(supports,view,cstr(_view_type()))!=0 {
      release_view(view)
      return 0
   }
   view
}

fn release_view(ptr view) {
   if view { _=ffi.int64one(_method(view,2),int(view)) }
}

fn attach_view(ptr view,ptr parent) bool {
   view && parent && ffi.any3(_method(view,4),view,parent,cstr(_view_type()))==0
}

fn detach_view(ptr view) {
   if view { _=ffi.int64one(_method(view,5),int(view)) }
}

fn view_size(ptr view,ptr rect) bool {
   view && rect && ffi.any2(_method(view,9),view,rect)==0
}

fn resize_view(ptr view,ptr rect) bool {
   view && rect && ffi.any2(_method(view,10),view,rect)==0
}

fn view_focus(ptr view,bool focused) {
   def method=_method(view,11)
   if method { _=ffi.any2(method,view,focused ? 1 : 0) }
}

fn view_frame(ptr view,ptr frame) bool {
   def method=_method(view,12)
   method && ffi.any2(method,view,frame)==0
}

fn _buffers(ptr instance,ptr planes,int input,int output) {
   ;; ProcessData (80), AudioBusBuffers (24 each), then channel tables.
   store32(instance,1,12) store32(instance,1,16)
   store64(instance,ptr_add(instance,80),24) store64(instance,ptr_add(instance,104),32)
   store32(instance,input,80) store64(instance,ptr_add(instance,128),96)
   store32(instance,output,104) store64(instance,ptr_add(instance,144),120)
   store64(instance,ptr_add(planes,audio.input_left),128)
   store64(instance,ptr_add(planes,audio.input_right),136)
   store64(instance,ptr_add(planes,audio.output_left),144)
   store64(instance,ptr_add(planes,audio.output_right),152)
}

fn open(str file,str id,int rate,str state_file="") dict {
   if !descriptor.supported() || !str.endswith(str.lower(file),".vst3") || id.len!=32 { return {} }
   def str bin=descriptor.binary(file)
   if bin=="" { return {} }
   def any lib=descriptor.load_library(bin)
   if !lib { return {} }
   mut bool ready=false
   defer { if !ready { _=ffi.dlclose(lib) } }
   def get_factory=ffi.dlsym(lib,"GetPluginFactory")
   if !get_factory { return {} }
   def module_state=descriptor.vst_enter(lib,file)
   if !module_state.get("ready",false) { return {} }
   defer { if !ready { descriptor.vst_leave(module_state) } }
   def ptr factory=__ffi_untag_ptr(ffi.pointer0(get_factory))
   if !factory || !_method(factory,2) { return {} }
   defer { _=ffi.int64one(_method(factory,2),int(factory)) }
   if !_method(factory,6) { return {} }
   def ptr temp=zalloc(288)
   if !temp { return {} }
   defer { free(temp) }
   if !descriptor.vst_uid(temp,id) { return {} }
   _uid(ptr_add(temp,16),0xe831ff31,0xf2d54301,0x928ebbee,0x25697802)
   if ffi.pointer4pointerpointerpointerint32(_method(factory,6),factory,temp,ptr_add(temp,16),ptr_add(temp,32))!=0 { return {} }
   def ptr component=load64(temp,32)
   if !component || !_method(component,2) { return {} }
   defer { if !ready { _=ffi.int64one(_method(component,2),int(component)) } }
   if !_method(component,0) || !_method(component,3) || !_method(component,4) ||
   !_method(component,7) || !_method(component,8) || !_method(component,10) || !_method(component,11) { return {} }
   def ptr host=_make_host()
   if !host { return {} }
   defer { if !ready { free(host) } }
   if ffi.any2(_method(component,3),component,host)!=0 { return {} }
   defer { if !ready { _=ffi.int64one(_method(component,4),int(component)) } }
   _uid(temp,0x42043f99,0xb7da453c,0xa569e79d,0x9aaec33d)
   store64(temp,0,16)
   if ffi.any3(_method(component,0),component,temp,ptr_add(temp,16))!=0 { return {} }
   def ptr processor=load64(temp,16)
   if !processor || !_method(processor,2) { return {} }
   defer { if !ready { _=ffi.int64one(_method(processor,2),int(processor)) } }
   if !_method(processor,3) || !_method(processor,5) || !_method(processor,6) ||
   !_method(processor,7) || !_method(processor,8) || !_method(processor,9) { return {} }
   def int input=_channels(component,0,temp)
   def int output=_channels(component,1,temp)
   if input==0 || output==0 { return {} }
   def ptr instance=zalloc(512)
   if !instance { return {} }
   defer { if !ready { free(instance) } }
   def ptr planes=audio.create()
   if !planes { return {} }
   defer { if !ready { free(planes) } }
   _buffers(instance,planes,input,output)
   _setup_parameter_queue(instance)
   store64(instance,processor,160) store64(instance,planes,168)
   store64(instance,component,176) store64(instance,host,184)
   memcpy(ptr_add(instance,480),cstr(str.lower(id)),32)
   _controller(instance,factory,temp)
   defer { if !ready { _release_controller(instance) } }
   if state_file!="" && !_restore_state(instance,state_file) { eprint("Could not restore Nytrix VST3 state.") return {} }
   if !_setup(component,processor,temp,rate,input,output) { return {} }
   def int latency=int(ffi.int64one(_method(processor,6),int(processor)))&4294967295
   ready=true
   {"instance":instance,"lib":lib,"module_state":module_state,"latency":latency}
}

fn close(dict handle) {
   if handle.len==0 { return }
   if handle.len==0 { return }
   def ptr instance=handle.get("instance",0)
   if !instance { return }
   handle["instance"]=0
   def ptr processor=load64(instance,160)
   def ptr component=load64(instance,176)
   _release_controller(instance)
   _=ffi.any2(_method(component,11),component,0)
   _=ffi.int64one(_method(component,4),int(component))
   _=ffi.int64one(_method(processor,2),int(processor))
   _=ffi.int64one(_method(component,2),int(component))
   free(load64(instance,168))
   free(load64(instance,184))
   free(instance)
   descriptor.vst_leave(handle.get("module_state",{}))
   _=ffi.dlclose(handle.get("lib",0))
}

fn start(ptr instance) bool {
   if int(instance)<=1 { return false }
   def ptr processor=load64(instance,160)
   def int result=int(ffi.any2(_method(processor,8),processor,1))&4294967295
   result==0 || result==(os.IS_WINDOWS ? 2147500033 : 3)
}

fn stop(ptr instance) {
   if int(instance)<=1 { return }
   def ptr processor=load64(instance,160)
   _=ffi.any2(_method(processor,8),processor,0)
}

fn process(ptr instance,ptr pcm,int count) bool {
   if int(instance)<=1 || count<1 || count>audio.frames || !pcm { return false }
   def ptr planes=load64(instance,168)
   def ptr processor=load64(instance,160)
   audio.prepare(planes,pcm,count,load32(instance,80))
   store32(instance,count,8)
   store64(instance,0,112)
   store64(instance,0,40)
   mut bool manual=false
   if load32(instance,252)!=0 {
      store64(instance,ptr_add(instance,216),40)
      store32(instance,0,252)
   } elif int(atom.atomic_load(instance,192))==1 {
      store32(instance,load32(instance,200),248)
      store64(instance,load64(instance,208),264)
      store64(instance,ptr_add(instance,216),40)
      manual=true
   }
   def int result=ffi.any2(_method(processor,9),processor,instance)
   if manual { atom.atomic_store(instance,0,192) }
   if result!=0 { return false }
   audio.commit(planes,pcm,count,load32(instance,104))
   true
}
