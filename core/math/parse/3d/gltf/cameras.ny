;; Append a root-level camera without changing existing node indices or binary chunks.
module core.math.parse.3d.gltf.cameras(save_copy)
use core
use core.math.bin (u32le, p32le)
use core.math.parse.data.json (json_decode, json_encode)
use core.math.parse.3d.gltf.shared as shared
use core.os (file_read, file_write, file_exists, file_remove)
use core.os.path as path
use core.str as str

fn save_copy(str source, str dest, int scene_index, dict lens, list matrix) bool {
   "Write a new glTF/GLB with an additional active viewpoint. Keep external URI bases intact."
   if source.len == 0 || matrix.len != 16 || file_exists(dest) { return false }
   def input = file_read(source)
   if is_err(input) { return false }
   def str raw = unwrap(input)
   def binary = raw.len >= 20 && u32le(raw,0) == 0x46546C67
   def ext = binary ? ".glb" : ".gltf"
   if !str.endswith(str.lower(dest), ext) { return false }
   def size = binary ? u32le(raw,12) : raw.len
   if binary && (size+20 > raw.len || u32le(raw,16) != 0x4E4F534A) { return false }
   def payload = binary ? shared._gltf_copy_bytes(raw,20,size) : raw
   mut doc = json_decode(payload)
   if !is_dict(doc) { return false }
   if path.dirname(source) != path.dirname(dest) {
      for field in ["buffers", "images"] {
         for item in doc.get(field, []) {
            def uri = to_str(item.get("uri", ""))
            if uri.len > 0 && !str.startswith(uri, "data:") { return false }
         }
      }
   }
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
   mut out = json_encode(doc)
   if binary {
      while out.len % 4 != 0 { out += " " }
      def tail = shared._gltf_copy_bytes(raw,size+20,raw.len-size-20)
      def total = 20 + out.len + tail.len
      if total > 4294967295 { return false }
      out = str.join(["glTF",p32le(2),p32le(total),p32le(out.len),"JSON",out,tail], "")
      if out.len != total { return false }
   }
   def result = file_write(dest,out)
   if is_err(result) { return false }
   if int(unwrap(result)) != out.len {
      def discarded = file_remove(dest)
      return false
   }
   true
}
