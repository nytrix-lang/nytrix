;; F3 reports frame cadence, percentile stability, stage breakdown, and GPU batch telemetry.
module core.os.ui.render.viewer.engine.performance(reset, input, presented, sample, summary, describe, draw)
use core
use core.os.ui.render.viewer.gui as gui
use core.math (min, max, floor)
use core.tbuf (f64buf_new, f64buf_load, f64buf_store)
use core.os.ui.render as gfx
use core.common as common
use core.str as str

def int capacity = 120
def int _rect_cap = 160
mut ptr samples = 0
mut int cursor = 0
mut int count = 0
mut int previous = 0
mut int refresh = 0
mut list labels = []
mut list _cached_runs = []
mut f64 chart_max = 36.0
mut int pending_event = 0
mut f64 last_input_ms = -1.0
mut f64 _last_sample_ms = 0.0
mut ptr _rect_buf = 0
mut int _colors_revision = -1
mut int _c_bg = 0
mut int _c_track = 0
mut int _c_border = 0
mut int _c_teal = 0
mut int _c_cyan = 0
mut int _c_violet = 0
mut int _c_amber = 0
mut int _c_red = 0
mut int _c_text = 0
mut int _c_dim = 0
mut int _c_guide_60 = 0
mut int _c_guide_30 = 0
mut f64 _cached_vx = -1.0
mut f64 _cached_vy = -1.0
mut f64 _cached_w = -1.0
mut f64 _cached_h = -1.0
mut f64 _cached_scale = 0.0
mut int _cached_font = 0
mut dict _last_sum = {}
mut dict _last_r = {}
mut f64 _last_upd_v = 0.0
mut f64 _last_sim_v = 0.0
mut f64 _last_world_v = 0.0
mut f64 _last_ui_v = 0.0
mut int _pt_hud_rebuild = 0
mut int _pt_hud_rects = 0
mut int _pt_hud_text = 0
mut int _pt_hud_calls = 0
mut int _pt_hud_rfs_ns = 0
mut int _pt_hud_sum_ns = 0
mut int _pt_hud_fit_ns = 0
mut int _pt_hud_label_ns = 0

fn _ensure_colors() bool {
   def int revision=gui.theme_revision()
   if revision==_colors_revision { return true }
   _c_bg = gui.theme_color_u32("popup",0.92)
   _c_track = gui.theme_color_u32("surface",0.9)
   _c_border = gui.theme_color_u32("border",0.5)
   _c_teal = gui.theme_color_u32("ok",1.0)
   _c_cyan = gui.theme_color_u32("text_dim",1.0)
   _c_violet = gui.theme_color_u32("accent",1.0)
   _c_amber = gui.theme_color_u32("warn",1.0)
   _c_red = gui.theme_color_u32("danger",1.0)
   _c_text = gui.theme_color_u32("text",1.0)
   _c_dim = gui.theme_color_u32("text_dim",1.0)
   _c_guide_60 = gui.theme_color_u32("ok",0.42)
   _c_guide_30 = gui.theme_color_u32("warn",0.42)
   _colors_revision = revision
   _cached_w = -1.0
   true
}

fn _ensure_rect_buf() ptr {
   if !_rect_buf { _rect_buf = malloc(_rect_cap * 20) }
   _rect_buf
}

fn reset() {
   cursor = 0
   count = 0
   previous = 0
   refresh = 0
   labels = []
   _cached_runs = []
   _cached_vx = -1.0
   _cached_vy = -1.0
   _cached_w = -1.0
   _cached_h = -1.0
   _last_sample_ms = 0.0
   pending_event = 0
   last_input_ms = -1.0
}

fn input(int now) {
   "Keep the first dispatch in a burst, including frames that missed presentation."
   if pending_event == 0 { pending_event = now }
}

fn presented(int now) {
   if pending_event > 0 && now >= pending_event {
      last_input_ms = float(now - pending_event) / 1000000.0
      pending_event = 0
   }
}

fn sample(f64 ms) {
   if ms <= 0.0 || is_nan(ms) || is_inf(ms) { return }
   if !samples { samples = f64buf_new(capacity * 2) }
   f64buf_store(samples, cursor, ms)
   cursor = (cursor + 1) % capacity
   if count < capacity { count += 1 }
   _last_sample_ms = ms
}

fn summary() dict {
   "Nearest-rank percentiles. Use the second half for sorting to keep graph order."
   if count == 0 { return {"n": 0} }
   mut f64 sum = 0.0
   mut int i = 0
   while i < count {
      def v = f64buf_load(samples, i)
      sum += v
      mut int j = capacity + i
      while j > capacity && f64buf_load(samples, j - 1) > v {
         f64buf_store(samples, j, f64buf_load(samples, j - 1))
         j -= 1
      }
      f64buf_store(samples, j, v)
      i += 1
   }
   def f64 mean = sum / float(count)
   mut f64 dev_sum = 0.0
   i = 0
   while i < count {
      def dv = f64buf_load(samples, i) - mean
      dev_sum += dv < 0.0 ? -dv : dv
      i += 1
   }
   def f64 min_v = f64buf_load(samples, capacity)
   def f64 p50_v = f64buf_load(samples, capacity + int(floor(float(50 * count - 1) / 100.0)))
   def f64 p95_v = f64buf_load(samples, capacity + int(floor(float(95 * count - 1) / 100.0)))
   def f64 p99_v = f64buf_load(samples, capacity + int(floor(float(99 * count - 1) / 100.0)))
   def f64 max_v = f64buf_load(samples, capacity + count - 1)
   {
      "n": count,
      "fps": float(count) * 1000.0 / sum,
      "inst_fps": _last_sample_ms > 0.0 ? (1000.0 / _last_sample_ms) : 0.0,
      "mean": mean,
      "min": min_v,
      "p50": p50_v,
      "p95": p95_v,
      "p99": p99_v,
      "max": max_v,
      "low1": p99_v > 0.0 ? (1000.0 / p99_v) : 0.0,
      "low01": max_v > 0.0 ? (1000.0 / max_v) : 0.0,
      "jitter": dev_sum / float(count),
      "last": _last_sample_ms
   }
}

fn _ms(any v) str { f"{float(v):.2f}" }

fn _ms1(any v) str { f"{float(v):.1f}" }

fn describe(dict r, any scene, f64 update, f64 world, f64 ui) list {
   def h = summary()
   chart_max = max(36.0, float(h.get("p99", 0.0)) * 1.15)
   def rate = int(float(h.get("fps", 0.0)) + 0.5)
   def heading = to_str(rate) + " FPS    " + _ms(h.get("mean", 0.0)) + " ms    " + to_str(r.get("backend", ""))
   def tri = r.contains("triangles") ? to_str(r.get("triangles")) : "n/a"
   mut rows = [
      heading,
      "P95 " + _ms(h.get("p95", 0.0)) + "   P99 " + _ms(h.get("p99", 0.0)) + "   " + to_str(count) + "f",
      "CPU ms  Upd " + _ms(update) + "  Draw " + _ms(world) + "  UI " + _ms(ui),
      "Draws " + to_str(r.get("draws", 0)) + "   Indexed " + to_str(r.get("indexed_draws", 0)) + "   Flush " + to_str(r.get("flushes", 0)),
      "Triangles " + tri + "   Vert/idx " + to_str(r.get("submitted_vertices", 0)),
      "Pipe binds " + to_str(r.get("pipeline_binds", 0)) + "   Descriptors " + to_str(r.get("descriptor_binds", 0))
   ]
   if r.contains("begin_ms") && r.contains("end_ms") {
      rows = rows.append("Host ms  Begin " + _ms(r.get("begin_ms")) + "  End " + _ms(r.get("end_ms")))
   }
   if last_input_ms >= 0.0 {
      rows = rows.append("Last event to present  " + _ms(last_input_ms) + " ms")
   }
   if is_dict(scene) && scene.contains("physics") {
      def sim = scene.get("physics")
      rows = rows.append("Sim " + _ms(sim.get("ms", 0.0)) + " ms   Contacts " + to_str(sim.get("contacts", 0)))
      rows = rows.append("Awake " + to_str(sim.get("active", 0)) + "   Sleeping " + to_str(sim.get("sleeping", 0)))
   }
   rows
}

fn _push_rect(ptr buf, int n, f64 x, f64 y, f64 w, f64 h, int col) int {
   if n >= _rect_cap || w <= 0.0 || h <= 0.0 { return n }
   def rec = buf + n * 20
   store32_f32(rec, x, 0)
   store32_f32(rec, y, 4)
   store32_f32(rec, w, 8)
   store32_f32(rec, h, 12)
   store32(rec, col, 16)
   n + 1
}

fn _fps_color(f64 fps_v) int {
   if fps_v >= 58.0 { return _c_teal }
   if fps_v >= 29.0 { return _c_amber }
   _c_red
}

fn _fit_line(int font, str line, f64 max_w) str {
   if !font { return line }
   if gfx.measure_text_plain(font, line) <= max_w { return line }
   mut n = line.len - 1
   while n >= 0 {
      def cand = str.strip(str_slice(line, 0, n)) + "..."
      if gfx.measure_text_plain(font, cand) <= max_w { return cand }
      n -= 1
   }
   ""
}

fn _metric_rows(int font, str line, f64 width) list {
   if !font || gfx.measure_text_plain(font, line) <= width { return [line] }
   mut rows = []
   mut str row = ""
   for chunk in str.split(line, "  ") {
      def str field = str.strip(chunk)
      if field == "" { continue }
      def str next = row == "" ? field : row + "  " + field
      if row != "" && gfx.measure_text_plain(font, next) > width {
         rows = rows.append(_fit_line(font, row, width))
         row = field
      } else {
         row = next
      }
   }
   if row != "" { rows = rows.append(_fit_line(font, row, width)) }
   rows
}

fn _rebuild_hud_cache(int font, dict r, any scene, f64 update, f64 world, f64 ui, f64 sim, int gpu_parts, int dyn_parts, int culled_parts, f64 x, f64 y, f64 w, int max_rows, f64 zoom) {
   def pt_rb_on = common.env_truthy("NY_UI_PERF_TEST")
   def pt_rb_t0 = pt_rb_on ? ticks() : 0
   def h = summary()
   if pt_rb_on { _pt_hud_sum_ns += ticks() - pt_rb_t0 }
   _last_sum = h
   _last_r = r
   _last_upd_v = update
   _last_sim_v = sim
   _last_world_v = world
   _last_ui_v = ui
   chart_max = max(24.0, float(h.get("p99", 0.0)) * 1.15)
   def f64 fps_v = float(h.get("fps", 0.0))
   def int rate = int(fps_v + 0.5)
   def int inst_rate = int(float(h.get("inst_fps", 0.0)) + 0.5)
   def int low1 = int(float(h.get("low1", 0.0)) + 0.5)
   def int low01 = int(float(h.get("low01", 0.0)) + 0.5)
   def f64 mean_ms = float(h.get("mean", 0.0))
   def f64 drv_ms = float(r.get("begin_ms", 0.0)) + float(r.get("end_ms", 0.0))
   def tri = r.contains("triangles") ? to_str(r.get("triangles")) : "n/a"
   def head = to_str(rate) + " FPS (" + to_str(inst_rate) + ")   " + _ms(mean_ms) + " ms   " + to_str(r.get("backend", ""))
   mut spec = [
      [head, _fps_color(fps_v)],
      ["P50 " + _ms(h.get("p50", 0.0)) + "  P95 " + _ms(h.get("p95", 0.0)) + "  P99 " + _ms(h.get("p99", 0.0)) + "   1% " + to_str(low1) + "  0.1% " + to_str(low01), _c_text],
      ["Min " + _ms(h.get("min", 0.0)) + "  Max " + _ms(h.get("max", 0.0)) + "  Jit " + _ms(h.get("jitter", 0.0)) + " ms   " + to_str(count) + "f", _c_dim],
      ["CPU  Upd " + _ms(update) + "  Sim " + _ms(sim) + "  World " + _ms(world) + "  UI " + _ms(ui) + "  Drv " + _ms(drv_ms), _c_text],
      ["Draws " + to_str(r.get("draws", 0)) + " (St " + to_str(r.get("static_draws", 0)) + "  Dy " + to_str(r.get("dynamic_draws", 0)) + "  Idx " + to_str(r.get("indexed_draws", 0)) + ")  Flush " + to_str(r.get("flushes", 0)), _c_text],
      ["Tris " + tri + "  Verts " + to_str(r.get("submitted_vertices", 0)) + "  Pipe " + to_str(r.get("pipeline_binds", 0)) + "  Desc " + to_str(r.get("descriptor_binds", 0)), _c_dim]
   ]
   if is_dict(scene) || gpu_parts > 0 || dyn_parts > 0 || culled_parts > 0 {
      spec = spec.append([
            "Scene  GPU " + to_str(gpu_parts) + "  Dyn " + to_str(dyn_parts) + "  Cull " + to_str(culled_parts) + "   Host " + _ms1(r.get("begin_ms", 0.0)) + "+" + _ms1(r.get("end_ms", 0.0)) + " ms",
            _c_teal
         ])
   }
   if last_input_ms >= 0.0 {
      spec = spec.append(["Event->Present  " + _ms(last_input_ms) + " ms", _c_amber])
   }
   if is_dict(scene) && scene.contains("physics") {
      def psim = scene.get("physics")
      spec = spec.append([
            "Physics " + _ms(psim.get("ms", 0.0)) + " ms   Contacts " + to_str(psim.get("contacts", 0)) +
            "   Awake " + to_str(psim.get("active", 0)) + "/" + to_str(psim.get("sleeping", 0)),
            _c_cyan
         ])
   }
   def pt_fit_t0 = pt_rb_on ? ticks() : 0
   def text_x = x + 12.0 * zoom
   def text_max_w = w - 24.0 * zoom
   mut runs = []
   mut text_rows = []
   mut i = 0
   while i < spec.len && text_rows.len < max_rows {
      def item = spec[i]
      def col = int(item[1])
      def text = to_str(item[0])
      def lines = i == 0 ? [_fit_line(font, text, text_max_w)] : _metric_rows(font, text, text_max_w)
      for line in lines {
         def row = text_rows.len
         if row >= max_rows { break }
         def ry = y + (row == 0 ? 8.0 : 68.0 + 19.0 * float(row)) * zoom
         text_rows = text_rows.append(line)
         runs = runs.append(line).append(text_x).append(ry).append(col)
      }
      i += 1
   }
   labels = own(text_rows)
   _cached_runs = own(runs)
   if pt_rb_on { _pt_hud_fit_ns += ticks() - pt_fit_t0 }
}

fn draw(int font, int now, list viewport, any scene, f64 update, f64 world, f64 ui, f64 sim=0.0, int gpu_parts=0, int dyn_parts=0, int culled_parts=0) {
   def width = float(viewport.get(2, 0.0))
   def height = float(viewport.get(3, 0.0))
   def zoom = gui.scale()
   if width < 155.0 * zoom || height < 107.0 * zoom { return }
   _ensure_colors()
   def buf = _ensure_rect_buf()
   if !buf { return }
   if previous > 0 && now > previous { sample(float(now - previous) / 1000000.0) }
   previous = now
   def f64 pad = 12.0 * zoom
   def f64 x = float(viewport.get(0)) + pad
   def f64 y = float(viewport.get(1)) + pad
   def f64 w = min(460.0 * zoom, width - 2.0 * pad)
   def int max_rows = int(floor((height / zoom - 88.0) / 19.0))
   def bool geom_changed = x != _cached_vx || y != _cached_vy || w != _cached_w ||
   float(max_rows) != _cached_h || zoom != _cached_scale || font != _cached_font
   def pt_on = common.env_truthy("NY_UI_PERF_TEST")
   def pt_t0 = pt_on ? ticks() : 0
   if count < 2 || now >= refresh || _cached_runs.len == 0 || geom_changed {
      def pt_rfs0 = pt_on ? ticks() : 0
      def fr_stats = gfx.renderer_frame_stats()
      if pt_on { _pt_hud_rfs_ns += ticks() - pt_rfs0 }
      _rebuild_hud_cache(font, fr_stats, scene, update, world, ui, sim, gpu_parts, dyn_parts, culled_parts, x, y, w, max_rows, zoom)
      _cached_vx = x
      _cached_vy = y
      _cached_w = w
      _cached_h = float(max_rows)
      _cached_scale = zoom
      _cached_font = font
      refresh = now + 200000000
   }
   def pt_t1 = pt_on ? ticks() : 0
   if pt_on { _pt_hud_rebuild += pt_t1 - pt_t0 }
   def int n = max(1, labels.len)
   def f64 h = (76.0 + 19.0 * float(n)) * zoom
   def f64 fps_v = float(_last_sum.get("fps", 0.0))
   def int head_col = count > 0 ? _fps_color(fps_v) : _c_teal
   mut int rn = 0
   rn = _push_rect(buf, rn, x, y, w, h, _c_bg)
   rn = _push_rect(buf, rn, x, y, 2.0 * zoom, h, head_col)
   ;; Sparkline bars for the ring buffer
   def f64 graph_x = x + pad
   def f64 graph_y = y + 31.0 * zoom
   def f64 graph_w = w - 2.0 * pad
   def f64 graph_h = 38.0 * zoom
   rn = _push_rect(buf, rn, graph_x, graph_y, graph_w, graph_h, _c_track)
   def f64 step = graph_w / float(capacity)
   def f64 bar_w = min(step, max(1.0, step - 0.5))
   mut int i = 0
   while i < count {
      def ms = f64buf_load(samples, (cursor + capacity - count + i) % capacity)
      def bar = min(graph_h, max(1.0, ms * graph_h / chart_max))
      def bcol = ms > 33.3334 ? _c_red : (ms > 16.6667 ? _c_amber : _c_teal)
      rn = _push_rect(buf, rn, graph_x + float(capacity - count + i) * step, graph_y + graph_h - bar, bar_w, bar, bcol)
      i += 1
   }
   ;; 60 FPS (16.67ms) and 30 FPS (33.33ms) reference lines
   def f64 g60_y = graph_y + graph_h - min(graph_h - 1.0, 16.6667 * graph_h / chart_max)
   rn = _push_rect(buf, rn, graph_x, g60_y, graph_w, 1.0, _c_guide_60)
   if chart_max >= 34.0 {
      def f64 g30_y = graph_y + graph_h - min(graph_h - 1.0, 33.3334 * graph_h / chart_max)
      rn = _push_rect(buf, rn, graph_x, g30_y, graph_w, 1.0, _c_guide_30)
   }
   ;; Stacked CPU + Driver stage bar (Upd/Sim | World | UI | Drv)
   def f64 bar_y = y + 73.0 * zoom
   def f64 bar_h = 4.0 * zoom
   def f64 drv_ms = float(_last_r.get("begin_ms", 0.0)) + float(_last_r.get("end_ms", 0.0))
   def f64 tot_stage = max(0.001, _last_upd_v + _last_world_v + _last_ui_v + drv_ms)
   def f64 w_upd = graph_w * (_last_upd_v / tot_stage)
   def f64 w_wld = graph_w * (_last_world_v / tot_stage)
   def f64 w_ui = graph_w * (_last_ui_v / tot_stage)
   def f64 w_drv = max(0.0, graph_w - w_upd - w_wld - w_ui)
   rn = _push_rect(buf, rn, graph_x, bar_y, w_upd, bar_h, _c_amber)
   rn = _push_rect(buf, rn, graph_x + w_upd, bar_y, w_wld, bar_h, _c_cyan)
   rn = _push_rect(buf, rn, graph_x + w_upd + w_wld, bar_y, w_ui, bar_h, _c_violet)
   rn = _push_rect(buf, rn, graph_x + w_upd + w_wld + w_ui, bar_y, w_drv, bar_h, _c_red)
   gfx.draw_rects_fast_ptr(buf, rn, 20)
   def pt_t2 = pt_on ? ticks() : 0
   if pt_on { _pt_hud_rects += pt_t2 - pt_t1 }
   if _cached_runs.len >= 4 {
      gfx.draw_text_runs_flat_colors(font, _cached_runs)
   }
   if pt_on {
      _pt_hud_text += ticks() - pt_t2
      _pt_hud_calls += 1
      if _pt_hud_calls >= 16 {
         print("[hudprof] calls=" + to_str(_pt_hud_calls) +
            " rebuild_us=" + to_str(float(_pt_hud_rebuild) / 1000.0 / float(_pt_hud_calls)) +
            " rects_us=" + to_str(float(_pt_hud_rects) / 1000.0 / float(_pt_hud_calls)) +
            " text_us=" + to_str(float(_pt_hud_text) / 1000.0 / float(_pt_hud_calls)) +
            " rfs_tot_us=" + to_str(float(_pt_hud_rfs_ns) / 1000.0) +
            " sum_tot_us=" + to_str(float(_pt_hud_sum_ns) / 1000.0) +
            " fit_tot_us=" + to_str(float(_pt_hud_fit_ns) / 1000.0))
         _pt_hud_rebuild, _pt_hud_rects, _pt_hud_text = 0, 0, 0
         _pt_hud_rfs_ns, _pt_hud_sum_ns, _pt_hud_fit_ns = 0, 0, 0
         _pt_hud_calls = 0
      }
   }
}
