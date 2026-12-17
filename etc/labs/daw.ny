#!/usr/bin/env ny

;; Native tracker and sample workstation. The same renderer handles offline exports.
use core
use core.math (max)
use core.os (exit, msleep, file_exists, getcwd)
use core.os.path as path
use core.str as str
use core.os.ui.render.viewer.daw.ui as daw
use core.os.ui.render.viewer.daw.session as session
use core.os.ui.render.viewer.daw.synth as synth
use core.os.sound.daw.device as device
use core.os.sound.daw.plugin.cli as plugins
use core.os.args as cli
use core.os.fixture (ready, start_ui, tick_ui, quit_key, next_ui_key, exit_status)
use core.os.ui.render as gfx
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render.viewer.runtime as runtime
use core.os.ui.render.viewer.app as app
use core.os.ui.render.dump (auto_dump_delay_frames, auto_dump_enabled, auto_dump_pre_frame, auto_dump_post_frame)
use core.os.ui.window
use core.os.ui.window.consts as key

def options = cli.args()
def int first = to_str(options.get(1, "")) == "--" ? 2 : 1
def str command = to_str(options.get(first, ""))
if command=="--synth" { exit(synth.run()) }
if command=="--describe-plugin" { exit(plugins.run(options,first)) }
if command=="--scan-plugins" { exit(plugins.run(options,first+1)) }
if command=="--render-clap" { exit(plugins.render_mix(options,first+1)) }
if command=="--render-clap-child" { exit(plugins.render_child(options,first)) }
def live_rack=command=="--rack"
def live_instrument=command=="--instrument"
def live_insert=command=="--plugin" || live_instrument
def int plugin_arg=first+(live_instrument ? 2 : 1)
def stems=command=="--stems"
def export=command=="--render" || stems
if command=="--help" || command=="-h" {
   print("daw [song.nydaw]    or    daw --render|--stems mix.wav|.flac|.ogg [song.nydaw]")
   print("daw --synth    Open the keyboard instrument.")
   print("daw --scan-plugins [--retry] [CLAP files, VST3 bundles or directories]")
   print("daw --plugin effect.clap|effect.vst3 PLUGIN-ID [song.nydaw] [--state CLAP-STATE]")
   print("daw --rack rack.json [song.nydaw]")
   print("daw --instrument TRACK instrument.clap PLUGIN-ID [song.nydaw] [--state CLAP-STATE]")
   print("daw --render-clap mix.wav effect.clap PLUGIN-ID song.nydaw [--state file] [--param ID VALUE]")
   print("NY_AUDIO_BACKEND selects pipewire, jack, pulse, alsa, wasapi, winmm or coreaudio.")
   exit(0)
}
mut str file=command
if export || live_rack { file=to_str(options.get(first+2,"")) }
elif live_insert {
   def str item=to_str(options.get(plugin_arg+2,""))
   file=item=="--state" ? "" : item
}
def state=session.create(file!="" ? file : "Untitled.nydaw")
if file!="" && (!str.endswith(file,".nydaw") || !session.load(state,file)) {
   eprint("Cannot open project "+file)
   exit(1)
}
if live_rack && !session.load_rack(state,to_str(options.get(first+1,""))) { eprint(state["message"]) exit(2) }
if live_insert {
   def str plugin=to_str(options.get(plugin_arg,""))
   def str plugin_id=to_str(options.get(plugin_arg+1,""))
   if plugin_id=="" || !(str.endswith(plugin,".clap") || str.endswith(plugin,".vst3")) {
      eprint("Select a CLAP or VST3 effect and its ID from --scan-plugins.")
      exit(2)
   }
   if live_instrument {
      def str track=to_str(options.get(first+1,""))
      def int lane=str.atoi(track)-1
      if track.len!=1 || lane<0 || lane>=6 || !str.endswith(plugin,".clap") {
         eprint("Select a CLAP instrument and track 1 to 6.")
         exit(2)
      }
      state["insert_track"]=lane
   }
   state["insert_file"]=path.normalize(path.is_abs(plugin) ? plugin : path.join(getcwd(),plugin))
   state["insert_id"]=plugin_id
   def int cursor=plugin_arg+(file=="" ? 2 : 3)
   if options.len>cursor {
      if !str.endswith(plugin,".clap") || to_str(options.get(cursor,""))!="--state" || options.len!=cursor+2 {
         eprint("Use --state FILE after the optional project with a CLAP plug-in.")
         exit(2)
      }
      def str saved=to_str(options.get(cursor+1,""))
      if saved=="" || !file_exists(saved) { eprint("Cannot open plug-in state "+saved) exit(2) }
      state["insert_state"]=saved
   }
   state["message"]=(live_instrument ? "Track instrument  " : "Master insert  ")+path.basename(plugin)
}
if export {
   def str target=to_str(options.get(first+1,""))
   if target=="" || file_exists(target) { eprint("Choose a new WAV, FLAC or Ogg path.") exit(2) }
   def written=stems ? device.write_stems(state["doc"],target) : device.write_mix(state["doc"],target)
   if !written { eprint("Could not render mix.") exit(1) }
   print(stems ? "Rendered six stems for "+target : "Rendered "+target)
   exit(0)
}
gfx.apply_backend_env()
gfx.apply_backend_argv()
def extent = app.app_window_extent_from_env(false, 1280, 800)
def win = gfx.init_window(int(extent[0]), int(extent[1]), "Nytrix Studio   /   DAW", key.WINDOW_CENTER | key.WINDOW_SCALE_TO_MONITOR, true, true, 1)
if !win { panic("window init failed") }
window.set_exit_key(win, key.KEY_NULL)
ready("daw")
def delay = auto_dump_delay_frames(8)
def timeout = runtime.timeout_ns(0)
def fx = start_ui((auto_dump_enabled() ? delay + 2 : 0), 0, win.get("_mock", false),false)
mut fps = runtime.fps_begin()
def fonts = ["etc/assets/fonts/jetbrains.ttf", "etc/assets/fonts/maplemono.ttf"]
mut body, small = 0, 0
mut scale = 0.0
mut zoom = app.app_gui_scale_from_env()
mut frame = 0
mut dumped = false
mut failures = 0
while !gfx.window_should_close(win) && tick_ui(fx) {
   if quit_key(next_ui_key(fx)) { break }
   def fb = window.get_framebuffer_size(win)
   def sw = max(1.0, float(fb[0]))
   def sh = max(1.0, float(fb[1]))
   def dpi = app.app_dpi_scale_from_env_or_metrics(window.get_window_content_scale(win).get(0, 1.0), sh)
   mut e = window.check_event(win)
   while !is_nil(e) && !(is_int(e) && int(e) == 0) {
      def typ = window.event_type(e)
      def data = window.event_data(e)
      if typ == key.EVENT_KEY_PRESSED && (int(data.get("mods", data.get("mod", 0))) & key.MOD_CONTROL) != 0 {
         def next = app.app_zoom_key(int(data.get("key", 0)), app.app_effective_scale(dpi, zoom), dpi)
         if next > 0.0 {
            zoom = next / dpi
            e = window.check_event(win)
            continue
         }
      }
      if !daw.event(state,typ,data) { gui.feed_event(typ,data) }
      e = window.check_event(win)
   }
   def target = app.app_effective_scale(dpi, zoom)
   if target != scale {
      def pair = runtime.studio_fonts(fonts, target)
      if pair.len == 2 {
         def old = [body, small]
         body, small = int(pair[0]), int(pair[1])
         scale = target
         gui.set_scale(scale)
         gui.set_fonts(body, body, small)
         _ = runtime.retire_fonts(old, pair)
      }
   }
   gui.prepare_input(win, sw, sh)
   if !gfx.begin_frame_clear(gui.theme_color("window")) {
      failures += 1
      if failures >= 180 { break }
      msleep(32)
      continue
   }
   def dt = gfx.get_delta_time()
   fps = runtime.fps_tick(fps, dt)
   gfx.set_ortho_2d(0.0, sw, 0.0, sh)
   gui.begin_frame(0, body, sw, sh)
   daw.draw(state,sw,sh)
   gui.end_frame()
   auto_dump_pre_frame(dumped, frame, delay)
   if gfx.end_frame() { failures = 0 }
   else {
      failures += 1
      if failures >= 180 { break }
      msleep(32)
   }
   frame += 1
   dumped = auto_dump_post_frame(win, dumped, frame, delay, "build/cache/fb/ui/daw.png")
   runtime.close_on_timeout(win, int(fps.get("start", 0)), timeout)
}
session.close(state)
runtime.fps_finish("daw", fps)
gfx.close_window()
if failures >= 180 { eprint("DAW could not present the window.") exit(1) }
exit(exit_status(fx))
