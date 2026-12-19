;; CLAP control-thread lifecycle and raw audio-thread block processor.
;; CLAP's 64-bit C ABI uses planar channels and a sample clock in frames.
module core.os.sound.daw.plugin.clap(render,open,close,start,stop,process,service,parameter,parameter_pending,prepare_parameter,automatic,save_state,event,parameters,send_ump,reset_ump,capture,choose,create_output,push_output,read_output,input_limit)
use core
use core.os (file_exists)
use core.os.atomic as atom
use core.math.float (is_nan,is_inf)
use core.os.ffi as ffi
use core.str as str
use core.os.prim as os
use core.os.sound.source as source
use core.os.sound.daw.engine as engine
use core.os.sound.daw.plugin.block as audio
use core.os.sound.daw.plugin.notes as notes
use core.os.sound.ump as packet
use core.os.sound.daw.plugin.umpqueue as ump
use core.os.sound.daw.plugin.descriptor as descriptor
use core.os.sound.daw.plugin.stateio as state_io

;; Note encoding and bounded audio-to-control CLAP core events.
def int input_limit=notes.limit+16
def int capacity=64
def int sysex_limit=1024
def int output_stride=56+sysex_limit

fn choose(ptr plugin,ptr ports) int {
   def count=descriptor.native_method(ports,0)
   def get=descriptor.native_method(ports,8)
   if !count || !get || int(ffi.any2(count,plugin,1))<1 { return 0 }
   def ptr info=zalloc(272)
   if !info { return 0 }
   defer { free(info) }
   if (ffi.pointer4uint32uint64pointerint32(get,plugin,0,1,info)&255)==0 { return 0 }
   def int accepted=load32(info,4)
   def int hint=load32(info,8)
   mut int chosen=0
   if (accepted&1)!=0 { chosen=1 }
   elif (hint==2 || hint==4 || hint==8) && (accepted&hint)!=0 { chosen=hint }
   elif (accepted&8)!=0 { chosen=8 }
   elif (accepted&4)!=0 { chosen=4 }
   else { chosen=accepted&2 }
   chosen==0 ? 0 : (chosen|((accepted&8)<<4))
}

fn _midi(ptr dst,int dialect,int frame,int status,int data1,int data2) {
   memset(dst,0,40)
   store32(dst,24,0) store32(dst,frame,4)
   if dialect==8 {
      store32(dst,36,0) store16(dst,12,10)
      ;; MIDI 2.0 Channel Voice for note on/off, MIDI 1.0 UMP for control
      ;; messages whose source representation is already seven-bit MIDI.
      if (status&224)==128 {
         store32(dst,0x40000000|(status<<16)|(data1<<8),20)
         def int velocity=int((data2*65535+63)/127)
         store32(dst,velocity<<16,24)
      } else {
         store32(dst,0x20000000|(status<<16)|(data1<<8)|data2,20)
      }
   } else {
      store16(dst,10,10)
      store8(dst,status,18) store8(dst,data1,19) store8(dst,data2,20)
   }
}

fn _expression(ptr dst,ptr src,int dialect) {
   def int frame=load32(src,0)
   def int id=load8(src,9)
   def int raw=load16(src,14)
   def int channel=load16(src,10)&15
   if dialect!=1 {
      if id==2 { _midi(dst,dialect,frame,224+channel,raw&127,(raw>>7)&127) }
      elif id==6 { _midi(dst,dialect,frame,208+channel,raw,0) }
      else { _midi(dst,dialect,frame,176+channel,74,raw) }
      return
   }
   memset(dst,0,40)
   store32(dst,40,0) store32(dst,frame,4) store16(dst,4,10)
   store32(dst,id,16) store32(dst,load32(src,4),20)
   store16(dst,channel,26) store16(dst,load16(src,12),28)
   store64(dst,load64(src,16),32)
}

fn _native(ptr dst,ptr src,bool panic) {
   memset(dst,0,40)
   store32(dst,40,0)
   if panic {
      store16(dst,2,10) store32(dst,-1,16) store16(dst,-1,22) store16(dst,-1,24)
      return
   }
   store32(dst,load32(src,0),4)
   store16(dst,load16(src,8),10)
   store32(dst,load32(src,4),16)
   store16(dst,load16(src,10),22)
   store16(dst,load16(src,12),24)
   store64(dst,load64(src,16),32)
}

fn _all_off(ptr target,int dialect,int frame) {
   mut int channel=0
   while channel<16 {
      _midi(ptr_add(target,channel*40),dialect,frame,176+channel,120,0)
      channel+=1
   }
}

fn capture(ptr target,ptr source,int dialect) int {
   def bool panic=load32(source,8)!=0
   def int count=panic ? 1 : load32(source,0)
   mut int n=0
   mut int i=0
   while i<count {
      def ptr dst=ptr_add(target,n*40)
      def ptr src=notes.offset(source,i)
      if !panic && load8(src,8)==4 {
         if dialect!=2 {
            if n>=input_limit { _all_off(target,dialect,0) return 16 }
            _expression(dst,src,dialect)
            n+=1
         }
      } elif dialect==1 {
         _native(dst,src,panic)
         n+=1
      } else {
         def int frame=panic ? 0 : load32(src,0)
         if panic || load16(src,8)==2 {
            if n>input_limit-16 { _all_off(target,dialect,0) return 16 }
            _all_off(dst,dialect,frame)
            n+=16
         } else {
            if n>=input_limit { _all_off(target,dialect,0) return 16 }
            def int channel=load16(src,10)&15
            def int velocity=int(load64_f64(src,16)*127.0+0.5)
            def bool on=load16(src,8)==0
            _midi(dst,dialect,frame,(on ? 144 : 128)+channel,load16(src,12),on ? max(1,velocity) : velocity)
            n+=1
         }
      }
      i+=1
   }
   n
}

fn create_output() ptr {
   def ptr ring=zalloc(32+capacity*output_stride)
   if ring { atom.atomic_store(ring,0,0) atom.atomic_store(ring,0,8) }
   ring
}

fn push_output(ptr ring,ptr event) u8 {
   if !event || load16(event,8)!=0 { return 0 }
   def int kind=load16(event,10)
   mut int expected=0
   if kind==0 || kind==1 || kind==3 || kind==4 || kind==11 { expected=40 }
   elif kind==5 || kind==6 { expected=56 }
   elif kind==7 || kind==8 { expected=20 }
   elif kind==10 { expected=24 }
   elif kind==12 { expected=36 }
   if expected==0 || load32(event,0)!=expected { return 0 }
   def int time=load32(event,4)
   if time>=load32(ring,20) { return 0 }
   def int write=int(atom.atomic_load(ring,0))
   if write-int(atom.atomic_load(ring,8))>=capacity { return 0 }
   def ptr dst=ptr_add(ring,32+(write&(capacity-1))*output_stride)
   if kind==11 {
      def ptr payload=load64(event,24)
      def int size=load32(event,32)
      if size<1 || size>sysex_limit || !payload { return 0 }
      memcpy(ptr_add(dst,56),payload,size)
   }
   memcpy(dst,event,expected)
   store32(dst,time+load32(ring,16),4)
   atom.atomic_store(ring,write+1,0)
   1
}

fn _decode(ptr row) dict {
   def int kind=load16(row,10)
   def int sample=load32(row,4)
   if kind==0 || kind==1 || kind==3 {
      return {"type":kind==3 ? "note_end" : "note","on":kind==0,"port":load16(row,20),
         "channel":load16(row,22),"key":load16(row,24),"note":load32(row,16),"velocity":load64_f64(row,32),"sample":sample}
   }
   if kind==4 {
      return {"type":"expression","expression":load32(row,16),"note":load32(row,20),"port":load16(row,24),
         "channel":load16(row,26),"key":load16(row,28),"value":load64_f64(row,32),"sample":sample}
   }
   if kind==5 || kind==6 {
      return {"type":kind==5 ? "param" : "param_mod","id":load32(row,16),"value":load64_f64(row,48),"sample":sample}
   }
   if kind==7 || kind==8 { return {"type":kind==7 ? "param_begin" : "param_end","id":load32(row,16),"sample":sample} }
   if kind==10 {
      return {"type":"midi","port":load16(row,16),"status":load8(row,18),"a":load8(row,19),"b":load8(row,20),"sample":sample}
   }
   if kind==11 {
      mut list payload=[]
      for i in range(load32(row,32)) { payload=payload.append(load8(row,56+i)) }
      return {"type":"sysex","port":load16(row,16),"data":payload,"sample":sample}
   }
   if kind==12 {
      mut list words=[]
      for i in range(packet.word_count(load32(row,20))) { words=words.append(load32(row,20+i*4)) }
      return {"type":"midi2","port":load16(row,16),"words":words,"sample":sample}
   }
   {}
}

fn read_output(ptr ring) dict {
   def int read=int(atom.atomic_load(ring,8))
   if read==int(atom.atomic_load(ring,0)) { return {} }
   def dict result=_decode(ptr_add(ring,32+(read&(capacity-1))*output_stride))
   atom.atomic_store(ring,read+1,8)
   result
}

;; Plugin lifecycle and block processing.
def int block=audio.frames
def int max_state=16777216

fn _method(ptr object,int at) any {
   descriptor.native_method(object,at)
}

fn _extension(ptr host,ptr id) ptr { 0 }

fn _request_restart(ptr host) { atom.atomic_store(load64(host,16),1,0) }

fn _request_process(ptr host) { ;; Offline rendering processes every block.
}

fn _request_callback(ptr host) { atom.atomic_store(load64(host,16),1,8) }

fn _activate(ptr plugin,int rate) bool {
   ;; CLAP activate mixes double and integer arguments. Resolve libffi only
   ;; when a plug-in is activated, keeping it an optional dependency.
   def list libraries=os.IS_WINDOWS ? ["libffi-8.dll","libffi-7.dll","libffi.dll"] : (os.IS_MACOS ? ["/usr/lib/libffi.dylib","libffi.dylib"] : ["libffi.so.8"])
   mut any abi=0
   for library in libraries {
      abi=ffi.dlopen(library,ffi.RTLD_NOW())
      if abi { break }
   }
   if !abi { return false }
   defer { _=ffi.dlclose(abi) }
   def prep=ffi.dlsym(abi,"ffi_prep_cif")
   def call=ffi.dlsym(abi,"ffi_call")
   def ptr p=__ffi_untag_ptr(ffi.dlsym(abi,"ffi_type_pointer"))
   def ptr d=__ffi_untag_ptr(ffi.dlsym(abi,"ffi_type_double"))
   def ptr u=__ffi_untag_ptr(ffi.dlsym(abi,"ffi_type_uint32"))
   def ptr b=__ffi_untag_ptr(ffi.dlsym(abi,"ffi_type_uint8"))
   if !prep || !call || !p || !d || !u || !b { return false }
   def ptr mem=zalloc(160)
   if !mem { return false }
   defer { free(mem) }
   def ptr types=ptr_add(mem,64)
   def ptr args=ptr_add(mem,96)
   store64(types,p,0) store64(types,d,8) store64(types,u,16) store64(types,u,24)
   def int convention=os.IS_WINDOWS ? 1 : (os.IS_X86_64 ? 2 : 1)
   if ffi.any5(prep,mem,convention,4,b,types)!=0 { return false }
   store64(mem,plugin,128)
   store64_f64(mem,float(rate),136)
   store32(mem,1,144) store32(mem,block,148)
   store64(args,ptr_add(mem,128),0) store64(args,ptr_add(mem,136),8)
   store64(args,ptr_add(mem,144),16) store64(args,ptr_add(mem,148),24)
   def ptr activate=load64(plugin,32)
   ffi.void4(call,mem,activate,ptr_add(mem,152),args)
   load8(mem,152)!=0
}

fn _ports(ptr plugin,ptr ports,bool input) int {
   def count=_method(ports,0)
   def get=_method(ports,8)
   if !get || !count { return -1 }
   def int ports_count=int(ffi.any2(count,plugin,input ? 1 : 0))&4294967295
   if ports_count==0 { return 0 }
   if ports_count!=1 { return -1 }
   ;; clap_audio_port_info has a 256 byte name followed by flags and width.
   def ptr info=zalloc(288)
   if !info { return -1 }
   defer { free(info) }
   if (ffi.pointer4uint32uint64pointerint32(get,plugin,0,input ? 1 : 0,info)&255)==0 { return -1 }
   def int channels=load32(info,264)
   channels>=1 && channels<=2 ? channels : -1
}

fn _read_state(ptr stream,ptr target,i64 count) i64 {
   def ptr context=load64(stream)
   def int cursor=load64(context,16)
   def int left=load64(context,8)-cursor
   if count<0 || !target { return -1 }
   def int size=count<left ? int(count) : left
   if size>0 {
      memcpy(target,ptr_add(load64(context,0),cursor),size)
      store64(context,cursor+size,16)
   }
   size
}

fn _restore(ptr plugin,ptr state,str filename) bool {
   def load=_method(state,8)
   if !load { return false }
   def ptr data=malloc(max_state+1)
   if !data { return false }
   defer { free(data) }
   def int n=state_io.read(filename,data,max_state+1)
   if n<0 || n>max_state { return false }
   def ptr mem=zalloc(40)
   if !mem { return false }
   defer { free(mem) }
   store64(mem,data,0) store64(mem,n,8)
   store64(mem,mem,24) store64(mem,_read_state,32)
   (int(ffi.any2(load,plugin,ptr_add(mem,24)))&255)!=0
}

fn _event_count(ptr list_ref) u32 {
   def ptr instance=load64(list_ref)
   load32(instance,200)+load32(instance,360)
}

fn _event_get(ptr list_ref,u32 index) ptr {
   if index>=_event_count(list_ref) { return 0 }
   def ptr instance=load64(list_ref)
   def int parameter_count=load32(instance,200)
   if int(index)<parameter_count { return ptr_add(instance,208) }
   ptr_add(instance,368+(int(index)-parameter_count)*40)
}

fn _event_output(ptr list_ref,ptr event) u8 { push_output(load64(list_ref),event) }

fn event(ptr instance) dict {
   "Read a copied CLAP output event on the control thread."
   read_output(load64(instance,184))
}

fn _parameter_event(ptr plugin,ptr params,ptr ev,int id,f64 value) bool {
   def count=_method(params,0)
   def info_at=_method(params,8)
   if !count || !info_at || id<0 || id>=4294967295 || is_nan(value) || is_inf(value) { return false }
   def int n=int(ffi.int64one(count,int(plugin)))&4294967295
   if n>65536 { return false }
   def ptr info=zalloc(1320)
   if !info { return false }
   defer { free(info) }
   for i in range(n) {
      if (ffi.pointer3uint64pointerint32(info_at,plugin,i,info)&255)==0 || load32(info,0)!=id { continue }
      if (load32(info,4)&8)!=0 || value<load64_f64(info,1296) || value>load64_f64(info,1304) { return false }
      store32(ev,56,0)
      store16(ev,5,10) ;; CLAP_EVENT_PARAM_VALUE
      store32(ev,id,16)
      store64(ev,load64(info,8),24)
      store32(ev,-1,32) store16(ev,-1,36) store16(ev,-1,38) store16(ev,-1,40)
      store64_f64(ev,value,48)
      return true
   }
   false
}

fn _buffers(ptr mem,ptr planes,int input,int output) {
   ;; CLAP process (64), two buffers (32 each), channels, event lists.
   def ptr audio_in=ptr_add(mem,64)
   def ptr audio_out=ptr_add(mem,96)
   if input>0 { store64(mem,audio_in,24) store32(mem,1,40) }
   store64(mem,audio_out,32) store32(mem,1,44)
   store64(mem,ptr_add(mem,160),48) store64(mem,ptr_add(mem,184),56)
   store64(audio_in,ptr_add(mem,128),0) store32(audio_in,input,16)
   store64(audio_out,ptr_add(mem,144),0) store32(audio_out,output,16)
   store64(mem,ptr_add(planes,audio.input_left),128)
   store64(mem,ptr_add(planes,audio.input_right),136)
   store64(mem,ptr_add(planes,audio.output_left),144)
   store64(mem,ptr_add(planes,audio.output_right),152)
   store64(mem,mem,160)
   store64(mem,_event_count,168) store64(mem,_event_get,176)
   store64(mem,_event_output,192)
}

fn service(ptr instance) {
   "Dispatch requests on the control thread between UI frames."
   def ptr host=load64(instance,288)
   def ptr plugin=load64(instance,272)
   if int(atom.atomic_exchange(load64(host,16),0,8))!=0 {
      def main=_method(plugin,88)
      if main { ffi.void1(main,plugin) }
   }
}

fn start(ptr instance) bool {
   if int(instance)<=1 { return false }
   def ptr plugin=load64(instance,272)
   (ffi.int64one(_method(plugin,48),int(plugin))&255)!=0
}

fn stop(ptr instance) {
   if int(instance)<=1 { return }
   def ptr plugin=load64(instance,272)
   ffi.void1(_method(plugin,56),plugin)
}

fn process(ptr instance,ptr pcm,int count,ptr captured=0,int block_offset=0) bool {
   "Process in place. A failed block leaves the caller's dry samples intact."
   if int(instance)<=1 || count<1 || count>block || !pcm { return false }
   def ptr host=load64(instance,288)
   if int(atom.atomic_load(load64(host,16),0))!=0 { return false }
   def bool manual=load32(instance,200)==0 && int(atom.atomic_load(instance,296))==1
   if manual {
      memcpy(ptr_add(instance,208),ptr_add(instance,304),56)
      store32(instance,1,200)
   }
   def int raw_count=ump.capture(load64(instance,264),ptr_add(instance,368))
   mut int note_count=0
   if captured {
      note_count=capture(ptr_add(instance,368+40*raw_count),captured,load32(instance,364))
   }
   store32(instance,note_count+raw_count,360)
   def ptr ring=load64(instance,184)
   store32(ring,block_offset,16) store32(ring,count,20)
   def ptr planes=load64(instance,280)
   audio.prepare(planes,pcm,count,load32(instance,80))
   store64(instance,0,120)
   store32(instance,count,8)
   def ptr plugin=load64(instance,272)
   def int code=int(ffi.any2(_method(plugin,72),plugin,instance))&4294967295
   ;; A state snapshot must not see the parameter acknowledged until the
   ;; plug-in has consumed it in process(), not merely copied it to the input list.
   if manual { atom.atomic_store(instance,0,296) }
   store32(instance,0,200) store32(instance,0,360)
   if code<1 || code>4 { return false }
   store64(instance,load64(instance)+count,0)
   def int out_channels=load32(instance,112)
   if captured { audio.mix(planes,pcm,notes.gains(captured),count,out_channels) }
   else { audio.commit(planes,pcm,count,out_channels) }
   true
}

fn send_ump(ptr instance,list words) bool { instance && ump.send(load64(instance,264),words) }

fn reset_ump(ptr instance) {
   if instance { ump.reset(load64(instance,264)) }
}

fn parameters(ptr instance) list {
   def ptr plugin=load64(instance,272)
   def ptr params=__ffi_untag_ptr(ffi.pointer2(_method(plugin,80),plugin,cstr("clap.params")))
   def count=_method(params,0)
   def info_at=_method(params,8)
   def get_value=_method(params,16)
   if !count || !info_at { return [] }
   def int n=int(ffi.int64one(count,int(plugin)))&4294967295
   if n<1 || n>65536 { return [] }
   def ptr info=zalloc(1328)
   if !info { return [] }
   defer { free(info) }
   mut rows=[]
   for i in range(min(n,256)) {
      if (ffi.pointer3uint64pointerint32(info_at,plugin,i,info)&255)==0 || (load32(info,4)&8)!=0 { continue }
      store8(info,0,271)
      def int id=load32(info,0)
      def f64 initial=load64_f64(info,1312)
      def f64 current=get_value && (ffi.pointer3uint64pointerint32(get_value,plugin,id,info+1320)&255)!=0 ? load64_f64(info,1320) : initial
      rows=rows.append({"id":id,"name":str.cstr_to_str(info,16),"default":initial,"value":current,
            "min":load64_f64(info,1296),"max":load64_f64(info,1304)})
   }
   rows
}

fn prepare_parameter(ptr instance,ptr dest,int id,f64 value) bool {
   def ptr plugin=load64(instance,272)
   def ptr params=__ffi_untag_ptr(ffi.pointer2(_method(plugin,80),plugin,cstr("clap.params")))
   _parameter_event(plugin,params,dest,id,value)
}

fn automatic(ptr instance,ptr point) {
   memcpy(ptr_add(instance,208),point,56)
   store32(instance,1,200)
}

fn parameter(ptr instance,int id,f64 value) bool {
   "Validate on the main thread and publish the point for the next block."
   if int(atom.atomic_load(instance,296))!=0 { return false }
   if !prepare_parameter(instance,ptr_add(instance,304),id,value) { return false }
   atom.atomic_store(instance,1,296)
   true
}

fn parameter_pending(ptr instance) bool { instance && int(atom.atomic_load(instance,296))!=0 }

fn _write_state(ptr stream,ptr input,i64 count) i64 {
   def ptr state=load64(stream)
   def int cursor=load64(state,8)
   if count<0 || count>max_state-cursor || (!input && count>0) {
      store64(state,1,16)
      return -1
   }
   if count>0 {
      memcpy(ptr_add(load64(state),cursor),input,int(count))
      store64(state,cursor+count,8)
   }
   count
}

fn save_state(ptr instance,str file) bool {
   "Call from the control thread. A successful save writes a new CLAP state file."
   if file=="" || file_exists(file) { return false }
   def ptr plugin=load64(instance,272)
   def ptr ext=__ffi_untag_ptr(ffi.pointer2(_method(plugin,80),plugin,cstr("clap.state")))
   def save=_method(ext,0)
   if !save { return false }
   def ptr stream=zalloc(40)
   if !stream { return false }
   defer { free(stream) }
   def ptr payload=malloc(max_state)
   if !payload { return false }
   defer { free(payload) }
   store64(stream,payload,0)
   store64(stream,stream,24) store64(stream,_write_state,32)
   if (int(ffi.any2(save,plugin,ptr_add(stream,24)))&255)==0 || load64(stream,16)!=0 { return false }
   def int n=load64(stream,8)
   state_io.save(file,payload,n)
}

fn close(dict handle) {
   "Release only after the audio worker stops."
   if handle.len==0 { return }
   def ptr instance=handle.get("instance",0)
   if !instance { return }
   handle["instance"]=0
   def ptr plugin=load64(instance,272)
   ffi.void1(_method(plugin,40),plugin)
   ffi.void1(_method(plugin,24),plugin)
   if load64(instance,264) { free(load64(instance,264)) }
   free(load64(instance,184))
   free(load64(instance,280))
   free(load64(instance,288))
   free(instance)
   ffi.void0(handle.get("deinit",0))
   _=ffi.dlclose(handle.get("lib",0))
}

fn open(str file,str id,int rate,str state_file="",int param_id=-1,f64 value=0.0,bool instrument=false) dict {
   mut bool ready=false
   if !descriptor.supported() || !str.endswith(str.lower(file),".clap") { return {} }
   def str bin=descriptor.binary(file)
   if bin=="" { return {} }
   def any lib=descriptor.load_library(bin)
   if !lib { return {} }
   defer { if !ready { _=ffi.dlclose(lib) } }
   def ptr entry=__ffi_untag_ptr(ffi.dlsym(lib,"clap_entry"))
   def init=_method(entry,16)
   def deinit=_method(entry,24)
   def get_factory=_method(entry,32)
   if !entry || load32(entry)!=1 || !init || !deinit || !get_factory ||
   (ffi.int64one(init,int(cstr(file)))&255)==0 { return {} }
   defer { if !ready { ffi.void0(deinit) } }
   def ptr factory=__ffi_untag_ptr(ffi.pointer1(get_factory,cstr("clap.plugin-factory")))
   def create=_method(factory,16)
   if !create { return {} }
   def ptr host=zalloc(104)
   if !host { return {} }
   defer { if !ready { free(host) } }
   store32(host,1,0) store32(host,2,4)
   store64(host,ptr_add(host,88),16)
   atom.atomic_store(ptr_add(host,88),0,0) atom.atomic_store(ptr_add(host,88),0,8)
   store64(host,cstr("Nytrix DAW"),24) store64(host,cstr("Nytrix"),32)
   store64(host,cstr("https://nytrix.org/"),40) store64(host,cstr("1.0"),48)
   store64(host,_extension,56) store64(host,_request_restart,64)
   store64(host,_request_process,72) store64(host,_request_callback,80)
   def ptr plugin=__ffi_untag_ptr(ffi.pointer3(create,factory,host,cstr(id)))
   if !plugin { return {} }
   def destroy=_method(plugin,24)
   if !destroy { return {} }
   defer { if !ready { ffi.void1(destroy,plugin) } }
   def initialize=_method(plugin,16)
   def deactivate=_method(plugin,40)
   def start=_method(plugin,48)
   def stop=_method(plugin,56)
   def extend=_method(plugin,80)
   def ptr effect=load64(plugin,72)
   if !initialize || !load64(plugin,32) || !deactivate || !start || !stop || !effect || !extend ||
   (ffi.int64one(initialize,int(plugin))&255)==0 { return {} }
   if state_file!="" {
      def ptr state=__ffi_untag_ptr(ffi.pointer2(extend,plugin,cstr("clap.state")))
      if !_restore(plugin,state,state_file) { eprint("Could not restore CLAP state.") return {} }
   }
   def ptr ports=__ffi_untag_ptr(ffi.pointer2(extend,plugin,cstr("clap.audio-ports")))
   def int input=_ports(plugin,ports,true)
   def int output=_ports(plugin,ports,false)
   mut int dialect=0
   if instrument {
      def ptr note_ports=__ffi_untag_ptr(ffi.pointer2(extend,plugin,cstr("clap.note-ports")))
      dialect=choose(plugin,note_ports)
   }
   if output<=0 || (!instrument && input<=0) || (instrument && (input!=0 || dialect==0)) {
      eprint(instrument ? "Select a CLAP instrument with a CLAP note input and one mono or stereo output." :
         "Select a CLAP effect with one mono or stereo input and output.")
      return {}
   }
   def bool accepts_ump=(dialect&128)!=0
   def int size=368+(instrument ? 40*input_limit : 0)+(accepts_ump ? 40*ump.event_capacity : 0)
   def ptr instance=zalloc(size)
   if !instance { return {} }
   defer { if !ready { free(instance) } }
   def ptr planes=audio.create()
   if !planes { return {} }
   defer { if !ready { free(planes) } }
   def ptr ring=create_output()
   if !ring { return {} }
   defer { if !ready { free(ring) } }
   _buffers(instance,planes,input,output)
   store64(instance,ring,184) store32(instance,dialect&15,364)
   mut ptr packets=0
   if accepts_ump {
      packets=ump.create()
      if !packets { return {} }
      store64(instance,packets,264)
   }
   defer { if !ready && packets { free(packets) } }
   atom.atomic_store(instance,0,296)
   if param_id>=0 {
      def ptr params=__ffi_untag_ptr(ffi.pointer2(extend,plugin,cstr("clap.params")))
      if !_parameter_event(plugin,params,ptr_add(instance,208),param_id,value) {
         eprint("CLAP parameter is unavailable, read-only or outside its range.")
         return {}
      }
      store32(instance,1,200)
   }
   if !_activate(plugin,rate) { eprint("CLAP activation failed (requires compatible native libffi).") return {} }
   store64(instance,plugin,272)
   store64(instance,planes,280)
   store64(instance,host,288)
   def ptr latency_ext=__ffi_untag_ptr(ffi.pointer2(extend,plugin,cstr("clap.latency")))
   def get_latency=_method(latency_ext,0)
   mut int latency=0
   if get_latency { latency=int(ffi.int64one(get_latency,int(plugin)))&4294967295 }
   ready=true
   {"instance":instance,"lib":lib,"deinit":deinit,"latency":latency}
}

fn render(str file,str id,dict song,str out,str state_file="",int param_id=-1,f64 value=0.0) bool {
   def int rate=48000
   def handle=open(file,id,rate,state_file,param_id,value)
   if handle.len==0 { return false }
   def ptr instance=handle.get("instance",0)
   if !instance { return false }
   defer { close(handle) }
   def ptr e=engine.create(rate)
   if !e { return false }
   defer { engine.release(e) }
   def int n=engine.submit(e,song)
   if n<1 || !engine.command(e,engine.PLAY) { return false }
   def int frames=n+rate
   def ptr pcm=malloc(frames*4)
   def ptr scratch=malloc(block*8)
   defer { if pcm { free(pcm) } if scratch { free(scratch) } }
   if !pcm || !scratch || !start(instance) { return false }
   defer { stop(instance) }
   mut int pos=0
   while pos<frames {
      service(instance)
      mut int count=block
      if frames-pos<count { count=frames-pos }
      if !engine.process(e,scratch,count,false,true) || !process(instance,scratch,count) {
         eprint("CLAP processing failed at frame "+to_str(pos)+".")
         return false
      }
      audio.pcm16(scratch,ptr_add(pcm,4*pos),count)
      pos+=count
   }
   service(instance)
   source.write_wav(source.make_memory_source(pcm,frames*4,2,rate,16),out)
}
