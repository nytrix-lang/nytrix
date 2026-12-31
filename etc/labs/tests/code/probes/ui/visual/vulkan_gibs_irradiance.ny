;; Native Vulkan hybrid index and real material shader pixel oracle.
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; NY_UI_GIBS_CAPACITY=128 NY_UI_GIBS_INNER_HALF=2 NY_UI_GIBS=1
;; build/release/ny-full --run=aot etc/labs/tests/code/probes/ui/visual/vulkan_gibs_irradiance.ny
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.backend.vk.renderer as vr
use core.os.render.backend.vk.lighting.gibs as gibs
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.vulkan as vk

def int W=160,H=128
def list ID=mat.mat4_identity()
def list VP=mat.mat4_ortho(-1.6,1.6,-1.28,1.28,0.1,10.0)
assert(gfx.set_backend_type(gfx.BACKEND_VK),"select Vulkan")
assert(gfx.init_window(W,H,"GIBS irradiance",0,false,false,1),"native GPU")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real Vulkan backend")

fn panel(bool left,int color,bool unlit) dict {
   def ptr v=zalloc(6*64)
   def f64 x0=left ? -1.6 : 0.0, x1=left ? 0.0 : 1.6
   def f64 z0=left ? -1.3 : -2.1, z1=left ? -2.1 : -1.3
   def f64 nx=left ? 0.4472136 : -0.4472136
   def list corners=[[x0,-1.28,z0],[x1,-1.28,z1],[x1,1.28,z1],[x0,-1.28,z0],[x1,1.28,z1],[x0,1.28,z0]]
   for i in range(6) {
      def p=corners[i]
      gfx.push_vertex(v+i*64,float(p[0]),float(p[1]),float(p[2]),0.0,0.0,color,0,nx,0.0,0.8944272)
   }
   def m=gfx.mesh_create_cpu(v,6,false,{"unlit":unlit,"no_cull":true,"vc_mode":1})
   assert(is_dict(m),"panel geometry")
   m
}

def receiver=panel(true,0xff999999,false)
def red=panel(false,0xff0000ff,true)
def blue=panel(false,0xffff0000,true)

fn scene(dict emitter) {
   gfx.set_model_matrix(ID)
   assert(gfx.draw_mesh(receiver),"lit receiver")
   assert(gfx.draw_mesh(emitter),"outgoing radiance source")
}

fn frame(dict emitter,bool use_gibs) dict {
   assert(gfx.begin_frame_clear(0xff000000),"begin")
   gfx.set_view_proj(VP,true)
   gfx.set_cam_pos(0.0,0.0,0.0)
   if use_gibs {
      assert(vr.begin_geometry_pass(3),"outgoing pass")
      scene(emitter)
      assert(vr.finish_geometry_pass(),"outgoing copy")
      assert(vr.begin_geometry_pass(4),"geometry pass")
      scene(emitter)
      assert(vr.finish_geometry_pass(),"pool, index and gather")
      gfx.clear_background(0xff000000)
   }
   scene(emitter)
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb)&&int(fb.get("width",0))==W&&int(fb.get("height",0))==H,"real framebuffer")
   def ptr data=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(data,"pixel readback")
   mut int r=0,b=0,g=0
   mut int hash=2166136261
   for y in range(16,H-16) {
      for x in range(56,80) {
         def int off=4*(x+y*W)
         def int pr=load8(data,off),pg=load8(data,off+1),pb=load8(data,off+2)
         r+=pr g+=pg b+=pb
         hash=((hash^pr)*16777619)&0xffffffff
         hash=((hash^pg)*16777619)&0xffffffff
         hash=((hash^pb)*16777619)&0xffffffff
      }
   }
   free(data)
   {"hash":hash,"r":r,"g":g,"b":b}
}

;; Software drivers can take longer than the readback fence timeout to
;; compile the first material pipeline. Keep this outside the pixel oracle.
assert(gfx.begin_frame_clear(0xff000000),"warm material pipeline")
gfx.set_view_proj(VP,true)
gfx.set_cam_pos(0.0,0.0,0.0)
scene(red)
assert(gfx.end_frame(),"submit warmup")
_=vk.device_wait_idle(vks._device)
def base=frame(red,false)
def a=frame(red,true)
def stats=gibs.snapshot(true)
print("GIBS-RED",base,a,stats["active"],stats["inner"],stats["outer"],stats["gathered"])
assert(int(stats["inner"])>0 && int(stats["outer"])>0,"both spatial partitions used")
assert(int(stats["inner"])+int(stats["outer"])==int(stats["active"]),"complete index")
assert(int(stats["gathered"])>0 && int(stats["errors"])==0,"native gather completed")
mut list seen=[]
for slot in stats["indexed"] {
   assert(!seen.contains(slot),"index slot unique")
   seen=seen.append(slot)
}

assert(seen.len==int(stats["active"]),"index covers active pool")
def b=frame(blue,true)
def blue_stats=gibs.snapshot()
print("GIBS-BLUE",b,blue_stats["gathered"])
assert(int(a["r"])>int(b["r"]) && int(b["b"])>int(a["b"]),"red and blue bounce on the actual lit receiver")
assert(int(a["hash"])!=int(base["hash"]) && int(b["hash"])!=int(base["hash"]),"GIBS affects real material pixels")
def reset=frame(red,false)
print("GIBS-RESET",reset)
assert(reset["hash"]==base["hash"],"frame without capture cannot consume stale irradiance")
assert(gfx.mesh_destroy(receiver) && gfx.mesh_destroy(red) && gfx.mesh_destroy(blue),"release meshes")
gfx.shutdown()
print("GIBS-IRRADIANCE-PIXELS-OK")
