;; Live display and window diagnostics shared by the Manager views.
module core.os.render.viewer.apps.files.ui.frames(create, poll, draw, shortcut)
use core
use core.math (min,max)
use core.os (ticks)
use core.os.proc as proc
use core.os.fs as fs
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.base.host.window as desktop
use core.os.render.window
use core.os.render.window.consts as key

def controls = [
   [key.KEY_F, key.WINDOW_FULLSCREEN, "Fullscreen", "F"],
   [key.KEY_B, 0, "Borderless fullscreen", "B"],
   [key.KEY_R, key.WINDOW_NO_RESIZE, "Fixed size", "R"],
   [key.KEY_C, key.WINDOW_NO_BORDER, "Hide window borders", "C"],
   [key.KEY_M, key.WINDOW_MAXIMIZE, "Maximize", "M"],
   [key.KEY_T, key.WINDOW_FLOATING, "Always on top", "T"],
   [key.KEY_H, key.WINDOW_HIDE, "Hide for 3 seconds", "H"],
   [key.KEY_N, key.WINDOW_MINIMIZE, "Minimize for 3 seconds", "N"],
   [key.KEY_V, 0, "Vertical sync", "V"]
]

fn create() dict {
   {"rows":[], "current":0, "flags":{}, "sample":0, "state":0, "hidden":0, "minimized":0}
}

fn poll(dict s, any win, bool active) {
   def now = ticks()
   ;; A hidden window still needs restoration when rendering is suspended.
   ;; Polled every frame: reading a module list builds it again, so the two
   ;; timed cells (desktop.FLAG_CELLS 6 and 7) are named here.
   for i in range(6, 8) {
      def name = i == 6 ? "hidden" : "minimized"
      def deadline = int(s.get(name, 0))
      if deadline > 0 && now >= deadline {
         window.set_window_flag(win, controls[i][1], false)
         s[name] = 0
         s["state"] = 0
      }
   }
   if !active || win.get("_mock", false) { return }
   if now >= int(s.get("state")) {
      s["flags"] = window.window_state(win)
      s["state"] = now + 100000000
   }
   if now < int(s.get("sample")) { return }
   #linux {
      def task = proc.pid_stat(proc.read("/proc/self/stat", 4096))
      def status = proc.read("/proc/self/status", 8192)
      def rss = proc.kv_int(status, "VmRSS")
      if rss >= 0 { s["memory"] = to_str(rss / 1024) + " MiB" }
      if task.len == 10 {
         s["cpu"] = to_str(task[4]) + " ticks"
         s["threads"] = to_str(task[6])
      }
      def fds = fs.list_dir_checked("/proc/self/fd")
      if is_list(fds) { s["fds"] = to_str(max(0, fds.len - 1)) }
   } #endif
   def monitors = window.get_monitors()
   mut rows = []
   for mon in monitors { rows = rows.append(desktop.monitor_row(mon, rows.len)) }
   def current = rows.len > 0 ? window.get_current_monitor_index(win, monitors) : 0
   s["current"] = current >= 0 && current < rows.len ? current : 0
   s["rows"] = rows
   s["sample"] = now + 500000000
}

fn shortcut(dict s, any win, int k) {
   if win.get("_mock", false) { return }
   def rows = s.get("rows")
   if k == key.KEY_ENTER && rows.len > 1 {
      def next = (int(s.get("current")) + 1) % rows.len
      window.move_to_monitor(win, rows[next].get("mon"))
      s["sample"] = 0
   }
   mut i = 0
   for c in controls {
      if k == c[0] || (k == key.KEY_SPACE && c[0] == key.KEY_B) {
         if c[0] == key.KEY_B { window.toggle_window_borderless(win) }
         elif c[0] == key.KEY_V { window.toggle_window_vsync() }
         elif c[0] == key.KEY_H || c[0] == key.KEY_N {
            window.set_window_flag(win, c[1], true)
            s[desktop.FLAG_CELLS[i][1]] = ticks() + 3000000000
         } else { window.toggle_window_flag(win, c[1]) }
         s["state"] = 0
         s["sample"] = 0
         return
      }
      i += 1
   }
}

fn _activate(dict s,any win,int k) {
   if bool(s.get("defer_controls",false)) { s["pending_key"]=k }
   else { shortcut(s,win,k) }
}

fn _pair(list values) str { to_str(values[0]) + "  ×  " + to_str(values[1]) }

fn _outline(list r,any color,f64 edge=1.0) {
   def x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   gui.paint_rect(x,y,w,edge,color)
   gui.paint_rect(x,y+h-edge,w,edge,color)
   gui.paint_rect(x,y,edge,h,color)
   gui.paint_rect(x+w-edge,y,edge,h,color)
}

fn _draw_map(dict s,any win,f64 height) {
   def rows = s.get("rows")
   if rows.len==0 { gui.text_colored("No displays reported by this backend.","text_dim") return }
   def z=gui.scale()
   def rect=gui.grid_canvas("display_map","",0.0,height,24.0*z,4)
   gui.push_clip_rect(rect)
   def wp = window.pos(win)
   def ws = window.size(win)
   def bounds = desktop.desktop_bounds_with_window(rows, wp, ws)
   def map=desktop.desktop_map(bounds,float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),24.0*z)
   def wr = desktop.map_desktop_rect(map, [wp[0], wp[1], ws[0], ws[1]], 3.0, 3.0)
   mut i = 0
   for row in rows {
      def r = desktop.map_desktop_rect(map, row.get("rect"))
      def on=i==int(s.get("current",0))
      gui.paint_rect(float(r[0]),float(r[1]),float(r[2]),float(r[3]),gui.theme_color("window"))
      _outline(r,gui.theme_color(on ? "accent" : "border"),on ? 2.0 : 1.0)
      gui.push_clip_rect(r)
      if float(r[2])>65.0*z && float(r[3])>36.0*z {
         gui.paint_text(float(r[0])+8.0*z,float(r[1])+6.0*z,row.get("name",""),gui.theme_color("text"),true)
         gui.paint_text(float(r[0])+8.0*z,float(r[1])+23.0*z,row.get("info",""),gui.theme_color("text_dim"),true)
      }
      gui.pop_clip_rect()
      i += 1
   }
   _outline(wr,gui.theme_color("text"),2.0)
   if float(wr[2])>75.0*z && float(wr[3])>48.0*z {
      gui.paint_text(float(wr[0])+6.0*z,float(wr[1])+float(wr[3])-20.0*z,"Editor",gui.theme_color("text"),true)
   }
   gui.pop_clip_rect()
}

fn draw(dict s,any win,int fps,f64 sw,f64 sh) {
   def z=gui.scale()
   def rows=s.get("rows",[])
   def ws=window.size(win)
   def raw=window.mouse_pos(win)
   def mx=int(float(raw[0])*sw/max(1.0,float(ws[0])))
   def my=int(float(raw[1])*sh/max(1.0,float(ws[1])))
   def wide=gui.remaining_w()>=620.0*z
   if gui.begin_scroll_area("display_content",0.0,gui.remaining_h()) {
      gui.text("Display and renderer")
      gui.layout_row(wide ? [0.0,0.0,0.0] : [0.0,0.0],6.0*z)
      gui.stat_card("renderer","RENDERER",gfx.get_active_backend_name(),to_str(fps)+" fps",0.0,84.0*z)
      gui.stat_card("surface","FRAMEBUFFER",_pair([int(sw),int(sh)]),"Window "+_pair(ws),0.0,84.0*z)
      if !wide { gui.layout_row([0.0],6.0*z) }
      gui.stat_card("scale","DISPLAY SCALE",_pair(window.get_window_scale_dpi(win)),to_str(rows.len)+" displays",0.0,84.0*z)
      #linux {
         def backend=gfx.get_active_backend()
         if bool(s.get("defer_controls",false)) && (backend==gfx.BACKEND_GL || backend==gfx.BACKEND_VK) {
            def gl=backend==gfx.BACKEND_GL
            if gui.button("switch_renderer",gl ? "Restart with Vulkan" : "Restart with OpenGL",0.0,28.0*z) {
               s["pending_backend"]=gl ? "vk" : "gl"
            }
            def note=to_str(s.get("renderer_error",""))
            if note.len>0 { gui.text_colored(note,"warn") }
         }
      }
      gui.separator()
      gui.layout_row([0.0,112.0*z],6.0*z)
      gui.text(rows.len>0 ? "Display "+to_str(int(s.get("current",0))+1)+" of "+to_str(rows.len) : "Desktop layout")
      gui.begin_disabled(rows.len<2)
      if gui.button("next","Next display",0.0,26.0*z) { _activate(s,win,key.KEY_ENTER) }
      gui.end_disabled()
      _draw_map(s,win,min(240.0*z,max(110.0*z,sh*0.25)))
      if gui.begin_table("displays",["Display","Mode","Position / scale","Physical size"],[2.0,1.3,1.5,1.1]) {
         mut i=0
         for row in rows {
            if gui.table_next_row(i==int(s.get("current",0))) {
               gui.table_text(to_str(row.get("name","")),"text")
               gui.table_text(to_str(row.get("info","")))
               gui.table_text(to_str(row.get("info3","")))
               gui.table_text(to_str(row.get("info2","")))
            }
            i+=1
         }
         gui.end_table()
      }
      gui.separator()
      gui.text("Window controls")
      mut i=0
      for c in controls {
         if wide && i%3==0 { gui.layout_row([0.0,0.0,0.0],6.0*z) }
         def on=bool(s.get("flags",{}).get(desktop.FLAG_CELLS[i][1],false))
         if gui.checkbox("flag"+to_str(i),to_str(c[2])+"  ("+to_str(c[3])+")",on)!=on { _activate(s,win,c[0]) }
         i+=1
      }
      gui.separator()
      gui.text("Frame diagnostics")
      gui.property_row("raw","Pointer in window",_pair(raw))
      gui.property_row("scaled","Pointer in framebuffer",_pair([mx,my]))
      if s.contains("memory") {
         gui.property_row("rss","Editor resident memory",s.get("memory"))
         gui.property_row("cpu","Editor CPU time",s.get("cpu","Unavailable"))
         gui.property_row("threads","Editor threads",s.get("threads","Unavailable"))
         gui.property_row("fds","Open descriptors",s.get("fds","Unavailable"))
      }
   }
   gui.end_scroll_area()
}
