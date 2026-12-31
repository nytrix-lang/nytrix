;; Vulkan host of the look (viewer/effects/style.ny): one full-screen pass
;; over the antialiased scene, before gizmos and the HUD.
module core.os.render.backend.vk.effects.style(apply,liquid,failed,release)
use core
use core.os.render.backend.vk.compute.queues as timing
use core.os.render.viewer.graphics.effects.liquid as liquid_fx
use core.common as common
use core.os.render as gfx
use core.os.render.viewer.graphics.effects.style as look
use core.os.render.backend.vk.effects.veil as veil
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.renderer as renderer
use core.os.render.backend.vk.vulkan as vk
use core.os.render.backend.vk.texture as tex

def _vertex="""#version 450
layout(location=1) in vec2 uv;
void main(){ gl_Position=vec4(uv.x*2.-1.,1.-uv.y*2.,0.,1.); }
"""
mut ?handle _water=0
mut ?handle _pipe=0
mut ?handle _device=0
mut ?handle _pass=0
mut bool _attempted=false

fn failed() bool { _attempted && !_pipe }
mut int _fog= -1,_width=0,_height=0

fn _drop_fog() {
   if _fog>=0 {
      tex.set_texture_protected(_fog,false)
      tex.destroy_texture(_fog)
      _fog= -1
   }
}

fn _fog_slot(int w,int h) int {
   if _fog>=0 && w==_width && h==_height { return _fog }
   if _fog>=0 { _=vk.device_wait_idle(_device) _drop_fog() }
   _fog=tex.create_texture_ex(w,h,0,renderer.temporal_color_format(),1,33071,33071,false)
   if _fog<0 { return -1 }
   if _fog>=1024 || !tex.bindless_sync_texture_slot(_fog) { _drop_fog() return -1 }
   tex.set_texture_protected(_fog,true)
   _width=w _height=h
   _fog
}

fn release() {
   if (_pipe || _water) && _device && _device==vks._device {
      _=vk.device_wait_idle(_device)
      _drop_fog()
      if _pipe { vk.destroy_pipeline(_device,_pipe,0) }
      if _water { vk.destroy_pipeline(_device,_water,0) }
   }
   _fog= -1 _water=0 _pipe=0 _device=0 _pass=0 _attempted=false
}

fn _ensure(bool wet) bool {
   if _device!=vks._device || _pass!=vks._render_pass {
      release()
      _device=vks._device _pass=vks._render_pass
   }
   if wet { if _water { return true } }
   else { if _attempted { return !!_pipe } _attempted=true }
   if !_device || !_pass { return false }
   def str text=wet ? look.liquid_source(false) : look.source(false)
   if text.len==0 { return false }
   def vs=gfx.compile_shader(_vertex,"vert")
   if !vs { return false }
   def fs=gfx.compile_shader(text,"frag")
   if fs {
      def pipe=gfx.create_pipeline(vs,fs,3,0,0,0)
      if wet { _water=pipe } else { _pipe=pipe }
      vk.destroy_shader_module(_device,fs,0)
   }
   vk.destroy_shader_module(_device,vs,0)
   wet ? !!_water : !!_pipe
}

fn apply(ptr words) bool {
   if liquid_fx.pending.len>0 { _=liquid(words,liquid_fx.pending) }
   _pass_color(words,[])
}

fn liquid(ptr words,list params) bool {
   if params.len!=39 { return false }
   timing.graphics_mark(12)
   def bool ok=_pass_color(words,params)
   timing.graphics_mark(13)
   ok
}

fn _pass_color(ptr words,list params) bool {
   "Lay the look over the finished scene. `words` is the block of style.WORDS floats with room for the knobs behind it. False leaves the scene as it was."
   def bool wet=params.len>0
   if !gfx.vk_available() || vks._cfg_msaa!=1 || !vks._bindless_ds || !vks.frame_open() || !_ensure(wet) { return false }
   mut int depth= -1
   if wet || look.wants_depth() { depth=veil.depth() }
   if wet && depth<0 { return false }
   if depth<0 && !renderer.capture_scene_color_resume_pass(true) { return false }
   def int color=renderer.scene_color_capture_texture_id()
   if color<0 || color>=1024 { renderer.clear_scene_color_capture() return false }
   store32_f32(words,float(color),0)
   store32_f32(words,float(depth>=0 && depth<1024 ? depth : -1),4)
   store32_f32(words,common.reverse_depth() ? 0.0 : 1.0,60)
   if wet { for i in range(36) { store32_f32(words,float(params[i]),112+i*4) } }
   else { look.write_knobs(words+4*look.WORDS) }
   def f64 w=float(vks._swapchain_extent_w),h=float(vks._swapchain_extent_h)
   store32_f32(words,w,40) store32_f32(words,h,44)
   ;; The whole push block belongs to this pass; the caller sets the view
   ;; again afterwards, which rebuilds the matrix at its head.
   def int sx=load32(words,24),sy=load32(words,28),ahead=load32(words,32),view=load32(words,36)
   if wet {
      ;; Reuse projected sun + view words only during the liquid draws.
      for i in range(3) { store32_f32(words,float(params[36+i]),24+4*i) }
      mut int fog= -1
      def int flags=int(params[8])
      if (flags&3)==2 && flags<16 && (flags&12)!=0 {
         def int slot=_fog_slot(int(w),int(h))
         if slot>=0 {
            ;; Rasterize one ray per 2x2 pixels in the upper left quadrant.
            ;; The original colour/depth capture remains bound for the full
            ;; resolve, including pixels outside this camera's viewport.
            store32_f32(words,-2.0,36)
            if gfx.draw_shader_rect(0.0,0.0,w,h,_water,words,256,0) && renderer.capture_temporal_history(slot) { fog=slot }
         }
      }
      store32_f32(words,float(fog),36)
   }
   def bool ok=gfx.draw_shader_rect(0.0,0.0,w,h,wet ? _water : _pipe,words,wet ? 256 : 4*(look.WORDS+look.words()),0)
   if wet { store32(words,sx,24) store32(words,sy,28) store32(words,ahead,32) store32(words,view,36) }
   renderer.clear_scene_color_capture()
   ok
}
