;; One humanoid controller per world. Persistent effector handles (24..29),
;; xyz and weight (30..53), motor gain and grounding (54..55) travel with
;; snapshots and replays. The candidate pose lives after the query buffer.
module core.math.physics.ik(centre_of_mass,balance,spine,bind,body,target,enable,solve,ground,stiffness,labels,look_at,update_look,look_axis)
use core
use core.math (sqrt)
use core.math.physics.trig (angle_sin,angle_cos)
use core.math.physics.storage as st
use core.math.physics.trace as cast
use core.math.physics.broadphase as db
use core.math.physics.convex as convex
use core.math.physics.sdf as sdf
use core.math.physics.joints as constraints
use core.math.physics.bvh (read_f,write_f,low,high)

mut list labels=["Pelvis","Left hand","Right hand","Left foot","Right foot","Head"]

fn bind(ptr w,str name,int handle) {
   def slot=name=="hips" ? 0 : name=="hand.l" ? 1 : name=="hand.r" ? 2 :
   name=="foot.l" ? 3 : name=="foot.r" ? 4 : name=="head" ? 5 : -1
   if slot<0 { return }
   def a=st.resolve(w,handle)
   if !a { return }
   write_f(w,24+slot,float(handle))
   if slot==5 { _ = look_at(w,read_f(w,a),read_f(w,a+1),read_f(w,a+2)+1.0,0.0) }
   def j=30+slot*4
   write_f(w,j,read_f(w,a)) write_f(w,j+1,read_f(w,a+1)) write_f(w,j+2,read_f(w,a+2))
}

fn body(ptr w,int slot) int {
   if slot<0 || slot>5 { return 0 }
   st.resolve(w,int(read_f(w,24+slot)))
}

fn target(ptr w,int slot,f64 x,f64 y,f64 z,f64 weight) bool {
   def a=body(w,slot)
   if !a || !(weight>=0.0 && weight<=1.0) { return false }
   def j=30+slot*4
   write_f(w,j,x) write_f(w,j+1,y) write_f(w,j+2,z) write_f(w,j+3,weight)
   st.wake(w,a)
   true
}

fn look_axis(ptr w,int axis) f64 {
   "World xyz, weight, yaw and elevation in radians."
   axis>=0 && axis<6 ? read_f(w,64+axis) : 0.0
}

fn update_look(ptr w) {
   ;; The museum rig faces +Z, with +Y up. The positional head effector
   ;; remains independent. A vertical target has no preferred yaw.
   def weight=read_f(w,67)
   def a=body(w,5)
   mut yaw,pitch=0.0,0.0
   if a && weight>0.0 {
      def x,y,z=read_f(w,64)-read_f(w,a),read_f(w,65)-read_f(w,a+1),read_f(w,66)-read_f(w,a+2)
      def plane=x*x+z*z
      if plane+y*y>1e-14 {
         if plane>1e-14 { yaw=constraints._hinge_angle(x,z) }
         pitch=constraints._hinge_angle(y,sqrt(plane))
      }
   }
   ;; 70 degrees side to side, 35 degrees up or down.
   write_f(w,68,weight*low(1.221730476396,high(-1.221730476396,yaw)))
   write_f(w,69,weight*low(0.610865238198,high(-0.610865238198,pitch)))
}

fn look_at(ptr w,f64 x,f64 y,f64 z,f64 weight) bool {
   "Set a world-space gaze target without moving the head or waking the rig."
   if !w || !body(w,5) || !(weight>=0.0 && weight<=1.0) { return false }
   if !(x*x+y*y+z*z<1e30) { return false }
   write_f(w,64,x) write_f(w,65,y) write_f(w,66,z) write_f(w,67,weight)
   update_look(w)
   true
}

fn stiffness(ptr w,int index,f64 value) bool {
   if index<0 || index>=st.joint_count(w) || value<0.0 || value>1.0 { return false }
   write_f(w,st.joint(w,index)+30,value)
   true
}

fn enable(ptr w,f64 gain,f64 grounding=1.0) bool {
   if !body(w,0) || gain<0.0 || gain>1.0 { return false }
   write_f(w,54,gain) write_f(w,55,low(1.0,high(0.0,grounding)))
   mut i=0
   while i<st.joint_count(w) {
      def j=st.joint(w,i)
      if read_f(w,j+21)>0.0 {
         write_f(w,j+22,gain>0.0 ? 2.0 : 0.0)
         write_f(w,j+19,0.0)
         def a=st.resolve(w,int(read_f(w,j+1)))
         if a { st.wake(w,a) }
      }
      i+=1
   }
   true
}

fn _reach(f64 start,f64 goal,f64 weight) f64 {
   mut v=start
   mut n=0
   while n<6 && weight>0.0 {
      v+=weight*low(0.18,high(-0.18,goal-v))
      n+=1
   }
   v
}

fn _field_ground(ptr w,int b,ptr q,f64 x,f64 y,f64 z,f64 radius,f64 floor_y) f64 {
   ;; Trace the world-space foot sphere in the platform's local field.
   ;; The trilinear grid can have gradient length up to sqrt(3).
   def grid=st.shape(w,b)
   convex.rotate(w,b,q,0,x-read_f(w,b),y-read_f(w,b+1),z-read_f(w,b+2),true)
   def ox,oy,oz=read_f(q,0),read_f(q,1),read_f(q,2)
   convex.rotate(w,b,q,0,0.0,1.0,0.0,true)
   def ux,uy,uz=read_f(q,0),read_f(q,1),read_f(q,2)
   mut t=0.0
   mut i=0
   while i<64 && y-t>floor_y {
      def px,py,pz=ox-ux*t,oy-uy*t,oz-uz*t
      def gap=sdf.sample(grid,px,py,pz)-radius
      if gap<=0.00005 {
         if gap< -0.00005 || !sdf.gradient(grid,q,px,py,pz) { return floor_y }
         def normal=ux*read_f(q,0)+uy*read_f(q,1)+uz*read_f(q,2)
         return normal>0.62 ? y-t : floor_y
      }
      t+=0.5*gap
      i+=1
   }
   floor_y
}

fn ground(ptr w,int slot,bool at_target=false) f64 {
   def a=body(w,slot)
   if !a { return 0.0 }
   def y=read_f(w,a+1)
   def tree=st.geometry(w)
   def q=st.scratch(w)
   mut x,z=read_f(w,a),read_f(w,a+2)
   if at_target {
      ;; Project the same bounded horizontal reach used by the six IK passes.
      ;; A foot moving over a riser needs support at the destination tread.
      def j=30+slot*4
      def weight=read_f(w,j+3)
      x=_reach(x,read_f(w,j),weight)
      z=_reach(z,read_f(w,j+2),weight)
   }
   def radius=read_f(w,a+7)
   mut best=y-0.46
   if tree && cast.sphere(q,tree,x,y+0.32,z,0.0,-0.78,0.0,radius) &&
   !cast.start_solid(q) && cast.normal(q,1)>0.62 { best=y+0.32-0.78*cast.fraction(q) }
   ;; Contacts refit the moving layer before the IK pass. Keep the highest
   ;; walkable support in the same interval as the static triangle sweep.
   def hits=st.results(w)
   def count=db.sweep(st.layer(w),q,hits,st.capacity(w),x,y+0.32,z,0.0,-0.78,0.0,radius,radius,radius)
   mut i=0
   while i<count {
      def b=st.body(int(read_f(hits,i)))
      i+=1
      if int(read_f(w,b+11))!=st.KINEMATIC || read_f(w,b+31)!=0.0 ||
      (int(read_f(w,a+34)) & int(read_f(w,b+35)))==0 ||
      (int(read_f(w,b+34)) & int(read_f(w,a+35)))==0 { continue }
      def kind=int(read_f(w,b+10))
      if kind==st.FIELD {
         best=_field_ground(w,b,q,x,y+0.32,z,radius,best)
         continue
      }
      if kind!=st.BOX { continue }
      ;; Solve the sphere against the platform's local +Y plane, then
      ;; reject contacts outside the face so an overhang cannot lift a foot.
      convex.rotate(w,b,q,0,0.0,1.0,0.0)
      def ny=read_f(q,1)
      if ny<=0.62 { continue }
      def dx,dz=x-read_f(w,b),z-read_f(w,b+2)
      def dy=(read_f(w,b+8)+radius-dx*read_f(q,0)-dz*read_f(q,2))/ny
      def top=read_f(w,b+1)+dy
      if top<=best || top>y+0.32 { continue }
      convex.rotate(w,b,q,0,dx,dy,dz,true)
      if read_f(q,0)>= -read_f(w,b+7) && read_f(q,0)<=read_f(w,b+7) &&
      read_f(q,2)>= -read_f(w,b+9) && read_f(q,2)<=read_f(w,b+9) { best=top }
   }
   best>y-0.46 ? best : y
}

fn _effector(ptr w,ptr pose,int slot,f64 floor_y) {
   def a=body(w,slot)
   if !a { return }
   def idx=30+4*slot
   def weight=read_f(w,idx+3)
   def int base=st.dense_body_index(a)*3
   mut axis=0
   while axis<3 {
      def old=read_f(pose,base+axis)
      mut v=old+weight*low(0.18,high(-0.18,read_f(w,idx+axis)-old))
      if (slot==3 || slot==4) && axis==1 { v+=(floor_y-v)*read_f(w,55) }
      write_f(pose,base+axis,v)
      axis+=1
   }
}

fn _link(ptr w,ptr pose,int j,bool inward,bool motor) {
   if read_f(w,j+21)==0.0 { return }
   def int a=st.resolve(w,int(read_f(w,j)))
   def int b=st.resolve(w,int(read_f(w,j+1)))
   if !a || !b { return }
   def int ia=st.dense_body_index(a)*3
   def int ib=st.dense_body_index(b)*3
   def f64 x=read_f(pose,ib)-read_f(pose,ia)
   def f64 y=read_f(pose,ib+1)-read_f(pose,ia+1)
   def f64 z=read_f(pose,ib+2)-read_f(pose,ia+2)
   def d=sqrt(x*x+y*y+z*z)
   def rest=read_f(w,j+4)
   if d<1e-10 || rest<1e-10 { return }
   def rx,ry,rz=read_f(w,j+5),read_f(w,j+6),read_f(w,j+7)
   def stiff=read_f(w,j+30)
   mut dx,dy,dz=x*rest/d,y*rest/d,z*rest/d
   if inward {
      ;; Let distal errors reach the pelvis without translating a whole tree.
      def pull=0.68*(1.0-stiff)
      write_f(pose,ia,read_f(pose,ia)+pull*(x-dx))
      write_f(pose,ia+1,read_f(pose,ia+1)+pull*(y-dy))
      write_f(pose,ia+2,read_f(pose,ia+2)+pull*(z-dz))
      return
   }
   dx+=(rx-dx)*stiff dy+=(ry-dy)*stiff dz+=(rz-dz)*stiff
   if int(read_f(w,j+2))==constraints.REVOLUTE {
      ;; Fold about the joint's own axis: across the body for knees and
      ;; hanging arms, upright for an elbow bound in a T-pose.
      def nx,ny,nz=read_f(w,j+8),read_f(w,j+9),read_f(w,j+10)
      def f64 on=nx*rx+ny*ry+nz*rz,off=nx*dx+ny*dy+nz*dz
      def f64 cx=ny*rz-nz*ry,cy=nz*rx-nx*rz,cz=nx*ry-ny*rx
      def theta=constraints._hinge_angle(cx*dx+cy*dy+cz*dz,rx*dx+ry*dy+rz*dz-on*off)
      def angle=low(read_f(w,j+12),high(read_f(w,j+11),theta))
      def s,c=angle_sin(angle),angle_cos(angle)
      dx=rx*c+cx*s+nx*on*(1.0-c) dy=ry*c+cy*s+ny*on*(1.0-c) dz=rz*c+cz*s+nz*on*(1.0-c)
   } else {
      def dot=(dx*rx+dy*ry+dz*rz)/(rest*rest)
      def limit=read_f(w,j+12)
      def c=angle_cos(limit)
      if dot<c {
         def tx,ty,tz=dx-rx*dot,dy-ry*dot,dz-rz*dot
         def s=rest*angle_sin(limit)/high(1e-10,sqrt(tx*tx+ty*ty+tz*tz))
         dx=rx*c+tx*s dy=ry*c+ty*s dz=rz*c+tz*s
      }
   }
   def scale=rest/high(1e-10,sqrt(dx*dx+dy*dy+dz*dz))
   dx*=scale dy*=scale dz*=scale
   write_f(pose,ib,read_f(pose,ia)+dx)
   write_f(pose,ib+1,read_f(pose,ia+1)+dy)
   write_f(pose,ib+2,read_f(pose,ia+2)+dz)
   if motor {
      write_f(w,j+19,read_f(w,54)*0.25)
      write_f(w,j+24,dx) write_f(w,j+25,dy) write_f(w,j+26,dz)
   }
}

fn centre_of_mass(ptr w) list {
   "Mass-weighted centre of the rig bodies as [x, y, z, mass]; mass is 0 when none move."
   def count=st.body_count(w)
   mut sx,sy,sz,sm=0.0,0.0,0.0,0.0
   mut i=1
   while i<=count {
      def a=st.body(i)
      def inv=read_f(w,a+6)
      if read_f(w,a+45)>0.0 && inv>0.0 {
         def m=1.0/inv
         sx+=m*read_f(w,a) sy+=m*read_f(w,a+1) sz+=m*read_f(w,a+2) sm+=m
      }
      i+=1
   }
   if sm<=0.0 { return [0.0,0.0,0.0,0.0] }
   [sx/sm,sy/sm,sz/sm,sm]
}

fn balance(ptr w,f64 gain) bool {
   "Pull the pelvis target so the centre of mass sits over the midpoint of the feet.
   `gain` is the fraction of the horizontal error corrected per call(0..1)."
   if !(gain>=0.0 && gain<=1.0) { return false }
   def lf,rf,pelvis=body(w,3),body(w,4),body(w,0)
   if !lf || !rf || !pelvis { return false }
   def c=centre_of_mass(w)
   if c[3]<=0.0 { return false }
   def mx=0.5*(read_f(w,lf)+read_f(w,rf))
   def mz=0.5*(read_f(w,lf+2)+read_f(w,rf+2))
   def weight=read_f(w,33)
   target(w,0,read_f(w,pelvis)+gain*(mx-c[0]),read_f(w,31),read_f(w,pelvis+2)+gain*(mz-c[2]),weight>0.0 ? weight : 1.0)
}

fn spine(ptr w,f64 gain) bool {
   "Pull the head target over the pelvis so the spine stands upright.
   `gain` is the fraction of the horizontal lean corrected per call(0..1)."
   if !(gain>=0.0 && gain<=1.0) { return false }
   def pelvis,head=body(w,0),body(w,5)
   if !pelvis || !head { return false }
   def weight=read_f(w,30+5*4+3)
   target(w,5,read_f(w,head)+gain*(read_f(w,pelvis)-read_f(w,head)),read_f(w,head+1),
      read_f(w,head+2)+gain*(read_f(w,pelvis+2)-read_f(w,head+2)),weight>0.0 ? weight : 1.0)
}

;; The last outward pass can displace an ankle several centimetres on
;; a bent leg. Intersect the knee's X-axis hinge circle with the sphere
;; about the hip. Leave the iterative solution for unreachable targets.
fn _plant(ptr w,ptr pose,int slot,f64 floor_y) {
   def int foot=body(w,slot)
   def int idx=30+slot*4
   if !foot || read_f(w,idx+3)<1.0 || read_f(w,55)<1.0 { return }
   mut int j=0,k=0
   mut int i=st.joint_count(w)
   while i>0 {
      i-=1
      def int row=st.joint(w,i)
      if !j && read_f(w,row+21)==5.0 && st.resolve(w,int(read_f(w,row+1)))==foot { j=row }
      elif j && read_f(w,row+1)==read_f(w,j) { k=row break }
   }
   if !j || !k || read_f(w,j+30)>0.0 || read_f(w,k+30)>0.0 { return }
   def int hip=st.resolve(w,int(read_f(w,k))),knee=st.resolve(w,int(read_f(w,j)))
   if !hip || !knee { return }
   def int a=3*st.dense_body_index(hip),b=3*st.dense_body_index(knee),c=3*st.dense_body_index(foot)
   def f64 tx=_reach(read_f(w,foot),read_f(w,idx),1.0),tz=_reach(read_f(w,foot+2),read_f(w,idx+2),1.0)
   def f64 rx=read_f(w,j+5),ry=read_f(w,j+6),rz=read_f(w,j+7)
   def f64 x=tx-read_f(pose,a)-rx,y=floor_y-read_f(pose,a+1),z=tz-read_f(pose,a+2)
   def f64 len=read_f(w,k+4),d=y*y+z*z
   if d<1e-12 { return }
   def f64 proj=0.5*(x*x+d+ry*ry+rz*rz-len*len)/d
   def f64 height=(ry*ry+rz*rz)/d-proj*proj
   if height<0.0 { return }
   def f64 bend=sqrt(height)
   ;; The imported shin bends towards negative Z, the ankle behind it.
   def f64 dy=proj*y+bend*z,dz=proj*z-bend*y
   def f64 angle=constraints._hinge_angle(ry*dz-rz*dy,ry*dy+rz*dz)
   if angle<read_f(w,j+11) || angle>read_f(w,j+12) { return }
   def f64 dot=x*read_f(w,k+5)+(y-dy)*read_f(w,k+6)+(z-dz)*read_f(w,k+7)
   if dot<len*len*angle_cos(read_f(w,k+12)) { return }
   write_f(pose,b,tx-rx) write_f(pose,b+1,floor_y-dy) write_f(pose,b+2,tz-dz)
   write_f(pose,c,tx) write_f(pose,c+1,floor_y) write_f(pose,c+2,tz)
   ;; Keep the motor targets and the toe links consistent on release.
   i=0
   while i<3 {
      write_f(w,k+24+i,read_f(pose,b+i)-read_f(pose,a+i))
      write_f(w,j+24+i,read_f(pose,c+i)-read_f(pose,b+i))
      i+=1
   }
   i=0
   while i<st.joint_count(w) {
      def int child=st.joint(w,i)
      if read_f(w,child)==read_f(w,j+1) { _link(w,pose,child,false,true) }
      i+=1
   }
}

fn solve(ptr w,bool kinematic=false) bool {
   if read_f(w,54)<=0.0 { return false }
   def pelvis=body(w,0)
   if !pelvis { return false }
   def pose=st.results(w)+8*st.capacity(w)
   def left,right=ground(w,3,true),ground(w,4,true)
   ;; Start the solve in the moving pelvis frame so translating the root
   ;; does not leave both feet one tread behind the target.
   def weight=read_f(w,33)
   def dx=_reach(read_f(w,pelvis+0),read_f(w,30),weight)-read_f(w,pelvis+0)
   def dy=_reach(read_f(w,pelvis+1),read_f(w,31),weight)-read_f(w,pelvis+1)
   def dz=_reach(read_f(w,pelvis+2),read_f(w,32),weight)-read_f(w,pelvis+2)
   def count=st.body_count(w)
   mut i=1
   while i<=count {
      def a=st.body(i)
      if read_f(w,a+45)>0.0 {
         write_f(pose,3*i,read_f(w,a)+dx) write_f(pose,3*i+1,read_f(w,a+1)+dy) write_f(pose,3*i+2,read_f(w,a+2)+dz)
      }
      i+=1
   }
   mut pass=0
   while pass<6 {
      i=1
      while i<=5 { _effector(w,pose,i,i==3 ? left : right) i+=1 }
      i=st.joint_count(w)
      while i>0 { i-=1 _link(w,pose,st.joint(w,i),true,false) }
      _effector(w,pose,0,0.0)
      while i<st.joint_count(w) { _link(w,pose,st.joint(w,i),false,pass==5) i+=1 }
      pass+=1
   }
   if kinematic { _plant(w,pose,3,left) _plant(w,pose,4,right) }
   i=1
   while i<=count {
      def a=st.body(i)
      if read_f(w,a+45)>0.0 {
         mut k=0
         while k<3 {
            def value=read_f(pose,3*i+k)
            if kinematic { write_f(w,a+k,value) write_f(w,a+3+k,0.0) }
            else {
               def speed=read_f(w,a+3+k)
               def pd=90.0*(value-read_f(w,a+k))-8.0*speed
               write_f(w,a+3+k,speed+read_f(w,4)*read_f(w,54)*low(18.0,high(-18.0,pd)))
            }
            k+=1
         }
      }
      i+=1
   }
   if kinematic && read_f(w,67)>0.0 { update_look(w) }
   true
}
