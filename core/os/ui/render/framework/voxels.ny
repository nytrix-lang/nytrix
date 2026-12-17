;; Surface voxels for authored triangle scenes. A sparse table holds packed
;; 10-bit coordinates and a material word. The horizon mesh merges runs of
;; coplanar faces with identical material, without an instance buffer.
module core.os.ui.render.framework.voxels(bake,release,occupied,surface)
use core
use core.math.physics.bvh as tri
use core.math.physics.bvh (low,high,read_f,write_f)
use core.tbuf (i64buf_load,i64buf_store)

fn occupied(ptr p) int { p ? i64buf_load(p,0) : 0 }

fn release(ptr p) { if p { free(p) } }

;; Empty grid cells at 0 and res+1 ensure neighbors never wrap around.
fn _slot(ptr p,int key) int {
   def mask=i64buf_load(p,1)
   mut hash=((key^(key>>13))*2654435761)&mask
   while true {
      def i=8+hash*2
      def at=i64buf_load(p,i)
      if at==0 || at==key { return i }
      hash=(hash+1)&mask
   }
   0
}

fn _insert(ptr p,int x,int y,int z,int color) bool {
   def key=x+(y<<10)+(z<<20)
   def i=_slot(p,key)
   if i64buf_load(p,i)==key { return true }
   def n=occupied(p)
   if n*4>i64buf_load(p,1)*3 { return false }
   i64buf_store(p,i,key)
   i64buf_store(p,i+1,color)
   i64buf_store(p,0,n+1)
   true
}

fn _sample(ptr p,ptr tree,int i) bool {
   def step=read_f(p,5)
   def x=read_f(tree,i)
   def y=read_f(tree,i+1)
   def z=read_f(tree,i+2)
   def ux,uy,uz=read_f(tree,i+3)-x,read_f(tree,i+4)-y,read_f(tree,i+5)-z
   def vx,vy,vz=read_f(tree,i+6)-x,read_f(tree,i+7)-y,read_f(tree,i+8)-z
   def span=high(abs(ux)+abs(vx),high(abs(uy)+abs(vy),abs(uz)+abs(vz)))
   def n=1+int(span/step*1.5)
   def owner=int(read_f(tree,i+12))
   def max_cell=read_f(p,6)-1.0
   mut a=0
   while a<=n {
      def u=float(a)/float(n)
      mut b=0
      while b<=n-a {
         def v=float(b)/float(n)
         def xx=(x+u*ux+v*vx-read_f(p,2))/step
         def yy=(y+u*uy+v*vy-read_f(p,3))/step
         def zz=(z+u*uz+v*vz-read_f(p,4))/step
         if !_insert(p,1+int(low(max_cell,high(0.0,xx))),1+int(low(max_cell,high(0.0,yy))),
            1+int(low(max_cell,high(0.0,zz))),owner) { return false }
         b+=1
      }
      a+=1
   }
   true
}

fn bake(ptr tree,int resolution) ptr {
   if !tree || tri.nodes(tree)<1 || resolution<2 || resolution>256 { return 0 }
   def root=tri.BVH_ROOT
   def extent=high(read_f(tree,root+3)-read_f(tree,root),high(read_f(tree,root+4)-read_f(tree,root+1),
         read_f(tree,root+5)-read_f(tree,root+2)))
   if !(extent>1e-10) { return 0 }
   mut slots=128
   while slots<16*resolution*resolution { slots*=2 }
   def bytes=64+16*slots
   def p=malloc(bytes)
   if !p { return 0 }
   memset(p,0,bytes)
   i64buf_store(p,1,slots-1)
   write_f(p,2,read_f(tree,root)) write_f(p,3,read_f(tree,root+1)) write_f(p,4,read_f(tree,root+2))
   write_f(p,5,extent/float(resolution)) write_f(p,6,float(resolution))
   mut i=0
   while i<tri.face_count(tree) {
      if !_sample(p,tree,tri.face(tree,i)) { release(p) return 0 }
      i+=1
   }
   p
}

fn _exposed(ptr p,int key,int offset,int color) bool {
   def i=_slot(p,key)
   i64buf_load(p,i)==key && i64buf_load(p,i+1)==color && i64buf_load(p,_slot(p,key+offset))==0
}

fn _span(ptr p,int key,int along,int offset,int color) int {
   if !_exposed(p,key,offset,color) || _exposed(p,key-along,offset,color) { return 0 }
   mut int n=1
   while _exposed(p,key+along*n,offset,color) { n+=1 }
   n
}

fn _quad(ptr tree,ptr p,int key,int axis,int side,int run,int rows,int color) {
   ;; Compute both corners from integer grid coordinates so adjacent
   ;; rectangles have identical endpoints after conversion to f32.
   def h=read_f(p,5)
   def ix=(key&1023)-1+(axis==0 ? side : 0)
   def iy=((key>>10)&1023)-1+(axis==1 ? side : 0)
   def iz=(key>>20)-1+(axis==2 ? side : 0)
   def x=read_f(p,2)+h*float(ix)
   def y=read_f(p,3)+h*float(iy)
   def z=read_f(p,4)+h*float(iz)
   def a=read_f(p,2)+h*float(ix+(axis==2 ? run : axis==1 ? rows : 0))
   def b=read_f(p,3)+h*float(iy+(axis==0 ? run : axis==2 ? rows : 0))
   def c=read_f(p,4)+h*float(iz+(axis==1 ? run : axis==0 ? rows : 0))
   def ux,uy,uz=axis==2 ? a : x,axis==0 ? b : y,axis==1 ? c : z
   def vx,vy,vz=axis==1 ? a : x,axis==2 ? b : y,axis==0 ? c : z
   if side==1 {
      _ = tri.add(tree,x,y,z,ux,uy,uz,a,b,c,color)
      _ = tri.add(tree,x,y,z,a,b,c,vx,vy,vz,color)
   } else {
      _ = tri.add(tree,x,y,z,a,b,c,ux,uy,uz,color)
      _ = tri.add(tree,x,y,z,vx,vy,vz,a,b,c,color)
   }
}

fn _emit(ptr p,ptr tree,bool merge) int {
   def end=8+2*(i64buf_load(p,1)+1)
   mut i,faces=8,0
   while i<end {
      def key=i64buf_load(p,i)
      if key!=0 {
         def color=i64buf_load(p,i+1)
         mut face=0
         while face<6 {
            def axis=face>>1
            def side=face&1
            def offset=(1<<(10*axis))*(side==1 ? 1 : -1)
            def along=1<<(10*((axis+1)%3))
            if i64buf_load(p,_slot(p,key+offset))==0 {
               mut int run=1
               mut int rows=1
               if merge {
                  ;; A unique lower-left corner owns each rectangle, independent
                  ;; of sparse table iteration order. Never cross material seams,
                  ;; holes or partially covered rows. No dense grid or visit set.
                  def across=1<<(10*((axis+2)%3))
                  run=_span(p,key,along,offset,color)
                  if run>0 {
                     if _span(p,key-across,along,offset,color)==run { run=0 }
                     elif tree {
                        while _span(p,key+across*rows,along,offset,color)==run { rows+=1 }
                     }
                  }
               }
               if run>0 {
                  if tree { _quad(tree,p,key,axis,side,run,rows,color) }
                  faces+=2
               }
            }
            face+=1
         }
      }
      i+=2
   }
   faces
}

fn surface(ptr p,bool merge) ptr {
   if !p || occupied(p)==0 { return 0 }
   def count=_emit(p,0,merge)
   if count>2000000 { return 0 }
   def tree=tri.create(count)
   if !tree { return 0 }
   _ = _emit(p,tree,merge)
   if !tri.build(tree,false) { tri.destroy(tree) return 0 }
   tree
}
