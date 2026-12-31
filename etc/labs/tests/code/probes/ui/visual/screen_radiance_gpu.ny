;; NY_UI_SCREEN_RADIANCE=1 NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; build/release/ny-full --run=jit --no-progress etc/labs/tests/code/probes/ui/visual/screen_radiance_gpu.ny
use core
use core.math (sqrt)
use core.math.physics.bvh as tri
use core.os.render as gfx
use core.os.render.viewer.graphics.trace.buckets as bucket

fn finish(ptr job,int limit) {
   mut n=0
   while bucket.next(job) { n+=1 assert(n<limit,"bounded renderer progress") }
   assert(bucket.finished(job) && bucket.filter_ready(job),"actual renderer completed")
}

fn capture(ptr job,int texture,int expected,str label) {
   assert(gfx.texture_update_rgba(texture,32,16,bucket.pixels(job)),"upload actual renderer pixels")
   assert(gfx.begin_frame_clear(gfx.BLACK),"native frame")
   gfx.set_ortho_2d(0.0,128.0,0.0,64.0)
   gfx.set_unlit(true)
   assert(gfx.draw_rect_tex_uv(0.0,0.0,128.0,64.0,texture,0.0,0.0,1.0,1.0,1.0,1.0,1.0,1.0),"preview texture")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb.get("width"))==128 && int(fb.get("height"))==64,"native capture")
   def ptr data=gfx._snapshot_data_ptr(fb.get("data"))
   assert(data,"native pixels")
   defer { free(data) }
   def value=load8(data,(32*128+32)*4+2)
   print([label,value,expected])
   assert(int(abs(value-expected))<=3,"rendered radiance cache pixel")
}

fn exercise() {
   assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
      gfx.init_window(128,64,"Adaptive screen radiance",0,false,false,1),"native Vulkan")
   assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"not mock")
   defer { gfx.shutdown() }
   def tree=tri.create(2)
   assert(tri.add(tree,-1.0,-1.0,0.5,1.0,-1.0,0.5,1.0,1.0,0.5,0x808080),"first primary triangle")
   assert(tri.add(tree,-1.0,-1.0,0.5,1.0,1.0,0.5,-1.0,1.0,0.5,0x808080),"second primary triangle")
   assert(tri.build(tree,false),"actual BVH")
   defer { tri.destroy(tree) }
   def m=[4,4,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
   def gi=bucket.create(tree,m,32,16,8,2,1,5,1,true)
   assert(gi,"GI job")
   defer { bucket.release(gi) }
   finish(gi,128)
   print(["cache stats",bucket.radiance_probes(gi),bucket.radiance_rays(gi),bucket.radiance_filled(gi)])
   assert(bucket.radiance_probes(gi)==2 && bucket.radiance_rays(gi)==128,"two 16x16 probes reused across 512 pixels")
   def raw=bucket.linear(gi)
   def result=bucket.output_linear(gi)
   assert(result!=raw && bucket.filtered(gi),"cached output selected")
   def value=tri.read_f(result,4*8+2)
   assert(value>0.15 && value<0.47,"actual incoming sky radiance")
   for y in range(16) {
      for x in range(32) {
         def i=4*(y*32+x)
         assert(float(abs(tri.read_f(result,i+2)-value))<1e-8 && tri.read_f(result,i+3)==1.0,"coarse cache shares the diffuse mip")
      }
   }
   def texture=gfx.texture_create_rgba(32,16,bucket.pixels(gi))
   assert(texture>0,"actual renderer texture")
   defer { _=gfx.texture_destroy(texture) }
   capture(gi,texture,int(255.0*sqrt(value)+0.5),"GI diffuse cache")
   assert(bucket.show_filtered(gi,false) && bucket.output_linear(gi)==raw,"ordinary raw output remains selectable")
   assert(bucket.show_filtered(gi,true),"restore cached output")
   def indirect=bucket.create(tree,m,32,16,8,1,1,7,1,true,[],false,true)
   assert(indirect,"indirect job")
   defer { bucket.release(indirect) }
   finish(indirect,128)
   def ivalue=tri.read_f(bucket.output_linear(indirect),4*8+2)
   assert(bucket.radiance_probes(indirect)==2 && float(abs(ivalue-value*128.0/255.0))<1e-8,"actual indirect AOV multiplies receiver albedo")
   capture(indirect,texture,int(255.0*sqrt(ivalue)+0.5),"Indirect cache")
   def shifted=slice(m,0,m.len)
   shifted[14]=2.0
   assert(bucket.retarget(gi,tree,shifted) && bucket.radiance_probes(gi)==0 && !bucket.filter_ready(gi),"retarget clears probe history")
   finish(gi,128)
   assert(bucket.radiance_probes(gi)==0,"offscreen retarget produces no stale probes")
   print("SCREEN-RADIANCE-GPU-OK")
}

exercise()
