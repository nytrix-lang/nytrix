;; Native Vulkan visual regression for the *Engine scene-group* foliage path.
;; Run: NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;;   build/release/ny-full --run=jit --no-progress \
;;   etc/labs/tests/code/probes/ui/visual/engine_foliage.ny
;; Unlike the editor-only shape, this checks real framebuffer pixels and that
;; the standard Engine scene-destroy path releases/regenerates its mesh.
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.engine.world.ground.foliage as foliage

def int W=320
def int H=240
assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(W,H,"Engine procedural foliage pixels",0,false,false,1),"real native Vulkan window")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"not a mock or software fallback")
def proj=mat.mat4_perspective(0.85,float(W)/float(H),0.1,120.0)
def view=mat.mat4_look_at_into_xyz(22.0,21.0,29.0,0.0,10.0,0.0,0.0,1.0,0.0,mat.mat4_identity())
def vp=mat.mat4_mul_into(proj,view,mat.mat4_identity())
def ident=mat.mat4_identity()

fn frame(any owner) list {
   assert(gfx.begin_frame_clear(0xff171b24),"begin native scene frame")
   assert(gfx.set_view_proj(vp),"Engine perspective camera")
   gfx.set_model_matrix(ident)
   if is_dict(owner) {
      assert(gfx.draw_mesh_group(owner),"draw through real Engine scene group, not lab mesh shortcut")
   }
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit opaque geometry")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"native framebuffer readback")
   def ptr pixels=fb.get("data",0)
   assert(pixels,"valid pixel pointer")
   mut int hash=2166136261
   mut int greens=0
   mut int browns=0
   for i in range(W*H) {
      def int r=int(load8(pixels,i*4))
      def int g=int(load8(pixels,i*4+1))
      def int b=int(load8(pixels,i*4+2))
      if g>r+15 && g>b+8 && g>50 { greens+=1 }
      if r>g+15 && g>b+5 && r>50 { browns+=1 }
      hash=((hash^r)*16777619)&0xffffffff
      hash=((hash^g)*16777619)&0xffffffff
      hash=((hash^b)*16777619)&0xffffffff
   }
   free(pixels)
   [hash,greens,browns]
}

def first=foliage.create_scene(42)
assert(int(first.get("procedural_faces",0))>0,"real opaque mesh group")
def a=frame(first)
assert(int(a.get(1,0))>150 && int(a.get(2,0))>10,"green canopy and brown opaque bark pixels")
assert(scene.destroy_scene(first) && first.get("parts",[]).len==0,"scene replacement frees old group")
def second=foliage.create_scene(43)
def b=frame(second)
assert(int(b.get(1,0))>150 && int(b.get(2,0))>10 && int(b.get(0))!=int(a.get(0)),"second seed changes native rendered pixels")
assert(scene.destroy_scene(second) && second.get("parts",[]).len==0,"second scene released")
def regenerated=foliage.create_scene(42)
def c=frame(regenerated)
assert(c==a,"recreated seed reproduces exact Engine framebuffer and materials")
assert(scene.destroy_scene(regenerated) && regenerated.get("parts",[]).len==0,"regeneration release")
def blank=frame(0)
assert(int(blank.get(0))!=int(a.get(0)) && int(blank.get(0))!=int(b.get(0)) && int(blank.get(1,0))==0,
   "empty Engine scene presents no ghost foliage")
print("ENGINE-FOLIAGE-PIXELS-OK seeds=42/43/42 hashes="+to_str([a.get(0),b.get(0),c.get(0),blank.get(0)]))
gfx.shutdown()
