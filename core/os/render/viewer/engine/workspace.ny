;; Workspace layout, dock persistence, panel visibility and selection caches.
module core.os.render.viewer.engine.workspace(_gui_default_zoom, _gui_set_zoom, _gui_move_display, _gui_layout_preset_env, _gui_shot_env, _batch_dump_enabled, _proof_dump_active, _chrome_visible, _gui_enabled_now, _ui_scene_visible, _gui_probe_mode_enabled, _gui_shell_show, _gui_shell_tabs, _gui_sanitize_workspace_state, _gui_sync_workspace_visibility, _gui_capture_layout_state, _gui_apply_layout_state, _gui_invalidate_model_filter_cache, _gui_invalidate_model_catalog_caches, _refresh_model_catalog, _gui_filtered_model_catalog, _gui_selected_pick_index, _gui_asset_derived_state, _gui_init_editor_graph, _scene_selection_bounds_cache_clear, _scene_selection_bounds, _scene_selection_bounds_cache_update, _selection_overlay_clear_rects, _selection_overlay_hit_test, _selection_overlay_handle_click, _apply_selection_overlay_probe_env, _gizmo_trace, _gui_apply_shell_shot, _gui_apply_probe_preset, _gui_close_editor_shell, _gui_editor_shell_open, _gui_any_panel_visible, _gui_close_tool_window, _gui_has_tiled_peer, _gui_pinned_tool_opts, _gui_fit_standalone_editor, _gui_fit_standalone_asset_browser, _gui_dock_enabled, _gui_studio_split, _gui_request_dock_reset, _gui_dock_begin_frame, _gui_apply_tiled_layout, _gui_refresh_auto_scale, _scene_editor_tools_enabled, _gui_editor_rect, _gui_inspector_rect, _gui_dock_ready)
use core
use core.os.render.viewer.graphics.scene.identity (active_scene)
use core.math
use core.os.render.viewer.engine.state
use core.os (exit, file_read, file_write, ticks)
use core.str as str
use core.os.fs as osfs
use core.os.path as ospath
use core.os.render.viewer.base.host.app as ui_app
use core.os.render.viewer.graphics.assets.catalog as asset_catalog
use core.os.render.viewer.graphics.assets.viewer as ui_assets
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render.viewer.engine.ui.selection as ui_selection
use core.os.render.viewer.engine.editor.selection as render_selection
use core.os.render.viewer.graphics.scene as scene_engine
use core.os.render.viewer.graphics.geometry.matrix as rmat
use core.os.render.viewer.engine.assets.catalog as viewer_catalog
use core.os.render.viewer.interface.toolkit.dock as ui_editor
use core.os.render.viewer.engine.editor.chrome as demo_editor
use core.os.render.viewer.engine.editor.files as file_panel
use core.os.render.viewer.engine.editor.inspect.passes as passes
use core.os.render.viewer.engine.ui.sections as sections
use core.os.render.viewer.engine.shell as ui_shell
use core.os.render.viewer.engine.ui.performance as perf_hud

mut list _gui_editor_rect = [20.0, 20.0, 520.0, 700.0]
mut list _gui_inspector_rect = [860.0, 20.0, 390.0, 430.0]
mut dict _gui_asset_state_cache = own(dict(0))
mut int _gui_layout_env_gen = -1
mut str _gui_layout_env_val = ""

fn _gui_layout_preset_env() str {
   def cli = str.strip(to_str(_cli_gui_layout))
   if cli.len > 0 { return cli }
   def int gen = ui_profile.env_generation()
   if _gui_layout_env_gen != gen {
      _gui_layout_env_gen = gen
      mut raw = ui_profile.env_trim_cached("NY_UI_GUI_LAYOUT")
      if raw.len == 0 { raw = ui_profile.env_trim_cached("NY_UI_GUI_LAYOUT_PRESET") }
      if raw.len == 0 { raw = ui_profile.env_trim_cached("NY_GUI_LAYOUT") }
      _gui_layout_env_val = raw
   }
   if _gui_layout_env_val.len > 0 { return _gui_layout_env_val }
   (_gui_layout_preset_name.len > 0) ? _gui_layout_preset_name : "default"
}

fn _gui_shot_env() str {
   def cli = str.strip(to_str(_cli_gui_shot))
   if cli.len > 0 { return cli }
   mut raw = ui_profile.env_trim_cached("NY_UI_GUI_SHOT")
   if raw.len == 0 { raw = ui_profile.env_trim_cached("NY_GUI_SHOT") }
   if raw.len > 0 { return raw }
   str.strip(to_str(_gui_shot_name))
}

fn _batch_dump_enabled() bool {
   _batch_dump_active_mode && _batch_dump_models.len > 0
}

mut int _proof_dump_env_gen = -1
mut bool _proof_dump_env_on = false

fn _proof_dump_active() bool {
   def int gen = ui_profile.env_generation()
   if _proof_dump_env_gen != gen {
      _proof_dump_env_gen = gen
      _proof_dump_env_on =
      ui_profile.env_truthy_cached("NY_UI_PROOF_DUMP") ||
      ui_profile.env_truthy_cached("NY_UI_PROOF_SKYBOX")
   }
   _proof_dump_env_on
}

fn _chrome_visible() bool {
   (!_batch_dump_enabled() && !ui_profile.nosurface_enabled()) || ui_profile.headless_gui_enabled()
}

fn _gui_enabled_now() bool {
   _gui_visible || _gui_show_editor || _gui_show_gallery || _gui_show_probe ||
   _gui_show_browser || _gui_show_workspace ||
   _gui_show_graph || _gui_show_inspector || (APP_STATS && perf_hud.details_visible())
}

fn _ui_scene_visible() bool {
   show_scene && is_dict(active_scene)
}

mut int _gui_probe_env_gen = -1
mut bool _gui_probe_env_on = false

fn _gui_probe_mode_enabled() bool {
   if _gui_probe_mode == 1 { return true }
   if _gui_dump_suite_active || _cli_gui_shot.len > 0 || _gui_shot_name.len > 0 {
      _gui_probe_mode = 1
      return true
   }
   def int gen = ui_profile.env_generation()
   if _gui_probe_env_gen != gen {
      _gui_probe_env_gen = gen
      _gui_probe_env_on =
      ui_profile.env_truthy_cached("NY_UI_GUI_PROBE") ||
      ui_profile.env_truthy_cached("NY_GUI_PROBE") ||
      ui_profile.env_truthy_cached("NY_UI_GUI_DUMP_PROBE")
   }
   if _gui_probe_env_on {
      _gui_probe_mode = 1
      return true
   }
   if _gui_probe_mode < 0 { _gui_probe_mode = 0 }
   false
}

fn _gui_shell_show(
   bool editor=false, bool gallery=false, bool probe=false, bool browser=false,
   bool inspector=false, bool profiler=false, bool workspace=false, bool graph=false
) dict {
   if !editor {
      passes.clear_target()
      if gui.window_visible("studio_viewport_tools") { gui.show_window("studio_viewport_tools",false) }
   }
   _gui_show_editor = editor
   _gui_show_gallery = gallery
   _gui_show_probe = probe
   _gui_show_browser = browser
   _gui_show_inspector = inspector
   if profiler { APP_STATS = true }
   _ = perf_hud.set_details(profiler)
   _gui_show_workspace = workspace
   _gui_show_graph = graph
   {
      "show_editor": _gui_show_editor, "show_gallery": _gui_show_gallery,
      "show_probe": _gui_show_probe, "show_browser": _gui_show_browser,
      "show_inspector": _gui_show_inspector, "show_profiler": APP_STATS, "performance_open": APP_STATS,
      "show_workspace": _gui_show_workspace, "show_graph": _gui_show_graph
   }
}

fn _gui_shell_tabs(any editor_tab=0, any workspace_mode=0, any center_tab=0, any side_tab=0) dict {
   _gui_editor_tab = int(editor_tab)
   _gui_workspace_mode = int(workspace_mode)
   _gui_center_tab = int(center_tab)
   _gui_side_tab = int(side_tab)
   {
      "editor_tab": _gui_editor_tab, "workspace_mode": _gui_workspace_mode,
      "center_tab": _gui_center_tab, "side_tab": _gui_side_tab
   }
}

fn _gui_sanitize_workspace_state() bool {
   def st = ui_shell.sanitize_workspace_state(
      _gui_editor_tab, _gui_workspace_mode, _gui_center_tab, _gui_side_tab,
      _gui_editor_tab_items.len)
   _gui_editor_tab = int(st.get("editor_tab", _gui_editor_tab))
   _gui_workspace_mode = int(st.get("workspace_mode", _gui_workspace_mode))
   _gui_center_tab = int(st.get("center_tab", _gui_center_tab))
   _gui_side_tab = int(st.get("side_tab", _gui_side_tab))
   true
}

fn _gui_sync_workspace_visibility() bool {
   if _gui_workspace_mode == 1 && _gui_side_tab == 1 {
      APP_STATS = true
      _gui_side_tab = 0
   }
   def st = ui_shell.workspace_visibility(_gui_workspace_mode, _gui_center_tab, _gui_side_tab)
   _gui_show_workspace = bool(st.get("workspace", _gui_show_workspace))
   _gui_show_graph = bool(st.get("graph", _gui_show_graph))
   _gui_show_inspector = bool(st.get("inspector", _gui_show_inspector))
   _gui_show_probe = bool(st.get("probe", _gui_show_probe))
   _gui_show_gallery = bool(st.get("gallery", _gui_show_gallery))
   true
}

;; The common host owns the logical zoom. The engine owns only the
;; display-dependent geometry and fonts.
fn _gui_default_zoom() f64 { ui_app.app_default_zoom() }

fn _gui_set_zoom(f64 zoom) {
   if !(zoom>=0.5 && zoom<=3.0) { return }
   if !ui_app.app_set_ui_zoom(zoom) { eprint("Could not save shared UI scale; using it for this session") }
   _gui_scale_manual=false
   _gui_scale=ui_app.app_effective_scale(_gui_dpi_scale,zoom)
   _gui_layout_dirty=true
   _gui_layout_warm_frames=3
}

fn _gui_move_display(f64 dpi) {
   if !(dpi>0.0) { return }
   _gui_dpi_scale=dpi
   _gui_scale=ui_app.app_effective_scale(dpi,ui_app.app_preferred_zoom())
   _gui_layout_dirty=true
   _gui_layout_warm_frames=3
}

fn _gui_capture_layout_state() dict {
   def st = ui_shell.capture_layout_state(
      _gui_layout_preset_env(), _gui_workspace_mode, _gui_center_tab, _gui_side_tab,
      _gui_editor_tab, _gui_gallery_tab, _gui_browser_tab, _gui_inspector_tab,
      _gui_show_gallery, _gui_show_probe, _gui_show_browser, APP_STATS,
      _gui_show_workspace, _gui_show_graph, _gui_show_inspector,
      _gui_scale, _gui_layout_gap
   )
   st["zoom"] = ui_app.app_preferred_zoom()
   st
}

fn _gui_apply_layout_state(any st) bool {
   if !is_dict(st) { return false }
   _gui_layout_preset_name = to_str(st.get("preset", _gui_layout_preset_name))
   _gui_workspace_mode = int(st.get("mode", _gui_workspace_mode))
   _gui_center_tab = int(st.get("center_tab", _gui_center_tab))
   _gui_side_tab = int(st.get("side_tab", _gui_side_tab))
   _gui_editor_tab = min(int(st.get("editor_tab", _gui_editor_tab)),_gui_editor_tab_items.len-1)
   _gui_gallery_tab = int(st.get("gallery_tab", _gui_gallery_tab))
   _gui_browser_tab = int(st.get("browser_tab", _gui_browser_tab))
   _gui_inspector_tab = int(st.get("inspector_tab", _gui_inspector_tab))
   _gui_show_gallery = bool(st.get("show_gallery", _gui_show_gallery))
   _gui_show_probe = bool(st.get("show_probe", _gui_show_probe))
   _gui_show_browser = bool(st.get("show_browser", _gui_show_browser))
   ;; The performance view opens with the engine and stays as the user left
   ;; it. Layouts saved under the older key only knew it as closed.
   APP_STATS = bool(st.get("performance_open", APP_STATS))
   if !APP_STATS { _=perf_hud.set_details(false) }
   _gui_show_workspace = bool(st.get("show_workspace", _gui_show_workspace))
   _gui_show_graph = bool(st.get("show_graph", _gui_show_graph))
   _gui_show_inspector = bool(st.get("show_inspector", _gui_show_inspector))
   if st.contains("zoom") { _gui_set_zoom(float(st.get("zoom"))) }
   elif st.contains("scale") { _gui_set_zoom(float(st.get("scale")) / _gui_dpi_scale) }
   _gui_layout_gap = float(st.get("gap", _gui_layout_gap))
   _gui_visible = _gui_enabled_now()
   _gui_layout_dirty = true
   _gui_layout_warm_frames = 4
   true
}

fn _gui_invalidate_model_filter_cache() bool {
   _gui_filtered_model_names = own([])
   _gui_filter_cache_key = "\x00"
   _gui_filter_cache_source_len = -1
   _gui_selected_pick_cache_name = "\x00"
   _gui_selected_pick_cache_filter = "\x00"
   _gui_selected_pick_cache_len = -1
   _gui_selected_pick_cache_idx = -1
   _gui_asset_state_cache = dict(0)
   true
}

fn _gui_invalidate_model_catalog_caches() bool {
   _model_names = []
   _gui_invalidate_model_filter_cache()
   viewer_catalog.invalidate_caches()
   true
}

fn _refresh_model_catalog() list {
   _model_names = viewer_catalog.refresh_names(_model_names)
   _model_names
}

fn _gui_filtered_model_catalog(any names) list {
   def res = viewer_catalog.filter_cached(
      names,
      _gui_model_filter,
      _gui_filter_cache_key,
      _gui_filter_cache_source_len,
      _gui_filtered_model_names)
   _gui_filtered_model_names = res.get("items", [])
   _gui_filter_cache_key = to_str(res.get("key", "\x00"))
   _gui_filter_cache_source_len = int(res.get("source_len", -1))
   _gui_filtered_model_names
}

fn _gui_selected_pick_index(any items, any name) int {
   mut dict cache = dict(4)
   cache["name"] = _gui_selected_pick_cache_name
   cache["filter"] = _gui_selected_pick_cache_filter
   cache["len"] = _gui_selected_pick_cache_len
   cache["idx"] = _gui_selected_pick_cache_idx
   def res = viewer_catalog.pick_index_cached(
      cache,
      items,
      name,
      _gui_model_filter)
   _gui_selected_pick_cache_name = to_str(res.get("name", "\x00"))
   _gui_selected_pick_cache_filter = to_str(res.get("filter", "\x00"))
   _gui_selected_pick_cache_len = int(res.get("len", -1))
   _gui_selected_pick_cache_idx = int(res.get("idx", -1))
   _gui_selected_pick_cache_idx
}

fn _gui_asset_derived_state() dict {
   def names = _refresh_model_catalog()
   _gui_model_selected_name = viewer_catalog.sync_selected(_gui_model_selected_name, _loaded_scene_name, names)
   def filter_key = asset_catalog.catalog_filter_key(_gui_model_filter)
   def has_scene = is_dict(active_scene)
   if is_dict(_gui_asset_state_cache) &&
   _gui_asset_state_cache.contains("valid") && _gui_asset_state_cache.get("valid", false) &&
   to_str(_gui_asset_state_cache.get("filter_key", "\x00")) == filter_key &&
   int(_gui_asset_state_cache.get("names_len", -1)) == names.len &&
   to_str(_gui_asset_state_cache.get("loaded", "\x00")) == _loaded_scene_name &&
   to_str(_gui_asset_state_cache.get("selected", "\x00")) == _gui_model_selected_name &&
   bool(_gui_asset_state_cache.get("show_paths", false)) == _gui_model_show_paths &&
   int(_gui_asset_state_cache.get("browser_tab", -1)) == _gui_browser_tab &&
   bool(_gui_asset_state_cache.get("has_scene", false)) == has_scene &&
   _gui_asset_state_cache.contains("names") {
      return _gui_asset_state_cache
   }
   def filtered_names = _gui_filtered_model_catalog(names)
   def pick_names = (filter_key.len > 0) ? filtered_names : names
   def selected_idx = max(0, _gui_selected_pick_index(pick_names, _gui_model_selected_name))
   mut dict state_cache = dict(12)
   state_cache["valid"] = true
   state_cache["names_len"] = names.len
   state_cache["names"] = names
   state_cache["filtered_names"] = filtered_names
   state_cache["filter_key"] = filter_key
   state_cache["selected_idx"] = selected_idx
   state_cache["catalog"] = ui_assets.gltf_asset_catalog()
   state_cache["loaded"] = _loaded_scene_name
   state_cache["selected"] = _gui_model_selected_name
   state_cache["show_paths"] = _gui_model_show_paths
   state_cache["browser_tab"] = _gui_browser_tab
   state_cache["has_scene"] = has_scene
   _gui_asset_state_cache = state_cache
   _gui_asset_state_cache
}

fn _gui_init_editor_graph() bool {
   if _gui_graph_nodes.len == 0 {
      _gui_graph_nodes = demo_editor.graph_nodes()
   }
   if _gui_graph_links.len == 0 {
      _gui_graph_links = demo_editor.graph_links()
   }
   true
}

fn _scene_selection_bounds_cache_clear() bool {
   _scene_selection_cached_bounds = []
   _scene_selection_cached_name = ""
   _scene_selection_cache_clear_state()
   true
}

fn _scene_selection_bounds() list {
   if _scene_selection_cache_matches_current() && is_list(_scene_selection_cached_bounds) {
      return _scene_selection_cached_bounds
   }
   if !is_dict(active_scene) {
      _scene_selection_cached_bounds = []
      _scene_selection_cached_name = _loaded_scene_name
      _scene_selection_cache_remember_current()
      return []
   }
   ;; Use the exact same scene-level model as the draw path. Authored bounds
   ;; already include node transforms; the render selection helper knows
   ;; which part models and load-time fits must still be applied.
   def model=scene_engine.scene_active_model_matrix_into(active_scene,M_SP,M_ID,
      rmat.mat4_identity(),rmat.mat4_identity(),rmat.mat4_identity(),
      rmat.mat4_identity(),rmat.mat4_identity(),rmat.mat4_identity())
   _scene_selection_cached_bounds = render_selection.scene_bounds(active_scene,model)
   _scene_selection_cached_name = _loaded_scene_name
   _scene_selection_cache_remember_current()
   _scene_selection_cached_bounds
}

fn _scene_selection_bounds_cache_update() bool {
   def bounds = _scene_selection_bounds()
   is_list(bounds) && bounds.len >= 6
}

fn _selection_overlay_clear_rects() bool {
   def rects = ui_selection.selection_overlay_rects()
   _selection_overlay_panel_rect = rects.get(0, [0.0, 0.0, 0.0, 0.0])
   _selection_overlay_toolbar_rect = rects.get(1, [0.0, 0.0, 0.0, 0.0])
   _selection_overlay_move_rect = rects.get(2, [0.0, 0.0, 0.0, 0.0])
   _selection_overlay_rotate_rect = rects.get(3, [0.0, 0.0, 0.0, 0.0])
   _selection_overlay_scale_rect = rects.get(4, [0.0, 0.0, 0.0, 0.0])
   _selection_overlay_hover_mode = -1
   true
}

fn _selection_overlay_hit_test(any x, any y) bool {
   if !_scene_editor_tools_enabled() { return false }
   _selection_overlay_hover_mode = ui_selection.selection_overlay_hit_test(
      x, y,
      _selection_overlay_panel_rect,
      _selection_overlay_toolbar_rect,
      _selection_overlay_move_rect,
      _selection_overlay_rotate_rect,
      _selection_overlay_scale_rect)
   _selection_overlay_hover_mode >= 0
}

fn _selection_overlay_handle_click(any x, any y) bool {
   if !_scene_editor_tools_enabled() { return false }
   def hit = ui_selection.selection_overlay_hit_test(
      x, y,
      _selection_overlay_panel_rect,
      _selection_overlay_toolbar_rect,
      _selection_overlay_move_rect,
      _selection_overlay_rotate_rect,
      _selection_overlay_scale_rect)
   _selection_overlay_hover_mode = hit
   if hit <= 0 { return hit == 0 }
   _gizmo_mode = hit - 1
   true
}

fn _apply_selection_overlay_probe_env() bool {
   mut mode_name = ui_profile.env_trim_cached("NY_UI_GIZMO")
   if mode_name.len == 0 { mode_name = ui_profile.env_trim_cached("NY_UI_SELECTION_GIZMO") }
   if mode_name.len == 0 { mode_name = ui_profile.env_trim_cached("NY_UI_GIZMO_MODE") }
   def requested =
   mode_name.len > 0 ||
   ui_profile.env_truthy_cached("NY_UI_SELECTION_OVERLAY_PROBE") ||
   ui_profile.env_truthy_cached("NY_UI_SELECTION_OVERLAY_DUMP") ||
   ui_profile.env_truthy_cached("NY_UI_GIZMO_PROBE")
   if !requested { return false }
   if mode_name.len > 0 {
      _gizmo_mode = ui_selection.selection_gizmo_mode(mode_name, _gizmo_mode)
   }
   if is_dict(active_scene) { show_scene = true }
   _scene_selected = is_dict(active_scene) && show_scene
   _scene_selection_rect = true
   _selection_overlay_dump_mode = 1
   _gui_probe_mode = 1
   _gui_visible = false
   _gui_shot_name = "gizmo_" + ui_selection.selection_gizmo_label(_gizmo_mode)
   _scene_selection_bounds_cache_update()
   _selection_overlay_clear_rects()
   _gizmo_trace("env mode=" + ui_selection.selection_gizmo_label(_gizmo_mode)
      + " active=" + to_str(is_dict(active_scene))
      + " selected=" + to_str(_scene_selected))
   true
}

fn _gizmo_trace(any msg) bool {
   if ui_profile.env_truthy_cached("NY_UI_GIZMO_TRACE") || ui_profile.trace_enabled() {
      ui_profile.print_text("[ui:gizmo] " + to_str(msg))
   }
   true
}

fn _gui_apply_shell_shot(any shot_name) bool {
   mut shot = str.strip(to_str(shot_name))
   if shot.len == 0 { shot = "full_editor" }
   def plan = ui_shell.shot_plan(shot)
   _gui_shell_show(
      bool(plan.get("show_editor", false)),
      bool(plan.get("show_gallery", false)),
      bool(plan.get("show_probe", false)),
      bool(plan.get("show_browser", false)),
      bool(plan.get("show_inspector", false)),
      bool(plan.get("show_profiler", false)),
      bool(plan.get("show_workspace", false)),
      bool(plan.get("show_graph", false)))
   _gui_shell_tabs(
      int(plan.get("editor_tab", _gui_editor_tab)),
      int(plan.get("workspace_mode", _gui_workspace_mode)),
      int(plan.get("center_tab", _gui_center_tab)),
      int(plan.get("side_tab", _gui_side_tab)))
   _gui_browser_tab = int(plan.get("browser_tab", _gui_browser_tab))
   _gui_gallery_tab = int(plan.get("gallery_tab", _gui_gallery_tab))
   _gui_inspector_tab = int(plan.get("inspector_tab", _gui_inspector_tab))
   def filter = to_str(plan.get("model_filter", _gui_model_filter))
   if filter != _gui_model_filter {
      _gui_model_filter = filter
      _gui_invalidate_model_filter_cache()
   }
   if _gui_show_browser || (_gui_show_editor && _gui_editor_tab==0) { file_panel.set_filter(filter) }
   _gui_probe_overlay = bool(plan.get("probe_overlay", _gui_probe_overlay))
   _gui_shot_name = shot
   _gui_visible = _gui_enabled_now()
   _gui_probe_mode = 1
   _gui_layout_dirty = true
   _gui_layout_warm_frames = 4
   ui_shell.reset_tool_scrolls()
   true
}

fn _gui_apply_probe_preset() bool {
   def shot = _gui_shot_env()
   if shot.len > 0 {
      _gui_visible = true
      return _gui_apply_shell_shot(shot)
   }
   if !_gui_probe_mode_enabled() {
      return false
   }
   _gui_visible = true
   _gui_show_editor = true
   _gui_probe_bootstrapped = true
   _gui_layout_dirty = true
   _gui_layout_warm_frames = 4
   true
}

fn _gui_close_editor_shell() bool {
   _gui_visible = false
   if gui.window_visible("studio_viewport_tools") { gui.show_window("studio_viewport_tools",false) }
   _gui_shell_show(false, false, false, false, false, false, false, false)
   ui_shell.hide_tools()
   _gui_layout_dirty = true
   _gui_layout_warm_frames = 2
   true
}

fn _gui_editor_shell_open() bool {
   _gui_visible && (
      _gui_show_editor || _gui_show_inspector || _gui_show_browser ||
      _gui_show_gallery || _gui_show_probe ||
      _gui_show_workspace || _gui_show_graph
   )
}

fn _gui_any_panel_visible() bool {
   _gui_show_editor || _gui_show_inspector || _gui_show_browser ||
   _gui_show_gallery || _gui_show_probe ||
   _gui_show_workspace || _gui_show_graph || (APP_STATS && perf_hud.details_visible())
}

fn _gui_close_tool_window(any id, bool break_dock=true) bool {
   if !ui_editor.tool_closed(id) { return false }
   if break_dock && _gui_workspace_mode == 1 { _gui_workspace_mode = 0 }
   _gui_layout_dirty = true
   _gui_layout_warm_frames = 4
   true
}

fn _gui_has_workspace_peer() bool {
   _gui_show_inspector ||
   _gui_show_workspace || _gui_show_graph || _gui_show_probe || _gui_show_gallery
}

fn _gui_has_tiled_peer() bool {
   _gui_show_editor || _gui_workspace_mode == 1 || _gui_has_workspace_peer()
}

fn _gui_pinned_tool_opts(bool scrollable=true) dict {
   mut opts = dict(8)
   opts["scrollable"] = bool(scrollable)
   opts["closable"] = false
   opts["movable"] = false
   opts["resizable"] = false
   opts["collapsible"] = false
   opts["titlebar"] = false
   opts
}

fn _gui_fit_standalone_editor() bool {
   if !_gui_show_editor || _gui_workspace_mode == 1 { return false }
   ui_editor.apply_tool_rect_if_visible("editor_main", true, [0.0, 0.0, max(1.0, _win_w), max(1.0, _win_h)])
   true
}

fn _gui_fit_standalone_asset_browser() bool {
   if !_gui_show_browser || _gui_show_editor { return false }
   ui_editor.apply_focus_layout(["asset_browser"], _win_w, _win_h, _gui_layout_gap)
   true
}

;; ---- docking --------------------------------------------------------------
;; The panels live in a dockspace around a "@viewport" spacer, so they can be
;; rearranged by dragging tabs and splitters, and the arrangement is restored
;; on the next start. NY_UI_DOCK=0 keeps the fixed tiled presets instead.
;; The layout file is NY_UI_LAYOUT_FILE, or engine-studio-layout-v4.txt in the nytrix
;; config directory; replays do not persist unless the variable is set. A v3
;; file is read once: ui/sections.ny adds the windows it does not know.
mut _gui_dock_ready = false
mut _gui_dock_saved = ""
mut _gui_dock_preset = ""
mut int _gui_dock_tick = 0
mut int _gui_dock_last_save_ns = 0
mut int _dock_class = -1
mut int _gui_dock_env_gen = -1
mut bool _gui_dock_env_on = true

fn _gui_dock_enabled() bool {
   def int gen = ui_profile.env_generation()
   if _gui_dock_env_gen != gen {
      _gui_dock_env_gen = gen
      _gui_dock_env_on = ui_profile.env_trim_cached("NY_UI_DOCK") != "0"
   }
   _gui_dock_env_on
}

fn _gui_studio_split() bool {
   _gui_show_editor && _gui_workspace_mode==1 && _gui_dock_enabled() &&
   ui_shell.dock_class(_win_w,_win_h,_gui_scale)==2
}

fn _gui_dock_path() str {
   def explicit = ui_profile.env_trim_cached("NY_UI_LAYOUT_FILE")
   if explicit.len > 0 { return explicit }
   if ui_profile.env_truthy_cached("NYTRIX_UI_REPLAY") { return "" }
   def base = ospath.config_dir()
   if base.len <= 0 { return "" }
   base + "/nytrix/engine-studio-"+(_dock_class==1 ? "shared" : (_dock_class==0 ? "compact" : "layout"))+"-v4.txt"
}

fn _gui_dock_source() str {
   ;; The file to read: this version's, else the one an older build left.
   def path=_gui_dock_path()
   if path=="" || osfs.is_file(path) || !str.endswith(path,"-v4.txt") { return path }
   str.str_slice(path,0,path.len-6)+"v3.txt"
}

mut bool _gui_dock_built=false

fn _gui_dock_default_layout() bool {
   "Builds the initial layout from visible tools only. Hidden tools reserve no viewport space."
   _gui_dock_built=true
   gui.undock_window("studio_drawer")
   gui.show_window("studio_drawer",false)
   for r in sections.rows() {
      gui.undock_window(to_str(r[0]))
      gui.show_window(to_str(r[0]),false)
   }
   def ids = ["editor_main", "inspector", "profiler", "workspace_grid", "node_graph", "widget_probe", "widget_gallery", "asset_browser"]
   mut i = 0
   while i < ids.len {
      def id = to_str(ids.get(i, ""))
      gui.undock_window(id)
      gui.show_window(id, false)
      i += 1
   }
   gui.show_window("editor_main", _gui_show_editor)
   gui.show_window("inspector", _gui_show_inspector)
   gui.show_window("workspace_grid", _gui_show_workspace)
   gui.show_window("node_graph", _gui_show_graph)
   gui.show_window("widget_probe", _gui_show_probe)
   gui.show_window("widget_gallery", _gui_show_gallery)
   gui.show_window("asset_browser", _gui_studio_split() || (_gui_show_browser && !_gui_show_editor))
   if _gui_show_editor && _gui_workspace_mode==1 && _gui_show_inspector && !_gui_show_probe &&
   !_gui_show_workspace && !_gui_show_graph && !_gui_show_gallery {
      if _dock_class<2 {
         if !gui.dock_layout_load("engine", "dock1 [h 0.5700 {0 @viewport} {1 editor_main inspector}] |editor_main 0 26 420 320 1 |inspector 0 26 420 320 1") { return false }
         if _dock_class==1 { return gui.dock_split_ratio("engine","",0.68) }
         return true
      }
      return gui.dock_layout_load("engine",ui_shell.studio_dock_layout(_win_w,_gui_scale))
   }
   mut ok = gui.dock_window("engine", "@viewport")
   if _gui_show_editor { ok = gui.dock_window("engine", "editor_main", "@viewport", "left") && ok }
   if _gui_studio_split() {
      ok = gui.dock_window("engine","asset_browser","editor_main","bottom") && ok
   } elif _gui_show_browser && !_gui_show_editor {
      ok = gui.dock_window("engine", "asset_browser", "@viewport", "bottom") && ok
   }
   ;; Add enabled side tools as tabs, with Inspector last so it is the active
   ;; tab in the standard full-editor capture. Disabled tools never enter the
   ;; tree and therefore cannot leave empty tab chrome behind.
   mut side_ids = []
   if _gui_show_workspace { side_ids = side_ids.append("workspace_grid") }
   if _gui_show_graph { side_ids = side_ids.append("node_graph") }
   if _gui_show_probe { side_ids = side_ids.append("widget_probe") }
   if _gui_show_gallery { side_ids = side_ids.append("widget_gallery") }
   if _gui_show_inspector { side_ids = side_ids.append("inspector") }
   if side_ids.len > 0 {
      def anchor = to_str(side_ids.get(0, ""))
      ok = gui.dock_window("engine", anchor, "@viewport", "right") && ok
      mut side_i = 1
      while side_i < side_ids.len {
         ok = gui.dock_window("engine", to_str(side_ids.get(side_i, "")), anchor, "center") && ok
         side_i += 1
      }
      if _gui_show_inspector { gui.focus_window("inspector") }
   }
   if _gui_show_editor && side_ids.len > 0 {
      gui.dock_split_ratio("engine", "", 0.24)
      gui.dock_split_ratio("engine", "b", 0.66)
   } elif _gui_show_editor {
      gui.dock_split_ratio("engine", "", 0.24)
   } elif side_ids.len > 0 {
      gui.dock_split_ratio("engine", "", 0.70)
   }
   if !ok {
      eprint("[ui:batch:dock-layout] failed to build capture dock tree")
      return false
   }
   if ui_profile.env_truthy_cached("NY_UI_FITCAM_TRACE") {
      print("[ui:batch:dock-layout] shot=" + _gui_shot_name + " windows=" + to_str(gui.dock_windows("engine")))
   }
   true
}

mut bool _drawer_docked=false
mut bool _dock_reset_pending=false

fn _gui_request_dock_reset() { _dock_reset_pending=true }

fn _gui_dock_begin_frame(f64 inset=0.0,bool drawer=false,bool files=false,f64 reveal=1.0) bool {
   "Restores or builds the layout once, runs the dockspace, and writes the layout file when the arrangement has changed."
   def preset = _gui_layout_preset_env()
   def capture = _batch_dump_enabled()
   def bool studio_split = _gui_studio_split()
   def shape = studio_split ? ":studio" : (_gui_show_editor ? ":editor" : ":tools")
   def dock_preset = (capture ? ("capture:" + _gui_shot_name + ":" + preset) : preset)+shape
   def dock_kind = ui_shell.dock_class(_win_w, _win_h, _gui_scale)
   if _dock_reset_pending {
      _dock_reset_pending=false
      _gui_dock_ready=true
      _dock_class=dock_kind
      _gui_dock_preset=dock_preset
      _drawer_docked=false
      _ = _gui_dock_default_layout()
      _gui_dock_saved=""
   } elif !_gui_dock_ready || dock_kind != _dock_class {
      _dock_class = dock_kind
      _drawer_docked = false
      _gui_dock_ready = true
      _gui_dock_preset = dock_preset
      mut loaded = false
      def path = _gui_dock_source()
      if !capture && _gui_show_editor && _gui_workspace_mode==1 && path.len > 0 && osfs.is_file(path) {
         def saved = file_read(path)
         if is_ok(saved) {
            def saved_tree=str.strip(to_str(unwrap(saved)))
            ;; Older sessions could persist just the Assets leaf during
            ;; shutdown. Such a tree covers the entire 3D viewport.
            if str.find(saved_tree,"@viewport")>=0 { loaded=gui.dock_layout_load("engine",saved_tree) }
            if loaded { _=sections.adopt("engine",saved_tree,dock_kind==2) }
         }
      }
      if !loaded {
         if !_gui_dock_default_layout() && capture { exit(2) }
      }
      if loaded && studio_split && !gui.dock_windows("engine").contains("asset_browser") {
         if !gui.dock_window("engine","asset_browser","editor_main","bottom") { _ = _gui_dock_default_layout() }
      }
      if loaded && gui.dock_windows("engine").contains("profiler") {
         gui.undock_window("profiler")
         gui.show_window("profiler",false)
         _gui_dock_saved = ""
      } else {
         _gui_dock_saved = gui.dock_layout_save("engine")
      }
   } elif dock_preset != _gui_dock_preset {
      ;; Choosing a layout preset resets the arrangement.
      _gui_dock_preset = dock_preset
      _drawer_docked=false
      if !_gui_dock_default_layout() && capture { exit(2) }
   }
   ;; A tree just built holds only the core panels; the rest join as tabs.
   ;; Captures compare those panels alone.
   if _gui_dock_built {
      _gui_dock_built=false
      if _gui_show_editor && _gui_show_inspector && !capture { _=sections.adopt("engine","",dock_kind==2) }
      _gui_dock_saved=gui.dock_layout_save("engine")
   }
   sections.settle()
   if drawer!=_drawer_docked {
      if drawer {
         gui.show_window("studio_drawer",true)
         if !gui.dock_window("engine","studio_drawer","@viewport","bottom",0.80) {
            _ = gui.dock_window("engine","studio_drawer","","bottom",0.80)
         }
      } else {
         gui.undock_window("studio_drawer")
         gui.show_window("studio_drawer",false)
      }
      _drawer_docked=drawer
   }
   def bool show_assets = studio_split || (_gui_show_browser && !_gui_show_editor)
   gui.show_window("asset_browser", show_assets)
   if files { gui.focus_window(show_assets ? "asset_browser" : "editor_main") }
   gui.dockspace("engine", 0.0, inset, _win_w, _win_h-inset, reveal)
   _gui_dock_tick += 1
   if _gui_show_editor && _gui_workspace_mode==1 && !drawer && !capture && !gui.mouse_down() {
      def save_now = ticks()
      if save_now - _gui_dock_last_save_ns >= 1000000000 {
         _gui_dock_last_save_ns = save_now
         def now = gui.dock_layout_save("engine")
         if now != _gui_dock_saved && str.find(now,"@viewport")>=0 {
            _gui_dock_saved = now
            def path = _gui_dock_path()
            if path.len > 0 {
               def dir = ospath.dirname(path)
               if dir.len > 0 && !osfs.is_dir(dir) { osfs.make_dir(dir) }
               file_write(path, now + "\n")
            }
         }
      }
   }
   if _gui_layout_warm_frames > 0 { _gui_layout_warm_frames -= 1 }
   else { _gui_layout_dirty = false }
   true
}

fn _gui_apply_tiled_layout(bool force=false) bool {
   if !force && !_gui_layout_dirty && _gui_layout_warm_frames <= 0 { return false }
   _gui_sanitize_workspace_state()
   def plan = ui_shell.tiled_layout_plan(
      _gui_layout_preset_env(), _win_w, _win_h, _gui_layout_gap, _gui_workspace_mode,
      _gui_show_editor, _gui_show_gallery, _gui_show_probe, _gui_show_browser,
      _gui_show_inspector, false, _gui_show_workspace, _gui_show_graph
   )
   def editor_plan, inspector_plan = plan.get("editor_main", dict(0)), plan.get("inspector", dict(0))
   if is_dict(editor_plan) { _gui_editor_rect = editor_plan.get("rect", _gui_editor_rect) }
   if is_dict(inspector_plan) { _gui_inspector_rect = inspector_plan.get("rect", _gui_inspector_rect) }
   if bool(plan.get("focus_only", false)) {
      def ids = ui_shell.focus_window_ids(
         false, _gui_show_workspace, _gui_show_graph, _gui_show_inspector,
         _gui_show_browser, _gui_show_editor, _gui_show_probe, _gui_show_gallery)
      ui_editor.apply_focus_layout(ids, _win_w, _win_h, _gui_layout_gap)
   } else {
      ui_shell.apply_tool_plan(plan)
   }
   if _gui_layout_warm_frames > 0 { _gui_layout_warm_frames -= 1 }
   else { _gui_layout_dirty = false }
   true
}

fn _gui_refresh_auto_scale() bool {
   ;; The explicit manual flag is retained for synthetic renderer probes.
   if _gui_scale_manual { return false }
   def next = ui_app.app_effective_scale(_gui_dpi_scale,ui_app.app_preferred_zoom())
   if ui_app.app_absf(next - _gui_scale) <= 0.001 { return false }
   _gui_scale = next
   _gui_layout_dirty = true
   _gui_layout_warm_frames = 3
   true
}

fn _scene_editor_tools_enabled() bool {
   _gui_editor_shell_open() || _selection_overlay_dump_mode == 1 || _gui_probe_mode_enabled()
}
