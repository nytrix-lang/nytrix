;; Bounded CPU-only memory probe: the real lab's physics and first-person
;; controller run without the renderer's per-frame collection boundary.
;; Default: solver must not grow. Other modes isolate pose allocation churn.
;; NY_MEM_MODE=walk|no_pose|follow|collect|roundtrip, NY_MEM_FRAMES=...
;; For collect, opt in with NYTRIX_HEAP_COLLECT=1: the renderer normally owns
;; frame collection, and a deliberately no-draw loop must call mode 0 itself.
use core
use core.os.render.viewer.base.shared.frameheap as frameheap
use core.common as cmn
use core.math.parse.3d.gltf as gltf
use core.os.render.viewer.engine.assets.museum as museum
use core.os.render.viewer.play.museum.session as session
use core.os.render.viewer.engine.world.parts.physics as physics
use core.math.physics.world as world
use core.math.physics.solver as solver

def str requested=cmn.env_trim("NY_MEM_MODE")
def str mode=requested.len>0 ? requested : "solver"
def int frames=cmn.env_int_clamped("NY_MEM_FRAMES",1500,100,7500)
def int rss0=int(__heap_collect(20))
mut dict data=session.load(museum.lab)
data["scene_index"]=museum.embedded_scene
def group=gltf.gltf_to_mesh_group_indexed(data,0,0)
def parts=group.get("parts",[])
assert(parts.len>0,"lab scene loaded")

fn report(str tag,int frame) {
   print("MEM",tag,frame,"rss_kib",int(__heap_collect(20)),"young_bytes",int(__heap_collect(17)),
      "old_bytes",int(__heap_collect(18)),"tracked_objects",int(__heap_collect(22)),
      "tracked_bytes",int(__heap_collect(23)),"gc",int(__heap_collect(10)))
}

report("loaded",0)

if mode=="solver" {
   def state=world.build(data,parts,true,{})
   def ptr w=state["world"]
   report("built",0)
   def int stable=int(__heap_collect(20))
   for i in range(frames) {
      assert(solver.step(w),"solver frame")
      if (i+1)%500==0 { report("solver",i+1) }
   }
   assert(int(__heap_collect(20))-stable<8192,"solver memory plateau")
   print("MEM-CHECKSUM",solver.checksum(w))
   world.release(state)
} elif mode=="roundtrip" {
   mut int first_release=0
   for i in range(4) {
      def state=world.build(data,parts,true,{})
      assert(state.contains("world"),"roundtrip build")
      report("round-built",i)
      for step in range(120) { assert(solver.step(state["world"]),"roundtrip step") }
      world.release(state)
      report("round-released",i)
      def int resident=int(__heap_collect(20))
      if i==0 { first_release=resident }
      else { assert(resident-first_release<8192,"world build/release memory plateau") }
   }
} else {
   mut dict scene={}
   scene["gltf_data"]=data scene["parts"]=parts scene["physics_source"]=parts
   scene["practice"]=false scene["play_view"]=true
   _=physics.command(scene,"play")
   assert(scene.contains("physics") && scene["physics"].contains("world"),"play scene")
   assert(physics.command(scene,mode=="follow" ? "follow" : "walk").len>0,"player camera")
   if mode=="no_pose" { scene["physics"]["binding"]={} }
   report("player-built",0)
   def int stable=int(__heap_collect(20))
   mut int rss_before_tail=0
   mut dict sim={"yaw":0.0,"pitch":0.0}
   if mode=="collect" {
      _=__heap_collect(0)
      assert(int(__heap_collect(21))==1,"enable NYTRIX_HEAP_COLLECT=1 for collection probe")
   }
   def int started=ticks()
   for i in range(frames) {
      _=physics.advance(scene,1.0/60.0)
      physics.constrain(scene,sim,0.0,1.6,0.0,1.0/60.0)
      if mode=="collect" { frameheap.finish() }
      if i+1==frames-500 { rss_before_tail=int(__heap_collect(20)) }
      if (i+1)%500==0 { report(mode,i+1) }
   }
   print("MEM-TIME",mode,"frames",frames,"milliseconds",float(ticks()-started)*0.000001)
   if mode=="no_pose" { assert(int(__heap_collect(20))-stable<8192,"unposed controller memory plateau") }
   if mode=="collect" && frames>=1500 {
      assert(int(__heap_collect(10))>=2,"frame collector ran")
      ;; The allocator can keep freed pages resident even after successful
      ;; sweeps, especially under AOT. Check the managed bytes still pending
      ;; collection, and report RSS separately without treating it as live.
      def int pending=int(__heap_collect(17))+int(__heap_collect(18))
      assert(int(__heap_collect(23))>134217728 && pending<100663296,
         "pose temporary heap is reclaimed")
      print("MEM-RECLAIMED","tracked_bytes",int(__heap_collect(23)),
         "pending_bytes",pending,"rss_growth_last_500_kib",int(__heap_collect(20))-rss_before_tail)
   }
   def dict state=scene["physics"]
   if mode!="no_pose" {
      ;; The player keeps the displayed pose and short interpolation
      ;; history; older samples belong to the frame collector.
      def dict owner=state["binding"]
      def dict player=state["player"]
      def int current=state.get("player_pose",{}).len
      def int previous=owner.get("previous",{}).len
      def int outgoing=player.get("outgoing",{}).len
      print("MEM-POSE","current",current,"previous",previous,"outgoing",outgoing)
      assert(current>0 && current<128 && previous<128 && outgoing<128,
         "bounded retained player pose history")
   }
   print("MEM-CHECKSUM",solver.checksum(state["world"]))
   world.release(scene["physics"])
}

report("released",frames)
print("MEM-DELTA",int(__heap_collect(20))-rss0)
0
