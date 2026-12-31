;; Directional cascades: three full resolution tiles (the far one was a
;; quarter, and walls past the mid split cast stair-stepped edges). Store
;; actual linear depth and second moment in R32F row bands (no byte carries).
module core.os.render.backend.vk.lighting.shadows(prepare,record,texture_id,invalidate,release)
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
layout(set=0,binding=1,std430) buffer ShadowAtlas { float values[]; } atlas;
layout(push_constant) uniform Params { ivec4 sizes; ivec4 offsets; } pc;
float readDepth(ivec2 p) {
    vec3 rgb=round(texelFetch(sourceDepth,clamp(p,ivec2(0),pc.sizes.xy-1),0).rgb*255.0);
    return dot(rgb,vec3(65536.0,256.0,1.0))/16777215.0;
}
void main() {
    ivec2 p=ivec2(gl_GlobalInvocationID.xy);
    if(p.x>=pc.sizes.x||p.y>=pc.sizes.w) return;
    vec2 moment=vec2(1.0);
    if(p.x<pc.sizes.z) {
        ivec2 q=min(p*pc.offsets.z+pc.offsets.z/2,pc.sizes.xy-1);
        if(pc.offsets.w==0) {
            // Close one-texel cracks: a texel farther than both of its
            // opposite neighbours on any axis takes the farther of the two.
            // Separately built faces of a box left such cracks along its
            // edges, drawn as dashed light lines across its floor shadow.
            float z=readDepth(q);
            float fill=min(max(readDepth(q-ivec2(1,0)),readDepth(q+ivec2(1,0))),
                           max(readDepth(q-ivec2(0,1)),readDepth(q+ivec2(0,1))));
            // At a tile border a clamped diagonal turns into an axial
            // sample. That pair no longer straddles the receiver.
            if(all(greaterThan(q,ivec2(0))) && all(lessThan(q,pc.sizes.xy-1))) {
                fill=min(fill,min(max(readDepth(q-ivec2(1,1)),readDepth(q+ivec2(1,1))),
                                  max(readDepth(q+ivec2(-1,1)),readDepth(q+ivec2(1,-1)))));
            }
            z=min(z,fill); moment=vec2(z,z*z);
        } else {
            moment=vec2(0.0); float sum=0.0;
            // Tent filter the first AND second depth moments independently.
            for(int y=-2;y<=2;y++) for(int x=-2;x<=2;x++) {
                float z=readDepth(q+ivec2(x,y)*pc.offsets.z);
                float weight=float((3-abs(x))*(3-abs(y)));
                moment+=weight*vec2(z,z*z); sum+=weight;
            }
            moment/=sum;
        }
    }
    atlas.values[p.x+(p.y+pc.offsets.x)*pc.sizes.x]=moment.x;
    // Only the variance method allocates and reads the second half.
    if(pc.offsets.w!=0) atlas.values[p.x+(p.y+pc.offsets.x+pc.offsets.y)*pc.sizes.x]=moment.y;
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
mut int _mask=0
mut int _dirty_mask=0
mut bool _last_variance=false
mut bool _moments=true
mut bool _ready=false
mut bool _attempted=false

fn texture_id() int { _ready ? _slot : -1 }

fn invalidate() { _ready=false _mask=0 _dirty_mask=0 }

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
   _w=0 _h=0 _pitch=0 _atlas_h=0 _mask=0 _ready=false _attempted=false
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

fn prepare(int source,int w,int h,int cascade,bool keep_cached=false,bool moments=true) bool {
   "Allocate once per extent/source; no per-frame descriptor writes or CPU readback."
   if cascade==0 && !keep_cached { invalidate() }
   if !vks._device || !vks._bindless_ds || w<2 || h<2 || w>4096 || h>4096 { return false }
   def src=vks._textures.get(source,0)
   if !is_dict(src) { return false }
   def view=src.get("view",0)
   def img=src.get("image",0)
   def sampler=src.get("sampler",0)
   if !view || !img || !sampler { return false }
   if _owner!=vks._device || _w!=w || _h!=h || _source_view!=view || _moments!=moments {
      release()
      _owner=vks._device _source_view=view _source_image=img _w=w _h=h _moments=moments
   }
   if _attempted { return !!_pipe && !!_set && !!_scratch && _slot>=0 && !!_buffer && !!_image }
   _attempted=true
   def props=zalloc(12)
   if !props { return false }
   get_physical_device_format_properties(vks._physical_device,100,props)
   def supported=(load32(props,4)&0x8001)==0x8001
   free(props)
   if !supported { return false }
   _pitch=w
   ;; All three cascades at full size, then their second moments.
   _atlas_h=(moments ? 6 : 3)*h
   def bytes=_pitch*_atlas_h*4
   ;; Bound the atlas allocation and the required staging initialization.
   if bytes<=0 || bytes>201326592 { return false }
   def storage=buffers.create_gpu_storage_buffer(0,bytes,1)
   if !is_dict(storage) { return false }
   _buffer=storage.get("handle",0)
   _memory=storage.get("memory",0)
   if !_buffer || !_memory { return false }
   _slot=tex.create_texture_ex(_pitch,_atlas_h,0,100,0,33071,33071,false)
   if _slot<0 || _slot>=1024 || !tex.bindless_sync_texture_slot(_slot) { return false }
   tex.set_texture_protected(_slot,true)
   _image=tex._texture_meta(_slot,"image",0)
   _scratch=zalloc(512)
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

fn record(any cb,int cascade,bool variance,int flush_override=-1) bool {
   if !cb || !_pipe || !_set || !_scratch || !_buffer || !_image || !_source_image || cascade<0 || cascade>2 || (variance && !_moments) { return false }
   if variance!=_last_variance { _mask=0 _dirty_mask=0 _ready=false _last_variance=variance }
   def bar=_scratch
   def region=_scratch+96
   def pc=_scratch+448
   VkImageMemoryBarrierColor(bar,_source_image,0x1000,0x20,5,5)
   cmd_pipeline_barrier(cb,0x1000,0x800,0,0,0,0,0,1,bar)
   _memory_barrier(cb,0x1000|0x800,0x800,0x800|0x40,0x40)
   cmd_bind_pipeline(cb,1,_pipe)
   store64_h(pc,_set,0)
   cmd_bind_descriptor_sets(cb,1,_layout,0,1,pc,0,0)
   def step=1
   def dw=int((_w+step-1)/step), dh=int((_h+step-1)/step)
   def row=cascade==0 ? 0 : cascade==1 ? _h : 2*_h
   store32(pc,_w,0) store32(pc,_h,4) store32(pc,dw,8) store32(pc,dh,12)
   store32(pc,row,16) store32(pc,int(_atlas_h/2),20) store32(pc,step,24) store32(pc,variance ? 1 : 0,28)
   cmd_push_constants(cb,_layout,32,0,32,pc)
   cmd_dispatch(cb,int((_w+7)/8),int((dh+7)/8),1)
   _mask=_mask|(1<<cascade)
   _dirty_mask=_dirty_mask|(1<<cascade)
   def bool do_flush=flush_override<0 ? cascade==2 : flush_override!=0
   if !do_flush { return true }
   if _mask!=7 { return false }
   _memory_barrier(cb,0x800,0x1000,0x40,0x800)
   VkImageMemoryBarrierColor(bar,_image,0x20,0x1000,_ready ? 5 : 0,7)
   cmd_pipeline_barrier(cb,0x80,0x1000,0,0,0,0,0,1,bar)
   if _dirty_mask==7 || !_ready {
      memset(region,0,56)
      store32(region,1,16) store32(region,1,28)
      store32(region,_pitch,44) store32(region,_atlas_h,48) store32(region,1,52)
      cmd_copy_buffer_to_image(cb,_buffer,_image,7,1,region)
   } else {
      def int plane_h=int(_atlas_h/2)
      mut int rcnt=0
      mut int ci=0
      while ci<3 {
         if (_dirty_mask&(1<<ci))!=0 {
            def int cstep=1
            def int cdh=int((_h+cstep-1)/cstep)
            def int crow=ci==0 ? 0 : ci==1 ? _h : 2*_h
            def ptr r0=region+rcnt*56
            memset(r0,0,56)
            store64(r0,crow*_pitch*4,0)
            store32(r0,1,16) store32(r0,1,28) store32(r0,crow,36)
            store32(r0,_pitch,44) store32(r0,cdh,48) store32(r0,1,52)
            rcnt+=1
            if !_moments { ci+=1 continue }
            def ptr r1=region+rcnt*56
            memset(r1,0,56)
            store64(r1,(crow+plane_h)*_pitch*4,0)
            store32(r1,1,16) store32(r1,1,28) store32(r1,crow+plane_h,36)
            store32(r1,_pitch,44) store32(r1,cdh,48) store32(r1,1,52)
            rcnt+=1
         }
         ci+=1
      }
      if rcnt>0 { cmd_copy_buffer_to_image(cb,_buffer,_image,7,rcnt,region) }
   }
   _dirty_mask=0
   VkImageMemoryBarrierColor(bar,_image,0x1000,0x20,7,5)
   cmd_pipeline_barrier(cb,0x1000,0x80,0,0,0,0,0,1,bar)
   _ready=true
   if profile.env_truthy_cached("NY_UI_SHADOW_TRACE") { print("[shadow:atlas]",_w,_h,"atlas",_pitch,_atlas_h,"variance",variance) }
   true
}
