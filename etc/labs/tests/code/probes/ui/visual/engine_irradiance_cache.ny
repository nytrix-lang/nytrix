;; Real native Vulkan validation of the hierarchical voxel irradiance cache
;; through the *normal Engine grouped lit material shader*, not a mock sampler.
;; Run: NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;;   build/release/ny-full --run=jit --no-progress \
;;   etc/labs/tests/code/probes/ui/visual/engine_irradiance_cache.ny
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.lighting.irradiance as cache

def int W=320, H=240, R=8, T=3
assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(W,H,"Hierarchical irradiance cache",0,false,false,1),"real Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"native GPU backend")
def ptr vertices=malloc(64*6)
assert(vertices,"opaque receiving surface")
def int color=0xffdddddd
def list p=[[0.4,4.0,0.4],[7.6,4.0,0.4],[7.6,4.0,7.6],
   [0.4,4.0,0.4],[7.6,4.0,7.6],[0.4,4.0,7.6]]
for i in range(6) {
   def v=p[i]
   gfx.push_vertex(vertices+i*64,float(v[0]),float(v[1]),float(v[2]),0.0,0.0,color,0,0.0,1.0,0.0)
}

def mesh=gfx.mesh_create_cpu(vertices,6,false,{"vc_mode":1,"unlit":false,"no_cull":true})
assert(is_dict(mesh),"lit Engine mesh")
def owner={"parts":[{"mesh":mesh,"visible":true}],"parts_count":1}
def proj=mat.mat4_perspective(0.9,float(W)/float(H),0.1,120.0)
def view=mat.mat4_look_at_into_xyz(10.0,15.0,11.0,4.0,4.0,4.0,0.0,1.0,0.0,mat.mat4_identity())
def vp=mat.mat4_mul_into(proj,view,mat.mat4_identity())
def ident=mat.mat4_identity()

fn image(int side) ptr {
   def int w=T*R,h=T*R
   def ptr image=zalloc(48+4*w*h)
   if !image { return 0 }
   store32(image,w,0) store32(image,h,4)
   store32(image,R,8) store32(image,T,12)
   store64_f64(image,1.0,16)
   for z in range(R) {
      for y in range(R) {
         for x in range(R) {
            ;; Same spatial support, opposite red/blue irradiance.
            def int col=side==0 ? 0xff0000ff : 0xffff0000
            store32(image+48,col,4*(x+(z%T)*R+w*(y+int(z/T)*R)))
         }
      }
   }
   image
}

fn frame(int texture) list {
   assert(gfx.begin_frame_clear(0xff171b24),"begin")
   gfx.set_view_proj(vp)
   gfx.set_model_matrix(ident)
   gfx.renderer_set_voxel_irradiance(texture,R,T,ident)
   assert(gfx.draw_mesh_group(owner),"real grouped Engine material draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"hardware frame readback")
   def ptr q=fb.get("data",0)
   assert(q,"RGBA framebuffer")
   mut int hash=2166136261
   mut int rtotal=0
   mut int btotal=0
   for y in range(55,185) {
      for x in range(55,265) {
         def int off=4*(x+W*y)
         def int r=int(load8(q,off)), g=int(load8(q,off+1)), b=int(load8(q,off+2))
         rtotal+=r btotal+=b
         hash=((hash^r)*16777619)&0xffffffff
         hash=((hash^g)*16777619)&0xffffffff
         hash=((hash^b)*16777619)&0xffffffff
      }
   }
   free(q)
   [hash,rtotal,btotal]
}

def a=image(0),b=image(1)
assert(a && b,"synthetic diffuse probes")
def reconstructed_a=cache.reconstruct_atlas(a,257,384)
def reconstructed_b=cache.reconstruct_atlas(b,257,384)
assert(reconstructed_a && reconstructed_b,"three-pass caches reconstruct GPU atlas")
def int ta=gfx.texture_create_rgba(T*R,T*R,reconstructed_a+48)
def int tb=gfx.texture_create_rgba(T*R,T*R,reconstructed_b+48)
assert(ta>=0 && tb>=0 && ta!=tb,"native RGBA GPU textures")
def base=frame(-1)
def red=frame(ta)
def blue=frame(tb)
assert(int(red[0])!=int(blue[0]) && int(red[0])!=int(base[0]) && int(blue[0])!=int(base[0]),
   "hierarchical irradiance changes actual Engine material pixels")
assert(int(red[1])>int(red[2]) && int(blue[2])>int(blue[1]),
   "RGB irradiance colors actually reach shader receivers")
gfx.renderer_set_voxel_irradiance(-1,0,0,[])
assert(gfx.texture_destroy(ta) && gfx.texture_destroy(tb),"GPU atlas release")
assert(gfx.mesh_group_destroy(owner),"Engine geometry cleanup")
free(a) free(b) free(reconstructed_a) free(reconstructed_b)
print("IRRADIANCE-CACHE-PIXELS-OK hashes="+to_str([base[0],red[0],blue[0]]))
gfx.shutdown()
