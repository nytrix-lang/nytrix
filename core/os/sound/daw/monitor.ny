;; The 48 kHz device thread owns K-weighting and a 400 ms energy ring.
;; A single pending display snapshot may be skipped, never waited on.
module core.os.sound.daw.monitor(create,release,capture,analyzer,read,shift)
use core
use core.os.atomic as atom
use core.tbuf (f64buf_new,f64buf_load as gf,f64buf_store as sf,i64buf_store as si,i64buf_load as gi)
use core.math (log10,cos,sqrt)
use core.math.transform.fft as fft

def int bytes=8*(32+19200+512)
def int wave=32+19200

fn create() ptr {
   def p=malloc(bytes)
   if p { memset(p,0,bytes) }
   p
}

fn release(ptr p) { if p { free(p) } }

;; ITU-R BS.1770-5, Annex 1, Tables 1 and 2, at 48 kHz only.
fn _weight(ptr p,int off,f64 x) f64 {
   def y=1.53512485958697*x+gf(p,off)
   sf(p,off,gf(p,off+1)-2.69169618940638*x+1.69065929318241*y)
   sf(p,off+1,1.19839281085285*x-0.73248077421585*y)
   def result=y+gf(p,off+2)
   sf(p,off+2,gf(p,off+3)-2.0*y+1.99004745483398*result)
   sf(p,off+3,y-0.99007225036621*result)
   result
}

fn _sample(ptr data,int offset) f64 {
   def int n=load16(data,offset)
   def int signed=((n+32768)&65535)-32768
   float(signed)*0.000030517578125
}

fn capture(ptr p,ptr data) {
   "Consume a block of 512 interleaved S16 stereo frames."
   ;; Publish a device-block timestamp with each snapshot. A skipped
   ;; display frame still advances spectrogram time by the right amount.
   def int block=gi(p,20)+1
   si(p,20,block)
   def ready=int(atom.atomic_load(p,0))==0
   mut pos=gi(p,8)
   mut energy=gf(p,9)
   mut i=0
   while i<512 {
      def l=_sample(data,i*4)
      def r=_sample(data,i*4+2)
      if ready { sf(p,wave+i,(l+r)*0.5) }
      def a=_weight(p,12,l)
      def b=_weight(p,16,r)
      def next=a*a+b*b
      energy+=next-gf(p,32+pos)
      sf(p,32+pos,next)
      pos+=1
      if pos==19200 { pos=0 }
      i+=1
   }
   si(p,8,pos) sf(p,9,energy)
   if ready { si(p,11,block) sf(p,10,energy/19200.0) atom.atomic_store(p,1,0) }
}

fn analyzer() dict {
   mut scope,bins=[],[]
   for i in range(256) { scope=scope.append(0.0) bins=bins.append(0.0) }
   {"plan":fft.fft_plan(512),"re":f64buf_new(512),"im":f64buf_new(512),"scope":scope,"bins":bins,"lufs":-120.0}
}

fn read(dict view,ptr p) bool {
   "Window and transform on the display thread after releasing the snapshot."
   if !p || int(atom.atomic_load(p,0))!=1 { return false }
   def re=view["re"]
   def im=view["im"]
   def energy=gf(p,10)
   view["block"]=gi(p,11)
   memcpy(re,ptr_add(p,wave*8),4096)
   atom.atomic_store(p,0,0)
   view["lufs"]=energy>0.000000000001 ? -0.691+10.0*log10(energy) : -120.0
   def scope=view["scope"]
   def bins=view["bins"]
   mut i=0
   while i<512 {
      def sample=gf(re,i)
      if (i&1)==0 { scope[i>>1]=sample }
      sf(re,i,sample*(0.5-0.5*cos(6.28318530718*float(i)/512.0)))
      sf(im,i,0.0)
      i+=1
   }
   fft.fft(view["plan"],re,im)
   i=0
   while i<256 {
      def a=gf(re,i)
      def b=gf(im,i)
      def magnitude=sqrt(a*a+b*b)/128.0
      def level=magnitude>0.0001 ? 1.0+0.25*log10(magnitude) : 0.0
      bins[i]=level
      i+=1
   }
   true
}

;; Two all-pass cascades fitted to a quarter-cycle phase difference.
;; Each section has transfer (z^-2 - a) / (1 - a z^-2).
fn _allpass(ptr p,int z,f64 x,f64 a) f64 {
   def y=gf(p,z)-x*a
   sf(p,z,gf(p,z+1)) sf(p,z+1,x+y*a)
   y
}

fn shift(ptr p,int z,f64 x,f64 sine,f64 cosine) f64 {
   def a=_allpass(p,z,x,0.10127723)
   def b=_allpass(p,z+2,a,0.57053068)
   def c=_allpass(p,z+4,b,0.85970604)
   def d=_allpass(p,z+6,c,0.96023423)
   def direct=_allpass(p,z+8,d,0.99054386)
   def f=_allpass(p,z+10,x,0.33305813)
   def g=_allpass(p,z+12,f,0.74771949)
   def h=_allpass(p,z+14,g,0.92445410)
   def j=_allpass(p,z+16,h,0.97970847)
   def delayed=gf(p,z+20)
   sf(p,z+20,_allpass(p,z+18,j,0.99725177))
   direct*cosine-delayed*sine
}
