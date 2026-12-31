;; Run on supported Vulkan with NY_UI_MESH_TASKS=1.
;; Optional test-only fragment SPIR-V path in NY_UI_SKIN_ATTRIBUTE_SPV
;; checks all interpolants through the same actual indexed and mesh pipelines.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.geometry.tasks as tasks
use core.os.render.viewer.graphics.geometry.skin as skin

def str probe=common.env_trim("NY_UI_SKIN_ATTRIBUTE_SPV")

if probe.len>0 { gfx.renderer_config(false,true,"",probe,1) }
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(320,240,"Mesh skin",0,false,false,1),"Vulkan window")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK) && tasks.available(),"real task/mesh device")
def list vp=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
def int icnt=768
def ptr palette=zalloc(2*64)

fn matrices(f64 shift) {
   memset(palette,0,128)
   ;; Rotate both bones 90 degrees about Z; bone 1 translates the
   ;; initially off-screen second meshlet into the viewport.
   for j in range(2) {
      def int o=j*64
      store32_f32(palette,1.0,o+4) store32_f32(palette,-1.0,o+16)
      store32_f32(palette,1.0,o+40) store32_f32(palette,1.0,o+60)
      store32_f32(palette,shift,o+48)
      store32_f32(palette,j==0 ? 0.0 : -2.0,o+52)
   }
}

fn make_mesh(bool gpu,bool wide) dict {
   def int es=wide ? 4 : 2
   def ptr v=zalloc(6*64)
   def ptr ix=zalloc(icnt*es)
   def ptr joints=zalloc(6*16)
   def ptr weights=zalloc(6*16)
   for i in range(6) {
      def int k=i%3
      def int c=int(i/3)
      ;; The second patch begins outside the bind frustum.
      def f64 x=(c==0 ? -0.5 : 2.0)+(k==0 ? -0.25 : (k==1 ? 0.25 : 0.0))
      def f64 y=k==2 ? -0.25 : 0.25
      gfx.push_vertex(ptr_add(v,i*64),x,y,0.5,0.25,0.5,0xff804020,7,1.0,0.0,0.0)
      store32_f32(v,0.0,i*64+36) store32_f32(v,1.0,i*64+40)
      store32_f32(v,0.0,i*64+44) store32_f32(v,1.0,i*64+48)
      store32_f32(v,0.75,i*64+52) store32_f32(v,1.0,i*64+56)
      store32(joints,c,i*16)
      store32(joints,1,i*16+4)
      ;; The first meshlet uses one bone, the second is a true blend.
      if c==0 { store32_f32(weights,1.0,i*16) }
      else {
         store32(joints,0,i*16)
         store32_f32(weights,0.125,i*16)
         store32_f32(weights,0.875,i*16+4)
      }
   }
   for i in range(icnt) {
      def int id=int(i/384)*3+i%3
      if wide { store32(ix,id,i*es) } else { store16(ix,id,i*es) }
   }
   def dict opts={"mesh_tasks":gpu,"unlit":true,"no_cull":true,"index_type_u32":wide}
   def m=gfx.mesh_create_skinned(v,6,ix,icnt,joints,weights,2,opts)
   free(joints,weights)
   assert(is_dict(m) && bool(m.get("mesh_skin_task_data",0))==gpu,"skin resource selection")
   m["vc_mode"]=1
   m
}

@effects(all)
fn capture(dict m,bool cull,bool double_pose=false) ptr {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   gfx.set_view_proj(vp,cull)
   gfx.set_model_matrix(vp)
   matrices(-0.4)
   assert(gfx.mesh_set_skin_pose(m,palette,2),"first pose")
   assert(gfx.draw_mesh(m),"draw mesh")
   if double_pose {
      matrices(0.4)
      assert(gfx.mesh_set_skin_pose(m,palette,2),"second pose in same command buffer")
      assert(gfx.draw_mesh(m),"second draw")
   }
   ;; Overwrite caller palette before submit: previously recorded GPU
   ;; draws must read their private snapshots, not the current caller data.
   matrices(3.0)
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"capture")
   __ffi_untag_ptr(fb.get("data"))
}

@effects(all)
fn exercise(bool wide) {
   def cpu=make_mesh(false,wide)
   def gpu=make_mesh(true,wide)
   def ptr slab=gpu.get("mesh_skin_data",0)
   def int before=tasks.skin_dispatches()
   def ptr reference=__ffi_untag_ptr(capture(cpu,true,true))
   def ptr hardware=__ffi_untag_ptr(capture(gpu,true,true))
   assert(reference && hardware && tasks.skin_dispatches()==before+2,"two actual GPU deformation draws")
   assert(skin.dirty(slab),"no CPU deformation on GPU draws")
   def ptr bind_cpu=gpu.get("ptr")
   assert(load32_f32(bind_cpu,0)<-0.7,"bind CPU buffer remains unchanged")
   if memcmp(reference,hardware,320*240*4)!=0 {
      mut int changed=0
      for i in range(320*240) {
         if load32(reference,i*4)!=load32(hardware,i*4) { changed+=1 }
      }
      print("SKIN-FRAME-DIFF",changed)
   }
   assert(memcmp(reference,hardware,320*240*4)==0,"GPU skin attributes and two pose snapshots match CPU indexed reference")
   ;; Both copies of the initially offscreen meshlet are visible after
   ;; skinning, proving bind-pose culling is not used.
   def int a=load32(hardware,4*(180*320+96))
   def int b=load32(hardware,4*(180*320+224))
   assert(a!=0xff000000 && b!=0xff000000,"deformed second meshlet visible at both pose locations")
   free(reference,hardware)
   ;; A deliberately malformed palette must leave the previous pose intact.
   store32_f32(palette,2.0,60)
   assert(!gfx.mesh_set_skin_pose(gpu,palette,2),"non-affine palette rejected")
   ;; With culling off the established CPU dynamic path takes over.
   def ptr fallback=__ffi_untag_ptr(capture(gpu,false,false))
   assert(fallback && tasks.skin_dispatches()==before+2 && !skin.dirty(slab),"lazy CPU fallback updates vertices")
   free(fallback)
   vk.wait_idle()
   assert(gfx.mesh_destroy(gpu) && !gpu.get("mesh_skin_data",0) && !gpu.get("mesh_skin_task_data",0),"release all skin resources")
   assert(gfx.mesh_destroy(cpu),"release CPU skin")
}

exercise(false)
exercise(true)
free(palette)
gfx.shutdown()
print(probe.len>0 ? "VULKAN-MESH-SKIN-ATTRIBUTES-OK" : "VULKAN-MESH-SKIN-OK")
