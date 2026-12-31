;; Native Vulkan Engine-group raster and draw-counter oracle. A fixed
;; top-down view sees every patch; only the selection eye changes between
;; captures, making silhouette and seam coverage exactly comparable.
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.engine.world.ground.terrain as terrain
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.play.museum.design as design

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
   ;; Use the clear pixel as a coverage mask across all biome palettes.
   def int clear=load32(pixels,0)
   mut int covered=0
   mut int holes=0
   for y in range(H) {
      for x in range(W) {
         def i=4*(y*W+x)
         def int r=int(load8(pixels,i)), g=int(load8(pixels,i+1)), b=int(load8(pixels,i+2))
         def bool painted=load32(pixels,i)!=clear
         if painted { covered+=1 }
         if x>=12 && x<308 && y>=12 && y<308 && !painted { holes+=1 }
         hash=((hash^r)*16777619)&0xffffffff
         hash=((hash^g)*16777619)&0xffffffff
         hash=((hash^b)*16777619)&0xffffffff
      }
   }
   free(pixels)
   [hash,covered,holes,stats.get("triangles",0),stats.get("indexed_draws",0)]
}

def group=terrain.create_scene(42)
assert(group.get("parts_count",0)==48,"all GPU tiers built")

;; Give software Vulkan time to JIT the first draw outside the capture fence.
assert(gfx.begin_frame_clear(0xff171b24),"begin warm-up")
assert(gfx.set_view_proj(vp),"warm-up projection")
gfx.set_model_matrix(ident)
assert(scene.scene_fast_draw(group,ident),"warm-up submission")
assert(gfx.end_frame() && gfx.renderer_wait_idle(),"finish shader warm-up")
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
group["terrain_detail"]="fine"
assert(terrain.update(group,200.0,200.0,200.0),"detail switch invalidates the stationary eye")
def fine=frame(group)
assert(fine[1]==coarse[1] && fine[2]==0 && fine[3]==8192 && fine[4]==16,"full resolution covers all patches")
group["terrain_detail"]="auto"
assert(terrain.update(group,200.0,200.0,200.0) && frame(group)==coarse,"auto restores coarse geometry")
for i in range(24) {
   def f64 h=40.0+7.0*float(i)
   _=terrain.update(group,float(i)*13.0-120.0,h,20.0-float(i)*3.0)
   def result=frame(group)
   assert(result[1]==coarse[1] && result[2]==0 && result[4]==16,"flight LOD coverage "+to_str(i))
}

assert(scene.destroy_scene(group),"ordinary scene destruction releases all variants")
for preset in ["alpine","mesa","fjord","caldera","badlands"] {
   def variant=terrain.create_scene(42,true,preset)
   def result=frame(variant)
   assert(result[1]==coarse[1] && result[2]==0 && result[0]!=coarse[0],"distinct complete preset "+preset)
   assert(scene.destroy_scene(variant),"release preset")
}

;; The Museum path is a different scene from terrain:42. Raster its
;; actual floor plaza at the play lens depth range, no LOD or streaming.
def plaza={"objects":[]}
design._lab_floor(plaza)

fn flight(dict plaza,f64 altitude,f64 offset,bool warm=false) int {
   def eye=mat.mat4_look_at_xyz(32.5+offset,altitude,0.0,32.5+offset,0.0,0.0,0.0,0.0,-1.0)
   def lens=mat.mat4_perspective(1.04719755,1.0,0.04,1500.0)
   assert(gfx.begin_frame_clear(0xff171b24),"flight begin")
   gfx.set_view_proj(mat.mat4_mul(lens,eye))
   gfx.set_model_matrix(ident)
   gfx.set_unlit(true)
   for o in plaza["objects"] {
      def p=o["translation"],s=o["scale"]
      def f64 x=p[0],y=float(p[1])+0.5*float(s[1]),z=p[2],a=0.5*float(s[0]),b=0.5*float(s[2])
      solid.quad([x-a,y,z-b],[x-a,y,z+b],[x+a,y,z+b],[x+a,y,z-b],o["material"]=="dark" ? [0.0,1.0,0.0,1.0] : [1.0,0.0,0.0,1.0])
   }
   solid.flush()
   if warm { assert(gfx.end_frame() && gfx.renderer_wait_idle(),"flight warmup") return 0 }
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"flight submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"flight readback")
   def ptr pixels=fb.get("data",0)
   mut int green=0
   def int cx=int(160.0-277.128*offset/altitude)
   for j in range(120,200) {
      def int k=4*(j*W+cx)
      if int(load8(pixels,k+1))>int(load8(pixels,k))+20 { green+=1 }
   }
   free(pixels)
   green
}

_=flight(plaza,40.0,0.0,true)
for i in range(24) {
   assert(flight(plaza,40.0+float(i)*7.0,float(i)-12.0)==80,"unbroken walkway frame "+to_str(i))
}

assert(flight(plaza,40.0,-12.0)==80,"camera cut back to start")
solid.release()
def blank=frame(0)
assert(blank[1]==0 && blank[3]==0,"unload leaves no ghost geometry")
print("ENGINE-TERRAIN-PIXELS-OK coarse="+to_str(coarse)+" mixed="+to_str(mixed)+" restored="+to_str(again))
assert(gfx.shutdown(),"release Vulkan renderer")
0
