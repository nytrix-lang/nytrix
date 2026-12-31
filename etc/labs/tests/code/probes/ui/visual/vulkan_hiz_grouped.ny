;; Production grouped glTF: NY_UI_MESH_TASKS=1 NY_UI_MESH_TASK_MATERIALS=1
;; NYTRIX_VK_HIZ=1 NYTRIX_VK_HIZ_CURRENT=1 NYTRIX_VK_HIZ_PREVIOUS=1 NYTRIX_VK_HIZ_STATS=1
;; NYTRIX_VK_SUBPIXEL_CULL=1
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_GLTF_AUTO_FIT=0.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.depth as depth
use core.os.render.backend.vk.geometry.tasks as tasks
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.viewer.graphics.visibility.hiz as hiz
use core.os.render.viewer.graphics.geometry.meshlets as meshlets

assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(320,240,"Grouped two-stage HZB",0,false,false,1),"native Vulkan")
assert(tasks.available() && depth.task_layout(),"GPU HZB and mesh tasks")
def dict sc=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/mesh-task-hiz-group.gltf")
assert(is_dict(sc) && int(sc.get("gpu_parts_count",-1))==0,"resident scene route")
def list parts=sc.get("parts",[])
assert(parts.len==2,"two loaded opaque parts")
mut dict front={}
mut int total=0
for part in parts {
   def dict m=part.get("mesh",{})
   assert(m.get("mesh_task_data",0),"real mesh task allocation")
   def int count=meshlets.meshlet_count(m.get("meshlet_data",0))
   total+=count
   if count==2 { front=part }
}

assert(total==9 && front.len>0,"two foreground and seven rear meshlets")
def bool sample_free=common.env_truthy("NYTRIX_VK_SUBPIXEL_CULL")
def bool temporal=common.env_truthy("NYTRIX_VK_HIZ_PREVIOUS")
def bool diagnostics=common.env_truthy("NYTRIX_VK_HIZ_STATS")
def int expected_cull=sample_free ? 3 : 2
def list ident=gfx.mat4_identity()
def list vp=[0.00625,0.0,0.0,0.0,0.0,-0.0083333333,0.0,0.0,0.0,0.0,1.0,0.0,-1.0,1.0,0.1,1.0]
def list shifted=[0.00625,0.0,0.0,0.0,0.0,-0.0083333333,0.0,0.0,0.0,0.0,1.0,0.0,-0.875,1.0,0.1,1.0]
assert(gfx.hiz_group_signature(sc,ident).len>0,"group certificate")

@effects(all)
fn capture(any group,list projection,bool certified,bool cull,int expected_draws=2,list model=ident) ptr {
   def int before=tasks.dispatches()
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   if certified {
      assert(postfx.prepare_scene(group,model,projection,gfx.BLACK,0,true),"production grouped depth prepass")
      assert(hiz.active_revision()>0,"certified group revision")
   }
   def int first=tasks.dispatches()-before
   gfx.set_view_proj(projection,cull)
   gfx.set_model_matrix(model)
   assert(scene.scene_fast_draw(group,model),"production grouped material draw")
   def int second=tasks.dispatches()-before-first
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   vk.wait_idle()
   print("GROUP-HIZ",first,second,depth.previous_culled(),depth.task_culled(),depth.task_counts(true),depth.task_counts())
   assert(second==(cull ? expected_draws : 0),"actual task material draw or indexed reference")
   if depth.previous_culled()>0 { assert(first==expected_draws,"actual prior task stage") }
   __ffi_untag_ptr(fb.get("data"))
}

def ptr baseline=__ffi_untag_ptr(capture(sc,vp,false,false))
assert(gfx.hiz_group_signature(sc,ident).len>0,"resident certificate after indexed baseline")
mut bool previous_seen=false
for i in range(6) {
   def ptr p=__ffi_untag_ptr(capture(sc,vp,true,true))
   assert(memcmp(baseline,p,320*240*4)==0,"grouped framebuffer exact parity")
   assert(depth.task_culled()==expected_cull,"current pass culled hidden and optionally sample-free meshlets")
   if diagnostics {
      def list counts=depth.task_counts()
      assert(counts==[1,2,0,sample_free ? 1 : 0,sample_free ? 5 : 6,sample_free ? 640 : 768],
         "actual frustum/HZB/sliver and emitted triangle counters")
   }
   if depth.previous_culled()>0 {
      assert(depth.previous_culled()==expected_cull,"previous pass culled hidden and optionally sample-free meshlets")
      if diagnostics { assert(depth.task_counts(true)==depth.task_counts(),"first and second actual GPU cut") }
      previous_seen=true
   }
   free(p)
}

assert(previous_seen==temporal,"previous GPU HZB was consumed only when enabled")
assert(depth.cpu_builds()==0,"GPU-only frames do not rebuild completed D32 mips on CPU")

;; A mixed task/indexed frame still needs the old conservative CPU pyramid.
;; Defer that work until a real indexed draw requests it, once for the frame.
def dict front_mesh=front.get("mesh",{})
def ptr front_task=front_mesh.get("mesh_task_data",0)
front_mesh["mesh_task_data"]=0
def ptr lazy_ref=__ffi_untag_ptr(capture(sc,vp,true,true,1))
assert(memcmp(baseline,lazy_ref,320*240*4)==0 && depth.cpu_builds()==1,
   "indexed fallback lazily rebuilds exactly one completed CPU pyramid")
free(lazy_ref)
front_mesh["mesh_task_data"]=front_task
def ptr shifted_ref=__ffi_untag_ptr(capture(sc,shifted,false,false))
def ptr shifted_gpu=__ffi_untag_ptr(capture(sc,shifted,true,true))
assert(memcmp(shifted_ref,shifted_gpu,320*240*4)==0 && depth.previous_culled()==0,"camera change rejects previous depth")
free(shifted_ref,shifted_gpu,baseline)

;; Invalidate the current certificate when the second-pass camera changes.
def ptr camera_ref=__ffi_untag_ptr(capture(sc,shifted,false,false))
assert(gfx.begin_frame_clear(gfx.BLACK),"camera transition begin")
assert(postfx.prepare_scene(sc,ident,vp,gfx.BLACK,0,true),"depth for old view")
gfx.set_view_proj(shifted,true)
assert(scene.scene_fast_draw(sc,ident),"camera changed material draw")
gfx.request_frame_capture()
assert(gfx.end_frame(),"camera transition submit")
def ptr camera_gpu=__ffi_untag_ptr(gfx.read_framebuffer().get("data"))
vk.wait_idle()
assert(depth.task_culled()==0 && memcmp(camera_ref,camera_gpu,320*240*4)==0,"current VP mismatch fails open")
free(camera_ref,camera_gpu)

;; Occluder visibility can change after the prepass. Hidden rear geometry
;; must reappear in the final material pass, including the formerly hidden
;; small and large triangles.
front["visible"]=false
def ptr visible_ref=__ffi_untag_ptr(capture(sc,vp,false,false,1))
front["visible"]=true
assert(gfx.begin_frame_clear(gfx.BLACK),"visibility transition begin")
assert(postfx.prepare_scene(sc,ident,vp,gfx.BLACK,0,true),"depth with foreground")
front["visible"]=false
gfx.set_view_proj(vp,true)
assert(scene.scene_fast_draw(sc,ident),"foreground removed after depth")
gfx.request_frame_capture()
assert(gfx.end_frame(),"visibility transition submit")
def ptr visible_gpu=__ffi_untag_ptr(gfx.read_framebuffer().get("data"))
vk.wait_idle()
assert(hiz.active_revision()==0 && depth.task_culled()==0 &&
   memcmp(visible_ref,visible_gpu,320*240*4)==0,"group visibility edit invalidates both depth certificates")
free(visible_ref,visible_gpu)
front["visible"]=true
vk.wait_idle()
assert(scene.destroy_scene(sc),"destroy loaded group")
gfx.shutdown()
print("VULKAN-HIZ-GROUPED-OK")
