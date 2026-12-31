;; Real Vulkan framebuffer evidence for the reusable inspector. Run from the
;; repository root in an isolated offscreen window; set NY_IMAGE_INSPECTOR_PROOF
;; to an absolute output PNG path. No gallery or file manager required.
use core
use core.common as common
use core.math (abs)
use core.math.parse.img as image
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.texture as ins
use core.os.render.window.consts

def int W=common.env_int_clamped("NY_IMAGE_INSPECTOR_WIDTH",800,220,1920)
def int H=common.env_int_clamped("NY_IMAGE_INSPECTOR_HEIGHT",560,400,1080)
def dict state=ins.create()

@effects(all)
fn frame(dict state,int font) {
   gui.prepare_input(0,float(W),float(H))
   assert(gfx.begin_frame_clear(gui.theme_color("bg_canvas")),"begin capture")
   gfx.set_ortho_2d(0.0,float(W),float(H),0.0)
   gui.begin_frame(0,font,float(W),float(H))
   assert(gui.begin_window("inspect","",16.0,12.0,float(W)-32.0,float(H)-24.0,{"pinned":true,"titlebar":false,"movable":false,"resizable":false,"scrollable":false}),"inspector window")
   ins.draw_demo(state)
   gui.end_window()
   gui.end_frame()
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"present capture")
}

@effects(all)
fn capture(str path,int x,int y,int expected) {
   def dict fb=gfx.read_framebuffer()
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p && int(fb.get("width"))==W && int(fb.get("height"))==H,"real Vulkan framebuffer")
   assert((load32(p,(y*W+x)*4)&0xffffff)==expected,"framebuffer matches selected source texel")
   def any data=bytes(W*H*4)
   memcpy(__ffi_untag_ptr(data),p,W*H*4)
   free(p)
   assert(is_ok(image.save({"width":W,"height":H,"channels":4,"data":data},path)),"save capture")
}

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"Native image inspector",0,false,false,1),"Vulkan renderer")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real GPU backend, no mock fallback")
gui.reset_state()
gui.set_enabled(true)
gui.set_headless_input(true)
gui.set_scale(1.0)
assert(gui.set_theme("dark"),"dark palette")
def int font=gfx.font_load_first(["/usr/share/fonts/TTF/DejaVuSans.ttf","etc/assets/fonts/jetbrains.ttf"],15)
gui.set_fonts(font,font,font)

;; The first draw can create the CPU source, never an in-frame GPU
;; resource. Prepare uploads it before the following frame.
frame(state,font)
def dict initial=state["demo_source"]
assert(int(initial["tex"])<0 && !bool(state["texture_drawn"]) && int(state["sample_step"])==1,"first frame CPU pixels")
assert(ins.prepare_demo(state),"pre-frame upload")
frame(state,font)
def dict source=state["demo_source"]
assert(int(source["tex"])>0,"real texture handle")
assert(bool(state["texture_drawn"]),"draw actual uploaded image")
def dict geo=state["geometry"]
def list rect=geo["rect"]
def f64 z=float(geo["scale"])
def f64 x=float(rect[0])+10.5*z,y=float(rect[1])+7.5*z
gui.feed_event(EVENT_MOUSE_POS_CHANGED,{"x":x,"y":y})
frame(state,font)
gui.feed_event(EVENT_MOUSE_BUTTON_PRESSED,{"button":0,"x":x,"y":y})
frame(state,font)
gui.feed_event(EVENT_MOUSE_BUTTON_RELEASED,{"button":0,"x":x,"y":y})
frame(state,font)
assert(state["selected"]==[10,7] && state["selected_rgba"]==ins.sample(source,10,7),"selected source value")
def str path=common.env_trim("NY_IMAGE_INSPECTOR_PROOF")
assert(path!="","capture path")
def list rgba=state["selected_rgba"]
def int rgb=int(rgba[0])|(int(rgba[1])<<8)|(int(rgba[2])<<16)
capture(path,int(x),int(y),rgb)

if W>=350 {
   assert(gui.accessibility_action("inspect::image_inspector/channel#tab5","activate"),"activate alpha channel tab")
   frame(state,font)
} else {
   assert(gui.accessibility_action("inspect::image_inspector/channel_compact","focus"),"focus compact channel control")
   frame(state,font)
   for i in range(5) {
      gui.feed_event(EVENT_KEY_PRESSED,{"key":KEY_DOWN,"mod":0})
      frame(state,font)
   }
}

assert(int(state["channel"])==5,"actual channel control selects alpha")
assert(!bool(state["texture_drawn"]) && int(state["sample_step"])==1,"actual alpha channel rendering")
capture(path+".alpha.png",int(x),int(y),int(rgba[3])*0x010101)
ins.cleanup_demo(state)
assert(!state.contains("demo_source"),"cleanup owns generated source only")
assert(gfx.texture_size(int(source["tex"]))==[0,0],"owned texture destroyed")
gfx.shutdown()
print("NATIVE-IMAGE-INSPECTOR-CAPTURE-OK")
