;; Water for stage-solver bodies: the lift and drag on every dynamic box or
;; sphere that dips under a flat water level, as impulses for one tick.
;; The caller applies them (solver.impulse, or replay.input with Impulse so
;; a recorded take replays them exactly). Bodies are measured upright by
;; their half extents, which is close enough for crates and balls.
module core.math.physics.buoyancy(impulses,submerged,WATER)
use core
use core.math (abs)
use core.math.physics.storage as st
use core.math.physics.bvh (read_f,low,high)

;; Fresh water, kg per cubic metre.
def f64 WATER=1000.0

fn submerged(ptr w,int a,f64 level) f64 {
   "The fraction of body row `a` below `level`, 0..1."
   def f64 y=read_f(w,a+1),hy=read_f(w,a+8)
   if hy<=0.0 { return 0.0 }
   low(1.0,high(0.0,(level-(y-hy))/(2.0*hy)))
}

fn impulses(ptr w,f64 level,f64 dt=0.016666666666666666,f64 density=1000.0,f64 drag=2.0,list rect=[]) list {
   "[handle, jx, jy, jz] for each dynamic body in the water (rect [x0,x1,z0,z1] limits where; empty means everywhere)."
   mut list out=[]
   for i in range(st.body_count(w)) {
      def int a=st.body(i+1)
      def f64 inv=read_f(w,a+6)
      if inv<=0.0 { continue }
      def f64 x=read_f(w,a),z=read_f(w,a+2)
      if rect.len==4 && (x<float(rect[0]) || x>float(rect[1]) || z<float(rect[2]) || z>float(rect[3])) { continue }
      def f64 f=submerged(w,a,level)
      if f<=0.0 { continue }
      def int kind=int(read_f(w,a+10))
      def f64 ex=read_f(w,a+7),ey=read_f(w,a+8),ez=read_f(w,a+9)
      def f64 volume=kind==st.SPHERE ? 4.18879020479*ex*ex*ex : 8.0*ex*ey*ez
      def f64 mass=1.0/inv
      ;; Archimedes, then a linear drag that grows with the wetted part.
      def f64 lift=density*volume*f*9.81*dt
      def f64 k=drag*f*mass*dt
      out=out.append([st.handle_for(w,a),-k*read_f(w,a+3),lift-k*read_f(w,a+4),-k*read_f(w,a+5)])
   }
   out
}
