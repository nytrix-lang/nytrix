;; Studio borrows the editor's renderer, window, fonts and event queue.
;; Keep one document per editor. Hardware resources only live while visible.
module core.os.render.viewer.apps.editor.studio(open,dirty,save,suspend,event,frame,import_sample)
use core
use core.math (max)
use core.os.path as path
use core.os.render as gfx
use core.os.render.window.consts as key
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.daw.workspace as workspace
use core.os.render.viewer.apps.daw.actions as actions
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.ui as daw

fn dirty(any s) bool { is_dict(s) && session.changed(s) }

fn save(any s) bool { !dirty(s) || session.save(s) }

fn open(any current,str file="",bool demo=false) any {
   if is_dict(current) {
      if file=="" || (current["loaded"] && current["file"]==file) { return current }
      if dirty(current) {
         current["message"]="Save this project before opening "+path.basename(file)
         return current
      }
   }
   ;; Validate replacements in isolation. Keep history and selections intact
   ;; if the incoming project is missing or malformed.
   def state=session.create(file!="" ? file : (demo ? "Demo.nydaw" : "Untitled.nydaw"),demo)
   if file!="" && !session.load(state,file) { session.close(state) return nil }
   workspace.configure(state,demo ? "--demo" : "")
   if is_dict(current) { session.close(current) }
   state
}

fn import_sample(dict s,str file) bool {
   "Use the same sample validation and undo history as a drop in Studio."
   if !session.drop(s,{"paths":[file]},int(s["track"])) { return false }
   s["browse"]=false
   workspace.select_view(s,7)
   session.flush(s)
   true
}

fn suspend(dict s) {
   _=daw.event(s,key.EVENT_FOCUS_OUT,{})
   session.flush(s)
   session.close(s)
   s["analysis_ready"]=false
   s["analysis_meter"]=0
   gui.close_all_popups()
   gui.cancel_drag()
   for id in ["studioHost","studioFind","deviceStrip","browser","detail","transport","studioNav","sequencer","instrument","library","studioStatus"] {
      gui.show_window(id,false)
   }
}

fn event(dict s,int typ,any data) {
   if !daw.event(s,typ,data) { gui.feed_event(typ,data) }
}

fn _navigation(dict s,f64 width,f64 height) str {
   def z=gui.scale()
   mut str target=""
   gui.show_window("studioHost",true)
   gui.apply_window_rect("studioHost",[0.0,0.0,width,height])
   if gui.begin_window("studioHost","",0.0,0.0,width,height,{"pinned":true,"titlebar":false,"movable":false,"resizable":false,"closable":false,"collapsible":false,"scrollable":false}) {
      def wide=width>=710.0*z
      def tiny=width<350.0*z
      def h=gui._item_h()
      gui.layout_row(wide ? [104.0*z,0.0,86.0*z,90.0*z,94.0*z,86.0*z] : [tiny ? 40.0*z : 100.0*z,0.0,tiny ? 40.0*z : 96.0*z],4.0*z)
      def back=tiny ? actions.icon("code","code","Editor","Return to editor · Ctrl Shift U",0.0,h) :
      actions.button("code","code","Editor","Return to editor · Ctrl Shift U",0.0,h)
      if back { target="code" }
      ;; The transport owns the file name and save state. Keep the host
      ;; strip useful when the timeline is hidden behind another editor.
      def int tracks=s["doc"]["tracks"].len,bars=s["doc"]["bars"].len
      def summary=to_str(tracks)+(tracks==1 ? " track" : " tracks")+"  ·  "+to_str(bars)+(bars==1 ? " bar" : " bars")
      gui.text_cell(tiny ? "Studio" : (s.get("session_mode",false) ? "Session" : "Arrangement")+"  /  "+summary)
      gui.tooltip(to_str(s["file"])+(dirty(s) ? " · Unsaved changes" : ""))
      if wide {
         if actions.button("files","folder","Files","Browse files",0.0,h) { target="files" }
         if actions.button("scene","file_3d","Scene","Open the scene viewport",0.0,h) { target="scene" }
         if actions.button("player","sound","Player","Browse and preview audio files",0.0,h) { target="audio" }
         if actions.button("input","preferences","Input","Inspect keyboard, pointer and controllers",0.0,h) { target="input" }
      } else {
         def menu=tiny ? actions.icon("workspaces","more","Switch","Switch workspace",0.0,h) :
         actions.button("workspaces","more","Switch","Switch workspace",0.0,h)
         if actions.popup_at("studioSwitch",gui.last_item_rect(),menu,200.0*z) {
            if gui.menu_item("files","Files") { target="files" }
            if gui.menu_item("scene","Scene") { target="scene" }
            if gui.menu_item("player","Sound player") { target="audio" }
            if gui.menu_item("input","Input") { target="input" }
            gui.end_popup()
         }
      }
      gui.finish_layout_row()
      gui.end_window()
   }
   target
}

fn frame(dict s,any win,int font,f64 sw,f64 sh,f64 dt) bool {
   if !gfx.begin_frame_clear(gui.theme_color("window")) { return false }
   gui.prepare_input(win,sw,sh)
   gfx.set_ortho_2d(0.0,sw,0.0,sh)
   gui.begin_frame(0,font,sw,sh,dt)
   def f64 height=gui._item_h()+2.0*gui._pad()+gui._gap()
   s["editor_target"]=_navigation(s,sw,height)
   daw.draw(s,sw,max(1.0,sh-height),0.0,height)
   gui.end_frame()
   gfx.end_frame()
}
