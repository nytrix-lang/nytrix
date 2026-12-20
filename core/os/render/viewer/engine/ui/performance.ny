;; F3 reports frame cadence, percentile stability, stage breakdown, and GPU batch telemetry.
module core.os.render.viewer.engine.ui.performance(reset, input, presented, sample, summary, describe, draw,
   cadence_label, hud_rect, panel_rect, detail_groups, details_visible, set_details, panel,
   mode, mode_count, mode_name, set_mode, cycle_mode, set_mode_name)
use core
use core.str as str
use core.os.render.viewer.toolkit.gui as gui
use core.math (min, max, floor)
use core.tbuf (f64buf_new, f64buf_load, f64buf_store)
use core.os.render as gfx
use core.os.render.viewer.diagnostics.dump as ui_profile
use core.os.render.viewer.engine.assets.loading as loading

def int capacity = 120
mut ptr samples = 0
mut int cursor = 0
mut int count = 0
mut int previous = 0
mut int refresh = 0
mut list _cached_runs = []
mut f64 chart_max = 36.0
mut int pending_event = 0
mut f64 last_input_ms = -1.0
mut f64 _last_sample_ms = 0.0
mut list _cached_rect = []
mut int _cached_theme = -1
mut int _cached_font = 0
mut f64 _cached_scale = 0.0
mut bool _cached_lock=false
mut dict _cached_summary = {}
mut list _detail_groups = []
mut bool _details_open=false
mut bool _expanded=false
mut int _pt_hud_rebuild = 0
mut int _pt_hud_rects = 0
mut int _pt_hud_text = 0
mut int _pt_hud_calls = 0
mut int _pt_hud_rfs_ns = 0
mut int _pt_hud_sum_ns = 0
mut int _pt_hud_fit_ns = 0
mut int _mode = 0
mut list _cached_bars = []
mut list _cached_chart = []
mut list _cached_guide = []
mut list _cached_tiles = []
def int _HUD_MODE_COUNT = 6

fn mode() int { _mode }

fn mode_count() int { _HUD_MODE_COUNT }

fn mode_name(int m=-1) str {
   def idx = m < 0 ? _mode : m
   match idx {
      0 -> "Overview"
      1 -> "Frame graph"
      2 -> "CPU breakdown"
      3 -> "Renderer"
      4 -> "Scene"
      5 -> "All"
      _ -> "Overview"
   }
}

fn set_mode(int m) bool {
   if m < 0 || m >= _HUD_MODE_COUNT { return false }
   if m != _mode {
      _mode = m
      refresh = 0
   }
   true
}

fn cycle_mode(int delta) bool {
   if delta == 0 { return true }
   mut int n = (_mode + delta) % _HUD_MODE_COUNT
   if n < 0 { n += _HUD_MODE_COUNT }
   set_mode(n)
}

fn set_mode_name(str name) bool {
   def s = str.lower(str.strip(name))
   if s == "0" || s == "overview" || s == "over" || s == "o" { return set_mode(0) }
   if s == "1" || s == "graph" || s == "frames" || s == "frame" || s == "g" { return set_mode(1) }
   if s == "2" || s == "cpu" || s == "timing" || s == "c" { return set_mode(2) }
   if s == "3" || s == "renderer" || s == "draw" || s == "gpu" || s == "r" { return set_mode(3) }
   if s == "4" || s == "scene" || s == "physics" || s == "s" { return set_mode(4) }
   if s == "5" || s == "all" || s == "dev" || s == "a" { return set_mode(5) }
   false
}

fn reset() {
   cursor = 0
   count = 0
   previous = 0
   refresh = 0
   _cached_runs = []
   _cached_rect = []
   _cached_summary = {}
   _detail_groups = []
   _cached_bars = []
   _cached_chart = []
   _cached_guide = []
   _cached_tiles = []
   _last_sample_ms = 0.0
   pending_event = 0
   last_input_ms = -1.0
}

fn input(int now) {
   "Keep the first dispatch in a burst, including frames that missed presentation."
   if pending_event == 0 { pending_event = now }
}

fn presented(int now) {
   if previous > 0 && now > previous { sample(float(now - previous) / 1000000.0) }
   previous = now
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
   def int p999_i = int(floor((99.9 * float(count) - 1.0) / 100.0))
   if p999_i < 0 { p999_i = 0 }
   if p999_i >= count { p999_i = count - 1 }
   def f64 p999_v = f64buf_load(samples, capacity + p999_i)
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
      "low01": p999_v > 0.0 ? (1000.0 / p999_v) : 0.0,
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

fn cadence_label(dict h) str {
   "Shows measured presentation cadence, never the inverse of CPU work time."
   if int(h.get("n",0))<=0 { return "Collecting frames" }
   to_str(int(float(h.get("fps",0.0))+0.5))+" FPS  "+_ms(h.get("mean",0.0))+" ms"
}

fn hud_rect(list viewport,f64 z=1.0) list {
   "Compact passive bottom-left HUD tiled into aligned metric cards and a graph strip."
   if viewport.len!=4 || !(z>0.0) { return [] }
   def w=float(viewport[2]), h=float(viewport[3]), pad=8.0*z
   if w<100.0*z || h<68.0*z { return [] }
   def pw=min(440.0*z,w-2.0*pad)
   if pw<100.0*z { return [] }
   def ph=111.0*z
   if h<ph+2.0*pad { return [] }
   [float(viewport[0])+pad,float(viewport[1])+h-ph-pad,pw,ph]
}

fn panel_rect(list viewport,f64 z=1.0,bool expanded=false) list {
   "Bounds the opt-in scrollable details panel to the current viewport."
   if viewport.len!=4 || !(z>0.0) { return [] }
   def w=float(viewport[2]), h=float(viewport[3]), pad=8.0*z
   if w<164.0*z || h<100.0*z { return [] }
   def pw=min(326.0*z,w-2.0*pad)
   def ph=min((expanded ? 460.0 : 216.0)*z,h-2.0*pad)
   [float(viewport[0])+w-pw-pad,float(viewport[1])+pad,pw,ph]
}

fn details_visible() bool { _details_open && gui.window_visible("frame_profiler") }

fn set_details(bool shown) bool {
   if shown!=_details_open || shown!=gui.window_visible("frame_profiler") {
      _details_open=shown
      if !shown { _expanded=false }
      refresh=0
      gui.show_window("frame_profiler",shown)
   }
   shown
}

fn _time(any v) str {
   def n=float(v)
   n>0.0 && !is_nan(n) && !is_inf(n) ? _ms(n)+" ms" : "Not sampled"
}

fn _counter(dict r,str key) str {
   r.contains(key) ? to_str(int(r.get(key,0))) : "n/a"
}

fn detail_groups(dict h,dict r,any scene,f64 update,f64 world,f64 ui,f64 sim=0.0,int gpu_parts=0,int dyn_parts=0,int culled_parts=0,f64 events=0.0,f64 gui_prep=0.0,f64 cpu_frame=0.0) list {
   "Read-only metrics grouped by measurement source. CPU durations can overlap; none is GPU execution time."
   def ready=int(h.get("n",0))>0
   mut cadence=[
      ["Samples",to_str(h.get("n",0))],
      ["Last interval",ready ? _time(h.get("last",0.0)) : "Not sampled"],
      ["Mean interval",ready ? _time(h.get("mean",0.0)) : "Not sampled"],
      ["Median (P50)",ready ? _time(h.get("p50",0.0)) : "Not sampled"],
      ["P95",ready ? _time(h.get("p95",0.0)) : "Not sampled"],
      ["P99",ready ? _time(h.get("p99",0.0)) : "Not sampled"],
      ["Minimum",ready ? _time(h.get("min",0.0)) : "Not sampled"],
      ["Maximum",ready ? _time(h.get("max",0.0)) : "Not sampled"],
      ["Mean deviation",ready ? _ms(h.get("jitter",0.0))+" ms" : "Not sampled"],
      ["FPS at P99",ready ? _ms1(h.get("low1",0.0)) : "Not sampled"],
      ["FPS at P99.9",ready ? _ms1(h.get("low01",0.0)) : "Not sampled"]
   ]
   if last_input_ms>=0.0 { cadence=cadence.append(["Event to present",_ms(last_input_ms)+" ms"]) }
   def cpu=[
      ["Frame work",_time(cpu_frame)], ["Update",_time(update)], ["Pre + events",_time(events)],
      ["GUI prep",_time(gui_prep)], ["Simulation",_time(sim)], ["World draw",_time(world)], ["UI draw",_time(ui)],
      ["Begin frame",_time(r.get("begin_ms",0.0))], ["End frame",_time(r.get("end_ms",0.0))],
      ["Flush",_time(r.get("flush_ms",0.0))], ["State sync",_time(r.get("syncpc_ms",0.0))]
   ]
   ;; Only completed device timestamps count as GPU time.
   def gpu_ms=float(r.get("gpu_ms",0.0))
   mut gpu=[
      ["GPU execution",gpu_ms>0.0 ? _time(gpu_ms) : "Not measured"], ["Backend",to_str(r.get("backend","n/a"))],
      ["Draws",_counter(r,"draws")], ["Static draws",_counter(r,"static_draws")],
      ["Dynamic draws",_counter(r,"dynamic_draws")], ["Indexed draws",_counter(r,"indexed_draws")],
      ["Indirect draws",_counter(r,"indirect_draws")], ["Flushes",_counter(r,"flushes")],
      ["Triangles",_counter(r,"triangles")], ["Vertices / indices",_counter(r,"submitted_vertices")],
      ["Pipeline binds",_counter(r,"pipeline_binds")], ["Descriptor binds",_counter(r,"descriptor_binds")]
   ]
   if r.contains("samples") {
      gpu=gpu.append(["Render extent",_counter(r,"extent_w")+" × "+_counter(r,"extent_h")])
      gpu=gpu.append(["MSAA samples",_counter(r,"samples")])
      gpu=gpu.append(["Indirect draws",_counter(r,"indirect_draws")])
      if r.get("vertex_limit_hit",false) { gpu=gpu.append(["Vertex buffer","Capacity exceeded"]) }
   }
   mut scene_rows=[]
   if is_dict(scene) {
      scene_rows=[["GPU parts",to_str(gpu_parts)],["Dynamic parts",to_str(dyn_parts)],["Culled parts",to_str(culled_parts)]]
      def ps=scene.get("physics",0)
      if is_dict(ps) {
         scene_rows=scene_rows.append(["Physics time",_time(ps.get("ms",0.0))])
         scene_rows=scene_rows.append(["Contacts",to_str(ps.get("contacts",0))])
         scene_rows=scene_rows.append(["Awake bodies",to_str(ps.get("active",0))])
         scene_rows=scene_rows.append(["Sleeping bodies",to_str(ps.get("sleeping",0))])
      }
   } else { scene_rows=[["Scene","No scene loaded"]] }
   [["cadence","Frame cadence",cadence],["cpu","CPU timing",cpu],
      ["gpu","GPU & submission",gpu],["scene","Scene & physics",scene_rows]]
}

fn panel(list viewport,f64 z=1.0) bool {
   "Draws the opt-in profiler as a compact scrollable GUI window. All detailed groups start folded."
   if !details_visible() { return false }
   def rect=panel_rect(viewport,z,_expanded)
   if rect.len!=4 { set_details(false) return false }
   def opts={"pinned":true,"movable":false,"resizable":false,"collapsible":false,"scrollable":true,"closable":true}
   if gui.begin_window("frame_profiler","Frame Profiler",float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),opts) {
      def locked=ui_profile.parity_lock_stats_enabled()
      def ready=!locked && int(_cached_summary.get("n",0))>0
      if gui.remaining_w()>=264.0*z {
         gui.layout_row([0.0,0.0,0.0],4.0*z)
         gui.stat_card("perf_fps","FPS",ready ? to_str(int(float(_cached_summary.get("fps",0.0))+0.5)) : "—","",0.0,58.0*z)
         gui.stat_card("perf_mean","Mean",ready ? _ms(_cached_summary.get("mean",0.0))+" ms" : "—","",0.0,58.0*z)
         gui.stat_card("perf_p99","P99",ready ? _ms(_cached_summary.get("p99",0.0))+" ms" : "—","",0.0,58.0*z)
      } else {
         gui.text(locked ? "Timing locked for capture" : cadence_label(_cached_summary))
      }
      gui.spacer_px(4.0*z)
      mut bool expanded=false
      ;; Keep controls available during the first frame, before the next
      ;; completed renderer sample has been published to the display cache.
      def groups=!locked && _detail_groups.len>0 ? _detail_groups : detail_groups({}, {}, nil, 0.0,0.0,0.0)
      for group in groups {
         def id=to_str(group[0])
         if gui.collapsing_header("perf_"+id,group[1],false) {
            expanded=true
            for i in range(group[2].len) {
               def row=group[2][i]
               if gui.remaining_w()<202.0*z {
                  gui.text_colored(row[0],"text_dim")
                  gui.text(row[1])
               } else {
                  gui.property_row("perf_"+id+"_"+to_str(i),row[0],row[1],id=="gpu" && i==0 ? "accent" : 0)
               }
            }
         }
      }
      _expanded=expanded
   }
   gui.end_window()
   if gui.window_closed("frame_profiler") || !gui.window_visible("frame_profiler") { set_details(false) }
   details_visible()
}

fn _short_count(any v) str {
   def n=float(v)
   if n>=1000000000.0 { return _ms1(n/1000000000.0)+"B" }
   if n>=1000000.0 { return _ms1(n/1000000.0)+"M" }
   if n>=1000.0 { return _ms1(n/1000.0)+"k" }
   to_str(int(n))
}

fn _build_bars(list rect,f64 z,f64 maxv,f64 height,f64 bottom) list {
   if rect.len!=4 || count<=0 || maxv<=0.0 || height<=0.0 { return [] }
   def gx=float(rect[0])+8.0*z
   def gw=float(rect[2])-16.0*z
   if gw<=0.0 { return [] }
   def cols=min(64,max(8,int(gw/(2.0*z))))
   def colw=gw/float(cols)
   def ok=gui.theme_color_u32("ok",0.95)
   def mid=gui.theme_color_u32("warn",0.95)
   def bad=gui.theme_color_u32("danger",0.95)
   def start=(cursor+capacity-count)%capacity
   mut list out=[]
   mut int c=0
   while c<cols {
      def int i0=int(floor(float(c*count)/float(cols)))
      mut int i1=int(floor(float((c+1)*count)/float(cols)))
      if i1<=i0 { i1=i0+1 }
      if i1>count { i1=count }
      mut f64 peak=0.0
      mut int i=i0
      while i<i1 {
         def v=f64buf_load(samples,(start+i)%capacity)
         if v>peak { peak=v }
         i+=1
      }
      if peak>0.0 {
         def frac=min(1.0,peak/maxv)
         def bh=max(1.0,frac*height)
         out=out.append([gx+float(c)*colw,bottom-bh,max(1.0,colw-0.5*z),bh,peak<=16.7 ? ok : (peak<=33.3 ? mid : bad)])
      }
      c+=1
   }
   out
}

fn _tile_runs(list runs,str title,list rows,f64 tx,f64 ty,f64 tw,f64 th,f64 z,any measure,int accent,int primary,int dim) list {
   mut list out=runs
   def pad=5.0*z
   out=out.append(loading.fit_text(title,max(1.0,tw-pad*2.0),measure)).append(tx+pad).append(ty+2.0*z).append(accent)
   def label_w=min(68.0*z,max(12.0*z,tw*0.43))
   def value_x=tx+pad+label_w+2.0*z
   def value_w=max(6.0*z,tx+tw-pad-value_x)
   mut i=0
   def row_h=rows.len>5 ? 11.0*z : (rows.len==4 ? 16.0*z : 12.0*z)
   while i<rows.len && i<6 && 15.0*z+float(i+1)*row_h<=th {
      def row=rows[i]
      def ry=ty+15.0*z+float(i)*row_h
      out=out.append(loading.fit_text(to_str(row.get(0,"")),label_w,measure)).append(tx+pad).append(ry).append(dim)
      def value=loading.fit_text(to_str(row.get(1,"")),value_w,measure)
      out=out.append(value).append(tx+tw-pad-float(measure(value))).append(ry).append(primary)
      i+=1
   }
   out
}

fn _rebuild_runs(int font,list rect,f64 z,dict h,dict r,any scene,f64 update,f64 world,f64 ui,f64 sim,int gpu_parts,int dyn_parts,int culled_parts,f64 events,f64 gui_prep,f64 cpu_frame,bool locked) list {
   _cached_bars=[]
   _cached_chart=[]
   _cached_guide=[]
   _cached_tiles=[]
   if rect.len!=4 { return [] }
   def x=float(rect[0])+8.0*z, y=float(rect[1]), w=float(rect[2])-16.0*z
   def c=gui.theme_color_u32("text",1.0)
   def dim=gui.theme_color_u32("text_dim",1.0)
   def accent=gui.theme_color_u32("accent",1.0)
   def measure=fn(str s) f64 {
      def v=float(gfx.measure_text_plain(font,s))
      v>0.0 ? v : float(s.len)*8.7
   }
   if locked { return [loading.fit_text("Timing locked",w,measure),x,y+6.0*z,c] }
   def ready=int(h.get("n",0))>0
   if !ready {
      def tag=["OVERVIEW","GRAPH","CPU","RENDER","SCENE","ALL"][_mode<0 || _mode>=_HUD_MODE_COUNT ? 0 : _mode]
      return [loading.fit_text(tag+"  "+cadence_label(h),w,measure),x,y+6.0*z,c]
   }
   def rate=int(float(h.get("fps",0.0))+0.5)
   def mean=float(h.get("mean",0.0))
   def rich=_mode==0 || _mode==5
   def wide=rich && float(rect[2])>=420.0*z
   def cols=wide ? 4 : 2
   def tile_count=rich ? 4 : 2
   def tile_h=(rich && !wide ? 42.0 : 86.0)*z
   def gap=4.0*z
   def tile_w=(w-gap*float(cols-1))/float(cols)
   def grid_top=y+4.0*z
   mut int contacts=0, awake=0, asleep=0
   if is_dict(scene) {
      def ps=scene.get("physics",0)
      if is_dict(ps) {
         contacts=int(ps.get("contacts",0))
         awake=int(ps.get("active",0))
         asleep=int(ps.get("sleeping",0))
      }
   }
   mut list titles=["FRAME","CPU","RENDER","SCENE"]
   mut list r0=[], r1=[], r2=[], r3=[]
   if rich {
      r0=[["FPS",to_str(rate)],["Mean",_ms(mean)+" ms"]]
      r1=[["Work",_ms(cpu_frame)+" ms"],["UI",_ms1(ui)+" ms"]]
      r2=[["Draws",_counter(r,"draws")],["Tris",_short_count(r.get("triangles",0))]]
      r3=[["Parts",to_str(gpu_parts)],["Culled",to_str(culled_parts)]]
      if wide {
         r0=r0.append(["P95",_ms1(h.get("p95",0.0))+" ms"]).append(["P99",_ms1(h.get("p99",0.0))+" ms"])
         r1=r1.append(["Update",_ms1(update)+" ms"]).append(["World",_ms1(world)+" ms"])
         r2=r2.append(["Binds",_counter(r,"pipeline_binds")]).append(["Flush",_counter(r,"flushes")])
         r3=r3.append(["Moving",to_str(dyn_parts)]).append(["Awake",to_str(awake)])
         if _mode==5 {
            r0=r0.append(["Max",_ms1(h.get("max",0.0))]).append(["Jitter",_ms1(h.get("jitter",0.0))])
            r1=r1.append(["Sim",_ms1(sim)]).append(["Prep",_ms1(gui_prep)])
            r2=r2.append(["Static",_counter(r,"static_draws")]).append(["Index",_counter(r,"indexed_draws")])
            r3=r3.append(["Sleep",to_str(asleep)]).append(["Hits",to_str(contacts)])
         }
      } elif _mode==5 {
         r0=[["P95",_ms1(h.get("p95",0.0))],["P99",_ms1(h.get("p99",0.0))]]
         r1=[["Update",_ms1(update)],["World",_ms1(world)]]
         r2=[["Binds",_counter(r,"pipeline_binds")],["Flush",_counter(r,"flushes")]]
         r3=[["Awake",to_str(awake)],["Sleep",to_str(asleep)]]
      }
   } elif _mode==1 {
      titles=["CADENCE","STABILITY"]
      r0=[["FPS",to_str(rate)],["mean",_ms(mean)+" ms"],["p95",_ms1(h.get("p95",0.0))],["p99",_ms1(h.get("p99",0.0))],["max",_ms1(h.get("max",0.0))],["last",_ms(h.get("last",0.0))+" ms"]]
      r1=[["jitter",_ms1(h.get("jitter",0.0))+" ms"],["FPS p99",_ms1(h.get("low1",0.0))],["FPS p99.9",_ms1(h.get("low01",0.0))],["samples",to_str(h.get("n",0))],["interval",_ms(h.get("last",0.0))+" ms"],["history",to_str(count)+"f"]]
   } elif _mode==2 {
      titles=["CPU FRAME","STAGES"]
      r0=[["frame work",_ms(cpu_frame)+" ms"],["pre + evt",_ms1(events)],["GUI prep",_ms1(gui_prep)],["begin",_time(r.get("begin_ms",0.0))],["end",_time(r.get("end_ms",0.0))],["flush/sync",_ms1(r.get("flush_ms",0.0))+"/"+_ms1(r.get("syncpc_ms",0.0))]]
      r1=[["update",_ms1(update)],["world",_ms1(world)],["UI draw",_ms1(ui)],["simulation",_ms1(sim)],["GUI/evt",_ms1(gui_prep)+"/"+_ms1(events)],["host",_ms1(float(r.get("begin_ms",0.0))+float(r.get("end_ms",0.0)))]]
   } elif _mode==3 {
      titles=["SUBMISSION","GEOMETRY"]
      r0=[["backend",to_str(r.get("backend","?"))],["draws",_counter(r,"draws")],["dynamic",_counter(r,"dynamic_draws")],["indexed",_counter(r,"indexed_draws")],["flushes",_counter(r,"flushes")],["indirect",_counter(r,"indirect_draws")]]
      r1=[["triangles",_short_count(r.get("triangles",0))],["verts/idx",_counter(r,"submitted_vertices")],["pipeline",_counter(r,"pipeline_binds")],["descriptors",_counter(r,"descriptor_binds")],["static",_counter(r,"static_draws")],["backend",to_str(r.get("backend","?"))]]
   } else {
      titles=["PARTS","BODIES"]
      r0=[["GPU parts",to_str(gpu_parts)],["dynamic",to_str(dyn_parts)],["culled",to_str(culled_parts)],["physics",_ms1(sim)+" ms"],["contacts",to_str(contacts)],["awake/slp",to_str(awake)+"/"+to_str(asleep)]]
      r1=[["FPS",to_str(rate)],["mean",_ms(mean)+" ms"],["P99",_ms1(h.get("p99",0.0))+" ms"],["samples",to_str(h.get("n",0))],["awake",to_str(awake)],["sleeping",to_str(asleep)]]
   }
   def rows_by_tile=[r0,r1,r2,r3]
   def tile_bg=gui.theme_color_u32("surface_hover",0.32)
   mut list runs=[]
   mut int t=0
   while t<tile_count {
      def col=t%cols, row=t/cols
      def tx=x+float(col)*(tile_w+gap)
      def ty=grid_top+float(row)*(tile_h+gap)
      _cached_tiles=_cached_tiles.append([tx,ty,tile_w,tile_h,tile_bg])
      runs=_tile_runs(runs,titles[t],rows_by_tile[t],tx,ty,tile_w,tile_h,z,measure,accent,c,dim)
      t+=1
   }
   chart_max=max(36.0,max(float(h.get("max",0.0))*1.08,float(h.get("p99",0.0))*1.15))
   def bottom=y+float(rect[3])-3.0*z
   def height=12.0*z
   def top=bottom-height
   _cached_chart=[x,top,w,height,gui.theme_color_u32("surface_hover",0.55)]
   if chart_max>16.7 {
      _cached_guide=[x,top+height-(16.7/chart_max)*height,w,1.0*z,gui.theme_color_u32("border",0.55)]
   }
   _cached_bars=_build_bars(rect,z,chart_max,height,bottom)
   runs
}

fn draw(int font, int now, list viewport, any scene, f64 update, f64 world, f64 ui, f64 sim=0.0, int gpu_parts=0, int dyn_parts=0, int culled_parts=0, f64 events=0.0, f64 gui_prep=0.0, f64 cpu_frame=0.0) {
   def z=gui.scale()
   def rect=hud_rect(viewport,z)
   def detail=details_visible()
   if rect.len!=4 && !detail { return }
   def locked=ui_profile.parity_lock_stats_enabled()
   def revision=gui.theme_revision()
   def geom_changed=rect!=_cached_rect || z!=_cached_scale || font!=_cached_font || revision!=_cached_theme || locked!=_cached_lock
   def pt_on=ui_profile.perf_test_enabled()
   def pt_t0=pt_on ? ticks() : 0
   if now>=refresh || geom_changed || (_cached_summary.get("n",0)==0 && count>0 && !locked) {
      def t_sum=pt_on ? ticks() : 0
      _cached_summary=own(locked ? {} : summary())
      if pt_on { _pt_hud_sum_ns+=ticks()-t_sum }
      def need_r=detail || _mode==0 || _mode==2 || _mode==3 || _mode==5
      def t_rfs=pt_on ? ticks() : 0
      def r=(need_r && !locked) ? gfx.renderer_frame_stats() : {}
      if pt_on && need_r { _pt_hud_rfs_ns+=ticks()-t_rfs }
      if detail {
         _detail_groups=own(locked ? detail_groups({}, {}, nil,0.0,0.0,0.0) :
            detail_groups(_cached_summary,r,scene,update,world,ui,sim,gpu_parts,dyn_parts,culled_parts,events,gui_prep,cpu_frame))
      }
      def t_fit=pt_on ? ticks() : 0
      if !detail { _cached_runs=own(_rebuild_runs(font,rect,z,_cached_summary,r,scene,update,world,ui,sim,gpu_parts,dyn_parts,culled_parts,events,gui_prep,cpu_frame,locked)) }
      if pt_on { _pt_hud_fit_ns+=ticks()-t_fit }
      _cached_rect=own(rect)
      _cached_scale=z _cached_font=font _cached_theme=revision _cached_lock=locked
      refresh=now+200000000
   }
   def pt_t1=pt_on ? ticks() : 0
   if pt_on { _pt_hud_rebuild+=pt_t1-pt_t0 }
   if !detail && rect.len==4 {
      gfx.draw_rect_fast(float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),gui.theme_color_u32("popup",0.86))
   }
   def pt_t2=pt_on ? ticks() : 0
   if pt_on { _pt_hud_rects+=pt_t2-pt_t1 }
   if !detail && rect.len==4 && (_cached_chart.len>=5 || _cached_runs.len>=4) {
      gfx.scissor_push(float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]))
      for tile in _cached_tiles {
         gfx.draw_rect_fast(float(tile[0]),float(tile[1]),float(tile[2]),float(tile[3]),int(tile[4]))
      }
      if _cached_chart.len>=5 {
         gfx.draw_rect_fast(float(_cached_chart[0]),float(_cached_chart[1]),float(_cached_chart[2]),float(_cached_chart[3]),int(_cached_chart[4]))
      }
      if _cached_guide.len>=5 {
         gfx.draw_rect_fast(float(_cached_guide[0]),float(_cached_guide[1]),float(_cached_guide[2]),float(_cached_guide[3]),int(_cached_guide[4]))
      }
      for bar in _cached_bars {
         gfx.draw_rect_fast(float(bar[0]),float(bar[1]),float(bar[2]),float(bar[3]),int(bar[4]))
      }
      if _cached_runs.len>=4 {
         gfx.draw_text_runs_flat_colors(font,_cached_runs)
      }
      gfx.scissor_pop()
   }
   if pt_on {
      _pt_hud_text+=ticks()-pt_t2
      _pt_hud_calls+=1
      if _pt_hud_calls>=16 {
         if ui_profile.env_truthy_cached("NY_UI_HUDPROF") {
            print("[hudprof] calls="+to_str(_pt_hud_calls)+
               " rebuild_us="+to_str(float(_pt_hud_rebuild)/1000.0/float(_pt_hud_calls))+
               " rects_us="+to_str(float(_pt_hud_rects)/1000.0/float(_pt_hud_calls))+
               " text_us="+to_str(float(_pt_hud_text)/1000.0/float(_pt_hud_calls))+
               " rfs_tot_us="+to_str(float(_pt_hud_rfs_ns)/1000.0)+
               " sum_tot_us="+to_str(float(_pt_hud_sum_ns)/1000.0)+
               " fit_tot_us="+to_str(float(_pt_hud_fit_ns)/1000.0))
         }
         _pt_hud_rebuild,_pt_hud_rects,_pt_hud_text=0,0,0
         _pt_hud_rfs_ns,_pt_hud_sum_ns,_pt_hud_fit_ns=0,0,0
         _pt_hud_calls=0
      }
   }
}
