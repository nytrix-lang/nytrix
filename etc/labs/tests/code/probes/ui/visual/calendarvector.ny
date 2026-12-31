;; Native interaction proof for date and vector widgets, including scoped
;; popup context restoration. NY_CALVEC_CAPTURE is an optional PNG prefix.
use core
use core.str as str
use core.math (abs)
use core.os.render as gfx
use core.os.render.window.consts
use core.os.render.viewer.graphics.assets.viewer as assets
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.calendar as cal
use core.os.render.viewer.interface.toolkit.vector as vector

def W=900
def H=720
mut int font=0
mut any win=0
mut list date=[2024,2,20]
mut list optional=[]
mut dict views={}
mut dict vectors={}
mut bool narrow=false
mut int hits=0

fn frame() {
   gui.prepare_input(win,float(W),float(H))
   assert(gfx.begin_frame_clear(gui.theme_color("window")))
   gfx.set_ortho_2d(0.0,float(W),float(H),0.0)
   gui.begin_frame(0,font,float(W),float(H),0.05)
   def f64 width=narrow ? 295.0 : float(W)
   assert(gui.begin_window("fixture","",0.0,0.0,width,float(H),
         {"titlebar":false,"pinned":true,"scrollable":true,"movable":false,"resizable":false}))
   gui.push_id("outer")
   if !narrow { _=gui.begin_columns([1.0,1.0],16.0) }
   date=cal.picker("date","Bounded date",date,views,[2024,2,15],[2024,3,7],false,[2024,2,29])
   optional=cal.picker("optional","Optional date",optional,views,[2024,1,1],[2024,12,31],true,[2024,2,29])
   if !narrow { gui.end_columns() }
   if gui.button("sentinel","Context sentinel") { hits+=1 }
   vector.draw_demo(vectors)
   gui.pop_id()
   gui.end_window()
   gui.end_frame()
   gfx.request_frame_capture()
   assert(gfx.end_frame())
}

fn find(str suffix,bool popup=false) dict {
   for w in gui.accessibility_tree().get("children",[]) {
      def str wid=to_str(w.get("id",""))
      if popup!=str.startswith(wid,"window:~") { continue }
      for node in w.get("children",[]) {
         def str id=to_str(node.get("id",""))
         if str.endswith(id,suffix) { return node }
      }
   }
   {}
}

fn down(f64 x,f64 y) {
   _=gui.feed_event(EVENT_MOUSE_POS_CHANGED,{"x":x,"y":y})
   assert(gui.feed_event(EVENT_MOUSE_BUTTON_PRESSED,{"button":0,"x":x,"y":y}),"pointer owned")
   frame()
}

fn move(f64 x,f64 y) {
   _=gui.feed_event(EVENT_MOUSE_POS_CHANGED,{"x":x,"y":y})
   frame()
}

fn up(f64 x,f64 y) {
   _=gui.feed_event(EVENT_MOUSE_BUTTON_RELEASED,{"button":0,"x":x,"y":y})
   frame()
}

fn click(str suffix,bool popup=false) {
   def node=find(suffix,popup)
   assert(node.len>0,"visible "+suffix)
   def r=node["bounds"]
   def f64 x=float(r[0])+float(r[2])*0.5,y=float(r[1])+float(r[3])*0.5
   down(x,y) up(x,y) frame()
}

fn activate(str suffix,bool popup=false,str action="activate",any value=nil) {
   def node=find(suffix,popup)
   assert(node.len>0 && gui.accessibility_action(node["id"],action,value),"accessible "+suffix+" "+action)
   frame() frame()
}

fn key(int k) {
   assert(gui.feed_event(EVENT_KEY_PRESSED,{"key":k,"mods":0}),"owned keyboard")
   frame()
}

fn close_to(f64 a,f64 b) bool { abs(a-b)<0.0001 }

fn context_ok() {
   def n=find("outer/sentinel")
   assert(n.get("id","")=="fixture::outer/sentinel","outer scoped identity after popup")
   assert(find("outer/date/open").len>0 && find("outer/optional/open").len>0,"distinct picker ids")
}

@effects(all)
fn capture(str name) {
   def str prefix=to_str(__env_get("NY_CALVEC_CAPTURE"))
   if prefix!="" { assert(gfx.snapshot(prefix+"-"+name+".png"),"capture "+name) }
}

@effects(all)
fn run() {
   assert(cal.valid(cal.today_utc()),"actual civil date")
   def int order=cal.compare([2024,2,29],[2024,3,1])
   assert(order<0,"date comparison")
   assert(cal.format(cal.shift_month([2024,1,31],1))=="2024-02-29","leap day")
   assert(cal.format(cal.shift_month([9999,12,31],1))=="9999-12-31","last year")
   assert(cal.month_cells(2024,2).len==42,"six weeks")
   assert(!vector.valid_range([0.0,0.0],[1.0,0.0],2),"zero-width axis")
   assert(!vector.valid_range([-1.0e308,0.0],[1.0e308,1.0],2),"overflowing range")
   assert(vector.project([],[]).len==0 && vector.unproject([0.0,0.0,0.0,1.0],[1.0,1.0]).len==0,"invalid projection")
   def p=vector.project([10.0,20.0,80.0,60.0],[0.2,0.7],0.6,15.0)
   def uv=vector.unproject([10.0,20.0,80.0,60.0],p,0.6,15.0)
   assert(close_to(float(uv[0]),0.2) && close_to(float(uv[1]),0.7),"projection inverse")
   assert(gfx.set_backend_type(gfx.BACKEND_GL) && gfx.init_window(W,H,"Calendar and vector native proof",0,false,false,1),"OpenGL")
   assert(gfx.get_active_backend()==int(gfx.BACKEND_GL),"no fallback")
   win=gfx.get_active_window()
   gui.reset_state() gui.set_headless_input(true) gui.set_enabled(true) gui.set_dense(true)
   assert(gui.set_theme("Graphite Studio"))
   gui.set_scale(1.0)
   font=gfx.font_load_first(assets.UI_FONT_CANDIDATES,14)
   def small=gfx.font_load_first(assets.UI_FONT_CANDIDATES,12)
   assert(font>0 && small>0,"native fonts")
   gui.set_fonts(font,font,small)
   frame() frame()
   context_ok()
   click("outer/date/open")
   assert(gui.any_popup_open() && find("::day29",true).len>0,"pointer opened leap month")
   assert(find("::day14",true).get("disabled",false) && !find("::day15",true).get("disabled",true),"minimum date")
   assert(find("::prev",true).get("disabled",false),"minimum month")
   assert(find("::day20",true).get("selected",false),"selected date")
   context_ok()
   capture("february")
   click("::day14",true)
   assert(cal.format(date)=="2024-02-20" && gui.any_popup_open(),"disabled date does not commit")
   click("::next",true)
   assert(cal.format(date)=="2024-02-20" && !find("::day7",true).get("disabled",true),"next month does not commit")
   assert(find("::day8",true).get("disabled",false) && find("::next",true).get("disabled",false),"maximum date/month")
   click("::day7",true)
   assert(cal.format(date)=="2024-03-07" && !gui.any_popup_open(),"pointer date commit")
   context_ok()
   click("outer/date/open")
   click("::cancel",true)
   assert(cal.format(date)=="2024-03-07" && !gui.any_popup_open(),"cancel preserves date")
   click("outer/optional/open")
   click("::today",true)
   assert(cal.format(optional)=="2024-02-29","today supplied by host")
   click("outer/optional/open")
   click("::clear",true)
   assert(optional.len==0 && !gui.any_popup_open(),"optional clear")
   context_ok()
   click("outer/sentinel")
   assert(hits==1,"following context receives pointer")
   def xy=find("outer/xy/xy")["bounds"]
   def f64 x=float(xy[0]),y=float(xy[1]),w=float(xy[2]),h=float(xy[3])
   down(x+w*0.25,y+h*0.25)
   assert(close_to(float(vectors["xy"][0]),-0.5) && close_to(float(vectors["xy"][1]),0.5),"plane absolute pointer")
   move(x+w*1.1,y-h*0.1) up(x+w*1.1,y-h*0.1)
   assert(close_to(float(vectors["xy"][0]),1.0) && close_to(float(vectors["xy"][1]),1.0),"captured drag clamps outside")
   activate("outer/xy/xy",false,"focus")
   key(KEY_HOME)
   assert(close_to(float(vectors["xy"][0]),0.0) && close_to(float(vectors["xy"][1]),0.0),"keyboard centers actual XY")
   key(KEY_LEFT)
   assert(close_to(float(vectors["xy"][0]),-0.02),"keyboard axis step")
   activate("outer/xyz/Z",false,"set_value",0.2)
   assert(close_to(float(vectors["xyz"][2]),0.2),"depth axis")
   def r=find("outer/xyz/xy")["bounds"]
   def f64 px=float(r[0])+float(r[2])*0.75,py=float(r[1])+float(r[3])*0.75
   down(px,py) up(px,py)
   assert(close_to(float(vectors["xyz"][0]),0.75) && close_to(float(vectors["xyz"][1]),0.25) && close_to(float(vectors["xyz"][2]),0.2),"actual projected depth plane")
   capture("vector")
   narrow=true
   frame() frame()
   def small_rect=find("outer/xy/xy")["bounds"]
   assert(float(small_rect[0])>=0.0 && float(small_rect[0])+float(small_rect[2])<=295.0,"narrow plane within parent")
   click("outer/date/open")
   assert(gui.any_popup_open(),"narrow popup reachable")
   capture("narrow")
   key(KEY_ESCAPE)
   assert(!gui.any_popup_open(),"Escape closes popup")
   gfx.shutdown()
   print("CALENDAR-VECTOR-NATIVE-OK")
}

run()
