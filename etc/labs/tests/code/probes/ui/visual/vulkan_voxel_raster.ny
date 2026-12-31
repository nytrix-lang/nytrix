;; Real Vulkan box raster oracle. Odd dimensions and a non-word-aligned
;; candidate capacity exercise mask padding; then the production editor
;; attach path exercises the shared 64^3 static/dynamic lattice.
use core
use core.math (sqrt)
use core.math.physics.storage as st
use core.math.physics.bvh (write_f)
use core.os.render as gfx
use core.os.render.viewer.graphics.voxel.rays as ray
use core.os.render.viewer.graphics.voxel.scene as scene
use core.os.render.viewer.graphics.voxel.receiver as receiver
use core.os.render.backend.vk.compute.voxels as raster
use core.os.render.viewer.engine.editor.voxel as editor
use core.math.parse.3d.gltf as gltf
use core.str as str
use core.os (ticks)

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(160,128,"Voxel raster",0,false,false,1),"native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real renderer")
def cpu=ray.create(17,37)
def gpu=ray.create(17,37)
assert(cpu && gpu,"odd-sized grids")
def world=st.create(40)
assert(ray.reset(cpu,-8.5,-8.5,-8.5,1.0) && ray.reset(gpu,-8.5,-8.5,-8.5,1.0),"shared coordinates")
for i in range(17) {
   assert(ray.put_static(cpu,i,2,9,0xffbb33aa) && ray.put_static(gpu,i,2,9,0xffbb33aa),"static stripe")
}

ray.seal_static(cpu) ray.seal_static(gpu)
for i in range(37) {
   def h=st.add_body(world,st.DYNAMIC,st.BOX,-5.0+2.4*float(i%5),-4.0+2.5*float(int(i/5)%4),
      -1.0+1.6*float(int(i/20)),1.0,0.65,0.8)
   def row=st.resolve(world,h)
   def angle=0.012*float(i)
   write_f(world,row+24,angle) write_f(world,row+26,sqrt(1.0-angle*angle))
   assert(ray.put_dynamic(cpu,world,row,0xff223300+i) && ray.put_dynamic(gpu,world,row,0xff223300+i,false),"rotated overlapping boxes")
}

def ctx=raster.create(gpu)
assert(ctx && raster.run(ctx,gpu) && ray.raster_gpu(gpu),"two actual Vulkan compute dispatches")
for z in range(17) {
   for y in range(17) {
      for x in range(17) {
         assert(ray.full_index(cpu,x,y,z)==ray.full_index(gpu,x,y,z),"static byte parity")
         assert(ray.full_index(cpu,x,y,z,true)==ray.full_index(gpu,x,y,z,true),"dynamic palette byte parity")
         for scale in [2,4,8] {
            assert(ray.coarse_occupied(cpu,scale,x,y,z)==ray.coarse_occupied(gpu,scale,x,y,z),"coarse bit parity")
         }
      }
   }
}

mut seed=1234567
mut hits=0
mut seeded_hits=0
for i in range(1600) {
   seed=(seed*1664525+1013904223)&0xffffffff
   def x=float(seed%24001)/1000.0-12.0
   seed=(seed*1664525+1013904223)&0xffffffff
   def y=float(seed%24001)/1000.0-12.0
   seed=(seed*1664525+1013904223)&0xffffffff
   def z=float(seed%24001)/1000.0-12.0
   seed=(seed*1664525+1013904223)&0xffffffff
   def dx=float(seed%24001)/1000.0-12.0-x
   seed=(seed*1664525+1013904223)&0xffffffff
   def dy=float(seed%24001)/1000.0-12.0-y
   seed=(seed*1664525+1013904223)&0xffffffff
   def dz=float(seed%24001)/1000.0-12.0-z
   def a=ray.trace(cpu,x,y,z,dx,dy,dz,st.body(1+i%37))
   def b=ray.trace(gpu,x,y,z,dx,dy,dz,st.body(1+i%37))
   def f64 delta=ray.hit_time(cpu)-ray.hit_time(gpu)
   def f64 start_delta=ray.hit_start(cpu)-ray.hit_start(gpu)
   assert(a==b && ray.hit_body(cpu)==ray.hit_body(gpu) &&
      delta*delta<1e-20 && start_delta*start_delta<1e-20,"exact nearest hit from GPU raster starts")
   if a>0 { hits+=1 }
   if ray.hit_body(gpu)>0 {
      assert(ray.hit_start(gpu)>=0.0 && ray.hit_start(gpu)<=ray.hit_time(gpu),"conservative box entry")
      if ray.hit_start(gpu)>0.1 { seeded_hits+=1 }
   }
}

assert(hits>100 && seeded_hits>100 && ray.box_tests(cpu)==ray.box_tests(gpu) && ray.skipped(cpu)==ray.skipped(gpu) &&
   ray.raster_starts(cpu)==ray.raster_starts(gpu),"matching per-ray starts and traversal work")
print("VOXEL-RASTER-GPU cells="+to_str(17*17*17)+" masks="+to_str(3*17*17*17)+" rays=1600 hits="+to_str(hits)+
   " seeded hits="+to_str(seeded_hits)+" tests="+to_str(ray.box_tests(gpu))+" starts="+to_str(ray.raster_starts(gpu)))
raster.release(ctx) ray.release(cpu) ray.release(gpu) st.destroy(world)
def data=gltf.load_gltf_file("etc/labs/tests/code/probes/ui/fixtures/voxel-receiver.gltf")
def asset=own({"gltf_data":data})
assert(str.startswith(editor.command(asset,["voxel","attach","etc/labs/tests/code/probes/ui/fixtures/voxel-bridge.gltf","8","4","1"]),"Voxel asset:"),"actual editor attach")
_=editor.command(asset,["voxel","focus","1","1","0","4"])
def field=editor.scene_handle()
def count=editor.prepare()
def grid=scene.ray_grid(field)
assert(count>0 && ray.raster_gpu(grid) && ray.static_count(grid)>0 && ray.dynamic_count(grid)>0,"production shared GPU grid")
def static_cells=ray.static_count(grid)
def vertices=malloc(count*64)
memcpy(vertices,scene.vertices(field),count*64)
def cache_gpu=receiver.create(12)
def cache_cpu=receiver.create(12)
def pixels_gpu=malloc(18*12*4)
def pixels_cpu=malloc(18*12*4)
assert(receiver.reset(cache_gpu,-4.0,-2.0,-4.0,2.0),"GPU receiver reset")
for i in range(receiver.MAX_PASSES) { assert(receiver.update(cache_gpu,field,pixels_gpu),"GPU raster receiver") }
assert(scene.prepare(field,0.0,0.0,0.0,0,0,1.0,0xffffffff,true,false)==count &&
   !ray.raster_gpu(grid) && ray.static_count(grid)==static_cells,"same production CPU reference")
assert(memcmp(vertices,scene.vertices(field),count*64)==0,"exact shaded vertex parity")
assert(receiver.reset(cache_cpu,-4.0,-2.0,-4.0,2.0),"CPU receiver reset")
for i in range(receiver.MAX_PASSES) { assert(receiver.update(cache_cpu,field,pixels_cpu),"CPU receiver") }
assert(memcmp(pixels_gpu,pixels_cpu,18*12*4)==0,"exact half-resolution temporal receiver parity")
mut lit=0
for i in range(18*12) {
   if load8(pixels_gpu,4*i)+load8(pixels_gpu,4*i+1)+load8(pixels_gpu,4*i+2)>0 { lit+=1 }
}

assert(lit>0,"nonempty voxel bounce")
print("VOXEL-UNIFIED-GPU static="+to_str(static_cells)+" dynamic="+to_str(ray.dynamic_count(grid))+
   " vertices="+to_str(count)+" lit probes="+to_str(lit)+" exact temporal bytes="+to_str(18*12*4))

;; Reuse both warmed paths on the same live scene. Include submission and
;; coherent readback, not just device dispatch time.
mut cpu_ns=0
mut gpu_ns=0
mut cpu_allocs=0
mut gpu_allocs=0
mut iteration=0
while iteration<12 {
   def start_cpu=ticks()
   def int ac=int(__runtime_alloc_count())
   def ok_cpu=scene.prepare(field,0.0,0.0,0.0,0,0,1.0,0xffffffff,true,false)
   cpu_allocs+=int(__runtime_alloc_count())-ac
   cpu_ns+=ticks()-start_cpu
   assert(ok_cpu==count,"warmed CPU prepare")
   def start_gpu=ticks()
   def int ag=int(__runtime_alloc_count())
   def ok_gpu=scene.prepare(field,0.0,0.0,0.0,0,0,1.0,0xffffffff,true,true)
   gpu_allocs+=int(__runtime_alloc_count())-ag
   gpu_ns+=ticks()-start_gpu
   assert(ok_gpu==count && ray.raster_gpu(grid),"warmed GPU prepare")
   iteration+=1
}

print("VOXEL-PREPARE-WARM iterations=12 CPU us="+to_str(cpu_ns/12000)+" GPU us="+to_str(gpu_ns/12000)+
   " CPU allocs="+to_str(cpu_allocs)+" GPU allocs="+to_str(gpu_allocs))
free(vertices) free(pixels_gpu) free(pixels_cpu)
receiver.release(cache_gpu) receiver.release(cache_cpu)
editor.release() gltf.gltf_free_data(data)
gfx.shutdown()
print("VULKAN-VOXEL-RASTER-OK")
