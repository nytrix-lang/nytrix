;; Authored viewpoints in the active glTF scene, independent of the UI backend.
module core.os.render.viewer.engine.shots(catalog, resolve, for_clip, resolve_node, hotkey, save)
use core
use core.str as str
use core.math
use core.os (file_exists)
use core.math.parse.3d.gltf.cameras as writer
use core.math.parse.3d.gltf.source as source
use core.os.render.viewer.graphics.scene.camera as camera
use core.math.parse.3d.gltf as gltf

fn _caption(str name) str {
   ;; Display a generated Cam_NN_Name without repeating the shortcut number.
   if name.len>7 && str.startswith(name,"Cam_") && str.str_slice(name,6,7)=="_" &&
   str.find("0123456789",str.str_slice(name,4,5))>=0 && str.find("0123456789",str.str_slice(name,5,6))>=0 {
      return str.str_slice(name,7,name.len).replace("_"," ")
   }
   name
}

fn catalog(any data, any cached=0) dict {
   "Collect named camera instances once per load. Scene extras can nominate a default."
   if !is_dict(data) { return {} }
   def g = data.get("gltf", {})
   def scenes = g.get("scenes", [])
   def idx = int(data.get("scene_index", g.get("scene", 0)))
   def scene = scenes.get(idx, {})
   def extra = scene.get("extras", {})
   def preferred = is_dict(extra) ? to_str(extra.get("defaultCamera", "")) : ""
   def views = is_list(cached) ? cached : gltf.gltf_camera_count(data) > 0 ? gltf.gltf_camera_instances(data) : []
   mut names = []
   mut labels = []
   mut initial = views.len == 1 ? 0 : -1
   mut i = 0
   while i < views.len {
      def inst = views.get(i)
      def name = to_str(inst.get("name", ""))
      def raw = name.len > 0 ? name : "Camera " + to_str(i + 1)
      names = names.append(raw)
      labels = labels.append(_caption(raw))
      if preferred.len > 0 && name == preferred { initial = i }
      i += 1
   }
   mut scene_names = []
   i = 0
   while i < scenes.len {
      scene_names = scene_names.append(to_str(scenes.get(i).get("name", "Scene " + to_str(i + 1))))
      i += 1
   }
   {"views": views, "names": names, "labels": labels, "initial": initial, "scenes": scene_names, "scene": idx}
}

fn for_clip(dict book,any data,int index) int {
   "Find an exact authored camera name. Ignore missing hints and navigation commands."
   if index<0 || !is_dict(data) { return -1 }
   def clip=data.get("gltf",{}).get("animations",[]).get(index,0)
   if !is_dict(clip) || !is_dict(clip.get("extras",0)) { return -1 }
   def hint=clip["extras"].get("camera",0)
   if !is_str(hint) || hint=="" { return -1 }
   def names=book.get("names",[])
   for i in range(names.len) {
      if names[i]==hint { return i }
   }
   -1
}

fn resolve(dict book, int current, str query) int {
   "Resolve a case-insensitive name, one-based number or relative navigation command."
   def names = book.get("names", [])
   if names.len == 0 { return -1 }
   def q = str.lower(str.strip(query))
   if q == "next" { return current + 1 >= names.len ? 0 : current + 1 }
   if q == "prev" { return current <= 0 ? names.len - 1 : current - 1 }
   if q == "default" { return int(book.get("initial", -1)) }
   mut i = 0
   while i < names.len {
      if q == str.lower(names.get(i)) || q == to_str(i + 1) { return i }
      i += 1
   }
   def labels=book.get("labels",[])
   i=0
   while i<labels.len {
      if q==str.lower(labels[i]) { return i }
      i+=1
   }
   -1
}

fn resolve_node(dict book,int node) int {
   if node<0 { return -1 }
   def views=book.get("views",[])
   for i in range(views.len) {
      if int(views.get(i,{}).get("node_idx",-1))==node { return i }
   }
   -1
}

fn hotkey(dict book, int slot) int {
   "Slots are one-based. Missing slots defer to the host's normal shortcuts."
   slot >= 1 && slot <= 9 && slot <= book.get("views", []).len ? slot - 1 : -1
}

fn save(dict mesh, dict book, dict state, str destination="") str {
   "Export a non-destructive sibling copy, preserving the original scene and animation."
   def src = to_str(mesh.get("gltf_path", ""))
   def ext = str.endswith(str.lower(src), ".glb") ? ".glb" : ".gltf"
   if src.len <= ext.len { return "" }
   ;; A generated scene has no original disk directory. Explicit exports
   ;; are ordinary files, not paths in the transient source namespace.
   def prefix = (source.is_memory(src) ? to_str(mesh.get("scene_name","Museum")) : str.str_slice(src,0,src.len-ext.len)) + ".camera"
   mut dest = destination
   if dest.len == 0 {
      dest = prefix + ext
      mut n = 2
      while file_exists(dest) {
         dest = prefix + "-" + to_str(n) + ext
         n += 1
      }
   }
   def name = "Saved camera " + to_str(book.get("views", []).len + 1)
   def frame = camera.gltf_frame(mesh, state, name)
   if frame.len == 0 { return "" }
   def ok = writer.save_copy(src, dest, int(book.get("scene", 0)), frame.get("lens"), frame.get("matrix"))
   ok ? dest : ""
}
