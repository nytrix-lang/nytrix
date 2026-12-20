;; Standard Engine scene adapter for a bounded, camera-adaptive height field.
;; All three tiers are uploaded at scene creation; selection changes only
;; existing part visibility. Ordinary scene destruction owns every variant.
module core.os.render.viewer.engine.world.terrain(is_terrain,seed_from_name,create_scene,update)
use core
use core.str as str
use core.os.render as gfx
use core.os.render.viewer.geometry.terrain as terrain

fn is_terrain(str name) bool { str.startswith(name,"terrain:") }

fn seed_from_name(str name) int {
   if !is_terrain(name) || name.len<9 { return -1 }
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

fn update(dict scene,f64 cx,f64 cy,f64 cz) bool {
   "Choose the local-camera tier of every patch with a 10% distance deadband."
   if scene.get("procedural_kind","")!="terrain" { return false }
   def parts=scene.get("parts",[])
   if parts.len!=48 { return false }
   mut int triangles=0
   mut bool changed=false
   for p in range(16) {
      def f64 dx=cx-float((p%4)*16-24)
      def f64 dz=cz-float(int(p/4)*16-24)
      def f64 dy=cy-3.5
      def f64 distance2=dx*dx+dy*dy+dz*dz
      def int base=p*3
      def int old=parts[base].get("visible",false) ? 0 : (parts[base+1].get("visible",false) ? 1 : 2)
      def f64 near=old==0 ? 30.8 : 25.2
      def f64 far=old==2 ? 49.5 : 60.5
      def int tier=distance2<near*near ? 0 : (distance2<far*far ? 1 : 2)
      if old!=tier {
         def previous=parts[base+old]
         def current=parts[base+tier]
         previous["visible"]=false
         current["visible"]=true
         changed=true
      }
      triangles+=int(parts[base+tier].get("triangles",0))
   }
   if changed {
      scene["terrain_triangles"]=triangles
      scene["terrain_revision"]=int(scene.get("terrain_revision",0))+1
      scene["geometry_revision"]=int(scene.get("geometry_revision",0))+1
   }
   changed
}

fn create_scene(int seed,bool static_gpu=true) dict {
   if seed<0 || seed>4294967295 { return {} }
   mut parts=[]
   mut int triangles=0
   for pz in range(4) {
      for px in range(4) {
         def lo=[float(px*16-32),0.0,float(pz*16-32)]
         def hi=[float(px*16-16),7.0,float(pz*16-16)]
         for tier in range(3) {
            def mesh=terrain.create_mesh(seed,px,pz,1<<tier,static_gpu)
            if !mesh.len {
               for part in parts { gfx.mesh_destroy(part.get("mesh")) }
               return {}
            }
            def int n=int(mesh.get("index_count",0)/3)
            if tier==2 { triangles+=n }
            parts=parts.append({"mesh":mesh,"visible":tier==2,"min":lo,"max":hi,
                  "unlit":true,"vc_mode":1,"triangles":n,"terrain_tier":tier,
                  "name":"Terrain "+to_str(px)+","+to_str(pz),"material_name":"Height colors"})
         }
      }
   }
   def bounds_min=[-32.0,0.0,-32.0]
   def bounds_max=[32.0,7.0,32.0]
   {"scene_name":"Terrain #"+to_str(seed),"gltf_path":"terrain:"+to_str(seed),
      "gltf_data":{"scene_index":0,"gltf":{"scene":0,"scenes":[{"name":"Procedural terrain","nodes":[]}],
            "nodes":[],"meshes":[],"materials":[],"animations":[],"cameras":[]}},
      "procedural_kind":"terrain","procedural_seed":seed,
      "terrain_triangles":triangles,"terrain_revision":0,
      "parts":parts,"parts_count":parts.len,"has_blend":false,
      "min":bounds_min,"max":bounds_max,"fit_scale":1.0,"fit_tx":0.0,"fit_ty":0.0,"fit_tz":0.0,
      "fit_applied":true,"parts_model_baked":false,"gpu_model_baked":false,
      "fit_world_min":bounds_min,"fit_world_max":bounds_max,
      "fit_target_x":0.0,"fit_target_y":3.5,"fit_target_z":0.0,
      "fit_cam_x":45.0,"fit_cam_y":42.0,"fit_cam_z":50.0,
      "fit_cam_yaw":-42.0,"fit_cam_pitch":-29.0,"fit_cam_fov":65.0,"fit_cam_aspect":16.0/9.0}
}
