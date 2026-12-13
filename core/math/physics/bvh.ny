;; Owned flat triangle BVH. Nodes are in preorder with a skip offset, so a
;; query needs no traversal stack. All offsets are in f64 elements.
module core.math.physics.bvh(create, destroy, add, build, active_edges, read_f, write_f, BVH_ROOT, stride, triangle, face, face_count, nodes, area, reset_box, grow, include_box, overlap, low, high)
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
   def p = malloc(8*(base+capacity*triangle))
   if !p { return 0 }
   write_f(p,0,0.0)
   write_f(p,1,float(capacity))
   write_f(p,2,0.0)
   write_f(p,3,float(base))
   p
}

fn destroy(ptr p) { if p { free(p) } }

fn add(ptr p, f64 ax,f64 ay,f64 az, f64 bx,f64 by,f64 bz, f64 cx,f64 cy,f64 cz, int owner=0) bool {
   "Copy the three corners, unit face normal and source index. Ignore collapsed faces."
   def n = face_count(p)
   if n >= int(read_f(p,1)) { return false }
   def ux,uy,uz = bx-ax,by-ay,bz-az
   def vx,vy,vz = cx-ax,cy-ay,cz-az
   def nx,ny,nz = uy*vz-uz*vy,uz*vx-ux*vz,ux*vy-uy*vx
   def d = sqrt(nx*nx+ny*ny+nz*nz)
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
   def x,y,z = read_f(p,i+3)-read_f(p,i),read_f(p,i+4)-read_f(p,i+1),read_f(p,i+5)-read_f(p,i+2)
   x*y+y*z+z*x
}

fn overlap(ptr p,int i,ptr q,int j) bool {
   read_f(p,i)<=read_f(q,j+3) && read_f(p,i+3)>=read_f(q,j) &&
   read_f(p,i+1)<=read_f(q,j+4) && read_f(p,i+4)>=read_f(q,j+1) &&
   read_f(p,i+2)<=read_f(q,j+5) && read_f(p,i+5)>=read_f(q,j+2)
}

@inline
fn _center(ptr p,int k,int a) f64 {
   (read_f(p,k+a)+read_f(p,k+a+3)+read_f(p,k+a+6))/3.0
}

fn _extend(ptr b,int j,ptr p,int k) {
   mut a = 0
   while a<3 {
      grow(b,j,a,read_f(p,k+a))
      grow(b,j,a,read_f(p,k+3+a))
      grow(b,j,a,read_f(p,k+6+a))
      a+=1
   }
}

;; Eight bins, prefix costs and two scratch bounds shared by all recursion.
fn _split(ptr p,int node,int first,int end,ptr b) int {
   mut best = area(p,node)*float(end-first)
   mut axis = -1
   mut plane = 0.0
   mut a = 0
   while a<3 {
      def origin = read_f(p,node+a)
      def span = read_f(p,node+a+3)-origin
      if span>1e-10 {
         mut j=0
         while j<64 { reset_box(b,j) write_f(b,j+6,0.0) j+=8 }
         mut k=face(p,first)
         def stop=face(p,end)
         while k<stop {
            j=int(low(7.0,high(0.0,(_center(p,k,a)-origin)*8.0/span)))*8
            _extend(b,j,p,k)
            write_f(b,j+6,read_f(b,j+6)+1.0)
            k+=triangle
         }
         reset_box(b,64) reset_box(b,70)
         mut n=0.0
         j=0
         while j<56 {
            include_box(b,64,b,j)
            n+=read_f(b,j+6)
            write_f(b,j+7,n>0.0 ? n*area(b,64) : 0.0)
            j+=8
         }
         n=0.0
         while j>0 {
            include_box(b,70,b,j)
            n+=read_f(b,j+6)
            def cost=read_f(b,j-1)+n*area(b,70)
            if n>0.0 && n<float(end-first) && cost<best {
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
   mut l=first
   mut r=end
   while l<r {
      def i=face(p,l)
      if _center(p,i,axis)<plane { l+=1 }
      else {
         r-=1
         def j=face(p,r)
         if i!=j {
            memcpy(b,p+i*8,112)
            memcpy(p+i*8,p+j*8,112)
            memcpy(p+j*8,b,112)
         }
      }
   }
   l
}

fn _build(ptr p,int first,int end,int level,ptr b) {
   def node=BVH_ROOT+nodes(p)*stride
   write_f(p,2,read_f(p,2)+1.0)
   reset_box(p,node)
   mut k=face(p,first)
   def stop=face(p,end)
   while k<stop { _extend(p,node,p,k) k+=triangle }
   def mid=end-first>4 && level<48 ? _split(p,node,first,end,b) : first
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
   def b=malloc(8*76)
   if !b { return false }
   write_f(p,2,0.0)
   _build(p,0,face_count(p),0,b)
   free(b)
   if mark_edges { _mark_edges(p) }
   true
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
      if read_f(p,j)!=0.0 { h=((h ^ load32(p,8*j))*16777619 ^ load32(p,8*j+4)) & 0x7FFFFFFF }
      h=(h*31) & 0x7FFFFFFF
      j+=1
   }
   h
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
