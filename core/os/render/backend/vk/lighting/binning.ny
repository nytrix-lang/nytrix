;; Optional Vulkan compute binning of the append-only SceneBlock. A coherent
;; staging buffer isolates the dispatch from all in-flight frame UBO ranges.
;; Dispatch once when the packed light set changes, then reuse the masks.
module core.os.render.backend.vk.lighting.binning(bin, release, dispatches)
use core
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.buffers as buffers
use core.os.render.backend.vk.pipeline (create_shader_module_from_source)

def int SIZE=14800
def int CELLS=6608
mut ptr _ctx=0
mut int _dispatches=0

fn dispatches() int { _dispatches }

fn _shader() str {
   """#version 450
layout(local_size_x=64) in;
layout(std430,binding=0) buffer Block {
    vec4 pos[8], col[8], dir[8];
    vec4 sceneTail[25];
    uvec4 info;
    vec4 lo, hi;
    uvec4 globalMask;
    vec4 extra[360];
    uvec4 cells[512];
} data;
void main(){
    uint idx=gl_GlobalInvocationID.x;
    if(idx>=512u) return;
    ivec3 cell=ivec3(int(idx%8u),int((idx/8u)%8u),int(idx/64u));
    uvec4 mask=uvec4(0u);
    vec3 width=data.hi.xyz-data.lo.xyz;
    for(uint i=0u;i<data.info.x;++i){
        uint word=i/32u, bit=1u<<(i%32u);
        if((data.globalMask[word]&bit)!=0u) continue;
        vec4 p=i<8u?data.pos[i]:data.extra[3u*(i-8u)];
        vec4 c=i<8u?data.col[i]:data.extra[3u*(i-8u)+1u];
        if(dot(c.rgb,c.rgb)<0.99e-8) continue;
        ivec3 a=max(ivec3(0),ivec3(clamp((p.xyz-c.w-data.lo.xyz)/width*8.0,0.0,7.0))-1);
        ivec3 b=min(ivec3(7),ivec3(clamp((p.xyz+c.w-data.lo.xyz)/width*8.0,0.0,7.0))+1);
        if(all(greaterThanEqual(cell,a))&&all(lessThanEqual(cell,b))) mask[word]|=bit;
    }
    data.cells[idx]=mask;
}"""
}

fn release() {
   if !_ctx { return }
   def c=_ctx
   _ctx=0
   def dev=vks._device
   if dev {
      if load64_h(c,24) { destroy_descriptor_pool(dev,load64_h(c,24),0) }
      if load64_h(c,16) { destroy_pipeline(dev,load64_h(c,16),0) }
      if load64_h(c,8) { destroy_pipeline_layout(dev,load64_h(c,8),0) }
      if load64_h(c,0) { destroy_descriptor_set_layout(dev,load64_h(c,0),0) }
      if load64_h(c,56) { unmap_memory(dev,load64_h(c,56)) }
      if load64_h(c,48) { destroy_buffer(dev,load64_h(c,48),0) }
      if load64_h(c,56) { free_memory(dev,load64_h(c,56),0) }
   }
   free(c)
}

fn _prepare() bool {
   if _ctx { return true }
   def dev=vks._device
   if !dev { return false }
   def storage=buffers.mapped_commands(SIZE)
   if !storage { return false }
   def ptr c=zalloc(256)
   if !c {
      unmap_memory(dev,load64_h(storage,8))
      destroy_buffer(dev,load64_h(storage,0),0)
      free_memory(dev,load64_h(storage,8),0)
      free(storage)
      return false
   }
   _ctx=c
   memcpy(c+48,storage,24)
   free(storage)
   def p=c+96
   def binding=VkDescriptorSetLayoutBinding(0,7,1,32,0)
   def dl_info=VkDescriptorSetLayoutCreateInfo(1,binding)
   def dl_result=create_descriptor_set_layout(dev,dl_info,0,c)
   free(dl_info) free(binding)
   if dl_result!=0 { release() return false }
   def pl_info=VkPipelineLayoutCreateInfo(1,c,0,0)
   def pl_result=create_pipeline_layout(dev,pl_info,0,c+8)
   free(pl_info)
   if pl_result!=0 { release() return false }
   def shader=create_shader_module_from_source(_shader(),"comp")
   if !shader { release() return false }
   strcpy(c+80,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,c+80)
   store32(p,29,0)
   memcpy(p+24,stage,48)
   free(stage)
   store64_h(p,load64_h(c,8),72)
   store32(p,-1,88)
   def result=create_compute_pipelines(dev,0,1,p,0,c+16)
   destroy_shader_module(dev,shader,0)
   if result!=0 { release() return false }
   memset(p,0,128)
   store32(p,33,0) store32(p,1,20) store32(p,1,24)
   store64_h(p,p+40,32) store32(p,7,40) store32(p,1,44)
   if create_descriptor_pool(dev,p,0,c+24)!=0 { release() return false }
   memset(p,0,128)
   store32(p,34,0) store64_h(p,load64_h(c,24),16)
   store32(p,1,24) store64_h(p,c,32)
   if allocate_descriptor_sets(dev,p,c+32)!=0 { release() return false }
   memset(p,0,128)
   store32(p,35,0) store64_h(p,load64_h(c,32),16)
   store32(p,1,32) store32(p,7,36) store64_h(p,p+64,48)
   store64_h(p,load64_h(c,48),64) store64_h(p,SIZE,80)
   update_descriptor_sets(dev,1,p,0,0)
   true
}

fn bin(ptr dst) bool {
   if !dst || load32(dst,788)!=1 || (load32(dst,796)&1)==0 { return false }
   if load32(dst,784)<=8 || load32(dst,784)>128 { return false }
   if !_prepare() { return false }
   def c=_ctx
   def ptr mapped=load64(c,64)
   memcpy(mapped,dst,CELLS)
   def cb=buffers._ensure_upload_cb()
   if !buffers._begin_upload_cb(cb) { return false }
   cmd_bind_pipeline(cb,1,load64_h(c,16))
   cmd_bind_descriptor_sets(cb,1,load64_h(c,8),0,1,c+32,0,0)
   cmd_dispatch(cb,8,1,1)
   def p=c+96
   memset(p,0,32)
   store32(p,46,0) store32(p,64,16) store32(p,8192,20)
   cmd_pipeline_barrier(cb,2048,16384,0,1,p,0,0,0,0)
   if end_command_buffer(cb)!=0 { return false }
   if !buffers._submit_upload_cb(cb) {
      _=queue_wait_idle(vks._graphics_queue)
      return false
   }
   memcpy(dst+CELLS,mapped+CELLS,SIZE-CELLS)
   _dispatches+=1
   true
}
