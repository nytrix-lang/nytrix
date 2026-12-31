use core
use core.math (abs,sqrt)
use core.os.render.viewer.graphics.environment.liquid as liquid
use core.os.sound.game.acoustics as ear
use core.os.render.viewer.play.museum.listener as listener
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.sound.buses as bus
use core.os.sound.mixer as mixer
use core.os.sound.source as source

fn rms(ptr pcm,int start,int n) f64 {
   mut f64 power=0.0
   for i in range(start,start+n) {
      def f64 x=float(mixer.load16_s(pcm,i*4))
      power+=x*x
   }
   sqrt(power/float(n))
}

#main {
   def volumes=[liquid.volume("box",[-3.0,-12.0,-3.0,3.0,0.0,3.0])]
   def dry=liquid.query(volumes,0.0,1.0,0.0)
   def shallow=liquid.query(volumes,0.0,-0.1,0.0)
   def deep=liquid.query(volumes,0.0,-9.0,0.0)
   assert(!dry["inside"] && deep["inside"] && float(deep["depth"])==9.0,"Liquid membership")
   def tank=listener.sample([plan.LAB_POOL_X,-1.4,plan.LAB_POOL_Z],true,false,0.0)
   assert(tank["inside"] && abs(float(tank["depth"])-1.0)<1e-6,"live Lab pool")
   assert(!listener.sample([plan.LAB_POOL_X,-3.0,plan.LAB_POOL_Z],true,false,0.0)["inside"],"dry below tank")
   assert(!listener.sample([plan.LAB_POOL_X+plan.LAB_POOL_HX,-1.0,plan.LAB_POOL_Z],true,false,0.0)["inside"],"dry perimeter")
   assert(listener.sample([15,-5,18],false,true,-1.0)["depth"]==4.0 && !listener.sample([15,-5,18],false,true,-100000.0)["inside"],"Quarry occupancy")
   assert(listener.sample([0,-3,0],true,false,0.0,volumes)["depth"]==3.0,"local volume")
   mixer.set_fx_enabled(false)
   mixer.dynamics(true,0.85)
   def ptr tone=malloc(4096*4),out=malloc(4096*4)
   def clip=source.make_memory_source(tone,4096*4,2,48000,16)
   def world=[[clip,0.0,1.0,1.0,true,0.0,1,0,bus.WORLD]]
   def dive=[[clip,0.0,1.0,1.0,true,0.0,2,0,bus.DIVE]]
   for i in range(4096) {
      def int sample=i%4<2 ? 14000 : -14000
      store16(tone,sample,i*4) store16(tone,sample,i*4+2)
   }
   _=mixer.mix_sounds(out,16384,world,1.0,0,48000)
   def f64 air=rms(out,3072,1024)
   ear.liquid(shallow,0.016)
   assert(ear.immersion()>0.0 && ear.immersion()<0.20,"entry glide")
   ear.liquid(shallow,1.0)
   def f64 at_surface=ear.immersion()
   _=mixer.mix_sounds(out,16384,world,1.0,0,48000)
   def f64 near=rms(out,3072,1024)
   ear.liquid(deep,1.0)
   _=mixer.mix_sounds(out,16384,world,1.0,0,48000)
   def f64 far=rms(out,3072,1024)
   def reverb=ear.response()
   assert(ear.immersion()>at_surface+0.2 && float(reverb[0])>1.5 && float(reverb[3])>0.3,"depth reverb")
   assert(air>13000.0 && near<air*0.50 && far<near*0.2 && far>0.0,"low pass")
   _=mixer.mix_sounds(out,16384,dive,1.0,0,48000)
   assert(rms(out,3072,1024)==air,"local underwater source stays present")
   print("12kHz dry/shallow/deep",air,near,far,"room",reverb,"cutoff",mixer.status()["cutoff"])
   ear.liquid(dry,1.0)
   _=mixer.mix_sounds(out,16384,world,1.0,0,48000)
   assert(rms(out,3072,1024)>0.99*air && float(ear.response()[3])<0.001,"recovery")
   ;; Switch water membership on a constant input. Measure every adjacent
   ;; sample, including the first sample in each device period.
   for i in range(8192) { store16(tone,16000,i*2) }
   _=mixer.mix_sounds(out,16384,world,1.0,0,48000)
   mut int prev=mixer.load16_s(out,16380),jump=0
   for volume in [deep,dry] {
      ear.liquid(volume,1.0)
      _=mixer.mix_sounds(out,16384,world,1.0,0,48000)
      for j in range(4096) {
         def int x=mixer.load16_s(out,j*4),delta=int(abs(float(x-prev)))
         if delta>jump { jump=delta }
         prev=x
      }
   }
   print("surface max step",jump)
   assert(jump>0 && jump<16,"sample glide across surface")
   for i in range(8192) { store16(tone,14000,i*2) }
   ;; The detector sees foreground transients but ignores the ambient bus.
   mixer.dynamics(true,0.85)
   def score=[clip,0.0,1.0,1.0,true,0.0,3,0,bus.MUSIC]
   _=mixer.mix_sounds(out,16384,[world[0],score],1.0,0,48000)
   assert(float(mixer.status()["duck"])==0.0,"wind cannot trigger ducking")
   def fx=[clip,0.0,1.0,1.0,true,0.0,4]
   _=mixer.mix_sounds(out,16384,[fx,score],2.0,0,48000)
   def f64 duck=float(mixer.status()["duck"])
   for i in range(8192) { assert(abs(float(mixer.load16_s(out,i*2)))<=32440.0,"stress before normalization") }
   assert(duck>0.6 && float(mixer.status()["attenuation"])<1.0,"duck attack and limiting")
   for i in range(16) { _=mixer.mix_sounds(out,16384,[score],1.0,0,48000) }
   assert(float(mixer.status()["duck"])<0.005,"release")
   bus.normalize(0.10)
   for i in range(12) { _=mixer.mix_sounds(out,16384,[fx,score],9.0,0,48000) }
   mut int peak=0
   for i in range(8192) { def int x=int(abs(float(mixer.load16_s(out,i*2)))) if x>peak { peak=x } }
   assert(peak>0 && peak<=32440 && float(mixer.status()["trim"])<0.3,"linked ceiling and RMS trim")
   print("duck",duck,"stress peak",peak,"trim",mixer.status()["trim"])
   mixer.dynamics(true)
   _=mixer.mix_sounds(out,16384,[fx,score],12.0,0,48000,2)
   mut f64 max_sample=0.0
   for i in range(4096) {
      def f64 value=load32_f32(out,i*4)
      assert(value>= -0.9901 && value<=0.9901,"finite limited float")
      if value>max_sample { max_sample=value }
   }
   assert(max_sample>0.98,"float output not silent")
   print("12x float peak",max_sample)
   mixer.dynamics(true)
   assert(bus.level(bus.WORLD,0.5,1.0) && !bus.level(4,1.0),"bus range")
   memset(tone,0,16384)
   store16(tone,20000,0) store16(tone,20000,2)
   _=mixer.mix_sounds(out,1024,world,1.0,0,48000)
   assert(mixer.load16_s(out,0)==10000,"fader")
   _=mixer.mix_sounds(out,16384,[],1.0,0,48000)
   assert(mixer.load16_s(out,(int(48000.0*0.0113)-256)*4)==3600,"FIR across device periods")
   mixer.dynamics(false)
   ear.close()
   free(tone) free(out)
   print("IMMERSION-OK")
}
