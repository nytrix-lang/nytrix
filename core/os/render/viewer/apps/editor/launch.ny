;; Command-line help and startup configuration for the editor application.
;; Importing this module does not configure or open a renderer.
module core.os.render.viewer.apps.editor.launch(help_requested,print_help,scene_request,startup_config,configure_renderer,probe_flags)
use core
use core.common as common
use core.str as str
use core.math (max, min)
use core.os.args as cli
use core.os.fs as fs
use core.os.render.viewer.apps.files.browser.finder as finder
use core.os.render.viewer.engine.world.ground.terrain as terrain
use core.os.render.viewer.engine.world.ground.foliage as foliage
use core.os.render.window.consts as key
use core.os.render as gfx
use core.os.render.viewer.base.diagnostics.dump as ui_dump

fn scene_request(list argv) dict {
   "Keep a single interactive model and companion documents in the editor. Leave scripts and captures to the engine."
   if !argv.contains("--engine") { return {} }
   if common.env_truthy("NY_UI_BATCH_DUMP_ALL") { return {} }
   for name in ["NY_UI_CMD","NY_UI_POST_LOAD_CMD","NY_UI_BATCH_DUMP_FILE","NY_UI_BATCH_DUMP_LIST","NY_UI_BOOT_SCENE","NYTRIX_DEFAULT_SCENE"] {
      if common.env_trim(name)!="" { return {} }
   }
   def switches=["-gl","--gl","-opengl","--opengl","-vk","--vk","-vulkan","--vulkan",
      "-webgl","--webgl","-mock","--mock","-cpu","--cpu","-auto","--auto",
      "-v","--verbose","-vv","--engine","--museum","--museum-lab","--museum-terrain","--museum-park","--studio","--empty","--hot","-hot","--no-hot","--"]
   mut file=""
   mut recipe=""
   mut documents=["editor"]
   def modes=["--museum","--museum-lab","--museum-terrain","--museum-park","--studio","--empty"]
   mut int mode_count=0
   mut i=1
   while i<argv.len {
      mut arg=to_str(argv[i])
      i+=1
      if modes.contains(arg) {
         ;; Two scene modes at once are a scripted request for the engine.
         mode_count+=1
         if mode_count>1 { return {} }
      }
      if switches.contains(arg) { continue }
      if arg=="load" || arg=="--gltf" || arg=="-gltf" {
         def bool load_scene=arg=="load"
         arg=to_str(argv.get(i,""))
         i+=1
         if load_scene && (terrain.seed_from_name(arg)>=0 || foliage.seed_from_name(arg)>=0) {
            if file!="" || recipe!="" { return {} }
            recipe=arg
            continue
         }
         ;; A catalog name needs the engine's model resolver.
         if !finder.scene_file(arg) || !fs.is_file(arg) { return {} }
      }
      if str.startswith(arg,"-") || str.find(arg,";")>=0 { return {} }
      if finder.scene_file(arg) {
         if file!="" || recipe!="" { return {} }
         file=arg
      } elif !fs.is_file(arg) { return {} }
      documents=documents.append(arg)
   }
   {"file":file,"documents":documents,"recipe":recipe}
}

fn _editor_color(str code, str text) str {
   if common.env_truthy("NO_COLOR") { return text }
   def esc = chr(27)
   esc + "[" + code + "m" + text + esc + "[0m"
}

fn _editor_help_line(str left, str right) any {
   print("  " + _editor_color("1;36", left) + "  " + right)
   0
}

fn print_help() any {
   print(_editor_color("1;37", "Nytrix Editor"))
   print(_editor_color("90", "UI/editor testbed with buffers, panes, terminal, LSP hooks, and renderer diagnostics"))
   print("")
   print(_editor_color("1;33", "Usage"))
   print("  ./make ny etc/labs/editor.ny " + _editor_color("36", "[options]") + " " + _editor_color("90", "[file-or-folder]") )
   print("")
   _editor_help_line("--engine", "enter the lab as the player (shoulder view). F1 editor, F2 noclip, V first person")
   _editor_help_line("--engine --museum-lab", "walk the rendering gallery and physics courses")
   _editor_help_line("--engine --museum-terrain", "walk the endless terrain, --museum-park the island")
   _editor_help_line("--engine MODEL.glb [FILE ...]", "open Scene with a model and companion documents")
   _editor_help_line("--hot", "reload saved code and shaders between frames")
   _editor_help_line("--engine load terrain:42:alpine", "preview a seeded landscape, then use Scene > Terrain")
   _editor_help_line("--engine --empty", "open Scene without the default demo")
   _editor_help_line("Ctrl+Shift+G", "open the active glTF model or resume Scene, press again to return")
   _editor_help_line("--engine [options]", "scene viewport and inspector, use --engine --help for scene options")
   _editor_help_line("--input / Alt+X Input settings", "open the keyboard, mouse and gamepad tool; Esc returns to editor")
   _editor_help_line("--studio [FILE.nydaw]", "open Studio in this window · Ctrl+Shift+U switches back")
   _editor_help_line("--audio [FILE|DIRECTORY]", "open the lightweight sound player and audio asset browser")
   _editor_help_line("ny core/os/render/viewer/apps/daw/app.ny -- [OPTIONS]", "open Studio or render offline in a separate application")
   _editor_help_line("--browse [DIRECTORY] / browse-files", "open the editor with its Files sidebar focused")
   _editor_help_line("--files [DIRECTORY] / files / manager", "expand Files in the editor window, Ctrl+Shift+M returns")
   _editor_help_line("Alt+X file-manager", "expand the same browser across the window")
   _editor_help_line("Alt+X system-processes / system-performance / system-network / disk-usage", "open diagnostic detail without closing editor buffers")
   _editor_help_line("Ctrl+Shift+M", "switch focus between Files and the editor")
   _editor_help_line("--source / --split / --preview", "Markdown opens in full live preview, fragment shaders in split")
   _editor_help_line("Ctrl+Shift+V", "toggle source and live preview, toolbar selects all three modes")
   _editor_help_line("GLSL Preview", "open a .frag with mainImage(out vec4 color, in vec2 pixel) for live preview")
   _editor_help_line("Preview inputs", "iTime, iResolution, iControls.xy and iChannel0 from an open image tab")
   _editor_help_line("view FILE", "preview an image, text or binary file in the editor")
   _editor_help_line("img [options] IMAGE / hexdump [options] FILE", "render an image or inspect bytes in the terminal")
   _editor_help_line("storage [DIRECTORY]", "disk activity and folder usage in Files")
   _editor_help_line("system (gtop)", "Processes, performance and network diagnostics")
   print("")
   print(_editor_color("1;33", "Renderer"))
   _editor_help_line("-gl, --gl", "use OpenGL")
   _editor_help_line("-vk, --vk", "use Vulkan (default)")
   _editor_help_line("-auto", "auto-select renderer")
   _editor_help_line("-mock, -cpu", "software/headless mock renderer")
   print("")
   print(_editor_color("1;33", "Editing shortcuts (one unified keymap)"))
   _editor_help_line("Ctrl+P / Ctrl+G", "open a file / go to line")
   _editor_help_line("Ctrl+PageUp / Ctrl+PageDown", "switch tabs in the focused pane")
   _editor_help_line("Ctrl+C/X/V/Z/Y", "copy / cut / paste / undo / redo")
   _editor_help_line("Ctrl+Space", "show grouped actions: f files, x buffers/windows, e edit, h help")
   _editor_help_line("Ctrl+Shift+Space", "set a mark, then move to expand the region")
   _editor_help_line("Alt+B / Alt+F", "move back / forward by whole word")
   _editor_help_line("Alt+Backspace / Alt+D", "cut previous / next word")
   _editor_help_line("Ctrl+Alt+G", "cancel region or unfinished command chord")
   _editor_help_line("Alt+X / Ctrl+Shift+P", "search all commands by name")
   _editor_help_line("Ctrl+Space h k", "describe any shortcut; no Emacs mode to enable")
   print("")
   print(_editor_color("1;33", "Debug"))
   _editor_help_line("-v, --verbose", "bounded startup/input/render diagnostics")
   _editor_help_line("-vv", "compact deep diagnostics/profiler summaries")
   _editor_help_line("--trace-spam", "last-resort per-stage/per-glyph/per-frame tracing")
   print("")
   print(_editor_color("1;33", "Useful env"))
   _editor_help_line("Ctrl+.", "toggle hidden files in the project tree")
   _editor_help_line("NY_EDITOR_FONT_SIZE=n", "base body font size at the shared 85% UI scale")
   _editor_help_line("NY_EDITOR_TERM_FONT_SIZE=n", "embedded terminal font size (defaults to editor font metrics)")
   _editor_help_line("NY_EDITOR_TERM_FONT_REG/BOLD/ITAL/EMOJI=path", "embedded terminal font overrides")
   _editor_help_line("NY_EDITOR_TERM_FONT=path", "legacy alias for NY_EDITOR_TERM_FONT_REG")
   _editor_help_line("NY_EDITOR_TERM_FONT_FILTER=nearest|linear", "embedded terminal font filtering")
   _editor_help_line("NY_EDITOR_TERM_EMOJI_FONT_FILTER=nearest|linear", "embedded terminal emoji font filtering")
   _editor_help_line("NY_EDITOR_TERM_EMOJI=0|1", "toggle embedded terminal emoji font fallback")
   _editor_help_line("NY_EDITOR_DENSITY=x", "base editor chrome density at the shared 85% UI scale")
   _editor_help_line("NY_EDITOR_PROJECT_ROOT=path", "root project tree and fallback README.md")
   _editor_help_line("NY_EDITOR_INPUT_TRACE=1", "editor input trace")
   _editor_help_line("NY_EDITOR_OMNI=1", "print compact WM/renderer/editor state for early frames")
   _editor_help_line("NY_EDITOR_FRAME_TRACE=1", "print per-frame update/draw/present timings")
   _editor_help_line("NY_EDITOR_PERF_MONITOR=1", "start with live FPS/p95 and CPU-stage monitor visible")
   _editor_help_line("NY_EDITOR_PERF_LOG=1", "print rolling frame-pacing stats at exit")
   _editor_help_line("NY_EDITOR_PERF_ADVISOR=1", "print bounded slow-frame advice without full frame trace")
   _editor_help_line("NY_EDITOR_BENCH_LEAN=1", "opt into reduced mock benchmark; default is full UI")
   _editor_help_line("NY_EDITOR_DISABLE_RAIL_CACHE=1", "diagnostic: rebuild sidebar draw groups every frame")
   _editor_help_line("NY_EDITOR_FRAME_HASH=1", "print framebuffer hash for render lock tests")
   _editor_help_line("NY_EDITOR_FAST_PRESENT=1", "force low-latency immediate presentation")
   _editor_help_line("NY_EDITOR_VSYNC=1", "limit rendering to the monitor refresh rate for tear-free output")
   _editor_help_line("NY_UI_EDITOR_IDLE_REUSE=1", "enable present-only idle reuse for bench/debug")
   _editor_help_line("NY_UI_HEADLESS=1", "headless/mock mode")
   _editor_help_line("NY_VK_SAFE_TEXT=1", "force slow Vulkan text fallback for driver debugging")
   _editor_help_line("NY_VK_FAST_TEXT=0", "disable Vulkan atlas fast text")
   _editor_help_line("NY_VK_TEXTURE_TEXT=1", "debug Vulkan texture-atlas TTF path")
   print("")
   print(_editor_color("1;33", "Examples"))
   print("  ./make ny etc/labs/editor.ny -v -gl src/main.ny")
   print("  ./make ny etc/labs/editor.ny -vv -vk")
   0
}

fn help_requested() bool { cli.flag("-h") || cli.flag("--help") || cli.flag("help") }

fn _env_float_between(str name, f64 fallback, f64 lo, f64 hi) f64 {
   def raw = common.env_trim(name)
   if raw.len == 0 { return fallback }
   min(max(str.atof(raw), lo), hi)
}

fn startup_config() dict {
   def int START_W = common.env_int_clamped("NY_EDITOR_START_W", 1220, 240, 8192)
   def int START_H = common.env_int_clamped("NY_EDITOR_START_H", 760, 180, 8192)
   def START_FLAGS = key.WINDOW_CENTER | key.WINDOW_FOCUS_ON_SHOW | key.WINDOW_ALLOW_DND
   ;; A FIFO swapchain caps the entire editor loop to display refresh (often
   ;; 60-144Hz), even when drawing is much cheaper. Immediate presentation
   ;; removes that artificial limit on both GL and Vulkan. Vsync remains opt-in
   ;; for users prioritizing tear-free output/power draw over throughput.
   def EDITOR_PRESENT_MODE = common.env_truthy("NY_EDITOR_FAST_PRESENT") ? "immediate" :
   (common.env_truthy("NY_EDITOR_VSYNC") ? "fifo" : "immediate")
   def UI_DENSITY = _env_float_between("NY_EDITOR_DENSITY", 0.82, 0.54, 1.25)
   def int FONT_TITLE_SIZE = common.env_int_clamped("NY_EDITOR_TITLE_FONT_SIZE", 24, 8, 96)
   def int FONT_BODY_SIZE = common.env_int_clamped("NY_EDITOR_FONT_SIZE", 16, 8, 96)
   def int FONT_SMALL_SIZE = common.env_int_clamped("NY_EDITOR_SMALL_FONT_SIZE", 14, 8, 96)
   def int FONT_MODELINE_SIZE = common.env_int_clamped("NY_EDITOR_MODELINE_FONT_SIZE", 13, 8, 96)
   def TOP_H = max(21.0, 30.0 * UI_DENSITY)
   {"START_W": START_W, "START_H": START_H, "START_FLAGS": START_FLAGS, "EDITOR_PRESENT_MODE": EDITOR_PRESENT_MODE, "UI_DENSITY": UI_DENSITY, "FONT_TITLE_SIZE": FONT_TITLE_SIZE, "FONT_BODY_SIZE": FONT_BODY_SIZE, "FONT_SMALL_SIZE": FONT_SMALL_SIZE, "FONT_MODELINE_SIZE": FONT_MODELINE_SIZE, "TOP_H": TOP_H}
}

fn configure_renderer() {
   ui_dump.apply_verbose_argv()
   ;; Preserve deterministic mock replay. Explicit offscreen captures use
   ;; the requested renderer, including font and icon atlases.
   def capture=common.env_truthy("NY_UI_HEADLESS_GUI") && common.env_truthy("NYTRIX_AUTO_DUMP") && !common.env_truthy("NYTRIX_UI_REPLAY")
   if common.env_truthy("NY_UI_HEADLESS") && !capture { gfx.set_backend_type(gfx.BACKEND_MOCK) }
   else {
      gfx.apply_backend_env()
      gfx.apply_backend_argv()
   }
}

fn _editor_probe(str name) bool {
   common.env_truthy("NY_EDITOR_PROBE_" + name) ||
   common.env_truthy("NY_EDITOR_" + name + "_PROBE") ||
   common.env_truthy("NY_EDITOR_" + name + "_SELFTEST")
}

fn probe_flags() dict {
   {
      "STUDIO": _editor_probe("STUDIO"),
      "SCENE": _editor_probe("SCENE"),
      "INPUT": _editor_probe("INPUT"),
      "CONTEXT": _editor_probe("CONTEXT"),
      "TERMINAL": _editor_probe("TERMINAL"),
      "TERMINAL_DUMP": _editor_probe("TERMINAL_DUMP"),
      "SYNTAX": _editor_probe("SYNTAX"),
      "INLAY_LIVE": _editor_probe("INLAY_LIVE"),
      "LSP": _editor_probe("LSP"),
      "DAP": _editor_probe("DAP"),
      "NAV": _editor_probe("NAV"),
      "UNDO": _editor_probe("UNDO"),
      "ESCAPE": _editor_probe("ESCAPE"),
      "MODELINE": _editor_probe("MODELINE"),
      "CHORD": _editor_probe("CHORD"),
      "UNIFIED_KEYS": _editor_probe("UNIFIED_KEYS"),
      "FIND": _editor_probe("FIND"),
      "BUFFER_SEARCH": _editor_probe("BUFFER_SEARCH"),
      "QUICK_OPEN": _editor_probe("QUICK_OPEN"),
      "COLUMN": _editor_probe("COLUMN"),
      "GOTO_LINE": _editor_probe("GOTO_LINE"),
      "PALETTE": _editor_probe("PALETTE"),
      "WHICH_KEY": _editor_probe("WHICH_KEY"),
      "MULTICURSOR": _editor_probe("MULTICURSOR"),
      "ZOOM": _editor_probe("ZOOM"),
      "SOUND_PLAYER": _editor_probe("SOUND_PLAYER"),
      "SCROLLBAR": _editor_probe("SCROLLBAR"),
      "GOTO": _editor_probe("GOTO"),
      "GIT": _editor_probe("GIT"),
      "GIT_INLINE": _editor_probe("GIT_INLINE"),
      "TAB": _editor_probe("TAB"),
      "SELECT": _editor_probe("SELECT"),
      "TEXTGRID": _editor_probe("TEXTGRID"),
      "IMAGE": _editor_probe("IMAGE"),
      "BENCH": _editor_probe("BENCH"),
      "PERF": _editor_probe("PERF"),
      "POPUPS": _editor_probe("POPUPS")
   }
}
