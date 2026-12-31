;; Real Vulkan precision oracle; run with NYTRIX_VK_ALLOW_HEADLESS=1
;; NY_UI_BACKEND=none NY_UI_HEADLESS=1. Optional NY_SETS_TEST_OUTPUT
;; names an isolated directory for the two reference captures.
use core
use core.common as common
use core.os (file_write)
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.vulkan as vulkan
use core.os.render.viewer.graphics.sets as sets
use core.os.render.viewer.graphics.sets.deep_shader as deep
use core.os.render.viewer.graphics.sets.image as png

def int W=129,H=97
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"Sets double-double oracle",0,false,false,1),"real Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"not a mock")
def ptr features=malloc_raw(256)
memset(features,0,256)
store32(features,1000059000,0)
vulkan.get_physical_device_features2(vks._physical_device,features)
def bool supported=load32(features,172)!=0
free_raw(features)

if !supported {
   print("SETS-DEEP-VULKAN-SKIP shaderFloat64 unavailable")
   gfx.shutdown()
   return 0
}

def v=gfx.compile_shader(sets.shader_vertex,"vert")
def f=gfx.compile_shader(deep.fragment,"frag")
def f64_module=gfx.compile_shader(sets.shader_fragment(true),"frag")
assert(v && f && f64_module,"both precision shader modules")
def high=gfx.create_pipeline(v,f,3,0,0,0)
def wide=gfx.create_pipeline(v,f64_module,3,0,0,0)
assert(high && wide,"both precision pipelines")
vulkan.destroy_shader_module(vk._get_device(),v,0)
vulkan.destroy_shader_module(vk._get_device(),f,0)
vulkan.destroy_shader_module(vk._get_device(),f64_module,0)
def ptr pc=malloc_raw(128)
def str output=common.env_trim("NY_SETS_TEST_OUTPUT")

fn capture(any pipeline,ptr params,int size,int offset) ptr {
   assert(gfx.begin_frame_clear([0.0,0.0,0.0,1.0]),"begin real Vulkan frame")
   gfx.set_ortho_2d(0.0,float(W),float(H),0.0)
   assert(gfx.draw_shader_rect(0.0,0.0,float(W),float(H),pipeline,params,size,offset),"draw shader")
   assert(gfx.request_frame_capture(),"request capture")
   assert(gfx.end_frame(),"submit frame")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb.get("width",0))==W && int(fb.get("height",0))==H,"read real capture")
   def ptr p=fb.get("data",0)
   assert(p!=0,"capture pixels")
   p
}

fn bright(ptr raw,int x,int y) bool {
   def int off=(x+y*W)*4
   ;; Vulkan's sRGB framebuffer may encode the dark interior above 150
   ;; summed bytes. The escaping grayscale is well above 300.
   load8(raw,off)+load8(raw,off+1)+load8(raw,off+2)>300
}

;; At z=1 and c=0 the unit circle is an exact Julia boundary. The
;; +/-1e-24 view collapses the real component to 1 in FP64. On the exact
;; central real-axis row, FP64 therefore cannot distinguish any of the
;; pixels. Double-double resolves both sides for every recurrence.
memset(pc,0,64)
store64_f64(pc,1.0,0) store64_f64(pc,0.0,8) store64_f64(pc,1e-24,16)
store64_f64(pc,0.0,24) store64_f64(pc,0.0,32)
store32_f32(pc,float(W),40) store32_f32(pc,float(H),44)
store32(pc,1,48) store32(pc,256,52) store32(pc,2,56) store32_f32(pc,1.0,60)
def ptr old=capture(wide,pc,64,64)
mut int old_bright=0
for x in range(W) { if bright(old,x,H/2) { old_bright+=1 } }

if output!="" { assert(is_ok(file_write(output+"/fp64-control.png",png.encode_png(old,W,H,W,H))),"save FP64 control") }
print("SETS-FP64-CONTROL",old_bright,[load8(old,0),load8(old,1),load8(old,2)])
assert(old_bright==0,"FP64 control loses the sub-ULP boundary")
free(old)
for formula in range(4) {
   deep.write_params(pc,[1.0,0.0,1e-24,0.0,0.0],[0.0,0.0,0.0,0.0],float(W),float(H),formula,1,256,2,1.0)
   def ptr pixels=capture(high,pc,128,0)
   mut int left=0,right=0
   for y in range(H) {
      for x in range(W) {
         if bright(pixels,x,y) {
            if x<W/2 { left+=1 }
            elif x>W/2 { right+=1 }
         }
      }
   }
   if formula==0 && output!="" { assert(is_ok(file_write(output+"/double-double.png",png.encode_png(pixels,W,H,W,H))),"save deep capture") }
   print("SETS-DEEP-VULKAN",formula,left,right)
   assert(left==0 && right==(W/2)*H,"deep shader resolves the exact Julia boundary: "+to_str([formula,left,right]))
   free(pixels)
}

;; The CPU-supplied low coordinate word must shift the visible boundary.
deep.write_params(pc,[1.0,0.0,1e-24,-1e-25,0.0],[0.0,0.0,0.0,0.0],float(W),float(H),0,1,256,2,1.0)
def ptr shifted=capture(high,pc,128,0)
assert(!bright(shifted,W/2+5,H/2) && bright(shifted,W/2+12,H/2),"center low word shifts the real boundary")
free(shifted)

;; A right-click at deep zoom supplies the two-word Julia parameter.
;; The exact z=0 sample is bounded for c=-2+epsilon and escapes for
;; c=-2-epsilon, though both round to -2 in binary64.
deep.write_params(pc,[0.0,0.0,1e-24,0.0,0.0],[-2.0,0.0,1e-25,0.0],float(W),float(H),0,1,256,2,1.0)
def ptr bounded=capture(high,pc,128,0)
assert(!bright(bounded,W/2,H/2),"positive Julia parameter residual is bounded")
free(bounded)
deep.write_params(pc,[0.0,0.0,1e-24,0.0,0.0],[-2.0,0.0,-1e-25,0.0],float(W),float(H),0,1,256,2,1.0)
def ptr escaped=capture(high,pc,128,0)
assert(bright(escaped,W/2,H/2),"negative Julia parameter residual escapes")
free(escaped)
print("SETS-DEEP-VULKAN-RESIDUALS-OK")
gfx.renderer_wait_idle()
vulkan.destroy_pipeline(vk._get_device(),high,0)
vulkan.destroy_pipeline(vk._get_device(),wide,0)
free_raw(pc)
gfx.shutdown()
print("SETS-DEEP-VULKAN-OK")
