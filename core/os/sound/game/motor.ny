;; What a car sounds like. The engine is turned live: each cylinder fires at
;; its crank angle into headers and a tail pipe, and that goes through the
;; response of a whole exhaust, just ahead of the playing point. The approach
;; follows Ange Yaghi's engine-sim (MIT); the code and responses are our own. Tyres and wind are loops of noise through resonances. No callback into vehicle state from the
;; mixer thread.
module core.os.sound.game.motor(update,levels,close,RATE,BLOCK,start,run,noise)
use core
use core.common as cmn
use core.math (sin,cos,exp,abs,sqrt)
use core.math.physics.bvh (low,high,read_f,write_f)
use core.os.sound.backend as audio
use core.os.sound.source as source
use core.os.sound.mixer (load16_s)
use core.os.sound.game.synth as synth

def int RATE=48000
def int RING=24064
def int NOISES=9
def int SQUEAL=0
def int GRAVEL=1
def int ROLL=2
def int WIND=3
def int SCRAPE=4
def int CRUNCH=5
def int THUD=6
def int BLOW=7
def int BANG=8
mut any _voice=0
mut any _ring=0
mut ptr _unit=0
mut ptr _pcm=0
mut int _head=0
mut f64 _pace=0.017
mut list _noises=[]
mut list _beds=[]
mut bool _tried=false
mut bool _mute=false
mut int _engine= -1
mut int _seed=1
mut f64 _bump=0.0
mut f64 _hush=0.0
mut f64 _pulse=0.0
mut f64 _last=0.0
mut f64 _loud=1.0
mut f64 _tyres=1.0
mut f64 _wind=1.0
mut bool _shift_pending=false

fn ENGINES() int { 6 }

;; Firing points over two turns, how hard each cylinder is heard, header and
;; tail pipe lengths in milliseconds, pipe opening in Hz shut and flat out,
;; blast roughness, intake resonance in Hz, valve gear, level, then the
;; colour of the exhaust: strongest note in Hz, fall of the top in dB an
;; octave, and how long it rings in seconds.
fn _layout(int kind) list {
   if kind==1 { return [[0.0,0.2,0.4,0.6,0.8],[1.0,0.84,0.95,0.79,0.90],2.6,3.3,8.2,900.0,5200.0,0.50,330.0,0.012,1.0,420.0,5.0,0.034] }
   if kind==2 { return [[0.0,0.25,0.5,0.75],[1.0,0.88,0.95,0.85],3.1,3.7,10.4,700.0,3200.0,0.55,240.0,0.035,1.0,190.0,6.5,0.040] }
   if kind==3 { return [[0.0,0.125,0.25,0.375,0.5,0.625,0.75,0.875],[1.0,0.62,0.92,0.95,0.60,0.98,0.58,0.66],3.6,4.9,9.7,800.0,4300.0,0.42,250.0,0.014,1.0,170.0,5.0,0.046] }
   if kind==4 { return [[0.0,0.25,0.5,0.75],[1.0,0.92,0.98,0.90],1.9,2.2,6.6,1000.0,5600.0,0.55,410.0,0.008,1.0,520.0,4.6,0.028] }
   if kind==5 { return [[0.0,0.25,0.5,0.75],[1.0,0.90,0.97,0.86],2.2,2.6,7.3,1000.0,5400.0,0.44,440.0,0.014,1.0,460.0,5.0,0.028] }
   return [[0.0,0.25,0.5,0.75],[1.0,0.70,0.95,0.74],2.5,4.4,7.9,900.0,5000.0,0.52,310.0,0.014,1.0,330.0,5.0,0.034]
}

fn _roll() f64 {
   _seed=(_seed*1103515245+12345)&0x7fffffff
   float((_seed>>8)&65535)/32767.5-1.0
}

fn _pack(ptr wave,int n,f64 level) list {
   ;; To 16 bits, at an even loudness with rounded peaks.
   mut f64 sum=0.0
   for i in range(n) { def f64 x=read_f(wave,i) sum+=x*x }
   def f64 k=level/high(1e-9,sqrt(sum/float(n)))
   def ptr pcm=malloc(n*4)
   for i in range(n) {
      def f64 x=k*read_f(wave,i),y=x/sqrt(1.0+x*x*0.9)
      def int s=int(low(1.0,high(-1.0,y))*31000.0)
      store16(pcm,s,i*4) store16(pcm,s,i*4+2)
   }
   source.make_memory_source(pcm,n*4,2,RATE,16)
}

def int BLOCK=256
def int PARTS=24

;; One running engine: a block of numbers, its pipes, then the exhaust.
;; Engine state ends with cylinder variation (40..47), order variation
;; (48..55) and the last gains (56..63), followed by three delay lines.
def int STATE=64
def int NEAR=3136
def int DRY=3392
def int WORK=3904
def int TWID=4928
def int PAST=5440
def int TONE=30016
def int ENGINE_SIZE=54592
mut ptr _bitrev=0
mut int _bitrev_n=0

fn _ensure_bitrev() ptr {
   if _bitrev { return _bitrev }
   _bitrev=malloc(512*4)
   if !_bitrev { return 0 }
   mut int n=0
   mut int j=0
   for i in range(1,512) {
      mut int bit=256
      while (j&bit)!=0 { j=j^bit bit=bit>>1 }
      j=j|bit
      if i<j {
         store32(_bitrev,(i<<16)|j,n*4)
         n+=1
      }
   }
   _bitrev_n=n
   _bitrev
}

;; In-place transform of 512 pairs.
fn _turn(ptr a,ptr tw) {
   def ptr br=_ensure_bitrev()
   if br {
      mut int idx=0
      while idx<_bitrev_n {
         def int pair=load32(br,idx*4)
         def int i2=(pair>>16)*2,j2=(pair&65535)*2
         def f64 r=read_f(a,i2),m=read_f(a,i2+1)
         write_f(a,i2,read_f(a,j2)) write_f(a,i2+1,read_f(a,j2+1)) write_f(a,j2,r) write_f(a,j2+1,m)
         idx+=1
      }
   }
   mut int half=1
   while half<512 {
      def int skip=int(256/half)
      def int step2=half*2
      def int step4=half*4
      mut int g=0
      while g<512 {
         def int g2=g*2
         mut int k=0
         mut int tk=0
         while k<half {
            def f64 c=read_f(tw,tk),d=read_f(tw,tk+1)
            def int u=g2+k*2,v=u+step2
            def f64 x=read_f(a,v),y=read_f(a,v+1)
            def f64 r=x*c-y*d,m=x*d+y*c,p=read_f(a,u),q=read_f(a,u+1)
            write_f(a,u,p+r) write_f(a,u+1,q+m) write_f(a,v,p-r) write_f(a,v+1,q-m)
            k+=1
            tk+=skip*2
         }
         g+=step2
      }
      half=step2
      _ = step4
   }
}

fn start(int kind) ptr {
   "An engine of one kind, for run. Free it with free."
   def ptr e=f64buf_new(ENGINE_SIZE)
   for i in range(ENGINE_SIZE) { write_f(e,i,0.0) }
   write_f(e,0,float(kind)) write_f(e,1,900.0) write_f(e,30,900.0) write_f(e,33,1.0) write_f(e,37,1.0)
   def ptr tw=e+8*TWID
   for i in range(256) { write_f(tw,2*i,cos(6.283185307*float(i)/512.0)) write_f(tw,2*i+1,-sin(6.283185307*float(i)/512.0)) }
   ;; What an exhaust does to a click: dense noise dying away, the top first,
   ;; uneven from band to band and a little different in each ear.
   def list set=_layout(kind)
   def f64 note=float(set[11]),fall=float(set[12]),ring=float(set[13])
   def int size=PARTS*BLOCK
   def ptr both=f64buf_new(2*size)
   for i in range(2*size) { write_f(both,i,0.0) }
   _seed=60013+977*kind
   mut f64 hz=62.0
   while hz<13000.0 {
      ;; Loudest at its own note, level around it, falling above 1100 Hz.
      def f64 off=_octaves(hz/note),top=high(0.0,_octaves(hz/1100.0)),deep=high(0.0,_octaves(95.0/hz))
      def f64 db=5.0*exp(-off*off*1.1)-fall*top-1.1*top*top-9.0*deep+1.5*_roll()
      def f64 g=exp(db*0.1151),w=hz*0.24,r=exp(-3.14159*w/48000.0),c=2.0*r*cos(6.2831853*hz/48000.0)
      def f64 die=exp(-1.0/(48000.0*0.68*ring*(hz>700.0 ? exp(0.45*(6.55-_ln(hz))) : 1.0))),unit=g*sqrt(1.0-r*r)*sqrt(w)*0.05
      mut f64 l1=0.0,l2=0.0,r1=0.0,r2=0.0,env=unit
      for i in range(size) {
         def f64 mid=_roll(),side=_roll()
         def f64 l=mid+0.24*side+c*l1-r*r*l2,q=mid-0.24*side+c*r1-r*r*r2
         l2=l1 l1=l r2=r1 r1=q
         write_f(both,2*i,read_f(both,2*i)+env*l) write_f(both,2*i+1,read_f(both,2*i+1)+env*q)
         env*=die
      }
      hz*=1.19
   }
   ;; Same strength for every engine, with an even fade to the end.
   mut f64 sum=0.0
   for i in range(2*size) { def f64 x=read_f(both,i) sum+=x*x }
   def f64 k=1.0/sqrt(sum*0.5+1e-12)
   for p in range(PARTS) {
      def ptr h=e+8*(TONE+1024*p)
      for i in range(BLOCK) {
         def int at=p*BLOCK+i
         def f64 g=k*low(1.0,4.0*(1.0-float(at)/float(size)))/512.0
         write_f(h,2*i,g*read_f(both,2*at)) write_f(h,2*i+1,g*read_f(both,2*at+1))
      }
      _turn(h,tw)
   }
   free(both)
   e
}

fn _ln(f64 x) f64 {
   ;; Natural logarithm by halving; only used while building an engine.
   mut f64 y=x,n=0.0
   while y>1.5 { y*=0.5 n+=0.693147181 }
   while y<0.75 { y*=2.0 n-=0.693147181 }
   def f64 z=(y-1.0)/(y+1.0),q=z*z
   n+2.0*z*(1.0+q*(0.33333333+q*(0.2+q*(0.14285714+q*0.11111111))))
}

fn _octaves(f64 x) f64 { _ln(x)*1.442695 }

fn _order(ptr e,int q,f64 hz,f64 size,f64 full) f64 {
   ;; How strong one order is: thin below 45 Hz, softer above 500.
   def f64 up=hz/45.0,over=hz/620.0
   full*size*(1.0+0.30*read_f(e,48+q))*1.7*up/(1.0+up)/(1.0+over*over)
}

fn _through(ptr e) {
   ;; The last block of dry sound through the exhaust. Left and right come
   ;; out as the two halves of one transform.
   def ptr dry=e+8*DRY,work=e+8*WORK,tw=e+8*TWID,past=e+8*PAST,tone=e+8*TONE
   def int newest=(int(read_f(e,39))+PARTS-1)%PARTS
   write_f(e,39,float(newest))
   def ptr x=past+8192*newest
   mut int i=0
   while i<512 { write_f(x,2*i,read_f(dry,i)) write_f(x,2*i+1,0.0) i+=1 }
   _turn(x,tw)
   ;; Initialize work directly from p=0 (avoids zeroing 8 KB + extra load/add).
   def ptr a0=past+8192*newest,b0=tone
   i=0
   while i<1024 {
      def f64 ar=read_f(a0,i),ai=read_f(a0,i+1),br=read_f(b0,i),bi=read_f(b0,i+1)
      write_f(work,i,ar*br-ai*bi) write_f(work,i+1,-ar*bi-ai*br)
      i+=2
   }
   mut int p=1
   while p<PARTS {
      def ptr a=past+8192*((newest+p)%PARTS),b=tone+8192*p
      i=0
      while i<1024 {
         def f64 ar=read_f(a,i),ai=read_f(a,i+1),br=read_f(b,i),bi=read_f(b,i+1)
         write_f(work,i,read_f(work,i)+ar*br-ai*bi) write_f(work,i+1,read_f(work,i+1)-ar*bi-ai*br)
         i+=2
      }
      p+=1
   }
   ;; Conjugated above, so the same transform turns it back.
   _turn(work,tw)
   memcpy(dry,dry+BLOCK*8,BLOCK*8)
}

fn _sample(f64 x) int {
   ;; Keep the normal transfer curve, then round the loudest transients
   ;; towards full scale. A hot gear change must never wrap a signed short.
   def f64 y=x/(1.0+0.45*abs(x)),over=abs(y)-0.75
   if over<=0.0 { return int(31000.0*y) }
   int((y<0.0 ? -31000.0 : 31000.0)*(0.75+over/(1.0+4.0*over)))
}

fn run(ptr e,ptr pcm,int from,int ring,int n,f64 rpm,f64 load,f64 boost,f64 gain,f64 limiter=0.0,bool shift=false) {
   "Turn the engine for n frames, a multiple of BLOCK, into a looping stereo buffer. The revs, load and level glide from where the last call left them."
   if n<=0 { return }
   def list set=_layout(int(read_f(e,0)))
   def list fire=set[0]
   def list loud=set[1]
   def int m=fire.len,half=m==5 ? 3 : int(m/2),head_a=int(float(set[2])*48.0),head_b=int(float(set[3])*48.0),tail=int(float(set[4])*48.0)
   def f64 shut=float(set[5]),wide=float(set[6]),rasp=float(set[7]),valves=float(set[9]),level=float(set[10])
   def ptr pa=e+8*STATE,pb=e+8*(STATE+1024),pt=e+8*(STATE+2048),dry=e+8*DRY,wet=e+8*WORK
   mut f64 turn=read_f(e,1),phase=read_f(e,2),pull=read_f(e,3),vol=read_f(e,4),push=read_f(e,5),slow_r=read_f(e,30)
   mut f64 a1=read_f(e,6),a2=read_f(e,7),b1=read_f(e,8),b2=read_f(e,9),la=read_f(e,10),lb=read_f(e,11),lt=read_f(e,12)
   mut f64 l1=read_f(e,13),l2=read_f(e,14),dcl=read_f(e,17),dcr=read_f(e,18),was=read_f(e,19)
   mut f64 hiss=read_f(e,20),tick=read_f(e,21),t1=read_f(e,22),t2=read_f(e,23),i1=read_f(e,24),i2=read_f(e,25),breath=read_f(e,26),sway=read_f(e,27),spin=read_f(e,28),power=read_f(e,38)
   mut int next=int(read_f(e,31)),s=int(read_f(e,32))
   _seed=int(read_f(e,33))
   mut f64 cut=shift ? 0.11 : read_f(e,34),limit=read_f(e,35),gate=read_f(e,37),beat=read_f(e,29)
   def f64 aim=high(420.0,rpm),dt=float(BLOCK)/48000.0
   for b in range(int(n/BLOCK)) {
      ;; Run the 15 Hz cut on the sample clock, even at 15 or 30 fps.
      ;; Apply it after loudness tracking so recovery cannot pump the gain.
      limit+=(limiter-limit)*(1.0-exp(-18.0*dt))
      beat+=dt*6.2831853*15.0
      if beat>=6.2831853 { beat-=6.2831853 }
      def f64 gate0=gate,target=(cut>0.0 ? 0.44 : 1.0)*(1.0-0.24*limit*(1.0+sin(beat)))
      gate+=(target-gate)*(1.0-exp(-dt*(target<gate ? 180.0 : 80.0)))
      cut=high(0.0,cut-dt)
      ;; A flywheel never turns quite evenly, least of all at idle.
      sway+=(_roll()-sway)*0.10
      slow_r+=(aim-slow_r)*(1.0-exp(-dt*42.0))
      def f64 goal=slow_r*(1.0+0.020*sway*low(1.0,1500.0/slow_r)),turn0=turn
      pull+=(load-pull)*(1.0-exp(-dt*(load>pull ? 26.0 : 9.0))) push+=(boost-push)*(1.0-exp(-dt*9.0))
      def f64 revs=low(1.0,goal/7200.0),vol0=vol,idle=high(0.0,1.0-pull*2.5)
      ;; The valve opens by crank angle, so pulses shorten as revs rise.
      def f64 cycle=120.0/goal,len_slow=0.00040+0.024*cycle,len_quick=0.00005+0.0026*cycle*(1.6-0.9*pull)
      def f64 slow=exp(-1.0/(48000.0*len_slow)),quick=exp(-1.0/(48000.0*len_quick))
      def f64 open=shut+(wide-shut)*(0.12*revs+0.88*pull*(0.55+0.45*revs)),soft=1.0-exp(-6.2831853*open/48000.0),wall=0.34+0.16*pull
      def f64 honk=float(set[8])*(1.0+0.25*revs),ir=exp(-3.14159*honk*0.95/48000.0),ic=2.0*ir*cos(6.2831853*honk/48000.0),ig=(1.0-ir*ir)*0.24*pull
      def f64 whine=6.2831853*(2600.0+6200.0*push*(0.4+0.6*revs))/48000.0,air=(int(read_f(e,0))<2 ? 0.0035 : 0.0025)*push*push
      ;; The body of the note: whole orders of the crank, rounded off with
      ;; the revs, each wandering a little so it never stands still.
      for q in range(8) { write_f(e,48+q,read_f(e,48+q)*0.96+0.04*_roll()) }
      def f64 span=turn0/120.0,under=low(0.09,read_f(e,36)),full=under*(0.80+0.45*pull)
      def f64 o0=_order(e,0,span*float(half),0.26,full),o1=_order(e,1,span*float(m),1.0,full),o2=_order(e,2,span*float(m+half),0.22,full),o3=_order(e,3,span*2.0*float(m),0.62,full)
      def f64 o4=_order(e,4,span*float(2*m+half),0.12,full),o5=_order(e,5,span*3.0*float(m),0.30,full),o6=_order(e,6,span*4.0*float(m),0.16,full),o7=_order(e,7,span*6.0*float(m),0.07,full)
      def f64 g0=read_f(e,56),g1=read_f(e,57),g2=read_f(e,58),g3=read_f(e,59),g4=read_f(e,60),g5=read_f(e,61),g6=read_f(e,62),g7=read_f(e,63)
      def f64 w0=6.283185307*phase
      mut f64 ch=cos(w0*float(half)),sh=sin(w0*float(half))
      mut f64 cm=cos(w0*float(m)),sm=sin(w0*float(m))
      mut f64 csp=cos(spin),ssp=sin(spin)
      def f64 cdsp=cos(whine),sdsp=sin(whine)
      def f64 c_p1=0.9210609940028851,s_p1=0.3894183423086505
      def f64 c_p2=0.4535961214255773,s_p2=0.8912073600614354
      def f64 c_p3=-0.4161468365471424,s_p3=0.9092974268256817
      def f64 c_p4=0.7648421872844885,s_p4=0.644217687237691
      def f64 c_p5=-0.9709581651495905,s_p5=0.2392493292139824
      def f64 c_p6=-0.1288444942955246,s_p6=0.9916648104524686
      def f64 c_p7=0.9800665778412416,s_p7=0.1986693307950612
      def f64 fm=6.283185307*float(m),fh=6.283185307*float(half)
      for i in range(BLOCK) {
         turn=turn0+(goal-turn0)*float(i+1)/256.0
         def f64 step=turn/5760000.0
         phase+=step
         def f64 dm=fm*step,dh=fh*step
         def f64 dm2=dm*dm,dh2=dh*dh
         def f64 cdm=1.0-dm2*(0.5-dm2*0.041666666666666664),sdm=dm*(1.0-dm2*0.16666666666666666)
         def f64 cdh=1.0-dh2*(0.5-dh2*0.041666666666666664),sdh=dh*(1.0-dh2*0.16666666666666666)
         def f64 ncm=cm*cdm-sm*sdm,nsm=sm*cdm+cm*sdm
         cm=ncm sm=nsm
         def f64 nch=ch*cdh-sh*sdh,nsh=sh*cdh+ch*sdh
         ch=nch sh=nsh
         def f64 ncs=csp*cdsp-ssp*sdsp,nss=ssp*cdsp+csp*sdsp
         csp=ncs ssp=nss
         while true {
            def f64 at=next<m ? float(fire[next]) : 1.0
            if phase<at { break }
            if next>=m { phase-=1.0 next=0 continue }
            ;; Between samples: start the pulse where it really began.
            def f64 past=(phase-at)/step
            ;; Each cylinder drifts a little of its own, just enough not to be
            ;; a tone generator; more than this is heard as dirt. On the
            ;; overrun most barely burn and now and then one catches.
            def f64 r=_roll(),own=read_f(e,40+next)*0.72+0.28*r
            write_f(e,40+next,own)
            mut f64 p=(0.42+0.58*float(loud[next]))*(1.0+(0.06+0.22*idle)*own)*(0.34+0.66*pull)
            if pull<0.12 && revs>0.38 { p*=r>0.86 ? 1.5 : 0.80 }
            def f64 sa=p*exp(-past/(48000.0*len_slow)),qa=p*exp(-past/(48000.0*len_quick))
            if next%2==0 { a1+=sa a2+=qa } else { b1+=sa b2+=qa }
            tick+=0.5
            next+=1
         }
         a1=a1*slow a2=a2*quick b1=b1*slow b2=b2*quick
         def f64 white=_roll()
         hiss+=(white-hiss)*0.30
         breath+=(hiss-breath)*0.35
         ;; The gas is turbulent: a little noise rides on every pulse.
         def f64 rough=1.0+rasp*(0.35+0.40*pull)*breath,xa=(a1-a2)*rough,xb=(b1-b2)*rough
         s=(s+1)&1023
         ;; Headers, open at the far end: the echo comes back turned over.
         la+=(read_f(pa,(s-head_a)&1023)-la)*wall
         lb+=(read_f(pb,(s-head_b)&1023)-lb)*wall
         def f64 ya=xa-0.34*la,yb=xb-0.34*lb
         write_f(pa,s,ya) write_f(pb,s,yb)
         lt+=(read_f(pt,(s-tail)&1023)-lt)*wall
         def f64 sum=ya+yb,flow=sum/(1.0+0.35*abs(sum))-0.30*lt
         write_f(pt,s,flow)
         ;; What is heard is mostly the change of flow.
         def f64 jump=(flow-was)*5.5+0.10*flow
         was=flow
         l1+=(jump-l1)*soft l2+=(l1-l2)*soft
         ;; Air drawn in past the throttle, in time with the cylinders.
         def f64 drawn=ic*i1-ir*ir*i2+ig*((xa+xb)*0.55+0.30*breath*(0.2+a1+b1))
         i2=i1 i1=drawn
         tick=tick*0.990
         t1+=(white*tick-t1)*0.50 t2+=(t1-t2)*0.14
         spin+=whine
         if spin>6.2831853 { spin-=6.2831853 }
         def f64 mix=float(i+1)/256.0
         def f64 s2m=2.0*sm*cm,c2m=cm*cm-sm*sm
         def f64 s3m=sm*(3.0-4.0*sm*sm),c3m=cm*(4.0*cm*cm-3.0)
         def f64 s4m=2.0*s2m*c2m,c4m=c2m*c2m-s2m*s2m
         def f64 s6m=2.0*s3m*c3m,c6m=c3m*c3m-s3m*s3m
         def f64 smh=sm*ch+cm*sh,cmh=cm*ch-sm*sh
         def f64 s2mh=s2m*ch+c2m*sh,c2mh=c2m*ch-s2m*sh
         def f64 body=(g0+(o0-g0)*mix)*sh
         +(g1+(o1-g1)*mix)*(sm*c_p1+cm*s_p1)
         +(g2+(o2-g2)*mix)*(smh*c_p2+cmh*s_p2)
         +(g3+(o3-g3)*mix)*(s2m*c_p3+c2m*s_p3)
         +(g4+(o4-g4)*mix)*(s2mh*c_p4+c2mh*s_p4)
         +(g5+(o5-g5)*mix)*(s3m*c_p5+c3m*s_p5)
         +(g6+(o6-g6)*mix)*(s4m*c_p6+c4m*s_p6)
         +(g7+(o7-g7)*mix)*(s6m*c_p7+c6m*s_p7)
         write_f(dry,BLOCK+i,l2) write_f(e,NEAR+i,body+0.30*l2+0.20*drawn+0.6*valves*(t1-t2)+air*(ssp+0.12*(white-hiss)))
      }
      write_f(e,56,o0) write_f(e,57,o1) write_f(e,58,o2) write_f(e,59,o3) write_f(e,60,o4) write_f(e,61,o5) write_f(e,62,o6) write_f(e,63,o7)
      _through(e)
      ;; How loud it should be, over how loud the pipes are: down fast, up slow.
      def f64 want=gain*level*(0.024+0.046*revs+pull*(0.022+0.052*revs))/high(0.004,sqrt(power))
      vol+=(want-vol)*(1.0-exp(-dt*(want<vol ? 45.0 : 9.0)))
      mut f64 heard=0.0,raw=0.0
      for i in range(BLOCK) {
         def f64 pl=read_f(wet,512+2*i),pr=-read_f(wet,513+2*i),near=read_f(e,NEAR+i)
         raw+=0.5*(pl*pl+pr*pr)
         def f64 l=near+0.72*pl,r=near+0.72*pr
         dcl+=(l-dcl)*0.0042 dcr+=(r-dcr)*0.0042
         def f64 gl=l-dcl,gr=r-dcr,mix=float(i+1)/256.0
         def f64 k=(vol0+(vol-vol0)*mix)*(gate0+(gate-gate0)*mix),yl=gl*k,yr=gr*k
         heard+=0.5*(gl*gl+gr*gr)
         def int at_frame=(from+b*BLOCK+i)%ring
         store16(pcm,_sample(yl),at_frame*4) store16(pcm,_sample(yr),at_frame*4+2)
      }
      heard=heard/256.0
      write_f(e,36,read_f(e,36)+(sqrt(raw/256.0)-read_f(e,36))*(1.0-exp(-dt*12.0)))
      power+=(heard-power)*(1.0-exp(-dt*(heard>power ? 30.0 : 9.0)))
   }
   write_f(e,1,turn) write_f(e,2,phase) write_f(e,3,pull) write_f(e,4,vol) write_f(e,5,push) write_f(e,30,slow_r)
   write_f(e,6,a1) write_f(e,7,a2) write_f(e,8,b1) write_f(e,9,b2) write_f(e,10,la) write_f(e,11,lb) write_f(e,12,lt)
   write_f(e,13,l1) write_f(e,14,l2) write_f(e,17,dcl) write_f(e,18,dcr) write_f(e,19,was) write_f(e,38,power)
   write_f(e,20,hiss) write_f(e,21,tick) write_f(e,22,t1) write_f(e,23,t2) write_f(e,24,i1) write_f(e,25,i2) write_f(e,26,breath) write_f(e,27,sway) write_f(e,28,spin)
   write_f(e,29,beat) write_f(e,34,cut) write_f(e,35,limit) write_f(e,37,gate)
   write_f(e,31,float(next)) write_f(e,32,float(s)) write_f(e,33,float(_seed))
}

fn noise(int kind) list {
   "One of the tyre, wind and impact sounds."
   ;; Length, up to four resonances [Hz, width Hz, level], raw noise kept.
   def shapes=[[2.4,[[716.0,58.0,1.0],[1034.0,90.0,0.62],[1465.0,170.0,0.26],[2210.0,420.0,0.10]],0.004],
      [2.0,[[310.0,260.0,0.6],[1250.0,900.0,1.0],[3400.0,2600.0,0.9],[110.0,80.0,0.35]],0.06],
      [2.4,[[74.0,62.0,1.0],[168.0,120.0,0.7],[420.0,380.0,0.30],[980.0,700.0,0.10]],0.004],
      [3.2,[[210.0,230.0,0.9],[520.0,420.0,0.7],[1150.0,900.0,0.35],[2900.0,2200.0,0.10]],0.004],
      [1.6,[[870.0,90.0,0.9],[1730.0,130.0,0.8],[2890.0,260.0,0.6],[4700.0,600.0,0.4]],0.05],
      [1.1,[[128.0,70.0,1.0],[467.0,46.0,0.9],[1190.0,80.0,0.9],[2740.0,190.0,0.9]],0.10],
      [0.5,[[62.0,26.0,1.4],[131.0,48.0,0.8],[340.0,140.0,0.25],[900.0,500.0,0.05]],0.01],
      [0.7,[[1450.0,900.0,0.7],[3100.0,1700.0,0.8],[5600.0,3000.0,0.4],[420.0,300.0,0.2]],0.06],
      [0.5,[[92.0,60.0,1.2],[240.0,140.0,0.9],[760.0,420.0,0.6],[1900.0,1300.0,0.35]],0.14]]
   def list set=shapes[kind]
   def list rings=set[1]
   def int n=int(float(set[0])*float(RATE))
   def bool once=kind>=CRUNCH
   def f64 keep=float(set[2])
   def ptr wave=f64buf_new(n)
   mut list c0=[],r2=[],lv=[]
   for ring in rings {
      def f64 r=exp(-3.14159265*float(ring[1])/48000.0)
      c0=c0.append(2.0*r*cos(6.2831853*float(ring[0])/48000.0)) r2=r2.append(r*r) lv=lv.append(float(ring[2])*sqrt(1.0-r*r)*sin(6.2831853*float(ring[0])/48000.0))
   }
   def f64 ca=float(c0[0]),cb=float(c0[1]),cc=float(c0[2]),cd=float(c0[3]),ra=float(r2[0]),rb=float(r2[1]),rc=float(r2[2]),rd=float(r2[3])
   def f64 ga=float(lv[0]),gb=float(lv[1]),gc=float(lv[2]),gd=float(lv[3])
   mut f64 a1=0.0,a2=0.0,b1=0.0,b2=0.0,c1=0.0,c2=0.0,d1=0.0,d2=0.0,grit=0.0,drag=0.0,sway=0.0,goal=0.0
   for pass in range(once ? 1 : 2) {
      _seed=5381*(kind+3)
      for i in range(n) {
         def f64 t=float(i)/48000.0,u=6.2831853*float(i)/float(n),white=_roll()
         mut f64 x=white,shape=1.0
         if kind==SQUEAL {
            ;; Rubber sticks and lets go: the tone never holds still.
            if i%1300==0 { goal=_roll() }
            sway+=(goal-sway)*0.0011
            drag=0.016*sway+0.006*sin(23.0*u)
            shape=0.72+0.28*sway
         } elif kind==GRAVEL {
            ;; Stones: sparse hits over a soft hiss.
            grit=grit*0.90+(abs(white)>0.988 ? white*7.0 : 0.0)
            x=grit+0.22*white
         } elif kind==WIND { shape=0.76+0.15*sin(2.0*u+0.6)+0.09*sin(5.0*u) }
         elif kind==SCRAPE {
            if i%560==0 { goal=0.35+0.65*abs(_roll()) }
            sway+=(goal-sway)*0.012
            shape=sway
         } elif kind==CRUNCH {
            ;; The blow, metal folding after it, then bits landing.
            grit=grit*0.94+(t<0.65 && abs(white)>0.9965-0.002*exp(-9.0*t) ? white*9.0 : 0.0)
            x=white*(exp(-34.0*t)+0.20*exp(-7.0*t))*2.2+grit*exp(-3.4*t)
            shape=low(1.0,t*900.0)*low(1.0,(1.1-t)*9.0)
         } elif kind==THUD { x=white*exp(-70.0*t)*3.0 shape=low(1.0,t*500.0)*low(1.0,(0.5-t)*12.0) }
         elif kind==BLOW { shape=low(1.0,t*160.0)*exp(-6.4*t)*(0.66+0.34*sin(6.2831853*(31.0*t-9.0*t*t)))*low(1.0,(0.7-t)*14.0) }
         elif kind==BANG { x=white*(exp(-130.0*t)*4.0+0.30*exp(-17.0*t)) shape=low(1.0,t*3000.0)*low(1.0,(0.5-t)*12.0) }
         def f64 bend=1.0-drag*drag*0.5
         def f64 a=x+(ca*bend-0.10*drag)*a1-ra*a2,b=x+(cb*bend-0.15*drag)*b1-rb*b2,c=x+(cc*bend-0.20*drag)*c1-rc*c2,d=x+cd*d1-rd*d2
         a2=a1 a1=a b2=b1 b1=b c2=c1 c1=c d2=d1 d1=d
         if pass==1 || once { write_f(wave,i,shape*(ga*a+gb*b+gc*c+gd*d+keep*x)) }
      }
   }
   def list clip=_pack(wave,n,once ? 0.17 : 0.24)
   free(wave)
   clip
}

fn _mix(any v,f64 pitch,f64 gain,f64 dt,f64 rate=30.0) {
   if is_list(v) && v.len>5 {
      def f64 t=1.0-exp(-rate*dt)
      v[2]=float(v[2])+(pitch-float(v[2]))*t
      v[3]=float(v[3])+(gain-float(v[3]))*t
   }
}

fn _least(int a,int b) int { a<b ? a : b }

fn _drop() {
   if is_list(_voice) { audio.stop(_voice) }
   if is_list(_ring) { synth.release(_ring) }
   if _unit { free(_unit) }
   _voice=0 _ring=0 _unit=0 _pcm=0 _head=0 _shift_pending=false
}

;; The engine is played from a looping buffer that is written a little ahead
;; of the playing point, so it is one engine and never a repeat.
fn _turn_over(int kind,f64 rpm,f64 load,f64 boost,f64 gain,f64 dt,f64 limiter) {
   if !_unit {
      def ptr pcm=malloc(RING*4)
      memset(pcm,0,RING*4)
      _unit=start(kind) _pcm=pcm
      _ring=source.make_memory_source(pcm,RING*4,2,RATE,16)
      _voice=audio.play(_ring,1.0,1.0,true)
      _head=0 _pace=dt
   }
   if !is_list(_voice) { return }
   ;; Enough ahead for a slow frame: about two of them and the mixer's block.
   _pace+=(dt-_pace)*(dt>_pace ? 0.5 : 0.02)
   def int ahead=int(48000.0*low(0.16,0.034+2.2*_pace)),at=int(float(_voice[1]))%RING
   mut int held=(_head-at+RING)%RING
   if held>RING*3/4 { _head=at held=0 }
   if held>=ahead { return }
   def int more=(int((ahead-held)/BLOCK)+1)*BLOCK
   run(_unit,_pcm,_head,RING,more,rpm,load,boost,gain,limiter,_shift_pending)
   _shift_pending=false
   _head=(_head+more)%RING
   ;; A stalled frame runs on into silence, not into what was played before.
   def int last=(_head+RING-1)%RING,l=load16_s(_pcm,last*4),r=load16_s(_pcm,last*4+2)
   for i in range(192) { def f64 k=1.0-float(i+1)/192.0 def int q=(_head+i)%RING store16(_pcm,int(float(l)*k),q*4) store16(_pcm,int(float(r)*k),q*4+2) }
   def int bare=(_head+192)%RING,quiet=RING-more-held-192,first=_least(quiet,RING-bare)
   if first>0 { memset(ptr_add(_pcm,bare*4),0,first*4) }
   if quiet>first { memset(_pcm,0,(quiet-first)*4) }
}

fn _once(int kind,f64 gain,f64 pitch) {
   if _noises.len==NOISES && gain>0.01 { audio.play(_noises[kind],pitch*(1.0+0.05*_roll()),gain,false) }
}

fn _prepare(int kind) bool {
   ;; One loop a frame, so getting in never stalls.
   if !_tried {
      _tried=true
      _mute=os()=="web" || cmn.env_trim("NY_AUDIO_BACKEND")=="none" || !audio.init(true)
   }
   if _mute { return false }
   if kind!=_engine { _drop() _engine=kind }
   if _noises.len<NOISES {
      def int k=_noises.len
      def clip=noise(k)
      _noises=_noises.append(clip)
      if k<CRUNCH { _beds=_beds.append(audio.play(clip,1.0,0.0,true)) }
   }
   true
}

fn levels(f64 engine,f64 tyres,f64 wind) { "Loudness of the engine, the tyres and the wind, 1 as made." _loud=engine _tyres=tyres _wind=wind }
mut bool _shifting=false,_venting=false

fn update(dict signals,f64 gain,f64 dt) {
   if !_prepare(int(signals.get("engine",0))) { return }
   def f64 boost=float(signals["boost"]),load=float(signals["load"])
   def bool shift=float(signals.get("shift",0.0))>0.5
   if shift && !_shifting {
      _shift_pending=true
      _once(THUD,gain*_loud*0.26,0.82)
   }
   _shifting=shift
   _turn_over(_engine,float(signals["rpm"]),load,boost,gain*_loud,dt,float(signals.get("limiter",0.0)))
   if _beds.len<CRUNCH || _noises.len<NOISES { return }
   def f64 slip=float(signals["slip"]),speed=float(signals["speed"]),road=speed*float(signals.get("contact",1.0))
   def bool soft=signals["loose"]
   mut f64 squeal=high(0.0,slip-0.08)
   _mix(_beds[SQUEAL],0.82+0.26*slip+0.12*speed,soft ? 0.0 : gain*_tyres*0.30*low(1.0,1.25*squeal),dt,16.0)
   _mix(_beds[GRAVEL],0.7+0.6*speed,soft ? gain*_tyres*(0.40*slip+0.42*low(1.0,road*3.0)) : 0.0,dt,16.0)
   _mix(_beds[ROLL],0.70+0.75*speed,gain*_tyres*(soft ? 0.7 : 1.0)*(0.18*low(1.0,2.2*road)+0.15*_bump+(soft ? 0.0 : 0.09*slip)),dt,16.0)
   _mix(_beds[WIND],0.72+0.62*speed+0.08*boost,gain*_wind*(0.36*speed*speed+0.07*boost*(0.3+speed)),dt,10.0)
   _mix(_beds[SCRAPE],0.82+0.35*speed,gain*0.34*float(signals["scrape"]),dt,24.0)
   ;; Single events, not repeated while the same one lasts.
   _hush=high(0.0,_hush-dt) _pulse=high(0.0,_pulse-dt)
   def f64 bump=float(signals["bump"]),blow=float(signals["impact"])
   if bump>0.25 && bump>_bump+0.15 { _once(THUD,gain*0.75*bump,1.1-0.25*bump) }
   _bump=high(bump,_bump*exp(-6.0*dt))
   if blow>0.10 && (_hush<=0.0 || blow>_last*1.5) { _once(CRUNCH,gain*low(1.0,0.25+0.9*blow),1.18-0.30*blow) _hush=0.16 _last=blow }
   def bool vent=float(signals["flutter"])>0.0
   if vent && !_venting { _once(BLOW,gain*_loud*0.13*high(0.35,boost),0.86) }
   _venting=vent
   def f64 kick=float(signals.get("kick",0.0))
   if kick>0.9 && _pulse<=0.0 { _once(BANG,gain*_loud*0.50,0.94) _pulse=0.05 }
   elif kick>0.0 && _pulse<=0.0 { _once(THUD,gain*0.13,1.45) _pulse=0.05 }
}

fn close() {
   if !_tried { return }
   _drop()
   for v in _beds { if is_list(v) { audio.stop(v) } }
   for clip in _noises { audio.stop(clip) synth.release(clip) }
   _shifting=false _venting=false
   _noises=[] _beds=[] _tried=false _engine= -1
   _bump=0.0 _hush=0.0 _pulse=0.0 _last=0.0
}
