;; Native Vulkan authored -> voxels -> merged horizon -> directional billboard
;; through the actual Engine distance selector and loaded glTF scene.
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.engine.editor.inspect.distance as detail
use core.os.render.viewer.engine.editor.inspect.impostor as impostor

def int W=320
def int H=240
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"Automatic billboard",0,false,false,1),"real native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"no mock fallback")
def sc=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/standard-instancing.gltf")
assert(is_dict(sc) && int(sc.get("gpu_parts_count",0))==4,"loaded original geometry")
def ident=mat.mat4_identity()
detail.request(1)
detail.apply(sc)
mut int advances=1
while impostor.busy() && advances<110 { detail.apply(sc) advances+=1 }
assert(impostor.ready() && detail.has_surfaces(),"automatic mode publishes its directional atlas")
assert(!is_dict(detail.select_mesh(ident,0.0,0.0,1.0)),"near selects authored geometry")
def vox=detail.select_mesh(ident,0.0,0.0,40.0)
assert(is_dict(vox) && !vox.get("impostor",false),"middle selects voxels")
def horizon=detail.select_mesh(ident,0.0,0.0,100.0)
assert(is_dict(horizon) && !horizon.get("impostor",false),"horizon retains geometry")
def board=detail.select_mesh(ident,0.0,0.0,200.0)
assert(is_dict(board) && board.get("impostor",false) && int(board.get("count",0))==6,"far selects two-triangle billboard")
assert(detail.select_mesh(ident,0.0,0.0,151.0).get("impostor",false),"billboard threshold hysteresis")
assert(!detail.select_mesh(ident,0.0,0.0,140.0).get("impostor",false),"horizon restored below hysteresis")

@effects(all)
fn capture(dict group,any mesh) list {
   assert(gfx.begin_frame_clear(0xff171b24),"begin native scene frame")
   gfx.set_view_proj(ident)
   gfx.set_model_matrix(ident)
   gfx.reset_overlay_state()
   gfx.set_unlit(false)
   if is_dict(mesh) { assert(gfx.draw_mesh(mesh),"draw selected Engine proxy") }
   else { assert(scene.scene_fast_draw(group,ident),"draw actual loaded scene") }
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   def ptr data=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(data,"native pixels")
   def stats=gfx.renderer_frame_stats()
   [data,int(stats.get("triangles",0)),int(stats.get("draws",0))]
}

def original=capture(sc,0)
def distant=capture(sc,board)
assert(int(original[1])==4 && int(distant[1])==2 && int(distant[2])==1,"native fallback triangle/draw counts: "+to_str([original[1],original[2],distant[1],distant[2]]))
def ptr a=gfx._snapshot_data_ptr(original[0]), b=gfx._snapshot_data_ptr(distant[0])
mut int original_pixels=0, billboard_pixels=0, overlap=0, union=0
for i in range(W*H) {
   def int off=i*4
   def bool aa=load8(a,off+1)>load8(a,off)+15 && load8(a,off+1)>load8(a,off+2)+15
   def bool bb=load8(b,off+1)>load8(b,off)+15 && load8(b,off+1)>load8(b,off+2)+15
   if aa { original_pixels+=1 }
   if bb { billboard_pixels+=1 }
   if aa && bb { overlap+=1 }
   if aa || bb { union+=1 }
}

print("BILLBOARD-COVERAGE original="+to_str(original_pixels)+" proxy="+to_str(billboard_pixels)+" overlap="+to_str(overlap)+" union="+to_str(union))
assert(original_pixels>2000 && billboard_pixels>2000 && overlap*100>=union*70,"native silhouette overlap at representative view")
assert(!is_dict(detail.select_mesh(ident,0.0,0.0,1.0)),"return to authored")
def restored=capture(sc,0)
assert(memcmp(a,gfx._snapshot_data_ptr(restored[0]),W*H*4)==0,"exact authored pixel restoration")
free(a) free(b) free(gfx._snapshot_data_ptr(restored[0]))
detail.invalidate_irradiance()
assert(!detail.has_surfaces() && !impostor.ready(),"geometry edit discards all automatic tiers")
detail.release()
assert(scene.destroy_scene(sc),"release loaded scene")
gfx.shutdown()
print("ENGINE-AUTOMATIC-BILLBOARD-OK original=4 billboard=2 draws=1 advances="+to_str(advances))
