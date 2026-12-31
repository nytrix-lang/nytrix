;; Headless Vulkan regression. Set NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_UI_HEADLESS_GUI=1
;; NY_UI_OFFSCREEN_CAPTURE=1 NYTRIX_VK_ALLOW_HEADLESS=1. The broken fragment is intentional.
use core
use core.os (msleep)
use core.os.render as gfx
use core.os.render.viewer.apps.editor.preview.shader as live
use core.os.render.viewer.base.host.batch as batch

fn pixel(f64 x,bool alpha=false) int {
   batch.queue_begin_frame(gfx.BLACK)
   batch.queue_ortho(0.0,128.0,0.0,96.0)
   assert(live.queue(0.0,0.0,128.0,96.0,0.1,x,0.5,0,alpha),"queued")
   batch.queue_frame_capture()
   batch.queue_end_frame()
   def packet=batch.take_frame()
   assert(batch.draw_frame(packet)>0,"packet draw")
   batch.release_frame(packet)
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"capture")
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   def value=load32(p,4*(48*128+60))
   free(p)
   value
}

fn finish_build(int revision) list {
   for i in range(500) {
      if live.completed() { return live.poll(revision) }
      msleep(10)
   }
   panic("shader compiler timed out")
}

gfx.set_backend_type(gfx.BACKEND_VK)
assert(gfx.init_window(128,96,"Live shader",0,false,false,1),"init")
batch.set_packet_recording(true)
def good="uniform float gain;\nuniform float tint;\nvoid mainImage(out vec4 c, in vec2 f){c=vec4(gain, tint, 0.2, 1.0);}"
assert(live.start(good,1)=="" && live.pending(),"initial compile scheduled")
assert(finish_build(1)==[""],"initial compile")
assert(live.control_label(0)=="gain" && live.control_label(1)=="tint","uniform names")
def a=pixel(0.0)
def b=pixel(1.0)
assert(a!=b,"live uniform changes pixels")
assert(live.start("void mainImage(out vec4 c, in vec2 f){broken;}",2)=="","compile invalid edit")
def errors=finish_build(2)
assert(errors.len==1 && errors[0]!="","compile error")
assert(live.diagnostic_rows(errors[0])[0][1]==0,"diagnostic maps to source line")
assert(live.control_label(0)=="gain" && live.valid() && pixel(1.0)==b,"last working pipeline")
def next="void mainImage(out vec4 c, in vec2 f){c=vec4(0.0,1.0,0.0,1.0);}"
assert(live.start(next,3)=="","schedule stale build")
assert(finish_build(4)==[] && pixel(1.0)==b,"discard obsolete compile")
assert(live.start(next,4)=="" && finish_build(4)==[""],"hot reload")
assert(live.control_label(0)=="X","reset uniform names")
def c=pixel(1.0)
assert(c!=a && c!=b && pixel(1.0,true)!=c,"hot reload and alpha view change pixels")
batch.shutdown()
live.release()
gfx.shutdown()
print("EDITOR-LIVE-VULKAN-OK")
