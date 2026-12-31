;; Four routable inserts per strip. The six instruments feed two groups,
;; a shared delay return and the master. All delay storage is preallocated.
module core.os.sound.daw.rack(kinds,labels,routes,base,limit,slots,channels,sends,voices,valid,compile,run,first,stride,keys,key_words,shaped,voice_strip,voice_index,voice_base,voice_words,legacy_voices,poly_voices,legacy_channels,legacy_voice_end,time_kind,time_resource,has_time,release_time,adopt,reset_time,history_frames,reset_strip_time)
use core
use core.os.sound.daw.equalizer as eq
use core.os.sound.daw.monitor as monitor
use core.os.sound.daw.dynamics as dynamics
use core.os.sound.daw.fx as processors
use core.os.sound.daw.creative as creative
use core.os.sound.daw.sculpt as sculpt
use core.tbuf (i64buf_load as gi,i64buf_store as si,f64buf_load as gf,f64buf_store as sf)

def list kinds=["Gain","Stereo width","DC block","Saturate","Bitcrusher","Tremolo","Ring mod","Low pass","Ladder","Comb","Chorus","Flanger","Phaser","Gate","Compressor","Pan","Formant","FDN reverb","Transient shaper","Multiband compressor","True peak limiter","Frequency shifter","Eight-band EQ","Dynamic EQ","Half-time","Beat repeat","Vintage color","Multiband lift","Diffuse reverb","Digital degrade","Rhythmic gate","High pass","Band pass","Notch","Wavefolder","Auto wah","Rotary","Octave up","Tilt EQ","Ping pong","Reverse echo","Beat pump","Step filter","Glass octave","Sub octave","Vibrato","Ensemble","Chord resonator","Exciter","Diode fuzz","Slow attack","Haas delay","Auto pan","Shaper","Spectral duck","Pitch shift","Retro sampler","Clipper"]
def list labels=["Track","Group A","Group B","Delay return","Master","Per voice","Delay send"]
def list routes=["Serial","Parallel","Mid","Side","Low band","Middle band","High band","Feedback"]
def int slots=4

;; Strip IDs 0–5 tracks, 6–9 buses, 10–15 sends, 16–39 legacy voices.
;; Additional sequencer voices follow those fixed IDs.
;; Each voice has its own delay history and modulation phase.
def int sends=10
def int voices=16
def int legacy_voices=4
def int poly_voices=32
def int legacy_channels=voices+6*legacy_voices
def int channels=legacy_channels+6*poly_voices
def int base=1888
def int filters=base+channels*24

;; Append a pointer per mixer slot, not per voice. Legacy strip/filter
;; offsets and the four-slot stride remain identical.
def int time_base=filters+channels*slots*16
def int time_flag=time_base+voices*slots
def int limit=time_flag+1
def int voice_base=128

;; Reserve the tail beyond the plucked-string delay for the expanded
;; modulation followers and per-channel filter resonance state.
;; Temporary patch signals are reused across unison voices.
def int voice_words=2120
def int legacy_voice_end=voice_base+6*legacy_voices*voice_words
def int first=legacy_voice_end+6*poly_voices*voice_words

;; Use a private, rack-specific constant in module initializers. The merged
;; core build has collided with the generic exported name `stride` here.
def int stride=8352

;; Mono key signals after the rack state: six for this frame, six for the
;; previous one. Spectral ducking reads the complete previous frame.
def int keys=first+stride*slots*channels
def int key_words=12
def f64 tau=6.283185307179586

@inline
fn voice_index(int lane,int slot) int {
   slot<legacy_voices ? lane*legacy_voices+slot : 6*legacy_voices+lane*poly_voices+slot-legacy_voices
}

@inline
fn voice_strip(int lane,int slot) int { voices+voice_index(lane,slot) }

fn time_kind(int kind) bool { processors.timed(kind) }

;; Shaper and spectral duck carry an option word in their plan code.
@inline
fn shaped(int kind) bool { kind==53 || kind==54 }

fn _steps(any steps) bool {
   if !is_list(steps) || steps.len!=16 { return false }
   for v in steps {
      if !(is_float(v) || is_int(v)) || !(v>=0.0 && v<=1.0) { return false }
   }
   true
}

fn valid(any chain,bool per_voice=false) bool {
   if !is_list(chain) || chain.len>slots { return false }
   for fx in chain {
      if !is_dict(fx) || !is_bool(fx.get("bypass")) || !is_int(fx.get("kind")) || fx["kind"]<0 || fx["kind"]>=kinds.len { return false }
      if fx.contains("bands") && !eq.valid(fx["bands"]) { return false }
      if fx.contains("steps") && !_steps(fx["steps"]) { return false }
      def opts=fx.get("opts",0)
      if !is_int(opts) || opts<0 || opts>2047 { return false }
      def path=fx.get("route",0)
      def key=fx.get("key",0)
      if !is_int(path) || path<0 || path>=routes.len || (fx["kind"]==20 && path!=0) { return false }
      if processors.timed(int(fx["kind"])) && (per_voice || path!=0) { return false }
      if !is_int(key) || key<0 || key>6 { return false }
      for field in ["amount","rate","mix"] {
         def x=fx.get(field)
         if !(is_float(x) || is_int(x)) || !(x>=0.0 && x<=1.0) { return false }
      }
   }
   true
}

fn time_resource(ptr p,int strip,int slot) ptr {
   p && strip>=0 && strip<voices && slot>=0 && slot<slots ?
   load64(p,8*(time_base+strip*slots+slot)) : 0
}

fn history_frames(ptr e,int strip,int slot) int {
   if !e || strip<0 || strip>=voices || slot<0 || slot>=slots { return 0 }
   def int z=first+(strip*slots+slot)*stride
   (gi(e,z)&255)==25 ? gi(e,z+17) : 0
}

fn has_time(ptr p) bool { p && gi(p,time_flag)>0 }

fn release_time(ptr p) {
   if !p { return }
   mut int i=0
   while i<voices*slots {
      processors.release(load64(p,8*(time_base+i)))
      store64(p,0,8*(time_base+i))
      i+=1
   }
   si(p,time_flag,0)
}

fn compile(ptr p,int strip,list chain,ptr previous=0,bool preserve=true) bool {
   if !p || strip<0 || strip>=channels || !valid(chain,strip>=voices) { return false }
   def start=base+24*strip
   si(p,start,chain.len)
   mut a=start+1
   for fx in chain {
      def int kind=int(fx["kind"])
      def int slot=(a-start-1)>>2
      def code=kind+1+int(fx.get("route",0))*256+int(fx.get("key",0))*4096+(shaped(kind) ? int(fx.get("opts",0))*32768 : 0)
      if kind==53 {
         ;; Drawn shape steps share the slot's otherwise unused filter words.
         def list steps=fx.get("steps",[])
         def int at=filters+16*(strip*slots+slot)
         for j in range(16) { sf(p,at+j,steps.len==16 ? float(steps[j]) : (j%2==0 ? 1.0 : 0.0)) }
      }
      if kind==22 || kind==23 {
         def int hz=gi(p,3)
         eq.compile(p,filters+16*(strip*slots+slot),fx,hz>0 ? hz : 48000)
      }
      if processors.timed(kind) {
         si(p,time_flag,1)
         if processors.buffered(kind) {
            mut ptr h=0
            if preserve && previous && gi(previous,3)==gi(p,3) && gi(previous,start)>slot && gi(previous,a)==code {
               h=processors.retain(time_resource(previous,strip,slot))
            }
            if !h { h=processors.create(kind,gi(p,3)) }
            if !h { return false }
            store64(p,h,8*(time_base+strip*slots+slot))
         }
      }
      si(p,a,code)
      sf(p,a+1,float(fx["amount"]))
      sf(p,a+2,float(fx["rate"]))
      sf(p,a+3,fx["bypass"] ? 0.0 : float(fx["mix"]))
      a+=4
   }
   true
}

fn adopt(ptr e,ptr p) {
   ;; A removed slot may no longer be called by the mixer. Mark its old
   ;; state invalid now, so removing/re-adding a processor never revives
   ;; its former delay history. No old plan pointer is needed here.
   mut int strip=0
   while strip<voices {
      def int start=base+strip*24
      def int count=gi(p,start)
      mut int i=0
      while i<slots {
         def int z=first+(strip*slots+i)*stride
         if i>=count { si(e,z,0) }
         i+=1
      }
      strip+=1
   }
}

fn reset_strip_time(ptr e,ptr p,int strip) {
   if strip<0 || strip>=voices { return }
   def int start=base+strip*24
   mut int i=0
   while i<gi(p,start) {
      if processors.timed((gi(p,start+1+i*4)&255)-1) {
         def int z=first+(strip*slots+i)*stride
         si(e,z+16,0) si(e,z+17,0) si(e,z+18,0) si(e,z+19,0)
         si(e,z+21,0) si(e,z+22,0) si(e,z+23,0)
      }
      i+=1
   }
}

fn reset_time(ptr e,ptr p) {
   ;; Seeking invalidates capture history, not the large sample ring.
   mut int strip=0
   while strip<voices {
      reset_strip_time(e,p,strip)
      strip+=1
   }
}

fn _sat(f64 x) f64 { x/(1.0+(x<0.0 ? -x : x)) }

fn _pole(ptr e,int off,f64 x,f64 c) f64 {
   def z=gf(e,off)
   def next=z+c*(x-z)
   sf(e,off,next)
   next
}

fn _formant(ptr e,int off,f64 x,f64 hz,f64 rate) f64 {
   ;; Stable two-pole resonator. The radius controls the vowel bandwidth.
   def r=1.0-330.0/rate
   def y=(1.0-r)*x+2.0*r*__flt_sin(tau*(0.25+hz/rate))*gf(e,off)-r*r*gf(e,off+1)
   sf(e,off+1,gf(e,off)) sf(e,off,y)
   y
}

fn _process(ptr e,int z,int kind,f64 x,f64 a,f64 b,f64 lfo,f64 hz) f64 {
   if kind==3 { return x-_pole(e,z,x,120.0/hz) }
   if kind==4 { return _sat(x*(1.0+a*24.0)) }
   if kind==5 {
      def levels=float(1<<int(15.0-13.0*a))
      return float(int(x*levels))/levels
   }
   if kind==6 { return x*(1.0-a*0.5*(1.0+lfo)) }
   if kind==7 { return x*lfo*a }
   if kind==35 {
      ;; Symmetric sine folds. A low pass after folding tames the top end.
      return _pole(e,z,__flt_sin(x*(1.0+18.0*a)),0.035+0.93*b*b)
   }
   if kind==38 {
      ;; Full-wave rectification doubles a sinusoid. Remove the DC term.
      def f64 rectified=x<0.0 ? -x : x
      def f64 up=rectified-_pole(e,z,rectified,65.0/hz)
      return _pole(e,z+1,up*(1.0+2.0*a),0.025+0.95*b)
   }
   if kind==39 {
      def f64 low=_pole(e,z,x,0.004+0.5*b*b)
      return low*(1.5-a)+(x-low)*(0.5+a)
   }
   if kind==8 || (kind>=32 && kind<=34) || kind==36 {
      ;; TPT state-variable outputs share the same two integrators.
      mut f64 cut=a
      if kind==36 {
         def f64 peak=x<0.0 ? -x : x
         def f64 env=_pole(e,z+2,peak,peak>gf(e,z+2) ? 320.0/hz : 9.0/hz)
         cut=0.07+0.8*a*env/(0.08+env)
      }
      def angle=0.001+1.25*cut*cut
      def g=__flt_sin(angle)/__flt_sin(1.57079632679+angle)
      def d=2.0-1.9*b
      def v1=(gf(e,z)+g*(x-gf(e,z+1)))/(1.0+g*(g+d))
      def v2=gf(e,z+1)+g*v1
      sf(e,z,2.0*v1-gf(e,z)) sf(e,z+1,2.0*v2-gf(e,z+1))
      if kind==32 { return x-d*v1-v2 }
      if kind==33 || kind==36 { return v1*(0.5+0.5*d) }
      if kind==34 { return x-d*v1 }
      return v2
   }
   if kind==9 {
      mut v=_sat(x-3.4*b*gf(e,z+3))
      mut i=0
      while i<4 { v=_pole(e,z+i,v,0.005+0.58*a*a) i+=1 }
      return v
   }
   if kind>=10 && kind<=12 {
      def cursor=gi(e,z)
      def seconds=kind==10 ? 0.0006+0.032*b : (kind==11 ? 0.018+0.006*lfo : 0.0025+0.002*lfo)
      def distance=seconds*hz
      def at=(cursor-int(distance))&4095
      def lo=gf(e,z+16+at)
      def tap=lo+(distance-float(int(distance)))*(gf(e,z+16+((at+4095)&4095))-lo)
      sf(e,z+16+cursor,x+tap*(kind==11 ? 0.0 : a*0.88))
      si(e,z,(cursor+1)&4095)
      return (x+tap*a)*0.7
   }
   if kind==13 {
      mut v=x
      mut i=0
      def c=0.47+lfo*0.46
      while i<4 {
         def next=gf(e,z+i)-c*v
         sf(e,z+i,v+c*next)
         v=next i+=1
      }
      return (x+v*a)*0.7
   }
   if kind==17 {
      def low=_formant(e,z,x,280.0+560.0*a,hz)
      def hi=_formant(e,z+2,x,900.0+1500.0*b,hz)
      return low+hi
   }
   x
}

;; Four decorrelated delay lines. The normalized Hadamard matrix is
;; orthogonal and the feedback gain stays below one even at full decay.
fn _room(ptr e,int z,f64 l,f64 r,f64 decay,f64 damping,f64 hz) {
   def cursor=gi(e,z+2)
   def a=z+32
   def b=a+2048
   def c=b+2048
   def d=c+2048
   def k=1.0-0.965*damping
   def u=_pole(e,z+4,gf(e,a+((cursor-(int(hz*0.0113)|1))&2047)),k)
   def v=_pole(e,z+5,gf(e,b+((cursor-(int(hz*0.0137)|1))&2047)),k)
   def w=_pole(e,z+6,gf(e,c+((cursor-(int(hz*0.0179)|1))&2047)),k)
   def h=_pole(e,z+7,gf(e,d+((cursor-(int(hz*0.0211)|1))&2047)),k)
   def f=0.1+0.388*decay
   sf(e,a+cursor,l*0.5+f*(u+v+w+h))
   sf(e,b+cursor,r*0.5+f*(u-v+w-h))
   sf(e,c+cursor,-r*0.5+f*(u+v-w-h))
   sf(e,d+cursor,l*0.5+f*(u-v-w+h))
   si(e,z+2,(cursor+1)&2047)
   sf(e,z+8,(u+w)*0.5)
   sf(e,z+9,(v-h)*0.5)
}

fn run(ptr e,ptr p,int strip,f64 left,f64 right,f64 hz,int beat_frames=0,f64 beat=0.0) {
   "Place the processed stereo pair in scratch lanes 96–97."
   mut l=left
   mut r=right
   def start=base+24*strip
   def n=gi(p,start)
   mut i=0
   while i<n {
      def a=start+1+4*i
      def z=first+(strip*slots+i)*stride
      def code=gi(p,a)
      def kind=code&255
      def path=(code>>8)&15
      def key=(code>>12)&7
      def extra=z+8288
      def amount=gf(p,a+1)
      def rate=gf(p,a+2)
      def ptr history=processors.buffered(kind-1) ? time_resource(p,strip,i) : 0
      if gi(e,z)!=code || (history && load64(e,8*(z+24))!=history) {
         ;; Reset only this slot. A replaced comb never leaks old taps.
         memset(ptr_add(e,z*8),0,stride*8)
         si(e,z,code)
         if kind==21 { sf(e,z+1,gf(p,a+3)) }
         if history { store64(e,history,8*(z+24)) }
      }
      def mix=_pole(e,z+1,gf(p,a+3),0.018)
      def dry_l=l
      def dry_r=r
      mut keep_l,keep_r=0.0,0.0
      if path==1 {
         ;; Parallel inserts tap the unprocessed input of this strip.
         l=left r=right
      } elif path==2 || path==3 {
         def mid=0.5*(l+r)
         def side=0.5*(l-r)
         l=path==2 ? mid : side
         r=l
         keep_l=path==2 ? side : mid
      } elif path>=4 && path<=6 {
         def lo=565.4866776461628/hz
         def hi=8796.45943005142/hz
         def low=__flt_sin(lo)/__flt_sin(1.5707963267949+lo)
         def high=__flt_sin(hi)/__flt_sin(1.5707963267949+hi)
         dynamics.split(e,extra,l,low,high)
         dynamics.split(e,extra+24,r,low,high)
         l=gf(e,extra+14+path)
         r=gf(e,extra+38+path)
         keep_l=gf(e,extra+18)+gf(e,extra+19)+gf(e,extra+20)-l
         keep_r=gf(e,extra+42)+gf(e,extra+43)+gf(e,extra+44)-r
      } elif path==7 {
         l+=gf(e,extra)*0.45
         r+=gf(e,extra+1)*0.45
      }
      mut x,y=l,r
      if kind==1 { x=l*amount*2.0 y=r*amount*2.0 }
      elif kind==2 {
         def mid=(l+r)*0.5
         def side=(l-r)*amount
         x=mid+side y=mid-side
      } elif kind==16 {
         x=l*(amount<0.5 ? 1.0 : 2.0-2.0*amount)
         y=r*(amount>0.5 ? 1.0 : 2.0*amount)
      } elif kind==37 {
         ;; Rotate in the stereo plane without changing total energy.
         def f64 phase=gf(e,z+3)
         def f64 angle=amount*1.57079632679*__flt_sin(tau*phase)
         def f64 c=__flt_sin(angle+1.57079632679),sn=__flt_sin(angle)
         x=c*l-sn*r y=sn*l+c*r
         def f64 next=phase+(0.1+9.9*rate*rate)/hz
         sf(e,z+3,next>=1.0 ? next-1.0 : next)
      } elif kind==18 {
         _room(e,z,l,r,amount,rate,hz)
         x=gf(e,z+8) y=gf(e,z+9)
      } elif kind==23 || kind==24 {
         eq.run(e,p,z,filters+16*(strip*slots+i),l,r,kind==24,amount,rate,hz)
         x=gf(e,z+8) y=gf(e,z+9)
      } elif kind==54 {
         sculpt.shaper(e,z,history,code>>15,key,p,filters+16*(strip*slots+i),l,r,amount,rate,hz,beat_frames,beat)
         x=gf(e,z+8) y=gf(e,z+9)
      } elif kind>=55 {
         if kind==55 { sculpt.duck(e,z,code>>15,key,keys,l,r,amount,rate,hz) }
         elif kind==56 { sculpt.pitch(e,z,l,r,amount,rate,hz) }
         elif kind==57 { sculpt.retro(e,z,l,r,amount,rate,hz) }
         else { sculpt.clip(e,z,l,r,amount,rate) }
         x=gf(e,z+8) y=gf(e,z+9)
      } elif processors.timed(kind-1) {
         processors.run_timed(e,z,kind-1,history,l,r,amount,rate,hz,beat_frames,beat)
         x=gf(e,z+8) y=gf(e,z+9)
      } elif kind>=44 {
         creative.run(e,z,kind-1,l,r,amount,rate,hz)
         x=gf(e,z+8) y=gf(e,z+9)
      } elif kind>=27 && kind<=30 {
         processors.run(e,z,kind,l,r,amount,rate,hz)
         x=gf(e,z+8) y=gf(e,z+9)
      } elif kind==22 {
         def phase=gf(e,z+3)
         def sine=__flt_sin(tau*phase)
         def cosine=__flt_sin(tau*(phase+0.25))
         def next=phase+(amount-0.5)*2000.0/hz
         sf(e,z+3,next>=1.0 ? next-1.0 : (next<0.0 ? next+1.0 : next))
         x=monitor.shift(e,z+16,l,sine,cosine)
         y=monitor.shift(e,z+48,r,sine,cosine)
      } elif kind==20 {
         dynamics.compress(e,z,l,r,amount,rate,hz)
         x=gf(e,z+8) y=gf(e,z+9)
      } elif kind==21 {
         dynamics.limit(e,z,l,r,0.1+0.9*amount,rate,hz)
         x=gf(e,z+8) y=gf(e,z+9)
         ;; Keep the dry branch aligned while limiting.
         if gf(p,a+3)>0.0 { l=gf(e,z+2) r=gf(e,z+3) }
         sf(e,z+2,gf(e,z+10)) sf(e,z+3,gf(e,z+11))
      } elif kind==19 {
         ;; Linked envelopes preserve the stereo image on transients.
         def peak=(l<0.0 ? -l : l)+(r<0.0 ? -r : r)
         def fast=_pole(e,z+4,peak,1000.0/hz)
         def slow=_pole(e,z+5,peak,(12.0+80.0*rate)/hz)
         def gain=1.0+(amount*2.0-1.0)*(fast>slow ? (fast-slow)/(fast+0.0001) : 0.0)
         x=l*gain y=r*gain
      } elif kind==14 || kind==15 {
         def al=l<0.0 ? -l : l
         def ar=r<0.0 ? -r : r
         ;; Read a complete previous frame so keying has no lane-order bias.
         def peak=key==0 ? (al>ar ? al : ar) : gf(e,117+key)
         def env=_pole(e,z+4,peak,peak>gf(e,z+4) ? 0.05 : 0.0003+0.006*rate)
         def threshold=0.001+amount*amount
         def gain=kind==14 ? (env<threshold ? 0.0 : 1.0) : (env>threshold ? 0.25+0.75*threshold/env : 1.0)
         def g=_pole(e,z+5,gain,0.015)
         x=l*g y=r*g
      } else {
         mut lfo=0.0
         if kind==6 || kind==7 || (kind>=11 && kind<=13) {
            def phase=gf(e,z+3)
            lfo=__flt_sin(tau*phase)
            def next=phase+(0.05+rate*rate*(kind==7 ? 2000.0 : 12.0))/hz
            sf(e,z+3,next>=1.0 ? next-1.0 : next)
         }
         x=_process(e,z+16,kind,l,amount,rate,lfo,hz)
         y=_process(e,z+4144,kind,r,amount,rate,-lfo,hz)
      }
      if path==1 || path==7 {
         if path==7 { sf(e,extra,_sat(x)) sf(e,extra+1,_sat(y)) }
         l=dry_l+(x-dry_l)*mix r=dry_r+(y-dry_r)*mix
      } elif path==2 || path==3 {
         def processed=l+((x+y)*0.5-l)*mix
         l=keep_l+processed
         r=path==2 ? processed-keep_l : keep_l-processed
      } elif path>=4 && path<=6 && gf(p,a+3)==0.0 {
         l=dry_l r=dry_r
      } else {
         l+=keep_l+(x-l)*mix r+=keep_r+(y-r)*mix
      }
      i+=1
   }
   sf(e,96,l) sf(e,97,r)
}
