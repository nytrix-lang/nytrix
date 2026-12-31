;; Optional Vulkan temporal antialiasing. A jittered scene is resolved
;; against reprojected, depth-validated scene history before editor UI.
module core.os.render.backend.vk.effects.temporal(balance,sharpen,set_resolve,requested, set_enabled, supported, enabled, failed, invalidate, begin, begin_live, begin_rev, apply, history_ready, release)
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.common as common
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.renderer as renderer
use core.os.render.backend.vk.texture as tex
use core.os.render.backend.vk.buffers as buffers
use core.os.render.backend.vk.vulkan as vk

mut int _override = -1
mut int _balance=1
mut int _sharp=0

fn balance() int { _balance }

fn sharpen() f64 { float(_sharp)*0.01 }

fn set_resolve(int response,f64 strength) bool {
   def int n=int(strength*100.0+0.5)
   if n<0 || n>100 || response<0 || response>2 || (n==_sharp && response==_balance) { return false }
   _balance=response _sharp=n
   invalidate()
   true
}

fn requested() bool { _override >= 0 ? _override == 1 : profile.env_truthy_cached("NY_UI_TAA") }

fn supported() bool {
   gfx.vk_available() && vks._cfg_msaa == 1 && !!vks._bindless_ds && renderer.temporal_depth_available()
}

fn enabled() bool { requested() && supported() }
def _vertex = """#version 450
layout(location=1) in vec2 uv;
void main() { gl_Position = vec4(uv.x*2.0-1.0, 1.0-uv.y*2.0, 0.0, 1.0); }
"""
def _fragment = """#version 450
#extension GL_EXT_nonuniform_qualifier : require
layout(set=0,binding=0) uniform sampler2D texSamplers[1024];
layout(push_constant) uniform Params {
    layout(offset=64) mat4 depthReprojection;
    layout(offset=128) mat4 colorReprojection;
    layout(offset=192) uvec4 slots; // current color, current depth, history color, history depth
    layout(offset=208) uint staticView;
} pc;
layout(location=0) out vec4 outColor;
vec3 scene(ivec2 p, ivec2 extent) {
    return texelFetch(texSamplers[nonuniformEXT(pc.slots.x)],clamp(p,ivec2(0),extent-1),0).rgb;
}
float depthAt(ivec2 p, ivec2 extent) {
    float z=texelFetch(texSamplers[nonuniformEXT(pc.slots.y)],clamp(p,ivec2(0),extent-1),0).r;
    // Raw D32 may be reverse-mapped by the Vulkan viewport. All reprojection
    // matrices and sky/disocclusion thresholds remain in canonical clip Z.
    return (pc.staticView & 2u)!=0u ? 1.0-z : z;
}
float oldDepth(ivec2 p, ivec2 extent) {
    float z=texelFetch(texSamplers[nonuniformEXT(pc.slots.w)],clamp(p,ivec2(0),extent-1),0).r;
    return (pc.staticView & 2u)!=0u ? 1.0-z : z;
}
vec3 toYcc(vec3 c) { return vec3(dot(c,vec3(.25,.5,.25)),dot(c,vec3(.5,0.,-.5)),dot(c,vec3(-.25,.5,-.25))); }
vec3 fromYcc(vec3 c) { return vec3(c.x+c.y-c.z,c.x+c.z,c.x-c.y-c.z); }
// Sharp history lookup: Catmull-Rom in five bilinear taps. Plain bilinear
// reads blur the picture a little more on every moving frame.
vec3 oldColor(vec2 uv, vec2 size) {
    vec2 p=uv*size,c=floor(p-.5)+.5,f=p-c;
    vec2 w0=f*(-.5+f*(1.-.5*f)),w1=1.+f*f*(-2.5+1.5*f),w2=f*(.5+f*(2.-1.5*f)),w3=f*f*(-.5+.5*f);
    vec2 w12=w1+w2,t0=(c-1.)/size,t3=(c+2.)/size,t12=(c+w2/w12)/size;
    uint h=pc.slots.z;
    vec4 r=vec4(0);
    r+=vec4(textureLod(texSamplers[nonuniformEXT(h)],vec2(t12.x,t0.y),0.).rgb,1.)*(w12.x*w0.y);
    r+=vec4(textureLod(texSamplers[nonuniformEXT(h)],vec2(t0.x,t12.y),0.).rgb,1.)*(w0.x*w12.y);
    r+=vec4(textureLod(texSamplers[nonuniformEXT(h)],t12,0.).rgb,1.)*(w12.x*w12.y);
    r+=vec4(textureLod(texSamplers[nonuniformEXT(h)],vec2(t3.x,t12.y),0.).rgb,1.)*(w3.x*w12.y);
    r+=vec4(textureLod(texSamplers[nonuniformEXT(h)],vec2(t12.x,t3.y),0.).rgb,1.)*(w12.x*w3.y);
    return max(r.rgb/r.a,vec3(0));
}
void main() {
    ivec2 extent = textureSize(texSamplers[nonuniformEXT(pc.slots.x)],0);
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    vec2 uv = gl_FragCoord.xy / vec2(extent);
    vec3 current = scene(pixel,extent);
    outColor = vec4(current,1.0);
    // The nearest surface around the pixel decides where it came from, so a
    // silhouette moves as one with its object and keeps its smooth edge.
    float z = 1.0, far = 0.0;
    vec3 mean = vec3(0), square = vec3(0), soft = vec3(0);
    ivec2 at = ivec2(0);
    for (int y=-1;y<=1;++y) for (int x=-1;x<=1;++x) {
        float q = depthAt(pixel+ivec2(x,y),extent);
        if (q<z) { z=q; at=ivec2(x,y); }
        far = max(far,q);
        vec3 c = toYcc(scene(pixel+ivec2(x,y),extent));
        mean += c; square += c*c;
        soft += c*float((2-abs(x))*(2-abs(y)));
    }
    mean /= 9.0;
    vec3 spread = sqrt(max(square/9.0-mean*mean,vec3(0)));
    // With no past to lean on, one jittered sample leaves a dotted rim on
    // whatever moves. The tent over the neighbors stands in for it.
    vec3 alone = fromYcc(soft/16.0);
    float edge = smoothstep(0.02,0.10,spread.x);
    outColor = vec4(mix(current,alone,edge),1.0);
    if (!(z>=0.0 && z<=1.0)) return;
    bool sky = z>=0.999999;
    vec2 near = (gl_FragCoord.xy+vec2(at))/vec2(extent);
    vec4 clip = vec4(near.x*2.0-1.0,1.0-near.y*2.0,sky?0.999999:z,1.0);
    vec4 prev = pc.depthReprojection*clip, old = pc.colorReprojection*clip;
    if (!(prev.w>0.000001) || !(old.w>0.000001)) return;
    vec3 p = prev.xyz/prev.w;
    vec2 seen = vec2(p.x*0.5+0.5,0.5-p.y*0.5);
    // Any texel around the old place may hold the surface: the two depth
    // pictures sit on different subpixel grids.
    float gap = 1e9;
    ivec2 oldPixel = ivec2(floor(seen*vec2(extent)));
    for (int y=-1;y<=1;++y) for (int x=-1;x<=1;++x) {
        float q = oldDepth(oldPixel+ivec2(x,y),extent);
        gap = min(gap, sky ? (q>=0.999999?0.0:1e9) : (q>=0.999999?1e9:abs(q-p.z)));
    }
    bool lost = gap>max(0.00002,0.02*(1.0-p.z));
    if (lost && edge<=0.0) return;
    bool still = (pc.staticView & 1u)!=0u;
    vec2 move = still ? vec2(0) : vec2(old.x/old.w*0.5+0.5,0.5-old.y/old.w*0.5)-near;
    vec2 from = uv+move;
    if (any(lessThan(from,vec2(0))) || any(greaterThan(from,vec2(1)))) return;
    float speed = length(move*vec2(extent));
    vec3 history = still || speed<0.01 ? texelFetch(texSamplers[nonuniformEXT(pc.slots.z)],pixel,0).rgb
                                       : oldColor(from,vec2(extent));
    // Pull the old color to what stands around the pixel now. Objects carry
    // no motion of their own here; this is what keeps them free of trails.
    float rest = lost ? 0.0 : 1.0-clamp(speed/1.5,0.0,1.0);
    vec3 h = toYcc(history)-mean, room = spread*(lost ? 0.6 : mix(1.35,1.0,clamp(speed/8.0,0.0,1.0)))+1.0/510.0;
    // A wire or a glint thinner than a pixel falls between the samples in
    // some frames and lights a whole one in others. With the view at rest the
    // past may differ by a little more than the neighbors do right now, which
    // holds it still; the margin is too small to leave a trail.
    room += rest*vec3(0.022,0.012,0.012);
    vec3 over = abs(h)/room;
    float most = max(over.x,max(over.y,over.z));
    if (most>1.0) h /= most;
    history = fromYcc(mean+h);
    float response=float((pc.staticView >> 2u) & 3u)-1.0;
    float keep = mix(0.92+0.035*response,0.80+0.12*response,clamp(speed/24.0,0.0,1.0));
    keep = mix(keep,max(keep,0.945),rest);
    // A single bright sample weighs less than a steady one: no sparkle.
    float now=(1.0-keep)/(1.0+1.6*toYcc(current).x), past=keep/(1.0+1.6*toYcc(history).x);
    vec3 resolved=lost ? mix(outColor.rgb,history,0.5*edge) : (current*now+history*past)/(now+past);
    // The history keeps eight bits, where a slow blend stalls a few levels
    // short and an old picture shines through for good. Always close at
    // least one level.
    if (!lost) {
        vec3 off=resolved-current, whole=history-current;
        resolved=current+sign(off)*min(abs(off),max(abs(whole)-1.0/255.0,vec3(0.0)));
    }
    // Reuse the tent filter. Limit detail recovery to local contrast and
    // skip disocclusions to keep jitter and edge halos out of history.
    float strength=float(pc.staticView >> 8u)*0.004;
    float detail=clamp(toYcc(current-alone).x,-spread.x*0.45,spread.x*0.45);
    outColor=vec4(clamp(resolved+vec3(lost ? 0.0 : detail*strength),0.0,1.0),1.0);
}
"""
mut ?handle _device = 0
mut ?handle _pass = 0
mut ?handle _pipe = 0
mut ?handle _buffer = 0
mut ?handle _memory = 0
mut ptr _scratch = 0
mut ptr _pc = 0
mut int _w = 0
mut int _h = 0
mut int _color_format = 0
mut int _history_color = -1
mut list _depth_slots = [-1,-1]
mut int _next_depth = 0
mut bool _attempted = false
mut bool _valid = false
mut bool _prepared = false
mut int _sample = 0

;; Text and revision keys keep their own slots: one untyped slot held both,
;; the comparison never matched, and every frame started its history over.
mut str _key = ""
mut int _rev = 0
mut list _previous_vp = []
mut list _previous_base = []
mut list _current_vp = []
mut list _current_base = []
mut list _reprojection = []
mut list _color_reprojection = []
mut bool _static_view = false
mut int _rest_frames=0

fn history_ready() bool { _valid }

fn invalidate() {
   _valid = false
   _prepared = false
   _sample = 0
   _key = ""
   _previous_vp = []
   _previous_base = []
}

fn set_enabled(bool on) bool {
   def changed = requested() != on
   _override = on ? 1 : 0
   if changed {
      invalidate()
      if on && failed() { release() }
   }
   changed
}

fn failed() bool { _attempted && (!_pipe || !_buffer || !_pc || !_scratch || _history_color < 0 ||
      int(_depth_slots[0]) < 0 || int(_depth_slots[1]) < 0) }

fn _drop_texture(int slot) {
   if slot >= 0 {
      tex.set_texture_protected(slot,false)
      tex.destroy_texture(slot)
   }
}

fn release() {
   if _device && _device == vks._device {
      _ = vk.device_wait_idle(_device)
      if _pipe { vk.destroy_pipeline(_device,_pipe,0) }
      if _buffer { vk.destroy_buffer(_device,_buffer,0) }
      if _memory { vk.free_memory(_device,_memory,0) }
      _drop_texture(_history_color)
      _drop_texture(int(_depth_slots[0]))
      _drop_texture(int(_depth_slots[1]))
   }
   if _scratch { free(_scratch) }
   if _pc { free(_pc) }
   _device=0 _pass=0 _pipe=0 _buffer=0 _memory=0 _scratch=0 _pc=0
   _w=0 _h=0 _color_format=0 _history_color=-1 _depth_slots=[-1,-1]
   _next_depth=0 _attempted=false
   invalidate()
}

fn _format_supported(int format, int required) bool {
   def p = zalloc(12)
   if !p { return false }
   vk.get_physical_device_format_properties(vks._physical_device,format,p)
   def ok = (load32(p,4)&required)==required
   free(p)
   ok
}

fn _new_texture(int format, int filter) int {
   def id = tex.create_texture_ex(_w,_h,0,format,filter,33071,33071,false)
   if id < 0 { return -1 }
   if id >= 1024 || !tex.bindless_sync_texture_slot(id) {
      tex.destroy_texture(id)
      return -1
   }
   tex.set_texture_protected(id,true)
   id
}

fn _ensure() bool {
   def int w = int(vks._swapchain_extent_w)
   def int h = int(vks._swapchain_extent_h)
   def int format = renderer.temporal_color_format()
   if _device != vks._device || _pass != vks._render_pass || _w != w || _h != h || _color_format != format {
      release()
      _device=vks._device _pass=vks._render_pass _w=w _h=h _color_format=format
   }
   if _attempted { return !failed() }
   _attempted=true
   if !_device || !_pass || w <= 0 || h <= 0 || w*h > 33554432 { return false }
   ;; R32_SFLOAT uses nearest sampling. History color must support linear.
   if !_format_supported(100,0x8001) || !_format_supported(format,0x9001) { return false }
   _scratch=zalloc(160)
   _pc=zalloc(148)
   if !_scratch || !_pc { return false }
   def storage=buffers.create_gpu_storage_buffer(0,w*h*4,3)
   if !is_dict(storage) { return false }
   _buffer=storage.get("handle",0)
   _memory=storage.get("memory",0)
   if !_buffer || !_memory { return false }
   _history_color=_new_texture(format,1)
   _depth_slots=[_new_texture(100,0),_new_texture(100,0)]
   if _history_color<0 || int(_depth_slots[0])<0 || int(_depth_slots[1])<0 { return false }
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

fn _halton(int index,int base) f64 {
   mut int n=index
   mut f64 result=0.0
   mut f64 factor=1.0
   while n>0 {
      factor/=float(base)
      result+=factor*float(n%base)
      n=int(n/base)
   }
   result
}

;; mat4_mul keeps 32-bit floats. Through an inverse with a few millimetres of
;; near plane that loses more depth than anything past ten metres has, and
;; its history was thrown away. Reprojection multiplies in full precision.
fn _join(list a,list b) list {
   def out=mat.mat4_identity()
   for c in range(4) {
      def int k=2+4*c
      def f64 x=float(b[k]),y=float(b[k+1]),z=float(b[k+2]),w=float(b[k+3])
      for r in range(4) {
         out[k+r]=float(a[2+r])*x+float(a[6+r])*y+float(a[10+r])*z+float(a[14+r])*w
      }
   }
   out
}

fn _camera_cut(list reproj) bool {
   ;; A large projection discontinuity invalidates all history. Smaller
   ;; moves are deliberately *not* resets; the shader reprojects them.
   for z in [0.5,0.99] {
      def p=mat.mat4_mul_vec4(reproj,[0.0,0.0,z,1.0])
      def f64 w=float(p[3])
      if w>0.000001 && abs(float(p[0])/w)<0.75 && abs(float(p[1])/w)<0.75 &&
      float(p[2])/w>=0.0 && float(p[2])/w<=1.0 { return false }
   }
   true
}

fn _same_camera(list a,list b) bool {
   if a.len!=18 || b.len!=18 { return false }
   for i in range(2,18) {
      def f64 x=float(a[i]), y=float(b[i])
      if abs(x-y)>0.00000001*max(1.0,abs(x)) { return false }
   }
   true
}

fn _begin_impl(list vp,str key,int rev,bool allow_history) list {
   if _prepared { invalidate() }
   if !enabled() || !allow_history || !vks.frame_open() || !_ensure() {
      invalidate()
      return vp
   }
   _color_reprojection=_valid ? _join(_previous_base,mat.mat4_inverse(vp)) : mat.mat4_identity()
   if _valid && (_key!=key || _rev!=rev || _camera_cut(_color_reprojection)) { invalidate() }
   _static_view=_valid && _same_camera(_previous_base,vp)
   ;; First frame after invalidation is an unjittered seed. Subsequent
   ;; frames walk a sixteen-sample Halton sequence around the pixel center.
   def jitter=mat.mat4_identity()
   ;; Let a stationary camera settle after one complete sample cycle.
   ;; Dynamic objects still use motion rejection in begin_live.
   _rest_frames=_static_view ? min(24,_rest_frames+1) : 0
   if _valid {
      def f64 spread=min(1.0,float(24-_rest_frames)/8.0)
      def i=1+(_sample%16)
      jitter[14]=spread*2.0*(_halton(i,2)-0.5)/float(_w)
      jitter[15]=spread*2.0*(_halton(i,3)-0.5)/float(_h)
   }
   _current_base=mat.mat4_mul(mat.mat4_identity(),vp)
   _current_vp=mat.mat4_mul(jitter,vp)
   _reprojection=_valid ? _join(_previous_vp,mat.mat4_inverse(_current_vp)) : mat.mat4_identity()
   _key=key
   _rev=rev
   _prepared=true
   _current_vp
}

fn begin(list vp,str key="",bool allow_history=true) list {
   "Prepare history and return a subpixel jittered VP; returns the original VP on fallback."
   _begin_impl(vp,key,0,allow_history)
}

fn begin_live(list vp,int key) list {
   "The form for a scene that moves by itself: the camera may rest, things still move."
   def out=_begin_impl(vp,"",key,true)
   _static_view=false
   out
}

fn begin_rev(list vp,int key,bool allow_history=true) list {
   "Allocation-free revision form of begin for callers that cache invalidation state."
   _begin_impl(vp,"",key,allow_history)
}

fn apply() bool {
   "Resolve and save scene history before gizmos and GUI. False selects the FXAA fallback."
   if !_prepared || !enabled() || !vks.frame_open() { invalidate() return false }
   _prepared=false
   def depth=int(_depth_slots[_next_depth])
   if !renderer.capture_temporal_scene(depth,_buffer,_scratch) {
      invalidate()
      return false
   }
   def int current=renderer.scene_color_capture_texture_id()
   if current<0 || current>=1024 {
      renderer.clear_scene_color_capture()
      invalidate()
      return false
   }
   def reused=_valid
   if reused {
      gfx.store_mat4_cm(_pc,_reprojection)
      gfx.store_mat4_cm(_pc+64,_color_reprojection)
      store32(_pc,current,128)
      store32(_pc,depth,132)
      store32(_pc,_history_color,136)
      store32(_pc,int(_depth_slots[1-_next_depth]),140)
      store32(_pc,(_static_view ? 1 : 0) | (common.reverse_depth() ? 2 : 0) | (_balance<<2) | (_sharp<<8),144)
      if !gfx.draw_shader_rect(0.0,0.0,float(_w),float(_h),_pipe,_pc,148,64) {
         renderer.clear_scene_color_capture()
         invalidate()
         return false
      }
   }
   renderer.clear_scene_color_capture()
   if !renderer.capture_temporal_history(_history_color) {
      invalidate()
      return false
   }
   _previous_vp=_current_vp
   _previous_base=_current_base
   _next_depth=1-_next_depth
   _valid=true
   if reused { _sample+=1 }
   if profile.env_truthy_cached("NY_UI_TAA_TRACE") {
      print("[taa] "+(reused ? "resolve" : "seed")+" "+to_str(_w)+"x"+to_str(_h)+" sample="+to_str(_sample))
   }
   true
}
