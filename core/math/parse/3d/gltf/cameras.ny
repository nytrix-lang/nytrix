;; Append a root-level camera without changing existing node indices or binary chunks.
module core.math.parse.3d.gltf.cameras(save_copy)
use core
use core.math.parse.3d.gltf.copies as copies

fn save_copy(str source, str dest, int scene_index, dict lens, list matrix) bool {
   "Write a new glTF/GLB with an additional active viewpoint. Keep external URI bases intact."
   if matrix.len != 16 { return false }
   def file = copies.read_source(source,dest)
   if file.len == 0 { return false }
   def doc = file.get("doc")
   mut scenes = doc.get("scenes", [])
   if scene_index < 0 || scene_index >= scenes.len { return false }
   mut scene = scenes[scene_index]
   mut nodes = doc.get("nodes", [])
   mut cameras = doc.get("cameras", [])
   def name = to_str(lens.get("name", "Saved camera"))
   def node = {"name": name, "matrix": matrix, "camera": cameras.len}
   scene["nodes"] = scene.get("nodes", []).append(nodes.len)
   mut extra = scene.get("extras", {})
   if !is_dict(extra) { return false }
   extra["defaultCamera"] = name
   scene["extras"] = extra
   scenes[scene_index] = scene
   doc["scene"] = scene_index
   doc["scenes"] = scenes
   doc["nodes"] = nodes.append(node)
   doc["cameras"] = cameras.append(lens)
   copies.write_copy(file)
}
