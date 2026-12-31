;; Keywords: render reuse cache scratch allocation os ui
;; Reusable render scratch storage for reducing per-frame allocations in UI drawing paths.
;; References:
;; - core.os.render
;; - core.os.render.viewer.base.host.batch
module core.os.render.viewer.base.host.reuse(
   make, reset, events_seen, ready_frames, reused_frames,
   note_events_seen, mark_event_seen, abs_gt, size_stable,
   input_active, capture_active, dynamic_active,
   candidate, should_present, note_full_draw, try_present
)

use core
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render as gfx
use core.os.render.backend.vk.renderer as vk_cache
use core.os.render.viewer.interface.toolkit.anim as anim

def list input_flags = ["input_active", "ui_active"]
def list motion_axes = ["mouse_dx", "mouse_dy", "scroll_dx", "scroll_dy", "scroll_z"]
def list capture_flags = ["capture_active", "capture_request", "pending_capture", "auto_capture", "dump_suite", "batch_dump"]
def list activity_flags = ["dynamic_active", "async_load", "startup_load", "animated", "animation_busy", "meters_active"]

fn make() dict {
   "Creates frame-reuse controller state."
   {
      "events_seen": false,
      "ready_frames": 0,
      "reused_frames": 0,
      "last_w": 0,
      "last_h": 0,
      "revision": -1,
      "theme_revision": -1,
      "geometry_revision": -1,
      "material_revision": -1,
      "epoch": -1,
      "image_mask": 0,
      "trace_state": -1
   }
}

fn events_seen(dict st) bool { bool(st.get("events_seen", false)) }

fn ready_frames(dict st) int { int(st.get("ready_frames", 0)) }

fn reused_frames(dict st) int { int(st.get("reused_frames", 0)) }

fn _opt_bool(any opts, str key, bool fallback=false) bool {
   is_dict(opts) ? bool(opts.get(key, fallback)) : fallback
}

fn _opt_int(any opts, str key, int fallback=0) int {
   is_dict(opts) ? int(opts.get(key, fallback)) : fallback
}

fn _opt_f64(any opts, str key, f64 fallback=0.0) f64 {
   is_dict(opts) ? float(opts.get(key, fallback)) : fallback
}

fn _any_opt_bool(any opts, list keys) bool {
   if !is_dict(opts) { return false }
   mut i = 0
   while i < keys.len { if bool(opts.get(keys.get(i, ""), false)) { return true } i += 1 }
   false
}

fn _any_opt_abs_gt(any opts, list keys, f64 eps) bool {
   if !is_dict(opts) { return false }
   mut i = 0
   while i < keys.len {
      def f64 v = float(opts.get(keys.get(i, ""), 0.0))
      if v > eps || v < -eps { return true }
      i += 1
   }
   false
}

fn _enabled(any opts) bool {
   if is_dict(opts) && opts.contains("enabled") { return bool(opts.get("enabled", false)) }
   ui_profile.env_toggle_cached("NY_UI_GUI_IDLE_REUSE", true) &&
   !ui_profile.env_truthy_cached("NY_UI_DISABLE_GUI_IDLE_REUSE")
}

fn _warmup(any opts) int {
   mut n = 1
   if is_dict(opts) && opts.contains("warmup") {
      n = _opt_int(opts, "warmup", 1)
   } else {
      n = ui_profile.env_int_cached("NY_UI_GUI_IDLE_REUSE_WARMUP", 1, 0, 128)
   }
   ;; Swapchain images are independent. Present-only reuse may load an
   ;; image that has not received a full draw yet, causing black/empty
   ;; flashes on startup, resize, or async loads. Warm up before reuse;
   ;; acquisition independently checks the exact image bit.
   def imgs = gfx.get_swapchain_image_count()
   if imgs > 1 { n = max(n, imgs + 1) }
   n
}

fn _redraw_interval(any opts) int {
   if is_dict(opts) && opts.contains("redraw_interval") {
      return _opt_int(opts, "redraw_interval", 300)
   }
   ui_profile.env_int_cached("NY_UI_GUI_IDLE_REUSE_REDRAW_INTERVAL", 300, 0, 1000000)
}

fn _trace_enabled(any opts) bool {
   if is_dict(opts) && opts.contains("trace") {
      return _opt_bool(opts, "trace", false)
   }
   ui_profile.env_truthy_cached("NY_UI_GUI_IDLE_REUSE_TRACE")
}

fn _trace(dict st, bool active, str msg, any opts=0) dict {
   if !_trace_enabled(opts) { return st }
   def next_state = active ? 1 : 0
   if int(st.get("trace_state", -1)) == next_state { return st }
   st["trace_state"] = next_state
   ui_profile.print_text(
      "[ui:reuse] " + msg +
      " warm=" + to_str(ready_frames(st)) +
      " reused=" + to_str(reused_frames(st))
   )
   st
}

fn reset(dict st, str reason="", any opts=0) dict {
   "Resets reuse warmup and reuse counters."
   def had_state = ready_frames(st) > 0 || reused_frames(st) > 0
   st["ready_frames"] = 0
   st["reused_frames"] = 0
   st["image_mask"] = 0
   if had_state && reason.len > 0 && _trace_enabled(opts) {
      st = _trace(st, false, "reset reason=" + reason, opts)
   }
   st
}

fn note_events_seen(dict st, any seen) dict {
   "Stores whether input/window events were seen this frame."
   st["events_seen"] = bool(seen)
   if seen { reset(st) }
   st
}

fn mark_event_seen(dict st) dict {
   "Marks the current frame as event-active."
   st["events_seen"] = true
   reset(st)
   st
}

fn abs_gt(any x, any eps) bool {
   "Returns true when absolute value is greater than an epsilon."
   def v, e = float(x), float(eps)
   v > e || v < -e
}

fn size_stable(dict st, any opts) bool {
   "Returns whether the window size is known and unchanged."
   def w, h = _opt_int(opts, "win_w", 0), _opt_int(opts, "win_h", 0)
   if w <= 0 || h <= 0 { return false }
   if _opt_bool(opts, "size_changed", false) {
      st["last_w"] = w
      st["last_h"] = h
      reset(st, "resize", opts)
      return false
   }
   def last_w, last_h = int(st.get("last_w", 0)), int(st.get("last_h", 0))
   if last_w == 0 || last_h == 0 {
      st["last_w"] = w
      st["last_h"] = h
      return true
   }
   if w != last_w || h != last_h {
      st["last_w"] = w
      st["last_h"] = h
      reset(st, "resize", opts)
      return false
   }
   true
}

fn input_active(dict st, any opts) bool {
   "Returns whether input or scroll movement invalidates reuse."
   events_seen(st) || _any_opt_bool(opts, input_flags) ||
   _any_opt_abs_gt(opts, motion_axes, _opt_f64(opts, "input_epsilon", 0.001))
}

fn capture_active(any opts) bool {
   "Returns whether capture or dump work must force a full frame."
   _any_opt_bool(opts, capture_flags)
}

fn dynamic_active(any opts) bool {
   "A static 3D pose does not imply a static UI."
   if _any_opt_bool(opts, activity_flags) { return true }
   def animator = is_dict(opts) ? opts.get("animator", nil) : nil
   if is_dict(animator) && anim.busy(animator) { return true }
   if _opt_bool(opts, "static_pose_ready", false) { return false }
   _opt_int(opts, "animation_count", 0) > 0 ||
   _opt_int(opts, "skin_count", 0) > 0 ||
   _opt_int(opts, "morph_target_count", 0) > 0
}

fn _native_cache() bool { gfx.get_active_backend()==int(gfx.BACKEND_VK) && vk_cache.ui_cache_epoch()>0 }

fn candidate(dict st, any opts) bool {
   "Returns whether the frame is eligible for present-only reuse."
   if !_enabled(opts) { return false }
   if !_opt_bool(opts, "gui_frame", false) { return false }
   if !_opt_bool(opts, "gui_visible", true) { return false }
   if _opt_bool(opts,"terminal_open",false) { return false }
   if !_opt_bool(opts, "first_frame_done", true) { return false }
   if !_opt_bool(opts, "scene_active", true) { return false }
   if _opt_bool(opts, "bench_active", false) || _opt_bool(opts, "proof_dump", false) { return false }
   if capture_active(opts) { return false }
   if _opt_bool(opts, "layout_dirty", false) || _opt_int(opts, "layout_warm_frames", 0) > 0 { return false }
   if _opt_bool(opts, "projection_dirty", false) { return false }
   if dynamic_active(opts) || input_active(st, opts) { return false }
   if !size_stable(st,opts) { return false }
   if opts.contains("revision") {
      def int rev=_opt_int(opts,"revision",0), theme=_opt_int(opts,"theme_revision",0), geometry=_opt_int(opts,"geometry_revision",0)
      def int material=_opt_int(opts,"material_revision",0)
      def int epoch=_native_cache() ? vk_cache.ui_cache_epoch() : 0
      if int(st.get("revision",-1))!=rev || int(st.get("theme_revision",-1))!=theme || int(st.get("geometry_revision",-1))!=geometry || int(st.get("material_revision",-1))!=material || int(st.get("epoch",-1))!=epoch {
         reset(st,"revision",opts)
         st["revision"]=rev st["theme_revision"]=theme st["geometry_revision"]=geometry st["material_revision"]=material st["epoch"]=epoch
      }
   }
   true
}

fn should_present(dict st, any opts) bool {
   "Returns whether the current frame can skip redraw and present."
   if !candidate(st, opts) {
      reset(st, "", opts)
      return false
   }
   if ready_frames(st) < _warmup(opts) { return false }
   if opts.contains("revision") && _native_cache() {
      def int n=gfx.get_swapchain_image_count()
      if !vk_cache.ui_cache_supported() || n<1 || n>30 || int(st.get("image_mask",0))==0 { return false }
   }
   def interval = _redraw_interval(opts)
   if interval > 0 && reused_frames(st) >= interval { return false }
   true
}

fn note_full_draw(dict st, any opts) dict {
   "Updates reuse state after a full frame draw."
   if !candidate(st, opts) {
      reset(st, "", opts)
      return st
   }
   if opts.contains("revision") && _native_cache() {
      def int image=vk_cache.ui_cache_image()
      if image>=0 && image<30 { st["image_mask"]=int(st.get("image_mask",0))|(1<<image) }
   }
   def int warmup = _warmup(opts)
   if ready_frames(st) < warmup {
      st["ready_frames"] = ready_frames(st) + 1
      if ready_frames(st) >= warmup { st = _trace(st, true, "armed", opts) }
   }
   st["reused_frames"] = 0
   st
}

fn try_present(dict st, any opts, any redraw=0) bool {
   "Attempts a present-only frame when reuse is allowed."
   ;; OpenGL has no color-load resume path here; do not reset the reuse
   ;; controller every frame. Just skip present-only reuse on GL.
   if !opts.contains("revision") || !_native_cache() || !redraw { return false }
   if !should_present(st, opts) { return false }
   def int expected_epoch=int(st.get("epoch",-1))
   vk_cache.ui_cache_guard(expected_epoch,int(st.get("image_mask",0)))
   gfx.set_next_frame_load_color(true)
   if !gfx.begin_frame() {
      vk_cache.ui_cache_guard(-1)
      gfx.set_next_frame_load_color(false)
      reset(st,"begin_frame",opts)
      return false
   }
   ;; Acquisition may recreate the swapchain after the eligibility check.
   ;; The renderer then begins an ordinary clear pass, and the same frame
   ;; is drawn normally rather than presenting uninitialized color.
   if !vk_cache.ui_cache_loaded() {
      if vk_cache.ui_cache_epoch()!=expected_epoch { reset(st,"acquire_revision",opts) }
      redraw()
      if !gfx.end_frame() { reset(st,"end_frame",opts) return false }
      note_full_draw(st,opts)
      return true
   }
   if !gfx.end_frame() {
      reset(st, "end_frame", opts)
      return false
   }
   st["reused_frames"] = reused_frames(st) + 1
   ui_profile.counter_add("gui_idle_reuse_frames", 1.0)
   true
}

#main {
   mut st = make()
   def opts = {"enabled": true, "gui_frame": true, "win_w": 800, "win_h": 450, "warmup": 1}
   assert(candidate(st, opts), "viewer idle candidate")
   st = note_full_draw(st, opts)
   assert(ready_frames(st) == 1 && should_present(st, opts), "viewer idle warmup")
   st = mark_event_seen(st)
   assert(input_active(st, opts) && !candidate(st, opts), "viewer idle input blocks reuse")
   st = make()
   def posed = {"enabled": true, "gui_frame": true, "win_w": 800, "win_h": 450, "static_pose_ready": true, "skin_count": 1, "animation_count": 1}
   assert(candidate(st, posed), "viewer idle static skinned pose")
   print("✓ core.os.render.viewer.base.host.reuse self-test passed")
}
