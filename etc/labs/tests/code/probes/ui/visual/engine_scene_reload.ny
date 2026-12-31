;; Real Vulkan regression for a reload through the same resource lifetime
;; used by Engine: construct the replacement, destroy the outgoing scene.
;; Run in an isolated configuration:
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;;   build/release/ny-full --run=jit --no-progress
;;   etc/labs/tests/code/probes/ui/visual/engine_scene_reload.ny
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.scene as renderer
use core.os.render.viewer.engine.editor.inspect.visibility as vis

def int W=320
def int H=240
assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(W,H,"Engine scene reload",0,false,false,1),"real Vulkan renderer")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"not a mock or software raster fallback")
def identity=mat.mat4_identity()
def view=mat.mat4_look_at([0.0,36.0,180.0],[0.0,36.0,0.0],[0.0,1.0,0.0])
def vp=mat.mat4_mul(mat.mat4_ortho(-60.0,60.0,-45.0,45.0,0.1,400.0),view)

@effects(all)
fn capture(dict group,str label) list {
   assert(gfx.begin_frame_clear(0xff171b24),"begin frame")
   gfx.set_view_proj(vp,true)
   gfx.set_model_matrix(identity)
   gfx.set_unlit(true)
   assert(renderer.scene_fast_draw(group,identity),"actual Engine grouped draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"capture")
   def ptr p=__ffi_untag_ptr(fb.get("data",0))
   assert(p,"framebuffer data")
   mut int hash=2166136261
   mut int pixels=0
   def bg=load32(p,0)
   for i in range(W*H) {
      def c=load32(p,i*4)
      if c!=bg { pixels+=1 }
      hash=((hash^c)*16777619)&0xffffffff
   }
   free(p)
   print(label,"draw records",group.get("gpu_parts_count",0),"cached",group.get("cached",false),
      "hidden",vis.hidden_count(group),"pixels",pixels,"hash",hash)
   [pixels,hash]
}

def a_path="etc/labs/tests/code/probes/ui/fixtures/hierarchy-eight.gltf"
use core.os (temp_dir,file_remove)
use core.os.render.viewer.play.props as props
use core.math.parse.3d.gltf.builder as gb

def b_path=temp_dir()+"/ny-reload-"+to_str(ticks())+".glb"
def barrel=props.create("Barrel")

;; Match the 72-unit height of the hierarchy in the same camera.
barrel["doc"]["nodes"][0]["scale"]=[80.0,80.0,80.0]
assert(gb.write_glb(barrel,b_path),"generate two-material barrel")
def a=renderer.load_scene_path(a_path)
assert(is_dict(a) && int(a.get("gpu_parts_count",0))==8,"Hierarchy has eight actual GPU draws")
def initial=capture(a,"Hierarchy first")
assert(int(initial[0])>1000,"Hierarchy visibly drawn")
assert(vis.set_node_visible(a,-1,false),"hide all actual Hierarchy draw records")
assert(vis.hidden_count(a)==8 && capture(a,"Hierarchy hidden")[0]==0,"hidden geometry is absent")
def b=renderer.load_scene_path(b_path)
assert(is_dict(b) && renderer.destroy_scene(a),"load barrel and release outgoing Hierarchy")
def drum=capture(b,"Barrel")
assert(int(drum[0])>1000 && drum!=initial,"different asset visibly drawn")
def restored=renderer.load_scene_path(a_path)
assert(is_dict(restored) && renderer.destroy_scene(b),"reload Hierarchy and release barrel")
assert(restored.get("cached",false) && int(restored.get("gpu_parts_count",0))==8,"hot reload has valid GPU draws")
assert(vis.hidden_count(restored)==0 && vis.revision(restored)==0,"visibility belongs to the old scene instance")
assert(capture(restored,"Hierarchy reloaded")==initial,"actual cache-hit framebuffer is pixel-identical")
assert(renderer.destroy_scene(restored),"release restored scene")
gfx.shutdown()
assert(is_ok(file_remove(b_path)),"remove reload fixture")
print("ENGINE-SCENE-RELOAD-PIXELS-OK")
