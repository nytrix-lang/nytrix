;; Causal tempo-synced creative time processing. The producer allocates
;; a bounded stereo history for each active mixer slot; only the audio
;; owner writes samples. A reset invalidates history, never clears MB of
;; buffers in the render callback.
module core.os.sound.daw.fx(create,retain,release,run,run_timed,buffered,timed)
use core
use core.tbuf (i64buf_load as gi,i64buf_store as si,f64buf_load as gf,f64buf_store as sf)

@inline
fn buffered(int kind) bool { kind==24 || kind==25 || kind==39 || kind==40 || kind==53 }

@inline
fn timed(int kind) bool { buffered(kind) || kind==30 || kind==41 || kind==42 }

fn create(int kind,int hz) ptr {
   if !buffered(kind) || hz<44100 || hz>96000 { return 0 }
   ;; 40 BPM is the minimum project tempo. A four-beat half-rate grain
   ;; needs at most two beats of history; beat repeat at most one beat.
   ;; Reverse heads travel two beats into history for a one-beat grain.
   def int n=kind==24 || kind==40 || kind==53 ? hz*3+4 : (hz*3/2+4)
   def ptr h=malloc(16+n*8)
   if !h { return 0 }
   si(h,0,1) si(h,1,n)
   ;; Commit pages on the producer, not as the audio thread first uses them.
   memset(ptr_add(h,16),0,n*8)
   h
}

fn retain(ptr h) ptr {
   if h { si(h,0,gi(h,0)+1) }
   h
}

fn release(ptr h) {
   if !h { return }
   def int count=gi(h,0)-1
   if count==0 { free(h) }
   else { si(h,0,count) }
}

@inline
fn _history_sample(ptr h,int index,int channel) f64 {
   load32_f32(h,16+index*8+channel*4)
}

@inline
fn _write(ptr h,int index,f64 l,f64 r) {
   store32_f32(h,l,16+index*8)
   store32_f32(h,r,20+index*8)
   ;; Avoid boxing the final store in the audio callback.
   return
}

@inline
fn _tap(ptr h,int n,int cursor,int filled,f64 delay,int channel,f64 dry) f64 {
   def int whole=int(delay)
   if whole+1>=filled || whole+1>=n { return dry }
   mut int at=cursor-whole
   if at<0 { at+=n }
   def int prior=at>0 ? at-1 : n-1
   def f64 current=_history_sample(h,at,channel)
   def f64 previous=_history_sample(h,prior,channel)
   def f64 fraction=delay-float(whole)
   current*(1.0-fraction)+previous*fraction
}

@inline
fn _clamp(f64 x) f64 { x<0.0 ? 0.0 : (x>1.0 ? 1.0 : x) }

@inline
fn _smooth(f64 x) f64 { x*x*(3.0-2.0*x) }

fn _half(ptr e,int z,ptr h,f64 l,f64 r,f64 amount,int division,int beat_frames,f64 beat) {
   ;; Two staggered, half-rate reading heads. Delay increases at 0.5
   ;; samples/sample, so each head really reads at half input pitch.
   ;; Complementary raised-window crossfades suppress grain boundaries.
   def int n=gi(h,1)
   if gi(e,z+18)!=beat_frames || gi(e,z+19)!=division+1 || beat<gf(e,z+20) {
      si(e,z+16,0) si(e,z+17,0)
      si(e,z+18,beat_frames) si(e,z+19,division+1)
   }
   sf(e,z+20,beat)
   def int cursor=gi(e,z+16)
   def int filled=gi(e,z+17)<n ? gi(e,z+17)+1 : n
   _write(h,cursor,l,r)
   def f64 beats=float(1<<division)*0.25
   def f64 cycles=beat/beats
   def f64 phase=cycles-float(int(cycles))
   def f64 other=phase<0.5 ? phase+0.5 : phase-0.5
   def f64 grain=float(beat_frames)*beats
   def f64 d1=phase*grain*0.5
   def f64 d2=other*grain*0.5
   def f64 triangle=phase<0.5 ? phase*2.0 : (1.0-phase)*2.0
   def f64 w=triangle+(_smooth(triangle)-triangle)*amount
   def f64 x=_tap(h,n,cursor,filled,d1,0,l)*w+_tap(h,n,cursor,filled,d2,0,l)*(1.0-w)
   def f64 y=_tap(h,n,cursor,filled,d1,1,r)*w+_tap(h,n,cursor,filled,d2,1,r)*(1.0-w)
   ;; Smooth the transition from dry as the first grain history fills.
   def f64 ready=_clamp(float(filled)/(grain*0.5+2.0))
   sf(e,z+8,l+(x-l)*ready) sf(e,z+9,r+(y-r)*ready)
   si(e,z+16,cursor+1<n ? cursor+1 : 0)
   si(e,z+17,filled)
}

fn _repeat(ptr e,int z,ptr h,f64 l,f64 r,int repeats,int division,int beat_frames,f64 beat,f64 hz) {
   ;; Capture the first complete musical slice of each group, then play
   ;; that exact buffer on each subsequent slice. If inserted mid-slice,
   ;; wait for the next capture boundary rather than exposing stale bytes.
   def int subdivisions=16>>division
   def f64 slices=beat*float(subdivisions)
   def int slice=int(slices)
   def f64 phase=slices-float(slice)
   def int n=gi(h,1)
   def int key=1+division+repeats*8
   if gi(e,z+18)!=beat_frames || gi(e,z+19)!=key || beat<gf(e,z+20) {
      si(e,z+16,0) si(e,z+17,0) si(e,z+21,0)
      si(e,z+22,0) si(e,z+23,0)
      si(e,z+18,beat_frames) si(e,z+19,key)
   }
   sf(e,z+20,beat)
   def int prior=gi(e,z+21)-1
   if slice!=prior {
      if prior>=0 && slice==prior+1 && gi(e,z+22)>0 {
         si(e,z+17,gi(e,z+16))
      } elif slice!=prior+1 { si(e,z+17,0) }
      si(e,z+21,slice+1)
      si(e,z+23,0)
      ;; A musical boundary may lie between rounded integer frames.
      def bool capture=slice%repeats==0 && phase*float(beat_frames)/float(subdivisions)<2.0
      si(e,z+22,capture ? 1 : 0)
      if capture { si(e,z+16,0) si(e,z+17,0) }
   }
   mut f64 x,y=l,r
   if gi(e,z+22)>0 {
      def int at=gi(e,z+16)
      if at<n { _write(h,at,l,r) si(e,z+16,at+1) }
   } elif slice%repeats!=0 {
      def int count=gi(e,z+17)
      if count>0 {
         def int pos=gi(e,z+23)
         def int at=pos<count ? pos : count-1
         ;; A short edge crossfade into the unprocessed signal avoids
         ;; discontinuities on capture/retrigger boundaries.
         def f64 span=float(beat_frames)/float(subdivisions)
         def f64 edge=span*0.08<hz*0.002 ? span*0.08 : hz*0.002
         def f64 a=_clamp(float(pos)/(edge+1.0))
         def f64 b=_clamp((span-float(pos))/(edge+1.0))
         def f64 w=_smooth(a<b ? a : b)
         x=l+(_history_sample(h,at,0)-l)*w
         y=r+(_history_sample(h,at,1)-r)*w
         si(e,z+23,pos+1)
      }
   }
   sf(e,z+8,x) sf(e,z+9,y)
}

fn _echo(ptr e,int z,int kind,ptr h,f64 l,f64 r,f64 amount,int division,int frames,f64 beat) {
   def int n=gi(h,1)
   if gi(e,z+18)!=frames || gi(e,z+19)!=division+1 || beat<gf(e,z+20) {
      si(e,z+16,0) si(e,z+17,0)
      si(e,z+18,frames) si(e,z+19,division+1)
   }
   sf(e,z+20,beat)
   def int cursor=gi(e,z+16),filled=gi(e,z+17)
   def f64 cycles=float(16>>division)
   def f64 span=float(frames)/cycles
   mut f64 x=0.0,y=0.0
   if kind==39 {
      ;; Interpolate the previous history before writing the cross feedback.
      x=_tap(h,n,cursor,filled+1,span,1,0.0)
      y=_tap(h,n,cursor,filled+1,span,0,0.0)
   } else {
      def f64 p=beat*cycles-float(int(beat*cycles))
      def f64 q=p<0.5 ? p+0.5 : p-0.5
      def f64 w=_smooth(p<0.5 ? 2.0*p : 2.0-2.0*p)
      def f64 d1=2.0+2.0*p*span,d2=2.0+2.0*q*span
      x=_tap(h,n,cursor,filled+1,d1,0,0.0)*w+_tap(h,n,cursor,filled+1,d2,0,0.0)*(1.0-w)
      y=_tap(h,n,cursor,filled+1,d1,1,0.0)*w+_tap(h,n,cursor,filled+1,d2,1,0.0)*(1.0-w)
   }
   _write(h,cursor,l+0.82*amount*x,r+0.82*amount*y)
   si(e,z+16,cursor+1<n ? cursor+1 : 0)
   si(e,z+17,filled<n ? filled+1 : n)
   sf(e,z+8,x) sf(e,z+9,y)
}

fn run_timed(ptr e,int z,int kind,ptr h,f64 l,f64 r,f64 amount,f64 rate,f64 hz,int beat_frames,f64 beat) {
   ;; The rack's state begins at z; output is its ordinary stereo scratch.
   ;; No invented tempo for callers that don't supply a timeline clock.
   if beat_frames<1 || beat<0.0 {
      sf(e,z+8,l) sf(e,z+9,r)
      return
   }
   def int division=int(rate*4.0+0.5)
   if kind==24 && h { _half(e,z,h,l,r,amount,division,beat_frames,beat) }
   elif kind==25 && h { _repeat(e,z,h,l,r,2+int(amount*6.0+0.5),division,beat_frames,beat,hz) }
   elif (kind==39 || kind==40) && h { _echo(e,z,kind,h,l,r,amount,division,beat_frames,beat) }
   elif kind==41 || kind==42 {
      def f64 clock=beat*float(16>>division)
      def f64 phase=clock-float(int(clock))
      if kind==41 {
         ;; Dip on the beat, recover smoothly, then round the next downbeat.
         def f64 envelope=_smooth(_clamp(phase*1.35))*_smooth(_clamp((1.0-phase)*16.0))
         def f64 gain=1.0-amount*(1.0-envelope)
         sf(e,z+8,l*gain) sf(e,z+9,r*gain)
      } else {
         def int step=int(clock)&7
         def f64 level=float((0x4c7f295b>>(step*4))&15)/15.0
         def f64 target=1.0-amount*(1.0-level)
         def f64 cut=_pole(e,z+21,target,650.0/hz)
         def f64 k=_clamp((150.0+40200.0*cut*cut*cut)/hz)
         sf(e,z+8,_pole(e,z+22,l,k)) sf(e,z+9,_pole(e,z+23,r,k))
      }
   }
   elif kind==30 {
      def f64 cycles=beat*float(16>>division)
      def f64 phase=cycles-float(int(cycles))
      def f64 span=float(beat_frames)/float(16>>division)
      def f64 edge=span*0.05<hz*0.002 ? span*0.05 : hz*0.002
      def f64 rise=_clamp(phase*span/(edge+1.0))
      def f64 fall=_clamp((0.5-phase)*span/(edge+1.0))
      def f64 gate=1.0-amount*(1.0-_smooth(rise<fall ? rise : fall))
      sf(e,z+8,l*gate) sf(e,z+9,r*gate)
   } else { sf(e,z+8,l) sf(e,z+9,r) }
}

;; Original stereo color, dynamics and ambience processors.
;; No allocations or per-frame transcendental functions.
;; The rack owns reset, mix and routing.
@inline
fn _abs(f64 x) f64 { x<0.0 ? -x : x }

@inline
fn _max(f64 a,f64 b) f64 { a>b ? a : b }

@inline
fn _clip(f64 x,f64 lo,f64 hi) f64 { x<lo ? lo : (x>hi ? hi : x) }

@inline
fn _pole(ptr e,int off,f64 x,f64 k) f64 {
   def f64 old=gf(e,off)
   def f64 v=old+k*(x-old)
   sf(e,off,v)
   v
}

;; One shared wow/flutter clock preserves stereo imaging. The polynomial
;; oscillator is continuous, with matching derivatives at the wrap point.
@inline
fn _wave(ptr e,int off,f64 step) f64 {
   def f64 p=gf(e,off)
   def f64 t=2.0*p-1.0
   def f64 next=p+step
   sf(e,off,next>=1.0 ? next-1.0 : next)
   4.0*t*(1.0-_abs(t))
}

@inline
fn _noise(ptr e,int off,int seed,f64 hz) f64 {
   def int old=gi(e,off)
   def int next=((old==0 ? seed : old)*1664525+1013904223)&4294967295
   si(e,off,next)
   def f64 white=float(next)/2147483648.0-1.0
   def f64 colored=_pole(e,off+1,white,32000.0/(hz+32000.0))
   colored-_pole(e,off+2,colored,950.0/(hz+950.0))
}

@inline
fn _tape(ptr e,int off,int ring,int cursor,f64 x,f64 distance,f64 a,f64 age,f64 hz,int seed) f64 {
   sf(e,ring+cursor,x)
   def int whole=int(distance)
   def int at=(cursor-whole)&511
   def f64 sample=gf(e,ring+at)
   def f64 tap=sample+(distance-float(whole))*(gf(e,ring+((at+511)&511))-sample)
   def f64 cut=69000.0-48000.0*age
   def f64 low=_pole(e,off,tap,cut/(hz+cut))
   def f64 colored=tap+a*(low-tap)
   ;; Symmetric soft knee, bounded outside the rational approximation.
   def f64 drive=_clip(colored*(1.0+3.0*a),-3.0,3.0)
   def f64 square=drive*drive
   def f64 shaped=drive*(27.0+square)/(27.0+9.0*square)
   def f64 hiss=_noise(e,off+1,seed,hz)
   colored+a*(shaped/(1.0+0.6*a)-colored+hiss*(0.001+0.008*age*age))
}

fn _vintage(ptr e,int z,f64 l,f64 r,f64 a,f64 age,f64 hz) {
   def int cursor=gi(e,z+16)
   def f64 wow=_wave(e,z+17,(0.35+0.35*age)/hz)
   def f64 flutter=_wave(e,z+18,(4.0+7.0*age)/hz)
   def f64 distance=a*hz*(0.0012+0.00065*wow+0.00024*age*flutter)
   def f64 x=_tape(e,z+20,z+32,cursor,l,distance,a,age,hz,104729)
   def f64 y=_tape(e,z+24,z+544,cursor,r,distance,a,age,hz,15485863)
   si(e,z+16,(cursor+1)&511)
   sf(e,z+8,x) sf(e,z+9,y)
}

;; Complementary crossovers. Bass plus middle plus treble reconstructs the
;; original sample (also when mixed with dry), unlike phase-rotating splits.
@inline
fn _lift_gain(ptr e,int off,f64 l,f64 r,f64 floor,f64 ceiling,f64 depth,f64 speed,f64 hz) f64 {
   def f64 peak=_max(_abs(l),_abs(r))
   def f64 old=gf(e,off)
   def f64 attack=220.0+680.0*speed
   def f64 release=5.0+55.0*speed
   def f64 env=old+(peak-old)*(peak>old ? attack : release)/hz
   sf(e,off,env)
   ;; Lift quiet material without amplifying an empty/noisy input indefinitely.
   ;; The maximum upward gain is 4; the minimum downward gain is 0.25.
   mut f64 delta=0.0
   if env>ceiling {
      delta=0.75*(ceiling/env-1.0)
   } elif env<floor {
      def f64 boost=_clip(floor/(env+0.001)-1.0,0.0,3.0)
      def f64 gate=_clip((env-0.0004)/0.0036,0.0,1.0)
      delta=boost*gate
   }
   1.0+_pole(e,off+1,depth*delta,(80.0+320.0*speed)/hz)
}

fn _lift(ptr e,int z,f64 l,f64 r,f64 depth,f64 speed,f64 hz) {
   def f64 lo=1130.9733552923256/(hz+1130.9733552923256)
   def f64 hi=17592.91886010284/(hz+17592.91886010284)
   def f64 ll=_pole(e,z+16,l,lo)
   def f64 rl=_pole(e,z+17,r,lo)
   def f64 lm=_pole(e,z+18,l-ll,hi)
   def f64 rm=_pole(e,z+19,r-rl,hi)
   def f64 lh=l-ll-lm
   def f64 rh=r-rl-rm
   def f64 a=_lift_gain(e,z+20,ll,rl,0.075,0.24,depth,speed,hz)
   def f64 b=_lift_gain(e,z+22,lm,rm,0.055,0.19,depth,speed,hz)
   def f64 c=_lift_gain(e,z+24,lh,rh,0.035,0.14,depth,speed,hz)
   sf(e,z+8,l+ll*(a-1.0)+lm*(b-1.0)+lh*(c-1.0))
   sf(e,z+9,r+rl*(a-1.0)+rm*(b-1.0)+rh*(c-1.0))
}

;; Independent, odd-length rings at each supported sample rate. Each
;; all-pass stage increases echo density without adding resonant peaks.
@inline
fn _advance(ptr e,int off,int cursor,int cap,f64 scale) {
   def int length=int(float(cap)*scale)|1
   si(e,off,cursor+1>=length ? 0 : cursor+1)
}

@inline
fn _diffuse(ptr e,int off,int ring,int cap,f64 scale,f64 x,f64 g) f64 {
   def int cursor=gi(e,off)
   def f64 old=gf(e,ring+cursor)
   def f64 y=old-g*x
   sf(e,ring+cursor,x+g*y)
   _advance(e,off,cursor,cap,scale)
   y
}

@inline
fn _damped(ptr e,int off,int ring,int filter,f64 k,f64 dc) f64 {
   def f64 tap=gf(e,ring+gi(e,off))
   def f64 low=_pole(e,filter,tap,k)
   def f64 out=low-_pole(e,filter+4,low,dc)
   _abs(out)<0.00000000000000000001 ? 0.0 : out
}

@inline
fn _feed(ptr e,int off,int ring,int cap,f64 scale,f64 x) {
   def int cursor=gi(e,off)
   sf(e,ring+cursor,x)
   _advance(e,off,cursor,cap,scale)
}

;; Two all-pass diffusers per input and a four-line feedback delay network.
;; The Hadamard matrix divided by two is orthogonal; the feedback amplitude
;; stays <=0.98. Low-pass damping and the feedback DC cut cannot add gain.
;; The last occupied word is z+7711, well inside the rack slot.
fn _reverb(ptr e,int z,f64 l,f64 r,f64 decay,f64 damping,f64 hz) {
   def f64 scale=hz/96000.0
   def f64 left=_diffuse(e,z+17,z+169,211,scale,_diffuse(e,z+16,z+32,137,scale,l,0.62),0.53)
   def f64 right=_diffuse(e,z+19,z+537,241,scale,_diffuse(e,z+18,z+380,157,scale,r,0.62),0.53)
   def f64 cutoff=94000.0-84000.0*damping
   def f64 k=cutoff/(hz+cutoff)
   def f64 dc=220.0/(hz+220.0)
   def f64 u=_damped(e,z+20,z+778,z+24,k,dc)
   def f64 v=_damped(e,z+21,z+2139,z+25,k,dc)
   def f64 w=_damped(e,z+22,z+3760,z+26,k,dc)
   def f64 h=_damped(e,z+23,z+5631,z+27,k,dc)
   def f64 feedback=0.12+0.37*decay
   _feed(e,z+20,z+778,1361,scale,0.5*left+feedback*(u+v+w+h))
   _feed(e,z+21,z+2139,1621,scale,0.5*right+feedback*(u-v+w-h))
   _feed(e,z+22,z+3760,1871,scale,-0.5*right+feedback*(u+v-w-h))
   _feed(e,z+23,z+5631,2081,scale,0.5*left+feedback*(u-v-w+h))
   sf(e,z+8,0.35*(u+v+w-h))
   sf(e,z+9,0.35*(u-v+w+h))
}

@inline
fn _quantize(f64 x,f64 amount) f64 {
   if amount==0.0 { return x }
   def f64 steps=float(1<<int(15.0-13.0*amount))
   def f64 y=_clip(x,-8.0,8.0)*steps
   float(int(y+(y<0.0 ? -0.5 : 0.5)))/steps
}

fn _degrade(ptr e,int z,f64 l,f64 r,f64 amount,f64 rate,f64 hz) {
   ;; Both channels share one fractional sample clock. The slowest rate
   ;; is 800 Hz at every engine sample rate.
   def f64 step=1.0/(1.0+rate*rate*(hz/800.0-1.0))
   def f64 phase=gf(e,z+17)+step
   if gi(e,z+16)==0 || phase>=1.0 || rate==0.0 {
      si(e,z+16,1)
      sf(e,z+17,phase>=1.0 ? phase-1.0 : 0.0)
      sf(e,z+18,_quantize(l,amount)) sf(e,z+19,_quantize(r,amount))
   } else { sf(e,z+17,phase) }
   sf(e,z+8,gf(e,z+18)) sf(e,z+9,gf(e,z+19))
}

fn run(ptr e,int z,int kind,f64 l,f64 r,f64 amount,f64 rate,f64 hz) {
   "One-based rack kinds 27–30. Wet stereo output is stored at z+8 and z+9."
   if kind==27 { _vintage(e,z,l,r,amount,rate,hz) }
   elif kind==28 { _lift(e,z,l,r,amount,rate,hz) }
   elif kind==29 { _reverb(e,z,l,r,amount,rate,hz) }
   elif kind==30 { _degrade(e,z,l,r,amount,rate,hz) }
}
