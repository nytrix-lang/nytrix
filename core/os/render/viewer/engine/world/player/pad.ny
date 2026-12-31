;; Gamepad state for play: one poll per frame, with edges.
;; Buttons follow the standard mapping (A B X Y LB RB Back Start Guide L3
;; R3 Up Right Down Left); axes are LX LY RX RY LT RT, triggers in 0..1.
;; A test may pass a fake state instead of reading the device, so the
;; bindings can be driven headless without a virtual controller that
;; every other program on the machine would also see.
module core.os.render.viewer.engine.world.player.pad(A,B,X,Y,LB,RB,BACK,START,L3,R3,UP,RIGHT,DOWN,LEFT,
   poll,live,hints,keyboard,playstation,sony_name,legend,set_legend,down,pressed,released,raw_pressed,remap,mapped,stick,run,trigger,look_stick,rumble,rumble_scale,rumble_count,triggers,release,deadzone,set_deadzone,pressure)
use core
use core.math (sqrt,exp,log)
use core.math.physics.bvh (low,high)
use core.os.render.window as uiw
use core.common as cmn
use core.str as str
use core.os.time (ticks)
use core.os.render.window.platform.dualsense as dualsense

def A=0
def B=1
def X=2
def Y=3
def LB=4
def RB=5
def BACK=6
def START=7
def L3=9
def R3=10
def UP=11
def RIGHT=12
def DOWN=13
def LEFT=14
mut list _now=[]
mut list _was=[]
mut list _axes=[0.0,0.0,0.0,0.0,0.0,0.0]
mut bool _live=false
mut bool _last_pad=false
mut bool _sony=false
mut int legend=0

fn hints() bool { _live && _last_pad }

fn keyboard() { _last_pad=false }

fn playstation() bool { legend==1 || (legend==0 && _sony) }

fn sony_name(str device) bool {
   def str name=str.lower(device)
   return name=="wireless controller" || str.str_contains(name,"dualsense") ||
   str.str_contains(name,"dualshock") || str.str_contains(name,"playstation") ||
   str.str_contains(name,"ps5 controller") || str.str_contains(name,"ps4 controller")
}

fn set_legend(int mode) { if mode>=0 && mode<=2 { legend=mode } }

;; The first joystick with a gamepad mapping. A DualSense also lists its
;; touchpad and motion sensors as joysticks, often ahead of the pad, so
;; slot 0 is not reliably the controller.
mut int _jid= -1
mut int _scan=0
mut int _off= -1
mut bool _signed_l=false,_signed_r=false

fn pressure(f64 raw,bool signed_axis) f64 {
   high(0.0,low(1.0,signed_axis ? 0.5*(raw+1.0) : raw))
}

fn _find() int {
   if _jid>=0 && uiw.joystick_is_gamepad(_jid) { return _jid }
   _jid= -1
   if _scan>0 { _scan-=1 return -1 }
   _scan=90
   mut j=0
   while j<16 {
      if uiw.joystick_is_gamepad(j) {
         _jid=j _signed_l=false _signed_r=false _sent_trig=""
         _sony=sony_name(to_str(uiw.gamepad_name(j))) || sony_name(to_str(uiw.get_joystick_name(j)))
         if cmn.env_truthy("NY_PAD_TRACE") { print("[pad] using joystick",j,uiw.gamepad_name(j)) }
         return j
      }
      j+=1
   }
   -1
}

;; fake is [] for the device, else [15 bools, 6 axes].
fn poll(bool allowed,list fake) bool {
   if _now.len!=15 {
      _now=[] _was=[]
      mut i=0
      while i<15 { _now=append(_now,false) _was=append(_was,false) i+=1 }
   }
   mut i=0
   while i<15 { _was[i]=_now[i] i+=1 }
   ;; NY_PAD_OFF=1 ignores the device: a headless test must not follow
   ;; a controller someone is playing with on the same machine.
   if _off<0 { _off=cmn.env_truthy("NY_PAD_OFF") ? 1 : 0 }
   def int jid=fake.len==2 || !allowed || _off==1 ? -1 : _find()
   _live=allowed && (fake.len==2 || jid>=0)
   if !_live { _last_pad=false }
   def int read=jid<0 ? 0 : jid
   i=0
   while i<15 {
      _now[i]=_live && (fake.len==2 ? bool(fake[0][i]) : uiw.gamepad_button(read,i))
      if _now[i] && !_was[i] { _last_pad=true }
      i+=1
   }
   i=0
   while i<6 {
      def f64 v=!_live ? 0.0 : (fake.len==2 ? float(fake[1][i]) : uiw.gamepad_axis(read,i))
      ;; Remember signed travel across zero. Testing the sign on every
      ;; frame used to drop a half-pressed pedal back to zero.
      if jid>=0 && v< -0.02 {
         if i==4 { _signed_l=true }
         if i==5 { _signed_r=true }
      }
      def f64 next=i<4 ? v : pressure(v,jid>=0 && (i==4 ? _signed_l : _signed_r))
      ;; Ignore rest noise and a stationary stick after switching devices.
      def f64 delta=next-float(_axes[i]),gate=i>=4 ? 0.12 : _dead+0.04
      if _live && next*next>gate*gate && (delta*delta>0.0009 || float(_axes[i])*float(_axes[i])<=gate*gate) { _last_pad=true }
      _axes[i]=next
      i+=1
   }
   _flush_rumble(jid,fake.len==2)
   _flush_triggers(jid,fake.len==2)
   if _live && fake.len!=2 && cmn.env_truthy("NY_PAD_TRACE") {
      _trace_n+=1
      if _trace_n%30==0 { print("[pad] axes",_axes[0],_axes[1],_axes[2],_axes[3],_axes[4],_axes[5],"count",uiw.gamepad_axis_count(read)) }
   }
   _live
}

mut int _trace_n=0

fn live() bool { _live }

;; Remapped play buttons: `_swap[b]` is the physical button that stands
;; for button b while `mapped` is on (play, not the menu or the cards,
;; which keep A to choose and B to go back).
mut list _swap=[]
mut bool _mapped=false

fn remap(list buttons) {
   "Set the play remap: 15 physical button indices, or [] for none."
   _swap=buttons.len==15 ? buttons : []
}

fn mapped(bool on) { _mapped=on }

fn _p(int b) int { _mapped && _swap.len==15 ? int(_swap[b]) : b }

fn down(int b) bool { _now.len==15 && bool(_now[_p(b)]) }

fn pressed(int b) bool { _now.len==15 && bool(_now[_p(b)]) && !bool(_was[_p(b)]) }

fn released(int b) bool { _now.len==15 && !bool(_now[_p(b)]) && bool(_was[_p(b)]) }

;; Clicking a stick in drags it toward the centre, and thumbs often click
;; just before they push. A latch cleared by one centred frame loses both.
mut bool _run=false
mut f64 _rest=0.0

fn run(bool click,f64 tilt,f64 dt) bool {
   "Sprint latch: a click starts it and 0.35 s of rest ends it. tilt is the stick's squared length; true while the runner should sprint."
   if click { _run=true _rest=0.0 }
   if tilt>=0.04 { _rest=0.0 }
   else {
      _rest+=dt
      if _rest>0.35 { _run=false }
   }
   _run && tilt>=0.04
}

fn raw_pressed(int b) bool {
   "The physical button b went down this frame, whatever the remap."
   _now.len==15 && bool(_now[b]) && !bool(_was[b])
}

;; The look stick's radial dead zone (pause menu, 0.04 to 0.30); the move
;; stick keeps 0.04 more, as worn sticks drift most at rest.
mut f64 _dead=0.12

fn deadzone() f64 { _dead }

fn set_deadzone(f64 d) { if d>=0.04 && d<=0.30 { _dead=d } }

;; A stick with a radial dead zone and a squared response: fine aim near
;; the centre, full speed at the rim. side 0 is the left stick.
fn stick(int side) list {
   def f64 x=float(_axes[side*2]),y=float(_axes[side*2+1])
   def f64 m=sqrt(x*x+y*y),dz=_dead+0.04
   if m<dz { return [0.0,0.0] }
   def f64 k=low(1.0,(m-dz)/0.80)
   def f64 s=k*k/m
   [x*s,y*s]
}

fn look_stick(int side,f64 curve) list {
   "Look stick: radial dead zone (0.12 by default), full 0.80 of tilt past it (worn sticks rarely reach the rim), magnitude raised to `curve`."
   def f64 x=float(_axes[side*2]),y=float(_axes[side*2+1])
   def f64 m=sqrt(x*x+y*y)
   if m<_dead { return [0.0,0.0] }
   def f64 k=low(1.0,(m-_dead)/0.80)
   def f64 shaped=k>=1.0 ? 1.0 : exp(curve*log(k))
   [x*shaped/m,y*shaped/m]
}

fn trigger(int side) f64 { high(0.0,low(1.0,float(_axes[4+side]))) }

;; Rumble. Game code asks for a pulse whenever something happens; the
;; strongest request of a frame is sent on the next poll, and a weaker one
;; does not cut short a stronger pulse that is still playing. strong is the
;; low-frequency motor (thuds), weak the high-frequency one (buzz, ticks).
mut f64 _rs=0.0
mut f64 _rw=0.0
mut int _rms=0
mut str _rtag=""
mut f64 _rscale=1.0
mut f64 _hold_s=0.0
mut int _hold_until=0
mut int _rsent=0

fn rumble_scale(f64 scale) f64 {
   _rscale=high(0.0,low(2.0,scale))
   _rscale
}

fn rumble_count() int { _rsent }

fn rumble(f64 strong,f64 weak,int ms,str tag) bool {
   if !_live || _rscale<=0.0 { return false }
   if strong+weak<=_rs+_rw { return false }
   _rs=strong _rw=weak _rms=ms _rtag=tag
   true
}

;; The most a motor is ever driven, and the longest one pulse may last,
;; whatever a cue or the slider asks for.
def f64 PEAK=0.10
def int LONGEST=48

;; Motor time already spent, in ms. It drains at a fifth of real time, so
;; over any stretch the motors rest at least four fifths of it.
mut f64 _spent=0.0
mut int _spent_at=0

;; Linear to half the peak, then easing toward it.
fn _soft(f64 x) f64 {
   if x<=0.0 { return 0.0 }
   def f64 knee=PEAK*0.5
   if x<=knee { return x }
   knee+knee*(1.0-1.0/(1.0+(x-knee)/knee))
}

fn _rested(int now,int ms) bool {
   _spent=high(0.0,_spent-0.2*float(low(2000.0,high(0.0,float(now-_spent_at)*0.000001))))
   _spent_at=now
   if _spent+float(ms)>120.0 { return false }
   _spent+=float(ms)
   true
}

fn _flush_rumble(int jid,bool fake) any {
   if _rms<=0 { return nil }
   ;; Base gain 0.14: a DualSense's voice-coil actuators (and most rumble
   ;; motors) read loud even at half strength, and play cues should be
   ;; felt, not heard. The practice slider (0..2) scales on top, and a soft
   ;; ceiling keeps even the slider's top end from a hard jolt.
   def f64 s=_soft(_rs*_rscale*0.14)
   def f64 w=_soft(_rw*_rscale*0.14)
   def int ms=_rms>LONGEST ? LONGEST : _rms
   def str tag=_rtag
   _rs=0.0 _rw=0.0 _rms=0 _rtag=""
   if !_live || _rscale<=0.0 { return nil }
   def int now=ticks()
   if now<_hold_until && s+w<_hold_s { return nil }
   if !_rested(now,ms) { return nil }
   _hold_s=s+w
   _hold_until=now+ms*1000000
   mut bool sent=false
   if !fake && jid>=0 { sent=uiw.gamepad_rumble(jid,s,w,ms) }
   _rsent+=1
   if cmn.env_truthy("NY_PAD_TRACE") || cmn.env_truthy("NY_RUMBLE_TRACE") { print("[rumble]",tag,"strong",s,"weak",w,"ms",ms,"device",sent) }
   nil
}

;; Adaptive triggers (DualSense). Game code states the feel it wants each
;; frame as [mode,a,b,c] (see platform.dualsense.effect); only a change is
;; sent. Leaving play, or losing the pad, lets both triggers go.
mut list _want_r=[]
mut list _want_l=[]
mut str _sent_trig=""

fn triggers(list right,list left) bool {
   _want_r=right _want_l=left
   true
}

fn _spec(list w) list {
   if w.len!=4 { return dualsense.effect(dualsense.OFF) }
   dualsense.effect(int(w[0]),int(w[1]),int(w[2]),int(w[3]))
}

fn _flush_triggers(int jid,bool fake) any {
   ;; Strength 0 lets the triggers go as well.
   def bool feel=_live && _rscale>0.0
   def list r=feel ? _want_r : []
   def list l=feel ? _want_l : []
   _want_r=[] _want_l=[]
   def str key=to_str(r)+to_str(l)
   if key==_sent_trig { return nil }
   ;; With no pad there is nothing to release; remember the state anyway.
   _sent_trig=key
   mut bool sent=false
   if !fake && _jid>=0 { sent=uiw.gamepad_triggers(_jid,_spec(r),_spec(l)) }
   if cmn.env_truthy("NY_PAD_TRACE") || cmn.env_truthy("NY_RUMBLE_TRACE") { print("[triggers] right",r,"left",l,"device",sent) }
   nil
}

fn release() bool {
   "Let both triggers go and stop the motors before the program exits."
   _want_r=[] _want_l=[] _rs=0.0 _rw=0.0 _rms=0 _hold_until=0
   if _jid<0 || _sent_trig=="" { _sent_trig="" return false }
   def off=dualsense.effect(dualsense.OFF)
   uiw.gamepad_triggers(_jid,off,off)
   uiw.gamepad_rumble(_jid,0.0,0.0,0)
   _sent_trig=""
   true
}
