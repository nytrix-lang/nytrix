;; Native GPU particle bench lab. NY_PARTICLES_CPU=1 forces the deterministic CPU
;; simulation/ordinary graphics fallback. NY_PARTICLES_FRAMES=N bounds runs.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.compute.particles as particles
use core.os.render.window as win

def int count=4096
def int limit=int(common.env_trim("NY_PARTICLES_FRAMES").len>0 ? int(common.env_trim("NY_PARTICLES_FRAMES")) : 0)
def capture=common.env_trim("NY_PARTICLES_CAPTURE")
def window=gfx.init_window(512,512,"Particles | GPU compute or CPU fallback",0,false,false,1)
assert(window,"graphics backend")
def ptr state=zalloc(count*16)
assert(state,"particle state allocation")
particles.seed(state,count)
mut ptr ctx=0

if !common.env_truthy("NY_PARTICLES_CPU") && gfx.get_active_backend()==int(gfx.BACKEND_VK) {
   ctx=particles.create(state,count)
}

print(ctx ? (particles.asynchronous(ctx) ? "PARTICLES GPU async compute" : "PARTICLES GPU graphics-queue compute") : "PARTICLES CPU fallback")
mut int frame=0
while !gfx.window_should_close(window) && (limit<=0 || frame<limit) {
   if ctx {
      if !particles.asynchronous(ctx) { assert(particles.step(ctx,1),"compute update") }
   } else { particles.step_cpu(state,count,1) }
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin particle frame")
   if ctx && particles.asynchronous(ctx) { assert(particles.step(ctx,1),"async compute update") }
   gfx.set_ortho_2d(0.0,256.0,256.0,0.0)
   gfx.set_unlit(true)
   if ctx {
      vk.bind_default_texture()
      vk.set_vertex_color_mode(1)
      assert(particles.draw(ctx),"GPU native vertex draw")
   } else {
      for i in range(count) {
         def int o=i*16
         gfx.draw_rect(float(load32(state,o)+1),float(load32(state,o+4)+1),3.0,3.0,gfx.WHITE)
      }
   }
   if capture.len>0 && (limit<=0 || frame+1==limit) { gfx.request_frame_capture() }
   assert(gfx.end_frame(),"submit particle frame")
   frame+=1
   if capture.len>0 && (limit<=0 || frame==limit) {
      assert(gfx.snapshot(capture),"capture particle frame")
      break
   }
}

if ctx { particles.release(ctx) }
free(state)
gfx.shutdown()
print("PARTICLES-LAB-OK frames="+to_str(frame))
