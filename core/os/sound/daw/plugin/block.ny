;; One preallocated planar stereo block shared by the native plug-in adapters.
module core.os.sound.daw.plugin.block(create,prepare,commit,mix,pcm16,frames,input_left,input_right,output_left,output_right)
use core

;; Emit independent constant initializers from one block capacity, avoiding
;; module-global lookups in the bundled standard library's initializers.
comptime template _block_layout(capacity) {
   def int frames=${capacity}
   def int input_left=0
   def int input_right=4*${capacity}
   def int output_left=8*${capacity}
   def int output_right=12*${capacity}
}

comptime emit _block_layout(512)

fn create() ptr { zalloc(16*frames) }

fn prepare(ptr planes,ptr pcm,int count,int channels) {
   def ptr right=ptr_add(planes,input_right)
   mut int i=0
   while i<count && channels>0 {
      def f64 l=load32_f32(pcm,8*i)
      def f64 r=load32_f32(pcm,8*i+4)
      store32_f32(planes,channels==1 ? (l+r)*0.5 : l,4*i)
      store32_f32(right,r,4*i)
      i+=1
   }
   memset(ptr_add(planes,output_left),0,8*frames)
}

fn commit(ptr planes,ptr pcm,int count,int channels) {
   def ptr left=ptr_add(planes,output_left)
   def ptr right=ptr_add(planes,channels==1 ? output_left : output_right)
   mut int i=0
   while i<count {
      store32_f32(pcm,load32_f32(left,4*i),8*i)
      store32_f32(pcm,load32_f32(right,4*i),8*i+4)
      i+=1
   }
}

fn mix(ptr planes,ptr pcm,ptr envelope,int count,int channels) {
   def ptr left=ptr_add(planes,output_left)
   def ptr right=ptr_add(planes,channels==1 ? output_left : output_right)
   mut int i=0
   while i<count {
      def f64 l=load32_f32(left,4*i)
      def f64 r=load32_f32(right,4*i)
      if l>= -1.0e20 && l<=1.0e20 { store32_f32(pcm,load32_f32(pcm,8*i)+l*load32_f32(envelope,8*i),8*i) }
      if r>= -1.0e20 && r<=1.0e20 { store32_f32(pcm,load32_f32(pcm,8*i+4)+r*load32_f32(envelope,8*i+4),8*i+4) }
      i+=1
   }
}

fn _sample16(f64 s) int {
   if s!=s { return 0 }
   if s>=1.0 { return 32767 }
   if s<= -1.0 { return -32768 }
   int(s*32767.0+(s<0.0 ? -0.5 : 0.5))
}

fn pcm16(ptr float_pcm,ptr output,int count) {
   mut int i=0
   while i<count*2 {
      store16(output,_sample16(load32_f32(float_pcm,4*i)),2*i)
      i+=1
   }
}
