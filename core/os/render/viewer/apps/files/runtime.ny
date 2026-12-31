;; Embeddable Manager workspace. The editor owns the window and event loop.
module core.os.render.viewer.apps.files.runtime(request, dispatch_cli, create, preview, close, event, frame, take_open, take_ascii, take_editor, set_editor_buffers, take_editor_buffer, take_editor_view, suspend, default_zoom, zoom_key, reveal, enable_sidebar, sidebar_busy, sidebar_detail, sidebar_modal, sidebar_close_detail, sidebar_refresh, sidebar_prepare, sidebar_draw, sidebar_hide, sidebar_set_editor_state, sidebar_take_changes, sidebar_target_command, sidebar_can_return, disable_sidebar, sidebar_tool, take_manager, take_input, native_drag, drag_tick)
use core
use core.common as common
use core.str as str
use core.os.fs as fs
use core.os (ticks, getcwd)
use core.os.path as path
use core.os.render.viewer.apps.files.browser.finder as finder
use core.os.render.viewer.apps.files.browser.panes as panes
use core.os.render.viewer.apps.files.browser.selection as sel
use core.os.render.viewer.apps.files.ops.changes as changes
use core.os.render.viewer.apps.files.ops as ops
use core.os.render.viewer.apps.files.system as tasks
use core.os.render.viewer.apps.files.preview.ascii as terminal
use core.os.render.viewer.apps.files.preview.hexview as hexview
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.files.ui as files
use core.os.render.viewer.apps.files.routes as routes
use core.os.render.viewer.apps.files.ui.commands as center
use core.os.render.viewer.apps.editor.input.keychord as chord
use core.os.render.viewer.apps.editor.buffer.documents as documents
use core.os.render.viewer.base.host.runtime as runtime
use core.os.render.viewer.base.host.app as app
use core.os.render.window
use core.os.render.window.consts as key

fn default_zoom() f64 {
   "The studio-wide reset value."
   app.app_default_zoom()
}

fn zoom_key(int k,f64 zoom,f64 dpi) f64 {
   "Shared logical zoom shortcuts."
   app.app_ui_zoom_key(k,zoom,dpi)
}

fn request(list argv) dict {
   "Parse an explicit Manager route in the editor's complete argv. Existing paths win over bare aliases."
   mut int first=1
   ;; Renderer switches may precede the route: `-vk --files DIR` opened DIR as text.
   while ["--","-vk","--vk","-gl","--gl","-auto","--auto","-v","--verbose","-vv"].contains(to_str(argv.get(first,""))) { first+=1 }
   def token = to_str(argv.get(first,""))
   def next = to_str(argv.get(first+1,""))
   mut str root = common.env_trim("NY_MANAGER_ROOT")
   if root == "" { root = "." }
   def out = {"mode":"","command":"","file":"","root":root,"first":first,"frames":0,"snapshot":"","standalone":false}
   if !["--files","--manager","--browse"].contains(token) && (fs.is_file(token) || fs.is_dir(token)) { return out }
   mut str command = token
   if ["--files","files","--manager","manager","file-manager","--browse","browse-files"].contains(token) {
      command="files"
      out["standalone"]=token!="--browse" && token!="browse-files"
   }
   match command {
      "files","storage","system","gtop","postfx","effects","view","img","hexdump" -> {}
      _ -> { return out }
   }
   out["mode"] = "files"
   out["command"] = command
   if command=="postfx" || command=="effects" { out["standalone"]=true }
   if command == "files" || command=="storage" {
      if next == "--help" || next == "-h" { out["command"] = "help" }
      elif next != "" && fs.is_dir(next) { out["root"] = next }
   } elif command=="view" || command=="postfx" || command=="effects" { out["file"]=next }
   ;; Keep the old diagnostic launch controls, but never mistake a view
   ;; operand or directory name for a numeric frame budget.
   if command != "img" && command != "hexdump" {
      mut int budget = common.env_int_clamped("NY_GTOP_FRAMES",0,0,1000000)
      mut int i = first+1
      if command=="view" || command=="postfx" || command=="effects" || ((command=="files" || command=="storage") && next!="" && fs.is_dir(next)) { i+=1 }
      while i < argv.len {
         def arg = to_str(argv.get(i,""))
         def n = str.atoi(arg)
         if n>0 && to_str(n)==arg { budget=n break }
         i += 1
      }
      out["frames"] = budget
      out["snapshot"] = common.env_trim("NY_GTOP_SNAPSHOT")
   }
   out
}

fn dispatch_cli(dict req, list argv) int {
   "Handle terminal-only Manager commands without a window or process exit; -1 selects normal GUI startup."
   if req.get("mode","") != "files" { return -1 }
   def command = to_str(req.get("command",""))
   def first = int(req.get("first",1))
   if command == "img" { return terminal.run_image(slice(argv, first, argv.len)) }
   if command == "hexdump" { return hexview.run_hex(slice(argv, first, argv.len)) }
   if command == "help" {
      print("editor --files [DIRECTORY] | files | manager    (standalone file manager)")
      print("editor --browse [DIRECTORY] | browse-files    (integrated editor sidebar)")
      print("editor storage [DIRECTORY] | system    (in the editor detail area)")
      print("editor view FILE    (image, text or binary preview)")
      print("editor img [options] IMAGE    (img --help for modes and colors)")
      print("editor hexdump [-n N] [-s N] [-w N] FILE")
      return 0
   }
   if (command=="view" || command=="postfx" || command=="effects") && req.get("file","")=="" { eprint("usage: editor view FILE") return 2 }
   #linux { if tasks.system_probes(false) { return 0 } } #endif
   -1
}

fn create(dict req, bool background=true) dict {
   "Persistent workspace state. Renderer fonts and preview uploads are allocated only on a host frame."
   def command = to_str(req.get("command","files"))
   def file=to_str(req.get("file",""))
   def root=(command=="view" || command=="postfx" || command=="effects") && fs.is_file(file) ?
   path.dirname(path.normalize(path.is_abs(file) ? file : path.join(getcwd(),file))) : to_str(req.get("root","."))
   def s = files.create(root, background)
   s["embedded"] = true
   s["drag"]=dict(32)
   s["nativeDrag"]=false
   s["dragHeld"]=false
   s["page"]=routes.page_for(command)
   if command=="storage" { files.open_storage(s,to_str(req.get("root","."))) }
   elif int(s.get("page",0))==routes.SYSTEM {
      def scan=common.env_trim("NY_GTOP_SCAN")
      def legacy=common.env_int_clamped("NY_GTOP_PAGE",0,0,8)
      if scan!="" || legacy==2 || legacy==6 { files.open_storage(s,scan!="" ? scan : to_str(req.get("root","."))) }
   }
   elif command=="view" || command=="postfx" || command=="effects" { files.open_preview(s,to_str(req.get("file","")),false,false,command!="view") }
   {"state":s,"fonts":[],"scale":0.0,"zoom":app.app_preferred_zoom(),"active":false,"closed":false}
}

fn preview(dict host,str file) {
   files.open_preview(host.get("state"),file)
}

fn reveal(dict host,str file) { files.reveal_document(host.get("state"),file) }

fn _dpi(any win, f64 height) f64 {
   app.app_dpi_scale_from_env_or_metrics(window.get_window_content_scale(win).get(0,1.0),height)
}

fn _fonts(dict host, any win, f64 height) bool {
   def f64 zoom=app.app_preferred_zoom()
   host["zoom"]=zoom
   def target=app.app_effective_scale(_dpi(win,height),zoom)
   mut list fonts = host.get("fonts",[])
   if fonts.len != 2 || target != float(host.get("scale",0.0)) {
      ;; studio_fonts uses FONT_FILTER_DEFAULT; the code editor uses
      ;; FONT_FILTER_LINEAR. The renderer caches by path/size/filter, so
      ;; these are distinct handles even at the same effective size.
      def pair = runtime.studio_fonts(["etc/assets/fonts/jetbrains.ttf","etc/assets/fonts/maplemono.ttf"],target)
      if pair.len == 2 {
         _ = runtime.retire_fonts(fonts,pair)
         host["fonts"] = pair
         host["scale"] = target
         fonts = pair
      }
   }
   if fonts.len != 2 { return false }
   ;; The code workspace may have rebound the same global toolkit since
   ;; this host's last frame, even when its logical zoom has not changed.
   gui.set_dense(true)
   gui.set_enabled(true)
   gui.set_scale(float(host.get("scale")))
   gui.set_fonts(int(fonts[0]),int(fonts[0]),int(fonts[1]))
   true
}

fn _outside(any win, any data) bool {
   def extent = window.size(win)
   def x = float(data.get("x",0.0)), y = float(data.get("y",0.0))
   x < 0.0 || y < 0.0 || x >= float(extent.get(0)) || y >= float(extent.get(1))
}

fn native_drag(dict host) bool {
   host.get("state",{}).get("nativeDrag",false)
}

fn _finish_native_drag(dict state) {
   state["nativeDrag"]=false
   state["dragHeld"]=false
   if is_dict(state.get("drag")) { _=dict_clear(state.get("drag")) }
   state["down"]=false
   state["pressed"]=false
   gui.cancel_drag()
   gui.finish_suppressed_primary()
}

fn drag_tick(dict host,any win) {
   ;; Native releases are not always delivered back to the source (Wayland,
   ;; OLE). Poll only an outstanding native gesture, never synthesize clicks.
   def state=host.get("state",{})
   if native_drag(host) {
      if !window.mouse_down(win,0) { _finish_native_drag(state) }
      return
   }
   if gui.drag_active("manager-files") && gui.mouse_down() {
      def pos=window.cursor_pos(win)
      if _outside(win,{"x":pos.get(0,0.0),"y":pos.get(1,0.0)}) { _=files.drag_out(state,win) }
   }
}

fn event(dict host, any win, int typ, any data, f64 sw, f64 sh) bool {
   "Consume the active Files workspace's events. The editor handles global workspace navigation first."
   if host.get("closed",false) { return true }
   def state = host.get("state")
   ;; Wayland and other native backends may use a null leave/focus payload.
   if !is_dict(data) {
      if typ==key.EVENT_MOUSE_LEAVE || typ==key.EVENT_FOCUS_OUT { data={} }
      else { return true }
   }
   if typ==key.EVENT_FOCUS_OUT {
      state["dragHeld"]=false
      if native_drag(host) { _finish_native_drag(state) }
      elif is_dict(state.get("drag")) { _=dict_clear(state.get("drag")) }
      _=gui.feed_event(typ,data)
      return true
   }
   if native_drag(host) {
      def primary=int(data.get("button",-1))==0
      if typ==key.EVENT_MOUSE_BUTTON_RELEASED && primary { _finish_native_drag(state) return true }
      if typ==key.EVENT_MOUSE_BUTTON_PRESSED && primary {
         ;; A new physical press is a new gesture even if the native drag
         ;; completed without delivering a release to the application.
         _finish_native_drag(state)
      } elif [key.EVENT_MOUSE_POS_CHANGED,key.EVENT_MOUSE_LEAVE,key.EVENT_MOUSE_ENTER,key.EVENT_MOUSE_SCROLL,
         key.EVENT_MOUSE_BUTTON_PRESSED,key.EVENT_MOUSE_BUTTON_RELEASED].contains(typ) { return true }
   }
   ;; The Wayland button query only describes the focused surface; it can
   ;; lag the implicit pointer grab. Actual press/release events own this
   ;; gesture, and the backend validates the initiating native serial.
   if int(data.get("button",-1))==0 {
      if typ==key.EVENT_MOUSE_BUTTON_PRESSED { state["dragHeld"]=true }
      elif typ==key.EVENT_MOUSE_BUTTON_RELEASED { state["dragHeld"]=false }
   }
   if host.get("targetCommand",{}).len>0 {
      if typ==key.EVENT_KEY_PRESSED && int(data.get("key",0))==key.KEY_ESCAPE {
         host["targetCommand"]={}
         gui.toast("File action canceled.")
      }
      return true
   }
   if center.visible(state) {
      if !center.event(state,typ,data) { _=gui.feed_event(typ,data) }
      def action=center.take(state)
      _center_action(host,win,action)
      return true
   }
   if typ==key.EVENT_KEY_PRESSED && !gui.any_popup_open() && files.commands_ready(state) {
      if int(data.get("key",0))==key.KEY_F10 && (int(data.get("mods",0)) & key.MOD_SHIFT)!=0 && int(state.get("page",0))==routes.FILES && !files.storage_visible(state) {
         _=gui.feed_event(typ,{"key":key.KEY_MENU,"mods":0})
         return true
      }
      def ch=chord.event_chord(data)
      if ch=="C-Shift-g" && !gui.editing_text() {
         _center_action(host,win,"workspace-scene")
         return true
      }
      if ch=="M-x" || ch=="C-Shift-p" || ch=="C-SPC" {
         center.open(state,ch=="C-SPC" ? "leader" : "commands")
         state["commandSkipChar"]=int(data.get("key",0))
         return true
      }
   }
   if !state.get("sidebar",false) && typ==key.EVENT_KEY_PRESSED && !gui.editing_text() && !gui.any_popup_open() &&
   (int(data.get("mods",data.get("mod",0))) & key.MOD_CONTROL)!=0 {
      def f64 current=app.app_preferred_zoom()
      def f64 next=zoom_key(int(data.get("key",0)),current,_dpi(win,sh))
      if next>0.0 {
         if next!=current { _=app.app_set_ui_zoom(next) }
         host["zoom"]=next
         return true
      }
   }
   if int(state.get("page"))==routes.SYSTEM {
      if typ==key.EVENT_KEY_PRESSED && [key.KEY_F3,key.KEY_F9].contains(int(data.get("key",0))) && !gui.any_popup_open() {
         files.open_storage(state)
         return true
      }
      tasks.system_input(typ,data)
   } elif files.storage_visible(state) && tasks.storage_input(typ,data) { return true }
   def outside = typ == key.EVENT_MOUSE_LEAVE || (typ == key.EVENT_MOUSE_POS_CHANGED && gui.drag_active("manager-files") && _outside(win,data))
   if typ == key.EVENT_DATA_DROP { _ = files.external_drop(state,data) }
   elif outside && files.drag_out(state,win) { }
   elif files.pointer_event(state,win,typ,data) { }
   elif typ == key.EVENT_KEY_PRESSED && files.event(state,win,data) { }
   else { _ = gui.feed_event(typ,data) }
   true
}

fn frame(dict host, any win, f64 sw, f64 sh, int fps) bool {
   "Present one Manager frame on the editor's existing window. No window creation, event polling or independent loop."
   if host.get("closed",false) || sw <= 0.0 || sh <= 0.0 { return false }
   if !_fonts(host,win,sh) { return false }
   host["active"] = true
   def state = host.get("state")
   def fonts = host.get("fonts")
   def body = int(fonts[0]), small = int(fonts[1])
   gui.prepare_input(win,sw,sh)
   files.prepare_assets(state)
   if !gfx.begin_frame_clear(gui.theme_color("window")) { return false }
   gfx.set_ortho_2d(0.0,sw,sh,0.0)
   files.draw_preview_backdrop(state,sw,sh)
   gui.begin_frame(0,body,sw,sh)
   gui.begin_disabled(center.visible(state))
   files.draw(state,win,sw,sh,fps,body,small)
   gui.end_disabled()
   center.draw(state,sw,sh)
   def action=center.take(state)
   _center_action(host,win,action)
   gui.end_frame()
   def ok=gfx.end_frame()
   ;; The press and outside motion may precede the draw that arms the source.
   ;; Handoff after rendering so a blocking native loop never owns a frame.
   drag_tick(host,win)
   ok
}

fn take_open(dict host) str {
   "Consume a request to open a file using the editor's existing buffer session."
   def s = host.get("state",{})
   def file = to_str(s.get("openRequest",""))
   s["openRequest"] = ""
   file
}

fn take_ascii(dict host) str {
   def s=host.get("state")
   def text=to_str(s.get("asciiRequest",""))
   s["asciiRequest"]=""
   text
}

fn take_editor(dict host) bool {
   "Consume the navigation button's request to return to the code workspace."
   def s = host.get("state",{})
   def requested = bool(s.get("editorRequest",false))
   s["editorRequest"] = false
   requested
}

fn set_editor_buffers(dict host,list buffers,int active,str project_root="") {
   def s=host.get("state")
   def list raw=host.get("editorRaw",[])
   def list items=s.get("editorDocuments",{}).get("items",[])
   mut bool same=bool(host.get("editorDocsValid",false)) && raw.len==buffers.len*7 &&
   items.len==buffers.len && int(s.get("editorActive",-1))==active &&
   to_str(s.get("editorProject",""))==project_root
   mut int bi=0
   while same && bi<buffers.len {
      def b=buffers[bi]
      def int o=bi*7
      same=to_str(b.get("name","buffer"))==to_str(raw[o]) &&
      to_str(b.get("path",""))==to_str(raw[o+1]) &&
      to_str(b.get("source_path",""))==to_str(raw[o+2]) &&
      to_str(b.get("kind",""))==to_str(raw[o+3]) &&
      bool(b.get("dirty",false))==bool(raw[o+4]) &&
      bool(b.get("readonly",false))==bool(raw[o+5]) &&
      bool(b.get("dir",false))==bool(raw[o+6])
      bi+=1
   }
   if same { return }
   s["editorDocuments"]=documents.snapshot(buffers)
   s["editorActive"]=active
   s["editorProject"]=project_root
   s["editorDocsRev"]=int(s.get("editorDocsRev",0))+1
   mut list next_raw=[]
   for b in buffers {
      next_raw=next_raw.append(to_str(b.get("name","buffer")))
      next_raw=next_raw.append(to_str(b.get("path","")))
      next_raw=next_raw.append(to_str(b.get("source_path","")))
      next_raw=next_raw.append(to_str(b.get("kind","")))
      next_raw=next_raw.append(bool(b.get("dirty",false)))
      next_raw=next_raw.append(bool(b.get("readonly",false)))
      next_raw=next_raw.append(bool(b.get("dir",false)))
   }
   host["editorRaw"]=next_raw
   host["editorDocsValid"]=true
}

fn enable_sidebar(dict host) {
   def s=host.get("state")
   if s.get("sidebar",false) { return }
   host["managerPrefs"]={"showPlaces":bool(s.get("showPlaces",true)),"singleClick":bool(s.get("singleClick",false)),"dual":bool(s.get("dual",false))}
   s["dual"]=false
   files.enable_sidebar(s)
}

fn disable_sidebar(dict host) {
   def s=host.get("state")
   if !s.get("sidebar",false) { return }
   sidebar_hide(host)
   def prefs=host.get("managerPrefs",{})
   s["sidebar"]=false
   s["showPlaces"]=bool(prefs.get("showPlaces",true))
   s["singleClick"]=bool(prefs.get("singleClick",false))
   s["dual"]=bool(prefs.get("dual",false))
}

fn take_manager(dict host) bool {
   def requested=bool(host.get("managerRequest",false))
   host["managerRequest"]=false
   requested
}

fn take_input(dict host) bool {
   def requested=bool(host.get("inputRequest",false))
   host["inputRequest"]=false
   requested
}

fn sidebar_tool(dict host,any win,str id) bool {
   def s=host.get("state")
   if sidebar_busy(host) || !files.commands_ready(s) { return false }
   if id=="disk-usage" {
      if !ops.supported() { return false }
      _=files.sidebar_close_detail(s)
      files.open_storage(s)
      return files.storage_visible(s)
   }
   if id=="browse-files" {
      _=files.sidebar_close_detail(s)
      files.run_command(s,win,"files")
      return true
   }
   def page={"system-processes":"processes","system-performance":"performance","system-network":"network"}.get(id,"")
   if page=="" { return false }
   _=files.sidebar_close_detail(s)
   files.run_command(s,win,"system")
   files.run_command(s,win,page)
   int(s.get("page",routes.FILES))==routes.SYSTEM
}

fn _center_action(dict host,any win,str id) {
   if id=="" { return }
   if id=="workspace-input" && host.get("state").get("sidebar",false) {
      if sidebar_can_return(host) { host["inputRequest"]=true }
      else { gui.toast("Finish the current file action first.",true) }
      return
   }
   if id=="file-manager" && host.get("state").get("sidebar",false) {
      if sidebar_can_return(host) { host["managerRequest"]=true }
      else { gui.toast("Finish the current file action first.",true) }
      return
   }
   if ["system-processes","system-performance","system-network","disk-usage"].contains(id) {
      _=sidebar_tool(host,win,id)
      return
   }
   files.run_command(host.get("state"),win,id)
}

fn sidebar_busy(dict host) bool { files.sidebar_busy(host.get("state")) || host.get("targetCommand",{}).len>0 }

fn sidebar_detail(dict host) bool { files.sidebar_detail(host.get("state")) }

fn sidebar_modal(dict host) bool { center.visible(host.get("state")) }

fn sidebar_can_return(dict host) bool { host.len>0 && !sidebar_busy(host) && !native_drag(host) && !sidebar_modal(host) && !gui.any_popup_open() && files.commands_ready(host.get("state")) }

fn sidebar_close_detail(dict host) bool { files.sidebar_close_detail(host.get("state")) }

fn sidebar_set_editor_state(dict host,dict st,str root) {
   def s=host.get("state")
   s["editorState"]=st
   set_editor_buffers(host,st.get("buffers",[]),int(st.get("active",0)),root)
}

fn sidebar_take_changes(dict host) dict {
   def s=host.get("state")
   def serial=int(s.get("changeSerial",0))
   if sidebar_busy(host) || serial==int(host.get("editorSerial",0)) { return {} }
   host["editorSerial"]=serial
   def before=s.get("editorBefore")
   s["editorBefore"]=nil
   is_dict(before) ? {"before":before} : {}
}

fn sidebar_target_command(dict host,any win,str id,str target="") bool {
   "Queue one explicit editor file action on the same browser and file history."
   def s=host.get("state")
   if sidebar_busy(host) || !files.commands_ready(s) { return false }
   if ["undo-file-op","redo-file-op"].contains(id) {
      _=files.sidebar_close_detail(s)
      files.run_command(s,win,"files")
      return files.sidebar_target_action(s,id,"")
   }
   if !["new-file","rename-file","trash-file"].contains(id) || !path.is_abs(target) || !ops.supported() { return false }
   def folder=id=="new-file" ? target : path.dirname(target)
   if !fs.is_dir(folder) { return false }
   def identity=changes.identity(target)
   if identity=="" { return false }
   _=files.sidebar_close_detail(s)
   files.run_command(s,win,"files")
   def side=int(s.get("active",0))
   def pane=s.get("panes")[side]
   def tab=panes.current(s,side)
   if tab.get("dir")!=folder || tab.get("pending",{}).len>0 {
      if !finder.visit(tab,folder) { return false }
   }
   if id!="new-file" {
      tab["query"]=""
      if str.startswith(path.basename(target),".") { tab["hidden"]=true }
      tab["dirty"]=true
      tab["revealFile"]=target
   }
   host["targetCommand"]={"id":id,"path":target,"folder":folder,"identity":identity,"side":side,
      "index":int(pane.get("index",0)),"serial":int(tab.get("serial",0)),"expires":ticks()+10000000000}
   true
}

fn _poll_target_command(dict host) {
   def job=host.get("targetCommand",{})
   if job.len==0 { return }
   def s=host.get("state")
   def side=int(job.get("side",-1))
   if side!=int(s.get("active",0)) || side<0 || side>=s.get("panes",[]).len {
      host["targetCommand"]={} gui.toast("File action canceled: folder changed.",true) return
   }
   def pane=s.get("panes")[side]
   def tab=panes.current(s,side)
   if int(pane.get("index",0))!=int(job.get("index",0)) || int(tab.get("serial",0))!=int(job.get("serial",0)) || ticks()>int(job.get("expires",0)) {
      host["targetCommand"]={} gui.toast("File action canceled: folder changed or timed out.",true) return
   }
   if tab.get("pending",{}).len>0 { return }
   def target=to_str(job.get("path",""))
   def id=to_str(job.get("id",""))
   if tab.get("dir","")!=job.get("folder","") || changes.identity(target)!=job.get("identity","") {
      host["targetCommand"]={} gui.toast("File action canceled: target changed.",true) return
   }
   if id!="new-file" {
      if tab.get("revealFile","")!="" { return }
      def rows=sel.selected_rows(tab)
      if rows.len!=1 || rows[0][1]!=target { host["targetCommand"]={} gui.toast("File action canceled: target not selected.",true) return }
   }
   host["targetCommand"]={}
   if !files.sidebar_target_action(s,id,target) { gui.toast("File action is not available for this target.",true) }
}

fn sidebar_refresh(dict host,str folder="") { files.sidebar_refresh(host.get("state"),folder) }

fn sidebar_hide(dict host) {
   files.clear_chrome(host.get("state"))
   files.sidebar_hide(host.get("state"))
}

fn sidebar_prepare(dict host,bool visible) {
   ;; Called on the renderer owner before recording its frame.
   files.sidebar_prepare(host.get("state"),visible)
}

fn sidebar_draw(dict host,any win,list rail,list detail,int body,int small,f64 sw,f64 sh,list rail_clip=[],bool rail_interactive=true) {
   ;; Only the moving folder browser is clipped to the revealed rail.
   ;; The detail area, transfer banners and command palette belong to the
   ;; entire editor. Keeping them inside the rail scissor erases their
   ;; contents and prevents use when the sidebar is hidden.
   host["active"]=true
   def s=host.get("state")
   def modal=center.visible(s)
   gui.begin_disabled(modal || !rail_interactive)
   if rail_clip.len==4 { gui.push_clip_rect(rail_clip) }
   files.draw_sidebar(s,win,rail,body,sw,sh)
   if rail.len==4 && float(rail[2])>1.0 && float(rail[3])>1.0 && rail_interactive { _poll_target_command(host) }
   if rail_clip.len==4 { gui.pop_clip_rect() }
   gui.end_disabled()
   gui.begin_disabled(modal)
   files.draw_sidebar_detail(s,win,detail,sw,sh,body,small)
   gui.end_disabled()
   center.draw(s,sw,sh)
   def action=center.take(s)
   _center_action(host,win,action)
}

fn take_editor_buffer(dict host) int {
   def s=host.get("state")
   def idx=int(s.get("editorBufferRequest",-1))
   s["editorBufferRequest"]=-1
   idx
}

fn take_editor_view(dict host) str {
   def s=host.get("state")
   def mode=to_str(s.get("editorViewRequest",""))
   s["editorViewRequest"]=""
   mode
}

fn suspend(dict host) bool {
   "Leave Files only when no modal or mutating transfer is outstanding; preserve folder and preview state."
   if host.get("closed",false) || !host.get("active",false) { return true }
   if native_drag(host) { gui.toast("Finish or cancel the drag first.",true) return false }
   if !files.suspend(host.get("state")) { return false }
   host["active"] = false
   true
}

fn close(dict host) {
   "Release owned state and fonts without closing the editor's window or renderer."
   if host.get("closed",false) { return }
   def s = host.get("state",{})
   if host.get("active",false) { files.clear_chrome(s) gui.set_fonts(0,0,0) }
   files.close(s)
   _ = runtime.retire_fonts(host.get("fonts",[]),[])
   host["fonts"] = []
   host["active"] = false
   host["closed"] = true
}
