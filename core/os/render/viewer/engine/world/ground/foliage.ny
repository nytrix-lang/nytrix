;; Native procedural asset adapter for Engine. Unlike the interactive foliage
;; lab, this produces the SAME grouped scene object used for glTF assets, so
;; Engine selection, fit, rendering, regeneration and unload share lifecycle.
module core.os.render.viewer.engine.world.ground.foliage(create_scene,is_foliage,seed_from_name)
use core
use core.str as str
use core.os.render.viewer.graphics.geometry.foliage as foliage

fn is_foliage(str name) bool {
   "A procedural seed asset has the URI foliage:<decimal seed>."
   str.startswith(name,"foliage:")
}

fn seed_from_name(str name) int {
   "Strict, overflow-safe decimal parser. -1 rejects malformed seed assets."
   if !is_foliage(name) || name.len<9 { return -1 }
   mut int n=0
   mut int i=8
   while i<name.len {
      def int digit=int(load8(name,i))-48
      if digit<0 || digit>9 || n>int((4294967295-digit)/10) { return -1 }
      n=n*10+digit
      i+=1
   }
   n
}

fn create_scene(int seed) dict {
   "Builds an Engine scene from a four-byte seed (0..4294967295).
   The standard scene unload owns the returned part's mesh allocation."
   if seed<0 || seed>4294967295 { return {} }
   def built=foliage.create(seed)
   if !is_dict(built) || !is_dict(built.get("mesh",0)) { return {} }
   def mesh=built.get("mesh")
   def bounds_min=[-7.5,0.0,-7.5]
   def bounds_max=[7.5,22.0,7.5]
   def part={"mesh":mesh,"visible":true,"min":bounds_min,"max":bounds_max,
      "name":"Opaque voxel canopy", "material_name":"Bark and leaf vertex colors",
      "material_u32":0x0000ff00,"vc_mode":1}
   ;; Engine's normal scale-to-72-units model matrix and camera derive from
   ;; this metadata. Fit is marked applied so scene_apply_fit does not re-bake
   ;; the procedural vertex stream; parts_model_baked remains false so the
   ;; regular per-scene fit transform is applied exactly once at draw time.
   {"scene_name":"Foliage #"+to_str(seed),
      "gltf_path":"foliage:"+to_str(seed),"procedural_spec":"foliage:"+to_str(seed),
      ;; Minimal catalog metadata keeps standard scene/editor controls enabled;
      ;; there is no external glTF file or glTF material owner to release.
      "gltf_data":{"scene_index":0,"gltf":{"scene":0,
            "scenes":[{"name":"Procedural foliage","nodes":[]}],
            "nodes":[],"meshes":[],"materials":[],"animations":[],"cameras":[]}},
      "procedural_kind":"voxel-foliage","procedural_seed":seed,
      "procedural_seed_bytes":4,
      "procedural_occupied":built.get("occupied",0),
      "procedural_faces":built.get("faces",0),
      "parts":[part],"parts_count":1,"has_blend":false,"has_optical":false,
      "min":bounds_min,"max":bounds_max,
      "fit_scale":72.0/22.0,"fit_tx":0.0,"fit_ty":0.0,"fit_tz":0.0,
      "fit_applied":true,"parts_model_baked":false,"gpu_model_baked":false,
      "fit_world_min":[-540.0/22.0,0.0,-540.0/22.0],
      "fit_world_max":[540.0/22.0,72.0,540.0/22.0],
      "fit_target_x":0.0,"fit_target_y":36.0,"fit_target_z":0.0,
      "fit_cam_x":96.0,"fit_cam_y":71.0,"fit_cam_z":114.0,
      "fit_cam_yaw":-40.0,"fit_cam_pitch":-13.0,
      "fit_cam_fov":65.0,"fit_cam_aspect":16.0/9.0}
}
