;; Software rasterization of conservative dynamic AABBs in the shared
;; authored voxel lattice. One workgroup per box scatters fine cells and
;; three coarse bitmasks; a second dispatch packs four palette bytes per
;; word. The ray marcher enters exact OBB slabs from the resulting cells.
module core.os.render.backend.vk.compute.voxels(create,release,run,available)
use core
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.state (_device,_graphics_queue)
use core.os.render.backend.vk.buffers (mapped_commands,_ensure_upload_cb,_begin_upload_cb,_submit_upload_cb)
use core.os.render.backend.vk.pipeline (create_shader_module_from_source)
use core.os.render.viewer.voxel.rays as ray

fn available() bool { bool(_device) }

fn _shader() str {
   "
   #version 450
   layout(local_size_x=64) in;
   layout(push_constant) uniform PC { uint phase; } pc;
   layout(std430,binding=0) buffer Raster { uint res,count,capacity,words; uint data[]; } buf;
   uint cube(uint n) { return n*n*n; }
   uint dim(uint scale) { return (buf.res+scale-1u)/scale; }
   uint maskWords(uint scale) { return (cube(dim(scale))+31u)/32u; }
   uint fineBase() { return 8u*buf.capacity; }
   uint packedBase() { return fineBase()+cube(buf.res); }
   uint maskBase() { return packedBase()+(cube(buf.res)+3u)/4u; }
   uint candidateBase() { return maskBase()+maskWords(2u)+maskWords(4u)+maskWords(8u); }
   uint offsetOf(uvec3 c,uint d) { return c.x+d*(c.y+d*c.z); }
   uvec3 coordOf(uint i,uvec3 d) { return uvec3(i%d.x,(i/d.x)%d.y,i/(d.x*d.y)); }
   void main() {
      uint lane=gl_LocalInvocationID.x;
      if(pc.phase==1u) {
         uint i=gl_GlobalInvocationID.x;
         uint n=cube(buf.res);
         if(i>=(n+3u)/4u) return;
         uint word=0u;
         for(uint k=0u;k<4u;k++) {
            uint j=i*4u+k;
            if(j<n) {
               uint owner=buf.data[fineBase()+j];
               uint palette=owner==0u ? 0u : buf.data[8u*(owner-1u)+6u];
               word|=palette<<(8u*k);
            }
         }
         buf.data[packedBase()+i]=word;
         if(i==0u) buf.data[7u]=0x56525832u;
         return;
      }
      uint box=gl_WorkGroupID.x;
      if(box>=buf.count) return;
      uint k=box*8u;
      uvec3 lo=uvec3(buf.data[k],buf.data[k+1u],buf.data[k+2u]);
      uvec3 hi=uvec3(buf.data[k+3u],buf.data[k+4u],buf.data[k+5u]);
      uvec3 extent=hi-lo+1u;
      uint volume=extent.x*extent.y*extent.z;
      for(uint i=lane;i<volume;i+=64u) {
         uint at=offsetOf(lo+coordOf(i,extent),buf.res);
         // Highest owner matches the ordered CPU raster on overlaps.
         atomicMax(buf.data[fineBase()+at],box+1u);
      }
      uint base=maskBase();
      for(uint scale=2u;scale<=8u;scale*=2u) {
         uvec3 lower=lo/scale, upper=hi/scale;
         extent=upper-lower+1u;
         volume=extent.x*extent.y*extent.z;
         for(uint i=lane;i<volume;i+=64u) {
            uint at=offsetOf(lower+coordOf(i,extent),dim(scale));
            atomicOr(buf.data[base+at/32u],1u<<(at&31u));
            if(scale==4u)
               atomicOr(buf.data[candidateBase()+at*buf.words+box/32u],1u<<(box&31u));
         }
         base+=maskWords(scale);
      }
   }
   "
}

fn release(ptr ctx) {
   if !ctx { return }
   if _device && load64_h(ctx,72)==_device {
      def pool=load64_h(ctx,24)
      if pool { destroy_descriptor_pool(_device,pool,0) }
      def pipeline=load64_h(ctx,16)
      if pipeline { destroy_pipeline(_device,pipeline,0) }
      def layout_handle=load64_h(ctx,8)
      if layout_handle { destroy_pipeline_layout(_device,layout_handle,0) }
      def descriptors=load64_h(ctx,0)
      if descriptors { destroy_descriptor_set_layout(_device,descriptors,0) }
      def memory=load64_h(ctx,48)
      if memory && load64(ctx,56) { unmap_memory(_device,memory) }
      def buffer=load64_h(ctx,40)
      if buffer { destroy_buffer(_device,buffer,0) }
      if memory { free_memory(_device,memory,0) }
   }
   free(ctx)
}

fn _init(ptr ctx,int bytes) bool {
   def p=zalloc(256)
   if !p { return false }
   defer { free(p) }
   def binding=VkDescriptorSetLayoutBinding(0,7,1,32,0)
   def di=VkDescriptorSetLayoutCreateInfo(1,binding)
   def dr=create_descriptor_set_layout(_device,di,0,ctx)
   free(di) free(binding)
   if dr!=0 { return false }
   store32(p,32,0) store32(p,0,4) store32(p,4,8)
   def li=VkPipelineLayoutCreateInfo(1,ctx,1,p)
   def lr=create_pipeline_layout(_device,li,0,ctx+8)
   free(li)
   if lr!=0 { return false }
   def shader=create_shader_module_from_source(_shader(),"comp")
   if !shader { return false }
   memset(p,0,256)
   strcpy(p+128,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,p+128)
   store32(p,29,0) memcpy(p+24,stage,48) free(stage)
   store64_h(p,load64_h(ctx,8),72) store32(p,-1,88)
   def built=create_compute_pipelines(_device,0,1,p,0,ctx+16)
   destroy_shader_module(_device,shader,0)
   if built!=0 { return false }
   def storage=mapped_commands(bytes)
   if !storage { return false }
   memcpy(ctx+40,storage,24) free(storage)

   memset(p,0,256)
   store32(p,33,0) store32(p,1,20) store32(p,1,24)
   store64_h(p,p+40,32) store32(p,7,40) store32(p,1,44)
   if create_descriptor_pool(_device,p,0,ctx+24)!=0 { return false }
   memset(p,0,256)
   store32(p,34,0) store64_h(p,load64_h(ctx,24),16)
   store32(p,1,24) store64_h(p,ctx,32)
   if allocate_descriptor_sets(_device,p,ctx+32)!=0 { return false }
   memset(p,0,256)
   store32(p,35,0) store64_h(p,load64_h(ctx,32),16)
   store32(p,1,32) store32(p,7,36) store64_h(p,p+64,48)
   store64_h(p,load64_h(ctx,40),64) store64_h(p,bytes,80)
   update_descriptor_sets(_device,1,p,0,0)
   true
}

fn create(ptr grid) ptr {
   if !grid || !available() { return 0 }
   def bytes=ray.raster_bytes(grid)
   def ctx=zalloc(128)
   if !ctx { return 0 }
   store64_h(ctx,_device,72) store32(ctx,bytes,64)
   if !_init(ctx,bytes) { release(ctx) return 0 }
   ctx
}

fn _barrier(ptr scratch,any cb,int dest_stage,int dst_access) {
   memset(scratch,0,32)
   store32(scratch,46,0) store32(scratch,64,16) store32(scratch,dst_access,20)
   cmd_pipeline_barrier(cb,2048,dest_stage,0,1,scratch,0,0,0,0)
}

fn run(ptr ctx,ptr grid) bool {
   if !ctx || !grid || !available() || load64_h(ctx,72)!=_device ||
      int(load32(ctx,64))!=ray.raster_bytes(grid) || ray.dynamic_count(grid)<1 { return false }
   def ptr mapped=load64(ctx,56)
   ray.raster_export(grid,mapped)
   def cb=_ensure_upload_cb()
   if !_begin_upload_cb(cb) { return false }
   def layout_handle=load64_h(ctx,8)
   cmd_bind_pipeline(cb,1,load64_h(ctx,16))
   cmd_bind_descriptor_sets(cb,1,layout_handle,0,1,ctx+32,0,0)
   store32(ctx,0,80)
   cmd_push_constants(cb,layout_handle,32,0,4,ctx+80)
   cmd_dispatch(cb,ray.dynamic_count(grid),1,1)
   _barrier(ctx+96,cb,2048,32|64)
   store32(ctx,1,80)
   cmd_push_constants(cb,layout_handle,32,0,4,ctx+80)
   def res=ray.resolution(grid)
   cmd_dispatch(cb,int((res*res*res+255)/256),1,1)
   _barrier(ctx+96,cb,16384,8192)
   if end_command_buffer(cb)!=0 { return false }
   if !_submit_upload_cb(cb) { _=queue_wait_idle(_graphics_queue) return false }
   ray.raster_import(grid,mapped)
}
