;; Real Vulkan lit-only world-space fog far clamp. Run on/off with
;; NYTRIX_VK_FOG_FAR=0/1 NYTRIX_VK_FOG_NEAR_PERCENT=0
;; NYTRIX_VK_FOG_R=0 NYTRIX_VK_FOG_G=255 NYTRIX_VK_FOG_B=0.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk as vk

assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(160,128,"Fog far clamp",0,false,false,1),"real Vulkan init")
assert(gfx.vk_available(),"native Vulkan")
def ident=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
def ptr v=zalloc(4*64)
def ptr idx=zalloc(12)
gfx.push_vertex(v,-0.9,-0.5,0.5,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,64),0.9,-0.5,0.5,1.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,128),0.9,0.5,0.5,1.0,1.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,192),-0.9,0.5,0.5,0.0,1.0,gfx.WHITE)
store16(idx,0,0) store16(idx,1,2) store16(idx,2,4)
store16(idx,0,6) store16(idx,2,8) store16(idx,3,10)
def opts=dict(4)
opts["no_cull"]=true
opts["unlit"]=false
def mesh=gfx.mesh_create_indexed(v,4,idx,6,opts)
assert(is_dict(mesh),"lit quad created")
def fog=common.env_truthy("NYTRIX_VK_FOG_FAR")
mut int reference=0
for frame in range(2) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   gfx.set_cam_pos(-0.5,0.0,0.5)
   gfx.set_view_proj(ident,true)
   gfx.set_model_matrix(ident)
   assert(gfx.draw_mesh(mesh),"material lit draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"RGBA captured")
   def ptr p=fb.get("data")
   assert(p,"frame pixels")
   def int near=4*(64*160+40)
   def int far=4*(64*160+120)
   def int background=4*(4*160+4)
   assert(load8(p,background)==0 && load8(p,background+1)==0 && load8(p,background+2)==0,
      "background outside geometry remains clear with fog")
   print("[fog] near RGB",load8(p,near),load8(p,near+1),load8(p,near+2),
      "far RGB",load8(p,far),load8(p,far+1),load8(p,far+2))
   if fog {
      assert(load8(p,far+1)>load8(p,far)+50 &&
         load8(p,far+1)>load8(p,far+2)+50,"far lit surface clamps to green fog")
   } else {
      def int delta=int(load8(p,far+1))-int(load8(p,far))
      assert(delta>-100 && delta<100,
         "baseline material remains non-fog color")
   }
   mut int hash=2166136261
   for i in range(160*128*4) { hash=(hash^int(load8(p,i)))*16777619 }
   free(p)
   if frame==0 { reference=hash }
   else { assert(hash==reference,"stable fog geometry across frames") }
}

vk.wait_idle()
assert(gfx.mesh_destroy(mesh),"mesh released")
free(idx) free(v)
gfx.shutdown()
print("VULKAN-FOG-FAR-OK active="+to_str(fog)+" hash="+to_str(reference))
