;; Living ragdoll. Muscles work in the body's own frame, so a falling body
;; braces, tucks and curls wherever it is facing instead of being pulled
;; upright. Every push in update is internal: it changes neither the momentum
;; nor the spin of the whole body. Each fixed step runs update, ground, the
;; solver, then contain.
module core.math.physics.tumble(settled,update,ground,contain,phase,phases,tone)
use core
use core.math (sqrt,sin,cos,exp,acos)
use core.math.physics.storage as st
use core.math.physics.ik as ik
use core.math.physics.muscles as muscles
use core.math.physics.skeleton as skeleton
use core.math.physics.trace as cast
use core.math.physics.joints as links
use core.math.physics.bvh (read_f,write_f,low,high)
use core.common as cmn

mut list phases=["Limp","Tumble","Brace","Flail","Impact","Settle","Stagger"]

;; World header: phase, age, tone, softness, previous chest velocity, calm
;; time, then the side that leads this fall and how much of a roll is left.
;; `reaction` owns these slots on a rig that it drives; a rig uses one of them.
def int PHASE=56
def int AGE=57
def int TONE=58
def int SOFT=59
def int LAST=60
def int CALM=63
def int LEAD=70
def int ROLL=71

fn phase(ptr w) int { int(read_f(w,PHASE)) }

fn tone(ptr w) f64 { read_f(w,TONE) }

;; 0..8 bind frame, 9..17 live frame, 18..20 centre, 21..23 momentum,
;; 24..26 spin, 33..35 wanted direction, 36..38 turn rate, 40..77 trace query,
;; 80..86 near, surface normal, weight carried, valid, roll: read by ground.
mut ptr _mem=0

fn _axis(ptr m,int at,f64 x,f64 y,f64 z) bool {
   def f64 d=sqrt(x*x+y*y+z*z)
   if d<1e-6 { return false }
   write_f(m,at,x/d) write_f(m,at+1,y/d) write_f(m,at+2,z/d)
   true
}

;; Side runs from the right hip to the left, up from pelvis to chest and
;; front is their cross product. `k` selects live (0) or bind (42) positions.
fn _frame(ptr w,ptr m,int at,int k,int pelvis,int chest,int left,int right) bool {
   if !_axis(m,at+3,read_f(w,chest+k)-read_f(w,pelvis+k),
      read_f(w,chest+k+1)-read_f(w,pelvis+k+1),read_f(w,chest+k+2)-read_f(w,pelvis+k+2)) { return false }
   def f64 ux=read_f(m,at+3),uy=read_f(m,at+4),uz=read_f(m,at+5)
   mut f64 sx=read_f(w,left+k)-read_f(w,right+k)
   mut f64 sy=read_f(w,left+k+1)-read_f(w,right+k+1)
   mut f64 sz=read_f(w,left+k+2)-read_f(w,right+k+2)
   def f64 along=sx*ux+sy*uy+sz*uz
   sx-=along*ux
   sy-=along*uy
   sz-=along*uz
   if !_axis(m,at,sx,sy,sz) { return false }
   sx=read_f(m,at)
   sy=read_f(m,at+1)
   sz=read_f(m,at+2)
   _axis(m,at+6,sy*uz-sz*uy,sz*ux-sx*uz,sx*uy-sy*ux)
}

fn _want(ptr m,f64 side,f64 up,f64 front) {
   "Direction in the live body frame."
   for i in range(3) {
      write_f(m,33+i,side*read_f(m,9+i)+up*read_f(m,12+i)+front*read_f(m,15+i))
   }
}

fn _lean(ptr m,f64 x,f64 y,f64 z,f64 weight) {
   "Blend the wanted direction toward a world direction."
   def f64 d=sqrt(x*x+y*y+z*z)
   if d<1e-5 { return }
   write_f(m,33,read_f(m,33)*(1.0-weight)+x*weight/d)
   write_f(m,34,read_f(m,34)*(1.0-weight)+y*weight/d)
   write_f(m,35,read_f(m,35)*(1.0-weight)+z*weight/d)
}

fn _limit(ptr w,ptr m,int link,int kind,f64 minimum,f64 maximum) {
   ;; Measure the joint range from the wanted direction in the live body. The
   ;; bind pose keeps world axes, which bend knees backwards once a body turns.
   if link<0 { return }
   def int j=st.joint(w,link)
   def f64 x=read_f(m,33),y=read_f(m,34),z=read_f(m,35)
   def f64 d=sqrt(x*x+y*y+z*z)
   if d<1e-6 { return }
   def f64 k=read_f(w,j+4)/d
   write_f(w,j+2,float(kind))
   write_f(w,j+5,x*k) write_f(w,j+6,y*k) write_f(w,j+7,z*k)
   write_f(w,j+11,minimum) write_f(w,j+12,maximum)
}

fn _bind_offset(ptr w,ptr m,int link) bool {
   "Bind offset of a link, turned with the body, as the wanted direction."
   def int j=st.joint(w,link)
   def int a=st.resolve(w,int(read_f(w,j))),b=st.resolve(w,int(read_f(w,j+1)))
   def f64 bx=read_f(w,b+42)-read_f(w,a+42),by=read_f(w,b+43)-read_f(w,a+43),bz=read_f(w,b+44)-read_f(w,a+44)
   def f64 d=sqrt(bx*bx+by*by+bz*bz)
   if d<1e-6 { return false }
   _want(m,(bx*read_f(m,0)+by*read_f(m,1)+bz*read_f(m,2))/d,
      (bx*read_f(m,3)+by*read_f(m,4)+bz*read_f(m,5))/d,
      (bx*read_f(m,6)+by*read_f(m,7)+bz*read_f(m,8))/d)
   true
}

;; Limb of two bones from `top` over `mid` to `tip`: returns the direction of
;; the upper bone as the wanted direction.
fn _along(ptr w,ptr m,int top,int mid) {
   def f64 x=read_f(w,mid)-read_f(w,top),y=read_f(w,mid+1)-read_f(w,top+1),z=read_f(w,mid+2)-read_f(w,top+2)
   def f64 d=high(1e-6,sqrt(x*x+y*y+z*z))
   write_f(m,33,x/d) write_f(m,34,y/d) write_f(m,35,z/d)
}

;; Elliptical swing limit. The solver's cone is round, so set its half
;; angle every frame to the ellipse radius at the bone's present heading
;; around the centre direction (already in m 33..35): `a` along the
;; tangent toward `(ts,tu,tf)` in the body frame, `b` across it. The cone
;; projects radially, so this clamps to the ellipse.
fn _oval(ptr w,ptr m,int link,int top,int mid,f64 ts,f64 tu,f64 tf,f64 a,f64 b) {
   if link<0 || top==0 || mid==0 { return }
   def f64 cx=read_f(m,33),cy=read_f(m,34),cz=read_f(m,35)
   def f64 cl=sqrt(cx*cx+cy*cy+cz*cz)
   if cl<1e-6 { return }
   def f64 ux=cx/cl,uy=cy/cl,uz=cz/cl
   mut f64 px=ts*read_f(m,9)+tu*read_f(m,12)+tf*read_f(m,15)
   mut f64 py=ts*read_f(m,10)+tu*read_f(m,13)+tf*read_f(m,16)
   mut f64 pz=ts*read_f(m,11)+tu*read_f(m,14)+tf*read_f(m,17)
   def f64 pd=px*ux+py*uy+pz*uz
   px-=pd*ux py-=pd*uy pz-=pd*uz
   def f64 pl=sqrt(px*px+py*py+pz*pz)
   mut f64 hi=a>b ? a : b
   if pl>1e-6 {
      px/=pl py/=pl pz/=pl
      def f64 qx=uy*pz-uz*py,qy=uz*px-ux*pz,qz=ux*py-uy*px
      def f64 vx=read_f(w,mid)-read_f(w,top),vy=read_f(w,mid+1)-read_f(w,top+1),vz=read_f(w,mid+2)-read_f(w,top+2)
      def f64 e1=vx*px+vy*py+vz*pz,e2=vx*qx+vy*qy+vz*qz
      def f64 el=sqrt(e1*e1+e2*e2)
      if el>1e-6 {
         def f64 c=e1/el,s=e2/el
         hi=a*b/sqrt(b*b*c*c+a*a*s*s)
      }
   }
   _limit(w,m,link,links.SWING_TWIST,-hi,hi)
}

mut bool _rag_trace=false
mut bool _rag_trace_read=false

;; NY_RAG_TRACE: how far each elbow is bent and whether the forearm points
;; to the front of the body (positive) or behind it (negative).
fn _elbow_trace(ptr w,ptr m,int elbow,int hand,f64 ux,f64 uy,f64 uz,f64 side) {
   if !elbow || !hand { return }
   def f64 vx=read_f(w,hand)-read_f(w,elbow),vy=read_f(w,hand+1)-read_f(w,elbow+1),vz=read_f(w,hand+2)-read_f(w,elbow+2)
   def f64 vl=high(1e-6,sqrt(vx*vx+vy*vy+vz*vz))
   def f64 c=(vx*ux+vy*uy+vz*uz)/vl
   def f64 front=(vx*read_f(m,15)+vy*read_f(m,16)+vz*read_f(m,17))/vl-c*(ux*read_f(m,15)+uy*read_f(m,16)+uz*read_f(m,17))
   print("[rag] elbow",side,"bend",57.29578*acos(low(1.0,high(-1.0,c))),"front",front)
}

fn _joints(ptr w,ptr m,int thigh_l,int shin_l,int foot_l,int thigh_r,int shin_r,int foot_r,
   int arm_l,int hand_l,int arm_r,int hand_r) {
   for i in range(st.joint_count(w)) {
      if read_f(w,st.joint(w,i)+21)>0.0 && _bind_offset(w,m,i) { _limit(w,m,i,links.SWING_TWIST,-0.5,0.5) }
   }
   for k in range(2) {
      def bool left=k==0
      def f64 side=left ? 1.0 : -1.0
      def int thigh=left ? thigh_l : thigh_r,shin=left ? shin_l : shin_r,foot=left ? foot_l : foot_r
      ;; Hip: centred 47.5 deg forward of straight down and 12.5 deg out,
      ;; 67.5 deg each way front to back (115 flexion, 20 extension) and
      ;; 32.5 deg across (45 out, 20 in). A round 75 deg cone let the
      ;; thighs splay and cross, which opened the rigid hip shells.
      _want(m,side*0.22,-0.66,0.74)
      _oval(w,m,skeleton.above(w,shin),thigh,shin,0.0,0.0,1.0,1.18,0.57)
      ;; The knee is a hinge across the thigh. Positive angles fold the shin back.
      _along(w,m,thigh,shin)
      def int knee=skeleton.above(w,foot)
      if knee>=0 {
         def f64 tx=read_f(m,33),ty=read_f(m,34),tz=read_f(m,35)
         def f64 dot=tx*read_f(m,9)+ty*read_f(m,10)+tz*read_f(m,11)
         def f64 ax=read_f(m,9)-dot*tx,ay=read_f(m,10)-dot*ty,az=read_f(m,11)-dot*tz
         def f64 d=sqrt(ax*ax+ay*ay+az*az)
         if d>0.2 {
            def int j=st.joint(w,knee)
            write_f(w,j+8,ax/d) write_f(w,j+9,ay/d) write_f(w,j+10,az/d)
            _limit(w,m,knee,links.REVOLUTE,0.03,2.5)
         } else { _limit(w,m,knee,links.SWING_TWIST,-2.4,2.4) }
         ;; The foot stays near a right angle to the shin.
         _along(w,m,shin,foot)
         def f64 sx=read_f(m,33),sy=read_f(m,34),sz=read_f(m,35)
         ;; shin x side points out of the instep.
         write_f(m,33,0.45*sx+(sy*read_f(m,11)-sz*read_f(m,10)))
         write_f(m,34,0.45*sy+(sz*read_f(m,9)-sx*read_f(m,11)))
         write_f(m,35,0.45*sz+(sx*read_f(m,10)-sy*read_f(m,9)))
         for i in range(st.joint_count(w)) {
            if st.resolve(w,int(read_f(w,st.joint(w,i))))==foot { _limit(w,m,i,links.SWING_TWIST,-0.6,0.6) }
         }
      }
      def int hand=left ? hand_l : hand_r,arm=left ? arm_l : arm_r
      def int elbow=skeleton.parent(w,hand)
      ;; Shoulder: an oval, 92 deg up and down, 80 deg front to back
      ;; around out, forward and a little down, instead of a 112 deg cone
      ;; that swung the arm through the back and chest.
      _want(m,side*0.6,-0.25,0.6)
      _oval(w,m,skeleton.above(w,elbow),arm,elbow,0.0,1.0,0.0,1.60,1.40)
      ;; The elbow is a hinge across the upper arm: the forearm folds
      ;; toward the front of the body and never past straight. With the arm
      ;; along the shoulder line there is no front to fold to, so keep the
      ;; old free cone there.
      _along(w,m,arm,elbow)
      def int fore=skeleton.above(w,hand)
      def f64 ux=read_f(m,33),uy=read_f(m,34),uz=read_f(m,35)
      def f64 fd=ux*read_f(m,15)+uy*read_f(m,16)+uz*read_f(m,17)
      def f64 fx=read_f(m,15)-fd*ux,fy=read_f(m,16)-fd*uy,fz=read_f(m,17)-fd*uz
      def f64 fl=sqrt(fx*fx+fy*fy+fz*fz)
      if fore>=0 && fl>0.25 {
         ;; Hinge axis = upper arm x front: positive angles carry the forearm
         ;; from straight toward the front.
         def f64 hx=uy*fz-uz*fy,hy=uz*fx-ux*fz,hz=ux*fy-uy*fx
         def f64 hl=high(1e-6,sqrt(hx*hx+hy*hy+hz*hz))
         def int j=st.joint(w,fore)
         write_f(w,j+8,hx/hl) write_f(w,j+9,hy/hl) write_f(w,j+10,hz/hl)
         _limit(w,m,fore,links.REVOLUTE,0.03,2.45)
         if _rag_trace { _elbow_trace(w,m,elbow,hand,ux,uy,uz,side) }
      } else { _limit(w,m,fore,links.SWING_TWIST,-2.45,2.45) }
   }
}

fn _pull(ptr w,ptr m,int link,f64 blend,f64 dt,f64 hz,f64 force) {
   ;; Mix the pose held at the handoff, turned with the body, with the
   ;; wanted direction. A struck link has no role and stays loose.
   if link<0 { return }
   def int j=st.joint(w,link)
   if read_f(w,j+21)==0.0 { return }
   def int a=st.resolve(w,int(read_f(w,j))),b=st.resolve(w,int(read_f(w,j+1)))
   def f64 bx=read_f(w,b+42)-read_f(w,a+42),by=read_f(w,b+43)-read_f(w,a+43),bz=read_f(w,b+44)-read_f(w,a+44)
   def f64 d=high(1e-6,sqrt(bx*bx+by*by+bz*bz))
   def f64 s=(bx*read_f(m,0)+by*read_f(m,1)+bz*read_f(m,2))/d
   def f64 u=(bx*read_f(m,3)+by*read_f(m,4)+bz*read_f(m,5))/d
   def f64 f=(bx*read_f(m,6)+by*read_f(m,7)+bz*read_f(m,8))/d
   def f64 keep=1.0-blend
   def f64 x=keep*(s*read_f(m,9)+u*read_f(m,12)+f*read_f(m,15))+blend*read_f(m,33)
   def f64 y=keep*(s*read_f(m,10)+u*read_f(m,13)+f*read_f(m,16))+blend*read_f(m,34)
   def f64 z=keep*(s*read_f(m,11)+u*read_f(m,14)+f*read_f(m,17))+blend*read_f(m,35)
   _=muscles.drive(w,link,x,y,z,dt,hz,0.9,force)
}

fn _spin(ptr w,ptr m,f64 sign) {
   "Add the angular momentum about the centre of mass, scaled by sign."
   def f64 cx=read_f(m,18),cy=read_f(m,19),cz=read_f(m,20)
   for i in range(st.body_count(w)) {
      def int a=st.body(i+1)
      def f64 inv=read_f(w,a+6)
      if inv<=0.0 { continue }
      def f64 k=sign/inv
      def f64 x=read_f(w,a)-cx,y=read_f(w,a+1)-cy,z=read_f(w,a+2)-cz
      def f64 vx=read_f(w,a+3),vy=read_f(w,a+4),vz=read_f(w,a+5)
      write_f(m,24,read_f(m,24)+k*(y*vz-z*vy))
      write_f(m,25,read_f(m,25)+k*(z*vx-x*vz))
      write_f(m,26,read_f(m,26)+k*(x*vy-y*vx))
   }
}

fn _whirl(ptr w,ptr m) bool {
   "Angular velocity of the whole body, slots 36..38, from the spin in 24..26."
   def f64 cx=read_f(m,18),cy=read_f(m,19),cz=read_f(m,20)
   mut f64 xx=1e-6,yy=1e-6,zz=1e-6,xy=0.0,xz=0.0,yz=0.0
   for i in range(st.body_count(w)) {
      def int a=st.body(i+1)
      def f64 inv=read_f(w,a+6)
      if inv<=0.0 { continue }
      def f64 k=1.0/inv
      def f64 x=read_f(w,a)-cx,y=read_f(w,a+1)-cy,z=read_f(w,a+2)-cz
      xx+=k*(y*y+z*z)
      yy+=k*(x*x+z*z)
      zz+=k*(x*x+y*y)
      xy-=k*x*y
      xz-=k*x*z
      yz-=k*y*z
   }
   def f64 a0=yy*zz-yz*yz,a1=xz*yz-xy*zz,a2=xy*yz-xz*yy
   def f64 det=xx*a0+xy*a1+xz*a2
   if det<1e-12 { return false }
   def f64 lx=read_f(m,24)/det,ly=read_f(m,25)/det,lz=read_f(m,26)/det
   write_f(m,36,a0*lx+a1*ly+a2*lz)
   write_f(m,37,a1*lx+(xx*zz-xz*xz)*ly+(xy*xz-xx*yz)*lz)
   write_f(m,38,a2*lx+(xy*xz-xx*yz)*ly+(xx*yy-xy*xy)*lz)
   true
}

fn _turn(ptr w,ptr m,f64 ox,f64 oy,f64 oz) {
   "Take one rigid rotation about the centre of mass out of every link."
   def f64 cx=read_f(m,18),cy=read_f(m,19),cz=read_f(m,20)
   for i in range(st.body_count(w)) {
      def int a=st.body(i+1)
      if read_f(w,a+6)<=0.0 { continue }
      def f64 x=read_f(w,a)-cx,y=read_f(w,a+1)-cy,z=read_f(w,a+2)-cz
      write_f(w,a+3,read_f(w,a+3)-oy*z+oz*y)
      write_f(w,a+4,read_f(w,a+4)-oz*x+ox*z)
      write_f(w,a+5,read_f(w,a+5)-ox*y+oy*x)
   }
}

fn _unspin(ptr w,ptr m) {
   ;; Direction drives are not central forces, so together they can turn the
   ;; body from nothing. Take that turn back out.
   if _whirl(w,m) { _turn(w,m,read_f(m,36),read_f(m,37),read_f(m,38)) }
}

;; A real body meets the floor with long, soft flanks. Point contacts pivot
;; and bounce instead, so give back what flesh would absorb: pivoting about
;; the surface normal, fast tumbling, and rebound.
fn _flesh(ptr w,ptr m,f64 dt,f64 near,f64 nx,f64 ny,f64 nz,f64 poise) {
   ;; A body that is rolling out its speed keeps turning over its shoulder.
   def f64 loose=read_f(m,86)
   _centre(w,m)
   _spin(w,m,1.0)
   if !_whirl(w,m) { return }
   def f64 ox=read_f(m,36),oy=read_f(m,37),oz=read_f(m,38)
   def f64 pivot=ox*nx+oy*ny+oz*nz
   def f64 tx=ox-pivot*nx,ty=oy-pivot*ny,tz=oz-pivot*nz
   def f64 fast=sqrt(tx*tx+ty*ty+tz*tz)
   def f64 grip=1.0-exp(-14.0*high(near*(1.0-0.75*loose),poise)*dt)
   def f64 roll=1.0-exp(-(9.0*poise+6.0*near*high(0.0,fast-2.8-5.0*loose))*dt)
   _turn(w,m,pivot*grip*nx+roll*tx,pivot*grip*ny+roll*ty,pivot*grip*nz+roll*tz)
   def f64 bounce=read_f(m,21)*nx+read_f(m,22)*ny+read_f(m,23)*nz
   if near>0.3 && bounce>0.25 {
      def f64 k=(bounce-0.25)*(1.0-exp(-22.0*near*dt))
      for i in range(st.body_count(w)) {
         def int a=st.body(i+1)
         if read_f(w,a+6)<=0.0 { continue }
         write_f(w,a+3,read_f(w,a+3)-k*nx)
         write_f(w,a+4,read_f(w,a+4)-k*ny)
         write_f(w,a+5,read_f(w,a+5)-k*nz)
      }
   }
}

;; For the first moments the legs still fight for balance. Returns how much
;; of the weight they carry, 0 once the trunk leans too far or both shoes
;; are off the ground.
fn _poise(ptr w,ptr m,ptr tree,f64 age,int foot_l,int foot_r) f64 {
   ;; A running body takes more steps to go down than a standing one.
   def f64 pace=sqrt(read_f(m,21)*read_f(m,21)+read_f(m,23)*read_f(m,23))
   def f64 span=low(0.78,0.40+0.09*pace)
   if !tree || age>=span { return 0.0 }
   def ptr q=ptr_add(m,8*40)
   mut f64 hold=0.0
   for foot in [foot_l,foot_r] {
      if cast.sphere(q,tree,read_f(w,foot),read_f(w,foot+1),read_f(w,foot+2),0.0,-0.30,0.0,0.04) && cast.normal(q,1)>0.6 {
         hold=high(hold,low(1.0,1.6*(1.0-cast.fraction(q))))
      }
   }
   def f64 fade=1.0-age/span
   ;; Upright counts for all, 50 degrees off for nothing.
   hold*=low(1.0,high(0.0,(read_f(m,13)-0.64)/0.24))*low(1.0,1.7*fade)
   high(0.0,hold)
}

fn ground(ptr w,f64 dt) {
   "What the floor gives back: weight carried by the legs, and the drag of flesh. Call once after update."
   if !_mem || dt<=0.0 || read_f(_mem,85)<=0.0 { return }
   def ptr m=_mem
   def f64 near=read_f(m,80),nx=read_f(m,81),ny=read_f(m,82),nz=read_f(m,83),hold=read_f(m,84)
   if hold>0.0 {
      def f64 lift=-0.86*hold*read_f(w,8)*dt,brake=exp(-1.9*hold*dt)
      for i in range(st.body_count(w)) {
         def int a=st.body(i+1)
         if read_f(w,a+6)<=0.0 { continue }
         write_f(w,a+4,read_f(w,a+4)+lift)
         write_f(w,a+3,read_f(w,a+3)*brake)
         write_f(w,a+5,read_f(w,a+5)*brake)
      }
   }
   _flesh(w,m,dt,near,nx,ny,nz,hold)
   ;; The next tick must not read this as a blow.
   def int chest=skeleton.parent(w,skeleton.parent(w,ik.body(w,5)))
   if chest { _remember(w,chest) }
}

fn _centre(ptr w,ptr m) {
   mut f64 mass=0.0
   for i in range(18,27) { write_f(m,i,0.0) }
   for i in range(st.body_count(w)) {
      def int a=st.body(i+1)
      def f64 inv=read_f(w,a+6)
      if inv<=0.0 { continue }
      mass+=1.0/inv
      for k in range(6) { write_f(m,18+k,read_f(m,18+k)+read_f(w,a+k)/inv) }
   }
   if mass>0.0 {
      for k in range(6) { write_f(m,18+k,read_f(m,18+k)/mass) }
   }
}

;; Use mean kinetic energy per unit mass, not average velocity. Opposing
;; limb velocities can cancel even while the torso is still rolling.
fn settled(ptr w,f64 limit=0.60) bool {
   mut f64 mass=0.0,energy=0.0
   for i in range(st.body_count(w)) {
      def a=st.body(i+1)
      def f64 inv=read_f(w,a+6)
      if inv<=0.0 { continue }
      def f64 x=read_f(w,a+3),y=read_f(w,a+4),z=read_f(w,a+5)
      mass+=1.0/inv
      energy+=(x*x+y*y+z*z)/inv
      ;; The angular rates and principal inverse inertias share body axes.
      for k in range(3) {
         def f64 ii=read_f(w,a+27+k),rate=read_f(w,a+20+k)
         if ii>0.0 { energy+=rate*rate/ii }
      }
   }
   mass>0.0 && energy<limit*limit*mass
}

fn update(ptr w,f64 dt,ptr tree) bool {
   "Advance the reflexes and drive the joints. False when the body is limp."
   def int pelvis=ik.body(w,0),head=ik.body(w,5)
   def int foot_l=ik.body(w,3),foot_r=ik.body(w,4)
   def int hand_l=ik.body(w,1),hand_r=ik.body(w,2)
   if !pelvis || !head || !foot_l || !foot_r || !hand_l || !hand_r || dt<=0.0 { return false }
   if !_mem { _mem=malloc(8*96) memset(_mem,0,8*96) }
   if !_rag_trace_read { _rag_trace_read=true _rag_trace=cmn.env_truthy("NY_RAG_TRACE") }
   def ptr m=_mem
   def int shin_l=skeleton.parent(w,foot_l),shin_r=skeleton.parent(w,foot_r)
   def int thigh_l=skeleton.parent(w,shin_l),thigh_r=skeleton.parent(w,shin_r)
   def int arm_l=skeleton.parent(w,skeleton.parent(w,hand_l)),arm_r=skeleton.parent(w,skeleton.parent(w,hand_r))
   def int neck=skeleton.parent(w,head)
   def int chest=skeleton.parent(w,neck)
   if !thigh_l || !thigh_r || !arm_l || !arm_r || !chest || chest==pelvis { return false }
   if !_frame(w,m,0,42,pelvis,chest,thigh_l,thigh_r) || !_frame(w,m,9,0,pelvis,chest,thigh_l,thigh_r) { return false }
   write_f(m,85,0.0)
   _joints(w,m,thigh_l,shin_l,foot_l,thigh_r,shin_r,foot_r,arm_l,hand_l,arm_r,hand_r)
   _centre(w,m)
   def f64 vx=read_f(m,21),vy=read_f(m,22),vz=read_f(m,23)
   def f64 speed=sqrt(vx*vx+vy*vy+vz*vz)
   def f64 age=read_f(w,AGE)
   write_f(w,AGE,age+dt)
   def f64 poise=_poise(w,m,tree,age,foot_l,foot_r)
   ;; One side leads a fall: the side it drifts to, or a fixed pick when it
   ;; goes straight. Limbs that work out of step read as alive.
   if age<=0.0 {
      def f64 drift=vx*read_f(m,9)+vz*read_f(m,11)
      def f64 pick=sin(37.0*vx+91.0*vz+13.0*read_f(m,18)+7.0*read_f(m,20))
      write_f(w,LEAD,(drift>0.25 || drift<-0.25 ? drift : pick)>=0.0 ? 1.0 : -1.0)
      write_f(w,ROLL,0.0)
   }
   def f64 lead=read_f(w,LEAD)
   ;; A blow is a chest velocity change that gravity does not explain. The
   ;; body gives way at once and firms up again over a third of a second.
   def f64 gx=read_f(w,chest+3)-read_f(w,LAST)
   def f64 gy=read_f(w,chest+4)-read_f(w,LAST+1)-dt*read_f(w,8)
   def f64 gz=read_f(w,chest+5)-read_f(w,LAST+2)
   def f64 blow=age>0.0 ? sqrt(gx*gx+gy*gy+gz*gz) : 0.0
   mut f64 soft=read_f(w,SOFT)*exp(-6.0*dt)
   soft=high(soft,low(1.0,(blow-0.9)*0.4))
   write_f(w,SOFT,soft)
   ;; Quiet bodies keep a little tone, then rest so the solver can sleep.
   mut f64 calm=read_f(w,CALM)
   ;; Counter-rotating limbs can have zero net velocity. Keep reflexes
   ;; active until their mass-weighted motion has quieted too.
   def bool quiet=speed<0.55 && blow<0.6 && settled(w,0.70)
   calm=quiet ? calm+dt : high(0.0,calm-4.0*dt)
   write_f(w,CALM,calm)
   def f64 power=low(1.0,high(0.0,1.0-(calm-0.35)/1.3))
   write_f(w,TONE,power*(1.0-0.8*soft))
   ;; Sweep two chords of the ballistic arc. A rising body clears a low
   ;; edge, and glancing past a wall should leave the hands free to fall.
   def f64 ahead=0.45,half=0.5*ahead,gravity=read_f(w,8)
   def f64 dx=half*vx,dz=half*vz
   def ptr q=ptr_add(m,8*40)
   mut f64 near=0.0,nx=0.0,ny=1.0,nz=0.0
   mut f64 px=read_f(m,18),py=read_f(m,19),pz=read_f(m,20)
   if tree && power>0.0 {
      for seg in range(2) {
         def f64 dy=half*(vy+(float(seg)+0.5)*half*gravity)
         if cast.sphere(q,tree,px,py,pz,dx,dy,dz,0.08) {
            def f64 t=cast.fraction(q),time=(float(seg)+t)*half
            def f64 closing= -(vx*cast.normal(q,0)+(vy+gravity*time)*cast.normal(q,1)+vz*cast.normal(q,2))
            if closing>0.1 {
               near=low(1.0,1.5*(1.0-time/ahead))*low(1.0,closing/1.5)
               nx=cast.normal(q,0) ny=cast.normal(q,1) nz=cast.normal(q,2)
               px+=t*dx py+=t*dy pz+=t*dz
               break
            }
         }
         px+=dx py+=dy pz+=dz
      }
   }
   def f64 brace=(1.0-0.75*poise)*near*low(1.0,high(0.0,(speed-0.7)/1.1))
   ;; Too fast to stop on the hands: tuck and roll the speed out.
   def f64 pace=sqrt(vx*vx+vz*vz)
   def f64 roll=high(read_f(w,ROLL)*exp(-1.5*dt),brace*low(1.0,high(0.0,(pace-1.5)/1.3)))*low(1.0,pace/1.2)
   write_f(w,ROLL,roll)
   def f64 flail=(1.0-near)*low(1.0,high(0.0,(-vy-2.4)/2.2))
   def f64 rest=low(1.0,calm/0.5)
   write_f(w,PHASE,power<0.02 ? 0.0 : poise>0.25 ? 6.0 : soft>0.35 ? 4.0 : brace>0.35 ? 2.0 : flail>0.35 ? 3.0 : rest>0.5 ? 5.0 : 1.0)
   if power<0.02 { write_f(w,TONE,0.0) _remember(w,chest) return false }
   ;; Air barely slows a body. Lying down, friction inside the joints and
   ;; skin takes the last motion out so the solver can put it to sleep.
   def f64 drag=0.12+1.6*near*(1.0-brace)*(1.0-0.8*roll)+3.0*rest
   for i in range(st.body_count(w)) {
      def int a=st.body(i+1)
      if read_f(w,a+45)>0.0 { write_f(w,a+45,drag) }
   }
   def f64 firm=power*(1.0-0.8*soft)
   ;; Which way the front of the body faces relative to the surface: +1 when
   ;; falling on the face, -1 when falling on the back.
   def f64 facing=low(1.0,high(-1.0,-(nx*read_f(m,15)+ny*read_f(m,16)+nz*read_f(m,17))))
   ;; Face down, the trunk sinks flat instead of kneeling on.
   def f64 prone=low(1.0,calm/0.3)*high(0.0,facing)
   ;; On the back one knee stays up and a hand comes to rest on the belly.
   def f64 supine=low(1.0,calm/0.3)*high(0.0,-facing)
   def f64 beat=age*8.2
   ;; Reflexes take a moment: the trunk keeps its line before it folds.
   def f64 react=low(1.0,0.25+age/0.28)
   _spin(w,m,-1.0)
   ;; Trunk and head: curl forward on the way down, keep the skull off the
   ;; surface, chin to the chest when landing on the back.
   def f64 curl=(low(0.5,0.10+0.24*brace*react+0.12*rest)+0.55*roll)*(1.0-prone)*(1.0-0.7*supine)
   mut int at=chest
   mut int guard=0
   while at && at!=pelvis && guard<4 {
      _want(m,lead*(0.10*react+0.22*roll)*(1.0-rest),1.0,curl)
      _pull(w,m,skeleton.above(w,at),0.55,dt,3.4*firm+0.05,120.0*firm)
      at=skeleton.parent(w,at)
      guard+=1
   }
   ;; The head turns off the line of the fall, and to one side at rest.
   _want(m,-lead*(0.16*brace+0.30*rest),1.0,facing<0.2 ? 0.75*brace+0.2 : (0.15-0.45*brace)*(1.0-roll)+0.9*roll)
   _lean(m,nx,ny,nz,0.45*brace*(1.0-roll))
   _pull(w,m,skeleton.above(w,neck),0.7,dt,4.2*firm+0.05,70.0*firm)
   _pull(w,m,skeleton.above(w,head),0.7,dt,4.2*firm+0.05,70.0*firm)
   for k in range(2) {
      def bool left=k==0
      def f64 side=left ? 1.0 : -1.0
      def bool first=side*lead>0.0
      def int shoulder=left ? arm_l : arm_r
      def int hand=left ? hand_l : hand_r
      def int elbow=skeleton.parent(w,hand)
      ;; The arm on the landing side does most of the catching.
      def f64 rx=px-read_f(w,shoulder),ry=py-read_f(w,shoulder+1),rz=pz-read_f(w,shoulder+2)
      def f64 toward=side*((px-read_f(m,18))*read_f(m,9)+(pz-read_f(m,20))*read_f(m,11))
      def f64 reach=brace*react*low(1.0,high(0.45,(first ? 0.95 : 0.68)+2.5*toward))*(1.0-(first ? 0.45 : 0.75)*roll)
      def f64 swing=beat+(left ? 0.0 : 3.14159265)
      ;; At rest the arms lie a little out from the sides, shoulders down.
      ;; Face down, one hand comes up by the head and the other lies
      ;; straight along the body, as people settle.
      def f64 up_arm=first ? 0.9 : 0.32,up_y=first ? 0.12 : -0.92
      _want(m,side*((0.50+0.6*flail)*(1.0-prone)+up_arm*prone),(-0.78+flail*(0.9+0.55*sin(swing)))*(1.0-prone)+up_y*prone,(0.16+0.45*flail*cos(swing))*(1.0-prone))
      ;; Supine: one arm falls out to the side, the other lies on the body.
      if supine>0.0 { _want(m,side*(first ? 0.80 : 0.30)*supine+side*0.5*(1.0-supine),first ? -0.45 : -0.90,(first ? -0.05 : 0.22)*supine+0.16*(1.0-supine)) }
      ;; Rolling: the leading arm folds under, the other hugs the chest.
      if roll>0.05 { _want(m,side*(first ? 0.25 : 0.45),first ? 0.10 : -0.45,0.90) }
      if poise>0.01 {
         ;; Arms fly out for balance, a little out of step.
         _want(m,side*(0.85+0.15*sin(beat)),-0.30+0.45*sin(swing*0.9),0.35+0.45*cos(swing*0.9))
      }
      _lean(m,rx,ry,rz,reach)
      _pull(w,m,skeleton.above(w,elbow),0.8,dt,(3.4+1.6*reach)*firm+0.05,(45.0+30.0*reach)*firm)
      def f64 fore_side=first ? 0.25 : 0.12,fore_y=first ? 0.92 : -0.95
      _want(m,side*((0.18+0.55*flail)*(1.0-prone)+fore_side*prone),(-0.55+0.75*flail)*(1.0-prone)+fore_y*prone,(0.45+0.3*flail)*(1.0-prone))
      if supine>0.0 { _want(m,side*(first ? 0.55 : -0.75*supine+0.18*(1.0-supine)),first ? 0.35*supine-0.55*(1.0-supine) : -0.45,first ? 0.12 : 0.40) }
      if roll>0.05 { _want(m,-side*0.75,first ? 0.05 : 0.25,0.55) }
      _lean(m,rx+0.25*nx,ry+0.25*ny,rz+0.25*nz,0.85*reach)
      _pull(w,m,skeleton.above(w,hand),0.8,dt,(3.4+1.6*reach)*firm+0.05,(36.0+24.0*reach)*firm)
      ;; Legs: bicycle in the air, bend to take the landing, one drawn
      ;; further up than the other at rest so the body never lies like a doll.
      def int shin=left ? shin_l : shin_r
      def int foot=left ? foot_l : foot_r
      def f64 fold=first ? 1.0 : 0.0
      def f64 hip=0.30+brace*react*(0.24+0.42*fold)+roll*(1.05+0.25*fold)+flail*(0.45+0.62*sin(swing))+rest*(0.12+0.38*fold)*(1.0-prone)-0.27*prone+supine*(0.42*fold-0.22)+0.22*prone*fold
      def f64 knee=0.45+brace*react*(0.38+0.36*fold)+roll*(1.15+0.30*fold)+flail*(0.60+0.50*cos(swing))+rest*(0.15+0.45*fold)*(1.0-prone)-0.36*prone+supine*(0.95*fold-0.30)+0.45*prone*fold
      _want(m,side*(0.10+0.08*flail+0.22*prone*fold+0.14*supine*(1.0-fold)),-cos(hip),sin(hip))
      if poise>0.01 { _stumble(w,m,left ? thigh_l : thigh_r,shin,age,left,poise,false) }
      _pull(w,m,skeleton.above(w,shin),0.8+0.2*poise,dt,(3.0+2.4*poise*react)*firm+0.05,(110.0+170.0*poise*react)*firm)
      _want(m,side*0.06,-cos(hip-knee),sin(hip-knee))
      if poise>0.01 { _stumble(w,m,left ? thigh_l : thigh_r,shin,age,left,poise,true) }
      _pull(w,m,skeleton.above(w,foot),0.8+0.2*poise,dt,(3.0+2.4*poise*react)*firm+0.05,(80.0+150.0*poise*react)*firm)
   }
   _spin(w,m,1.0)
   _unspin(w,m)
   write_f(m,80,near) write_f(m,81,nx) write_f(m,82,ny) write_f(m,83,nz) write_f(m,84,poise) write_f(m,85,1.0) write_f(m,86,roll)
   _remember(w,chest)
   true
}

;; Quick catching steps. The swing shoe goes where the centre of mass will be;
;; the other leg carries, its knee giving way as balance runs out.
fn _stumble(ptr w,ptr m,int thigh,int shin,f64 age,bool left,f64 poise,bool lower) {
   def f64 vx=read_f(m,21),vz=read_f(m,23)
   def f64 cycle=age*2.7+(((read_f(m,9)*vx+read_f(m,11)*vz)>=0.0)==left ? 0.0 : 0.5)
   def f64 at=cycle-float(int(cycle))
   def bool swing=at<0.5
   def f64 lift=swing ? sin(6.28318530718*at) : 0.0
   def f64 side=left ? 0.09 : -0.09
   def f64 reach=swing ? 0.27 : 0.27-0.5*(at-0.5)
   def f64 tx=read_f(m,18)+reach*vx+side*read_f(m,9),tz=read_f(m,20)+reach*vz+side*read_f(m,11)
   def f64 fall=1.0-poise
   def f64 l1=0.42,l2=0.42
   mut f64 dx=tx-read_f(w,thigh),dy=-0.80+0.22*fall+0.20*lift,dz=tz-read_f(w,thigh+2)
   ;; Two-bone reach with the knee toward the front of the pelvis.
   def f64 d=high(0.3,low(0.83,sqrt(dx*dx+dy*dy+dz*dz)))
   def f64 n=1.0/high(0.05,sqrt(dx*dx+dy*dy+dz*dz))
   dx*=n dy*=n dz*=n
   def f64 along=0.5*d
   def f64 out=sqrt(high(0.0,l1*l1-along*along))
   mut f64 fx=read_f(m,15),fy=read_f(m,16),fz=read_f(m,17)
   def f64 dot=fx*dx+fy*dy+fz*dz
   fx-=dot*dx fy-=dot*dy fz-=dot*dz
   def f64 k=(lower ? -out : out)/high(0.1,sqrt(fx*fx+fy*fy+fz*fz))
   _lean(m,along*dx+k*fx,along*dy+k*fy,along*dz+k*fz,low(1.0,1.5*poise))
}

fn _remember(ptr w,int chest) {
   ;; Gravity and contacts act in the coming step; compare against this.
   for i in range(3) { write_f(w,LAST+i,read_f(w,chest+3+i)) }
}

fn contain(ptr w,ptr tree) {
   "Call after a solver step. A joint can drag a small link through a thin floor; put it back on the side it came from."
   if !tree { return }
   if !_mem { _mem=malloc(8*96) memset(_mem,0,8*96) }
   def ptr q=ptr_add(_mem,8*40)
   for i in range(st.body_count(w)) {
      def int a=st.body(i+1)
      if read_f(w,a+6)<=0.0 { continue }
      def f64 x=read_f(w,a+17),y=read_f(w,a+18),z=read_f(w,a+19)
      def f64 dx=read_f(w,a)-x,dy=read_f(w,a+1)-y,dz=read_f(w,a+2)-z
      if dx*dx+dy*dy+dz*dz<1e-8 || !cast.ray(q,tree,x,y,z,dx,dy,dz) { continue }
      def f64 t=cast.fraction(q),nx=cast.normal(q,0),ny=cast.normal(q,1),nz=cast.normal(q,2)
      if dx*nx+dy*ny+dz*nz>=0.0 { continue }
      write_f(w,a,x+t*dx+0.03*nx)
      write_f(w,a+1,y+t*dy+0.03*ny)
      write_f(w,a+2,z+t*dz+0.03*nz)
      def f64 v=read_f(w,a+3)*nx+read_f(w,a+4)*ny+read_f(w,a+5)*nz
      if v<0.0 {
         write_f(w,a+3,read_f(w,a+3)-v*nx)
         write_f(w,a+4,read_f(w,a+4)-v*ny)
         write_f(w,a+5,read_f(w,a+5)-v*nz)
      }
   }
   ;; A hard landing can press a whole leg through in one step. Walk down
   ;; each bone: a joint is behind a surface when the bone enters it and the
   ;; same surface also lies between the joint and the air above it.
   for i in range(st.joint_count(w)) {
      def int j=st.joint(w,i)
      def int a=st.resolve(w,int(read_f(w,j))),b=st.resolve(w,int(read_f(w,j+1)))
      if !a || !b || read_f(w,b+6)<=0.0 { continue }
      def f64 dx=read_f(w,b)-read_f(w,a),dy=read_f(w,b+1)-read_f(w,a+1),dz=read_f(w,b+2)-read_f(w,a+2)
      if !cast.ray(q,tree,read_f(w,a),read_f(w,a+1),read_f(w,a+2),dx,dy,dz) { continue }
      def f64 t=1.0-cast.fraction(q),nx=cast.normal(q,0),ny=cast.normal(q,1),nz=cast.normal(q,2)
      def f64 deep=0.03-t*(dx*nx+dy*ny+dz*nz)
      if deep<=0.03 { continue }
      if !cast.ray(q,tree,read_f(w,b)+nx*deep,read_f(w,b+1)+ny*deep,read_f(w,b+2)+nz*deep,-nx*deep,-ny*deep,-nz*deep) { continue }
      write_f(w,b,read_f(w,b)+nx*deep)
      write_f(w,b+1,read_f(w,b+1)+ny*deep)
      write_f(w,b+2,read_f(w,b+2)+nz*deep)
      def f64 v=read_f(w,b+3)*nx+read_f(w,b+4)*ny+read_f(w,b+5)*nz
      if v<0.0 {
         write_f(w,b+3,read_f(w,b+3)-v*nx)
         write_f(w,b+4,read_f(w,b+4)-v*ny)
         write_f(w,b+5,read_f(w,b+5)-v*nz)
      }
   }
}
