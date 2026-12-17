#!/usr/bin/env ny

;; One window for file browsing, system monitoring, display diagnostics and image effects.
use core
use core.common as common
use core.math (max)
use core.os (exit, msleep)
use core.os.args as cli
use core.os.ui.render.viewer.files.system as tasks
use core.os.ui.render.viewer.files.terminal_image as terminal
use core.os.ui.render.viewer.files.hexview as hexview
use core.os.fixture (ready, start_ui, tick_ui, quit_key, next_ui_key, exit_status)
use core.os.ui.render as gfx
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render.viewer.files.ui as files
use core.os.ui.render.viewer.files.frames as frames
use core.os.ui.render.viewer.runtime as runtime
use core.os.ui.render.viewer.app as app
use core.os.ui.render.dump (auto_dump_delay_frames, auto_dump_enabled, auto_dump_pre_frame, auto_dump_post_frame)
use core.os.ui.window
use core.os.ui.window.consts as key

def options = cli.args()
def int first = to_str(options.get(1, "")) == "--" ? 2 : 1
def str command = to_str(options.get(first, ""))
if command == "img" { exit(terminal.run_image(slice(options, first, options.len))) }
if command == "hexdump" { exit(hexview.run_hex(slice(options, first, options.len))) }
if command == "--help" || command == "-h" {
   print("manager [files|system|monitor|framebuffer|windows|postfx]")
   print("manager view FILE    (image, text or binary preview)")
   print("manager img [options] IMAGE    (img --help for modes and colors)")
   print("manager hexdump [-n N] [-s N] [-w N] FILE")
   exit(0)
}
if command == "view" && options.len <= first + 1 { eprint("usage: manager view FILE") exit(2) }
def system_start = command == "gtop" || command == "system"
def effects_start = command == "postfx" || command == "effects"
def limit = common.env_int_clamped("NY_GTOP_FRAMES", 0, 0, 1000000)
def snapshot = common.env_trim("NY_GTOP_SNAPSHOT")
#linux { tasks.system_probes() } #endif
gfx.apply_backend_env()
gfx.apply_backend_argv()
def extent = app.app_window_extent_from_env(false, 1120, 720)
def win = gfx.init_window(int(extent[0]), int(extent[1]), "Nytrix Manager", key.WINDOW_CENTER | key.WINDOW_SCALE_TO_MONITOR, true, true, 1)
if !win { panic("window init failed") }
window.set_exit_key(win, key.KEY_NULL)
ready("manager")
def root = common.env_trim("NY_MANAGER_ROOT")
;; Deterministic mock replay also runs in the VM, which lacks thread callbacks.
def state = files.create(root == "" ? "." : root, !win.get("_mock", false))
if system_start || limit > 0 { state["page"] = 4 }
elif effects_start { files.open_preview(state, "", true) }
elif command == "view" { files.open_preview(state, options.get(first + 1, "")) }
elif command == "monitor" { state["page"] = 1 }
elif command == "framebuffer" { state["page"] = 2 }
elif command == "windows" { state["page"] = 3 }

def delay = auto_dump_delay_frames(8)
def timeout = runtime.timeout_ns(0)
def fx = start_ui(limit > 0 ? limit : (auto_dump_enabled() ? delay + 2 : 0), 0, win.get("_mock", false))
mut fps = runtime.fps_begin()
def fonts = ["etc/assets/fonts/jetbrains.ttf", "etc/assets/fonts/maplemono.ttf"]
mut body, small = 0, 0
mut scale = 0.0
mut zoom = app.app_gui_scale_from_env()
mut frame = 0
mut dumped = false
mut failures = 0
while !gfx.window_should_close(win) && tick_ui(fx) {
   if quit_key(next_ui_key(fx)) { break }
   def fb = window.get_framebuffer_size(win)
   def sw = max(1.0, float(fb[0]))
   def sh = max(1.0, float(fb[1]))
   def dpi = app.app_dpi_scale_from_env_or_metrics(window.get_window_content_scale(win).get(0, 1.0), sh)
   mut e = window.check_event(win)
   while !is_nil(e) && !(is_int(e) && int(e) == 0) {
      def typ = window.event_type(e)
      def data = window.event_data(e)
      if typ == key.EVENT_KEY_PRESSED && (int(data.get("mods", data.get("mod", 0))) & key.MOD_CONTROL) != 0 {
         def next = app.app_zoom_key(int(data.get("key", 0)), app.app_effective_scale(dpi, zoom), dpi)
         if next > 0.0 {
            zoom = next / dpi
            e = window.check_event(win)
            continue
         }
      }
      if int(state.get("page")) == 4 { tasks.system_input(typ, data) }
      mut bool outside=typ==key.EVENT_MOUSE_LEAVE
      if typ==key.EVENT_MOUSE_POS_CHANGED && gui.drag_active("manager-files") {
         def extent=window.size(win)
         def f64 x=float(data.get("x",0.0))
         def f64 y=float(data.get("y",0.0))
         outside=x<0.0 || y<0.0 || x>=float(extent.get(0)) || y>=float(extent.get(1))
      }
      if typ == key.EVENT_DATA_DROP { _ = files.external_drop(state, data) }
      elif outside && files.drag_out(state, win) { }
      elif typ != key.EVENT_KEY_PRESSED || !files.event(state, win, data) { gui.feed_event(typ, data) }
      e = window.check_event(win)
   }
   frames.poll(state.get("frames"), win, state.get("page"))
   def target = app.app_effective_scale(dpi, zoom)
   if target != scale {
      def pair = runtime.studio_fonts(fonts, target)
      if pair.len == 2 {
         def old = [body, small]
         body, small = int(pair[0]), int(pair[1])
         scale = target
         gui.set_scale(scale)
         gui.set_fonts(body, body, small)
         _ = runtime.retire_fonts(old, pair)
      }
   }
   gui.prepare_input(win, sw, sh)
   if !gfx.begin_frame_clear(gui.theme_color("window")) {
      failures += 1
      if failures >= 180 { break }
      msleep(32)
      continue
   }
   def dt = gfx.get_delta_time()
   fps = runtime.fps_tick(fps, dt)
   gfx.set_ortho_2d(0.0, sw, sh, 0.0)
   files.prepare_preview(state, sw, sh)
   gui.begin_frame(0, body, sw, sh)
   files.draw(state, win, sw, sh, runtime.fps_current(fps, dt), body, small)
   gui.end_frame()
   if int(state.get("page")) == 1 { frames.draw_map(state.get("frames"), win, body, small, sw, sh) }
   auto_dump_pre_frame(dumped, frame, delay)
   if limit > 0 && frame + 1 == limit && snapshot != "" { gfx.snapshot(snapshot) }
   if gfx.end_frame() { failures = 0 }
   else {
      failures += 1
      if failures >= 180 { break }
      msleep(32)
   }
   frame += 1
   if limit > 0 && frame >= limit {
      print("GTOP_GUI page=" + to_str(tasks.system_page()) + " frames=" + to_str(frame))
      break
   }
   if int(state.get("page")) == 4 && !win.get("_mock", false) { msleep(20) }
   dumped = auto_dump_post_frame(win, dumped, frame, delay, "build/cache/fb/ui/manager.png")
   runtime.close_on_timeout(win, int(fps.get("start", 0)), timeout)
}
files.close(state)
runtime.fps_finish("manager", fps)
gfx.close_window()
if failures >= 180 { eprint("Manager could not present the window.") exit(1) }
exit(exit_status(fx))
