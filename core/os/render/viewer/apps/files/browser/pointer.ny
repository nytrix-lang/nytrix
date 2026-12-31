;; Manager navigation uses the real clipped row geometry from the last frame.
;; Extra mouse buttons never act on the scene, change files or steal a drag.
module core.os.render.viewer.apps.files.browser.pointer(event)
use core
use core.os.fs as fs
use core.os.render.window as win
use core.os.render.window.consts as key
use core.os.render.window.platform.api (MOUSE_BUTTON_MIDDLE,MOUSE_BUTTON_4,MOUSE_BUTTON_5)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.files.browser.finder as finder
use core.os.render.viewer.apps.files.browser.panes as panes
use core.os.render.viewer.apps.files.ops.actions as actions
use core.os.render.viewer.apps.files.routes as routes

fn _contains(list r,f64 x,f64 y) bool {
   r.len==4 && x>=float(r[0]) && y>=float(r[1]) &&
   x<float(r[0])+float(r[2]) && y<float(r[1])+float(r[3])
}

fn _live_tab(dict s,dict hit) bool {
   def side=int(hit.get("side",-1))
   if side<0 || side>=s.get("panes",[]).len { return false }
   def tab=panes.current(s,side)
   ;; Each new tab receives a monotonic serial. Comparing boxed dictionary
   ;; handles via to_int is not a stable native identity operation.
   def slot=int(s.get("panes")[side].get("index",0))
   int(tab.get("serial",0))==int(hit.get("serial",-1)) && slot==int(hit.get("slot",-1)) &&
   tab.get("dir")==hit.get("folder") && tab.get("editing","")=="" && tab.get("pending",{}).len==0
}

fn event(dict s,any window,int typ,any data) bool {
   if typ!=key.EVENT_MOUSE_BUTTON_PRESSED { return false }
   if !is_dict(data) { return false }
   def int page=int(s.get("page",0))
   if page!=routes.FILES || bool(s.get("storage",false)) { return false }
   def button=int(data.get("button",-1))
   if button!=MOUSE_BUTTON_MIDDLE && button!=MOUSE_BUTTON_4 && button!=MOUSE_BUTTON_5 { return false }
   def p=s.get("preview",{})
   if (p.get("active",false) && !p.get("inline",false)) || actions.reviewing(s) ||
   gui.any_popup_open() || gui.drag_active() || gui.mouse_down() || gui.active_id()!="" ||
   data.get("touch",false) || data.get("relative",false) { return false }
   if !window || win.mouse_down(window,0) || win.mouse_down(window,1) { return false }
   def extent=win.size(window)
   def fb=win.get_framebuffer_size(window)
   if extent.len<2 || fb.len<2 || extent[0]<=0 || extent[1]<=0 { return false }
   def cursor=win.cursor_pos(window)
   def x=float(data.get("x",cursor.get(0,-1.0)))*float(fb[0])/float(extent[0])
   def y=float(data.get("y",cursor.get(1,-1.0)))*float(fb[1])/float(extent[1])
   def top=gui.top_window_at(x,y)
   if top=="" { return false }
   if button==MOUSE_BUTTON_MIDDLE {
      for row in s.get("rowHits",[]) {
         if !_contains(row.get("bounds",[]),x,y) || !_live_tab(s,row) || !row.get("directory",false) { continue }
         def side=int(row.get("side"))
         def source=row.get("source","file")
         def owner=!s.get("sidebar",false) && (source=="place" || source=="tree") ? "lateral" : "pane"+to_str(side)
         if top!=owner { continue }
         def folder=to_str(row.get("path",""))
         if folder=="" || !fs.is_dir(folder) { return false }
         panes.open_tab(s,side,folder)
         s["active"]=side
         ;; A second press in the same event batch must not hit old rows.
         s["rowHits"]=[]
         s["paneHits"]=[]
         gui.clear_focus(true)
         _=gui.focus_window("pane"+to_str(side))
         return true
      }
      return false
   }
   for hit in s.get("paneHits",[]) {
      def side=int(hit.get("side",-1))
      if top!="pane"+to_str(side) || !_contains(hit.get("bounds",[]),x,y) || !_live_tab(s,hit) { continue }
      def tab=panes.current(s,side)
      s["active"]=side
      _=finder.travel(tab,button==MOUSE_BUTTON_4 ? -1 : 1)
      s["rowHits"]=[]
      gui.clear_focus(true)
      _=gui.focus_window(top)
      return true
   }
   false
}
