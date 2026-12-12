;; A Y-up capsule. Feet are specified at the lower cap's centre.
module core.math.physics.character(move,stick)
use core
use core.math (sqrt)
use core.math.physics.trace as cast
use core.math.physics.bvh (write_f,read_f,low,high)

fn stick(ptr q,ptr p,f64 x,f64 y,f64 z,f64 r,f64 h,f64 down,f64 slope=0.65) bool {
   "Snap only onto walkable surfaces. Never extend a jump or fall across a ledge."
   if down<=0.0 || !cast.capsule(q,p,x,y+0.001,z,0.0,-down-0.001,0.0,r,h) ||
   cast.normal(q,1)<slope { return false }
   write_f(q,31,x) write_f(q,32,y+0.001001-(down+0.001)*cast.fraction(q)) write_f(q,33,z)
   true
}

fn move(ptr q,ptr p,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 r,f64 h,
   f64 step_height=0.19,f64 down=0.21) bool {
   "Sweep, compare a raised path, then reacquire support after a descending step."
   def supported=dy<=0.0 && stick(q,p,x,y,z,r,h,0.01)
   def distance=sqrt(dx*dx+dz*dz)
   ;; While crossing a riser, retain support on the front of the foot.
   ;; Only bridge a level tread within the footprint, never a drop.
   if dy<=0.0 && distance>1e-7 && distance<r {
      def lead=r/distance
      if stick(q,p,x+dx*lead,y+0.002,z+dz*lead,r,h,0.004,0.999) {
         def level=cast.position(q,1)
         if !cast.capsule(q,p,x,y,z,dx,level-y,dz,r,h) {
            write_f(q,31,x+dx) write_f(q,32,level) write_f(q,33,z+dz)
            return true
         }
      }
   }
   if !supported {
      cast.slide(q,p,x,y,z,dx,dy,dz,r,h)
      return dy<=0.0 && stick(q,p,cast.position(q,0),cast.position(q,1),cast.position(q,2),r,h,0.002)
   }
   cast.walk(q,p,x,y,z,dx,dz,r,h,step_height)
   def u,v,t=cast.position(q,0),cast.position(q,1),cast.position(q,2)
   ;; At small dt a cap can miss the tread by a fraction of its radius.
   ;; Confirm space and a landing with a longer probe, consuming only dx,dz.
   if distance>1e-7 && distance<r && (u-x)*dx+(t-z)*dz<distance*distance*0.9 {
      def reach=1.1*r/distance
      cast.walk(q,p,x,y,z,dx*reach,dz*reach,r,h,step_height)
      def raised=cast.position(q,1)
      if raised>y+0.01 && raised<=y+step_height+0.001 &&
      !cast.capsule(q,p,x,y,z,0.0,raised-y,0.0,r,h) &&
      !cast.capsule(q,p,x,raised,z,dx,0.0,dz,r,h) {
         write_f(q,31,x+dx) write_f(q,32,raised) write_f(q,33,z+dz)
         return true
      }
      write_f(q,31,u) write_f(q,32,v) write_f(q,33,t)
   }
   if stick(q,p,u,v,t,r,h,down) { return true }
   cast.slide(q,p,u,v,t,0.0,dy,0.0,r,h)
   false
}
