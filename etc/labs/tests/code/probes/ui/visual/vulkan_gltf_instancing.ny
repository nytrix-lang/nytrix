;; Real glTF EXT_mesh_gpu_instancing scene. Run with native Vulkan, auto-fit
;; disabled, NY_UI_GPU_INSTANCING=1. Compare both routes on the same buffers.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.backend.vk.geometry.instancing as instancing

def int W=320
def int H=240
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"glTF instancing",0,false,false,1),"real native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"no mock fallback")
def bool binary=common.env_truthy("NY_UI_TEST_INSTANCED_BINARY")
def group=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/standard-instancing."+(binary ? "glb" : "gltf"))
assert(is_dict(group) && int(group.get("gpu_parts_count",0))==4,"authored instance expansion retained")
def plan=group.get("instance_plan",{})
assert(instancing.run_count(plan)==1 && instancing.instance_count(plan)==4,"one actual GPU instance group")
def records=group.get("gpu_parts",[])
for i in range(1,4) {
   assert(int(records[i][2])==int(records[0][2]) && int(records[i][4])==int(records[0][4]),"one resident vertex and index allocation shared across instances")
}

def ident=mat.mat4_identity()

@effects(all)
fn capture(dict group,bool enabled) list {
   group["instance_disable"]=!enabled
   assert(gfx.begin_frame_clear(0xff171b24),"begin native frame")
   gfx.set_view_proj(ident)
   gfx.set_model_matrix(ident)
   gfx.set_cam_pos(0.0,0.0,3.0)
   assert(scene.scene_fast_draw(group,ident),"real loaded Engine scene")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"native framebuffer")
   def ptr px=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(px,"framebuffer data")
   def stats=gfx.renderer_frame_stats()
   [px,int(stats.get("indexed_draws",0)),int(stats.get("triangles",0))]
}

def baseline=capture(group,false)
def actual=capture(group,true)
assert(int(baseline[1])==4 && int(actual[1])==1,"native draw counts baseline/instanced: "+to_str([baseline[1],actual[1]]))
assert(int(baseline[2])==4 && int(actual[2])==4,"all four triangles actually submitted")
def ptr a=gfx._snapshot_data_ptr(baseline[0]), b=gfx._snapshot_data_ptr(actual[0])
assert(memcmp(a,b,W*H*4)==0,"identical framebuffer bytes for all instance transforms")
mut int colored=0
mut int hash=2166136261
for i in range(W*H) {
   def int r=int(load8(a,4*i)), g=int(load8(a,4*i+1)), bl=int(load8(a,4*i+2))
   if g>r+15 && g>bl+15 { colored+=1 }
   hash=((hash^r)*16777619)&0xffffffff
   hash=((hash^g)*16777619)&0xffffffff
   hash=((hash^bl)*16777619)&0xffffffff
}

assert(colored>2000,"all instances show colored pixels")
free(a) free(b)

;; Changed visibility must fail open to exact per-part submission.
def ptr slab=gfx._snapshot_data_ptr(group.get("gpu_parts_slab",0))
store32(slab,0,228+256)
def masked_base=capture(group,false)
def masked_actual=capture(group,true)
assert(int(masked_base[1])==3 && int(masked_actual[1])==3 && memcmp(gfx._snapshot_data_ptr(masked_base[0]),gfx._snapshot_data_ptr(masked_actual[0]),W*H*4)==0,"live visibility falls back without ghost geometry")
free(gfx._snapshot_data_ptr(masked_base[0])) free(gfx._snapshot_data_ptr(masked_actual[0]))
store32(slab,1,228+256)
assert(scene.destroy_scene(group),"ordinary scene destruction releases instance resources")
gfx.shutdown()
print("VULKAN-GLTF-INSTANCING-OK binary="+to_str(binary)+" draws=4/1 triangles=4/4 colored="+to_str(colored)+" hash="+to_str(hash)+" masked=3/3")
