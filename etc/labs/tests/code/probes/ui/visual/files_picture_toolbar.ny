;; Native visual proof of the shared Manager/editor image preview. Use an
;; isolated display and a synthetic image via NY_PICTURE_TEST_FILE.
use core
use core.common as common
use core.math (abs,max)
use core.os (ticks,msleep)
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.apps.files.preview.panel as panel
use core.os.render.viewer.base.host.runtime as runtime
use core.os.render.window.consts as key

def int w=common.env_int_clamped("NY_PICTURE_TEST_WIDTH",1000,178,1920)
def int h=common.env_int_clamped("NY_PICTURE_TEST_HEIGHT",700,320,1080)
def f64 z=common.env_trim("NY_PICTURE_TEST_SCALE")=="1.5" ? 1.5 : 1.0
def str proof=common.env_trim("NY_PICTURE_TEST_PROOF")
def str file=common.env_trim("NY_PICTURE_TEST_FILE")
def int backend=common.env_trim("NY_PICTURE_TEST_BACKEND")=="vk" ? gfx.BACKEND_VK : gfx.BACKEND_GL
assert(file!="" && proof!="","private image and capture directory")
assert(gfx.set_backend_type(backend),"requested backend")
def win=gfx.init_window(w,h,"Image toolbar native test",0,false,false,1)
assert(win && gfx.get_active_backend()==backend,"real requested renderer")
gui.reset_state()
gui.set_enabled(true)
gui.set_dense(true)
gui.set_headless_input(true)
gui.set_scale(z)
assert(gui.set_theme("dark"),"palette")
def list fonts=runtime.studio_fonts(["etc/assets/fonts/jetbrains.ttf","etc/assets/fonts/maplemono.ttf"],z)
assert(fonts.len==2,"native fonts")
gui.set_fonts(int(fonts[0]),int(fonts[0]),int(fonts[1]))
def dict host=panel.create()
def dict p=host["preview"]
panel.request(host,file)
def int deadline=ticks()+10000000000
while panel.busy(host) && ticks()<deadline {
   panel.prepare(host,false)
   msleep(2)
}

assert(!panel.busy(host) && p["result"].get("kind")=="Image","real image decode")

@effects(all)
fn frame(str capture="") {
   panel.prepare(host,true)
   gui.prepare_input(0,float(w),float(h))
   assert(gfx.begin_frame_clear(gui.theme_color("bg_canvas")),"begin frame")
   gfx.set_ortho_2d(0.0,float(w),float(h),0.0)
   gui.begin_frame(0,int(fonts[0]),float(w),float(h))
   assert(gui.begin_window("picture","Image preview",0.0,0.0,float(w),float(h),{"titlebar":false,"pinned":true,"movable":false,"resizable":false,"scrollable":false}),"shared preview pane")
   panel.draw(host,"assetViewer")
   gui.end_window()
   gui.end_frame()
   if capture!="" { _=gfx.request_frame_capture() }
   assert(gfx.end_frame(),"present frame")
   if capture!="" { assert(gfx.snapshot(proof+"/"+capture+".png"),"snapshot "+capture) }
}

fn node(str id) dict {
   def tree=gui.accessibility_tree()
   def str want="picture::assetViewer/picture_"+id
   for root in tree.get("children",[]) {
      for raw in root.get("children",[]) {
         if raw.get("id","")==want { return raw }
      }
   }
   return dict(0)
}

fn activate(str id) {
   def dict n=node(id)
   assert(to_str(n.get("id",""))!="","visible action "+id)
   assert(gui.accessibility_action(to_str(n["id"]),"activate"),"activate "+id)
   frame()
   frame()
}

fn check() {
   for id in ["fit","actual","out","zoom","in","alpha"] {
      def dict n=node(id)
      def list b=n.get("bounds",[])
      assert(b.len==4 && float(b[0])>=0.0 && float(b[1])>=0.0 && float(b[0])+float(b[2])<=float(w)+0.01 && float(b[1])+float(b[3])<=float(h)+0.01,"onscreen "+id)
   }
   def list lo=node("out")["bounds"],mid=node("zoom")["bounds"],hi=node("in")["bounds"]
   assert(abs(float(lo[1])-float(mid[1]))<0.01 && abs(float(mid[1])-float(hi[1]))<0.01,"zoom remains grouped")
   assert(node("zoom").get("value")==p["pictureView"]["zoom_readout"],"semantic actual zoom")
}

frame()
frame("fit")
assert(int(p["texture"])>0 && !p["result"].contains("renderError"),"native texture")
def dict view=p["pictureView"]
check()
assert(float(view["viewport"][3])>30.0,"usable image canvas")
activate("actual")
assert(abs(float(view["slots"]["scale"])-1.0)<0.0001 && view["zoom_readout"]=="100%","actual size and readout")
frame("actual")
activate("in")
assert(view["zoom_readout"]=="125%","zoom increment")
frame("zoom")
activate("out")
assert(view["zoom_readout"]=="100%","zoom decrement")
activate("alpha")
assert(bool(view["alpha"]) && int(view["alphaTexture"])>0,"native alpha texture")
frame("alpha")
activate("alpha")
activate("fit")
assert(bool(view["fit"]) && abs(float(view["panX"]))<0.01 && abs(float(view["panY"]))<0.01,"fit resets pan")
check()
frame("restored")
panel.close(host)
_=runtime.retire_fonts(fonts,[])
_=icons.clear_cache()
gfx.shutdown()
print("FILES-PICTURE-TOOLBAR-NATIVE-OK "+to_str(w)+"x"+to_str(h)+" scale="+to_str(z))
