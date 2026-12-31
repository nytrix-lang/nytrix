;; CPU-only gallery pose regression. Exercises the scene's actual animation
;; update path, including the physics-owned dirty-node list, without Vulkan.
;; Run: NYTRIX_STD_CACHE=0 build/release/ny-full --run=jit --no-progress <file>
use core
use core.math.physics.storage as arena
use core.os.render.viewer.graphics.scene as scene

fn part_world_x(list parts,int idx) f64 {
   def p=parts.get(idx,0)
   if !is_dict(p) { return -1000000.0 }
   def m=p.get("model",0)
   if !is_list(m) || m.len<16 { return -1000000.0 }
   float(m.get(12,0.0))
}

def ptr world=arena.create(2)
assert(world,"gallery probe physics arena")
defer { arena.destroy(world) }
def g={
   "nodes":[
      {"name":"Actor","translation":[0.0,0.0,0.0],"children":[1,2]},
      {"name":"Shape A","translation":[1.0,0.0,0.0]},
      {"name":"Shape B","translation":[2.0,0.0,0.0]}
   ],
   "scenes":[{"nodes":[0]}],"scene":0,"animations":[]
}

def dict data={"gltf":g,"__skin_mats_cache":{}}
def list parts=[
   {"node_idx":0,"skin_idx":-1},
   {"node_idx":1,"skin_idx":-1},
   {"node_idx":2,"skin_idx":-1}
]

def dict state={
   "world":world,"ids":{1:5},"binding":{"clips":{},"arm":0,"ids":[0]},
   "player_pose":{0:{"node":0,"T":[0.0,0.0,0.0]}},
   "museum_live":true,"ragdoll":false,"walk":true,"exhibits":[],
   "replay_started":true,"pose_dump":""
}

def dict sc={"physics":state,"parts":parts,"gltf_data":data}
assert(scene.update_player_skin(sc),"first gallery pose")
def first=state.get("__gallery_dirty_nodes",[])
assert(first.len==1 && int(first[0].get("node",-1))==1,"first dirty node")
assert(sc.get("geometry_revision",0)==1,"first revision")
def changed=state.get("__gallery_changed_nodes",[])
assert(changed.len==2,"first changed pose includes one joint and one physics node")
assert(!state.get("player_pose",{}).contains("__nodes"),"gallery overrides do not mutate player pose")
assert(abs(part_world_x(parts,1)-1.0)<0.00001,"first actor world transform")
assert(scene.update_player_skin(sc),"repeat gallery pose")
assert(__ffi_untag_ptr(first)==__ffi_untag_ptr(state.get("__gallery_dirty_nodes",0)),"reuse dirty node list")
assert(__ffi_untag_ptr(changed)==__ffi_untag_ptr(state.get("__gallery_changed_nodes",0)),"reuse changed node list")
assert(sc.get("geometry_revision",0)==2,"second revision")

;; A play/edit state swap shallow-clones its physics dictionary. Both share
;; cached scratch containers but consume them synchronously in each update.
def actor=dict_clone(state)
actor["player_pose"]={0:{"node":0,"T":[3.0,0.0,0.0]}}
sc["physics"]=actor
assert(scene.update_player_skin(sc),"cloned actor gallery pose")
assert(!actor.get("player_pose",{}).contains("__nodes"),"cloned actor pose remains independent")
assert(abs(part_world_x(parts,1)-4.0)<0.00001,"cloned actor moved world transform")
sc["physics"]=state
assert(scene.update_player_skin(sc),"original gallery restored")
assert(abs(part_world_x(parts,1)-1.0)<0.00001,"original actor world transform restored")

;; Replacing actors with the same count must not keep the previous IDs.
state["ids"]={2:5}
_=state.delete("player_parts")
assert(scene.update_player_skin(sc),"new actor same count")
def next=state.get("__gallery_dirty_nodes",[])
assert(next.len==1 && int(next[0].get("node",-1))==2,"same count, new ID source")
assert(__ffi_untag_ptr(next)!=__ffi_untag_ptr(first),"new dirty list on source switch")
assert(abs(part_world_x(parts,2)-2.0)<0.00001,"new actor world transform")

;; Growing and shrinking the same ID map exercises the count guard.
def ids=state["ids"]
ids[1]=7
assert(scene.update_player_skin(sc),"actor added")
assert(state.get("__gallery_dirty_nodes",[]).len==2,"dirty cache grows")
_=ids.delete(1)
assert(scene.update_player_skin(sc),"actor removed")
assert(state.get("__gallery_dirty_nodes",[]).len==1,"dirty cache shrinks")
print("SCENE-GALLERY-POSE-CACHE-OK")
