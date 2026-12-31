;; Optional spatial antialiasing of the completed Vulkan scene, before UI.
module core.os.render.backend.vk.effects.fxaa(quality,set_quality,requested, set_enabled, supported, enabled, failed, apply, release)
use core
use core.os.render as gfx
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.renderer as renderer
use core.os.render.backend.vk.vulkan as vulkan

;; The explicit override is useful to callers and tests; otherwise opt in
;; through the environment. Other renderers continue the normal scene path.
mut int _override = -1

;; Smooth thin high-contrast detail without a history buffer or camera jitter.
mut int _quality=2

fn quality() int { _quality }

fn set_quality(int n) bool {
   if n<0 || n>2 || n==_quality { return false }
   _quality=n
   true
}

fn requested() bool { _override >= 0 ? _override == 1 : profile.env_truthy_cached("NY_UI_FXAA") }

fn supported() bool { gfx.vk_available() && vks._cfg_msaa == 1 && !!vks._bindless_ds }

fn enabled() bool { requested() && supported() }
def _vertex = """#version 450
layout(location=1) in vec2 uv;
void main() {
    gl_Position = vec4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
}
"""

;; Directional FXAA: detect contrast in the diagonal neighborhood, choose
;; the local edge direction, and reject oversampling across unrelated edges.
;; Use explicit level zero and pixel centers: transmission capture also has
;; a mip chain, which must not introduce unintended blur here.
def _fragment = """#version 450
#extension GL_EXT_nonuniform_qualifier : require
layout(set=0, binding=0) uniform sampler2D texSamplers[1024];
layout(push_constant) uniform Params { layout(offset=64) uint slot; } pc;
layout(location=0) out vec4 outColor;
vec3 sampleScene(vec2 uv, vec2 texel) {
    return textureLod(texSamplers[nonuniformEXT(pc.slot & 1023u)],
        clamp(uv, 0.5 * texel, vec2(1.0) - 0.5 * texel), 0.0).rgb;
}
float luma(vec3 c) { return dot(c, vec3(0.299, 0.587, 0.114)); }
void main() {
    vec2 texel = 1.0 / vec2(textureSize(texSamplers[nonuniformEXT(pc.slot & 1023u)], 0));
    vec2 uv = gl_FragCoord.xy * texel;
    vec3 center = sampleScene(uv, texel);
    float m = luma(center);
    vec3 c_nw = sampleScene(uv + vec2(-1.0,-1.0)*texel, texel);
    float nw = luma(c_nw);
    vec3 c_ne = sampleScene(uv + vec2( 1.0,-1.0)*texel, texel);
    float ne = luma(c_ne);
    vec3 c_sw = sampleScene(uv + vec2(-1.0, 1.0)*texel, texel);
    float sw = luma(c_sw);
    vec3 c_se = sampleScene(uv + vec2( 1.0, 1.0)*texel, texel);
    float se = luma(c_se);
    float lo = min(m, min(min(nw, ne), min(sw, se)));
    float hi = max(m, max(max(nw, ne), max(sw, se)));
    // Low ten bits name the sampler. Upper bits select an edge profile.
    float profile=float(pc.slot >> 10u)-1.0;
    if (hi - lo < max(0.024, hi * 0.105)*(1.0-0.35*profile)) {
        outColor = vec4(center, 1.0);
        return;
    }
    vec2 dir = vec2(-((nw + ne) - (sw + se)), (nw + sw) - (ne + se));
    float reduce = max((nw + ne + sw + se) * (0.25 * 0.125), 1.0 / 128.0);
    dir = clamp(dir / (min(abs(dir.x), abs(dir.y)) + reduce), vec2(-8.0), vec2(8.0)) * texel;
    vec3 a = 0.5 * (sampleScene(uv - dir / 6.0, texel) + sampleScene(uv + dir / 6.0, texel));
    vec3 b = 0.5 * a + 0.25 * (sampleScene(uv - dir * 0.5, texel) + sampleScene(uv + dir * 0.5, texel));
    float lb = luma(b);
    // Opposing gradients cancel on subpixel highlights and thin lines.
    // Reuse the four taps only for extrema, leaving broad edges directional.
    vec3 ring = 0.25 * (c_nw + c_ne + c_sw + c_se);
    float impulse = smoothstep(0.55, 1.0, abs(luma(ring) - m) / (hi - lo));
    vec3 edge = (lb < lo || lb > hi) ? a : b;
    outColor = vec4(mix(edge, ring, (0.30+0.15*profile) * impulse), 1.0);
}
"""
mut ?handle _pipe = 0
mut ?handle _device = 0
mut ?handle _pass = 0
mut ptr _pc = 0
mut bool _attempted = false

fn set_enabled(bool on) bool {
   def changed = requested() != on
   _override = on ? 1 : 0
   if changed && on && !_pipe { _attempted = false }
   changed
}

fn failed() bool { _attempted && (!_pipe || !_pc) }

fn release() {
   if _pipe && _device && _device == vks._device {
      _ = vulkan.device_wait_idle(_device)
      vulkan.destroy_pipeline(_device, _pipe, 0)
   }
   if _pc { free(_pc) }
   _pipe = 0
   _device = 0
   _pass = 0
   _pc = 0
   _attempted = false
}

fn _ensure() bool {
   if _device != vks._device || _pass != vks._render_pass {
      release()
      _device = vks._device
      _pass = vks._render_pass
   }
   if _attempted { return !!_pipe && !!_pc }
   _attempted = true
   if !_device || !_pass { return false }
   def vs = gfx.compile_shader(_vertex, "vert")
   if !vs { return false }
   def fs = gfx.compile_shader(_fragment, "frag")
   if fs {
      ;; No depth test/write; output alpha one replaces the opaque scene.
      _pipe = gfx.create_pipeline(vs, fs, 3, 0, 0, 0)
      vulkan.destroy_shader_module(_device, fs, 0)
   }
   vulkan.destroy_shader_module(_device, vs, 0)
   if !_pipe { return false }
   _pc = malloc(4)
   !!_pc
}

fn apply(bool force=false) bool {
   "Filters the completed opaque scene once, before overlays. Failure leaves the existing scene intact."
   if !(requested() || force) || !supported() || !vks.frame_open() || !_ensure() { return false }
   if !renderer.capture_scene_color_resume_pass(true) { return false }
   def int tex = renderer.scene_color_capture_texture_id()
   if tex < 0 || tex >= 1024 {
      renderer.clear_scene_color_capture()
      return false
   }
   store32(_pc, tex | (_quality<<10), 0)
   def w = float(vks._swapchain_extent_w)
   def h = float(vks._swapchain_extent_h)
   def ok = gfx.draw_shader_rect(0.0, 0.0, w, h, _pipe, _pc, 4, 64)
   renderer.clear_scene_color_capture()
   if ok && profile.env_truthy_cached("NY_UI_FXAA_TRACE") {
      print("[fxaa] scene filtered " + to_str(int(w)) + "x" + to_str(int(h)))
   }
   ok
}
