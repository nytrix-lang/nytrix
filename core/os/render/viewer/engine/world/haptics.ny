;; Controller rumble for play. Like foley, it watches counters and flags
;; the simulation already keeps (shots, swings, landings, hurt) and turns
;; each change into one short pulse. Nothing here touches the simulation.
;;
;; Feel: quiet and informative, never a buzz. Every cue picks from one
;; small palette (tick, tap, knock, thud, slam) scaled by how much it
;; matters; nothing rumbles continuously, and a cue repeating faster than
;; its own gap (full-auto fire, reload clicks) is felt once per gap.
;; strong = low-frequency motor (weight), weak = high-frequency motor (snap).
;; The pad adds a base gain and the practice slider on top (engine/world/pad).
module core.os.render.viewer.engine.world.haptics(update)
use core
use core.os.render.viewer.engine.world.attachments as attach
use core.math (sqrt,abs)
use core.math.physics.bvh (low,high)
use core.os.render.viewer.engine.world.pad as gamepad
use core.os.render.viewer.engine.world.practice as tuning

;; The palette as [strong, weak, ms]. A cue scales it by `k` (0..1).
def int TICK=0
def int TAP=1
def int KNOCK=2
def int THUD=3
def int SLAM=4

fn _shape(int kind) list {
   if kind==TICK { return [0.0,0.22,28] }
   if kind==TAP { return [0.10,0.30,40] }
   if kind==KNOCK { return [0.28,0.32,60] }
   if kind==THUD { return [0.45,0.30,90] }
   [0.62,0.38,130]
}

;; The shortest gap between two of the same cue, in ns.
fn _gap(str tag) int {
   if tag=="shot" { return 70000000 }
   if tag=="reload" || tag=="hit" { return 90000000 }
   if tag=="land" || tag=="strike" { return 150000000 }
   40000000
}

fn _pulse(dict felt,int kind,f64 k,str tag) {
   def int now=ticks()
   def str key="at_"+tag
   if now-int(felt.get(key,0))<_gap(tag) { return }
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
   elif held==1 || held==attach.SMG { _pulse(felt,TICK,1.0,"shot") }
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
   if state.get("player",{}).contains("steps") { _body(state["player"],felt) }
   if _changed(state,felt,"sprung") { _pulse(felt,KNOCK,0.8,"spring") }
   if state.contains("drill") { _weapon(state["drill"],felt) _feel(state["drill"]) }
   def v=state.get("vitals",{})
   def f64 hurt=float(v.get("hurt",0.0))
   if hurt>float(felt.get("hurt",hurt))+0.2 { _pulse(felt,THUD,0.8,"hurt") }
   felt["hurt"]=hurt
   ;; Low health: a soft single beat, a little faster as it drops.
   def f64 health=float(v.get("health",1.0))
   if health<0.25 {
      def f64 gap=1.4-0.4*(0.25-health)/0.25
      def f64 since=float(felt.get("beat",0.0))+dt
      if since>=gap { _pulse(felt,TAP,0.5,"heartbeat") felt["beat"]=0.0 } else { felt["beat"]=since }
   }
}

;; Adaptive trigger feel, stated every frame. R2 fires: each gun breaks
;; its own way, the Relay hums faintly at its fire rate past the take-up,
;; and an empty or reloading gun goes slack. Charged melee and the gravity
;; punt stiffen gently as they build. L2 aims against the lightest spring.
;; Modes: 0x21 resistance, 0x25 trigger break, 0x26 vibration. Forces stay
;; in the low third of the 0..8 range: a light break, never a fight.
fn _feel(dict d) {
   if !tuning.pad_triggers { gamepad.triggers([],[]) return }
   def int held=int(d.get("held",-1))
   mut list right=[]
   mut list left=[]
   def bool gun=attach.is_gun(held)
   def tools=d.get("tools",[])
   def bool loaded=gun && held<tools.len && int(tools[held].get("rounds",0))>0 && float(d.get("reload",0.0))<=0.0
   if float(d.get("punt_charge",0.0))>0.0 {
      def f64 c=low(1.0,float(d.get("punt_charge",0.0))/1.2)
      right=[0x21,1,1+int(2.0*c),0]
   } elif gun && int(d.get("mode",held))==13 {
      ;; Launcher: a longer pull that breaks late while a rocket is ready.
      if int(d.get("rockets",4))>0 && float(d.get("rocket_wait",0.0))<=0.0 { right=[0x25,2,8,3] }
   } elif gun && loaded {
      if held==0 { right=[0x25,4,6,2] }
      elif held==1 || held==attach.SMG { right=[0x26,3,1,11] }
      elif held==2 { right=[0x25,3,7,3] }
      else { right=[0x25,5,7,3] }
   } elif !gun && d.get("charging",false) {
      def f64 c=low(1.0,float(d.get("melee_charge",0.0))/0.9)
      right=[0x21,2,1+int(2.0*c),0]
   }
   if gun { left=[0x21,2,1,0] }
   gamepad.triggers(right,left)
}
