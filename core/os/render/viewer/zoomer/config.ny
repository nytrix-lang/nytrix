;; Zoomer configuration, defaults, environment and diagnostics.
module core.os.render.viewer.zoomer.config(cf, cbool, load, text, write, default_path, env_flag, env_int, trace)
use core
use core.os (env, file_read, file_write, file_exists)
use core.os.fs (make_dir)
use core.str (split, strip, lower, atof, atoi, find_last, chr)

def str CONFIG_DEFAULT_PATH = "/.config/zoomer/config"

;; Config: the same keys, defaults and file syntax as the C original.
def list CONFIG_DEFAULTS = [
   ["min_scale", "0.01"],
   ["scroll_speed", "1.5"],
   ["drag_friction", "6.0"],
   ["scale_friction", "4.0"],
   ["scale_lerp_speed", "3.0"],
   ["camera_pan_amount", "200.0"],
   ["camera_position_lerp_speed", "3.0"],
   ["flashlight_lerp_speed", "8.0"],
   ["flashlight_disable_radius_multiplier", "2.0"],
   ["lerp_camera_recenter", "true"],
   ["camera_recenter_lerp_speed", "3.0"],
   ["blur_background", "true"],
   ["background_blur_radius", "10.0"],
   ["blur_outside_flashlight", "true"],
   ["outside_flashlight_blur_radius", "10.0"],
   ["hide_cursor_on_flashlight", "true"],
   ["bubble_mass", "1.0"],
   ["bubble_spring_k", "80.0"],
   ["bubble_damping", "8.0"],
   ["bubble_stretch_factor", "0.0001"],
   ["bubble_squeeze_factor", "0.5"],
   ["bubble_deform_smoothing", "8.0"],
   ["vertex_shader_path", "/etc/zoomer/vert.glsl"],
   ["fragment_shader_path", "/etc/zoomer/frag.glsl"]
]

mut dict zcfg = dict(40)

fn cfg_defaults() any {
   zcfg = dict(40)
   mut int i = 0
   while i < CONFIG_DEFAULTS.len {
      def list entry = CONFIG_DEFAULTS.get(i, [])
      def str key = to_str(entry.get(0, ""))
      def str value = to_str(entry.get(1, ""))
      zcfg[key] = 0.0
      config_set(key, value)
      i += 1
   }
   0
}

fn cf(str k) f64 { float(zcfg.get(k, 0.0)) }

fn cbool(str k) bool { cf(k) > 0.5 }

fn parse_bool(str v) bool {
   def str t = to_str(lower(strip(v)))
   t == "true" || t == "yes" || t == "on" || t == "1"
}

fn config_set(str key, str value) bool {
   def str k = to_str(lower(key))
   if !zcfg.contains(k) || k == "vertex_shader_path" || k == "fragment_shader_path" { return false }
   if k == "lerp_camera_recenter" || k == "blur_background" ||
   k == "blur_outside_flashlight" || k == "hide_cursor_on_flashlight" {
      zcfg[k] = parse_bool(value) ? 1.0 : 0.0
   } else { zcfg[k] = atof(value) }
   true
}

fn load(str path) bool {
   cfg_defaults()
   if !file_exists(path) {
      eprint("Config file not found: " + path + ". Using defaults.")
      return false
   }
   mut bool loaded = false
   match file_read(path) {
      ok(text) -> {
         def list lines = split(to_str(text), "\n")
         mut int i = 0
         while i < lines.len {
            def list body = split(to_str(lines.get(i, "")), "#")
            def list pair = split(to_str(body.get(0, "")), "=")
            if pair.len >= 2 {
               def str key = strip(to_str(pair.get(0, "")))
               def str value = strip(to_str(pair.get(1, "")))
               if config_set(key, value) { loaded = true }
            }
            i += 1
         }
      }
      err(_) -> { eprint("Could not read config: " + path) }
   }
   loaded
}

fn text() str {
   mut str out = "# Zoomer configuration\n# Booleans: true/false, yes/no, on/off, 1/0\n"
   mut int i = 0
   while i < CONFIG_DEFAULTS.len {
      def list entry = CONFIG_DEFAULTS.get(i, [])
      out = out + to_str(entry.get(0, "")) + " = " + to_str(entry.get(1, "")) + "\n"
      i += 1
   }
   out
}

fn write(str path) bool {
   def int slash = find_last(path, "/")
   if slash > 0 { make_dir(sx_prefix(path, slash)) }
   match file_write(path, text()) {
      ok(_) -> { true }
      err(_) -> {
         eprint("Failed to create config file: " + path)
         false
      }
   }
}

fn sx_prefix(str s, int stop) str {
   mut str out = ""
   mut int i = 0
   while i < stop && i < s.len {
      out = out + chr(load8(s, i))
      i += 1
   }
   out
}

fn env_flag(str name) bool {
   def v = env(name)
   is_str(v) && parse_bool(to_str(v))
}

fn env_int(str name, int fallback) int {
   def v = env(name)
   if !is_str(v) { return fallback }
   def int n = atoi(strip(to_str(v)))
   n > 0 ? n : fallback
}

fn trace(str msg) any {
   if env_flag("NYTRIX_ZOOMER_TRACE") { print("[zoomer] " + msg) }
   0
}

fn default_path() str {
   def home = env("HOME")
   if is_str(home) && to_str(home).len > 0 { return to_str(home) + CONFIG_DEFAULT_PATH }
   CONFIG_DEFAULT_PATH
}
