;; Scene-owned identity. Stable IDs are two 32-bit words. Local indices and
;; kind form an injective low word within each canonical glTF source.
module core.os.ui.render.framework.scenes(bind, id, entity, active_scene, clear)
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
   def source=hash.xxh32(to_str(scene.get("gltf_path","")))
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
