;; Real production render frame, particle compute for the following frame, and
;; independently submitted transfer commands. Compare calibrated device clock
;; intervals, plus a deliberately serialized control. No throughput inference.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.buffers (mapped_commands,mapped_readback,create_gpu_storage_buffer)
use core.os.render.backend.vk.compute.particles as particles
use core.os.render.backend.vk.compute.queues as queues

def int W=768, H=768
def int n=common.env_int_clamped("NY_OVERLAP_PARTICLES",262144,4096,262144)
def int rects=common.env_int_clamped("NY_OVERLAP_RECTS",1024,32,8192)
def int copies=common.env_int_clamped("NY_OVERLAP_COPIES",32,1,128)
def int copy_bytes=32*1024*1024

fn _make_quad(ptr p,int color) {
   def list corners=[[384,384],[448,384],[448,448],[384,384],[448,448],[384,448]]
   memset(p,0,384)
   for i in range(6) {
      def int o=i*64
      store32_f32(p,float(corners[i][0]),o)
      store32_f32(p,float(corners[i][1]),o+4)
      store32(p,color,o+20)
      store32_f32(p,1.0,o+32)
      store32_f32(p,1.0,o+36)
      store32_f32(p,1.0,o+48)
   }
}

fn _copy_commands(int slot,ptr src,ptr dst,any vertices,ptr scratch) {
   def int a0=__runtime_alloc_count(), r0=__runtime_realloc_count()
   def cb=queues.begin(slot,true)
   def int a1=__runtime_alloc_count(), r1=__runtime_realloc_count()
   assert(cb,"independent transfer command buffer")
   assert(a1==a0 && r1==r0,"allocation-free transfer begin")
   memset(scratch,0,64)
   store64_h(scratch,copy_bytes,16)
   def ptr barrier=scratch+32
   store32(barrier,46,0) ;; VkMemoryBarrier
   store32(barrier,4096,16) store32(barrier,4096,20)
   for i in range(copies) {
      cmd_copy_buffer(cb,load64_h(src,0),load64_h(dst,0),1,scratch)
      ;; Repeated writes to the same destination require a WAW dependency.
      if i+1<copies { cmd_pipeline_barrier(cb,4096,4096,0,1,barrier,0,0,0,0) }
   }
   store64_h(scratch,384,16)
   cmd_copy_buffer(cb,load64_h(src,0),vertices.get("handle",0),1,scratch)
   ;; Host reads only the coherent diagnostic copy after the fence.
   store32(barrier,8192,20)
   cmd_pipeline_barrier(cb,4096,16384,0,1,barrier,0,0,0,0)
}

fn _intersection(dict a,dict b) int {
   max(0,min(int(a["end"]),int(b["end"]))-max(int(a["start"]),int(b["start"])))
}

fn _triple(dict g,dict c,dict t) int {
   max(0,min(min(int(g["end"]),int(c["end"])),int(t["end"]))-
      max(max(int(g["start"]),int(c["start"])),int(t["start"])))
}

fn _sample(ptr ctx,ptr src,ptr dst,any vertices,ptr scratch,bool serial,int index) int {
   def int quad_color=(index&1)==0 ? 0xff00ff00 : 0xff0000ff
   _make_quad(load64(src,16),quad_color)
   store32(load64(src,16),index+0x12345678,copy_bytes-4)
   assert(gfx.begin_frame_clear(gfx.BLACK),"render frame")
   def int gs=vks._current_frame, cs=(gs+1)%4
   gfx.set_ortho_2d(0.0,float(W),float(H),0.0)
   for i in range(rects) {
      ;; Blended full-screen quads keep the graphics queue occupied. Alternating
      ;; colors avoid a trivial constant-color workload.
      assert(gfx.draw_rect_fast(0.0,0.0,float(W),float(H),(i&1)==0 ? 0x8030c0ff : 0x80ff8030),"real render workload")
   }
   _copy_commands(cs,src,dst,vertices,scratch)
   assert(gfx.end_drawing(),"submit independent graphics frame")
   def frame=gfx.renderer_frame_stats()
   assert(int(frame.get("submitted_vertices",0))==rects*6,"all graphics work submitted")
   if serial { assert(queue_wait_idle(vks._graphics_queue)==0,"serial graphics completion") }
   ;; The second frame will consume both the copied vertex data and particles,
   ;; while the prior frame is free to render independently of those signals.
   def int a0=__runtime_alloc_count(), r0=__runtime_realloc_count()
   def bool copy_ok=queues.submit(cs,true,true)
   def int a1=__runtime_alloc_count(), r1=__runtime_realloc_count()
   assert(copy_ok,"submit native transfer")
   assert(a1==a0 && r1==r0,"allocation-free transfer submit")
   if serial { assert(queues.wait(cs,true),"serial copy completion") }
   assert(gfx.begin_frame_clear(gfx.BLACK),"following frame")
   assert(vks._current_frame==cs,"expected per-frame resource slot")
   def int a2=__runtime_alloc_count(), r2=__runtime_realloc_count()
   def bool compute_ok=particles.step(ctx,64)
   def int a3=__runtime_alloc_count(), r3=__runtime_realloc_count()
   assert(compute_ok,"submit real particle dispatch")
   assert(a3==a2 && r3==r2,"allocation-free particle dispatch")
   assert(queues.wait_stage(cs)==4 && queues.wait_stage(cs,true)==0x10000,"first consumer stage and conservative generic wait")
   if serial { assert(queues.wait(cs),"serial compute completion") }
   gfx.set_ortho_2d(0.0,512.0,512.0,0.0)
   gfx.set_unlit(true)
   vk.bind_default_texture()
   vk.set_vertex_color_mode(1)
   assert(particles.draw(ctx),"graphics consumes compute-generated vertices")
   assert(vk.draw_static_buffer_raw(vertices.get("handle",0),0,6,false,1.0,0,false),"graphics consumes transfer-copied vertices")
   gfx.request_frame_capture()
   assert(gfx.end_drawing(),"submit dependent graphics frame")
   assert(vk.wait_idle(),"collect all device work")
   assert(queues.wait(cs) && queues.wait(cs,true),"retire producer fences")
   queues.graphics_collect(gs)
   def dict g=queues.graphics_timings(gs), c=queues.timings(cs), t=queues.timings(cs,true)
   assert(g.len>0 && c.len>0 && t.len>0,"all calibrated device timestamps")
   assert(int(g["end"])>int(g["start"]) && int(c["end"])>int(c["start"]) && int(t["end"])>int(t["start"]),"nonempty timestamp intervals")
   def int gc=_intersection(g,c), gt=_intersection(g,t), ct=_intersection(c,t), all=_triple(g,c,t)
   if serial { assert(gc==0 && gt==0 && ct==0 && all==0,"serialized timestamp control") }
   print("QUEUE-OVERLAP sample",index,"serial",serial,"graphics",g,"compute",c,"copy",t,
      "intersection ticks graphics/compute",gc,"graphics/copy",gt,"compute/copy",ct,"triple",all)
   assert(memcmp(load64(src,16),load64(dst,16),copy_bytes)==0,"exact bulk copy")
   def fb=gfx.read_framebuffer()
   def ptr pixels=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(pixels,"dependent graphics capture")
   def int center=int(416*W/512)+W*int(416*H/512)
   assert(load32(pixels,center*4)==quad_color,"fresh copied quad visible after transfer semaphore")
   free(pixels)
   assert(queues.retire_graphics(cs),"both binary semaphore consumers retired")
   all
}

fn _release_mapped(ptr p) {
   def mem=load64_h(p,8)
   unmap_memory(vks._device,mem)
   destroy_buffer(vks._device,load64_h(p,0),0)
   free_memory(vks._device,mem,0)
   free(p)
}

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"Queue overlap",0,false,false,1),"native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real Vulkan, no mock")
def dict setup=queues.stats()
print("QUEUE-OVERLAP setup",setup,"particles",n,"quads",rects,"copy bytes per sample",copy_bytes*copies)
assert(queues.available() && queues.available(true),"three independent logical queues required for this hardware probe")
assert(bool(setup.get("calibrated",false)) && int(setup.get("timestamp_bits",0))==64 &&
   int(setup.get("copy_timestamp_bits",0))==64 && int(setup.get("graphics_timestamp_bits",0))==64,
   "comparable monotonic device timestamp domain")
assert(queues.queue_handle()!=queues.queue_handle(true) && queues.queue_handle()!=vks._graphics_queue &&
   queues.queue_handle(true)!=vks._graphics_queue,"three distinct native queue handles")
def ptr cpu=zalloc(n*16), result=zalloc(n*16), scratch=zalloc(96)
assert(cpu && result && scratch,"diagnostic buffers")
particles.seed(cpu,n)
def ptr ctx=particles.create(cpu,n)
assert(ctx && particles.asynchronous(ctx),"real async particle context")
def ptr src=mapped_commands(copy_bytes,1), dst=mapped_readback(copy_bytes)
assert(src && dst,"coherent transfer buffers")
memset(load64(src,16),0x6d,copy_bytes)
for i in range(copy_bytes/4096) { store32(load64(src,16),i,4096*i) }
_make_quad(load64(src,16),0xff00ff00)
def vertices=create_gpu_storage_buffer(0,384,128,queues.queue_family(true))
assert(is_dict(vertices),"shared graphics/copy vertex buffer")

;; Warm native rendering and particle code paths without mixing measured work.
assert(gfx.begin_frame_clear(gfx.BLACK),"warm frame")
assert(particles.step(ctx,1),"warm dispatch")
gfx.set_ortho_2d(0.0,512.0,512.0,0.0)
gfx.set_unlit(true)
vk.bind_default_texture()
vk.set_vertex_color_mode(1)
assert(particles.draw(ctx) && gfx.end_drawing() && vk.wait_idle(),"warm graphics")
particles.step_cpu(cpu,n,1)
def int base_compute=queues.submissions(), base_copy=queues.submissions(true)
def int base_cdeps=queues.graphics_dependencies(), base_tdeps=queues.graphics_dependencies(true)
mut int best=0
for i in range(4) {
   best=max(best,_sample(ctx,src,dst,vertices,scratch,i==0,i))
}

particles.step_cpu(cpu,n,4*64)
assert(particles.readback(ctx,result) && memcmp(cpu,result,n*16)==0,"exact final particle state")
assert(queues.submissions()-base_compute==4 && queues.graphics_dependencies()-base_cdeps==4 &&
   queues.submissions(true)-base_copy==4 && queues.graphics_dependencies(true)-base_tdeps==4,
   "both producers submitted and both semaphores consumed on every sample")
print("QUEUE-OVERLAP best triple ticks",best,"ns",float(best)*float(setup["timestamp_period"]))
assert(best>0,"at least one three-way device timestamp overlap")
particles.release(ctx)
destroy_buffer(vks._device,vertices.get("handle",0),0)
free_memory(vks._device,vertices.get("memory",0),0)
_release_mapped(src) _release_mapped(dst)
free(cpu,result,scratch)
gfx.shutdown()
print("VULKAN-QUEUE-OVERLAP-OK")
