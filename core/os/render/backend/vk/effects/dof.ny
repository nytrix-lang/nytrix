;; Depth of field with autofocus: a post pass over the completed Vulkan
;; scene, after antialiasing and before overlays and UI.
;;
;; The scene color (with its mip chain) and the D32 depth are captured as
;; for TAA. The depth travels through a host-visible buffer, so the CPU
;; reads a small grid at the screen centre one frame late and eases the
;; focus toward it in inverse distance, the way a lens pulls focus: quick
;; for near subjects, gentle at distance. The shader turns each pixel's
;; distance into a circle of confusion, coc = blur * |1 - focus/d| pixels
;; (a thin lens at a fixed aperture, independent of the scene's unit
;; scale: `blur` is the disc of a point at infinity), and gathers a 48-tap golden-angle disc. Each tap counts only if
;; its own blur reaches this pixel, and a tap behind this pixel may not
;; spread wider than this pixel's own blur, so a sharp subject keeps its
;; edge against a blurred background while a blurred foreground still
;; spreads over what is behind it. Blurred taps read the mip that matches
;; their blur, so a wide bokeh stays smooth with few taps.
;;
;; NY_UI_DOF=1 enables it; NY_DOF_FOCUS=<d> fixes the focus (scene units);
;; NY_DOF_APERTURE scales the blur (default 1); NY_UI_DOF_TRACE prints the
;; focus each second.
module core.os.render.backend.vk.effects.dof(requested, set_enabled, supported, enabled, failed,
   set_focus, set_aperture, focus_setting, aperture, focus, target, apply, release)
use core
use core.os.render as gfx
use core.common as common
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.renderer as renderer
use core.os.render.backend.vk.texture as tex
use core.os.render.backend.vk.buffers as buffers
use core.os.render.backend.vk.vulkan as vk

mut int _override = -1
mut f64 _manual = -1.0
mut f64 _aperture = -1.0

fn requested() bool { _override >= 0 ? _override == 1 : profile.env_truthy_cached("NY_UI_DOF") }

fn supported() bool {
   gfx.vk_available() && vks._cfg_msaa == 1 && !!vks._bindless_ds && renderer.temporal_depth_available()
}

fn enabled() bool { requested() && supported() }
def _vertex = """#version 450

layout(location=1) in vec2 uv ;

void main() { gl_Position = vec4(uv.x*2.0-1.0, 1.0-uv.y*2.0, 0.0, 1.0) ; }
"""
def _fragment = """#version 450
#extension GL_EXT_nonuniform_qualifier : require

layout(set=0,binding=0) uniform sampler2D texSamplers[1024] ;

layout(push_constant) uniform Params {
layout(offset=64) uvec4 slots ;  // color, depth, flags (1 reverse Z)
layout(offset=80) vec4 lens ;    // near, far, focus distance, background blur (px)
layout(offset=96) vec4 limits ;  // max radius px, max mip
} pc ;

layout(location=0) out vec4 outColor ;

float meters(float z) {
if ((pc.slots.z & 1u) != 0u) z = 1.0 - z ;
float n = pc.lens.x, f = pc.lens.y ;
float a = f/(n-f), b = n*f/(n-f) ;
// clip z/w = -a + b/d for a point d scene units ahead.
float d = b/(z + a) ;
return (z >= 0.999999 || !(d > 0.0)) ? f : d ;
}

float coc(float d) {
return min(pc.limits.x, pc.lens.w*abs(1.0 - pc.lens.z/d)) ;
}

void main() {
ivec2 extent = textureSize(texSamplers[nonuniformEXT(pc.slots.x)],0) ;
ivec2 pixel = ivec2(gl_FragCoord.xy) ;
vec2 texel = 1.0/vec2(extent) ;
vec2 uv = gl_FragCoord.xy*texel ;
float dc = meters(texelFetch(texSamplers[nonuniformEXT(pc.slots.y)],pixel,0).r) ;
float cc = coc(dc) ;
vec3 center = textureLod(texSamplers[nonuniformEXT(pc.slots.x)],uv,0.0).rgb ;
float radius = pc.limits.x ;
if (radius < 0.75) { outColor = vec4(center,1.0) ; return ; }
// The centre always counts, at the weight of one tap's area.
vec3 sum = center ;
float weight = 1.0 ;
const int TAPS = 48 ;
const float GOLDEN = 2.39996323 ;
for (int i = 0 ; i < TAPS ; ++i) {
float r = radius*sqrt((float(i)+0.5)/float(TAPS)) ;
float t = float(i)*GOLDEN ;
vec2 o = vec2(cos(t),sin(t))*r ;
vec2 su = clamp(uv + o*texel, 0.5*texel, vec2(1.0)-0.5*texel) ;
float ds = meters(texelFetch(texSamplers[nonuniformEXT(pc.slots.y)],ivec2(su*vec2(extent)),0).r) ;
float cs = coc(ds) ;
// Background behind this pixel may not spread past this pixel's blur.
if (ds > dc) cs = min(cs, max(cc, 0.0)) ;
float w = smoothstep(-0.75, 0.75, cs - r + 0.5) ;
if (w <= 0.0) continue ;
float lod = clamp(log2(max(cs*0.35,1.0)), 0.0, pc.limits.y) ;
sum += textureLod(texSamplers[nonuniformEXT(pc.slots.x)],su,lod).rgb*w ;
weight += w ;
}
outColor = vec4(sum/weight,1.0) ;
}
"""
mut ?handle _device = 0
mut ?handle _pass = 0
mut ?handle _pipe = 0
mut ptr _readback = 0
mut ptr _scratch = 0
mut ptr _pc = 0
mut int _depth = -1
mut int _w = 0
mut int _h = 0
mut bool _attempted = false
mut bool _warm = false
mut f64 _focus = 4.0
mut f64 _target = 4.0
mut int _last = 0
mut int _traced = 0

fn set_enabled(bool on) bool {
   def changed = requested() != on
   _override = on ? 1 : 0
   if changed && on && failed() { release() }
   changed
}

fn set_focus(f64 metres) {
   "Fix the focus distance (scene units); zero or less returns to autofocus."
   _manual = metres
}

fn set_aperture(f64 scale) {
   "Blur strength: 1 is a moderate lens, 2 a fast one, 0 the env default."
   _aperture = scale
}

fn focus_setting() f64 { _manual>0.0 ? _manual : 0.0 }

fn aperture() f64 { _aperture>0.0 ? _aperture : 1.0 }

fn focus() f64 { _focus }

fn target() f64 { _target }

fn failed() bool { _attempted && (!_pipe || !_readback || !_pc || !_scratch || _depth < 0) }

fn release() {
   if _device && _device == vks._device {
      _ = vk.device_wait_idle(_device)
      if _pipe { vk.destroy_pipeline(_device,_pipe,0) }
      if _readback {
         vk.destroy_buffer(_device,load64_h(_readback,0),0)
         vk.free_memory(_device,load64_h(_readback,8),0)
      }
      if _depth >= 0 {
         tex.set_texture_protected(_depth,false)
         tex.destroy_texture(_depth)
      }
   }
   if _readback { free(_readback) }
   if _scratch { free(_scratch) }
   if _pc { free(_pc) }
   _pipe=0 _readback=0 _scratch=0 _pc=0 _depth=-1
   _device=0 _pass=0 _w=0 _h=0 _attempted=false _warm=false
}

fn _ensure() bool {
   def int w = int(vks._swapchain_extent_w)
   def int h = int(vks._swapchain_extent_h)
   if _device != vks._device || _pass != vks._render_pass || _w != w || _h != h {
      release()
      _device=vks._device _pass=vks._render_pass _w=w _h=h
   }
   if _attempted { return !failed() }
   _attempted=true
   if !_device || !_pass || w <= 0 || h <= 0 || w*h > 33554432 { return false }
   _scratch=zalloc(160)
   _pc=zalloc(48)
   if !_scratch || !_pc { return false }
   ;; Transfer source and destination, host visible: the capture passes the
   ;; depth through it and the CPU reads the centre for autofocus.
   _readback=buffers.mapped_commands(w*h*4,3)
   if !_readback { return false }
   _depth=tex.create_texture_ex(w,h,0,100,0,33071,33071,false)
   if _depth < 0 { return false }
   if _depth >= 1024 || !tex.bindless_sync_texture_slot(_depth) {
      tex.destroy_texture(_depth)
      _depth=-1
      return false
   }
   tex.set_texture_protected(_depth,true)
   def vs=gfx.compile_shader(_vertex,"vert")
   if !vs { return false }
   def fs=gfx.compile_shader(_fragment,"frag")
   if fs {
      _pipe=gfx.create_pipeline(vs,fs,3,0,0,0)
      vk.destroy_shader_module(_device,fs,0)
   }
   vk.destroy_shader_module(_device,vs,0)
   !!_pipe
}

fn _metres(f64 z0,f64 near,f64 far,bool reverse) f64 {
   def f64 z=reverse ? 1.0-z0 : z0
   if !(z>=0.0) || z>=0.999999 { return far }
   def f64 a=far/(near-far),b=near*far/(near-far)
   def f64 d=b/(z+a)
   d>0.0 ? d : far
}

fn _autofocus(f64 near,f64 far,bool reverse) f64 {
   ;; A 5x5 grid over the central 6% of the height, read from last frame's
   ;; depth. The focus takes the nearer third (a subject in front of a
   ;; wall wins), insertion-sorted in place, no lists.
   def ptr map=load64(_readback,16)
   if !map { return _target }
   def int step=max(1,int(float(_h)*0.015))
   mut ptr d=zalloc(25*8)
   if !d { return _target }
   mut int n=0
   mut int j=-2
   while j<=2 {
      mut int i=-2
      while i<=2 {
         def int x=_w/2+i*step,y=_h/2+j*step
         def f64 v=_metres(load32_f32(map,4*(y*_w+x)),near,far,reverse)
         mut int k=n
         while k>0 && load64_f64(d,(k-1)*8)>v {
            store64_f64(d,load64_f64(d,(k-1)*8),k*8)
            k-=1
         }
         store64_f64(d,v,k*8)
         n+=1
         i+=1
      }
      j+=1
   }
   def f64 pick=load64_f64(d,8*8)
   free(d)
   min(pick,far*0.5)
}

fn apply(f64 near,f64 far,bool ortho=false) bool {
   "Blur the completed scene by depth around the autofocus distance. False leaves the scene as it was."
   if !requested() || ortho || !supported() || !vks.frame_open() || !_ensure() {
      if profile.env_truthy_cached("NY_UI_DOF_TRACE") && _traced==0 {
         _traced=1
         print("[dof] off: ortho " + to_str(ortho) + " supported " + to_str(supported()) +
            " frame " + to_str(vks.frame_open()) + " failed " + to_str(failed()) + " msaa " + to_str(vks._cfg_msaa) + " depth " + to_str(renderer.temporal_depth_available()) + " bindless " + to_str(!!vks._bindless_ds) + " r.msaa " + to_str(renderer._cfg_msaa) + " fmt " + to_str(renderer._depth_format) + " xfer " + to_str(renderer._temporal_depth_transfer))
      }
      return false
   }
   if !(near>0.0) || !(far>near) { return false }
   def bool reverse=common.reverse_depth()
   ;; Focus: fixed, or eased toward the centre depth in diopters.
   def int now=ticks()
   def f64 dt=_last>0 ? min(0.25,max(0.0,float(now-_last)/1000000000.0)) : 0.0
   _last=now
   mut f64 fixed=_manual
   if fixed<0.0 {
      def env=profile.env_trim_cached("NY_DOF_FOCUS")
      if env.len>0 { fixed=float(env) }
   }
   if fixed>0.0 {
      _target=fixed
      _focus=fixed
   } else {
      if _warm {
         def f64 aim=_autofocus(near,far,reverse)
         if abs(aim-_target)>0.015*_target { _target=aim }
      }
      def f64 a=1.0/max(near,_focus),b=1.0/max(near,_target)
      def f64 k=1.0-exp(-dt*6.0)
      _focus=1.0/max(1.0/far,a+(b-a)*k)
   }
   mut f64 scale=_aperture
   if scale<=0.0 {
      def env=profile.env_trim_cached("NY_DOF_APERTURE")
      scale=env.len>0 ? float(env) : 1.0
   }
   if !renderer.capture_temporal_scene(_depth,load64_h(_readback,0),_scratch) { return false }
   _warm=true
   def int color=renderer.scene_color_capture_texture_id()
   if color<0 || color>=1024 {
      renderer.clear_scene_color_capture()
      return false
   }
   ;; The far background blurs to 0.6% of the height; the near foreground
   ;; up to 1%.
   def f64 px=float(_h)*0.006*scale
   def f64 maxr=min(48.0,float(_h)*0.010*max(1.0,scale))
   store32(_pc,color,0)
   store32(_pc,_depth,4)
   store32(_pc,reverse ? 1 : 0,8)
   store32(_pc,0,12)
   store32_f32(_pc,near,16)
   store32_f32(_pc,far,20)
   store32_f32(_pc,_focus,24)
   store32_f32(_pc,px,28)
   store32_f32(_pc,maxr,32)
   store32_f32(_pc,5.0,36)
   store32_f32(_pc,0.0,40)
   store32_f32(_pc,0.0,44)
   def ok=gfx.draw_shader_rect(0.0,0.0,float(_w),float(_h),_pipe,_pc,48,64)
   renderer.clear_scene_color_capture()
   if profile.env_truthy_cached("NY_UI_DOF_TRACE") && now-_traced>1000000000 {
      _traced=now
      print("[dof] near " + to_str(near) + " far " + to_str(far) + " focus " + to_str(_focus) + " target " + to_str(_target) +
         " blur " + to_str(int(px)) + " px max " + to_str(int(maxr)) + " px")
   }
   ok
}
