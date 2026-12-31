;; Scene-owned identity. Stable IDs are two 32-bit words. Local indices and
;; kind form an injective low word within each canonical glTF source.
module core.os.render.viewer.graphics.scene.identity(bind, id, entity, active_scene, clear, snapshot, restore)
use core
use core.math.hash as hash

mut any active_scene=nil

fn id(int source,int kind,int index) int {
   if kind<1 || kind>15 || index<0 || index>=268435456 { return 0 }
   ((source&0x7fffffff)<<32) | (kind<<28) | index
}

fn bind(dict scene) {
   active_scene=scene
   if scene.contains("guid") { return }
   def data=scene.get("gltf_data",{})
   def g=data.get("gltf",{})
   ;; Regeneration replaces the transient memory URL, not the logical scene.
   def source=hash.xxh32(to_str(scene.get("procedural_spec",scene.get("gltf_path",""))))
   scene["namespace"]=source
   scene["guid"]=id(source,11,int(data.get("scene_index",g.get("scene",0))))
   mut kind=2
   for key in ["nodes","meshes","materials","textures","cameras","skins","animations","images","buffers","scenes"] {
      mut i=0
      for item in g.get(key,[]) {
         item["_ny_guid"]=id(source,kind,i)
         i+=1
      }
      kind+=1
   }
}

fn entity(dict scene,int node) int {
   if node<0 { return 0 }
   def obj=scene.get("gltf_data",{}).get("gltf",{}).get("nodes",[]).get(node,{})
   int(obj.get("_ny_guid",0))
}

fn clear() { active_scene=nil }

fn _deep(any x) any {
   if is_list(x) {
      mut out=[]
      for item in x { out=out.append(_deep(item)) }
      return out
   }
   if is_dict(x) {
      mut out={}
      for key in x.keys() { out[key]=_deep(x.get(key)) }
      return out
   }
   x
}

fn snapshot(dict scene) dict {
   "Deep copy of a scene's data (nodes, materials, identities) for undo or play-mode restore."
   _deep(scene)
}

fn restore(dict scene, dict snap) dict {
   "Replace the scene's contents in place from a snapshot; the snapshot stays reusable."
   mut old=[]
   for key in scene.keys() { old=old.append(key) }
   for key in old { dict_remove(scene,key) }
   for key in snap.keys() { scene[key]=_deep(snap.get(key)) }
   scene
}
