;; Fixed tile-local wavefront storage. Sort live paths by quantized world
;; origin and dominant direction, then compact the survivors in place.
;; Every path keeps its own pixel/sample identity and floating-point state.
module core.os.render.viewer.graphics.trace.queue(create,release,reset,begin_tile,push,path_at,active_count,sort,begin_wave,keep,end_wave,sorted_rays,waves)
use core
use core.math.physics.bvh (BVH_ROOT,read_f,write_f,low,high)

def int _header=64
def int _stride=184
def int _hist_bytes=1024

fn _capacity(ptr p) int { int(read_f(p,0)) }

fn active_count(ptr p) int { p ? int(read_f(p,1)) : 0 }

fn sorted_rays(ptr p) int { p ? int(read_f(p,3)) : 0 }

fn waves(ptr p) int { p ? int(read_f(p,4)) : 0 }

fn _states(ptr p) ptr { p+_header+_hist_bytes }

fn _order(ptr p) ptr { _states(p)+_stride*_capacity(p) }

fn _scratch(ptr p) ptr { _order(p)+4*_capacity(p) }

fn _keys(ptr p) ptr { _scratch(p)+4*_capacity(p) }

fn _path(ptr p,int id) ptr { _states(p)+_stride*id }

fn create(int capacity) ptr {
   if capacity<1 || capacity>4096 { return 0 }
   def ptr p=zalloc(_header+_hist_bytes+(_stride+12)*capacity)
   if p { write_f(p,0,float(capacity)) }
   p
}

fn release(ptr p) { if p { free(p) } }

fn reset(ptr p) { if p { memset(p+8,0,_header-8) } }

fn begin_tile(ptr p) { write_f(p,1,0.0) write_f(p,2,0.0) }

fn push(ptr p,int pixel,int seed,f64 u,f64 v) ptr {
   def int n=active_count(p)
   if n>=_capacity(p) { return 0 }
   def ptr q=_path(p,n)
   memset(q,0,_stride)
   write_f(q,0,float(pixel)) write_f(q,1,float(seed))
   write_f(q,2,u) write_f(q,3,v)
   store32(_order(p),n,n*4)
   write_f(p,1,float(n+1))
   q
}

fn path_at(ptr p,int rank) ptr { _path(p,int(load32(_order(p),rank*4))) }

fn _axis(f64 v,f64 lo,f64 hi) int {
   hi>lo ? int(low(7.0,high(0.0,(v-lo)*8.0/(hi-lo)))) : 0
}

fn _key(ptr q,ptr tree) int {
   def int root=BVH_ROOT
   def int x=_axis(read_f(q,5),read_f(tree,root),read_f(tree,root+3))
   def int y=_axis(read_f(q,6),read_f(tree,root+1),read_f(tree,root+4))
   def int z=_axis(read_f(q,7),read_f(tree,root+2),read_f(tree,root+5))
   ;; Morton interleave gives adjacent spatial cells a compact key.
   mut int morton=0
   for bit in range(3) {
      morton=morton|(((x>>bit)&1)<<(3*bit))|(((y>>bit)&1)<<(3*bit+1))|(((z>>bit)&1)<<(3*bit+2))
   }
   def f64 dx=read_f(q,8) def f64 dy=read_f(q,9) def f64 dz=read_f(q,10)
   def int oct=(dx<0.0 ? 1 : 0)|(dy<0.0 ? 2 : 0)|(dz<0.0 ? 4 : 0)
   def int axis=abs(dx)>=abs(dy) && abs(dx)>=abs(dz) ? 0 : (abs(dy)>=abs(dz) ? 1 : 2)
   morton*32+oct*3+axis
}

fn _radix(ptr p,ptr source,ptr target,int shift,int n) {
   def ptr hist=p+_header
   def ptr keys=_keys(p)
   memset(hist,0,_hist_bytes)
   for i in range(n) {
      def int id=int(load32(source,i*4))
      def int b=(int(load32(keys,id*4))>>shift)&255
      store32(hist,int(load32(hist,b*4))+1,b*4)
   }
   mut int prefix=0
   for b in range(256) {
      def int n0=int(load32(hist,b*4))
      store32(hist,prefix,b*4) prefix+=n0
   }
   for i in range(n) {
      def int id=int(load32(source,i*4))
      def int b=(int(load32(keys,id*4))>>shift)&255
      def int index=int(load32(hist,b*4))
      store32(target,id,index*4) store32(hist,index+1,b*4)
   }
}

fn sort(ptr p,ptr tree) {
   def int n=active_count(p)
   if n<1 { return }
   def ptr order=_order(p) def ptr temp=_scratch(p)
   for i in range(n) {
      def int id=int(load32(order,i*4))
      store32(_keys(p),_key(_path(p,id),tree),id*4)
   }
   if n>1 { _radix(p,order,temp,0,n) _radix(p,temp,order,8,n) }
   write_f(p,3,read_f(p,3)+float(n)) write_f(p,4,read_f(p,4)+1.0)
}

fn begin_wave(ptr p) { write_f(p,2,0.0) }

fn keep(ptr p,int rank) {
   def int n=int(read_f(p,2))
   store32(_order(p),load32(_order(p),rank*4),n*4)
   write_f(p,2,float(n+1))
}

fn end_wave(ptr p) { write_f(p,1,read_f(p,2)) }
