;; Peaking EQ with a stereo-linked, band-local detector. The controller
;; converts dB values and prewarps center frequencies only when editing.
module core.os.sound.daw.equalizer(labels,valid,compile,run)
use core
use core.math (pow,sin,cos)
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
