;; Curated geometry-only shape designs, adapted from ImSpinner (MIT).
;; See spinner.ny for pinned revision and full license.
;; Native theme color replaces fixed CSS palette for consistent loading states.
module core.os.render.viewer.interface.toolkit.spinners.featuredshapes(render)
use core
use core.math (sin,cos,sqrt,acos,atan2,clamp,min,max,abs)
use core.os.render.viewer.interface.toolkit.spinners.paint as sp

def f64 PI=3.141592653589793

fn _phase(f64 t,f64 period,int mode) f64 {
   def f64 p=sp.mod(t,period)/period
   if mode==2 { return 1.0-p }
   p
}

fn _pwl(list keys,list values,f64 t) f64 {
   for i in range(keys.len-1) {
      def f64 a=float(keys[i]),b=float(keys[i+1])
      if t<=b { return sp.lerp(float(values[i]),float(values[i+1]),clamp((t-a)/(b-a),0.0,1.0)) }
   }
   float(values[values.len-1])
}

fn _out(f64 t) f64 { def f64 k=1.0-t 1.0-k*k*k }

@noinline
@effects(all)
fn _morph(dict c,f64 r,f64 p,int ink) {
   mut f64 collapse=0.0,rounding=0.0
   if p<1.0/3.0 { rounding=1.0-_out(p*3.0) }
   elif p<2.0/3.0 { collapse=_out(p*3.0-1.0) }
   else { rounding=_out(p*3.0-2.0) collapse=1.0-rounding }
   def f64 rho=rounding*r
   def list corners=[[-r+collapse*r,-r],[r-collapse*r,-r],[r,r],[-r,r]]
   mut list pts=[]
   for i in range(4) {
      def list a=corners[i],prev=corners[(i+3)%4],next=corners[(i+1)%4]
      def f64 x=float(a[0]),y=float(a[1])
      mut f64 ux=float(prev[0])-x,uy=float(prev[1])-y,vx=float(next[0])-x,vy=float(next[1])-y
      def f64 l1=sqrt(ux*ux+uy*uy),l2=sqrt(vx*vx+vy*vy)
      if rho<0.05 || l1<0.001 || l2<0.001 { pts=pts.append(a) continue }
      ux/=l1 uy/=l1 vx/=l2 vy/=l2
      def f64 half=acos(clamp(ux*vx+uy*vy,-1.0,1.0))*0.5
      def f64 sh=sin(half),ch=cos(half)
      if sh<0.0001 || ch<0.0001 { pts=pts.append(a) continue }
      def f64 dist=min(rho*ch/sh,min(l1,l2)*0.5),rr=dist*sh/ch
      def f64 bl=sqrt((ux+vx)*(ux+vx)+(uy+vy)*(uy+vy))
      if bl<0.0001 { pts=pts.append(a) continue }
      def f64 cx=x+(ux+vx)/bl*rr/sh,cy=y+(uy+vy)/bl*rr/sh
      def f64 start=atan2(y+uy*dist-cy,x+ux*dist-cx),end=atan2(y+vy*dist-cy,x+vx*dist-cx)
      def f64 sweep=sp.mod(end-start+PI,2.0*PI)-PI
      for j in range(9) { def f64 angle=start+sweep*float(j)/8.0 pts=pts.append([cx+rr*cos(angle),cy+rr*sin(angle)]) }
   }
   sp.poly(c,pts,ink)
}

@noinline
@effects(all)
fn _fold(dict c,f64 r,f64 p,int ink) {
   def list k=[0.0,0.25,0.5,0.75,1.0]
   def f64 w=_pwl(k,[50.0,50.0,50.0,70.7,70.7],p),h=_pwl(k,[50.0,50.0,50.0,35.35,35.35],p),a=_pwl(k,[45.0,0.0,0.0,0.0,0.0],p)*PI/180.0
   def f64 cf=clamp((p-0.5)/0.25,0.0,1.0),s=r/25.0
   def f64 tx=_pwl(k,[0.3,0.3,-5.0,-5.0,17.7],p)
   def list froms=[[[0.0,0.5],[1.0,0.0],[1.0,1.0]],[[0.0,0.0],[1.0,0.5],[0.0,1.0]]]
   def list tos=[[[0.0,1.0],[0.0,0.0],[1.0,1.0]],[[0.0,0.0],[1.0,0.0],[1.0,1.0]]]
   for side in range(2) {
      def list src=froms[side],dst=tos[side]
      mut list pts=[]
      for i in range(3) {
         def list u=src[i],v=dst[i]
         def f64 x=(float(side)-1.0)*w*0.5+sp.lerp(float(u[0]),float(v[0]),cf)*w*0.5+(1.0-2.0*float(side))*tx
         def f64 y=-h*0.5+sp.lerp(float(u[1]),float(v[1]),cf)*h
         pts=pts.append([(x*cos(a)-y*sin(a))*s,(x*sin(a)+y*cos(a))*s])
      }
      sp.poly(c,pts,ink)
   }
}

@noinline
@effects(all)
fn _corners(dict c,f64 r,f64 p,int ink) {
   def f64 k=r/35.0,off=_pwl([0.0,0.33,0.66,1.0],[0.0,14.14,14.14,0.0],p)*k
   def f64 rot=_pwl([0.0,0.33,0.66,1.0],[0.0,0.0,PI*0.5,PI*0.5],p)
   sp.dot(c,0.0,0.0,10.0*k,ink)
   for q in range(4) {
      def f64 a=float(q)*PI*0.5+rot,bis=a+PI*0.25
      sp.arc(c,off*cos(bis),off*sin(bis),14.5*k,a,a+PI*0.5,11.0*k,ink)
   }
}

@noinline
@effects(all)
fn _grid(dict c,f64 r,f64 u,int ink) {
   def f64 p=1.0-abs(2.0*u-1.0),k=r/32.5
   def f64 d=(_pwl([0.0,0.2,0.9,1.0],[45.0,45.0,65.0,65.0],p)*0.5-8.0)*k,h=8.0*k
   for gy in range(3) {
      for gx in range(3) {
         def f64 x=(float(gx)-1.0)*d,y=(float(gy)-1.0)*d
         sp.rect(c,x-h,y-h,x+h,y+h,ink)
      }
   }
}

@noinline
@effects(all)
fn _disc(dict c,f64 k,f64 a,f64 d,int parity,int ink) {
   def f64 co=cos(a),si=sin(a),ox=d*co,oy=d*si
   for i in range(5) {
      if i%2!=parity { continue }
      def f64 y0=float(i)*10.0-25.0,y1=y0+10.0
      mut list pts=[]
      for side in range(2) {
         for j in range(9) {
            def f64 t=(float(j)/8.0)*(1.0-2.0*float(side))+float(side)
            def f64 y=sp.lerp(y0,y1,t),x=(1.0-2.0*float(side))*sqrt(max(0.0,625.0-y*y))
            pts=pts.append([(x*co-y*si+ox)*k,(x*si+y*co+oy)*k])
         }
      }
      sp.poly(c,pts,ink)
   }
}

@noinline
@effects(all)
fn render(str name,dict c,dict o) bool {
   def f64 t=float(c["time"])*sp.num(o,"speed",1.0),r=float(c["radius"])
   def int ink=int(c["color"]),mode=int(sp.num(o,"mode",0.0))
   if name=="SpinnerMorphShape" { _morph(c,r,_phase(t,2.0,mode),ink) return true }
   if name=="SpinnerFoldSquare" { _fold(c,r,_phase(t,1.5,mode),ink) return true }
   if name=="SpinnerCornerArcs" { _corners(c,r,_phase(t,1.5,mode),ink) return true }
   if name=="SpinnerPulseGrid" { _grid(c,r,_phase(t,1.0,mode),ink) return true }
   if name=="SpinnerOrbitDisc" {
      def f64 p=_phase(t,1.5,mode),k=r/75.0
      def list keys=[0.0,0.1,0.35,0.66,0.9,1.0]
      def f64 a=_pwl(keys,[0.0,0.0,0.0,PI,PI,PI],p),d=_pwl(keys,[0.0,0.0,50.0,50.0,0.0,0.0],p)
      _disc(c,k,0.0,0.0,0,ink) _disc(c,k,a,d,1,ink)
      return true
   }
   false
}
