;; Headless GPU regression. Run with NYTRIX_VK_HIZ=1 NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1.
;; Repeat with NYTRIX_VK_INDIRECT=1 and VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation.
use core.common as common
use core
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.geometry.indirect as stream
use core.os.render.backend.vk.renderer as pass
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.viewer.graphics.visibility.hiz as hiz
use core.os.render.viewer.graphics.geometry.clusters as geo
use core.os.render.viewer.graphics.geometry.meshlets as meshlets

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
      assert(hiz.occluded_box(depth,159.0,119.0,0.65,161.0,121.0,0.75),"real D32 pyramid rejects fully covered thin box")
      assert(!hiz.occluded_box(depth,0.0,0.0,0.65,2.0,2.0,0.75) &&
         !hiz.occluded_box(depth,159.0,119.0,-0.3,161.0,121.0,0.1),"uncovered and near-clipped bounds survive")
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

;; Exercise the Engine-facing two-pass entry point with all studio lighting
;; effects off. Only an explicitly stable opaque revision enables Hi-Z.
assert(!lighting.active(),"isolated test starts without optional lighting")
def ident=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
def dict surface=dict(4)
surface["ptr"]=v
surface["count"]=3
surface["unlit"]=true
surface["no_cull"]=true
def scene={"occlusion_revision":77}
for i in range(5) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"second two-pass frame")
   assert(postfx.prepare_scene(scene,ident,vp,gfx.BLACK,surface),"Hiz-only Engine depth prepass")
   def depth=pass.meshlet_depth(77)
   if i>=4 {
      assert(depth && hiz.occluded_box(depth,159.0,119.0,0.65,161.0,121.0,0.75),"Engine entry point supplies stable live D32 HZB")
   } else { assert(!depth,"no early reuse of incomplete Engine depth") }
   assert(gfx.draw_mesh(surface),"second opaque pass")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit HZB-only frame")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"Hiz-only screenshot")
   def pixels=fb.get("data")
   assert(load8(pixels,4*(120*320+160))>100 && load8(pixels,0)<10,"Hiz-only path preserves visible result")
   free(pixels)
}

;; A camera move must not make the just-recorded VP validate the previous
;; completed depth image, even when the opaque scene revision is unchanged.
def shifted_vp=[0.00625,0.0,0.0,0.0,0.0,-0.0083333333,0.0,0.0,0.0,0.0,1.0,0.0,-0.8,1.0,0.1,1.0]
assert(gfx.begin_frame_clear(gfx.BLACK),"camera-transition HZB frame")
assert(postfx.prepare_scene(scene,ident,shifted_vp,gfx.BLACK,surface),"record changed camera without changing geometry")
assert(!pass.meshlet_depth(77),"current VP never aliases previous completed HZB")
assert(gfx.end_frame(),"submit camera-transition frame")

;; This draws through the real indexed meshlet fallback, with one large
;; opaque occluder meshlet and a second meshlet completely behind it.
def mv=zalloc(6*64)
def mi=zalloc(768*2)
gfx.push_vertex(mv,40.0,20.0,0.0,0.0,0.0,gfx.WHITE)
gfx.push_vertex(mv+64,280.0,20.0,0.0,0.0,0.0,gfx.WHITE)
gfx.push_vertex(mv+128,160.0,220.0,0.0,0.0,0.0,gfx.WHITE)
gfx.push_vertex(mv+192,150.0,105.0,0.7,0.0,0.0,gfx.WHITE)
gfx.push_vertex(mv+256,170.0,105.0,0.7,0.0,0.0,gfx.WHITE)
gfx.push_vertex(mv+320,160.0,125.0,0.7,0.0,0.0,gfx.WHITE)
for i in range(128) {
   for j in range(3) {
      store16(mi,j,2*(3*i+j))
      store16(mi,3+j,2*(384+3*i+j))
   }
}

def clustered=gfx.mesh_create_indexed(mv,6,mi,768,{"clustered":true,"mesh_tasks":false,"unlit":true,"no_cull":true})
assert(is_dict(clustered) && meshlets.meshlet_count(clustered.get("meshlet_data",0))==2,"two real indexed meshlets")
def live_scene={}
mut int baseline_triangles= -1
mut int culled_triangles= -1
mut ptr baseline_pixels=0
mut int stable_revision=0
for i in range(5) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"indexed HZB frame")
   assert(postfx.prepare_scene(live_scene,ident,vp,gfx.BLACK,clustered,true),"certified static Engine first pass")
   def current_revision=hiz.active_revision()
   assert(current_revision>0 && (stable_revision==0 || current_revision==stable_revision),"stable automatic scene revision")
   stable_revision=current_revision
   gfx.set_view_proj(vp,true)
   gfx.set_model_matrix(ident)
   assert(gfx.draw_mesh(clustered),"meshlet second pass")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit indexed HZB")
   def stats=vk.frame_stats()
   def triangles=int(stats.get("triangles",-1))
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"indexed HZB framebuffer")
   def ptr pixels=fb.get("data")
   if i==0 { baseline_triangles=triangles baseline_pixels=pixels }
   else {
      assert(memcmp(baseline_pixels,pixels,320*240*4)==0,"HZB indexed image matches unculled image")
      if i==4 {
         assert(triangles>=0 && triangles<baseline_triangles,"kernel depth suppressed real meshlet draws")
         culled_triangles=triangles
      }
      free(pixels)
   }
}

print("HZB-INDEXED-CULL baseline="+to_str(baseline_triangles)+" culled="+to_str(culled_triangles))

;; A frame with no prepass must ignore a still resident depth pyramid, even
;; though the view/projection and static geometry have not changed.
assert(gfx.begin_frame_clear(gfx.BLACK),"frame without HZB prepass")
assert(hiz.active_revision()==0,"frame start clears stale HZB activation")
gfx.set_view_proj(vp,true)
gfx.set_model_matrix(ident)
assert(gfx.draw_mesh(clustered),"full mesh visible without prepass")
assert(gfx.end_frame(),"submit without HZB prepass")
assert(int(vk.frame_stats().get("triangles",-1))==256,"uncertified frame retains every meshlet")

;; Revision changes invalidate prior GPU depth without needing a GPU wait.
live_scene["geometry_revision"]=1
assert(gfx.begin_frame_clear(gfx.BLACK),"edited scene frame")
assert(postfx.prepare_scene(live_scene,ident,vp,gfx.BLACK,clustered,true),"edited scene renders complete prepass")
assert(hiz.active_revision()>stable_revision && !pass.meshlet_depth(hiz.active_revision()),"changed scene cannot reuse old pyramid")
gfx.set_view_proj(vp,true)
gfx.set_model_matrix(ident)
assert(gfx.draw_mesh(clustered),"edited scene remains visible")
assert(gfx.end_frame(),"submit edited frame")
def relocated=[0.00625,0.0,0.0,0.0,0.0,-0.0083333333,0.0,0.0,0.0,0.0,1.0,0.0,-0.85,1.0,0.1,1.0]
def old_revision=hiz.active_revision()
assert(gfx.begin_frame_clear(gfx.BLACK),"moved scene frame")
assert(postfx.prepare_scene(live_scene,relocated,vp,gfx.BLACK,clustered,true),"model change gets fresh revision")
assert(hiz.active_revision()>old_revision && !pass.meshlet_depth(hiz.active_revision()),"moved occluder invalidates stored depth")
assert(gfx.end_frame(),"submit moved frame")
clustered["alpha_u32"]=2
assert(gfx.begin_frame_clear(gfx.BLACK),"masked scene frame")
assert(!postfx.prepare_scene(live_scene,ident,vp,gfx.BLACK,clustered,true) && hiz.active_revision()==0,"uncertain opacity disables depth culling")
assert(gfx.end_frame(),"submit masked frame")
free(baseline_pixels)
assert(gfx.mesh_destroy(clustered),"release indexed meshlets")
free(mi) free(mv)
free(ref) free(wide)
vk.wait_idle()
vk.destroy_static_buffer(b)
geo.release(p) geo.release(test)
free(v) free(idx) free(draws) free(out) free(dispatch)
gfx.shutdown()
print("INDIRECT-CUT-OK")
