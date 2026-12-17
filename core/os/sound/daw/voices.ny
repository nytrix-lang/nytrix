;; Four overlapping notes per track. Each slot contains eight oscillator
;; phases and a fixed delay line for the plucked string. All time is in frames.
module core.os.sound.daw.voices(start,render,first,slots,end_offset)
use core
use core.os.sound.daw.modulation as modulator
use core.os.sound.daw.curves as curves
use core.os.sound.source.synth as oscillator
use core.os.sound.daw.plan as plan
use core.tbuf (f32buf_load,i64buf_load as get_i,i64buf_store as put_i,f64buf_load as get_f,f64buf_store as put_f)

def int slots=4
def int end_offset=50048
def f64 tau=6.283185307179586

@inline
fn first(int track,int voice) int { 128+(track*slots+voice)*2080 }

fn _noise(ptr s,int v) f64 {
   def bits=(get_i(s,v+6)*1664525+1013904223)&2147483647
   put_i(s,v+6,bits)
   float(bits)/1073741824.0-1.0
}

fn start(ptr s,ptr p,int track,int note,int gate,f64 velocity) {
   def int slot=get_i(s,16+track)
   put_i(s,16+track,(slot+1)&3)
   def int v=first(track,slot)
   def int a=plan.track(track)
   def int patch=get_i(p,a)
   def int group=get_i(p,a+26)
   if group>0 {
      ;; Choke other voices with a short linear release, including a
      ;; previous hit on this track. Released notes cannot retrigger it.
      mut lane=0
      while lane<6 {
         if get_i(p,plan.track(lane)+26)==group {
            mut j=0
            while j<slots {
               def int other=first(lane,j)
               if get_i(s,other)>0 && get_i(s,other+23)==0 { put_i(s,other+23,1) }
               j+=1
            }
         }
         lane+=1
      }
   }
   memset(ptr_add(s,v*8),0,256)
   put_i(s,v,note)
   put_i(s,v+2,gate)
   put_i(s,v+6,731+note*13+slot)
   put_f(s,v+19,velocity)
   def f64 dt=get_f(p,1760+note)
   if patch==11 && get_i(p,a+31)!=0 {
      ;; Resolve the selected slice once. A finite gate survives note-off
      ;; without retaining a held MIDI voice or changing the choke path.
      def int zone=get_i(p,get_i(p,a+24)+note)
      def f64 speed=get_f(p,zone+2)*dt/get_f(p,1760+get_i(p,zone+3))
      def f64 frames=float(get_i(p,zone+1))*get_f(p,a+25)/speed
      put_i(s,v+2,frames>=2147483646.0 ? 2147483646 : int(frames)+1)
   }
   if patch==10 {
      def length=int(1.0/dt)
      def int n=length>2048 ? 2048 : (length<2 ? 2 : length)
      put_i(s,v+20,n)
      mut i=0
      while i<n { put_f(s,v+32+i,_noise(s,v)) i+=1 }
   }
}

fn _table(ptr data,int n,f64 at,bool wrap) f64 {
   if !data || n<2 || at<0.0 || at>=float(n) { return 0.0 }
   def i=int(at)
   def int next=i+1<n ? i+1 : (wrap ? 0 : i)
   def f64 x=f32buf_load(data,i)
   x+(f32buf_load(data,next)-x)*(at-float(i))
}

fn _sample(ptr s,ptr p,int a,int v,int patch,f64 phase,f64 dt,int age) f64 {
   def int zone=patch==11 ? get_i(p,get_i(p,a+24)+get_i(s,v)) : a+20
   def ptr table=load64(p,zone*8)
   def int n=get_i(p,zone+1)
   if patch==12 {
      if table { return _table(table,n,phase*float(n),true) }
      return 0.7*__flt_sin(tau*phase)+0.3*__flt_sin(3.0*tau*phase)
   }
   def f64 speed=get_f(p,zone+2)*dt/get_f(p,1760+get_i(p,zone+3))
   def f64 stretch=get_f(p,a+25)
   def int markers=get_i(p,a+30)
   if patch==11 && stretch==1.0 && markers==0 { return _table(table,n,float(age)*speed,false) }
   ;; Two overlapping 64 ms grains with complementary Hann windows.
   def f64 span=float(plan.rate(p))*0.064
   def t=float(age)/span
   def u=t-float(int(t))
   mut result=0.0
   mut layer=0
   while layer<2 {
      def f64 f=layer==0 ? u : (u>=0.5 ? u-0.5 : u+0.5)
      def f64 gain=0.5-0.5*__flt_sin(tau*(f+0.25))
      if patch==11 {
         ;; Time-stretch advances the grain centres independently of
         ;; in-grain pitch. The sampler uses one-shot, nonwrapping reads.
         mut f64 pos=((t-f)/stretch+f)*span*speed
         if markers>0 {
            ;; Remap the grain centre, keeping the in-grain pitch fixed.
            ;; Beyond the final marker, continue into silence, never pin a
            ;; repeating grain to the sample tail.
            def f64 center=(t-f+0.5)*span*speed/stretch
            if center>=0.0 && center<float(n) {
               pos=curves.evaluate(p,markers,center/float(n))*float(n)+(f-0.5)*span*speed
            } else { pos=center+(f-0.5)*span*speed }
         }
         result+=gain*_table(table,n,pos,false)
      } elif table {
         def f64 pos=(t-f)*span*get_f(p,a+22)*0.45+f*span*speed
         if pos>=0.0 { result+=gain*_table(table,n,pos-float(int(pos/float(n)))*float(n),true) }
      } else {
         result+=gain*__flt_sin(tau*dt*span*f*(1.0+0.013*float(layer)))
      }
      layer+=1
   }
   result
}

fn _osc(ptr s,ptr p,int a,int v,int patch,f64 phase,f64 dt,int age) f64 {
   def x=phase*tau
   if patch==0 {
      def int note=get_i(s,v)
      def t=float(age)/(1.0*plan.rate(p))
      if note<38 { return __flt_sin(tau*(48.0*t+2.7*t/(0.016+t)))/(1.0+13.0*t) }
      if note<42 { return (0.32*__flt_sin(tau*184.0*t)+0.74*_noise(s,v))/(1.0+20.0*t) }
      def noise=_noise(s,v)
      def high=noise-get_f(s,v+23)
      put_f(s,v+23,noise)
      return high*0.47/(1.0+64.0*t)
   }
   if patch==1 { return __flt_sin(x) }
   if patch<=4 { return oscillator.wave_sample(4,x,0.5,dt*tau) }
   if patch==5 { return 0.55*__flt_sin(x)+0.45*oscillator.wave_sample(3,x,0.5,dt*tau) }
   if patch==6 || patch==7 {
      def t=float(age)/(1.0*plan.rate(p))
      def ratio=patch==6 ? 2.0 : 3.5
      def index=(patch==6 ? 4.0 : 2.2)/(1.0+12.0*t)
      return __flt_sin(x+index*__flt_sin(x*ratio+(patch==7 && get_i(s,v+22)==1 ? 3.141592653589793 : 0.0)))
   }
   if patch==9 { return _noise(s,v) }
   if patch==10 {
      def int i=get_i(s,v+7)
      def int next=i+1>=get_i(s,v+20) ? 0 : i+1
      def f64 sample=get_f(s,v+32+i)
      put_f(s,v+32+i,0.498*(sample+get_f(s,v+32+next)))
      put_i(s,v+7,next)
      return sample
   }
   _sample(s,p,a,v,patch,phase,dt,age)
}

fn render(ptr s,ptr p,int a,int v,int modulation_offset) {
   def int note=get_i(s,v)
   def int age=get_i(s,v+1)
   def int gate=get_i(s,v+2)
   def int hz=plan.rate(p)
   def f64 rate=1.0*hz
   def int patch=get_i(p,a)
   def f64 attack=get_f(p,a+8)*rate
   def f64 decay=get_f(p,a+9)*rate
   def f64 sustain=get_f(p,a+10)
   def f64 release=get_f(p,a+11)*rate+1.0
   mut f64 env=get_f(s,v+4)
   def int choke=get_i(s,v+23)
   if choke>0 {
      if choke==1 { put_f(s,v+3,env/(0.003*rate)) }
      env-=get_f(s,v+3)
      if env<=0.0 { put_i(s,v,0) put_f(s,v+16,0.0) put_f(s,v+17,0.0) return }
      put_i(s,v+23,choke+1)
   } elif age>=gate {
      if age==gate { put_f(s,v+3,env/release) }
      env-=get_f(s,v+3)
      if env<=0.0 || float(age-gate)>=release {
         put_i(s,v,0) put_f(s,v+16,0.0) put_f(s,v+17,0.0)
         return
      }
   } elif float(age)<attack { env=float(age)/attack }
   elif float(age)<attack+decay { env=1.0-(1.0-sustain)*(float(age)-attack)/decay }
   else { env=sustain }
   put_f(s,v+4,env)
   put_i(s,v+1,age+1)
   def int voices=patch==0 || patch==9 || patch==10 ? 1 : get_i(p,a+12)
   def f64 pitch=get_f(p,1760+note)*(1.0+get_f(s,v+29))
   def int modulation=get_i(p,a+13)
   def amount=get_f(p,a+14)
   def warp=get_f(p,a+16)
   mut wave=0.0
   if modulation>0 { wave=__flt_sin(tau*float(age)*pitch*get_f(p,a+15)) }
   mut f64 cutoff=modulator.unit_range(get_f(p,a+3)+0.35*get_f(s,v+31))
   mut f64 drive=get_f(p,a+5)
   mut f64 amplitude=1.0+0.5*get_f(s,v+30)
   mut f64 width=get_f(p,a+6)
   def int routes=get_i(p,modulation_offset)
   mut route=0
   while route<routes {
      def int target=get_i(p,modulation_offset+2+6*route)
      def f64 delta=modulator.signal(s,p,modulation_offset,v,route,age)
      if target==0 { cutoff+=delta }
      elif target==1 { drive+=delta }
      elif target==2 { amplitude+=delta }
      else { width+=delta }
      route+=1
   }
   if routes>0 {
      cutoff=modulator.unit_range(cutoff)
      drive=modulator.unit_range(drive)
      amplitude=modulator.unit_range(amplitude*0.5)*2.0
      width=modulator.unit_range(width)
   }
   mut left,right=0.0,0.0
   mut i=0
   while i<voices {
      def f64 bias=voices==1 ? 0.0 : 2.0*float(i)/float(voices-1)-1.0
      mut f64 dt=pitch*(1.0+bias*get_f(p,a+7))
      if modulation==1 { dt*=1.0+wave*amount }
      if dt>0.49 { dt=0.49 }
      def phase=get_f(s,v+8+i)
      mut f64 position=phase
      if warp>0.0 { position+=warp*0.15*__flt_sin(tau*phase) }
      if modulation==2 {
         position+=amount*wave
         if position<0.0 { position+=1.0 }
         elif position>=1.0 { position-=1.0 }
      }
      mut sample=_osc(s,p,a,v,patch,position,dt,age)
      if modulation==3 { sample*=1.0-amount+amount*wave }
      elif modulation==4 { sample*=1.0-amount*0.5*(1.0-wave) }
      def next=phase+dt
      def f64 wrapped=next>=1.0 ? next-1.0 : next
      put_f(s,v+8+i,wrapped)
      if patch==7 && next>=1.0 { put_i(s,v+22,1-get_i(s,v+22)) }
      def side=bias*width
      left+=sample*(1.0-side)
      right+=sample*(1.0+side)
      i+=1
   }
   def f64 gain=env*get_f(s,v+19)*amplitude/float(voices)
   def f64 shape=patch==4 ? env : 1.0
   def f64 alpha=0.012+0.97*cutoff*cutoff*shape
   def l=get_f(s,v+5)
   def r=get_f(s,v+18)
   def lo=l+(left*gain-l)*alpha
   def ro=r+(right*gain-r)*alpha
   put_f(s,v+5,lo) put_f(s,v+18,ro)
   drive*=4.0
   def f64 abs_l=lo<0.0 ? -lo : lo
   def f64 abs_r=ro<0.0 ? -ro : ro
   put_f(s,v+16,lo*(1.0+drive)/(1.0+drive*abs_l))
   put_f(s,v+17,ro*(1.0+drive)/(1.0+drive*abs_r))
}
