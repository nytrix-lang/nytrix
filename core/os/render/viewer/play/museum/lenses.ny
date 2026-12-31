;; Momentary viewing plates at the first four rendering benches.
module core.os.render.viewer.play.museum.lenses(update,leave,caption)
use core
use core.math (abs)
use core.os.render.viewer.graphics.effects.style as style
use core.os.render.viewer.engine.world.exhibits.plan as plan

mut int _near= -1,_on= -1,_saved=0,_applied= -1
mut f64 _dwell=0.0
def list _notes=["Blue shadows    /    Red highlights","Colour shows surface direction",
   "Outlines detected from depth","Picture    /    Distance    /    Facing    /    Exposure"]

fn leave() {
   ;; Respect manual changes made in Screen effects while standing here.
   if _applied>=0 && style.view()==_applied && _saved!=_applied {
      _=style.set_view(style.VIEWS[_saved][0])
   }
   _near= -1 _on= -1 _dwell=0.0 _applied= -1
}

fn update(f64 x,f64 y,f64 z,f64 dt) {
   mut int seat= -1,bench= -1
   if z> -5.3 && z< -0.65 && y<2.1 {
      def list pads=plan.inspection_pads()
      mut int i=0
      while i<pads.len {
         def f64 dx=abs(x-float(pads[i][0]))
         if dx<2.3 {
            bench=i
            if dx<0.92 && abs(z-float(pads[i][1]))<0.57 && y<0.48 { seat=i }
            break
         }
         i+=1
      }
   }
   if seat!=_on { leave() _on=seat }
   _near=bench
   if seat<0 || _applied>=0 || dt<=0.0 { return }
   ;; A walking pass should not trigger a view sweep.
   _dwell+=dt>0.10 ? 0.10 : dt
   if _dwell>=0.50 {
      _saved=style.view()
      def str key=plan.inspection_pads()[seat][3]
      if style.VIEWS[_saved][0]!=key { _=style.set_view(key) }
      _applied=style.view()
   }
}

fn caption() str {
   if _near<0 { return "" }
   if _applied<0 { return "Stand on the lit pad to inspect" }
   style.view()==_applied ? _notes[_near] : ""
}
