;; Command descriptions are shared by the dock, keyboard and scripted editor.
module core.os.ui.render.viewer.engine.editor.commands(sprites,rows,hotkey,draw,remember,restore)
use core
use core.os.ui.window.input as key
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render.viewer.icons as icons
use core.os.ui.render.viewer.engine.cli as cli

def list sprites=[
   "asset_grid", "asset_model", "asset_fit", "asset_refresh", "asset_loaded",
   "asset_camera", "asset_light", "asset_texture", "asset_animation", "node",
   "scene_data", "console", "preferences", "tool_move", "tool_rotate",
   "tool_scale", "tool_transform", "tool_snap", "tool_precise", "tool_ruler",
   "sim_step", "sim_reset", "shot_prev", "shot_next", "axis_x",
   "axis_y", "axis_z", "play", "pause", "save",
   "asset_material", "asset_unload", "tree"
]

def list sections=["File","Edit","Render","Scene","View","Physics","Debug"]
def list rows=[
   [0,"Save camera copy","camera save","Ctrl+S",key.KEY_S,true],
   [0,"Museum","load "+cli.museum_path,"",0,false],
   [0,"Museum · Motion Lab","museum motion","",0,false],
   [0,"Search assets","assets","Ctrl+K",key.KEY_K,true],
   [0,"Browse files","files","Ctrl+O",key.KEY_O,true],
   [1,"Edit mesh","mesh","",0,false],
   [1,"Undo transform","undo","Ctrl+Z",key.KEY_Z,true],
   [1,"Redo transform","redo","Ctrl+Y",key.KEY_Y,true],
   [2,"Focus","focus","F",key.KEY_F,false],
   [2,"Fit scene","autofit","",0,false],
   [2,"Render view in tiles","bucket","",0,false],
   [2,"Lit","shading lit","",0,false],
   [2,"Wireframe","shading wireframe","",0,false],
   [2,"Normals","shading normals","",0,false],
   [2,"Roughness / metallic","shading mr","",0,false],
   [2,"Ambient occlusion","shading ao","",0,false],
   [2,"Indirect light","shading gi","",0,false],
   [3,"Toggle snapping","snap","G",key.KEY_G,false],
   [3,"Place on floor","ground","",0,false],
   [3,"Select","select","Q",key.KEY_Q,false],
   [3,"Move","gizmo move","W",key.KEY_W,false],
   [3,"Rotate","gizmo rotate","E",key.KEY_E,false],
   [3,"Scale","gizmo scale","R",key.KEY_R,false],
   [4,"Map and saved views","map","M",key.KEY_M,false],
   [4,"Previous","camera prev","",0,false],
   [4,"Next","camera next","",0,false],
   [4,"Walk","physics walk","",0,false],
   [4,"Fly","physics fly","",0,false],
   [5,"Play / pause","physics toggle","Space",key.KEY_SPACE,false],
   [5,"Stop and restore","physics stop","",0,false],
   [5,"Step","physics step",".",key.KEY_PERIOD,false],
   [5,"Reset","physics reset","",0,false],
   [5,"Record","physics record","",0,false],
   [5,"Replay","physics replay","",0,false],
   [5,"Drop rig","physics ragdoll","",0,false],
   [5,"Toggle pose motors","physics drive","",0,false],
   [5,"Reactive pose","physics react","",0,false],
   [5,"Nudge torso","physics nudge","",0,false],
   [6,"Colliders","physics colliders","",0,false],
   [6,"BVH / SDF","physics bvh","",0,false],
   [6,"Hide overlays","physics hide","",0,false],
   [6,"Console","drawer console","",0,false],
   [6,"Frame profiler","drawer profiler","Shift+F3",0,false],
   [6,"Performance HUD","stats","F3",key.KEY_F3,false]
]

def list keys=["edit_tx","edit_ty","edit_tz","edit_rx","edit_ry","edit_rz","edit_sx","edit_sy","edit_sz","edit_scale"]

fn hotkey(int code,bool ctrl,bool editor,bool selected,int cameras) str {
   if !ctrl && code>=key.KEY_1 && code<=key.KEY_9 && code-key.KEY_1<cameras {
      return "camera "+to_str(code-key.KEY_1+1)
   }
   if !editor && code!=key.KEY_F && code!=key.KEY_M { return "" }
   if code==key.KEY_M && cameras==0 { return "" }
   if !selected && !ctrl && (code==key.KEY_W || code==key.KEY_E || code==key.KEY_R) { return "" }
   for row in rows {
      if code>0 && int(row.get(4))==code && bool(row.get(5))==ctrl { return to_str(row.get(2)) }
   }
   ""
}

fn _section(dict state,list names,int index,int section,bool mesh,bool snap) str {
   mut chosen=""
   mut i=0
   for row in rows {
      if int(row.get(0))==section {
         def cmd=to_str(row.get(2))
         def enabled=cmd=="drawer console" || cmd=="drawer profiler" || cmd=="assets" || (section==0 && cmd!="camera save") || (state.contains("gltf_data") &&
            ((cmd!="map" && cmd!="camera next" && cmd!="camera prev") || names.len>0) &&
            (cmd!="undo" || state.get("undo",[]).len>0) &&
            (cmd!="redo" || state.get("redo",[]).len>0) &&
            (cmd!="physics ragdoll" || int(state.get("skin_count",0))>0) &&
            (cmd!="physics drive" || state.get("physics",{}).get("ragdoll",false)) &&
            ((cmd!="physics react" && cmd!="physics nudge") || state.get("physics",{}).get("has_torso",false)) &&
            (cmd!="physics replay" || state.get("physics",{}).get("tape",0)))
         def save_mesh=cmd=="camera save" && mesh
         def label=save_mesh ? "Save mesh copy" : row.get(1)
         def checked=(cmd=="snap" && snap) || (cmd=="physics toggle" && state.get("physics",{}).get("playing",false))
         if gui.menu_item("action_"+to_str(i),label,row.get(3),checked,enabled) { chosen=save_mesh ? "save_mesh" : cmd }
      }
      i+=1
   }
   if section==4 {
      i=0
      while i<names.len && i<9 {
         if gui.menu_item("slot_"+to_str(i),names.get(i),to_str(i+1),index==i) { chosen="camera "+to_str(i+1) }
         i+=1
      }
   }
   chosen
}

def dict tool_style={"round":true}

fn _tool(str id,str icon,str label,str hint,f64 width,bool active=false) bool {
   def sprite=icons.icon_sprite(icon)
   def clicked=gui.icon_button(id,sprite,label,width*gui.scale(),28.0*gui.scale(),active,tool_style,hint)
   gui.tooltip(hint)
   clicked
}

fn draw(dict state,list names,int index,f64 width,bool mesh=false,int mode=0,bool snap=false) str {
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
         def action=_section(state,names,index,section,mesh,snap)
         if action.len>0 { chosen=action }
         gui.end_menu()
      }
      section+=1
   }
   if direct<sections.len && section==sections.len { gui.end_menu() }
   gui.end_menu_bar()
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
         if _tool("bar_move","tool_move",labels ? "Move" : "","Translate the selection",labels ? 86.0 : 32.0,mode==0) { chosen="gizmo move" }
         gui.same_line(3.0*scale)
         if _tool("bar_rotate","tool_rotate",labels ? "Rotate" : "","Rotate the selection",labels ? 92.0 : 32.0,mode==1) { chosen="gizmo rotate" }
         gui.same_line(3.0*scale)
         if _tool("bar_scale","tool_scale",labels ? "Scale" : "","Scale the selection",labels ? 86.0 : 32.0,mode==2) { chosen="gizmo scale" }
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
