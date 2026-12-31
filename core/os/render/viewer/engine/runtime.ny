;; Shared single-window runtime for glTF viewer applications.
;; A collection of rendering paths, benchmarks, and utilities for testing, profiling, diagnostics, and tooling.
;; Replay state includes scene selection, transforms, camera/matrices, and
;; per-frame framebuffer hashes. Cross-route tests load a fixed asset, apply
;; scripted events, and compare engine state and rendered frames.
module core.os.render.viewer.engine.runtime(create, from_env, startup, maybe_run, exec_cmd, run, draw_frame, load_model, update, enter_workspace, workspace_fonts, workspace_frame, workspace_boot_status, suspend_workspace, leave_workspace, close_workspace)
use core
use core.os.render.viewer.engine.editor.preview as preview
use core.os.render.viewer.engine.editor.inspect.distance as detail
use core.os.render.viewer.engine.editor.files as file_panel
use core.os.render.viewer.engine.editor.preview.assets as asset_preview
use core.os.render.viewer.apps.files.browser.finder as asset_finder
use core.os.render.viewer.graphics.scene.identity (active_scene, bind)
use core.os.render.viewer.base.host.layers as layer_bus
use core.common as common
use core.str as str
use core.math
use core.math.float (is_nan, is_inf)
use core.os (exit, file_read, file_write, getcwd)
use core.os.args as process_args
use core.os.subprocess (run_capture)
use core.os.fs as osfs
use core.os.path as ospath
use core.os.render.viewer.base.host.app as ui_app
use core.os.render.viewer (set_font)
use core.os.render.viewer.graphics.assets.catalog as asset_catalog
use core.os.render.viewer.graphics.assets.viewer as ui_assets
use core.os.render.viewer.graphics.scene.camera as camera
use core.os.render.window.consts
use core.os.render.viewer.base.diagnostics.probe as ui_diag
use core.os.render.viewer.base.diagnostics.memguard as memguard
use core.os.render.viewer.base.diagnostics.dump as ui_dump
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.base.host.idle as ui_idle
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render as gfx
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.backend.vk.lighting.prepass as light_prepass
use core.os.render.backend.gl.inspect as gl_inspect
use core.os.render.backend.gl.lit as gl_lit
use core.os.render.backend.gl.meadow as gl_meadow
use core.os.render.backend.gl.shadow as gl_shadow
use core.os.render.backend.gl.state as gl_state
use core.os.render.backend.gl.post as gl_post
use core.os.render.backend.gl.screen as gl_screen
use core.os.render.backend.vk.compute.queues as gpu_timing
use core.os.render.backend.vk.effects.fxaa as fxaa
use core.os.render.backend.vk.effects.style as vk_style
use core.os.render.viewer.graphics.effects.style as scene_style
use core.os.render.backend.vk.effects.temporal as taa
use core.os.render.backend.vk.effects.dof as dof
use core.os.render.backend.vk.renderer as vk_frame
use core.os.render.backend.vk.state as vk_tally
use core.os.hot as hot
use core.os.render.viewer.engine.live as live
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.viewer.graphics.geometry.matrix as rmat
use core.os.render.viewer.apps.term as terminal
use core.os.render.viewer.base.host.runtime as ui_runtime
use core.os.render.viewer.base.boot as boot_view
use core.os.render.viewer.graphics.scene as scene_engine
use core.os.render.viewer.engine.ui.selection as ui_selection
use core.os.render.viewer.graphics.assets.batch as asset_batch
use core.os.render.viewer.base.host.bootstrap as ui_bootstrap
use core.os.render.viewer.engine.assets.catalog as viewer_catalog
use core.math.parse.3d.gltf.source as model_source
use core.os.render.viewer.engine.cli as viewer_cli
use core.os.render.viewer.interface.toolkit.dock as ui_editor
use core.os.render.viewer.engine.editor.chrome as demo_editor
use core.os.render.viewer.engine.editor.viewport as viewport_tools
use core.os.render.viewer.engine.editor.menus as context_menus
use core.os.render.viewer.engine.editor.inspect.passes as passes
use core.os.render.viewer.engine.ui.hierarchy as viewer_hierarchy
use core.os.render.viewer.interface.toolkit.icons as viewer_icons
use core.os.render.viewer.engine.ui.inspector as viewer_inspector
use core.os.render.viewer.interface.events.keyboard as viewer_keyboard
use core.os.render.viewer.engine.assets.loading as viewer_loading
use core.os.render.viewer.base.host.loop as ui_loop
use core.os.render.viewer.engine.ui.overlay as viewer_overlay
use core.os.render.viewer.engine.ui.panels as viewer_panels
use core.os.render.viewer.engine.shell as ui_shell
use core.os.render.viewer.engine.tools as viewer_tools
use core.os.render.window
use core.os.render.window as uiw
use core.os.render.window.input as uin

;; F1 opens the editor. The controls guide lives in the pause menu (Controls);
;; it has no hotkey, and F4 is unbound.
def int _KEY_EDITOR=uin.KEY_F1
def int _KEY_GUIDE= -1
use core.os.render.window.native as win_native
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.model as model_loader
use core.os.render.viewer.engine.world.light.env
use core.os.render.viewer.engine.ui.gizmo
use core.os.render.viewer.interface.toolkit.gizmo as world_gizmo
use core.os.render.viewer.engine.state
use core.os.render.viewer.engine.world.light.environment
use core.os.render.viewer.engine.workspace
use core.os.render.viewer.engine.shots as shots
use core.os.render.viewer.engine.editor.commands as commands
use core.os.render.viewer.graphics.geometry.snapping as grid
use core.os.render.viewer.engine.editor.timeline as timeline
use core.os.render.viewer.graphics.geometry.pose as pose
use core.os.render.viewer.engine.editor.inspect.bones as bones
use core.os.render.viewer.engine.editor.inspect.mesh as mesh_tool
use core.os.render.viewer.engine.editor.selection as mesh_selection
use core.os.render.viewer.engine.editor.placements as placement
use core.os.render.viewer.engine.editor.inspect.sourceview as codeview
use core.os.render.viewer.apps.expo as expo
use core.os.render.viewer.engine.editor.materials as materials
use core.os.render.viewer.apps.editor.daw_link as studio_audio
use core.os.render.viewer.engine.editor.inspect.visibility as part_visibility
use core.os.render.viewer.engine.editor.navigation as navigation
use core.os.render.viewer.engine.ui.performance as perf_hud
use core.os.render.viewer.engine.world.parts.physics as simulation
use core.os.render.viewer.engine.world.exhibits.suite as suite
use core.os.sound.game as game_audio
use core.os.render.viewer.engine.world.parts.surfaces as surfaces
use core.os.render.viewer.engine.game as game
use core.os.render.viewer.engine.world.parts.aperture as aperture
use core.os.render.viewer.engine.pipeline as pipeline
use core.os.render.viewer.engine.world.parts.window as gate_stand_in
use core.os.render.viewer.graphics.environment.daylight as daylight
use core.os.render.viewer.engine.world.parts.gateview as gateview
use core.os.render.viewer.engine.world.parts.portals as portals
use core.os.render.viewer.graphics.geometry.vector as av
use core.os.render.viewer.engine.world.player.pad as gamepad
use core.os.render.viewer.engine.world.car.drivepad as drivepad
use core.os.render.viewer.engine.world.player.practice as tuning
use core.os.render.viewer.engine.world.player.haptics as haptics
use core.os.render.viewer.engine.ui.keyguide as keyguide
use core.os.render.viewer.engine.world.weapons.attachments as mounts
use core.os.render.viewer.engine.ui.pausemenu as pausemenu
use core.os.render.viewer.engine.ui.options as options
use core.os.render.viewer.engine.ui.sections as sections
use core.os.render.viewer.engine.ui.environs as environs
use core.os.render.viewer.engine.ui.looks as looks
use core.os.render.viewer.engine.ui.debugviews as debugviews
use core.os.render.viewer.graphics.environment.moods as moods
use core.os.render.viewer.engine.ui.relaunch as relaunch
use core.os.render.viewer.engine.ui.keypad as keypad
use core.os.render.viewer.engine.ui.bindings as bindings
use core.os.render.viewer.engine.editor.voxel as voxel_edit
use core.os.render.viewer.engine.world.ground.foliage as procedural_foliage
use core.os.render.viewer.engine.world.ground.terrain as procedural_terrain
use core.os.render.viewer.graphics.voxel.terrain as terrain
use core.os.render.viewer.engine.world.parts.colliders as collision_view

mut dict _preferences = {}
mut bool _hosted=false
mut bool _start_walk=false
mut list _host_fonts=[]
mut dict _editor_return={}
mut dict _shots = own(dict(0))
mut int _shot = -1
mut bool _authored_lens = false
mut str _view_direction = ""
mut str _orientation_hover = ""

;; Scene focus owns free navigation until Escape or focus loss.
mut bool _viewport_fly=false
mut list _rmb_context_origin=[]
mut int _rmb_hold_ns=0
def int _RMB_LOOK_HOLD_NS=180000000

;; Primary click selects on release; drag or sustained hold flies the camera.
;; Preserve the owning button so an unrelated release cannot cancel capture.
mut int _look_button=1
mut list _lmb_look_origin=[]
mut bool _lmb_started_in_editor=false
mut list _look_absolute_pos=[]
mut int _nav_button=2
mut bool _viewport_focus_property=false
mut bool _lmb_gui_owned=false
mut int _lmb_hold_ns=0
def int _LMB_LOOK_HOLD_NS=180000000
mut list _viewport_context_request=[]
mut str _viewport_pick_method=""
mut int _requested_scene = -1
mut int _move_grid = 2
mut int _world_env_cache_valid = 0
mut int _we_scene_id = 0
mut int _we_mat_mask = 0
mut int _we_env_sensitive = 0
mut int _we_gui_env_mode = 0
mut int _we_prefs_bits = 0
mut bool _we_skybox_enabled = false
mut bool _we_gui_enabled = false
mut bool _we_gui_draw_bg = false
mut bool _we_proof_skybox = false
mut bool _we_env_disabled = false
mut bool _we_env_spec_disabled = false
mut int _we_env_id_sky = -1
mut int _we_env_id_sky_spec = -1
mut int _we_env_id_compare = -1
mut int _we_env_id_compare_spec = -1
mut int _we_env_id_compare_visible = -1
mut int _we_env_id_compare_reflect_spec = -1
mut int _we_env_id_neutral = -1
mut int _we_env_id_neutral_spec = -1
mut int _we_out_env_tex = -1
mut int _we_out_env_spec_tex = -1
mut bool _we_out_draw_bg = false
mut int _we_out_scene_mat_mask = 0
mut int _angle_grid = 2
mut int _scale_grid = 2
mut bool _start_pose = false
mut dict _nav_drag = {}
mut f64 _orbit_gain = 0.24
mut f64 _pan_gain = 1.0
mut f64 _orbit_radius = 4.0
mut bool _orbit_radius_dirty = false
mut bool _inspector_editing = false
mut f64 _shot_roll = 0.0
mut f64 _shot_near = 0.1
mut f64 _shot_far = 1000.0
mut f64 _projection_far = 1000.0
mut any _app_win = nil

;; Native mouse enter/leave events are independent of keyboard focus. A
;; pointer that left the window must not be recaptured by the bare viewer.
mut bool _pointer_inside = true
mut bool _focus_look_suspended = false

;; Gameplay owns a right-button gesture from an accepted press to its
;; release. A held editor drag may never turn into aim on a mode change.
mut bool _aim_held=false
mut bool _move_q = false
mut bool _move_e = false
mut str _ui_update_stage = ""

fn _render_set_next_frame_load_color(any enabled) bool { gfx.set_next_frame_load_color(enabled) }

fn _render_set_frame_time_sec(any seconds) bool { gfx.set_frame_time_sec(seconds) }

fn _render_set_skybox_view(any yaw, any pitch, any fov) bool { gfx.set_skybox_view(yaw, pitch, fov) }

fn _render_begin_frame() bool { gfx.begin_frame() }

fn _render_end_frame() bool { gfx.end_frame() }
mut bool _atmosphere=false
mut any _sky_lunar_frame=0
mut any _hud_vp_buf=0

fn _supports_atmosphere() bool {
   gfx.get_backend_type()==gfx.BACKEND_VK || (gfx.get_active_backend()==gfx.BACKEND_GL && !gl_state._soft_enabled())
}

fn _render_draw_skybox(any tex_id) bool {
   if int(tex_id)!= -2 || !gfx.meadow_supported() { return gfx.draw_skybox(int(tex_id)) }
   if !is_list(_sky_lunar_frame) { _sky_lunar_frame=rmat.mat4_identity() }
   mut list frame=_sky_lunar_frame
   frame[2]= -1.0
   frame[17]= -1.0
   if is_dict(active_scene) && show_scene &&
   !APP_WIRE && (game.backdrop_ready(active_scene) || active_scene.get("draw_ground",false)) {
      ;; The optional eye depth shares the exact meadow wave clock.
      def world=_source_to_world()
      def f64 scale=high(0.000001,float(world[2]))
      def f64 vx=M_V[14],vy=M_V[15],vz=M_V[16]
      def f64 x=-(float(M_V[2])*vx+float(M_V[3])*vy+float(M_V[4])*vz)
      def f64 y=-(float(M_V[6])*vx+float(M_V[7])*vy+float(M_V[8])*vz)
      def f64 z=-(float(M_V[10])*vx+float(M_V[11])*vy+float(M_V[12])*vz)
      def list sky=game.sky_frame((x-float(world[14]))/scale,(y-float(world[15]))/scale,(z-float(world[16]))/scale)
      if sky.len>0 {
         environs.fallen(sky)
         frame=sky
         ;; Clouds are placed in view metres, as the land's shader sees them.
         if float(sky[4])>0.5 { sky[6]=float(sky[6])+float(world[14])/scale sky[8]=float(sky[8])+float(world[16])/scale }
      }
   }
   ;; All procedural skies share the lunar material; other scenes stay dry.
   frame[3]=float(lunar_albedo_texture())
   gfx.set_model_matrix(frame)
   def bool drawn=gfx.draw_skybox(int(tex_id))
   gfx.set_model_matrix(M_ID)
   drawn
}

fn _render_vertex_offset() int { gfx.renderer_vertex_offset() }

fn _render_reset_overlay_state() bool { gfx.reset_overlay_state() }
def STARTUP_ONE_ARG_CMDS = own(["load", "timeout", "skybox", "anim", "gizmo"])
mut str _gui_pending_model_load_name = ""
mut bool _gui_pending_unload_scene = false
mut int _gui_last_asset_load_press_seq = 0
mut bool _gui_asset_load_wait_mouse_up = false
mut bool _cli_scripted_scene_load = false
mut bool _scene_load_finalizing = false
mut _scene_load_async_t0 = 0
mut int _gui_material_selected_idx = -1
mut int _gui_material_selected_part_idx = -1

fn create(any config) dict {
   "Create a single-window viewer with host-supplied defaults."
   ensure_matrices()
   {"config": config}
}

fn _ui_font() {
   return res_font_ui ? res_font_ui : res_font
}

fn _ui_title_font() {
   return res_font_title ? res_font_title : _ui_font()
}

;; ProFontWindows, compact and technical, for loading status text. Loaded
;; on first use and kept; the title font stands in when the file is missing.
mut int _display_font= -1

fn _ui_display_font() {
   if _display_font<0 {
      def int size=int(ui_runtime.default_font_size("ui", 20.0 * _font_scale, "TITLE_FONT_SIZE")+0.5)
      _display_font=int(ui_assets.editor_font(size,["etc/assets/fonts/profont.ttf"],size<13 ? FONT_FILTER_LINEAR : FONT_FILTER_NEAREST))
      if _display_font<=0 { _display_font=0 }
   }
   _display_font>0 ? _display_font : _ui_title_font()
}

;; ProFontWindows at 34 px for the frame rate in the stats card.
mut int _figure_font= -1

fn _ui_figure_font() {
   if _figure_font<0 {
      def int size=int(34.0*_font_scale+0.5)
      _figure_font=int(ui_assets.editor_font(size,["etc/assets/fonts/profont.ttf"],FONT_FILTER_LINEAR))
      if _figure_font<=0 { _figure_font=0 }
   }
   _figure_font>0 ? _figure_font : _ui_display_font()
}

;; ProFontWindows body face for the loading card's stage and asset rows.
mut int _loading_font= -1

fn _ui_loading_font() {
   if _loading_font<0 {
      def int size=int(ui_runtime.default_font_size("ui", 16.0 * _font_scale, "UI_FONT_SIZE")+0.5)
      _loading_font=int(ui_assets.editor_font(size,["etc/assets/fonts/profont.ttf"],size<13 ? FONT_FILTER_LINEAR : FONT_FILTER_NEAREST))
      if _loading_font<=0 { _loading_font=0 }
   }
   _loading_font>0 ? _loading_font : _ui_font()
}

fn _ui_small_font() {
   return res_font_small ? res_font_small : _ui_font()
}

fn _ui_auto_dpi_scale() f64 {
   def density = uiw.get_window_content_scale(_app_win)
   ui_app.app_dpi_scale_from_env_or_metrics(float(density.get(0, 1.0)), _win_h)
}

fn _sync_display_scale() {
   ;; Monitor moves and hotplug can change density without a scale event.
   ;; The next frame refreshes fonts and retires the superseded handles.
   def dpi = _ui_auto_dpi_scale()
   if _gui_dpi_scale > 0.0 && abs(dpi - _gui_dpi_scale) < 0.001 { return }
   _gui_move_display(dpi)
   _invalidate_chrome_frame(2)
}

fn _dbg_ui(any msg) bool {
   if _ui_debug_enabled == 1 {
      ui_runtime.dbg("ui", to_str(msg))
   }
   true
}

fn _default_look() {
   "Play starts with the game look (sun cascades, AO, bloom) on a discrete or
   virtual or integrated GPU, and plain on a CPU
   rasterizer. NY_GAME_LOOK=1 forces it on, NY_GAME_LOOK=0 off."
   def str forced=str.lower(to_str(ui_profile.env_lower_cached("NY_GAME_LOOK")))
   if forced=="0" || forced=="off" || forced=="false" { return }
   def int kind=int(renderer_frame_stats().get("device_type",0))
   def bool force=forced=="1" || forced=="on" || forced=="true"
   if force || kind==1 || kind==2 || kind==3 || gfx.get_active_backend()==gfx.BACKEND_GL || os()=="web" { lighting.game_look() }
   if ui_profile.env_truthy_cached("NY_LOOK_TRACE") { print("[look] device_type="+to_str(kind)+" forced="+forced+" shadows="+to_str(lighting.shadows)+" mode="+to_str(lighting.shadow_mode)) }
}

fn _ui_apply_cli_options() bool {
   ui_profile.apply_verbose_argv()
   def cli_args = viewer_cli.argv_list()
   def opts = viewer_cli.parse_options(cli_args)
   if bool(opts.get("verbose", false)) { ui_profile.apply_verbose_argv() }
   if bool(opts.get("surfaced_headless", false)) {
      ui_profile.force_surfaced_headless()
   } elif bool(opts.get("headless", false)) {
      ui_profile.force_headless(bool(opts.get("nosurface", true)), bool(opts.get("bench", false)), bool(opts.get("sim", false)))
   }
   if bool(opts.get("frame_hash_requested", false)) {
      ui_profile.force_frame_hash_lock()
   }
   if bool(opts.get("profile", false)) {
      ui_profile.profile_dump_force(true)
   }
   if bool(opts.get("render_introspect", false)) {
      ui_profile.enable_render_introspect()
   }
   if bool(opts.get("profile_frame_trace", false)) || bool(opts.get("frame_trace", false)) {
      ui_profile.set_bool("NY_UI_PROFILE_TRACE", true)
   }
   if bool(opts.get("render_trace", false)) {
      ui_profile.set_bool("NY_GFX_FRAME_TRACE", true)
   }
   if bool(opts.get("frame_print_every", false)) {
      ui_profile.force_frame_print_every(1)
   }
   def profile_dir = to_str(opts.get("profile_dir", ""))
   if profile_dir.len > 0 {
      ui_profile.profile_dump_set_path(ospath.join(profile_dir, "nytrix_ui_profile.oasset.jsonl"))
   }
   _cli_dump_requested = bool(opts.get("dump_requested", false))
   _cli_dump_all_requested = bool(opts.get("dump_all", false))
   _cli_dump_missing_requested = bool(opts.get("dump_missing", false))
   _cli_dump_dir = to_str(opts.get("dump_dir", ""))
   _cli_batch_models_raw = to_str(opts.get("batch_models_raw", ""))
   _cli_dump_delay_frames = int(opts.get("dump_delay_frames", -1))
   _cli_timeout_sec = float(opts.get("timeout_sec", -1.0))
   _requested_scene = int(opts.get("scene_index", -1))
   _start_pose = bool(opts.get("pose_editor",false))
   _cli_post_load_cmds = opts.get("post_load_cmds", [])
   for command in _preferences.get("after_load",[]) { _cli_post_load_cmds = _cli_post_load_cmds.append(command) }
   _cli_gui_layout = to_str(opts.get("gui_layout", ""))
   _cli_gui_shot = to_str(opts.get("gui_shot", ""))
   _cli_render_backend = to_str(opts.get("render_backend", ""))
   lighting.studio(bool(opts.get("studio", false)))
   if !bool(opts.get("studio", false)) { _default_look() }
   if opts.contains("sun_diameter") {
      _=lighting.set_sun_diameter(float(opts.get("sun_diameter")))
      _=lighting.set_surface(lighting.display,lighting.tone,lighting.exposure,true,lighting.contact,lighting.bloom)
   }
   lighting.set_overcast(bool(opts.get("overcast", false)))
   if !lighting.set_view(to_str(opts.get("shading", "lit"))) { print("[viewer] Invalid shading mode") }
   if _cli_gui_layout.len > 0 { _gui_layout_preset_name = _cli_gui_layout }
   if _cli_gui_shot.len > 0 {
      _gui_probe_mode = 1
      _gui_shot_name = _cli_gui_shot
      _gui_visible = true
   }
   def dump_path = to_str(opts.get("dump_path", ""))
   if dump_path.len > 0 { _auto_dump_path = dump_path }
   true
}

;; core
fn from_env() dict {
   "Build the demo UI config from current CLI and environment state."
   mut dict cfg = dict(8)
   cfg["headless"] = ui_profile.headless_enabled()
   cfg["headless_gui"] = ui_profile.headless_gui_enabled()
   cfg["headless_sim"] = ui_profile.headless_sim_enabled()
   cfg["bench"] = ui_profile.ui_bench_enabled()
   cfg["nosurface"] = ui_profile.nosurface_enabled()
   cfg["gui_probe"] = _gui_probe_mode_enabled()
   cfg["drawer"]=ui_profile.env_int_cached("NY_UI_DRAWER",0,0,2)
   cfg["dump_path"] = _auto_dump_path
   cfg
}

fn _gui_refresh_frame_metrics() {
   mut int interval = ui_profile.env_int_cached("NY_UI_GUI_STATS_INTERVAL", 18, 1, 240)
   if _gui_probe_mode_enabled() || _gui_dump_suite_active_now() {
      interval = 1
   }
   elif _gui_show_inspector { interval = min(interval, 12) }
   if ui_profile.trace_enabled() {
      interval = int(min(interval, 4))
   }
   if ui_profile.parity_lock_stats_enabled() {
      fps = 0
      _gui_frame_stats_refresh_frame = total_frames
      _gui_frame_stats_cache = {
         "draws": 0, "dynamic_draws": 0, "static_draws": 0, "indexed_draws": 0,
         "flushes": 0, "pipeline_binds": 0, "descriptor_binds": 0, "submitted_vertices": 0
      }
      _gui_scene_parts_cache = 0
      _gui_renderer_hotspot_cache = "steady"
      return
   }
   if _gui_frame_stats_refresh_frame >= 0 && (total_frames - _gui_frame_stats_refresh_frame) < interval {
      return
   }
   _gui_frame_stats_refresh_frame = total_frames
   _gui_frame_stats_cache = renderer_frame_stats()
   _gui_scene_parts_cache = asset_catalog.scene_part_count(active_scene)
   _gui_renderer_hotspot_cache = str.strip(to_str(ui_app.app_renderer_hotspot_label(_gui_frame_stats_cache)))
   if _gui_renderer_hotspot_cache.len == 0 || _gui_renderer_hotspot_cache == "<nil>" { _gui_renderer_hotspot_cache = "steady" }
}

fn _batch_dump_terminal_log(msg) {
   if asset_batch.terminal_log_enabled(_batch_dump_enabled(), ui_profile.batch_fast_env_enabled()) {
      terminal.log(msg)
   }
}

mut int _anim_update_frame_guard = -1
mut int _anim_last_tick_ns = 0

fn _anim_update_guard_reset() bool {
   _anim_update_frame_guard = -1
   _anim_last_tick_ns = 0
   true
}

fn _anim_runtime_dt(any dt) f64 {
   ;; Use the frame-loop dt as the animation clock.  Wall-clock fallback was
   ;; useful for no-surface probes, but in the interactive viewer it could be
   ;; updated only around input/present bursts and make smooth LINEAR clips
   ;; look like integer/keyframe stepping.
   def now_ns = ticks()
   mut frame_dt = float(dt)
   if is_nan(frame_dt) || is_inf(frame_dt) || frame_dt <= 0.0 {
      if _anim_last_tick_ns > 0 {
         frame_dt = float(now_ns - _anim_last_tick_ns) / 1000000000.0
      }
   }
   _anim_last_tick_ns = now_ns
   if is_nan(frame_dt) || is_inf(frame_dt) || frame_dt <= 0.0 { frame_dt = 0.0166667 }
   if frame_dt > 0.05 { frame_dt = 0.0166667 }
   if frame_dt < 0.000001 { frame_dt = 0.000001 }
   frame_dt
}

fn _prime_dump_anim_pose() {
   if !ui_profile.dump_pose_enabled(_auto_dump_enabled, _cli_dump_requested, _batch_dump_enabled(), _gui_dump_suite_active, _gui_probe_mode_enabled()) || !is_dict(active_scene) || !_anim_enabled || _anim_duration <= 0.0001 {
      return false
   }
   def pose_frac = asset_batch.dump_anim_pose_fraction(0.5)
   mut pose_time = 0.0
   if pose_frac > 0.0 {
      pose_time = _anim_duration * pose_frac
   }
   if is_nan(pose_time) || is_inf(pose_time) || pose_time < 0.0 || pose_time > _anim_duration {
      pose_time = _anim_duration * pose_frac
   }
   _anim_time = float(pose_time)
   ;; A deterministic still capture normally freezes at the selected pose.
   ;; The full offscreen performance audit opts into live animation so the
   ;; measured frames include node animation, skinning, and morph evaluation.
   def batch_animate = _batch_dump_enabled() && ui_profile.env_truthy_cached("NY_UI_BATCH_ANIMATE")
   _anim_speed = batch_animate ? 1.0 : 0.0
   def _discard_anim_guard_pose = _anim_update_guard_reset()
   active_scene["anim_idx"] = _anim_idx
   active_scene["anim_time"] = _anim_time
   active_scene["anim_duration"] = _anim_duration
   active_scene["anim_time_override"] = true
   active_scene["anim_playing"] = true
   active_scene["static_pose_gpu_ready"] = false
   active_scene["parts_model_baked"] = false
   active_scene["gpu_model_baked"] = false
   active_scene = scene_engine.apply_gltf_animation(active_scene, _anim_idx, _anim_time)
   if ui_profile.env_truthy_cached("NY_UI_DUMP_POSE_TRACE") {
      print("[pose] clip",_anim_idx,"time",_anim_time,"duration",_anim_duration)
      for part in active_scene.get("parts",[]) {
         if part.get("animated_color_override",false) || !part.get("visible",true) {
            print("[pose] node",part.get("node_idx",-1),"material",part.get("mat_idx",-1),
               "visible",part.get("visible",true),"rgba",part.get("base_color_u32",0))
         }
      }
   }
   scene_engine.scene_fast_reset(active_scene)
   _static_world_color_reuse_reset()
   _dbg_ui("[ui] dump anim pose: t=" + f"{_anim_time:.3f}" + "/" + f"{_anim_duration:.3f}")
   true
}

fn _freeze_dump_deform_pose() {
   if !ui_profile.dump_pose_enabled(_auto_dump_enabled, _cli_dump_requested, _batch_dump_enabled(), _gui_dump_suite_active, _gui_probe_mode_enabled()) || !is_dict(active_scene) {
      return false
   }
   ;; Preserve the animation and skin/morph pipeline for measured batch frames.
   ;; Static screenshot suites retain the deterministic frozen-pose behavior.
   if _batch_dump_enabled() && ui_profile.env_truthy_cached("NY_UI_BATCH_ANIMATE") && _anim_enabled && _anim_count > 0 {
      return false
   }
   def skin_count = int(active_scene.get("skin_count", 0))
   def morph_count = int(active_scene.get("morph_target_count", 0))
   if skin_count <= 0 && morph_count <= 0 {
      return false
   }
   _anim_enabled = false
   _anim_speed = 0.0
   _anim_count = 0
   active_scene["anim_count"] = 0
   active_scene["skin_count"] = 0
   active_scene["morph_target_count"] = 0
   active_scene["anim_playing"] = false
   active_scene["anim_time"] = _anim_time
   active_scene["anim_time_override"] = true
   active_scene["static_pose_gpu_ready"] = false
   active_scene["gpu_parts"] = []
   active_scene["gpu_parts_slab"] = 0
   active_scene["gpu_parts_count"] = 0
   active_scene["gpu_draw_state"] = [
      0, 0, 0, 0, 1, 0,
      active_scene.get("scene_lights_slab", 0),
      int(active_scene.get("scene_lights_count", 0)),
      (active_scene.get("has_optical", false) ? 1 : 0)
   ]
   active_scene["gpu_model_baked"] = false
   active_scene["parts_model_baked"] = false
   active_scene["fit_applied"] = false
   true
}

fn _stop_model_prefetch() {
   if _model_prefetch_thread {
      thread_join(_model_prefetch_thread)
      _model_prefetch_thread = 0
   }
   _model_prefetch_name = ""
}

fn _model_prefetch_worker() {
   ;; Thread entry points read module state only: a closure that captures a
   ;; function local faults on the worker thread once the spawning frame is gone.
   ui_assets.prefetch_gltf_asset(_model_prefetch_name)
}

fn _schedule_model_prefetch(idx) {
   def names = _refresh_model_catalog()
   if !is_list(names) || idx < 0 || idx >= names.len {
      return false
   }
   def name = to_str(names.get(idx, ""))
   if name.len == 0 {
      return false
   }
   if _model_prefetch_thread && _model_prefetch_name == name {
      return true
   }
   _stop_model_prefetch()
   _model_prefetch_name = name
   _model_prefetch_thread = int(thread_spawn(_model_prefetch_worker))
   if _model_prefetch_thread<=0 { _model_prefetch_thread=0 _model_prefetch_name="" }
   _model_prefetch_thread>0
}

fn _scene_load_async_mutex() {
   if !_scene_load_async_mu {
      _scene_load_async_mu = mutex_new()
   }
   _scene_load_async_mu
}

fn _scene_load_async_active() {
   _scene_load_async_thread>0 && is_dict(_scene_load_async_job)
}

fn _scene_load_async_status() {
   if !_scene_load_async_active() {
      return [false, false]
   }
   def mu = _scene_load_async_mutex()
   if mu {
      mutex_lock(mu)
   }
   def done = bool(_scene_load_async_job.get("done", false))
   def ok = bool(_scene_load_async_job.get("ok", false))
   if mu {
      mutex_unlock(mu)
   }
   [done, ok]
}

fn _scene_load_async_clear() {
   def mu = _scene_load_async_mutex()
   if mu {
      mutex_lock(mu)
   }
   _scene_load_async_job = nil
   _scene_load_async_spec = ""
   _scene_load_async_path = ""
   _scene_load_async_display = ""
   if mu {
      mutex_unlock(mu)
   }
   _sync_cursor_state("scene load clear")
}

fn _scene_select_active_loaded(str reason="scene loaded") bool {
   _scene_selection_bounds_cache_clear()
   _selection_overlay_clear_rects()
   if !is_dict(active_scene) || !show_scene {
      _scene_selected = false
      _scene_selection_rect = false
      _sync_cursor_state(reason)
      return false
   }
   if !_scene_editor_tools_enabled() {
      _scene_selected = false
      _scene_selection_rect = false
      _sync_cursor_state(reason)
      return false
   }
   ;; An imported scene is not a user selection. Leave the studio view
   ;; clean until a mesh is picked or the user explicitly selects the root.
   ;; Retain the legacy selection lifecycle for parity/replay probes.
   if _gui_show_editor && !ui_profile.replay_enabled() && !_proof_dump_active() && !_gui_probe_mode_enabled() {
      _scene_selection_rect=false
      _scene_selected=false
      _scene_edit_redraw(3)
      _sync_cursor_state(reason)
      return true
   }
   _scene_selection_rect = true
   _scene_selected = true
   _scene_selection_bounds_cache_update()
   _scene_edit_redraw(3)
   _sync_cursor_state(reason)
   true
}

mut bool _trace_scene_presentation=false
mut str _live_scene_key=""

fn _live_key() str {
   ;; Only while live reload can swap code: the key walks the generator's
   ;; sources, which a shipped binary has no use for.
   if !live.enabled() || !hot.active() || !is_dict(active_scene) { return "" }
   def str spec=to_str(active_scene.get("procedural_spec",""))
   if procedural_terrain.is_terrain(spec) { return live.generator_key("terrain") }
   if procedural_foliage.is_foliage(spec) { return live.generator_key("foliage") }
   game.is_scene(spec) ? game.scene_key(spec,gfx.meadow_supported()) : ""
}

fn _live_scene_reload() {
   ;; After a code swap: rebuild a game scene whose generator changed, in
   ;; place. The camera, and in play the player body, stay where they were.
   if !live.enabled() || _live_scene_key.len==0 || !is_dict(active_scene) || _scene_load_async_active() { return }
   def str key=_live_key()
   if key.len==0 || key==_live_scene_key { return }
   def str spec=to_str(active_scene.get("procedural_spec",""))
   def dict phys=is_dict(active_scene.get("physics",0)) ? active_scene["physics"] : {}
   def bool playing=bool(active_scene.get("play_view",false)) && bool(phys.get("walk",false))
   def dict player=phys.get("player",{})
   def list cam=camthreed.clone()
   def int t0=ticks()
   _start_walk=false
   if !_load_scene_runtime_sync(spec,false,false) {
      terminal.log("Live rebuild failed for "+spec)
      return
   }
   mut int i=0
   while i<cam.len && i<camthreed.len {
      camthreed[i]=cam[i]
      i+=1
   }
   _sync_cam_state_from_camthreed()
   if playing {
      _enter_play()
      if player.contains("x") {
         active_scene["physics"]["player"]=player
         active_scene["physics"]["spawn_yaw"]=[float(player.get("yaw",0.0)),2]
      }
   }
   _static_world_redraw(3)
   terminal.log("Live · "+spec+" rebuilt in "+to_str(int(float(ticks()-t0)/1e6))+" ms")
}

mut int _engine_gc_opt = -1

fn _engine_gc_enabled() bool {
   if _engine_gc_opt >= 0 { return _engine_gc_opt == 1 }
   if common.env_falsey("NY_RENDER_GC") || common.env_falsey("NYTRIX_HEAP_COLLECT") {
      _engine_gc_opt = 0
      return false
   }
   def str tr = common.env_trim("NYTRIX_HEAP_COLLECT_TRACE")
   if common.env_truthy("NY_RENDER_GC") || common.env_truthy("NYTRIX_HEAP_COLLECT") || common.env_truthy("NYTRIX_GC") || (tr.len > 0 && tr != "0") {
      _engine_gc_opt = 1
      return true
   }
   _engine_gc_opt = 0
   false
}

fn _enter_play(str arrival="") {
   ;; Bind the player and start the game in the loaded scene.
   active_scene["play_view"]=true
   active_scene["practice"]=true
   active_scene["draw_ground"]=game.info(to_str(active_scene.get("procedural_spec",""))).get("draw_ground",false)
   ;; Snapshot the exhibits before binding the independent player.
   def int entry=ticks()
   _=game.traversal(to_str(active_scene.get("procedural_spec","")))
   game.start()
   def int armed=ticks()
   game_audio.prepare_steps()
   def int heard=ticks()
   _=simulation.command(active_scene,"play")
   active_scene["physics"]["museum_live"]=true
   ;; Walk constrains the camera immediately, creating the player even on
   ;; a zero-delta frame. Install the gate pose before that first spawn.
   if arrival!="" {
      active_scene["physics"]["arrive"]=arrival
   }
   ;; The Starting camera option: first person, or behind the player.
   _pause_load_once()
   _physics_command(tuning.third_person ? "follow" : "walk")
   def int walking=ticks()
   ;; Finish reclaiming the temporary importer graphs during
   ;; loading, before the player takes control of the camera.
   ;; Required: without it the background collector never catches
   ;; up and RSS reached 4.5 GB in two minutes (the F3 "4.2 GB").
   ;; Mode 3 starts that full collection in the background, so the
   ;; ~0.6 s of marking runs beside the first frames instead of
   ;; holding the loading card (NY_ENTRY_GC_FG=1: the old stop).
   if _engine_gc_enabled() && __heap_collect(17)+__heap_collect(18)>33554432 {
      _=__heap_collect(ui_profile.env_truthy_cached("NY_ENTRY_GC_FG") ? 2 : 3)
   }
   print("[scene:stage] entry weapons_ms",float(armed-entry)/1e6,"sound_ms",float(heard-armed)/1e6,
      "world_ms",float(walking-heard)/1e6,"collect_ms",float(ticks()-walking)/1e6)
   _focus_look_suspended=false
   _cursor_lock_enabled=true
   _sync_cursor_state("museum entry")
}

fn _travel_rss_mb() int {
   mut str text=""
   match file_read("/proc/self/status") {
      ok(data) -> { text=to_str(data) }
      err(_) -> { return -1 }
   }
   def int at=str.find(text,"VmRSS:")
   if at<0 { return -1 }
   def int end=str.find(text[at:text.len],"kB")
   if end<0 { return -1 }
   int(str.atoi(str.strip(text[at+6:at+end])))/1024
}

;; Retain the Lab while visiting a streamed world. No scene is loaded
;; until selected in the pause menu.
mut any _peer=0

;; A temporary destination borrows the active peer slot until the return trip.
mut any _parked_peer=0
mut list _windows=[]
mut list _portal_veils=[0,0,0]

;; When a veil was last drawn, and when the view behind it began to show.
mut int _portal_veiled=0
mut int _portal_opened=0

fn _release_peer(bool shutdown=false) {
   ;; Direct starts have no resident peer, but still own streamed collision tiles.
   def bool playing=is_dict(active_scene) && game.is_scene(to_str(active_scene.get("procedural_spec","")))
   if shutdown || playing || is_dict(_peer) || _windows.len>0 || _portal_veils[0] || _portal_veils[1] || _portal_veils[2] {
      gfx.renderer_wait_idle()
      ;; The streaming hook unlinks tiles from the resident world's BVH.
      ;; Both roots must still exist while it runs.
      game.release_play()
      if is_dict(_parked_peer) { _=scene_engine.unload_scene(_parked_peer) _parked_peer=0 }
      if is_dict(_peer) { _=scene_engine.unload_scene(_peer) _peer=0 }
      for win in _windows { if win.len>0 { free(win[2]) } }
      _windows=[]
      for k in range(3) { if _portal_veils[k] { free(_portal_veils[k]) } }
      _portal_veils=[0,0,0]
      if gfx.get_active_backend()==gfx.BACKEND_VK { vk_frame.portal_release() }
   }
}

fn _portal_backdrop_ready(any dest) bool {
   if !is_dict(dest) || !game.backdrop_ready(dest) { return true }
   if !dest.get("portal_tree_table_checked",false) { return false }
   gfx.vk_available() ? vk_frame.meadow_ready() : gl_meadow.warm_ready()
}

fn _warm_portal_backdrop_step(any dest) bool {
   if !is_dict(dest) || !game.backdrop_ready(dest) { return true }
   ;; The pipelines can already be warm from another world. Schedule the
   ;; tree table independently, before the first aperture capture, and
   ;; keep the procedural fallback available on devices without a slot.
   if !dest.get("portal_tree_table_checked",false) {
      _=game.backdrop_prepare()
      dest["portal_tree_table_checked"]=true
      return _portal_backdrop_ready(dest)
   }
   if _portal_backdrop_ready(dest) { return true }
   def int st=gfx.vk_available() ? vk_frame.warm_meadow_step() : gl_meadow.warm_step()
   st>0
}

fn _square_gates() bool { bool(game.info(to_str(active_scene.get("procedural_spec",""))).get("square_gate",false)) }

fn _portal_veil(str spec,f64 fade) ptr {
   "The moving surface of a gate whose world is not shown yet, `fade` of it dissolved."
   def int kind=bool(game.info(spec).get("backdrop",false)) ? 0 : 1
   def int idx=_square_gates() ? 2 : kind
   if !_portal_veils[idx] { _portal_veils[idx]=gateview.create(kind,idx==2) }
   def ptr veil=_portal_veils[idx]
   if veil { gateview.animate(veil,float((ticks()/1000000)%4096000)*0.001,fade) }
   veil
}

fn _mat4_nearly_eq(list a,list b) bool {
   if a.len!=18 || b.len!=18 { return false }
   for k in range(2,18) {
      if abs(float(a[k])-float(b[k]))>=0.0001 { return false }
   }
   true
}

;; Both imports contain the local avatar. Hide just the dormant copy,
;; preserving authored visibility and all other animated skins.
fn _resident_avatar(dict scene,bool live) {
   def parts=scene["parts"]
   if !scene.contains("resident_avatar") {
      def nodes=scene["gltf_data"]["gltf"]["nodes"]
      mut list avatar=[]
      for i in range(parts.len) {
         def part=parts[i]
         def int id=int(part.get("node_idx",-1))
         if id>=0 && id<nodes.len && nodes[id].get("extras",{}).get("playerSkin",false) {
            avatar=avatar.append([i,part.get("visible",true)])
         }
      }
      scene["resident_avatar"]=avatar
   }
   for slot in scene["resident_avatar"] { parts[slot[0]]["visible"]=live && slot[1] }
}

fn _warm_peer(str requested) {
   def str here=to_str(active_scene.get("procedural_spec",""))
   if is_dict(_peer) || !game.is_scene(here) { return }
   def str spec=requested
   if spec=="" || spec==here || !game.is_scene(spec) { return }
   def ready=game.prepare(spec,gfx.meadow_supported())
   def str file=to_str(ready.get("path",""))
   if file!="" {
      def dest=scene_engine.load_scene_path(file,game.title(spec),camthreed.clone(),rmat.mat4_identity(),rmat.mat4_identity(),rmat.mat4_identity())
      if is_dict(dest) {
         dest["procedural_spec"]=spec dest["play_view"]=true dest["practice"]=true
         dest["draw_ground"]=game.info(spec).get("draw_ground",false)
         _=game.traversal(spec)
         _=simulation.command(dest,"play")
         if is_dict(dest.get("physics",0)) {
            dest["physics"]["museum_live"]=true
            _=simulation.command(dest,"walk")
            simulation.constrain(dest,{"yaw":0.0,"pitch":0.0},0.0,1.7,0.0,0.0)
            if dest["physics"].contains("drill") { dest["physics"]["drill"]["held"]= -1 }
         }
         if dest.get("physics",{}).get("player",{}).contains("x") { _peer=dest _resident_avatar(dest,false) }
         else { _=scene_engine.unload_scene(dest) }
      } elif model_source.is_memory(file) { _=model_source.forget_memory(file) }
   }
   _=game.traversal(here)
   if !is_dict(_peer) {
      def str message="Could not load "+game.title(spec)+" ("+to_str(ready.get("error","invalid player or scene"))+")"
      terminal.log(message)
      if common.env_truthy("NY_PORTAL_TRACE") { print("[portal]",message) }
   }
   if common.env_truthy("NY_PORTAL_TRACE") { print("[portal] resident",spec,is_dict(_peer),"rss_mb",_travel_rss_mb()) }
}

fn _poll_travel() bool {
   if !is_dict(active_scene) || _scene_load_async_active() { return false }
   def phys=active_scene.get("physics",0)
   if !is_dict(phys) { return false }
   if !is_dict(phys.get("travel",0)) { return false }
   def dict req=phys["travel"]
   def str spec=to_str(req.get("spec",""))
   def parts=to_str(req.get("arrive","")).split(",")
   if parts.len!=4 || !game.is_scene(spec) { _=phys.remove("travel") return false }
   if !is_dict(_peer) || _peer.get("procedural_spec","")!=spec {
      ;; A world still being let go: ask again next frame, do not forget it.
      if is_dict(_parked_peer) { return false }
      ;; Building a world holds up this thread for seconds and the last
      ;; picture stays. Let the menu go first and the loading card be seen.
      if pausemenu.is_open() || pausemenu.fading() { _=_invalidate_chrome_frame(2) return false }
      def int seen=int(req.get("seen",0))+1
      req["seen"]=seen
      if seen<4 { _=_invalidate_chrome_frame(2) return false }
   }
   _=phys.remove("travel")
   def int t0=ticks()
   if !is_dict(_peer) || _peer.get("procedural_spec","")!=spec {
      _=gfx.track_transient_load()
      _parked_peer=_peer _peer=0
      _warm_peer(spec)
      if !is_dict(_peer) {
         _peer=_parked_peer _parked_peer=0
         return false
      }
   }
   def dict target=_peer["physics"],b=target["player"],old=phys["player"]
   for key in ["shoulder","wings"] { if phys.contains(key) { _=dict_set(target,key,phys.get(key,0)) } }
   for key in ["aim","phase","stride","crouch","prone","lens","ground","fly","fly_w"] {
      if old.contains(key) { _=dict_set(b,key,old.get(key,0)) }
   }
   ;; The hold, hands and sway go on as they were. All of these are measured
   ;; from the weapon or the view, never from the ground of one world.
   for key in ["contacts","fingers","tracked","support_fit","armed","tool","slot","service","lower","holster","guard","dash","slide",
      "trigger_poses","trigger_pressure","trigger_plane","support_plane","first_person","eye_pose","one_pose","arm_clear","head_eye"] {
      if old.contains(key) { _=dict_set(b,key,old.get(key,0)) } elif b.contains(key) { _=b.remove(key) }
   }
   b["hand_swap"]=false b["hand_off"]=[]
   def p=req.get("position",[to_str(parts[0]).atof(),to_str(parts[1]).atof(),to_str(parts[2]).atof()])
   def velocity=req.get("velocity",[0.0,0.0,0.0])
   b["x"]=p[0] b["y"]=p[1] b["z"]=p[2]
   b["vx"]=velocity[0] b["vy"]=velocity[1] b["vz"]=velocity[2]
   b["yaw"]=req.get("yaw",to_str(parts[3]).atof()) b["pitch"]=req.get("pitch",0.0)
   b["feet"]=float(b["yaw"])+float(old["feet"])-float(old["yaw"])
   for key in ["spawn_yaw","spawn_pitch","travel"] { if target.contains(key) { _=target.remove(key) } }
   if target.contains("binding") { target["binding"]["reset_contacts"]=true }
   if phys.contains("drill") && target.contains("drill") {
      def src=phys["drill"],dst=target["drill"]
      for key in ["held","fit","draw","tuck","lag_yaw","lag_pitch","lag_yaw_v","lag_pitch_v",
         "step_side","step_side_v","step_up","step_up_v","carry_dash","carry_dash_v",
         "hot","carry_hot","carry_hot_v","blade_bob","blade_bob_v","air_weight","land_ease","vy_ease","ready","wait","view_pitch","pickup","travel"] { if src.contains(key) { _=dict_set(dst,key,src.get(key,0)) } }
      aperture.handoff(src,dst,float(b["yaw"])-float(old["yaw"]))
      for i in range(min(src["tools"].len,dst["tools"].len)) {
         dst["tools"][i]["bare"]=src["tools"][i].get("bare",false)
         for key in ["owned","rounds","profile","hold","seated","anatomy"] { if src["tools"][i].contains(key) { _=dict_set(dst["tools"][i],key,src["tools"][i].get(key,0)) } }
      }
   }
   ;; Rotate the held pose with the new spawn heading.
   def f64 turned=float(b["yaw"])-float(old["yaw"])
   if target.contains("drill") && phys.get("drill",{}).contains("view_yaw") {
      target["drill"]["view_yaw"]=float(phys["drill"]["view_yaw"])+turned*0.017453292519943295
   }
   if target.contains("binding") && phys.get("binding",{}).contains("mass") {
      def mass=phys["binding"]["mass"].clone()
      def f64 r=turned*0.017453292519943295,mx=float(mass["vx"]),mz=float(mass["vz"])
      mass["vx"]=mx*cos(r)-mz*sin(r) mass["vz"]=mx*sin(r)+mz*cos(r)
      mass["feet"]=float(mass["feet"])+turned
      if mass.contains("view_yaw") { mass["view_yaw"]=float(mass["view_yaw"])+turned }
      target["binding"]["mass"]=mass
   }
   ;; The weapon travels with the body: none stays behind in the hands of the
   ;; dormant copy.
   if phys.contains("drill") { phys["drill"]["held"]= -1 }
   def previous=active_scene
   active_scene=_peer _peer=previous
   _resident_avatar(previous,false) _resident_avatar(active_scene,true)
   def str leaving=to_str(previous.get("procedural_spec",""))
   if game.info(leaving).get("lazy",false) {
      gfx.renderer_wait_idle()
      game.release_destination(leaving)
      _=scene_engine.unload_scene(previous)
      _peer=_parked_peer _parked_peer=0
   }
   _=game.traversal(spec)
   def world=_source_to_world()
   for k in range(2,18) { M_SP[k]=world[k] }
   _loaded_scene_name=game.title(spec)
   _live_scene_key=_live_key()
   _init_scene_cameras(active_scene)
   _sync_anim_state_from_scene(active_scene)
   def pose={"yaw":b["yaw"],"pitch":b["pitch"]}
   simulation.constrain(active_scene,pose,_cam_px,_cam_py,_cam_pz,0.0)
   _commit_fit_camera_state(pose.get("cam_x",_cam_px),pose.get("cam_y",_cam_py),pose.get("cam_z",_cam_pz),pose["yaw"],pose["pitch"],_cam_fov)
   _publish_physics_pose()
   if taa.requested() { taa.invalidate() }
   _static_world_redraw(3)
   if common.env_truthy("NY_PORTAL_TRACE") {
      print("[portal] arrived",spec,"ms",float(ticks()-t0)/1e6,"rss_mb",_travel_rss_mb(),"shared_mb",int(__heap_collect(25))/1024,
         "young_mb",int(__heap_collect(17))/1048576,"old_mb",int(__heap_collect(18))/1048576,"cycles",int(__heap_collect(10)))
   }
   true
}

fn _scene_runtime_finish_loaded(new_scene, old_scene, old_name, auto_frame=true) {
   if !is_dict(new_scene) {
      return false
   }
   if is_dict(old_scene) {
      _release_peer()
      scene_engine.unload_scene(old_scene, old_name)
   }
   materials.close()
   active_scene = new_scene
   _trace_scene_presentation=common.env_truthy("NY_SCENE_STAGE_TRACE")
   _init_scene_cameras(active_scene)
   _loaded_scene_name = to_str(active_scene.get("scene_name", _loaded_scene_name))
   _gui_material_selected_idx = -1
   _gui_material_selected_part_idx = -1
   if _loaded_scene_name.len == 0 {
      _loaded_scene_name = "Scene"
   }
   show_scene = true
   _invalidate_chrome_frame(4)
   _sync_cam_state_from_camthreed()
   _sync_anim_state_from_scene(active_scene)
   _apply_batch_scene_clear_color(_loaded_scene_name)
   _prime_dump_anim_pose()
   ;; Never walk external asset trees on the first frame. Cycling and
   ;; explicit catalog actions enumerate them lazily and resync by name.
   _gui_model_selected_name=_loaded_scene_name
   _model_index=viewer_catalog.model_index(_model_names,_loaded_scene_name)
   _release_scene_loading_input("scene loaded")
   ;; Consume a held asset-activation click through release, not ten rendered frames.
   gui.suppress_mouse_clicks(1, true)
   ;; Preserve a scene's nominated bookmark on both hosted and CLI loads.
   ;; Refitting to the full extent of the horizon can dwarf the island.
   def int initial=int(_shots.get("initial",-1))
   if _trace_scene_presentation {
      print("[scene:stage] cameras",_shots.get("views",[]).len,"initial",initial,"auto",auto_frame)
   }
   if initial>=0 && (auto_frame || game.is_scene(active_scene.get("procedural_spec",""))) {
      _=_select_shot(initial,false)
   } elif auto_frame {
      _cmd_autofit(false)
   }
   _scene_select_active_loaded("scene loaded")
   _live_scene_key=_live_key()
   if _start_walk {
      _start_walk=false
      def str entry_spec=active_scene.get("procedural_spec","")
      def list entry_names=game.info(entry_spec).get("entries",[])
      if entry_names.len>0 {
         def names=_shots.get("names",[])
         for i in range(names.len) {
            if entry_names.contains(names[i]) {
               _=_select_shot(i,false)
               _=_leave_saved_view()
               _authored_lens=false
               _=_commit_fit_camera_state(_cam_px,_cam_py,_cam_pz,_h_yaw,0.0,68.0)
               _enter_play()
               break
            }
         }
      }
   }
   ;; Click-to-ready time, so load latency can be read from the console.
   if _scene_load_async_t0 > 0 {
      terminal.log(_loaded_scene_name + " loaded in " + str.to_fixed(float(ticks() - _scene_load_async_t0) / 1000000.0, 1) + " ms")
      _scene_load_async_t0 = 0
   } else {
      terminal.log(_loaded_scene_name + " loaded")
   }
   if ui_profile.env_truthy_cached("NY_UI_ADJACENT_PREFETCH") {
      _schedule_adjacent_prefetch_from_current(1)
   }
   true
}

;; Load status shown in the catalog panel: "" (idle), "loading", or "error".
mut str _scene_load_status = ""
mut str _scene_load_status_name = ""
mut str _scene_load_status_detail = ""

fn _gui_draw_load_status() bool {
   ;; A slow load (over 300 ms) or a failed one is shown here, not only in the
   ;; console. The error stays until the next load starts or succeeds.
   if _scene_load_status == "loading" {
      if _gui_show_editor && _gui_dock_ready { return false }
      def ms = _scene_load_async_t0 > 0 ? float(ticks() - _scene_load_async_t0) / 1000000.0 : 0.0
      if ms < 300.0 { return false }
      def message="Loading " + _scene_load_status_name + " (" + str.to_fixed(ms / 1000.0, 1) + " s)"
      gui.text_colored(message,"text_dim")
      gui.tooltip(message)
      return true
   }
   if _scene_load_status == "error" {
      gui.layout_row([0.0,24.0*gui.scale()],2.0*gui.scale())
      def message="Could not load " + _scene_load_status_name
      gui.text_colored(message,"danger")
      gui.tooltip(message + ": " + _scene_load_status_detail)
      if gui.icon_button("load_error_dismiss",viewer_icons.icon_sprite("close"),"",24.0*gui.scale(),22.0*gui.scale(),false,nil,"Dismiss load error") {
         _set_scene_load_status("","")
      }
      gui.tooltip("Dismiss load error")
      if _scene_load_status_detail.len>0 {
         gui.text_colored(_scene_load_status_detail,"text_dim")
         gui.tooltip(_scene_load_status_detail)
      }
      return true
   }
   false
}

fn _set_scene_load_status(str kind, any name, any detail="") bool {
   _scene_load_status = kind
   _scene_load_status_name = to_str(name)
   _scene_load_status_detail = to_str(detail)
   true
}

fn _resolve_gltf_path_or_log(want) {
   def gltf_path = ui_assets.resolve_gltf_asset_path(want)
   if gltf_path.len == 0 {
      terminal.log("ERROR: glTF asset not found: " + want)
      _set_scene_load_status("error", want, "The asset file was not found")
   }
   gltf_path
}

fn _finish_scene_load_path(gltf_path,want,auto_frame=true,any prepared=0) {
   ;; Keep the old scene live until the replacement owns a valid GPU upload.
   def generated=game.is_scene(want)
   def title=generated ? game.title(want) : ""
   _reset_camera_fov_for_load()
   def chosen_scene = _requested_scene
   _requested_scene = -1
   def new_scene = scene_engine.load_scene_path(gltf_path,title,camthreed,M_SP,M_PT,M_PS,chosen_scene,prepared)
   if generated && !is_dict(new_scene) { _=model_source.forget_memory(gltf_path) }
   if !is_dict(new_scene) {
      terminal.log("Load failed: " + want)
      _set_scene_load_status("error", want, "The file could not be parsed or uploaded")
      return false
   }
   _set_scene_load_status("", "")
   if generated { _=dict_set(new_scene,"procedural_spec",want) }
   _scene_runtime_finish_loaded(new_scene,active_scene,_loaded_scene_name,auto_frame)
}

fn _load_scene_runtime_sync(spec, auto_frame=true, show_loading=true) {
   def want = str.strip(to_str(spec))
   if want.len == 0 {
      return false
   }
   if game.is_scene(want) {
      if _scene_load_async_active() { return false }
      def str title=game.title(want)
      _set_scene_load_status("loading",title,"Generating native scene")
      if show_loading && !is_dict(active_scene) {
         _release_scene_loading_input("museum generation")
         _present_loading_frame("Generating scene",title)
      }
      def dict ready=game.prepare(want,gfx.meadow_supported())
      if ready.contains("error") {
         def str message=to_str(ready.get("error","Generation failed"))
         terminal.log(title+": "+message)
         _set_scene_load_status("error",title,message)
         return false
      }
      return _finish_scene_load_path(ready.get("path",""),want,auto_frame)
   }
   if procedural_foliage.is_foliage(want) {
      def seed = procedural_foliage.seed_from_name(want)
      if seed < 0 { terminal.log("Invalid foliage seed: 0..4294967295") return false }
      def scene = procedural_foliage.create_scene(seed)
      if !is_dict(scene) || !is_list(scene.get("parts",0)) { return false }
      if auto_frame { _reset_camera_fov_for_load() }
      elif is_dict(active_scene) && active_scene.get("procedural_kind","")==scene.get("procedural_kind","") {
         commands.copy_transform(active_scene,scene)
      }
      _set_scene_load_status("", "")
      return _scene_runtime_finish_loaded(scene, active_scene, _loaded_scene_name, auto_frame)
   }
   if procedural_terrain.is_terrain(want) {
      def seed = procedural_terrain.seed_from_name(want)
      if seed < 0 { terminal.log("Invalid terrain seed: 0..4294967295") return false }
      def scene = procedural_terrain.create_scene(seed,true,procedural_terrain.style_from_name(want))
      if !is_dict(scene) || !is_list(scene.get("parts",0)) { return false }
      if auto_frame { _reset_camera_fov_for_load() }
      elif is_dict(active_scene) && active_scene.get("procedural_kind","")==scene.get("procedural_kind","") {
         scene["terrain_detail"]=active_scene.get("terrain_detail","auto")
         commands.copy_transform(active_scene,scene)
      }
      _set_scene_load_status("", "")
      return _scene_runtime_finish_loaded(scene, active_scene, _loaded_scene_name, auto_frame)
   }
   if to_str(str.lower(want)) == "list" {
      def names = ui_assets.list_gltf_asset_names()
      if names.len == 0 {
         terminal.log("No glTF folders found in " + asset_catalog.format_name_list(ui_assets.gltf_asset_roots()))
      }
      else { terminal.log("glTF folders: " + scene_engine.format_name_list(names)) }
      return true
   }
   def gltf_path = _resolve_gltf_path_or_log(want)
   if gltf_path.len == 0 {
      return false
   }
   if show_loading && !is_dict(active_scene) {
      _release_scene_loading_input("scene load sync")
      _present_loading_frame("Preparing asset",want)
   }
   _finish_scene_load_path(gltf_path, want, auto_frame)
}

fn _scene_load_async_worker() {
   "Background half of a scene load: parse and prepare the glTF, then publish the result."
   def generated=game.is_scene(_scene_load_async_spec)
   def t=ticks()
   def ready=generated ? game.prepare(_scene_load_async_spec,gfx.meadow_supported()) : {"path":_scene_load_async_path}
   def file=to_str(ready.get("path",""))
   def built=ticks()
   def data=file!="" ? model_loader.load_model_file(file) : 0
   def ok=is_dict(data) && !data.contains("error")
   if common.env_truthy("NY_SCENE_STAGE_TRACE") {
      print("[scene:stage] worker",_scene_load_async_spec,"generate_ms",float(built-t)/1e6,"parse_ms",float(ticks()-built)/1e6,file=="" ? to_str(ready.get("error","")) : "")
   }
   def mu = _scene_load_async_mutex()
   if mu {
      mutex_lock(mu)
   }
   if is_dict(_scene_load_async_job) {
      _scene_load_async_job["path"]=file
      _scene_load_async_job["prepared"]=data
      _scene_load_async_job["error"]=ready.get("error","The file could not be read or parsed")
      _scene_load_async_job["ok"] = ok ? true : false
      _scene_load_async_job["done"] = true
   }
   if mu {
      mutex_unlock(mu)
   }
}

fn _load_scene_runtime_async(spec, auto_frame=true) {
   def want = str.strip(to_str(spec))
   if want.len == 0 {
      return false
   }
   if to_str(str.lower(want)) == "list" {
      return _load_scene_runtime_sync(want, auto_frame, false)
   }
   if _scene_load_async_active() {
      terminal.log("Load already in progress: " + _scene_load_async_spec)
      return false
   }
   def gltf_path = game.is_scene(want) ? want : _resolve_gltf_path_or_log(want)
   if gltf_path.len == 0 {
      return false
   }
   _app_release_pointer_ownership("scene load start")
   mut job = dict(8)
   job["done"] = false
   job["ok"] = false
   _scene_load_async_job = own(job)
   _scene_load_async_spec = want
   _scene_load_async_path = gltf_path
   _scene_load_async_display = game.is_scene(want) ? game.title(want) : want
   _scene_load_async_job["auto_frame"]=bool(auto_frame)
   ;; Create the mutex before the worker exists so both sides share one.
   def _discard_async_mu = _scene_load_async_mutex()
   _scene_load_async_thread = int(thread_spawn(_scene_load_async_worker))
   if _scene_load_async_thread<=0 {
      _scene_load_async_thread=0
      _scene_load_async_clear()
      return _load_scene_runtime_sync(want, auto_frame, false)
   }
   if !is_dict(active_scene) {
      show_scene = false
   }
   _sync_cursor_state("scene load async")
   _scene_load_async_t0 = ticks()
   terminal.log("Loading in background: " + want)
   _set_scene_load_status("loading",_scene_load_async_display,game.is_scene(want) ? "Building geometry" : "Parsing model")
   false
}

fn _poll_scene_load_async() {
   if !_scene_load_async_active() {
      return false
   }
   def st = _scene_load_async_status()
   if !bool(st.get(0, false)) {
      return false
   }
   thread_join(_scene_load_async_thread)
   _scene_load_async_thread = 0
   def ok = bool(st.get(1, false))
   def want = _scene_load_async_spec
   def gltf_path = _scene_load_async_job.get("path","")
   def prepared = _scene_load_async_job.get("prepared")
   def message = _scene_load_async_job.get("error","")
   def auto_frame = bool(_scene_load_async_job.get("auto_frame",true))
   _scene_load_finalizing = true
   _app_release_pointer_ownership("scene finalization")
   _scene_load_async_clear()
   if !ok {
      terminal.log("Background load failed: " + want)
      if model_source.is_memory(gltf_path) { _=model_source.forget_memory(gltf_path) }
      _set_scene_load_status("error",want,message)
      if _startup_post_load_pending {
         _startup_post_load_pending = false
         _apply_initial_render_requests()
      }
      _scene_load_finalizing = false
      _scene_load_async_t0=0
      _sync_cursor_state("scene load failed")
      return false
   }
   terminal.log("Finalizing: " + want)
   _set_scene_load_status("finalizing",want)
   ;; Present the same editor/viewport layout during the final GPU stage.
   ;; Never replace the visible scene with a separate fullscreen splash.
   if !_active_scene_valid() && !ui_profile.headless_enabled() && _did_first_frame && _render_phase>=0.0 {
      _invalidate_chrome_frame(2)
      _=render_thread_obj()
   }
   def loaded_ok = _finish_scene_load_path(gltf_path,want,auto_frame,prepared)
   if _startup_post_load_pending {
      _startup_post_load_pending = false
      if loaded_ok {
         _startup_exec_post_load_cmds()
      }
      _apply_initial_render_requests()
   }
   ;; The normal next render presents the new scene; no separate flash of a loading card.
   _scene_load_finalizing = false
   if !loaded_ok { _scene_load_async_t0=0 }
   _sync_cursor_state("scene load finished")
   loaded_ok
}

fn _schedule_adjacent_prefetch_from_current(dir=1) {
   def names = _refresh_model_catalog()
   if !is_list(names) || names.len == 0 {
      return false
   }
   mut idx = _sync_model_index_from_loaded()
   if idx < 0 {
      return false
   }
   mut next_idx = idx + dir
   while next_idx < 0 {
      next_idx += names.len
   }
   while next_idx >= names.len {
      next_idx -= names.len
   }
   _schedule_model_prefetch(next_idx)
}

fn _schedule_batch_prefetch_next() {
   if !ui_profile.batch_prefetch_enabled() {
      return false
   }
   if !_batch_dump_enabled() {
      return false
   }
   def next_idx = _batch_dump_index + 1
   if next_idx < 0 || next_idx >= _batch_dump_models.len {
      return false
   }
   def name = to_str(_batch_dump_models.get(next_idx, ""))
   def spec = to_str(_batch_dump_model_specs.get(next_idx, name))
   if spec.len == 0 {
      return false
   }
   if _model_prefetch_thread && _model_prefetch_name == spec {
      return true
   }
   _stop_model_prefetch()
   _model_prefetch_name = spec
   _model_prefetch_thread = int(thread_spawn(_model_prefetch_worker))
   if _model_prefetch_thread<=0 { _model_prefetch_thread=0 _model_prefetch_name="" }
   _model_prefetch_thread>0
}

fn _sync_model_index_from_loaded() {
   if _loaded_scene_name.len > 0 { _gui_model_selected_name = _loaded_scene_name }
   _model_index = viewer_catalog.model_index(_refresh_model_catalog(), _loaded_scene_name)
   _model_index
}

fn _load_scene_runtime(spec, auto_frame=true) {
   def want = str.strip(to_str(spec))
   if want.len == 0 {
      return false
   }
   ;; A seed URI is an in-memory procedural asset, not a filesystem path and
   ;; does not need the glTF async prefetch worker.
   if procedural_foliage.is_foliage(want) || procedural_terrain.is_terrain(want) { return _load_scene_runtime_sync(want,auto_frame,false) }
   if !_batch_dump_enabled() && !ui_profile.headless_enabled() && (_hosted || !_auto_dump_enabled) {
      return _load_scene_runtime_async(want, auto_frame)
   }
   return _load_scene_runtime_sync(want, auto_frame, true)
}

fn _cycle_loaded_model(dir) {
   def names = _refresh_model_catalog()
   if !is_list(names) || names.len == 0 {
      terminal.log("No glTF models found")
      return false
   }
   def count = names.len
   mut idx = _sync_model_index_from_loaded()
   if idx < 0 {
      idx = 0
   }
   mut next_idx = idx + dir
   while next_idx < 0 {
      next_idx += count
   }
   while next_idx >= count {
      next_idx -= count
   }
   def name = to_str(names.get(next_idx, ""))
   if name.len == 0 {
      return false
   }
   if _load_scene_runtime(name, true) {
      _model_index = next_idx
      terminal.log("Model: " + _loaded_scene_name + " (" + to_str(next_idx + 1) + "/" + to_str(count) + ")")
      return true
   }
   false
}

fn _gui_open_default_editor() {
   _gui_visible = true
   def _discard_warm = _warm_gui_editor_resources()
   if ui_profile.env_toggle_cached("NY_UI_SAFE_EDITOR_OVERLAY", false) {
      _gui_shell_show(false, false, false, false, false, false, false, false)
      _gui_workspace_mode = 0
      _gui_sanitize_workspace_state()
      return
   }
   _gui_shell_show(true, false, false, false, true, false, false, false)
   _gui_workspace_mode = 1
   _gui_editor_tab = 0
   _gui_inspector_tab = 0
   _gui_center_tab = 0
   _gui_side_tab = 0
   _gui_browser_tab = 1
   _gui_sanitize_workspace_state()
   if is_dict(active_scene) && show_scene {
      _set_active_scene_model_matrix()
      _scene_select_active_loaded("editor open")
   }
   ui_shell.hide_tools(["profiler", "node_graph", "workspace_grid", "asset_browser", "widget_probe", "widget_gallery"])
   ui_editor.show_tool("editor_main", true)
   ui_editor.show_tool("inspector", true)
   gui.focus_window("editor_main")
   _gui_layout_dirty = true
   _gui_layout_warm_frames = 4
   _invalidate_chrome_frame(4)
}

fn _gui_dump_path() {
   def shot = _gui_shot_env()
   if shot.len > 0 {
      return ui_dump.path_named("ui_gui_" + shot + ".png", _cli_dump_dir)
   }
   ui_dump.path_named("ui_gui_" + ui_dump.safe_name(_gui_layout_preset_env()) + "_" + to_str(int(ticks())) + ".png", _cli_dump_dir)
}

fn _snapshot_ok(path) {
   def out_path = to_str(path)
   def dir = ospath.dirname(out_path)
   if dir.len > 0 && dir != "." && !osfs.is_dir(dir) {
      def res = run_capture(["mkdir", "-p", dir], [], nil, false)
      if !bool(res.get("ok", false)) && !osfs.is_dir(dir) { return false }
   }
   gfx.snapshot(out_path) && osfs.is_file(out_path)
}

fn _gui_take_snapshot() {
   def path = _gui_dump_path()
   _gui_last_dump_path = path
   if _snapshot_ok(path) {
      terminal.log("GUI dump: " + path)
      return true
   }
   terminal.log("ERROR: GUI dump failed: " + path)
   false
}

fn _hotkey_frame_dump() {
   def path = ui_dump.path_named("frame_dump_" + to_str(int(ticks())) + ".png", _cli_dump_dir)
   _gui_last_dump_path = path
   if _snapshot_ok(path) {
      ui_profile.print_text("[ui:hotkey] F5 frame_dump path=" + path)
      terminal.log("Frame dump: " + path)
      return true
   }
   ui_profile.print_text("[ui:hotkey] F5 frame_dump failed path=" + path)
   terminal.log("ERROR: frame dump failed: " + path)
   false
}

mut int _ui_pass_revision=0

fn _static_world_redraw(any frames=2) bool {
   _ui_pass_revision+=1
   ui_idle.invalidate()
   _static_world_redraw_frames = max(_static_world_redraw_frames, int(frames))
   true
}

fn _static_world_color_reuse_reset() bool {
   _ui_pass_revision+=1
   ui_idle.invalidate()
   _static_world_color_reuse_frames = 0
   _static_world_color_reuse_w = 0
   _static_world_color_reuse_h = 0
   true
}

fn _drop_history() {
   ;; Play edits the scene on most frames; its history is held to the colors
   ;; around each pixel and survives that.
   if taa.requested() && !_range_visible() { taa.invalidate() }
}

fn _scene_edit_redraw(any frames=3) bool {
   _drop_history()
   _render_set_next_frame_load_color(false)
   _static_world_color_reuse_reset()
   if is_dict(active_scene) {
      scene_engine.scene_fast_reset(active_scene)
   }
   _static_world_redraw(frames)
   true
}

fn _scene_transform_redraw(any frames=2) bool {
   _drop_history()
   ;; Transform-only changes should not rebuild/reupload static scene GPU data.
   ;; Dragging the gizmo changes the model matrix, not the mesh/material buffers.
   ;; The old path called scene_fast_reset() on every mouse move, which made F1
   ;; gizmo drags hitch/jitter badly on VK/GL.
   _render_set_next_frame_load_color(false)
   _static_world_color_reuse_reset()
   _static_world_redraw(frames)
   true
}

mut int _visibility_observed_scene=0
mut int _visibility_observed_revision=0

fn _visibility_locked() bool {
   is_dict(active_scene) && part_visibility.hidden_count(active_scene)>0
}

fn _visibility_reject(str tool) bool {
   if !_visibility_locked() { return false }
   terminal.log(tool+": show all parts before using this tool.")
   true
}

fn _visibility_sync_representation_guard() {
   ;; A voxel edit owns user-created geometry. Do not silently destroy
   ;; that session when someone clicks an outliner eye.
   if is_dict(active_scene) {
      def blocked=voxel_edit.active()
      if bool(active_scene.get("editor_visibility_blocked",false))!=blocked {
         active_scene["editor_visibility_blocked"]=blocked
      }
   }
}

fn _visibility_discard_alternates() {
   ;; These representations own whole-scene geometry or baked lighting.
   ;; Their old resources must not be used to draw the newly hidden scene.
   if preview.is_live() || preview.wants_update() || preview.snapshot_ready() { preview.release() }
   if detail.enabled() { detail.release() }
   if voxel_edit.active() { voxel_edit.release() }
}

fn _observe_part_visibility() bool {
   def has_scene=is_dict(active_scene)
   if !has_scene && _visibility_observed_scene==0 && _visibility_observed_revision==0 { return false }
   def scene_id=has_scene ? to_int(active_scene) : 0
   def revision=has_scene ? part_visibility.revision(active_scene) : 0
   if scene_id==_visibility_observed_scene && revision==_visibility_observed_revision { return false }
   def changed=scene_id==_visibility_observed_scene || revision>0
   _visibility_observed_scene=scene_id
   _visibility_observed_revision=revision
   if !changed { return false }
   ;; Cancel cached previews even on restore: a previously captured subset
   ;; must never be reused as though it were the full scene.
   preview.release()
   detail.release()
   if voxel_edit.active() { voxel_edit.release() }
   detail.bind_irradiance(M_ID,false)
   if _visibility_locked() {
      if is_dict(active_scene) { mesh_tool.finish(mesh_tool.session(active_scene),true) }
      _anim_enabled=false
      if is_dict(active_scene) { active_scene["anim_playing"]=false }
   }
   _scene_selection_bounds_cache_clear()
   _selection_overlay_clear_rects()
   _viewport_pick_method=""
   if _scene_drag_active { _scene_drag_end() }
   passes.reset_frame()
   _scene_edit_redraw(3)
   true
}

fn _ui_view_input_active() bool {
   _move_w || _move_a || _move_s || _move_d || _move_space || _move_shift ||
   _move_ctrl || _move_q || _move_e || _rmb_look_active || _lmb_look_origin.len==2 || _rmb_context_origin.len==2 || _middle_mouse_active || _scene_drag_active || skip_mouse_frames > 0 ||
   ui_app.app_absf(_mouse_dx_acc) > 0.001 || ui_app.app_absf(_mouse_dy_acc) > 0.001 ||
   ui_app.app_absf(_spdx) > 0.001 || ui_app.app_absf(_spdy) > 0.001 || ui_app.app_absf(_spd_z) > 0.001 ||
   ui_app.app_absf(_vx) > 0.001 || ui_app.app_absf(_vy) > 0.001 || ui_app.app_absf(_vz) > 0.001 ||
   ui_app.app_absf(_rmb_dx_smooth) > 0.0001 || ui_app.app_absf(_rmb_dy_smooth) > 0.0001 ||
   _cam_fov_target > 0.0
}

fn _scene_aa_active() bool {
   fxaa.enabled() || (taa.requested() && fxaa.supported())
}

fn _ui_static_world_fast_enabled() bool {
   if _overlay_open() || _practice() || APP_STATS || !ui_profile.static_world_fast_configured() { return false }
   if _visibility_locked() || light_prepass.requested() || _scene_aa_active() || lighting.active() { return false }
   if preview.is_live() || detail.enabled() || simulation.playing(active_scene) { return false }
   !(is_dict(active_scene) && postfx.scene_peel_requested(active_scene))
}

fn _scene_static_pose_gpu_ready() bool {
   if !is_dict(active_scene) { return false }
   bool(active_scene.get("static_pose_gpu_ready", false)) &&
   !bool(active_scene.get("anim_playing", _anim_enabled)) &&
   to_int(active_scene.get("gpu_parts_slab", 0)) != 0 &&
   int(active_scene.get("gpu_parts_count", 0)) > 0
}

fn _scene_deform_idle_ready() bool {
   if !is_dict(active_scene) { return false }
   def has_deform =
   int(active_scene.get("anim_count", 0)) > 0 ||
   int(active_scene.get("skin_count", 0)) > 0 ||
   int(active_scene.get("morph_target_count", 0)) > 0
   has_deform && !_anim_enabled && !bool(active_scene.get("anim_playing", false))
}

fn _scene_deform_blocks_static() bool {
   if !is_dict(active_scene) { return false }
   if !_anim_enabled && !bool(active_scene.get("anim_playing", false)) && !bool(active_scene.get("anim_time_override", false)) {
      return false
   }
   def has_deform =
   int(active_scene.get("anim_count", 0)) > 0 ||
   int(active_scene.get("skin_count", 0)) > 0 ||
   int(active_scene.get("morph_target_count", 0)) > 0
   has_deform
}

fn _ui_static_update_clean() bool {
   if _ui_static_has_dirty_projection_or_input() { return false }
   if _ui_static_has_active_terminal_gui_or_async_load() { return false }
   if _ui_static_has_active_batch_or_pending_dump() { return false }
   if _ui_static_has_pending_auto_dump() { return false }
   if _ui_static_has_active_animation() { return false }
   if _ui_static_has_unready_animation() { return false }
   if _ui_static_has_deform_blocking_static() { return false }
   true
}

fn _ui_static_has_dirty_projection_or_input() bool {
   _proj_dirty || _lens_revision!=pipeline.revision() || pipeline.active("projection") || _ui_view_input_active()
}

fn _ui_static_has_active_terminal_gui_or_async_load() bool {
   _term_open || _gui_enabled_now() || _scene_load_async_active() || _scene_load_finalizing
}

fn _ui_static_has_active_batch_or_pending_dump() bool {
   _batch_dump_enabled() || _gui_dump_suite_active || _pending_auto_dump
}

fn _ui_static_has_pending_auto_dump() bool {
   _auto_dump_enabled == 1 && !_auto_dump_done
}

fn _ui_static_has_active_animation() bool {
   _anim_enabled
}

fn _ui_static_has_unready_animation() bool {
   _anim_count > 0 && !_scene_static_pose_gpu_ready() && !_scene_deform_idle_ready()
}

fn _ui_static_has_deform_blocking_static() bool {
   _scene_deform_blocks_static()
}

fn _anim_frame_trace_enabled() bool {
   ui_profile.anim_frame_trace_enabled()
}

fn _static_world_present_reuse_allowed(any load_color=false) bool {
   !_visibility_locked() && !pipeline.active("opaque") && !pipeline.active("portal") &&
   !pipeline.active("before_post") && !pipeline.active("after_post") && bool(load_color) &&
   _static_world_color_reuse_frames > 0 &&
   _static_world_color_reuse_w == int(_win_w) &&
   _static_world_color_reuse_h == int(_win_h)
}

fn _static_world_color_reuse_enabled() bool {
   def int override_mode = ui_profile.static_world_color_reuse_override()
   if override_mode >= 0 { return override_mode == 1 }
   _batch_dump_enabled() || _gui_dump_suite_active || _proof_dump_active() ||
   _auto_dump_enabled == 1 || ui_profile.ui_bench_enabled()
}

mut int _static_world_load_color_resume_cap = -1

fn _static_world_color_reuse_allowed(bool static_checked=false) bool {
   if _workspace_boot_time>=0.0 { return false }
   if _static_world_redraw_frames > 0 || _static_world_color_reuse_frames <= 0 { return false }
   if _static_world_color_reuse_w != int(_win_w) || _static_world_color_reuse_h != int(_win_h) { return false }
   if _visibility_locked() { return false }
   if passes.active() || passes.selector_open() { return false }
   if !_static_world_color_reuse_enabled() { return false }
   if _static_world_load_color_resume_cap < 0 {
      _static_world_load_color_resume_cap = gfx.backend_capabilities().get("load_color_resume", false) ? 1 : 0
   }
   if _static_world_load_color_resume_cap == 0 { return false }
   if !static_checked {
      if !_ui_static_world_fast_enabled() { return false }
      if !_ui_static_update_clean() { return false }
   }
   true
}

fn _static_world_color_reuse_note(any load_color=false) bool {
   if _static_world_redraw_frames > 0 { _static_world_redraw_frames -= 1 }
   if bool(load_color) {
      _static_world_color_reuse_frames += 1
   } else {
      _static_world_color_reuse_frames = 1
      _static_world_color_reuse_w = int(_win_w)
      _static_world_color_reuse_h = int(_win_h)
   }
   true
}

fn _clear_mouse_look_state() bool {
   _mouse_dx_acc = 0.0
   _mouse_dy_acc = 0.0
   _rmb_dx_smooth = 0.0
   _rmb_dy_smooth = 0.0
   _mouse_look_last_event_ns = 0
   _mouse_look_last_frame = -1
   _mouse_look_last_source = ""
   _look_absolute_pos=[]
   true
}

fn _clear_camera_input_state() bool {
   _aim_held=false
   if is_dict(active_scene) { _block_mine_input(active_scene.get("physics",0)) }
   _move_w = false
   _move_a = false
   _move_s = false
   _move_d = false
   _move_space = false
   _move_shift = false
   _move_ctrl = false
   _move_q = false
   _move_e = false
   _spdx = 0.0
   _spdy = 0.0
   _spd_z = 0.0
   _vx = 0.0
   _vy = 0.0
   _vz = 0.0
   _camera_sim_dt_smooth = 0.0
   _clear_mouse_look_state()
   true
}

fn _ui_move_input_active() bool {
   _move_w || _move_a || _move_s || _move_d || _move_space || _move_shift ||
   _move_ctrl || _move_q || _move_e || ui_app.app_absf(_vx) > 0.001 || ui_app.app_absf(_vy) > 0.001 ||
   ui_app.app_absf(_vz) > 0.001 || ui_app.app_absf(_spdx) > 0.001 ||
   ui_app.app_absf(_spdy) > 0.001 || ui_app.app_absf(_spd_z) > 0.001
}

fn _scene_loading_input_guard_active() bool {
   _scene_load_finalizing || _startup_post_load_pending || (_scene_load_async_active() && !_active_scene_valid())
}

fn _release_scene_loading_input(str reason="scene loading") bool {
   if !_scene_loading_input_guard_active() {
      return false
   }
   if _scene_drag_active && _scene_drag_state.get("modal",false) { _=_scene_drag_cancel() }
   else { _=_scene_drag_end() }
   _clear_camera_input_state()
   if _viewport_fly { _focus_look_suspended=true }
   _rmb_look_active = false
   _viewport_fly=false
   _clear_pending_left_look()
   _rmb_context_origin=[]
   _viewport_context_request=[]
   _middle_mouse_active = false
   _nav_drag = {}
   _middle_mouse_suppress_scroll_until_ns = ticks() + _MIDDLE_SCROLL_SUPPRESS_NS
   skip_mouse_frames = max(skip_mouse_frames, 3)
   _suppress_mouse_deltas(_CURSOR_TRANSITION_SUPPRESS_NS)
   if _app_win && !_term_open && !ui_profile.headless_enabled() {
      _intended_cursor_mode = CURSOR_NORMAL
      set_cursor_mode(_app_win, CURSOR_NORMAL)
   }
   true
}

fn _invalidate_chrome_frame(frames=4) {
   _render_set_next_frame_load_color(false)
   _static_world_color_reuse_reset()
   _static_world_redraw(frames)
   true
}

;; F1 and the capture route share a single, time-based workspace reveal.
mut f64 _studio_age=1.0
mut f64 _studio_reveal=1.0

fn _hotkey_toggle_editor() {
   if _mesh_active() { mesh_tool.finish(mesh_tool.session(active_scene),true) }
   def now = ticks()
   if _hotkey_f1_last_ns > 0 && now - _hotkey_f1_last_ns < 160000000 {
      return false
   }
   _hotkey_f1_last_ns = now
   def opening = !_gui_visible
   _studio_age=opening && !_batch_dump_enabled() && !_gui_probe_mode_enabled() ? 0.0 : 1.0
   _studio_reveal=_studio_age
   _gui_layout_dirty = true
   _gui_layout_warm_frames = 2
   _invalidate_chrome_frame(4)
   skip_mouse_frames = 2
   _rmb_look_active = false
   _viewport_fly=false
   _clear_pending_left_look()
   _rmb_context_origin=[]
   _viewport_context_request=[]
   if _scene_drag_active && _scene_drag_state.get("modal",false) { _=_scene_drag_cancel() }
   else { _=_scene_drag_end() }
   _clear_camera_input_state()
   gui.close_all_popups()
   ;; Inspect the same live actor without changing the saved play camera.
   if is_dict(active_scene) && active_scene.get("practice",false) {
      active_scene["inspect_player"]=opening
      def state=active_scene.get("physics",{})
      state["trigger"]=false state["wheel"]={"open":false}
   }
   if opening {
      _gui_open_default_editor()
      _gui_visible = true
      ;; Releasing capture restores the native cursor. Do not warp it to
      ;; the middle of the scene just because the editor was opened.
      gui.suppress_mouse_clicks(1, true)
   } else {
      _gui_close_editor_shell()
      gui.clear_focus()
      _scene_clear_selection("editor close")
      if _practice() && active_scene.get("play_view",false) {
         _focus_look_suspended=false
         _cursor_lock_enabled=true
         _suppress_mouse_deltas(_CURSOR_TRANSITION_SUPPRESS_NS)
      }
   }
   if ui_profile.trace_enabled() || ui_profile.env_truthy_cached("NY_UI_HOTKEY_TRACE") {
      ui_profile.print_text("[ui:hotkey] F1 editor=" + (opening ? "open" : "closed"))
   }
   _sync_cursor_state("F1 editor toggle")
   true
}

fn _gui_focus_asset_search() {
   _gui_visible = true
   _gui_browser_tab = 0
   _gui_layout_dirty = true
   _invalidate_chrome_frame(4)
   _stop_rmb_look("focus assets")
   _clear_pending_left_look()
   _clear_camera_input_state()
   if !_gui_show_editor && !_gui_show_browser { _gui_open_default_editor() }
   def separate=_gui_studio_split() || (_gui_show_browser && !_gui_show_editor)
   if !separate { _gui_editor_tab=0 }
   def host=separate ? "asset_browser" : "editor_main"
   gui.focus_window(host)
   file_panel.open(to_str(_preferences.get("collection","")),host)
   file_panel.focus_filter()
   _sync_cursor_state("gui focus asset search")
}

fn _gui_unload_scene() {
   passes.clear_target()
   detail.release()
   voxel_edit.release()
   preview.release()
   if is_dict(active_scene) {
      _release_peer()
      scene_engine.unload_scene(active_scene, _loaded_scene_name)
      active_scene = nil
   }
   _scene_selection_bounds_cache_clear()
   show_scene = false
   _scene_selected = false
   _loaded_scene_name = ""
   _gui_material_selected_idx = -1
   _gui_material_selected_part_idx = -1
   _clear_anim_state()
   _sync_cursor_state("gui unload scene")
}

fn _gui_mark_model_loaded() {
   _gui_model_selected_name = _loaded_scene_name
   _scene_select_active_loaded("gui model loaded")
   terminal.log("Loaded: " + _loaded_scene_name)
   true
}

fn _gui_activate_model_name(name) {
   def n = str.strip(to_str(name))
   if n.len == 0 {
      return false
   }
   _gui_model_selected_name = n
   if _load_scene_runtime(n, true) {
      return _gui_mark_model_loaded()
   }
   false
}

fn _queue_gui_model_load(name) bool {
   def n = str.strip(to_str(name))
   if n.len == 0 { return false }
   _gui_pending_model_load_name = n
   _gui_pending_unload_scene = false
   true
}

fn _queue_gui_unload_scene() bool {
   _gui_pending_model_load_name = ""
   _gui_pending_unload_scene = true
   true
}

fn _process_gui_scene_requests() bool {
   if _scene_load_async_active() {
      if _gui_pending_model_load_name.len > 0 {
         _release_scene_loading_input("scene load request queued")
      }
      return false
   }
   if _gui_pending_unload_scene {
      _gui_pending_unload_scene = false
      _gui_unload_scene()
      return true
   }
   if _loop_fast_updates && _gui_pending_model_load_name.len==0 { return false }
   def n = str.strip(_gui_pending_model_load_name)
   if n.len <= 0 { return false }
   _gui_pending_model_load_name = ""
   if _gui_activate_model_name(n) {
      _gui_asset_load_wait_mouse_up = true
      return true
   }
   false
}

fn _batch_dump_parse_env() {
   _batch_dump_index, _batch_dump_wait_frames = 0, 0
   _batch_dump_model_started_ns, _batch_dump_run_started_ns, _batch_dump_load_started_ns = 0, 0, 0
   _batch_dump_completed_count, _batch_dump_active_mode = 0, false
   def requested = _cli_batch_models_raw.len > 0 ||
   _cli_dump_all_requested ||
   ui_profile.env_truthy_cached("NY_UI_BATCH_DUMP_ALL") ||
   ui_profile.env_trim_cached("NY_UI_BATCH_DUMP_FILE").len > 0 ||
   ui_profile.env_trim_cached("NY_UI_BATCH_DUMP_LIST").len > 0
   if !requested { return }
   def all_names = (_cli_dump_all_requested || ui_profile.env_truthy_cached("NY_UI_BATCH_DUMP_ALL")) ? _refresh_model_catalog() : []
   def cfg = asset_batch.parse_env(_cli_batch_models_raw,
      _cli_dump_all_requested,
      all_names,
      _cli_dump_dir,
      _cli_dump_delay_frames,
      _cli_dump_missing_requested,
      ui_assets.gltf_asset_catalog())
   _batch_dump_models = cfg.get("models", [])
   _batch_dump_model_specs = cfg.get("specs", [])
   _batch_dump_skip_models = cfg.get("skip_models", [])
   _batch_dump_dir = to_str(cfg.get("dir", ""))
   _batch_dump_settle_frames = int(cfg.get("settle_frames", 4))
   _batch_dump_model_timeout_sec = float(cfg.get("timeout_sec", 45.0))
   _batch_perf_target_frames = ui_profile.env_int_cached("NY_UI_BATCH_PERF_FRAMES", 0, 0, 100000)
   _batch_perf_csv = ui_profile.env_trim_cached("NY_UI_BATCH_PERF_CSV")
   _batch_perf_reset()
   if _batch_perf_target_frames > 0 && _batch_perf_csv.len > 0 {
      _ = file_write(_batch_perf_csv, "model,frames,mean_frame_ms,min_frame_ms,max_frame_ms,estimated_fps,mean_draws,mean_vertices,mean_renderer_cpu_ms,load_ms\n")
   }
   if bool(cfg.get("no_missing", false)) {
      ui_profile.print_text("[ui:batch:complete] count=0 reason=no_missing dir=" + _batch_dump_dir)
      __exit(0)
   }
   _batch_dump_active_mode = bool(cfg.get("active", false))
   if _batch_dump_active_mode {
      ;; A long one-shot corpus should release the previous model's texture
      ;; residency. Keeping every distinct glTF texture hot across 100+ models
      ;; can exhaust GPU memory and distort later frame-time measurements.
      ;; An explicit caller setting retains precedence for cache benchmarks.
      if !ui_profile.env_present_cached("NY_UI_DESTROY_SCENE_TEXTURES") {
         ui_profile.set_bool("NY_UI_DESTROY_SCENE_TEXTURES", true)
      }
      _batch_dump_run_started_ns = ticks()
      print(
         "[ui:batch:init] count=" + to_str(_batch_dump_models.len)
         + " settle_frames=" + to_str(_batch_dump_settle_frames)
         + " timeout_sec=" + to_str(_batch_dump_model_timeout_sec)
         + " prefetch=" + to_str(ui_profile.batch_prefetch_enabled())
         + " animation=" + (ui_profile.env_truthy_cached("NY_UI_BATCH_ANIMATE") ? "on" : "off")
         + " pose_fraction=" + to_str(asset_batch.dump_anim_pose_fraction(0.5))
         + " skip=" + to_str(_batch_dump_skip_models.len)
         + " dir=" + _batch_dump_dir
      )
   }
}

;; Timings are sampled after warmup on actual submitted frames, excluding
;; one-time model load and synchronous PNG encode. FPS is an observed CPU/frame
;; throughput estimate; asynchronous GPU completion may occur on later frames.
mut int _batch_perf_target_frames = 0
mut str _batch_perf_csv = ""
mut int _batch_perf_warmup = 4
mut int _batch_perf_frames = 0
mut int _batch_perf_samples = 0
mut f64 _batch_perf_ms_sum = 0.0
mut f64 _batch_perf_ms_min = 1e12
mut f64 _batch_perf_ms_max = 0.0
mut f64 _batch_perf_draw_sum = 0.0
mut f64 _batch_perf_vert_sum = 0.0
mut f64 _batch_perf_cpu_sum = 0.0
mut f64 _batch_perf_load_ms = 0.0
mut bool _batch_panel_fit_pending = false

fn _batch_perf_reset() {
   _batch_perf_frames, _batch_perf_samples = 0, 0
   _batch_perf_ms_sum, _batch_perf_ms_min, _batch_perf_ms_max = 0.0, 1e12, 0.0
   _batch_perf_draw_sum, _batch_perf_vert_sum, _batch_perf_cpu_sum = 0.0, 0.0, 0.0
   _batch_perf_load_ms = 0.0
}

fn _batch_perf_note_frame(int started_ns) {
   if _batch_perf_target_frames <= 0 || !_batch_dump_enabled() { return }
   _batch_perf_frames += 1
   if _batch_perf_frames <= _batch_perf_warmup || _batch_perf_samples >= _batch_perf_target_frames { return }
   def frame_ms = float(ticks() - started_ns) / 1e6
   def rs = renderer_frame_stats()
   _batch_perf_ms_sum += frame_ms
   _batch_perf_ms_min = min(_batch_perf_ms_min, frame_ms)
   _batch_perf_ms_max = max(_batch_perf_ms_max, frame_ms)
   _batch_perf_draw_sum += float(rs.get("draws", 0))
   _batch_perf_vert_sum += float(rs.get("submitted_vertices", 0))
   _batch_perf_cpu_sum += float(rs.get("cpu_ms", 0.0))
   _batch_perf_samples += 1
}

fn _batch_perf_finish(str model_name) {
   if _batch_perf_target_frames <= 0 || _batch_perf_samples <= 0 { return }
   def n = float(_batch_perf_samples)
   def mean_ms = _batch_perf_ms_sum / n
   def fps_est = mean_ms > 0.000001 ? 1000.0 / mean_ms : 0.0
   def fields = model_name + "," + to_str(_batch_perf_samples) + "," +
   str.to_fixed(mean_ms, 3) + "," +
   str.to_fixed(_batch_perf_ms_min, 3) + "," +
   str.to_fixed(_batch_perf_ms_max, 3) + "," +
   str.to_fixed(fps_est, 2) + "," +
   str.to_fixed(_batch_perf_draw_sum / n, 2) + "," +
   str.to_fixed(_batch_perf_vert_sum / n, 1) + "," +
   str.to_fixed(_batch_perf_cpu_sum / n, 3) + "," +
   str.to_fixed(_batch_perf_load_ms, 2)
   if _batch_perf_csv.len > 0 { ui_dump.append_line(_batch_perf_csv, fields) }
   print("[ui:batch:perf] " + fields)
}

fn _gui_dump_suite_active_now() {
   _gui_dump_suite_active && _gui_dump_suite_index >= 0 && _gui_dump_suite_index < _gui_dump_suite_specs.len
}

fn _gui_dump_suite_parse_env() {
   _gui_dump_suite_specs, _gui_dump_suite_dir, _gui_dump_suite_active = [], "", false
   _gui_dump_suite_index, _gui_dump_suite_wait_frames, _gui_dump_suite_attempts, _gui_dump_suite_settle_frames = 0, 0, 0, 4
   def cfg = ui_dump.suite_parse_env(_cli_dump_dir)
   _gui_dump_suite_specs = cfg.get("specs", [])
   _gui_dump_suite_dir = to_str(cfg.get("dir", ""))
   _gui_dump_suite_settle_frames = int(cfg.get("settle_frames", 4))
   _gui_dump_suite_active = _gui_dump_suite_specs.len > 0
   if _gui_dump_suite_active {
      _gui_probe_mode = 1
      print(
         "[ui:gui-suite:init] count=" + to_str(_gui_dump_suite_specs.len)
         + " settle_frames=" + to_str(_gui_dump_suite_settle_frames)
         + " dir=" + _gui_dump_suite_dir
      )
   }
   _gui_dump_suite_active
}

fn _gui_dump_suite_apply_current() {
   if !_gui_dump_suite_active_now() {
      return false
   }
   def spec = _gui_dump_suite_specs.get(_gui_dump_suite_index, [])
   def filename = ui_dump.suite_field(spec, 0, "gui_dump.png")
   def shot = ui_dump.suite_field(spec, 1, "")
   def layout_name = ui_dump.suite_field(spec, 2, "")
   def combo = ui_dump.suite_field(spec, 3, "")
   def kind = ui_dump.suite_field(spec, 4, "gui")
   def gizmo = ui_dump.suite_field(spec, 5, "")
   def model = ui_dump.suite_field(spec, 6, "")
   if layout_name.len > 0 { _gui_layout_preset_name = layout_name }
   gui.debug_force_combo_open("")
   _selection_overlay_dump_mode, _scene_selection_rect, _scene_selected = 0, false, false
   if kind == "gizmo" {
      if model.len > 0 && (!is_dict(active_scene) || _loaded_scene_name != model) {
         if _load_scene_runtime_sync(model, true, false) {
            _cmd_autofit(false)
            _cmd_lookat(false)
         }
      }
      show_scene = is_dict(active_scene)
      _scene_selection_bounds_cache_update()
      _gui_visible = false
      _gui_shell_show(false, false, false, false, false, false, false, false)
      _gui_shell_tabs(0, 0, 0, 0)
      _gizmo_mode = ui_dump.gizmo_mode(gizmo, _gizmo_mode)
      _selection_overlay_dump_mode = 1
      _scene_selection_rect = true
      _scene_selected = is_dict(active_scene) && show_scene
      _selection_overlay_clear_rects()
      _gui_shot_name = "gizmo_" + ui_selection.selection_gizmo_label(_gizmo_mode)
      _gizmo_trace("suite mode=" + ui_selection.selection_gizmo_label(_gizmo_mode)
         + " scene=" + _loaded_scene_name
         + " active=" + to_str(is_dict(active_scene))
         + " show=" + to_str(show_scene)
         + " selected=" + to_str(_scene_selected))
   } else {
      _gui_visible = true
      _gui_apply_shell_shot(shot)
      if combo.len > 0 { gui.debug_force_combo_open(combo) }
   }
   _gui_layout_dirty = true
   _gui_layout_warm_frames = max(_gui_layout_warm_frames, _gui_dump_suite_settle_frames)
   _gui_dump_suite_wait_frames, _gui_dump_suite_attempts = _gui_dump_suite_settle_frames, 0
   print(
      "[ui:gui-suite] start idx=" + to_str(_gui_dump_suite_index + 1)
      + "/" + to_str(_gui_dump_suite_specs.len)
      + " file=" + filename
      + " kind=" + kind
      + " shot=" + shot
   )
   true
}

fn _gui_dump_suite_begin() {
   if !_gui_dump_suite_active { return false }
   _gui_probe_bootstrapped = true
   _gui_dump_suite_apply_current()
}

fn _gui_dump_suite_finish() {
   ui_profile.print_line("ui:gui-suite:complete", "count=" + to_str(_gui_dump_suite_specs.len))
   _gui_dump_suite_active = false
   gui.debug_force_combo_open("")
   _selection_overlay_dump_mode = 0
   if ui_dump.suite_exit_enabled() { set_should_close(_app_win, true) }
}

fn _gui_dump_suite_advance() {
   _gui_dump_suite_index += 1
   if !_gui_dump_suite_active_now() {
      _gui_dump_suite_finish()
      return false
   }
   _gui_dump_suite_apply_current()
}

fn _gui_dump_suite_after_frame() {
   if !_gui_dump_suite_active_now() { return false }
   if _gui_dump_suite_wait_frames > 0 {
      _gui_dump_suite_wait_frames -= 1
      return false
   }
   def path = ui_dump.suite_snapshot_path(_gui_dump_suite_specs, _gui_dump_suite_index, _gui_dump_suite_dir, _cli_dump_dir)
   if path.len == 0 { _gui_dump_suite_advance() return false }
   _gui_dump_suite_attempts += 1
   if _gui_dump_suite_attempts <= 2 {
      def _discard_7 = print(
         "[ui:gui-suite] snapshot idx=" + to_str(_gui_dump_suite_index + 1)
         + "/" + to_str(_gui_dump_suite_specs.len)
         + " attempt=" + to_str(_gui_dump_suite_attempts)
         + " path=" + path
      )
   }
   if _snapshot_ok(path) {
      _gui_last_dump_path = path
      ui_profile.print_line("ui:gui-suite", "path=" + path)
      _gui_dump_suite_advance()
      return true
   }
   if _gui_dump_suite_attempts >= 6 {
      ui_profile.print_line("ui:gui-suite:fail", "path=" + path + " attempts=" + to_str(_gui_dump_suite_attempts))
      _gui_dump_suite_advance()
   }
   false
}

fn _batch_dump_advance_or_exit() {
   _batch_dump_index += 1
   def models_n = _batch_dump_models.len
   while _batch_dump_index < models_n {
      if _batch_dump_begin_current() {
         return
      }
      _batch_dump_index += 1
   }
   ui_profile.print_line(
      "ui:batch:complete",
      "count=" + to_str(_batch_dump_models.len)
      + " elapsed_s=" + str.to_fixed(asset_batch.elapsed_s(_batch_dump_run_started_ns), 2)
   )
   __exit(0)
}

fn _batch_dump_begin_current() {
   if !_batch_dump_enabled() { return false }
   if _batch_dump_index < 0 || _batch_dump_index >= _batch_dump_models.len { return false }
   def spec = to_str(_batch_dump_model_specs.get(_batch_dump_index, ""))
   def display_name = to_str(_batch_dump_models.get(_batch_dump_index, ""))
   if spec.len == 0 { return false }
   _stop_model_prefetch()
   if is_dict(active_scene) {
      _release_peer()
      scene_engine.unload_scene(active_scene, _loaded_scene_name)
      active_scene = nil
   }
   show_scene = false
   _loaded_scene_name = ""
   _clear_anim_state()
   ;; Scene switches are a natural collection boundary: the old scene has
   ;; been detached, and any expensive collection is outside frame samples.
   if _engine_gc_enabled() && _batch_dump_index > 0 && ui_profile.env_truthy_cached("NY_UI_BATCH_COLLECT_SCENES") {
      def collect_t0 = ticks()
      def freed = __heap_collect(2)
      if ui_profile.env_truthy_cached("NY_UI_BATCH_HEAP_TRACE") {
         print("[ui:batch:heap] switch=" + to_str(_batch_dump_index) + " freed=" + to_str(freed) + " ms=" + str.to_fixed(float(ticks() - collect_t0) / 1e6, 2) + " old=" + to_str(__heap_collect(15)))
      }
   }
   _batch_perf_reset()
   _batch_panel_fit_pending = ui_profile.headless_gui_enabled()
   _batch_dump_load_started_ns = ticks()
   _batch_dump_model_started_ns = _batch_dump_load_started_ns
   print(
      "[ui:batch] loading idx=" + to_str(_batch_dump_index + 1)
      + "/" + to_str(_batch_dump_models.len)
      + " model=" + display_name
      + " elapsed_s=" + str.to_fixed(asset_batch.elapsed_s(_batch_dump_run_started_ns), 2)
   )
   if ui_dump.model_skipped(display_name, _batch_dump_skip_models) || ui_dump.model_skipped(spec, _batch_dump_skip_models) {
      _batch_dump_completed_count += 1
      print(
         "[ui:batch] skip idx=" + to_str(_batch_dump_index + 1)
         + "/" + to_str(_batch_dump_models.len)
         + " model=" + display_name
         + " reason=skip_list"
         + " elapsed_s=" + str.to_fixed(asset_batch.elapsed_s(_batch_dump_run_started_ns), 2)
         + " eta_s=" + str.to_fixed(asset_batch.eta_s(_batch_dump_run_started_ns, _batch_dump_completed_count, _batch_dump_models.len), 1)
      )
      return false
   }
   def load_scene_t0 = ticks()
   _reset_camera_fov_for_load()
   if ospath.has_sep(spec) {
      active_scene = scene_engine.load_scene_path(spec, display_name, camthreed, M_SP, M_PT, M_PS)
   } else {
      active_scene = ui_assets.load_named_scene(spec, camthreed, M_SP, M_PT, M_PS)
   }
   ui_profile.stage_log("ui:batch:prof", display_name, "scene_load", load_scene_t0)
   if !is_dict(active_scene) {
      _batch_dump_terminal_log("batch load failed: " + spec)
      ui_profile.print_line("ui:batch:fail", "load failed model=" + spec)
      return false
   }
   _init_scene_cameras(active_scene)
   _loaded_scene_name = display_name
   if _loaded_scene_name.len == 0 {
      _loaded_scene_name = spec
   }
   _gui_model_selected_name = _loaded_scene_name
   _invalidate_chrome_frame(max(4, _batch_dump_settle_frames + 2))
   mut step_t0 = ticks()
   _apply_batch_scene_clear_color(_loaded_scene_name)
   ui_profile.stage_log("ui:batch:prof", _loaded_scene_name, "clear_color", step_t0)
   show_scene = true
   step_t0 = ticks()
   _sync_cam_state_from_camthreed()
   ui_profile.stage_log("ui:batch:prof", _loaded_scene_name, "sync_camera", step_t0)
   step_t0 = ticks()
   _sync_anim_state_from_scene(active_scene)
   ui_profile.stage_log("ui:batch:prof", _loaded_scene_name, "sync_anim", step_t0)
   step_t0 = ticks()
   _prime_dump_anim_pose()
   ui_profile.stage_log("ui:batch:prof", _loaded_scene_name, "prime_pose", step_t0)
   step_t0 = ticks()
   _cmd_autofit(false)
   ui_profile.stage_log("ui:batch:prof", _loaded_scene_name, "autofit", step_t0)
   step_t0 = ticks()
   _freeze_dump_deform_pose()
   ui_profile.stage_log("ui:batch:prof", _loaded_scene_name, "freeze_pose", step_t0)
   step_t0 = ticks()
   _cmd_lookat(false)
   ui_profile.stage_log("ui:batch:prof", _loaded_scene_name, "lookat", step_t0)
   _batch_dump_wait_frames = _batch_dump_settle_frames
   _batch_dump_wait_frames = asset_batch.fast_static_settle_frames(_batch_dump_wait_frames)
   _batch_perf_load_ms = ui_profile.stage_ms_since(_batch_dump_load_started_ns)
   _batch_dump_model_started_ns = ticks()
   _schedule_batch_prefetch_next()
   _batch_dump_terminal_log("batch load: " + _loaded_scene_name)
   print(
      "[ui:batch] load idx=" + to_str(_batch_dump_index + 1)
      + "/" + to_str(_batch_dump_models.len)
      + " model=" + _loaded_scene_name
      + " settle=" + to_str(_batch_dump_wait_frames)
      + " load_ms=" + str.to_fixed(ui_profile.stage_ms_since(_batch_dump_load_started_ns), 2)
      + " path=" + ui_dump.snapshot_path(_loaded_scene_name, _batch_dump_dir, _cli_dump_dir)
   )
   true
}

fn maybe_run(any app=0) bool {
   "Return true when batch dump orchestration should own the UI run."
   if _batch_dump_enabled() {
      if _batch_dump_models.len == 0 { _batch_dump_parse_env() }
      return _batch_dump_enabled()
   }
   false
}

fn _startup_trace_enabled() bool {
   ui_profile.startup_trace_enabled()
}

fn _startup_trace(stage, t0) {
   if !_startup_trace_enabled() {
      return 0
   }
   def ms = ui_profile.elapsed_ms(t0)
   ui_profile.print_text("[startup] " + stage + "=" + to_str(ms) + "ms")
   0
}

fn _log_projection() {
   terminal.log(is_ortho ? "Projection: ORTHOGRAPHIC" : "Projection: PERSPECTIVE")
}

fn _set_projection_mode(next_ortho) {
   if is_ortho!=next_ortho { _leave_saved_view() _authored_lens=false }
   is_ortho = next_ortho
   _proj_dirty = true
   _log_projection()
}

fn _pointer_window_available() bool {
   if !_pointer_inside { return false }
   def live_win=get_win(_app_win)
   !is_dict(live_win) || bool(live_win.get("focused",true))
}

fn _focused_scene_look_active() bool {
   if ui_profile.headless_enabled() {
      return false
   }
   if _scene_loading_input_guard_active() {
      return false
   }
   if _auto_dump_enabled == 1 || _batch_dump_active_mode || _gui_dump_suite_active || _proof_dump_active() {
      return false
   }
   if _term_open || _gui_visible || _gui_enabled_now() {
      return false
   }
   if APP_WIRE || !_ui_scene_visible() {
      return false
   }
   if _scene_drag_active || _middle_mouse_active || _lmb_look_origin.len>0 || _scene_selected || _focus_look_suspended {
      return false
   }
   if ui_profile.env_truthy_cached("NY_UI_DISABLE_FOCUS_LOOK") {
      return false
   }
   _pointer_window_available()
}

fn _camera_keyboard_nav_allowed(bool gui_active=false, bool gui_keys_blocking=false) bool {
   if asset_preview.active() { return false }
   if _scene_loading_input_guard_active() {
      return false
   }
   if _term_open || (gui_active && gui.any_popup_open()) { return false }
   if _rmb_look_active && _ui_scene_visible() { return true }
   if gui_keys_blocking { return false }
   if _cursor_lock_enabled && !gui_active && !_gui_enabled_now() && _ui_scene_visible() {
      return true
   }
   if _focused_scene_look_active() {
      return true
   }
   !gui_active && !_gui_enabled_now() && !_focus_look_suspended
}

fn _cursor_mode_for(bool ready,bool rmb,bool editor,bool lock,bool selected,bool focus_look) int {
   if !ready { return CURSOR_NORMAL }
   if rmb { return CURSOR_DISABLED }
   if editor { return CURSOR_NORMAL }
   if lock || (!selected && focus_look) { return CURSOR_DISABLED }
   CURSOR_NORMAL
}

fn _desired_cursor_mode() {
   if ui_profile.headless_enabled() {
      return CURSOR_NORMAL
   }
   if _scene_loading_input_guard_active() {
      return CURSOR_NORMAL
   }
   if _auto_dump_enabled == 1 || _batch_dump_active_mode || _gui_dump_suite_active {
      return CURSOR_NORMAL
   }
   def editor=_gui_enabled_now() || _gui_visible
   def ready=_pointer_window_available() && _ui_scene_visible() && !_term_open &&
   !_scene_drag_active && !_middle_mouse_active && !(editor && gui.any_popup_open())
   _cursor_mode_for(ready,_rmb_look_active,editor,_cursor_lock_enabled,_scene_selected,_focused_scene_look_active())
}

fn _sync_cursor_state(reason) {
   if !_app_win {
      return
   }
   def mode = _desired_cursor_mode()
   def prev_mode = _intended_cursor_mode
   _intended_cursor_mode = mode
   if ui_profile.headless_enabled() {
      return
   }
   set_cursor_mode(_app_win, mode)
   if mode==CURSOR_NORMAL && prev_mode!=CURSOR_NORMAL { gui._invalidate_cursor_shape() }
   if _startup_trace_enabled() {
      def pos = cursor_pos(_app_win)
      ui_runtime.dbg("ui",
         reason + " - _term_open=" + to_str(_term_open) +
         " mode=" + to_str(mode) +
         " pos=(" + to_str(int(pos.get(0, 0.0))) +
         "," + to_str(int(pos.get(1, 0.0))) +
         ")")
   }
}

fn _set_timeout() {
   mut env_t = ui_profile.env_trim_cached("NY_UI_TIMEOUT")
   if env_t.len == 0 {
      env_t = ui_profile.env_trim_cached("NY_TIMEOUT")
   }
   if _cli_timeout_sec > 0.0 {
      _timeout_ns = int(_cli_timeout_sec * 1e9)
   }
   elif env_t.len > 0 {
      _timeout_ns = int(str.atof(env_t) * 1e9)
   }
   elif ui_profile.env_truthy_cached("CI") || ui_profile.env_truthy_cached("NYTRIX_TEST_MODE") {
      _timeout_ns = int(5.0 * 1e9)
   }
   else { _timeout_ns = 0 }
}

mut f64 _font_scale = 0.0

fn _init_fonts(bool refresh=false) {
   def t0 = (_ui_debug_enabled == 1) ? ticks() : 0
   if !refresh {
      _gui_dpi_scale = _ui_auto_dpi_scale()
      _gui_scale = ui_app.app_effective_scale(_gui_dpi_scale,ui_app.app_preferred_zoom())
   }
   _font_scale = _gui_scale
   def base_font_sz = int(ui_runtime.default_font_size("ui", 13.0 * _font_scale) + 0.5)
   def ui_font_sz = int(ui_runtime.default_font_size("ui", 14.0 * _font_scale, "UI_FONT_SIZE") + 0.5)
   def title_font_sz = int(ui_runtime.default_font_size("ui", 16.0 * _font_scale, "TITLE_FONT_SIZE") + 0.5)
   def small_font_sz = int(ui_runtime.default_font_size("ui", 13.0 * _font_scale, "SMALL_FONT_SIZE") + 0.5)
   def font_filter = ui_runtime.default_font_filter("ui", FONT_FILTER_LINEAR)
   def ui_font_filter = ui_runtime.default_font_filter("ui", FONT_FILTER_LINEAR, "UI_FONT_FILTER")
   def title_font_filter = ui_runtime.default_font_filter("ui", FONT_FILTER_LINEAR, "TITLE_FONT_FILTER")
   if _ui_debug_enabled == 1 {
      _dbg_ui("[ui] fonts: begin base_sz=" + to_str(base_font_sz) + " ui_sz=" + to_str(ui_font_sz) +
         " title_sz=" + to_str(title_font_sz) + " small_sz=" + to_str(small_font_sz) +
         " base_filter=" + to_str(font_filter) +
         " ui_filter=" + to_str(ui_font_filter) +
         " title_filter=" + to_str(title_font_filter))
   }
   def editor_paths = ui_assets.EDITOR_FONT_CANDIDATES
   ;; The game HUD and in-game toolkit read as part of the startup screen:
   ;; ProFontWindows first, with the old sans/mono faces kept as fallbacks.
   def label_paths = ["etc/assets/fonts/profont.ttf",
      "/usr/share/fonts/Adwaita/AdwaitaSans-Regular.ttf",
      "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", "/usr/share/fonts/TTF/DejaVuSans.ttf",
      "/System/Library/Fonts/Supplemental/Arial.ttf", "C:/Windows/Fonts/segoeui.ttf", "etc/assets/fonts/maplemono.ttf"]
   res_font = ui_assets.editor_font(base_font_sz, editor_paths, font_filter)
   res_font_ui = ui_assets.editor_font(ui_font_sz, label_paths, ui_font_filter)
   res_font_title = ui_assets.editor_font(title_font_sz, label_paths, title_font_filter)
   res_font_small = ui_assets.editor_font(small_font_sz, label_paths, ui_font_filter)
   if !res_font { ui_runtime.dbg("ui", "font fallback active") }
   if !res_font_ui { res_font_ui = res_font }
   if !res_font_title { res_font_title = _ui_font() }
   if !res_font_small { res_font_small = _ui_font() }
   if _ui_debug_enabled == 1 {
      def ms = ui_profile.elapsed_ms(t0)
      _dbg_ui("[ui] fonts: done base_id=" + to_str(res_font) + " ui_id=" + to_str(res_font_ui) +
         " title_id=" + to_str(res_font_title) + " small_id=" + to_str(res_font_small) + " ms=" + to_str(ms))
   }
}

fn _refresh_scaled_fonts() {
   ;; Swap between frames, never while a widget has queued text using the old font.
   if _font_scale<=0.0 || abs(_font_scale-_gui_scale)<0.001 { return }
   def old = [res_font, res_font_ui, res_font_title, res_font_small, _display_font, _loading_font, _figure_font]
   _init_fonts(true)
   _display_font = -1
   _loading_font = -1
   _figure_font = -1
   def keep_display = _ui_display_font()
   def keep_loading = _ui_loading_font()
   def keep_figure = _ui_figure_font()
   terminal.set_font(res_font)
   gui.set_fonts(_ui_font(), _ui_title_font(), _ui_small_font(), res_font)
   def retired=ui_runtime.retire_fonts(old,[res_font,res_font_ui,res_font_title,res_font_small,keep_display,keep_loading,keep_figure].extend(_host_fonts))
   if _ui_debug_enabled == 1 {
      _dbg_ui("[ui] fonts: scale " + to_str(_font_scale) + " retired=" + to_str(retired) +
         " old=" + to_str(old) + " active=" + to_str([res_font,res_font_ui,res_font_title,res_font_small]))
   }
   _invalidate_chrome_frame(2)
}

fn _warm_mesh_helpers() {
   def buf = malloc(VERTEX_STRIDE)
   if !buf {
      return 0
   }
   push_vertex(buf, 0.0, 0.0, 0.0, 0.0, 0.0, gfx.WHITE)
   free(buf)
   gltf.gltf_warm_runtime()
   0
}

fn _startup_exec_line(any line, str source="cmd") {
   def cmd_line = str.strip(to_str(line))
   if cmd_line.len == 0 {
      return 0
   }
   _dbg_ui("[ui] startup " + source + ": " + cmd_line)
   if source == "post" {
      def post_cmd = to_str(str.lower(cmd_line))
      if post_cmd == "autofit" || post_cmd == "fit" {
         _cmd_autofit(false) return 1
      }
      if post_cmd == "lookat" || post_cmd == "focus" || post_cmd == "frame" {
         _cmd_lookat(false) return 1
      }
   }
   def cmd_parts = str.split_words(cmd_line)
   if cmd_parts.len > 1 && eq(str.lower(to_str(cmd_parts.get(0, ""))), "load") {
      _loaded_scene_name = str.strip(str.join_words(cmd_parts, " ", 1))
      show_scene = _loaded_scene_name.len > 0
      if source == "cmd" {
         _cli_scene_requested = true
         _cli_scripted_scene_load = true
      }
      _dbg_ui("[ui] startup state: scene=" + to_str(is_dict(active_scene)) + " show_scene=" + to_str(show_scene))
      return 1
   }
   exec_cmd(cmd_line)
   _dbg_ui("[ui] startup state: scene=" + to_str(is_dict(active_scene)) + " show_scene=" + to_str(show_scene))
   1
}

fn _startup_exec_semicolon_list(line, source="cmd") {
   def line0 = str.strip(to_str(line))
   if line0.len == 0 {
      return 0
   }
   if str.find(line0, ";") < 0 {
      return _startup_exec_line(line0, source)
   }
   def parts = str.split(line0, ";")
   def parts_len = parts.len
   mut j = 0
   while j < parts_len {
      _startup_exec_line(parts.get(j, ""), source)
      j += 1
   }
   0
}

fn _ui_print_frame_hash(dump_path="") {
   def line = ui_dump.framebuffer_hash_line()
   if line.len > 0 {
      print(line)
      if dump_path.len > 0 {
         ui_profile.print_line("ui:hash", "path=" + dump_path + " " + line)
      }
      return true
   }
   ui_profile.print_line("ui:hash:fail", "framebuffer hash unavailable" + ((dump_path.len > 0) ? (" path=" + dump_path) : ""))
   false
}

fn _startup_exec_cli_cmds() {
   def plan = viewer_cli.startup_plan(viewer_cli.argv_list(), STARTUP_ONE_ARG_CMDS)
   def actions = plan.get("actions", [])
   mut i = 0
   while is_list(actions) && i < actions.len {
      def a = actions.get(i, {})
      def kind = to_str(a.get("kind", ""))
      def value = to_str(a.get("value", ""))
      if kind == "scene" {
         _loaded_scene_name = str.strip(value)
         show_scene = _loaded_scene_name.len > 0
         if show_scene { _cli_scripted_scene_load = true }
         _dbg_ui("[ui] startup state: scene=" + to_str(is_dict(active_scene)) + " show_scene=" + to_str(show_scene))
      } elif kind == "cmds" {
         _startup_exec_semicolon_list(value, "cmd")
      } elif kind == "cmd" {
         _startup_exec_line(value, "cmd")
      }
      i += 1
   }
   0
}

fn _startup_exec_env_var(name, origin) {
   def line0 = ui_profile.env_trim_cached(to_str(name))
   if line0.len == 0 {
      return 0
   }
   _startup_exec_semicolon_list(line0, origin)
   0
}

fn _startup_exec_env_cmds() {
   _startup_exec_env_var("NY_UI_CMD", "env")
}

fn _apply_startup_render_env() bool {
   gfx.apply_backend_env()
   if _cli_render_backend.len > 0 { gfx.apply_backend_name(_cli_render_backend) }
   if common.env_truthy("NYTRIX_UI_REPLAY") {
      def replay_backend = common.env_lower("NYTRIX_UI_REPLAY_BACKEND")
      if replay_backend == "gl" {
         gfx.set_backend_type(gfx.BACKEND_GL)
      } elif replay_backend == "" || replay_backend == "mock" {
         gfx.set_backend_type(gfx.BACKEND_MOCK)
      }
   }
   def str saved_msaa=pausemenu.saved_option("msaa")
   if saved_msaa.len>0 { APP_MSAA=ui_app.app_msaa_samples(int(str.atof(saved_msaa))) }
   def str saved_filter=pausemenu.saved_option("tex_filter")
   if saved_filter.len>0 { APP_FILTER_LINEAR=str.atof(saved_filter)>0.5 }
   def cfg = ui_app.app_startup_render_config(APP_MSAA, APP_VSYNC, APP_FILTER_LINEAR)
   APP_MSAA = int(cfg.get("msaa", APP_MSAA))
   ;; FXAA/TAA and depth of field use the single-sample scene path. Opt-in depth peeling also
   ;; requires D32 transfer; an explicit MSAA choice retains its fallback.
   def bool peel_samples=ui_profile.env_truthy_cached("NYTRIX_VK_DEPTH_PEEL") &&
   !ui_profile.env_present_cached("NY_UI_MSAA")
   if (ui_profile.env_truthy_cached("NY_UI_FXAA") || ui_profile.env_truthy_cached("NY_UI_TAA") ||
      ui_profile.env_truthy_cached("NY_UI_DOF") || peel_samples) &&
   (gfx.get_backend_type() == int(gfx.BACKEND_VK) || gfx.get_backend_type() == int(gfx.BACKEND_AUTO)) { APP_MSAA = 1 }
   APP_VSYNC = bool(cfg.get("vsync", APP_VSYNC))
   APP_FILTER_LINEAR = bool(cfg.get("filter_linear", APP_FILTER_LINEAR))
   true
}

fn _setup_window() {
   _dbg_ui("[ui] startup: opening window")
   _apply_startup_render_env()
   ui_bootstrap.apply_identity_hints()
   def strict_offscreen = ui_profile.env_truthy_cached("NY_UI_OFFSCREEN_CAPTURE")
   if strict_offscreen {
      def window_backend = uiw.backend()
      def display_present = ui_profile.env_present_cached("DISPLAY") ||
      ui_profile.env_present_cached("WAYLAND_DISPLAY") ||
      ui_profile.env_present_cached("WAYLAND_SOCKET")
      if window_backend != "none" || display_present ||
      !ui_profile.headless_enabled() || !ui_profile.headless_gui_enabled() ||
      !ui_profile.nosurface_enabled() ||
      ui_profile.env_lower_cached("NY_UI_BACKEND") != "none" ||
      !ui_profile.env_truthy_cached("NYTRIX_VK_ALLOW_HEADLESS") ||
      ui_profile.env_toggle_cached("NY_UI_RENDER_FALLBACK", true) ||
      ui_profile.env_truthy_cached("NY_UI_FULLSCREEN") {
         eprint("[ui:offscreen:fail] strict preflight rejected native-display or fallback configuration backend=" + window_backend + " display=" + to_str(display_present))
         exit(2)
      }
   }
   if ui_profile.headless_sim_enabled() && ui_bootstrap.headless_sim_refused() {
      ui_profile.print_line("ui:headless-sim:fail", "refused surfaced backend; expected no-surface backend")
      exit(2)
   }
   def want_fullscreen = ui_profile.env_truthy_cached("NY_UI_FULLSCREEN")
   mut open_handle = 0
   if want_fullscreen {
      open_handle = ui_runtime.open_fullscreen("Nytrix", APP_MSAA, APP_VSYNC, APP_FILTER_LINEAR)
   } else {
      def headless = ui_profile.headless_enabled()
      def extent = os()=="web" && game.autoplay() ? ui_app.app_window_extent_from_env(headless,960,540) : ui_app.app_window_extent_from_env(headless)
      mut open_w = int(extent.get(0, 1280))
      mut open_h = int(extent.get(1, 720))
      if ui_profile.replay_enabled() {
         open_w = ui_profile.env_int_cached("NYTRIX_FIXTURE_WIDTH", open_w, 1, 16384)
         open_h = ui_profile.env_int_cached("NYTRIX_FIXTURE_HEIGHT", open_h, 1, 16384)
      }
      def flags = headless ? WINDOW_HIDE :
      WINDOW_FOCUS_ON_SHOW | (ui_bootstrap.raw_mouse_enabled() ? WINDOW_RAW_MOUSE : 0)
      open_handle = ui_runtime.open_windowed(
         "Nytrix", open_w, open_h, flags, APP_VSYNC, APP_FILTER_LINEAR, APP_MSAA
      )
      _win_w, _win_h = float(open_w), float(open_h)
   }
   _app_win = open_handle
   if !_app_win {
      def fail_msg = ui_bootstrap.failure_summary(get_active_backend_name(), ui_profile.headless_enabled())
      ui_profile.print_line("ui:window:fail", fail_msg)
      eprint("[ui] failed to create GPU window: " + fail_msg)
      exit(1)
   }
   _dbg_ui("[ui] startup: window opened")
   active_backend_name = get_active_backend_name()
   set_clear_color(APP_BG)
   def renderer_caps = gfx.backend_capabilities()
   if strict_offscreen {
      if uiw.backend() != "none" ||
      !bool(renderer_caps.get("vulkan", false)) ||
      bool(renderer_caps.get("opengl", false)) ||
      bool(renderer_caps.get("software", false)) ||
      bool(renderer_caps.get("auto_fallback", true)) ||
      to_str(renderer_caps.get("requested", "")) != "vulkan" ||
      !gfx.renderer_gpu_ready() {
         eprint("[ui:offscreen:fail] strict renderer assertion failed window_backend=" + uiw.backend() + " caps=" + to_str(renderer_caps))
         exit(2)
      }
      print("[ui:offscreen] backend=none renderer=vulkan surface=none fallback=disabled gpu=ready extent=" + to_str([int(_win_w), int(_win_h)]))
   }
   def replay_mock = ui_profile.replay_enabled() && active_backend_name == "mock"
   if !renderer_caps.get("double_buffered", false) && !replay_mock {
      def fail_msg = ui_bootstrap.failure_summary(active_backend_name, ui_profile.headless_enabled())
      eprint("[ui] GPU renderer is required: " + fail_msg)
      exit(1)
   }
   def live_size = ui_bootstrap.finish_window(_app_win, want_fullscreen, ui_profile.headless_enabled())
   _win_w, _win_h = float(live_size.get(0, _win_w)), float(live_size.get(1, _win_h))
   set_win_size(int(_win_w), int(_win_h))
   set_clear_color(APP_BG)
}

fn _setup_camera() {
   cam = camera_init([0.0, 0.0, 0.0], 0.0, 0.0)
   ;; The empty-scene view matches where a fitted model is framed from, so the
   ;; grid and axes read at the same scale before and after a load.
   def start_pos = [62.0, 48.0, 84.0]
   def start_target = [0.0, 12.0, 0.0]
   def f64 fx = float(start_target.get(0, 0.0)) - float(start_pos.get(0, 0.0))
   def f64 fy = float(start_target.get(1, 0.0)) - float(start_pos.get(1, 0.0))
   def f64 fz = float(start_target.get(2, 0.0)) - float(start_pos.get(2, 0.0))
   def f64 fh = sqrt(fx * fx + fz * fz)
   def f64 start_yaw = atan2(fx, -fz) * 180.0 / PI
   def f64 start_pitch = atan2(fy, max(0.000001, fh)) * 180.0 / PI
   camthreed = camera.init(start_pos, start_yaw, start_pitch)
   ;; Batch/proof dumps use the Khronos sample viewer's 45 degree lens: a
   ;; wider one frames compact models by their bounding-box corners, which
   ;; sit far closer to the camera than the model at a 3/4 view.
   def dump_render = ui_profile.env_trim_cached("NY_UI_BATCH_DUMP_FILE").len > 0 || _proof_dump_active()
   mut start_fov = dump_render ? 45.0 : 60.0
   def dump_fov_env = ui_profile.env_trim_cached("NY_UI_DUMP_FOV")
   if dump_fov_env.len > 0 {
      def raw = str.atof(dump_fov_env)
      if raw >= 15.0 && raw <= 120.0 {
         start_fov = raw
      }
   }
   camera.set_fov(camthreed, start_fov)
   _cam_fov_user = start_fov
   camera.set_smoothing(camthreed, 25.0, 10.0)
   _cam_px = float(camthreed.get(0))
   _cam_py = float(camthreed.get(1))
   _cam_pz = float(camthreed.get(2))
   _vx = float(camthreed.get(3))
   _vy = float(camthreed.get(4))
   _vz = float(camthreed.get(5))
   _h_yaw = float(camthreed.get(6))
   _h_pch = float(camthreed.get(7))
   _target_yaw = float(camthreed.get(8))
   _target_pch = float(camthreed.get(9))
   _spdx = float(camthreed.get(17))
   _spdy = float(camthreed.get(18))
   _spd_z = float(camthreed.get(19))
   _cam_fov = float(camthreed.get(16))
   _sens = float(camthreed.get(10)) * 3.5
   _spd = float(camthreed.get(11))
   _drag = float(camthreed.get(12))
   _damp = float(camthreed.get(14))
   _spdmul = float(camthreed.get(15))
   _p_min = float(camthreed.get(22, -89.9))
   _p_max = float(camthreed.get(23, 89.9))
   _cam_px_cache = _cam_px
   _cam_py_cache = _cam_py
   _cam_pz_cache = _cam_pz
   _proj_dirty = true
}

fn _sync_cam_state_from_camthreed() {
   _cam_px = float(camthreed.get(0, _cam_px))
   _cam_py = float(camthreed.get(1, _cam_py))
   _cam_pz = float(camthreed.get(2, _cam_pz))
   _vx = float(camthreed.get(3, _vx))
   _vy = float(camthreed.get(4, _vy))
   _vz = float(camthreed.get(5, _vz))
   _h_yaw = float(camthreed.get(6, _h_yaw))
   _h_pch = float(camthreed.get(7, _h_pch))
   _target_yaw = float(camthreed.get(8, _target_yaw))
   _target_pch = float(camthreed.get(9, _target_pch))
   _spdx = float(camthreed.get(17, _spdx))
   _spdy = float(camthreed.get(18, _spdy))
   _spd_z = float(camthreed.get(19, _spd_z))
   _cam_fov = float(camthreed.get(16, _cam_fov))
   _cam_px_cache = _cam_px
   _cam_py_cache = _cam_py
   _cam_pz_cache = _cam_pz
   _proj_dirty = true
}

fn _active_scene_valid() {
   show_scene && is_dict(active_scene)
}

fn _event_mouse_xy_view(any data) list {
   "Returns mouse event coordinates in the active renderer framebuffer/view space."
   if !is_dict(data) { return _cursor_xy_view() }
   def raw_x = float(data.get("x", 0.0))
   def raw_y = float(data.get("y", 0.0))
   def f64 ww = float(max(1.0, float(_win_w)))
   def f64 wh = float(max(1.0, float(_win_h)))
   def raw_inside = raw_x >= 0.0 && raw_y >= 0.0 && raw_x <= ww && raw_y <= wh
   def scaled_xy = uin.event_xy_scaled(_app_win, data, _win_w, _win_h)
   def scaled_x = (is_list(scaled_xy) && scaled_xy.len >= 2) ? float(scaled_xy.get(0, raw_x)) : raw_x
   def scaled_y = (is_list(scaled_xy) && scaled_xy.len >= 2) ? float(scaled_xy.get(1, raw_y)) : raw_y
   mut sx = scaled_x
   mut sy = scaled_y
   ;; X11/Wayland events are already in window/view pixels for the editor.
   ;; Some compositors briefly report a bogus logical window size while raw
   ;; cursor mode toggles, which collapses scaled Y to 0 and makes gizmo pick
   ;; and drag math think every mouse event is on the top edge.  Prefer the
   ;; raw event when it is sane and the scaled value clearly collapsed.
   def scaled_collapsed_y = raw_inside && raw_y > 2.0 && sy <= 0.5
   def scaled_collapsed_x = raw_inside && raw_x > 2.0 && sx <= 0.5
   def scaled_oob = sx < -1.0 || sy < -1.0 || sx > ww + 1.0 || sy > wh + 1.0
   mut source = "scaled"
   if raw_inside && (scaled_collapsed_y || scaled_collapsed_x || scaled_oob) {
      sx = raw_x
      sy = raw_y
      source = "raw"
   }
   sx = clamp(sx, 0.0, max(0.0, ww - 1.0))
   sy = clamp(sy, 0.0, max(0.0, wh - 1.0))
   if source == "raw" || ui_profile.env_truthy_cached("NY_UI_INPUT_XY_TRACE") {
      def _discard_evxy_trace = _app_input_trace(
         "event_mouse_xy_view source=" + source +
         " raw=(" + to_str(raw_x) + "," + to_str(raw_y) + ")" +
         " scaled=(" + to_str(scaled_x) + "," + to_str(scaled_y) + ")" +
         " out=(" + to_str(sx) + "," + to_str(sy) + ")" +
         " win=(" + to_str(_win_w) + "," + to_str(_win_h) + ")"
      )
   }
   [sx, sy]
}

fn _cursor_xy_view() list {
   "Returns live cursor coordinates in the active renderer framebuffer/view space."
   uin.mouse_view_pos(_app_win, _win_w, _win_h)
}

fn _scene_clear_selection(str reason="scene selection clear") bool {
   viewer_hierarchy.selection_clear(active_scene)
   _viewport_pick_method=""
   if _scene_drag_active {
      _scene_drag_state["active"] = false
      _scene_drag_active = false
      _scene_drag_mode = _gizmo_mode
   }
   _scene_selected = false
   _scene_selection_rect = false
   _selection_overlay_clear_rects()
   _scene_selection_bounds_cache_clear()
   _sync_cursor_state(reason)
   true
}

;; The FOV a fit starts from when the scene has no glTF camera. A model's own
;; camera FOV is applied to the live camera, so fits must not read the live
;; value back: that carried one model's camera FOV into every later model.
;; Only user actions (fov command, scroll zoom, inspector) change it.
mut f64 _cam_fov_user = -1.0

fn _reset_camera_fov_for_load() bool {
   ;; The loader seeds a new model's fit from the live camera, which may still
   ;; hold the previous model's glTF camera FOV.
   if !camthreed { return false }
   def f64 fov = _fit_base_fov()
   if float(camthreed.get(16, fov)) != fov {
      camthreed[16] = fov
      camera.set_fov(camthreed, fov)
      _cam_fov = fov
      _proj_dirty = true
   }
   true
}

fn _fit_base_fov() f64 {
   if _cam_fov_user < 15.0 || _cam_fov_user > 120.0 { _cam_fov_user = clamp(_cam_slot_num(16, _cam_fov), 15.0, 120.0) }
   _cam_fov_user
}

fn _cam_slot_num(int idx, f64 fallback=0.0) f64 {
   camthreed ? float(camthreed.get(idx, fallback)) : float(fallback)
}

fn _active_scene_model_matrix() {
   if !is_dict(active_scene) {
      return M_SP
   }
   scene_engine.scene_active_model_matrix_into(active_scene, M_SP, M_ID, M_W, M_PT, M_PR, M_PS, M_PW, M_Ptmp)
}

fn _authoring_matrix(list view) list {
   ;; GPU batches can already include the load-time fit. Authoring overlays
   ;; start with original glTF coordinates and always need exactly one fit.
   if !active_scene.get("fit_applied",false) || !scene_engine.scene_model_baked_for_draw(active_scene) { return view }
   def scale = float(active_scene.get("fit_scale",1.0))
   _=rmat.mat4_translate_into(active_scene.get("fit_tx",0.0),active_scene.get("fit_ty",0.0),active_scene.get("fit_tz",0.0),M_PT)
   _=rmat.mat4_scale_into(scale,scale,scale,M_PS)
   _=rmat.mat4_mul_into(M_PT,M_PS,M_Ptmp)
   rmat.mat4_mul_into(view,M_Ptmp,M_PW)
}

mut list _source_edit_matrix=[]

fn _source_to_world() list {
   if !is_dict(active_scene) { return M_ID }
   ;; The BVH, voxel surfaces and impostors start in original glTF units.
   ;; Resolve load-time fit from metadata, independent of GPU batch layout.
   def f64 scale=float(active_scene.get("fit_scale",1.0))
   M_PW=rmat.mat4_scale_into(scale,scale,scale,M_PW)
   M_PW[14]=float(active_scene.get("fit_tx",0.0))
   M_PW[15]=float(active_scene.get("fit_ty",0.0))
   M_PW[16]=float(active_scene.get("fit_tz",0.0))
   if !scene_engine.scene_has_edit_transform(active_scene) { return M_PW }
   if _source_edit_matrix.len==0 { _source_edit_matrix=rmat.mat4_identity() }
   _=scene_engine.scene_edit_transform_matrix_into(active_scene,M_PT,M_PR,M_PS,_source_edit_matrix,M_Ptmp)
   rmat.mat4_mul_into(_source_edit_matrix,M_PW,M_Ptmp)
}

fn _source_to_clip() list {
   rmat.mat4_mul(M_VP,_source_to_world())
}

fn _preview_view_projection() list {
   def area=gui.dock_spacer_rect("engine","@viewport")
   if !_gui_enabled_now() || !_gui_dock_enabled() || !_gui_dock_ready || area.len!=4 || _win_w<=0.0 || _win_h<=0.0 { return M_VP }
   def sx=float(area[2])/_win_w
   def sy=float(area[3])/_win_h
   if sx<=0.0 || sy<=0.0 { return M_VP }
   def dx=(2.0*float(area[0])+float(area[2]))/_win_w-1.0
   def dy=1.0-(2.0*float(area[1])+float(area[3]))/_win_h
   rmat.mat4_mul(ui_shell.viewport_projection(M_P,dx,dy,sx,sy),M_V)
}

fn _preview_source_to_clip() list {
   ;; Trace in viewport-local NDC. The live texture is composited into the
   ;; dock opening, not into the full framebuffer a second time.
   def vp=_preview_view_projection()
   if preview.is_live() && preview.has_live_parts(active_scene) && active_scene.get("parts_model_baked",false) {
      return rmat.mat4_mul(vp,_active_scene_model_matrix())
   }
   rmat.mat4_mul(vp,_source_to_world())
}

fn _set_active_scene_model_matrix() {
   gfx.set_model_matrix(_active_scene_model_matrix())
}

fn _scene_drag_begin(x, y, any pick=0) bool {
   if !_scene_editor_tools_enabled() || !is_dict(active_scene) || !show_scene {
      return false
   }
   if is_dict(pick) {
      _gizmo_mode = int(clamp(float(pick.get("mode", _gizmo_mode)), 0.0, 2.0))
      _gizmo_axis = int(clamp(float(pick.get("axis", _gizmo_axis)), 0.0, 3.0))
   }
   def int idx=_gui_show_editor && !_scene_selected ? placement.target(active_scene,viewer_hierarchy.selected_part()) : -1
   _scene_selected = idx<0
   _scene_selection_rect = true
   def drag_bounds = idx<0 ? _scene_selection_bounds() : mesh_selection.group_bounds(active_scene,_active_scene_model_matrix(),viewer_hierarchy.selected_parts())
   if idx>=0 && drag_bounds.len!=6 { return false }
   def gizmo_bounds=_scene_world_gizmo_drag_bounds()
   def drag_basis = scene_engine.scene_drag_camera_basis(_h_yaw, _h_pch)
   def drag_wpp = scene_engine.scene_drag_pixel_scale(drag_bounds, _cam_px, _cam_py, _cam_pz, _cam_fov)
   mut dict drag_opts = dict(27)
   drag_opts["axis"] = _gizmo_axis
   drag_opts["move_step"] = grid.increment(0, _move_grid)
   drag_opts["angle_step"] = grid.increment(1, _angle_grid)
   drag_opts["scale_step"] = grid.increment(2, _scale_grid)
   drag_opts["precise"] = _gizmo_precise || _move_shift || key_down(_app_win, uin.KEY_LEFT_SHIFT) || key_down(_app_win, uin.KEY_RIGHT_SHIFT) || key_down(_app_win, uin.KEY_SHIFT)
   drag_opts["snap"] = _gizmo_snap || key_down(_app_win, uin.KEY_LEFT_CONTROL) || key_down(_app_win, uin.KEY_RIGHT_CONTROL) || key_down(_app_win, uin.KEY_CTRL)
   drag_opts["screen_axis_x"] = is_dict(pick) ? float(pick.get("screen_axis_x", 0.0)) : 0.0
   drag_opts["screen_axis_y"] = is_dict(pick) ? float(pick.get("screen_axis_y", 0.0)) : 0.0
   drag_opts["axis_world_per_pixel"] = is_dict(pick) ? float(pick.get("screen_world_per_pixel", 0.0)) : 0.0
   drag_opts["drag_world_per_pixel"] = drag_wpp
   drag_opts["drag_right_x"] = float(drag_basis.get("right_x", 1.0))
   drag_opts["drag_right_y"] = float(drag_basis.get("right_y", 0.0))
   drag_opts["drag_right_z"] = float(drag_basis.get("right_z", 0.0))
   drag_opts["drag_up_x"] = float(drag_basis.get("up_x", 0.0))
   drag_opts["drag_up_y"] = float(drag_basis.get("up_y", 1.0))
   drag_opts["drag_up_z"] = float(drag_basis.get("up_z", 0.0))
   drag_opts["axis_ray_ok"] = false
   drag_opts["axis_coord_start"] = 0.0
   drag_opts["axis_world_delta_ok"] = false
   drag_opts["axis_world_delta"] = 0.0
   drag_opts["ray_world_delta_ok"] = false
   drag_opts["ray_start_x"] = 0.0
   drag_opts["ray_start_y"] = 0.0
   drag_opts["ray_start_z"] = 0.0
   drag_opts["ray_plane_nx"] = 0.0
   drag_opts["ray_plane_ny"] = 0.0
   drag_opts["ray_plane_nz"] = 0.0
   drag_opts["ray_world_dx"] = 0.0
   drag_opts["ray_world_dy"] = 0.0
   drag_opts["ray_world_dz"] = 0.0
   def history_before=active_scene.get("undo",[])
   def redo_before=active_scene.get("redo",[])
   if idx<0 { commands.remember(active_scene) }
   def source=placement.values(active_scene,idx)
   _scene_drag_state = scene_engine.scene_drag_begin_state(source, x, y, _gizmo_mode, drag_opts)
   _scene_drag_state["part_index"]=idx
   if idx>=0 {
      def stage={}
      for key in dict_keys(source) { stage[key]=source.get(key) }
      _scene_drag_state["part_stage"]=stage
      _scene_drag_state["part_group"]=viewer_hierarchy.selected_parts()
      _scene_drag_state["part_start"]=active_scene.get("placements",{})
      _scene_drag_state["to_local"]=rmat.mat4_inverse(_active_scene_model_matrix())
   }
   _scene_drag_state["undo_before"]=history_before
   _scene_drag_state["redo_before"]=redo_before
   _scene_drag_state["bounds"] = drag_bounds
   _scene_drag_state["gizmo_bounds"]=gizmo_bounds
   def ray_start = _scene_world_gizmo_axis_drag_coord(_gizmo_axis, x, y, gizmo_bounds)
   if bool(ray_start.get("ok", false)) {
      _scene_drag_state["axis_ray_ok"] = true
      _scene_drag_state["axis_coord_start"] = float(ray_start.get("coord", 0.0))
      _scene_drag_state["ray_start_x"] = float(ray_start.get("wx", 0.0))
      _scene_drag_state["ray_start_y"] = float(ray_start.get("wy", 0.0))
      _scene_drag_state["ray_start_z"] = float(ray_start.get("wz", 0.0))
      _scene_drag_state["ray_plane_nx"] = float(ray_start.get("nx", 0.0))
      _scene_drag_state["ray_plane_ny"] = float(ray_start.get("ny", 0.0))
      _scene_drag_state["ray_plane_nz"] = float(ray_start.get("nz", 0.0))
   }
   _scene_drag_active = bool(_scene_drag_state.get("active", false))
   _scene_drag_mode = int(_scene_drag_state.get("mode", _gizmo_mode))
   def _discard_drag_begin_trace = _app_input_trace(
      "drag begin x=" + to_str(x) + " y=" + to_str(y) +
      " mode=" + to_str(_scene_drag_mode) +
      " axis=" + to_str(_gizmo_axis) +
      " pick_hit=" + to_str(is_dict(pick) ? bool(pick.get("hit", false)) : false) +
      " screen_axis=(" + to_str(_scene_drag_state.get("screen_axis_x", 0.0)) + "," + to_str(_scene_drag_state.get("screen_axis_y", 0.0)) + ")" +
      " axis_wpp=" + to_str(_scene_drag_state.get("axis_world_per_pixel", 0.0)) +
      " axis_ray_ok=" + to_str(_scene_drag_state.get("axis_ray_ok", false)) +
      " axis_coord_start=" + to_str(_scene_drag_state.get("axis_coord_start", 0.0)) +
      " active=" + to_str(_scene_drag_active)
   )
   _selection_overlay_clear_rects()
   _rmb_look_active = false
   _viewport_fly=false
   _clear_pending_left_look()
   _clear_mouse_look_state()
   _scene_drag_active
}

fn _scene_drag_update(x, y) bool {
   if !_scene_drag_active || !_scene_editor_tools_enabled() || !is_dict(active_scene) || !show_scene {
      if _scene_drag_active { _scene_drag_end() }
      return false
   }
   ;; Use the axis captured at mouse-down. Do not reread _gizmo_axis here:
   ;; center/free drags must remain free, and axis drags must remain locked.
   def drag_axis = int(_scene_drag_state.get("axis", 0))
   ;; Movement is computed from the frozen mouse-down camera basis and
   ;; projected axis tangent stored in _scene_drag_state.  Do not raycast on
   ;; every mouse move: shallow ray/axis intersections jump between solutions
   ;; and were the source of flickery, camera-dependent gizmo motion.
   _scene_drag_state["precise"] = _gizmo_precise || _move_shift || key_down(_app_win, uin.KEY_LEFT_SHIFT) || key_down(_app_win, uin.KEY_RIGHT_SHIFT) || key_down(_app_win, uin.KEY_SHIFT)
   _scene_drag_state["snap"] = _gizmo_snap || key_down(_app_win, uin.KEY_LEFT_CONTROL) || key_down(_app_win, uin.KEY_RIGHT_CONTROL) || key_down(_app_win, uin.KEY_CTRL)
   def drag_bounds = _scene_drag_state.get("bounds", _scene_selection_bounds())
   if int(_scene_drag_state.get("mode", 0)) == 0 {
      def pn = [
         float(_scene_drag_state.get("ray_plane_nx", 0.0)),
         float(_scene_drag_state.get("ray_plane_ny", 0.0)),
         float(_scene_drag_state.get("ray_plane_nz", 0.0))
      ]
      def ray_now = _scene_world_gizmo_axis_drag_coord(drag_axis, x, y, _scene_drag_state.get("gizmo_bounds",drag_bounds), pn)
      def ray_ok = bool(_scene_drag_state.get("axis_ray_ok", false)) && bool(ray_now.get("ok", false))
      _scene_drag_state["ray_update_ok"] = ray_ok
      ;; Do not leave stale ray-derived deltas live after a failed intersection.
      ;; A single bad mouse event used to reuse the previous world delta while
      ;; last_x/last_y advanced, which looked like flicker/backtracking.
      _scene_drag_state["axis_world_delta_ok"] = false
      _scene_drag_state["ray_world_delta_ok"] = false
      if ray_ok {
         if drag_axis > 0 {
            _scene_drag_state["axis_world_delta_ok"] = true
            _scene_drag_state["axis_world_delta"] = float(ray_now.get("coord", 0.0)) - float(_scene_drag_state.get("axis_coord_start", 0.0))
            _scene_drag_state["axis_coord_now"] = float(ray_now.get("coord", 0.0))
         } else {
            _scene_drag_state["ray_world_delta_ok"] = true
            _scene_drag_state["ray_world_dx"] = float(ray_now.get("wx", 0.0)) - float(_scene_drag_state.get("ray_start_x", 0.0))
            _scene_drag_state["ray_world_dy"] = float(ray_now.get("wy", 0.0)) - float(_scene_drag_state.get("ray_start_y", 0.0))
            _scene_drag_state["ray_world_dz"] = float(ray_now.get("wz", 0.0)) - float(_scene_drag_state.get("ray_start_z", 0.0))
         }
      }
   }
   def int idx=int(_scene_drag_state.get("part_index",-1))
   def stage=idx>=0 ? _scene_drag_state["part_stage"] : active_scene
   _scene_drag_state = scene_engine.scene_drag_apply(stage, _scene_drag_state, x, y, _h_yaw, drag_bounds, _cam_px, _cam_py, _cam_pz, _cam_fov, _h_pch)
   def _discard_drag_update_trace = _app_input_trace(
      "drag update x=" + to_str(x) + " y=" + to_str(y) +
      " axis=" + to_str(drag_axis) +
      " mode=" + to_str(_scene_drag_state.get("mode", 0)) +
      " ray_start_ok=" + to_str(_scene_drag_state.get("axis_ray_ok", false)) +
      " ray_update_ok=" + to_str(_scene_drag_state.get("ray_update_ok", false)) +
      " axis_src=" + to_str(_scene_drag_state.get("drag_axis_source", "")) +
      " axis_delta=" + to_str(_scene_drag_state.get("drag_axis_delta", 0.0)) +
      " axis_coord_start=" + to_str(_scene_drag_state.get("axis_coord_start", 0.0)) +
      " axis_coord_now=" + to_str(_scene_drag_state.get("axis_coord_now", 0.0)) +
      " plane=(" + to_str(_scene_drag_state.get("ray_plane_nx", 0.0)) + "," + to_str(_scene_drag_state.get("ray_plane_ny", 0.0)) + "," + to_str(_scene_drag_state.get("ray_plane_nz", 0.0)) + ")" +
      " screen_axis=(" + to_str(_scene_drag_state.get("screen_axis_x", 0.0)) + "," + to_str(_scene_drag_state.get("screen_axis_y", 0.0)) + ")" +
      " vec_src=" + to_str(_scene_drag_state.get("drag_vec_source", "")) +
      " vec=(" + to_str(_scene_drag_state.get("drag_vec_dx", 0.0)) + "," + to_str(_scene_drag_state.get("drag_vec_dy", 0.0)) + "," + to_str(_scene_drag_state.get("drag_vec_dz", 0.0)) + ")" +
      " ok=" + to_str(_scene_drag_state.get("ok", false)) +
      " changed=" + to_str(_scene_drag_state.get("changed", false)) +
      " edit_t=(" + to_str(active_scene.get("edit_tx", 0.0)) + "," + to_str(active_scene.get("edit_ty", 0.0)) + "," + to_str(active_scene.get("edit_tz", 0.0)) + ")"
   )
   if !bool(_scene_drag_state.get("ok", false)) { return false }
   if bool(_scene_drag_state.get("changed", false)) {
      if idx>=0 {
         if int(_scene_drag_state["mode"])==0 {
            ;; Drag rays give world-space deltas. Undo the parent rotation
            ;; and scale before saving offsets in the part's scene frame.
            def inverse=_scene_drag_state["to_local"]
            if is_list(inverse) && inverse.len==18 {
               def st=_scene_drag_state
               def delta=rmat.mat4_mul_vec4(inverse,[float(stage.get("edit_tx",0.0))-float(st["start_tx"]),
                     float(stage.get("edit_ty",0.0))-float(st["start_ty"]),float(stage.get("edit_tz",0.0))-float(st["start_tz"]),0.0])
               stage["edit_tx"]=float(st["start_tx"])+float(delta[0])
               stage["edit_ty"]=float(st["start_ty"])+float(delta[1])
               stage["edit_tz"]=float(st["start_tz"])+float(delta[2])
            }
         }
         if !commands.edit_group(active_scene,idx,_scene_drag_state["part_group"],stage,
            !_scene_drag_state.get("part_applied",false),_scene_drag_state["part_start"]) { return false }
         _scene_drag_state["part_applied"]=true
      }
      active_scene["placement_status"]=""
      _scene_selection_bounds_cache_clear()
      _scene_transform_redraw(2)
   }
   true
}

fn _scene_drag_end() bool {
   if !_scene_drag_active {
      return false
   }
   _scene_drag_state["active"] = false
   _scene_drag_active = false
   _scene_drag_mode = _gizmo_mode
   _clear_mouse_look_state()
   _invalidate_chrome_frame(2)
   true
}

fn _scene_drag_cancel() bool {
   if !_scene_drag_active || !is_dict(active_scene) { return false }
   def undo_before=_scene_drag_state.get("undo_before",[])
   def redo_before=_scene_drag_state.get("redo_before",[])
   def changed=int(_scene_drag_state.get("part_index",-1))<0 || _scene_drag_state.get("part_applied",false)
   _scene_drag_end()
   if !changed { return true }
   _=commands.restore(active_scene,false)
   ;; A canceled preview is not a committed edit or an undo step.
   active_scene["undo"]=undo_before
   active_scene["redo"]=redo_before
   _scene_selection_bounds_cache_clear()
   _scene_transform_redraw(2)
   true
}

fn _apply_scene_fit_transform(mesh) {
   scene_engine.scene_fit_transform_into(mesh, M_SP, M_PT, M_PS)
}

fn _trace_fit_camera_apply(any mesh, f64 fit_cam_x, f64 fit_cam_y, f64 fit_cam_z, f64 sane_cam_x, f64 sane_cam_y, f64 sane_cam_z,
   f64 sane_target_x, f64 sane_target_y, f64 sane_target_z, f64 min_x, f64 min_y, f64 min_z, f64 max_x, f64 max_y, f64 max_z,
   bool force_dump_pose, str fit_branch, f64 fit_cam_yaw, f64 fit_cam_pitch, f64 applied_fov) bool {
   if ui_profile.env_truthy_cached("NY_GLTF_MODEL_DEBUG") || ui_profile.env_truthy_cached("NY_UI_FITCAM_TRACE") {
      def fit_trace_line = "[ui] fitcam apply: name=" + _loaded_scene_name +
      " " + ui_app.app_vec3_text("source_cam", fit_cam_x, fit_cam_y, fit_cam_z) +
      " " + ui_app.app_vec3_text("applied_cam", sane_cam_x, sane_cam_y, sane_cam_z) +
      " " + ui_app.app_vec3_text("target", sane_target_x, sane_target_y, sane_target_z) +
      " " + ui_app.app_vec3_text("bounds_min", min_x, min_y, min_z) +
      " " + ui_app.app_vec3_text("bounds_max", max_x, max_y, max_z) +
      " fit_applied=" + to_str(scene_engine.scene_mesh_bool(mesh, "fit_applied", false)) +
      " gpu_baked=" + to_str(scene_engine.scene_mesh_bool(mesh, "gpu_model_baked", false)) +
      " dump_pose=" + to_str(ui_profile.dump_pose_enabled(_auto_dump_enabled, _cli_dump_requested, _batch_dump_enabled(), _gui_dump_suite_active, _gui_probe_mode_enabled())) +
      " auto_dump=" + to_str(_auto_dump_enabled) +
      " auto_env=" + to_str(ui_profile.env_truthy_cached("NYTRIX_AUTO_DUMP")) +
      " gui_probe=" + to_str(_gui_probe_mode_enabled()) +
      " force_dump=" + to_str(force_dump_pose) +
      " branch=" + fit_branch +
      " yaw=" + to_str(fit_cam_yaw) + " pitch=" + to_str(fit_cam_pitch) + " fov=" + to_str(applied_fov)
      def _discard_trace_log = terminal.log(fit_trace_line)
      if ui_profile.env_truthy_cached("NY_UI_FITCAM_TRACE") { print(fit_trace_line) }
   }
   true
}

fn _commit_fit_camera_state(f64 sane_cam_x, f64 sane_cam_y, f64 sane_cam_z, f64 fit_cam_yaw, f64 fit_cam_pitch, f64 applied_fov) {
   camthreed[0] = sane_cam_x
   camthreed[1] = sane_cam_y
   camthreed[2] = sane_cam_z
   camthreed[3] = 0.0
   camthreed[4] = 0.0
   camthreed[5] = 0.0
   camthreed[6] = fit_cam_yaw
   camthreed[7] = fit_cam_pitch
   camthreed[8] = fit_cam_yaw
   camthreed[9] = fit_cam_pitch
   if applied_fov >= 15.0 && applied_fov <= 120.0 {
      camthreed[16] = applied_fov
      camera.set_fov(camthreed, applied_fov)
   }
   camera.reset_motion(camthreed)
   _cam_fov_target, _cam_fov_eased = -1.0, -1.0
   ;; Commit both representations from the same authoritative pose.
   _cam_px = sane_cam_x
   _cam_py = sane_cam_y
   _cam_pz = sane_cam_z
   _vx, _vy, _vz = 0.0, 0.0, 0.0
   _spdx, _spdy, _spd_z = 0.0, 0.0, 0.0
   _h_yaw, _h_pch = fit_cam_yaw, fit_cam_pitch
   _target_yaw, _target_pch = fit_cam_yaw, fit_cam_pitch
   if applied_fov >= 15.0 && applied_fov <= 120.0 { _cam_fov = applied_fov }
   _cam_px_cache, _cam_py_cache, _cam_pz_cache = sane_cam_x, sane_cam_y, sane_cam_z
   _proj_dirty = true
   true
}

fn _init_scene_cameras(dict mesh) {
   detail.release()
   voxel_edit.release()
   preview.release()
   bind(mesh)
   _edit_pointer=[]
   _nav_drag = {}
   _orbit_radius = 4.0
   _orbit_radius_dirty = false
   viewer_hierarchy.reset_selection()
   _shots = shots.catalog(mesh.get("gltf_data", 0), mesh.get("camera_instances", 0))
   _shot = -1
   _authored_lens = false
   _view_direction = ""
   _shot_roll = 0.0
   _shot_near = 0.1
   _shot_far = 1000.0
}

fn _save_camera_copy(str destination="") bool {
   if !_active_scene_valid() { return false }
   mut state = {"x": _cam_px, "y": _cam_py, "z": _cam_pz, "yaw": _h_yaw, "pitch": _h_pch,
      "roll": _shot_roll, "aspect": _camera_view_aspect(), "fov": _cam_fov,
      "near": _shot_near, "far": _shot_far, "zoom": _ortho_zoom}
   state["ortho"] = is_ortho
   def path = shots.save(active_scene, _shots, state, destination)
   def msg = path.len > 0 ? "Saved camera to " + path : "Camera export failed. Use a new sibling path with the original extension."
   terminal.log(msg)
   print("[viewer] " + msg)
   path.len > 0
}

fn _select_shot(int index, bool announce=true) bool {
   def views = _shots.get("views", [])
   if !is_dict(active_scene) || index < 0 || index >= views.len { return false }
   def view = camera.gltf_pose(active_scene, views.get(index), _camera_view_aspect())
   def shot_node = int(views.get(index).get("node_idx",-1))
   def nodes = active_scene.get("gltf_data",{}).get("gltf",{}).get("nodes",[])
   def distance = float(nodes.get(shot_node,{}).get("extras",{}).get("focusDistance",4.0))
   if !view.contains("x") { return false }
   if active_scene.get("physics",{}).get("walk",false) { _physics_command("fly") }
   _app_release_pointer_ownership("recall camera")
   _nav_drag = {}
   def radius=distance * float(active_scene.get("fit_scale",1.0))
   _orbit_radius = is_nan(radius) || is_inf(radius) ? 4.0 : clamp(radius,0.05,10000.0)
   _orbit_radius_dirty = false
   _shot = index
   _authored_lens = true
   _view_direction = ""
   is_ortho = bool(view.get("ortho", false))
   if is_ortho { _ortho_zoom = float(view.get("zoom")) }
   _shot_roll = float(view.get("roll", 0.0))
   _shot_near = float(view.get("near"))
   _shot_far = float(view.get("far"))
   _commit_fit_camera_state(view.get("x"), view.get("y"), view.get("z"), view.get("yaw"), view.get("pitch"), view.get("fov"))
   if ui_profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] lens",view.get("fov"),camthreed.get(16),_cam_fov) }
   _invalidate_chrome_frame(3)
   if announce {
      def msg = "Camera " + to_str(index + 1) + " / " + to_str(views.len) + "   " + to_str(_shots.get("names").get(index))
      terminal.log(msg)
      print("[viewer] " + msg)
   }
   true
}

fn _leave_saved_view() bool {
   def changed=_shot>=0 || _view_direction.len>0
   _shot=-1
   _view_direction=""
   if changed { _invalidate_chrome_frame(2) }
   changed
}

fn _set_view_direction(str direction) bool {
   if !_active_scene_valid() || !is_list(camthreed) || camthreed.len<20 { return false }
   def angles=navigation.direction_angles(direction)
   if angles.len!=2 { return false }
   def view=navigation.axis_view(camthreed,_orbit_radius,direction)
   if view.len!=5 { return false }
   _app_release_pointer_ownership("axis view")
   _leave_saved_view()
   _shot_roll=0.0
   _view_direction=direction
   _commit_fit_camera_state(view[0],view[1],view[2],view[3],view[4],_cam_fov)
   _sync_projection_from_camera()
   if taa.requested() { taa.invalidate() }
   _invalidate_chrome_frame(3)
   true
}

fn _apply_scene_fit_camera(mesh) {
   if _select_shot(int(_shots.get("initial", -1)), false) { return true }
   _shot = -1
   _authored_lens = false
   _view_direction = ""
   _shot_roll = 0.0
   _shot_near = 0.1
   _shot_far = 1000.0
   if !is_dict(mesh) || !camthreed {
      return false
   }
   def dump_pose = ui_profile.dump_pose_enabled(_auto_dump_enabled, _cli_dump_requested, _batch_dump_enabled(), _gui_dump_suite_active, _gui_probe_mode_enabled())
   mut dict fit_opts = dict(11)
   fit_opts["dump_pose"] = dump_pose
   fit_opts["wide_mode"] = _batch_dump_enabled() || _proof_dump_active()
   fit_opts["win_w"] = _win_w
   fit_opts["win_h"] = _win_h
   fit_opts["cam_x"] = _cam_slot_num(0, 0.0)
   fit_opts["cam_y"] = _cam_slot_num(1, 0.0)
   fit_opts["cam_z"] = _cam_slot_num(2, 0.0)
   fit_opts["cam_yaw"] = _cam_slot_num(6, 0.0)
   fit_opts["cam_pitch"] = _cam_slot_num(7, 0.0)
   fit_opts["cam_fov"] = _fit_base_fov()
   def st = camera.fit_scene_state(mesh, fit_opts)
   if !is_dict(st) || !st.contains("cam_x") { return false }
   _trace_fit_camera_apply(mesh, float(st.get("fit_cam_x", 0.0)), float(st.get("fit_cam_y", 0.0)), float(st.get("fit_cam_z", 0.0)),
      float(st.get("cam_x", 0.0)), float(st.get("cam_y", 0.0)), float(st.get("cam_z", 0.0)),
      float(st.get("target_x", 0.0)), float(st.get("target_y", 0.0)), float(st.get("target_z", 0.0)),
      float(st.get("min_x", 0.0)), float(st.get("min_y", 0.0)), float(st.get("min_z", 0.0)),
      float(st.get("max_x", 0.0)), float(st.get("max_y", 0.0)), float(st.get("max_z", 0.0)),
      bool(st.get("force_dump_pose", false)), to_str(st.get("branch", "default")),
      float(st.get("yaw", 0.0)), float(st.get("pitch", 0.0)), float(st.get("fov", _cam_fov)))
   _commit_fit_camera_state(float(st.get("cam_x", 0.0)), float(st.get("cam_y", 0.0)), float(st.get("cam_z", 0.0)),
      float(st.get("yaw", 0.0)), float(st.get("pitch", 0.0)), float(st.get("fov", _cam_fov)))
   ;; A default radius of four units makes the fitted 72-unit scene orbit,
   ;; pan and dolly around a point immediately in front of the camera.
   _orbit_radius=navigation.focus_radius(camthreed,[float(st.get("target_x",0.0)),
         float(st.get("target_y",0.0)),float(st.get("target_z",0.0))],_orbit_radius)
   _orbit_radius_dirty=false
   true
}

fn _cmd_autofit(log_result=true) {
   if !_active_scene_valid() {
      if log_result && (_loaded_scene_name.len > 0 || show_scene || _cli_scene_requested) {
         terminal.log("ERROR: no active scene")
      }
      return false
   }
   def fitted_scene = scene_engine.scene_apply_fit(active_scene)
   if camera.fit_camera_sane(fitted_scene) {
      active_scene = fitted_scene
   } elif ui_profile.env_truthy_cached("NY_GLTF_MODEL_DEBUG") {
      terminal.log("[ui] autofit rejected invalid scene fit; preserving loader camera")
   }
   if ui_profile.env_truthy_cached("NY_GLTF_MODEL_DEBUG") {
      terminal.log("[ui] autofit mesh: baked=" + to_str(bool(active_scene.get("gpu_model_baked", false))) +
         " fit_applied=" + to_str(bool(active_scene.get("fit_applied", false))) +
         " fit_scale=" + to_str(float(active_scene.get("fit_scale", 1.0))) +
         " cam=(" + to_str(float(active_scene.get("fit_cam_x", 0.0))) + "," +
         to_str(float(active_scene.get("fit_cam_y", 0.0))) + "," +
         to_str(float(active_scene.get("fit_cam_z", 0.0))) + ")")
   }
   _apply_scene_fit_transform(active_scene)
   _apply_scene_fit_camera(active_scene)
   _scene_selection_bounds_cache_update()
   if log_result {
      terminal.log("autofit: " + _loaded_scene_name)
   }
   true
}

fn _frame_viewport_selection(bool root=false) bool {
   if !_active_scene_valid() { return false }
   mut b=_scene_selection_bounds()
   def idx=viewer_hierarchy.selected_part()
   if !root && idx>=0 && !_scene_selected {
      def part=mesh_selection.group_bounds(active_scene,_active_scene_model_matrix(),viewer_hierarchy.selected_parts())
      if part.len==6 { b=part }
   }
   if b.len!=6 { return _cmd_lookat(true) }
   def cx=(float(b[0])+float(b[3]))*0.5
   def cy=(float(b[1])+float(b[4]))*0.5
   def cz=(float(b[2])+float(b[5]))*0.5
   def sx=max(0.01,float(b[3])-float(b[0]))
   def sy=max(0.01,float(b[4])-float(b[1]))
   def sz=max(0.01,float(b[5])-float(b[2]))
   def aspect=_camera_view_aspect()
   def pose=camera.fit_bounds_pose(cx,cy,cz,sx,sy,sz,_cam_fov,aspect,_h_yaw,_h_pch,1.12)
   def x=float(pose.get("x",_cam_px)),y=float(pose.get("y",_cam_py)),z=float(pose.get("z",_cam_pz))
   _app_release_pointer_ownership("frame selection")
   _leave_saved_view()
   _shot_roll=0.0
   _orbit_radius=clamp(sqrt((x-cx)*(x-cx)+(y-cy)*(y-cy)+(z-cz)*(z-cz)),0.05,10000.0)
   _orbit_radius_dirty=false
   if is_ortho { _ortho_zoom=max(sqrt(sx*sx+sy*sy+sz*sz)*0.56,max(sx,sz)*0.56/max(0.1,aspect)) }
   _commit_fit_camera_state(x,y,z,float(pose.get("yaw",_h_yaw)),float(pose.get("pitch",_h_pch)),_cam_fov)
   _sync_projection_from_camera()
   _static_world_redraw(3)
   true
}

fn _cmd_lookat(log_result=true) {
   if !_active_scene_valid() {
      if log_result && (_loaded_scene_name.len > 0 || show_scene || _cli_scene_requested) {
         terminal.log("ERROR: no active scene")
      }
      return false
   }
   _apply_scene_fit_camera(active_scene)
   _scene_selection_bounds_cache_update()
   if log_result {
      terminal.log("lookat: " + _loaded_scene_name)
   }
   true
}

fn _batch_fit_panel_view() bool {
   ;; The dock projection preserves vertical FOV inside the clear opening.
   if !_batch_panel_fit_pending || !_batch_dump_enabled() || !_active_scene_valid() { return false }
   if !_gui_dock_ready || _win_w <= 0.0 || _win_h <= 0.0 { return false }
   def rect = gui.dock_spacer_rect("engine", "@viewport")
   if rect.len < 4 { return false }
   _batch_panel_fit_pending = false
   def f64 w = float(rect.get(2, _win_w))
   def f64 h = float(rect.get(3, _win_h))
   if w < 1.0 || h < 1.0 { return false }
   def f64 fov = _cam_slot_num(16, _cam_fov)
   def b = camera.mesh_fit_center_span(active_scene)
   def f64 tx, ty, tz = float(b.get(6, 0.0)), float(b.get(7, 0.0)), float(b.get(8, 0.0))
   def f64 yaw, pitch = _cam_slot_num(6, 0.0), _cam_slot_num(7, 0.0)
   def pose = camera.fit_bounds_pose(tx, ty, tz, float(b.get(9, 0.001)), float(b.get(10, 0.001)), float(b.get(11, 0.001)), fov, w / h, yaw, pitch, 1.08)
   mut f64 fit_dist_scale = 1.0
   def fit_dist_scale_text = common.env_trim("NY_UI_BATCH_FIT_DIST_SCALE")
   if fit_dist_scale_text.len > 0 { fit_dist_scale = float(clamp(atof(fit_dist_scale_text), 0.1, 4.0)) }
   def f64 pose_dx = atof(to_str(pose.get("x", tx))) - tx
   def f64 pose_dy = atof(to_str(pose.get("y", ty))) - ty
   def f64 pose_dz = atof(to_str(pose.get("z", tz))) - tz
   def f64 dx = pose_dx * fit_dist_scale
   def f64 dy = pose_dy * fit_dist_scale
   def f64 dz = pose_dz * fit_dist_scale
   def f64 px = tx + dx
   def f64 py = ty + dy
   def f64 pz = tz + dz
   def f64 ox = atof(to_str(_cam_slot_num(0, 0.0))) - tx
   def f64 oy = atof(to_str(_cam_slot_num(1, 0.0))) - ty
   def f64 oz = atof(to_str(_cam_slot_num(2, 0.0))) - tz
   def f64 desired_dist2 = dx * dx + dy * dy + dz * dz
   def f64 current_dist2 = ox * ox + oy * oy + oz * oz
   def f64 dist2_delta = desired_dist2 - current_dist2
   def f64 dist2_abs = dist2_delta < 0.0 ? 0.0 - dist2_delta : dist2_delta
   def f64 dist2_tolerance_raw = current_dist2 * 0.01
   def f64 dist2_tolerance = dist2_tolerance_raw > 0.01 ? dist2_tolerance_raw : 0.01
   ;; Fit in both directions. Previously this only backed the camera away
   ;; when a dock clipped the model; source cameras that started too far away
   ;; left small models occupying a fraction of the viewport.
   if dist2_abs <= dist2_tolerance { return false }
   _commit_fit_camera_state(px, py, pz, yaw, pitch, fov)
   _invalidate_chrome_frame(2)
   _batch_dump_wait_frames = max(_batch_dump_wait_frames, 2)
   _batch_perf_frames = 0
   if ui_profile.env_truthy_cached("NY_UI_FITCAM_TRACE") {
      print("[ui:batch:panel-fit] " + _loaded_scene_name + " rect=" + to_str(rect) + " fit_dist_scale=" + to_str(fit_dist_scale) + " camera=" + to_str([px, py, pz]))
   }
   true
}

fn _startup_exec_post_load_cmds() {
   ;; Nothing has been shown yet, so a debug view starts without its sweep.
   _sweep_turn=true
   _startup_exec_env_var("NY_UI_POST_LOAD_CMD", "post")
   mut i = 0
   while i < _cli_post_load_cmds.len {
      _startup_exec_line(_cli_post_load_cmds.get(i, ""), "post")
      i += 1
   }
   _sweep_turn=false
}

fn _sync_window_size_from_live() {
   if !_app_win {
      return false
   }
   def fsz = win_native.get_framebuffer_size(id(_app_win))
   mut live_w, live_h = float(fsz.get(0, _win_w)), float(fsz.get(1, _win_h))
   if live_w <= 0.0 || live_h <= 0.0 {
      def wsz = size(_app_win)
      live_w, live_h = float(wsz.get(0, _win_w)), float(wsz.get(1, _win_h))
   }
   if live_w <= 0.0 || live_h <= 0.0 {
      return false
   }
   if live_w == _win_w && live_h == _win_h {
      return false
   }
   _win_w, _win_h = live_w, live_h
   _gui_layout_dirty = true
   _gui_layout_warm_frames = 3
   _proj_dirty = true
   _cross_cx_last = -9e9
   _cross_cy_last = -9e9
   set_win_size(int(_win_w), int(_win_h))
   if !ui_profile.headless_enabled() && !_term_open && !_scene_loading_input_guard_active() && _intended_cursor_mode == CURSOR_DISABLED {
      center_cursor(_app_win)
   }
   true
}

fn _sync_anim_state_from_scene(mesh) {
   def _discard_anim_guard_sync = _anim_update_guard_reset()
   if !is_dict(mesh) {
      _anim_gltf_data = nil
      _anim_count = 0
      _anim_duration = 0.0
      _skin_count = 0
      _morph_target_count = 0
   } else {
      _anim_gltf_data = mesh.get("gltf_data", 0)
      mesh["timeline"] = timeline.catalog(_anim_gltf_data)
      _anim_count = scene_engine.scene_mesh_int(mesh, "anim_count", 0)
      _anim_duration = scene_engine.scene_mesh_num(mesh, "anim_duration", 0.0)
      _skin_count = scene_engine.scene_mesh_int(mesh, "skin_count", 0)
      _morph_target_count = scene_engine.scene_mesh_int(mesh, "morph_target_count", 0)
   }
   if _anim_count > 1 {
      _anim_idx = -1
   } else {
      _anim_idx = 0
   }
   _anim_time = 0.0
   _anim_speed = 1.0
   mut autoplay = false
   if ui_profile.env_present_cached("NY_GLTF_AUTOPLAY") {
      autoplay = ui_profile.env_toggle_cached("NY_GLTF_AUTOPLAY", false)
   } else {
      autoplay = !_batch_dump_enabled() && !_gui_dump_suite_active
   }
   _anim_enabled = (_anim_count > 0 && is_dict(_anim_gltf_data) && autoplay)
   if _anim_enabled && _anim_duration > 0.0001 {
      def raw_pose_frac = ui_profile.env_trim_cached("NY_GLTF_AUTOPLAY_POSE_FRACTION")
      ;; Interactive autoplay starts from the clip start.  A mid-clip default is
      ;; useful for deterministic screenshots but misleading for live playback.
      ;; Use NY_GLTF_AUTOPLAY_POSE_FRACTION only for an explicit custom offset.
      mut f64 pose_frac = raw_pose_frac.len > 0 ? float(str.atof(raw_pose_frac)) : 0.0
      if is_nan(pose_frac) || is_inf(pose_frac) { pose_frac = 0.0 }
      pose_frac = float(clamp(pose_frac, 0.0, 1.0))
      _anim_time = _anim_duration * pose_frac
   }
   if is_dict(mesh) {
      mesh["anim_playing"] = _anim_enabled
      mesh["anim_idx"] = _anim_idx
      mesh["anim_time"] = _anim_time
      mesh["merged_duration"] = _anim_duration
      mesh["anim_duration"] = _anim_duration
      ;; False means normal autoplay may use the renderer clock until the frame
      ;; update driver writes an explicit sampled time. Setting this true at load
      ;; freezes draw-side sampling at t=0 when the simple update path is used.
      mesh["anim_time_override"] = false
      if _anim_enabled {
         mesh["static_pose_gpu_ready"] = false
         mesh["parts_model_baked"] = false
         mesh["gpu_model_baked"] = false
         ;; Prime the first visible frame with the same sampled hierarchy that
         ;; the frame loop will use. Otherwise the load command can show a
         ;; partially posed/cached scene until the next update tick.
         def posed_mesh = scene_engine.apply_gltf_animation(mesh, _anim_idx, _anim_time)
         if to_int(mesh) == to_int(active_scene) { active_scene = posed_mesh }
      }
   }
}

fn _clear_anim_state() {
   def _discard_anim_guard_clear = _anim_update_guard_reset()
   _anim_enabled = false
   _anim_gltf_data = nil
   _anim_count = 0
   _anim_duration = 0.0
   _anim_time = 0.0
   _anim_idx = 0
   _skin_count = 0
   _morph_target_count = 0
   if is_dict(active_scene) { active_scene["anim_playing"] = false }
}

fn _sync_scene_anim_playing_flag() bool {
   if is_dict(active_scene) {
      active_scene["anim_playing"] = _anim_enabled
      if _anim_enabled {
         active_scene["static_pose_gpu_ready"] = false
         scene_engine.scene_fast_reset(active_scene)
      }
   }
   true
}

fn _anim_select(idx, play=false, label="switched to") {
   if _anim_count <= 0 || idx < 0 || idx >= _anim_count {
      return false
   }
   _anim_idx = idx
   _anim_time = 0.0
   def _discard_anim_guard_select = _anim_update_guard_reset()
   def ainfo = gltf.gltf_animation_info(_anim_gltf_data, _anim_idx)
   _anim_duration = float(ainfo.get("duration", 0.0))
   if play {
      _anim_enabled = true
   }
   ;; Only explicit clip changes recall the authored study. Autoplay and
   ;; seeking must preserve the visitor's current view.
   def int shot=shots.for_clip(_shots,_anim_gltf_data,idx)
   if shot>=0 { _select_shot(shot) }
   terminal.log("[anim] " + label + " #" + to_str(_anim_idx) + " dur=" + to_str(_anim_duration) + "s")
   true
}

fn init(any app=0) {
   "Initialize model catalogs and scene runtime caches."
   _refresh_model_catalog()
}

fn update(any app=0, dt=0.0) {
   "Advance scene runtime state for one frame."
   _process_gui_scene_requests()
   _batch_dump_update_anim_fast(dt)
}

fn load_model(any app=0, name="") {
   "Load a model by catalog name through the shared UI runtime."
   _gui_activate_model_name(name)
}

fn _draw_infinite_world_grid(cam_px, cam_pz, include_axes=false, bool include_grid=true) {
   ;; Widths are world units. Scenes are fitted to roughly 72 units and viewed
   ;; from about 100, where 0.16 is close to one pixel at a 60 degree view.
   ;; Workspace grid controls drive the real world grid; fine lines and
   ;; major lines share the same origin so axes cross at the model origin.
   def fine_cell = max(1.0, float(_gui_workspace_grid))
   def major_cell = fine_cell * float(max(2, _gui_workspace_major))
   def fine_span = max(16, int(ceil(640.0 / fine_cell)))
   def major_span = max(8, int(ceil(1536.0 / major_cell)))
   def line_w, major_w = 0.16, 0.26
   def gx, gz = floor(cam_px / fine_cell) * fine_cell, floor(cam_pz / fine_cell) * fine_cell
   def mx, mz = floor(cam_px / major_cell) * major_cell, floor(cam_pz / major_cell) * major_cell
   def trace_grid = ui_profile.group_trace_enabled()
   if trace_grid { ui_profile.print_text("[ui:grid] matrix.before") }
   M_PR = rmat.mat4_translate_into(gx, 0.0, gz, M_PR)
   if trace_grid { ui_profile.print_text("[ui:grid] matrix.after") }
   gfx.set_model_matrix(M_PR)
   if trace_grid { ui_profile.print_text("[ui:grid] pair.before") }
   def fine_ink=gui.theme_color_alpha("text_faint",0.17)
   def major_ink=gui.theme_color_alpha("text_dim",0.34)
   if include_grid { draw_grid_pair(
         fine_span, fine_cell, fine_ink, fine_ink, line_w,
         major_span, major_cell, major_ink, major_ink, major_w,
         mx - gx, mz - gz, true
      ) }
   if trace_grid { ui_profile.print_text("[ui:grid] pair.after") }
   if include_axes {
      def ax, ay, az = 0.0 - gx, 0.035, 0.0 - gz
      def len = max(major_cell * float(major_span), 1536.0)
      ;; All three world axes have the same extent. The Y axis is a full
      ;; vertical reference rather than a short origin marker.
      ;; Screen-space lines remain two pixels wide at any distance.
      draw_line_px([ax - len,ay,az], [ax + len,ay,az], gui.theme_axis(0), 2.0)
      draw_line_px([ax,ay - len,az], [ax,ay + len,az], gui.theme_axis(1), 2.0)
      draw_line_px([ax,ay,az - len], [ax,ay,az + len], gui.theme_axis(2), 2.0)
   }
   true
}

fn _scene_pref_cache_update(str name) {
   if _scene_pref_cache_name == name { return }
   def key = str.strip(name)
   if _scene_pref_cache_name == key {
      return
   }
   _scene_pref_cache_name = key
   _scene_pref_studio = gfx.scene_prefers_studio_env(key)
   _scene_pref_neutral = gfx.scene_prefers_neutral_env(key)
   _scene_pref_reflect = gfx.scene_prefers_compare_reflect_env(key)
   _scene_pref_visible = gfx.scene_prefers_compare_visible_env(key)
   _scene_pref_optical = gfx.scene_prefers_optical_spec_env(key)
   _scene_pref_black_visible = gfx.scene_prefers_black_visible_env(key)
}

fn _apply_batch_scene_clear_color(name) {
   if !ui_profile.dump_pose_enabled(_auto_dump_enabled, _cli_dump_requested, _batch_dump_enabled(), _gui_dump_suite_active, _gui_probe_mode_enabled()) {
      return
   }
   APP_BG = [0.000, 0.000, 0.000, 1.0]
   set_clear_color(APP_BG)
   return
}

fn _auto_dump_ready_now() bool {
   if _scene_load_async_active() || _startup_post_load_pending {
      return false
   }
   if _loaded_scene_name.len > 0 && (!is_dict(active_scene) || !show_scene) {
      return false
   }
   true
}

fn _exec_cursor_cmd(line_l) bool {
   if eq(line_l,"view fly") { return _toggle_viewport_fly() }
   if eq(line_l, "cursor lock") {
      _cursor_lock_enabled = true
      _focus_look_suspended = false
      _sync_cursor_state("cmd cursor lock")
      terminal.log("Cursor lock: ON")
      return true
   }
   if eq(line_l, "cursor unlock") {
      _cursor_lock_enabled = false
      _focus_look_suspended = true
      _stop_rmb_look("cmd cursor unlock")
      _sync_cursor_state("cmd cursor unlock")
      terminal.log("Cursor lock: OFF")
      return true
   }
   if eq(line_l, "cursor toggle") || eq(line_l, "cursor") {
      _cursor_lock_enabled = !_cursor_lock_enabled
      _focus_look_suspended = !_cursor_lock_enabled
      if !_cursor_lock_enabled { _stop_rmb_look("cmd cursor toggle") }
      _sync_cursor_state("cmd cursor toggle")
      terminal.log("Cursor lock: " + (_cursor_lock_enabled ? "ON" : "OFF"))
      return true
   }
   false
}

fn _exec_hash_cmd(cmd) bool {
   if !eq(cmd, "hash") {
      return false
   }
   def cp, cr = camera.get_pos(camthreed), camera.get_rot(camthreed)
   def cf = camera.get_fov(camthreed)
   def c_pos = "pos " + to_str(cp.get(0)) + " " + to_str(cp.get(1)) + " " + to_str(cp.get(2))
   def c_rot = "rot " + to_str(cr.get(0)) + " " + to_str(cr.get(1))
   def c_fov = "fov " + to_str(cf)
   terminal.log(c_pos)
   terminal.log(c_rot)
   terminal.log(c_fov)
   if print_to_stdout {
      def _discard_hash_pos = print(c_pos)
      def _discard_hash_rot = print(c_rot)
      def _discard_hash_fov = print(c_fov)
   }
   def fb_hash_line = ui_dump.framebuffer_hash_line()
   if fb_hash_line.len > 0 {
      terminal.log(fb_hash_line)
      if print_to_stdout {
         def _discard_fb_hash = print(fb_hash_line)
      }
   } else {
      terminal.log("ERROR: framebuffer hash unavailable")
   }
   true
}

fn _exec_snapshot_cmd(cmd, line) bool {
   if !eq(cmd, "snapshot") {
      return false
   }
   mut path = ui_dump.path_named("snapshot_" + to_str(int(ticks())) + ".png", _cli_dump_dir)
   def space_idx = str.find(line, " ")
   if space_idx >= 0 {
      path = str.strip(str.str_slice(line, space_idx + 1, line.len))
   }
   if path.len == 0 {
      path = ui_dump.path_named("snapshot_" + to_str(int(ticks())) + ".png", _cli_dump_dir)
   }
   terminal.log(_snapshot_ok(path) ? "Snapshot saved to " + path : "ERROR: Failed to save snapshot to " + path)
   true
}

fn _publish_physics_pose() {
   if _visibility_locked() { return }
   _anim_enabled = false
   active_scene["anim_playing"] = false
   active_scene["anim_time_override"] = true
   active_scene["anim_last_idx"] = -2147483647
   active_scene["physics_restore"] = true
   if !active_scene.contains("anim_raw_parts") { active_scene["anim_raw_parts"] = active_scene.get("collision_parts", []) }
   active_scene = scene_engine.apply_gltf_animation(active_scene, _anim_idx, _anim_time)
   active_scene["physics_restore"] = false
   scene_engine.scene_fast_reset(active_scene)
   _static_world_color_reuse_reset()
   _static_world_redraw(1)
   if ui_profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
      print("[studio] physics pose", int(active_scene.get("geometry_revision", 0)))
   }
}

fn _edit_body(int id, str action, dict spec) {
   if !is_dict(active_scene) { return }
   if _visibility_reject("Physics") { return }
   def msg = simulation.edit(active_scene, id, action, spec)
   terminal.log(msg)
   print("[viewer] Node " + to_str(id) + " " + action + " / " + msg)
   if str.startswith(msg, "Frame") { _publish_physics_pose() }
}

fn _physics_command(str action, int frames=1) {
   if !is_dict(active_scene) { terminal.log("Load a glTF scene first") return }
   if _visibility_reject("Physics") { return }
   def msg = simulation.command(active_scene, action, frames)
   if (action=="walk" || action=="follow" || action=="left" || action=="front") && active_scene.get("physics",{}).get("walk",false) {
      ;; Present the requested viewpoint even on paused frames and CLI dumps.
      def pose={"yaw":_h_yaw,"pitch":_h_pch}
      simulation.constrain(active_scene,pose,_cam_px,_cam_py,_cam_pz,0.0)
      _commit_fit_camera_state(pose.get("cam_x",_cam_px),pose.get("cam_y",_cam_py),pose.get("cam_z",_cam_pz),pose.get("yaw",_h_yaw),pose.get("pitch",_h_pch),_cam_fov)
      active_scene["physics"]["pose_changed"]=false
   }
   terminal.log("Physics " + msg)
   print("[viewer] Physics " + action + " / " + msg)
   if action == "reset" || active_scene.get("physics", {}).get("world", 0) { _publish_physics_pose() }
}

fn _exec_projection_camera_cmd(cmd, parts) bool {
   if cmd=="voxel" {
      if _visibility_locked() && !["help","status","reset","off"].contains(to_str(parts.get(1,"status"))) {
         _visibility_reject("Voxel editor")
         return true
      }
      def was_active=voxel_edit.active()
      terminal.log(voxel_edit.command(active_scene,parts))
      _visibility_sync_representation_guard()
      if was_active || voxel_edit.active() { detail.release() preview.release() _scene_transform_redraw(2) }
      if to_str(parts.get(1,""))=="help" { _drawer=1 _invalidate_chrome_frame(3) }
      return true
   }
   if voxel_edit.active() && (cmd=="physics" || cmd=="spawn") {
      terminal.log("Use voxel reset before ordinary physics.")
      return true
   }
   if cmd == "spawn" && parts.len > 1 {
      _edit_body(int(str.atof(to_str(parts.get(1)))), "spawn", {})
      return true
   }
   if cmd == "physics" {
      if _visibility_reject("Physics") { return true }
      def action = to_str(parts.get(1, "toggle"))
      mut int ticks_to_run = 1
      if action=="look" {
         if parts.len!=6 { terminal.log("Usage  physics look X Y Z WEIGHT") return true }
         def sim=is_dict(active_scene) ? active_scene.get("physics",{}) : {}
         if simulation.look(sim,str.atof(parts[2]),str.atof(parts[3]),str.atof(parts[4]),str.atof(parts[5])) {
            _publish_physics_pose()
            terminal.log("Head target applied")
         } else { terminal.log("Requires a rig and a weight from 0 to 1") }
         return true
      }
      if action=="override" {
         def choice=to_str(parts.get(2,""))
         ticks_to_run=choice=="auto" ? -1 : str.atoi(choice)
         if choice!="auto" && (choice!=to_str(ticks_to_run) || ticks_to_run<0 || ticks_to_run>8) {
            terminal.log("Override accepts auto or a state number from 0 to 8")
            return true
         }
      } elif action == "step" && parts.len>2 {
         ticks_to_run = str.atoi(to_str(parts[2]))
         if ticks_to_run<1 || ticks_to_run>36000 {
            terminal.log("Step accepts 1 to 36000 frames")
            return true
         }
      }
      _physics_command(action,ticks_to_run)
      return true
   }
   if cmd == "view" {
      if !_set_view_direction(str.lower(to_str(parts.get(1,"")))) { terminal.log("View: front, back, left, right, top, bottom (requires a scene)") }
      return true
   }
   if cmd == "camera" {
      if to_str(parts.get(1, "")) == "save" {
         _save_camera_copy(str.join_words(parts, " ", 2))
         return true
      }
      def query = str.join_words(parts, " ", 1)
      if query == "free" { _leave_saved_view() }
      elif query == "list" || query.len == 0 {
         terminal.log(str.join_words(_shots.get("names", []), " | ", 0))
      } elif !_select_shot(shots.resolve(_shots, _shot, query)) {
         terminal.log("Unknown camera: " + query)
         print("[viewer] Unknown camera: " + query)
      }
      return true
   }
   if eq(cmd, "ortho") {
      _set_projection_mode(common.parse_toggle_arg(parts, is_ortho, !is_ortho))
      return true
   }
   if eq(cmd, "persp") || eq(cmd, "perspective") {
      _set_projection_mode(!common.parse_toggle_arg(parts, !is_ortho, true))
      return true
   }
   if eq(cmd, "fov") {
      if parts.len > 1 {
         _cam_fov = clamp(str.atof(parts.get(1)), 15.0, 120.0)
         _cam_fov_user = _cam_fov
         camera.set_fov(camthreed, _cam_fov)
         _proj_dirty = true
      }
      return true
   }
   if eq(cmd, "speed") { if parts.len > 1 { _spd = str.atof(parts.get(1)) camera.set_speed(camthreed, _spd) } return true }
   if eq(cmd, "sens") { if parts.len > 1 { _sens = str.atof(parts.get(1)) camera.set_sens(camthreed, _sens) } return true }
   if eq(cmd, "pos") {
      def p = camera.get_pos(camthreed)
      terminal.log(f"POS: {p.get(0):.2f}, {p.get(1):.2f}, {p.get(2):.2f}")
      return true
   }
   if eq(cmd, "rot") {
      def r = camera.get_rot(camthreed)
      terminal.log(f"ROT: Yaw={r.get(0):.1f} Pitch={r.get(1):.1f}")
      return true
   }
   false
}

mut bool _sweep_turn=false

fn _exec_selection_cmd(cmd, parts) bool {
   if cmd=="transform" {
      def op=to_str(parts.get(1,""))
      if op=="grab" || op=="rotate" || op=="scale" {
         _=_begin_direct_transform(op=="grab" ? 0 : op=="rotate" ? 1 : 2,true)
      } else { terminal.log("Transform: grab (G), rotate (R), scale (S)") }
      return true
   }
   if cmd=="pass" {
      def id=to_str(parts.get(1,"normal"))
      if id=="normal" || id=="lit" { passes.clear_target() }
      elif !passes.request_target(id) {
         terminal.log("Unknown inspection target: "+id)
         return true
      } else {
         if !_gui_show_editor { _gui_open_default_editor() }
         _gui_visible=true
         _scene_drag_end()
      }
      _invalidate_chrome_frame(4)
      return true
   }
   if cmd=="viewport" {
      def which=to_str(parts.get(1,""))
      mut st=_viewport_options()
      if which=="reset" {
         for key in ["helpers","grid","axes","transform","bounds","orientation"] { st[key]=true }
      } elif ["helpers","grid","axes","transform","bounds","orientation"].contains(which) {
         st[which]=common.parse_toggle_arg(parts.len>2 ? [which,parts[2]] : [which],bool(st.get(which,true)),!bool(st.get(which,true)))
      } else {
         terminal.log("Viewport: helpers | grid | axes | transform | bounds | orientation | reset")
         return true
      }
      _apply_viewport_options(st)
      return true
   }
   if cmd == "save_mesh" {
      if _visibility_reject("Mesh editor") { return true }
      if _mesh_active() { mesh_tool.save(active_scene) }
      return true
   }
   if cmd == "undo" || cmd == "redo" {
      if _scene_drag_active { _scene_drag_end() }
      _inspector_editing=false
      if _mesh_active() {
         ;; While modelling, the buttons walk the mesh's edits like Ctrl+Z.
         if mesh_tool.history(mesh_tool.session(active_scene),cmd=="redo") {
            detail.invalidate_irradiance()
            preview.invalidate_geometry()
            _static_world_redraw(2)
         }
         return true
      }
      if is_dict(active_scene) && commands.restore(active_scene, cmd == "redo") {
         _scene_selection_bounds_cache_clear()
         _scene_edit_redraw(3)
      }
      return true
   }
   if cmd=="bucket" || cmd == "map" || cmd == "mesh" {
      if cmd!="map" && _visibility_reject(cmd=="bucket" ? "CPU preview" : "Mesh editor") { return true }
      if !_gui_show_editor { _gui_open_default_editor() }
      _open_page(cmd=="bucket" ? 2 : cmd == "mesh" ? 6 : 3)
      if cmd=="bucket" { preview.request() }
      _start_pose = false
      _stop_rmb_look(cmd)
      _clear_pending_left_look()
      _clear_camera_input_state()
      _sync_cursor_state(cmd)
      _invalidate_chrome_frame(4)
      return true
   }
   if cmd=="files" || cmd=="assets" { _gui_focus_asset_search() return true }
   if cmd=="studio_audio" {
      if _hosted { _editor_return={"view":"studio"} }
      elif !studio_audio.launch() { terminal.log("Cannot launch the DAW") }
      return true
   }
   if cmd=="codeview" {
      if !_gui_show_editor { _gui_open_default_editor() }
      _gui_show_inspector=true
      codeview.toggle()
      _invalidate_chrome_frame(3)
      return true
   }
   if cmd=="properties" || cmd=="inspector" {
      _open_page(int(clamp(float(str.atoi(to_str(parts.get(1,"0")))),0.0,12.0)))
      return true
   }
   if cmd=="window" {
      def bool off=parts.len>2 && to_str(parts[parts.len-1])=="off"
      def str words=str.join_words(off ? parts[0:parts.len-1] : parts," ",1),id=sections.find(words)
      if words=="reset" { _gui_request_dock_reset() _invalidate_chrome_frame(4) return true }
      if id=="" {
         mut list names=[]
         for w in sections.rows() { names=names.append(str.lower(to_str(w[1]))) }
         terminal.log("window "+str.join_words(names," | ",0)+" [off]")
         return true
      }
      if !_gui_show_editor { _gui_open_default_editor() }
      if off { sections.close(id) } else { sections.open(id) }
      _invalidate_chrome_frame(3)
      return true
   }
   if cmd=="outliner" || cmd=="appearance" || cmd=="workspace_layout" || cmd=="game" {
      if !_gui_show_editor { _gui_open_default_editor() }
      _app_focus_editor_tab(cmd=="outliner" ? 1 : cmd=="appearance" ? 2 : cmd=="game" ? 4 : 3)
      _invalidate_chrome_frame(3)
      return true
   }
   if cmd == "snap" {
      _gizmo_snap = common.parse_toggle_arg(parts, _gizmo_snap, !_gizmo_snap)
      _scene_edit_redraw(2)
      return true
   }
   if cmd == "ground" {
      def bounds = _scene_selection_bounds()
      if is_dict(active_scene) && bounds.len >= 6 && float(abs(float(bounds.get(1)))) > 0.000001 {
         commands.remember(active_scene)
         active_scene["edit_ty"] = float(active_scene.get("edit_ty", 0.0)) - float(bounds.get(1))
         _scene_selection_bounds_cache_clear()
         _scene_transform_redraw(2)
      }
      return true
   }
   if cmd == "shading" {
      def mode = to_str(parts.get(1, "lit"))
      if !_sweep_turn && scene_style.sweep("shading "+mode) { _static_world_redraw(2) return true }
      if lighting.set_view((mode == "wireframe" || mode=="meshlets") ? "lit" : mode) {
         passes.clear_target()
         passes.set_meshlets(mode=="meshlets")
         APP_WIRE = mode == "wireframe"
         set_wireframe(APP_WIRE)
         _static_world_color_reuse_reset()
         _static_world_redraw(2)
      }
      return true
   }
   if eq(cmd, "autofit") || eq(cmd, "fit") { def _discard_16 = _cmd_autofit(true) return true }
   if eq(cmd, "lookat") || eq(cmd, "focus") || eq(cmd, "frame") {
      if cmd=="lookat" || !_gui_show_editor || ui_profile.replay_enabled() || _proof_dump_active() { _cmd_lookat(true) }
      else { _frame_viewport_selection() }
      return true
   }
   if eq(cmd, "translate") {
      if is_dict(active_scene) {
         commands.remember(active_scene)
         active_scene["edit_tx"] = str.atof(to_str(parts.get(1, "0")))
         active_scene["edit_ty"] = str.atof(to_str(parts.get(2, "0")))
         active_scene["edit_tz"] = str.atof(to_str(parts.get(3, "0")))
         _scene_selection_bounds_cache_clear()
         _scene_edit_redraw(3)
         if ui_profile.replay_enabled() {
            print("NYTRIX_ENGINE_ACTION type=translate value=" +
               to_str(active_scene.get("edit_tx", 0.0)) + "," +
               to_str(active_scene.get("edit_ty", 0.0)) + "," +
               to_str(active_scene.get("edit_tz", 0.0)))
         }
      }
      return true
   }
   if eq(cmd, "select") {
      if !_scene_editor_tools_enabled() && !ui_profile.replay_enabled() {
         _scene_clear_selection("cmd select ignored")
         terminal.log("Selection: editor closed")
         return true
      }
      viewer_hierarchy.selection_clear(active_scene)
      _viewport_pick_method=""
      _scene_selected = is_dict(active_scene) && show_scene
      _sync_cursor_state("cmd select")
      terminal.log(_scene_selected ? "Selection: scene" : "Selection: none")
      if ui_profile.replay_enabled() {
         print("NYTRIX_ENGINE_ACTION type=select selected=" + to_str(_scene_selected))
      }
      return true
   }
   if eq(cmd, "gizmo") {
      if !_scene_editor_tools_enabled() {
         terminal.log("Gizmo: editor closed")
         return true
      }
      if _gui_show_editor && !_scene_selected && viewer_hierarchy.selected_part()<0 && _active_scene_valid() && !ui_profile.replay_enabled() { exec_cmd("select") }
      if _scene_drag_active { _scene_drag_end() }
      def mode = str.lower(parts.get(1, ""))
      if eq(mode, "rotate") || eq(mode, "rot") || eq(mode, "r") || eq(mode, "1") {
         _gizmo_mode = 1
      } elif eq(mode, "scale") || eq(mode, "s") || eq(mode, "2") {
         _gizmo_mode = 2
      } else {
         _gizmo_mode = 0
      }
      terminal.log("Gizmo: " + ui_selection.selection_gizmo_label(_gizmo_mode))
      return true
   }
   if eq(cmd, "deselect") || eq(cmd, "unselect") {
      viewer_hierarchy.selection_clear(active_scene)
      _viewport_pick_method=""
      _scene_selected = false
      _selection_overlay_clear_rects()
      _sync_cursor_state("cmd deselect")
      terminal.log("Selection: none")
      return true
   }
   false
}

fn _exec_render_cmd(cmd, parts) bool {
   if eq(cmd,"quality") {
      def id=to_str(parts.get(1,""))
      def raw=to_str(parts.get(2,""))
      def int index=str.atoi(raw)
      if raw!=to_str(index) || !options.render_available(id,index) {
         terminal.log("Choose a supported quality setting in Tools > Render")
      } elif options.change(id,float(index)) {
         _refresh_graphics()
         terminal.log(options.label(id)+" · "+options.shown(id))
      }
      return true
   }
   if _exec_tune_cmd(cmd,parts) { return true }
   if eq(cmd, "bg") { if parts.len >= 4 { _=_engine_set_background([str.atof(parts.get(1)), str.atof(parts.get(2)), str.atof(parts.get(3)), 1.0]) } return true }
   if eq(cmd, "wireframe") {
      if !_sweep_turn {
         def bool on=common.parse_toggle_arg(parts,APP_WIRE,!APP_WIRE)
         if scene_style.sweep(on ? "wireframe on" : "wireframe off") { _scene_edit_redraw(2) return true }
      }
      passes.clear_target()
      _scene_edit_redraw(2)
      APP_WIRE = common.parse_toggle_arg(parts, APP_WIRE, !APP_WIRE)
      set_wireframe(APP_WIRE)
      return true
   }
   if eq(cmd, "stats") {
      def mode=str.lower(to_str(parts.get(1,"")))
      if mode=="details" {
         def opening=!perf_hud.details_visible()
         if opening {
            if !APP_STATS { perf_hud.reset() }
            APP_STATS=true
            _app_release_pointer_ownership("frame profiler")
         }
         _=perf_hud.set_details(opening)
         _invalidate_chrome_frame(3)
         _sync_cursor_state("frame profiler")
         return true
      }
      if mode=="next" || mode=="cycle" || mode=="prev" {
         if !APP_STATS { perf_hud.reset() APP_STATS=true }
         _=perf_hud.cycle_mode(mode=="prev" ? -1 : 1)
         terminal.log("Frame profiler HUD: "+to_str(perf_hud.mode()+1)+"/"+to_str(perf_hud.mode_count())+" "+perf_hud.mode_name())
         _invalidate_chrome_frame(3)
         return true
      }
      if mode=="mode" || mode=="overview" || mode=="graph" || mode=="cpu" || mode=="renderer" || mode=="scene" || mode=="all" {
         def label=mode=="mode" ? to_str(parts.get(2,"")) : mode
         if !perf_hud.set_mode_name(label) {
            terminal.log("Frame profiler HUD modes: overview, graph, cpu, renderer, scene, all")
            return true
         }
         if !APP_STATS { perf_hud.reset() APP_STATS=true }
         terminal.log("Frame profiler HUD: "+to_str(perf_hud.mode()+1)+"/"+to_str(perf_hud.mode_count())+" "+perf_hud.mode_name())
         _invalidate_chrome_frame(3)
         return true
      }
      def had_details=perf_hud.details_visible()
      ;; Keep the common toggle vocabulary. Assign literal states here:
      ;; native calls through the generic toggle parser lost the false
      ;; result on this imported boolean state.
      if mode=="on" || mode=="1" || mode=="true" || mode=="yes" { APP_STATS=true }
      elif mode=="off" || mode=="0" || mode=="false" || mode=="no" { APP_STATS=false }
      elif APP_STATS { APP_STATS=false }
      else { APP_STATS=true }
      perf_hud.reset()
      if !APP_STATS && had_details {
         _=perf_hud.set_details(false)
         _sync_cursor_state("frame profiler closed")
      }
      _invalidate_chrome_frame(3)
      return true
   }
   if eq(cmd, "livegi") {
      def bool current=preview.is_live()
      def requested=common.parse_toggle_arg(parts,current,!current)
      if requested && _visibility_reject("Live GI") { return true }
      preview.set_live(requested)
      _static_world_redraw(3)
      return true
   }
   if eq(cmd, "skybox") {
      def source = parts.len > 1 ? str.strip(str.join_words(parts, " ", 1)) : ""
      _atmosphere=source=="auto" && _supports_atmosphere()
      if _atmosphere {
         _=load_atmosphere_probe()
         skybox_enabled=false
         ui_profile.set_bool("NY_UI_PROOF_SKYBOX",false)
         _static_world_redraw(3)
         return true
      }
      if ui_assets.skybox_source_is_off(source) {
         _reset_skybox_resources()
         skybox_enabled = false
         ui_profile.set_bool("NY_UI_PROOF_SKYBOX", false)
         terminal.log("Skybox: off")
         return true
      }
      if ui_assets.skybox_source_is_generated(source) {
         _reset_skybox_resources()
         ui_profile.set_bool("NY_UI_PROOF_SKYBOX", true)
         if _load_fast_generated_skybox(true) {
            terminal.log("Skybox: generated tex=" + to_str(skybox_tex_id))
         } else {
            terminal.log("Skybox: generated failed")
         }
         return true
      }
      skybox_enabled = true
      ui_profile.set_bool("NY_UI_PROOF_SKYBOX", true)
      def ok = _load_skybox(true, source)
      if ok {
         terminal.log("Skybox: tex=" + to_str(skybox_tex_id))
      } else {
         terminal.log("Skybox: failed")
      }
      return true
   }
   false
}

fn _exec_runtime_cmd(cmd, parts) bool {
   if eq(cmd, "clear") { terminal.clear() return true }
   if eq(cmd, "exit") { set_should_close(_app_win, true) return true }
   if eq(cmd, "timeout") {
      if parts.len > 1 {
         def f64 secs = float(max(0.0, str.atof(parts.get(1))))
         _timeout_ns = int(secs * 1e9)
         terminal.log("Timeout: " + to_str(secs) + "s")
      } else {
         _timeout_ns = 0
         terminal.log("Timeout: OFF")
      }
      return true
   }
   if eq(cmd, "help") {
      if _gui_show_editor { _drawer=1 _invalidate_chrome_frame(3) }
      terminal.log("Editor: LMB selects; hold RMB + WASD/QE, Shift boosts; Alt+LMB/MMB orbit, MMB pan; F frame; G/R/S direct root transform, W/E/T gizmo, Shift+Tab snap")
      terminal.log("Editor: Ctrl+O assets; Ctrl+2 scene; Alt+1-7 inspector; Ctrl+0 reset zoom; F1 editor")
      terminal.log("CMD: skybox [auto|path|generated|off], load, unload, autofit, lookat, anim, timeout, ortho, persp, clear, hash")
      terminal.log("CMD: snapshot, exit, fov, speed, sens, bg, pos, rot, wireframe, stats")
      return true
   }
   false
}

fn _exec_scene_cmd(cmd, parts) bool {
   if cmd == "worldlight" {
      def str action=str.lower(to_str(parts.get(1,"status")))
      if ui_profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
         print("[studio] worldlight command",action,"scene",is_dict(active_scene))
      }
      if action=="status" || action=="help" || action=="" {
         terminal.log("Static world lighting: worldlight cards | lightmap | probes | photons | prt | planar | specular | off")
         terminal.log("PRT relight: worldlight sun X Y Z (no BVH transport rebake)")
         terminal.log("World lighting: "+detail.world_light_status())
         return true
      }
      if action!="off" && _visibility_reject("World lighting bake") { return true }
      if action=="sun" {
         ;; Evaluate the setter independently of the boolean test. In the
         ;; native JIT, boolean short-circuiting of a nested module call in a
         ;; dynamic list guard can suppress the setter despite five args.
         def f64 sun_x=str.atof(to_str(parts.get(2,"")))
         def f64 sun_y=str.atof(to_str(parts.get(3,"")))
         def f64 sun_z=str.atof(to_str(parts.get(4,"")))
         mut bool accepted=false
         if parts.len==5 {
            accepted=detail.set_world_sun(sun_x,sun_y,sun_z)
         }
         if ui_profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
            print("[studio] worldlight sun arguments",parts,"exact5",parts.len==5,
               "numeric",[sun_x,sun_y,sun_z],"accepted",accepted)
         }
         if !accepted {
            terminal.log("World lighting: sun X Y Z requires a nonzero finite light direction")
         } else { _static_world_redraw(2) terminal.log("World lighting: PRT SH coefficients relit") }
         return true
      }
      def bool selected=detail.set_world_light(action)
      if !selected {
         terminal.log("World lighting: choose cards, lightmap, probes, photons, prt, planar, specular or off")
      } else {
         _static_world_redraw(3)
         terminal.log("World lighting selected: "+action+" (static/PBR assets, geometry mode 5)")
      }
      if ui_profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
         print("[studio] worldlight selected",selected,"changed",detail.changed)
      }
      return true
   }
   if cmd=="terrain" {
      def dict owner=is_dict(active_scene) ? active_scene : {}
      def dict action=procedural_terrain.command(parts,owner)
      def bool trace_terrain=ui_profile.env_truthy_cached("NY_UI_TERRAIN_TRACE")
      if trace_terrain { print("[terrain] command",parts,"resolved",action) }
      if action.contains("copy") {
         def str recipe=action["copy"]
         def bool copied=_app_win && bool(window.set_clipboard(_app_win,recipe))
         terminal.log((copied ? "Copied · " : "Terrain · ")+recipe)
         return true
      }
      if action.contains("log") { terminal.log(action["log"]) return true }
      if _scene_load_async_active() { terminal.log("Terrain · wait for the pending scene load") return true }
      if action.contains("detail") {
         owner["terrain_detail"]=action["detail"]
         _static_world_redraw(3)
         return true
      }
      if action.get("unload",false) { _gui_unload_scene() _static_world_redraw(3) }
      if action.contains("load") {
         def bool initial=owner.get("procedural_kind","")!="terrain"
         if _load_scene_runtime_sync(action["load"],initial,false) {
            if trace_terrain { print("[terrain] loaded",action["load"]) }
            _static_world_redraw(3)
         }
         else { terminal.log("Terrain generation failed · keeping current scene") }
      }
      return true
   }
   if cmd == "foliage" {
      def sub = str.lower(to_str(parts.get(1, "")))
      if sub == "off" || sub == "unload" {
         if is_dict(active_scene) && active_scene.get("procedural_kind", "") == "voxel-foliage" {
            _gui_unload_scene()
            _static_world_redraw(3)
         }
         return true
      }
      if sub == "help" || sub == "" {
         terminal.log("Foliage: foliage <seed> | foliage regenerate [seed] | foliage off (32-bit decimal seed)")
         return true
      }
      def regenerate = sub == "regenerate"
      def raw = to_str(parts.get(regenerate ? 2 : 1, ""))
      mut int seed = -1
      if raw.len > 0 {
         seed = procedural_foliage.seed_from_name("foliage:"+raw)
      } elif regenerate && is_dict(active_scene) && active_scene.get("procedural_kind", "") == "voxel-foliage" {
         seed = int(active_scene.get("procedural_seed", -1))
      }
      if seed < 0 {
         terminal.log("Foliage: invalid seed (expected 0..4294967295), existing scene unchanged")
         return true
      }
      if _load_scene_runtime_sync("foliage:"+to_str(seed),true,false) {
         _static_world_redraw(3)
         terminal.log("Foliage seed="+to_str(seed)+" faces="+to_str(active_scene.get("procedural_faces",0)))
      } else { terminal.log("Foliage: generation failed") }
      return true
   }
   def dict owned=game.console(to_str(cmd),parts)
   if owned.len>0 {
      if _scene_load_async_active() { return true }
      for line in owned.get("log",[]) { terminal.log(to_str(line)) }
      def str target=to_str(owned.get("load",""))
      if target!="" {
         _requested_scene = -1
         _=_load_scene_runtime(target,true)
      }
      return true
   }
   if eq(cmd, "load") {
      def target = str.join_words(parts, " ", 1)
      def _discard_18 = _load_scene_runtime(target, target == viewer_cli.museum_path || target == "museum:park")
      return true
   }
   if eq(cmd, "unload") {
      if is_dict(active_scene) {
         _release_peer()
         scene_engine.unload_scene(active_scene, _loaded_scene_name)
      }
      active_scene = nil
      show_scene = false
      _scene_selected = false
      _scene_selection_bounds_cache_clear()
      _clear_anim_state()
      _loaded_scene_name = ""
      return true
   }
   false
}

fn _seek_clip(f64 time) {
   if _visibility_reject("Animation") { return }
   if !is_dict(active_scene) || _anim_count == 0 || active_scene.get("physics", {}).get("ragdoll", false) { return }
   _anim_enabled = false
   _anim_time = clamp(time, 0.0, _anim_duration)
   def int before=int(active_scene.get("geometry_revision",0))
   active_scene = timeline.seek(active_scene, _anim_idx, _anim_time, _anim_duration)
   if ui_profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
      print("[studio] seek clip",_anim_idx,"requested",time,"sampled",_anim_time,"duration",_anim_duration,"revision",before,int(active_scene.get("geometry_revision",0)))
   }
   _static_world_color_reuse_reset()
   _static_world_redraw(2)
}

fn _exec_anim_cmd(cmd, parts) bool {
   if !eq(cmd, "anim") {
      return false
   }
   def sub = str.lower(parts.get(1, ""))
   if sub.len>0 && !["pause","off","speed"].contains(sub) && _visibility_reject("Animation") { return true }
   if eq(sub, "play") || eq(sub, "on") {
      _anim_enabled = true
      def _discard_anim_guard_play = _anim_update_guard_reset()
      def _discard_anim_sync = _sync_scene_anim_playing_flag()
      terminal.log("[anim] playing")
   }
   elif eq(sub, "pause") || eq(sub, "off") {
      _anim_enabled = false
      def _discard_anim_sync = _sync_scene_anim_playing_flag()
      terminal.log("[anim] paused")
   }
   elif eq(sub, "seek") {
      ;; Keep the dynamic list lookup and float conversion separate from the
      ;; typed call: a nested expression can lose the fractional argument in
      ;; the native JIT and silently seek to zero.
      def str token=to_str(parts.get(2,"0"))
      def f64 requested=str.atof(token)
      _seek_clip(requested)
   }
   elif eq(sub, "step") { _seek_clip(timeline.step(_anim_time, to_str(parts.get(2, "1")) == "-1" ? -1 : 1, _anim_duration)) }
   elif eq(sub, "stop") {
      _seek_clip(0.0)
      _anim_enabled = false
      _anim_time = 0.0
      def _discard_anim_guard_stop = _anim_update_guard_reset()
      def _discard_anim_sync = _sync_scene_anim_playing_flag()
      terminal.log("[anim] stopped")
   }
   elif eq(sub, "next") {
      if _anim_count > 0 {
         def int anim_count = int(max(1, _anim_count))
         def _discard_19 = _anim_select((_anim_idx + 1) % anim_count)
      }
   }
   elif eq(sub, "prev") {
      if _anim_count > 0 {
         def int anim_count = int(max(1, _anim_count))
         def _discard_20 = _anim_select((_anim_idx + anim_count - 1) % anim_count)
      }
   }
   elif eq(sub, "speed") {
      if parts.len > 2 {
         _anim_speed = str.atof(parts.get(2))
         terminal.log("[anim] speed=" + to_str(_anim_speed))
      }
   }
   elif sub.len > 0 {
      def n = int(str.atof(sub))
      if !_anim_select(n, true, "playing") {
         terminal.log("[anim] index out of range(0.." + to_str(_anim_count - 1) + ")")
      }
   } else {
      terminal.log("[anim] count=" + to_str(_anim_count) + " idx=" + to_str(_anim_idx) +
         " t=" + to_str(_anim_time) + "/" + to_str(_anim_duration) +
         " speed=" + to_str(_anim_speed) +
         " skins=" + to_str(_skin_count) +
         " morphTargets=" + to_str(_morph_target_count) +
         " " + (_anim_enabled ? "(playing)" : "(paused)"))
   }
   def _discard_anim_sync_final = _sync_scene_anim_playing_flag()
   true
}

;; Looks, weather and debug views by name: `effects mix`, `effects comic book`,
;; `weather storm`, `mood golden hour`, `debug facing`, `debug off`,
;; `pace 0.25`, `pace step`, `set fx_ink 0.5`.
fn _exec_tune_cmd(any cmd0,list parts) bool {
   def str cmd=to_str(cmd0),rest=str.lower(str.join_words(parts," ",1))
   if cmd=="debug" {
      if rest=="off" { _debug_show("") return true }
      for c in debugviews.cards() {
         def str id=to_str(c[0])
         if id==rest || str.endswith(id,":"+rest) { _debug_show(id) return true }
      }
      terminal.log("Debug views are listed on the Debug page of the inspector")
      return true
   }
   if cmd=="pace" {
      if rest=="step" { debugviews.step_time(2) } else { debugviews.set_speed(rest=="" ? 1.0 : str.atof(rest)) }
      return true
   }
   if cmd=="set" && parts.len>2 {
      if !options.change(to_str(parts[1]),str.atof(to_str(parts[2]))) { return true }
      _refresh_graphics()
      return true
   }
   if cmd=="effects" && rest=="mix" { looks.mix() _refresh_graphics() return true }
   if cmd!="effects" && cmd!="weather" && cmd!="mood" { return false }
   def str id=cmd=="effects" ? "fx_look" : cmd
   def list names=options.item_names(id)
   for i in range(names.len) {
      if str.lower(to_str(names[i]))==rest || (i==0 && rest=="off") {
         if options.change(id,float(i)) { _refresh_graphics() terminal.log(options.label(id)+" · "+options.shown(id)) }
         return true
      }
   }
   terminal.log(options.label(id)+": "+str.join_words(names,", ",0))
   true
}

;; Settings changed in the inspector are written once the mouse lets go,
;; not on every frame of a drag.
mut bool _tuned=false

fn _store_tuned() {
   ;; Before play has read the saved file a write would replace it.
   if !_tuned || gui.mouse_down() || !_pause_opts_loaded || looks.comparing() { return }
   _tuned=false
   _=pausemenu.store(_pause_values())
}

fn _debug_show(str id) {
   ;; Shading changes behind a transition, so name what was asked for, not
   ;; what is still on screen.
   def bool back=id==debugviews.active(active_scene,APP_WIRE)
   for c in debugviews.choose(id,active_scene,APP_WIRE) { exec_cmd(to_str(c)) }
   debugviews.said(back ? "" : id)
   _render_set_next_frame_load_color(false)
   _static_world_color_reuse_reset()
   _static_world_redraw(3)
   _invalidate_chrome_frame(3)
}

;; A letter taken by a debug key stays unseen by the walker until it is up.
mut int _debug_mute=0

fn _open_source() bool {
   "Leave the studio for the code editor, at the source of the control on show."
   if !_hosted || !_gui_show_editor { return false }
   def hit=codeview.target()
   if hit.len==0 { return false }
   _editor_return={"view":"tab","file":hit["file"],"line":hit["line"]}
   true
}

fn _debug_key(any typ,any data,int k) bool {
   if typ!=EVENT_KEY_PRESSED || data.get("pad",false) || _term_open || gui.editing_text() { return false }
   if (int(data.get("mods",data.get("mod",0))) & (MOD_ALT | MOD_CONTROL))!=0 { return false }
   def bool again=int(data.get("action",1))==2
   if k==uin.KEY_F4 {
      if !again && !debugviews.arm() { _debug_show("") }
      _invalidate_chrome_frame(3)
      return true
   }
   def bool waiting=debugviews.armed()
   if waiting && k==uin.KEY_ESCAPE { debugviews.disarm() _invalidate_chrome_frame(3) return true }
   if !waiting && !(_gui_show_editor && sections.front("debug_views") && gui._focused_window=="debug_views") { return false }
   def str id=debugviews.by_key(k)
   if id=="" { return false }
   if !again { _debug_mute=k _debug_show(id) }
   true
}

fn exec_cmd(line) {
   "Execute one command line from the UI terminal."
   def line_l = str.lower(str.strip(line))
   if line_l=="drawer console" {
      _stop_rmb_look("output log")
      _drawer=_drawer==1 ? 0 : 1
      _invalidate_chrome_frame(3)
      return
   }
   if line_l=="drawer profiler" || line_l=="profiler" { _ = _exec_render_cmd("stats", ["stats"]) return }
   if _exec_cursor_cmd(line_l) { return }
   def parts = str.split_words(line)
   if parts.len == 0 {
      return
   }
   def cmd = str.lower(parts.get(0, ""))
   if _exec_runtime_cmd(cmd, parts) { return }
   if _exec_hash_cmd(cmd) { return }
   if _exec_snapshot_cmd(cmd, line) { return }
   if _exec_projection_camera_cmd(cmd, parts) { return }
   if _exec_selection_cmd(cmd, parts) { return }
   if _exec_render_cmd(cmd, parts) { return }
   if _exec_scene_cmd(cmd, parts) { return }
   if _exec_anim_cmd(cmd, parts) { return }
}

;; panel
fn _draw_gui_asset_browser() {
   def split=_gui_studio_split()
   def standalone=_gui_show_browser && !_gui_show_editor
   if !split && !standalone {
      ui_editor.show_tool("asset_browser",false)
      return
   }
   mut browser_opts=split ? _gui_pinned_tool_opts(false) : dict(2)
   browser_opts["scrollable"]=false
   if standalone { _gui_fit_standalone_asset_browser() }
   def tool=ui_editor.begin_tool("asset_browser",true,"Assets",
      0.0,400.0,300.0,350.0,browser_opts)
   def body=bool(tool.get(0,false))
   if _gui_close_tool_window("asset_browser",!split) || bool(tool.get(1,false)) {
      if standalone { _gui_show_browser=false }
      file_panel.close()
      return
   }
   if body {
      if standalone && _gui_browser_tab==1 {
         _draw_hierarchy("browser_hierarchy")
      } else {
         file_panel.open(to_str(_preferences.get("collection","")),"asset_browser")
         _editor_asset_actions()
         _gui_draw_load_status()
         def file=file_panel.draw(_app_win,"asset_browser")
         _route_asset_browser_result(file)
      }
   }
   ui_editor.end_tool()
}

fn _draw_gui_console_panel() {
   def res = viewer_panels.console_body(_gui_console_input, terminal.get_history(),true)
   _gui_console_input = to_str(res.get("input", _gui_console_input))
   def action = to_str(res.get("action", ""))
   if action == "command" {
      def cmd_line = str.strip(to_str(res.get("command", "")))
      if cmd_line.len > 0 {
         terminal.log("> " + cmd_line)
         exec_cmd(cmd_line)
         _gui_console_input = ""
      }
   } elif action == "clear" { terminal.clear() }
   elif action=="close" { _drawer=0 _invalidate_chrome_frame(3) }
   elif action == "fit" { def _discard_fit_console = _cmd_autofit(true) }
   elif action == "lookat" { def _discard_look_console = _cmd_lookat(true) }
}

mut int _drawer=0
def dict _drawer_options={"closable":false,"collapsible":false,"scrollable":false}
def dict _drawer_float={"pinned":true,"titlebar":false,"movable":false,"resizable":false,"closable":false,"collapsible":false,"scrollable":false}

fn _draw_studio_drawer(bool overlay) {
   def scale=gui.scale()
   def h=min(float(_win_h)*0.55,200.0*scale)
   def y=float(_win_h)-h
   def id=overlay ? "studio_output_overlay" : "studio_drawer"
   if overlay { gui.apply_window_rect(id,[0.0,y,float(_win_w),h]) }
   if gui.begin_window(id,"Output Log",0.0,y,float(_win_w),h,overlay ? _drawer_float : _drawer_options) {
      _draw_gui_console_panel()
   }
   gui.end_window()
}

mut f64 _smooth_frame=0.0
mut f64 _smooth_world=0.0
mut f64 _smooth_sim=0.0
def dict _bar_options={"pinned":true,"movable":false,"resizable":false,"titlebar":false,"closable":false,"collapsible":false,"scrollable":false}

fn _studio_tool(str id,str icon,str hint,f64 width,bool enabled=true,bool active=false,str label="") bool {
   gui.begin_disabled(!enabled)
   def sprite=viewer_icons.icon_sprite(icon)
   def pressed=gui.icon_button(id,sprite,label,width,24.0*gui.scale(),active,nil,hint)
   gui.end_disabled()
   gui.tooltip(hint)
   enabled && pressed
}

fn _studio_group_rule() {
   def r=gui.last_item_rect()
   def z=gui.scale()
   gui.paint_rect(float(r[0])+float(r[2])+1.0,float(r[1])+4.0*z,1.0,max(1.0,float(r[3])-8.0*z),gui.theme_color_u32("divider"))
}

mut bool _viewport_focus_material=false
def list _studio_view_labels=["Lit","Normals","Roughness / metallic","AO","Indirect light","Wireframe","Meshlets"]
def list _studio_view_commands=["lit","normals","mr","ao","gi","wireframe","meshlets"]

fn _studio_view_index(bool wire,int display) int {
   passes.meshlets_on() ? 6 : wire ? 5 : int(clamp(display,0,4))
}

fn _can_step(bool redo) bool {
   "Whether Undo or Redo has something to do: mesh edits while modelling, else object transforms."
   if !is_dict(active_scene) { return false }
   if _mesh_active() { return mesh_tool.can(mesh_tool.session(active_scene),redo) }
   active_scene.get(redo ? "redo" : "undo",[]).len>0
}

fn _viewport_options() dict {
   {"helpers":_viewport_helpers,"grid":_gizmo_ruler,"axes":_viewport_axes,
      "transform":_viewport_transform,"bounds":_viewport_bounds,"orientation":_viewport_orientation,
      "stats":APP_STATS,"snap":_gizmo_snap,"precise":_gizmo_precise,"mode":_gizmo_mode,"axis":_gizmo_axis,
      "part_selected":viewer_hierarchy.selected_part()>=0,
      "move_grid":_move_grid,"angle_grid":_angle_grid,"scale_grid":_scale_grid,
      "ortho":is_ortho,"is_ortho":is_ortho,"fov":_cam_fov,"has_scene":_ui_scene_visible() && !asset_preview.active(),"selected":_scene_selected,
      "asset_preview":asset_preview.active(),
      "direct_transform":_direct_transform_available(),
      "ruler":_gizmo_ruler,"view_direction":_view_direction,"pass":passes.selected_id(),
      "undo":_can_step(false),"redo":_can_step(true),
      "fly":_viewport_fly,
      "shading":passes.meshlets_on() ? "meshlets" : APP_WIRE ? "wireframe" : lighting.VIEW_IDS.get(lighting.display,"lit"),"action":""}
}

fn _reset_root_transform() bool {
   if !is_dict(active_scene) { return false }
   commands.remember(active_scene)
   for key in ["edit_tx","edit_ty","edit_tz","edit_rx","edit_ry","edit_rz"] { active_scene[key]=0.0 }
   for key in ["edit_sx","edit_sy","edit_sz","edit_scale"] { active_scene[key]=1.0 }
   _scene_selection_bounds_cache_clear()
   _scene_edit_redraw(3)
   true
}

fn _apply_gizmo_options(dict st) bool {
   ;; Both compact viewport tools and the legacy/pose inspector use the
   ;; same canonical values and bounds. Neither stores its own tool mode.
   def old=[_gizmo_mode,_gizmo_axis,_gizmo_snap,_gizmo_precise,_gizmo_ruler,_move_grid,_angle_grid,_scale_grid]
   def int requested_mode=int(clamp(float(st.get("mode",_gizmo_mode)),0.0,2.0))
   if _scene_drag_active && requested_mode!=_gizmo_mode { _scene_drag_end() }
   _gizmo_mode=requested_mode
   _gizmo_axis=int(clamp(float(st.get("axis",_gizmo_axis)),0.0,3.0))
   _gizmo_snap=bool(st.get("snap",_gizmo_snap))
   _gizmo_precise=bool(st.get("precise",_gizmo_precise))
   _gizmo_ruler=bool(st.get("grid",_gizmo_ruler))
   _move_grid=int(clamp(float(st.get("move_grid",_move_grid)),0.0,float(grid.move_labels.len-1)))
   _angle_grid=int(clamp(float(st.get("angle_grid",_angle_grid)),0.0,float(grid.angle_labels.len-1)))
   _scale_grid=int(clamp(float(st.get("scale_grid",_scale_grid)),0.0,float(grid.scale_labels.len-1)))
   old!=[_gizmo_mode,_gizmo_axis,_gizmo_snap,_gizmo_precise,_gizmo_ruler,_move_grid,_angle_grid,_scale_grid]
}

fn _apply_viewport_options(dict st) bool {
   def before=_viewport_options()
   _viewport_helpers=bool(st.get("helpers",_viewport_helpers))
   _viewport_axes=bool(st.get("axes",_viewport_axes))
   _viewport_transform=bool(st.get("transform",_viewport_transform))
   _viewport_bounds=bool(st.get("bounds",_viewport_bounds))
   _viewport_orientation=bool(st.get("orientation",_viewport_orientation))
   _=_apply_gizmo_options(st)
   if bool(st.get("ortho",is_ortho))!=is_ortho { _set_projection_mode(bool(st.get("ortho"))) }
   def fov=clamp(float(st.get("fov",_cam_fov)),15.0,120.0)
   if abs(fov-_cam_fov)>0.001 {
      _cam_fov=fov
      _cam_fov_user=fov
      if camthreed { camera.set_fov(camthreed,fov) }
      _proj_dirty=true
   }
   if bool(st.get("stats",APP_STATS))!=APP_STATS { exec_cmd("stats") }
   if _scene_drag_active && !(_viewport_helpers && _viewport_transform) && bool(before.get("helpers",true)) && bool(before.get("transform",true)) {
      _scene_drag_end()
   }
   def after=_viewport_options()
   mut changed=false
   for key in before.keys() { if before.get(key)!=after.get(key) { changed=true } }
   if changed {
      _selection_overlay_clear_rects()
      if taa.requested() { taa.invalidate() }
      _invalidate_chrome_frame(3)
   }
   def action=to_str(st.get("action",""))
   if action=="frame_selection" { exec_cmd("focus") }
   elif action=="frame_scene" { _frame_viewport_selection(true) }
   elif action=="fit_scene" { exec_cmd("autofit") }
   elif action=="inspect_scene" || action=="inspect_material" {
      _viewport_focus_material=action=="inspect_material"
      exec_cmd("properties 0")
   }
   elif action=="inspect_view" { exec_cmd("properties 1") }
   elif action=="inspect_render" { exec_cmd("properties 2") }
   elif action=="transform_select" { exec_cmd("select") }
   elif action=="transform_deselect" { exec_cmd("deselect") }
   elif action=="transform_ground" { exec_cmd("ground") }
   elif action=="transform_undo" { exec_cmd("undo") }
   elif action=="transform_redo" { exec_cmd("redo") }
   elif action=="transform_reset" { _reset_root_transform() }
   elif action=="transform grab" || action=="transform rotate" || action=="transform scale" { exec_cmd(action) }
   elif action=="transform_move" || action=="transform_rotate" || action=="transform_scale" {
      if !_scene_selected && viewer_hierarchy.selected_part()<0 { exec_cmd("select") }
      exec_cmd("gizmo "+str.str_slice(action,10,action.len))
   }
   elif action=="view_fly" { _toggle_viewport_fly() }
   elif str.startswith(action,"view_") { _set_view_direction(str.str_slice(action,5,action.len)) }
   changed || action.len>0
}

fn _studio_bar_height(f64 z=1.0) f64 {
   ;; One shared row, with enough room for the largest selector and focus ring.
   max(28.0,(gui.dense() ? 36.0 : 40.0)*z)
}

fn _studio_bar_plan(f64 room,f64 z,bool loaded,bool cameras,bool stats=false,bool asset_view=false) dict {
   def gap=3.0*z
   def menu_w=commands.preferred_body_width()
   def menu_small=commands.compact_body_width()
   def tools_w=viewport_tools.preferred_body_width()
   def tools_small=viewport_tools.compact_body_width()
   def cw=24.0*z
   def action_w=24.0*z
   def pass_need=112.0*z
   mut f64 menu_cell=min(room,menu_w)
   ;; Prefer the real pass selector. View contains every tool and camera
   ;; action when a dedicated cell cannot fit.
   if room<menu_w || (loaded && room<menu_w+2.0*gap+tools_small+pass_need) {
      menu_cell=min(room,menu_small)
   }
   mut f64 rest=max(0.0,room-menu_cell)
   mut f64 tools=0.0
   mut f64 pass_w=0.0
   mut f64 open_w=0.0
   mut f64 output_w=0.0
   mut f64 status_w=0.0
   mut int actions=0
   if loaded {
      if rest>=gap+pass_need {
         pass_w=pass_need
         rest-=gap+pass_w
      }
      if rest>=gap+tools_w {
         tools=tools_w
         rest-=gap+tools
      } elif rest>=gap+tools_small {
         tools=tools_small
         rest-=gap+tools
      }
   }
   if !asset_view && rest>=gap+cw {
      open_w=cw
      rest-=gap+open_w
   }
   if rest>=gap+cw {
      output_w=cw
      rest-=gap+output_w
   }
   if loaded {
      ;; Transform, framing and history first; the rest as room allows.
      ;; Shading has its own selector and panels their Window menu, so
      ;; neither takes a button here.
      mut int want=0
      while want<15 {
         if rest<gap+action_w { break }
         actions+=1
         rest-=gap+action_w
         want+=1
      }
   }
   def f64 scrub=loaded && rest>=gap+174.0*z && (_anim_duration>0.0 || daylight.live()) ? min(340.0*z,rest-gap) : 0.0
   if scrub>0.0 { rest-=scrub+gap }
   if (!loaded || stats) && rest>=gap+124.0*z { status_w=rest-gap }
   {"global":menu_cell,"tools":tools,"camera":0.0,"pass":pass_w,
      "open":open_w,"output":output_w,"status":status_w,"gap":gap,
      "actions":actions,"action_w":action_w,"scrub":scrub}
}

fn _studio_extra(int i,f64 w,dict scene,dict view) {
   def bool normal=!_visibility_locked()
   def bool animation=_anim_count>0 && _anim_duration>0.0
   def bool sim=scene.contains("gltf_data") && !voxel_edit.active()
   def bool playing=animation ? _anim_enabled : bool(scene.get("physics",{}).get("playing",false))
   match i {
      6 -> { if _studio_tool("bar_grid","asset_grid","Show grid",w,true,_gizmo_ruler) { exec_cmd("viewport grid") } }
      7 -> { if _studio_tool("bar_projection",is_ortho ? "projection_ortho" : "projection_perspective","Toggle perspective and orthographic projection",w,true,is_ortho) { exec_cmd(is_ortho ? "persp on" : "ortho on") } }
      8 -> { if _studio_tool("bar_bounds","box","Selection bounds",w,true,bool(view.get("bounds",false))) { exec_cmd("viewport bounds") } }
      9 -> { if _studio_tool("bar_stats","gauge","Frame statistics   F3",w,true,APP_STATS) { exec_cmd("stats") } }
      10 -> { if _studio_tool("bar_code","code","Code View · hover a control to see its source   F12 opens the file",w,true,codeview.active()) { exec_cmd("codeview") } }
      11 -> { if _studio_tool("bar_mesh","asset_model","Mesh editing   Alt+7",w,normal,_mesh_active()) { exec_cmd("properties 6") } }
      12 -> { if _studio_tool("bar_play",playing ? "pause" : "play",(playing ? "Pause " : "Play ")+(animation ? "animation" : "physics"),w,normal && (animation || sim),playing) { exec_cmd(animation ? (_anim_enabled ? "anim pause" : "anim play") : "physics toggle") } }
      13 -> { if _studio_tool("bar_step","sim_step",animation ? "Next animation frame" : "Step physics",w,normal && (animation || sim)) { exec_cmd(animation ? "anim step 1" : "physics step") } }
      14 -> { if _studio_tool("bar_stop","clip_stop",animation ? "Return clip to start" : "Reset simulation",w,normal && (animation || sim)) { exec_cmd(animation ? "anim stop" : "physics reset") } }
   }
}

fn _studio_bar(f64 height) {
   def w=float(_win_w)
   if gui.begin_window("studio_bar","Studio",0.0,height*(_studio_reveal-1.0),w,height,_bar_options) {
      if _viewport_context_request.len==2 {
         _=context_menus.open("viewport_context",float(_viewport_context_request[0]),float(_viewport_context_request[1]))
         _viewport_context_request=[]
      }
      def contextual=context_menus.draw_viewport("viewport_context",_viewport_options(),220.0)
      if contextual.len>0 { exec_cmd(contextual) }
      def scene=is_dict(active_scene) ? active_scene : {}
      def names=_shots.get("labels",[])
      def inspecting_asset=asset_preview.active()
      def loaded=_ui_scene_visible() && !inspecting_asset
      def z=gui.scale()
      def room=gui.remaining_w()
      ;; Reserve the return target before fitting optional viewport tools.
      def back_w=_hosted && room>=commands.compact_body_width()+27.0*z ? (room>=720.0*z ? 88.0*z : 24.0*z) : 0.0
      def plan=_studio_bar_plan(back_w>0.0 ? room-back_w-3.0*z : room,z,loaded,names.len>0,false,inspecting_asset)
      def menu_cell=float(plan["global"])
      def tools_w=float(plan["tools"])
      def pass_w=float(plan["pass"])
      def open_w=float(plan["open"])
      def output_w=float(plan["output"])
      def status_w=float(plan["status"])
      def action_count=int(plan.get("actions",0))
      def action_w=float(plan.get("action_w",0.0))
      mut list cells=back_w>0.0 ? [back_w,menu_cell] : [menu_cell]
      for key in ["tools"] {
         def cell=float(plan[key])
         if cell>1.0 { cells=cells.append(cell) }
      }
      mut int a=0
      while a<action_count { cells=cells.append(action_w) a+=1 }
      for key in ["scrub","pass","open","output","status"] {
         def cell=float(plan[key])
         if cell>1.0 { cells=cells.append(cell) }
      }
      gui.layout_row(cells,float(plan["gap"]))
      if back_w>0.0 && _studio_tool("back_to_code","code_edit","Return to editor   Ctrl+Shift+G",back_w,true,false,back_w>24.0*z ? "Editor" : "") {
         _editor_return={"view":"code"}
      }
      def view_state=_viewport_options()
      def chosen=commands.draw_compact_menu(scene,names,_shot,menu_cell/z,_mesh_active(),_gizmo_snap,
         view_state,tools_w>0.0,false,pass_w>0.0,true)
      _=_apply_viewport_options(view_state)
      if chosen.len>0 {
         ;; A camera menu row refers to its exact slot, just like the old
         ;; selector. A numeric camera name must not intercept another slot.
         def query=str.startswith(chosen,"camera ") ? str.str_slice(chosen,7,chosen.len) : ""
         def slot=str.atoi(query)
         if slot>0 && slot<=names.len && query==to_str(slot) { _=_select_shot(slot-1) }
         else { exec_cmd(chosen) }
      }
      if tools_w>0.0 { _apply_viewport_options(viewport_tools.draw(_viewport_options(),tools_w/z)) }
      if action_count>0 {
         def mode_now=int(view_state.get("mode",0))
         mut int ai=0
         while ai<action_count {
            if ai==0 {
               if _studio_tool("bar_move","tool_move","Move gizmo (W) · G moves selection",action_w,true,mode_now==0) { exec_cmd("gizmo move") }
            } elif ai==1 {
               if _studio_tool("bar_rotate","tool_rotate","Rotate gizmo (E) · R rotates selection",action_w,true,mode_now==1) { exec_cmd("gizmo rotate") }
            } elif ai==2 {
               if _studio_tool("bar_scale","tool_scale","Scale gizmo (T) · S scales selection",action_w,true,mode_now==2) { exec_cmd("gizmo scale") }
            } elif ai==3 {
               if _studio_tool("bar_frame","frame_selection","Frame selection   F",action_w,true,false) { exec_cmd("focus") }
            } elif ai==4 {
               if _studio_tool("bar_undo","undo",_mesh_active() ? "Undo mesh edit   Ctrl+Z" : "Undo transform   Ctrl+Z",action_w,bool(view_state.get("undo",false)),false) { exec_cmd("undo") }
            } elif ai==5 {
               if _studio_tool("bar_redo","redo",_mesh_active() ? "Redo mesh edit   Ctrl+Y" : "Redo transform   Ctrl+Y",action_w,bool(view_state.get("redo",false)),false) { exec_cmd("redo") }
            } else { _studio_extra(ai,action_w,scene,view_state) }
            if ai+1<action_count && (ai==3 || ai==5 || ai==9 || ai==11) { _studio_group_rule() }
            ai+=1
         }
      }
      def f64 scrub=float(plan.get("scrub",0.0))
      if scrub>0.0 {
         def rect=gui._layout_rect(scrub,24.0*z)
         if _anim_duration>0.0 {
            def at=gui._slider_float_at("bar_scrub","Clip · s",_anim_time,0.0,_anim_duration,rect,nil)
            if abs(at-_anim_time)>0.0005 && !_visibility_locked() { _seek_clip(at) }
         } else {
            def hour=gui._slider_float_at("bar_daytime","Hour",daylight.clock_hour,0.0,23.983333,rect,nil)
            if abs(hour-daylight.clock_hour)>0.0005 { daylight.configure(hour,daylight.clock_minutes) _static_world_redraw(3) }
         }
      }
      if pass_w>0.0 {
         def previous=passes.selected_id()
         def action=passes.draw_selector(APP_WIRE,lighting.display,pass_w)
         if action.len>0 { exec_cmd(action) }
         if previous!=passes.selected_id() {
            _scene_drag_end()
            _invalidate_chrome_frame(4)
         }
         gui.tooltip("Shading and render pass inspection")
      }
      if open_w>0.0 {
         if _studio_tool("studio_open_asset","folder","Open asset browser   Ctrl+O",open_w,!_scene_loading_input_guard_active()) { exec_cmd("files") }
      }
      if output_w>0.0 && _studio_tool("drawer_terminal","console","Output log and commands",output_w,true,_drawer==1) { exec_cmd("drawer console") }
      if status_w>0.0 {
         if !loaded { gui.text_cell(inspecting_asset ? "Asset preview" : _scene_loading_input_guard_active() ? "Loading scene" : "No scene loaded") }
      }
   }
   gui.end_window()
}

fn _orientation_viewport() list {
   if !_gui_show_editor || !_gui_dock_enabled() || !_viewport_helpers || !_viewport_orientation ||
   _term_open || _proof_dump_active() || _gui_probe_mode_enabled() || !_active_scene_valid() || asset_preview.active() { return [] }
   def area=gui.dock_spacer_rect("engine","@viewport")
   if area.len!=4 { return [] }
   mut r=clone(area)
   def output_overlay=float(_win_w)<1040.0*gui.scale() || float(_win_h)<720.0*gui.scale() || !_gui_dock_enabled()
   if output_overlay && _drawer>0 { r[3]=max(0.0,float(area[3])-min(_win_h*0.55,200.0*gui.scale())) }
   r
}

fn _orientation_at(f64 x,f64 y) str {
   def area=_orientation_viewport()
   if area.len!=4 || gui.any_popup_open() || gui.hit_test(x,y) { return "" }
   viewer_overlay.orientation_pick(M_V,area,gui.scale(),x,y,true,true)
}

fn _editor_asset_actions() {
   if !_hosted { return }
   def preview_file=asset_preview.current_file()
   def selected=file_panel.selected_file()
   def file=preview_file!="" ? preview_file : (selected!="" ? selected : _workspace_scene_file())
   if file=="" { return }
   def z=gui.scale()
   def wide=gui.remaining_w()>=215.0*z
   gui.layout_row([0.0,0.0],3.0*z)
   if _studio_tool("edit_asset","code_edit","Open editor tab · "+file,0.0,true,false,wide ? "Open tab" : "") {
      _editor_return={"view":"tab","file":file}
   }
   if _studio_tool("reveal_asset","view_files","Reveal in Files · "+file,0.0,true,false,wide ? "Show in Files" : "") {
      _editor_return={"view":"files","file":file}
   }
}

fn _editor_draw_header(rs, editor_w) {
   if _hosted && !_gui_dock_enabled() {
      if gui.button("back_to_code","← Editor",0.0,23.0*gui.scale()) { _editor_return={"view":"code"} }
      gui.tooltip("Return to editor   Ctrl+Shift+G")
   }
   if _gui_studio_split() {
      ;; Style and Layout are dock windows of their own.
      return 1
   }
   if !_gui_dock_enabled() {
      def chosen=commands.draw(is_dict(active_scene) ? active_scene : {},_shots.get("labels",[]),_shot,gui.remaining_w()/gui.scale(),_mesh_active(),_gizmo_mode,_gizmo_snap)
      if chosen.len>0 { exec_cmd(chosen) }
   }
   if gui.remaining_w()>=340.0*gui.scale() {
      return gui.tab_strip("editor_sections",["Assets","Scene"],_gui_editor_tab,0.0,28.0*gui.scale())
   }
   gui.combo_box("engine_editor_section","",["Assets","Scene"],_gui_editor_tab,0.0,2)
}

fn _route_asset_browser_result(str file) {
   def requested=file_panel.take_preview()
   if file.len>0 {
      _=asset_preview.dismiss()
      _=_queue_gui_model_load(file)
   } elif requested.len>0 {
      _app_release_pointer_ownership("asset preview")
      _=asset_preview.request(requested,_app_win)
      _invalidate_chrome_frame(2)
   } elif asset_preview.follow(file_panel.selected_file(),_app_win) {
      _invalidate_chrome_frame(2)
   }
}

fn _editor_catalog_tab(bool dense) {
   if ui_profile.gui_trace_enabled() { ui_profile.print_text("[ui:gui-editor] tab_catalog") }
   _gui_show_browser = false
   file_panel.open(to_str(_preferences.get("collection","")))
   _editor_asset_actions()
   _gui_draw_load_status()
   def file=file_panel.draw(_app_win)
   _route_asset_browser_result(file)
}

fn _draw_hierarchy(str id) int {
   _visibility_sync_representation_guard()
   def before_node=viewer_hierarchy.selected_node()
   def before_part=viewer_hierarchy.selected_part()
   def camera_node=int(_shots.get("views",[]).get(_shot,{}).get("node_idx",-1))
   def environment_label=_active_scene_valid() ? "World environment" : ""
   def count=viewer_hierarchy.draw_outliner(id,active_scene,gui.remaining_h(),ui_profile.parity_lock_stats_enabled(),camera_node,environment_label,_scene_selected)
   _=_observe_part_visibility()
   def requested=viewer_hierarchy.take_camera_request()
   if requested>=0 {
      if _select_shot(shots.resolve_node(_shots,requested)) {
         _scene_selected=false
         _selection_overlay_clear_rects()
         _scene_edit_redraw(2)
      }
   }
   if before_node!=viewer_hierarchy.selected_node() || before_part!=viewer_hierarchy.selected_part() {
      _viewport_pick_method=""
      _scene_selected=false
      _selection_overlay_clear_rects()
      _scene_edit_redraw(2)
   }
   def action=viewer_hierarchy.take_action()
   if action=="frame_root" { _frame_viewport_selection(true) }
   elif action=="inspect_properties" { exec_cmd("properties 0") }
   elif action=="inspect_environment" { exec_cmd("properties 1") }
   elif action=="free_view" { _leave_saved_view() _invalidate_chrome_frame(2) }
   elif action=="select_root" { exec_cmd("select") _scene_selection_rect=true _scene_selection_bounds_cache_update() _scene_edit_redraw(2) }
   elif action=="select" { _scene_edit_redraw(2) }
   count
}

fn _editor_hierarchy_tab(bool dense) {
   if ui_profile.gui_trace_enabled() { ui_profile.print_text("[ui:gui-editor] tab_hierarchy") }
   _draw_hierarchy("editor_hierarchy")
}

mut str _theme_file=""
mut str _theme_status=""
mut int _engine_theme_revision=-1
mut list _engine_theme_canvas=[]
mut int _engine_theme_poll_ns=0

fn _engine_theme_redraw() {
   if taa.requested() { taa.invalidate() }
   _invalidate_chrome_frame(3)
}

fn _engine_set_background(list color) bool {
   if color==APP_BG { return false }
   APP_BG=clone(color)
   set_clear_color(APP_BG)
   _engine_theme_redraw()
   true
}

fn _engine_theme_terminal() {
   terminal.set_colors(gui.theme_color_u32("bg_canvas",0.9),gui.theme_color_u32("text"),gui.theme_color_u32("accent"))
}

fn _engine_sync_theme(bool adopt_canvas=false) bool {
   ;; The GUI owns the live palette. Mirror it only when its revision
   ;; changes, never reapply the previous frame's accent to a new theme.
   def revision=gui.theme_revision()
   if !adopt_canvas && revision==_engine_theme_revision { return false }
   def canvas=gui.theme_color("bg_canvas")
   def changed=revision!=_engine_theme_revision
   def background_changed=(adopt_canvas || canvas!=_engine_theme_canvas) && canvas!=APP_BG
   if background_changed {
      APP_BG=clone(canvas)
      set_clear_color(APP_BG)
   }
   _engine_theme_canvas=clone(canvas)
   _gui_accent=clone(gui.accent())
   _engine_theme_revision=revision
   if changed || background_changed {
      _engine_theme_terminal()
      _engine_theme_redraw()
   }
   changed || background_changed
}

fn _engine_startup_theme(dict preferences) {
   ;; The launcher may supply an explicit background/accent, or a host may
   ;; omit both and inherit the shared theme preference. Overrides are local
   ;; to this launch and survive unrelated palette changes.
   _engine_theme_canvas=clone(gui.theme_color("bg_canvas"))
   APP_BG=clone(preferences.get("background",_engine_theme_canvas))
   if preferences.contains("accent") { gui.set_accent(preferences["accent"]) }
   _gui_accent=clone(gui.accent())
   _engine_theme_revision=gui.theme_revision()
   _engine_theme_poll_ns=0
   _engine_theme_terminal()
   ;; Startup config is resolved before the renderer is opened; the window
   ;; setup applies APP_BG on the new backend. A live reconfigure can apply it now.
   if _app_win {
      set_clear_color(APP_BG)
      _engine_theme_redraw()
   }
}

fn _engine_theme_tick() bool {
   ;; GUI idle reuse may skip begin_frame for hundreds of presentations.
   ;; Poll watched files independently so a valid edit can wake that cache.
   def now=ticks()
   if now-_engine_theme_poll_ns>=500000000 {
      _engine_theme_poll_ns=now
      _=gui.poll_theme_file()
   }
   _engine_sync_theme()
}

fn _editor_style_tab() {
   _=_engine_sync_theme()
   mut dict style_state = dict(5)
   style_state["dense"] = gui.dense()
   style_state["scale"] = ui_app.app_preferred_zoom()
   style_state["reset_scale"] = _gui_default_zoom()
   style_state["gap"] = _gui_layout_gap
   style_state["bg"] = APP_BG
   style_state["accent"] = _gui_accent
   def st = demo_editor.draw_style_tab(style_state)
   def f64 before_zoom=ui_app.app_preferred_zoom()
   def f64 next_zoom=float(st.get("scale",before_zoom))
   if bool(st.get("reset_zoom",false)) { _gui_set_zoom(_gui_default_zoom()) }
   elif ui_app.app_absf(before_zoom-next_zoom)>0.001 { _gui_set_zoom(next_zoom) }
   def gap0 = _gui_layout_gap
   _gui_layout_gap = float(st.get("gap", _gui_layout_gap))
   if ui_app.app_absf(gap0-_gui_layout_gap)>0.001 { _gui_layout_dirty=true _gui_layout_warm_frames=4 }
   if bool(st.get("accent_changed", false)) { gui.set_accent(st.get("accent", _gui_accent)) }
   _=_engine_sync_theme()
   if bool(st.get("bg_changed", false)) { _=_engine_set_background(st.get("bg", APP_BG)) }
   if gui.collapsing_header("studio_theme_files","Custom theme file",false) {
      if _theme_file.len==0 { _theme_file=ospath.config_dir()+"/nytrix/studio.json" }
      _theme_file=gui.input_text("studio_theme_path","Theme file",_theme_file,"Path to a JSON theme",0.0)
      gui.layout_row([0.0,0.0],4.0*gui.scale())
      if gui.button("studio_save_theme","Save theme",0.0) {
         def dir=ospath.dirname(_theme_file)
         if dir==ospath.config_dir()+"/nytrix" && !osfs.is_dir(dir) { osfs.make_dir(dir) }
         _theme_status=gui.save_theme_file(_theme_file) ? "Theme saved" : "Choose a writable path."
      }
      if gui.button("studio_load_theme","Load theme",0.0) {
         if gui.load_theme_file(_theme_file) {
            _=_engine_sync_theme(true)
            _theme_status="Theme loaded"
         } else { _theme_status="Check the path and theme format." }
      }
      if _theme_status.len>0 { gui.text_colored(_theme_status,"text_dim") }
   }
}

fn _editor_layout_tab(bool dense, bool compact_header, bool compact, str layout_now, str active_shot) {
   mut dict layout_state = dict(12)
   layout_state["dense"] = bool(dense)
   layout_state["compact_header"] = bool(compact_header)
   layout_state["compact"] = bool(compact)
   layout_state["layout_now"] = to_str(layout_now)
   layout_state["active_shot"] = to_str(active_shot)
   layout_state["layout_items"] = _gui_layout_preset_items
   layout_state["shot_items"] = _gui_shot_preset_items
   layout_state["slot_items"] = _gui_layout_slot_items
   layout_state["probe_overlay"] = _gui_probe_overlay
   layout_state["layout_name"] = _gui_layout_preset_name
   layout_state["shot_name"] = _gui_shot_name
   layout_state["slot_idx"] = _gui_layout_slot_idx
   def res = demo_editor.draw_layout_tab(layout_state)
   _gui_probe_overlay = bool(res.get(0, _gui_probe_overlay))
   _gui_layout_preset_name = to_str(res.get(1, _gui_layout_preset_name))
   _gui_shot_name = to_str(res.get(2, _gui_shot_name))
   _gui_layout_slot_idx = int(res.get(3, _gui_layout_slot_idx))
   if bool(res.get(4, false)) { _gui_layout_dirty = true }
   match to_str(res.get(5, "")) {
      "apply_shot" -> { _gui_apply_shell_shot(_gui_shot_name) }
      "retile" -> { _gui_request_dock_reset() _gui_layout_dirty = true }
      "save_slot" -> {
         _gui_layout_slots[_gui_layout_slot_idx] = _gui_capture_layout_state()
         terminal.log("Saved layout " + to_str(_gui_layout_slot_idx + 1))
      }
      "load_slot" -> {
         if _gui_apply_layout_state(_gui_layout_slots.get(_gui_layout_slot_idx, 0)) {
            terminal.log("Loaded layout " + to_str(_gui_layout_slot_idx + 1))
         }
      }
      "dump_shot", "frame_dump" -> { def _discard_27 = _gui_take_snapshot() }
      "reset_graph" -> {
         _gui_graph_nodes = []
         _gui_graph_links = []
         _gui_init_editor_graph()
      }
      "probe" -> {
         _gui_last_probe_text = ui_diag.probe_text()
         terminal.log(_gui_last_probe_text)
      }
      "print_probe" -> {
         ui_diag.print_probe()
         _gui_last_probe_text = ui_diag.probe_text()
      }
      _ -> {}
   }
}

fn _editor_render_passes() {
   def rows=pipeline.inspect()
   if rows.len==0 || !gui.collapsing_header("game_render_passes","Render callbacks",true) { return }
   for row in rows {
      def str stage=row[0],name=row[1]
      def str timing=to_str(int(row[3])/1000)+" us"
      def bool on=gui.checkbox("pass_"+stage+"_"+name,stage+" / "+name+"   "+timing,row[2])
      if on!=row[2] {
         _=pipeline.enable(stage,name,on)
         _proj_dirty=true
         _static_world_redraw(3)
      }
   }
}

fn _editor_tab_body(bool dense) int {
   if _gui_studio_split() && _gui_editor_tab<=1 {
      _editor_hierarchy_tab(true)
      return 0
   }
   if !_gui_studio_split() && _gui_editor_tab!=0 { file_panel.close() }
   if _gui_editor_tab==0 { _editor_catalog_tab(dense) } else { _editor_hierarchy_tab(dense) }
   0
}

fn _draw_gui_editor() {
   if ui_profile.gui_trace_enabled() { ui_profile.print_text("[ui:gui-editor] begin_window") }
   def prof = ui_profile.enabled()
   mut t_prof = prof ? ui_profile.now() : 0
   mut editor_opts = _gui_has_tiled_peer() ? _gui_pinned_tool_opts(false) : dict(2)
   editor_opts["scrollable"] = false
   _main_loop_trace_once("[ui:gui-editor] fit.before")
   _gui_fit_standalone_editor()
   _main_loop_trace_once("[ui:gui-editor] begin_tool.before")
   def er = _gui_editor_rect
   def title=_gui_studio_split() ? "Hierarchy" : "Editor"
   def tool = ui_editor.begin_tool("editor_main", _gui_show_editor, title,
      float(er.get(0, 20.0)), float(er.get(1, 20.0)),
      float(er.get(2, 520.0)), float(er.get(3, 700.0)), editor_opts)
   _main_loop_trace_once("[ui:gui-editor] begin_tool.after")
   _main_loop_trace_once("[ui:gui-editor] mark.before")
   t_prof = ui_profile.mark_next(prof, "editor_begin_tool", t_prof)
   _main_loop_trace_once("[ui:gui-editor] mark.after")
   _main_loop_trace_once("[ui:gui-editor] body-read.before")
   def body = bool(tool.get(0, false))
   _main_loop_trace_once("[ui:gui-editor] body-read.after")
   _main_loop_trace_once("[ui:gui-editor] close-check.before")
   if bool(tool.get(1, false)) {
      _gui_close_editor_shell()
      return
   }
   _main_loop_trace_once("[ui:gui-editor] close-check.after")
   _main_loop_trace_once("[ui:gui-editor] visible-check.before")
   if !_gui_show_editor {
      return
   }
   _main_loop_trace_once("[ui:gui-editor] visible-check.after")
   if body {
      _main_loop_trace_once("[ui:gui-editor] body.enter")
      def rs = _gui_frame_stats_cache
      _main_loop_trace_once("[ui:gui-editor] metrics2.before")
      def editor_w, editor_h = ui_app.app_window_w("editor_main", 520.0), ui_app.app_window_h("editor_main", 700.0)
      def editor_metrics = demo_editor.chrome_metrics(editor_w, editor_h)
      _main_loop_trace_once("[ui:gui-editor] metrics2.after")
      def compact, dense = bool(editor_metrics.get("compact", false)), bool(editor_metrics.get("dense", false))
      def compact_header = bool(editor_metrics.get("compact_header", false))
      def layout_now, active_shot = _gui_layout_preset_env(), (_gui_shot_name.len > 0) ? _gui_shot_name : "full_editor"
      if ui_profile.gui_trace_enabled() { ui_profile.print_text("[ui:gui-editor] intro") }
      _main_loop_trace_once("[ui:gui-editor] sanitize.before")
      _gui_sanitize_workspace_state()
      _main_loop_trace_once("[ui:gui-editor] sanitize.after")
      def prev_visible = demo_editor.visibility_snapshot(_gui_show_gallery, _gui_show_probe, _gui_show_browser, false, _gui_show_workspace, _gui_show_graph, _gui_show_inspector)
      t_prof = ui_profile.mark_next(prof, "editor_prep", t_prof)
      _main_loop_trace_once("[ui:gui-editor] header.before")
      _gui_editor_tab = _editor_draw_header(rs, editor_w)
      _main_loop_trace_once("[ui:gui-editor] header.after")
      t_prof = ui_profile.mark_next(prof, "editor_header", t_prof)
      if !_gui_studio_split() { gui.separator() }
      if ui_profile.gui_trace_enabled() { ui_profile.print_text("[ui:gui-editor] body") }
      t_prof = ui_profile.mark_next(prof, "editor_tabs", t_prof)
      _main_loop_trace_once("[ui:gui-editor] tab-body.before")
      _editor_tab_body(dense)
      _main_loop_trace_once("[ui:gui-editor] tab-body.after")
      t_prof = ui_profile.mark_next(prof, "editor_tab_body", t_prof)
      _gui_sync_workspace_visibility()
      if demo_editor.visibility_changed(prev_visible, _gui_show_gallery, _gui_show_probe, _gui_show_browser, false, _gui_show_workspace, _gui_show_graph, _gui_show_inspector) {
         _gui_layout_dirty = true
         _gui_layout_warm_frames = 4
      }
      def last_dump_path, last_probe_text = _gui_last_dump_path ? to_str(_gui_last_dump_path) : "", _gui_last_probe_text ? to_str(_gui_last_probe_text) : ""
      demo_editor.draw_footer(last_dump_path, last_probe_text, ui_profile.gui_trace_enabled(), editor_w)
      if prof { ui_profile.mark("editor_footer", t_prof) }
   }
   if ui_profile.gui_trace_enabled() { ui_profile.print_text("[ui:gui-editor] end_window") }
   ui_editor.end_tool()
}

fn _apply_tool_close_state(st, break_dock=true) bool {
   if !bool(st.get("closed", false)) { return false }
   if break_dock && _gui_workspace_mode == 1 { _gui_workspace_mode = 0 }
   _gui_layout_dirty = true
   _gui_layout_warm_frames = 4
   true
}

fn _draw_gui_gallery(phase) {
   _=_engine_sync_theme()
   mut dict gallery_state = dict(19)
   gallery_state["show"] = _gui_show_gallery
   gallery_state["tab"] = _gui_gallery_tab
   gallery_state["context_items"] = _gui_demo_context_items
   gallery_state["combo"] = _gui_demo_combo
   gallery_state["radio"] = _gui_demo_radio
   gallery_state["toggle_a"] = _gui_demo_toggle_a
   gallery_state["toggle_b"] = _gui_demo_toggle_b
   gallery_state["progress"] = _gui_demo_progress
   gallery_state["float"] = _gui_demo_float
   gallery_state["int"] = _gui_demo_int
   gallery_state["accent"] = _gui_accent
   gallery_state["phase"] = phase
   gallery_state["frame_stats"] = _gui_frame_stats_cache
   gallery_state["renderer_hotspot"] = _gui_renderer_hotspot_cache
   gallery_state["last_frame_ms"] = _last_frame_ms
   gallery_state["last_draw_ms"] = _last_draw_ms
   gallery_state["last_ui_ms"] = _last_ui_ms
   gallery_state["fps"] = fps
   gallery_state["model_count"] = _model_names.len
   def st = viewer_tools.draw_gallery(gallery_state)
   _gui_show_gallery, _gui_demo_toggle_a, _gui_demo_toggle_b =
   bool(st.get("show", _gui_show_gallery)), bool(st.get("toggle_a", _gui_demo_toggle_a)), bool(st.get("toggle_b", _gui_demo_toggle_b))
   _gui_gallery_tab, _gui_demo_combo, _gui_demo_radio, _gui_demo_int =
   int(st.get("tab", _gui_gallery_tab)), int(st.get("combo", _gui_demo_combo)), int(st.get("radio", _gui_demo_radio)), int(st.get("int", _gui_demo_int))
   _gui_demo_progress, _gui_demo_float =
   float(st.get("progress", _gui_demo_progress)), float(st.get("float", _gui_demo_float))
   _=_engine_sync_theme()
   def action = to_str(st.get("action", ""))
   if action == "primary" { terminal.log("Primary button clicked") }
   elif action == "small" { terminal.log("Small button clicked") }
   _apply_tool_close_state(st)
}

fn _draw_gui_graph() {
   _gui_init_editor_graph()
   mut dict graph_state = dict(4)
   graph_state["show"] = _gui_show_graph
   graph_state["nodes"] = _gui_graph_nodes
   graph_state["links"] = _gui_graph_links
   graph_state["workspace_grid"] = _gui_workspace_grid
   def st = viewer_tools.draw_graph(graph_state)
   _gui_show_graph, _gui_graph_nodes, _gui_graph_links =
   bool(st.get("show", _gui_show_graph)), st.get("nodes", _gui_graph_nodes), st.get("links", _gui_graph_links)
   if to_str(st.get("action", "")) == "reset_graph" { _gui_init_editor_graph() }
   _apply_tool_close_state(st)
}

fn _inspector_state(any rs, int part_count, int mat_mask) any {
   _scene_pref_cache_update(_loaded_scene_name)
   mut display_rs = rs
   mut display_part_count = part_count
   if ui_profile.parity_lock_stats_enabled() {
      display_rs = {
         "draws": 0, "dynamic_draws": 0, "static_draws": 0, "indexed_draws": 0,
         "flushes": 0, "pipeline_binds": 0, "descriptor_binds": 0, "submitted_vertices": 0
      }
      display_part_count = 0
   }
   def selected_path = (_gui_model_selected_name.len > 0) ? ui_assets.resolve_gltf_asset_path(_gui_model_selected_name) : "<no selected model>"
   def selected_part_idx = viewer_hierarchy.selected_part()
   def selected_part_mat_idx = viewer_hierarchy.selected_material()
   mut selected_material_idx = _gui_material_selected_idx
   if selected_part_idx >= 0 && selected_part_idx != _gui_material_selected_part_idx && selected_part_mat_idx >= 0 {
      selected_material_idx = selected_part_mat_idx
      _gui_material_selected_idx = selected_material_idx
      _gui_material_selected_part_idx = selected_part_idx
   }
   def edit_scale = is_dict(active_scene) ? float(active_scene.get("edit_scale", 1.0)) : 1.0
   mut dict st = dict(64)
   st["appearance_panel"] = _gui_show_editor
   st["compact_studio"] = _gui_show_editor
   st["studio_page"] = -1
   st["own_windows"] = _gui_show_editor
   st["focus_material"] = _viewport_focus_material
   st["focus_property"] = _viewport_focus_property
   st["orbit_gain"] = _orbit_gain
   st["pan_gain"] = _pan_gain
   st["tab"] = _gui_inspector_tab
   st["tab_items"] = viewer_inspector.TAB_ITEMS
   if is_dict(active_scene) {
      st["shots"] = _shots
      st["shot"] = _shot
   }
   st["renderer"] = display_rs
   st["renderer_hotspot"] = _gui_renderer_hotspot_cache
   st["scene"] = is_dict(active_scene) ? active_scene : dict(0)
   st["visibility_locked"] = _visibility_locked()
   st["has_scene"] = is_dict(active_scene)
   st["show_scene"] = show_scene
   st["scene_name"] = _loaded_scene_name
   st["selected_path"] = selected_path
   st["part_count"] = display_part_count
   st["mat_mask"] = mat_mask
   st["selected_part"] = selected_part_idx
   st["selected_node"] = viewer_hierarchy.selected_node()
   st["selection_kind"] = viewer_hierarchy.selected_kind()
   st["selected_material"] = selected_material_idx
   st["anim_count"] = _anim_count
   st["anim_idx"] = _anim_idx
   st["anim_time"] = _anim_time
   st["anim_duration"] = _anim_duration
   st["anim_enabled"] = _anim_enabled
   st["anim_speed"] = _anim_speed
   st["gizmo_mode"] = _gizmo_mode
   st["gizmo_axis"] = _gizmo_axis
   st["move_grid"] = _move_grid
   st["angle_grid"] = _angle_grid
   st["scale_grid"] = _scale_grid
   st["gizmo_snap"] = _gizmo_snap
   st["gizmo_precise"] = _gizmo_precise
   st["gizmo_ruler"] = _gizmo_ruler
   st["scene_selected"] = _scene_selected
   st["selection_rect"] = _gui_show_editor ? _viewport_bounds : _scene_selection_rect
   def int idx=is_dict(active_scene) && !_scene_selected ? placement.target(active_scene,selected_part_idx) : -1
   def placed=is_dict(active_scene) ? placement.values(active_scene,idx) : {}
   if _gui_show_editor && is_dict(active_scene) && active_scene.contains("layout_saved") {
      st["placement_index"]=idx
      def ids=viewer_hierarchy.selected_parts()
      st["placement_count"]=idx<0 ? 1 : ids.len
      mut bool dirty=placement.dirty(active_scene,idx)
      if idx>=0 && ids.len>1 {
         for i in ids { if !dirty && placement.dirty(active_scene,i) { dirty=true break } }
      }
      st["placement_dirty"]=dirty
      st["placement_path"]=placement.path_for(active_scene)
   }
   st["edit_tx"] = is_dict(placed) ? float(placed.get("edit_tx", 0.0)) : 0.0
   st["edit_ty"] = is_dict(placed) ? float(placed.get("edit_ty", 0.0)) : 0.0
   st["edit_tz"] = is_dict(placed) ? float(placed.get("edit_tz", 0.0)) : 0.0
   st["edit_rx"] = is_dict(placed) ? float(placed.get("edit_rx", 0.0)) : 0.0
   st["edit_ry"] = is_dict(placed) ? float(placed.get("edit_ry", 0.0)) : 0.0
   st["edit_rz"] = is_dict(placed) ? float(placed.get("edit_rz", 0.0)) : 0.0
   st["edit_sx"] = is_dict(placed) ? float(placed.get("edit_sx", idx<0 ? edit_scale : 1.0)) : 1.0
   st["edit_sy"] = is_dict(placed) ? float(placed.get("edit_sy", idx<0 ? edit_scale : 1.0)) : 1.0
   st["edit_sz"] = is_dict(placed) ? float(placed.get("edit_sz", idx<0 ? edit_scale : 1.0)) : 1.0
   st["cam_x"] = _cam_px
   st["cam_y"] = _cam_py
   st["cam_z"] = _cam_pz
   st["yaw"] = _h_yaw
   st["pitch"] = _h_pch
   st["fov"] = _cam_fov
   st["speed"] = _spd
   st["sens"] = _sens
   st["rmb_sens"] = _rmb_look_sens_mul
   st["drag"] = _drag
   st["damp"] = _damp
   st["is_ortho"] = is_ortho
   st["ortho_zoom"] = _ortho_zoom
   st["camera_aspect"] = _camera_view_aspect()
   st["camera_near"] = is_ortho && !_authored_lens ? -1000.0 : _shot_near
   st["camera_far"] = _projection_far
   st["cursor_lock"] = _cursor_lock_enabled
   st["stats"] = APP_STATS
   st["wire"] = APP_WIRE
   st["bg"] = APP_BG
   st["gui_scale"] = ui_app.app_preferred_zoom()
   st["layout_gap"] = _gui_layout_gap
   st["workspace_grid"] = _gui_workspace_grid
   st["workspace_major"] = _gui_workspace_major
   st["viewport_helpers"] = _viewport_helpers
   st["viewport_grid"] = _gizmo_ruler
   st["viewport_axes"] = _viewport_axes
   st["viewport_transform"] = _viewport_transform
   st["viewport_bounds"] = _viewport_bounds
   st["viewport_orientation"] = _viewport_orientation
   mut list hud_items=[]
   mut int hud_i=0
   while hud_i<perf_hud.mode_count() { hud_items=hud_items.append(perf_hud.mode_name(hud_i)) hud_i+=1 }
   st["hud_mode"] = perf_hud.mode()
   st["hud_mode_items"] = hud_items
   st["lab_command"] = _gui_lab_command
   st["lab_status"] = _gui_lab_status
   st["lab_ui_profile"] = ui_profile.env_truthy_cached("NY_UI_PROFILE")
   st["lab_gui_trace"] = ui_profile.env_truthy_cached("NY_UI_GUI_TRACE")
   st["lab_group_trace"] = ui_profile.env_truthy_cached("NY_UI_GROUP_TRACE")
   st["lab_input_trace"] = ui_profile.env_truthy_cached("NY_UI_INPUT_TRACE")
   st["env_mode"] = _gui_env_mode
   st["env_items"] = _gui_env_mode_items
   st["skybox_enabled"] = skybox_enabled
   st["skybox_tex"] = skybox_tex_id
   st["skybox_spec_tex"] = skybox_spec_tex_id
   st["compare_env_tex"] = compare_env_tex_id
   st["neutral_env_tex"] = neutral_env_tex_id
   st["scene_env_sensitive"] = is_dict(active_scene) && bool(active_scene.get("scene_env_sensitive_materials", false))
   st["pref_studio"] = _scene_pref_studio
   st["pref_neutral"] = _scene_pref_neutral
   st["pref_reflect"] = _scene_pref_reflect
   st["pref_visible"] = _scene_pref_visible
   st["pref_optical"] = _scene_pref_optical
   st["msaa"] = APP_MSAA
   st["msaa_items"] = _gui_msaa_items
   st["vsync"] = APP_VSYNC
   st["filter_linear"] = APP_FILTER_LINEAR
   st["backend"] = active_backend_name
   st["dpi_scale"] = _gui_dpi_scale
   st["last_frame_ms"] = _last_frame_ms
   st["last_update_ms"] = _last_update_ms
   st["last_world_ms"] = _last_world_ms
   st["last_draw_ms"] = _last_draw_ms
   st["last_ui_ms"] = _last_ui_ms
   st["win_w"] = _win_w
   st["win_h"] = _win_h
   st["term_open"] = _term_open
   st["inspector_w"] = ui_app.app_window_w("inspector", 390.0)
   st["last_dump"] = _gui_last_dump_path
   st["window_backend"] = backend()
   st
}

fn _apply_inspector_result(st) any {
   if !is_dict(st) { return 0 }
   _=_observe_part_visibility()
   def visibility_locked=_visibility_locked()
   if visibility_locked { _visibility_discard_alternates() }
   def old_msaa, old_vsync, old_filter = APP_MSAA, APP_VSYNC, APP_FILTER_LINEAR
   _orbit_gain = float(st.get("orbit_gain",_orbit_gain))
   _pan_gain = float(st.get("pan_gain",_pan_gain))
   _gui_inspector_tab = int(st.get("tab", _gui_inspector_tab))
   if st.get("lighting_changed", false) {
      if taa.requested() { taa.invalidate() }
      _static_world_redraw(3)
   }
   if st.get("options_changed",false) { _tuned=true _refresh_graphics() }
   _store_tuned()
   if st.contains("debug_view") { _debug_show(to_str(st["debug_view"])) }
   if st.contains("copy_text") {
      def bool copied=_app_win && bool(window.set_clipboard(_app_win,to_str(st["copy_text"])))
      terminal.log((copied ? "Copied · " : "")+to_str(st["copy_text"]))
   }
   if st.get("fxaa_changed", false) || st.get("taa_changed", false) {
      _render_set_next_frame_load_color(false)
      _static_world_color_reuse_reset()
      _static_world_redraw(3)
      ;; The checkbox is drawn after the world. Keep idle present-only reuse
      ;; from holding that previous world on the first frame of the new mode.
      _gui_layout_warm_frames = max(_gui_layout_warm_frames, 2)
   }
   def old_anim_enabled = _anim_enabled
   _anim_enabled = !visibility_locked && bool(st.get("anim_enabled", _anim_enabled))
   if old_anim_enabled != _anim_enabled {
      def _discard_anim_sync = _sync_scene_anim_playing_flag()
   }
   _anim_speed = float(st.get("anim_speed", _anim_speed))
   if !visibility_locked && st.contains("clip_request") {
      def requested = int(st.get("clip_request"))
      if requested == -1 {
         _anim_idx = -1
         _anim_duration = float(active_scene.get("merged_duration", _anim_duration))
      } else { _anim_select(requested) }
      _seek_clip(0.0)
   } elif !visibility_locked && st.contains("seek") { _seek_clip(float(st.get("seek"))) }
   if st.get("pose_changed",false) && _pose_active() { _pose_refresh() }
   if _apply_gizmo_options({"mode":st.get("gizmo_mode",_gizmo_mode),"axis":st.get("gizmo_axis",_gizmo_axis),
         "snap":st.get("gizmo_snap",_gizmo_snap),"precise":st.get("gizmo_precise",_gizmo_precise),
         "grid":st.get("gizmo_ruler",_gizmo_ruler),"move_grid":st.get("move_grid",_move_grid),
         "angle_grid":st.get("angle_grid",_angle_grid),"scale_grid":st.get("scale_grid",_scale_grid)}) {
      _scene_edit_redraw(2)
   }
   if !gui.mouse_down() { _inspector_editing = false }
   if st.contains("geometry_view") { exec_cmd("shading "+st["geometry_view"]) }
   if st.contains("placement_action") && is_dict(active_scene) {
      def int idx=int(st.get("placement_index",-1))
      def action=st["placement_action"]
      if action=="save" {
         def ok=placement.save(active_scene,idx,viewer_hierarchy.selected_parts())
         active_scene["placement_status"]=ok ? "Layout saved" : "Cannot save layout"
         terminal.log(active_scene["placement_status"]+"  "+placement.path_for(active_scene))
      } else {
         def changed=commands.edit_group(active_scene,idx,viewer_hierarchy.selected_parts(),{},true,0,action)
         active_scene["placement_status"]=changed ? "" : "Cannot reset selection"
      }
      _scene_selection_bounds_cache_clear()
      _scene_edit_redraw(3)
   }
   if bool(st.get("transform_changed", false)) && is_dict(active_scene) {
      active_scene["placement_status"]=""
      def applied=commands.edit_group(active_scene,int(st.get("placement_index",-1)),viewer_hierarchy.selected_parts(),st,!_inspector_editing)
      _inspector_editing = gui.mouse_down() && (applied || _inspector_editing)
      if !applied { active_scene["placement_status"]="Invalid transform for selection" }
      _scene_selection_bounds_cache_clear()
      _scene_edit_redraw(3)
   }
   if bool(st.get("selection_changed", false)) {
      _scene_selected = bool(st.get("scene_selected", _scene_selected)) && is_dict(active_scene) && show_scene && _scene_editor_tools_enabled()
      if _gui_show_editor { _viewport_bounds = bool(st.get("selection_rect", _viewport_bounds)) }
      else { _scene_selection_rect = bool(st.get("selection_rect", _scene_selection_rect)) }
      if _scene_selected {
         _scene_selection_bounds_cache_update()
         _scene_edit_redraw(2)
      } else {
         _selection_overlay_clear_rects()
         _scene_selection_bounds_cache_clear()
         _scene_edit_redraw(2)
      }
      _sync_cursor_state("inspect selection")
   }
   _cam_px, _cam_py, _cam_pz = float(st.get("cam_x", _cam_px)), float(st.get("cam_y", _cam_py)), float(st.get("cam_z", _cam_pz))
   def f64 inspect_fov = float(st.get("fov", _cam_fov))
   if inspect_fov != _cam_fov { _cam_fov_user = inspect_fov }
   _h_yaw, _h_pch, _cam_fov = float(st.get("yaw", _h_yaw)), float(st.get("pitch", _h_pch)), inspect_fov
   _spd, _sens = float(st.get("speed", _spd)), float(st.get("sens", _sens))
   _rmb_look_sens_mul = float(st.get("rmb_sens", _rmb_look_sens_mul))
   _drag, _damp = float(st.get("drag", _drag)), float(st.get("damp", _damp))
   _ortho_zoom = float(st.get("ortho_zoom", _ortho_zoom))
   if bool(st.get("projection_changed", false)) { _set_projection_mode(bool(st.get("is_ortho", is_ortho))) }
   if bool(st.get("camera_changed", false)) { _leave_saved_view() _gui_apply_camera_state() }
   if bool(st.get("stats", APP_STATS)) != APP_STATS { exec_cmd("stats") }
   if bool(st.get("wire_changed", false)) { _=scene_style.sweep("") passes.clear_target() APP_WIRE = bool(st.get("wire", APP_WIRE)) set_wireframe(APP_WIRE) }
   show_scene = bool(st.get("show_scene", show_scene))
   if bool(st.get("cursor_changed", false)) {
      _cursor_lock_enabled = bool(st.get("cursor_lock", _cursor_lock_enabled))
      _focus_look_suspended = !_cursor_lock_enabled
      if !_cursor_lock_enabled { _stop_rmb_look("inspect cursor unlock") }
      _sync_cursor_state("inspect cursor lock")
   }
   _gui_material_selected_idx = int(st.get("selected_material", _gui_material_selected_idx))
   _gui_material_selected_part_idx = int(st.get("selected_part", _gui_material_selected_part_idx))
   if bool(st.get("material_changed", false)) && is_dict(active_scene) {
      def tweak = st.get("material_tweak", dict(0))
      if is_dict(tweak) {
         active_scene = scene_engine.scene_apply_material_tweak(active_scene,
            int(tweak.get("mat_idx", -1)),
            tweak,
            float(tweak.get("metallic", 1.0)),
            float(tweak.get("roughness", 1.0)))
      }
   }
   if bool(st.get("bg_changed", false)) { _=_engine_set_background(st.get("bg", APP_BG)) }
   def f64 before_zoom=ui_app.app_preferred_zoom()
   def f64 next_zoom=float(st.get("gui_scale",before_zoom))
   if bool(st.get("scale_changed",false)) || ui_app.app_absf(before_zoom-next_zoom)>0.001 { _gui_set_zoom(next_zoom) }
   ;; Apply scale with the next frame's font and layout setup, not halfway
   ;; through drawing docked panels at two different metrics.
   def gap0 = _gui_layout_gap
   _gui_layout_gap = float(st.get("layout_gap", _gui_layout_gap))
   _gui_workspace_grid = float(st.get("workspace_grid", _gui_workspace_grid))
   _gui_workspace_major = int(st.get("workspace_major", _gui_workspace_major))
   if bool(st.get("viewport_changed", false)) {
      def vp=_viewport_options()
      vp["helpers"]=bool(st.get("viewport_helpers",_viewport_helpers))
      vp["grid"]=bool(st.get("viewport_grid",_gizmo_ruler))
      vp["axes"]=bool(st.get("viewport_axes",_viewport_axes))
      vp["transform"]=bool(st.get("viewport_transform",_viewport_transform))
      vp["bounds"]=bool(st.get("viewport_bounds",_viewport_bounds))
      vp["orientation"]=bool(st.get("viewport_orientation",_viewport_orientation))
      _=_apply_viewport_options(vp)
   }
   if bool(st.get("lab_flags_changed", false)) {
      _=ui_profile.set_bool("NY_UI_PROFILE", bool(st.get("lab_ui_profile", false)))
      _=ui_profile.set_bool("NY_UI_GUI_TRACE", bool(st.get("lab_gui_trace", false)))
      _=ui_profile.set_bool("NY_UI_GROUP_TRACE", bool(st.get("lab_group_trace", false)))
      _=ui_profile.set_bool("NY_UI_INPUT_TRACE", bool(st.get("lab_input_trace", false)))
   }
   if st.contains("hud_mode_request") {
      if perf_hud.set_mode(int(st.get("hud_mode_request", perf_hud.mode()))) {
         if !APP_STATS { perf_hud.reset() APP_STATS=true }
         _invalidate_chrome_frame(3)
      }
   }
   _gui_lab_command = to_str(st.get("lab_command", _gui_lab_command))
   if bool(st.get("layout_changed", false)) || ui_app.app_absf(gap0 - _gui_layout_gap) > 0.001 { _gui_layout_dirty = true _gui_layout_warm_frames = 4 }
   _gui_env_mode = int(st.get("env_mode", _gui_env_mode))
   skybox_enabled = bool(st.get("skybox_enabled", skybox_enabled))
   APP_MSAA = int(st.get("msaa", APP_MSAA))
   APP_VSYNC = bool(st.get("vsync", APP_VSYNC))
   APP_FILTER_LINEAR = bool(st.get("filter_linear", APP_FILTER_LINEAR))
   if APP_MSAA != old_msaa { terminal.log("MSAA queued for next renderer init: " + to_str(APP_MSAA)) }
   if APP_VSYNC != old_vsync { terminal.log("VSync queued for next renderer init: " + (APP_VSYNC ? "on" : "off")) }
   if APP_FILTER_LINEAR != old_filter { terminal.log("Texture filter queued for next renderer init: " + (APP_FILTER_LINEAR ? "on" : "off")) }
   match to_str(st.get("action", "")) {
      "lab_exec" -> {
         def line=str.strip(_gui_lab_command)
         if line.len>0 {
            terminal.log("> "+line)
            exec_cmd(line)
            _gui_lab_status="Ran: "+line
            _gui_lab_command=""
         }
      }
      "body_edit" -> {
         _edit_body(int(st.get("edit_node")), to_str(st.get("node_action")), st.get("body_config"))
      }
      "physics_pose" -> { _publish_physics_pose() }
      "physics" -> { _physics_command(to_str(st.get("physics_cmd"))) }
      "save_camera" -> { _save_camera_copy() }
      "open_mesh_copy" -> {
         if !_visibility_reject("Mesh editor") {
            _requested_scene = int(_shots.get("scene",0))
            _gui_inspector_tab = 1
            _queue_gui_model_load(st.get("mesh_path",""))
         }
      }
      "shot" -> { _select_shot(int(st.get("shot", -1))) }
      "subscene" -> {
         if is_dict(active_scene) {
            _requested_scene = int(st.get("scene_idx", -1))
            _queue_gui_model_load(to_str(active_scene.get("procedural_spec",active_scene.get("gltf_path",""))))
         }
      }
      "autofit" -> { def _discard_48 = _cmd_autofit(true) }
      "lookat" -> { def _discard_49 = _cmd_lookat(true) }
      "unload" -> { def _discard_unload = _queue_gui_unload_scene() }
      "ground" -> { exec_cmd("ground") }
      "reset_transform" -> { _reset_root_transform() }
      "ensure_skybox" -> { def _discard_env = _ensure_visible_skybox_ready() }
      "load_skybox" -> { _load_skybox() }
      "lighting_off" -> { _gui_env_mode = 4 }
      "probe" -> { _gui_last_probe_text = ui_diag.probe_text() terminal.log(_gui_last_probe_text) }
      "retile" -> { _gui_layout_dirty = true _gui_layout_warm_frames = 4 }
      _ -> {}
   }
}

fn _open_page(int page) {
   "Bring up the window that holds an inspector page, or the group of the selected object."
   _stop_rmb_look("focus inspector")
   if !_gui_show_editor { _gui_open_default_editor() }
   _start_pose=false
   def str id=sections.page_window(page)
   if id!="" { sections.open(id) _section_jump=page }
   else {
      _gui_show_inspector=true
      _gui_inspector_tab=page==5 || page==6 ? page : 0
      if page==9 { _viewport_focus_material=true } else { _viewport_focus_property=true }
      gui.show_window("inspector",true)
      gui.focus_window("inspector")
   }
   _invalidate_chrome_frame(4)
}

;; The page whose first group a shortcut wants unfolded.
mut int _section_jump= -1

fn _draw_gui_workspace_tools() {
   ;; Style and Layout share the hierarchy's dock as tabs.
   for id in ["studio_style","studio_layout"] {
      if !sections.shown(id) { continue }
      def bool docked=gui.window_docked(id)
      def tool=ui_editor.begin_tool(id,true,id=="studio_style" ? "Style" : "Layout",80.0,70.0,320.0,480.0,
         {"scrollable":true,"closable":true,"collapsible":false,"titlebar":!docked,"movable":!docked,"resizable":!docked})
      if bool(tool.get(1,false)) { continue }
      if bool(tool.get(0,false)) {
         if id=="studio_style" { _editor_style_tab() }
         else { _editor_layout_tab(gui.dense(),true,true,_gui_layout_preset_env(),_gui_shot_name.len>0 ? _gui_shot_name : "full_editor") }
      }
      ui_editor.end_tool()
   }
}

fn _inspector_pad(list sample=[]) {
   def str window=to_str(gui._focused_window)
   if window!="inspector" {
      mut bool found=false
      for row in sections.rows() {
         if row[0]==window && int(row[2])>=0 && sections.shown(window) { found=true break }
      }
      if !found { return }
   }
   if !gamepad.poll(true,sample) { return }
   gamepad.mapped(false)
   mut int key=0,mods=0
   if gamepad.pressed(gamepad.B) { key=uin.KEY_ESCAPE }
   elif gamepad.pressed(gamepad.A) { key=uin.KEY_ENTER }
   elif gamepad.pressed(gamepad.LEFT) { key=uin.KEY_LEFT }
   elif gamepad.pressed(gamepad.RIGHT) { key=uin.KEY_RIGHT }
   elif gamepad.pressed(gamepad.UP) {
      key=gui.any_popup_open() ? uin.KEY_UP : uin.KEY_TAB
      if key==uin.KEY_TAB { mods=MOD_SHIFT }
   } elif gamepad.pressed(gamepad.DOWN) { key=gui.any_popup_open() ? uin.KEY_DOWN : uin.KEY_TAB }
   if key!=0 {
      _=gui.feed_event(EVENT_KEY_PRESSED,{"key":key,"mods":mods})
      _invalidate_chrome_frame(2)
   }
}

fn _draw_gui_sections() {
   _draw_gui_workspace_tools()
   if is_dict(active_scene) && active_scene.get("preview_material",-1)>=0 && !sections.shown("materials") {
      _=scene_engine.scene_material_preview(active_scene,-1)
      materials.close()
      _scene_edit_redraw(3)
   }
   for r in sections.rows() {
      def str id=to_str(r[0])
      def int page=int(r[2])
      def bool game_page=id=="studio_game"
      if (page== -1 && !game_page) || !sections.shown(id) { continue }
      if game_page && !game.registered() { sections.close(id) continue }
      def bool docked=gui.window_docked(id)
      def opts={"scrollable":true,"closable":true,"collapsible":false,"titlebar":!docked,"movable":!docked,"resizable":!docked}
      def tool=ui_editor.begin_tool(id,true,to_str(r[1]),float(_win_w)-400.0,60.0,340.0,520.0,opts)
      if bool(tool.get(1,false)) { continue }
      if bool(tool.get(0,false)) {
         if page== -2 {
            mut dict change={}
            mut str action=""
            if id=="materials" {
               def records=is_dict(active_scene) ? active_scene.get("mat_records",[]) : []
               materials.draw(change,_gui_material_selected_idx<records.len ? _gui_material_selected_idx : -1)
               if is_dict(active_scene) && (change.contains("shader_pixels") || change.get("clear_shader",false)) {
                  if !scene_engine.scene_material_preview(active_scene,change.get("shader_material",-1),change.get("shader_pixels",nil)) {
                     gui.text("Could not bind the preview texture.")
                  }
                  _scene_edit_redraw(3)
               }
               if change.get("material_changed",false) { _scene_edit_redraw(3) }
            }
            else { action=expo.draw(is_dict(active_scene) ? active_scene : {},_gui_frame_stats_cache,commands.catalog(),change,_gui_frame_stats_refresh_frame) }
            if change.len>0 { _apply_inspector_result(change) }
            if action!="" { exec_cmd(action) }
         } elif game_page {
            _editor_render_passes()
            game.panel(active_scene)
         } else {
            def mat_mask=is_dict(active_scene) ? int(active_scene.get("material_feature_mask",0)) : 0
            mut st=_inspector_state(_gui_frame_stats_cache,_gui_scene_parts_cache,mat_mask)
            st["studio_page"]=page
            st["focus_material"]=false
            st["focus_property"]=_section_jump>=0 && sections.page_window(_section_jump)==id
            if st["focus_property"] { _section_jump= -1 }
            _apply_inspector_result(viewer_inspector.draw_body(st))
         }
      }
      ui_editor.end_tool()
   }
}

fn _draw_gui_inspector() {
   _visibility_sync_representation_guard()
   if _start_pose && is_dict(active_scene) { _gui_inspector_tab = 5 _start_pose = false _viewport_focus_property=true }
   if _gui_show_editor && (_viewport_focus_material || _viewport_focus_property) {
      _=gui.reset_window_scroll("inspector")
   }
   def inspector_opts = _gui_show_editor ? _gui_pinned_tool_opts(true) : dict(0)
   def ir = _gui_inspector_rect
   def tool = ui_editor.begin_tool("inspector", _gui_show_inspector, asset_preview.active() ? "Inspector · Scene" : "Inspector",
      float(ir.get(0, 860.0)), float(ir.get(1, 20.0)),
      float(ir.get(2, 390.0)), float(ir.get(3, 430.0)), inspector_opts)
   def body = bool(tool.get(0, false))
   if _gui_close_tool_window("inspector") || bool(tool.get(1, false)) {
      if _gui_show_editor && _gui_workspace_mode == 1 {
         _gui_close_editor_shell()
      } else {
         _gui_show_inspector = false
      }
      return
   }
   if !_gui_show_inspector {
      return
   }
   if body {
      def rs = _gui_frame_stats_cache
      def part_count = _gui_scene_parts_cache
      def mat_mask = (is_dict(active_scene)) ? int(active_scene.get("material_feature_mask", 0)) : 0
      _apply_inspector_result(viewer_inspector.draw_body(_inspector_state(rs, part_count, mat_mask)))
      _viewport_focus_material=false
      _viewport_focus_property=false
   }
   ui_editor.end_tool()
   if _gui_show_editor {
      codeview.draw(float(ir.get(0,_win_w)),float(_win_w),float(_win_h))
      if codeview.take_open() { _=_open_source() }
   }
}

fn _draw_gui_probe() {
   mut dict probe_state = dict(10)
   probe_state["show"] = _gui_show_probe
   probe_state["win"] = _app_win
   probe_state["layout"] = _gui_layout_preset_env()
   probe_state["shot"] = (_gui_shot_name.len > 0) ? _gui_shot_name : "<live>"
   probe_state["scene"] = _loaded_scene_name
   probe_state["fps"] = fps
   probe_state["win_w"] = _win_w
   probe_state["win_h"] = _win_h
   probe_state["last_frame_ms"] = _last_frame_ms
   probe_state["last_probe_text"] = _gui_last_probe_text
   def st = viewer_tools.draw_probe(probe_state)
   _gui_show_probe = bool(st.get("show", _gui_show_probe))
   def action = to_str(st.get("action", ""))
   if action == "refresh" {
      _gui_last_probe_text = ui_diag.probe_text()
      terminal.log(_gui_last_probe_text)
   }
   _apply_tool_close_state(st)
}

fn _draw_gui_workspace() {
   mut dict workspace_state = dict(7)
   workspace_state["show"] = _gui_show_workspace
   workspace_state["grid"] = _gui_workspace_grid
   workspace_state["major"] = _gui_workspace_major
   workspace_state["cam_x"] = _cam_px
   workspace_state["cam_y"] = _cam_py
   workspace_state["cam_z"] = _cam_pz
   workspace_state["font"] = _ui_font()
   def st = viewer_tools.draw_workspace(workspace_state)
   _gui_show_workspace, _gui_workspace_grid, _gui_workspace_major =
   bool(st.get("show", _gui_show_workspace)), float(st.get("grid", _gui_workspace_grid)), int(st.get("major", _gui_workspace_major))
   _apply_tool_close_state(st)
}

;; overlay
fn _prepare_gui_overlay_pass() {
   def pt_p_on = _pt_collecting
   def pt_p0 = pt_p_on ? ticks() : 0
   viewer_overlay.prepare_pass(_win_w, _win_h, M_UI_OVERLAY)
   set_font(_ui_font())
   if pt_p_on { _pt_record(_PT_PREP, ticks() - pt_p0) }
}

fn _draw_editor_backdrop(phase, ww, wh) {
   if !_gui_enabled_now() {
      return
   }
   if is_dict(active_scene) && show_scene {
      return
   }
   if !_gui_probe_mode_enabled() {
      return
   }
   viewer_overlay.draw_backdrop(float(ww), float(wh), 0.86)
   return
}

fn _loading_viewport(any ww,any wh) list {
   if _gui_enabled_now() && _gui_dock_enabled() && _gui_dock_ready {
      def area=gui.dock_spacer_rect("engine","@viewport")
      if area.len==4 && float(area[2])>0.0 { return area }
   }
   [0.0,0.0,float(ww),float(wh)]
}

fn _draw_loading_overlay(phase, ww, wh) {
   if (!_scene_load_async_active() && !_scene_load_finalizing) || _proof_dump_active() { return }
   _prepare_gui_overlay_pass()
   def area=_loading_viewport(ww,wh)
   def scale=_gui_enabled_now() ? gui.scale() : 1.0
   def elapsed=_scene_load_async_t0>0 ? max(0.0,float(ticks()-_scene_load_async_t0)/1000000000.0) : 0.0
   def stage=_scene_load_finalizing ? "Uploading scene" : "Preparing asset"
   def file=_scene_load_finalizing ? _scene_load_status_name : _scene_load_async_spec
   if _active_scene_valid() { _=viewer_loading.draw_status(area,_ui_loading_font(),stage,file,scale,-1.0,_ui_display_font(),elapsed) }
   else { _=viewer_loading.draw_startup_status(area,_ui_display_font(),_ui_loading_font(),stage,file,scale,elapsed) }
   return
}

fn _profiler_viewport() list {
   mut area=_loading_viewport(_win_w,_win_h)
   ;; A floating Output Log occupies the bottom of the viewport.
   if _gui_show_editor && _drawer>0 && (float(_win_w)<1040.0*gui.scale() ||
      float(_win_h)<720.0*gui.scale() || !_gui_dock_enabled()) {
      area=clone(area)
      area[3]=max(0.0,float(area[3])-min(_win_h*0.55,200.0*gui.scale()))
   }
   area
}

fn _draw_runtime_stats_overlay_fast(reuse_color=false) {
   if _clean_take() || (is_dict(active_scene) && suite.held(active_scene.get("physics",{}))) { return }
   if !APP_STATS || _proof_dump_active() || _batch_dump_enabled() || _term_open || (_gui_show_editor && codeview.active() && _gui_show_inspector) { return }
   ;; Nothing over the loading screen: the readout appears with the scene.
   if _scene_load_async_active() || _scene_load_finalizing || !_active_scene_valid() { return }
   if is_dict(active_scene) && is_dict(active_scene.get("physics",nil)) && active_scene["physics"].get("inspect",{}).get("open",false) { return }
   def viewport=_profiler_viewport()
   mut int gpu_p, dyn_p, cull_p = 0, 0, 0
   if is_dict(active_scene) {
      if active_scene.contains("hybrid_gpu_slab") && int(active_scene.get("hybrid_gpu_slab", 0)) != 0 {
         gpu_p = int(active_scene.get("hybrid_gpu_visible", active_scene.get("hybrid_gpu_count", 0)))
         dyn_p = int(active_scene.get("hybrid_dyn_drawn", 0))
         cull_p = int(active_scene.get("hybrid_gpu_culled", 0))
      } else {
         gpu_p = int(active_scene.get("gpu_parts_count", 0))
         dyn_p = int(active_scene.get("parts_count", 0))
      }
   }
   def pt_s_on = _pt_collecting
   def pt_s0 = pt_s_on ? ticks() : 0
   perf_hud.draw(_ui_loading_font(), ticks(), viewport, active_scene,
      _last_update_ms, _last_world_ms, _last_ui_ms, _last_sim_ms, gpu_p, dyn_p, cull_p,
      _last_evt_ms, _last_gui_prep_ms, _last_frame_ms, !_gui_enabled_now(), _ui_figure_font())
   if pt_s_on { _pt_record(_PT_STATS, ticks() - pt_s0) }
}

fn _draw_runtime_overlay_after_world(reuse_color=false) {
   if !APP_STATS { return }
   _prepare_gui_overlay_pass()
   _draw_runtime_stats_overlay_fast(reuse_color)
}

fn _draw_path_traced_view() {
   if _visibility_locked() || !preview.is_live() || _term_open || _mesh_active() || _pose_active() { return }
   _prepare_gui_overlay_pass()
   def area = _loading_viewport(_win_w,_win_h)
   if area.len==4 && float(area.get(2))>0.0 {
      _=preview.draw_live(float(area.get(0)),float(area.get(1)),float(area.get(2)),float(area.get(3)))
   } else { _=preview.draw_live(0.0,0.0,_win_w,_win_h) }
}

fn _publish_player(dict physics) {
   ;; In flight a faint sky-coloured light runs along the player's edges
   ;; (lit shader rim emission). Trails and boot jets carry the rest of the
   ;; look, see player/slipstream.ny. Repacked only when it changes.
   def b=physics.get("player",{})
   def int rim=!physics.get("wings",false) || b.get("first_person",false) || !b.get("gliding",false) ? 0 : 2
   if rim!=int(physics.get("rim_shown",0)) {
      mut bool done=false
      if rim==0 { done=scene_engine.scene_player_rim(active_scene,[0.0,0.0,0.0],0.0) }
      else { done=scene_engine.scene_player_rim(active_scene,[0.45,0.74,1.0],0.5) }
      if done { physics["rim_shown"]=rim physics["pose_changed"]=true }
   }
   if !physics.get("pose_changed",false) { return }
   physics["pose_changed"]=false
   if scene_engine.update_player_skin(active_scene) {
      _static_world_color_reuse_reset()
      _static_world_redraw(1)
   } else { _publish_physics_pose() }
}

fn _drift(dict physics,f64 dt) {
   ;; The free camera leaves the range running: same clock, same sounds.
   def f64 s=1.0/float(active_scene.get("fit_scale",1.0))
   def eye=[(_cam_px-float(active_scene.get("fit_tx",0.0)))*s,(_cam_py-float(active_scene.get("fit_ty",0.0)))*s,(_cam_pz-float(active_scene.get("fit_tz",0.0)))*s]
   if !simulation.drift(active_scene,eye,dt) { return }
   game.drift(eye,dt)
   _publish_player(physics)
   ;; Platforms move, so an idle frame can't be reused.
   _static_world_color_reuse_reset()
   _static_world_redraw(1)
}

fn play_view_active_zoom(dict physics) f64 {
   if !_practice() || physics.get("fall",{}).get("arena",0) { return 1.0 }
   float(physics.get("player",{}).get("zoom",1.0))
}

fn _range_visible() bool {
   ;; Everything in the world stays drawn under the free camera.
   is_dict(active_scene) && active_scene.get("practice",false) &&
   active_scene.get("physics",{}).contains("drill") && _ui_scene_visible()
}

;; The controls guide and the pause menu both hold play still and take the
;; keys while open.
fn _overlay_open() bool { keyguide.is_open() || pausemenu.is_open() || keypad.is_open() }

;; The keypad of a locked door (ui/keypad.ny): Use at the door asks for it
;; (training sets drill.keypad_request); the fourth digit asks the door.
fn _keypad_press(int k) {
   def r=keypad.press(k)
   def str act=to_str(r[0])
   if ui_profile.env_truthy_cached("NY_UI_HOTKEY_TRACE") { print("[keypad] key",k,"->",act,r[1]) }
   if act=="try" {
      def physics=active_scene.get("physics",{})
      def d=is_dict(physics) ? physics.get("drill",{}) : {}
      if is_dict(d) && game.keypad(d,to_str(r[1])) { keypad.shut() } else { keypad.wrong() }
   }
   if !_overlay_open() {
      _clear_camera_input_state() _suppress_mouse_deltas(_CURSOR_TRANSITION_SUPPRESS_NS)
      if _practice() && active_scene.get("play_view",false) {
         _focus_look_suspended=false
         _cursor_lock_enabled=true
         _sync_cursor_state("keypad close")
      }
   }
   _invalidate_chrome_frame(2)
}

mut bool _pause_opts_loaded=false
mut bool _asked_world=false

fn _ask_world() {
   ;; The first time the Terrain opens it asks what world to make. Scripted
   ;; runs and tests (NY_SAVE=0) and co-op guests go straight in.
   if _asked_world || !is_dict(active_scene) || to_str(active_scene.get("procedural_spec",""))!="museum:quarry" || !active_scene.get("play_view",false) { return }
   _asked_world=true
   if (common.env_falsey("NY_SAVE") && !common.env_truthy("NY_WORLD_SETUP")) || common.env_falsey("NY_WORLD_SETUP") { return }
   if _pause_try_open() { pausemenu.setup("") }
}

fn _model_folder(str dir) bool {
   if osfs.is_dir(dir) { return true }
   if !osfs.is_dir(ospath.dirname(dir)) { _=osfs.make_dir(ospath.dirname(dir)) }
   is_ok(osfs.make_dir(dir))
}

fn _go_to(str spec) {
   ;; The menu asked for the settings already: arriving does not ask again.
   if spec=="museum:quarry" { _asked_world=true terrain.land_hurry() }
   pausemenu.close(true)
   _=pausemenu.store(_pause_values())
   _=portals.request(active_scene["physics"],to_str(active_scene.get("procedural_spec","")),spec)
}

;; The world a menu row sent for, while it is being built.
fn _travel_title() str {
   if !is_dict(active_scene) || !is_dict(active_scene.get("physics",0)) { return "" }
   def req=active_scene["physics"].get("travel",0)
   if !is_dict(req) || int(req.get("seen",0))<1 { return "" }
   game.title(to_str(req.get("spec","")))
}

fn _world_action(str id) {
   if id=="w_undo" { _=options.land_command(id) return }
   if id=="w_sculpt" {
      ;; A model studio is the flat world with blocks, a mirror and the build tool.
      _=options.land_command(id)
      terminal.log("Model studio: hold the block tool, T opens the palette. Ctrl+Z undoes, Options > World > Export model saves a GLB.")
      _=pausemenu.store(_pause_values())
      def str bound=pausemenu.bound_for()
      pausemenu.close()
      if bound!="" { _go_to(bound) }
      return
   }
   if id=="w_export" {
      mut str dir=common.env_trim("NY_EXPORT_DIR")
      if dir=="" && common.env_falsey("NY_SAVE") { terminal.log("Saving is off in this session") return }
      if dir=="" { dir=ospath.join(ospath.data_dir(),"nytrix/models") }
      _=_model_folder(dir)
      mut int n=1
      while n<10000 && file_exists(dir+"/model-"+to_str(n)+".glb") { n+=1 }
      def str file=dir+"/model-"+to_str(n)+".glb"
      terminal.log(options.land_command(id,file) ? "Model saved: "+file : "Nothing to export: place some blocks first")
   }
}

fn _pause_try_open() bool {
   "Esc or Start in practice play opens the pause menu (and gives the pointer back)."
   if pausemenu.is_open() || keyguide.is_open() || !_practice() || !active_scene.get("play_view",false) { return false }
   _pause_load_once()
   pausemenu.set_quit(!_hosted)
   pausemenu.use_pad(gamepad.hints())
   _pause_nav_dir=0
   pausemenu.open(_hosted,portals.destinations(to_str(active_scene.get("procedural_spec",""))))
   _release_scene_focus()
   _invalidate_chrome_frame(2)
   if ui_profile.env_truthy_cached("NY_UI_HOTKEY_TRACE") { print("[pause] open") }
   true
}

fn _pause_values() dict {
   "The options page reads its live values itself (engine/ui/options)."
   dict(0)
}

fn _play_sensitivity(f64 base) f64 {
   ;; Apply the user's multiplier once, at input time. Loading options
   ;; must never replace the camera's base or scale Studio navigation.
   def f64 look=options.value("look")
   def f64 gain=look>=0.2 && look<=3.0 ? look : 1.0
   (base>0.0 && !__flt_is_inf(base) ? base : 0.28)*gain
}

;; The runtime's own options (field of view, window, VSync, performance
;; overlay) apply when the options revision moves; a graphics change also
;; drops the reused frame and the TAA history so the next frame shows it.
mut int _opt_rev= -1
mut int _opt_grev=0

fn _options_seed() {
   options.seed("fov",ui_profile.env_trim_cached("NY_UI_DUMP_FOV").len>0 ? _cam_fov_user : 120.0)
   options.seed("vsync",APP_VSYNC ? 1.0 : 0.0)
   options.seed("window",_app_win && is_window_fullscreen(_app_win) ? 1.0 : 0.0)
   options.seed("perf",APP_STATS ? float(perf_hud.mode()+1) : 0.0)
   options.seed("msaa",float(ui_app.app_msaa_index(APP_MSAA)))
   options.seed("tex_filter",APP_FILTER_LINEAR ? 1.0 : 0.0)
}

fn _options_apply() {
   if options.revision()==_opt_rev { return }
   _opt_rev=options.revision()
   def f64 fov=clamp(options.value("fov"),50.0,120.0)
   if abs(fov-_cam_fov_user)>0.01 { _cam_fov_user=fov _cam_fov=fov if camthreed { camera.set_fov(camthreed,fov,false) } _proj_dirty=true }
   def bool sync=options.value("vsync")>0.5
   if sync!=APP_VSYNC {
      APP_VSYNC=sync
      if gfx.get_backend_type()==int(gfx.BACKEND_VK) { _=vk_frame.set_vsync(sync) }
   }
   def bool full=options.value("window")>0.5
   if _app_win && full!=is_window_fullscreen(_app_win) { _=set_window_fullscreen(_app_win,full) }
   def int perf=int(options.value("perf"))
   if perf==0 && APP_STATS { exec_cmd("stats") }
   elif perf>0 {
      if !APP_STATS { perf_hud.reset() APP_STATS=true }
      _=perf_hud.set_mode(perf-1)
   }
   def int msaa=ui_app.app_msaa_samples(int(options.value("msaa")))
   if msaa!=APP_MSAA { APP_MSAA=msaa }
   def bool linear=options.value("tex_filter")>0.5
   if linear!=APP_FILTER_LINEAR { APP_FILTER_LINEAR=linear }
   _refresh_graphics()
}

;; Changing a render control in Studio must leave its camera, profiler
;; and window settings alone.
fn _refresh_graphics() {
   if options.graphics_revision()!=_opt_grev {
      _opt_grev=options.graphics_revision()
      if taa.requested() { taa.invalidate() }
      _render_set_next_frame_load_color(false)
      _static_world_color_reuse_reset()
      _static_world_redraw(3)
      _gui_layout_warm_frames=max(_gui_layout_warm_frames,2)
   }
}

fn _pause_load_once() {
   ;; Saved options apply on the first frame of play, over the device's
   ;; own defaults (captured first).
   if _pause_opts_loaded { return }
   _pause_opts_loaded=true
   ;; Evaluate after device creation: the best preset the device carries.
   ;; Explicit AA choices, a disabled game look and saved settings win.
   if !ui_profile.env_present_cached("NY_GAME_LOOK") || common.env_truthy("NY_GAME_LOOK") {
      def int kind=int(renderer_frame_stats().get("device_type",0))
      def bool forced=common.env_truthy("NY_GAME_LOOK"),gl=gfx.get_active_backend()==gfx.BACKEND_GL
      def bool own_aa=ui_profile.env_present_cached("NY_UI_FXAA") || ui_profile.env_present_cached("NY_UI_TAA")
      def bool best=!gl && kind==2 && !own_aa && !ui_profile.env_present_cached("NY_GAME_AO") && !ui_profile.env_present_cached("NY_GAME_GI")
      if best {
         _=options.change("preset",3.0)
      } elif gl ? !gl_state._soft_enabled() : kind==2 {
         ;; The game look ran before the device was known. That left OpenGL,
         ;; and any run with its own AA choice, without sun shadows.
         _=options.change("shadows",2.0)
         _=options.change("shadow_soft",1.0)
      }
      if !best && !own_aa && options.aa_available() && ((kind>=1 && kind<=3) || forced || gl) {
         ;; Shared memory and CPU rasterizers: steady edges where the device
         ;; can, without the large maps.
         _=fxaa.set_enabled(true)
      }
   }
   _options_seed()
   options.capture_defaults()
   _=pausemenu.load()
   _options_apply()
   gamepad.remap(bindings.pad_layout())
}

fn _pause_press(int k) { _pause_result(k,pausemenu.press(k)) }

;; Pad navigation in the pause menu: the d-pad or the left stick steps once,
;; then repeats while held (after 380 ms, every 90 ms), like a held key.
mut int _pause_nav_dir=0
mut int _pause_nav_next_ns=0

fn _pause_pad_nav() {
   ;; The fake pad maps WASD to the left stick, and those keys already move.
   def st=_pad_fake_on==1 ? [0.0,0.0] : gamepad.stick(0)
   def f64 sx=float(st[0]),sy=float(st[1])
   mut int dir=0
   if gamepad.down(gamepad.UP) || sy< -0.45 { dir=uin.KEY_UP }
   elif gamepad.down(gamepad.DOWN) || sy>0.45 { dir=uin.KEY_DOWN }
   elif gamepad.down(gamepad.LEFT) || sx< -0.45 { dir=uin.KEY_LEFT }
   elif gamepad.down(gamepad.RIGHT) || sx>0.45 { dir=uin.KEY_RIGHT }
   def int now=ticks()
   if dir==0 { _pause_nav_dir=0 return }
   if dir!=_pause_nav_dir { _pause_nav_dir=dir _pause_nav_next_ns=now+380000000 }
   elif now>=_pause_nav_next_ns { _pause_nav_next_ns=now+90000000 }
   else { return }
   pausemenu.use_pad(true)
   _pause_press(dir)
}

fn _pause_result(int k,list r) {
   def str act=to_str(r[0])
   if ui_profile.env_truthy_cached("NY_UI_HOTKEY_TRACE") { print("[pause] key",k,"->",act,r[1],r[2]) }
   if act=="code" && _hosted {
      _editor_return={"view":"code"}
      return
   }
   if act=="studio" {
      if !_gui_visible && _hotkey_toggle_editor() { pausemenu.close() }
      return
   }
   if act=="quit" {
      ;; Standalone play only (hosted play offers Return to code instead).
      _=pausemenu.store(_pause_values())
      if _app_win { set_cursor_mode(_app_win,CURSOR_NORMAL) set_should_close(_app_win,true) }
      return
   }
   if act=="option" {
      ;; The options page already set the value; apply the runtime's own
      ;; and save.
      def str opt=to_str(r[1])
      if opt=="world" { terrain.land_hurry() }
      _options_apply()
      _=pausemenu.store(_pause_values())
      ;; MSAA and texture filtering are renderer startup resources: save,
      ;; then reopen on the same backend so they take effect live.
      if opt=="msaa" || opt=="tex_filter" {
         def bool changed_msaa=opt=="msaa" && int(renderer_frame_stats().get("samples",APP_MSAA))!=APP_MSAA
         if (opt=="tex_filter" || changed_msaa) && _app_win && !ui_profile.headless_enabled() {
            def str same=gfx.get_active_backend()==gfx.BACKEND_GL ? "gl" : "vk"
            if !relaunch.with_backend(same) { terminal.log("Renderer restart failed; the setting applies next launch.") }
         }
      }
      ;; Renderer option: reopen on the other backend (settings were just saved).
      def str backend_switch=options.renderer_switch()
      if backend_switch.len>0 && !relaunch.with_backend(backend_switch) {
         options.clear_renderer_switch()
         terminal.log("Renderer switch failed: restart with -"+backend_switch)
      }
   } elif act=="copy_json" {
      def str text=options.json()
      def bool copied=_app_win && bool(window.set_clipboard(_app_win,text))
      terminal.log(copied ? "Settings JSON copied to clipboard" : "Could not copy settings JSON")
   } elif act=="world" {
      _world_action(to_str(r[1]))
   } elif act=="travel" {
      _go_to(to_str(r[1]))
   } elif act=="checkpoint" {
      active_scene["physics"]["pause_recall"]=true
   } elif act=="bind" {
      _=bindings.assign(str.atoi(to_str(r[1])),int(float(r[2])))
      _=pausemenu.store(_pause_values())
   } elif act=="padbind" {
      _=bindings.pad_assign(str.atoi(to_str(r[1])),int(float(r[2])))
      gamepad.remap(bindings.pad_layout())
      _=pausemenu.store(_pause_values())
   } elif act=="unbind" {
      bindings.reset_all()
      gamepad.remap([])
      _=pausemenu.store(_pause_values())
   } elif act=="controls" {
      keyguide.toggle()
   } elif act=="reset" {
      active_scene["physics"]["pause_reset"]=true
      pausemenu.close()
   }
   if !_overlay_open() {
      _clear_camera_input_state() _suppress_mouse_deltas(_CURSOR_TRANSITION_SUPPRESS_NS)
      ;; Back to play: take the pointer again, as opening the menu gave it up.
      if _practice() && active_scene.get("play_view",false) {
         _focus_look_suspended=false
         _cursor_lock_enabled=true
         _sync_cursor_state("pause resume")
      }
   }
   _invalidate_chrome_frame(2)
}

fn _practice() bool {
   active_scene.get("physics",{}).get("walk",false) && _range_visible() && !_term_open && !_gui_enabled_now()
}

fn _draw_ui(phase, term_open) {
   debugviews.tick(active_scene)
   _draw_ui_content(phase,term_open)
   if debugviews.showing() && _ui_scene_visible() && !_overlay_open() {
      _prepare_gui_overlay_pass()
      if debugviews.overlay(_ui_font(),float(_win_w),float(_win_h)) { _=_invalidate_chrome_frame(2) }
   }
   if keyguide.is_open() {
      _prepare_gui_overlay_pass()
      keyguide.draw(_ui_font(),_ui_title_font(),float(_win_w),float(_win_h))
   } elif pausemenu.is_open() || pausemenu.fading() {
      _prepare_gui_overlay_pass()
      pausemenu.draw(_ui_font(),_ui_title_font(),float(_win_w),float(_win_h),_pause_values())
      ;; Keep presenting while the card fades in or out.
      if pausemenu.animating() { _=_invalidate_chrome_frame(2) }
   } elif _travel_title()!="" {
      _prepare_gui_overlay_pass()
      _=viewer_loading.draw_status(_loading_viewport(_win_w,_win_h),_ui_loading_font(),"Building the world",_travel_title(),1.0,-1.0,_ui_display_font())
   } elif keypad.is_open() {
      _prepare_gui_overlay_pass()
      keypad.draw(_ui_font(),_ui_title_font(),float(_win_w),float(_win_h))
   }
}

fn _clean_take() bool {
   _practice() && !_overlay_open() && !suite.held(active_scene["physics"]) && ui_profile.env_truthy_cached("NY_TAS_CLEAN")
}

fn _draw_ui_content(phase,term_open) {
   if _clean_take() { return }
   if _practice() {
      _prepare_gui_overlay_pass()
      if !is_list(_hud_vp_buf) || _hud_vp_buf.len!=18 { _hud_vp_buf=rmat.mat4_identity() }
      game.hud(active_scene["physics"],_ui_loading_font(),_ui_display_font(),float(_win_w),float(_win_h),false,rmat.mat4_mul_into(M_VP,_source_to_world(),_hud_vp_buf))
      if suite.held(active_scene["physics"]) {
         def tl=active_scene["physics"]["timeline"]
         def f64 cx=0.5*float(_win_w),y=0.18*float(_win_h),width=min(520.0,float(_win_w)-24.0)
         def int font=int(_ui_loading_font())
         def f64 line=gfx.font_line_height(font)
         def f64 fraction=float(tl["at"])/max(1.0,float(int(tl["count"])-1))
         def str hint=gamepad.hints() ? "D-pad  seek     A / Cross  resume     B / Circle  live" : ",  /  .   seek      Enter  resume      Backspace  live"
         gfx.draw_rect_sharp(cx-width*0.5,y-line,width,line*3.4,gui.theme_color_alpha("popup",0.96),8.0)
         gfx.draw_text_centered(font,suite.timeline_text(active_scene["physics"]),cx,y-0.18*line,gui.theme_color("text"))
         gfx.draw_rect_sharp(cx-width*0.45,y+0.52*line,width*0.90,4.0,gui.theme_color("text_dim"),2.0)
         gfx.draw_rect_sharp(cx-width*0.45+fraction*(width*0.90-10.0),y+0.52*line-3.0,10.0,10.0,gui.accent(),5.0)
         gfx.draw_text_centered(font,hint,cx,y+1.6*line,gui.theme_color("text"))
      }
   } elif _range_visible() && active_scene["physics"].get("ghost",false) && !term_open && !_gui_enabled_now() {
      _prepare_gui_overlay_pass()
      game.hud(active_scene["physics"],_ui_loading_font(),_ui_display_font(),float(_win_w),float(_win_h),true,[])
   }
   def ww = _win_w
   def wh = _win_h
   def chrome_on = _chrome_visible()
   if !chrome_on {
      if term_open {
         terminal.draw(ww, wh, phase)
      }
      return
   }
   def gui_now = _gui_enabled_now()
   def loading_now = (_scene_load_async_active() || _scene_load_finalizing) && !_proof_dump_active()
   def crosshair_now = ui_profile.crosshair_enabled() && !term_open && !_proof_dump_active() && !gui_now
   if !gui_now && !term_open && !loading_now && !APP_STATS && !crosshair_now {
      gui.set_enabled(false)
      return
   }
   if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:ui] prepare.before") }
   _prepare_gui_overlay_pass()
   if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:ui] prepare.after") }
   if gui_now || term_open || loading_now {
      _main_loop_trace_once("[ui:draw-ui] backdrop.before")
      if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:ui] backdrop.before") }
      _draw_editor_backdrop(phase, ww, wh)
      if gui_now && !passes.active() && _mesh_active() && show_scene {
         def vp = _source_to_clip()
         mesh_tool.overlay(mesh_tool.session(active_scene),vp,float(ww),float(wh),_viewport_helpers && _viewport_transform)
      }
      if gui_now && !passes.active() && _pose_active() {
         def vp = _source_to_clip()
         bones.draw(active_scene.get("pose_layer"),vp,float(ww),float(wh),_ui_small_font())
      }
      if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:ui] backdrop.after") }
      if _gui_any_panel_visible() {
         _main_loop_trace_once("[ui:draw-ui] editor.before")
         if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:ui] editor.before") }
         _draw_editor_gui(phase)
         if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:ui] editor.after") }
         _main_loop_trace_once("[ui:draw-ui] editor.after")
      } elif gui_now {
         _main_loop_trace_once("[ui:draw-ui] safe-overlay.before")
         if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:ui] safe_overlay.before") }
         _draw_gui_safe_overlay(phase, ww, wh)
         if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:ui] safe_overlay.after") }
         _main_loop_trace_once("[ui:draw-ui] safe-overlay.after")
      }
      if term_open {
         _main_loop_trace_once("[ui:draw-ui] terminal.before")
         terminal.draw(ww, wh, phase)
         _main_loop_trace_once("[ui:draw-ui] terminal.after")
      }
      if loading_now {
         _main_loop_trace_once("[ui:draw-ui] loading.before")
         _draw_loading_overlay(phase, ww, wh)
         _main_loop_trace_once("[ui:draw-ui] loading.after")
      }
   }
   _main_loop_trace_once("[ui:draw-ui] stats.before")
   _draw_runtime_stats_overlay_fast()
   _main_loop_trace_once("[ui:draw-ui] stats.after")
   if crosshair_now {
      def center = viewer_overlay.draw_crosshair(float(ww), float(wh), _crosshair_mesh, M_cross_t, _cross_cx_last, _cross_cy_last)
      _cross_cx_last = float(center.get(0, _cross_cx_last))
      _cross_cy_last = float(center.get(1, _cross_cy_last))
   }
   return
}

fn _draw_gui_safe_overlay(phase, ww, wh) bool {
   def f64 w = min(520.0, max(300.0, float(ww) * 0.34))
   def f64 h = 118.0
   def f64 x = float(ww) * 0.5 - w * 0.5
   def f64 y = max(24.0, float(wh) * 0.12)
   gfx.draw_rect_fast(x, y, w, h, gui.theme_color_u32("popup",0.82))
   gfx.draw_rect_fast(x, y, w, 2.0, gui.theme_color_u32("accent",0.86))
   gfx.draw_rect_fast(x, y + h - 1.0, w, 1.0, gui.theme_color_u32("border",0.84))
   gfx.draw_text(_ui_title_font(), "NYTRIX", x + 20.0, y + 20.0, gui.theme_color("text"))
   gfx.draw_text(_ui_font(), "F1 closes this overlay. Unset NY_UI_SAFE_EDITOR_OVERLAY for the full editor shell.", x + 20.0, y + 66.0, gui.theme_color("text_dim"))
   true
}

fn _prepare_static_world_visual_fast(bool policy_checked=false, bool setup_state=true) bool {
   ;; render_thread_obj has already checked these conditions immediately
   ;; before preparing the frame. Independent callers still check them.
   if !policy_checked {
      if light_prepass.requested() { return false }
      if _scene_aa_active() { return false }
      if lighting.active() { return false }
      if _scene_deform_blocks_static() { return false }
   }
   _scene_pref_cache_update(_loaded_scene_name)
   if (_scene_pref_studio || _scene_pref_neutral || _scene_pref_reflect ||
      _scene_pref_visible || _scene_pref_optical || _scene_pref_black_visible){
      return false
   }
   def proof_sky = ui_profile.proof_sky_enabled()
   def want_sky = skybox_enabled || proof_sky
   if want_sky && skybox_tex_id < 0 && !_world_ensure_scene_env_ready() {
      return false
   }
   _static_world_draw_sky = (_atmosphere && !proof_sky) || (want_sky && skybox_tex_id >= 0)
   if setup_state { _apply_static_world_visual_state() }
   true
}

fn _apply_static_world_visual_state(bool set_vp=true) {
   _ui_update_projection_fast()
   if set_vp { gfx.set_view_proj(M_VP) }
   gfx.set_cam_pos(_cam_px_cache, _cam_py_cache, _cam_pz_cache)
   if ui_profile.world_env_disabled() {
      gfx.set_env_tex(-1)
      gfx.set_env_spec_tex(-1)
   } elif ui_profile.world_env_spec_disabled() {
      gfx.set_env_tex(skybox_tex_id)
      gfx.set_env_spec_tex(-1)
   } else {
      gfx.set_env_tex(skybox_tex_id)
      gfx.set_env_spec_tex((skybox_spec_tex_id >= 0) ? skybox_spec_tex_id : skybox_tex_id)
   }
}

fn _draw_static_world_visual_fast(load_color=false, bool apply_state=false) {
   def int t0 = _pt_collecting ? ticks() : 0
   def bool draw_sky = _static_world_draw_sky && !load_color
   if apply_state { _apply_static_world_visual_state(!draw_sky) }
   gpu_timing.graphics_mark(0)
   if draw_sky {
      gfx.set_view_proj(M_VP_SKY)
      gfx.set_model_matrix(M_ID)
      _render_draw_skybox(_atmosphere && !ui_profile.proof_sky_enabled() ? -2 : skybox_tex_id)
      gfx.set_view_proj(M_VP)
   }
   if draw_sky { _draw_meadow() }
   _draw_active_scene_fast_or_fallback(true)
   if draw_sky { _draw_meadow(true) }
   gpu_timing.graphics_mark(3)
   if _pt_collecting { _pt_record(_PT_WORLD, ticks() - t0) }
}

fn _static_world_skip_draw_now(load_color=false) bool {
   if _visibility_locked() { return false }
   if !load_color { return false }
   if !_static_world_present_reuse_allowed(load_color) && _ui_view_input_active() { return false }
   _last_world_ms = 0.0
   _last_ui_ms = 0.0
   true
}

mut any _terrain_local_inverse=0

fn _draw_active_scene_fast_or_fallback(bool deform_checked=false) bool {
   if !is_dict(active_scene) || !show_scene {
      return false
   }
   if !active_scene.contains("layout_saved") { placement.load(active_scene) }
   if active_scene.get("procedural_kind","")=="terrain" {
      ;; Select using the actual world-space view eye, transformed back to
      ;; the local field. Reuse scratch even under authoring transforms.
      def f64 vx=M_V[14], vy=M_V[15], vz=M_V[16]
      def f64 ex=-(float(M_V[2])*vx+float(M_V[3])*vy+float(M_V[4])*vz)
      def f64 ey=-(float(M_V[6])*vx+float(M_V[7])*vy+float(M_V[8])*vz)
      def f64 ez=-(float(M_V[10])*vx+float(M_V[11])*vy+float(M_V[12])*vz)
      if !is_list(_terrain_local_inverse) { _terrain_local_inverse=rmat.mat4_identity() }
      mut list scratch=_terrain_local_inverse
      def inv=rmat.mat4_inverse_into(_active_scene_model_matrix(),scratch)
      if procedural_terrain.update(active_scene,
         float(inv[2])*ex+float(inv[6])*ey+float(inv[10])*ez+float(inv[14]),
         float(inv[3])*ex+float(inv[7])*ey+float(inv[11])*ez+float(inv[15]),
         float(inv[4])*ex+float(inv[8])*ey+float(inv[12])*ez+float(inv[16])) && ui_profile.env_truthy_cached("NY_UI_TERRAIN_TRACE") {
         ui_profile.print_text("[terrain] triangles="+to_str(active_scene.get("terrain_triangles",0))+" revision="+to_str(active_scene.get("terrain_revision",0)))
      }
   }
   def draw_trace = ui_profile.group_trace_enabled()
   if draw_trace {
      def scene_gpu_slab_ready = to_int(active_scene.get("gpu_parts_slab", 0)) != 0
      mut scene_state_count = 0
      mut scene_state_slab = false
      def scene_gpu_state = active_scene.get("gpu_draw_state", 0)
      if is_list(scene_gpu_state) && scene_gpu_state.len >= 2 {
         scene_state_slab = to_int(scene_gpu_state.get(0, 0)) != 0
         scene_state_count = int(scene_gpu_state.get(1, 0))
      }
      ui_profile.print_text("[ui:scene-draw] gpu_parts=" + to_str(int(active_scene.get("gpu_parts_count", 0))) +
         " parts=" + to_str(int(active_scene.get("parts_count", 0))) +
         " slab=" + to_str(scene_gpu_slab_ready) +
         " state_slab=" + to_str(scene_state_slab) +
         " state_count=" + to_str(scene_state_count))
   }
   def debug_state = active_scene.get("physics", 0)
   def debug = is_dict(debug_state) && int(debug_state.get("debug", 0)) > 0
   ;; Overlay draws reset polygon state every frame. Scope both the GL
   ;; inspection program and wireframe to the scene, including early exits.
   def bool inspect_gl=gfx.get_active_backend()==gfx.BACKEND_GL && !gl_state._soft_enabled()
   if inspect_gl {
      if APP_WIRE { set_wireframe(true) }
      elif !passes.meshlets_on() && (!gl_state._gl_preview_textures() || lighting.display!=0) {
         def f64 unit=float(active_scene.get("fit_scale",1.0))
         def f64 distance=max(_orbit_radius,unit)
         def focus=camera.target_from_angles(0.0,0.0,0.0,_h_yaw,_h_pch)
         focus[0]=_cam_px_cache+distance*float(focus[0])
         focus[1]=_cam_py_cache+distance*float(focus[1])
         focus[2]=_cam_pz_cache+distance*float(focus[2])
         ;; Same sun, daylight key, sky fill and exposure lift as the Vulkan pass.
         def list key=postfx.sun_key(active_scene)
         gl_inspect.look(float(key[6]),lighting.sun_blocked && lighting.display==0 ?
            float(ui_profile.env_int_cached("NY_HALL_SKY_FILL",35,0,100))*0.01 : float(key[5]),
            [float(key[0]),float(key[1]),float(key[2]),float(key[4])],bool(key[3]),
            _atmosphere && _cam_py_cache > -1.7)
         gl_inspect.begin_view(lighting.display,__ffi_untag_ptr(active_scene.get("scene_lights_slab",0)),
            int(active_scene.get("scene_lights_count",0)),_cam_px_cache,_cam_py_cache,_cam_pz_cache,focus,max(12.0*unit,1.15*distance),
            active_scene.get("fit_world_min",active_scene.get("min",[])),active_scene.get("fit_world_max",active_scene.get("max",[])),
            M_VP,gfx.get_framebuffer_size()[0],gfx.get_framebuffer_size()[1],_gl_shadow_first(active_scene),
            unit*float(active_scene.get("edit_scale",1.0)))
         ;; Game casters (the player, portals) join the near and middle
         ;; tiles, as the Vulkan sun pass replays game.draw_shadow.
         if active_scene.contains("cast_world") && active_scene.contains("physics") && gl_shadow.collect_begin() {
            gfx.set_unlit(false)
            game.draw_shadow(active_scene,active_scene["cast_world"])
            gl_shadow.collect_end()
            gfx.set_unlit(false)
            _set_active_scene_model_matrix()
         }
      }
   }
   defer {
      if inspect_gl {
         gl_inspect.end_view()
         if APP_WIRE { set_wireframe(false) }
      }
   }
   if !active_scene.get("parts_moved",false) && !passes.meshlets_on() && !debug && (deform_checked || !_scene_deform_blocks_static()) && scene_engine.scene_fast_draw(active_scene, _active_scene_model_matrix(), draw_trace) {
      if _workspace_boot_time>=0.0 { _workspace_boot_scene_drawn=true }
      return true
   }
   if draw_trace { ui_profile.print_text("[ui:scene-draw] fast path missed; falling back") }
   _set_active_scene_model_matrix()
   gfx.reset_overlay_state()
   gfx.set_unlit(false)
   if inspect_gl && APP_WIRE { set_wireframe(true) }
   def bool scene_drawn=draw_mesh_group(active_scene,passes.meshlets_on())
   _workspace_boot_note_scene_draw(scene_drawn)
   if debug {
      gfx.set_model_matrix(M_SP)
      collision_view.draw(debug_state)
   }
   true
}

fn draw(phase, term_open) {
   "Draw only the overlay pass. Frame/world composition lives in this file's frame loop."
   _draw_ui(phase, term_open)
}

fn _gui_frame_trace(bool on, msg) bool {
   if !on { return false }
   ui_profile.print_text("[ui:gui-frame] " + to_str(msg))
}

fn _viewport_selection_caption() str {
   if !_active_scene_valid() { return "" }
   if _viewport_fly { return "Navigate  |  WASD · Esc to release mouse" }
   if _rmb_look_active { return "RMB look + WASD/QE · Release or Esc" }
   def part=viewer_hierarchy.selected_part()
   def node=viewer_hierarchy.selected_node()
   def nodes=active_scene.get("gltf_data",{}).get("gltf",{}).get("nodes",[])
   def n=node>=0 && node<nodes.len ? nodes.get(node,{}) : {}
   if part>=0 {
      def name=to_str(n.get("name",""))
      def label=name.len>0 ? name : "Part "+to_str(part+1)
      def hit=_viewport_pick_method=="bounds" ? " (bounds)" : ""
      def int count=viewer_hierarchy.selected_parts().len
      return count>1 ? to_str(count)+" parts  ·  Active: "+label : "Selected: "+label+hit
   }
   if node>=0 {
      def name=to_str(n.get("name","Node "+to_str(node+1)))
      return (n.contains("camera") ? "Camera: " : "Selected: ")+name
   }
   _scene_selected ? "Scene root" : ""
}

fn _draw_viewport_selection_caption(list area) bool {
   if area.len!=4 || _term_open || _proof_dump_active() || _gui_probe_mode_enabled() || asset_preview.active() { return false }
   def modal=_scene_drag_active && bool(_scene_drag_state.get("modal",false))
   def name=_viewport_selection_caption()
   if name.len==0 && !_active_scene_valid() { return false }
   def z=gui.scale()
   def x=float(area[0])+6.0*z
   def y=float(area[1])+6.0*z
   def available=min(560.0*z,float(area[2])-12.0*z)
   if available<70.0*z || float(area[3])<64.0*z { return false }
   def font=_ui_small_font()
   def measure=fn(str v) f64 { max(float(gfx.measure_text_fast(font,v).get(0,0.0)),float(v.len)*4.0*z) }
   def tool=["Move","Rotate","Scale"].get(_scene_drag_mode,"Move")+(_scene_selected ? " root" : " part")
   def locked=_scene_drag_active && _gizmo_axis>0
   def d=_scene_drag_state.get("part_stage",active_scene)
   def key=["edit_t","edit_r","edit_s"].get(_scene_drag_mode,"edit_t")+["","x","y","z"].get(_gizmo_axis,"")
   def reading=locked ? "  "+gui._fmt_fixed(float(d.get(key,0.0))*(_scene_drag_mode==1 ? 57.29578 : 1.0),3)+["","°","×"].get(_scene_drag_mode,"") : ""
   def axis=["Free","X axis","Y axis","Z axis"].get(_gizmo_axis,"Free")
   def title=_scene_drag_active ? tool+" · "+axis+reading+(_scene_drag_state.get("snap",false) ? " · Snap" : "") : name!="" ? name : "Scene viewport"
   def detail=_scene_drag_active && !modal ? "Shift fine · Ctrl snap · Release to apply · Esc cancel" : modal ? "Move mouse · X/Y/Z axis · Click/Enter confirm · Esc/RMB cancel" :
   _rmb_look_active ? "" : _mesh_active() || _pose_active() ? "" :
   _direct_transform_available() ? "G move · R rotate · S scale · F frame" :
   "Click to select · RMB look · MMB pan · Wheel zoom"
   def fitted=viewer_loading.fit_text(title,available-14.0*z,measure)
   def hint=viewer_loading.fit_text(detail,available-14.0*z,measure)
   def w=min(available,max(float(measure(fitted)),float(measure(hint)))+14.0*z)
   def h=(hint.len>0 ? 37.0 : 20.0)*z
   gfx.draw_rect_fast(x,y,w,h,gui.theme_color_u32("popup",0.9))
   if modal { gfx.draw_rect_fast(x,y,2.0*z,h,gui.theme_color_u32("accent")) }
   gfx.scissor_push(x,y,w,h)
   gfx.draw_text(font,fitted,x+7.0*z,y+3.0*z,gui.theme_color(modal ? "accent" : "text"))
   if hint.len>0 { gfx.draw_text(font,hint,x+7.0*z,y+20.0*z,gui.theme_color("text_dim")) }
   gfx.scissor_pop()
   true
}

fn _draw_editor_gui(phase) {
   def gui_enabled = _gui_enabled_now()
   gui.set_enabled(gui_enabled)
   if !gui_enabled || (!_gui_show_editor && !_gui_show_browser) {
      file_panel.close()
      _=asset_preview.dismiss()
   }
   if !gui_enabled {
      return
   }
   def gui_trace = ui_profile.gui_trace_enabled()
   def parity_editor_compact =
   ui_profile.editor_parity_trace_enabled() &&
   _gui_probe_mode_enabled() &&
   _gui_shot_name == "editor_scene_compact"
   def rs_before = parity_editor_compact ? renderer_frame_stats() : dict(0)
   _gui_frame_trace(gui_trace, "begin_frame")
   def gui_vo0 = gui_trace ? _render_vertex_offset() : 0
   _main_loop_trace_once("[ui:editor-gui] metrics.before")
   _gui_refresh_frame_metrics()
   def _discard_auto_scale = _gui_refresh_auto_scale()
   gui.set_scale(_gui_scale)
   _=_engine_sync_theme()
   gui.set_debug_overlay(_gui_probe_overlay)
   gui.set_fonts(_ui_font(), _ui_title_font(), _ui_small_font(), res_font)
   _main_loop_trace_once("[ui:editor-gui] begin_frame.before")
   gui.begin_frame(0, _ui_font(), _win_w, _win_h)
   ;; begin_frame may hot-reload the watched theme before drawing controls.
   _=_engine_sync_theme()
   _main_loop_trace_once("[ui:editor-gui] layout.before")
   ;; Resolve the right-hand workspace before building the dock tree. The
   ;; first inspector must never open as a floating window over the model.
   if _gui_show_editor && !_batch_dump_enabled() { _gui_sync_workspace_visibility() }
   def output_overlay=float(_win_w)<1040.0*gui.scale() || float(_win_h)<720.0*gui.scale() || !_gui_dock_enabled()
   if _gui_dock_enabled() {
      def inset=_gui_show_editor ? _studio_bar_height(gui.scale()) : 0.0
      _gui_dock_begin_frame(inset,_drawer>0 && _gui_show_editor && !output_overlay,file_panel.active && file_panel.focus_pending,_studio_reveal)
      if inset>0.0 {
         _studio_bar(inset)
         _=_draw_viewport_selection_caption(gui.dock_spacer_rect("engine","@viewport"))
         def orientation_rect=_orientation_viewport()
         if orientation_rect.len==4 && _studio_reveal>=1.0 {
            _=viewer_overlay.draw_orientation(M_V,orientation_rect,_ui_small_font(),gui.scale(),_orientation_hover,
               is_ortho ? "orthographic" : "perspective",true)
         }
         if _drawer>0 && !output_overlay { _draw_studio_drawer(false) }
      }
   }
   else { _gui_apply_tiled_layout(false) }
   if _gui_show_editor {
      _gui_frame_trace(gui_trace, "editor")
      _main_loop_trace_once("[ui:editor-gui] editor-panel.before")
      _draw_gui_editor()
      _main_loop_trace_once("[ui:editor-gui] editor-panel.after")
   }
   if _gui_show_workspace {
      _gui_frame_trace(gui_trace, "workspace")
      _main_loop_trace_once("[ui:editor-gui] workspace.before")
      _draw_gui_workspace()
      _main_loop_trace_once("[ui:editor-gui] workspace.after")
   }
   if _gui_show_graph {
      _gui_frame_trace(gui_trace, "graph")
      _draw_gui_graph()
   }
   if _gui_show_inspector {
      _gui_frame_trace(gui_trace, "inspector")
      _draw_gui_inspector()
   }
   if _gui_show_editor {
      _gui_frame_trace(gui_trace, "sections")
      _draw_gui_sections()
   }
   if _gui_show_gallery {
      _gui_frame_trace(gui_trace, "gallery")
      _draw_gui_gallery(phase)
   }
   if _gui_show_probe {
      _gui_frame_trace(gui_trace, "probe")
      _draw_gui_probe()
   }
   if _gui_studio_split() || (_gui_show_browser && !_gui_show_editor) {
      _gui_frame_trace(gui_trace, "browser")
      _draw_gui_asset_browser()
   }
   ;; Remove the former floating toolbar and its pointer hit region.
   if gui.window_visible("studio_viewport_tools") { gui.show_window("studio_viewport_tools",false) }
   if (_gui_show_editor || _gui_show_browser) && !_term_open {
      def was_preview=asset_preview.active()
      _=asset_preview.draw(float(_win_w),float(_win_h),_profiler_viewport(),_ui_font(),_gui_show_editor && _gui_dock_enabled() && _gui_dock_ready)
      if was_preview && !asset_preview.active() { _invalidate_chrome_frame(3) }
   }
   if output_overlay && _gui_show_editor && _drawer>0 { _draw_studio_drawer(true) }
   if APP_STATS && perf_hud.details_visible() && !_term_open && !_proof_dump_active() && !_batch_dump_enabled() {
      if !perf_hud.panel(_profiler_viewport(),gui.scale()) {
         _sync_cursor_state("frame profiler closed")
      }
   }
   _gui_frame_trace(gui_trace, "end_frame")
   _main_loop_trace_once("[ui:editor-gui] end_frame.before")
   gui.end_frame()
   _=_engine_sync_theme()
   _main_loop_trace_once("[ui:editor-gui] end_frame.after")
   if parity_editor_compact {
      def rs_after = renderer_frame_stats()
      def sig =
      ui_app.app_renderer_stats_line(rs_before, true, true) + "|" +
      ui_app.app_renderer_stats_line(rs_after, true, true)
      if sig != _last_editor_parity_sig {
         _last_editor_parity_sig = sig
         def _discard_66 = ui_profile.print_text("[parity:editor] shot=editor_scene_compact begin " +
            ui_app.app_renderer_stats_line(rs_before, true, true))
         def _discard_67 = ui_profile.print_text("[parity:editor] shot=editor_scene_compact end   " +
            ui_app.app_renderer_stats_line(rs_after, true, true))
      }
   }
   if gui_trace {
      def gui_vo1 = _render_vertex_offset()
      _gui_frame_trace(gui_trace, "verts_added=" + to_str(gui_vo1 - gui_vo0))
   }
   return
}

;; idle
;; Reuse state only reads these values during the call and never retains the
;; dictionary; overwrite one scratch map instead of allocating per frame.
mut dict _idle_opts_scratch = dict(40)

fn _idle_opts(gui_now_frame, want_auto_capture=false) dict {
   if _loop_measure { _loop_idle_opts_builds+=1 }
   def anim_live = _anim_enabled || (is_dict(active_scene) && (bool(active_scene.get("anim_playing", false)) || bool(active_scene.get("anim_time_override", false))))
   def static_pose_ready = (!anim_live) && (_scene_static_pose_gpu_ready() || _scene_deform_idle_ready())
   def opts = _idle_opts_scratch
   opts["enabled"] = true
   opts["revision"] = _ui_pass_revision
   opts["theme_revision"] = gui.theme_revision()
   opts["geometry_revision"] = is_dict(active_scene) ? int(active_scene.get("geometry_revision",0)) : 0
   opts["material_revision"] = is_dict(active_scene) ? int(active_scene.get("material_tweak_revision",0)) : 0
   opts["warmup"] = ui_profile.env_int_cached("NY_UI_GUI_IDLE_REUSE_WARMUP", 1, 0, 128)
   opts["redraw_interval"] = ui_profile.env_int_cached("NY_UI_GUI_IDLE_REUSE_REDRAW_INTERVAL", 300, 0, 1000000)
   opts["trace"] = ui_profile.env_truthy_cached("NY_UI_GUI_IDLE_REUSE_TRACE")
   opts["gui_frame"] = bool(gui_now_frame)
   opts["gui_visible"] = _gui_visible
   opts["terminal_open"] = _term_open
   opts["first_frame_done"] = _did_first_frame
   opts["scene_active"] = _ui_scene_visible()
   opts["bench_active"] = ui_profile.ui_bench_enabled()
   opts["proof_dump"] = _proof_dump_active()
   opts["capture_request"] = gfx.renderer_capture_requested()
   opts["pending_capture"] = _pending_auto_dump || bool(want_auto_capture)
   opts["auto_capture"] = _auto_dump_enabled == 1
   opts["dump_suite"] = _gui_dump_suite_active_now()
   opts["batch_dump"] = _batch_dump_enabled()
   opts["layout_dirty"] = _gui_layout_dirty
   opts["layout_warm_frames"] = _gui_layout_warm_frames
   opts["projection_dirty"] = _proj_dirty
   opts["async_load"] = _scene_load_async_active()
   opts["startup_load"] = _startup_post_load_pending
   opts["dynamic_active"] = _gui_show_gallery || _gui_show_probe || _gui_asset_load_wait_mouse_up || APP_STATS || preview.is_live() || detail.enabled() || lighting.active() || _mesh_active() || _pose_active() || voxel_edit.active() || _static_world_redraw_frames>0
   opts["animation_busy"] = gui.animation_busy() || preview.busy() || asset_preview.busy() || simulation.playing(active_scene)
   opts["animated"] = anim_live
   opts["static_pose_ready"] = static_pose_ready
   opts["animation_count"] = (static_pose_ready || !anim_live) ? 0 : _anim_count
   opts["skin_count"] = static_pose_ready ? 0 : _skin_count
   opts["morph_target_count"] = static_pose_ready ? 0 : _morph_target_count
   opts["input_active"] = _ui_view_input_active() || gui.active_id() != ""
   opts["scroll_dx"] = _spdx
   opts["scroll_dy"] = _spdy
   opts["scroll_z"] = _spd_z
   opts["mouse_dx"] = _mouse_dx_acc
   opts["mouse_dy"] = _mouse_dy_acc
   opts["win_w"] = int(_win_w)
   opts["win_h"] = int(_win_h)
   opts
}

fn note_full_draw(gui_now_frame, want_auto_capture=false) {
   if !gui_now_frame { return }
   if _loop_fast_updates && !ui_idle.enabled() { return }
   ui_idle.note_full_draw(_idle_opts(gui_now_frame, want_auto_capture))
}

fn try_present(gui_now_frame, want_auto_capture=false) bool {
   if !gui_now_frame { return false }
   if _engine_theme_tick() { return false }
   if _loop_fast_updates && !ui_idle.enabled() { return false }
   _main_loop_cached_present = true
   def int reuse_t = _pt_collecting ? ticks() : 0
   def bool presented = ui_idle.try_present(_idle_opts(gui_now_frame, want_auto_capture),fn() {
         _main_loop_cached_present = false
         if _pt_collecting { _pt_reuse_redraws += 1 }
         _draw_frame(_render_phase,_term_open)
      })
   if _pt_collecting { _pt_record_reuse(ticks() - reuse_t, presented) }
   if !presented {
      _main_loop_cached_present = false
      return false
   }
   if _main_loop_cached_present {
      _last_world_ms = 0.0
      _last_ui_ms = 0.0
   }
   true
}

;; loop
mut int _first_frame_begin_fail_count = 0
mut bool _first_frame_begin_fail_reported = false
mut bool _app_prep_gui = false
mut bool _app_gui_nav_blocking = false
mut str _main_loop_gui_dump_path = ""
mut bool _main_loop_want_auto_capture = false
mut bool _main_loop_force_full_render = false
mut bool _main_loop_rendered = false
mut bool _main_loop_cached_present = false
mut bool _main_loop_world_cached = false
mut bool _loop_measure = false
mut bool _loop_fast_updates = true
mut int _loop_stage_start = 0
mut int _loop_update_pre_ns = 0
mut int _loop_update_event_ns = 0
mut int _loop_update_gui_ns = 0
mut int _loop_update_sim_ns = 0
mut int _loop_camera_solves = 0
mut int _loop_idle_opts_builds = 0
mut int _loop_fps_sample_calls = 0
mut int _loop_render_prep_ns = 0
mut int _loop_render_begin_ns = 0
mut int _loop_render_draw_ns = 0
mut int _loop_render_end_ns = 0
mut bool _loop_render_static = false
mut int _main_loop_draw_t0 = 0
mut int _main_loop_draw_t1 = 0
mut bool _middle_mouse_active = false
mut int _middle_mouse_suppress_scroll_until_ns = 0
mut int _mouse_delta_suppress_until_ns = 0
mut int _mouse_look_trace_count = 0
mut int _app_drag_trace_count = 0
mut int _app_pick_trace_count = 0
mut int _mouse_look_raw_until_ns = 0
mut int _mouse_look_last_event_ns = 0
mut int _mouse_look_last_frame = -1
mut str _mouse_look_last_source = ""
mut f64 _camera_sim_dt_smooth = 0.0
def int _MOUSE_LEFT = 0
def int _MOUSE_RIGHT = 1
mut bool _hook_hold_read=false
mut bool _hook_hold_on=false

fn _hook_hold() bool {
   if !_hook_hold_read { _hook_hold_read=true _hook_hold_on=ui_profile.env_trim_cached("NY_HOOK_HOLD")=="1" }
   _hook_hold_on
}

def int _MOUSE_MIDDLE = 2
def int _MIDDLE_SCROLL_SUPPRESS_NS = 180000000
def int _CURSOR_TRANSITION_SUPPRESS_NS = 16000000

fn _camera_interactive_enabled() bool {
   ;; Capture/replay and proof modes keep the historical camera
   ;; integrator and scroll semantics. The new response is for the live scene.
   if !_active_scene_valid() || ui_profile.headless_enabled() || ui_profile.replay_enabled() ||
   ui_profile.ui_bench_enabled() || _auto_dump_enabled==1 || _cli_dump_requested ||
   _batch_dump_enabled() || _gui_dump_suite_active || _gui_probe_mode_enabled() || _proof_dump_active() { return false }
   ui_profile.env_toggle_cached("NY_UI_EDITOR_NAVIGATION",true)
}

fn _camera_sim_dt(any dt,bool interactive=false) f64 {
   mut f64 raw = float(dt)
   if is_nan(raw) || is_inf(raw) || raw<0.0 { raw=0.0 }
   if !interactive && raw <= 0.0 { raw = 0.0001 }
   ;; Exact integration needs actual elapsed time rather than an EMA of past
   ;; frame intervals. Keep the existing explicit dt overrides and legacy
   ;; defaults; bound a live stall so an idle frame cannot teleport the view.
   def int max_ms = ui_profile.env_int_cached("NY_UI_CAMERA_DT_MAX_MS", interactive ? 100 : 33, 8, 100)
   def int min_ms = ui_profile.env_int_cached("NY_UI_CAMERA_DT_MIN_MS", interactive ? 0 : 1, 0, 16)
   mut f64 lo = float(min_ms) / 1000.0
   mut f64 hi = float(max_ms) / 1000.0
   if !interactive && lo < 0.0001 { lo = 0.0001 }
   if hi < lo { hi = lo }
   raw = float(clamp(raw, lo, hi))
   def int smooth_pct = ui_profile.env_int_cached("NY_UI_CAMERA_DT_SMOOTH_PCT", interactive ? 0 : 35, 0, 100)
   if smooth_pct <= 0 {
      _camera_sim_dt_smooth = raw
      return raw
   }
   if _camera_sim_dt_smooth <= 0.0 {
      _camera_sim_dt_smooth = raw
      return raw
   }
   def f64 alpha = clamp(float(smooth_pct) / 100.0, 0.0, 1.0)
   def f64 smoothed = float(_camera_sim_dt_smooth)
   def f64 delta = float(raw) - smoothed
   def f64 weighted_delta = float(delta * alpha)
   _camera_sim_dt_smooth = float(smoothed + weighted_delta)
   _camera_sim_dt_smooth
}

fn _app_input_trace(str msg) bool {
   if !ui_profile.env_truthy_cached("NY_UI_INPUT_TRACE") { return false }
   def is_drag = str.startswith(msg, "drag ") || str.startswith(msg, "pick ") || str.startswith(msg, "scene ")
   if is_drag {
      def drag_limit = ui_profile.env_int_cached("NY_UI_DRAG_TRACE_LIMIT", 64, 0, 1000000)
      if _app_drag_trace_count >= drag_limit { return false }
      _app_drag_trace_count += 1
      ui_profile.eprint_text("[ui:input] " + msg)
      return true
   }
   def limit = ui_profile.env_int_cached("NY_UI_APP_INPUT_TRACE_LIMIT", 24, 0, 1000000)
   if _mouse_look_trace_count >= limit { return false }
   _mouse_look_trace_count += 1
   ui_profile.eprint_text("[ui:input] " + msg)
   true
}

fn _ui_begin_hotkey_text_suppress() {
   _hotkey_text_suppress_until_ns = ticks() + 120000000
}

fn _ui_consume_hotkey_text_spill(typ) {
   if typ != EVENT_KEY_CHAR { return false }
   if _hotkey_text_suppress_until_ns <= 0 { return false }
   def now = ticks()
   if now <= _hotkey_text_suppress_until_ns {
      _hotkey_text_suppress_until_ns = 0
      _dbg_ui("[ui:key] consumed hotkey text spill")
      return true
   }
   _hotkey_text_suppress_until_ns = 0
   false
}

fn _app_poll_f1_hotkey() bool {
   if _overlay_open() { return false }
   def f1_down = key_down(_app_win, _KEY_EDITOR)
   if _hotkey_f1_down {
      if !f1_down { _hotkey_f1_down = false }
      return f1_down
   }
   if f1_down && !_hotkey_f1_down {
      _hotkey_f1_down = true
      def _discard_f1 = _hotkey_toggle_editor()
      _suppress_mouse_deltas(_CURSOR_TRANSITION_SUPPRESS_NS)
      return true
   }
   false
}

;; While the weapon wheel is open the mouse points at it and the view holds.
mut list _wheel_hold=[]

fn _mine_active(any physics) bool {
   if !is_dict(physics) { return false }
   bool(physics.get("drill",{}).get("mine_active",false))
}

fn _block_mine_input(any physics) {
   if !is_dict(physics) { return }
   physics["mine_input_blocked"]=true
   if !physics.contains("drill") { return }
   def dict drill=physics["drill"]
   physics["trigger"]=false
   drill["buffer"]=0.0 drill["mine_ready"]=false drill["mine_release"]=true
   drill["mine_active"]=false drill["mine_aim"]={}
}

fn _mine_context_input(dict scene,dict sim) {
   def physics=scene.get("physics",0)
   if !is_dict(physics) || !physics.contains("drill") { return }
   def f64 scale=max(1e-8,float(scene.get("fit_scale",1.0)))
   def list eye=[(float(sim.get("cam_x",0.0))-float(scene.get("fit_tx",0.0)))/scale,
      (float(sim.get("cam_y",0.0))-float(scene.get("fit_ty",0.0)))/scale,
      (float(sim.get("cam_z",0.0))-float(scene.get("fit_tz",0.0)))/scale]
   def f64 yaw=float(sim.get("yaw",0.0))*PI/180.0,pitch=float(sim.get("pitch",0.0))*PI/180.0
   def list forward=[sin(yaw)*cos(pitch),sin(pitch),-cos(yaw)*cos(pitch)]
   game.mine_context(physics,physics.get("player",{}),sim,eye,forward)
   if _mine_active(physics) || bool(physics["drill"].get("mine_release",false)) { _aim_held=false }
}

fn _wheel_button_gate(dict physics,dict sim) {
   def bool open=bool(physics.get("wheel",{}).get("open",false))
   if !open && !bool(physics.get("wheel_release",false)) { return }
   ;; Opening/closing the wheel consumes both mouse and pad triggers until
   ;; both are released. Continuous fire cannot cross the wheel boundary.
   physics["wheel_release"]=open || bool(sim.get("mine_primary",false)) || bool(sim.get("mine_secondary",false)) || bool(sim.get("key_x",false))
   physics["trigger"]=false
   if physics.contains("drill") { physics["drill"]["buffer"]=0.0 }
   sim["fire"]=false sim["secondary"]=false sim["grapple"]=false sim["reel"]=false sim["key_x"]=false
   _aim_held=false
   if physics["wheel_release"] {
      sim["mine_controls"]=false
      _block_mine_input(physics)
   }
}

;; NY_PAD_FAKE=1 drives the pad from the keyboard so a headless run can
;; test the bindings: arrows are the right stick, WASD stays the left,
;; keypad 0..9 are A B X Y LB RB Back Start L3 R3, keypad + and - are the
;; right and left triggers, keypad / and * are d-pad up and down.
mut int _pad_fake_on= -1

fn _pad_fake(any keys) list {
   if _pad_fake_on<0 { _pad_fake_on=ui_profile.env_truthy_cached("NY_PAD_FAKE") ? 1 : 0 }
   if _pad_fake_on==0 { return [] }
   def kp=[uin.KEY_KP_0,uin.KEY_KP_1,uin.KEY_KP_2,uin.KEY_KP_3,uin.KEY_KP_4,uin.KEY_KP_5,uin.KEY_KP_6,uin.KEY_KP_7,-1,uin.KEY_KP_8,uin.KEY_KP_9,uin.KEY_KP_DIVIDE,-1,uin.KEY_KP_MULTIPLY,-1]
   mut buttons=[]
   for k in kp { buttons=append(buttons,int(k)>=0 && key_down(_app_win,int(k))) }
   def f64 sx=(key_down(_app_win,uin.KEY_RIGHT) ? 1.0 : 0.0)-(key_down(_app_win,uin.KEY_LEFT) ? 1.0 : 0.0)
   def f64 sy=(key_down(_app_win,uin.KEY_DOWN) ? 1.0 : 0.0)-(key_down(_app_win,uin.KEY_UP) ? 1.0 : 0.0)
   def f64 lx=(key_down(_app_win,uin.KEY_D) ? 1.0 : 0.0)-(key_down(_app_win,uin.KEY_A) ? 1.0 : 0.0)
   def f64 ly=(key_down(_app_win,uin.KEY_S) ? 1.0 : 0.0)-(key_down(_app_win,uin.KEY_W) ? 1.0 : 0.0)
   [buttons,[lx,ly,sx,sy,key_down(_app_win,uin.KEY_KP_SUBTRACT) ? 1.0 : 0.0,key_down(_app_win,uin.KEY_KP_ADD) ? 1.0 : 0.0]]
}

fn _pad_key(int k,bool press) {
   _ui_handle_menu_hotkey(press ? EVENT_KEY_PRESSED : EVENT_KEY_RELEASED,{"key":k,"action":1,"mods":0,"pad":true})
}

;; Play on a gamepad. Every binding reuses the keyboard path, so a button
;; and its key can never drift apart:
;;   LS move, L3 sprint (kept until the stick rests; click twice to dash
;;   toward the stick), RS look, A jump,
;;   B crouch or slide, d-pad down prone, R3 roll, flip or stunt (quick
;;   melee with a gun and the stick at rest, round swap while aiming), LT aim,
;;   RT fire (the grapple too, from its muzzle), Y reload, X use (hold to throw), LB tap hands,
;;   LB hold weapon wheel as in GTA V (pick with RS, LS still moves), d-pad left and
;;   right lean,
;;   D-pad up fittings, RB frag (with LT a stun grenade), LT + d-pad down sticky
;;   charge, LT + X resupply, LT + B fall, Back tap camera, Back hold
;;   attachment cards (d-pad or RS pick, A fit, B close), Start menu.
fn _pad_play(dict sim,any physics,int slot,bool practice,f64 dt) {
   if !is_dict(physics) { return }
   _pause_load_once()
   if keyguide.is_open() {
      gamepad.mapped(false)
      if gamepad.pressed(gamepad.B) || gamepad.pressed(gamepad.START) { keyguide.press(uin.KEY_ESCAPE) }
      elif gamepad.pressed(gamepad.LEFT) { keyguide.press(uin.KEY_LEFT) }
      elif gamepad.pressed(gamepad.RIGHT) { keyguide.press(uin.KEY_RIGHT) }
      else { return }
      _invalidate_chrome_frame(2)
      return
   }
   if keypad.is_open() {
      ;; The keypad: d-pad turns the dial, A enters, B erases, Start closes.
      gamepad.mapped(false)
      if gamepad.pressed(gamepad.UP) || gamepad.pressed(gamepad.RIGHT) { _keypad_press(uin.KEY_UP) }
      if gamepad.pressed(gamepad.DOWN) || gamepad.pressed(gamepad.LEFT) { _keypad_press(uin.KEY_DOWN) }
      if gamepad.pressed(gamepad.A) { _keypad_press(uin.KEY_ENTER) }
      if gamepad.pressed(gamepad.B) { _keypad_press(uin.KEY_BACKSPACE) }
      if gamepad.pressed(gamepad.START) { _keypad_press(uin.KEY_ESCAPE) }
      return
   }
   if pausemenu.is_open() {
      gamepad.mapped(false)
      ;; A pad row of the bindings page takes the next play button pressed.
      if pausemenu.pad_waiting() {
         for b in [gamepad.A,gamepad.B,gamepad.X,gamepad.Y,gamepad.LB,gamepad.RB,gamepad.L3,gamepad.R3] {
            if gamepad.raw_pressed(int(b)) { pausemenu.use_pad(true) _pause_result(-1,pausemenu.press_pad(int(b))) return }
         }
         if gamepad.pressed(gamepad.START) { _pause_press(uin.KEY_ESCAPE) }
         return
      }
      ;; Never translate a d-pad direction into a keyboard binding.
      if pausemenu.capturing() {
         if gamepad.pressed(gamepad.B) || gamepad.pressed(gamepad.START) { _pause_press(uin.KEY_ESCAPE) }
         return
      }
      ;; Consume one edge per frame so a simultaneous Back and Accept
      ;; cannot both dismiss and activate an item.
      if gamepad.pressed(gamepad.B) || gamepad.pressed(gamepad.START) { pausemenu.use_pad(true) _pause_press(uin.KEY_ESCAPE) return }
      if gamepad.pressed(gamepad.A) { pausemenu.use_pad(true) _pause_press(uin.KEY_ENTER) return }
      if gamepad.pressed(gamepad.LB) { pausemenu.use_pad(true) _pause_press(uin.KEY_PAGE_UP) return }
      if gamepad.pressed(gamepad.RB) { pausemenu.use_pad(true) _pause_press(uin.KEY_PAGE_DOWN) return }
      _pause_pad_nav()
      return
   }
   ;; Remapped play buttons apply from here on, but not on the cards below.
   gamepad.mapped(practice)
   if practice && !physics.get("garage",false) && !physics.get("rally_debug",false) &&
   !physics.get("wheel",{}).get("open",false) && !physics.get("inspect",{}).get("open",false) {
      if suite.held(physics) || gamepad.down(gamepad.L3) && (gamepad.down(gamepad.LEFT) || gamepad.down(gamepad.RIGHT)) {
         _pad_rt=gamepad.trigger(1)>0.25
         if gamepad.pressed(gamepad.A) || gamepad.pressed(gamepad.B) {
            suite.resume(physics,gamepad.pressed(gamepad.B))
         } elif gamepad.pressed(gamepad.START) { _app_handle_escape_key(uin.KEY_ESCAPE) }
         else {
            def int dir=(gamepad.down(gamepad.RIGHT) ? 1 : 0)-(gamepad.down(gamepad.LEFT) ? 1 : 0)
            if suite.repeat_step(physics,dir,dt) { _time_seek(physics,dir) }
         }
         return
      }
      physics["time_direction"]=0
   }
   if drivepad.read(physics,sim,options.value("wheel_curve"),options.value("pedal_dead"),tuning.pad_invert) {
      if gamepad.pressed(gamepad.START) { _app_handle_escape_key(uin.KEY_ESCAPE) }
      return
   }
   def wheel=physics.get("wheel",{})
   def bool picking=wheel.get("open",false)
   if picking {
      ;; With the wheel up the right stick points at a slot, as in GTA V,
      ;; and the left stick keeps moving; the camera holds still. A centred
      ;; stick keeps the last pick, so letting go of LB takes what was
      ;; pointed at.
      def raw=gamepad.stick(1)
      def f64 px=float(raw[0]),py= -float(raw[1])
      if px*px+py*py>0.25 { wheel["x"]=px*24.0 wheel["y"]=py*24.0 }
   }
   def look=picking ? [0.0,0.0] : gamepad.look_stick(1,tuning.pad_curve)
   def f64 lt=gamepad.trigger(0),rt=gamepad.trigger(1)
   ;; Degrees per second at full tilt (practice settings). The sights slow
   ;; it in step with the trigger instead of snapping at a threshold. A
   ;; full sideways tilt held past 0.12 s ramps yaw up to (1 + boost) over
   ;; 0.35 s, so a quick 180 needs no stick gymnastics; any easing resets
   ;; it. The stick turns in degrees: _pad_look_apply converts them to the
   ;; camera's mouse units with the gain the camera really applies, after
   ;; the mouse aim slowdown is set, so neither that slowdown nor the
   ;; look multiplier scales the stick a second time.
   def f64 lx=float(look[0]),ly=float(look[1])
   ;; Reset the turn boost on reversal. A flick across centre should
   ;; start with the same precision as a fresh turn.
   _pad_rim=abs(lx)>=0.9 && lx*_pad_last_x>0.0 ? _pad_rim+dt : 0.0
   _pad_last_x=lx
   def f64 ramp=max(0.0,min(1.0,(_pad_rim-0.12)/0.35))
   def f64 boost=1.0+tuning.pad_boost*ramp*ramp*(3.0-2.0*ramp)
   def f64 sight=max(0.0,min(1.0,(lt-0.2)/0.5))
   def f64 slow=1.0+(tuning.pad_ads-1.0)*sight
   def f64 deg=tuning.pad_look*slow*dt
   sim["pad_yaw"]=lx*deg*boost
   sim["pad_pitch"]=ly*deg*options.value("pad_vertical")*(tuning.pad_invert ? -1.0 : 1.0)
   if ui_profile.env_truthy_cached("NY_PAD_TRACE") && lx!=0.0 { print("[pad] look",lx,"yaw deg/s",lx*tuning.pad_look*slow*boost,"boost",boost) }
   def move=gamepad.stick(0)
   def f64 tilt=float(move[0])*float(move[0])+float(move[1])*float(move[1])
   ;; L3 latches sprint; a second click within 0.3 s dashes toward the stick.
   _pad_l3+=dt
   if gamepad.pressed(gamepad.L3) {
      if _pad_l3<0.3 { sim["dash"]=true }
      _pad_l3=0.0
   }
   if gamepad.run(gamepad.pressed(gamepad.L3),tilt,dt) {
      ;; A sprint is full pace: a stick short of its rim only steers it.
      def f64 full=1.0/sqrt(tilt)
      sim["key_shift"]=true
      sim["move_x"]=float(move[0])*full sim["move_y"]= -float(move[1])*full
   }
   ;; Back: a tap steps the camera (F5), holding it 0.4 s opens the
   ;; attachment cards (T) in practice.
   if gamepad.pressed(gamepad.BACK) { _pad_back=0.0 }
   if gamepad.down(gamepad.BACK) && _pad_back>=0.0 {
      _pad_back+=dt
      if _pad_back>=0.4 && practice { _pad_back= -1.0 _inspect_toggle(physics) }
   }
   if gamepad.released(gamepad.BACK) {
      if _pad_back>=0.0 { _pad_key(uin.KEY_F5,true) _pad_key(uin.KEY_F5,false) }
      _pad_back= -1.0
   }
   if !gamepad.down(gamepad.B) { _pad_eat_b=false }
   def ins=physics.get("inspect",{})
   if practice && is_dict(ins) && ins.get("open",false) {
      ;; The cards own the buttons: the right stick moves the cursor (the
      ;; inspect capture turns look into cursor motion), the d-pad jumps
      ;; card to card, A fits, B or Start closes. Nothing fires or jumps.
      gamepad.mapped(false)
      if gamepad.pressed(gamepad.A) {
         def pick=game.inspect_pick(physics)
         _apply_inspection(physics,pick)
      }
      mut int sx=0
      mut int sy=0
      if gamepad.pressed(gamepad.RIGHT) { sx=1 }
      if gamepad.pressed(gamepad.LEFT) { sx= -1 }
      if gamepad.pressed(gamepad.DOWN) { sy=1 }
      if gamepad.pressed(gamepad.UP) { sy= -1 }
      if sx!=0 || sy!=0 {
         def at=game.inspect_step(physics,sx,sy)
         if at.len==2 { ins["x"]=float(at[0]) ins["y"]=float(at[1]) }
      }
      if gamepad.pressed(gamepad.B) || gamepad.pressed(gamepad.START) { _pad_eat_b=true _inspect_toggle(physics) }
      _pad_rt=rt>0.35
      return
   }
   if gamepad.down(gamepad.B) && !_pad_eat_b {
      ;; LT + B drops into a fall (B on the keyboard); B alone crouches.
      if lt>0.35 { if gamepad.pressed(gamepad.B) { _pad_key(uin.KEY_B,true) _pad_key(uin.KEY_B,false) } }
      else { sim["key_ctrl"]=true }
   }
   ;; D-pad down: prone; with LT, arm or set off the sticky charge (K).
   if gamepad.down(gamepad.DOWN) { if lt>0.35 { sim["key_k"]=true } else { sim["key_c"]=true } }
   ;; R3: while aiming it swaps the round type; with a gun out (a gun slot
   ;; or a utility muzzle, modes 10 and up) and the left stick at rest it
   ;; is the quick melee; otherwise it rolls toward the stick.
   def bool gun=mounts.is_gun(slot) || slot>=10
   if gamepad.down(gamepad.R3) {
      if lt>0.35 { sim["key_n"]=true }
      elif gun && tilt<0.04 { sim["key_x"]=true }
      else { sim["key_z"]=true }
   }
   def f64 lean=(gamepad.down(gamepad.RIGHT) ? 1.0 : 0.0)-(gamepad.down(gamepad.LEFT) ? 1.0 : 0.0)
   if lean!=0.0 { sim["lean"]=lean }
   if !practice { return }
   ;; Picking on the wheel neither aims nor fires; LB still closes it below.
   if picking {
      _pad_rt=rt>0.35
      if gamepad.released(gamepad.LB) { _pad_key(uin.KEY_TAB,false) }
      return
   }
   ;; Open before consuming trigger edges. Once open, Up navigates the cards.
   if gamepad.down(gamepad.UP) && lt>0.35 { sim["key_l"]=true }
   elif gamepad.pressed(gamepad.UP) {
      _inspect_toggle(physics)
      _pad_rt=rt>0.35
      return
   }
   if lt>0.35 { sim["secondary"]=true _aim_held=true }
   def bool fire=rt>haptics.breakpoint(slot,int(physics.get("drill",{}).get("mode",slot)),bool(_pad_rt))
   if fire {
      sim["fire"]=true
      if slot==12 { sim["grapple"]=true }
   }
   if fire && !bool(_pad_rt) { physics["trigger"]=true }
   _pad_rt=fire
   if lt>0.35 && slot==12 { sim["reel"]=true }
   if gamepad.pressed(gamepad.Y) { _pad_key(uin.KEY_R,true) _pad_y=0.0 }
   if gamepad.released(gamepad.Y) { _pad_key(uin.KEY_R,false) }
   ;; Holding Y for a second goes back to the last checkpoint.
   if gamepad.down(gamepad.Y) && !_mine_active(physics) { _pad_y+=dt if _pad_y>=1.0 && _pad_y-dt<1.0 { sim["key_j"]=true } }
   ;; LT + X resupplies at a station (U); X alone uses, holding throws.
   if gamepad.down(gamepad.X) && lt>0.35 { sim["key_u"]=true }
   elif gamepad.pressed(gamepad.X) { _pad_key(uin.KEY_F,true) }
   if gamepad.released(gamepad.X) { _pad_key(uin.KEY_F,false) }
   if gamepad.pressed(gamepad.LB) { _pad_key(uin.KEY_TAB,true) }
   if gamepad.released(gamepad.LB) { _pad_key(uin.KEY_TAB,false) }
   ;; RB throws a frag, or a stun grenade with LT held.
   if gamepad.down(gamepad.RB) { if lt>0.35 { sim["key_y"]=true } else { sim["key_v"]=true } }
   if gamepad.pressed(gamepad.START) { _app_handle_escape_key(uin.KEY_ESCAPE) }
}

;; The Light rail part's beam (training.ny sets drill.flashlight). One
;; reused light record; the scene appends it after the authored lights.
mut dict _flash_light={}

fn _flashlight(dict physics) {
   def fl=physics.get("drill",{}).get("flashlight",[])
   def beams=physics.get("drive_lights",nil)
   if is_list(beams) && beams.len>0 {
      active_scene["runtime_lights"]=beams
      if ui_profile.env_truthy_cached("NY_FLASH_TRACE") { print("[headlamps]",beams.len,beams[0]["position"],beams[0]["direction"]) }
   } elif is_list(fl) && fl.len==2 {
      if _flash_light.len==0 {
         _flash_light={"name":"Flashlight","type":"spot","color":[1.0,0.95,0.86],"intensity":110.0,"range":30.0,"outer_cone_cos":0.95}
      }
      _flash_light["position"]=fl[0]
      _flash_light["direction"]=fl[1]
      active_scene["runtime_lights"]=[_flash_light]
      if ui_profile.env_truthy_cached("NY_FLASH_TRACE") { print("[flash] at",fl[0],"dir",fl[1],"lights",active_scene.get("scene_lights_count",-1)) }
   } elif active_scene.contains("runtime_lights") { _=dict_remove(active_scene,"runtime_lights") }
   _=scene_engine.scene_runtime_lights_sync(active_scene)
}

;; In the buried halls no sunlight arrives (the hatch shaft aside), so the
;; renderer can drop the sun and its three shadow cascades there.
fn _sun_blocked(any physics) bool {
   if !is_dict(physics) || !active_scene.get("play_view",false) { return false }
   def b=physics.get("player",{})
   if !is_dict(b) || !b.contains("x") { return false }
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   game.indoors(x,y,z)
}

mut f64 _pad_back= -1.0
mut bool _pad_eat_b=false

fn _apply_inspection(dict physics,list pick) {
   if pick.len!=2 { return }
   def ins=physics.get("inspect",{})
   if ins.get("blocks",false) {
      ;; Only a card from this palette can change the held sample.
      if pick[0]=="guide" && ins.get("world",false) {
         physics["drill"]["brush_guide"]=int(pick[1])
         return
      }
      if pick[0]=="size" && ins.get("world",false) {
         physics["drill"]["brush_radius"]=int(pick[1])
         return
      }
      if pick[0]=="brush" { physics["drill"]["brush"]=to_str(pick[1]) }
      elif pick[0]=="block" { physics["drill"]["mine_material"]=int(pick[1]) }
      else { return }
      _inspect_toggle(physics)
      _block_mine_input(physics)
      return
   }
   if pick[0]=="block" || pick[0]=="brush" || pick[0]=="size" || pick[0]=="guide" { return }
   physics["fit_mount"]=pick[0] physics["fit_name"]=pick[1] physics["action"]="fit"
}

fn _inspect_toggle(dict physics) {
   def bool open=!physics.get("inspect",{}).get("open",false)
   if open && _mine_active(physics) {
      if physics["drill"].get("mine_aim",{}).get("sculpt",false) {
         def f64 r=float(physics["drill"].get("brush_radius",4.0))
         physics["drill"]["brush_radius"]=r==4.0 ? 6.0 : (r==6.0 ? 2.5 : 4.0)
         return
      }
      def bool world=physics["drill"].get("mine_aim",{}).get("world",false)
      physics["inspect"]={"open":true,"blocks":true,"world":world,"x":0.0,"y":0.0,"t":0.0}
      _block_mine_input(physics)
      _aim_held=false _inspect_hold=[]
      return
   }
   if open && !mounts.can_inspect(physics.get("drill",{})) { return }
   if open {
      _aim_held=false physics["trigger"]=false
      physics["drill"]["buffer"]=0.0 physics["drill"]["queued_shot"]=false
   }
   physics["inspect"]={"open":open,"x":0.0,"y":0.0,"t":0.0}
   _inspect_hold=[]
}

mut bool _pad_rt=false
mut f64 _pad_l3=9.0
mut bool _pick_pending=false
mut f64 _pad_y=0.0
mut f64 _pad_last_x=0.0
mut f64 _pad_rim=0.0

fn _wheel_capture(dict sim,f64 dt) {
   if !is_dict(active_scene) || !is_dict(active_scene.get("physics",nil)) { return }
   def wheel=active_scene["physics"].get("wheel",{})
   if !wheel.get("open",false) { _wheel_hold=[] return }
   def int elapsed=ticks()-int(wheel["pressed"])
   if elapsed<180000000 { return }
   wheel["visible"]=true
   def list now=[float(sim.get("yaw",0.0)),float(sim.get("pitch",0.0)),float(sim.get("target_yaw",0.0)),float(sim.get("target_pitch",0.0))]
   if _wheel_hold.len==4 {
      mut f64 x=float(wheel.get("x",0.0))+(float(now[2])-float(_wheel_hold[2]))
      mut f64 y=float(wheel.get("y",0.0))+(float(now[3])-float(_wheel_hold[3]))
      def f64 len=sqrt(x*x+y*y)
      if len>24.0 { x=x*24.0/len y=y*24.0/len }
      wheel["x"]=x wheel["y"]=y
      sim["yaw"]=_wheel_hold[0] sim["pitch"]=_wheel_hold[1]
      sim["target_yaw"]=_wheel_hold[2] sim["target_pitch"]=_wheel_hold[3]
   } else { _wheel_hold=now }
   wheel["t"]=float(wheel.get("t",0.0))+dt
}

;; Attachment inspect (T): the view holds still and the mouse moves a cursor
;; over the cards, 7 px per degree of look (about 1 px a mouse count).
mut list _inspect_hold=[]

fn _inspect_capture(dict sim,f64 dt) {
   if !is_dict(active_scene) || !is_dict(active_scene.get("physics",nil)) { return }
   def ins=active_scene["physics"].get("inspect",{})
   if !ins.get("open",false) { _inspect_hold=[] return }
   if !ins.get("blocks",false) && !mounts.can_inspect(active_scene["physics"].get("drill",{})) {
      ins["open"]=false
      _inspect_hold=[]
      return
   }
   def list now=[float(sim.get("yaw",0.0)),float(sim.get("pitch",0.0)),float(sim.get("target_yaw",0.0)),float(sim.get("target_pitch",0.0))]
   if _inspect_hold.len==4 {
      def f64 lim_x=float(_win_w)*0.5,lim_y=float(_win_h)*0.5
      ;; Mouse right moves the cursor right, mouse up moves it up.
      ins["x"]=min(lim_x,max(-lim_x,float(ins.get("x",0.0))+(float(now[2])-float(_inspect_hold[2]))*7.0))
      ins["y"]=min(lim_y,max(-lim_y,float(ins.get("y",0.0))-(float(now[3])-float(_inspect_hold[3]))*7.0))
      sim["yaw"]=_inspect_hold[0] sim["pitch"]=_inspect_hold[1]
      sim["target_yaw"]=_inspect_hold[2] sim["target_pitch"]=_inspect_hold[3]
   } else { _inspect_hold=now }
   ins["t"]=float(ins.get("t",0.0))+dt
}

fn _perf_hud_mode_hotkey(int k) bool {
   if k!=uin.KEY_TAB && k!=uin.KEY_RIGHT && k!=uin.KEY_LEFT { return false }
   ;; The F3 press that starts the chord may just have closed the card.
   if !APP_STATS { APP_STATS=true }
   if k==uin.KEY_TAB || k==uin.KEY_RIGHT { return perf_hud.cycle_mode(1) }
   if k==uin.KEY_LEFT { return perf_hud.cycle_mode(-1) }
   false
}

fn _time_seek(dict state,int dir) {
   def str msg=suite.scrub(state,dir)
   if suite.held(state) {
      _=gamepad.triggers([],[])
      _=gamepad.rumble(0.035,0.14,12,"checkpoint")
      _drop_history()
   } elif state.contains("drill") {
      state["drill"]["notice"]=msg state["drill"]["notice_time"]=1.6
   }
   if ui_profile.env_truthy_cached("NY_UI_HOTKEY_TRACE") { print("[suite]",msg) }
}

fn _ui_handle_menu_hotkey(typ, data, fast=false) bool {
   if typ==EVENT_MOUSE_BUTTON_PRESSED || typ==EVENT_MOUSE_SCROLL ||
   (typ==EVENT_KEY_PRESSED && !data.get("pad",false) && int(data.get("action",1))!=2) { gamepad.keyboard() }
   if _overlay_open() {
      if typ==EVENT_KEY_CHAR || typ==EVENT_KEY_CHAR_MODS { return true }
      if typ==EVENT_MOUSE_BUTTON_PRESSED || typ==EVENT_MOUSE_BUTTON_RELEASED ||
      typ==EVENT_MOUSE_POS_CHANGED || typ==EVENT_MOUSE_SCROLL {
         if is_dict(data) && keyguide.is_open() {
            if typ==EVENT_MOUSE_SCROLL && float(data.get("dy",0.0))!=0.0 {
               keyguide.press(float(data["dy"])>0.0 ? uin.KEY_LEFT : uin.KEY_RIGHT)
            } elif typ==EVENT_MOUSE_BUTTON_RELEASED && int(data.get("button",-1))==_MOUSE_RIGHT {
               keyguide.press(uin.KEY_ESCAPE)
            }
         } elif is_dict(data) && pausemenu.is_open() {
            def int button=int(data.get("button",-1))
            if typ==EVENT_MOUSE_BUTTON_PRESSED || typ==EVENT_MOUSE_SCROLL { pausemenu.use_pad(false) }
            if typ==EVENT_MOUSE_BUTTON_RELEASED && button==_MOUSE_RIGHT { _pause_press(uin.KEY_ESCAPE) }
            else {
               def pos=data.contains("x") && data.contains("y") ? _event_mouse_xy_view(data) : _cursor_xy_view()
               def result=pausemenu.pointer(float(_win_w),float(_win_h),gfx.font_line_height(int(_ui_font())),
                  float(pos[0]),float(pos[1]),typ,button,float(data.get("dy",0.0)))
               if result[0]!="" { _pause_result(-1,result) }
            }
         }
         _invalidate_chrome_frame(2)
         return true
      }
   }
   _ui_set_update_stage("hotkey.menu.start")
   if typ != EVENT_KEY_PRESSED && typ != EVENT_KEY_RELEASED { return false }
   _ui_set_update_stage("hotkey.menu.data")
   if !is_dict(data) { return false }
   _ui_set_update_stage("hotkey.menu.key")
   def fn_key = uin.event_function_key(data)
   mut int k = fn_key > 0 ? fn_key : uin.event_key(data)
   if k == 0 { return false }
   if keyguide.is_open() && typ==EVENT_KEY_RELEASED { return true }
   if keyguide.is_open() && typ==EVENT_KEY_PRESSED {
      if int(data.get("action",1))!=2 || k==uin.KEY_BACKSPACE {
         keyguide.press(k)
         _invalidate_chrome_frame(2)
         if !keyguide.is_open() { _clear_camera_input_state() _suppress_mouse_deltas(_CURSOR_TRANSITION_SUPPRESS_NS) }
      }
      return true
   }
   if pausemenu.is_open() {
      if typ==EVENT_KEY_PRESSED && !data.get("pad",false) { pausemenu.use_pad(false) }
      ;; A held arrow repeats like any list; other keys act once per press.
      def bool steps=k==uin.KEY_UP || k==uin.KEY_DOWN || k==uin.KEY_LEFT || k==uin.KEY_RIGHT || k==uin.KEY_PAGE_UP || k==uin.KEY_PAGE_DOWN
      if typ==EVENT_KEY_PRESSED && (int(data.get("action",1))!=2 || (steps && !pausemenu.capturing())) {
         if k==_KEY_EDITOR && !pausemenu.capturing() { _hotkey_f1_down=true _pause_result(k,["studio","",0.0]) }
         else { _pause_press(k) }
      }
      return true
   }
   if keypad.is_open() {
      if typ==EVENT_KEY_PRESSED && (int(data.get("action",1))!=2 || k==uin.KEY_BACKSPACE) { _keypad_press(k) }
      return true
   }
   if _practice() && active_scene.get("play_view",false) {
      def state=active_scene["physics"]
      if suite.held(state) {
         if typ==EVENT_KEY_PRESSED && (k==uin.KEY_ENTER || k==uin.KEY_BACKSPACE) {
            suite.resume(state,k==uin.KEY_BACKSPACE)
            return true
         }
         if typ==EVENT_KEY_PRESSED && k!=uin.KEY_COMMA && k!=uin.KEY_PERIOD && k!=uin.KEY_ESCAPE { return true }
      }
      if (k==uin.KEY_COMMA || k==uin.KEY_PERIOD) && !state.get("garage",false) &&
      !state.get("wheel",{}).get("open",false) && !state.get("inspect",{}).get("open",false) &&
      (int(data.get("mods",data.get("mod",0))) & (MOD_ALT | MOD_CONTROL))==0 {
         if typ==EVENT_KEY_PRESSED { _time_seek(state,k==uin.KEY_COMMA ? -1 : 1) }
         return true
      }
   }
   if _debug_key(typ,data,k) { return true }
   if k==uin.KEY_F12 && typ==EVENT_KEY_PRESSED && int(data.get("action",1))!=2 && _open_source() { return true }
   ;; Rebound play keys (ui/bindings.ny); the pad's own key events are not.
   if bindings.is_bound() && !data.get("pad",false) && _practice() { k=bindings.from_key(k) }
   if _practice() && active_scene.get("play_view",false) {
      def driving_state=active_scene["physics"]
      if driving_state.get("lab_scene",false) && (((k==uin.KEY_F || k==uin.KEY_O) && driving_state.get("rally_near",false)) ||
         (driving_state.get("driving",false) && (k==uin.KEY_F || k==uin.KEY_R || k==uin.KEY_C || k==uin.KEY_H ||
               k==uin.KEY_Z || k==uin.KEY_X || k==uin.KEY_M || k==uin.KEY_L || k==uin.KEY_Q || k==uin.KEY_E ||
               k==uin.KEY_J || k==uin.KEY_U || k==uin.KEY_O || k==uin.KEY_P || k==uin.KEY_T || ((driving_state.get("rally_debug",false) || driving_state.get("garage",false)) && (k==uin.KEY_UP || k==uin.KEY_DOWN || k==uin.KEY_LEFT || k==uin.KEY_RIGHT || k==uin.KEY_PAGE_UP || k==uin.KEY_PAGE_DOWN || k==uin.KEY_BACKSPACE || k==uin.KEY_DELETE))))) {
         ;; Held arrows run through the settings; every other key acts once.
         def bool runs=k==uin.KEY_UP || k==uin.KEY_DOWN || k==uin.KEY_LEFT || k==uin.KEY_RIGHT
         if typ==EVENT_KEY_PRESSED && (runs || int(data.get("action",1))!=2) { driving_state["rally_action"]=k driving_state["drive_pad"]=false }
         return true
      }
   }
   def is_f1 = k == _KEY_EDITOR
   def is_f3 = k == uin.KEY_F3
   _ui_set_update_stage("hotkey.menu.range")
   def bool belt=k>=uin.KEY_0 && k<=uin.KEY_6
   ;; Use wall time so slow motion and variable frame rates do not stretch a tap.
   ;; Shift is sprint: the wheel must open and close while running, and a
   ;; release always closes it whatever the modifiers.
   if k==uin.KEY_TAB && _practice() && active_scene.get("physics",{}).get("inspect",{}).get("open",false) { return true }
   if k==uin.KEY_TAB && _practice() && !_hotkey_f3_down && active_scene.get("play_view",false) &&
   (typ==EVENT_KEY_RELEASED || (int(data.get("mods",data.get("mod",0))) & (MOD_ALT | MOD_CONTROL))==0) {
      def physics=active_scene["physics"]
      if typ==EVENT_KEY_PRESSED && int(data.get("action",1))!=2 && !physics.get("wheel",{}).get("open",false) {
         physics["wheel"]={"open":true,"pressed":ticks(),"visible":false,"x":0.0,"y":0.0,"t":0.0}
         physics["wheel_release"]=true
         physics["trigger"]=false
         if physics.contains("drill") { physics["drill"]["buffer"]=0.0 }
         _block_mine_input(physics)
         _wheel_hold=[]
      } elif typ==EVENT_KEY_RELEASED && physics.get("wheel",{}).get("open",false) {
         physics["wheel_release"]=true
         physics["trigger"]=false
         _block_mine_input(physics)
         def int pick=game.wheel_pick(physics)
         if ticks()-int(physics["wheel"]["pressed"])<180000000 { physics["action"]="toggle_hands" }
         elif pick== -3 { physics["wings"]=!physics.get("wings",false) }
         elif pick>= -1 { physics["slot"]=pick physics["action"]="select" }
         physics["wheel"]={"open":false}
      }
      return true
   }
   if (k==uin.KEY_Z || k==uin.KEY_Y) && int(data.get("mods",data.get("mod",0)))==MOD_CONTROL && _practice() && active_scene.get("play_view",false) &&
   to_str(active_scene.get("procedural_spec",""))=="museum:quarry" {
      if typ==EVENT_KEY_PRESSED { _=options.land_command(k==uin.KEY_Z ? "w_undo" : "w_redo") }
      return true
   }
   if k==uin.KEY_T && _practice() && active_scene.get("play_view",false) &&
   (int(data.get("mods",data.get("mod",0))) & (MOD_ALT | MOD_CONTROL))==0 {
      ;; T inspects the active building palette or the held weapon.
      if typ==EVENT_KEY_PRESSED && int(data.get("action",1))!=2 {
         _inspect_toggle(active_scene["physics"])
      }
      return true
   }
   if k==uin.KEY_P && _practice() && active_scene["physics"].get("lab_scene",false) &&
   (int(data.get("mods",data.get("mod",0))) & (MOD_ALT | MOD_CONTROL))==0 {
      if typ==EVENT_KEY_PRESSED && int(data.get("action",1))!=2 {
         def drill=active_scene["physics"]["drill"]
         drill["notice"]=suite.toggle_probe() ? "Probe on" : "Probe off"
         drill["notice_time"]=1.6
      }
      return true
   }
   ;; Ctrl is crouch in play, so it must not block these: with it held a
   ;; crouched walker could not pick up, set down, reload or switch weapons.
   if (belt || k==uin.KEY_B || k==uin.KEY_F || k==uin.KEY_R || k==uin.KEY_G) && _practice() &&
   (int(data.get("mods",data.get("mod",0))) & MOD_ALT)==0 {
      if typ==EVENT_KEY_PRESSED && int(data.get("action",1))!=2 {
         def physics=active_scene["physics"]
         if belt { physics["slot"]=k-uin.KEY_1 physics["action"]="select" }
         elif k==uin.KEY_B { physics["action"]="fall" }
         elif k==uin.KEY_R { if !_mine_active(physics) && int(physics.get("drill",{}).get("mode",-1))!=10 { physics["action"]="reload" } }
         else { physics["winding"]=true }
         if ui_profile.env_truthy_cached("NY_UI_HOTKEY_TRACE") { print("[practice]",physics["action"]) }
      }
      ;; One key: a tap picks up what is near, or sets the weapon down;
      ;; holding it throws harder.
      if typ==EVENT_KEY_RELEASED && (k==uin.KEY_G || k==uin.KEY_F) && active_scene["physics"].get("winding",false) {
         active_scene["physics"]["winding"]=false
         active_scene["physics"]["action"]="use"
      }
      return true
   }
   ;; In the viewport F2 belongs to navigation. Keep file rename and
   ;; other focused editor commands untouched when the shell is open.
   if (k==uin.KEY_F2 || k==uin.KEY_F5) && !_gui_enabled_now() && !_term_open &&
   _ui_scene_visible() && !_scene_loading_input_guard_active() && !asset_preview.active() {
      def state=active_scene.get("physics",{})
      def walking=state.get("walk",false)
      def spec=active_scene.get("procedural_spec","")
      def dict spec_info=game.info(to_str(spec))
      if (k==uin.KEY_F2 || walking || active_scene.get("play_view",false)) && bool(spec_info.get("playable",false)) {
         if typ==EVENT_KEY_PRESSED && int(data.get("action",1))!=2 {
            _clear_camera_input_state()
            active_scene["play_view"]=true
            active_scene["practice"]=bool(spec_info.get("practice",false))
            def int view=int(state.get("shoulder",0))
            ;; F5 as in Minecraft, with the free camera as its last stop:
            ;; first person, behind, in front, free, then first person again.
            ;; F2 jumps straight in and out of the free camera.
            def bool to_free=walking && (k==uin.KEY_F2 || view==2)
            if to_free {
               ;; The free camera starts exactly where the view is, facing
               ;; the same way, so nothing jumps.
               if view==0 {
                  def f64 a=_h_yaw*0.017453292519943295,s=float(active_scene.get("fit_scale",1.0))
                  _commit_fit_camera_state(_cam_px-sin(a)*1.9*s,_cam_py+0.45*s,_cam_pz+cos(a)*1.9*s,_h_yaw,_h_pch,_cam_fov)
               } else {
                  _commit_fit_camera_state(_cam_px,_cam_py,_cam_pz,_look_yaw(),_look_pitch(),_cam_fov)
               }
               _physics_command("fly")
            } elif !walking { _physics_command("walk") }
            else { _physics_command(view==0 ? "follow" : "front") }
            _focus_look_suspended=false
            _cursor_lock_enabled=true
            _sync_cursor_state("player view")
         }
         return true
      }
   }
   if !uin.is_function_key(k) || k==uin.KEY_F2 {
      if typ == EVENT_KEY_PRESSED && int(data.get("action",1)) != 2 &&
      _hotkey_f3_down && uin.event_function_key(data)==0 {
         if _perf_hud_mode_hotkey(k) {
            _ui_begin_hotkey_text_suppress()
            return true
         }
      }
      return false
   }
   _ui_set_update_stage("hotkey.menu.release")
   if typ == EVENT_KEY_RELEASED {
      if is_f1 { _hotkey_f1_down = false }
      if is_f3 { _hotkey_f3_down = false }
      return viewer_keyboard.is_viewer_menu_hotkey(k)
   }
   _ui_set_update_stage("hotkey.menu.suppress")
   _ui_begin_hotkey_text_suppress()
   _ui_set_update_stage("hotkey.menu.action")
   def action = int(data.get("action", 1))
   if is_f1 {
      if action != 2 && !_hotkey_f1_down {
         _hotkey_f1_down = true
         _ui_set_update_stage("hotkey.menu.f1")
         _hotkey_toggle_editor()
         _suppress_mouse_deltas(_CURSOR_TRANSITION_SUPPRESS_NS)
      }
      return true
   }
   if action == 2 { return false }
   match k {
      uin.KEY_F3 -> {
         _hotkey_f3_down = true
         exec_cmd((int(data.get("mods",data.get("mod",0))) & MOD_SHIFT)!=0 ? "stats details" : "stats")
         true
      }
      uin.KEY_F5 -> {
         _hotkey_frame_dump()
         true
      }
      uin.KEY_F6 -> {
         if fast { return false }
         _gui_last_probe_text = ui_diag.probe_text()
         ui_diag.print_probe()
         terminal.log(_gui_last_probe_text)
         true
      }
      uin.KEY_F7 -> {
         if fast { return false }
         _gui_layout_dirty = true
         if ui_profile.env_truthy_cached("NY_UI_HOTKEY_TRACE") {
            terminal.log("GUI layout retile requested")
         }
         true
      }
      _ -> false
   }
}

fn _ui_set_update_stage(str stage) {
   _ui_update_stage = stage
}

fn _first_frame_trace_allowed() bool {
   total_frames == 0 && _first_frame_begin_fail_count < 4
}

fn _note_first_frame_render_result(bool rendered) {
   if rendered || total_frames > 0 {
      _first_frame_begin_fail_count = 0
      return
   }
   _first_frame_begin_fail_count += 1
   def limit = ui_profile.env_int_cached("NY_UI_BEGIN_FRAME_FAIL_LIMIT", 24, 1, 1000000)
   if _first_frame_begin_fail_count >= limit {
      if !_first_frame_begin_fail_reported {
         _first_frame_begin_fail_reported = true
         ui_profile.print_text("[ui:render] begin_frame failed before first frame count=" +
            to_str(_first_frame_begin_fail_count) +
            "; closing")
      }
      set_should_close(_app_win, true)
   }
   return
}

fn _startup_config_env() {
   gui.set_dense(true)
   _ui_apply_cli_options()
   _engine_startup_theme(_preferences)
   _ui_debug_enabled = (ui_profile.env_truthy_cached("NY_UI_DEBUG") || _startup_trace_enabled()) ? 1 : 0
   APP_STATS = ui_profile.env_toggle_cached("NY_UI_STATS", os()=="web" && game.autoplay() ? false : APP_STATS)
   ;; Captures compare pixels. Keep live numbers out of them.
   if !ui_profile.env_present_cached("NY_UI_STATS") &&
   (ui_profile.frame_hash_lock_enabled() || ui_profile.env_truthy_cached("NYTRIX_AUTO_DUMP") || ui_profile.headless_enabled()) {
      APP_STATS = false
   }
   if ui_profile.ui_bench_enabled() {
      APP_STATS = false
      _gui_visible = false
      _gui_show_editor = false
      _gui_show_gallery = false
      _gui_show_probe = false
      _gui_show_browser = false
      _gui_show_workspace = false
      _gui_show_graph = false
      _gui_show_inspector = false
      skybox_enabled = false
   }
   _batch_dump_parse_env()
   _gui_dump_suite_parse_env()
   _fps_log_enabled = ui_profile.env_truthy_cached("NY_UI_FPS_LOG") ? 1 : 0
   if ui_profile.headless_sim_enabled() && ui_profile.ui_bench_enabled() {
      _fps_log_enabled = 0
   }
   _auto_dump_enabled = ui_profile.env_truthy_cached("NYTRIX_AUTO_DUMP") ? 1 : 0
   _auto_dump_exit_mode = ui_profile.env_truthy_cached("NYTRIX_AUTO_DUMP_EXIT") ? 1 : 0
   _auto_dump_immediate_mode = ui_profile.env_truthy_cached("NYTRIX_AUTO_DUMP_IMMEDIATE") ? 1 : 0
   if _cli_dump_requested {
      _auto_dump_enabled = 1
      if !ui_profile.frame_hash_lock_enabled() {
         _auto_dump_immediate_mode = 1
      }
      _auto_dump_exit_mode = 1
   }
}

fn _startup_config_auto_dump() {
   def _dump_delay_env = ui_profile.env_trim_cached("NYTRIX_AUTO_DUMP_DELAY_FRAMES")
   def _dump_elapsed_env = ui_profile.env_trim_cached("NYTRIX_AUTO_DUMP_MIN_ELAPSED_SEC")
   def _dump_path_env = ui_profile.env_trim_cached("NYTRIX_AUTO_DUMP_PATH")
   if _dump_path_env.len > 0 {
      _auto_dump_path = _dump_path_env
   }
   if _auto_dump_immediate_mode == 1 {
      _auto_dump_delay_frames = 4
   }
   else { _auto_dump_delay_frames = 0 }
   if _dump_delay_env.len > 0 {
      def _dump_delay_n = int(str.atof(_dump_delay_env))
      if _dump_delay_n >= 0 {
         _auto_dump_delay_frames = _dump_delay_n
      }
   }
   if _cli_dump_delay_frames >= 0 {
      _auto_dump_delay_frames = _cli_dump_delay_frames
   }
   _auto_dump_min_elapsed_sec = 0.0
   if _dump_elapsed_env.len > 0 {
      def _dump_elapsed_v = float(str.atof(_dump_elapsed_env))
      if _dump_elapsed_v > 0.0 {
         _auto_dump_min_elapsed_sec = _dump_elapsed_v
      }
   }
   _auto_dump_frame_counter = 0
   if _auto_dump_enabled == 1 {
      ui_profile.print_line(
         "ui:dump:init",
         "delay_frames=" + to_str(_auto_dump_delay_frames) +
         " min_elapsed=" + to_str(_auto_dump_min_elapsed_sec) +
         " immediate=" + to_str(_auto_dump_immediate_mode) +
         " path=" + _auto_dump_path
      )
   }
}

fn _startup_editor_default_enabled() bool {
   ;; The hosted walk requested a closed shell before loading the scene.
   if _start_walk && !ui_profile.env_present_cached("NY_UI_START_EDITOR") { return false }
   if !_chrome_visible() || _batch_dump_enabled() || ui_profile.ui_bench_enabled() { return false }
   ;; Explicit switches retain their original meaning. An ordinary native
   ;; launch with no scene now opens the real F1 workspace by default.
   if ui_profile.env_present_cached("NY_UI_START_EDITOR") {
      return ui_profile.env_toggle_cached("NY_UI_START_EDITOR",false)
   }
   if ui_profile.headless_enabled() || ui_profile.nosurface_enabled() || ui_profile.replay_enabled() ||
   _proof_dump_active() || _gui_dump_suite_active || _gui_probe_mode_enabled() ||
   ui_profile.frame_hash_lock_enabled() || _auto_dump_enabled==1 || _cli_dump_requested ||
   ui_dump.gui_auto_dump_path(_cli_gui_auto_dump).len>0 || _timeout_ns>0 ||
   _startup_post_has_timeout() || ui_profile.env_present_cached("NY_UI_CMD") ||
   _gui_enabled_now() || _term_open { return false }
   def startup=viewer_cli.startup_plan(viewer_cli.argv_list(),STARTUP_ONE_ARG_CMDS)
   startup.get("actions",[]).len==0
}

fn _startup_open_editor_default() bool {
   if !_startup_editor_default_enabled() || (_gui_visible && _gui_show_editor) {
      return false
   }
   if show_scene || is_dict(active_scene) || _loaded_scene_name.len > 0 {
      return false
   }
   _gui_editor_tab = 0
   _gui_open_default_editor()
   _invalidate_chrome_frame(2)
   if !ui_profile.headless_enabled() {
      show_centered_cursor(_app_win)
   }
   true
}

fn _startup_init_window_runtime() {
   _dbg_ui("[ui] startup: begin")
   mut stage_t0 = ticks()
   if !_hosted { _setup_window() }
   _startup_trace("window", stage_t0)
   if _chrome_visible() && (!ui_profile.headless_enabled() || ui_profile.headless_gui_enabled() || _gui_enabled_now() || _term_open || APP_STATS) {
      _dbg_ui("[ui] startup: init fonts")
      stage_t0 = ticks()
      _init_fonts()
      _startup_trace("fonts", stage_t0)
      stage_t0 = ticks()
      terminal.init(res_font,gui.theme_color_u32("bg_canvas",0.9),gui.theme_color_u32("text"))
      _engine_theme_terminal()
      _startup_trace("terminal_init", stage_t0)
   } else {
      res_font = 0
      res_font_ui = 0
      res_font_title = 0
      res_font_small = 0
   }
   _term_open = terminal.is_open()
   _dbg_ui("[ui] startup: warm mesh helpers")
   stage_t0 = ticks()
   _warm_mesh_helpers()
   _startup_trace("warm_mesh_helpers", stage_t0)
   _dbg_ui("[ui] startup: setup camera")
   stage_t0 = ticks()
   _setup_camera()
   _startup_trace("camera", stage_t0)
   stage_t0 = ticks()
   _warm_gui_text_renderer()
   _startup_trace("text_renderer", stage_t0)
   stage_t0 = ticks()
   def _discard_icon_warm = _warm_gui_editor_resources()
   _startup_trace("editor_resources", stage_t0)
}

fn _warm_gui_text_renderer() bool {
   if !_chrome_visible() || !_app_win || !ui_profile.env_toggle_cached("NY_UI_WARM_TEXT_RENDERER", false) {
      return false
   }
   if !gfx.begin_frame() {
      return false
   }
   gfx.set_ortho_2d(0, _win_w, _win_h, 0)
   _render_reset_overlay_state()
   gfx.set_unlit(true)
   gfx.set_model_matrix(M_UI_OVERLAY)
   gui.warm_text_pipeline(res_font_ui, res_font_title, res_font_small)
   _workspace_boot_overlay()
   def ok = gfx.end_frame()
   poll_events()
   ok
}

fn _warm_gui_editor_resources() bool {
   if !_chrome_visible() || !_gui_enabled_now() || !ui_profile.env_toggle_cached("NY_UI_WARM_EDITOR_RESOURCES", true) {
      return false
   }
   viewer_icons.warm_sprites(commands.sprites,viewer_icons.sprite_pixels(18.0,_gui_scale)) >= 0
}

fn _startup_init_timers_and_skybox() {
   start_t = ticks()
   last_upd_t = start_t
   last_fps_t = start_t
   _set_timeout()
   if _startup_trace_enabled() {
      terminal.log("[startup] terminal ready")
   }
   skybox_enabled = ui_profile.visible_skybox_default()
   _atmosphere=_supports_atmosphere() && !skybox_enabled && !ui_profile.world_env_disabled() &&
   !ui_profile.env_present_cached("NY_UI_VISIBLE_SKYBOX") && !ui_profile.env_present_cached("NY_UI_SHOW_SKYBOX") &&
   ui_profile.env_toggle_cached("NY_UI_VOLUMETRIC_SKY",true)
   skybox_tex_id = -1
   if skybox_enabled && ui_profile.startup_skybox_enabled() && !_batch_dump_enabled() {
      def sky_t0 = ticks()
      if ui_assets.skybox_source_arg("").len > 0 {
         _load_skybox(true)
      } else {
         _load_fast_generated_skybox(true)
      }
      _startup_skybox_pending = false
      if _startup_trace_enabled() {
         terminal.log("[startup] skybox=" + to_str(ui_profile.elapsed_ms(sky_t0)) + "ms")
      }
   } else {
      _startup_skybox_pending = false
   }
   ;; Use a small generated probe for indirect lighting. The atmosphere
   ;; supplies the visible environment without decoding a panoramic EXR.
   if _atmosphere && !ui_profile.world_env_disabled() && !_batch_dump_enabled() {
      _=load_atmosphere_probe()
   } else { _start_sky_prefetch() }
   if ui_profile.trace_enabled() {
      print_to_stdout = true
      def _discard_10 = ui_profile.print_text("[profile] NY_UI_PROFILE_TRACE=1 every=" + to_str(ui_profile.frame_print_every()) + " frames")
      if ui_profile.profile_dump_enabled(ui_profile.trace_enabled()) {
         def _discard_11 = ui_profile.print_text("[profile] ui_jsonl=" + ui_profile.profile_dump_file())
      }
   }
}

fn _startup_post_has_timeout() bool {
   for line in str.split(ui_profile.env_trim_cached("NY_UI_POST_LOAD_CMD"),";") {
      if str.lower(to_str(str.split_words(str.strip(to_str(line))).get(0,"")))=="timeout" { return true }
   }
   for line in _cli_post_load_cmds {
      if str.lower(to_str(str.split_words(str.strip(to_str(line))).get(0,"")))=="timeout" { return true }
   }
   false
}

fn _startup_exec_commands_and_scene() {
   _dbg_ui("[ui] startup: exec startup cmds")
   mut stage_t0 = ticks()
   _startup_exec_env_cmds()
   _startup_trace("env_cmds", stage_t0)
   stage_t0 = ticks()
   _startup_exec_cli_cmds()
   _startup_trace("cli_cmds", stage_t0)
   ;; Use the hosted game's entry path in scripted play as well. A
   ;; subsequent autofit would immediately replace the player's camera.
   _start_walk=common.env_truthy("NY_PLAY") && game.is_scene(_loaded_scene_name) && !_batch_dump_enabled()
   if !_start_walk && _cli_scene_requested && _cli_post_load_cmds.len == 0 && !ui_profile.env_present_cached("NY_UI_POST_LOAD_CMD") {
      _cli_post_load_cmds = _cli_post_load_cmds.append("autofit")
      _cli_post_load_cmds = _cli_post_load_cmds.append("lookat")
   }
   mut boot_scene_env = ui_profile.env_trim_cached("NY_UI_BOOT_SCENE")
   if boot_scene_env.len == 0 {
      boot_scene_env = ui_profile.env_trim_cached("NYTRIX_DEFAULT_SCENE")
   }
   if !show_scene && boot_scene_env.len > 0 {
      _loaded_scene_name = boot_scene_env
      _gui_model_selected_name = _loaded_scene_name
      show_scene = _loaded_scene_name.len > 0
      _clear_anim_state()
      if show_scene {
         if ui_profile.replay_enabled() {
            print("NYTRIX_ENGINE_ACTION type=load asset=" + _loaded_scene_name)
         }
         def _discard_12 = _dbg_ui("[ui] startup env load: " + _loaded_scene_name)
      }
   }
   def startup_argv = viewer_cli.argv_list()
   if !show_scene && startup_argv.len > 2 && eq(str.lower(to_str(startup_argv.get(1, ""))), "load") {
      _loaded_scene_name = str.strip(to_str(startup_argv.get(2, "")))
      _gui_model_selected_name = _loaded_scene_name
      show_scene = _loaded_scene_name.len > 0
      _clear_anim_state()
      _cli_scene_requested = true
      _cli_scripted_scene_load = true
      def _discard_13 = _dbg_ui("[ui] startup argv load: " + _loaded_scene_name)
   }
   if !ui_profile.headless_enabled() && ui_profile.env_truthy_cached("NY_UI_STARTUP_SLEEP") {
      msleep(20)
   }
   ;; Default only at entry. Explicit scene requests and deliberate empty
   ;; scripted/probe sessions retain precedence; unloading never regenerates.
   if !show_scene && !is_dict(active_scene) && !_batch_dump_enabled() &&
   !process_args.flag("--empty") && !ui_profile.replay_enabled() &&
   !ui_profile.headless_enabled() && !ui_profile.nosurface_enabled() &&
   !_gui_probe_mode_enabled() && !_gui_dump_suite_active {
      _loaded_scene_name=game.startup()
      _gui_model_selected_name=_loaded_scene_name
      show_scene=_loaded_scene_name!=""
   }
   ;; Resolve explicit play after the fallback scene name is known.
   if (common.env_truthy("NY_PLAY") || (game.autoplay() && !_cli_scene_requested && !process_args.flag("--empty"))) && game.is_scene(_loaded_scene_name) && !_batch_dump_enabled() { _start_walk=true }
   if _batch_dump_enabled() {
      stage_t0 = ticks()
      if !_batch_dump_begin_current() {
         def _discard_14 = _batch_dump_advance_or_exit()
      }
      _startup_trace("batch_scene_load", stage_t0)
   }
   elif show_scene && !is_dict(active_scene) {
      stage_t0 = ticks()
      def startup_scene_name = _loaded_scene_name
      _startup_post_load_pending = true
      def show_startup_loading = !ui_profile.fast_nosurface_bench_enabled(_timeout_ns, _auto_dump_enabled, _batch_dump_enabled()) && !ui_profile.sim_nosurface_bench_enabled(_timeout_ns, _auto_dump_enabled, _batch_dump_enabled())
      ;; Native interactive startup enters the normal frame loop while CPU
      ;; preparation runs. Timed scripts, proofs, headless and procedural
      ;; loads keep their deterministic synchronous startup path.
      def async_startup=show_startup_loading && !ui_profile.headless_enabled() &&
      !ui_profile.nosurface_enabled() && !ui_profile.replay_enabled() &&
      !ui_profile.ui_bench_enabled() && !_proof_dump_active() &&
      !_gui_dump_suite_active && !_gui_probe_mode_enabled() && !ui_profile.frame_hash_lock_enabled() &&
      ui_dump.gui_auto_dump_path(_cli_gui_auto_dump).len==0 && _auto_dump_enabled!=1 && !_cli_dump_requested &&
      _timeout_ns<=0 && !_startup_post_has_timeout() && !procedural_foliage.is_foliage(startup_scene_name) &&
      !procedural_terrain.is_terrain(startup_scene_name) && !game.is_scene(startup_scene_name)
      def loaded=async_startup ? _load_scene_runtime_async(startup_scene_name,true) :
      _load_scene_runtime_sync(startup_scene_name,true,show_startup_loading)
      if loaded {
         _startup_post_load_pending = false
         _startup_exec_post_load_cmds()
         def scene_stage = show_startup_loading ? "scene_load_sync_startup" : "scene_load_sync_bench"
         def scene_ms = _startup_trace(scene_stage, stage_t0)
         if _startup_trace_enabled() {
            terminal.log(_loaded_scene_name + " loaded in " + to_str(scene_ms) + "ms")
         }
      }
      elif _scene_load_async_active() {
         _startup_trace("scene_prepare_async_startup",stage_t0)
      }
      else {
         _startup_post_load_pending = false
         show_scene=false
         if _startup_trace_enabled() {
            terminal.log("Scene load failed(non-fatal)")
         }
      }
   }
}

fn _startup_finalize_gui_assets(startup_t0) {
   if !_gui_dump_suite_begin() {
      _gui_apply_probe_preset()
      _apply_selection_overlay_probe_env()
      _startup_open_editor_default()
   }
   mut stage_t0 = 0
   if _chrome_visible() {
      _dbg_ui("[ui] startup: build axes")
      stage_t0 = ticks()
      def axes_res = mesh_build_axes(18.0, 0.08)
      def axes_ptr = axes_res.get("ptr", 0)
      def int axes_cnt = int(axes_res.get("cnt", 0))
      mut axes_opts = dict(4)
      axes_opts["no_cull"] = true
      axes_opts["unlit"] = true
      axes_opts["vc_mode"] = 1
      axes_opts["storage"] = "cpu"
      if axes_ptr && axes_cnt > 0 {
         _axes_mesh = mesh_create_cpu(axes_ptr, axes_cnt, false, axes_opts)
      }
      _startup_trace("axes", stage_t0)
   }
   _dbg_ui("[ui] startup: finalize")
   stage_t0 = ticks()
   viewer_overlay.init()
   if _chrome_visible() && ui_profile.crosshair_enabled() {
      def _cross_pair = ui_runtime.build_crosshair_mesh()
      _crosshair_buf, _crosshair_mesh = _cross_pair.get(0, 0), _cross_pair.get(1, 0)
   }
   _intended_cursor_mode = _desired_cursor_mode()
   _proj_dirty = true
   set_clear_color(APP_BG)
   _sync_cursor_state("startup")
   _startup_trace("finalize", stage_t0)
   _startup_trace("total", startup_t0)
}

fn startup(any app=0) {
   "Prepare the demo UI runtime before the frame loop starts."
   if is_dict(app) { _preferences = app.get("config", {}) }
   def startup_t0 = ticks()
   memguard.arm()
   gfx.set_collect_growth(min(512,max(128,memguard.limit_mb()/3)))
   def drawer=int(clamp(_preferences.get("drawer",0),0,2))
   _drawer=drawer==1 ? 1 : 0
   _orbit_gain = clamp(float(_preferences.get("orbit",0.24)),0.03,0.8)
   _pan_gain = clamp(float(_preferences.get("pan",1.0)),0.1,3.0)
   _startup_config_env()
   if drawer==2 && !ui_profile.ui_bench_enabled() { APP_STATS=true }
   _startup_config_auto_dump()
   _startup_init_window_runtime()
   _startup_init_timers_and_skybox()
   _startup_exec_commands_and_scene()
   _startup_finalize_gui_assets(startup_t0)
}

fn _batch_dump_update_anim_fast(dt) {
   def int t0 = _pt_collecting ? ticks() : 0
   _batch_dump_update_anim_impl(dt)
   if _pt_collecting { _pt_record(_PT_ANIM, ticks() - t0) }
}

fn _batch_dump_update_anim_impl(dt) {
   if _visibility_locked() { return nil }
   if _anim_enabled && is_dict(active_scene) && _anim_count > 0 && is_dict(_anim_gltf_data) {
      ;; Do not skip here.  Animation application already has an anim_last_time
      ;; fast-exit, and some raw/headless loops keep the old guard key stable.
      ;; Skipping at this layer was the real source of keyframe-only motion.
      _anim_update_frame_guard += 1
      def f64 anim_speed = abs(float(_anim_speed))
      if anim_speed <= 0.000001 && bool(active_scene.get("anim_time_override", false)) {
         active_scene["anim_playing"] = false
         return
      }
      mut frame_dt = _anim_runtime_dt(dt)
      if _anim_duration <= 0.0001 {
         _anim_duration = float(active_scene.get("anim_duration", 0.0))
      }
      _anim_time += frame_dt * _anim_speed
      if _anim_duration > 0.0001 {
         while _anim_time >= _anim_duration { _anim_time -= _anim_duration }
         while _anim_time < 0.0 { _anim_time += _anim_duration }
      }
      active_scene["anim_time"] = _anim_time
      active_scene["anim_idx"] = _anim_idx
      active_scene["anim_duration"] = _anim_duration
      active_scene["anim_time_override"] = true
      active_scene["anim_playing"] = true
      active_scene["static_pose_gpu_ready"] = false
      active_scene["parts_model_baked"] = false
      active_scene["gpu_model_baked"] = false
      active_scene = scene_engine.apply_gltf_animation(active_scene, _anim_idx, _anim_time)
      scene_engine.scene_fast_reset(active_scene)
      _static_world_color_reuse_reset()
      def _discard_anim_redraw = _static_world_redraw(1)
   } elif !is_dict(active_scene) || _anim_count <= 0 || !is_dict(_anim_gltf_data) {
      _anim_enabled = false
      if is_dict(active_scene) && bool(active_scene.get("anim_playing", false)) { active_scene["anim_playing"] = false }
   } elif is_dict(active_scene) && bool(active_scene.get("anim_playing", false)) {
      active_scene["anim_playing"] = false
   }
   nil
}

fn _handle_window_resize_event(data, layout_dirty=false, reset_cross=false, recenter_locked=false) {
   def extent = uin.resize_event_extent(id(_app_win), data, _win_w, _win_h)
   _win_w = float(extent.get(0, _win_w))
   _win_h = float(extent.get(1, _win_h))
   _proj_dirty = true
   _static_world_redraw(3)
   if layout_dirty {
      _gui_layout_dirty = true
      _gui_layout_warm_frames = 3
   }
   if reset_cross {
      _cross_cx_last, _cross_cy_last = -9e9, -9e9
   }
   set_win_size(int(_win_w), int(_win_h))
   if recenter_locked && !ui_profile.headless_enabled() && !_term_open && !_scene_loading_input_guard_active() && _intended_cursor_mode == CURSOR_DISABLED {
      center_cursor(_app_win)
   }
}

fn _app_next_event() {
   "Reads the next input event, allowing the window layer to poll native fallback paths."
   check_event(_app_win)
}

fn _batch_dump_update_fast(dt) {
   mut e = _app_next_event()
   while e != 0 {
      def typ = event_type(e)
      def data = event_data(e)
      if typ == EVENT_WINDOW_RESIZED {
         _handle_window_resize_event(data)
      }
      if quit(e) {
         set_should_close(_app_win, true)
      }
      e = _app_next_event()
   }
   gui.set_enabled(false)
   _mouse_dx_acc, _mouse_dy_acc = 0.0, 0.0
   _last_evt_ms = 0.0
   _last_gui_prep_ms = 0.0
   _ui_update_projection_fast()
   _batch_dump_update_anim_fast(dt)
   _last_sim_ms = 0.0
}

fn _app_simulate_camera_frame(dt, bool prep_gui, bool gui_nav_blocking) {
   if !_loop_fast_updates { _ = _app_poll_f1_hotkey() }
   def _discard_zoom = _app_ease_camera_zoom(float(dt))
   if _scene_loading_input_guard_active() {
      _release_scene_loading_input("scene load camera block")
      return
   }
   def live_win = get_win(_app_win)
   mut live_keys = _app_empty_keys_state
   if !is_dict(live_keys) { live_keys = dict(4) _app_empty_keys_state = live_keys }
   mut live_mods = 0
   if is_dict(live_win) {
      def raw_keys = live_win.get("key_states", 0)
      if is_dict(raw_keys) {
         live_keys = raw_keys
         ;; A tap that began and ended inside one slow frame still counts.
         def tapped=live_win.get("pressed_keys",0)
         if is_dict(tapped) && tapped.len>0 {
            mut bool own=false
            for k in dict_keys(tapped) {
               if tapped.get(k,false) && !live_keys.get(k,false) {
                  if !own { live_keys=clone(raw_keys) own=true }
                  live_keys[k]=true
               }
            }
         }
      }
      live_mods = int(live_win.get("modifiers", 0))
   }
   if _debug_mute>0 {
      if live_keys.get(_debug_mute,false) { live_keys=clone(live_keys) live_keys[_debug_mute]=false }
      else { _debug_mute=0 }
   }
   def bool practice_scene=is_dict(active_scene) && active_scene.get("practice",false)
   if practice_scene && !_pause_opts_loaded { _pause_load_once() }
   if practice_scene { _ask_world() }
   ;; Rebound play keys: the game reads each action's own key from a view
   ;; of the key states, and ignores the raw move flags and modifier bits.
   def bool bound_keys = bindings.is_bound() && _practice()
   ;; The browser supplies held keys by polling, outside the desktop event map.
   if comptime { os()=="web" } {
      for action in [uin.KEY_W,uin.KEY_A,uin.KEY_S,uin.KEY_D,uin.KEY_SPACE,uin.KEY_LEFT_CONTROL,uin.KEY_LEFT_SHIFT] {
         def int physical=bound_keys ? bindings.physical(action) : int(action)
         live_keys[physical]=key_down(_app_win,physical)
      }
   }
   if bound_keys { live_keys = bindings.key_view(live_keys) }
   def skip_look = skip_mouse_frames > 0
   if skip_look { skip_mouse_frames -= 1 }
   mut dx, dy = _mouse_dx_acc, _mouse_dy_acc
   _mouse_dx_acc, _mouse_dy_acc = 0.0, 0.0
   def dragging_scene = _scene_drag_active || _middle_mouse_active || (_mesh_active() && mesh_tool.dragging(mesh_tool.session(active_scene)))
   if dragging_scene {
      dx = 0.0
      dy = 0.0
   }
   mut overlay_mouse = false
   if prep_gui && _scene_selected && _scene_selection_rect {
      def cur = _cursor_xy_view()
      overlay_mouse = _selection_overlay_hit_test(float(cur.get(0, 0.0)), float(cur.get(1, 0.0)))
   }
   def editor_nav = _rmb_look_active && !_term_open
   def focus_mouse_look = _focused_scene_look_active()
   def nav_keys = !_overlay_open() && !dragging_scene && _camera_keyboard_nav_allowed(prep_gui, gui_nav_blocking)
   if (prep_gui || dragging_scene) && !nav_keys && _ui_move_input_active() {
      _clear_camera_input_state()
   }
   def gui_mouse = dragging_scene || (!editor_nav && (prep_gui || overlay_mouse))
   ;; W is the gizmo-move hotkey while a scene is selected in the editor, but
   ;; RMB/focused look flies the camera, so WASD and Space move it then.
   def physics = is_dict(active_scene) ? active_scene.get("physics",0) : 0
   def walking = is_dict(physics) && bool(physics.get("walk",false))
   if !walking || !nav_keys || prep_gui || _term_open ||
   !(is_dict(active_scene) && active_scene.get("play_view",false)) ||
   !(_cursor_lock_enabled || _focused_scene_look_active()) { _block_mine_input(physics) }
   def flying = walking || editor_nav || focus_mouse_look
   def right_fly = !walking && editor_nav && _look_button==_MOUSE_RIGHT
   def key_w = nav_keys && (flying || !(_scene_selected && _scene_editor_tools_enabled())) && ((!bound_keys && _move_w) || live_keys.get(uin.KEY_W, false))
   def key_s = nav_keys && ((!bound_keys && _move_s) || live_keys.get(uin.KEY_S, false))
   def key_a = nav_keys && ((!bound_keys && _move_a) || live_keys.get(uin.KEY_A, false))
   def key_d = nav_keys && ((!bound_keys && _move_d) || live_keys.get(uin.KEY_D, false))
   def key_space = nav_keys && (flying || !_scene_editor_tools_enabled()) && ((!bound_keys && _move_space) || live_keys.get(uin.KEY_SPACE, false) ||
      (right_fly && (_move_e || live_keys.get(uin.KEY_E,false))))
   def key_ctrl = nav_keys && bound_keys ? bool(live_keys.get(uin.KEY_LEFT_CONTROL, false)) : nav_keys && (_move_ctrl || ((live_mods & MOD_CONTROL) != 0) ||
      live_keys.get(uin.KEY_CTRL, false) || live_keys.get(uin.KEY_LEFT_CONTROL, false) || live_keys.get(uin.KEY_RIGHT_CONTROL, false) ||
      (right_fly && (_move_q || live_keys.get(uin.KEY_Q,false))))
   def key_shift = nav_keys && bound_keys ? bool(live_keys.get(uin.KEY_LEFT_SHIFT, false)) : nav_keys && (_move_shift || ((live_mods & MOD_SHIFT) != 0) ||
      live_keys.get(uin.KEY_SHIFT, false) || live_keys.get(uin.KEY_LEFT_SHIFT, false) || live_keys.get(uin.KEY_RIGHT_SHIFT, false))
   def live_nav = _camera_interactive_enabled() && (flying || (_cursor_lock_enabled && !prep_gui))
   def sim_dt = _camera_sim_dt(dt,live_nav || walking)
   if !walking && is_dict(physics) && physics.get("ghost",false) { _drift(physics,sim_dt) }
   ;; With no accepted look, movement, inertia or walking gravity, the
   ;; camera integrator is exactly an identity. Preserve its RMB smoothing
   ;; reset and update the dt smoother above even when stationary.
   if _loop_fast_updates && !walking && !key_w && !key_s && !key_a && !key_d && !key_space && !key_ctrl &&
   (gui_mouse || skip_look || (abs(dx)<=0.0001 && abs(dy)<=0.0001 &&
         (!live_nav || (abs(_rmb_dx_smooth)<=0.0001 && abs(_rmb_dy_smooth)<=0.0001)))) &&
   _vx==0.0 && _vy==0.0 && _vz==0.0 && _spdx==0.0 && _spdy==0.0 && _spd_z==0.0 {
      if _rmb_look_active { _rmb_dx_smooth=0.0 _rmb_dy_smooth=0.0 }
      return
   }
   if _loop_measure { _loop_camera_solves+=1 }
   mut dict sim_state = is_dict(_app_sim_state_scratch) ? _app_sim_state_scratch : dict(40)
   if !is_dict(_app_sim_state_scratch) { _app_sim_state_scratch = sim_state }
   sim_state["dt"] = sim_dt
   ;; Raw construction controls remain observable while a modal owns play,
   ;; so neither an edit nor a shot can leak across the input handoff.
   sim_state["mine_controls"]=false
   sim_state["mine_sampled"]=false
   sim_state["mine_pick"]=_pick_pending || mouse_down(_app_win,_MOUSE_MIDDLE)
   _pick_pending=false
   sim_state["mine_primary"]=mouse_down(_app_win,_MOUSE_LEFT)
   sim_state["mine_secondary"]=mouse_down(_app_win,_MOUSE_RIGHT)
   sim_state["mine_reset"]=bool(live_keys.get(uin.KEY_R,false))
   sim_state["mine_cycle"]=false
   sim_state["mine_cycle_held"]=bool(live_keys.get(uin.KEY_T,false))
   sim_state["mine_reset_allowed"]=(live_mods & MOD_ALT)==0
   sim_state["mine_cycle_allowed"]=(live_mods & (MOD_ALT | MOD_CONTROL))==0
   if live_nav { sim_state["editor_navigation"]=true }
   else { sim_state["editor_navigation"]=false }
   sim_state["move_response"]=float(ui_profile.env_int_cached("NY_UI_CAMERA_MOVE_RESPONSE",0,0,1000))
   sim_state["brake_response"]=float(ui_profile.env_int_cached("NY_UI_CAMERA_BRAKE_RESPONSE",0,0,1000))
   sim_state["dx"] = dx
   sim_state["dy"] = dy
   sim_state["skip_look"] = skip_look
   sim_state["prep_gui"] = prep_gui
   sim_state["gui_mouse"] = gui_mouse
   sim_state["rmb_look_active"] = _rmb_look_active
   sim_state["cursor_lock"] = _cursor_lock_enabled
   sim_state["focus_mouse_look"] = focus_mouse_look
   ;; The presentation lens is independent of the controller. Never feed
   ;; the previous reverse shot back into player steering on the next tick.
   def bool separate_look=_lift_start>0 && _take_dir!="" && _lift_look.len==2
   sim_state["yaw"] = separate_look ? float(_lift_look[0]) : _h_yaw
   sim_state["pitch"] = separate_look ? float(_lift_look[1]) : _h_pch
   sim_state["target_yaw"] = _target_yaw
   sim_state["target_pitch"] = _target_pch
   def f64 look_gain=practice_scene && active_scene.get("play_view",false) ? _play_sensitivity(_sens) : _sens
   sim_state["sens"] = look_gain
   ;; Play only: the options' vertical sensitivity and inverted mouse Y.
   if practice_scene && active_scene.get("play_view",false) { sim_state["dy"]=dy*tuning.mouse_y*(tuning.mouse_invert ? -1.0 : 1.0) }
   sim_state["rmb_sens_mul"] = _rmb_look_sens_mul
   ;; In flight the mouse carries the nose over the top; on foot it stops.
   def bool flying=practice_scene && active_scene.get("play_view",false) && active_scene["physics"].get("player",{}).get("gliding",false)
   sim_state["pitch_min"] = flying ? -270.0 : _p_min
   sim_state["pitch_max"] = flying ? 270.0 : _p_max
   sim_state["rmb_dx_smooth"] = _rmb_dx_smooth
   sim_state["rmb_dy_smooth"] = _rmb_dy_smooth
   sim_state["look_smooth_alpha"] = float(ui_profile.env_int_cached("NY_UI_MOUSE_LOOK_SMOOTH_PCT", 100, 0, 100)) / 100.0
   sim_state["key_w"] = key_w
   sim_state["key_s"] = key_s
   sim_state["key_a"] = key_a
   sim_state["key_d"] = key_d
   sim_state["key_space"] = key_space
   sim_state["key_ctrl"] = key_ctrl
   sim_state["key_shift"] = key_shift
   sim_state["spdx"] = _spdx
   sim_state["spdy"] = _spdy
   sim_state["spdz"] = _spd_z
   sim_state["vx"] = _vx
   sim_state["vy"] = _vy
   sim_state["vz"] = _vz
   sim_state["speed"] = _spd
   sim_state["speed_mul"] = _spdmul
   sim_state["damp"] = _damp
   sim_state["drag"] = _drag
   sim_state["cam_x"] = _cam_px
   sim_state["cam_y"] = _cam_py
   sim_state["cam_z"] = _cam_pz
   if !walking && is_dict(active_scene) && active_scene.get("play_view",false) {
      sim_state["sens"]=look_gain*0.68
      sim_state["speed_mul"]=2.4
      sim_state["speed"]=2.4*float(active_scene.get("fit_scale",1.0))*_drag
   }
   if !walking && _gui_show_editor && !_term_open && !_overlay_open() && !_cursor_lock_enabled {
      _inspector_pad()
   }
   if walking {
      ;; The controller owns displacement. Keep the low latency mouse path.
      sim_state["speed"]=0.0
      mut f64 lean=0.0
      if nav_keys && ((!bound_keys && _move_e) || live_keys.get(uin.KEY_E,false)) { lean+=1.0 }
      if nav_keys && ((!bound_keys && _move_q) || live_keys.get(uin.KEY_Q,false)) { lean-=1.0 }
      sim_state["lean"]=lean
      ;; The pause menu reads the pad too, so poll it while that is open.
      ;; Use at a keypad door (training sets the request) opens its keypad.
      def drill=is_dict(physics) ? physics.get("drill",{}) : {}
      if is_dict(drill) && drill.get("keypad_request",false) {
         drill["keypad_request"]=false
         if !_overlay_open() { keypad.open() _invalidate_chrome_frame(2) }
      }
      def bool pad=gamepad.poll((nav_keys || _overlay_open()) && !prep_gui && !_term_open,_pad_fake(live_keys))
      if pad {
         ;; The fake pad's stick is WASD: do not also walk on those keys.
         if _pad_fake_on==1 { for k in ["key_w","key_a","key_s","key_d"] { sim_state[k]=false } }
         sim_state["mine_primary"]=bool(sim_state["mine_primary"]) || gamepad.trigger(1)>0.35
         sim_state["mine_secondary"]=bool(sim_state["mine_secondary"]) || gamepad.trigger(0)>0.35
         sim_state["mine_reset"]=bool(sim_state["mine_reset"]) || gamepad.down(gamepad.Y)
         sim_state["mine_cycle_held"]=bool(sim_state["mine_cycle_held"]) || gamepad.down(gamepad.BACK)
      }
      def move=gamepad.stick(0)
      ;; Read both steering directions before free-camera integration.
      ;; Remapped keys stay authoritative, arrows double as driving controls
      ;; while the tuning overlay is closed.
      if physics.get("driving",false) {
         def bool arrows=nav_keys && !physics.get("rally_debug",false) && !physics.get("garage",false)
         mut f64 demand=0.0
         if key_d || (nav_keys && !bound_keys && key_down(_app_win,uin.KEY_D)) || (arrows && key_down(_app_win,uin.KEY_RIGHT)) { demand+=1.0 }
         if key_a || (nav_keys && !bound_keys && key_down(_app_win,uin.KEY_A)) || (arrows && key_down(_app_win,uin.KEY_LEFT)) { demand-=1.0 }
         ;; Apply stick shaping once in drivepad. A held key wins over drift.
         sim_state["drive_steer"]=demand
         if arrows && key_down(_app_win,uin.KEY_UP) { sim_state["key_w"]=true }
         if arrows && key_down(_app_win,uin.KEY_DOWN) { sim_state["key_s"]=true }
      }
      sim_state["drive_gas"]=pad && nav_keys ? gamepad.trigger(1) : 0.0
      sim_state["drive_brake"]=pad && nav_keys ? gamepad.trigger(0) : 0.0
      sim_state["move_x"]=pad ? float(move[0]) : 0.0
      sim_state["move_y"]=pad ? -float(move[1]) : 0.0
      sim_state["dash"]=false
      if pad && gamepad.down(gamepad.A) && !(is_dict(physics) && physics.get("inspect",{}).get("open",false)) { sim_state["key_space"]=true }
      sim_state["key_z"]=nav_keys && live_keys.get(uin.KEY_Z,false)
      sim_state["key_j"]=nav_keys && live_keys.get(uin.KEY_J,false)
      sim_state["key_u"]=nav_keys && live_keys.get(uin.KEY_U,false)
      sim_state["key_v"]=nav_keys && live_keys.get(uin.KEY_V,false)
      sim_state["key_x"]=nav_keys && live_keys.get(uin.KEY_X,false)
      sim_state["key_y"]=nav_keys && live_keys.get(uin.KEY_Y,false)
      sim_state["key_k"]=nav_keys && live_keys.get(uin.KEY_K,false)
      sim_state["key_l"]=nav_keys && live_keys.get(uin.KEY_L,false)
      sim_state["key_n"]=nav_keys && live_keys.get(uin.KEY_N,false)
      sim_state["key_c"]=nav_keys && live_keys.get(uin.KEY_C,false)
      def bool practice=nav_keys && _practice() && (_cursor_lock_enabled || _focused_scene_look_active())
      ;; The trigger's mode: 10 gravity, 11 gates, 12 grapple when a utility
      ;; muzzle is fitted (attachments.ny), else the held slot.
      def int slot=int(physics.get("drill",{}).get("mode",physics.get("drill",{}).get("held",-1)))
      sim_state["secondary"]=practice && mouse_down(_app_win,_MOUSE_RIGHT)
      sim_state["prop_spin"]=[]
      if slot==10 && sim_state["secondary"] && live_keys.get(uin.KEY_R,false) &&
      int(physics.get("drill",{}).get("carry",0))>0 && !physics.get("wheel",{}).get("open",false) {
         sim_state["prop_spin"]=[dx,dy,lean]
         sim_state["dx"]=0.0 sim_state["dy"]=0.0 sim_state["lean"]=0.0
      }
      ;; The inspect view owns the left button: its clicks fit parts.
      def bool inspecting=is_dict(physics.get("inspect",nil)) && physics["inspect"].get("open",false)
      def bool picking=physics.get("wheel",{}).get("open",false)
      sim_state["mine_controls"]=practice && !inspecting && !picking && !prep_gui && !_term_open && active_scene.get("play_view",false)
      if !bool(sim_state["mine_controls"]) { _block_mine_input(physics) }
      if picking {
         physics["trigger"]=false
         if is_dict(drill) { drill["buffer"]=0.0 }
         sim_state["secondary"]=false
      }
      sim_state["grapple"]=practice && !picking && (live_keys.get(uin.KEY_H,false) || (slot==12 && !inspecting && mouse_down(_app_win,_MOUSE_LEFT)))
      sim_state["fire"]=practice && !inspecting && !picking && mouse_down(_app_win,_MOUSE_LEFT)
      sim_state["hook_ready"]=practice && slot==12
      ;; Play input latches the line (left fires and releases) and the right
      ;; button reels it in. NY_HOOK_HOLD=1 keeps the old hold-to-reel.
      sim_state["hook_latch"]=practice && !_hook_hold()
      sim_state["reel"]=practice && !picking && slot==12 && mouse_down(_app_win,_MOUSE_RIGHT)
      sim_state["drive_lean"]=0.0
      sim_state["drive_look"]=[0.0,0.0]
      if pad { _pad_play(sim_state,physics,slot,practice,sim_dt) }
      if is_dict(physics) { physics["drive_pad"]=gamepad.hints() }
      _wheel_button_gate(physics,sim_state)
      def bool play_view=nav_keys && !prep_gui && !_term_open && active_scene.get("play_view",false) &&
      (_cursor_lock_enabled || _focused_scene_look_active() || _viewport_fly)
      if _aim_held && (!play_view || !(mouse_down(_app_win,_MOUSE_RIGHT) || gamepad.trigger(0)>0.35)) { _aim_held=false }
      def player=physics.get("player",{})
      ;; Down on the floor, Space or any movement key gets back up once the
      ;; body has come to rest a moment.
      if play_view && physics.get("fall",{}).get("arena",0) && float(physics["fall"].get("age",0.0))>1.1 &&
      str(physics.get("action",""))=="" &&
      (key_space || key_w || key_a || key_s || key_d || (pad && (gamepad.down(gamepad.A) || abs(float(move[0]))+abs(float(move[1]))>0.3))) { physics["action"]="rise" }
      def bool available=!physics.get("fall",{}).get("arena",0) && !player.get("recovery",0) &&
      float(player.get("mantle",0.0))<=0.0 && float(player.get("roll",0.0))<=0.0
      ;; Capture aid: NY_AIM=1 holds the sights up without a mouse.
      def bool aim_wanted=_aim_held || ui_profile.env_trim_cached("NY_AIM")=="1"
      sim_state["aim"]=aim_wanted && !picking && !inspecting && (slot<0 || mounts.is_gun(slot)) && (play_view || ui_profile.env_trim_cached("NY_AIM")=="1") && available && (!practice || player.get("armed",false))
      ;; Sensitivity follows the same blend as the sights on entry and exit.
      def f64 ads=float(player.get("aim",0.0))
      if play_view && ads>0.001 { sim_state["sens"]=look_gain*(1.0-(1.0-options.value("mouse_ads"))*ads*ads*(3.0-2.0*ads))/max(1.0,float(player.get("aim_power",player.get("zoom",1.0)))) }
      if pad { _pad_look_apply(sim_state,play_view ? float(player.get("aim_power",1.0)) : 1.0) }
   }
   def f64 _lt_y0=float(sim_state.get("yaw",0.0)) def f64 _lt_p0=float(sim_state.get("pitch",0.0))
   def sim = camera.simulate_frame_state_into(sim_state)
   def f64 _lt_y1=float(sim.get("yaw",0.0)) def f64 _lt_p1=float(sim.get("pitch",0.0))
   if walking && physics.get("driving",false) {
      ;; Reuse the filtered mouse angles after sensitivity, inversion and
      ;; pointer capture. The driving pad has its own right-stick path.
      def bool looking=sim.get("look_applied",false) && !prep_gui && !_term_open && !skip_look
      sim["drive_pan"]=looking ? _lt_y1-_lt_y0 : 0.0
      sim["drive_tilt"]=looking ? _lt_p1-_lt_p0 : 0.0
   }
   if walking { _wheel_capture(sim,sim_dt) _inspect_capture(sim,sim_dt) }
   if walking { _mine_context_input(active_scene,sim) }
   _=lighting.set_sun_blocked(walking && _sun_blocked(physics))
   if walking {
      ;; The controls guide pauses play: the body and the world hold still
      ;; while it is open (its keys never reach the game either).
      def bool browsing=suite.held(physics) || physics.get("time_resume",false)
      if browsing {
         suite.apply_camera(physics,sim)
         physics["time_resume"]=false
         physics["trigger"]=false physics["action"]="" physics["rally_action"]=0
         _=gamepad.triggers([],[])
      } elif !_overlay_open() {
         simulation.constrain(active_scene, sim, _cam_px, _cam_py, _cam_pz, sim_dt)
         if practice_scene && active_scene.get("play_view",false) { suite.record(physics,sim,sim_dt) }
      }
      def f64 lens_base=clamp(_cam_fov_user+float(sim.get("fov_add",0.0)),15.0,120.0)
      def f64 zoom=play_view_active_zoom(physics)
      def f64 half=lens_base*PI/360.0
      def f64 lens=zoom>1.0 ? max(1.5,atan2(sin(half),zoom*cos(half))*360.0/PI) : lens_base
      if abs(lens-_cam_fov)>0.01 && camthreed { _cam_fov=lens camera.set_fov(camthreed,lens,zoom>1.0) _proj_dirty=true }
      if !browsing && !_overlay_open() && active_scene.get("play_view",false) && physics.get("player",{}).contains("steps") {
         def dict walker=physics["player"]
         def str contact=surfaces.step(walker,active_scene.get("practice",false),active_scene.get("gltf_data",{}).get("gltf",{}))
         if contact!="" { game_audio.step(contact,int(walker["steps"]),walker["impact"],walker["low"],float(walker["stride"]),tuning.mix_gain*tuning.effects_gain) }
         game.frame(physics,physics["player"],active_scene.get("practice",false),sim_dt)
         haptics.update(physics,sim_dt)
         _flashlight(physics)
      }
      _publish_player(physics)
   }
   if ui_profile.env_truthy_cached("NY_LOOK_CAM_TRACE") && (dx!=0.0 || dy!=0.0 || abs(float(sim.get("yaw",0.0))-_lt_y0)>0.001 || abs(float(sim.get("pitch",0.0))-_lt_p0)>0.001) {
      print("[lookcam] dt",sim_dt,"dx",dx,"dy",dy,"simdx",sim_state.get("dx",0.0),"sens",sim_state.get("sens",0.0),"yaw",_lt_y0,"->",_lt_y1,"->",sim.get("yaw",0.0),"pitch",_lt_p0,"->",_lt_p1,"->",sim.get("pitch",0.0),"nav",sim_state.get("editor_navigation",false),"walk",walking,"applied",sim.get("look_applied",false))
   }
   _h_yaw, _h_pch = float(sim.get("yaw", _h_yaw)), float(sim.get("pitch", _h_pch))
   _target_yaw, _target_pch = float(sim.get("target_yaw", _target_yaw)), float(sim.get("target_pitch", _target_pch))
   _rmb_dx_smooth, _rmb_dy_smooth = float(sim.get("rmb_dx_smooth", _rmb_dx_smooth)), float(sim.get("rmb_dy_smooth", _rmb_dy_smooth))
   _spdx, _spdy, _spd_z = float(sim.get("spdx", _spdx)), float(sim.get("spdy", _spdy)), float(sim.get("spdz", _spd_z))
   _vx, _vy, _vz = float(sim.get("vx", _vx)), float(sim.get("vy", _vy)), float(sim.get("vz", _vz))
   _cam_px, _cam_py, _cam_pz = float(sim.get("cam_x", _cam_px)), float(sim.get("cam_y", _cam_py)), float(sim.get("cam_z", _cam_pz))
   if live_nav && (bool(sim.get("look_applied",false)) || _vx!=0.0 || _vy!=0.0 || _vz!=0.0) {
      _orbit_radius_dirty=true
   }
   if bool(sim.get("look_applied", false)) {
      def _discard_input_trace = _app_input_trace(
         "look apply dx=" + to_str(sim.get("look_dx", 0.0)) +
         " dy=" + to_str(sim.get("look_dy", 0.0)) +
         " yaw=" + to_str(_h_yaw) +
         " pitch=" + to_str(_h_pch) +
         " rmb=" + to_str(_rmb_look_active) +
         " lock=" + to_str(_cursor_lock_enabled) +
         " focus=" + to_str(focus_mouse_look) +
         " gui=" + to_str(prep_gui))
   }
}

fn _app_update_fast_path(dt) bool {
   if _batch_dump_enabled() && ui_profile.batch_fast_env_enabled() {
      _cam_fov = float(camthreed.get(16, _cam_fov))
      _batch_dump_update_fast(dt)
      return true
   }
   false
}

fn _app_run_bench_sim(dt, trace, deep_trace) {
   gui.set_enabled(false)
   _last_evt_ms = 0.0
   _last_gui_prep_ms = 0.0
   def t_sim0 = (trace && deep_trace) ? ticks() : 0
   _ui_update_projection_fast()
   _batch_dump_update_anim_fast(dt)
   _last_sim_ms = (trace && deep_trace) ? ui_profile.elapsed_ms(t_sim0) : 0.0
}

fn _app_pump_bench_events() {
   mut e = _app_next_event()
   _cam_fov = float(camthreed.get(16))
   while e != 0 {
      def typ = event_type(e)
      def data = event_data(e)
      if typ == EVENT_WINDOW_RESIZED {
         _handle_window_resize_event(data, false, true)
      }
      if quit(e) {
         set_should_close(_app_win, true)
      }
      e = _app_next_event()
   }
}

fn _app_update_bench_frame(dt, trace, deep_trace, t_evt0) bool {
   if !ui_profile.ui_bench_enabled() {
      return false
   }
   if ui_profile.sim_nosurface_bench_enabled(_timeout_ns, _auto_dump_enabled, _batch_dump_enabled()) {
      _app_run_bench_sim(dt, trace, deep_trace)
      return true
   }
   _app_pump_bench_events()
   gui.set_enabled(false)
   _last_evt_ms = (trace && deep_trace) ? ui_profile.elapsed_ms(t_evt0) : 0.0
   _last_gui_prep_ms = 0.0
   def t_sim0 = (trace && deep_trace) ? ticks() : 0
   _ui_update_projection_fast()
   _batch_dump_update_anim_fast(dt)
   _last_sim_ms = (trace && deep_trace) ? ui_profile.elapsed_ms(t_sim0) : 0.0
   true
}

fn _app_set_move_key(k, sc, pressed) bool {
   if k == uin.KEY_W { _move_w = pressed return true }
   if k == uin.KEY_A { _move_a = pressed return true }
   if k == uin.KEY_S { _move_s = pressed return true }
   if k == uin.KEY_D { _move_d = pressed return true }
   if k == uin.KEY_SPACE { _move_space = pressed return true }
   if k==uin.KEY_Q && (!pressed || (_rmb_look_active && _look_button==_MOUSE_RIGHT)) { _move_q=pressed return true }
   if k==uin.KEY_E && (!pressed || (_rmb_look_active && _look_button==_MOUSE_RIGHT)) { _move_e=pressed return true }
   if ui_app.app_key_is_shift(k, sc) { _move_shift = pressed return true }
   if ui_app.app_key_is_ctrl(k, sc) { _move_ctrl = pressed return true }
   false
}

fn _app_submit_console_key(k, gui_block_keys) bool {
   if _term_open || !gui_block_keys || gui.focused_id() != "editor_main::console_cmd" {
      return false
   }
   if k != uin.KEY_ENTER && k != 257 {
      return false
   }
   def cmd_line = str.strip(_gui_console_input)
   if cmd_line.len > 0 {
      terminal.log("> " + cmd_line)
      exec_cmd(cmd_line)
      _gui_console_input = ""
   }
   true
}

fn _app_handle_escape_key(k) bool {
   if k != uin.KEY_ESCAPE && k != 256 {
      return false
   }
   if is_dict(active_scene) && is_dict(active_scene.get("physics",nil)) && active_scene["physics"].get("inspect",{}).get("open",false) {
      _inspect_toggle(active_scene["physics"])
      return true
   }
   if _pause_try_open() { return true }
   if _lmb_look_origin.len>0 || _rmb_context_origin.len>0 || _viewport_context_request.len>0 {
      _clear_pending_left_look()
      _rmb_context_origin=[]
      _viewport_context_request=[]
      return true
   }
   if _middle_mouse_active { _middle_mouse_stop() return true }
   if _mesh_active() && mesh_tool.dragging(mesh_tool.session(active_scene)) {
      mesh_tool.finish(mesh_tool.session(active_scene),true)
      preview.invalidate_geometry()
      detail.invalidate_irradiance()
      _static_world_redraw(2)
      return true
   }
   ;; Escape restores the pointer without closing the editor.
   if _rmb_look_active || _focused_scene_look_active() || _cursor_lock_enabled {
      _release_scene_focus()
      return true
   }
   if _scene_drag_active && is_dict(active_scene) {
      return _scene_drag_cancel()
   }
   if asset_preview.active() && !gui.any_popup_open() {
      _=asset_preview.dismiss()
      _invalidate_chrome_frame(2)
      return true
   }
   if _gui_editor_shell_open() || _scene_selected {
      if _gui_editor_shell_open() {
         ;; A visible studio is not a transient camera mode. Escape cancels
         ;; selection/focus; F1 remains the explicit shell toggle.
         gui.clear_focus()
         if is_dict(active_scene) { viewer_hierarchy.selection_clear(active_scene) }
         _scene_selection_rect=false
         _selection_overlay_clear_rects()
      }
      _scene_selected = false
      _invalidate_chrome_frame(3)
      _sync_cursor_state("escape clear ui")
   } else {
      set_should_close(_app_win, true)
   }
   true
}

fn _mesh_active() bool {
   !_visibility_locked() && _gui_inspector_tab == 6 && _gui_show_inspector && _scene_editor_tools_enabled() && is_dict(active_scene)
}

fn _pose_active() bool {
   !_visibility_locked() && _gui_inspector_tab == 5 && _scene_editor_tools_enabled() && is_dict(active_scene) &&
   active_scene.contains("pose_layer") && !active_scene.get("physics",{}).get("ragdoll",false)
}

fn _pose_refresh() {
   _anim_enabled = false
   active_scene["anim_last_idx"] = -100
   active_scene = timeline.seek(active_scene, _anim_idx, _anim_time, _anim_duration)
   _static_world_color_reuse_reset()
   _scene_edit_redraw(2)
}

fn _pose_begin(dict p, f64 x, f64 y, bool modal) bool {
   def selected = int(p.get("selected"))
   def dict points = p.get("points", {})
   def a = points.get(selected, [])
   if a.len < 2 { return false }
   p["drag"] = {"offsets":p.get("offsets"), "undo":p.get("undo"), "redo":p.get("redo"),
      "start":pose.angles(p),"px":a.get(0, 0.0),"py":a.get(1, 0.0),"sx":x,"sy":y,"modal":modal}
   _anim_enabled = false
   _sync_scene_anim_playing_flag()
   true
}

fn _pose_end(dict p, bool cancel) {
   def d = p.get("drag",{})
   p["drag"] = {}
   if cancel && d.get("changed",false) {
      p["offsets"] = d.get("offsets")
      p["undo"] = d.get("undo")
      p["redo"] = d.get("redo")
      _pose_refresh()
   }
}

fn _direct_transform_available() bool {
   if !_gui_show_editor || !_active_scene_valid() || asset_preview.active() || passes.active() ||
   _term_open || _scene_loading_input_guard_active() || _mesh_active() || _pose_active() { return false }
   if _scene_selected { return true }
   ;; A picked part that cannot be placed on its own moves the scene root.
   viewer_hierarchy.selected_part()>=0
}

fn _begin_direct_transform(int mode,bool menu=false) bool {
   if !_direct_transform_available() || _rmb_look_active || _middle_mouse_active ||
   _rmb_context_origin.len>0 || _scene_drag_active || gui.editing_text() || gui.drag_active() { return false }
   if !menu && gui.any_popup_open() { return false }
   def area=_loading_viewport(_win_w,_win_h)
   if area.len!=4 { return false }
   mut list pos=_edit_pointer.len==2 ? clone(_edit_pointer) : _cursor_xy_view()
   def inside=pos.len==2 && !gui.hit_test(float(pos[0]),float(pos[1])) &&
   ui_selection.selection_rect_contains(area,float(pos[0]),float(pos[1]))
   if !inside {
      if !menu { return false }
      ;; Menu actions start from the real current mouse position. Do not
      ;; warp the cursor or cause a jump to the center on its first motion.
      pos=_cursor_xy_view()
   }
   if pos.len!=2 { return false }
   gui.clear_focus(true)
   gui.close_all_popups()
   if !_scene_selected && placement.target(active_scene,viewer_hierarchy.selected_part())<0 {
      viewer_hierarchy.selection_clear(active_scene)
      _viewport_pick_method=""
      _scene_selected=true
      _scene_selection_rect=true
      _scene_selection_bounds_cache_clear()
   }
   _clear_camera_input_state()
   if !_scene_drag_begin(pos[0],pos[1],{"axis":0,"mode":mode}) { return false }
   _scene_drag_state["modal"]=true
   _scene_drag_state["origin"]=pos
   _invalidate_chrome_frame(3)
   true
}

fn _edit_modal_key(int k, int mods) bool {
   if _term_open || asset_preview.active() || !is_dict(active_scene) || !_scene_editor_tools_enabled() || passes.active() { return false }
   def axis = k == uin.KEY_X ? 1 : (k == uin.KEY_Y ? 2 : (k == uin.KEY_Z ? 3 : 0))
   if _mesh_active() {
      if k==uin.KEY_S && mods==MOD_CONTROL { mesh_tool.save(active_scene) return true }
      def cursor = _edit_pointer.len==2 ? _edit_pointer : _cursor_xy_view()
      if mesh_tool.key(mesh_tool.session(active_scene),k,mods,cursor[0],cursor[1]) {
         detail.invalidate_irradiance()
         preview.invalidate_geometry()
         _static_world_redraw(2)
         return true
      }
      if mods==0 && (k==uin.KEY_R || k==uin.KEY_S || k==uin.KEY_G) { return !_rmb_look_active }
   }
   def posing = _pose_active()
   def p = active_scene.get("pose_layer",{})
   if posing && p.get("drag",{}).contains("start") && (k == uin.KEY_ENTER || k == uin.KEY_ESCAPE) {
      _pose_end(p, k == uin.KEY_ESCAPE)
      return true
   }
   if _scene_drag_active && _scene_drag_state.get("modal",false) {
      if k == uin.KEY_ESCAPE { return _app_handle_escape_key(k) }
      if k == uin.KEY_ENTER { return _scene_drag_end() }
      if axis > 0 && mods==0 {
         def origin = _scene_drag_state.get("origin")
         def next = _gizmo_axis == axis ? 0 : axis
         _=_scene_drag_cancel()
         if _scene_drag_begin(float(origin.get(0, 0.0)),float(origin.get(1, 0.0)),{"mode":_gizmo_mode,"axis":next}) {
            _scene_drag_state["modal"] = true
            _scene_drag_state["origin"] = origin
            def pos = _edit_pointer.len==2 ? _edit_pointer : _cursor_xy_view()
            _scene_drag_update(pos[0],pos[1])
         }
         return true
      }
      ;; Do not start a second command, change camera or undo the in-flight
      ;; transform. Modifier events still update their native key states.
      return true
   }
   if posing && axis > 0 && mods == 0 {
      p["axis"] = axis - 1
      _scene_edit_redraw(2)
      return true
   }
   def action = navigation.shortcut(k,mods,posing)
   if action == "" { return false }
   if action == "pose" {
      _gui_inspector_tab = _gui_inspector_tab == 5 ? 0 : 5
      _viewport_focus_property=true
      _scene_edit_redraw(2)
      return true
   }
   if action == "snap" { exec_cmd("snap") return true }
   if _rmb_look_active || _middle_mouse_active || _rmb_context_origin.len>0 || _scene_drag_active { return false }
   def pos = _edit_pointer.len==2 ? _edit_pointer : _cursor_xy_view()
   if posing {
      if action == "joint" { return _pose_begin(p,pos[0],pos[1],true) }
      if action == "clear" {
         if pose.set_angles(p,[0.0,0.0,0.0]) { _pose_refresh() }
      } elif pose.history(p,action=="redo") { _pose_refresh() }
      return true
   }
   def mode = action == "move" ? 0 : (action == "rotate" ? 1 : 2)
   _begin_direct_transform(mode)
}

fn _edit_pointer_down(int button, f64 x, f64 y, bool panel) bool {
   if _mesh_active() {
      def edit = mesh_tool.session(active_scene)
      if mesh_tool.dragging(edit) {
         if mesh_tool.handle_dragging(edit) && button==_MOUSE_LEFT { return true }
         mesh_tool.finish(edit,button!=_MOUSE_LEFT || panel)
         preview.invalidate_geometry()
         detail.invalidate_irradiance()
         _static_world_redraw(2)
         return true
      }
      if !panel && button==_MOUSE_LEFT {
         if _viewport_helpers && _viewport_transform && mesh_tool.begin_handle(edit,x,y) { _static_world_redraw(2) return true }
         mesh_tool.pick(edit,x,y)
         _static_world_redraw(2)
         return true
      }
   }
   if _scene_drag_active && _scene_drag_state.get("modal",false) {
      if button == _MOUSE_RIGHT { return _scene_drag_cancel() }
      if button == _MOUSE_LEFT {
         _=_scene_drag_update(x,y)
         return _scene_drag_end()
      }
      return true
   }
   if _pose_active() {
      def p = active_scene.get("pose_layer")
      if p.get("drag",{}).contains("start") {
         _pose_end(p,button == _MOUSE_RIGHT)
         return true
      }
      if !panel && button == _MOUSE_LEFT && p.get("visible",false) {
         def hit = bones.hit(p,x,y)
         if hit >= 0 {
            pose.select_joint(p,hit)
            _scene_edit_redraw(2)
            return true
         }
         def dict points = p.get("points",{})
         def id = int(p.get("selected"))
         def a = points.get(id,[])
         if a.len >= 2 {
            def dx,dy = x-float(a.get(0, 0.0)),y-float(a.get(1, 0.0))
            def r = sqrt(dx*dx+dy*dy)
            if float(abs(r-38.0))<8.0 { return _pose_begin(p,x,y,false) }
         }
         return true
      }
   }
   if !panel && button == _MOUSE_MIDDLE { return _start_viewport_navigation(button,x,y,true) }
   false
}

fn _camera_relative_motion(any data) bool {
   is_dict(data) && (bool(data.get("relative",false)) || bool(data.get("raw",false)))
}

fn _edit_pointer_move(any data) bool {
   if !is_dict(data) || _camera_relative_motion(data) { return false }
   if _middle_mouse_active && _nav_drag.contains("center") {
      def xy = _event_mouse_xy_view(data)
      def area=_loading_viewport(_win_w,_win_h)
      def view = _camera_interactive_enabled() ?
      navigation.advance(_nav_drag,xy[0],xy[1],float(area.get(3,_win_h)),_cam_fov,_orbit_gain,_pan_gain,is_ortho ? 2.0*_ortho_zoom : 0.0) :
      navigation.update(_nav_drag,xy[0],xy[1],float(area.get(3,_win_h)),_cam_fov,_orbit_gain,_pan_gain,is_ortho ? 2.0*_ortho_zoom : 0.0)
      _leave_saved_view()
      _commit_fit_camera_state(view[0],view[1],view[2],view[3],view[4],_cam_fov)
      _static_world_redraw(2)
      return true
   }
   if _mesh_active() && mesh_tool.dragging(mesh_tool.session(active_scene)) {
      def xy = _event_mouse_xy_view(data)
      def precise = _gizmo_precise || key_down(_app_win,uin.KEY_LEFT_SHIFT) || key_down(_app_win,uin.KEY_RIGHT_SHIFT)
      def snapped = _gizmo_snap || key_down(_app_win,uin.KEY_LEFT_CONTROL) || key_down(_app_win,uin.KEY_RIGHT_CONTROL)
      mesh_tool.motion(mesh_tool.session(active_scene),xy[0],xy[1],precise,snapped,_move_grid)
      detail.invalidate_irradiance()
      preview.invalidate_geometry()
      _static_world_redraw(2)
      return true
   }
   if !_pose_active() { return false }
   def p = active_scene.get("pose_layer")
   if !p.get("drag",{}).contains("start") { return false }
   def xy = _event_mouse_xy_view(data)
   def fine = _gizmo_precise || key_down(_app_win,uin.KEY_LEFT_SHIFT) || key_down(_app_win,uin.KEY_RIGHT_SHIFT)
   def snap = _gizmo_snap || key_down(_app_win,uin.KEY_LEFT_CONTROL) || key_down(_app_win,uin.KEY_RIGHT_CONTROL)
   if bones.drag(p,xy[0],xy[1],fine,snap,_angle_grid) { _pose_refresh() }
   true
}

fn _app_handle_selected_gizmo_key(k, mods, gui_blocks_world) bool {
   if _term_open || gui_blocks_world || !_scene_editor_tools_enabled() || (!_scene_selected && (!_gui_show_editor || viewer_hierarchy.selected_part()<0)) || (mods & MOD_CONTROL) != 0 {
      return false
   }
   if _scene_drag_active && (k==uin.KEY_1 || k==uin.KEY_2 || k==uin.KEY_3) { _scene_drag_end() }
   if k == uin.KEY_1 {
      _gizmo_mode = 0
      _gizmo_axis = 0
      terminal.log("Gizmo: Move")
      _scene_edit_redraw(2)
      return true
   }
   if k == uin.KEY_2 {
      _gizmo_mode = 1
      _gizmo_axis = 0
      terminal.log("Gizmo: Rotate")
      _scene_edit_redraw(2)
      return true
   }
   if k == uin.KEY_3 {
      _gizmo_mode = 2
      _gizmo_axis = 0
      terminal.log("Gizmo: Scale")
      _scene_edit_redraw(2)
      return true
   }
   if k == uin.KEY_X || k == uin.KEY_Y || k == uin.KEY_Z {
      def next_axis = (k == uin.KEY_X) ? 1 : ((k == uin.KEY_Y) ? 2 : 3)
      _gizmo_axis = (_gizmo_axis == next_axis) ? 0 : next_axis
      terminal.log("Axis: " + ((_gizmo_axis == 1) ? "X" : ((_gizmo_axis == 2) ? "Y" : ((_gizmo_axis == 3) ? "Z" : "Free"))))
      _scene_edit_redraw(2)
      return true
   }
   false
}

fn _app_handle_focus_model_key(k, mods, gui_blocks_world) bool {
   if _term_open || gui_blocks_world || (mods & MOD_CONTROL) != 0 {
      return false
   }
   if k != uin.KEY_F {
      return false
   }
   _cmd_lookat(true)
}

fn _app_focus_editor_tab(idx) {
   if idx==0 { _gui_focus_asset_search() return }
   _stop_rmb_look("focus editor panel")
   if idx>=2 {
      sections.open(idx==2 ? "studio_style" : idx==3 ? "studio_layout" : "studio_game")
      _invalidate_chrome_frame(3)
      return
   }
   _gui_editor_tab = idx
   gui.focus_window("editor_main")
   _invalidate_chrome_frame(2)
}

fn _app_handle_editor_shortcut(k, mods, gui_enabled_frame) bool {
   if _term_open || !gui_enabled_frame {
      return false
   }
   def ctrl = (mods & MOD_CONTROL) != 0
   if ctrl && (k == uin.KEY_P || k == uin.KEY_K || k == uin.KEY_F) {
      _gui_focus_asset_search()
      return true
   }
   if ctrl && k >= uin.KEY_1 && k <= uin.KEY_5 {
      _app_focus_editor_tab(k - uin.KEY_1)
      return true
   }
   if !ctrl && k == uin.KEY_SLASH {
      _gui_focus_asset_search()
      return true
   }
   false
}

fn _app_block_scripted_model_cycle(k) bool {
   _cli_scripted_scene_load && _timeout_ns > 0 && (k == uin.KEY_PAGE_UP || k == uin.KEY_PAGE_DOWN)
}

fn _app_handle_model_cycle_key(k, gui_blocks_world) bool {
   if _term_open || gui_blocks_world {
      return false
   }
   if _app_block_scripted_model_cycle(k) {
      return true
   }
   if k == uin.KEY_PAGE_UP {
      _cycle_loaded_model(-1)
      return true
   }
   if k == uin.KEY_PAGE_DOWN {
      _cycle_loaded_model(1)
      return true
   }
   false
}

fn _app_handle_key_pressed(data, gui_blocks_world, gui_block_keys, gui_enabled_frame, gui_event_consumed=false) bool {
   def k = uin.event_key(data)
   def sc = data.get("scancode", data.get("raw_key", 0))
   def mods = ui_app.app_effective_mods(data.get("mod", 0), k, sc, _move_shift, _move_ctrl)
   if (k==uin.KEY_ESCAPE || k==256) && int(data.get("action",1))==2 { return true }
   if _scene_drag_active && _scene_drag_state.get("modal",false) {
      if int(data.get("action",1))==2 { return true }
      return _edit_modal_key(k,mods)
   }
   if gui_enabled_frame && !_rmb_look_active && int(data.get("action",1))==2 &&
   (k==uin.KEY_G || k==uin.KEY_R || k==uin.KEY_S || k==uin.KEY_TAB) &&
   !gui.editing_text() { return true }
   if _rmb_look_active && (k==uin.KEY_ESCAPE || k==256) {
      if is_dict(active_scene) && is_dict(active_scene.get("physics",nil)) && active_scene["physics"].get("inspect",{}).get("open",false) {
         _inspect_toggle(active_scene["physics"])
         return true
      }
      if _pause_try_open() { return true }
      _release_scene_focus()
      return true
   }
   if _scene_loading_input_guard_active() {
      _release_scene_loading_input("scene load key block")
      if gui_event_consumed { return true }
      if _app_handle_escape_key(k) { return true }
      return false
   }
   if _lmb_look_origin.len==2 && (!_left_look_allowed() || gui_event_consumed) { _clear_pending_left_look() }
   if (_lmb_look_origin.len==2 || _rmb_context_origin.len==2) && _active_scene_valid() && !gui.any_popup_open() && !_term_open &&
   (k==uin.KEY_W || k==uin.KEY_A || k==uin.KEY_S || k==uin.KEY_D || k==uin.KEY_SPACE ||
      ui_app.app_key_is_ctrl(k,sc) || ui_app.app_key_is_shift(k,sc) ||
      (_rmb_context_origin.len==2 && (k==uin.KEY_Q || k==uin.KEY_E))) {
      if _lmb_look_origin.len==2 { _focus_scene_view(_MOUSE_LEFT,_lmb_look_origin) }
      else { _begin_rmb_look(_MOUSE_RIGHT) }
      _=_app_set_move_key(k,sc,true)
      return true
   }
   if gui_enabled_frame && !_term_open && !gui_event_consumed && mods==(MOD_CONTROL | MOD_SHIFT) && k==uin.KEY_P && !gui.any_popup_open() {
      expo.focus()
      exec_cmd("window expo")
      return true
   }
   if gui_enabled_frame && !_term_open && !gui_event_consumed && mods==MOD_ALT &&
   k>=uin.KEY_1 && k<=uin.KEY_9 && !gui.any_popup_open() {
      _open_page(k-uin.KEY_1)
      return true
   }
   if gui_enabled_frame && !_term_open && !gui_event_consumed && (mods & MOD_CONTROL)!=0 {
      def f64 current=ui_app.app_preferred_zoom()
      def f64 next=ui_app.app_ui_zoom_key(int(k),current,_gui_dpi_scale)
      if next>0.0 {
         if next!=current { _gui_set_zoom(next) }
         _invalidate_chrome_frame(2)
         return true
      }
   }
   ;; In a focused walk, Space jumps and Q/E lean. Give these keys to
   ;; navigation before transform, transport or selection shortcuts.
   if !_term_open && !gui_event_consumed && !gui_block_keys && is_dict(active_scene) &&
   active_scene.get("physics",{}).get("walk",false) && _camera_keyboard_nav_allowed(gui_enabled_frame,gui_blocks_world) {
      if k==uin.KEY_Q { _move_q=true return true }
      if k==uin.KEY_E { _move_e=true return true }
      if _app_set_move_key(k,sc,true) { return true }
   }
   if !_rmb_look_active && gui_enabled_frame && !gui_event_consumed && !gui_block_keys && !gui_blocks_world && _edit_modal_key(k,mods) { return true }
   if _camera_keyboard_nav_allowed(gui_enabled_frame, gui_blocks_world) {
      def moving = _app_set_move_key(k, sc, true)
      if moving && _rmb_look_active { return true }
   } elif gui_enabled_frame {
      def _discard_blocked_move = _app_set_move_key(k, sc, false)
   }
   if _rmb_look_active { return true }
   if _app_submit_console_key(k, gui_block_keys) { return true }
   if gui_event_consumed { return true }
   if _app_handle_escape_key(k) { return true }
   if asset_preview.active() {
      ;; The asset view owns the central surface. File/workspace shortcuts
      ;; remain useful, but unclaimed keys must not edit the hidden scene.
      if _app_handle_editor_shortcut(k,mods,gui_enabled_frame) { return true }
      return true
   }
   def flying_key = (_rmb_look_active || _focused_scene_look_active()) && mods == 0 && (k == uin.KEY_W || k == uin.KEY_SPACE)
   if !_term_open && !flying_key && !gui_block_keys && !gui_blocks_world && (mods == 0 || mods == MOD_CONTROL) {
      def shortcut = commands.hotkey(k, mods == MOD_CONTROL, gui_enabled_frame && _scene_editor_tools_enabled(), _scene_selected, _shots.get("names", []).len)
      if shortcut.len > 0 {
         _app_set_move_key(k, sc, false)
         exec_cmd(shortcut)
         return true
      }
   }
   if !_rmb_look_active && _app_handle_selected_gizmo_key(k, mods, gui_blocks_world) { return true }
   if _app_handle_editor_shortcut(k, mods, gui_enabled_frame) { return true }
   _app_handle_model_cycle_key(k, gui_blocks_world)
}

fn _app_handle_key_released(data) {
   def k = uin.event_key(data)
   def sc = data.get("scancode", data.get("raw_key", 0))
   if uin.event_is_key(data, _KEY_EDITOR) {
      _hotkey_f1_down = false
   }
   if uin.event_is_key(data, uin.KEY_F3) {
      _hotkey_f3_down = false
   }
   if _scene_loading_input_guard_active() {
      _release_scene_loading_input("scene load key release")
      return
   }
   def _discard_move = _app_set_move_key(k, sc, false)
}

;; Use the same framebuffer coordinates for the grab origin and subsequent
;; motion. Polling the desktop cursor can race queued events and UI replay.
mut list _edit_pointer=[]

fn _camera_mouse_delta_limit() f64 {
   ;; Individual event spikes can be limited explicitly, but the live
   ;; default must allow a coalesced absolute sample spanning a large display.
   if _camera_interactive_enabled() && !ui_profile.env_present_cached("NY_UI_MOUSE_LOOK_MAX_DELTA") { return 8192.0 }
   float(ui_profile.env_int_cached("NY_UI_MOUSE_LOOK_MAX_DELTA",256,4,512))
}

fn _rmb_drag_delta(list origin,list pos,f64 scale) list {
   if origin.len!=2 || pos.len!=2 { return [] }
   def dx=float(pos[0])-float(origin[0])
   def dy=float(pos[1])-float(origin[1])
   def threshold=max(2.0,3.0*scale)
   if dx*dx+dy*dy<threshold*threshold { return [] }
   def limit=_camera_mouse_delta_limit()
   [clamp(dx,-limit,limit),clamp(dy,-limit,limit)]
}

fn _toggle_viewport_fly() bool {
   if _viewport_fly || _rmb_look_active {
      _stop_rmb_look("exit fly mode")
      return true
   }
   if !_active_scene_valid() || _term_open || _scene_loading_input_guard_active() || !_pointer_window_available() || asset_preview.active() { return false }
   gui.close_all_popups()
   _focus_scene_view(_MOUSE_LEFT,_cursor_xy_view())
}

fn _clear_pending_left_look() {
   _lmb_look_origin=[]
   _lmb_started_in_editor=false
   _lmb_hold_ns=0
}

fn _left_look_allowed() bool {
   !_gui_show_editor && !_lmb_started_in_editor && _active_scene_valid() && !_term_open && !_scene_loading_input_guard_active() &&
   _pointer_window_available() && !_scene_drag_active && !_middle_mouse_active &&
   !_mesh_active() && !_pose_active() && !gui.any_popup_open()
}

fn _queue_left_look(f64 x,f64 y) bool {
   if !_left_look_allowed() { return false }
   gui.clear_focus(true)
   _lmb_look_origin=[x,y]
   _lmb_started_in_editor=_gui_show_editor
   _lmb_hold_ns=ticks()
   _lmb_gui_owned=true
   gui.suppress_mouse_clicks(1,true)
   true
}

fn _advance_left_look(bool held,int now) bool {
   if _lmb_look_origin.len!=2 { return false }
   if !held || !_left_look_allowed() {
      _clear_pending_left_look()
      return false
   }
   if now-_lmb_hold_ns<_LMB_LOOK_HOLD_NS { return false }
   _focus_scene_view(_MOUSE_LEFT,_lmb_look_origin)
}

fn _right_look_allowed() bool {
   _gui_show_editor && _active_scene_valid() && !_term_open && !_scene_loading_input_guard_active() && !asset_preview.active() &&
   _pointer_window_available() && !_scene_drag_active && !_middle_mouse_active &&
   !(_mesh_active() && mesh_tool.dragging(mesh_tool.session(active_scene))) && !gui.any_popup_open()
}

fn _advance_right_look(bool held,int now) bool {
   if _rmb_context_origin.len!=2 { return false }
   if !held || !_right_look_allowed() {
      _rmb_context_origin=[]
      _rmb_hold_ns=0
      return false
   }
   if now-_rmb_hold_ns<_RMB_LOOK_HOLD_NS { return false }
   def origin=_rmb_context_origin
   _begin_rmb_look(_MOUSE_RIGHT)
   _look_absolute_pos=origin
   true
}

fn _focus_scene_view(int button,list origin) bool {
   _begin_rmb_look(button)
   _viewport_fly=true
   _focus_look_suspended=false
   _look_absolute_pos=origin
   _invalidate_chrome_frame(2)
   true
}

fn _release_scene_focus() bool {
   _focus_look_suspended=true
   _cursor_lock_enabled=false
   _flush_rmb_delta()
   _stop_rmb_look("escape scene focus")
   _clear_camera_input_state()
   ;; No eased lens changes or stale camera-array velocity after Escape.
   _cam_fov_target,_cam_fov_eased=-1.0,-1.0
   ;; The practice lens includes ADS zoom, recoil and sprint. Keep the
   ;; user setting independent when the pause menu releases capture.
   if !_practice() { _cam_fov_user=_cam_fov }
   _sync_camera_state_to_arrays()
   _sync_cursor_state("scene pointer restored")
   _invalidate_chrome_frame(2)
   true
}

fn _begin_rmb_look(int button=_MOUSE_RIGHT) bool {
   if asset_preview.active() { return false }
   _clear_pending_left_look()
   _look_button=button
   _rmb_context_origin=[]
   _rmb_hold_ns=0
   _viewport_context_request=[]
   _viewport_fly=false
   _rmb_look_active=true
   gui.clear_focus(true)
   if button==_MOUSE_LEFT { _lmb_gui_owned=true gui.suppress_mouse_clicks(1,true) }
   skip_mouse_frames=0
   _clear_camera_input_state()
   _mouse_delta_suppress_until_ns=0
   _mouse_look_raw_until_ns=0
   _rmb_dx_smooth,_rmb_dy_smooth=0.0,0.0
   _look_absolute_pos=_cursor_xy_view()
   _sync_cursor_state("rmb look start")
   true
}

fn _app_handle_mouse_pos(data, gui_on_event) {
   if _lmb_look_origin.len==2 && is_dict(data) && !_camera_relative_motion(data) {
      if !_left_look_allowed() { _clear_pending_left_look() }
      else {
         def delta=_rmb_drag_delta(_lmb_look_origin,_event_mouse_xy_view(data),gui.scale())
         if delta.len==2 {
            _focus_scene_view(_MOUSE_LEFT,_event_mouse_xy_view(data))
            _mouse_dx_acc=float(delta[0])
            _mouse_dy_acc=float(delta[1])
            return
         }
      }
   }
   if _rmb_context_origin.len==2 && is_dict(data) && !_camera_relative_motion(data) {
      if !_right_look_allowed() {
         _rmb_context_origin=[]
      } else {
         def delta=_rmb_drag_delta(_rmb_context_origin,_event_mouse_xy_view(data),gui.scale())
         if delta.len==2 {
            if _active_scene_valid() {
               _begin_rmb_look()
               _look_absolute_pos=_event_mouse_xy_view(data)
               _mouse_dx_acc=float(delta[0])
               _mouse_dy_acc=float(delta[1])
            } else { _rmb_context_origin=[] }
            return
         }
      }
   }
   if is_dict(data) && !_camera_relative_motion(data) && !_rmb_look_active {
      _edit_pointer=_event_mouse_xy_view(data)
      def hover=gui_on_event ? _orientation_at(float(_edit_pointer[0]),float(_edit_pointer[1])) : ""
      if hover!=_orientation_hover { _orientation_hover=hover _invalidate_chrome_frame(1) }
   }
   if _scene_loading_input_guard_active() {
      _release_scene_loading_input("scene load mouse move")
      return
   }
   if _edit_pointer_move(data) { return }
   if _scene_drag_active {
      ;; Gizmo dragging is screen-space/absolute.  Do not feed raw/relative
      ;; mouse events into it: on X11/Wayland those events can carry virtual
      ;; cursor coordinates from captured look, which makes the gizmo jump or
      ;; jitter when the editor (F1) is open.
      if _camera_relative_motion(data) {
         def _discard_drag_rel_trace = _app_input_trace(
            "drag dropped relative-event x=" + to_str(data.get("x", 0.0)) +
            " y=" + to_str(data.get("y", 0.0)) +
            " dx=" + to_str(data.get("dx", 0.0)) +
            " dy=" + to_str(data.get("dy", 0.0)) +
            " raw=" + to_str(data.get("raw", false))
         )
         _clear_mouse_look_state()
         return
      }
      def pos = _event_mouse_xy_view(data)
      def _discard_drag = _scene_drag_update(float(pos.get(0, 0.0)), float(pos.get(1, 0.0)))
      _clear_mouse_look_state()
      return
   }
   if skip_mouse_frames > 0 || ticks() < _mouse_delta_suppress_until_ns {
      _clear_mouse_look_state()
      return
   }
   def focus_mouse_look = _focused_scene_look_active()
   ;; Prefer relative motion during capture. Absolute-only backends use an
   ;; anchored position difference; concurrent absolute notifications from a
   ;; working relative source must not count twice.
   mut gui_blocks_look = false
   if !_rmb_look_active {
      def mp_for_hit = _event_mouse_xy_view(data)
      gui_blocks_look = gui_on_event && gui.hit_test(float(mp_for_hit.get(0, 0.0)), float(mp_for_hit.get(1, 0.0)))
   }
   def viewport_free_look = (_cursor_lock_enabled || focus_mouse_look) && !gui_blocks_look &&
   !_gui_enabled_now() && !_gui_visible && _pointer_window_available() && !_middle_mouse_active
   def captured_look = _rmb_look_active || viewport_free_look
   if !_term_open && captured_look {
      if !is_dict(data) { return }
      def relative_ev=_camera_relative_motion(data)
      mut f64 mdx=float(data.get("dx",0.0)),mdy=float(data.get("dy",0.0))
      if !relative_ev {
         if !data.contains("x") || !data.contains("y") { return }
         def xy=_event_mouse_xy_view(data)
         def prev=_look_absolute_pos
         _look_absolute_pos=xy
         if prev.len!=2 { return }
         ;; A relative source wins while active; continue anchoring absolute
         ;; positions so a backend which loses its lock can fall back without
         ;; a large jump or a permanently dead absolute camera.
         if (_mouse_look_last_source=="raw" || _mouse_look_last_source=="fallback") &&
         (!_camera_interactive_enabled() || ticks()-_mouse_look_last_event_ns<250000000) { return }
         mdx=float(xy[0])-float(prev[0])
         mdy=float(xy[1])-float(prev[1])
         _mouse_look_last_source="absolute"
         _mouse_look_last_event_ns=ticks()
      } elif !_mouse_look_accept_event(data,captured_look) { return }
      def f64 dead = float(ui_profile.env_int_cached("NY_UI_MOUSE_LOOK_DEADZONE_MILLI", 0, 0, 1000)) / 1000.0
      if float(abs(float(mdx))) <= dead { mdx = 0.0 }
      if float(abs(float(mdy))) <= dead { mdy = 0.0 }
      def max_delta = _camera_mouse_delta_limit()
      mdx, mdy = float(clamp(mdx, 0.0 - max_delta, max_delta)), float(clamp(mdy, 0.0 - max_delta, max_delta))
      if mdx == 0.0 && mdy == 0.0 { return }
      if abs(mdx)+abs(mdy)>=1.0 { gamepad.keyboard() }
      _mouse_dx_acc += mdx
      _mouse_dy_acc += mdy
      def _discard_input_trace = _app_input_trace(
         "look event dx=" + to_str(mdx) +
         " dy=" + to_str(mdy) +
         " acc=(" + to_str(_mouse_dx_acc) + "," + to_str(_mouse_dy_acc) + ")" +
         " rel=" + to_str(relative_ev) +
         " raw=" + to_str(bool(data.get("raw", false))) +
         " rmb=" + to_str(_rmb_look_active) +
         " lock=" + to_str(_cursor_lock_enabled) +
         " focus=" + to_str(focus_mouse_look) +
         " free=" + to_str(viewport_free_look) +
         " gui_event=" + to_str(gui_on_event))
   } elif gui_on_event {
      def _discard_clear_mouse = _clear_mouse_look_state()
   }
   return
}

fn _middle_mouse_scroll_suppressed() bool {
   _middle_mouse_active || mouse_down(_app_win, _MOUSE_MIDDLE) || ticks() < _middle_mouse_suppress_scroll_until_ns
}

fn _pad_look_apply(dict sim,f64 power) {
   "Adds the stick's degrees (from _pad_play) as camera mouse units. A
   magnifying scope still slows the stick by its power ; the stick's own
   trigger slowdown replaces the mouse aim curve."
   def f64 yaw=float(sim.get("pad_yaw",0.0)),pitch=float(sim.get("pad_pitch",0.0))
   sim["pad_yaw"]=0.0 sim["pad_pitch"]=0.0
   if yaw==0.0 && pitch==0.0 { return }
   def f64 gain=max(0.00001,float(sim.get("sens",_sens))*float(sim.get("rmb_sens_mul",1.0)))
   def f64 scope=max(1.0,power)
   sim["dx"]=float(sim["dx"])+yaw/scope/gain
   sim["dy"]=float(sim["dy"])+pitch/scope/gain
}

fn _mouse_look_accept_event(dict data, bool captured_look) bool {
   if !captured_look { return false }
   def has_dx = data.contains("dx") || data.contains("dy")
   if !has_dx { return false }
   def now = ticks()
   def is_raw = bool(data.get("raw", false))
   def is_relative = _camera_relative_motion(data)
   if !is_relative { return false }
   if _camera_interactive_enabled() && abs(float(data.get("dx",0.0)))<=0.000001 &&
   abs(float(data.get("dy",0.0)))<=0.000001 { return false }
   ;; Pick one mouse source per capture session.  X11/Wayland can emit both raw
   ;; relative events and cursor-warp fallback events around the same frame.  Even
   ;; if each event is valid alone, alternating sources makes yaw/pitch jitter.
   ;; Once raw motion is observed, ignore fallback motion briefly.  If raw never
   ;; arrives, fallback remains usable.
   if is_raw {
      ;; Do not erase movement already accepted before native raw capture
      ;; became available. Subsequent duplicate fallback events are ignored.
      if !_camera_interactive_enabled() && _mouse_look_last_source == "fallback" && total_frames == _mouse_look_last_frame {
         _mouse_dx_acc = 0.0
         _mouse_dy_acc = 0.0
      }
      _mouse_look_raw_until_ns = now + 250000000
      _mouse_look_last_source = "raw"
   } elif now < _mouse_look_raw_until_ns {
      return false
   } else {
      _mouse_look_last_source = "fallback"
   }
   ;; Drop duplicate zero/near-zero transition noise from cursor mode changes.
   if total_frames == _mouse_look_last_frame && now - _mouse_look_last_event_ns < 1000000 {
      def f64 dx = abs(float(data.get("dx", 0.0)))
      def f64 dy = abs(float(data.get("dy", 0.0)))
      if dx < 0.001 && dy < 0.001 { return false }
   }
   _mouse_look_last_frame = total_frames
   _mouse_look_last_event_ns = now
   true
}

fn _suppress_mouse_deltas(int ns) any {
   _mouse_delta_suppress_until_ns = ticks() + ns
   _clear_mouse_look_state()
}

fn _refresh_navigation_radius() {
   if !_orbit_radius_dirty || !_camera_interactive_enabled() { return }
   ;; Re-anchor after free flight/looking. Preserve radius during orbit, pan
   ;; and repeated dolly so those operations retain one stable focus plane.
   mut bounds=[]
   def idx=viewer_hierarchy.selected_part()
   if idx>=0 && !_scene_selected {
      bounds=mesh_selection.group_bounds(active_scene,_active_scene_model_matrix(),viewer_hierarchy.selected_parts())
   }
   if bounds.len!=6 { bounds=_scene_selection_bounds() }
   if bounds.len==6 {
      def center=[(float(bounds[0])+float(bounds[3]))*0.5,(float(bounds[1])+float(bounds[4]))*0.5,(float(bounds[2])+float(bounds[5]))*0.5]
      _orbit_radius=navigation.focus_radius(camthreed,center,_orbit_radius)
   }
   _orbit_radius_dirty=false
}

fn _start_viewport_navigation(int button,f64 x,f64 y,bool pan) bool {
   _middle_mouse_start()
   _nav_button=button
   if button==_MOUSE_LEFT { _lmb_gui_owned=true gui.suppress_mouse_clicks(1,true) }
   gui.clear_focus(true)
   _sync_camera_state_to_arrays()
   _refresh_navigation_radius()
   _nav_drag=navigation.begin(camthreed,x,y,_orbit_radius,pan,_shot_roll)
   true
}

fn _middle_mouse_start() bool {
   _middle_mouse_active = true
   _middle_mouse_suppress_scroll_until_ns = ticks() + _MIDDLE_SCROLL_SUPPRESS_NS
   _suppress_mouse_deltas(_CURSOR_TRANSITION_SUPPRESS_NS)
   if _scene_drag_active {
      def _discard_drag = _scene_drag_end()
   }
   _rmb_look_active = false
   _viewport_fly=false
   _clear_pending_left_look()
   _rmb_context_origin=[]
   skip_mouse_frames = 0
   _clear_camera_input_state()
   _sync_cursor_state("middle mouse guard start")
   true
}

fn _middle_mouse_stop() bool {
   if !_middle_mouse_active { return false }
   _middle_mouse_active = false
   _nav_drag = {}
   _middle_mouse_suppress_scroll_until_ns = _camera_interactive_enabled() ? 0 : ticks() + _MIDDLE_SCROLL_SUPPRESS_NS
   _suppress_mouse_deltas(_CURSOR_TRANSITION_SUPPRESS_NS)
   skip_mouse_frames = 2
   _clear_mouse_look_state()
   _sync_cursor_state("middle mouse guard stop")
   true
}

fn _app_handle_mouse_button_pressed(data, gui_enabled_frame, gui_event_consumed) bool {
   _pointer_inside = true
   def b = int(data.get("button", -1))
   if !gui_event_consumed && !gui_enabled_frame && !_term_open && !_overlay_open() &&
   (_cursor_lock_enabled || _focused_scene_look_active() || _viewport_fly) && _ui_scene_visible() &&
   is_dict(active_scene) && active_scene.get("play_view",false) && active_scene.get("physics",{}).get("walk",false) {
      if (b==_MOUSE_LEFT || b==_MOUSE_RIGHT) &&
      (active_scene["physics"].get("wheel",{}).get("open",false) || active_scene["physics"].get("wheel_release",false)) {
         def physics=active_scene["physics"]
         physics["trigger"]=false
         if physics.contains("drill") { physics["drill"]["buffer"]=0.0 }
         _block_mine_input(physics)
         return true
      }
      if b==_MOUSE_MIDDLE && _mine_active(active_scene["physics"]) {
         _pick_pending=true
         return true
      }
      if b==_MOUSE_RIGHT && active_scene["physics"].get("inspect",{}).get("blocks",false) {
         _inspect_toggle(active_scene["physics"])
         return true
      }
      if b==_MOUSE_RIGHT {
         _aim_held=true
         _rmb_context_origin=[]
         _rmb_hold_ns=0
         return true
      }
      if b==_MOUSE_LEFT && _practice() {
         def physics=active_scene["physics"]
         if physics.get("inspect",{}).get("open",false) {
            def pick=game.inspect_pick(physics)
            _apply_inspection(physics,pick)
            return true
         }
         physics["trigger"]=true
         return true
      }
   }
   if _rmb_look_active || _middle_mouse_active {
      if b==_MOUSE_LEFT { _lmb_gui_owned=true gui.suppress_mouse_clicks(1,true) }
      return true
   }
   if b!=_MOUSE_LEFT { _clear_pending_left_look() }
   if _viewport_context_request.len>0 { _viewport_context_request=[] return true }
   if b!=_MOUSE_RIGHT { _rmb_context_origin=[] }
   if _scene_loading_input_guard_active() {
      _release_scene_loading_input("scene load mouse press")
      return true
   }
   def pos = _event_mouse_xy_view(data)
   _edit_pointer=pos
   def mx = float(pos.get(0, 0.0))
   def my = float(pos.get(1, 0.0))
   if _scene_drag_active && _scene_drag_state.get("modal",false) {
      if b==_MOUSE_LEFT { _lmb_gui_owned=true gui.suppress_mouse_clicks(1,true) }
      return _edit_pointer_down(b,mx,my,false)
   }
   if gui_enabled_frame && !_term_open && (b==3 || b==4) &&
   file_panel.pointer_nav(b,mx,my,gui.top_window_at(mx,my)) {
      _invalidate_chrome_frame(2)
      return true
   }
   mut gui_under_mouse = false
   if gui_enabled_frame {
      gui_under_mouse = gui.hit_test(mx, my)
   }
   def gui_mouse_now = gui_enabled_frame &&
   (gui_event_consumed || gui_under_mouse || gui.any_popup_open() || gui.drag_active() || (gui.mouse_down() && gui.active_id()!=""))
   def editor_scene_tools = _scene_editor_tools_enabled() && is_dict(active_scene) && show_scene && !asset_preview.active()
   def viewport_hit=!gui_mouse_now && !asset_preview.active() && ui_selection.selection_rect_contains(_loading_viewport(_win_w,_win_h),mx,my)
   def alt=(int(data.get("mod",data.get("mods",0))) & MOD_ALT)!=0 || key_down(_app_win,uin.KEY_LEFT_ALT) || key_down(_app_win,uin.KEY_RIGHT_ALT)
   if !_term_open && viewport_hit && _active_scene_valid() && !_scene_drag_active && !_mesh_active() && !_pose_active() &&
   (b==_MOUSE_MIDDLE || (b==_MOUSE_LEFT && alt)) {
      return _start_viewport_navigation(b,mx,my,b==_MOUSE_MIDDLE && !alt)
   }
   if gui_enabled_frame && b==_MOUSE_LEFT && !gui_mouse_now && !gui.any_popup_open() {
      def direction=_orientation_at(mx,my)
      if direction=="orbit" {
         if !_scene_drag_active && !_mesh_active() && !_pose_active() {
            return _start_viewport_navigation(b,mx,my,false)
         }
         return true
      }
      if direction=="projection" {
         _set_projection_mode(!is_ortho)
         _invalidate_chrome_frame(3)
         _lmb_gui_owned=true
         gui.suppress_mouse_clicks(1,true)
         return true
      }
      if direction.len>0 && direction!="orbit" {
         if _set_view_direction(direction) {
            _lmb_gui_owned=true
            gui.suppress_mouse_clicks(1,true)
         }
         return true
      }
   }
   if !_term_open && editor_scene_tools && !gui.any_popup_open() && (!passes.active() || b==_MOUSE_MIDDLE) && _edit_pointer_down(b,mx,my,gui_mouse_now) { return true }
   ;; World gizmo pick must win before the selection overlay/GUI consumes the
   ;; click.  The Y handle often projects over the overlay region; checking the
   ;; overlay first makes the click change mode or free-drag instead of starting
   ;; a locked Y-axis drag.
   if !_term_open && editor_scene_tools && !passes.active() && !gui_mouse_now && !gui.any_popup_open() && !_pose_active() && !_mesh_active() && b == _MOUSE_LEFT && (_scene_selected || (_gui_show_editor && viewer_hierarchy.selected_part()>=0)) {
      _ui_update_projection_fast()
      def pick = _scene_world_gizmo_pick(mx, my)
      def _discard_pick_trace = _app_input_trace(
         "pick press x=" + to_str(mx) + " y=" + to_str(my) +
         " hit=" + to_str(pick.get("hit", false)) +
         " axis=" + to_str(pick.get("axis", 0)) +
         " mode=" + to_str(pick.get("mode", _gizmo_mode)) +
         " dist2=" + to_str(pick.get("dist2", -1.0)) +
         " gui_under=" + to_str(gui_under_mouse) +
         " gui_wants=" + to_str(gui_mouse_now)
      )
      if bool(pick.get("hit", false)) {
         def _discard_begin = _scene_drag_begin(mx, my, pick)
         skip_mouse_frames = _scene_drag_active ? 0 : 2
         _sync_cursor_state("scene gizmo drag")
         return true
      }
   }
   mut overlay_mouse = false
   if !_term_open && !asset_preview.active() && !passes.active() && !gui_mouse_now && !gui.any_popup_open() && b == _MOUSE_LEFT && _scene_selected && _scene_selection_rect {
      overlay_mouse = _selection_overlay_handle_click(mx, my)
   }
   if overlay_mouse {
      _sync_cursor_state("selection overlay")
      return true
   }
   def gui_mouse = overlay_mouse || gui_mouse_now
   def gui_blocks_viewport_rmb = overlay_mouse || gui_under_mouse || gui_event_consumed || _scene_drag_active ||
   (gui_enabled_frame && (gui.any_popup_open() || gui.drag_active() || (gui.mouse_down() && gui.active_id()!="")))
   if !_term_open && b == _MOUSE_MIDDLE {
      _middle_mouse_suppress_scroll_until_ns = ticks() + _MIDDLE_SCROLL_SUPPRESS_NS
      if viewport_hit && is_dict(active_scene) && show_scene { return _start_viewport_navigation(b,mx,my,true) }
      return gui_mouse
   }
   if !_term_open && !gui_blocks_viewport_rmb && b == _MOUSE_RIGHT && _gui_show_editor && gui_enabled_frame && viewport_hit {
      ;; A short stationary click opens a menu; hold, drag or fly key
      ;; enters temporary capture. Releasing RMB restores the cursor.
      gui.clear_focus(true)
      _rmb_context_origin=[mx,my]
      _rmb_hold_ns=ticks()
      return true
   }
   if !_term_open && !gui_blocks_viewport_rmb && b == _MOUSE_RIGHT && _active_scene_valid() {
      return _begin_rmb_look()
   }
   if !_term_open && viewport_hit && b==_MOUSE_LEFT && _active_scene_valid() && !_gui_show_editor && !ui_profile.replay_enabled() {
      return _queue_left_look(mx,my)
   }
   if !_term_open && !gui_mouse && editor_scene_tools && !passes.active() && b==_MOUSE_LEFT && _active_scene_valid() {
      ;; Studio primary input selects or manipulates the scene. Never
      ;; latch a fly camera, even after a long hold or ordinary drag.
      if viewport_hit && !ui_profile.replay_enabled() { _lmb_gui_owned=true gui.suppress_mouse_clicks(1,true) }
      return _select_viewport_click(mx,my,gui_enabled_frame)
   }
   false
}

fn _select_viewport_click(f64 mx,f64 my,bool gui_enabled_frame) bool {
   if !_active_scene_valid() || passes.active() { return false }
   gui.clear_focus(true)
   if _gui_show_editor && gui_enabled_frame && !ui_profile.replay_enabled() {
      _ui_update_projection_fast()
      def detail_hit=mesh_selection.pick_detail(active_scene,rmat.mat4_mul(M_VP,_active_scene_model_matrix()),float(_win_w),float(_win_h),mx,my)
      def part=int(detail_hit.get("part",-1))
      if part>=0 && viewer_hierarchy.select_viewport_part(active_scene,part,_move_shift || _move_ctrl || (gui.input_mods() & (uin.MOD_SHIFT|uin.MOD_CONTROL))!=0) {
         _viewport_pick_method=to_str(detail_hit.get("method",""))
         _gui_editor_tab=1
         _scene_selected=false
      } else {
         viewer_hierarchy.selection_clear(active_scene)
         _viewport_pick_method=""
         _scene_selected=false
         _selection_overlay_clear_rects()
      }
   } else { _scene_selected=true }
   _scene_selection_rect=true
   _scene_selection_bounds_cache_update()
   _scene_edit_redraw(2)
   _sync_cursor_state("scene select")
   true
}

fn _finish_left_gui_ownership() {
   if !_lmb_gui_owned { return }
   _lmb_gui_owned=false
   gui.finish_suppressed_primary()
}

fn _app_handle_mouse_button_released(data) {
   def b = int(data.get("button", -1))
   if b==_MOUSE_RIGHT && _aim_held { _aim_held=false return }
   if b==_MOUSE_LEFT { _finish_left_gui_ownership() }
   if _scene_loading_input_guard_active() {
      _release_scene_loading_input("scene load mouse release")
      return
   }
   if _rmb_look_active {
      if _viewport_fly { return }
      if b==_look_button {
         _flush_rmb_delta()
         _stop_rmb_look("held camera look release")
      }
      return
   }
   if _lmb_look_origin.len==2 {
      ;; A stray release of another button cannot end a primary gesture.
      if b!=_MOUSE_LEFT { return }
      def origin=_lmb_look_origin
      def allowed=_left_look_allowed() && !bool(data.get("touch_cancel",false))
      def held_long=ticks()-_lmb_hold_ns>=_LMB_LOOK_HOLD_NS
      _clear_pending_left_look()
      if allowed {
         def pos=data.contains("x") && data.contains("y") ? _event_mouse_xy_view(data) : origin
         ;; Press/release in one event batch still distinguish a drag.
         def delta=_rmb_drag_delta(origin,pos,gui.scale())
         if delta.len==2 {
            _focus_scene_view(_MOUSE_LEFT,pos)
            _mouse_dx_acc=float(delta[0])
            _mouse_dy_acc=float(delta[1])
            _flush_rmb_delta()
            _finish_left_gui_ownership()
         } elif !(_gui_enabled_now() && gui.hit_test(float(pos[0]),float(pos[1]))) {
            if !held_long && _gui_show_editor { _select_viewport_click(float(origin[0]),float(origin[1]),true) }
            _focus_scene_view(_MOUSE_LEFT,pos)
            _finish_left_gui_ownership()
         }
      }
      return
   }
   if _middle_mouse_active {
      if b==_nav_button {
         if data.contains("x") && data.contains("y") && !data.get("touch_cancel",false) { _edit_pointer_move(data) }
         _middle_mouse_stop()
      }
      return
   }
   if b == _MOUSE_LEFT && _mesh_active() && mesh_tool.handle_dragging(mesh_tool.session(active_scene)) {
      mesh_tool.finish(mesh_tool.session(active_scene),false)
      preview.invalidate_geometry()
      detail.invalidate_irradiance()
      _static_world_redraw(2)
      return
   }
   if b == _MOUSE_LEFT && _pose_active() {
      def p = active_scene.get("pose_layer")
      if p.get("drag",{}).contains("start") && !p.get("drag").get("modal",false) { _pose_end(p,false) return }
   }
   if b == _MOUSE_MIDDLE {
      def _discard_middle = _middle_mouse_stop()
      return
   }
   if b == _MOUSE_LEFT && _scene_drag_active {
      def _discard_drag = _scene_drag_end()
      skip_mouse_frames = 2
      _sync_cursor_state("scene drag stop")
      return
   }
   if b == _MOUSE_RIGHT {
      if _viewport_fly { return }
      if _rmb_context_origin.len==2 {
         def origin=_rmb_context_origin
         def held_long=ticks()-_rmb_hold_ns>=_RMB_LOOK_HOLD_NS
         def allowed=_right_look_allowed() && !bool(data.get("touch_cancel",false))
         _rmb_context_origin=[]
         _rmb_hold_ns=0
         def pos=data.contains("x") && data.contains("y") ? _event_mouse_xy_view(data) : origin
         def delta=_rmb_drag_delta(origin,pos,gui.scale())
         if allowed && delta.len==2 {
            _begin_rmb_look(_MOUSE_RIGHT)
            _mouse_dx_acc=float(delta[0])
            _mouse_dy_acc=float(delta[1])
            _flush_rmb_delta()
            _stop_rmb_look("right release-only drag")
         } elif allowed && !held_long {
            _viewport_context_request=origin
            _invalidate_chrome_frame(2)
         }
      } else {
         _flush_rmb_delta()
         _stop_rmb_look("rmb look stop")
      }
   }
}

fn _flush_rmb_delta() bool {
   ;; Input can press, move and release between two frames. Apply the last
   ;; accepted motion before tearing down capture instead of dropping it.
   if !_rmb_look_active || skip_mouse_frames>0 { return false }
   def live=_camera_interactive_enabled()
   def alpha=float(ui_profile.env_int_cached("NY_UI_MOUSE_LOOK_SMOOTH_PCT",100,0,100))/100.0
   if abs(_mouse_dx_acc)<=0.0001 && abs(_mouse_dy_acc)<=0.0001 &&
   (!live || (abs(_rmb_dx_smooth)<=0.0001 && abs(_rmb_dy_smooth)<=0.0001)) { return false }
   def state={"dt":max(0.001,_camera_sim_dt_smooth),"dx":_mouse_dx_acc,"dy":_mouse_dy_acc,
      "rmb_look_active":true,"yaw":_h_yaw,"pitch":_h_pch,
      "target_yaw":_target_yaw,"target_pitch":_target_pch,
      "sens":_sens,"rmb_sens_mul":_rmb_look_sens_mul,
      "pitch_min":_p_min,"pitch_max":_p_max,
      "rmb_dx_smooth":_rmb_dx_smooth,"rmb_dy_smooth":_rmb_dy_smooth,
      "look_smooth_alpha":alpha}
   if live {
      state["editor_navigation"]=true
      ;; Commit accepted pending pixels before releasing ownership. No
      ;; residual smoothing can continue turning the restored GUI pointer.
      if alpha>0.0 { state["look_smooth_alpha"]=1.0 }
   }
   def result=camera.simulate_frame_state(state)
   _mouse_dx_acc,_mouse_dy_acc=0.0,0.0
   _rmb_dx_smooth,_rmb_dy_smooth=0.0,0.0
   if !bool(result.get("look_applied",false)) { return false }
   _h_yaw=float(result["yaw"])
   _h_pch=float(result["pitch"])
   _target_yaw,_target_pch=_h_yaw,_h_pch
   if live { _orbit_radius_dirty=true }
   _leave_saved_view()
   _sync_camera_state_to_arrays()
   _proj_dirty=true
   _static_world_redraw(2)
   true
}

fn _stop_rmb_look(str reason) bool {
   _clear_pending_left_look()
   if !_rmb_look_active { _viewport_fly=false return false }
   if _viewport_fly { _focus_look_suspended=true }
   _viewport_fly=false
   _rmb_look_active = false
   skip_mouse_frames = max(skip_mouse_frames,2)
   _clear_camera_input_state()
   _sync_camera_state_to_arrays()
   _mouse_look_raw_until_ns = 0
   _suppress_mouse_deltas(_CURSOR_TRANSITION_SUPPRESS_NS)
   _sync_cursor_state(reason)
   true
}

fn _reconcile_rmb_look(bool held,bool allowed) bool {
   if _rmb_look_active && (!held || !allowed) { return _stop_rmb_look("camera capture released") }
   false
}

fn _app_reconcile_pointer() {
   if !_app_win || ui_profile.headless_enabled() { return }
   ;; Poll only while a temporary grab is active. A release can be lost when
   ;; the compositor cancels a grab, a popup opens, or focus changes mid-drag.
   if _rmb_context_origin.len>0 { _advance_right_look(mouse_down(_app_win,_MOUSE_RIGHT),ticks()) }
   if _lmb_look_origin.len==2 { _advance_left_look(mouse_down(_app_win,_MOUSE_LEFT),ticks()) }
   if _rmb_look_active {
      def allowed=_pointer_window_available() && _ui_scene_visible() && !_term_open &&
      !_scene_loading_input_guard_active() && !(_gui_enabled_now() && gui.any_popup_open())
      _reconcile_rmb_look(_viewport_fly || mouse_down(_app_win,_look_button),allowed)
   }
   if _middle_mouse_active && (!mouse_down(_app_win,_nav_button) || !_pointer_window_available() || gui.any_popup_open()) { _middle_mouse_stop() }
   def desired=_desired_cursor_mode()
   if desired!=_intended_cursor_mode { _sync_cursor_state("pointer ownership changed") }
}

fn _app_release_pointer_ownership(reason="pointer release") {
   if _mesh_active() { mesh_tool.finish(mesh_tool.session(active_scene),true) }
   if _scene_drag_active && _scene_drag_state.get("modal",false) { _=_scene_drag_cancel() }
   else { _=_scene_drag_end() }
   _clear_camera_input_state()
   if is_list(camthreed) && camthreed.len>=20 { _sync_camera_state_to_arrays() }
   if _viewport_fly { _focus_look_suspended=true }
   _rmb_look_active = false
   _viewport_fly=false
   _clear_pending_left_look()
   _rmb_context_origin=[]
   _viewport_context_request=[]
   _orientation_hover=""
   _middle_mouse_active = false
   _nav_drag = {}
   _mouse_look_raw_until_ns = 0
   _middle_mouse_suppress_scroll_until_ns = 0
   _mouse_delta_suppress_until_ns = ticks() + _CURSOR_TRANSITION_SUPPRESS_NS
   _hotkey_f1_down = false
   _hotkey_f3_down = false
   if _app_win && !ui_profile.headless_enabled() {
      _intended_cursor_mode = CURSOR_NORMAL
      set_cursor_mode(_app_win, CURSOR_NORMAL)
      gui._invalidate_cursor_shape()
   }
}

fn _app_handle_focus_out() {
   game.communication(0,false,0.0)
   pausemenu.cancel_pointer()
   _app_release_pointer_ownership("focus out")
}

fn _app_handle_focus_in() {
   skip_mouse_frames = 3
   _suppress_mouse_deltas(_CURSOR_TRANSITION_SUPPRESS_NS)
   ;; Re-sync F1 hotkey state: focus-out clears _hotkey_f1_down, so if the user
   ;; is still holding F1 when focus returns we must mark it as down to prevent
   ;; the next _app_poll_f1_hotkey from treating it as a fresh press and
   ;; toggling the editor closed.
   if key_down(_app_win, _KEY_EDITOR) { _hotkey_f1_down = true }
   if key_down(_app_win, uin.KEY_F3) { _hotkey_f3_down = true }
   camera.reset_motion(camthreed)
   _sync_cursor_state("focus in")
}

fn _app_handle_mouse_leave() {
   _pointer_inside = false
   _app_release_pointer_ownership("mouse leave")
}

fn _app_handle_mouse_enter() {
   _pointer_inside = true
   skip_mouse_frames = 3
   _suppress_mouse_deltas(_CURSOR_TRANSITION_SUPPRESS_NS)
   ;; Hovering into a window must not steal keyboard focus from another app.
   gui._invalidate_cursor_shape()
   _sync_cursor_state("mouse enter")
}

fn _app_handle_scroll(data, gui_enabled_frame, gui_event_consumed=false) {
   if _scene_loading_input_guard_active() {
      _release_scene_loading_input("scene load scroll")
      return
   }
   if _mesh_active() && mesh_tool.dragging(mesh_tool.session(active_scene)) { return }
   if _middle_mouse_scroll_suppressed() {
      return
   }
   if _scene_drag_active {
      ;; A gizmo axis/translate drag is in progress.  Touchpads emit scroll
      ;; events alongside two-finger drags, and letting those change camera
      ;; FOV/zoom mid-drag shifts the view/projection used by the axis ray
      ;; solve, which looks like the Y-axis drag also "scrolling"/zooming.
      return
   }
   def dy = float(data.get("dy", 0.0))
   if keyguide.is_open() { return }
   if _practice() && !gui_event_consumed && (_cursor_lock_enabled || _focused_scene_look_active()) {
      def physics=active_scene["physics"]
      if physics.get("driving",false) {
         if !physics.get("garage",false) && !_overlay_open() {
            physics["camera_scroll"]=float(physics.get("camera_scroll",0.0))+clamp(dy,-1.0,1.0)
         }
         return
      }
      if !physics.get("fall",{}).get("arena",0) {
         ;; Coalesce wheel ticks before the next simulation frame.
         def drill=physics.get("drill",{})
         if int(drill.get("mode",-1))==10 && int(drill.get("carry",0))>0 {
            drill["reach_goal"]=clamp(float(drill.get("reach_goal",2.35))+0.32*dy,1.1,6.5)
            return
         }
         ;; One wheel notch is one slot. A notch can arrive as several
         ;; events (Wayland axis, discrete and value120 each flush on old
         ;; seats) or as a 3-line delta, so each event counts at most one
         ;; step and a same-direction repeat within 25 ms is the same notch.
         ;; Touchpad fractions still add up.
         if abs(dy)<0.000001 { return }
         def int now_ns=ticks()
         def f64 step=dy>1.0 ? 1.0 : (dy< -1.0 ? -1.0 : dy)
         def bool same_dir=(step>0.0)==(float(physics.get("cycle_last_dir",0.0))>0.0)
         if abs(step)>=1.0 && same_dir && now_ns-int(physics.get("cycle_last_ns",0))<25000000 { return }
         if abs(step)>=1.0 { physics["cycle_last_ns"]=now_ns physics["cycle_last_dir"]=step physics["cycle_remainder"]=0.0 }
         def f64 delta=float(physics.get("cycle_remainder",0.0))-step
         def int notches=int(delta)
         physics["cycle_remainder"]=delta-float(notches)
         if notches!=0 {
            physics["cycle_steps"]=(physics.get("action","")=="cycle" ? int(physics.get("cycle_steps",0)) : 0)+notches
            physics["action"]="cycle"
         }
      }
      return
   }
   mut scroll_over_gui = gui_event_consumed
   if gui_enabled_frame {
      def pos = _event_mouse_xy_view(data)
      scroll_over_gui = scroll_over_gui || gui.hit_test(float(pos.get(0, 0.0)), float(pos.get(1, 0.0)))
   }
   def camera_scroll = !_term_open && !asset_preview.active() && !(gui_enabled_frame && gui.any_popup_open()) && (_rmb_look_active || !gui_enabled_frame || !scroll_over_gui)
   if camera_scroll && abs(dy)>0.000001 { _leave_saved_view() }
   if camera_scroll && is_ortho {
      _ortho_zoom = clamp(_ortho_zoom * exp(0.0-dy*0.085), 0.01, 10000.0)
      _proj_dirty = true
   }
   elif camera_scroll && _camera_interactive_enabled() && !ui_profile.env_present_cached("NY_UI_ZOOM_EASE") {
      ;; Editor wheel zoom is a distance change, not lens distortion.
      ;; Preserve the old FOV path for capture/replay and explicit easing
      ;; overrides. Keep the same focus plane through consecutive notches.
      if abs(dy)<=0.000001 { return }
      if _rmb_look_active { _flush_rmb_delta() }
      _sync_camera_state_to_arrays()
      _refresh_navigation_radius()
      def view=navigation.dolly(camthreed,_orbit_radius,dy,0.12,max(0.05,2.0*_shot_near))
      if view.len==6 {
         _orbit_radius=float(view[5])
         _orbit_radius_dirty=false
         ;; Dolly is a discrete spatial command, not a velocity reset:
         ;; a held fly direction should continue through a wheel notch.
         _cam_px,_cam_py,_cam_pz=float(view[0]),float(view[1]),float(view[2])
         _cam_fov_target,_cam_fov_eased=-1.0,-1.0
         _sync_camera_state_to_arrays()
         _proj_dirty=true
         _static_world_redraw(2)
      }
   }
   elif camera_scroll {
      ;; Zoom is multiplicative (each notch scales the field of view by the same
      ;; ratio, so it feels alike at 20 and 90 degrees) and eases toward its
      ;; target in _app_ease_camera_zoom instead of jumping 5 degrees.
      ;; NY_UI_ZOOM_EASE=0 applies it at once.
      def base = _cam_fov_target > 0.0 ? _cam_fov_target : _cam_fov
      _cam_fov_target = clamp(base * exp(0.0 - dy * 0.085), 15.0, 120.0)
      _cam_fov_user = _cam_fov_target
      if !ui_profile.env_toggle_cached("NY_UI_ZOOM_EASE", true) {
         _cam_fov = _cam_fov_target
         camthreed[16]=_cam_fov
         _cam_fov_target = -1.0
      }
      _proj_dirty = true
   }
}

mut f64 _cam_fov_target = -1.0
mut f64 _cam_fov_eased = -1.0

fn _app_ease_camera_zoom(f64 dt) bool {
   "Moves the field of view toward the scroll target at a frame-rate independent rate."
   if _cam_fov_target <= 0.0 { return false }
   ;; A field of view set elsewhere (fov command, inspector, scene load) while
   ;; easing wins over the scroll target.
   def f64 live = float(camthreed.get(16, _cam_fov))
   if _cam_fov_eased > 0.0 && abs(live - _cam_fov_eased) > 0.001 {
      _cam_fov_target, _cam_fov_eased = -1.0, -1.0
      return false
   }
   _cam_fov = live
   def f64 step = 1.0 - exp(0.0 - 16.0 * clamp(dt, 0.0, 0.25))
   _cam_fov = _cam_fov + (_cam_fov_target - _cam_fov) * step
   if abs(_cam_fov - _cam_fov_target) < 0.01 {
      _cam_fov = _cam_fov_target
      _cam_fov_target = -1.0
   }
   camthreed[16] = _cam_fov
   _cam_fov_eased = _cam_fov_target > 0.0 ? _cam_fov : -1.0
   _proj_dirty = true
   true
}

fn _app_handle_terminal_event(typ, data) {
   if !_term_open {
      return
   }
   _ui_set_update_stage("terminal.event")
   def int res = int(terminal.handle_event(typ, data))
   if res == 2 {
      terminal.exec(exec_cmd)
   }
}

fn _app_gui_blocks_keys(gui_on_event, gui_event_consumed) bool {
   def editor_nav_event = _rmb_look_active && !_term_open
   !editor_nav_event &&
   gui_on_event &&
   (gui.wants_keyboard() || gui_event_consumed || gui.focused_id() != "")
}

fn _viewport_edit_key(any data) bool {
   if !is_dict(data) || !_gui_show_editor || !_scene_editor_tools_enabled() || asset_preview.active() ||
   !_active_scene_valid() || _term_open || _rmb_look_active || _middle_mouse_active ||
   gui.any_popup_open() || gui.editing_text() || gui.drag_active() || gui.active_id()!="" { return false }
   def mods=int(data.get("mods",data.get("mod",0)))
   def k=uin.event_key(data)
   def snap=mods==MOD_SHIFT && k==uin.KEY_TAB
   def mesh_key=_mesh_active() && ((mods==0 && k>=uin.KEY_1 && k<=uin.KEY_3) ||
      (mods==MOD_CONTROL && (k==uin.KEY_Z || k==uin.KEY_Y || k==uin.KEY_S)) ||
      (mods==(MOD_CONTROL | MOD_SHIFT) && k==uin.KEY_Z))
   if !snap && !mesh_key && (mods!=0 || !(k==uin.KEY_G || k==uin.KEY_R || k==uin.KEY_S ||
         k==uin.KEY_W || k==uin.KEY_E || k==uin.KEY_T || k==uin.KEY_F || k==uin.KEY_Q)) { return false }
   def pos=_edit_pointer.len==2 ? _edit_pointer : _cursor_xy_view()
   !gui.hit_test(float(pos[0]),float(pos[1])) &&
   ui_selection.selection_rect_contains(_loading_viewport(_win_w,_win_h),float(pos[0]),float(pos[1]))
}

fn _ui_trace_event(typ, data, tag="event") {
   ui_profile.event_trace(typ, data, tag, should_close(_app_win))
}

fn _app_process_events() {
   _ui_set_update_stage("event.poll")
   mut e = _app_next_event()
   ui_idle.note_events_seen(e != 0)
   _cam_fov = float(camthreed.get(16))
   _ui_set_update_stage("gui.enable")
   mut gui_enabled_frame = _gui_enabled_now()
   gui.set_enabled(gui_enabled_frame)
   if e != 0 && gui_enabled_frame {
      _ui_set_update_stage("gui.prepare.pre")
      gui.prepare_input(_app_win, _win_w, _win_h)
   }
   while e != 0 {
      ui_idle.mark_event_seen()
      _ui_set_update_stage("event.type")
      def typ = event_type(e)
      if APP_STATS && (typ == EVENT_KEY_PRESSED || typ == EVENT_KEY_RELEASED ||
         typ == EVENT_MOUSE_POS_CHANGED || typ == EVENT_MOUSE_BUTTON_PRESSED ||
         typ == EVENT_MOUSE_BUTTON_RELEASED || typ == EVENT_MOUSE_SCROLL) {
         perf_hud.input(ticks())
      }
      _ui_set_update_stage("event.data")
      def data = event_data(e)
      _ui_trace_event(typ, data)
      if typ==EVENT_SCALE_UPDATED {
         def raw=is_dict(data) ? float(data.get("xscale",data.get("x",0.0))) : (is_int(data) || is_float(data)) ? float(data) : 0.0
         def dpi=raw>0.0 ? ui_app.app_dpi_scale_from_env_or_metrics(raw,_win_h) : _ui_auto_dpi_scale()
         if _gui_dpi_scale<=0.0 || abs(dpi-_gui_dpi_scale)>=0.001 {
            _gui_move_display(dpi)
            _invalidate_chrome_frame(2)
         }
      } elif typ==EVENT_MONITOR_CONNECTED || typ==EVENT_MONITOR_DISCONNECTED || typ==EVENT_WINDOW_MOVED {
         _sync_display_scale()
      }
      _ui_set_update_stage("hotkey.text")
      if _ui_consume_hotkey_text_spill(typ) {
         e = _app_next_event()
         continue
      }
      ;; Only the hosted editor can own a workspace intro. Standalone
      ;; viewports must receive their very first press.
      if _hosted && _workspace_boot_consume(typ) {
         e = _app_next_event()
         continue
      }
      _ui_set_update_stage("hotkey.menu")
      if layer_bus.dispatch(_layers,typ==EVENT_WINDOW_RESIZED ? layer_bus.Resize : layer_bus.Input,typ,data) {
         ;; Leave subsequent input in the shared queue for the editor.
         if _hosted && _editor_return.len>0 { break }
         gui_enabled_frame = _gui_enabled_now()
         gui.set_enabled(gui_enabled_frame)
         e = _app_next_event()
         continue
      }
      mut gui_on_event = gui_enabled_frame
      ;; While a scene gizmo is being dragged, the GUI must not also consume
      ;; mouse motion/release events. The gizmo is absolute screen-space; letting
      ;; the editor panels process the same stream causes hover/focus/layout churn
      ;; and visible jitter.
      if (_scene_drag_active || _middle_mouse_active || (_mesh_active() && mesh_tool.dragging(mesh_tool.session(active_scene)))) && (typ == EVENT_MOUSE_POS_CHANGED || typ == EVENT_MOUSE_BUTTON_RELEASED || typ == EVENT_MOUSE_SCROLL) {
         ;; The GUI still has to learn that the button went up, or it would
         ;; keep treating the pointer as held; it just does not get to claim it.
         if gui_on_event && typ == EVENT_MOUSE_BUTTON_RELEASED { gui.feed_event(typ, data) }
         gui_on_event = false
      }
      if _scene_drag_active && _scene_drag_state.get("modal",false) &&
      (typ==EVENT_MOUSE_BUTTON_PRESSED || typ==EVENT_KEY_PRESSED || typ==EVENT_KEY_CHAR || typ==EVENT_KEY_CHAR_MODS) {
         gui_on_event=false
      }
      if gui_on_event && typ==EVENT_KEY_PRESSED && _viewport_edit_key(data) {
         ;; A hierarchy row may retain keyboard focus after selection. Moving
         ;; into the viewport makes editing shortcuts available, without
         ;; stealing an active text editor or popup.
         gui.clear_focus(true)
         gui_on_event=false
      }
      _ui_set_update_stage("gui.feed")
      ;; Captured relative motion is not a GUI position. Feeding it would
      ;; move hover/resize ownership using virtual (locked) coordinates.
      if _rmb_look_active && (typ==EVENT_MOUSE_POS_CHANGED || typ==EVENT_KEY_PRESSED || typ==EVENT_KEY_CHAR || typ==EVENT_KEY_CHAR_MODS || typ==EVENT_MOUSE_BUTTON_PRESSED || typ==EVENT_MOUSE_SCROLL) { gui_on_event=false }
      ;; A new primary press after a lost release/focus change starts a new
      ;; gesture, never inherits suppression from the old viewport gesture.
      if typ==EVENT_MOUSE_BUTTON_PRESSED && int(data.get("button",-1))==_MOUSE_LEFT &&
      _lmb_gui_owned && !_rmb_look_active && _lmb_look_origin.len==0 { _finish_left_gui_ownership() }
      def popup_owned_press=gui_on_event && typ==EVENT_MOUSE_BUTTON_PRESSED && gui.any_popup_open()
      def gui_event_consumed = (gui_on_event ? gui.feed_event(typ, data) : false) || popup_owned_press
      def gui_block_keys = _app_gui_blocks_keys(gui_on_event, gui_event_consumed)
      def gui_blocks_world = gui_block_keys
      def consumed = match typ {
         EVENT_KEY_PRESSED -> _app_handle_key_pressed(data, gui_blocks_world, gui_block_keys, gui_enabled_frame, gui_event_consumed)
         EVENT_KEY_RELEASED -> { _app_handle_key_released(data) false }
         EVENT_MOUSE_POS_CHANGED -> { _app_handle_mouse_pos(data, gui_on_event) true }
         EVENT_MOUSE_BUTTON_PRESSED -> _app_handle_mouse_button_pressed(data, gui_enabled_frame, gui_event_consumed)
         EVENT_MOUSE_BUTTON_RELEASED -> { _app_handle_mouse_button_released(data) true }
         EVENT_MOUSE_LEAVE -> { _app_handle_mouse_leave() false }
         EVENT_MOUSE_ENTER -> { _app_handle_mouse_enter() false }
         EVENT_FOCUS_OUT -> { _app_handle_focus_out() false }
         EVENT_FOCUS_IN -> { _app_handle_focus_in() false }
         EVENT_MOUSE_SCROLL -> { _app_handle_scroll(data, gui_enabled_frame, gui_event_consumed) true }
         _ -> false
      }
      if consumed {
         gui_enabled_frame = _gui_enabled_now()
         gui.set_enabled(gui_enabled_frame)
         e = _app_next_event()
         continue
      }
      _app_handle_terminal_event(typ, data)
      if quit(e) {
         _ui_trace_event(typ, data, "event.quit")
         set_should_close(_app_win, true)
      }
      _ui_set_update_stage("event.next")
      e = _app_next_event()
   }
   _app_reconcile_pointer()
   gui_enabled_frame
}

fn _app_prepare_gui_after_events(bench, gui_enabled_frame, trace, deep_trace) {
   def t_prep0 = (trace && deep_trace) ? ticks() : 0
   def prep_gui = !bench && gui_enabled_frame
   gui.set_enabled(prep_gui)
   mut gui_nav_blocking = false
   if prep_gui {
      _ui_set_update_stage("gui.prepare.post")
      gui.prepare_input(_app_win, _win_w, _win_h)
      gui_nav_blocking = !_rmb_look_active && (gui.wants_keyboard() || gui.focused_id() != "")
      if gui_nav_blocking && !_app_gui_nav_blocking {
         _clear_camera_input_state()
      }
   }
   _last_gui_prep_ms = (trace && deep_trace) ? ui_profile.elapsed_ms(t_prep0) : 0.0
   if _term_open {
      _mouse_dx_acc, _mouse_dy_acc = 0.0, 0.0
   }
   _app_prep_gui = prep_gui
   _app_gui_nav_blocking = gui_nav_blocking
}

fn _app_idle_after_events(bench, prep_gui) bool {
   if (!bench && !_term_open && !prep_gui && !_rmb_look_active && !_scene_drag_active &&
      !_proj_dirty && _anim_count <= 0 &&
      _intended_cursor_mode != CURSOR_DISABLED && skip_mouse_frames <= 0 &&
      _mouse_dx_acc == 0.0 && _mouse_dy_acc == 0.0 &&
      !_move_w && !_move_a && !_move_s && !_move_d && !_move_space && !_move_shift && !_move_ctrl &&
      _vx == 0.0 && _vy == 0.0 && _vz == 0.0 && _spdx == 0.0 && _spdy == 0.0 && _spd_z == 0.0 &&
      !_focused_scene_look_active()){
      _last_sim_ms = 0.0
      _ui_set_update_stage("idle")
      return true
   }
   false
}

fn _camera_state_snapshot() {
   [
      _cam_px, _cam_py, _cam_pz, _vx, _vy, _vz, _h_yaw, _h_pch,
      _target_yaw, _target_pch, _spdx, _spdy, _spd_z, _cam_fov,
   ]
}

fn _camera_state_changed(prev) bool {
   if is_list(prev) && prev.len >= 14 {
      return _cam_px != float(prev[0]) ||
      _cam_py != float(prev[1]) ||
      _cam_pz != float(prev[2]) ||
      _vx != float(prev[3]) ||
      _vy != float(prev[4]) ||
      _vz != float(prev[5]) ||
      _h_yaw != float(prev[6]) ||
      _h_pch != float(prev[7]) ||
      _target_yaw != float(prev[8]) ||
      _target_pch != float(prev[9]) ||
      _spdx != float(prev[10]) ||
      _spdy != float(prev[11]) ||
      _spd_z != float(prev[12]) ||
      _cam_fov != float(prev[13])
   }
   _cam_px != float(prev.get(0, _cam_px)) ||
   _cam_py != float(prev.get(1, _cam_py)) ||
   _cam_pz != float(prev.get(2, _cam_pz)) ||
   _vx != float(prev.get(3, _vx)) ||
   _vy != float(prev.get(4, _vy)) ||
   _vz != float(prev.get(5, _vz)) ||
   _h_yaw != float(prev.get(6, _h_yaw)) ||
   _h_pch != float(prev.get(7, _h_pch)) ||
   _target_yaw != float(prev.get(8, _target_yaw)) ||
   _target_pch != float(prev.get(9, _target_pch)) ||
   _spdx != float(prev.get(10, _spdx)) ||
   _spdy != float(prev.get(11, _spdy)) ||
   _spd_z != float(prev.get(12, _spd_z)) ||
   _cam_fov != float(prev.get(13, _cam_fov))
}

fn _sync_camera_state_to_arrays() {
   camthreed[0] = _cam_px
   camthreed[1] = _cam_py
   camthreed[2] = _cam_pz
   camthreed[3] = _vx
   camthreed[4] = _vy
   camthreed[5] = _vz
   camthreed[6] = _h_yaw
   camthreed[7] = _h_pch
   camthreed[8] = _target_yaw
   camthreed[9] = _target_pch
   camthreed[16] = _cam_fov
   camthreed[17] = _spdx
   camthreed[18] = _spdy
   camthreed[19] = _spd_z
   if !is_list(cam) || cam.len < 6 {
      cam = camera_init([_cam_px, _cam_py, _cam_pz], _h_yaw, _h_pch)
   }
   if is_list(cam) && cam.len >= 6 {
      cam[4] = _look_yaw()
      cam[5] = _look_pitch()
   }
   _cam_px_cache, _cam_py_cache = _cam_px, _cam_py
   _cam_pz_cache = _cam_pz
}

fn _gui_apply_camera_state() bool {
   if !camthreed { return false }
   if _cam_fov < 15.0 { _cam_fov = 15.0 }
   if _cam_fov > 120.0 { _cam_fov = 120.0 }
   if _h_pch < _p_min { _h_pch = _p_min }
   if _h_pch > _p_max { _h_pch = _p_max }
   _target_yaw = _h_yaw
   _target_pch = _h_pch
   _vx, _vy, _vz = 0.0, 0.0, 0.0
   _spdx, _spdy, _spd_z = 0.0, 0.0, 0.0
   _sync_camera_state_to_arrays()
   camera.set_fov(camthreed, _cam_fov)
   camera.set_speed(camthreed, _spd)
   camera.set_sens(camthreed, _sens)
   camera.set_smoothing(camthreed, _damp, _drag)
   camera.set_pitch_limits(camthreed, _p_min, _p_max)
   camera.reset_motion(camthreed)
   _sync_projection_from_camera()
   _proj_dirty = true
   _static_world_redraw(2)
   true
}

mut f64 _dock_dx = 0.0
mut f64 _dock_dy = 0.0
mut f64 _dock_height = 1.0

fn _sync_dock_projection(bool visible) {
   mut dx, dy, height = 0.0, 0.0, 1.0
   if visible && _gui_dock_ready && _gui_dock_enabled() && _win_w>0.0 && _win_h>0.0 {
      def rect = gui.dock_spacer_rect("engine","@viewport")
      if rect.len==4 {
         def rw = float(rect[2])
         def rh = float(rect[3])
         if rw>0.0 && rh>0.0 {
            dx = (2.0*float(rect[0])+rw)/_win_w-1.0
            dy = 1.0-(2.0*float(rect[1])+rh)/_win_h
            height = rh/_win_h
         }
      }
   }
   if visible && _studio_reveal<1.0 {
      dx*=_studio_reveal
      dy*=_studio_reveal
      height=1.0+(height-1.0)*_studio_reveal
   }
   if dx!=_dock_dx || dy!=_dock_dy || height!=_dock_height {
      _dock_dx, _dock_dy, _dock_height = dx, dy, height
      _proj_dirty = true
      _static_world_redraw(2)
   }
}

fn _camera_view_aspect() f64 {
   if _gui_show_editor && _gui_dock_enabled() && _gui_dock_ready {
      def r=gui.dock_spacer_rect("engine","@viewport")
      if r.len==4 && float(r[2])>0.0 && float(r[3])>0.0 { return float(r[2])/float(r[3]) }
   }
   _ui_projection_aspect()
}

fn _ui_projection_aspect() f64 {
   if _win_h > 0.0 && _win_w > 0.0 { return _win_w / _win_h }
   16.0 / 9.0
}

fn _ui_update_projection(f64 px, f64 py, f64 pz, f64 tx, f64 ty, f64 tz) bool {
   _ui_set_update_stage("projection.aspect")
   mut f64 aspect = float(_ui_projection_aspect())
   if is_nan(aspect) || is_inf(aspect) || aspect <= 0.0001 {
      aspect = 16.0 / 9.0
   }
   aspect = float(max(0.1, min(aspect, 10.0)))
   _ui_set_update_stage("projection.look-at")
   mut ux, uy, uz = 0.0, 1.0, 0.0
   ;; A glider in flight banks the view with its wings.
   def f64 bank=is_dict(active_scene) && active_scene.get("play_view",false) && is_dict(active_scene.get("physics",nil)) ?
   float(active_scene["physics"].get("glide_roll",0.0)) : 0.0
   def f64 tilt=_shot_roll+bank
   if float(abs(tilt)) > 0.000001 || float(abs(_h_pch)) > 89.9 {
      def y, p = (_h_yaw+_take_angle("lens_yaw"))*PI/180.0, (_h_pch+_take_angle("lens_pitch"))*PI/180.0
      def cr, sr = cos(tilt), sin(tilt)
      ux = cos(y)*sr - sin(y)*sin(p)*cr
      uy = cos(p)*cr
      uz = sin(y)*sr + cos(y)*sin(p)*cr
   }
   M_V = rmat.mat4_look_at_into_xyz(px, py, pz, tx, ty, tz, ux, uy, uz, M_V)
   mut sky_i = 0
   while sky_i < 18 {
      M_V_SKY[sky_i] = M_V[sky_i]
      sky_i += 1
   }
   M_V_SKY[14] = 0.0
   M_V_SKY[15] = 0.0
   M_V_SKY[16] = 0.0
   ;; The island includes a deep bed, offshore ranges and a 16 km ocean.
   ;; They must share real clip depth with ordinary scene meshes. Clamping
   ;; only their vertices to the old 1 km far plane bent large triangles'
   ;; depth and made the bed punch jagged holes through the water in flight.
   _projection_far = _shot_far
   if is_dict(active_scene) && bool(game.info(to_str(active_scene.get("procedural_spec",""))).get("backdrop",false)) {
      def world=_source_to_world()
      mut f64 extent_scale=0.000001
      for k in [2,6,10] {
         def f64 a=float(world[k]),b=float(world[k+1]),c=float(world[k+2])
         extent_scale=float(max(extent_scale,sqrt(a*a+b*b+c*c)))
      }
      def f64 dx=px-float(world[14]),dy=py-float(world[15]),dz=pz-float(world[16])
      ;; Keep the projection stable during normal flight: TAA treats a lens
      ;; change as a history reset. Each broad band still covers the full
      ;; bed and the camera-centred ocean with at least 20 km of headroom.
      def f64 band=floor(sqrt(dx*dx+dy*dy+dz*dz)/(10000.0*extent_scale))
      _projection_far=float(max(_shot_far,(30000.0+10000.0*band)*extent_scale))
   }
   ;; The walk camera keeps its own clip planes. Authored bookmarks derive
   ;; theirs from the eye-to-target distance (compose.add_camera: near
   ;; distance/500, far distance*30), so the lab's "Lab Entry" lens left
   ;; play with a 1 cm near plane and a 151 m far plane: depth resolution
   ;; at 40 m fell to about a centimetre and the walkways fought the floor.
   ;; 4 cm keeps held items and the third-person boom unclipped.
   mut f64 lens_near = _shot_near
   if is_dict(active_scene) && bool(active_scene.get("play_view",false)) {
      def f64 unit=float(active_scene.get("fit_scale",1.0))
      if unit>0.0 && !is_nan(unit) && !is_inf(unit) {
         lens_near=0.04*unit
         ;; An exterior boom has metres of empty space in front of it.
         ;; Use that depth range for distant roads and painted lines.
         def sim_state=active_scene.get("physics",{})
         if is_dict(sim_state) {
            if sim_state.get("driving",false) {
               lens_near=unit*float(sim_state.get("vehicle_clip",0.04))
            } elif sim_state.get("lab_scene",false) && sim_state.get("player",{}).get("gliding",false) &&
            !sim_state.get("player",{}).get("first_person",false) && int(sim_state.get("view_shoulder",0))!=0 {
               lens_near=0.32*unit
            }
         }
         _projection_far=float(max(_projection_far,1500.0*unit))
         def f64 reach=float(game.info(to_str(active_scene.get("procedural_spec",""))).get("far",0.0))
         if reach>0.0 { _projection_far=float(max(_projection_far,reach*unit)) }
         ;; Keep the Lab under the flight camera even above its normal
         ;; 1.5 km clip range. Expand in altitude bands to keep the lens
         ;; stable through ordinary jumps and low passes.
         if is_dict(sim_state) && sim_state.get("lab_scene",false) {
            def f64 height=abs(py-float(active_scene.get("fit_ty",0.0)))/unit
            if height>750.0 {
               def f64 band=floor(height/750.0)
               _projection_far=max(_projection_far,(1500.0+750.0*band)*unit)
            }
         }
         if _lift_start>0 && _lift_anchor.len>0 && _take_dir!="" {
            def f64 lift=max(0.0,py-float(_lift_anchor[1]))
            lens_near=max(lens_near,lift*0.001)
            _projection_far=max(_projection_far,90000.0*unit)
         }
      }
   }
   mut next_projection = M_P
   if is_ortho {
      _ui_set_update_stage("projection.ortho")
      mut f64 z = float(_ortho_zoom)
      if z < 0.01 { z = 0.01 }
      next_projection = rmat.mat4_ortho(-z * aspect, z * aspect, -z, z, _authored_lens ? _shot_near : -1000.0, _projection_far)
   } else {
      _ui_set_update_stage("projection.perspective")
      mut fov = float(_cam_fov)
      if is_nan(fov) || is_inf(fov) { fov = 60.0 }
      if fov < 15.0 { fov = _practice() ? max(1.5,fov) : 15.0 }
      if fov > 120.0 { fov = 120.0 }
      def fovy = fov * PI / 180.0
      if is_nan(fovy) || is_inf(fovy) || fovy <= 0.01 || fovy >= PI - 0.01 {
         next_projection = rmat.mat4_perspective(60.0 * PI / 180.0, aspect, 0.1, _projection_far)
      } else {
         next_projection = rmat.mat4_perspective(fovy, aspect, lens_near, _projection_far)
      }
   }
   if !is_ortho { gfx.set_lens(lens_near,_projection_far) }
   next_projection=pipeline.project(next_projection)
   _lens_revision=pipeline.revision()
   M_P = (_dock_dx == 0.0 && _dock_dy == 0.0 && _dock_height == 1.0) ?
   next_projection :
   ui_shell.dock_projection(next_projection, _dock_dx, _dock_dy, _dock_height)
   if ui_profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] projection", _shot, _cam_fov, M_P[7]) }
   _ui_set_update_stage("projection.multiply")
   M_VP = rmat.mat4_mul_into(M_P, M_V, M_VP)
   M_VP_SKY = rmat.mat4_mul_into(M_P, M_V_SKY, M_VP_SKY)
   _cam_px_cache, _cam_py_cache = px, py
   _cam_pz_cache = pz
   _proj_dirty = false
   true
}

;; The front view looks back at the player; aiming keeps the player's angles.
fn _facing() bool {
   is_dict(active_scene) && active_scene.get("play_view",false) && int(active_scene.get("physics",{}).get("view_shoulder",0))==2 &&
   active_scene.get("physics",{}).get("walk",false)
}

;; NY_SIDE_CAM=1 (capture aid) puts the front view's boom on the right
;; side, so the lens looks left across the body instead of back at it.
fn _take_angle(str axis) f64 {
   if !is_dict(active_scene) || !active_scene.get("play_view",false) { return 0.0 }
   def physics=active_scene.get("physics",{})
   if int(physics.get("view_shoulder",0))!=1 || !physics.get("walk",false) { return 0.0 }
   float(physics.get("player",{}).get("tas",{}).get(axis,0.0))
}

fn _look_yaw() f64 { _facing() ? _h_yaw+(ui_profile.env_truthy_cached("NY_SIDE_CAM") ? 270.0 : 180.0) : _h_yaw+_take_angle("lens_yaw") }

fn _look_pitch() f64 { _facing() ? -_h_pch : _h_pch+_take_angle("lens_pitch") }
mut int _lens_revision=0

fn _ui_update_projection_fast() bool {
   if !_proj_dirty && _lens_revision==pipeline.revision() && !pipeline.active("projection") { return true }
   def tgt = camera.target_from_angles(_cam_px, _cam_py, _cam_pz, _look_yaw(), _look_pitch())
   _ui_update_projection(
      _cam_px, _cam_py, _cam_pz,
      float(tgt.get(0, _cam_px)),
      float(tgt.get(1, _cam_py)),
      float(tgt.get(2, _cam_pz - 1.0))
   )
}

fn _sync_projection_from_camera() {
   _ui_set_update_stage("projection.target")
   def tgt = camera.target_from_angles(_cam_px, _cam_py, _cam_pz, _look_yaw(), _look_pitch())
   def tx = float(tgt.get(0, _cam_px))
   def ty = float(tgt.get(1, _cam_py))
   def tz = float(tgt.get(2, _cam_pz - 1.0))
   _ui_set_update_stage("projection.camera-arrays")
   if !is_list(cam) || cam.len < 2 {
      cam = camera_init([_cam_px, _cam_py, _cam_pz], _h_yaw, _h_pch)
   }
   if is_list(cam) && cam.len >= 2 {
      mut g_pos = cam.get(0, 0)
      if is_list(g_pos) && g_pos.len >= 3 {
         g_pos[0] = _cam_px
         g_pos[1] = _cam_py
         g_pos[2] = _cam_pz
      }
      mut g_tgt = cam.get(1, 0)
      if is_list(g_tgt) && g_tgt.len >= 3 {
         g_tgt[0] = tx
         g_tgt[1] = ty
         g_tgt[2] = tz
      }
   }
   _ui_set_update_stage("projection.matrix")
   _ui_update_projection(_cam_px, _cam_py, _cam_pz, tx, ty, tz)
}

mut _app_sim_state_scratch = 0
mut _app_empty_keys_state = 0

fn _app_update_simulation(dt, bench, prep_gui, gui_nav_blocking, trace, deep_trace) {
   def f64 p_px = _cam_px
   def f64 p_py = _cam_py
   def f64 p_pz = _cam_pz
   def f64 p_vx = _vx
   def f64 p_vy = _vy
   def f64 p_vz = _vz
   def f64 p_yaw = _h_yaw
   def f64 p_pch = _h_pch
   def f64 p_tyaw = _target_yaw
   def f64 p_tpch = _target_pch
   def f64 p_sdx = _spdx
   def f64 p_sdy = _spdy
   def f64 p_sdz = _spd_z
   def f64 p_fov = _cam_fov
   def t_sim0 = (trace && deep_trace) ? ticks() : 0
   if !_term_open && !bench {
      _ui_set_update_stage("camera.sim")
      _app_simulate_camera_frame(dt, prep_gui, gui_nav_blocking)
   }
   if _lift_start>0 && _take_dir!="" {
      def bool first_look=_lift_look.len==0
      def f64 driver_yaw=_h_yaw,driver_pitch=_h_pch
      _take_ascent()
      if first_look { _lift_look=[driver_yaw,driver_pitch] }
      else { _lift_look[0]=driver_yaw _lift_look[1]=driver_pitch }
      if _take_count<=_lift_start && _take_count%6==0 { print("[take] orbit",_take_count,"yaw",_h_yaw,"driver",driver_yaw) }
   }
   _ui_set_update_stage("camera.changed")
   def cam_dirty =
   _cam_px != p_px || _cam_py != p_py || _cam_pz != p_pz ||
   _vx != p_vx || _vy != p_vy || _vz != p_vz ||
   _h_yaw != p_yaw || _h_pch != p_pch ||
   _target_yaw != p_tyaw || _target_pch != p_tpch ||
   _spdx != p_sdx || _spdy != p_sdy || _spd_z != p_sdz ||
   _cam_fov != p_fov
   if cam_dirty {
      if _cam_px!=p_px || _cam_py!=p_py || _cam_pz!=p_pz || _h_yaw!=p_yaw || _h_pch!=p_pch || _cam_fov!=p_fov { _leave_saved_view() }
      _ui_set_update_stage("camera.sync")
      _sync_camera_state_to_arrays()
   }
   if cam_dirty || _proj_dirty {
      _sync_projection_from_camera()
      _static_world_redraw(2)
   }
   ;; A static authored GI bake keeps its source light field. Rebudget its
   ;; per-object GPU octree on projected screen-size changes, outside the
   ;; render pass, without resampling or changing worker5's dynamic voxel GI.
   if !_visibility_locked() && !voxel_edit.active() && detail.uses_irradiance() && detail.refresh_irradiance(active_scene,
      _cam_px,_cam_py,_cam_pz,_cam_fov,_win_h,_source_to_world()) { _static_world_redraw(2) }
   _ui_set_update_stage("animation")
   _batch_dump_update_anim_fast(dt)
   _last_sim_ms = (trace && deep_trace) ? ui_profile.elapsed_ms(t_sim0) : 0.0
}

fn app_update(dt) {
   "Advance input, camera, batch, scene, and GUI state for one frame."
   if _loop_measure {
      _loop_stage_start=ticks()
      _loop_update_pre_ns=0 _loop_update_event_ns=0 _loop_update_gui_ns=0 _loop_update_sim_ns=0
   }
   _ui_set_update_stage("scene-requests")
   _process_gui_scene_requests()
   _visibility_sync_representation_guard()
   _=_observe_part_visibility()
   _ui_set_update_stage("fast-path")
   layer_bus.update(_layers,float(dt))
   if !_visibility_locked() {
      if !voxel_edit.active() && detail.sync_scene(active_scene) { _static_world_redraw(2) }
      if total_frames>0 && detail.changed && !voxel_edit.active() { detail.apply(active_scene) _static_world_redraw(2) }
   } else { _visibility_discard_alternates() }
   if _app_update_fast_path(dt) { return }
   ;; The in-app profiler needs live samples without requiring diagnostic
   ;; environment flags. Collect its phases only while the profiler is open.
   def trace = _gui_show_editor || ui_profile.trace_enabled() || ui_profile.render_introspect_enabled() || APP_STATS || ui_profile.studio_bench_enabled()
   def deep_trace = trace && (ui_profile.deep_enabled() || APP_STATS)
   def bench = ui_profile.ui_bench_enabled()
   def t_evt0 = deep_trace ? ticks() : 0
   if _app_update_bench_frame(dt, trace, deep_trace, t_evt0) { return }
   if _loop_measure { _loop_update_pre_ns=ticks()-_loop_stage_start _loop_stage_start=ticks() }
   _ui_set_update_stage("events")
   def gui_enabled_frame = _app_process_events()
   if _loop_measure { _loop_update_event_ns=ticks()-_loop_stage_start _loop_stage_start=ticks() }
   _ui_set_update_stage("post-events")
   _last_evt_ms = deep_trace ? ui_profile.elapsed_ms(t_evt0) : 0.0
   _app_prepare_gui_after_events(bench, gui_enabled_frame, trace, deep_trace)
   _ui_set_update_stage("hotkey.f1-poll")
   def _discard_f1_poll = _app_poll_f1_hotkey()
   if _loop_measure { _loop_update_gui_ns=ticks()-_loop_stage_start _loop_stage_start=ticks() }
   _ui_set_update_stage("idle-check")
   if _app_idle_after_events(bench, _app_prep_gui) {
      return
   }
   _ui_set_update_stage("simulation")
   _app_update_simulation(dt, bench, _app_prep_gui, _app_gui_nav_blocking, trace, deep_trace)
   if _loop_measure {
      _loop_update_sim_ns=ticks()-_loop_stage_start
   }
   _ui_set_update_stage("done")
}

fn _prepare_bench_light_prepass() {
   if light_prepass.requested() && is_dict(active_scene) && show_scene {
      def model=_active_scene_model_matrix()
      postfx.prepare_scene(active_scene,model,M_VP,APP_BG,0,
         !_visibility_locked() && !APP_WIRE && !_anim_enabled && !_pose_active() && !_mesh_active() &&
         !active_scene.get("anim_playing",false) && !active_scene.get("anim_time_override",false) &&
         !active_scene.get("physics",false))
   }
}

fn _draw_world_bench_fast(cam_px, cam_py, cam_pz) {
   if !_bench_env_bound {
      gfx.set_env_tex(-1)
      gfx.set_env_spec_tex(-1)
      _bench_env_bound = true
   }
   _cam_px_cache, _cam_py_cache = cam_px, cam_py
   _cam_pz_cache = cam_pz
   if !_bench_cam_bound || cam_px != _bench_cam_x || cam_py != _bench_cam_y || cam_pz != _bench_cam_z {
      gfx.set_cam_pos(cam_px, cam_py, cam_pz)
      _bench_cam_x, _bench_cam_y = cam_px, cam_py
      _bench_cam_z = cam_pz
      _bench_cam_bound = true
   }
   _prepare_bench_light_prepass()
   _draw_active_scene_fast_or_fallback()
}

fn _draw_world_skybox(draw_env_background, env_tex) {
   if env_tex== -2 || (draw_env_background && env_tex >= 0) {
      _render_set_skybox_view(_look_yaw(), _look_pitch(), _cam_fov)
      gfx.set_view_proj(M_VP_SKY)
      gfx.set_model_matrix(M_ID)
      _render_draw_skybox(env_tex)
      gfx.set_view_proj(M_VP)
   }
}

fn _draw_meadow(bool water_only=false,bool skip_compute=false,bool portal_view=false) {
   if !is_dict(active_scene) || !show_scene || !_atmosphere || APP_WIRE { return }
   if !game.backdrop_ready(active_scene) { return }
   ;; Eye and heading in scene metres, whatever fit the editor applied.
   def world=_source_to_world()
   def f64 scale=high(0.000001,float(world[2]))
   def f64 vx=M_V[14],vy=M_V[15],vz=M_V[16]
   def f64 x=-(float(M_V[2])*vx+float(M_V[3])*vy+float(M_V[4])*vz)
   def f64 y=-(float(M_V[6])*vx+float(M_V[7])*vy+float(M_V[8])*vz)
   def f64 z=-(float(M_V[10])*vx+float(M_V[11])*vy+float(M_V[12])*vz)
   def bool meadow_drawn=game.backdrop_draw([rmat.mat4_mul(M_VP,world),(x-float(world[14]))/scale,(y-float(world[15]))/scale,(z-float(world[16]))/scale,
         -float(M_V[4]),-float(M_V[8]),-float(M_V[12]),scale,float(world[14]),float(world[15]),float(world[16]),water_only ? 2 : (portal_view ? 3 : 1),skip_compute])
   if _workspace_boot_time>=0.0 && !meadow_drawn { _workspace_boot_draw_failed=true }
   gfx.set_view_proj(M_VP,true)
   gfx.set_model_matrix(M_ID)
}

fn _world_grid_wanted(bool chrome_on,bool gui_probe_on,bool have_scene) list {
   "Whether this frame draws the ground grid and the world axes."
   if !chrome_on || _proof_dump_active() || sections.front("camera_view") && _gui_show_editor || (gui_probe_on && !have_scene) { return [false,false] }
   def bool studio_helpers = _gui_show_editor && !gui_probe_on && _selection_overlay_dump_mode==0
   def bool grid = studio_helpers ? (_viewport_helpers && _gizmo_ruler) :
   (!have_scene || ui_profile.world_grid_enabled(_gui_visible,_scene_selected,gui_probe_on) || (_gizmo_ruler && _gui_editor_shell_open()))
   def bool axes = is_dict(_axes_mesh) && (studio_helpers ? (_viewport_helpers && _viewport_axes) : grid)
   [grid,axes]
}

fn _draw_world_grid_and_scene(phase, cam_px, cam_pz, chrome_on, gui_probe_on, gui_probe_has_scene,any surface=0,bool voxel_shadowed=false,bool meadow_on=false) {
   def have_scene = gui_probe_has_scene
   def list helpers = _world_grid_wanted(chrome_on,gui_probe_on,have_scene)
   def bool grid_visible = helpers[0]
   def bool have_axes = helpers[1]
   def bool grid_draw = grid_visible || have_axes
   def bool group_trace = ui_profile.group_trace_enabled()
   if group_trace {
      mut scene_gpu_count = 0
      mut scene_cpu_count = 0
      mut scene_state_count = 0
      mut scene_state_slab = false
      if is_dict(active_scene) {
         scene_gpu_count = int(active_scene.get("gpu_parts_count", 0))
         scene_cpu_count = int(active_scene.get("parts_count", 0))
         def scene_gpu_state = active_scene.get("gpu_draw_state", 0)
         if is_list(scene_gpu_state) && scene_gpu_state.len >= 2 {
            scene_state_slab = to_int(scene_gpu_state.get(0, 0)) != 0
            scene_state_count = int(scene_gpu_state.get(1, 0))
         }
      }
      ui_profile.print_text("[ui:world] show=" + to_str(show_scene) +
         " dict=" + to_str(is_dict(active_scene)) +
         " have=" + to_str(have_scene) +
         " chrome=" + to_str(chrome_on) +
         " gpu=" + to_str(scene_gpu_count) +
         " cpu=" + to_str(scene_cpu_count) +
         " state_slab=" + to_str(scene_state_slab) +
         " state_count=" + to_str(scene_state_count))
   }
   def pt_gs_on = _pt_collecting
   def pt_gs_t = pt_gs_on ? ticks() : 0
   if grid_draw {
      if group_trace { ui_profile.print_text("[ui:world] grid.begin") }
      gfx.set_unlit(true)
      gfx.reset_overlay_state()
      def axes_in_grid = _draw_infinite_world_grid(cam_px, cam_pz, have_axes,grid_visible)
      if group_trace { ui_profile.print_text("[ui:world] grid.after") }
      if have_axes && !axes_in_grid {
         gfx.set_model_matrix(M_ID)
         draw_mesh(_axes_mesh)
      }
      gfx.set_unlit(false)
      if group_trace { ui_profile.print_text("[ui:world] grid.cleaned") }
   }
   if pt_gs_on { _pt_record(_PT_W_GRID, ticks() - pt_gs_t) }
   def pt_sc_on = pt_gs_on
   def pt_sc_t = pt_sc_on ? ticks() : 0
   ;; Helpers can write depth, so clear them before any scene geometry,
   ;; including the meadow. Its depth must survive for the later water pass.
   if have_scene && grid_draw { gfx.clear_depth() }
   if meadow_on { _draw_meadow() }
   if have_scene {
      gfx.reset_overlay_state()
      gfx.set_unlit(false)
      gfx.set_view_proj(M_VP,true)
      if voxel_edit.active() && !_visibility_locked() {
         def authored=_source_to_world()
         def f64 vx=M_V[14], vy=M_V[15], vz=M_V[16]
         def f64 eye_x=-(float(M_V[2])*vx+float(M_V[3])*vy+float(M_V[4])*vz)
         def f64 eye_y=-(float(M_V[6])*vx+float(M_V[7])*vy+float(M_V[8])*vz)
         def f64 eye_z=-(float(M_V[10])*vx+float(M_V[11])*vy+float(M_V[12])*vz)
         _=voxel_edit.camera_focus(authored,eye_x,eye_y,eye_z)
         if voxel_edit.receivers() {
            _=voxel_edit.bind_receivers(authored)
            _=_draw_active_scene_fast_or_fallback()
         }
         ;; The ordinary scene path shares matrix scratch with authored
         ;; overlays. Recompute the source transform after that draw.
         gfx.set_model_matrix(_source_to_world())
         def bool voxel_drawn=voxel_edit.draw(voxel_shadowed)
         _workspace_boot_note_scene_draw(voxel_drawn)
      } elif is_dict(surface) && !_visibility_locked() {
         gfx.set_model_matrix(_source_to_world())
         def bool surface_drawn=gfx.draw_mesh(surface)
         _workspace_boot_note_scene_draw(surface_drawn)
      } else {
         ;; A picture-in-picture pass (game.in_subview) draws the plain
         ;; scene path: no depth peeling a second time in the frame.
         if APP_WIRE || _anim_enabled || _pose_active() || _mesh_active() || game.in_subview() ||
         !(bool(active_scene.get("has_blend", false)) || bool(active_scene.get("has_optical", false))) ||
         !postfx.render_scene_transparency(active_scene,_active_scene_model_matrix(),M_VP) {
            _draw_active_scene_fast_or_fallback()
         } else { _workspace_boot_note_scene_draw(true) }
      }
   }
   if pt_sc_on { _pt_record(_PT_W_SCENE, ticks() - pt_sc_t) }
}

mut int _taa_key_rev = 1
mut bool _taa_key_valid = false
mut str _taa_key_scene_name = ""
mut int _taa_key_geom_rev = 0
mut int _taa_key_parts_rev = 0
mut int _taa_key_slab = 0
mut list _taa_key_model = []
mut int _taa_key_shot = 0
mut bool _taa_key_ortho = false
mut list _taa_key_proj = []
mut int _taa_key_env_tex = 0
mut int _taa_key_env_spec = 0
mut bool _taa_key_sky = false
mut list _taa_key_bg = [0.0, 0.0, 0.0, 0.0]
mut list _taa_key_light = [0, 0, 0.0, false, false, false, 0.0, 0.0, 0.0, 0.0, false, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0, 0]

fn _taa_list_changed(list a,any b) bool {
   if !is_list(b) || a.len != b.len { return true }
   mut i = 0
   while i < b.len {
      if a[i] != b[i] { return true }
      i += 1
   }
   false
}

fn _taa_list_copy(any dst,list src) list {
   if is_list(dst) && dst.len == src.len {
      mut i = 0
      while i < src.len { dst[i] = src[i] i += 1 }
      return dst
   }
   mut out = []
   mut i = 0
   while i < src.len { out = out.append(src[i]) i += 1 }
   out
}

fn _taa_key_next(int geom,int parts_rev,int slab,int env_tex,int env_spec,bool sky,list model) int {
   def list proj = M_P
   def list bg = APP_BG
   def int geom_rev = int(geom)
   def int parts = int(parts_rev)
   def int slab_ptr = int(slab)
   def str scene_name = _loaded_scene_name
   mut bool changed = !_taa_key_valid ||
   scene_name != _taa_key_scene_name || geom_rev != _taa_key_geom_rev ||
   parts != _taa_key_parts_rev || slab_ptr != _taa_key_slab ||
   _shot != _taa_key_shot || is_ortho != _taa_key_ortho ||
   env_tex != _taa_key_env_tex || env_spec != _taa_key_env_spec ||
   sky != _taa_key_sky || _taa_list_changed(_taa_key_model,model) ||
   _taa_list_changed(_taa_key_proj,proj) || _taa_list_changed(_taa_key_bg,bg)
   def int l_display = lighting.display
   def int l_tone = lighting.tone
   def f64 l_exposure = lighting.exposure
   def bool l_shadows = lighting.shadows
   def bool l_reflections = lighting.reflections
   def bool l_overcast = lighting.overcast
   def f64 l_contact = lighting.contact
   def f64 l_indirect = lighting.indirect
   def f64 l_radius = lighting.radius
   def f64 l_bloom = lighting.bloom
   def bool l_override_sun = lighting.override_sun
   def f64 l_azimuth = lighting.azimuth
   def f64 l_elevation = lighting.elevation
   def f64 l_intensity = lighting.intensity
   def f64 l_sun_diameter = lighting.sun_diameter
   def f64 l_red = lighting.red
   def f64 l_green = lighting.green
   def f64 l_blue = lighting.blue
   def int l_ao_mode = lighting.ao_mode
   def int l_shadow_mode = lighting.shadow_mode
   def list L = _taa_key_light
   if L[0] != l_display || L[1] != l_tone || L[2] != l_exposure ||
   L[3] != l_shadows || L[4] != l_reflections || L[5] != l_overcast ||
   L[6] != l_contact || L[7] != l_indirect || L[8] != l_radius ||
   L[9] != l_bloom || L[10] != l_override_sun || L[11] != l_azimuth ||
   L[12] != l_elevation || L[13] != l_intensity || L[14] != l_sun_diameter ||
   L[15] != l_red || L[16] != l_green || L[17] != l_blue ||
   L[18] != l_ao_mode || L[19] != l_shadow_mode { changed = true }
   if changed {
      _taa_key_scene_name = scene_name
      _taa_key_geom_rev = geom_rev
      _taa_key_parts_rev = parts
      _taa_key_slab = slab_ptr
      _taa_key_shot = _shot
      _taa_key_ortho = is_ortho
      _taa_key_env_tex = env_tex
      _taa_key_env_spec = env_spec
      _taa_key_sky = sky
      _taa_key_model = _taa_list_copy(_taa_key_model,model)
      _taa_key_proj = _taa_list_copy(_taa_key_proj,proj)
      _taa_key_bg = _taa_list_copy(_taa_key_bg,bg)
      L[0] = l_display L[1] = l_tone L[2] = l_exposure
      L[3] = l_shadows L[4] = l_reflections L[5] = l_overcast
      L[6] = l_contact L[7] = l_indirect L[8] = l_radius
      L[9] = l_bloom L[10] = l_override_sun L[11] = l_azimuth
      L[12] = l_elevation L[13] = l_intensity L[14] = l_sun_diameter
      L[15] = l_red L[16] = l_green L[17] = l_blue
      L[18] = l_ao_mode L[19] = l_shadow_mode
      _taa_key_rev += 1
      _taa_key_valid = true
   }
   _taa_key_rev
}

mut str _taa_live_scene=""
mut int _taa_live_key=-1

fn _taa_world_vp(int env_tex,int env_spec,bool sky) list {
   ;; Debug pictures read single pixels: the shifted camera of temporal
   ;; anti-aliasing made every line in them tremble. They get a still one.
   if scene_style.view()>0 || lighting.display>0 { return taa.begin(M_VP,"",false) }
   ;; Without per-object motion vectors, do not accumulate changing mesh,
   ;; animation, transparent or impostor content. Use spatial FXAA instead.
   def stable = _ui_scene_visible() && is_dict(active_scene) && !APP_WIRE &&
   !_anim_enabled && !_pose_active() && !_mesh_active() && !_scene_drag_active &&
   !voxel_edit.active() && !preview.is_live() && !detail.has_surfaces() &&
   !simulation.playing(active_scene) && !active_scene.get("anim_playing",false) &&
   !active_scene.get("anim_time_override",false) && !active_scene.get("has_blend",false) &&
   !active_scene.get("has_optical",false) && active_scene.get("procedural_kind","")!="terrain"
   if !stable {
      ;; Play moves all the time. Its history follows the camera and is held
      ;; to the colors around each pixel, so bodies and doors leave no trail.
      if !_range_visible() || APP_WIRE || is_ortho { return taa.begin(M_VP,"",false) }
      if _taa_live_scene!=_loaded_scene_name { _taa_live_scene=_loaded_scene_name _taa_live_key-=1 }
      return taa.begin_live(M_VP,_taa_live_key)
   }
   ;; Projection/viewport changes, scene identity and edits invalidate.
   ;; Continuous camera translation/rotation does not: it is reprojected.
   ;; Compare cached inputs without building a nested list/string each frame.
   def int rev = _taa_key_next(int(active_scene.get("geometry_revision",0)),
      part_visibility.revision(active_scene), int(active_scene.get("gpu_parts_slab",0)),
      env_tex, env_spec, sky, _active_scene_model_matrix())
   taa.begin_rev(M_VP,rev)
}

mut ptr _style_words=0

fn _finish_scene_style() {
   ;; The player's look and the debug pictures go over the finished scene.
   ;; The open worlds ask for "Living light" while their sky is drawn.
   if !daylight.live() || lighting.sun_blocked { scene_style.open_world(0.0) }
   ;; The command that waits for a covered picture runs here, for the next frame.
   def str turn=scene_style.turned()
   if turn.len>0 {
      _sweep_turn=true
      def list turn_parts=str.split(turn," ")
      if !_exec_selection_cmd(turn_parts[0],turn_parts) { _=_exec_render_cmd(turn_parts[0],turn_parts) }
      _sweep_turn=false
   }
   if scene_style.sweeping() { _static_world_redraw(2) }
   if !scene_style.active() || M_P.len!=18 || is_ortho { return }
   def f64 a=float(M_P[12]),b=float(M_P[16])
   if abs(a)<1e-9 || abs(1.0+a)<1e-9 { return }
   if !_style_words { _style_words=zalloc(256) }
   if !_style_words { return }
   def to=_source_to_world()
   def f64 size=max(1e-9,abs(float(to[2])))
   def list eye=[(_cam_px-float(to[14]))/size,(_cam_py-float(to[15]))/size,(_cam_pz-float(to[16]))/size]
   scene_style.fill(_style_words,M_VP,eye,b/a,b/(1.0+a),1.0/size,postfx.sun_now(),float(ticks()%600000000000)/1e9,_win_w,_win_h)
   if gfx.get_active_backend()==gfx.BACKEND_GL {
      if !gl_state._soft_enabled() { _=gl_post.style(_style_words) }
   } else {
      _=vk_style.apply(_style_words)
      gfx.set_view_proj(M_VP,true)
   }
}

fn _resolve_scene(list base_vp) bool {
   if gfx.get_active_backend()==gfx.BACKEND_GL && !gl_state._soft_enabled() {
      ;; The lit scene feeds next frame's screen bounce (gl/screen.ny).
      gl_screen.keep_radiance()
      ;; Fragment twin of the Vulkan pass; TAA falls back to FXAA as there.
      if dof.requested() && M_P.len==18 {
         def f64 qa=float(M_P[12]),qb=float(M_P[16])
         if abs(qa)>1e-9 && abs(1.0+qa)>1e-9 { _=gl_post.dof(qb/qa,qa*(qb/qa)/(1.0+qa),is_ortho) }
      }
      return taa.requested() || dof.requested()
   }
   mut bool spatial=dof.requested()
   if taa.requested() {
      def bool steady=taa.apply()
      spatial=spatial || !steady || _range_visible()
      ;; Tools use the unjittered camera for their display and hit tests.
      M_VP=base_vp
      gfx.set_view_proj(M_VP,true)
   }
   ;; Resolve temporal history before lens and colour effects.
   ;; It needs the single-sample path, so FXAA stands in for MSAA.
   ;; Near and far come from the live projection (the walk camera's own).
   if dof.requested() && M_P.len==18 {
      def f64 pa=float(M_P[12]),pb=float(M_P[16])
      if abs(pa)>1e-9 && abs(1.0+pa)>1e-9 {
         def f64 pn=pb/pa
         _ = dof.apply(pn,pa*pn/(1.0+pa),is_ortho)
      }
   }
   return spatial
}

fn _finish_picture(bool spatial) {
   _finish_scene_style()
   ;; Filter the composite once, including lens edges and the viewmodel.
   ;; Editor overlays, text and HUD are drawn after this pass.
   if gfx.get_active_backend()==gfx.BACKEND_GL {
      if !gl_state._soft_enabled() && (spatial || fxaa.requested()) { _=gl_post.fxaa() }
   } elif spatial || !taa.requested() { _=fxaa.apply(spatial) }
}

fn _gl_scene_lit() bool {
   gfx.get_active_backend()==gfx.BACKEND_GL && !gl_state._soft_enabled() && !gl_state._gl_preview_textures() && !APP_WIRE
}

;; GL windows need the full lit program, ready after the first scene draw.
fn _gl_windows() bool { _gl_scene_lit() && gl_lit.ready() }

fn _portal_current(int slot) int { gfx.vk_available() ? vk_frame.portal_current(slot) : gl_lit.portal_current(slot) }

;; ---- Standing in a world gate ---------------------------------------------
;; The body's scene and the gate it reaches through this frame ([link, side]).
mut any _body_scene=0
mut list _body_gate=[]
mut bool _body_live=false
mut f64 _body_lap=0.004

fn _fit_matrix(dict scene) list {
   def f64 s=float(scene.get("fit_scale",1.0))
   def out=rmat.mat4_identity()
   out[2]=s out[7]=s out[12]=s
   out[14]=float(scene.get("fit_tx",0.0)) out[15]=float(scene.get("fit_ty",0.0)) out[16]=float(scene.get("fit_tz",0.0))
   out
}

;; Body scene world units to the linked scene's.
fn _link_matrix(dict from,dict to,list link) list {
   rmat.mat4_mul(rmat.mat4_mul(_fit_matrix(to),aperture.link(link[0],link[1])),rmat.mat4_inverse(_fit_matrix(from)))
}

fn _extension_pass(str stage) {
   if !pipeline.active(stage) { return }
   gfx.reset_overlay_state()
   gfx.set_view_proj(M_VP,true)
   gfx.set_model_matrix(M_ID)
   pipeline.dispatch(stage,{"stage":stage,"scene":active_scene,"view":M_V.clone(),
         "view_projection":M_VP.clone(),"world":_source_to_world().clone(),"width":_win_w,"height":_win_h})
   gfx.reset_overlay_state()
   gfx.set_view_proj(M_VP,true)
   gfx.set_model_matrix(M_ID)
}

;; Draw the body and its weapon cut at the gate plane: the near part in the
;; body's own world, the rest coming out of the paired gate. `_body_lap` metres of
;; the other half are kept as well.
fn _draw_cut_body() {
   if _body_gate.len!=2 || !is_dict(_body_scene) { return }
   def link=_body_gate[0]
   def f64 side=float(_body_gate[1])
   def bool home=to_int(active_scene)==to_int(_body_scene)
   if !home && active_scene.get("procedural_spec","")!=link[2] { return }
   def g=home ? link[0] : link[1]
   def here=_fit_matrix(active_scene),own=_fit_matrix(_body_scene)
   def n=[side*float(g[1][0]),0.0,side*float(g[1][2])]
   def f64 px=float(here[14])+float(here[2])*float(g[0][0]),pz=float(here[16])+float(here[2])*float(g[0][2])
   def any moved=home ? 0 : _link_matrix(_body_scene,active_scene,link)
   gfx.portal_clip(true,atan2(float(n[2]),float(n[0])),float(n[0])*px+float(n[2])*pz-_body_lap*float(here[2]))
   def parts=_body_scene["parts"]
   def bool baked=_body_scene.get("parts_model_baked",false)
   for slot in _body_scene.get("resident_avatar",[]) {
      if slot[1] { _=gfx.draw_part_at(parts[slot[0]],own,baked,moved) }
   }
   def held=is_list(moved) ? rmat.mat4_mul(moved,own) : own
   gfx.set_unlit(true)
   gfx.set_model_matrix(held)
   game.draw_held(_body_scene["physics"],held)
   gfx.portal_clip(false)
   gfx.set_model_matrix(_source_to_world())
   gfx.set_unlit(true)
}

;; Which world the eye is in. The body and the eye pass a gate at different
;; moments (a head ahead of the hips, a camera on a boom), so the frame is
;; drawn from the linked world while only the eye is through.
fn _draw_world(phase,f64 cam_px,f64 cam_py,f64 cam_pz) {
   _body_scene=0 _body_gate=[] _body_live=false
   ;; Every play world runs on one clock. If only the drawing of an open sky
   ;; started it, a gate view would switch this world's sun over and back.
   if _range_visible() { daylight.mark() }
   if !game.hook_has("view_link") || !_range_visible() || !is_dict(_peer) || M_V.len!=18 || !active_scene["physics"].get("walk",false) ||
   !(gfx.get_active_backend()==gfx.BACKEND_VK || _gl_windows()) {
      _draw_world_view(phase,cam_px,cam_py,cam_pz)
      return
   }
   def home=active_scene,away=_peer,state=active_scene["physics"]
   def str here_name=home.get("procedural_spec",""),away_name=away.get("procedural_spec","")
   _=game.apertures(state)
   def inv=rmat.mat4_inverse(rmat.mat4_mul(M_V,_fit_matrix(home)))
   def link=game.view_link(state,[inv[14],inv[15],inv[16]])
   _body_scene=home
   _body_gate=game.straddle(state)
   if _body_gate.len==2 && _body_gate[0][2]!=away_name { _body_gate=[] }
   _body_live=_body_gate.len>0
   game.set_held_apart(_body_gate.len>0)
   if link.len!=3 || link[2]!=away_name {
      _draw_world_view(phase,cam_px,cam_py,cam_pz)
   } else {
      _body_live=true
      ;; Same picture, other coordinates: carry the view through the link.
      def saved_v=M_V,saved_vsky=M_V_SKY,saved_vp=M_VP,saved_sky=M_VP_SKY,saved_model=M_SP.clone()
      def f64 grow=float(away.get("fit_scale",1.0))/float(home.get("fit_scale",1.0))
      def back=rmat.mat4_inverse(_link_matrix(home,away,link))
      def view=rmat.mat4_mul(rmat.mat4_scale(grow,grow,grow),rmat.mat4_mul(M_V,back))
      M_V=view M_V_SKY=view.clone()
      M_V_SKY[14]=0.0 M_V_SKY[15]=0.0 M_V_SKY[16]=0.0
      M_VP=rmat.mat4_mul(M_P,M_V) M_VP_SKY=rmat.mat4_mul(M_P,M_V_SKY)
      def eye=rmat.mat4_inverse(M_V)
      def here=_fit_matrix(away),d=away["physics"].get("drill",{})
      active_scene=away _peer=home
      _=game.traversal(away_name)
      for k in range(2,18) { M_SP[k]=here[k] }
      def saved_eye=d.get("eye",[]),saved_forward=d.get("forward",[])
      d["eye"]=[(float(eye[14])-here[14])/here[2],(float(eye[15])-here[15])/here[2],(float(eye[16])-here[16])/here[2]]
      d["forward"]=av.vunit([-eye[10],-eye[11],-eye[12]])
      gfx.set_view_proj(M_VP,true)
      _draw_world_view(phase,eye[14],eye[15],eye[16])
      d["eye"]=saved_eye d["forward"]=saved_forward
      active_scene=home _peer=away
      _=game.traversal(here_name)
      for k in range(2,18) { M_SP[k]=saved_model[k] }
      M_V=saved_v M_V_SKY=saved_vsky M_VP=saved_vp M_VP_SKY=saved_sky
      _=_source_to_world()
      _cam_px_cache=cam_px _cam_py_cache=cam_py _cam_pz_cache=cam_pz
      gfx.set_cam_pos(cam_px,cam_py,cam_pz)
      gfx.set_view_proj(M_VP,true)
   }
   if _body_gate.len>0 { _resident_avatar(home,true) }
   game.set_held_apart(false)
   _body_scene=0 _body_gate=[] _body_live=false
}

;; Render one hop only. The destination draw submits meshes and actors
;; directly, so it cannot enqueue another view or overwrite a sibling.
fn _gate_side(f64 offset,bool arch) f64 {
   ;; Use the same dead band as view_link for clipping and near-plane coverage.
   if arch && _body_gate.len==2 && abs(offset)<=0.012 { return float(_body_gate[1]) }
   offset<0.0 ? -1.0 : 1.0
}

fn _capture_window(list pair,int slot,list bounds,list stable_vp) ptr {
   def src=pair[0],dst=pair[1]
   def bool arch=pair[2]!=""
   if _windows.len==0 { _windows=[[],[],[]] }
   def old=_windows[slot]
   ;; A dormant world is stationary. Reuse an unchanged unjittered projection,
   ;; clip, link and live texture, refreshing every seventh frame.
   ;; The world the body is in, or reaches into, is live.
   if arch && !_body_live && !pipeline.active("portal") && old.len>0 && int(old[1])>0 && old[0]==_portal_current(slot) &&
   old[3]==pair && old[4]==bounds && _mat4_nearly_eq(old[5],stable_vp) && old[6]<6 {
      old[6]=int(old[6])+1
      return old[2]
   }
   def dest=arch ? _peer : active_scene
   def inv=rmat.mat4_inverse(rmat.mat4_mul(M_V,_source_to_world()))
   def eye=[inv[14],inv[15],inv[16]]
   def mapped=aperture.point(src,dst,eye)
   def forward=aperture.direction(src,dst,av.vunit([-inv[10],-inv[11],-inv[12]]))
   def up=aperture.direction(src,dst,av.vunit([inv[6],inv[7],inv[8]]))
   def side=_gate_side(av.vdot(src[1],av.vsub(eye,src[0])),arch)
   def f64 scale=float(dest.get("fit_scale",1.0))
   def offset=[dest.get("fit_tx",0.0),dest.get("fit_ty",0.0),dest.get("fit_tz",0.0)]
   def from=av.vmad(offset,mapped,scale)
   def vs=rmat.mat4_look_at(from,av.vadd(from,forward),up)
   ;; A body in the gate overlaps its cut by a centimetre here, so that no
   ;; background shows between the halves.
   def f64 lap=arch && _body_gate.len>0 ? 0.015 : 0.0
   def ps=aperture.clip(M_P,vs,av.vmad(offset,av.vmad(dst[0],dst[1],0.0-side*lap),scale),av.vscale(dst[1],side))
   if ps.len!=18 { return 0 }
   def int rx=bounds[0],ry=bounds[1],rw=bounds[2],rh=bounds[3]
   def saved=active_scene,saved_vp=M_VP,saved_sky=M_VP_SKY,saved_v=M_V,saved_vsky=M_V_SKY
   active_scene=dest
   if arch { _=game.traversal(to_str(pair[2])) }
   M_V=vs M_V_SKY=vs.clone()
   M_V_SKY[14]=0.0 M_V_SKY[15]=0.0 M_V_SKY[16]=0.0
   M_VP=rmat.mat4_mul(ps,vs)
   M_VP_SKY=rmat.mat4_mul(M_P,M_V_SKY)
   gfx.set_cam_pos(from[0],from[1],from[2])
   _=gfx.subview_clip(rx,ry,rw,rh)
   _=gfx.clear_depth(rx,ry,rw,rh)
   game.set_subview(true)
   _draw_world_skybox(true,-2)
   gfx.set_view_proj(M_VP,true)
   _draw_meadow(false,false,arch && !_body_live)
   def bool gl=!gfx.vk_available()
   if gl {
      gl_lit.nest(true,from[0],from[1],from[2])
      gl_inspect.resume_view(lighting.display)
   }
   _=gfx.renderer_subview_culling(true,_subview_cull_vp(ps,vs,rx,ry,rw,rh))
   def world=_source_to_world()
   ;; Hold the far world's exhibits until the body has crossed. Its one mesh group
   ;; holds a morph study, so a new time rebuilds the whole scene (170 ms).
   def saved_hold=dest.get("anim_time_override",false),saved_time=dest.get("anim_time",0.0)
   if arch { dest["anim_time_override"]=true dest["anim_time"]=float(dest.get("anim_last_time",0.0)) }
   _=scene_engine.scene_fast_draw(dest,scene_engine.scene_model_baked_for_draw(dest) ? M_ID : world)
   if arch { dest["anim_time_override"]=saved_hold dest["anim_time"]=saved_time }
   _=gfx.renderer_subview_culling(false)
   gfx.reset_overlay_state()
   gfx.set_view_proj(M_VP,true)
   gfx.set_model_matrix(world)
   gfx.set_unlit(true)
   def physics=dest["physics"],d=physics.get("drill",{})
   def saved_eye=d.get("eye",[]),saved_forward=d.get("forward",[])
   d["eye"]=mapped d["forward"]=forward
   if gl { gl_inspect.resume_view(lighting.display) }
   game.draw_ground(physics,world)
   _=game.draw_water(physics,world)
   game.draw_world(physics,world)
   _body_lap=0.012
   _draw_cut_body()
   _body_lap=0.004
   _extension_pass("portal")
   if gl { gl_inspect.end_view() gl_lit.nest(false,0.0,0.0,0.0) }
   d["eye"]=saved_eye d["forward"]=saved_forward
   gfx.set_model_matrix(M_ID)
   gfx.set_unlit(false)
   _draw_meadow(true,true)
   def int tex=gl ? gl_lit.portal_capture(slot,rx,ry,rw,rh) : vk_frame.portal_capture(slot)
   game.set_subview(false)
   active_scene=saved
   if arch { _=game.traversal(to_str(saved.get("procedural_spec",""))) }
   M_V=saved_v M_V_SKY=saved_vsky M_VP=saved_vp M_VP_SKY=saved_sky
   ;; The matrix is one shared buffer and cast_world still points at it:
   ;; put this world's transform back, or the GL sun pass casts the props
   ;; at the other world's place.
   _=_source_to_world()
   _=gfx.subview_clip(0,0,-1,-1)
   gfx.reset_overlay_state()
   gfx.set_view_proj(M_VP,true)
   if tex<0 { return 0 }
   def int shape=arch ? (_square_gates() ? 2 : 1) : 0
   if old.len>0 && old[0]==tex && int(old[1])==shape {
      old[3]=pair old[4]=bounds old[6]=0
      for k in range(2,18) { old[5][k]=stable_vp[k] }
      return old[2]
   }
   if old.len>0 { free(old[2]) }
   def ptr buffer=gateview.window(arch,tex,shape==2)
   _windows[slot]=[tex,shape,buffer,pair,bounds,stable_vp.clone(),0]
   buffer
}

fn _draw_apertures(f64 x,f64 y,f64 z,list lens=[],list stable_vp=[]) list {
   mut list visible=[]
   if !_range_visible() || !(gfx.get_active_backend()==gfx.BACKEND_VK || _gl_windows()) || M_P.len!=18 || M_V.len!=18 { return visible }
   def list cache_vp=stable_vp.len==18 ? stable_vp : M_VP
   mut int slot=0
   for pair in game.apertures(active_scene["physics"]) {
      if slot>=3 || !is_list(pair) || pair.len!=3 || !aperture.valid(pair[0]) || !aperture.valid(pair[1]) { continue }
      def bool arch=pair[2]!=""
      def bool arch_ready=!arch || (is_dict(_peer) && _peer.get("procedural_spec","")==pair[2] && _portal_backdrop_ready(_peer))
      ;; The eye may come closer than the near plane (or stand in the gate).
      ;; Slide the picture that much further away: it is addressed by screen
      ;; pixel, so only what it covers changes. The jambs hide its edge.
      mut g=pair[0]
      if arch && abs(float(M_P[12]))>0.0000001 {
         def w=_source_to_world()
         def f64 unit=float(w[2]),room=2.2*abs(float(M_P[16])/float(M_P[12]))/unit
         def f64 off=((x-float(w[14]))/unit-g[0][0])*g[1][0]+((z-float(w[16]))/unit-g[0][2])*g[1][2]
         if abs(off)<room {
            ;; An eye in the plane itself belongs to the body's side.
            def f64 away= -_gate_side(off,true)
            g=[av.vmad(g[0],g[1],off+away*room),g[1],g[2]]
         }
      }
      def model=rmat.mat4_mul(_source_to_world(),aperture.frame(g))
      mut list bounds=aperture.rect(rmat.mat4_mul(M_VP,model),arch,int(_win_w),int(_win_h))
      if bounds.len!=4 { continue }
      if !arch_ready {
         if is_dict(_peer) && _peer.get("procedural_spec","")==pair[2] { _=_warm_portal_backdrop_step(_peer) }
         def ptr veil=_portal_veil(to_str(pair[2]),0.0)
         if veil { visible=visible.append([model,veil,-1]) }
         _portal_veiled=ticks()
         continue
      }
      if lens.len==4 {
         def int l=max(bounds[0],lens[0]),t=max(bounds[1],lens[1])
         def int r=min(bounds[0]+bounds[2],lens[0]+lens[2])
         def int b=min(bounds[1]+bounds[3],lens[1]+lens[3])
         if r<=l || b<=t { continue }
         bounds=[l,t,r-l,b-t]
      }
      def ptr buffer=_capture_window(pair,slot,bounds,cache_vp)
      if buffer { visible=visible.append([model,buffer,_windows[slot][0]]) }
      if buffer && arch && lens.len==0 {
         ;; The veil burns away once the world behind it is ready.
         def int now=ticks()
         if _portal_veiled>0 { _portal_opened=now-_portal_veiled<300000000 ? now : 0 _portal_veiled=0 }
         def f64 t=_portal_opened>0 ? float(now-_portal_opened)/700000000.0 : 1.0
         if t<1.0 {
            def ptr veil=_portal_veil(to_str(pair[2]),t)
            def near=[av.vmad(g[0],g[1],_gate_side(((x-float(_source_to_world()[14]))/float(_source_to_world()[2])-g[0][0])*g[1][0]+((z-float(_source_to_world()[16]))/float(_source_to_world()[2])-g[0][2])*g[1][2],true)*0.012),g[1],g[2]]
            if veil { visible=visible.append([rmat.mat4_mul(_source_to_world(),aperture.frame(near)),veil,-1]) }
         } else { _portal_opened=0 }
      }
      slot+=1
   }
   if slot>0 && lens.len==0 {
      gfx.set_cam_pos(x,y,z)
      _=gfx.clear_depth()
      _=gfx.clear_background(gfx.BLACK)
   }
   visible
}

fn _composite_apertures(list windows) {
   if windows.len>0 {
      gfx.reset_overlay_state()
      gfx.set_view_proj(M_VP,true)
      def bool gl=_gl_windows()
      if gl { gl_inspect.resume_view(lighting.display) }
      for win in windows {
         if gl && int(win[2])>=0 { gl_lit.bind_portal(int(win[2])) }
         gfx.set_model_matrix(win[0])
         _=gfx.draw_effect_vertices(win[1],gateview.COUNT,true)
      }
      if gl { gl_inspect.end_view() }
      gfx.set_model_matrix(M_ID)
   }
}

fn _draw_world_view(phase, f64 cam_px, f64 cam_py, f64 cam_pz) {
   gpu_timing.graphics_mark(0)
   def pt_w_on = _pt_collecting
   def pt_w0 = pt_w_on ? ticks() : 0
   def base_vp=M_VP
   if ui_profile.ui_bench_enabled() {
      if taa.requested() { M_VP=_taa_world_vp(-1,-1,false) gfx.set_view_proj(M_VP,true) }
      _draw_world_bench_fast(cam_px, cam_py, cam_pz)
      gpu_timing.graphics_mark(3)
      _finish_picture(_resolve_scene(base_vp))
      gpu_timing.graphics_mark(4)
      if pt_w_on { _pt_record(_PT_WORLD, ticks() - pt_w0) }
      return
   }
   def pt_we_on = _pt_collecting
   def pt_we_t = pt_we_on ? ticks() : 0
   def chrome_on = _chrome_visible()
   def batch_on = _batch_dump_enabled()
   def proof_on = _proof_dump_active()
   _main_loop_trace_once("[ui:world] prefs.before")
   _scene_pref_cache_update(_loaded_scene_name)
   def gui_probe_on = _gui_probe_mode_enabled()
   def gui_probe_has_scene = _ui_scene_visible()
   def bool scene_ok = is_dict(active_scene)
   def int scene_id = scene_ok ? to_int(active_scene) : 0
   def int scene_mat_mask_now = scene_ok ? int(active_scene.get("material_feature_mask", 0)) : 0
   def int scene_env_sens_now = scene_ok && active_scene.get("scene_env_sensitive_materials", false) ? 1 : 0
   def int prefs_bits = (_scene_pref_studio ? 1 : 0) | (_scene_pref_neutral ? 2 : 0) |
   (_scene_pref_reflect ? 4 : 0) | (_scene_pref_visible ? 8 : 0) |
   (_scene_pref_optical ? 16 : 0) | (_scene_pref_black_visible ? 32 : 0) |
   (show_scene ? 64 : 0) | (gui_probe_has_scene ? 128 : 0)
   def bool gui_enabled_now = _gui_enabled_now()
   def bool gui_draw_bg = world_gui_draw_bg()
   def bool proof_skybox = world_proof_skybox()
   def bool world_env_disabled_now = ui_profile.world_env_disabled()
   def bool world_env_spec_disabled_now = ui_profile.world_env_spec_disabled()
   def int env_id_sky = int(skybox_tex_id)
   def int env_id_sky_spec = int(skybox_spec_tex_id)
   def int env_id_compare = int(compare_env_tex_id)
   def int env_id_compare_spec = int(compare_env_spec_tex_id)
   def int env_id_compare_visible = int(compare_visible_env_tex_id)
   def int env_id_compare_reflect_spec = int(compare_reflect_spec_tex_id)
   def int env_id_neutral = int(neutral_env_tex_id)
   def int env_id_neutral_spec = int(neutral_env_spec_tex_id)
   def bool env_cache_allowed = !batch_on && !proof_on && !gui_probe_on &&
   _gui_env_mode == 0 && (env_id_sky >= 0 || env_id_compare >= 0 || env_id_compare_visible >= 0 || env_id_neutral >= 0)
   mut bool env_cache_hit = false
   if env_cache_allowed && _world_env_cache_valid == 1 &&
   scene_id == _we_scene_id && scene_mat_mask_now == _we_mat_mask &&
   scene_env_sens_now == _we_env_sensitive && _gui_env_mode == _we_gui_env_mode &&
   prefs_bits == _we_prefs_bits && skybox_enabled == _we_skybox_enabled &&
   gui_enabled_now == _we_gui_enabled && gui_draw_bg == _we_gui_draw_bg &&
   proof_skybox == _we_proof_skybox &&
   world_env_disabled_now == _we_env_disabled &&
   world_env_spec_disabled_now == _we_env_spec_disabled &&
   env_id_sky == _we_env_id_sky && env_id_sky_spec == _we_env_id_sky_spec &&
   env_id_compare == _we_env_id_compare && env_id_compare_spec == _we_env_id_compare_spec &&
   env_id_compare_visible == _we_env_id_compare_visible &&
   env_id_compare_reflect_spec == _we_env_id_compare_reflect_spec &&
   env_id_neutral == _we_env_id_neutral && env_id_neutral_spec == _we_env_id_neutral_spec {
      env_cache_hit = true
   }
   mut int env_tex = -1
   mut int env_spec_tex = -1
   mut bool draw_env_background = false
   mut int scene_mat_mask = 0
   if env_cache_hit {
      env_tex = _we_out_env_tex
      env_spec_tex = _we_out_env_spec_tex
      draw_env_background = _we_out_draw_bg
      scene_mat_mask = _we_out_scene_mat_mask
   } else {
      _main_loop_trace_once("[ui:world] scene_env.before")
      def _discard_scene_env_ready = _world_ensure_scene_env_ready()
      _main_loop_trace_once("[ui:world] env_textures.before")
      _main_loop_trace_once("[ui:world] mode_flags.before")
      def modes = scene_engine.mode_flags(
         _scene_pref_studio, _scene_pref_neutral, _scene_pref_reflect,
         _scene_pref_visible, _scene_pref_optical, batch_on, _gui_env_mode
      )
      def studio_env = modes.get(0, false)
      def neutral_env = modes.get(1, false)
      def compare_reflect_env = modes.get(2, false)
      def compare_visible_env = modes.get(3, false)
      def optical_spec_env = modes.get(4, false)
      def scene_info = scene_engine.scene_material_info(active_scene, studio_env, neutral_env)
      scene_mat_mask = int(scene_info.get(0, 0))
      def scene_env_sensitive_materials = scene_info.get(1, false)
      def scene_needs_reflect_spec = scene_info.get(2, false)
      def scene_needs_optical_spec = scene_info.get(3, false)
      def feature_fallback_env = scene_info.get(4, false)
      _main_loop_trace_once("[ui:world] generated_envs.before")
      _world_ensure_generated_envs(
         batch_on, proof_on, gui_probe_on, studio_env, neutral_env, compare_reflect_env,
         compare_visible_env, optical_spec_env, feature_fallback_env
      )
      _main_loop_trace_once("[ui:world] generated_envs.after")
      def env_tex_map = _world_env_textures()
      _main_loop_trace_once("[ui:world] override.before")
      def override_pair = scene_engine.scene_override_pair(
         env_tex_map, studio_env, neutral_env, compare_reflect_env, compare_visible_env,
         optical_spec_env, feature_fallback_env, scene_env_sensitive_materials,
         scene_needs_reflect_spec, scene_needs_optical_spec, batch_on,
         _gui_env_mode, _scene_pref_black_visible,
         world_env_disabled_now, world_env_spec_disabled_now
      )
      def fallback_pair = _world_proof_batch_env_fallbacks(
         int(override_pair.get(0, -1)), int(override_pair.get(1, -1)), proof_on, batch_on,
         scene_env_sensitive_materials, scene_needs_reflect_spec, scene_needs_optical_spec, compare_visible_env
      )
      _main_loop_trace_once("[ui:world] background.before")
      def bg_state = _world_env_background_state(
         int(fallback_pair.get(0, -1)), int(fallback_pair.get(1, -1)),
         batch_on, proof_on, gui_probe_on, gui_probe_has_scene, compare_visible_env
      )
      def env_pair = scene_engine.normalize_pair(
         env_tex_map, int(bg_state.get(0, -1)), int(bg_state.get(1, -1)),
         batch_on, proof_on, scene_needs_optical_spec
      )
      env_tex = int(env_pair.get(0, -1))
      env_spec_tex = int(env_pair.get(1, -1))
      draw_env_background = bg_state.get(2, false)
      if env_cache_allowed {
         _we_scene_id = scene_id
         _we_mat_mask = scene_mat_mask_now
         _we_env_sensitive = scene_env_sens_now
         _we_gui_env_mode = _gui_env_mode
         _we_prefs_bits = prefs_bits
         _we_skybox_enabled = skybox_enabled
         _we_gui_enabled = gui_enabled_now
         _we_gui_draw_bg = gui_draw_bg
         _we_proof_skybox = proof_skybox
         _we_env_disabled = world_env_disabled_now
         _we_env_spec_disabled = world_env_spec_disabled_now
         _we_env_id_sky = int(skybox_tex_id)
         _we_env_id_sky_spec = int(skybox_spec_tex_id)
         _we_env_id_compare = int(compare_env_tex_id)
         _we_env_id_compare_spec = int(compare_env_spec_tex_id)
         _we_env_id_compare_visible = int(compare_visible_env_tex_id)
         _we_env_id_compare_reflect_spec = int(compare_reflect_spec_tex_id)
         _we_env_id_neutral = int(neutral_env_tex_id)
         _we_env_id_neutral_spec = int(neutral_env_spec_tex_id)
         _we_out_env_tex = env_tex
         _we_out_env_spec_tex = env_spec_tex
         _we_out_draw_bg = draw_env_background
         _we_out_scene_mat_mask = scene_mat_mask
         _world_env_cache_valid = 1
      } else {
         _world_env_cache_valid = 0
      }
   }
   ;; A cached environment is independent of the camera's world position.
   ;; The renderer already deduplicates unchanged coordinates.
   gfx.set_cam_pos(cam_px, cam_py, cam_pz)
   gfx.set_env_tex(env_tex)
   gfx.set_env_spec_tex(env_spec_tex)
   _world_trace_parity(env_tex, env_spec_tex, draw_env_background, scene_mat_mask, batch_on, proof_on, gui_probe_on)
   _cam_px_cache, _cam_py_cache = cam_px, cam_py
   _cam_pz_cache = cam_pz
   if pt_we_on { _pt_record(_PT_W_ENV, ticks() - pt_we_t) }
   def pt_wp_on = pt_we_on
   def pt_wp_t = pt_wp_on ? ticks() : 0
   def bool taa_on = taa.requested()
   if taa_on {
      M_VP=_taa_world_vp(env_tex,env_spec_tex,draw_env_background)
      gfx.set_view_proj(M_VP,true)
   }
   def bool atmosphere=_atmosphere && !proof_on && !proof_skybox && !batch_on && !gui_probe_on &&
   _gui_env_mode==0 && !_scene_pref_studio && !_scene_pref_neutral && !_scene_pref_black_visible
   mut any surface=0
   mut bool voxel_shadowed=false
   if gui_probe_has_scene && scene_ok {
      def bool locked = _visibility_locked()
      if !locked && voxel_edit.active() {
         ;; Stream before generating the shadow map so the caster mesh and the
         ;; visible geometry use the same live voxel revision this frame.
         def authored=_source_to_world()
         def f64 vx=M_V[14],vy=M_V[15],vz=M_V[16]
         def f64 eye_x=-(float(M_V[2])*vx+float(M_V[3])*vy+float(M_V[4])*vz)
         def f64 eye_y=-(float(M_V[6])*vx+float(M_V[7])*vy+float(M_V[8])*vz)
         def f64 eye_z=-(float(M_V[10])*vx+float(M_V[11])*vy+float(M_V[12])*vz)
         _=voxel_edit.camera_focus(authored,eye_x,eye_y,eye_z)
         voxel_shadowed=postfx.prepare_voxel_shadow(active_scene,authored,_active_scene_model_matrix(),M_VP,APP_BG)
      } else {
         if !locked && detail.sync_scene(active_scene) { _static_world_redraw(2) }
         def model=_active_scene_model_matrix()
         def bool has_surfaces = !locked && detail.has_surfaces()
         def bool deform_free = !locked && !_pose_active() && !_mesh_active()
         def authored=(has_surfaces || (!locked && detail.uses_irradiance())) ? _source_to_world() : model
         detail.bind_irradiance(authored,deform_free)
         if has_surfaces && deform_free {
            ;; Recover the eye from the view used for this frame, including embedded cameras.
            def f64 vx=M_V[14], vy=M_V[15], vz=M_V[16]
            def f64 eye_x=-(float(M_V[2])*vx+float(M_V[3])*vy+float(M_V[4])*vz)
            def f64 eye_y=-(float(M_V[6])*vx+float(M_V[7])*vy+float(M_V[8])*vz)
            def f64 eye_z=-(float(M_V[10])*vx+float(M_V[11])*vy+float(M_V[12])*vz)
            surface=detail.select_mesh(authored,eye_x,eye_y,eye_z)
         }
         def depth_surface=is_dict(surface) && !surface.get("impostor",false) ? surface : 0
         if lighting.shadows && _range_visible() {
            active_scene["cast_world"]=_source_to_world()
         } elif active_scene.contains("cast_world") { active_scene.remove("cast_world") }
         postfx.prepare_scene(active_scene,is_dict(depth_surface) ? authored : model,M_VP,APP_BG,depth_surface,
            deform_free && !APP_WIRE && !_anim_enabled &&
            !active_scene.get("anim_playing",false) && !active_scene.get("anim_time_override",false) &&
            !active_scene.get("physics",false),
            atmosphere && cam_py > -1.7)
      }
   } elif detail.uses_irradiance() { detail.bind_irradiance(M_ID,false) }
   gpu_timing.graphics_mark(1)
   def pt_wsky_on = pt_we_on
   def pt_wsky_t = pt_wsky_on ? ticks() : 0
   if pt_wp_on { _pt_record(_PT_W_POST, pt_wsky_t - pt_wp_t) }
   ;; On the outdoor meadow surface, defer skybox until after opaque
   ;; terrain/grass/trees/scene so Early-Z (depth LEQUAL, write off) skips
   ;; ~65-70% of sky/cloud pixels. (Buried-hall glass is below y=-1.7.)
   ;; The translucent grid needs the sky behind it: drawn first it blended with
   ;; the clear color, and the late sky then painted over it. Scenes with their
   ;; own terrain keep the late sky, since the terrain covers the grid anyway.
   def list helpers=_world_grid_wanted(chrome_on,gui_probe_on,gui_probe_has_scene)
   def bool grid_first=(helpers[0] || helpers[1]) && !(is_dict(active_scene) && show_scene && game.backdrop_ready(active_scene))
   def bool defer_sky=atmosphere && !grid_first && !ui_profile.env_present_cached("NY_SKY_EARLY") &&
   (cam_py > -1.7 || !(is_dict(active_scene) && (bool(active_scene.get("has_blend",false)) || bool(active_scene.get("has_optical",false)))))
   gate_stand_in.set_live(gfx.get_active_backend()==gfx.BACKEND_VK || _gl_windows())
   if _range_visible() && is_dict(_peer) && !_portal_backdrop_ready(_peer) && (gfx.get_active_backend()==gfx.BACKEND_VK || _gl_windows()) {
      _=_warm_portal_backdrop_step(_peer)
   }
   ;; The sun has seen the whole body; from here it is drawn cut at the gate.
   if _body_gate.len>0 { _resident_avatar(_body_scene,false) }
   def windows=_draw_apertures(cam_px,cam_py,cam_pz,[],base_vp)
   if !defer_sky { _draw_world_skybox(draw_env_background,atmosphere ? -2 : env_tex) }
   gpu_timing.graphics_mark(2)
   if pt_wsky_on { _pt_record(_PT_W_SKY, ticks() - pt_wsky_t) }
   _main_loop_trace_once("[ui:world] grid_scene.before")
   def bool group_trace = ui_profile.group_trace_enabled()
   if group_trace { ui_profile.print_text("[ui:world] grid_scene.begin") }
   ;; The editor grid is depth-cleared before geometry; it has no history
   ;; depth to reproject. Leave its camera unjittered. The scene draw below
   ;; sets the jittered M_VP just before the depth-writing geometry.
   if taa_on { gfx.set_view_proj(base_vp,true) }
   ;; The engine supplies its own projection. Group the browser scene and
   ;; dynamic props into a single shadow pass before the 2D HUD.
   if os()=="web" { gfx.begin_mode_3d({"pos":[cam_px,cam_py,cam_pz],"view_projection":M_VP}) }
   _draw_world_grid_and_scene(phase, cam_px, cam_pz, chrome_on, gui_probe_on, gui_probe_has_scene,surface,voxel_shadowed,atmosphere)
   ;; Submit opaque procedural ground before the far-plane sky. Keep
   ;; outlines, translucent effects and portals in their later pass.
   if _range_visible() && active_scene.get("draw_ground",false) {
      def ground_world=_source_to_world()
      gfx.reset_overlay_state()
      gfx.set_view_proj(M_VP,true)
      gfx.set_model_matrix(ground_world)
      def bool gl_ground=_gl_windows()
      if gl_ground { gl_inspect.resume_view(lighting.display) }
      game.draw_ground(active_scene["physics"],ground_world)
      if gl_ground { gl_inspect.end_view() }
      gfx.set_model_matrix(M_ID)
      gfx.set_unlit(false)
   }
   gpu_timing.graphics_mark(9)
   if defer_sky { _draw_world_skybox(draw_env_background,atmosphere ? -2 : env_tex) }
   gpu_timing.graphics_mark(10)
   _extension_pass("opaque")
   _composite_apertures(windows)
   if _range_visible() {
      gfx.reset_overlay_state()
      gfx.set_view_proj(M_VP,true)
      gfx.set_unlit(true)
      gfx.set_model_matrix(_source_to_world())
      def bool gl_props=gfx.get_active_backend()==gfx.BACKEND_GL && !gl_state._soft_enabled() && !gl_state._gl_preview_textures() && !APP_WIRE
      if gl_props { gl_inspect.resume_view(lighting.display) }
      ;; Falling snow smears in the temporal pass, so it waits for its end.
      _=game.draw_crisp(taa.requested() && gfx.vk_available() && !dof.requested() ? 1 : 0)
      game.draw_world(active_scene["physics"],_source_to_world())
      _=game.draw_crisp(0)
      _draw_cut_body()
      if gl_props { gl_inspect.end_view() }
      gfx.set_model_matrix(M_ID)
      gfx.set_unlit(false)
   }
   ;; Composite the water after both scene meshes and procedural props. It
   ;; tests their depth without hiding submerged geometry behind a solid lid.
   if atmosphere { _draw_meadow(true,true) }
   if _range_visible() && active_scene.get("draw_ground",false) && game.draw_water(active_scene["physics"],0) {
      ;; Block water reads the finished picture through its ripples.
      gfx.reset_overlay_state()
      gfx.set_view_proj(M_VP,true)
      gfx.set_unlit(true)
      gfx.set_model_matrix(_source_to_world())
      def bool gl_water=_gl_windows()
      if gl_water { gl_inspect.resume_view(lighting.display) _=gl_lit.capture_scene() }
      else { _=gfx.renderer_capture_scene_color_resume_pass(true) }
      _=game.draw_water(active_scene["physics"],_source_to_world())
      if gl_water { gl_lit.clear_capture() gl_inspect.end_view() }
      else { _=gfx.renderer_clear_scene_color_capture() }
      gfx.set_model_matrix(M_ID)
      gfx.set_unlit(false)
   }
   if _range_visible() && game.hook_has("subview") && (!is_dict(_body_scene) || to_int(_body_scene)==to_int(active_scene)) {
      _draw_subview(phase,cam_px,cam_py,cam_pz,gui_probe_on,gui_probe_has_scene,env_tex,draw_env_background,atmosphere)
   }
   gpu_timing.graphics_mark(3)
   if os()=="web" { gfx.end_mode_3d() }
   if group_trace { ui_profile.print_text("[ui:world] grid_scene.after") }
   ;; Finish the scene before drawing the editor gizmo, path-traced preview
   ;; and GUI. In particular do not sample a reused frame containing UI.
   _extension_pass("before_post")
   def bool spatial=_resolve_scene(base_vp)
   if _range_visible() && game.draw_crisp(2) {
      gfx.reset_overlay_state()
      gfx.set_view_proj(M_VP,true)
      gfx.set_unlit(true)
      gfx.set_model_matrix(_source_to_world())
      _=game.draw_crisp(3)
      gfx.set_model_matrix(M_ID)
      gfx.set_unlit(false)
   }
   _finish_picture(spatial)
   _extension_pass("after_post")
   gpu_timing.graphics_mark(4)
   if _gui_show_editor && _gui_visible && !proof_on && !batch_on { _=passes.capture() }
   _main_loop_trace_once("[ui:world] gizmo.before")
   if group_trace { ui_profile.print_text("[ui:world] gizmo.begin") }
   def pt_wg_on = _pt_collecting
   def pt_wg_t = pt_wg_on ? ticks() : 0
   if !passes.active() && !_pose_active() && !_mesh_active() {
      def part_outline=_draw_selected_part_outline()
      _draw_scene_world_gizmo(!part_outline)
   }
   gpu_timing.graphics_mark(5)
   if pt_wg_on { _pt_record(_PT_W_GIZMO, ticks() - pt_wg_t) }
   if group_trace { ui_profile.print_text("[ui:world] gizmo.after") }
   _main_loop_trace_once("[ui:world] done")
   if group_trace { ui_profile.print_text("[ui:world] done") }
   if pt_w_on { _pt_record(_PT_WORLD, ticks() - pt_w0) }
   return
}

;; A picture-in-picture camera the game asks for (game.subview: a rifle
;; scope). The world is drawn again from `from` along `dir`, magnified by
;; `power` about the point the axis projects to on screen, inside `rect`
;; only (a scissor clip and a depth clear of that rectangle). The frame as
;; it was is captured first so the game can restore what lies outside its
;; lens; without a capture nothing is drawn. NY_SCOPE_PIP=0 turns it off.
fn _subview_cull_vp(list ps,list vs,int rx,int ry,int rw,int rh) list {
   ;; The subview projection narrowed so its clip box is the inset rectangle
   ;; (2 px margin): planes for culling, not for drawing.
   def fb=gfx.framebuffer_size_f64(960.0,540.0)
   def f64 fw=max(1.0,float(fb[0])),fh=max(1.0,float(fb[1]))
   def f64 x0=2.0*(float(rx)-2.0)/fw-1.0,x1=2.0*(float(rx+rw)+2.0)/fw-1.0
   def f64 ya=1.0-2.0*(float(ry)-2.0)/fh,yb=1.0-2.0*(float(ry+rh)+2.0)/fh
   ;; Either y convention: cover the rectangle and its mirror.
   def f64 y0=min(min(ya,yb),min(-ya,-yb)),y1=max(max(ya,yb),max(-ya,-yb))
   mut list c=rmat.mat4_identity()
   for k in range(16) { c[2+k]=float(ps[2+k]) }
   def f64 sx=2.0/max(0.0001,x1-x0),ox=(x1+x0)/max(0.0001,x1-x0)
   def f64 sy=2.0/max(0.0001,y1-y0),oy=(y1+y0)/max(0.0001,y1-y0)
   for col in range(4) {
      def f64 w=float(ps[5+col*4])
      c[2+col*4]=sx*float(ps[2+col*4])-ox*w
      c[3+col*4]=sy*float(ps[3+col*4])-oy*w
   }
   rmat.mat4_mul(c,vs)
}

fn _draw_subview(phase,f64 cam_px,f64 cam_py,f64 cam_pz,bool gui_probe_on,bool gui_probe_has_scene,int env_tex,bool draw_env_background,bool atmosphere) {
   if !ui_profile.env_toggle_cached("NY_SCOPE_PIP",true) || M_P.len!=18 || M_V.len!=18 { return }
   def physics=active_scene["physics"]
   def dict req=game.subview(physics)
   if req.len==0 { return }
   def list rect=req.get("rect",[])
   def list from=req.get("from",[]),dir=req.get("dir",[]),up=req.get("up",[0.0,1.0,0.0])
   if rect.len!=4 || from.len!=3 || dir.len!=3 || up.len!=3 { return }
   def int rx=int(rect[0]),ry=int(rect[1]),rw=int(rect[2]),rh=int(rect[3])
   if rw<2 || rh<2 { return }
   def f64 power=max(1.0,float(req.get("power",1.0)))
   def w=_source_to_world()
   def f64 fx=float(w[2])*float(from[0])+float(w[6])*float(from[1])+float(w[10])*float(from[2])+float(w[14])
   def f64 fy=float(w[3])*float(from[0])+float(w[7])*float(from[1])+float(w[11])*float(from[2])+float(w[15])
   def f64 fz=float(w[4])*float(from[0])+float(w[8])*float(from[1])+float(w[12])*float(from[2])+float(w[16])
   def f64 dx=float(w[2])*float(dir[0])+float(w[6])*float(dir[1])+float(w[10])*float(dir[2])
   def f64 dy=float(w[3])*float(dir[0])+float(w[7])*float(dir[1])+float(w[11])*float(dir[2])
   def f64 dz=float(w[4])*float(dir[0])+float(w[8])*float(dir[1])+float(w[12])*float(dir[2])
   def f64 ux=float(w[2])*float(up[0])+float(w[6])*float(up[1])+float(w[10])*float(up[2])
   def f64 uy=float(w[3])*float(up[0])+float(w[7])*float(up[1])+float(w[11])*float(up[2])
   def f64 uz=float(w[4])*float(up[0])+float(w[8])*float(up[1])+float(w[12])*float(up[2])
   ;; Where the axis lands in the live view: the image centre.
   def f64 vx=float(M_V[2])*dx+float(M_V[6])*dy+float(M_V[10])*dz
   def f64 vy=float(M_V[3])*dx+float(M_V[7])*dy+float(M_V[11])*dz
   def f64 vz=float(M_V[4])*dx+float(M_V[8])*dy+float(M_V[12])*dz
   def P=M_P
   def f64 cw=float(P[5])*vx+float(P[9])*vy+float(P[13])*vz
   if cw<=0.000001 || abs(float(P[13]))<0.000001 { return }
   def f64 nx=(float(P[2])*vx+float(P[6])*vy+float(P[10])*vz)/cw
   def f64 ny=(float(P[3])*vx+float(P[7])*vy+float(P[11])*vz)/cw
   ;; The projection's own centre (a docked view is off-axis).
   def f64 ox=float(P[10])/float(P[13]),oy=float(P[11])/float(P[13])
   mut list ps=rmat.mat4_identity()
   for k in range(16) { ps[2+k]=float(P[2+k]) }
   for c in range(4) {
      def f64 wc=float(P[5+c*4])
      ps[2+c*4]=power*float(P[2+c*4])+(nx-power*ox)*wc
      ps[3+c*4]=power*float(P[3+c*4])+(ny-power*oy)*wc
   }
   def f64 dl=sqrt(dx*dx+dy*dy+dz*dz)
   if dl<0.000001 { return }
   def vs=rmat.mat4_look_at_into_xyz(fx,fy,fz,fx+dx/dl,fy+dy/dl,fz+dz/dl,ux,uy,uz,rmat.mat4_identity())
   mut list vsky=rmat.mat4_identity()
   for k in range(16) { vsky[2+k]=float(vs[2+k]) }
   vsky[14]=0.0 vsky[15]=0.0 vsky[16]=0.0
   def bool gl=!gfx.vk_available()
   if gl {
      gfx.reset_overlay_state()
      def int kept=gl_lit.portal_capture(3)
      if kept<=0 { return }
      req["tex"]=kept
      req["flip"]=true
   } else {
      if !gfx.renderer_capture_scene_color_resume_pass() { return }
      ;; Keep the capture's texture: an optical scene part drawn in the pass
      ;; clears the active capture.
      req["tex"]=vk_frame.scene_color_capture_texture_id()
   }
   def saved_vp=M_VP,saved_sky=M_VP_SKY,saved_v=M_V,saved_vsky=M_V_SKY
   M_V=vs
   M_V_SKY=vsky
   M_VP=rmat.mat4_mul(ps,vs)
   M_VP_SKY=rmat.mat4_mul(ps,vsky)
   ;; The objective has its own eye and magnification. Capture only
   ;; the portion inside the lens before rendering the local scope view.
   M_P=ps
   def windows=_draw_apertures(fx,fy,fz,rect)
   M_P=P
   gfx.set_cam_pos(fx,fy,fz)
   _=gfx.subview_clip(rx,ry,rw,rh)
   _=gfx.clear_depth(rx,ry,rw,rh)
   game.set_subview(true)
   def bool tr=ui_profile.env_truthy_cached("NY_SCOPE_TRACE")
   def int t0=tr ? ticks() : 0
   def int n0=tr ? vk_tally._frame_triangles : 0
   _draw_world_skybox(draw_env_background,atmosphere ? -2 : env_tex)
   if gl { gl_lit.nest(true,fx,fy,fz) }
   ;; Only the scene parts inside the scope's own narrow frustum.
   _=gfx.renderer_subview_culling(true,_subview_cull_vp(ps,vs,rx,ry,rw,rh))
   _draw_world_grid_and_scene(phase,fx,fz,false,gui_probe_on,gui_probe_has_scene,0,false,atmosphere)
   def list seen=gfx.renderer_subview_culling(false)
   _composite_apertures(windows)
   gfx.reset_overlay_state()
   gfx.set_view_proj(M_VP,true)
   gfx.set_unlit(true)
   gfx.set_model_matrix(w)
   def bool gl_props=gfx.get_active_backend()==gfx.BACKEND_GL && !gl_state._soft_enabled() && !gl_state._gl_preview_textures() && !APP_WIRE
   if gl_props { gl_inspect.resume_view(lighting.display) }
   game.draw_ground(physics,w)
   _=game.draw_water(physics,w)
   game.draw_world(physics,w)
   if gl_props { gl_inspect.end_view() }
   if gl { gl_lit.nest(false,0.0,0.0,0.0) }
   gfx.set_model_matrix(M_ID)
   gfx.set_unlit(false)
   if atmosphere { _draw_meadow(true,true) }
   if tr {
      ui_profile.print_text("[scope:pass] cpu_us="+to_str((ticks()-t0)/1000)+" triangles="+to_str(vk_tally._frame_triangles-n0)+" parts="+to_str(seen[0])+"/"+to_str(seen[1]))
   }
   game.set_subview(false)
   M_V=saved_v
   M_V_SKY=saved_vsky
   M_VP=saved_vp
   M_VP_SKY=saved_sky
   _=gfx.subview_clip(0,0,-1,-1)
   gfx.reset_overlay_state()
   gfx.set_cam_pos(cam_px,cam_py,cam_pz)
   gfx.set_view_proj(M_VP,true)
   gfx.set_unlit(true)
   gfx.set_model_matrix(w)
   game.subview_done(physics,req)
   _=gfx.renderer_clear_scene_color_capture()
   gfx.reset_overlay_state()
   gfx.set_view_proj(M_VP,true)
   gfx.set_model_matrix(M_ID)
   gfx.set_unlit(false)
}

fn _draw_selected_part_outline() bool {
   if !_gui_show_editor || _scene_selected || !_viewport_helpers || !_viewport_bounds || !_active_scene_valid() ||
   _proof_dump_active() || _gui_probe_mode_enabled() { return false }
   def idx=viewer_hierarchy.selected_part()
   if idx<0 { return false }
   def b=mesh_selection.group_bounds(active_scene,_active_scene_model_matrix(),viewer_hierarchy.selected_parts())
   if b.len!=6 { return false }
   def span=max(float(b[3])-float(b[0]),max(float(b[4])-float(b[1]),float(b[5])-float(b[2])))
   def pad=max(0.001,span*0.008)
   gfx.clear_depth()
   gfx.set_model_matrix(M_ID)
   gfx.set_unlit(true)
   world_gizmo.draw_box_corners(b[0]-pad,b[1]-pad,b[2]-pad,b[3]+pad,b[4]+pad,b[5]+pad,gui.theme_color_alpha("accent",0.9),1.5,max(pad*2.0,span*0.18),true)
   gfx.set_unlit(false)
   true
}

fn _present_loading_frame(stage,file="") {
   if ui_profile.headless_enabled() || !_app_win { return false }
   poll_events()
   if should_close(_app_win) { return false }
   _sync_window_size_from_live()
   if !gfx.begin_frame() { return false }
   _prepare_gui_overlay_pass()
   viewer_loading.draw_startup_status([0.0,0.0,_win_w,_win_h],_ui_display_font(),_ui_loading_font(),stage,file,_gui_scale,0.0)
   _workspace_boot_overlay()
   def ok = gfx.end_frame()
   poll_events()
   ok
}

fn render_thread_obj() bool {
   "Draw one full renderer frame for the current UI state."
   _workspace_boot_scene_drawn=false
   _workspace_boot_draw_failed=false
   _=_engine_theme_tick()
   _=_observe_part_visibility()
   def int prep_t = _loop_measure ? ticks() : 0
   def phase = _render_phase
   if phase < 0.0 { return false }
   ;; The renderer follows the window by itself. A resize event lost while the
   ;; workspace opens must not leave the picture laid out for the old size.
   if !ui_profile.headless_enabled() && _sync_window_size_from_live() { _sync_projection_from_camera() }
   asset_preview.prepare((_gui_show_editor || _gui_show_browser) && _gui_enabled_now(),!_term_open)
   def render_trace = ui_profile.group_trace_enabled()
   if _ui_static_world_fast_enabled() && total_frames >= 2 && _ui_static_update_clean() && _prepare_static_world_visual_fast(true, false) {
      def load_color = _main_loop_force_full_render ? false : _static_world_color_reuse_allowed(true)
      if render_trace {
         ui_profile.print_text("[ui:render] static force=" + to_str(_main_loop_force_full_render) +
            " load_color=" + to_str(load_color) +
            " color_frames=" + to_str(_static_world_color_reuse_frames) +
            " redraw=" + to_str(_static_world_redraw_frames))
      }
      if load_color { _render_set_next_frame_load_color(true) }
      _ui_set_update_stage("render.static.begin_frame")
      def int begin_t = _loop_measure ? ticks() : 0
      if _loop_measure {
         _loop_render_static = true
         _loop_render_prep_ns = begin_t - prep_t
      }
      if !_pt_begin_frame() {
         if load_color { _render_set_next_frame_load_color(false) }
         return false
      }
      def int draw_t = _loop_measure ? ticks() : 0
      if _loop_measure { _loop_render_begin_ns = draw_t - begin_t }
      _ui_set_update_stage("render.static.draw")
      def bool skip_world = _static_world_skip_draw_now(load_color)
      def bool did_draw = !skip_world || APP_STATS
      def int pt_draw_t = (_pt_collecting && did_draw) ? ticks() : 0
      if !skip_world {
         _draw_static_world_visual_fast(load_color, true)
      } else {
         _main_loop_world_cached=true
      }
      if APP_STATS { _draw_runtime_overlay_after_world(load_color) }
      if _pt_collecting && did_draw { _pt_record(_PT_DRAW, ticks() - pt_draw_t) }
      _ui_set_update_stage("render.static.end_frame")
      def int end_t = _loop_measure ? ticks() : 0
      if _loop_measure { _loop_render_draw_ns = end_t - draw_t }
      if !_pt_end_frame() {
         _static_world_color_reuse_reset()
         return false
      }
      if _loop_measure { _loop_render_end_ns = ticks() - end_t }
      _static_world_color_reuse_note(load_color)
      return true
   }
   if render_trace {
      ui_profile.print_text("[ui:render] full force=" + to_str(_main_loop_force_full_render) +
         " static=" + to_str(_ui_static_world_fast_enabled()) +
         " tf=" + to_str(total_frames))
   }
   _main_loop_trace_once("[ui:render] begin_frame.before")
   _ui_set_update_stage("render.begin_frame")
   def pt_b_t = _loop_measure || ui_profile.studio_bench_enabled() ? ticks() : 0
   if _loop_measure { _loop_render_prep_ns = pt_b_t - prep_t }
   if !_pt_begin_frame() {
      if ui_profile.gui_trace_enabled() {
         def _discard_72 = ui_profile.print_text("[ui:frame] skip reason=begin_frame_false")
      }
      _main_loop_trace_once("[ui:render] begin_frame.false")
      return false
   }
   if _loop_measure || ui_profile.studio_bench_enabled() { _loop_render_begin_ns = ticks() - pt_b_t }
   _main_loop_trace_once("[ui:render] begin_frame.after")
   _main_loop_trace_once("[ui:render] draw.before")
   _ui_set_update_stage("render.draw")
   if render_trace { ui_profile.print_text("[ui:render] draw_frame.begin") }
   def pt_draw_t = _loop_measure ? ticks() : 0
   _draw_frame(phase, _term_open)
   if _loop_measure { _loop_render_draw_ns = ticks() - pt_draw_t }
   if render_trace { ui_profile.print_text("[ui:render] draw_frame.after") }
   _main_loop_trace_once("[ui:render] draw.after")
   _main_loop_trace_once("[ui:render] end_frame.before")
   _ui_set_update_stage("render.end_frame")
   if render_trace { ui_profile.print_text("[ui:render] end_frame.begin") }
   def pt_e_t = _loop_measure ? ticks() : 0
   def bool submitted=_pt_end_frame()
   if submitted && _static_world_redraw_frames>0 { _static_world_redraw_frames-=1 }
   if _loop_measure { _loop_render_end_ns = ticks() - pt_e_t }
   if render_trace { ui_profile.print_text("[ui:render] end_frame.after") }
   _main_loop_trace_once("[ui:render] end_frame.after")
   submitted
}

fn _draw_frame(f64 phase, bool term_open) {
   def int t0 = _pt_collecting ? ticks() : 0
   _draw_frame_impl(phase,term_open)
   if _pt_collecting { _pt_record(_PT_DRAW, ticks() - t0) }
}

;; The matrix every loaded part is drawn through belongs to the scene on
;; screen. Loading its neighbour or refitting it later left another scene's
;; fit here, which moved the player's body away from the eye by a part in a
;; thousand of the distance to the origin.
fn _hold_scene_fit() {
   if !is_dict(active_scene) || bool(active_scene.get("fit_applied",false)) { return }
   if float(M_SP[2])==float(active_scene.get("fit_scale",1.0)) && float(M_SP[14])==float(active_scene.get("fit_tx",0.0)) &&
   float(M_SP[15])==float(active_scene.get("fit_ty",0.0)) && float(M_SP[16])==float(active_scene.get("fit_tz",0.0)) { return }
   _apply_scene_fit_transform(active_scene)
}

fn _draw_frame_impl(f64 phase, bool term_open) {
   _hold_scene_fit()
   passes.reset_frame()
   def cam_px = _cam_px_cache
   def cam_py = _cam_py_cache
   def cam_pz = _cam_pz_cache
   def trace = _gui_show_editor || ui_profile.trace_enabled() || ui_profile.render_introspect_enabled() || APP_STATS || ui_profile.studio_bench_enabled()
   def t0 = trace ? ticks() : 0
   if _ui_debug_enabled == 1 {
      def cur_to = term_open ? 1 : 0
      if _last_draw_world_state != 1 || cur_to != _last_term_open_state {
         _last_draw_world_state = 1
         _last_term_open_state = cur_to
         _dbg_ui("[ui] draw mode: term_open=" + to_str(term_open) + " world_pass=true")
      }
   }
   gfx.set_view_proj(M_VP)
   try {
      _draw_world(phase, cam_px, cam_py, cam_pz)
   } catch err {
      ui_profile.eprint_text("[ui:panic] stage=draw.world frame=" + to_str(total_frames))
      panic(err)
   }
   if ui_profile.ui_bench_enabled() {
      return
   }
   if _gui_show_editor && _gui_visible && passes.active() && !_proof_dump_active() && !_batch_dump_enabled() {
      _prepare_gui_overlay_pass()
      def area=_gui_dock_ready ? gui.dock_spacer_rect("engine","@viewport") : []
      def r=area.len==4 && float(area.get(2))>0.0 ? area : [0.0,0.0,_win_w,_win_h]
      if !passes.draw(float(r[0]),float(r[1]),float(r[2]),float(r[3])) {
         gfx.draw_rect(float(r[0]),float(r[1]),float(r[2]),float(r[3]),[0.035,0.035,0.035,1.0])
         gfx.draw_text(_ui_font(),passes.current_label(APP_WIRE,lighting.display)+" - not produced this frame",float(r[0])+12.0,float(r[1])+34.0,gui.theme_color("text_dim"))
      }
   } else { _draw_path_traced_view() }
   if trace {
      def t1 = ticks()
      _last_world_ms = ui_profile.ms_between(t1, t0)
      _main_loop_trace_once("[ui:draw] ui.before")
      try {
         _draw_ui(phase, term_open)
      } catch err {
         ui_profile.eprint_text("[ui:panic] stage=draw.ui frame=" + to_str(total_frames) +
            " update_stage=" + _ui_update_stage)
         panic(err)
      }
      _main_loop_trace_once("[ui:draw] ui.after")
      def t2 = ticks()
      _last_ui_ms = ui_profile.ms_between(t2, t1)
   } else {
      _main_loop_trace_once("[ui:draw] ui.before")
      try {
         _draw_ui(phase, term_open)
      } catch err {
         ui_profile.eprint_text("[ui:panic] stage=draw.ui frame=" + to_str(total_frames) +
            " update_stage=" + _ui_update_stage)
         panic(err)
      }
      _main_loop_trace_once("[ui:draw] ui.after")
   }
}

fn _render_thread_world_only_fast(draw_overlay=false) {
   def phase = _render_phase
   if phase < 0.0 { return false }
   if !gfx.begin_frame() { return false }
   gfx.set_view_proj(M_VP)
   _draw_world(phase, _cam_px_cache, _cam_py_cache, _cam_pz_cache)
   _draw_path_traced_view()
   if draw_overlay { def _discard_80 = _draw_runtime_overlay_after_world(false) }
   gfx.end_frame()
}

fn _render_thread_static_world_visual_direct(load_color=false) {
   if load_color { _render_set_next_frame_load_color(true) }
   if !gfx.begin_frame() {
      if load_color { _render_set_next_frame_load_color(false) }
      return false
   }
   if !_static_world_skip_draw_now(load_color) {
      _draw_static_world_visual_fast(load_color)
   }
   if !gfx.end_frame() {
      _static_world_color_reuse_reset()
      return false
   }
   true
}

fn _bench_draw_world_only_fast() {
   gpu_timing.graphics_mark(0)
   _prepare_bench_light_prepass()
   _draw_active_scene_fast_or_fallback()
   gpu_timing.graphics_mark(3)
}

fn _render_bench_frame() bool {
   if ui_profile.bench_enabled(ui_profile.profile_dump_enabled(ui_profile.trace_enabled())) {
      def t0 = ticks()
      if !_render_begin_frame() { return false }
      def t1 = ticks()
      _bench_draw_world_only_fast()
      def t2 = ticks()
      def bool submitted = _render_end_frame()
      def t3 = ticks()
      if submitted { ui_profile.bench_record(t1 - t0, t2 - t1, t3 - t2) }
      return submitted
   }
   if !_render_begin_frame() { return false }
   _bench_draw_world_only_fast()
   _render_end_frame()
}

fn _render_thread_obj_fast_bench() {
   if !_anim_enabled {
      return _render_bench_frame()
   }
   def now = ticks()
   if _last_frame_time == 0 { _last_frame_time = now }
   _current_frame_time = (now - _last_frame_time) / 1000000000.0
   _last_frame_time = now
   _frame_time_accum += _current_frame_time
   _render_set_frame_time_sec(_frame_time_accum)
   _render_bench_frame()
}

fn _render_thread_obj_sim_bench_fast() { _render_bench_frame() }

fn _fast_view_sync_live_keys() bool {
   ;; Escape is an event-owned action. Re-polling a held Escape after the
   ;; first event released scene focus would close the viewer unexpectedly.
   if key_down(_app_win, uin.KEY_ESCAPE) || key_down(_app_win, 0xFF1B) { return false }
   if _app_poll_f1_hotkey() {
      return false
   }
   if !_camera_keyboard_nav_allowed(false,false) {
      if _ui_move_input_active() { _clear_camera_input_state() }
      return true
   }
   _move_w = key_down(_app_win, uin.KEY_W)
   _move_a = key_down(_app_win, uin.KEY_A)
   _move_s = key_down(_app_win, uin.KEY_S)
   _move_d = key_down(_app_win, uin.KEY_D)
   _move_space = key_down(_app_win, uin.KEY_SPACE)
   _move_shift = key_down(_app_win, uin.KEY_LEFT_SHIFT) || key_down(_app_win, uin.KEY_RIGHT_SHIFT) || key_down(_app_win, uin.KEY_SHIFT)
   _move_ctrl = key_down(_app_win, uin.KEY_LEFT_CONTROL) || key_down(_app_win, uin.KEY_RIGHT_CONTROL) || key_down(_app_win, uin.KEY_CTRL)
   true
}

fn _fast_view_handle_key_pressed(any data) bool {
   def k = uin.event_key(data)
   def sc = data.get("scancode", data.get("raw_key", 0))
   def mods = ui_app.app_effective_mods(data.get("mod", 0), k, sc, _move_shift, _move_ctrl)
   if (k==uin.KEY_ESCAPE || k==256) && int(data.get("action",1))==2 { return true }
   if k == _KEY_EDITOR {
      def _discard_f1 = _hotkey_toggle_editor()
      return false
   }
   def _discard_move_key = _app_set_move_key(k, sc, true)
   if k == uin.KEY_ESCAPE || k == 256 {
      _app_handle_escape_key(k)
   } elif k == uin.KEY_PAGE_UP {
      if _app_block_scripted_model_cycle(k) { return true }
      _cycle_loaded_model(-1)
   } elif k == uin.KEY_PAGE_DOWN {
      if _app_block_scripted_model_cycle(k) { return true }
      _cycle_loaded_model(1)
   } elif (mods & MOD_CONTROL) == 0 && k == uin.KEY_F {
      _cmd_lookat(true)
   } elif (mods & MOD_CONTROL) != 0 && (k == uin.KEY_P || k == uin.KEY_K || k == uin.KEY_F) {
      _gui_visible = true
      _gui_focus_asset_search()
   }
   true
}

fn _fast_view_handle_key_released(any data) {
   def k = uin.event_key(data)
   def sc = data.get("scancode", data.get("raw_key", 0))
   _app_set_move_key(k, sc, false)
}

fn _fast_view_handle_mouse_pressed(any data) {
   _=_app_handle_mouse_button_pressed(data,false,false)
}

fn _fast_view_handle_mouse_released(any data) {
   _app_handle_mouse_button_released(data)
}

fn _fast_view_pump_events() bool {
   "Polls the minimal event set needed while the static fast viewer is active."
   ;; Studio owns its queued input even if it was opened since the last
   ;; static-view eligibility check. Do not fetch a GUI event here.
   if _gui_enabled_now() { return false }
   poll_events()
   mut interactive = false
   mut e = _app_next_event()
   while e != 0 {
      def typ = event_type(e)
      def data = event_data(e)
      if quit(e) {
         set_should_close(_app_win, true)
      }
      if _ui_consume_hotkey_text_spill(typ) {
         e = _app_next_event()
         continue
      }
      if _ui_handle_menu_hotkey(typ, data, true) {
         ;; A menu shortcut may open Studio. Leave the rest of the queue
         ;; for the regular GUI-aware pump instead of treating the next
         ;; selection click and G press as bare-view camera input.
         if keyguide.is_open() || _gui_enabled_now() { return false }
         e = _app_next_event()
         continue
      }
      if typ == EVENT_WINDOW_RESIZED {
         _handle_window_resize_event(data, true, true, true)
      }
      elif typ == EVENT_KEY_PRESSED {
         interactive = true
         if !_fast_view_handle_key_pressed(data) { return false }
      }
      elif typ == EVENT_KEY_RELEASED {
         interactive = true
         def _discard_key_release = _fast_view_handle_key_released(data)
      }
      elif typ == EVENT_MOUSE_BUTTON_PRESSED {
         interactive = true
         def _discard_mouse_press = _fast_view_handle_mouse_pressed(data)
      }
      elif typ == EVENT_MOUSE_BUTTON_RELEASED {
         interactive = true
         def _discard_mouse_release = _fast_view_handle_mouse_released(data)
      }
      elif typ == EVENT_MOUSE_POS_CHANGED {
         interactive = true
         _app_handle_mouse_pos(data, false)
      }
      elif typ == EVENT_MOUSE_SCROLL {
         interactive = true
         if _mesh_active() && mesh_tool.dragging(mesh_tool.session(active_scene)) { return }
         if _middle_mouse_scroll_suppressed() {
            e = _app_next_event()
            continue
         }
         _app_handle_scroll(data, false, false)
      }
      elif typ == EVENT_FOCUS_OUT {
         interactive = true
         _app_handle_focus_out()
      }
      elif typ == EVENT_FOCUS_IN {
         interactive = true
         _app_handle_focus_in()
      }
      elif typ == EVENT_MOUSE_LEAVE {
         interactive = true
         _app_handle_mouse_leave()
      }
      elif typ == EVENT_MOUSE_ENTER {
         interactive = true
         _app_handle_mouse_enter()
      }
      e = _app_next_event()
   }
   _app_reconcile_pointer()
   if interactive {
      return false
   }
   if !_fast_view_sync_live_keys() {
      return false
   }
   !(_ui_view_input_active() || _middle_mouse_active)
}

fn _ui_fast_view_enabled() bool {
   if _overlay_open() { return false }
   if !_app_win { return false }
   if _auto_dump_enabled == 1 || _batch_dump_enabled() || _gui_dump_suite_active { return false }
   if ui_profile.replay_enabled() || ui_profile.trace_enabled() { return false }
   if _term_open || _gui_enabled_now() || _gui_probe_mode_enabled() { return false }
   if _scene_load_async_active() { return false }
   def has_scene = is_dict(active_scene) && show_scene
   if has_scene {
      if _anim_enabled || _scene_deform_blocks_static() { return false }
   } elif (_chrome_visible() && !ui_profile.headless_enabled()) || skybox_enabled || ui_profile.proof_sky_enabled() {
      ;; An interactive empty viewport draws the world grid/sky; only the
      ;; no-chrome headless path can use the tight background-only loop.
      return false
   }
   if !_ui_static_world_fast_enabled() { return false }
   if total_frames > 0 && _ui_view_input_active() { return false }
   true
}

fn _bench_reset_runtime(int t0) {
   _startup_pumped = true
   start_t = t0
   last_upd_t = t0
   last_fps_t = t0
   _last_frame_time = t0
   _current_frame_time = 0.0
   _frame_time_accum = 0.0
   frame_num = 0
   total_frames = 0
   fps = 0
   _fps_samples = []
   ui_profile.bench_reset()
   _render_phase = -1.0
   skip_mouse_frames = 0
   _mouse_delta_suppress_until_ns = 0
   _rmb_look_active = false
   _viewport_fly=false
   _clear_pending_left_look()
   _scene_drag_active = false
   _clear_camera_input_state()
}

fn _print_fps_summary(started_at, total, show_median=false) {
   ui_loop.print_fps_summary(_fps_log_enabled, int(started_at), int(total), _fps_samples, bool(show_median))
}

fn _bench_print_summary(
   str prefix,
   int started_at,
   int total,
   dict rs,
   bool show_median=false,
   bool with_verts=true,
   bool with_desc=true
){
   ui_loop.print_bench_summary(prefix, _fps_log_enabled, started_at, total, _fps_samples, rs, show_median, with_verts, with_desc)
}

fn _bench_log_start(mode_name) {
   if _fps_log_enabled != 1 { return }
   def _printed = ui_profile.print_text("[bench] mode=" + mode_name +
      " headless=" + to_str(ui_profile.headless_enabled()) +
      " backend=" + to_str(get_active_backend_name()) +
      " extent=" + to_str(int(_win_w)) + "x" + to_str(int(_win_h)) +
      " msaa=" + to_str(APP_MSAA) + " vsync=" + to_str(APP_VSYNC) +
      " _timeout_ns=" + to_str(_timeout_ns) +
      " show_scene=" + to_str(show_scene) +
      " active_scene=" + to_str(is_dict(active_scene)) +
      " loaded_scene=" + to_str(_loaded_scene_name))
   return
}

fn _bench_bind_env_and_camera(bool bind_env=true) {
   if bind_env && !_bench_env_bound {
      gfx.set_env_tex(-1)
      gfx.set_env_spec_tex(-1)
      _bench_env_bound = true
   }
   if !_bench_cam_bound {
      gfx.set_cam_pos(_cam_px_cache, _cam_py_cache, _cam_pz_cache)
      _bench_cam_x, _bench_cam_y, _bench_cam_z = _cam_px_cache, _cam_py_cache, _cam_pz_cache
      _bench_cam_bound = true
   }
}

fn _sample_fps_tick(int now, bool update_public_fps=false) bool {
   ;; sample_fps allocates its result even when the interval is too short.
   if now-last_fps_t<1000000000 { return false }
   if _loop_measure { _loop_fps_sample_calls+=1 }
   def trace_sample = ui_profile.group_trace_enabled()
   if trace_sample { ui_profile.print_text("[ui:fps] sample.before") }
   def sampled = ui_loop.sample_fps(_fps_samples, frame_num, last_fps_t, now)
   if trace_sample { ui_profile.print_text("[ui:fps] sample.after") }
   if !bool(sampled.get("sampled", false)) { return false }
   if trace_sample { ui_profile.print_text("[ui:fps] sampled=true") }
   _fps_samples = sampled.get("samples", _fps_samples)
   if trace_sample { ui_profile.print_text("[ui:fps] samples.after") }
   frame_num = int(sampled.get("frames", 0))
   last_fps_t = int(sampled.get("last", now))
   if update_public_fps {
      fps = int(sampled.get("fps", fps))
      if !_hosted && _app_win && !ui_profile.headless_enabled() {
         set_title(_app_win, "Nytrix Engine - " + to_str(int(fps)) + " fps")
      }
   }
   true
}

fn _run_fast_nosurface_bench_loop() {
   "Runs the real renderer in no-surface benchmark mode without GUI/input/window polling overhead."
   def visual_bench = ui_profile.headless_visual_bench_enabled()
   _bench_log_start(visual_bench ? "fast_nosurface_visual" : "fast_nosurface_model")
   _bench_reset_runtime(ticks())
   mut frame_iter = 0
   mut phase = 0.0
   mut dt = 0.0001
   mut loop_last_t = ticks()
   mut static_visual_fast = visual_bench && _prepare_static_world_visual_fast()
   if _fps_log_enabled == 1 && visual_bench {
      ui_profile.print_text("[bench] visual_static=" + to_str(static_visual_fast) +
         " skybox=" + to_str(_static_world_draw_sky))
   }
   if !static_visual_fast {
      gfx.set_view_proj(M_VP)
   }
   _bench_bind_env_and_camera(!static_visual_fast)
   mut visual_reuse_latched = false
   mut visual_profile = ui_profile.bench_enabled(ui_profile.profile_dump_enabled(ui_profile.trace_enabled()))
   while true {
      ;; Timed loops stop at the next frame boundary, not the next sample
      ;; batch. The animation clock can use the same timestamp.
      def int now = (_timeout_ns > 0 || _anim_enabled) ? ticks() : 0
      if _timeout_ns > 0 && now - start_t >= _timeout_ns { break }
      if _anim_enabled {
         def loop_now_t = now
         dt = float(loop_now_t - loop_last_t) / 1000000000.0
         loop_last_t = loop_now_t
         if is_nan(dt) || is_inf(dt) || dt <= 0.0 { dt = 0.0001 }
         if dt > 0.1 { dt = 0.0166667 }
         if dt < 0.000001 { dt = 0.000001 }
         app_update(dt)
      }
      mut rendered = false
      if static_visual_fast {
         mut load_color = visual_reuse_latched
         if !visual_reuse_latched {
            load_color = _static_world_color_reuse_allowed()
            if load_color {
               visual_reuse_latched = true
            }
         }
         if visual_profile {
            def t0 = ticks()
            if load_color {
               _render_set_next_frame_load_color(true)
            }
            if gfx.begin_frame() {
               def t1 = ticks()
               if !_static_world_skip_draw_now(load_color) {
                  _draw_static_world_visual_fast(load_color)
               }
               def t2 = ticks()
               rendered = gfx.end_frame()
               def t3 = ticks()
               if rendered { ui_profile.bench_record(t1 - t0, t2 - t1, t3 - t2) }
               else { _static_world_color_reuse_reset() }
            } elif load_color {
               _render_set_next_frame_load_color(false)
            }
         } else {
            rendered = _render_thread_static_world_visual_direct(load_color)
         }
         if rendered {
            _static_world_color_reuse_note(load_color)
         } else { visual_reuse_latched = false }
      } else {
         phase += dt
         _render_dt = dt
         _render_phase = phase
         rendered = _render_thread_obj_fast_bench()
      }
      if rendered {
         _did_first_frame = true
         total_frames += 1
         frame_num += 1
      }
      if _fps_log_enabled == 1 && (frame_iter & 63) == 0 {
         def _discard_sample = _sample_fps_tick(ticks(), true)
      }
      frame_iter += 1
   }
   def rs = renderer_frame_stats()
   ui_profile.bench_flush(ticks() - start_t, rs, ui_profile.profile_dump_enabled(ui_profile.trace_enabled()) ? ui_profile.profile_dump_file() : "")
   _bench_print_summary("[bench] ", start_t, total_frames, rs, false, true, true)
   __exit(0)
}

fn _run_simulated_nosurface_bench_loop() {
   "Runs benchmark-only hidden/headless scenes through a tight render loop."
   _bench_log_start(ui_profile.nosurface_enabled() ? "sim_nosurface" : "fast_surface")
   _bench_reset_runtime(ticks())
   mut frame_iter = 0
   mut phase = 0.0
   def trace = ui_profile.trace_enabled() || ui_profile.render_introspect_enabled()
   _ui_update_projection_fast()
   gfx.set_view_proj(M_VP)
   mut static_update_clean = _ui_static_update_clean()
   mut dt = 0.0001
   mut loop_last_t = ticks()
   if static_update_clean {
      _current_frame_time = dt
      _render_dt = dt
      _render_phase = phase
      _render_set_frame_time_sec(_frame_time_accum)
   }
   _bench_bind_env_and_camera(true)
   while true {
      ;; Timed loops stop at the next frame boundary, not the next sample
      ;; batch. The animation clock can use the same timestamp.
      def int now = (_timeout_ns > 0 || _anim_enabled) ? ticks() : 0
      if _timeout_ns > 0 && now - start_t >= _timeout_ns { break }
      if _anim_enabled {
         def loop_now_t = now
         dt = float(loop_now_t - loop_last_t) / 1000000000.0
         loop_last_t = loop_now_t
         if is_nan(dt) || is_inf(dt) || dt <= 0.0 { dt = 0.0001 }
         if dt > 0.1 { dt = 0.0166667 }
         if dt < 0.000001 { dt = 0.000001 }
      }
      if _anim_enabled || !(static_update_clean && !_proj_dirty) {
         phase += dt
         _current_frame_time = dt
         _frame_time_accum += dt
         _render_set_frame_time_sec(_frame_time_accum)
         _render_dt = dt
         _render_phase = phase
      }
      def frame_t0 = trace ? ticks() : 0
      mut update_t1 = frame_t0
      def anim_trace = _anim_frame_trace_enabled() && _anim_frame_trace_hits < 16
      def anim_loop_t0 = anim_trace ? ticks() : 0
      if anim_trace {
         ui_profile.print_text("[anim:loop] iter=" + to_str(frame_iter) + " update.before")
      }
      if static_update_clean && !_proj_dirty && !_anim_enabled {
         _last_update_ms = 0.0
      } else {
         app_update(dt)
         update_t1 = trace ? ticks() : frame_t0
         _last_update_ms = trace ? ui_profile.ms_between(update_t1, frame_t0) : 0.0
         static_update_clean = _ui_static_update_clean()
      }
      if anim_trace {
         ui_profile.print_text("[anim:loop] update_ms=" + to_str(ui_profile.elapsed_ms(anim_loop_t0)) + " render.before")
      }
      def anim_render_t0 = anim_trace ? ticks() : 0
      def rendered = _render_thread_obj_sim_bench_fast()
      if anim_trace {
         ui_profile.print_text("[anim:loop] render_ms=" +
            to_str(ui_profile.elapsed_ms(anim_render_t0)) +
            " rendered=" + to_str(rendered))
         _anim_frame_trace_hits += 1
      }
      def draw_t1 = trace ? ticks() : update_t1
      if rendered {
         _did_first_frame = true
         total_frames += 1
         frame_num += 1
         if trace {
            _last_draw_ms = ui_profile.ms_between(draw_t1, update_t1)
            _last_frame_ms = ui_profile.ms_between(draw_t1, frame_t0)
         }
      }
      if (frame_iter & 63) == 0 {
         def _discard_sample = _sample_fps_tick(ticks())
      }
      frame_iter += 1
   }
   if ui_profile.bench_enabled(ui_profile.profile_dump_enabled(ui_profile.trace_enabled())) {
      def rs = renderer_frame_stats()
      ui_profile.bench_flush(ticks() - start_t, rs, ui_profile.profile_dump_enabled(ui_profile.trace_enabled()) ? ui_profile.profile_dump_file() : "")
   }
   _print_fps_summary(start_t, total_frames, true)
   __exit(0)
}

fn _release_engine_render_resources() {
   gamepad.release()
   game_audio.close()
   ;; CPU preparation must finish before tearing down shared scene caches.
   if _scene_load_async_thread>0 {
      thread_join(_scene_load_async_thread)
      _scene_load_async_thread=0
      def data=_scene_load_async_job.get("prepared")
      if is_dict(data) && !data.contains("error") { gltf.gltf_free_data(data) }
      def file=_scene_load_async_job.get("path","")
      if model_source.is_memory(file) { _=model_source.forget_memory(file) }
      _scene_load_async_clear()
   }
   _startup_post_load_pending=false
   _scene_load_finalizing=false
   _scene_load_async_t0=0
   _stop_model_prefetch()
   ;; Play hooks also destroy GPU meshes for weapons and platforms.
   ;; Drain submitted draws before either hook frees their buffers.
   _release_peer(true)
   materials.close()
   game.release_gpu()
   release_lunar_albedo()
   asset_preview.close()
   detail.release()
   voxel_edit.release()
   preview.release()
   taa.release()
   fxaa.release()
   dof.release()
   vk_style.release()
   if is_dict(active_scene) {
      scene_engine.destroy_scene(active_scene)
      active_scene=nil
   }
   show_scene=false
}

fn _run_fast_view_loop() bool {
   "Runs static no-chrome model viewing through a tight visible renderer loop."
   _=_engine_theme_tick()
   if _fps_log_enabled == 1 {
      def _discard_94 = ui_profile.print_text("[fast-view] mode=static_view backend=" + to_str(get_active_backend_name()) +
         " extent=" + to_str(int(_win_w)) + "x" + to_str(int(_win_h)) +
         " msaa=" + to_str(APP_MSAA) + " vsync=" + to_str(APP_VSYNC) +
         " _timeout_ns=" + to_str(_timeout_ns) +
         " loaded_scene=" + to_str(_loaded_scene_name))
   }
   _bench_reset_runtime(ticks())
   def view_start_t = start_t
   def prep_t0 = ticks()
   mut static_visual_fast = _prepare_static_world_visual_fast()
   def prep_ms = float(ticks() - prep_t0) / 1000000.0
   if _fps_log_enabled == 1 {
      def _discard_95 = ui_profile.print_text("[fast-view] static_visual=" + to_str(static_visual_fast) + " prep_ms=" + to_str(prep_ms))
   }
   def loop_start_t = ticks()
   start_t = loop_start_t
   if !static_visual_fast {
      def _discard_96 = _ui_update_projection_fast()
      gfx.set_view_proj(M_VP)
      set_clear_color(APP_BG)
      gfx.set_cam_pos(_cam_px_cache, _cam_py_cache, _cam_pz_cache)
   }
   mut frame_iter = 0
   mut phase = 0.0
   def dt = 0.0001
   _current_frame_time = dt
   _render_dt = dt
   _render_phase = phase
   _render_set_frame_time_sec(_frame_time_accum)
   def is_headless = ui_profile.headless_enabled()
   def show_overlay = APP_STATS && !is_headless
   def want_bench_prof = ui_profile.bench_enabled(ui_profile.profile_dump_enabled(ui_profile.trace_enabled()))
   mut static_reuse_latched = false
   mut int direct_part0_slab = 0
   mut bool direct_part0_queried = false
   mut int fv_begin_ns = 0
   mut int fv_draw_ns = 0
   mut int fv_end_ns = 0
   gfx.set_skip_default_mvp(true)
   while true {
      if _timeout_ns > 0 && ticks() - start_t >= _timeout_ns { break }
      ;; Interactive input must not wait up to 31 presentations in the
      ;; static renderer loop. Headless throughput still avoids polling.
      if !is_headless {
         ;; A watched theme may change even while Studio is hidden. Leave
         ;; the latched color reuse path before presenting its old canvas.
         if (frame_iter & 31)==0 && _engine_theme_tick() {
            gfx.set_skip_default_mvp(false)
            return false
         }
         def fast_ok = _fast_view_pump_events()
         if should_close(_app_win) {
            break
         }
         if !fast_ok || !_ui_fast_view_enabled() {
            gfx.set_skip_default_mvp(false)
            return false
         }
      }
      def proj_was_dirty = _proj_dirty
      if proj_was_dirty {
         def _discard_97 = _ui_update_projection_fast()
         direct_part0_slab = 0
         direct_part0_queried = false
      }
      if proj_was_dirty || frame_iter == 0 {
         gfx.set_view_proj(M_VP)
      }
      if proj_was_dirty && static_visual_fast {
         static_reuse_latched = false
         _static_world_color_reuse_reset()
         static_visual_fast = _prepare_static_world_visual_fast()
      }
      mut rendered = false
      if static_visual_fast {
         mut load_color = static_reuse_latched
         if !static_reuse_latched {
            load_color = _static_world_color_reuse_allowed()
            if load_color {
               static_reuse_latched = true
            }
         }
         if load_color {
            _render_set_next_frame_load_color(true)
         }
         def timing_on = _fps_log_enabled == 1 || want_bench_prof
         def t0 = timing_on ? ticks() : 0
         if gfx.begin_frame() {
            def t1 = timing_on ? ticks() : 0
            if direct_part0_slab != 0 {
               gpu_timing.graphics_mark(0)
               def _discard_direct = gfx.renderer_draw_part0_flat_direct(direct_part0_slab)
               gpu_timing.graphics_mark(3)
            } elif !_static_world_skip_draw_now(load_color) {
               gpu_timing.graphics_mark(0)
               _draw_static_world_visual_fast(load_color)
               gpu_timing.graphics_mark(3)
               if !show_overlay && (!_static_world_draw_sky || load_color) && !direct_part0_queried {
                  direct_part0_slab = scene_engine.scene_fast_single_opaque_slab(active_scene)
                  direct_part0_queried = true
               }
            }
            if show_overlay {
               def _discard_98 = _draw_runtime_overlay_after_world(load_color)
            }
            def t2 = timing_on ? ticks() : 0
            rendered = gfx.end_frame()
            def t3 = timing_on ? ticks() : 0
            if rendered {
               if _fps_log_enabled == 1 {
                  fv_begin_ns += (t1 - t0)
                  fv_draw_ns += (t2 - t1)
                  fv_end_ns += (t3 - t2)
               }
               if want_bench_prof { ui_profile.bench_record(t1 - t0, t2 - t1, t3 - t2) }
               _static_world_color_reuse_note(load_color)
            } else {
               static_reuse_latched = false
               direct_part0_slab = 0
               direct_part0_queried = false
               _static_world_color_reuse_reset()
            }
         } elif load_color {
            _render_set_next_frame_load_color(false)
            static_reuse_latched = false
            _static_world_color_reuse_reset()
         }
      } else {
         rendered = _render_thread_world_only_fast(show_overlay)
      }
      if rendered {
         _did_first_frame = true
         total_frames += 1
         frame_num += 1
      }
      if (show_overlay || _fps_log_enabled == 1) && (frame_iter & 63) == 0 {
         def _discard_sample = _sample_fps_tick(ticks(), true)
      }
      frame_iter += 1
   }
   gfx.set_skip_default_mvp(false)
   if _fps_log_enabled == 1 && total_frames > 0 {
      def fcnt = float(total_frames)
      ui_profile.print_text("[fast-view:avg_us] begin=" + to_str(float(fv_begin_ns) / 1000.0 / fcnt) +
         " draw=" + to_str(float(fv_draw_ns) / 1000.0 / fcnt) +
         " end=" + to_str(float(fv_end_ns) / 1000.0 / fcnt))
   }
   def rs = renderer_frame_stats()
   ui_profile.bench_flush(ticks() - loop_start_t, rs, ui_profile.profile_dump_enabled(ui_profile.trace_enabled()) ? ui_profile.profile_dump_file() : "")
   _bench_print_summary("[fast-view] ", loop_start_t, total_frames, rs, true, true, true)
   if _app_win && !should_close(_app_win) {
      set_cursor_mode(_app_win, CURSOR_NORMAL)
   }
   _release_engine_render_resources()
   gfx.shutdown()
   if _app_win { window.close(_app_win) }
   true
}

fn _run_main_loop_fast_path() bool {
   ;; Only the normal loop owns the code and shader reload boundary.
   if !hot.disabled() { return false }
   ;; Virtual pages are serviced by the normal pre-present loop.
   if is_dict(active_scene) && is_dict(active_scene.get("virtual_textures",0)) { return false }
   if _scene_aa_active() { return false }
   if _ui_fast_view_enabled() && _run_fast_view_loop() {
      return true
   }
   if ui_profile.fast_surface_bench_enabled(_timeout_ns, _auto_dump_enabled, _batch_dump_enabled(), _gui_dump_suite_active) {
      _run_simulated_nosurface_bench_loop()
      return true
   }
   if ui_profile.sim_nosurface_bench_enabled(_timeout_ns, _auto_dump_enabled, _batch_dump_enabled()) {
      _run_simulated_nosurface_bench_loop()
      return true
   }
   if ui_profile.fast_nosurface_bench_enabled(_timeout_ns, _auto_dump_enabled, _batch_dump_enabled()) {
      _run_fast_nosurface_bench_loop()
      return true
   }
   false
}

fn _main_loop_startup_pump() {
   if !_startup_pumped {
      poll_events()
      _startup_pumped = true
      if ((!ui_profile.ui_bench_enabled()
            || !ui_profile.headless_enabled())
         && !(_batch_dump_enabled()
            && ui_profile.batch_fast_env_enabled())){
         def _discard_100 = _sync_window_size_from_live()
      }
      if should_close(_app_win) {
         if _startup_trace_enabled() {
            ui_profile.print_text("[ui] startup post-pump: window requested close")
         }
      }
   }
}

fn _main_loop_reset_timers() {
   start_t = ticks()
   last_upd_t = start_t
   last_fps_t = start_t
   _last_frame_time = start_t
   _current_frame_time = 0.0
   _frame_time_accum = 0.0
   _render_phase = -1.0
}

fn _main_loop_trace_pre_enter() {
   if should_close(_app_win) {
      if _startup_trace_enabled() {
         ui_profile.print_text("[ui:loop] pre-enter close flag is set")
      }
   }
   if _startup_trace_enabled() {
      def _pre_win = get_win(_app_win)
      mut local_should_close = "not-window"
      mut real_should_close = "not-window"
      if is_dict(_app_win) {
         local_should_close = to_str(_app_win.get("should_close", "missing"))
      }
      if is_dict(_pre_win) {
         real_should_close = to_str(_pre_win.get("should_close", "missing"))
      }
      ui_profile.print_text("[ui:loop] pre-enter closing=" + to_str(should_close(_app_win)) +
         " local=" + to_str(local_should_close) +
         " real=" + to_str(real_should_close) +
         " id=0x" + to_hex(id(_pre_win)) +
         " headless=" + to_str(ui_profile.headless_enabled()))
   }
}

fn _main_loop_trace_once(msg) {
   if _first_frame_trace_allowed() && _startup_trace_enabled() {
      ui_profile.print_text(msg)
   }
}

fn _main_loop_timeout_close(elapsed) bool {
   if (_timeout_ns <= 0 || _batch_dump_enabled() || elapsed < _timeout_ns ||
      (_auto_dump_enabled && !_did_first_frame)){
      return false
   }
   if _auto_dump_enabled == 1 {
      if _auto_dump_ready_now() {
         _pending_auto_dump = true
         request_frame_capture()
         return true
      }
      return false
   }
   true
}

fn _batch_dump_check_model_timeout(now) {
   if (!_batch_dump_enabled() || _batch_dump_model_started_ns <= 0 ||
      _batch_dump_model_timeout_sec <= 0.0 ||
      _batch_dump_index < 0 || _batch_dump_index >= _batch_dump_models.len){
      return
   }
   def elapsed_batch_s = float(now - _batch_dump_model_started_ns) / 1e9
   if elapsed_batch_s < _batch_dump_model_timeout_sec {
      return
   }
   def model_name = to_str(_batch_dump_models.get(_batch_dump_index, ""))
   def batch_path = ui_dump.snapshot_path(model_name, _batch_dump_dir, _cli_dump_dir)
   print(
      "[ui:batch] timeout snapshot idx=" + to_str(_batch_dump_index + 1)
      + "/" + to_str(_batch_dump_models.len)
      + " model=" + model_name
      + " elapsed=" + to_str(elapsed_batch_s)
      + " path=" + batch_path
   )
   gfx.snapshot(batch_path)
   _batch_dump_advance_or_exit()
}

fn _main_loop_call_update(f64 dt) {
   _main_loop_trace_once("[ui:loop] update.before")
   def int update_t = _pt_collecting ? ticks() : 0
   try {
      app_update(dt)
   } catch err {
      ui_profile.eprint_text("[ui:panic] stage=update frame=" + to_str(total_frames) +
         " update_stage=" + _ui_update_stage)
      panic(err)
   }
   if _pt_collecting { _pt_record(_PT_UPD, ticks() - update_t) }
   _main_loop_trace_once("[ui:loop] update.after")
}

fn _main_loop_gui_capture_requests(bool gui_now_frame) {
   _main_loop_gui_dump_path = ""
   _main_loop_want_auto_capture = false
   _main_loop_force_full_render = false
   mut want_gui_capture = false
   if gui_now_frame && !_gui_auto_dump_done {
      _main_loop_gui_dump_path = ui_dump.gui_auto_dump_path(_cli_gui_auto_dump)
      want_gui_capture = _main_loop_gui_dump_path.len > 0 && total_frames >= ui_dump.gui_auto_dump_delay()
   }
   if ui_profile.dump_trace_enabled() && total_frames < 18 {
      def _discard_gui_dump_trace = ui_profile.print_text("[ui:gui-dump-state] frame=" + to_str(total_frames)
         + " gui_now=" + to_str(gui_now_frame)
         + " done=" + to_str(_gui_auto_dump_done)
         + " path_len=" + to_str(_main_loop_gui_dump_path.len)
         + " delay=" + to_str(ui_dump.gui_auto_dump_delay())
         + " want=" + to_str(want_gui_capture)
         + " suite=" + to_str(_gui_dump_suite_active_now()))
   }
   mut want_gui_suite_capture = false
   if _gui_dump_suite_active_now() {
      want_gui_suite_capture = _gui_dump_suite_wait_frames <= 0
   }
   mut want_batch_capture = false
   if _batch_dump_enabled() && _batch_dump_wait_frames <= 0 {
      want_batch_capture = _batch_dump_index >= 0 && _batch_dump_index < _batch_dump_models.len
   }
   if _batch_perf_target_frames > 0 && _batch_dump_enabled() &&
   _batch_perf_samples < _batch_perf_target_frames {
      ;; Benchmark actual draws even when a static scene could be idle-reused.
      _main_loop_force_full_render = true
      want_batch_capture = false
   }
   if _pending_auto_dump && !_auto_dump_done {
      _main_loop_want_auto_capture = _auto_dump_ready_now()
   }
   if _take_dir!="" || want_gui_capture || want_gui_suite_capture || want_batch_capture || _main_loop_want_auto_capture {
      request_frame_capture()
      _main_loop_force_full_render = true
   }
}

fn _main_loop_try_idle_present(int update_t1, bool trace, bool gui_now_frame) bool {
   ;; Stream before any frame opens or an idle present can reuse color.
   if show_scene && is_dict(active_scene) && is_dict(active_scene.get("virtual_textures",0)) {
      _ui_update_projection_fast()
      def virtual_vp = active_scene.get("fit_applied",false) ?
      _source_to_clip() : rmat.mat4_mul(M_VP,_active_scene_model_matrix())
      if scene_engine.prepare_virtual_textures(active_scene,virtual_vp,float(_win_w),float(_win_h)) {
         _main_loop_force_full_render = true
         _static_world_redraw(2)
      }
   }
   ;; Temporal accumulation requires fresh scene samples, not repeated presents.
   if _main_loop_force_full_render || asset_preview.busy() || passes.active() || passes.selector_open() || (taa.enabled() && !taa.failed()) { return false }
   _main_loop_draw_t0 = update_t1
   _main_loop_trace_once("[ui:loop] idle-reuse.before")
   _main_loop_rendered = false
   try {
      _main_loop_rendered = try_present(gui_now_frame, _main_loop_want_auto_capture)
   } catch err {
      ui_profile.eprint_text("[ui:panic] stage=idle-reuse frame=" + to_str(total_frames))
      panic(err)
   }
   if !_main_loop_rendered {
      return false
   }
   _note_first_frame_render_result(_main_loop_rendered)
   _main_loop_draw_t1 = trace ? ticks() : update_t1
   true
}

fn _main_loop_render_frame(int frame_t0, int update_t1, bool trace) {
   _main_loop_draw_t0 = update_t1
   _main_loop_trace_once("[ui:loop] render.before")
   _main_loop_rendered = false
   try {
      _main_loop_rendered = render_thread_obj()
   } catch err {
      ui_profile.eprint_text("[ui:panic] stage=" + _ui_update_stage +
         " frame=" + to_str(total_frames))
      panic(err)
   }
   if _trace_scene_presentation && _main_loop_rendered && is_dict(active_scene) {
      print("[scene:stage] presented",_loaded_scene_name,"frame",total_frames)
      _trace_scene_presentation=false
   }
   if _first_frame_trace_allowed() && _startup_trace_enabled() {
      ui_profile.print_text("[ui:loop] render.after=" + to_str(_main_loop_rendered))
   }
   if _main_loop_rendered { _batch_perf_note_frame(frame_t0) }
   _note_first_frame_render_result(_main_loop_rendered)
   _main_loop_draw_t1 = trace ? ticks() : update_t1
}

fn _main_loop_handle_deferred_skybox() {
   if !_startup_skybox_pending {
      return
   }
   _startup_skybox_pending = false
   def sky_t0 = ticks()
   _load_fast_generated_skybox(ui_profile.visible_skybox_default())
   if _startup_trace_enabled() {
      terminal.log("[startup] deferred_fast_skybox=" + to_str(ui_profile.elapsed_ms(sky_t0)) + "ms")
   }
}

fn _main_loop_maybe_queue_immediate_dump() {
   if (_auto_dump_enabled == 1 && !_auto_dump_done && !_pending_auto_dump &&
      _auto_dump_frame_counter >= _auto_dump_delay_frames &&
      _render_phase >= _auto_dump_min_elapsed_sec && _auto_dump_ready_now()){
      _pending_auto_dump = true
      request_frame_capture()
   }
}

fn _main_loop_record_timing(rendered, trace, frame_t0, draw_t0, draw_t1) {
   if !rendered {
      _last_draw_ms = 0.0
      _last_frame_ms = 0.0
      return
   }
   _last_draw_ms = trace ? ui_profile.ms_between(draw_t1, draw_t0) : 0.0
   _last_frame_ms = trace ? ui_profile.ms_between(draw_t1, frame_t0) : 0.0
   if ui_profile.studio_bench_enabled() && rendered {
      def stats = renderer_frame_stats()
      print("[studio:frame]",total_frames,_last_frame_ms,_last_world_ms,_last_ui_ms,stats.get("draws",0),stats.get("triangles",0),stats.get("cpu_ms",0.0),stats.get("gpu_ms",0.0),ui_profile.ms_between(draw_t0,frame_t0),_last_draw_ms,float(_loop_render_begin_ns)/1000000.0)
   }
   if _gui_show_editor && _last_frame_ms>0.0 {
      def blend=_smooth_frame>0.0 && total_frames>1 ? 0.12 : 1.0
      _smooth_frame+=(_last_frame_ms-_smooth_frame)*blend
      _smooth_world+=(_last_world_ms-_smooth_world)*blend
      def sim=is_dict(active_scene) ? active_scene.get("physics",nil) : nil
      def elapsed=is_dict(sim) && sim.get("playing",false) ? float(sim.get("ms",0.0)) : 0.0
      _smooth_sim+=(elapsed-_smooth_sim)*blend
   }
}

fn _main_loop_process_gui_dump(bool gui_now_frame, str gui_dump_path) {
   if _gui_dump_suite_active_now() {
      def _discard_102 = _gui_dump_suite_after_frame()
      return
   }
   if !gui_now_frame || _gui_auto_dump_done || gui_dump_path.len <= 0 || total_frames < ui_dump.gui_auto_dump_delay() {
      return
   }
   if _gui_auto_dump_attempts == 0 {
      ui_profile.print_line("ui:gui-dump", "request path=" + gui_dump_path + " delay=" + to_str(ui_dump.gui_auto_dump_delay()))
   }
   _gui_auto_dump_attempts += 1
   if _gui_auto_dump_attempts <= 2 {
      ui_profile.print_line("ui:gui-dump", "attempt=" + to_str(_gui_auto_dump_attempts) + " path=" + gui_dump_path)
   }
   def ok = _snapshot_ok(gui_dump_path)
   if ok {
      _gui_last_dump_path = gui_dump_path
      _gui_auto_dump_done = true
      ui_profile.print_line("ui:gui-dump", "path=" + gui_dump_path)
   } elif _gui_auto_dump_attempts >= 8 {
      _gui_auto_dump_done = true
      ui_profile.print_line("ui:gui-dump:fail", "path=" + gui_dump_path + " attempts=" + to_str(_gui_auto_dump_attempts))
   }
   if _gui_auto_dump_done && ui_dump.gui_auto_dump_exit_enabled() {
      set_should_close(_app_win, true)
   }
   return
}

fn _main_loop_process_batch_dump() {
   if !_batch_dump_enabled() {
      return
   }
   if _batch_fit_panel_view() { return }
   if _batch_dump_wait_frames > 0 {
      _batch_dump_wait_frames -= 1
      return
   }
   if _batch_perf_target_frames > 0 &&
   (_batch_perf_samples < _batch_perf_target_frames ||
      _batch_perf_frames <= _batch_perf_warmup + _batch_perf_target_frames) {
      return
   }
   if _batch_dump_index < 0 || _batch_dump_index >= _batch_dump_models.len {
      return
   }
   def model_name = to_str(_batch_dump_models.get(_batch_dump_index, ""))
   def batch_path = ui_dump.snapshot_path(model_name, _batch_dump_dir, _cli_dump_dir)
   def snap_t0 = ticks()
   print(
      "[ui:batch] snapshot idx=" + to_str(_batch_dump_index + 1)
      + "/" + to_str(_batch_dump_models.len)
      + " model=" + model_name
      + " path=" + batch_path
   )
   def snapshot_ok = _snapshot_ok(batch_path)
   if snapshot_ok {
      _batch_perf_finish(model_name)
      if ui_profile.env_truthy_cached("NY_UI_BATCH_HEAP_TRACE") {
         print("[ui:batch:heap] model=" + model_name + " collections=" + to_str(__heap_collect(10)) + " major=" + to_str(__heap_collect(11)) + " freed_bytes=" + to_str(__heap_collect(13)) + " last_us=" + to_str(__heap_collect(14)) + " old=" + to_str(__heap_collect(15)))
      }
      _batch_dump_completed_count += 1
      print(
         "[ui:batch] done idx=" + to_str(_batch_dump_index + 1)
         + "/" + to_str(_batch_dump_models.len)
         + " model=" + model_name
         + " snap_ms=" + str.to_fixed(ui_profile.elapsed_ms(snap_t0), 2)
         + " model_ms=" + str.to_fixed(ui_profile.stage_ms_since(_batch_dump_load_started_ns), 2)
         + " elapsed_s=" + str.to_fixed(asset_batch.elapsed_s(_batch_dump_run_started_ns), 2)
         + " eta_s=" + str.to_fixed(asset_batch.eta_s(_batch_dump_run_started_ns, _batch_dump_completed_count, _batch_dump_models.len), 1)
      )
      _batch_dump_advance_or_exit()
   } else {
      ui_profile.print_line("ui:batch:fail", "snapshot failed path=" + batch_path)
      print(
         "[ui:batch] failed idx=" + to_str(_batch_dump_index + 1)
         + "/" + to_str(_batch_dump_models.len)
         + " model=" + model_name
         + " snap_ms=" + str.to_fixed(ui_profile.elapsed_ms(snap_t0), 2)
      )
      _batch_dump_advance_or_exit()
   }
}

;; Capture only presented gameplay frames. A slow GPU can render a take
;; offline, one image per tick, without duplicates or wall-clock skips.
mut str _take_dir=""
mut int _studio_frames=0
mut int _lift_start=0
mut list _lift_anchor=[]
mut list _lift_look=[]
mut f64 _lift_heading=0.0

fn _take_ease(f64 u) f64 {
   def f64 t=clamp(u,0.0,1.0)
   t*t*(3.0-2.0*t)
}

;; Stay attached to the live actor through the opening reverse angle.
;; The lens leaves the player at launch. Streaming stays centred on the
;; same patch so this shot measures draw distance, not player speed.
fn _take_ascent() {
   if _lift_start<=0 || _take_dir=="" || !is_dict(active_scene) { return }
   def b=active_scene.get("physics",{}).get("player",{})
   if !b.contains("x") { return }
   def model=_source_to_world()
   def f64 scale=high(0.000001,float(model[2]))
   if _lift_anchor.len==0 {
      if _lift_look.len==0 { _lift_heading=float(b["yaw"]) }
      def f64 arc=_take_ease((float(_take_count)-26.0)/float(max(1,_lift_start-26)))
      ;; End just short of profile so the ascent never wraps behind the
      ;; runner. Make room above the canopy before looking straight down.
      def f64 yaw=_lift_heading+180.0-82.0*arc
      def f64 pitch= -3.0-19.0*arc
      def f64 boom=(0.97+2.12*arc)*scale
      _cam_px=float(model[14])+float(b["x"])*scale-sin(yaw*PI/180.0)*boom
      _cam_py=float(model[15])+(float(b["y"])+1.4-0.44*arc)*scale-sin(pitch*PI/180.0)*boom/cos(pitch*PI/180.0)
      _cam_pz=float(model[16])+float(b["z"])*scale+cos(yaw*PI/180.0)*boom
      _h_yaw=yaw _h_pch=pitch
      if _take_count<_lift_start { return }
      _lift_anchor=[_cam_px,_cam_py,_cam_pz,yaw,pitch]
   }
   ;; The camera used to stop 24 frames before Studio opened. Start a
   ;; shallow pass over the globe while the vertical climb is easing out.
   ;; The block renderer bends terrain about the eye, so horizontal travel
   ;; brings new terrain across the disc without offsetting its centre.
   def int climb=max(1,_take_limit-_lift_start-_studio_frames-24)
   def f64 elapsed=float(_take_count-_lift_start)
   def f64 t=clamp(elapsed/float(climb),0.0,1.0)
   def f64 rise=_take_ease(t)
   def f64 start=0.76*float(climb)
   def f64 u=clamp((elapsed-start)/max(1.0,float(_take_limit-1-_lift_start)-start),0.0,1.0)
   ;; Match zero initial velocity to the climb, then coast through the fade.
   def f64 pass=u*u*(2.0-u)
   ;; Keep the bright rim inside the narrower Studio viewport as it docks.
   def f64 metres=4.0*(exp(9.00*rise)-1.0)+7800.0*pass
   def f64 heading=(float(_lift_anchor[3])+6.0)*PI/180.0
   _cam_px=float(_lift_anchor[0])+cos(heading)*7100.0*pass*scale
   _cam_py=float(_lift_anchor[1])+metres*scale
   _cam_pz=float(_lift_anchor[2])+sin(heading)*7100.0*pass*scale
   _h_yaw=float(_lift_anchor[3])+6.0*rise
   _h_pch=float(_lift_anchor[4])+(-87.0-float(_lift_anchor[4]))*_take_ease((t-0.13)/0.87)-1.8*pass
   if _take_count%30==0 { print("[take] ascent",_take_count,metres,_h_pch,"travel",7100.0*pass,"yaw",_h_yaw) }
}

mut bool _studio_open=false
mut int _take_count=0
mut int _take_limit=0
mut int _take_fps=30

fn _take_rgba(str path) bool {
   def frame=gfx.read_framebuffer()
   if !is_dict(frame) { return false }
   def ptr data=__ffi_untag_ptr(frame.get("data",0))
   if !data { return false }
   def int n=int(frame["width"])*int(frame["height"])*4
   def pixels=bytes(n)
   memcpy(pixels,data,n)
   free(data)
   match file_write(path,pixels) { ok(count) -> { return count==n } err(_) -> { return false } }
}

fn _take_frame() {
   if _take_dir=="" || (!_practice() && !_studio_open) || _overlay_open() { return }
   def raw=ui_profile.env_truthy_cached("NY_TAS_RAW")
   def path=_take_dir+"/frame-"+to_str(_take_count)+(raw ? ".rgba" : ".png")
   if osfs.is_file(path) || !(raw ? _take_rgba(path) : _snapshot_ok(path)) {
      print("[take] cannot create",path)
      _take_dir=""
      set_should_close(_app_win,true)
      return
   }
   _take_count+=1
   if _take_count>=_take_limit {
      print("[take] saved",_take_count,"frames at",_take_fps,"fps")
      _take_dir=""
      set_should_close(_app_win,true)
   }
}

fn _main_loop_after_render_success(bool gui_now_frame, str gui_dump_path) {
   if _take_dir!="" { _take_frame() }
   _did_first_frame = true
   _auto_dump_frame_counter += 1
   if _scene_load_async_thread != 0 {
      def _discard_101 = _poll_scene_load_async()
   }
   _=_poll_travel()
   _main_loop_handle_deferred_skybox()
   _main_loop_process_gui_dump(gui_now_frame, gui_dump_path)
   _main_loop_process_batch_dump()
}

fn _main_loop_profile_flush(trace) {
   if !trace { return }
   mut any stats = nil
   if ui_profile.render_introspect_enabled() {
      _=ui_profile.mark_render_introspect_runtime_loop()
      def s = renderer_frame_stats()
      s["vsync"] = APP_VSYNC
      s["msaa"] = APP_MSAA
      stats = s
   }
   ui_loop.record_frame_profile(
      bool(trace),
      int(total_frames),
      _last_update_ms,
      _last_draw_ms,
      _last_world_ms,
      _last_ui_ms,
      _last_frame_ms,
      _last_evt_ms,
      _last_gui_prep_ms,
      _last_sim_ms,
      stats)
}

fn _main_loop_finish_auto_dump(rendered, want_auto_capture) {
   if !rendered || !want_auto_capture || !_pending_auto_dump || _auto_dump_done {
      return
   }
   ui_profile.print_line(
      "ui:dump",
      "frame_counter=" + to_str(_auto_dump_frame_counter) +
      " total_frames=" + to_str(total_frames) +
      " path=" + _auto_dump_path
   )
   if _snapshot_ok(_auto_dump_path) {
      if (ui_profile.env_truthy_cached("NY_UI_PRINT_FRAME_HASH") ||
         ui_profile.env_truthy_cached("NY_UI_EXPECT_FRAME_HASH") ||
         ui_profile.frame_hash_lock_enabled() ||
         str.find(_auto_dump_path, "fb_hash") >= 0){
         def _discard_103 = _ui_print_frame_hash(_auto_dump_path)
      }
      _auto_dump_done = true
      _pending_auto_dump = false
      if _auto_dump_exit_mode == 1 || ui_profile.frame_hash_lock_enabled() || str.find(_auto_dump_path, "fb_hash") >= 0 {
         __exit(0)
      }
      set_should_close(_app_win, true)
   }
   if ui_profile.frame_hash_lock_enabled() || str.find(_auto_dump_path, "fb_hash") >= 0 {
      __exit(0)
   }
   return
}

fn _main_loop_finish_timeout(timeout_close) {
   if !timeout_close {
      return
   }
   set_should_close(_app_win, true)
   if _auto_dump_enabled != 1 && _fps_log_enabled != 1 && !_pt_collecting && !_loop_measure {
      __exit(0)
   }
}

fn _ui_replay_matrix_text(any matrix) str {
   if !is_list(matrix) { return "none" }
   mut str out = ""
   def list m = matrix
   mut int i = 2
   def int end = int(min(m.len, 18))
   while i < end {
      if i > 2 { out += "," }
      out += to_str(float(m.get(i, 0.0)))
      i += 1
   }
   out
}

fn _main_loop_count_frame(rendered, now) {
   if !rendered {
      return
   }
   frame_num += 1
   total_frames += 1
   memguard.check(int(now))
   if ui_profile.replay_enabled() {
      mut scene_state = " transform=none"
      if is_dict(active_scene) {
         scene_state = " transform=" + to_str(active_scene.get("edit_tx", 0.0)) + "," +
         to_str(active_scene.get("edit_ty", 0.0)) + "," +
         to_str(active_scene.get("edit_tz", 0.0)) + "," +
         to_str(active_scene.get("edit_rx", 0.0)) + "," +
         to_str(active_scene.get("edit_ry", 0.0)) + "," +
         to_str(active_scene.get("edit_rz", 0.0)) + "," +
         to_str(active_scene.get("edit_scale", 1.0))
      }
      mut str replay_state = "NYTRIX_ENGINE_STATE frame=" + to_str(total_frames)
      def str replay_scene_name = _loaded_scene_name.len > 0 ? _loaded_scene_name : "<none>"
      replay_state += " scene=" + replay_scene_name
      replay_state += " clip=" + to_str(_anim_idx) + " time=" + to_str(_anim_time) + " snap=" + to_str(_gizmo_snap)
      replay_state += " hud=" + to_str(APP_STATS)
      if file_panel.active { replay_state += " files=true" }
      replay_state += " tab=" + to_str(_gui_inspector_tab) + " hover=" + gui.hovered_id() + " held=" + gui.active_id() + " focus=" + gui.focused_id()
      if _pose_active() {
         def p = active_scene.get("pose_layer")
         replay_state += " undo=" + to_str(p.get("undo").len) + " redo=" + to_str(p.get("redo").len)
         replay_state += " joint=" + to_str(p.get("selected")) + " angles=" + to_str(pose.angles(p))
      }
      if _mesh_active() { replay_state += mesh_tool.describe(mesh_tool.session(active_scene)) }
      replay_state += " loaded=" + to_str(is_dict(active_scene))
      replay_state += " selected=" + to_str(_scene_selected) + scene_state
      replay_state += " cam=" + to_str(camthreed.get(0, 0.0)) + "," +
      to_str(camthreed.get(1, 0.0)) + "," + to_str(camthreed.get(2, 0.0))
      replay_state += " cam_index=" + to_str(float(camthreed[0])) + "," +
      to_str(float(camthreed[1])) + "," + to_str(float(camthreed[2]))
      if is_dict(active_scene) {
         replay_state += " fit_cam=" + to_str(active_scene.get("fit_cam_x", 0.0)) + "," +
         to_str(active_scene.get("fit_cam_y", 0.0)) + "," +
         to_str(active_scene.get("fit_cam_z", 0.0))
         replay_state += " scene_bounds=" + to_str(camera.mesh_fit_bounds(active_scene))
      } else {
         replay_state += " fit_cam=none"
         replay_state += " scene_bounds=none"
      }
      replay_state += " view=" + _ui_replay_matrix_text(M_V)
      replay_state += " projection=" + _ui_replay_matrix_text(M_P)
      replay_state += " view_projection=" + _ui_replay_matrix_text(M_VP)
      print(replay_state)
   }
   if ui_profile.replay_enabled() &&
   _replay_frames_done() >= ui_profile.env_int_cached("NYTRIX_FIXTURE_FRAMES", 3, 1, 100000) {
      set_should_close(_app_win, true)
   }
   def group_trace = ui_profile.group_trace_enabled()
   if group_trace { ui_profile.print_text("[ui:loop] fps.before") }
   def _discard_sample = _sample_fps_tick(now, true)
   if group_trace { ui_profile.print_text("[ui:loop] fps.after") }
}

fn _main_loop_restore_cursor() {
   if _app_win && !should_close(_app_win) {
      set_cursor_mode(_app_win, CURSOR_NORMAL)
   }
}

fn _advance_scene(f64 dt,int elapsed) {
   _render_dt = dt
   _render_phase = float(elapsed) / 1e9
   def gui_now_frame = _gui_enabled_now()
   if _gui_refresh_auto_scale() { _invalidate_chrome_frame(2) }
   if _gui_scale != _font_scale { _refresh_scaled_fonts() }
   if _studio_age<1.0 {
      ;; Simulation clamps slow frames to 16 ms. Measure a live reveal from
      ;; the F1 event so shader compilation cannot stretch it over seconds.
      ;; Recordings and scripted replays advance only on their fixed clock.
      def bool fixed=_take_dir!="" || ui_profile.replay_enabled()
      def f64 progress=fixed ? _studio_age+dt/0.48 : float(ticks()-_hotkey_f1_last_ns)/480000000.0
      _studio_age=gui_now_frame && _gui_show_editor ? clamp(progress,0.0,1.0) : 1.0
      _studio_reveal=_take_ease(_studio_age)
      _invalidate_chrome_frame(2)
   }
   if gui_now_frame || _dock_dx != 0.0 || _dock_dy != 0.0 || _dock_height != 1.0 {
      _sync_dock_projection(gui_now_frame)
   }
   if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] update.begin") }
   _main_loop_call_update(dt)
   if total_frames>0 && !_visibility_locked() && preview.wants_update() &&
   preview.advance(active_scene,_preview_source_to_clip(),_camera_view_aspect(),
      _anim_enabled || simulation.playing(active_scene) || _pose_active() || _mesh_active(),
      _ui_move_input_active() || _rmb_look_active || _middle_mouse_active) { _static_world_redraw(2) }
   if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] update.after") }
}

fn _run_main_loop() {
   _take_dir=ui_profile.env_trim_cached("NY_TAS_FRAMES")
   if _take_dir!="" {
      _take_count=0
      _lift_start=ui_profile.env_int_cached("NY_TAS_ASCENT",0,0,3600)
      _lift_anchor=[]
      _lift_look=[]
      _studio_frames=ui_profile.env_int_cached("NY_TAS_STUDIO",0,0,3600)
      _studio_open=false
      _take_limit=ui_profile.env_int_cached("NY_TAS_LENGTH",180,1,3600)
      _take_fps=ui_profile.env_int_cached("NY_TAS_FPS",30,10,120)
   }
   _loop_fast_updates=ui_profile.env_toggle_cached("NY_UI_ENGINE_FAST_UPDATE",true)
   def bool alloc_gate=ui_profile.env_truthy_cached("NY_ENGINE_ALLOC_GATE")
   def int alloc_warmup=alloc_gate ? ui_profile.env_int_cached("NY_ENGINE_ALLOC_WARMUP",8,0,100000) : 0
   mut int alloc_samples=0
   if !alloc_gate && _run_main_loop_fast_path() {
      return
   }
   _main_loop_startup_pump()
   _pt_collecting = ui_profile.perf_test_enabled()
   if _pt_collecting { _pt_reset() }
   _main_loop_reset_timers()
   _main_loop_trace_pre_enter()
   def bool loop_rows=ui_profile.env_truthy_cached("NY_UI_ENGINE_LOOP_PROFILE")
   def bool loop_summary=ui_profile.env_truthy_cached("NY_UI_ENGINE_LOOP_SUMMARY")
   _loop_measure=loop_rows || loop_summary
   ;; Accumulate only successful frames. The summary adds timestamps but no
   ;; per-frame output or general profiling dictionaries.
   mut int measured=0, static_frames=0, cached_frames=0, failed_frames=0
   mut int sum_loop=0, sum_poll=0, sum_update=0, sum_upre=0, sum_events=0, sum_gui=0, sum_sim=0
   mut int sum_capture=0, sum_idle=0, sum_render=0, sum_prep=0, sum_begin=0, sum_draw=0, sum_end=0, sum_post=0
   mut int sum_solves=0, sum_opts=0, sum_samples=0
   def int gc_before=loop_summary ? __heap_collect(10) : 0
   def int freed_before=loop_summary ? __heap_collect(13) : 0
   def bool is_headless_loop = ui_profile.headless_enabled()
   mut int previous_loop_start=0, cap_carry=0
   while !should_close(_app_win) {
      def int alloc_start=alloc_gate ? __runtime_alloc_count() : 0
      def int realloc_start=alloc_gate ? __runtime_realloc_count() : 0
      def int loop_start=_loop_measure ? ticks() : 0
      if _loop_measure {
         _loop_camera_solves=0 _loop_idle_opts_builds=0 _loop_fps_sample_calls=0
         _loop_render_prep_ns=0 _loop_render_begin_ns=0 _loop_render_draw_ns=0 _loop_render_end_ns=0
         _loop_render_static=false
      }
      if _first_frame_trace_allowed() && _startup_trace_enabled() {
         ui_profile.print_text("[ui:loop] first-iter")
      }
      _main_loop_trace_once("[ui:loop] pump.before")
      if !is_headless_loop || ui_profile.replay_enabled() { poll_events() }
      if ui_profile.replay_enabled() {
         window.replay_window_frame(_app_win)
      }
      if live.frame(hot.step()) {
         terminal.log("Live · "+live.last())
         _static_world_redraw(3)
      }
      _main_loop_trace_once("[ui:loop] pump.after")
      def frame_t0 = ticks()
      def now = frame_t0
      mut dt = float(now - last_upd_t) / 1e9
      if ui_profile.replay_enabled() {
         dt = float(ui_profile.env_int_cached("NYTRIX_FIXTURE_FRAME_MS", 16, 1, 1000)) / 1000.0
      }
      if dt > 0.1 { dt = 0.016 }
      if dt < 0.0001 { dt = 0.0001 }
      last_upd_t = now
      mut elapsed = now - start_t
      if ui_profile.replay_enabled() {
         elapsed = int(float(total_frames) * dt * 1000000000.0)
      }
      if _take_dir!="" {
         dt=1.0/float(_take_fps)
         elapsed=int(float(_take_count)*dt*1e9)
      }
      def trace = loop_rows || _gui_show_editor || ui_profile.trace_enabled() || ui_profile.render_introspect_enabled() || APP_STATS || ui_profile.studio_bench_enabled()
      def timeout_close = _main_loop_timeout_close(elapsed)
      _batch_dump_check_model_timeout(now)
      ;; The same F1 workspace and player camera as an interactive session.
      if _studio_frames>0 && _take_dir!="" {
         def int first=_lift_start>0 ? _take_limit-_studio_frames : 0
         if !_studio_open && _take_count==first && _practice() {
            _studio_open=_hotkey_toggle_editor()
            if _studio_open { print("[take] Studio",_take_count) }
         } elif _studio_open && _take_count>=first+_studio_frames {
            if _hotkey_toggle_editor() { _studio_open=false }
         }
      }
      _advance_scene(dt,elapsed)
      if should_close(_app_win) &&
      (!ui_profile.replay_enabled() ||
         _replay_frames_done() >= ui_profile.env_int_cached("NYTRIX_FIXTURE_FRAMES", 5, 1, 1000000)) {
         _main_loop_trace_once("[ui:loop] close-after-update")
         break
      }
      def update_t1 = (trace || _loop_measure) ? ticks() : frame_t0
      _last_update_ms = trace ? ui_profile.ms_between(update_t1, frame_t0) : 0.0
      def gui_now_frame = _gui_enabled_now()
      if _auto_dump_enabled == 1 && !_auto_dump_done { _main_loop_maybe_queue_immediate_dump() }
      _main_loop_gui_capture_requests(gui_now_frame)
      if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] present.begin") }
      _main_loop_cached_present=false
      _main_loop_world_cached=false
      def int idle_t = loop_summary ? ticks() : 0
      def bool reused = _main_loop_try_idle_present(update_t1, trace || _loop_measure, gui_now_frame)
      def int render_t = loop_summary ? ticks() : 0
      if !reused {
         _main_loop_render_frame(frame_t0, update_t1, trace || _loop_measure)
         if _main_loop_rendered {
            note_full_draw(gui_now_frame, _main_loop_want_auto_capture)
         }
      }
      ;; The Frame-rate limit option: sleep out the rest of the period.
      def int cap_ns=_pause_opts_loaded ? options.frame_cap_ns() : 0
      if cap_ns>0 {
         ;; Carry fractional milliseconds and sleep overshoot across frames.
         ;; Drop debt on a stall, so the limiter never tries to catch up.
         def int before_sleep=ticks()
         def int left=cap_ns-(before_sleep-frame_t0)+cap_carry
         if left>=1000000 { msleep(left/1000000) }
         cap_carry=left>0 ? max(-1000000,left-(ticks()-before_sleep)) : 0
      } else { cap_carry=0 }
      def int post_t = loop_summary ? ticks() : 0
      if _pt_collecting {
         _pt_record_frame_result(_main_loop_rendered,_main_loop_cached_present,_main_loop_world_cached)
      }
      if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] present.after") }
      if _main_loop_rendered {
         ;; Only the profiler and user layers consume presentation events.
         if APP_STATS || _custom_layers { _ = layer_bus.dispatch(_layers,layer_bus.NewFrameRendered,total_frames,now) }
         if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] post_render.begin") }
         _main_loop_after_render_success(gui_now_frame, _main_loop_gui_dump_path)
         if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] post_render.after") }
      }
      if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] timing.begin") }
      _main_loop_record_timing(_main_loop_rendered, trace, frame_t0, _main_loop_draw_t0, _main_loop_draw_t1)
      if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] timing.after") }
      _main_loop_profile_flush(trace)
      if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] profile.after") }
      _main_loop_finish_auto_dump(_main_loop_rendered, _main_loop_want_auto_capture)
      if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] auto_dump.after") }
      _main_loop_finish_timeout(timeout_close)
      if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] timeout.after") }
      _main_loop_count_frame(_main_loop_rendered, now)
      if alloc_gate && _main_loop_rendered && total_frames>alloc_warmup {
         def int used=__runtime_alloc_count()-alloc_start,moved=__runtime_realloc_count()-realloc_start
         if used!=0 || moved!=0 {
            print("[engine:alloc-gate] frame",total_frames,"alloc",used,"realloc",moved)
            assert(false,"Engine frame allocated after warmup")
         }
         alloc_samples+=1
      }
      if loop_summary {
         if _main_loop_rendered {
            def int finish_t=ticks()
            measured+=1
            if _loop_render_static { static_frames+=1 }
            if _main_loop_cached_present || _main_loop_world_cached { cached_frames+=1 }
            sum_loop+=finish_t-loop_start
            sum_poll+=frame_t0-loop_start
            sum_update+=update_t1-frame_t0
            sum_upre+=_loop_update_pre_ns sum_events+=_loop_update_event_ns
            sum_gui+=_loop_update_gui_ns sum_sim+=_loop_update_sim_ns
            sum_capture+=idle_t-update_t1 sum_idle+=render_t-idle_t
            sum_render+=post_t-render_t sum_post+=finish_t-post_t
            sum_prep+=_loop_render_prep_ns sum_begin+=_loop_render_begin_ns
            sum_draw+=_loop_render_draw_ns sum_end+=_loop_render_end_ns
            sum_solves+=_loop_camera_solves sum_opts+=_loop_idle_opts_builds sum_samples+=_loop_fps_sample_calls
         } else { failed_frames+=1 }
      }
      if loop_rows && _main_loop_rendered {
         def int end=ticks()
         print("[engine:loop]",total_frames,_main_loop_cached_present ? "cached" : (_main_loop_world_cached ? "world-cache" : "fresh"),gui_now_frame ? "gui" : "view",
            previous_loop_start>0 ? loop_start-previous_loop_start : 0,end-loop_start,frame_t0-loop_start,
            update_t1-frame_t0,_loop_update_pre_ns,_loop_update_event_ns,_loop_update_gui_ns,_loop_update_sim_ns,
            _main_loop_draw_t1-_main_loop_draw_t0,end-_main_loop_draw_t1,_loop_camera_solves,_loop_idle_opts_builds,_loop_fps_sample_calls)
         previous_loop_start=loop_start
      }
      if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] count.after") }
      if ui_profile.group_trace_enabled() { ui_profile.print_text("[ui:loop] frame.after") }
   }
   if alloc_gate {
      assert(alloc_samples>0,"No rendered frames after warmup")
      print("ENGINE-ALLOC-GATE-OK",alloc_samples)
   }
   if loop_summary {
      def f64 denom=float(max(1,measured))*1000.0
      print("[engine:summary] frames",measured,"static",static_frames,"cached",cached_frames,"failed",failed_frames,
         "loop_us",float(sum_loop)/denom,"poll_us",float(sum_poll)/denom,"update_us",float(sum_update)/denom,
         "update_pre_us",float(sum_upre)/denom,"events_us",float(sum_events)/denom,"gui_us",float(sum_gui)/denom,
         "sim_us",float(sum_sim)/denom,"capture_us",float(sum_capture)/denom,"idle_us",float(sum_idle)/denom,
         "render_us",float(sum_render)/denom,"prep_us",float(sum_prep)/denom,"begin_us",float(sum_begin)/denom,
         "draw_us",float(sum_draw)/denom,"end_us",float(sum_end)/denom,"post_us",float(sum_post)/denom,
         "camera_solves",sum_solves,"idle_opts",sum_opts,"fps_samples",sum_samples,
         "collections",__heap_collect(10)-gc_before,"freed_bytes",__heap_collect(13)-freed_before)
   }
   if _pt_collecting {
      print(_pt_summary_line(total_frames))
      _pt_collecting = false
   }
   _print_fps_summary(start_t, total_frames, true)
   _main_loop_restore_cursor()
   _release_engine_render_resources()
   gfx.shutdown()
   if _app_win { def _discard_close_window = window.close(_app_win) }
}

mut dict _layers={}

;; [ui:perf] measures the normal loop only. Every stage has its own sample
;; count: a loop may update, fail to acquire, reuse color, or draw and fail
;; to submit. Failed direct begin/end attempts are included in their means.
;; Idle-present begin/end are opaque here, so time that wrapper separately.
def int _PT_UPD=0
def int _PT_ANIM=1
def int _PT_WORLD=2
def int _PT_DRAW=3
def int _PT_BEGIN=4
def int _PT_END=5
def int _PT_PREP=6
def int _PT_STATS=7
def int _PT_W_ENV=8
def int _PT_W_GRID=9
def int _PT_W_SCENE=10
def int _PT_W_POST=11
def int _PT_W_SKY=12
def int _PT_W_GIZMO=13
def int _PT_REUSE=14
def list _pt_stage_names=["upd","anim","world","draw","begin","end","prep","stats",
   "w_env","w_grid","w_scene","w_post","w_sky","w_gizmo","reuse"]
mut bool _pt_collecting=false
mut list _pt_ns=[]
mut list _pt_calls=[]
mut int _pt_begin_failed=0, _pt_end_failed=0, _pt_reuse_submitted=0, _pt_reuse_redraws=0
mut int _pt_submitted=0, _pt_fresh=0, _pt_cached=0, _pt_world_cached=0, _pt_failed=0

fn _pt_reset() {
   _pt_ns=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   _pt_calls=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   _pt_begin_failed=0 _pt_end_failed=0 _pt_reuse_submitted=0 _pt_reuse_redraws=0
   _pt_submitted=0 _pt_fresh=0 _pt_cached=0 _pt_world_cached=0 _pt_failed=0
}

@inline
fn _pt_record(int stage,int elapsed_ns) {
   _pt_ns[stage]=int(_pt_ns[stage])+elapsed_ns
   _pt_calls[stage]=int(_pt_calls[stage])+1
}

fn _pt_record_begin(int elapsed_ns,bool ok) {
   _pt_record(_PT_BEGIN,elapsed_ns)
   if !ok { _pt_begin_failed+=1 }
}

fn _pt_record_end(int elapsed_ns,bool ok) {
   _pt_record(_PT_END,elapsed_ns)
   if !ok { _pt_end_failed+=1 }
}

fn _pt_record_reuse(int elapsed_ns,bool ok) {
   _pt_record(_PT_REUSE,elapsed_ns)
   if ok { _pt_reuse_submitted+=1 }
}

fn _pt_record_frame_result(bool submitted,bool cached,bool world_cached) {
   if !submitted { _pt_failed+=1 return }
   _pt_submitted+=1
   if cached { _pt_cached+=1 }
   elif world_cached { _pt_world_cached+=1 }
   else { _pt_fresh+=1 }
}

fn _pt_begin_frame() bool {
   if !_pt_collecting { return gfx.begin_frame() }
   def int started=ticks()
   def bool ok=gfx.begin_frame()
   _pt_record_begin(ticks()-started,ok)
   ok
}

fn _pt_end_frame() bool {
   _workspace_boot_overlay()
   if !_pt_collecting { return gfx.end_frame() }
   def int started=ticks()
   def bool ok=gfx.end_frame()
   _pt_record_end(ticks()-started,ok)
   ok
}

fn _pt_summary_line(int frames) str {
   mut str out="[ui:perf] frames="+to_str(frames)+
   " submitted="+to_str(_pt_submitted)+" fresh="+to_str(_pt_fresh)+
   " cached="+to_str(_pt_cached)+" world_cached="+to_str(_pt_world_cached)+
   " failed="+to_str(_pt_failed)+" begin_failed="+to_str(_pt_begin_failed)+
   " end_failed="+to_str(_pt_end_failed)+" reuse_submitted="+to_str(_pt_reuse_submitted)+
   " reuse_redraws="+to_str(_pt_reuse_redraws)
   mut int i=0
   while i<_pt_stage_names.len {
      def str name=_pt_stage_names[i]
      def int calls=_pt_calls[i]
      def f64 avg=calls>0 ? float(_pt_ns[i])/1000.0/float(calls) : 0.0
      out+=" "+name+"_us="+to_str(avg)+" "+name+"_calls="+to_str(calls)
      i+=1
   }
   out
}

fn _render_event(kind,code,data) bool {
   if kind==layer_bus.Resize { _handle_window_resize_event(data,true,true,true) }
   if kind==layer_bus.NewFrameRendered {
      def f64 audio_ms=game_audio.frame_cost(APP_STATS)
      if APP_STATS { perf_hud.presented(ticks(),audio_ms) }
   }
   false
}

fn _sim_update(dt) {
   if game.hook_has("communication") {
      def bool held=_cursor_lock_enabled && !_overlay_open() && !_term_open && !_gui_show_editor &&
      _app_win && uiw.is_window_focused(_app_win) && key_down(_app_win,uin.KEY_I)
      game.communication(active_scene,held,float(dt))
   }
   if _visibility_locked() { return }
   if voxel_edit.active() {
      if voxel_edit.advance(float(dt)) { _static_world_redraw(2) }
      return
   }
   if simulation.playing(active_scene) && !_overlay_open() && simulation.advance(active_scene, float(dt)) {
      def state=active_scene["physics"]
      if state.get("museum_live",false) && (state.get("walk",false) || state.get("ghost",false)) {
         ;; One combined publish per display frame. Where the game has live
         ;; halls (game.underground: the lab) the gallery exhibits move every
         ;; frame; elsewhere only publish when the player pose changed.
         def eye=state.get("drill",{}).get("eye",0)
         mut bool in_halls=false
         if is_list(eye) && eye.len==3 {
            in_halls=game.underground(float(eye[0]),float(eye[1]),float(eye[2]))
         }
         if state.get("pose_changed",false) || in_halls { state["pose_changed"]=true }
      } else { _publish_physics_pose() }
   }
}

fn _editor_event(kind,code,data) bool {
   if kind!=layer_bus.Input { return false }
   if _hosted && !pausemenu.capturing() && !keypad.is_open() && code==EVENT_KEY_PRESSED && is_dict(data) && (uin.event_key(data)==uin.KEY_M || uin.event_key(data)==uin.KEY_G) &&
   int(data.get("mods",data.get("mod",0)))==(MOD_CONTROL | MOD_SHIFT) {
      if int(data.get("action",1))!=2 { _editor_return={"view":"code"} }
      return true
   }
   if _overlay_open() || ((code==EVENT_KEY_PRESSED || code==EVENT_KEY_RELEASED) && is_dict(data) &&
      uin.event_key(data)==_KEY_GUIDE) { return _ui_handle_menu_hotkey(code,data,false) }
   if code==EVENT_KEY_PRESSED && _scene_drag_active && _scene_drag_state.get("modal",false) {
      ;; An active transform owns keys until confirmation/cancellation. F1
      ;; can close the workspace but must first cancel that transform.
      if is_dict(data) && uin.event_key(data)==_KEY_EDITOR { return _ui_handle_menu_hotkey(code,data,false) }
      return false
   }
   if code==EVENT_DATA_DROP {
      def path=asset_catalog.asset_drop_target(data)
      if path.len==0 {
         exec_cmd("files")
         if !_scene_load_async_active() { _set_scene_load_status("error","drop","Choose a local asset or folder.") }
      } elif osfs.is_dir(path) {
         exec_cmd("files")
         if file_panel.visit_folder(path) && !_scene_load_async_active() { _set_scene_load_status("","") }
      } elif asset_finder.scene_file(path) {
         ;; Defer upload until the event loop has drained, just like File > Open.
         _=asset_preview.dismiss()
         _ = _queue_gui_model_load(path)
      } else {
         exec_cmd("files")
         if file_panel.select_file(path) {
            _app_release_pointer_ownership("dropped asset preview")
            _=asset_preview.request(file_panel.selected_file(),_app_win)
            if !_scene_load_async_active() { _set_scene_load_status("","") }
         } elif !_scene_load_async_active() { _set_scene_load_status("error","drop","Could not select the dropped asset.") }
      }
      _invalidate_chrome_frame(4)
      return true
   }
   if code==EVENT_KEY_PRESSED && !_term_open && is_dict(data) && !_scene_loading_input_guard_active() {
      def k=uin.event_key(data)
      def mods=ui_app.app_effective_mods(data.get("mod",0),k,data.get("scancode",0),_move_shift,_move_ctrl)
      def ctrl=(mods & MOD_CONTROL)!=0
      if ctrl && k==uin.KEY_O {
         exec_cmd("files")
         return true
      }
      def file_focus=gui.focused_id()
      def editor_files=_gui_show_editor && !_gui_studio_split() && _gui_editor_tab==0 && str.startswith(file_focus,"editor_main::file_")
      def floating_files=(_gui_studio_split() || (_gui_show_browser && !_gui_show_editor)) && str.startswith(file_focus,"asset_browser::file_")
      if file_panel.active && (editor_files || floating_files) &&
      file_panel.shortcut(k,ctrl,(mods & MOD_ALT)!=0) { return true }
   }
   _ui_handle_menu_hotkey(code,data,false)
}

mut bool _custom_layers=false

fn _mount_layers() {
   hot.on_reload(fn() { _live_scene_reload() }, "engine.scene")
   _custom_layers=_preferences.get("layers",[]).len>0
   _layers=layer_bus.create()
   _ = layer_bus.push(_layers,"RenderLayer",0,0,0,fn(k,c,d) {_render_event(k,c,d)})
   _ = layer_bus.push(_layers,"SimLayer",0,0,fn(dt) {_sim_update(dt)},0)
   _ = layer_bus.push(_layers,"EditorLayer",0,0,0,fn(k,c,d) {_editor_event(k,c,d)})
   for spec in _preferences.get("layers",[]) {
      _ = layer_bus.push(_layers,spec.get("name"),spec.get("on_attach",0),spec.get("on_detach",0),spec.get("on_update",0),spec.get("on_event",0))
   }
}

fn _apply_initial_render_requests() {
   ;; Apply after scene initialization and post-load commands, which may set
   ;; explicit renderer modes. Async startup follows the same order as sync.
   if _visibility_locked() { return }
   if !detail.changed {
      detail.request(common.env_int_clamped("NY_UI_GEOMETRY",0,0,6),common.env_truthy("NY_UI_VOXEL_REFLECTIONS"),common.env_truthy("NY_UI_COMPUTE_REFLECTIONS"))
   }
   if ui_profile.env_truthy_cached("NY_UI_LIVE_GI") { preview.set_live(true) }
   if ui_profile.env_truthy_cached("NY_UI_BUCKET") { exec_cmd("bucket") }
}

fn run(any app=0) {
   "Run the demo UI frame loop."
   _mount_layers()
   if !_startup_post_load_pending { _apply_initial_render_requests() }
   _run_main_loop()
   _ = layer_bus.close(_layers)
}

fn draw_frame(any app=0) {
   "Draw one frame using the current shared UI state."
   draw(_render_phase, _term_open)
}

;; The editor owns the window, renderer, clock and shutdown. Pause the scene
;; between visits so the camera, edits and uploaded model survive tab work.
;; Font handles are cached by face, size and filter across both workspaces.
mut f64 _workspace_boot_time= -1.0
mut int _workspace_boot_state=0
mut bool _workspace_boot_empty=false
mut bool _workspace_boot_scene_drawn=false
mut bool _workspace_boot_draw_failed=false

fn workspace_boot_status() int {
   "Hosted intro: 0 waiting for a real destination, 1 presented, 2 dismissed."
   _workspace_boot_state
}

fn _workspace_boot_set_time(f64 timeline) {
   if _workspace_boot_time>=0.0 && timeline<0.0 {
      ;; Cached color may contain the opaque lockup or a partial fade.
      _static_world_color_reuse_reset()
      _static_world_redraw(2)
   }
   _workspace_boot_time=timeline
}

fn _workspace_boot_overlay() {
   if _workspace_boot_time<0.0 { return }
   _prepare_gui_overlay_pass()
   boot_view.draw_in(_workspace_boot_time,float(_win_w),float(_win_h),false)
}

fn _workspace_boot_note_scene_draw(bool drawn) {
   if _workspace_boot_time<0.0 { return }
   if drawn { _workspace_boot_scene_drawn=true }
   else { _workspace_boot_draw_failed=true }
}

fn _workspace_boot_presented(bool presented) {
   if _workspace_boot_time<0.0 || _workspace_boot_state!=0 || !presented { return }
   if _gui_pending_model_load_name!="" || _gui_pending_unload_scene ||
   _scene_load_async_active() || _scene_load_finalizing || _startup_post_load_pending { return }
   ;; A terminal load/draw error must expose the existing workspace/error UI,
   ;; not leave an opaque intro waiting for a world that cannot be produced.
   if _scene_load_status=="error" || _workspace_boot_draw_failed {
      _workspace_boot_state=2
      return
   }
   if _workspace_boot_empty || (_active_scene_valid() && _workspace_boot_scene_drawn) {
      _workspace_boot_state=1
   }
}

fn _workspace_boot_consume(int typ) bool {
   if _workspace_boot_time<0.0 || (typ!=EVENT_KEY_PRESSED && typ!=EVENT_MOUSE_BUTTON_PRESSED) { return false }
   _workspace_boot_state=2
   _workspace_boot_set_time(-1.0)
   if typ==EVENT_KEY_PRESSED { _ui_begin_hotkey_text_suppress() }
   true
}

fn workspace_fonts() list {
   _hosted ? [res_font,res_font_ui,res_font_title,res_font_small] : []
}

fn _workspace_scene_file() str {
   ;; A queued replacement takes precedence over the scene still on screen.
   if _gui_pending_unload_scene { return "" }
   mut file=_gui_pending_model_load_name
   if file=="" && _scene_load_async_active() { file=_scene_load_async_path }
   if file=="" && is_dict(active_scene) { file=to_str(active_scene.get("gltf_path","")) }
   if model_source.is_memory(file) || game.is_scene(file) { return "" }
   if !asset_finder.scene_file(file) { return "" }
   ospath.normalize(ospath.is_abs(file) ? file : ospath.join(getcwd(),file))
}

fn enter_workspace(any win,str root,str file,list fonts=[],f64 boot_timeline= -1.0) {
   def bool first_enter=!_hosted
   _workspace_boot_state=0
   _workspace_boot_empty=file=="" && process_args.flag("--empty")
   _workspace_boot_set_time(boot_timeline)
   _host_fonts=fonts
   _editor_return={}
   gui.set_dense(true)
   gui.set_enabled(true)
   if !_hosted {
      _hosted=true
      _app_win=win
      active_backend_name=get_active_backend_name()
      _preferences={"collection":root}
      ;; Apply the interactive lighting preset once. Re-entry preserves edits.
      if process_args.flag("--studio") { lighting.studio(true) }
      else { _default_look() }
      ensure_matrices()
      _engine_startup_theme(_preferences)
      _=_sync_window_size_from_live()
      def t=ticks()
      _startup_init_window_runtime()
      _startup_init_timers_and_skybox()
      _start_walk=file=="" && (process_args.flag("--engine") || game.autoplay()) && !process_args.flag("--empty") &&
      _autostart_allowed()
      if _start_walk { _=_gui_close_editor_shell() }
      else { _gui_open_default_editor() }
      ;; Hosted scenes skip _startup_config_env. Apply the same overlay
      ;; preference on first entry and preserve later F3 changes.
      APP_STATS=ui_profile.env_toggle_cached("NY_UI_STATS",APP_STATS)
      _startup_finalize_gui_assets(t)
      _mount_layers()
      _main_loop_reset_timers()
   } else {
      _=_sync_window_size_from_live()
      _sync_display_scale()
      _=_engine_sync_theme()
      if !_gui_show_editor { _gui_open_default_editor() }
      _app_handle_focus_in()
      last_upd_t=ticks()
      last_fps_t=last_upd_t
   }
   _=_gui_refresh_auto_scale()
   if _gui_scale!=_font_scale { _refresh_scaled_fonts() }
   gui.set_scale(_gui_scale)
   gui.set_fonts(_ui_font(),_ui_title_font(),_ui_small_font(),res_font)
   def bool procedural=procedural_terrain.is_terrain(file) || procedural_foliage.is_foliage(file)
   file_panel.open_project(root,procedural ? "" : file)
   if procedural || (file!="" && asset_finder.scene_file(file) && file!=_workspace_scene_file()) {
      _=_queue_gui_model_load(file)
   } elif first_enter && file=="" && !is_dict(active_scene) && !process_args.flag("--empty") &&
   _autostart_allowed() {
      def str opening=game.startup()
      if opening!="" { _=_queue_gui_model_load(opening) }
   }
   _proj_dirty=true
   _invalidate_chrome_frame(4)
   _static_world_redraw(3)
}

;; Frames a replay has run: scripted play (NY_PLAY=1) counts the replay
;; clock, which holds until the player first appears, so the frame budget
;; covers the script and not the scene load.
fn _replay_frames_done() int {
   common.env_truthy("NY_PLAY") ? uiw.replay_frame() : total_frames
}

fn _autostart_allowed() bool {
   ;; Replay and headless runs open nothing by themselves, so UI fixtures
   ;; stay deterministic. NY_PLAY=1 walks into the game anyway: scripted
   ;; play on the replay clock (pose audits) wants the real startup.
   (!ui_profile.replay_enabled() && !ui_profile.headless_enabled()) || common.env_truthy("NY_PLAY")
}

fn workspace_frame(f64 dt,f64 boot_timeline= -1.0) int {
   "Returns 1 on presentation, 0 on failure or 2 to resume the document."
   _workspace_boot_set_time(_workspace_boot_state==2 ? -1.0 : boot_timeline)
   def now=ticks()
   last_upd_t=now
   _advance_scene(clamp(dt,0.0001,0.1),now-start_t)
   if _editor_return.len>0 { return 2 }
   def updated=ticks()
   _last_update_ms=ui_profile.ms_between(updated,now)
   _main_loop_render_frame(now,updated,true)
   ;; Inspect the frame just presented before after-render work can publish
   ;; a newly loaded scene behind what was still a loading-only frame.
   _workspace_boot_presented(_main_loop_rendered)
   if _main_loop_rendered {
      if APP_STATS { _=layer_bus.dispatch(_layers,layer_bus.NewFrameRendered,total_frames,now) }
      _main_loop_after_render_success(_gui_enabled_now(),"")
   }
   _main_loop_record_timing(_main_loop_rendered,true,now,_main_loop_draw_t0,_main_loop_draw_t1)
   _main_loop_count_frame(_main_loop_rendered,now)
   _editor_return.len>0 ? 2 : (_main_loop_rendered ? 1 : 0)
}

fn suspend_workspace() dict {
   _workspace_boot_set_time(-1.0)
   if keyguide.is_open() { keyguide.toggle() }
   if keypad.is_open() { keypad.shut() }
   pausemenu.close()
   _app_release_pointer_ownership("return to editor")
   _=asset_preview.dismiss()
   gui.close_all_popups()
   gui.set_enabled(true)
   _=gfx.reset_overlay_state()
   _=gfx.set_unlit(true)
   def result=_editor_return
   result["scene"]=_workspace_scene_file()
   _editor_return={}
   result
}

fn leave_workspace() str {
   def result=suspend_workspace()
   result.get("view","")=="tab" ? to_str(result.get("file","")) : ""
}

fn close_workspace() {
   if !_hosted { return }
   _workspace_boot_set_time(-1.0)
   _workspace_boot_state=0
   _=layer_bus.close(_layers)
   _release_engine_render_resources()
   _hosted=false
   _host_fonts=[]
   _app_win=nil
}

;; The Vulkan studio pass tightens the near cascade for a first-person
;; player in a cast world (cascades.plan first); GL uses the same plan.
fn _gl_shadow_first(dict scene) bool {
   def physics=scene.get("physics",0)
   if !is_dict(physics) || !scene.contains("cast_world") { return false }
   def player=physics.get("player",0)
   is_dict(player) && bool(player.get("first_person",false))
}
