use core
use core.os (getcwd,ticks,file_remove,file_read)
use core.os.sound.game.score as score
use core.os.sound.game.synth as synth
use core.os.sound.wav as wav
use core.os.sound.source as source
use core.os.sound.mixer as mixer
use core.math (abs,sqrt)

#main {
   assert(score.scene({},0.0,0.0)=="explore" && score.scene({"driving":true},0.0,0.0)=="tension","movement")
   assert(score.scene({"won":true},0.0,0.0)=="victory" && score.scene({},0.0,0.63)=="conflict","events")
   assert(score.scene({"calm":true},0.0,0.0)=="calm" && score.scene({},3.0,0.65)=="underwater","depth wins")
   def s=score.create()
   _=score.advance(s,"explore",0)
   def day=score.advance(s,"explore",30000)
   def pending=score.advance(s,"conflict",45000)
   assert(pending==day && s["state"]=="explore","hold until beat")
   def first=score.advance(s,"explore",60000)
   assert(first==day && s["state"]=="conflict","short accent latched")
   def mid=score.advance(s,"conflict",75000)
   def end=score.advance(s,"conflict",90000)
   assert(float(mid[2])>0.47 && float(mid[2])<0.49 && float(end[2])>0.95,"beat crossfade")
   _=score.advance(s,"underwater",120000)
   def deep=score.advance(s,"underwater",150000)
   assert(float(deep[4])>0.8 && float(deep[2])==0.0,"dive")
   assert(score.control(s,4,0.5,false,true),"solo")
   def solo=score.advance(s,"underwater",157000)
   assert(float(solo[0])==0.0 && float(solo[4])==0.43,"solo gain")
   assert(score.control(s,4,1.0,true) && float(score.advance(s,"underwater",160000)[4])==0.0,"mute")
   print("drums",day[2],mid[2],end[2],"dive",deep[4])
   def bank=score.render(723)
   def same=synth.layer(3,723),other=synth.layer(3,724)
   assert(memcmp(same[1]["ptr"],bank[3][1]["ptr"],1920000)==0 && memcmp(same[1]["ptr"],other[1]["ptr"],1920000)!=0,"seed")
   synth.release(same) synth.release(other)
   def sections=["explore","explore","tension","tension","conflict","conflict","conflict","conflict",
      "underwater","underwater","underwater","underwater","victory","victory","calm","calm"]
   def mix=score.preview(bank,sections),again=score.preview(bank,sections)
   assert(source.length(mix)==480000 && memcmp(mix[1]["ptr"],again[1]["ptr"],1920000)==0,"repeatable bounce")
   mut int maximum=0
   for i in range(960000) {
      def int sample=int(abs(float(mixer.load16_s(mix[1]["ptr"],i*2))))
      if sample>maximum { maximum=sample }
   }
   assert(maximum>4000 && maximum<30000,"score mix headroom")
   print("mix peak",maximum)
   synth.release(mix) synth.release(again)
   def prefix=getcwd()+"/build/score-"+to_str(ticks())
   assert(score.export_stems(bank,prefix) && !score.export_stems(bank,prefix),"no overwrite")
   for i in range(5) {
      def file=prefix+"-"+score.names[i]+".wav"
      def clip=wav.decode_bytes(unwrap(file_read(file)))
      _=file_remove(file)
      assert(source.length(clip)==480000 && source.source_rate(clip)==48000,"format")
      def ptr pcm=clip[1]["ptr"]
      assert(memcmp(pcm,bank[i][1]["ptr"],1920000)==0,"PCM round trip")
      mut f64 power=0.0,peak=0.0
      for j in range(960000) {
         def f64 x=float(mixer.load16_s(pcm,j*2))/32768.0
         power+=x*x
         if abs(x)>peak { peak=abs(x) }
      }
      print(score.names[i],"peak",peak,"rms",sqrt(power/960000.0))
      assert(power>10.0 && power<960000.0 && peak<0.27,"finite level")
      free(pcm)
   }
   score.release(bank)
   print("ADAPTIVE-OK")
}
