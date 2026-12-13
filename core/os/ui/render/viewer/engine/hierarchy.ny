;; Keywords: engine hierarchy selection tags assets os ui render viewer scene
;; Hierarchy tree helpers for scene nodes, materials, asset tags, and selection state.
;; References:
;; - core.os.ui.assets.catalog
;; - core.os.ui.render.viewer.icons
module core.os.ui.render.viewer.engine.hierarchy(
   filtered_nodes, active_gltf, gltf_list, draw_body, selected_node, selected_part, selected_material, reset_selection
)

use core
use core.str as str
use core.math (clamp, max, min)
use core.os.ui.assets.catalog as asset_catalog
use core.os.ui.render.dump as ui_profile
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render.viewer.icons as icons

mut _selected_node = -1
mut _selected_part = -1
mut _selected_material = -1

fn selected_node() int {
   "Returns the currently selected hierarchy node index."
   _selected_node
}

fn selected_part() int {
   "Returns the currently selected draw part index."
   _selected_part
}

fn selected_material() int {
   "Returns the material index for the selected draw part."
   _selected_material
}

fn reset_selection() int {
   "Clears the selected hierarchy node."
   _selected_node = -1
   _selected_part = -1
   _selected_material = -1
   _selected_node
}

fn active_gltf(scene) {
   "Returns the active glTF dictionary from a loaded scene object."
   if !is_dict(scene) { return 0 }
   def gltf_data = scene.get("gltf_data", 0)
   is_dict(gltf_data) ? gltf_data.get("gltf", 0) : 0
}

fn gltf_list(g, key) {
   "Returns a glTF list field or an empty list."
   if is_dict(g) {
      def value = g.get(key, [])
      if is_list(value) { return value }
   }
   []
}

fn _summary(nodes, parts, meshes, materials, animations) int {
   def node_count = is_list(nodes) ? nodes.len : 0
   def part_count = is_list(parts) ? parts.len : 0
   gui.text_colored("Hierarchy", [0.78, 0.86, 0.88, 1.0])
   gui.text(
      to_str(node_count) + " nodes   "
      + to_str(part_count) + " parts   "
      + to_str(meshes.len) + " meshes   "
      + to_str(materials.len) + " materials   "
      + to_str(animations.len) + " anim"
   )
   part_count
}

fn _icon_missing(any icon) bool {
   if is_dict(icon) { return int(icon.get("tex", -1)) < 0 }
   int(icon) < 0
}

fn _node_icon(node, parity_lock, camera_icon, model_icon, node_icon) any {
   if parity_lock { return -1 }
   if !ui_profile.env_toggle_cached("NY_UI_SVG_HIERARCHY_ICONS", true) { return -1 }
   if node.contains("camera") { return _icon_missing(camera_icon) ? icons.icon_sprite("asset_camera") : camera_icon }
   if node.contains("skin") { return icons.icon_sprite("asset_animation") }
   if node.get("extensions", {}).contains("KHR_lights_punctual") { return icons.icon_sprite("asset_light") }
   mut mesh_icon = model_icon
   mut fallback_icon = node_icon
   if _icon_missing(mesh_icon) { mesh_icon = icons.icon_sprite("asset_model") }
   if _icon_missing(fallback_icon) { fallback_icon = icons.icon_sprite("node") }
   node.contains("mesh") ? mesh_icon : fallback_icon
}

fn filtered_nodes(list nodes, list roots, str search) list {
   "Flatten the reachable hierarchy in authored order. Repeated links and cycles are visited once."
   def query = str.lower(str.strip(search))
   mut stack = []
   mut seen = dict(nodes.len)
   mut rows = []
   mut i = roots.len
   while i > 0 { i -= 1 stack = stack.append([roots.get(i), 0]) }
   mut top = stack.len
   while top > 0 {
      top -= 1
      def item = stack.get(top)
      def idx = int(item.get(0))
      if idx < 0 || idx >= nodes.len || bool(seen.get(idx,false)) { continue }
      seen[idx] = true
      def node = nodes.get(idx)
      if !is_dict(node) { continue }
      def label = asset_catalog.hierarchy_node_label(node, idx)
      if query.len == 0 || str.find(str.lower(label), query) >= 0 || query == to_str(idx) { rows = rows.append(item) }
      def children = node.get("children", [])
      if !is_list(children) { continue }
      i = children.len
      while i > 0 {
         i -= 1
         def child = [children.get(i), int(item.get(1)) + 1]
         if top == stack.len { stack = stack.append(child) } else { stack[top] = child }
         top += 1
      }
   }
   rows
}

fn _virtual_row_range(total_rows, row_step, overscan=3) {
   asset_catalog.virtual_row_range(total_rows,
      row_step,
      gui.scroll_area_visible_h(),
      gui.scroll_area_scroll_y(),
      overscan)
}

fn _draw_parts(idp, parts, win_w, list_h, max_rows, parity_lock, model_icon) int {
   gui.text_colored("Draw Parts", [0.78, 0.86, 0.88, 1.0])
   if !is_list(parts) || parts.len == 0 {
      gui.text_colored("No draw parts available.", gui.theme_color("text_dim"))
      return 0
   }
   def row_h = 32.0
   def row_step = row_h + gui.layout_gap()
   def total_rows = min(parts.len, int(max_rows))
   gui.begin_scroll_area(idp + "_hierarchy_parts", 0.0, list_h)
   def range = _virtual_row_range(total_rows, row_step, 1)
   def first_row = int(range[0])
   def last_row = int(range[1])
   if first_row > 0 { gui.spacer_px(float(first_row) * row_step) }
   mut pi = first_row
   ;; Zero selects the scroll body width, including its scrollbar inset.
   def row_w = 0.0
   def icon = (parity_lock || !ui_profile.env_toggle_cached("NY_UI_SVG_HIERARCHY_ICONS", true)) ? -1 : (_icon_missing(model_icon) ? icons.icon_sprite("asset_model") : model_icon)
   while pi < last_row {
      def part = parts[pi]
      def node_idx = is_dict(part) ? int(part.get("node_idx", -1)) : -1
      def mat_idx = is_dict(part) ? int(part.get("mat_idx", -1)) : -1
      if gui.selectable(idp + "_part_" + to_str(pi), "Part " + to_str(pi), _selected_part == pi, row_w, row_h,
         "node " + to_str(node_idx) + "  mat " + to_str(mat_idx), icon){
         _selected_part = pi
         _selected_node = node_idx
         _selected_material = mat_idx
      }
      pi += 1
   }
   if last_row < total_rows { gui.spacer_px(float(total_rows - last_row) * row_step) }
   if parts.len > max_rows {
      gui.text_colored("Part list truncated to " + to_str(int(max_rows)) + " rows.", gui.theme_color("text_dim"))
   }
   gui.end_scroll_area()
   total_rows
}

fn _parts_h(win_h, compact) f64 {
   clamp(float(win_h) - (compact ? 92.0 : 148.0), 190.0, compact ? 900.0 : 620.0)
}

fn _roots(g, nodes, int active=-1) {
   mut roots = []
   def scenes = gltf_list(g, "scenes")
   def scene_idx = active >= 0 ? active : is_dict(g) ? int(g.get("scene", 0)) : 0
   if scene_idx >= 0 && scene_idx < scenes.len {
      def scene_obj = scenes.get(scene_idx, 0)
      if is_dict(scene_obj) { roots = scene_obj.get("nodes", []) }
   }
   if !is_list(roots) || roots.len == 0 {
      mut ni = 0
      while ni < nodes.len {
         roots = roots.append(ni)
         ni += 1
      }
   }
   roots
}

fn _tree_h(win_h, compact, part_count, node_count=0) f64 {
   if part_count > 0 {
      def content_h = 62.0 + float(min(max(int(node_count), 1), compact ? 8 : 10)) * 38.0
      return clamp(min(float(win_h) * (compact ? 0.36 : 0.40), content_h), 112.0, compact ? 340.0 : 420.0)
   }
   clamp(float(win_h) - (compact ? 110.0 : 168.0), 210.0, compact ? 900.0 : 650.0)
}

fn _draw_tree(idp, scene, nodes, roots, tree_h, parity_lock, camera_icon, model_icon, node_icon) int {
   def old = to_str(scene.get("node_query", ""))
   def text = gui.input_text(idp + "_node_search", "Find", old, "Node name or index")
   if old != text || !scene.contains("node_rows") {
      scene["node_query"] = text
      scene["node_rows"] = filtered_nodes(nodes, roots, text)
   }
   def rows = scene.get("node_rows")
   gui.begin_scroll_area(idp + "_hierarchy_tree", 0.0, tree_h)
   def step = 34.0 + gui.layout_gap()
   def range = _virtual_row_range(rows.len, step, 2)
   mut i = int(range.get(0))
   def end = int(range.get(1))
   if i > 0 { gui.spacer_px(float(i) * step) }
   while i < end {
      def row = rows.get(i)
      def idx = int(row.get(0))
      def node = nodes.get(idx)
      def label = asset_catalog.indent_prefix(min(12, int(row.get(1)))) + asset_catalog.hierarchy_node_label(node, idx)
      if gui.selectable(idp + "_node_" + to_str(idx), label, _selected_node == idx, 0.0, 34.0,
         asset_catalog.hierarchy_node_detail(node), _node_icon(node, parity_lock, camera_icon, model_icon, node_icon)) {
         _selected_node = idx
         _selected_part = -1
         _selected_material = -1
         mut j = 0
         def parts = scene.get("parts", [])
         while j < parts.len {
            if int(parts.get(j, {}).get("node_idx", -1)) == idx {
               _selected_part = j
               _selected_material = int(parts.get(j).get("mat_idx", -1))
               break
            }
            j += 1
         }
      }
      i += 1
   }
   if end < rows.len { gui.spacer_px(float(rows.len - end) * step) }
   gui.end_scroll_area()
   rows.len
}

fn draw_body(idp, scene, win_w, win_h, compact=false, parity_lock=false, camera_icon=-1, model_icon=-1, node_icon=-1) int {
   "Draws the scene hierarchy and draw-part browser body."
   if !is_dict(scene) {
      gui.text_colored("No loaded scene.", gui.theme_color("text_dim"))
      gui.text("Load a model from Catalog to populate the hierarchy.")
      return 0
   }
   def g = active_gltf(scene)
   def nodes = gltf_list(g, "nodes")
   def meshes = gltf_list(g, "meshes")
   def materials = gltf_list(g, "materials")
   def animations = gltf_list(g, "animations")
   def parts = scene.get("parts", [])
   def part_count = _summary(nodes, parts, meshes, materials, animations)
   if nodes.len == 0 {
      gui.text_colored("Scene has no glTF node list; showing draw parts instead.", gui.theme_color("text_dim"))
      return _draw_parts(idp, parts, win_w, _parts_h(win_h, compact), parts.len, parity_lock, model_icon)
   }
   def roots = _roots(g, nodes, int(scene.get("gltf_data", {}).get("scene_index", -1)))
   def tree_h = _tree_h(win_h, compact, part_count, nodes.len)
   def rows = _draw_tree(idp, scene, nodes, roots, tree_h, parity_lock, camera_icon, model_icon, node_icon)
   if part_count > 0 {
      def part_content_h = 54.0 + float(min(max(parts.len, 1), compact ? 8 : 10)) * 36.0
      def parts_h = clamp(min(float(win_h) - tree_h - (compact ? 148.0 : 190.0), part_content_h), 104.0, compact ? 520.0 : 620.0)
      def _parts_rows = _draw_parts(idp, parts, win_w, parts_h, parts.len, parity_lock, model_icon)
   }
   rows
}

#main {
   def g = {"scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"name": "root", "children": [1]}, {"mesh": 0}], "meshes": [0]}
   def scene = {"gltf_data": {"gltf": g}, "parts": [{"node_idx": 1, "mat_idx": 0}]}
   assert(gltf_list(active_gltf(scene), "nodes").len == 2, "hierarchy gltf list")
   assert(_roots(g, gltf_list(g, "nodes")).get(0, -1) == 0, "hierarchy roots")
   assert(selected_node() == -1 && selected_part() == -1 && selected_material() == -1 && reset_selection() == -1, "hierarchy selection")
   print("✓ core.os.ui.render.viewer.engine.hierarchy self-test passed")
}
