;; Weapon, movement and impact sounds of the practice range. Everything is
;; synthesized once when the range loads, so no file is read and no clip is
;; built during play.
module core.os.render.viewer.engine.world.foley(prepare,update,close,render)
use core
use core.os.render.viewer.engine.world.practice as tuning
use core.math (sqrt,abs)
use core.os.sound.backend as audio
use core.os.render.viewer.engine.world.synth as synth
use core.os.render.viewer.engine.world.effects as effects
use core.os.render.viewer.engine.world.acoustics as acoustics
use core.common as cmn

mut dict _foley_bank={}
mut bool _foley_tried=false
mut int _foley_roll=7

fn render() dict {
   "Build the clips without opening a device."
   {"shots":[[synth.shot(0,0),synth.shot(0,1),synth.shot(0,2)],[synth.shot(1,0),synth.shot(1,1),synth.shot(1,2)],[synth.shot(2,0),synth.shot(2,1)],[synth.shot(3,0),synth.shot(3,1)]],
      "out":synth.service(0,41),"in":synth.service(1,43),"bolt":synth.service(2,47),"dry":synth.service(3,53),
      "steel":synth.plate(554.0,0.66,59),"dirt":synth.thud(120.0,2600.0,38.0,0.20,61),
      "brass":[synth.casing(0),synth.casing(1),synth.casing(2)],"hit":synth.marker(71),
      "palm":synth.thud(88.0,900.0,34.0,0.18,73),"cloth":synth.swish(0.30,350.0,1500.0,79),"spring":synth.spring(),"rush":synth.swish(0.50,260.0,1100.0,83),
      "push":synth.thud(92.0,1400.0,30.0,0.16,89),"flap":synth.swish(0.22,480.0,2100.0,97),"boom":[synth.boom(0),synth.boom(1)],
      "clunk":[synth.clunk(0),synth.clunk(1),synth.clunk(2)],"crate":[synth.crate(0),synth.crate(1)],"whoosh":synth.whoosh(0.30,101),"chime":synth.chime(103)}
}

fn prepare() {
   "Build every clip while the range loads without opening the audio device early."
   if _foley_tried || os()=="web" { return }
   _foley_tried=true
   _foley_bank=render()
}

fn _vary() f64 {
   _foley_roll=(_foley_roll*1103515245+12345)&0x7fffffff
   float((_foley_roll>>9)&0xfff)/4095.0
}

;; At the ear, through the room (acoustics.ny); the plain mixer if the
;; spatial path is unavailable.
fn _local(any clip,f64 gain,f64 pitch=1.0,f64 pan=0.0,f64 send=0.6) {
   if !acoustics.play_local(clip,gain*tuning.mix_gain,pitch,pan,send) { audio.play(clip,pitch,gain*tuning.mix_gain,false,pan) }
}

fn _play(str name,f64 gain,f64 pitch=1.0,f64 pan=0.0) { _local(_foley_bank[name],gain,pitch,pan) }

;; At a world point: occlusion, air, head cues and the room.
fn _at(any clip,list p,f64 gain,f64 pitch=1.0,f64 radius=0.25,f64 near=3.0) {
   if !acoustics.play(clip,p,gain*tuning.mix_gain,pitch,radius,1.0,false,near) { audio.play(clip,pitch,gain*tuning.mix_gain,false,0.0) }
}

;; Volume and side of a world point for the ear at `eye`.
fn _heard(list eye,list right,list p) list {
   def f64 x=float(p[0])-float(eye[0]),y=float(p[1])-float(eye[1]),z=float(p[2])-float(eye[2])
   def f64 far=sqrt(x*x+y*y+z*z)+0.001
   [1.0/(1.0+0.16*far),0.65*(x*float(right[0])+z*float(right[2]))/far]
}

fn _weapon(dict d,dict heard) {
   def int held=int(d["held"]),shots=int(d.get("shots",0))
   def eye=d.get("eye",[0.0,0.0,0.0]),right=d.get("right",[1.0,0.0,0.0])
   if shots!=int(heard.get("shots",shots)) && held>=0 && held<4 {
      def takes=_foley_bank["shots"][held]
      ;; The shot fills whatever room the shooter stands in.
      _local(takes[shots%takes.len],held==1 ? 0.32 : (held==0 ? 0.44 : 0.52),0.97+0.06*_vary(),0.03,1.0)
      ;; Pellets land together. One voice stands for the pattern.
      mut bool steel=false,wall=false
      for hit in d.get("impacts",[]) {
         if (hit["steel"] && steel) || (!hit["steel"] && wall) { continue }
         if hit["steel"] { steel=true _at(_foley_bank["steel"],hit["p"],0.32,0.94+0.14*_vary()) }
         else { wall=true _at(_foley_bank["dirt"],hit["p"],0.26,0.90+0.24*_vary()) }
      }
   }
   heard["shots"]=shots
   def int score=int(d.get("score",0))
   if score>int(heard.get("score",score)) { _play("hit",0.16,1.0+0.025*_vary()) }
   heard["score"]=score
   def int swings=int(d.get("swings",0)),warp=int(d.get("warp",0)),carry=int(d.get("carry",0))
   if swings!=int(heard.get("swings",0)) {
      _play("whoosh",0.16,0.92+0.14*_vary())
      if d.get("contact_sound",false) { _play("palm",0.19,0.84+0.09*_vary()) }
   }
   ;; Katana: a thin, high whistle for the cut (lower and longer for a
   ;; heavy one) and a bright steel bite where it lands.
   def int blades=int(d.get("blades",0)),bites=int(d.get("blade_hits",0))
   if blades!=int(heard.get("blades",0)) {
      def f64 hh=float(d.get("blade_heavy",0.0))
      _play("whoosh",0.20+0.06*hh,1.38-0.22*hh+0.10*_vary())
      _play("flap",0.07,1.55+0.12*_vary())
      if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] blade",blades,"heavy",hh) }
   }
   if bites!=int(heard.get("blade_hits",0)) {
      _play("steel",0.14,1.70+0.12*_vary())
      _play("palm",0.15,0.92+0.08*_vary())
      if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] blade bite",bites) }
   }
   heard["blades"]=blades heard["blade_hits"]=bites
   if warp!=int(heard.get("warp",0)) { _play("rush",0.19,0.76) _play("spring",0.08,0.82) }
   if carry!=int(heard.get("carry",0)) { _play("spring",0.09,carry>0 ? 1.35 : 0.85) }
   heard["swings"]=swings heard["warp"]=warp heard["carry"]=carry
   ;; A barrel going off carries across the whole range: a gentler fall
   ;; with distance than small sounds, and its side follows the blast.
   def int booms=int(d.get("booms",0))
   if booms!=int(heard.get("booms",booms)) {
      def at=d.get("boom_at",eye)
      def takes=_foley_bank["boom"]
      if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] boom at",at) }
      ;; A blast is a big source: wide (half of it still heard round a
      ;; corner edge) and loud out to 12 m before it falls off.
      _at(takes[booms%takes.len],at,0.80,0.95+0.08*_vary(),1.2,12.0)
   }
   heard["booms"]=booms
   ;; Magazine out, magazine in, bolt home: where the hands do it.
   for cue in d.get("cues",[]) {
      if cue=="out" { _play("out",0.22,1.0,-0.08) _play("cloth",0.08,1.05,-0.1) }
      elif cue=="in" { _play("in",0.29,1.0,-0.05) _play("palm",0.07,1.3) }
      elif cue=="bolt" { _play("bolt",0.24,held==0 ? 1.12 : 0.92,0.05) }
   }
   ;; Whatever fell or was thrown, by how hard it landed.
   ;; One dominant collision per material per tick. Stacks of crates
   ;; settling together should not saturate the mixer.
   ;; Suppress initial scene-settling knocks right after map entry.
   if int(heard.get("_settle",0))>=45 {
      def loudest={}
      for knock in d.get("loose",{}).get("knocks",[]) {
         def key=knock[0]
         if float(knock[1])>float(loudest.get(key,0.55)) { loudest[key]=knock[1] }
      }
      for key in dict_keys(loudest) {
         def knock=[key,loudest.get(key)]
         def str kind=to_str(knock[0])
         def f64 hard=float(knock[1])<6.0 ? float(knock[1]) : 6.0
         if kind=="target" { _play("steel",0.035*hard,0.62+0.08*_vary()) _play("dirt",0.03*hard,0.7) }
         elif kind=="barrel" { _play("steel",0.022*hard,0.42+0.06*_vary()) _local(_foley_bank["clunk"][int(_vary()*2.99)],0.05*hard,0.66+0.1*_vary()) }
         elif kind=="tool" { _local(_foley_bank["clunk"][int(_vary()*2.99)],0.05*hard,0.90+0.16*_vary()) }
         else { _local(_foley_bank["crate"][int(_vary()*1.99)],0.045*hard,0.90+0.18*_vary()) }
      }
   }
   if held!=int(heard.get("held",held)) {
      _play("cloth",0.16,1.15)
      if held>=0 { _play("bolt",0.10,1.25) }
   }
   heard["held"]=held
   ;; A pull on an empty magazine clicks before the reload begins.
   if held>=0 && int(d["tools"][held]["rounds"])==0 && int(heard.get("rounds",1))>0 { _play("dry",0.12) }
   heard["rounds"]=held>=0 ? int(d["tools"][held]["rounds"]) : 1
   if effects.bounces()>0 {
      ;; Loudness follows the strike; each hop is softer and a little higher.
      def f64 strike=effects.bounce_speed()
      def takes=_foley_bank["brass"]
      _local(takes[int(_vary()*2.99)],0.014+0.012*(strike<4.0 ? strike : 4.0),0.92+0.14*_vary(),0.22,0.3)
   }
}

fn _body(dict b,dict heard) {
   def bool hook=b.get("hook",false)
   if hook!=heard.get("hook",false) {
      if hook { _play("spring",0.23,1.22) _play("rush",0.15,1.15) }
      else { _play("bolt",0.14,1.35) }
      heard["hook"]=hook
   }
   def bool air=!b["ground"],roll=float(b["roll"])>0.0,climb=float(b["mantle"])>0.0
   ;; Jump: the shoe pushes off the floor, then the clothes catch the air.
   if air && b["launched"] && !heard.get("air",false) {
      _play("push",0.15,0.92+0.12*_vary())
      _play("flap",0.06,0.95+0.15*_vary())
   }
   if roll && !heard.get("roll",false) { _play("rush",0.20,0.92+0.1*_vary()) _play("palm",0.13) }
   if climb && !heard.get("climb",false) { _play("palm",0.18,1.05) _play("cloth",0.085,0.85) }
   def bool scramble=float(b.get("scramble",0.0))>0.4
   def int beat=climb || !air ? -1 : scramble ? int(float(b.get("scramble_time",0.0))*5.4) :
   abs(float(b.get("wall",0.0)))>0.1 ? int(float(b.get("wall_cycle",0.0))*2.0) : -1
   if beat>=0 && beat!=int(heard.get("wall_beat",-1)) {
      _play("push",0.092,1.12+0.08*_vary(),scramble ? 0.0 : float(b["wall"])*0.25)
   }
   heard["wall_beat"]=beat
   heard["air"]=air heard["roll"]=roll heard["climb"]=climb
}

fn update(dict state) {
   "Play what changed on this character since the last frame."
   if _foley_bank.len==0 || !state.get("player",{}).contains("steps") { return }
   if !state.contains("heard") { state["heard"]=dict(16) }
   def heard=state["heard"]
   heard["_settle"]=int(heard.get("_settle",0))+1
   _body(state["player"],heard)
   def int sprung=int(state.get("sprung",0))
   if sprung!=int(heard.get("sprung",sprung)) { _play("spring",0.34,0.97+0.06*_vary()) }
   heard["sprung"]=sprung
   if state.contains("drill") {
      _weapon(state["drill"],heard)
      ;; A pickup chimes; a new checkpoint chimes a fourth lower.
      def d=state["drill"]
      def int picked=int(d.get("picked",0)),post=int(d.get("checkpoint",-1))
      if picked!=int(heard.get("picked",picked)) { _play("chime",0.30,post!=int(heard.get("post",post)) ? 0.75 : 1.0) }
      heard["picked"]=picked heard["post"]=post
      ;; A crate's latch clunks open and its reward chimes; a locked door
      ;; rattles once per approach.
      def int opened=int(d.get("crates_opened",0)),rattles=int(d.get("door_rattles",0))
      if opened!=int(heard.get("opened",opened)) {
         _play("bolt",0.36,0.62+0.05*_vary())
         _play("chime",0.24,1.26)
         if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] crate",opened) }
      }
      if rattles!=int(heard.get("rattles",rattles)) {
         _play("dry",0.30,0.55+0.05*_vary())
         _play("push",0.20,0.70)
         if cmn.env_truthy("NY_FOLEY_TRACE") { print("[foley] locked door",rattles) }
      }
      heard["opened"]=opened heard["rattles"]=rattles
   }
}

fn close() {
   ;; Stop the mixer first. Its thread reads these buffers.
   if audio.is_ready() { audio.shutdown() }
   acoustics.close()
   for clip in _foley_bank.get("brass",[]) { synth.release(clip) }
   for name in ["out","in","bolt","dry","steel","dirt","hit","palm","cloth","spring","rush","push","flap"] {
      if _foley_bank.contains(name) { synth.release(_foley_bank[name]) }
   }
   for takes in _foley_bank.get("shots",[]) { for clip in takes { synth.release(clip) } }
   for clip in _foley_bank.get("boom",[]) { synth.release(clip) }
   for clip in _foley_bank.get("clunk",[]) { synth.release(clip) }
   for clip in _foley_bank.get("crate",[]) { synth.release(clip) }
   if _foley_bank.contains("whoosh") { synth.release(_foley_bank["whoosh"]) }
   _foley_bank={}
   _foley_tried=false
}
