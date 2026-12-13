;; F3 reports frame cadence and host-side timings. Driver waits can be part
;; of begin/end. Neither is a GPU timestamp or an input latency measurement.
module core.os.ui.render.viewer.engine.performance(reset, input, presented, sample, summary, describe, draw)
use core
use core.math (min, max, floor)
use core.tbuf (f64buf_new, f64buf_load, f64buf_store)
use core.os.ui.render as gfx

def int capacity = 120
mut ptr samples = 0
mut int cursor = 0
mut int count = 0
mut int previous = 0
mut int refresh = 0
mut list labels = []
mut f64 chart_max = 50.0
mut int pending_event = 0
mut f64 last_input_ms = -1.0

fn reset() {
   cursor = 0
   count = 0
   previous = 0
   refresh = 0
   labels = []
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
   {"n": count, "fps": float(count) * 1000.0 / sum, "mean": sum / float(count),
      "p95": f64buf_load(samples, capacity + int(floor(float(95 * count - 1) / 100.0))),
      "p99": f64buf_load(samples, capacity + int(floor(float(99 * count - 1) / 100.0))),
      "max": f64buf_load(samples, capacity + count - 1)}
}

fn _ms(any v) str { f"{float(v):.2f}" }

fn describe(dict r, any scene, f64 update, f64 world, f64 ui) list {
   def h = summary()
   chart_max = max(50.0, float(h.get("p99", 0.0)) * 1.15)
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

fn draw(int font, int now, list viewport, any scene, f64 update, f64 world, f64 ui) {
   def width = float(viewport.get(2, 0.0))
   def height = float(viewport.get(3, 0.0))
   if width < 155.0 || height < 100.0 { return }
   if previous > 0 && now > previous { sample(float(now - previous) / 1000000.0) }
   previous = now
   if count < 2 || now >= refresh || labels.len == 0 {
      labels = own(describe(gfx.renderer_frame_stats(), scene, update, world, ui))
      refresh = now + 200000000
   }
   def x = float(viewport.get(0)) + 12.0
   def y = float(viewport.get(1)) + 12.0
   def w = min(420.0, width - 24.0)
   def n = min(labels.len, int(max(1.0, floor((height - 82.0) / 20.0))))
   def h = 56.0 + 20.0 * float(n)
   def teal = gfx.color_pack(0.35, 0.91, 0.81, 1.0)
   def text = gfx.color_pack(0.84, 0.90, 0.94, 1.0)
   def amber = gfx.color_pack(1.0, 0.72, 0.34, 1.0)
   def red = gfx.color_pack(1.0, 0.40, 0.39, 1.0)
   gfx.draw_rect_fast(x, y, w, h, gfx.color_pack(0.024, 0.052, 0.078, 0.96))
   gfx.draw_rect_fast(x, y, 2.0, h, teal)
   mut int i = 0
   while i < n {
      def line = to_str(labels.get(i))
      def size = float(gfx.measure_text(font, line).get(0, 0.0))
      if size <= w - 20.0 {
         gfx.draw_text(font, line, x + 12.0, y + 7.0 + 20.0 * float(i) + (i == 0 ? 0.0 : 38.0), i == 0 ? teal : text)
      }
      i += 1
   }
   def step = (w - 24.0) / float(capacity)
   i = 0
   while i < count {
      def ms = f64buf_load(samples, (cursor + capacity - count + i) % capacity)
      def bar = min(30.0, max(1.0, ms * 30.0 / chart_max))
      gfx.draw_rect_fast(x + 12.0 + float(capacity - count + i) * step, y + 59.0 - bar, max(1.0, step - 0.5), bar, ms > 33.3334 ? red : (ms > 16.6667 ? amber : teal))
      i += 1
   }
   gfx.draw_rect_fast(x + 12.0, y + 59.0 - 500.0 / chart_max, w - 24.0, 1.0, gfx.color_pack(0.72, 0.83, 0.89, 0.50))
}
