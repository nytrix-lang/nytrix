use core
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.compute.particles as particles
use core.os.render.backend.vk.compute.queues as async_queue

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(256,256,"GPU particles",0,false,false,1),"Vulkan init")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real Vulkan")
def int n=257
def ptr cpu=zalloc(n*16), result=zalloc(n*16), expected=zalloc(65536)
particles.seed(cpu,n)
def ptr ctx=particles.create(cpu,n)
assert(ctx,"device-local particle pipeline")
print("GPU-PARTICLES async",particles.asynchronous(ctx))
def int prior_submissions=async_queue.submissions(), prior_dependencies=async_queue.graphics_dependencies()
for i in range(9) {
   def int steps=i+1
   particles.step_cpu(cpu,n,steps)
   if !particles.asynchronous(ctx) { assert(particles.step(ctx,steps),"compute dispatch") }
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin render")
   if particles.asynchronous(ctx) {
      def int a0=__runtime_alloc_count(), r0=__runtime_realloc_count()
      def bool submitted=particles.step(ctx,steps)
      def int a1=__runtime_alloc_count(), r1=__runtime_realloc_count()
      assert(submitted,"async compute dispatch")
      assert(a1==a0 && r1==r0,"allocation-free async particle dispatch")
   }
   gfx.set_ortho_2d(0.0,256.0,256.0,0.0)
   gfx.set_unlit(true)
   vk.bind_default_texture()
   vk.set_vertex_color_mode(1)
   assert(particles.draw(ctx),"native vertex consumption")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   assert(particles.readback(ctx,result) && memcmp(cpu,result,n*16)==0,"exact deterministic GPU state")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"capture")
   def ptr pixels=fb.get("data")
   memset(expected,0,65536)
   for k in range(n) {
      def int x=load32(cpu,k*16)+1, y=load32(cpu,k*16+4)+1
      for dy in range(3) { for dx in range(3) { store8(expected,1,(y+dy)*256+x+dx) } }
   }
   mut int lit=0
   for j in range(65536) {
      def bool on=(load32(pixels,j*4)&0xffffff)!=0
      if on { lit+=1 }
      assert(on==bool(load8(expected,j)),"CPU oracle framebuffer coverage")
   }
   assert(lit>100,"computed vertices visible")
   print("GPU-PARTICLES",i,"state bytes",n*16,"lit pixels",lit)
   free(pixels)
}

def int submitted=async_queue.submissions()-prior_submissions
def int consumed=async_queue.graphics_dependencies()-prior_dependencies
assert(submitted==(particles.asynchronous(ctx) ? 9 : 0) && consumed==submitted,"graphics waited on every async submission")
print("GPU-PARTICLES queue family",async_queue.queue_family(),"submissions",submitted,"graphics dependencies",consumed)
particles.release(ctx)
free(cpu,result,expected)
gfx.shutdown()
print("VULKAN-PARTICLES-OK")
