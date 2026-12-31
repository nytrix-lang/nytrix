;; Time trials use vehicle ticks, not wall time. Ordered sector crossings,
;; bounded progress and a forward finish prevent earning a lap by reversing
;; across the line. Two independent 20 Hz pose banks swap on a personal best.
module core.math.physics.trial(create,release,advance,ghost,best,elapsed,sector,cancel)
use core
use core.math.physics.bvh (read_f,write_f,low)
use core.math.physics.vehicle as car

def int FRAMES=12000
def int BANK=120000

fn create() ptr {
   def ptr p=malloc((10+2*BANK)*8)
   if p { memset(p,0,80) write_f(p,0,-1.0) }
   p
}

fn release(ptr p) { if p { free(p) } }

fn best(ptr p) int { p ? int(read_f(p,3)) : 0 }

fn elapsed(ptr p) int { p ? int(read_f(p,2)) : 0 }

fn sector(ptr p) int { p ? int(read_f(p,1)) : 0 }

fn cancel(ptr p) {
   if p { write_f(p,0,-1.0) write_f(p,1,0.0) write_f(p,2,0.0) write_f(p,4,0.0) }
}

fn advance(ptr p,ptr v,f64 share,int ticks) int {
   "0 no finish, positive completed lap ticks, -1 abandoned."
   if !p || !v || ticks<=0 { return 0 }
   if !(share>=0.0 && share<1.0) || ticks>24 { cancel(p) return -1 }
   def f64 old=read_f(p,0)
   write_f(p,0,share)
   if old<0.0 { return 0 }
   def bool gate=old>0.97 && share<0.03
   if !gate && (share-old>0.04 || old-share>0.04) { cancel(p) return -1 }
   mut int result=0
   if gate {
      if sector(p)==12 {
         result=elapsed(p)+ticks
         if best(p)==0 || result<best(p) {
            write_f(p,3,float(result)) write_f(p,5,read_f(p,4))
            write_f(p,6,1.0-read_f(p,6))
         }
      }
      write_f(p,1,1.0) write_f(p,2,0.0) write_f(p,4,0.0)
   } elif sector(p)>0 {
      write_f(p,2,float(elapsed(p)+ticks))
      if int(share*12.0)==sector(p) { write_f(p,1,float(sector(p)+1)) }
   }
   if sector(p)==0 { return result }
   def int n=int(read_f(p,4))
   if n>=FRAMES { cancel(p) return -1 }
   def int a=10+int(read_f(p,6))*BANK+n*10
   if n==0 || float(elapsed(p))-read_f(p,a-10)>=12.0 {
      write_f(p,a,float(elapsed(p)))
      memcpy(p+8*(a+1),v+8*car.POS,24)
      memcpy(p+8*(a+4),v+8*car.AXES,24)
      memcpy(p+8*(a+7),v+8*(car.AXES+6),24)
      write_f(p,4,float(n+1))
   }
   result
}

fn ghost(ptr p,ptr out) bool {
   "Nine doubles, interpolated position, left and forward axes of the personal best."
   if !out || sector(p)==0 || best(p)<=elapsed(p) { return false }
   def int start=10+(1-int(read_f(p,6)))*BANK
   def f64 t=float(elapsed(p))
   mut int i=0,j=int(read_f(p,5))-1
   while i+1<j {
      def int mid=(i+j)/2
      if read_f(p,start+10*mid)<=t { i=mid } else { j=mid }
   }
   def int a=start+10*i,b=start+10*j
   def f64 u=a==b ? 0.0 : low(1.0,(t-read_f(p,a))/(read_f(p,b)-read_f(p,a)))
   mut int k=1
   while k<10 {
      write_f(out,k-1,(1.0-u)*read_f(p,a+k)+u*read_f(p,b+k))
      k+=1
   }
   true
}
