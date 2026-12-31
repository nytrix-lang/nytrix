;; Real single-sample Vulkan coverage parity; run twice with
;; NYTRIX_VK_SUBPIXEL_CULL=0/1 NYTRIX_VK_ALLOW_HEADLESS=1
;; NY_UI_HEADLESS=1 NY_UI_BACKEND=none NY_UI_RENDER_FALLBACK=0.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.viewer.graphics.geometry.meshlets as meshlets

def bool msaa4=common.env_truthy("NY_HIZ_TEST_MSAA4")
assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(320,240,"Subpixel meshlet",0,false,false,msaa4 ? 4 : 1),"real Vulkan initialized")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"native renderer, no mock fallback")
def ident=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
def ptr v=zalloc(6*64)
def ptr idx=zalloc(768*2)
def f64 tx=0.003125
def f64 ty=0.0041666666667

;; First meshlet is between centers; second surrounds one pixel center.
for i in range(2) {
   def ptr base=ptr_add(v,int(i)*192)
   def f64 x=i==0 ? 0.0 : tx
   def f64 y=i==0 ? 0.0 : ty
   gfx.push_vertex(base,x-0.0002,y-0.0002,0.5,0.0,0.0,gfx.WHITE)
   gfx.push_vertex(ptr_add(base,64),x+0.0002,y-0.0002,0.5,0.0,0.0,gfx.WHITE)
   gfx.push_vertex(ptr_add(base,128),x,y+0.0002,0.5,0.0,0.0,gfx.WHITE)
   for j in range(128) {
      store16(idx,3*i,2*(384*i+3*j))
      store16(idx,3*i+1,2*(384*i+3*j+1))
      store16(idx,3*i+2,2*(384*i+3*j+2))
   }
}

def m=gfx.mesh_create_indexed(v,6,idx,768,{"clustered":true,"mesh_tasks":false,"unlit":true,"no_cull":true})
assert(is_dict(m) && meshlets.meshlet_count(m.get("meshlet_data",0))==2,"two indexed meshlets")
def bool subpixel=common.env_truthy("NYTRIX_VK_SUBPIXEL_CULL")
def bool effective=subpixel && !msaa4
mut ptr base=0
for frame in range(2) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin render")
   gfx.set_view_proj(ident,true)
   gfx.set_model_matrix(ident)
   assert(gfx.draw_mesh(m),"draw through indexed fallback")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit render")
   def triangles=int(vk.frame_stats().get("triangles",-1))
   assert(triangles==(effective ? 128 : 256),"sample-free triangles omitted only for MSAA=1")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"real Vulkan framebuffer")
   def ptr pixels=fb.get("data")
   assert(pixels,"captured pixels")
   if base {
      assert(memcmp(base,pixels,320*240*4)==0,"frame-to-frame pixel parity")
      free(pixels)
   } else { base=pixels }
}

mut int fnv=2166136261
mut int lit=0
for i in range(320*240*4) {
   def k=int(load8(base,i))
   fnv=(fnv^k)*16777619
   if i%4==0 && k>64 { lit+=1 }
}

if !msaa4 { assert(lit>0 && lit<10,"one subpixel triangle genuinely covers a pixel sample") }
print("VULKAN-HIZ-SUBPIXEL-OK triangles="+to_str(effective ? 128 : 256)+" lit="+to_str(lit)+" hash="+to_str(fnv))
free(base)
vk.wait_idle()
assert(gfx.mesh_destroy(m),"release mesh")
free(idx) free(v)
gfx.shutdown()
