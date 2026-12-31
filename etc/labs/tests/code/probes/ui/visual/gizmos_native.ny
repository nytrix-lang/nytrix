;; Native raster and real GUI event regression for the two reusable gizmos.
;; NY_GIZMO_TEST_BACKEND=vk selects Vulkan; otherwise use OpenGL.
use core
use core.os (env,file_write)
use core.common as common
use core.math (abs)
use core.math.parse.img.png as png
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.gizmo as gizmo
use core.os.render.viewer.interface.toolkit.viewgizmo as vg
use core.os.render.viewer.graphics.geometry.matrix as m
use core.os.render.window.consts as key

def int W=1000,H=500
def str prefix=common.env_trim("NY_GIZMO_TEST_OUTPUT")

@effects(all)
fn frame(dict view,dict transform,str capture="") {
   gui.prepare_input(0,float(W),float(H))
   assert(gfx.begin_frame_clear(gui.theme_color("bg_canvas")),"begin frame")
   gfx.set_ortho_2d(0.0,float(W),float(H),0.0)
   gui.begin_frame(0,0,float(W),float(H))
   def opts={"pinned":true,"movable":false,"resizable":false,"closable":false,"scrollable":false}
   if gui.begin_window("view","View orientation",12.0,12.0,380.0,476.0,opts) { vg.draw_demo(view) }
   gui.end_window()
   if gui.begin_window("transform","Transform",404.0,12.0,584.0,476.0,opts) { gizmo.draw_demo(transform) }
   gui.end_window()
   gui.end_frame()
   if capture!="" { gfx.request_frame_capture() }
   assert(gfx.end_frame(),"present")
   if capture!="" {
      def dict fb=gfx.read_framebuffer()
      def int w=int(fb.get("width",0))
      def int h=int(fb.get("height",0))
      def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
      assert(p && w==W && h==H,"native framebuffer")
      def int count=w*h*4
      def ptr data=bytes_new_raw(count+1)
      assert(data,"capture bytes")
      memcpy(data,p,count)
      free(p)
      mut int i=3
      while i<count { store8(data,255,i) i+=4 }
      def encoded=png.encode({"width":w,"height":h,"channels":4,"data":init_str(data,count)})
      assert(is_str(encoded) && is_ok(file_write(capture,encoded)),"save native capture")
   }
}

fn bounds(str id) list {
   for panel in gui.accessibility_tree().get("children",[]) {
      for node in panel.get("children",[]) {
         if node.get("id","")==id { return node.get("bounds",[]) }
      }
   }
   []
}

fn move(f64 x,f64 y) { _=gui.feed_event(key.EVENT_MOUSE_POS_CHANGED,{"x":x,"y":y}) }

fn down(dict view,dict transform,f64 x,f64 y) { move(x,y) _=gui.feed_event(key.EVENT_MOUSE_BUTTON_PRESSED,{"button":0,"x":x,"y":y}) frame(view,transform) }

fn up(dict view,dict transform,f64 x,f64 y) { move(x,y) _=gui.feed_event(key.EVENT_MOUSE_BUTTON_RELEASED,{"button":0,"x":x,"y":y}) frame(view,transform) }

fn activate(dict view,dict transform,str id) {
   assert(gui.accessibility_action(id,"activate"),"activate "+id)
   frame(view,transform)
}

fn run() {
   def dict view={}
   def dict transform={}
   assert(gfx.set_backend_type(to_str(env("NY_GIZMO_TEST_BACKEND"))=="vk" ? gfx.BACKEND_VK : gfx.BACKEND_GL))
   assert(gfx.init_window(W,H,"Native gizmos",0,false,false,1),"native window")
   assert(int(gfx.get_active_backend())==int(to_str(env("NY_GIZMO_TEST_BACKEND"))=="vk" ? gfx.BACKEND_VK : gfx.BACKEND_GL),"actual renderer")
   defer { gfx.shutdown() }
   gui.reset_state()
   gui.set_enabled(true)
   gui.set_headless_input(true)
   gui.set_scale(1.0)
   def int font=gfx.font_load_first(["/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf","etc/assets/fonts/quantico.ttf"],15)
   assert(font>=0,"font")
   gui.set_fonts(font,font,font)
   frame(view,transform) frame(view,transform,prefix!="" ? prefix+"-initial.png" : "")
   def list vr=bounds("view::view_orientation")
   assert(vr.len==4,"view canvas bounds")
   def dict geo=vg.geometry(view["view_camera"],vr)
   def list tips=geo["tips"]
   mut f64 tx=0.0
   mut f64 ty=0.0
   for raw in tips {
      def dict tip=raw
      if int(tip["id"])==5 {
         tx=float(tip["x"])
         ty=float(tip["y"])
      }
   }
   assert(vg.pick(view["view_camera"],vr,tx,ty)==5,"visible front tip: "+to_str([vr,view["view_camera"],tx,ty,vg.pick(view["view_camera"],vr,tx,ty)]))
   down(view,transform,tx,ty) up(view,transform,tx,ty)
   assert(abs(float(view["view_camera"][6]))<0.0001,"tip selects actual front camera")
   down(view,transform,tx,ty) move(tx+36.0,ty+24.0) frame(view,transform) up(view,transform,tx+36.0,ty+24.0)
   assert(abs(float(view["view_camera"][6]))>1.0,"drag orbits actual camera")
   activate(view,transform,"view::view_reset")
   assert(abs(float(view["view_camera"][6])-35.0)<0.0001,"reset orientation")
   activate(view,transform,"view::view_axis_3")
   assert(abs(float(view["view_camera"][7])+90.0)<0.0001,"accessible +Y selection")
   activate(view,transform,"view::view_reset")
   def list tr=bounds("transform::transform_canvas")
   assert(tr.len==4,"transform canvas bounds")
   def f64 x=float(tr[0])+float(tr[2])*0.5
   def f64 y=float(tr[1])+float(tr[3])*0.5
   down(view,transform,x,y) move(x+30.0,y-18.0) frame(view,transform) up(view,transform,x+30.0,y-18.0)
   assert(abs(m.mat4_get(transform["transform_matrix"],0,3))+abs(m.mat4_get(transform["transform_matrix"],1,3))+abs(m.mat4_get(transform["transform_matrix"],2,3))>0.01,"GUI drag moves matrix")
   activate(view,transform,"transform::transform_reset")
   assert(abs(m.mat4_get(transform["transform_matrix"],0,3))<0.0001,"GUI reset")
   activate(view,transform,"transform::transform_mode#tab1")
   assert(int(transform["transform_mode"])==1,"rotate mode")
   frame(view,transform,prefix!="" ? prefix+"-rotate.png" : "")
   activate(view,transform,"transform::transform_mode#tab2")
   assert(int(transform["transform_mode"])==2,"scale mode")
   frame(view,transform,prefix!="" ? prefix+"-scale.png" : "")
   print("NATIVE-GIZMOS-OK")
}

run()
