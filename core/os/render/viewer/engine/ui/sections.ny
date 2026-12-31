;; The studio's dock windows, as one table: what the Window menu lists, what
;; the `window` command opens, and where a window goes when a saved layout
;; has never heard of it. Whether one is open is the gui's own flag, which
;; the layout file keeps, so there is nothing to mirror here.
module core.os.render.viewer.engine.ui.sections(rows,row_for,find,page_window,shown,front,open,close,settle,adopt)
use core
use core.str as str
use core.os.render.viewer.interface.toolkit.gui as gui

;; [id, title, inspector page or -1, icon, window it joins as a tab,
;;  open at first: 0 no, 1 with room for three columns, 2 always, shortcut].
mut list _rows=[]

fn rows() list {
   if _rows.len==0 {
      _rows=[
         ["studio_style","Style",-1,"sliders","editor_main",1,""],
         ["studio_layout","Layout",-1,"layout_grid","editor_main",1,""],
         ["studio_game","Game",-1,"play","asset_browser",1,""],
         ["environment","Environment",1,"sun","inspector",2,"Alt+2"],
         ["effects","Effects",11,"effect","inspector",2,""],
         ["debug_views","Debug",12,"debug","inspector",2,"F4"],
         ["render_view","Render",2,"shading","inspector",0,"Alt+3"],
         ["camera_view","Camera",3,"asset_camera","inspector",0,"Alt+4"],
         ["physics_view","Physics",4,"box","inspector",0,"Alt+5"],
         ["time_view","Time",8,"timer","inspector",0,"Alt+9"],
         ["engine_view","Engine",7,"preferences","inspector",0,"Alt+8"],
         ["studio_expo","Engine Expo",-2,"asset_grid","inspector",0,"Ctrl+Shift+P"],
         ["materials","Material graph",-2,"asset_material","inspector",0,""]]
   }
   _rows
}

fn row_for(str id) list {
   for r in rows() { if to_str(r[0])==id { return r } }
   []
}

fn find(str words) str {
   "The window with this id or title, or an empty string."
   def str want=str.lower(str.strip(words))
   for r in rows() {
      def str id=to_str(r[0])
      if id==want || id=="studio_"+want || str.lower(to_str(r[1]))==want { return id }
   }
   ""
}

fn page_window(int page) str {
   "The window that holds an inspector page; empty for the pages of the selected object."
   ;; Counters are a group of the render window, not a window of their own.
   def int want=page==10 ? 2 : page
   if want<0 { return "" }
   for r in rows() { if int(r[2])==want { return to_str(r[0]) } }
   ""
}

fn shown(str id) bool { "Open, be it as a tab in the back." gui.window_visible(id) }

fn front(str id) bool {
   "Open and not hidden behind another tab."
   def st=gui._window_lookup(id)
   is_dict(st) && st.get("open",true) && (to_str(st.get("dock",""))=="" || st.get("dock_show",true))
}

;; A window asked for in the frame that opens the studio would be closed again
;; when the layout is read, so the wish is repeated once that is done.
mut str _wish=""

fn open(str id) {
   ;; A close click nobody collected would shut it again at once.
   _=gui.window_closed(id)
   gui.show_window(id,true)
   _=gui.focus_window(id)
   _wish=id
}

fn close(str id) { _wish="" gui.show_window(id,false) }

fn settle() {
   "After the layout was read or built: keep the last wish."
   if _wish=="" { return }
   def str id=_wish
   _wish=""
   gui.show_window(id,true)
   _=gui.focus_window(id)
}

fn _front_of(any node,str id) str {
   ;; The tab in front of the panel that holds `id`.
   if gui._dk_is_split(node) {
      def str a=_front_of(node.get(3),id)
      return a!="" ? a : _front_of(node.get(4),id)
   }
   if !gui._dk_is_leaf(node) || !gui._dk_contains(node,id) { return "" }
   to_str(node.get(2).get(int(float(node.get(1,0.0))),""))
}

fn adopt(str space,str saved,bool wide) int {
   "Give every window of the table that `saved` does not mention its place beside its host, leaving the rest of the arrangement and the tabs in front as they are. An empty `saved` is a new layout. Returns how many were added."
   mut int added=0
   for r in rows() {
      def str id=to_str(r[0])
      ;; A mentioned one was moved, floated or closed by the user.
      if saved!="" && str.find(saved,"|"+id+" ")>=0 { continue }
      def list here=gui.dock_windows(space)
      if here.contains(id) { continue }
      mut str host=to_str(r[4])
      if !here.contains(host) { host=here.contains("inspector") ? "inspector" : "editor_main" }
      if !here.contains(host) { continue }
      def str ahead=_front_of(gui._dock_space(space).get("tree",0),host)
      if !gui.dock_window(space,id,host,"center") { continue }
      def int first=int(r[5])
      gui.show_window(id,first==2 || (first==1 && wide))
      ;; Its tab may be drawn before the window ever was.
      mut st=gui._dock_window_state(id)
      st["title"]=to_str(r[1])
      gui._window_store(st)
      if ahead!="" {
         mut sp=gui._dock_space(space)
         sp["tree"]=gui._dk_set_active(sp.get("tree",0),ahead)
      }
      added+=1
   }
   added
}
