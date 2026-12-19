;; Fixed-step particle simulation, native vertex consumption. Dedicated async
;; compute uses one queue-ordered state and fence-owned per-frame vertices.
;; Same-queue submission remains available; no normal simulation readback.
module core.os.render.backend.vk.compute.particles(seed,step_cpu,create,asynchronous,step,draw,readback,release)
use core
use core.os.path as ospath
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.state (_device,_graphics_queue,_physical_device,_graphics_family_index,_frame_open,_current_frame,_total_frames)
use core.os.render.backend.vk.buffers (create_gpu_storage_buffer,mapped_commands,mapped_readback,_ensure_upload_cb,_begin_upload_cb,_submit_upload_cb)
use core.os.render.backend.vk.pipeline (create_shader_module_from_source)
use core.os.render.backend.vk.draw (draw_static_buffer_raw)
use core.os.render.backend.vk.compute.queues as async_queue

fn seed(ptr p,int n) {
   for i in range(n) {
      def int o=i*16
      store32(p,(i*71+13)%252,o) store32(p,(i*37+29)%252,o+4)
      store32(p,1+i%7,o+8) store32(p,i%16,o+12)
   }
}

fn step_cpu(ptr p,int n,int steps) {
   for i in range(n) {
      def int o=i*16
      mut int x=load32(p,o), y=load32(p,o+4), vy=load32(p,o+12)
      def int vx=load32(p,o+8)
      for j in range(steps) {
         vy=(vy+1)%16
         x=(x+vx)%252 y=(y+vy)%252
      }
      store32(p,x,o) store32(p,y,o+4) store32(p,vy,o+12)
   }
}

fn _compute_available() bool {
   if !_device || !_physical_device || _frame_open { return false }
   def ptr p=zalloc(8)
   if !p { return false }
   defer { free(p) }
   get_physical_device_queue_family_properties(_physical_device,p,0)
   def int n=load32(p,0)
   if n<1 || n>4096 || _graphics_family_index<0 || _graphics_family_index>=n { return false }
   def ptr props=zalloc(n*24)
   if !props { return false }
   get_physical_device_queue_family_properties(_physical_device,p,props)
   def bool ok=(load32(props,24*_graphics_family_index)&2)!=0
   free(props)
   ok
}

;; Context ABI: descriptor layout 0, pipeline layout 8, pipeline 16,
;; descriptor pool 24, count 32, slot count 36, shared state buffer/memory
;; at 40/48, coherent state mapping 56 (async only), last slot 64, ready 68,
;; async flag 72, last frame 76, scratch 80..127. Each 24-byte slot has a
;; vertex buffer, memory and descriptor set. Graphics fence retires a slot
;; before the next update. State never crosses queue families in async mode.
fn _slot(ptr ctx,int slot) ptr { ctx+128+24*slot }
fn asynchronous(ptr ctx) bool { ctx && load32(ctx,72)!=0 }

fn release(ptr ctx) {
   if !ctx { return }
   if asynchronous(ctx) { _=queue_wait_idle(async_queue.queue_handle()) }
   _=queue_wait_idle(_graphics_queue)
   def pool=load64_h(ctx,24), pipe=load64_h(ctx,16)
   def layout_handle=load64_h(ctx,8), dsl=load64_h(ctx,0)
   if pool { destroy_descriptor_pool(_device,pool,0) }
   if pipe { destroy_pipeline(_device,pipe,0) }
   if layout_handle { destroy_pipeline_layout(_device,layout_handle,0) }
   if dsl { destroy_descriptor_set_layout(_device,dsl,0) }
   for i in range(int(load32(ctx,36))) {
      def ptr slot=_slot(ctx,i)
      def buf=load64_h(slot,0), mem=load64_h(slot,8)
      if buf { destroy_buffer(_device,buf,0) }
      if mem { free_memory(_device,mem,0) }
   }
   def state=load64_h(ctx,40), mem=load64_h(ctx,48)
   if load64(ctx,56) && mem { unmap_memory(_device,mem) }
   if state { destroy_buffer(_device,state,0) }
   if mem { free_memory(_device,mem,0) }
   free(ctx)
}

fn _init(ptr ctx,ptr initial,int n) bool {
   def bool separate=asynchronous(ctx)
   if separate {
      ;; First use on the compute queue; host initialization is visible on
      ;; submission. No ownership transfer from a graphics upload queue.
      def ptr state=mapped_commands(n*16)
      if !state { return false }
      store64_h(ctx,load64_h(state,0),40) store64_h(ctx,load64_h(state,8),48)
      store64(ctx,load64(state,16),56)
      memcpy(load64(state,16),initial,n*16)
      free(state)
   } else {
      def state=create_gpu_storage_buffer(initial,n*16,3)
      if !is_dict(state) { return false }
      store64_h(ctx,state.get("handle",0),40) store64_h(ctx,state.get("memory",0),48)
   }
   def int family=separate ? async_queue.queue_family() : -1
   def int slots=load32(ctx,36)
   for i in range(slots) {
      def vertices=create_gpu_storage_buffer(0,n*384,128,family)
      if !is_dict(vertices) { return false }
      def ptr slot=_slot(ctx,i)
      store64_h(slot,vertices.get("handle",0),0) store64_h(slot,vertices.get("memory",0),8)
   }
   def ptr p=zalloc(256)
   if !p { return false }
   defer { free(p) }
   def a=VkDescriptorSetLayoutBinding(0,7,1,32,0), b=VkDescriptorSetLayoutBinding(1,7,1,32,0)
   memcpy(p,a,24) memcpy(p+24,b,24) free(a,b)
   def di=VkDescriptorSetLayoutCreateInfo(2,p)
   def dr=create_descriptor_set_layout(_device,di,0,ctx) free(di)
   if dr!=0 { return false }
   store32(p,32,0) store32(p,0,4) store32(p,8,8)
   def li=VkPipelineLayoutCreateInfo(1,ctx,1,p)
   def lr=create_pipeline_layout(_device,li,0,ctx+8) free(li)
   if lr!=0 { return false }
   def source=file_read(ospath.resolve_repo_asset("etc/assets/shaders/particles.comp.glsl"))
   if !is_ok(source) || !is_str(unwrap(source)) { return false }
   def shader=create_shader_module_from_source(unwrap(source),"comp")
   if !shader { return false }
   memset(p,0,256) strcpy(p+128,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,p+128)
   store32(p,29,0) memcpy(p+24,stage,48) free(stage)
   store64_h(p,load64_h(ctx,8),72) store32(p,-1,88)
   def cr=create_compute_pipelines(_device,0,1,p,0,ctx+16)
   destroy_shader_module(_device,shader,0)
   if cr!=0 { return false }
   memset(p,0,256)
   store32(p,33,0) store32(p,slots,20) store32(p,1,24)
   store64_h(p,p+40,32) store32(p,7,40) store32(p,2*slots,44)
   if create_descriptor_pool(_device,p,0,ctx+24)!=0 { return false }
   for j in range(slots) {
      def ptr slot=_slot(ctx,j)
      memset(p,0,256)
      store32(p,34,0) store64_h(p,load64_h(ctx,24),16)
      store32(p,1,24) store64_h(p,ctx,32)
      if allocate_descriptor_sets(_device,p,slot+16)!=0 { return false }
      memset(p,0,256)
      for i in range(2) {
         def ptr write=p+i*64, info=p+128+i*24
         store32(write,35,0) store64_h(write,load64_h(slot,16),16)
         store32(write,i,24) store32(write,1,32) store32(write,7,36) store64_h(write,info,48)
         store64_h(info,i==0 ? load64_h(ctx,40) : load64_h(slot,0),0)
         store64_h(info,i==0 ? n*16 : n*384,16)
      }
      update_descriptor_sets(_device,2,p,0,0)
   }
   true
}

fn _create(ptr initial,int n,bool separate) ptr {
   def int slots=separate ? 4 : 1
   def ptr ctx=zalloc(128+24*slots)
   if !ctx { return 0 }
   store32(ctx,n,32) store32(ctx,slots,36)
   store32(ctx,separate ? 1 : 0,72) store32(ctx,-1,76)
   if !_init(ctx,initial,n) { release(ctx) return 0 }
   ctx
}

fn create(ptr initial,int n) ptr {
   if !initial || n<1 || n>262144 || !_device || _frame_open { return 0 }
   if async_queue.available() {
      def ptr ctx=_create(initial,n,true)
      if ctx { return ctx }
   }
   if !_compute_available() { return 0 }
   _create(initial,n,false)
}

fn _barrier(ptr ctx,any cb,int src,int dst,int a,int b) {
   def ptr p=ctx+80
   memset(p,0,24) store32(p,46,0) store32(p,a,16) store32(p,b,20)
   cmd_pipeline_barrier(cb,src,dst,0,1,p,0,0,0,0)
}

fn _record(ptr ctx,any cb,int slot,int steps,bool separate) {
   ;; State read/write dependencies span submissions on the same compute
   ;; queue. Async vertex slot reuse is retired by the graphics fence, and
   ;; never requires an unsupported VERTEX_INPUT stage on compute-only queues.
   if separate { _barrier(ctx,cb,2048,2048,64,32|64) }
   else { _barrier(ctx,cb,2048|4|4096,2048,64|4|4096,32|64) }
   def lay=load64_h(ctx,8)
   cmd_bind_pipeline(cb,1,load64_h(ctx,16))
   cmd_bind_descriptor_sets(cb,1,lay,0,1,_slot(ctx,slot)+16,0,0)
   def int n=load32(ctx,32)
   store32(ctx,n,104) store32(ctx,steps,108)
   cmd_push_constants(cb,lay,32,0,8,ctx+104)
   cmd_dispatch(cb,(n+63)/64,1,1)
   if separate {
      ;; Semaphore signal makes vertex writes visible to graphics. Host stage
      ;; is for the explicit diagnostic, which waits the compute queue idle.
      _barrier(ctx,cb,2048,16384,64,8192)
   } else { _barrier(ctx,cb,2048,4|2048|4096,64,4|32|2048) }
}

fn step(ptr ctx,int steps=1) bool {
   if !ctx || steps<0 || steps>64 { return false }
   if asynchronous(ctx) {
      ;; begin_frame retired the graphics fence for this slot. A shared async
      ;; command slot is single-use per frame, even across particle contexts.
      if !_frame_open || _current_frame<0 || _current_frame>=int(load32(ctx,36)) ||
         int(load32(ctx,76))==_total_frames { return false }
      def int slot=_current_frame
      def cb=async_queue.begin(slot)
      if !cb { return false }
      _record(ctx,cb,slot,steps,true)
      ;; The generated buffer is first consumed at VERTEX_INPUT.
      if !async_queue.submit(slot,true,false,4) { return false }
      store32(ctx,slot,64) store32(ctx,1,68) store32(ctx,_total_frames,76)
      return true
   }
   if _frame_open { return false }
   def cb=_ensure_upload_cb()
   if !_begin_upload_cb(cb) { return false }
   _record(ctx,cb,0,steps,false)
   if end_command_buffer(cb)!=0 { return false }
   if !_submit_upload_cb(cb) { _=queue_wait_idle(_graphics_queue) return false }
   store32(ctx,0,64) store32(ctx,1,68)
   true
}

fn draw(ptr ctx) bool {
   if !ctx || load32(ctx,68)!=1 || !_frame_open { return false }
   def int slot=load32(ctx,64)
   if asynchronous(ctx) && (slot!=_current_frame || int(load32(ctx,76))!=_total_frames) { return false }
   draw_static_buffer_raw(load64_h(_slot(ctx,slot),0),0,6*int(load32(ctx,32)),false,1.0,0,false)
}

fn readback(ptr ctx,ptr output) bool {
   "Explicit diagnostic transfer only; normal step/draw never reads GPU state."
   if !ctx || !output || _frame_open || load32(ctx,68)!=1 { return false }
   def int bytes=16*int(load32(ctx,32))
   if asynchronous(ctx) {
      if queue_wait_idle(async_queue.queue_handle())!=0 { return false }
      memcpy(output,load64(ctx,56),bytes)
      return true
   }
   def ptr rb=mapped_readback(bytes)
   if !rb { return false }
   def buf=load64_h(rb,0), mem=load64_h(rb,8), map=load64(rb,16)
   def cb=_ensure_upload_cb()
   mut bool ok=false
   if _begin_upload_cb(cb) {
      _barrier(ctx,cb,2048,4096,64,2048)
      def ptr region=ctx+104
      memset(region,0,24) store64(region,bytes,16)
      cmd_copy_buffer(cb,load64_h(ctx,40),buf,1,region)
      _barrier(ctx,cb,4096,16384,4096,8192)
      if end_command_buffer(cb)==0 { ok=_submit_upload_cb(cb) }
   }
   if ok { memcpy(output,map,bytes) } else { _=queue_wait_idle(_graphics_queue) }
   unmap_memory(_device,mem) destroy_buffer(_device,buf,0) free_memory(_device,mem,0) free(rb)
   ok
}
