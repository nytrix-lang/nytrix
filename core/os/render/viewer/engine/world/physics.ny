;; Runtime adapter. Only the editor knows about commands and wall-clock time.
module core.os.render.viewer.engine.world.physics(look,command,advance,constrain,playing,edit)
use core
use core.str as str
use core.math.physics.storage as st
use core.math.physics.instances as instances
use core.math.parse.3d.gltf as gltf
use core.math.physics.world as world
use core.math.physics.replay as tape
use core.math.physics.solver as solver
use core.math.physics.character as mover
use core.math.physics.trace as cast
use core.math.physics.reaction as reaction
use core.math.physics.bvh (read_f,low,high)

fn playing(any scene) bool {
   if !is_dict(scene) { return false }
   def state = scene.get("physics", 0)
   is_dict(state) && bool(state.get("playing", false))
}

fn _stats(dict state,int start) {
   def ptr w=state.get("world")
   mut awake,asleep=0,0
   mut a=st.body(1)
   while a<=st.body(st.body_count(w)) {
      if read_f(w,a+6)>0.0 {
         if read_f(w,a+14)>0.0 { asleep+=1 } else { awake+=1 }
      }
      a+=st.BODY
   }
   state["active"]=awake state["sleeping"]=asleep
   state["contacts"]=st.contact_count(w)
   if state.get("react",false) { state["brace"]=reaction.effort(w) }
   state["frame"]=int(read_f(w,3))
   state["ms"]=float(ticks()-start)*0.000001
}

fn _tick(dict state) bool {
   def ptr w=state.get("world")
   if state.get("recording",false) { return tape.record(state.get("tape")) }
   solver.step(w)
}

fn advance(dict scene,f64 dt) bool {
   def state=scene.get("physics",0)
   if !is_dict(state) || !state.get("playing",false) { return false }
   mut clock=float(state.get("clock",0.0))+low(0.1,high(0.0,dt))*float(state.get("rate",1.0))
   def start=ticks()
   def step=1.0/60.0
   mut changed=false
   while clock>=step {
      if !_tick(state) {
         state["playing"]=false state["recording"]=false state["error"]="Contact or tape capacity exceeded"
         break
      }
      changed=true
      clock-=step
   }
   state["clock"]=clock
   if changed { _stats(state,start) }
   changed
}

fn look(dict state,f64 x,f64 y,f64 z,f64 weight) bool {
   "Use the same quantized input for live edits and playback."
   if !(weight>=0.0 && weight<=1.0) { return false }
   def track=state.get("recording",false) ? state.get("tape") : 0
   tape.input(state.get("world",0),track,tape.Look,int(weight*1000.0+0.5),x,y,z)
}

fn command(dict scene,str action,int count=1) str {
   "Lazy scene construction keeps ordinary camera and material renders free of physics overhead."
   mut state=scene.get("physics",{})
   def data=scene.get("gltf_data",0)
   if !is_dict(data) { return "Load a glTF scene first" }
   if action=="stop" {
      if !state.get("edit_world",0) { return "Already stopped" }
      scene["physics"]=world.end_play(state)
      return "Edit state restored"
   }
   if action=="reset" {
      world.release(state)
      scene["physics"]={}
      if scene.contains("original_parts") {
         scene["parts"]=scene.get("original_parts")
         for part in scene.get("parts") {
            if part.contains("editor_visible") { part["visible"]=part.get("editor_visible") }
         }
      }
      scene["copies"]=[] scene["physics_edits"]={}
      scene["instance"]=0
      scene["node_drafts"]={}
      return "Reset"
   }
   if action=="toggle" { return command(scene,playing(scene) ? "pause" : "play",1) }
   if action=="pause" { state["playing"]=false return "Paused" }
   if action=="fly" { state["walk"]=false return "Fly camera" }
   def rebuild=action=="ragdoll" || action=="rebuild"
   if !state.contains("world") || rebuild {
      ;; Uploaded primitives can be batched, skinned or stripped of CPU pointers.
      ;; Reacquire the original indexed glTF stream once per editable scene.
      if !scene.contains("physics_source") {
         def group=gltf.gltf_to_mesh_group_indexed(data,0,0)
         if !is_dict(group) { return "Missing CPU geometry" }
         scene["physics_source"]=group.get("parts",[])
      }
      def original=scene.get("physics_source",[])
      def edits=scene.get("physics_edits",{})
      def copies=scene.get("copies",[])
      def parts=instances.expand(original,edits,copies,false)
      if parts.len==0 { return "Missing CPU geometry" }
      def next=world.build(data,parts,action=="ragdoll",edits)
      if !next.contains("world") { return to_str(next.get("error","Could not bind scene or skin")) }
      if !scene.contains("original_parts") {
         scene["original_parts"]=scene.get("parts",[])
         for part in scene.get("original_parts") { part["editor_visible"]=part.get("visible",true) }
      }
      scene["parts"]=instances.expand(scene.get("original_parts"),edits,copies,true)
      world.release(state)
      state=next
      state["has_torso"]=reaction.chest(state.get("world"))>0
      scene["physics"]=state
   }
   if action=="play" || action=="step" || action=="start" || action=="ragdoll" || action=="record" {
      if !state.get("edit_world",0) {
         def copy=world.begin_play(state)
         if !copy.get("world",0) { return "Could not allocate simulation snapshot" }
         scene["physics"]=copy
         state=copy
      }
   }
   def ptr w=state.get("world")
   def start=ticks()
   if action=="colliders" || action=="bvh" || action=="hide" {
      state["debug"]=action=="colliders" ? 1 : action=="bvh" ? 2 : 0
      return "Overlay "+action
   }
   if action=="walk" {
      if !st.geometry(w) { return "No static geometry" }
      state["walk"]=true
      return "Walk camera"
   }
   def track=state.get("recording",false) ? state.get("tape") : 0
   if action=="nudge" || action=="impulse" || action=="impact" || action=="shot" {
      if !reaction.chest(w) { return "Bind a rig with a chest first" }
      def hard=action=="impact" || action=="shot"
      if !tape.input(w,track,tape.Nudge,0,hard ? -12.0 : 4.0,hard ? 0.0 : 1.5,hard ? 18.0 : 6.0) { return "Torso input rejected" }
      return hard ? "Torso impact" : "Torso impulse"
   }
   if action=="push" || action=="drop" {
      def drop=action=="drop"
      if !tape.input(w,track,tape.Push,0,0.0,drop ? -5.0 : 0.0,drop ? 0.0 : 1.0) { return "Rig input rejected" }
      return drop ? "Rig drop" : "Rig push"
   }
   if action=="grab" || action=="release" || action=="override" {
      if !state.get("react",false) { return "Enable reactive pose first" }
      if action=="override" {
         if !tape.input(w,track,tape.Override,count) { return "Override rejected" }
         return count<0 ? "Automatic response" : reaction.states[count]
      }
      if !tape.input(w,track,tape.Tether,0,action=="grab" ? 1.0 : 0.0) { return "Hand input rejected" }
      return action=="grab" ? "Hand pinned" : "Hand released"
   }
   if action=="react" || action=="drive" {
      def reactive=action=="react"
      if !state.get("ragdoll",false) { return "Bind a ragdoll first" }
      if reactive && !reaction.chest(w) { return "Bind a rig with a chest first" }
      def on=!state.get(action,false)
      if !tape.input(w,track,reactive ? tape.React : tape.Drive,0,on ? 1.0 : 0.0) { return "Motor input rejected" }
      state["react"]=reactive && on
      state["drive"]=!reactive && on
      if reactive { return on ? "Reactive pose on" : "Reactive pose off" }
      return on ? "Pose drive on" : "Pose drive off"
   }
   if action=="record" {
      def fresh=tape.begin(w)
      if !fresh { return "Tape allocation failed" }
      tape.release(state.get("tape",0))
      state["tape"]=fresh
      state["recording"]=true state["playing"]=true
      return "Recording"
   }
   if action=="replay" {
      if tape.pending(state.get("tape",0)) { return "Step once to record pending inputs" }
      state["recording"]=false state["playing"]=false
      def result=tape.play(state.get("tape",0))
      _stats(state,start)
      if result<0 { return "No recording" }
      if result>0 { return "Diverged on tick "+to_str(result) }
      return "Verified "+to_str(tape.length(state.get("tape")))+" ticks / "+to_str(solver.checksum(w))
   }
   if action=="step" {
      state["playing"]=false
      mut i=0
      while i<count && i<36000 {
         if !_tick(state) { return "Contact or tape capacity exceeded" }
         i+=1
      }
   } elif action=="play" || action=="ragdoll" || action=="start" { state["playing"]=true }
   elif action!="rebuild" { return "Unknown physics command" }
   _stats(state,start)
   "Frame "+to_str(state.get("frame"))+" / "+to_str(st.body_count(w))+" bodies / "+to_str(state.get("contacts"))+" contacts"
}

fn constrain(dict scene,dict sim,f64 px,f64 py,f64 pz,f64 dt) {
   def state=scene.get("physics",0)
   if !is_dict(state) { return }
   def tree=state.get("tree",0)
   if !tree || !state.get("walk",false) { return }
   def q=st.scratch(state.get("world"))
   def s=high(1e-8,float(scene.get("fit_scale",1.0)))
   def x,y,z=float(scene.get("fit_tx",0.0)),float(scene.get("fit_ty",0.0)),float(scene.get("fit_tz",0.0))
   def vy=high(-15.0,float(state.get("vy",0.0))-9.81*dt)
   def grounded=mover.move(q,tree,(px-x)/s,(py-y)/s-1.42,(pz-z)/s,
      (float(sim.get("cam_x",px))-px)/s,vy*dt,(float(sim.get("cam_z",pz))-pz)/s,0.18,1.2)
   state["vy"]=grounded ? 0.0 : vy
   sim["cam_x"]=x+cast.position(q,0)*s
   sim["cam_y"]=y+(cast.position(q,1)+1.42)*s
   sim["cam_z"]=z+cast.position(q,2)*s
   sim["vy"]=0.0
}

fn edit(dict scene,int idx,str action,dict settings) str {
   "Commit a rigid node edit atomically. Keep the prior world if classification fails."
   if scene.get("physics",{}).get("edit_world",0) { return "Stop playback before editing rigid bodies" }
   def nodes=scene.get("gltf_data",{}).get("gltf",{}).get("nodes",[])
   def old=scene.get("physics_edits",{})
   def copies=scene.get("copies",[])
   if idx<0 || idx>=nodes.len+copies.len { return "Choose a mesh node" }
   def source=idx<nodes.len ? idx : int(copies.get(idx-nodes.len).get("source"))
   def node=nodes.get(source,{})
   if !node.contains("mesh") || node.contains("skin") { return "Choose a rigid mesh node" }
   def edits=dict_clone(old)
   def config=dict_clone(settings)
   mut id=idx
   if action=="spawn" {
      id=nodes.len+copies.len
      def updated=clone(copies)
      scene["copies"]=updated.append({"source":source,"id":id})
      config["mode"]=1 config["hidden"]=false
      config["y"]=float(config.get("y",0.0))+1.0
      config["z"]=float(config.get("z",0.0))+1.2
   } elif action=="hide" { config["hidden"]=true }
   elif action=="show" { config["hidden"]=false }
   edits[id]=config
   scene["physics_edits"]=edits
   def result=command(scene,"rebuild",1)
   if !str.startswith(result,"Frame") {
      scene["copies"]=copies scene["physics_edits"]=old
   } else { scene["last_edit"]=id }
   result
}
