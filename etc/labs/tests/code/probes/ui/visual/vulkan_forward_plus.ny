;; Native Vulkan oracle for imported punctual lights, CPU and GPU clusters,
;; ordinary full evaluation and GPU fragment candidate counts.
;; NY_GLTF_AUTO_FIT=0 NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; build/release/ny-full --run=jit --no-progress <this file>
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.backend.vk.lighting.clusters as fp
use core.os.render.backend.vk.lighting.binning as compute
use core.os.render.backend.vk.state as vks

def int W=256,H=128
def str PATH="etc/labs/tests/code/probes/ui/fixtures/forward-plus.gltf"
assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(W,H,"Forward+ imported lights",0,false,false,1),"native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real Vulkan backend")
def dict all=scene.load_scene_path(PATH,"All lights",0,0,0,0,0)
def dict eight=scene.load_scene_path(PATH,"Eight lights",0,0,0,0,1)
assert(int(all.get("scene_lights_count",0))==67,"import retains all 67 punctual lights")
assert(int(eight.get("scene_lights_count",0))==8,"legacy eight-light scene")
def list vp=[0.23,0.0,0.0,0.0,0.0,0.52,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.5,1.0]
def list ident=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]

@effects(all)
fn capture(dict group,int flags) ptr {
   fp.set_flags(flags)
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   gfx.set_cam_pos(0.0,0.0,5.0)
   gfx.set_view_proj(vp,true)
   gfx.set_model_matrix(ident)
   assert(gfx.draw_mesh_group(group),"actual Engine grouped material draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"real RGBA capture")
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p,"frame pixels")
   p
}

fn hash(ptr p) int {
   mut int h=2166136261
   for i in range(W*H*4) { h=((h^int(load8(p,i)))*16777619)&0xffffffff }
   h
}

def ptr legacy=capture(eight,0)
def ptr full=capture(all,0)
assert(memcmp(legacy,full,W*H*4)!=0,"lights beyond first eight alter actual pixels")
def ptr cpu=capture(all,1)
assert(memcmp(full,cpu,W*H*4)==0,"CPU cluster lit pixels equal all-light evaluation")
def ptr masks=malloc(8192)
assert(masks,"CPU cluster masks")
def ptr scene_ubo=vks._scene_light_ubo_slab
memcpy(masks,scene_ubo+6608,8192)
def int before=compute.dispatches()
def ptr gpu=capture(all,3)
assert(compute.dispatches()>before,"real GPU compute bin dispatch")
assert(memcmp(masks,scene_ubo+6608,8192)==0,"GPU masks equal CPU masks for fixture")
free(masks)
assert(memcmp(full,gpu,W*H*4)==0,"GPU cluster lit pixels equal all-light evaluation")
def ptr full_debug=capture(all,4)
def ptr gpu_debug=capture(all,7)
mut int full_max=0,cluster_max=0,cluster_min=255,covered=0
for y in range(20,108) {
   for x in range(24,232) {
      def int off=4*(x+y*W)
      if load8(full_debug,off+2)>200 {
         assert(load8(gpu_debug,off+2)>200,"same diagnostic geometry coverage")
         def int f=int(load8(full_debug,off)),c=int(load8(gpu_debug,off))
         full_max=int(max(full_max,f))
         cluster_max=int(max(cluster_max,c))
         cluster_min=int(min(cluster_min,c))
         covered+=1
      }
   }
}

assert(covered>1000 && full_max>0 && cluster_max<full_max &&
   cluster_min<cluster_max,"GPU fragment loop visits fewer spatially varying candidates")
def int min_candidates=int(float(cluster_min)*128.0/255.0+0.5)
def int max_candidates=int(float(cluster_max)*128.0/255.0+0.5)
def int full_candidates=int(float(full_max)*128.0/255.0+0.5)
assert(full_candidates==67 && max_candidates<67,"diagnostic decodes exact full light count")
print("FORWARD-PLUS-PIXELS-OK lights=67 legacy="+to_str(hash(legacy))+
   " full="+to_str(hash(full))+" cpu="+to_str(hash(cpu))+" gpu="+to_str(hash(gpu))+
   " candidates="+to_str([min_candidates,max_candidates,full_candidates])+
   " covered="+to_str(covered)+" dispatches="+to_str(compute.dispatches()))
free(legacy,full,cpu,gpu,full_debug,gpu_debug)
fp.set_flags(-1)
assert(scene.destroy_scene(eight) && scene.destroy_scene(all),"scene destruction")
gfx.shutdown()
