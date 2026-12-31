;; Interactive examples of declarative layout, Elm, styles and SVG sprites.
module core.os.render.viewer.apps.gallery.layouts(create, draw, layout_tree, grid_tree, elm_update, elm_view, icon_names, icon_matches, icon_page, palette, scoped_style)
use core
use core.str as str
use core.os.fs as fs
use core.os.path as path
use core.os.render.viewer.interface.toolkit.flex as flex
use core.os.render.viewer.base.host.elm as elm
use core.os.render.viewer.graphics.assets.viewer as assets
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons

mut bool _palette_cache_valid = false
mut _palette_cache_bg = []
mut _palette_cache_surface = []
mut _palette_cache_accent = []
mut _palette_cache_palette = 0
mut _style_cache_colors = 0
mut _style_cache_style = 0
def _EMPTY_VALUES = dict(0)
def _ICON_SIZES = [16, 24, 32, 48]
def _ICON_SIZE_LABELS = ["16", "24", "32", "48"]
def _LAYOUT_ROW_2 = [0.0, 0.0]
def _LAYOUT_DIRECTIONS = ["Row", "Column"]
def _LAYOUT_JUSTIFY = ["Start", "Center", "End", "Between", "Around", "Evenly"]
def _WHITE_TINT = [1.0, 1.0, 1.0, 1.0]

fn icon_names() list {
   mut names = []
   for dir in assets.icon_dirs() {
      for entry in fs.list_dir(dir) {
         def file = to_str(entry)
         if !str.endswith(file, ".svg") || !fs.is_file(path.join(dir, file)) { continue }
         def name = str.str_slice(file, 0, file.len - 4)
         if !names.contains(name) { names = names.append(name) }
      }
   }
   sort(names)
}

fn icon_matches(list names, str query) list {
   def needle = str.lower(str.strip(query))
   mut matches = []
   for name in names {
      if needle.len == 0 || str.find(str.lower(to_str(name)), needle) >= 0 { matches = matches.append(name) }
   }
   matches
}

fn icon_page(list matches, int page, int capacity=24) list {
   def int n = int(max(1, min(24, capacity)))
   def int start = int(max(0, page)) * n
   def int end = int(min(start + n, matches.len))
   mut result = []
   mut int i = start
   while i < end {
      result = result.append(matches[i])
      i += 1
   }
   result
}

fn create() dict {
   def names = icon_names()
   {"direction": 0, "gap": 8, "pad": 8, "justify": 0, "grid_min": 140,
      "layout_values": {"layout_name": "Draft", "layout_level": 0.5, "layout_enabled": true, "layout_mode": 0},
      "layout_action": "No action yet", "layout_clicks": 0,
      "elm": elm.new({"count": 0, "step": 1}), "elm_before": nil,
      "background": [0.07, 0.08, 0.12, 1.0], "surface": [0.15, 0.17, 0.23, 1.0],
      "accent": [0.35, 0.55, 0.95, 1.0], "style_disabled": false, "style_checked": true, "style_value": 0.6,
      "style_clicks": 0, "icon_names": names, "icon_matches": names, "icon_query": "",
      "icon_page": 0, "icon_capacity": 0, "icon_size": 1, "icon_selected": names.get(0, ""), "icon_warm_key": "", "icon_warmed": 0,
      "icon_sprites": {}, "icon_preview_key": "", "icon_preview_sprite": nil}
}

fn _layout_xml(dict st, f64 scale=1.0) str {
   def tag = int(st.get("direction", 0)) == 0 ? "row" : "column"
   def justify = ["start", "center", "end", "between", "around", "evenly"][int(st.get("justify", 0))]
   "<" + tag + " id='layout_root' class='bg-surface rounded-lg border text-primary items-stretch' w='grow' h='grow' gap='" +
   to_str(float(st.get("gap", 8)) * scale) + "' pad='" + to_str(float(st.get("pad", 8)) * scale) + "' justify='" + justify + "'>" +
   "<component name='card'><column class='bg-surface-muted rounded-md p-2 gap-2 text-primary' w='grow'><slot/></column></component>" +
   "<use component='card' id='layout_form'><text class='text-lg'>Form</text><input id='layout_name' action='rename' w='grow' placeholder='Project name'>Name</input>" +
   "<checkbox id='layout_enabled' action='enable' w='grow'>Enabled</checkbox></use>" +
   "<use component='card' id='layout_settings'><text class='text-lg'>Settings</text><slider id='layout_level' action='level' w='grow' min='0' max='1'>Level</slider>" +
   "<combo id='layout_mode' action='mode' w='grow'>Mode<option>Draft</option><option>Review</option><option>Final</option></combo>" +
   "<button id='layout_apply' action='apply' w='grow'>Apply</button></use></" + tag + ">"
}

fn layout_tree(dict st, f64 scale=1.0) dict {
   def dict root = flex.from_xml(_layout_xml(st, scale))
   ;; Give the cards fixed heights so column justification is visible.
   ;; Limit row card widths on wide canvases to expose row justification.
   for child in root.get("children", []) {
      child["h"] = child.get("id") == "layout_form" ? 136.0 * scale : 190.0 * scale
      if int(st.get("direction", 0)) == 0 { child["max_w"] = 320.0 * scale }
      child["pad"] = 8.0 * scale
      child["gap"] = 6.0 * scale
      for widget in child.get("children", []) {
         if widget.contains("widget") {
            def kind = widget.get("widget")
            widget["h"] = (kind == "input" || kind == "slider" || kind == "combo" ? 46.0 : 28.0) * scale
         } elif widget.contains("text") { widget["h"] = 24.0 * scale }
         if widget.contains("font_size") { widget["font_size"] = int(float(widget.get("font_size")) * scale) }
      }
   }
   root
}

fn _grid_columns(f64 width, int minimum, f64 gap, f64 scale) int {
   int(max(1, min(4, int((width + gap) / (float(minimum) * scale + gap)))))
}

fn grid_tree(dict st, f64 width, f64 scale=1.0) dict {
   def gap = float(st.get("gap", 8)) * scale
   def columns = _grid_columns(width, int(st.get("grid_min", 140)), gap, scale)
   mut tracks = []
   mut cells = []
   for i in range(0, columns) { tracks = tracks.append("1fr") }
   for i in range(0, 6) {
      def id = "grid_cell_" + to_str(i)
      def label = ["Overview", "Timeline", "Assets", "Inspector", "Metrics", "Notes"][i]
      cells = cells.append(flex.styled_node(id, "bg-surface-muted rounded-md border text-primary items-center justify-center",
            [flex.text(id + "_text", label, {"font_size": int(14.0 * scale), "h": 18.0 * scale})],
            {"w": "grow", "h": "grow", "grid_column_span": i == 0 && columns >= 3 ? 2 : 1}))
   }
   flex.grid("responsive_grid", tracks, cells, [], gap, gap, {"w": "grow", "h": "grow"})
}

fn _flex_ink(str token) list {
   def c = gui.theme_color(token)
   [int(float(c[0]) * 255.0 + 0.5), int(float(c[1]) * 255.0 + 0.5),
      int(float(c[2]) * 255.0 + 0.5), int(float(c[3]) * 255.0 + 0.5)]
}

fn _theme_preview(dict tree) {
   ;; Utility classes carry a fixed palette. Resolve the example surfaces
   ;; against the live GUI theme so native widget captions remain legible.
   if tree.contains("background") {
      def root = tree.get("id") == "layout_root" || tree.get("id") == "elm_root"
      tree["background"] = _flex_ink(root ? "bg_canvas" : "surface")
   }
   if tree.contains("border") { tree["border"]["color"] = _flex_ink("border") }
   if tree.contains("text") { tree["color"] = _flex_ink(to_str(tree.get("theme_ink", "text"))) }
   for child in tree.get("children", []) { _theme_preview(child) }
}

fn _render_tree(dict tree, f64 width, f64 height, dict values=dict(0)) list {
   _theme_preview(tree)
   def result = flex.solve(tree, width, height, {"styled": gui.measure_flex_text})
   gui.spacer_px(height)
   def rect = gui.last_item_rect()
   gui.draw_flex_commands(flex.render_commands(result), float(rect[0]), float(rect[1]), values)
}

fn _cache_slot(dict st, str name) dict {
   mut slot = st.get(name, 0)
   if !is_dict(slot) {
      slot = dict(4)
      st[name] = slot
   }
   slot
}

fn _render_tree_cached(dict slot, str key, dict tree, f64 width, f64 height, dict values=dict(0)) list {
   ;; Solving and command-building are invariant between option/model changes;
   ;; cache the commands and only redraw the live widget records.
   def scale = gui.scale()
   def rev = gui.theme_revision()
   if !slot.contains("commands") || slot.get("k_key", nil) != key || float(slot.get("k_w", -1.0)) != width || float(slot.get("k_h", -1.0)) != height || float(slot.get("k_scale", -1.0)) != scale || slot.get("k_rev", nil) != rev {
      _theme_preview(tree)
      def result = flex.solve(tree, width, height, {"styled": gui.measure_flex_text})
      slot["commands"] = flex.render_commands(result)
      slot["k_key"] = key
      slot["k_w"] = width
      slot["k_h"] = height
      slot["k_scale"] = scale
      slot["k_rev"] = rev
      slot["key"] = key + "|" + to_str(width) + "|" + to_str(height) + "|" + to_str(scale) + "|" + to_str(rev)
   }
   gui.spacer_px(height)
   def rect = gui.last_item_rect()
   gui.draw_flex_commands(slot.get("commands", []), float(rect[0]), float(rect[1]), values)
}

fn _panel_slot(dict cache, str id) dict {
   mut slot = cache.get(id, 0)
   if !is_dict(slot) {
      slot = dict(4)
      cache[id] = slot
   }
   slot
}

fn _draw_layout(dict st) {
   def scale = gui.scale()
   def wide = gui.remaining_w() >= 420.0 * scale
   gui.text_colored("Layout settings", "text_dim")
   if wide { gui.layout_row(_LAYOUT_ROW_2, 10.0 * scale) }
   st["direction"] = gui.combo_box("layout_direction", "Direction", _LAYOUT_DIRECTIONS, int(st.get("direction", 0)))
   st["justify"] = gui.combo_box("layout_justify", "Justify", _LAYOUT_JUSTIFY, int(st.get("justify", 0)))
   if wide { gui.layout_row(_LAYOUT_ROW_2, 10.0 * scale) }
   st["gap"] = gui.slider_int("layout_gap", "Gap (dp)", st.get("gap", 8), 0, 24)
   st["pad"] = gui.slider_int("layout_pad", "Padding (dp)", st.get("pad", 8), 0, 20)
   def width = gui.remaining_w()
   ;; Fall back to a column at very narrow widths; display the effective mode.
   def min_row = (328.0 + float(st.get("gap")) + 2.0 * float(st.get("pad"))) * scale
   def effective = int(st.get("direction", 0)) == 0 && width < min_row ? 1 : int(st.get("direction", 0))
   gui.spacing(2.0)
   gui.text_colored(effective != int(st.get("direction", 0)) ? "Layout preview (stacked to fit)" : "Layout preview", "text_dim")
   def gap_val = st.get("gap")
   def pad_val = st.get("pad")
   def justify_val = st.get("justify")
   def height = (effective == 0 ? max(220.0, 202.0 + 2.0 * float(pad_val)) : 430.0) * scale
   mut dict values = st.get("layout_values")
   ;; Rebuilding the XML tree every frame dominated this page; only parse it
   ;; when a layout option or the UI scale actually changes.
   mut layout_key = to_str(st.get("layout_tree_key", ""))
   if layout_key.len == 0 || int(st.get("layout_k_dir", -1)) != effective || st.get("layout_k_gap", nil) != gap_val || st.get("layout_k_pad", nil) != pad_val || st.get("layout_k_justify", nil) != justify_val || float(st.get("layout_k_scale", -1.0)) != scale {
      layout_key = to_str(effective) + "|" + to_str(gap_val) + "|" + to_str(pad_val) + "|" + to_str(justify_val) + "|" + to_str(scale)
      st["layout_tree"] = layout_tree({"direction": effective, "gap": gap_val, "pad": pad_val, "justify": justify_val}, scale)
      st["layout_tree_key"] = layout_key
      st["layout_k_dir"] = effective
      st["layout_k_gap"] = gap_val
      st["layout_k_pad"] = pad_val
      st["layout_k_justify"] = justify_val
      st["layout_k_scale"] = scale
   }
   mut dict layout_cache = _cache_slot(st, "layout_render_cache")
   def actions = _render_tree_cached(layout_cache, layout_key, st.get("layout_tree"), width, height, values)
   for action in actions {
      def id = action.get("id", "")
      if action.contains("value") { values[id] = action.get("value") }
      if action.get("action") == "apply" { st["layout_clicks"] = int(st.get("layout_clicks", 0)) + 1 }
      st["layout_action"] = to_str(action.get("action")) + (action.contains("value") ? ": " + to_str(action.get("value")) : "")
   }
   st["layout_values"] = values
   def l_clicks = int(st.get("layout_clicks", 0))
   def l_act = to_str(st.get("layout_action", ""))
   if int(st.get("layout_stat_clicks", -1)) != l_clicks || st.get("layout_stat_act", nil) != l_act || !st.contains("layout_stat_text") {
      st["layout_stat_clicks"] = l_clicks
      st["layout_stat_act"] = l_act
      st["layout_stat_text"] = "Applies: " + to_str(st.get("layout_clicks")) + " | Last: " + to_str(st.get("layout_action"))
   }
   gui.text(to_str(st["layout_stat_text"]))
   if gui.collapsing_header("layout_source", "XML fragment", false) {
      gui.text("<" + (effective == 0 ? "row" : "column") + " id='layout_root' ...>")
      gui.text("  <component name='card'>")
      gui.text("    <column class='bg-surface-muted rounded-md'")
      gui.text("            w='grow'><slot/></column>")
      gui.text("  </component>")
      gui.text("  <use component='card' id='layout_form'>")
      gui.text("    <input id='layout_name' action='rename'")
      gui.text("           w='grow'>Name</input>")
      gui.text("  </use>")
      gui.text("</" + (effective == 0 ? "row" : "column") + ">")
   }
   gui.spacing(3.0)
   gui.text_colored("Responsive grid", "text_dim")
   st["grid_min"] = gui.slider_int("grid_min", "Minimum track (dp)", st.get("grid_min", 140), 80, 260)
   def gap = float(st.get("gap", 8)) * scale
   def columns = _grid_columns(width, int(st.get("grid_min")), gap, scale)
   def rows = (6 + (columns >= 3 ? 1 : 0) + columns - 1) / columns
   if int(st.get("grid_stat_cols", -1)) != columns || int(st.get("grid_stat_rows", -1)) != rows || !st.contains("grid_stat_text") {
      st["grid_stat_cols"] = columns
      st["grid_stat_rows"] = rows
      st["grid_stat_text"] = to_str(columns) + " columns | " + to_str(rows) + " rows" + (columns >= 3 ? " | Overview spans two tracks" : "")
   }
   gui.text(to_str(st["grid_stat_text"]))
   mut grid_key = to_str(st.get("grid_tree_key", ""))
   if grid_key.len == 0 || int(st.get("grid_k_cols", -1)) != columns || float(st.get("grid_k_gap", -1.0)) != gap || float(st.get("grid_k_scale", -1.0)) != scale {
      grid_key = to_str(columns) + "|" + to_str(gap) + "|" + to_str(scale)
      st["grid_tree"] = grid_tree(st, width, scale)
      st["grid_tree_key"] = grid_key
      st["grid_k_cols"] = columns
      st["grid_k_gap"] = gap
      st["grid_k_scale"] = scale
   }
   mut dict grid_cache = _cache_slot(st, "grid_render_cache")
   _render_tree_cached(grid_cache, grid_key, st.get("grid_tree"), width, float(rows) * 44.0 * scale + float(rows - 1) * gap)
}

fn elm_update(any raw, any message) any {
   def dict model = raw
   def kind = to_str(message.get("action", ""))
   def count = int(model.get("count", 0))
   def step = int(model.get("step", 1))
   if kind == "add" { return {"count": count + step, "step": step} }
   if kind == "subtract" { return {"count": count - step, "step": step} }
   if kind == "reset" { return {"count": 0, "step": step} }
   if kind == "step" { return {"count": count, "step": int(max(1, min(10, int(message.get("value", 1)))))} }
   model
}

fn elm_view(any raw) any {
   def dict model = raw
   def step = to_str(model.get("step", 1))
   def counter = flex.text("elm_count", "Count: " + to_str(model.get("count", 0)), {"font_size": 26, "h": 36})
   def buttons = flex.from_xml("<row w='grow' h='34' gap='6'><button id='elm_minus' action='subtract' w='grow' h='34'>- " + step +
      "</button><button id='elm_plus' action='add' w='grow' h='34'>+ " + step +
      "</button><button id='elm_reset' action='reset' w='grow' h='34'>Reset</button></row>")
   def spin = flex.from_xml("<spinbox id='elm_step' action='step' w='grow' h='44' min='1' max='10' step='1' decimals='0' value='" +
      step + "'>Step (drag or edit)</spinbox>")
   flex.styled_node("elm_root", "flex-col bg-surface rounded-lg gap-2 border", [counter, buttons, spin], {"w": "grow", "h": "grow", "pad": 12.0})
}

fn _scale_elm_view(dict tree, f64 scale) {
   for key in ["pad", "gap", "h", "radius", "font_size"] {
      def value = tree.get(key, nil)
      if is_int(value) || is_float(value) { tree[key] = float(value) * scale }
   }
   for child in tree.get("children", []) { _scale_elm_view(child, scale) }
}

fn _elm_line(str id, str value, str ink="text", int size=14, int height=20) dict {
   flex.text(id, value, {"font_size": size, "h": height, "w": "grow", "theme_ink": ink})
}

fn _elm_panel_hit(dict cache, str id, str content_key, f64 height) bool {
   def slot = _panel_slot(cache, id)
   def scale = gui.scale()
   def width = gui.remaining_w()
   def scaled_h = height * scale
   def theme_rev = gui.theme_revision()
   if slot.get("content_key", "") == content_key && float(slot.get("w", -1.0)) == width && float(slot.get("h", -1.0)) == scaled_h && float(slot.get("scale", -1.0)) == scale && int(slot.get("theme_rev", -1)) == theme_rev && slot.contains("commands") {
      gui.spacer_px(scaled_h)
      def rect = gui.last_item_rect()
      gui.draw_flex_commands(slot.get("commands", []), float(rect[0]), float(rect[1]), _EMPTY_VALUES)
      return true
   }
   false
}

fn _elm_panel_build(dict cache, str id, str content_key, f64 height, list children) {
   def slot = _panel_slot(cache, id)
   def scale = gui.scale()
   def width = gui.remaining_w()
   def scaled_h = height * scale
   def theme_rev = gui.theme_revision()
   def panel = flex.styled_node(id, "flex-col bg-surface-muted rounded-lg border", children,
      {"w": "grow", "h": "grow", "pad": 12.0, "gap": 4.0})
   _scale_elm_view(panel, scale)
   _theme_preview(panel)
   def result = flex.solve(panel, width, scaled_h, {"styled": gui.measure_flex_text})
   slot["commands"] = flex.render_commands(result)
   slot["content_key"] = content_key
   slot["w"] = width
   slot["h"] = scaled_h
   slot["scale"] = scale
   slot["theme_rev"] = theme_rev
   gui.spacer_px(scaled_h)
   def rect = gui.last_item_rect()
   gui.draw_flex_commands(slot.get("commands", []), float(rect[0]), float(rect[1]), _EMPTY_VALUES)
}

fn _elm_panel(str id, list children, f64 height, dict cache) {
   mut content_key = id + "|" + to_str(height)
   for child in children {
      content_key = content_key + "|" + to_str(child.get("text", "")) + "|" + to_str(child.get("h", "")) + "|" + to_str(child.get("theme_ink", ""))
   }
   def slot = _panel_slot(cache, id)
   def width = gui.remaining_w()
   def scaled_h = height * gui.scale()
   def full_key = content_key + "|" + to_str(width) + "|" + to_str(scaled_h) + "|" + to_str(gui.scale()) + "|" + to_str(gui.theme_revision())
   if to_str(slot.get("key", "")) != full_key || !slot.contains("commands") {
      def panel = flex.styled_node(id, "flex-col bg-surface-muted rounded-lg border", children,
         {"w": "grow", "h": "grow", "pad": 12.0, "gap": 4.0})
      _scale_elm_view(panel, gui.scale())
      _theme_preview(panel)
      def result = flex.solve(panel, width, scaled_h, {"styled": gui.measure_flex_text})
      slot["commands"] = flex.render_commands(result)
      slot["key"] = full_key
   }
   gui.spacer_px(scaled_h)
   def rect = gui.last_item_rect()
   gui.draw_flex_commands(slot.get("commands", []), float(rect[0]), float(rect[1]), _EMPTY_VALUES)
}

fn _elm_heading(str title, str function) {
   gui.text_colored(title, "accent")
   gui.text_colored(function, "text_dim")
   gui.spacer_px(4.0 * gui.scale())
}

fn _elm_model_card(dict snapshot, dict cache) {
   _elm_heading("Model", "elm.model(app)")
   def model = snapshot.get("model")
   def key = "elm_model_card|164.0|" + to_str(model.get("count")) + "|" + to_str(model.get("step")) + "|" + to_str(snapshot.get("revision"))
   if _elm_panel_hit(cache, "elm_model_card", key, 164.0) { return }
   _elm_panel_build(cache, "elm_model_card", key, 164.0, [
         _elm_line("model_open", "{", "text_dim"),
         _elm_line("model_count", "  count: " + to_str(model.get("count")) + ",", "text", 18, 24),
         _elm_line("model_step", "  step: " + to_str(model.get("step")), "text", 18, 24),
         _elm_line("model_close", "}", "text_dim"),
         _elm_line("model_revision", "Revision " + to_str(snapshot.get("revision")), "accent")
      ])
}

fn _elm_view_card(dict snapshot, dict cache, str view_key) list {
   _elm_heading("View", "elm_view(model)")
   def view = snapshot.get("view")
   _render_tree_cached(_panel_slot(cache, "elm_view_card"), view_key, view, gui.remaining_w(), 164.0 * gui.scale())
}

fn _elm_message_card(dict snapshot, dict cache) {
   _elm_heading("Msg", "Action from the View")
   def message = snapshot.get("last_message", nil)
   def key = is_dict(message) ?
   "elm_msg_card|196.0|" + to_str(message.get("action")) + "|" + to_str(message.get("id")) + "|" + to_str(message.contains("value")) + "|" + to_str(message.get("value")) + "|" + to_str(snapshot.get("revision")) :
   "elm_msg_card|196.0|none"
   if _elm_panel_hit(cache, "elm_msg_card", key, 196.0) { return }
   mut lines = []
   if is_dict(message) {
      lines = lines.append(_elm_line("msg_open", "{", "text_dim"))
      lines = lines.append(_elm_line("msg_action", "  action: " + to_str(message.get("action")), "accent", 16, 24))
      lines = lines.append(_elm_line("msg_id", "  id: " + to_str(message.get("id"))))
      if message.contains("value") { lines = lines.append(_elm_line("msg_value", "  value: " + to_str(message.get("value")))) }
      lines = lines.append(_elm_line("msg_close", "}", "text_dim"))
      lines = lines.append(_elm_line("msg_revision", "Revision " + to_str(snapshot.get("revision")), "text_dim"))
   } else {
      lines = [
         _elm_line("msg_none", "No message yet", "text", 18, 26),
         _elm_line("msg_hint", "Try a View control.", "text_dim"),
         _elm_line("msg_cases", "add / subtract / reset"),
         _elm_line("msg_step_case", "step(value)")
      ]
   }
   _elm_panel_build(cache, "elm_msg_card", key, 196.0, lines)
}

fn _elm_update_card(dict snapshot, any previous, dict cache) {
   _elm_heading("Update", "elm_update(model, msg)")
   def message = snapshot.get("last_message", nil)
   def kind = is_dict(message) ? to_str(message.get("action")) : ""
   def model = snapshot.get("model")
   def key = "elm_update_card|196.0|" + kind + "|" + to_str(model.get("count")) + "|" + to_str(model.get("step")) + "|" +
   (is_dict(previous) ? to_str(previous.get("count")) + "|" + to_str(previous.get("step")) : "none")
   if _elm_panel_hit(cache, "elm_update_card", key, 196.0) { return }
   mut lines = [
      _elm_line("rule_add", "add:      count + step", kind == "add" ? "accent" : "text"),
      _elm_line("rule_sub", "subtract: count - step", kind == "subtract" ? "accent" : "text"),
      _elm_line("rule_step", "step:     clamp to 1..10", kind == "step" ? "accent" : "text"),
      _elm_line("rule_reset", "reset:    count = 0", kind == "reset" ? "accent" : "text")
   ]
   if is_dict(previous) {
      lines = lines.append(_elm_line("update_count", "count: " + to_str(previous.get("count")) + " -> " + to_str(model.get("count")), "ok", 16, 22))
      lines = lines.append(_elm_line("update_step", "step:  " + to_str(previous.get("step")) + " -> " + to_str(model.get("step")), "ok", 16, 22))
   } else {
      lines = lines.append(_elm_line("update_wait", "Waiting for a message", "text_dim"))
      lines = lines.append(_elm_line("update_next", "Returns the next model.", "text_dim"))
   }
   _elm_panel_build(cache, "elm_update_card", key, 196.0, lines)
}

fn _draw_elm(dict st) {
   def app = st.get("elm")
   def z = gui.scale()
   def model = elm.model(app)
   ;; Snapshot the view only when its model or scale changed. The static XML
   ;; parse was a large per-frame cost for an unchanged counter page.
   def view_key = to_str(model.get("count", 0)) + "|" + to_str(model.get("step", 1)) + "|" + to_str(z)
   if to_str(st.get("elm_view_key", "")) != view_key {
      def view = elm_view(model)
      _scale_elm_view(view, z)
      st["elm_view_tree"] = view
      st["elm_view_key"] = view_key
   }
   def snapshot = {"model": model, "view": st.get("elm_view_tree"), "revision": elm.revision(app), "last_message": app.get("last_message", nil)}
   def wide = gui.remaining_w() >= 660.0 * z
   ;; Use the same immutable snapshot for all four cards. On a narrow window
   ;; the live controls lead, so they remain reachable without scrolling.
   mut dict elm_cache = _cache_slot(st, "elm_render_cache")
   mut actions = []
   if wide {
      gui.begin_columns([1.0, 1.45], 12.0 * z)
      _elm_model_card(snapshot, elm_cache)
      gui.next_column()
      actions = _elm_view_card(snapshot, elm_cache, view_key)
      gui.end_columns()
   } else {
      actions = _elm_view_card(snapshot, elm_cache, view_key)
      gui.spacer_px(10.0 * z)
      _elm_model_card(snapshot, elm_cache)
   }
   gui.spacer_px(12.0 * z)
   if wide { gui.begin_columns([1.0, 1.45], 12.0 * z) }
   _elm_message_card(snapshot, elm_cache)
   if wide { gui.next_column() }
   else { gui.spacer_px(10.0 * z) }
   _elm_update_card(snapshot, st.get("elm_before", nil), elm_cache)
   if wide { gui.end_columns() }
   gui.spacer_px(6.0 * z)
   gui.text_colored("Update returns the next Model.", "text_dim")
   gui.text_colored("View reads it on the next frame.", "text_dim")
   ;; Actual widget messages travel through the Elm dispatcher. Keep the
   ;; pre-dispatch model so the trace shows the transition that really ran.
   for action in actions {
      st["elm_before"] = elm.model(app)
      elm.dispatch(app, action, elm_update)
   }
}

fn palette(dict st) dict {
   def bg = st.get("background")
   def surface = st.get("surface")
   def accent = st.get("accent")
   if _palette_cache_valid && is_list(bg) && is_list(surface) && is_list(accent) &&
   bg == _palette_cache_bg && surface == _palette_cache_surface && accent == _palette_cache_accent {
      return _palette_cache_palette
   }
   def result = gui.generate_palette(bg, surface, accent)
   if is_dict(result) && is_list(bg) && is_list(surface) && is_list(accent) {
      _palette_cache_bg = clone(bg)
      _palette_cache_surface = clone(surface)
      _palette_cache_accent = clone(accent)
      _palette_cache_palette = result
      _palette_cache_valid = true
      _style_cache_colors = 0
      _style_cache_style = 0
   }
   result
}

fn scoped_style(dict colors) dict {
   if is_dict(colors) && is_dict(_style_cache_style) && colors == _style_cache_colors {
      return _style_cache_style
   }
   def style = {"active": {"background": colors.get("surface_strong"), "border": colors.get("border"), "text": colors.get("text"), "fill": colors.get("accent"), "knob": colors.get("text")},
      "hovered": {"background": colors.get("surface_hover"), "border": colors.get("accent"), "text": colors.get("text"), "fill": colors.get("accent_hover"), "knob": colors.get("text")},
      "pressed": {"background": colors.get("surface_active"), "border": colors.get("accent"), "text": colors.get("text"), "fill": colors.get("accent_pressed"), "knob": colors.get("text")},
      "disabled": {"background": colors.get("surface_weak"), "border": colors.get("border"), "text": colors.get("text_faint"), "fill": colors.get("text_faint"), "knob": colors.get("text_dim")}}
   if is_dict(colors) {
      _style_cache_colors = colors
      _style_cache_style = style
   }
   style
}

fn _palette_swatches(dict colors) {
   def z = gui.scale()
   def keys = ["window", "surface", "surface_hover", "surface_active", "accent", "accent_hover", "accent_pressed", "text", "text_dim", "text_faint", "border", "ok", "warn", "danger"]
   def columns = int(max(1, min(4, int(gui.remaining_w() / (190.0 * z)))))
   def gap = 8.0 * z
   def h = max(28.0 * z, gui.text_line_height() + 8.0 * z)
   mut int i = 0
   while i < keys.len {
      gui.spacer_px(h)
      def row = gui.last_item_rect()
      def w = (float(row[2]) - float(columns - 1) * gap) / float(columns)
      for j in range(0, columns) {
         if i + j >= keys.len { break }
         def key = keys[i + j]
         def x = float(row[0]) + float(j) * (w + gap)
         def y = float(row[1])
         def swatch = min(36.0 * z, w * 0.24)
         gui.paint_rect(x, y + 3.0 * z, swatch, h - 6.0 * z, gui.theme_color("border"))
         gui.paint_rect(x + 1.0, y + 3.0 * z + 1.0, max(1.0, swatch - 2.0), h - 6.0 * z - 2.0, colors.get(key))
         gui.paint_text(x + swatch + 8.0 * z, y + (h - gui.text_line_height()) * 0.5, key)
      }
      i += columns
   }
}

fn _draw_style(dict st) {
   def z = gui.scale()
   gui.text_colored("Palette inputs", "text_dim")
   if gui.remaining_w() >= 540.0 * z { gui.layout_row([0.0, 0.0, 0.0], 8.0 * z) }
   st["background"] = gui.color_edit4("style_bg", "Background", st.get("background"))
   st["surface"] = gui.color_edit4("style_surface", "Surface", st.get("surface"))
   st["accent"] = gui.color_edit4("style_accent", "Accent", st.get("accent"))
   if gui.remaining_w() >= 240.0 * z { gui.layout_row([112.0 * z, 112.0 * z], 8.0 * z) }
   if gui.small_button("style_dark", "Dark preset") {
      st["background"] = [0.07, 0.08, 0.12, 1.0] st["surface"] = [0.15, 0.17, 0.23, 1.0] st["accent"] = [0.35, 0.55, 0.95, 1.0]
   }
   if gui.small_button("style_light", "Light preset") {
      st["background"] = [0.94, 0.95, 0.98, 1.0] st["surface"] = [0.86, 0.89, 0.94, 1.0] st["accent"] = [0.23, 0.32, 0.72, 1.0]
   }
   def colors = palette(st)
   def style = scoped_style(colors)
   gui.spacing(3.0)
   gui.text_colored("Scoped preview", "text_dim")
   st["style_disabled"] = gui.checkbox("style_disabled", "Disable preview controls", st.get("style_disabled", false))
   ;; Choice and slider captions are drawn outside their fields. Give them
   ;; the same local surface as the styled widgets, even in the opposite
   ;; global light/dark theme.
   def pad = min(10.0 * z, gui.remaining_w() * 0.04)
   gui.spacer_px(2.0 * pad)
   def preview = gui.last_item_rect()
   def button_h = max(gui._item_h(), 26.0 * z)
   def choice_h = max(gui._small_item_h(), 22.0 * z)
   def slider_h = gui._label_h() + 18.0 * z
   def preview_h = 4.0 * pad + button_h + choice_h + slider_h + 3.0 * gui.layout_gap()
   def x, y, w = float(preview[0]), float(preview[1]), float(preview[2])
   gui.paint_rect(x, y, w, preview_h, colors.get("window"))
   gui.paint_rect(x + pad, y + pad, w - 2.0 * pad, preview_h - 2.0 * pad, colors.get("surface"))
   gui.indent(2.0 * pad)
   def inner_w = max(1.0, gui.remaining_w() - 2.0 * pad)
   if st.get("style_disabled", false) { gui.begin_disabled() }
   if gui.button("style_button", "Scoped button", min(inner_w, 160.0 * z), button_h, style) { st["style_clicks"] = int(st.get("style_clicks", 0)) + 1 }
   gui.layout_row([inner_w])
   st["style_checked"] = gui.checkbox("style_check", "Scoped checkbox", st.get("style_checked", true), style)
   st["style_value"] = gui.slider_float("style_slider", "Scoped slider", float(st.get("style_value", 0.6)), 0.0, 1.0, inner_w, style)
   if st.get("style_disabled", false) { gui.end_disabled() }
   gui.unindent()
   gui.spacer_px(2.0 * pad)
   gui.text("Button activations: " + to_str(st.get("style_clicks")))
   gui.spacing(3.0)
   gui.text_colored("Generated palette", "text_dim")
   _palette_swatches(colors)
}

fn _draw_icons(dict st) {
   def scale = gui.scale()
   if gui.remaining_w() >= 420.0 * scale { gui.layout_row([0.0, 148.0 * scale], 8.0 * scale) }
   def query = gui.input_text("icons_query", "Filter", st.get("icon_query", ""), "Icon name")
   if query != st.get("icon_query", "") {
      st["icon_query"] = query
      st["icon_matches"] = icon_matches(st.get("icon_names"), query)
      st["icon_page"] = 0
      if !st.get("icon_matches").contains(st.get("icon_selected", "")) { st["icon_selected"] = "" }
   }
   st["icon_size"] = gui.combo_box("icons_size", "Raster size (px)", _ICON_SIZE_LABELS, int(st.get("icon_size", 1)))
   def pixels = int(_ICON_SIZES[int(st.get("icon_size"))])
   def any matches_raw = st.get("icon_matches", nil)
   def matches = is_list(matches_raw) ? matches_raw : []
   def columns = int(max(1, min(6, int(gui.remaining_w() / (180.0 * scale)))))
   def int capacity = columns * 4
   def int old_capacity = int(st.get("icon_capacity", 0))
   if old_capacity > 0 && old_capacity != capacity {
      ;; Keep the old first visible name on screen after reflow.
      st["icon_page"] = int(st.get("icon_page", 0)) * old_capacity / capacity
   }
   st["icon_capacity"] = capacity
   def pages = int(max(1, (matches.len + capacity - 1) / capacity))
   mut cur_page = int(max(0, min(pages - 1, int(st.get("icon_page", 0)))))
   st["icon_page"] = cur_page
   if gui.remaining_w() >= 188.0 * scale { gui.layout_row([92.0 * scale, 80.0 * scale], 8.0 * scale) }
   gui.begin_disabled(cur_page <= 0)
   if gui.small_button("icons_prev", "Previous") { cur_page = int(max(0, cur_page - 1)) st["icon_page"] = cur_page }
   gui.end_disabled()
   gui.begin_disabled(cur_page >= pages - 1)
   if gui.small_button("icons_next", "Next") { cur_page = int(min(pages - 1, cur_page + 1)) st["icon_page"] = cur_page }
   gui.end_disabled()
   def warm_same = st.get("icon_warm_query", nil) == query && int(st.get("icon_warm_page", -1)) == cur_page && int(st.get("icon_warm_pixels", -1)) == pixels && int(st.get("icon_warm_capacity", -1)) == capacity && st.get("icon_warm_key", nil) != nil
   if !warm_same {
      def start = cur_page * capacity
      def finish = int(min(matches.len, start + capacity))
      st["icon_page_label"] = matches.len == 0 ? "0 matching SVGs" :
      to_str(start + 1) + "-" + to_str(finish) + " of " + to_str(matches.len) + " SVGs | Page " + to_str(cur_page + 1) + "/" + to_str(pages)
      def warm_key = query + "|" + to_str(cur_page) + "|" + to_str(pixels) + "|" + to_str(capacity)
      def built_visible = icon_page(matches, cur_page, capacity)
      st["icon_visible_cache"] = built_visible
      def warmed = icons.warm_sprites(built_visible, pixels)
      st["icon_warmed"] = warmed
      st["icon_warmed_label"] = "New sprites packed: " + to_str(warmed)
      mut dict sprites = dict(24)
      mut entries = []
      for raw in built_visible {
         def name = to_str(raw)
         def sprite = icons.icon_sprite(name, pixels)
         sprites[name] = sprite
         entries = __append(entries, [name, "icon_" + name, sprite])
      }
      st["icon_sprites"] = sprites
      st["icon_entries_cache"] = entries
      st["icon_warm_key"] = warm_key
      st["icon_warm_query"] = query
      st["icon_warm_page"] = cur_page
      st["icon_warm_pixels"] = pixels
      st["icon_warm_capacity"] = capacity
   }
   gui.text_colored(to_str(st.get("icon_page_label", "0 matching SVGs")), "text_dim")
   def any entries_raw = st.get("icon_entries_cache", nil)
   def entries = is_list(entries_raw) ? entries_raw : []
   def visible_len = entries.len
   def edge = float(pixels)
   def cell_gap = 4.0 * scale
   def cell_w = (gui.remaining_w() - float(columns - 1) * cell_gap) / float(columns)
   def row_same = int(st.get("icon_row_cols", -1)) == columns && float(st.get("icon_row_cell_w", -1.0)) == cell_w && int(st.get("icon_row_len", -1)) == visible_len && st.get("icon_row_key", nil) != nil
   if !row_same {
      def row_key = to_str(columns) + "|" + to_str(cell_w) + "|" + to_str(visible_len)
      mut widths = []
      mut j = 0
      while j < columns { widths = __append(widths, cell_w) j += 1 }
      mut last_widths = []
      j = 0
      while j < visible_len % columns { last_widths = __append(last_widths, cell_w) j += 1 }
      st["icon_widths_full"] = widths
      st["icon_widths_last"] = last_widths
      st["icon_row_key"] = row_key
      st["icon_row_cols"] = columns
      st["icon_row_cell_w"] = cell_w
      st["icon_row_len"] = visible_len
   }
   def any widths_full_raw = st.get("icon_widths_full", nil)
   def widths_full = is_list(widths_full_raw) ? widths_full_raw : []
   def any widths_last_raw = st.get("icon_widths_last", nil)
   def widths_last = is_list(widths_last_raw) ? widths_last_raw : []
   def btn_h = 36.0 * scale
   mut selected_name = to_str(st.get("icon_selected", ""))
   mut int i = 0
   for entry in entries {
      if i % columns == 0 {
         gui.layout_row(i + columns <= visible_len ? widths_full : widths_last, cell_gap)
      }
      def name = entry[0]
      if gui.icon_button(entry[1], entry[2], name, 0.0, btn_h, selected_name == name) {
         st["icon_selected"] = name
         selected_name = name
      }
      if gui.item_hovered() { gui.tooltip(name + ".svg") }
      i += 1
   }
   if visible_len == 0 { gui.text("No matching icons. Try another name.") }
   def selected = selected_name
   if selected.len > 0 {
      gui.spacing(3.0)
      gui.text_colored("Selected sprite", "text_dim")
      if st.get("icon_preview_selected", nil) != selected || int(st.get("icon_preview_pixels", -1)) != pixels || st.get("icon_preview_key", nil) == nil {
         st["icon_preview_sprite"] = icons.icon_sprite(selected, pixels)
         st["icon_preview_selected"] = selected
         st["icon_preview_pixels"] = pixels
         st["icon_preview_key"] = selected + "|" + to_str(pixels)
         st["icon_preview_label"] = selected + ".svg | " + to_str(pixels) + " x " + to_str(pixels) + " px"
      }
      gui.text(to_str(st.get("icon_preview_label", "")))
      def sprite = st.get("icon_preview_sprite")
      if is_dict(sprite) {
         def tint = sprite.get("tintable", false) || sprite.get("shaded", false) ? gui.theme_color(to_str(sprite.get("ink", "text_dim"))) : _WHITE_TINT
         if int(sprite.get("tex", -1)) >= 0 { gui.image("icon_preview", sprite, edge, edge, tint) }
         else { gui.text_colored("Texture preview unavailable on this backend.", "text_dim") }
      }
   } elif visible_len > 0 { gui.text_colored("Select an icon to preview its raster.", "text_dim") }
   gui.text_colored(to_str(st.get("icon_warmed_label", "New sprites packed: 0")), "text_dim")
}

fn draw(dict st, str page) {
   gui.push_id("gallery_layouts")
   match page {
      "layout" -> { _draw_layout(st) }
      "elm" -> { _draw_elm(st) }
      "style" -> { _draw_style(st) }
      "icons" -> { _draw_icons(st) }
      _ -> {}
   }
   gui.pop_id()
}
