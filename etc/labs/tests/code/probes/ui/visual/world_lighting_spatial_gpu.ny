;; Indexed photon/PRT caches must preserve actual production Vulkan pixels.
;; Run with NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1.
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.world.lighting as world
use core.math.physics.bvh as tri

def int W=320,H=240,R=16,T=4,AW=R*T,AH=R*T
assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(W,H,"World spatial parity",0,false,false,1),"native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real Vulkan backend")
def ptr source=zalloc(48+4*AW*AH)
store32(source,AW,0) store32(source,AH,4) store32(source,R,8) store32(source,T,12)
store64_f64(source,1.0,16)
for z in range(R) { for x in range(R) {
      def int rgba=0xff000000|(40+10*x)|((30+9*z)<<8)|((80+5*x)<<16)
      store32(source+48,rgba,4*(x+(z%T)*R+AW*(4+int(z/T)*R)))
   } }
def ptr tree=tri.create(256)
for y in [4.0,8.0] { for z in range(8) { for x in range(8) {
         def f64 x0=float(x*2),z0=float(z*2),yy=float(y)
         assert(tri.add(tree,x0,yy,z0,x0+2.0,yy,z0,x0+2.0,yy,z0+2.0,0),"floor/roof a")
         assert(tri.add(tree,x0,yy,z0,x0+2.0,yy,z0+2.0,x0,yy,z0+2.0,0),"floor/roof b")
      } } }
assert(tri.build(tree,false),"actual triangle source")
def ptr v=zalloc(6*64)
def list corners=[[0.4,0.4],[15.6,0.4],[15.6,15.6],[0.4,0.4],[15.6,15.6],[0.4,15.6]]
for i in range(6) {
   def p=corners[i]
   gfx.push_vertex(v+i*64,float(p[0]),4.0,float(p[1]),0.0,0.0,0xffdddddd,0,0.0,1.0,0.0)
}

def mesh=gfx.mesh_create_cpu(v,6,false,{"unlit":false,"no_cull":true,"vc_mode":1})
assert(is_dict(mesh),"real PBR receiver")
def group={"parts":[{"mesh":mesh,"visible":true}],"parts_count":1}
def list ident=mat.mat4_identity()
def list proj=mat.mat4_perspective(0.9,float(W)/float(H),0.1,120.0)
def list eye=mat.mat4_look_at_into_xyz(20.0,25.0,22.0,8.0,4.0,8.0,0.0,1.0,0.0,mat.mat4_identity())
def list vp=mat.mat4_mul_into(proj,eye,mat.mat4_identity())

fn pixels(int tex) ptr {
   assert(gfx.begin_frame_clear(0xff171b24),"begin frame")
   gfx.set_view_proj(vp)
   gfx.set_model_matrix(ident)
   gfx.renderer_set_voxel_irradiance(tex,tex>=0 ? R : 0,tex>=0 ? T : 0,ident)
   assert(gfx.draw_mesh_group(group),"production material draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def dict fb=gfx.read_framebuffer()
   def ptr p=fb.get("data",0)
   assert(p,"actual pixel readback")
   p
}

def ptr off=pixels(-1)
for mode in ["photons","prt"] {
   def dict indexed=world.create(source,tree,mode,true),legacy=world.create(source,tree,mode,false)
   assert(indexed.get("data",0) && legacy.get("data",0),"both cache paths")
   def ptr a=world.bake(indexed,400),b=world.bake(legacy,400)
   assert(a && b && memcmp(a,b,48+4*AW*AH)==0,"byte-identical atlas")
   def int ia=gfx.texture_create_rgba(AW,AH,a+48),ib=gfx.texture_create_rgba(AW,AH,b+48)
   assert(ia>=0 && ib>=0,"actual GPU textures")
   def ptr pa=pixels(ia),pb=pixels(ib)
   assert(memcmp(pa,pb,W*H*4)==0,"byte-identical production GPU pixels")
   assert(memcmp(pa,off,W*H*4)!=0,"world light affects material pixels")
   mut int hash=2166136261
   for i in range(W*H*4) { hash=((hash^int(load8(pa,i)))*16777619)&0xffffffff }
   print("WORLD-SPATIAL-GPU-PARITY",mode,hash,world.stats(indexed))
   gfx.renderer_set_voxel_irradiance(-1,0,0,[])
   assert(gfx.texture_destroy(ia) && gfx.texture_destroy(ib),"texture cleanup")
   free(a,b,pa,pb)
   assert(world.release(indexed) && world.release(legacy),"cache cleanup")
}

free(off,source)
tri.destroy(tree)
assert(gfx.mesh_group_destroy(group),"mesh cleanup")
assert(gfx.shutdown(),"renderer cleanup")
print("WORLD-SPATIAL-GPU-OK")
