;; Keywords: engine hierarchy selection tags assets os ui render viewer scene
;; Hierarchy tree helpers for scene nodes, materials, asset tags, and selection state.
;; References:
;; - core.os.render.viewer.graphics.assets.catalog
;; - core.os.render.viewer.interface.toolkit.icons
module core.os.render.viewer.engine.ui.hierarchy(
   filtered_nodes, active_gltf, gltf_list, draw_body, draw_outliner, selected_node, selected_part, selected_parts, selected_material, reset_selection,
   take_camera_request, take_action, select_viewport_part, selection_clear, selected_kind, visibility_eye_button
)

use core
use core.str as str
use core.math (clamp, max, min)
use core.os.render.viewer.graphics.assets.catalog as asset_catalog
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.engine.editor.inspect.visibility as visibility
use core.os.render.window.consts as key

;; Draw order can change during an upload. Track source identities as well
;; as indices. The active part is always the last surviving selection.
mut list _picked=[]
mut list _identities=[]

fn selected_parts() list { _picked }
mut _selected_node = -1
mut _selected_part = -1
mut _selected_material = -1
mut any _selected_part_ref = 0
mut str _selected_row_kind = ""
mut any _selection_scene = 0
mut any _selection_doc = 0
mut int _selection_scene_index = -1
mut any _outliner_cache = 0
mut str _outliner_icon_trace = ""
mut int _camera_request = -1
mut str _pending_action = ""
mut bool _reveal_pending = false
mut dict _row_context = {}
def dict _OUTLINER_ACTIVE_EXTRA = {"active": true}
def dict _OUTLINER_IDLE_EXTRA = {"active": false}
def dict _OUTLINER_EYE_EXTRA = {"description": ""}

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

fn selected_kind() str {
   "Returns the exact row selection kind; a node's material proxy is not a part selection."
   _selected_row_kind
}

fn take_camera_request() int {
   "Consumes the requested authored camera node index, or -1."
   def node = _camera_request
   _camera_request = -1
   node
}

fn take_action() str {
   "Consumes a scene, selection, camera-view or inspection action, or an empty string."
   def action = _pending_action
   _pending_action = ""
   action
}

fn _clear_requests() {
   _camera_request = -1
   _pending_action = ""
   _reveal_pending = false
   _row_context = {}
}

fn _clear_selection() int {
   _picked=[]
   _identities=[]
   _selected_node = -1
   _selected_part = -1
   _selected_material = -1
   _selected_part_ref = 0
   _selected_row_kind = ""
   _selected_node
}

fn reset_selection() int {
   "Clears selection and releases the previous scene's outliner cache."
   _selection_scene, _selection_doc, _selection_scene_index = 0, 0, -1
   _outliner_cache = 0
   _clear_requests()
   _clear_selection()
}

fn _scene_index(any scene) int {
   if !is_dict(scene) { return -1 }
   def any doc = scene.get("gltf_data", 0)
   if !is_dict(doc) { return -1 }
   int(doc.get("scene_index", doc.get("gltf", {}).get("scene", 0)))
}

fn _part_material(any part) int {
   if !is_dict(part) { return -1 }
   int(part.get("mat_idx", part.get("material_idx", -1)))
}

fn _part_identity(any part) any {
   is_dict(part) ? part.get("editor_part_source",to_int(part)) : 0
}

fn _modified() bool { (gui.input_mods() & (key.MOD_CONTROL|key.MOD_SHIFT))!=0 }

fn _select_part(any parts, int idx,bool toggle=false) int {
   def any part = is_list(parts) && idx >= 0 && idx < parts.len ? parts.get(idx, 0) : 0
   if !is_dict(part) { return _clear_selection() }
   mut list ids=[],refs=[]
   def bool remove=toggle && _picked.contains(idx)
   if toggle {
      for n in range(_picked.len) {
         if _picked[n]!=idx {
            ids=ids.append(_picked[n])
            refs=refs.append(_identities[n])
         }
      }
   }
   if !remove {
      ids=ids.append(idx)
      refs=refs.append(_part_identity(part))
   }
   if ids.len==0 { return _clear_selection() }
   _picked=ids
   _identities=refs
   _selected_part=int(ids[ids.len-1])
   _selected_part_ref=refs[refs.len-1]
   def active=parts[_selected_part]
   _selected_row_kind = "part"
   _selected_node = int(active.get("node_idx", -1))
   _selected_material = _part_material(active)
   _selected_part
}

fn _select_node(any parts, int idx,bool toggle=false) int {
   if toggle && is_list(parts) {
      for i in range(parts.len) {
         if is_dict(parts[i]) && int(parts[i].get("node_idx",-1))==idx {
            return _select_part(parts,i,true)
         }
      }
   }
   _clear_selection()
   _selected_node = idx
   if is_list(parts) {
      mut i = 0
      while i < parts.len {
         def any part = parts.get(i, 0)
         if is_dict(part) && int(part.get("node_idx", -1)) == idx {
            _select_part(parts, i)
            break
         }
         i += 1
      }
   }
   _selected_row_kind = "node"
   idx
}

fn _sync_selection(any scene, any parts) bool {
   def any doc = is_dict(scene) ? scene.get("gltf_data", 0) : 0
   def si = _scene_index(scene)
   if to_int(_selection_scene) != to_int(scene) || to_int(_selection_doc) != to_int(doc) || _selection_scene_index != si {
      _clear_selection()
      _clear_requests()
      _selection_scene, _selection_doc, _selection_scene_index = scene, doc, si
      _outliner_cache = 0
      if is_dict(scene) && scene.contains("node_rows") { scene["node_rows"] = 0 }
      return true
   }
   ;; A rebuild or reorder can change the part at a previously selected index.
   ;; Keep the actual selected object when it survives; never silently select
   ;; a different material by retaining a stale list index.
   if _picked.len>1 {
      for n in range(_picked.len) {
         def int i=int(_picked[n])
         if is_list(parts) && i<parts.len && to_int(_part_identity(parts[i]))==to_int(_identities[n]) { continue }
         def refs=_identities
         _clear_selection()
         if is_list(parts) {
            for ref in refs {
               for k in range(parts.len) {
                  if to_int(_part_identity(parts[k]))==to_int(ref) { _select_part(parts,k,true) break }
               }
            }
         }
         return false
      }
   }
   if _selected_part >= 0 {
      if is_list(parts) && _selected_part < parts.len && to_int(_part_identity(parts.get(_selected_part, 0))) == to_int(_selected_part_ref) {
         _selected_material = _part_material(parts.get(_selected_part,0))
      } else {
         mut i = 0
         if is_list(parts) {
            while i < parts.len {
               if to_int(_part_identity(parts.get(i, 0))) == to_int(_selected_part_ref) {
                  def kind=_selected_row_kind
                  _select_part(parts,i)
                  _selected_row_kind=kind
                  return false
               }
               i += 1
            }
         }
         _picked=[] _identities=[]
         _selected_part, _selected_material, _selected_part_ref = -1, -1, 0
         if _selected_row_kind=="part" { _selected_row_kind=_selected_node>=0 ? "node" : "" }
      }
   }
   false
}

fn select_viewport_part(any scene, int idx,bool toggle=false) bool {
   "Selects an exact draw part from the viewport, then reveals it in the next hierarchy draw."
   if !is_dict(scene) { return false }
   def parts=scene.get("parts",[])
   if !is_list(parts) || idx<0 || idx>=parts.len || !is_dict(parts.get(idx,0)) { return false }
   _sync_selection(scene,parts)
   _camera_request=-1
   _pending_action=""
   _select_part(parts,idx,toggle)
   _reveal_pending=_selected_part>=0
   true
}

fn selection_clear(any scene) bool {
   "Clear selection and requests while retaining the current scene's expansion and search state."
   _sync_selection(scene,is_dict(scene) ? scene.get("parts",[]) : [])
   _clear_requests()
   _clear_selection()
   true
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
   gui.text_colored("Hierarchy", "text")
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

fn _outliner_tex_id(any icon) int {
   is_dict(icon) ? int(icon.get("tex",-1)) : int(icon)
}

fn _node_icon(node, parity_lock, camera_icon, model_icon, node_icon) any {
   if parity_lock { return -1 }
   if !ui_profile.env_toggle_cached("NY_UI_SVG_HIERARCHY_ICONS", true) { return -1 }
   if node.contains("camera") { return _icon_missing(camera_icon) ? icons.icon_sprite("asset_camera") : camera_icon }
   if node.contains("skin") { return icons.icon_sprite("asset_animation") }
   def extensions = node.get("extensions", 0)
   if is_dict(extensions) && extensions.contains("KHR_lights_punctual") { return icons.icon_sprite("asset_light") }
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
      if query.len == 0 || str.find(str.lower(asset_catalog.hierarchy_node_label(node, idx)), query) >= 0 || query == to_str(idx) { rows = rows.append(item) }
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
   gui.text_colored("Draw Parts", "text")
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
      def any part = parts.get(pi, 0)
      def node_idx = is_dict(part) ? int(part.get("node_idx", -1)) : -1
      def mat_idx = is_dict(part) ? int(part.get("mat_idx", -1)) : -1
      if gui.selectable(idp + "_part_" + to_str(pi), "Part " + to_str(pi), _picked.contains(pi), row_w, row_h,
         "node " + to_str(node_idx) + "  mat " + to_str(mat_idx), icon){
         _select_part(parts,pi,_modified())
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
   if old != text || !is_list(scene.get("node_rows", 0)) {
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
         _select_node(scene.get("parts", []),idx,_modified())
      }
      i += 1
   }
   if end < rows.len { gui.spacer_px(float(rows.len - end) * step) }
   gui.end_scroll_area()
   rows.len
}

fn draw_body(idp, scene, win_w, win_h, compact=false, parity_lock=false, camera_icon=-1, model_icon=-1, node_icon=-1) int {
   "Draws the scene hierarchy and draw-part browser body."
   _sync_selection(scene, is_dict(scene) ? scene.get("parts", 0) : 0)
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
   def gltf = scene.get("gltf_data", 0)
   def roots = _roots(g, nodes, is_dict(gltf) ? int(gltf.get("scene_index", -1)) : -1)
   def tree_h = _tree_h(win_h, compact, part_count, nodes.len)
   def rows = _draw_tree(idp, scene, nodes, roots, tree_h, parity_lock, camera_icon, model_icon, node_icon)
   if part_count > 0 {
      def part_content_h = 54.0 + float(min(max(parts.len, 1), compact ? 8 : 10)) * 36.0
      def parts_h = clamp(min(float(win_h) - tree_h - (compact ? 148.0 : 190.0), part_content_h), 104.0, compact ? 520.0 : 620.0)
      def _parts_rows = _draw_parts(idp, parts, win_w, parts_h, parts.len, parity_lock, model_icon)
   }
   rows
}

fn _outliner_node_key(int idx) str { "node:" + to_str(idx) }

fn _outliner_short_label(str label, str parent) str {
   ;; Strip only the complete authored parent's slash-delimited path.
   ;; A shared first segment alone is not proof of that relationship.
   if parent.len == 0 || str.find(label, "/") < 0 { return label }
   def any segments = str.split(label, "/")
   def any parent_segments = str.split(parent, "/")
   mut int i = 0
   mut int offset = 0
   while i + 1 < segments.len && i < parent_segments.len {
      def str segment = to_str(segments.get(i))
      if str.strip(segment) == "" || str.strip(segment) != str.strip(to_str(parent_segments.get(i))) { break }
      offset += segment.len + 1
      i += 1
   }
   if i != parent_segments.len { return label }
   def str short = str.strip(str.str_slice(label, offset, label.len))
   short.len > 0 ? short : label
}

fn _outliner_roots(any g, any nodes, int active) list {
   def any scenes = gltf_list(g, "scenes")
   if active >= 0 && active < scenes.len {
      ;; An authored empty scene is empty, not all nodes in the document.
      def any roots = scenes.get(active, {}).get("nodes", [])
      if is_list(roots) { return roots }
      return []
   }
   ;; Documents without scene records: derive the roots from child links.
   ;; Include all nodes as a final fallback for disconnected/cyclic graphs;
   ;; the traversal's visited set prevents duplicate rows.
   mut children = dict(nodes.len)
   for node in nodes {
      if !is_dict(node) { continue }
      def any links = node.get("children", 0)
      if is_list(links) { for child in links { children[_outliner_node_key(int(child))] = true } }
   }
   mut roots = []
   for i in range(nodes.len) { if !children.get(_outliner_node_key(i), false) { roots = roots.append(i) } }
   for i in range(nodes.len) { if children.get(_outliner_node_key(i), false) { roots = roots.append(i) } }
   roots
}

fn _outliner_tree(any nodes, any roots) list {
   ;; Row layout: [authored node id, depth, parent node id, has children,
   ;; display label, normalized searchable text, full label]. The first authored path
   ;; wins for repeated links; malformed cycles cannot recurse indefinitely.
   mut any rows = []
   mut any seen = dict(nodes.len)
   mut any stack = []
   mut i = roots.len
   while i > 0 { i -= 1 stack = stack.append([roots.get(i), 0, -1]) }
   while stack.len > 0 {
      def any item = stack.get(stack.len - 1, 0)
      stack.pop()
      def idx = int(item.get(0, -1))
      if idx < 0 || idx >= nodes.len || seen.contains(_outliner_node_key(idx)) { continue }
      def any node = nodes.get(idx, 0)
      if !is_dict(node) { continue }
      def depth = int(item.get(1, 0))
      def parent = int(item.get(2, -1))
      def label = asset_catalog.hierarchy_node_label(node, idx)
      def parent_label = parent >= 0 ? asset_catalog.hierarchy_node_label(nodes.get(parent, {}), parent) : ""
      seen[_outliner_node_key(idx)] = true
      rows = rows.append([idx, depth, parent, false, _outliner_short_label(label, parent_label),
            str.lower(label + " " + asset_catalog.hierarchy_node_detail(node)), label])
      def any links = node.get("children", 0)
      if !is_list(links) { continue }
      i = links.len
      while i > 0 {
         i -= 1
         def any child = [links.get(i), depth + 1, idx]
         stack = stack.append(child)
      }
   }
   ;; A following row whose parent is this node proves that at least one
   ;; authored child was visited. Invalid, repeated and cyclic links alone
   ;; must not make an otherwise empty branch expandable.
   i = 0
   while i + 1 < rows.len {
      def any row = rows.get(i)
      if int(rows.get(i + 1).get(2)) == int(row.get(0)) { store_item(row, 3, true) }
      i += 1
   }
   rows
}

fn _outliner_part_label(any part, int idx, any nodes, any materials) str {
   def str part_name=is_dict(part) ? str.strip(to_str(part.get("name",""))) : ""
   mut label = part_name.len>0 ? part_name : "Part " + to_str(idx)
   def ni = is_dict(part) ? int(part.get("node_idx", -1)) : -1
   if ni >= 0 && ni < nodes.len { label = label + "  " + asset_catalog.hierarchy_node_label(nodes.get(ni), ni) }
   def mi = _part_material(part)
   if mi >= 0 {
      mut material = "Mat " + to_str(mi)
      if mi < materials.len {
         def any m = materials.get(mi, 0)
         if is_dict(m) { material = to_str(m.get("name", material)) }
      }
      label = label + " / " + material
   }
   label
}

fn _outliner_part_compact_label(any part, int idx, any materials) str {
   def mi = _part_material(part)
   def str part_name=is_dict(part) ? str.strip(to_str(part.get("name",""))) : ""
   def str prefix = part_name.len>0 ? part_name : "Part " + to_str(idx)
   if mi < 0 { return prefix }
   def any material = mi < materials.len ? materials.get(mi, 0) : 0
   def str fallback = "Mat " + to_str(mi)
   prefix + " / " + (is_dict(material) ? to_str(material.get("name", fallback)) : fallback)
}

fn _outliner_key(str kind,int idx) str { kind+":"+to_str(idx) }

fn _outliner_row_key(any row) str {
   def rk=row.get(8,0)
   if is_str(rk) { return rk }
   _outliner_key(to_str(row.get(7)),int(row.get(0)))
}

fn _outliner_part_row(any part,int idx,any nodes,any materials,int depth,str parent) list {
   def full=_outliner_part_label(part,idx,nodes,materials)
   def search=str.lower(full+" node "+to_str(int(part.get("node_idx",-1)))+" material "+to_str(_part_material(part)))
   ;; Fields 8..9 cache the row key and expansion suffix; 10..13 cache the
   ;; prefixed widget ids for the current panel idp so redraws do not rebuild
   ;; those strings for every visible row.
   [idx,depth,parent,false,!str.startswith(parent,"node:") ? full : _outliner_part_compact_label(part,idx,materials),
      search,full,"part",_outliner_key("part",idx),to_str(idx),"","","",""]
}

fn _outliner_unified_tree(any scene,any authored,any parts,any nodes,any materials,bool free_view,str environment_label) list {
   ;; All actual render parts occur exactly once, under their reachable
   ;; authored node or in the loaded model's root if no such node exists.
   ;; Parent keys include the row kind: node 0 and part 0 are distinct.
   mut rows=[]
   mut by_node=dict(nodes.len)
   mut reached=dict(nodes.len)
   for row in authored { reached[_outliner_node_key(int(row.get(0)))]=true }
   mut unmapped=[]
   for i in range(parts.len) {
      def part=parts.get(i,0)
      if !is_dict(part) { continue }
      def nk=_outliner_node_key(int(part.get("node_idx",-1)))
      if reached.get(nk,false) {
         by_node[nk]=by_node.get(nk,[]).append(i)
      } else { unmapped=unmapped.append(i) }
   }
   if free_view { rows=rows.append([-1,0,"",false,"Free view","free view camera","Free view","free","free:-1","-1","","","",""]) }
   if environment_label.len>0 {
      rows=rows.append([-1,0,"",false,environment_label,str.lower(environment_label),environment_label,"environment","environment:-1","-1","","","",""])
   }
   def name=to_str(scene.get("scene_name",""))
   def bool model_root=name.len>0 && (authored.len>0 || parts.len>0)
   def str model_key=model_root ? _outliner_key("scene",-1) : ""
   def int base_depth=model_root ? 1 : 0
   if model_root { rows=rows.append([-1,0,"",true,name,str.lower(name),name,"scene",model_key,"scene","","","",""]) }
   for row in authored {
      def idx=int(row.get(0)), depth=int(row.get(1))+base_depth
      def parent=int(row.get(2))
      def nk=_outliner_node_key(idx)
      def ids=by_node.get(nk,[])
      rows=rows.append([idx,depth,parent>=0 ? _outliner_node_key(parent) : model_key,
            bool(row.get(3)) || ids.len>0,row.get(4),row.get(5),row.get(6),"node",nk,to_str(idx),"","","",""])
      for i in ids { rows=rows.append(_outliner_part_row(parts.get(i),i,nodes,materials,depth+1,nk)) }
   }
   for i in unmapped {
      rows=rows.append(_outliner_part_row(parts.get(i),i,nodes,materials,base_depth,model_key))
   }
   rows
}

fn _outliner_open(any expanded, any row) bool {
   ;; Model root and its authored roots start open; deeper groups and
   ;; primitive lists retain the user's disclosure state.
   def parent=to_str(row.get(2,""))
   bool(expanded.get(_outliner_row_key(row),parent=="" || parent=="scene:-1"))
}

fn _outliner_filter(any tree, any expanded, str query) list {
   mut visible=[]
   mut keep=dict(tree.len)
   if query.len>0 {
      ;; Search matches either kind and reveals the ancestor path. A
      ;; matching model/node does not silently alter expansion preferences.
      mut i=tree.len
      while i>0 {
         i-=1
         def row=tree.get(i)
         def rk=_outliner_row_key(row)
         if keep.get(rk,false) || query==to_str(row.get(0)) || str.find(row.get(5),query)>=0 {
            keep[rk]=true
            keep[to_str(row.get(2,""))]=true
         }
      }
      for row in tree { if keep.get(_outliner_row_key(row),false) { visible=visible.append(row) } }
   } else {
      for row in tree {
         def parent=to_str(row.get(2,""))
         if parent=="" || keep.get(parent,false) {
            visible=visible.append(row)
            keep[_outliner_row_key(row)]=_outliner_open(expanded,row)
         }
      }
   }
   visible
}

fn _outliner_id(str idp, str kind, int idx) str {
   idp+"_outliner_"+kind+(kind=="node" || kind=="part" ? "_"+to_str(idx) : "")
}

fn _outliner_visibility_id(str idp, str kind, int idx) str {
   idp+"_outliner_visibility_"+kind+(kind=="node" || kind=="part" ? "_"+to_str(idx) : "")
}

fn _outliner_expand_id(str idp,any row) str {
   def suffix=row.get(9,0)
   if is_str(suffix) { return idp+"_outliner_expand_"+suffix }
   idp+"_outliner_expand_"+(row.get(7)=="scene" ? "scene" : to_str(row.get(0)))
}

fn _outliner_visibility_state(any scene, bool part_mode, int idx) str {
   if part_mode {
      if !visibility.can_toggle(scene,idx) { return "" }
      return visibility.visible(scene,idx) ? "visible" : "hidden"
   }
   def state=visibility.node_state(scene,idx)
   state==0 ? "hidden" : state==1 ? "visible" : state==2 ? "mixed" : ""
}

fn _outliner_toggle_visibility(any scene, bool part_mode, int idx, str state) bool {
   if state.len==0 { return false }
   def show=state!="visible"
   part_mode ? visibility.set_visible(scene,idx,show) : visibility.set_node_visible(scene,idx,show)
}

fn _outliner_find_row(any rows, int idx,str kind="node") int {
   mut i = 0
   while i < rows.len {
      if int(rows.get(i).get(0)) == idx && rows.get(i).get(7)==kind { return i }
      i += 1
   }
   -1
}

fn _outliner_find_key(any rows,str rk) int {
   for i in range(rows.len) { if _outliner_row_key(rows.get(i))==rk { return i } }
   -1
}

fn _outliner_select(any parts,str kind,int idx) int {
   if kind=="part" { return _select_part(parts,idx,_modified()) }
   if kind=="node" { return _select_node(parts,idx,_modified()) }
   if kind=="scene" {
      _clear_selection()
      _selected_row_kind="scene"
      _pending_action="select_root"
   }
   -1
}

fn _outliner_camera_node(any scene, any g, list nodes, list tree, int idx) int {
   if idx<0 || idx>=nodes.len || _outliner_find_row(tree,idx)<0 { return -1 }
   def node=nodes.get(idx,0)
   if !is_dict(node) || !is_int(node.get("camera")) { return -1 }
   def ci=int(node.get("camera",-1))
   def cameras=gltf_list(g,"cameras")
   if ci<0 || ci>=cameras.len || !is_dict(cameras.get(ci,0)) { return -1 }
   def kind=cameras.get(ci).get("type","")
   if kind!="perspective" && kind!="orthographic" { return -1 }
   ;; Use the renderer's actual active camera catalog when it exists. In
   ;; particular, two nodes referring to the same camera are distinct views.
   def instances=scene.get("camera_instances",0)
   if is_list(instances) {
      for view in instances {
         if is_dict(view) && int(view.get("node_idx",-1))==idx && int(view.get("camera_idx",-1))==ci { return idx }
      }
      return -1
   }
   idx
}

fn _outliner_reveal_part(list tree,any expanded) bool {
   mut int pos=_outliner_find_row(tree,_selected_part,"part")
   while pos>=0 {
      def parent=to_str(tree[pos].get(2,""))
      if parent=="" { return true }
      expanded[parent]=true
      pos=_outliner_find_key(tree,parent)
   }
   false
}

fn _context_index(any parts, list nodes, list tree, dict ctx) int {
   def int idx=int(ctx.get("idx",-1))
   def ref=ctx.get("ref",0)
   if !ref { return -1 }
   if ctx.get("part",false) {
      if idx>=0 && idx<parts.len && to_int(_part_identity(parts.get(idx,0)))==to_int(ref) { return idx }
      ;; Reordering while the menu is open must preserve the target object.
      for i in range(parts.len) {
         if to_int(_part_identity(parts.get(i,0)))==to_int(ref) { return i }
      }
      return -1
   }
   if idx<0 || idx>=nodes.len || _outliner_find_row(tree,idx)<0 || to_int(nodes.get(idx,0))!=to_int(ref) { return -1 }
   idx
}

fn _context_item(str id, str label, bool enabled=true,str icon="",bool icon_gutter=false) bool {
   ;; Like a regular menu item, but defer popup closure until end_popup has
   ;; written its layout state. This avoids leaving invisible hit bounds.
   def rect=gui._layout_rect(gui.remaining_w(),24.0*gui.scale())
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def full=gui._wid(id)
   gui.begin_disabled(!enabled)
   gui._register_focusable(full)
   gui._begin_interact_widget(full,x,y,w,h,true)
   def clicked=enabled && (bool(gui._iw_clicked) || gui._widget_key_activate(full) ||
      bool(gui._accessibility_take(full,"activate").get("found",false)))
   gui._accessibility_record(full,"menuitem",label,"",rect,false,false,false,!enabled)
   if gui._iw_visible {
      def focused=enabled && gui.focused_id()==full
      if enabled && (gui._iw_hovered || focused) { gui._gui_rect_fast(x,y,w,h,gui._panel_hover_u32) }
      if focused { gui._gui_focus_ring(x,y,w,h) }
      def pad=8.0*gui.scale()
      def edge=min(16.0*gui.scale(),max(1.0,h-4.0))
      ;; Align every caption while the native icon gutter is available.
      ;; On CPU or with icons disabled, keep the original text-only inset.
      def left=icon_gutter ? pad+edge+4.0*gui.scale() : pad
      if icon_gutter && icon!="" {
         def sprite=icons.icon_sprite(icon,int(edge+0.5))
         if !_icon_missing(sprite) {
            gui._draw_control_icon(sprite,x+pad,y+(h-edge)*0.5,edge,enabled ? 1.0 : 0.46,focused)
         }
      }
      gui._draw_text_ui_clipped(label,x+left,gui._text_center_y_for(gui._font_body(),y,h),
         gui.theme_color_u32(enabled ? "text" : "text_faint"),max(1.0,w-left-pad),rect)
   }
   gui.end_disabled()
   clicked
}

fn _outliner_context(str idp, any scene, any g, list nodes, list tree, any parts, any materials,bool use_icons) {
   def popup=idp+"_outliner_context"
   if !gui.popup_open(popup) {
      if _row_context.get("owner","")==idp { _row_context={} }
      return
   }
   def kind=to_str(_row_context.get("kind",""))
   def root=kind=="scene"
   def idx=root ? -1 : _context_index(parts,nodes,tree,_row_context)
   if _row_context.get("owner","")!=idp ||
   (root ? to_int(_row_context.get("ref",0))!=to_int(scene) || _outliner_find_row(tree,-1,"scene")<0 : idx<0) {
      gui.close_popup()
      _row_context={}
      return
   }
   def part_mode=kind=="part"
   def camera_node=kind=="node" ? _outliner_camera_node(scene,g,nodes,tree,idx) : -1
   def name=root ? to_str(scene.get("scene_name","Scene root")) : part_mode ? _outliner_part_compact_label(parts.get(idx),idx,materials) :
   asset_catalog.hierarchy_node_label(nodes.get(idx),idx)
   def state=_outliner_visibility_state(scene,part_mode,idx)
   mut str action=""
   if gui.begin_popup(popup,210.0*gui.scale()) {
      def icon_gutter=use_icons && !_icon_missing(icons.icon_sprite("frame_selection"))
      gui.text_colored(name,"text_dim")
      if _context_item("select","Select",true,"",icon_gutter) { action="select" }
      if _context_item("frame_root","Frame scene root",true,"frame_selection",icon_gutter) { action="frame_root" }
      if !root {
         if _context_item("camera","View through camera",camera_node>=0,"asset_camera",icon_gutter) { action="camera" }
         if _context_item("inspect","Inspect properties",true,"inspector",icon_gutter) { action="inspect_properties" }
      }
      if state.len>0 {
         if _context_item("visibility",_outliner_visibility_label(state,name),true,state=="visible" ? "eye_off" : "eye",icon_gutter) { action="visibility" }
         ;; Isolating one part must also be able to hide every other
         ;; currently visible part. Do not promise isolation in a partially
         ;; editable scene.
         if !root && _context_item("isolate","Isolate "+name,visibility.node_state(scene,-1)>=0,"",icon_gutter) { action="isolate" }
      }
      if visibility.hidden_count(scene)>0 {
         if _context_item("show_all","Show all mesh parts",true,"eye",icon_gutter) { action="show_all" }
      }
      gui.end_popup()
      if action.len>0 {
         if action=="visibility" { _outliner_toggle_visibility(scene,part_mode,idx,state) }
         elif action=="isolate" {
            if part_mode { visibility.isolate_part(scene,idx) }
            else { visibility.isolate_node(scene,idx) }
         } elif action=="show_all" { visibility.show_all(scene) }
         else {
            _outliner_select(parts,kind,idx)
            if action=="camera" { _camera_request=camera_node }
            elif !root || action!="select" { _pending_action=action }
         }
         gui.close_popup()
         _row_context={}
      }
   }
}

fn _outliner_nav(str idp, str window_prefix, any rows, any parts, any expanded, str query, str scroll_id, f64 step, f64 view_h) bool {
   ;; Text entry and visibility buttons keep their own key handling.
   ;; Traverse mixed node/part rows only when a row or disclosure owns focus.
   def focus = gui.focused_id()
   def prefix=window_prefix+idp+"_outliner_"
   if !str.startswith(focus,prefix) { return false }
   if !gui.key_pressed(key.KEY_UP) && !gui.key_pressed(key.KEY_DOWN) &&
   !gui.key_pressed(key.KEY_HOME) && !gui.key_pressed(key.KEY_END) &&
   !gui.key_pressed(key.KEY_PAGE_UP) && !gui.key_pressed(key.KEY_PAGE_DOWN) &&
   !gui.key_pressed(key.KEY_LEFT) && !gui.key_pressed(key.KEY_RIGHT) { return false }
   mut int pos=-1
   for i in range(rows.len) {
      def row=rows.get(i)
      def id=_outliner_id(idp,to_str(row.get(7)),int(row.get(0)))
      if focus==window_prefix+id || (bool(row.get(3,false)) && focus==window_prefix+_outliner_expand_id(idp,row)) {
         pos=i
         break
      }
   }
   if pos < 0 { return false }
   def any row = rows.get(pos)
   def rk=_outliner_row_key(row)
   mut next = pos
   if gui.key_pressed(key.KEY_UP) { next = max(0, pos - 1) }
   elif gui.key_pressed(key.KEY_DOWN) { next = min(rows.len - 1, pos + 1) }
   elif gui.key_pressed(key.KEY_HOME) { next = 0 }
   elif gui.key_pressed(key.KEY_END) { next = rows.len - 1 }
   elif gui.key_pressed(key.KEY_PAGE_UP) { next = max(0, pos - max(1, int(view_h / step))) }
   elif gui.key_pressed(key.KEY_PAGE_DOWN) { next = min(rows.len - 1, pos + max(1, int(view_h / step))) }
   elif query.len == 0 {
      def branch = bool(row.get(3, false))
      def open = _outliner_open(expanded, row)
      if gui.key_pressed(key.KEY_RIGHT) && branch {
         if !open { expanded[rk] = true return true }
         if pos + 1 < rows.len && rows.get(pos+1).get(2)==rk { next=pos+1 }
      } elif gui.key_pressed(key.KEY_LEFT) {
         if branch && open { expanded[rk] = false return true }
         def parent = _outliner_find_key(rows,to_str(row.get(2,"")))
         if parent >= 0 { next = parent }
      }
   }
   if next != pos {
      def target=rows.get(next)
      def idx=int(target.get(0))
      def kind=to_str(target.get(7))
      _outliner_select(parts,kind,idx)
      gui.scroll_area_ensure_visible(scroll_id, float(next) * step, float(next + 1) * step, view_h)
      gui.request_focus(window_prefix+_outliner_id(idp,kind,idx))
   }
   false
}

fn _outliner_icon_kind(any node, bool branch) str {
   if node.contains("camera") { return "asset_camera" }
   if node.contains("skin") { return "asset_animation" }
   def extensions = node.get("extensions", 0)
   if is_dict(extensions) && extensions.contains("KHR_lights_punctual") { return "asset_light" }
   if node.contains("mesh") { return "asset_model" }
   branch ? "tree" : "node"
}

fn _outliner_icons_enabled(bool parity_lock) bool {
   !parity_lock && ui_profile.env_toggle_cached("NY_UI_SVG_HIERARCHY_ICONS", true)
}

fn _outliner_stroke(f64 x, f64 y, f64 u, f64 x0, f64 y0, f64 x1, f64 y1, int color) {
   def t=max(1.0,u)
   if x0==x1 { gui.paint_rect(x+x0*u,y+min(y0,y1)*u,t,abs(y1-y0)*u+t,color) }
   elif y0==y1 { gui.paint_rect(x+min(x0,x1)*u,y+y0*u,abs(x1-x0)*u+t,t,color) }
   else { gui._gui_diag(x+x0*u,y+y0*u,x+x1*u,y+y1*u,t,color) }
}

fn _outliner_fallback_glyph(str kind, f64 x, f64 y, f64 edge, bool selected) {
   ;; The CPU backend and transient atlas upload failures have no live
   ;; texture. Keep the same semantic glyph slot with small vector marks,
   ;; rather than collapsing the text column or showing raw initials.
   def u=edge/12.0
   def int color=gui.theme_color_u32(selected ? "text" : "text_dim")
   if kind=="list" {
      for i in [2.0,5.0,8.0] {
         gui.paint_rect(x+u,y+i*u,max(1.0,u),max(1.0,u),color)
         gui.paint_rect(x+4.0*u,y+i*u,7.0*u,max(1.0,u),color)
      }
   } elif kind=="tree" {
      _outliner_stroke(x,y,u,2.0,2.0,2.0,9.0,color)
      _outliner_stroke(x,y,u,2.0,5.0,5.0,5.0,color)
      _outliner_stroke(x,y,u,2.0,9.0,5.0,9.0,color)
      gui._gui_rect_outline_fast(x+5.0*u,y+3.0*u,5.0*u,3.0*u,color)
      gui._gui_rect_outline_fast(x+5.0*u,y+7.0*u,5.0*u,3.0*u,color)
   } elif kind=="asset_model" {
      _outliner_stroke(x,y,u,1.0,3.0,6.0,1.0,color)
      _outliner_stroke(x,y,u,6.0,1.0,10.0,3.0,color)
      _outliner_stroke(x,y,u,1.0,3.0,6.0,5.0,color)
      _outliner_stroke(x,y,u,6.0,5.0,10.0,3.0,color)
      _outliner_stroke(x,y,u,1.0,3.0,1.0,8.0,color)
      _outliner_stroke(x,y,u,10.0,3.0,10.0,8.0,color)
      _outliner_stroke(x,y,u,6.0,5.0,6.0,10.0,color)
      _outliner_stroke(x,y,u,1.0,8.0,6.0,10.0,color)
      _outliner_stroke(x,y,u,6.0,10.0,10.0,8.0,color)
   } elif kind=="asset_camera" {
      gui._gui_rect_outline_fast(x+u,y+3.0*u,6.0*u,6.0*u,color)
      _outliner_stroke(x,y,u,7.0,5.0,10.0,3.0,color)
      _outliner_stroke(x,y,u,7.0,7.0,10.0,9.0,color)
      _outliner_stroke(x,y,u,10.0,3.0,10.0,9.0,color)
   } elif kind=="asset_light" {
      gui._gui_rect_outline_fast(x+4.0*u,y+4.0*u,4.0*u,4.0*u,color)
      _outliner_stroke(x,y,u,6.0,0.0,6.0,2.0,color)
      _outliner_stroke(x,y,u,6.0,9.0,6.0,11.0,color)
      _outliner_stroke(x,y,u,0.0,6.0,2.0,6.0,color)
      _outliner_stroke(x,y,u,9.0,6.0,11.0,6.0,color)
      _outliner_stroke(x,y,u,1.0,1.0,3.0,3.0,color)
      _outliner_stroke(x,y,u,8.0,8.0,10.0,10.0,color)
   } elif kind=="asset_animation" {
      _outliner_stroke(x,y,u,3.0,8.0,9.0,2.0,color)
      gui._gui_rect_outline_fast(x+u,y+7.0*u,4.0*u,4.0*u,color)
      gui._gui_rect_outline_fast(x+7.0*u,y+u,4.0*u,4.0*u,color)
   } elif kind=="globe" {
      _outliner_stroke(x,y,u,2.0,3.0,5.0,1.0,color)
      _outliner_stroke(x,y,u,5.0,1.0,8.0,1.0,color)
      _outliner_stroke(x,y,u,8.0,1.0,11.0,4.0,color)
      _outliner_stroke(x,y,u,11.0,4.0,11.0,8.0,color)
      _outliner_stroke(x,y,u,11.0,8.0,8.0,11.0,color)
      _outliner_stroke(x,y,u,8.0,11.0,4.0,11.0,color)
      _outliner_stroke(x,y,u,4.0,11.0,1.0,8.0,color)
      _outliner_stroke(x,y,u,1.0,8.0,1.0,4.0,color)
      _outliner_stroke(x,y,u,1.0,4.0,2.0,3.0,color)
      _outliner_stroke(x,y,u,6.0,1.0,6.0,11.0,color)
      _outliner_stroke(x,y,u,1.0,6.0,11.0,6.0,color)
   } elif kind=="asset_grid" {
      for i in [2.0,5.0,8.0,11.0] {
         _outliner_stroke(x,y,u,i,2.0,i,11.0,color)
         _outliner_stroke(x,y,u,2.0,i,11.0,i,color)
      }
   } else {
      gui._gui_rect_outline_fast(x+2.0*u,y+2.0*u,8.0*u,8.0*u,color)
      gui.paint_rect(x+5.0*u,y+5.0*u,2.0*u,2.0*u,color)
   }
}

fn _outliner_draw_glyph(str kind, any sprite, f64 x, f64 y, f64 edge, bool selected) {
   if _icon_missing(sprite) { _outliner_fallback_glyph(kind,x,y,edge,selected) }
   else { gui._draw_control_icon(sprite,x,y,edge,1.0,false) }
}

fn _outliner_eye(f64 x, f64 y, f64 edge, str state, int color) {
   ;; A small vector eye remains available on the CPU backend and with SVG
   ;; icons disabled. A slash means hidden; a dash means mixed visibility.
   def u=edge/12.0
   _outliner_stroke(x,y,u,0.0,6.0,3.0,3.0,color)
   _outliner_stroke(x,y,u,3.0,3.0,8.0,3.0,color)
   _outliner_stroke(x,y,u,8.0,3.0,11.0,6.0,color)
   _outliner_stroke(x,y,u,11.0,6.0,8.0,9.0,color)
   _outliner_stroke(x,y,u,8.0,9.0,3.0,9.0,color)
   _outliner_stroke(x,y,u,3.0,9.0,0.0,6.0,color)
   if state=="hidden" { _outliner_stroke(x,y,u,1.0,1.0,10.0,11.0,color) }
   elif state=="mixed" { _outliner_stroke(x,y,u,4.0,6.0,7.0,6.0,color) }
   else { gui.paint_rect(x+4.0*u,y+5.0*u,3.0*u,3.0*u,color) }
}

fn visibility_eye_button(str id,list rect,str state,str action,bool selected=false,bool prominent=false,str detail="",bool use_icons=true) bool {
   "Draws a compact, keyboard-operable eye for an editable real visibility scope."
   def full=gui._wid(id)
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   gui._register_focusable(full)
   gui._begin_interact_widget(full,x,y,w,h,true)
   def clicked=bool(gui._iw_clicked) || gui._widget_key_activate(full) ||
   bool(gui._accessibility_take(full,"activate").get("found",false))
   gui._accessibility_record(full,"button",action,state,rect,state=="visible",false,false,false,(detail.len>0 ? {"description":detail} : _OUTLINER_EYE_EXTRA))
   if gui._iw_visible {
      def focused=gui.focused_id()==full
      def hovered=bool(gui._iw_hovered)
      if prominent || hovered || gui._iw_held {
         gui._gui_rect_fast(x,y,w,h,hovered || gui._iw_held ? gui._panel_hover_u32 : gui._panel_active_u32)
      }
      if prominent { gui._gui_rect_outline_fast(x,y,w,h,gui.theme_color_u32("border")) }
      if focused { gui._gui_focus_ring(x,y,w,h) }
      def f64 edge=min((prominent ? 16.0 : 14.0)*gui.scale(),max(1.0,min(h,w)-4.0))
      def int tone=gui.theme_color_u32(focused || selected || hovered || prominent ? "text" : "text_dim")
      def sprite=use_icons && _outliner_icons_enabled(false) ?
      icons.icon_sprite(state=="hidden" ? "eye_off" : state=="mixed" ? "eye_mixed" : "eye",int(edge+0.5)) : -1
      def ix=x+(w-edge)*0.5,iy=y+(h-edge)*0.5
      if _icon_missing(sprite) { _outliner_eye(ix,iy,edge,state,tone) }
      else { gui._draw_control_icon(sprite,ix,iy,edge,1.0,focused || selected || hovered || prominent) }
   }
   if gui._iw_hovered { gui.tooltip(detail.len>0 ? action+". "+detail : action) }
   clicked
}

fn _outliner_visibility_label(str state, str name) str {
   if state=="visible" { return "Hide "+name }
   if state=="mixed" { return "Show all parts in "+name }
   "Show "+name
}

fn _outliner_row(str row_id, str label, str full_label, bool selected, int depth,
   bool node_mode, bool disclose, bool open, str expand_id, str kind,
   any sprite, any disclosure_sprite, bool use_icons, f64 row_h, str visibility_state="", str visibility_id="",bool active=false) int {
   ;; Allocate one hit/paint rectangle for the entire row. Indent only its
   ;; content, not the selection or keyboard focus rectangle. The disclosure
   ;; retains its own named, keyboard-operable control within that rectangle.
   def list rect=gui._layout_rect(gui.remaining_w(),row_h)
   def f64 x=float(rect[0]), y=float(rect[1]), w=float(rect[2]), h=float(rect[3])
   def f64 z=gui.scale()
   def f64 eye_w=visibility_state.len>0 ? min(max(0.0,w-1.0),22.0*z) : 0.0
   def f64 content_w=w-eye_w
   def f64 marker_w=active ? min(content_w,14.0*z) : 0.0
   def f64 indent=node_mode ? min(float(depth)*10.0*z,max(0.0,content_w-80.0*z)) : 0.0
   def f64 disclosure_w=node_mode && content_w-indent>=54.0*z ? 16.0*z : 0.0
   def f64 dx=x+indent
   def str full=gui._wid(row_id)
   gui._register_focusable(full)
   ;; The row paints across the entire width, but the trailing eye owns its
   ;; own pointer rectangle. A drag from the label to the eye cannot select
   ;; the row or accidentally activate an authored camera.
   gui._begin_interact_widget(full,x,y,content_w,h,true)
   def bool visible=bool(gui._iw_visible)
   def bool hovered=bool(gui._iw_hovered)
   def bool focused=gui.focused_id()==full
   ;; Use the recorded secondary press position, not the current hover:
   ;; the pointer can move between an input event and this draw.
   mut bool right=false
   if visible && gui._mouse_pressed1 {
      def clip=gui._current_clip()
      def f64 px=gui._mouse_press1_x,py=gui._mouse_press1_y
      right=gui._top_window_id_at(px,py)==gui._current_window_id_cache &&
      gui._rect_hit(px,py,x,y,w,h) &&
      gui._rect_hit(px,py,float(clip[0]),float(clip[1]),float(clip[2]),float(clip[3]))
   }
   def bool context=visible && (right ||
      ((focused || (disclose && gui.focused_id()==gui._wid(expand_id)) ||
            (eye_w>0.0 && gui.focused_id()==gui._wid(visibility_id))) && gui.key_pressed(key.KEY_MENU)))
   mut bool choose=bool(gui._iw_clicked) || gui._widget_key_activate(full) ||
   bool(gui._accessibility_take(full,"activate").get("found",false))
   gui._accessibility_record(full,"option",label,selected,rect,false,selected,false,false,active ? _OUTLINER_ACTIVE_EXTRA : _OUTLINER_IDLE_EXTRA)
   if visible {
      if selected { gui._gui_rect_fast(x,y,w,h,gui._select_u32) }
      elif hovered || gui._iw_held { gui._gui_rect_fast(x,y,w,h,gui._panel_hover_u32) }
      if focused { gui._gui_focus_ring(x,y,w,h) }
      ;; Thin ancestor guides stay in the indentation gutter. They are
      ;; deliberately omitted from the selected fill.
      if node_mode && !selected && indent>0.0 {
         mut f64 gx=x+8.0*z
         while gx<dx {
            gui._gui_rect_fast(gx,y,1.0,h+gui.layout_gap(),gui._panel_active_u32)
            gx+=10.0*z
         }
      }
   }
   mut bool toggle=false
   mut bool over_disclosure=false
   if disclose && disclosure_w>0.0 {
      def str did=gui._wid(expand_id)
      def str action=(open ? "Collapse " : "Expand ")+full_label
      def list dr=[dx,y,disclosure_w,h]
      gui._register_focusable(did)
      gui._begin_interact_widget(did,dx,y,disclosure_w,h,true)
      over_disclosure=bool(gui._iw_hovered)
      toggle=bool(gui._iw_clicked) || gui._widget_key_activate(did) ||
      bool(gui._accessibility_take(did,"activate").get("found",false))
      gui._accessibility_record(did,"button",action,"",dr,false,false,open)
      if toggle { choose=false }
      if gui._iw_visible {
         def f64 edge=min(10.0*z,max(1.0,h-4.0))
         if use_icons && !_icon_missing(disclosure_sprite) {
            gui._draw_control_icon(disclosure_sprite,dx+(disclosure_w-edge)*0.5,y+(h-edge)*0.5,edge,1.0,false)
         } else {
            ;; No SVG upload is needed for an ordinary disclosure mark.
            gui._gui_chevron(dx+disclosure_w*0.5,y+h*0.5,edge*0.75,open,gui.theme_color_u32("text_dim"))
         }
         if gui.focused_id()==did { gui._gui_focus_ring(dx,y,disclosure_w,h) }
      }
      if over_disclosure { gui.tooltip(action) }
   }
   if visible {
      def f64 edge=min(14.0*z,max(1.0,h-4.0))
      def bool glyph=use_icons && content_w-indent-disclosure_w>=34.0*z
      def f64 ix=dx+disclosure_w+4.0*z
      if glyph { _outliner_draw_glyph(kind,sprite,ix,y+(h-edge)*0.5,edge,selected) }
      def f64 tx=ix+(glyph ? edge+4.0*z : 0.0)
      gui._draw_text_ui_clipped(label,tx,gui._text_center_y_for(gui._font_body(),y,h),
         gui.theme_color_u32(!selected && visibility_state=="hidden" ? "text_dim" : "text"),
         max(1.0,x+content_w-marker_w-tx-4.0*z),[x,y,max(1.0,content_w-marker_w),h])
      if active {
         ;; A separate marker represents the live view, independent of
         ;; selection. The accessibility record carries the same state.
         def f64 dot=min(6.0*z,marker_w)
         gui.paint_rect(x+content_w-marker_w+(marker_w-dot)*0.5,y+(h-dot)*0.5,dot,dot,gui.theme_color_u32("accent"))
      }
   }
   mut bool eye_toggle=false
   if eye_w>0.0 {
      def str action=_outliner_visibility_label(visibility_state,full_label)
      def f64 ex=x+content_w
      def list er=[ex,y,eye_w,h]
      eye_toggle=visibility_eye_button(visibility_id,er,visibility_state,action,selected,false,"",use_icons)
   }
   if hovered && !over_disclosure { gui.tooltip(full_label) }
   context ? 4 : eye_toggle ? 8 : (choose ? 1 : 0)+(toggle ? 2 : 0)
}

fn draw_outliner(idp, scene, height, bool parity_lock=false,int active_camera_node=-2,
   str environment_label="",bool scene_root_selected=false) int {
   "Draws the active scene, authored nodes and exact draw parts in one compact virtualized tree."
   def any parts = is_dict(scene) && is_list(scene.get("parts", 0)) ? scene.get("parts") : []
   def changed_scene = _sync_selection(scene, parts)
   if !is_dict(scene) {
      if gui.popup_open(idp+"_outliner_context") { gui.close_popup() }
      gui.text_colored("No scene loaded", "text_dim")
      return 0
   }
   def any g = active_gltf(scene)
   def any nodes = gltf_list(g, "nodes")
   def any materials = gltf_list(g, "materials")
   def int active = _scene_index(scene)
   def bool rebuilt = !is_dict(_outliner_cache) || int(_outliner_cache.get("nodes_n", -1)) != nodes.len ||
   (nodes.len > 0 && to_int(_outliner_cache.get("nodes", 0)) != to_int(nodes))
   if rebuilt {
      _outliner_cache = {"nodes": nodes, "nodes_n": nodes.len, "authored": _outliner_tree(nodes, _outliner_roots(g, nodes, active)),
         "expanded": dict(32), "query": "", "dirty": true}
   }
   def any cache = _outliner_cache
   def any expanded = cache.get("expanded")
   def int rev=int(scene.get("geometry_revision",0))
   def int mat_rev=int(scene.get("material_tweak_revision",0))
   def str model_name=to_str(scene.get("scene_name",""))
   def bool free_view=active_camera_node>=-1
   def bool tree_changed=rebuilt || !is_list(cache.get("tree",0)) ||
   to_int(cache.get("parts",0))!=to_int(parts) || int(cache.get("parts_n",-1))!=parts.len ||
   int(cache.get("mat_rev",-1))!=mat_rev ||
   (to_str(cache.get("query","")).len>0 && int(cache.get("rev",-1))!=rev) ||
   cache.get("model_name","")!=model_name || cache.get("free_view",false)!=free_view ||
   cache.get("environment_label","")!=environment_label
   if tree_changed {
      cache["tree"]=_outliner_unified_tree(scene,cache.get("authored",[]),parts,nodes,materials,free_view,environment_label)
      cache["parts"]=parts
      cache["parts_n"]=parts.len
      cache["rev"]=rev
      cache["mat_rev"]=mat_rev
      cache["model_name"]=model_name
      cache["free_view"]=free_view
      cache["environment_label"]=environment_label
      cache["dirty"]=true
   }
   def any tree=cache.get("tree",[])
   def bool reveal=_reveal_pending && _selected_part>=0
   _reveal_pending=false
   if reveal {
      _outliner_reveal_part(tree,expanded)
      cache["query"]=""
      cache["dirty"]=true
      if gui.popup_open(idp+"_outliner_context") { gui.close_popup() }
      _row_context={}
   }
   def str old_query = to_str(cache.get("query", ""))
   def f64 row_h = float(int(20.0 * gui.scale() + 0.5))
   def bool use_icons = _outliner_icons_enabled(parity_lock)
   def str search_id = idp + "_outliner_search"
   def str edited_query = gui.input_text(search_id, "", old_query, "Search hierarchy", 0.0)
   def str next_query=reveal ? "" : edited_query
   def any search_rect = gui.last_item_rect()
   def str full_search = gui.last_item_id()
   def str query = str.lower(str.strip(next_query))
   def int sep = str.find(full_search, "::")
   def str window_prefix = sep >= 0 ? str.str_slice(full_search, 0, sep + 2) : ""
   def str scroll_id = idp + "_outliner_list"
   def bool reset_scroll = changed_scene || rebuilt || old_query != next_query || reveal
   cache["query"] = next_query
   if reset_scroll || tree_changed || bool(cache.get("dirty", true)) || !is_list(cache.get("rows", 0)) {
      cache["rows"] = _outliner_filter(tree, expanded, query)
      cache["dirty"] = false
   }
   mut any rows = cache.get("rows", [])
   def f64 view_h = max(1.0, min(float(height) - float(search_rect.get(3, row_h)) - gui.layout_gap(), gui.remaining_h()))
   def f64 step = row_h + gui.layout_gap()
   gui.set_scroll_area_content_hint(scroll_id, float(rows.len) * step)
   if reset_scroll { gui.scroll_area_ensure_visible(scroll_id, 0.0, row_h, view_h) }
   if reveal {
      def pos=_outliner_find_row(rows,_selected_part,"part")
      if pos>=0 { gui.scroll_area_ensure_visible(scroll_id,float(pos)*step,float(pos+1)*step,view_h) }
   }
   if (changed_scene || rebuilt) && str.startswith(gui.focused_id(), window_prefix + idp + "_outliner_") {
      gui.request_focus(full_search)
   }
   if !reveal && !gui.popup_open(idp+"_outliner_context") && _outliner_nav(idp, window_prefix, rows, parts, expanded, query, scroll_id, step, view_h) {
      rows = _outliner_filter(tree, expanded, query)
      cache["rows"] = rows
      gui.set_scroll_area_content_hint(scroll_id, float(rows.len) * step)
   }
   mut int context_pos=-1
   mut list context_rect=[]
   def shown = gui.begin_scroll_area(scroll_id, 0.0, view_h)
   if shown {
      if rows.len == 0 { gui.text_colored(query.len > 0 ? "No matching items" : "No scene items", "text_dim") }
      def any span = _virtual_row_range(rows.len, step, 2)
      mut i = int(span.get(0))
      def end = int(span.get(1))
      if i > 0 { gui.spacer_px(float(i) * step) }
      def any model_icon = use_icons ? icons.icon_sprite("asset_model") : -1
      def any node_icon = use_icons ? icons.icon_sprite("node") : -1
      def any group_icon = use_icons ? icons.icon_sprite("tree") : -1
      def any camera_icon = use_icons ? icons.icon_sprite("asset_camera") : -1
      def any free_icon = use_icons ? icons.icon_sprite("camera_free") : -1
      def any light_icon = use_icons ? icons.icon_sprite("asset_light") : -1
      def any animation_icon = use_icons ? icons.icon_sprite("asset_animation") : -1
      def any env_icon = use_icons ? icons.icon_sprite("globe") : -1
      def any terrain_icon = use_icons ? icons.icon_sprite("asset_grid") : -1
      def any expand_icon = use_icons ? icons.icon_sprite("chevron") : -1
      def any collapse_icon = use_icons ? icons.icon_sprite("collapse") : -1
      if ui_profile.env_truthy_cached("NY_UI_HIERARCHY_TRACE") {
         def str state="id="+to_str(idp)+" parity="+to_str(parity_lock)+" enabled="+to_str(use_icons)+
         " toggle="+ui_profile.env_trim_cached("NY_UI_SVG_HIERARCHY_ICONS")+
         " scale="+to_str(gui.scale())+
         " group="+to_str(_outliner_tex_id(group_icon))+" node="+to_str(_outliner_tex_id(node_icon))+
         " model="+to_str(_outliner_tex_id(model_icon))+" camera="+to_str(_outliner_tex_id(camera_icon))+
         " light="+to_str(_outliner_tex_id(light_icon))+" skin="+to_str(_outliner_tex_id(animation_icon))+
         " disclosure="+to_str(_outliner_tex_id(expand_icon))+"/"+to_str(_outliner_tex_id(collapse_icon))
         if state!=_outliner_icon_trace { _outliner_icon_trace=state ui_profile.print_text("[outliner:icons] "+state) }
      }
      while i < end {
         def any row = rows.get(i)
         def int idx = int(row.get(0))
         def str row_kind=to_str(row.get(7))
         def bool part_mode=row_kind=="part"
         def bool node_mode=row_kind=="node"
         def bool root_mode=row_kind=="scene"
         def bool entity=part_mode || node_mode || root_mode
         def bool branch=bool(row.get(3))
         def bool open=_outliner_open(expanded,row)
         mut str row_id=""
         mut str visibility_id=""
         mut str expand_id=""
         if row.get(10,"")==idp {
            row_id=to_str(row.get(11,""))
            visibility_id=to_str(row.get(12,""))
            expand_id=to_str(row.get(13,""))
         } else {
            row_id=_outliner_id(idp,row_kind,idx)
            visibility_id=_outliner_visibility_id(idp,row_kind,idx)
            expand_id=_outliner_expand_id(idp,row)
            store_item(row,10,idp)
            store_item(row,11,row_id)
            store_item(row,12,visibility_id)
            store_item(row,13,expand_id)
         }
         def str state=entity ? _outliner_visibility_state(scene,part_mode,idx) : ""
         def str kind=part_mode ? "asset_model" : row_kind=="free" ? "asset_camera" :
         row_kind=="environment" ? "globe" : root_mode ? (scene.get("procedural_kind","")=="terrain" ? "asset_grid" : "tree") :
         _outliner_icon_kind(nodes.get(idx,{}),branch)
         def any icon=row_kind=="free" ? free_icon : kind=="asset_model" ? model_icon : kind=="asset_camera" ? camera_icon :
         kind=="asset_light" ? light_icon : kind=="asset_animation" ? animation_icon :
         kind=="tree" ? group_icon : kind=="globe" ? env_icon : kind=="asset_grid" ? terrain_icon : node_icon
         def bool selected=part_mode ? _selected_row_kind=="part" && _picked.contains(idx) :
         node_mode ? _selected_row_kind=="node" && _selected_node==idx :
         root_mode && (scene_root_selected || (active_camera_node<-1 && _selected_row_kind=="scene"))
         def bool active_view=row_kind=="free" ? active_camera_node==-1 :
         node_mode && active_camera_node>=0 && idx==active_camera_node && kind=="asset_camera"
         def int action=_outliner_row(row_id,to_str(row.get(4)),to_str(row.get(6)),selected,int(row.get(1)),
            true,branch && query.len==0,open,expand_id,kind,icon,
            open ? collapse_icon : expand_icon,use_icons,row_h,state,visibility_id,active_view)
         if action==4 && entity { context_pos=i context_rect=gui.last_item_rect() }
         elif action==8 && entity { _outliner_toggle_visibility(scene,part_mode,idx,state) }
         elif action==2 { expanded[_outliner_row_key(row)]=!open cache["dirty"]=true }
         elif action==1 {
            if entity {
               _outliner_select(parts,row_kind,idx)
               if node_mode && !_modified() { _camera_request=_outliner_camera_node(scene,g,nodes,tree,idx) }
            } elif row_kind=="free" { _pending_action="free_view" }
            elif row_kind=="environment" { _pending_action="inspect_environment" }
         }
         i += 1
      }
      if end < rows.len { gui.spacer_px(float(rows.len - end) * step) }
   }
   gui.end_scroll_area()
   if context_pos>=0 && context_rect.len==4 {
      def row=rows.get(context_pos)
      def context_idx=int(row.get(0))
      def kind=to_str(row.get(7))
      def popup=idp+"_outliner_context"
      if gui.popup_open(popup) { gui.close_popup() }
      _row_context={"owner":idp,"kind":kind,"part":kind=="part","idx":context_idx,
         "ref":kind=="part" ? _part_identity(parts.get(context_idx,0)) : kind=="scene" ? scene : nodes.get(context_idx,0)}
      gui.request_focus(window_prefix+_outliner_id(idp,kind,context_idx))
      if gui._mouse_pressed1 { gui.open_popup(popup,gui._mouse_press1_x,gui._mouse_press1_y) }
      else { gui.open_popup(popup,float(context_rect[0])+20.0*gui.scale(),float(context_rect[1])+float(context_rect[3])) }
   }
   _outliner_context(idp,scene,g,nodes,tree,parts,materials,use_icons)
   rows.len
}

#main {
   def g = {"scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"name": "root", "children": [1]}, {"mesh": 0}], "meshes": [0]}
   def scene = {"gltf_data": {"gltf": g}, "parts": [{"node_idx": 1, "mat_idx": 0}]}
   assert(gltf_list(active_gltf(scene), "nodes").len == 2, "hierarchy gltf list")
   assert(_roots(g, gltf_list(g, "nodes")).get(0, -1) == 0, "hierarchy roots")
   assert(selected_node() == -1 && selected_part() == -1 && selected_material() == -1 && reset_selection() == -1, "hierarchy selection")
   print("✓ core.os.render.viewer.engine.ui.hierarchy self-test passed")
}
