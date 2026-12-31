;; NY_UI_MESH_TASKS=1 NY_UI_MESH_TASK_MATERIALS=1 NY_UI_CLUSTER_DAG=1
;; NYTRIX_VK_HIZ=1 NYTRIX_VK_HIZ_CURRENT=1 NYTRIX_VK_HIZ_PREVIOUS=1 NYTRIX_VK_HIZ_STATS=1
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_GLTF_AUTO_FIT=0 NY_TEX_MIPS=0
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.depth as depth
use core.os.render.backend.vk.geometry.tasks as tasks
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.viewer.graphics.visibility.hiz as hiz

assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(320,240,"Grouped PBR hierarchy HZB",0,false,false,1),"native Vulkan")
assert(tasks.available() && depth.task_layout(),"GPU HZB available")
def dict sc=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/mesh-task-dag-hiz.gltf")
def list parts=sc.get("parts",[])
assert(parts.len==2 && int(sc.get("gpu_parts_count",-1))==0,"loaded resident parts")
def list vp=gfx.mat4_identity()
mut dict foreground={}
mut dict background={}
for p in parts {
   def dict m=p.get("mesh",{})
   assert(m.get("mesh_dag_task_data",0) && m.get("mesh_dag_material_safe",false) &&
      m.get("mesh_task_data",0),"certified DAG and lossless prepass resource")
   m["mesh_dag_pixels"]=1000.0
   if int(p.get("node_idx",-1))==1 { foreground=p } else { background=p }
}

assert(foreground.len>0 && background.len>0 && gfx.hiz_group_signature(sc,vp).len>0,"group certificate")

@effects(all)
fn capture(any group,bool with_hiz,bool cull,int expected) ptr {
   def int before=tasks.dag_dispatches()
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   if with_hiz {
      assert(postfx.prepare_scene(group,vp,vp,gfx.BLACK,0,true) && hiz.active_revision()>0,"grouped depth")
   }
   gfx.set_view_proj(vp,cull)
   gfx.set_model_matrix(vp)
   gfx.set_cam_pos(0.0,0.0,3.0)
   gfx.set_env_tex(-1)
   gfx.set_env_spec_tex(-1)
   assert(scene.scene_fast_draw(group,vp),"material pass")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def dict fb=gfx.read_framebuffer()
   vk.wait_idle()
   assert(tasks.dag_dispatches()==before+expected,"actual DAG task material dispatch")
   print("DAG-HIZ",depth.task_counts(true),depth.task_counts())
   __ffi_untag_ptr(fb.get("data"))
}

def ptr indexed=__ffi_untag_ptr(capture(sc,false,false,0))
def ptr culled=__ffi_untag_ptr(capture(sc,true,true,2))
assert(memcmp(indexed,culled,320*240*4)==0,"occluded loaded textured DAG exact parity")
assert(int(depth.task_counts()[1])>0,"selected DAG meshlets actually rejected by current HZB")
free(indexed,culled)
foreground["visible"]=false
def ptr leaf_ref=__ffi_untag_ptr(capture(sc,false,false,0))
def ptr root=__ffi_untag_ptr(capture(sc,true,true,1))
def int root_triangles=int(depth.task_counts()[5])
assert(root_triangles>0 && root_triangles<256,"actual GPU root emitted fewer triangles")
assert(memcmp(leaf_ref,root,320*240*4)==0,"root material parity")
background.get("mesh",{})["mesh_dag_pixels"]=0.0
def ptr leaf=__ffi_untag_ptr(capture(sc,true,true,1))
assert(int(depth.task_counts()[5])==256 && memcmp(leaf_ref,leaf,320*240*4)==0,"actual GPU leaf count and pixel parity")
print("DAG-HIZ-TRIANGLES",root_triangles,depth.task_counts()[5])
free(leaf_ref,root,leaf)
vk.wait_idle()
assert(scene.destroy_scene(sc),"destroy")
gfx.shutdown()
print("VULKAN-HIZ-DAG-GROUPED-OK")
