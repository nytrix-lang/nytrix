;; Native production scene extraction (three authored BLEND surfaces and a
;; smaller opaque rear surface). The front two cross at the screen center,
;; so correct compositing requires per-pixel order, not a part-level sort.
;; Run with NY_GLTF_AUTO_FIT=0 NYTRIX_VK_DEPTH_PEEL=1 and reverse Z=0/1.
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.backend.vk as vk

def int W=160,H=128
assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(W,H,"Scene depth peeling",0,false,false,1),"real native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"no backend fallback")
def sc=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/depth-peel-crossing.gltf")
assert(sc.get("has_blend",false) && int(sc.get("gpu_parts_count",0))==4,"authored mixed-alpha geometry")
def ident=mat.mat4_identity()
assert(postfx.scene_peel_requested(sc),"production peel route requested")

;; A later ordinary draw should see the restored nearest D32. Cover the
;; viewport with yellow at depth 0.5 (behind both crossing front surfaces).
def ptr v=zalloc(4*64), idx=zalloc(6*2)
def int yellow=gfx.color_pack(1.0,1.0,0.0,1.0)
gfx.push_vertex(v,-1.0,-1.0,0.5,0.0,0.0,yellow)
gfx.push_vertex(v+64,1.0,-1.0,0.5,1.0,0.0,yellow)
gfx.push_vertex(v+128,1.0,1.0,0.5,1.0,1.0,yellow)
gfx.push_vertex(v+192,-1.0,1.0,0.5,0.0,1.0,yellow)
store16(idx,0,0) store16(idx,1,2) store16(idx,2,4)
store16(idx,0,6) store16(idx,2,8) store16(idx,3,10)
def overlay=gfx.mesh_create_indexed(v,4,idx,6,{"no_cull":true,"unlit":true,"clustered":false})
assert(is_dict(overlay),"ordinary geometry for depth restoration test")
overlay["vc_mode"]=1

fn pixel(ptr p,int x,int y) list {
   def k=4*(y*W+x)
   [int(load8(p,k)),int(load8(p,k+1)),int(load8(p,k+2)),int(load8(p,k+3))]
}

fn near(list a,list b) bool {
   for i in range(4) { if int(abs(int(a[i])-int(b[i])))>2 { return false } }
   true
}

mut int reference=0
for frame in range(6) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin native scene frame")
   if frame==2 {
      gfx.set_view_proj(ident,true)
      gfx.set_model_matrix(ident)
      assert(gfx.draw_mesh_group(sc),"ordinary material route after peel")
   } else {
      assert(postfx.render_scene_transparency(sc,ident,ident,frame>=4 ? 8 : 4),"production multi-layer capture")
      if frame==5 { assert(gfx.draw_mesh(overlay),"ordinary draw sees restored depth") }
   }
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit scene")
   def fb=gfx.read_framebuffer()
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p,"native pixels")
   def a=pixel(p,48,64), b=pixel(p,112,64), c=pixel(p,20,64), d=pixel(p,140,64), e=pixel(p,2,2)
   print("SCENE-PEEL-SAMPLES "+to_str([a,b,c,d,e]))
   if frame!=2 {
      assert(near(a,[159,96,63,255]) && near(b,[96,159,63,255]),"per-pixel crossing order and opaque rear")
      assert(near(c,[128,64,32,255]) && near(d,[64,128,32,255]),"three transparent layers over background")
      assert(near(e,frame==5 ? [255,255,0,255] : [0,0,0,255]),"background or later geometry preserved")
   }
   mut int hash=2166136261
   for i in range(W*H*4) { hash=((hash^int(load8(p,i)))*16777619)&0xffffffff }
   free(p)
   if frame==0 { reference=hash }
   elif frame==2 || frame==5 { assert(hash!=reference,"ordinary ordering or later geometry changes image") }
   else { assert(hash==reference,"repeat frame, reuse after skip and larger layer budget parity") }
}

vk.wait_idle()
assert(gfx.mesh_destroy(overlay),"destroy ordinary geometry")
free(idx) free(v)
assert(scene.destroy_scene(sc),"destroy scene")
gfx.shutdown()
print("VULKAN-SCENE-DEPTH-PEEL-OK hash="+to_str(reference))
