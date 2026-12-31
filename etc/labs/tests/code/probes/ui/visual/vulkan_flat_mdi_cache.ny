;; Native Vulkan scalar/MDI parity on the same textured scene and device.
;; NY_VK_MDI=1 NY_MDI_TRACE=1 NY_GLTF_AUTO_FIT=0 NY_SCENE_STATE_SORT=0
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
use core
use core.common as common
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.renderer as vr

def int W=320, H=240
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"MDI cache parity",0,false,false,4),"native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"no mock fallback")
def sc=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/standard-state-sort.gltf")
assert(int(sc.get("gpu_parts_count",0))==10,"ten authored indexed parts")
mut ptr src=__ffi_untag_ptr(sc.get("gpu_parts_slab",0))

if (int(src)&1)!=0 { src=__ffi_untag_ptr(src) }
assert(src,"source packed slab")

;; Two adjacent same-state commands guarantee that actual MDI submissions
;; can be distinguished from an accidental scalar fallback via draw counts.
def ptr slab=zalloc(12*256), dyn=zalloc(256)
memcpy(slab,src,256)
memcpy(slab+256,src,256)
memcpy(slab+512,src,10*256)
memcpy(dyn,src,256)
for i in range(12) { store32(slab+i*256,0,252) }
store32(dyn,0,128) store32(dyn,0,252)
store32_f32(slab+256,float(load32_f32(slab+256,112))+0.05,112)
store32_f32(slab+256,float(load32_f32(slab+256,116))-0.25,116)
store32(slab+256,0,128) store32(slab+256,0xff80ffff,136)
def ident=mat.mat4_identity()
def moved=mat.mat4_mul(mat.mat4_translate(0.03,-0.05,0.0),mat.mat4_scale(0.92,0.91,1.0))

fn visible(int first,int last) int {
   mut int n=0
   for i in range(first,last) { if load32_h(slab+i*256,228)!=0 { n+=1 } }
   n
}

@effects(all)
fn capture(bool mdi,int phase,int split,bool other_cert,bool rekey) list {
   def model=phase>=2 ? moved : ident
   ;; Visibility changes and an animated scalar material/model interleave
   ;; two certified static ranges, including transparent geometry.
   store32(slab+4*256,phase==1 ? 0 : 1,228)
   store32(dyn,phase==1 ? 0xff80ffff : 0xffffffff,136)
   store32_f32(dyn,phase==1 ? 0.1 : -0.15,112)
   store32_f32(dyn,-0.38,116)
   assert(gfx.begin_frame_clear(0xff171b24),"begin fresh frame")
   gfx.set_view_proj(ident) gfx.set_model_matrix(model)
   vr.set_mask(0)
   vr.set_flat_mdi_parts_baked(mdi)
   assert(vr.draw_parts_flat_range_no_restore(slab,0,split,0)==visible(0,split),"opaque prefix")
   if rekey { vr.invalidate_flat_mdi_bake() }
   vr.set_flat_mdi_parts_baked(mdi && other_cert)
   assert(vr.draw_parts_flat_range_no_restore(dyn,0,1,0)==1,"animated scalar or second-slab fallback")
   gfx.set_model_matrix(model)
   vr.set_flat_mdi_parts_baked(mdi)
   assert(vr.draw_parts_flat_range_no_restore(slab,split,10,0)==visible(split,10),"opaque suffix")
   assert(vr.draw_parts_flat_range_no_restore(slab,10,12,1)==visible(10,12),"blend suffix")
   vr.set_flat_mdi_parts_baked(false)
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb.get("width",0))==W && int(fb.get("height",0))==H,"fresh framebuffer")
   def ptr pixels=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(pixels,"captured RGBA")
   def stats=gfx.renderer_frame_stats()
   [pixels,int(stats.get("indexed_draws",0)),int(stats.get("triangles",0))]
}

@effects(all)
fn parity(int phase,int split,bool other_cert,bool rekey,int repeat) {
   def ref=capture(false,phase,split,other_cert,false)
   def ptr a=gfx._snapshot_data_ptr(ref[0])
   mut int colored=0
   for i in range(W*H) { if (load32(a,i*4)&0xffffff)!=0x171b24 { colored+=1 } }
   assert(colored>1000,"nonblank reference")
   for i in range(repeat) {
      def result=capture(true,phase,split,other_cert,rekey)
      def ptr b=gfx._snapshot_data_ptr(result[0])
      mut int mismatch=0
      if memcmp(a,b,W*H*4)!=0 { for p in range(W*H) { if load32(a,p*4)!=load32(b,p*4) { mismatch+=1 } } }
      print("MDI-PARITY phase",phase,"split",split,"frame",i,"pixels",mismatch,"scalar draws",ref[1],"mdi draws",result[1])
      assert(mismatch==0,"RGBA byte parity")
      assert(int(result[2])==int(ref[2]),"same submitted triangle count")
      if common.env_truthy("NY_VK_NO_MDI") || !common.env_toggle("NY_VK_MDI",true) {
         assert(int(result[1])==int(ref[1]),"explicit opt-out uses scalar draws")
      } else {
         assert(int(result[1])<int(ref[1]),"actual multi-draw submission")
      }
      free(b)
   }
   free(a)
}

;; Repeat enough times to recycle every frame slot. Change cull bits and
;; range boundaries, compose a nonidentity transform, and reject a second
;; certified slab or invalidation after indirect commands were recorded.
parity(0,6,false,false,9)
parity(1,6,false,false,5)
parity(0,4,true,false,5)
parity(2,7,false,false,5)
parity(2,7,false,true,1)

;; In-place material edit under a new certified revision.
vr.invalidate_flat_mdi_bake()
store32(slab+256,0xffc0ffff,136)
parity(2,7,false,false,5)
vk.wait_idle()
vr.invalidate_flat_mdi_bake()
free(slab,dyn)
assert(scene.destroy_scene(sc),"release scene")
gfx.shutdown()
print("VULKAN-FLAT-MDI-CACHE-OK")
