;; Solid voxel chunks are compounds of exact box colliders. A component's
;; owner carries its centre of mass, inertia and rigid motion; each child
;; retains its original grid coordinate, even after successive cuts.
;; All topology work uses one caller-owned scratch allocation.
module core.math.physics.voxel(
   create, release, spawn, cut, component_count, component_handle, cell_handle, cell_count, applies, sat,
   witness, diagonal_gap
)
use core
use core.math.physics.storage as st
use core.math (sqrt)
use core.math.physics.convex as convex
use core.math.physics.bvh (read_f,write_f,low,high)

@inline
fn _read(ptr p,int i) int { load64_i(p,8*i) }

@inline
fn _write(ptr p,int i,int value) { store64_i(p,value,8*i) }

fn _queue(ptr p) int { 4+3*_read(p,0) }
fn _ends(ptr p) int { 4+4*_read(p,0) }
fn _roots(ptr p) int { 4+5*_read(p,0) }
fn _table(ptr p) int { 4+6*_read(p,0) }

fn create(int capacity=4096) ptr {
   "Reserve scratch for at most capacity occupied cells, not the grid volume."
   if capacity<1 || capacity>32768 { return 0 }
   mut slots=2
   while slots<2*capacity { slots*=2 }
   def p=malloc(8*(4+6*capacity+slots))
   if !p { return 0 }
   _write(p,0,capacity) _write(p,1,slots-1)
   _write(p,2,0) _write(p,3,0)
   p
}

fn release(ptr p) { if p { free(p) } }

fn component_count(ptr p) int { p ? _read(p,3) : 0 }

fn component_handle(ptr p,int i) int {
   if !p || i<0 || i>=component_count(p) { return 0 }
   _read(p,_roots(p)+i)
}

fn _clear(ptr p) {
   _write(p,2,0) _write(p,3,0)
   memset(p+8*_table(p),0,8*(_read(p,1)+1))
}

;; Coordinates are padded by one, so adding a face-neighbor offset can
;; never wrap into another row. Key zero is never a real cell.
fn _key(int x,int y,int z) int { (x+1)+((y+1)<<10)+((z+1)<<20) }
fn _coord(int key,int axis) f64 { float((key>>(10*axis))&1023)-0.5 }
fn _record(int i) int { 4+3*i }

fn _slot(ptr p,int key) int {
   def mask=_read(p,1)
   def base=_table(p)
   mut h=((key^(key>>13))*2654435761)&mask
   while true {
      def i=_read(p,base+h)
      if i==0 || _read(p,_record(i-1))==key { return base+h }
      h=(h+1)&mask
   }
   0
}

fn _insert(ptr p,int key,int handle) bool {
   def n=_read(p,2)
   if n>=_read(p,0) { return false }
   def slot=_slot(p,key)
   if _read(p,slot)!=0 { return false }
   def j=_record(n)
   _write(p,j,key) _write(p,j+1,handle) _write(p,j+2,0)
   _write(p,slot,n+1)
   _write(p,2,n+1)
   true
}

fn _components(ptr p) int {
   ;; BFS appends each cell once. Consecutive queue intervals then contain
   ;; all cells of one connected component; no recursion or per-cell heap.
   def queue=_queue(p)
   def ends=_ends(p)
   def n=_read(p,2)
   mut i,tail,components=0,0,0
   while i<n {
      if _read(p,_record(i)+2)==0 {
         components+=1
         mut head=tail
         _write(p,_record(i)+2,components)
         _write(p,queue+tail,i) tail+=1
         while head<tail {
            def at=_record(_read(p,queue+head))
            def key=_read(p,at)
            mut side=0
            while side<6 {
               def delta=(1<<(10*(side>>1)))*((side&1)==0 ? -1 : 1)
               def neighbor=_read(p,_slot(p,key+delta))
               if neighbor>0 {
                  def r=_record(neighbor-1)
                  if _read(p,r+2)==0 {
                     _write(p,r+2,components)
                     _write(p,queue+tail,neighbor-1) tail+=1
                  }
               }
               side+=1
            }
            head+=1
         }
         _write(p,ends+components-1,tail)
      }
      i+=1
   }
   components
}

fn cell_handle(ptr w,int root,int x,int y,int z) int {
   "Return the current generation handle of a cell in a component, or zero."
   if !w || x<0 || x>1021 || y<0 || y>1021 || z<0 || z>1021 { return 0 }
   def owner=st.resolve(w,root)
   if !owner || int(read_f(w,owner+10))!=st.COMPOUND { return 0 }
   def tag=float(-2-_key(x,y,z))
   mut a=st.body(1)
   while a<=st.body(st.body_count(w)) {
      if int(read_f(w,a+36))==root && read_f(w,a+41)==tag { return st.handle_for(w,a) }
      a+=st.BODY
   }
   0
}

fn cell_count(ptr w,int root) int {
   if !w { return 0 }
   def owner=st.resolve(w,root)
   if !owner || int(read_f(w,owner+10))!=st.COMPOUND { return 0 }
   mut a=st.body(1)
   mut n=0
   while a<=st.body(st.body_count(w)) {
      if int(read_f(w,a+36))==root && read_f(w,a+41)< -1.0 { n+=1 }
      a+=st.BODY
   }
   n
}

fn _install(ptr w,ptr p,int components,int existing,f64 h,f64 cell_mass,
   f64 ox,f64 oy,f64 oz,f64 friction,f64 bounce) {
   def source=existing ? st.resolve(w,existing) : 0
   def q=st.scratch(w)
   def sx,sy,sz=source ? read_f(w,source) : ox,source ? read_f(w,source+1) : oy,source ? read_f(w,source+2) : oz
   def vx,vy,vz=source ? read_f(w,source+3) : 0.0,source ? read_f(w,source+4) : 0.0,source ? read_f(w,source+5) : 0.0
   def wx,wy,wz=source ? read_f(w,source+20) : 0.0,source ? read_f(w,source+21) : 0.0,source ? read_f(w,source+22) : 0.0
   def group,mask=source ? read_f(w,source+34) : 1.0,source ? read_f(w,source+35) : 65535.0
   def queue=_queue(p)
   def ends=_ends(p)
   def half=h*0.5
   mut first,c=0,0
   while c<components {
      def end=_read(p,ends+c)
      def n=float(end-first)
      mut x,y,z=0.0,0.0,0.0
      mut lx,ly,lz=1e30,1e30,1e30
      mut hx,hy,hz=-1e30,-1e30,-1e30
      mut i=first
      while i<end {
         def key=_read(p,_record(_read(p,queue+i)))
         def u,v,t=_coord(key,0),_coord(key,1),_coord(key,2)
         x+=u y+=v z+=t
         lx=low(lx,u) ly=low(ly,v) lz=low(lz,t)
         hx=high(hx,u) hy=high(hy,v) hz=high(hz,t)
         i+=1
      }
      x/=n y/=n z/=n
      def ex,ey,ez=h*high(x-lx,hx-x)+half,h*high(y-ly,hy-y)+half,h*high(z-lz,hz-z)+half
      mut px,py,pz=ox+h*x,oy+h*y,oz+h*z
      if source {
         convex.rotate(w,source,q,0,h*x,h*y,h*z)
         px=ox+read_f(q,0) py=oy+read_f(q,1) pz=oz+read_f(q,2)
      }
      def mass=cell_mass*n
      def root=c==0 && existing ? existing : st.add_body(w,st.DYNAMIC,st.COMPOUND,px,py,pz,ex,ey,ez,mass,friction,bounce)
      def a=st.resolve(w,root)
      write_f(w,a,px) write_f(w,a+1,py) write_f(w,a+2,pz)
      write_f(w,a+6,1.0/mass)
      write_f(w,a+7,ex) write_f(w,a+8,ey) write_f(w,a+9,ez)
      write_f(w,a+34,group) write_f(w,a+35,mask)
      if source {
         ;; A fragment inherits the original velocity at its new COM,
         ;; including the tangential velocity from the original rotation.
         def u,v,t=px-sx,py-sy,pz-sz
         write_f(w,a+3,vx+wy*t-wz*v)
         write_f(w,a+4,vy+wz*u-wx*t)
         write_f(w,a+5,vz+wx*v-wy*u)
         write_f(w,a+20,wx) write_f(w,a+21,wy) write_f(w,a+22,wz)
         if a!=source { memcpy(w+8*(a+23),w+8*(source+23),32) }
      }
      ;; The arena stores diagonal local inertia. Include each cube's own
      ;; inertia and the parallel-axis contribution about the new COM.
      mut ix,iy,iz=n*h*h/6.0,n*h*h/6.0,n*h*h/6.0
      i=first
      while i<end {
         def rec=_record(_read(p,queue+i))
         def key=_read(p,rec)
         def u,v,t=h*(_coord(key,0)-x),h*(_coord(key,1)-y),h*(_coord(key,2)-z)
         ix+=v*v+t*t iy+=u*u+t*t iz+=u*u+v*v
         def id=existing ? _read(p,rec+1) : st.add_shape(w,root,st.BOX,u,v,t,half,half,half)
         def b=st.resolve(w,id)
         write_f(w,b+36,float(root))
         write_f(w,b+41,float(-2-key))
         write_f(w,b+42,u) write_f(w,b+43,v) write_f(w,b+44,t)
         write_f(w,b+34,group) write_f(w,b+35,mask)
         convex.sync_compound(w,b,a,q)
         i+=1
      }
      write_f(w,a+27,1.0/(cell_mass*ix))
      write_f(w,a+28,1.0/(cell_mass*iy))
      write_f(w,a+29,1.0/(cell_mass*iz))
      st.wake(w,a)
      _write(p,_roots(p)+c,root)
      first=end c+=1
   }
   _write(p,3,components)
}

fn spawn(ptr w,ptr p,ptr cells,int bytes,int nx,int ny,int nz,
   f64 ox,f64 oy,f64 oz,f64 h,f64 cell_mass=1.0,f64 friction=0.65,f64 bounce=0.0) int {
   "Spawn solid occupied bytes (X fastest). Origin is the lower grid corner. Return component count or -1 without mutation."
   if !w || !p { return -1 }
   _clear(p)
   if !cells || nx<1 || nx>1022 || ny<1 || ny>1022 || nz<1 || nz>1022 ||
   nx*ny*nz>bytes || nx*ny*nz>16777216 || !(h>=0.00001 && h<=1000000.0) ||
   !(cell_mass>1e-12 && cell_mass<=1e12) { return -1 }
   mut z=0
   while z<nz {
      mut y=0
      while y<ny {
         mut x=0
         while x<nx {
            if load8(cells,x+nx*(y+ny*z))!=0 && !_insert(p,_key(x,y,z),0) { return -1 }
            x+=1
         }
         y+=1
      }
      z+=1
   }
   def n=_read(p,2)
   def components=_components(p)
   if st.body_count(w)+n+components>st.capacity(w) { return -1 }
   _install(w,p,components,0,h,cell_mass,ox,oy,oz,friction,bounce)
   components
}

fn cut(ptr w,ptr p,int root,int cell) int {
   "Remove one cell and split its remaining six-connected components. Keep the original root for the first fragment; zero means fully destroyed."
   if !w || !p { return -1 }
   _clear(p)
   def a,b=st.resolve(w,root),st.resolve(w,cell)
   if !a || !b || int(read_f(w,a+10))!=st.COMPOUND || read_f(w,a+6)<=0.0 ||
   int(read_f(w,b+36))!=root || read_f(w,b+41)>= -1.0 { return -1 }
   ;; Recentring a jointed rigid body also requires moving its anchors.
   ;; Reject this edit until that operation is supported.
   mut i=0
   while i<st.joint_count(w) {
      def j=st.joint(w,i)
      def u,v=st.resolve(w,int(read_f(w,j))),st.resolve(w,int(read_f(w,j+1)))
      if (u && st.owner_row(w,u)==a) || (v && st.owner_row(w,v)==a) { return -1 }
      i+=1
   }
   def h=2.0*read_f(w,b+7)
   mut row=st.body(1)
   while row<=st.body(st.body_count(w)) {
      if int(read_f(w,row+36))==root {
         if int(read_f(w,row+10))!=st.BOX || read_f(w,row+41)>= -1.0 ||
         read_f(w,row+7)!=h*0.5 || read_f(w,row+8)!=h*0.5 || read_f(w,row+9)!=h*0.5 { return -1 }
         if row!=b && !_insert(p,-2-int(read_f(w,row+41)),st.handle_for(w,row)) { return -1 }
      }
      row+=st.BODY
   }
   def n=_read(p,2)
   def components=_components(p)
   if components==0 {
      _ = st.erase_body(w,root)
      return 0
   }
   ;; Account for the removed cell before reserving any new owners. Failure
   ;; leaves both topology and generation handles untouched.
   if st.body_count(w)+components-2>st.capacity(w) { return -1 }
   def key=-2-int(read_f(w,b+41))
   def q=st.scratch(w)
   convex.rotate(w,a,q,0,read_f(w,b+42)-h*_coord(key,0),read_f(w,b+43)-h*_coord(key,1),read_f(w,b+44)-h*_coord(key,2))
   def ox,oy,oz=read_f(w,a)+read_f(q,0),read_f(w,a+1)+read_f(q,1),read_f(w,a+2)+read_f(q,2)
   def mass=1.0/(read_f(w,a+6)*float(n+1))
   def friction,bounce=read_f(w,a+12),read_f(w,a+13)
   _ = st.erase_body(w,cell)
   _install(w,p,components,root,h,mass,ox,oy,oz,friction,bounce)
   components
}

;; Exact separating-axis feature selection for oriented voxel BOX pairs.
;; Unlike an EPA normal near a degenerate simplex, a selected edge axis
;; identifies the two actual supporting line segments. No heap allocation.
fn _abs(f64 x) f64 { x<0.0 ? -x : x }
fn _clamp(f64 x,f64 e) f64 { low(e,high(-e,x)) }
fn _voxel(ptr w,int a) bool { read_f(w,a+36)>0.0 && read_f(w,a+41)< -1.0 }

fn applies(ptr w,int a,int b) bool {
   int(read_f(w,a+10))==st.BOX && int(read_f(w,b+10))==st.BOX &&
      (_voxel(w,a) || _voxel(w,b)) &&
      (_abs(read_f(w,a+26))<0.9999999 || _abs(read_f(w,b+26))<0.9999999)
}

fn diagonal_gap(ptr w,int a,int b,ptr q) f64 {
   ;; AABB edges and corners separated on multiple axes have a Euclidean
   ;; gap, rather than the largest axis gap. Keep actual closest intervals
   ;; so speculative contacts have the correct normal and torque arm.
   if int(read_f(w,a+10))!=st.BOX || int(read_f(w,b+10))!=st.BOX ||
      !(_voxel(w,a) || _voxel(w,b)) ||
      _abs(read_f(w,a+26))<0.9999999 || _abs(read_f(w,b+26))<0.9999999 { return -1.0 }
   mut mask=0
   mut squared=0.0
   mut i=0
   while i<3 {
      def alo=read_f(w,a+i)-read_f(w,a+7+i)
      def ahi=read_f(w,a+i)+read_f(w,a+7+i)
      def blo=read_f(w,b+i)-read_f(w,b+7+i)
      def bhi=read_f(w,b+i)+read_f(w,b+7+i)
      mut d=0.0
      mut center=0.0
      mut span=0.0
      if alo>bhi { d=alo-bhi center=(alo+bhi)*0.5 }
      elif blo>ahi { d=ahi-blo center=(ahi+blo)*0.5 }
      else {
         center=(high(alo,blo)+low(ahi,bhi))*0.5
         span=(low(ahi,bhi)-high(alo,blo))*0.5
      }
      if d!=0.0 { mask=mask|(1<<i) squared+=d*d }
      write_f(q,i,d)
      write_f(q,40+i,center)
      write_f(q,43+i,span)
      i+=1
   }
   if mask!=3 && mask!=5 && mask!=6 && mask!=7 { return -1.0 }
   def gap=sqrt(squared)
   i=0
   while i<3 { write_f(q,i,read_f(q,i)/gap) i+=1 }
   write_f(q,3,float(mask))
   gap
}

fn _basis(ptr w,int a,ptr q,int offset) {
   convex.rotate(w,a,q,offset,1.0,0.0,0.0)
   convex.rotate(w,a,q,offset+3,0.0,1.0,0.0)
   convex.rotate(w,a,q,offset+6,0.0,0.0,1.0)
}

fn _radius(ptr w,int a,ptr q,int offset,f64 x,f64 y,f64 z) f64 {
   mut r=0.0
   mut i=0
   while i<3 {
      def k=offset+3*i
      r+=read_f(w,a+7+i)*_abs(x*read_f(q,k)+y*read_f(q,k+1)+z*read_f(q,k+2))
      i+=1
   }
   r
}

fn sat(ptr w,int a,int b,ptr q) f64 {
   "Return maximum signed separation on the 15 OBB axes; q[0..2] is B-to-A normal and q[3] the stable feature index."
   _basis(w,a,q,1024) _basis(w,b,q,1033)
   def dx,dy,dz=read_f(w,a)-read_f(w,b),read_f(w,a+1)-read_f(w,b+1),read_f(w,a+2)-read_f(w,b+2)
   def tolerance=1e-8*high(read_f(w,a+7),read_f(w,b+7))
   mut gap= -1e30
   mut i=0
   while i<15 {
      mut x,y,z=0.0,0.0,0.0
      if i<6 {
         def k=1024+3*i
         x=read_f(q,k) y=read_f(q,k+1) z=read_f(q,k+2)
      } else {
         def u=1024+3*int((i-6)/3)
         def v=1033+3*((i-6)%3)
         x=read_f(q,u+1)*read_f(q,v+2)-read_f(q,u+2)*read_f(q,v+1)
         y=read_f(q,u+2)*read_f(q,v)-read_f(q,u)*read_f(q,v+2)
         z=read_f(q,u)*read_f(q,v+1)-read_f(q,u+1)*read_f(q,v)
      }
      def length=sqrt(x*x+y*y+z*z)
      if length>1e-7 {
         x/=length y/=length z/=length
         def d=dx*x+dy*y+dz*z
         def separation=_abs(d)-_radius(w,a,q,1024,x,y,z)-_radius(w,b,q,1033,x,y,z)
         ;; A near-parallel edge axis can duplicate a face axis. Preserve
         ;; the earlier face feature for ties instead of creating jitter.
         if separation>gap+tolerance {
            gap=separation
            def s=d<0.0 ? -1.0 : 1.0
            write_f(q,0,x*s) write_f(q,1,y*s) write_f(q,2,z*s)
            write_f(q,3,float(i))
         }
      }
      i+=1
   }
   gap
}

fn _edge_center(ptr w,int a,ptr q,int out,int axis,f64 x,f64 y,f64 z) {
   convex.rotate(w,a,q,16,x,y,z,true)
   def u=axis==0 ? 0.0 : (read_f(q,16)<0.0 ? -1.0 : 1.0)*read_f(w,a+7)
   def v=axis==1 ? 0.0 : (read_f(q,17)<0.0 ? -1.0 : 1.0)*read_f(w,a+8)
   def t=axis==2 ? 0.0 : (read_f(q,18)<0.0 ? -1.0 : 1.0)*read_f(w,a+9)
   convex.rotate(w,a,q,out,u,v,t)
   write_f(q,out,read_f(q,out)+read_f(w,a))
   write_f(q,out+1,read_f(q,out+1)+read_f(w,a+1))
   write_f(q,out+2,read_f(q,out+2)+read_f(w,a+2))
}

fn _edge_witness(ptr w,int a,int b,ptr q,int feature,f64 nx,f64 ny,f64 nz) bool {
   def aa=int((feature-6)/3)
   def bb=(feature-6)%3
   def ia=1024+3*aa
   def ib=1033+3*bb
   def ux,uy,uz=read_f(q,ia),read_f(q,ia+1),read_f(q,ia+2)
   def vx,vy,vz=read_f(q,ib),read_f(q,ib+1),read_f(q,ib+2)
   _edge_center(w,a,q,8,aa,-nx,-ny,-nz)
   _edge_center(w,b,q,11,bb,nx,ny,nz)
   def x,y,z=read_f(q,8)-read_f(q,11),read_f(q,9)-read_f(q,12),read_f(q,10)-read_f(q,13)
   def d=ux*vx+uy*vy+uz*vz
   def p=x*ux+y*uy+z*uz
   def r=x*vx+y*vy+z*vz
   def denom=1.0-d*d
   if denom<1e-12 { return false }
   def ha=read_f(w,a+7+aa)
   def hb=read_f(w,b+7+bb)
   mut s=_clamp((d*r-p)/denom,ha)
   mut t=_clamp(r+d*s,hb)
   s=_clamp(d*t-p,ha)
   t=_clamp(r+d*s,hb)
   ;; Midpoint of closest finite support segments, not infinite edge lines.
   write_f(q,40,0.5*(read_f(q,8)+s*ux+read_f(q,11)+t*vx))
   write_f(q,41,0.5*(read_f(q,9)+s*uy+read_f(q,12)+t*vy))
   write_f(q,42,0.5*(read_f(q,10)+s*uz+read_f(q,13)+t*vz))
   true
}

fn witness(ptr w,int a,int b,ptr q) bool {
   "For an edge-edge or vertex-face feature, write one contact midpoint at q[40..42]. Other face features retain clipped support patches."
   def feature=int(read_f(q,3))
   def nx,ny,nz=read_f(q,0),read_f(q,1),read_f(q,2)
   if feature>=6 { return _edge_witness(w,a,b,q,feature,nx,ny,nz) }
   def incident=feature<3 ? b : a
   def reference=feature<3 ? a : b
   def sign=feature<3 ? 1.0 : -1.0
   convex.rotate(w,incident,q,16,nx*sign,ny*sign,nz*sign,true)
   ;; A zero local component leaves an edge/face rather than one corner.
   if _abs(read_f(q,16))<1e-7 || _abs(read_f(q,17))<1e-7 || _abs(read_f(q,18))<1e-7 { return false }
   convex.support(w,incident,q,8,nx*sign,ny*sign,nz*sign)
   def x,y,z=read_f(w,incident)+read_f(q,8),read_f(w,incident+1)+read_f(q,9),read_f(w,incident+2)+read_f(q,10)
   convex.rotate(w,reference,q,20,x-read_f(w,reference),y-read_f(w,reference+1),z-read_f(w,reference+2),true)
   ;; Project to the actual selected reference face, including penetration.
   ;; For a vertex inside the reference, simple closest-box clamping would
   ;; leave the vertex in the interior, not on its support plane.
   def axis=feature%3
   def direction=feature<3 ? -1.0 : 1.0
   convex.rotate(w,reference,q,26,nx*direction,ny*direction,nz*direction,true)
   def u=axis==0 ? (read_f(q,26)<0.0 ? -1.0 : 1.0)*read_f(w,reference+7) : _clamp(read_f(q,20),read_f(w,reference+7))
   def v=axis==1 ? (read_f(q,27)<0.0 ? -1.0 : 1.0)*read_f(w,reference+8) : _clamp(read_f(q,21),read_f(w,reference+8))
   def t=axis==2 ? (read_f(q,28)<0.0 ? -1.0 : 1.0)*read_f(w,reference+9) : _clamp(read_f(q,22),read_f(w,reference+9))
   convex.rotate(w,reference,q,23,u,v,t)
   write_f(q,40,0.5*(x+read_f(w,reference)+read_f(q,23)))
   write_f(q,41,0.5*(y+read_f(w,reference+1)+read_f(q,24)))
   write_f(q,42,0.5*(z+read_f(w,reference+2)+read_f(q,25)))
   true
}
