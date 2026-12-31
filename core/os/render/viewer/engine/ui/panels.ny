;; Keywords: engine panels layout inspector hierarchy os ui render viewer scene
;; Panel layout helpers for hierarchy, inspector, profile, and viewport UI regions.
;; References:
;; - core.os.render.viewer.engine.state
;; - core.os.render.viewer.interface.toolkit.gui
module core.os.render.viewer.engine.ui.panels(console_body, probe_body, workspace_body, profiler_body, gallery_body)
use core
use core.os.render.window.consts (KEY_ENTER)
use core.str as str
use core.math (clamp, max, min, sin)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.apps.editor.ui.colorpicker as colorpicker
use core.os.render as render

fn _action(action="", input="", command="") dict {
   {"action": action, "input": input, "command": command}
}

fn _txt(any value, str fallback="") str {
   if value == nil { return fallback }
   def out = to_str(value)
   out == "<nil>" ? fallback : out
}

fn _num(any value, f64 fallback=0.0) f64 {
   if value == nil { return fallback }
   float(value)
}

fn _intv(any value, int fallback=0) int {
   if value == nil { return fallback }
   int(value)
}

mut int _log_level = 0
mut str _log_query = ""
mut str _log_tail = ""
mut int _log_count = -1
mut bool _log_follow = true
mut list _log_hist = []
mut int _log_hist_count = -1
mut str _log_hist_tail = ""
mut str _log_hist_query = ""
mut int _log_hist_level = -1

fn _severity(str line) int {
   def text = str.lower(line)
   if str.find(text, "error") >= 0 || str.find(text, "failed") >= 0 || str.find(text, "diverged") >= 0 { return 3 }
   if str.find(text, "warn") >= 0 || str.find(text, "missing") >= 0 { return 2 }
   1
}

fn _studio_log(input,history) dict {
   def z=gui.scale()
   def dense=gui.dense()
   def cell=(dense ? 24.0 : 28.0)*z
   def button_h=(dense ? 22.0 : 26.0)*z
   def gap=(dense ? 2.0 : 3.0)*z
   def wide=gui.remaining_w()>=310.0*z
   mut action=""
   if wide { gui.layout_row([0.0,98.0*z,cell,cell,cell],gap) }
   def old_query=_log_query
   _log_query=gui.input_text("log_filter","",_log_query,"Filter messages",0.0)
   if !wide { gui.layout_row([0.0,cell,cell,cell],gap) }
   def old_level=_log_level
   _log_level=gui.combo_box("log_severity","",["All","Info","Warnings","Errors"],_log_level,0.0,4)
   if gui.icon_button("console_clear",icons.icon_sprite("trash"),"",cell,button_h,false,nil,"Clear output") { action="clear" }
   gui.tooltip("Clear output")
   def follow_before=_log_follow
   if gui.icon_button("log_follow",icons.icon_sprite("history"),"",cell,button_h,_log_follow,nil,"Follow latest messages") { _log_follow=!_log_follow }
   gui.tooltip("Follow latest messages")
   if gui.icon_button("drawer_close",icons.icon_sprite("close"),"",cell,button_h,false,nil,"Close output") { action="close" }
   gui.tooltip("Close output")
   if dense { gui.separator() }
   def lines=is_list(history) ? history : []
   def q=str.lower(str.strip(_log_query))
   def tail=to_str(lines.get(lines.len-1,""))
   ;; History is append-only. Rebuild the filtered rows only when its tail,
   ;; query or severity filter changes instead of re-lowercasing and
   ;; reallocating every message on every frame.
   if _log_hist_count!=lines.len || _log_hist_tail!=tail || _log_hist_query!=q || _log_hist_level!=_log_level {
      mut built=[]
      for entry in lines {
         def line=to_str(entry)
         def severity=_severity(line)
         if (_log_level==0 || _log_level==severity) && (q.len==0 || str.find(str.lower(line),q)>=0) {
            built=built.append([line,severity])
         }
      }
      _log_hist=built
      _log_hist_count=lines.len
      _log_hist_tail=tail
      _log_hist_query=q
      _log_hist_level=_log_level
   }
   def hist=_log_hist
   def h=max(35.0*z,gui.remaining_h((dense ? 29.0 : 36.0)*z))
   def step=max(1.0,gui.text_line_height()+gui.layout_gap())
   gui.set_scroll_area_content_hint("output_messages",max(1.0,float(hist.len)*step))
   if _log_follow && (_log_count!=lines.len || tail!=_log_tail || old_query!=_log_query || old_level!=_log_level || !follow_before) {
      gui.scroll_area_ensure_visible("output_messages",float(max(0,hist.len-1))*step,float(hist.len)*step,max(1.0,h-(dense ? 4.0 : 8.0)*z))
   }
   _log_tail=tail
   _log_count=lines.len
   gui.begin_scroll_area("output_messages",0.0,h)
   if hist.len==0 { gui.text_colored("No matching messages","text_dim") }
   mut i=max(0,int(gui.scroll_area_scroll_y()/step)-1)
   def end=min(hist.len,i+int(gui.scroll_area_visible_h()/step)+4)
   if i>0 { gui.spacer_px(float(i)*step) }
   while i<end {
      def row=hist[i]
      gui.text_colored(row[0],row[1]==3 ? "danger" : row[1]==2 ? "warn" : "text_dim")
      i+=1
   }
   if end<hist.len { gui.spacer_px(float(hist.len-end)*step) }
   gui.end_scroll_area()
   def run_w=(dense ? 46.0 : 52.0)*z
   gui.layout_row([0.0,run_w,cell],gap)
   def submit=str.endswith(gui.focused_id(),"::console_cmd") && gui.key_pressed(KEY_ENTER)
   def next_input=gui.input_text("console_cmd","",input,"Enter a command",0.0)
   def run=gui.button("console_run","Run",run_w,button_h)
   def help=gui.button("console_help","?",cell,button_h)
   gui.tooltip("Command help")
   def line=str.strip(next_input)
   if (run || submit) && line.len>0 { return _action("command","",line) }
   if help { return _action("command",next_input,"help") }
   _action(action,next_input)
}

fn console_body(input, history,bool studio=false) dict {
   "Runs the console body operation."
   if studio { return _studio_log(input,history) }
   def f64 scale=gui.scale()
   def f64 gap=4.0*scale
   def f64 room=gui.remaining_w()
   def int cols=max(1,min(5,int((room+gap)/(82.0*scale+gap))))
   def f64 width=min(96.0*scale,(room-gap*float(cols-1))/float(cols))
   def bool submit=str.endswith(gui.focused_id(),"::console_cmd") && gui.key_pressed(KEY_ENTER)
   def str next_input=gui.input_text("console_cmd","Command",input,"Type help for available commands")
   def bool run=gui.button("console_run","Run",width)
   def str line=str.strip(next_input)
   if (run || submit) && line!="" { return _action("command","",line) }
   if 1%cols!=0 { gui.same_line(gap) }
   if gui.button("console_help","Help",width) { return _action("command",next_input,"help") }
   if 2%cols!=0 { gui.same_line(gap) }
   if gui.button("console_clear","Clear",width) { return _action("clear",next_input) }
   if 3%cols!=0 { gui.same_line(gap) }
   if gui.button("console_fit","Frame",width) { return _action("fit",next_input) }
   if 4%cols!=0 { gui.same_line(gap) }
   if gui.button("console_lookat","Look at",width) { return _action("lookat",next_input) }
   gui.separator()
   _log_level = gui.combo_box("log_severity", "Show", ["All", "Info", "Warning", "Error"], _log_level)
   def lines = is_list(history) ? history : []
   mut hist = []
   mut h = lines.len
   while h > 0 && hist.len < 14 {
      h -= 1
      if _log_level == 0 || _severity(to_str(lines.get(h))) == _log_level { hist = hist.append(lines.get(h)) }
   }
   def hist_n = hist.len
   if hist_n == 0 { gui.text_colored("No matching messages", gui.theme_color("text_dim")) }
   mut i = hist_n
   while i > 0 {
      i -= 1
      gui.text(to_str(hist.get(i)))
   }
   _action("", next_input)
}

fn probe_body(state) dict {
   "Runs the probe body operation."
   def hovered = _txt(state.get("hovered", ""), "")
   def active = _txt(state.get("active", ""), "")
   def focused = _txt(state.get("focused", ""), "")
   def layout_name = _txt(state.get("layout", ""), "")
   def shot = _txt(state.get("shot", ""), "")
   def mx = _num(state.get("mouse_x", 0.0))
   def my = _num(state.get("mouse_y", 0.0))
   def sx = _num(state.get("scroll_x", 0.0))
   def sy = _num(state.get("scroll_y", 0.0))
   def r = is_list(state.get("rect", [])) ? state.get("rect", []) : []
   def scene = _txt(state.get("scene", ""), "")
   def fps = _num(state.get("fps", 0.0))
   def probe_w = _num(state.get("probe_w", 480.0), 480.0)
   def int rect_x = int(r.get(0, 0.0))
   def int rect_y = int(r.get(1, 0.0))
   def int rect_w = int(r.get(2, 0.0))
   def int rect_h = int(r.get(3, 0.0))
   def card_w = _num(state.get("card_w", 120.0), 120.0)
   def win_w = _num(state.get("win_w", 1.0), 1.0)
   def win_h = _num(state.get("win_h", 1.0), 1.0)
   def last_frame_ms = _num(state.get("last_frame_ms", 0.0))
   gui.text("hovered id: " + hovered)
   gui.text("active id: " + active)
   gui.text("focused id: " + focused)
   gui.text("layout: " + layout_name)
   gui.text("shot: " + shot)
   gui.text("mouse: (" + to_str(int(mx)) + ", " + to_str(int(my)) + ")")
   gui.text("scroll: (" + to_str(sx) + ", " + to_str(sy) + ")")
   gui.text("last rect: x=" + to_str(rect_x) +
      " y=" + to_str(rect_y) +
      " w=" + to_str(rect_w) +
      " h=" + to_str(rect_h))
   gui.text("scene: " + scene)
   gui.text("fps: " + to_str(fps))
   gui.stat_card("probe_hover_card", "Hover", hovered, "active " + active, card_w, 64.0, gui.theme_color("accent"))
   gui.same_line()
   gui.stat_card("probe_focus_card", "Focus", focused, layout_name, card_w, 64.0, gui.theme_color("ok"))
   if probe_w >= 560.0 {
      gui.same_line()
      gui.stat_card("probe_frame_card", "Frame", f"{last_frame_ms:.2f}ms", to_str(int(fps)) + " fps", card_w, 64.0, gui.theme_color("text_dim"))
   }
   gui.progress_bar("probe_mouse_x", clamp(mx / max(1.0, win_w), 0.0, 1.0), "Mouse X")
   gui.progress_bar("probe_mouse_y", clamp(my / max(1.0, win_h), 0.0, 1.0), "Mouse Y")
   gui.separator()
   if gui.button("probe_refresh", "Refresh Probe", 132.0) { return _action("refresh") }
   def last_probe_text = _txt(state.get("last_probe_text", ""), "")
   if last_probe_text.len > 0 { gui.text_colored(last_probe_text, gui.theme_color("text_dim")) }
   _action()
}

fn workspace_body(f64 canvas_h, f64 grid, int major, f64 cam_x, f64 cam_y, f64 cam_z, int font) list {
   "Runs the workspace body operation."
   gui.text_colored("Viewport helpers", gui.theme_color("text"))
   gui.text("Grid and framing helpers for scene composition.")
   mut out_grid = gui.slider_float("workspace_cell", "Grid Cell", float(grid), 12.0, 72.0)
   mut out_major = gui.slider_int("workspace_major", "Major Step", int(major), 2, 8)
   gui.text_colored("Grid " + f"{out_grid:.0f}px" + "   Major " + to_str(out_major) +
      "   Camera(" + f"{float(cam_x):.1f}" + ", " + f"{float(cam_y):.1f}" + ", " + f"{float(cam_z):.1f}" + ")",
      gui.theme_color("text_dim"))
   def rect = gui.grid_canvas("workspace_canvas", "Viewport overlay grid", 0.0, float(canvas_h), out_grid, out_major)
   def rx, ry, rw, rh = float(rect.get(0, 0.0)), float(rect.get(1, 0.0)), float(rect.get(2, 0.0)), float(rect.get(3, 0.0))
   def cx, cy = rx + rw * 0.5, ry + rh * 0.5
   render.draw_line_2d(cx, ry, cx, ry + rh, gui.theme_color_alpha("text_dim", 0.9), 1.5)
   render.draw_line_2d(rx, cy, rx + rw, cy, gui.theme_color_alpha("text_dim", 0.9), 1.5)
   render.draw_rect_fast(cx - 3.0, cy - 3.0, 6.0, 6.0, gui.theme_color_u32("accent",0.9))
   render.draw_rect_fast(rx + 14.0, ry + 14.0, max(24.0, rw - 28.0), max(24.0, rh - 28.0), gui.theme_color_u32("bg_canvas",0.18))
   def node_w, node_h = clamp(rw * 0.18, 118.0, 180.0), 44.0
   def n1x, n1y = rx + rw * 0.18, ry + rh * 0.28
   def n2x, n2y = rx + rw * 0.42, min(ry + rh - node_h - 18.0, cy + 26.0)
   def n3x, n3y = rx + rw * 0.66, ry + rh * 0.34
   render.draw_line_2d(n1x + node_w, n1y + node_h * 0.5, n2x, n2y + node_h * 0.5, gui.theme_color_alpha("text_dim", 0.34), 2.0)
   render.draw_line_2d(n2x + node_w, n2y + node_h * 0.5, n3x, n3y + node_h * 0.5, gui.theme_color_alpha("text_dim", 0.34), 2.0)
   render.draw_rect_fast(n1x, n1y, node_w, node_h, gui.theme_color_u32("popup",0.78))
   render.draw_rect_fast(n2x, n2y, node_w, node_h, gui.theme_color_u32("popup",0.78))
   render.draw_rect_fast(n3x, n3y, node_w, node_h, gui.theme_color_u32("popup",0.78))
   render.draw_rect_fast(n1x, n1y, node_w, 2.0, gui.theme_color_u32("text",0.66))
   render.draw_rect_fast(n2x, n2y, node_w, 2.0, gui.theme_color_u32("text_dim",0.64))
   render.draw_rect_fast(n3x, n3y, node_w, 2.0, gui.theme_color_u32("accent",0.62))
   render.draw_text(font, "Camera", n1x + 10.0, n1y + 12.0, gui.theme_color_alpha("text", 0.94))
   render.draw_text(font, "Selection", n2x + 10.0, n2y + 12.0, gui.theme_color_alpha("text_dim", 0.94))
   render.draw_text(font, "Inspector", n3x + 10.0, n3y + 12.0, gui.theme_color_alpha("text", 0.92))
   render.draw_text(font, "world origin", cx + 8.0, cy - 22.0, gui.theme_color_alpha("text_dim", 0.92))
   [out_grid, out_major]
}

fn _profiler_summary(rs, p, hotspot, card_w) int {
   def last_frame = _num(p.get("last_frame", 0.0))
   gui.text_colored("Live runtime timings", gui.theme_color("text"))
   gui.text("Frame budget, draw pressure, and renderer-state churn in one place.")
   gui.stat_card("prof_fps_card", "FPS", to_str(_intv(p.get("fps", 0))), f"{last_frame:.2f}ms frame", card_w, 76.0, gui.theme_color("text_dim"))
   gui.same_line()
   gui.stat_card("prof_hot_card", "Dominant", _txt(p.get("hot_label", ""), "steady"), _txt(hotspot, ""), card_w, 76.0, gui.theme_color("text_dim"))
   gui.same_line()
   gui.stat_card("prof_draw_card", "Renderer", to_str(_intv(rs.get("draws", 0))) + " draws", to_str(_intv(rs.get("flushes", 0))) + " flushes", card_w, 76.0, gui.theme_color("text"))
   0
}

fn _profiler_breakdown(p, mini_w) int {
   def avg_frame, avg_draw, avg_ui =
   _num(p.get("avg_frame", 0.0)), _num(p.get("avg_draw", 0.0)), _num(p.get("avg_ui", 0.0))
   def last_frame, last_update, last_world, last_draw, last_ui =
   _num(p.get("last_frame", 0.0)), _num(p.get("last_update", 0.0)), _num(p.get("last_world", 0.0)),
   _num(p.get("last_draw", 0.0)), _num(p.get("last_ui", 0.0))
   def last_events, last_gui_prep, last_sim =
   _num(p.get("last_events", 0.0)), _num(p.get("last_gui_prep", 0.0)), _num(p.get("last_sim", 0.0))
   gui.separator()
   gui.text_colored("Frame breakdown", gui.theme_color("text"))
   gui.stat_card("prof_update_card", "Update", f"{last_update:.2f}ms", "avg frame " + f"{avg_frame:.2f}ms", mini_w, 72.0, gui.theme_color("text_dim"))
   gui.same_line()
   gui.stat_card("prof_world_card", "World", f"{last_world:.2f}ms", "scene + sim", mini_w, 72.0, gui.theme_color("text_dim"))
   gui.same_line()
   gui.stat_card("prof_draw_ms_card", "Draw", f"{last_draw:.2f}ms", "avg " + f"{avg_draw:.2f}ms", mini_w, 72.0, gui.theme_color("text_dim"))
   gui.same_line()
   gui.stat_card("prof_ui_card", "UI", f"{last_ui:.2f}ms", "avg " + f"{avg_ui:.2f}ms", mini_w, 72.0, gui.theme_color("text"))
   gui.same_line()
   gui.stat_card("prof_events_card", "Events", f"{last_events:.2f}ms", "input dispatch", mini_w, 72.0, gui.theme_color("warn"))
   gui.same_line()
   gui.stat_card("prof_gui_prep_card", "GUI prep", f"{last_gui_prep:.2f}ms", "layout + input", mini_w, 72.0, gui.theme_color("ok"))
   gui.same_line()
   gui.stat_card("prof_sim_card", "Simulation", f"{last_sim:.2f}ms", "app update", mini_w, 72.0, gui.theme_color("accent"))
   gui.progress_bar("frame_budget", clamp(last_frame / 16.667, 0.0, 1.0), "16.67ms frame budget")
   gui.progress_bar("draw_budget", clamp(last_draw / 16.667, 0.0, 1.0), "Draw share")
   0
}

fn _profiler_counters(rs, p, hotspot) int {
   def peak_frame = _num(p.get("peak_frame", 0.0))
   gui.separator()
   gui.text_colored("Renderer counters", gui.theme_color("text"))
   gui.text("Backend " + _txt(rs.get("backend", "none"), "none") + "   Draws " + to_str(_intv(rs.get("draws", 0))) + "   Flushes " + to_str(_intv(rs.get("flushes", 0))))
   gui.text("Dynamic " + to_str(_intv(rs.get("dynamic_draws", 0))) + "   Static " + to_str(_intv(rs.get("static_draws", 0))) + "   Indexed " + to_str(_intv(rs.get("indexed_draws", 0))))
   gui.text("Pipe binds " + to_str(_intv(rs.get("pipeline_binds", 0))) + "   DS binds " + to_str(_intv(rs.get("descriptor_binds", 0))) + "   Verts " + to_str(_intv(rs.get("submitted_vertices", 0))))
   gui.text_colored("Heuristic: " + _txt(hotspot, "") + "   Peak frame " + f"{peak_frame:.2f}ms", gui.theme_color("text_dim"))
   0
}

fn _profiler_history(p) int {
   def avg_fps, avg_frame, avg_draw, avg_ui =
   _num(p.get("avg_fps", 0.0)), _num(p.get("avg_frame", 0.0)), _num(p.get("avg_draw", 0.0)), _num(p.get("avg_ui", 0.0))
   gui.separator()
   gui.text_colored("History", gui.theme_color("text"))
   gui.progress_bar("prof_fps_history", clamp(avg_fps / 120.0, 0.0, 1.0), "Avg FPS " + f"{avg_fps:.1f}")
   gui.progress_bar("prof_frame_history", clamp(avg_frame / 16.667, 0.0, 1.0), "Avg frame " + f"{avg_frame:.2f}ms")
   gui.progress_bar("prof_draw_history", clamp(avg_draw / 16.667, 0.0, 1.0), "Avg draw " + f"{avg_draw:.2f}ms")
   gui.progress_bar("prof_ui_history", clamp(avg_ui / 16.667, 0.0, 1.0), "Avg UI " + f"{avg_ui:.2f}ms")
   0
}

fn profiler_body(rs, p, hotspot, card_w, mini_w) int {
   "Runs the profiler body operation."
   _profiler_summary(rs, p, hotspot, card_w)
   _profiler_breakdown(p, mini_w)
   _profiler_counters(rs, p, hotspot)
   _profiler_history(p)
   0
}

fn _gallery_context_label(items, idx) str {
   to_str((is_list(items) ? items : ["Scene"]).get(int(idx), "Scene"))
}

fn _gallery_mode_label(idx) str {
   def i = int(idx)
   i == 0 ? "Edit" : (i == 1 ? "Paint" : "Bake")
}

fn _gallery_result(state, action="", progress=0.0) dict {
   {
      "tab": int(state.get("tab", 0)),
      "combo": int(state.get("combo", 0)),
      "radio": int(state.get("radio", 0)),
      "toggle_a": bool(state.get("toggle_a", true)),
      "toggle_b": bool(state.get("toggle_b", false)),
      "progress": progress,
      "float": float(state.get("float", 1.0)),
      "int": int(state.get("int", 0)),
      "accent": state.get("accent", gui.theme_color("accent")),
      "action": action
   }
}

fn _gallery_basics(state, card_w, phase) dict {
   mut out = _gallery_result(state, "", 0.5 + 0.5 * sin(phase * 0.7))
   def items = state.get("context_items", ["Scene"])
   gui.stat_card("gallery_ctx_card", "Context", _gallery_context_label(items, out.get("combo", 0)), "active widgets", card_w, 60.0, gui.theme_color("text"))
   gui.same_line()
   gui.stat_card("gallery_state_card", "Mode", _gallery_mode_label(out.get("radio", 0)), bool(out.get("toggle_a", true)) ? "bloom on" : "bloom off", card_w, 60.0, gui.theme_color("ok"))
   out["combo"] = gui.combo_box("demo_context", "Editor Context", items, int(out.get("combo", 0)), 0.0, 6)
   if gui.button("primary_btn", "Primary Button", 150.0) { out["action"] = "primary" }
   gui.same_line()
   if gui.small_button("small_btn", "Small") { out["action"] = "small" }
   out["toggle_a"] = gui.toggle("toggle_a", "Enable bloom", bool(out.get("toggle_a", true)))
   out["toggle_b"] = gui.checkbox("toggle_b", "Enable gizmos", bool(out.get("toggle_b", false)))
   if gui.radio_button("radio_a", "Edit Mode", int(out.get("radio", 0)) == 0) { out["radio"] = 0 }
   if gui.radio_button("radio_b", "Paint Mode", int(out.get("radio", 0)) == 1) { out["radio"] = 1 }
   if gui.radio_button("radio_c", "Bake Mode", int(out.get("radio", 0)) == 2) { out["radio"] = 2 }
   gui.progress_bar("gallery_basics_density", float(out.get("progress", 0.0)), "Interaction cadence")
   out
}

fn _gallery_metrics(state, card_w, compact, phase) dict {
   mut out = _gallery_result(state, "", 0.5 + 0.5 * sin(phase * 0.7))
   def rs = state.get("frame_stats", {})
   def fps = float(state.get("fps", 0.0))
   def last_frame_ms = float(state.get("last_frame_ms", 0.0))
   gui.stat_card("gallery_metric_fps", "Frame", f"{last_frame_ms:.2f}ms", to_str(int(fps)) + " fps", card_w, 64.0, gui.theme_color("accent"))
   gui.same_line()
   gui.stat_card("gallery_metric_draw", "Draws", to_str(_intv(rs.get("draws", 0))), _txt(state.get("renderer_hotspot", ""), "steady"), card_w, 64.0, gui.theme_color("ok"))
   if !compact {
      gui.same_line()
      gui.stat_card("gallery_metric_mem", "Budget", "streaming", "cache warm", card_w, 64.0, gui.theme_color("text_dim"))
   }
   out["float"] = gui.slider_float("demo_float", "Viewport Exposure", float(out.get("float", 1.0)), 0.1, 4.0)
   out["int"] = gui.slider_int("demo_int", "Model Index Preview", int(out.get("int", 0)), 0, max(int(state.get("model_count", 0)) - 1, 0))
   gui.progress_bar("stream_progress", float(out.get("progress", 0.0)), "Asset streaming")
   gui.progress_bar("shader_progress", 0.18 + float(out.get("progress", 0.0)) * 0.64, "Shader compilation")
   def last_ui_ms = float(state.get("last_ui_ms", 0.0))
   def last_draw_ms = float(state.get("last_draw_ms", 0.0))
   gui.progress_bar("ui_budget_progress", clamp(last_ui_ms / 8.0, 0.0, 1.0), "UI budget " + f"{last_ui_ms:.2f}ms")
   gui.progress_bar("draw_budget_progress", clamp(last_draw_ms / 8.0, 0.0, 1.0), "Draw budget " + f"{last_draw_ms:.2f}ms")
   out
}

fn _gallery_theme(state) dict {
   mut out = _gallery_result(state, "", float(state.get("progress", 0.0)))
   out["accent"] = colorpicker.edit4("gallery_accent", "Accent Tuning", out.get("accent", gui.theme_color("accent")), gui.theme_color("accent"))
   gui.set_accent(out.get("accent", gui.theme_color("accent")))
   gui.text_colored("Immediate mode theme preview", out.get("accent", gui.theme_color("accent")))
   out
}

fn gallery_body(state) dict {
   "Runs the gallery body operation."
   mut st = is_dict(state) ? state : dict(0)
   def phase = float(st.get("phase", 0.0))
   def card_w = float(st.get("card_w", 120.0))
   def compact = bool(st.get("compact", false))
   st["tab"] = gui.tab_strip("gallery_tabs", ["Basics", "Metrics", "Theme"], int(st.get("tab", 0)))
   gui.separator()
   def tab = int(st.get("tab", 0))
   if tab == 0 { return _gallery_basics(st, card_w, phase) }
   if tab == 1 { return _gallery_metrics(st, card_w, compact, phase) }
   _gallery_theme(st)
}

#main {
   def a = _action("x", "in", "cmd")
   assert(a.get("action", "") == "x" && a.get("command", "") == "cmd", "viewer panels action")
   print("✓ core.os.render.viewer.engine.ui.panels self-test passed")
}
