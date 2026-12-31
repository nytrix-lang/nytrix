;; Four independent periodic height fields. Generate once in Ny, then
;; transport the bands at different speeds in waterFace. One 16 KiB
;; linear texture, no per-frame transfers or render-thread FFTs.
module core.os.render.viewer.graphics.environment.spectrum(generate,SIZE,install,texture)
use core
use core.math (cos,sin,sqrt,exp,abs)
use core.math.transform.fft as transform
use core.tbuf

def int SIZE=64
mut int _texture= -1

fn install(int id) { _texture=id }

fn texture() int { _texture }

fn _axis(any plan,ptr re,ptr im,ptr a,ptr b,int stride) {
   for i in range(SIZE) {
      def int origin=stride==1 ? i*SIZE : i
      for j in range(SIZE) {
         def int k=origin+j*stride
         f64buf_store(a,j,f64buf_load(re,k))
         f64buf_store(b,j,f64buf_load(im,k))
      }
      transform.ifft(plan,a,b)
      for j in range(SIZE) {
         def int k=origin+j*stride
         f64buf_store(re,k,f64buf_load(a,j))
         f64buf_store(im,k,f64buf_load(b,j))
      }
   }
}

fn generate() ptr {
   "RGBA8, each channel a real inverse transform. Caller frees the pixels."
   def ptr pixels=malloc(4*SIZE*SIZE)
   if !pixels { return 0 }
   def plan=transform.fft_plan(SIZE)
   def ptr re=f64buf_new(SIZE*SIZE),im=f64buf_new(SIZE*SIZE)
   def ptr a=f64buf_new(SIZE),b=f64buf_new(SIZE)
   mut int seed=813
   for band in range(4) {
      memset(re,0,SIZE*SIZE*8) memset(im,0,SIZE*SIZE*8)
      for j in range(SIZE) { for i in range(SIZE) {
            def int k=j*SIZE+i,mirror=((SIZE-j)%SIZE)*SIZE+(SIZE-i)%SIZE
            if mirror<=k { continue }
            def f64 x=float(i<SIZE/2 ? i : i-SIZE),z=float(j)
            def f64 r=x*x+z*z
            if r>484.0 { continue }
            ;; Directional Phillips spectrum with a low-frequency cut.
            def f64 d=(x+z*(0.24+0.12*float(band)))/sqrt(r)
            def f64 amp=exp(-2.0/r-r/260.0)*(0.15+abs(d))/r
            seed=(seed*16807)%2147483647
            def f64 phase=float(seed)*2.92583616e-9
            def f64 u=amp*cos(phase),v=amp*sin(phase)
            f64buf_store(re,k,u) f64buf_store(im,k,v)
            f64buf_store(re,mirror,u) f64buf_store(im,mirror,-v)
         } }
      _axis(plan,re,im,a,b,1)
      _axis(plan,re,im,a,b,SIZE)
      mut f64 peak=0.000001
      for k in range(SIZE*SIZE) {
         def f64 value=abs(f64buf_load(re,k))
         if value>peak { peak=value }
      }
      for k in range(SIZE*SIZE) { store8(pixels,int(128.0+127.0*f64buf_load(re,k)/peak),4*k+band) }
   }
   pixels
}
