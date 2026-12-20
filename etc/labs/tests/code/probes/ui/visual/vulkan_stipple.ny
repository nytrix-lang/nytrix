;; Real Vulkan MASK-material bitwise stipple. Compare with
;; NYTRIX_VK_STIPPLE=0/1 NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_HEADLESS=1.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk as vk

assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(160,128,"Depth stipple",0,false,false,1),"real Vulkan init")
assert(gfx.vk_available(),"native Vulkan")
def mat=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
def ptr v=zalloc(4*64)
def ptr idx=zalloc(6*2)
gfx.push_vertex(v,-0.5,-0.5,0.5,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,64),0.5,-0.5,0.5,1.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,128),0.5,0.5,0.5,1.0,1.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,192),-0.5,0.5,0.5,0.0,1.0,gfx.WHITE)
store16(idx,0,0) store16(idx,1,2) store16(idx,2,4)
store16(idx,0,6) store16(idx,2,8) store16(idx,3,10)
def opts=dict(4)
opts["unlit"]=true
opts["no_cull"]=true
def mesh=gfx.mesh_create_indexed(v,4,idx,6,opts)
assert(is_dict(mesh),"masked immutable quad")
def blend=common.env_truthy("NYTRIX_VK_STIPPLE_BLEND_TEST")
mesh["alpha_u32"]=blend ? 2 : (1|(128<<8))
def enabled=common.env_truthy("NYTRIX_VK_STIPPLE")
mut int reference=0
mut int coverage=0
for frame in range(2) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin mask")
   gfx.set_view_proj(mat,true)
   gfx.set_model_matrix(mat)
   assert(gfx.draw_mesh(mesh),"real MASK draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"RGBA snapshot")
   def ptr p=fb.get("data")
   assert(p,"mapped pixels")
   mut int lit=0
   for y in range(36,92) {
      for x in range(48,112) {
         if load8(p,(y*160+x)*4)>100 { lit+=1 }
      }
   }
   assert(lit>0 && (enabled && !blend ? lit>1350 && lit<2500 : lit>3500),
      "stipple affects MASK only, preserving BLEND mode")
   mut int hash=2166136261
   for i in range(160*128*4) { hash=(hash^int(load8(p,i)))*16777619 }
   free(p)
   if frame==0 { reference=hash coverage=lit }
   else { assert(hash==reference && coverage==lit,"static bitwise pattern has no temporal shimmer") }
}

vk.wait_idle()
assert(gfx.mesh_destroy(mesh),"release mesh")
free(idx) free(v)
gfx.shutdown()
print("VULKAN-STIPPLE-OK active="+to_str(enabled)+" blend="+to_str(blend)+" lit="+to_str(coverage)+" hash="+to_str(reference))
