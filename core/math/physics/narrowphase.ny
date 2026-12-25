;; Closest point and continuous separating-axis tests. All working values
;; live in caller-owned query memory. No vector objects in the triangle loop.
module core.math.physics.narrowphase(closest, round_face, box_face)
use core
use core.math (sqrt)
use core.math.physics.bvh (read_f, write_f, low, high)

fn closest(ptr q,f64 x,f64 y,f64 z,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 cx,f64 cy,f64 cz) f64 {
   "Squared distance to a triangle. Write the separation vector in slots 28..30."
   def ux,uy,uz=bx-ax,by-ay,bz-az
   def vx,vy,vz=cx-ax,cy-ay,cz-az
   def px,py,pz=x-ax,y-ay,z-az
   def d1=ux*px+uy*py+uz*pz
   def d2=vx*px+vy*py+vz*pz
   def d3=d1-ux*ux-uy*uy-uz*uz
   def uv=ux*vx+uy*vy+uz*vz
   def d4,d5=d2-uv,d1-uv
   def d6=d2-vx*vx-vy*vy-vz*vz
   def va,vb,vc=d3*d6-d5*d4,d5*d2-d1*d6,d1*d4-d3*d2
   mut s,t=0.0,0.0
   if d1<=0.0 && d2<=0.0 { s=0.0 }
   elif d3>=0.0 && d4<=d3 { s=1.0 }
   elif vc<=0.0 && d1>=0.0 && d3<=0.0 && d1>d3 { s=d1/(d1-d3) }
   elif d6>=0.0 && d5<=d6 { t=1.0 }
   elif vb<=0.0 && d2>=0.0 && d6<=0.0 && d2>d6 { t=d2/(d2-d6) }
   elif va<=0.0 && d4>=d3 && d5>=d6 && (d4-d3)+(d5-d6)>0.0 {
      t=(d4-d3)/((d4-d3)+(d5-d6))
      s=1.0-t
   } elif va+vb+vc>0.0 {
      s=vb/(va+vb+vc)
      t=vc/(va+vb+vc)
   }
   mut mask=0
   if t<=1e-10 { mask+=1 }
   if s+t>=0.9999999999 { mask+=2 }
   if s<=1e-10 { mask+=4 }
   write_f(q,27,float(mask))
   def dx,dy,dz=px-ux*s-vx*t,py-uy*s-vy*t,pz-uz*s-vz*t
   write_f(q,28,dx) write_f(q,29,dy) write_f(q,30,dz)
   dx*dx+dy*dy+dz*dz
}

fn _hit(ptr q,f64 t,f64 x,f64 y,f64 z,f64 owner) {
   write_f(q,6,t) write_f(q,7,x) write_f(q,8,y) write_f(q,9,z) write_f(q,11,owner)
}

fn _round(ptr q,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 cx,f64 cy,f64 cz,f64 owner) {
   def x,y,z=read_f(q,12),read_f(q,13),read_f(q,14)
   def dx,dy,dz=read_f(q,15),read_f(q,16),read_f(q,17)
   def r=read_f(q,18)
   mut t=0.0
   mut it=0
   while it<24 && t<read_f(q,6) {
      def d=sqrt(closest(q,x+t*dx,y+t*dy,z+t*dz,ax,ay,az,bx,by,bz,cx,cy,cz))
      def nx,ny,nz=read_f(q,28),read_f(q,29),read_f(q,30)
      if t==0.0 && d<r-1e-7 { write_f(q,10,1.0) }
      if d<1e-12 {
         if t==0.0 { _hit(q,0.0,0.0,0.0,0.0,owner) }
         return
      }
      def closing=-(nx*dx+ny*dy+nz*dz)
      if closing<=1e-12 { return }
      if d<=r+1e-8 {
         def region=int(read_f(q,27))
         if region!=0 && (region & int(read_f(q,34)))==0 {
            ;; At an exact seam both triangles own the same projected
            ;; point. Keep the plane hit, suppress only lateral edge hits.
            def proj=nx*read_f(q,35)+ny*read_f(q,36)+nz*read_f(q,37)
            if proj*proj<d*d*0.999999 { return }
         }
         ;; Ignore a tangential approach to a shared coplanar edge.
         def speed=sqrt(dx*dx+dy*dy+dz*dz)
         if closing>d*speed*0.0005 { _hit(q,t,nx/d,ny/d,nz/d,owner) }
         return
      }
      t+=(d-r)*d/closing
      it+=1
   }
}

fn _quad(ptr q,f64 h,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,f64 owner) {
   if ax==bx && az==bz { return }
   _round(q,ax,ay,az,bx,by,bz,bx,by-h,bz,owner)
   _round(q,ax,ay,az,bx,by-h,bz,ax,ay-h,az,owner)
}

fn round_face(ptr q,ptr p,int k) {
   "A vertical capsule is a sphere against the triangle extruded by its spine."
   def ax,ay,az=read_f(p,k),read_f(p,k+1),read_f(p,k+2)
   def bx,by,bz=read_f(p,k+3),read_f(p,k+4),read_f(p,k+5)
   def cx,cy,cz=read_f(p,k+6),read_f(p,k+7),read_f(p,k+8)
   def h,owner=read_f(q,19),read_f(p,k+12)
   def mask=int(read_f(p,k+13))
   write_f(q,34,float(mask))
   memcpy(q+280,p+8*(k+9),24)
   _round(q,ax,ay,az,bx,by,bz,cx,cy,cz,owner)
   if h<=0.0 { return }
   _round(q,ax,ay-h,az,bx,by-h,bz,cx,cy-h,cz,owner)
   write_f(q,34,7.0)
   if (mask & 1)!=0 { _quad(q,h,ax,ay,az,bx,by,bz,owner) }
   if (mask & 2)!=0 { _quad(q,h,bx,by,bz,cx,cy,cz,owner) }
   if (mask & 4)!=0 { _quad(q,h,cx,cy,cz,ax,ay,az,owner) }
}

fn _axis(ptr q,ptr p,int k,f64 x,f64 y,f64 z) bool {
   def l=x*x+y*y+z*z
   if l<1e-20 { return true }
   def a=x*read_f(p,k)+y*read_f(p,k+1)+z*read_f(p,k+2)
   def b=x*read_f(p,k+3)+y*read_f(p,k+4)+z*read_f(p,k+5)
   def c=x*read_f(p,k+6)+y*read_f(p,k+7)+z*read_f(p,k+8)
   def center=x*read_f(q,12)+y*read_f(q,13)+z*read_f(q,14)
   def vx,vy,vz=x*read_f(q,20),y*read_f(q,21),z*read_f(q,22)
   def r=high(vx,-vx)+high(vy,-vy)+high(vz,-vz)
   def lo=low(a,low(b,c))-r-center
   def hi=high(a,high(b,c))+r-center
   def speed=x*read_f(q,15)+y*read_f(q,16)+z*read_f(q,17)
   if speed*speed<1e-24*l { return lo<=0.0 && hi>=0.0 }
   def entry=(speed>0.0 ? lo : hi)/speed
   def exit_t=(speed>0.0 ? hi : lo)/speed
   if entry>read_f(q,24) {
      def sign=(speed>0.0 ? -1.0 : 1.0)/sqrt(l)
      write_f(q,24,entry)
      write_f(q,25,x*sign) write_f(q,26,y*sign) write_f(q,27,z*sign)
   }
   write_f(q,23,low(read_f(q,23),exit_t))
   ;; A ray enters and leaves a flat face at one instant, which every axis
   ;; computes with its own rounding.
   read_f(q,24)<=read_f(q,23)+1e-9
}

fn _internal_feature(ptr p,int k,f64 nx,f64 ny,f64 nz) bool {
   ;; SAT needs every axis to reject misses, but a late entry through a
   ;; shared edge cannot block motion. Find the supporting edge or vertex
   ;; along the winning normal, including winners from the box axes.
   def mask=int(read_f(p,k+13))
   if mask==7 { return false }
   def b=nx*(read_f(p,k+3)-read_f(p,k))+ny*(read_f(p,k+4)-read_f(p,k+1))+nz*(read_f(p,k+5)-read_f(p,k+2))
   def c=nx*(read_f(p,k+6)-read_f(p,k))+ny*(read_f(p,k+7)-read_f(p,k+1))+nz*(read_f(p,k+8)-read_f(p,k+2))
   def plane=high(0.0,high(b,c))-1e-9
   def bits=(plane<=0.0 ? 1 : 0) | (b>=plane ? 2 : 0) | (c>=plane ? 4 : 0)
   if bits==7 { return false }
   def incident=bits==3 ? 1 : bits==6 ? 2 : bits==5 ? 4 : bits==1 ? 5 : bits==2 ? 3 : 6
   (mask & incident)==0
}

fn box_face(ptr q,ptr p,int k) {
   "Intersect all 13 time intervals. Zero extents give a two-sided ray."
   ;; A box exactly touching a face and moving parallel to it cannot
   ;; enter that triangle through an internal seam.
   if read_f(p,k+13)<7.0 {
      def nx,ny,nz=read_f(p,k+9),read_f(p,k+10),read_f(p,k+11)
      def speed=nx*read_f(q,15)+ny*read_f(q,16)+nz*read_f(q,17)
      if speed*speed<1e-20 {
         def x,y,z=nx*read_f(q,20),ny*read_f(q,21),nz*read_f(q,22)
         def separation=nx*(read_f(q,12)-read_f(p,k))+ny*(read_f(q,13)-read_f(p,k+1))+nz*(read_f(q,14)-read_f(p,k+2))
         if high(separation,-separation)>=high(x,-x)+high(y,-y)+high(z,-z)-1e-9 { return }
      }
   }
   write_f(q,23,read_f(q,6)) write_f(q,24,-1e30)
   if !_axis(q,p,k,read_f(p,k+9),read_f(p,k+10),read_f(p,k+11)) ||
   !_axis(q,p,k,1.0,0.0,0.0) || !_axis(q,p,k,0.0,1.0,0.0) || !_axis(q,p,k,0.0,0.0,1.0) { return }
   mut i=0
   while i<9 {
      def a=k+i
      def b=i==6 ? k : a+3
      def x,y,z=read_f(p,b)-read_f(p,a),read_f(p,b+1)-read_f(p,a+1),read_f(p,b+2)-read_f(p,a+2)
      if !_axis(q,p,k,0.0,z,-y) || !_axis(q,p,k,-z,0.0,x) || !_axis(q,p,k,y,-x,0.0) { return }
      i+=3
   }
   def t=read_f(q,24)
   if t<0.0 && read_f(q,23)>0.0 { write_f(q,10,1.0) }
   if t>=0.0 && t<read_f(q,6) {
      def nx,ny,nz=read_f(q,25),read_f(q,26),read_f(q,27)
      if read_f(q,20)+read_f(q,21)+read_f(q,22)>0.0 && _internal_feature(p,k,nx,ny,nz) { return }
      _hit(q,t,nx,ny,nz,read_f(p,k+12))
   }
}
