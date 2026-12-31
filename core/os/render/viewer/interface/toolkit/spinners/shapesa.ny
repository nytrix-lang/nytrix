;; Native port of ImSpinner imspinner_shapes.h at 8a4e32433f4bfde358db761aec345823c342121c.
;; MIT; see spinner notice. Geometry follows the original CSS-port shapes;
;; native theme ink replaces the fixed palette. Thickness is unused upstream.
module core.os.render.viewer.interface.toolkit.spinners.shapesa(render)
use core
use core.math (cos,sin,min,clamp)

def f64 PI=3.141592653589793
use core.os.render.viewer.interface.toolkit.spinners.paint as sp

fn _radius(dict c) f64 { float(c["radius"]) }

fn _phase(dict c,dict o) f64 { float(c["time"])*sp.num(o,"speed",1.0) }

fn _cycle(dict c,dict o,f64 period) f64 {
   def f64 t=sp.mod(_phase(c,o),period)/period
   if int(sp.num(o,"mode",0.0))==2 { return 1.0-t }
   t
}

fn _ease(f64 u) f64 {
   def f64 k=1.0-u
   1.0-k*k*k
}

fn _pwl(list knots,list values,f64 t) f64 {
   if t<=float(knots[0]) { return float(values[0]) }
   for i in range(knots.len-1) {
      def f64 a=float(knots[i])
      def f64 b=float(knots[i+1])
      if t<=b { return sp.lerp(float(values[i]),float(values[i+1]),(t-a)/(b-a)) }
   }
   float(values[values.len-1])
}

fn _deg(f64 a) f64 { a*PI/180.0 }

fn _corners(f64 x0,f64 y0,f64 x1,f64 y1) list {
   [[x0,y0],[x1,y0],[x1,y1],[x0,y1]]
}

;; Affine operations preserve the order of the reference CSS transforms.
@noinline
fn _map(list pts,f64 xx,f64 xy,f64 yx,f64 yy,f64 dx=0.0,f64 dy=0.0) list {
   mut list mapped=[]
   for p in pts {
      def f64 x=float(p[0])
      def f64 y=float(p[1])
      mapped=mapped.append([xx*x+xy*y+dx,yx*x+yy*y+dy])
   }
   mapped
}

fn _rotate(list pts,f64 a,f64 px=0.0,f64 py=0.0) list {
   def f64 ca=cos(a)
   def f64 sa=sin(a)
   _map(pts,ca,-sa,sa,ca,px-px*ca+py*sa,py-px*sa-py*ca)
}

fn _shift(list pts,f64 dx,f64 dy) list { _map(pts,1.0,0.0,0.0,1.0,dx,dy) }

fn _scale(list pts,f64 sx,f64 sy,f64 px=0.0,f64 py=0.0) list {
   _map(pts,sx,0.0,0.0,sy,px*(1.0-sx),py*(1.0-sy))
}

@noinline
@effects(all)
fn _draw(dict c,list pts,f64 k,int col) {
   sp.poly(c,_scale(pts,k,k),col)
}

@noinline
@effects(all)
fn _rect(dict c,f64 x0,f64 y0,f64 x1,f64 y1,f64 k,int col) {
   sp.rect(c,x0*k,y0*k,x1*k,y1*k,col)
}

;; SpinnerFlipTriangle: slide one vertex at a time around the square's corners.
@noinline
@effects(all)
fn _flip_triangle(dict c,dict o) {
   def f64 r=_radius(c)
   def f64 p=_cycle(c,o,2.0)
   def int seg=min(3,int(p*4.0))
   def f64 u=_ease(p*4.0-float(seg))
   def list corners=_corners(-r,-r,r,r)
   def list tri=[[0,1,2],[0,1,3],[0,2,3],[1,2,3],[1,2,0]]
   mut list pts=[]
   for j in range(3) {
      def list a=corners[tri[seg][j]]
      def list b=corners[tri[seg+1][j]]
      pts=pts.append([sp.lerp(float(a[0]),float(b[0]),u),sp.lerp(float(a[1]),float(b[1]),u)])
   }
   sp.poly(c,pts,int(c["color"]))
}

;; SpinnerPinwheel: pulse box size while four outward wedges turn.
@noinline
@effects(all)
fn _pinwheel(dict c,dict o) {
   def f64 k=_radius(c)/30.0
   def f64 t=_cycle(c,o,1.5)
   mut f64 size=0.0
   mut f64 rot=0.0
   if t<0.5 {
      def f64 u=_ease(t*2.0)
      size=40.0+20.0*u
      rot=PI*u
   } else {
      def f64 u=_ease((t-0.5)*2.0)
      size=60.0-20.0*u
      rot=PI*(1.0+u)
   }
   def f64 h=size*0.5
   for i in range(4) {
      _draw(c,_rotate([[0.0,-h+20.0],[20.0,-h],[-20.0,-h]],rot+float(i)*PI*0.5),k,int(c["color"]))
   }
}

;; SpinnerCornerSquares: spread, move one clockwise corner, contract.
@noinline
@effects(all)
fn _corner_squares(dict c,dict o) {
   def f64 k=_radius(c)/30.0
   def f64 t=_cycle(c,o,1.5)
   mut f64 size=0.0
   mut f64 rf=0.0
   if t<1.0/3.0 {
      size=40.0+20.0*_ease(t*3.0)
   } elif t<2.0/3.0 {
      size=60.0
      rf=_ease((t-1.0/3.0)*3.0)
   } else {
      size=60.0-20.0*_ease((t-2.0/3.0)*3.0)
      rf=1.0
   }
   def list corners=[[0.0,0.0],[1.0,0.0],[1.0,1.0],[0.0,1.0]]
   for i in range(4) {
      def list a=corners[i]
      def list b=corners[(i+1)%4]
      def f64 x=sp.lerp(float(a[0]),float(b[0]),rf)*(size-21.0)-size*0.5
      def f64 y=sp.lerp(float(a[1]),float(b[1]),rf)*(size-21.0)-size*0.5
      _rect(c,x,y,x+21.0,y+21.0,k,int(c["color"]))
   }
}

;; SpinnerSplitSquare: point-reflected, time-reversed concave half (two triangles).
@noinline
@effects(all)
fn _split_square(dict c,dict o) {
   def f64 r=_radius(c)
   def f64 t=_cycle(c,o,1.5)
   for i in range(2) {
      mut f64 p=t
      mut f64 sign=1.0
      if i==1 {
         p=1.0-t
         sign=-1.0
      }
      def f64 cm=clamp((p-1.0/3.0)*3.0,0.0,1.0)
      def f64 ty=_pwl([0.0,0.1,1.0/3.0,2.0/3.0,0.9,1.0],[0.0,0.0,0.5,0.5,0.0,0.0],p)
      def list pts=[[0.5*cm-0.5,ty-0.5],[0.0,0.5+ty],[0.5-0.5*cm,ty-0.5],[0.5,0.5+ty],[-0.5,0.5+ty]]
      _draw(c,[pts[0],pts[1],pts[4]],r*sign,int(c["color"]))
      _draw(c,[pts[2],pts[3],pts[1]],r*sign,int(c["color"]))
   }
}

;; SpinnerCornerBurst: static diamond and four rotating/resizing corner triangles.
@noinline
@effects(all)
fn _corner_burst(dict c,dict o) {
   def f64 k=_radius(c)/(30.0*1.41421356)
   def f64 leg=14.5*1.41421356
   def f64 t=_cycle(c,o,1.5)
   mut f64 size=0.0
   mut f64 rot=0.0
   if t<1.0/3.0 {
      size=40.0+20.0*_ease(t*3.0)
   } elif t<2.0/3.0 {
      size=60.0
      rot=_ease((t-1.0/3.0)*3.0)*PI*0.5
   } else {
      size=60.0-20.0*_ease((t-2.0/3.0)*3.0)
      rot=PI*0.5
   }
   _draw(c,[[0.0,-20.0],[20.0,0.0],[0.0,20.0],[-20.0,0.0]],k,int(c["color"]))
   def f64 h=size*0.5
   for i in range(4) {
      _draw(c,_rotate([[-h,-h],[-h+leg,-h],[-h,-h+leg]],rot+float(i)*PI*0.5),k,int(c["color"]))
   }
}

;; SpinnerSkewSquare: translation followed by container shear.
@noinline
@effects(all)
fn _skew_square(dict c,dict o) {
   def f64 k=_radius(c)/56.0
   def f64 t=_cycle(c,o,1.5)
   def list vk=[0.0,0.33,0.66,1.0]
   def f64 vx=_pwl(vk,[-0.5,-19.0,-19.0,-19.5],t)
   def f64 vy=_pwl(vk,[0.0,-19.0,0.0,0.0],t)
   def f64 ang=_deg(_pwl([0.0,0.66,0.8,1.0],[0.0,0.0,-45.0,-45.0],t))
   def f64 skew=sin(ang)/cos(ang)
   def list pts=_map([[-20.0,-20.0],[20.0,-20.0],[20.0,20.0]],1.0,skew,0.0,1.0,vx+skew*vy,vy)
   _draw(c,pts,k,int(c["color"]))
   _draw(c,pts,-k,int(c["color"]))
}

;; SpinnerTumbleSquare: two hinged squares and a vertically flipping bar.
@noinline
@effects(all)
fn _tumble_square(dict c,dict o) {
   def f64 k=_radius(c)/50.0
   def f64 t=_cycle(c,o,1.5)
   def f64 ty=20.0*_pwl([0.0,0.1,0.4999,0.5,0.9,1.0],[0.0,0.0,-0.5,-0.5,-1.0,-1.0],t)
   mut f64 sy=1.0
   if t>=0.5 { sy=-1.0 }
   def f64 rp=_pwl([0.0,0.1,0.5,0.9,1.0],[0.0,0.0,1.0,0.0,0.0],t)
   def list parts=[_corners(0.0,0.0,40.0,20.0),
      _rotate(_corners(0.0,-20.0,20.0,0.0),-PI*rp),
      _rotate(_corners(20.0,-20.0,40.0,0.0),PI*rp,40.0,0.0)]
   for pts in parts {
      _draw(c,_map(pts,1.0,0.0,0.0,sy,-20.0,10.0*(1.0-sy)+ty),k,int(c["color"]))
   }
}

;; SpinnerTriDiamond: hinge rotations, translation, and container flip/turn.
@noinline
@effects(all)
fn _tri_diamond(dict c,dict o) {
   def f64 k=_radius(c)/55.0
   def f64 t=_cycle(c,o,1.5)
   def f64 rp=_pwl([0.0,0.1,0.35,0.70,1.0],[1.0,1.0,0.0,1.0,1.0],t)
   mut f64 sy=1.0
   if t>=0.35 { sy=-1.0 }
   def f64 cr=_deg(_pwl([0.0,0.70,0.90,1.0],[0.0,0.0,180.0,180.0],t))
   def f64 ang=PI*0.75*rp
   def f64 ty=-50.0*rp
   def list parts=[_rotate([[25.0,0.0],[50.0,25.0],[25.0,50.0]],ang,25.0,50.0),
      _rotate([[0.0,25.0],[25.0,0.0],[25.0,50.0]],-ang,25.0,50.0)]
   for pts in parts {
      _draw(c,_scale(_rotate(_shift(pts,-25.0,ty-25.0),cr),1.0,sy),k,int(c["color"]))
   }
}

;; SpinnerTwinBlades: stepped half-turns, second blade delayed and quarter-turned.
@noinline
@effects(all)
fn _twin_blades(dict c,dict o) {
   def f64 k=_radius(c)/(20.0*1.41421356)
   def f64 t=_cycle(c,o,2.0)
   def list knots=[0.0,0.125,0.375,0.625,0.875,1.0]
   def list angles=[0.0,0.0,-180.0,-180.0,-360.0,-360.0]
   def f64 a0=_deg(_pwl(knots,angles,t))
   def f64 a1=_deg(90.0+_pwl(knots,angles,sp.mod(t+0.75,1.0)))
   def list blade=[[-20.0,-20.0],[0.0,0.0],[-20.0,20.0]]
   def int col=int(c["color"])
   _draw(c,_rotate(blade,a0),k,col)
   _draw(c,_rotate(blade,a1),k,col)
}

;; SpinnerCrossBlades: static vertical bow-tie and two corner-hinged blades.
@noinline
@effects(all)
fn _cross_blades(dict c,dict o) {
   def f64 k=_radius(c)/64.0
   def f64 phase=_cycle(c,o,2.0)*2.0
   def f64 f=min(phase,2.0-phase)
   def f64 sx=phase<1.0 ? 1.0 : -1.0
   def f64 rot=_deg(_pwl([0.0,0.2,0.8,1.0],[0.0,0.0,-270.0,-270.0],f))
   def int col=int(c["color"])
   _draw(c,[[0.0,0.0],[-20.0,-20.0],[20.0,-20.0]],k,col)
   _draw(c,[[0.0,0.0],[20.0,20.0],[-20.0,20.0]],k,col)
   def list b=_rotate([[-20.0,-20.0],[0.0,0.0],[-20.0,20.0]],rot,-20.0,20.0)
   def list a=_rotate([[20.0,-20.0],[20.0,20.0],[0.0,0.0]],rot,20.0,-20.0)
   _draw(c,_scale(b,sx,1.0),k,col)
   _draw(c,_scale(a,sx,1.0),k,col)
}

;; SpinnerDriftSquare: two reflected triangles drift diagonally, turn, and reunite.
@noinline
@effects(all)
fn _drift_square(dict c,dict o) {
   def f64 k=_radius(c)/57.0
   def f64 t=_cycle(c,o,2.0)
   def list knots=[0.0,0.1,0.33,0.66,0.9,1.0]
   def f64 tx=_pwl(knots,[0.0,0.0,20.0,20.0,0.0,0.0],t)
   def f64 ty=_pwl(knots,[0.0,0.0,-20.0,-20.0,0.0,0.0],t)
   def f64 rot=_deg(_pwl(knots,[0.0,0.0,0.0,180.0,180.0,180.0],t))
   def list pts=_shift(_rotate([[-20.0,-20.0],[20.0,-20.0],[-20.0,20.0]],rot),tx,ty)
   def int col=int(c["color"])
   _draw(c,pts,k,col)
   _draw(c,pts,-k,col)
}

;; SpinnerPieBounce: three-quarter disc and bouncing quarter disc, stepped rotation.
;; Keep the reference 48+16 triangle fan rather than changing the sampling.
@noinline
@effects(all)
fn _pie_fan(dict c,f64 r,f64 a,f64 sweep,int n,f64 x,f64 y,int col) {
   def list center=[x,y]
   mut list prev=sp.polar(r,a,x,y)
   for i in range(1,n+1) {
      def list next=sp.polar(r,a+sweep*float(i)/float(n),x,y)
      sp.poly(c,[center,prev,next],col)
      prev=next
   }
}

@noinline
@effects(all)
fn _pie_bounce(dict c,dict o) {
   def f64 r=_radius(c)
   def f64 phase=_cycle(c,o,4.0)*4.0
   def f64 base=float(int(phase))*PI*0.5
   ;; The upstream quarter-bounce phase is independent of mode reversal.
   def f64 bt=sp.mod(_phase(c,o),1.0)
   def f64 off=-r*min(bt,1.0-bt)
   def f64 x=off*(cos(base)-sin(base))
   def f64 y=off*(sin(base)+cos(base))
   def int col=int(c["color"])
   _pie_fan(c,r,PI*1.5+base,PI*1.5,48,0.0,0.0,col)
   _pie_fan(c,r,PI+base,PI*0.5,16,x,y,col)
}

;; SpinnerLeapFrog: two rectangular panels rotate around the shared bottom hinge.
@noinline
@effects(all)
fn _leap_frog(dict c,dict o) {
   def f64 k=_radius(c)/50.0
   def f64 t=_cycle(c,o,1.5)
   def list knots=[0.0,0.1,0.5,0.9,1.0]
   def f64 ty=_pwl(knots,[0.0,0.0,-30.0,-60.0,-60.0],t)
   def f64 ra=_deg(_pwl(knots,[0.0,0.0,90.0,0.0,0.0],t))
   def f64 sy=t<0.5 ? 1.0 : -1.0
   def int col=int(c["color"])
   def list b=_rotate(_corners(0.0,0.0,20.0,40.0),-ra,20.0,40.0)
   def list a=_rotate(_corners(20.0,0.0,40.0,40.0),ra,20.0,40.0)
   def f64 dy=50.0*(1.0-sy)+ty-5.0
   _draw(c,_map(b,1.0,0.0,0.0,sy,-20.0,dy),k,col)
   _draw(c,_map(a,1.0,0.0,0.0,sy,-20.0,dy),k,col)
}

;; SpinnerPlusSquares: static cross with four expanding, rotating corner squares.
@noinline
@effects(all)
fn _plus_squares(dict c,dict o) {
   def f64 k=_radius(c)/44.0
   def f64 t=_cycle(c,o,1.5)
   def int col=int(c["color"])
   _rect(c,-20.0,-5.0,20.0,5.0,k,col)
   _rect(c,-5.0,-20.0,5.0,20.0,k,col)
   def list knots=[0.0,0.33,0.66,1.0]
   def f64 ins=_pwl(knots,[0.0,-10.0,-10.0,0.0],t)
   def f64 rot=_deg(_pwl(knots,[0.0,0.0,90.0,90.0],t))
   def f64 h=7.75
   def f64 lo=ins+h-20.0
   def f64 hi=-lo
   for y in [lo,hi] {
      for x in [lo,hi] {
         def f64 xx=float(x),yy=float(y)
         _draw(c,_rotate(_corners(xx-h,yy-h,xx+h,yy+h),rot),k,col)
      }
   }
}

;; SpinnerSevenMarch: each 7-shaped tile is two convex rectangles.
@noinline
@effects(all)
fn _seven_march(dict c,dict o) {
   def f64 k=_radius(c)/50.0
   def f64 t=_cycle(c,o,2.0)
   def list knots=[0.0,0.1,0.33,0.66,0.9,1.0]
   def f64 tx=_pwl(knots,[0.0,0.0,0.0,10.0,10.0,10.0],t)
   def f64 ty=_pwl(knots,[0.0,0.0,-20.0,-20.0,-10.0,-10.0],t)
   def f64 rot=_deg(_pwl(knots,[0.0,0.0,0.0,-90.0,-90.0,-90.0],t))
   def list bar=_shift(_rotate(_corners(-20.0,-30.0,20.0,-9.6),rot),tx,ty)
   def list leg=_shift(_rotate(_corners(0.0,-9.6,20.0,10.2),rot),tx,ty)
   def int col=int(c["color"])
   _draw(c,bar,k,col)
   _draw(c,leg,k,col)
   _draw(c,bar,-k,col)
   _draw(c,leg,-k,col)
}

@noinline
@effects(all)
fn render(str name,dict c,dict o) bool {
   if name=="SpinnerFlipTriangle" { _flip_triangle(c,o) return true }
   if name=="SpinnerPinwheel" { _pinwheel(c,o) return true }
   if name=="SpinnerCornerSquares" { _corner_squares(c,o) return true }
   if name=="SpinnerSplitSquare" { _split_square(c,o) return true }
   if name=="SpinnerCornerBurst" { _corner_burst(c,o) return true }
   if name=="SpinnerSkewSquare" { _skew_square(c,o) return true }
   if name=="SpinnerTumbleSquare" { _tumble_square(c,o) return true }
   if name=="SpinnerTriDiamond" { _tri_diamond(c,o) return true }
   if name=="SpinnerTwinBlades" { _twin_blades(c,o) return true }
   if name=="SpinnerCrossBlades" { _cross_blades(c,o) return true }
   if name=="SpinnerDriftSquare" { _drift_square(c,o) return true }
   if name=="SpinnerPieBounce" { _pie_bounce(c,o) return true }
   if name=="SpinnerLeapFrog" { _leap_frog(c,o) return true }
   if name=="SpinnerPlusSquares" { _plus_squares(c,o) return true }
   if name=="SpinnerSevenMarch" { _seven_march(c,o) return true }
   false
}
