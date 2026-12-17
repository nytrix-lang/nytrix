;; A 128-sample staging block between voice rendering and track strips.
;; Every lane uses the same quantum so dry lanes stay phase aligned.
module core.os.sound.daw.plugin.track_buffer(create,frames,lanes,input,output,clock,exchange_sample,write_clock,align,align_clock)
use core

def int frames=128
def int lanes=6
def int stride=frames*8

fn create() ptr { zalloc(2*lanes*stride+frames*4) }

fn input(ptr buffer,int lane) ptr { ptr_add(buffer,lane*stride) }

fn output(ptr buffer,int lane) ptr { ptr_add(buffer,(lanes+lane)*stride) }

fn clock(ptr buffer) ptr { ptr_add(buffer,2*lanes*stride) }

fn exchange_sample(ptr buffer,int lane,int frame,f64 left,f64 right) ptr {
   def ptr sample=ptr_add(input(buffer,lane),frame*8)
   store32_f32(sample,left) store32_f32(sample,right,4)
   ptr_add(output(buffer,lane),frame*8)
}

fn write_clock(ptr buffer,int sample,int position) {
   store32(clock(buffer),position,sample*4)
}

fn align(ptr history,int length,int cursor,ptr input,ptr output,int count) int {
   if length==0 {
      if input!=output { memcpy(output,input,count*8) }
      return 0
   }
   mut int at=cursor
   mut int i=0
   while i<count {
      def ptr queued=ptr_add(history,at*8)
      def ptr sample=ptr_add(input,i*8)
      def int left=load32(queued)
      def int right=load32(queued,4)
      memcpy(queued,sample,8)
      store32(output,left,i*8)
      store32(output,right,i*8+4)
      at+=1
      if at==length { at=0 }
      i+=1
   }
   at
}

fn align_clock(ptr history,int length,int cursor,ptr clock,int count) int {
   mut int at=cursor
   mut int i=0
   while i<count {
      def int value=load32(clock,i*4)
      store32(clock,load32(history,at*4),i*4)
      store32(history,value,at*4)
      at+=1
      if at==length { at=0 }
      i+=1
   }
   at
}
