;; Native Vulkan Engine-group raster and draw-counter oracle. A fixed
;; top-down view sees every patch; only the selection eye changes between
;; captures, making silhouette and seam coverage exactly comparable.
use core
use core.os.render as gfx
use core.os.render.viewer.geometry.matrix as mat
use core.os.render.viewer.scene as scene
use core.os.render.viewer.engine.world.terrain as terrain

def int W=320
def int H=320
assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(W,H,"Terrain tessellation",0,false,false,1),"real native Vulkan window")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"no mock fallback")
def proj=mat.mat4_ortho(-34.0,34.0,-34.0,34.0,0.1,200.0)
def view=mat.mat4_look_at_into_xyz(0.0,100.0,0.0,0.0,0.0,0.0,0.0,0.0,-1.0,mat.mat4_identity())
def vp=mat.mat4_mul_into(proj,view,mat.mat4_identity())
def ident=mat.mat4_identity()

fn frame(any owner) list {
   assert(gfx.begin_frame_clear(0xff171b24),"begin native scene frame")
   assert(gfx.set_view_proj(vp),"Engine top-down camera")
   gfx.set_model_matrix(ident)
   if is_dict(owner) { assert(scene.scene_fast_draw(owner,ident),"real Engine scene submission") }
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit opaque geometry")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"native framebuffer readback")
   def ptr pixels=fb.get("data",0)
   assert(pixels,"valid pixel pointer")
   def stats=gfx.renderer_frame_stats()
   mut int hash=2166136261
   mut int greens=0
   mut int holes=0
   for y in range(H) {
      for x in range(W) {
         def i=4*(y*W+x)
         def int r=int(load8(pixels,i)), g=int(load8(pixels,i+1)), b=int(load8(pixels,i+2))
         def green=g>r+15 && g>b+8 && g>50
         if green { greens+=1 }
         if x>=12 && x<308 && y>=12 && y<308 && !green { holes+=1 }
         hash=((hash^r)*16777619)&0xffffffff
         hash=((hash^g)*16777619)&0xffffffff
         hash=((hash^b)*16777619)&0xffffffff
      }
   }
   free(pixels)
   [hash,greens,holes,stats.get("triangles",0),stats.get("indexed_draws",0)]
}

def group=terrain.create_scene(42)
assert(group.get("parts_count",0)==48,"all GPU tiers built")
def coarse=frame(group)
assert(coarse[1]>80000 && coarse[2]==0,"coarse terrain has continuous native pixel coverage: "+to_str(coarse))
assert(coarse[3]==group.get("terrain_triangles",0) && coarse[4]==16,"coarse actual Vulkan triangle/draw counts: "+to_str(coarse))
assert(terrain.update(group,-24.0,5.0,-24.0),"camera changes tiers")
def mixed=frame(group)
assert(mixed[1]==coarse[1] && mixed[2]==0,"mixed LOD preserves the full coverage without seam pixels: "+to_str(mixed))
assert(mixed[3]>coarse[3] && mixed[3]==group.get("terrain_triangles",0) && mixed[4]==16,"mixed actual Vulkan triangle/draw counts: "+to_str(mixed))
assert(mixed[0]!=coarse[0],"interior interpolation changed with tessellation")
assert(terrain.update(group,200.0,200.0,200.0),"camera moves away")
def again=frame(group)
assert(again==coarse,"exactly restores previous coarse pixels and counters")
assert(scene.destroy_scene(group),"ordinary scene destruction releases all variants")
def blank=frame(0)
assert(blank[1]==0 && blank[3]==0,"unload leaves no ghost geometry")
print("ENGINE-TERRAIN-PIXELS-OK coarse="+to_str(coarse)+" mixed="+to_str(mixed)+" restored="+to_str(again))
gfx.shutdown()
