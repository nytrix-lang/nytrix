;; Common path discovery for supported model files.
module core.math.parse.3d.gltf.source_paths(logical_path, available, model_entry)
use core
use core.str as str
use core.os.fs as fs
use core.os.path as path

fn logical_path(str file) str {
   file
}

fn available(str file) bool {
   fs.is_file(file)
}

fn model_entry(str file) str {
   def str model=logical_path(file)
   def str ext=str.lower(path.extname(model))
   if ext!=".glb" && ext!=".gltf" && ext!=".fbx" && ext!=".obj" && ext!=".stl" && ext!=".ply" && ext!=".dae" { return "" }
   available(model) ? model : ""
}
