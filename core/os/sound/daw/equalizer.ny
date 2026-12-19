;; Peaking EQ with a stereo-linked, band-local detector. The controller
;; converts dB values and prewarps center frequencies only when editing.
module core.os.sound.daw.equalizer(labels,centers,valid,compile,run,response)
use core
use core.math (pow,sin,cos,log10)
use core.tbuf (f64buf_load as gf,f64buf_store as sf)

def list labels=["63 Hz","125 Hz","250 Hz","500 Hz","1 kHz","2 kHz","4 kHz","8 kHz"]
def list centers=[63.0,125.0,250.0,500.0,1000.0,2000.0,4000.0,8000.0]

fn valid(any bands) bool {
   if !is_list(bands) || bands.len!=8 { return false }
   for db in bands {
      if (!is_int(db) && !is_float(db)) || !(db>= -12.0 && db<=12.0) { return false }
   }
   true
}

fn response(list bands,int rate,f64 frequency) f64 {
   "Static response of the actual cascaded TPT state-variable peaking filters, in dB. Dynamic EQ reaches this curve at full detector engagement."
   if !valid(bands) || rate<16001 || !(frequency>0.0 && frequency<float(rate)*0.5) { return 0.0 }
   def f64 angle=3.141592653589793*frequency/float(rate)
   def f64 u=sin(angle)/cos(angle)
   mut f64 db=0.0
   for i in range(8) {
      def f64 boost=float(bands[i])
      if boost==0.0 { continue }
      def f64 center=3.141592653589793*float(centers[i])/float(rate)
      def f64 g=sin(center)/cos(center)
      def f64 delta=g*g-u*u
      def f64 mid=0.7*g*u
      def f64 gain=pow(10.0,boost*0.05)
      def f64 numerator=delta*delta+mid*mid*gain*gain
      def f64 denominator=delta*delta+mid*mid
      if denominator>0.0 && numerator>0.0 { db+=10.0*log10(numerator/denominator) }
   }
   db
}

fn compile(ptr p,int row,dict fx,int rate) {
   def bands=fx.get("bands",[])
   for i in range(8) {
      def angle=3.141592653589793*float(centers[i])/float(rate)
      def db=float(bands.get(i,0.0))
      sf(p,row+2*i,sin(angle)/cos(angle))
      sf(p,row+2*i+1,pow(10.0,db*0.05)-1.0)
   }
}

fn _band(ptr e,int z,f64 x,f64 g) f64 {
   def a=gf(e,z)
   def b=gf(e,z+1)
   def mid=(a+g*(x-b))/(1.0+g*(g+0.7))
   sf(e,z,2.0*mid-a)
   sf(e,z+1,b+2.0*g*mid)
   0.7*mid
}

fn run(ptr e,ptr p,int z,int row,f64 l,f64 r,bool dynamic,f64 amount,f64 rate,f64 hz) {
   mut x,y=l,r
   mut i=0
   while i<8 {
      def g=gf(p,row+2*i)
      def gain=gf(p,row+2*i+1)
      if gain!=0.0 {
         def slot=z+16+6*i
         def a=_band(e,slot,x,g)
         def b=_band(e,slot+2,y,g)
         mut mix=1.0
         if dynamic {
            def left=a<0.0 ? -a : a
            def right=b<0.0 ? -b : b
            def level=left>right ? left : right
            def old=gf(e,slot+4)
            def value=old+(level-old)*(level>old ? 500.0 : 4.0+40.0*rate)/hz
            sf(e,slot+4,value)
            def threshold=0.0001+amount*amount*0.2
            mix=value>threshold ? 1.0-threshold/value : 0.0
         }
         x+=a*gain*mix y+=b*gain*mix
      }
      i+=1
   }
   sf(e,z+8,x) sf(e,z+9,y)
}
