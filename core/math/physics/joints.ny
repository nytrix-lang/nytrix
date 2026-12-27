;; Joint rows are sorted by descending priority on insertion. The reference
;; direction and length are measured once from the bind pose.
module core.math.physics.joints *
use core
use core.math (sqrt)
use core.math.physics.trig (angle_sin,angle_cos)
use core.math.physics.storage as arena
use core.math.physics.bvh (read_f,write_f,low,high)

def int DISTANCE=1
def int BALL=2
def int REVOLUTE=3
def int SWING_TWIST=4
def int PRISMATIC=5
def int WELD=6
def int WHEEL=7
def int MOTOR=8

fn attach(ptr w,int parent,int child,int kind,int priority=0,
   f64 ax=1.0,f64 ay=0.0,f64 az=0.0,f64 minimum= -3.14159265,f64 maximum=3.14159265) int {
   "Create a centre-to-centre link with limits in radians or linear travel units."
   def a,b=arena.resolve(w,parent),arena.resolve(w,child)
   if !a || !b || a==b || minimum>maximum || kind<1 || kind>8 || arena.joint_count(w)>=2*arena.capacity(w) { return -1 }
   def x,y,z=read_f(w,b)-read_f(w,a),read_f(w,b+1)-read_f(w,a+1),read_f(w,b+2)-read_f(w,a+2)
   def d=sqrt(x*x+y*y+z*z)
   def len=sqrt(ax*ax+ay*ay+az*az)
   if len<1e-10 { return -1 }
   mut i=arena.joint_count(w)
   while i>0 && int(read_f(w,arena.joint(w,i-1)+3))<priority {
      memcpy(w+8*arena.joint(w,i),w+8*arena.joint(w,i-1),8*arena.JOINT)
      i-=1
   }
   def j=arena.joint(w,i)
   memset(w+j*8,0,8*arena.JOINT)
   write_f(w,j,float(parent)) write_f(w,j+1,float(child)) write_f(w,j+2,float(kind)) write_f(w,j+3,float(priority))
   write_f(w,j+4,d) write_f(w,j+5,x) write_f(w,j+6,y) write_f(w,j+7,z)
   write_f(w,j+8,ax/len) write_f(w,j+9,ay/len) write_f(w,j+10,az/len)
   write_f(w,j+11,minimum) write_f(w,j+12,maximum)
   write_f(w,j+20,_twist(w,a,b,ax/len,ay/len,az/len))
   write_f(w,9,float(arena.joint_count(w)+1))
   i
}

fn motor(ptr w,int index,f64 target,f64 hz,f64 damping=1.0,f64 max_speed=8.0) bool {
   if index<0 || index>=arena.joint_count(w) { return false }
   def j=arena.joint(w,index)
   write_f(w,j+13,target) write_f(w,j+14,high(0.0,hz))
   write_f(w,j+15,high(0.0,damping)) write_f(w,j+16,high(0.0,max_speed))
   arena.wake(w,arena.resolve(w,int(read_f(w,j))))
   arena.wake(w,arena.resolve(w,int(read_f(w,j+1))))
   true
}

fn torque_limit(ptr w,int index,f64 max_torque) bool {
   "Bound the angular impulse a joint motor may apply (torque x step); 0 removes the bound."
   if index<0 || index>=arena.joint_count(w) || max_torque<0.0 { return false }
   write_f(w,arena.joint(w,index)+27,max_torque)
   true
}

fn prepare(ptr w) {
   mut i=0
   while i<arena.joint_count(w) {
      def j=arena.joint(w,i)
      def a,b=arena.resolve(w,int(read_f(w,j))),arena.resolve(w,int(read_f(w,j+1)))
      write_f(w,j+17,float(a)) write_f(w,j+18,float(b))
      if read_f(w,a+14)!=read_f(w,b+14) {
         def moving=read_f(w,a+14)>0.0 ? b : a
         if read_f(w,moving+6)>0.0 || (read_f(w,moving+11)==2.0 &&
            (read_f(w,moving+3)!=0.0 || read_f(w,moving+4)!=0.0 || read_f(w,moving+5)!=0.0 || read_f(w,moving+47)>0.0)) {
            arena.wake(w,read_f(w,a+14)>0.0 ? a : b)
         }
      }
      arena.connect(w,a,b)
      i+=1
   }
}

fn _correct(ptr w,int a,int b,f64 x,f64 y,f64 z,f64 scale,bool position) {
   def ma,mb=read_f(w,a+6),read_f(w,b+6)
   def k=position ? 0 : 3
   def u=scale/high(1e-12,ma+mb)
   write_f(w,a+k,read_f(w,a+k)+ma*x*u)
   write_f(w,a+k+1,read_f(w,a+k+1)+ma*y*u)
   write_f(w,a+k+2,read_f(w,a+k+2)+ma*z*u)
   write_f(w,b+k,read_f(w,b+k)-mb*x*u)
   write_f(w,b+k+1,read_f(w,b+k+1)-mb*y*u)
   write_f(w,b+k+2,read_f(w,b+k+2)-mb*z*u)
}

fn _hinge_angle(f64 y,f64 x) f64 {
   ;; The generic binary atan2 intrinsic takes boxed numbers. Reduce the
   ;; argument to |t| <= tan(pi/8), then evaluate a fixed odd series.
   def a,b=high(x,-x),high(y,-y)
   if high(a,b)<1e-30 { return 0.0 }
   mut f64 t=low(a,b)/high(a,b)
   mut f64 angle=0.0
   if t>0.414213562373095 {
      t=(t-1.0)/(t+1.0)
      angle=0.7853981633974483
   }
   def z= -t*t
   mut f64 k=31.0
   mut f64 term=0.0
   while k>=1.0 { term=1.0/k+z*term k-=2.0 }
   angle+=t*term
   if b>a { angle=1.5707963267948966-angle }
   if x<0.0 { angle=3.141592653589793-angle }
   if y<0.0 { return -angle }
   angle
}

fn _twist(ptr w,int a,int b,f64 ax,f64 ay,f64 az) f64 {
   ;; Project qB * conjugate(qA) onto the hinge axis, taking the short arc.
   def u,v,t,s=read_f(w,a+23),read_f(w,a+24),read_f(w,a+25),read_f(w,a+26)
   def x,y,z,r=read_f(w,b+23),read_f(w,b+24),read_f(w,b+25),read_f(w,b+26)
   def dot=r*s+x*u+y*v+z*t
   def proj=ax*(s*x-r*u-y*t+z*v)+ay*(s*y-r*v-z*u+x*t)+az*(s*z-r*t-x*v+y*u)
   if proj==0.0 { return 0.0 }
   if dot<0.0 { return 2.0*_hinge_angle(-proj,-dot) }
   2.0*_hinge_angle(proj,dot)
}

fn _solve(ptr w,int j,f64 h,bool project,bool first) {
   def a,b=int(read_f(w,j+17)),int(read_f(w,j+18))
   if !a || !b || (read_f(w,a+14)>0.0 && read_f(w,b+14)>0.0) { return }
   def kind=int(read_f(w,j+2))
   def x,y,z=read_f(w,b)-read_f(w,a),read_f(w,b+1)-read_f(w,a+1),read_f(w,b+2)-read_f(w,a+2)
   def u,v,t=read_f(w,b+3)-read_f(w,a+3),read_f(w,b+4)-read_f(w,a+4),read_f(w,b+5)-read_f(w,a+5)
   def rx,ry,rz=read_f(w,j+5),read_f(w,j+6),read_f(w,j+7)
   def ax,ay,az=read_f(w,j+8),read_f(w,j+9),read_f(w,j+10)
   def d=high(1e-10,sqrt(x*x+y*y+z*z))
   def rest=read_f(w,j+4)
   def lo,hi=read_f(w,j+11),read_f(w,j+12)
   def hz=read_f(w,j+14)
   def rate=6.28318530718*hz
   def drive=low(1.0,rate*h/(1.0+2.0*read_f(w,j+15)*rate*h))
   def target=low(hi,high(lo,read_f(w,j+13)))
   def limit=read_f(w,j+16)
   if kind==DISTANCE && hz>0.0 {
      ;; Implicit spring along the link, hard end stops outside the range.
      def nx,ny,nz=x/d,y/d,z/d
      if project {
         def err=d-low(hi,high(lo,d))
         if err!=0.0 { _correct(w,a,b,nx,ny,nz,err,true) }
      } else {
         def speed=nx*u+ny*v+nz*t
         def goal=low(limit,high(-limit,(target-d)*rate))
         _correct(w,a,b,nx,ny,nz,(speed-goal)*drive,false)
      }
   } elif kind==PRISMATIC || kind==WHEEL || kind==WELD {
      def travel=(x-rx)*ax+(y-ry)*ay+(z-rz)*az
      def allowed=kind==WELD ? 0.0 : low(hi,high(lo,travel))
      if project { _correct(w,a,b,x-rx-ax*allowed,y-ry-ay*allowed,z-rz-az*allowed,0.8,true) }
      else {
         def vel=kind==WELD || travel!=allowed ? 0.0 : u*ax+v*ay+t*az
         def goal=vel+drive*(low(limit,high(-limit,(target-travel)*rate))-vel)
         _correct(w,a,b,u-ax*goal,v-ay*goal,t-az*goal,1.0,false)
      }
   } elif kind!=MOTOR {
      def nx,ny,nz=x/d,y/d,z/d
      if !project {
         def speed=nx*u+ny*v+nz*t
         _correct(w,a,b,nx,ny,nz,speed,false)
         ;; A hinged child swings in the plane across its axis: drop the
         ;; relative velocity along the axis too, or gravity along a
         ;; vertical hinge piles up in v while the position pass alone
         ;; holds the child (a door kept -24 m/s and never slept).
         if kind==REVOLUTE {
            def u2,v2,t2=read_f(w,b+3)-read_f(w,a+3),read_f(w,b+4)-read_f(w,a+4),read_f(w,b+5)-read_f(w,a+5)
            def along=ax*u2+ay*v2+az*t2-(nx*ax+ny*ay+nz*az)*(nx*u2+ny*v2+nz*t2)
            def off=1.0-(nx*ax+ny*ay+nz*az)*(nx*ax+ny*ay+nz*az)
            if off>1e-6 { _correct(w,a,b,ax,ay,az,along/off,false) }
         }
      } else {
         def factor=low(1.0,high(0.0,read_f(w,j+19)))
         mut gx,gy,gz=nx*rest,ny*rest,nz*rest
         if kind==REVOLUTE && rest>1e-8 {
            def cross_x,cross_y,cross_z=ay*rz-az*ry,az*rx-ax*rz,ax*ry-ay*rx
            def f64 angle=_hinge_angle(x*cross_x+y*cross_y+z*cross_z,x*rx+y*ry+z*rz)
            def value=low(hi,high(lo,angle))
            def theta=value+drive*(target-value)
            def s,c=angle_sin(theta),angle_cos(theta)
            def parallel=(rx*ax+ry*ay+rz*az)*(1.0-c)
            gx=rx*c+cross_x*s+ax*parallel
            gy=ry*c+cross_y*s+ay*parallel
            gz=rz*c+cross_z*s+az*parallel
         } elif kind==SWING_TWIST && rest>1e-8 {
            def dot=(nx*rx+ny*ry+nz*rz)/rest
            def c=angle_cos(hi)
            if dot<c {
               def m=angle_sin(hi)/sqrt(high(1e-12,1.0-dot*dot))
               gx=rx*c+(nx*rest-rx*dot)*m
               gy=ry*c+(ny*rest-ry*dot)*m
               gz=rz*c+(nz*rest-rz*dot)*m
            }
         }
         if read_f(w,j+22)>0.0 {
            gx+=factor*(read_f(w,j+24)-gx)
            gy+=factor*(read_f(w,j+25)-gy)
            gz+=factor*(read_f(w,j+26)-gz)
            def scale=rest/high(1e-10,sqrt(gx*gx+gy*gy+gz*gz))
            _correct(w,a,b,x-gx*scale,y-gy*scale,z-gz*scale,0.8,true)
         } else {
            _correct(w,a,b,x-gx-factor*(rx-gx),y-gy-factor*(ry-gy),z-gz-factor*(rz-gz),0.8,true)
         }
      }
   }
   if !project && (kind==MOTOR || kind==WELD || kind==REVOLUTE || kind==PRISMATIC || kind==WHEEL || kind==SWING_TWIST) {
      def wx=read_f(w,b+20)-read_f(w,a+20)
      def wy=read_f(w,b+21)-read_f(w,a+21)
      def wz=read_f(w,b+22)-read_f(w,a+22)
      def spin=wx*ax+wy*ay+wz*az
      def lock=kind==WELD || kind==PRISMATIC
      mut goal=lock ? 0.0 : spin+(low(limit,high(-limit,target))-spin)*drive
      if kind==REVOLUTE || kind==SWING_TWIST {
         ;; Velocity iterations change spin, never orientation. Refresh
         ;; slot 31 even when spin starts at zero: a later row can wake
         ;; this drive before the next integration.
         if first {
            mut theta=_twist(w,a,b,ax,ay,az)-read_f(w,j+20)
            if theta>3.141592653589793 { theta-=6.283185307179586 }
            elif theta< -3.141592653589793 { theta+=6.283185307179586 }
            write_f(w,j+31,theta)
         }
         if spin!=0.0 || hz>0.0 || read_f(w,a+26)!=1.0 || read_f(w,b+26)!=1.0 {
            def angle=read_f(w,j+31)
            def desired=low(limit,high(-limit,(target-angle)*rate))
            goal=low((hi-angle)/h,high((lo-angle)/h,spin+(desired-spin)*drive))
         }
      }
      mut k=0
      while k<3 {
         def ia,ib=read_f(w,a+27+k),read_f(w,b+27+k)
         def rel=read_f(w,b+20+k)-read_f(w,a+20+k)
         def error=kind==SWING_TWIST ? (spin-goal)*read_f(w,j+8+k) : rel-goal*read_f(w,j+8+k)
         def cap=read_f(w,j+27)*h
         def raw=error/high(1e-12,ia+ib)
         ;; A torque drive is a motor with a bounded angular impulse per step.
         def torque=cap>0.0 ? low(cap,high(-cap,raw)) : raw
         write_f(w,a+20+k,read_f(w,a+20+k)+ia*torque)
         write_f(w,b+20+k,read_f(w,b+20+k)-ib*torque)
         k+=1
      }
   }
}

fn solve(ptr w,f64 h,bool project,bool first=true) {
   mut i=0
   while i<arena.joint_count(w) { _solve(w,arena.joint(w,i),h,project,first) i+=1 }
}
