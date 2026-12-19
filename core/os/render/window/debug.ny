;; Keywords: ui debug environment logging
;; Lightweight window/backend diagnostics without importing the renderer.
;; References:
;; - core.os.render.viewer.ui
;;
;; The full render dump module depends on the render facade, which in turn
;; pulls every graphics and image module into a window-only program.  Keep the
;; small logging contract used by window backends in this dependency-free
;; module so capability probes can compile and fail boundedly.
module core.os.render.window.debug(
   env_truthy_cached, env_present_cached, env_enabled_cached, env_toggle_cached,
   env_int_cached, elapsed_ms, debug_enabled, debug_verbose_enabled,
   event_trace_enabled, print_text, print_line, eprint_text,
   env_trim_cached, env_lower_cached, debug_deep_enabled, gfx_frame_trace_enabled,
   enabled, dump_trace_enabled, text_immediate_enabled, headless_gui_enabled,
   now, mark, dump_path, counter_add, set_framebuffer_hash_line, framebuffer_hash_line,
   trace_process_enabled, trace_process_sample, apply_verbose_argv
)

use core
use core.os.args as process_args
use core.common as common
use core.os.path as path
use core.str as str

mut _profile_counters, _framebuffer_hash_line = dict(32), ""
mut _proc_trace_next_frame, _proc_trace_last_ns, _proc_trace_last_rss = 0, 0, 0
mut _proc_trace_peak_rss = 0

fn env_truthy_cached(any name) bool { common.env_truthy(to_str(name)) }

fn env_present_cached(any name) bool { common.env_present(to_str(name)) }

fn env_enabled_cached(any name) bool { common.env_enabled(to_str(name)) }

fn env_toggle_cached(any name, bool default_value=false) bool {
   "Reads a boolean environment toggle."
   common.env_toggle(to_str(name), default_value)
}

fn env_int_cached(any name, int default_value=0, int min_value=-2147483648, int max_value=2147483647) int {
   "Reads an integer environment value clamped to the given range."
   common.env_int_clamped(to_str(name), default_value, min_value, max_value)
}

fn env_trim_cached(any name) str { common.env_trim(to_str(name)) }

fn env_lower_cached(any name) str { common.env_lower(to_str(name)) }

fn elapsed_ms(int t0) f64 { "Returns the milliseconds elapsed since `t0`." float(__monotonic_ns_raw() - t0) / 1e6 }

fn debug_enabled() bool { env_truthy_cached("NY_DEBUG") }

fn debug_verbose_enabled() bool { env_truthy_cached("NY_DEBUG_VERBOSE") }

fn debug_deep_enabled() bool { env_truthy_cached("NY_DEBUG_DEEP") }

fn gfx_frame_trace_enabled() bool { env_truthy_cached("NY_GFX_FRAME_TRACE") }

fn enabled() bool { "Returns whether UI profiling is enabled." env_truthy_cached("NY_GUI_PROFILE") || env_truthy_cached("NY_UI_PROFILE") }

fn dump_trace_enabled() bool { env_truthy_cached("NY_UI_GUI_DUMP_TRACE") }

fn text_immediate_enabled() bool {
   "Returns whether immediate text mode is enabled."
   env_truthy_cached("NY_GUI_TEXT_IMMEDIATE") || env_truthy_cached("NY_UI_TEXT_IMMEDIATE")
}

fn headless_gui_enabled() bool { env_truthy_cached("NY_UI_HEADLESS_GUI") }

fn now() int { __monotonic_ns_raw() }

fn mark(any label, int t0, any detail="") bool {
   "Prints a profile line for `label` when profiling is enabled."
   if !enabled() || t0 <= 0 { return false }
   print_line("gui:prof", to_str(label) + "=" + to_str(elapsed_ms(t0)) + "ms" + to_str(detail))
   true
}

fn dump_path(str path_env, str fallback_name) str {
   "Returns the dump path from `path_env`, or a default path named `fallback_name`."
   def configured = env_trim_cached(path_env)
   configured.len > 0 ? configured : path.join(path.temp_dir(), fallback_name)
}

fn counter_add(str name, f64 value=1.0) f64 {
   "Adds `value` to a profile counter and returns its new total."
   def next = float(_profile_counters.get(name, 0.0)) + value
   _profile_counters[name] = next
   next
}

fn framebuffer_hash_line() str {
   "Returns the most recent framebuffer hash line."
   _framebuffer_hash_line
}

fn set_framebuffer_hash_line(any line) bool {
   "Records the framebuffer hash line for later output."
   _framebuffer_hash_line = to_str(line)
   true
}

fn trace_process_enabled() bool { env_truthy_cached("NY_TRACE_PROC") }

fn _proc_status_value(list lines, str key) int {
   mut i = 0
   while i < lines.len {
      def line = to_str(lines.get(i, ""))
      if str.startswith(line, key) {
         mut j, value = 0, 0
         while j < line.len && (load8(line, j) < 48 || load8(line, j) > 57) { j += 1 }
         while j < line.len {
            def c = load8(line, j)
            if c < 48 || c > 57 { break }
            value = value * 10 + c - 48
            j += 1
         }
         return value
      }
      i += 1
   }
   0
}

fn trace_process_sample(int frame=0, str label="") bool {
   "Emits a throttled Linux RSS sample when NY_TRACE_PROC is enabled."
   if !trace_process_enabled() || os() != "linux" { return false }
   def now_ns = __monotonic_ns_raw()
   def every_ms = env_int_cached("NY_TRACE_PROC_EVERY_MS", 1000, 50, 60000)
   if frame <= 0 && _proc_trace_last_ns > 0 && now_ns - _proc_trace_last_ns < every_ms * 1000000 { return false }
   if frame > 2 {
      def every_frames = env_int_cached("NY_TRACE_PROC_EVERY_FRAMES", 120, 1, 1000000)
      if every_frames > 1 && _proc_trace_next_frame > 0 && frame < _proc_trace_next_frame { return false }
      _proc_trace_next_frame = frame + every_frames
   }
   match file_read("/proc/self/status") {
      ok(raw) -> {
         def lines = str.split(to_str(raw), "\n")
         def rss = _proc_status_value(lines, "VmRSS:")
         if rss <= 0 { return false }
         def vsz = _proc_status_value(lines, "VmSize:")
         def threads = _proc_status_value(lines, "Threads:")
         if rss > _proc_trace_peak_rss { _proc_trace_peak_rss = rss }
         def delta = _proc_trace_last_rss > 0 ? rss - _proc_trace_last_rss : 0
         _proc_trace_last_ns, _proc_trace_last_rss = now_ns, rss
         print_line("proc", "f=" + to_str(frame) + " rss=" + to_str(rss) + "KiB d=" +
            to_str(delta) + "KiB peak=" + to_str(_proc_trace_peak_rss) + "KiB vsz=" +
            to_str(vsz) + "KiB thr=" + to_str(threads) + " tag=" + to_str(label))
         true
      }
      err(_) -> false
   }
}

fn apply_verbose_argv(int start_index=1) bool {
   "Applies verbosity flags from the command line."
   mut i = max(0, start_index)
   mut found = false
   def cli_argv = process_args.args()
   while i < cli_argv.len {
      def arg = to_str(cli_argv.get(i, ""))
      if arg == "-v" || arg == "-vv" || arg == "-vvv" || arg == "--verbose" || arg == "--debug" || arg == "--trace" {
         found = true
      }
      i += 1
   }
   found
}

fn event_trace_enabled() bool { env_truthy_cached("NY_UI_EVENT_TRACE") }

fn print_text(any line) bool {
   "Prints `line` to stdout."
   print(line)
   true
}

fn print_line(any tag, any line="") bool {
   "Prints `line` to stdout with a bracketed tag."
   print("[" + to_str(tag) + "] " + to_str(line))
   true
}

fn eprint_text(any line) bool {
   "Prints `line` to stderr."
   _eprint_raw(to_str(line))
   _eprint_raw("\n")
   true
}
