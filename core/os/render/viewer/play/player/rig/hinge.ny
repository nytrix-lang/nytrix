;; Keywords: elbow knee hinge axle twist pose
;; Elbows and knees are drawn as axles, so they may only fold about them.
;; Clips, contacts and IK all place the joints; this last pass turns each
;; limb segment about its own length until the axle lies across the bend.
;; Joint positions and the hand's or foot's world rotation do not change.
module core.os.render.viewer.play.player.rig.hinge(settle)
use core
use core.math (sin,cos,sqrt,acos)
use core.os.render.viewer.graphics.geometry.vector as v
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qrotate,qnorm,bound)
use core.os.render.viewer.play.player.locomotion as body

fn _onto(list q,list along,list axle,list hinge,f64 weight) list {
   def now=qrotate(q,hinge)
   ;; Signed turn about the segment from the drawn axle to the bend's.
   def f64 c=v.vdot(now,axle),s=v.vdot(v.vcross(along,now),axle)
   def f64 n=sqrt(c*c+s*s)
   if n<0.0001 { return q }
   mut f64 a=acos(bound(c/n,-1.0,1.0))*weight*0.5
   if s<0.0 { a=-a }
   def f64 k=sin(a)
   qnorm(qmul([float(along[0])*k,float(along[1])*k,float(along[2])*k,cos(a)],q))
}

fn settle(dict pose,list nodes,list ids,int arm) {
   "Line up both elbows and knees with their axles in a finished pose."
   for limb in [[5,0.0,1.0],[9,0.0,-1.0],[14,1.0,0.0],[18,1.0,0.0]] {
      def int j=limb[0]
      def path=j<14 ? [1,2,3,j-1,j,j+1,j+2] : [1,j,j+1,j+2]
      def chain=body.bone_chain(pose,nodes,ids,arm,path)
      def at=chain[0],turn=chain[1]
      def int k=path.len-3
      def upper=v.vunit(v.vsub(at[k+1],at[k])),lower=v.vunit(v.vsub(at[k+2],at[k+1]))
      def fold=v.vcross(upper,lower)
      def f64 bend=sqrt(v.vdot(fold,fold))
      ;; A straight limb has no bend plane: let go smoothly before that.
      def f64 u=bound((bend-0.05)/0.20,0.0,1.0)
      if u<=0.0 { continue }
      def f64 w=u*u*(3.0-2.0*u)
      def axle=v.vscale(fold,1.0/bend),hinge=[limb[1],0.0,limb[2]]
      def a=body.bone_turn(pose,int(ids[j]),_onto(turn[k],upper,axle,hinge,w),turn[k-1],1.0)
      def b=body.bone_turn(pose,int(ids[j+1]),_onto(turn[k+1],lower,axle,hinge,w),a,1.0)
      _=body.bone_turn(pose,int(ids[j+2]),turn[k+2],b,1.0)
   }
}
