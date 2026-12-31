;; Native Vulkan PBR world-light material regression. This deliberately draws
;; through the normal Engine grouped-mesh material path, not a bespoke shader.
;; All five independent owned world-space caches feed the exact same 3D atlas
;; ABI as the interactive Engine's geometry-mode-5 worldlight command.
use core
use core.os (exit)
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.world.lighting as world
use core.math.physics.bvh as tri

def int W=320,H=240,R=8,T=3
assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(W,H,"World-space PBR cache native",0,false,false,1),"real native Vulkan window")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"not a mock or software raster fallback")
def ptr verts=malloc(64*6)
def int tint=0xffdddddd
def list p=[[0.4,4.0,0.4],[7.6,4.0,0.4],[7.6,4.0,7.6],
   [0.4,4.0,0.4],[7.6,4.0,7.6],[0.4,4.0,7.6]]
for i in range(6) {
   def v=p[i]
   gfx.push_vertex(verts+i*64,float(v[0]),float(v[1]),float(v[2]),0.0,0.0,tint,0,0.0,1.0,0.0)
}

def mesh=gfx.mesh_create_cpu(verts,6,false,{"vc_mode":1,"unlit":false,"no_cull":true})
assert(is_dict(mesh),"lit PBR material mesh")
def owner={"parts":[{"mesh":mesh,"visible":true}],"parts_count":1}
def proj=mat.mat4_perspective(0.9,float(W)/float(H),0.1,120.0)
def eye=mat.mat4_look_at_into_xyz(10.0,15.0,11.0,4.0,4.0,4.0,0.0,1.0,0.0,mat.mat4_identity())
def vp=mat.mat4_mul_into(proj,eye,mat.mat4_identity())
def ident=mat.mat4_identity()
def int atlas_w=R*T,atlas_h=R*T
def ptr source=zalloc(48+4*atlas_w*atlas_h)
assert(source,"surface source data")
store32(source,atlas_w,0) store32(source,atlas_h,4)
store32(source,R,8) store32(source,T,12)
store64_f64(source,1.0,16)
for z in range(R) { for x in range(R) {
      def int red=40+26*x,green=55+15*z,blue=45+13*x
      store32(source+48,0xff000000|red|(green<<8)|(blue<<16),
         4*(x+(z%T)*R+atlas_w*(4+int(z/T)*R)))
   } }
def tree=tri.create(4)
for yy in [4.0,5.6] {
   assert(tri.add(tree,0.0,yy,0.0,8.0,yy,0.0,8.0,yy,8.0,0xffffff),"BVH plane a")
   assert(tri.add(tree,0.0,yy,0.0,8.0,yy,8.0,0.0,yy,8.0,0xffffff),"BVH plane b")
}

assert(tri.build(tree,false),"true BVH for photons and PRT shadows")

fn frame(int tex) int {
   assert(gfx.begin_frame_clear(0xff171b24),"begin render")
   gfx.set_view_proj(vp)
   gfx.set_model_matrix(ident)
   gfx.renderer_set_voxel_irradiance(tex,tex>=0 ? R : 0,tex>=0 ? T : 0,ident)
   assert(gfx.draw_mesh_group(owner),"real Engine grouped material receiver")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit GPU")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"hardware frame readback")
   def ptr rgba=fb.get("data",0)
   assert(rgba,"valid actual GPU pixel pointer")
   mut int hash=2166136261
   for y in range(60,186) { for x in range(55,266) {
         def int off=4*(x+W*y)
         for c in range(3) {
            hash=((hash^int(load8(rgba,off+c)))*16777619)&0xffffffff
         }
      } }
   free(rgba)
   hash
}

def int base=frame(-1)
mut list fingerprints=[]
for variant in ["cards","lightmap","probes","photons","prt"] {
   def cache=world.create(source,tree,variant)
   assert(is_dict(cache) && cache.get("data",0),"actual world representation")
   def atlas=world.bake(cache,400)
   assert(atlas,"shader-ready radiance atlas")
   def int tex=gfx.texture_create_rgba(atlas_w,atlas_h,atlas+48)
   assert(tex>=0,"GPU world atlas")
   def int h=frame(tex)
   print("WORLD-LIGHT-GPU-MODE",variant,h,world.stats(cache))
   assert(h!=base,"real Vulkan PBR pixels differ from disabled world light")
   for previous in fingerprints { assert(h!=int(previous),"independent render path for every method") }
   append(fingerprints,h)
   assert(gfx.texture_destroy(tex),"release method GPU texture")
   free(atlas)
   assert(world.release(cache),"release static method representation")
}

def probe=world.create(source,tree,"probes")
def coarse=world.bake(probe,32)
def fine=world.bake(probe,1200)
assert(memcmp(coarse,fine,48+4*atlas_w*atlas_h)!=0,"blue-noise SH probe switch changes atlas")
def coarse_tex=gfx.texture_create_rgba(atlas_w,atlas_h,coarse+48)
def fine_tex=gfx.texture_create_rgba(atlas_w,atlas_h,fine+48)
assert(coarse_tex>=0 && fine_tex>=0 && frame(coarse_tex)!=frame(fine_tex),
   "coarse versus fine clipmap changes true PBR pixels")
def int before_scroll=frame(fine_tex)
assert(world.scroll(probe,6.1,4.0,4.0),"camera crosses two fine probe cells")
def ptr scrolled=world.bake(probe,1200)
assert(scrolled && gfx.texture_update_rgba(fine_tex,atlas_w,atlas_h,scrolled+48),"upload scrolled probe cache")
def int after_scroll=frame(fine_tex)
assert(after_scroll!=before_scroll,"camera-scrolled probes change PBR pixels at fixed view")
assert(world.scroll(probe,4.0,4.0,4.0),"return to original camera cell")
def ptr restored=world.bake(probe,1200)
assert(restored && gfx.texture_update_rgba(fine_tex,atlas_w,atlas_h,restored+48) &&
   frame(fine_tex)==before_scroll,"restored clipmap gives original PBR pixels")
print("WORLD-CLIPMAP-GPU-SCROLL",before_scroll,after_scroll,world.stats(probe))
free(scrolled,restored)
assert(gfx.texture_destroy(coarse_tex) && gfx.texture_destroy(fine_tex),"clipmap GPU cleanup")
free(coarse) free(fine)
world.release(probe)
def prt=world.create(source,tree,"prt")
def sun_high=world.bake(prt,400,[0.0,1.0,0.0])
def sun_low=world.bake(prt,400,[0.0,-1.0,0.0])
assert(sun_high && sun_low,"precomputed SH transfer environment variants")
def sun_hi_tex=gfx.texture_create_rgba(atlas_w,atlas_h,sun_high+48)
def sun_lo_tex=gfx.texture_create_rgba(atlas_w,atlas_h,sun_low+48)
assert(sun_hi_tex>=0 && sun_lo_tex>=0 && frame(sun_hi_tex)!=frame(sun_lo_tex),
   "PRT no-retrace environment relighting changes real PBR pixels")
assert(gfx.texture_destroy(sun_hi_tex) && gfx.texture_destroy(sun_lo_tex),"PRT GPU cleanup")
free(sun_high) free(sun_low)
world.release(prt)
gfx.renderer_set_voxel_irradiance(-1,0,0,[])
assert(gfx.mesh_group_destroy(owner),"Engine GPU mesh cleanup")
free(source)
tri.destroy(tree)
print("WORLD-LIGHT-GPU-PIXELS-OK off="+to_str(base)+" methods="+to_str(fingerprints))
gfx.shutdown()
exit(0)
