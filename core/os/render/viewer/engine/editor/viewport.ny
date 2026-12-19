;; Contextual controls for the Studio viewport. The caller owns camera,
;; selection and overlay state; menus return edits and one-shot requests.
module core.os.render.viewer.engine.editor.viewport(draw,draw_view_rows,draw_inspector_rows,draw_tool_rows,preferred_width,compact_width,compact_body_width,preferred_body_width,menu_row,draw_row,frame_rows,projection_rows,direction_rows,helper_row,helper_reset_row,mode_rows,direct_rows,draw_direct_menu,direct_menu_hint,snap_row,stats_row,history_rows,selection_rows,property_row,property_count,pass_exit_row)
use core
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.viewer.toolkit.icons as icons
use core.os.render.viewer.geometry.snapping as grid

;; Shared, read-only descriptions. The toolbar applies local state edits,
;; while the context/legacy menus return the existing command strings.
;; Keep presentation IDs and route-specific availability at the call site.
fn menu_row(str id,str label,str action,str group="",str shortcut="",bool enabled=true,bool checked=false,str icon="") dict {
   {"id":id,"label":label,"action":action,"group":group,"shortcut":shortcut,
      "enabled":enabled,"checked":enabled && checked,"icon":icon}
}

fn draw_row(dict row,str id="",str label="") bool {
   def icon=to_str(row.get("icon",""))
   def enabled=bool(row.get("enabled",false)) && row.get("action","")!=""
   gui.menu_item(id=="" ? row["id"] : id,label=="" ? row["label"] : label,row.get("shortcut",""),
      enabled && bool(row.get("checked",false)),enabled,nil,icon=="" ? nil : icons.icon_sprite(icon)) && enabled
}

fn frame_rows(dict st,str group="camera") list {
   def loaded=bool(st.get("has_scene",false))
   [menu_row("frame","Frame scene","focus",group,"F",loaded,false,"frame_selection"),
      menu_row("fit","Fit scene","autofit",group,"",loaded,false,"frame_selection")]
}

fn projection_rows(dict st) list {
   def known=st.contains("ortho") || st.contains("is_ortho")
   def ortho=bool(st.get("ortho",st.get("is_ortho",false)))
   [menu_row("perspective","Perspective","persp on","camera","",true,known && !ortho,"projection_perspective"),
      menu_row("orthographic","Orthographic","ortho on","camera","",true,known && ortho,"projection_ortho")]
}

fn direction_rows(dict st) list {
   def loaded=bool(st.get("has_scene",false))
   def current=to_str(st.get("view_direction",""))
   mut list rows=[]
   for entry in [["front","Front"],["back","Back"],["left","Left"],["right","Right"],["top","Top"],["bottom","Bottom"]] {
      def id=to_str(entry[0])
      rows=rows.append(menu_row("view_"+id,entry[1],"view "+id,"direction","",loaded,current==id))
   }
   rows
}

def list _helpers=[
   ["helpers","Viewport helpers","eye"],["grid","Grid","asset_grid"],["axes","Axes",""],
   ["bounds","Selection bounds",""],["transform","Transform gizmo",""],["orientation","Orientation widget",""]
]

fn helper_row(dict st,str name,bool fallback=false) dict {
   for entry in _helpers {
      if entry[0]==name {
         return menu_row(name,entry[1],"viewport "+name,"display","",true,bool(st.get(name,fallback)),entry[2])
      }
   }
   {}
}

fn helper_reset_row() dict {
   menu_row("viewport_reset","Reset viewport helpers","viewport reset","display")
}

;; W/E/T chooses a persistent gizmo. G/R/S starts a one-shot scene-root
;; transform; the runtime owns pointer capture, axis, confirm and cancel.
def list _modes=[
   ["move","Move","W","tool_move","G","grab","Grab scene root"],
   ["rotate","Rotate","E","tool_rotate","R","rotate","Rotate scene root now"],
   ["scale","Scale","T","tool_scale","S","scale","Scale scene root now"]
]

fn mode_rows(dict st,bool select_root=false) list {
   def loaded=bool(st.get("has_scene",false))
   def selected=loaded && bool(st.get("selected",false))
   mut list rows=[]
   for i in range(_modes.len) {
      def entry=_modes[i]
      rows=rows.append(menu_row(entry[0],to_str(entry[1])+" gizmo","gizmo "+to_str(entry[0]),"transform",entry[2],
         loaded && (selected || select_root),selected && int(st.get("mode",select_root ? 0 : -1))==i,entry[3]))
   }
   rows
}

fn direct_menu_hint() str {
   "Direct scene transform: G grab, R rotate, S scale. Move mouse; X/Y/Z axis; Shift fine, Ctrl snap. Click or Enter confirms; RMB or Esc cancels."
}

fn direct_rows(dict st) list {
   ;; The runtime supplies the authoritative gate (mesh/pose modes, pass
   ;; inspection, pointer ownership, and root selection). Unknown state
   ;; must never advertise an available direct operation.
   def pass_id=to_str(st.get("pass",""))
   def ready=bool(st.get("direct_transform",false)) && bool(st.get("has_scene",false)) &&
      (bool(st.get("selected",false)) || bool(st.get("part_selected",false))) && !bool(st.get("asset_preview",false)) &&
      (pass_id=="" || pass_id=="normal")
   mut list rows=[]
   for entry in _modes {
      rows=rows.append(menu_row("direct_"+to_str(entry[0]),entry[6],"transform "+to_str(entry[5]),
         "direct_transform",entry[4],ready,false,entry[3]))
   }
   rows
}

fn draw_direct_menu(str id,list rows,str prefix="") str {
   "One shared menu for immediate scene-root transforms and their gesture help."
   if !gui.begin_menu(id,"Direct transform (G/R/S)",true,nil,"tool_transform") { return "" }
   mut str action=""
   for row in rows {
      if draw_row(row,prefix+to_str(row["id"])) { action=row["action"] }
      else { gui.tooltip(row["enabled"] ? direct_menu_hint() : "Select a scene root or mesh part in the normal scene view.") }
   }
   if action=="" {
      gui.menu_separator()
      gui.text_colored("Move mouse · Click / Enter accepts","text_dim")
      gui.text_colored("Esc / RMB cancels · X/Y/Z axis","text_dim")
      gui.text_colored("Shift fine · Ctrl snap","text_dim")
   }
   gui.end_menu()
   action
}

fn snap_row(dict st,bool require_scene=false) dict {
   menu_row("snap","Snap to increments","snap","transform","Shift+Tab",
      !require_scene || bool(st.get("has_scene",false)),bool(st.get("snap",false)),"tool_snap")
}

fn stats_row(dict st) dict {
   menu_row("stats","Frame statistics","stats","display","F3",true,bool(st.get("stats",false)),"gauge")
}

fn pass_exit_row(dict st,bool allow_unknown=false) dict {
   def pass_id=to_str(st.get("pass",""))
   def enabled=(allow_unknown && !st.contains("pass")) || (pass_id.len>0 && pass_id!="normal")
   menu_row("pass_normal","Exit pass inspection","pass normal","display","",enabled,false,"shading")
}

fn history_rows(dict st) list {
   def loaded=bool(st.get("has_scene",false))
   [menu_row("undo","Undo transform","undo","history","Ctrl+Z",loaded && bool(st.get("undo",false)),false,"undo"),
      menu_row("redo","Redo transform","redo","history","Ctrl+Y",loaded && bool(st.get("redo",false)),false,"redo")]
}

fn selection_rows(dict st,bool select_root=false) list {
   def loaded=bool(st.get("has_scene",false))
   def selected=loaded && bool(st.get("selected",false))
   [menu_row("select","Select scene","select","selection","Q",loaded && (select_root || !selected)),
      menu_row("deselect","Deselect scene","deselect","selection","",selected)]
}

def list _property_labels=["Scene","Viewport & lighting","Rendering","Saved cameras","Physics","Pose","Mesh","Global"]
def list _property_icons=["inspector","sliders","shading","asset_camera","","","asset_model","preferences"]

fn property_count() int { _property_labels.len }

fn property_row(int index,str id="",str label="",str group="",bool enabled=true) dict {
   menu_row(id=="" ? "property_"+to_str(index) : id,label=="" ? to_str(_property_labels[index]) : label,
      "properties "+to_str(index),group,"Alt+"+to_str(index+1),enabled,false,_property_icons[index])
}

fn _toggle(dict st,str key,str label,bool fallback=false,str shortcut="",str icon="") {
   def checked=bool(st.get(key,fallback))
   if draw_row(menu_row(key,label,key,"",shortcut,true,checked,icon),"viewport_"+key) { st[key]=!checked }
}

fn _choice(dict st,str key,str label,list labels,int fallback=0,list shortcuts=[]) {
   def current=int(st.get(key,fallback))
   def selected=to_str(labels.get(current,labels.get(fallback,"")))
   if gui.begin_menu("viewport_"+key,label+": "+selected) {
      for i in range(labels.len) {
         if gui.menu_item("choice_"+to_str(i),labels[i],shortcuts.get(i,""),current==i) { st[key]=i }
      }
      gui.end_menu()
   }
}

fn _projection(dict st) {
   for row in projection_rows(st) {
      def target=row["id"]=="orthographic"
      if draw_row(row,target ? "viewport_ortho" : "viewport_perspective") { st["ortho"]=target }
   }
   def ortho=bool(st.get("ortho",st.get("is_ortho",false)))
   def fov=float(st.get("fov",60.0))
   if gui.begin_menu("viewport_fov",f"Field of view: {fov:.1f}°",!ortho) {
      for degrees in [15,30,45,60,75,90,120] {
         if gui.menu_item("fov_"+to_str(degrees),to_str(degrees)+"°","",abs(fov-float(degrees))<0.01) { st["fov"]=float(degrees) }
      }
      gui.end_menu()
   }
}

fn _directions(dict st) {
   for row in direction_rows(st) {
      if draw_row(row,"viewport_"+to_str(row["id"])) { st["action"]=row["id"] }
   }
}

fn draw_view_rows(dict st) {
   "Projection, framing and navigation rows for the shared View menu."
   ;; An asset preview owns its own camera and has no scene transform.
   ;; Frame statistics remains a global view option in either center mode.
   if !bool(st.get("asset_preview",false)) {
      def ortho=bool(st.get("ortho",st.get("is_ortho",false)))
      def loaded=bool(st.get("has_scene",false))
      if gui.begin_menu("viewport_projection",ortho ? "Orthographic" : "Perspective",true,nil,ortho ? "projection_ortho" : "projection_perspective") {
         _projection(st)
         gui.end_menu()
      }
      if gui.begin_menu("viewport_directions","Camera direction",loaded,nil,"asset_camera") {
         _directions(st)
         gui.end_menu()
      }
      if gui.begin_menu("viewport_framing","Frame",true,nil,"frame_selection") {
         def frames=frame_rows(st)
         if draw_row(frames[0],"viewport_frame_selection","Frame selection") { st["action"]="frame_selection" }
         if gui.menu_item("viewport_frame_scene","Frame scene","",false,loaded,nil,icons.icon_sprite("frame_selection")) { st["action"]="frame_scene" }
         if draw_row(frames[1],"viewport_fit_scene") { st["action"]="fit_scene" }
         gui.end_menu()
      }
   }
   if draw_row(stats_row(st),"viewport_stats") { st["stats"]=!bool(st.get("stats",false)) }
}

fn _gizmos(dict st) {
   ;; Individual preferences remain editable while helpers are hidden.
   ;; Restoring the master switch therefore preserves the chosen overlay set.
   if draw_row(helper_row(st,"helpers",true),"viewport_helpers","Show helpers") { st["helpers"]=!bool(st.get("helpers",true)) }
   if gui.begin_menu("viewport_layers","Helper visibility",true,nil,"layers") {
      for entry in _helpers {
         def name=to_str(entry[0])
         if name=="helpers" { continue }
         def label=name=="axes" ? "World axes" : name=="orientation" ? "Orientation gizmo" : ""
         if draw_row(helper_row(st,name,true),"viewport_"+to_str(name),label) { st[name]=!bool(st.get(name,true)) }
      }
      gui.end_menu()
   }
   if draw_row(helper_reset_row(),"viewport_reset_helpers","Reset helpers") {
      for entry in _helpers { st[entry[0]]=true }
   }
}

fn _mode_label(dict st) str {
   to_str(_modes.get(int(st.get("mode",0)),_modes[0])[1])
}

fn _mode_icon(dict st) str {
   to_str(_modes.get(int(st.get("mode",0)),_modes[0])[3])
}

mut int _active_header_rev = -1
mut any _active_header_style = nil

fn _active_header(bool active) any {
   ;; A persistent surface and accent edge communicate checked state even
   ;; when a monochrome icon is not hovered. Keep normal hover/press styles.
   if !active { return nil }
   def int rev = gui.theme_revision()
   if rev != _active_header_rev || _active_header_style == nil {
      _active_header_style = {"active":{"background":gui.theme_color("surface_hover"),"border":gui.theme_color("accent")}}
      _active_header_rev = rev
   }
   _active_header_style
}

fn _transform(dict st) {
   def loaded=bool(st.get("has_scene",false))
   def modes=mode_rows(st,true)
   for i in range(modes.len) {
      def row=modes[i]
      def name=to_str(row["id"])
      if draw_row(row,"viewport_mode_"+name) {
         st["mode"]=i
         st["action"]="transform_"+name
      }
   }
   _choice(st,"axis","Axis",["Free","X","Y","Z"],0,["","X","Y","Z"])
   gui.menu_separator()
   ;; Keep the persistent modes in their original popup scope. The direct
   ;; submenu adds no toolbar controls and remains reachable at narrow sizes.
   def direct=draw_direct_menu("viewport_direct_menu",direct_rows(st),"viewport_")
   if direct!="" { st["action"]=direct }
   if gui.begin_menu("viewport_root_actions","Scene root",true,nil,"tree") {
      def selection=selection_rows(st,true)
      if draw_row(selection[0],"viewport_select_root","Select scene root") { st["action"]="transform_select" }
      if draw_row(selection[1],"viewport_deselect") { st["action"]="transform_deselect" }
      if gui.menu_item("viewport_ground","Place on floor","",false,loaded) { st["action"]="transform_ground" }
      if gui.menu_item("viewport_reset_transform","Reset transform","",false,loaded) { st["action"]="transform_reset" }
      gui.menu_separator()
      for row in history_rows(st) {
         def name=to_str(row["id"])
         if draw_row(row,"viewport_"+name) { st["action"]="transform_"+name }
      }
      gui.end_menu()
   }
}

fn _snap(dict st) {
   if draw_row(snap_row(st),"viewport_snap","Snap") { st["snap"]=!bool(st.get("snap",false)) }
   _toggle(st,"precise","Precise",false,"Shift+drag")
   if gui.begin_menu("viewport_increments","Snap increments",true,nil,"sliders") {
      _choice(st,"move_grid","Move",grid.move_labels,2)
      _choice(st,"angle_grid","Rotate",grid.angle_labels,2)
      _choice(st,"scale_grid","Scale",grid.scale_labels,2)
      gui.end_menu()
   }
}

fn draw_inspector_rows(dict st) {
   "Inspector page links for View > Inspector, not a second toolbar."
   def selected=bool(st.get("has_scene",false)) && (bool(st.get("selected",false)) || bool(st.get("part_selected",false)))
   def pages=["scene","view","render"]
   for i in range(pages.len) {
      def name=to_str(pages[i])
      if draw_row(property_row(i),"viewport_inspect_"+name) { st["action"]="inspect_"+name }
   }
   if gui.menu_item("viewport_inspect_material","Material","",false,selected,nil,icons.icon_sprite("asset_material")) { st["action"]="inspect_material" }
}

mut f64 _wide_body_scale = -1.0
mut bool _wide_body_dense = false
mut int _wide_body_rev = -1
mut f64 _wide_body_val = 0.0

fn _wide_body() f64 {
   def f64 sc = gui.scale()
   def bool dn = gui.dense()
   def int rev = gui.theme_revision()
   if sc != _wide_body_scale || dn != _wide_body_dense || rev != _wide_body_rev {
      _wide_body_val = max(gui.menu_label_width("","tool_move"),max(gui.menu_label_width("","tool_rotate"),gui.menu_label_width("","tool_scale")))+
         gui.menu_label_width("","layers")+gui.menu_label_width("","tool_snap")
      _wide_body_scale = sc
      _wide_body_dense = dn
      _wide_body_rev = rev
   }
   _wide_body_val
}

fn preferred_body_width() f64 {
   "Physical cell width for three direct tool icons, including rounding slack."
   _wide_body()+2.0
}

def str _compact_heading="Gizmos"

fn compact_body_width() f64 {
   "Physical cell width for the combined viewport menu, including rounding slack."
   gui.menu_label_width(_compact_heading)+2.0
}

fn preferred_width() f64 {
   "Physical standalone window width needed for all three tool headings."
   preferred_body_width()+2.0*(gui.dense() ? 5.0 : 8.0)*gui.scale()
}

fn compact_width() f64 {
   "Physical window width needed for the combined heading, with body padding."
   compact_body_width()+2.0*(gui.dense() ? 5.0 : 8.0)*gui.scale()
}

def list _mode_menu_names = ["Transform: Move", "Transform: Rotate", "Transform: Scale"]
def list _mode_a11y_names = ["Scene root transform: Move", "Scene root transform: Rotate", "Scene root transform: Scale"]

fn draw_tool_rows(dict st,bool wide=false) {
   "The same transform, helper and snap groups work in a bar or a fallback submenu."
   if bool(st.get("asset_preview",false)) { return }
   def helpers=bool(st.get("helpers",true))
   def snapping=bool(st.get("snap",false))
   def selected=bool(st.get("has_scene",false)) && bool(st.get("selected",false))
   def helper_style=_active_header(helpers)
   def snap_style=_active_header(snapping)
   def int safe_idx = (int(st.get("mode", 0)) >= 0 && int(st.get("mode", 0)) < 3) ? int(st.get("mode", 0)) : 0
   if gui.begin_menu("viewport_transform_menu",wide ? "" : _mode_menu_names[safe_idx],true,_active_header(selected),to_str(_modes[safe_idx][3]),_mode_a11y_names[safe_idx]) {
      _transform(st)
      gui.end_menu()
   } else { gui.tooltip("W/E/T chooses gizmo mode. "+direct_menu_hint()) }
   def helpers_name=helpers ? "Gizmos on" : "Gizmos off"
   if gui.begin_menu("viewport_gizmos",wide ? "" : helpers_name,true,helper_style,"layers",helpers_name) { _gizmos(st) gui.end_menu() }
   def snap_name=snapping ? "Snap on" : "Snap off"
   if gui.begin_menu("viewport_snap_menu",wide ? "" : snap_name,true,snap_style,"tool_snap",snap_name) { _snap(st) gui.end_menu() }
}

fn draw(dict st,f64 width) dict {
   "Draw only the transform/helper/snap cell. View and inspector navigation live in the global View menu."
   st["action"]=""
   if !gui.begin_menu_bar() { return st }
   if bool(st.get("asset_preview",false)) {
      gui.end_menu_bar()
      return st
   }
   ;; begin_menu_bar consumes exactly one layout-row cell. Its measured
   ;; rectangle, unlike remaining_w(), reports that cell's physical width.
   def available=min(float(gui.last_item_rect().get(2,0.0)),width*gui.scale())
   def wide=available>=_wide_body()
   def helpers=bool(st.get("helpers",true))
   def combined_label=_compact_heading
   mut opened=wide
   if !wide && available>=gui.menu_label_width(combined_label) {
      opened=gui.begin_menu("viewport_all",combined_label,true,nil,"",helpers ? "Viewport tools" : "Viewport tools (helpers off)")
   }
   if opened {
      draw_tool_rows(st,wide)
      if !wide { gui.end_menu() }
   }
   gui.end_menu_bar()
   st
}
