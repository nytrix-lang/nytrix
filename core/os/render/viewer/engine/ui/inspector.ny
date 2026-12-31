;; Keywords: engine inspector properties transform material os ui render viewer scene
;; Inspector UI helpers for transforms, materials, camera, and view settings.
;; References:
;; - core.os.render.viewer.engine.state
;; - core.os.render.viewer.graphics.scene
module core.os.render.viewer.engine.ui.inspector(TAB_ITEMS, COUNTER_PROPS, draw_body, compact_tabs, scene_context, camera_context, material_context)
use core
use core.os.render.viewer.engine.ui.inspector_it as it
use core.os.render.viewer.engine.world.exhibits.suite as suite
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.meshlets as meshlets
use core.os.render.viewer.engine.world.player.practice as tuning
use core.os.render.viewer.graphics.environment.weather as weather
use core.os.render.viewer.engine.editor.preview as preview
use core.os.render.viewer.engine.editor.inspect.distance as detail
use core.os.render.viewer.graphics.geometry.snapping as grid
use core.os.render.viewer.graphics.geometry.pose as pose
use core.os.render.viewer.engine.editor.inspect.bones as bones
use core.os.render.viewer.engine.editor.inspect.mesh as mesh_tool
use core.os.render.viewer.engine.editor.inspect.finishes as finishes
use core.os.render.viewer.engine.editor.inspect.material_clipboard as material_clipboard
use core.os.render.viewer.engine.editor.timeline as timeline
use core.os.render.viewer.engine.editor.wayfinding as wayfinding
use core.os.render.viewer.engine.editor.inspect.visibility as visibility
use core.os.render.viewer.engine.ui.hierarchy as hierarchy
use core.os.render.viewer.engine.shots as shots
use core.math.physics.instances as instances
use core.math.physics.ik as ik
use core.math.physics.reaction as reaction
use core.os.render.viewer.engine.world.parts.physics as simulation
use core.math.physics.bvh (read_f)
use core.os.render.viewer.engine.editor.scope as scopes
use core.os.render.window.input as key
use core.str as str
use core.math (abs, clamp, max, min)
use core.os.render.viewer.base.host.app as ui_app
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.gui (_text_focus_id)
use core.os.render.viewer.apps.editor.ui.colorpicker as colorpicker
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render.viewer.base.shared as render_shared
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.viewer.graphics.environment.daylight as daylight
use core.os.render.viewer.engine.ui.options as options
use core.os.render.viewer.engine.ui.environs as environs
use core.os.render.viewer.engine.ui.looks as looks
use core.os.render.viewer.engine.ui.debugviews as debugviews
use core.os.render.backend.vk.effects.fxaa as fxaa
use core.os.render.backend.vk.effects.temporal as taa

def list TAB_ITEMS = ["Scene", "View", "Render", "Cam", "Phys", "Pose", "Mesh", "Global"]
def list COUNTER_PROPS = [
   ["Triangles", "triangles"], ["Draws", "draws"], ["Dynamic draws", "dynamic_draws"], ["Static draws", "static_draws"],
   ["Indexed draws", "indexed_draws"], ["Flushes", "flushes"], ["Pipeline binds", "pipeline_binds"],
   ["Descriptor binds", "descriptor_binds"], ["Submitted vertices", "submitted_vertices"]
]

def list ALPHA_MODE_ITEMS = ["OPAQUE", "MASK", "BLEND"]

;; Only set while submitting the Studio component stack. Disclosure state
;; remains in GUI widget state, scoped to the inspector window.
mut str _reveal_group = ""
mut f64 _reveal_y = -1.0
mut dict _studio_defaults = {}
mut dict _material_clipboard = {}

fn _request_component_focus(str id) {
   ;; These are disclosures and selectors, not text fields. Preserve the
   ;; toolkit's pending navigation request without capturing text events.
   gui.request_focus(id)
   _text_focus_id=""
}

fn _bool_text(any v) str { _tr(bool(v) ? "on" : "off") }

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

fn _tr(str label) str {
   if ui_profile.env_trim_cached("NY_UI_LANG")!="it" { return label }
   it.translate(label)
}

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
   gui.property_row("prop_" + _safe_id(label), _tr(to_str(label)), _prop_value(value), tone)
}

fn _prop_bool(any label, any value) any {
   _prop(label, _bool_text(value), bool(value) ? "text" : "text_dim")
}

fn _context_row(str label, any value, any tone=0) {
   ;; A flexible value column leaves room for authored names even at the
   ;; narrowest dock width. The full value remains available in the tooltip.
   def z=gui.scale()
   gui.layout_row([0.38,0.0],4.0*z)
   gui.text_colored(_tr(label),"text_dim")
   if is_str(tone) || is_list(tone) { gui.text_colored(to_str(value),tone) }
   else { gui.text(to_str(value)) }
   gui.tooltip(_tr(label)+": "+to_str(value))
}

fn _scene_prop(bool compact,any label,any value,any tone=0) {
   if compact { _context_row(to_str(label),_prop_value(value),tone) }
   else { _prop(label,value,tone) }
}

fn _group_header(str id,str label,bool default_open,bool compact,bool force_open=false) bool {
   if !compact { return gui.collapsing_header(id,_tr(label),default_open,nil,force_open) }
   ;; Use a size/context-sensitive fallback only when this disclosure has
   ;; no stored user choice. Never force it open just because it is primary.
   def reveal=id==_reveal_group
   def open=gui.collapsing_header(id,_tr(label),bool(_studio_defaults.get(id,false)),nil,force_open || reveal)
   if reveal {
      def r=gui.last_item_rect()
      _reveal_y=float(r[1])-gui._current_body_y_cache
   }
   open
}

fn _studio_category(str id,str label,bool default_open=false,bool force_open=false) bool {
   ;; Category bands are distinct from component disclosures. Indentation
   ;; beneath them expresses the hierarchy without changing any widget ID.
   ;; A filled band with a short accent mark; an accent outline is reserved for
   ;; focus, and four of them at once read as four focused controls.
   def style={"active":{"background":gui.theme_color("surface"),"text":gui.theme_color("text")},
      "hovered":{"background":gui.theme_color("surface_hover"),"text":gui.theme_color("text")},
      "pressed":{"background":gui.theme_color("surface_active"),"text":gui.theme_color("text")}}
   def reveal=id==_reveal_group
   def open=gui.collapsing_header(id,_tr(label),bool(_studio_defaults.get(id,default_open)),style,force_open || reveal)
   def list band=gui.last_item_rect()
   gui.paint_rect(float(band[0]),float(band[1]),2.0*gui.scale(),float(band[3]),gui.theme_color("accent"))
   if reveal {
      def r=gui.last_item_rect()
      _reveal_y=float(r[1])-gui._current_body_y_cache
   }
   open
}

fn _studio_default_groups(dict st,dict context) dict {
   ;; Measure the dock's body before indentation and independent of scroll
   ;; position. On narrow docks the axes require nine stacked fields;
   ;; opening them automatically would obscure every other category.
   def scale=max(0.01,gui.scale())
   def width=gui.remaining_w()/scale
   def win=gui._current_window_state()
   def height=float(is_dict(win) ? win.get("body_h",0.0) : 0.0)/scale
   def loaded=bool(st.get("has_scene",false))
   def camera=context.get("camera",{}).len>0
   def primary=width>=196.0 && height>=440.0
   def materials=primary && height>=560.0 && loaded && !camera
   def overview=primary && (height>=650.0 || !loaded)
   def environment=overview && (height>=700.0 || !loaded)
   def exposure=overview && (height>=780.0 || !loaded)
   {"inspect_object_transform":primary && loaded && !camera,
      "inspect_scene_material":materials,
      "inspect_selected_camera":primary && camera,
      "inspect_world":overview,"inspect_lighting":environment,
      "inspect_rendering":overview,"inspect_studio":exposure,
      "inspect_global":int(st.get("tab",0))==7,
      "inspect_editing_tools":overview}
}

fn _studio_category_caption(str id,str title,str summary,bool force_open=false) str {
   def opened=gui._state_get_bool(gui._wid(id)+"#header",bool(_studio_defaults.get(id,false)))
   ;; A folded category still communicates useful current state, including
   ;; on a tiny panel. An expanded one shows the full category title.
   opened || force_open || id==_reveal_group || summary.len==0 ? title : summary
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

fn _numeric3(str idp, str title, f64 x, f64 y, f64 z, f64 speed, f64 lo, f64 hi, f64 w, any drag, bool qualified=false) list {
   if qualified && gui.dense() && gui.remaining_w()>=178.0*gui.scale() {
      def scale=gui.scale()
      def values=[x,y,z]
      def font=gui._numeric_font(gui._font_body())
      mut value_w=gui._text_fit_width(font,"-99.000")
      mut bool large=false
      for value in values { value_w=max(value_w,gui._text_fit_width(font,gui._fmt_fixed(float(value),3))) }
      def cell_w=value_w+21.0*scale
      def label_w=max(54.0*scale,gui._text_fit_width(gui._font_body(),title)+2.0)
      def row_w=gui.remaining_w()
      if font<=0 || row_w>=3.0*cell_w+4.0*scale {
         def show_inline=row_w>=244.0*scale && (font<=0 || row_w>=label_w+3.0*cell_w+6.0*scale)
         if show_inline { gui.layout_row([label_w,0.0,0.0,0.0],2.0*scale) }
         if show_inline { gui.text_cell(title) } else { gui.text_colored(title,"text_dim") }
         if !show_inline { gui.layout_row([0.0,0.0,0.0],2.0*scale) }
         return _axis_fields(idp,title,values,speed,lo,hi,drag)
      }
   }
   if !qualified { gui.text_colored(title,"text_dim") }
   def across=!(qualified && gui.dense()) && gui.remaining_w()>=246.0*gui.scale()
   def gap=4.0*gui.scale()
   def cell=across ? (gui.remaining_w()-2.0*gap)/3.0 : gui.remaining_w()
   mut list out=[]
   def axes=["X","Y","Z"]
   def values=[x,y,z]
   for i in range(3) {
      if i>0 && across { gui.same_line(gap) }
      def label=qualified ? title+" "+axes[i] : axes[i]
      out=out.append(gui.drag_float(idp+"_"+str.lower(axes[i]),label,float(values[i]),speed,lo,hi,3,cell,drag))
      gui.tooltip(_tr("Drag to adjust or double-click to type a value"))
   }
   out
}

;; Axis options are read-only. Reuse the same three styles at each snap speed.
fn _axis_styles(dict drag) list {
   mut out=[]
   for label in ["X","Y","Z"] {
      def style=clone(drag)
      style["axis_label"]=label
      out=out.append(style)
   }
   out
}

mut list _transform_styles=[]

fn _axis_fields(str idp,str title,list values,f64 speed,f64 lo,f64 hi,any drag) list {
   mut list out=[]
   def axes=["X","Y","Z"]
   def step=float(drag.get("pixels_per_step",0.0))
   if _transform_styles.len==0 {
      _transform_styles=[_axis_styles(axis_drag),_axis_styles(snap_drag),_axis_styles(fine_snap_drag)]
   }
   def styles=_transform_styles[step==0.0 ? 0 : (step==10.0 ? 1 : 2)]
   for i in range(3) {
      def style=styles[i]
      def label=title+" "+axes[i]
      def next=gui.drag_float(idp+"_"+str.lower(axes[i]),label,float(values[i]),speed,lo,hi,3,0.0,style)
      out=out.append(next)
      if gui.item_hovered() { gui.tooltip(label+" · "+_tr("Drag or double-click to type")) }
   }
   out
}

fn _transform_row(str idp,str caption,list values,f64 speed,f64 lo,f64 hi,any drag,int field_mode,f64 label_w) list {
   def gap=2.0*gui.scale()
   def title=_tr(caption)
   if field_mode==2 {
      gui.layout_row([label_w,0.0,0.0,0.0],gap)
      def short=caption=="Position" ? "Pos" : (title=="Rot (°)" ? "Rot°" : title)
      gui.text_cell(gui._text_fit_width(gui._font_body(),title)+gap>label_w ? short : title)
   } elif field_mode==1 {
      gui.text_colored(title,"text_dim")
      gui.layout_row([0.0,0.0,0.0],gap)
   } else {
      mut list out=[]
      def axes=["X","Y","Z"]
      for i in range(3) {
         out=out.append(gui.drag_float(idp+"_"+str.lower(axes[i]),title+" "+axes[i],float(values[i]),speed,lo,hi,3,0.0,drag))
         gui.tooltip(_tr("Drag to adjust or double-click to type a value"))
      }
      return out
   }
   _axis_fields(idp,title,values,speed,lo,hi,drag)
}

fn _gizmo_button(str id,str icon_name,str caption,bool selected,f64 width,bool compact=false) bool {
   def f64 scale=gui.scale()
   def label=_tr(caption)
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

fn _context_record(list records,int idx) any {
   if idx<0 || idx>=records.len { return 0 }
   def rec=records.get(idx,0)
   is_dict(rec) ? rec : 0
}

fn _context_name(any record,str fallback) str {
   def name=is_dict(record) ? str.strip(_txt(record.get("name",""),"")) : ""
   name.len>0 ? name : fallback
}

fn _context_number(any value) bool {
   is_int(value) || is_float(value)
}

fn _vector_text(any values,int count,int start=0) str {
   if !is_list(values) || values.len<start+count { return "" }
   mut text=""
   for i in range(count) {
      def v=values[start+i]
      if !_context_number(v) { return "" }
      text+=(i==0 ? "" : ", ")+f"{float(v):.3f}"
   }
   text
}

fn _camera_index_for_node(dict st,int node,int camera) int {
   if node<0 || camera<0 { return -1 }
   def views=_list_field(st.get("shots",{}),"views")
   mut i=0
   for view in views {
      if is_dict(view) && int(view.get("node_idx",-1))==node &&
      int(view.get("camera_idx",-1))==camera { return i }
      i+=1
   }
   -1
}

fn camera_context(dict scene,int node_idx) dict {
   "Authored lens metadata only. Never infer a live viewport pose from a camera node."
   def doc=_scene_gltf_root(scene)
   def node=_context_record(_list_field(doc,"nodes"),node_idx)
   if !is_dict(node) { return {} }
   def camera_idx=int(node.get("camera",-1))
   def camera=_context_record(_list_field(doc,"cameras"),camera_idx)
   if !is_dict(camera) { return {} }
   def kind=_txt(camera.get("type",""),"")
   def lens=camera.get(kind,0)
   mut rows=[["Camera",_context_name(camera,"Camera "+to_str(camera_idx))]]
   if kind=="perspective" || kind=="orthographic" {
      rows=rows.append(["Projection",kind=="perspective" ? "Perspective" : "Orthographic"])
   }
   if is_dict(lens) {
      if kind=="perspective" {
         if _context_number(lens.get("yfov")) { rows=rows.append(["Vertical FOV",f"{_rad_to_deg(lens.get('yfov')):.2f}°"]) }
         if _context_number(lens.get("aspectRatio")) { rows=rows.append(["Aspect",f"{float(lens.get('aspectRatio')):.3f}"]) }
         elif !lens.contains("aspectRatio") { rows=rows.append(["Aspect","Viewport"]) }
      } elif kind=="orthographic" {
         if _context_number(lens.get("xmag")) { rows=rows.append(["Half width",float(lens.get("xmag"))]) }
         if _context_number(lens.get("ymag")) { rows=rows.append(["Half height",float(lens.get("ymag"))]) }
      }
      if _context_number(lens.get("znear")) { rows=rows.append(["Near clip",float(lens.get("znear"))]) }
      if _context_number(lens.get("zfar")) { rows=rows.append(["Far clip",float(lens.get("zfar"))]) }
      elif kind=="perspective" && !lens.contains("zfar") { rows=rows.append(["Far clip","Unbounded (source)"]) }
   }
   {"index":camera_idx,"node":node_idx,"rows":rows}
}

fn _geometry_context(any doc,any node,any part) list {
   mut rows=[]
   if is_dict(node) {
      def mesh_idx=int(node.get("mesh",-1))
      def mesh=_context_record(_list_field(doc,"meshes"),mesh_idx)
      if is_dict(mesh) {
         rows=rows.append(["Mesh index",mesh_idx])
         if is_list(mesh.get("primitives",0)) { rows=rows.append(["Primitives",mesh.get("primitives").len]) }
      }
      if is_list(node.get("children",0)) { rows=rows.append(["Children",node.get("children").len]) }
      def skin_idx=int(node.get("skin",-1))
      def skin=_context_record(_list_field(doc,"skins"),skin_idx)
      if is_dict(skin) {
         rows=rows.append(["Skin",_context_name(skin,"Skin "+to_str(skin_idx))])
         if is_list(skin.get("joints",0)) { rows=rows.append(["Joints",skin.get("joints").len]) }
      }
   }
   if is_dict(part) {
      if part.contains("vcnt") { rows=rows.append(["Part vertices",int(part.get("vcnt"))]) }
      if part.contains("icnt") { rows=rows.append(["Part indices",int(part.get("icnt"))]) }
      if part.get("is_points",false) { rows=rows.append(["Topology","Points"]) }
      elif part.get("is_lines",false) { rows=rows.append(["Topology","Lines"]) }
      elif part.contains("is_lines") && part.contains("is_points") { rows=rows.append(["Topology","Triangles"]) }
      def bounds=part.get("local_bounds",0)
      if is_list(bounds) && bounds.len>=2 {
         def lo=_vector_text(bounds[0],3)
         def hi=_vector_text(bounds[1],3)
         if lo.len>0 && hi.len>0 { rows=rows.append(["Local min",lo]).append(["Local max",hi]) }
      }
   }
   rows
}

fn _authored_transform_context(any node) list {
   if !is_dict(node) { return [] }
   mut rows=[]
   def matrix=node.get("matrix",0)
   if is_list(matrix) && matrix.len>=16 {
      ;; glTF matrices are column-major. Retain the supplied basis rather
      ;; than inventing Euler angles or losing shear in a decomposition.
      for i in range(4) {
         def text=_vector_text(matrix,4,i*4)
         if text.len>0 { rows=rows.append([["Basis X","Basis Y","Basis Z","Origin"][i],text]) }
      }
      return rows
   }
   for field in [["translation","Position",3],["rotation","Quat XYZW",4],["scale","Scale",3]] {
      def text=_vector_text(node.get(field[0],0),int(field[2]))
      if text.len>0 { rows=rows.append([field[1],text]) }
   }
   rows
}

fn _context_material(any scene,int idx) str {
   def raw=_raw_material(scene,idx)
   def rec=_mat_record(scene,idx)
   if !is_dict(raw) && !is_dict(rec) { return "" }
   _context_name(raw,_context_name(rec,"Material "+to_str(idx)))
}

fn _part_material_target(dict st) int {
   def scene=st.get("scene",{})
   def part=_context_record(_list_field(scene,"parts"),int(st.get("selected_part",-1)))
   if !is_dict(part) { return -1 }
   def node=int(st.get("selected_node",-1))
   if node>=0 && int(part.get("node_idx",-1))!=node { return -1 }
   def mat=int(part.get("mat_idx",part.get("material_idx",-1)))
   _context_material(scene,mat).len>0 ? mat : -1
}

fn scene_context(dict st) dict {
   "Read-only identity for the compact scene inspector, independent of the scene-root edit values."
   if !bool(st.get("has_scene",false)) { return {"title":"No scene loaded","icon":"","rows":[]} }
   def scene=st.get("scene",{})
   def doc=_scene_gltf_root(scene)
   def nodes=_list_field(doc,"nodes")
   def meshes=_list_field(doc,"meshes")
   def parts=_list_field(scene,"parts")
   def materials=_scene_materials(scene)
   def recs=_scene_mat_records(scene)
   def material_count=max(materials.len,recs.len)
   def scene_name=str.strip(_txt(st.get("scene_name",""),""))
   mut title=scene_name.len>0 ? scene_name : "Scene"
   mut icon="asset_model"
   mut rows=[]
   mut geometry=[]
   mut authored=[]
   mut camera={}
   mut camera_shot=-1
   mut node_idx=int(st.get("selected_node",-1))
   def part_idx=int(st.get("selected_part",-1))
   mut node=_context_record(nodes,node_idx)
   mut part=_context_record(parts,part_idx)
   if is_dict(part) {
      def owner=int(part.get("node_idx",-1))
      if !is_dict(node) {
         node_idx=owner
         node=_context_record(nodes,node_idx)
      } elif owner!=node_idx {
         ;; A stale part index must not be presented as this node's geometry.
         part=0
      }
   }
   def edit_idx=int(st.get("selected_material",-1))
   def edit_name=_context_material(scene,edit_idx)
   if is_dict(node) || is_dict(part) {
      if is_dict(node) {
         title=_context_name(node,"Node "+to_str(node_idx))
         icon="node"
      } else { title="Draw part "+to_str(part_idx) }
      if scene_name.len>0 && scene_name!=title { rows=rows.append(["Scene",scene_name]) }
      if is_dict(node) {
         rows=rows.append(["Node index",node_idx])
         def mesh_idx=int(node.get("mesh",-1))
         def mesh=_context_record(meshes,mesh_idx)
         if is_dict(mesh) {
            icon="asset_model"
            rows=rows.append(["Mesh",_context_name(mesh,"Mesh "+to_str(mesh_idx))])
         }
         camera=camera_context(scene,node_idx)
         if camera.len>0 {
            icon="asset_camera"
            camera_shot=_camera_index_for_node(st,node_idx,int(camera.get("index")))
         }
      }
      mut part_mat=-1
      if is_dict(part) {
         if is_dict(node) { rows=rows.append(["Draw part",part_idx]) }
         elif int(part.get("vcnt",-1))>=0 { rows=rows.append(["Vertices",int(part.get("vcnt"))]) }
         part_mat=int(part.get("mat_idx",part.get("material_idx",-1)))
         def name=_context_material(scene,part_mat)
         if name.len>0 { rows=rows.append(["Material",name]) }
      }
      ;; The material editor can target a different material. Do not claim
      ;; that its current picker value is the selected part's assignment.
      if edit_name.len>0 && edit_idx!=part_mat { rows=rows.append(["Editing",edit_name]) }
      geometry=_geometry_context(doc,node,part)
      authored=_authored_transform_context(node)
   } else {
      ;; No selected node or part: identify the loaded asset and show its
      ;; actual document/part inventory. A sole named asset is more useful
      ;; than a count; don't invent a selection when there are several.
      if is_dict(doc) && is_list(doc.get("nodes",0)) { rows=rows.append(["Nodes",nodes.len]) }
      if meshes.len==1 && is_dict(meshes[0]) {
         rows=rows.append(["Mesh",_context_name(meshes[0],"Mesh 0")])
      } elif is_dict(doc) && is_list(doc.get("meshes",0)) { rows=rows.append(["Meshes",meshes.len]) }
      if is_dict(scene) && is_list(scene.get("parts",0)) { rows=rows.append(["Draw parts",parts.len]) }
      def sole=material_count==1 ? _context_material(scene,0) : ""
      if sole.len>0 { rows=rows.append(["Material",sole]) }
      elif material_count>0 { rows=rows.append(["Materials",material_count]) }
      if edit_name.len>0 && sole.len==0 { rows=rows.append(["Editing",edit_name]) }
   }
   {"title":title,"icon":icon,"rows":rows,"geometry":geometry,"authored":authored,"camera":camera,"camera_shot":camera_shot}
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

fn _texture_reference(any doc,any info) str {
   if !is_dict(info) || !info.contains("index") { return "" }
   def idx=int(info.get("index",-1))
   def tex=_context_record(_list_field(doc,"textures"),idx)
   if !is_dict(tex) { return "Texture "+to_str(idx)+" (missing)" }
   mut source=int(tex.get("source",-1))
   if source<0 {
      def exts=tex.get("extensions",{})
      if is_dict(exts) {
         for key in ["EXT_texture_webp","KHR_texture_basisu"] {
            def alternative=exts.get(key,0)
            if source<0 && is_dict(alternative) { source=int(alternative.get("source",-1)) }
         }
      }
   }
   def image=_context_record(_list_field(doc,"images"),source)
   mut name=_context_name(tex,"")
   if name.len==0 && is_dict(image) {
      def uri=_txt(image.get("uri",""),"")
      ;; Do not render huge embedded data URIs or infer a filename from
      ;; an unrelated texture. The referenced source is authoritative.
      def fallback=str.startswith(uri,"data:") || image.contains("bufferView") ? "Embedded image "+to_str(source) :
      uri.len>0 ? uri : "Image "+to_str(source)
      name=_context_name(image,fallback)
   }
   if name.len==0 { name="Texture "+to_str(idx) }
   def extensions=info.get("extensions",{})
   def transform=is_dict(extensions) ? extensions.get("KHR_texture_transform",0) : 0
   def uv=is_dict(transform) ? int(transform.get("texCoord",info.get("texCoord",0))) : int(info.get("texCoord",0))
   name+" · UV"+to_str(uv)+(source>=0 && !is_dict(image) ? " (missing image)" : "")
}

fn material_context(dict scene,int mat_idx) dict {
   "Authored texture references, separate from renderer texture handles and editable factors."
   def raw=_raw_material(scene,mat_idx)
   if !is_dict(raw) { return {} }
   def doc=_scene_gltf_root(scene)
   def pbr=_pbr(raw)
   mut rows=[]
   for field in [["Base",pbr,"baseColorTexture"],["Metal/rough",pbr,"metallicRoughnessTexture"],
      ["Normal",raw,"normalTexture"],["Occlusion",raw,"occlusionTexture"],["Emissive",raw,"emissiveTexture"]] {
      def owner=field[1]
      if !is_dict(owner) { continue }
      def ref=_texture_reference(doc,owner.get(field[2],0))
      if ref.len>0 { rows=rows.append([field[0],ref]) }
   }
   {"name":_context_name(raw,"Material "+to_str(mat_idx)),"textures":rows}
}

mut str _preview_map="base"

fn _texture_preview(any rec) {
   if !is_dict(rec) { return }
   mut list maps=[],labels=[],sizes=[]
   mut int sel=0
   for entry in [["base","Base color"],["normal","Normal"],["metallic_roughness","Metal / rough"],["occlusion","Occlusion"],["emissive","Emission"]] {
      def int id=int(rec.get(entry[0],-1))
      if id<=0 { continue }
      def sz=gfx.texture_size(id)
      if sz[0]<=0 || sz[1]<=0 { continue }
      if entry[0]==_preview_map { sel=maps.len }
      labels=labels.append(entry[1])
      sizes=sizes.append(sz)
      maps=maps.append(entry[0])
   }
   if maps.len==0 || !gui.collapsing_header("material_maps_preview",_tr("Texture preview"),true) { return }
   if maps.len>1 {
      def gap=3.0*gui.scale()
      def cell=min(44.0*gui.scale(),(gui.remaining_w()+gap)/float(maps.len)-gap)
      for j in range(maps.len) {
         if j>0 { gui.same_line(gap) }
         if gui.icon_button("preview_"+maps[j],int(rec.get(maps[j],-1)),"",cell,cell,j==sel,nil,_tr(labels[j])) {
            sel=j _preview_map=maps[j]
         }
         gui.tooltip(_tr(labels[j]))
      }
   }
   def size=sizes[sel]
   def f64 factor=min(gui.remaining_w()/float(size[0]),156.0*gui.scale()/float(size[1]))
   _context_row(labels[sel],to_str(size[0])+" × "+to_str(size[1]))
   gui.image("material_preview_image",int(rec.get(maps[sel],-1)),max(1.0,float(size[0])*factor),max(1.0,float(size[1])*factor))
}

fn _material_texture_summary(any raw, any rec, bool compact=false) any {
   def pbr = _pbr(raw)
   def rows = [
      [compact ? "Base" : "Base texture", "base", pbr, "baseColorTexture"],
      [compact ? "Metal/rough" : "MR texture", "metallic_roughness", pbr, "metallicRoughnessTexture"],
      [compact ? "Normal" : "Normal texture", "normal", raw, "normalTexture"],
      [compact ? "Occlusion" : "Occlusion texture", "occlusion", raw, "occlusionTexture"],
      [compact ? "Emissive" : "Emissive texture", "emissive", raw, "emissiveTexture"]
   ]
   mut i = 0
   while i < rows.len {
      def row = rows.get(i, [])
      if compact {
         ;; A renderer handle and an authored texture index are different
         ;; namespaces; never fall back from one to the other.
         if is_dict(rec) && rec.contains(to_str(row[1])) {
            _context_row(to_str(row[0]),int(rec.get(to_str(row[1]))))
         }
      } else {
         def idx=is_dict(rec) ? int(rec.get(to_str(row.get(1, "")), _tex_idx(row.get(2, 0), to_str(row.get(3, ""))))) : _tex_idx(row.get(2, 0), to_str(row.get(3, "")))
         _prop(row.get(0,""),idx)
      }
      i += 1
   }
}

fn _material_section(any state,bool focus_material=false) dict {
   mut st = state
   def compact=bool(st.get("compact_studio",false))
   def scene = st.get("scene", dict(0))
   def materials = _scene_materials(scene)
   def recs = _scene_mat_records(scene)
   def mat_count = max(materials.len, recs.len)
   def selected_part_idx = int(st.get("selected_part", -1))
   def selected_material_idx = int(st.get("selected_material", -1))
   if mat_count <= 0 { return st }
   def material_label=compact && _part_material_target(st)<0 ? "Scene materials" : "Material"
   if !_group_header("inspect_scene_material",material_label,selected_part_idx>=0 || selected_material_idx>=0,compact,focus_material) { return st }
   ;; A part's actual assignment is the useful fallback when the editor
   ;; has no valid explicit target. Never silently clamp a stale selection
   ;; to an unrelated last material.
   mut mat_idx = _material_index(scene, selected_material_idx)
   if compact && _context_material(scene,selected_material_idx).len==0 {
      def assigned=_part_material_target(st)
      mat_idx=assigned>=0 ? assigned : 0
   }
   def items = _material_items(materials, mat_count)
   if items.len > 0 {
      def previous=mat_idx
      mat_idx = gui.combo_box("inspect_material_select", _tr("Material"), items, mat_idx, 0.0, 8)
      ;; Opening a real material preview by default must not select an
      ;; unrelated material or mutate the editing target on an idle frame.
      if !compact || focus_material || mat_idx!=previous { st["selected_material"] = mat_idx }
      if compact { gui.tooltip(_tr("Edits the chosen material across all assigned draw parts.")) }
      if focus_material { _request_component_focus(gui.last_item_id()) }
   }
   def raw = _raw_material(scene, mat_idx)
   def rec = _mat_record(scene, mat_idx)
   if int(st.get("studio_page",-1))==9 { _texture_preview(rec) }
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
   def metadata=compact ? material_context(scene,mat_idx) : {}
   def base1 = colorpicker.edit4("inspect_material_base", "Base color", base0, [1, 1, 1, 1])
   if compact && gui.remaining_w()>=190.0*gui.scale() {
      def z=gui.scale()
      if gui._font_small_id()<=0 {
         gui.layout_row([0.45,0.0],4.0*z)
      } else {
         def value_w=gui._text_fit_width(gui._numeric_font(gui._font_small_id()),"1.000")
         def metal_w=gui._text_fit_width(gui._font_small_id(),"Metallic")+value_w+12.0*z+2.0
         def rough_w=gui._text_fit_width(gui._font_small_id(),"Roughness")+value_w+12.0*z+2.0
         def spare=gui.remaining_w()-10.0*z-metal_w-rough_w
         if spare>=0.0 { gui.layout_row([metal_w+spare*0.5,0.0],10.0*z) }
      }
   }
   def metal1 = gui.slider_float("inspect_material_metallic", _tr("Metallic"), metal0, 0.0, 1.0)
   def rough1 = gui.slider_float("inspect_material_roughness", _tr("Roughness"), rough0, 0.0, 1.0)
   def optics = is_dict(raw) ? raw.get("extensions", {}) : {}
   def has_glass = is_dict(optics) && optics.contains("KHR_materials_transmission")
   def has_ior = is_dict(optics) && optics.contains("KHR_materials_ior")
   def any glass = has_glass ? optics.get("KHR_materials_transmission", 0) : 0
   def any dielectric = is_dict(optics) ? optics.get("KHR_materials_ior", 0) : 0
   def f64 transmission = is_dict(glass) ? float(glass.get("transmissionFactor", 0.0)) : 0.0
   def f64 ior = is_dict(dielectric) ? float(dielectric.get("ior", 1.5)) : 1.5
   mut finish=0
   if !compact || _group_header("inspect_material_finish","Finish presets",false,true) {
      finish=gui.combo_box("inspect_surface_finish",_tr("Finish"),finishes.names,0,0.0,8)
      gui.tooltip(_tr("Apply to all parts sharing this material. Restore returns to the first finish."))
      gui.layout_row([0.0,0.0],4.0*gui.scale())
      if gui.button("inspect_material_copy",_tr("Copy"),0.0,22.0*gui.scale()) {
         _material_clipboard = material_clipboard.capture({
               "base_color": base0, "emissive_factor": emissive0,
               "emissive_strength": emissive_strength0, "metallic": metal0,
               "roughness": rough0, "alpha_mode": alpha_mode0,
               "alpha_cutoff": alpha_cutoff0, "occlusion_strength": occ0,
               "normal_scale": normal0, "double_sided": double0,
               "has_transmission": has_glass, "transmission": transmission,
               "has_ior": has_ior, "ior": ior
            })
      }
      gui.tooltip(_tr("Copy editable PBR, opacity, surface detail and optical properties."))
      def bool can_paste = material_clipboard.ready(_material_clipboard)
      gui.begin_disabled(!can_paste)
      mut bool paste_now = false
      if gui.button("inspect_material_paste",_tr("Paste"),0.0,22.0*gui.scale()) { paste_now = true }
      gui.end_disabled()
      gui.tooltip(_tr(can_paste ? "Paste the copied material properties here." : "Copy a material first."))
      if paste_now {
         def patch = material_clipboard.paste(_material_clipboard, mat_idx)
         if patch.len > 0 {
            st["selected_material"] = mat_idx
            st["material_changed"] = true
            st["material_tweak"] = patch
            return st
         }
      }
   }
   if finish > 0 {
      def preset = finishes.patch(scene, mat_idx, finish, base0, metal0, rough0)
      if preset.contains("mat_idx") {
         st["selected_material"] = mat_idx
         st["material_changed"] = true
         st["material_tweak"] = preset
         return st
      }
   }
   mut emissive1 = emissive0
   mut f64 emissive_strength1 = emissive_strength0
   def advanced=!compact || _group_header("inspect_material_advanced","Advanced surface",false,true)
   if advanced && _group_header("inspect_material_emission","Emission",false,compact) {
      emissive1 = colorpicker.edit4("inspect_material_emissive", "Emissive color", emissive0, [0, 0, 0, 1])
      emissive_strength1 = gui.slider_float("inspect_material_emissive_strength", _tr("Emissive strength"), emissive_strength0, 0.0, 8.0)
   }
   mut f64 next_transmission = transmission
   mut f64 next_ior = ior
   mut str alpha_mode1 = alpha_mode0
   mut f64 alpha_cutoff1 = alpha_cutoff0
   mut bool double1 = double0
   if advanced && _group_header("inspect_material_optics",compact ? "Opacity & optics" : "Opacity and optics",false,compact) {
      def alpha_idx = gui.combo_box("inspect_material_alpha_mode", _tr("Alpha mode"), ALPHA_MODE_ITEMS, _alpha_mode_index(alpha_mode0), 0.0, 3)
      alpha_mode1 = to_str(ALPHA_MODE_ITEMS.get(alpha_idx, "OPAQUE"))
      alpha_cutoff1 = gui.slider_float("inspect_material_alpha_cutoff", _tr("Alpha cutoff"), alpha_cutoff0, 0.0, 1.0)
      double1 = gui.checkbox("inspect_material_double_sided", _tr("Double sided"), double0)
      if has_glass { next_transmission = gui.slider_float("surface_transmission", _tr("Transmission"), transmission, 0.0, 1.0) }
      next_ior = gui.slider_float("surface_ior", _tr("Index of refraction"), ior, 1.0, 2.5)
   }
   mut f64 occ1 = occ0
   mut f64 normal1 = normal0
   if advanced && _group_header("inspect_material_detail","Surface detail",false,compact) {
      occ1 = gui.slider_float("inspect_material_occlusion_strength", _tr("Occlusion strength"), occ0, 0.0, 1.0)
      normal1 = gui.slider_float("inspect_material_normal_scale", _tr("Normal scale"), normal0, 0.0, 2.0)
   }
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
      st["selected_material"] = mat_idx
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
   def map_count=metadata.get("textures",[]).len
   if _group_header("inspect_material_textures",compact ? (map_count>0 ? "Textures · "+to_str(map_count) : "Textures") : "Texture details",false,compact) {
      if int(st.get("studio_page",-1))!=9 { _texture_preview(rec) }
      _scene_prop(compact,compact ? "Index" : "Material index",mat_idx)
      _scene_prop(compact,"Base hex",colorpicker.rgba_hex(base1))
      if compact {
         if metadata.len>0 {
            def maps=metadata.get("textures",[])
            if maps.len==0 { gui.text_colored(_tr("No authored core texture maps."),"text_dim") }
            for row in maps { _context_row(row[0],row[1]) }
         } else { gui.text_colored(_tr("No authored material record."),"text_dim") }
         if _group_header("inspect_material_renderer_slots","Renderer slots",false,true) {
            _material_texture_summary(raw,rec,true)
         }
      } else { _material_texture_summary(raw,rec,false) }
   }
   st
}

fn _visibility_scope(dict st) dict {
   if !bool(st.get("has_scene",false)) { return {} }
   def scene=st.get("scene",{})
   def node=int(st.get("selected_node",-1))
   def part_idx=int(st.get("selected_part",-1))
   def part=_context_record(_list_field(scene,"parts"),part_idx)
   def part_target=is_dict(part) && (node<0 || int(part.get("node_idx",-1))==node)
   ;; A node selection may also carry a first-part index for material
   ;; inspection. Its visibility scope must still be the entire node.
   def kind=to_str(st.get("selection_kind",part_target ? "part" : node>=0 ? "node" : "scene"))
   if kind=="part" {
      def caption="Part "+to_str(part_idx)
      if !part_target {
         return {"caption":caption+" · Unavailable","detail":"The selected draw part is no longer available."}
      }
      def editable=visibility.can_toggle(scene,part_idx)
      def shown=visibility.visible(scene,part_idx)
      def state=shown ? "visible" : "hidden"
      def label=shown ? "Visible" : "Hidden"
      if !editable {
         def reason=!shown && !part.get("editor_hidden",false) ? "Authored-hidden visibility is preserved." :
         "This draw part cannot be hidden independently in the current scene."
         return {"caption":caption+" · "+label+" (read-only)","detail":reason}
      }
      return {"kind":"part","index":part_idx,"state":state,"id":"inspect_visibility_eye_part_"+to_str(part_idx),
         "caption":caption+" · "+label,"action":(shown ? "Hide " : "Show ")+"draw part "+to_str(part_idx),
         "detail":"Only this selected draw part is affected."}
   }
   if kind=="node" {
      def target=_context_record(_list_field(_scene_gltf_root(scene),"nodes"),node)
      if !is_dict(target) { return {"caption":"Node · Unavailable","detail":"The selected authored node is no longer available."} }
      def name=_context_name(target,"Node "+to_str(node))
      def status=visibility.node_state(scene,node)
      if status<0 {
         return {"caption":"Node · Not editable","detail":"This node and its descendants do not have a fully editable mesh-part visibility scope."}
      }
      return {"kind":"node","index":node,"state":status==2 ? "mixed" : status==1 ? "visible" : "hidden",
         "id":"inspect_visibility_eye_node_"+to_str(node),"caption":"Node + children · "+(status==2 ? "Mixed" : status==1 ? "Visible" : "Hidden"),
         "action":(status==1 ? "Hide mesh parts in " : "Show all mesh parts in ")+name+" and descendants",
         "detail":"Includes this authored node and all its descendant mesh parts."}
   }
   ;; Scene root and no selection both describe the loaded asset. Match
   ;; the hierarchy root's mesh-part scope; the global viewport Show scene
   ;; preference is a different control and remains in Viewport settings.
   def status=visibility.node_state(scene,-1)
   if status<0 {
      return {"caption":"Scene parts · Not editable","detail":"The scene does not have a fully editable mesh-part visibility scope."}
   }
   {"kind":"scene","index":-1,"state":status==2 ? "mixed" : status==1 ? "visible" : "hidden",
      "id":"inspect_visibility_eye_scene","caption":"All mesh parts · "+(status==2 ? "Mixed" : status==1 ? "Visible" : "Hidden"),
      "action":status==1 ? "Hide all mesh parts" : "Show all mesh parts",
      "detail":"Includes all actual draw parts of the loaded scene. Authored-hidden parts stay hidden."}
}

fn _visibility_apply(dict st,dict scope) bool {
   def scene=st.get("scene",{})
   def idx=int(scope.get("index",-1))
   def show=scope.get("state","")!="visible"
   def changed=scope.get("kind")=="part" ? visibility.set_visible(scene,idx,show) :
   visibility.set_node_visible(scene,idx,show)
   if changed { st["visibility_changed"]=true }
   changed
}

fn _visibility_recovery(dict st,dict scope) {
   if !bool(st.get("has_scene",false)) { return }
   def scene=st.get("scene",{})
   if !bool(st.get("show_scene",false)) {
      if gui.button("inspect_restore_scene",_tr("Show scene"),gui.remaining_w(),22.0*gui.scale()) { st["show_scene"]=true }
      gui.tooltip(_tr("The entire scene is hidden by the viewport Show scene setting. Show the loaded scene again."))
   }
   def count=visibility.hidden_count(scene)
   ;; The root eye already restores all hidden parts. An exact hidden
   ;; part also needs no second restore control when it is the only one.
   def duplicates=scope.get("kind","")=="scene" ||
   (scope.get("kind","")=="part" && scope.get("state","")=="hidden" && count==1)
   if count>0 && !duplicates {
      if gui.button("inspect_show_all_parts",_tr("Show all")+" ("+to_str(count)+" "+_tr("hidden")+")",gui.remaining_w(),22.0*gui.scale()) &&
      visibility.show_all(scene) { st["visibility_changed"]=true }
      gui.tooltip(_tr("Restore all mesh parts hidden in this scene. Authored-hidden parts stay hidden."))
   }
   st["visibility_locked"]=visibility.hidden_count(scene)>0
}

fn _geometry_panel(dict st) {
   def int idx=int(st.get("placement_index",-1))
   if idx<0 || !gui.collapsing_header("object_geometry",_tr("Geometry"),false) { return }
   def part=st["scene"]["parts"][idx]
   def mesh=part.get("mesh",{})
   def int n=int(mesh.get("count",0)),ic=int(mesh.get("index_count",0))
   def bool wide=mesh.get("index_type_u32",false)
   def int count=ic>0 ? ic : n
   def bool tris=!part.get("is_lines",false) && !part.get("is_points",false)
   _context_row("Vertices",to_str(n))
   _context_row(tris ? "Triangles" : "Elements",to_str(tris ? int(count/3) : count))
   _context_row("Indices",ic==0 ? "None" : (wide ? "32 bit" : "16 bit"))
   if tris {
      def ptr packed=mesh.get("meshlet_data",0)
      mut int clusters=meshlets.meshlet_count(packed)
      if clusters==0 && ic==0 { clusters=int((count+254)/255) }
      if clusters==0 && ic>0 {
         if int(mesh.get("inspect_indices",-1))!=ic || int(mesh.get("inspect_index_ptr",0))!=int(mesh.get("idx_ptr",0)) {
            def ptr temp=meshlets.build(mesh.get("ptr",0),n,64,mesh.get("idx_ptr",0),ic,wide)
            mesh["inspect_clusters"]=meshlets.meshlet_count(temp)
            mesh["inspect_indices"]=ic mesh["inspect_index_ptr"]=int(mesh.get("idx_ptr",0))
            meshlets.release(temp)
         }
         clusters=int(mesh.get("inspect_clusters",0))
      }
      _context_row("Meshlets",clusters>0 ? to_str(clusters) : "Unavailable")
   }
   _context_row("Buffer size",gui._fmt_fixed(float(n*64+ic*(wide ? 4 : 2))/1024.0,1)+" KiB")
   _context_row("Material",to_str(part.get("mat_idx",part.get("material_idx",-1))))
   gui.layout_row([0.0,0.0,0.0],3.0*gui.scale())
   for name in ["Lit","Wireframe","Meshlets"] {
      if gui.button("geo_"+name,name) { st["geometry_view"]=str.lower(name) }
   }
}

fn _scene_tab(any state,any context=nil,bool focus_material=false) dict {
   mut st = state
   def compact=bool(st.get("compact_studio",false))
   if !bool(st.get("has_scene",false)) {
      if !compact { gui.text_colored(_tr("No scene loaded."), "text_dim") }
      return st
   }
   def scene = st.get("scene", dict(0))
   def mat_mask = int(st.get("mat_mask", 0))
   def name = _txt(st.get("scene_name",""),"")
   if compact {
      def identity=is_dict(context) ? context : scene_context(st)
      def geometry=identity.get("geometry",[])
      def authored=identity.get("authored",[])
      if identity.get("rows",[]).len>0 || geometry.len>0 || authored.len>0 {
         if _group_header("inspect_selection_details","Selection details",false,true) {
            for row in identity.get("rows",[]) { _context_row(row[0],row[1]) }
            if bool(st.get("scene_selected",false)) { _context_row("Gizmo target","Scene root") }
            for row in geometry { _context_row(row[0],row[1]) }
            if authored.len>0 && _group_header("inspect_authored_transform","Authored local transform",false,true) {
               for row in authored { _context_row(row[0],row[1]) }
               gui.text_colored(_tr("Source node values (read-only)."),"text_dim")
            }
         }
      }
   } else {
      gui.text(name.len>0 ? name : "Scene")
      def node_idx = int(st.get("selected_node",-1))
      def part_idx = int(st.get("selected_part",-1))
      def nodes = _list_field(_scene_gltf_root(scene),"nodes")
      if node_idx>=0 && node_idx<nodes.len {
         def node = nodes.get(node_idx,{})
         def node_name = _txt(node.get("name",""),"")
         _prop("Node", node_name.len>0 ? node_name : "Node "+to_str(node_idx))
      }
      if part_idx>=0 { _prop("Selected part",part_idx) }
   }
   st = _object_transform_tab(st)
   if compact { _geometry_panel(st) }
   if int(st.get("studio_page",-1))!=0 { st = _material_section(st,focus_material) }
   if !compact { st = _playback_tab(st,true) }
   def summary_open=_group_header("inspect_scene_summary",compact ? "Asset details" : "Scene details",false,compact)
   if summary_open {
      def visible=bool(st.get("show_scene",false)) && bool(st.get("has_scene",false))
      if !compact { _scene_prop(compact,"Visible",_bool_text(visible),visible ? "text" : "text_dim") }
      _scene_prop(compact,"Cameras",st.get("shots",{}).get("names",[]).len)
      if !compact || int(st.get("selected_node",-1))>=0 || int(st.get("selected_part",-1))>=0 ||
      !is_list(scene.get("parts",0)) { _scene_prop(compact,"Draw parts",int(st.get("part_count",0))) }
      if compact {
         def data=scene.get("gltf_data",{})
         def doc=_scene_gltf_root(scene)
         def subscenes=_list_field(doc,"scenes")
         def idx=int(data.get("scene_index",is_dict(doc) ? doc.get("scene",-1) : -1))
         def subscene=_context_record(subscenes,idx)
         if is_dict(subscene) { _context_row("glTF scene",_context_name(subscene,"Scene "+to_str(idx))) }
         def source=_txt(scene.get("gltf_path",""),"")
         if source.len>0 { _context_row("Source",source) }
      }
      def optical = bool(scene.get("has_optical", false))
      def blend = bool(scene.get("has_blend", false))
      _scene_prop(compact,compact ? "Passes" : "Extra passes",optical ? (blend ? "Optics + blend" : "Optics") : (blend ? "Blend" : "None"))
      _scene_prop(compact,"Lights",bool(st.get("has_scene",false)) ? int(scene.get("scene_lights_count",0)) : 0)
      _scene_prop(compact,"Features",ui_app.app_scene_feature_names(mat_mask))
      _scene_prop(compact,"Clips",int(st.get("anim_count",0)))
      _scene_prop(compact,"Skins",int(scene.get("skin_count",0)))
      _scene_prop(compact,compact ? "Morphs" : "Morph targets",int(scene.get("morph_target_count",0)))
   }
   if (!compact || summary_open) && _group_header("inspect_scene_fit",compact ? "Asset fit details" : "Fit and framing",false,compact) {
      _scene_prop(compact,"Fit scale",f"{float(scene.get('fit_scale', 1.0)):.5f}")
      _scene_prop(compact,"Fit offset",f"{float(scene.get('fit_tx', 0.0)):.3f}" + ", " + f"{float(scene.get('fit_ty', 0.0)):.3f}" + ", " + f"{float(scene.get('fit_tz', 0.0)):.3f}")
      def gap=4.0*gui.scale()
      def width=gui.remaining_w()
      def across=width>=172.0*gui.scale()
      def cell=across ? (width-gap)*0.5 : width
      if !compact {
         if gui.button("inspect_autofit", _tr("Autofit"), cell) { return _action(st, "autofit") }
         if across { gui.same_line(gap) }
         if gui.button("inspect_unload", _tr("Unload"), cell) { return _action(st, "unload") }
      }
   }
   st
}

fn _object_transform_tab(any state) dict {
   mut st = state
   def compact=bool(st.get("compact_studio",false))
   mut bool force=false
   mut bool straight=false
   mut bool unit=false
   def int idx=int(st.get("placement_index",-1))
   def heading=idx>=0 ? "Part "+to_str(idx)+" · Transform" : (compact ? "Root transform" : "Scene transform")
   def expanded=_group_header("inspect_object_transform",heading,true,compact)
   if !expanded { return st }
   if !bool(st.get("has_scene", false)) {
      gui.text_colored(_tr("No selected scene object."), gui.theme_color("text_dim"))
      return st
   }
   def tx0, ty0, tz0 = _num(st.get("edit_tx", 0.0)), _num(st.get("edit_ty", 0.0)), _num(st.get("edit_tz", 0.0))
   def rx0, ry0, rz0 = _rad_to_deg(st.get("edit_rx", 0.0)), _rad_to_deg(st.get("edit_ry", 0.0)), _rad_to_deg(st.get("edit_rz", 0.0))
   def sx0, sy0, sz0 = _num(st.get("edit_sx", 1.0), 1.0), _num(st.get("edit_sy", 1.0), 1.0), _num(st.get("edit_sz", 1.0), 1.0)
   def fine = bool(st.get("gizmo_precise", false)) ? 0.25 : 1.0
   def snap = bool(st.get("gizmo_snap", false))
   def unit_step = snap ? grid.increment(0, int(st.get("move_grid", 2))) : fine * 0.01
   def degree_step = snap ? _rad_to_deg(grid.increment(1, int(st.get("angle_grid", 2)))) : fine * 0.5
   def size_step = snap ? grid.increment(2, int(st.get("scale_grid", 2))) : fine * 0.01
   def any drag = snap ? (fine < 1.0 ? fine_snap_drag : snap_drag) : axis_drag
   if compact && int(st.get("selected_node",-1))>=0 {
      gui.text(_tr("Scene root only"))
      gui.tooltip(_tr("Individual imported node transforms are read-only. Select the model root in the Hierarchy (or press Q over the viewport) for its transform gizmo."))
   }
   ;; Share the label gutter and responsive breakpoint across all transform rows.
   def scale=gui.scale()
   def row_w=gui.remaining_w()
   def font=gui._numeric_font(gui._font_body())
   mut value_w=gui._text_fit_width(font,"-99.000")
   mut bool large=false
   for value in [tx0,ty0,tz0,rx0,ry0,rz0,sx0,sy0,sz0] {
      if float(value)<=-99.999 || float(value)>=999.999 { large=true value_w=max(value_w,gui._text_fit_width(font,gui._fmt_fixed(float(value),3))) }
   }
   ;; The mock and a newly opened window may have no measured font yet.
   ;; Bound the fallback width for the short XYZ values in a dense dock.
   def bool dense_axes=compact && gui.dense() && !large
   def axis_w=dense_axes ? min(value_w,41.0*scale)+21.0*scale : value_w+(gui.dense() ? 21.0 : 28.0)*scale
   def gutter=gui._text_fit_width(gui._font_body(),"Rotation (°)")+8.0*scale
   def rotation=!dense_axes && row_w>=gutter+3.0*axis_w+6.0*scale ? "Rotation (°)" : "Rot (°)"
   mut f64 label_w=max(gui._text_fit_width(gui._font_body(),"Position"),gui._text_fit_width(gui._font_body(),rotation))+8.0*scale
   if dense_axes && row_w<label_w+3.0*axis_w+6.0*scale {
      label_w=max(gui._text_fit_width(gui._font_body(),"Scale"),gui._text_fit_width(gui._font_body(),"Rot°"))+4.0*scale
   }
   mut int field_mode=0
   if row_w>=3.0*axis_w+4.0*scale { field_mode=1 }
   if row_w>=label_w+3.0*axis_w+6.0*scale { field_mode=2 }
   def pos1=_transform_row("inspect_obj_t","Position",[tx0,ty0,tz0],unit_step,0.0,0.0,drag,field_mode,label_w)
   def rot1=_transform_row("inspect_obj_r",rotation,[rx0,ry0,rz0],degree_step,0.0,0.0,drag,field_mode,label_w)
   def scl1=_transform_row("inspect_obj_s","Scale",[sx0,sy0,sz0],size_step,0.02,50.0,drag,field_mode,label_w)
   if compact && st.contains("placement_index") {
      def path=st.get("placement_path","")
      def status=st.get("scene",{}).get("placement_status","")
      def dirty=st.get("placement_dirty",false)
      def int count=int(st.get("placement_count",1))
      def str label=count>1 ? to_str(count)+" parts" : "Placement"
      gui.text_colored(status!="" ? status : (dirty ? label+" · unsaved" : label),dirty ? "accent" : "text_dim")
      gui.layout_row([0.0,0.0,0.0],3.0*scale)
      if gui.button("placement_reset",_tr("Reset")) { st["placement_action"]="reset" }
      gui.tooltip(_tr("Clear the transform for this session"))
      if gui.button("placement_restore",_tr("Revert")) { st["placement_action"]="restore" }
      gui.tooltip(_tr("Restore the last saved placement"))
      if gui.button("placement_save",_tr("Save")) { st["placement_action"]="save" }
      gui.tooltip(_tr("Keep this placement after reload and rebuild")+" · "+path)
   }
   if !compact {
      def gap=4.0*gui.scale()
      def cols=gui.remaining_w()>=288.0*gui.scale() ? 3 : gui.remaining_w()>=190.0*gui.scale() ? 2 : 1
      def col=(gui.remaining_w()+gap)/float(cols)-gap
      if gui.button("inspect_obj_reset",_tr("Reset"),col) { st["action"]="reset_transform" }
      if 1%cols!=0 { gui.same_line(gap) }
      if gui.button("inspect_obj_fit",_tr("Frame"),col) { st["action"]="lookat" }
      if 2%cols!=0 { gui.same_line(gap) }
      force=gui.button("inspect_obj_snap",_tr("Snap"),col)
      gui.tooltip(_tr("Round position, rotation and scale to the current increments"))
      if 3%cols!=0 { gui.same_line(gap) }
      if gui.button("inspect_ground",_tr("Floor"),col) { st["action"]="ground" }
      gui.tooltip(_tr("Move the lowest point of the selection to Y = 0"))
      if 4%cols!=0 { gui.same_line(gap) }
      straight=gui.button("inspect_obj_straight",_tr("Zero rot"),col)
      if 5%cols!=0 { gui.same_line(gap) }
      unit=gui.button("inspect_obj_unit",_tr("1× scale"),col)
      gui.tooltip(_tr("Set scale on each axis to 1"))
   } elif _group_header("inspect_transform_utilities","Transform utilities",false,true) {
      ;; The viewport owns mode, axis, snap policy, reset, floor and framing.
      ;; These three operations change the actual numeric transform.
      force=gui.button("inspect_obj_snap",_tr("Round to increments"),gui.remaining_w())
      gui.layout_row([0.0,0.0],3.0*gui.scale())
      straight=gui.button("inspect_obj_straight",_tr("Zero rotation"))
      unit=gui.button("inspect_obj_unit",_tr("Unit scale"))
   }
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
   def compact=bool(st.get("compact_studio",false))
   ;; Projection is independent of navigation sensitivity or camera pose.
   ;; Keep the lens settings together and immediately accessible in Studio.
   if compact && _group_header("inspect_projection","Camera lens details",false,true) {
      ;; View menu owns projection and FOV. Keep the actual effective
      ;; parameters here as read-only context and retain orthographic size.
      _context_row("Projection",bool(st.get("is_ortho",false)) ? "Orthographic" : "Perspective")
      if bool(st.get("is_ortho",false)) {
         st["ortho_zoom"]=gui.slider_float("inspect_ortho_zoom",_tr("Ortho zoom"),float(st.get("ortho_zoom",40.0)),5.0,220.0)
      } else { _context_row("Field of view",f"{float(st.get('fov',60.0)):.1f}°") }
      ;; These optional values describe the effective projection, supplied
      ;; by the runtime. Never substitute authored clip planes or aspect.
      for field in [["camera_aspect","View aspect"],["camera_near","View near"],["camera_far","View far"]] {
         if _context_number(st.get(field[0])) { _context_row(field[1],f"{float(st.get(field[0])):.4f}") }
      }
   }
   if _group_header("inspect_camera_transform",compact ? "Camera pose" : "Camera",false,compact) {
      def px0, py0, pz0 = float(st.get("cam_x", 0.0)), float(st.get("cam_y", 0.0)), float(st.get("cam_z", 0.0))
      def yaw0, pitch0, fov0 = float(st.get("yaw", 0.0)), float(st.get("pitch", 0.0)), float(st.get("fov", 60.0))
      st["cam_x"] = gui.slider_float("inspect_cam_x", _tr("Position X"), px0, -1000.0, 1000.0)
      st["cam_y"] = gui.slider_float("inspect_cam_y", _tr("Position Y"), py0, -1000.0, 1000.0)
      st["cam_z"] = gui.slider_float("inspect_cam_z", _tr("Position Z"), pz0, -1000.0, 1000.0)
      st["yaw"] = gui.slider_float("inspect_cam_yaw", _tr("Yaw"), yaw0, -360.0, 360.0)
      st["pitch"] = gui.slider_float("inspect_cam_pitch", _tr("Pitch"), pitch0, -89.9, 89.9)
      if !compact { st["fov"] = gui.slider_float("inspect_cam_fov", _tr("Field of view"), fov0, 15.0, 120.0) }
      if px0 != st.get("cam_x", px0) || py0 != st.get("cam_y", py0) || pz0 != st.get("cam_z", pz0) || yaw0 != st.get("yaw", yaw0) || pitch0 != st.get("pitch", pitch0) || fov0 != st.get("fov", fov0) { st["camera_changed"] = true }
   }
   if _group_header("inspect_camera_motion","Navigation",false,compact) {
      if compact {
         ;; Scene editing never needs a persistent mouse-lock mode. The
         ;; right-button navigation gesture temporarily owns the camera.
         _context_row("Select / edit","Left mouse")
         _context_row("Fly","Hold RMB + WASD")
         _context_row("Orbit / pan","Alt+LMB/MMB / MMB")
         _context_row("Zoom","Scroll")
      }
      st["orbit_gain"] = gui.slider_float("inspect_orbit", _tr("Orbit speed"), float(st.get("orbit_gain",0.24)), 0.03, 0.8)
      st["pan_gain"] = gui.slider_float("inspect_pan", _tr("Pan speed"), float(st.get("pan_gain",1.0)), 0.1, 3.0)
      if gui.button("inspect_nav_reset", _tr("Reset orbit and pan"),gui.remaining_w()) { st["orbit_gain"] = 0.24 st["pan_gain"] = 1.0 }
      def speed0, sens0, rmb0 = float(st.get("speed", 0.0)), float(st.get("sens", 0.0)), float(st.get("rmb_sens", 0.0))
      def drag0, damp0 = float(st.get("drag", 0.0)), float(st.get("damp", 0.0))
      st["speed"] = gui.slider_float("inspect_cam_speed", _tr("Move speed"), speed0, 20.0, 5000.0)
      st["sens"] = gui.slider_float("inspect_cam_sens", _tr("Look sensitivity"), sens0, 0.01, 0.60)
      st["rmb_sens"] = gui.slider_float("inspect_cam_rmb_sens", _tr("RMB look scale"), rmb0, 0.05, 1.00)
      st["drag"] = gui.slider_float("inspect_cam_drag", _tr("Velocity drag"), drag0, 0.0, 40.0)
      st["damp"] = gui.slider_float("inspect_cam_damp", _tr("Input damping"), damp0, 1.0, 40.0)
      if !compact {
         def next_ortho = gui.checkbox("inspect_projection_ortho", _tr("Orthographic"), bool(st.get("is_ortho", false)))
         if next_ortho != bool(st.get("is_ortho", false)) { st["is_ortho"] = next_ortho st["projection_changed"] = true }
         if next_ortho { st["ortho_zoom"] = gui.slider_float("inspect_ortho_zoom", _tr("Ortho zoom"), float(st.get("ortho_zoom", 40.0)), 5.0, 220.0) }
      }
      if speed0 != st.get("speed", speed0) || sens0 != st.get("sens", sens0) || rmb0 != st.get("rmb_sens", rmb0) || drag0 != st.get("drag", drag0) || damp0 != st.get("damp", damp0) { st["camera_changed"] = true }
      def gap=4.0*gui.scale()
      def width=gui.remaining_w()
      def across=width>=210.0*gui.scale()
      def cell=across ? (width-gap)*0.5 : width
      if !compact {
         if gui.button("inspect_cam_fit", _tr("Fit scene"), cell) { return _action(st, "autofit") }
         if across { gui.same_line(gap) }
      }
      if gui.button("inspect_cam_stop", _tr("Stop motion"), compact ? width : cell) { st["camera_changed"] = true }
   }
   st
}

fn _playback_tab(any state,bool default_open=true) dict {
   mut st = state
   def compact=bool(st.get("compact_studio",false))
   def scene = st.get("scene", {})
   def clips = scene.get("timeline", {})
   def names = clips.get("names", [])
   if names.len==0 && int(st.get("anim_count",0))<=0 { return st }
   def label=compact && !default_open ? (bool(st.get("anim_enabled",false)) ? "Animation · playing" : "Animation · paused") : "Animation"
   if !_group_header("inspect_view_playback",label,default_open,compact) { return st }
   if bool(st.get("visibility_locked",false)) {
      gui.text_colored(_tr("Show all parts to use animation."),"text_dim")
      return st
   }
   if scene.get("physics", {}).get("ragdoll", false) {
      gui.text_colored(_tr("Reset physics to edit the pose."), "text_dim")
      return st
   }
   def ids = clips.get("ids", [])
   if names.len>0 && ids.len==names.len {
      def index = int(st.get("anim_idx", 0))
      mut int showing = 0
      while showing < ids.len && int(ids.get(showing)) != index { showing += 1 }
      if showing == ids.len { showing = 0 }
      def selection = gui.combo_box("inspect_clip", _tr("Clip"), names, showing, 0.0, 6)
      if selection != showing { st["clip_request"] = ids.get(selection) }
   }
   def t = float(st.get("anim_time", 0.0))
   def duration = float(st.get("anim_duration", 0.0))
   def playing = bool(st.get("anim_enabled", false))
   if duration > 0.0 {
      def at = gui.slider_float("clip_time", _tr("Time")+" / " + f"{duration:.2f}" + " s", t, 0.0, duration)
      if _changed_f64(t, at) { st["seek"] = at }
   }
   def scale=gui.scale()
   def gap=4.0*scale
   def width=gui.remaining_w()
   def cols=width>=292.0*scale ? 4 : width>=152.0*scale ? 2 : 1
   def cell=(width-float(cols-1)*gap)/float(cols)
   if gui.icon_button("clip_play", icons.icon_sprite(playing ? "pause" : "play"), playing ? "Pause" : "Play", cell, 28.0*scale, playing) {
      st["anim_enabled"] = !playing
   }
   if 1%cols!=0 { gui.same_line(gap) }
   if gui.small_button("clip_previous", _tr("-1 f"), cell) { st["seek"] = timeline.step(t, -1, duration) }
   gui.tooltip(_tr("Previous frame"))
   if 2%cols!=0 { gui.same_line(gap) }
   if gui.small_button("clip_next", _tr("+1 f"), cell) { st["seek"] = timeline.step(t, 1, duration) }
   gui.tooltip(_tr("Next frame"))
   if 3%cols!=0 { gui.same_line(gap) }
   if gui.small_button("clip_home", _tr("Start"), cell) { st["seek"] = 0.0 }
   st["anim_speed"] = gui.slider_float("inspect_view_anim_speed", _tr("Speed"), float(st.get("anim_speed", 1.0)), 0.0, 4.0)
   st
}

fn _pose_tab(dict st) dict {
   if bool(st.get("visibility_locked",false)) {
      gui.text_colored(_tr("Show all parts to edit the pose."),"text_dim")
      return st
   }
   def scene = st.get("scene", {})
   def compact=bool(st.get("compact_studio",false))
   if !scene.contains("gltf_data") {
      if compact { gui.text_colored(_tr("Load a skinned model to edit its pose."),"text_dim") }
      return st
   }
   if scene.get("physics", {}).get("ragdoll", false) {
      def sim=scene.get("physics")
      def w=sim.get("world",0)
      if compact { _context_row("Pose source","Physics") }
      if w && ik.body(w,5) && (!compact || _group_header("inspect_pose_look","Head aim",false,true)) {
         def x,y,z=ik.look_axis(w,0),ik.look_axis(w,1),ik.look_axis(w,2)
         def weight=ik.look_axis(w,3)
         def xyz=_numeric3("head_aim","Head look target",x,y,z,0.01,0.0,0.0,0.0,axis_drag,compact)
         def blend=gui.slider_float("head_blend",_tr("Look weight"),weight,0.0,1.0)
         if compact { gui.layout_row([0.0,0.0],4.0*gui.scale()) }
         def center=gui.button("head_center",_tr("Face forward"),compact ? 0.0 : 126.0*gui.scale())
         if !compact { gui.same_line() }
         def disable=gui.button("head_off",_tr("Off"),compact ? 0.0 : 62.0*gui.scale())
         if center || disable || x!=xyz[0] || y!=xyz[1] || z!=xyz[2] || abs(blend-weight)>0.0005 {
            def a=ik.body(w,5)
            def ok=center ? simulation.look(sim,read_f(w,a),read_f(w,a+1),read_f(w,a+2)+1.0,1.0) :
            simulation.look(sim,float(xyz[0]),float(xyz[1]),float(xyz[2]),disable ? 0.0 : blend)
            if ok { st["action"]="physics_pose" }
            else { gui.text_colored(_tr("Cannot update the current recording."),"warn") }
         }
         _prop("Yaw",f"{ik.look_axis(w,4)*57.29578:.1f}°")
         _prop("Pitch",f"{ik.look_axis(w,5)*57.29578:.1f}°")
      }
      if !compact { _motor_panel(scene,sim,compact) }
      gui.text_colored(_tr("Reset physics to edit joints."), "text_dim")
      return st
   }
   mut p = scene.get("pose_layer", {})
   if !p.contains("ids") {
      p = pose.open_skin(scene)
      if !p.contains("ids") { gui.text_colored(_tr("No skin in this scene."), "text_dim") return st }
      st["pose_changed"] = true
   }
   def skins = p.get("skins")
   if !compact && skins.len > 1 {
      def before = bones.index_of(skins, int(p.get("skin")))
      def next = gui.combo_box("pose_skin",_tr("Armature"),p.get("names"),before)
      if before != next {
         p = pose.open_skin(scene,int(skins[next]))
         st["pose_changed"] = true
      }
   }
   def ids = p.get("ids")
   def index = bones.index_of(ids,int(p.get("selected")))
   def choice = gui.combo_box("pose_joint",_tr("Joint"),p.get("labels"),index,0.0,9)
   if choice != index { pose.select_joint(p,int(ids[choice])) }
   if !compact { p["visible"] = gui.checkbox("pose_draw",_tr("Show bones"),p.get("visible",true)) }
   def xyz = pose.angles(p)
   def snapped = bool(st.get("gizmo_snap", false))
   def angle = int(st.get("angle_grid",2))
   def step = _rad_to_deg(grid.increment(1,angle))
   def fields = _numeric3("pose_angles","Local rotation   °",float(xyz[0]),float(xyz[1]),float(xyz[2]),
      snapped ? step : 0.5,-180.0,180.0,_panel_w(st)>=300.0 ? _packed_cell_w(st) : 0.0,snapped ? snap_drag : axis_drag,compact)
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
   if compact {
      gui.layout_row([0.0,0.0],4.0*gui.scale())
      gui.begin_disabled(p.get("undo",[]).len==0)
      if gui.button("pose_undo",_tr("Undo")) && pose.history(p,false) { st["pose_changed"]=true }
      gui.end_disabled()
      gui.begin_disabled(p.get("redo",[]).len==0)
      if gui.button("pose_redo",_tr("Redo")) && pose.history(p,true) { st["pose_changed"]=true }
      gui.end_disabled()
      def armature=bones.index_of(skins,int(p.get("skin")))
      _context_row("Armature",p.get("names",[]).get(armature,""))
      if _group_header("inspect_pose_options","Rig options",false,true) {
         if skins.len>1 {
            def next=gui.combo_box("pose_skin",_tr("Armature"),p.get("names"),armature)
            if next!=armature {
               p=pose.open_skin(scene,int(skins[next]))
               st["pose_changed"]=true
            }
         }
         p["visible"]=gui.checkbox("pose_draw",_tr("Show bones"),p.get("visible",true))
         mut axis=int(p.get("axis",2))
         def width=(gui.remaining_w()-8.0*gui.scale())/3.0
         if _axis_button("pose_x","X",axis==0,width) { axis=0 }
         gui.same_line(4.0*gui.scale())
         if _axis_button("pose_y","Y",axis==1,width) { axis=1 }
         gui.same_line(4.0*gui.scale())
         if _axis_button("pose_z","Z",axis==2,width) { axis=2 }
         p["axis"]=axis
      }
      if _group_header("inspect_pose_reset","Reset & shortcuts",false,true) {
         gui.layout_row([0.0,0.0],4.0*gui.scale())
         if gui.button("pose_zero",_tr("Clear joint")) && pose.set_angles(p,[0.0,0.0,0.0]) { st["pose_changed"]=true }
         if gui.button("pose_clear",_tr("Clear pose")) { pose.reset(p) st["pose_changed"]=true }
         gui.text_colored(_tr("Drag a joint ring to rotate."),"text_dim")
         gui.text_colored(_tr("R rotate · X Y Z lock · Alt R reset"),"text_dim")
      }
      return st
   }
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
   if snapped { st["angle_grid"] = gui.combo_box("pose_step",_tr("Angle"),grid.angle_labels,angle) }
   if gui.button("pose_zero",_tr("Clear joint"),112.0) && pose.set_angles(p,[0.0,0.0,0.0]) { st["pose_changed"] = true }
   gui.same_line()
   if gui.button("pose_clear",_tr("Clear pose"),112.0) { pose.reset(p) st["pose_changed"] = true }
   if gui.button("pose_undo",_tr("Undo"),82.0) && pose.history(p,false) { st["pose_changed"] = true }
   gui.same_line()
   if gui.button("pose_redo",_tr("Redo"),82.0) && pose.history(p,true) { st["pose_changed"] = true }
   gui.text_colored(_tr("Pick a joint and drag its ring."), "text_dim")
   gui.text_colored(_tr("R rotate · X Y Z lock · Alt R reset"), "text_dim")
   _playback_tab(st)
}

fn _transform_tab(any state) dict {
   mut st = state
   def studio=bool(st.get("compact_studio",false))
   if _group_header("inspect_view_transform","Transform gizmo",!studio && bool(st.get("has_scene",false)),studio) {
      mut mode = int(st.get("gizmo_mode", 0))
      if mode < 0 || mode > 2 { mode = 0 }
      gui.text_colored(_tr("G / R / S · direct transform"),"text_dim")
      gui.text_colored(_tr("W / E / T · gizmo tool"),"text_dim")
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
      gui.tooltip(_tr("Hold Ctrl during a drag to snap temporarily"))
      gui.same_line(gap)
      st["gizmo_precise"]=_gizmo_button("inspect_precise","tool_precise","Fine",fine,tool_w,compact) ? !fine : fine
      gui.tooltip(_tr("Hold Shift for quarter-speed motion"))
      gui.same_line(gap)
      st["gizmo_ruler"]=_gizmo_button("inspect_ruler","tool_ruler",studio ? "Grid" : "Ruler",ruler,tool_w,compact) ? !ruler : ruler
      if studio { gui.tooltip(_tr("Show the transform grid")) }
      if gui.collapsing_header("snap_steps", _tr("Snap increments"), snap) {
         def bool across=width>=240.0*scale
         def f64 w=across ? (width-2.0*gap)/3.0 : width
         st["move_grid"] = gui.combo_box("move_grid", _tr("Move"), grid.move_labels, int(st.get("move_grid", 2)), w, 7)
         if across { gui.same_line(gap) }
         st["angle_grid"] = gui.combo_box("angle_grid", _tr("Rotate"), grid.angle_labels, int(st.get("angle_grid", 2)), w, 6)
         if across { gui.same_line(gap) }
         st["scale_grid"] = gui.combo_box("scale_grid", _tr("Scale"), grid.scale_labels, int(st.get("scale_grid", 2)), w, 6)
      }
      st["gizmo_axis"] = axis
      if axis != axis0 { st["gizmo_axis_changed"] = true }
      if !studio {
         def sel0 = bool(st.get("scene_selected", false))
         st["scene_selected"] = gui.checkbox("inspect_scene_selected", _tr("Scene selected"), sel0)
         if sel0 != bool(st.get("scene_selected", sel0)) { st["selection_changed"] = true }
         def rect0 = bool(st.get("selection_rect", true))
         st["selection_rect"] = gui.checkbox("inspect_selection_bounds", _tr("Bounding box"), rect0)
         if rect0 != bool(st.get("selection_rect", rect0)) { st["selection_changed"] = true }
      } elif !bool(st.get("has_scene",false)) {
         ;; The preference is still configurable before a scene is loaded.
         def rect0=bool(st.get("selection_rect",true))
         st["selection_rect"]=gui.checkbox("inspect_selection_bounds",_tr("Bounding box"),rect0)
         if rect0!=bool(st.get("selection_rect",rect0)) { st["selection_changed"]=true }
      }
   }
   st
}

fn _viewport_tab(any state) dict {
   mut st = state
   def compact=bool(st.get("compact_studio",false))
   if _group_header("inspect_viewport_flags","Viewport",true,compact) {
      if !compact { st["stats"] = gui.checkbox("inspect_stats", _tr("Frame profiler (F3)"), bool(st.get("stats", false))) }
      def wire0 = bool(st.get("wire", false))
      st["wire"] = gui.checkbox("inspect_wire", _tr("Wireframe"), wire0)
      if wire0 != bool(st.get("wire", wire0)) { st["wire_changed"] = true }
      st["show_scene"] = gui.checkbox("inspect_show_scene", _tr("Show scene"), bool(st.get("show_scene", false)))
      def cursor0 = bool(st.get("cursor_lock", false))
      st["cursor_lock"] = gui.checkbox("inspect_cursor_lock", _tr("Cursor lock"), cursor0)
      gui.tooltip(_tr("Lock the cursor for free look"))
      if cursor0 != bool(st.get("cursor_lock", cursor0)) { st["cursor_changed"] = true }
      if !bool(st.get("appearance_panel",false)) {
         def bg0 = colorpicker.rgba(st.get("bg", [0, 0, 0, 1]), [0, 0, 0, 1])
         st["bg"] = colorpicker.edit4("inspect_clear_color", "Background", bg0, [0, 0, 0, 1])
         if colorpicker.changed(bg0, st.get("bg", bg0)) { st["bg_changed"] = true }
      }
   }
   st
}

fn _studio_gl(dict st) bool {
   #linux {
      def backend=str.lower(to_str(st.get("backend","")))
      return backend=="gl" || backend=="opengl"
   }
   false
}

fn _studio_lighting_supported(dict st) bool {
   def backend=str.lower(to_str(st.get("backend","")))
   backend=="vk" || backend=="vulkan" || _studio_gl(st)
}

fn _env_tab(any state) dict {
   mut st = state
   def compact=bool(st.get("compact_studio",false))
   if compact || _group_header("inspect_env_mode","Environment",false,false) {
      def env0 = int(st.get("env_mode", 0))
      def items=st.get("env_items",[])
      if items.len>0 { st["env_mode"] = gui.combo_box("inspect_env_mode_combo", _tr("Mode"), items, env0, 0.0, 5) }
      if int(st.get("env_mode", env0)) == 3 && (env0 != 3 || (!compact && int(st.get("skybox_tex", -1)) < 0)) { st["action"] = "ensure_skybox" }
      def sky0 = bool(st.get("skybox_enabled", false))
      def compact_pair=compact && !_studio_gl(st) && _studio_lighting_supported(st) && gui.remaining_w()>=196.0*gui.scale()
      if compact_pair { gui.layout_row([0.0,0.0],4.0*gui.scale()) }
      st["skybox_enabled"] = gui.checkbox("inspect_skybox_draw", _tr(compact_pair ? "Skybox" : "Skybox background"), sky0)
      if compact_pair { gui.tooltip(_tr("Draw the skybox as the viewport background.")) }
      if bool(st.get("skybox_enabled", sky0)) && (!sky0 || (!compact && int(st.get("skybox_tex", -1)) < 0)) { st["action"] = "ensure_skybox" }
      if compact && !_studio_gl(st) && _studio_lighting_supported(st) {
         def overcast=gui.checkbox("studio_overcast",_tr(compact_pair ? "Overcast" : "Overcast environment"),lighting.overcast)
         if compact_pair { gui.tooltip(_tr("Use constant irradiance for the environment probes.")) }
         if lighting.set_overcast(overcast) { st["lighting_changed"]=true }
      }
      if !_studio_gl(st) && _studio_lighting_supported(st) && _group_header("inspect_clouds","Volumetric sky · Auto",false,compact) {
         def cover=gui.slider_float("sky_cover",_tr("Cloud cover"),weather.coverage(),0.0,1.0)
         def speed=gui.slider_float("sky_wind",_tr("Wind speed"),weather.speed(),0.0,4.0)
         def evolve=gui.checkbox("sky_evolve",_tr("Evolving weather"),weather.evolving())
         if weather.configure(cover,speed,evolve) { st["lighting_changed"]=true }
         if gui.button("sky_reset",_tr("Reset weather"),gui.remaining_w()) {
            if weather.configure(0.36,1.0,true) { st["lighting_changed"]=true }
         }
      }
      if !compact || _group_header("inspect_env_mode","Environment resources",false,true) {
         def gap=4.0*gui.scale()
         def width=gui.remaining_w()
         def across=width>=210.0*gui.scale()
         def cell=across ? (width-gap)*0.5 : width
         if gui.button("inspect_env_load", _tr("Load / build"), cell) { st["action"] = "load_skybox" }
         if across { gui.same_line(gap) }
         if gui.button("inspect_env_off", _tr("Lighting off"), cell) { st["env_mode"] = 4 st["action"] = "lighting_off" }
         if _group_header("inspect_env_policy","Environment details",false,compact) {
            _prop("Sky tex", int(st.get("skybox_tex", -1)))
            _prop("Sky spec", int(st.get("skybox_spec_tex", -1)))
            _prop("Studio tex", int(st.get("compare_env_tex", -1)))
            _prop("Neutral tex", int(st.get("neutral_env_tex", -1)))
            def mat_mask=int(st.get("mat_mask",0))
            _prop_bool("Scene env sensitive", bool(st.get("scene_env_sensitive", false)))
            _prop("Optical need", (band(mat_mask, 128 | 256 | 512 | 4096 | 8192 | 32768 | 65536) != 0) ? "yes" : "no")
            _prop_bool("Prefers studio", bool(st.get("pref_studio", false)))
            _prop_bool("Prefers neutral", bool(st.get("pref_neutral", false)))
            _prop_bool("Reflection compare", bool(st.get("pref_reflect", false)))
            _prop_bool("Visible compare", bool(st.get("pref_visible", false)))
            _prop_bool("Optical spec", bool(st.get("pref_optical", false)))
         }
      }
   }
   st
}

fn _studio_sun_controls(dict st) {
   if !_studio_lighting_supported(st) { return }
   def compact=bool(st.get("compact_studio",false))
   if !compact || _group_header("inspect_studio_sun",lighting.override_sun ? "Sun override · on" : "Sun override",false,true) {
      def custom = gui.checkbox("studio_sun", _tr("Override sun"), lighting.override_sun)
      def az = gui.slider_float("studio_azimuth", _tr("Azimuth"), lighting.azimuth, -180.0, 180.0)
      def el = gui.slider_float("studio_elevation", _tr("Elevation"), lighting.elevation, 0.0, 90.0)
      def energy = gui.slider_float("studio_energy", _tr("Sun intensity"), lighting.intensity, 0.0, 25.0)
      def color = gui.color_edit4("studio_color", _tr("Sun color"), [lighting.red,lighting.green,lighting.blue,1.0])
      if lighting.set_sun(custom,az,el,energy,float(color[0]),float(color[1]),float(color[2])) { st["lighting_changed"]=true }
   }
}

fn _studio_controls(dict st) {
   if !_studio_lighting_supported(st) { return }
   def compact=bool(st.get("compact_studio",false))
   if _group_header("inspect_studio",compact ? "Shading & exposure" : "Lighting and shading",false,compact) {
      def preset=options.preset_index()
      def quality=gui.combo_box("studio_preset",_tr("Quality preset"),options.PRESETS,preset,0.0,5)
      if quality!=preset && quality<4 && options.change("preset",float(quality)) { st["lighting_changed"]=true }
      def view = compact ? lighting.display : gui.combo_box("studio_view", _tr("Shading"), lighting.VIEWS, lighting.display, 0.0, 5)
      if compact && gui.remaining_w()>=224.0*gui.scale() { gui.layout_row([0.0,0.0],4.0*gui.scale()) }
      def curve = gui.combo_box("studio_curve", _tr("Tone map"), lighting.TONES, lighting.tone, 0.0, 3)
      def ev = gui.slider_float("studio_ev", _tr("Exposure EV"), lighting.exposure, -8.0, 8.0)
      mut bool shadow=bool(lighting.shadows)
      mut f64 ao=lighting.contact
      mut f64 glow=lighting.bloom
      if !compact || _group_header("inspect_studio_transport","Light transport",false,true) {
         if !compact {
            def sky = gui.checkbox("studio_overcast", _tr("Overcast environment"), lighting.overcast)
            if lighting.set_overcast(sky) { st["lighting_changed"] = true }
         }
         def reflect = gui.checkbox("studio_ssr", _tr("Screen-space reflections"), lighting.reflections)
         if lighting.set_reflections(reflect) { st["lighting_changed"] = true }
         shadow = gui.checkbox("studio_shadows", _tr("Sun shadows"), lighting.shadows)
         if shadow {
            if !_studio_gl(st) {
               def sm=gui.combo_box("studio_shadow_method",_tr("Shadow method"),lighting.SHADOW_METHODS,lighting.shadow_mode,0.0,3)
               if lighting.set_shadow_mode(sm) { st["lighting_changed"]=true }
            }
            def rays=gui.combo_box("studio_contact_rays",_tr("Ray-traced contacts"),lighting.RAY_LEVELS,lighting.contact_rays,0.0,3)
            _=gui.tooltip(_tr("Trace visible depth toward the sun to recover small contact shadows."))
            if lighting.set_contact_rays(rays) { st["lighting_changed"]=true }
            def diameter=gui.slider_float("studio_sun_diameter",_tr("Sun diameter (°)"),lighting.sun_diameter,0.0,12.0)
            if lighting.set_sun_diameter(diameter) { st["lighting_changed"]=true }
         }
         def ao_method=gui.combo_box("studio_ao_method",_tr("Ambient occlusion"),lighting.AO_METHODS,lighting.ao_mode,0.0,3)
         if lighting.set_ao_mode(ao_method) { st["lighting_changed"]=true }
         ao = gui.slider_float("studio_ao", _tr("AO strength"), lighting.contact, 0.0, 3.0)
         def bounce = gui.slider_float("studio_gi", _tr("Indirect light"), lighting.indirect, 0.0, 2.0)
         def radius = gui.slider_float("studio_radius", _tr("Screen light radius"), lighting.radius, 0.02, 1.0)
         if lighting.set_indirect(bounce,radius) { st["lighting_changed"] = true }
         glow = gui.slider_float("studio_bloom", _tr("Emissive bloom"), lighting.bloom, 0.0, 2.0)
      }
      if lighting.set_surface(view,curve,ev,shadow,ao,glow) { st["lighting_changed"]=true }
      if !compact { _studio_sun_controls(st) }
   }
}

fn _view_env_tab(any state) dict {
   mut st=state
   st=_transform_tab(st)
   st=_viewport_tab(st)
   st=_camera_tab(st)
   st=_env_tab(st)
   _studio_controls(st)
   _settings_tab(st)
}

fn _settings_tab(any state) dict {
   mut st = state
   def compact=bool(st.get("compact_studio",false))
   if _group_header("inspect_settings_ui",compact ? "Workspace display" : bool(st.get("appearance_panel",false)) ? "Grid and display" : "Interface",false,compact) {
      if !bool(st.get("appearance_panel",false)) {
         def scale0 = float(st.get("gui_scale", 1.0))
         def gap0 = float(st.get("layout_gap", 0.0))
         st["gui_scale"] = gui.slider_float("inspect_ui_scale", _tr("UI scale (shared)"), scale0, 0.5, 3.00)
         ;; Apply scale through the existing runtime result handler; changing
         ;; the layout scale midway through this panel causes unstable rows.
         if _changed_f64(scale0,float(st.get("gui_scale",scale0)),0.001) {
            st["scale_changed"] = true
            st["layout_changed"] = true
         }
         st["layout_gap"] = float(gui.slider_int("inspect_layout_gap", _tr("Layout gap"), int(gap0), 0, 32))
         if _changed_f64(gap0,float(st.get("layout_gap",gap0)),0.001) { st["layout_changed"] = true }
      }
      st["workspace_grid"] = gui.slider_float("inspect_grid_cell", _tr("Grid cell"), float(st.get("workspace_grid", 24.0)), 8.0, 96.0)
      st["workspace_major"] = gui.slider_int("inspect_grid_major", _tr("Major grid step"), int(st.get("workspace_major", 4)), 2, 10)
      _prop("DPI scale", f"{float(st.get('dpi_scale', 1.0)):.2f}")
      _prop("Fonts", "maplemono.ttf")
      _prop("Font filtering", "linear / smooth")
   }
   compact ? st : _renderer_startup(st)
}

fn _global_tab(any state) dict {
   mut st = state
   def compact=bool(st.get("compact_studio",false))
   def rs=st.get("renderer",dict(0))
   def backend=to_str(st.get("backend",""))
   def backend_label=backend=="vk" ? "Vulkan" : backend=="gl" ? "OpenGL" : backend=="mock" ? "CPU mock" : backend.len>0 ? backend : "unknown"
   if _group_header("inspect_global_status",compact ? "Engine · "+backend_label+" · "+f"{_num(st.get('last_frame_ms',0.0)):.2f} ms" : "Engine overview",true,compact) {
      _scene_prop(compact,"Backend",backend_label)
      _scene_prop(compact,"Frame",f"{_num(st.get('last_frame_ms',0.0)):.2f} ms")
      _scene_prop(compact,"Scene",bool(st.get("has_scene",false)) ? _txt(st.get("scene_name",""),"loaded") : "none")
      if compact {
         _scene_prop(true,"Draws",to_str(rs.get("draws",0))+" · "+to_str(rs.get("triangles","-"))+" tris")
      } else {
         _scene_prop(false,"Frame budget",f"{clamp(_num(st.get('last_frame_ms',0.0)) / 16.667, 0.0, 1.0) * 100.0:.0f}%")
         _scene_prop(false,"Window",to_str(_intv(st.get("win_w",0.0)))+"×"+to_str(_intv(st.get("win_h",0.0))))
         _scene_prop(false,"DPI scale",f"{_num(st.get('dpi_scale',1.0)):.2f}")
         _scene_prop(false,"Draws",rs.get("draws",0))
         _scene_prop(false,"Triangles",rs.get("triangles","-"))
         _scene_prop(false,"Parts",st.get("part_count",0))
      }
   }
   if _group_header("inspect_global_workspace","Viewport & workspace",true,compact) {
      def z=gui.scale()
      def before=[bool(st.get("viewport_helpers",true)),bool(st.get("viewport_grid",true)),bool(st.get("viewport_axes",true)),
         bool(st.get("viewport_transform",true)),bool(st.get("viewport_bounds",true)),bool(st.get("viewport_orientation",true))]
      mut flags=before
      def presets=["All helpers","Clean","Debug","Wireframe","Custom"]
      def p0=int(clamp(float(st.get("viewport_preset",0)),0.0,float(presets.len-1)))
      def p1=gui.combo_box("inspect_global_view_preset",_tr("View helpers"),presets,p0,0.0,5)
      mut wire0=bool(st.get("wire",false))
      if p1!=p0 {
         st["viewport_preset"]=p1
         if p1==0 { flags=[true,true,true,true,true,true] }
         elif p1==1 { flags=[false,false,false,false,false,false] wire0=false }
         elif p1==2 { flags=[true,true,true,true,true,true] wire0=true }
         elif p1==3 { flags=[true,true,true,true,false,false] wire0=true }
      }
      gui.layout_row([0.0,0.0],4.0*z)
      st["viewport_helpers"]=gui.checkbox("inspect_global_helpers",_tr("Helpers"),flags[0])
      st["viewport_grid"]=gui.checkbox("inspect_global_grid",_tr("Grid"),flags[1])
      gui.layout_row([0.0,0.0],4.0*z)
      st["viewport_axes"]=gui.checkbox("inspect_global_axes",_tr("World axes"),flags[2])
      st["viewport_transform"]=gui.checkbox("inspect_global_transform",_tr("Gizmo"),flags[3])
      gui.layout_row([0.0,0.0],4.0*z)
      st["viewport_bounds"]=gui.checkbox("inspect_global_bounds",_tr("Bounds"),flags[4])
      st["viewport_orientation"]=gui.checkbox("inspect_global_orientation",_tr("Orientation"),flags[5])
      def after=[bool(st.get("viewport_helpers",flags[0])),bool(st.get("viewport_grid",flags[1])),bool(st.get("viewport_axes",flags[2])),
         bool(st.get("viewport_transform",flags[3])),bool(st.get("viewport_bounds",flags[4])),bool(st.get("viewport_orientation",flags[5]))]
      if p1!=p0 || before!=after {
         st["viewport_preset"]=p1!=p0 ? p1 : 4
         st["viewport_changed"]=true
      }
      if compact {
         def cell_items=["8","16","24","32","48","64","96"]
         def cell_values=[8.0,16.0,24.0,32.0,48.0,64.0,96.0]
         def major_items=["2×","3×","4×","6×","8×","10×"]
         def major_values=[2,3,4,6,8,10]
         def grid0=float(st.get("workspace_grid",24.0))
         mut cell_i=0
         for i in range(cell_values.len) { if abs(float(cell_values[i])-grid0)<abs(float(cell_values[cell_i])-grid0) { cell_i=i } }
         def cell_n=gui.combo_box("inspect_global_grid_cell_combo",_tr("Grid cell"),cell_items,cell_i,0.0,7)
         st["workspace_grid"]=float(cell_values[cell_n])
         def major0=int(st.get("workspace_major",4))
         mut major_i=0
         for i in range(major_values.len) { if abs(float(major_values[i])-float(major0))<abs(float(major_values[major_i])-float(major0)) { major_i=i } }
         def major_n=gui.combo_box("inspect_global_grid_major_combo",_tr("Major step"),major_items,major_i,0.0,6)
         st["workspace_major"]=int(major_values[major_n])
      } else {
         st["workspace_grid"] = gui.slider_float("inspect_global_grid_cell", _tr("Grid cell"), float(st.get("workspace_grid", 24.0)), 8.0, 96.0)
         st["workspace_major"] = gui.slider_int("inspect_global_grid_major", _tr("Major grid step"), int(st.get("workspace_major", 4)), 2, 10)
      }
      st["wire"]=gui.checkbox("inspect_global_wire",_tr("Wireframe"),wire0)
      if wire0!=bool(st.get("wire",wire0)) { st["wire_changed"]=true st["viewport_preset"]=4 }
   }
   if _group_header("inspect_global_profiler",compact ? "Profiler & diagnostics" : "Performance & diagnostics",true,compact) {
      st["stats"]=gui.checkbox("inspect_global_stats",_tr("Frame profiler (F3)"),bool(st.get("stats",false)))
      mut hud_items=st.get("hud_mode_items",[])
      if !is_list(hud_items) || hud_items.len==0 { hud_items=["Overview","Frame graph","CPU breakdown","Renderer","Scene","All"] }
      if hud_items.len>0 {
         def hud_mode=int(clamp(float(st.get("hud_mode",0)),0.0,float(hud_items.len-1)))
         def next=gui.combo_box("inspect_global_hud_mode",_tr("HUD mode"),hud_items,hud_mode,0.0,6)
         if next!=hud_mode { st["hud_mode_request"]=next }
      }
      def z=gui.scale()
      def flags=[bool(st.get("lab_ui_profile",false)),bool(st.get("lab_gui_trace",false)),
         bool(st.get("lab_group_trace",false)),bool(st.get("lab_input_trace",false))]
      gui.layout_row([0.0,0.0],4.0*z)
      st["lab_ui_profile"]=gui.checkbox("inspect_lab_profile",_tr("UI profile"),flags[0])
      st["lab_gui_trace"]=gui.checkbox("inspect_lab_gui_trace",_tr("GUI trace"),flags[1])
      gui.layout_row([0.0,0.0],4.0*z)
      st["lab_group_trace"]=gui.checkbox("inspect_lab_group_trace",_tr("Group trace"),flags[2])
      st["lab_input_trace"]=gui.checkbox("inspect_lab_input_trace",_tr("Input trace"),flags[3])
      def after=[bool(st.get("lab_ui_profile",flags[0])),bool(st.get("lab_gui_trace",flags[1])),
         bool(st.get("lab_group_trace",flags[2])),bool(st.get("lab_input_trace",flags[3]))]
      if flags!=after { st["lab_flags_changed"]=true }
      if !compact { _prop("Window backend", st.get("window_backend", "")) }
   }
   if _group_header("inspect_global_lab","Developer laboratory",true,compact) {
      def quick=["Quick command…","stats","viewport axes","shading wireframe","Clear command"]
      def q0=int(clamp(float(st.get("lab_preset",0)),0.0,float(quick.len-1)))
      def q1=gui.combo_box("inspect_lab_preset",_tr("Quick command"),quick,q0,0.0,5)
      if q1!=q0 {
         st["lab_preset"]=q1
         st["lab_command"]=q1==1 ? "stats" : q1==2 ? "viewport axes" : q1==3 ? "shading wireframe" : ""
      }
      st["lab_command"]=gui.input_text("inspect_lab_command","Command",to_str(st.get("lab_command","")),"stats, viewport axes, shading wireframe",0.0)
      def enter=gui.focused_id()==gui._wid("inspect_lab_command") && gui.key_pressed(key.KEY_ENTER)
      if gui.button("inspect_lab_exec",_tr("Run"),compact ? gui.remaining_w() : 72.0) || enter {
         if str.strip(to_str(st.get("lab_command",""))).len>0 { st["action"]="lab_exec" }
      }
      def status=to_str(st.get("lab_status",""))
      if status.len>0 { gui.text_colored(status,"text_dim") }
   }
   if !compact { st=_renderer_startup(st) }
   st
}

fn _renderer_startup(dict st) dict {
   def compact=bool(st.get("compact_studio",false))
   def caption=compact && st.contains("msaa") ? "Startup · "+to_str(int(st.get("msaa")))+"× MSAA" : "Renderer startup"
   if _group_header("inspect_settings_renderer",caption,false,compact) {
      gui.text_colored(_tr("Applied on renderer restart."), "text_dim")
      def msaa_idx0 = ui_app.app_msaa_index(int(st.get("msaa", 1)))
      def items=st.get("msaa_items",[])
      if items.len>0 {
         def msaa_idx1 = gui.combo_box("inspect_settings_msaa", _tr("MSAA"), items, msaa_idx0, 0.0, 4)
         st["msaa"] = ui_app.app_msaa_samples(msaa_idx1)
      }
      st["vsync"] = gui.checkbox("inspect_settings_vsync", _tr("VSync"), bool(st.get("vsync", false)))
      st["filter_linear"] = gui.checkbox("inspect_settings_filter", _tr("Linear texture filter"), bool(st.get("filter_linear", false)))
      if !compact { _prop("Backend", st.get("backend", "")) }
      if _group_header("inspect_settings_texture","Texture and cache",false,compact) {
         _prop("NYTRIX_FAST", ui_profile.env_trim_cached("NYTRIX_FAST"))
         _prop("NY_TEX_MIPS", ui_profile.env_trim_cached("NY_TEX_MIPS"))
         _prop("NY_TEX_CACHE", ui_profile.env_trim_cached("NY_TEX_CACHE"))
      }
   }
   st
}

fn _renderer_tab(any state) dict {
   mut st = state
   def compact=bool(st.get("compact_studio",false))
   def rs = st.get("renderer", dict(0))
   if compact {
      _studio_controls(st)
      ;; Actual frame timing stays visible, with detailed counters and
      ;; diagnostics available on demand. Startup options belong here too.
      _context_row("Renderer",_prop_value(rs.get("backend",st.get("backend","")))+" · "+f"{_num(st.get('last_frame_ms',0.0)):.2f} ms")
      if preview.is_live() { _context_row("CPU preview",preview.busy() ? "Live GI · updating" : "Live GI") }
      elif preview.busy() { _context_row("CPU preview","Rendering") }
      if detail.enabled() { _context_row("Distance geometry","Enabled") }
   }
   if _group_header("inspect_antialiasing",compact ? "Post-process AA" : "Antialiasing",!compact || taa.requested() || fxaa.requested(),compact) {
      if options.aa_available() {
         def modes=options.render_choices("aa")
         def before=int(options.value("aa"))
         def mode=gui.combo_box("inspect_aa",_tr("Method"),modes,before,0.0,3)
         if before!=mode && options.change("aa",float(mode)) { st["taa_changed"]=true st["fxaa_changed"]=true }
         if mode==2 && taa.supported() {
            def response=gui.combo_box("inspect_taa_response",_tr("Response"),options.render_choices("taa_motion"),taa.balance(),0.0,3)
            def sharp=gui.slider_float("inspect_taa_sharp",_tr("Sharpness"),taa.sharpen(),0.0,1.0)
            if taa.set_resolve(response,sharp) { st["taa_changed"]=true }
            if taa.failed() { gui.text_colored(_tr("TAA unavailable · FXAA fallback"),"warn") }
            elif !taa.history_ready() { gui.text_colored(_tr("Preparing temporal history"),"text_dim") }
         } elif mode==1 && fxaa.supported() {
            def profile=gui.combo_box("inspect_fxaa_edges",_tr("Edges"),options.render_choices("fxaa_edges"),fxaa.quality(),0.0,3)
            if fxaa.set_quality(profile) { st["fxaa_changed"]=true }
            if fxaa.failed() { gui.text_colored(_tr("FXAA pipeline unavailable"),"warn") }
         }
      } else { gui.text_colored(options.describe("aa"),"text_dim") }
   }
   if compact { st=_renderer_startup(st) }
   if compact { return st }
   _renderer_details(st)
}

fn _renderer_details(dict st) dict {
   def compact=bool(st.get("compact_studio",false))
   def rs=st.get("renderer",dict(0))
   if bool(st.get("has_scene",false)) && gui.collapsing_header("inspect_batches",_tr("Scene batches"),false) {
      def scene=st.get("scene",{})
      _prop("Source",st.get("selected_path",""))
      _prop("Optical start",int(scene.get("gpu_optical_start",0)))
      _prop("Blend start",int(scene.get("gpu_blend_start",0)))
   }
   if _group_header("inspect_renderer_stats",compact ? "Counters" : "Renderer Counters",!compact,compact) {
      if !compact { _prop("Backend", rs.get("backend", st.get("backend", ""))) }
      _props_int_dict(rs, COUNTER_PROPS)
      _prop("Hotspot", _txt(st.get("renderer_hotspot", ""), "steady"))
   }
   if _group_header("inspect_renderer_timing","Timing",!compact,compact) {
      if !compact { _prop("Frame", f"{_num(st.get('last_frame_ms', 0.0)):.3f} ms") }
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
   def compact=bool(st.get("compact_studio",false))
   if _group_header("inspect_diag_runtime",compact ? "Diagnostics" : "Runtime Diagnostics",!compact,compact) {
      _prop("Hovered", _txt(gui.hovered_id(), "idle"))
      _prop("Active", _txt(gui.active_id(), "idle"))
      _prop("Focused", _txt(gui.focused_id(), "idle"))
      _prop("Window", to_str(_intv(st.get("win_w", 0.0))) + "x" + to_str(_intv(st.get("win_h", 0.0))))
      _prop("Terminal", bool(st.get("term_open", false)) ? "open" : "closed")
      _prop("Last dump", _txt(st.get("last_dump", ""), ""))
      if compact { gui.layout_row([0.0,0.0],4.0*gui.scale()) }
      if gui.button("inspect_diag_probe",_tr("Probe"),compact ? 0.0 : 94.0) {
         st["action"]="probe"
         if !compact { return st }
      }
      if !compact { gui.same_line() }
      if gui.button("inspect_diag_retile",_tr("Retile"),compact ? 0.0 : 94.0) { return _action(st,"retile") }
   }
   if gui.collapsing_header("inspect_diag_backends", _tr("Backends"), false) {
      _prop("Window backend", st.get("window_backend", ""))
      _prop("Render backend", st.get("backend", ""))
   }
   st
}

fn _render_diag_tab(any state) dict {
   if bool(state.get("compact_studio",false)) {
      mut st=_renderer_tab(state)
      if _group_header("inspect_render_tools","Ray tracing & geometry",preview.busy() || preview.is_live() || detail.enabled(),true) {
         ;; A delegated preview header defaults open in the legacy page.
         ;; Seed its Studio state closed before calling that shared panel.
         def full=gui._wid("bucket_tools")+"#header"
         def states=gui._widget_state
         if !states.contains(full) { gui._state_set_bool(full,false) }
         if bool(st.get("visibility_locked",false)) {
            gui.text_colored(_tr("Show all parts to use CPU preview and distance geometry."),"text_dim")
         } else {
            preview.panel()
            detail.panel()
         }
      }
      if _group_header("inspect_render_diagnostics","Performance & diagnostics",false,true) {
         st=_renderer_details(st)
         st=_diag_tab(st)
      }
      return st
   }
   if bool(state.get("visibility_locked",false)) {
      gui.text_colored(_tr("Show all parts to use CPU preview and distance geometry."),"text_dim")
   } else {
      detail.panel()
      preview.panel()
   }
   mut st = _renderer_tab(state)
   _diag_tab(st)
}

fn _body_controls(dict st, dict scene) dict {
   def compact=bool(st.get("compact_studio",false))
   def nodes = scene.get("gltf_data", {}).get("gltf", {}).get("nodes", [])
   def copies = scene.get("copies", [])
   mut idx = int(st.get("selected_node", -1))
   if copies.len > 0 {
      mut labels = ["Outliner selection"]
      for row in copies { labels = labels.append("Copy " + to_str(row.get("id"))) }
      def target = gui.combo_box("body_instance", _tr("Target"), labels, int(scene.get("instance", 0)))
      scene["instance"] = target
      if target > 0 { idx = int(copies.get(target-1).get("id")) }
   }
   if idx < 0 { gui.text(_tr("Select a mesh in Hierarchy.")) return st }
   def source = idx < nodes.len ? idx : int(copies.get(idx-nodes.len, {}).get("source", -1))
   def node = nodes.get(source, {})
   if !node.contains("mesh") || node.contains("skin") { gui.text(_tr("Choose a rigid mesh node.")) return st }
   gui.text(to_str(node.get("name", "Mesh")) + "  #" + to_str(idx))
   if !scene.contains("node_drafts") { scene["node_drafts"] = {} }
   def drafts = scene.get("node_drafts")
   def current = scene.get("physics_edits", {}).get(idx, {})
   if !is_dict(drafts.get(idx,0)) { drafts[idx] = dict_clone(current) }
   def spec = drafts.get(idx)
   def mode = gui.combo_box("body_mode", _tr("Motion"), ["Static", "Dynamic", "Kinematic"], int(spec.get("mode", instances.base_mode(node))))
   spec["mode"] = mode
   if mode != 0 && (!compact || _group_header("inspect_body_collider","Collider & surface",false,true)) {
      def shapes = ["auto", "hull", "sdf"]
      def shape = to_str(spec.get("shape", "auto"))
      def next = gui.combo_box("body_shape", _tr("Collider"), ["Auto", "Convex hull", "Concave SDF"], shape == "hull" ? 1 : shape == "sdf" ? 2 : 0)
      spec["shape"] = shapes.get(next)
      if mode == 1 { spec["mass"] = gui.slider_float("body_mass", _tr("Mass"), float(spec.get("mass", 1.0)), 0.05, 40.0) }
      spec["friction"] = gui.slider_float("body_mu", _tr("Friction"), float(spec.get("friction", 0.65)), 0.0, 1.5)
      spec["bounce"] = gui.slider_float("body_e", _tr("Restitution"), float(spec.get("bounce", 0.0)), 0.0, 1.0)
      spec["sensor"] = gui.checkbox("body_sensor", _tr("Sensor"), bool(spec.get("sensor", false)))
   } elif mode==0 { gui.text(_tr("Static triangle BVH")) }
   if _group_header("instance_transform","Node offset",false,compact) {
      spec["local"] = gui.combo_box("node_space", _tr("Space"), ["World", "Local"], spec.get("local", false) ? 1 : 0) == 1
      for axis in ["x","y","z"] {
         spec[axis] = gui.slider_float("node_"+axis, axis, float(spec.get(axis, 0.0)), -5.0, 5.0)
      }
      spec["scale"] = gui.slider_float("node_scale", _tr("Scale"), float(spec.get("scale", 1.0)), 0.1, 4.0)
      for angle in ["pitch", "yaw", "roll"] {
         spec[angle] = gui.slider_float("node_"+angle, angle, float(spec.get(angle, 0.0)), -180.0, 180.0)
      }
   }
   mut cmd = ""
   def across=compact && gui.remaining_w()>=216.0*gui.scale()
   if compact { gui.layout_row(across ? [0.0,0.0,0.0] : [0.0,0.0],4.0*gui.scale()) }
   if gui.button("node_apply",_tr("Apply"),compact ? 0.0 : 74.0) { cmd = "apply" }
   if !compact { gui.same_line() }
   if gui.button("node_spawn",_tr("Duplicate"),compact ? 0.0 : 92.0) { cmd = "spawn" }
   if !compact { gui.same_line() }
   def hidden = bool(current.get("hidden", false))
   if gui.button("node_hide",_tr(hidden ? "Show" : "Hide"),compact ? (across ? 0.0 : gui.remaining_w()) : 64.0) { cmd = hidden ? "show" : "hide" }
   if cmd.len == 0 { return st }
   st["edit_node"] = idx
   st["body_config"] = spec
   st["node_action"] = cmd
   _action(st, "body_edit")
}

def list reactions=["Automatic","Balance","Stumble","Step recovery","Brace","Catch fall","Grab","Flail","Fall","Get up"]

fn _motor_panel(dict scene,dict sim,bool compact=false) {
   def w=sim.get("world",0)
   if !w || !ik.body(w,0) { return }
   def reactive=sim.get("react",false)
   if reactive { _prop("Response",reaction.states[reaction.mode(w)]) }
   if reactive && (!compact || _group_header("inspect_reaction_controls","Reaction controls",false,true)) {
      def old=int(read_f(w,58))
      def next=gui.combo_box("reaction_mode",_tr("Override"),reactions,old,0.0,9)
      if next!=old { _ = simulation.command(scene,"override",next-1) }
      def grip=read_f(w,59)>0.0
      if gui.button("sim_grab",_tr(grip ? "Release hand" : "Pin left hand"),compact ? gui.remaining_w() : 134.0) { _ = simulation.command(scene,grip ? "release" : "grab") }
   }
   if sim.get("recording",false) {
      gui.text_colored(_tr("Set targets before starting a recording."),"text_dim")
      return
   }
   if !_group_header("ik_settings","Full-body IK",false,compact) { return }
   def before=read_f(w,54)
   def gain=gui.slider_float("ik_gain",_tr("Motor gain"),before,0.0,1.0)
   def grounding=gui.slider_float("ik_ground",_tr("Ground feet"),float(sim.get("grounding",1.0)),0.0,1.0)
   if gain!=before || (gain>0.0 && grounding!=read_f(w,55)) {
      sim["grounding"]=grounding
      sim["drive"]=false sim["react"]=false
      _ = ik.enable(w,gain,grounding)
   }
   if gain<=0.0 { gui.text_colored(_tr("Raise motor gain to drive targets."),"text_dim") return }
   def slot=gui.combo_box("ik_target",_tr("Effector"),ik.labels,int(sim.get("effector",1)),0.0,6)
   sim["effector"]=slot
   def a=ik.body(w,slot)
   if !a { gui.text_colored(_tr("No matching bone in this skin."),"warn") return }
   def j=30+slot*4
   def x,y,z=read_f(w,j),read_f(w,j+1),read_f(w,j+2)
   def pos=_numeric3("effector_"+to_str(slot),"World target",x,y,z,0.005,0.0,0.0,100.0,axis_drag,compact)
   def weight=gui.slider_float("ik_weight",_tr("Weight"),read_f(w,j+3),0.0,1.0)
   if gui.button("ik_current",_tr("Use current pose"),compact ? gui.remaining_w() : 154.0) {
      _ = ik.target(w,slot,read_f(w,a),read_f(w,a+1),read_f(w,a+2),weight)
   } elif weight!=read_f(w,j+3) || x!=pos[0] || y!=pos[1] || z!=pos[2] {
      _ = ik.target(w,slot,pos[0],pos[1],pos[2],weight)
   }
}

fn _practice_controls(dict sim) {
   if !_group_header("practice_controls","Museum · movement and range",false,true) { return }
   def body=sim.get("player",{})
   if body.contains("x") {
      def f64 vx=float(body["vx"]),vz=float(body["vz"])
      _context_row("Speed (m/s)",float(int(sqrt(vx*vx+vz*vz)*10.0))/10.0)
      _context_row("Water depth (m)",float(int(float(body.get("water_depth",0.0))*10.0))/10.0)
      _context_row("Targets hit",sim.get("drill",{}).get("score",0))
   }
   def rise=gui.checkbox("practice_rise",_tr("Automatic get-up"),tuning.auto_rise)
   def health=gui.checkbox("practice_health",_tr("Always show health"),tuning.always_health)
   def rest=gui.slider_float("practice_rest",_tr("Rest before rising (s)"),tuning.rest_time,0.25,3.0)
   def delay=gui.slider_float("practice_target",_tr("Target reset (s)"),tuning.reset_delay,1.0,15.0)
   def swim=gui.slider_float("practice_swim",_tr("Swim speed multiplier"),tuning.swim_speed,0.5,2.0)
   def wall=gui.slider_float("practice_wall",_tr("Wall run (s)"),tuning.wall_time,0.5,3.0)
   def zoom=gui.slider_float("practice_zoom",_tr("Relay magnification"),tuning.scope_zoom,1.0,4.0)
   def ridge=gui.slider_float("practice_ridge",_tr("Ridge magnification"),tuning.ridge_zoom,2.0,8.0)
   def hook=gui.slider_float("practice_hook",_tr("Grapple range (m)"),tuning.hook_range,5.0,150.0)
   def gain=gui.slider_float("practice_gain",_tr("Museum volume"),tuning.mix_gain,0.0,1.0)
   def density=gui.slider_float("practice_density",_tr("Lab emissions"),tuning.fx_scale,0.0,1.5)
   tuning.configure(rise,health,rest,delay,swim,wall,zoom,ridge,hook,gain,density)
   tuning.fps_configure(gui.checkbox("practice_fps",_tr("Frame-rate counter"),tuning.show_fps))
   tuning.compass_configure(gui.checkbox("practice_compass",_tr("Compass"),tuning.show_compass))
   tuning.sentries_configure(gui.checkbox("practice_sentries",_tr("Sentries fire at you"),tuning.sentries))
   gui.text_colored(_tr("Gamepad"),"text_dim")
   def look=gui.slider_float("pad_look",_tr("Look speed (deg/s)"),tuning.pad_look,80.0,400.0)
   def curve=gui.slider_float("pad_curve",_tr("Look curve"),tuning.pad_curve,1.0,3.0)
   def boost=gui.slider_float("pad_boost",_tr("Turn boost at full tilt"),tuning.pad_boost,0.0,1.0)
   def ads=gui.slider_float("pad_ads",_tr("Speed down the sights"),tuning.pad_ads,0.25,1.0)
   def invert=gui.checkbox("pad_invert",_tr("Invert vertical look"),tuning.pad_invert)
   tuning.pad_configure(look,curve,boost,ads,invert)
   def rumble=gui.slider_float("pad_rumble",_tr("Rumble strength"),tuning.pad_rumble,0.0,2.0)
   tuning.rumble_configure(rumble,gui.checkbox("pad_triggers",_tr("Adaptive triggers (DualSense)"),tuning.pad_triggers))
   if gui.button("practice_defaults",_tr("Reset practice settings"),gui.remaining_w()) { tuning.reset() }
}

fn _physics_tab(dict st) dict {
   if bool(st.get("visibility_locked",false)) {
      gui.text_colored(_tr("Show all parts to use physics."),"text_dim")
      return st
   }
   def scene = st.get("scene", {})
   def sim = scene.get("physics", {})
   def compact=bool(st.get("compact_studio",false))
   if !scene.contains("gltf_data") {
      gui.text(_tr("Load a glTF scene to simulate."))
      return st
   }
   if scene.get("practice",false) { _practice_controls(sim) }
   mut cmd = ""
   if compact {
      def status=sim.get("recording",false) ? "Recording" : sim.get("playing",false) ? "Playing" : sim.get("world",0) || sim.get("edit_world",0) ? "Paused" : "Ready"
      _context_row("Simulation",status)
      _context_row("Tick",sim.get("frame",0))
   }
   if compact { gui.layout_row([0.0,0.0,0.0],3.0*gui.scale()) }
   if gui.button("sim_run",_tr(sim.get("playing",false) ? "Pause" : "Play"),compact ? 0.0 : 74.0) { cmd = "toggle" }
   if !compact { gui.same_line() }
   if gui.button("sim_one",_tr("Step"),compact ? 0.0 : 64.0) { cmd = "step" }
   if !compact { gui.same_line() }
   if sim.get("edit_world",0) {
      if gui.button("sim_stop",_tr("Stop"),compact ? 0.0 : 72.0) { cmd="stop" }
   } elif gui.button("sim_clear",_tr("Reset"),compact ? 0.0 : 72.0) { cmd="reset" }
   if sim.get("world",0) {
      def rate=gui.combo_box("sim_speed",_tr("Playback speed"),["1×","1/2×","1/4×","1/8×","1/16×"],int(sim.get("speed_index",0)))
      sim["speed_index"]=rate
      sim["rate"]=1.0/float(1<<rate)
   }
   if sim.contains("error") { gui.text(to_str(sim.get("error"))) }
   if !compact || _group_header("inspect_physics_metrics","Simulation details",false,true) {
      if !compact { _prop("Tick",sim.get("frame",0)) }
      _scene_prop(compact,"Physics ms",f"{float(sim.get('ms',0.0)):.2f}")
      _scene_prop(compact,"Active / asleep",to_str(sim.get("active",0))+" / "+to_str(sim.get("sleeping",0)))
      _scene_prop(compact,"Contacts",to_str(sim.get("contacts",0)))
      for line in suite.diagnostics(sim) { gui.text(line) }
   }
   if !compact || _group_header("inspect_physics_recording",sim.get("recording",false) ? "Recording · active" : sim.get("tape",0) ? "Recording · saved" : "Recording",false,true) {
      def tape=bool(sim.get("tape",0))
      if compact && tape { gui.layout_row([0.0,0.0],4.0*gui.scale()) }
      if gui.button("sim_record",_tr(sim.get("recording",false) ? "Restart tape" : "Record"),compact ? (tape ? 0.0 : gui.remaining_w()) : 110.0) { cmd = "record" }
      if tape {
         if !compact { gui.same_line() }
         if gui.button("sim_replay",_tr("Replay"),compact ? 0.0 : 92.0) { cmd = "replay" }
      }
   }
   if int(scene.get("skin_count", 0)) > 0 {
      if !compact || _group_header("inspect_physics_rig",sim.get("ragdoll",false) ? "Ragdoll · active" : "Ragdoll",false,true) {
         if gui.button("sim_rig",_tr("Drop rig"),compact ? gui.remaining_w() : 110.0) { cmd = "ragdoll" }
         if sim.get("ragdoll", false) {
            if !compact { gui.same_line() }
            def on = bool(sim.get("drive", false))
            if gui.checkbox("sim_drive", _tr("Pose drive"), on) != on { cmd = "drive" }
            if sim.get("has_torso", false) {
               def active = bool(sim.get("react", false))
               if gui.checkbox("sim_react", _tr("Reactive pose"), active) != active { cmd = "react" }
               if compact { gui.layout_row([0.0,0.0],4.0*gui.scale()) }
               else { gui.same_line() }
               if gui.button("sim_nudge",_tr("Nudge"),compact ? 0.0 : 72.0) { cmd = "nudge" }
               if gui.button("sim_push",_tr("Push"),compact ? 0.0 : 64.0) { cmd="push" }
               if compact { gui.layout_row([0.0,0.0],4.0*gui.scale()) }
               else { gui.same_line() }
               if gui.button("sim_impact",_tr("Impact"),compact ? 0.0 : 72.0) { cmd="impact" }
               if !compact { gui.same_line() }
               if gui.button("sim_drop",_tr("Drop"),compact ? 0.0 : 64.0) { cmd="drop" }
               _motor_panel(scene,sim,compact)
               if active { _prop("Brace", f"{float(sim.get('brace', 0.0)) * 100.0:.0f}%") }
            }
         }
      }
   }
   def walk = bool(sim.get("walk", false))
   def view = int(sim.get("debug", 0))
   if !compact || _group_header("inspect_physics_display",walk || view!=0 ? "Display & navigation · active" : "Display & navigation",false,true) {
      def int side=int(sim.get("shoulder",0))
      if gui.checkbox("sim_walk",_tr("Walk camera"),walk)!=walk { cmd=walk ? "fly" : "walk" }
      if walk {
         def int mode=side==0 ? 0 : (side>0 ? 1 : 2)
         def int camera=gui.combo_box("sim_shoulder",_tr("View"),["First person","Right shoulder","Left shoulder"],mode)
         if camera!=mode { cmd=["walk","follow","left"][camera] }
         gui.text_colored(_tr("WASD move · Shift run"),"text_dim")
         gui.text_colored(_tr("Space jump / mantle"),"text_dim")
         gui.text_colored(_tr("Ctrl crouch · C prone · Z roll"),"text_dim")
         gui.text_colored(_tr("RMB aim · Q / E lean"),"text_dim")
         def player=sim.get("player",{})
         if player.contains("ground") {
            _prop("Contact",float(player["mantle"])>0.0 ? "Mantle" : player["low"] ? "Prone" : float(player.get("roll",0.0))>0.0 ? "Roll" : player.get("duck",false) ? "Crouched" : player["ground"] ? "Grounded" : (float(player["vy"])>0.0 ? "Jump" : "Falling"))
            _prop("Steps",to_str(player["steps"]))
            if gui.button("sim_kick",_tr("Preview recoil"),gui.remaining_w()) { cmd="kick" }
         }
      }
      def next = gui.combo_box("sim_debug", _tr("Display"), ["Off", "Colliders", "BVH / SDF"], view)
      if next != view { cmd = next == 0 ? "hide" : next == 1 ? "colliders" : "bvh" }
   }
   if cmd.len > 0 {
      st["physics_cmd"] = cmd
      return _action(st, "physics")
   }
   if compact {
      if !_group_header("inspect_physics_body","Rigid body",false,true) {
         return st
      }
   }
   _body_controls(st,scene)
}

fn _shots_tab(any state) dict {
   mut st = state
   def compact=bool(st.get("compact_studio",false))
   def book = st.get("shots", {})
   def scenes = book.get("scenes", [])
   if scenes.len > 1 {
      def scene = int(book.get("scene", 0))
      def next_scene = gui.combo_box("inspect_scene_index", _tr("glTF scene"), scenes, scene, 0.0, 7)
      if next_scene != scene {
         st["scene_idx"] = next_scene
         return _action(st, "subscene")
      }
   }
   if bool(st.get("has_scene", false)) && gui.button("inspect_save_camera", _tr("Save camera copy"), compact ? gui.remaining_w() : 162.0) {
      return _action(st, "save_camera")
   }
   def names = book.get("names", [])
   if names.len == 0 {
      gui.text(_tr("No saved cameras in this scene."))
      if !compact && gui.button("inspect_shots_fit", _tr("Frame scene"), 134.0) { return _action(st, "autofit") }
      return st
   }
   mut idx = int(st.get("shot", -1))
   if compact && idx>=names.len { idx=-1 }
   if compact {
      def label=idx>=0 ? to_str(book.get("labels",names).get(idx,names[idx])) : "Free view"
      _context_row("Last recall",label)
      if idx>=0 {
         def view=_context_record(_list_field(book,"views"),idx)
         if is_dict(view) {
            def authored=camera_context(st.get("scene",{}),int(view.get("node_idx",-1)))
            if authored.len>0 && int(authored.get("index",-1))==int(view.get("camera_idx",-1)) &&
            _group_header("inspect_shot_lens","Authored lens",false,true) {
               for row in authored.get("rows",[]) { _context_row(row[0],row[1]) }
            }
         }
      }
   }
   mut chosen = -1
   def across=compact && idx>=0 && gui.remaining_w()>=216.0*gui.scale()
   if compact { gui.layout_row(across ? [0.0,0.0,0.0] : [0.0,0.0],4.0*gui.scale()) }
   if gui.button("shot_prev", _tr("Previous"), compact ? 0.0 : 86.0) { chosen = shots.resolve(book, idx, "prev") }
   if !compact { gui.same_line() }
   if gui.button("shot_next", _tr("Next"), compact ? 0.0 : 62.0) { chosen = shots.resolve(book, idx, "next") }
   if idx >= 0 {
      if !compact { gui.same_line() }
      if gui.button("shot_reset", _tr("Recall"),compact ? (across ? 0.0 : gui.remaining_w()) : 72.0) { chosen = idx }
   }
   mut target=-1
   if compact {
      if _group_header("inspect_saved_views",_tr("Browse")+" "+to_str(names.len)+" "+_tr("saved views"),false,true) {
         target=wayfinding.draw(book,idx)
      }
   } else {
      gui.text_colored(to_str(names.len)+" "+_tr("saved views"),"text_dim")
      target=wayfinding.draw(book,idx)
   }
   if target >= 0 || chosen >= 0 {
      st["shot"] = target >= 0 ? target : chosen
      return _action(st, "shot")
   }
   st
}

fn _mesh_tab(dict st) dict {
   if bool(st.get("visibility_locked",false)) {
      gui.text_colored(_tr("Show all parts to edit vertices."),"text_dim")
      return st
   }
   mesh_tool.panel(st)
}

fn compact_tabs(f64 width,f64 scale,int count) bool {
   ;; Allow the longest label, Render, 46 logical pixels plus two 6 px insets.
   count<=0 || width<58.0*scale*float(count)
}

fn _studio_identity(dict st,dict context) {
   def z=gui.scale()
   def label=to_str(context.get("title","Scene"))
   def icon=to_str(context.get("icon",""))
   def identity_sprite=icon.len>0 ? icons.icon_sprite(icon) : -1
   def bool has_icon=is_dict(identity_sprite) && int(identity_sprite.get("tex",-1))>=0
   mut scope=_visibility_scope(st)
   def bool has_eye=scope.contains("id")
   def h=max(gui.text_line_height(),(has_eye ? 24.0 : has_icon ? 20.0 : 0.0)*z)
   def rect=gui._layout_rect(gui.remaining_w(),h)
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),rh=float(rect[3])
   def f64 eye_w=has_eye ? min(24.0*z,max(0.0,w-1.0)) : 0.0
   def f64 title_w=max(1.0,w-eye_w-(has_eye ? 4.0*z : 0.0))
   def f64 edge=min(20.0*z,min(rh,title_w))
   def f64 tx=x+(has_icon ? edge+4.0*z : 0.0)
   if gui._rect_intersects(rect,gui._current_clip()) {
      if has_icon { gui._draw_control_icon(identity_sprite,x,y+(rh-edge)*0.5,edge,1.0,false) }
      gui._draw_text_ui_clipped(label,tx,gui._text_center_y_for(gui._font_body(),y,rh),
         gui.theme_color_u32("text"),max(1.0,x+title_w-tx),[x,y,title_w,rh])
   }
   if has_eye {
      def action=to_str(scope.get("action"))
      def detail=to_str(scope.get("detail"))
      if hierarchy.visibility_eye_button(to_str(scope.get("id")),[x+w-eye_w,y,eye_w,rh],
         to_str(scope.get("state")),action,false,true,detail) {
         if _visibility_apply(st,scope) { scope=_visibility_scope(st) }
      }
      if !gui._iw_hovered { gui.tooltip(label) }
   } else { gui.tooltip(label) }
   if bool(st.get("has_scene",false)) {
      def caption=context.get("camera",{}).len>0 ? "Authored scene camera" : to_str(scope.get("caption","Visibility unavailable"))
      def short_caption=gui._text_fit_width(gui._font_body(),caption)>gui.remaining_w() ?
      str.str_replace(caption," (read-only)"," · Locked") : caption
      gui.text(short_caption)
      gui.tooltip(caption+" — "+to_str(scope.get("detail","Visibility is not editable.")))
      _visibility_recovery(st,scope)
   } else {
      gui.text_colored(_tr("Select or load a scene."),"text_dim")
   }
   gui.separator()
}

fn _studio_authored_camera(dict st,dict context) dict {
   def camera=context.get("camera",{})
   if camera.len>0 && _group_header("inspect_selected_camera","Authored camera",false,true) {
      for row in camera.get("rows",[]) { _context_row(row[0],row[1]) }
      def shot=int(context.get("camera_shot",-1))
      if shot>=0 && gui.button("inspect_use_camera",_tr("Use selected camera"),gui.remaining_w()) {
         st["shot"]=shot
         return _action(st,"shot")
      }
      if shot<0 { gui.text_colored(_tr("Not available in the active scene's saved views."),"text_dim") }
   }
   st
}

fn _studio_camera(dict st) dict {
   if !_group_header("inspect_camera","View camera",false,true) { return st }
   st=_camera_tab(st)
   if _group_header("inspect_saved_cameras","Saved cameras",false,true) { st=_shots_tab(st) }
   st
}

fn _studio_lighting(dict st) dict {
   def items=st.get("env_items",[])
   def env=int(st.get("env_mode",-1))
   def caption=env>=0 && env<items.len ? "Lighting · "+to_str(items[env]) : "Lighting"
   if _group_header("inspect_lighting",caption,false,true) {
      st=_env_tab(st)
      _studio_sun_controls(st)
   }
   st
}

fn _studio_finish_reveal(bool material) {
   ;; Use the real laid-out header offset, not a row-count approximation:
   ;; expanded groups above it can have arbitrary heights. end_window
   ;; records the new scroll offset with the same measured content height.
   if _reveal_group!="" && _reveal_y>=0.0 {
      def win=gui._current_window_state()
      if is_dict(win) && win.get("scrollable",true) {
         def old=float(win.get("scroll_y",0.0))
         def content=max(0.0,gui._current_cursor_y_cache-gui._current_body_y_cache)
         def max_scroll=max(0.0,content-float(win.get("body_h",0.0)))
         def next=clamp(_reveal_y,0.0,max_scroll)
         win["scroll_y"]=next
         win["body_y"]=gui._current_body_y_cache+old-next
         win["cursor_y"]=gui._current_cursor_y_cache+old-next
         gui._sync_current_layout_cache(win)
      }
      if !material { _request_component_focus(gui._wid(_reveal_group)+"#header") }
   }
   _reveal_group=""
   _reveal_y=-1.0
}

fn _object_stack(dict st,bool focus_material) dict {
   ;; What belongs to the selected object, as plain groups. Sky, camera,
   ;; rendering and the rest have their own dock windows (ui/sections.ny).
   def nav=gui._wid("inspector_navigation")
   mut int current=int(st.get("tab",0))
   if current!=5 && current!=6 { current=0 }
   def bool jump=bool(st.get("focus_property",false)) || current!=int(gui._state_get_num(nav,"tab",-1.0))
   st["focus_property"]=false
   st["tab"]=current
   _reveal_group=focus_material ? "inspect_scene_material" : (jump && current>0 ? (current==5 ? "inspect_pose" : "inspect_mesh_editor") : "")
   _reveal_y=-1.0
   if jump || focus_material {
      gui.close_all_popups()
      if current!=5 { gui._state_set_bool(gui._wid("inspect_pose")+"#header",false) }
      if current!=6 { gui._state_set_bool(gui._wid("inspect_mesh_editor")+"#header",false) }
   }
   def context=scene_context(st)
   _studio_defaults=_studio_default_groups(st,context)
   _studio_defaults["inspect_object_transform"]=true
   _studio_identity(st,context)
   st=_studio_authored_camera(st,context)
   st=_scene_tab(st,context,focus_material)
   def scene=st.get("scene",{}),doc=_scene_gltf_root(scene)
   def loaded=bool(st.get("has_scene",false))
   if (loaded && (int(scene.get("skin_count",0))>0 || _list_field(doc,"skins").len>0 || scene.contains("pose_layer"))) || current==5 {
      if _group_header("inspect_pose","Pose",false,true) {
         st["tab"]=5
         gui._state_set_bool(gui._wid("inspect_mesh_editor")+"#header",false)
         st=_pose_tab(st)
      } elif int(st.get("tab",0))==5 { st["tab"]=0 }
   }
   if (loaded && _list_field(doc,"meshes").len>0) || current==6 {
      if _group_header("inspect_mesh_editor","Mesh and vertices",false,true) {
         st["tab"]=6
         gui._state_set_bool(gui._wid("inspect_pose")+"#header",false)
         st=_mesh_tab(st)
      } elif int(st.get("tab",0))==6 { st["tab"]=0 }
   }
   _studio_finish_reveal(focus_material)
   _studio_defaults={}
   gui._state_set_num(nav,"tab",float(st.get("tab",0)))
   st
}

fn _studio_stack(dict st,bool focus_material) dict {
   def nav=gui._wid("inspector_navigation")
   def current=int(clamp(float(st.get("tab",0)),0.0,7.0))
   def previous=int(gui._state_get_num(nav,"tab",-1.0))
   def jump=bool(st.get("focus_property",false)) || current!=previous
   st["focus_property"]=false
   _reveal_group=focus_material ? "inspect_scene_material" : jump ?
   ["","inspect_lighting","inspect_rendering","inspect_camera","inspect_physics","inspect_pose","inspect_mesh_editor","inspect_global"].get(current,"") : ""
   _reveal_y=-1.0
   if jump || focus_material {
      gui.close_all_popups()
      if current!=5 { gui._state_set_bool(gui._wid("inspect_pose")+"#header",false) }
      if current!=6 { gui._state_set_bool(gui._wid("inspect_mesh_editor")+"#header",false) }
      if current==0 && !focus_material {
         def win=gui._current_window_state()
         if is_dict(win) && win.get("scrollable",true) {
            def old=float(win.get("scroll_y",0.0))
            win["scroll_y"]=0.0
            win["body_y"]=gui._current_body_y_cache+old
            win["cursor_y"]=gui._current_cursor_y_cache+old
            gui._sync_current_layout_cache(win)
         }
      }
      if current==3 { gui._state_set_bool(gui._wid("inspect_saved_cameras")+"#header",true) }
      if current==2 && (preview.busy() || preview.is_live()) {
         gui._state_set_bool(gui._wid("inspect_render_tools")+"#header",true)
         gui._state_set_bool(gui._wid("bucket_tools")+"#header",true)
      }
   }
   def context=scene_context(st)
   _studio_defaults=_studio_default_groups(st,context)
   def inset=4.0*gui.scale()
   if _studio_category("inspect_selection","Selection / Object",true,focus_material || (jump && current==0)) {
      gui.indent(inset)
      _studio_identity(st,context)
      st=_studio_authored_camera(st,context)
      st=_scene_tab(st,context,focus_material)
      gui.unindent()
   }
   def world_jump=jump && (current==1 || current==3)
   def env=to_str(st.get("env_items",[]).get(int(st.get("env_mode",-1)),""))
   def world_title=_studio_category_caption("inspect_world","World & environment",env.len>0 ? "World · "+env : "",world_jump)
   if _studio_category("inspect_world",world_title,false,world_jump) {
      gui.indent(inset)
      st=_studio_lighting(st)
      st=_studio_camera(st)
      st=_settings_tab(st)
      gui.unindent()
   }
   def backend=to_str(st.get("backend",""))
   def render_label=backend=="vk" ? "Vulkan" : backend=="gl" ? "OpenGL" : backend=="mock" ? "CPU mock" : backend
   def render_title=_studio_category_caption("inspect_rendering","Render settings",render_label.len>0 ? "Render · "+render_label : "")
   if _studio_category("inspect_rendering",render_title) {
      gui.indent(inset)
      st=_render_diag_tab(st)
      gui.unindent()
   }
   def global_jump=jump && current==7
   if _studio_category("inspect_global","Engine & developer lab",false,global_jump) {
      gui.indent(inset)
      st=_global_tab(st)
      gui.unindent()
   }
   def scene=st.get("scene",{})
   def loaded=bool(st.get("has_scene",false))
   def doc=_scene_gltf_root(scene)
   def has_rig=loaded && (int(scene.get("skin_count",0))>0 || _list_field(doc,"skins").len>0 ||
      scene.get("physics",{}).get("ragdoll",false) || scene.contains("pose_layer"))
   def has_physics=loaded && is_dict(scene.get("gltf_data",0))
   def has_animation=loaded && (int(st.get("anim_count",0))>0 || scene.get("timeline",{}).get("names",[]).len>0)
   mut bool has_mesh=false
   def meshes=_list_field(doc,"meshes")
   if loaded && meshes.len>0 {
      for node in _list_field(doc,"nodes") {
         if !is_dict(node) { continue }
         def mesh_idx=int(node.get("mesh",-1))
         if mesh_idx>=0 && mesh_idx<meshes.len && !node.contains("skin") { has_mesh=true break }
      }
   }
   if has_animation || has_physics || has_rig || has_mesh || current>=4 {
      if _studio_category("inspect_editing_tools","Editing tools",false,jump && current>=4) {
         gui.indent(inset)
         if has_animation { st=_playback_tab(st,false) }
         if has_physics || current==4 {
            if _group_header("inspect_physics","Physics",false,true) { st=_physics_tab(st) }
         }
         if has_rig || current==5 {
            if _group_header("inspect_pose","Pose",false,true) {
               st["tab"]=5
               gui._state_set_bool(gui._wid("inspect_mesh_editor")+"#header",false)
               st=_pose_tab(st)
            } elif int(st.get("tab",0))==5 { st["tab"]=0 }
         }
         if has_mesh || current==6 {
            if _group_header("inspect_mesh_editor","Mesh / vertex tools",false,true) {
               st["tab"]=6
               gui._state_set_bool(gui._wid("inspect_pose")+"#header",false)
               st=_mesh_tab(st)
            } elif int(st.get("tab",0))==6 { st["tab"]=0 }
         }
         gui.unindent()
      } elif current==5 || current==6 {
         ;; A folded tools category also exits the active viewport editor,
         ;; just as folding its pose or mesh component does. Sessions remain.
         st["tab"]=0
         gui._state_set_bool(gui._wid("inspect_pose")+"#header",false)
         gui._state_set_bool(gui._wid("inspect_mesh_editor")+"#header",false)
      }
   }
   _studio_finish_reveal(focus_material)
   _studio_defaults={}
   gui._state_set_num(nav,"tab",float(st.get("tab",0)))
   st
}

fn _clock_label(f64 hour) str {
   def int minutes=int(60.0*hour+0.5)%1440
   def int h=minutes/60,m=minutes%60
   (h<10 ? "0" : "")+to_str(h)+":"+(m<10 ? "0" : "")+to_str(m)
}

fn _time_page(dict st) dict {
   def f64 hour=daylight.clock_hour,span=daylight.clock_minutes
   def f64 z=gui.scale()
   _context_row("Daylight",_clock_label(hour))
   def bool manual=lighting.override_sun
   if manual {
      gui.text_colored(_tr("Sun override is active."),"text_dim")
      if gui.button("clock_use_sky",_tr("Use sky lighting"),gui.remaining_w()) {
         _=lighting.set_sun(false,lighting.azimuth,lighting.elevation,lighting.intensity,lighting.red,lighting.green,lighting.blue)
         st["lighting_changed"]=true
      }
   } elif !daylight.live() { gui.text_colored(_tr("For outdoor scenes"),"text_dim") }
   mut f64 at=gui.slider_float("clock_hour",_tr("Hour"),hour,0.0,23.983333)
   mut f64 length=gui.slider_float("clock_length",_tr("Day · min"),span,0.0,max(120.0,span))
   gui.tooltip(_tr("Real minutes per full day. Zero holds the sun still."))
   def bool slim=gui.remaining_w()<228.0*z
   def list marks=["Dawn","Noon","Dusk","Night"]
   def list hours=[6.0,12.0,19.5,23.0]
   for i in range(4) {
      if slim && i%2==0 { gui.layout_row([0.0,0.0],3.0*z) }
      if !slim && i==0 { gui.layout_row([0.0,0.0,0.0,0.0],3.0*z) }
      if gui.small_button("clock_mark_"+to_str(i),marks[i],0.0) { at=hours[i] }
      gui.tooltip(_clock_label(hours[i]))
   }
   gui.layout_row([0.0,0.0],3.0*z)
   if gui.small_button("clock_hold",span>0.0 ? "Hold" : "Run",0.0) {
      if span>0.0 { gui._state_set_num(gui._wid("clock_hold"),"speed",span) length=0.0 }
      else { length=float(gui._state_get_num(gui._wid("clock_hold"),"speed",24.0)) }
   }
   if gui.small_button("clock_restore",_tr("Reset"),0.0) { at= -1.0 length= -1.0 }
   gui.tooltip(_tr("Return to the scene clock"))
   if _changed_f64(hour,at) || _changed_f64(span,length) {
      daylight.configure(at,length)
      st["lighting_changed"]=true
   }
   gui.separator()
   if int(st.get("anim_count",0))>0 || st.get("scene",{}).get("timeline",{}).get("names",[]).len>0 {
      st=_playback_tab(st,true)
   } else { gui.text_colored(_tr("No animation clips"),"text_dim") }
   st
}

;; One page of a dock window. It reuses the widget ids, selection and
;; editing sessions of the disclosure stack.
fn _studio_page(dict st,int page,bool focus_material) dict {
   def bool jump=bool(st.get("focus_property",false))
   st["focus_property"]=false
   def context=scene_context(st)
   _studio_defaults=_studio_default_groups(st,context)
   _studio_defaults["inspect_view_playback"]=true
   _reveal_group="" _reveal_y= -1.0
   if jump {
      if page==0 { gui._state_set_bool(gui._wid("inspect_object_transform")+"#header",true) }
      if page==8 { gui._state_set_bool(gui._wid("inspect_view_playback")+"#header",true) }
      if page==2 && (preview.is_live() || preview.busy()) {
         gui._state_set_bool(gui._wid("inspect_render_tools")+"#header",true)
         gui._state_set_bool(gui._wid("bucket_tools")+"#header",true)
      }
   }
   match page {
      0 -> { _studio_identity(st,context) st=_studio_authored_camera(st,context) st=_scene_tab(st,context,false) }
      1 -> {
         environs.draw(st)
         if _group_header("inspect_env_source","Sky image and reflections",!_studio_lighting_supported(st),true) { st=_env_tab(st) }
         st=_settings_tab(st)
      }
      11 -> { looks.draw(st) }
      12 -> { debugviews.draw(st) }
      2 -> { st=_render_diag_tab(st) }
      3 -> { st=_camera_tab(st) st=_shots_tab(st) }
      4 -> { st=_physics_tab(st) }
      5 -> { st=_pose_tab(st) }
      6 -> { st=_mesh_tab(st) }
      7 -> { st=_global_tab(st) }
      8 -> { st=_time_page(st) }
      9 -> {
         _studio_identity(st,context)
         def scene=st.get("scene",{})
         if _scene_materials(scene).len==0 && _scene_mat_records(scene).len==0 { gui.text_colored(_tr("No editable materials"),"text_dim") }
         else { st=_material_section(st,jump || focus_material) }
      }
      10 -> { st=_renderer_details(st) st=_diag_tab(st) }
   }
   _studio_defaults={}
   st
}

fn draw_body(any state) dict {
   "Draws the inspector body and returns updated state plus an optional action."
   mut st = is_dict(state) ? state : dict(0)
   st["action"] = ""
   def focus_material=bool(st.get("focus_material",false))
   if focus_material {
      st["focus_material"]=false
      st["tab"]=0
      gui.close_all_popups()
   }
   def items=st.get("tab_items",TAB_ITEMS)
   def tabs=ui_profile.env_trim_cached("NY_UI_LANG")=="it" && items==TAB_ITEMS ? it.tabs : items
   def current=int(st.get("tab",0))
   def compact=bool(st.get("compact_studio",false))
   if compact {
      def int page=int(st.get("studio_page",-1))
      if page>=0 { return _studio_page(st,page,focus_material) }
      if bool(st.get("own_windows",false)) { return _object_stack(st,focus_material) }
      return _studio_stack(st,focus_material)
   }
   if compact_tabs(gui.remaining_w(),gui.scale(),tabs.len) {
      st["tab"]=gui.combo_box("inspector_section",_tr("Section"),tabs,current,0.0,tabs.len)
   } else { st["tab"]=gui.tab_strip("inspector_tabs",tabs,current,0.0,30.0*gui.scale()) }
   match int(st.get("tab", 0)) {
      0 -> { return _scene_tab(st,nil,focus_material) }
      1 -> { return _view_env_tab(st) }
      3 -> { return _shots_tab(st) }
      4 -> { return _physics_tab(st) }
      5 -> { return _pose_tab(st) }
      6 -> { return _mesh_tab(st) }
      7 -> { return _global_tab(st) }
      _ -> { return _render_diag_tab(st) }
   }
}

#main {
   def out = draw_body({"tab": 0, "tab_items": TAB_ITEMS, "renderer": {"draws": 2}})
   assert(is_dict(out) && int(out.get("tab", -1)) >= 0, "viewer inspector body")
   print("✓ viewer inspector self-test passed")
}
