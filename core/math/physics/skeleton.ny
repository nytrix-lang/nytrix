;; Full bone rotations for a skeleton of point masses. Two joints fix the
;; direction of a bone but not its twist; the twist comes from the body:
;; hips and shoulders turn the trunk, a bent knee or elbow turns the limb
;; above it, and hands, feet and head follow the bone that carries them.
module core.math.physics.skeleton(solve,rotation,above,parent)
use core
use core.math (sqrt,atan2,sin,cos)
use core.math.physics.storage as st
use core.math.physics.ik as ik
use core.math.physics.bvh (read_f,write_f,low,high)

;; Per body: quaternion xyzw, then main child and lower child offsets.
;; The first 32 values are scratch.
def int _SK=6
mut ptr _sk_mem=0
mut int _sk_size=0

fn above(ptr w,int a) int {
   "Joint whose child is this body, or -1 at the root."
   mut int i=0
   while a && i<st.joint_count(w) {
      if st.resolve(w,int(read_f(w,st.joint(w,i)+1)))==a { return i }
      i+=1
   }
   -1
}

fn parent(ptr w,int a) int {
   "Body that carries this one, or 0 at the root."
   def int i=above(w,a)
   i<0 ? 0 : st.resolve(w,int(read_f(w,st.joint(w,i))))
}

fn _slot(int a) int { 32+_SK*((a-st.body(1))/st.BODY) }

fn rotation(int a) list {
   "Rotation from the bind pose to the live pose, after solve."
   def int s=_slot(a)
   [read_f(_sk_mem,s),read_f(_sk_mem,s+1),read_f(_sk_mem,s+2),read_f(_sk_mem,s+3)]
}

fn _turn(ptr m,int out,int q,f64 x,f64 y,f64 z) {
   def f64 a=read_f(m,q),b=read_f(m,q+1),c=read_f(m,q+2),d=read_f(m,q+3)
   def f64 tx=2.0*(b*z-c*y),ty=2.0*(c*x-a*z),tz=2.0*(a*y-b*x)
   write_f(m,out,x+d*tx+b*tz-c*ty)
   write_f(m,out+1,y+d*ty+c*tx-a*tz)
   write_f(m,out+2,z+d*tz+a*ty-b*tx)
}

fn _push(ptr m,int q,f64 x,f64 y,f64 z,f64 s) {
   "Apply another rotation after the one in q."
   def f64 a=read_f(m,q),b=read_f(m,q+1),c=read_f(m,q+2),d=read_f(m,q+3)
   def f64 i=s*a+x*d+y*c-z*b,j=s*b-x*c+y*d+z*a,k=s*c+x*b-y*a+z*d,r=s*d-x*a-y*b-z*c
   def f64 n=1.0/high(1e-9,sqrt(i*i+j*j+k*k+r*r))
   write_f(m,q,i*n) write_f(m,q+1,j*n) write_f(m,q+2,k*n) write_f(m,q+3,r*n)
}

fn _swing(ptr m,int q,int from,int to) {
   "Shortest turn that takes one unit direction to another."
   def f64 ax=read_f(m,from),ay=read_f(m,from+1),az=read_f(m,from+2)
   def f64 bx=read_f(m,to),by=read_f(m,to+1),bz=read_f(m,to+2)
   def f64 c=ax*bx+ay*by+az*bz
   if c< -0.99999 {
      if ax>-0.8 && ax<0.8 {
         def f64 n=1.0/sqrt(ay*ay+az*az)
         _push(m,q,0.0,az*n,-ay*n,0.0)
      } else {
         def f64 n=1.0/sqrt(ax*ax+az*az)
         _push(m,q,-az*n,0.0,ax*n,0.0)
      }
      return
   }
   _push(m,q,ay*bz-az*by,az*bx-ax*bz,ax*by-ay*bx,1.0+c)
}

;; Turn about the unit axis at `axis` until `from` points like `to`, both
;; seen along that axis. `weight` scales the turn.
fn _twist(ptr m,int q,int axis,int from,int to,f64 weight) {
   def f64 x=read_f(m,axis),y=read_f(m,axis+1),z=read_f(m,axis+2)
   def f64 ax=read_f(m,from),ay=read_f(m,from+1),az=read_f(m,from+2)
   def f64 bx=read_f(m,to),by=read_f(m,to+1),bz=read_f(m,to+2)
   def f64 da=ax*x+ay*y+az*z,db=bx*x+by*y+bz*z
   def f64 c=ax*bx+ay*by+az*bz-da*db
   def f64 s=x*(ay*bz-az*by)+y*(az*bx-ax*bz)+z*(ax*by-ay*bx)
   if s*s+c*c<1e-8 { return }
   def f64 half=0.5*weight*atan2(s,c)
   def f64 k=sin(half)
   _push(m,q,x*k,y*k,z*k,cos(half))
}

fn _unit(ptr m,int out,f64 x,f64 y,f64 z) {
   def f64 k=1.0/high(1e-9,sqrt(x*x+y*y+z*z))
   write_f(m,out,x*k) write_f(m,out+1,y*k) write_f(m,out+2,z*k)
}

;; Direction from body a to b: k=0 live, k=42 bind.
fn _dir(ptr w,ptr m,int out,int a,int b,int k) {
   _unit(m,out,read_f(w,b+k)-read_f(w,a+k),read_f(w,b+k+1)-read_f(w,a+k+1),read_f(w,b+k+2)-read_f(w,a+k+2))
}

fn _across(ptr w,ptr m,int out,int hip_l,int hip_r,int arm_l,int arm_r,f64 t,int k) {
   ;; Hips at t=0, shoulders at t=1.
   _dir(w,m,24,hip_r,hip_l,k)
   _dir(w,m,27,arm_r,arm_l,k)
   _unit(m,out,read_f(m,24)*(1.0-t)+read_f(m,27)*t,read_f(m,25)*(1.0-t)+read_f(m,28)*t,read_f(m,26)*(1.0-t)+read_f(m,29)*t)
}

fn _copy(ptr m,int out,int from) {
   for i in range(4) { write_f(m,out+i,read_f(m,from+i)) }
}

fn solve(ptr w) bool {
   "Work out every bone rotation. False when the rig is not a humanoid."
   def int pelvis=ik.body(w,0),head=ik.body(w,5)
   def int hand_l=ik.body(w,1),hand_r=ik.body(w,2),foot_l=ik.body(w,3),foot_r=ik.body(w,4)
   if !pelvis || !head || !hand_l || !hand_r || !foot_l || !foot_r { return false }
   def int hip_l=parent(w,parent(w,foot_l)),hip_r=parent(w,parent(w,foot_r))
   def int arm_l=parent(w,parent(w,hand_l)),arm_r=parent(w,parent(w,hand_r))
   def int neck=parent(w,head)
   def int chest=parent(w,neck)
   if !hip_l || !hip_r || !arm_l || !arm_r || !chest || chest==pelvis { return false }
   def int n=st.body_count(w)
   if n>_sk_size {
      if _sk_mem { free(_sk_mem) }
      _sk_mem=malloc(8*(32+_SK*n))
      _sk_size=n
   }
   def ptr m=_sk_mem
   for i in range(n) {
      def int s=32+_SK*i
      write_f(m,s,0.0) write_f(m,s+1,0.0) write_f(m,s+2,0.0) write_f(m,s+3,1.0) write_f(m,s+4,0.0)
   }
   ;; Trunk, from the chest down: up along the spine, turned by the hips
   ;; and the shoulders in proportion to its height.
   mut int joints=0,at=chest
   while at && at!=pelvis && joints<8 { joints+=1 at=parent(w,at) }
   if at!=pelvis { return false }
   mut int next=neck,left=joints
   at=chest
   while at {
      def int q=_slot(at)
      def f64 t=float(left)/float(joints)
      write_f(m,q+4,1.0)
      _dir(w,m,0,at,next,42)
      _dir(w,m,3,at,next,0)
      _across(w,m,6,hip_l,hip_r,arm_l,arm_r,t,42)
      _across(w,m,9,hip_l,hip_r,arm_l,arm_r,t,0)
      _swing(m,q,0,3)
      _turn(m,12,q,read_f(m,6),read_f(m,7),read_f(m,8))
      _twist(m,q,3,12,9,1.0)
      if at==pelvis { break }
      next=at
      at=parent(w,at)
      left-=1
   }
   ;; Front of the body in the bind pose, for limbs that start out straight.
   _dir(w,m,0,pelvis,chest,42)
   _dir(w,m,3,hip_r,hip_l,42)
   _unit(m,18,read_f(m,4)*read_f(m,2)-read_f(m,5)*read_f(m,1),
      read_f(m,5)*read_f(m,0)-read_f(m,3)*read_f(m,2),read_f(m,3)*read_f(m,1)-read_f(m,4)*read_f(m,0))
   ;; Limbs. Joints are stored from the root outwards.
   for i in range(st.joint_count(w)) {
      def int j=st.joint(w,i)
      def int a=st.resolve(w,int(read_f(w,j))),b=st.resolve(w,int(read_f(w,j+1)))
      if !a || !b { continue }
      def int q=_slot(b)
      if read_f(m,q+4)>0.0 { continue }
      _copy(m,q,_slot(a))
      mut int child=0
      for k in range(st.joint_count(w)) {
         if st.resolve(w,int(read_f(w,st.joint(w,k))))==b { child=st.resolve(w,int(read_f(w,st.joint(w,k)+1))) break }
      }
      if !child { continue }
      _dir(w,m,0,b,child,42)
      _turn(m,3,q,read_f(m,0),read_f(m,1),read_f(m,2))
      _dir(w,m,6,b,child,0)
      _swing(m,q,3,6)
      def bool leg=b==hip_l || b==hip_r,arm=b==arm_l || b==arm_r
      if !leg && !arm { continue }
      ;; The lower bone shows which way the knee or elbow points.
      def int tip=leg ? (b==hip_l ? foot_l : foot_r) : (b==arm_l ? hand_l : hand_r)
      _dir(w,m,9,child,tip,42)
      _dir(w,m,12,child,tip,0)
      def f64 bend=leg ? -0.12 : 0.12
      _turn(m,15,q,read_f(m,9)+bend*read_f(m,18),read_f(m,10)+bend*read_f(m,19),read_f(m,11)+bend*read_f(m,20))
      def f64 along=read_f(m,6)*read_f(m,12)+read_f(m,7)*read_f(m,13)+read_f(m,8)*read_f(m,14)
      def f64 fold=low(1.0,high(0.0,(sqrt(high(0.0,1.0-along*along))-0.12)/0.4))
      _twist(m,q,6,15,12,fold*fold*(3.0-2.0*fold))
   }
   true
}
