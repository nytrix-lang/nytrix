;; Native Vulkan single-sided normal-cone proof. Compare ON/OFF:
;; NY_UI_MESH_TASKS=1 NYTRIX_VK_HIZ=1 NYTRIX_VK_HIZ_CURRENT=1
;; NYTRIX_VK_HIZ_CONE=0/1 NYTRIX_VK_ALLOW_HEADLESS=1
;; NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_UI_RENDER_FALLBACK=0.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.depth as depth
use core.os.render.backend.vk.geometry.tasks as tasks
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.viewer.graphics.geometry.meshlets as meshlets

assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(320,240,"Normal cone HZB",0,false,false,1),"native Vulkan")
assert(tasks.available(),"VK_EXT_mesh_shader")
def ident=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
def bool mirror=common.env_truthy("NY_HIZ_CONE_MIRROR")
def bool nocull=common.env_truthy("NY_HIZ_CONE_NO_CULL")
def model=mirror ? [-1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0] : ident
def ptr v=zalloc(9*64)
def ptr idx=zalloc(1152*2)

;; Meshlet 0 is back-facing under the renderer's negative-height viewport.
gfx.push_vertex(v,-0.8,-0.5,0.5,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,64),-0.5,0.5,0.5,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,128),-0.2,-0.5,0.5,0.0,0.0,gfx.WHITE)

;; Meshlet 1 reverses the normal cone and is hardware front-facing.
gfx.push_vertex(ptr_add(v,192),0.2,-0.5,0.5,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,256),0.8,-0.5,0.5,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,320),0.5,0.5,0.5,0.0,0.0,gfx.WHITE)

;; Meshlet 2 has both windings; its cone spans opposite hemispheres and
;; contains at least one visible front-facing triangle.
gfx.push_vertex(ptr_add(v,384),-0.15,-0.4,0.5,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,448),0.15,-0.4,0.5,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,512),0.0,0.4,0.5,0.0,0.0,gfx.WHITE)
for i in range(128) {
   for j in range(3) {
      store16(idx,j,2*(3*i+j))
      store16(idx,3+j,2*(384+3*i+j))
      store16(idx,6+(i>=64 ? 2-j : j),2*(768+3*i+j))
   }
}

def mesh=gfx.mesh_create_indexed(v,9,idx,1152,
   {"clustered":true,"mesh_tasks":true,"unlit":true,"no_cull":nocull})
assert(is_dict(mesh) && meshlets.meshlet_count(mesh.get("meshlet_data",0))==3 &&
   mesh.get("mesh_task_data",0),"three real GPU meshlets")
def bool cone=common.env_truthy("NYTRIX_VK_HIZ_CONE")
mut int reference=0
for frame in range(2) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   assert(postfx.prepare_scene({},model,ident,gfx.BLACK,mesh,true),"certified opaque pass")
   gfx.set_view_proj(ident,true)
   gfx.set_model_matrix(model)
   assert(gfx.draw_mesh(mesh),"single-sided mesh task draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"hardware framebuffer")
   def ptr pixels=fb.get("data")
   assert(pixels && (nocull ? load8(pixels,4*(152*320+80))>100 : load8(pixels,4*(152*320+80))<10) &&
      load8(pixels,4*(148*320+160))>100 &&
      load8(pixels,4*(152*320+240))>100,
      "front and mixed cones visible, back cone hardware-culled")
   mut int hash=2166136261
   for i in range(320*240*4) { hash=(hash^int(load8(pixels,i)))*16777619 }
   free(pixels)
   if frame==0 { reference=hash }
   else { assert(hash==reference,"consecutive frames preserve pixels") }
   vk.wait_idle()
   assert(depth.task_culled()==(cone && !nocull ? 1 : 0),"single-sided cone only, double-sided retains all")
}

print("VULKAN-HIZ-CONE-OK active="+to_str(cone)+" culled="+to_str(depth.task_culled())+" hash="+to_str(reference))
vk.wait_idle()
assert(gfx.mesh_destroy(mesh),"mesh released")
free(idx) free(v)
gfx.shutdown()
