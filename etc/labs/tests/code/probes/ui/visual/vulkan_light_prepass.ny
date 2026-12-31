;; Native light-prepass oracle, using the same postfx.prepare_scene and
;; grouped material draw path as Engine. The second glTF panel uses clearcoat and
;; must keep the original full PBR shading path.
;; NY_GLTF_AUTO_FIT=0 NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; NY_VK_VALIDATION=1 VK_LAYER_VALIDATE_SYNC=1 build/release/ny-full --run=jit --no-progress <this file>
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.backend.vk.lighting.prepass as lp
use core.os.render.backend.vk.lighting.clusters as fp
use core.os.render.backend.vk.state as vks

def int W=256,H=128
def str PATH="etc/labs/tests/code/probes/ui/fixtures/light-prepass.gltf"
assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(W,H,"Native light prepass",0,false,false,1),"native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real Vulkan backend")
def dict sc=scene.load_scene_path(PATH,"Light prepass",0,0,0,0,0)
assert(int(sc.get("scene_lights_count",0))==67 && int(sc.get("gpu_parts_count",0))>0,"loaded packed glTF lights/materials")
def list vp=[0.23,0.0,0.0,0.0,0.0,0.52,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.5,1.0]
def list ident=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
def list background=[0.0,0.0,0.0,1.0]

@effects(all)
fn capture(dict group,int flags,int clustered) ptr {
   lp.set_mode(flags)
   fp.set_flags(clustered)
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   gfx.set_cam_pos(0.0,0.0,5.0)
   gfx.set_view_proj(vp,true)
   gfx.set_model_matrix(ident)
   def int before=lp.dispatches()
   def bool ready=postfx.prepare_scene(group,ident,vp,background,0,true)
   assert(ready==((flags&1)!=0),"production light prepass selection")
   assert(lp.dispatches()==before+((flags&1)!=0 ? 1 : 0),"real compute dispatch")
   gfx.set_view_proj(vp,true)
   gfx.set_model_matrix(ident)
   assert(gfx.draw_mesh_group(group),"Engine grouped material draw")
   def ptr scene_ubo=vks._scene_light_ubo_slab
   assert((load32(scene_ubo,14800)>0)==ready,"frame-local shader binding")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"real RGBA capture")
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p,"frame pixels")
   p
}

def ptr full=capture(sc,0,0)
def ptr deferred=capture(sc,1,1)
def ptr debug=capture(sc,3,1)
def ptr after=capture(sc,0,0)
assert(memcmp(full,after,W*H*4)==0,"disabled frame clears stale light-prepass binding")
mut int used=0,fallback=0,changed=0,worst=0,fallback_changed=0
for p in range(W*H) {
   def int off=4*p
   def bool green=load8(debug,off)==0 && load8(debug,off+1)==255 && load8(debug,off+2)==0
   def bool purple=load8(debug,off)==255 && load8(debug,off+1)==0 && load8(debug,off+2)==255
   if green { used+=1 }
   if purple { fallback+=1 }
   for c in range(3) {
      def int delta=int(abs(int(load8(full,off+c))-int(load8(deferred,off+c))))
      worst=int(max(worst,delta))
      if delta>0 { changed+=1 if purple { fallback_changed+=1 } }
   }
}

print("LIGHT-PREPASS-PIXELS used",used,"fallback",fallback,"changed",changed,"max RGB error",worst,"fallback changed",fallback_changed,"dispatches",lp.dispatches())
assert(used>5000 && fallback>5000,"actual deferred use and unsupported full PBR fallback")
assert(worst<=1 && fallback_changed==0,"native pixel parity within one RGB code, exact full-PBR fallback")
free(full,deferred,debug,after)
lp.set_mode(-1)
fp.set_flags(-1)
assert(scene.destroy_scene(sc),"scene destruction")
gfx.shutdown()
print("LIGHT-PREPASS-PIXELS-OK")
