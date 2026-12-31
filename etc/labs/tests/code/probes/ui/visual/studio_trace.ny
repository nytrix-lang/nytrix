;; Native Vulkan integration probe. Time complete sample waves with readback,
;; excluding shader compilation and the common CPU denoising pass.
use core
use core.os (ticks)
use core.os.render as gfx
use core.os.render.viewer.graphics.trace.gpu as gpu
use core.os.render.viewer.graphics.trace.buckets as bucket
use core.math.physics.bvh as tri

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(224,144,"Path tracing",0,false,false,1),"Vulkan")
print("Device",gpu.features())
def tree=tri.create(35)
assert(tri.add(tree,-2.0,-2.0,-0.5,2.0,-2.0,-0.5,2.0,2.0,-0.5,0xffffff),"receiver")
assert(tri.add(tree,-2.0,-2.0,-0.5,2.0,2.0,-0.5,-2.0,2.0,-0.5,0xffffff),"receiver")
assert(tri.add(tree,-0.8,0.4,-0.26,0.8,0.4,-0.26,0.0,1.4,-0.26,0xffffff),"caster")
for i in range(32) {
   def f64 x=2.5+float(i)
   assert(tri.add(tree,x,0.0,-0.5,x+0.9,0.0,-0.5,x,0.9,-0.5,0xff5566),"distant triangles")
}

assert(tri.build(tree,false) && tri.nodes(tree)>1,"multi-level tree")
def m=[4,4,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,-1.0,0.0,0.0,0.0,0.0,1.0]
def int w=128,h=80,spp=8
def ptr ctx=gpu.create(tree,w,h)
assert(ctx,"compute kernel")
for mode in [1,2,3,6,0,4,5,7] {
   def bool denoise=mode==0
   def cpu=bucket.create(tree,m,w,h,8,1,spp,mode,2,denoise,[],false,false,true,false,0.53)
   def vk=bucket.create(tree,m,w,h,8,1,spp,mode,2,denoise,[],false,false,true,false,0.53)
   def start=ticks()
   while !bucket.finished(cpu) && !bucket.filtering(cpu) { assert(bucket.next(cpu),"cpu sample") }
   def mid=ticks()
   for i in range(spp) { assert(gpu.advance(ctx,vk),"GPU wave") }
   def end=ticks()
   mut f64 error=0.0
   for i in range(w*h) {
      for j in range(3) {
         error+=abs(tri.read_f(bucket.linear(cpu),4*i+j)-tri.read_f(bucket.linear(vk),4*i+j))
      }
   }
   error/=float(3*w*h)
   print("pass",mode,"mean absolute error",error,"CPU ms",float(mid-start)/1e6,"GPU ms",float(end-mid)/1e6)
   assert(error<0.003,"linear image parity")
   while bucket.filtering(vk) { _=bucket.next(vk) }
   assert(bucket.finished(vk) && bucket.filtered(vk)==denoise,"finish filter")
   def camera=slice(m,0,m.len)
   camera[14]=0.5
   assert(bucket.retarget(vk,tree,camera) && gpu.advance(ctx,vk),"view reset")
   assert(tri.read_f(bucket.linear(vk),3)==1.0,"no stale samples")
   bucket.release(cpu) bucket.release(vk)
}

def ptr other=tri.create(1)
assert(tri.add(other,-3.0,-3.0,-0.5,3.0,-3.0,-0.5,0.0,3.0,-0.5,255) && tri.build(other,false),"new pose")
def ptr pose=bucket.create(tree,m,w,h,8,1,2,1)
assert(gpu.advance(ctx,pose) && gpu.upload(ctx,other) && bucket.retarget(pose,other,m,true) && gpu.advance(ctx,pose),"pose reset")
def int center=4*(w*(h/2)+w/2)
assert(tri.read_f(bucket.linear(pose),center)==1.0 && tri.read_f(bucket.linear(pose),center+1)==0.0,"new material")
bucket.release(pose)
gpu.release(ctx)
tri.destroy(other) tri.destroy(tree)
assert(gfx.shutdown(),"shutdown")
print("STUDIO-TRACE-OK")
