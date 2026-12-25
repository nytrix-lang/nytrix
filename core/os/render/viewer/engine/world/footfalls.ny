module core.os.render.viewer.engine.world.footfalls(prepare,update,close,synthesize)
use core
use core.os.render.viewer.engine.world.practice as tuning
use core.math (sin,exp)
use core.os.sound.backend as audio
use core.os.sound.source as source
use core.os.render.viewer.engine.world.synth as synth
use core.os.render.viewer.engine.game as game
use core.str (str_contains,lower)
use core.os.render.viewer.engine.world.surfaces as surfaces
use core.common as cmn
use core.os.render.viewer.engine.world.acoustics as acoustics

;; Steps play at the ear through the room, so halls answer them.
fn _step(any clip,f64 pitch,f64 gain,f64 pan) {
   if !acoustics.play_local(clip,gain,pitch,pan,0.45) { audio.play(clip,pitch,gain,false,pan) }
}

mut list clips=[]
mut dict _fall_soft={}
mut bool attempted=false

fn synthesize(int variant) list {
   ;; Low heel resonance, a delayed toe contact and filtered sole noise.
   def ptr pcm=malloc(9600)
   mut int seed=31+variant
   mut f64 grain=0.0
   for i in range(4800) {
      def f64 t=float(i)/24000.0
      seed=(seed*16807)%2147483647
      grain+=0.19*(float(seed)/1073741824.0-1.0-grain)
      def f64 heel=sin(6.2831853*((77.0+float(variant)*3.0)*t+0.71*(1.0-exp(-65.0*t))))
      def f64 u=t-0.037
      def f64 toe=u>0.0 ? sin(694.0*u)*exp(-45.0*u) : 0.0
      def f64 env=(1.0-exp(-650.0*t))*(1.0-t*5.0)
      def f64 sample=env*((heel+grain*0.78)*exp(-29.0*t)+0.33*toe)
      store16(pcm,int(14000.0*sample),i*2)
   }
   source.make_memory_source(pcm,9600,1,24000,16)
}

fn prepare() {
   if os()=="web" { return }
   if !attempted {
      attempted=true
      clips=[synthesize(0),synthesize(1),synthesize(2)]
      for kind in ["grass","sand","rock","water","metal","wood"] { _fall_soft[kind]=[synth.footstep(kind,0),synth.footstep(kind,1),synth.footstep(kind,2)] }
   }
}

fn update(dict b,bool outdoors=false,dict gltf={}) {
   ;; Bind the scene's surface table every frame (a length check), so shots
   ;; read it before the first step.
   _=surfaces.of(gltf,-1)
   def int count=int(b["steps"])
   def bool impact=float(b["landing"])<0.08 && float(b["land"])>0.24
   def bool first=!b.contains("heard")
   def bool play=!first && (count!=int(b.get("heard",0)) || (impact && !b.get("impact",false)))
   b["heard"]=count
   b["impact"]=impact
   if first || !play || !b["ground"] || float(b["slide"])>0.0 || os()=="web" { return }
   def f64 gain=impact ? 0.16 : (b["low"] ? 0.036 : 0.068+0.033*float(b["stride"]))
   mut str kind=!outdoors ? surfaces.of(gltf,int(b.get("surface_id",-1))) : (float(b.get("water_depth",0.0))>0.04 ? "water" : game.surface(float(b["x"]),float(b["y"])-0.18,float(b["z"])))
   ;; Built floors on the island, and every floor in a hall, are read from the
   ;; node under the foot: plates ring, decks thump, the rest stays stone.
   if outdoors && (kind=="stone" || kind=="grass" || kind=="sand") {
      def int o=int(b.get("surface_id",-1))
      def list nodes=gltf.get("nodes",[])
      if kind=="stone" || (o>=0 && o<nodes.len && !str_contains(lower(to_str(nodes[o].get("name",""))),"landscape")) { kind=surfaces.of(gltf,o) }
   }
   if cmn.env_truthy("NY_STEP_TRACE") {
      def int o=int(b.get("surface_id",-1))
      def list nodes=gltf.get("nodes",[])
      print("[step]",kind,"owner",o,o>=0 && o<nodes.len ? to_str(nodes[o].get("name","")) : "")
   }
   prepare()
   if clips.len==0 { return }
   if _fall_soft.contains(kind) {
      ;; Alternate feet left and right, never the same take twice.
      _step(_fall_soft[kind][count%3],(impact ? 0.80 : 0.93)+0.026*float(count%5),gain*tuning.mix_gain*(kind=="water" ? 1.6 : 1.4),(count&1)==0 ? -0.09 : 0.09)
      return
   }
   _step(clips[count%3],impact ? 0.78 : 0.91+0.018*float(count%5),gain*tuning.mix_gain,(count&1)==0 ? -0.07 : 0.07)
}

fn close() {
   if clips.len>0 {
      if audio.is_ready() { audio.shutdown() }
      for clip in clips { free(clip[1]["ptr"]) }
      for kind in ["grass","sand","rock","water","metal","wood"] { if _fall_soft.contains(kind) { for clip in _fall_soft[kind] { synth.release(clip) } } }
      _fall_soft={}
      clips=[]
   }
   attempted=false
}
