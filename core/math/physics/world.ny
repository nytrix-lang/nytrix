;; Scene-owned collision resources. Dictionary access is confined to import,
;; editing and the render boundary. The solver receives just one arena pointer.
module core.math.physics.world(build,release,pose,attach,own,begin_play,end_play)
use core
use core.math.physics.solver as solver
use core.math.physics.storage as arena
use core.math.physics.instances as instances
use core.math.physics.bvh as tri
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.sdf as sdf
use core.math.physics.collider as collider
use core.math.physics.ragdoll as rig
use core.math.physics.replay as tape

fn own(dict state,str key,any resource,any copy,any drop,any activate=0) bool {
   "Own an application resource with explicit copy/release hooks. activate restores borrowed links after a play-state switch."
   if key.len==0 || state.contains(key) || !resource || !copy || !drop { return false }
   for item in state.get("owned_resources",[]) { if item[0]==key { return false } }
   state[key]=resource
   state["owned_resources"]=state.get("owned_resources",[]).append([key,copy,drop,activate])
   if activate { activate(resource) }
   true
}

fn _release_resources(dict state) {
   def items=state.get("owned_resources",[])
   state["owned_resources"]=[]
   mut int i=items.len
   while i>0 {
      i-=1
      def item=items[i],drop=item[2]
      def resource=state.get(item[0],0)
      state[item[0]]=0
      if resource && drop { drop(resource) }
   }
}

fn _activate_resources(dict state) {
   for item in state.get("owned_resources",[]) {
      def activate=item[3]
      if activate { activate(state.get(item[0],0)) }
   }
}

fn begin_play(dict edit) dict {
   if edit.get("edit_world",0) { return edit }
   def copy=arena.snapshot(edit.get("world",0))
   if !copy { return {} }
   def state=dict_clone(edit)
   state["physics_worker"]=0
   state["world"]=copy
   state["edit_world"]=edit
   state["tape"]=0
   state["lines"]=0
   state["recording"]=false
   state["clock"]=0.0
   ;; Transient simulations are created on demand by the active play state.
   ;; Keep suspended edit arenas out of its release list.
   state["auxiliary_worlds"]=[]
   ;; A dictionary clone alone aliases editable cells and GPU/physics owners.
   ;; Only copied resources belong to the play state; failed copies unwind
   ;; without destroying the edit state's owners or borrowed collision links.
   state["owned_resources"]=[]
   for item in edit.get("owned_resources",[]) {
      def copier=item[1]
      def resource=copier(edit.get(item[0],0))
      if !resource {
         _release_resources(state)
         arena.destroy(copy)
         _activate_resources(edit)
         return {}
      }
      state[item[0]]=resource
      state["owned_resources"]=state["owned_resources"].append(item)
   }
   _activate_resources(state)
   state
}

fn _release_dynamic(dict state) {
   solver.release_worker(state.get("physics_worker",0))
   state["physics_worker"]=0
   _release_resources(state)
   def auxiliary=state.get("auxiliary_worlds",[])
   state["auxiliary_worlds"]=[]
   for item in auxiliary {
      arena.destroy(item.get("arena",0))
      item["arena"]=0
   }
   tape.release(state.get("tape",0))
   if state.get("lines",0) { free(state.get("lines")) state["lines"]=0 }
   arena.destroy(state.get("world",0))
   state["tape"]=0 state["world"]=0 state["playing"]=false
}

fn end_play(dict state) dict {
   def edit=state.get("edit_world",0)
   if !is_dict(edit) { return state }
   _release_dynamic(state)
   state["edit_world"]=0
   state["tree"]=0 state["hulls"]=[] state["fields"]={}
   _activate_resources(edit)
   edit
}

fn release(dict state) {
   if state.get("edit_world",0) { release(end_play(state)) return }
   _release_dynamic(state)
   tri.destroy(state.get("tree",0))
   for hull in state.get("hulls",[]) { tri.destroy(hull) }
   sdf.release(state.get("fields",{}))
   state["tape"]=0 state["world"]=0 state["tree"]=0 state["hulls"]=[]
   state["playing"]=false
}

fn attach(dict state,list parts,int idx,int mode,dict settings) int {
   "One rigid body per glTF node, including material-split primitives."
   def ptr w=state.get("world")
   def ptr q=arena.scratch(w)
   def ptr p=collider.centered(parts,q)
   if !p { return 0 }
   def requested=to_str(settings.get("shape","auto"))
   def kind=requested=="sdf" ? arena.FIELD : requested=="hull" ? arena.HULL : collider.classify(p,q)
   def ptr field=kind==arena.FIELD ? sdf.bake(state.get("fields"),p,36) : 0
   def ptr hull=kind==arena.HULL ? p : 0
   if hull { state["hulls"]=state.get("hulls").append(p) } else { tri.destroy(p) }
   def id=arena.add_body(w,mode,kind,read_f(q,0),read_f(q,1),read_f(q,2),read_f(q,3),read_f(q,4),read_f(q,5),
      float(settings.get("mass",1.0)),float(settings.get("friction",0.65)),float(settings.get("bounce",0.0)),field,hull)
   if !id { return 0 }
   def a=arena.resolve(w,id)
   write_f(w,a+31,settings.get("sensor",false) ? 1.0 : 0.0)
   write_f(w,a+37,read_f(q,6))
   write_f(w,a+41,float(idx))
   memcpy(w+(a+42)*8,w+a*8,24)
   id
}

fn build(dict data,list parts,bool ragdoll,dict edits,bool streamed=false) dict {
   "Partition once, using optional node motion metadata. Static meshes remain exact."
   def nodes=data.get("gltf",{}).get("nodes",[])
   ;; Most primitives are static. Avoid allocating default dictionaries and
   ;; mode records for each primitive on every resident-world rebuild.
   def empty={}
   mut fixed=list(parts.len)
   mut active_skin=rig.preferred_skin(data)
   mut groups=dict(64)
   mut order=[]
   mut settings=dict(64)
   for part in parts {
      def idx=int(part.get("node_idx",-1))
      ;; Spawned copies have synthetic IDs past the source node table.
      def node=idx>=0 && idx<nodes.len ? nodes[idx] : empty
      def bool skinned=is_dict(node) && node.contains("skin")
      if ragdoll && skinned {
         ;; A multi-scene GLB can have a different rig in each scene.
         if active_skin<0 { active_skin=int(node.get("skin")) }
         if active_skin==int(node.get("skin")) { continue }
      }
      def extras=node.get("extras",empty)
      def meta=is_dict(extras) ? extras : empty
      ;; The controlled skin follows a swept capsule or the ragdoll.
      ;; Baking its T-pose here leaves an invisible obstacle at the origin.
      if skinned && meta.get("playerSkin",false) && !edits.contains(idx) { continue }
      ;; Decoration that the body passes through (sign lettering).
      if meta.get("collide",true)==false && !edits.contains(idx) { continue }
      mut config=edits.get(idx,meta.get("physics",0))
      if !config && !edits.contains(idx) && !meta.contains("physics") && meta.contains("test") {
         def mode=instances.base_mode(node)
         if mode!=arena.STATIC { config={"mode":mode} }
      }
      if !is_dict(config) || int(config.get("mode",0))==arena.STATIC {
         fixed=fixed.append(part)
      } else {
         if !is_list(groups.get(idx,0)) {
            order=order.append(idx) settings[idx]=config groups[idx]=[part]
         } else { groups[idx]=groups[idx].append(part) }
      }
   }
   ;; A streamed scene can consist entirely of the player at load time.
   ;; Reserve an empty attachment root so the first terrain chunks have
   ;; the same lifetime and query path as authored static geometry.
   mut ptr tree=collider.from_parts(fixed,64,false)
   if !tree && streamed && fixed.len==0 { tree=tri.create(1) }
   def ptr w=arena.create(64+order.len,tree,4,55.0,1.0)
   if !w { tri.destroy(tree) return {"error":"Arena exhausted"} }
   mut state={"world":w,"tree":tree,"fields":sdf.cache(),"hulls":[],"ids":{},"ragdoll":ragdoll}
   def ids=state.get("ids")
   for idx in order {
      def config=settings.get(idx)
      def id=attach(state,groups.get(idx),idx,int(config.get("mode")),config)
      if !id { release(state) return {"error":"Invalid collider on node "+to_str(idx)} }
      ids[idx]=id
   }
   if ragdoll && (active_skin<0 || rig.bind(w,data,active_skin)==0) { release(state) return {"error":"Missing skin"} }
   state
}

fn pose(ptr w,dict mats) {
   "Apply a world delta to fresh glTF world matrices, preserving bind scale and pivot."
   if arena.joint_count(w)>0 { rig.pose(w,mats) }
   mut a=arena.body(1)
   while a<=arena.body(arena.body_count(w)) {
      def m=mats.get(int(read_f(w,a+41)),0)
      if read_f(w,a+45)==0.0 && is_list(m) && m.len>=16 {
         def x,y,z,s=read_f(w,a+23),read_f(w,a+24),read_f(w,a+25),read_f(w,a+26)
         mut k=0
         while k<16 {
            def u=float(m[k])-(k==12 ? read_f(w,a+42) : 0.0)
            def v=float(m[k+1])-(k==12 ? read_f(w,a+43) : 0.0)
            def t=float(m[k+2])-(k==12 ? read_f(w,a+44) : 0.0)
            def i,j,l=2.0*(y*t-z*v),2.0*(z*u-x*t),2.0*(x*v-y*u)
            m[k]=u+s*i+y*l-z*j+(k==12 ? read_f(w,a) : 0.0)
            m[k+1]=v+s*j+z*i-x*l+(k==12 ? read_f(w,a+1) : 0.0)
            m[k+2]=t+s*l+x*j-y*i+(k==12 ? read_f(w,a+2) : 0.0)
            k+=4
         }
      }
      a+=arena.BODY
   }
}
