;; Conservative min-depth hierarchy for screen-space rays. The view prepass
;; stores clip-W/(1+clip-W) in two bytes; reduce the decoded scalar, never
;; the packed color mip chain. A compact R32F atlas contains ceil-divided
;; levels, including the last row/column of odd viewport sizes.
module core.os.render.backend.vk.depth.hiz(prepare,record,texture_id,invalidate,release)
use core
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.texture as tex
use core.os.render.backend.vk.buffers as buffers
use core.os.render.backend.vk.pipeline as pipeline
use core.os.render.viewer.base.diagnostics.dump as profile

def _shader="""#version 450
layout(local_size_x=8,local_size_y=8) in;
layout(set=0,binding=0) uniform sampler2D sourceDepth;
layout(set=0,binding=1,std430) buffer DepthAtlas { float values[]; } atlas;
layout(push_constant) uniform Params { ivec4 sizes; ivec4 offsets; } pc;
float readDepth(ivec2 p) {
    p=min(p,pc.sizes.xy-1);
    if(pc.offsets.x<0) {
        vec2 rg=round(texelFetch(sourceDepth,p,0).rg*255.0);
        return dot(rg,vec2(256.0,1.0))/65535.0;
    }
    return atlas.values[p.x+(p.y+pc.offsets.x)*pc.offsets.z];
}
void main() {
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    if(p.x>=pc.offsets.z||p.y>=pc.sizes.w) return;
    float z=1.0;
    if(p.x<pc.sizes.z) {
        ivec2 q=p*2;
        z=min(min(readDepth(q),readDepth(q+ivec2(1,0))),
              min(readDepth(q+ivec2(0,1)),readDepth(q+ivec2(1,1))));
    }
    atlas.values[p.x+(p.y+pc.offsets.y)*pc.offsets.z]=z;
}
"""
mut ?handle _owner=0
mut ?handle _source_view=0
mut ?handle _source_image=0
mut ?handle _dsl=0
mut ?handle _layout=0
mut ?handle _pipe=0
mut ?handle _pool=0
mut ?handle _set=0
mut ?handle _buffer=0
mut ?handle _memory=0
mut ?handle _image=0
mut ptr _scratch=0
mut int _slot=-1
mut int _w=0
mut int _h=0
mut int _pitch=0
mut int _atlas_h=0
mut int _levels=0
mut bool _ready=false
mut bool _attempted=false

fn texture_id() int { _ready ? _slot : -1 }

fn invalidate() { _ready=false }

fn release() {
   if _owner && _owner==vks._device {
      _=device_wait_idle(_owner)
      if _pipe { destroy_pipeline(_owner,_pipe,0) }
      if _pool { destroy_descriptor_pool(_owner,_pool,0) }
      if _layout { destroy_pipeline_layout(_owner,_layout,0) }
      if _dsl { destroy_descriptor_set_layout(_owner,_dsl,0) }
      if _buffer { destroy_buffer(_owner,_buffer,0) }
      if _memory { free_memory(_owner,_memory,0) }
      if _slot>=0 { tex.set_texture_protected(_slot,false) tex.destroy_texture(_slot) }
   }
   if _scratch { free(_scratch) }
   _owner=0 _source_view=0 _source_image=0 _dsl=0 _layout=0 _pipe=0 _pool=0 _set=0
   _buffer=0 _memory=0 _image=0 _scratch=0 _slot=-1
   _w=0 _h=0 _pitch=0 _atlas_h=0 _levels=0 _ready=false _attempted=false
}

fn _init_pipeline(handle source_sampler,int bytes) bool {
   def p=zalloc(256)
   if !p { return false }
   defer { free(p) }
   def a=VkDescriptorSetLayoutBinding(0,1,1,32,0)
   def b=VkDescriptorSetLayoutBinding(1,7,1,32,0)
   memcpy(p,a,24) memcpy(p+24,b,24)
   free(a,b)
   def ci=VkDescriptorSetLayoutCreateInfo(2,p)
   def created=create_descriptor_set_layout(_owner,ci,0,p+48)
   free(ci)
   if created!=0 { return false }
   _dsl=load64_h(p,48)
   store64_h(p,_dsl,0)
   store32(p,32,8) store32(p,0,12) store32(p,32,16)
   def li=VkPipelineLayoutCreateInfo(1,p,1,p+8)
   def layout_result=create_pipeline_layout(_owner,li,0,p+48)
   free(li)
   if layout_result!=0 { return false }
   _layout=load64_h(p,48)
   def shader=pipeline.create_shader_module_from_source(_shader,"comp")
   if !shader { return false }
   memset(p,0,256)
   strcpy(p+128,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,p+128)
   store32(p,29,0)
   memcpy(p+24,stage,48)
   free(stage)
   store64_h(p,_layout,72)
   store32(p,-1,88)
   def pipe_result=create_compute_pipelines(_owner,0,1,p,0,p+136)
   destroy_shader_module(_owner,shader,0)
   if pipe_result!=0 { return false }
   _pipe=load64_h(p,136)
   memset(p,0,256)
   store32(p,33,0) store32(p,1,20) store32(p,2,24)
   store64_h(p,p+40,32)
   store32(p,1,40) store32(p,1,44)
   store32(p,7,48) store32(p,1,52)
   if create_descriptor_pool(_owner,p,0,p+56)!=0 { return false }
   _pool=load64_h(p,56)
   memset(p,0,256)
   store32(p,34,0) store64_h(p,_pool,16) store32(p,1,24)
   store64_h(p,p+40,32) store64_h(p,_dsl,40)
   if allocate_descriptor_sets(_owner,p,p+48)!=0 { return false }
   _set=load64_h(p,48)
   memset(p,0,256)
   store32(p,35,0) store64_h(p,_set,16) store32(p,1,32)
   store32(p,1,36) store64_h(p,p+128,40)
   store64_h(p,source_sampler,128) store64_h(p,_source_view,136) store32(p,5,144)
   store32(p,35,64) store64_h(p,_set,80) store32(p,1,88)
   store32(p,1,96) store32(p,7,100) store64_h(p,p+152,112)
   store64_h(p,_buffer,152) store64_h(p,bytes,168)
   update_descriptor_sets(_owner,2,p,0,0)
   true
}

fn prepare(int source,int w,int h) bool {
   "Allocate once per extent/source; no per-frame descriptor writes or CPU readback."
   _ready=false
   if !vks._device || !vks._bindless_ds || w<2 || h<2 || w>8192 || h>8192 { return false }
   def src=vks._textures.get(source,0)
   if !is_dict(src) { return false }
   def view=src.get("view",0)
   def img=src.get("image",0)
   def sampler=src.get("sampler",0)
   if !view || !img || !sampler { return false }
   if _owner!=vks._device || _w!=w || _h!=h || _source_view!=view {
      release()
      _owner=vks._device _source_view=view _source_image=img _w=w _h=h
   }
   if _attempted { return !!_pipe && !!_set && !!_scratch && _slot>=0 && !!_buffer && !!_image }
   _attempted=true
   def props=zalloc(12)
   if !props { return false }
   get_physical_device_format_properties(vks._physical_device,100,props)
   def supported=(load32(props,4)&0x8001)==0x8001
   free(props)
   if !supported { return false }
   _pitch=int((w+1)/2)
   mut int sw=w, sh=h
   while sw>1 || sh>1 {
      sw=int((sw+1)/2) sh=int((sh+1)/2)
      _atlas_h+=sh _levels+=1
   }
   def bytes=_pitch*_atlas_h*4
   ;; Bound the atlas allocation and the required staging initialization.
   if bytes<=0 || bytes>67108864 { return false }
   def storage=buffers.create_gpu_storage_buffer(0,bytes,1)
   if !is_dict(storage) { return false }
   _buffer=storage.get("handle",0)
   _memory=storage.get("memory",0)
   if !_buffer || !_memory { return false }
   _slot=tex.create_texture_ex(_pitch,_atlas_h,0,100,0,33071,33071,false)
   if _slot<0 || _slot>=1024 || !tex.bindless_sync_texture_slot(_slot) { return false }
   tex.set_texture_protected(_slot,true)
   _image=tex._texture_meta(_slot,"image",0)
   _scratch=zalloc(192)
   if !_image || !_scratch { return false }
   _init_pipeline(sampler,bytes)
}

fn _memory_barrier(any cb,int src_stage,int dst_stage,int src_access,int dst_access) {
   def mb=_scratch+72
   memset(mb,0,24)
   store32(mb,46,0)
   store32(mb,src_access,16)
   store32(mb,dst_access,20)
   cmd_pipeline_barrier(cb,src_stage,dst_stage,0,1,mb,0,0,0,0)
}

fn record(any cb) bool {
   "Record reductions and atlas upload into the current graphics command buffer, outside the render pass."
   if !cb || !_pipe || !_set || !_scratch || !_buffer || !_image || !_source_image { return false }
   def bar=_scratch
   def region=_scratch+96
   def pc=_scratch+152
   ;; The color capture's final transition targets fragment reads. Also make
   ;; its level zero transfer writes visible to this compute sampler.
   VkImageMemoryBarrierColor(bar,_source_image,0x1000,0x20,5,5)
   cmd_pipeline_barrier(cb,0x1000,0x800,0,0,0,0,0,1,bar)
   ;; Queue-ordered reuse of the single scratch buffer, including last
   ;; frame's transfer read. No fence wait in the per-frame path.
   _memory_barrier(cb,0x1000,0x800,0x800,0x40)
   cmd_bind_pipeline(cb,1,_pipe)
   store64_h(pc,_set,0)
   cmd_bind_descriptor_sets(cb,1,_layout,0,1,pc,0,0)
   mut int sw=_w, sh=_h, src_y=-1, dst_y=0
   while sw>1 || sh>1 {
      def int dw=int((sw+1)/2), dh=int((sh+1)/2)
      store32(pc,sw,0) store32(pc,sh,4) store32(pc,dw,8) store32(pc,dh,12)
      store32(pc,src_y,16) store32(pc,dst_y,20) store32(pc,_pitch,24) store32(pc,0,28)
      cmd_push_constants(cb,_layout,32,0,32,pc)
      cmd_dispatch(cb,int((dw+7)/8),int((dh+7)/8),1)
      _memory_barrier(cb,0x800,0x800,0x40,0x60)
      src_y=dst_y dst_y+=dh sw=dw sh=dh
   }
   _memory_barrier(cb,0x800,0x1000,0x40,0x800)
   VkImageMemoryBarrierColor(bar,_image,0x20,0x1000,5,7)
   cmd_pipeline_barrier(cb,0x80,0x1000,0,0,0,0,0,1,bar)
   memset(region,0,56)
   store32(region,1,16) store32(region,1,28)
   store32(region,_pitch,44) store32(region,_atlas_h,48) store32(region,1,52)
   cmd_copy_buffer_to_image(cb,_buffer,_image,7,1,region)
   VkImageMemoryBarrierColor(bar,_image,0x1000,0x20,7,5)
   cmd_pipeline_barrier(cb,0x1000,0x80,0,0,0,0,0,1,bar)
   _ready=true
   if profile.env_truthy_cached("NY_UI_SSR_TRACE") {
      print("[ssr:hiz] reduced",_w,_h,"levels",_levels,"atlas",_pitch,_atlas_h)
   }
   true
}
