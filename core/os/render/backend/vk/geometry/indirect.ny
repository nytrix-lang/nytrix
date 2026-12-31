;; A fence-owned slice per in-flight frame. Host writes stop before queue
;; submission. Compute expands compact indexed draws before the render pass,
;; so changing materials and index bindings never reorders transparent parts.
module core.os.render.backend.vk.geometry.indirect(init,release,begin,seal,indexed,submitted,shader,capacity,write_dispatch)
use core
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.state (_device)
use core.os.render.backend.vk.buffers (mapped_commands)
use core.os.render.backend.vk.pipeline (create_shader_module_from_source)
use core.os.render.viewer.base.diagnostics.dump as profile

def int capacity=4096
def int _cmd_output=16+12*capacity

;; Round the slice to 256 bytes for minStorageBufferOffsetAlignment.
def int _cmd_stride=256+32*capacity
mut ?handle _cmd_buffer=0
mut ?handle _cmd_memory=0
mut ?handle _cmd_compute_layout=0
mut ?handle _cmd_descriptors=0
mut ?handle _cmd_pool=0
mut ?handle _cmd_pipeline=0
mut ?ptr _cmd_slab=0
mut ?ptr _cmd_mapped=0
mut ?ptr _cmd_current=0
mut int _cmd_base=0
mut int _cmd_count=0
mut int _cmd_slices=0
mut bool _cmd_trace=false

fn submitted() int { _cmd_count }

fn shader() str {
   "
   #version 450
   layout(local_size_x=64) in ;
   struct DrawIndexedIndirect {
   uint indexCount ;
   uint instanceCount ;
   uint firstIndex ;
   int vertexOffset ;
   uint firstInstance ;
   } ;
   layout(std430,binding=0) buffer Commands {
   uint groupsX, groupsY, groupsZ, count ;
   uint inputWords[12288] ;
   DrawIndexedIndirect draws[] ;
   } ;
   void main() {
   uint i = gl_GlobalInvocationID.x ;
   if (i >= count) return ;
   draws[i] = DrawIndexedIndirect(inputWords[3*i], 1u, inputWords[3*i+1],
   int(inputWords[3*i+2]), 0u) ;
   }
   "
}

fn release() {
   _cmd_current=0
   _cmd_count=0
   if _cmd_pipeline { destroy_pipeline(_device,_cmd_pipeline,0) _cmd_pipeline=0 }
   if _cmd_compute_layout { destroy_pipeline_layout(_device,_cmd_compute_layout,0) _cmd_compute_layout=0 }
   if _cmd_pool { destroy_descriptor_pool(_device,_cmd_pool,0) _cmd_pool=0 }
   if _cmd_descriptors { destroy_descriptor_set_layout(_device,_cmd_descriptors,0) _cmd_descriptors=0 }
   if _cmd_mapped { unmap_memory(_device,_cmd_memory) _cmd_mapped=0 }
   if _cmd_buffer { destroy_buffer(_device,_cmd_buffer,0) _cmd_buffer=0 }
   if _cmd_memory { free_memory(_device,_cmd_memory,0) _cmd_memory=0 }
   if _cmd_slab { free(_cmd_slab) _cmd_slab=0 }
   _cmd_slices=0
}

fn _create(int frames) bool {
   _cmd_slab=zalloc(256+8*frames)
   if !_cmd_slab { return false }
   def result=mapped_commands(_cmd_stride*frames)
   if !result { return false }
   _cmd_buffer=load64_h(result,0)
   _cmd_memory=load64_h(result,8)
   _cmd_mapped=load64(result,16)
   free(result)
   memset(_cmd_mapped,0,_cmd_stride*frames)
   def binding=VkDescriptorSetLayoutBinding(0,7,1,32,0)
   def info=VkDescriptorSetLayoutCreateInfo(1,binding)
   def rc=create_descriptor_set_layout(_device,info,0,_cmd_slab)
   free(info) free(binding)
   if rc!=0 { return false }
   _cmd_descriptors=load64_h(_cmd_slab,0)
   def ci=VkPipelineLayoutCreateInfo(1,_cmd_slab,0,0)
   def created=create_pipeline_layout(_device,ci,0,_cmd_slab+8)
   free(ci)
   if created!=0 { return false }
   _cmd_compute_layout=load64_h(_cmd_slab,8)
   def module_handle=create_shader_module_from_source(shader(),"comp")
   if !module_handle { return false }
   def tmp=_cmd_slab+32
   strcpy(_cmd_slab+160,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,module_handle,_cmd_slab+160)
   store32(tmp,29,0)
   memcpy(tmp+24,stage,48)
   free(stage)
   store64_h(tmp,_cmd_compute_layout,72)
   store32(tmp,-1,88)
   def built=create_compute_pipelines(_device,0,1,tmp,0,_cmd_slab+16)
   destroy_shader_module(_device,module_handle,0)
   if built!=0 { return false }
   _cmd_pipeline=load64_h(_cmd_slab,16)
   memset(tmp,0,128)
   store32(tmp,33,0)
   store32(tmp,frames,20)
   store32(tmp,1,24)
   store64_h(tmp,tmp+40,32)
   store32(tmp,7,40)
   store32(tmp,frames,44)
   if create_descriptor_pool(_device,tmp,0,_cmd_slab+24)!=0 { return false }
   _cmd_pool=load64_h(_cmd_slab,24)
   mut i=0
   while i<frames {
      def set_ptr=_cmd_slab+256+8*i
      memset(tmp,0,128)
      store32(tmp,34,0)
      store64_h(tmp,_cmd_pool,16)
      store32(tmp,1,24)
      store64_h(tmp,_cmd_slab,32)
      if allocate_descriptor_sets(_device,tmp,set_ptr)!=0 { return false }
      memset(tmp,0,128)
      store32(tmp,35,0)
      store64_h(tmp,load64_h(set_ptr,0),16)
      store32(tmp,1,32)
      store32(tmp,7,36)
      store64_h(tmp,tmp+64,48)
      store64_h(tmp,_cmd_buffer,64)
      store64_h(tmp,i*_cmd_stride,72)
      store64_h(tmp,_cmd_stride,80)
      update_descriptor_sets(_device,1,tmp,0,0)
      i+=1
   }
   ;; VkMemoryBarrier. Shader writes become indirect command reads.
   memset(tmp,0,32)
   store32(tmp,46,0)
   store32(tmp,64,16)
   store32(tmp,1,20)
   _cmd_slices=frames
   true
}

fn init(int frames,bool compute) bool {
   if !profile.env_truthy_cached("NYTRIX_VK_INDIRECT") { return false }
   _cmd_trace=profile.env_truthy_cached("NY_UI_STUDIO_TRACE")
   if !compute || frames<=0 || frames>16 || !_create(frames) {
      release()
      profile.print_text("[vk:indirect] unavailable, using direct indexed draws")
      return false
   }
   true
}

fn write_dispatch(ptr p,int n) bool {
   if !p || n<0 || n>capacity { return false }
   store32(p,(n+63)>>6,0)
   store32(p,1,4) store32(p,1,8) store32(p,n,12)
   true
}

fn begin(any cb,int frame) {
   _cmd_current=0
   _cmd_count=0
   if !_cmd_pipeline || frame<0 || frame>=_cmd_slices { return }
   _cmd_base=_cmd_stride*frame
   _cmd_current=_cmd_mapped+_cmd_base
   cmd_bind_pipeline(cb,1,_cmd_pipeline)
   cmd_bind_descriptor_sets(cb,1,_cmd_compute_layout,0,1,_cmd_slab+256+frame*8,0,0)
   cmd_dispatch_indirect(cb,_cmd_buffer,_cmd_base)
   cmd_pipeline_barrier(cb,2048,2,0,1,_cmd_slab+32,0,0,0,0)
}

fn indexed(any cb,int indices,int first,int vertex) {
   if !_cmd_current || _cmd_count>=capacity {
      cmd_draw_indexed(cb,indices,1,first,vertex,0)
      return
   }
   def off=16+12*_cmd_count
   store32(_cmd_current,indices,off)
   store32(_cmd_current,first,off+4)
   store32(_cmd_current,vertex,off+8)
   ;; Use count 1 so multiDrawIndirect is never a device requirement.
   cmd_draw_indexed_indirect(cb,_cmd_buffer,_cmd_base+_cmd_output+20*_cmd_count,1,20)
   _cmd_count+=1
}

fn seal() {
   if !_cmd_current { return }
   _=write_dispatch(_cmd_current,_cmd_count)
   if _cmd_trace { print("[vk:indirect] indexed",_cmd_count,"groups",load32(_cmd_current,0)) }
   _cmd_current=0
}
