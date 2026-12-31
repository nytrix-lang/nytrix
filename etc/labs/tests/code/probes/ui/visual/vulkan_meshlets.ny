;; Run on a Vulkan-capable host:
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1 build/release/ny-full --run=jit --no-progress etc/labs/tests/code/probes/ui/visual/vulkan_meshlets.ny
use core
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.viewer.graphics.geometry.meshlets as meshlets

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(320,240,"Meshlet fallback",0,false,false,1),"Vulkan window")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real Vulkan backend")
def vp=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
def outside=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,10.0,0.0,0.0,1.0]

fn exercise(bool wide) {
   def int es=wide ? 4 : 2
   def ptr v=zalloc(9*64)
   def ptr idx=zalloc(1152*es)
   for c in range(3) {
      def f64 x=c==0 ? -0.5 : (c==1 ? 5.0 : 0.5)
      gfx.push_vertex(v+c*192,x-0.3,-0.5,0.5,0.0,0.0,gfx.WHITE)
      gfx.push_vertex(v+c*192+64,x+0.3,-0.5,0.5,1.0,0.0,gfx.WHITE)
      gfx.push_vertex(v+c*192+128,x,0.5,0.5,0.5,1.0,gfx.WHITE)
      for i in range(384) {
         if wide { store32(idx,c*3+i%3,(c*384+i)*es) }
         else { store16(idx,c*3+i%3,(c*384+i)*es) }
      }
   }
   def m=gfx.mesh_create_indexed(v,9,idx,1152,{"clustered":true,"unlit":true,"no_cull":true,"index_type_u32":wide})
   assert(is_dict(m) && meshlets.meshlet_count(m.get("meshlet_data",0))==3,"retained three meshlets")
   mut ptr reference=0
   for frame in range(3) {
      assert(gfx.begin_frame_clear(gfx.BLACK),"begin GPU frame")
      gfx.set_view_proj(vp,frame>0)
      gfx.set_model_matrix(frame==2 ? outside : vp)
      assert(gfx.draw_mesh(m),"draw mesh through facade")
      gfx.request_frame_capture()
      assert(gfx.end_frame(),"submit frame")
      def stats=vk.frame_stats()
      def n=frame==0 ? 384 : (frame==1 ? 256 : 0)
      assert(stats.get("triangles",-1)==n,"culled primitive count reaches Vulkan")
      def fb=gfx.read_framebuffer()
      assert(is_dict(fb),"capture")
      def ptr pixels=fb.get("data")
      assert(pixels,"pixels")
      if frame==0 {
         assert(load8(pixels,4*(120*320+80))>100 && load8(pixels,4*(120*320+240))>100,"both triangles visible")
         reference=pixels
      } elif frame==1 {
         assert(memcmp(reference,pixels,320*240*4)==0,"culled image identical to full indexed draw")
         free(pixels)
      } else {
         assert(load8(pixels,4*(120*320+80))<10 && load8(pixels,4*(120*320+240))<10,"fully culled mesh absent")
         free(pixels)
      }
   }
   free(reference)
   vk.wait_idle()
   assert(gfx.mesh_destroy(m) && !m.get("meshlet_data",0),"release meshlet allocation")
}

exercise(false)
exercise(true)
gfx.shutdown()
print("VULKAN-MESHLET-FALLBACK-OK")
