;; A quiet diagnostic tone mixed into the live DAW output only.
module core.os.sound.daw.startup(frames,mix)
use core
use core.math (sin)

fn frames(int rate) int { rate>0 ? int(float(rate)*0.18) : 0 }

fn _add(ptr pcm,int offset,int sample) {
   def int raw=load16(pcm,offset)
   def int signed=raw>32767 ? raw-65536 : raw
   def int sum=signed+sample
   store16(pcm,sum>32767 ? 32767 : (sum< -32768 ? -32768 : sum),offset)
}

fn mix(ptr pcm,int rate,int start,int block) int {
   "Add one finite, smoothly enveloped 440 Hz tone to an S16 stereo block."
   def int total=frames(rate)
   if !pcm || rate<=0 || start<0 || start>=total || block<=0 { return start }
   def int remaining=total-start
   def int count=block<remaining ? block : remaining
   def int fade_samples=int(float(rate)*0.015)
   def int fade=fade_samples>0 ? fade_samples : 1
   def f64 step=6.283185307179586*440.0/float(rate)
   mut int i=0
   while i<count {
      def int at=start+i
      def int end=total-at-1
      def int edge=at<end ? at : end
      def f64 v=edge>=fade ? 1.0 : float(edge)/float(fade)
      def int sample=int(819.0*v*v*(3.0-2.0*v)*sin(float(at)*step))
      _add(pcm,4*i,sample)
      _add(pcm,4*i+2,sample)
      i+=1
   }
   start+count
}
