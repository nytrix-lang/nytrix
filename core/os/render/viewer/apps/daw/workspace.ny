;; Shared Studio navigation and initialization for both window hosts.
module core.os.render.viewer.apps.daw.workspace(configure,select_view,inspect,status_hint,focus_layout)
use core
use core.common as common
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.piano as piano
use core.os.render.viewer.apps.daw.synth as synth

fn _initial_workspace(dict s) {
   ;; Start a real project in an existing workspace. The same options are
   ;; useful for deterministic framebuffer captures; no synthetic UI state.
   def str view=common.env_lower("NY_DAW_VIEW")
   ;; Use explicit IDs rather than relying on a dynamic list-to-int
   ;; conversion (optimized native builds must preserve the workspace ID).
   s["devices"]=common.env_toggle("NY_DAW_DEVICES",false)
   def detail=common.env_lower("NY_DAW_DETAIL")
   if detail=="hidden" { s["detail_open"]=false }
   elif detail=="devices" { s["detail_mode"]=1 }
   elif detail=="generate" { s["detail_mode"]=2 }
   elif detail=="mixer" { s["detail_mode"]=3 }
   def catalog=common.env_lower("NY_DAW_BROWSER")
   if catalog=="hidden" { s["browser_open"]=false }
   elif catalog=="effects" { s["browser_page"]=1 }
   elif catalog=="chains" { s["browser_page"]=2 }
   if view=="guide" { s["guide_pending"]=true }
   elif view=="steps" { s["tab"]=0 }
   elif view=="piano" || view=="notes" { s["tab"]=1 }
   elif view=="tracker" { s["tab"]=2 }
   elif view=="session" {
      if session.enable_session(s) { s["tab"]=3 }
   }
   elif view=="arrange" || view=="arrangement" { s["tab"]=4 }
   elif view=="generate" { s["tab"]=8 }
   elif view=="mixer" { s["tab"]=5 }
   elif view=="sound" || view=="panel" { s["tab"]=6 }
   elif view=="synth" || view=="instrument" { s["tab"]=7 }
   elif view=="fx" || view=="motion" || view=="envelope" {
      s["tab"]=7 s["synth_front"]=true
      s["synth_front_page"]=view=="fx" ? 3 : (view=="motion" ? 2 : 1)
   }
   if common.env_present("NY_DAW_TRACK") {
      _=session.select_track(s,common.env_int_clamped("NY_DAW_TRACK",1,1,6)-1)
   }
   if int(s["tab"])<=2 { s["note_workspace"]=int(s["tab"]) }
   def str panel=common.env_lower("NY_DAW_PANEL")
   def list panels=["sound","rack","plugins","project"]
   for i in range(panels.len) { if panel==panels[i] { s["inspector_page"]=i } }
   def str graph=common.env_lower("NY_DAW_GRAPH")
   def list graphs=["signal","modulation","routing","rack","grid"]
   for i in range(graphs.len) { if graph==graphs[i] { s["synth_graph"]=i } }
   def str node=common.env_trim("NY_DAW_NODE")
   if node!="" { s["synth_node"]=node }
   if common.env_toggle("NY_DAW_PRESETS",false) { s["tab"]=7 s["synth_presets"]=true }
   if common.env_present("NY_DAW_STRIP") {
      def int strip=common.env_int_clamped("NY_DAW_STRIP",0,0,6)
      s["strip"]=strip s["synth_strip"]=strip
   }
}

fn focus_layout(dict s) {
   "Temporarily clear the work area. Restore the exact previous docks."
   if s.contains("saved_docks") {
      def docks=s["saved_docks"]
      s["arr_launcher"]=docks.get("arr_launcher",true)
      s["browser_open"]=docks.get("browser_open",true)
      s["detail_open"]=docks.get("detail_open",true)
      s["detail_mode"]=docks.get("detail_mode",0)
      s["inspector_open"]=docks.get("inspector_open",false)
      s["devices"]=docks.get("devices",false)
      _=dict_remove(s,"saved_docks")
   } else {
      s["saved_docks"]={"arr_launcher":s.get("arr_launcher",true),"browser_open":s.get("browser_open",true),"detail_open":s.get("detail_open",true),
         "inspector_open":s.get("inspector_open",false),"devices":s.get("devices",false),"detail_mode":s.get("detail_mode",0)}
      piano.cancel(s)
      s["arr_launcher"]=false s["browser_open"]=false s["detail_open"]=false s["inspector_open"]=false s["devices"]=false
   }
   gui.clear_focus()
}

fn status_hint(dict s) str {
   "Keep feedback from edits, saves and device errors ahead of workspace guidance."
   def message=to_str(s.get("message",""))
   if message!="" && message!=s.get("welcome","") { return message }
   if s.contains("saved_docks") { return "Focus mode · Ctrl Shift I restores your panels" }
   if s.get("devices",false) { return "Drag an effect to a slot · Ctrl J closes Devices" }
   def int view=int(s.get("tab",4))
   if view==5 { return "Select a channel · Drag gain or pan · Alt 1–6 switches tracks" }
   if view==7 { return "Choose a sound · Ctrl J opens Devices · F7 opens track settings" }
   if view==3 { return "Choose a slot · Shift + arrows extends the selection" }
   if view==2 { return "Edit the pattern · F1 opens Arrangement" }
   if view==1 { return "Draw notes or select a region · Scroll to change pitch" }
   if view==0 { return "Click a step to toggle it · Alt 1–6 switches tracks" }
   if view==6 { return "Adjust the selected track or project · Ctrl K finds a control" }
   if view==8 { return "Generate a pattern for the selected track" }
   message!="" ? message : "Select a clip to edit · Ctrl K opens the guide"
}

fn configure(dict state,str command) {
   def rack=command=="--rack"
   def instrument=command=="--instrument"
   def insert=command=="--plugin" || instrument
   state["studio"]=true
   state["example"]=command=="--demo"
   state["tab"]=(command=="--synth" || rack || insert) ? 7 : 4
   if !state.get("loaded",false) && !rack && !insert {
      state["welcome"]=command=="--demo" ? "Example project · Space to play, select a clip to edit." : "Select a clip to edit, or Generate to start a pattern."
      state["message"]=state["welcome"]
   }
   state["note_workspace"]=1
   state["last_workspace"]=4
   _initial_workspace(state)
   if int(state["tab"])!=6 && int(state["tab"])!=8 { state["last_workspace"]=int(state["tab"]) }
   if instrument { _=session.select_track(state,int(state.get("insert_track",0))) }
   state["inspector_open"]=int(state["tab"])==6 || rack || insert
   if rack || insert { state["inspector_page"]=2 }
}

fn select_view(dict s,int requested) {
   mut int view=requested
   if s.get("studio",false) {
      if view==4 && !session.enable_arrangement(s) { return }
      if view==3 && !session.enable_session(s) { return }
   } elif s.get("session_mode",false) && view==4 { view=3 }
   if view>=0 && view<=2 { s["note_workspace"]=view }
   if int(s.get("tab",0))==1 && view!=1 { piano.cancel(s) }
   if int(s.get("tab",0))==7 && view!=7 {
      synth.release_workspace(s)
      s["synth_pointer_capture"]=false
   }
   if view!=6 && view!=8 { s["last_workspace"]=view }
   s["tab"]=view
}

fn inspect(dict s,int page) {
   "Use one inspector destination across menus, mixer and task finder."
   s["inspector_page"]=page
   if s.get("can_dock",false) {
      s["inspector_open"]=true
      _=gui.reset_window_scroll("instrument")
   } else {
      select_view(s,6)
      _=gui.reset_window_scroll("sequencer")
   }
}
