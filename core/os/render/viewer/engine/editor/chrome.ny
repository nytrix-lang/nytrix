;; Keywords: engine editor chrome panels toolbar embedded os ui render viewer scene
;; Chrome and panel helpers for the embedded engine editor surface.
;; References:
;; - core.os.render.viewer.apps.editor.mod
;; - core.os.render.viewer.engine.editor.mod
module core.os.render.viewer.engine.editor.chrome(EDITOR_TAB_ITEMS, SHOT_PRESET_ITEMS, graph_node, graph_nodes, graph_links, selected_graph_node, standalone_now, standalone_rect, visibility_changed, visibility_snapshot, chrome_metrics, draw_header, draw_footer, draw_style_tab, draw_layout_tab, draw_graph_body)
use core
use core.math (clamp)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.editor.ui.colorpicker as colorpicker
use core.os.render.viewer.base.host.app as ui_app
use core.os.render.viewer.base.diagnostics.dump as ui_profile

def EDITOR_TAB_ITEMS = ["Assets", "Scene", "Appearance", "Workspace", "Game"]
def SHOT_PRESET_ITEMS = [
   "full_editor",
   "full_editor_workspace",
   "editor_catalog",
   "editor_hierarchy",
   "editor_scene",
   "editor_scene_compact",
   "editor_view",
   "editor_probe",
   "gallery_basics",
   "browser_catalog",
   "inspector_scene", "inspector_settings",
   "graph", "profiler"
]

fn graph_node(any title, any x, any y, any inputs, any outputs, any selected=false, any w=180.0) dict { ui_app.app_graph_node(title, x, y, inputs, outputs, selected, w) }

fn graph_nodes() list {
   "Runs the graph nodes operation."
   [
      graph_node("Asset Source", 16.0, 20.0, [], ["Mesh", "Textures", "Anim"], true, 186.0),
      graph_node("Scene Build", 236.0, 20.0, ["Mesh", "Textures", "Anim"], ["Drawables"], false, 198.0),
      graph_node("Animation", 16.0, 162.0, ["Anim"], ["Skinned"], false, 186.0),
      graph_node("Visibility", 236.0, 152.0, ["Drawables", "Skinned"], ["Visible"], false, 198.0),
      graph_node("Lighting", 16.0, 282.0, ["Visible"], ["Lit Color"], false, 186.0),
      graph_node("Post / Present", 236.0, 282.0, ["Lit Color"], ["Frame"], false, 198.0)
   ]
}

fn graph_links() list {
   "Runs the graph links operation."
   [
      [0, 0, 1, 0],
      [0, 1, 1, 1],
      [0, 2, 2, 0],
      [1, 0, 3, 0],
      [2, 0, 3, 1],
      [3, 0, 4, 0],
      [4, 0, 5, 0]
   ]
}

fn selected_graph_node(any nodes) any {
   "Runs the selected graph node operation."
   mut i = 0
   def n = is_list(nodes) ? nodes.len : 0
   while i < n {
      def node = nodes.get(i, 0)
      if is_dict(node) && bool(node.get("selected", false)) { return node }
      i += 1
   }
   0
}

fn standalone_now(any show_editor, any workspace_mode, any show_gallery, any show_probe, any show_browser, any show_inspector, any show_profiler, any show_workspace, any show_graph) bool {
   "Runs the standalone now operation."
   bool(show_editor) && int(workspace_mode) != 1 &&
   !bool(show_gallery) && !bool(show_probe) && !bool(show_browser) &&
   !bool(show_inspector) && !bool(show_profiler) && !bool(show_workspace) && !bool(show_graph)
}

fn standalone_rect(any preset, any win_w, any win_h, any layout_gap) list {
   "Runs the standalone rect operation."
   def root_w = max(0.0, float(win_w))
   def root_h = max(0.0, float(win_h))
   [0.0, 0.0, root_w, root_h]
}

fn visibility_snapshot(any gallery, any probe, any browser, any profiler, any workspace, any graph, any inspector) list {
   "Packs editor tool visibility into a stable comparison row."
   [bool(gallery), bool(probe), bool(browser), bool(profiler), bool(workspace), bool(graph), bool(inspector)]
}

fn visibility_changed(any prev, any gallery, any probe, any browser, any profiler, any workspace, any graph, any inspector) bool {
   "Returns true when any editor tool visibility bit changed."
   def row = is_list(prev) ? prev : []
   row.get(0, false) != bool(gallery) ||
   row.get(1, false) != bool(probe) ||
   row.get(2, false) != bool(browser) ||
   row.get(3, false) != bool(profiler) ||
   row.get(4, false) != bool(workspace) ||
   row.get(5, false) != bool(graph) ||
   row.get(6, false) != bool(inspector)
}

fn chrome_metrics(any editor_w, any editor_h) dict {
   "Runs the chrome metrics operation."
   def w, h = float(editor_w), float(editor_h)
   def compact = w < 620.0 || h < 430.0
   def dense = compact || w < 1180.0 || h < 700.0
   {
      "compact": compact,
      "dense": dense,
      "compact_header": compact || h < 420.0,
      "summary_cols": compact ? 1 : (dense ? 2 : 3),
      "toolbar_w": compact ? 30.0 : (dense ? 34.0 : 68.0),
      "toolbar_w_console": compact ? 30.0 : (dense ? 34.0 : 78.0)
   }
}

fn _footer_chars(any editor_w) int {
   def w = float(editor_w)
   if w <= 0.0 { return 96 }
   int(clamp((w - 36.0) / 10.0, 24.0, 160.0))
}

fn _ellipsize_middle(any s, any max_chars) str {
   def txt = to_str(s)
   def limit = int(max_chars)
   if limit <= 0 { return "" }
   if txt.len <= limit { return txt }
   if limit <= 6 { return str.str_slice(txt, 0, max(0, limit)) }
   def keep = max(1, limit - 3)
   def head = max(3, keep / 2)
   def tail = max(1, keep - head)
   str.str_slice(txt, 0, head) + "..." + str.str_slice(txt, max(0, txt.len - tail), txt.len)
}

fn _basename(any path) str {
   def s = to_str(path)
   if s.len <= 0 { return "" }
   mut i = s.len - 1
   while i >= 0 {
      def c = load8(s, i)
      match c {
         47, 92 -> { return str.str_slice(s, i + 1, s.len) }
         _ -> {}
      }
      i -= 1
   }
   s
}

fn _txt(any value, str fallback="") str {
   if value == nil { return fallback }
   def out = to_str(value)
   out == "<nil>" ? fallback : out
}

fn _footer_path(any path, any max_chars) str {
   def p = to_str(path)
   def limit = int(max_chars)
   if p.len <= limit { return p }
   def base = _basename(p)
   if base.len > 0 {
      def compact = ".../" + base
      if compact.len <= limit { return compact }
      return ".../" + _ellipsize_middle(base, max(4, limit - 4))
   }
   _ellipsize_middle(p, limit)
}

fn _toolbar_button(any id, any icon, any label, any w, any active) bool { gui.icon_button(id, icon, label, float(w), 28.0, bool(active)) }

fn _stat_card(any id, any title, any value, any subtitle, any w, any h, list color) any {
   gui.stat_card(id, title, value, subtitle, float(w), float(h), color)
}

mut int _hdr_fps_last = -1
mut str _hdr_fps_str = ""
mut int _hdr_draws_last = -1
mut str _hdr_draws_str = ""
mut int _hdr_fms_q_last = -1
mut str _hdr_fms_str = ""

fn _hdr_fps_text(any fps_value) str {
   def int fi = int(fps_value)
   if fi != _hdr_fps_last {
      _hdr_fps_last = fi
      _hdr_fps_str = to_str(fi) + " fps"
   }
   _hdr_fps_str
}

fn _hdr_draws_text(int draws) str {
   if draws != _hdr_draws_last {
      _hdr_draws_last = draws
      _hdr_draws_str = to_str(draws) + " draws"
   }
   _hdr_draws_str
}

fn _hdr_frame_ms_text(f64 frame_ms) str {
   def int q = int(frame_ms * 100.0 + 0.5)
   if q != _hdr_fms_q_last {
      _hdr_fms_q_last = q
      _hdr_fms_str = f"{frame_ms:.2f}ms frame"
   }
   _hdr_fms_str
}

fn draw_header(any scene_name, any fps_value, any layout_name, any active_shot, any tab, any editor_w, any editor_h, any card_w, any scene_icon, any hierarchy_icon, any theme_icon, any console_icon, dict renderer_stats, any renderer_hotspot) int {
   "Draws draw header."
   def w, h = float(editor_w), float(editor_h)
   def compact = w < 620.0 || h < 430.0
   def dense = compact || w < 1180.0 || h < 700.0
   def compact_header = compact || h < 420.0
   def summary_cols = compact ? 1 : (dense ? 2 : 3)
   def toolbar_w = compact ? 30.0 : (dense ? 34.0 : 68.0)
   def toolbar_w_console = compact ? 30.0 : (dense ? 34.0 : 78.0)
   def raw_scene = to_str(scene_name)
   def shown_scene = (raw_scene.len > 0) ? raw_scene : "No scene"
   def layout_now = to_str(layout_name)
   mut selected = int(tab)
   def fps_txt = _hdr_fps_text(fps_value)
   if compact_header {
      gui.text_colored(shown_scene + "  " + fps_txt, gui.theme_color("text_dim"))
   } else {
      gui.text_colored("Nytrix Editor", gui.theme_color("text"))
      gui.text_colored(shown_scene + "  " + fps_txt + "  " + layout_now, gui.theme_color("text_dim"))
   }
   if _toolbar_button("toolbar_catalog", scene_icon, dense ? "" : "Catalog", dense ? toolbar_w : 76.0, selected == 0) { selected = 0 }
   gui.same_line()
   if _toolbar_button("toolbar_hierarchy", hierarchy_icon, dense ? "" : "Hierarchy", dense ? toolbar_w : 88.0, selected == 1) { selected = 1 }
   gui.same_line()
   if _toolbar_button("toolbar_theme", theme_icon, dense ? "" : "Theme", toolbar_w, selected == 2) { selected = 2 }
   gui.same_line()
   if _toolbar_button("toolbar_console", console_icon, dense ? "" : "Layout", toolbar_w_console, selected == 3) { selected = 3 }
   if compact_header {
      return selected
   }
   if dense {
      def hotspot = _txt(renderer_hotspot, "steady")
      gui.text_colored(
         _hdr_draws_text(int(renderer_stats.get("draws", 0))) + "  " +
         hotspot + "  " +
         _ellipsize_middle(active_shot, 28),
         gui.theme_color("text_dim"))
      return selected
   }
   _stat_card("editor_scene_card",
      "Scene",
      (raw_scene.len > 0) ? raw_scene : "<none>",
      "layout " + layout_now,
      float(card_w), 50.0,
      gui.theme_color("accent"))
   if summary_cols > 1 { gui.same_line() }
   def frame_ms = float(renderer_stats.get("frame_ms", 0.0))
   _stat_card("editor_runtime_card",
      "Runtime",
      fps_txt,
      _hdr_frame_ms_text(frame_ms),
      float(card_w), 50.0,
      gui.theme_color("text_dim"))
   if summary_cols > 2 { gui.same_line() }
   if !compact {
      def hotspot = _txt(renderer_hotspot, "steady")
      _stat_card("editor_renderer_card",
         "Renderer",
         _hdr_draws_text(int(renderer_stats.get("draws", 0))),
         hotspot,
         float(card_w), 50.0,
         gui.theme_color("ok"))
   }
   gui.text_colored("Shot: " + to_str(active_shot), gui.theme_color("text_dim"))
   selected
}

fn draw_footer(any last_dump_path, any last_probe_text, bool trace=false, any editor_w=0.0) any {
   "Draws draw footer."
   if trace { ui_profile.print_text("[ui:gui-editor] footer") }
   def dump_path = _txt(last_dump_path)
   def probe_text = _txt(last_probe_text)
   if dump_path.len == 0 && probe_text.len == 0 { return 0 }
   def row_h = gui.text_line_height()
   ;; A separator alone is not useful when no diagnostic line fits.
   if gui.remaining_h(0.0) < row_h + gui.layout_gap() + 1.0 { return 0 }
   gui.separator()
   if trace { ui_profile.print_text("[ui:gui-editor] footer_sep") }
   def budget = _footer_chars(editor_w)
   if dump_path.len > 0 && gui.remaining_h(0.0) >= row_h {
      if trace { ui_profile.print_text("[ui:gui-editor] footer_dump") }
      if dump_path != _footer_dump_in || budget != _footer_dump_budget {
         _footer_dump_in = dump_path
         _footer_dump_budget = budget
         _footer_dump_out = "Last dump: " + _footer_path(dump_path, max(8, budget - 11))
      }
      gui.text_colored(_footer_dump_out, gui.theme_color("text_dim"))
   }
   if trace { ui_profile.print_text("[ui:gui-editor] footer_probe_check") }
   if probe_text.len > 0 && gui.remaining_h(0.0) >= row_h {
      if trace { ui_profile.print_text("[ui:gui-editor] footer_probe") }
      if probe_text != _footer_probe_in || budget != _footer_probe_budget {
         _footer_probe_in = probe_text
         _footer_probe_budget = budget
         _footer_probe_out = "Probe: " + _ellipsize_middle(probe_text, max(8, budget - 7))
      }
      gui.text_colored(_footer_probe_out, gui.theme_color("text_dim"))
   }
}

mut str _footer_dump_in = ""
mut int _footer_dump_budget = -1
mut str _footer_dump_out = ""
mut str _footer_probe_in = ""
mut int _footer_probe_budget = -1
mut str _footer_probe_out = ""
mut int _settings_fold_rev = -1
mut any _settings_fold_style = nil

fn _settings_fold(str id, str label) bool {
   ;; A compact settings group sits directly on the panel surface.
   def int rev = gui.theme_revision()
   if rev != _settings_fold_rev || _settings_fold_style == nil {
      _settings_fold_style = {
         "active": {"background": gui.theme_color("window")},
         "hovered": {"background": gui.theme_color("surface_hover")}
      }
      _settings_fold_rev = rev
   }
   gui.collapsing_header(id, label, false, _settings_fold_style)
}

fn _settings_pair(f64 min_width) {
   if gui.remaining_w() >= min_width * gui.scale() {
      gui.layout_row([0.0,0.0],4.0*gui.scale())
   }
}

fn draw_style_tab(dict st) dict {
   "Live workspace style settings."
   mut out = st
   def dense = bool(st.get("dense", gui.dense()))
   out["reset_zoom"] = false
   if gui.theme_picker("studio_palette") {
      out["accent"] = gui.accent()
      out["bg"] = gui.theme_color("bg_canvas")
      out["bg_changed"] = true
   }
   if dense { _settings_pair(320.0) }
   out["scale"] = gui.slider_float("ui_scale", "UI scale (shared)", float(st.get("scale", 0.85)), 0.5, 3.00)
   if dense { gui.tooltip("Ctrl + / - to zoom; Ctrl+0 restores the default zoom.") }
   out["gap"] = float(gui.slider_int("layout_gap", dense ? "Floating gap" : "Floating panel gap", int(st.get("gap", 0.0)), 0, 32))
   if dense {
      gui.tooltip("Space between floating panels. Docked panels are unaffected.")
      ;; The runtime supplies the effective default scale and owns the
      ;; monitor-independent zoom. A reset is an explicit request even if
      ;; the current effective scale is already clamped to the default.
      def reset_scale = float(st.get("reset_scale", 0.0))
      if reset_scale > 0.0 {
         _settings_pair(176.0)
         if gui.small_button("reset_zoom", "Reset zoom") { out["reset_zoom"] = true }
         gui.tooltip("Restore default UI zoom (Ctrl+0).")
      }
      if gui.small_button("reset_gap", "Reset gap") { out["gap"] = 4.0 }
      gui.tooltip("Restore the default floating panel gap.")
   }
   def bg0 = colorpicker.rgba(st.get("bg", [0.0, 0.0, 0.0, 1.0]), [0.0, 0.0, 0.0, 1.0])
   def accent0 = colorpicker.rgba(st.get("accent", gui.theme_color("accent")), gui.theme_color("accent"))
   if !dense || _settings_fold("appearance_colors", "Custom colors") {
      out["bg"] = colorpicker.edit4("clear_color", "Clear Color", bg0, [0.0, 0.0, 0.0, 1.0])
      out["accent"] = colorpicker.edit4("accent_color", "UI Accent", accent0, gui.theme_color("accent"))
   } else {
      out["bg"] = bg0
      out["accent"] = accent0
   }
   out["bg_changed"] = bool(out.get("bg_changed",false)) || colorpicker.changed(bg0, out.get("bg", bg0))
   out["accent_changed"] = colorpicker.changed(accent0, out.get("accent", accent0))
   out
}

fn draw_layout_tab(dict st) list {
   "Draws draw layout tab."
   def dense = bool(st.get("dense", gui.dense()))
   def layout_items = st.get("layout_items", [])
   def shot_items = st.get("shot_items", [])
   def slot_items = st.get("slot_items", [])
   def layout_now = to_str(st.get("layout_now", ""))
   def active_shot = to_str(st.get("active_shot", ""))
   mut probe_overlay = bool(st.get("probe_overlay", false))
   mut layout_name = to_str(st.get("layout_name", layout_now))
   mut shot_name = to_str(st.get("shot_name", active_shot))
   mut slot_idx = int(st.get("slot_idx", 0))
   mut layout_dirty = false
   mut action = ""
   def z=gui.scale()
   gui.text_colored("Arrangement","text_dim")
   def bool wide = dense && gui.remaining_w() >= 320.0*z
   if wide { gui.layout_row([0.0,0.0],4.0*z) }
   def layout_idx = max(0, ui_app.app_list_find_text(layout_items, layout_name))
   def next_layout_idx = gui.combo_box("layout_preset", "Layout", layout_items, layout_idx, 0.0, 4)
   if dense { gui.tooltip("Choose the panel arrangement.") }
   if next_layout_idx >= 0 && next_layout_idx != layout_idx {
      layout_name = to_str(layout_items.get(next_layout_idx, layout_now))
      layout_dirty = true
   }
   if !wide {
      if gui.button("layout_tile", "Reset arrangement", dense ? gui.remaining_w() : 0.0) { action = "retile" }
      if dense { gui.tooltip("Restore the selected arrangement. Saved slots are kept.") }
   }
   slot_idx = gui.combo_box("layout_slot", "Saved layout", slot_items, slot_idx, 0.0, 4)
   if dense { gui.tooltip("Select a slot for saving or restoring the current arrangement.") }
   if wide {
      ;; Reset belongs under Layout; Save and Load share the Saved layout
      ;; column. Match the first row's column boundary exactly.
      gui.layout_row([(gui.remaining_w()-4.0*z)*0.5,0.0,0.0],4.0*z)
      if gui.button("layout_tile", "Reset arrangement", 0.0) { action = "retile" }
      gui.tooltip("Restore the selected arrangement. Saved slots are kept.")
   } elif !dense || gui.remaining_w() >= 176.0*z {
      gui.layout_row([0.0,0.0],4.0*z)
   }
   if gui.button("layout_save", dense ? "Save" : "Save layout", 0.0) { action = "save_slot" }
   if dense { gui.tooltip("Save the current arrangement to the selected slot.") }
   if gui.button("layout_load", dense ? "Load" : "Load layout", 0.0) { action = "load_slot" }
   if dense { gui.tooltip("Restore the arrangement from the selected slot.") }
   if !dense {
      gui.separator()
      gui.text_colored("Workspace presets","text_dim")
   }
   def bool pending_shot = shot_name != active_shot && shot_name.len > 0
   if !dense || _settings_fold("workspace_presets",pending_shot ? "Workspace presets (pending)" : "Workspace presets") {
      def shot_idx = max(0, ui_app.app_list_find_text(shot_items, shot_name))
      def next_shot_idx = gui.combo_box("shot_preset", "Preset", shot_items, shot_idx, 0.0, 6)
      if next_shot_idx >= 0 && next_shot_idx != shot_idx {
         shot_name = to_str(shot_items.get(next_shot_idx, active_shot))
      }
      if gui.button("apply_shot", "Apply preset", 0.0) { action = "apply_shot" }
      if dense {
         gui.tooltip("Apply the selected workspace preset.")
         if active_shot.len > 0 && shot_name != active_shot {
            gui.text_colored("Active: " + _ellipsize_middle(active_shot,max(8,int(gui.remaining_w()/(8.0*z))-8)),"text_dim")
         }
      }
   }
   if dense ? _settings_fold("workspace_diagnostics",probe_overlay ? "Diagnostics (overlay on)" : "Diagnostics") : gui.collapsing_header("workspace_diagnostics","Diagnostics",false) {
      probe_overlay = gui.checkbox("probe_overlay", "Debug overlay", probe_overlay)
      ;; Both old capture actions invoke the same snapshot in the runtime.
      ;; Keep the legacy IDs in the non-dense UI, expose one action here.
      if dense { _settings_pair(300.0) }
      elif gui.button("dump_shot", "Capture shot", 0.0) { action = "dump_shot" }
      if gui.button("frame_dump", "Capture screenshot", 0.0) { action = "frame_dump" }
      if dense { gui.tooltip("Save a screenshot of the current workspace.") }
      if gui.button("graph_reset_shell", "Reset graph", 0.0) { action = "reset_graph" }
      if dense { gui.tooltip("Restore the default editor graph.") }
      if dense { _settings_pair(220.0) } else { gui.layout_row([0.0,0.0],4.0*z) }
      if gui.button("probe_now", "Inspect UI", 0.0) { action = "probe" }
      if dense { gui.tooltip("Inspect the current UI and report the result.") }
      if gui.button("focus_probe", "Print probe", 0.0) { action = "print_probe" }
      if dense { gui.tooltip("Print the UI probe to the process output.") }
   }
   gui.set_debug_overlay(probe_overlay)
   [probe_overlay, layout_name, shot_name, slot_idx, layout_dirty, action]
}

fn draw_graph_body(any nodes, any links, any selected, any card_w, any canvas_h, any grid) list {
   "Draws draw graph body."
   _stat_card("graph_nodes_card",
      "Nodes",
      to_str(is_list(nodes) ? nodes.len : 0),
      "graph blocks",
      float(card_w), 58.0,
      gui.theme_color("text"))
   gui.same_line()
   _stat_card("graph_links_card",
      "Links",
      to_str(is_list(links) ? links.len : 0),
      "edges",
      float(card_w), 58.0,
      gui.theme_color("accent"))
   gui.same_line()
   def sel_title = is_dict(selected) ? to_str(selected.get("title", "Node")) : "<none>"
   def sel_hint = is_dict(selected) ? "live details below" : "click a node header"
   _stat_card("graph_selected_card",
      "Selected",
      sel_title,
      sel_hint,
      float(card_w), 58.0,
      gui.theme_color("text_dim"))
   mut out = gui.node_canvas("editor_graph",
      is_list(nodes) ? nodes : [],
      is_list(links) ? links : [],
      0.0,
      float(canvas_h),
      float(grid))
   if is_dict(selected) {
      gui.separator()
      gui.text("Selected: " + to_str(selected.get("title", "Node")))
      gui.text("Inputs: " + to_str(selected.get("inputs", []).len) + "  Outputs: " + to_str(selected.get("outputs", []).len))
   }
   out
}

#main {
   def nodes, links = graph_nodes(), graph_links()
   assert(nodes.len == 6, "editor chrome node count")
   assert(nodes[0].get("title", "") == "Asset Source" && nodes[0].get("selected", false), "editor chrome selected source")
   assert(links.len == 7 && links[0] == [0, 0, 1, 0], "editor chrome links")
   def selected = selected_graph_node(nodes)
   assert(is_dict(selected) && selected.get("title", "") == "Asset Source", "editor chrome selected node")
   assert(selected_graph_node([]) == 0, "editor chrome empty selection")
   def custom = graph_node("Probe", 1.0, 2.0, ["in"], ["out"], true, 222.0)
   assert(custom.get("title", "") == "Probe" && custom.get("inputs", []).len == 1 && custom.get("outputs", []).len == 1, "editor chrome custom node")
   assert(standalone_now(true, 0, false, false, false, false, false, false, false) && !standalone_now(true, 1, false, false, false, false, false, false, false) && !standalone_now(true, 0, true, false, false, false, false, false, false), "editor chrome standalone policy")
   def vis = visibility_snapshot(false, false, true, false, false, false, false)
   assert(!visibility_changed(vis, false, false, true, false, false, false, false) && visibility_changed(vis, true, false, true, false, false, false, false), "editor chrome visibility")
   def compact_rect = standalone_rect("compact", 1200.0, 800.0, 10.0)
   assert(compact_rect.len == 4 && float(compact_rect[0]) == 0.0 && float(compact_rect[2]) == 1200.0 && float(compact_rect[3]) == 800.0, "editor chrome compact rect")
   def regular_rect = standalone_rect("regular", 1600.0, 1000.0, 12.0)
   assert(float(regular_rect[0]) == 0.0 && float(regular_rect[1]) == 0.0 && float(regular_rect[2]) == 1600.0, "editor chrome regular rect")
   def compact_metrics = chrome_metrics(420.0, 500.0)
   assert(compact_metrics.get("compact", false) && compact_metrics.get("summary_cols", 0) == 1, "editor chrome compact metrics")
   def dense_metrics = chrome_metrics(620.0, 500.0)
   assert(!dense_metrics.get("compact", true) && dense_metrics.get("dense", false) && dense_metrics.get("summary_cols", 0) == 2, "editor chrome dense metrics")
   assert(chrome_metrics(1440.0, 800.0).get("summary_cols", 0) == 3, "editor chrome wide metrics")
   print("✓ core.os.render.viewer.engine.editor.chrome self-test passed")
}
