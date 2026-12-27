;; Owned flat triangle BVH. Nodes are in preorder with a skip offset, so a
;; query needs no traversal stack. All offsets are in f64 elements.
module core.math.physics.bvh(create, destroy, attach, attachment, add, build, owned, above, move, active_edges, read_f, write_f, BVH_ROOT, stride, triangle, face, face_count, nodes, area, reset_box, grow, include_box, overlap, low, high)
use core
use core.tbuf (f64buf_load,f64buf_store)
use core.math (sqrt)

def int BVH_ROOT = 4
def int stride = 9
def int triangle = 14

@inline
fn read_f(ptr p, int i) f64 { f64buf_load(p,i) }

@inline
fn write_f(ptr p, int i, f64 x) { f64buf_store(p,i,x) }

@inline
fn low(f64 a, f64 b) f64 { a < b ? a : b }

@inline
fn high(f64 a, f64 b) f64 { a > b ? a : b }

fn face_count(ptr p) int { int(read_f(p,0)) }

fn nodes(ptr p) int { int(read_f(p,2)) }

@inline
fn face(ptr p, int i) int { int(read_f(p,3)) + triangle*i }

fn create(int capacity) ptr {
   "Reserve an owned triangle array. Call destroy after the last query."
   if capacity < 1 || capacity > 50000000 { return 0 }
   def base = BVH_ROOT+2*capacity*stride
   ;; A borrowed collision extension lives after the reserved faces. Keeping
   ;; it outside the serialized header preserves cached trees and face offsets.
   def p = malloc(8*(base+capacity*triangle+1))
   if !p { return 0 }
   write_f(p,0,0.0)
   write_f(p,1,float(capacity))
   write_f(p,2,0.0)
   write_f(p,3,float(base))
   store64(p,0,8*(base+capacity*triangle))
   p
}

fn destroy(ptr p) { if p { free(p) } }

fn attachment(ptr p) ptr {
   "Borrowed collision tree, never freed or serialized with its parent."
   p ? load64(p,8*face(p,int(read_f(p,1)))) : 0
}

fn attach(ptr p,ptr next) bool {
   "Replace a borrowed collision extension without moving existing faces. Detach before freeing it."
   if !p { return false }
   mut ptr at=next
   mut int count=0
   while at {
      if at==p || count>=64 { return false }
      at=attachment(at)
      count+=1
   }
   store64(p,next,8*face(p,int(read_f(p,1))))
   true
}

fn add(ptr p, f64 ax,f64 ay,f64 az, f64 bx,f64 by,f64 bz, f64 cx,f64 cy,f64 cz, int owner=0) bool {
   "Copy the three corners, unit face normal and source index. Ignore collapsed faces."
   def n = face_count(p)
   if n >= int(read_f(p,1)) { return false }
   def f64 ux,uy,uz = bx-ax,by-ay,bz-az
   def f64 vx,vy,vz = cx-ax,cy-ay,cz-az
   def f64 nx,ny,nz = uy*vz-uz*vy,uz*vx-ux*vz,ux*vy-uy*vx
   def f64 d = sqrt(nx*nx+ny*ny+nz*nz)
   if !(d>1e-14) { return false }
   def i = face(p,n)
   write_f(p,i,ax) write_f(p,i+1,ay) write_f(p,i+2,az)
   write_f(p,i+3,bx) write_f(p,i+4,by) write_f(p,i+5,bz)
   write_f(p,i+6,cx) write_f(p,i+7,cy) write_f(p,i+8,cz)
   write_f(p,i+9,nx/d) write_f(p,i+10,ny/d) write_f(p,i+11,nz/d)
   write_f(p,i+12,float(owner))
   write_f(p,i+13,7.0)
   write_f(p,0,float(n+1))
   true
}

fn reset_box(ptr p, int i) {
   mut a = 0
   while a<3 { write_f(p,i+a,1e30) write_f(p,i+a+3,-1e30) a+=1 }
}

@inline
fn grow(ptr p, int i, int axis, f64 x) {
   if x<read_f(p,i+axis) { write_f(p,i+axis,x) }
   if x>read_f(p,i+axis+3) { write_f(p,i+axis+3,x) }
}

fn include_box(ptr p,int i,ptr src,int k) {
   mut a=0
   while a<3 {
      write_f(p,i+a,low(read_f(p,i+a),read_f(src,k+a)))
      write_f(p,i+a+3,high(read_f(p,i+a+3),read_f(src,k+a+3)))
      a+=1
   }
}

fn area(ptr p,int i) f64 {
   def f64 x,y,z = read_f(p,i+3)-read_f(p,i),read_f(p,i+4)-read_f(p,i+1),read_f(p,i+5)-read_f(p,i+2)
   x*y+y*z+z*x
}

@inline
fn overlap(ptr p,int i,ptr q,int j) bool {
   read_f(p,i)<=read_f(q,j+3) && read_f(p,i+3)>=read_f(q,j) &&
   read_f(p,i+1)<=read_f(q,j+4) && read_f(p,i+4)>=read_f(q,j+1) &&
   read_f(p,i+2)<=read_f(q,j+5) && read_f(p,i+5)>=read_f(q,j+2)
}

@inline
fn _center(ptr p,int k,int a) f64 {
   (read_f(p,k+a)+read_f(p,k+a+3)+read_f(p,k+a+6))/3.0
}

;; Keep the first corner on equal comparisons (including signed zero).
@inline
fn _min3(f64 x,f64 y,f64 z) f64 {
   mut f64 v=1e30
   if x<v { v=x }
   if y<v { v=y }
   if z<v { v=z }
   v
}

@inline
fn _max3(f64 x,f64 y,f64 z) f64 {
   mut f64 v=-1e30
   if x>v { v=x }
   if y>v { v=y }
   if z>v { v=z }
   v
}

@inline
fn _bin_add(ptr b,int j,f64 lx,f64 ly,f64 lz,f64 hx,f64 hy,f64 hz) {
   if lx<read_f(b,j) { write_f(b,j,lx) }
   if ly<read_f(b,j+1) { write_f(b,j+1,ly) }
   if lz<read_f(b,j+2) { write_f(b,j+2,lz) }
   if hx>read_f(b,j+3) { write_f(b,j+3,hx) }
   if hy>read_f(b,j+4) { write_f(b,j+4,hy) }
   if hz>read_f(b,j+5) { write_f(b,j+5,hz) }
   write_f(b,j+6,read_f(b,j+6)+1.0)
}

;; Scan corners once instead of reloading them for each SAH axis.
;; All three sets of bins retain the original triangle iteration order.
fn _bins(ptr p,int node,int first,int end,ptr b,int step) {
   def f64 ox=read_f(p,node),oy=read_f(p,node+1),oz=read_f(p,node+2)
   def f64 sx=read_f(p,node+3)-ox,sy=read_f(p,node+4)-oy,sz=read_f(p,node+5)-oz
   def bool bx=sx>1e-10,by=sy>1e-10,bz=sz>1e-10
   mut int j=0
   while j<192 { reset_box(b,j) write_f(b,j+6,0.0) j+=8 }
   mut int k=face(p,first)
   def int stop=face(p,end)
   while k<stop {
      def f64 ax=read_f(p,k),ay=read_f(p,k+1),az=read_f(p,k+2)
      def f64 cx=read_f(p,k+3),cy=read_f(p,k+4),cz=read_f(p,k+5)
      def f64 ex=read_f(p,k+6),ey=read_f(p,k+7),ez=read_f(p,k+8)
      def f64 lx=_min3(ax,cx,ex),ly=_min3(ay,cy,ey),lz=_min3(az,cz,ez)
      def f64 hx=_max3(ax,cx,ex),hy=_max3(ay,cy,ey),hz=_max3(az,cz,ez)
      if bx {
         j=int(low(7.0,high(0.0,((ax+cx+ex)/3.0-ox)*8.0/sx)))*8
         _bin_add(b,j,lx,ly,lz,hx,hy,hz)
      }
      if by {
         j=64+int(low(7.0,high(0.0,((ay+cy+ey)/3.0-oy)*8.0/sy)))*8
         _bin_add(b,j,lx,ly,lz,hx,hy,hz)
      }
      if bz {
         j=128+int(low(7.0,high(0.0,((az+cz+ez)/3.0-oz)*8.0/sz)))*8
         _bin_add(b,j,lx,ly,lz,hx,hy,hz)
      }
      k+=triangle*step
   }
}

;; A large node picks its plane from an even sample of at most 4096 faces;
;; the partition below still moves every face.
;; Eight bins per axis and two scratch bounds shared by all recursion.
fn _split(ptr p,int node,int first,int end,ptr b) int {
   def int step=(end-first)>4096 ? (end-first)/4096 : 1
   def f64 count=float((end-first+step-1)/step)
   mut f64 best = area(p,node)*count
   mut int axis = -1
   mut f64 plane = 0.0
   _bins(p,node,first,end,b,step)
   mut int a = 0
   while a<3 {
      def f64 origin = read_f(p,node+a)
      def f64 span = read_f(p,node+a+3)-origin
      if span>1e-10 {
         def int base=a*64
         mut int j=0
         reset_box(b,192) reset_box(b,198)
         mut f64 n=0.0
         j=0
         while j<56 {
            include_box(b,192,b,base+j)
            n+=read_f(b,base+j+6)
            write_f(b,base+j+7,n>0.0 ? n*area(b,192) : 0.0)
            j+=8
         }
         n=0.0
         while j>0 {
            include_box(b,198,b,base+j)
            n+=read_f(b,base+j+6)
            def f64 cost=read_f(b,base+j-1)+n*area(b,198)
            if n>0.0 && n<count && cost<best {
               best=cost
               axis=a
               plane=origin+span*float(j)/64.0
            }
            j-=8
         }
      }
      a+=1
   }
   if axis<0 { return first }
   def int base=face(p,0)
   mut int l=first
   mut int r=end
   while l<r {
      def int i=base+triangle*l
      if _center(p,i,axis)<plane { l+=1 }
      else {
         r-=1
         def int j=base+triangle*r
         if i!=j {
            memcpy(b,p+i*8,112)
            memcpy(p+i*8,p+j*8,112)
            memcpy(p+j*8,b,112)
         }
      }
   }
   l
}

;; Node bounds accumulate in scalar registers and are written once.
fn _node_bounds(ptr p,int node,int first,int end) {
   mut f64 lx=1e30,ly=1e30,lz=1e30,hx=-1e30,hy=-1e30,hz=-1e30
   mut int k=face(p,first)
   def int stop=face(p,end)
   while k<stop {
      mut int i=0
      while i<9 {
         def f64 x=read_f(p,k+i),y=read_f(p,k+i+1),z=read_f(p,k+i+2)
         if x<lx { lx=x }
         if y<ly { ly=y }
         if z<lz { lz=z }
         if x>hx { hx=x }
         if y>hy { hy=y }
         if z>hz { hz=z }
         i+=3
      }
      k+=triangle
   }
   write_f(p,node,lx) write_f(p,node+1,ly) write_f(p,node+2,lz)
   write_f(p,node+3,hx) write_f(p,node+4,hy) write_f(p,node+5,hz)
}

fn _build(ptr p,int first,int end,int level,ptr b) {
   def int node=BVH_ROOT+nodes(p)*stride
   write_f(p,2,read_f(p,2)+1.0)
   _node_bounds(p,node,first,end)
   def int mid=end-first>4 && level<48 ? _split(p,node,first,end,b) : first
   write_f(p,node+6,float(first))
   if mid>first && mid<end {
      write_f(p,node+7,0.0)
      _build(p,first,mid,level+1,b)
      _build(p,mid,end,level+1,b)
   } else { write_f(p,node+7,float(end-first)) }
   write_f(p,node+8,float(BVH_ROOT+nodes(p)*stride))
}

fn build(ptr p,bool mark_edges=true) bool {
   "Finalize before querying. Each leaf holds a contiguous range of triangles."
   if !p || face_count(p)==0 { return false }
   def ptr b=malloc(8*204)
   if !b { return false }
   write_f(p,2,0.0)
   _build(p,0,face_count(p),0,b)
   free(b)
   if mark_edges { _mark_edges(p) }
   true
}

fn owned(ptr p,int owner) list {
   "Faces copied from one source index."
   mut list found=[]
   for i in range(face_count(p)) { if int(read_f(p,face(p,i)+12))==owner { found=found.append(i) } }
   found
}

fn above(ptr p,list faces) list {
   "Every node whose bounds hold one of the faces, in preorder."
   mut dict seen=dict(64)
   def int root=BVH_ROOT,end=BVH_ROOT+nodes(p)*stride
   mut int lo=face_count(p),hi= -1
   for f in faces { if int(f)<lo { lo=int(f) } if int(f)>hi { hi=int(f) } }
   mut int leaf=root
   while leaf<end {
      def int n=int(read_f(p,leaf+7)),first=int(read_f(p,leaf+6))
      if n>0 && first<=hi && first+n>lo {
         mut bool holds=false
         for f in faces { if int(f)>=first && int(f)<first+n { holds=true } }
         if holds {
            mut int i=root
            while i<=leaf && i<end {
               def int skip=int(read_f(p,i+8))
               if skip>leaf { seen[i]=true i+=stride } else { i=skip }
            }
         }
      }
      leaf+=stride
   }
   mut list all=[]
   mut int i=root
   while i<end { if seen.contains(i) { all=all.append(i) } i+=stride }
   all
}

fn move(ptr p,list faces,list holders,f64 dx,f64 dy,f64 dz) {
   "Translate faces and refit the nodes above them, children first."
   for f in faces {
      mut int k=face(p,int(f)),j=0
      while j<9 {
         write_f(p,k+j,read_f(p,k+j)+dx) write_f(p,k+j+1,read_f(p,k+j+1)+dy) write_f(p,k+j+2,read_f(p,k+j+2)+dz)
         j+=3
      }
   }
   mut int i=holders.len-1
   while i>=0 {
      def int node=int(holders[i]),n=int(read_f(p,node+7))
      if n>0 { def int first=int(read_f(p,node+6)) _node_bounds(p,node,first,first+n) }
      else {
         def int l=node+stride,r=int(read_f(p,l+8))
         reset_box(p,node) include_box(p,node,p,l) include_box(p,node,p,r)
      }
      i-=1
   }
}

fn active_edges(ptr p,int k) int { int(read_f(p,k+13)) }

fn _same(ptr p,int a,int b) bool {
   read_f(p,a)==read_f(p,b) && read_f(p,a+1)==read_f(p,b+1) && read_f(p,a+2)==read_f(p,b+2)
}

fn _hash(ptr p,int a) int {
   ;; Hash both words. Canonicalize signed zero, which compares equal.
   mut h=12345
   mut j=a
   while j<a+3 {
      ;; Both words go through the multiply: round coordinates (a 2 m grid,
      ;; a flat sea bed) differ only in the high word's top bits, and
      ;; xoring that in last left the table's low bits nearly constant.
      if read_f(p,j)!=0.0 { h=(((h ^ load32(p,8*j))*16777619 ^ load32(p,8*j+4))*16777619) & 0x7FFFFFFF }
      h=(h*31) & 0x7FFFFFFF
      j+=1
   }
   ;; Spread the high bits down into the slot bits.
   h=((h ^ (h>>16))*0x45d9f3b) & 0x7FFFFFFF
   (h ^ (h>>16)) & 0x7FFFFFFF
}

fn _mark_edges(ptr p) {
   ;; Match opposite directed edges by position so UV and material splits
   ;; share adjacency. Only creases pointing out of the solid remain active.
   def n=face_count(p)
   mut size=8
   while size<6*n { size*=2 }
   def table=malloc(4*size)
   if !table { return }
   memset(table,0,4*size)
   mut i=0
   while i<n {
      def k=face(p,i)
      write_f(p,k+13,7.0)
      mut edge=0
      while edge<3 {
         def a=k+edge*3
         def b=k+((edge+1)%3)*3
         mut slot=(_hash(p,a)+_hash(p,b)) & (size-1)
         while load32(table,slot*4)!=0 {
            def id=load32(table,slot*4)-1
            def j=face(p,int(id/3))
            def e=id%3
            if _same(p,j+3*e,b) && _same(p,j+3*((e+1)%3),a) {
               def other=j+3*((e+2)%3)
               def nx,ny,nz=read_f(p,k+9),read_f(p,k+10),read_f(p,k+11)
               def distance=nx*(read_f(p,other)-read_f(p,a))+ny*(read_f(p,other+1)-read_f(p,a+1))+nz*(read_f(p,other+2)-read_f(p,a+2))
               def cosine=nx*read_f(p,j+9)+ny*read_f(p,j+10)+nz*read_f(p,j+11)
               if cosine>0.99999 || (cosine> -0.99999 && distance>0.0) {
                  write_f(p,k+13,float(active_edges(p,k) & (7 ^ (1<<edge))))
                  write_f(p,j+13,float(active_edges(p,j) & (7 ^ (1<<e))))
               }
               break
            }
            slot=(slot+1) & (size-1)
         }
         store32(table,3*i+edge+1,slot*4)
         edge+=1
      }
      i+=1
   }
   free(table)
}
