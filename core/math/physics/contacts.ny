;; Persistent contact rows. A normal points from B toward A. The cached
;; separation is relative to the frame-start centres, updated per substep.
module core.math.physics.contacts(generate, record, sync_compound)
use core
use core.math (sqrt)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.storage as arena
use core.math.physics.trace as trace
use core.math.physics.broadphase as db
use core.math.physics.sdf as sdf
use core.math.physics.convex as gjk
use core.math.physics.manifold as patch
use core.math.physics.voxel as voxel_patch
use core.math.physics.bvh as tri

fn record(ptr w,int ca,int cb,f64 x,f64 y,f64 z,f64 gap,int key,int samples=0,f64 ox=0.0,f64 oy=0.0,f64 oz=0.0) {
   def a,b=arena.owner_row(w,ca),arena.owner_row(w,cb)
   if a==b || !a || !b { return }
   def feature=key+int(read_f(w,ca+30))*65536+int(read_f(w,cb+30))*4294967296
   def speed=x*(read_f(w,a+3)-read_f(w,b+3))+y*(read_f(w,a+4)-read_f(w,b+4))+z*(read_f(w,a+5)-read_f(w,b+5))
   if gap>0.004-low(0.0,speed)*read_f(w,4) { return }
   def n=arena.contact_count(w)
   if n>=arena.ROWS*arena.capacity(w) { write_f(w,15,1.0) return }
   def j=arena.contact(w,n)
   write_f(w,j,float(a)) write_f(w,j+1,float(b))
   write_f(w,j+2,x) write_f(w,j+3,y) write_f(w,j+4,z) write_f(w,j+5,gap)
   memset(w+(j+6)*8,0,4*8)
   ;; Pair friction is the geometric mean. Sliding caps the impulse at
   ;; 80% of that shared static limit, independent of body ordering.
   write_f(w,j+10,sqrt(read_f(w,a+12)*read_f(w,b+12)))
   write_f(w,j+11,speed< -1.0 ? -speed*high(read_f(w,a+13),read_f(w,b+13)) : 0.0)
   write_f(w,j+12,float(feature))
   write_f(w,j+15,0.0)
   if key>=5 && key<=7 && cb!=arena.body(0) && read_f(w,ca+10)==2.0 && read_f(w,cb+10)==2.0 {
      patch.box_patch(w,j,ca,cb,key-5)
   } elif samples>0 {
      patch.reduce_patch(w,j,arena.scratch(w),samples,ox,oy,oz)
   }
   def trigger=read_f(w,ca+31)>0.0 || read_f(w,cb+31)>0.0
   write_f(w,j+13,trigger ? 1.0 : 0.0)
   write_f(w,2,float(n+1))
   mut prev=int(read_f(w,a+39))
   mut matched=false
   while prev!=0 {
      if int(read_f(w,prev+1))==b && int(read_f(w,prev+12))==feature &&
      x*read_f(w,prev+2)+y*read_f(w,prev+3)+z*read_f(w,prev+4)>0.95 {
         matched=true
         write_f(w,prev+13,0.0)
         mut i=6
         while i<10 { write_f(w,j+i,read_f(w,prev+i)*read_f(w,21)) i+=1 }
         break
      }
      prev=int(read_f(w,prev+14))
   }
   if trigger {
      if !matched { arena.emit_event(w,3,a,b) }
      return
   }
   patch.prepare_patch(w,j,ca,cb)
   arena.connect(w,a,b)
   if read_f(w,a+14)!=read_f(w,b+14) && b!=arena.body(0) {
      if read_f(w,a+14)>0.0 && read_f(w,b+11)>0.0 { arena.wake(w,a) }
      if read_f(w,b+14)>0.0 && read_f(w,a+11)>0.0 { arena.wake(w,b) }
   }
}

fn _field(ptr w,int a,int b) {
   def grid=arena.shape(w,b)
   def x,y,z=read_f(w,a)-read_f(w,b),read_f(w,a+1)-read_f(w,b+1),read_f(w,a+2)-read_f(w,b+2)
   def q=arena.scratch(w)
   def kind=int(read_f(w,a+10))
   def r=kind==arena.SPHERE || kind==arena.CAPSULE ? low(read_f(w,a+7),read_f(w,a+8)) : 0.0
   def axis=int(read_f(w,a+37))
   def h=kind==arena.CAPSULE ? read_f(w,a+7+axis)-r : 0.0
   def field=kind==arena.FIELD ? arena.shape(w,a) : 0
   def count=kind==arena.FIELD ? sdf.surface_count(field) : kind==arena.CAPSULE ? int(high(2.0,2.0*h/r))+1 : kind==arena.SPHERE ? 1 : 8
   mut i=0
   mut depth=1e30
   while i<count {
      mut px,py,pz=x,y,z
      if kind==arena.FIELD {
         px+=sdf.surface(field,i,0) py+=sdf.surface(field,i,1) pz+=sdf.surface(field,i,2)
      } elif kind==arena.CAPSULE {
         def t=h*(2.0*float(i)/float(count-1)-1.0)
         if axis==0 { px+=t } elif axis==2 { pz+=t } else { py+=t }
      } elif kind!=arena.SPHERE {
         px+=((i & 1)==0 ? -1.0 : 1.0)*read_f(w,a+7)
         py+=((i & 2)==0 ? -1.0 : 1.0)*read_f(w,a+8)
         pz+=((i & 4)==0 ? -1.0 : 1.0)*read_f(w,a+9)
      }
      if read_f(w,a+26)<0.9999999 {
         gjk.rotate(w,a,q,16,px-x,py-y,pz-z)
         px=x+read_f(q,16) py=y+read_f(q,17) pz=z+read_f(q,18)
      }
      if read_f(w,b+26)<0.9999999 {
         gjk.rotate(w,b,q,16,px,py,pz,true)
         px=read_f(q,16) py=read_f(q,17) pz=read_f(q,18)
      }
      def d=sdf.sample(grid,px,py,pz)-r
      if kind==arena.BOX {
         def k=600+4*i
         write_f(q,k,px) write_f(q,k+1,py) write_f(q,k+2,pz) write_f(q,k+3,d)
      }
      if d<depth { depth=d write_f(q,8,px) write_f(q,9,py) write_f(q,10,pz) }
      i+=1
   }
   if sdf.gradient(grid,q,read_f(q,8),read_f(q,9),read_f(q,10)) {
      def u,v,t=read_f(q,0),read_f(q,1),read_f(q,2)
      gjk.rotate(w,b,q,16,read_f(q,0),read_f(q,1),read_f(q,2))
      def nx,ny,nz=read_f(q,16),read_f(q,17),read_f(q,18)
      if kind==arena.BOX && depth<=0.004 {
         ;; A field corner may belong to a different face than the deepest
         ;; sample. Keep only near-coplanar contacts with a matching normal.
         gjk.rotate(w,b,q,40,read_f(q,8),read_f(q,9),read_f(q,10))
         def ox,oy,oz=read_f(w,b)+read_f(q,40),read_f(w,b+1)+read_f(q,41),read_f(w,b+2)+read_f(q,42)
         patch.contact_basis(q,nx,ny,nz)
         mut n=0
         i=0
         while i<8 {
            def k=600+4*i
            def px,py,pz=read_f(q,k),read_f(q,k+1),read_f(q,k+2)
            if read_f(q,k+3)<=depth+0.004 && sdf.gradient(grid,q,px,py,pz) &&
            u*read_f(q,0)+v*read_f(q,1)+t*read_f(q,2)>0.98 {
               gjk.rotate(w,b,q,40,px,py,pz)
               def dx,dy,dz=read_f(w,b)+read_f(q,40)-ox,read_f(w,b+1)+read_f(q,41)-oy,read_f(w,b+2)+read_f(q,42)-oz
               if high(dx*nx+dy*ny+dz*nz,-dx*nx-dy*ny-dz*nz)<=0.004 {
                  write_f(q,64+2*n,dx*read_f(q,32)+dy*read_f(q,33)+dz*read_f(q,34))
                  write_f(q,65+2*n,dx*read_f(q,35)+dy*read_f(q,36)+dz*read_f(q,37))
                  n+=1
               }
            }
            i+=1
         }
         record(w,a,b,nx,ny,nz,depth,4,n,ox,oy,oz)
      } else {
         record(w,a,b,nx,ny,nz,depth,4)
      }
   }
}

fn _pair(ptr w,int a,int b) {
   if read_f(w,a+14)>0.0 || read_f(w,b+14)>0.0 {
      def mover=read_f(w,a+14)>0.0 ? b : a
      if read_f(w,mover+11)==2.0 && read_f(w,mover+3)==0.0 && read_f(w,mover+4)==0.0 && read_f(w,mover+5)==0.0 { return }
   }
   def ta,tb=int(read_f(w,a+10)),int(read_f(w,b+10))
   if tb==arena.FIELD { _field(w,a,b) return }
   if ta==arena.FIELD { _field(w,b,a) return }
   if read_f(w,a+47)>0.0 || read_f(w,b+47)>0.0 {
      def q=arena.scratch(w)
      def dt=read_f(w,4)
      def f=gjk.linear_cast(w,a,b,q,dt)
      if f<1.0 {
         def x,y,z=read_f(q,0),read_f(q,1),read_f(q,2)
         def approach=x*(read_f(w,b+3)-read_f(w,a+3))+y*(read_f(w,b+4)-read_f(w,a+4))+z*(read_f(w,b+5)-read_f(w,a+5))
         if read_f(w,a+31)==0.0 && read_f(w,b+31)==0.0 {
            mut k=20
            while k<=22 {
               if read_f(w,a+6)>0.0 { write_f(w,a+k,read_f(w,a+k)*f) }
               if read_f(w,b+6)>0.0 { write_f(w,b+k,read_f(w,b+k)*f) }
               k+=1
            }
         }
         if f>0.0 { record(w,a,b,x,y,z,high(0.0,approach)*dt*f,9) return }
      }
   }
   if voxel_patch.applies(w,a,b) {
      def q=arena.scratch(w)
      def gap=voxel_patch.sat(w,a,b,q)
      def x,y,z=read_f(q,0),read_f(q,1),read_f(q,2)
      def key=100+int(read_f(q,3))
      if voxel_patch.witness(w,a,b,q) {
         def px,py,pz=read_f(q,40),read_f(q,41),read_f(q,42)
         patch.contact_basis(q,x,y,z)
         write_f(q,64,0.0) write_f(q,65,0.0)
         record(w,a,b,x,y,z,gap,key,1,px,py,pz)
      } else { record(w,a,b,x,y,z,gap,key) }
      return
   }
   if ta==arena.BOX && tb==arena.BOX {
      def q=arena.scratch(w)
      def gap=voxel_patch.diagonal_gap(w,a,b,q)
      if gap>0.0 {
         def x,y,z=read_f(q,0),read_f(q,1),read_f(q,2)
         def px,py,pz=read_f(q,40),read_f(q,41),read_f(q,42)
         def key=120+int(read_f(q,3))
         patch.contact_basis(q,x,y,z)
         def u,v,t=read_f(q,43),read_f(q,44),read_f(q,45)
         def s=u*read_f(q,32)+v*read_f(q,33)+t*read_f(q,34)
         def r=u*read_f(q,35)+v*read_f(q,36)+t*read_f(q,37)
         write_f(q,64,-s) write_f(q,65,-r)
         write_f(q,66,s) write_f(q,67,r)
         record(w,a,b,x,y,z,gap,key,s*s+r*r>1e-12 ? 2 : 1,px,py,pz)
         return
      }
   }
   if ta==arena.HULL || tb==arena.HULL || ta==arena.CAPSULE || tb==arena.CAPSULE || read_f(w,a+26)<0.9999999 || read_f(w,b+26)<0.9999999 {
      def q=arena.scratch(w)
      def gap=gjk.distance(w,a,b,q)
      record(w,a,b,read_f(q,0),read_f(q,1),read_f(q,2),gap,8)
      return
   }
   if tb==arena.SPHERE && ta!=arena.SPHERE { _pair(w,b,a) return }
   def x,y,z=read_f(w,a)-read_f(w,b),read_f(w,a+1)-read_f(w,b+1),read_f(w,a+2)-read_f(w,b+2)
   def ex,ey,ez=read_f(w,b+7),read_f(w,b+8),read_f(w,b+9)
   if ta==arena.SPHERE {
      def u=tb==arena.SPHERE ? x : x-low(ex,high(-ex,x))
      def v=tb==arena.SPHERE ? y : y-low(ey,high(-ey,y))
      def t=tb==arena.SPHERE ? z : z-low(ez,high(-ez,z))
      def d=sqrt(u*u+v*v+t*t)
      if d>1e-10 {
         mut f64 gap=d-read_f(w,a+7)
         if tb==arena.SPHERE { gap-=ex }
         record(w,a,b,u/d,v/d,t/d,gap,1)
         return
      }
   }
   def dx=high(x,-x)-ex-read_f(w,a+7)
   def dy=high(y,-y)-ey-read_f(w,a+8)
   def dz=high(z,-z)-ez-read_f(w,a+9)
   if dx>dy && dx>dz { record(w,a,b,x<0.0 ? -1.0 : 1.0,0.0,0.0,dx,5) }
   elif dy>dz { record(w,a,b,0.0,y<0.0 ? -1.0 : 1.0,0.0,dy,6) }
   else { record(w,a,b,0.0,0.0,z<0.0 ? -1.0 : 1.0,dz,7) }
}

fn _convex_mesh(ptr w,int a,ptr p,f64 dt) {
   ;; Slot zero is the immovable world. Use just the candidate triangle as
   ;; its temporary support map, never the convex hull of a whole level.
   def q=arena.scratch(w)
   def b=arena.body(0)
   def shape=q+8*1536
   def bounds=q+8*1560
   write_f(shape,0,1.0) write_f(shape,3,4.0)
   write_f(w,b+10,5.0) write_f(w,b+26,1.0)
   store64(w,shape,8*(b+33))
   def r=gjk.sweep_radius(w,a)+0.005
   mut i=0
   while i<3 {
      def d=read_f(w,a+3+i)*dt
      write_f(bounds,i,read_f(w,a+i)+low(0.0,d)-r)
      write_f(bounds,i+3,read_f(w,a+i)+high(0.0,d)+r)
      i+=1
   }
   mut node=tri.BVH_ROOT
   def stop=int(read_f(p,node+8))
   mut fraction=1.0
   mut nx,ny,nz=0.0,0.0,0.0
   mut key=0
   mut gap=0.0
   while node<stop {
      if tri.overlap(p,node,bounds,0) {
         mut k=tri.face(p,int(read_f(p,node+6)))
         def end=k+tri.triangle*int(read_f(p,node+7))
         while k<end {
            memcpy(shape+32,p+k*8,72)
            def t=gjk.linear_cast(w,a,b,q,dt)
            if t<fraction {
               fraction=t
               nx=read_f(q,0) ny=read_f(q,1) nz=read_f(q,2)
               key=int(read_f(p,k+12))
               gap=t==0.0 ? gjk.distance(w,a,b,q) : -t*dt*(nx*read_f(w,a+3)+ny*read_f(w,a+4)+nz*read_f(w,a+5))
            }
            k+=tri.triangle
         }
         node+=tri.stride
      } else { node=int(read_f(p,node+8)) }
   }
   store64(w,0,8*(b+33))
   write_f(w,b+10,0.0)
   if fraction<1.0 {
      if read_f(w,a+31)==0.0 {
         i=20
         while i<23 { write_f(w,a+i,read_f(w,a+i)*fraction) i+=1 }
      }
      record(w,a,b,nx,ny,nz,gap,key)
   }
}

fn _static(ptr w,int a,f64 dt) {
   def p=arena.geometry(w)
   if !p { return }
   def q=arena.scratch(w)
   def x,y,z=read_f(w,a),read_f(w,a+1),read_f(w,a+2)
   def dx,dy,dz=read_f(w,a+3)*dt,read_f(w,a+4)*dt+read_f(w,8)*dt*dt-0.002,read_f(w,a+5)*dt
   def ex,ey,ez=read_f(w,a+7),read_f(w,a+8),read_f(w,a+9)
   def kind=int(read_f(w,a+10))
   if kind==arena.HULL || ((kind==arena.BOX || kind==arena.CAPSULE) &&
      (read_f(w,a+47)>0.0 || read_f(w,a+26)<0.9999999 || (kind==arena.CAPSULE && read_f(w,a+37)!=1.0))) {
      _convex_mesh(w,a,p,dt)
      return
   }
   if kind==arena.FIELD {
      def grid=arena.shape(w,a)
      def count=sdf.surface_count(grid)
      mut best=2.0
      mut nx,ny,nz=0.0,0.0,0.0
      mut feature=0
      mut i=0
      while i<count {
         gjk.rotate(w,a,q,40,sdf.surface(grid,i,0),sdf.surface(grid,i,1),sdf.surface(grid,i,2))
         def u,v,t=x+read_f(q,40),y+read_f(q,41),z+read_f(q,42)
         if trace.sphere(q,p,u,v+0.006,t,dx,dy-0.006,dz,0.003) && trace.fraction(q)<best {
            best=trace.fraction(q)
            nx=trace.normal(q,0) ny=trace.normal(q,1) nz=trace.normal(q,2)
            feature=trace.owner(q)
         }
         i+=1
      }
      if best<=1.0 { record(w,a,arena.body(0),nx,ny,nz,-best*(dx*nx+(dy-0.006)*ny+dz*nz)-0.006*ny,feature) }
      return
   }
   mut hit=false
   if kind==arena.SPHERE { hit=trace.sphere(q,p,x,y,z,dx,dy,dz,ex) }
   elif kind==arena.CAPSULE && read_f(w,a+37)==1.0 { hit=trace.capsule(q,p,x,y-ey+ex,z,dx,dy,dz,ex,2.0*(ey-ex)) }
   else { hit=trace.box(q,p,x,y,z,dx,dy,dz,ex,ey,ez) }
   if !hit && kind==arena.BOX && trace.box(q,p,x,y+0.02,z,0.0,-0.024,0.0,ex,ey,ez) {
      record(w,a,arena.body(0),0.0,1.0,0.0,trace.fraction(q)*0.024-0.02,trace.owner(q))
      return
   }
   if hit {
      def nx,ny,nz=trace.normal(q,0),trace.normal(q,1),trace.normal(q,2)
      def gap= -trace.fraction(q)*(dx*nx+dy*ny+dz*nz)
      record(w,a,arena.body(0),nx,ny,nz,gap,trace.owner(q))
   }
}

fn sync_compound(ptr w,int a,int parent,ptr q) { gjk.sync_compound(w,a,parent,q) }

fn generate(ptr w) {
   "One broadphase and manifold update per outer step. Preserve warm rows per body."
   def dt=read_f(w,4)
   def tree=arena.layer(w)
   def out=arena.results(w)
   def q=arena.scratch(w)
   def count=arena.body_count(w)
   mut i=1
   while i<=count {
      def a=arena.body(i)
      if read_f(w,a+36)>0.0 {
         def parent=arena.owner_row(w,a)
         sync_compound(w,a,parent,q)
      }
      write_f(w,a+16,float(a)) write_f(w,a+39,0.0)
      memcpy(w+(a+17)*8,w+a*8,24)
      if read_f(w,a+14)==0.0 && int(read_f(w,a+10))!=arena.COMPOUND {
         def spin=gjk.angular_speed(w,a)
         write_f(w,a+47,spin)
         def bound=spin>0.0 || read_f(w,a+26)<0.9999999 ? gjk.sweep_radius(w,a) : 0.0
         db.update(tree,i,read_f(w,a),read_f(w,a+1),read_f(w,a+2),
            high(bound,read_f(w,a+7)),high(bound,read_f(w,a+8)),high(bound,read_f(w,a+9)),
            read_f(w,a+3)*dt,read_f(w,a+4)*dt,read_f(w,a+5)*dt)
      }
      i+=1
   }
   def n=arena.contact_count(w)
   def backup=arena.contact(w,arena.ROWS*arena.capacity(w))
   if n>0 { memcpy(w+8*backup,w+8*arena.contact(w,0),8*arena.CONTACT*n) }
   i=0
   while i<n {
      def k=backup+i*arena.CONTACT
      def a=int(read_f(w,k))
      write_f(w,k+14,read_f(w,a+39)) write_f(w,a+39,float(k))
      i+=1
   }
   write_f(w,2,0.0)
   i=1
   while i<=count {
      def a=arena.body(i)
      def mode=int(read_f(w,a+11))
      if mode!=arena.STATIC && read_f(w,a+14)==0.0 && int(read_f(w,a+10))!=arena.COMPOUND {
         def owner=arena.owner_row(w,a)
         if read_f(w,owner+6)>0.0 { _static(w,a,dt) }
         def bound=read_f(w,a+47)>0.0 || read_f(w,a+26)<0.9999999 ? gjk.sweep_radius(w,a) : 0.0
         def pairs=db.sweep(tree,q,out,count,read_f(w,a),read_f(w,a+1),read_f(w,a+2),
            read_f(w,a+3)*dt,read_f(w,a+4)*dt,read_f(w,a+5)*dt,
            high(bound,read_f(w,a+7))+0.004,high(bound,read_f(w,a+8))+0.004,high(bound,read_f(w,a+9))+0.004)
         mut j=0
         while j<pairs {
            def index=int(read_f(out,j))
            def b=arena.body(index)
            def other=arena.owner_row(w,b)
            if index!=i && owner!=other &&
            (index>i || read_f(w,b+11)==0.0 || read_f(w,b+14)>0.0) &&
            (read_f(w,owner+6)>0.0 || read_f(w,other+6)>0.0) &&
            (int(read_f(w,a+34)) & int(read_f(w,b+35)))!=0 &&
            (int(read_f(w,b+34)) & int(read_f(w,a+35)))!=0 { _pair(w,a,b) }
            j+=1
         }
      }
      i+=1
   }
   i=0
   while i<n {
      def k=backup+i*arena.CONTACT
      if read_f(w,k+13)>0.0 { arena.emit_event(w,4,int(read_f(w,k)),int(read_f(w,k+1))) }
      i+=1
   }
}
