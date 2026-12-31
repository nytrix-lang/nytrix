;; Closest, double-sided ray hit in the shared flat BVH. Slot 0 is distance,
;; 1..3 the oriented geometric normal, 4 the owner. The tree stays immutable.
module core.os.render.viewer.graphics.trace.rays(hit)
use core
use core.math.physics.bvh (BVH_ROOT,read_f,write_f,low,high,stride,triangle,face)
use core.os.render.viewer.graphics.geometry.sdf as sdf_proxy

fn _inverse(f64 d) f64 { abs(d)>1e-18 ? 1.0/d : (d<0.0 ? -1e24 : 1e24) }

fn hit(ptr q,ptr p,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 limit,bool shadow=false,int face_slot=-1,ptr proxy=0) bool {
   if proxy && sdf_proxy.clear(proxy,p,x,y,z,dx,dy,dz,limit) { return false }
   def ix,iy,iz=_inverse(dx),_inverse(dy),_inverse(dz)
   mut node=BVH_ROOT
   def end=int(read_f(p,node+8))
   mut best=limit
   mut result=0
   while node<end {
      def x0,x1=(read_f(p,node)-x)*ix,(read_f(p,node+3)-x)*ix
      def y0,y1=(read_f(p,node+1)-y)*iy,(read_f(p,node+4)-y)*iy
      def z0,z1=(read_f(p,node+2)-z)*iz,(read_f(p,node+5)-z)*iz
      def enter=high(0.0,high(low(x0,x1),high(low(y0,y1),low(z0,z1))))
      def leave=low(best,low(high(x0,x1),low(high(y0,y1),high(z0,z1))))
      if enter>leave+1e-8 { node=int(read_f(p,node+8)) continue }
      def count=int(read_f(p,node+7))
      if count>0 {
         mut k=face(p,int(read_f(p,node+6)))
         def stop=k+count*triangle
         while k<stop {
            def a=k
            k+=triangle
            def ax,ay,az=read_f(p,a),read_f(p,a+1),read_f(p,a+2)
            def ux,uy,uz=read_f(p,a+3)-ax,read_f(p,a+4)-ay,read_f(p,a+5)-az
            def vx,vy,vz=read_f(p,a+6)-ax,read_f(p,a+7)-ay,read_f(p,a+8)-az
            def px,py,pz=dy*vz-dz*vy,dz*vx-dx*vz,dx*vy-dy*vx
            def det=ux*px+uy*py+uz*pz
            if abs(det)<1e-14 { continue }
            def sx,sy,sz=x-ax,y-ay,z-az
            def u=(sx*px+sy*py+sz*pz)/det
            if u<0.0 || u>1.0 { continue }
            def qx,qy,qz=sy*uz-sz*uy,sz*ux-sx*uz,sx*uy-sy*ux
            def v=(dx*qx+dy*qy+dz*qz)/det
            if v<0.0 || u+v>1.0 { continue }
            def t=(vx*qx+vy*qy+vz*qz)/det
            if t>1e-7 && t<best {
               if shadow { return true }
               best=t result=a
            }
         }
      }
      node+=stride
   }
   if !result { return false }
   def nx,ny,nz=read_f(p,result+9),read_f(p,result+10),read_f(p,result+11)
   def sign=dx*nx+dy*ny+dz*nz>0.0 ? -1.0 : 1.0
   write_f(q,0,best)
   write_f(q,1,nx*sign) write_f(q,2,ny*sign) write_f(q,3,nz*sign)
   write_f(q,4,read_f(p,result+12))
   if face_slot>=5 { write_f(q,face_slot,float(result)) }
   true
}
