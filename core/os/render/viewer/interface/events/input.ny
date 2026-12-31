;; Keywords: viewer input mouse keyboard pointer os ui render
;; Pointer and keyboard input state helpers shared by viewer UI surfaces.
;; References:
;; - core.os.render.window
;; - core.os.render.viewer.interface.events.keyboard
module core.os.render.viewer.interface.events.input(
   pad, pad_active, pad_info, draw_gamepad, draw_keyboard, frame, suspend,
   tool_event, tool_layout, tool_state, next_device
)

use core
use core.common as common
use core.os (ticks)
use core.os.render.window.consts
use core.os.render.viewer.base.host.cache as app_cache
use core.str as str
use core.math (clamp, max, min)
use core.os.render
use core.os.render.viewer
use core.os.render.viewer.interface.events.gamepad
use core.os.render.viewer.interface.events.keyboard
use core.os.render.viewer.interface.toolkit.widgets
use core.os.render.window
use core.os.render.window.platform.api (ACTION_REPEAT)

mut _fps_value = -1
mut _fps_text = "fps 0"
mut _pad_header_key = ""
mut _pad_header_detail = ""
mut _key_header_key = ""
mut _key_header_detail = ""
mut _mouse_key = ""
mut _mouse_detail = ""

fn pad(f64 sw, f64 sh) f64 {
   "Returns responsive outer padding for the input demo."
   min(clamp(min(sw, sh) * 0.05, 18.0, 42.0),max(0.0,min(sw,sh)*0.12))
}

fn tool_layout(f64 sw,f64 sh) list {
   "Shared framebuffer rectangles: Keyboard, Gamepad, Editor and device cycle."
   def f64 p=pad(sw,sh)
   def f64 gap=min(6.0,max(0.0,(sw-2.0*p)*0.025))
   def f64 width=max(0.0,sw-2.0*p)
   def f64 w=max(0.0,(width-2.0*gap)/3.0)
   def f64 y=min(p+66.0,max(0.0,sh-30.0))
   def f64 h=min(28.0,max(0.0,sh-y))
   [[p,y,w,h],[p+w+gap,y,w,h],[p+2.0*(w+gap),y,w,h],
      [p,y+h+6.0,width,max(0.0,min(28.0,sh-y-h-6.0))]]
}

fn next_device(list rows,int jid,int preferred=-1,bool cycle=false) int {
   "Keep a connected choice; cycle all devices, including raw controllers."
   if rows.len==0 { return -1 }
   mut int first=int(rows[0].get("jid",-1)),best=first
   for i in range(rows.len) {
      def int candidate=int(rows[i].get("jid",-1))
      if candidate==jid { return cycle ? int(rows[(i+1)%rows.len].get("jid",-1)) : jid }
      if candidate==preferred { best=candidate }
   }
   best
}

fn _framebuffer_point(any win,f64 x,f64 y,f64 sw,f64 sh) list {
   def list logical=window.size(win)
   def f64 lw=float(logical.get(0,0)),lh=float(logical.get(1,0))
   [lw>0.0 ? x*sw/lw : x,lh>0.0 ? y*sh/lh : y]
}

fn _cached_fps(int fps) str {
   if fps != _fps_value {
      _fps_value = fps
      _fps_text = "fps " + to_str(fps)
   }
   _fps_text
}

fn _header(any font_title, any font_body, str title, str detail, int fps, f64 sw, f64 pad) int {
   render.draw_text(font_title, title, pad, pad + 4.0, widgets.C_TEXT)
   render.draw_text(font_body, viewer.fit_text(detail, max(0.0,sw - pad * 2.0)), pad, pad + 38.0, widgets.C_MUTED)
   if sw > 360.0 { widgets.text_right(font_body, _cached_fps(fps), sw - pad, pad + 7.0, widgets.C_MUTED) }
   0
}

fn pad_active(any st) bool {
   "Returns whether pad active."
   if !st { return false }
   if st.get("pressed_labels", []).len > 0 { return true }
   mut i = 0
   while i < st.get("axis_count", 0) && i < 4 {
      def v = gamepad.display_axis_slot(st, i)
      if v < -0.35 || v > 0.35 { return true }
      i += 1
   }
   false
}

fn pad_info(any pad_state, list rows, int jid) dict {
   "Builds formatted gamepad diagnostic text."
   if !pad_state { return dict(0) }
   mut devices = []
   for row in rows {
      if row.get("jid", -1) != jid {
         devices = devices.append("[" + to_str(row.get("jid")) + "] " + str.str_replace(row.get("name", ""), "Wireless Controller ", ""))
      }
   }
   {
      "pad": to_str(pad_state.get("axis_count", 0)) + " axes   " + to_str(pad_state.get("button_count", 0)) +
      " buttons   " + to_str(pad_state.get("pressed_count", 0)) + " pressed",
      "mapped_axes": str.str_replace(str.str_replace(gamepad.axes_text(pad_state, 6), "mapped ", ""), "axes ", ""),
      "raw_axes": str.str_replace(gamepad.axes_text(pad_state, 8, true), "raw axes ", ""),
      "buttons": str.str_replace(gamepad.button_text(pad_state), "buttons ", ""),
      "raw_buttons": str.str_replace(gamepad.raw_button_text(pad_state, 18), "raw buttons ", ""),
      "hats": gamepad.hats_text(pad_state, pad_state.get("hat_count", 0) > 0 ? "Centered" : "-", ""),
      "devices": devices,
   }
}

fn _draw_waiting(any font_body, f64 sw, f64 sh, f64 pad) int {
   def w = max(0.0,min(sw - pad * 2.0, 440.0))
   def h = min(96.0,max(0.0,sh-pad*2.0-136.0))
   if w<44.0 || h<60.0 { return 0 }
   def x = sw * 0.5 - w * 0.5
   def y = max(pad+136.0,sh * 0.5 - h * 0.5)
   widgets.panel(font_body, x, y, w, h, "GAMEPAD", widgets.C_ACCENT)
   render.draw_text(font_body, viewer.fit_text("Connect a controller to see its inputs.", w - 36.0), x + 18.0, y + 52.0, widgets.C_TEXT)
   0
}

fn _info_line(any label, any text, f64 x, f64 y, f64 w) f64 {
   viewer.draw_text_fit(label, x, y, w, widgets.C_ACCENT)
   viewer.draw_text_fit(text, x, y + viewer.line_h(), w, widgets.C_TEXT)
   y + viewer.line_h() * 2.85
}

fn _gamepad_header(any pad_state, list rows, int jid) str {
   def name = pad_state.get("name", "Controller")
   def key = name + "|" + to_str(jid) + "|" + to_str(rows.len)
   if key != _pad_header_key {
      _pad_header_key = key
      _pad_header_detail = name + "  [" + to_str(jid) + "]"
   }
   _pad_header_detail
}

fn draw_gamepad(any font_title, any font_body, any pad_state, list rows, int jid, int fps, f64 sw, f64 sh, f64 pad, any info=0) int {
   "Draws the gamepad view with mapped and raw input state."
   if !pad_state {
      _header(font_title, font_body, "Input: gamepad", "No controller connected", fps, sw, pad)
      return _draw_waiting(font_body, sw, sh, pad)
   }
   _header(font_title, font_body, "Input: gamepad", _gamepad_header(pad_state, rows, jid), fps, sw, pad)
   def top = pad + 136.0
   def f64 inner=max(0.0,sw-2.0*pad)
   def bool wide=inner>=660.0
   def f64 height=max(0.0,sh-top-pad)
   def info_w = wide ? min(inner*0.43,480.0) : inner
   def stage_w = wide ? inner-pad-info_w : inner
   def stage_h = wide ? height : min(220.0,max(0.0,height-230.0))
   if inner<30.0 || height<20.0 { return 0 }
   viewer.begin_text()
   def bool show_pad=stage_w>=220.0 && stage_h>=140.0
   if show_pad { viewer.draw_controller(pad_state, pad, top, stage_w, stage_h) }
   def x = wide ? pad * 2.0 + stage_w : pad
   mut y = top+(wide || !show_pad ? 0.0 : stage_h+8.0)
   def lines = is_dict(info) ? info : pad_info(pad_state, rows, jid)
   def labels=[pad_state.get("mapped",false) ? "MAPPED CONTROLLER" : "RAW CONTROLLER","AXES","RAW AXES","BUTTONS","RAW BUTTONS","HATS"]
   def fields=["pad","mapped_axes","raw_axes","buttons","raw_buttons","hats"]
   for i in range(labels.len) {
      if y+2.0*viewer.line_h()>sh-pad { break }
      y=_info_line(labels[i],lines.get(fields[i],""),x,y,info_w)
   }
   def devices = lines.get("devices", [])
   if devices.len > 0 && y+2.0*viewer.line_h()<=sh-pad {
      viewer.draw_text_fit("OTHER DEVICES", x, y, info_w, widgets.C_ACCENT)
      for device in devices {
         y += viewer.line_h()
         if y + viewer.line_h() > sh - pad { break }
         viewer.draw_text_fit(device, x, y, info_w, widgets.C_MUTED)
      }
   }
   viewer.flush_text()
   0
}

fn _mouse_text(any win, list pos) str {
   def mx = int(pos.get(0, 0))
   def my = int(pos.get(1, 0))
   def l = window.mouse_down(win, 0) ? 1 : 0
   def r = window.mouse_down(win, 1) ? 1 : 0
   def m = window.mouse_down(win, 2) ? 1 : 0
   def key = to_str(mx) + "|" + to_str(my) + "|" + to_str(l) + "|" + to_str(r) + "|" + to_str(m)
   if key != _mouse_key {
      _mouse_key = key
      _mouse_detail = "mouse " + to_str(mx) + "," + to_str(my) + "  L" + to_str(l) + " R" + to_str(r) + " M" + to_str(m)
   }
   _mouse_detail
}

fn _keyboard_header(str label, any code) str {
   def key = label + "|" + to_str(code)
   if key != _key_header_key {
      _key_header_key = key
      _key_header_detail = int(code ?? 0)==0 ? "Press any key" : "Last key: " + label + " (" + to_str(code) + ")"
   }
   _key_header_detail
}

fn draw_keyboard(any win, any font_title, any font_body, any font_key, str label, any code, f64 timer, int fps, f64 sw, f64 sh, f64 pad) int {
   "Draws the keyboard view with mouse and last-key diagnostics."
   _header(font_title, font_body, "Input: keyboard", _keyboard_header(label, code), fps, sw, pad)
   def pos = window.mouse_pos(win)
   def point=_framebuffer_point(win,float(pos.get(0,0.0)),float(pos.get(1,0.0)),sw,sh)
   def f64 bottom=sh-pad-48.0
   if bottom>pad+110.0 && sw>pad*2.0+100.0 {
      if sw>=780.0 && sh>=340.0 {
         keyboard.draw_board_at(win,font_key,sw,max(1.0,sh-64.0),pad,float(point[0]),float(point[1]))
      } else {
         ;; Tiny keycaps keep their actual pressed/hover state but omit
         ;; labels that physically cannot fit their rectangles.
         def f64 scale=min((sw-2.0*pad)/keyboard.keyboard_width(),(bottom-pad-92.0)/keyboard.keyboard_height())
         def f64 start=(sw-keyboard.keyboard_width()*scale)*0.5
         mut f64 y=pad+92.0
         for row in keyboard.ROWS {
            def f64 h=float(row[0])*scale
            mut f64 x=start
            for item in row[1] {
               def f64 w=float(item[1])*scale
               def bool enabled=int(item[0])!=consts.KEY_NULL
               def bool down=enabled && window.key_down(win,int(item[0]))
               def bool hover=enabled && widgets.hit(float(point[0]),float(point[1]),x,y,w,h)
               render.draw_rect(x,y,w,h,down ? widgets.C_KEY_DOWN : (hover ? widgets.C_KEY_HOVER : widgets.C_KEY_IDLE))
               render.draw_rect_lines(x,y,w,h,widgets.C_LINE,1.0)
               if h>=17.0 && widgets.text_w(font_key,item[2])+4.0<=w {
                  render.draw_text(font_key,item[2],x+2.0,y+1.0,widgets.C_TEXT)
               }
               x+=w+keyboard.KEY_GAP*scale
            }
            y+=h+keyboard.KEY_GAP*scale
         }
      }
   }
   if bottom>=pad+92.0 {
      render.draw_text(font_body,viewer.fit_text(_mouse_text(win,pos),sw-2.0*pad),pad,bottom,widgets.C_MUTED)
      if timer>0.0 { render.draw_text(font_body,"Pressed",pad,bottom+24.0,widgets.C_KEY_DOWN) }
   }
   0
}

#main {
   assert(!pad_active(0), "empty pad is inactive")
   assert(pad(1040.0, 620.0) > 0.0, "input pad")
   print("✓ core.os.render.viewer.interface.events.input self-test passed")
}

;; Borrow the editor window, clock and fonts. Keep sampling independent of
;; drawing so a short press can invalidate a previously idle frame.
mut active = "keyboard"
mut last_key = "-"
mut last_code = consts.KEY_NULL
mut last_key_timer = 0.0
mut last_pad_sig = ""
mut press_until = []
mut lit_buttons = 0
mut any pad_state_cache = 0
mut pad_state_jid = -1
mut pad_state_changed = false
mut next_pad_sample_ticks = 0
mut pad_info_cache = own(dict(0))
mut pad_info_sig = ""
mut draw_rows = []
mut int draw_jid = -1
mut int selected_jid = -1
mut int draw_fps = 0
mut f64 draw_w = 0.0
mut f64 draw_h = 0.0
def PAD_SAMPLE_ACTIVE_NS = 4000000
def PAD_SAMPLE_IDLE_NS = 12000000

fn release_cached_pad() int {
   if pad_state_cache { gamepad.release(pad_state_cache) }
   pad_state_cache = 0
   pad_state_jid = -1
   0
}

fn update_highlights(dict st, bool connected) int {
   ;; Make short taps visible for a few frames. Keep the actual input and
   ;; the pressed count live so this never changes button semantics.
   def now = ticks()
   if connected { press_until = [] }
   def pressed = int(st.get("pressed_mask",0))
   mut mask = 0
   mut i = 0
   while i < 15 {
      if i >= press_until.len { press_until = press_until.append(0) }
      if (pressed & (1 << i)) != 0 { press_until[i] = now + 180000000 }
      if int(press_until[i]) > now { mask = mask | (1 << i) }
      i += 1
   }
   st["highlight"] = mask
   mask
}

fn sampled_pad_state(int jid, bool active_view) any {
   if jid < 0 {
      release_cached_pad()
      pad_state_changed = true
      return 0
   }
   def now = ticks()
   if pad_state_cache && pad_state_jid == jid && now < next_pad_sample_ticks {
      pad_state_changed = false
      return pad_state_cache
   }
   release_cached_pad()
   pad_state_cache = gamepad.snapshot(jid)
   pad_state_jid = jid
   next_pad_sample_ticks = now + (active_view ? PAD_SAMPLE_ACTIVE_NS : PAD_SAMPLE_IDLE_NS)
   pad_state_changed = true
   pad_state_cache
}

fn cached_pad_info(any pad_state, list rows, int jid, str sig) dict {
   if !pad_state { return dict(0) }
   def key = sig + "|rows=" + to_str(rows) + "|jid=" + to_str(jid)
   if key == pad_info_sig && is_dict(pad_info_cache) { return pad_info_cache }
   pad_info_cache = pad_info(pad_state, rows, jid)
   pad_info_sig = key
   pad_info_cache
}

mut any cache = 0
mut any host_window = 0
mut int font_title = 0
mut int font_body = 0
mut int font_key = 0

fn tool_state() dict {
   "Current live diagnostics and page, without polling any input device."
   {"page":active,"last_key":last_key,"last_code":last_code,
      "pressed":last_key_timer>0.0,"jid":selected_jid,"devices":draw_rows.len,
      "pad_signature":last_pad_sig,"highlights":lit_buttons,"open":is_dict(cache)}
}

fn _select_device(int jid) {
   if selected_jid==jid { return }
   release_cached_pad()
   selected_jid=jid
   last_pad_sig="" pad_info_sig="" press_until=[] lit_buttons=0
   next_pad_sample_ticks=0
}

fn _tool_label(any win,int code,int scancode) str {
   for row in keyboard.ROWS {
      for item in row[1] {
         if int(item[0])==code { return item[2] }
      }
   }
   def str label=window.key_name(code,scancode)
   label!="" ? label : to_str(code)
}

fn tool_event(any win,int typ,any data,f64 sw,f64 sh) int {
   "Handle Input workspace events: 0 unhandled, 1 handled, 2 return to editor."
   if !is_dict(data) { return 0 }
   if typ==consts.EVENT_KEY_PRESSED {
      def int code=int(data.get("key",consts.KEY_NULL))
      def int mods=int(data.get("mods",data.get("mod",0)))
      def bool repeat=int(data.get("action",1))==ACTION_REPEAT
      if code==consts.KEY_ESCAPE || (code==consts.KEY_X && (mods&consts.MOD_ALT)!=0) {
         return 2
      }
      if code==consts.KEY_TAB {
         if !repeat { active=active=="keyboard" ? "gamepad" : "keyboard" }
      } elif active=="gamepad" && (code==consts.KEY_LEFT || code==consts.KEY_RIGHT) {
         if !repeat {
            if code==consts.KEY_LEFT {
               mut int previous=-1
               for i in range(draw_rows.len) {
                  if int(draw_rows[i].get("jid",-1))==selected_jid {
                     previous=int(draw_rows[(i+draw_rows.len-1)%draw_rows.len].get("jid",-1))
                     break
                  }
               }
               _select_device(previous>=0 ? previous : next_device(draw_rows,selected_jid,gamepad.best_jid()))
            } else { _select_device(next_device(draw_rows,selected_jid,gamepad.best_jid(),true)) }
         }
      }
      last_code=code last_key=_tool_label(win,code,int(data.get("scancode",0))) last_key_timer=1.0
      return 1
   }
   if typ==consts.EVENT_FOCUS_OUT { last_key_timer=0.0 return 0 }
   if typ==consts.EVENT_MOUSE_BUTTON_PRESSED && int(data.get("button",-1))==0 {
      def pos=window.mouse_pos(win)
      def point=_framebuffer_point(win,float(data.get("x",pos.get(0,0))),float(data.get("y",pos.get(1,0))),sw,sh)
      def rects=tool_layout(sw,sh)
      for i in range(rects.len) {
         if i==3 && active!="gamepad" { continue }
         def r=rects[i]
         if widgets.hit(float(point[0]),float(point[1]),float(r[0]),float(r[1]),float(r[2]),float(r[3])) {
            if i==0 { active="keyboard" }
            elif i==1 { active="gamepad" }
            elif i==2 { return 2 }
            else { _select_device(next_device(draw_rows,selected_jid,gamepad.best_jid(),true)) }
            return 1
         }
      }
   }
   0
}

fn suspend() {
   release_cached_pad()
   keyboard.release_board()
   active="keyboard" last_key="-" last_code=consts.KEY_NULL last_key_timer=0.0
   last_pad_sig = ""
   pad_info_sig = ""
   pad_info_cache={}
   press_until = []
   lit_buttons = 0
   selected_jid=-1 draw_jid=-1 draw_rows=[] draw_fps=0 draw_w=0.0 draw_h=0.0
   next_pad_sample_ticks=0 pad_state_changed=false
   _fps_value=-1 _fps_text="fps 0"
   _pad_header_key="" _pad_header_detail="" _key_header_key="" _key_header_detail=""
   _mouse_key="" _mouse_detail=""
   host_window = 0
   cache = 0
}

fn _draw_tool_button(str caption,list rect,list point,bool selected=false) {
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   if w<=0.0 || h<=0.0 { return }
   def bool hover=widgets.hit(float(point[0]),float(point[1]),x,y,w,h)
   render.draw_rect_rounded_sdf(x,y,w,h,4.0,selected ? widgets.C_DIM : (hover ? widgets.C_KEY_HOVER : widgets.C_KEY_IDLE))
   render.draw_rect_rounded_sdf_outline(x,y,w,h,4.0,1.0,selected || hover ? widgets.C_ACCENT : widgets.C_LINE)
   if selected { render.draw_rect(x+2.0,y+h-3.0,max(1.0,w-4.0),2.0,widgets.C_ACCENT) }
   def str label=viewer.fit_text(caption,max(0.0,w-8.0))
   widgets.text_center(font_body,label,x+w*0.5,y+max(2.0,(h-viewer.line_h())*0.5),widgets.C_TEXT)
}

fn _draw_tool_controls() {
   def pos=window.mouse_pos(host_window)
   def point=_framebuffer_point(host_window,float(pos.get(0,0)),float(pos.get(1,0)),draw_w,draw_h)
   def rects=tool_layout(draw_w,draw_h)
   _draw_tool_button("Keyboard · Tab",rects[0],point,active=="keyboard")
   _draw_tool_button("Gamepad · Tab",rects[1],point,active=="gamepad")
   _draw_tool_button("Editor · Esc",rects[2],point)
   if active=="gamepad" {
      mut int index=-1
      for i in range(draw_rows.len) { if int(draw_rows[i].get("jid",-1))==draw_jid { index=i break } }
      def str caption=index<0 ? "No controller connected" : "Device "+to_str(index+1)+" / "+to_str(draw_rows.len)+" · "+draw_rows[index].get("name","Controller")+(draw_rows.len>1 ? "   › Next" : "")
      _draw_tool_button(caption,rects[3],point)
   }
}

fn redraw_cached() {
   render.clear_background(widgets.C_BG)
   render.set_ortho_2d(0.0,draw_w,0.0,draw_h)
   def inset=pad(draw_w,draw_h)
   if active=="gamepad" {
      draw_gamepad(font_title,font_body,pad_state_cache,draw_rows,draw_jid,draw_fps,draw_w,draw_h,inset,
         cached_pad_info(pad_state_cache,draw_rows,draw_jid,last_pad_sig))
   } else {
      draw_keyboard(host_window,font_title,font_body,font_key,last_key,last_code,last_key_timer,draw_fps,draw_w,draw_h,inset)
   }
   _draw_tool_controls()
}

fn frame(any win, int title, int body, int small, f64 sw, f64 sh, int fps, f64 dt, int events, bool capture) bool {
   def first = !is_dict(cache)
   if first {
      cache=own(app_cache.create())
      host_window=win
      font_title=title
      font_body=body
      font_key=small
      viewer.set_font(body)
   }
   if !common.env_truthy("NYTRIX_UI_REPLAY") { gamepad.refresh(first) }
   def rows = gamepad.rows()
   _select_device(next_device(rows,selected_jid,gamepad.best_jid()))
   def jid=selected_jid
   def connected = jid >= 0 && jid != pad_state_jid
   def pad_state = sampled_pad_state(active=="gamepad" ? jid : -1, active == "gamepad")
   if !pad_state { last_pad_sig = "" lit_buttons = 0 }
   elif pad_state_changed || last_pad_sig == "" {
      lit_buttons = update_highlights(pad_state, connected)
      def sig = gamepad.signature(pad_state)
      last_pad_sig = sig
   }
   last_key_timer = max(0.0, last_key_timer - dt)
   def pos=window.mouse_pos(win)
   app_cache.prepare(cache,int(sw),int(sh),[active,last_key,last_code,fps,pos.get(0,0),pos.get(1,0),
         window.mouse_down(win,0),window.mouse_down(win,1),window.mouse_down(win,2),jid,to_str(rows),last_pad_sig,lit_buttons,last_key_timer>0.0],
      events>0 || float(last_key_timer)>0.0 || keyboard.any_down(win),
      capture)
   draw_rows=rows draw_jid=jid draw_fps=fps draw_w=sw draw_h=sh
   if !app_cache.present(cache,widgets.C_BG,redraw_cached) {
      if !render.begin_frame() { return false }
      redraw_cached()
      if !render.end_frame() { return false }
      app_cache.drawn(cache)
   }
   true
}
