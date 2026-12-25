;; Translation-invariant PD for a skeleton of point masses. Apply once
;; before each fixed solver step, never inside the position iterations.
module core.math.physics.muscles(drive,follow)
use core
use core.math (sqrt)
use core.math.physics.storage as st
use core.math.physics.ik as ik
use core.math.physics.trace as cast
use core.math.physics.bvh (read_f,write_f,low,high)

;; target is a parent-to-child vector in world axes, in metres. Return
;; impulse magnitude (N s). Equal and opposite impulses preserve momentum.
fn drive(ptr w,int index,f64 tx,f64 ty,f64 tz,f64 dt,f64 hz,f64 damping,f64 max_force) f64 {
   if index<0 || index>=st.joint_count(w) || dt<=0.0 || hz<=0.0 || max_force<=0.0 { return 0.0 }
   def j=st.joint(w,index)
   def a=st.resolve(w,int(read_f(w,j)))
   def b=st.resolve(w,int(read_f(w,j+1)))
   if !a || !b { return 0.0 }
   def ia=read_f(w,a+6),ib=read_f(w,b+6)
   def length=sqrt(tx*tx+ty*ty+tz*tz)
   if ia+ib<=0.0 || length<1e-8 || read_f(w,j+4)<1e-8 { return 0.0 }
   def scale=read_f(w,j+4)/length
   def omega=6.28318530718*hz
   def k=omega*omega
   ;; Backward Euler evaluates spring and damper at the end of the tick.
   def c=2.0*high(0.0,damping)*omega+k*dt
   def gain=dt/((ia+ib)*(1.0+c*dt))
   def x=k*(tx*scale-read_f(w,b)+read_f(w,a))-c*(read_f(w,b+3)-read_f(w,a+3))
   def y=k*(ty*scale-read_f(w,b+1)+read_f(w,a+1))-c*(read_f(w,b+4)-read_f(w,a+4))
   def z=k*(tz*scale-read_f(w,b+2)+read_f(w,a+2))-c*(read_f(w,b+5)-read_f(w,a+5))
   def norm=sqrt(x*x+y*y+z*z)
   if norm<1e-8 { return 0.0 }
   def impulse=low(gain,max_force*dt/norm)
   if ia>0.0 {
      st.wake(w,a)
      write_f(w,a+3,read_f(w,a+3)-ia*x*impulse)
      write_f(w,a+4,read_f(w,a+4)-ia*y*impulse)
      write_f(w,a+5,read_f(w,a+5)-ia*z*impulse)
   }
   if ib>0.0 {
      st.wake(w,b)
      write_f(w,b+3,read_f(w,b+3)+ib*x*impulse)
      write_f(w,b+4,read_f(w,b+4)+ib*y*impulse)
      write_f(w,b+5,read_f(w,b+5)+ib*z*impulse)
   }
   norm*impulse
}

;; Optional glTF world matrices keyed by node id. With no fresh animation
;; use the last animated bind offsets captured at the handoff to physics.
fn follow(ptr w,f64 dt,f64 weight,dict matrices={},dict tuning={},ptr tree=0) {
   if weight<=0.0 { return }
   def strength=low(1.0,weight)
   ;; In a falling humanoid, predict where the centre of mass will
   ;; leave the feet. Only reach if the sweep finds a supporting surface.
   mut f64 brace=0.0,dx=0.0,dy=0.0,dz=0.0
   if tree {
      def pelvis=ik.body(w,0),left=ik.body(w,3),right=ik.body(w,4)
      if pelvis && left && right {
         def com=ik.centre_of_mass(w)
         dx=low(0.55,high(-0.55,float(com[0])-0.5*(read_f(w,left)+read_f(w,right))+0.16*read_f(w,pelvis+3)))
         dz=low(0.55,high(-0.55,float(com[2])-0.5*(read_f(w,left+2)+read_f(w,right+2))+0.16*read_f(w,pelvis+5)))
         dy=low(-0.35,high(-1.1,0.18*read_f(w,pelvis+4)-0.3))
         def q=st.scratch(w)
         if cast.sphere(q,tree,com[0],com[1],com[2],dx,dy,dz,0.1) {
            brace=low(1.0,1.6*(1.0-cast.fraction(q)))
            dx-=0.26*cast.normal(q,0)
            dy-=0.26*cast.normal(q,1)
            dz-=0.26*cast.normal(q,2)
         }
      }
   }
   for i in range(st.joint_count(w)) {
      def j=st.joint(w,i)
      def role=int(read_f(w,j+21))
      if role==0 { continue }
      mut x,y,z=read_f(w,j+5),read_f(w,j+6),read_f(w,j+7)
      if matrices.len>0 {
         def a=st.resolve(w,int(read_f(w,j)))
         def b=st.resolve(w,int(read_f(w,j+1)))
         if !a || !b { continue }
         def p=matrices.get(int(read_f(w,a+41)),[])
         def q=matrices.get(int(read_f(w,b+41)),[])
         if p.len<16 || q.len<16 { continue }
         x=float(q[12])-float(p[12])
         y=float(q[13])-float(p[13])
         z=float(q[14])-float(p[14])
      }
      def arm=role==2 || role==3
      if arm && brace>0.0 {
         def scale=brace*read_f(w,j+4)/high(0.001,sqrt(dx*dx+dy*dy+dz*dz))
         x=x*(1.0-brace)+dx*scale
         y=y*(1.0-brace)+dy*scale
         z=z*(1.0-brace)+dz*scale
      }
      def config=tuning.get(role,[])
      def hz=float(config.get(0,arm ? 3.8 : 2.6))
      def damping=float(config.get(1,0.95))
      def force=float(config.get(2,arm ? 55.0 : 95.0))
      _=drive(w,i,x,y,z,dt,hz*strength,damping,force*strength)
   }
}
