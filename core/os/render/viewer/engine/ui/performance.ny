;; The F3 live view: one themed card with a page per question (how smooth, what
;; costs time, what is drawn, where am I) over a graph of every presented frame.
module core.os.render.viewer.engine.ui.performance(reset, input, presented, sample, summary, describe, draw,
   cadence_label, hud_rect, panel_rect, detail_groups, details_visible, set_details, panel,
   mode, mode_count, mode_name, set_mode, cycle_mode, set_mode_name)
use core
use core.str as str
use core.os.render.viewer.toolkit.gui as gui
use core.math (min, max, floor, sqrt)
use core.tbuf (f64buf_new, f64buf_load, f64buf_store)
use core.os.render as gfx
use core.os.render.viewer.diagnostics.dump as ui_profile
use core.os.render.viewer.engine.assets.loading as loading
use core.os.info as sysinfo
use core.os.platform as os_platform
use core.os (file_read)

def int capacity = 120
mut ptr samples = 0
mut int cursor = 0
mut int count = 0
mut int previous = 0
mut int refresh = 0
mut list _cached_runs = []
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
mut int _hud_page = 0

;; Overview header, Graphy style: the big frame rate and its colour, then
;; the min/avg/max fps and ms beside it, as text runs. Built with the rows.
mut list _head_big = []
def int _HUD_MODE_COUNT = 7

;; System page (Graphy's "Advanced"): OS, CPU, threads and RAM are read
;; once on first view, since some probes start a process; the GPU comes
;; from the renderer's adapter name and the screen from the viewport.
mut list _system_static = []
mut list _screen_size = [0, 0]

fn mode() int { _hud_page }

fn mode_count() int { _HUD_MODE_COUNT }

fn mode_name(int m=-1) str {
   def idx = m < 0 ? _hud_page : m
   match idx {
      0 -> "Overview"
      1 -> "Frame graph"
      2 -> "CPU breakdown"
      3 -> "Renderer"
      4 -> "Scene"
      5 -> "All"
      6 -> "System"
      _ -> "Overview"
   }
}

fn set_mode(int m) bool {
   if m < 0 || m >= _HUD_MODE_COUNT { return false }
   if m != _hud_page {
      _hud_page = m
      refresh = 0
   }
   true
}

fn cycle_mode(int delta) bool {
   if delta == 0 { return true }
   mut int n = (_hud_page + delta) % _HUD_MODE_COUNT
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
   if s == "6" || s == "system" || s == "sys" || s == "info" { return set_mode(6) }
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

def f64 _LINE=18.0
def f64 _GRAPH=34.0
def int _ROWS=8

fn hud_rect(list viewport,f64 z=1.0,bool play=false) list {
   "Card bounds: the lower left of the editor viewport, or the free upper right corner in play."
   if viewport.len!=4 || !(z>0.0) { return [] }
   def w=float(viewport[2]), h=float(viewport[3]), pad=10.0*z
   if w<100.0*z || h<68.0*z { return [] }
   ;; "All" sets two pages side by side when they fit.
   def pw=min((_hud_page==5 ? 500.0 : 262.0)*z,w-2.0*pad)
   def ph=min((_LINE*float(_ROWS+1)+_GRAPH+30.0)*z,h-2.0*pad)
   if pw<80.0*z || ph<48.0*z { return [] }
   ;; Clear the compass on narrow game windows, including the double panel.
   def f64 offset=play && w<2.0*(pw+pad)+340.0*z ? min(36.0*z,h-ph-2.0*pad) : 0.0
   play ? [float(viewport[0])+w-pw-pad,float(viewport[1])+pad+offset,pw,ph] :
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

fn _signed(f64 v) str { v<0.0 ? "-"+_ms1(-v) : _ms1(v) }

fn _place_rows(any scene) list {
   if !is_dict(scene) { return [] }
   def ps=scene.get("physics",0)
   if !is_dict(ps) || !ps.get("walk",false) { return [] }
   def b=ps.get("player",0)
   if !is_dict(b) { return [] }
   def f64 vx=float(b.get("vx",0.0)),vz=float(b.get("vz",0.0))
   [["Position",_signed(float(b.get("x",0.0)))+"  "+_signed(float(b.get("y",0.0)))+"  "+_signed(float(b.get("z",0.0)))],
      ["Speed",_ms1(sqrt(vx*vx+vz*vz))+" m/s  "+(b.get("ground",false) ? "ground" : "air")]]
}

;; Rows of one page as [label, value].
fn _os_label() str {
   if os_platform.is_linux() {
      mut str release=""
      match file_read("/proc/sys/kernel/osrelease") {
         ok(text) -> { release=str.strip(to_str(text)) }
         err(e) -> { e }
      }
      return release.len>0 ? "Linux "+release : "Linux"
   }
   if os_platform.is_macos() { return "macOS" }
   if os_platform.is_windows() { return "Windows" }
   "Unknown"
}

;; Shorter hardware names for a narrow card: no trademarks, no
;; "Processor", no driver suffix in brackets, no vendor word.
fn _short_name(str name) str {
   mut str out=name
   for junk in ["(R)","(TM)","(tm)"," Processor"," CPU"] { out=str.str_replace(out,junk,"") }
   def int cut=str.find(out," (")
   if cut>0 { out=str._substr(out,0,cut) }
   out=str.strip(out)
   ;; The model says enough ("EPYC 7642", "Radeon RX ..."); drop the vendor.
   for vendor in ["AMD ","Intel ","NVIDIA ","Apple "] {
      if str.startswith(out,vendor) && out.len>vendor.len+4 { return str._substr(out,vendor.len,out.len) }
   }
   out
}

;; "used/totalMB" as "used / total GB".
fn _ram_label(str raw) str {
   def parts=str.split(str.str_replace(raw,"MB",""),"/")
   if parts.len!=2 { return raw }
   def f64 used=float(str.atoi(str.strip(to_str(parts[0]))))/1024.0,total=float(str.atoi(str.strip(to_str(parts[1]))))/1024.0
   if !(total>0.0) { return raw }
   _ms1(used)+" / "+_ms1(total)+" GB"
}

fn _system_rows(dict r) list {
   if _system_static.len==0 {
      def str cpu=str.strip(to_str(sysinfo.cpu_name()))
      _system_static=own([["OS",_os_label()],["CPU",cpu.len>0 ? _short_name(cpu) : "Unknown"],
            ["Threads",to_str(sysinfo.cpu_logical_count())],["RAM",_ram_label(to_str(sysinfo.ram_short()))]])
   }
   def str device=to_str(r.get("device",""))
   def int vram=int(r.get("vram_mb",0))
   _system_static+[["GPU",device.len>0 ? _short_name(device) : "n/a"],["VRAM",vram>0 ? _ms1(float(vram)/1024.0)+" GB" : "n/a"],["Screen",to_str(_screen_size[0])+" x "+to_str(_screen_size[1])],
      ["Backend",to_str(r.get("backend","n/a"))]]
}

fn _page(int page,dict h,dict r,any scene,f64 update,f64 world,f64 ui,f64 sim,int gpu_parts,int dyn_parts,int culled_parts,f64 events,f64 gui_prep,f64 cpu_frame) list {
   if page==6 { return _system_rows(r) }
   ;; Resident memory. Pages the GPU driver maps into the process count as
   ;; resident too; when they are large, show them apart from the program.
   def int rss_mb=int(__heap_collect(20))/1024,mapped_mb=int(__heap_collect(25))/1024
   def memory=["Memory",mapped_mb>=512 ? to_str(rss_mb-mapped_mb)+" MB +"+to_str(mapped_mb)+" map" : to_str(rss_mb)+" MB  gc "+_ms1(float(__heap_collect(14))*0.001)+" ms"]
   if page==1 {
      return [["Median",_ms(h.get("p50",0.0))+" ms"],["Mean",_ms(h.get("mean",0.0))+" ms"],["P95",_ms(h.get("p95",0.0))+" ms"],
         ["P99",_ms(h.get("p99",0.0))+" ms"],["Worst",_ms(h.get("max",0.0))+" ms"],["Jitter",_ms(h.get("jitter",0.0))+" ms"],
         ["1% low",to_str(int(float(h.get("low1",0.0))+0.5))+" fps"],["History",to_str(count)+" frames"]]
   }
   if page==2 {
      return [["Work",_ms(cpu_frame)+" ms"],["Update",_ms(update)+" ms"],["Physics",_ms(sim)+" ms"],["World",_ms(world)+" ms"],
         ["Interface",_ms(ui)+" ms"],["UI layout",_ms(gui_prep)+" ms"],["Events",_ms(events)+" ms"],
         ["Host",_ms1(r.get("begin_ms",0.0))+" / "+_ms1(r.get("end_ms",0.0))+" ms"]]
   }
   if page==3 {
      def f64 gpu=float(r.get("gpu_ms",0.0))
      return [["Backend",to_str(r.get("backend","n/a"))],["GPU",gpu>0.0 ? _ms(gpu)+" ms" : "Not measured"],["Draws",_counter(r,"draws")],
         ["Triangles",_short_count(r.get("triangles",0))],["Indices",_short_count(r.get("submitted_vertices",0))],
         ["Pipelines",_counter(r,"pipeline_binds")],["Descriptors",_counter(r,"descriptor_binds")],["Flushes",_counter(r,"flushes")]]
   }
   def place=_place_rows(scene)
   if page==4 {
      def ps=is_dict(scene) ? scene.get("physics",{}) : {}
      def list bodies=is_dict(ps) ? [["Contacts",to_str(int(ps.get("contacts",0)))],
         ["Bodies",to_str(int(ps.get("active",0)))+" awake  "+to_str(int(ps.get("sleeping",0)))+" asleep"]] : []
      return [["Parts",to_str(gpu_parts)],["Culled",to_str(culled_parts)],["Moving",to_str(dyn_parts)]]+bodies+[memory]+place
   }
   mut list rows=_head_big.len>0 ? [["",""],["",""],["CPU",_ms1(cpu_frame)+" ms"]] : [["Frame",_ms1(h.get("mean",0.0))+" ms  "+to_str(int(float(h.get("fps",0.0))+0.5))+" fps"],
      ["Worst",_ms1(h.get("max",0.0))+" ms"],["CPU",_ms1(cpu_frame)+" ms"]]
   rows=rows+[
      ["Draws",_counter(r,"draws")],["Triangles",_short_count(r.get("triangles",0))],memory]
   if place.len>0 { return rows+place }
   rows=rows.append(["P99",_ms1(h.get("p99",0.0))+" ms"])
   rows.append(["Backend",to_str(r.get("backend","n/a"))])
}

fn _put(list runs,list rows,f64 x,f64 y,f64 w,f64 bottom,f64 z,any measure) list {
   def int ink=gui.theme_color_u32("text"),dim=gui.theme_color_u32("text_dim")
   mut list out=runs
   def f64 key=min(82.0*z,w*0.42)
   for i in range(rows.len) {
      def f64 at=y+float(i)*_LINE*z
      if i>=_ROWS || at+_LINE*z>bottom { break }
      out=out.append(loading.fit_text(rows[i][0],key-4.0*z,measure)).append(x).append(at).append(dim)
      out=out.append(loading.fit_text(rows[i][1],w-key,measure)).append(x+key).append(at).append(ink)
   }
   out
}

fn _rebuild_runs(int font,list rect,f64 z,dict h,dict r,any scene,f64 update,f64 world,f64 ui,f64 sim,int gpu_parts,int dyn_parts,int culled_parts,f64 events,f64 gui_prep,f64 cpu_frame,bool locked,int big=0) list {
   _head_big=[]
   if rect.len!=4 { return [] }
   def f64 x=float(rect[0])+12.0*z,y=float(rect[1])+7.0*z,w=float(rect[2])-24.0*z
   def f64 bottom=float(rect[1])+float(rect[3])-(_GRAPH+12.0)*z
   def int dim=gui.theme_color_u32("text_dim")
   def measure=fn(str s) f64 {
      def v=float(gfx.measure_text_plain(font,s))
      v>0.0 ? v : float(s.len)*8.7
   }
   mut list runs=[loading.fit_text(mode_name(),w,measure),x,y,gui.theme_color_u32("accent")]
   def hint="F3 + Tab   "+to_str(_hud_page+1)+" / "+to_str(_HUD_MODE_COUNT)
   def f64 hint_w=float(measure(hint))
   if hint_w+float(measure(mode_name()))+12.0*z<w { runs=runs.append(hint).append(x+w-hint_w).append(y).append(dim) }
   def f64 top=y+(_LINE+3.0)*z
   if locked || int(h.get("n",0))<=0 {
      return runs.append(loading.fit_text(locked ? "Timing locked for capture" : "Collecting frames",w,measure)).append(x).append(top).append(dim)
   }
   def bool pair=_hud_page==5 && float(rect[2])>=420.0*z
   def int page=_hud_page==5 ? 0 : _hud_page
   def f64 column=pair ? (w-20.0*z)*0.5 : w
   if page==0 && big>0 {
      ;; Big frame rate, green from 55, amber from 30, red below; beside it
      ;; the minimum and maximum in fps and the mean and worst frame.
      def f64 fps=float(h.get("fps",0.0)),worst=float(h.get("max",0.0)),best=float(h.get("min",0.0))
      def str n=to_str(int(fps+0.5))
      def int tone=fps>=55.0 ? gui.theme_color_u32("ok") : (fps>=30.0 ? gui.theme_color_u32("warn") : gui.theme_color_u32("danger"))
      def f64 bw=float(gfx.measure_text_plain(big,n))
      _head_big=own([n,x,top-2.0*z,tone])
      def f64 sx=x+(bw>0.0 ? bw : 30.0*z)+10.0*z
      def str low_hi="min "+to_str(worst>0.0 ? int(1000.0/worst+0.5) : 0)+"  max "+to_str(best>0.0 ? int(1000.0/best+0.5) : 0)
      def str times=_ms1(h.get("mean",0.0))+" ms   worst "+_ms1(worst)
      runs=runs.append(loading.fit_text(low_hi,column-(sx-x),measure)).append(sx).append(top).append(gui.theme_color_u32("text"))
      runs=runs.append(loading.fit_text(times,column-(sx-x),measure)).append(sx).append(top+_LINE*z).append(dim)
   }
   runs=_put(runs,_page(page,h,r,scene,update,world,ui,sim,gpu_parts,dyn_parts,culled_parts,events,gui_prep,cpu_frame),x,top,column,bottom,z,measure)
   if pair {
      runs=_put(runs,_page(2,h,r,scene,update,world,ui,sim,gpu_parts,dyn_parts,culled_parts,events,gui_prep,cpu_frame),x+column+20.0*z,top,column,bottom,z,measure)
   }
   runs
}

;; Every presented frame, oldest first. Full height is 33 ms and the rule
;; marks a 60 Hz frame, so a stutter stands out as a tall red bar.
fn _graph(list rect,f64 z) {
   if float(rect[3])<(_GRAPH+40.0)*z { return }
   def f64 x=float(rect[0])+12.0*z,w=float(rect[2])-24.0*z,height=_GRAPH*z
   def f64 bottom=float(rect[1])+float(rect[3])-9.0*z,bar=w/float(capacity)
   gfx.draw_rect_fast(x,bottom-height,w,height,gui.theme_color_u32("surface",0.75))
   def int ok=gui.theme_color_u32("ok"),mid=gui.theme_color_u32("warn"),bad=gui.theme_color_u32("danger")
   def int start=(cursor+capacity-count)%capacity
   for i in range(count) {
      def f64 v=f64buf_load(samples,(start+i)%capacity)
      def f64 size=min(1.0,v/33.3)*height
      gfx.draw_rect_fast(x+float(capacity-count+i)*bar,bottom-size,bar,size,v<=17.5 ? ok : (v<=25.0 ? mid : bad))
   }
   gfx.draw_rect_fast(x,bottom-height*0.5,w,1.0,gui.theme_color_u32("text",0.35))
}

fn draw(int font, int now, list viewport, any scene, f64 update, f64 world, f64 ui, f64 sim=0.0, int gpu_parts=0, int dyn_parts=0, int culled_parts=0, f64 events=0.0, f64 gui_prep=0.0, f64 cpu_frame=0.0, bool play=false, int big=0) {
   def z=gui.scale()
   def rect=hud_rect(viewport,z,play)
   if viewport.len==4 { _screen_size=[int(float(viewport[2])),int(float(viewport[3]))] }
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
      def need_r=detail || _hud_page==0 || _hud_page==2 || _hud_page==3 || _hud_page==5 || _hud_page==6
      def t_rfs=pt_on ? ticks() : 0
      def r=(need_r && !locked) ? gfx.renderer_frame_stats() : {}
      if pt_on && need_r { _pt_hud_rfs_ns+=ticks()-t_rfs }
      if detail {
         _detail_groups=own(locked ? detail_groups({}, {}, nil,0.0,0.0,0.0) :
            detail_groups(_cached_summary,r,scene,update,world,ui,sim,gpu_parts,dyn_parts,culled_parts,events,gui_prep,cpu_frame))
      }
      def t_fit=pt_on ? ticks() : 0
      if !detail { _cached_runs=own(_rebuild_runs(font,rect,z,_cached_summary,r,scene,update,world,ui,sim,gpu_parts,dyn_parts,culled_parts,events,gui_prep,cpu_frame,locked,big)) }
      if pt_on { _pt_hud_fit_ns+=ticks()-t_fit }
      _cached_rect=own(rect)
      _cached_scale=z _cached_font=font _cached_theme=revision _cached_lock=locked
      refresh=now+200000000
   }
   def pt_t1=pt_on ? ticks() : 0
   if pt_on { _pt_hud_rebuild+=pt_t1-pt_t0 }
   if !detail && rect.len==4 {
      gfx.scissor_push(float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]))
      gfx.draw_rect_rounded_sdf(float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),7.0*z,gui.theme_color_u32("popup",0.93))
      gfx.draw_rect_rounded_sdf_outline(float(rect[0])+0.5,float(rect[1])+0.5,float(rect[2])-1.0,float(rect[3])-1.0,7.0*z,1.0,gui.theme_color_u32("border"))
   }
   def pt_t2=pt_on ? ticks() : 0
   if pt_on { _pt_hud_rects+=pt_t2-pt_t1 }
   if !detail && rect.len==4 {
      if !locked && samples { _graph(rect,z) }
      if _cached_runs.len>=4 { _=gfx.draw_text_runs_flat_colors(font,_cached_runs) }
      if _head_big.len==4 && big>0 { _=gfx.draw_text_runs_flat_colors(big,_head_big) }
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
