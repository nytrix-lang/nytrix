;; Physics angles use one binary64 operation sequence across targets instead
;; of the host CRT's last-bit-dependent sine/cosine. This policy assumes
;; strict floating point (no reassociation or fast-math). Square roots continue
;; to use the correctly rounded IEEE operation; the general math API is
;; unchanged. The split reduction is exact in its first two products for
;; |x| <= 2^20 radians. Exceptional and larger inputs retain libm semantics.
module core.math.physics.trig(angle_sin,angle_cos)
use core
use core.math as math

;; On [-pi/4,pi/4], the omitted Taylor terms are below 4e-22 (sin)
;; and 2e-23 (cos). Keep all intermediates scalar f64 and avoid boxing.
@inline
fn _sin_correction(f64 x,f64 z) f64 {
   def f64 p= -1.0/6.0+z*(1.0/120.0+z*(-1.0/5040.0+z*(1.0/362880.0+z*(-1.0/39916800.0+z*(1.0/6227020800.0+z*(-1.0/1307674368000.0+z*(1.0/355687428096000.0-z/121645100408832000.0)))))))
   x*z*p
}

@inline
fn _sin(f64 x,f64 y) f64 {
   def f64 z=x*x
   def f64 tail=y==0.0 ? 0.0 : y*_cos(x,0.0)
   x+(_sin_correction(x,z)+tail)
}

@inline
fn _cos(f64 x,f64 y) f64 {
   def f64 z=x*x
   def f64 p=1.0/24.0+z*(-1.0/720.0+z*(1.0/40320.0+z*(-1.0/3628800.0+z*(1.0/479001600.0+z*(-1.0/87178291200.0+z*(1.0/20922789888000.0+z*(-1.0/6402373705728000.0+z/2432902008176640000.0)))))))
   ;; Recover the rounding error of x*x and of 1-z/2. This keeps the
   ;; final rounded cosine accurate even near the quadrant boundary.
   def f64 split=134217729.0*x
   def f64 hi=split-(split-x)
   def f64 lo=x-hi
   def f64 error=((hi*hi-z)+2.0*hi*lo)+lo*lo
   def f64 half=0.5*z
   def f64 base=1.0-half
   def f64 tail=y==0.0 ? 0.0 : (x+_sin_correction(x,z))*y
   base+((1.0-base)-half+(z*z*p-0.5*error-tail))
}

fn _angle(f64 x,bool cosine) f64 {
   if x>= -0.7853981633974483 && x<=0.7853981633974483 {
      if cosine { return _cos(x,0.0) }
      if x==0.0 { return x }
      return _sin(x,0.0)
   }
   ;; Also catches NaN, infinities and unbounded user-supplied angles;
   ;; a full Payne-Hanek reduction is outside the physics fast path.
   if !(x>= -1048576.0 && x<=1048576.0) {
      return cosine ? math.cos(x) : math.sin(x)
   }
   def int q=int(x*0.63661977236758134308+(x<0.0 ? -0.5 : 0.5))
   def f64 n=float(q)
   ;; pi/2 in 33-bit pieces, plus the residual. Preserve the reduction
   ;; tail instead of losing it when the angle is close to a quadrant.
   def f64 a=x-n*1.57079632673412561417
   def f64 b=n*6.07710050630396597660e-11
   def f64 r=a-b
   def f64 y=((a-r)-b)-n*2.02226624879595063154e-21
   def int k=(q+(cosine ? 1 : 0))&3
   if k==0 { return _sin(r,y) }
   if k==1 { return _cos(r,y) }
   if k==2 { return -_sin(r,y) }
   -_cos(r,y)
}

;; Distinct names avoid the compiler's leaf-name sin/cos intrinsic lowering.
fn angle_sin(f64 x) f64 { _angle(x,false) }

fn angle_cos(f64 x) f64 { _angle(x,true) }
