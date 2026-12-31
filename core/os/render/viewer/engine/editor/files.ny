;; Keep the directory model alive while switching between the asset browser,
;; tree, inspector and viewport. Only visible rows submit widgets.
module core.os.render.viewer.engine.editor.files(draw,open,open_project,visit_folder,close,active,shortcut,focus_filter,focus_pending,set_filter,take_preview,selected_file,select_file,pointer_nav)
use core
use core.os.render.viewer.apps.files.browser.finder as finder
use core.os.render.viewer.apps.files.browser.picker as picker
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.platform.api (MOUSE_BUTTON_4,MOUSE_BUTTON_5)
use core.os.render.viewer.graphics.assets.viewer as assets
use core.os.fs as fs

mut dict model={}
mut bool active=false
mut bool focus_pending=false
mut any pending_filter=nil
mut str _host=""

fn focus_filter() { focus_pending=true }

fn set_filter(str query) {
   pending_filter=query
}

fn close() { active=false focus_pending=false _host="" }

fn open_project(str root,str file="") {
   "Use the editor project as the tree root. Keep browser history and filters when resuming."
   if !model.len {
      model=picker.create_project(root,"editor_main",root,assets.gltf_asset_roots(),true)
   }
   if file!="" && selected_file()!=file { _=select_file(file) }
}

fn open(str root,str host="editor_main") {
   active=true
   if !model.len {
      def project=fs.is_dir("etc/assets") ? "etc/assets" : (root.len>0 && fs.is_dir(root) ? root : ".")
      model=picker.create_project(root,host,project,assets.gltf_asset_roots(),true)
   }
   if model.get("prefix","")!=host+"::" { _host="" }
   model["prefix"]=host+"::"
}

fn visit_folder(str folder) bool {
   if !model.len { open(".") }
   if !finder.visit(model,folder) { return false }
   model["query"]=""
   focus_filter()
   true
}

fn shortcut(int k,bool ctrl,bool alt) bool {
   active && picker.shortcut(model,k,ctrl,alt)
}

fn take_preview() str { picker.take_preview(model) }

fn selected_file() str { picker.selected_file(model) }

fn select_file(str file) bool {
   if !model.len { open(".") }
   pending_filter=nil
   picker.select_file(model,file)
}

fn _contains(list r,f64 x,f64 y) bool {
   r.len==4 && x>=float(r[0]) && y>=float(r[1]) && x<float(r[0])+float(r[2]) && y<float(r[1])+float(r[3])
}

fn pointer_nav(int button,f64 x,f64 y,str top_window="") bool {
   "Side buttons use the same history as Back and Forward only in the file browser."
   if button!=MOUSE_BUTTON_4 && button!=MOUSE_BUTTON_5 { return false }
   if !active || _host=="" || !gui.window_visible(_host) || gui.any_popup_open() || gui.mouse_down() || gui.drag_active() { return false }
   if !_contains(model.get("bodyBounds",[]),x,y) || !gui.hit_test(x,y) { return false }
   if top_window!="" {
      if top_window!=_host { return false }
   } else {
      ;; The caller can supply an exact topmost window. With only the public
      ;; GUI hit-test, decline ambiguous overlaps rather than navigate behind
      ;; another visible tool or a dock tab.
      mut seen=false
      for node in gui.accessibility_tree().get("children",[]) {
         if !_contains(node.get("bounds",[]),x,y) { continue }
         if node.get("id","")!="window:"+_host { return false }
         seen=true
      }
      if !seen { return false }
   }
   _=picker.travel_history(model,button==MOUSE_BUTTON_4 ? -1 : 1)
   true
}

fn draw(any window,str host="editor_main") str {
   if !model.len { open(".",host) }
   model["prefix"]=host+"::"
   _host=host
   if is_str(pending_filter) {
      model["query"]=pending_filter
      model["dirty"]=true
      pending_filter=nil
   }
   if focus_pending { model["focus"]=true focus_pending=false }
   picker.draw(model,window)
}
