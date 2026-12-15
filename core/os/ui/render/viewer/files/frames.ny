;; Live display and window diagnostics shared by the Manager views.
module core.os.ui.render.viewer.files.frames(create, poll, draw, draw_map, shortcut)
use core
use core.math (max)
use core.os (ticks)
use core.os.proc as proc
use core.os.fs as fs
use core.os.ui.render as gfx
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render.viewer.window as desktop
use core.os.ui.window
use core.os.ui.window.consts as key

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

fn poll(dict s, any win, int page) {
   def now = ticks()
   ;; A hidden window still needs restoration when rendering is suspended.
   for i in [6, 7] {
      def name = desktop.FLAG_CELLS[i][1]
      def deadline = int(s.get(name, 0))
      if deadline > 0 && now >= deadline {
         window.set_window_flag(win, controls[i][1], false)
         s[name] = 0
         s["state"] = 0
      }
   }
   if page == 0 || page > 3 || win.get("_mock", false) { return }
   if page == 3 && now >= int(s.get("state")) {
      s["flags"] = window.window_state(win)
      s["state"] = now + 100000000
   }
   if now < int(s.get("sample")) { return }
   #linux {
      if page == 2 {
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
      }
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

fn _pair(list values) str { to_str(values[0]) + "  ×  " + to_str(values[1]) }

fn draw(dict s, any win, int page, int fps, f64 sw, f64 sh) {
   def n = s.get("rows").len
   if page == 1 {
      if n == 0 { gui.text("No displays reported by this backend.") }
      else {
         gui.text("Display " + to_str(int(s.get("current")) + 1) + " of " + to_str(n))
         if n > 1 {
            gui.same_line(16.0 * gui.scale())
            if gui.button("next", "Next display   Enter") { shortcut(s, win, key.KEY_ENTER) }
         }
      }
      return
   }
   gui.begin_scroll_area("metrics", 0.0, gui.remaining_h())
   if page == 2 {
      def ws = window.size(win)
      def raw = window.mouse_pos(win)
      def mx = int(float(raw[0]) * sw / max(1.0, float(ws[0])))
      def my = int(float(raw[1]) * sh / max(1.0, float(ws[1])))
      gui.property_row("backend", "Renderer", gfx.get_active_backend_name())
      gui.property_row("fps", "Frame rate", to_str(fps) + " fps")
      gui.property_row("window", "Window", _pair(ws))
      gui.property_row("fb", "Framebuffer", _pair([int(sw), int(sh)]) + " px")
      gui.property_row("dpi", "Display scale", _pair(window.get_window_scale_dpi(win)))
      gui.property_row("raw", "Pointer in window", _pair(raw))
      gui.property_row("scaled", "Pointer in framebuffer", _pair([mx, my]))
      gui.property_row("count", "Displays", to_str(n))
      if s.contains("memory") {
         gui.separator()
         gui.text("Manager process")
         gui.property_row("rss", "Resident memory", s.get("memory"))
         gui.property_row("cpu", "CPU time", s.get("cpu", "Unavailable"))
         gui.property_row("threads", "Threads", s.get("threads", "Unavailable"))
         gui.property_row("fds", "Open descriptors", s.get("fds", "Unavailable"))
      }
   } else {
      mut i = 0
      for c in controls {
         def on = bool(s.get("flags").get(desktop.FLAG_CELLS[i][1], false))
         if gui.selectable("flag" + to_str(i), c[2], on, 0.0, 34.0 * gui.scale(),
            (on ? "On     " : "Off    ") + c[3], -1, false) { shortcut(s, win, c[0]) }
         i += 1
      }
   }
   gui.end_scroll_area()
}

fn draw_map(dict s, any win, any body, any small, f64 sw, f64 sh) {
   def rows = s.get("rows")
   def pad = 24.0 * gui.scale()
   if rows.len == 0 || sw < pad * 8.0 || sh < pad * 9.0 { return }
   def wp = window.pos(win)
   def ws = window.size(win)
   def bounds = desktop.desktop_bounds_with_window(rows, wp, ws)
   def map = desktop.desktop_map(bounds, pad, pad * 4.0, sw - pad * 2.0, sh - pad * 5.0)
   def wr = desktop.map_desktop_rect(map, [wp[0], wp[1], ws[0], ws[1]], 3.0, 3.0)
   mut i = 0
   for row in rows {
      def r = desktop.map_desktop_rect(map, row.get("rect"))
      desktop.draw_monitor_info(body, small, row, r[0], r[1], r[2], r[3],
         i == s.get("current"), float(map.get("scale", 1.0)))
      i += 1
   }
   ;; Keep the display name and dimensions legible inside the window outline.
   gfx.draw_rect_lines(wr[0], wr[1], wr[2], wr[3], gui.theme_color("text"), 2.0)
   if wr[2] > 100.0 && wr[3] > 60.0 {
      gfx.draw_text(small, "Manager", wr[0] + 10.0, wr[1] + wr[3] - 25.0, gui.theme_color("text"))
   }
}
