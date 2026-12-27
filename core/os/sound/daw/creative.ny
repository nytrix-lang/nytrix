;; Stereo inserts using the rack's existing per-slot storage. No heap work
;; or shared state in the sample loop. Kinds are zero-based project IDs.
module core.os.sound.daw.creative(run)
use core
use core.tbuf (i64buf_load as gi,i64buf_store as si,f64buf_load as gf,f64buf_store as sf)

def f64 tau=6.283185307179586

@inline
fn _phase(ptr e,int off,f64 step) f64 {
   def f64 p=gf(e,off)
   def f64 next=p+step
   sf(e,off,next>=1.0 ? next-1.0 : next)
   p
}

@inline
fn _pole(ptr e,int off,f64 x,f64 k) f64 {
   def f64 old=gf(e,off)
   def f64 out=old+k*(x-old)
   sf(e,off,out)
   out
}

@inline
fn _tap(ptr e,int base,int cursor,f64 delay) f64 {
   def int whole=int(delay)
   def f64 frac=delay-float(whole)
   def f64 a=gf(e,base+((cursor-whole)&4095))
   a+frac*(gf(e,base+((cursor-whole-1)&4095))-a)
}

@inline
fn _pitch(ptr e,int base,int cursor,f64 p,f64 span,bool up) f64 {
   ;; Complementary windows hide the head wrapping to the other end.
   ;; Slope -1 reads two samples per frame, +0.5 reads one per two.
   def f64 q=p<0.5 ? p+0.5 : p-0.5
   def f64 t=p<0.5 ? 2.0*p : 2.0-2.0*p
   def f64 w=t*t*(3.0-2.0*t)
   def f64 d=up ? (1.0-p)*span : p*span
   def f64 other=up ? (1.0-q)*span : q*span
   _tap(e,base,cursor,2.0+d)*w+_tap(e,base,cursor,2.0+other)*(1.0-w)
}

@inline
fn _ensemble(ptr e,int base,int cursor,f64 p,f64 depth,f64 hz) f64 {
   def f64 a=hz*(0.012+0.004*depth*__flt_sin(tau*p))
   def f64 b=hz*(0.018+0.005*depth*__flt_sin(tau*(p+0.3333333333)))
   def f64 c=hz*(0.026+0.006*depth*__flt_sin(tau*(p+0.6666666667)))
   (_tap(e,base,cursor,a)+_tap(e,base,cursor,b)+_tap(e,base,cursor,c))/3.0
}

@inline
fn _resonate(ptr e,int off,f64 x,f64 freq,f64 radius,f64 hz) f64 {
   ;; A complex pole pair avoids unbounded low-note gain as pitch drops.
   def f64 p=tau*freq/hz
   def f64 sn=__flt_sin(p),cs=__flt_sin(p+1.57079632679)
   def f64 u=gf(e,off),v=gf(e,off+1)
   def f64 real=(1.0-radius)*x+radius*(cs*u-sn*v)
   sf(e,off,real) sf(e,off+1,radius*(sn*u+cs*v))
   real
}

fn _chord(ptr e,int off,f64 x,f64 freq,f64 radius,f64 hz) f64 {
   def f64 one=_resonate(e,off,x,freq,radius,hz)
   def f64 fifth=_resonate(e,off+2,x,freq*1.5,radius,hz)
   def f64 octave=_resonate(e,off+4,x,freq*2.0,radius,hz)
   2.0*one+1.6*fifth+1.3*octave
}

@inline
fn _sat(f64 x) f64 { x/(1.0+(x<0.0 ? -x : x)) }

fn _color(ptr e,int off,int kind,f64 x,f64 amount,f64 rate,f64 hz) f64 {
   if kind==48 {
      def f64 high=x-_pole(e,off,x,0.04+0.64*rate*rate)
      return x+amount*0.55*(_sat(high*8.0)-high)
   }
   def f64 biased=x*(2.0+32.0*amount)
   def f64 clipped=_sat(biased<0.0 ? biased*0.33 : biased)
   def f64 ac=clipped-_pole(e,off,clipped,85.0/hz)
   _pole(e,off+1,ac,0.03+0.94*rate*rate)
}

fn run(ptr e,int z,int kind,f64 l,f64 r,f64 a,f64 b,f64 hz) {
   mut f64 x=l,y=r
   if (kind>=43 && kind<=46) || kind==51 {
      def int cursor=gi(e,z+16)
      def int left=z+32,right=z+4128
      sf(e,left+cursor,l) sf(e,right+cursor,r)
      si(e,z+16,(cursor+1)&4095)
      if kind==43 || kind==44 {
         def f64 span=hz*(0.009+0.032*b)
         def f64 phase=_phase(e,z+17,(kind==43 ? 1.0 : 0.5)/span)
         x=_pitch(e,left,cursor,phase,span,kind==43)*(0.25+1.25*a)
         y=_pitch(e,right,cursor,phase,span,kind==43)*(0.25+1.25*a)
      } elif kind==45 {
         def f64 phase=_phase(e,z+17,(0.2+11.8*b*b)/hz)
         def f64 delay=hz*(0.0045+0.004*a*__flt_sin(tau*phase))
         x=_tap(e,left,cursor,delay) y=_tap(e,right,cursor,delay)
      } elif kind==46 {
         def f64 phase=_phase(e,z+17,(0.08+1.9*b*b)/hz)
         x=_ensemble(e,left,cursor,phase,a,hz)
         y=_ensemble(e,right,cursor,phase+0.25,a,hz)
      } else {
         def f64 delay=hz*(0.0005+0.0245*a)
         if b<0.5 { x=_tap(e,left,cursor,delay) } else { y=_tap(e,right,cursor,delay) }
      }
   } elif kind==47 {
      def f64 freq=55.0+825.0*a*a
      def f64 radius=1.0-(10.0+320.0*(1.0-b)*(1.0-b))/hz
      x=_chord(e,z+16,l,freq,radius,hz) y=_chord(e,z+24,r,freq,radius,hz)
   } elif kind==48 || kind==49 {
      x=_color(e,z+16,kind,l,a,b,hz) y=_color(e,z+20,kind,r,a,b,hz)
   } elif kind==50 {
      def f64 peak=(l<0.0 ? -l : l)+(r<0.0 ? -r : r)
      def f64 fast=_pole(e,z+16,peak,peak>gf(e,z+16) ? 1400.0/hz : 30.0/hz)
      def f64 slow=_pole(e,z+17,fast,1.0/(hz*(0.006+0.38*b*b)))
      def f64 gain=fast>slow ? 1.0-a*(fast-slow)/(fast+0.00001) : 1.0
      x=l*gain y=r*gain
   } elif kind==52 {
      def f64 phase=_phase(e,z+16,(0.04+11.96*b*b)/hz)
      def f64 pan=a*__flt_sin(tau*phase)
      x=l*(pan>0.0 ? 1.0-pan : 1.0)
      y=r*(pan<0.0 ? 1.0+pan : 1.0)
   }
   sf(e,z+8,x) sf(e,z+9,y)
}
