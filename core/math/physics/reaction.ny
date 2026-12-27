;; Reactive pose targets for an articulated particle rig. The controller reads
;; actual body motion once per fixed tick. State is part of the world snapshot.
module core.math.physics.reaction(update,effort,chest,enable,states,mode,override,tether,push)
use core
use core.math (sqrt)
use core.math.physics.storage as st
use core.math.physics.ik as ik
use core.math.physics.bvh (read_f,write_f,low,high)

;; Joint slots 21..29 are reserved for the limb role, mode, response,
;; normalized target offset and previous torso velocity. Zero denotes a
;; regular joint so a ragdoll never changes independent scene constraints.
fn chest(ptr w) int {
   mut i=0
   while i<st.joint_count(w) {
      def j=st.joint(w,i)
      if read_f(w,j+21)==4.0 { return int(read_f(w,j)) }
      i+=1
   }
   0
}

fn effort(ptr w) f64 {
   mut i=0
   while i<st.joint_count(w) {
      def j=st.joint(w,i)
      if read_f(w,j+21)==4.0 { return read_f(w,j+23) }
      i+=1
   }
   0.0
}

;; Stored in the world header so rewinding also restores controller timers.
mut list states=["Balance","Stumble","Step recovery","Brace","Catch fall","Grab","Flail","Fall","Get up"]

fn mode(ptr w) int { int(read_f(w,56)) }

fn override(ptr w,int index) bool {
   if index< -1 || index>=states.len { return false }
   write_f(w,58,float(index+1))
   true
}

fn tether(ptr w,bool on) bool {
   def a=ik.body(w,1)
   if !a { return false }
   write_f(w,59,on ? 1.0 : 0.0)
   if on {
      st.wake(w,a)
      write_f(w,60,read_f(w,a)) write_f(w,61,read_f(w,a+1)) write_f(w,62,read_f(w,a+2))
   }
   true
}

fn push(ptr w,f64 x,f64 y,f64 z) bool {
   "Apply a uniform velocity change to the rig without driving unrelated bodies."
   if !chest(w) { return false }
   mut a=st.body(1)
   while a<=st.body(st.body_count(w)) {
      if read_f(w,a+45)>0.0 {
         st.wake(w,a)
         write_f(w,a+3,read_f(w,a+3)+x)
         write_f(w,a+4,read_f(w,a+4)+y)
         write_f(w,a+5,read_f(w,a+5)+z)
      }
      a+=st.BODY
   }
   true
}

fn _state(ptr w,int torso,f64 speed,f64 vy,f64 impact) int {
   def last=mode(w)
   def dt=read_f(w,4)
   def age=read_f(w,57)+dt
   def grip=ik.body(w,1)
   def foot=ik.body(w,3)
   def low_pose=foot>0 && read_f(w,torso+1)-read_f(w,foot+1)<0.48
   mut state=0
   if read_f(w,58)>0.0 { state=int(read_f(w,58))-1 }
   elif read_f(w,59)>0.0 && grip { state=5 }
   ;; Hold a fall through deceleration. A landing velocity spike is not a
   ;; second push. Keep recovery latched while the legs regain support.
   elif vy< -4.5 { state=7 }
   elif last==7 && vy< -0.5 { state=7 }
   elif vy< -2.0 { state=speed>2.0 ? 6 : 4 }
   elif last==4 || last==6 || last==7 { state=vy< -0.5 ? last : 8 }
   elif last==8 && age<0.55 { state=8 }
   elif low_pose { state=(speed<0.7 && vy> -0.5) ? 8 : 7 }
   elif impact>1.1 || (last==3 && age<0.12) { state=3 }
   ;; The recovery step itself accelerates the chest. Require a stronger
   ;; disturbance to interrupt it than to start a stumble from balance.
   elif last==2 && age<0.38 && speed<1.6 { state=2 }
   elif speed>0.85 || (last==1 && age<0.1) { state=1 }
   elif last==1 || last==3 { state=2 }
   write_f(w,56,float(state)) write_f(w,57,state==last ? age : 0.0)
   if state==5 && grip && read_f(w,59)>0.0 {
      mut i=0
      while i<3 {
         def v=read_f(w,grip+3+i)
         def accel=130.0*(read_f(w,60+i)-read_f(w,grip+i))-18.0*v
         write_f(w,grip+3+i,v+dt*low(65.0,high(-65.0,accel)))
         i+=1
      }
   }
   if state==8 {
      ;; Remove excess upward momentum from the whole chain as the legs
      ;; straighten. Preserve relative velocities instead of pinning a bone.
      if vy>0.55 { _ = push(w,0.0,(0.55-vy)*low(1.0,dt*24.0),0.0) }
      elif low_pose { write_f(w,torso+4,vy+dt*18.0) }
   }
   state
}

fn enable(ptr w,bool on) bool {
   if on && !chest(w) { return false }
   write_f(w,56,0.0) write_f(w,57,0.0) write_f(w,58,0.0) write_f(w,59,0.0)
   write_f(w,54,0.0)
   mut i=0
   while i<st.joint_count(w) {
      def j=st.joint(w,i)
      if read_f(w,j+21)>0.0 {
         write_f(w,j+22,on ? 1.0 : 0.0)
         write_f(w,j+23,0.0)
         write_f(w,j+27,0.0) write_f(w,j+28,0.0) write_f(w,j+29,0.0)
         write_f(w,j+19,0.0)
         def a=st.resolve(w,int(read_f(w,j)))
         def b=st.resolve(w,int(read_f(w,j+1)))
         if a { st.wake(w,a) }
         if b { st.wake(w,b) }
      }
      i+=1
   }
   true
}

fn update(ptr w) {
   def count=st.joint_count(w)
   mut i,source=0,0
   while i<count {
      def j=st.joint(w,i)
      if read_f(w,j+21)==4.0 {
         if read_f(w,j+22)==0.0 { return }
         source=j
         break
      }
      i+=1
   }
   if !source { return }
   def torso=st.resolve(w,int(read_f(w,source)))
   if !torso { return }
   ;; The chest receives the initial blow. Once braced, steer from
   ;; whole-body momentum so the swinging arms cannot trigger a new hit
   ;; on every correction. A sharp downward blow still starts a fall.
   mut f64 vx=read_f(w,torso+3),vy=read_f(w,torso+4),vz=read_f(w,torso+5)
   if (mode(w)!=0 || read_f(w,source+23)>0.02) && vy> -2.0 {
      mut f64 x=0.0,y=0.0,z=0.0,mass=0.0
      mut int a=st.body(1)
      while a<=st.body(st.body_count(w)) {
         if read_f(w,a+45)>0.0 && read_f(w,a+6)>0.0 {
            def f64 m=1.0/read_f(w,a+6)
            x+=m*read_f(w,a+3) y+=m*read_f(w,a+4) z+=m*read_f(w,a+5)
            mass+=m
         }
         a+=st.BODY
      }
      if mass>0.0 { vx=x/mass vy=y/mass vz=z/mass }
   }
   def dx,dy,dz=vx-read_f(w,source+27),vy-read_f(w,source+28),vz-read_f(w,source+29)
   write_f(w,source+27,vx) write_f(w,source+28,vy) write_f(w,source+29,vz)
   def speed=sqrt(vx*vx+vz*vz)
   def impact=sqrt(dx*dx+dy*dy+dz*dz)
   def state=_state(w,torso,speed,vy,impact)
   def floor=state==4 || state==6 || state==7 ? 0.95 : state==3 ? 0.8 : state==1 ? 0.45 : 0.0
   def demand=high(floor,low(1.0,high(0.0,high(impact,high(speed,-vy))-0.6)*0.45))
   def previous=read_f(w,source+23)
   def rate=demand>previous ? 30.0 : 4.0
   def amount=previous+(demand-previous)*low(1.0,rate*read_f(w,4))
   def reach=amount/high(1.0,speed)
   i=0
   while i<count {
      def j=st.joint(w,i)
      def role=read_f(w,j+21)
      if role>0.0 && read_f(w,j+22)>0.0 {
         def length=read_f(w,j+4)
         mut x,y,z=read_f(w,j+5),read_f(w,j+6),read_f(w,j+7)
         if role==2.0 {
            ;; Extend the upper arms along the direction of travel.
            x+=length*vx*reach*0.52
            y+=length*amount*0.72
            z+=length*(0.62*amount+0.58*vz*reach)
         } elif role==3.0 {
            ;; Fold the forearm toward the face around the hinge.
            y+=length*amount*0.72
            z+=length*amount*0.60
         } elif role==5.0 {
            ;; Soften the knees under the falling torso.
            z+=length*amount*0.32
         }
         if role==2.0 && state==4 { y-=length*0.94 z+=length*0.48 }
         if role==2.0 && state==6 { x+=x<0.0 ? -length : length y+=length*0.35 }
         if role==2.0 && state==5 { y+=length*0.6 }
         if role==5.0 && state==2 {
            def side=read_f(w,st.resolve(w,int(read_f(w,j+1)))+42)<0.0 ? -1.0 : 1.0
            z+=side*length*0.28
         }
         def scale=length/high(1e-10,sqrt(x*x+y*y+z*z))
         write_f(w,j+24,x*scale) write_f(w,j+25,y*scale) write_f(w,j+26,z*scale)
         write_f(w,j+23,amount)
         def strength=role==2.0 || role==3.0 ? 0.10+0.12*amount : 0.15-0.09*amount
         write_f(w,j+19,state==7 ? 0.025 : state==8 ? low(0.15,0.035+0.5*read_f(w,57)) : strength)
      }
      i+=1
   }
}
