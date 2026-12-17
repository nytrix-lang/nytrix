;; Keywords: engine inspector properties transform material os ui render viewer scene
;; Inspector UI helpers for transforms, materials, camera, and view settings.
;; References:
;; - core.os.ui.render.viewer.engine.state
;; - core.os.ui.render.scene
module core.os.ui.render.viewer.engine.inspector(TAB_ITEMS, COUNTER_PROPS, draw_body, compact_tabs)
use core
use core.os.ui.render.viewer.engine.editor.preview as preview
use core.os.ui.render.viewer.engine.editor.distance as detail
use core.os.ui.render.snapping as grid
use core.os.ui.render.pose as pose
use core.os.ui.render.viewer.engine.editor.bones as bones
use core.os.ui.render.viewer.engine.editor.mesh as mesh_tool
use core.os.ui.render.viewer.engine.editor.finishes as finishes
use core.os.ui.render.viewer.engine.editor.timeline as timeline
use core.os.ui.render.viewer.engine.editor.wayfinding as wayfinding
use core.os.ui.render.viewer.engine.shots as shots
use core.math.physics.instances as instances
use core.math.physics.ik as ik
use core.math.physics.reaction as reaction
use core.os.ui.render.viewer.engine.physics as simulation
use core.math.physics.bvh (read_f)
use core.os.ui.render.viewer.engine.editor.scope as scopes
use core.str as str
use core.math (abs, clamp, max)
use core.os.ui.render.viewer.app as ui_app
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render.viewer.editor.colorpicker as colorpicker
use core.os.ui.render.viewer.icons as icons
use core.os.ui.render.dump as ui_profile
use core.os.ui.render.shared as render_shared
use core.os.ui.render.lighting as lighting

def list TAB_ITEMS = ["Scene", "View", "Render", "Cam", "Phys", "Pose", "Mesh"]
def list COUNTER_PROPS = [
   ["Triangles", "triangles"], ["Draws", "draws"], ["Dynamic draws", "dynamic_draws"], ["Static draws", "static_draws"],
   ["Indexed draws", "indexed_draws"], ["Flushes", "flushes"], ["Pipeline binds", "pipeline_binds"],
   ["Descriptor binds", "descriptor_binds"], ["Submitted vertices", "submitted_vertices"]
]

def list ALPHA_MODE_ITEMS = ["OPAQUE", "MASK", "BLEND"]

fn _bool_text(any v) str { bool(v) ? "on" : "off" }

fn _txt(any value, str fallback="") str {
   if value == nil { return fallback }
   def out = to_str(value)
   out == "<nil>" ? fallback : out
}

fn _num(any value, f64 fallback=0.0) f64 {
   if value == nil { return fallback }
   float(value)
}

fn _intv(any value, int fallback=0) int {
   if value == nil { return fallback }
   int(value)
}

fn _rad_to_deg(any value) f64 { _num(value) * 57.29577951308232 }

fn _deg_to_rad(any value) f64 { _num(value) * 0.017453292519943295 }

fn _safe_id(any label) str {
   str.str_replace(str.str_replace(str.str_replace(to_str(label), "/", "_"), "\\", "_"), ":", "_")
}

fn _prop_value(any value) str {
   if value == nil { return "-" }
   if is_str(value) {
      def s = str.strip(to_str(value))
      def low = str.lower(s)
      if s.len == 0 || s == "<nil>" || s == "<none>" || low == "none" { return "-" }
      return s
   }
   if is_int(value) || is_float(value) || is_bool(value) { return to_str(value) }
   if is_list(value) { return "[" + to_str(value.len) + "]" }
   if is_dict(value) { return "{dict}" }
   "<value>"
}

fn _prop(any label, any value, any tone=0) any {
   gui.property_row("prop_" + _safe_id(label), label, _prop_value(value), tone)
}

fn _prop_bool(any label, any value) any {
   _prop(label, _bool_text(value), bool(value) ? "text" : "text_dim")
}

fn _panel_w(any st, f64 fallback=390.0) f64 {
   def w = _num(is_dict(st) ? st.get("inspector_w", fallback) : fallback, fallback)
   w > 1.0 ? w : fallback
}

fn _packed_cell_w(any st) f64 {
   clamp((_panel_w(st) - 56.0) / 3.0, 92.0, 132.0)
}

def dict axis_drag = {"axis": true}
def dict snap_drag = {"axis": true,"pixels_per_step": 10.0}
def dict fine_snap_drag = {"axis": true,"pixels_per_step": 40.0}

fn _numeric3(str idp, str title, f64 x, f64 y, f64 z, f64 speed, f64 lo, f64 hi, f64 w, any drag) list {
   gui.text_colored(title, "text_dim")
   def across=gui.remaining_w()>=246.0*gui.scale()
   def gap=4.0*gui.scale()
   def cell=across ? (gui.remaining_w()-2.0*gap)/3.0 : gui.remaining_w()
   def a = gui.drag_float(idp + "_x", "X", x, speed, lo, hi, 3, cell, drag)
   gui.tooltip("Drag to adjust or double-click to type a value")
   if across { gui.same_line(gap) }
   def b = gui.drag_float(idp + "_y", "Y", y, speed, lo, hi, 3, cell, drag)
   gui.tooltip("Drag to adjust or double-click to type a value")
   if across { gui.same_line(gap) }
   def c = gui.drag_float(idp + "_z", "Z", z, speed, lo, hi, 3, cell, drag)
   gui.tooltip("Drag to adjust or double-click to type a value")
   [a, b, c]
}

fn _gizmo_button(str id,str icon_name,str label,bool selected,f64 width,bool compact=false) bool {
   def f64 scale=gui.scale()
   def any icon=ui_profile.env_toggle_cached("NY_UI_SVG_INSPECTOR_ICONS",true) ? icons.icon_sprite(icon_name,int(18.0*scale+0.5)) : -1
   def bool show_icon=is_dict(icon) && int(icon.get("tex",-1))>=0
   def bool clicked=gui.icon_button(id,show_icon ? icon : -1,compact && show_icon ? "" : label,width,30.0*scale,selected,nil,label)
   gui.tooltip(label)
   clicked
}

fn _axis_button(str id,str label,bool selected,f64 width) bool {
   _gizmo_button(id,"axis_"+str.lower(label),label,selected,width,true)
}

fn _props_int_dict(any src, any specs) any {
   mut i = 0
   def n = is_list(specs) ? specs.len : 0
   while i < n {
      def row = specs.get(i, [])
      _prop(row.get(0, ""), _intv(src.get(to_str(row.get(1, "")), 0)))
      i += 1
   }
}

fn _action(any state, any action) dict {
   mut st = state
   if to_str(action).len > 0 { st["action"] = action }
   st
}

fn _list_field(any obj, str key) list {
   if !is_dict(obj) { return [] }
   def v = obj.get(key, [])
   is_list(v) ? v : []
}

fn _scene_gltf_root(any scene) any {
   if !is_dict(scene) { return 0 }
   def gltf_data = scene.get("gltf_data", 0)
   is_dict(gltf_data) ? gltf_data.get("gltf", 0) : 0
}

fn _scene_materials(any scene) list { _list_field(_scene_gltf_root(scene), "materials") }

fn _scene_mat_records(any scene) list {
   if !is_dict(scene) { return [] }
   def recs = scene.get("mat_records", [])
   is_list(recs) ? recs : []
}

fn _material_items(list materials, int count) list {
   mut out = []
   mut i = 0
   while i < count {
      def mat = materials.get(i, 0)
      def name = is_dict(mat) ? to_str(mat.get("name", "")) : ""
      out = out.append("Mat " + to_str(i) + (name.len > 0 ? ("  " + name) : ""))
      i += 1
   }
   out
}

fn _clamp_index(int idx, int n) int {
   if n <= 0 { return -1 }
   if idx < 0 { return 0 }
   idx >= n ? (n - 1) : idx
}

fn _material_index(any scene, int selected_material_idx) int {
   def materials = _scene_materials(scene)
   def recs = _scene_mat_records(scene)
   def count = max(materials.len, recs.len)
   if count <= 0 { return -1 }
   if selected_material_idx >= 0 { return _clamp_index(selected_material_idx, count) }
   _clamp_index(0, count)
}

fn _raw_material(any scene, int mat_idx) any {
   def materials = _scene_materials(scene)
   (mat_idx >= 0 && mat_idx < materials.len) ? materials.get(mat_idx, 0) : 0
}

fn _mat_record(any scene, int mat_idx) any {
   def recs = _scene_mat_records(scene)
   (mat_idx >= 0 && mat_idx < recs.len) ? recs.get(mat_idx, 0) : 0
}

fn _pbr(any mat) any {
   if !is_dict(mat) { return 0 }
   mat.get("pbrMetallicRoughness", 0)
}

fn _tex_idx(any owner, str key) int {
   if !is_dict(owner) { return -1 }
   def tex = owner.get(key, 0)
   is_dict(tex) ? int(tex.get("index", -1)) : -1
}

fn _u32_rgba(int c) list {
   [
      float(band(c, 255)) / 255.0,
      float(band(bshr(c, 8), 255)) / 255.0,
      float(band(bshr(c, 16), 255)) / 255.0,
      float(band(bshr(c, 24), 255)) / 255.0
   ]
}

fn _material_base_rgba(any raw, any rec) list {
   def pbr = _pbr(raw)
   if is_dict(pbr) && is_list(pbr.get("baseColorFactor", 0)) {
      return colorpicker.rgba(pbr.get("baseColorFactor", [1, 1, 1, 1]), [1, 1, 1, 1])
   }
   is_dict(rec) ? _u32_rgba(int(rec.get("base_color_u32", 0xffffffff))) : [1, 1, 1, 1]
}

fn _material_word_factor(any rec, int shift, f64 fallback) f64 {
   if !is_dict(rec) { return fallback }
   float(band(bshr(int(rec.get("material_u32", 0x0000ff00)), shift), 255)) / 255.0
}

fn _material_metallic(any raw, any rec) f64 {
   if is_dict(rec) && rec.contains("metallic_factor") { return clamp(float(rec.get("metallic_factor", 1.0)), 0.0, 1.0) }
   def pbr = _pbr(raw)
   is_dict(pbr) ? clamp(float(pbr.get("metallicFactor", _material_word_factor(rec, 0, 1.0))), 0.0, 1.0) : _material_word_factor(rec, 0, 1.0)
}

fn _material_roughness(any raw, any rec) f64 {
   if is_dict(rec) && rec.contains("roughness_factor") { return clamp(float(rec.get("roughness_factor", 1.0)), 0.0, 1.0) }
   def pbr = _pbr(raw)
   is_dict(pbr) ? clamp(float(pbr.get("roughnessFactor", _material_word_factor(rec, 8, 1.0))), 0.0, 1.0) : _material_word_factor(rec, 8, 1.0)
}

fn _alpha_mode_from_code(int code) str {
   match code {
      1 -> { return "MASK" }
      2 -> { return "BLEND" }
      _ -> { return "OPAQUE" }
   }
}

fn _alpha_mode_index(str mode) int {
   match mode {
      "MASK" -> { return 1 }
      "BLEND" -> { return 2 }
      _ -> { return 0 }
   }
}

fn _material_alpha_word(any rec) int { is_dict(rec) ? int(rec.get("alpha_u32", 0)) : 0 }

fn _material_alpha_mode(any raw, any rec) str {
   if is_dict(raw) { return to_str(raw.get("alphaMode", _alpha_mode_from_code(band(_material_alpha_word(rec), 3)))) }
   _alpha_mode_from_code(band(_material_alpha_word(rec), 3))
}

fn _material_alpha_cutoff(any raw, any rec) f64 {
   if is_dict(raw) { return clamp(float(raw.get("alphaCutoff", 0.5)), 0.0, 1.0) }
   clamp(float(band(bshr(_material_alpha_word(rec), 8), 255)) / 255.0, 0.0, 1.0)
}

fn _material_occlusion_strength(any raw, any rec) f64 {
   def occ = is_dict(raw) ? raw.get("occlusionTexture", 0) : 0
   if is_dict(occ) { return clamp(float(occ.get("strength", 1.0)), 0.0, 1.0) }
   def word = _material_alpha_word(rec)
   def packed = band(bshr(word, 16), 255)
   packed <= 0 ? 1.0 : clamp(float(packed) / 255.0, 0.0, 1.0)
}

fn _normal_scale_from_word(int word) f64 {
   def packed = band(bshr(word, 24), render_shared.MATERIAL_U7_MAX)
   packed <= 0 ? 1.0 : clamp(float(packed) * 2.0 / render_shared.MATERIAL_U7_MAX, 0.0, 2.0)
}

fn _material_normal_scale(any raw, any rec) f64 {
   if is_dict(rec) && rec.contains("normal_scale") { return clamp(float(rec.get("normal_scale", 1.0)), 0.0, 2.0) }
   def normal_tex = is_dict(raw) ? raw.get("normalTexture", 0) : 0
   if is_dict(normal_tex) { return clamp(float(normal_tex.get("scale", 1.0)), 0.0, 2.0) }
   _normal_scale_from_word(is_dict(rec) ? int(rec.get("normal_tex_word", 0x80000000)) : 0x80000000)
}

fn _material_double_sided(any raw, any rec) bool {
   if is_dict(rec) && rec.contains("double_sided") { return bool(rec.get("double_sided", false)) }
   is_dict(raw) && bool(raw.get("doubleSided", false))
}

fn _vec3_rgba(any color) list {
   [
      clamp(float(color.get(0, 0.0)), 0.0, 1.0),
      clamp(float(color.get(1, 0.0)), 0.0, 1.0),
      clamp(float(color.get(2, 0.0)), 0.0, 1.0),
      1.0
   ]
}

fn _rgba_vec3(any color) list {
   [
      clamp(float(color.get(0, 0.0)), 0.0, 1.0),
      clamp(float(color.get(1, 0.0)), 0.0, 1.0),
      clamp(float(color.get(2, 0.0)), 0.0, 1.0)
   ]
}

fn _material_emissive_rgba(any raw, any rec) list {
   if is_dict(rec) && is_list(rec.get("emissive_factor", 0)) { return _vec3_rgba(rec.get("emissive_factor", [0.0, 0.0, 0.0])) }
   is_dict(raw) ? _vec3_rgba(raw.get("emissiveFactor", [0.0, 0.0, 0.0])) : [0.0, 0.0, 0.0, 1.0]
}

fn _material_emissive_strength(any raw, any rec) f64 {
   if is_dict(rec) && rec.contains("emissive_strength") { return max(0.0, float(rec.get("emissive_strength", 1.0))) }
   def ext = is_dict(raw) ? raw.get("extensions", 0) : 0
   def es = is_dict(ext) ? ext.get("KHR_materials_emissive_strength", 0) : 0
   is_dict(es) ? max(0.0, float(es.get("emissiveStrength", 1.0))) : 1.0
}

fn _changed_f64(f64 a, f64 b, f64 eps=0.0005) bool { ui_app.app_absf(a - b) > eps }

fn _material_texture_summary(any raw, any rec) any {
   def pbr = _pbr(raw)
   def rows = [
      ["Base texture", "base", pbr, "baseColorTexture"],
      ["MR texture", "metallic_roughness", pbr, "metallicRoughnessTexture"],
      ["Normal texture", "normal", raw, "normalTexture"],
      ["Occlusion texture", "occlusion", raw, "occlusionTexture"],
      ["Emissive texture", "emissive", raw, "emissiveTexture"]
   ]
   mut i = 0
   while i < rows.len {
      def row = rows.get(i, [])
      _prop(row.get(0, ""), is_dict(rec) ? int(rec.get(to_str(row.get(1, "")), _tex_idx(row.get(2, 0), to_str(row.get(3, ""))))) : _tex_idx(row.get(2, 0), to_str(row.get(3, ""))))
      i += 1
   }
}

fn _material_section(any state) dict {
   mut st = state
   def scene = st.get("scene", dict(0))
   def materials = _scene_materials(scene)
   def recs = _scene_mat_records(scene)
   def mat_count = max(materials.len, recs.len)
   if !gui.collapsing_header("inspect_scene_material", "Material", false) { return st }
   if mat_count <= 0 {
      gui.text_colored("No material records.", gui.theme_color("text_dim"))
      return st
   }
   def selected_part_idx = int(st.get("selected_part", -1))
   mut mat_idx = _material_index(scene, int(st.get("selected_material", -1)))
   def items = _material_items(materials, mat_count)
   if items.len > 0 {
      mat_idx = gui.combo_box("inspect_material_select", "Material", items, mat_idx, 0.0, 8)
      st["selected_material"] = mat_idx
   }
   def raw = _raw_material(scene, mat_idx)
   def rec = _mat_record(scene, mat_idx)
   _prop("Selected part", selected_part_idx >= 0 ? selected_part_idx : 0)
   _prop("Material index", mat_idx)
   if is_dict(raw) { _prop("Name", to_str(raw.get("name", ""))) }
   def base0 = _material_base_rgba(raw, rec)
   def metal0 = _material_metallic(raw, rec)
   def rough0 = _material_roughness(raw, rec)
   def alpha_mode0 = _material_alpha_mode(raw, rec)
   def alpha_cutoff0 = _material_alpha_cutoff(raw, rec)
   def occ0 = _material_occlusion_strength(raw, rec)
   def normal0 = _material_normal_scale(raw, rec)
   def double0 = _material_double_sided(raw, rec)
   def emissive0 = _material_emissive_rgba(raw, rec)
   def emissive_strength0 = _material_emissive_strength(raw, rec)
   def finish = gui.combo_box("inspect_surface_finish", "Surface", finishes.names, 0, 0.0, 8)
   gui.tooltip("Apply to all parts sharing this material. Restore returns to the first finish.")
   if finish > 0 {
      def preset = finishes.patch(scene, mat_idx, finish, base0, metal0, rough0)
      if preset.contains("mat_idx") {
         st["material_changed"] = true
         st["material_tweak"] = preset
         return st
      }
   }
   def base1 = colorpicker.edit4("inspect_material_base", "Base Color", base0, [1, 1, 1, 1])
   _prop("Base hex", colorpicker.rgba_hex(base1))
   def emissive1 = colorpicker.edit4("inspect_material_emissive", "Emissive Color", emissive0, [0, 0, 0, 1])
   def emissive_strength1 = gui.slider_float("inspect_material_emissive_strength", "Emissive Strength", emissive_strength0, 0.0, 8.0)
   def optics = is_dict(raw) ? raw.get("extensions", {}) : {}
   def has_glass = is_dict(optics) && optics.contains("KHR_materials_transmission")
   def any glass = has_glass ? optics.get("KHR_materials_transmission", 0) : 0
   def any dielectric = is_dict(optics) ? optics.get("KHR_materials_ior", 0) : 0
   def f64 transmission = is_dict(glass) ? float(glass.get("transmissionFactor", 0.0)) : 0.0
   def f64 ior = is_dict(dielectric) ? float(dielectric.get("ior", 1.5)) : 1.5
   def next_transmission = has_glass ? gui.slider_float("surface_transmission", "Transmission", transmission, 0.0, 1.0) : transmission
   def next_ior = gui.slider_float("surface_ior", "Index of refraction", ior, 1.0, 2.5)
   def metal1 = gui.slider_float("inspect_material_metallic", "Metallic", metal0, 0.0, 1.0)
   def rough1 = gui.slider_float("inspect_material_roughness", "Roughness", rough0, 0.0, 1.0)
   def alpha_idx = gui.combo_box("inspect_material_alpha_mode", "Alpha Mode", ALPHA_MODE_ITEMS, _alpha_mode_index(alpha_mode0), 0.0, 3)
   def alpha_mode1 = to_str(ALPHA_MODE_ITEMS.get(alpha_idx, "OPAQUE"))
   def alpha_cutoff1 = gui.slider_float("inspect_material_alpha_cutoff", "Alpha Cutoff", alpha_cutoff0, 0.0, 1.0)
   def occ1 = gui.slider_float("inspect_material_occlusion_strength", "Occlusion Strength", occ0, 0.0, 1.0)
   def normal1 = gui.slider_float("inspect_material_normal_scale", "Normal Scale", normal0, 0.0, 2.0)
   def double1 = gui.checkbox("inspect_material_double_sided", "Double Sided", double0)
   if colorpicker.changed(base0, base1) ||
   colorpicker.changed(emissive0, emissive1) ||
   alpha_mode0 != alpha_mode1 ||
   double0 != double1 ||
   _changed_f64(metal0, metal1) ||
   _changed_f64(rough0, rough1) ||
   _changed_f64(alpha_cutoff0, alpha_cutoff1) ||
   _changed_f64(occ0, occ1) ||
   _changed_f64(normal0, normal1) ||
   _changed_f64(transmission, next_transmission) || _changed_f64(ior, next_ior) ||
   _changed_f64(emissive_strength0, emissive_strength1){
      st["material_changed"] = true
      st["material_tweak"] = {
         "mat_idx": mat_idx,
         "base_color": base1,
         "emissive_factor": _rgba_vec3(emissive1),
         "emissive_strength": emissive_strength1,
         "metallic": metal1,
         "roughness": rough1,
         "alpha_mode": alpha_mode1,
         "alpha_cutoff": alpha_cutoff1,
         "occlusion_strength": occ1,
         "normal_scale": normal1,
         "double_sided": double1
      }
      def patch = st.get("material_tweak")
      if _changed_f64(ior, next_ior) { patch["ior"] = next_ior }
      if has_glass { patch["transmission_factor"] = next_transmission }
   }
   _material_texture_summary(raw, rec)
   st
}

fn _scene_tab(any state) dict {
   mut st = state
   def scene = st.get("scene", dict(0))
   def mat_mask = int(st.get("mat_mask", 0))
   if gui.collapsing_header("inspect_scene_summary", "Scene Summary", true) {
      _prop("Loaded", to_str(st.get("scene_name", "")).len > 0 ? st.get("scene_name", "") : "<none>")
      _prop_bool("Visible", bool(st.get("show_scene", false)) && bool(st.get("has_scene", false)))
      _prop("Cameras", st.get("shots",{}).get("names",[]).len)
      _prop("Draw parts", int(st.get("part_count", 0)))
      def optical = bool(scene.get("has_optical", false))
      def blend = bool(scene.get("has_blend", false))
      _prop("Extra passes", optical ? (blend ? "Optics + blend" : "Optics") : (blend ? "Blend" : "None"))
      _prop("Lights", bool(st.get("has_scene", false)) ? int(scene.get("scene_lights_count", 0)) : 0)
      _prop("Features", ui_app.app_scene_feature_names(mat_mask))
   }
   if gui.collapsing_header("inspect_scene_anim", "Animation / Rigging", false) {
      _prop("Animation clips", int(st.get("anim_count", 0)))
      _prop("Animation time", f"{float(st.get('anim_time', 0.0)):.3f}" + " / " + f"{float(st.get('anim_duration', 0.0)):.3f}")
      st["anim_enabled"] = gui.checkbox("inspect_anim_enabled", "Animation Enabled", bool(st.get("anim_enabled", false)))
      st["anim_speed"] = gui.slider_float("inspect_anim_speed", "Animation Speed", float(st.get("anim_speed", 1.0)), 0.0, 4.0)
      _prop("Skins", bool(st.get("has_scene", false)) ? int(scene.get("skin_count", 0)) : 0)
      _prop("Morph targets", bool(st.get("has_scene", false)) ? int(scene.get("morph_target_count", 0)) : 0)
   }
   if gui.collapsing_header("inspect_scene_fit", "Fit / Framing", false) {
      _prop("Fit scale", f"{float(scene.get('fit_scale', 1.0)):.5f}")
      _prop("Fit offset", f"{float(scene.get('fit_tx', 0.0)):.3f}" + ", " + f"{float(scene.get('fit_ty', 0.0)):.3f}" + ", " + f"{float(scene.get('fit_tz', 0.0)):.3f}")
      if gui.button("inspect_autofit", "Autofit", 96.0) { return _action(st, "autofit") }
      gui.same_line()
      if gui.button("inspect_lookat", "Look At", 96.0) { return _action(st, "lookat") }
      gui.same_line()
      if gui.button("inspect_unload", "Unload", 96.0) { return _action(st, "unload") }
   }
   st = _material_section(st)
   st
}

fn _object_transform_tab(any state) dict {
   mut st = state
   if !gui.collapsing_header("inspect_object_transform", "Object transform", true) { return st }
   if !bool(st.get("has_scene", false)) {
      gui.text_colored("No selected scene object.", gui.theme_color("text_dim"))
      return st
   }
   def tx0, ty0, tz0 = _num(st.get("edit_tx", 0.0)), _num(st.get("edit_ty", 0.0)), _num(st.get("edit_tz", 0.0))
   def rx0, ry0, rz0 = _rad_to_deg(st.get("edit_rx", 0.0)), _rad_to_deg(st.get("edit_ry", 0.0)), _rad_to_deg(st.get("edit_rz", 0.0))
   def sx0, sy0, sz0 = _num(st.get("edit_sx", 1.0), 1.0), _num(st.get("edit_sy", 1.0), 1.0), _num(st.get("edit_sz", 1.0), 1.0)
   def cell = _panel_w(st) >= 300.0 ? _packed_cell_w(st) : 0.0
   def fine = bool(st.get("gizmo_precise", false)) ? 0.25 : 1.0
   def snap = bool(st.get("gizmo_snap", false))
   def unit_step = snap ? grid.increment(0, int(st.get("move_grid", 2))) : fine * 0.01
   def degree_step = snap ? _rad_to_deg(grid.increment(1, int(st.get("angle_grid", 2)))) : fine * 0.5
   def size_step = snap ? grid.increment(2, int(st.get("scale_grid", 2))) : fine * 0.01
   def any drag = snap ? (fine < 1.0 ? fine_snap_drag : snap_drag) : axis_drag
   def pos1 = _numeric3("inspect_obj_t", "Position", tx0, ty0, tz0, unit_step, 0.0, 0.0, cell, drag)
   def rot1 = _numeric3("inspect_obj_r", "Rotation   °", rx0, ry0, rz0, degree_step, 0.0, 0.0, cell, drag)
   def scl1 = _numeric3("inspect_obj_s", "Scale", sx0, sy0, sz0, size_step, 0.02, 50.0, cell, drag)
   def cols=gui.remaining_w()>=288.0*gui.scale() ? 3 : gui.remaining_w()>=190.0*gui.scale() ? 2 : 1
   def col=(gui.remaining_w()+5.0)/float(cols)-5.0
   if gui.button("inspect_obj_reset","Reset",col) { st["action"]="reset_transform" }
   if 1%cols!=0 { gui.same_line(5.0) }
   if gui.button("inspect_obj_fit","Frame",col) { st["action"]="lookat" }
   if 2%cols!=0 { gui.same_line(5.0) }
   def force=gui.button("inspect_obj_snap","Snap",col)
   gui.tooltip("Round position, rotation and scale to the current increments")
   if 3%cols!=0 { gui.same_line(5.0) }
   if gui.button("inspect_ground","Floor",col) { st["action"]="ground" }
   gui.tooltip("Move the lowest point of the selection to Y = 0")
   if 4%cols!=0 { gui.same_line(5.0) }
   def straight=gui.button("inspect_obj_straight","Zero rot",col)
   if 5%cols!=0 { gui.same_line(5.0) }
   def unit=gui.button("inspect_obj_unit","1× scale",col)
   gui.tooltip("Set scale on each axis to 1")
   st["edit_tx"] = grid.component(st, 0, tx0, float(pos1.get(0, tx0)), force)
   st["edit_rx"] = straight ? 0.0 : grid.component(st, 1, _deg_to_rad(rx0), _deg_to_rad(rot1.get(0, rx0)), force)
   st["edit_sx"] = unit ? 1.0 : grid.component(st, 2, sx0, float(scl1.get(0, sx0)), force)
   st["edit_ty"] = grid.component(st, 0, ty0, float(pos1.get(1, ty0)), force)
   st["edit_ry"] = straight ? 0.0 : grid.component(st, 1, _deg_to_rad(ry0), _deg_to_rad(rot1.get(1, ry0)), force)
   st["edit_sy"] = unit ? 1.0 : grid.component(st, 2, sy0, float(scl1.get(1, sy0)), force)
   st["edit_tz"] = grid.component(st, 0, tz0, float(pos1.get(2, tz0)), force)
   st["edit_rz"] = straight ? 0.0 : grid.component(st, 1, _deg_to_rad(rz0), _deg_to_rad(rot1.get(2, rz0)), force)
   st["edit_sz"] = unit ? 1.0 : grid.component(st, 2, sz0, float(scl1.get(2, sz0)), force)
   def changed =
   _changed_f64(tx0, _num(st.get("edit_tx", tx0))) || _changed_f64(ty0, _num(st.get("edit_ty", ty0))) || _changed_f64(tz0, _num(st.get("edit_tz", tz0))) ||
   _changed_f64(_deg_to_rad(rx0), _num(st.get("edit_rx", 0.0))) || _changed_f64(_deg_to_rad(ry0), _num(st.get("edit_ry", 0.0))) || _changed_f64(_deg_to_rad(rz0), _num(st.get("edit_rz", 0.0))) ||
   _changed_f64(sx0, _num(st.get("edit_sx", sx0))) || _changed_f64(sy0, _num(st.get("edit_sy", sy0))) || _changed_f64(sz0, _num(st.get("edit_sz", sz0)))
   if changed { st["transform_changed"] = true }
   st
}

fn _camera_tab(any state) dict {
   mut st = state
   if gui.collapsing_header("inspect_camera_transform", "Camera", true) {
      def px0, py0, pz0 = float(st.get("cam_x", 0.0)), float(st.get("cam_y", 0.0)), float(st.get("cam_z", 0.0))
      def yaw0, pitch0, fov0 = float(st.get("yaw", 0.0)), float(st.get("pitch", 0.0)), float(st.get("fov", 60.0))
      st["cam_x"] = gui.slider_float("inspect_cam_x", "Position X", px0, -1000.0, 1000.0)
      st["cam_y"] = gui.slider_float("inspect_cam_y", "Position Y", py0, -1000.0, 1000.0)
      st["cam_z"] = gui.slider_float("inspect_cam_z", "Position Z", pz0, -1000.0, 1000.0)
      st["yaw"] = gui.slider_float("inspect_cam_yaw", "Yaw", yaw0, -360.0, 360.0)
      st["pitch"] = gui.slider_float("inspect_cam_pitch", "Pitch", pitch0, -89.9, 89.9)
      st["fov"] = gui.slider_float("inspect_cam_fov", "Field of view", fov0, 15.0, 120.0)
      if px0 != st.get("cam_x", px0) || py0 != st.get("cam_y", py0) || pz0 != st.get("cam_z", pz0) || yaw0 != st.get("yaw", yaw0) || pitch0 != st.get("pitch", pitch0) || fov0 != st.get("fov", fov0) { st["camera_changed"] = true }
   }
   if gui.collapsing_header("inspect_camera_motion", "Camera motion and projection", false) {
      st["orbit_gain"] = gui.slider_float("inspect_orbit", "Orbit speed", float(st.get("orbit_gain",0.24)), 0.03, 0.8)
      st["pan_gain"] = gui.slider_float("inspect_pan", "Pan speed", float(st.get("pan_gain",1.0)), 0.1, 3.0)
      if gui.button("inspect_nav_reset", "Reset orbit and pan") { st["orbit_gain"] = 0.24 st["pan_gain"] = 1.0 }
      def speed0, sens0, rmb0 = float(st.get("speed", 0.0)), float(st.get("sens", 0.0)), float(st.get("rmb_sens", 0.0))
      def drag0, damp0 = float(st.get("drag", 0.0)), float(st.get("damp", 0.0))
      st["speed"] = gui.slider_float("inspect_cam_speed", "Move Speed", speed0, 20.0, 5000.0)
      st["sens"] = gui.slider_float("inspect_cam_sens", "Look Sensitivity", sens0, 0.01, 0.60)
      st["rmb_sens"] = gui.slider_float("inspect_cam_rmb_sens", "RMB Look Scale", rmb0, 0.05, 1.00)
      st["drag"] = gui.slider_float("inspect_cam_drag", "Velocity Drag", drag0, 0.0, 40.0)
      st["damp"] = gui.slider_float("inspect_cam_damp", "Input Damping", damp0, 1.0, 40.0)
      def next_ortho = gui.checkbox("inspect_projection_ortho", "Orthographic Projection", bool(st.get("is_ortho", false)))
      if next_ortho != bool(st.get("is_ortho", false)) { st["is_ortho"] = next_ortho st["projection_changed"] = true }
      if next_ortho { st["ortho_zoom"] = gui.slider_float("inspect_ortho_zoom", "Ortho Zoom", float(st.get("ortho_zoom", 40.0)), 5.0, 220.0) }
      if speed0 != st.get("speed", speed0) || sens0 != st.get("sens", sens0) || rmb0 != st.get("rmb_sens", rmb0) || drag0 != st.get("drag", drag0) || damp0 != st.get("damp", damp0) { st["camera_changed"] = true }
      if gui.button("inspect_cam_fit", "Fit Scene", 106.0) { return _action(st, "autofit") }
      gui.same_line()
      if gui.button("inspect_cam_stop", "Stop Motion", 118.0) { st["camera_changed"] = true }
   }
   st
}

fn _playback_tab(any state) dict {
   mut st = state
   def scene = st.get("scene", {})
   def clips = scene.get("timeline", {})
   def names = clips.get("names", [])
   if names.len == 0 || !gui.collapsing_header("inspect_view_playback", "Animation", true) { return st }
   if scene.get("physics", {}).get("ragdoll", false) {
      gui.text_colored("Reset physics to edit the pose.", "text_dim")
      return st
   }
   def ids = clips.get("ids")
   def index = int(st.get("anim_idx", 0))
   mut int showing = 0
   while showing < ids.len && int(ids.get(showing)) != index { showing += 1 }
   if showing == ids.len { showing = 0 }
   def selection = gui.combo_box("inspect_clip", "", names, showing, 0.0, 6)
   if selection != showing { st["clip_request"] = ids.get(selection) }
   def t = float(st.get("anim_time", 0.0))
   def duration = float(st.get("anim_duration", 0.0))
   def playing = bool(st.get("anim_enabled", false))
   if duration > 0.0 {
      def at = gui.slider_float("clip_time", "Time   /   " + f"{duration:.2f}" + " s", t, 0.0, duration)
      if _changed_f64(t, at) { st["seek"] = at }
   }
   def scale=gui.scale()
   def wide=gui.remaining_w()>=292.0*scale
   if gui.icon_button("clip_play", icons.icon_sprite(playing ? "pause" : "play"), playing ? "Pause" : "Play", 92.0*scale, 28.0*scale, playing) {
      st["anim_enabled"] = !playing
   }
   gui.same_line()
   if gui.small_button("clip_previous", "-1 f", 56.0*scale) { st["seek"] = timeline.step(t, -1, duration) }
   if wide { gui.same_line() }
   if gui.small_button("clip_next", "+1 f", 56.0*scale) { st["seek"] = timeline.step(t, 1, duration) }
   gui.same_line()
   if gui.small_button("clip_home", "Start", 62.0*scale) { st["seek"] = 0.0 }
   st["anim_speed"] = gui.slider_float("inspect_view_anim_speed", "Speed", float(st.get("anim_speed", 1.0)), 0.0, 4.0)
   st
}

fn _pose_tab(dict st) dict {
   def scene = st.get("scene", {})
   if !scene.contains("gltf_data") { return st }
   if scene.get("physics", {}).get("ragdoll", false) {
      def sim=scene.get("physics")
      def w=sim.get("world",0)
      if w && ik.body(w,5) {
         def x,y,z=ik.look_axis(w,0),ik.look_axis(w,1),ik.look_axis(w,2)
         def weight=ik.look_axis(w,3)
         def xyz=_numeric3("head_aim","Head look target",x,y,z,0.01,0.0,0.0,0.0,axis_drag)
         def blend=gui.slider_float("head_blend","Look weight",weight,0.0,1.0)
         def center=gui.button("head_center","Face forward",126.0*gui.scale())
         gui.same_line()
         def disable=gui.button("head_off","Off",62.0*gui.scale())
         if center || disable || x!=xyz[0] || y!=xyz[1] || z!=xyz[2] || abs(blend-weight)>0.0005 {
            def a=ik.body(w,5)
            def ok=center ? simulation.look(sim,read_f(w,a),read_f(w,a+1),read_f(w,a+2)+1.0,1.0) :
            simulation.look(sim,float(xyz[0]),float(xyz[1]),float(xyz[2]),disable ? 0.0 : blend)
            if ok { st["action"]="physics_pose" }
            else { gui.text_colored("Cannot update the current recording.","warn") }
         }
         _prop("Yaw",f"{ik.look_axis(w,4)*57.29578:.1f}°")
         _prop("Pitch",f"{ik.look_axis(w,5)*57.29578:.1f}°")
      }
      _motor_panel(scene,sim)
      gui.text_colored("Reset physics to edit joints.", "text_dim")
      return st
   }
   mut p = scene.get("pose_layer", {})
   if !p.contains("ids") {
      p = pose.open_skin(scene)
      if !p.contains("ids") { gui.text_colored("No skin in this scene.", "text_dim") return st }
      st["pose_changed"] = true
   }
   def skins = p.get("skins")
   if skins.len > 1 {
      def before = bones.index_of(skins, int(p.get("skin")))
      def next = gui.combo_box("pose_skin","Armature",p.get("names"),before)
      if before != next {
         p = pose.open_skin(scene,int(skins[next]))
         st["pose_changed"] = true
      }
   }
   def ids = p.get("ids")
   def index = bones.index_of(ids,int(p.get("selected")))
   def choice = gui.combo_box("pose_joint","Joint",p.get("labels"),index,0.0,9)
   if choice != index { pose.select_joint(p,int(ids[choice])) }
   p["visible"] = gui.checkbox("pose_draw","Show bones",p.get("visible",true))
   def xyz = pose.angles(p)
   def snapped = bool(st.get("gizmo_snap", false))
   def angle = int(st.get("angle_grid",2))
   def step = _rad_to_deg(grid.increment(1,angle))
   def fields = _numeric3("pose_angles","Local rotation   °",float(xyz[0]),float(xyz[1]),float(xyz[2]),
      snapped ? step : 0.5,-180.0,180.0,_panel_w(st)>=300.0 ? _packed_cell_w(st) : 0.0,snapped ? snap_drag : axis_drag)
   if snapped {
      mut i = 0
      while i < 3 {
         if _changed_f64(xyz[i], fields[i]) { fields[i] = grid.quantize(float(fields[i]), step) }
         i += 1
      }
   }
   def edited = _changed_f64(xyz[0],fields[0]) || _changed_f64(xyz[1],fields[1]) || _changed_f64(xyz[2],fields[2])
   if edited && !p.get("drag",{}).contains("start") && pose.set_angles(p,fields,!p.get("editing",false)) {
      p["editing"] = gui.mouse_down()
      st["pose_changed"] = true
   }
   if !gui.mouse_down() { p["editing"] = false }
   mut axis = int(p.get("axis",2))
   def f64 scale=gui.scale()
   def f64 gap=4.0*scale
   def f64 axis_w=min(44.0*scale,(gui.remaining_w()-2.0*gap)/3.0)
   def bool inline_snap=gui.remaining_w()>=228.0*scale
   if _axis_button("pose_x","X",axis==0,axis_w) { axis = 0 }
   gui.same_line(gap)
   if _axis_button("pose_y","Y",axis==1,axis_w) { axis = 1 }
   gui.same_line(gap)
   if _axis_button("pose_z","Z",axis==2,axis_w) { axis = 2 }
   p["axis"] = axis
   if inline_snap { gui.same_line(gap) }
   st["gizmo_snap"] = _gizmo_button("pose_snap","tool_snap","Snap",snapped,88.0*scale) ? !snapped : snapped
   if snapped { st["angle_grid"] = gui.combo_box("pose_step","Angle",grid.angle_labels,angle) }
   if gui.button("pose_zero","Clear joint",112.0) && pose.set_angles(p,[0.0,0.0,0.0]) { st["pose_changed"] = true }
   gui.same_line()
   if gui.button("pose_clear","Clear pose",112.0) { pose.reset(p) st["pose_changed"] = true }
   if gui.button("pose_undo","Undo",82.0) && pose.history(p,false) { st["pose_changed"] = true }
   gui.same_line()
   if gui.button("pose_redo","Redo",82.0) && pose.history(p,true) { st["pose_changed"] = true }
   gui.text_colored("Pick a joint and drag its ring.", "text_dim")
   gui.text_colored("R rotate · X Y Z lock · Alt R reset", "text_dim")
   _playback_tab(st)
}

fn _transform_tab(any state) dict {
   mut st = state
   if gui.collapsing_header("inspect_view_transform", "Transform gizmo", true) {
      mut mode = int(st.get("gizmo_mode", 0))
      if mode < 0 || mode > 2 { mode = 0 }
      st["blender_keys"] = gui.checkbox("blender_keys","Blender controls",bool(st.get("blender_keys",false)))
      gui.tooltip("G move, R rotate, S scale, Shift Tab snap. Middle drag orbits, Shift pans.")
      def before = mode
      def f64 scale=gui.scale()
      def f64 gap=4.0*scale
      def f64 width=gui.remaining_w()
      def f64 tool_w=min(96.0*scale,(width-2.0*gap)/3.0)
      def bool compact=tool_w<78.0*scale
      if _gizmo_button("inspect_gizmo_move","tool_move","Move",mode==0,tool_w,compact) { mode=0 }
      gui.same_line(gap)
      if _gizmo_button("inspect_gizmo_rotate","tool_rotate","Rotate",mode==1,tool_w,compact) { mode=1 }
      gui.same_line(gap)
      if _gizmo_button("inspect_gizmo_scale","tool_scale","Scale",mode==2,tool_w,compact) { mode=2 }
      st["gizmo_mode"] = mode
      if mode != before { st["gizmo_mode_changed"] = true }
      mut axis = int(st.get("gizmo_axis", 0))
      if axis < 0 || axis > 3 { axis = 0 }
      def axis0 = axis
      def f64 axis_w=min(44.0*scale,(width-3.0*gap)/4.0)
      if _gizmo_button("inspect_axis_free","tool_transform","Free",axis==0,axis_w,true) { axis=0 }
      gui.same_line(gap)
      if _axis_button("inspect_axis_x","X",axis==1,axis_w) { axis=axis==1 ? 0 : 1 }
      gui.same_line(gap)
      if _axis_button("inspect_axis_y","Y",axis==2,axis_w) { axis=axis==2 ? 0 : 2 }
      gui.same_line(gap)
      if _axis_button("inspect_axis_z","Z",axis==3,axis_w) { axis=axis==3 ? 0 : 3 }
      def snap=bool(st.get("gizmo_snap",false))
      def fine=bool(st.get("gizmo_precise",false))
      def ruler=bool(st.get("gizmo_ruler",true))
      st["gizmo_snap"]=_gizmo_button("inspect_snap","tool_snap","Snap",snap,tool_w,compact) ? !snap : snap
      gui.tooltip("Hold Ctrl during a drag to snap temporarily")
      gui.same_line(gap)
      st["gizmo_precise"]=_gizmo_button("inspect_precise","tool_precise","Fine",fine,tool_w,compact) ? !fine : fine
      gui.tooltip("Hold Shift for quarter-speed motion")
      gui.same_line(gap)
      st["gizmo_ruler"]=_gizmo_button("inspect_ruler","tool_ruler","Ruler",ruler,tool_w,compact) ? !ruler : ruler
      if gui.collapsing_header("snap_steps", "Snap increments", snap) {
         def bool across=width>=240.0*scale
         def f64 w=across ? (width-2.0*gap)/3.0 : width
         st["move_grid"] = gui.combo_box("move_grid", "Move", grid.move_labels, int(st.get("move_grid", 2)), w, 7)
         if across { gui.same_line(gap) }
         st["angle_grid"] = gui.combo_box("angle_grid", "Rotate", grid.angle_labels, int(st.get("angle_grid", 2)), w, 6)
         if across { gui.same_line(gap) }
         st["scale_grid"] = gui.combo_box("scale_grid", "Scale", grid.scale_labels, int(st.get("scale_grid", 2)), w, 6)
      }
      st["gizmo_axis"] = axis
      if axis != axis0 { st["gizmo_axis_changed"] = true }
      def sel0 = bool(st.get("scene_selected", false))
      st["scene_selected"] = gui.checkbox("inspect_scene_selected", "Scene selected", sel0)
      if sel0 != bool(st.get("scene_selected", sel0)) { st["selection_changed"] = true }
      def rect0 = bool(st.get("selection_rect", true))
      st["selection_rect"] = gui.checkbox("inspect_selection_bounds", "Bounding box", rect0)
      if rect0 != bool(st.get("selection_rect", rect0)) { st["selection_changed"] = true }
   }
   st
}

fn _viewport_tab(any state) dict {
   mut st = state
   if gui.collapsing_header("inspect_viewport_flags", "Viewport Flags", false) {
      st["stats"] = gui.checkbox("inspect_stats", "Performance HUD   F3", bool(st.get("stats", false)))
      def wire0 = bool(st.get("wire", false))
      st["wire"] = gui.checkbox("inspect_wire", "Wireframe", wire0)
      if wire0 != bool(st.get("wire", wire0)) { st["wire_changed"] = true }
      st["show_scene"] = gui.checkbox("inspect_show_scene", "Draw Loaded Scene", bool(st.get("show_scene", false)))
      def cursor0 = bool(st.get("cursor_lock", false))
      st["cursor_lock"] = gui.checkbox("inspect_cursor_lock", "Cursor Lock For Free Look", cursor0)
      if cursor0 != bool(st.get("cursor_lock", cursor0)) { st["cursor_changed"] = true }
   }
   if gui.collapsing_header("inspect_viewport_style", "Viewport Style", false) {
      def bg0 = colorpicker.rgba(st.get("bg", [0, 0, 0, 1]), [0, 0, 0, 1])
      st["bg"] = colorpicker.edit4("inspect_clear_color", "Clear Color", bg0, [0, 0, 0, 1])
      if colorpicker.changed(bg0, st.get("bg", bg0)) { st["bg_changed"] = true }
      def scale0 = float(st.get("gui_scale", 1.0))
      st["gui_scale"] = gui.slider_float("inspect_ui_scale", "UI Scale", scale0, 0.75, 3.00)
      if ui_app.app_absf(scale0 - float(st.get("gui_scale", scale0))) > 0.001 { st["scale_changed"] = true }
      gui.set_scale(float(st.get("gui_scale", scale0)))
      st["layout_gap"] = float(gui.slider_int("inspect_layout_gap", "Layout Gap", int(st.get("layout_gap", 0.0)), 0, 32))
      st["workspace_grid"] = gui.slider_float("inspect_grid_cell", "Grid Cell", float(st.get("workspace_grid", 24.0)), 8.0, 96.0)
      st["workspace_major"] = gui.slider_int("inspect_grid_major", "Grid Major Step", int(st.get("workspace_major", 4)), 2, 10)
   }
   st
}

fn _env_controls(any state, str header_id, str combo_id, str sky_id, str load_id, str off_id, str title, bool include_scene, int mat_mask=0) dict {
   mut st = state
   if gui.collapsing_header(header_id, title, false) {
      def env0 = int(st.get("env_mode", 0))
      st["env_mode"] = gui.combo_box(combo_id, "Environment Mode", st.get("env_items", []), env0, 0.0, 5)
      if int(st.get("env_mode", env0)) == 3 && (env0 != 3 || int(st.get("skybox_tex", -1)) < 0) { st["action"] = "ensure_skybox" }
      def sky0 = bool(st.get("skybox_enabled", false))
      st["skybox_enabled"] = gui.checkbox(sky_id, "Draw Skybox Background", sky0)
      if bool(st.get("skybox_enabled", sky0)) && (!sky0 || int(st.get("skybox_tex", -1)) < 0) { st["action"] = "ensure_skybox" }
      if gui.button(load_id, "Load / Build Env", 142.0) { st["action"] = "load_skybox" }
      gui.same_line()
      if gui.button(off_id, "Lighting Off", 112.0) { st["env_mode"] = 4 st["action"] = "lighting_off" }
      _prop("Sky tex", int(st.get("skybox_tex", -1)))
      _prop("Sky spec", int(st.get("skybox_spec_tex", -1)))
      _prop("Studio tex", int(st.get("compare_env_tex", -1)))
      _prop("Neutral tex", int(st.get("neutral_env_tex", -1)))
      if include_scene {
         _prop_bool("Scene env sensitive", bool(st.get("scene_env_sensitive", false)))
         _prop("Optical need", (band(mat_mask, 128 | 256 | 512 | 4096 | 8192 | 32768 | 65536) != 0) ? "yes" : "no")
      }
   }
   st
}

fn _studio_controls(dict st) {
   def backend = str.lower(to_str(st.get("backend", "")))
   if backend != "vk" && backend != "vulkan" { return }
   if gui.collapsing_header("inspect_studio", "Lighting and shading", false) {
      def view = gui.combo_box("studio_view", "Shading", lighting.VIEWS, lighting.display, 0.0, 5)
      def curve = gui.combo_box("studio_curve", "Tone map", lighting.TONES, lighting.tone, 0.0, 3)
      def ev = gui.slider_float("studio_ev", "Exposure EV", lighting.exposure, -8.0, 8.0)
      def sky = gui.checkbox("studio_overcast", "Overcast environment", lighting.overcast)
      if lighting.set_overcast(sky) { st["lighting_changed"] = true }
      def reflect = gui.checkbox("studio_ssr", "Screen-space reflections", lighting.reflections)
      if lighting.set_reflections(reflect) { st["lighting_changed"] = true }
      def shadow = gui.checkbox("studio_shadows", "Directional shadows", lighting.shadows)
      if shadow {
         def diameter=gui.slider_float("studio_sun_diameter","Sun diameter (°)",lighting.sun_diameter,0.0,12.0)
         if lighting.set_sun_diameter(diameter) { st["lighting_changed"]=true }
      }
      def ao = gui.slider_float("studio_ao", "Horizon AO", lighting.contact, 0.0, 3.0)
      def bounce = gui.slider_float("studio_gi", "Indirect light", lighting.indirect, 0.0, 2.0)
      def radius = gui.slider_float("studio_radius", "Screen light radius", lighting.radius, 0.02, 1.0)
      if lighting.set_indirect(bounce,radius) { st["lighting_changed"] = true }
      def glow = gui.slider_float("studio_bloom", "Emissive bloom", lighting.bloom, 0.0, 2.0)
      def custom = gui.checkbox("studio_sun", "Override sun", lighting.override_sun)
      def az = gui.slider_float("studio_azimuth", "Azimuth", lighting.azimuth, -180.0, 180.0)
      def el = gui.slider_float("studio_elevation", "Elevation", lighting.elevation, 0.0, 90.0)
      def energy = gui.slider_float("studio_energy", "Sun intensity", lighting.intensity, 0.0, 25.0)
      def color = gui.color_edit4("studio_color", "Sun color", [lighting.red,lighting.green,lighting.blue,1.0])
      def changed = lighting.set_surface(view, curve, ev, shadow, ao, glow)
      def sun_changed = lighting.set_sun(custom, az, el, energy, float(color[0]), float(color[1]), float(color[2]))
      if changed || sun_changed { st["lighting_changed"] = true }
   }
}

fn _env_tab(any state) dict {
   mut st = state
   st = _env_controls(st, "inspect_env_mode", "inspect_env_mode_combo", "inspect_skybox_draw", "inspect_env_load", "inspect_env_off", "Environment / Cubemap", true, int(st.get("mat_mask", 0)))
   if gui.collapsing_header("inspect_env_policy", "Scene Policy", false) {
      _prop_bool("Prefers studio", bool(st.get("pref_studio", false)))
      _prop_bool("Prefers neutral", bool(st.get("pref_neutral", false)))
      _prop_bool("Reflection compare", bool(st.get("pref_reflect", false)))
      _prop_bool("Visible compare", bool(st.get("pref_visible", false)))
      _prop_bool("Optical spec", bool(st.get("pref_optical", false)))
   }
   st
}

fn _view_env_tab(any state) dict {
   _studio_controls(state)
   mut st = _object_transform_tab(state)
   st = _playback_tab(st)
   st = _transform_tab(st)
   st = _camera_tab(st)
   st = _viewport_tab(st)
   st = _env_tab(st)
   _settings_tab(st)
}

fn _settings_tab(any state) dict {
   mut st = state
   if gui.collapsing_header("inspect_settings_renderer", "Renderer Startup", false) {
      def msaa_idx0 = ui_app.app_msaa_index(int(st.get("msaa", 1)))
      def msaa_idx1 = gui.combo_box("inspect_settings_msaa", "MSAA", st.get("msaa_items", []), msaa_idx0, 0.0, 4)
      st["msaa"] = ui_app.app_msaa_samples(msaa_idx1)
      st["vsync"] = gui.checkbox("inspect_settings_vsync", "VSync on next window init", bool(st.get("vsync", false)))
      st["filter_linear"] = gui.checkbox("inspect_settings_filter", "Default linear texture filter", bool(st.get("filter_linear", false)))
      _prop("Backend", st.get("backend", ""))
      _prop("NYTRIX_FAST", ui_profile.env_trim_cached("NYTRIX_FAST"))
   }
   st = _env_controls(st, "inspect_settings_ibl", "inspect_settings_env_mode", "inspect_settings_skybox", "inspect_settings_env_load", "inspect_settings_lighting_off", "IBL / Cubemap", false, 0)
   if gui.collapsing_header("inspect_settings_ui", "UI / Fonts / DPI", false) {
      def scale0 = float(st.get("gui_scale", 1.0))
      def gap0 = float(st.get("layout_gap", 0.0))
      st["gui_scale"] = gui.slider_float("inspect_settings_ui_scale", "UI Scale", scale0, 0.75, 3.00)
      gui.set_scale(float(st.get("gui_scale", scale0)))
      st["layout_gap"] = float(gui.slider_int("inspect_settings_layout_gap", "Layout Gap", int(gap0), 0, 22))
      if ui_app.app_absf(gap0 - float(st.get("layout_gap", gap0))) > 0.001 || ui_app.app_absf(scale0 - float(st.get("gui_scale", scale0))) > 0.001 { st["layout_changed"] = true }
      _prop("DPI scale", f"{float(st.get('dpi_scale', 1.0)):.2f}")
      _prop("Body font", "maplemono.ttf")
      _prop("Title font", "maplemono.ttf")
      _prop("Font filtering", "linear / smooth")
   }
   if gui.collapsing_header("inspect_settings_texture", "Texture / Cache", false) {
      _prop("NY_TEX_MIPS", ui_profile.env_trim_cached("NY_TEX_MIPS"))
      _prop("NY_TEX_CACHE", ui_profile.env_trim_cached("NY_TEX_CACHE"))
   }
   st
}

fn _renderer_tab(any state) dict {
   mut st = state
   def rs = st.get("renderer", dict(0))
   if bool(st.get("has_scene",false)) && gui.collapsing_header("inspect_batches","Scene batches",false) {
      def scene=st.get("scene",{})
      _prop("Source",st.get("selected_path",""))
      _prop("Optical start",int(scene.get("gpu_optical_start",0)))
      _prop("Blend start",int(scene.get("gpu_blend_start",0)))
   }
   if gui.collapsing_header("inspect_renderer_stats", "Renderer Counters", true) {
      _prop("Backend", rs.get("backend", st.get("backend", "")))
      _props_int_dict(rs, COUNTER_PROPS)
      _prop("Hotspot", _txt(st.get("renderer_hotspot", ""), "steady"))
   }
   if gui.collapsing_header("inspect_renderer_timing", "Timing", true) {
      _prop("Frame", f"{_num(st.get('last_frame_ms', 0.0)):.3f} ms")
      _prop("Update", f"{_num(st.get('last_update_ms', 0.0)):.3f} ms")
      _prop("World", f"{_num(st.get('last_world_ms', 0.0)):.3f} ms")
      _prop("Draw", f"{_num(st.get('last_draw_ms', 0.0)):.3f} ms")
      _prop("UI", f"{_num(st.get('last_ui_ms', 0.0)):.3f} ms")
      gui.progress_bar("inspect_frame_budget", clamp(_num(st.get("last_frame_ms", 0.0)) / 16.667, 0.0, 1.0), "Frame budget")
      if scopes.size>0 {
         mut sum,peak=0.0,0.0
         mut i=0
         while i<scopes.size {
            def sample=scopes.read(0,i)
            sum+=sample peak=max(peak,sample)
            i+=1
         }
         def avg=sum/float(scopes.size)
         _prop("Mean",f"{avg:.2f} ms")
         _prop("Peak",f"{peak:.2f} ms")
      }
   }
   st
}

fn _diag_tab(any state) dict {
   mut st = state
   if gui.collapsing_header("inspect_diag_runtime", "Runtime Diagnostics", true) {
      _prop("Hovered", _txt(gui.hovered_id(), "idle"))
      _prop("Active", _txt(gui.active_id(), "idle"))
      _prop("Focused", _txt(gui.focused_id(), "idle"))
      _prop("Window", to_str(_intv(st.get("win_w", 0.0))) + "x" + to_str(_intv(st.get("win_h", 0.0))))
      _prop("Terminal", bool(st.get("term_open", false)) ? "open" : "closed")
      _prop("Last dump", _txt(st.get("last_dump", ""), ""))
      if gui.button("inspect_diag_probe", "Probe", 94.0) { return _action(st, "probe") }
      gui.same_line()
      if gui.button("inspect_diag_retile", "Retile", 94.0) { return _action(st, "retile") }
   }
   if gui.collapsing_header("inspect_diag_backends", "Backends", false) {
      _prop("Window backend", st.get("window_backend", ""))
      _prop("Render backend", st.get("backend", ""))
   }
   st
}

fn _render_diag_tab(any state) dict {
   detail.panel()
   preview.panel()
   mut st = _renderer_tab(state)
   _diag_tab(st)
}

fn _body_controls(dict st, dict scene) dict {
   def nodes = scene.get("gltf_data", {}).get("gltf", {}).get("nodes", [])
   def copies = scene.get("copies", [])
   mut idx = int(st.get("selected_node", -1))
   if copies.len > 0 {
      mut labels = ["Outliner selection"]
      for row in copies { labels = labels.append("Copy " + to_str(row.get("id"))) }
      def target = gui.combo_box("body_instance", "Target", labels, int(scene.get("instance", 0)))
      scene["instance"] = target
      if target > 0 { idx = int(copies.get(target-1).get("id")) }
   }
   if idx < 0 { gui.text("Select a mesh in Hierarchy.") return st }
   def source = idx < nodes.len ? idx : int(copies.get(idx-nodes.len, {}).get("source", -1))
   def node = nodes.get(source, {})
   if !node.contains("mesh") || node.contains("skin") { gui.text("Choose a rigid mesh node.") return st }
   gui.text(to_str(node.get("name", "Mesh")) + "  #" + to_str(idx))
   if !scene.contains("node_drafts") { scene["node_drafts"] = {} }
   def drafts = scene.get("node_drafts")
   def current = scene.get("physics_edits", {}).get(idx, {})
   if !is_dict(drafts.get(idx,0)) { drafts[idx] = dict_clone(current) }
   def spec = drafts.get(idx)
   def mode = gui.combo_box("body_mode", "Motion", ["Static", "Dynamic", "Kinematic"], int(spec.get("mode", instances.base_mode(node))))
   spec["mode"] = mode
   if mode != 0 {
      def shapes = ["auto", "hull", "sdf"]
      def shape = to_str(spec.get("shape", "auto"))
      def next = gui.combo_box("body_shape", "Collider", ["Auto", "Convex hull", "Concave SDF"], shape == "hull" ? 1 : shape == "sdf" ? 2 : 0)
      spec["shape"] = shapes.get(next)
      if mode == 1 { spec["mass"] = gui.slider_float("body_mass", "Mass", float(spec.get("mass", 1.0)), 0.05, 40.0) }
      spec["friction"] = gui.slider_float("body_mu", "Friction", float(spec.get("friction", 0.65)), 0.0, 1.5)
      spec["bounce"] = gui.slider_float("body_e", "Restitution", float(spec.get("bounce", 0.0)), 0.0, 1.0)
      spec["sensor"] = gui.checkbox("body_sensor", "Sensor", bool(spec.get("sensor", false)))
   } else { gui.text("Static triangle BVH") }
   if gui.collapsing_header("instance_transform", "Node offset", false) {
      spec["local"] = gui.combo_box("node_space", "Space", ["World", "Local"], spec.get("local", false) ? 1 : 0) == 1
      for axis in ["x","y","z"] {
         spec[axis] = gui.slider_float("node_"+axis, axis, float(spec.get(axis, 0.0)), -5.0, 5.0)
      }
      spec["scale"] = gui.slider_float("node_scale", "Scale", float(spec.get("scale", 1.0)), 0.1, 4.0)
      for angle in ["pitch", "yaw", "roll"] {
         spec[angle] = gui.slider_float("node_"+angle, angle, float(spec.get(angle, 0.0)), -180.0, 180.0)
      }
   }
   mut cmd = ""
   if gui.button("node_apply", "Apply", 74.0) { cmd = "apply" }
   gui.same_line()
   if gui.button("node_spawn", "Duplicate", 92.0) { cmd = "spawn" }
   gui.same_line()
   def hidden = bool(current.get("hidden", false))
   if gui.button("node_hide", hidden ? "Show" : "Hide", 64.0) { cmd = hidden ? "show" : "hide" }
   if cmd.len == 0 { return st }
   st["edit_node"] = idx
   st["body_config"] = spec
   st["node_action"] = cmd
   _action(st, "body_edit")
}

def list reactions=["Automatic","Balance","Stumble","Step recovery","Brace","Catch fall","Grab","Flail","Fall","Get up"]

fn _motor_panel(dict scene,dict sim) {
   def w=sim.get("world",0)
   if !w || !ik.body(w,0) { return }
   def reactive=sim.get("react",false)
   if reactive { _prop("Response",reaction.states[reaction.mode(w)]) }
   if reactive {
      def old=int(read_f(w,58))
      def next=gui.combo_box("reaction_mode","Override",reactions,old,0.0,9)
      if next!=old { _ = simulation.command(scene,"override",next-1) }
      def grip=read_f(w,59)>0.0
      if gui.button("sim_grab",grip ? "Release hand" : "Pin left hand",134.0) { _ = simulation.command(scene,grip ? "release" : "grab") }
   }
   if sim.get("recording",false) {
      gui.text_colored("Set targets before starting a recording.","text_dim")
      return
   }
   if !gui.collapsing_header("ik_settings","Full-body IK",false) { return }
   def before=read_f(w,54)
   def gain=gui.slider_float("ik_gain","Motor gain",before,0.0,1.0)
   def grounding=gui.slider_float("ik_ground","Ground feet",float(sim.get("grounding",1.0)),0.0,1.0)
   if gain!=before || (gain>0.0 && grounding!=read_f(w,55)) {
      sim["grounding"]=grounding
      sim["drive"]=false sim["react"]=false
      _ = ik.enable(w,gain,grounding)
   }
   if gain<=0.0 { gui.text_colored("Raise motor gain to drive targets.","text_dim") return }
   def slot=gui.combo_box("ik_target","Effector",ik.labels,int(sim.get("effector",1)),0.0,6)
   sim["effector"]=slot
   def a=ik.body(w,slot)
   if !a { gui.text_colored("No matching bone in this skin.","warn") return }
   def j=30+slot*4
   def x,y,z=read_f(w,j),read_f(w,j+1),read_f(w,j+2)
   def pos=_numeric3("effector_"+to_str(slot),"World target",x,y,z,0.005,0.0,0.0,100.0,axis_drag)
   def weight=gui.slider_float("ik_weight","Weight",read_f(w,j+3),0.0,1.0)
   if gui.button("ik_current","Use current pose",154.0) {
      _ = ik.target(w,slot,read_f(w,a),read_f(w,a+1),read_f(w,a+2),weight)
   } elif weight!=read_f(w,j+3) || x!=pos[0] || y!=pos[1] || z!=pos[2] {
      _ = ik.target(w,slot,pos[0],pos[1],pos[2],weight)
   }
}

fn _physics_tab(dict st) dict {
   def scene = st.get("scene", {})
   def sim = scene.get("physics", {})
   if !scene.contains("gltf_data") {
      gui.text("Load a glTF scene to simulate.")
      return st
   }
   mut cmd = ""
   if gui.button("sim_run", sim.get("playing", false) ? "Pause" : "Play", 74.0) { cmd = "toggle" }
   gui.same_line()
   if gui.button("sim_one", "Step", 64.0) { cmd = "step" }
   gui.same_line()
   if sim.get("edit_world",0) {
      if gui.button("sim_stop","Stop",72.0) { cmd="stop" }
   } elif gui.button("sim_clear","Reset",72.0) { cmd="reset" }
   if sim.get("world",0) {
      def rate=gui.combo_box("sim_speed","Playback speed",["1×","1/2×","1/4×","1/8×","1/16×"],int(sim.get("speed_index",0)))
      sim["speed_index"]=rate
      sim["rate"]=1.0/float(1<<rate)
   }
   _prop("Tick", sim.get("frame", 0))
   _prop("Physics ms", f"{float(sim.get('ms', 0.0)):.2f}")
   _prop("Active / asleep", to_str(sim.get("active", 0)) + " / " + to_str(sim.get("sleeping", 0)))
   _prop("Contacts", to_str(sim.get("contacts", 0)))
   if sim.contains("error") { gui.text(to_str(sim.get("error"))) }
   if gui.button("sim_record", sim.get("recording", false) ? "Restart tape" : "Record", 110.0) { cmd = "record" }
   if sim.get("tape", 0) {
      gui.same_line()
      if gui.button("sim_replay", "Replay", 92.0) { cmd = "replay" }
   }
   if int(scene.get("skin_count", 0)) > 0 {
      if gui.button("sim_rig", "Drop rig", 110.0) { cmd = "ragdoll" }
      if sim.get("ragdoll", false) {
         gui.same_line()
         def on = bool(sim.get("drive", false))
         if gui.checkbox("sim_drive", "Pose drive", on) != on { cmd = "drive" }
         if sim.get("has_torso", false) {
            def active = bool(sim.get("react", false))
            if gui.checkbox("sim_react", "Reactive pose", active) != active { cmd = "react" }
            gui.same_line()
            if gui.button("sim_nudge", "Nudge", 72.0) { cmd = "nudge" }
            if gui.button("sim_push","Push",64.0) { cmd="push" }
            gui.same_line()
            if gui.button("sim_impact","Impact",72.0) { cmd="impact" }
            gui.same_line()
            if gui.button("sim_drop","Drop",64.0) { cmd="drop" }
            _motor_panel(scene,sim)
            if active { _prop("Brace", f"{float(sim.get('brace', 0.0)) * 100.0:.0f}%") }
         }
      }
   }
   def walk = bool(sim.get("walk", false))
   if gui.checkbox("sim_walk", "Walk camera", walk) != walk { cmd = walk ? "fly" : "walk" }
   def view = int(sim.get("debug", 0))
   def next = gui.combo_box("sim_debug", "Display", ["Off", "Colliders", "BVH / SDF"], view)
   if next != view { cmd = next == 0 ? "hide" : next == 1 ? "colliders" : "bvh" }
   if cmd.len > 0 {
      st["physics_cmd"] = cmd
      return _action(st, "physics")
   }
   _body_controls(st, scene)
}

fn _shots_tab(any state) dict {
   mut st = state
   def book = st.get("shots", {})
   def scenes = book.get("scenes", [])
   if scenes.len > 1 {
      def scene = int(book.get("scene", 0))
      def next_scene = gui.combo_box("inspect_scene_index", "glTF scene", scenes, scene, 0.0, 7)
      if next_scene != scene {
         st["scene_idx"] = next_scene
         return _action(st, "subscene")
      }
   }
   if bool(st.get("has_scene", false)) && gui.button("inspect_save_camera", "Save camera copy", 162.0) {
      return _action(st, "save_camera")
   }
   def names = book.get("names", [])
   if names.len == 0 {
      gui.text("No saved cameras in this scene.")
      if gui.button("inspect_shots_fit", "Frame scene", 134.0) { return _action(st, "autofit") }
      return st
   }
   def idx = int(st.get("shot", -1))
   mut chosen = -1
   if gui.button("shot_prev", "Previous", 86.0) { chosen = shots.resolve(book, idx, "prev") }
   gui.same_line()
   if gui.button("shot_next", "Next", 62.0) { chosen = shots.resolve(book, idx, "next") }
   if idx >= 0 {
      gui.same_line()
      if gui.button("shot_reset", "Recall", 72.0) { chosen = idx }
   }
   gui.text_colored(to_str(names.len) + " saved views", "text_dim")
   def target = wayfinding.draw(book, idx)
   if target >= 0 || chosen >= 0 {
      st["shot"] = target >= 0 ? target : chosen
      return _action(st, "shot")
   }
   st
}

fn compact_tabs(f64 width,f64 scale,int count) bool {
   ;; Allow the longest label, Render, 46 logical pixels plus two 6 px insets.
   count<=0 || width<58.0*scale*float(count)
}

fn draw_body(any state) dict {
   "Draws the inspector body and returns updated state plus an optional action."
   mut st = is_dict(state) ? state : dict(0)
   st["action"] = ""
   def tabs=st.get("tab_items",TAB_ITEMS)
   def current=int(st.get("tab",0))
   if compact_tabs(gui.remaining_w(),gui.scale(),tabs.len) {
      st["tab"]=gui.combo_box("inspector_section","",tabs,current,0.0,7)
   } else { st["tab"]=gui.tab_strip("inspector_tabs",tabs,current,0.0,30.0*gui.scale()) }
   match int(st.get("tab", 0)) {
      0 -> { return _scene_tab(st) }
      1 -> { return _view_env_tab(st) }
      3 -> { return _shots_tab(st) }
      4 -> { return _physics_tab(st) }
      5 -> { return _pose_tab(st) }
      6 -> { return mesh_tool.panel(st) }
      _ -> { return _render_diag_tab(st) }
   }
}

#main {
   def out = draw_body({"tab": 0, "tab_items": TAB_ITEMS, "renderer": {"draws": 2}})
   assert(is_dict(out) && int(out.get("tab", -1)) >= 0, "viewer inspector body")
   print("✓ viewer inspector self-test passed")
}
