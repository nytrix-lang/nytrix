;; Native rendering and interaction proof for dials, actions and read-only text.
;; Run in an isolated X11 window (or mock); NY_DIAL_CAPTURE optionally saves PNG.
use core
use core.math (abs)
use core.math.parse.img as image
use core.math.parse.img.svg as svg
use core.os.render as gfx
use core.os.render.window as window
use core.os.render.window.consts
use core.os.render.viewer.graphics.assets.viewer as assets
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.interface.toolkit.dials as dials
use core.os.render.viewer.interface.toolkit.textselect as textselect
use core.os.render.viewer.apps.daw.actions as actions

def W=860
def H=650
def report="Alpha é音\nSecond π line\nThird"
mut dict state={}
mut str selected=""
mut str neighbor=""
mut bool moving=true
mut int hits=0
mut any win=0
mut int font=0

fn frame() {
   gui.prepare_input(win,float(W),float(H))
   assert(gfx.begin_frame_clear(gui.theme_color("window")))
   gfx.set_ortho_2d(0.0,float(W),float(H),0.0)
   gui.begin_frame(0,font,float(W),float(H),0.05)
   assert(gui.begin_window("dials","",0.0,0.0,float(W),float(H),
         {"titlebar":false,"pinned":true,"scrollable":false,"movable":false,"resizable":false}))
   gui.layout_row([110.0,110.0,110.0,110.0],6.0)
   _=gui.drag_int("tempo","BPM",116,0.5,40,260)
   _=gui.drag_int("swing","Swing",9,0.25,0,48)
   _=gui.drag_float("gain","Gain",0.42,0.01,0.0,1.0,2)
   _=gui.drag_int("octave","Octave",4,0.2,0,8)
   dials.draw_demo(state)
   gui.layout_row([120.0],6.0)
   if actions.button("labeled","play","Play","Play music") { hits+=1 }
   if actions.at("absolute","clip_stop","Stop clip","Stop clip",[250.0,385.0,120.0,27.0],nil,true,true,true) { hits+=10 }
   gui.text_colored("Selection test","text_dim")
   selected=textselect.select("readonly","Report",report)
   neighbor=gui.input_text("neighbor","Editable",neighbor)
   dials.spinner("moving","Motion","dots",52.0,1.0,moving)
   gui.end_window()
   gui.end_frame()
   gfx.request_frame_capture()
   assert(gfx.end_frame())
}

fn node(str id) dict {
   def tree=gui.accessibility_tree()
   for w in tree.get("children",[]) {
      for item in w.get("children",[]) {
         if item.get("id","")==id { return item }
      }
   }
   for item in tree.get("orphans",[]) {
      if item.get("id","")==id { return item }
   }
   {}
}

fn focus(str id) {
   assert(gui.accessibility_action("dials::"+id,"focus"),"focus "+id)
   frame()
}

fn key(int k,int mods=0) {
   assert(gui.feed_event(EVENT_KEY_PRESSED,{"key":k,"mods":mods}),"owned key "+to_str(k))
   frame()
}

fn character(int cp) {
   assert(gui.feed_event(EVENT_KEY_CHAR,{"char":cp}),"owned character")
   frame()
}

fn move(f64 x,f64 y) {
   _=gui.feed_event(EVENT_MOUSE_POS_CHANGED,{"x":x,"y":y})
}

fn down(f64 x,f64 y,int mods=0) {
   move(x,y)
   assert(gui.feed_event(EVENT_MOUSE_BUTTON_PRESSED,{"button":0,"x":x,"y":y,"mods":mods}),"owned pointer press")
   frame()
}

fn up(f64 x,f64 y) {
   move(x,y)
   _=gui.feed_event(EVENT_MOUSE_BUTTON_RELEASED,{"button":0,"x":x,"y":y})
   frame()
}

@effects(all)
fn capture(str path) {
   if path=="" { return }
   def fb=gfx.read_framebuffer()
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p && int(fb.get("width"))==W && int(fb.get("height"))==H,"real framebuffer")
   def data=bytes(W*H*4)
   memcpy(__ffi_untag_ptr(data),p,data.len)
   free(p)
   ;; The four compact fields used to have correct track positions and
   ;; accessible values but zero visible numeric glyphs. Sample their
   ;; centered text band, away from the border and the bottom fill track.
   for id in ["tempo","swing","gain","octave"] {
      def r=node("dials::"+id)["bounds"]
      def int x=int(float(r[0])+float(r[2])*0.25),y=int(float(r[1])+3.0)
      def int w=int(float(r[2])*0.5),h=int(float(r[3])-8.0)
      mut int ink=0
      for j in range(h) {
         for i in range(w) {
            def at=((y+j)*W+x+i)*4
            if load8(data,at)+load8(data,at+1)+load8(data,at+2)>450 { ink+=1 }
         }
      }
      assert(ink>=5,"visible numeric glyphs "+id)
   }
   assert(is_ok(image.save({"width":W,"height":H,"channels":4,"data":data},path)),"save framebuffer")
}

@effects(all)
fn run() {
   def bool mock=__env_get("NY_DIAL_BACKEND")=="mock"
   def backend=mock ? gfx.BACKEND_MOCK : gfx.BACKEND_GL
   assert(gfx.set_backend_type(backend) && gfx.init_window(W,H,"Native dial tests",0,false,false,1),"renderer")
   assert(gfx.get_active_backend()==int(backend),"no backend substitution")
   win=gfx.get_active_window()
   gui.reset_state() gui.set_enabled(true) gui.set_headless_input(true) gui.set_dense(true)
   assert(gui.set_theme("Graphite Studio"))
   gui.set_scale(1.0)
   font=gfx.font_load_first(assets.UI_FONT_CANDIDATES,14)
   def int small=gfx.font_load_first(assets.UI_FONT_CANDIDATES,12)
   assert(font>0 && small>0,"fonts")
   gui.set_fonts(font,font,small)
   for name in ["play","pause","stop","restart","record","undo","redo","loop","clip_launch","clip_stop","cut","duplicate","copy","paste","filter","waveform","modulation","routing","rack","reverse","quantize","metronome","tracker","piano_roll","automation","wave_sine","wave_square","wave_triangle","wave_saw","wave_noise","wave_pulse"] {
      def im=svg.load_path("etc/assets/images/icons/"+name+".svg",18,true)
      assert(is_dict(im) && int(im.get("width",0))==18 && int(im.get("height",0))==18,"SVG "+name)
      def sprite=icons.icon_sprite(name,18)
      assert(is_dict(sprite) && int(sprite.get("tex",-1))>=0,"texture "+name)
      def cached=icons.icon_sprite(name,18)
      assert(sprite["tex"]==cached["tex"] && sprite["uv"]==cached["uv"],"cached texture "+name)
   }
   frame() frame()
   assert(gui.animation_busy(),"moving spinner requests redraw")
   assert(node("dials::dial_steps").get("role","")=="slider","dial accessibility")
   assert(node("dials::dial_progress").get("role","")=="progressbar","progress accessibility")
   assert(node("dials::spinner_arc").get("busy",false),"spinner accessibility")
   assert(node("dials::absolute").get("role","")=="switch" && node("dials::absolute").get("checked",false),"absolute toggle accessibility")
   assert(gui.accessibility_action("dials::absolute","activate"),"absolute action")
   frame()
   assert(hits==10,"absolute action dispatched")
   assert(gui.accessibility_action("dials::dial_steps","set_value",3.7),"set stepped dial")
   frame()
   assert(float(state["dial_steps"])==4.0,"step snap")
   focus("dial_steps")
   key(KEY_RIGHT)
   assert(float(state["dial_steps"])==5.0,"step keyboard")
   key(KEY_HOME)
   assert(float(state["dial_steps"])==4.0,"reset to default")
   key(KEY_ENTER)
   character(55)
   key(KEY_ENTER)
   assert(float(state["dial_steps"])==7.0,"direct numeric entry")
   key(KEY_ENTER)
   character(57)
   key(KEY_ENTER)
   assert(float(state["dial_steps"])==7.0 && gui.editing_text(),"reject out of range")
   key(KEY_ESCAPE)
   frame()
   def r=node("dials::dial_gain")["bounds"]
   def f64 x=float(r[0])+float(r[2])*0.5,y=float(r[1])+float(r[3])*0.5
   def old=float(state["dial_gain"])
   down(x,y)
   move(x,y-20.0) frame()
   up(x,y-20.0)
   def normal=float(state["dial_gain"])-old
   assert(normal>0.08 && normal<0.17,"normal drag")
   def fine_old=float(state["dial_gain"])
   down(x,y,MOD_SHIFT)
   move(x,y-20.0) frame()
   up(x,y-20.0)
   def fine=float(state["dial_gain"])-fine_old
   assert(fine>0.0 && fine<normal*0.25,"fine drag")
   _=gui.feed_event(EVENT_KEY_RELEASED,{"key":KEY_LEFT_SHIFT,"mods":0})
   focus("wheel_horizontal")
   key(KEY_RIGHT)
   assert(float(state["wheel_horizontal"])==4.0,"wheel step")
   key(KEY_HOME)
   assert(float(state["wheel_horizontal"])==5.0,"wheel default")
   def wr=node("dials::wheel_horizontal")["bounds"]
   def f64 wx=float(wr[0])+float(wr[2])*0.5,wy=float(wr[1])+float(wr[3])*0.5
   down(wx,wy)
   move(wx+32.0,wy) frame()
   up(wx+32.0,wy)
   assert(float(state["wheel_horizontal"])==7.0,"horizontal wheel drag")
   down(wx,wy) up(wx,wy)
   down(wx,wy) up(wx,wy)
   assert(float(state["wheel_horizontal"])==5.0,"double click resets wheel")
   focus("readonly")
   assert(gui.editing_text() && node("dials::readonly").get("read_only",false),"readonly owns text focus")
   assert(!gui.accessibility_action("dials::readonly","set_value","invalid"),"readonly has no mutation action")
   key(KEY_A,MOD_CONTROL)
   assert(selected==report,"select all preserves UTF-8/newlines")
   key(KEY_C,MOD_CONTROL)
   if !mock { assert(window.get_clipboard(win)==report,"native clipboard contains exact UTF-8") }
   character(90)
   key(KEY_DELETE)
   key(KEY_X,MOD_CONTROL)
   key(KEY_V,MOD_CONTROL)
   assert(selected==report && neighbor=="" && node("dials::readonly").get("value","")==report,"readonly input cannot mutate or leak")
   key(KEY_HOME)
   key(KEY_RIGHT,MOD_SHIFT)
   assert(selected=="T","UTF-8-safe keyboard selection")
   def ro=node("dials::readonly")["bounds"]
   def line_h=gui._font_h_for(font)+3.0
   down(float(ro[0])+5.0,float(ro[1])+5.0+line_h*0.5)
   move(float(ro[0])+float(ro[2])-10.0,float(ro[1])+5.0+line_h*1.5) frame()
   up(float(ro[0])+float(ro[2])-10.0,float(ro[1])+5.0+line_h*1.5)
   assert(selected=="Alpha é音\nSecond π line","cross-line pointer selection")
   key(KEY_C,MOD_CONTROL)
   if !mock { assert(window.get_clipboard(win)==selected,"native clipboard selection") }
   capture(to_str(__env_get("NY_DIAL_CAPTURE")))
   key(KEY_TAB)
   assert(gui.focused_id()=="dials::neighbor","Tab moves to editable field")
   character(75)
   assert(neighbor=="K","editable field gets only its own input")
   state["dial_motion"]=false moving=false
   frame() frame()
   assert(!gui.animation_busy(),"reduced-motion indicators do not request frames")
   gfx.shutdown()
   print("DIALS-TEXTSELECT-NATIVE-OK")
}

run()
