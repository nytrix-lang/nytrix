;; Conservative signed-distance-grid proxy for immutable render BVHs.
;; A distance lower bound certifies empty ray segments. Uncertain queries
;; always reach the original exact triangle traversal (including hit IDs).
module core.os.render.viewer.graphics.geometry.sdf(create,release,clear,tested,rejected,steps,marched)
use core
use core.math (sqrt)
use core.math.physics.bvh as bvh
use core.math.physics.sdf as sdf

fn create(ptr tree,int resolution=24) ptr {
   "Build a bounded immutable proxy; null means use exact BVH queries."
   if !tree || resolution<8 || resolution>32 || bvh.nodes(tree)<=0 || bvh.face_count(tree)>8192 { return 0 }
   mut f64 magnitude=1.0
   for axis in range(3) {
      def f64 lo=bvh.read_f(tree,bvh.BVH_ROOT+axis)
      def f64 hi=bvh.read_f(tree,bvh.BVH_ROOT+axis+3)
      if !(abs(lo)<=1e7 && abs(hi)<=1e7 && lo<=hi) { return 0 }
      magnitude=bvh.high(magnitude,bvh.high(abs(lo),abs(hi)))
   }
   ;; A fresh cache transfers the one newly baked raw grid to this owner.
   def cache=sdf.cache()
   def ptr grid=sdf.bake(cache,tree,resolution)
   if !grid { return 0 }
   def ptr proxy=zalloc(64)
   if !proxy { sdf.release(cache) return 0 }
   store64(proxy,grid,0)
   store64(proxy,tree,8)
   def f64 sx=sdf.spacing(grid,0), sy=sdf.spacing(grid,1), sz=sdf.spacing(grid,2)
   ;; For trilinear interpolation, the weighted corner distance from the
   ;; sample is at most half the cell diagonal (Cauchy-Schwarz). Unsigned
   ;; distance to any triangle set is 1-Lipschitz. abs() each stored corner
   ;; before interpolation, so even open-mesh sign ambiguity is harmless.
   def f64 epsilon=magnitude*0.000002
   store64_f64(proxy,0.5*sqrt(sx*sx+sy*sy+sz*sz)+epsilon,32)
   store64_f64(proxy,epsilon,40)
   proxy
}

fn release(ptr proxy) {
   if proxy { free(load64(proxy,0)) free(proxy) }
}

fn tested(ptr proxy) int { proxy ? load64(proxy,16) : 0 }

fn rejected(ptr proxy) int { proxy ? load64(proxy,24) : 0 }

fn steps(ptr proxy) int { proxy ? load64(proxy,48) : 0 }

fn marched(ptr proxy) int { proxy ? load64(proxy,56) : 0 }

fn _row(ptr grid,int k,f64 t) f64 {
   abs(float(load32_f32(grid,72+4*k)))*(1.0-t)+abs(float(load32_f32(grid,76+4*k)))*t
}

fn _lower(ptr grid,f64 x,f64 y,f64 z,f64 error) f64 {
   def int n=int(bvh.read_f(grid,0))
   def f64 sx=sdf.spacing(grid,0), sy=sdf.spacing(grid,1), sz=sdf.spacing(grid,2)
   def f64 a=(x-bvh.read_f(grid,1))/sx
   def f64 b=(y-bvh.read_f(grid,2))/sy
   def f64 c=(z-bvh.read_f(grid,3))/sz
   if !(abs(a)<1e20 && abs(b)<1e20 && abs(c)<1e20) { return 0.0 }
   def f64 max_i=float(n-1)
   def f64 u=bvh.low(max_i,bvh.high(0.0,a))
   def f64 v=bvh.low(max_i,bvh.high(0.0,b))
   def f64 w=bvh.low(max_i,bvh.high(0.0,c))
   def int i=int(bvh.low(u,max_i-1.0)), j=int(bvh.low(v,max_i-1.0)), k=int(bvh.low(w,max_i-1.0))
   def f64 tx=u-float(i), ty=v-float(j), tz=w-float(k)
   def int base=i+n*(j+n*k)
   def f64 first=_row(grid,base,tx)*(1.0-ty)+_row(grid,base+n,tx)*ty
   def f64 last=_row(grid,base+n*n,tx)*(1.0-ty)+_row(grid,base+n*n+n,tx)*ty
   def f64 dx=(a-u)*sx, dy=(b-v)*sy, dz=(c-w)*sz
   first*(1.0-tz)+last*tz-error-sqrt(dx*dx+dy*dy+dz*dz)
}

fn _empty(ptr proxy) bool {
   store64(proxy,rejected(proxy)+1,24)
   true
}

fn clear(ptr proxy,ptr tree,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 limit) bool {
   "Certify no triangle hit along a finite ray. False means exact traversal needed."
   if !proxy || !tree || load64(proxy,8)!=tree || !(limit>0.0 && limit<1e15) { return false }
   if !(abs(x)<1e12 && abs(y)<1e12 && abs(z)<1e12) { return false }
   def f64 speed=sqrt(dx*dx+dy*dy+dz*dz)
   if !(speed>1e-12 && speed<1e12) { return false }
   store64(proxy,tested(proxy)+1,16)
   ;; Cancellation in origin + t*direction grows with the origin magnitude.
   ;; Expand both the bounds and distance margin for those rays.
   def f64 ray_error=0.000000000001*(abs(x)+abs(y)+abs(z))
   def f64 epsilon=load64_f64(proxy,40)+ray_error
   ;; Only the tree's expanded bounds may contain hits. Clip without the
   ;; approximated reciprocal used by the exact BVH slab test.
   mut f64 enter=0.0, leave=limit
   for axis in range(3) {
      def f64 o=axis==0 ? x : (axis==1 ? y : z)
      def f64 d=axis==0 ? dx : (axis==1 ? dy : dz)
      def f64 lo=bvh.read_f(tree,bvh.BVH_ROOT+axis)-epsilon
      def f64 hi=bvh.read_f(tree,bvh.BVH_ROOT+axis+3)+epsilon
      if d==0.0 {
         if o<lo || o>hi { return _empty(proxy) }
      } else {
         def f64 t0=(lo-o)/d, t1=(hi-o)/d
         enter=bvh.high(enter,bvh.low(t0,t1))
         leave=bvh.low(leave,bvh.high(t0,t1))
         if enter>leave { return _empty(proxy) }
      }
   }
   def ptr grid=load64(proxy,0)
   def f64 error=load64_f64(proxy,32)+ray_error
   mut f64 t=enter
   for i in range(48) {
      store64(proxy,steps(proxy)+1,48)
      def f64 clearance=_lower(grid,x+t*dx,y+t*dy,z+t*dz,error)
      if !(clearance>epsilon) { return false }
      if (leave-t)*speed<clearance*0.9 {
         store64(proxy,marched(proxy)+1,56)
         return _empty(proxy)
      }
      def f64 next=t+clearance*0.9/speed
      if !(next>t) { return false }
      t=next
   }
   false
}
