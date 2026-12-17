;; Stereo-linked dynamics. One insert owns all of its filter and gain memory.
module core.os.sound.daw.dynamics(compress,limit,split)
use core
use core.tbuf (f64buf_load as gf,f64buf_store as sf)

@inline
fn _max(f64 a,f64 b) f64 { a>b ? a : b }

@inline
fn _abs(f64 a) f64 { a<0.0 ? -a : a }

;; Trapezoidal Butterworth section. Outputs 0 and 1 are low and high.
;; The all-pass matches the phase of a summed LR4 split.
fn _section(ptr e,int z,f64 x,f64 g,int mode) f64 {
   def d=1.4142135623730951
   def p=gf(e,z)
   def q=gf(e,z+1)
   def band=(p+g*(x-q))/(1.0+g*(g+d))
   def low=q+g*band
   sf(e,z,2.0*band-p)
   sf(e,z+1,2.0*low-q)
   mode==0 ? low : (mode==1 ? x-low-d*band : x-2.0*d*band)
}

fn _pair(ptr e,int z,f64 x,f64 g,int mode) f64 {
   def first=_section(e,z,x,g,mode)
   _section(e,z+2,first,g,mode)
}

fn split(ptr e,int z,f64 x,f64 lower,f64 upper) {
   "Split at two prewarped frequencies. Results occupy words 18 through 20."
   def bass=_pair(e,z,x,lower,0)
   def rest=_pair(e,z+4,x,lower,1)
   sf(e,z+18,_section(e,z+8,bass,upper,2))
   sf(e,z+19,_pair(e,z+10,rest,upper,0))
   sf(e,z+20,_pair(e,z+14,rest,upper,1))
}

fn compress(ptr e,int z,f64 l,f64 r,f64 threshold,f64 response,f64 hz) {
   ;; Crossovers at 180 Hz and 2.8 kHz. Each band drives an independent
   ;; 4:1 slope in linear amplitude, with shared left/right gain reduction.
   def lo=565.4866776461628/hz
   def hi=8796.45943005142/hz
   def lower=__flt_sin(lo)/__flt_sin(1.5707963267949+lo)
   def upper=__flt_sin(hi)/__flt_sin(1.5707963267949+hi)
   split(e,z+16,l,lower,upper)
   split(e,z+40,r,lower,upper)
   mut a,b=0.0,0.0
   mut i=0
   while i<3 {
      def x=gf(e,z+34+i)
      def y=gf(e,z+58+i)
      def peak=_max(_abs(x),_abs(y))
      def old=gf(e,z+4+i)
      def speed=peak>old ? 500.0 : (3.0+27.0*response)
      def env=old+(peak-old)*(speed/hz)
      sf(e,z+4+i,env)
      def ceiling=0.003+threshold*threshold
      def gain=env>ceiling ? 0.25+0.75*ceiling/env : 1.0
      a+=x*gain b+=y*gain
      i+=1
   }
   sf(e,z+8,a) sf(e,z+9,b)
}

;; Three fractional Lagrange phases between the two inner taps. Bounding
;; positive and negative lobes separately remains safe when adjacent output
;; samples receive different gain reductions.
fn _bound(f64 a,f64 b,f64 c,f64 d) f64 {
   def sum=a+b+c+d
   (_abs(a)+_abs(b)+_abs(c)+_abs(d)+_abs(sum))*0.5
}

fn _peak(f64 a,f64 b,f64 c,f64 d) f64 {
   def q1=_bound(-7.0*a,105.0*b,35.0*c,-5.0*d)/128.0
   def q2=_bound(-a,9.0*b,9.0*c,-d)/16.0
   def q3=_bound(-5.0*a,35.0*b,105.0*c,-7.0*d)/128.0
   _max(_abs(d),_max(q1,_max(q2,q3)))
}

fn limit(ptr e,int z,f64 l,f64 r,f64 ceiling,f64 release,f64 hz) {
   "Four-times intersample limiter with three frames of lookahead."
   def x=gf(e,z+10)
   def y=gf(e,z+11)
   def left=_peak(x,gf(e,z+12),gf(e,z+14),l)
   def right=_peak(y,gf(e,z+13),gf(e,z+15),r)
   def peak=_max(left,right)
   def reduction=peak>ceiling ? 1.0-ceiling/peak : 0.0
   ;; Every tap must obey all four interpolation windows containing it.
   def hold=_max(reduction,_max(gf(e,z+4),_max(gf(e,z+5),gf(e,z+6))))
   def attenuation=_max(hold,gf(e,z+7)*(1.0-(2.0+78.0*release)/hz))
   sf(e,z+7,attenuation)
   sf(e,z+4,gf(e,z+5)) sf(e,z+5,gf(e,z+6)) sf(e,z+6,reduction)
   sf(e,z+8,x*(1.0-attenuation)) sf(e,z+9,y*(1.0-attenuation))
   sf(e,z+10,gf(e,z+12)) sf(e,z+11,gf(e,z+13))
   sf(e,z+12,gf(e,z+14)) sf(e,z+13,gf(e,z+15))
   sf(e,z+14,l) sf(e,z+15,r)
}
