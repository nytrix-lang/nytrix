;; Fixed-clock temporal Gauss-Seidel. One narrowphase per tick, then
;; incremental centre separation, projected impulses and unbiased relaxation.
module core.math.physics.solver(step, impulse, checksum, worker, release_worker, jobs, debug_rows, debug_forces)
use core
use core.math (sqrt)
use core.os.thread (thread_spawn,thread_join)
use core.os.time (msleep)
use core.os.sys as sys
use core.os.atomic as atom
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.storage as arena
use core.math.physics.contacts as contacts
use core.math.physics.joints as constraints
use core.math.physics.reaction as reaction
use core.math.physics.ik as ik
use core.math.physics.trace as cast
use core.math.physics.broadphase as db

fn impulse(ptr w,int handle,f64 x,f64 y,f64 z) bool {
   def a=arena.resolve(w,handle)
   if !a || read_f(w,a+6)==0.0 { return false }
   arena.wake(w,a)
   def m=read_f(w,a+6)
   write_f(w,a+3,read_f(w,a+3)+m*x)
   write_f(w,a+4,read_f(w,a+4)+m*y)
   write_f(w,a+5,read_f(w,a+5)+m*z)
   true
}

fn _apply(ptr w,int a,int b,f64 x,f64 y,f64 z) {
   def ma,mb=read_f(w,a+6),read_f(w,b+6)
   if ma>0.0 {
      write_f(w,a+3,read_f(w,a+3)+x*ma)
      write_f(w,a+4,read_f(w,a+4)+y*ma)
      write_f(w,a+5,read_f(w,a+5)+z*ma)
   }
   if mb>0.0 {
      write_f(w,b+3,read_f(w,b+3)-x*mb)
      write_f(w,b+4,read_f(w,b+4)-y*mb)
      write_f(w,b+5,read_f(w,b+5)-z*mb)
   }
}

fn _spin_impulse(ptr w,int a,int row,f64 delta) {
   if read_f(w,a+6)==0.0 { return }
   write_f(w,a+20,read_f(w,a+20)+read_f(w,row+3)*delta)
   write_f(w,a+21,read_f(w,a+21)+read_f(w,row+4)*delta)
   write_f(w,a+22,read_f(w,a+22)+read_f(w,row+5)*delta)
}

fn _spin_speed(ptr w,int a,int row) f64 {
   read_f(w,a+20)*read_f(w,row)+read_f(w,a+21)*read_f(w,row+1)+read_f(w,a+22)*read_f(w,row+2)
}

;; Rolling contact for spheres. Other shapes carry friction torque through
;; the patch arm (_friction_arm) and the patch moment rows (_moment). A
;; ball's contact point lies one radius from its centre along the normal,
;; so friction there turns it: the tangential speed includes spin x arm and the
;; friction impulse spins it back. A sphere's inverse inertia is the same
;; about every axis (row +27), so no rotation into body axes is needed.
;; The normal runs from b toward a: a's arm is -n r_a, b's is +n r_b.
fn _ball_radius(ptr w,int a) f64 {
   ;; Rig spheres are particle proxies. Their orientation comes from
   ;; the links, so friction must not store energy as free ball spin.
   read_f(w,a+10)==1.0 && read_f(w,a+6)>0.0 && read_f(w,a+45)==0.0 ? read_f(w,a+7) : 0.0
}

fn _ball_spin(ptr w,int a,f64 r,f64 nx,f64 ny,f64 nz,f64 jx,f64 jy,f64 jz) {
   ;; d omega = I^-1 (arm x J) with arm = r n (r signed per side).
   if r==0.0 { return }
   def f64 k=read_f(w,a+27)*r
   write_f(w,a+20,read_f(w,a+20)+k*(ny*jz-nz*jy))
   write_f(w,a+21,read_f(w,a+21)+k*(nz*jx-nx*jz))
   write_f(w,a+22,read_f(w,a+22)+k*(nx*jy-ny*jx))
}

;; Rolling resistance, once a step from the warm pass: a torque of
;; ROLL_DRAG r N against the ball's spin, so a ball on the floor slows and
;; stops instead of rolling (or spinning tethered) for ever.
def f64 ROLL_DRAG=0.005

fn _ball_roll_drag(ptr w,int a,int other,f64 r,f64 normal) {
   if r==0.0 || normal<=0.0 { return }
   def f64 x,y,z=read_f(w,a+20),read_f(w,a+21),read_f(w,a+22)
   def f64 spin=sqrt(x*x+y*y+z*z)
   if spin<1e-12 { return }
   ;; A sampled field has finite surface resolution. Dissipate
   ;; low-speed spin on its facets without braking a fast roll.
   def f64 drag=read_f(w,other+10)==arena.FIELD ? ROLL_DRAG+0.015*high(0.0,1.0-spin*r) : ROLL_DRAG
   def f64 k=high(0.0,spin-read_f(w,a+27)*drag*r*normal)/spin
   write_f(w,a+20,x*k) write_f(w,a+21,y*k) write_f(w,a+22,z*k)
}

;; Friction torque for non-sphere contacts. Friction acts at the same
;; arm as the normal (the patch resultant), with a coupled tangent
;; mass (manifold _tangent_rows). Project the cached world impulse into
;; the same basis when applying the warm start.
fn _friction_spin(ptr w,int a,int b,int j,f64 fx,f64 fy,f64 fz) {
   def f64 t1x,t1y,t1z=read_f(w,j+46),read_f(w,j+47),read_f(w,j+48)
   def f64 nx,ny,nz=read_f(w,j+2),read_f(w,j+3),read_f(w,j+4)
   def f64 l1=fx*t1x+fy*t1y+fz*t1z
   def f64 l2=fx*(ny*t1z-nz*t1y)+fy*(nz*t1x-nx*t1z)+fz*(nx*t1y-ny*t1x)
   _spin_impulse(w,a,j+49,l1) _spin_impulse(w,b,j+55,-l1)
   _spin_impulse(w,a,j+61,l2) _spin_impulse(w,b,j+67,-l2)
}

;; The patch moment (manifold _tangent_rows): relative spin about t1 and
;; t2 driven to zero, each bounded by N times the patch reach across it,
;; and spin about n bounded by the patch's torsional friction.
fn _moment_apply(ptr w,int a,int b,int j,f64 d1,f64 d2) {
   _spin_impulse(w,a,j+72,d1) _spin_impulse(w,b,j+75,-d1)
   _spin_impulse(w,a,j+78,d2) _spin_impulse(w,b,j+81,-d2)
}

fn _moment(ptr w,int a,int b,int j,f64 normal,bool warm) {
   def f64 nx,ny,nz=read_f(w,j+2),read_f(w,j+3),read_f(w,j+4)
   def f64 t1x,t1y,t1z=read_f(w,j+46),read_f(w,j+47),read_f(w,j+48)
   def f64 t2x,t2y,t2z=ny*t1z-nz*t1y,nz*t1x-nx*t1z,nx*t1y-ny*t1x
   def f64 mx,my,mz=read_f(w,j+91),read_f(w,j+92),read_f(w,j+93)
   def f64 o1=read_f(w,j+87)>0.0 ? mx*t1x+my*t1y+mz*t1z : 0.0
   def f64 o2=read_f(w,j+88)>0.0 ? mx*t2x+my*t2y+mz*t2z : 0.0
   def f64 o3=read_f(w,j+100)>0.0 ? read_f(w,j+102) : 0.0
   if warm {
      ;; The new footprint can be smaller than last tick's. Apply and
      ;; accumulate exactly the same admissible moment, even on an edge.
      def f64 c1=read_f(w,j+89)*normal,c2=read_f(w,j+90)*normal
      def f64 c3=read_f(w,j+10)*read_f(w,j+101)*normal
      def f64 p=low(c1,high(-c1,o1)),q=low(c2,high(-c2,o2)),r=low(c3,high(-c3,o3))
      write_f(w,j+91,p*t1x+q*t2x) write_f(w,j+92,p*t1y+q*t2y) write_f(w,j+93,p*t1z+q*t2z)
      write_f(w,j+102,r)
      _moment_apply(w,a,b,j,p,q)
      _spin_impulse(w,a,j+91,r) _spin_impulse(w,b,j+94,-r)
      return
   }
   def f64 wx,wy,wz=read_f(w,a+20)-read_f(w,b+20),read_f(w,a+21)-read_f(w,b+21),read_f(w,a+22)-read_f(w,b+22)
   mut f64 l1,l2=0.0,0.0
   if read_f(w,j+87)>0.0 {
      def f64 cap=read_f(w,j+89)*normal
      l1=low(cap,high(-cap,o1-(wx*t1x+wy*t1y+wz*t1z)/read_f(w,j+87)))
   }
   if read_f(w,j+88)>0.0 {
      def f64 cap=read_f(w,j+90)*normal
      l2=low(cap,high(-cap,o2-(wx*t2x+wy*t2y+wz*t2z)/read_f(w,j+88)))
   }
   write_f(w,j+91,l1*t1x+l2*t2x) write_f(w,j+92,l1*t1y+l2*t2y) write_f(w,j+93,l1*t1z+l2*t2z)
   _moment_apply(w,a,b,j,l1-o1,l2-o2)
   if read_f(w,j+100)>0.0 {
      def f64 cap=read_f(w,j+10)*read_f(w,j+101)*normal
      def f64 l3=low(cap,high(-cap,o3-(wx*nx+wy*ny+wz*nz)/read_f(w,j+100)))
      write_f(w,j+102,l3)
      _spin_impulse(w,a,j+91,l3-o3) _spin_impulse(w,b,j+94,o3-l3)
   }
}

fn _friction_arm(ptr w,int a,int b,int j,f64 normal,f64 fx,f64 fy,f64 fz) {
   def f64 nx,ny,nz=read_f(w,j+2),read_f(w,j+3),read_f(w,j+4)
   def f64 t1x,t1y,t1z=read_f(w,j+46),read_f(w,j+47),read_f(w,j+48)
   def f64 t2x,t2y,t2z=ny*t1z-nz*t1y,nz*t1x-nx*t1z,nx*t1y-ny*t1x
   def f64 x,y,z=read_f(w,a+3)-read_f(w,b+3),read_f(w,a+4)-read_f(w,b+4),read_f(w,a+5)-read_f(w,b+5)
   def f64 s1=x*t1x+y*t1y+z*t1z+_spin_speed(w,a,j+49)-_spin_speed(w,b,j+55)
   def f64 s2=x*t2x+y*t2y+z*t2z+_spin_speed(w,a,j+61)-_spin_speed(w,b,j+67)
   def f64 o1=fx*t1x+fy*t1y+fz*t1z
   def f64 o2=fx*t2x+fy*t2y+fz*t2z
   def f64 cross=read_f(w,j+14)
   mut f64 l1=o1-(s1*read_f(w,j+73)+s2*cross)
   mut f64 l2=o2-(s1*cross+s2*read_f(w,j+74))
   def f64 length2=l1*l1+l2*l2
   def f64 limit=read_f(w,j+10)*normal
   if length2>limit*limit {
      def f64 k=0.8*limit/sqrt(length2)
      l1*=k l2*=k
   }
   def f64 u,v,t=l1*t1x+l2*t2x,l1*t1y+l2*t2y,l1*t1z+l2*t2z
   write_f(w,j+7,u) write_f(w,j+8,v) write_f(w,j+9,t)
   _apply(w,a,b,u-fx,v-fy,t-fz)
   def f64 d1,d2=l1-o1,l2-o2
   _spin_impulse(w,a,j+49,d1) _spin_impulse(w,b,j+55,-d1)
   _spin_impulse(w,a,j+61,d2) _spin_impulse(w,b,j+67,-d2)
}

fn _normal(ptr w,int j,f64 h,bool relax,f64 gap,f64 speed,f64 old,f64 mass) f64 {
   mut bias,soft=0.0,0.0
   if gap>0.0 { bias=gap/h }
   elif !relax {
      bias=high(-2.0,read_f(w,22)*low(gap+0.0002,0.0))
      soft=read_f(w,23)
   }
   if gap<0.001 && read_f(w,j+11)>0.0 { bias=low(bias,-read_f(w,j+11)) }
   return high(0.0,old-(1.0-soft)*(speed+bias)/mass-soft*old)
}

;; Most rows in a stack have an exact vertical normal. Solve only the
;; two horizontal slip components and the vertical separation. Retain
;; the same bias, restitution and circular Coulomb bound as the 3D path.
fn _support(ptr w,int j,int a,int b,f64 h,bool relax,f64 total) {
   def f64 ny=read_f(w,j+3),old=read_f(w,j+6)
   def f64 dy=read_f(w,a+1)-read_f(w,a+18)-read_f(w,b+1)+read_f(w,b+18)
   def f64 speed=(read_f(w,a+4)-read_f(w,b+4))*ny
   def f64 normal=_normal(w,j,h,relax,read_f(w,j+5)+dy*ny,speed,old,total)
   def f64 fx,fz=read_f(w,j+7),read_f(w,j+9)
   mut f64 u=fx-(read_f(w,a+3)-read_f(w,b+3))/total
   mut f64 t=fz-(read_f(w,a+5)-read_f(w,b+5))/total
   def f64 limit=normal*read_f(w,j+10),mag=u*u+t*t
   if mag>limit*limit {
      def f64 k=0.8*limit/sqrt(mag)
      u*=k t*=k
   }
   write_f(w,j+6,normal) write_f(w,j+7,u) write_f(w,j+9,t)
   _apply(w,a,b,u-fx,ny*(normal-old),t-fz)
}

fn _solve(ptr w,int j,f64 h,bool warm,bool relax) {
   if read_f(w,j+13)>0.0 { return }
   def a,b=int(read_f(w,j)),int(read_f(w,j+1))
   def total=read_f(w,a+6)+read_f(w,b+6)
   if total<1e-12 || total>1e12 { return }
   if !warm && read_f(w,j+73)<0.0 { _support(w,j,a,b,h,relax,total) return }
   def nx,ny,nz=read_f(w,j+2),read_f(w,j+3),read_f(w,j+4)
   def old=read_f(w,j+6)
   def fx,fy,fz=read_f(w,j+7),read_f(w,j+8),read_f(w,j+9)
   def angular=read_f(w,j+44)
   def f64 ra=_ball_radius(w,a),rb=_ball_radius(w,b)
   if warm {
      _apply(w,a,b,nx*old+fx,ny*old+fy,nz*old+fz)
      if angular>0.0 { _spin_impulse(w,a,j+32,old) _spin_impulse(w,b,j+38,-old) }
      if read_f(w,j+73)>0.0 { _friction_spin(w,a,b,j,fx,fy,fz) _moment(w,a,b,j,old,true) }
      if ra>0.0 || rb>0.0 {
         _ball_spin(w,a,-ra,nx,ny,nz,fx,fy,fz) _ball_spin(w,b,rb,nx,ny,nz,-fx,-fy,-fz)
         _ball_roll_drag(w,a,b,ra,old)
         _ball_roll_drag(w,b,a,rb,old)
      }
      return
   }
   def dx=read_f(w,a)-read_f(w,a+17)-read_f(w,b)+read_f(w,b+17)
   def dy=read_f(w,a+1)-read_f(w,a+18)-read_f(w,b+1)+read_f(w,b+18)
   def dz=read_f(w,a+2)-read_f(w,a+19)-read_f(w,b+2)+read_f(w,b+19)
   def gap=read_f(w,j+5)+dx*nx+dy*ny+dz*nz+read_f(w,j+45)
   def x,y,z=read_f(w,a+3)-read_f(w,b+3),read_f(w,a+4)-read_f(w,b+4),read_f(w,a+5)-read_f(w,b+5)
   def vn=x*nx+y*ny+z*nz
   mut speed=vn
   if angular>0.0 {
      def spin=_spin_speed(w,a,j+32)-_spin_speed(w,b,j+38)
      if relax { write_f(w,j+45,read_f(w,j+45)+h*spin) }
      speed+=spin
   }
   def normal=_normal(w,j,h,relax,gap,speed,old,total+angular)
   write_f(w,j+6,normal)
   if angular>0.0 { _spin_impulse(w,a,j+32,normal-old) _spin_impulse(w,b,j+38,old-normal) }
   if read_f(w,j+73)>0.0 {
      _apply(w,a,b,nx*(normal-old),ny*(normal-old),nz*(normal-old))
      _friction_arm(w,a,b,j,normal,fx,fy,fz)
      _moment(w,a,b,j,normal,false)
      return
   }
   ;; Tangential slip at the contact point, spin included for balls.
   mut f64 sx,sy,sz=x,y,z
   mut f64 tang=total
   if ra>0.0 || rb>0.0 {
      ;; omega x arm: a's arm -n ra, b's +n rb.
      def f64 ax,ay,az=read_f(w,a+20),read_f(w,a+21),read_f(w,a+22)
      def f64 bx,by,bz=read_f(w,b+20),read_f(w,b+21),read_f(w,b+22)
      sx+= -ra*(ay*nz-az*ny)-rb*(by*nz-bz*ny)
      sy+= -ra*(az*nx-ax*nz)-rb*(bz*nx-bx*nz)
      sz+= -ra*(ax*ny-ay*nx)-rb*(bx*ny-by*nx)
      tang+=read_f(w,a+27)*ra*ra*(ra>0.0 ? 1.0 : 0.0)+read_f(w,b+27)*rb*rb*(rb>0.0 ? 1.0 : 0.0)
   }
   def f64 sn=sx*nx+sy*ny+sz*nz
   mut u,v,t=fx-(sx-nx*sn)/tang,fy-(sy-ny*sn)/tang,fz-(sz-nz*sn)/tang
   def length2=u*u+v*v+t*t
   def limit=read_f(w,j+10)*normal
   if length2>limit*limit {
      def k=0.8*limit/sqrt(length2)
      u*=k v*=k t*=k
   }
   write_f(w,j+7,u) write_f(w,j+8,v) write_f(w,j+9,t)
   _apply(w,a,b,nx*(normal-old)+u-fx,ny*(normal-old)+v-fy,nz*(normal-old)+t-fz)
   if ra>0.0 || rb>0.0 {
      _ball_spin(w,a,-ra,nx,ny,nz,u-fx,v-fy,t-fz)
      _ball_spin(w,b,rb,nx,ny,nz,fx-u,fy-v,fz-t)
   }
}

fn _rows(ptr w,f64 h,bool warm,bool relax) {
   mut j=arena.contact(w,0)
   def stop=arena.contact(w,arena.contact_count(w))
   while j<stop { _solve(w,j,h,warm,relax) j+=arena.CONTACT }
}

;; The previous contact cache is dead after generate(). Reuse its
;; storage as two ordered index streams. A shared static or kinematic
;; support is read-only throughout these velocity iterations.
fn _batch(ptr w,int start,int count,f64 h,int iterations) {
   ;; Streams are strictly increasing. A consecutive stream can walk
   ;; live rows directly, without decoding an index on every iteration.
   def int first=int(read_f(w,start)),stop=first+count*arena.CONTACT
   mut int pass=0
   if int(read_f(w,start+count-1))==stop-arena.CONTACT {
      while pass<=iterations {
         mut int j=first
         while j<stop { _solve(w,j,h,pass==0,false) j+=arena.CONTACT }
         pass+=1
      }
      return
   }
   while pass<=iterations {
      mut int i=0
      while i<count { _solve(w,int(read_f(w,start+i)),h,pass==0,false) i+=1 }
      pass+=1
   }
}

;; Keep the worker warm between substeps, then sleep on the state word
;; between frames. Only a parked worker needs a wake syscall. The kernel
;; compares the same low word before sleeping, so an early wake is safe.
fn _futex_number() int {
   #linux {
      #x86_64 { return 202 } #endif
      #aarch64 { return 98 } #endif
   } #endif
   -1
}

fn _dispatch(ptr job,int next) {
   if int(atom.atomic_exchange(job,next))==2 {
      _=sys.syscall(_futex_number(),job,129,1) ;; FUTEX_WAKE_PRIVATE
   }
}

fn _serve(ptr job) int {
   def int futex=_futex_number()
   def int parked=load32(job,64)
   mut int spins=0
   while true {
      def int state=int(atom.atomic_load(job))
      if state<0 { return 0 }
      if state==1 {
         _batch(load64(job,16),int(read_f(job,3)),int(read_f(job,4)),read_f(job,5),int(read_f(job,6)))
         atom.atomic_store(job,0)
         spins=0
      } else {
         spins+=1
         if spins>4096 {
            if futex<0 { msleep(1) }
            elif state==2 || atom.atomic_compare_exchange(job,0,2) {
               def int rc=sys.syscall(futex,job,128,parked,0) ;; FUTEX_WAIT_PRIVATE
               if rc<0 && rc!= -11 && rc!= -4 { msleep(1) }
            }
         }
      }
   }
   0
}

fn worker() ptr {
   "One persistent helper per simulation thread. Pass it to step, release after the last tick."
   if os()=="web" { return 0 }
   def ptr job=malloc(72)
   if !job { return 0 }
   memset(job,0,72)
   ;; Get the native representation of the parked Ny integer before sharing.
   atom.atomic_store(job,2,64)
   atom.atomic_store(job,0)
   def handle=thread_spawn(_serve,job)
   if !handle || handle== -1 { free(job) return 0 }
   store64(job,handle,8)
   job
}

fn jobs(ptr job) int { job ? int(read_f(job,7)) : 0 }

fn release_worker(ptr job) {
   if !job { return }
   _dispatch(job,-1)
   _=thread_join(load64(job,8))
   free(job)
}

fn _partition(ptr w,ptr job,f64 h,int iterations) int {
   def int n=arena.contact_count(w)
   if !job || n<128 || arena.joint_count(w)>0 { return 0 }
   ;; Simple vertical supports are cheaper to solve in place than to
   ;; exchange between cores four times per tick at the default budget.
   ;; Still split expensive manifolds and high iteration refinements.
   if iterations<=8 {
      mut int k=arena.contact(w,0)
      def int end=arena.contact(w,n)
      while k<end && read_f(w,k+73)<0.0 { k+=arena.CONTACT }
      if k==end { return 0 }
   }
   def int start=arena.warm_start(w)
   ;; The previous contact cache is dead after generation. Reuse it for
   ;; two row streams, n root indices and one signed count per body.
   ;; Root parity can put every dynamic/static pair on the same thread.
   def int roots=start+2*n,counts=roots+n
   memset(w+8*counts,0,8*(arena.body_count(w)+1))
   mut int i=0
   while i<n {
      def int j=arena.contact(w,i),a=int(read_f(w,j)),b=int(read_f(w,j+1))
      def int dynamic=read_f(w,a+6)>0.0 ? a : b
      def int slot=counts+arena.dense_body_index(arena.island(w,dynamic))
      write_f(w,roots+i,float(slot))
      write_f(w,slot,read_f(w,slot)+1.0)
      i+=1
   }
   ;; Assign each whole island once, retaining original constraint order.
   ;; Prefer adjacent runs on one core. Alternating adjacent constraint
   ;; rows causes cache line transfers even between independent bodies.
   mut int left=0,right=0,assigned=0
   i=0
   while i<n {
      def int j=arena.contact(w,i),slot=int(read_f(w,roots+i))
      def int count=int(read_f(w,slot))
      if count>0 {
         if 2*assigned+count<=n { assigned+=count write_f(w,slot,-1.0) }
         else { write_f(w,slot,-2.0) }
      }
      if read_f(w,slot)== -1.0 { write_f(w,start+left,float(j)) left+=1 }
      else { write_f(w,start+n+right,float(j)) right+=1 }
      i+=1
   }
   if left<n/5 || right<n/5 { return 0 }
   store64(job,w,16)
   write_f(job,3,float(start+n)) write_f(job,4,float(right))
   write_f(job,5,h) write_f(job,6,float(iterations))
   left
}

fn _rotate(ptr w,int a,f64 h) {
   mut x,y,z=read_f(w,a+20),read_f(w,a+21),read_f(w,a+22)
   if x*x+y*y+z*z<1e-20 { return }
   def ix,iy,iz=read_f(w,a+27),read_f(w,a+28),read_f(w,a+29)
   if ix>1e-12 && iy>1e-12 && iz>1e-12 {
      def energy=x*x/ix+y*y/iy+z*z/iz
      def dx=h*ix*y*z*(1.0/iy-1.0/iz)
      def dy=h*iy*z*x*(1.0/iz-1.0/ix)
      def dz=h*iz*x*y*(1.0/ix-1.0/iy)
      x+=dx y+=dy z+=dz
      def k=sqrt(energy/high(1e-20,x*x/ix+y*y/iy+z*z/iz))
      x*=k y*=k z*=k
      write_f(w,a+20,x) write_f(w,a+21,y) write_f(w,a+22,z)
   }
   def u,v,t,s=read_f(w,a+23),read_f(w,a+24),read_f(w,a+25),read_f(w,a+26)
   def rx=u+0.5*h*(x*s+y*t-z*v)
   def ry=v+0.5*h*(y*s+z*u-x*t)
   def rz=t+0.5*h*(z*s+x*v-y*u)
   def rw=s-0.5*h*(x*u+y*v+z*t)
   def inv=1.0/sqrt(rx*rx+ry*ry+rz*rz+rw*rw)
   write_f(w,a+23,rx*inv) write_f(w,a+24,ry*inv) write_f(w,a+25,rz*inv) write_f(w,a+26,rw*inv)
}

fn _sleep(ptr w,f64 dt) {
   def end=arena.body(arena.body_count(w)+1)
   mut a=arena.body(1)
   ;; generate initializes each island's quiet flag with its parent.
   while a<end {
      if read_f(w,a+6)>0.0 && read_f(w,a+14)==0.0 {
         def x,y,z=read_f(w,a+3),read_f(w,a+4),read_f(w,a+5)
         def u,v,t=read_f(w,a+20),read_f(w,a+21),read_f(w,a+22)
         def r=high(read_f(w,a+7),high(read_f(w,a+8),read_f(w,a+9)))
         ;; A hand resting on a tread can move by fractions of a mm
         ;; as its links project. Allow up to 0.5 mm per 60 Hz tick for
         ;; articulated particles. The entire chain must still be quiet.
         def f64 threshold=read_f(w,a+45)>0.0 ? 0.0009 : 0.0004
         def slow=x*x+y*y+z*z+(u*u+v*v+t*t)*r*r<threshold
         def quiet=slow ? read_f(w,a+15)+dt : 0.0
         write_f(w,a+15,quiet)
         if quiet<0.5 { write_f(w,arena.island(w,a)+38,0.0) }
      }
      a+=arena.BODY
   }
   a=arena.body(1)
   mut active=0
   while a<end {
      if read_f(w,a+6)>0.0 && read_f(w,a+14)==0.0 {
         def root=arena.island(w,a)
         if read_f(w,root+38)>0.0 {
            write_f(w,a+14,1.0) write_f(w,a+40,float(arena.handle_for(w,root)))
            memset(w+(a+3)*8,0,24) memset(w+(a+20)*8,0,24)
            db.set_sleeping(arena.layer(w),int((a-arena.HEAD)/arena.BODY),true)
            arena.emit_event(w,1,a,arena.body(0))
         } else { active+=1 }
      }
      a+=arena.BODY
   }
   write_f(w,11,float(active))
}

fn _project_contacts(ptr w) {
   def tree=arena.geometry(w)
   if !tree { return }
   def q=arena.scratch(w)
   mut a=arena.body(1)
   while a<=arena.body(arena.body_count(w)) {
      if read_f(w,a+6)>0.0 && read_f(w,a+14)==0.0 && read_f(w,a+10)==1.0 &&
      read_f(w,a+31)==0.0 && cast.recover(q,tree,read_f(w,a),read_f(w,a+1),read_f(w,a+2),read_f(w,a+7)) {
         def d=cast.fraction(q)
         def nx,ny,nz=cast.normal(q,0),cast.normal(q,1),cast.normal(q,2)
         def vn=low(0.0,nx*read_f(w,a+3)+ny*read_f(w,a+4)+nz*read_f(w,a+5))
         write_f(w,a,read_f(w,a)-nx*d)
         write_f(w,a+1,read_f(w,a+1)-ny*d)
         write_f(w,a+2,read_f(w,a+2)-nz*d)
         write_f(w,a+3,read_f(w,a+3)-nx*vn)
         write_f(w,a+4,read_f(w,a+4)-ny*vn)
         write_f(w,a+5,read_f(w,a+5)-nz*vn)
      }
      a+=arena.BODY
   }
}

fn _resting(ptr w,int end) bool {
   ;; Check after broadphase, trigger events and motor updates. A stored
   ;; active count alone can miss an external wake, a new actor or a lift.
   if arena.contact_count(w)!=0 || arena.joint_count(w)!=0 || read_f(w,54)>0.0 || read_f(w,67)>0.0 { return false }
   mut int a=arena.body(1)
   while a<end {
      if read_f(w,a+36)>0.0 { return false }
      if read_f(w,a+14)==0.0 && read_f(w,a+11)>0.0 {
         if read_f(w,a+6)>0.0 || read_f(w,a+3)!=0.0 || read_f(w,a+4)!=0.0 || read_f(w,a+5)!=0.0 ||
         read_f(w,a+20)!=0.0 || read_f(w,a+21)!=0.0 || read_f(w,a+22)!=0.0 { return false }
      }
      a+=arena.BODY
   }
   true
}

fn step(ptr w,f64 dt=0.016666666666666666,int iterations=8,ptr job=0) bool {
   if !w || !(dt>0.0 && dt<=0.1) || iterations<1 { return false }
   def steps=int(read_f(w,5))
   def h=dt/float(steps)
   def omega=6.283185307179586*high(0.01,read_f(w,6))
   def damp=2.0*high(0.0,read_f(w,7))+h*omega
   write_f(w,22,omega/damp) write_f(w,23,1.0/(1.0+h*omega*damp))
   write_f(w,21,low(2.0,high(0.0,dt/read_f(w,4))))
   write_f(w,4,dt) write_f(w,10,0.0) write_f(w,15,0.0)
   contacts.generate(w)
   constraints.prepare(w)
   if read_f(w,54)>0.0 { _ = ik.solve(w) } else { reaction.update(w) }
   def end=arena.body(arena.body_count(w)+1)
   if _resting(w,end) {
      write_f(w,11,0.0)
      write_f(w,3,read_f(w,3)+1.0)
      return read_f(w,15)==0.0
   }
   def int share=_partition(w,job,h,iterations)
   mut s=0
   while s<steps {
      mut a=arena.body(1)
      while a<end {
         if read_f(w,a+6)>0.0 && read_f(w,a+14)==0.0 {
            write_f(w,a+4,read_f(w,a+4)+h*read_f(w,8))
            if read_f(w,a+45)>0.0 {
               def damp_factor=1.0/(1.0+h*read_f(w,a+45))
               write_f(w,a+3,damp_factor*read_f(w,a+3))
               write_f(w,a+4,damp_factor*read_f(w,a+4))
               write_f(w,a+5,damp_factor*read_f(w,a+5))
            }
         }
         a+=arena.BODY
      }
      mut it=0
      if share>0 {
         _dispatch(job,1)
         _batch(w,arena.warm_start(w),share,h,iterations)
         while int(atom.atomic_load(job))==1 { }
         write_f(job,7,read_f(job,7)+1.0)
      } else {
         _rows(w,h,true,false)
         while it<iterations { constraints.solve(w,h,false,it==0) _rows(w,h,false,false) it+=1 }
      }
      a=arena.body(1)
      while a<end {
         if read_f(w,a+11)>0.0 && read_f(w,a+14)==0.0 &&
         (read_f(w,a+36)==0.0 || int(read_f(w,arena.owner_row(w,a)+10))!=arena.COMPOUND) {
            write_f(w,a,read_f(w,a)+h*read_f(w,a+3))
            write_f(w,a+1,read_f(w,a+1)+h*read_f(w,a+4))
            write_f(w,a+2,read_f(w,a+2)+h*read_f(w,a+5))
            _rotate(w,a,h)
         }
         a+=arena.BODY
      }
      if arena.joint_count(w)>0 {
         it=0
         while it<iterations {
            constraints.solve(w,h,true)
            if it==int(iterations/2) { _project_contacts(w) }
            it+=1
         }
      }
      _rows(w,h,false,true)
      _project_contacts(w)
      s+=1
   }
   ;; Particle links receive positional constraint corrections. Recover the
   ;; actual constrained velocity before testing the island's kinetic energy.
   if arena.joint_count(w)>0 {
      mut a=arena.body(1)
      while a<end {
         if read_f(w,a+45)>0.0 && read_f(w,a+14)==0.0 {
            mut k=0
            while k<3 {
               write_f(w,a+3+k,(read_f(w,a+k)-read_f(w,a+17+k))/dt)
               k+=1
            }
         }
         a+=arena.BODY
      }
   }
   if read_f(w,67)>0.0 { ik.update_look(w) }
   _sleep(w,dt)
   ;; A voxel cell is a collider, not an independently integrated body.
   ;; Expose its final rigid pose to queries and rendering after every tick.
   mut a=arena.body(1)
   while a<end {
      if read_f(w,a+36)>0.0 {
         def root=arena.owner_row(w,a)
         if int(read_f(w,root+10))==arena.COMPOUND { contacts.sync_compound(w,a,root,arena.scratch(w)) }
      }
      a+=arena.BODY
   }
   write_f(w,3,read_f(w,3)+1.0)
   read_f(w,15)==0.0
}

fn checksum(ptr w) int {
   "Bitwise fingerprint of body transforms and velocities in dense order."
   mut h=2166136261
   mut a=arena.body(1)
   while a<=arena.body(arena.body_count(w)) {
      mut k=0
      while k<54 {
         if k<12 || k>=40 { h=((h ^ load32(w,a*8+k*4))*16777619) & 0xFFFFFFFF }
         k+=1
      }
      a+=arena.BODY
   }
   h
}

fn debug_rows(ptr w,ptr out,int max_rows) int {
   "Write up to max_rows records of eight doubles. Kind 0 awake or 1 sleeping, centre xyz, velocity xyz, handle. Kind 2 contact, point xyz, normal xyz, normal impulse."
   if !w || !out || max_rows<=0 { return 0 }
   mut int n=0,i=1
   while i<=arena.body_count(w) && n<max_rows {
      def int a=arena.body(i)
      write_f(out,n*8,read_f(w,a+14))
      memcpy(out+(n*8+1)*8,w+a*8,48)
      write_f(out,n*8+7,float(arena.handle_for(w,a)))
      i+=1 n+=1
   }
   i=0
   while i<arena.contact_count(w) && n<max_rows {
      def int j=arena.contact(w,i)
      write_f(out,n*8,2.0)
      def int source=read_f(w,j+15)>0.0 ? j+20 : int(read_f(w,j))
      memcpy(out+(n*8+1)*8,w+source*8,24)
      memcpy(out+(n*8+4)*8,w+(j+2)*8,24)
      write_f(out,n*8+7,read_f(w,j+6))
      n+=1 i+=1
   }
   n
}

fn debug_forces(ptr w,ptr out,int max_rows,f64 interval) int {
   "Normal force estimate from the cached contact impulse and the solver substep duration. Kind 3, origin, force vector, magnitude."
   if !w || !out || max_rows<=0 || interval<=0.0 { return 0 }
   mut int n=0,i=0
   while i<arena.contact_count(w) && n<max_rows {
      def int j=arena.contact(w,i)
      def f64 force=read_f(w,j+6)/interval
      if force>0.0 {
         def int source=read_f(w,j+15)>0.0 ? j+20 : int(read_f(w,j))
         write_f(out,n*8,3.0)
         memcpy(out+(n*8+1)*8,w+source*8,24)
         write_f(out,n*8+4,read_f(w,j+2)*force)
         write_f(out,n*8+5,read_f(w,j+3)*force)
         write_f(out,n*8+6,read_f(w,j+4)*force)
         write_f(out,n*8+7,force)
         n+=1 i+=1
      } else { i+=1 }
   }
   n
}
