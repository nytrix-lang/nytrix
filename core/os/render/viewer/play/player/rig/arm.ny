;; A two-link arm can swivel around the shoulder-to-wrist axis without
;; moving either endpoint. Inputs below are unit vectors in the same frame.
module core.os.render.viewer.play.player.rig.arm(swivel)
use core
use core.math (acos,atan2,sqrt,abs)
use core.os.render.viewer.graphics.geometry.vector as vec

fn swivel(list axis,list fore,list hand) f64 {
   "Turn the elbow toward a 45 degree wrist limit, in radians."
   def f64 limit=0.7071067811865476
   def f64 alignment=vec.vdot(fore,hand)
   if alignment>=limit { return 0.0 }
   ;; Rodrigues' rotation formula gives the new alignment as
   ;; base + x*cos(turn) + y*sin(turn). A straight arm has no leverage.
   def f64 base=vec.vdot(axis,fore)*vec.vdot(axis,hand)
   def f64 x=alignment-base,y=vec.vdot(axis,vec.vcross(fore,hand))
   def f64 radius=sqrt(x*x+y*y)
   if radius<0.0001 { return 0.0 }
   def f64 best=atan2(y,x)
   def f64 slack=base+radius<=limit ? 0.0 : acos((limit-base)/radius)
   def f64 turn=abs(best)-slack
   if turn<=0.0 { return 0.0 }
   ;; Limit the excursion to 60 degrees about the reach axis.
   def f64 capped=turn>1.0471975512 ? 1.0471975512 : turn
   best<0.0 ? -capped : capped
}
