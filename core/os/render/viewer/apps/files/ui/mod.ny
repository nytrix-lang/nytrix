;; Immediate-mode Manager layout. Keep folder state independent of the window.
module core.os.render.viewer.apps.files.ui(create, external_drop, drag_out, event, pointer_event, draw, draw_navigation, close, open_preview, prepare_assets, draw_preview_backdrop, prepare_preview, suspend, clear_chrome, open_storage, storage_visible, reveal_document, commands_ready, run_command, enable_sidebar, sidebar_detail, sidebar_busy, sidebar_close_detail, sidebar_refresh, sidebar_prepare, draw_sidebar, draw_sidebar_detail, sidebar_hide, sidebar_target_action)
use core
use core.encoding as encoding
use core.common as common
use core.str as str
use core.math (min, max)
use core.os (ticks, getcwd)
use core.os.path as path
use core.os.fs as fs
use core.os.sys as sys
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.apps.files.browser.finder as finder
use core.os.render.viewer.apps.files.browser.panes as panes
use core.os.render.viewer.apps.files.browser.pointer as pointer
use core.os.render.viewer.apps.files.browser.clipboard as clip
use core.os.render.viewer.apps.files.browser.locations as loc
use core.os.render.viewer.apps.files.browser.bookmarks as bookmarks
use core.os.render.viewer.apps.files.routes as routes
use core.os.render.viewer.apps.files.ui.documents as docbar
use core.os.render.viewer.apps.files.ui.commands as center
use core.os.render.viewer.apps.editor.buffer.documents as documents
use core.os.render.viewer.apps.files.ops as ops
use core.os.render.viewer.apps.files.ops.changes as changes
use core.os.render.viewer.apps.files.ops.actions as actions
use core.os.render.viewer.apps.files.desktop as desktop
use core.os.render.viewer.apps.files.ops.transfers as jobs
use core.os.render.viewer.apps.files.ops.staging as stage
use core.os.render.viewer.apps.files.preview.panel as panel
use core.os.render.viewer.apps.files.preview as preview
use core.os.render.viewer.apps.files.preview.thumbnails as thumbnails
use core.os.render.viewer.apps.files.ui.properties as props
use core.os.render.viewer.apps.files.preview.cache as preview_cache
use core.os.render.viewer.apps.editor.project as project
use core.os.render as gfx
use core.os.render.window.consts as key
use core.os.render.window
use core.os.render.viewer.apps.files.browser.selection as sel
use core.os.render.viewer.apps.files.browser.tree as tree
use core.os.render.viewer.apps.files.browser.scans as scans
use core.os.render.viewer.apps.files.system as tasks
use core.os.render.viewer.apps.files.preview.effects as effects

def fixed = {"pinned":true, "titlebar":false, "movable":false, "resizable":false,
   "collapsible":false, "closable":false, "scrollable":false}
def rail_fixed = {"pinned":true,"titlebar":false,"movable":false,"resizable":false,
   "collapsible":false,"closable":false,"scrollable":false,"flat":true}

fn create(str root, bool background=true) dict {
   def s = panes.create(root, background)
   s["page"]=routes.FILES
   s["storage"]=false
   panel.init(s)
   s["thumbnails"]=thumbnails.create()
   s["queue"] = dict(32)
   s["tree"] = tree.create(panes.current(s, 0).get("dir"), background)
   _ = tree.rows(s.get("tree"), false)
   if ops.supported() { s["trash"] = changes.trash_dir() s["trashFolders"]=changes.trash_folders() }
   s["pins"] = bookmarks.load()
   s["home"] = path.home_dir()
   s["cwd"] = getcwd()
   s
}

fn _in_trash(dict s,str folder) bool {
   if folder=="" || !ops.supported() { return false }
   if folder==s.get("trash","") || _has(s.get("trashFolders",[]),folder) { return true }
   ;; Avoid mount-table scanning for ordinary folders during layout.
   if path.basename(folder)!="files" { return false }
   changes.in_trash(folder)
}

fn _refresh_trash(dict s) {
   if ops.supported() { s["trashFolders"]=changes.trash_folders() }
}

fn _edit(dict tab, str mode) {
   def row = finder.selected(tab)
   if mode == "rename" && sel.mark_count(tab) > 1 { tab["message"] = "Select one item to rename." return }
   if mode == "rename" && row.len == 0 { return }
   tab["editing"] = mode
   tab["draft"] = mode == "rename" ? row[0] : (mode == "location" ? tab.get("dir") : "")
   if mode == "rename" { tab["reveal"] = true }
   tab["focus"] = "draft"
   tab["message"] = ""
}

fn _rename(dict s, dict tab) {
   if ops.supported() && sel.mark_count(tab) > 1 { actions.review(s, tab) }
   else { _edit(tab, "rename") }
}

fn _quick(dict p) bool { p.get("active") && !p.get("inline", false) }

fn _dismiss(dict s) {
   def p = s.get("preview")
   panel.cancel(s)
   gui.show_window("quick", false)
   gui.show_window("fx_panel", false)
   gui.clear_focus()
}

fn _open(dict s, dict tab, bool quick=false) {
   def row = finder.selected(tab)
   if row.len == 0 { return }
   if row[3] { _ = finder.visit(tab, row[1]) }
   elif !quick && docbar.lookup(s,to_str(row[1])).len>0 { _open_in_editor(s,to_str(row[1])) }
   elif !quick && s.get("embedded",false) && project.file_kind(path.basename(row[1]))!="image" && _editor_source(row[1]) {
      s["openRequest"]=row[1]
   } else { open_preview(s, row[1]) }
}

fn _editor_candidate(str file) bool {
   if file=="" { return false }
   def kind=project.file_kind(path.basename(file))
   kind=="code" || kind=="doc" || kind=="data" || kind=="shader" || kind=="file" || kind=="image"
}

fn _editor_source(str file) bool {
   ;; Use the existing bounded Quick Look classifier. Don't pass an arbitrary
   ;; binary with a text extension to the editor as an editable source.
   if !_editor_candidate(file) || !fs.is_file(file) { return false }
   if ops.supported() && !props.inspect(file).get("regular",false) { return false }
   mut flags=0
   #linux { flags=0xA0800 } #endif
   def int fd=__open_raw(file,flags,0)
   if fd<0 { return false }
   defer { sys.sys_close_quiet(fd) }
   if ops.supported() && preview_cache.source_info(fd).get("stamp","")=="" { return false }
   def limit=16385
   def ptr buf=bytes_new_raw(limit+1)
   if !buf { return false }
   mut n=0
   while n<limit {
      def count=__read_fd_raw(fd,ptr_add(buf,n),limit-n)
      if count<0 { return false }
      if count==0 { break }
      n+=count
   }
   def kind=preview.classify(file,init_str(buf,n)).get("kind","")
   kind=="Text" || (kind=="Image" && project.file_kind(path.basename(file))=="image")
}

fn _open_in_editor(dict s,str file,bool live=false) {
   if !s.get("embedded",false) { return }
   if live && !documents.live_preview(file) { gui.toast("This file has no live editor preview.",true) return }
   def doc=docbar.lookup(s,file)
   if doc.len>0 {
      docbar.request_buffer(s,int(doc.get("index",-1)),live ? "preview" : "")
      return
   }
   if !_editor_source(file) {
      gui.toast("Open in editor supports text and image files.",true)
      return
   }
   s["openRequest"]=file
   s["editorViewRequest"]=live ? "preview" : ""
}

fn _keep_buffer(dict s,str file,str view="asset") {
   if !s.get("embedded",false) || file=="" { return }
   def doc=docbar.lookup(s,file)
   if doc.len>0 { docbar.request_buffer(s,int(doc.get("index",-1)),view) return }
   if !fs.is_file(file) || (ops.supported() && !props.inspect(file).get("regular",false)) {
      gui.toast("Only regular files can be kept as buffers.",true)
      return
   }
   if view!="scene" && _editor_source(file) { _open_in_editor(s,file) return }
   ;; Explicit opt-in for non-text files. The editor creates a read-only
   ;; metadata buffer instead of decoding arbitrary bytes as editable text.
   s["openRequest"]=file
   s["editorViewRequest"]=view
}

fn storage_visible(dict s) bool {
   int(s.get("page",0))==routes.FILES && bool(s.get("storage",false))
}

fn _close_storage(dict s) {
   if !s.get("storage",false) { return }
   s["storage"]=false
   tasks.storage_suspend()
   gui.close_all_popups()
   gui.clear_focus()
}

fn open_storage(dict s,str folder="") {
   #linux {
      if actions.reviewing(s) || actions.busy(s) || s.get("queue",{}).len>0 {
         gui.toast("Finish the current file operation first.",true)
         return
      }
      for pane in s.get("panes",[]) {
         for tab in pane.get("tabs",[]) {
            if tab.get("editing","")!="" { gui.toast("Finish the current file edit first.",true) return }
         }
      }
      def target=folder!="" ? folder : to_str(panes.current(s,int(s.get("active",0))).get("dir"))
      _change_page(s,routes.FILES)
      _dismiss(s)
      s["storage"]=true
      s["rowHits"]=[]
      s["paneHits"]=[]
      tasks.analyze_folder(target)
      gui.clear_focus()
   } #else {
      gui.toast("Storage analysis is available on Linux.",true)
   } #endif
}

fn _toggle_storage(dict s) {
   if storage_visible(s) { _close_storage(s) }
   else { open_storage(s) }
}

fn _browse_document_location(dict s,str folder,str file="") {
   ;; Explicit location actions must not discard a transfer or an edit.
   if actions.reviewing(s) || actions.busy(s) || s.get("queue",{}).len>0 || gui.drag_active("manager-files") {
      gui.toast("Finish the current file operation first.",true)
      return
   }
   def tab=panes.current(s,int(s.get("active",0)))
   if tab.get("editing","")!="" { gui.toast("Finish the current file edit first.",true) return }
   if !fs.is_dir(folder) { gui.toast("Folder is no longer available.",true) return }
   _change_page(s,routes.FILES)
   _close_storage(s)
   _dismiss(s)
   if file=="" { tree.reset(s.get("tree"),folder) }
   if tab.get("dir")!=folder || tab.get("pending",{}).len>0 { _=finder.visit(tab,folder) }
   if file!="" {
      tab["query"]=""
      if str.startswith(path.basename(file),".") { tab["hidden"]=true }
      tab["dirty"]=true
      tab["revealFile"]=file
   }
}

fn _reveal_document(dict s,str file) {
   if !fs.is_file(file) { gui.toast("Document is no longer on disk.",true) return }
   _browse_document_location(s,path.dirname(file),file)
}

fn reveal_document(dict s,str file) { _reveal_document(s,file) }

fn _apply_reveal(dict tab,list rows) {
   def file=to_str(tab.get("revealFile",""))
   if file=="" || tab.get("pending",{}).len>0 { return }
   tab["revealFile"]=""
   if tab.get("dir")!=path.dirname(file) { return }
   for i in range(rows.len) {
      if rows[i][1]==file { sel.choose(tab,i) tab["reveal"]=true return }
   }
   tab["message"]="Document is no longer in this folder."
}

fn open_preview(dict s, str file, bool demo=false, bool raw=false,bool show_effects=false) {
   _change_page(s,routes.FILES)
   _close_storage(s)
   def p = s.get("preview")
   p["inline"] = false
   p["new"] = true
   p["zoom"] = 1.0
   p["demo"] = demo
   p["original"] = false
   p["neighborFile"] = ""
   p["effectsMode"] = demo || show_effects
   effects.init_effects(demo,show_effects)
   if demo {
      panel.cancel(s)
      p["new"] = true
      p["demo"] = true
      p["file"] = "Test scene"
      p["active"] = true
      p["result"] = {"kind":"Image"}
   } else {
      def target=file=="" || path.is_abs(file) ? file : path.normalize(path.join(getcwd(),file))
      panel.request(s, target, raw)
   }
   gui.clear_focus()
}

fn _asset_neighbors(dict s) list {
   def p=s.get("preview")
   if p.get("raw",false) || p.get("demo",false) { return [-1,-1] }
   def file=to_str(p.get("file",""))
   def kind=project.file_kind(path.basename(file))
   if !["image","model","font","audio"].contains(kind) { return [-1,-1] }
   def tab=panes.current(s,int(s.get("active",0)))
   if tab.get("pending",{}).len>0 || tab.get("dir","")!=path.dirname(file) { return [-1,-1] }
   def list rows=sel.visible(tab,to_str(tab.get("query","")),bool(tab.get("hidden",false)),bool(tab.get("descending",false)))
   def int revision=int(tab.get("visibleRevision",0)),serial=int(tab.get("serial",0))
   def side=int(s.get("active",0))
   if p.get("neighborFile","")==file && int(p.get("neighborRevision",-1))==revision &&
   int(p.get("neighborSerial",-1))==serial && int(p.get("neighborSide",-1))==side {
      return [int(p.get("neighborLeft",-1)),int(p.get("neighborRight",-1))]
   }
   mut int at=int(tab.get("index",-1))
   if at<0 || at>=rows.len || rows.get(at,[]).get(1,"")!=file {
      at=-1
      for i in range(rows.len) {
         if rows[i][1]==file { at=i break }
      }
   }
   p["neighborFile"]=file
   p["neighborRevision"]=revision
   p["neighborSerial"]=serial
   p["neighborSide"]=side
   p["neighborLeft"]=-1
   p["neighborRight"]=-1
   if at<0 { return [-1,-1] }
   mut int left=at-1
   while left>=0 {
      def row=rows[left]
      if !row[3] && project.file_kind(to_str(row[0]))==kind { break }
      left-=1
   }
   mut int right=at+1
   while right<rows.len {
      def row=rows[right]
      if !row[3] && project.file_kind(to_str(row[0]))==kind { break }
      right+=1
   }
   p["neighborLeft"]=left
   p["neighborRight"]=right<rows.len ? right : -1
   [left,int(p.get("neighborRight",-1))]
}

fn _navigate_asset(dict s,int delta) bool {
   def list adjacent=_asset_neighbors(s)
   def int at=int(adjacent[delta<0 ? 0 : 1])
   if at<0 { return false }
   def tab=panes.current(s,int(s.get("active",0)))
   def list row=tab.get("filtered",[]).get(at,[])
   if row.len<4 || row[3] || !fs.is_file(to_str(row[1])) { return false }
   sel.choose(tab,at)
   tab["reveal"]=true
   open_preview(s,to_str(row[1]))
   true
}

fn _effects_mode(dict s) bool {
   def p=s.get("preview")
   !s.get("sidebar",false) && bool(p.get("effectsMode",false))
}

fn _toggle_effects(dict s) {
   def p=s.get("preview")
   if s.get("sidebar",false) { return }
   if p.get("demo",false) { effects.toggle_panel() return }
   def on=!bool(p.get("effectsMode",false))
   p["effectsMode"]=on
   effects.init_effects(false,on)
   if !on { _hide("fx_panel") }
   gui.clear_focus()
}

fn _properties(dict s, dict tab) {
   def row = finder.selected(tab)
   if row.len == 0 || sel.mark_count(tab) != 1 {
      tab["message"] = "Select one file or folder to inspect."
      return
   }
   def p = s.get("preview")
   p["inline"] = false
   p["new"] = true
   p["demo"] = false
   panel.request(s, row[1], false, 0, true)
   gui.clear_focus()
}

fn _apply(dict s, dict tab) {
   def action = tab.get("editing", "")
   def draft = tab.get("draft", "")
   if action == "location" {
      if finder.visit(tab, draft) { tab["editing"] = "" }
   }
   elif action == "rename" && ops.supported() {
      if actions.rename_one(s, tab, draft) { tab["editing"] = "" }
   }
   else {
      actions.begin_mutation(s)
      if finder.change(tab, action, draft) {
         tab["editing"] = ""
         panes.refresh_folder(s, tab.get("dir"))
         tree.invalidate(s.get("tree"), tab.get("dir"))
      }
      actions.finish_mutation(s)
   }
   if tab.get("editing", "") == "" { gui.clear_focus() }
   else { tab["focus"] = "draft" }
}

fn _terminal(dict tab, str dir) {
   tab["message"] = desktop.launch(dir) ? "" : "Cannot launch a terminal. Check TERMINAL."
}

fn _enqueue(dict s, dict tab, list rows, str folder, bool move, bool link=false) {
   if actions.busy(s) || s.get("queue").len > 0 { tab["message"] = "Finish or cancel the current transfer first." return }
   if !ops.supported() { tab["message"] = "Transfers are unavailable on this platform." return }
   if rows.len == 0 { tab["message"] = "Select files first." return }
   if _in_trash(s,to_str(folder)) {
      _ = actions.submit(s, "trash", rows)
      return
   }
   if _in_trash(s,to_str(path.dirname(rows[0][1]))) && move {
      tab["message"] = "Use Restore to move items out of Trash."
      return
   }
   if (move || link) && path.dirname(rows[0][1]) == folder { tab["message"] = "Choose a different destination folder." return }
   actions.begin_mutation(s)
   def q = jobs.batch(rows, folder, move, s.get("queue"), link)
   if q.len == 0 { actions.finish_mutation(s) tab["message"] = "Cannot transfer this selection." return }
   tab["message"] = ""
   s["notice"] = ""
   s["dismiss"] = 0
   s["applyAll"] = false
}

fn _drag_slot(dict s) dict {
   ;; Allocate on the long-lived browser state, not in a row draw.
   if !is_dict(s.get("drag")) { s["drag"]=dict(32) }
   s.get("drag")
}

fn _clear_drag(dict s) { _=dict_clear(_drag_slot(s)) }

fn drag_out(dict s,any win) bool {
   "Transfer one frozen selection to the OS; the native drag is COPY-only."
   if s.get("nativeDrag",false) || !gui.drag_active("manager-files") || !gui.mouse_down() || !s.get("dragHeld",false) { return false }
   def drag=borrow(s.get("drag",{}))
   def rows=borrow(drag.get("rows",[]))
   if rows.len==0 { gui.cancel_drag() _clear_drag(s) return false }
   mut str uri_list=""
   for row in rows {
      def str file=to_str(row.get(1,""))
      if file=="" || !path.is_abs(file) { return false }
      ;; URI paths use forward slashes. Encode each byte, then restore
      ;; structural slashes and the drive separator required by file URIs.
      def str normalized=path.sep()=="\\" ? str.str_replace(file,"\\","/") : file
      def str encoded=str.str_replace(encoding.percent_encode(normalized),"%2F","/")
      if normalized.len>2 && normalized[1]==58 {
         uri_list+="file:///"+slice(normalized,0,2)+slice(encoded,4,encoded.len)+"\r\n"
      } elif str.startswith(normalized,"//") {
         uri_list+="file:"+encoded+"\r\n"
      } else {
         uri_list+="file://"+encoded+"\r\n"
      }
   }
   def count=rows.len
   if uri_list=="" { return false }
   if !window.start_file_drag(win,uri_list) {
      if common.env_truthy("NY_FILES_DRAG_TRACE") && !drag.get("nativeRejected",false) {
         drag["nativeRejected"]=true
         print("[files:drag] native handoff rejected backend="+window.backend()+" rows="+to_str(count)+" held="+to_str(window.mouse_down(win,0)))
      }
      return false
   }
   ;; Native pointer capture owns the rest of this gesture. Never turn its
   ;; eventual release into an in-app click, marquee or second transfer.
   s["nativeDrag"]=true
   gui.cancel_drag()
   gui.finish_suppressed_primary()
   _clear_drag(s)
   s["down"]=false
   s["pressed"]=false
   if common.env_truthy("NY_FILES_DRAG_TRACE") { print("[files:drag] native handoff rows="+to_str(count)+" payload="+to_str(uri_list.len)) }
   true
}

fn _hit_bounds(list r,f64 x,f64 y) bool {
   r.len==4 && x>=float(r.get(0)) && y>=float(r.get(1)) &&
   x<float(r.get(0))+float(r.get(2)) && y<float(r.get(1))+float(r.get(3))
}

fn external_drop(dict s, any data) bool {
   "Preview drops are read-only. File panes use the normal copy queue and conflict policy."
   if !is_dict(data) { return false }
   if data.get("direct_saved",false) {
      ;; XDS has already published a new, non-overwriting file. Do not lose
      ;; its refresh notification merely because a different view is open.
      def paths=data.get("paths",[])
      if paths.len!=1 { return false }
      def saved=to_str(paths.get(0,""))
      if !path.is_abs(saved) || !fs.is_file(saved) { return false }
      def folder=path.dirname(saved)
      if !is_dict(s.get("editorBefore")) {
         actions.begin_mutation(s)
         def before=s.get("editorBefore")
         def identity=path.normalize(saved)
         ;; A successful XDS publication requires a previously absent
         ;; destination. Never bless a dirty buffer at that missing path.
         if is_dict(before) && before.contains(identity) {
            before[identity]={"state":"missing"}
         }
      }
      actions.finish_mutation(s)
      panes.refresh_folder(s,folder)
      tree.invalidate(s.get("tree"),folder)
      thumbnails.invalidate(s.get("thumbnails"))
      s["notice"]="Saved "+path.basename(saved)
      s["dismiss"]=ticks()+3500000000
      return true
   }
   if int(s.get("page",0))!=routes.FILES || storage_visible(s) || actions.reviewing(s) || gui.any_popup_open() || center.visible(s) { return false }
   if !commands_ready(s) { return false }
   def rows=jobs.incoming(data.get("paths",[]))
   if rows.len==0 { return false }
   mut int side=int(s.get("active",0))
   mut str target=""
   mut bool pane_hit=false
   def p=s.get("preview")
   if data.contains("x") && data.contains("y") {
      ;; Native positions are window-local; published GUI rectangles use
      ;; framebuffer coordinates, including high-DPI displays.
      mut x=float(data.get("x",0)),y=float(data.get("y",0))
      def win=s.get("win")
      if win {
         def extent=window.size(win)
         def fb=window.get_framebuffer_size(win)
         if extent.len>=2 && fb.len>=2 && float(extent.get(0))>0.0 && float(extent.get(1))>0.0 {
            x=x*float(fb.get(0))/float(extent.get(0))
            y=y*float(fb.get(1))/float(extent.get(1))
         }
      }
      for hit in s.get("paneHits",[]) {
         if _hit_bounds(hit.get("bounds",[]),x,y) {
            side=int(hit.get("side",0))
            def current=panes.current(s,side)
            pane_hit=int(hit.get("serial",-1))==int(current.get("serial",0)) &&
            int(hit.get("slot",-1))==int(s.get("panes")[side].get("index",0)) &&
            hit.get("folder","")==current.get("dir","")
            if pane_hit { break }
         }
      }
      if !pane_hit {
         if _quick(p) && !rows.get(0,[]).get(3,true) {
            open_preview(s,rows.get(0,[]).get(1,""))
            return true
         }
         return false
      }
      def tab=panes.current(s,side)
      ;; A directory row takes precedence over its containing folder. Only
      ;; use hit rectangles from the current pane and current tab snapshot.
      for hit in s.get("rowHits",[]) {
         if int(hit.get("side",-1))==side && hit.get("source","")=="file" &&
         hit.get("directory",false) && int(hit.get("serial",-1))==int(tab.get("serial",0)) &&
         hit.get("folder","")==tab.get("dir","") && _hit_bounds(hit.get("bounds",[]),x,y) {
            target=to_str(hit.get("path",""))
            break
         }
      }
   } elif _quick(p) {
      if rows.get(0,[]).get(3,true) { return false }
      open_preview(s,rows.get(0,[]).get(1,""))
      return true
   } elif s.get("paneHits",[]).len==0 { return false }
   def tab=panes.current(s,side)
   if tab.get("editing","")!="" || tab.get("pending",{}).len>0 { return false }
   def folder=target!="" ? target : to_str(tab.get("dir",""))
   if _in_trash(s,folder) || _in_trash(s,to_str(tab.get("dir",""))) { tab["message"]="Use Delete in Files to move items to Trash." return false }
   s["active"]=side
   _enqueue(s,tab,rows,folder,false)
   s.get("queue",{}).len>0
}

fn _archive(dict s, dict tab, bool unpack) {
   if _in_trash(s,to_str(tab.get("dir"))) { return }
   if actions.busy(s) || s.get("queue").len > 0 { return }
   actions.begin_mutation(s)
   def q = jobs.archive(sel.selected_rows(tab), unpack, s.get("queue"))
   if q.len == 0 { actions.finish_mutation(s) tab["message"] = "Select items to compress or one archive to extract. Requires bsdtar." return }
   tab["message"] = ""
   s["notice"] = ""
   s["dismiss"] = 0
   s["applyAll"] = false
}

fn _transfer(dict s, bool move) {
   def side = int(s.get("active"))
   def tab = panes.current(s, side)
   if !s.get("dual") { tab["message"] = "Open two folders with F3 first." return }
   _enqueue(s, tab, sel.selected_rows(tab), panes.current(s, 1 - side).get("dir"), move)
}

fn close(dict s) {
   actions.close(s)
   scans.close(s)
   tasks.system_close()
   jobs.shutdown(s.get("queue"))
   panel.close(s)
   thumbnails.close(s.get("thumbnails"))
}

fn clear_chrome(dict s) {
   "Clear the Manager's input ownership without resetting other workspace state."
   if int(s.get("page",0))==routes.SYSTEM { tasks.system_suspend() }
   if storage_visible(s) { tasks.storage_suspend() }
   gui.close_all_popups()
   gui.cancel_drag()
   gui.clear_focus(true)
   gui.toast("")
   center.close(s)
   for id in ["navigation","documents","lateral","pane0","pane1","places","folders","previewPane","transfer","quick","fx_panel","diagnostics","main","inspector","batchRename","system","storageDevices","storageAnalysis"] {
      _hide(to_str(id))
   }
   s["rowHits"]=[]
   s["paneHits"]=[]
   s["saveAreas"]=[]
   _=window.set_direct_save_targets(s.get("win"),[])
   _clear_drag(s)
   s["pressed"]=false
   s["down"]=false
   s["popup"]=false
   for pane in s.get("panes",[]) {
      for tab in pane.get("tabs",[]) { tab["marquee"]=[] }
   }
}

fn suspend(dict s) bool {
   "Keep mutations visible until settled; cancel read-only preview work when returning to the editor."
   mut str reason=""
   if actions.reviewing(s) { reason="Apply or cancel the rename review first." }
   elif actions.busy(s) || s.get("queue",{}).len>0 { reason="Finish or cancel the file operation first." }
   elif gui.drag_active("manager-files") || (s.get("drag",{}).len>0 && gui.mouse_down()) { reason="Finish or cancel the drag first." }
   elif int(s.get("frames",{}).get("hidden",0))>0 || int(s.get("frames",{}).get("minimized",0))>0 { reason="Wait for the window to restore first." }
   else {
      for pane in s.get("panes",[]) {
         for tab in pane.get("tabs",[]) {
            if tab.get("editing","")!="" { reason="Apply or cancel the file edit first." }
         }
      }
   }
   if reason!="" { gui.toast(reason,true) return false }
   panel.stop_fragment(s)
   if panel.busy(s) { panel.close(s) }
   clear_chrome(s)
   true
}

fn _poll(dict s) {
   def q = s.get("queue")
   if q.len == 0 { return }
   if q.get("state") == "conflict" { return }
   _ = jobs.advance(q)
   def status = q.get("state", "")
   if status != "done" && status != "failed" && status != "canceled" { return }
   if q.get("completed") > 0 || q.get("error") == -116 {
      s["redo"] = []
      if q.get("reversible") && q.get("steps").len > 0 {
         changes.remember(s, {"action":q.get("move") ? "move" : "create", "steps":q.get("steps")})
      }
      tree.invalidate(s.get("tree"), q.get("folder"))
      if q.get("move") { tree.invalidate(s.get("tree"), path.dirname(q.get("paths")[0])) }
      panes.refresh_folder(s, q.get("folder"))
      if q.get("move") { panes.refresh_folder(s, path.dirname(q.get("paths")[0])) }
   }
   def verb = q.get("action") == "extract" ? "Extracted " : q.get("action") == "compress" ? "Created " : q.get("link") ? "Linked " : (q.get("move") ? "Moved " : "Copied ")
   def summary = verb + to_str(q.get("completed")) + " of " + to_str(q.get("count"))
   if status == "failed" {
      mut reason = "Transfer failed (" + to_str(q.get("error")) + ")."
      if q.get("error") == -18 { reason = "Cannot move a nested mount or special file between filesystems." }
      elif q.get("error") == -116 { reason = "Copied. Check both folders before removing the source." }
      elif q.get("error") == -22 { reason = "Invalid transfer or nested destination." }
      elif q.get("action") == "extract" { reason = "Cannot extract this archive." }
      s["notice"] = reason + "   " + q.get("name") + "    " + summary
   } elif status == "canceled" { s["notice"] = "Canceled    " + summary }
   else {
      s["notice"] = summary + (q.get("skipped") > 0 ? "    Skipped " + to_str(q.get("skipped")) : "    " + q.get("name"))
      s["dismiss"] = ticks() + 3000000000
   }
   def cut=q.get("clipboardCut",{})
   if cut.len>0 && status=="done" && int(q.get("completed",0))==int(q.get("count",0)) &&
   s.get("fileClipboard",{}).get("text","")==cut.get("text","") {
      def offer=window.get_file_clipboard(s.get("win"))
      if offer.get("owned",false) && clip.owns(cut,to_str(offer.get("text",""))) {
         _=window.set_clipboard(s.get("win"),"")
      }
      s["fileClipboard"]={}
   }
   jobs.release_batch(q)
   actions.finish_mutation(s)
}

fn _conflict(dict s, dict q, f64 scale) {
   gui.text(q.get("name") + " already exists in " + q.get("folder"))
   if gui.button("keep", "Keep both", 100.0 * scale) { jobs.resolve_conflict(q, "keep", s.get("applyAll")) }
   gui.same_line(5.0 * scale)
   if gui.button("skip", "Skip", 58.0 * scale) { jobs.resolve_conflict(q, "skip", s.get("applyAll")) }
   gui.same_line(5.0 * scale)
   if jobs.can_replace(q) {
      if gui.button("replace", "Replace", 84.0 * scale) { jobs.resolve_conflict(q, "replace", s.get("applyAll")) }
      gui.same_line(5.0 * scale)
   }
   if gui.button("cancel", "Cancel", 78.0 * scale) { jobs.stop(q) }
   if q.get("count") > 1 {
      gui.same_line(12.0 * scale)
      s["applyAll"] = gui.checkbox("remaining", "Apply to all", s.get("applyAll"))
   }
}

fn _banner(dict s, f64 sw, f64 sh) f64 {
   def q = s.get("queue")
   def until = int(s.get("dismiss", 0))
   if until > 0 && ticks() >= until { s["notice"] = "" s["dismiss"] = 0 }
   def note = s.get("notice", "")
   if q.len == 0 && note == "" { _hide("transfer") return 0.0 }
   def scale = gui.scale()
   def conflict = q.get("state") == "conflict"
   def height = (conflict ? (sw < 550.0 * scale ? 102.0 : 70.0) : 52.0) * scale
   if sh < 240.0 * scale { return 0.0 }
   if !gui.window_visible("transfer") { gui.show_window("transfer", true) }
   if gui.begin_window("transfer", "", 0.0, sh - height, sw, height, fixed) {
      if conflict { _conflict(s, q, scale) }
      elif q.len > 0 {
         if gui.button("cancel", "Cancel", 80.0 * scale) { jobs.stop(q) }
         gui.same_line(8.0 * scale)
         def worker = q.get("worker")
         def written = int(worker.get("done", 0))
         mut detail = ""
         if written > 0 {
            detail = written >= 1048576 ? to_str(int(written / 1048576)) + " MiB" : to_str(int(written / 1024)) + " KiB"
            detail += " written    "
         }
         def caption = q.get("cancel") ? "Canceling…" : to_str(int(q.get("index")) + 1) + " / " + to_str(q.get("count")) + "    " + detail + q.get("name", "")
         gui.progress_bar("progress", jobs.progress(q), caption, max(1.0, gui.remaining_w() - 94.0 * scale))
      } else {
         if gui.button("dismiss", "OK", 60.0 * scale) { s["notice"] = "" }
         gui.same_line(8.0 * scale)
         gui.text(note)
      }
      gui.end_window()
   }
   height + 3.0 * scale
}

fn pointer_event(dict s,any win,int typ,any data) bool {
   if typ==key.EVENT_MOUSE_SCROLL && int(s.get("page",0))==routes.FILES && !storage_visible(s) &&
   !_quick(s.get("preview")) && !actions.reviewing(s) && !gui.any_popup_open() && !gui.drag_active() &&
   (int(data.get("mods",data.get("mod",0))) & key.MOD_CONTROL)!=0 {
      def extent=window.size(win)
      def fb=window.get_framebuffer_size(win)
      if extent.len<2 || fb.len<2 || extent[0]<=0 || extent[1]<=0 { return false }
      def cursor=window.cursor_pos(win)
      def x=float(data.get("x",cursor.get(0,-1.0)))*float(fb[0])/float(extent[0])
      def y=float(data.get("y",cursor.get(1,-1.0)))*float(fb[1])/float(extent[1])
      for hit in s.get("paneHits",[]) {
         def r=hit.get("bounds",[])
         def side=int(hit.get("side",-1))
         if r.len==4 && side>=0 && gui.top_window_at(x,y)=="pane"+to_str(side) &&
         x>=float(r[0]) && y>=float(r[1]) && x<float(r[0])+float(r[2]) && y<float(r[1])+float(r[3]) {
            def tab=panes.current(s,side)
            def dy=float(data.get("dy",0.0))
            if dy!=0.0 && tab.get("editing","")=="" { _content_zoom(tab,dy>0.0 ? 1 : -1) return true }
         }
      }
   }
   pointer.event(s,win,typ,data)
}

fn commands_ready(dict s) bool {
   if actions.reviewing(s) || actions.busy(s) || s.get("queue",{}).len>0 || gui.drag_active("manager-files") { return false }
   for pane in s.get("panes",[]) {
      for tab in pane.get("tabs",[]) { if tab.get("editing","")!="" { return false } }
   }
   true
}

fn run_command(dict s,any win,str id) {
   if !commands_ready(s) { gui.toast("Finish or cancel the current file operation first.",true) return }
   gui.clear_focus(true)
   if str.startswith(id,"buffer:") { docbar.request_buffer(s,int(str.atoi(str.str_slice(id,7,id.len)))) return }
   ;; Revalidate scope at activation time, because scans and preview results
   ;; can change while the command palette is open.
   mut allowed=false
   for row in center.rows(s) { if to_str(row.get(1,""))==id { allowed=true break } }
   if !allowed { return }
   if id=="return-editor" { s["editorRequest"]=true return }
   if id=="project" { _browse_document_location(s,docbar.project_root(s)) return }
   if id=="reveal-buffer" { _reveal_document(s,to_str(docbar.active(s).get("path",""))) return }
   if id=="files" { _change_page(s,routes.FILES) _close_storage(s) _dismiss(s) return }
   if id=="system" { _change_page(s,routes.SYSTEM) return }
   if id=="storage" { open_storage(s) return }
   if id=="dismiss-storage" { _close_storage(s) return }
   if id=="storage-refresh" { tasks.storage_input(key.EVENT_KEY_PRESSED,{"key":key.KEY_F5}) return }
   if int(s.get("page",0))==routes.SYSTEM {
      def k={"processes":key.KEY_F1,"performance":key.KEY_F2,"network":key.KEY_F4,"info":key.KEY_F10,"system-refresh":key.KEY_F5,"system-pause":key.KEY_F8}.get(id,0)
      if k!=0 { tasks.system_input(key.EVENT_KEY_PRESSED,{"key":k}) return }
      return
   }
   def side=int(s.get("active",0))
   def tab=panes.current(s,side)
   def row=finder.selected(tab)
   def p=s.get("preview")
   def file=_quick(p) ? to_str(p.get("file","")) : (row.len>0 && !row[3] && sel.mark_count(tab)==1 ? to_str(row[1]) : "")
   if id=="workspace-scene" {
      if finder.scene_file(file) { _keep_buffer(s,file,"scene") }
      else { s["editorRequest"]=true s["editorViewRequest"]="scene" }
      return
   }
   if id=="open-default" { if !desktop.open_default(file) { gui.toast("No desktop application handler available.",true) } return }
   if id=="keep" { _keep_buffer(s,file) return }
   if id=="edit" { if file!="" { _open_in_editor(s,file) } return }
   if id=="live" { _open_in_editor(s,file,true) return }
   if id=="reveal-preview" { _reveal_document(s,file) return }
   if id=="hex" { if file!="" { open_preview(s,file,false,true) } return }
   if id=="dismiss" { _dismiss(s) return }
   if id=="effects" { _toggle_effects(s) return }
   if id=="previous-asset" { _=_navigate_asset(s,-1) return }
   if id=="next-asset" { _=_navigate_asset(s,1) return }
   if id=="play-animation" { _=panel.animation_toggle(s) return }
   if id=="back" { _=finder.travel(tab,-1) return }
   if id=="forward" { _=finder.travel(tab,1) return }
   if id=="refresh" { _refresh_folder(s,tab) return }
   if id=="open-tab" { if s.get("sidebar",false) { _open(s,tab) } else { _new_selected_tab(s,tab,side) } return }
   if id=="reopen-tab" { if !s.get("sidebar",false) { panes.reopen_tab(s,side) } return }
   if id=="close-others" { if !s.get("sidebar",false) { panes.close_others(s,side) } return }
   if id=="duplicate-files" { _enqueue(s,tab,sel.selected_rows(tab),tab.get("dir"),false) return }
   if id=="invert-selection" { sel.invert(tab) return }
   if id=="copy-files" { _copy_selection(s,win,tab) return }
   if id=="cut-files" { _copy_selection(s,win,tab,true) return }
   if id=="paste-files" { _paste_selection(s,win,tab) return }
   if id=="copy-paths" { s["fileClipboard"]={} _copy_paths(win,tab) return }
   if id=="copy-location" { _copy_location(s,tab) return }
   if id=="pin-folder" { _pin_folder(s,tab) return }
   if id=="connect-server" { _connect_server(s,tab) return }
   if id=="network-folders" { _=finder.visit(tab,"network:///") return }
   if id=="import-bookmarks" { _import_pins(s,tab) return }
   if id=="new-file" { if !_in_trash(s,to_str(tab.get("dir"))) { _edit(tab,"file") } return }
   if id=="copy" || id=="move" { _transfer(s,id=="move") return }
   if id=="home" { _=finder.visit(tab,s.get("home")) return }
   if id=="sidebar" { s["showPlaces"]=!s.get("showPlaces",true) return }
   if id=="view-details" || id=="view-grid" || id=="view-compact" { _set_view(tab,id=="view-details" ? 0 : (id=="view-grid" ? 1 : 2)) return }
   if id=="trash" { if !_in_trash(s,to_str(tab.get("dir"))) { _=actions.submit(s,"trash",sel.selected_rows(tab)) } return }
   if id=="restore" { if _in_trash(s,to_str(tab.get("dir"))) { _=actions.submit(s,"restore",sel.selected_rows(tab)) } return }
   if id=="analyze" { open_storage(s,row.len>0 && row[3] ? to_str(row[1]) : "") return }
   ;; Delegate ordinary file actions to the established keyboard path. All
   ;; rename/transfer review, selection, and filesystem protections stay there.
   def keys={"open":key.KEY_ENTER,"quick":key.KEY_SPACE,"location":key.KEY_L,"filter":key.KEY_F,
      "parent":key.KEY_BACKSPACE,"new-tab":key.KEY_T,"close-tab":key.KEY_W,"split":key.KEY_F3,"peek":key.KEY_F4,
      "hidden":key.KEY_H,"select-all":key.KEY_A,"copy-paths":key.KEY_C,"mkdir":key.KEY_N,"rename":key.KEY_F2,
      "copy":key.KEY_F5,"move":key.KEY_F6,"terminal":key.KEY_F7,"properties":key.KEY_ENTER,"undo":key.KEY_Z,"redo":key.KEY_Y}
   def k=int(keys.get(id,0))
   if k==0 { return }
   def mods=id=="properties" ? key.MOD_ALT : (["location","filter","new-tab","close-tab","hidden","select-all","copy-paths","mkdir","undo","redo"].contains(id) ? key.MOD_CONTROL : 0)
   _=event(s,win,{"key":k,"mods":mods})
}

fn event(dict s, any win, dict data) bool {
   def k = int(data.get("key", 0))
   def mods = int(data.get("mods", data.get("mod", 0)))
   def ctrl = (mods & key.MOD_CONTROL) != 0
   def shift=(mods & key.MOD_SHIFT)!=0
   def alt=(mods & key.MOD_ALT)!=0
   if gui.drag_active("manager-files") {
      if k == key.KEY_ESCAPE { gui.cancel_drag() _clear_drag(s) }
      return true
   }
   ;; Popups and explicitly focused chrome controls own keyboard activation.
   ;; Otherwise Enter on a preview control could dismiss the preview, or
   ;; Space on a page tab could open a file from the underlying folder.
   if gui.any_popup_open() { return false }
   def focus=gui.focused_id()
   def activate=k==key.KEY_ENTER || k==key.KEY_SPACE
   def pane_control=(str.startswith(focus,"pane0::") || str.startswith(focus,"pane1::")) &&
   !str.startswith(focus,"pane0::row") && !str.startswith(focus,"pane1::row") &&
   !str.endswith(focus,"::draft") && !str.endswith(focus,"::filter")
   if activate && !ctrl && !alt && (pane_control || str.startswith(focus,"lateral::") || str.startswith(focus,"navigation::") || str.startswith(focus,"documents::") || str.startswith(focus,"quick::") ||
      str.startswith(focus,"fx_panel::") || str.startswith(focus,"previewPane::") ||
      (int(s.get("page",0))!=routes.FILES && focus.len>0)) { return false }
   if int(s.get("page",0))==routes.SYSTEM { return false }
   if storage_visible(s) {
      if k==key.KEY_ESCAPE || k==key.KEY_F9 { _close_storage(s) return true }
      return false
   }
   def side = int(s.get("active"))
   def tab = panes.current(s, side)
   if actions.reviewing(s) {
      if k == key.KEY_ESCAPE { actions.cancel_review(s) return true }
      if k == key.KEY_ENTER { actions.apply_review(s) return true }
      return false
   }
   if _quick(s.get("preview")) {
      def item = s.get("preview").get("result")
      if alt && !ctrl && k>=key.KEY_1 && k<=key.KEY_3 {
         def modes=panel.preview_modes(to_str(item.get("kind","")))
         def mode=k-key.KEY_1
         if mode<modes.len { item["mode"]=mode }
         return true
      }
      if s.get("embedded",false) && ctrl && k == key.KEY_ENTER {
         _open_in_editor(s,to_str(s.get("preview").get("file","")))
      }
      elif k==key.KEY_SPACE && !_effects_mode(s) && panel.animation_toggle(s) { }
      elif !_effects_mode(s) && !ctrl && shift && !alt && (k==key.KEY_LEFT || k==key.KEY_RIGHT) && panel.animation_step(s,k==key.KEY_LEFT ? -1 : 1) { }
      elif !ctrl && !shift && (k==key.KEY_LEFT || k==key.KEY_RIGHT) && (alt || focus=="") { _=_navigate_asset(s,k==key.KEY_LEFT ? -1 : 1) }
      elif k == key.KEY_SPACE || k == key.KEY_ESCAPE || k == key.KEY_ENTER { _dismiss(s) }
      elif _picture(item) && _effects_mode(s) {
         if k >= key.KEY_0 && k <= key.KEY_8 { s.get("preview")["original"] = false }
         effects.effect_key(k)
      }
      return true
   }
   if k==key.KEY_F9 && tab.get("editing","")=="" {
      def row=finder.selected(tab)
      open_storage(s,row.len>0 && row[3] && sel.mark_count(tab)==1 ? to_str(row[1]) : "")
      return true
   }
   def action = tab.get("editing", "")
   if gui.any_popup_open() { return false }
   if k == key.KEY_ESCAPE {
      if action=="" && (tab.get("filterOpen",false) || tab.get("query","")!="") {
         tab["filterOpen"]=false
         tab["query"]=""
         tab["dirty"]=true
         tab["focus"]=""
         gui.clear_focus()
         return true
      }
      if action == "" { sel.clear_marks(tab) }
      tab["editing"] = ""
      tab["message"] = ""
      gui.clear_focus()
   } elif ctrl && k == key.KEY_L { _edit(tab, "location") }
   elif k == key.KEY_TAB && action == "location" {
      tab["draft"] = panes.complete(tab, tab.get("draft"))
      tab["focus"] = "draft"
   } elif action != "" {
      if k != key.KEY_ENTER { return false }
      _apply(s, tab)
   } elif gui.editing_text() && !((ctrl && k==key.KEY_L) || (ctrl && k==key.KEY_F)) && k!=key.KEY_ENTER { return false }
   elif alt && !ctrl && k==key.KEY_LEFT { _=finder.travel(tab,-1) }
   elif alt && !ctrl && k==key.KEY_RIGHT { _=finder.travel(tab,1) }
   elif alt && !ctrl && k==key.KEY_UP { _=finder.visit(tab,"..") }
   elif alt && !ctrl && k==key.KEY_HOME { _=finder.visit(tab,s.get("home")) }
   elif ctrl && (k==key.KEY_TAB || k==key.KEY_PAGE_UP || k==key.KEY_PAGE_DOWN) {
      if s.get("sidebar",false) { return false }
      def p = s.get("panes")[side]
      def delta = shift || k==key.KEY_PAGE_UP ? -1 : 1
      p["index"] = (int(p.get("index")) + delta + p.get("tabs").len) % p.get("tabs").len
      gui.clear_focus()
   } elif ctrl && k==key.KEY_T {
      if s.get("sidebar",false) { return false }
      if shift { panes.reopen_tab(s,side) } else { panes.open_tab(s,side) }
      gui.clear_focus()
   }
   elif ctrl && k == key.KEY_W {
      if s.get("sidebar",false) { return false }
      panes.close_tab(s, side) gui.clear_focus()
   }
   elif ctrl && k == key.KEY_F { tab["filterOpen"]=true tab["focus"] = "filter" }
   elif ctrl && k==key.KEY_D { _pin_folder(s,tab) }
   elif (ctrl || alt) && k==key.KEY_1 { _set_view(tab,1) }
   elif (ctrl || alt) && k==key.KEY_2 { _set_view(tab,0) }
   elif (ctrl || alt) && k==key.KEY_3 { _set_view(tab,2) }
   elif ctrl && k==key.KEY_B { s["showPlaces"]=!s.get("showPlaces",true) }
   elif k==key.KEY_F1 { center.open(s,"bindings") }
   elif (ctrl && k==key.KEY_R && !_in_trash(s,to_str(tab.get("dir")))) || (k==key.KEY_F5 && !s.get("dual",false)) { _refresh_folder(s,tab) }
   elif ctrl && k == key.KEY_H { tab["hidden"] = !tab.get("hidden") tab["dirty"] = true }
   elif ctrl && k == key.KEY_N && !_in_trash(s,to_str(tab.get("dir"))) { _edit(tab, "folder") }
   elif k == key.KEY_F3 {
      if s.get("sidebar",false) { return false }
      panes.split_view(s) gui.clear_focus()
   }
   elif k == key.KEY_F4 {
      if s.get("dual") { panes.split_view(s) s["peek"] = true }
      else { s["peek"] = !s.get("peek", false) }
      gui.clear_focus()
   }
   elif k == key.KEY_TAB && s.get("dual") { s["active"] = 1 - side gui.clear_focus() }
   elif str.endswith(gui.focused_id(), "::filter") {
      if k != key.KEY_ENTER { return false }
      gui.clear_focus()
      sel.choose(tab, 0)
   } elif ctrl && k==key.KEY_I { sel.invert(tab) }
   elif ctrl && k == key.KEY_A && (mods & key.MOD_SHIFT) == 0 { sel.all_rows(tab) }
   elif ctrl && k==key.KEY_C {
      if shift { s["fileClipboard"]={} _copy_paths(win,tab) } else { _copy_selection(s,win,tab) }
   }
   elif ctrl && k==key.KEY_X && ops.supported() && !_in_trash(s,to_str(tab.get("dir"))) { _copy_selection(s,win,tab,true) }
   elif ctrl && k==key.KEY_V && ops.supported() { _paste_selection(s,win,tab) }
   elif ops.supported() && ctrl && (mods & key.MOD_SHIFT) != 0 && k == key.KEY_A { _archive(s, tab, false) }
   elif ops.supported() && ctrl && (mods & key.MOD_SHIFT) != 0 && k == key.KEY_E { _archive(s, tab, true) }
   elif k == key.KEY_F5 || k == key.KEY_F6 { _transfer(s, k == key.KEY_F6) }
   elif k == key.KEY_F2 && !_in_trash(s,to_str(tab.get("dir"))) { _rename(s, tab) }
   elif ops.supported() && k == key.KEY_F7 { _terminal(tab, tab.get("dir")) }
   elif ops.supported() && ctrl && (k == key.KEY_Z || k == key.KEY_Y) {
      actions.history(s, k == key.KEY_Y || (mods & key.MOD_SHIFT) != 0)
   }
   elif ops.supported() && k == key.KEY_DELETE && !_in_trash(s,to_str(tab.get("dir"))) {
      _ = actions.submit(s, "trash", sel.selected_rows(tab))
   }
   elif ops.supported() && ctrl && k == key.KEY_R && _in_trash(s,to_str(tab.get("dir"))) {
      _ = actions.submit(s, "restore", sel.selected_rows(tab))
   }
   elif k == key.KEY_BACKSPACE { _ = finder.visit(tab, "..") }
   elif k == key.KEY_ENTER && (mods & key.MOD_ALT) != 0 && ops.supported() { _properties(s, tab) }
   elif ctrl && k==key.KEY_ENTER {
      def row=finder.selected(tab)
      if row.len>0 && sel.mark_count(tab)==1 {
         if row[3] {
            if s.get("sidebar",false) { _open(s,tab) } else { _new_selected_tab(s,tab,side) }
         }
         elif s.get("embedded",false) { _open_in_editor(s,row[1]) }
      }
   }
   elif k == key.KEY_ENTER { _open(s, tab) }
   elif k == key.KEY_SPACE {
      def row = finder.selected(tab)
      if row.len > 0 && !row[3] { _open(s, tab, true) }
      else { return false }
   }
   else { return sel.navigate(tab, k, (mods & key.MOD_SHIFT) != 0) }
   true
}

fn _tool(str id, str icon, str tip, bool active=false) bool {
   def edge = 28.0 * gui.scale()
   def hit = gui.icon_button(id, icons.icon_sprite(icon), "", edge, edge, active, nil, tip)
   gui.tooltip(tip)
   hit
}

mut list _pane_rect_scratch=[0.0,0.0,0.0,0.0]
mut dict _chrome_style_idle_cache={}
mut dict _chrome_style_active_cache={}
mut int _chrome_style_idle_k0=0,_chrome_style_idle_k1=0,_chrome_style_idle_k2=0,_chrome_style_idle_k3=0,_chrome_style_idle_k4=0
mut int _chrome_style_active_k0=0,_chrome_style_active_k1=0,_chrome_style_active_k2=0,_chrome_style_active_k3=0,_chrome_style_active_k4=0

fn _chrome_style(bool active=false) dict {
   def idle=gui.theme_color(active ? "surface_active" : "window")
   def hover=gui.theme_color("surface_hover")
   def press=gui.theme_color("surface_active")
   def txt=gui.theme_color(active ? "text" : "text_dim")
   def dis=gui.theme_color("text_faint")
   if active {
      if _chrome_style_active_cache.len>0 && _chrome_style_active_k0==idle && _chrome_style_active_k1==hover && _chrome_style_active_k2==press && _chrome_style_active_k3==txt && _chrome_style_active_k4==dis {
         return _chrome_style_active_cache
      }
      _chrome_style_active_k0=idle _chrome_style_active_k1=hover _chrome_style_active_k2=press _chrome_style_active_k3=txt _chrome_style_active_k4=dis
      _chrome_style_active_cache={"active":{"background":idle,"border":idle,"text":txt},
         "disabled":{"background":idle,"border":idle,"text":dis},
         "hovered":{"background":hover,"border":hover},"pressed":{"background":press,"border":press}}
      return _chrome_style_active_cache
   }
   if _chrome_style_idle_cache.len>0 && _chrome_style_idle_k0==idle && _chrome_style_idle_k1==hover && _chrome_style_idle_k2==press && _chrome_style_idle_k3==txt && _chrome_style_idle_k4==dis {
      return _chrome_style_idle_cache
   }
   _chrome_style_idle_k0=idle _chrome_style_idle_k1=hover _chrome_style_idle_k2=press _chrome_style_idle_k3=txt _chrome_style_idle_k4=dis
   _chrome_style_idle_cache={"active":{"background":idle,"border":idle,"text":txt},
      "disabled":{"background":idle,"border":idle,"text":dis},
      "hovered":{"background":hover,"border":hover},"pressed":{"background":press,"border":press}}
   _chrome_style_idle_cache
}

fn _chrome_tool(str id,str icon,str fallback,str tip,bool active=false,bool enabled=true) bool {
   def z=gui.scale()
   def sprite=icons.icon_sprite(icon)
   gui.begin_disabled(!enabled)
   def hit=gui.icon_button(id,sprite,"",24.0*z,24.0*z,active,_chrome_style(active),tip)
   gui.end_disabled()
   ;; Keep the actual button discoverable while the icon atlas warms, and
   ;; on software targets where it cannot publish a native texture.
   if !is_dict(sprite) || int(sprite.get("tex",-1))<0 {
      def r=gui.last_item_rect()
      if gui._rect_intersects(r,gui._current_clip()) {
         gui._draw_centered_text(fallback,float(r[0]),float(r[1]),float(r[2]),float(r[3]),
            gui.theme_color_u32(enabled ? "text" : "text_faint"))
      }
   }
   gui.tooltip(tip)
   enabled && hit
}

mut list _hdr_row5=[0.0,0.0,0.0,0.0,0.0]
mut list _hdr_row4=[0.0,0.0,0.0,0.0]

fn _overflow(str id,str popup,str tip,str label="",f64 width=0.0) {
   def z=gui.scale()
   def sprite=icons.icon_sprite("more")
   def hit=gui.icon_button(id,sprite,label,width>0.0 ? width : 24.0*z,24.0*z,false,_chrome_style(),tip)
   def r=gui.last_item_rect()
   if label=="" && (!is_dict(sprite) || int(sprite.get("tex",-1))<0) && gui._rect_intersects(r,gui._current_clip()) {
      def dot=max(1.0,2.0*z)
      def cx=float(r[0])+float(r[2])*0.5
      def cy=float(r[1])+float(r[3])*0.5
      mut int i = 0
      while i < 3 {
         gui.paint_rect(cx-5.0*z+float(i)*4.0*z,cy-dot*0.5,dot,dot,gui.theme_color("text"))
         i += 1
      }
   }
   if hit { gui.open_popup(popup,max(0.0,float(r[0])+float(r[2])-238.0*z),float(r[1])+float(r[3]),true) }
   gui.tooltip(tip)
}

fn _navigation_h(dict s,f64 width) f64 {
   def f64 z=gui.scale()
   max(36.0*z,24.0*z+2.0*float(gui._pad()))
}

fn _bar_h(dict s,f64 width) f64 {
   _quick(s.get("preview",{})) || actions.reviewing(s) ? _navigation_h(s,width) : 0.0
}

fn _row_hit(dict s,dict tab,int side,str file,bool directory,str source="file",int index=-1) {
   ;; Pointer events arrive before the following draw. Publish only the
   ;; actually submitted, clipped physical row, including its tab identity.
   def r=gui.last_item_rect()
   def clip=gui._current_clip()
   if r.len<4 || clip.len<4 { return }
   def x=max(float(r[0]),float(clip[0])),y=max(float(r[1]),float(clip[1]))
   def right=min(float(r[0])+float(r[2]),float(clip[0])+float(clip[2]))
   def bottom=min(float(r[1])+float(r[3]),float(clip[1])+float(clip[3]))
   if right<=x || bottom<=y { return }
   s["rowHits"]=s.get("rowHits",[]).append({"side":side,"bounds":[x,y,right-x,bottom-y],
         "path":file,"directory":directory,"serial":int(tab.get("serial",0)),"slot":int(s.get("panes")[side].get("index",0)),"folder":tab.get("dir"),"source":source,"index":index})
}

fn _feedback(dict s, dict drag) {
   def n = drag.get("rows",[]).len
   ;; An active GUI badge without a valid application payload cannot drop.
   if n<=0 { gui.cancel_drag() _clear_drag(s) return }
   def op = drag.get("trash", false) ? "Move to Trash" : s.get("alt") ? "Link" : (s.get("shift") ? "Move" : "Copy")
   gui.drag_feedback(op + "  " + to_str(n) + (n == 1 ? " item" : " items"))
}

fn _source(dict s, dict tab, int index, bool selected) {
   if s.get("nativeDrag",false) || !gui.mouse_down() || gui.drag_active() || !ops.supported() { return }
   ;; The widget hit owns the gesture, not whichever row is now hovered.
   if gui.active_id()!=gui.last_item_id() || gui.active_id()=="" { return }
   _=gui.drag_source("manager-files", "selection")
   if !gui.drag_active("manager-files") { return }
   ;; A first drag may begin on an unselected file. Retain all previously
   ;; selected rows when dragging a selected item; otherwise select the
   ;; pressed item (respecting the normal selection modifiers).
   if !selected { sel.choose(tab,index,s.get("ctrl",false),s.get("shift",false)) }
   def selected_rows=sel.selected_rows(tab)
   mut list rows=[]
   for row in selected_rows {
      if row.len<4 || to_str(row.get(1,""))=="" { gui.cancel_drag() _clear_drag(s) return }
      ;; Own an independent row, not a mutable folder/filter result. Spring
      ;; navigation may retire the source listing while the drag is held.
      rows=rows.append([to_str(row[0]),to_str(row[1]),to_str(row[2]),bool(row[3]),bool(row.get(4,false))])
   }
   if rows.len==0 { gui.cancel_drag() _clear_drag(s) return }
   def drag=_drag_slot(s)
   _=dict_clear(drag)
   drag["rows"]=rows
   drag["target"]=""
   drag["hover"]=false
   drag["trash"]=false
   ;; Keep the same state slot throughout the gesture. A native optimized
   ;; temporary dictionary is not a suitable cross-frame payload owner.
   tab["lastPath"]=""
   _feedback(s,drag)
   if common.env_truthy("NY_FILES_DRAG_TRACE") { print("[files:drag] source rows="+to_str(rows.len)+" local="+to_str(drag.get("rows",[]).len)+" stored="+to_str(s.get("drag",{}).get("rows",[]).len)) }
}

fn _drop(dict s, dict tab, str dir, any bounds=nil, int slot=-1, int side=-1, bool spring=true) {
   def drag = borrow(s.get("drag",{}))
   if drag.get("rows",[]).len==0 || drag.get("hover") || is_nil(gui.drop_target("manager-files", bounds, true)) { return }
   drag["hover"] = true
   if !gui.mouse_down() {
      _enqueue(s, tab, drag.get("rows"), dir, s.get("shift") && !s.get("alt"), s.get("alt"))
      return
   }
   if !spring { drag["target"] = "" return }
   def target = to_str(side) + "/" + to_str(slot) + dir
   if target != drag.get("target") {
      drag["target"] = target
      drag["deadline"] = ticks() + 650000000
   } elif ticks() >= int(drag.get("deadline")) {
      if slot >= 0 {
         s.get("panes")[side]["index"] = slot
         s["active"] = side
      } elif tab.get("dir") != dir && tab.get("pending", {}).len == 0 {
         _ = finder.visit(tab, dir)
      }
      drag["deadline"] = ticks() + 650000000
   }
}

fn _sidebar_browsing(dict s) bool {
   int(s.get("page",routes.FILES))==routes.FILES && !storage_visible(s)
}

fn _sidebar_browse(dict s) bool {
   if _sidebar_browsing(s) { return true }
   if !commands_ready(s) { return false }
   _change_page(s,routes.FILES)
   _close_storage(s)
   _dismiss(s)
   true
}

fn _folder_context(dict s,dict tab,str id,str dir) {
   if !gui.begin_context_menu(id) { return }
   def ready=commands_ready(s) && fs.is_dir(dir)
   def side=int(s.get("active",0))
   if _action_item("openFolder","Open folder","folder","",false,ready) && _sidebar_browse(s) { _=finder.visit(tab,dir) }
   if !s.get("sidebar",false) && _action_item("newtab","Open in new tab","add","Ctrl+Enter",false,ready) && _sidebar_browse(s) { panes.open_tab(s,side,dir) }
   if _action_item("copyLocation","Copy folder path","copy","",false,ready) { s["fileClipboard"]={} window.set_clipboard(s.get("win"),dir) }
   if _action_item("pinFolder",_has(s.get("pins",[]),dir) ? "Remove bookmark" : "Bookmark folder",_has(s.get("pins",[]),dir) ? "pin_off" : "pin","",false,ready) { _toggle_pin(s,tab,dir) }
   if ops.supported() && _action_item("terminalHere","Open terminal here","terminal","F7",false,ready) { _terminal(tab,dir) }
   if ops.supported() && _action_item("analyzeFolder","Analyze disk usage","gauge","F9",false,ready) { open_storage(s,dir) }
   gui.end_menu()
}

fn _place(dict s, dict tab, str id, str title, str dir, str icon, bool details=false) {
   if gui.selectable(id, title, _sidebar_browsing(s) && tab.get("dir") == dir, 0.0, (details ? 42.0 : 22.0) * gui.scale(), details ? path.dirname(dir) : "", icons.icon_sprite(icon), true) && _sidebar_browse(s) {
      _ = finder.visit(tab, dir)
      if id=="project" { tree.reset(s.get("tree"),dir) }
   }
   if _sidebar_browsing(s) {
      _row_hit(s,tab,int(s.get("active")),dir,true,"place")
      if gui.drag_active("manager-files") { _drop(s, tab, dir) }
   }
   _folder_context(s,tab,"placeContext"+id,dir)
   gui.tooltip(dir)
}

fn _drives(dict s, dict tab) {
   #linux {
      def open=gui.collapsing_header("drives","Drives",false)
      s["drivesOpen"]=open
      if !open { return }
      for drive in tasks.storage_mounts() {
         def dir = drive[0]
         def total = float(drive[2])
         def available = float(drive[3])
         _place(s, tab, "drive" + dir, path.basename(dir), dir, "database")
         if total > 0.0 && available >= 0.0 {
            def fraction = 1.0 - available / total
            if available >= 1073741824.0 {
               gui.progress_bar("usage" + dir, fraction, to_str(int(available / 1073741824.0)) + " GiB free")
            } else {
               gui.progress_bar("usage" + dir, fraction, to_str(int(available / 1048576.0)) + " MiB free")
            }
         }
      }
   } #endif
}

fn _places(dict s,f64 h) {
   ;; Both section bodies run inside the same lateral window, so their
   ;; accessibility, hit testing and visual chrome share one owner.
   def tab = panes.current(s, int(s.get("active")))
   def dir = tab.get("dir")
   if s.get("placeDir", "") != dir {
      s["placeDir"] = dir
      s["path"] = panes.crumbs(dir)
   }
   def trail = s.get("path")
   gui.begin_scroll_area("bookmarks",0.0,max(1.0,h))
   def open=gui.collapsing_header("places","Places",true)
   s["placesOpen"]=open
   if open {
      _place(s, tab, "home", "Home", s.get("home"), "home")
      def root=docbar.project_root(s)
      if root!="" { _place(s,tab,"project","Project",root,"view_files") }
      if root!=s.get("cwd") && s.get("cwd")!=s.get("home") { _place(s, tab, "cwd", "Workspace", s.get("cwd"), "nytrix") }
      _place(s, tab, "root", "File system", trail[0][1], "database")
      if ops.supported() {
         def bin = s.get("trash")
         if gui.selectable("trash", "Trash", _sidebar_browsing(s) && dir == bin, 0.0, 22.0 * gui.scale(), "", icons.icon_sprite("trash"), true) && _sidebar_browse(s) {
            if changes.ensure_trash() { _refresh_trash(s) _ = finder.visit(tab, bin) }
            else { tab["message"] = "Cannot open the desktop Trash." }
         }
         if _sidebar_browsing(s) && gui.drag_active("manager-files") && !is_nil(gui.drop_target("manager-files", nil, true)) {
            def drag = s.get("drag")
            drag["hover"] = true
            drag["trash"] = true
            drag["target"] = ""
            if !gui.mouse_down() { _ = actions.submit(s, "trash", drag.get("rows")) }
         }
      }
      #linux {
         def mounted=loc.mounted_root()
         if mounted!="" { _place(s,tab,"networkMounts","Network shares",mounted,"network") }
         if gui.selectable("connectServer","Connect server…",false,0.0,22.0*gui.scale(),"",icons.icon_sprite("network"),true) { _connect_server(s,tab) }
         gui.tooltip("Open SMB, SFTP, FTP or WebDAV folder URI")
      } #endif
   }
   if s.get("pins",[]).len>0 {
      def show=gui.collapsing_header("pinnedFolders","Bookmarks",true)
      s["pinsOpen"]=show
      if show {
         for pin in s.get("pins",[]) {
            def leaf=path.basename(pin)
            _place(s,tab,"pin"+pin,leaf!="" ? leaf : pin,pin,"tag",bool(s.get("bookmarkDetails",false)))
         }
      }
   }
   _drives(s, tab)
   gui.end_scroll_area()
}

fn _folders(dict s,f64 reserve) {
   def scale = gui.scale()
   def tab = panes.current(s, int(s.get("active")))
   def t = s.get("tree")
   if !_group_folders_header(s) { return }
   tree.follow(t,to_str(tab.get("dir")))
   def nodes = tree.rows(t, tab.get("hidden"))
   def line = float(int(22.0 * scale + 0.5))
   def step = line + float(int(gui.layout_gap() + 0.5))
   gui.set_scroll_area_content_hint("branches", step * float(nodes.len))
   def room=gui.remaining_h(reserve)
   if room<line { return }
   def reveal=to_str(t.get("reveal",""))
   if reveal!="" {
      for index in range(nodes.len) {
         if nodes.get(index,[]).get(0,"")==reveal {
            gui.scroll_area_ensure_visible("branches",float(index)*step,float(index+1)*step,room)
            t["reveal"]=""
            break
         }
      }
   }
   gui.begin_scroll_area("branches",0.0,room)
   def span = panes.visible_range(nodes.len, 1, step, gui.scroll_area_scroll_y(), gui.scroll_area_visible_h())
   mut int i = int(span.get(0,0))
   def int stop = min(nodes.len,int(span.get(1,0)))
   if i > 0 { gui.spacer_px(float(i) * step) }
   while i < stop {
      def list node = nodes.get(i,[])
      def str folder = to_str(node.get(0,""))
      def str label = to_str(node.get(1,folder))
      def bool expanded = bool(node.get(3,false))
      def indent = float(min(5,int(node.get(2,0)))) * 10.0 * scale
      if indent > 0.0 { gui.indent(indent) }
      gui.layout_row([20.0*scale,0.0],2.0*scale)
      def arrow = icons.icon_sprite(expanded ? "collapse" : "chevron")
      if gui.icon_button("expand" + folder, arrow, "", 20.0 * scale, line,false,_chrome_style(),expanded ? "Collapse folder "+label : "Expand folder "+label) { tree.toggle(t, folder) }
      gui.tooltip(expanded ? "Collapse folder" : "Expand folder")
      if gui.selectable("branch" + folder, label, _sidebar_browsing(s) && folder == tab.get("dir"),
         0.0, line, "", icons.icon_sprite("folder"), true) && _sidebar_browse(s) {
         _ = finder.visit(tab, folder)
      }
      if _sidebar_browsing(s) {
         _row_hit(s,tab,int(s.get("active")),folder,true,"tree")
         if gui.drag_active("manager-files") { _drop(s, tab, folder) }
      }
      _folder_context(s,tab,"treeContext"+folder,folder)
      gui.tooltip(folder)
      if indent > 0.0 { gui.unindent() }
      i += 1
   }
   if i < nodes.len { gui.spacer_px(float(nodes.len - i) * step) }
   gui.end_scroll_area()
}

fn _group_folders_header(dict s) bool {
   def open=gui.collapsing_header("folderTree","Folders",true)
   s["folderTreeOpen"]=open
   open
}

fn _tabs(dict s, int side) {
   def p = s.get("panes")[side]
   def tabs = p.get("tabs")
   def scale = gui.scale()
   def gap=3.0*scale
   def edge=24.0*scale
   def has_close=tabs.len>1
   def room=max(1.0,gui.remaining_w()-(has_close ? 2.0 : 1.0)*(edge+gap))
   def overflow=float(tabs.len)*96.0*scale>room && tabs.len>1
   def w=max(1.0,room-(overflow ? edge+gap : 0.0))
   def slots=max(1,min(tabs.len,int(w/(96.0*scale))))
   def index = int(p.get("index"))
   def start = max(0, min(tabs.len - slots, index - slots / 2))
   mut names = []
   mut i = start
   while i < tabs.len && names.len < slots {
      def dir=tabs[i].get("dir")
      def name=path.basename(dir)
      names = names.append(name.len>0 ? name : dir)
      i += 1
   }
   ;; A lone folder is a compact tab, not a centered full-width banner.
   def strip_w=min(w,max(96.0*scale,float(names.len)*132.0*scale))
   mut cells=[strip_w,edge]
   if has_close { cells=cells.append(edge) }
   if overflow { cells=cells.append(edge) }
   gui.layout_row(cells,gap)
   def next = start + gui.tab_strip("folders", names, index - start, strip_w, 24.0 * scale)
   if next != index {
      p["index"] = next
      def int next_start=max(0,min(tabs.len-slots,next-slots/2))
      if next_start!=start { _=gui.request_focus("pane"+to_str(side)+"::folders#tab"+to_str(next-next_start)) }
   }
   if gui.drag_active("manager-files") {
      def bar = gui.last_item_rect()
      mut j = 0
      while j < names.len {
         def slot = gui.tab_strip_slot(bar[0], bar[2], names.len, j)
         def dest = tabs[start + j]
         _drop(s, dest, dest.get("dir"), [slot[0], bar[1], slot[1], bar[3]], start + j, side)
         j += 1
      }
   }
   def tabbar=gui.last_item_rect()
   if gui.begin_context_menu("folderTabs") {
      if gui._mouse_pressed1 {
         for j in range(names.len) {
            def slot=gui.tab_strip_slot(tabbar[0],tabbar[2],names.len,j)
            if gui._mouse_press1_x>=slot[0] && gui._mouse_press1_x<slot[0]+slot[1] { p["index"]=start+j }
         }
      }
      s["active"]=side
      _tab_items(s,side,commands_ready(s))
      gui.end_menu()
   }
   if _chrome_tool("add","add","+","New tab   Ctrl+T") { panes.open_tab(s,side) }
   if has_close {
      if _chrome_tool("close","close","x","Close tab   Ctrl+W") { panes.close_tab(s,side) }
   }
   if overflow {
      _overflow("allTabs","tabOptions","All folder tabs")
      if gui.begin_popup("tabOptions",min(238.0*scale,gui.remaining_w())) {
         ;; A narrow pane still exposes every folder tab by name and path.
         def all=p.get("tabs")
         def line=24.0*scale
         gui.begin_scroll_area("tabList",0.0,min(240.0*scale,float(all.len)*(line+gui.layout_gap())+8.0*scale))
         for j in range(all.len) {
            def dir=all[j].get("dir")
            def leaf=path.basename(dir)
            if gui.selectable("tab"+to_str(j),leaf.len>0 ? leaf+" · "+path.dirname(dir) : dir,j==p.get("index"),0.0,line,"",icons.icon_sprite("folder")) {
               p["index"]=j
               gui.close_all_popups()
               gui.clear_focus()
            }
            gui.tooltip(dir)
         }
         gui.end_scroll_area()
         gui.end_popup()
      }
   }
}

fn _input(dict tab, str id, str value, str hint, f64 w) str {
   def out = gui.input_text(id, "", value, hint, w)
   if tab.get("focus", "") == id {
      gui.request_focus(gui.last_item_id())
      tab["focus"] = ""
   }
   out
}

fn _has(list values, str name) bool {
   for item in values { if item == name { return true } }
   false
}

fn _location_items(dict s,dict tab) {
   def dir=tab.get("dir")
   if gui.menu_item("home","Home","",dir==s.get("home"),true,nil,icons.icon_sprite("home")) {
      _=finder.visit(tab,s.get("home"))
   }
   if gui.menu_item("workspace","Workspace","",dir==s.get("cwd"),true,nil,icons.icon_sprite("folder")) {
      _=finder.visit(tab,s.get("cwd"))
   }
   def root=docbar.project_root(s)
   if root!="" && gui.menu_item("project","Project files","",dir==root,true,nil,icons.icon_sprite("view_files")) {
      _=finder.visit(tab,root)
      tree.reset(s.get("tree"),root)
   }
   def file=to_str(docbar.active(s).get("path",""))
   if file!="" && gui.menu_item("revealBuffer","Reveal current document","",false,fs.is_file(file),nil,icons.icon_sprite("file")) {
      _reveal_document(s,file)
   }
   def trail=panes.crumbs(dir)
   if trail.len>0 && gui.menu_item("root","File system","",dir==trail[0][1],true,nil,icons.icon_sprite("database")) {
      _=finder.visit(tab,trail[0][1])
   }
   if ops.supported() && gui.menu_item("trash","Trash","",_in_trash(s,to_str(dir)),true,nil,icons.icon_sprite("trash")) {
      if changes.ensure_trash() { _refresh_trash(s) _=finder.visit(tab,s.get("trash")) }
      else { tab["message"]="Cannot open the desktop Trash." }
   }
   if ops.supported() && gui.begin_menu("volumeTrash","Volume Trash",true,nil,"trash") {
      ;; Read-only enumeration is performed only while this submenu is open.
      if !s.get("volumeTrashOpen",false) { _refresh_trash(s) }
      s["volumeTrashOpen"]=true
      mut int count=0
      for bin in s.get("trashFolders",[]) {
         if bin==s.get("trash","") { continue }
         if gui.menu_item("volumeTrash"+to_str(count),bin,"",dir==bin,true,nil,icons.icon_sprite("trash")) { _=finder.visit(tab,bin) }
         count+=1
      }
      if count==0 { _=gui.menu_item("noVolumeTrash","No other Trash folders","",false,false) }
      gui.end_menu()
   } else { s["volumeTrashOpen"]=false }
   for i in range(s.get("pins",[]).len) {
      def folder=s.get("pins")[i]
      if gui.menu_item("pin"+to_str(i),path.basename(folder),"",dir==folder,true,nil,icons.icon_sprite("pin")) {
         _=finder.visit(tab,folder)
      }
      gui.tooltip(folder)
   }
   #linux {
      if _action_item("connectServer","Connect to server…","server","",false,loc.supported()) { _connect_server(s,tab) }
      if _action_item("networkMounts","Mounted network folders","network","",false,loc.mounted_root()!="") { _=finder.visit(tab,"network:///") }
      if gui.begin_menu("drives","Drives",true,nil,"database") {
         def mounts=tasks.storage_mounts()
         for i in range(mounts.len) {
            def mount=mounts[i]
            def folder=mount[0]
            if _action_item("drive"+to_str(i),to_str(folder),"database","",folder==dir) { _=finder.visit(tab,folder) }
         }
         gui.end_menu()
      }
   } #endif
}

fn _view_settings(dict s,dict tab) {
   def view=int(tab.get("view",0))
   for item in [["mode1","Icons / thumbnails","Alt+1",1,"layout_grid"],["mode0","Detailed list","Alt+2",0,"layout_columns"],["mode2","Compact list","Alt+3",2,"layout_list"]] {
      if _action_item(to_str(item[0]),to_str(item[1]),to_str(item[4]),to_str(item[2]),view==item[3]) { _set_view(tab,int(item[3])) }
   }
   gui.menu_separator()
   if gui.begin_menu("contentSize","Icon and row size",true,nil,"zoom_in") {
      for size in range(5) {
         if _action_item("size"+to_str(size),to_str(["Small","Medium","Normal","Large","Extra large"][size]),"zoom_in","",int(tab.get("iconZoom",2))==size) {
            tab["iconZoom"]=size tab["reveal"]=true
         }
      }
      gui.end_menu()
   }
   if _action_item("thumbnails","Asset thumbnails","image","",tab.get("thumbnails",true)) { tab["thumbnails"]=!tab.get("thumbnails",true) }
   if _action_item("show_hidden","Show hidden files","show_hidden","Ctrl+H",tab.get("hidden",false)) { tab["hidden"]=!tab.get("hidden",false) tab["dirty"]=true }
   if _action_item("descending","Name descending","sort_desc","",tab.get("descending",false)) { tab["descending"]=!tab.get("descending",false) tab["dirty"]=true }
   if gui.begin_menu("bookmarkStyle","Bookmarks",true,nil,"pin") {
      if _action_item("bookmarkNames","Compact names","layout_list","",!s.get("bookmarkDetails",false)) { s["bookmarkDetails"]=false }
      if _action_item("bookmarkPaths","Names and parent paths","folder","",s.get("bookmarkDetails",false)) { s["bookmarkDetails"]=true }
      if _action_item("importBookmarks","Import GTK bookmarks","extract") { _import_pins(s,tab) }
      gui.end_menu()
   }
   if _action_item("singleClick","Single-click to open","file","",s.get("singleClick",false)) { s["singleClick"]=!s.get("singleClick",false) }
   if _action_item("sidebar",s.get("sidebar",false) ? "Folder tree" : "Places and folders","tree","Ctrl+B",s.get("showPlaces",true)) { s["showPlaces"]=!s.get("showPlaces",true) }
   def dual=bool(s.get("dual",false))
   if !s.get("sidebar",false) && _action_item("split","Split folders","split_view","F3",dual) { panes.split_view(s) }
   if !s.get("sidebar",false) && dual && _action_item("otherPane","Switch active pane","layout_columns","Tab") { s["active"]=1-int(s.get("active",0)) gui.clear_focus() }
   if _action_item("previewPane",s.get("sidebar",false) ? "Selection preview" : "Preview pane","preview","F4",s.get("peek",false),s.get("deferred",false)) {
      if dual { panes.split_view(s) s["peek"]=true } else { s["peek"]=!s.get("peek",false) }
   }
}

fn _action_item(str id,str title,str glyph,str shortcut="",bool checked=false,bool enabled=true) bool {
   gui.menu_item(id,title,shortcut,checked,enabled,nil,icons.icon_sprite(glyph))
}

fn _operation_history(dict s,bool ready) {
   if !ops.supported() { return }
   if _action_item("undo","Undo file operation","undo","Ctrl+Z",false,ready && s.get("undo",[]).len>0) { actions.history(s,false) }
   if _action_item("redo","Redo file operation","redo","Ctrl+Y",false,ready && s.get("redo",[]).len>0) { actions.history(s,true) }
}

fn _tab_items(dict s,int side,bool ready) {
   def pane=s.get("panes")[side]
   def multiple=pane.get("tabs",[]).len>1
   if _action_item("newTab","New folder tab","add","Ctrl+T",false,ready) { panes.open_tab(s,side) }
   if _action_item("closeTab","Close tab","close","Ctrl+W",false,ready && multiple) { panes.close_tab(s,side) }
   if _action_item("closeOtherTabs","Close other tabs","layout_columns","",false,ready && multiple) { panes.close_others(s,side) }
   if _action_item("reopenTab","Reopen closed tab","history","Ctrl+Shift+T",false,ready && pane.get("closedTab","")!="") { panes.reopen_tab(s,side) }
}

fn _folder_menu(dict s,dict tab,int side,list trail) {
   def dir=to_str(tab.get("dir"))
   def row=finder.selected(tab)
   def marked=sel.mark_count(tab)
   def single=marked==1 && row.len>0
   def trash=_in_trash(s,dir)
   def ready=commands_ready(s)
   if !s.get("sidebar",false) && _action_item("duplicateTab","New folder tab","add","Ctrl+T",false,ready) { panes.open_tab(s,side) }
   if !trash && _action_item("folder","New folder","folder_add","Ctrl+Shift+N",false,ready) { _edit(tab,"folder") }
   #linux { if !trash && _action_item("newFile","New empty file","new","",false,ready) { _edit(tab,"file") } } #endif
   if ops.supported() && _action_item("pasteFiles","Paste into folder","paste","Ctrl+V",false,ready && !trash) { _paste_selection(s,s.get("win"),tab) }
   if s.get("embedded",false) && single && !row[3] && _action_item("openEditor","Open in editor","code_edit","Ctrl+Enter",false,ready && _editor_candidate(row[1])) { _open_in_editor(s,row[1]) }
   if marked>0 && row.len>0 && gui.begin_menu("selection","Selected items ("+to_str(marked)+")",ready,nil,"checklist") {
      _selection_items(s,tab,row,side)
      gui.end_menu()
   }
   gui.menu_separator()
   if gui.begin_menu("locations","Go to location",ready,nil,"folder") { _location_items(s,tab) gui.end_menu() }
   if _action_item("reload","Reload folder","refresh","Ctrl+R",false,ready) { _refresh_folder(s,tab) }
   if gui.begin_menu("history","Navigate",ready,nil,"route") {
      if _action_item("history_back","Back","back","Alt+Left",false,int(tab.get("cursor"))>0) { _=finder.travel(tab,-1) }
      if _action_item("history_forward","Forward","forward","Alt+Right",false,int(tab.get("cursor"))+1<tab.get("history",[]).len) { _=finder.travel(tab,1) }
      if _action_item("parent","Parent folder","folder_up","Alt+Up",false,trail.len>1) { _=finder.visit(tab,"..") }
      if _action_item("editLocation","Enter location","code_edit","Ctrl+L") { _edit(tab,"location") }
      if trail.len>1 && gui.begin_menu("ancestors","Parent folders",true,nil,"tree") {
         for i in range(trail.len-1) {
            if _action_item("path"+to_str(i),to_str(trail[i][1]),"folder") { _=finder.visit(tab,trail[i][1]) }
         }
         gui.end_menu()
      }
      gui.end_menu()
   }
   if !s.get("sidebar",false) && gui.begin_menu("tabs","Folder tabs",ready,nil,"layout_columns") {
      _tab_items(s,side,ready)
      gui.end_menu()
   }
   if gui.begin_menu("settings","View and layout",ready,nil,"layout_grid") { _view_settings(s,tab) gui.end_menu() }
   if gui.begin_menu("tools","Folder tools",ready,nil,"wrench") {
      def pinned=_has(s.get("pins",[]),dir)
      if _action_item("pin",pinned ? "Unpin folder" : "Bookmark folder",pinned ? "pin_off" : "pin","Ctrl+D") { _pin_folder(s,tab) }
      if _action_item("copyLocation","Copy folder location","copy") { _copy_location(s,tab) }
      if ops.supported() && _action_item("terminal","Open terminal here","terminal","F7") { _terminal(tab,dir) }
      #linux { if _action_item("analyzeFolder","Analyze folder usage","gauge","F9",false,!trash) { open_storage(s,dir) } } #endif
      gui.menu_separator()
      if _action_item("select_all","Select all","checklist","Ctrl+A",false,tab.get("filtered",[]).len>0) { sel.all_rows(tab) }
      if _action_item("invert","Invert selection","checklist","Ctrl+I",false,tab.get("filtered",[]).len>0) { sel.invert(tab) }
      if _action_item("clearSelection","Clear selection","close","",false,marked>0) { sel.clear_marks(tab) }
      gui.end_menu()
   }
   if ops.supported() && gui.begin_menu("operationHistory","File operation history",ready,nil,"history") {
      _operation_history(s,ready)
      gui.end_menu()
   }
   gui.menu_separator()
   if _action_item("commands","Find a command","search","Alt+X",false,ready) { center.open(s,"commands") }
   if _action_item("bindings","Keyboard shortcuts","key","F1",false,ready) { center.open(s,"bindings") }
}

fn _file_actions(dict s,dict tab,int side,list trail) {
   if !gui.begin_popup("folderOptions",min(282.0*gui.scale(),gui._fb_w)) { return }
   _folder_menu(s,tab,side,trail)
   gui.end_popup()
}

fn _crumb_link(str id,str label,str folder,bool leaf,f64 height) bool {
   def rect=gui._layout_rect(gui.remaining_w(),height)
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def z=gui.scale()
   def full=gui._wid(id)
   gui._register_focusable(full)
   gui._begin_interact_widget(full,x,y,w,h,true)
   def hit=bool(gui._iw_clicked) || gui._widget_key_activate(full) ||
   bool(gui._accessibility_take(full,"activate").get("found",false))
   gui._accessibility_record(full,"button","Open folder "+label,folder,rect,false,leaf)
   if gui._iw_visible {
      if gui._iw_hovered || gui._iw_held { gui._gui_rect_fast(x,y,w,h,gui._panel_hover_u32) }
      if gui.focused_id()==full { gui._gui_focus_ring(x,y,w,h) }
      def tone=gui.theme_color_u32(leaf || gui._iw_hovered ? "text" : "text_dim")
      def pad=5.0*z
      def reserve=leaf ? 0.0 : 10.0*z
      gui._draw_text_ui_clipped(label,x+pad,gui._text_center_y_for(gui._font_body(),y,h),tone,
         max(1.0,w-pad*2.0-reserve),rect)
      if !leaf && w>=18.0*z { gui._gui_chevron(x+w-6.0*z,y+h*0.5,6.0*z,false,gui.theme_color_u32("text_dim")) }
   }
   hit
}

fn _crumb_width(str name,f64 scale) f64 {
   ;; Match the two insets and chevron in _crumb_link, including glyph rounding.
   gui._text_fit_width(gui._font_body(),name)+22.0*scale
}

fn _address(dict s, dict tab,int side) {
   def scale = gui.scale()
   def gap = 3.0 * scale
   def edge=24.0*scale
   def edit = tab.get("editing", "")
   if edit == "location" || edit == "folder" || edit=="file" {
      def hint = edit == "folder" ? "New folder name" : (edit=="file" ? "New file name" : "Location")
      gui.layout_row([0.0,edge,edge],gap)
      tab["draft"] = _input(tab, "draft", tab.get("draft"), hint,0.0)
      if _chrome_tool("accept","check","✓","Confirm   Enter") { s["active"]=side _apply(s,tab) }
      if _chrome_tool("cancel","close","x","Cancel   Esc") { tab["editing"]="" gui.clear_focus() }
      return
   }
   def dir = tab.get("dir")
   if tab.get("crumbDir", "") != dir {
      tab["crumbDir"] = dir
      tab["trail"] = panes.crumbs(dir)
   }
   def trail = tab.get("trail")
   ;; Give location the flexible cell; retain history and edit actions at
   ;; narrow widths, with the other operations in the adjacent menu.
   def bool sidebar=s.get("sidebar",false)
   def bool forward=gui.remaining_w()>=256.0*scale
   def bool named=!sidebar && gui.remaining_w()>=340.0*scale
   def action_w=named ? 90.0*scale : edge
   def controls=(forward ? 5.0 : 4.0)-(sidebar ? 1.0 : 0.0)
   def room=max(1.0,gui.remaining_w()-controls*(edge+gap)-(sidebar ? 0.0 : action_w-edge))
   mut first = trail.len - 1
   mut width=0.0
   while first >= 0 {
      def part=_crumb_width(trail[first][0],scale)+gap
      if first < trail.len - 1 && width + part > room { break }
      width += part
      first -= 1
   }
   mut cells=[edge]
   if forward { cells=cells.append(edge) }
   cells=cells.append(edge)
   for j in range(first+1,trail.len) {
      cells=cells.append(j==trail.len-1 ? 0.0 : _crumb_width(trail[j][0],scale))
   }
   cells=cells.append(edge)
   if !sidebar { cells=cells.append(action_w) }
   gui.layout_row(cells,gap)
   if _chrome_tool("back","back","<","Back",false,int(tab.get("cursor"))>0) { s["active"]=side _=finder.travel(tab,-1) }
   if forward {
      if _chrome_tool("forward","forward",">","Forward",false,int(tab.get("cursor"))+1<tab.get("history",[]).len) {
         s["active"]=side _=finder.travel(tab,1)
      }
   }
   def parent=path.dirname(dir)
   if _chrome_tool("parentFolder","folder_up","^","Parent folder",false,parent!=dir) { s["active"]=side _=finder.visit(tab,parent) }
   mut j = first + 1
   while j < trail.len {
      def segment = trail[j]
      def name=segment[0].len>0 ? segment[0] : segment[1]
      if _crumb_link("path"+to_str(j),name,segment[1],j==trail.len-1,edge) { s["active"]=side _=finder.visit(tab,segment[1]) }
      if gui.drag_active("manager-files") { _drop(s, tab, segment[1]) }
      gui.tooltip(segment[1])
      j += 1
   }
   if _chrome_tool("edit","code_edit","/","Edit location   Ctrl+L") { s["active"]=side _edit(tab,"location") }
   if !sidebar {
      _overflow("folderMenu","folderOptions","All folder and file actions",named ? "Actions" : "",action_w)
      if gui.popup_open("folderOptions") { s["active"]=side }
      _file_actions(s,tab,side,trail)
   }
}

fn _filter_tools(dict s,dict tab,int side) list {
   def z=gui.scale()
   def view=int(tab.get("view",0))
   def edge=24.0*z
   def sidebar=s.get("sidebar",false)
   def room=gui.remaining_w()
   def named=room>=(sidebar ? 380.0 : 300.0)*z
   def named_actions=sidebar && room>=196.0*z
   def view_w=named ? 92.0*z : edge
   def action_w=named_actions ? 86.0*z : edge
   gui.layout_row(sidebar ? [0.0,view_w,action_w] : [0.0,view_w],3.0*z)
   def bool focus=tab.get("focus","")=="filter"
   def hint=room>=410.0*z ? "Filter files    Ctrl+F" : "Filter files"
   def query=gui.query_field("filter",to_str(tab.get("query","")),hint,focus)
   if focus { tab["focus"]="" }
   def names=["Details","Grid","Compact"]
   def view_icons=["layout_columns","layout_grid","layout_list"]
   def tip="View and layout · "+names[view]
   mut hit=false
   if named {
      hit=gui.icon_button("viewOptions",icons.icon_sprite(view_icons[view]),names[view],view_w,edge,false,_chrome_style(),tip)
      gui.tooltip(tip)
   } else { hit=_chrome_tool("viewOptions",view_icons[view],"V",tip) }
   if hit {
      def r=gui.last_item_rect()
      gui.open_popup("viewMenu",max(0.0,float(r[0])+float(r[2])-242.0*z),float(r[1])+float(r[3]),true)
   }
   if gui.begin_popup("viewMenu",min(242.0*z,gui._fb_w)) {
      _view_settings(s,tab)
      gui.end_popup()
   }
   if sidebar {
      _overflow("folderMenu","folderOptions","All folder and file actions",named_actions ? "Actions" : "",action_w)
      if gui.popup_open("folderOptions") { s["active"]=side }
      _file_actions(s,tab,side,panes.crumbs(tab.get("dir")))
   }
   [query,bool(tab.get("hidden",false)),bool(tab.get("descending",false))]
}

fn _rail_header(dict s,dict tab,int side) str {
   def z=gui.scale()
   def edge=24.0*z
   def edit=to_str(tab.get("editing",""))
   if edit=="location" || edit=="folder" || edit=="file" {
      _address(s,tab,side)
      return to_str(tab.get("query",""))
   }
   def dir=to_str(tab.get("dir",""))
   mut list trail=[]
   mut str name=""
   mut str label=""
   mut bool has_parent=false
   def cached=tab.get("railHeaderMeta",nil)
   mut str dir_tip=""
   if is_dict(cached) && to_str(cached.get("dir",""))==dir {
      trail=cached.get("trail",[])
      name=to_str(cached.get("name",""))
      label=to_str(cached.get("label",""))
      has_parent=bool(cached.get("has_parent",false))
      dir_tip=to_str(cached.get("dir_tip",""))
   } else {
      trail=panes.crumbs(dir)
      name=path.basename(dir)
      label=name!="" ? name : dir
      has_parent=path.dirname(dir)!=dir
      dir_tip=dir+" · Ctrl+L"
      tab["railHeaderMeta"]={"dir":dir,"trail":trail,"name":name,"label":label,"has_parent":has_parent,"dir_tip":dir_tip}
   }
   def wide=gui.remaining_w()>=178.0*z
   def actions_w=gui.remaining_w()>=286.0*z ? 86.0*z : edge
   if wide {
      _hdr_row5[0]=edge _hdr_row5[1]=edge _hdr_row5[2]=0.0 _hdr_row5[3]=edge _hdr_row5[4]=actions_w
      gui.layout_row(_hdr_row5,2.0*z)
   } else {
      _hdr_row4[0]=edge _hdr_row4[1]=0.0 _hdr_row4[2]=edge _hdr_row4[3]=actions_w
      gui.layout_row(_hdr_row4,2.0*z)
   }
   if wide && _chrome_tool("back","back","<","Back · Alt+Left",false,int(tab.get("cursor",0))>0) { _=finder.travel(tab,-1) }
   if _chrome_tool("parentFolder","folder_up","^","Parent folder · Alt+Up",false,has_parent) { _=finder.visit(tab,"..") }
   if gui.icon_button("edit",icons.icon_sprite("folder"),label,gui.remaining_w(),edge,false,_chrome_style(),"Change folder location · Ctrl+L") { _edit(tab,"location") }
   gui.tooltip(dir_tip)
   if gui.drag_active("manager-files") { _drop(s,tab,dir) }
   def searching=bool(tab.get("filterOpen",false)) || tab.get("query","")!="" || tab.get("focus","")=="filter"
   if _chrome_tool("searchFiles","search","?","Filter files · Ctrl+F",searching) {
      tab["filterOpen"]=!searching
      if searching { tab["query"]="" tab["dirty"]=true tab["focus"]="" gui.clear_focus() }
      else { tab["focus"]="filter" }
   }
   _overflow("folderMenu","folderOptions","File actions and view options",actions_w>edge ? "Actions" : "",actions_w)
   if gui.popup_open("folderOptions") { s["active"]=side }
   _file_actions(s,tab,side,trail)
   if tab.get("filterOpen",false) || tab.get("query","")!="" || tab.get("focus","")=="filter" {
      tab["filterOpen"]=true
      gui.layout_row([0.0,edge],2.0*z)
      def query=_input(tab,"filter",tab.get("query",""),"Filter files",0.0)
      if _chrome_tool("clearFilter","close","x","Clear and close filter · Esc") {
         tab["filterOpen"]=false
         tab["query"]=""
         tab["focus"]=""
         tab["dirty"]=true
         gui.clear_focus()
         return ""
      }
      return query
   }
   to_str(tab.get("query",""))
}

fn _kind(list row) list {
   def info=finder.file_kind(row)
   def kind=project.file_kind(to_str(row[0]))
   if !row[3] && ["code","doc","data","shader"].contains(kind) {
      return [documents.icon({"name":row[0],"kind":kind}),info[1]]
   }
   info
}

fn _copy_selection(dict s,any win,dict tab,bool cut=false) {
   def dict payload=clip.capture(sel.selected_rows(tab),cut)
   if payload.len==0 { tab["message"]="Select files first." return }
   if !bool(window.set_clipboard(win,payload.get("text",""),payload.get("paths",[]),cut)) {
      tab["message"]="Cannot set the system clipboard."
      return
   }
   s["fileClipboard"]=payload
   tab["message"]=to_str(payload.get("paths",[]).len)+(cut ? " item(s) ready to move" : " item(s) copied")
}

fn _paste_selection(dict s,any win,dict tab) {
   if !commands_ready(s) { return }
   if _in_trash(s,to_str(tab.get("dir"))) { tab["message"]="Use Move to Trash explicitly." return }
   def native=window.get_file_clipboard(win)
   def dict local=native.contains("owned") && !native.get("owned",false) ? dict(0) : s.get("fileClipboard",dict(0))
   def str text=to_str(native.get("text",""))
   def bool cut=(clip.owns(local,text) && bool(local.get("cut",false))) || clip.native_cut(native)
   def list entries=clip.native_entries(local,native)
   if entries.len==0 { tab["message"]="Clipboard contains no available file paths." return }
   ;; _enqueue validates the destination, handles conflicts, and records undo.
   _enqueue(s,tab,entries,to_str(tab.get("dir")),cut)
   if s.get("queue",{}).len>0 && cut { s.get("queue")["clipboardCut"]=local }
}

fn _copy_location(dict s,dict tab) {
   s["fileClipboard"]={}
   window.set_clipboard(s.get("win"),to_str(tab.get("dir")))
}

fn _new_selected_tab(dict s,dict tab,int side) {
   def row=finder.selected(tab)
   if row.len>0 && row[3] && sel.mark_count(tab)==1 && fs.is_dir(row[1]) {
      panes.open_tab(s,side,row[1])
      gui.clear_focus(true)
   } else { tab["message"]="Select one folder to open in a new tab." }
}

fn _set_pins(dict s,dict tab,list pins) {
   s["pins"]=pins
   tab["pins"]=pins
   if !bookmarks.save(pins) { tab["message"]="Bookmarks changed for this session; cannot save configuration." }
}

fn _toggle_pin(dict s,dict tab,str dir) {
   mut pins=[]
   for pin in s.get("pins",[]) { if to_str(pin)!=dir { pins=pins.append(pin) } }
   if pins.len==s.get("pins",[]).len { pins=pins.append(dir) }
   _set_pins(s,tab,pins)
}

fn _pin_folder(dict s,dict tab) { _toggle_pin(s,tab,to_str(tab.get("dir"))) }

fn _import_pins(dict s,dict tab) {
   mut pins=s.get("pins",[])
   def before=pins.len
   for folder in bookmarks.imported() { if !_has(pins,folder) { pins=pins.append(folder) } }
   if pins.len==before { tab["message"]="No new local GTK bookmarks." return }
   _set_pins(s,tab,pins)
   gui.toast("Imported "+to_str(pins.len-before)+" bookmarks.")
}

fn _connect_server(dict s,dict tab) {
   if !loc.supported() { tab["message"]="GIO/GVfs is unavailable." return }
   if !_sidebar_browse(s) { return }
   _edit(tab,"location")
   tab["draft"]="smb://"
}

fn _refresh_folder(dict s,dict tab) {
   _refresh_trash(s)
   thumbnails.invalidate(s.get("thumbnails"))
   panes.refresh_folder(s,to_str(tab.get("dir")))
   tree.invalidate(s.get("tree"),tab.get("dir"))
   #linux { _=tasks.storage_mounts(true) } #endif
}

fn _content_zoom(dict tab,int delta) {
   def size=max(0,min(4,int(tab.get("iconZoom",2))+delta))
   tab["iconZoom"]=size
   tab["reveal"]=true
}

fn _content_scale(dict tab) f64 {
   def int zoom=int(tab.get("iconZoom",2))
   if zoom<=0 { return 0.75 }
   if zoom==1 { return 0.875 }
   if zoom==3 { return 1.25 }
   if zoom>=4 { return 1.6 }
   1.0
}

fn _set_view(dict tab,int view) {
   if view<0 || view>2 { return }
   tab["view"]=view
   tab["reveal"]=true
}

fn _copy_paths(any win, dict tab) {
   mut names = []
   for row in sel.selected_rows(tab) { names = names.append(row[1]) }
   if names.len > 0 { window.set_clipboard(win,str.join(names,"\n")) }
}

fn _selection_items(dict s,dict tab,list row,int side) {
   def single=sel.mark_count(tab)==1
   def directory=bool(row[3])
   def trash=_in_trash(s,to_str(tab.get("dir")))
   def ready=commands_ready(s)
   if _action_item("open",directory ? "Open folder" : "Open",directory ? "folder" : "file","Enter",false,single && ready) { _open(s,tab) }
   if directory {
      if !s.get("sidebar",false) && _action_item("newtab","Open in new tab","add","Ctrl+Enter",false,single && ready) { _new_selected_tab(s,tab,side) }
   } else {
      if _action_item("quick",_kind(row)[1]=="3D model" ? "Preview 3D model" : "Quick Look","preview","Space",false,single && ready) { _open(s,tab,true) }
      if gui.begin_menu("openWith","Open with",single && ready,nil,"external") {
         if s.get("embedded",false) && _action_item("openEditor","Editor","code_edit","Ctrl+Enter",false,_editor_candidate(row[1])) { _open_in_editor(s,row[1]) }
         if _action_item("openDefault","Default application","external","",false,desktop.default_available()) { _=desktop.open_default(row[1]) }
         if _action_item("hex","Hex viewer","file_binary") { open_preview(s,row[1],false,true) }
         gui.end_menu()
      }
   }
   gui.menu_separator()
   if _action_item("copyFiles","Copy","copy","Ctrl+C",false,ready) { _copy_selection(s,s.get("win"),tab) }
   if ops.supported() && _action_item("cutFiles","Cut","cut","Ctrl+X",false,ready && !trash) { _copy_selection(s,s.get("win"),tab,true) }
   if ops.supported() && _action_item("pasteFiles","Paste into folder","paste","Ctrl+V",false,ready && !trash) { _paste_selection(s,s.get("win"),tab) }
   if _action_item("paths","Copy selected paths","link","Ctrl+Shift+C",false,ready) { s["fileClipboard"]={} _copy_paths(s.get("win"),tab) }
   gui.menu_separator()
   if !trash && _action_item("rename",single ? "Rename" : "Batch rename","rename","F2",false,ready && (single || ops.supported())) { _rename(s,tab) }
   if ops.supported() && _action_item("properties","Properties","info_circle","Alt+Enter",false,single && ready) { _properties(s,tab) }
   if !trash && ops.supported() && gui.begin_menu("operations","Transfer and archive",ready,nil,"archive") {
      if _action_item("duplicateFiles","Duplicate here","copy") { _enqueue(s,tab,sel.selected_rows(tab),tab.get("dir"),false) }
      if s.get("dual",false) {
         if _action_item("copy","Copy to other pane","copy","F5") { _transfer(s,false) }
         if _action_item("move","Move to other pane","tool_move","F6") { _transfer(s,true) }
      }
      if stage.archive_tool() {
         gui.menu_separator()
         if single && !directory && _has([".zip",".tar",".gz",".xz",".bz2",".7z",".tgz",".rar",".zst",".tbz",".tbz2",".txz"],path.extname(row[2])) {
            if _action_item("extract","Extract here (new folder)","extract","Ctrl+Shift+E") { _archive(s,tab,true) }
         }
         if _action_item("compress","Compress to ZIP","archive","Ctrl+Shift+A") { _archive(s,tab,false) }
      }
      gui.end_menu()
   }
   if gui.begin_menu("more","Inspect and tools",ready,nil,"wrench") {
      if directory && _action_item("pinSelected",_has(s.get("pins",[]),row[1]) ? "Remove bookmark" : "Bookmark folder",_has(s.get("pins",[]),row[1]) ? "pin_off" : "pin","",false,single) { _toggle_pin(s,tab,row[1]) }
      #linux {
         if _action_item("terminal","Open in terminal","terminal","F7",false,single) { _terminal(tab,directory ? row[1] : tab.get("dir")) }
         if directory && _action_item("analyze","Analyze disk usage","gauge","F9",false,single) { open_storage(s,row[1]) }
      } #endif
      if !directory && s.get("embedded",false) && _action_item("keep","Keep as document tab","file","",false,single) { _keep_buffer(s,row[1]) }
      gui.end_menu()
   }
   if gui.begin_menu("selectionTools","Selection",ready,nil,"checklist") {
      if _action_item("all","Select all","checklist","Ctrl+A") { sel.all_rows(tab) }
      if _action_item("invert","Invert selection","checklist","Ctrl+I") { sel.invert(tab) }
      if _action_item("clear","Clear selection","close") { sel.clear_marks(tab) }
      gui.end_menu()
   }
   if gui.begin_menu("settings","View and layout",ready,nil,"layout_grid") { _view_settings(s,tab) gui.end_menu() }
   if ops.supported() {
      if gui.begin_menu("operationHistory","File operation history",ready,nil,"history") { _operation_history(s,ready) gui.end_menu() }
      gui.menu_separator()
      if trash {
         if _action_item("restore","Restore from Trash","undo","Ctrl+R",false,ready) { _=actions.submit(s,"restore",sel.selected_rows(tab)) }
      } else {
         if _action_item("trash","Move to Trash","trash","Del",false,ready) { _=actions.submit(s,"trash",sel.selected_rows(tab)) }
      }
   }
}

fn _context(dict s,dict tab,int i,list row,int side) {
   ;; Stable identity keeps a popup from acting on a different row after a
   ;; refresh, sort or tab switch. A right click selects the row only once.
   def file=to_str(row[1])
   def serial=int(tab.get("serial",0))
   if int(tab.get("ctxIdsSerial",-1))!=serial {
      tab["ctxIdsSerial"]=serial
      tab["ctxIds"]=dict(64)
   }
   def ids=tab.get("ctxIds",{})
   def id=ids.get(file,nil)
   if !is_str(id) {
      id="entry"+to_str(serial)+":"+file
      if ids.len<4096 { ids[file]=id }
   }
   if !gui.begin_context_menu(id) { return }
   s["active"]=side
   if !tab.get("marks",{}).contains(to_str(i)) { sel.choose(tab,i) }
   _selection_items(s,tab,row,side)
   gui.end_menu()
}

fn _marquee(dict s, dict tab, list origin, int cols, f64 pitch, f64 step, f64 w, f64 h, int side) list {
   def m = gui.mouse_xy()
   def x = float(m[0]) - float(origin[0])
   def y = float(m[1]) - float(origin[1])
   def scroll = gui.scroll_area_scroll_y()
   if s.get("pressed") && !gui.any_popup_open() && x >= 0.0 && x < gui.remaining_w() &&
   y >= scroll && y < scroll + gui.scroll_area_visible_h() {
      s["active"] = side
      def press=gui.mouse_press_xy()
      def f64 px=float(press[0])-float(origin[0]),py=float(press[1])-float(origin[1])
      def int col=int(px/pitch),row=int(py/step),index=row*cols+col
      def bool on_row=px>=0.0 && py>=scroll && py<scroll+gui.scroll_area_visible_h() &&
      col>=0 && col<cols && index>=0 && index<tab.get("filtered",[]).len &&
      px-float(col)*pitch<w && py-float(row)*step<h
      if !on_row && tab.get("editing", "") == "" {
         tab["marquee"] = [px, py]
      }
   }
   def anchor = tab.get("marquee", [])
   if anchor.len == 0 { return [] }
   if !gui.mouse_down() { tab["marquee"] = [] }
   def x0 = float(anchor[0])
   def y0 = float(anchor[1])
   if (x - x0) * (x - x0) + (y - y0) * (y - y0) < 25.0 { return [] }
   sel.rectangle(tab, cols, pitch, step, w, h, x0, y0, x, y)
   def left = float(origin[0]) + min(x0, x)
   def top = float(origin[1]) + min(y0, y)
   [left, top, max(1.0, max(x0,x) - min(x0,x)), max(1.0, max(y0,y) - min(y0,y))]
}

fn _rows(dict s, dict tab, list rows, f64 height, int side) {
   def f64 scale = gui.scale()
   def int mode = tab.get("editing", "") == "rename" ? 0 : int(tab.get("view", 0))
   def f64 content=max(0.75,min(1.6,_content_scale(tab)))
   def f64 pitch=max(1.0,(s.get("sidebar",false) ? 106.0 : 150.0)*scale*content)
   def int cols = mode == 1 ? max(1,int(gui.remaining_w()/pitch)) : 1
   def rail=bool(s.get("sidebar",false))
   def f64 logical=mode==0 ? max(18.0,(rail ? 22.0 : 24.0)*content) : mode==1 ? max(64.0,84.0*content) : max(16.0,(rail ? 18.0 : 20.0)*content)
   def row_h=tab.get("editing","")=="rename" ? max(logical*scale,gui._field_h()) : logical*scale
   def h = float(int(row_h+0.5))
   def step = h + float(int(gui.layout_gap() + 0.5))
   def total = (rows.len + cols - 1) / cols
   def f64 icon_edge=(mode==1 ? 52.0 : (rail ? 16.0 : 15.0))*content
   def dict row_style={"tile":mode==1,"icon_size":icon_edge,"rail":rail && mode!=1}
   def active_file=rail ? to_str(docbar.active(s).get("path","")) : ""
   def int docs_rev=int(s.get("editorDocsRev",0))
   if int(tab.get("rowDocRev",-1))!=docs_rev {
      tab["rowDocMap"]=dict(64)
      tab["rowDocRev"]=docs_rev
   }
   def dict doc_map=tab.get("rowDocMap",{})
   def dict kind_map=tab.get("rowKindMap",{})
   if !is_dict(tab.get("rowKindMap",nil)) { tab["rowKindMap"]=kind_map }
   def area = "items" + to_str(tab.get("serial", 0))
   gui.set_scroll_area_content_hint(area, float(total) * step + 4.0)
   if tab.get("reveal", false) {
      def top = finder.selected(tab).len == 0 ? 0.0 : float(int(tab.get("index")) / cols) * step
      gui.scroll_area_ensure_visible(area, top, top + h, max(1.0, height - 8.0))
      tab["reveal"] = false
   }
   gui.begin_scroll_area(area, 0.0, height)
   def content_clip=gui._current_clip()
   if content_clip.len>=4 && content_clip[2]>0 && content_clip[3]>0 && tab.get("pending",{}).len==0 && tab.get("editing","")=="" {
      s["saveAreas"]=s.get("saveAreas",[]).append({"bounds":content_clip,"folder":tab.get("dir")})
   }
   def span = panes.visible_range(rows.len, cols, step, gui.scroll_area_scroll_y(), gui.scroll_area_visible_h())
   def gap = 4.0 * scale
   def w = float(int((gui.remaining_w() - float(cols - 1) * gap) / float(cols)))
   tab["columns"] = cols
   tab["pageRows"] = max(1, int(gui.scroll_area_visible_h() / step))
   def origin = gui.last_item_rect()
   def area_w = gui.remaining_w()
   def marquee = _marquee(s, tab, origin, cols, w + gap, step, w, h, side)
   mut i = int(span[0])
   if i > 0 { gui.spacer_px(float(i / cols) * step) }
   while i < int(span[1]) {
      def row = rows[i]
      def str row_file = to_str(row[1])
      def info_hit = kind_map.get(row_file,nil)
      def info = is_list(info_hit) ? info_hit : _kind(row)
      if !is_list(info_hit) && kind_map.len < 4096 { kind_map[row_file]=info }
      def selected = tab.get("marks", {}).contains(to_str(i))
      def doc = {}
      if !row[3] {
         def doc_hit = doc_map.get(row_file,nil)
         if is_dict(doc_hit) { doc = doc_hit }
         else {
            doc = docbar.lookup(s,row_file)
            if doc_map.len < 4096 { doc_map[row_file]=doc }
         }
      }
      def detail = mode == 0 && w > 260.0 * scale ? (doc.len>0 ? (doc.get("dirty",false) ? "Unsaved buffer" : "Open buffer") : info[1]) : ""
      mut any sprite=-1
      if !row[3] && tab.get("thumbnails",true) { sprite=thumbnails.sprite(s.get("thumbnails"),to_str(row[1])) }
      if !is_dict(sprite) {
         def px=icons.sprite_pixels(icon_edge,scale)
         sprite=rail ? icons.icon_sprite(to_str(info[0]),px) : icons.file_sprite(to_str(row[1]),bool(row[3]),to_str(info[0]),px)
      }
      row_style["current"]=rail && active_file!="" && to_str(row[1])==active_file
      row_style["dirty"]=rail && doc.get("dirty",false)
      if selected && tab.get("editing", "") == "rename" {
         tab["draft"] = _input(tab, "draft", tab.get("draft"), "Rename", w)
      } elif gui.selectable("row" + to_str(i), row[0], selected, w, h, detail, sprite, false, row_style) &&
      marquee.len == 0 && !gui.drag_active() && !s.get("popup") && !gui.any_popup_open() {
         s["active"] = side
         def now = ticks()
         def plain=!s.get("ctrl") && !s.get("shift")
         def single_click=s.get("singleClick",false) && gui.mouse_down()==false
         if plain && (single_click || (selected && tab.get("lastPath","")==row[1] && now-int(tab.get("click",0))<420000000)) {
            sel.choose(tab,i)
            _open(s,tab)
         } else { sel.choose(tab,i,s.get("ctrl"),s.get("shift")) }
         tab["click"] = now
         tab["lastPath"] = row[1]
      }
      if tab.get("editing", "") == "" {
         _row_hit(s,tab,side,row[1],bool(row[3]),"file",i)
         if marquee.len == 0 { _source(s, tab, i, selected) }
         if row[3] && gui.drag_active("manager-files") { _drop(s, tab, row[1]) }
         _context(s, tab, i, row, side)
      }
      if row[0].len * 9.0 * scale > w - 48.0 * scale { gui.tooltip(row[0]) }
      i += 1
      if i < int(span[1]) && i % cols != 0 { gui.same_line(gap) }
   }
   if gui.drag_active("manager-files") {
      def top = float(origin[1]) + gui.scroll_area_scroll_y()
      _drop(s, tab, tab.get("dir"), [origin[0], top, area_w, gui.scroll_area_visible_h()], -1, side, false)
   }
   if marquee.len > 0 {
      gui.paint_rect(marquee[0], marquee[1], marquee[2], marquee[3], gui.theme_color_alpha("accent", 0.22))
   }
   if i < rows.len { gui.spacer_px(float(total - i / cols) * step) }
   if rows.len == 0 && tab.get("pending", {}).len == 0 { gui.text_colored(tab.get("query") == "" ? "Empty folder" : "No matching files", "text_dim") }
   ;; Right-click empty space opens folder actions, never a hidden row.
   if i>=rows.len && gui.remaining_h()>8.0*scale && (gui._mouse_pressed1 || gui.popup_open("background#ctx")) {
      _=gui._layout_rect(gui.remaining_w(),gui.remaining_h())
      if gui.begin_context_menu("background") {
         s["active"]=side
         if gui._mouse_pressed1 { sel.clear_marks(tab) }
         _folder_menu(s,tab,side,panes.crumbs(tab.get("dir")))
         gui.end_menu()
      }
   }
   gui.end_scroll_area()
}

fn _pane(dict s, int side, f64 x, f64 y, f64 w, f64 h) {
   def scale = gui.scale()
   def id = side == 0 ? "pane0" : (side == 1 ? "pane1" : "pane" + to_str(side))
   if !gui.window_visible(id) { gui.show_window(id, true) }
   _pane_rect_scratch[0]=x _pane_rect_scratch[1]=y _pane_rect_scratch[2]=w _pane_rect_scratch[3]=h
   gui.apply_window_rect(id,_pane_rect_scratch)
   def rail=bool(s.get("sidebar",false))
   if !gui.begin_window(id, "", x, y, w, h, rail ? rail_fixed : fixed) { return }
   if gui.mouse_down() {
      def mouse = gui.mouse_xy()
      if mouse[0] >= x && mouse[0] < x + w && mouse[1] >= y && mouse[1]<y+h { s["active"] = side }
   }
   def full=gui.remaining_w()>=166.0*scale && h>=166.0*scale
   def filter_only=!full && gui.remaining_w()>=84.0*scale && h>=92.0*scale
   if full && !rail { _tabs(s, side) }
   def tab = panes.current(s, side)
   s["paneHits"]=s.get("paneHits",[]).append({"side":side,"bounds":[x,y,w,h],"serial":int(tab.get("serial",0)),"slot":int(s.get("panes")[side].get("index",0)),"folder":tab.get("dir")})
   mut query = tab.get("query")
   mut hidden = tab.get("hidden")
   mut desc = tab.get("descending")
   if rail {
      if full || filter_only {
         query=_rail_header(s,tab,side)
         hidden=tab.get("hidden")
         desc=tab.get("descending")
         gui.separator()
      }
   } else {
      if full { _address(s,tab,side) }
      if full || filter_only {
         def tools=_filter_tools(s,tab,side)
         query=tools[0]
         hidden=tools[1]
         desc=tools[2]
         gui.separator()
      }
   }
   if tab.get("dirty",true) {
      tab["interrupted"]=changes.interrupted(tab["dir"],tab.get("groups",[]).get(0,[]))
   }
   def interrupted=tab.get("interrupted",[])
   if full && interrupted.len>0 && tab.get("pending",{}).len==0 {
      gui.text_colored("Interrupted transfer · files may be incomplete","warn")
      if gui.button("recoverStage","Recover in a separate folder") {
         actions.begin_mutation(s)
         def saved=changes.recover(tab["dir"],interrupted)
         actions.finish_mutation(s)
         panes.refresh_folder(s,tab["dir"])
         tab["message"]=saved=="" ? "Folder changed or already recovered. Refresh to check." : saved+" · check contents before using"
         if saved!="" { query="" }
      }
   }
   if s.get("sidebar",false) && s.get("showPlaces",false) && !s.get("dual",false) && gui.remaining_h()>240.0*scale {
      _folders(s,max(160.0*scale,gui.remaining_h()*0.66))
      gui.separator()
   }
   def rows = sel.visible(tab, query, hidden, desc)
   _apply_reveal(tab,rows)
   def status_visible=full && (!rail || query!="" || tab.get("pending",{}).len>0 || tab.get("message","")!="" || sel.mark_count(tab)>1 || tab.get("editing","")=="rename")
   _rows(s, tab, rows, max(1.0, gui.remaining_h(status_visible ? 21.0 * scale : 0.0)), side)
   if status_visible {
      def loading = tab.get("pending", {}).len > 0
      def message = loading ? "Loading folder…" : tab.get("message", "")
      def selected = finder.selected(tab)
      mut status = selected.len == 0 ? "" : "    " + to_str(selected[0])
      if sel.mark_count(tab) > 1 { status = "    " + to_str(sel.mark_count(tab)) + " selected" }
      if tab.get("editing", "") == "rename" { status = "    Enter to rename    Esc to cancel" }
      def unit=query!="" ? (rows.len==1 ? " match" : " matches") : (rows.len==1 ? " item" : " items")
      gui.text_colored(message != "" ? message : to_str(rows.len) + unit + status + (int(tab.get("iconZoom",2))!=2 ? "    "+to_str(int(_content_scale(tab)*100.0))+"%" : ""),
         message != "" && !loading ? "warn" : (side == s.get("active") ? "text" : "text_dim"))
   }
   gui.end_window()
}

fn _picture(dict item) bool { panel.picture(item) }

fn prepare_assets(dict s) {
   def int page=int(s.get("page",routes.FILES))
   def bool visible=page==routes.FILES && !storage_visible(s)
   panel.prepare(s,visible)
   thumbnails.prepare(s.get("thumbnails"),visible && !_quick(s.get("preview")))
}

fn _effects_header(dict s,dict item,f64 y,f64 sw) dict {
   def dict p=s.get("preview",{})
   def str file=to_str(p.get("file",""))
   mut list commands=[]
   if s.get("embedded",false) && !p.get("demo",false) && file!="" {
      if _editor_candidate(file) {
         commands=commands.append("openEditor")
         if documents.live_preview(file) { commands=commands.append("livePreview") }
      } else {
         if finder.scene_file(file) { commands=commands.append("openScene") }
         commands=commands.append("keepBuffer")
      }
   }
   mut list modes=[]
   if item.contains("bytes") { modes=panel.preview_modes(to_str(item.get("kind",""))) }
   def dict header=effects.header_layout(sw,y,gui.scale(),gui._pad(),modes.len,commands.len)
   header["commands"]=commands
   header["modes"]=modes
   header
}

fn _effects_bottom(dict s,f64 sw,f64 sh) f64 {
   ;; Match the transfer banner reserve from draw(), without submitting GUI
   ;; widgets or mutating transfer state during backdrop rendering.
   def dict q=s.get("queue",{})
   def int until=int(s.get("dismiss",0))
   def bool notice=s.get("notice","")!="" && (until<=0 || ticks()<until)
   def f64 z=gui.scale()
   if sh<240.0*z || (q.len==0 && !notice) { return sh }
   def f64 reserve=q.get("state","")=="conflict" ? (sw<550.0*z ? 102.0 : 70.0) : 52.0
   sh-(reserve+3.0)*z
}

fn draw_preview_backdrop(dict s, f64 sw, f64 sh) {
   def int page=int(s.get("page",routes.FILES))
   if page!=routes.FILES || storage_visible(s) { return }
   def dict p=s.get("preview",{})
   if !bool(p.get("active",false)) || bool(p.get("inline",false)) { return }
   def dict item=p.get("result",{})
   if _effects_mode(s) && _picture(item) {
      def dict header=_effects_header(s,item,_bar_h(s,sw)+3.0*gui.scale(),sw)
      effects.backdrop(p,sw,sh,float(header["bottom"]),_effects_bottom(s,sw,sh))
   }
}

;; Compatibility for callers with a live render frame. New hosts prepare
;; textures before begin_frame and draw the effects backdrop afterward.
fn prepare_preview(dict s, f64 sw, f64 sh) {
   prepare_assets(s)
   draw_preview_backdrop(s, sw, sh)
}

fn _scene_action(dict s,str file,bool compact) {
   if compact {
      if _chrome_tool("openScene","file_3d","3D","Open in scene viewport") { _keep_buffer(s,file,"scene") }
   } elif gui.button("openScene","Open scene",0.0,26.0*gui.scale()) { _keep_buffer(s,file,"scene") }
}

fn _edit_action(dict s,str file,f64 width,f64 scale) {
   def doc=docbar.lookup(s,file)
   def label=doc.len>0 ? "Open buffer" : (project.file_kind(path.basename(file))=="image" ? "Image tab" : "Edit file")
   if gui.button("openEditor",label,width,26.0*scale) { _open_in_editor(s,file) }
   gui.tooltip(doc.len>0 ? "Return to "+docbar.detail(doc)+"   Ctrl+Enter" : "Open in editor   Ctrl+Enter")
}

fn _live_preview_action(dict s,str file,bool compact=false) {
   def z=gui.scale()
   def tip="Open the editor's live preview, including unsaved edits"
   if compact {
      if _chrome_tool("livePreview","preview","P",tip) { _open_in_editor(s,file,true) }
   } else {
      if gui.button("livePreview","Live preview",104.0*z,26.0*z) { _open_in_editor(s,file,true) }
      gui.tooltip(tip)
   }
}

fn _preview_pane(dict s, f64 x, f64 y, f64 w, f64 h) {
   def tab = panes.current(s, int(s.get("active")))
   def row = finder.selected(tab)
   def p = s.get("preview")
   def scale = gui.scale()
   def single = row.len > 0 && sel.mark_count(tab) == 1
   def file = single ? row[1] : ""
   if file == "" {
      if p.get("active") { panel.cancel(s) }
   } elif !p.get("active") || p.get("file") != file {
      p["inline"] = true
      p["new"] = true
      p["demo"] = false
      panel.request(s, file, false, 0, row[3])
   }
   if !gui.window_visible("previewPane") { gui.show_window("previewPane", true) }
   if !gui.begin_window("previewPane", "", x, y, w, h, fixed) { return }
   if _tool("hide", "close", "Hide preview   F4") { s["peek"] = false }
   gui.same_line(6.0 * scale)
   gui.text(single ? row[0] : "Preview")
   if single { gui.tooltip(file) }
   gui.separator()
   if single {
      def item = p.get("result")
      def doc=docbar.lookup(s,file)
      if doc.get("dirty",false) { gui.text_colored("Disk preview · unsaved buffer","warn") }
      def edit=s.get("embedded",false) && !row[3] && _editor_candidate(file)
      def live=edit && documents.live_preview(file)
      def effects_available=item.get("kind") == "Image" && int(item.get("mode", 0)) == 0
      if edit || effects_available {
         def across=edit && (effects_available || live) && gui.remaining_w()>=220.0*scale
         if across { gui.layout_row([0.0,0.0],4.0*scale) }
         if edit { _edit_action(s,file,0.0,scale) }
         if live { _live_preview_action(s,file) }
         if effects_available {
            if gui.button("inspect","Open image",0.0,26.0*scale) { _open(s, tab) }
            gui.tooltip("Open full image viewer")
         }
      }
      if s.get("embedded",false) && !row[3] && !edit {
         if finder.scene_file(file) { _scene_action(s,file,false) }
         if gui.button("keepBuffer","Keep as buffer",0.0,26.0*scale) { _keep_buffer(s,file) }
         gui.tooltip("Keep a read-only asset in the editor's open documents")
      }
      panel.draw(s, "peekRows")
   } else { gui.text_colored("Select one item to preview", "text_dim") }
   gui.end_window()
}

;; The ordinary viewer is shared by the standalone Manager and the editor.
;; Post-processing is a separate, explicitly entered mode.
fn _asset_viewer(dict s,f64 x,f64 y,f64 w,f64 h) {
   def p=s.get("preview")
   def z=gui.scale()
   def file=to_str(p.get("file",""))
   def list nearby=_asset_neighbors(s)
   def visual=["image","model","font","audio"].contains(project.file_kind(path.basename(file)))
   def can_edit=s.get("embedded",false) && file!="" && !p.get("demo",false)
   def tools=w>=218.0*z
   def nav=visual && tools
   def show_fx=!s.get("sidebar",false) && _picture(p.get("result",{})) && w>=280.0*z
   def open_w=can_edit && tools ? (w>=420.0*z ? 116.0*z : 24.0*z) : 0.0
   mut list widths=[24.0*z]
   if nav { widths=widths.append(24.0*z).append(24.0*z) }
   widths=widths.append(0.0)
   if open_w>0.0 { widths=widths.append(open_w) }
   if tools { widths=widths.append(24.0*z) }
   if show_fx { widths=widths.append(24.0*z) }
   if !gui.window_visible("quick") { gui.show_window("quick",true) }
   _hide("fx_panel")
   gui.apply_window_rect("quick",[x,y,w,h])
   if !gui.begin_window("quick","",x,y,w,h,fixed) { return }
   gui.layout_row(widths,3.0*z)
   if _chrome_tool("dismiss","close","x","Close preview · Esc") { _dismiss(s) gui.end_window() return }
   if nav {
      if _chrome_tool("assetPrevious","back","<","Previous asset · Alt+Left",false,int(nearby[0])>=0) {
         _=_navigate_asset(s,-1) gui.end_window() return
      }
      if _chrome_tool("assetNext","forward",">","Next asset · Alt+Right",false,int(nearby[1])>=0) {
         _=_navigate_asset(s,1) gui.end_window() return
      }
   }
   gui.text_cell(path.basename(file))
   gui.tooltip(file)
   if open_w>0.0 {
      if gui.icon_button("keep",icons.icon_sprite("code_edit"),open_w>24.0*z ? "Open tab" : "",open_w,24.0*z,false,_chrome_style(),"Open in an editor tab") { _keep_buffer(s,file) }
   }
   if tools {
      if _chrome_tool("openDefault","external","^","Open with default application",false,desktop.default_available()) {
         if !desktop.open_default(file) { gui.toast("No desktop application handler available.",true) }
      }
   }
   if show_fx {
      if _chrome_tool("effects","effect","FX","Image effects (optional)") { _toggle_effects(s) gui.end_window() return }
   }
   gui.separator()
   if docbar.lookup(s,file).get("dirty",false) { gui.text_colored("Disk preview · unsaved buffer","warn") }
   if can_edit && documents.live_preview(file) { _live_preview_action(s,file,w<420.0*z) }
   if can_edit && finder.scene_file(file) { _scene_action(s,file,w<420.0*z) }
   panel.draw(s,"assetViewer")
   gui.end_window()
}

fn _quick_look(dict s, dict item, f64 y, f64 sw, f64 h) {
   def p = s.get("preview")
   def scale = gui.scale()
   if !_effects_mode(s) || !_picture(item) { _asset_viewer(s,0.0,y,sw,h) return }
   def dict header=_effects_header(s,item,y,sw)
   def f64 top=float(header["top"])
   def f64 height=float(header["height"])
   def f64 bottom=float(header["bottom"])
   def id = "quick"
   if !gui.window_visible(id) { gui.show_window(id, true) }
   if !effects.panel_visible() { _hide("fx_panel") }
   gui.apply_window_rect(id, [0.0, top, sw, height])
   if !gui.begin_window(id, "", 0.0, top, sw, height, fixed) { return }
   if effects.header_button("dismiss","close","","x","Close preview · Space or Esc",header["close"]) {
      _dismiss(s)
      gui.end_window()
      return
   }
   def file=to_str(p.get("file",""))
   def doc=docbar.lookup(s,file)
   def bool demo=bool(p.get("demo",false))
   if effects.header_button("effects","effect","","FX",demo ? "Toggle effects panel" : "Return to normal viewer",
      header["effects"],demo ? effects.panel_visible() : true) {
      _toggle_effects(s)
      if !demo { gui.end_window() return }
   }
   def list modes=header["modes"]
   def list mr=header["format"]
   if modes.len>0 && mr.len==4 {
      mut int choice=gui._tab_nav(gui._wid("format")+"#tab",modes.len,int(item.get("mode",0)))
      def f64 cell=float(mr[2])/float(modes.len)
      for i in range(modes.len) {
         def int n=int(i)
         def list rect=[float(mr[0])+float(n)*cell,float(mr[1]),cell,float(mr[3])]
         if gui.button_at("format#tab"+to_str(n),modes[n],rect,nil,true,choice==n,false,to_str(modes[n])) { choice=n }
      }
      item["mode"]=choice
      if choice!=0 { _hide("fx_panel") gui.end_window() return }
   }
   def list commands=header["commands"]
   def list extra=header["extras"]
   for i in range(commands.len) {
      def str command=commands[i]
      def list rect=extra[i]
      def bool wide=float(rect[2])>=100.0*scale
      if command=="openEditor" {
         def str label=doc.len>0 ? "Open buffer" : (project.file_kind(path.basename(file))=="image" ? "Image tab" : "Edit file")
         if effects.header_button(command,"code_edit",wide ? label : "",wide ? label : "E","Open in editor · Ctrl+Enter",rect) { _open_in_editor(s,file) }
      } elif command=="livePreview" {
         if effects.header_button(command,"preview",wide ? "Live preview" : "",wide ? "Live preview" : "P","Open live editor preview",rect) { _open_in_editor(s,file,true) }
      } elif command=="openScene" {
         if effects.header_button(command,"file_3d",wide ? "Open scene" : "",wide ? "Open scene" : "3D","Open in scene viewport",rect) { _keep_buffer(s,file,"scene") }
      } elif command=="keepBuffer" {
         if effects.header_button(command,"add",wide ? "Keep buffer" : "",wide ? "Keep buffer" : "+","Keep as read-only buffer",rect) { _keep_buffer(s,file) }
      }
   }
   effects.zoom_toolbar(p,header)
   def list wanted_caption=header["caption"]
   def str suffix=doc.get("dirty",false) ? "  ·  Disk preview (unsaved buffer)" : (item.get("limited",false) ? "  ·  Partial preview" : "  ·  Quick Look")
   ;; Explicit buttons leave the layout cursor at the header origin. Reserve
   ;; the caption as a real noninteractive item, keeping its full-path tooltip.
   gui.spacer_px(max(0.0,float(wanted_caption[1])-top-gui._pad()))
   def f64 caption_offset=float(wanted_caption[0])-gui._pad()
   if caption_offset>1.0 {
      gui.layout_row([caption_offset,float(wanted_caption[2])],0.0)
      _=gui._layout_rect(caption_offset,float(wanted_caption[3]))
   }
   def str title=path.basename(file)+suffix
   def list caption=gui.status_rect("filename","text",title,file,float(wanted_caption[2]),float(wanted_caption[3]))
   if caption.len==4 {
      gui._draw_text_ui_clipped(title,float(caption[0]),
         gui._text_center_y_for(gui._font_body(),float(caption[1]),float(caption[3])),
         gui.theme_color_u32(doc.get("dirty",false) ? "warn" : "text"),float(caption[2]),caption)
      gui.tooltip(file)
   }
   gui.end_window()
   effects.controls(p,bottom,sw,max(0.0,y+h-bottom))
}

fn _hide(str id) {
   if gui.window_visible(id) { gui.show_window(id, false) }
}

fn _change_page(dict s,int next) {
   if int(s.get("page",0))==next { return }
   gui.clear_focus()
   if int(s.get("page",0))==routes.SYSTEM { tasks.system_suspend() }
   if storage_visible(s) { tasks.storage_suspend() s["storage"]=false }
   s["page"]=next
   gui.close_all_popups()
}

fn _manager_menu(dict s,f64 sw) {
   def z=gui.scale()
   if !gui.begin_popup("managerActions",min(282.0*z,sw)) { return }
   def tab=panes.current(s,int(s.get("active",0)))
   if int(s.get("page",0))==routes.FILES && !storage_visible(s) && !_quick(s.get("preview",{})) {
      if gui.begin_menu("locations","Locations",true,nil,"folder") { _location_items(s,tab) gui.end_menu() }
      _view_settings(s,tab)
      if s.get("dual",false) && ops.supported() {
         gui.menu_separator()
         if _action_item("copy","Copy to other folder","copy","F5",false,sel.mark_count(tab)>0) { _transfer(s,false) }
         if _action_item("move","Move to other folder","tool_move","F6",false,sel.mark_count(tab)>0) { _transfer(s,true) }
      }
   } else {
      if _action_item("files","Return to Files","view_files") { _change_page(s,routes.FILES) _close_storage(s) _dismiss(s) }
   }
   gui.menu_separator()
   if _action_item("bindings","Keyboard shortcuts","key","F1") { center.open(s,"bindings") }
   gui.end_popup()
}

fn _host_tools(dict s,f64 sw,bool vertical=false) {
   def z=gui.scale()
   def gap=3.0*z
   def embedded=bool(s.get("embedded",false))
   def has_docs=embedded && (docbar.document_items(s).len>0 || docbar.project_root(s)!="")
   if embedded {
      def label=to_str(docbar.active(s).get("label","Editor"))
      if _chrome_tool("code","code_edit","E","Return to "+label+"   Ctrl+Shift+M") { s["editorRequest"]=true }
      if has_docs {
         if !vertical { gui.same_line(gap) }
         if _chrome_tool("editorBuffers","layout_list","B","Open documents and project locations") {
            def r=gui.last_item_rect()
            gui.open_popup("editorBufferMenu",float(r[0]),float(r[1])+float(r[3]),true)
         }
         def action=docbar.menu(s,sw)
         if action=="reveal" { _reveal_document(s,to_str(docbar.active(s).get("path",""))) }
         elif action=="project" { _browse_document_location(s,docbar.project_root(s)) }
      }
      if !vertical { gui.same_line(gap) }
   }
   if _chrome_tool("commands","info","?","Commands and keybindings   Alt+X / F1",center.visible(s),commands_ready(s)) { center.open(s,"commands") }
   if !vertical { gui.same_line(gap) }
   if _chrome_tool("managerMenu","gear","S","Files settings and keyboard shortcuts",false,commands_ready(s)) {
      def r=gui.last_item_rect()
      gui.open_popup("managerActions",float(r[0]),float(r[1])+float(r[3]),true)
   }
   _manager_menu(s,sw)
}

fn draw_navigation(dict s,f64 sw) {
   "Compact fallback for a full-width Quick Look or operation review. Normal browsing uses the lateral header."
   def bar=_navigation_h(s,sw)
   if !gui.window_visible("navigation") { gui.show_window("navigation",true) }
   gui.apply_window_rect("navigation",[0.0,0.0,sw,bar])
   if gui.begin_window("navigation","",0.0,0.0,sw,bar,fixed) {
      _host_tools(s,sw)
      gui.end_window()
   }
   _hide("documents")
}

def _sidebar_rows=[["files","Files","F","view_files"],["processes","Processes","P","cpu"],["performance","Performance","G","view_system"],["network","Network","N","network"],["storage","Disk","D","database"]]

fn _sidebar_active(dict s) int {
   int(s.get("page",routes.FILES))==routes.SYSTEM ? tasks.system_page()+1 : (storage_visible(s) ? 4 : 0)
}

fn _sidebar_select(dict s,int index) {
   if index==_sidebar_active(s) || !commands_ready(s) { return }
   if index==0 { _sidebar_browse(s) return }
   if index==4 { open_storage(s) return }
   _close_storage(s)
   _dismiss(s)
   _change_page(s,routes.SYSTEM)
   def k=index==1 ? key.KEY_F1 : (index==2 ? key.KEY_F2 : key.KEY_F4)
   tasks.system_input(key.EVENT_KEY_PRESSED,{"key":k})
}

fn _sidebar_link(dict s,int index,bool compact) {
   def row=_sidebar_rows[index]
   def id="view"+to_str(row[0]),title=to_str(row[1])
   def active=_sidebar_active(s)==index
   def enabled=commands_ready(s) && (index==0 || ops.supported())
   def z=gui.scale()
   gui.begin_disabled(!enabled)
   mut hit=false
   if compact { hit=_chrome_tool(id,to_str(row[3]),to_str(row[2]),title,active,enabled) }
   else { hit=gui.selectable(id,title,active,0.0,24.0*z,"",icons.icon_sprite(row[3]),true) }
   gui.end_disabled()
   if hit && enabled { _sidebar_select(s,index) }
}

fn _lateral(dict s,f64 y,f64 w,f64 h,bool expanded) {
   if !gui.window_visible("lateral") { gui.show_window("lateral",true) }
   gui.apply_window_rect("lateral",[0.0,y,w,h])
   if !gui.begin_window("lateral","",0.0,y,w,h,fixed) { return }
   def z=gui.scale()
   def compact=!expanded
   def gap=gui.layout_gap()
   def group_h=compact ? 0.0 : gui.text_line_height()+1.0+3.0*gap
   def system_h=4.0*(24.0*z+gap)+group_h
   def host_count=s.get("embedded",false) ? (docbar.document_items(s).len>0 || docbar.project_root(s)!="" ? 4 : 3) : 2
   def host_h=(compact ? float(host_count) : 1.0)*(24.0*z+gap)+gap
   def all_h=system_h+24.0*z+gap+host_h
   def short=gui.remaining_h()<all_h+2.0*z
   if short { gui.begin_scroll_area("destinations",0.0,max(1.0,gui.remaining_h())) }
   _host_tools(s,gui._fb_w,compact)
   if !compact { gui.separator() }
   _sidebar_link(s,0,compact)
   if expanded && !short && gui.remaining_h(system_h)>100.0*z {
      ;; Places and the virtualized tree use independent scroll positions,
      ;; but share this one continuous sidebar. Reserve the System links
      ;; before allocating vertical room to bookmarks and the folder tree.
      def room=gui.remaining_h(system_h)
      def project_extra=docbar.project_root(s)!="" && docbar.project_root(s)!=s.get("cwd") ? 1 : 0
      def count=s.get("placesOpen",true) ? (ops.supported() ? 4 : 3)+project_extra+s.get("pins",[]).len : 0
      def extra=s.get("placesOpen",true) ? (loc.supported() ? (loc.mounted_root()!="" ? 2 : 1) : 0) : 0
      def pin_count=s.get("pins",[]).len
      def wanted=(64.0+float(count+extra)*26.0+(pin_count>0 ? 24.0 : 0.0)+(s.get("bookmarkDetails",false) ? float(pin_count)*20.0 : 0.0))*z
      def cap=max(38.0*z,room-64.0*z)
      def places_h=min(cap,max(42.0*z,min(max(wanted,s.get("drivesOpen",false) ? room*0.45 : 0.0),cap)))
      _places(s,places_h)
      if gui.remaining_h(system_h)>44.0*z { _folders(s,system_h) }
      gui.spacer_px(gui.remaining_h(system_h))
   }
   if !compact { gui.separator() gui.text_colored("System","text_dim") }
   for index in [1,2,3,4] { _sidebar_link(s,index,compact) }
   if short { gui.end_scroll_area() }
   gui.end_window()
}

fn _publish_direct_save(dict s,any win,f64 sw,f64 sh) {
   if window.backend()!="x11" { return }
   if !_sidebar_browsing(s) || !commands_ready(s) || gui.any_popup_open() || center.visible(s) ||
   gui._disabled_on>0 || sw<=0.0 || sh<=0.0 { return }
   def dims=window.size(win)
   if dims[0]<=0 || dims[1]<=0 { return }
   def f64 sx=float(dims[0])/sw,sy=float(dims[1])/sh
   mut list targets=[]
   for hit in s.get("rowHits",[]) {
      if !hit.get("directory",false) || hit.get("source","")!="file" { continue }
      def folder=to_str(hit.get("path",""))
      if _in_trash(s,folder) || _in_trash(s,to_str(hit.get("folder",""))) { continue }
      def r=hit.get("bounds",[])
      if r.len<4 { continue }
      targets=targets.append({"folder":folder,"bounds":[float(r[0])*sx,float(r[1])*sy,float(r[2])*sx,float(r[3])*sy]})
   }
   for area in s.get("saveAreas",[]) {
      def folder=to_str(area.get("folder",""))
      if _in_trash(s,folder) || folder=="" { continue }
      def r=area.get("bounds",[])
      if r.len<4 { continue }
      targets=targets.append({"folder":folder,"bounds":[float(r[0])*sx,float(r[1])*sy,float(r[2])*sx,float(r[3])*sy]})
   }
   _=window.set_direct_save_targets(win,targets)
}

fn _frame_state(dict s, any win, int body) {
   s["saveAreas"]=[]
   _=window.set_direct_save_targets(win,[])
   s["rowHits"]=[]
   s["paneHits"]=[]
   s["win"] = win
   s["body"] = body
   s["ctrl"] = window.key_down(win, key.KEY_LEFT_CONTROL) || window.key_down(win, key.KEY_RIGHT_CONTROL)
   s["shift"] = window.key_down(win, key.KEY_LEFT_SHIFT) || window.key_down(win, key.KEY_RIGHT_SHIFT)
   s["alt"] = window.key_down(win, key.KEY_LEFT_ALT) || window.key_down(win, key.KEY_RIGHT_ALT)
   if gui.drag_active("manager-files") {
      def drag = borrow(s.get("drag",{}))
      if drag.get("rows",[]).len==0 { gui.cancel_drag() _clear_drag(s) }
      else {
         if !drag.get("hover") { drag["target"] = "" }
         drag["hover"] = false
         _feedback(s,borrow(drag))
         drag["trash"] = false
      }
   } elif s.get("drag", {}).len > 0 { _clear_drag(s) }
   s["pressed"] = gui.mouse_down() && !s.get("down", false)
   s["down"] = gui.mouse_down()
   s["popup"] = gui.any_popup_open()
   _poll(s)
   actions.poll(s)
   if s.get("deferred") { scans.poll(s) }
   def revision=int(s.get("changeSerial",0))
   if revision!=int(s.get("thumbnailSerial",0)) {
      thumbnails.invalidate(s.get("thumbnails"))
      s["thumbnailSerial"]=revision
   }
}

fn draw(dict s, any win, f64 sw, f64 sh, int fps, int body, int small) {
   def scale = gui.scale()
   _frame_state(s,win,body)
   def p = s.get("preview")
   if actions.reviewing(s) && _quick(p) { _dismiss(s) }
   def bar = _bar_h(s,sw)
   def gap = 3.0 * scale
   if actions.reviewing(s) {
      if s.get("embedded",false) { draw_navigation(s,sw) }
      else { _hide("navigation") }
      _hide("pane0")
      _hide("pane1")
      _hide("transfer")
      _hide("lateral")
      _hide("previewPane")
      def top=s.get("embedded",false) ? bar+gap : 0.0
      actions.draw_review(s,top,sw,max(1.0,sh-top),fixed)
      return
   }
   if _quick(p) { draw_navigation(s,sw) } else { _hide("navigation") _hide("documents") }
   def item=p.get("result")
   def y=bar+gap
   def h=sh-y-(int(s.get("page"))==routes.FILES && !storage_visible(s) ? _banner(s,sw,sh) : 0.0)
   if h<=0.0 { _hide("lateral") return }
   ;; Keep the same sidebar width when switching to diagnostics, even if a
   ;; split or preview preference is temporarily inactive there.
   def want_peek=s.get("peek",false) && s.get("deferred",false)
   def split_before=bool(s.get("dual",false))
   mut placement=panes.manager_layout(sw,scale,split_before,want_peek,s.get("showPlaces",true))
   mut rail=float(placement.get("sidebar"))
   if !_quick(p) || int(s.get("page"))!=routes.FILES || storage_visible(s) {
      _lateral(s,y,max(1.0,rail-gap),h,bool(placement.get("expanded",false)))
   } else { _hide("lateral") }
   ;; A menu action can change the split while drawing the sidebar.
   ;; Publish hit rectangles for the panes that are still visible.
   if split_before!=bool(s.get("dual",false)) {
      placement=panes.manager_layout(sw,scale,s.get("dual",false),s.get("peek",false) && s.get("deferred",false),s.get("showPlaces",true))
      rail=float(placement.get("sidebar"))
   }
   def current=int(s.get("page"))
   def show_peek=current==routes.FILES && !storage_visible(s) && !_quick(p) && placement.get("peek",false)
   if !show_peek {
      _hide("previewPane")
      if p.get("inline", false) && p.get("active") { panel.cancel(s) }
   }
   if current!=routes.FILES || storage_visible(s) || _quick(p) {
      _hide("pane0")
      _hide("pane1")
   }
   if current!=routes.FILES || storage_visible(s) {
      _hide("transfer")
      _hide("quick")
      _hide("fx_panel")
   }
   if current!=routes.SYSTEM { _hide("main") _hide("inspector") _hide("system") }
   if !storage_visible(s) { _hide("storageDevices") _hide("storageAnalysis") }
   if current==routes.SYSTEM {
      #linux {
         tasks.system_draw(y,sw,sh,body,small,rail)
      } #else {
         if gui.begin_window("system","",rail,y,max(1.0,sw-rail),h,fixed) {
            gui.text("System monitoring requires Linux.")
            gui.end_window()
         }
      } #endif
      return
   }
   if storage_visible(s) {
      #linux {
         def tab=panes.current(s,int(s.get("active",0)))
         def result=tasks.storage_draw(y,sw,sh,body,small,to_str(tab.get("dir")),rail)
         if result.get("folder","")!="" {
            _=finder.visit(tab,to_str(result["folder"]))
            _close_storage(s)
         } elif result.get("close",false) { _close_storage(s) }
      } #endif
      return
   }
   if _quick(p) { _quick_look(s, item, y, sw, h) return }
   def dual=placement.get("dual",false)
   def sidebar=rail
   if !dual { _hide(s.get("active") == 0 ? "pane1" : "pane0") }
   def peek_w=float(placement.get("preview_w",0.0))
   def pane_w=float(placement.get("pane_w",sw))
   def second_x=float(placement.get("second_x",sidebar+pane_w+gap))
   ;; Use the last displayed geometry, including compact single-pane fallback.
   s["paneTop"]=y
   s["paneBottom"]=y+h
   s["paneLeft"]=sidebar
   s["paneSplit"]=dual ? second_x : 0.0
   s["paneRight"]=dual ? sw : sidebar+pane_w
   _pane(s, dual ? 0 : s.get("active"), sidebar, y, pane_w, h)
   if dual { _pane(s,1,second_x,y,max(1.0,sw-second_x),h) }
   elif show_peek && !_quick(p) { _preview_pane(s, sw - peek_w, y, peek_w, h) }
   _publish_direct_save(s,win,sw,sh)
}

;; Embedded editor browser. The folder pane is the very same one used by the
;; compatibility Manager renderer, with the editor providing its rectangle.
fn enable_sidebar(dict s) {
   s["sidebar"]=true
   s["showPlaces"]=false
   s["singleClick"]=false
}

fn sidebar_target_action(dict s,str id,str target) bool {
   "Use the shared browser action only after the caller has resolved the exact target."
   if !s.get("sidebar",false) || !commands_ready(s) || gui.any_popup_open() || !_sidebar_browsing(s) { return false }
   if id=="undo-file-op" || id=="redo-file-op" {
      if !ops.supported() { return false }
      def redo=id=="redo-file-op"
      if s.get(redo ? "redo" : "undo",[]).len==0 { return false }
      actions.history(s,redo)
      return actions.busy(s)
   }
   def tab=panes.current(s,int(s.get("active",0)))
   def folder=to_str(tab.get("dir",""))
   if target=="" || !path.is_abs(target) || tab.get("pending",{}).len>0 || _in_trash(s,folder) { return false }
   if id=="new-file" || id=="new-folder" {
      if target!=folder || !fs.is_dir(folder) { return false }
      if id=="new-file" && !ops.supported() { return false }
      _edit(tab,id=="new-file" ? "file" : "folder")
      return true
   }
   def row=finder.selected(tab)
   if row.len<4 || sel.mark_count(tab)!=1 || to_str(row.get(1,""))!=target { return false }
   if id=="rename-file" || id=="rename" {
      _rename(s,tab)
      return tab.get("editing","")=="rename"
   }
   if id=="trash-file" || id=="delete-file" {
      if !ops.supported() { return false }
      return actions.submit(s,"trash",sel.selected_rows(tab))
   }
   false
}

fn sidebar_busy(dict s) bool {
   actions.busy(s) || s.get("queue",{}).len>0
}

fn sidebar_detail(dict s) bool {
   _quick(s.get("preview")) || actions.reviewing(s) || storage_visible(s) || int(s.get("page",0))==routes.SYSTEM || s.get("peek",false)
}

fn sidebar_close_detail(dict s) bool {
   if actions.reviewing(s) { actions.cancel_review(s) return true }
   if _quick(s.get("preview")) { _dismiss(s) return true }
   if s.get("peek",false) { s["peek"]=false panel.cancel(s) return true }
   if storage_visible(s) { _close_storage(s) return true }
   if int(s.get("page",0))==routes.SYSTEM { _change_page(s,routes.FILES) return true }
   false
}

fn sidebar_refresh(dict s,str folder="") {
   if folder!="" { panes.refresh_folder(s,folder) tree.invalidate(s.get("tree"),folder) }
   else {
      for pane in s.get("panes",[]) { for tab in pane.get("tabs",[]) { _=finder.refresh(tab) } }
   }
   thumbnails.invalidate(s.get("thumbnails"))
}

fn sidebar_prepare(dict s,bool visible) {
   panel.prepare(s,sidebar_detail(s))
   thumbnails.prepare(s.get("thumbnails"),visible)
}

fn sidebar_hide(dict s) {
   _hide("pane0") _hide("pane1")
   s["rowHits"]=[] s["paneHits"]=[] s["saveAreas"]=[]
   if s.get("win",0) { _=window.set_direct_save_targets(s.get("win"),[]) }
}

fn draw_sidebar(dict s,any win,list rect,int body,f64 sw,f64 sh) {
   _frame_state(s,win,body)
   if rect.len!=4 || float(rect[2])<=1.0 || float(rect[3])<=1.0 { sidebar_hide(s) return }
   def x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   ;; The editor rail owns one visible folder. The standalone Manager keeps
   ;; all of its tabs and panes; entering the rail never destroys them.
   def side=int(s.get("active",0))
   s["paneTop"]=y s["paneBottom"]=y+h s["paneLeft"]=x s["paneRight"]=x+w s["paneSplit"]=0.0
   _pane(s,side,x,y,w,h)
   _hide(side==0 ? "pane1" : "pane0")
   _publish_direct_save(s,win,sw,sh)
}

fn draw_sidebar_detail(dict s,any win,list rect,f64 sw,f64 sh,int body,int small) {
   def x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def p=s.get("preview")
   def z=gui.scale()
   if !actions.reviewing(s) { _hide("batchRename") }
   if !_quick(p) { _hide("quick") }
   if !s.get("peek",false) { _hide("previewPane") }
   if int(s.get("page",0))!=routes.SYSTEM { _hide("main") _hide("inspector") _hide("system") }
   if !storage_visible(s) { _hide("storageDevices") _hide("storageAnalysis") }
   if w>1.0 && h>1.0 {
      if actions.reviewing(s) { actions.draw_review(s,y,w,h,fixed,x) }
      elif int(s.get("page",0))==routes.SYSTEM {
         #linux { tasks.system_draw(y,x+w,y+h,body,small,x) } #else { if gui.begin_window("system","",x,y,w,h,fixed) { gui.text("System monitoring requires Linux.") gui.end_window() } } #endif
      } elif storage_visible(s) {
         #linux {
            def tab=panes.current(s,int(s.get("active",0)))
            def result=tasks.storage_draw(y,x+w,y+h,body,small,to_str(tab.get("dir")),x)
            if result.get("folder","")!="" { _=finder.visit(tab,to_str(result["folder"])) _close_storage(s) }
            elif result.get("close",false) { _close_storage(s) }
         } #endif
      } elif _quick(p) {
         _asset_viewer(s,x,y,w,h)
      } elif s.get("peek",false) { _preview_pane(s,x,y,w,h) }
   }
   ;; Review, conflict and transfer UI remains visible without replacing the
   ;; editor shell. It uses full width so destructive choices are never clipped.
   _banner(s,sw,sh)
}
