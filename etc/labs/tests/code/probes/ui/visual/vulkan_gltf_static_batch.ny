;; Native Vulkan authored static node batches. Run twice with
;; NY_UI_MERGE_BAKE_MODEL=0 and =1; hashes must match exactly.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.geometry.matrix as mat

def int W=320
def int H=240
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"Static batch",0,false,false,1),"real native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"no mock fallback")
def sc=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/standard-static-batch.gltf")
def bool merged=common.env_truthy("NY_UI_MERGE_BAKE_MODEL")
assert(int(sc.get("gpu_parts_count",0))==(merged ? 1 : 4),"static part count: "+to_str(sc.get("gpu_parts_count",0)))
def ident=mat.mat4_identity()
assert(gfx.begin_frame_clear(0xff171b24),"begin native scene frame")
gfx.set_view_proj(ident)
gfx.set_model_matrix(ident)
assert(scene.scene_fast_draw(sc,ident),"loaded scene")
gfx.request_frame_capture()
assert(gfx.end_frame(),"submit")
def fb=gfx.read_framebuffer()
def ptr a=gfx._snapshot_data_ptr(fb.get("data",0))
assert(a,"native pixels")
def stats=gfx.renderer_frame_stats()
assert(int(stats.get("triangles",0))==4 && int(stats.get("indexed_draws",0))==(merged ? 1 : 4),"actual static batch counters")
mut int colored=0, hash=2166136261
for i in range(W*H) {
   def int r=int(load8(a,4*i)), g=int(load8(a,4*i+1)), b=int(load8(a,4*i+2))
   if g>r+15 && g>b+15 { colored+=1 }
   hash=((hash^r)*16777619)&0xffffffff
   hash=((hash^g)*16777619)&0xffffffff
   hash=((hash^b)*16777619)&0xffffffff
}

assert(colored>2000,"nonblank scene")
free(a)
assert(scene.destroy_scene(sc),"release loaded scene")
gfx.shutdown()
print("STATIC-BATCH-OK merged="+to_str(merged)+" draws="+to_str(stats.get("indexed_draws",0))+" colored="+to_str(colored)+" hash="+to_str(hash))
