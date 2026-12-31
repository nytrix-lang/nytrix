;; Keywords: viewer idle timing throttle frame os ui render
;; Idle timing and frame pacing helpers for reducing unnecessary viewer work.
;; References:
;; - core.os.render.viewer.base.host.runtime
module core.os.render.viewer.base.host.idle(invalidate,enabled, note_events_seen, mark_event_seen, note_full_draw, try_present)
use core
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render.viewer.base.host.reuse

mut _state = reuse.make()
mut _mode = -1

fn enabled() bool {
   "Returns whether viewer idle-frame reuse is enabled."
   if _mode == -1 {
      _mode = (ui_profile.env_toggle_cached("NY_UI_GUI_IDLE_REUSE", true) &&
         !ui_profile.env_truthy_cached("NY_UI_DISABLE_GUI_IDLE_REUSE")) ? 1 : 0
   }
   _mode == 1
}

fn note_events_seen(seen) bool {
   "Records event activity in the viewer reuse state."
   if !enabled() { return bool(seen) }
   _state = reuse.note_events_seen(_state, seen)
   reuse.events_seen(_state)
}

fn mark_event_seen() bool {
   "Marks the viewer reuse state as event-active."
   if !enabled() { return true }
   _state = reuse.mark_event_seen(_state)
   true
}

fn note_full_draw(opts) bool {
   "Updates viewer reuse state after a full draw."
   if !enabled() { return false }
   _state = reuse.note_full_draw(_state, opts)
   true
}

fn invalidate() { _state=reuse.reset(_state,"content") }

fn try_present(opts,any redraw=0) bool {
   "Attempts a present-only frame through the viewer reuse state."
   enabled() && reuse.try_present(_state, opts,redraw)
}

#main {
   assert(is_bool(enabled()), "viewer idle enabled")
   assert(mark_event_seen(), "viewer idle mark")
   print("✓ core.os.render.viewer.base.host.idle self-test passed")
}
