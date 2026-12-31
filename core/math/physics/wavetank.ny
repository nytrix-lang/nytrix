;; Closed ripple tank. Linear shallow-water waves with reflecting walls.
;; Samples store elevation relative to still water and vertical velocity.
;; The centre float has a constant waterplane and a 10 cm equilibrium draft.
module core.math.physics.wavetank(create,release,step,splash,height,heave,peak,W,H,DX,DT)
use core
use core.math (abs)
use core.math.physics.bvh (read_f,write_f,low,high)

def int W=25
def int H=13
def f64 DX=0.125
def f64 DT=1.0/90.0
def int N=W*H
def int CENTRE=(N-1)/2

fn create() ptr { zalloc(8*(2*N+3)) }

fn release(ptr p) { if p { free(p) } }

fn height(ptr p,int x,int z) f64 {
   if !p { return 0.0 }
   read_f(p,(x<0 ? 0 : (x>=W ? W-1 : x))+W*(z<0 ? 0 : (z>=H ? H-1 : z)))
}

fn heave(ptr p) f64 { p ? read_f(p,2*N) : 0.0 }

fn peak(ptr p) f64 { p ? read_f(p,2*N+2) : 0.0 }

fn splash(ptr p,int x,int z,f64 power) {
   "A displacement pulse with zero net volume, including its return ring."
   if !p || x<2 || x>=W-2 || z<2 || z>=H-2 || !(power>= -5.0 && power<=5.0) { return }
   mut int j= -2
   while j<=2 {
      mut int i= -2
      while i<=2 {
         def int k=N+x+i+W*(z+j)
         def f64 weight=i==0 && j==0 ? -1.0 : (i*i+j*j<=2 ? -0.5 : 0.3125)
         write_f(p,k,read_f(p,k)+weight*power)
         i+=1
      }
      j+=1
   }
}

fn step(ptr p,f64 depth=0.36,f64 freeboard=0.0) {
   if !p || !(depth>=0.1 && depth<=1.0) { return }
   ;; Even at maximum depth c*dt/dx < 0.28. Read the old field throughout
   ;; the velocity pass so every interior flux cancels its opposite.
   def f64 k=9.81*depth*DT/(DX*DX)
   mut int i=0
   while i<N {
      def int x=i%W
      def f64 h=read_f(p,i)
      def f64 lap=(x>0 ? read_f(p,i-1) : h)+(x<W-1 ? read_f(p,i+1) : h)+
      (i>=W ? read_f(p,i-W) : h)+(i<N-W ? read_f(p,i+W) : h)-4.0*h
      write_f(p,N+i,(read_f(p,N+i)+k*lap)*0.989)
      i+=1
   }
   def f64 y=heave(p),v=read_f(p,2*N+1)
   def f64 draft=low(0.20,high(0.0,0.10+read_f(p,CENTRE)-y))
   def f64 dy=DT*(v+DT*(98.1*draft-9.81-4.5*v))
   write_f(p,2*N,y+dy)
   write_f(p,2*N+1,dy/DT)
   ;; The rising float draws down the water below and returns it at the rim.
   splash(p,W/2,H/2,low(0.16,high(-0.16,dy*4.0)))
   i=0
   mut f64 crest=0.0
   while i<N {
      def f64 h=read_f(p,i)+DT*read_f(p,N+i)
      write_f(p,i,h)
      if abs(h)>crest { crest=abs(h) }
      i+=1
   }
   ;; In a shallow display tank dissipate excess energy at the rim.
   ;; Scaling the whole field preserves zero mean and avoids flat-topped
   ;; waves. Bound velocity too so repeated impacts cannot pump the tank.
   if freeboard>0.0 && crest>freeboard {
      def f64 ratio=freeboard/crest
      i=0
      while i<2*N { write_f(p,i,read_f(p,i)*ratio) i+=1 }
      crest=freeboard
   }
   write_f(p,2*N+2,crest)
}
