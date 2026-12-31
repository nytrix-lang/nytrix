;; Native loaded scene with alternating opaque pipeline/texture states,
;; a coplanar pair, and overlapping translucent primitives. Run with
;; NY_GLTF_AUTO_FIT=0 NY_SCENE_STATE_SORT=0 and =1, optionally set
;; NY_STATE_SORT_DUMP to compare the complete RGBA framebuffers with cmp.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.backend.vk.state as vk
use core.os.render.backend.vk.texture as tex

def int W=320, H=240
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"State order",0,false,false,1),"real native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"no mock fallback")
def sc=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/standard-state-sort.gltf")
def parts=sc.get("gpu_parts",[])
assert(parts.len==10,"all authored draws retained: "+to_str(parts.len))
mut int overlap_a=-1, overlap_b=-1, alpha_a=-1, alpha_b=-1
mut list order=[]
mut list slots=[]
for i in range(10) {
   def rec=parts[i]
   def int node=int(rec[11]), id=int(rec[0])
   order=order.append(node)
   if !slots.contains(id) { slots=slots.append(id) }
   if node==6 { overlap_a=i }
   if node==7 { overlap_b=i }
   if node==8 { alpha_a=i }
   if node==9 { alpha_b=i }
}

assert(overlap_a>=0 && overlap_b>overlap_a && alpha_a==8 && alpha_b==9,"overlap and alpha order preserved: "+to_str(order))
assert(slots.len==4,"four real texture slots: "+to_str(slots))
def bool sorted=common.env_toggle("NY_SCENE_STATE_SORT",true)

if sorted { assert(order!=[0,1,2,3,4,5,6,7,8,9],"certified disjoint parts reordered") }
else { assert(order==[0,1,2,3,4,5,6,7,8,9],"baseline authored order") }
assert(vk._bindless_enabled && vk._bindless_ds,"actual Vulkan bindless descriptor set")
for id in slots {
   assert(tex.bindless_sync_texture_slot(id),"live bindless texture slot")
   def obj=vk._textures.get(id,0)
   assert(is_dict(obj) && obj.get("bindless_synced",false) && obj.get("bindless_synced_view",0)==obj.get("view",0),"descriptor points at current texture")
}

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
assert(int(stats.get("triangles",0))==10 && int(stats.get("indexed_draws",0))==10,"all native geometry submitted")
mut int reds=0, greens=0, hash=2166136261
for i in range(W*H) {
   def int r=int(load8(a,4*i)), g=int(load8(a,4*i+1)), b=int(load8(a,4*i+2))
   if r>g+30 && r>b+30 { reds+=1 }
   if g>r+30 && g>b+30 { greens+=1 }
   for channel in range(4) { hash=((hash^load8(a,4*i+channel))*16777619)&0xffffffff }
}

print("STATE-SORT-PIXELS",reds,greens,"hash",hash)
assert(reds>300 && greens>300,"different texture slots actually sampled")
def str dump=common.env_trim("NY_STATE_SORT_DUMP")

if dump.len>0 {
   def raw=bytes(W*H*4)
   memcpy(raw,a,W*H*4)
   assert(is_ok(file_write(dump,raw)),"write complete RGBA framebuffer")
}

free(a)
print("STATE-SORT-OK sorted="+to_str(sorted)+" order="+to_str(order)+" slots="+to_str(slots)+" draws="+to_str(stats.get("indexed_draws",0))+" pipe="+to_str(stats.get("pipeline_binds",0))+" ds="+to_str(stats.get("descriptor_binds",0))+" red="+to_str(reds)+" green="+to_str(greens)+" hash="+to_str(hash))
assert(scene.destroy_scene(sc),"release scene")
gfx.shutdown()
