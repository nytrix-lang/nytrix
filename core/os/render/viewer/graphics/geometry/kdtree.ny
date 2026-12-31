;; Immutable balanced point KD-tree. Records are (x,y,z,payload); median
;; selection partitions the owned copy, never the caller's point array.
module core.os.render.viewer.graphics.geometry.kdtree(create,release,point_count,radius)
use core
use core.math.physics.bvh (read_f,write_f,low,high)

def int STRIDE=5

fn point_count(ptr p) int { p ? int(read_f(p,0)) : 0 }

fn _at(int i) int { 1+STRIDE*i }

fn _swap(ptr p,int i,int j) {
   if i==j { return }
   def int a=_at(i),b=_at(j)
   for k in range(4) {
      def f64 v=read_f(p,a+k)
      write_f(p,a+k,read_f(p,b+k))
      write_f(p,b+k,v)
   }
}

fn _select(ptr p,int first,int end,int mid,int axis) {
   mut int lo=first,hi=end-1
   while lo<hi {
      def f64 pivot=read_f(p,_at(lo+(hi-lo)/2)+axis)
      mut int i=lo,j=hi
      while i<=j {
         while read_f(p,_at(i)+axis)<pivot { i+=1 }
         while read_f(p,_at(j)+axis)>pivot { j-=1 }
         if i<=j { _swap(p,i,j) i+=1 j-=1 }
      }
      if mid<=j { hi=j }
      elif mid>=i { lo=i }
      else { return }
   }
}

fn _build(ptr p,int first,int end) {
   if first>=end { return }
   mut int axis=0
   mut f64 spread=-1.0
   for a in range(3) {
      mut f64 lo=read_f(p,_at(first)+a),hi=lo
      for i in range(first+1,end) {
         def f64 v=read_f(p,_at(i)+a)
         lo=low(lo,v) hi=high(hi,v)
      }
      if hi-lo>spread { spread=hi-lo axis=a }
   }
   def int mid=first+(end-first)/2
   _select(p,first,end,mid,axis)
   write_f(p,_at(mid)+4,float(axis))
   _build(p,first,mid)
   _build(p,mid+1,end)
}

fn create(ptr points,int n,int stride=4) ptr {
   "Copy f64 point records; payloads are preserved verbatim."
   if n<0 || n>1000000 || stride<4 || (n>0 && !points) { return 0 }
   def ptr p=zalloc(8*(1+STRIDE*n))
   if !p { return 0 }
   write_f(p,0,float(n))
   for i in range(n) {
      for axis in range(3) {
         def f64 v=read_f(points,stride*i+axis)
         if !(abs(v)<=1e100) { free(p) return 0 }
         write_f(p,_at(i)+axis,v)
      }
      write_f(p,_at(i)+3,read_f(points,stride*i+3))
   }
   _build(p,0,n)
   p
}

fn release(ptr p) { if p { free(p) } }

fn _radius(ptr p,ptr out,int capacity,int first,int end,int offset,
   f64 x,f64 y,f64 z,f64 r2,ptr tests) int {
   if first>=end { return offset }
   def int mid=first+(end-first)/2
   def int a=_at(mid)
   def f64 dx=x-read_f(p,a),dy=y-read_f(p,a+1),dz=z-read_f(p,a+2)
   if tests { write_f(tests,0,read_f(tests,0)+1.0) }
   mut int n=offset
   if dx*dx+dy*dy+dz*dz<=r2 {
      if n<capacity { write_f(out,n,read_f(p,a+3)) }
      n+=1
   }
   def int axis=int(read_f(p,a+4))
   def f64 d=axis==0 ? dx : axis==1 ? dy : dz
   ;; Inclusive split-plane comparisons retain all ties and exact boundary
   ;; points; the far subtree can only contain hits if the sphere reaches it.
   if d<=0.0 {
      n=_radius(p,out,capacity,first,mid,n,x,y,z,r2,tests)
      if d*d<=r2 { n=_radius(p,out,capacity,mid+1,end,n,x,y,z,r2,tests) }
   } else {
      n=_radius(p,out,capacity,mid+1,end,n,x,y,z,r2,tests)
      if d*d<=r2 { n=_radius(p,out,capacity,first,mid,n,x,y,z,r2,tests) }
   }
   n
}

fn radius(ptr p,ptr out,int capacity,f64 x,f64 y,f64 z,f64 radius2,ptr tests=0) int {
   "Return the full hit count; store at most capacity payloads in f64 slots.
   An optional f64 counter accumulates actual point-distance evaluations."
   if !p || capacity<0 || (capacity>0 && !out) || !(radius2>=0.0 && radius2<=1e200) ||
   !(abs(x)<=1e100 && abs(y)<=1e100 && abs(z)<=1e100) { return 0 }
   _radius(p,out,capacity,0,point_count(p),0,x,y,z,radius2,tests)
}
