;; A bake-time compute cache for the voxel reflection DDA.
module core.os.render.backend.vk.lighting.reflections(bake)
use core
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.state (_device,_graphics_queue)
use core.os.render.backend.vk.buffers (mapped_commands,_ensure_upload_cb,_begin_upload_cb,_submit_upload_cb)
use core.os.render.backend.vk.pipeline (create_shader_module_from_source)
use core.os.render.viewer.diagnostics.dump as profile

fn _shader() str {
   "
   #version 450
   layout(local_size_x=64) in ;
   layout(std430,binding=0) buffer Atlas {
      int width, height, res, tiles ;
      uint pixels[] ;
   } atlas ;
   int address(ivec3 cell, int page) {
      ivec2 uv = cell.xy + ivec2(cell.z % atlas.tiles, cell.z / atlas.tiles)*atlas.res ;
      uv += ivec2(page % 3, page / 3)*ivec2(atlas.width, atlas.height) ;
      return uv.x + uv.y*atlas.width*3 ;
   }
   void main() {
      int res = atlas.res ;
      int id = int(gl_GlobalInvocationID.x) ;
      if (id >= 6*res*res) return ;
      int direction = id / (res*res), axis = direction / 2 ;
      int sign = (direction & 1) == 0 ? 1 : -1 ;
      ivec3 cell = ivec3(0) ;
      cell[(axis+1)%3] = id % res ;
      cell[(axis+2)%3] = (id / res) % res ;
      uint nearest = 0u, acrossGap = 0u ;
      int nearestAt = 0, acrossAt = 0 ;
      for (int i = res-1; i >= 0; --i) {
         cell[axis] = sign == 1 ? i : res-1-i ;
         uint source = atlas.pixels[address(cell,0)] ;
         bool empty = (source >> 24) == 0u ;
         uint hit = empty ? nearest : acrossGap ;
         int delta = (empty ? nearestAt : acrossAt)-i ;
         atlas.pixels[address(cell,1+direction)] = hit == 0u ? 0u :
            (hit & 0x00ffffffu) | (uint(delta) << 24) ;
         if (empty) {
            acrossGap = nearest ;
            acrossAt = nearestAt ;
         } else {
            nearest = source ;
            nearestAt = i ;
         }
      }
   }
   "
}

fn _dispatch(ptr slab,?handle buffer,int bytes,int res) bool {
   def p=slab+64
   def binding=VkDescriptorSetLayoutBinding(0,7,1,32,0)
   def dl_info=VkDescriptorSetLayoutCreateInfo(1,binding)
   def dl_result=create_descriptor_set_layout(_device,dl_info,0,slab)
   free(dl_info) free(binding)
   if dl_result!=0 { return false }

   def pl_info=VkPipelineLayoutCreateInfo(1,slab,0,0)
   def pl_result=create_pipeline_layout(_device,pl_info,0,slab+8)
   free(pl_info)
   if pl_result!=0 { return false }
   def layout_handle=load64_h(slab,8)

   def shader_module=create_shader_module_from_source(_shader(),"comp")
   if !shader_module { return false }
   strcpy(slab+48,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader_module,slab+48)
   store32(p,29,0)
   memcpy(p+24,stage,48)
   free(stage)
   store64_h(p,layout_handle,72)
   store32(p,-1,88)
   def result=create_compute_pipelines(_device,0,1,p,0,slab+16)
   destroy_shader_module(_device,shader_module,0)
   if result!=0 { return false }
   def pipeline=load64_h(slab,16)

   memset(p,0,128)
   store32(p,33,0) store32(p,1,20) store32(p,1,24)
   store64_h(p,p+40,32) store32(p,7,40) store32(p,1,44)
   if create_descriptor_pool(_device,p,0,slab+24)!=0 { return false }
   def pool=load64_h(slab,24)
   memset(p,0,128)
   store32(p,34,0) store64_h(p,pool,16) store32(p,1,24) store64_h(p,slab,32)
   if allocate_descriptor_sets(_device,p,slab+32)!=0 { return false }
   memset(p,0,128)
   store32(p,35,0) store64_h(p,load64_h(slab,32),16)
   store32(p,1,32) store32(p,7,36) store64_h(p,p+64,48)
   store64_h(p,buffer,64) store64_h(p,16+bytes,80)
   update_descriptor_sets(_device,1,p,0,0)

   def cb=_ensure_upload_cb()
   if !_begin_upload_cb(cb) { return false }
   cmd_bind_pipeline(cb,1,pipeline)
   cmd_bind_descriptor_sets(cb,1,layout_handle,0,1,slab+32,0,0)
   cmd_dispatch(cb,(6*res*res+63)/64,1,1)
   ;; Shader writes must be made visible to the coherent CPU mapping.
   memset(p,0,32)
   store32(p,46,0) store32(p,64,16) store32(p,8192,20)
   cmd_pipeline_barrier(cb,2048,16384,0,1,p,0,0,0,0)
   if end_command_buffer(cb)!=0 { return false }
   if !_submit_upload_cb(cb) { _=queue_wait_idle(_graphics_queue) return false }
   true
}

fn _release_dispatch(ptr slab) {
   def pool=load64_h(slab,24)
   if pool { destroy_descriptor_pool(_device,pool,0) }
   def pipeline=load64_h(slab,16)
   if pipeline { destroy_pipeline(_device,pipeline,0) }
   def layout_handle=load64_h(slab,8)
   if layout_handle { destroy_pipeline_layout(_device,layout_handle,0) }
   def descriptor_layout=load64_h(slab,0)
   if descriptor_layout { destroy_descriptor_set_layout(_device,descriptor_layout,0) }
   free(slab)
}

fn bake(ptr rgba,int width,int height,int res,int tiles) ptr {
   "Returns an owned 3×3 atlas containing the original radiance plus six first-hit caches."
   if !_device || !rgba || res<2 || res>64 || tiles<1 || width!=tiles*res || height!=((res+tiles-1)/tiles)*res { return 0 }
   def int bytes=4*width*height*9
   def storage=mapped_commands(16+bytes)
   if !storage { return 0 }
   def buffer=load64_h(storage,0), memory=load64_h(storage,8)
   def ptr mapped=load64(storage,16)
   free(storage)
   memset(mapped,0,16+bytes)
   store32(mapped,width,0) store32(mapped,height,4) store32(mapped,res,8) store32(mapped,tiles,12)
   for y in range(height) { memcpy(mapped+16+12*width*y,rgba+4*width*y,4*width) }

   def ptr slab=zalloc(256)
   def bool dispatched=slab ? _dispatch(slab,buffer,bytes,res) : false
   if slab { _release_dispatch(slab) }
   def ptr output=dispatched ? malloc(bytes) : 0
   if output { memcpy(output,mapped+16,bytes) }
   unmap_memory(_device,memory)
   destroy_buffer(_device,buffer,0)
   free_memory(_device,memory,0)
   if output && profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
      print("[studio] Vulkan compute reflections",res,"cells per axis","dispatch groups",(6*res*res+63)/64)
   }
   output
}
