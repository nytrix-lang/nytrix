;; Command descriptions are shared by the dock, keyboard and scripted editor.
module core.os.render.viewer.engine.editor.commands(sprites,rows,hotkey,draw,draw_compact_menu,preferred_body_width,compact_body_width,remember,restore,copy_transform)
use core
use core.str as str
use core.os.render.window.input as key
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.viewer.toolkit.icons as icons
use core.os.render.viewer.engine.cli as cli
use core.os.render.viewer.engine.editor.voxel as voxel_edit
use core.os.render.viewer.engine.editor.viewport as viewport_tools
use core.os.render.viewer.engine.editor.inspect.passes as passes

def list sprites=[
   "asset_grid", "asset_model", "asset_fit", "asset_refresh", "asset_loaded",
   "asset_camera", "asset_light", "asset_texture", "asset_animation", "node",
   "scene_data", "console", "preferences", "tool_move", "tool_rotate",
   "tool_scale", "tool_transform", "tool_snap", "tool_precise", "tool_ruler",
   "sim_step", "sim_reset", "shot_prev", "shot_next", "axis_x",
   "axis_y", "axis_z", "play", "pause", "save",
   "asset_material", "asset_unload", "tree", "undo", "redo", "folder", "close"
]

def list sections=["Edit","Render","Scene","View","Physics","Debug"]

;; The legacy command catalog is also the keyboard shortcut index. Preserve
;; its order (action_N accessibility IDs), but derive the shared entries
;; from the viewport and pass catalogs rather than repeat their metadata.
fn _catalog_entry(int section,dict row,int code=0,bool ctrl=false,str label="") list {
   [section,label=="" ? row["label"] : label,row["action"],row["shortcut"],code,ctrl]
}

fn _shading_entry(list catalog,str id) list {
   for row in catalog {
      if row["id"]==id && !row["target"] { return [1,row["label"],row["action"],"",0,false] }
   }
   ;; Keep the reserved legacy index even if a future catalog drops a view.
   [-1,"","","",0,false]
}

fn _command_rows() list {
   def frames=viewport_tools.frame_rows({})
   def history=viewport_tools.history_rows({})
   def modes=viewport_tools.mode_rows({})
   def selection=viewport_tools.selection_rows({})
   def catalog=passes.catalog_for({},false)
   [
      [3,"Save camera copy","camera save","Ctrl+S",key.KEY_S,true],
      [2,"Museum","load "+cli.museum_path,"",0,false],
      [2,"Museum · Motion Lab","museum motion","",0,false],
      [2,"Open asset browser","files","Ctrl+O / Ctrl+K",key.KEY_O,true],
      [0,"Edit mesh","mesh","",0,false],
      _catalog_entry(0,history[0],key.KEY_Z,true),
      _catalog_entry(0,history[1],key.KEY_Y,true),
      _catalog_entry(1,frames[0],key.KEY_F,false,"Focus"),
      _catalog_entry(1,frames[1]),
      [1,"Render view in tiles","bucket","",0,false],
      _shading_entry(catalog,"lit"),
      _shading_entry(catalog,"wireframe"),
      _shading_entry(catalog,"normals"),
      _shading_entry(catalog,"mr"),
      _shading_entry(catalog,"ao"),
      _shading_entry(catalog,"gi"),
      _catalog_entry(2,viewport_tools.snap_row({}),0,false,"Toggle snapping"),
      [2,"Place on floor","ground","",0,false],
      _catalog_entry(2,selection[0],key.KEY_Q,false,"Select"),
      _catalog_entry(2,modes[0],key.KEY_W),
      _catalog_entry(2,modes[1],key.KEY_E),
      _catalog_entry(2,modes[2],key.KEY_T),
      [2,"Generate voxel foliage","foliage 24681357","",0,false],
      [3,"Map and saved views","map","M",key.KEY_M,false],
      [3,"Previous","camera prev","",0,false],
      [3,"Next","camera next","",0,false],
      [3,"First person","physics walk","",0,false],
      [3,"Fly","physics fly","",0,false],
      [3,"Hierarchy","outliner","Ctrl+2",key.KEY_2,true],
      [3,"Appearance","appearance","Ctrl+3",key.KEY_3,true],
      [3,"Workspace layout","workspace_layout","Ctrl+4",key.KEY_4,true],
      [3,"Game","game","Ctrl+5",key.KEY_5,true],
      [4,"Play / pause","physics toggle","Space",key.KEY_SPACE,false],
      [4,"Stop and restore","physics stop","",0,false],
      [4,"Step","physics step",".",key.KEY_PERIOD,false],
      [4,"Reset","physics reset","",0,false],
      [4,"Record","physics record","",0,false],
      [4,"Replay","physics replay","",0,false],
      [4,"Drop rig","physics ragdoll","",0,false],
      [4,"Toggle pose motors","physics drive","",0,false],
      [4,"Reactive pose","physics react","",0,false],
      [4,"Nudge torso","physics nudge","",0,false],
      [5,"Colliders","physics colliders","",0,false],
      [5,"BVH / SDF","physics bvh","",0,false],
      [5,"Hide overlays","physics hide","",0,false],
      _catalog_entry(5,viewport_tools.stats_row({}),key.KEY_F3,false,"Frame Profiler"),
      [5,"Output log","drawer console","",0,false],
      [5,"Profiler details","stats details","",0,false],
      [4,"Voxelize static asset","voxel build","",0,false],
      [4,"Voxel play","voxel play","",0,false],
      [4,"Voxel pause","voxel pause","",0,false],
      [4,"Voxel step","voxel step","",0,false],
      [4,"Voxel GI on","voxel gi on","",0,false],
      [4,"Voxel GI off","voxel gi off","",0,false],
      [4,"Voxel camera streaming","voxel follow on","",0,false],
      [4,"Voxel reset","voxel reset","",0,false],
      [4,"Voxel command help","voxel help","",0,false],
      [2,"Museum · Servo Lab","museum servo","",0,false],
      [2,"Museum · List tests","museum tests","",0,false],
      ;; Appended so the action_N ids above keep their numbers.
      [2,"Museum · Edit pieces","museum pieces","",0,false]
   ]
}

mut list rows=[]
mut bool _rows_loaded=false

fn _rows() list {
   if !_rows_loaded {
      _rows_loaded=true
      rows=_command_rows()
   }
   rows
}

def list keys=["edit_tx","edit_ty","edit_tz","edit_rx","edit_ry","edit_rz","edit_sx","edit_sy","edit_sz","edit_scale"]

fn hotkey(int code,bool ctrl,bool editor,bool selected,int cameras) str {
   ;; Number keys belong to the belt in play. They recall views only from
   ;; the open editor.
   if editor && !ctrl && code>=key.KEY_1 && code<=key.KEY_9 && code-key.KEY_1<cameras {
      return "camera "+to_str(code-key.KEY_1+1)
   }
   if !editor && code!=key.KEY_F && code!=key.KEY_M { return "" }
   if ctrl && code==key.KEY_K { return "assets" }
   if code==key.KEY_M && cameras==0 { return "" }
   if !selected && !ctrl && (code==key.KEY_W || code==key.KEY_E || code==key.KEY_T) { return "" }
   ;; G/R/S are handled by navigation.shortcut in the modal input path.
   ;; Dispatching them here as ordinary commands would bypass its ownership
   ;; and pose/mesh checks. W/E/T remain the persistent gizmo shortcuts.
   for row in _rows() {
      if code>0 && int(row.get(4))==code && bool(row.get(5))==ctrl { return to_str(row.get(2)) }
   }
   ""
}

fn _camera_rows(list names,int index,int first,int end,bool enabled=true) str {
   mut chosen=""
   mut i=first
   while i<end {
      if gui.menu_item("slot_"+to_str(i),names.get(i),i<9 ? to_str(i+1) : "",enabled && index==i,enabled) {
         chosen="camera "+to_str(i+1)
      }
      i+=1
   }
   chosen
}

fn _camera_ranges(list names,int index,bool enabled) str {
   mut chosen=""
   if names.len<=12 { return _camera_rows(names,index,0,names.len,enabled) }
   ;; A large imported camera catalog must not hide entries below the
   ;; popup's visible extent. Each range fits a modest menu.
   mut first=0
   while first<names.len {
      def int end=min(first+12,names.len)
      if gui.begin_menu("camera_range_"+to_str(first),"Cameras "+to_str(first+1)+"–"+to_str(end),enabled) {
         def action=_camera_rows(names,index,first,end,enabled)
         if action.len>0 { chosen=action }
         gui.end_menu()
      }
      first=end
   }
   chosen
}

fn _compact_cameras(list names,int index,bool enabled) str {
   if names.len<=4 { return _camera_rows(names,index,0,names.len,enabled) }
   mut chosen=""
   if gui.begin_menu("saved_cameras","Saved cameras ("+to_str(names.len)+")",enabled) {
      chosen=_camera_ranges(names,index,enabled)
      gui.end_menu()
   }
   chosen
}

fn _owned_elsewhere(str cmd,int section,bool viewport,bool tools,bool unified) bool {
   ;; Ownership depends on whether a group is reachable, not whether it has
   ;; a dedicated physical toolbar cell. Unified View has the same fallback.
   (viewport && section==1 && (cmd=="focus" || cmd=="autofit" || str.startswith(cmd,"shading "))) ||
   (unified && section==3 && (cmd=="map" || str.startswith(cmd,"camera ") || str.startswith(cmd,"physics "))) ||
   (tools && (cmd=="undo" || cmd=="redo" || cmd=="snap" || cmd=="ground" || cmd=="select" ||
         str.startswith(cmd,"gizmo ") || cmd=="stats"))
}

fn _terrain_menu(dict scene) str {
   def bool active=scene.get("procedural_kind","")=="terrain"
   def str title=active ? "Terrain · #"+to_str(scene.get("procedural_seed",0)) : "Generate terrain"
   if !gui.begin_menu("terrain",title,true) { return "" }
   mut str chosen=""
   def str style=to_str(scene.get("terrain_style",""))
   if gui.menu_item("valley","River valley","",style=="valley",true) { chosen="terrain valley" }
   if gui.menu_item("alpine","Alpine ridges","",style=="alpine",true) { chosen="terrain alpine" }
   if gui.menu_item("mesa","Sandstone mesas","",style=="mesa",true) { chosen="terrain mesa" }
   gui.menu_separator()
   if gui.menu_item("prev_seed","Previous seed","",false,active) { chosen="terrain prev" }
   if gui.menu_item("next_seed","Next seed","",false,active) { chosen="terrain next" }
   if gui.menu_item("copy_recipe","Copy load command","",false,active) { chosen="terrain copy" }
   if gui.menu_item("regenerate","Regenerate","",false,active) { chosen="terrain regenerate" }
   def bool fine=scene.get("terrain_detail","auto")=="fine"
   if gui.menu_item("terrain_detail","Full detail","",fine,active) {
      chosen=fine ? "terrain detail auto" : "terrain detail fine"
   }
   if active {
      def str summary=to_str(scene.get("terrain_triangles",0))+" triangles · 16 patches"
      if gui.menu_item("terrain_info",summary,"",false,true) { chosen="terrain info" }
   }
   gui.end_menu()
   chosen
}

fn _section(dict state,list names,int index,int section,bool mesh,bool snap,bool compact=false,bool viewport=false,bool tool_owner=false,bool camera_selector=false,bool unified=false,dict view_state={}) str {
   mut chosen=""
   mut i=0
   for row in _rows() {
      if int(row.get(0))==section {
         def cmd=to_str(row.get(2))
         if compact && _owned_elsewhere(cmd,section,viewport,tool_owner,unified) {
            i+=1
            continue
         }
         if compact && section==3 && cmd=="physics walk" {
            if !camera_selector {
               if viewport && names.len>0 && gui.menu_item("camera_free","Free view","",index<0 && state.contains("gltf_data"),state.contains("gltf_data")) { chosen="camera free" }
               def action=_compact_cameras(names,index,state.contains("gltf_data"))
               if action.len>0 { chosen=action }
            }
            gui.menu_separator()
         }
         mut bool enabled=cmd=="drawer console" || cmd=="stats" || cmd=="stats details" || cmd=="assets" || cmd=="files" ||
         cmd=="load "+cli.museum_path || cmd=="museum tests" || cmd=="museum pieces" || cmd=="museum motion" || cmd=="museum servo" || cmd=="outliner" || cmd=="appearance" || cmd=="workspace_layout" || (state.contains("gltf_data") &&
            ((cmd!="map" && cmd!="camera next" && cmd!="camera prev") || names.len>0) &&
            (cmd!="undo" || state.get("undo",[]).len>0) &&
            (cmd!="redo" || state.get("redo",[]).len>0) &&
            (cmd!="physics ragdoll" || int(state.get("skin_count",0))>0) &&
            (cmd!="physics drive" || state.get("physics",{}).get("ragdoll",false)) &&
            ((cmd!="physics react" && cmd!="physics nudge") || state.get("physics",{}).get("has_torso",false)) &&
            (cmd!="physics replay" || state.get("physics",{}).get("tape",0)))
         if cmd=="voxel help" || cmd=="foliage 24681357" { enabled=true }
         elif cmd=="voxel build" {
            def asset=state.get("gltf_data",{}).get("gltf",{})
            enabled=state.contains("gltf_data") && asset.get("animations",[]).len==0 && asset.get("skins",[]).len==0 &&
            !state.get("physics",{}).get("world",0)
         } elif cmd=="voxel play" || cmd=="voxel pause" || cmd=="voxel step" || cmd=="voxel gi on" ||
         cmd=="voxel gi off" || cmd=="voxel follow on" || cmd=="voxel reset" { enabled=voxel_edit.active() }
         def save_mesh=cmd=="camera save" && mesh
         def label=save_mesh ? "Save mesh copy" :
         (compact && cmd=="camera prev" ? "Previous camera" :
            (compact && cmd=="camera next" ? "Next camera" : row.get(1)))
         def checked=(cmd=="snap" && snap) || (cmd=="physics toggle" && state.get("physics",{}).get("playing",false))
         def item=viewport_tools.menu_row("action_"+to_str(i),label,save_mesh ? "save_mesh" : cmd,"",row.get(3),enabled,checked)
         if viewport_tools.draw_row(item) { chosen=item["action"] }
         if section==3 && cmd=="physics walk" {
            if gui.menu_item("camera_follow_player","Follow player","",false,enabled) { chosen="physics follow" }
         }
         if compact && section==3 && cmd=="physics fly" { gui.menu_separator() }
      }
      i+=1
   }
   if section==3 && !compact {
      def action=_camera_rows(names,index,0,min(names.len,9))
      if action.len>0 { chosen=action }
   }
   if section==2 {
      def action=_terrain_menu(state)
      if action.len>0 { chosen=action }
   }
   if section==2 && !tool_owner {
      def action=viewport_tools.draw_direct_menu("scene_direct_menu",viewport_tools.direct_rows(view_state))
      if action.len>0 { chosen=action }
   }
   chosen
}

fn _compact_submenu(dict state,list names,int index,int section,bool mesh,bool snap,str label,bool viewport=false,bool tool_owner=false,dict view_state={}) str {
   mut chosen=""
   def sub_id=section==1 ? 2 : section==2 ? 3 : section==4 ? 5 : section==5 ? 6 : section
   if gui.begin_menu("compact_sub_"+to_str(sub_id),label) {
      chosen=_section(state,names,index,section,mesh,snap,true,viewport,tool_owner,false,false,view_state)
      gui.end_menu()
   }
   chosen
}

fn _property_menu(bool viewport=false,bool toolbar_controls=false,bool unified=false,dict view_state={}) str {
   mut chosen=""
   def tab_count=viewport_tools.property_count()
   if gui.begin_menu("property_pages","Inspector",true,nil,"inspector") {
      if unified {
         viewport_tools.draw_inspector_rows(view_state)
         gui.menu_separator()
      }
      for i in range(unified ? 3 : 0,tab_count) {
         if !unified && ((viewport && (i==1 || i==2)) || (toolbar_controls && i==0)) { continue }
         def row=viewport_tools.property_row(i)
         if viewport_tools.draw_row(row) {
            chosen=to_str(row["action"])
         }
      }
      gui.end_menu()
   }
   chosen
}

fn _viewport_menu(dict state,dict viewport) str {
   mut chosen=""
   if gui.begin_menu("viewport_actions","Viewport") {
      def view=clone(viewport)
      view["has_scene"]=state.contains("gltf_data")
      for row in viewport_tools.frame_rows(view) {
         def frame=row["id"]=="frame"
         if viewport_tools.draw_row(row,frame ? "viewport_focus" : "viewport_fit",frame ? "Focus selection" : "") { chosen=row["action"] }
      }
      gui.menu_separator()
      for row in viewport_tools.projection_rows(viewport) {
         if viewport_tools.draw_row(row,row["id"]=="orthographic" ? "viewport_ortho" : "viewport_perspective") { chosen=row["action"] }
      }
      gui.menu_separator()
      ;; Keep the legacy menu's presentation order and IDs.
      for name in ["helpers","grid","axes","transform","bounds","orientation"] {
         def row=viewport_tools.helper_row(viewport,name)
         if viewport_tools.draw_row(row,"viewport_"+to_str(name)) { chosen=row["action"] }
      }
      def reset=viewport_tools.helper_reset_row()
      if viewport_tools.draw_row(reset) { chosen=reset["action"] }
      gui.menu_separator()
      for i in [1,2] {
         def row=viewport_tools.property_row(i)
         if viewport_tools.draw_row(row) { chosen=row["action"] }
      }
      gui.end_menu()
   }
   chosen
}

fn _camera_direction_menu(dict state,list names,int index,dict viewport) str {
   mut chosen=""
   if gui.begin_menu("camera_direction","Camera direction") {
      def loaded=state.contains("gltf_data")
      ;; The selected saved-camera slot is not proof that the live pose
      ;; still matches its authored pose. Advertise the selection only.
      def selected=loaded && index>=0 && index<names.len
      def status=selected ? "Selected camera: "+to_str(names.get(index)) : "Current view (no saved camera)"
      _=gui.menu_item("camera_status",status,"",false,false)
      gui.menu_separator()
      def view=clone(viewport)
      view["has_scene"]=loaded
      for row in viewport_tools.direction_rows(view) {
         if viewport_tools.draw_row(row) { chosen=row["action"] }
      }
      gui.end_menu()
   }
   chosen
}

fn _shading_menu(dict viewport,bool full=false) str {
   mut chosen=""
   if gui.begin_menu("viewport_shading","Shading and render passes") {
      def pass_id=to_str(viewport.get("pass",""))
      def shading=to_str(viewport.get("shading",""))
      def pass_known=viewport.contains("pass")
      def inspecting=pass_id.len>0 && pass_id!="normal"
      ;; The same live catalog feeds the dedicated selector and its fallback.
      def catalog=passes.catalog()
      for row in catalog {
         if row.get("target",false) { continue }
         def id=to_str(row["id"])
         if gui.menu_item("shading_"+id,row["label"],"",pass_known && !inspecting && id==shading,bool(row.get("available",false))) { chosen=row["action"] }
      }
      if full {
         ;; The narrow fallback uses the same live catalog and availability
         ;; as the real selector, not a second list of guessed pass names.
         if gui.begin_menu("pass_targets","Inspection targets") {
            for row in catalog {
               if !row.get("target",false) { continue }
               def id=to_str(row["id"])
               if gui.menu_item("pass_"+id,row["label"],"",pass_id==id,bool(row.get("available",false))) { chosen="pass "+id }
            }
            gui.end_menu()
         }
      }
      gui.menu_separator()
      def leave_pass=viewport_tools.pass_exit_row(viewport,true)
      if viewport_tools.draw_row(leave_pass) { chosen=leave_pass["action"] }
      gui.end_menu()
   }
   chosen
}

fn _unified_cameras(dict state,list names,int index,dict viewport) str {
   mut chosen=""
   def loaded=state.contains("gltf_data") && bool(viewport.get("has_scene",false))
   def label="Cameras ("+to_str(names.len)+")"
   def current=index>=0 && index<names.len ? to_str(names[index]) : "Free view"
   if gui.begin_menu("saved_cameras",label,loaded,nil,"",label+": "+current) {
      if gui.menu_item("camera_free","Free view","",index<0 || index>=names.len,loaded) { chosen="camera free" }
      if gui.menu_item("camera_map","Map and saved views","M",false,names.len>0 && loaded) { chosen="map" }
      if gui.menu_item("camera_previous","Previous camera","",false,names.len>0 && loaded) { chosen="camera prev" }
      if gui.menu_item("camera_next","Next camera","",false,names.len>0 && loaded) { chosen="camera next" }
      if names.len>0 {
         gui.menu_separator()
         if names.len<=4 {
            def action=_camera_rows(names,index,0,names.len,loaded)
            if action!="" { chosen=action }
         } elif gui.begin_menu("camera_slots","Saved cameras") {
            def action=_camera_ranges(names,index,loaded)
            if action!="" { chosen=action }
            gui.end_menu()
         }
      }
      gui.end_menu()
   }
   if gui.begin_menu("camera_navigation","Physics navigation",loaded) {
      if gui.menu_item("camera_walk","First person") { chosen="physics walk" }
      if gui.menu_item("camera_follow","Right shoulder") { chosen="physics follow" }
      if gui.menu_item("camera_left","Left shoulder") { chosen="physics left" }
      if gui.menu_item("camera_fly","Fly") { chosen="physics fly" }
      gui.end_menu()
   }
   chosen
}

fn _compact_wide_body() f64 {
   gui.menu_label_width("Edit")+gui.menu_label_width("View")+gui.menu_label_width("Tools")
}

fn preferred_body_width() f64 {
   "Physical cell width for the three global menus."
   _compact_wide_body()+2.0
}

fn compact_body_width() f64 {
   "Physical cell width for the single global menu."
   gui.menu_label_width("Engine")+2.0
}

fn draw_compact_menu(dict state,list names,int index,f64 width,bool mesh=false,bool snap=false,dict viewport={},bool toolbar_controls=false,bool camera_selector=false,bool pass_selector=false,bool unified=false) str {
   "Three global menus. Omit duplicates only when the corresponding toolbar controls are reachable."
   if !gui.begin_menu_bar() { return "" }
   mut chosen=""
   def has_viewport=unified || viewport.len>0 || toolbar_controls || pass_selector
   def asset_preview=unified && bool(viewport.get("asset_preview",false))
   def tool_owner=toolbar_controls || unified
   if unified { viewport["action"]="" }
   def available=min(float(gui.last_item_rect().get(2,0.0)),width*gui.scale())
   def short=available<_compact_wide_body()
   mut opened=true
   if short {
      if available>=gui.menu_label_width("Engine") { opened=gui.begin_menu("compact_all","Engine") }
      else { opened=available>=gui.menu_label_width("","list") && gui.begin_menu("compact_all","",true,nil,"list","Engine") }
   }
   if opened {
      if gui.begin_menu("compact_edit","Edit") {
         def action=_section(state,names,index,0,mesh,snap,true,has_viewport,tool_owner)
         if action.len>0 { chosen=action }
         def scene_action=_compact_submenu(state,names,index,2,mesh,snap,"Scene tools",has_viewport,tool_owner,viewport)
         if scene_action.len>0 { chosen=scene_action }
         gui.end_menu()
      }
      def view_name=unified ? (asset_preview ? "View: Asset preview" : bool(viewport.get("ortho",viewport.get("is_ortho",false))) ? "View: Orthographic" : "View: Perspective") : ""
      if gui.begin_menu("compact_view","View",true,nil,"",view_name) {
         if unified {
            viewport_tools.draw_view_rows(viewport)
            if !asset_preview {
               def camera_action=_unified_cameras(state,names,index,viewport)
               if camera_action!="" { chosen=camera_action }
            }
            if !toolbar_controls && !asset_preview {
               if gui.begin_menu("viewport_all","Transform & helpers") {
                  viewport_tools.draw_tool_rows(viewport)
                  gui.end_menu()
               }
            }
            gui.menu_separator()
         }
         def action=_section(state,names,index,3,mesh,snap,true,has_viewport,toolbar_controls,camera_selector,unified)
         if action.len>0 { chosen=action }
         if has_viewport && !toolbar_controls && !unified {
            def direction_action=_camera_direction_menu(state,names,index,viewport)
            if direction_action.len>0 { chosen=direction_action }
            def view_action=_viewport_menu(state,viewport)
            if view_action.len>0 { chosen=view_action }
         }
         if has_viewport && !pass_selector && !asset_preview {
            def shading_action=_shading_menu(viewport,unified)
            if shading_action.len>0 { chosen=shading_action }
         }
         def properties=_property_menu(has_viewport,toolbar_controls,unified,viewport)
         if properties.len>0 { chosen=properties }
         gui.end_menu()
      }
      if gui.begin_menu("compact_engine","Tools") {
         for section in [1,4,5] {
            def action=_compact_submenu(state,names,index,section,mesh,snap,sections[section],has_viewport,tool_owner)
            if action.len>0 { chosen=action }
         }
         if gui.menu_item("command_help","Command reference") { chosen="help" }
         else { gui.tooltip("Editor controls and commands: LMB selects, hold RMB + WASD/QE to navigate, F frames. G/R/S transforms; W/E/T chooses gizmo mode.") }
         gui.end_menu()
      }
      if short { gui.end_menu() }
   }
   gui.end_menu_bar()
   chosen
}

def dict tool_style={"round":true}

fn _tool(str id,str icon,str label,str hint,f64 width,bool active=false) bool {
   def sprite=icons.icon_sprite(icon)
   def clicked=gui.icon_button(id,sprite,label,width*gui.scale(),28.0*gui.scale(),active,tool_style,hint)
   gui.tooltip(hint)
   clicked
}

fn draw(dict state,list names,int index,f64 width,bool mesh=false,int mode=0,bool snap=false,bool toolbar=true,dict viewport={}) str {
   if !gui.begin_menu_bar() { return "" }
   mut chosen=""
   mut section=0
   ;; Use the same font and padding as the submitted controls. Reserve More
   ;; only if the entire bar cannot fit, including at fractional scales.
   def scale=gui.scale()
   def available=min(gui.remaining_w(),width*scale)
   mut used=0.0
   mut direct=0
   def more=gui.menu_label_width("More")
   for label in sections {
      used+=gui.menu_label_width(label)
      if used+more<=available { direct+=1 }
   }
   if used<=available { direct=sections.len }
   for label in sections {
      if section==direct && !gui.begin_menu("studio",direct==0 ? "Studio" : "More") { break }
      if gui.begin_menu("studio_"+label,label) {
         def action=_section(state,names,index,section,mesh,snap,false,false,false,false,false,viewport)
         if action.len>0 { chosen=action }
         gui.end_menu()
      }
      section+=1
   }
   if direct<sections.len && section==sections.len { gui.end_menu() }
   gui.end_menu_bar()
   if !toolbar { return chosen }
   ;; Budget full groups in rounded physical pixels. An overflowing same_line
   ;; would wrap below the fixed-height Studio bar and hide the last tools.
   def gap=float(int(3.0*scale+0.5))
   def unit=float(int(32.0*scale+0.5))
   def transport=4.0*unit+gap*2.0+float(int(10.0*scale+0.5))
   if state.contains("gltf_data") && available>=transport {
      def transform=4.0*unit+gap*2.0+float(int(16.0*scale+0.5))+float(int(8.0*scale+0.5))
      def tools=available>=transport+transform
      def camera=2.0*float(int(30.0*scale+0.5))+float(int(9.0*scale+0.5))+float(int(2.0*scale+0.5))
      def compact=transport+(tools ? transform : 0.0)
      def shots=names.len>0 && (width<1320.0 || index<0) && available>=compact+camera
      def spare=available-compact-(shots ? camera : 0.0)
      def extra=4.0*(float(int(86.0*scale+0.5))-unit)
      def running=state.get("physics",{}).get("playing",false)
      def full=spare>=extra
      if _tool("sim_toggle",running ? "pause" : "play",full ? (running ? "Pause" : "Play") : "","Play or pause physics   Space",full ? 86.0 : 32.0,running) { chosen="physics toggle" }
      gui.same_line(3.0*scale)
      if _tool("sim_step","sim_step",full ? "Step" : "","Advance one physics tick   .",full ? 86.0 : 32.0) { chosen="physics step" }
      gui.same_line(3.0*scale)
      def session=state.get("physics",{}).get("edit_world",0)
      if _tool("sim_reset","sim_reset",full ? (session ? "Stop" : "Reset") : "",session ? "Stop and restore edit state" : "Reset simulation and rigid edits",full ? 86.0 : 32.0) { chosen=session ? "physics stop" : "physics reset" }
      if shots {
         gui.same_line(9.0*scale)
         if _tool("shot_prev","shot_prev","","Previous camera",30.0) { chosen="camera prev" }
         gui.same_line(2.0*scale)
         if _tool("shot_next","shot_next","","Next camera",30.0) { chosen="camera next" }
      }
      gui.same_line(10.0*scale)
      if _tool("shot_save","save",full ? "Save" : "",mesh ? "Save mesh copy   Ctrl+S" : "Save camera copy   Ctrl+S",full ? 86.0 : 32.0) { chosen=mesh ? "save_mesh" : "camera save" }
      if tools {
         def labels=spare>=extra*2.0+2.0*scale+2.0
         gui.same_line(16.0*scale)
         if _tool("bar_move","tool_move",labels ? "Move" : "","Move gizmo (W); G grabs scene root immediately",labels ? 86.0 : 32.0,mode==0) { chosen="gizmo move" }
         gui.same_line(3.0*scale)
         if _tool("bar_rotate","tool_rotate",labels ? "Rotate" : "","Rotate gizmo (E); R rotates scene root immediately",labels ? 92.0 : 32.0,mode==1) { chosen="gizmo rotate" }
         gui.same_line(3.0*scale)
         if _tool("bar_scale","tool_scale",labels ? "Scale" : "","Scale gizmo (T); S scales scene root immediately",labels ? 86.0 : 32.0,mode==2) { chosen="gizmo scale" }
         gui.same_line(8.0*scale)
         if _tool("bar_snap","tool_snap",labels ? "Snap" : "","Snap to increments",labels ? 82.0 : 32.0,snap) { chosen="snap" }
      }
   }
   chosen
}

fn _push(dict scene,str key_name) {
   mut entry=[]
   for name in keys { entry=entry.append(scene.get(name,entry.len<6 ? 0.0 : 1.0)) }
   def history=scene.get(key_name,[])
   mut next=[]
   mut i=history.len>=64 ? 1 : 0
   while i<history.len { next=next.append(history.get(i)) i+=1 }
   scene[key_name]=next.append(entry)
}

fn copy_transform(dict scene,dict target) {
   "Keep editor placement and transform history across a procedural rebuild."
   for k in keys { if scene.contains(k) { target[k]=scene[k] } }
   for k in ["undo","redo"] { if scene.contains(k) { target[k]=scene[k] } }
}

fn remember(dict scene) {
   _push(scene,"undo")
   scene["redo"]=[]
}

fn restore(dict scene,bool redo) bool {
   def name=redo ? "redo" : "undo"
   def history=scene.get(name,[])
   if history.len==0 { return false }
   _push(scene,redo ? "undo" : "redo")
   def entry=history.get(history.len-1)
   mut i=0
   while i<keys.len { scene[keys.get(i)]=entry.get(i) i+=1 }
   mut next=[]
   i=0
   while i<history.len-1 { next=next.append(history.get(i)) i+=1 }
   scene[name]=next
   true
}
