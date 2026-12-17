;; One worker-owned note block and stereo instrument gain envelope. Events
;; stay sorted by sample offset. Tracker and live notes use separate IDs.
module core.os.sound.daw.plugin.notes(create,reset,add,expression,offset,gains,limit,lane)
use core
use core.os.sound.daw.plugin.block as audio

def int limit=512

fn create(int track) ptr {
   def ptr notes=zalloc(16+limit*24+audio.frames*8)
   if notes { store32(notes,track,4) }
   notes
}

fn reset(ptr notes) {
   store32(notes,0,0) store32(notes,0,8)
}

fn lane(ptr notes) int { load32(notes,4) }

fn offset(ptr notes,int index) ptr { ptr_add(notes,16+index*24) }

fn add(ptr notes,int frame,int kind,int id,int channel,int pitch,f64 velocity) {
   def int count=load32(notes,0)
   if count>=limit { store32(notes,1,8) return }
   def ptr point=offset(notes,count)
   store32(point,frame,0)
   store32(point,id,4)
   store16(point,kind,8)
   store16(point,channel,10)
   store16(point,pitch,12)
   store64_f64(point,velocity,16)
   store32(notes,count+1,0)
}

fn expression(ptr notes,int control,int channel,int raw,int bend_range,int key=-1,int id=-1) {
   ;; Expression records share the fixed event stride. Offset 14 holds the
   ;; unscaled controller word and the double holds the CLAP unit value.
   def int count=load32(notes,0)
   if count>=limit { store32(notes,1,8) return }
   def ptr point=offset(notes,count)
   store32(point,0,0) store32(point,id,4) store16(point,4,8)
   store16(point,channel,10) store16(point,key,12) store16(point,raw,14)
   def int native_id=control==0 ? 2 : (control==1 ? 6 : 5)
   ;; The expression ID fits the high byte of the kind field.
   store8(point,native_id,9)
   def f64 value=control==0 ? float(raw-8192)*float(bend_range)/8192.0 : float(raw)/127.0
   store64_f64(point,value,16)
   store32(notes,count+1,0)
}

fn gains(ptr notes) ptr { ptr_add(notes,16+limit*24) }
