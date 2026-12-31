;; Reusable compute rasterization context. One context per in-flight slot;
;; callers must wait for that slot before changing mapped data or releasing it.
module core.os.render.backend.vk.compute.triangles(create,create_pair,dispatch_pair,release,triangles,pixels,record,dispatch_sync,record_attachments,pack_mesh,mesh_flags,mesh_scratch,lit_available,init_lit)
use core
use core.os.path as ospath
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.state (_device,_graphics_queue,_descriptor_set_layout,_descriptor_set_layout_ubo)
use core.os.render.backend.vk.buffers (mapped_commands,_ensure_upload_cb,_begin_upload_cb,_submit_upload_cb)
use core.os.render.backend.vk.pipeline (create_shader_module_from_source,small_triangle_shade_source,shader_pc_bytes)

;; Context: descriptor layout, pipeline layout, pipeline, pool, set,
;; triangle buffer and pixel buffer (each handle, memory, mapping),
;; width, height, triangle capacity, then reusable push constants/barrier.
;; Production tail: original vertex storage (304), material pipeline (328),
;; layout (336), set handles (344), projected visibility pipeline (368),
;; projection push constants (400), then classification/index scratch (560).
fn _drop_buffer(ptr storage) {
   def mem=load64_h(storage,8)
   if mem && load64(storage,16) { unmap_memory(_device,mem) }
   def buf=load64_h(storage,0)
   if buf { destroy_buffer(_device,buf,0) }
   if mem { free_memory(_device,mem,0) }
}

fn release(ptr ctx) {
   if !ctx { return }
   def pool=load64_h(ctx,24)
   if pool { destroy_descriptor_pool(_device,pool,0) }
   def pipe=load64_h(ctx,16)
   if pipe { destroy_pipeline(_device,pipe,0) }
   def lit_pipe=load64_h(ctx,328)
   if lit_pipe { destroy_pipeline(_device,lit_pipe,0) }
   def projected_pipe=load64_h(ctx,368)
   if projected_pipe { destroy_pipeline(_device,projected_pipe,0) }
   def lit_layout=load64_h(ctx,336)
   if lit_layout { destroy_pipeline_layout(_device,lit_layout,0) }
   def layout_handle=load64_h(ctx,8)
   if layout_handle { destroy_pipeline_layout(_device,layout_handle,0) }
   def dsl=load64_h(ctx,0)
   if dsl { destroy_descriptor_set_layout(_device,dsl,0) }
   _drop_buffer(ctx+40)
   _drop_buffer(ctx+64)
   _drop_buffer(ctx+304)
   free(ctx)
}

fn triangles(ptr ctx) ptr { ctx ? load64(ctx,56) : 0 }

fn pixels(ptr ctx) ptr { ctx ? load64(ctx,80) : 0 }

fn lit_available(ptr ctx) bool { bool(ctx && load64_h(ctx,328) && load64_h(ctx,368)) }

fn _init_projected(ptr ctx,ptr p) bool {
   def res=file_read(ospath.resolve_repo_asset("etc/assets/shaders/raster.comp.glsl"))
   if !is_ok(res) || !is_str(unwrap(res)) { return false }
   def str source=replace(unwrap(res),"#version 450","#version 450\n#define NY_SMALL_PROJECTED 1")
   def shader=create_shader_module_from_source(source,"comp")
   if !shader { return false }
   memset(p,0,320)
   strcpy(p+128,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,p+128)
   store32(p,29,0) memcpy(p+24,stage,48) free(stage)
   store64_h(p,load64_h(ctx,336),72) store32(p,-1,88)
   def cr=create_compute_pipelines(_device,0,1,p,0,ctx+368)
   destroy_shader_module(_device,shader,0)
   cr==0
}

fn _init_lit(ptr ctx,ptr p) bool {
   if !_descriptor_set_layout || !_descriptor_set_layout_ubo || shader_pc_bytes()!=256 { return false }
   def str source=small_triangle_shade_source()
   if source.len==0 { return false }
   def shader=create_shader_module_from_source(source,"comp")
   if !shader { return false }
   memset(p,0,320)
   store64_h(p,_descriptor_set_layout,0) store64_h(p,_descriptor_set_layout_ubo,8)
   store64_h(p,load64_h(ctx,0),16)
   store32(p,32,24) store32(p,0,28) store32(p,256,32)
   def li=VkPipelineLayoutCreateInfo(3,p,1,p+24)
   def lr=create_pipeline_layout(_device,li,0,ctx+336)
   free(li)
   if lr!=0 { destroy_shader_module(_device,shader,0) return false }
   memset(p,0,320)
   strcpy(p+128,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,p+128)
   store32(p,29,0) memcpy(p+24,stage,48) free(stage)
   store64_h(p,load64_h(ctx,336),72) store32(p,-1,88)
   def cr=create_compute_pipelines(_device,0,1,p,0,ctx+328)
   destroy_shader_module(_device,shader,0)
   cr==0 && _init_projected(ctx,p)
}

fn init_lit(ptr ctx) bool {
   ;; Initial depth resources precede graphics descriptor layout creation.
   ;; On resize the layouts already exist, and the slot may be initialized.
   if !ctx || !load64_h(ctx,304) { return false }
   if lit_available(ctx) { return true }
   if load64_h(ctx,336) { return false }
   def ptr p=zalloc(320)
   if !p { return false }
   defer { free(p) }
   _init_lit(ctx,p)
}

fn _init(ptr ctx,int width,int height,int capacity,bool production,str source_file,int push_bytes,int input_bytes,int output_bytes,bool cached_readback=false) bool {
   def ptr p=zalloc(320)
   if !p { return false }
   defer { free(p) }
   def a=VkDescriptorSetLayoutBinding(0,7,1,32,0)
   def b=VkDescriptorSetLayoutBinding(1,7,1,32,0)
   memcpy(p,a,24) memcpy(p+24,b,24)
   free(a,b)
   def int bindings=production ? 3 : 2
   if production {
      def c=VkDescriptorSetLayoutBinding(2,7,1,32,0)
      memcpy(p+48,c,24) free(c)
   }
   def di=VkDescriptorSetLayoutCreateInfo(bindings,p)
   def dr=create_descriptor_set_layout(_device,di,0,ctx)
   free(di)
   if dr!=0 { return false }
   store32(p,32,0) store32(p,0,4) store32(p,push_bytes,8)
   def li=VkPipelineLayoutCreateInfo(1,ctx,1,p)
   def lr=create_pipeline_layout(_device,li,0,ctx+8)
   free(li)
   if lr!=0 { return false }
   def res=file_read(ospath.resolve_repo_asset(source_file))
   if !is_ok(res) || !is_str(unwrap(res)) { return false }
   def shader=create_shader_module_from_source(unwrap(res),"comp")
   if !shader { return false }
   memset(p,0,256)
   strcpy(p+128,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,p+128)
   store32(p,29,0) memcpy(p+24,stage,48) free(stage)
   store64_h(p,load64_h(ctx,8),72) store32(p,-1,88)
   def cr=create_compute_pipelines(_device,0,1,p,0,ctx+16)
   destroy_shader_module(_device,shader,0)
   if cr!=0 { return false }
   def t=mapped_commands(input_bytes)
   if !t { return false }
   memcpy(ctx+40,t,24) free(t)
   def px=mapped_commands(output_bytes,3,cached_readback)
   if !px { return false }
   memcpy(ctx+64,px,24) free(px)
   if production {
      def attr=mapped_commands(16+192*capacity)
      if !attr { return false }
      memcpy(ctx+304,attr,24) free(attr)
      def ptr m=load64(ctx,320)
      store32(m,width,0) store32(m,height,4)
   }
   memset(p,0,320)
   store32(p,33,0) store32(p,1,20) store32(p,1,24)
   store64_h(p,p+40,32) store32(p,7,40) store32(p,bindings,44)
   if create_descriptor_pool(_device,p,0,ctx+24)!=0 { return false }
   memset(p,0,256)
   store32(p,34,0) store64_h(p,load64_h(ctx,24),16)
   store32(p,1,24) store64_h(p,ctx,32)
   if allocate_descriptor_sets(_device,p,ctx+32)!=0 { return false }
   memset(p,0,320)
   for i in range(bindings) {
      def ptr write=p+i*64
      def ptr info=p+192+i*24
      store32(write,35,0) store64_h(write,load64_h(ctx,32),16)
      store32(write,i,24) store32(write,1,32) store32(write,7,36)
      store64_h(write,info,48)
      store64_h(info,load64_h(ctx,i==2 ? 304 : 40+i*24),0)
      store64_h(info,i==0 ? input_bytes : (i==1 ? output_bytes : 16+192*capacity),16)
   }
   update_descriptor_sets(_device,bindings,p,0,0)
   if production { _=_init_lit(ctx,p) }
   true
}

fn create(int width,int height,int capacity,bool production=false) ptr {
   "Create reusable GPU pipeline and mapped storage. Pixel planes: input D32, output D32, owner keys, packed RGBA8. Caller initializes all four. Triangle stride is 40 bytes."
   ;; Bound workgroup counts to the Vulkan core minimum of 65535, and
   ;; storage ranges below the guaranteed 128 MiB device minimum.
   if !_device || width<1 || height<1 || width>8192 || height>8192 || width*height>4194240 || capacity<1 || capacity>3355443 { return 0 }
   ;; The extra host-only tail stores classification and index expansion.
   if production && capacity>32768 { return 0 }
   def ptr ctx=zalloc(560+(capacity<=32768 ? capacity*193 : 0))
   if !ctx { return 0 }
   store32(ctx,width,88) store32(ctx,height,92) store32(ctx,capacity,96)
   if !_init(ctx,width,height,capacity,production,"etc/assets/shaders/raster.comp.glsl",24,40*capacity,16*width*height) { release(ctx) return 0 }
   ctx
}

fn _barrier(ptr p,any cb,int src_stage,int dst_stage,int src_access,int dst_access) {
   memset(p,0,24)
   store32(p,46,0) store32(p,src_access,16) store32(p,dst_access,20)
   cmd_pipeline_barrier(cb,src_stage,dst_stage,0,1,p,0,0,0,0)
}

fn create_pair(str source_file,int input_bytes,int output_bytes) ptr {
   "Two mapped storage buffers for an offline 8x8 compute kernel with 128 bytes of push constants."
   if !_device || input_bytes<1 || output_bytes<1 || input_bytes>134217728 || output_bytes>134217728 { return 0 }
   def ptr ctx=zalloc(560)
   if !ctx { return 0 }
   if !_init(ctx,0,0,0,false,source_file,128,input_bytes,output_bytes,true) { release(ctx) return 0 }
   ctx
}

fn dispatch_pair(ptr ctx,ptr pc,int w,int h) bool {
   "Submit a complete wave. Make previous shader writes visible to this dispatch and the host."
   if !ctx || !pc || w<1 || h<1 || w>8192 || h>8192 { return false }
   def cb=_ensure_upload_cb()
   if !cb || !_begin_upload_cb(cb) { return false }
   def layout_handle=load64_h(ctx,8)
   _barrier(ctx+128,cb,2048,2048,64,32|64)
   cmd_bind_pipeline(cb,1,load64_h(ctx,16))
   cmd_bind_descriptor_sets(cb,1,layout_handle,0,1,ctx+32,0,0)
   cmd_push_constants(cb,layout_handle,32,0,128,pc)
   cmd_dispatch(cb,(w+7)/8,(h+7)/8,1)
   _barrier(ctx+128,cb,2048,16384,64,8192)
   if end_command_buffer(cb)!=0 { return false }
   if !_submit_upload_cb(cb) { _=queue_wait_idle(_graphics_queue) return false }
   true
}

fn record(ptr ctx,any cb,int first,int count,bool lequal=true) bool {
   "Record three dispatches outside a render pass. Caller provides synchronization for input producers and output consumers. No allocation or submission here."
   if !ctx || !cb || first<0 || count<1 || count>4194240 || first+count>int(load32(ctx,96)) { return false }
   def int w=load32(ctx,88), h=load32(ctx,92)
   def ptr pc=ctx+104, barrier=ctx+128
   store32(pc,w,0) store32(pc,h,4) store32(pc,first,8) store32(pc,count,12)
   store32(pc,lequal ? 1 : 0,20)
   def layout_handle=load64_h(ctx,8)
   cmd_bind_pipeline(cb,1,load64_h(ctx,16))
   cmd_bind_descriptor_sets(cb,1,layout_handle,0,1,ctx+32,0,0)
   for pass in range(3) {
      store32(pc,pass,16)
      cmd_push_constants(cb,layout_handle,32,0,24,pc)
      cmd_dispatch(cb,((pass==2 ? w*h : count)+63)/64,1,1)
      if pass<2 { _barrier(barrier,cb,2048,2048,64,32|64) }
   }
   true
}

fn dispatch_sync(ptr ctx,int first,int count,bool lequal=true) bool {
   "Standalone upload-queue invocation for diagnostics and offline work. Waits for completion before returning mapped results."
   if !ctx || first<0 || count<1 || count>4194240 || first+count>int(load32(ctx,96)) { return false }
   def cb=_ensure_upload_cb()
   if !_begin_upload_cb(cb) { return false }
   if !record(ctx,cb,first,count,lequal) { return false }
   _barrier(ctx+128,cb,2048,16384,64,8192)
   if end_command_buffer(cb)!=0 { return false }
   if !_submit_upload_cb(cb) { _=queue_wait_idle(_graphics_queue) return false }
   true
}

fn _small_image_barrier(ptr scratch,any cb,any image,int aspect,int old_layout,int new_layout,int src_stage,int dst_stage,int src_access,int dst_access) {
   VkImageMemoryBarrierColor(scratch,image,src_access,dst_access,old_layout,new_layout)
   store32(scratch,aspect,48)
   cmd_pipeline_barrier(cb,src_stage,dst_stage,0,0,0,0,0,1,scratch)
}

fn _small_copy_region(ptr p,int aspect,int w,int h,int offset) {
   memset(p,0,56)
   store64(p,offset,0) store32(p,aspect,16) store32(p,1,28)
   store32(p,w,44) store32(p,h,48) store32(p,1,52)
}

fn record_attachments(ptr ctx,any cb,any color,any depth,int color_layout,int count,int first=0,ptr material=0,any tex_ds=0,any scene_ds=0) bool {
   "Outside a render pass: transfer the existing attachments, rasterize, and restore them for a LOAD render pass. Requires RGBA8 UNORM and D32, single sample, forward LEQUAL."
   if !ctx || !cb || !color || !depth || first<0 || count<1 || first+count>int(load32(ctx,96)) { return false }
   if material && (!lit_available(ctx) || !tex_ds || !scene_ds) { return false }
   def int w=load32(ctx,88), h=load32(ctx,92), bytes=w*h*4
   def ptr bar=ctx+160, region=ctx+232, mb=ctx+128, pc=ctx+104
   def buf=load64_h(ctx,64)
   ;; Multiple ordered runs reuse the same pixel buffer. Complete all prior
   ;; compute/transfer accesses before overwriting its input planes.
   _barrier(mb,cb,2048|4096,4096,32|64|2048|4096,4096)
   _small_image_barrier(bar,cb,color,1,color_layout,6,1024,4096,256,2048)
   _small_image_barrier(bar,cb,depth,2,3,6,768,4096,1536,2048)
   _small_copy_region(region,2,w,h,0)
   cmd_copy_image_to_buffer(cb,depth,6,buf,1,region)
   _small_copy_region(region,1,w,h,3*bytes)
   cmd_copy_image_to_buffer(cb,color,6,buf,1,region)
   _barrier(mb,cb,4096,2048,4096,32|64)
   def layout_handle=load64_h(ctx,8)
   cmd_bind_pipeline(cb,1,load64_h(ctx,16))
   cmd_bind_descriptor_sets(cb,1,layout_handle,0,1,ctx+32,0,0)
   store32(pc,w,0) store32(pc,h,4) store32(pc,0,8) store32(pc,count,12)
   store32(pc,3,16) store32(pc,1,20)
   cmd_push_constants(cb,layout_handle,32,0,24,pc)
   cmd_dispatch(cb,(w*h+63)/64,1,1)
   _barrier(mb,cb,2048,2048,64,32|64)
   if material {
      def shade_layout=load64_h(ctx,336)
      def ptr sets=ctx+344
      store64_h(sets,tex_ds,0) store64_h(sets,scene_ds,8) store64_h(sets,load64_h(ctx,32),16)
      cmd_bind_descriptor_sets(cb,1,shade_layout,0,3,sets,0,0)
      cmd_bind_pipeline(cb,1,load64_h(ctx,368))
      def ptr projected_pc=ctx+400
      memcpy(projected_pc,material,128)
      store32(projected_pc,w,128) store32(projected_pc,h,132)
      store32(projected_pc,first,136) store32(projected_pc,count,140) store32(projected_pc,1,148)
      for pass in range(2) {
         store32(projected_pc,pass,144)
         cmd_push_constants(cb,shade_layout,32,0,152,projected_pc)
         cmd_dispatch(cb,(count+63)/64,1,1)
         _barrier(mb,cb,2048,2048,64,32|64)
      }
      cmd_bind_pipeline(cb,1,load64_h(ctx,328))
      cmd_push_constants(cb,shade_layout,32,0,256,material)
      cmd_dispatch(cb,(w*h+63)/64,1,1)
   } else {
      _=record(ctx,cb,first,count,true)
   }
   _barrier(mb,cb,2048,4096,64,2048)
   _small_image_barrier(bar,cb,color,1,6,7,4096,4096,2048,4096)
   _small_image_barrier(bar,cb,depth,2,6,7,4096,4096,2048,4096)
   _small_copy_region(region,2,w,h,bytes)
   cmd_copy_buffer_to_image(cb,buf,depth,7,1,region)
   _small_copy_region(region,1,w,h,3*bytes)
   cmd_copy_buffer_to_image(cb,buf,color,7,1,region)
   _small_image_barrier(bar,cb,color,1,7,2,4096,1024,4096,128|256)
   _small_image_barrier(bar,cb,depth,2,7,3,4096,768,4096,1536)
   true
}

fn _small_matrix_component(ptr m,int row,f64 x,f64 y,f64 z,f64 w) f64 {
   float(load32_f32(m,row*4))*x+float(load32_f32(m,16+row*4))*y+
   float(load32_f32(m,32+row*4))*z+float(load32_f32(m,48+row*4))*w
}

fn mesh_flags(ptr ctx) ptr { ctx+560 }

fn mesh_scratch(ptr ctx) ptr { ctx+560+int(load32(ctx,96)) }

fn _pack_triangle(ptr t,ptr attr,ptr vertices,int vcnt,ptr indices,bool wide,int i,ptr model,ptr vp,int w,int h,int color_format,bool vertex_color) bool {
   mut int rgba=0xffffffff
   mut int v=0
   while v<3 {
      def int k=i*3+v
      def int ix=indices ? (wide ? int(load32(indices,k*4)) : int(load16(indices,k*2))) : k
      if ix<0 || ix>=vcnt { return false }
      def ptr p=vertices+ix*64
      def int c=vertex_color ? int(load32(p,20)) : 0xffffffff
      if (c & 0xff000000)!=0xff000000 || (!attr && v>0 && c!=rgba) { return false }
      rgba=c
      if attr { memcpy(attr+v*64,p,64) }
      def f64 x=float(load32_f32(p,0)), y=float(load32_f32(p,4)), z=float(load32_f32(p,8))
      def f64 mx=_small_matrix_component(model,0,x,y,z,1.0), my=_small_matrix_component(model,1,x,y,z,1.0)
      def f64 mz=_small_matrix_component(model,2,x,y,z,1.0), mw=_small_matrix_component(model,3,x,y,z,1.0)
      def f64 cx=_small_matrix_component(vp,0,mx,my,mz,mw), cy=_small_matrix_component(vp,1,mx,my,mz,mw)
      def f64 cz=_small_matrix_component(vp,2,mx,my,mz,mw), cw=_small_matrix_component(vp,3,mx,my,mz,mw)
      ;; Hardware clips primitives that cross any clip plane. Keep those on
      ;; hardware until the compute path has equivalent homogeneous clipping.
      if !(cw>0.0 && cx>=-cw && cx<=cw && cy>=-cw && cy<=cw && cz>=0.0 && cz<=cw) { return false }
      def f64 sx=(cx/cw+1.0)*float(w)*128.0, sy=(1.0-cy/cw)*float(h)*128.0
      def int px=int(sx+0.5), py=int(sy+0.5)
      store32(t,px,v*8) store32(t,py,v*8+4)
      store32_f32(t,cz/cw,24+v*4)
      v+=1
   }
   v=0
   while v<3 {
      def int j=(v+1)%3
      def int dx=int(load32(t,v*8))-int(load32(t,j*8))
      def int dy=int(load32(t,v*8+4))-int(load32(t,j*8+4))
      if dx*dx+dy*dy>=67108864 { return false }
      v+=1
   }
   if color_format==44 { rgba=(rgba&0xff00ff00)|((rgba&255)<<16)|((rgba>>16)&255) }
   store32(t,rgba,36)
   true
}

fn pack_mesh(ptr ctx,ptr vertices,int vcnt,ptr indices,int icnt,bool wide,ptr model,ptr vp,int color_format,bool vertex_color,int first=0,bool lit=false) int {
   "Classify projected original-order primitives into <32px opaque compute runs and hardware fallbacks. All writes are within the current in-flight slot."
   if !ctx || !vertices || !model || !vp || vcnt<3 { return 0 }
   def int n=indices ? icnt : vcnt
   if int(load32(ctx,96))>32768 || n<3 || n%3!=0 || first<0 || first+n/3>int(load32(ctx,96)) { return 0 }
   if lit && !lit_available(ctx) { return 0 }
   if indices {
      mut int k=0
      while k<n {
         def int ix=wide ? int(load32(indices,k*4)) : int(load16(indices,k*2))
         if ix<0 || ix>=vcnt { return 0 }
         k+=1
      }
   }
   def int w=load32(ctx,88), h=load32(ctx,92)
   def ptr out=triangles(ctx)+first*40
   mut ptr attr=0
   if lit {
      def ptr raw=load64(ctx,320)
      store32(raw,color_format==44 ? 1 : 0,8)
      attr=raw+16+first*192
   }
   def ptr flags=mesh_flags(ctx)
   mut int eligible=0
   mut int i=0
   while i<n/3 {
      mut ptr dst=0
      if attr { dst=attr+i*192 }
      def bool small=_pack_triangle(out+i*40,dst,vertices,vcnt,indices,wide,i,model,vp,w,h,color_format,vertex_color)
      store8(flags,small ? 1 : 0,i)
      if small { eligible+=1 }
      i+=1
   }
   eligible
}
