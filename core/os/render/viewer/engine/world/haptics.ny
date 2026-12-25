;; Controller rumble for play. Like foley, it watches counters and flags
;; the simulation already keeps (shots, swings, landings, hurt) and turns
;; each change into one pulse. Nothing here touches the simulation.
;; strong = low-frequency motor (weight, thuds), weak = high-frequency
;; motor (snap, ticks, buzz).
module core.os.render.viewer.engine.world.haptics(update)
use core
use core.math (sqrt,abs)
use core.math.physics.bvh (low,high)
use core.os.render.viewer.engine.world.pad as gamepad
use core.os.render.viewer.engine.world.practice as tuning

;; Per held tool: [strong, weak, ms] for one shot.
fn _kick(int held) list {
   if held==0 { return [0.30,0.55,70] }
   if held==1 { return [0.22,0.45,55] }
   if held==2 { return [0.75,0.60,130] }
   if held==3 { return [0.55,0.80,110] }
   [0.25,0.40,60]
}

fn _weapon(dict d,dict felt) {
   def int held=int(d.get("held",-1)),shots=int(d.get("shots",0))
   if shots!=int(felt.get("shots",shots)) && held>=0 && held<4 {
      def k=_kick(held)
      gamepad.rumble(float(k[0]),float(k[1]),int(k[2]),"shot")
   }
   felt["shots"]=shots
   def int score=int(d.get("score",0))
   if score>int(felt.get("score",score)) { gamepad.rumble(0.0,0.30,45,"hit") }
   felt["score"]=score
   def int swings=int(d.get("swings",0))
   if swings!=int(felt.get("swings",swings)) {
      def f64 heavy=float(d.get("hit_heavy",0.0))
      if d.get("contact_sound",false) { gamepad.rumble(0.45+0.5*heavy,0.35+0.2*heavy,int(80.0+90.0*heavy),"strike") }
      else { gamepad.rumble(0.0,0.12+0.15*heavy,40,"swing") }
   }
   felt["swings"]=swings
   ;; A full melee or punt charge ticks once so the hand knows to let go.
   def f64 charge=float(d.get("melee_charge",0.0))
   def bool ready=d.get("charging",false) && charge>=0.9
   if ready && !felt.get("ready",false) { gamepad.rumble(0.0,0.35,50,"charged") }
   felt["ready"]=ready
   def bool punt_ready=float(d.get("punt_charge",0.0))>=1.2
   if punt_ready && !felt.get("punt_ready",false) { gamepad.rumble(0.0,0.35,50,"charged") }
   felt["punt_ready"]=punt_ready
   def int punts=int(d.get("punts",0))
   if punts!=int(felt.get("punts",punts)) {
      def f64 p=(float(d.get("punt_power",1.0))-1.0)/3.0
      gamepad.rumble(0.35+0.6*p,0.40,int(90.0+120.0*p),"punt")
   }
   felt["punts"]=punts
   ;; A rocket leaving the Launcher: a heavy, short shove.
   def int launches=int(d.get("launches",0))
   if launches!=int(felt.get("launches",launches)) { gamepad.rumble(0.75,0.45,150,"rocket") }
   felt["launches"]=launches
   def int booms=int(d.get("booms",0))
   if booms!=int(felt.get("booms",booms)) {
      def eye=d.get("eye",[0.0,0.0,0.0])
      def at=d.get("boom_at",eye)
      def f64 x=float(at[0])-float(eye[0]),z=float(at[2])-float(eye[2])
      def f64 near=1.0/(1.0+0.08*sqrt(x*x+z*z))
      gamepad.rumble(near,0.5*near,int(160.0+240.0*near),"boom")
   }
   felt["booms"]=booms
   if d.get("shocked",false) { gamepad.rumble(0.35,0.80,60,"shock") }
   elif float(d.get("burn",0.0))>0.0 { gamepad.rumble(0.10,0.30,60,"burn") }
   def int picked=int(d.get("picked",0))
   if picked!=int(felt.get("picked",picked)) { gamepad.rumble(0.12,0.45,90,"pickup") }
   felt["picked"]=picked
   def int warp=int(d.get("warp",0))
   if warp!=int(felt.get("warp",warp)) { gamepad.rumble(0.2,0.5,90,"warp") }
   felt["warp"]=warp
   for cue in d.get("cues",[]) {
      if cue=="in" { gamepad.rumble(0.15,0.25,40,"reload") }
      elif cue=="bolt" { gamepad.rumble(0.10,0.35,35,"reload") }
   }
}

fn _body(dict b,dict felt) {
   def bool ground=b.get("ground",false)
   ;; Landing: land is the impact share the controller keeps (0..1).
   def f64 land=float(b.get("land",0.0))
   def bool impact=ground && land>0.24 && float(b.get("landing",1.0))<0.08
   if impact && !felt.get("impact",false) { gamepad.rumble(0.25+0.65*land,0.15+0.25*land,int(70.0+110.0*land),"land") }
   felt["impact"]=impact
   def bool roll=float(b.get("roll",0.0))>0.0
   if roll && !felt.get("roll",false) { gamepad.rumble(0.35,0.20,110,"roll") }
   felt["roll"]=roll
   def bool hook=b.get("hook",false)
   if hook && !felt.get("hook",false) { gamepad.rumble(0.15,0.45,60,"hook") }
   felt["hook"]=hook
   def bool climb=float(b.get("mantle",0.0))>0.0
   if climb && !felt.get("climb",false) { gamepad.rumble(0.20,0.10,60,"mantle") }
   felt["climb"]=climb
   ;; Wall run: a light tap on each foot strike.
   def int beat=ground || abs(float(b.get("wall",0.0)))<=0.1 ? -1 : int(float(b.get("wall_cycle",0.0))*2.0)
   if beat>=0 && beat!=int(felt.get("wall_beat",-1)) { gamepad.rumble(0.08,0.18,35,"wall") }
   felt["wall_beat"]=beat
   ;; A slide keeps a low buzz that follows the speed.
   if ground && float(b.get("slide",0.0))>0.0 {
      def f64 vx=float(b.get("vx",0.0)),vz=float(b.get("vz",0.0))
      def f64 fast=low(1.0,sqrt(vx*vx+vz*vz)/12.0)
      gamepad.rumble(0.05+0.10*fast,0.08+0.14*fast,60,"slide")
   }
}

fn update(dict state,f64 dt) {
   "Send rumble for what changed since the last frame."
   gamepad.rumble_scale(tuning.pad_rumble)
   if !gamepad.live() { return }
   if !state.contains("felt") { state["felt"]=dict(16) }
   def felt=state["felt"]
   if state.get("player",{}).contains("steps") { _body(state["player"],felt) }
   def int sprung=int(state.get("sprung",0))
   if sprung!=int(felt.get("sprung",sprung)) { gamepad.rumble(0.40,0.30,110,"spring") }
   felt["sprung"]=sprung
   if state.contains("drill") { _weapon(state["drill"],felt) _feel(state["drill"]) }
   def v=state.get("vitals",{})
   def f64 hurt=float(v.get("hurt",0.0))
   if hurt>float(felt.get("hurt",hurt))+0.2 { gamepad.rumble(0.90,0.60,220,"hurt") }
   felt["hurt"]=hurt
   ;; Low health beats in the pad: a soft double thud, faster as it drops.
   def f64 health=float(v.get("health",1.0))
   if health<0.35 {
      def f64 gap=0.95-0.4*(0.35-health)/0.35
      def f64 since=float(felt.get("beat",0.0))+dt
      if since>=gap { gamepad.rumble(0.22,0.0,70,"heartbeat") felt["beat"]=0.0 } else { felt["beat"]=since }
   }
}

;; Adaptive trigger feel, stated every frame. R2 fires: each gun breaks
;; its own way, the Relay buzzes at its fire rate once pulled past the
;; take-up, and an empty or reloading gun goes slack. Charged melee and
;; the gravity punt stiffen as they build. L2 aims against a light spring.
;; Modes: 0x21 resistance, 0x25 trigger break, 0x26 vibration. Forces
;; sit in the lower half of the 0..8 range: full force tired the fingers.
fn _feel(dict d) {
   if !tuning.pad_triggers { gamepad.triggers([],[]) return }
   def int held=int(d.get("held",-1))
   mut list right=[]
   mut list left=[]
   def bool gun=held>=0 && held<4
   def tools=d.get("tools",[])
   def bool loaded=gun && held<tools.len && int(tools[held].get("rounds",0))>0 && float(d.get("reload",0.0))<=0.0
   if float(d.get("punt_charge",0.0))>0.0 {
      def f64 c=low(1.0,float(d.get("punt_charge",0.0))/1.2)
      right=[0x21,1,1+int(4.0*c),0]
   } elif gun && int(d.get("mode",held))==13 {
      ;; Launcher: a long, stiff pull that breaks late while a rocket is ready.
      if int(d.get("rockets",4))>0 && float(d.get("rocket_wait",0.0))<=0.0 { right=[0x25,2,8,5] }
   } elif gun && loaded {
      if held==0 { right=[0x25,4,6,3] }
      elif held==1 { right=[0x26,3,3,11] }
      elif held==2 { right=[0x25,3,7,5] }
      else { right=[0x25,5,7,4] }
   } elif !gun && d.get("charging",false) {
      def f64 c=low(1.0,float(d.get("melee_charge",0.0))/0.9)
      right=[0x21,2,1+int(4.0*c),0]
   }
   if gun { left=[0x21,2,held==3 ? 2 : 1,0] }
   gamepad.triggers(right,left)
}
