;; Native bindless texture-array oracle, including recycled descriptor slots.
use core
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.state as vks

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(64,64,"Bindless UI",0,false,false,1),"real Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK) && vks._bindless_enabled && vks._bindless_ds,"actual descriptor indexing")
def ptr rgba=zalloc(4)
mut list ids=[], colors=[]
for i in range(16) {
   def int c=0xffff0000|((int(i/4)*85)<<8)|((i%4)*85)
   store32(rgba,c)
   def int id=gfx.texture_create_rgba(1,1,rgba,37,0)
   assert(id>0 && !ids.contains(id),"distinct texture slots")
   ids=ids.append(id) colors=colors.append(c)
}

@effects(all)
fn capture(list ids,list colors) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   gfx.set_ortho_2d(0.0,64.0,64.0,0.0)
   for i in range(16) {
      assert(gfx.draw_texture(int(ids[i]),float(i%4)*16.0,float(int(i/4))*16.0,16.0),"textured UI quad")
   }
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"framebuffer")
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p,"pixels")
   for y in range(64) {
      for x in range(64) {
         def int expected=int(colors[int(x/16)+4*int(y/16)])
         assert(load32(p,4*(x+y*64))==expected,"per-vertex descriptor index selects exact texture")
      }
   }
   free(p)
   def stats=gfx.renderer_frame_stats()
   print("BINDLESS-UI draws",stats.get("draws"),"descriptor binds",stats.get("descriptor_binds"),"pixels",4096)
   assert(int(stats.get("draws",0))==1 && int(stats.get("descriptor_binds",0))==1,"16 textures in one GPU draw and one descriptor bind")
}

capture(ids,colors)
vk.wait_idle()
def int old=int(ids[5])
assert(gfx.texture_destroy(old),"retire old texture")
store32(rgba,0xff00ff00)
def int replacement=gfx.texture_create_rgba(1,1,rgba,37,0)
assert(replacement==old,"descriptor slot actually recycled")
ids[5]=replacement colors[5]=0xff00ff00
capture(ids,colors)
vk.wait_idle()
for id in ids { assert(gfx.texture_destroy(int(id)),"release texture") }
free(rgba)
gfx.shutdown()
print("VULKAN-BINDLESS-UI-OK")
