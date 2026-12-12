;; Command descriptions are shared by the dock, keyboard and scripted editor.
module core.os.ui.render.viewer.engine.editor.commands(rows,hotkey,draw,remember,restore)
use core
use core.os.ui.window.input as key
use core.os.ui.render.viewer.gui as gui

def list sections=["File","Edit","View","Scene","Camera","Physics","Debug"]
def list rows=[
   [0,"Save camera copy","camera save","Ctrl+S",key.KEY_S,true],
   [0,"Asset browser","assets","Ctrl+K",key.KEY_K,true],
   [1,"Undo transform","undo","Ctrl+Z",key.KEY_Z,true],
   [1,"Redo transform","redo","Ctrl+Y",key.KEY_Y,true],
   [2,"Focus","focus","F",key.KEY_F,false],
   [2,"Fit scene","autofit","",0,false],
   [2,"Lit","shading lit","",0,false],
   [2,"Wireframe","shading wireframe","",0,false],
   [2,"Normals","shading normals","",0,false],
   [2,"Roughness / metallic","shading mr","",0,false],
   [2,"Ambient occlusion","shading ao","",0,false],
   [3,"Select","select","Q",key.KEY_Q,false],
   [3,"Move","gizmo move","W",key.KEY_W,false],
   [3,"Rotate","gizmo rotate","E",key.KEY_E,false],
   [3,"Scale","gizmo scale","R",key.KEY_R,false],
   [4,"Previous","camera prev","",0,false],
   [4,"Next","camera next","",0,false],
   [4,"Walk","physics walk","",0,false],
   [4,"Fly","physics fly","",0,false],
   [5,"Play / pause","physics toggle","Space",key.KEY_SPACE,false],
   [5,"Step","physics step",".",key.KEY_PERIOD,false],
   [5,"Reset","physics reset","",0,false],
   [5,"Record","physics record","",0,false],
   [5,"Replay","physics replay","",0,false],
   [5,"Drop rig","physics ragdoll","",0,false],
   [5,"Toggle pose motors","physics drive","",0,false],
   [6,"Colliders","physics colliders","",0,false],
   [6,"BVH / SDF","physics bvh","",0,false],
   [6,"Hide overlays","physics hide","",0,false],
   [6,"Statistics","stats","",0,false]
]

def list keys=["edit_tx","edit_ty","edit_tz","edit_rx","edit_ry","edit_rz","edit_sx","edit_sy","edit_sz","edit_scale"]

fn hotkey(int code,bool ctrl,bool editor,bool selected,int cameras) str {
   if !ctrl && code>=key.KEY_1 && code<=key.KEY_9 && code-key.KEY_1<cameras {
      return "camera "+to_str(code-key.KEY_1+1)
   }
   if !editor && code!=key.KEY_F { return "" }
   if !selected && !ctrl && (code==key.KEY_W || code==key.KEY_E || code==key.KEY_R) { return "" }
   for row in rows {
      if code>0 && int(row.get(4))==code && bool(row.get(5))==ctrl { return to_str(row.get(2)) }
   }
   ""
}

fn _section(dict state,list names,int index,int section) str {
   mut chosen=""
   mut i=0
   for row in rows {
      if int(row.get(0))==section {
         def cmd=to_str(row.get(2))
         def enabled=cmd=="assets" || (state.contains("gltf_data") &&
            (cmd!="physics ragdoll" || int(state.get("skin_count",0))>0) &&
            (cmd!="physics drive" || state.get("physics",{}).get("ragdoll",false)) &&
            (cmd!="physics replay" || state.get("physics",{}).get("tape",0)))
         if gui.menu_item("action_"+to_str(i),row.get(1),row.get(3),false,enabled) { chosen=cmd }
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

fn draw(dict state,list names,int index,f64 width) str {
   if !gui.begin_menu_bar() { return "" }
   mut chosen=""
   mut section=0
   def compact=width<490.0
   if !compact || gui.begin_menu("studio","Studio") {
      for label in sections {
         if gui.begin_menu("studio_"+label,label) {
            def action=_section(state,names,index,section)
            if action.len>0 { chosen=action }
            gui.end_menu()
         }
         section+=1
      }
      if compact { gui.end_menu() }
   }
   gui.end_menu_bar()
   if state.contains("gltf_data") && width>=244.0 {
      def running=state.get("physics",{}).get("playing",false)
      if gui.small_button("sim_toggle",running ? "Pause" : "Play",55.0) { chosen="physics toggle" }
      gui.same_line(3.0)
      if gui.small_button("sim_step","Step",48.0) { chosen="physics step" }
      gui.same_line(3.0)
      if gui.small_button("sim_reset","Reset",52.0) { chosen="physics reset" }
      if names.len>0 && width>=300.0 {
         gui.same_line(3.0)
         if gui.small_button("shot_prev","<",26.0) { chosen="camera prev" }
         gui.same_line(3.0)
         if gui.small_button("shot_next",">",26.0) { chosen="camera next" }
      }
      gui.same_line(3.0)
      if gui.small_button("shot_save","Save",48.0) { chosen="camera save" }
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
