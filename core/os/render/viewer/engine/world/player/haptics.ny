;; Controller rumble for play. Like foley, it watches counters and flags
;; the simulation already keeps (shots, swings, landings, hurt) and turns
;; each change into one short pulse. Nothing here touches the simulation.
;;
;; Feel: quiet and informative, never a buzz. Every cue picks from one
;; small palette (tick, tap, knock, thud, slam) scaled by how much it
;; matters; nothing rumbles continuously, and a cue repeating faster than
;; its own gap (full-auto fire, reload clicks) is felt once per gap. The pad
;; layer caps every pulse and keeps the motors at rest most of the time.
;; strong = low-frequency motor (weight), weak = high-frequency motor (snap).
;; The pad adds a base gain and the practice slider on top (engine/world/player/pad).
module core.os.render.viewer.engine.world.player.haptics(update,profile,breakpoint)
use core
use core.os.render.viewer.engine.world.weapons.attachments as attach
use core.math (sqrt,abs)
use core.math.physics.bvh (low,high)
use core.os.render.viewer.engine.world.player.pad as gamepad
use core.os.render.viewer.engine.world.player.practice as tuning

;; The palette as [strong, weak, ms]. A cue scales it by `k` (0..1).
def int TICK=0
def int TAP=1
def int KNOCK=2
def int THUD=3
def int SLAM=4

fn _shape(int kind) list {
   if kind==TICK { return [0.0,0.16,12] }
   if kind==TAP { return [0.03,0.22,16] }
   if kind==KNOCK { return [0.14,0.22,24] }
   if kind==THUD { return [0.26,0.20,34] }
   [0.38,0.22,48]
}

;; The shortest gap between two of the same cue, in ns.
fn _gap(str tag) int {
   if tag=="shot" { return 105000000 }
   if tag=="reload" || tag=="hit" { return 320000000 }
   if tag=="land" || tag=="strike" { return 300000000 }
   if tag=="chassis" { return 210000000 }
   if tag=="kerb" || tag=="tyres" { return 380000000 }
   if tag=="shift" { return 150000000 }
   120000000
}

fn _pulse(dict felt,int kind,f64 k,str tag) {
   def int now=ticks()
   def str key="at_"+tag
   if felt.contains(key) && now-int(felt[key])<_gap(tag) { return }
   felt[key]=now
   def s=_shape(kind)
   def f64 g=high(0.0,low(1.0,k))
   ;; Lighter cues stay short as well as soft.
   def int ms=int(float(s[2])*(0.6+0.4*g))
   _=gamepad.rumble(float(s[0])*g,float(s[1])*g,ms,tag)
}

;; One shot per held gun: pistol a tap, Relay a tick (it fires fast),
;; Fan a knock, Ridge a thud.
fn _shot(dict felt,int held) {
   if held==0 { _pulse(felt,TAP,1.0,"shot") }
   elif held==1 || held==attach.SMG { _pulse(felt,TICK,0.7,"shot") }
   elif held==2 { _pulse(felt,KNOCK,1.0,"shot") }
   elif held==3 { _pulse(felt,THUD,0.8,"shot") }
}

fn _changed(dict d,dict felt,str key) bool {
   def int v=int(d.get(key,0))
   def bool moved=v!=int(felt.get(key,v))
   felt[key]=v
   moved
}

fn _rose(dict felt,str key,bool on) bool {
   def bool was=felt.get(key,false)
   felt[key]=on
   on && !was
}

fn _weapon(dict d,dict felt) {
   def int held=int(d.get("held",-1))
   if _changed(d,felt,"shots") && attach.is_gun(held) { _shot(felt,held) }
   def int score=int(d.get("score",0))
   if score>int(felt.get("score",score)) { _pulse(felt,TICK,0.8,"hit") }
   felt["score"]=score
   ;; Melee: only a blow that lands is felt; a miss is silent in the hands.
   if _changed(d,felt,"swings") && d.get("contact_sound",false) {
      def f64 heavy=float(d.get("hit_heavy",0.0))
      _pulse(felt,heavy>0.5 ? THUD : KNOCK,0.7+0.3*heavy,"strike")
   }
   ;; A full melee or punt charge ticks once so the hand knows to let go.
   if _rose(felt,"ready",d.get("charging",false) && float(d.get("melee_charge",0.0))>=0.9) { _pulse(felt,TICK,1.0,"charged") }
   if _rose(felt,"punt_ready",float(d.get("punt_charge",0.0))>=1.2) { _pulse(felt,TICK,1.0,"charged") }
   if _changed(d,felt,"punts") {
      def f64 p=low(1.0,high(0.0,(float(d.get("punt_power",1.0))-1.0)/3.0))
      _pulse(felt,p>0.5 ? THUD : KNOCK,0.6+0.4*p,"punt")
   }
   if _changed(d,felt,"launches") { _pulse(felt,THUD,1.0,"rocket") }
   if _changed(d,felt,"booms") {
      ;; Explosions fade with distance: a slam close by, nothing far off.
      def eye=d.get("eye",[0.0,0.0,0.0])
      def at=d.get("boom_at",eye)
      def f64 x=float(at[0])-float(eye[0]),z=float(at[2])-float(eye[2])
      def f64 near=1.0/(1.0+0.15*sqrt(x*x+z*z))
      if near>0.15 { _pulse(felt,SLAM,near,"boom") }
   }
   ;; Hazards: one knock on contact, not a buzz for as long as it lasts.
   if _rose(felt,"shocked",d.get("shocked",false)) { _pulse(felt,KNOCK,0.8,"shock") }
   if _rose(felt,"burning",float(d.get("burn",0.0))>0.0) { _pulse(felt,TAP,0.6,"burn") }
   if _changed(d,felt,"picked") { _pulse(felt,TICK,0.9,"pickup") }
   if _changed(d,felt,"warp") { _pulse(felt,TAP,0.8,"warp") }
   for cue in d.get("cues",[]) {
      if cue=="in" || cue=="bolt" { _pulse(felt,TICK,0.7,"reload") }
   }
}

fn _body(dict b,dict felt) {
   def bool ground=b.get("ground",false)
   ;; Landing: `land` is the impact share the controller keeps (0..1);
   ;; ordinary jumps stay quiet, a long drop is a thud.
   def f64 land=float(b.get("land",0.0))
   def bool impact=ground && land>0.35 && float(b.get("landing",1.0))<0.08
   if _rose(felt,"impact",impact) { _pulse(felt,land>0.7 ? THUD : KNOCK,land,"land") }
   if _rose(felt,"roll",float(b.get("roll",0.0))>0.0) { _pulse(felt,TAP,0.7,"roll") }
   if _rose(felt,"hook",b.get("hook",false)) { _pulse(felt,TICK,1.0,"hook") }
   if _rose(felt,"climb",float(b.get("mantle",0.0))>0.0) { _pulse(felt,TICK,0.6,"mantle") }
}

fn update(dict state,f64 dt) {
   "Send rumble for what changed since the last frame."
   gamepad.rumble_scale(tuning.pad_rumble)
   if !gamepad.live() { return }
   if !state.contains("felt") { state["felt"]=dict(32) }
   def felt=state["felt"]
   if state.get("garage",false) || state.get("inspect",{}).get("open",false) || state.get("wheel",{}).get("open",false) {
      _=gamepad.triggers([],[])
      return
   }
   if state.get("driving",false) {
      def road=state.get("drive_feedback",{})
      def f64 collision=float(road.get("impact",0.0)),bump=float(road.get("bump",0.0))
      if collision>0.10 { _pulse(felt,collision>0.62 ? SLAM : THUD,sqrt(collision),"chassis") }
      if _rose(felt,"kerb",bump>0.35) { _pulse(felt,TAP,bump,"kerb") }
      if _changed(road,felt,"shifts") { _pulse(felt,TICK,0.6,"shift") }
      if _rose(felt,"tyres",road.get("sliding",false)) { _pulse(felt,TICK,0.6,"tyres") }
      ;; Hold ABS feedback across individual wheel pulses. Release both
      ;; pedals in the air so touchdown has a distinct edge.
      def bool contact=int(road.get("ground",4))>0
      def f64 latch=road.get("abs",false) && contact ? 0.16 : high(0.0,float(felt.get("abs_time",0.0))-dt)
      if latch>0.0 && float(felt.get("abs_time",0.0))==0.0 { _pulse(felt,KNOCK,0.68,"abs") }
      felt["abs_time"]=latch
      if tuning.pad_triggers && tuning.pad_trigger_gain>0.0 && contact {
         def bool boost=float(road.get("nitro",0.0))>0.1
         def list r=_feel(boost ? [0x21,7,2,0] : [0x21,8,1,0],tuning.pad_trigger_gain,tuning.pad_trigger_feel)
         def list l=_feel(latch>0.0 ? [0x21,3,3,0] : [0x21,5,2,0],tuning.pad_trigger_gain,tuning.pad_trigger_feel)
         _=gamepad.triggers(r,l)
      } else { _=gamepad.triggers([],[]) }
      return
   }
   if state.get("player",{}).contains("steps") { _body(state["player"],felt) }
   if _changed(state,felt,"sprung") { _pulse(felt,KNOCK,0.8,"spring") }
   if state.contains("drill") { _weapon(state["drill"],felt)
      def pair=profile(state["drill"],tuning.pad_triggers,tuning.pad_trigger_gain,tuning.pad_trigger_feel)
      _=gamepad.triggers(pair[0],pair[1]) }
   def v=state.get("vitals",{})
   def f64 hurt=float(v.get("hurt",0.0))
   if hurt>float(felt.get("hurt",hurt))+0.2 { _pulse(felt,THUD,0.8,"hurt") }
   felt["hurt"]=hurt
   ;; Low health is told once, when it is reached; the screen says the rest.
   if _rose(felt,"weak",float(v.get("health",1.0))<0.25) { _pulse(felt,TAP,0.6,"heartbeat") }
}

;; Keep the shot at the mechanical break. Remain disarmed until the
;; finger retreats below the reset point, even when the axis jitters.
fn breakpoint(int held,int mode,bool latched) f64 {
   if latched { return 0.24 }
   if !tuning.pad_triggers || tuning.pad_trigger_gain<=0.0 || tuning.pad_rumble<=0.0 || !gamepad.playstation() { return 0.35 }
   if mode==13 { return 0.63 }
   if held==0 { return 0.44 }
   if held==2 || held==3 { return 0.56 }
   0.35
}

;; Scale one effect's strength and shape it for the chosen feel. Soft turns a
;; weapon sear into a gentle ramp starting just before the break; standard
;; keeps the designed break, firm lets it bite sooner.
fn _feel(list w,f64 gain,int feel) list {
   if gain<=0.0 || w.len!=4 { return [] }
   def list mode=w
   mut int start=int(mode[1]),strength=int(mode[2])
   if feel==0 {
      start=int(low(9,start))
      strength=int(mode[3])+(int(mode[2])-int(mode[1]))/2
      mode=[0x21,start,strength,0]
   } elif feel==2 {
      if int(mode[0])==0x21 { mode=[0x21,int(high(0,start-1)),int(mode[2]),0] }
      elif int(mode[0])==0x25 { mode=[0x25,start,int(high(start+1,int(mode[2])-1)),int(mode[3])] }
   }
   def int m=int(mode[0])
   def f64 shape=feel==2 ? 1.25 : (feel==0 ? 0.85 : 1.0)
   mut int b=1
   mut int c=0
   if m==0x21 {
      b=int(float(int(mode[2]))*gain*shape+0.5)
      if b<1 { b=1 } if b>8 { b=8 }
      return [0x21,int(low(9,int(mode[1]))),b,0]
   }
   if m==0x25 {
      c=int(float(int(mode[3]))*gain*shape+0.5)
      if c<1 { c=1 } if c>8 { c=8 }
      return [0x25,int(mode[1]),int(mode[2]),c]
   }
   if m==0x26 {
      b=int(float(int(mode[2]))*gain*shape+0.5)
      if b<1 { b=1 } if b>8 { b=8 }
      return [0x26,int(mode[1]),b,int(mode[3])]
   }
   []
}

fn profile(dict d,bool enabled,f64 gain=1.0,int feel=1) list {
   "Right and left adaptive trigger requests. Empty effects release the springs."
   if !enabled || gain<=0.0 || float(d.get("reload",0.0))>0.0 || float(d.get("draw",0.0))>0.30 { return [[],[]] }
   def int held=int(d.get("held",-1)),mode=int(d.get("mode",held))
   def bool gun=attach.is_gun(held)
   def tools=d.get("tools",[])
   def f64 charge=high(float(d.get("punt_charge",0.0))/1.2,d.get("charging",false) ? float(d.get("melee_charge",0.0))/0.9 : 0.0)
   if charge>0.0 { return [_feel([0x21,3,charge>=0.9 ? 3 : charge>=0.45 ? 2 : 1,0],gain,feel),[]] }
   if !gun { return [[],[]] }
   if mode==13 {
      if int(d.get("rockets",4))<=0 || float(d.get("rocket_wait",0.0))>0.0 { return [[],[]] }
      return [_feel([0x25,3,6,3],gain,feel),_feel([0x21,4,1,0],gain,feel)]
   }
   if held>=tools.len || int(tools[held].get("rounds",0))<=0 { return [[],[]] }
   def left=_feel([0x21,4,1,0],gain,feel)
   if held==0 { return [_feel([0x25,2,4,2],gain,feel),left] }
   if held==1 || held==attach.SMG { return [_feel([0x21,3,1,0],gain,feel),left] }
   [_feel([0x25,held==2 ? 2 : 3,5,held==2 ? 3 : 2],gain,feel),left]
}
