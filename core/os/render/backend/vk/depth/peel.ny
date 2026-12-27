;; Bounded scene transparency capture: one straight-RGBA image per layer,
;; a background image, the nearest D32 and two alternating D32 snapshots.
;; The depth snapshots are R32_SFLOAT color textures populated by the
;; renderer's existing transfer path; no depth quantization or CPU readback.
module core.os.render.backend.vk.depth.peel(prepare,release,color_slot,depth_slot,buffer,scratch,composite_pipe,composite_params)
use core
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.state (_peel_draw_word,_peel_flip_pipeline)
use core.os.render.backend.vk.texture as tex
use core.os.render.backend.vk.buffers as buffers
use core.os.render.backend.vk.pipeline as pipes
use core.os.render.backend.vk.vulkan as vk

mut ?handle _peel_device=0
mut ?handle _peel_pass=0
mut ?handle _peel_pipe=0
mut ?handle _peel_buffer=0
mut ?handle _peel_memory=0
mut ?ptr _peel_scratch=0
mut ?ptr _peel_pc=0
mut int _peel_w=0
mut int _peel_h=0
mut int _peel_format=0
mut int _peel_layers=0
mut list _peel_colors=[]
mut list _peel_depths=[]

;; The UV attributes already emitted by draw_shader_rect span the viewport.
def _vertex="""#version 450
layout(location=1) in vec2 uv;
void main(){gl_Position=vec4(uv.x*2.0-1.0,1.0-uv.y*2.0,0.0,1.0);}
"""
def _fragment="""#version 450
#extension GL_EXT_nonuniform_qualifier : require
layout(set=0,binding=0) uniform sampler2D texSamplers[1024];
layout(push_constant) uniform Params {
    layout(offset=64) uvec4 info; // background slot, nearest depth, layer count, reversed
    layout(offset=80) uvec4 layers0;
    layout(offset=96) uvec4 layers1;
} pc;
layout(location=0) out vec4 outColor;
vec4 sampleSlot(uint slot,ivec2 p){return texelFetch(texSamplers[nonuniformEXT(slot)],p,0);}
void main(){
    ivec2 pixel=ivec2(gl_FragCoord.xy);
    // Begin with the opaque sky/grid/background. Each extracted layer is
    // straight RGBA; source-over from back to front gives the material alpha
    // exactly once and leaves uncovered pixels unchanged.
    vec3 rgb=sampleSlot(pc.info.x,pixel).rgb;
    for(int i=int(pc.info.z)-1;i>=0;--i){
        uint slot=i<4?pc.layers0[i]:pc.layers1[i-4];
        vec4 layer=sampleSlot(slot,pixel);
        rgb=mix(rgb,layer.rgb,layer.a);
    }
    outColor=vec4(rgb,1.0);
    // Restore the nearest visible scene depth for any later editor geometry.
    gl_FragDepth=pc.info.z==0u?(pc.info.w!=0u?0.0:1.0):sampleSlot(pc.info.y,pixel).r;
}
"""

fn _drop_texture(int id) {
   if id>=0 { tex.set_texture_protected(id,false) tex.destroy_texture(id) }
}

fn release() {
   if _peel_device && _peel_device==vks._device {
      _=vk.device_wait_idle(_peel_device)
      if _peel_pipe { vk.destroy_pipeline(_peel_device,_peel_pipe,0) }
      if _peel_flip_pipeline { vk.destroy_pipeline(_peel_device,_peel_flip_pipeline,0) }
      if _peel_buffer { vk.destroy_buffer(_peel_device,_peel_buffer,0) }
      if _peel_memory { vk.free_memory(_peel_device,_peel_memory,0) }
      for id in _peel_colors { _drop_texture(int(id)) }
      for id in _peel_depths { _drop_texture(int(id)) }
   }
   if _peel_scratch { free(_peel_scratch) }
   if _peel_pc { free(_peel_pc) }
   _peel_device=0 _peel_pass=0 _peel_pipe=0 _peel_buffer=0 _peel_memory=0 _peel_scratch=0 _peel_pc=0
   _peel_w=0 _peel_h=0 _peel_format=0 _peel_layers=0 _peel_colors=[] _peel_depths=[]
   _peel_draw_word=0
   _peel_flip_pipeline=0
}

fn _format_supported(int format,int required) bool {
   def p=zalloc(12)
   if !p { return false }
   vk.get_physical_device_format_properties(vks._physical_device,format,p)
   def ok=(load32(p,4)&required)==required
   free(p)
   ok
}

fn _texture(int format) int {
   def id=tex.create_texture_ex(_peel_w,_peel_h,0,format,0,33071,33071,false)
   if id<0 { return -1 }
   if id>=1024 || !tex.bindless_sync_texture_slot(id) { tex.destroy_texture(id) return -1 }
   tex.set_texture_protected(id,true)
   id
}

fn prepare(int w,int h,int format,int layers) bool {
   if layers<2 || layers>8 || w<=0 || h<=0 || w*h>33554432 { return false }
   if _peel_device==vks._device && _peel_pass==vks._render_pass && _peel_w==w && _peel_h==h && _peel_format==format && _peel_layers==layers && _peel_pipe { return true }
   release()
   _peel_device=vks._device _peel_pass=vks._render_pass _peel_w=w _peel_h=h _peel_format=format _peel_layers=layers
   if !_peel_device || !_peel_pass || !_format_supported(100,0x8001) || !_format_supported(format,0x8001) { release() return false }
   _peel_scratch=zalloc(160)
   _peel_pc=zalloc(48)
   if !_peel_scratch || !_peel_pc { release() return false }
   def storage=buffers.create_gpu_storage_buffer(0,w*h*4,3)
   if !is_dict(storage) { release() return false }
   _peel_buffer=storage.get("handle",0) _peel_memory=storage.get("memory",0)
   if !_peel_buffer || !_peel_memory { release() return false }
   for i in range(layers+1) {
      def id=_texture(format)
      if id<0 { release() return false }
      _peel_colors=_peel_colors.append(id)
   }
   for i in range(3) {
      def id=_texture(100)
      if id<0 { release() return false }
      _peel_depths=_peel_depths.append(id)
   }
   _peel_flip_pipeline=pipes.create_peel_flip_pipeline()
   if !_peel_flip_pipeline { release() return false }
   def vs=pipes.create_shader_module_from_source(_vertex,"vert")
   def fs=pipes.create_shader_module_from_source(_fragment,"frag")
   if vs && fs { _peel_pipe=pipes.create_pipeline(vs,fs,3,1,1,0) }
   if vs { vk.destroy_shader_module(_peel_device,vs,0) }
   if fs { vk.destroy_shader_module(_peel_device,fs,0) }
   if !_peel_pipe { release() return false }
   true
}

fn color_slot(int layer) int { int(_peel_colors.get(layer+1,-1)) }

fn depth_slot(int layer) int { int(_peel_depths.get(layer==0 ? 0 : 1+((layer-1)%2),-1)) }

fn buffer() ?handle { _peel_buffer }

fn scratch() ?ptr { _peel_scratch }

fn composite_pipe() ?handle { _peel_pipe }

fn composite_params(int count,bool reverse) ?ptr {
   store32(_peel_pc,color_slot(-1),0)
   store32(_peel_pc,depth_slot(0),4)
   store32(_peel_pc,count,8)
   store32(_peel_pc,reverse ? 1 : 0,12)
   for i in range(8) { store32(_peel_pc,i<count ? color_slot(i) : color_slot(-1),16+i*4) }
   _peel_pc
}
