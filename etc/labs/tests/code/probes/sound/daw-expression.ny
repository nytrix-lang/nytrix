use core
use core.math (abs)
use core.os.sound.daw.curves as curves
use core.os.sound.daw.take as take
use core.os.sound.daw.rack as rack
use core.os.sound.daw.timeline as tl
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.poly as poly
use core.os.render.viewer.apps.daw.effects as effects
use core.os.render.window.consts as key

#main {
   for swell in [true,false] {
      def points=curves.preset(swell)
      def a=curves.preview(points,false),b=curves.preview(curves.reverse_time(points),false)
      assert(a.len==97 && b.len==97,"automation compiled")
      for i in range(97) { assert(abs(float(a[i])-float(b[96-i]))<0.000001,"reverse cubic handles") }
   }
   def warp=curves.reverse_time([[0.0,0.0],[0.25,0.75],[1.0,1.0]],true)
   assert(curves.valid(warp,true) && float(warp[1][0])==0.75 && float(warp[1][1])==0.25,"monotone warp")
   for i in range(effects.recipes.len-2,effects.recipes.len) {
      def list chain=effects.recipe(i)
      assert(chain.len==3 && rack.valid(chain,false),"FX preset")
   }
   def rec=take.create(1,1)
   def ptr block=malloc(8)
   store16(block,-32768,0) store16(block,32767,2)
   store16(block,12,4) store16(block,13,6)
   assert(take.append_pcm(rec,block,2) && take.append_pcm(rec,block+4,2),"two blocks")
   assert(int(rec["peak"])==13 && int(rec["max_peak"])==32768 && int(rec["clips"])==2,"peak hold")
   assert(float(rec["power"])>2.14e9 && float(rec["power"])<2.15e9,"sum of squares")
   take.release(rec) free(block)
   def s=session.create()
   s["studio"]=true s["arm"]=2
   assert(session.capture(s,0,60,84) && session.capture(s,0,67,92) && session.capture(s,4,62,81),"armed chord")
   def t=s["doc"]["tracks"][2]
   assert(tl.note_events(t,0).len==3,"arrangement retains overlapping notes")
   session.flush(s)
   def str before=tl.encode(s["doc"])
   def ctx=[2,0,16]
   assert(poly.event(s,key.EVENT_KEY_PRESSED,{"key":key.KEY_A,"mods":key.MOD_CONTROL},ctx,[]),"select")
   assert(poly.event(s,key.EVENT_KEY_PRESSED,{"key":key.KEY_R,"mods":key.MOD_CONTROL},ctx,[]),"crescendo")
   def notes=tl.note_events(t,0)
   assert(int(notes[0][3])==60 && int(notes[1][3])==68 && int(notes[2][3])==105,"velocity by onset")
   assert(session.history(s,false) && s["last"]==before,"undo snapshot")
   assert(int(tl.note_events(s["doc"]["tracks"][2],0)[0][3])==84,"undo velocity")
   assert(session.history(s,true) && int(tl.note_events(s["doc"]["tracks"][2],0)[0][3])==60,"redo velocity")
   session.close(s)
   print("DAW-EXPRESSION-OK")
}
