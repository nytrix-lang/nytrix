;; Keywords: viewer app bootstrap renderer assets layout window os ui render
;; Application-level UI setup for layout, assets, renderer state, and run-loop integration.
;; References:
;; - core.os.render.viewer.base.host.runtime
;; - core.os.render.viewer.interface.toolkit.gui
module core.os.render.viewer.base.host.app(
   app_absf, app_resolve_repo_asset, app_key_is_shift, app_key_is_ctrl, app_effective_mods,
   app_pick_font, app_list_find_text, app_push_hist_sample, app_hist_mean,
   app_hist_max, app_hist_mean_max, app_flag_names, app_scene_feature_names, app_msaa_index, app_msaa_samples,
   app_vec3_text,
   app_window_extent_from_env, app_startup_render_config, app_dpi_scale_from_env_or_metrics,
   app_effective_scale, app_zoom_key, app_gui_scale_from_env, app_default_zoom, app_preferred_zoom, app_set_ui_zoom, app_ui_zoom_key, app_gui_scale_for_window, app_renderer_hotspot_label, app_renderer_stats_line, app_window_w,
   app_window_h, app_window_body_h, app_window_compact, app_rect_text, app_card_w, app_graph_node
)

use core
use core.str as str
use core.os.path as ospath
use core.os.fs as osfs
use core.os (file_read,file_write,file_remove,ticks,pid)
use core.os.render.window.consts
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.input as uin
use core.common as common
use core.os.render.viewer.base.diagnostics.dump as ui_profile

def _APP_SCENE_FEATURE_FLAGS = [
   [16, "specular"], [32, "sheen"], [64, "clearcoat"], [128, "transmission"],
   [256, "volume"], [512, "ior"], [1024, "iridescence"], [2048, "anisotropy"],
   [4096, "dispersion"], [8192, "diffuse-transmission"], [16384, "alpha-coverage"],
   [32768, "refraction"], [65536, "subsurface"], [131072, "unlit"]
]

fn app_absf(any x) f64 {
   "Returns the absolute value as f64."
   def v = float(x)
   v < 0.0 ? (0.0 - v) : v
}

fn app_resolve_repo_asset(any rel) str {
   "Resolves a repository-relative asset path."
   def raw = str.strip(to_str(rel))
   if raw.len == 0 { return "" }
   ospath.resolve_repo_asset(raw)
}

fn app_key_is_shift(any k, any sc=0) bool {
   "Returns true for shift key codes, or the X11 shift keycodes when no key code came."
   ;; 50 and 62 are X11 keycodes. Wayland reports evdev codes, where they
   ;; are M and F4, so the scancode only counts for a key with no code.
   k == uin.KEY_LEFT_SHIFT || k == uin.KEY_RIGHT_SHIFT || k == uin.KEY_SHIFT || (int(k) <= 0 && (sc == 50 || sc == 62))
}

fn app_key_is_ctrl(any k, any sc=0) bool {
   "Returns true for control key codes, or the X11 control keycodes when no key code came."
   ;; 37 and 105 are X11 keycodes; as evdev codes (Wayland) they are K and
   ;; Left, which made K crouch.
   k == uin.KEY_LEFT_CONTROL || k == uin.KEY_RIGHT_CONTROL || k == uin.KEY_CTRL || (int(k) <= 0 && (sc == 37 || sc == 105))
}

fn app_effective_mods(any mods, any k=0, any sc=0, any shift_down=false, any ctrl_down=false) int {
   "Adds inferred shift/control state to an input modifier mask."
   mut out = int(mods)
   if shift_down || app_key_is_shift(k, sc) { out = out | MOD_SHIFT }
   if ctrl_down || app_key_is_ctrl(k, sc) { out = out | MOD_CONTROL }
   out
}

fn app_pick_font(any primary, any fallback) any { common.value_or(primary, fallback) }

fn app_list_find_text(any items, any value) int {
   "Finds a case-insensitive text value inside a list."
   if !is_list(items) { return -1 }
   def want = str.lower(str.strip(to_str(value)))
   mut i = 0
   def n = items.len
   while i < n {
      if str.lower(str.strip(to_str(items.get(i, "")))) == want { return i }
      i += 1
   }
   -1
}

fn app_push_hist_sample(list hist, f64 value, int limit=256) list {
   "Appends one numeric sample and bounds history length with batched trimming."
   mut out = hist
   def cap = max(1, int(limit))
   out = out.append(value)
   if out.len > cap + 64 { out = slice(out, out.len - cap, out.len) }
   out
}

fn app_hist_mean(any hist) f64 {
   "Returns the mean of a numeric history list."
   if !is_list(hist) || hist.len <= 0 { return 0.0 }
   mut total = 0.0
   mut i = 0
   def n = hist.len
   while i < n {
      total += float(hist[i])
      i += 1
   }
   total / float(n)
}

fn app_hist_max(any hist) f64 {
   "Returns the maximum value in a numeric history list."
   if !is_list(hist) || hist.len <= 0 { return 0.0 }
   mut out = float(hist.get(0, 0.0))
   mut i = 1
   def n = hist.len
   while i < n {
      def v = float(hist[i])
      if v > out { out = v }
      i += 1
   }
   out
}

fn app_hist_mean_max(any hist) list {
   "Returns [mean, max] for a numeric history list with one scan."
   if !is_list(hist) || hist.len <= 0 { return [0.0, 0.0] }
   mut total = 0.0
   mut peak = float(hist.get(0, 0.0))
   mut i = 0
   def n = hist.len
   while i < n {
      def v = float(hist[i])
      total += v
      if v > peak { peak = v }
      i += 1
   }
   [total / float(n), peak]
}

fn app_flag_names(any mask, any flags, any fallback="") str {
   "Formats names for the bits set in a flag mask."
   mut out = []
   def m = int(mask)
   mut i = 0
   def n = is_list(flags) ? flags.len : 0
   while i < n {
      def row = flags.get(i, [])
      if is_list(row) && band(m, int(row.get(0, 0))) != 0 { out = out.append(to_str(row.get(1, ""))) }
      i += 1
   }
   if out.len == 0 { return to_str(fallback) }
   str.join(out, ", ")
}

fn app_scene_feature_names(any mask) str { app_flag_names(mask, _APP_SCENE_FEATURE_FLAGS, "base PBR") }

fn app_vec3_text(any label, any x, any y, any z) str {
   "Formats a labeled three-component value."
   to_str(label) + "=(" + to_str(x) + "," + to_str(y) + "," + to_str(z) + ")"
}

fn app_msaa_index(any samples) int {
   "Maps MSAA sample count to a compact option index."
   def s = int(samples)
   if s >= 8 { return 3 }
   if s >= 4 { return 2 }
   if s >= 2 { return 1 }
   0
}

fn app_msaa_samples(any idx) int {
   "Maps a compact MSAA option index to sample count."
   def i = int(idx)
   if i >= 3 { return 8 }
   if i == 2 { return 4 }
   if i == 1 { return 2 }
   1
}

fn _app_clamp_f64(any value, any lo, any hi) f64 {
   mut out = float(value)
   if out < float(lo) { out = float(lo) }
   if out > float(hi) { out = float(hi) }
   out
}

fn app_window_extent_from_env(any headless=false, int start_w=1280, int start_h=720) list {
   "Returns startup window size from env with sane fallbacks."
   def fallback_w, fallback_h = bool(headless) ? 1920 : start_w, bool(headless) ? 1080 : start_h
   def env_w = common.env_int_clamped("NY_UI_WIDTH", fallback_w, 320, 16384)
   def env_h = common.env_int_clamped("NY_UI_HEIGHT", fallback_h, 240, 16384)
   [
      common.env_int_clamped("NY_UI_WINDOW_W", env_w, 320, 16384),
      common.env_int_clamped("NY_UI_WINDOW_H", env_h, 240, 16384),
   ]
}

fn app_startup_render_config(any msaa, any vsync, any filter_linear) dict {
   "Returns startup renderer settings after env overrides."
   mut out = dict(3)
   def trace_mode = common.env_lower("NY_TRACE")
   def perf_mode = trace_mode == "perf" || trace_mode == "bench" || trace_mode == "fast" || common.env_truthy("NY_TRACE_PERF")
   mut samples = int(msaa)
   if perf_mode && !common.env_present("NY_UI_MSAA") { samples = 1 }
   if common.env_present("NY_UI_MSAA") {
      def v = common.env_int_clamped("NY_UI_MSAA", samples, 1, 8)
      samples = v <= 1 ? 1 : (v <= 2 ? 2 : (v <= 4 ? 4 : 8))
   }
   mut use_vsync = bool(vsync)
   if perf_mode && !common.env_present("NY_UI_VSYNC") { use_vsync = false }
   use_vsync = common.env_toggle("NY_UI_VSYNC", use_vsync)
   out["msaa"] = samples
   out["vsync"] = use_vsync
   out["filter_linear"] = common.env_toggle("NY_UI_FILTER_LINEAR", bool(filter_linear))
   out
}

fn app_dpi_scale_from_env_or_metrics(any monitor_scale=1.0, any window_h=720.0) f64 {
   "Chooses UI DPI scale from env, monitor scale, or window size."
   def raw = common.env_trim("NY_UI_DPI_SCALE")
   if raw.len > 0 { return _app_clamp_f64(str.atof(raw), 0.75, 3.00) }
   mut scale = float(monitor_scale)
   if scale > 1.05 {
      if scale > 3.0 { scale = 3.0 }
      return scale
   }
   (max(1.0, float(window_h)) >= 2000.0) ? 1.25 : 1.0
}

fn app_gui_scale_from_env() f64 {
   "Read the zoom factor. Clamp the product with the display density."
   def raw = common.env_trim("NY_UI_SCALE")
   def zoom = raw.len > 0 ? str.atof(raw) : 1.0
   zoom > 0.0 ? zoom : 1.0
}

;; A single logical interface zoom belongs to the viewer host, not to the
;; selected workspace, project, font or display. Do not write defaults on
;; launch. Read at most twice per second to synchronize separate processes,
;; and immediately on an explicit configuration-directory/override change.
def f64 _default_ui_zoom=0.85
mut f64 _shared_ui_zoom=0.85
mut str _shared_zoom_path="",_shared_zoom_override=""
mut int _shared_zoom_poll=0,_shared_zoom_env_gen=-1
mut bool _shared_zoom_loaded=false,_shared_zoom_local=false,_shared_zoom_has_override=false

fn _valid_ui_zoom(f64 zoom) bool { zoom>=0.5 && zoom<=3.0 }

fn _parse_ui_zoom(str raw) f64 {
   def str value=str.strip(raw)
   if value.len==0 || value.len>32 { return 0.0 }
   mut int dots=0,digits=0
   for i in range(value.len) {
      def int c=load8(value,i)
      if c==46 { dots+=1 }
      elif c>=48 && c<=57 { digits+=1 }
      else { return 0.0 }
   }
   if dots>1 || digits==0 { return 0.0 }
   def f64 zoom=str.atof(value)
   _valid_ui_zoom(zoom) ? zoom : 0.0
}

fn app_default_zoom() f64 {
   "One default for every studio workspace; an explicit environment override is a session default."
   def f64 zoom=_parse_ui_zoom(common.env_trim("NY_UI_SCALE"))
   zoom>0.0 ? zoom : _default_ui_zoom
}

fn _ui_zoom_directory(str dir) bool {
   if osfs.is_dir(dir) { return true }
   def str parent=ospath.dirname(dir)
   if parent==dir || !_ui_zoom_directory(parent) { return false }
   _=osfs.make_dir(dir)
   osfs.is_dir(dir)
}

@effects(all)
fn app_preferred_zoom() f64 {
   "Current logical interface zoom, shared across workspaces and launches."
   def int gen=ui_profile.env_generation()
   def int now=ticks()
   ;; Read the override and the preference path before trusting the cache:
   ;; a direct setenv does not bump the env generation, so a new NY_UI_SCALE
   ;; or config directory was ignored behind a local change or for the
   ;; 500 ms poll window.
   def str override=common.env_trim("NY_UI_SCALE")
   def str file=ospath.join(ospath.config_dir(),"nytrix/ui-scale.txt")
   if _shared_zoom_loaded && gen==_shared_zoom_env_gen && override==_shared_zoom_override && file==_shared_zoom_path {
      if _shared_zoom_has_override || _shared_zoom_local { return _shared_ui_zoom }
      if _shared_zoom_poll>0 && now>=_shared_zoom_poll && now-_shared_zoom_poll<500000000 { return _shared_ui_zoom }
   }
   _shared_zoom_env_gen=gen
   if !_shared_zoom_loaded || file!=_shared_zoom_path || override!=_shared_zoom_override {
      _shared_zoom_path=file _shared_zoom_override=override
      _shared_zoom_loaded=true _shared_zoom_local=false
      _shared_zoom_has_override=_parse_ui_zoom(override)>0.0
      _shared_zoom_poll=0
      _shared_ui_zoom=app_default_zoom()
   }
   if _shared_zoom_has_override || _shared_zoom_local { return _shared_ui_zoom }
   if _shared_zoom_poll>0 && now>=_shared_zoom_poll && now-_shared_zoom_poll<500000000 { return _shared_ui_zoom }
   _shared_zoom_poll=now
   mut f64 zoom=_default_ui_zoom
   match file_read(file) {
      ok(data) -> {
         def f64 stored=_parse_ui_zoom(to_str(data))
         if stored>0.0 { zoom=stored }
      }
      err(_) -> {}
   }
   _shared_ui_zoom=zoom
   zoom
}

@effects(all)
fn app_set_ui_zoom(f64 zoom) bool {
   "Update every hosted workspace immediately. Save logical zoom atomically, never a DPI-multiplied value."
   if !_valid_ui_zoom(zoom) { return false }
   _=app_preferred_zoom()
   _shared_ui_zoom=zoom
   _shared_zoom_poll=ticks()
   ;; Environment overrides are useful for deterministic screenshots/tests.
   ;; Changes still work within that process but cannot alter preferences.
   if _parse_ui_zoom(_shared_zoom_override)>0.0 ||
   common.env_truthy("NYTRIX_TEST_MODE") || common.env_truthy("CI") {
      _shared_zoom_local=true
      return true
   }
   def str file=_shared_zoom_path
   if !_ui_zoom_directory(ospath.dirname(file)) { _shared_zoom_local=true return false }
   def str temp=file+".tmp-"+to_str(pid())
   if !is_ok(file_write(temp,to_str(zoom)+"\n")) {
      _=file_remove(temp)
      _shared_zoom_local=true
      return false
   }
   if !is_ok(osfs.rename(temp,file)) {
      _=file_remove(temp)
      _shared_zoom_local=true
      return false
   }
   _shared_zoom_local=false
   true
}

fn app_ui_zoom_key(int key,f64 zoom,f64 dpi) f64 {
   "Compute logical zoom directly, preserving intent when a monitor clamps effective scale."
   if !(dpi>0.0) || !_valid_ui_zoom(zoom) { return 0.0 }
   if key==KEY_0 || key==KEY_KP_0 { return app_default_zoom() }
   def f64 current=app_effective_scale(dpi,zoom)
   if key==KEY_EQUAL || key==KEY_KP_EQUAL || key==KEY_KP_ADD || key==43 {
      if current>=3.0 { return zoom }
      return _app_clamp_f64(zoom+0.125,0.5,3.0)
   }
   if key==KEY_MINUS || key==KEY_KP_SUBTRACT {
      if current<=0.75 && dpi*zoom<=0.75 { return zoom }
      return _app_clamp_f64(zoom-0.125,0.5,3.0)
   }
   0.0
}

fn app_effective_scale(f64 dpi, f64 zoom) f64 {
   "Clamp once after combining display density and user zoom."
   _app_clamp_f64(dpi * zoom, 0.75, 3.0)
}

fn app_zoom_key(int key, f64 scale, f64 dpi) f64 {
   "Return the next effective scale for a Control shortcut, or zero for other keys."
   if dpi <= 0.0 { return 0.0 }
   if key == KEY_0 || key == KEY_KP_0 { return app_effective_scale(dpi, 1.0) }
   if key == KEY_EQUAL || key == KEY_KP_ADD || key == 43 { return app_effective_scale(dpi, scale / dpi + 0.125) }
   if key == KEY_MINUS || key == KEY_KP_SUBTRACT { return app_effective_scale(dpi, scale / dpi - 0.125) }
   0.0
}

fn app_gui_scale_for_window(any window_w=1280.0, any window_h=720.0, any dpi_scale=1.0) f64 {
   "Compact layouts adapt to logical space without shrinking the user's type."
   app_effective_scale(float(dpi_scale), app_gui_scale_from_env())
}

fn app_renderer_hotspot_label(any rs) str {
   "Classifies the dominant renderer pressure from frame stats."
   def draws = int(rs.get("draws", 0))
   def dynamic_draws = int(rs.get("dynamic_draws", 0))
   def flushes = int(rs.get("flushes", 0))
   def pipeline_binds = int(rs.get("pipeline_binds", 0))
   def descriptor_binds = int(rs.get("descriptor_binds", 0))
   def submitted_vertices = int(rs.get("submitted_vertices", 0))
   if dynamic_draws > max(36, int(float(draws) * 0.60)) { return "dynamic draw pressure" }
   if pipeline_binds > max(28, int(float(draws) * 0.75)) || descriptor_binds > max(28, int(float(draws) * 0.80)) { return "state churn" }
   if flushes > max(18, int(float(draws) * 0.33)) { return "flush pressure" }
   if submitted_vertices > 1500000 { return "geometry throughput" }
   if draws > 420 { return "draw call pressure" }
   "steady"
}

fn _app_renderer_stat_i(dict rs, str key, int fallback=0) int { int(rs.get(key, fallback)) }

fn app_renderer_stats_line(dict rs, bool with_verts=true, bool with_desc=true) str {
   "Formats renderer frame stats into one compact line."
   mut out = "draws=" + to_str(_app_renderer_stat_i(rs, "draws", 0)) +
   " dyn=" + to_str(_app_renderer_stat_i(rs, "dynamic_draws", 0)) +
   " static=" + to_str(_app_renderer_stat_i(rs, "static_draws", 0)) +
   " indexed=" + to_str(_app_renderer_stat_i(rs, "indexed_draws", 0))
   if with_verts { out += " verts=" + to_str(_app_renderer_stat_i(rs, "submitted_vertices", 0)) }
   out += " flushes=" + to_str(_app_renderer_stat_i(rs, "flushes", 0)) +
   " pipes=" + to_str(_app_renderer_stat_i(rs, "pipeline_binds", 0))
   if with_desc { out += " desc=" + to_str(_app_renderer_stat_i(rs, "descriptor_binds", 0)) }
   out
}

fn app_window_w(any window_id, any fallback=0.0) f64 {
   "Returns GUI window width or a fallback."
   def r, w = gui.window_rect(window_id), float(r.get(2, 0.0))
   w > 1.0 ? w : float(fallback)
}

fn app_window_h(any window_id, any fallback=0.0) f64 {
   "Returns GUI window height or a fallback."
   def r, h = gui.window_rect(window_id), float(r.get(3, 0.0))
   h > 1.0 ? h : float(fallback)
}

fn app_window_body_h(any window_id, any fallback=260.0, any overhead=126.0) f64 {
   "Returns available GUI window body height."
   def h = app_window_h(window_id, 0.0)
   if h <= 1.0 { return float(fallback) }
   max(120.0, h - float(overhead))
}

fn app_window_compact(any window_id, any threshold=460.0) bool {
   "Returns whether a GUI window should use compact layout."
   def w = app_window_w(window_id, 0.0)
   w > 1.0 && w < float(threshold)
}

fn app_rect_text(any window_id) str {
   "Formats a GUI window rectangle."
   def r = gui.window_rect(window_id)
   "[" + to_str(float(r.get(0, 0.0))) + "," + to_str(float(r.get(1, 0.0))) + "," +
   to_str(float(r.get(2, 0.0))) + "," + to_str(float(r.get(3, 0.0))) + "]"
}

fn app_card_w(any window_id, any cols=2, any gap=12.0, any min_w=140.0) f64 {
   "Returns responsive card width for a GUI window."
   def w = app_window_w(window_id, 0.0)
   if w <= 1.0 { return max(float(min_w), 180.0) }
   max(float(min_w), (max(0.0, w - 24.0) - max(0.0, float(cols - 1)) * float(gap)) / float(max(cols, 1)))
}

fn app_graph_node(any title, any x, any y, any inputs, any outputs, any selected=false, any w=180.0) dict {
   "Builds a graph-node descriptor for editor previews."
   {
      "title": to_str(title),
      "x": float(x),
      "y": float(y),
      "w": float(w),
      "inputs": is_list(inputs) ? inputs : [],
      "outputs": is_list(outputs) ? outputs : [],
      "selected": !!selected,
   }
}

#main {
   assert(app_absf(-3.5) == 3.5 && app_key_is_shift(0, 50) && app_key_is_ctrl(0, 37), "app basic helpers")
   assert(app_effective_mods(0, 0, 50, false, false) != 0 && app_pick_font("Primary", "Fallback") == "Primary" && app_list_find_text(["Alpha", "Beta"], " beta ") == 1, "app UI helpers")
   def hist = app_push_hist_sample(app_push_hist_sample([], 2.0, 4), 4.0, 4)
   assert(app_hist_mean(hist) == 3.0 && app_hist_max(hist) == 4.0, "app history stats")
   def both = app_hist_mean_max(hist)
   assert(both.get(0, 0.0) == 3.0 && both.get(1, 0.0) == 4.0, "app combined history stats")
   assert(app_flag_names(3, [[1, "one"], [2, "two"]], "none") == "one, two", "app flag names")
   assert(app_scene_feature_names(0) == "base PBR" && app_msaa_index(4) == 2 && app_msaa_samples(3) == 8, "app scene/msaa")
   assert(app_gui_scale_for_window(640, 360, 1.0) == app_gui_scale_for_window(1280, 720, 1.0), "app gui compact scale")
   assert(app_gui_scale_for_window(1600, 900, 1.5) > 1.0, "app gui dpi scale")
   def stats = {
      "draws": 100,
      "dynamic_draws": 80,
      "static_draws": 20,
      "indexed_draws": 10,
      "flushes": 2,
      "pipeline_binds": 5,
      "descriptor_binds": 6,
      "submitted_vertices": 1000,
   }
   assert(app_renderer_hotspot_label(stats) == "dynamic draw pressure" && app_renderer_stats_line(stats).len > 0, "app renderer stats")
   def node = app_graph_node("Mix", 10, 20, ["a"], ["b"], true, 240)
   assert(node.get("title") == "Mix" && node.get("selected") == true, "app graph node")
   print("✓ core.os.render.viewer.base.host.app self-test passed")
}
