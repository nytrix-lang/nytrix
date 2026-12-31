;; Fixed-budget adaptive diffuse sampling. Pilot observations choose how many
;; independent final samples each pixel receives, never their contribution.
;; All variance, target and scheduling storage is allocated before tracing.
module core.os.render.viewer.graphics.trace.adaptive(create,release,reset,observe,allocate,target,steps,tile_index,pass_index)
use core
use core.math (sqrt,floor)
use core.math.physics.bvh (read_f,write_f,low,high)

fn _pixels(ptr p) int { int(read_f(p,0)) }

fn _tiles(ptr p) int { int(read_f(p,1)) }

fn _prefix(ptr p) ptr { p+8*(4+2*_pixels(p)) }

fn create(int pixels,int tiles) ptr {
   if pixels<1 || pixels>4194304 || tiles<1 || tiles>pixels { return 0 }
   def p=zalloc(8*(5+2*pixels+tiles))
   if !p { return 0 }
   write_f(p,0,float(pixels)) write_f(p,1,float(tiles))
   p
}

fn release(ptr p) { if p { free(p) } }

fn reset(ptr p) {
   if p { memset(p+16,0,8*(3+2*_pixels(p)+_tiles(p))) }
}

fn observe(ptr p,int i,f64 old_mean,f64 sample,int n) {
   ;; Welford's M2 is the sum of squared deviations from the sample mean.
   if !p || i<0 || i>=_pixels(p) || n<1 { return }
   def delta=sample-old_mean
   def m2=read_f(p,4+i)+delta*(delta-delta/float(n))
   if m2>=0.0 && m2<1e100 { write_f(p,4+i,m2) }
}

fn target(ptr p,int i) int { p ? int(read_f(p,4+_pixels(p)+i)) : 0 }

fn steps(ptr p) int { p ? int(read_f(p,2)) : 0 }

fn allocate(ptr p,ptr schedule,int w,int h,int size,int cols,int pilot,int final_spp) bool {
   if !p || !schedule || w*h!=_pixels(p) || size<1 || cols<1 || pilot<2 || final_spp<2 { return false }
   def n=_pixels(p)
   ;; Cap relative importance to [1,3]. Every pixel receives at least half the
   ;; nominal final samples, and no pixel can monopolize the remaining budget.
   mut f64 average=0.0
   for i in range(n) {
      def sigma=sqrt(high(0.0,read_f(p,4+i))/float(pilot-1))
      write_f(p,4+i,sigma)
      average+=sigma/float(n)
   }
   mut f64 sum=0.0
   for i in range(n) {
      def weight=average>1e-14 ? 1.0+low(2.0,read_f(p,4+i)/average) : 1.0
      write_f(p,4+i,weight)
      sum+=weight
   }
   def base=final_spp/2
   def extra=n*(final_spp-base)
   mut f64 prefix=0.0
   mut int assigned=0
   for i in range(n) {
      prefix+=read_f(p,4+i)
      def end=i==n-1 ? extra : int(floor(float(extra)*prefix/sum))
      write_f(p,4+n+i,float(base+end-assigned))
      assigned=end
   }
   ;; Schedule each tile exactly as many times as its largest pixel budget.
   ;; The prefix is in caller-defined tile order and is searched by step index.
   def offsets=_prefix(p)
   mut int total=0
   write_f(offsets,0,0.0)
   for k in range(_tiles(p)) {
      def id=int(read_f(schedule,k))
      def x0=(id%cols)*size def y0=(id/cols)*size
      mut int most=0
      mut int y=y0
      while y<h && y<y0+size {
         mut int x=x0
         while x<w && x<x0+size {
            def budget=target(p,y*w+x)
            if budget>most { most=budget }
            x+=1
         }
         y+=1
      }
      total+=most
      write_f(offsets,k+1,float(total))
   }
   write_f(p,2,float(total))
   true
}

fn tile_index(ptr p,int step) int {
   if !p || step<0 || step>=steps(p) { return -1 }
   def prefix=_prefix(p)
   mut int lo=0
   mut int hi=_tiles(p)
   while lo+1<hi {
      def mid=(lo+hi)/2
      if int(read_f(prefix,mid))<=step { lo=mid } else { hi=mid }
   }
   lo
}

fn pass_index(ptr p,int tile,int step) int { step-int(read_f(_prefix(p),tile)) }
