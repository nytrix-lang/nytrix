;; Native Vulkan: exercise the same resident resources across two actual
;; swapchain resizes, including queued frames and the first new depth pass.
;; NY_UI_MESH_TASKS=1 NY_UI_MESH_TASK_MATERIALS=1 NYTRIX_VK_HIZ=1
;; NYTRIX_VK_HIZ_CURRENT=1 NYTRIX_VK_HIZ_PREVIOUS=1 NYTRIX_VK_HIZ_STATS=1
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; NY_GLTF_AUTO_FIT=0 NY_TEX_MIPS=0 NY_VK_RESIZE_DEBOUNCE_MS=0
;; For the DAG fixture also set NY_UI_CLUSTER_DAG=1 NY_HIZ_RESIZE_DAG=1.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.state as state
use core.os.render.backend.vk.depth as depth
use core.os.render.backend.vk.geometry.tasks as tasks
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.viewer.graphics.visibility.hiz as hiz

def bool hierarchy=common.env_truthy("NY_HIZ_RESIZE_DAG")
assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(320,240,"Hi-Z resize",0,false,false,1),"real native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK) && tasks.available(),"actual task device")
def str fixture=hierarchy ? "mesh-task-dag-hiz.gltf" : "mesh-task-hiz-group.gltf"
def dict sc=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/"+fixture)
def list parts=sc.get("parts",[])
assert(parts.len==2 && int(sc.get("gpu_parts_count",-1))==0,"resident loaded parts")
def int mesh_gen=tasks.generation()
mut list resources=[]
for p in parts {
   def dict m=p.get("mesh",{})
   assert(m.get("mesh_task_data",0),"ordinary task allocation")
   if hierarchy {
      assert(m.get("mesh_dag_task_data",0) && m.get("mesh_dag_material_safe",false),"DAG task allocation")
      m["mesh_dag_pixels"]=1000.0
   }
   resources=resources.append([m.get("mesh_task_data",0),m.get("mesh_dag_task_data",0)])
}

def list ident=gfx.mat4_identity()
def list vp=hierarchy ? ident : [0.00625,0.0,0.0,0.0,0.0,-0.0083333333,0.0,0.0,0.0,0.0,1.0,0.0,-1.0,1.0,0.1,1.0]

@effects(all)
fn draw(dict sc,list ident,list vp,bool hierarchy,bool culled,bool capture,int w,int h) ptr {
   assert(gfx.begin_frame_clear(gfx.BLACK),"fresh frame")
   assert(vk.get_swapchain_width()==w && vk.get_swapchain_height()==h,"actual resized swapchain")
   if culled {
      assert(postfx.prepare_scene(sc,ident,vp,gfx.BLACK,0,true) && hiz.active_revision()>0,"certified production depth")
   }
   def int before=hierarchy ? tasks.dag_dispatches() : tasks.dispatches()
   gfx.set_view_proj(vp,culled)
   gfx.set_model_matrix(ident)
   gfx.set_cam_pos(0.0,0.0,3.0)
   gfx.set_env_tex(-1)
   gfx.set_env_spec_tex(-1)
   assert(scene.scene_fast_draw(sc,ident),"production material draw")
   def int after=hierarchy ? tasks.dag_dispatches() : tasks.dispatches()
   assert(after-before==(culled ? 2 : 0),"real task dispatch or indexed reference")
   if capture { gfx.request_frame_capture() }
   assert(gfx.end_frame(),"submit")
   if !capture { return 0 }
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb.get("width",0))==w && int(fb.get("height",0))==h,"fresh resized framebuffer")
   vk.wait_idle()
   if culled {
      print("HIZ-RESIZE",hierarchy,w,h,"depth generation",depth.task_generation(),"rejected",depth.task_culled(),"counts",depth.task_counts())
      assert(int(depth.task_counts()[1])>0,"current-generation Hi-Z rejected occluded geometry")
   }
   gfx._snapshot_data_ptr(fb.get("data",0))
}

@effects(all)
fn compare(dict sc,list ident,list vp,bool hierarchy,int mesh_gen,list resources,int w,int h) {
   ;; The very first frame after resize must use the rebuilt depth variant.
   def ptr gpu=draw(sc,ident,vp,hierarchy,true,true,w,h)
   def ptr cpu=draw(sc,ident,vp,hierarchy,false,true,w,h)
   assert(gpu && cpu && memcmp(gpu,cpu,w*h*4)==0,"exact framebuffer parity at current extent")
   print("HIZ-RESIZE-PARITY",hierarchy,w,h,w*h*4,"equal bytes")
   free(gpu,cpu)
   assert(tasks.generation()==mesh_gen,"resize preserves task resources")
   def list parts=sc.get("parts",[])
   assert(parts.len==resources.len,"same resident part count")
   for i in range(parts.len) {
      def m=parts[i].get("mesh",{})
      def list pair=resources.get(i,[])
      assert(to_int(m.get("mesh_task_data",0))==to_int(pair.get(0,0)) &&
         to_int(m.get("mesh_dag_task_data",0))==to_int(pair.get(1,0)),"no mesh reupload on resize")
   }
}

;; Match the production grouped probes: establish resident indexed state
;; before requesting the first certified prepass. Resize checks below still
;; start with a certified frame, without an extra warm-up.
;; Explicit arguments retain the same loaded scene through nested calls.
;; Immutable top-level scene initializers can be rematerialized by the JIT.
def ptr initial=draw(sc,ident,vp,hierarchy,false,true,320,240)
assert(initial && gfx.hiz_group_signature(sc,ident).len>0,"resident group certificate")
free(initial)
compare(sc,ident,vp,hierarchy,mesh_gen,resources,320,240)
mut int w=320, h=240
for extent in [[352,264],[288,216]] {
   ;; Submit without readback or caller idle. The resize path must own the
   ;; device-idle retirement and keep ordinary task resources alive.
   for i in range(3) { _=draw(sc,ident,vp,hierarchy,true,false,w,h) }
   def int prior=depth.task_generation()
   w=int(extent[0]) h=int(extent[1])
   ;; Simulate the headless window's WM size update before notifying Vulkan.
   def dict win=state.window_ref()
   win["w"]=w win["h"]=h
   assert(vk.notify_window_resize(w,h),"request real swapchain recreation")
   compare(sc,ident,vp,hierarchy,mesh_gen,resources,w,h)
   assert(depth.task_generation()!=prior,"depth generation advanced")
}

vk.wait_idle()
assert(scene.destroy_scene(sc),"release scene")
gfx.shutdown()
print("VULKAN-HIZ-RESIZE-OK hierarchy="+to_str(hierarchy))
