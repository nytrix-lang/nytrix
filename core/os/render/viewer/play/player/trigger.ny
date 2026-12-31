;; A signed blend around the solved trigger contact. The shot and the
;; muzzle flash share a clock, even when several physics ticks precede a pose.
module core.os.render.viewer.play.player.trigger(pressure,joint)
use core
use core.math (exp)
use core.os.render.viewer.graphics.geometry.quaternion (bound,qslerp)

fn pressure(f64 previous,f64 dt,f64 ready,f64 flash,bool automatic,bool safe) f64 {
   if !safe && flash>0.0 {
      def f64 t=bound(flash/0.085,0.0,1.0)
      def f64 pull=t*t*(3.0-2.0*t)
      return automatic ? 0.8+0.2*pull : pull
   }
   if !safe && automatic && previous>0.0 { return 0.8 }
   def f64 target=safe ? -1.0 : bound(ready,0.0,1.0)-1.0
   target+(previous-target)*exp(-38.0*dt)
}

fn joint(list contact,list poses,int k,f64 press) list {
   ;; Grasp orders the thumb first, followed by the three index joints.
   if k<3 || k>5 || poses.len!=2 { return contact }
   if press<= -0.999 { return poses[0][k-3] }
   if press>=0.999 { return poses[1][k-3] }
   if press< -0.001 { return qslerp(contact,poses[0][k-3],-press) }
   if press>0.001 { return qslerp(contact,poses[1][k-3],press) }
   contact
}
