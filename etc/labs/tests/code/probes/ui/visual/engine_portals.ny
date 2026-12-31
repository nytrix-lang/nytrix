;; Exercise the renderer targets with real submissions, readback, and
;; teardown. Run in a private X server with only the lavapipe ICD enabled.
use core
use core.os.render as gfx
use core.os.render.backend.vk.renderer as vk
use core.os.render.viewer.engine.world.parts.gateview as gate
use core.os.render.viewer.graphics.geometry.matrix as m

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(256,128,"Portal targets",0,false,false,1),"Vulkan window")
assert(gfx.get_active_backend()==gfx.BACKEND_VK,"real Vulkan only")
mut int slots=0
for cycle in range(32) {
   mut list ids=[]
   for pass in range(2) {
      assert(gfx.begin_frame_clear(0xff171b24),"portal capture")
      assert(vk.portal_capture(-1)<0 && vk.portal_capture(3)<0,"bounded views")
      for i in range(3) {
         def color=[[0.9,0.1,0.1,1.0],[0.1,0.9,0.1,1.0],[0.1,0.1,0.9,1.0]]
         _=gfx.clear_background(color[i])
         _=gfx.subview_clip(i*84,0,84,128)
         def int tex=vk.portal_capture(i)
         _=gfx.subview_clip(0,0,-1,-1)
         assert(tex>=0 && vk.portal_current(i)==tex,"live target")
         if pass==0 {
            assert(!ids.contains(tex),"adjacent portals have independent images")
            ids=ids.append(tex)
         } else { assert(ids[i]==tex,"reuse until release") }
      }
      _=gfx.clear_background([0.0,0.0,0.0,1.0])
      _=gfx.clear_depth()
      gfx.set_view_proj(m.mat4_ortho(0.0,256.0,0.0,128.0,0.01,10.0),true)
      for i in range(3) {
         def model=m.mat4_scale(60.0,52.0,1.0)
         model[14]=42.0+84.0*i model[15]=64.0 model[16]= -1.0
         gfx.set_model_matrix(model)
         def ptr buffer=gate.window(false,ids[i])
         assert(buffer && gfx.draw_effect_vertices(buffer,gate.COUNT,true),"submit fan")
         free(buffer)
      }
      if pass==1 { gfx.request_frame_capture() }
      assert(gfx.end_frame() && gfx.renderer_wait_idle(),"finish portal pass")
      if pass==1 {
         def fb=gfx.read_framebuffer()
         def ptr pixels=fb["data"]
         def int clear=load32(pixels,0)
         mut list seen=[]
         for i in range(3) {
            def int at=4*(64*256+42+i*84)
            def int value=load32(pixels,at)
            assert(value!=clear && !seen.contains(value),"three different views")
            assert(load32(pixels,at-40*4)==clear,"no colour outside the disk")
            seen=seen.append(value)
         }
         free(pixels)
      }
   }
   if cycle==0 { slots=gfx.texture_count() }
   assert(gfx.texture_count()==slots,"texture slots plateau")
   vk.portal_release() vk.portal_release()
   for i in range(3) { assert(vk.portal_current(i)<0,"no dangling target") }
}

assert(gfx.shutdown(),"clean Vulkan shutdown")
print("PORTAL-TARGETS-OK cycles",32,"texture slots",slots)
