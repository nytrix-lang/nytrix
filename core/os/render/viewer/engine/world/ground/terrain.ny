;; Standard Engine scene adapter for a bounded, camera-adaptive height field.
;; All three tiers are uploaded at scene creation; selection changes only
;; existing part visibility. Ordinary scene destruction owns every variant.
module core.os.render.viewer.engine.world.ground.terrain(is_terrain,seed_from_name,style_from_name,spec,command,create_scene,update)
use core
use core.str as str
use core.math (sqrt)
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.terrain as terrain

fn is_terrain(str name) bool { str.startswith(name,"terrain:") }

fn _base(str style) str {
   str.startswith(style,"eroded-") ? style[7:style.len] : style
}

fn style_from_name(str name) str {
   if !is_terrain(name) { return "" }
   def list tokens=str.split(name,":")
   if tokens.len==2 { return "valley" }
   if tokens.len!=3 { return "" }
   def str style=to_str(tokens[2])
   terrain.mode(_base(style))>=0 ? style : ""
}

fn spec(int seed,str style) str {
   "Canonical scene request. The original seed-only URI selects the valley."
   "terrain:"+to_str(seed)+(style=="valley" ? "" : ":"+style)
}

fn seed_from_name(str name) int {
   if !is_terrain(name) || name.len<9 || style_from_name(name)=="" || load8(name,8)==58 { return -1 }
   mut int n=0
   mut int i=8
   while i<name.len && load8(name,i)!=58 {
      def int digit=int(load8(name,i))-48
      if digit<0 || digit>9 || n>int((4294967295-digit)/10) { return -1 }
      n=n*10+digit
      i+=1
   }
   n
}

fn command(list parts,dict scene) dict {
   "Resolve editor actions without mutating the scene. Reject malformed requests before upload."
   def bool active=scene.get("procedural_kind","")=="terrain"
   def str action=str.lower(to_str(parts.get(1,"help")))
   def str usage="terrain <seed> [valley|alpine|mesa|fjord|caldera|badlands] | terrain erode | terrain regenerate [seed] | terrain prev|next | terrain copy | terrain detail auto|fine | terrain info | terrain off"
   if action=="help" || action=="" { return {"log":usage} }
   def int old=active ? int(scene.get("procedural_seed",42)) : 42
   mut str style=active ? to_str(scene.get("terrain_style","valley")) : "valley"
   if action=="erode" && parts.len==2 && active {
      def str base=_base(style)
      return {"load":spec(old,style==base ? "eroded-"+base : base)}
   }
   if action=="detail" && parts.len==3 && active {
      def str detail=str.lower(to_str(parts[2]))
      if detail=="auto" || detail=="fine" { return {"detail":detail} }
      return {"log":usage}
   }
   if action=="copy" && parts.len==2 && active { return {"copy":"load "+spec(old,style)} }
   if action=="info" && parts.len==2 {
      if !active { return {"log":usage} }
      return {"log":spec(old,style)+" · "+to_str(scene.get("terrain_triangles",0))+" triangles · 16 patches · "+to_str(scene.get("terrain_detail","auto"))}
   }
   if (action=="off" || action=="unload") && parts.len==2 { return {"unload":active} }
   mut str raw=action
   if action=="next" && parts.len==2 { raw=to_str((old+1)&0xffffffff) }
   elif action=="prev" && parts.len==2 { raw=to_str((old+4294967295)&0xffffffff) }
   elif action=="regenerate" && parts.len<=3 { raw=to_str(parts.get(2,to_str(old))) }
   elif terrain.mode(action)>=0 {
      style=action
      raw=to_str(parts.get(2,to_str(old)))
   } elif parts.len==3 { style=str.lower(to_str(parts[2])) }
   if parts.len>3 || style=="" || str.str_contains(raw,":") { return {"log":usage} }
   def str target=spec(seed_from_name("terrain:"+raw),style)
   if seed_from_name(target)<0 { return {"log":"Invalid terrain seed (0..4294967295) or preset. "+usage} }
   {"load":target}
}

def f64 fine_exit=61.6
def f64 fine_enter=50.4
def f64 medium_enter=108.0
def f64 medium_exit=132.0

fn update(dict scene,f64 cx,f64 cy,f64 cz) bool {
   "Choose the local-camera tier of every patch with a 10% distance deadband."
   if scene.get("procedural_kind","")!="terrain" { return false }
   def bool fine=scene.get("terrain_detail","auto")=="fine"
   def eye=scene.get("terrain_eye",0)
   if !is_list(eye) { return false }
   if fine && float(eye[3])== -2.0 { return false }
   if !fine && float(eye[3])>=0.0 {
      def f64 x=cx-float(eye[0]),y=cy-float(eye[1]),z=cz-float(eye[2])
      if x*x+y*y+z*z<float(eye[3]) { return false }
   }
   def parts=scene.get("parts",0)
   if !is_list(parts) || parts.len!=48 { return false }
   mut f64 margin=1e6
   mut int triangles=0
   mut bool changed=false
   for p in range(16) {
      def f64 dx=cx-float((p%4)*16-24)
      def f64 dz=cz-float(int(p/4)*16-24)
      def f64 dy=cy-3.5
      def f64 distance2=dx*dx+dy*dy+dz*dz
      def int base=p*3
      def int old=parts[base].get("visible",false) ? 0 : (parts[base+1].get("visible",false) ? 1 : 2)
      ;; The fitted overview is about 80 units out. Keep it at least
      ;; medium resolution while reserving the coarse tier for distant views.
      def f64 near=old==0 ? fine_exit : fine_enter
      def f64 far=old==2 ? medium_enter : medium_exit
      def int tier=(fine || distance2<near*near) ? 0 : (distance2<far*far ? 1 : 2)
      ;; Distance to a patch can change by at most the eye displacement.
      ;; Use the NEW tier's exit thresholds to bound the next safe motion.
      if !fine {
         def f64 dist=sqrt(distance2)
         if tier==0 && fine_exit-dist<margin { margin=fine_exit-dist }
         if tier==1 {
            if dist-fine_enter<margin { margin=dist-fine_enter }
            if medium_exit-dist<margin { margin=medium_exit-dist }
         }
         if tier==2 && dist-medium_enter<margin { margin=dist-medium_enter }
      }
      if old!=tier {
         def previous=parts[base+old]
         def current=parts[base+tier]
         previous["visible"]=false
         current["visible"]=true
         changed=true
      }
      triangles+=int(parts[base+tier].get("triangles",0))
   }
   eye[0]=cx
   eye[1]=cy
   eye[2]=cz
   eye[3]=fine ? -2.0 : margin*margin
   if changed {
      scene["terrain_triangles"]=triangles
      scene["terrain_revision"]=int(scene.get("terrain_revision",0))+1
      scene["geometry_revision"]=int(scene.get("geometry_revision",0))+1
   }
   changed
}

fn create_scene(int seed,bool static_gpu=true,str style="valley") dict {
   def str uri=spec(seed,style)
   if seed_from_name(uri)<0 { return {} }
   def str base=_base(style)
   def int mode=terrain.mode(base)
   def ptr field=terrain.build_field(seed,mode,style!=base)
   if !field { return {} }
   defer { free(field) }
   mut parts=[]
   mut int triangles=0
   for pz in range(4) {
      for px in range(4) {
         def lo=[float(px*16-32),0.0,float(pz*16-32)]
         def hi=[float(px*16-16),7.0,float(pz*16-16)]
         for tier in range(3) {
            def mesh=terrain.mesh_from_field(field,px,pz,1<<tier,static_gpu)
            if !mesh.len {
               for part in parts { gfx.mesh_destroy(part.get("mesh")) }
               return {}
            }
            def int n=int(mesh.get("index_count",0)/3)
            if tier==2 { triangles+=n }
            parts=parts.append({"mesh":mesh,"visible":tier==2,"min":lo,"max":hi,
                  "unlit":true,"vc_mode":1,"triangles":n,"terrain_tier":tier,
                  "name":"Terrain "+to_str(px)+","+to_str(pz),"material_name":style+" · elevation and slope"})
         }
      }
   }
   def bounds_min=[-32.0,0.0,-32.0]
   def bounds_max=[32.0,7.0,32.0]
   {"scene_name":"Terrain #"+to_str(seed)+" · "+style,"gltf_path":uri,
      "procedural_spec":uri,"terrain_style":style,
      "gltf_data":{"scene_index":0,"gltf":{"scene":0,"scenes":[{"name":"Procedural terrain","nodes":[]}],
            "nodes":[],"meshes":[],"materials":[],"animations":[],"cameras":[]}},
      "procedural_kind":"terrain","procedural_seed":seed,
      "terrain_triangles":triangles,"terrain_revision":0,"terrain_eye":[0.0,0.0,0.0,-1.0],
      "parts":parts,"parts_count":parts.len,"has_blend":false,
      "min":bounds_min,"max":bounds_max,"fit_scale":1.0,"fit_tx":0.0,"fit_ty":0.0,"fit_tz":0.0,
      "fit_applied":true,"parts_model_baked":false,"gpu_model_baked":false,
      "fit_world_min":bounds_min,"fit_world_max":bounds_max,
      "fit_target_x":0.0,"fit_target_y":3.5,"fit_target_z":0.0,
      "fit_cam_x":45.0,"fit_cam_y":42.0,"fit_cam_z":50.0,
      "fit_cam_yaw":-42.0,"fit_cam_pitch":-29.0,"fit_cam_fov":65.0,"fit_cam_aspect":16.0/9.0}
}
