;; Real native Vulkan glTF single-bone tracking, independent of mesh tasks.
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; NY_UI_GIBS=1 NY_GLTF_DYNAMIC_GPU_INDEX=0
;; build/release/ny-full --run=aot etc/labs/tests/code/probes/ui/visual/vulkan_gibs_gltf.ny
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.backend.vk.renderer as vr
use core.os.render.backend.vk.lighting.gibs as gibs

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(96,96,"glTF GIBS skin",0,false,false,1),"real Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real Vulkan backend")
def dict sc=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/gibs-one-bone.gltf")
assert(is_dict(sc) && int(sc.get("skin_count",0))==1 && int(sc.get("anim_count",0))==1,"animated glTF")
def list ID=mat.mat4_identity()

fn capture(dict group,f64 t) dict {
   group["anim_time_override"]=true
   group=scene.apply_gltf_animation(group,0,t)
   assert(float(group.get("anim_last_time",-1.0))==t,"animation sampled")
   def dict part=group.get("parts",[]).get(0,{})
   def dict m=part.get("mesh",{})
   assert(m.get("__gibs_gltf_skin",false) && int(m.get("__gibs_gltf_bone",-1))==0,"CPU glTF joint certification")
   assert(is_list(m.get("__gibs_gltf_matrix",0)) && m.get("__gibs_gltf_matrix",[]).len==16,"copied live joint palette")
   assert(gfx.begin_frame_clear(0xff000000),"begin")
   gfx.set_view_proj(ID,true)
   gfx.set_model_matrix(ID)
   gfx.set_cam_pos(0.0,0.0,0.0)
   assert(vr.begin_geometry_pass(4),"geometry capture")
   assert(gfx.draw_mesh_group(group),"actual Engine grouped glTF draw")
   assert(vr.finish_geometry_pass(),"GPU pool")
   assert(gfx.end_frame(),"submit")
   def stats=gibs.snapshot(true)
   assert(int(stats["active"])>0 && int(stats["skinned"])==int(stats["active"]) && int(stats["errors"])==0,"joint anchors on GPU")
   print("GIBS-GLTF",t,stats["active"],stats["retained"],stats["moved"])
   stats
}

def a=capture(sc,0.0)
def b=capture(sc,1.0)
assert(int(b["retained"])>0 && int(b["moved"])==int(b["retained"]),"glTF one-bone pose moves persistent surfels")
assert(scene.destroy_scene(sc),"scene cleanup")
gfx.shutdown()
print("GIBS-GLTF-SKIN-OK")
