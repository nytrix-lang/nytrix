;; Headless GPU regression. Run with NYTRIX_VK_HIZ=1 NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1.
;; Repeat with NYTRIX_VK_INDIRECT=1 and VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation.
use core.common as common
use core
use core.os.ui.render as gfx
use core.os.ui.render.vk as vk
use core.os.ui.render.vk.indirect as stream
use core.os.ui.render.vk.renderer as pass
use core.os.ui.render.framework.hiz as hiz
use core.os.ui.render.framework.geometry as geo

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(320,240,"Prepared",0,false,false,1),"Vulkan window")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"GPU backend")
def p=geo.create(2)
assert(geo.put(p,0,0.0,0.0,0.7,0.1,0.0,0.0,0.0,1.0,0.0,1.0),"leaf")
assert(geo.put(p,1,0.0,0.0,0.7,0.1,0.0,0.0,0.0,1.0,1.0,1e30),"parent")
def v=zalloc(256)
def idx=zalloc(12)
gfx.push_vertex(v,40.0,20.0,0.0,0.0,0.0,gfx.WHITE)
gfx.push_vertex(v+64,280.0,20.0,0.0,0.0,0.0,gfx.WHITE)
gfx.push_vertex(v+128,160.0,220.0,0.0,0.0,0.0,gfx.WHITE)
store16(idx,0,6) store16(idx,2,8) store16(idx,1,10)
def b=vk.create_static_indexed_buffer(v,3,idx,6)
assert(is_dict(b),"static mesh")
def draws=zalloc(40)
def out=zalloc(20)
def dispatch=zalloc(16)
assert(vk.indirect_write_draw_indexed_cmd(draws,20,3,1,3,0,0),"parent record")
assert(geo.select_cut(p,0.0,0.0,10.8,10.0,1.2)==1 && geo.indirect(p,draws,2,out,1,dispatch)==1,"one parent")
def indirect=common.env_truthy("NYTRIX_VK_INDIRECT")
def wide=malloc(20*(stream.capacity+1))
for index in range(stream.capacity+1) { memcpy(wide+index*20,out,20) }
def vp=[0.00625,0.0,0.0,0.0,0.0,-0.0083333333,0.0,0.0,0.0,0.0,1.0,0.0,-1.0,1.0,0.1,1.0]
def test=geo.create(1)
assert(geo.put(test,0,160.0,120.0,0.7,0.05,0.0,0.0,0.0,1.0,0.0,1e30),"occluded leaf")
mut ptr ref=0
for i in range(7) {
   gfx.begin_frame_clear(gfx.BLACK)
   assert(pass.begin_geometry_pass(2),"view depth pass")
   gfx.set_view_proj(vp)
   gfx.set_unlit(false)
   def depth=pass.meshlet_depth(42)
   if i<4 { assert(!depth,"unwritten slots cannot occlude") }
   if i>=4 {
      assert(depth && !pass.meshlet_depth(43),"completed revision only")
      assert(hiz.occluded(depth,160.0,120.0,0.7,0.05) && !hiz.occluded(depth,1.0,1.0,0.7,0.05),"real depth occludes only covered samples")
      assert(geo.select_cut(test,0.0,0.0,10.8,10.0,1.2,false,false,0.1,depth)==0,"meshlet behind the triangle")
   }
   assert(vk.draw_prepared(b,out,1),"depth geometry")
   assert(pass.finish_geometry_pass(42),"copy depth")
   gfx.clear_background(gfx.BLACK)
   gfx.set_ortho_2d(0.0,320.0,240.0,0.0)
   assert(!pass.meshlet_depth(42),"different camera rejects stale occlusion")
   gfx.set_unlit(true)
   store32(out,4,0)
   assert(!vk.draw_prepared(b,out,1),"invalid span must not draw")
   store32(out,3,0)
   if i==4 {
      ;; The first draw past capacity must use the direct fallback.
      assert(vk.draw_prepared(b,wide,stream.capacity+1),"full command buffer")
   } else { assert(vk.draw_prepared(b,out,1),"prepared cut") }
   assert(stream.submitted()==(indirect ? (i==4 ? stream.capacity : 2) : 0),"indirect count")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"capture")
   def ptr pixels=fb.get("data")
   assert(load8(pixels,4*(120*320+160))>100 && load8(pixels,0)<10,"triangle interior and background")
   if ref { assert(memcmp(ref,pixels,320*240*4)==0,"reuse after fence") free(pixels) }
   else { ref=pixels }
}

free(ref) free(wide)
vk.wait_idle()
vk.destroy_static_buffer(b)
geo.release(p) geo.release(test)
free(v) free(idx) free(draws) free(out) free(dispatch)
gfx.shutdown()
print("INDIRECT-CUT-OK")
