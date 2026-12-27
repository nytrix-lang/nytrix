;; Shaping, spectral ducking, pitch, retro sampling and clipping inserts.
;; Every routine works in the rack slot words it is given (and, for the
;; shaper, its producer-allocated history). No heap work in the sample loop.
;; Kinds are zero-based project IDs; outputs land in z+8 and z+9.
module core.os.sound.daw.sculpt(shapes,targets,bands,triggers,shape_level,shaper,duck,pitch,retro,clip,pack,unpack)
use core
use core.os.sound.daw.dynamics as dynamics
use core.tbuf (i64buf_load as gi,i64buf_store as si,f64buf_load as gf,f64buf_store as sf)

def list shapes=["Pump","Gate","Trance","Half speed","Stutter","Tape stop","Ramp up","Ramp down","Sine","Triangle","Chop","Drawn"]
def list targets=["Volume","Filter","Pan","Width","Crush","Drive","Time","Noise"]
def list bands=["Full","Low","Mid","High"]
def list triggers=["Tempo","Audio"]
def f64 tau=6.283185307179586

;; Shaper options pack into one small integer: shape, target, band, trigger.
fn pack(int shape,int target,int band=0,int trigger=0) int { (shape&15)|((target&15)<<4)|((band&3)<<8)|((trigger&1)<<10) }

fn unpack(int opts) list { [opts&15,(opts>>4)&15,(opts>>8)&3,(opts>>10)&1] }

@inline
fn _abs(f64 x) f64 { x<0.0 ? -x : x }

@inline
fn _clamp(f64 x) f64 { x<0.0 ? 0.0 : (x>1.0 ? 1.0 : x) }

@inline
fn _smooth(f64 x) f64 { x*x*(3.0-2.0*x) }

@inline
fn _frac(f64 x) f64 { x-float(int(x)) }

@inline
fn _sat(f64 x) f64 { x/(1.0+(x<0.0 ? -x : x)) }

@inline
fn _pole(ptr e,int off,f64 x,f64 k) f64 {
   def f64 old=gf(e,off)
   def f64 v=old+k*(x-old)
   ;; Flush decaying tails before they become slow subnormals.
   def f64 y=v<0.000000000000000000001 && v> -0.000000000000000000001 ? 0.0 : v
   sf(e,off,y)
   y
}

;; Zero-delay one-pole low pass; G=g/(1+g) with g the prewarped gain.
@inline
fn _lp(ptr e,int off,f64 x,f64 gain) f64 {
   def f64 s=gf(e,off)
   def f64 v=(x-s)*gain
   def f64 y=v+s
   def f64 next=y+v
   sf(e,off,next<0.000000000000000000001 && next> -0.000000000000000000001 ? 0.0 : next)
   y
}

@inline
fn _gain(f64 freq,f64 hz) f64 {
   def f64 w=3.141592653589793*(freq<hz*0.45 ? freq : hz*0.45)/hz
   def f64 g=__flt_sin(w)/__flt_sin(w+1.5707963267948966)
   g/(1.0+g)
}

fn shape_level(int id,f64 p,ptr plan,int steps) f64 {
   "Level of a named shape at cycle phase p in [0,1). One means unaffected."
   if id==0 { return _smooth(_clamp(p*1.6)) }
   if id==1 { return p<0.5 ? 1.0 : 0.0 }
   if id==2 {
      def f64 at=p*8.0
      def int step=int(at)&7
      return ((0xdb>>step)&1)==1 && _frac(at)<0.72 ? 1.0 : 0.0
   }
   if id==3 { return 1.0-0.5*p }
   if id==4 { return 1.0-float(int(p*4.0))*0.25 }
   if id==5 { return 1.0-0.5*p*p }
   if id==6 { return p }
   if id==7 { return 1.0-p }
   if id==8 { return 0.5-0.5*__flt_sin(tau*p+1.5707963267948966) }
   if id==9 { return p<0.5 ? 2.0*p : 2.0-2.0*p }
   if id==10 { return _frac(p*4.0)<0.5 ? 1.0 : 0.0 }
   if id==11 && plan {
      def f64 at=p*16.0
      def int i=int(at)&15
      def f64 a=gf(plan,steps+i)
      return a+(gf(plan,steps+((i+1)&15))-a)*_frac(at)
   }
   1.0
}

@inline
fn _history(ptr h,int index,int channel) f64 { load32_f32(h,16+index*8+channel*4) }

@inline
fn _tap(ptr h,int n,int cursor,int filled,f64 delay,int channel,f64 dry) f64 {
   def int whole=int(delay)
   if whole+2>=filled || whole+2>=n { return dry }
   mut int at=cursor-whole
   if at<0 { at+=n }
   def int prior=at>0 ? at-1 : n-1
   def f64 a=_history(h,at,channel)
   a+(_history(h,prior,channel)-a)*(delay-float(whole))
}

@inline
fn _noise(ptr e,int off) f64 {
   def int old=gi(e,off)
   def int next=((old==0 ? 22695477 : old)*1664525+1013904223)&4294967295
   si(e,off,next)
   float(next)/2147483648.0-1.0
}

@inline
fn _crush(f64 x,f64 u) f64 {
   def f64 steps=float(1<<int(15.0-12.0*u))
   def f64 y=(x<-4.0 ? -4.0 : (x>4.0 ? 4.0 : x))*steps
   float(int(y+(y<0.0 ? -0.5 : 0.5)))/steps
}

fn shaper(ptr e,int z,ptr h,int opts,int key,ptr plan,int steps,f64 l,f64 r,f64 depth,f64 rate,f64 hz,int beat_frames,f64 beat) {
   "Tempo or audio-triggered shape driving one target on a full or split band."
   if beat_frames<1 || beat<0.0 {
      sf(e,z+8,l) sf(e,z+9,r)
      return
   }
   def int id=opts&15,target=(opts>>4)&15,band=(opts>>8)&3
   def f64 beats=float(1<<int(rate*4.0+0.5))*0.25
   def f64 cycle=beats*float(beat_frames)
   mut f64 p=0.0
   if ((opts>>10)&1)==1 {
      ;; Restart on a transient in this signal or the chosen track.
      def f64 level=key>0 ? gf(e,117+key) : (_abs(l)>_abs(r) ? _abs(l) : _abs(r))
      def f64 fast=_pole(e,z+26,level,level>gf(e,z+26) ? 900.0/hz : 60.0/hz)
      def f64 slow=_pole(e,z+27,fast,6.0/hz)
      if gf(e,z+28)==0.0 && fast>slow*1.6+0.01 {
         sf(e,z+28,1.0)
         sf(e,z+25,0.0)
      } elif fast<slow*1.1 { sf(e,z+28,0.0) }
      p=gf(e,z+25)
      def f64 next=p+1.0/cycle
      sf(e,z+25,next>0.999999 ? 0.999999 : next)
   } else { p=_frac(beat/beats) }
   def f64 raw=shape_level(id,p,plan,steps)
   ;; Gate edges become ~1 ms ramps; slow shapes pass through unchanged.
   def f64 v=_pole(e,z+29,raw,1000.0/hz)
   def f64 u=depth*(1.0-v)
   def f64 m=1.0-u
   ;; Optionally process one crossover band and keep the others.
   mut f64 sl,sr=l,r
   mut f64 keep_l,keep_r=0.0,0.0
   if band>0 {
      def f64 lo=565.4866776461628/hz,hi=8796.45943005142/hz
      def f64 lower=__flt_sin(lo)/__flt_sin(1.5707963267949+lo)
      def f64 upper=__flt_sin(hi)/__flt_sin(1.5707963267949+hi)
      dynamics.split(e,z+40,l,lower,upper)
      dynamics.split(e,z+64,r,lower,upper)
      sl=gf(e,z+57+band) sr=gf(e,z+81+band)
      keep_l=gf(e,z+58)+gf(e,z+59)+gf(e,z+60)-sl
      keep_r=gf(e,z+82)+gf(e,z+83)+gf(e,z+84)-sr
   }
   mut f64 x,y=sl,sr
   if target==0 { x=sl*m y=sr*m }
   elif target==1 {
      def f64 g=_gain(20000.0*__flt_pow(2.0,-8.0*u),hz)
      x=_lp(e,z+36,_lp(e,z+35,sl,g),g)
      y=_lp(e,z+38,_lp(e,z+37,sr,g),g)
   } elif target==2 {
      def f64 pan=depth*(2.0*v-1.0)
      x=sl*(pan>0.0 ? 1.0-pan : 1.0)
      y=sr*(pan<0.0 ? 1.0+pan : 1.0)
   } elif target==3 {
      def f64 mid=0.5*(sl+sr),side=0.5*(sl-sr)*m
      x=mid+side y=mid-side
   } elif target==4 {
      def f64 step=1.0/(1.0+u*u*(hz/2000.0-1.0))
      def f64 phase=gf(e,z+31)+step
      if phase>=1.0 || gi(e,z+34)==0 {
         si(e,z+34,1)
         sf(e,z+31,phase>=1.0 ? phase-1.0 : 0.0)
         sf(e,z+32,_crush(sl,u)) sf(e,z+33,_crush(sr,u))
      } else { sf(e,z+31,phase) }
      x=gf(e,z+32) y=gf(e,z+33)
   } elif target==5 {
      def f64 drive=1.0+20.0*u
      x=sl*(1.0-u)+u*_sat(sl*drive)
      y=sr*(1.0-u)+u*_sat(sr*drive)
   } elif target==6 && h {
      ;; The shape sets a time offset: a falling level drags the playhead
      ;; back (tape stop, half speed); steps replay earlier slices (stutter).
      def int n=gi(h,1)
      if beat<gf(e,z+20) { si(e,z+16,0) si(e,z+17,0) }
      sf(e,z+20,beat)
      def int cursor=gi(e,z+16)
      def int filled=gi(e,z+17)<n ? gi(e,z+17)+1 : n
      store32_f32(h,sl,16+cursor*8)
      store32_f32(h,sr,20+cursor*8)
      def f64 limit=float(n-4)
      def f64 want=depth*(1.0-raw)*cycle
      def f64 delay=_pole(e,z+30,want<limit ? want : limit,2000.0/hz)
      x=_tap(h,n,cursor,filled,delay,0,sl)
      y=_tap(h,n,cursor,filled,delay,1,sr)
      si(e,z+16,cursor+1<n ? cursor+1 : 0)
      si(e,z+17,filled)
   } elif target==7 {
      def f64 hiss=_noise(e,z+39)*u*0.18
      x=sl+hiss y=sr+hiss
   }
   sf(e,z+8,keep_l+x) sf(e,z+9,keep_r+y)
}

;; Nine octave band-pass detectors (50 Hz .. 12.8 kHz) follow the key. Each
;; band of the processed signal is cut by a matching serial bell, as deep as
;; the key is loud there. A bell at unity gain is exactly transparent.
@inline
fn _band(ptr e,int off,f64 x,f64 g,f64 k) f64 {
   ;; Zero-delay state-variable band pass with unity gain at its centre.
   def f64 a=gf(e,off),b=gf(e,off+1)
   def f64 v1=(a+g*(x-b))/(1.0+g*(g+k))
   def f64 v2=b+g*v1
   def f64 na=2.0*v1-a,nb=2.0*v2-b
   sf(e,off,na<0.000000000000000000001 && na> -0.000000000000000000001 ? 0.0 : na)
   sf(e,off+1,nb<0.000000000000000000001 && nb> -0.000000000000000000001 ? 0.0 : nb)
   v1*k
}

fn duck(ptr e,int z,int opts,int key,int keys,f64 l,f64 r,f64 depth,f64 release,f64 hz) {
   "Spectral sidechain ducking over nine octave bands; opts holds the band range."
   def int lo=opts&15,hi=(opts>>4)&15
   if gf(e,z+87)!=hz {
      ;; Coefficients depend only on the sample rate.
      sf(e,z+87,hz)
      mut int c=0
      mut f64 centre=50.0
      while c<9 {
         def f64 q=3.141592653589793*(centre<hz*0.45 ? centre : hz*0.45)/hz
         sf(e,z+78+c,__flt_sin(q)/__flt_sin(q+1.5707963267948966))
         centre*=2.0
         c+=1
      }
   }
   def f64 source=key>0 ? gf(e,keys+5+key) : 0.5*(l+r)
   def f64 attack=1.0/(hz*0.004)
   def f64 fall=1.0/(hz*(0.03+0.77*release))
   mut f64 x,y=l,r
   mut int i=0
   while i<9 {
      def f64 g=gf(e,z+78+i)
      def f64 level=_abs(_band(e,z+60+2*i,source,g,0.25))
      def f64 env=_pole(e,z+48+i,level,level>gf(e,z+48+i) ? attack : fall)
      if i>=lo && i<=hi {
         def f64 over=env>0.006 ? env-0.006 : 0.0
         ;; At most -18 dB per band, reached smoothly as the key rises.
         def f64 cut=0.875*(1.0-1.0/(1.0+16.0*depth*over))
         x-=cut*_band(e,z+90+2*i,x,g,0.6)
         y-=cut*_band(e,z+108+2*i,y,g,0.6)
      }
      i+=1
   }
   sf(e,z+8,x) sf(e,z+9,y)
}

@inline
fn _ring(ptr e,int base,int cursor,f64 delay) f64 {
   def int whole=int(delay)
   def f64 a=gf(e,base+((cursor-whole)&4095))
   a+(delay-float(whole))*(gf(e,base+((cursor-whole-1)&4095))-a)
}

@inline
fn _shift(ptr e,int base,int cursor,f64 p,f64 span,bool up) f64 {
   def f64 q=p<0.5 ? p+0.5 : p-0.5
   def f64 t=p<0.5 ? 2.0*p : 2.0-2.0*p
   def f64 w=t*t*(3.0-2.0*t)
   def f64 a=up ? (1.0-p)*span : p*span
   def f64 b=up ? (1.0-q)*span : q*span
   _ring(e,base,cursor,2.0+a)*w+_ring(e,base,cursor,2.0+b)*(1.0-w)
}

fn pitch(ptr e,int z,f64 l,f64 r,f64 amount,f64 window,f64 hz) {
   "Granular pitch shift of -12..+12 semitones; amount 0.5 is unison."
   def int cursor=gi(e,z+16)
   def int left=z+32,right=z+4128
   sf(e,left+cursor,l) sf(e,right+cursor,r)
   si(e,z+16,(cursor+1)&4095)
   def f64 semis=float(int(amount*24.0+0.5))-12.0
   if semis==0.0 {
      sf(e,z+8,l) sf(e,z+9,r)
      return
   }
   if gf(e,z+18)!=semis {
      sf(e,z+18,semis)
      sf(e,z+19,__flt_pow(2.0,semis/12.0))
   }
   def f64 ratio=gf(e,z+19)
   def bool up=ratio>1.0
   def f64 span=hz*(0.012+0.028*window)
   def f64 old=gf(e,z+17)
   def f64 next=old+(up ? ratio-1.0 : 1.0-ratio)/span
   sf(e,z+17,next>=1.0 ? next-1.0 : next)
   sf(e,z+8,_shift(e,left,cursor,old,span,up))
   sf(e,z+9,_shift(e,right,cursor,old,span,up))
}

@inline
fn _eight(f64 x) f64 {
   def f64 y=(x<-1.0 ? -1.0 : (x>1.0 ? 1.0 : x))*127.0
   float(int(y+(y<0.0 ? -0.5 : 0.5)))/127.0
}

fn retro(ptr e,int z,f64 l,f64 r,f64 amount,f64 tone,f64 hz) {
   "Eight-bit zero-order-hold playback (28.9 down to 3.6 kHz) with no anti-alias filter."
   ;; A two-pole RC-style output low pass darkens as tone rises, like the
   ;; DAC and LED filter of a classic four-channel home computer.
   if gi(e,z+30)==0 || gf(e,z+26)!=amount || gf(e,z+27)!=tone {
      ;; Recompute the hold step and filter only when a control moves.
      si(e,z+30,1)
      sf(e,z+26,amount) sf(e,z+27,tone)
      sf(e,z+28,28867.0*__flt_pow(2.0,-3.0*amount)/hz)
      sf(e,z+29,_gain(20000.0*__flt_pow(2.0,-2.6*tone),hz))
   }
   def f64 phase=gf(e,z+16)+gf(e,z+28)
   if phase>=1.0 || gi(e,z+19)==0 {
      si(e,z+19,1)
      sf(e,z+16,phase>=1.0 ? phase-1.0 : 0.0)
      sf(e,z+17,_eight(l)) sf(e,z+18,_eight(r))
   } else { sf(e,z+16,phase) }
   def f64 g=gf(e,z+29)
   sf(e,z+8,_lp(e,z+21,_lp(e,z+20,gf(e,z+17),g),g))
   sf(e,z+9,_lp(e,z+23,_lp(e,z+22,gf(e,z+18),g),g))
}

@inline
fn _clip1(f64 x,f64 drive,f64 soft) f64 {
   def f64 t=x*drive
   def f64 hard=t<-1.0 ? -1.0 : (t>1.0 ? 1.0 : t)
   ;; Cubic knee reaching exactly 1 at |t|=1.5.
   def f64 c=t<-1.5 ? -1.5 : (t>1.5 ? 1.5 : t)
   def f64 knee=c-0.14814814814814814*c*c*c
   0.891*(hard+(knee-hard)*soft)
}

fn clip(ptr e,int z,f64 l,f64 r,f64 amount,f64 soft) {
   "Drive into a -1 dBFS ceiling; softness blends a hard and cubic knee."
   def f64 drive=1.0+15.0*amount*amount
   sf(e,z+8,_clip1(l,drive,soft)) sf(e,z+9,_clip1(r,drive,soft))
}
