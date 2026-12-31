;; Persistent contact rows. A normal points from B toward A. The cached
;; separation is relative to the frame-start centres, updated per substep.
module core.math.physics.contacts(generate, record, sync_compound, warm)
use core
use core.math (abs,sqrt)
use core.tbuf (f32buf_load)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.storage as arena
use core.math.physics.trace as trace
use core.math.physics.broadphase as db
use core.math.physics.sdf as sdf
use core.math.physics.convex as gjk
use core.math.physics.manifold as patch
use core.math.physics.voxel as voxel_patch
use core.math.physics.bvh as tri
use core.math.physics.narrowphase as narrow

;; Warm rows reuse the solver's partition workspace until generate returns.
;; Slots 0..13 mirror the contact header, 14 links the body's previous rows,
;; 15..17 hold angular impulses and 18 holds the final patch impulse.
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
   memset(w+(j+6)*8,0,4*8) memset(w+(j+91)*8,0,3*8) write_f(w,j+102,0.0)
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
      read_f(w,prev+13)==read_f(w,j+13) &&
      x*read_f(w,prev+2)+y*read_f(w,prev+3)+z*read_f(w,prev+4)>0.95 {
         matched=true
         ;; A warm impulse belongs to one manifold only. A negative
         ;; marker suppresses the exit and prevents a second copy.
         write_f(w,prev+13,-1.0)
         mut i=6
         while i<10 { write_f(w,j+i,read_f(w,prev+i)*read_f(w,21)) i+=1 }
         i=0
         while i<3 { write_f(w,j+91+i,read_f(w,prev+15+i)*read_f(w,21)) i+=1 }
         write_f(w,j+102,read_f(w,prev+18)*read_f(w,21))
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

;; Rotational CCD only when a tick's turn can carry a corner through half
;; the thinner shape. Slower turns stay with the speculative manifold: the
;; cast's own contact row has another feature key, so taking it for a slow
;; spin dropped the warm start every other tick and resting piles chattered.
fn _sweeps(ptr w,int a,int b) bool {
   def sa,sb=read_f(w,a+47),read_f(w,b+47)
   ;; A diagonal, fast approach can change the closest feature
   ;; during the tick even without rotation. Use conservative advancement
   ;; for fast convex pairs, leaving axial box and ball contacts analytic.
   if read_f(w,a+10)>=arena.CAPSULE || read_f(w,b+10)>=arena.CAPSULE ||
   read_f(w,a+26)<0.9999999 || read_f(w,b+26)<0.9999999 {
      def f64 dt=read_f(w,4)
      mut int axis=0
      while axis<3 {
         if abs(read_f(w,a+3+axis)-read_f(w,b+3+axis))*dt>
         read_f(w,a+7+axis)+read_f(w,b+7+axis) { return true }
         axis+=1
      }
   }
   if sa<=0.0 && sb<=0.0 { return false }
   def reach=(sa*gjk.sweep_radius(w,a)+sb*gjk.sweep_radius(w,b))*read_f(w,4)
   def thin=low(low(read_f(w,a+7),low(read_f(w,a+8),read_f(w,a+9))),low(read_f(w,b+7),low(read_f(w,b+8),read_f(w,b+9))))
   reach>0.5*thin
}

fn _pair(ptr w,int a,int b) {
   if read_f(w,a+14)>0.0 || read_f(w,b+14)>0.0 {
      def mover=read_f(w,a+14)>0.0 ? b : a
      if read_f(w,mover+11)==2.0 && read_f(w,mover+3)==0.0 && read_f(w,mover+4)==0.0 && read_f(w,mover+5)==0.0 { return }
   }
   def ta,tb=int(read_f(w,a+10)),int(read_f(w,b+10))
   if tb==arena.FIELD { _field(w,a,b) return }
   if ta==arena.FIELD { _field(w,b,a) return }
   if _sweeps(w,a,b) {
      def q=arena.scratch(w)
      def dt=read_f(w,4)
      def f=gjk.linear_cast(w,a,b,q,dt)
      if f<1.0 {
         def x,y,z=read_f(q,0),read_f(q,1),read_f(q,2)
         def approach=x*(read_f(w,b+3)-read_f(w,a+3))+y*(read_f(w,b+4)-read_f(w,a+4))+z*(read_f(w,b+5)-read_f(w,a+5))
         ;; f==0 means the pair already touches: the contact rows own that
         ;; motion. Clamping spin there zeroed every tick the turn of a box
         ;; pivoting on an edge, so tipping crawled and dominoes stalled.
         if f>0.0 && read_f(w,a+31)==0.0 && read_f(w,b+31)==0.0 {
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

;; A BVH leaf contains several triangles. Its box can overlap the swept
;; convex bounds even when most of its triangles cannot: reject those before
;; the much costlier GJK cast. Inclusive bounds retain grazing contacts.
@inline
fn _triangle_in_sweep(ptr p,int k,ptr bounds) bool {
   def f64 ax=read_f(p,k),bx=read_f(p,k+3),cx=read_f(p,k+6)
   def f64 lx=read_f(bounds,0),hx=read_f(bounds,3)
   if (ax<lx && bx<lx && cx<lx) || (ax>hx && bx>hx && cx>hx) { return false }
   def f64 ay=read_f(p,k+1),by=read_f(p,k+4),cy=read_f(p,k+7)
   def f64 ly=read_f(bounds,1),hy=read_f(bounds,4)
   if (ay<ly && by<ly && cy<ly) || (ay>hy && by>hy && cy>hy) { return false }
   def f64 az=read_f(p,k+2),bz=read_f(p,k+5),cz=read_f(p,k+8)
   def f64 lz=read_f(bounds,2),hz=read_f(bounds,5)
   !((az<lz && bz<lz && cz<lz) || (az>hz && bz>hz && cz>hz))
}

fn _convex_mesh(ptr w,int a,ptr tree,f64 dt) {
   ;; Slot zero is the immovable world. Use just the candidate triangle as
   ;; its temporary support map, never the convex hull of a whole level.
   def q=arena.scratch(w)
   def b=arena.body(0)
   def bool voxel=int(read_f(w,a+10))==arena.BOX && read_f(w,a+36)>0.0 && read_f(w,a+41)< -1.0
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
   mut fraction=1.0
   mut nx,ny,nz=0.0,0.0,0.0
   mut key=0
   mut gap=0.0
   mut ptr primary_tree=0,secondary_tree=0
   mut int primary_triangle=0,secondary_triangle=0
   mut f64 primary_distance=1e30
   def owner=arena.owner_row(w,a)
   ;; Resting support often has time of impact zero. Keep a second
   ;; independent plane so the floor cannot hide an approaching wall.
   mut primary_face=false
   mut second=1.0
   mut sx,sy,sz=0.0,0.0,0.0
   mut skey=0
   mut sgap=0.0
   mut ptr p=tree
   while p {
      mut node=tri.BVH_ROOT
      def stop=tri.nodes(p)>0 ? int(read_f(p,node+8)) : tri.BVH_ROOT
      while node<stop {
         if tri.overlap(p,node,bounds,0) {
            mut k=tri.face(p,int(read_f(p,node+6)))
            def end=k+tri.triangle*int(read_f(p,node+7))
            while k<end {
               if !_triangle_in_sweep(p,k,bounds) { k+=tri.triangle continue }
               memcpy(shape+32,p+k*8,72)
               def t=gjk.linear_cast(w,a,b,q,dt)
               if t<second {
                  def tx,ty,tz=read_f(q,0),read_f(q,1),read_f(q,2)
                  ;; Triangle seams produce edge normals pointing across the ramp.
                  ;; Only face contacts qualify for the extra constraint.
                  def on_face=abs(tx*read_f(p,k+9)+ty*read_f(p,k+10)+tz*read_f(p,k+11))>0.995
                  if voxel && !on_face {
                     _=narrow.closest(q,read_f(w,a),read_f(w,a+1),read_f(w,a+2),
                        read_f(p,k),read_f(p,k+1),read_f(p,k+2),read_f(p,k+3),read_f(p,k+4),read_f(p,k+5),read_f(p,k+6),read_f(p,k+7),read_f(p,k+8))
                     def region=int(read_f(q,27))
                     ;; A coplanar internal edge cannot support a sideways
                     ;; load. Keep genuine outside edges and face contacts.
                     if region==0 || (region & tri.active_edges(p,k))==0 { k+=tri.triangle continue }
                  }
                  def distinct=abs(tx*nx+ty*ny+tz*nz)<0.80 && (t<fraction ? primary_face : on_face)
                  def distance=voxel ? narrow.closest(q,read_f(w,owner),read_f(w,owner+1),read_f(w,owner+2),
                     read_f(p,k),read_f(p,k+1),read_f(p,k+2),read_f(p,k+3),read_f(p,k+4),read_f(p,k+5),read_f(p,k+6),read_f(p,k+7),read_f(p,k+8)) : 0.0
                  def balanced=voxel && on_face && primary_face && abs(t-fraction)<1e-8 && tx*nx+ty*ny+tz*nz>0.995 && distance<primary_distance
                  if t<fraction || distinct || balanced {
                     def feature=int(read_f(p,k+12))
                     def separation=t==0.0 ? gjk.distance(w,a,b,q) : -t*dt*(tx*read_f(w,a+3)+ty*read_f(w,a+4)+tz*read_f(w,a+5))
                     if t<fraction || balanced {
                        if distinct {
                           second=fraction sx=nx sy=ny sz=nz skey=key sgap=gap
                           secondary_tree=primary_tree secondary_triangle=primary_triangle
                        }
                        primary_face=on_face
                        fraction=t nx=tx ny=ty nz=tz key=feature gap=separation
                        primary_tree=p primary_triangle=k primary_distance=distance
                     } else {
                        second=t sx=tx sy=ty sz=tz skey=feature sgap=separation
                        secondary_tree=p secondary_triangle=k
                     }
                  }
               }
               k+=tri.triangle
            }
            node+=tri.stride
         } else { node=int(read_f(p,node+8)) }
      }
      p=tri.attachment(p)
   }
   store64(w,0,8*(b+33))
   write_f(w,b+10,0.0)
   if fraction<1.0 {
      if read_f(w,a+31)==0.0 {
         i=20
         while i<23 { write_f(w,a+i,read_f(w,a+i)*fraction) i+=1 }
      }
      if voxel && primary_tree {
         def samples=patch.mesh_samples(w,a,primary_tree,primary_triangle,nx,ny,nz)
         record(w,a,b,nx,ny,nz,gap,key,samples,read_f(q,1500),read_f(q,1501),read_f(q,1502))
      } else { record(w,a,b,nx,ny,nz,gap,key) }
      if second<1.0 && abs(nx*sx+ny*sy+nz*sz)<0.80 && read_f(w,a+31)==0.0 {
         if voxel && secondary_tree {
            def samples=patch.mesh_samples(w,a,secondary_tree,secondary_triangle,sx,sy,sz)
            record(w,a,b,sx,sy,sz,sgap,skey,samples,read_f(q,1500),read_f(q,1501),read_f(q,1502))
         } else { record(w,a,b,sx,sy,sz,sgap,skey) }
      }
   }
}

;; A sphere cast and closest-point tests need only the first 38 f64s.
;; The rest of the world's 2048-slot scratch is free until the next
;; manifold. Keep the query and the packed int32 offsets disjoint.
def int _LEAF_START=64
def int _LEAF_CAP=(2048-_LEAF_START)*2

fn warm() {
   "Compatibility hook. World creation now reserves all contact scratch."
}

;; How far behind a field sample its cast starts, along the motion.
def f64 _BACK=0.02

fn _front(ptr q,ptr p,ptr leaf_buf,int leaves,f64 x,f64 y,f64 z,f64 nx,f64 ny,f64 nz) bool {
   "Whether the gathered face nearest (x, y, z), a struck point, faces along n. Without gathered leaves, or none near, assume so."
   if leaves<=0 { return true }
   mut f64 best=1e-4
   mut bool front=true
   mut int i=0
   while i<leaves {
      def int node=load32(leaf_buf,i*4)
      mut int k=tri.face(p,int(read_f(p,node+6)))
      def stop=k+int(read_f(p,node+7))*tri.triangle
      while k<stop {
         def d=narrow.closest(q,x,y,z,read_f(p,k),read_f(p,k+1),read_f(p,k+2),read_f(p,k+3),read_f(p,k+4),read_f(p,k+5),read_f(p,k+6),read_f(p,k+7),read_f(p,k+8))
         if d<best { best=d front=read_f(p,k+9)*nx+read_f(p,k+10)*ny+read_f(p,k+11)*nz>=0.0 }
         k+=tri.triangle
      }
      i+=1
   }
   front
}

fn _static(ptr w,int a,f64 dt) {
   def p=arena.geometry(w)
   if !p { return }
   def q=arena.scratch(w)
   def x,y,z=read_f(w,a),read_f(w,a+1),read_f(w,a+2)
   def dx,dy,dz=read_f(w,a+3)*dt,read_f(w,a+4)*dt+read_f(w,8)*dt*dt-0.002,read_f(w,a+5)*dt
   def ex,ey,ez=read_f(w,a+7),read_f(w,a+8),read_f(w,a+9)
   def kind=int(read_f(w,a+10))
   if (kind==arena.BOX && read_f(w,a+36)>0.0 && read_f(w,a+41)< -1.0) || kind==arena.HULL || ((kind==arena.BOX || kind==arena.CAPSULE) &&
      (read_f(w,a+47)>0.0 || read_f(w,a+26)<0.9999999 || (kind==arena.CAPSULE && read_f(w,a+37)!=1.0))) {
      _convex_mesh(w,a,p,dt)
      return
   }
   if kind==arena.FIELD {
      def grid=arena.shape(w,a)
      def count=sdf.surface_count(grid)
      ;; Samples sweep their own motion over the step, the spin's included:
      ;; with the linear part alone a turning ring carried its samples into
      ;; the peg between steps, and a sample that starts inside is not hit.
      def wx,wy,wz=read_f(w,a+20)*dt,read_f(w,a+21)*dt,read_f(w,a+22)*dt
      def f64 turn=sqrt(wx*wx+wy*wy+wz*wz)*gjk.sweep_radius(w,a)
      ;; One sample cast per triangle walked the whole tree each time. The
      ;; samples lie inside the body's box, so a sphere of its half diagonal
      ;; plus 1 cm (the 6 mm lift and the 3 mm radius), the back-off and the turn holds
      ;; every sample's swept box: gather the leaves it overlaps once and
      ;; test only those (same leaves, same order, same result). Too many
      ;; leaves: full walk.
      def ptr leaf_buf=q+_LEAF_START*8
      def int leaves=trace.gather(q,p,x,y,z,dx,dy,dz,gjk.sweep_radius(w,a)+0.01+_BACK+turn,leaf_buf,_LEAF_CAP)
      ;; Attached (editable) trees are not in the gathered set: with any,
      ;; neither "no leaves" nor the leaf box below can rule a sample out.
      ;; gather left its box in q[0..5]: only an attached tree whose root
      ;; box overlaps it can be struck (editable geometry is usually far).
      mut bool attached=false
      mut ptr at=tri.attachment(p)
      while at && !attached {
         if read_f(at,2)!=0.0 && tri.overlap(q,0,at,tri.BVH_ROOT) { attached=true }
         at=tri.attachment(at)
      }
      if leaves==0 && !attached { return }
      ;; A sample's cast can only strike a leaf its swept box overlaps, so
      ;; one whose box misses all gathered leaves together is skipped: a
      ;; body resting on a floor tests just the samples near its underside.
      mut f64 lx,ly,lz,hx,hy,hz=1e30,1e30,1e30,-1e30,-1e30,-1e30
      mut int k=0
      while k<leaves {
         def int node=load32(leaf_buf,k*4)
         lx=low(lx,read_f(p,node)) ly=low(ly,read_f(p,node+1)) lz=low(lz,read_f(p,node+2))
         hx=high(hx,read_f(p,node+3)) hy=high(hy,read_f(p,node+4)) hz=high(hz,read_f(p,node+5))
         k+=1
      }
      lx-=0.003+_BACK+turn+high(dx,0.0) hx+=0.003+_BACK+turn-low(dx,0.0)
      ly-=0.003+_BACK+turn+high(dy-0.006,0.0) hy+=0.003+_BACK+turn-low(dy-0.006,0.0)
      lz-=0.003+_BACK+turn+high(dz,0.0) hz+=0.003+_BACK+turn-low(dz,0.0)
      ;; A hollow body can bear on several surfaces at once: a ring hangs
      ;; from a peg by its bore while its face meets the mount behind. Keep
      ;; the earliest hit in each of two directions (normals more than ~37
      ;; degrees apart); one earliest hit let the face sink into the mount.
      mut best1,best2=2.0,2.0
      mut ax,ay,az,bx,by,bz=0.0,0.0,0.0,0.0,0.0,0.0
      mut gap1,gap2=0.0,0.0
      mut feature1,feature2=0,0
      ;; The orientation and sample block are constant throughout this
      ;; sweep. Keep rotate's operation order for deterministic replays.
      def qx,qy,qz,qs=read_f(w,a+23),read_f(w,a+24),read_f(w,a+25),read_f(w,a+26)
      def int first=sdf.surface_offset(grid)
      mut i=0
      while i<count {
         def int pos=first+3*i
         def f64 px,py,pz=float(f32buf_load(grid,pos)),float(f32buf_load(grid,pos+1)),float(f32buf_load(grid,pos+2))
         def rx,ry,rz=2.0*(qy*pz-qz*py),2.0*(qz*px-qx*pz),2.0*(qx*py-qy*px)
         def ox,oy,oz=px+qs*rx+qy*rz-qz*ry,py+qs*ry+qz*rx-qx*rz,pz+qs*rz+qx*ry-qy*rx
         def u,v,t=x+ox,y+oy,z+oz
         if leaves>0 && !attached && (u<lx || u>hx || v+0.006<ly || v+0.006>hy || t<lz || t>hz) { i+=1 continue }
         ;; The cast starts 6 mm up and BACK cm behind the sample along its
         ;; motion, so a sample just inside a surface it is pressed into
         ;; still meets it (a surface is only struck from outside).
         def mx0,my0,mz0=dx+wy*oz-wz*oy,dy+wz*ox-wx*oz,dz+wx*oy-wy*ox
         def f64 run=sqrt(mx0*mx0+my0*my0+mz0*mz0)
         def f64 back=run>1e-6 ? _BACK/run : 0.0
         def f64 bx0,by0,bz0= -mx0*back,0.006-my0*back,-mz0*back
         def sx,sy,sz=mx0-bx0,my0-by0,mz0-bz0
         def bool struck=leaves>=0 ? trace.sphere_in(q,p,leaf_buf,leaves,u+bx0,v+by0,t+bz0,sx,sy,sz,0.003,attached) : trace.sphere(q,p,u+bx0,v+by0,t+bz0,sx,sy,sz,0.003)
         if !struck { i+=1 continue }
         mut f64 f=trace.fraction(q)
         def mx,my,mz=trace.normal(q,0),trace.normal(q,1),trace.normal(q,2)
         def g= -f*(sx*mx+sy*my+sz*mz)-(bx0*mx+by0*my+bz0*mz)
         ;; Faces are struck from either side. A start behind the sample
         ;; can lie inside the solid it is leaving: its face, met from the
         ;; back, would pull the sample in. Only a face's front side counts.
         if g< -0.0005 && !_front(q,p,leaf_buf,leaves,u+bx0+f*sx,v+by0+f*sy,t+bz0+f*sz,mx,my,mz) { f=2.0 }
         if f<=1.0 {
            def int owner=trace.owner(q)
            if best1<=1.0 && mx*ax+my*ay+mz*az>0.8 {
               if f<best1 { best1=f ax=mx ay=my az=mz gap1=g feature1=owner }
            } elif best2<=1.0 && mx*bx+my*by+mz*bz>0.8 {
               if f<best2 { best2=f bx=mx by=my bz=mz gap2=g feature2=owner }
            } elif best1>1.0 {
               best1=f ax=mx ay=my az=mz gap1=g feature1=owner
            } elif best2>1.0 {
               best2=f bx=mx by=my bz=mz gap2=g feature2=owner
            } elif f<high(best1,best2) {
               ;; A third direction: keep the two earliest.
               if best1>best2 { best1=f ax=mx ay=my az=mz gap1=g feature1=owner }
               else { best2=f bx=mx by=my bz=mz gap2=g feature2=owner }
            }
         }
         i+=1
      }
      ;; The earliest first.
      if best2<best1 {
         if best2<=1.0 { record(w,a,arena.body(0),bx,by,bz,gap2,feature2) }
         if best1<=1.0 { record(w,a,arena.body(0),ax,ay,az,gap1,feature1) }
      } else {
         if best1<=1.0 { record(w,a,arena.body(0),ax,ay,az,gap1,feature1) }
         if best2<=1.0 { record(w,a,arena.body(0),bx,by,bz,gap2,feature2) }
      }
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
      write_f(w,a+16,float(a)) write_f(w,a+38,1.0) write_f(w,a+39,0.0)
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
   def backup=arena.warm_start(w)
   i=0
   while i<n {
      def k=backup+i*arena.WARM_STRIDE
      def src=arena.contact(w,i)
      memcpy(w+k*8,w+src*8,14*8)
      memcpy(w+(k+15)*8,w+(src+91)*8,3*8)
      write_f(w,k+18,read_f(w,src+102))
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
      def k=backup+i*arena.WARM_STRIDE
      if read_f(w,k+13)>0.0 { arena.emit_event(w,4,int(read_f(w,k)),int(read_f(w,k+1))) }
      i+=1
   }
}
