;; Offline PCM. NY_AUDIO_BACKEND=none deliberately bypasses motor.update.
use core
use core.math (abs,sqrt)
use core.math.physics.bvh (high,read_f)
use core.os.sound.game.motor as motor
use core.os.sound.mixer (load16_s)

fn measure(ptr e,ptr pcm,str phase,int blocks,f64 rpm,f64 load,f64 boost,f64 limiter=0.0,bool shift=false,f64 gain=1.0) f64 {
   def int n=blocks*motor.BLOCK
   motor.run(e,pcm,0,n,n,rpm,load,boost,gain,limiter,shift)
   ;; Check before integer conversion can hide a non-finite engine state.
   for i in range(64) { assert(float(abs(read_f(e,i)))<1e12,"finite engine state") }
   mut f64 left=0.0,right=0.0,peak=0.0
   for i in range(n) {
      def f64 l=float(load16_s(pcm,i*4)),r=float(load16_s(pcm,i*4+2))
      peak=high(peak,high(abs(l),abs(r)))
      left+=l*l right+=r*r
   }
   assert(peak<31000.0 && left>float(n) && right>float(n),"non-silent stereo with headroom")
   def f64 rms=sqrt((left+right)/(2.0*float(n)))/32768.0
   print(phase,"rms",rms,"peak",peak)
   rms
}

#main {
   def ptr e=motor.start(3),pcm=malloc(96*motor.BLOCK*4)
   def f64 idle=measure(e,pcm,"idle",96,950.0,0.0,0.0)
   def f64 full=measure(e,pcm,"load",96,5200.0,1.0,0.0)
   def f64 cut=measure(e,pcm,"shift",18,5200.0,1.0,0.0,0.0,true)
   def f64 back=measure(e,pcm,"engaged",96,5200.0,1.0,0.0)
   assert(full>idle && cut<0.7*back,"load and shift envelope")
   def f64 open=measure(e,pcm,"high",96,7800.0,1.0,0.0)
   def f64 limit=measure(e,pcm,"limiter",96,7800.0,1.0,0.0,1.0)
   assert(limit<0.9*open,"limiter modulates the high note")
   _=measure(e,pcm,"lift",96,4700.0,0.0,0.0)
   _=measure(e,pcm,"boost",96,5300.0,1.0,1.0)
   _=measure(e,pcm,"hot",96,7100.0,1.0,1.0,0.0,false,3.0)
   free(e) free(pcm)
   print("MOTOR-OK")
}
