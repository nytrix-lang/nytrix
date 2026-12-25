;; DAW application: command dispatch, window lifetime and frame loop.
module core.os.render.viewer.daw.runtime(run, startup_sound_enabled, prepare, prepare_editor, request_close, close_choice)
use core
use core.math (max)
use core.os (msleep, file_exists, getcwd)
use core.os.path as path
use core.str as str
use core.os.render.viewer.daw.ui as daw
use core.os.render.viewer.daw.session as session
use core.os.render.viewer.daw.synth as synth
use core.os.sound.daw.device as device
use core.os.sound.daw.engine as engine
use core.os.sound.daw.plugin.cli as plugins
use core.common as common
use core.os.render.viewer.daw.diagnostics as sound_test
use core.os.fixture (ready, start_ui, tick_ui, quit_key, next_ui_key, exit_status)
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.viewer.host.runtime as runtime
use core.os.render.viewer.host.app as app
use core.os.render.viewer.toolkit.theme as appearance
use core.os.render.viewer.diagnostics.dump (auto_dump_delay_frames, auto_dump_enabled, auto_dump_pre_frame, auto_dump_post_frame)
use core.os.render.window
use core.os.render.window.consts as key

fn _first(list args) int { to_str(args.get(1,""))=="--" ? 2 : 1 }

fn startup_sound_enabled(any win, bool silent=false) bool {
   if silent || win.get("_mock",false) || !common.env_toggle("NY_DAW_STARTUP_SOUND",true) { return false }
   if common.env_truthy("NYTRIX_UI_REPLAY") || common.env_truthy("NY_UI_HEADLESS") ||
   common.env_truthy("NY_UI_HEADLESS_GUI") || common.env_truthy("NY_UI_HEADLESS_SIM") ||
   common.env_truthy("NY_UI_REAL_HEADLESS_SIM") || common.env_truthy("NY_UI_OFFLINE") ||
   auto_dump_enabled() || common.env_present("NY_UI_GUI_AUTO_DUMP") { return false }
   if common.env_present("NYTRIX_FIXTURE_FRAMES") || common.env_present("NYTRIX_FIXTURE_TIMEOUT_MS") ||
   common.env_present("NYTRIX_FIXTURE_KEYS") || common.env_present("NYTRIX_FIXTURE_EVENTS") { return false }
   true
}

fn _legacy_synth(list args,int first) bool {
   if to_str(args.get(first,""))=="--legacy-synth" || common.env_present("NY_SYNTH_PRESET") { return true }
   for i in range(first+1,args.len) {
      def token=to_str(args[i])
      if token=="--preset" || str.startswith(token,"--preset=") { return true }
   }
   false
}

fn _backend_switch(str token) bool {
   for flag in ["--gl","-gl","--opengl","-opengl","--webgl","-webgl","--vk","-vk","--vulkan","-vulkan","--mock","-mock","--cpu","-cpu","--software","-software","--auto","-auto","--render-auto","--verbose","-v","-vv","-vvv","--debug","--trace","--trace-ui","-trace","-trace-ui","--debug-deep","--trace-deep","--trace-spam","--debug-spam"] {
      if flag==token { return true }
   }
   false
}

fn _initial_workspace(dict s) {
   ;; Start a real project in an existing workspace. The same options are
   ;; useful for deterministic framebuffer captures; no synthetic UI state.
   def str view=common.env_lower("NY_DAW_VIEW")
   ;; Use explicit IDs rather than relying on a dynamic list-to-int
   ;; conversion (optimized native builds must preserve the workspace ID).
   if view=="steps" { s["tab"]=0 }
   elif view=="piano" || view=="notes" { s["tab"]=1 }
   elif view=="tracker" { s["tab"]=2 }
   elif view=="session" {
      if session.enable_session(s) { s["tab"]=3 }
   }
   elif view=="arrange" || view=="arrangement" { s["tab"]=4 }
   elif view=="generate" { s["tab"]=8 }
   elif view=="mixer" { s["tab"]=5 }
   elif view=="sound" || view=="panel" { s["tab"]=6 }
   elif view=="synth" || view=="instrument" { s["tab"]=7 }
   elif view=="fx" || view=="motion" || view=="envelope" {
      s["tab"]=7 s["synth_front"]=true
      s["synth_front_page"]=view=="fx" ? 3 : (view=="motion" ? 2 : 1)
   }
   if common.env_present("NY_DAW_TRACK") {
      _=session.select_track(s,common.env_int_clamped("NY_DAW_TRACK",1,1,6)-1)
   }
   if int(s["tab"])<=2 { s["note_workspace"]=int(s["tab"]) }
   def str panel=common.env_lower("NY_DAW_PANEL")
   def list panels=["sound","rack","plugins","project"]
   for i in range(panels.len) { if panel==panels[i] { s["inspector_page"]=i } }
   def str graph=common.env_lower("NY_DAW_GRAPH")
   def list graphs=["signal","modulation","routing","rack","grid"]
   for i in range(graphs.len) { if graph==graphs[i] { s["synth_graph"]=i } }
   def str node=common.env_trim("NY_DAW_NODE")
   if node!="" { s["synth_node"]=node }
   if common.env_toggle("NY_DAW_PRESETS",false) { s["tab"]=7 s["synth_presets"]=true }
   if common.env_present("NY_DAW_STRIP") {
      def int strip=common.env_int_clamped("NY_DAW_STRIP",0,0,6)
      s["strip"]=strip s["synth_strip"]=strip
   }
}

fn _configure_insert(dict state,list options,int first,int plugin_arg,str file,bool live_instrument) bool {
   def str plugin=to_str(options.get(plugin_arg,""))
   def str plugin_id=to_str(options.get(plugin_arg+1,""))
   if plugin_id=="" || !(str.endswith(plugin,".clap") || str.endswith(plugin,".vst3")) {
      eprint("Select a CLAP or VST3 effect and its ID from --scan-plugins.")
      return false
   }
   if live_instrument {
      def str track=to_str(options.get(first+1,""))
      def int lane=str.atoi(track)-1
      if track.len!=1 || lane<0 || lane>=6 || !str.endswith(plugin,".clap") {
         eprint("Select a CLAP instrument and track 1 to 6.")
         return false
      }
      state["insert_track"]=lane
   }
   state["insert_file"]=path.normalize(path.is_abs(plugin) ? plugin : path.join(getcwd(),plugin))
   state["insert_id"]=plugin_id
   def int cursor=plugin_arg+(file=="" ? 2 : 3)
   if options.len>cursor {
      if to_str(options.get(cursor,""))!="--state" || options.len!=cursor+2 {
         eprint("Use --state FILE after the optional project with a CLAP or VST3 plug-in.")
         return false
      }
      def str saved=to_str(options.get(cursor+1,""))
      if saved=="" || !file_exists(saved) { eprint("Cannot open plug-in state "+saved) return false }
      state["insert_state"]=path.normalize(path.is_abs(saved) ? saved : path.join(getcwd(),saved))
   }
   state["message"]=(live_instrument ? "Track instrument  " : "Master insert  ")+path.basename(plugin)
   true
}

fn _options(list args) list {
   mut options=[args.get(0,"daw")]
   for i in range(_first(args),args.len) {
      def str token=to_str(args[i])
      if token!="--no-startup-sound" && !_backend_switch(token) { options=options.append(args[i]) }
   }
   options
}

fn _workspace(dict state,str command) {
   def rack=command=="--rack"
   def instrument=command=="--instrument"
   def insert=command=="--plugin" || instrument
   state["studio"]=true
   state["tab"]=(command=="--synth" || rack || insert) ? 7 : 4
   if !state.get("loaded",false) && !rack && !insert {
      state["message"]=command=="--demo" ? "Example project · Space to play, select a clip to edit." : "Select a clip to edit, or Generate to start a pattern."
   }
   state["note_workspace"]=1
   state["last_workspace"]=4
   _initial_workspace(state)
   if int(state["tab"])!=6 && int(state["tab"])!=8 { state["last_workspace"]=int(state["tab"]) }
   if instrument { _=session.select_track(state,int(state.get("insert_track",0))) }
   state["inspector_open"]=int(state["tab"])==6 || rack || insert
   if rack || insert { state["inspector_page"]=2 }
}

fn _project(list options) dict {
   def str command=to_str(options.get(1,""))
   def rack=command=="--rack"
   def instrument=command=="--instrument"
   def insert=command=="--plugin" || instrument
   def export=command=="--render" || command=="--stems"
   def int plugin_arg=instrument ? 3 : 2
   mut str file=command=="--synth" ? to_str(options.get(2,"")) : command
   if rack || export { file=to_str(options.get(3,"")) }
   if insert {
      def str item=to_str(options.get(plugin_arg+2,""))
      file=item=="--state" ? "" : item
   }
   def bool demo=command=="--demo"
   if demo { file="" }
   def state=session.create(file!="" ? file : (demo ? "Demo.nydaw" : "Untitled.nydaw"),demo)
   if file!="" && (!str.endswith(file,".nydaw") || !session.load(state,file)) {
      eprint("Cannot open project "+file)
      session.close(state)
      return {"status":1}
   }
   if rack && !session.load_rack(state,to_str(options.get(2,""))) {
      eprint(state["message"])
      session.close(state)
      return {"status":2}
   }
   if insert && !_configure_insert(state,options,1,plugin_arg,file,instrument) {
      session.close(state)
      return {"status":2}
   }
   if !export { _workspace(state,command) }
   {"status":0,"state":state}
}

fn prepare(list args) any {
   "Prepare the standalone project's interactive state without opening a window."
   def result=_project(_options(args))
   result.get("state",0)
}

fn prepare_editor(list args) any {
   "Compatibility for former editor-hosted DAW callers."
   mut options=[args.get(0,"editor")]
   for i in range(1,args.len) {
      def str token=to_str(args[i])
      if token!="--" && token!="--daw" && token!="--audio" { options=options.append(args[i]) }
   }
   prepare(options)
}

fn run(list args) int {
   "Execute a DAW command or its interactive workspace using supplied argv."
   ;; Renderer switches may precede the mode, e.g. --mock --synth.
   ;; Preserve argv[0] and the original arguments for supervised plug-in
   ;; child processes and the legacy preset window.
   mut int base=_first(args)
   while base<args.len && (_backend_switch(to_str(args[base])) || args[base]=="--no-startup-sound") { base+=1 }
   def str requested=to_str(args.get(base,""))
   if requested=="--describe-plugin" || requested=="--metadata" || requested=="--retry" { return plugins.run(args,base) }
   if requested=="--scan-plugins" { return plugins.run(args,base+1) }
   if requested=="--render-clap" { return plugins.render_mix(args,base+1) }
   if requested=="--render-clap-child" { return plugins.render_child(args,base) }
   if requested=="--sound-test" { return sound_test.run(slice(args,base+1,args.len)) }
   if requested=="--legacy-synth" || (requested=="--synth" && _legacy_synth(args,base)) || requested=="--preset" || str.startswith(requested,"--preset=") { return synth.run(args) }
   mut bool silent=false
   for i in range(_first(args),args.len) {
      if to_str(args[i])=="--no-startup-sound" { silent=true }
   }
   ;; Renderer switches and startup audio policy are not project or plug-in arguments.
   def list options=_options(args)
   def int first=1
   def str command=to_str(options.get(first,""))
   def stems=command=="--stems"
   def export=command=="--render" || stems
   if command=="--help" || command=="-h" {
      print("Nytrix Studio DAW")
      print("Usage: ny core/os/render/viewer/daw/app.ny -- [OPTIONS]")
      print("Launches the standalone DAW; no Editor window is required.")
      print("daw [song.nydaw]    or    daw --render|--stems mix.wav|.flac|.ogg [song.nydaw]")
      print("daw --demo    Open an editable six-track example without writing any files.")
      print("daw --synth [song.nydaw]    Open the Instrument workspace.")
      print("daw --legacy-synth [--preset FILE] [FRAMES]    Open the standalone keyboard instrument.")
      print("  --synth --preset FILE and --preset FILE also open the legacy preset instrument.")
      print("  NY_SYNTH_PRESET selects its Save/Load file; NY_SYNTH_MIDI controls MIDI discovery.")
      print("daw --sound-test [--no-play] [--output FILE]    Generate and play a quiet test WAV.")
      print("daw --no-startup-sound    Start silently (also NY_DAW_STARTUP_SOUND=0).")
      print("  --gl / --vk / --mock select the renderer; -v / -vv enable diagnostics.")
      print("  Ctrl +/- and Ctrl 0 change or reset the shared Studio UI zoom (NY_UI_SCALE).")
      print("NY_DAW_VIEW=arrange|session|notes|steps|tracker|instrument|envelope|motion|fx|mixer|generate|panel; NY_DAW_TRACK=1..6")
      print("NY_DAW_PANEL=sound|rack|plugins|project; NY_DAW_GRAPH=signal|modulation|routing|rack|grid")
      print("NY_DAW_NODE and NY_DAW_STRIP select the initial graph node and insert strip.")
      print("daw --scan-plugins [--retry] [--metadata] [CLAP files, VST3 bundles or directories]")
      print("  --metadata and --retry also accept the same paths directly.")
      print("daw --describe-plugin PATH")
      print("daw --plugin effect.clap|effect.vst3 PLUGIN-ID [song.nydaw] [--state FILE]")
      print("  VST3 state files use Nytrix .nyvst3state, not .vstpreset.")
      print("daw --rack rack.json [song.nydaw]")
      print("daw --instrument TRACK instrument.clap PLUGIN-ID [song.nydaw] [--state CLAP-STATE]")
      print("daw --render-clap mix.wav effect.clap PLUGIN-ID song.nydaw [--state file] [--param ID VALUE]")
      print("NY_AUDIO_BACKEND selects pipewire, jack, pulse, alsa, wasapi, winmm or coreaudio.")
      return 0
   }
   def result=_project(options)
   if int(result["status"])!=0 { return int(result["status"]) }
   def dict state=result["state"]
   if export {
      defer { session.close(state) }
      def str target=to_str(options.get(first+1,""))
      if target=="" || file_exists(target) { eprint("Choose a new WAV, FLAC or Ogg path.") return 2 }
      def written=stems ? device.write_stems(state["doc"],target) : device.write_mix(state["doc"],target)
      if !written { eprint("Could not render mix.") return 1 }
      print(stems ? "Rendered six stems for "+target : "Rendered "+target)
      return 0
   }
   ;; Use the shared preference and default without writing on startup.
   _=gui.set_theme(appearance.preferred())
   gui.set_dense(common.env_toggle("NY_DAW_DENSE",true))
   gfx.apply_backend_env()
   gfx.apply_backend_argv(1,args)
   def extent = app.app_window_extent_from_env(false, 1280, 800)
   def win = gfx.init_window(int(extent[0]), int(extent[1]), "Nytrix Studio   /   DAW", key.WINDOW_CENTER | key.WINDOW_SCALE_TO_MONITOR, true, true, 1)
   if !win { session.close(state) eprint("window init failed") return 1 }
   if auto_dump_enabled() { print("DAW capture backend="+gfx.get_active_backend_name()) }
   window.set_exit_key(win, key.KEY_NULL)
   ready("daw")
   def status=_run_window(state,win,silent)
   session.close(state)
   gfx.close_window()
   status
}

fn request_close(dict state) bool {
   "Returns true for a clean project; otherwise request an explicit quit choice."
   session.flush(state)
   if !session.changed(state) { return true }
   if !state.get("quit_prompt",false) {
      state["quit_prompt"]=true
      state["quit_notice"]=""
   }
   false
}

fn close_choice(dict state,int choice) bool {
   "Resolve a pending quit: 0 keep editing, 1 save and quit, 2 discard and quit."
   if !state.get("quit_prompt",false) || choice<0 || choice>2 { return false }
   if choice==1 && (!session.save(state) || session.changed(state)) {
      state["quit_notice"]="Save failed. Choose another path."
      return false
   }
   state["quit_prompt"]=false
   state["quit_notice"]=""
   choice>0
}

fn _guard_close(dict state,any win) bool {
   def bool already=state.get("quit_prompt",false)
   ;; Releasing a recorded note can finalize its duration and dirty the song.
   if !already { _=daw.event(state,key.EVENT_FOCUS_OUT,{}) }
   if request_close(state) { return true }
   _=window.set_should_close(win,false)
   if !already {
      if state.get("playing",false) { _=session.playback(state,engine.PAUSE) }
      gui.close_all_popups()
      gui.cancel_drag()
      gui.clear_focus(true)
      gui.suppress_mouse_clicks()
      ;; The quit prompt owns the whole surface. Hide the workspace panels
      ;; until it is resolved so custom editors cannot act on its input.
      for id in ["transport","studioNav","sequencer","instrument","library","studioStatus"] { gui.show_window(id,false) }
   }
   false
}

fn _finish_quit_prompt() {
   gui.dialog_close("dawQuit")
   gui.show_window("stockdlg:dawQuit",false)
   gui.clear_focus(true)
   gui.suppress_mouse_clicks()
}

fn _draw_quit(dict state) bool {
   if !gui.dialog_is_open("dawQuit") {
      gui.show_window("stockdlg:dawQuit",true)
      _=gui.dialog_open("dawQuit",440.0)
   }
   def str notice=state.get("quit_notice","")
   def int choice=gui.message_dialog("dawQuit","Unsaved project",
      notice!="" ? notice : "Save changes before closing the project?",
      ["Keep editing","Save & quit","Discard & quit"],440.0)
   if choice<0 {
      if !gui.dialog_is_open("dawQuit") {
         _=close_choice(state,0)
         _finish_quit_prompt()
      }
      return false
   }
   def bool approved=close_choice(state,choice)
   if !state.get("quit_prompt",false) { _finish_quit_prompt() }
   approved
}

fn _run_window(dict state, any win, bool silent) int {
   def delay = auto_dump_delay_frames(8)
   def timeout = runtime.timeout_ns(0)
   def fx = start_ui((auto_dump_enabled() ? delay + 2 : 0), 0, win.get("_mock", false),false)
   mut fps = runtime.fps_begin()
   def fonts = ["etc/assets/fonts/jetbrains.ttf", "etc/assets/fonts/maplemono.ttf"]
   mut body, small = 0, 0
   mut scale = 0.0
   mut f64 zoom=app.app_preferred_zoom()
   mut frame = 0
   mut dumped = false
   mut failures = 0
   mut bool startup_due = startup_sound_enabled(win, silent) && int(fx.get(0,0))==0
   while true {
      if gfx.window_should_close(win) && _guard_close(state,win) { break }
      if !tick_ui(fx) { break }
      if quit_key(next_ui_key(fx)) { break }
      _=window.replay_window_frame(win)
      ;; The renderer's offscreen target has a real extent even when there
      ;; is no platform framebuffer (native no-surface capture).
      def fb = gfx.framebuffer_size_f64(float(win.get("w",1280)),float(win.get("h",800)))
      mut f64 sw = fb[0], sh = fb[1]
      def dpi = app.app_dpi_scale_from_env_or_metrics(window.get_window_content_scale(win).get(0, 1.0), sh)
      mut bool closing=false
      mut e = window.check_event(win)
      while !is_nil(e) && !(is_int(e) && int(e) == 0) {
         def typ = window.event_type(e)
         def data = window.event_data(e)
         if typ==key.EVENT_QUIT {
            closing=_guard_close(state,win)
            if closing { break }
            e=window.check_event(win)
            continue
         }
         if state.get("quit_prompt",false) {
            if typ==key.EVENT_KEY_PRESSED && window.event_key_is(data,key.KEY_ESCAPE) {
               _=close_choice(state,0)
               _finish_quit_prompt()
            } elif typ!=key.EVENT_DATA_DROP && typ!=key.EVENT_DATA_DRAG { gui.feed_event(typ,data) }
            e=window.check_event(win)
            continue
         }
         if typ==key.EVENT_KEY_PRESSED && !gui.editing_text() && !gui.any_popup_open() && (int(data.get("mods",data.get("mod",0))) & key.MOD_CONTROL)!=0 {
            def next=app.app_ui_zoom_key(int(data.get("key",0)),app.app_preferred_zoom(),dpi)
            if next>0.0 {
               if next!=app.app_preferred_zoom() { _=app.app_set_ui_zoom(next) }
               zoom=next
               e = window.check_event(win)
               continue
            }
         }
         if !daw.event(state,typ,data) { gui.feed_event(typ,data) }
         e = window.check_event(win)
      }
      if closing { break }
      zoom=app.app_preferred_zoom()
      def target=app.app_effective_scale(dpi,zoom)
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
      if !gfx.begin_frame_clear(gui.theme_color("window")) {
         failures += 1
         if failures >= 180 { break }
         msleep(32)
         continue
      }
      ;; Acquisition can recreate the swapchain after the platform size was
      ;; sampled. Layout, input, projection and scissor must use the same
      ;; acquired target, not a pending window resize.
      if gfx.get_backend_type()==gfx.BACKEND_VK {
         def int actual_w=vk.get_swapchain_width(), actual_h=vk.get_swapchain_height()
         if actual_w>0 && actual_h>0 { sw=float(actual_w) sh=float(actual_h) }
      } else {
         def actual=gfx.framebuffer_size_f64(sw,sh)
         sw=actual[0] sh=actual[1]
      }
      if frame==0 && auto_dump_enabled() { print("DAW capture extent="+to_str([sw,sh])) }
      gui.prepare_input(win,sw,sh)
      def dt = gfx.get_delta_time()
      fps = runtime.fps_tick(fps, dt)
      gfx.set_ortho_2d(0.0, sw, 0.0, sh)
      gui.begin_frame(0, body, sw, sh, dt)
      mut bool approved=false
      if state.get("quit_prompt",false) {
         session.flush(state)
         approved=_draw_quit(state)
      } else { daw.draw(state,sw,sh) }
      gui.end_frame()
      auto_dump_pre_frame(dumped, frame, delay)
      if gfx.end_frame() {
         failures = 0
         if startup_due {
            startup_due=false
            if !approved && !state.get("quit_prompt",false) { _=session.startup_audio(state) }
         }
      }
      else {
         failures += 1
         if failures >= 180 { break }
         msleep(32)
      }
      frame += 1
      dumped = auto_dump_post_frame(win, dumped, frame, delay, "build/cache/fb/ui/daw.png")
      if approved || runtime.close_on_timeout(win, int(fps.get("start", 0)), timeout) { break }
      if auto_dump_enabled() && common.env_truthy("NYTRIX_AUTO_DUMP_EXIT") && window.should_close(win) { break }
   }
   if gui.dialog_is_open("dawQuit") { _finish_quit_prompt() }
   runtime.fps_finish("daw", fps)
   if failures >= 180 { eprint("DAW could not present the window.") return 1 }
   exit_status(fx)
}
