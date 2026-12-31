;; A contact patch stores up to four world-space support points in a row.
;; The solver shares the normal and friction budget across the patch.
;; Clip convex support faces in tangent coordinates before computing torque.
module core.math.physics.manifold(prepare_patch,box_patch,contact_point,point_count,contact_basis,reduce_patch,mesh_samples)
use core
use core.math (sqrt)
use core.math.physics.convex as gjk
use core.math.physics.storage as arena
use core.math.physics.bvh as tri
use core.math.physics.narrowphase as narrow
use core.math.physics.bvh (read_f,write_f,low,high)

fn point_count(ptr w,int j) int { int(read_f(w,j+15)) }

fn contact_point(ptr w,int j,int point,int axis) f64 { read_f(w,j+20+3*point+axis) }

fn box_patch(ptr w,int j,int a,int b,int axis) {
   def u,v=(axis+1)%3,(axis+2)%3
   def x0=high(read_f(w,a+u)-read_f(w,a+u+7),read_f(w,b+u)-read_f(w,b+u+7))
   def x1=low(read_f(w,a+u)+read_f(w,a+u+7),read_f(w,b+u)+read_f(w,b+u+7))
   def y0=high(read_f(w,a+v)-read_f(w,a+v+7),read_f(w,b+v)-read_f(w,b+v+7))
   def y1=low(read_f(w,a+v)+read_f(w,a+v+7),read_f(w,b+v)+read_f(w,b+v+7))
   if x1<x0 || y1<y0 { return }
   def z=read_f(w,a+axis)-read_f(w,j+2+axis)*(read_f(w,a+7+axis)+0.5*read_f(w,j+5))
   mut count=0
   mut i=0
   while i<4 {
      def right=i==1 || i==2
      if (!right || x1>x0) && (i<2 || y1>y0) {
         def k=j+20+count*3
         write_f(w,k+axis,z)
         if right { write_f(w,k+u,x1) } else { write_f(w,k+u,x0) }
         if i>=2 { write_f(w,k+v,y1) } else { write_f(w,k+v,y0) }
         count+=1
      }
      i+=1
   }
   write_f(w,j+15,float(count))
}

;; Clip a convex polygon in contact-plane coordinates against ux+vy<=d.
;; Each side owns 128 vertex slots. Overflow keeps the last valid polygon.
fn _clip_plane(ptr q,int n,f64 u,f64 v,f64 d) int {
   if n<1 { return 0 }
   mut x,y=read_f(q,62+2*n),read_f(q,63+2*n)
   mut a=x*u+y*v-d-1e-8
   mut i=64
   mut k=320
   while i<64+2*n {
      def s,t=read_f(q,i),read_f(q,i+1)
      def b=s*u+t*v-d-1e-8
      if (a>0.0)!=(b>0.0) {
         def f=a/(a-b)
         write_f(q,k,x+f*(s-x)) write_f(q,k+1,y+f*(t-y))
         k+=2
      }
      if b<=0.0 { write_f(q,k,s) write_f(q,k+1,t) k+=2 }
      if k>=576 { return n }
      x=s y=t a=b i+=2
   }
   if k>320 { memcpy(q+512,q+2560,8*(k-320)) }
   int((k-320)/2)
}

fn _dot_plane(ptr q,int j,f64 x,f64 y,f64 z) f64 {
   x*read_f(q,j)+y*read_f(q,j+1)+z*read_f(q,j+2)
}

fn contact_basis(ptr q,f64 x,f64 y,f64 z) {
   def tx,ty,tz=x*x<0.5 ? 0.0 : -y,x*x<0.5 ? z : x,x*x<0.5 ? -y : 0.0
   def inv=1.0/sqrt(tx*tx+ty*ty+tz*tz)
   write_f(q,32,tx*inv) write_f(q,33,ty*inv) write_f(q,34,tz*inv)
   write_f(q,35,(y*tz-z*ty)*inv) write_f(q,36,(z*tx-x*tz)*inv) write_f(q,37,(x*ty-y*tx)*inv)
}

fn _cross(ptr q,int a,int b,int c) f64 {
   (read_f(q,b)-read_f(q,a))*(read_f(q,c+1)-read_f(q,a+1))-
   (read_f(q,b+1)-read_f(q,a+1))*(read_f(q,c)-read_f(q,a))
}

fn _write_point(ptr w,int j,int count,ptr q,int k,f64 ox,f64 oy,f64 oz) {
   def u,v=read_f(q,k),read_f(q,k+1)
   def slot=j+20+count*3
   write_f(w,slot,ox+u*read_f(q,32)+v*read_f(q,35))
   write_f(w,slot+1,oy+u*read_f(q,33)+v*read_f(q,36))
   write_f(w,slot+2,oz+u*read_f(q,34)+v*read_f(q,37))
}

fn reduce_patch(ptr w,int j,ptr q,int n,f64 ox,f64 oy,f64 oz) {
   ;; Tangent-plane candidates occupy slots 64..319. First find a long
   ;; chord, then maximize triangle area and the fourth point's added
   ;; hull area. Duplicates and collinear interiors cannot consume slots.
   write_f(w,j+15,0.0)
   if n<1 { return }
   def end=64+2*n
   mut a=64
   mut i=66
   while i<end {
      if read_f(q,i)<read_f(q,a) || (read_f(q,i)==read_f(q,a) && read_f(q,i+1)<read_f(q,a+1)) { a=i }
      i+=2
   }
   _write_point(w,j,0,q,a,ox,oy,oz)
   write_f(w,j+15,1.0)
   mut b=a
   mut best=1e-12
   i=64
   while i<end {
      def u,v=read_f(q,i)-read_f(q,a),read_f(q,i+1)-read_f(q,a+1)
      def d=u*u+v*v
      if d>best { best=d b=i }
      i+=2
   }
   if b==a { return }
   _write_point(w,j,1,q,b,ox,oy,oz)
   write_f(w,j+15,2.0)
   def eps=1e-6*sqrt(best)
   mut c=a
   best=eps
   i=64
   while i<end {
      def cross=_cross(q,a,b,i)
      def area=high(cross,-cross)
      if area>best { best=area c=i }
      i+=2
   }
   if c==a { return }
   _write_point(w,j,2,q,c,ox,oy,oz)
   write_f(w,j+15,3.0)
   def sign=_cross(q,a,b,c)>0.0 ? 1.0 : -1.0
   mut d=a
   best=eps
   i=64
   while i<end {
      def gain=high(0.0,-sign*_cross(q,a,b,i))+high(0.0,-sign*_cross(q,b,c,i))+high(0.0,-sign*_cross(q,c,a,i))
      if gain>best { best=gain d=i }
      i+=2
   }
   if d==a { return }
   _write_point(w,j,3,q,d,ox,oy,oz)
   write_f(w,j+15,4.0)
}

fn _clip_shape(ptr w,int a,ptr q,int count,f64 x,f64 y,f64 z) int {
   ;; Use the local supporting plane for each shape. The two planes differ
   ;; by the signed separation, but have common tangent coordinates.
   gjk.rotate(w,a,q,40,x-read_f(w,a),y-read_f(w,a+1),z-read_f(w,a+2),true)
   gjk.rotate(w,a,q,43,read_f(q,32),read_f(q,33),read_f(q,34),true)
   gjk.rotate(w,a,q,46,read_f(q,35),read_f(q,36),read_f(q,37),true)
   mut n=count
   if int(read_f(w,a+10))==arena.BOX {
      mut i=0
      while i<3 && n>0 {
         def e,o,u,v=read_f(w,a+7+i),read_f(q,40+i),read_f(q,43+i),read_f(q,46+i)
         n=_clip_plane(q,n,u,v,e-o)
         n=_clip_plane(q,n,-u,-v,e+o)
         i+=1
      }
      return n
   }
   def p=arena.mesh(w,a)
   def stop=tri.face(p,tri.face_count(p))
   mut j=tri.face(p,0)
   ;; The average of the corners lies inside even for an asymmetric hull.
   mut sx,sy,sz=0.0,0.0,0.0
   while j<stop {
      mut k=j
      while k<j+9 {
         sx+=read_f(p,k) sy+=read_f(p,k+1) sz+=read_f(p,k+2)
         k+=3
      }
      j+=tri.triangle
   }
   j=tri.face(p,0)
   while j<stop && n>0 {
      def u,v,t=read_f(p,j+9),read_f(p,j+10),read_f(p,j+11)
      def plane=_dot_plane(p,j,u,v,t)
      def side=u*sx+v*sy+t*sz>plane*3.0*float(tri.face_count(p)) ? -1.0 : 1.0
      n=_clip_plane(q,n,side*_dot_plane(q,43,u,v,t),side*_dot_plane(q,46,u,v,t),side*(plane-_dot_plane(q,40,u,v,t)))
      j+=tri.triangle
   }
   n
}

fn _polytope(ptr w,int j,int a,int b,ptr q) {
   def x,y,z=read_f(w,j+2),read_f(w,j+3),read_f(w,j+4)
   def r=gjk.sweep_radius(w,a)
   gjk.support(w,a,q,8,-x,-y,-z)
   def d=_dot_plane(q,8,x,y,z)
   def ox,oy,oz=read_f(w,a)+x*d,read_f(w,a+1)+y*d,read_f(w,a+2)+z*d
   contact_basis(q,x,y,z)
   write_f(q,64,-r) write_f(q,65,-r) write_f(q,66,r) write_f(q,67,-r)
   write_f(q,68,r) write_f(q,69,r) write_f(q,70,-r) write_f(q,71,r)
   gjk.support(w,b,q,8,x,y,z)
   def gap=(ox-read_f(w,b))*x+(oy-read_f(w,b+1))*y+(oz-read_f(w,b+2))*z-_dot_plane(q,8,x,y,z)
   ;; Slice each body where the other's extreme lies (at least 2 mm in),
   ;; not at its own deepest point: a sunk, slightly tilted box crosses
   ;; that in a sliver, and the one-sided patch rocked it forever while
   ;; the push-out went into spin. Offsets run along -n, toward B.
   ;; Voxel SAT already identified the support feature. A deeper slice
   ;; would widen a supporting edge into a rectangle with spurious torque.
   def feature=int(read_f(w,j+12)) & 65535
   def exact=feature>=100 && feature<106
   def ca,cb=exact ? 0.0 : low(gap,-0.002),exact ? gap : high(0.0,gap+0.002)
   mut n=_clip_shape(w,a,q,4,ox-ca*x,oy-ca*y,oz-ca*z)
   n=_clip_shape(w,b,q,n,ox-cb*x,oy-cb*y,oz-cb*z)
   reduce_patch(w,j,q,n,ox,oy,oz)
}

fn mesh_samples(ptr w,int a,ptr tree,int face,f64 nx,f64 ny,f64 nz) int {
   "Clip the winning static triangle to a voxel box's actual support face."
   def q=arena.scratch(w)
   gjk.support(w,a,q,8,-nx,-ny,-nz)
   def d=read_f(q,8)*nx+read_f(q,9)*ny+read_f(q,10)*nz
   def ox=read_f(w,a)+nx*d,oy=read_f(w,a+1)+ny*d,oz=read_f(w,a+2)+nz*d
   contact_basis(q,nx,ny,nz)
   mut i=0
   while i<3 {
      def k=face+3*i
      def x=read_f(tree,k)-ox,y=read_f(tree,k+1)-oy,z=read_f(tree,k+2)-oz
      write_f(q,64+2*i,x*read_f(q,32)+y*read_f(q,33)+z*read_f(q,34))
      write_f(q,65+2*i,x*read_f(q,35)+y*read_f(q,36)+z*read_f(q,37))
      i+=1
   }
   def n=_clip_shape(w,a,q,3,ox,oy,oz)
   ;; Keep the origin outside the clipping scratch and temporary mesh hull.
   write_f(q,1500,ox) write_f(q,1501,oy) write_f(q,1502,oz)
   n
}

;; Centre of pressure of a patch carrying the load body: its centre
;; projected onto the support, clamped into the clipped patch. Inside the
;; patch the normal passes through the centre (no torque; the patch moment
;; rows hold the face square); clamped to an edge it pivots the body over
;; that edge.
fn _pressure(ptr w,int j,int load,ptr q) {
   _mesh_resultant(w,j,q,read_f(w,load),read_f(w,load+1),read_f(w,load+2))
}

fn _mesh_resultant(ptr w,int j,ptr q,f64 x,f64 y,f64 z) {
   ;; Distributed support may move under the load within the clipped patch.
   ;; A triangle seam must not turn a centred box into an off-centre load.
   def n=point_count(w,j)
   mut px=contact_point(w,j,0,0),py=contact_point(w,j,0,1),pz=contact_point(w,j,0,2)
   if n==2 {
      def dx=contact_point(w,j,1,0)-px,dy=contact_point(w,j,1,1)-py,dz=contact_point(w,j,1,2)-pz
      def t=low(1.0,high(0.0,((x-px)*dx+(y-py)*dy+(z-pz)*dz)/high(1e-20,dx*dx+dy*dy+dz*dz)))
      px+=t*dx py+=t*dy pz+=t*dz
   } elif n>=3 {
      mut best=1e30
      mut a=0
      while a<n-2 {
         mut b=a+1
         while b<n-1 {
            mut c=b+1
            while c<n {
               def d=narrow.closest(q,x,y,z,contact_point(w,j,a,0),contact_point(w,j,a,1),contact_point(w,j,a,2),
                  contact_point(w,j,b,0),contact_point(w,j,b,1),contact_point(w,j,b,2),contact_point(w,j,c,0),contact_point(w,j,c,1),contact_point(w,j,c,2))
               if d<best { best=d px=x-read_f(q,28) py=y-read_f(q,29) pz=z-read_f(q,30) }
               c+=1
            }
            b+=1
         }
         a+=1
      }
   }
   write_f(q,0,px) write_f(q,1,py) write_f(q,2,pz)
}

fn _lever(ptr w,int a,int j,int dst,f64 x,f64 y,f64 z) f64 {
   if read_f(w,a+6)==0.0 && read_f(w,a+47)==0.0 { memset(w+8*dst,0,48) return 0.0 }
   def u,v,t=x-read_f(w,a),y-read_f(w,a+1),z-read_f(w,a+2)
   def nx,ny,nz=read_f(w,j+2),read_f(w,j+3),read_f(w,j+4)
   def rx,ry,rz=v*nz-t*ny,t*nx-u*nz,u*ny-v*nx
   write_f(w,dst,rx) write_f(w,dst+1,ry) write_f(w,dst+2,rz)
   def q=arena.scratch(w)
   gjk.rotate(w,a,q,8,rx,ry,rz,true)
   gjk.rotate(w,a,w,dst+3,read_f(q,8)*read_f(w,a+27),read_f(q,9)*read_f(w,a+28),read_f(q,10)*read_f(w,a+29))
   _dot_plane(w,dst+3,rx,ry,rz)
}

;; I^-1 (r x d) for an arbitrary direction d at the arm r = (u,v,t):
;; writes r x d at dst and I^-1 (r x d) at dst+3, returns their dot.
fn _arm(ptr w,int a,int dst,f64 u,f64 v,f64 t,f64 dx,f64 dy,f64 dz) f64 {
   def rx,ry,rz=v*dz-t*dy,t*dx-u*dz,u*dy-v*dx
   write_f(w,dst,rx) write_f(w,dst+1,ry) write_f(w,dst+2,rz)
   def q=arena.scratch(w)
   gjk.rotate(w,a,q,8,rx,ry,rz,true)
   gjk.rotate(w,a,w,dst+3,read_f(q,8)*read_f(w,a+27),read_f(q,9)*read_f(w,a+28),read_f(q,10)*read_f(w,a+29))
   _dot_plane(w,dst+3,rx,ry,rz)
}

;; I^-1 d in world space for a unit direction d, written at dst; returns d . I^-1 d.
fn _inverse(ptr w,int a,int dst,f64 dx,f64 dy,f64 dz) f64 {
   def q=arena.scratch(w)
   gjk.rotate(w,a,q,8,dx,dy,dz,true)
   gjk.rotate(w,a,w,dst,read_f(q,8)*read_f(w,a+27),read_f(q,9)*read_f(w,a+28),read_f(q,10)*read_f(w,a+29))
   _dot_plane(w,dst,dx,dy,dz)
}

;; How far the patch reaches from the pressure point c along d, on its
;; shorter side: the arm the support has to resist a moment about n x d.
fn _reach(ptr w,int j,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz) f64 {
   def n=point_count(w,j)
   if n<2 { return 0.0 }
   mut lo,hi=1e30,-1e30
   mut i=0
   while i<n {
      def s=(contact_point(w,j,i,0)-x)*dx+(contact_point(w,j,i,1)-y)*dy+(contact_point(w,j,i,2)-z)*dz
      lo=low(lo,s) hi=high(hi,s)
      i+=1
   }
   high(0.0,low(hi,-lo))
}

;; Friction acts where the normal does. Slots 46..48 hold the first
;; tangent t1 (t2 = n x t1); 49..72 the arm rows r x t and I^-1 (r x t)
;; for (A,t1), (B,t1), (A,t2), (B,t2); 73, 74 and 14 the diagonal and
;; cross entries of the inverse tangent mass. Slot 73 > 0 turns on friction torque.
;;
;; A patch also resists tilting, as a real face does through its spread
;; load, up to N times its reach from the pressure point: slots 75..86 are
;; I^-1 t1 and I^-1 t2 for A and B, 87/88 the inverse angular masses about
;; t1/t2, 89/90 the reaches across those axes, 91..93 the stored moment;
;; 94..102 the same for torsion about n (I^-1 n for A and B, inverse
;; mass, arm, stored impulse).
;; A box on an edge has no reach across the edge, so it tips freely; a
;; resting face holds its box square without a torque from tiny drift.
fn _tangent_rows(ptr w,int j,int a,int b,f64 x,f64 y,f64 z) {
   def nx,ny,nz=read_f(w,j+2),read_f(w,j+3),read_f(w,j+4)
   def q=arena.scratch(w)
   contact_basis(q,nx,ny,nz)
   def t1x,t1y,t1z=read_f(q,32),read_f(q,33),read_f(q,34)
   def t2x,t2y,t2z=ny*t1z-nz*t1y,nz*t1x-nx*t1z,nx*t1y-ny*t1x
   write_f(w,j+46,t1x) write_f(w,j+47,t1y) write_f(w,j+48,t1z)
   mut k1,k2=read_f(w,a+6)+read_f(w,b+6),read_f(w,a+6)+read_f(w,b+6)
   mut m1,m2=0.0,0.0
   if read_f(w,a+6)==0.0 { memset(w+8*(j+49),0,48) memset(w+8*(j+61),0,48) memset(w+8*(j+75),0,24) memset(w+8*(j+81),0,24) } else {
      def u,v,t=x-read_f(w,a),y-read_f(w,a+1),z-read_f(w,a+2)
      k1+=_arm(w,a,j+49,u,v,t,t1x,t1y,t1z)
      k2+=_arm(w,a,j+61,u,v,t,t2x,t2y,t2z)
      m1+=_inverse(w,a,j+75,t1x,t1y,t1z)
      m2+=_inverse(w,a,j+81,t2x,t2y,t2z)
   }
   if read_f(w,b+6)==0.0 { memset(w+8*(j+55),0,48) memset(w+8*(j+67),0,48) memset(w+8*(j+78),0,24) memset(w+8*(j+84),0,24) } else {
      def u,v,t=x-read_f(w,b),y-read_f(w,b+1),z-read_f(w,b+2)
      k1+=_arm(w,b,j+55,u,v,t,t1x,t1y,t1z)
      k2+=_arm(w,b,j+67,u,v,t,t2x,t2y,t2z)
      m1+=_inverse(w,b,j+78,t1x,t1y,t1z)
      m2+=_inverse(w,b,j+84,t2x,t2y,t2z)
   }
   ;; An off-centre impulse in one tangent also changes speed along the
   ;; other. Invert the symmetric 2x2 contact mass once per manifold.
   ;; Slot 14 is the cross term on a live row. Only the separate warm
   ;; cache uses that offset as a link. Keep the 103-double row layout.
   def f64 cross=_dot_plane(w,j+64,read_f(w,j+49),read_f(w,j+50),read_f(w,j+51))+
   _dot_plane(w,j+70,read_f(w,j+55),read_f(w,j+56),read_f(w,j+57))
   def f64 det=k1*k2-cross*cross
   if det>1e-10*k1*k2 {
      write_f(w,j+73,k2/det) write_f(w,j+74,k1/det) write_f(w,j+14,-cross/det)
   } elif k1>0.0 && k2>0.0 {
      ;; Near singular: under-relax the two diagonal estimates.
      write_f(w,j+73,0.5/k1) write_f(w,j+74,0.5/k2)
   }
   ;; A moment about t1 tilts the patch along t2, so its arm is the reach along t2.
   def r1,r2=_reach(w,j,x,y,z,t2x,t2y,t2z),_reach(w,j,x,y,z,t1x,t1y,t1z)
   write_f(w,j+87,m1>1e-12 && r1>0.0 ? m1 : 0.0) write_f(w,j+88,m2>1e-12 && r2>0.0 ? m2 : 0.0)
   write_f(w,j+89,r1) write_f(w,j+90,r2)
   ;; Spin about n meets the patch's torsional friction: mu N times the
   ;; mean lever of a spread load, about 0.38 of the two reaches summed.
   mut m3=0.0
   if read_f(w,a+6)==0.0 { memset(w+8*(j+94),0,24) } else { m3+=_inverse(w,a,j+94,nx,ny,nz) }
   if read_f(w,b+6)==0.0 { memset(w+8*(j+97),0,24) } else { m3+=_inverse(w,b,j+97,nx,ny,nz) }
   def arm=0.38*(r1+r2)
   write_f(w,j+100,m3>1e-12 && arm>0.0 ? m3 : 0.0) write_f(w,j+101,arm)
}

fn _balanced(ptr w,int top,int j,f64 x,f64 z) bool {
   ;; Adjacent supports can carry a bridge even when neither patch alone
   ;; spans its centre. Intersect the segment between closest points with
   ;; the load axis. Only search on overhang, never on a centred stack.
   def u=low(contact_point(w,j,2,0),high(contact_point(w,j,0,0),x))-x
   def v=low(contact_point(w,j,2,2),high(contact_point(w,j,0,2),z))-z
   if u*u+v*v<1e-14 { return true }
   mut k=arena.contact(w,0)
   while k<j {
      if point_count(w,k)==4 && (int(read_f(w,k+12)) & 65535)==6 && read_f(w,k+13)==0.0 && read_f(w,k+3)*read_f(w,k+3)>0.99999 &&
      int(read_f(w,k+(read_f(w,k+3)>0.0 ? 0 : 1)))==top {
         def a=low(contact_point(w,k,2,0),high(contact_point(w,k,0,0),x))-x
         def b=low(contact_point(w,k,2,2),high(contact_point(w,k,0,2),z))-z
         def cross=u*b-v*a
         if u*a+v*b<=0.0 && cross*cross<1e-12 {
            write_f(w,k+44,0.0) write_f(w,k+73,0.0) write_f(w,k+87,0.0) write_f(w,k+88,0.0) write_f(w,k+100,0.0)
            return true
         }
      }
      k+=arena.CONTACT
   }
   false
}

fn _project_friction(ptr w,int j) {
   ;; Cached impulses are in world space. As a normal turns, the old
   ;; tangent can otherwise deliver a spurious kick along the new normal.
   def f64 x,y,z=read_f(w,j+7),read_f(w,j+8),read_f(w,j+9)
   if x==0.0 && y==0.0 && z==0.0 { return }
   def f64 nx,ny,nz=read_f(w,j+2),read_f(w,j+3),read_f(w,j+4)
   def f64 d=x*nx+y*ny+z*nz
   def f64 u,v,t=x-d*nx,y-d*ny,z-d*nz
   def f64 limit=read_f(w,j+10)*read_f(w,j+6)
   def f64 mag=u*u+v*v+t*t
   def f64 scale=mag>limit*limit ? limit/sqrt(mag) : 1.0
   write_f(w,j+7,u*scale) write_f(w,j+8,v*scale) write_f(w,j+9,t*scale)
}

fn prepare_patch(ptr w,int j,int ca,int cb) {
   _project_friction(w,j)
   ;; Slots 32..43 are r cross n and I^-1 (r cross n) for A and B.
   ;; Slot 44 is the angular contribution to the inverse effective mass.
   ;; Slots 46..102 carry the same arm for friction and the patch moment (_tangent_rows).
   write_f(w,j+14,0.0) write_f(w,j+44,0.0) write_f(w,j+45,0.0) write_f(w,j+73,0.0) write_f(w,j+87,0.0) write_f(w,j+88,0.0) write_f(w,j+100,0.0)
   if cb==arena.body(0) && point_count(w,j)==0 { return }
   def ta,tb=int(read_f(w,ca+10)),int(read_f(w,cb+10))
   if (ta==arena.FIELD || tb==arena.FIELD) && point_count(w,j)==0 { return }
   def a,b=int(read_f(w,j)),int(read_f(w,j+1))
   if ta==arena.SPHERE && tb==arena.SPHERE && a==ca && b==cb { return }
   ;; A resting face supports a distributed load. Using a single centroid
   ;; would turn a tiny tangential drift into a torque on the whole stack.
   ;; Permit the resultant to move under the load while its projection
   ;; stays inside the actual clipped support rectangle.
   if point_count(w,j)==4 && ta==arena.BOX && tb==arena.BOX && (int(read_f(w,j+12)) & 65535)==6 &&
   a==ca && b==cb && read_f(w,j+3)*read_f(w,j+3)>0.99999 &&
   read_f(w,a+47)==0.0 && read_f(w,b+47)==0.0 {
      def top=read_f(w,j+3)>0.0 ? a : b
      def x,z=read_f(w,top),read_f(w,top+2)
      if _balanced(w,top,j,x,z) {
         ;; Negative 73 tags an exact vertical, torque-free box support.
         ;; Even a slight tilt needs a full 3D tangent projection.
         if read_f(w,j+2)==0.0 && read_f(w,j+4)==0.0 && read_f(w,j+3)*read_f(w,j+3)==1.0 {
            write_f(w,j+73,-1.0)
         }
         return
      }
   }
   mut x,y,z=0.0,0.0,0.0
   if cb==arena.body(0) {
      def q=arena.scratch(w)
      _pressure(w,j,a,q)
      x=read_f(q,0) y=read_f(q,1) z=read_f(q,2)
   } elif ta==arena.SPHERE || tb==arena.SPHERE {
      def c=ta==arena.SPHERE ? ca : cb
      x=read_f(w,c) y=read_f(w,c+1) z=read_f(w,c+2)
   } else {
      if point_count(w,j)==0 && ta!=arena.CAPSULE && tb!=arena.CAPSULE {
         _polytope(w,j,ca,cb,arena.scratch(w))
      }
      if point_count(w,j)==0 { return }
      ;; The load is the body resting on the other: the one the normal
      ;; points up toward, unless that one cannot move.
      mut load=read_f(w,j+3)>=0.0 ? a : b
      if read_f(w,load+6)==0.0 { load=load==a ? b : a }
      def q=arena.scratch(w)
      _pressure(w,j,load,q)
      x=read_f(q,0) y=read_f(q,1) z=read_f(q,2)
   }
   def ka=_lever(w,a,j,j+32,x,y,z)
   def kb=_lever(w,b,j,j+38,x,y,z)
   if ka+kb>1e-10 || (read_f(w,a+11)==2.0 && read_f(w,a+47)>0.0) || (read_f(w,b+11)==2.0 && read_f(w,b+47)>0.0) {
      write_f(w,j+44,high(1e-15,ka+kb))
   }
   ;; Spheres roll through their own radius arm in the solver.
   if ta!=arena.SPHERE && tb!=arena.SPHERE && (read_f(w,a+6)>0.0 || read_f(w,b+6)>0.0) { _tangent_rows(w,j,a,b,x,y,z) }
}
