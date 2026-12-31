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

@inline
fn reset_box(ptr p, int i) {
   write_f(p,i,1e30) write_f(p,i+1,1e30) write_f(p,i+2,1e30)
   write_f(p,i+3,-1e30) write_f(p,i+4,-1e30) write_f(p,i+5,-1e30)
}

@inline
fn grow(ptr p, int i, int axis, f64 x) {
   if x<read_f(p,i+axis) { write_f(p,i+axis,x) }
   if x>read_f(p,i+axis+3) { write_f(p,i+axis+3,x) }
}

@inline
fn include_box(ptr p,int i,ptr src,int k) {
   write_f(p,i,low(read_f(p,i),read_f(src,k)))
   write_f(p,i+1,low(read_f(p,i+1),read_f(src,k+1)))
   write_f(p,i+2,low(read_f(p,i+2),read_f(src,k+2)))
   write_f(p,i+3,high(read_f(p,i+3),read_f(src,k+3)))
   write_f(p,i+4,high(read_f(p,i+4),read_f(src,k+4)))
   write_f(p,i+5,high(read_f(p,i+5),read_f(src,k+5)))
}

@inline
fn area(ptr p,int i) f64 {
   def f64 x=read_f(p,i+3)-read_f(p,i),y=read_f(p,i+4)-read_f(p,i+1),z=read_f(p,i+5)-read_f(p,i+2)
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

;; Scan precomputed bounds/centroids once instead of reloading 9 vertex coords per level.
;; All three sets of bins retain the original triangle iteration order.
fn _bins_perm(ptr p,int node,ptr perm,ptr meta,int first,int end,ptr b,ptr b_init,int step) {
   def f64 ox=read_f(p,node),oy=read_f(p,node+1),oz=read_f(p,node+2)
   def f64 sx=read_f(p,node+3)-ox,sy=read_f(p,node+4)-oy,sz=read_f(p,node+5)-oz
   def bool bx=sx>1e-10,by=sy>1e-10,bz=sz>1e-10
   memcpy(b,b_init,1536)
   mut int idx=first
   while idx<end {
      def int m=load32(perm,idx*4)*9
      def f64 lx=read_f(meta,m),ly=read_f(meta,m+1),lz=read_f(meta,m+2)
      def f64 hx=read_f(meta,m+3),hy=read_f(meta,m+4),hz=read_f(meta,m+5)
      if bx {
         def f64 ux=(read_f(meta,m+6)-ox)*8.0/sx
         def int j=int(ux<0.0 ? 0.0 : (ux>7.0 ? 7.0 : ux))*8
         _bin_add(b,j,lx,ly,lz,hx,hy,hz)
      }
      if by {
         def f64 uy=(read_f(meta,m+7)-oy)*8.0/sy
         def int j=64+int(uy<0.0 ? 0.0 : (uy>7.0 ? 7.0 : uy))*8
         _bin_add(b,j,lx,ly,lz,hx,hy,hz)
      }
      if bz {
         def f64 uz=(read_f(meta,m+8)-oz)*8.0/sz
         def int j=128+int(uz<0.0 ? 0.0 : (uz>7.0 ? 7.0 : uz))*8
         _bin_add(b,j,lx,ly,lz,hx,hy,hz)
      }
      idx+=step
   }
}

fn _eval_sah(ptr p,int node,f64 count,ptr b,ptr out_axis,ptr out_plane) {
   mut f64 best=area(p,node)*count
   mut int axis=3
   mut f64 plane=0.0
   mut int a=0
   while a<3 {
      def f64 origin=read_f(p,node+a)
      def f64 span=read_f(p,node+a+3)-origin
      if span>1e-10 {
         def int base=a*64
         mut f64 lx=1e30,ly=1e30,lz=1e30,hx=-1e30,hy=-1e30,hz=-1e30
         mut f64 n=0.0
         mut int j=0
         while j<56 {
            def int k=base+j
            lx=low(lx,read_f(b,k)) ly=low(ly,read_f(b,k+1)) lz=low(lz,read_f(b,k+2))
            hx=high(hx,read_f(b,k+3)) hy=high(hy,read_f(b,k+4)) hz=high(hz,read_f(b,k+5))
            n+=read_f(b,k+6)
            def f64 dx=hx-lx,dy=hy-ly,dz=hz-lz
            write_f(b,k+7,n>0.0 ? n*(dx*dy+dy*dz+dz*dx) : 0.0)
            j+=8
         }
         lx=1e30 ly=1e30 lz=1e30 hx=-1e30 hy=-1e30 hz=-1e30
         n=0.0
         while j>0 {
            def int k=base+j
            lx=low(lx,read_f(b,k)) ly=low(ly,read_f(b,k+1)) lz=low(lz,read_f(b,k+2))
            hx=high(hx,read_f(b,k+3)) hy=high(hy,read_f(b,k+4)) hz=high(hz,read_f(b,k+5))
            n+=read_f(b,k+6)
            def f64 dx=hx-lx,dy=hy-ly,dz=hz-lz
            def f64 cost=read_f(b,k-1)+n*(dx*dy+dy*dz+dz*dx)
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
   store32(out_axis,axis,0)
   write_f(out_plane,0,plane)
}

;; A large node picks its plane from an even sample of at most 4096 faces;
;; the partition below moves 4-byte indices instead of 112-byte triangles.
fn _split_perm(ptr p,int node,ptr perm,ptr meta,int first,int end,ptr b,ptr b_init) int {
   def int step=(end-first)>4096 ? (end-first)/4096 : 1
   def f64 count=float((end-first+step-1)/step)
   _bins_perm(p,node,perm,meta,first,end,b,b_init,step)
   _eval_sah(p,node,count,b,b+1536,b+1544)
   def int axis=load32(b+1536,0)
   ;; load32 boxes 32-bit values unsigned, so use 3 (not -1) as no-split.
   if axis>2 { return first }
   def f64 plane=read_f(b+1544,0)
   def int c_off=6+axis
   mut int l=first
   mut int r=end
   while l<r {
      def int pl=load32(perm,l*4)
      if read_f(meta,pl*9+c_off)<plane { l+=1 }
      else {
         r-=1
         if l!=r {
            def int pr=load32(perm,r*4)
            store32(perm,pr,l*4)
            store32(perm,pl,r*4)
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

fn _node_bounds_perm(ptr p,int node,ptr perm,ptr meta,int first,int end) {
   mut f64 lx=1e30,ly=1e30,lz=1e30,hx=-1e30,hy=-1e30,hz=-1e30
   mut int idx=first
   while idx<end {
      def int m=load32(perm,idx*4)*9
      def f64 x0=read_f(meta,m),y0=read_f(meta,m+1),z0=read_f(meta,m+2)
      def f64 x1=read_f(meta,m+3),y1=read_f(meta,m+4),z1=read_f(meta,m+5)
      if x0<lx { lx=x0 }
      if y0<ly { ly=y0 }
      if z0<lz { lz=z0 }
      if x1>hx { hx=x1 }
      if y1>hy { hy=y1 }
      if z1>hz { hz=z1 }
      idx+=1
   }
   write_f(p,node,lx) write_f(p,node+1,ly) write_f(p,node+2,lz)
   write_f(p,node+3,hx) write_f(p,node+4,hy) write_f(p,node+5,hz)
}

fn _build_perm(ptr p,ptr perm,ptr meta,int first,int end,int level,ptr b,ptr b_init,ptr ncount) {
   def int cur=load32(ncount,0)
   def int node=BVH_ROOT+cur*stride
   store32(ncount,cur+1,0)
   _node_bounds_perm(p,node,perm,meta,first,end)
   def int mid=end-first>4 && level<48 ? _split_perm(p,node,perm,meta,first,end,b,b_init) : first
   write_f(p,node+6,float(first))
   if mid>first && mid<end {
      write_f(p,node+7,0.0)
      _build_perm(p,perm,meta,first,mid,level+1,b,b_init,ncount)
      _build_perm(p,perm,meta,mid,end,level+1,b,b_init,ncount)
   } else { write_f(p,node+7,float(end-first)) }
   write_f(p,node+8,float(BVH_ROOT+load32(ncount,0)*stride))
}

fn build(ptr p,bool mark_edges=true) bool {
   "Finalize before querying. Each leaf holds a contiguous range of triangles."
   if !p || face_count(p)==0 { return false }
   def int n=face_count(p)
   ;; 0..1535: 24 SAH bins; 1536..1551: axis/plane/ncount; 1552..3087: b_init template
   def ptr b=malloc(3088)
   if !b { return false }
   def ptr perm=malloc(4*n)
   def ptr meta=malloc(72*n)
   if !perm || !meta {
      if perm { free(perm) }
      if meta { free(meta) }
      free(b)
      return false
   }
   def ptr b_init=b+1552
   mut int j=0
   while j<192 { reset_box(b_init,j) write_f(b_init,j+6,0.0) write_f(b_init,j+7,0.0) j+=8 }
   def int fbase=face(p,0)
   mut int i=0
   while i<n {
      def int k=fbase+triangle*i
      def f64 ax=read_f(p,k),ay=read_f(p,k+1),az=read_f(p,k+2)
      def f64 bx=read_f(p,k+3),by=read_f(p,k+4),bz=read_f(p,k+5)
      def f64 cx=read_f(p,k+6),cy=read_f(p,k+7),cz=read_f(p,k+8)
      def int m=i*9
      write_f(meta,m,_min3(ax,bx,cx))
      write_f(meta,m+1,_min3(ay,by,cy))
      write_f(meta,m+2,_min3(az,bz,cz))
      write_f(meta,m+3,_max3(ax,bx,cx))
      write_f(meta,m+4,_max3(ay,by,cy))
      write_f(meta,m+5,_max3(az,bz,cz))
      write_f(meta,m+6,(ax+bx+cx)/3.0)
      write_f(meta,m+7,(ay+by+cy)/3.0)
      write_f(meta,m+8,(az+bz+cz)/3.0)
      store32(perm,i,i*4)
      i+=1
   }
   def ptr ncount=b+1540
   store32(ncount,0,0)
   _build_perm(p,perm,meta,0,n,0,b,b_init,ncount)
   write_f(p,2,float(load32(ncount,0)))
   free(meta)
   def ptr faces_src=p+fbase*8
   def ptr faces_dst=malloc(n*112)
   if faces_dst {
      i=0
      while i<n {
         memcpy(faces_dst+i*112,faces_src+load32(perm,i*4)*112,112)
         i+=1
      }
      memcpy(faces_src,faces_dst,n*112)
      free(faces_dst)
   } else {
      ;; In-place cycle permutation fallback using b as 112-byte scratch.
      ;; Use `n` as the visited sentinel because load32() returns unsigned u32.
      i=0
      while i<n {
         mut int cur=load32(perm,i*4)
         if cur<n && cur!=i {
            memcpy(b,faces_src+i*112,112)
            mut int dst=i
            while cur!=i {
               memcpy(faces_src+dst*112,faces_src+cur*112,112)
               store32(perm,n,dst*4)
               dst=cur
               cur=load32(perm,dst*4)
            }
            memcpy(faces_src+dst*112,b,112)
            store32(perm,n,dst*4)
         } else { store32(perm,n,i*4) }
         i+=1
      }
   }
   free(perm)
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
   def int mask=size-1
   def int fbase=face(p,0)
   mut i=0
   while i<n {
      def k=fbase+triangle*i
      write_f(p,k+13,7.0)
      def int h0=_hash(p,k),h1=_hash(p,k+3),h2=_hash(p,k+6)
      def f64 nx=read_f(p,k+9),ny=read_f(p,k+10),nz=read_f(p,k+11)
      mut int k_edges=7
      mut edge=0
      while edge<3 {
         def int a=edge==0 ? k : (edge==1 ? k+3 : k+6)
         def int b=edge==0 ? k+3 : (edge==1 ? k+6 : k)
         def int hb=edge==0 ? h0+h1 : (edge==1 ? h1+h2 : h2+h0)
         mut slot=hb & mask
         mut int val=load32(table,slot*4)
         while val!=0 {
            def int id=val-1
            def int j=fbase+triangle*(id>>2)
            def int e=id&3
            def int ja=e==0 ? j : (e==1 ? j+3 : j+6)
            def int jb=e==0 ? j+3 : (e==1 ? j+6 : j)
            if _same(p,ja,b) && _same(p,jb,a) {
               def int other=e==0 ? j+6 : (e==1 ? j : j+3)
               def distance=nx*(read_f(p,other)-read_f(p,a))+ny*(read_f(p,other+1)-read_f(p,a+1))+nz*(read_f(p,other+2)-read_f(p,a+2))
               def cosine=nx*read_f(p,j+9)+ny*read_f(p,j+10)+nz*read_f(p,j+11)
               if cosine>0.99999 || (cosine> -0.99999 && distance>0.0) {
                  k_edges=k_edges & (7 ^ (1<<edge))
                  write_f(p,j+13,float(int(read_f(p,j+13)) & (7 ^ (1<<e))))
               }
               break
            }
            slot=(slot+1) & mask
            val=load32(table,slot*4)
         }
         store32(table,(i<<2)+edge+1,slot*4)
         edge+=1
      }
      if k_edges!=7 { write_f(p,k+13,float(k_edges)) }
      i+=1
   }
   free(table)
}
