;; Real Vulkan dispatch through the Nytrix pipeline, no external C executable.
use core
use core.os.render as gfx
use core.os.render.backend.vk.compute.triangles as raster

fn triangle(ptr p,int ax,int ay,int bx,int by,int cx,int cy,f64 depth,int rgba) {
   store32(p,ax*256,0) store32(p,ay*256,4)
   store32(p,bx*256,8) store32(p,by*256,12)
   store32(p,cx*256,16) store32(p,cy*256,20)
   store32_f32(p,depth,24) store32_f32(p,depth,28) store32_f32(p,depth,32)
   store32(p,rgba,36)
}

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(64,64,"Compute raster",0,false,false,1),"Vulkan init")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real Vulkan")
def ptr ctx=raster.create(64,64,5)
assert(ctx,"compute pipeline created")
def ptr t=raster.triangles(ctx), p=raster.pixels(ctx)
triangle(t,2,2,10,2,2,10,0.25,0xff0000ff)
triangle(t+40,2,2,10,2,2,10,0.25,0xff00ff00)
triangle(t+80,10,2,10,10,2,10,0.25,0xffff0000)
triangle(t+120,16,2,24,2,16,10,0.5,0xff00ffff)
triangle(t+160,32,2,40,2,32,10,0.75,0xffffffff)
for mode in range(2) {
   for i in range(4096) {
      store32_f32(p,0.5,i*4) store32_f32(p,0.5,16384+i*4)
      store32(p,0xffffffff,32768+i*4) store32(p,0xff884422,49152+i*4)
   }
   assert(raster.dispatch_sync(ctx,0,5,mode==1),"actual Vulkan dispatch")
   mut int owners=0
   for y in range(64) {
      for x in range(64) {
         def int i=y*64+x
         def bool square=x>=2 && x<10 && y>=2 && y<10
         def bool half=x>=16 && x<24 && y>=2 && y<10 && x+y<25
         def int color=square ? (x+y<11 ? (mode==1 ? 0xff00ff00 : 0xff0000ff) : 0xffff0000) : (half && mode==1 ? 0xff00ffff : 0xff884422)
         assert(load32(p,49152+i*4)==color,"pixel ownership")
         assert(load32_f32(p,16384+i*4)==(square ? 0.25 : 0.5),"depth")
         if load32(p,32768+i*4)!=0xffffffff { owners+=1 }
      }
   }
   assert(owners==(mode==1 ? 92 : 64),"exact compute owned pixel count")
   print("COMPUTE-RASTER",mode,"owners",owners,"pixels",4096)
}

raster.release(ctx)
gfx.shutdown()
print("VULKAN-NY-SMALL-TRIANGLES-OK")
