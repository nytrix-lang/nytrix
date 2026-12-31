;; Load a real animated glTF through the scene loader and compare the ordinary
;; grouped draw with task/mesh skinning against its native indexed fallback.
;; NY_UI_MESH_TASKS=1 NY_UI_MESH_SKIN=1; optional NY_UI_SKIN_ATTRIBUTE_SPV.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.geometry.tasks as tasks

def str probe=common.env_trim("NY_UI_SKIN_ATTRIBUTE_SPV")

if probe.len>0 { gfx.renderer_config(false,true,"",probe,1) }
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(320,240,"glTF mesh skin",0,false,false,1),"Vulkan window")
assert(tasks.available(),"task mesh device")
def dict sc=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/mesh-task-skin.gltf")
assert(is_dict(sc) && int(sc.get("skin_count",0))==1 && int(sc.get("anim_count",0))==1,"animated glTF asset")
def list parts=sc.get("parts",[])
def dict part=parts.get(0,{})
def dict mesh=part.get("mesh",{})
assert(parts.len==1 && mesh.get("mesh_skin_task_data",0),"scene attached skin resource")
def list vp=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]

@effects(all)
fn capture(dict group,f64 t,bool task) ptr {
   group["anim_time_override"]=true
   group=scene.apply_gltf_animation(group,0,t)
   assert(float(group.get("anim_last_time",-1.0))==t,"sampled requested animation time")
   def int before=tasks.skin_dispatches()
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   gfx.set_view_proj(vp,task)
   gfx.set_model_matrix(vp)
   assert(gfx.draw_mesh_group(group),"group draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   assert(tasks.skin_dispatches()==before+(task?1:0),"actual task or native fallback selection")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"capture")
   __ffi_untag_ptr(fb.get("data"))
}

def ptr bind_cpu=__ffi_untag_ptr(capture(sc,0.0,false))
def ptr bind_gpu=__ffi_untag_ptr(capture(sc,0.0,true))
assert(memcmp(bind_cpu,bind_gpu,320*240*4)==0,"bind pose parity")
def ptr moved_cpu=__ffi_untag_ptr(capture(sc,1.0,false))
def ptr moved_gpu=__ffi_untag_ptr(capture(sc,1.0,true))

if memcmp(moved_cpu,moved_gpu,320*240*4)!=0 {
   mut int n=0
   for i in range(320*240) { if load32(moved_cpu,i*4)!=load32(moved_gpu,i*4) { n+=1 } }
   print("GLTF-DIFF",n)
}

assert(memcmp(moved_cpu,moved_gpu,320*240*4)==0,"animated pose parity")
assert(memcmp(bind_cpu,moved_cpu,320*240*4)!=0,"animation changes actual rendered pixels")
free(bind_cpu,bind_gpu,moved_cpu,moved_gpu)
vk.wait_idle()
assert(scene.destroy_scene(sc),"scene destruction")
gfx.shutdown()
print(probe.len>0 ? "VULKAN-GLTF-SKIN-ATTRIBUTES-OK" : "VULKAN-GLTF-SKIN-OK")
