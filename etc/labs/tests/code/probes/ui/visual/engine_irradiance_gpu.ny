;; GPU-built three-pass hierarchical irradiance budget and real native Vulkan
;; grouped Engine lit-material shader, not a CPU plan disguised as GPU output.
;; Run: NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;;   build/release/ny-full --run=jit --no-progress \
;;   etc/labs/tests/code/probes/ui/visual/engine_irradiance_gpu.ny
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.lighting.irradiance as cache
use core.os.render.backend.vk.lighting.irradiance as gpu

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
def ga=gpu.create(a),gb=gpu.create(b)
assert(ga && gb,"two independent real Vulkan compute contexts")
def near=gpu.run(ga,a,257,384)
def far=gpu.run(ga,a,9,24)
def repeat=gpu.run(ga,a,257,384)
assert(near.get("gpu_backend",false) && int(near.get("gpu_stage_mask",0))==7 &&
   int(near.get("gpu_dispatches",0))==3 && int(near.get("committed_nodes",0))==257,
   "all three GPU passes produce bounded compact octree")
assert(far.get("gpu_backend",false) && int(far.get("committed_nodes",0))==9 &&
   int(far.get("depth",-1))==1,"screen-size changes actual GPU node budget/depth")
assert(int(repeat.get("committed_nodes",0))==257 &&
   memcmp(near.get("nodes",0),repeat.get("nodes",0),257*64)==0,
   "rebudgeting same source restores bit-exact GPU node topology/radiance")
def other=gpu.run(gb,b,257,384)
assert(int(other.get("gpu_stage_mask",0))==7,"second object allocates on GPU")

;; Exercise the same live-camera footprint mapping used by the Engine update
;; hook, not just manually selected GPU budgets. A zoom/dolly changes actual
;; compute allocations without rebaking any radiance from the source texture.
def extent={"fit_world_min":[0.0,0.0,0.0],"fit_world_max":[8.0,8.0,8.0]}
def int close_px=cache.projected_pixels_live(extent,H,4.0,4.0,6.0,60.0)
def int distant_px=cache.projected_pixels_live(extent,H,4.0,4.0,220.0,60.0)
def int close_budget=cache.budget_for_pixels(close_px)
def int distant_budget=cache.budget_for_pixels(distant_px)
assert(close_px>distant_px && close_budget>distant_budget,
   "camera dolly changes the real screen-driven quota")
def close_cache=gpu.run(ga,a,close_budget,close_px)
def distant_cache=gpu.run(ga,a,distant_budget,distant_px)
assert(int(close_cache.get("gpu_stage_mask",0))==7 &&
   int(distant_cache.get("gpu_stage_mask",0))==7 &&
   int(close_cache.get("committed_nodes",0))>int(distant_cache.get("committed_nodes",0)),
   "GPU receives per-camera root budgets and changes active topology")
assert(cache.release(close_cache) && cache.release(distant_cache),
   "per-camera GPU node snapshots are independently owned")
def reconstructed_a=cache.atlas(repeat)
def reconstructed_b=cache.atlas(other)
assert(reconstructed_a && reconstructed_b,"GPU-produced nodes reconstruct GPU material atlas")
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
assert(cache.release(near) && cache.release(far) && cache.release(repeat) && cache.release(other),
   "each GPU-generated readback independently released")
gpu.release(ga) gpu.release(gb)
free(a) free(b) free(reconstructed_a) free(reconstructed_b)
print("IRRADIANCE-GPU-PIXELS-OK stages=7 budgets="+to_str([257,9,257])+" hashes="+
   to_str([base[0],red[0],blue[0]]))
assert(gfx.shutdown(),"graphics shutdown")
exit(0)
