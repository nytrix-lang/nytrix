use core
use core.os.sound.game as game
use core.os.sound.game.ambience as ambience
use core.os.sound.game.synth as synth
use core.os.sound.game.foley as foley
use core.os.sound.mixer as mix
use core.os.sound.source as source
use core.math (abs,sqrt)

fn measure(str kind,list clip) f64 {
   def int n=int(source.length(clip))
   def ptr p=clip[1]["ptr"]
   mut f64 power=0.0,peak=0.0
   for i in range(2*n) {
      def f64 x=float(mix.load16_s(p,i*2))/32768.0
      power+=x*x
      if abs(x)>peak { peak=abs(x) }
   }
   def f64 rms=sqrt(power/float(2*n))
   assert(rms>0.001 && rms<peak && peak<0.99,"finite with headroom")
   print(kind,n,"rms",rms,"peak",peak)
   rms
}

#main {
   def coast=[45.0,1.0,0.0]
   for tag in ["bare","lab","quarry","urban","snow","desert"] {
      def env=ambience.profile(tag,true,false,coast,1.0,0.1,11.0)
      assert(!env["birds"] && !env["gulls"] && !env["shore"],"stale shore suppressed")
   }
   def day=ambience.profile("coast",true,false,coast,1.0,0.1,11.0)
   def night=ambience.profile("coast",true,false,coast,0.0,0.1,23.0)
   def storm=ambience.profile("forest",true,false,[],3.0,0.9,11.0)
   def deep=ambience.profile("coast",true,true,coast,1.0,0.1,11.0)
   assert(day["gulls"] && !night["birds"] && float(night["wind"])==0.0,"daylight and wind")
   assert(!storm["birds"] && float(storm["wind"])>float(day["wind"]),"storm gates calls")
   assert(!deep["shore"] && !deep["birds"] && deep["bed"]=="kelp","dive")
   assert(!ambience.profile("",true,false,[],0.0,0.2,12.0)["birds"],"unspecified biome")
   for kind in ["forest","desert","urban","snow","kelp","radio"] {
      def loop=synth.habitat(kind,2417)
      _=measure(kind,loop)
      synth.release(loop)
   }
   def bank=foley.render()
   _=measure("shot",bank["shots"][0][0])
   _=measure("bolt",bank["bolt"][0])
   _=measure("rubble",bank["rubble"][0])
   assert(memcmp(bank["bolt"][0][1]["ptr"],bank["bolt"][1][1]["ptr"],48000)!=0,"different reload takes")
   foley.release(bank)
   game.close()
   print("HABITATS-OK")
}
