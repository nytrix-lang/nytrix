;; Keywords: engine cli args viewer options os ui render scene
;; Command-line option parsing for engine viewer startup and model loading.
;; References:
;; - core.os.args
;; - core.os.render.viewer.graphics.assets.viewer
module core.os.render.viewer.engine.cli(has_help_arg, print_help, museum_path, motion_scene, argv_list, parse_options, startup_plan, option_takes_value)
use core
use core.common as common
use core.os.args as process_args
use core.str as str

;; Scene names the Museum game answers to (museum/game.ny). The CLI only
;; spells them; the registered game decides whether it can build them.
def str museum_path = "museum:lab"
def int motion_scene = 0

fn argv_list() list {
   "Returns process argv as a Nytrix list."
   process_args.args()
}

fn _value(args, i) str {
   (is_list(args) && i + 1 < args.len) ? str.strip(to_str(args.get(i + 1, ""))) : ""
}

fn _truthy_token(token) str {
   str.lower(str.strip(to_str(token)))
}

fn _name_in_list(name, items) bool {
   def needle = _truthy_token(name)
   for item in items {
      if _truthy_token(item) == needle { return true }
   }
   false
}

fn _startup_cmd_arity(cmd, one_arg_cmds) int {
   if _name_in_list(cmd, one_arg_cmds) { return 1 }
   (_truthy_token(cmd) == "bg") ? 3 : 0
}

fn option_takes_value(token_l) bool {
   "Returns true for CLI options that consume the next token."
   match _truthy_token(token_l) {
      "--timeout", "--dump-path", "--dump-settle-frames", "--profile-dir", "--dump-dir",
      "--dump-models", "--dump-png-level", "--gui-shot", "--gui-layout",
      "--expect-frame-hash", "--expect-fb-hash", "--check-frame-hash", "--set",
      "--script", "-o", "--output", "--spawn", "--physics", "--camera", "--save-camera", "--shading", "--sun-angle", "--scene-index" -> true
      _ -> false
   }
}

fn _default_options() dict {
   {
      "headless": false, "nosurface": false, "bench": false, "sim": false,
      "surfaced_headless": false, "nosurface_profile": false,
      "dump_requested": false, "frame_hash_requested": false,
      "dump_all": false, "dump_missing": false, "dump_path": "",
      "dump_dir": "", "batch_models_raw": "", "png_encode_level": -1,
      "gui_shot": "", "gui_probe": false, "gui_layout": "",
      "dump_delay_frames": -1, "timeout_sec": -1.0,
      "profile": false, "profile_frame_trace": false, "render_trace": false,
      "frame_trace": false, "frame_print_every": false, "profile_dir": "",
      "render_introspect": false,
      "render_backend": "", "verbose": false, "help": false
   }
}

fn _set_headless(out, bool bench=false, bool sim=false) {
   out["headless"] = true
   out["nosurface"] = true
   out["bench"] = bench
   out["sim"] = sim
}

fn _parse_mode_option(out, str key) bool {
   if key == "--museum-motion" || key == "--museum-servo" {
      if !out.contains("scene_index") { out["scene_index"] = motion_scene }
   } elif key == "--headless" {
      _set_headless(out)
   } elif key == "--compare-headless" || key == "--surfaced-headless" {
      out["surfaced_headless"] = true
   } elif key == "--headless-sim" || key == "--real-headless" {
      _set_headless(out, true, true)
   } elif key == "--nosurface-profile" {
      _set_headless(out, true, true)
      out["nosurface_profile"] = true
   } else {
      return false
   }
   true
}

fn _parse_switch_option(out, str key) bool {
   if key == "-h" || key == "--help" || key == "help" {
      out["help"] = true
   } elif key == "--overcast" {
      out["overcast"] = true
   } elif key == "--studio" {
      out["studio"] = true
   } elif key == "--pose" {
      out["pose_editor"] = true
   } elif key == "--blender" {
      ;; Old launch scripts can keep running; there is no separate keymap.
      return true
   } elif key == "--dump" {
      out["dump_requested"] = true
   } elif key == "--frame-hash" || key == "--fbhash" {
      out["dump_requested"] = true
      out["frame_hash_requested"] = true
   } elif key == "--dump-all" {
      out["dump_all"] = true
   } elif key == "--dump-missing" {
      out["dump_missing"] = true
   } elif key == "--ms-profile" || key == "--msprofile" || key == "--profile-ms" {
      out["profile"] = true
   } elif key == "--render-introspect" || key == "--introspect" || key == "--render-inspect" {
      out["render_introspect"] = true
   } elif key == "--render-trace" {
      out["profile"] = true
      out["profile_frame_trace"] = true
      out["render_trace"] = true
      out["frame_print_every"] = true
   } elif key == "--frame-trace" {
      out["frame_trace"] = true
   } elif key == "-vk" || key == "--vk" || key == "-vulkan" || key == "--vulkan" {
      out["render_backend"] = "vk"
   } elif key == "-auto" || key == "--auto" || key == "--render-auto" {
      out["render_backend"] = "auto"
   } elif key == "-gl" || key == "--gl" || key == "-opengl" || key == "--opengl" {
      out["render_backend"] = "gl"
   } elif key == "-webgl" || key == "--webgl" {
      out["render_backend"] = "webgl"
   } elif key == "-mock" || key == "--mock" || key == "-cpu" || key == "--cpu" || key == "-software" || key == "--software" {
      out["render_backend"] = "mock"
   } elif key == "-v" || key == "--verbose" || key == "-vv" || key == "-vvv" || key == "--debug" || key == "--debug-deep" || key == "-trace" || key == "--trace" || key == "-trace-ui" || key == "--trace-ui" || key == "--trace-spam" {
      out["verbose"] = true
   } else {
      return false
   }
   true
}

fn _parse_value_option(args, int i, str key, out) int {
   if i + 1 >= args.len { return i }
   def raw = _value(args, i)
   if key == "--shading" {
      out["shading"] = raw
   } elif key == "--sun-angle" {
      out["sun_diameter"] = float(str.atof(raw))
   } elif key == "--scene-index" {
      out["scene_index"] = int(str.atof(raw))
   } elif key == "--timeout" {
      if raw.len > 0 { out["timeout_sec"] = float(str.atof(raw)) }
   } elif key == "--dump-path" {
      if raw.len > 0 {
         out["dump_path"] = raw
         out["dump_requested"] = true
      }
   } elif key == "--dump-dir" {
      if raw.len > 0 { out["dump_dir"] = raw }
   } elif key == "--dump-models" {
      if raw.len > 0 {
         out["batch_models_raw"] = raw
         out["dump_all"] = true
      }
   } elif key == "--dump-png-level" {
      if raw.len > 0 { out["png_encode_level"] = int(str.atof(raw)) }
   } elif key == "--gui-shot" {
      if raw.len > 0 {
         out["gui_shot"] = raw
         out["gui_probe"] = true
      }
   } elif key == "--gui-layout" {
      if raw.len > 0 { out["gui_layout"] = raw }
   } elif key == "--dump-settle-frames" {
      if raw.len > 0 { out["dump_delay_frames"] = int(str.atof(raw)) }
   } elif key == "--profile-dir" {
      if raw.len > 0 { out["profile_dir"] = raw }
   } else {
      return i
   }
   i + 1
}

fn parse_options(args) dict {
   "Parses viewer CLI flags into runtime option fields."
   mut post_cmds = []
   mut out = _default_options()
   if !is_list(args) { out["post_load_cmds"] = post_cmds return out }
   mut i = 1
   while i < args.len {
      def key = _truthy_token(args.get(i, ""))
      if (key == "--spawn" || key == "--physics" || key == "--camera" || key == "--save-camera") && i + 1 < args.len {
         def prefix = key == "--spawn" ? "spawn " : key == "--physics" ? "physics " : key == "--camera" ? "camera " : "camera save "
         post_cmds = post_cmds.append(prefix + _value(args, i))
         i += 2
         continue
      }
      def next_i = _parse_value_option(args, i, key, out)
      if next_i != i {
         i = next_i
      } elif _parse_mode_option(out, key) || _parse_switch_option(out, key) {
         0
      } elif key == "--files" {
         post_cmds = post_cmds.append("files")
      } elif key == "--mesh" {
         post_cmds = post_cmds.append("mesh")
      } elif key == "--map" {
         post_cmds = post_cmds.append("map")
      } elif key == "--autofit" {
         post_cmds = post_cmds.append("autofit")
      } elif key == "--lookat" {
         post_cmds = post_cmds.append("lookat")
      }
      i += 1
   }
   if _truthy_token(out.get("shading", "")) == "wireframe" {
      out["shading"] = "lit"
      post_cmds = post_cmds.append("wireframe on")
   }
   out["post_load_cmds"] = post_cmds
   out
}

fn startup_plan(args, one_arg_cmds=[]) dict {
   "Parses startup scene loads and command actions from argv."
   mut actions = []
   mut direct_scene = ""
   if !is_list(args) { return {"actions": actions, "direct_scene": direct_scene} }
   mut i = 1
   while i < args.len {
      mut token = str.strip(to_str(args.get(i, "")))
      if token.len == 0 || token == ";" { i += 1 continue }
      def token_l = _truthy_token(token)
      def token_parts = str.split_words(token)
      if token_parts.len > 1 && _truthy_token(token_parts.get(0, "")) == "load" {
         direct_scene = str.strip(str.join_words(token_parts, " ", 1))
         actions = actions.append({"kind": "scene", "value": direct_scene})
         i += 1
         continue
      }
      if token_l == "--museum-motion" || token_l == "--museum-servo" {
         direct_scene = token_l=="--museum-motion" ? "museum:motion" : "museum:servo"
         actions = actions.append({"kind":"scene","value":direct_scene})
         i += 1
         continue
      }
      ;; --museum-chamber is deprecated: the Physics Chamber was removed and
      ;; its fixtures (contact bay, calibrated stair) stand in the lab.
      if token_l == "--museum" || token_l == "--museum-park" || token_l == "--museum-lab" || token_l == "--museum-terrain" || token_l == "--museum-chamber" {
         direct_scene = token_l=="--museum-park" ? "museum:park" : (token_l=="--museum-terrain" ? "museum:quarry" : museum_path)
         actions = actions.append({"kind": "scene", "value": direct_scene})
         i += 1
         continue
      }
      if token_l == "load" && i + 1 < args.len {
         direct_scene = _value(args, i)
         actions = actions.append({"kind": "scene", "value": direct_scene})
         i += 2
         continue
      }
      if token_l == "-ex" || token_l == "--ex" {
         if i + 1 < args.len { actions = actions.append({"kind": "cmd", "value": to_str(args.get(i + 1, ""))}) i += 2 continue }
         i += 1 continue
      }
      if token_l == "-gltf" || token_l == "--gltf" {
         def spec = _value(args, i)
         if spec.len > 0 { actions = actions.append({"kind": "cmd", "value": "load " + spec}) }
         i += (i + 1 < args.len) ? 2 : 1
         continue
      }
      if token_l == "-vulkan" || token_l == "--vulkan" ||
      token_l == "-vk" || token_l == "--vk" ||
      token_l == "--files" || token_l == "--mesh" || token_l == "--map" || token_l == "--pose" || token_l == "--blender" || token_l == "--overcast" || token_l == "--studio" || token_l == "-gl" || token_l == "--gl" ||
      token_l == "-opengl" || token_l == "--opengl" ||
      token_l == "-webgl" || token_l == "--webgl" ||
      token_l == "-mock" || token_l == "--mock" ||
      token_l == "-cpu" || token_l == "--cpu" ||
      token_l == "-software" || token_l == "--software" ||
      token_l == "-v" || token_l == "--verbose" || token_l == "-vv" || token_l == "-vvv" || token_l == "--debug" ||
      token_l == "--debug-deep" || token_l == "-trace" || token_l == "--trace" || token_l == "-trace-ui" || token_l == "--trace-ui" ||
      token_l == "--trace-spam" || token_l == "-h" || token_l == "--help" || token_l == "help" ||
      token_l == "-gltf-debug" || token_l == "--gltf-debug"{
         i += 1
         continue
      }
      if option_takes_value(token_l) { i += 2 continue }
      if str.find(token, "-") == 0 { i += 1 continue }
      if str.find(token, ";") >= 0 {
         actions = actions.append({"kind": "cmds", "value": token})
         i += 1
         continue
      }
      def want = _startup_cmd_arity(token_l, one_arg_cmds)
      mut line = token
      mut used = 0
      while used < want && i + 1 + used < args.len {
         line = line + " " + to_str(args.get(i + 1 + used, ""))
         used += 1
      }
      actions = actions.append({"kind": "cmd", "value": line})
      i += 1 + used
   }
   {"actions": actions, "direct_scene": direct_scene}
}

#main {
   def args = ["ny", "--headless-sim", "--gl", "--timeout", "2.5", "--gui-shot", "probe", "load", "Milky"]
   def opt = parse_options(args)
   def plan = startup_plan(args, ["load"])
   assert(bool(opt.get("headless", false)) && bool(opt.get("sim", false)) && float(opt.get("timeout_sec", 0.0)) == 2.5, "viewer cli options")
   def actions = plan.get("actions", [])
   assert(to_str(opt.get("render_backend", "")) == "gl", "viewer cli render backend")
   assert(to_str(opt.get("gui_shot", "")) == "probe" && bool(opt.get("gui_probe", false)) && to_str(plan.get("direct_scene", "")) == "Milky", "viewer cli startup")
   assert(is_list(actions) && actions.len == 1 && actions.get(0, {}).get("kind", "") == "scene", "viewer cli action order")
   print("✓ core.os.render.viewer.engine.cli self-test passed")
}

fn _ui_cli_color(str code, str text) str {
   if common.env_truthy("NO_COLOR") { return text }
   def esc = chr(27)
   esc + "[" + code + "m" + text + esc + "[0m"
}

fn has_help_arg() bool {
   def cli_argv = process_args.args()
   mut i = 1
   while i < cli_argv.len {
      def str a = str.lower(str.strip(to_str(cli_argv.get(i, ""))))
      if a == "-h" || a == "--help" || a == "help" { return true }
      i += 1
   }
   false
}

fn _ui_help_line(str left, str right) any {
   print("  " + _ui_cli_color("1;36", left) + "  " + right)
   0
}

fn print_help() any {
   print(_ui_cli_color("1;37", "Nytrix UI Engine"))
   print(_ui_cli_color("90", "Renderer, model viewer, GUI/editor shell, diagnostics, and benchmark harness"))
   print("")
   print(_ui_cli_color("1;33", "Usage"))
   print("  ./make ny etc/labs/editor.ny --engine " + _ui_cli_color("36", "[options]") + " " + _ui_cli_color("90", "[load MODEL | commands]") )
   print("")
   print(_ui_cli_color("1;33", "Renderer"))
   _ui_help_line("-gl, --gl", "use OpenGL")
   _ui_help_line("-vk, --vk", "use Vulkan (default)")
   _ui_help_line("-auto, --auto", "auto-select Vulkan/OpenGL/mock")
   _ui_help_line("-mock, -cpu", "software/headless mock renderer")
   print("")
   print(_ui_cli_color("1;33", "Scenes / commands"))
   _ui_help_line("load NAME", "load asset/model by catalog name")
   _ui_help_line("load terrain:42:alpine", "seed from 0 to 4294967295, presets valley, alpine and mesa")
   _ui_help_line("--ex \"terrain next\"", "advance the seed, use terrain help in the console for more controls")
   _ui_help_line("--hot", "reload code, procedural generators and Vulkan shaders on save")
   _ui_help_line("--studio", "Vulkan shadows, horizon AO, indirect light, bloom and AgX")
   _ui_help_line("--spawn NODE", "Duplicate a mesh from the active glTF by node index")
   _ui_help_line("--physics ACTION", "play, pause, step N, reset, ragdoll, drive, react, nudge, walk, follow, left, kick, fly, record, replay, colliders, bvh, hide")
   _ui_help_line("--shading MODE", "Inspect lit, normals, mr, ao, gi, shadow, refraction, culling, meshlets or wireframe")
   _ui_help_line("F3", "toggle the compact all-in-one frame profiler HUD")
   _ui_help_line("F3 + Tab/arrows", "cycle optional HUD focus modes")
   _ui_help_line("--museum", "open the lab (default when no scene is selected)")
   _ui_help_line("museum tests", "list in-memory diagnostics, e.g. load museum:probe/morph-targets-12")
   _ui_help_line("--museum-motion", "generate the native animated Motion Lab")
   _ui_help_line("--museum-servo", "generate the native animated Servo Lab")
   _ui_help_line("--empty", "start with an empty viewport instead of the Museum")
   _ui_help_line("--mesh", "open the vertex editor for a rigid mesh")
   _ui_help_line("--files", "open the folder browser (Ctrl+O)")
   _ui_help_line("--map", "open the camera map and searchable view list (M)")
   _ui_help_line("--pose", "start on the Pose tab when the editor opens")
   _ui_help_line("G / R / S", "grab / rotate / scale selected scene root; X/Y/Z constrain, Enter confirms, Esc cancels")
   _ui_help_line("W / E / T", "move / rotate / scale gizmo; Shift+Tab toggles snapping")
   _ui_help_line("Mouse", "LMB select/edit; hold RMB to fly; MMB pan; Alt+LMB/MMB orbit")
   _ui_help_line("--museum-lab", "open the lab and its test stations")
   _ui_help_line("--museum-terrain", "open Terrain, the endless land")
   _ui_help_line("--museum-park", "open the island without lab fixtures")
   _ui_help_line("--camera NAME", "select an embedded camera by name or number")
   _ui_help_line("--save-camera FILE", "append current view to a new glTF or GLB copy")
   _ui_help_line("--scene-index N", "load a zero-based glTF scene")
   _ui_help_line("--sun-angle DEG", "set the Vulkan directional light diameter (0–12 degrees)")
   _ui_help_line("-gltf PATH", "load a glTF file")
   _ui_help_line("-ex CMD", "run viewer command after startup")
   _ui_help_line("--gui-shot NAME", "open a GUI tool/panel for dumps")
   print("")
   print(_ui_cli_color("1;33", "Headless / test"))
   _ui_help_line("--headless", "headless mock/no-surface run")
   _ui_help_line("--headless-sim", "headless simulation/benchmark path")
   _ui_help_line("--dump", "capture output frame")
   _ui_help_line("--dump-path PATH", "capture to PATH")
   _ui_help_line("--timeout SEC", "auto-close after idle timeout")
   print("")
   print(_ui_cli_color("1;33", "Debug"))
   _ui_help_line("F3 / stats", "toggle the compact all-in-one Frame Profiler HUD")
   _ui_help_line("F3 + Tab/arrows", "cycle optional HUD focus modes")
   _ui_help_line("-v, --verbose", "bounded startup/input/render diagnostics")
   _ui_help_line("-vv", "compact deep diagnostics/profiler summaries")
   _ui_help_line("--trace-spam", "last-resort per-stage/per-glyph/per-frame tracing")
   _ui_help_line("--render-introspect", "rank render bottlenecks and print tuning flags")
   _ui_help_line("--render-trace", "print render frame trace")
   print("")
   print(_ui_cli_color("1;33", "Examples"))
   print("  ./make ny etc/labs/editor.ny --engine -v -vk load BoxAnimated")
   print("  ./make ny etc/labs/editor.ny --engine --headless --inspect load Mk23")
   0
}
