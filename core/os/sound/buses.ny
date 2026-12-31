;; Four interleaved S32 buses. The score and submerged sources bypass
;; surface transmission. Only foreground effects drive music ducking.
module core.os.sound.buses(EFFECTS,MUSIC,WORLD,DIVE,reset,level,water,normalize,status,process,trim,pending,fader)
use core
use core.math (exp,sqrt,abs,min,max)

def int EFFECTS=0
def int MUSIC=1
def int WORLD=2
def int DIVE=3
mut list _levels=[1.0,1.0,1.0,1.0]
mut list _sends=[0.0,0.0,0.0,0.0]
mut f64 _target=0.0
mut f64 _wet=0.0
mut f64 _lp_l=0.0
mut f64 _lp_r=0.0
mut f64 _duck=0.0
mut f64 _key=0.0
mut f64 _goal=0.0
mut f64 _trim=1.0
mut ?ptr _history=0
mut int _head=0
mut int _tail=0

fn reset(f64 duck=0.0) {
   "Between sessions only, after stopping the device."
   _levels=[1.0,1.0,1.0,1.0] _sends=[0.0,0.0,0.0,0.0]
   _target=0.0 _wet=0.0 _lp_l=0.0 _lp_r=0.0
   _duck=min(1.0,max(0.0,duck)) _key=0.0 _goal=0.0 _trim=1.0
   if _history { free(_history) _history=0 }
   _head=0 _tail=0
}

fn level(int bus,f64 gain,f64 send=0.0) bool {
   "Set linear gain and post-fader reflection send before starting playback."
   if bus<0 || bus>3 || !(gain>=0.0 && gain<=4.0 && send>=0.0 && send<=1.0) { return false }
   if send>0.0 && !_history {
      _history=zalloc(32768*8)
      if !_history { return false }
   }
   _levels[bus]=gain _sends[bus]=send
   true
}

fn fader(int bus) f64 { float(_levels[bus]) }

fn pending() bool {
   "Continue rendering sparse reflections after the last one-shot leaves the queue."
   _tail>0 || _key>0.000001 || (_wet>0.0 && (abs(_lp_l)>1.0 || abs(_lp_r)>1.0))
}

fn water(f64 amount) { _target=max(0.0,min(1.0,amount)) }

fn normalize(f64 rms) { _goal=max(0.0,min(0.5,rms)) }

fn trim(f64 mean,f64 seconds) f64 {
   ;; Previous 300 ms stereo power. Gate silence, allow up to 6 dB
   ;; makeup, reduce hot signals faster than we raise quiet ones.
   if _goal<=0.0 { _trim=1.0 }
   elif mean>0.000001 {
      def f64 to=min(2.0,max(0.125,_goal/sqrt(mean)))
      _trim+=(to-_trim)*(1.0-exp(-seconds*(to<_trim ? 5.0 : 0.6)))
   }
   _trim
}

fn status() dict {
   {"levels":slice(_levels,0,4),"sends":slice(_sends,0,4),"duck":_duck*_key,"wet":_wet,
      "cutoff":440.0+3200.0*(1.0-_wet),"target_rms":_goal,"trim":_trim}
}

fn _read(ptr p,int off) f64 {
   def int n=load32(p,off)&0xffffffff
   float(n>=2147483648 ? n-4294967296 : n)
}

fn process(ptr acc,int frames,f64 rate,bool routed) {
   if !routed && _target==0.0 && _wet==0.0 && !_history && float(_levels[0])==1.0 && _key==0.0 { return }
   def int size=frames*8
   def ptr music=acc+size,world=acc+size*2,dive=acc+size*3
   def f64 fx=float(_levels[0]),song=float(_levels[1]),air=float(_levels[2]),sea=float(_levels[3])
   def f64 a=float(_sends[0]),b=float(_sends[1]),c=float(_sends[2]),d=float(_sends[3])
   def f64 attack=1.0/(0.005*rate),release=1.0/(0.25*rate),glide=1.0/(0.012*rate)
   def f64 target=_target
   ;; Sparse stereo FIR measured in seconds. Crossed signs decorrelate
   ;; the two returns. Retain the ring across arbitrary device periods.
   def int t1=int(rate*0.0113),t2=int(rate*0.0187),t3=int(rate*0.0311)
   def int t4=int(rate*0.0437),t5=int(rate*0.0613),t6=int(rate*0.0799)
   mut f64 alpha=0.0
   mut int off=0
   while off<size {
      def f64 l=fx*_read(acc,off),r=fx*_read(acc,off+4)
      def f64 key=min(1.0,max(0.0,(max(abs(l),abs(r))-2048.0)/30720.0))
      _key+=(key-_key)*(key>_key ? attack : release)
      def f64 gain=song*(1.0-_duck*_key)
      def f64 ml=gain*_read(music,off),mr=gain*_read(music,off+4)
      def f64 wl=air*_read(world,off),wr=air*_read(world,off+4)
      def f64 dl=sea*_read(dive,off),dr=sea*_read(dive,off+4)
      mut f64 left=l+wl,right=r+wr
      _wet+=(target-_wet)*glide
      ;; Approximate 1-exp(-w) without a boxed math call on the audio thread.
      if off%128==0 {
         def f64 w=6.2831853*(440.0+3200.0*(1.0-_wet))/rate
         alpha=1.0-1.0/(1.0+w*(1.0+w*(0.5+w/6.0)))
      }
      _lp_l+=alpha*(left-_lp_l) _lp_r+=alpha*(right-_lp_r)
      left+=_wet*(0.62*_lp_l-left)
      right+=_wet*(0.62*_lp_r-right)
      if _history {
         def f64 input=0.5*((a*(l+r)+c*(wl+wr))*(1.0-0.9*_wet)+b*(ml+mr)+d*(dl+dr))
         store64_f64(_history,input,_head*8)
         if input!=0.0 { _tail=t6+1 }
         if _tail>0 {
            left+=0.36*load64_f64(_history,((_head-t1)&32767)*8)-0.25*load64_f64(_history,((_head-t3)&32767)*8)+0.13*load64_f64(_history,((_head-t5)&32767)*8)
            right+=0.34*load64_f64(_history,((_head-t2)&32767)*8)+0.22*load64_f64(_history,((_head-t4)&32767)*8)-0.12*load64_f64(_history,((_head-t6)&32767)*8)
            _tail-=1
         }
         _head=(_head+1)&32767
      }
      store32(acc,int(left+ml+dl),off)
      store32(acc,int(right+mr+dr),off+4)
      off+=8
   }
   if target==0.0 && _wet<0.000001 { _wet=0.0 }
   if _key<0.000001 { _key=0.0 }
}
