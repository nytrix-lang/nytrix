;; Fixed-clock temporal Gauss-Seidel. One narrowphase per tick, then
;; incremental centre separation, projected impulses and unbiased relaxation.
module core.math.physics.solver(step, impulse, checksum)
use core
use core.math (sqrt)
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

fn _solve(ptr w,int j,f64 h,bool warm,bool relax) {
   if read_f(w,j+13)>0.0 { return }
   def a,b=int(read_f(w,j)),int(read_f(w,j+1))
   def total=read_f(w,a+6)+read_f(w,b+6)
   if total<1e-12 || total>1e12 { return }
   def nx,ny,nz=read_f(w,j+2),read_f(w,j+3),read_f(w,j+4)
   def old=read_f(w,j+6)
   def fx,fy,fz=read_f(w,j+7),read_f(w,j+8),read_f(w,j+9)
   def angular=read_f(w,j+44)
   if warm {
      _apply(w,a,b,nx*old+fx,ny*old+fy,nz*old+fz)
      if angular>0.0 { _spin_impulse(w,a,j+32,old) _spin_impulse(w,b,j+38,-old) }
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
   mut bias,soft=0.0,0.0
   if gap>0.0 { bias=gap/h }
   elif !relax {
      bias=high(-2.0,read_f(w,22)*low(gap+0.0002,0.0))
      soft=read_f(w,23)
   }
   if gap<0.001 && read_f(w,j+11)>0.0 { bias=low(bias,-read_f(w,j+11)) }
   def normal=high(0.0,old-(1.0-soft)*(speed+bias)/(total+angular)-soft*old)
   write_f(w,j+6,normal)
   if angular>0.0 { _spin_impulse(w,a,j+32,normal-old) _spin_impulse(w,b,j+38,old-normal) }
   mut u,v,t=fx-(x-nx*vn)/total,fy-(y-ny*vn)/total,fz-(z-nz*vn)/total
   def length=sqrt(u*u+v*v+t*t)
   def limit=read_f(w,j+10)*normal
   if length>limit && length>1e-14 {
      def k=0.8*limit/length
      u*=k v*=k t*=k
   }
   write_f(w,j+7,u) write_f(w,j+8,v) write_f(w,j+9,t)
   _apply(w,a,b,nx*(normal-old)+u-fx,ny*(normal-old)+v-fy,nz*(normal-old)+t-fz)
}

fn _rows(ptr w,f64 h,bool warm,bool relax) {
   mut j=arena.contact(w,0)
   def stop=arena.contact(w,arena.contact_count(w))
   while j<stop { _solve(w,j,h,warm,relax) j+=arena.CONTACT }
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
   while a<end {
      write_f(w,a+38,1.0)
      a+=arena.BODY
   }
   a=arena.body(1)
   while a<end {
      if read_f(w,a+6)>0.0 && read_f(w,a+14)==0.0 {
         def x,y,z=read_f(w,a+3),read_f(w,a+4),read_f(w,a+5)
         def u,v,t=read_f(w,a+20),read_f(w,a+21),read_f(w,a+22)
         def r=high(read_f(w,a+7),high(read_f(w,a+8),read_f(w,a+9)))
         def slow=x*x+y*y+z*z+(u*u+v*v+t*t)*r*r<0.0004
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

fn step(ptr w,f64 dt=0.016666666666666666,int iterations=8) bool {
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
      _rows(w,h,true,false)
      mut it=0
      while it<iterations { constraints.solve(w,h,false) _rows(w,h,false,false) it+=1 }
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
