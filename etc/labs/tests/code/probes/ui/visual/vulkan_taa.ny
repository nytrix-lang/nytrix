;; Native Vulkan oracle:
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; build/release/ny-full --run=jit --no-progress etc/labs/tests/code/probes/ui/visual/vulkan_taa.ny
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk.effects.temporal as taa
use core.os.render.backend.vk.effects.fxaa as fxaa
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.vulkan as vk

def int W=160
def int H=120
def int BLACK=gfx.color_pack(0.0,0.0,0.0,1.0)
def int WHITE=gfx.color_pack(1.0,1.0,1.0,1.0)
def bool MSAA_TEST=common.env_truthy("NY_TAA_TEST_MSAA")
def vs="""#version 450
layout(location=0) in vec3 pos;
layout(location=1) in vec2 uv;
layout(location=0) out vec2 localUV;
layout(push_constant) uniform P {mat4 vp;layout(offset=64) vec4 param;} pc;
void main(){localUV=uv;gl_Position=pc.vp*vec4(pos.xy,pc.param.x,1.0);}
"""
def fs="""#version 450
layout(location=0) in vec2 localUV;
layout(location=0) out vec4 color;
layout(push_constant) uniform P {layout(offset=64) vec4 param;} pc;
void main(){
   if(pc.param.y>0.5) {
      if(localUV.x+localUV.y>1.0) discard;
      // Green identifies the foreground for the disocclusion oracle;
      // its red component could still ghost past RGB neighborhood clamp.
      color=vec4(1,0.25,0,1);
   } else {
      // High contrast, world-space stripes allow the color clamp to accept
      // red in the blue neighborhood: depth must prevent occluder ghosts.
      float stripe=step(0.5,fract(localUV.x*100.0));
      color=vec4(stripe,0,1.0-stripe,1);
   }
}
"""
mut ?handle pipe=0
mut ptr pc=0
mut list last_vp=[]

fn camera(f64 x) list {
   mat.mat4_mul(mat.mat4_perspective(1.04719755,float(W)/float(H),0.1,20.0),mat.mat4_translate(-x,0.0,0.0))
}

fn scene(list vp,bool background=true) {
   gfx.set_view_proj(vp)
   gfx.set_model_matrix(mat.mat4_identity())
   gfx.set_unlit(false)
   if background {
      store32_f32(pc,-5.0,0) store32_f32(pc,0.0,4)
      assert(gfx.draw_shader_rect(-5.0,-5.0,10.0,10.0,pipe,pc,16,64),"background depth draw")
   }
   store32_f32(pc,-2.0,0) store32_f32(pc,1.0,4)
   assert(gfx.draw_shader_rect(-0.65,-0.65,1.3,1.3,pipe,pc,16,64),"foreground depth draw")
}

fn frame(list base,bool temporal,str key="scene",bool allow_history=true,bool background=true) ptr {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin actual Vulkan frame")
   if temporal {
      last_vp=taa.begin(base,key,allow_history)
      scene(last_vp,background)
      if allow_history && !MSAA_TEST {
         assert(taa.apply(),"temporal scene/history captured")
      } else {
         assert(!taa.apply()&&!taa.history_ready(),"unsupported/invalid temporal history cannot resolve")
         assert(fxaa.apply(true)==!MSAA_TEST,"select spatial fallback only on supported 1x targets")
      }
   } else { scene(base,background) }
   gfx.set_ortho_2d(0.0,float(W),0.0,float(H))
   gfx.set_unlit(true)
   gfx.draw_rect_fast(132.0,4.0,24.0,24.0,BLACK)
   for y in range(4) {
      for x in range(4) {
         if ((x+y)&1)==0 { gfx.draw_rect_fast(132.0+float(x)*6.0,4.0+float(y)*6.0,6.0,6.0,WHITE) }
      }
   }
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit scene plus UI")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb)&&int(fb.get("width",0))==W&&int(fb.get("height",0))==H,"native readback extent")
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p,"actual framebuffer")
   p
}

gfx.set_backend_type(gfx.BACKEND_VK)
assert(gfx.init_window(W,H,"TAA Vulkan pixels",0,false,false,MSAA_TEST ? 4 : 1),"native Vulkan init")
assert(gfx.vk_available(),"native Vulkan renderer")
assert(MSAA_TEST ? int(vks._cfg_msaa)==4&&!taa.supported() : taa.supported(),"temporal support matches actual depth target")
def vert=gfx.compile_shader(vs,"vert")
def frag=gfx.compile_shader(fs,"frag")
assert(vert&&frag,"test depth shaders")
pipe=gfx.create_pipeline(vert,frag,3,1,1,0)
vk.destroy_shader_module(vks._device,vert,0)
vk.destroy_shader_module(vks._device,frag,0)
assert(pipe,"depth writing test pipeline")
pc=zalloc(16)
taa.set_enabled(true)
def base=camera(0.0)
def ptr raw=frame(base,false)

if MSAA_TEST {
   def ptr fallback=frame(base,true)
   mut int diff=0
   for i in range(W*H*4) { if load8(raw,i)!=load8(fallback,i) { diff+=1 } }
   assert(diff==0,"MSAA scene unchanged by unsupported temporal/spatial AA")
   free(raw,fallback,pc)
   taa.release()
   fxaa.release()
   _=vk.device_wait_idle(vks._device)
   vk.destroy_pipeline(vks._device,pipe,0)
   gfx.shutdown()
   print("VULKAN-TAA-MSAA-NOOP-OK")
   exit(0)
}

def ptr seed=frame(base,true)
assert(taa.history_ready(),"first frame seeds history")
mut ptr resolved=0
for i in range(8) {
   if resolved { free(resolved) }
   resolved=frame(base,true)
}

def final_vp=last_vp
def ptr jittered_raw=frame(final_vp,false)
mut int changes=0
mut int intermediate=0
mut int seed_diff=0
mut int overlay_diff=0
mut int top_white=0
mut int bottom_white=0
for y in range(4,28) {
   for x in range(132,156) {
      if load8(raw,(y*W+x)*4)>250 && load8(raw,(y*W+x)*4+1)>250 { top_white+=1 }
      if load8(raw,((H-1-y)*W+x)*4)>250 && load8(raw,((H-1-y)*W+x)*4+1)>250 { bottom_white+=1 }
   }
}

def flipped=bottom_white>top_white
for y in range(H) {
   for x in range(W) {
      def sy=flipped ? H-1-y : y
      def o=(sy*W+x)*4
      if load8(seed,o)!=load8(raw,o)||load8(seed,o+2)!=load8(raw,o+2) { seed_diff+=1 }
      def r=load8(resolved,o)
      def b=load8(resolved,o+2)
      if load8(jittered_raw,o)!=r||load8(jittered_raw,o+2)!=b { changes+=1 }
      if r>5&&r<250&&b>5&&b<250 { intermediate+=1 }
      if x>=132&&x<156&&y>=4&&y<28 {
         if load8(raw,o)!=r||load8(raw,o+1)!=load8(resolved,o+1)||load8(raw,o+2)!=b { overlay_diff+=1 }
      }
   }
}

print(["TAA static pixels",changes,intermediate,seed_diff,overlay_diff,top_white,bottom_white])
assert(seed_diff==0,"unjittered first frame exactly seeds current")
assert(changes>100&&intermediate>100,"history resolve alters real subpixel scene samples")
assert(overlay_diff==0&&int(max(top_white,bottom_white))==288,"UI checker unaffected by temporal accumulation")
def moved=camera(0.24)
def ptr moving=frame(moved,true)
def moving_vp=last_vp
def ptr moving_raw=frame(moving_vp,false)
mut int moving_changes=0
for i in range(W*H) {
   if load8(moving,i*4)!=load8(moving_raw,i*4)||load8(moving,i*4+2)!=load8(moving_raw,i*4+2) { moving_changes+=1 }
}

print(["TAA moving pixels",moving_changes])
assert(moving_changes>100,"camera motion reprojects and still uses history")

;; Ground disocclusion in the actual preceding raw jittered frame. Reproject
;; each newly exposed blue background pixel at its known world-plane depth.
;; Select only pixels where previous raw depth belonged to the foreground
;; (green marker), and current red neighbors would allow stale red through
;; the neighborhood clamp. The GPU depth rejection must preserve blue.
def depth_clip=mat.mat4_mul_vec4(moving_vp,[0.0,0.0,-5.0,1.0])
def f64 depth=float(depth_clip[2])/float(depth_clip[3])
def reproj=mat.mat4_mul(final_vp,mat.mat4_inverse(moving_vp))
mut int disoccluded=0
mut int ghosts=0
for y in range(1,H-1) {
   for x in range(1,130) {
      def sy=flipped ? H-1-y : y
      def o=(sy*W+x)*4
      if load8(moving_raw,o)>5||load8(moving_raw,o+1)>5||load8(moving_raw,o+2)<250 { continue }
      if load8(moving_raw,o-4)<250&&load8(moving_raw,o+4)<250 { continue }
      def p=mat.mat4_mul_vec4(reproj,[2.0*(float(x)+0.5)/float(W)-1.0,
            1.0-2.0*(float(y)+0.5)/float(H),depth,1.0])
      if float(p[3])<=0.0 { continue }
      def int ox=int((0.5+0.5*float(p[0])/float(p[3]))*float(W))
      def int oy=int((0.5-0.5*float(p[1])/float(p[3]))*float(H))
      if ox<0||ox>=W||oy<0||oy>=H { continue }
      def old_y=flipped ? H-1-oy : oy
      def old=(old_y*W+ox)*4
      if load8(jittered_raw,old+1)<10||load8(jittered_raw,old)<250 { continue }
      disoccluded+=1
      if load8(moving,o)>5||load8(moving,o+1)>5||load8(moving,o+2)<250 { ghosts+=1 }
   }
}

print(["TAA depth disocclusion pixels",disoccluded,ghosts])
assert(disoccluded>30&&ghosts==0,"depth rejection prevents stale foreground red leaking into exposed background")
taa.invalidate()
def ptr reset=frame(moved,true)
def ptr current=frame(moved,false)
mut int reset_diff=0
for i in range(W*H*4) { if load8(reset,i)!=load8(current,i) { reset_diff+=1 } }
assert(reset_diff==0,"explicit geometry/camera invalidation seeds clean current pixels")
print(["TAA invalidation pixels",reset_diff])
def ptr edited=frame(moved,true,"changed geometry revision")
mut int edited_diff=0
for i in range(W*H*4) { if load8(edited,i)!=load8(current,i) { edited_diff+=1 } }
assert(edited_diff==0,"scene key change invalidates history and jitter")
def cut=camera(50.0)
def ptr cut_aa=frame(cut,true,"changed geometry revision")
def ptr cut_raw=frame(cut,false)
mut int cut_diff=0
for i in range(W*H*4) { if load8(cut_aa,i)!=load8(cut_raw,i) { cut_diff+=1 } }
assert(cut_diff==0,"large camera cut invalidates and seeds current scene")
print(["TAA scene-key and camera-cut pixels",edited_diff,cut_diff])
def ptr spatial=frame(moved,true,"changing",false)
mut int spatial_diff=0
for i in range(W*H*4) { if load8(spatial,i)!=load8(current,i) { spatial_diff+=1 } }
assert(spatial_diff>20&&!taa.history_ready(),"dynamic/unsupported history falls back to actual FXAA pixels")
print(["TAA FXAA fallback pixels",spatial_diff])

;; An actual silhouette over clear depth (sky) must accumulate coverage,
;; rather than shimmer between hard pixel masks as the projection jitters.
def ptr sky_raw=frame(base,false,"sky",true,false)
mut ptr sky=0
for i in range(9) {
   if sky { free(sky) }
   sky=frame(base,true,"sky",true,false)
}

mut int sky_edge=0
mut int sky_flat=0
for y in range(H) {
   for x in range(130) {
      def sy=flipped ? H-1-y : y
      def o=(sy*W+x)*4
      if load8(sky,o)>5&&load8(sky,o)<250 { sky_edge+=1 }
      if (x<20||y<20||y>100)&&load8(sky,o)!=load8(sky_raw,o) { sky_flat+=1 }
   }
}

print(["TAA clear-depth silhouette pixels",sky_edge,sky_flat])
assert(sky_edge>20&&sky_flat==0,"static silhouette coverage accumulates without blurring flat sky")
free(sky_raw,sky)
free(raw,seed,resolved,jittered_raw,moving,moving_raw,reset,current,edited,cut_aa,cut_raw,spatial,pc)
taa.release()
fxaa.release()
_ = vk.device_wait_idle(vks._device)
vk.destroy_pipeline(vks._device,pipe,0)
gfx.shutdown()
print("VULKAN-TAA-PIXELS-OK")
