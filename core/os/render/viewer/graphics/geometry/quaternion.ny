;; Quaternion helpers shared by the clip pose and the procedural layer.
;; Quaternions are [x,y,z,w]. Angles are degrees.
module core.os.render.viewer.graphics.geometry.quaternion(qmul,qnorm,qslerp,qaxis,qrotate,qinverse,qbetween,bound,qaxes)
use core
use core.math (sin,cos,sqrt,acos,abs)

fn bound(f64 v,f64 lo,f64 hi) f64 {
   if v<lo { return lo }
   if v>hi { return hi }
   v
}

fn qmul(list a,list b) list {
   def f64 x=float(a[0]),y=float(a[1]),z=float(a[2]),w=float(a[3])
   def f64 p=float(b[0]),q=float(b[1]),r=float(b[2]),s=float(b[3])
   [w*p+x*s+y*r-z*q,w*q-x*r+y*s+z*p,w*r+x*q-y*p+z*s,w*s-x*p-y*q-z*r]
}

fn qnorm(list q) list {
   def f64 x=float(q[0]),y=float(q[1]),z=float(q[2]),w=float(q[3])
   def f64 n=sqrt(x*x+y*y+z*z+w*w)
   [x/n,y/n,z/n,w/n]
}

fn qslerp(list a,list b,f64 t) list {
   def f64 x=float(a[0]),y=float(a[1]),z=float(a[2]),w=float(a[3])
   mut f64 p=float(b[0]),q=float(b[1]),r=float(b[2]),s=float(b[3])
   mut f64 dot=x*p+y*q+z*r+w*s
   if dot<0.0 {
      dot=-dot
      p=-p
      q=-q
      r=-r
      s=-s
   }
   if dot>0.9995 {
      return qnorm([x+(p-x)*t,y+(q-y)*t,z+(r-z)*t,w+(s-w)*t])
   }
   def f64 theta=acos(bound(dot,-1.0,1.0))
   def f64 inv=1.0/sin(theta)
   def f64 u=sin((1.0-t)*theta)*inv
   def f64 v=sin(t*theta)*inv
   [x*u+p*v,y*u+q*v,z*u+r*v,w*u+s*v]
}

fn qaxis(int axis,f64 deg) list {
   def f64 half=deg*0.008726646259971648
   def f64 s=sin(half)
   [axis==0 ? s : 0.0,axis==1 ? s : 0.0,axis==2 ? s : 0.0,cos(half)]
}

fn qrotate(list q,list p) list {
   def f64 a=float(q[0]),b=float(q[1]),c=float(q[2]),d=float(q[3])
   def f64 x=float(p[0]),y=float(p[1]),z=float(p[2])
   def f64 tx=2.0*(b*z-c*y),ty=2.0*(c*x-a*z),tz=2.0*(a*y-b*x)
   [x+(d*tx+(b*tz-c*ty)),y+(d*ty+(c*tx-a*tz)),z+(d*tz+(a*ty-b*tx))]
}

fn qinverse(list q) list { [-q[0],-q[1],-q[2],q[3]] }

fn _length(f64 x,f64 y,f64 z) f64 {
   def f64 d=sqrt(x*x+y*y+z*z)
   d>1e-12 ? d : 1.0
}

fn qbetween(list a,list b) list {
   "Return the shortest rotation that takes direction a onto direction b."
   mut f64 ax=float(a[0]),ay=float(a[1]),az=float(a[2])
   mut f64 bx=float(b[0]),by=float(b[1]),bz=float(b[2])
   def f64 m=1.0/_length(ax,ay,az),n=1.0/_length(bx,by,bz)
   ax*=m ay*=m az*=m
   bx*=n by*=n bz*=n
   def f64 w=1.0+ax*bx+ay*by+az*bz
   if w<0.000001 {
      ;; A half turn has no unique axis. Cross with x or y, whichever is
      ;; farther from the direction.
      if abs(ax)<0.8 {
         def f64 k=1.0/sqrt(ay*ay+az*az)
         return [0.0,az*k,-ay*k,0.0]
      }
      def f64 k=1.0/sqrt(ax*ax+az*az)
      return [-az*k,0.0,ax*k,0.0]
   }
   def f64 x=ay*bz-az*by,y=az*bx-ax*bz,z=ax*by-ay*bx
   def f64 k=1.0/sqrt(x*x+y*y+z*z+w*w)
   [x*k,y*k,z*k,w*k]
}

fn qaxes(list x,list y,list z) list {
   "Rotation whose columns are the three unit axes of a right-handed frame."
   def f64 a=float(x[0]),b=float(y[1]),c=float(z[2])
   mut list q=[]
   if a+b+c>0.0 {
      def f64 s=sqrt(a+b+c+1.0)*2.0
      q=[(float(y[2])-float(z[1]))/s,(float(z[0])-float(x[2]))/s,(float(x[1])-float(y[0]))/s,0.25*s]
   } elif a>b && a>c {
      def f64 s=sqrt(1.0+a-b-c)*2.0
      q=[0.25*s,(float(x[1])+float(y[0]))/s,(float(z[0])+float(x[2]))/s,(float(y[2])-float(z[1]))/s]
   } elif b>c {
      def f64 s=sqrt(1.0+b-a-c)*2.0
      q=[(float(x[1])+float(y[0]))/s,0.25*s,(float(y[2])+float(z[1]))/s,(float(z[0])-float(x[2]))/s]
   } else {
      def f64 s=sqrt(1.0+c-a-b)*2.0
      q=[(float(z[0])+float(x[2]))/s,(float(y[2])+float(z[1]))/s,0.25*s,(float(x[1])-float(y[0]))/s]
   }
   def f64 n=1.0/sqrt(float(q[0])*float(q[0])+float(q[1])*float(q[1])+float(q[2])*float(q[2])+float(q[3])*float(q[3]))
   [float(q[0])*n,float(q[1])*n,float(q[2])*n,float(q[3])*n]
}
