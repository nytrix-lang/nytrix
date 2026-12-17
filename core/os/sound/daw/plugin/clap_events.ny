;; Note encoding and a bounded audio-to-control queue for CLAP core events.
module core.os.sound.daw.plugin.clap_events(capture,choose,create_output,push_output,read_output,input_limit)
use core
use core.os.atomic as atom
use core.os.ffi as ffi
use core.os.sound.daw.plugin.descriptor (native_method)
use core.os.sound.daw.plugin.notes as notes
use core.os.sound.ump as ump

def int input_limit=notes.limit+16
def int capacity=64
def int sysex_limit=1024
def int output_stride=56+sysex_limit

fn choose(ptr plugin,ptr ports) int {
   def count=native_method(ports,0)
   def get=native_method(ports,8)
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
      for i in range(ump.word_count(load32(row,20))) { words=words.append(load32(row,20+i*4)) }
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
