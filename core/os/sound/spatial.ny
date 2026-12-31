;; Spatial voices and the environment reverb, after Steam Audio's direct and
;; parametric paths (github.com/ValveSoftware/steam-audio, core/src/core),
;; ported as ideas, not as a library:
;; - three bands split at 800 Hz and 8 kHz (Steam Audio's kLow/kHigh); the
;;   game sets one gain per band (air absorption times transmission);
;; - constant-power panning, q=(p+1)pi/4 (panning_effect.cpp), narrowed so
;;   it leaves room for two binaural cues Steam Audio gets from its HRTF:
;;   an interaural delay up to 0.66 ms and a head shadow (low pass) on the
;;   far ear, plus a darker sound from behind;
;; - a feedback delay network for the room (reverb_effect.cpp uses 16
;;   lines, a Hadamard matrix and per-band line absorption
;;   g=exp(-6.91*delay/(T*rate))); here 8 lines with the same absorption
;;   rule per band and two diffusing allpasses per side.
;;
;; A spatial voice carries a slab (new()) as its eighth entry. The game
;; thread writes the target parameters; the mixer thread glides to them
;; over a few milliseconds so moving sources never click.
module core.os.sound.spatial(new,set,mix,reverb_set,reverb_process,reverb_clear)
use core
use core.math (sqrt,cos,sin,exp,abs,min,max,floor)

;; Slab layout (f64 slots).
;; 0 gain, 1 low, 2 mid, 3 high, 4 side (-1 left .. 1 right), 5 front, 6 send
;; 10..16 the glided copies; 20..25 filter states; 30 ring head; 32.. ring
def int RING=64
def int SLOTS=32+RING

fn new() ptr {
   "A spatial parameter slab for one voice (free it after the voice ends)."
   def ptr s=zalloc(SLOTS*8)
   if s { store64_f64(s,0.0,(0)*8) store64_f64(s,1.0,(1)*8) store64_f64(s,1.0,(2)*8) store64_f64(s,1.0,(3)*8) store64_f64(s,1.0,(5)*8) store64_f64(s,-1.0,(16)*8) }
   s
}

fn set(ptr s,f64 gain,f64 low,f64 mid,f64 high,f64 side,f64 front,f64 send) {
   "Set a voice's targets: overall gain, three band gains, direction (side, front) and reverb send."
   if !s { return }
   store64_f64(s,gain,(0)*8) store64_f64(s,low,(1)*8) store64_f64(s,mid,(2)*8) store64_f64(s,high,(3)*8)
   store64_f64(s,max(-1.0,min(1.0,side)),(4)*8) store64_f64(s,max(-1.0,min(1.0,front)),(5)*8) store64_f64(s,send,(6)*8)
}

;; Reverb send of the current period (mono, f64), filled by mix().
mut ?ptr _send=0
mut int _send_frames=0

fn _send_buffer(int frames) ptr {
   if !_send || _send_frames<frames {
      if _send { free(_send) }
      _send=zalloc(frames*8)
      _send_frames=frames
   }
   _send
}

fn _s16(ptr p,int off) f64 {
   def int v=load16(p,off)&0xffff
   float(v>=32768 ? v-65536 : v)
}

fn _acc(ptr acc,int i,f64 v) {
   def int old=load32(acc,i*4)
   def int o=old>=2147483648 ? old-4294967296 : old
   store32(acc,o+int(v),i*4)
}

fn mix(ptr acc,ptr src,int channels,int total,f64 cursor,int period,bool looping,f64 step,ptr s,f64 vol,int rate,f64 send_gain=1.0) f64 {
   "Mix one spatial voice (s16 source, mono or stereo) into the s32 stereo accumulator. Returns the new cursor."
   if !s || !src || total<=0 { return float(total) }
   def ptr send=_send_buffer(period)
   def f64 fr=float(rate)
   ;; One-pole coefficients: a pair in series gives 12 dB/oct at each edge.
   def f64 kl=1.0-exp(-6.2831853*800.0/fr)
   def f64 kh=1.0-exp(-6.2831853*8000.0/fr)
   ;; Glide 5 ms toward the targets.
   def f64 glide=1.0-exp(-1.0/(0.005*fr))
   mut f64 g=load64_f64(s,(10)*8),gl=load64_f64(s,(11)*8),gm=load64_f64(s,(12)*8),gh=load64_f64(s,(13)*8),side=load64_f64(s,(14)*8),sn=load64_f64(s,(15)*8)
   if load64_f64(s,(16)*8)<0.0 {
      ;; First period: start at the targets.
      g=load64_f64(s,(0)*8)*vol gl=load64_f64(s,(1)*8) gm=load64_f64(s,(2)*8) gh=load64_f64(s,(3)*8) side=load64_f64(s,(4)*8) sn=load64_f64(s,(6)*8)
      store64_f64(s,1.0,(16)*8)
   }
   def f64 tg=load64_f64(s,(0)*8)*vol,tl=load64_f64(s,(1)*8),tm=load64_f64(s,(2)*8),th=load64_f64(s,(3)*8),ts=load64_f64(s,(4)*8),tn=load64_f64(s,(6)*8)
   def f64 front=load64_f64(s,(5)*8)
   ;; Behind the head the pinnae shade the top band.
   def f64 rear=1.0-0.35*max(0.0,-front)
   mut f64 a1=load64_f64(s,(20)*8),a2=load64_f64(s,(21)*8),b1=load64_f64(s,(22)*8),b2=load64_f64(s,(23)*8),fl=load64_f64(s,(24)*8),frr=load64_f64(s,(25)*8)
   mut int head=int(load64_f64(s,(30)*8))
   def f64 ks=1.0-exp(-6.2831853*1800.0/fr)
   mut f64 c=cursor
   mut int i=0
   while i<period {
      if c>=float(total) {
         if !looping { break }
         c-=float(total)*floor(c/float(total))
      }
      def int f=int(c)
      def f64 t=c-float(f)
      def int f2=f+1<total ? f+1 : (looping ? 0 : f)
      mut f64 x=0.0
      if channels>=2 {
         x=0.5*((1.0-t)*(_s16(src,f*4)+_s16(src,f*4+2))+t*(_s16(src,f2*4)+_s16(src,f2*4+2)))
      } else {
         x=(1.0-t)*_s16(src,f*2)+t*_s16(src,f2*2)
      }
      g+=glide*(tg-g) gl+=glide*(tl-gl) gm+=glide*(tm-gm) gh+=glide*(th-gh) side+=glide*(ts-side) sn+=glide*(tn-sn)
      a1+=kl*(x-a1) a2+=kl*(a1-a2)
      b1+=kh*(x-b1) b2+=kh*(b1-b2)
      def f64 low=a2,high=x-b2,mid=x-a2-(x-b2)
      def f64 y=g*(gl*low+gm*mid+gh*high*rear)
      store64_f64(send,load64_f64(send,(i)*8)+y*sn*send_gain,(i)*8)
      ;; Interaural delay: the far ear hears the ring `lag` samples late.
      head=(head+1)&63
      store64_f64(s,y,(32+head)*8)
      def f64 lag=abs(side)*0.00066*fr
      def int li=int(lag)
      def f64 lt=lag-float(li)
      def f64 late=(1.0-lt)*load64_f64(s,(32+((head-li)&63))*8)+lt*load64_f64(s,(32+((head-li-1)&63))*8)
      ;; Constant power over a narrowed span; the far ear is also shadowed.
      ;; 0.45 keeps the far ear ~6 dB down at full side (broadband level
      ;; differences are a few dB; delay and the high shadow localize). The
      ;; old 0.72 left it 13 dB down and a side source read as one-eared.
      def f64 q=(0.45*side+1.0)*0.78539816
      def f64 shade=0.65*abs(side)
      mut f64 left=0.0,right=0.0
      if side>=0.0 {
         fl+=ks*(late-fl)
         left=cos(q)*(late+shade*(fl-late)) right=sin(q)*y
      } else {
         frr+=ks*(late-frr)
         left=cos(q)*y right=sin(q)*(late+shade*(frr-late))
      }
      _acc(acc,i*2,left)
      _acc(acc,i*2+1,right)
      c+=step
      i+=1
   }
   store64_f64(s,g,(10)*8) store64_f64(s,gl,(11)*8) store64_f64(s,gm,(12)*8) store64_f64(s,gh,(13)*8) store64_f64(s,side,(14)*8) store64_f64(s,sn,(15)*8)
   store64_f64(s,a1,(20)*8) store64_f64(s,a2,(21)*8) store64_f64(s,b1,(22)*8) store64_f64(s,b2,(23)*8) store64_f64(s,fl,(24)*8) store64_f64(s,frr,(25)*8)
   store64_f64(s,float(head),(30)*8)
   i<period && !looping ? float(total) : c
}

;; Environment reverb: 8 delay lines, a fast Hadamard mix, per-band decay.
def int _rv_span=3392
def int _ap_span=640
def int _rv_tail=6724 ;; 2628 FDN words followed by the early reflection ring

;; Line lengths 0..7 (prime-ish, under _rv_span) then the four allpass
;; lengths, as raw ints. The mixer thread must not touch Ny lists: a list
;; literal read there is copied on every access, and the collector does
;; not see that thread's allocations, so each copy would be lost.
mut ?ptr _rv_len=0
mut ?ptr _rv=0
mut f64 _rv_low=0.6
mut f64 _rv_mid=0.5
mut f64 _rv_high=0.3
mut f64 _rv_wet=0.0
mut int _rv_pos=0

fn reverb_set(f64 low,f64 mid,f64 high,f64 wet) {
   "Reverb time per band (seconds, Steam Audio's 0.1..20 clamp) and the wet level."
   _rv_low=max(0.1,min(20.0,low)) _rv_mid=max(0.1,min(20.0,mid)) _rv_high=max(0.1,min(20.0,high))
   _rv_wet=max(0.0,wet)
}

mut bool _room_live=false

fn reverb_clear() {
   if _rv { memset(_rv,0,(8*_rv_span+_rv_tail)*8) }
   _rv_pos=0 _room_live=false
}

fn reverb_process(ptr acc,int period,int rate) {
   "Run the period's send through the room and add it to the accumulator, then clear the send."
   if !_send || _send_frames<period { return }
   if !_rv_len {
      def ptr t=zalloc(12*8)
      if !t { return }
      store64(t,1499,0) store64(t,1777,8) store64(t,2063,16) store64(t,2297,24)
      store64(t,2551,32) store64(t,2851,40) store64(t,3121,48) store64(t,3389,56)
      store64(t,225,64) store64(t,341,72) store64(t,441,80) store64(t,556,88)
      _rv_len=t
   }
   if !_rv { _rv=zalloc((8*_rv_span+_rv_tail)*8) }
   if !_rv { return }
   def ptr lens=_rv_len
   def f64 wet=_rv_wet
   if wet<=0.0001 {
      if _room_live { reverb_clear() }
      memset(_send,0,period*8) return
   }
   _room_live=true
   ;; Sparse stereo FIR before the long diffuse tail. Delays in seconds,
   ;; with a separate first reflection for each ear.
   def ptr early=ptr_add(_rv,(8*_rv_span+2628)*8)
   def int a0=int(min(4095.0,float(rate)*0.0073)),a1=int(min(4095.0,float(rate)*0.0091))
   def int a2=int(min(4095.0,float(rate)*0.0147)),a3=int(min(4095.0,float(rate)*0.0213))
   def f64 fr=float(rate)
   ;; Per line and band: g=exp(-6.91*delay/(T*rate)). The gains and the
   ;; band split only change with the room or the rate, so they are kept
   ;; (slots 2608-2613 after the lines): each exp() result is boxed, and
   ;; on this thread nothing boxed is ever collected.
   def ptr gains=ptr_add(_rv,(8*_rv_span)*8)
   def ptr memo=ptr_add(_rv,(8*_rv_span+40+4*_ap_span+8)*8)
   mut int k=0
   if load64_f64(memo,0)!=fr || load64_f64(memo,8)!=_rv_low || load64_f64(memo,16)!=_rv_mid || load64_f64(memo,24)!=_rv_high {
      while k<8 {
         def f64 d=float(load64(lens,k*8))
         store64_f64(gains,exp(-6.91*d/(_rv_low*fr)),(k*3)*8)
         store64_f64(gains,exp(-6.91*d/(_rv_mid*fr)),(k*3+1)*8)
         store64_f64(gains,exp(-6.91*d/(_rv_high*fr)),(k*3+2)*8)
         k+=1
      }
      store64_f64(memo,1.0-exp(-6.2831853*800.0/fr),32)
      store64_f64(memo,1.0-exp(-6.2831853*8000.0/fr),40)
      store64_f64(memo,fr,0) store64_f64(memo,_rv_low,8) store64_f64(memo,_rv_mid,16) store64_f64(memo,_rv_high,24)
   }
   def f64 kl=load64_f64(memo,32)
   def f64 kh=load64_f64(memo,40)
   ;; Layout after the lines: 24 gains, 16 band states, 4 allpass rings
   ;; of _ap_span (640, > max length 556), 8 line values, 6 memo slots,
   ;; 2 pad, 12 wrapping cursors (eliminates 12 hardware idivs per sample).
   def ptr st=ptr_add(_rv,(8*_rv_span+24)*8)
   def ptr ap=ptr_add(_rv,(8*_rv_span+40)*8)
   def ptr v=ptr_add(_rv,(8*_rv_span+40+4*_ap_span)*8) ;; 8 line values
   def ptr cur=ptr_add(_rv,(8*_rv_span+2616)*8)
   def f64 out_gain=wet*0.5
   mut int pos=_rv_pos
   k=0
   while k<12 {
      store64(cur,pos%load64(lens,k*8),k*8)
      k+=1
   }
   mut int i=0
   while i<period {
      def f64 x=load64_f64(_send,(i)*8)
      ;; Read and filter each line's output.
      k=0
      while k<8 {
         def int ci=load64(cur,k*8)
         def f64 y=load64_f64(_rv,(k*_rv_span+ci)*8)
         mut f64 lo=load64_f64(st,(k*2)*8),hl=load64_f64(st,(k*2+1)*8)
         lo+=kl*(y-lo) hl+=kh*(y-hl)
         store64_f64(st,lo,(k*2)*8) store64_f64(st,hl,(k*2+1)*8)
         store64_f64(v,load64_f64(gains,(k*3)*8)*lo+load64_f64(gains,(k*3+1)*8)*(hl-lo)+load64_f64(gains,(k*3+2)*8)*(y-hl),(k)*8)
         k+=1
      }
      def f64 outl=load64_f64(v,(0)*8)-load64_f64(v,(2)*8)+load64_f64(v,(4)*8)-load64_f64(v,(6)*8)
      def f64 outr=load64_f64(v,(1)*8)-load64_f64(v,(3)*8)+load64_f64(v,(5)*8)-load64_f64(v,(7)*8)
      ;; Fast Walsh-Hadamard over the eight, scaled to stay unitary.
      mut int h=1
      while h<8 {
         mut int j=0
         while j<8 {
            mut int m=j
            while m<j+h {
               def f64 p=load64_f64(v,(m)*8),q=load64_f64(v,(m+h)*8)
               store64_f64(v,p+q,(m)*8) store64_f64(v,p-q,(m+h)*8)
               m+=1
            }
            j+=h*2
         }
         h*=2
      }
      k=0
      while k<8 {
         def int n=load64(lens,k*8)
         mut int ci=load64(cur,k*8)
         store64_f64(_rv,load64_f64(v,(k)*8)*0.35355339+(k%2==0 ? x : -x)*0.5,(k*_rv_span+ci)*8)
         ci+=1
         if ci>=n { ci=0 }
         store64(cur,ci,k*8)
         k+=1
      }
      ;; Two allpasses per side diffuse the tail (gain 0.5, as in Steam Audio).
      mut f64 l=outl
      mut f64 r=outr
      mut int a=0
      while a<4 {
         def int n=load64(lens,(8+a)*8)
         mut int ci=load64(cur,(8+a)*8)
         def ptr ring=ptr_add(ap,a*_ap_span*8)
         def f64 d=load64_f64(ring,ci*8)
         def f64 inp=a<2 ? l : r
         def f64 w=inp+0.5*d
         store64_f64(ring,w,ci*8)
         ci+=1
         if ci>=n { ci=0 }
         store64(cur,ci,(8+a)*8)
         def f64 o=d-0.5*w
         if a<2 { l=o } else { r=o }
         a+=1
      }
      store64_f64(early,x,(pos&4095)*8)
      def f64 first=load64_f64(early,((pos-a0)&4095)*8),second=load64_f64(early,((pos-a1)&4095)*8)
      def f64 third=load64_f64(early,((pos-a2)&4095)*8),fourth=load64_f64(early,((pos-a3)&4095)*8)
      _acc(acc,i*2,(l+0.29*first-0.16*third+0.08*fourth)*out_gain)
      _acc(acc,i*2+1,(r+0.27*second+0.11*third-0.10*fourth)*out_gain)
      pos+=1
      i+=1
   }
   _rv_pos=pos
   if _rv_pos>1000000000 { _rv_pos=0 }
   memset(_send,0,period*8)
}
