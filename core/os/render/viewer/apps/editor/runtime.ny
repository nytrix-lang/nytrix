;; Keywords: editor runtime window render interaction session
;; Single-session editor application. The launcher calls run(); importing it
;; never starts a window, opens a buffer, or launches LSP/DAP/terminal.
module core.os.render.viewer.apps.editor.runtime(run)
use core.os.render.backend.vk.effects.dof as dof
use core.os.render.backend.vk.effects.fxaa as scene_fxaa
use core.os.hot as hot
use core.os.render.viewer.engine.live as live
use core
use core.common as common
use core.str as str
use core.math (max, min, ceil)
use core.math.encoding.base as b64
use core.encoding as encoding
use core.os (exit, file_exists, file_read, file_write, file_remove, ticks, msleep, getcwd)
use core.os.fixture (ready as fixture_ready)
use core.os.args as cli
use core.os.fs as osfs
use core.os.path as ospath
use core.os.thread (thread_spawn, thread_join, mutex_new, mutex_lock, mutex_unlock, mutex_free)
use core.os.render.window.consts as key
use core.os.render as gfx
use core.os.render.viewer.graphics.assets.catalog as assets
use core.os.render.viewer.base.shared (color_u32 as _pack, color_component as _color_at)
use core.os.render.viewer.base.diagnostics.probe as ui_diag
use core.os.render.viewer.base.host.trace as ui_trace
use core.os.render.viewer.base.diagnostics.dump as ui_dump
use core.os.render.viewer.base.host.reuse as ui_reuse
use core.os.render.viewer.base.host.batch as ui_batch
use core.os.render.viewer.apps.editor as ed
use core.os.render.viewer.apps.editor.ui.geom as tab_geom
use core.os.render.viewer.apps.editor.ui.chrome as chrome
use core.os.render.viewer.apps.editor.buffer.documents as documents
use core.os.render.viewer.apps.editor.buffer.ring as kills
use core.os.render.viewer.apps.files.browser.finder as finder
use core.os.render.viewer.apps.editor.input.commands as cmd
use core.os.render.viewer.apps.editor.ui.colorpicker as colorpicker
use core.os.render.viewer.apps.editor.tools.diff as eddiff
use core.os.render.viewer.apps.editor.tools.find as find
use core.os.render.viewer.apps.editor.buffer.history as history
use core.os.render.viewer.apps.editor.input.interaction as interact
use core.os.render.viewer.apps.editor.input.keychord as chord
use core.os.render.viewer.apps.editor.tools.lsp as lsp
use core.os.render.viewer.apps.editor.tools.dap as dap
use core.os.render.viewer.apps.editor.preview.markdown as md
use core.os.render.viewer.apps.editor.preview.shader as shader_view
use core.os.render.viewer.apps.editor.project.files as workspace_files
use core.os.render.viewer.apps.editor.ui.outline as outline
use core.os.render.viewer.apps.editor.ui.palette as pal
use core.os.render.viewer.apps.editor.project as project
use core.os.render.viewer.apps.editor.ui.prompt as prompt
use core.os.render.viewer.apps.editor.tools.runner as runner
use core.os.render.viewer.apps.editor.buffer.session as session
use core.os.render.viewer.apps.editor.tools.terminal as termpane
use core.os.render.viewer.apps.editor.tools as tools
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.base.host.runtime as ui_runtime
use core.os.render.viewer.base.host.app as ui_app
use core.os.render.viewer.interface.toolkit.widgets
use core.os.render.window
use core.math.parse.img.svg as svg_img
use core.math.parse.syntax
use core.os.render.viewer.interface.toolkit.theme as appearance
use core.os.render.viewer.apps.editor.launch as launch
use core.os.render.viewer.apps.editor.ui.modeline as modeline
use core.os.render.viewer.apps.editor.ui.inspector as inspector
use core.os.render.viewer.apps.files.ui.frames as display_frames
use core.os.render.viewer.engine.ui.relaunch as relaunch
use core.os.render.window.platform.api (ACTION_REPEAT)
use core.os.render.viewer.apps.files.runtime as files_workspace
use core.os.render.viewer.interface.events.input as input_view
use core.os.render.viewer.apps.editor.player as sound_player
use core.os.render.viewer.apps.editor.studio as studio
use core.os.render.viewer.base.boot as boot_view
use core.os.render.viewer.engine.game as boot_game
use core.os.render.viewer.engine.runtime as scene_view

mut int START_W = 0
mut int START_H = 0
mut int START_FLAGS = 0
mut str EDITOR_PRESENT_MODE = ""
mut f64 UI_DENSITY = 0.0
mut int FONT_TITLE_SIZE = 0
mut int FONT_BODY_SIZE = 0
mut int FONT_SMALL_SIZE = 0
mut int FONT_MODELINE_SIZE = 0
mut f64 TOP_H = 0.0

;; Editor-specific font defaults describe the shared 85% baseline. Layout
;; and input use one framebuffer scale, independent of temporary workspaces.
mut f64 _code_scale = 0.85
mut f64 _code_ratio = 1.0
mut f64 _code_dpi = 1.0
mut f64 _code_line_h = 22.0
mut f64 _code_status_h = 27.0
mut f64 _code_top_h = 24.6

fn _ui_px(f64 value) f64 { value*_code_ratio }

fn _line_h() f64 { _code_line_h }

fn _status_h() f64 { _code_status_h }

fn _top_h() f64 { _code_top_h }

fn _code_visible_rows(f64 edit_h) int { max(1,int((edit_h-_ui_px(12.0))/_line_h())) }

fn _code_row_at(dict lay,f64 y,int scroll) int {
   int((y-float(lay.get("edit_y",0.0))-_ui_px(6.0))/_line_h())+scroll
}

fn _code_tree_visible(f64 h) int { project.visible_count(h/_code_ratio) }

fn _code_tree_y(f64 y,int i) f64 { y+_ui_px(project.row_y(0.0,i)) }

fn _code_tree_at(f64 px,f64 py,f64 pw,f64 ph,f64 x,f64 y,int n) int {
   project.row_at(0.0,0.0,pw/_code_ratio,ph/_code_ratio,(x-px)/_code_ratio,(y-py)/_code_ratio,n)
}

fn _code_outline_y(f64 y,int i) f64 { y+_ui_px(outline.row_y(0.0,i)) }

fn _code_outline_at(f64 px,f64 py,f64 pw,f64 ph,f64 x,f64 y,int n) int {
   outline.row_at(0.0,0.0,pw/_code_ratio,ph/_code_ratio,(x-px)/_code_ratio,(y-py)/_code_ratio,n)
}

def UI_FONT_CANDIDATES = borrow([
      "etc/assets/fonts/jetbrains.ttf",
      "etc/assets/fonts/maplemono.ttf",
      "/usr/share/fonts/TTF/JetBrainsMonoNerdFontMono-Regular.ttf",
      "/usr/share/fonts/TTF/JetBrainsMonoNLNerdFontMono-Regular.ttf",
      "/usr/share/fonts/OTF/FiraMonoNerdFontMono-Regular.otf",
      "/usr/share/fonts/TTF/MesloLGSNerdFontMono-Regular.ttf",
      "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
      "etc/assets/fonts/monocraft.ttf",
   ])
def CHROME_FONT_CANDIDATES = borrow([
      "/usr/share/fonts/Adwaita/AdwaitaSans-Regular.ttf",
      "/usr/share/fonts/TTF/DejaVuSans.ttf",
      "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
      "etc/assets/fonts/jetbrains.ttf",
   ])
def TITLE_FONT_CANDIDATES = borrow([
      "etc/assets/fonts/jetbrains.ttf",
      "etc/assets/fonts/maplemono.ttf",
      "/usr/share/fonts/TTF/JetBrainsMonoNerdFontMono-Regular.ttf",
      "etc/assets/fonts/monocraft.ttf",
   ])
def MODELINE_FONT_CANDIDATES = borrow([
      "etc/assets/fonts/jetbrains.ttf",
      "/usr/share/fonts/TTF/JetBrainsMonoNerdFontMono-Regular.ttf",
      "/usr/share/fonts/TTF/JetBrainsMonoNLNerdFontMono-Regular.ttf",
      "/usr/share/fonts/TTF/MesloLGSNerdFontMono-Regular.ttf",
      "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
      "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
   ])
def RAIL_MIN_W = 38.0
def EDIT_MIN_W = 56.0
def DOCK_MIN_H = 34.0
def EDIT_MIN_H = 28.0
def PANE_MAX = 4096.0
def int RENDER_BACKEND_MOCK = int(gfx.BACKEND_MOCK)

struct EditorState { dict data }

mut EditorState editor_state = EditorState(borrow(dict(0)))

;; Mutable borrowed view: keeps writes visible to the record owner across calls.
mut dict _editor_values = borrow(dict(0))
mut dict _rail_transition={}, _dock_transition={}, _inspector_transition={}
mut f64 _rail_motion=1.0, _dock_motion=0.0, _inspector_motion=0.0
mut bool _panel_motion_ready=false
mut bool _terminal_closing=false

fn _panel_snap() bool {
   ui_dump.env_truthy_cached("NY_UI_REDUCED_MOTION") ||
   ui_dump.env_truthy_cached("NY_UI_HEADLESS") || ui_dump.env_truthy_cached("NYTRIX_UI_REPLAY")
}

fn _rail_moving() bool { chrome.panel_motion_busy(_rail_transition) }

fn _dock_moving() bool { chrome.panel_motion_busy(_dock_transition) }

fn _inspector_moving() bool { chrome.panel_motion_busy(_inspector_transition) }

fn _panels_moving() bool { _rail_moving() || _dock_moving() || _inspector_moving() }

fn _terminal_open() bool { !_terminal_closing && termpane.is_open(_editor_get("term_state")) }

fn _terminal_finish_close() {
   _editor_values["term_state"]=termpane.dismiss(_editor_get("term_state"))
   _terminal_closing=false
}

fn _terminal_reopen() { _terminal_closing=false }

fn _terminal_dismiss_animated() {
   if !termpane.is_open(_editor_get("term_state")) || _panel_snap() || !_panel_motion_ready || _dock_motion<=0.0 {
      _terminal_finish_close()
      return
   }
   ;; Keep the last grid alive only through the exit slide. Logical focus
   ;; and input are released immediately; a rapid reopen can reverse it.
   def term=_editor_get("term_state")
   if termpane.pointer_dragging(term) {
      def released=termpane.handle_event(term,window.EVENT_MOUSE_BUTTON_RELEASED,
         {"button":0,"x":-1.0,"y":-1.0,"mod":0})
      _editor_values["term_state"]=released.get(0,term)
   }
   _editor_get("term_state")["focus"]=false
   _editor_get("st")["drag_terminal"]=false
   _terminal_closing=true
   _request_full_redraw(2)
}

fn _terminal_close_tab_animated(int index=-1) {
   def term=_editor_get("term_state")
   def n=termpane.tab_count(term)
   if n<=1 && (index<0 || index==0) { _terminal_dismiss_animated() }
   else { _editor_values["term_state"]=termpane.close_tab(term,index) }
}

fn _panel_motion_tick(int now_ns) bool {
   def st=_editor_get("st")
   def rail=bool(st.get("show_hierarchy",true)) ? 1.0 : 0.0
   def dock=_terminal_open() ? 1.0 : 0.0
   def inspect=bool(_editor_get("perf_visible")) ? 1.0 : 0.0
   def snap=!_panel_motion_ready || _panel_snap()
   def old_rail=_rail_motion,old_dock=_dock_motion,old_inspector=_inspector_motion
   _rail_motion=chrome.panel_motion(_rail_transition,rail,now_ns,snap || bool(st.get("drag_divider",false)),50000000)
   _dock_motion=chrome.panel_motion(_dock_transition,dock,now_ns,snap || bool(st.get("drag_terminal",false)),50000000)
   _inspector_motion=chrome.panel_motion(_inspector_transition,inspect,now_ns,snap,50000000)
   if _terminal_closing && _dock_motion<=0.0 { _terminal_finish_close() }
   ;; Include the settled endpoint in the redraw. Idle reuse can resume
   ;; as soon as the last full layout has actually been presented.
   def changed=old_rail!=_rail_motion || old_dock!=_dock_motion || old_inspector!=_inspector_motion
   if changed || _panels_moving() { _request_full_redraw(2) }
   _panel_motion_ready=true
   changed
}

fn _editor_shell_layout(f64 sw,f64 sh,dict st) dict {
   chrome.shell_layout(sw,sh,float(st.get("rail_w",250.0)),bool(st.get("show_titlebar",true)) ? _top_h() : 0.0,
      bool(st.get("show_status",true)) ? _status_h() : 0.0,_rail_motion)
}

fn _rail_draw_layout(dict lay) dict {
   def width=float(lay.get("rail_w",0.0)),full=float(lay.get("rail_full_w",width))
   if full<=width+0.5 { return lay }
   mut out=dict(lay.len+2)
   for k in lay.keys() { out[k]=lay[k] }
   out["rail_x"]=float(lay.get("rail_draw_x",width-full))
   out["rail_w"]=full
   out
}

fn _editor_get(str name) any { borrow(_editor_values.get(name, nil)) }
mut _render_mutex = 0
mut _render_packet = []
mut _retire_after_frame = []
mut _retire_keep = []
mut _render_packet_ready = false
mut _render_busy = false
mut _render_stopping = false
mut _render_last_result = 0
mut _render_thread_handle = 0
mut _render_started = false
mut _render_start_ok = false

;; These immutable packets own their packed geometry. A frame only borrows
;; them; replacing or freeing one requires draining the render worker first.
mut _tree_draw_key = ""
mut _tree_draw_group = []
mut _outline_draw_key = ""
mut _outline_draw_group = []

fn _retire_editor_fonts() {
   if _retire_after_frame.len == 0 { return }
   _ = ui_runtime.retire_fonts(_retire_after_frame, _retire_keep)
   _retire_after_frame = []
   _retire_keep = []
}

fn _editor_render_worker(any win) int {
   def started_ok = gfx.get_active_backend_name() != "opengl" || !!window.make_current(win)
   mutex_lock(_render_mutex)
   _render_start_ok = started_ok
   _render_started = true
   mutex_unlock(_render_mutex)
   if !started_ok { return -1 }
   while true {
      mutex_lock(_render_mutex)
      if _render_packet_ready {
         def packet = _render_packet
         _render_packet = []
         _render_packet_ready = false
         mutex_unlock(_render_mutex)
         def result = ui_batch.draw_frame(packet)
         ui_batch.release_frame(packet)
         _retire_editor_fonts()
         mutex_lock(_render_mutex)
         _render_last_result = result
         _render_busy = false
         mutex_unlock(_render_mutex)
      } elif _render_stopping {
         mutex_unlock(_render_mutex)
         break
      } else {
         mutex_unlock(_render_mutex)
         msleep(1)
      }
   }
   if gfx.get_active_backend_name() == "opengl" { window.make_current(0) }
   0
}

fn _editor_render_wait() int {
   if !_render_thread_handle { return _render_last_result }
   while true {
      mutex_lock(_render_mutex)
      def busy = _render_busy || _render_packet_ready
      def result = _render_last_result
      mutex_unlock(_render_mutex)
      if !busy { return result }
      msleep(1)
   }
   0
}

fn _editor_render_submit(any packet) int {
   if !_render_thread_handle {
      def result = ui_batch.draw_frame(packet)
      ui_batch.release_frame(packet)
      _retire_editor_fonts()
      _render_last_result = result
      return result
   }
   def previous_result = _editor_render_wait()
   if previous_result < 0 {
      ui_batch.release_frame(packet)
      return previous_result
   }
   def zoomed = _retire_after_frame.len > 0
   mutex_lock(_render_mutex)
   _render_packet = packet
   _render_packet_ready = true
   _render_busy = true
   mutex_unlock(_render_mutex)
   if zoomed { return _editor_render_wait() }
   0
}

fn _editor_render_stop() any {
   if !_render_thread_handle { return 0 }
   _editor_render_wait()
   mutex_lock(_render_mutex)
   _render_stopping = true
   mutex_unlock(_render_mutex)
   thread_join(_render_thread_handle)
   _render_thread_handle = 0
   if gfx.get_active_backend_name() == "opengl" { window.make_current(_editor_get("win")) }
   mutex_free(_render_mutex)
   _render_mutex = 0
}

;; Files, Input and Scene draw immediately. Code records packets on the same renderer.
fn _workspace_pending() bool {
   to_str(_editor_values.get("workspace_pending","")) != ""
}

fn _workspace_key(any data) bool {
   is_dict(data) && int(data.get("key",0)) == key.KEY_M &&
   int(data.get("mods",data.get("mod",0))) == (key.MOD_CONTROL | key.MOD_SHIFT)
}

fn _escape_filter(int typ,any data,bool palette_open=false) bool {
   ;; Both workspaces share one window. A release must clear the latch
   ;; regardless of the current keyboard owner. The visible palette can
   ;; always cancel on a fresh (non-repeat) Escape even after a lost release.
   if typ==window.EVENT_FOCUS_OUT || (typ==window.EVENT_KEY_RELEASED && _is_escape_key(data)) {
      _editor_values["escape_held"]=false
   }
   if typ!=window.EVENT_KEY_PRESSED || !_is_escape_key(data) { return false }
   if int(data.get("action",1))==ACTION_REPEAT { return true }
   if bool(_editor_get("escape_held")) && !palette_open { return true }
   _editor_values["escape_held"]=true
   false
}

fn _workspace_filter_event(int typ, any data) bool {
   if !is_dict(data) { return false }
   if typ==key.EVENT_KEY_PRESSED && int(data.get("action",1))==ACTION_REPEAT &&
   int(data.get("mods",data.get("mod",0)))==(key.MOD_CONTROL | key.MOD_SHIFT) &&
   (data.get("key")==key.KEY_M || data.get("key")==key.KEY_G || data.get("key")==key.KEY_U) { return true }
   if typ == key.EVENT_KEY_CHAR || typ == key.EVENT_KEY_CHAR_MODS {
      def mods = int(data.get("mods",data.get("mod",0)))
      def cp = int(data.get("char",0))
      if (mods & (key.MOD_CONTROL | key.MOD_SHIFT)) == (key.MOD_CONTROL | key.MOD_SHIFT) &&
      (cp == 77 || cp == 109 || cp == 13 || cp==71 || cp==103 || cp==7 || cp==85 || cp==117 || cp==21) { return true }
   }
   if typ == key.EVENT_MOUSE_BUTTON_RELEASED || typ == key.EVENT_MOUSE_BUTTON_PRESSED {
      def b = int(data.get("button",-1))
      if b >= 0 && b < 8 {
         def bit = 1 << b
         def mask = int(_editor_values.get("workspace_release_mask",0))
         if (mask & bit) != 0 {
            _editor_values["workspace_release_mask"] = mask & ~bit
            ;; A fresh press is a new gesture, never discard it.
            return typ == key.EVENT_MOUSE_BUTTON_RELEASED
         }
      }
   }
   false
}

fn _workspace_request(str target="files") int {
   if _sidebar_busy() || (_sidebar_host().len>0 && files_workspace.native_drag(_sidebar_host())) || (target!="files" && _sidebar_host().len>0 && !files_workspace.sidebar_can_return(_sidebar_host())) { _status("Finish or cancel the file operation first") return 0 }
   if prompt.rename_is_open(_editor_get("rename_state")) {
      _status("Finish or cancel the file prompt first")
      return 0
   }
   if termpane.pointer_dragging(_editor_get("term_state")) ||
   _editor_get("st").get("drag_select",false) || _editor_get("st").get("drag_divider",false) ||
   _editor_get("st").get("drag_terminal",false) || _editor_get("st").get("drag_scrollbar",false) ||
   _editor_get("project_drag").get("armed",false) || gui.drag_active() {
      _status("Finish the current drag first")
      return 0
   }
   _editor_values["workspace_pending"] = target
   0
}

fn _workspace_clear_input() {
   def win = _editor_get("win")
   mut int mask = int(_editor_values.get("workspace_release_mask",0))
   for b in range(5) {
      if window.mouse_down(win,b) { mask = mask | (1 << b) }
   }
   _editor_values["workspace_release_mask"] = mask
   _editor_values["escape_held"]=false
   gui.feed_event(key.EVENT_FOCUS_OUT,{})
   gui.clear_focus(true)
   _editor_values["suppress_char_cp"] = 0
   _editor_values["chord_state"] = chord.empty_state()
   _clear_pending_destructive_prompts()
}

fn _workspace_open_file(str file,bool asset=false) bool {
   ;; Session handling resolves existing buffers for every opening route.
   def target = session.file_identity(file)
   if !file_exists(target) || osfs.is_dir(target) { _status("File is no longer available") return false }
   if str.endswith(str.lower(target),".nydaw") { return _launch_daw(target) }
   if sound_player.accepts(target) { _audio_workspace_open(target) return true }
   if asset {
      _nav_push_current_if_target_diff(target)
      _editor_values["st"]=session.open_preview_buffer(_editor_get("st"),target)
      _buffer_changed(true)
      _nav_record_current()
   } else { _open_file(target) }
   _set_focus("editor",false)
   if session.file_identity(_current_path())==target { return true }
   def st=_editor_get("st")
   session.buffer_index_for_path(st,target)==int(st.get("active",-1))
}

fn _sidebar_host() dict {
   def host=_editor_get("files_host")
   is_dict(host) ? host : {}
}

fn _sidebar_visible() bool {
   def st=_editor_get("st")
   bool(st.get("show_hierarchy",true)) && bool(st.get("show_project",true)) && _rail_tab()=="files"
}

fn _sidebar_detail() bool {
   def host=_sidebar_host()
   host.len>0 && files_workspace.sidebar_detail(host)
}

fn _sidebar_busy() bool {
   def host=_sidebar_host()
   host.len>0 && files_workspace.sidebar_busy(host)
}

fn _sidebar_rect(dict lay) list {
   if !_sidebar_visible() && !(_rail_motion>0.005 && bool(_editor_get("st").get("show_project",true)) && _rail_tab()=="files") { return [] }
   def h=max(0.0,float(lay.get("rail_h",0.0))-_ui_px(RAIL_TABS_H))
   def outline=bool(_editor_get("st").get("show_outline",true))
   def height=outline ? _rail_tree_height(h,0,_outline_symbols().len) : h
   [float(lay.get("rail_x",0.0)),float(lay.get("rail_y",0.0))+_ui_px(RAIL_TABS_H),
      float(lay.get("rail_w",0.0)),height]
}

fn _sidebar_detail_rect(dict lay) list {
   def x=float(lay.get("edit_x",0.0)),y=float(lay.get("edit_y",0.0))
   def bottom=bool(lay.get("dock_open",false)) ? float(lay.get("dock_y",0.0)) : float(lay.get("status_y",0.0))
   [x,y,max(0.0,_layout_sw(lay)-x),max(0.0,bottom-y)]
}

fn _sidebar_ensure() dict {
   mut host=_sidebar_host()
   if host.len==0 {
      mut req=_editor_get("files_request")
      if req.get("mode","")!="files" {
         def root=common.env_trim("NY_MANAGER_ROOT")
         def folder=project.root(_editor_get("project_state"))
         req={"mode":"files","command":"files","root":root!="" ? root : folder}
      }
      host=files_workspace.create(req)
      _editor_values["files_host"]=host
   }
   if !host.get("state").get("sidebar",false) { files_workspace.enable_sidebar(host) }
   files_workspace.sidebar_set_editor_state(host,_editor_get("st"),project.root(_editor_get("project_state")))
   host
}

fn _sidebar_reconcile() {
   def host=_sidebar_host()
   if host.len==0 { return }
   def change=files_workspace.sidebar_take_changes(host)
   if change.len>0 {
      _editor_get("st")["project_loaded"]=false
      _editor_get("st")["git_loaded"]=false
      _invalidate_project_definitions()
      _tree_draw_key,_outline_draw_key="",""
      if workspace_files.supported() {
         def result=workspace_files.reconcile(_editor_get("st"),change.get("before"))
         _editor_values["st"]=result["st"]
         _editor_values["hist"]=workspace_files.sync_history(_editor_get("hist"),_editor_get("st"),int(result["reloaded"])>0)
         if result["changed"] { _buffer_changed(true) _release_image_preview_cache() }
      }
      _request_full_redraw(3)
   }
   files_workspace.sidebar_set_editor_state(host,_editor_get("st"),project.root(_editor_get("project_state")))
}

fn _sidebar_collect() {
   def host=_sidebar_host()
   if host.len==0 || files_workspace.sidebar_busy(host) { return }
   _sidebar_reconcile()
   if files_workspace.take_manager(host) { _workspace_request("manager") return }
   if files_workspace.take_input(host) { _run_command("workspace-input") return }
   def file=files_workspace.take_open(host)
   def idx=files_workspace.take_editor_buffer(host)
   def editor=files_workspace.take_editor(host)
   def view=files_workspace.take_editor_view(host)
   def ascii=files_workspace.take_ascii(host)
   if file=="" && idx<0 && !editor && ascii=="" { return }
   _=files_workspace.sidebar_close_detail(host)
   gui.clear_focus(true)
   _resume_document(file,idx,view,ascii)
}

fn _resume_document(str file,int idx,str view,str ascii) {
   mut opened=false
   if file!="" { opened=_workspace_open_file(file,view=="asset" || view=="scene") }
   elif idx>=0 && idx<_editor_get("st").get("buffers",[]).len { _select_top_tab(idx) opened=true }
   if opened && view=="preview" && !bool(_editor_get("audio_visible")) && !str.endswith(str.lower(file),".nydaw") && _preview_supported() { _set_view_mode("preview") }
   if view=="scene" && ((opened && finder.scene_file(_current_path())) || (file=="" && idx<0)) { _workspace_request("scene") }
   if ascii!="" { _new_scratch(ascii) }
   _set_focus("editor",false)
   _request_full_redraw(3)
}

fn _sidebar_focus() {
   def host=_sidebar_ensure()
   def st=_editor_get("st")
   st["show_hierarchy"]=true
   st["show_project"]=true
   st["rail_tab"]="files"
   if float(st.get("rail_w",0.0))<RAIL_MIN_W { st["rail_w"]=250.0 }
   _set_focus("files",false)
   _sidebar_renderer()
   def preview=to_str(_editor_values.get("preview_file",""))
   def reveal=to_str(_editor_values.get("reveal_file",""))
   if preview!="" { files_workspace.preview(host,preview) _editor_values["preview_file"]="" }
   if reveal!="" { files_workspace.reveal(host,reveal) _editor_values["reveal_file"]="" }
   _request_full_redraw(3)
}

fn _sidebar_target_action(str id,dict entry={}) int {
   if _sidebar_busy() { _status("Finish the current file operation first") return 0 }
   def file=to_str(entry.get("path",_current_path()))
   mut target=""
   if id=="new-file" {
      target=file!="" ? (osfs.is_dir(file) ? file : ospath.dirname(session.file_identity(file))) : project.root(_editor_get("project_state"))
   } elif id=="rename-file" || id=="trash-file" {
      if file=="" || (!osfs.is_file(file) && !osfs.is_dir(file)) { _status("Choose an existing file or folder first") return 0 }
      target=session.file_identity(file)
   }
   if target!="" { target=session.file_identity(target) }
   _editor_values["palette_state"]=pal.dismiss(_editor_get("palette_state"))
   _editor_values["context_state"]=prompt.context_close(_editor_get("context_state"))
   _sidebar_focus()
   if !files_workspace.sidebar_target_command(_sidebar_host(),_editor_get("win"),id,target) { _status("File action is not available for this target") }
   _request_full_redraw(3)
   0
}

fn _sidebar_renderer(bool prepare=false) {
   ;; Sidebar previews and thumbnails upload/destroy textures on the caller.
   ;; Keep the application thread as renderer owner while this live browser
   ;; has a visible surface or pending work; the ordinary packet path remains
   ;; intact and can resume its worker when the sidebar is hidden.
   def host=_sidebar_host()
   def painting=_rail_motion>0.005 && bool(_editor_get("st").get("show_project",true)) && _rail_tab()=="files"
   def active=host.len>0 && (_sidebar_visible() || painting || _sidebar_detail() || _sidebar_busy() || files_workspace.native_drag(host) || gui.drag_active("manager-files") || files_workspace.sidebar_modal(host) || is_dict(host.get("state").get("editorBefore")))
   if active && !_editor_get("sidebar_renderer") {
      _editor_render_stop()
      _editor_values["sidebar_renderer"]=true
      ui_batch.set_packet_recording(true)
   }
   if !active && _editor_get("sidebar_renderer") {
      if host.len>0 { files_workspace.sidebar_hide(host) }
      _editor_values["sidebar_renderer"]=false
      if _editor_get("st").get("focus","")=="files" { _set_focus("editor",false) }
      _start_render_worker()
   }
   if active && prepare && !bool(_editor_get("audio_visible")) { files_workspace.sidebar_prepare(host,_sidebar_visible()) }
}

fn _sidebar_hit(list rect,f64 x,f64 y) bool {
   rect.len==4 && widgets.hit(x,y,float(rect.get(0)),float(rect.get(1)),float(rect.get(2)),float(rect.get(3)))
}

fn _sidebar_event(dict lay,int typ,any data) bool {
   def host=_sidebar_host()
   if host.len==0 { return false }
   if !is_dict(data) {
      if typ==window.EVENT_FOCUS_OUT || typ==window.EVENT_MOUSE_LEAVE { data={} }
      else { return false }
   }
   def active=bool(_editor_get("sidebar_renderer"))
   if !active { return false }
   ;; A synchronous file operation may finish between two events drained in
   ;; the same frame. Consume its snapshot before the next editor gesture.
   if !files_workspace.sidebar_busy(host) && is_dict(host.get("state").get("editorBefore")) { _sidebar_reconcile() }
   def busy=files_workspace.sidebar_busy(host)
   def modal=files_workspace.sidebar_modal(host)
   def focus=to_str(_editor_get("st").get("focus","editor"))
   def win=_editor_get("win")
   def sw=_layout_sw(lay),sh=_layout_sh(lay)
   def press=typ==window.EVENT_MOUSE_BUTTON_PRESSED
   def release=typ==window.EVENT_MOUSE_BUTTON_RELEASED
   def move=typ==window.EVENT_MOUSE_POS_CHANGED
   def pointer=press || release || move || typ==window.EVENT_MOUSE_SCROLL || typ==window.EVENT_DATA_DROP
   if typ==window.EVENT_FOCUS_OUT {
      _editor_values["sidebar_pointer"]=0
      _=files_workspace.event(host,win,typ,data,sw,sh)
      return false
   }
   if typ==window.EVENT_MOUSE_LEAVE {
      ;; A boundary crossing is not a release. Retain the Files press owner
      ;; while held, including before the next draw arms its drag source.
      if int(_editor_values.get("sidebar_pointer",0))!=0 || gui.drag_active("manager-files") || files_workspace.native_drag(host) {
         _=files_workspace.event(host,win,typ,data,sw,sh)
         if files_workspace.native_drag(host) { _editor_values["sidebar_pointer"]=0 }
         return true
      }
      return false
   }
   if files_workspace.native_drag(host) && pointer && !press {
      _editor_values["sidebar_pointer"]=0
      _=files_workspace.event(host,win,typ,data,sw,sh)
      return true
   }
   if _gui_overlay_open() || prompt.rename_is_open(_editor_get("rename_state")) { return busy }
   if pointer {
      def has_xy=data.contains("x") && data.contains("y")
      def mouse=has_xy ? [] : window.mouse_pos(win)
      def x=has_xy ? float(data.get("x",-1.0)) : float(mouse.get(0,-1.0))
      def y=has_xy ? float(data.get("y",-1.0)) : float(mouse.get(1,-1.0))
      def extent=window.size(win)
      def px=x*sw/max(1.0,float(extent.get(0,sw))),py=y*sh/max(1.0,float(extent.get(1,sh)))
      def rail=_sidebar_visible() && !_rail_moving() && !_rail_resize_hit(lay,px,py) && _sidebar_hit(_sidebar_rect(lay),px,py)
      def detail=files_workspace.sidebar_detail(host) && _sidebar_hit(_sidebar_detail_rect(lay),px,py)
      def captured=int(_editor_values.get("sidebar_pointer",0))
      def st=_editor_get("st")
      def editor_drag=st.get("drag_select",false) || st.get("drag_terminal",false) || st.get("drag_divider",false) ||
      st.get("drag_scrollbar",false) || termpane.pointer_dragging(_editor_get("term_state"))
      def owns=modal || gui.any_popup_open() || gui.drag_active("manager-files") || captured!=0 ||
      (!editor_drag && (rail || detail || gui.top_window_at(px,py)=="transfer")) ||
      (typ==window.EVENT_DATA_DROP && focus=="files" && !data.contains("x"))
      if owns {
         if !move { files_workspace.sidebar_set_editor_state(host,st,project.root(_editor_get("project_state"))) }
         if press {
            def button=int(data.get("button",0))
            if button>=0 && button<8 { _editor_values["sidebar_pointer"]=captured|(1<<button) }
            _set_focus("files",false)
            _editor_values["chord_state"]=chord.empty_state()
         }
         if release {
            def button=int(data.get("button",0))
            if button>=0 && button<8 { _editor_values["sidebar_pointer"]=captured&~(1<<button) }
         }
         _=files_workspace.event(host,win,typ,data,sw,sh)
         if files_workspace.native_drag(host) { _editor_values["sidebar_pointer"]=0 }
         return true
      }
      if press && !busy {
         if focus=="files" { gui.clear_focus(true) _set_focus("editor",false) }
         if files_workspace.sidebar_detail(host) && py<float(lay.get("top",0.0)) {
            _=files_workspace.sidebar_close_detail(host)
         }
      }
      ;; The editor cannot edit/save/switch buffers during a live disk batch.
      ;; All controls in the Files area and transfer banner remain usable.
      return busy
   }
   def keyboard=typ==key.EVENT_KEY_PRESSED || typ==key.EVENT_KEY_RELEASED ||
   typ==key.EVENT_KEY_CHAR || typ==key.EVENT_KEY_CHAR_MODS ||
   typ==window.EVENT_TEXT_PREEDIT || typ==window.EVENT_TEXT_DELETE_SURROUNDING
   if !keyboard { return false }
   if busy || modal || gui.any_popup_open() || focus=="files" || files_workspace.sidebar_detail(host) {
      files_workspace.sidebar_set_editor_state(host,_editor_get("st"),project.root(_editor_get("project_state")))
      if typ==key.EVENT_KEY_PRESSED && _is_escape_key(data) && !busy && !modal && !gui.any_popup_open() {
         if files_workspace.sidebar_close_detail(host) { _request_full_redraw(2) return true }
      }
      _=files_workspace.event(host,win,typ,data,sw,sh)
      return true
   }
   false
}

fn _workspace_transition() bool {
   if !_workspace_pending() { return false }
   mut target = to_str(_editor_get("workspace_pending"))
   _editor_values["workspace_pending"] = ""
   if bool(_editor_get("audio_visible")) { _audio_workspace_hide() }
   if target=="files" && _editor_get("workspace")=="code" {
      _editor_values["palette_state"]=pal.dismiss(_editor_get("palette_state"))
      _editor_values["context_state"]=prompt.context_close(_editor_get("context_state"))
      _sidebar_focus()
      return true
   }
   def open_expo=target=="expo"
   if open_expo { target="scene" }
   def manager_only=target=="manager"
   if target=="legacy-files" || manager_only { target="files" }
   if (target == "files" || target == "input" || target == "studio" || target == "scene") && _editor_get("workspace") == "code" {
      def sidebar=_sidebar_host()
      if sidebar.len>0 && sidebar.get("state").get("sidebar",false) {
         if target=="files" { files_workspace.disable_sidebar(sidebar) }
         else { files_workspace.sidebar_hide(sidebar) }
      }
      _editor_values["sidebar_renderer"]=false
      _close_live()
      _inspector_close()
      _editor_render_stop()
      ui_batch.set_packet_recording(false)
      _editor_values["workspace_code_dense"] = gui.dense()
      _editor_values["palette_state"] = pal.dismiss(_editor_get("palette_state"))
      _editor_values["context_state"] = prompt.context_close(_editor_get("context_state"))
      _editor_values["find_state"] = find.dismiss(_editor_get("find_state"))
      _editor_values["color_state"] = colorpicker.dismiss(_editor_get("color_state"))
      _sync_gui_overlay_windows()
      _gui_overlay_live = false
      _workspace_clear_input()
      ;; Both file browsers can change sources behind open buffers.
      if target!="input" && workspace_files.supported() { _editor_values["disk_snapshot"]=workspace_files.snapshot(_editor_get("st")) }
      if target=="scene" {
         def win=_editor_get("win")
         def file=to_str(_editor_get("scene_start").get("file",_current_path()))
         def recipe=to_str(_editor_get("scene_start").get("recipe",""))
         _editor_values["scene_start"]={}
         def selected=recipe!="" ? recipe : (finder.scene_file(file) && osfs.is_file(file) ? session.file_identity(file) : "")
         _editor_values["workspace"]="scene"
         _editor_values["scene_theme"]=gui.theme_revision()
         _set_cursor_kind("arrow")
         window.set_title(win,"Nytrix Editor - Scene")
         def f64 boot_time=_editor_values.get("boot_next","")=="scene" ? _boot_timeline() : -1.0
         _editor_values["boot_next"]=""
         _editor_values["boot_scene"]=boot_time>=0.0
         scene_view.enter_workspace(win,project.root(_editor_get("project_state")),selected,_editor_font_set(),boot_time)
         if open_expo { scene_view.exec_cmd("window expo") }
         return true
      }
      if target=="studio" {
         _editor_values["workspace"]="studio"
         gui.set_enabled(true)
         gui.set_dense(common.env_toggle("NY_DAW_DENSE",true))
         gui.set_fonts(int(_editor_get("font_small")),int(_editor_get("font_body")),int(_editor_get("font_modeline")))
         _set_cursor_kind("arrow")
         window.set_title(_editor_get("win"),"Nytrix Editor - Studio")
         return true
      }
      if target == "input" {
         widgets.apply_colors(appearance.palette(appearance.preferred()))
         _editor_values["workspace"] = target
         _set_cursor_kind("arrow")
         window.set_title(_editor_get("win"),"Nytrix Editor - Input settings")
         return true
      }
      if !is_dict(_editor_get("files_host")) {
         mut req = _editor_get("files_request")
         if req.get("mode","") != "files" {
            def root = common.env_trim("NY_MANAGER_ROOT")
            def file=_current_path()
            def folder=file!="" ? ospath.dirname(file) : project.root(_editor_get("project_state"))
            req = {"mode":"files","command":"files","root":root.len > 0 ? root : folder}
         }
         _editor_values["files_host"] = files_workspace.create(req)
      }
      if manager_only { _=files_workspace.sidebar_tool(_editor_get("files_host"),_editor_get("win"),"browse-files") }
      files_workspace.set_editor_buffers(_editor_get("files_host"),_editor_get("st").get("buffers",[]),int(_editor_get("st").get("active",0)),project.root(_editor_get("project_state")))
      def preview=to_str(_editor_values.get("preview_file",""))
      if preview!="" {
         files_workspace.preview(_editor_get("files_host"),preview)
         _editor_values["preview_file"]=""
      }
      def reveal=to_str(_editor_values.get("reveal_file",""))
      if reveal!="" {
         files_workspace.reveal(_editor_get("files_host"),reveal)
         _editor_values["reveal_file"]=""
      }
      _editor_values["workspace"] = "files"
      _set_cursor_kind("arrow")
      window.set_title(_editor_get("win"),"Nytrix Editor - Files")
      return true
   }
   if target == "code" && _editor_get("workspace") != "code" {
      def input_mode = _editor_get("workspace") == "input"
      def scene_mode=_editor_get("workspace")=="scene"
      def studio_mode=_editor_get("workspace")=="studio"
      mut scene_result={}
      if scene_mode {
         if bool(_editor_values.get("boot_scene",false)) { _finish_boot() }
         scene_result=scene_view.suspend_workspace()
         _editor_values["scene_file"]=scene_result.get("scene","")
         if gui.theme_revision()!=_editor_get("scene_theme") {
            _apply_editor_colors()
            _invalidate_text_metrics()
            _editor_values["md_key"]=""
            _tree_draw_key,_outline_draw_key="",""
         }
      }
      elif input_mode { input_view.suspend() }
      elif studio_mode { studio.suspend(_editor_get("studio")) }
      elif !files_workspace.suspend(_editor_get("files_host")) {
         _editor_values["workspace_open"] = ""
         _editor_values["workspace_buffer"] = -1
         _editor_values["workspace_view"] = ""
         return false
      }
      _workspace_clear_input()
      gui.set_dense(bool(_editor_get("workspace_code_dense")))
      _editor_values["workspace"] = "code"
      _=_sync_code_scale(0.0,true)
      _editor_values["reuse_state"] = ui_reuse.make()
      window.set_title(_editor_get("win"),"Nytrix Editor")
      if !input_mode {
         _editor_get("st")["project_loaded"] = false
         _editor_get("st")["git_loaded"] = false
         _project_selection_replace([])
         _invalidate_project_definitions()
         _tree_draw_key, _outline_draw_key = "", ""
         if is_dict(_editor_get("disk_snapshot")) {
            def result=workspace_files.reconcile(_editor_get("st"),_editor_get("disk_snapshot"))
            _editor_values["disk_snapshot"]=nil
            _editor_values["st"]=result["st"]
            _editor_values["hist"]=workspace_files.sync_history(_editor_get("hist"),_editor_get("st"),int(result["reloaded"])>0)
            if result["changed"] { _buffer_changed(true) }
         }
         _release_image_preview_cache()
      }
      if !input_mode && !scene_mode && !studio_mode {
         def file = to_str(_editor_get("workspace_open"))
         def idx=int(_editor_values.get("workspace_buffer",-1))
         def view=to_str(_editor_values.get("workspace_view",""))
         _editor_values["workspace_open"] = ""
         _editor_values["workspace_buffer"] = -1
         _editor_values["workspace_view"] = ""
         _resume_document(file,idx,view,files_workspace.take_ascii(_editor_get("files_host")))
      } elif scene_result.get("view","")=="studio" {
         _=_launch_daw()
      } elif scene_result.get("view","")=="files" {
         _editor_values["reveal_file"]=session.file_identity(to_str(scene_result.get("file","")))
         _sidebar_focus()
      } elif scene_result.get("view","")=="tab" {
         def edit_file=to_str(scene_result.get("file",""))
         _resume_document(edit_file,-1,finder.scene_file(edit_file) ? "asset" : "","")
         if scene_result.contains("line") { _show_line(int(scene_result["line"])) }
      } else {
         _request_full_redraw(3)
      }
      if !_workspace_pending() && !_editor_get("sidebar_renderer") {
         ;; A visible Files sidebar needs the GL context on this thread.
         if _sidebar_visible() { _=_sidebar_ensure() _sidebar_renderer() }
         if !_editor_get("sidebar_renderer") { _start_render_worker() }
      }
      return true
   }
   false
}

fn _workspace_collect_request(dict host) bool {
   def file=files_workspace.take_open(host)
   def idx=files_workspace.take_editor_buffer(host)
   def editor_requested=files_workspace.take_editor(host)
   def view=files_workspace.take_editor_view(host)
   if file=="" && idx<0 && !editor_requested { return false }
   _editor_values["workspace_open"]=file
   _editor_values["workspace_buffer"]=idx
   _editor_values["workspace_view"]=view
   _editor_values["workspace_pending"]="code"
   true
}

fn _workspace_frame(f64 sw, f64 sh, int fps, f64 dt, bool ui_replay=false, int ui_replay_limit=0, bool auto_dump_on=false) {
   def scene_mode=_editor_get("workspace")=="scene"
   def input_mode = _editor_get("workspace") == "input"
   def studio_mode=_editor_get("workspace")=="studio"
   def host = _editor_get("files_host")
   def win = _editor_get("win")
   mut int n = 0
   while !scene_mode && n < EVENT_FRAME_LIMIT {
      def e = _next_event()
      if !e { break }
      n += 1
      def typ = window.event_type(e)
      def data = window.event_data(e)
      if typ==window.EVENT_QUIT && _quit_native_guard() { return }
      def manager_palette=!input_mode && !studio_mode && is_dict(host) && pal.is_open(host.get("state",{}).get("commandCenter",{}))
      if _escape_filter(typ,data,manager_palette) { continue }
      if _workspace_filter_event(typ,data) { continue }
      if typ == key.EVENT_KEY_PRESSED && (_workspace_key(data) || (input_mode && data.get("key",0)==key.KEY_ESCAPE)) {
         _editor_values["workspace_pending"] = "code"
         break
      }
      if studio_mode {
         if typ==key.EVENT_KEY_PRESSED && data.get("key")==key.KEY_U && int(data.get("mods",data.get("mod",0)))==(key.MOD_CONTROL|key.MOD_SHIFT) {
            _editor_values["workspace_pending"]="code"
            break
         }
         studio.event(_editor_get("studio"),typ,data)
         continue
      }
      if input_mode {
         if input_view.tool_event(win,typ,data,sw,sh)==2 {
            _editor_values["workspace_pending"]="code"
            break
         }
         continue
      }
      _ = files_workspace.event(host,win,typ,data,sw,sh)
      if _workspace_collect_request(host) { break }
   }
   if _workspace_pending() && _workspace_transition() { return }
   def int fc = int(_editor_get("frame_count"))
   def bool dump_done = bool(_editor_get("auto_dump_done"))
   _ = ui_dump.auto_dump_pre_frame(dump_done, fc, auto_dump_delay)
   def req = _editor_get("files_request")
   def limit = int(req.get("frames",0))
   def snapshot = to_str(req.get("snapshot",""))
   def capture = snapshot != "" && fc + 1 == limit
   if capture { gfx.request_frame_capture() }
   def f64 boot_time=scene_mode && bool(_editor_values.get("boot_scene",false)) ? _boot_timeline() : -1.0
   def result=scene_mode ? scene_view.workspace_frame(dt,boot_time) : 0
   if boot_time>=0.0 {
      def int boot_status=scene_view.workspace_boot_status()
      if boot_status==2 { _finish_boot() }
      else { _boot_presented(boot_time,result==1 ? 0 : -1,boot_status==1) }
   }
   if result==2 {
      _editor_values["workspace_pending"]="code"
      _=_workspace_transition()
      return
   }
   def drawn = scene_mode ? result==1 : studio_mode ? studio.frame(_editor_get("studio"),win,int(_editor_get("font_small")),sw,sh,dt) : input_mode ? input_view.frame(win,int(_editor_get("font_title")),int(_editor_get("font_body")),
      int(_editor_get("font_small")),sw,sh,fps,dt,n,capture || (auto_dump_on && !dump_done)) :
   files_workspace.frame(host,win,sw,sh,fps)
   if drawn {
      if capture && !gfx.snapshot(snapshot) { eprint("editor: could not save " + snapshot) }
      _editor_values["begin_fail_count"] = 0
   } else {
      _editor_values["begin_fail_count"] = int(_editor_get("begin_fail_count")) + 1
      if int(_editor_get("begin_fail_count")) >= BEGIN_FAIL_LIMIT { window.set_should_close(win,true) }
   }
   def int next_fc = fc + 1
   if !input_mode && !scene_mode && !studio_mode {
      _=_workspace_collect_request(host)
      if ui_replay && !ALLOC_GATE {
         print("NYTRIX_UI_APP_STATE demo=editor workspace=files frame=" + to_str(next_fc) +
            " window=" + to_str(window.id(win)) + " page=" + to_str(host.get("state",{}).get("page",0)))
      }
   }
   _editor_values["frame_count"] = next_fc
   if limit > 0 && next_fc >= limit { window.set_should_close(win,true) }
   if ui_replay && next_fc >= ui_replay_limit {
      window.set_should_close(win,true)
   }
   _editor_values["auto_dump_done"] = ui_dump.auto_dump_post_frame(win,dump_done,next_fc,auto_dump_delay,scene_mode ? "build/cache/fb/ui/editor-scene.png" : studio_mode ? "build/cache/fb/ui/editor-studio.png" : input_mode ? "build/cache/fb/ui/editor-input.png" : "build/cache/fb/ui/editor-files.png")
   ui_runtime.close_on_timeout(win,int(_editor_get("fps_state").get("start",0)),timeout_limit)
   if studio_mode && drawn {
      def target=to_str(_editor_get("studio").get("editor_target",""))
      if target!="" {
         ;; Transition through Code so each tool restores its renderer and
         ;; input state before another takes ownership of the same window.
         _editor_values["workspace_pending"]="code"
         if _workspace_transition() {
            if target=="audio" { _audio_workspace_open() }
            elif target!="code" { _workspace_request(target) }
         }
      }
   }
}

def FONT_PRIME = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_/#[]{}().,:;+-=<>!?$%@&|\\\"'`~*" + chr(0x2022) + chr(0x2026) + chr(0x2190) + chr(0x2191) + chr(0x2192) + chr(0x2193) + chr(0x2713) + chr(0x2717) + chr(0x03BB)

fn _load_editor_font(list candidates, int size) any {
   def f = gfx.font_load_first(candidates, size, gfx.FONT_FILTER_LINEAR)
   gfx.font_allow_color_fallback(f, true)
   gfx.font_prepare(f, FONT_PRIME)
   f
}

mut any cursor_arrow = 0
mut any cursor_text = 0
mut any cursor_resize = 0
mut any cursor_resize_ns = 0
def SECTION_H = project.TREE_HEADER_H
def EDITOR_TEXT_TOP = 6.0
mut bool INPUT_TRACE = false
mut bool SHOW_LAST_KEY = false
def int BIG_FILE_LINES = 5000
def int HIGHLIGHT_MAX_LINE_BYTES = 900
def OUTLINE_MAX_LINES = 5000
def int LINE_DRAW_EXTRA_COLS = 96
def RAIL_TABS_H = 28.0
def CONTEXT_W = 330.0
def CONTEXT_ROW_H = 24.0
def FIND_BAR_H = 48.0
def f64 PALETTE_HEADER_H = 30.0
def f64 PALETTE_ROW_H = 26.0
def f64 PALETTE_DETAIL_H = 40.0
def int PALETTE_MAX_ROWS = 12
def f64 WHICH_KEY_ROW_H = 34.0
def int WHICH_KEY_MAX_ROWS = 14
def TOP_TAB_MIN_W = 128.0
def TOP_TAB_MAX_W = 168.0
def MOUSE_BACK = 3
def MOUSE_FORWARD = 4
def NAV_LIMIT = 96
def EDITOR_CACHE_PATH = "build/cache/editor_state.cfg"
def TERM_TAB_H = 23.0
def TERM_TAB_MIN_W = 88.0
def TERM_TAB_MAX_W = 104.0
def PANEL_SPLIT_HIT = 4.0
def CARET_BLINK_SEC = 0.22
def PROBE_TEXT = "abc\ndef\nghi\njkl\nmno\npqr\nstu\nvwx\nyz0\none\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten\neleven\ntwelve\nthirteen\nfourteen\nfifteen\nsixteen\nseventeen\neighteen\nnineteen\ntwenty\ntwenty-one\ntwenty-two\ntwenty-three\ntwenty-four\ntwenty-five\ntwenty-six\ntwenty-seven\ntwenty-eight\ntwenty-nine\nthirty\nthirty-one\nthirty-two\nthirty-three\nthirty-four\nthirty-five\nthirty-six\nthirty-seven\nthirty-eight\nthirty-nine\nforty"

fn _light_canvas() bool { appearance.light_canvas(gui.theme_color("bg_canvas")) }
mut dict CODE_COLORS = {}

fn _code_color(str role) any {
   gfx.color_alpha(CODE_COLORS.get(role, gui.theme_color("text")), 1.0)
}

mut vec4 C_BG = [0.0,0.0,0.0,1.0]
mut f64 EDITOR_ICON_GAIN = 0.0
mut vec4 C_RAIL = [0.0,0.0,0.0,1.0]
mut vec4 C_PANE = [0.0,0.0,0.0,1.0]
mut list C_PANE_2 = []
mut vec4 C_TEXT = [0.0,0.0,0.0,1.0]
mut vec4 C_MUTED = [0.0,0.0,0.0,1.0]
mut vec4 C_DIM = [0.0,0.0,0.0,1.0]
mut vec4 C_LINE = [0.0,0.0,0.0,1.0]
mut list C_LINE_2 = []
mut vec4 C_ACCENT = [0.0,0.0,0.0,1.0]
mut vec4 C_ACCENT_2 = [0.0,0.0,0.0,1.0]
mut vec4 C_CYAN = [0.0,0.0,0.0,1.0]
mut vec4 C_OK = [0.0,0.0,0.0,1.0]
mut vec4 C_CHIP = [0.0,0.0,0.0,1.0]
mut vec4 C_KEYWORD = [0.0,0.0,0.0,1.0]
mut vec4 C_TYPE = [0.0,0.0,0.0,1.0]
mut vec4 C_STRING = [0.0,0.0,0.0,1.0]
mut vec4 C_NUMBER = [0.0,0.0,0.0,1.0]
mut vec4 C_COMMENT = [0.0,0.0,0.0,1.0]
mut vec4 C_FUNC = [0.0,0.0,0.0,1.0]
mut vec4 C_OPERATOR = [0.0,0.0,0.0,1.0]
mut vec4 C_PUNCT = [0.0,0.0,0.0,1.0]
mut vec4 C_PREPROC = [0.0,0.0,0.0,1.0]
mut vec4 C_PROPERTY = [0.0,0.0,0.0,1.0]
mut vec4 C_PARAM = [0.0,0.0,0.0,1.0]
mut vec4 C_VAR = [0.0,0.0,0.0,1.0]
mut vec4 C_WARN = [0.0,0.0,0.0,1.0]
mut vec4 C_SELECT = [0.0,0.0,0.0,1.0]
mut vec4 C_ACTIVE_LINE = [0.0,0.0,0.0,1.0]
mut vec4 C_MATCH = [0.0,0.0,0.0,1.0]
mut int U_TEXT = 0
mut int U_MUTED = 0
mut int U_DIM = 0
mut int U_ACCENT = 0
mut int U_ACCENT_2 = 0
mut int U_CYAN = 0
mut int U_WARN = 0
mut int U_KEYWORD = 0
mut vec4 C_DIAG_ERROR = [0.0,0.0,0.0,1.0]
mut vec4 C_DIAG_WARN = [0.0,0.0,0.0,1.0]
mut vec4 C_DIAG_INFO = [0.0,0.0,0.0,1.0]
mut vec4 C_DIAG_HINT = [0.0,0.0,0.0,1.0]
mut vec4 C_BREAK = [0.0,0.0,0.0,1.0]
mut vec4 C_EXEC = [0.0,0.0,0.0,1.0]

fn _flush_rects() int { ui_batch.flush() }

fn _fill_rect(f64 x, f64 y, f64 w, f64 h, any c) int {
   ui_batch.queue_rect(x, y, w, h, _pack(c))
   0
}

fn _stroke_rect(f64 x, f64 y, f64 w, f64 h, any c, f64 thick=1.0) int {
   if thick <= 1.0 {
      ui_batch.queue_outline(x, y, w, h, _pack(c))
      return 0
   }
   def col = _pack(c)
   ui_batch.queue_rect(x, y, w, thick, col)
   ui_batch.queue_rect(x, y + h - thick, w, thick, col)
   ui_batch.queue_rect(x, y, thick, h, col)
   ui_batch.queue_rect(x + w - thick, y, thick, h, col)
   0
}

fn _text(int font, any text, f64 x, f64 y, any color) int {
   _flush_rects()
   ui_batch.queue_text(font, text, x, y, color)
   0
}

fn _text_center(int font, any text, f64 x, f64 y, any color) int {
   _flush_rects()
   ui_batch.queue_text_center(font, text, x, y, color)
   0
}

fn _font_visual_h(int font, f64 fallback) f64 {
   mut h = float(gfx.font_line_height(font))
   if h < 8.0 { h = fallback }
   ;; Use the actual rasterized font line box.  The old helper clamped the
   ;; measured height back down to the row fallback, which made baselines and
   ;; icon/text limits pretend oversized glyphs were shorter than they really
   ;; were.
   min(max(8.0, h), 96.0)
}

fn _clamp_f64(f64 value, f64 lo, f64 hi) f64 {
   mut f64 out = value
   if out < lo { out = lo }
   if out > hi { out = hi }
   out
}

fn _clamp_int(int value, int lo, int hi) int {
   mut int out = value
   if out < lo { out = lo }
   if out > hi { out = hi }
   out
}

fn _center_y(f64 y, f64 h, f64 item_h) f64 {
   def f64 spare = h - item_h
   def f64 pad = spare > 0.0 ? spare : 0.0
   float(int(y + pad * 0.5 + 0.5))
}

fn _snap_px(f64 v) f64 {
   float(int(v + 0.5))
}

fn _text_center_y_for(int font, f64 y, f64 h) f64 {
   _center_y(y, h, _font_visual_h(font, h))
}

fn _row_text_y(int font, f64 row_y, f64 row_h) f64 {
   _text_center_y_for(font, row_y, row_h)
}

fn _font_ascent_px(int font, f64 fallback) f64 {
   mut a = float(gfx.font_ascent(font))
   if a <= 0.0 { a = fallback * 0.78 }
   a
}

fn _row_baseline_y(int ref_font, f64 row_y, f64 row_h) f64 {
   def text_h = _font_visual_h(ref_font, row_h)
   _snap_px(row_y + float(max(0.0, row_h - text_h)) * 0.5 + float(_font_ascent_px(ref_font, text_h)))
}

fn _row_text_y_from_baseline(int font, f64 baseline_y, f64 row_h) f64 {
   _snap_px(baseline_y - _font_ascent_px(font, _font_visual_h(font, row_h)))
}

fn _editor_row_baseline_y(f64 row_y) f64 {
   _row_baseline_y(int(_editor_get("font_body")), row_y, _line_h())
}

fn _editor_row_y(f64 panel_y, int row) f64 {
   _snap_px(panel_y + _ui_px(EDITOR_TEXT_TOP) + float(row) * float(_line_h()))
}

fn _draw_tex_rect(int tex, f64 x, f64 y, f64 w, f64 h, any tint=gfx.WHITE) int {
   if tex <= 0 || w <= 0.0 || h <= 0.0 { return 0 }
   def sz = gfx.texture_size(tex)
   if !is_list(sz) || int(sz.get(0, 0)) <= 0 || int(sz.get(1, 0)) <= 0 { return 0 }
   _flush_rects()
   ui_batch.queue_rect_tex(tex, x, y, w, h, tint)
   0
}

mut dict probe_flags = {}
mut int auto_dump_delay = 0
mut int timeout_limit = 0
mut bool MOCK_BENCH_FAST = false
mut bool RAIL_CACHE = false
mut int BENCH_FRAME_LIMIT = 0
mut int BENCH_WARMUP_FRAMES = 0
mut bool FRAME_TRACE = false
mut int FRAME_TRACE_LIMIT = 0
mut bool FRAME_HASH = false
mut int FRAME_HASH_FRAME = 0
mut str FRAME_HASH_EXPECT = ""
mut bool OMNI_TRACE = false
mut int OMNI_TRACE_FRAMES = 0
mut int OMNI_TRACE_EVERY = 0
mut bool PERF_ADVISOR = false
mut bool PERF_LOG = false
mut bool ALLOC_GATE = false
mut int ALLOC_GATE_WARMUP = 0
mut int PERF_ADVISOR_MIN_MS = 0
mut int PERF_ADVISOR_LIMIT = 0
mut int CACHE_SAVE_SECONDS = 0
mut int PROJECT_OPEN_CACHE_LIMIT = 0
mut int BEGIN_FAIL_LIMIT = 0
mut int EVENT_FRAME_LIMIT = 0
mut int COMPLETION_SCAN_RADIUS = 0
mut int COMPLETION_SCAN_MAX_LINES = 0
mut int IDLE_REUSE_WARMUP = 0
mut int IDLE_REUSE_INTERVAL = 0
def int PERF_HISTORY_LIMIT = 120

fn _trace_ms(int a, int b) str {
   def int delta = b - a
   def int us = delta > 0 ? delta / 1000 : 0
   to_str(us / 1000) + "." + to_str((us / 100) % 10) + to_str((us / 10) % 10) + "ms"
}

fn _perf_ms_label(f64 ms) str {
   def f64 nonnegative = ms > 0.0 ? ms : 0.0
   def int t = int(nonnegative * 10.0 + 0.5)
   to_str(t / 10) + "." + to_str(t % 10)
}

fn _perf_analyze_pacing() int {
   def history = _editor_get("perf_samples")
   if history.len <= 0 { return 0 }
   def ranked = sorted(history)
   mut f64 sum_ms = 0.0
   mut int hitches = 0
   mut int i = 0
   while i < history.len {
      def ms = float(history.get(i, 0.0))
      sum_ms += ms
      if ms > 33.3 { hitches += 1 }
      i += 1
   }
   def f64 avg = sum_ms / float(history.len)
   _editor_values["perf_avg_ms"] = avg
   _editor_values["perf_pacing_fps"] = avg > 0.0001 ? int(1000.0 / avg + 0.5) : 0
   _editor_values["perf_p95_ms"] = float(ranked.get(int(max(0, ceil(float(history.len) * 0.95) - 1)), 0.0))
   _editor_values["perf_worst_ms"] = float(ranked.get(history.len - 1, 0.0))
   _editor_values["perf_hitches"] = hitches
   _editor_values["perf_p99_ms"] = float(ranked.get(int(max(0, ceil(float(history.len) * 0.99) - 1)), 0.0))
   0
}

fn _perf_add_pacing_sample(f64 ms) int {
   if ms <= 0.0 { return 0 }
   mut samples = _editor_get("perf_samples")
   def int slot = int(_editor_get("perf_next_slot"))
   if samples.len < PERF_HISTORY_LIMIT { samples = samples.append(ms) }
   else { samples[slot] = ms }
   _editor_values["perf_samples"] = samples
   _editor_values["perf_next_slot"] = (slot + 1) % PERF_HISTORY_LIMIT
   _editor_values["perf_sample_count"] = int(_editor_get("perf_sample_count")) + 1
   if int(_editor_get("perf_sample_count")) % 16 == 0 || samples.len <= 2 { _perf_analyze_pacing() }
   0
}

fn _perf_reset() int {
   _editor_values["perf_last_start_ns"] = 0
   _editor_values["perf_samples"] = borrow([])
   _editor_values["perf_next_slot"] = 0
   _editor_values["perf_sample_count"] = 0
   _editor_values["perf_avg_ms"] = 0.0
   _editor_values["perf_p95_ms"] = 0.0
   _editor_values["perf_worst_ms"] = 0.0
   _editor_values["perf_pacing_fps"] = 0
   _editor_values["perf_hitches"] = 0
   _editor_values["perf_p99_ms"] = 0.0
   _editor_values["perf_gc_collections"] = __heap_collect(10)
   _editor_values["perf_gc_hitch_frames"] = 0
   _editor_values["perf_gc_hitch_matches"] = 0
   _editor_values["perf_gc_pending_collections"] = 0
   _editor_values["perf_alloc_total"] = 0
   _editor_values["perf_alloc_frames"] = 0
   _editor_values["perf_alloc_max"] = 0
   0
}

fn _inspector_close() int {
   _editor_values["perf_visible"] = false
   _editor_values["inspector_focus"] = false
   _editor_values["inspector_info_reveal"]=false
   if _panel_snap() || _inspector_motion<=0.0 { gui.show_window("ed_inspector",false) }
   gui.clear_focus(true)
   _request_full_redraw(2)
   0
}

fn _inspector_open(int tab) int {
   if !bool(_editor_get("perf_visible")) { _perf_reset() }
   _editor_values["perf_visible"] = true
   _editor_values["inspector_tab"] = tab
   _editor_values["inspector_focus"] = tab!=0
   _editor_values["palette_state"] = pal.dismiss(_editor_get("palette_state"))
   _editor_values["context_state"] = prompt.context_close(_editor_get("context_state"))
   _editor_values["find_state"] = find.dismiss(_editor_get("find_state"))
   gui.clear_focus(true)
   _request_full_redraw(2)
   0
}

fn _inspector_switch(int tab) int {
   if tab==int(_editor_get("inspector_tab")) { return 0 }
   _inspector_open(tab)
   _editor_values["inspector_focus"]=true
   0
}

fn _perf_toggle() int {
   if bool(_editor_get("perf_visible")) && int(_editor_get("inspector_tab"))==0 { return _inspector_close() }
   _inspector_open(0)
}

fn _perf_smooth_stage(str name, int a, int b) int {
   _editor_values[name] = float(_editor_get(name)) * 0.75 + float(max(0, b - a)) / 4000000.0
   0
}

fn _perf_record(int t_start, int t_update, int t_events, int t_begin, int t_top, int t_rail,
   int t_editor, int t_terminal, int t_status, int t_draw, int t_flush, int t_end, int alloc_start) int {
   if t_start <= 0 { return 0 }
   mut int alloc_delta = 0
   if ALLOC_GATE { alloc_delta = max(0, int(__runtime_alloc_count()) - alloc_start) }
   def last = int(_editor_get("perf_last_start_ns"))
   def interval_ms = last > 0 && t_start > last ? float(t_start - last) / 1000000.0 : 0.0
   def gc_collections = __heap_collect(10)
   def gc_previous = int(_editor_get("perf_gc_collections"))
   def gc_delta = max(0, gc_collections - gc_previous)
   if interval_ms > 0.0 {
      _perf_add_pacing_sample(interval_ms)
      def gc_pending = int(_editor_get("perf_gc_pending_collections"))
      def gc_overlap = interval_ms > 33.3 && (gc_delta > 0 || gc_pending > 0)
      if gc_overlap {
         _editor_values["perf_gc_hitch_frames"] = int(_editor_get("perf_gc_hitch_frames")) + 1
         _editor_values["perf_gc_hitch_matches"] = int(_editor_get("perf_gc_hitch_matches")) + 1
      }
      if PERF_LOG && (gc_delta > 0 || interval_ms > 33.3) {
         print("[editor:gc-sample] interval_ms=" + _perf_ms_label(interval_ms) +
            " collections=" + to_str(gc_delta) + " pending=" + to_str(gc_pending) +
            " last_us=" + to_str(__heap_collect(14)))
      }
      _editor_values["perf_gc_pending_collections"] = gc_delta
   }
   _editor_values["perf_gc_collections"] = gc_collections
   _editor_values["perf_gc_freed_bytes"] = __heap_collect(13)
   _editor_values["perf_gc_last_pause_us"] = __heap_collect(14)
   _editor_values["perf_gc_longest_pause_us"] = __heap_collect(16)
   _editor_values["perf_last_start_ns"] = t_start
   ;; Stage values are exponentially smoothed to avoid a flickering UI. The
   ;; submission stage includes render-thread waiting, not necessarily GPU time.
   _editor_values["perf_update_ms"] = float(_editor_get("perf_update_ms")) * 0.75 + float(max(0, t_update - t_start)) / 4000000.0
   _editor_values["perf_events_ms"] = float(_editor_get("perf_events_ms")) * 0.75 + float(max(0, t_events - t_update)) / 4000000.0
   _editor_values["perf_draw_ms"] = float(_editor_get("perf_draw_ms")) * 0.75 + float(max(0, t_draw - t_begin)) / 4000000.0
   _editor_values["perf_submit_ms"] = float(_editor_get("perf_submit_ms")) * 0.75 + float(max(0, t_end - t_flush)) / 4000000.0
   _editor_values["perf_total_ms"] = float(_editor_get("perf_total_ms")) * 0.75 + float(max(0, t_end - t_start)) / 4000000.0
   _perf_smooth_stage("perf_top_ms", t_begin, t_top)
   _perf_smooth_stage("perf_rail_ms", t_top, t_rail)
   _perf_smooth_stage("perf_editor_ms", t_rail, t_editor)
   _perf_smooth_stage("perf_status_ms", t_terminal, t_status)
   if ALLOC_GATE {
      if alloc_delta > 0 {
         _editor_values["perf_alloc_total"] = int(_editor_get("perf_alloc_total")) + alloc_delta
         _editor_values["perf_alloc_frames"] = int(_editor_get("perf_alloc_frames")) + 1
      }
      if alloc_delta > int(_editor_get("perf_alloc_max")) { _editor_values["perf_alloc_max"] = alloc_delta }
   }
   0
}

fn _perf_log_summary() int {
   if !PERF_LOG && !ALLOC_GATE { return 0 }
   _perf_analyze_pacing()
   if ALLOC_GATE {
      def int alloc_total = int(_editor_get("perf_alloc_total"))
      def int alloc_frames = int(_editor_get("perf_alloc_frames"))
      def int alloc_max = int(_editor_get("perf_alloc_max"))
      def int p99_budget = int(common.env_int_clamped("NY_EDITOR_ALLOC_GATE_P99_MS", 20, 1, 100000))
      print("[editor:alloc-gate] samples=" + to_str(int(_editor_get("perf_sample_count"))) +
         " allocations=" + to_str(alloc_total) +
         " alloc_frames=" + to_str(alloc_frames) +
         " alloc_max=" + to_str(alloc_max) +
         " p95=" + _perf_ms_label(float(_editor_get("perf_p95_ms"))) +
         " p99=" + _perf_ms_label(float(_editor_get("perf_p99_ms"))) + "ms")
      assert(int(_editor_get("perf_sample_count"))>0, "No editor frames after warmup")
      assert(alloc_total == 0, "editor frame path allocated " + to_str(alloc_total) + " times after warmup")
      assert(float(_editor_get("perf_p99_ms")) <= float(p99_budget), "editor frame P99 exceeds " + to_str(p99_budget) + " ms")
      print("EDITOR-ALLOC-GATE-OK")
   }
   if !PERF_LOG { return 0 }
   print("[editor:profile] samples=" + to_str(_editor_get("perf_samples").len) +
      " fps=" + to_str(int(_editor_get("perf_pacing_fps"))) +
      " avg=" + _perf_ms_label(float(_editor_get("perf_avg_ms"))) + "ms" +
      " p95=" + _perf_ms_label(float(_editor_get("perf_p95_ms"))) + "ms" +
      " p99=" + _perf_ms_label(float(_editor_get("perf_p99_ms"))) + "ms" +
      " max=" + _perf_ms_label(float(_editor_get("perf_worst_ms"))) + "ms" +
      " hitches_gt33ms=" + to_str(int(_editor_get("perf_hitches"))) +
      " gc_collections=" + to_str(int(_editor_get("perf_gc_collections"))) +
      " gc_freed_bytes=" + to_str(int(_editor_get("perf_gc_freed_bytes"))) +
      " gc_last_us=" + to_str(int(_editor_get("perf_gc_last_pause_us"))) +
      " gc_longest_us=" + to_str(int(_editor_get("perf_gc_longest_pause_us"))) +
      " gc_hitch_frames=" + to_str(int(_editor_get("perf_gc_hitch_frames"))) +
      " gc_hitch_matches=" + to_str(int(_editor_get("perf_gc_hitch_matches"))) +
      " cpu=" + _perf_ms_label(float(_editor_get("perf_total_ms"))) + "ms" +
      " draw=" + _perf_ms_label(float(_editor_get("perf_draw_ms"))) + "ms" +
      " submit_wait=" + _perf_ms_label(float(_editor_get("perf_submit_ms"))) + "ms" +
      " top=" + _perf_ms_label(float(_editor_get("perf_top_ms"))) + "ms" +
      " rail=" + _perf_ms_label(float(_editor_get("perf_rail_ms"))) + "ms" +
      " editor=" + _perf_ms_label(float(_editor_get("perf_editor_ms"))) + "ms" +
      " status=" + _perf_ms_label(float(_editor_get("perf_status_ms"))) + "ms")
   0
}

fn _measure_ui(int font, str text, f64 fallback=0.0) f64 {
   "Returns cached UI text width for stable chrome labels.  Editor line-prefix widths keep their own content-revision cache."
   if text.len <= 0 { return 0.0 }
   if !is_dict(_editor_get("ui_measure_cache")) { _editor_values["ui_measure_cache"] = borrow(dict(512)) }
   def key = to_str(font) + "\t" + text
   if _editor_get("ui_measure_cache").contains(key) { return float(_editor_get("ui_measure_cache").get(key, 0)) }
   def measured = gfx.measure_text_fast(font, text)
   def w = is_list(measured) && measured.len > 0 ? float(measured.get(0, fallback)) : fallback
   if text.len <= 96 && _editor_get("ui_measure_cache").len < 2048 { _editor_get("ui_measure_cache")[key] = w }
   w
}

fn _perf_advisor_frame(int frame, int t0, int t_update, int t_events, int t_begin, int t_draw, int t_flush, int t_end) int {
   if !PERF_ADVISOR || int(_editor_get("perf_advisor_reports")) >= PERF_ADVISOR_LIMIT { return 0 }
   def total_ms = (t_end - t0) / 1000000
   if total_ms < PERF_ADVISOR_MIN_MS { return 0 }
   _editor_values["perf_advisor_reports"] = int(_editor_get("perf_advisor_reports")) + (1)
   def draw_ms = (t_draw - t_begin) / 1000000
   def event_ms = (t_events - t_update) / 1000000
   def submit_ms = (t_end - t_flush) / 1000000
   mut hint = ""
   if event_ms > draw_ms && event_ms >= 4 { hint = "input queue: lower NY_EDITOR_MAX_EVENTS_PER_FRAME or check terminal paste/mouse spam" }
   elif submit_ms >= 4 { hint = "render submit/wait: check worker scheduling, backend, and present mode" }
   elif draw_ms >= 4 { hint = "draw path: enable idle reuse, shrink visible rows, or inspect text/rect batches" }
   else { hint = "mixed frame: run NY_EDITOR_FRAME_TRACE=1 NY_EDITOR_PERF_ADVISOR=1" }
   ui_trace.emit("editor.perf", frame, "[editor:perf] frame=" + to_str(frame) + " total=" + to_str(total_ms) + "ms update=" + _trace_ms(t0, t_update) + " events=" + _trace_ms(t_update, t_events) + " draw=" + _trace_ms(t_begin, t_draw) + " submit_wait=" + _trace_ms(t_flush, t_end) + " hint=" + hint)
   0
}

fn _trace_frame(
   int frame,
   int t0,
   int t_update,
   int t_events,
   int t_begin,
   int t_draw,
   int t_flush,
   int t_end
) int {
   if !FRAME_TRACE || frame >= FRAME_TRACE_LIMIT { return 0 }
   def rs = gfx.renderer_frame_stats()
   ui_trace.emit("editor.frame", frame, "[editor:frame] #" + to_str(frame) +
      " update=" + _trace_ms(t0, t_update) +
      " events=" + _trace_ms(t_update, t_events) +
      " begin=" + _trace_ms(t_events, t_begin) +
      " draw=" + _trace_ms(t_begin, t_draw) +
      " flush=" + _trace_ms(t_draw, t_flush) +
      " end=" + _trace_ms(t_flush, t_end) +
      " total=" + _trace_ms(t0, t_end) +
      " vk.draws=" + to_str(int(rs.get("draws", 0))) +
      " vk.flush=" + to_str(int(rs.get("flush_total", 0))) +
      " text=" + to_str(int(rs.get("prim_text_calls", 0))) + "/" + to_str(int(rs.get("prim_text_glyphs", 0))))
   0
}

fn _trace_draw(
   int frame,
   int t0,
   int t_top,
   int t_rail,
   int t_editor,
   int t_terminal,
   int t_status,
   int t_popups
) int {
   if !FRAME_TRACE || frame >= FRAME_TRACE_LIMIT { return 0 }
   ui_trace.emit("editor.draw", frame, "[editor:draw] #" + to_str(frame) +
      " top=" + _trace_ms(t0, t_top) +
      " rail=" + _trace_ms(t_top, t_rail) +
      " editor=" + _trace_ms(t_rail, t_editor) +
      " terminal=" + _trace_ms(t_editor, t_terminal) +
      " status=" + _trace_ms(t_terminal, t_status) +
      " popups=" + _trace_ms(t_status, t_popups))
   0
}

fn _editor_popup_summary() str {
   "palette=" + common.yn(pal.is_open(_editor_get("palette_state"))) +
   " find=" + common.yn(find.is_open(_editor_get("find_state"))) +
   " context=" + common.yn(prompt.context_is_open(_editor_get("context_state"))) +
   " rename=" + common.yn(prompt.rename_is_open(_editor_get("rename_state"))) +
   " color=" + common.yn(colorpicker.is_open(_editor_get("color_state"))) +
   " completion=" + common.yn(bool(_editor_get("completion_state").get("open", false))) +
   " chord=" + common.yn(chord.pending(_editor_get("chord_state"))) +
   " quit=" + common.yn(bool(_editor_get("st").get("quit_prompt", false)))
}

fn _editor_omni_dump(dict lay, f64 sw, f64 sh) int {
   if !OMNI_TRACE { return 0 }
   if int(_editor_get("frame_count")) >= OMNI_TRACE_FRAMES { return 0 }
   if int(_editor_get("frame_count")) % OMNI_TRACE_EVERY != 0 { return 0 }
   def b = ed.current_buffer(_editor_get("st"))
   def lines = ed.current_lines(_editor_get("st"))
   def rs = gfx.renderer_frame_stats()
   print("[editor:omni] frame=" + to_str(int(_editor_get("frame_count"))) +
      " fps=" + to_str(int(_editor_get("st").get("fps", 0))) +
      " frame_ms=" + to_str(float(_editor_get("st").get("frame_ms", 0.0))) +
      " focus=" + to_str(_editor_get("st").get("focus", "")) +
      " active=" + to_str(int(_editor_get("st").get("active", 0))) +
      " buffers=" + to_str(_editor_get("st").get("buffers", []).len) +
      " cursor=" + to_str(int(_editor_get("st").get("cursor_line", 0))) + ":" + to_str(int(_editor_get("st").get("cursor_col", 0))) +
      " scroll=" + to_str(int(_editor_get("st").get("scroll", 0))) +
      " mark=" + common.yn(bool(_editor_get("st").get("mark_active", false))) +
      " sel=" + (bool(_editor_get("st").get("sel_active", false)) ? to_str(int(_editor_get("st").get("sel_a_line", 0))) + ":" + to_str(int(_editor_get("st").get("sel_a_col", 0))) + "-" + to_str(int(_editor_get("st").get("sel_b_line", 0))) + ":" + to_str(int(_editor_get("st").get("sel_b_col", 0))) : "none") +
      " palette=" + (pal.is_open(_editor_get("palette_state")) ? "open:" + pal.items_mode(_editor_get("palette_state")) : "closed") +
      " file=" + to_str(b.get("name", "")) +
      " kind=" + to_str(b.get("kind", "text")) +
      " path=" + to_str(b.get("path", "")) +
      " lines=" + to_str(lines.len) +
      " layout=" + to_str(int(sw)) + "x" + to_str(int(sh)) +
      " edit=" + to_str(int(float(lay.get("edit_x", 0.0)))) + "," + to_str(int(float(lay.get("edit_y", 0.0)))) + "," + to_str(int(float(lay.get("edit_w", 0.0)))) + "," + to_str(int(float(lay.get("edit_h", 0.0)))) +
      " rail=" + common.yn(bool(_editor_get("st").get("show_hierarchy", true))) + ":" + _rail_tab() +
      " project_loaded=" + common.yn(bool(_editor_get("st").get("project_loaded", false))) +
      " git_loaded=" + common.yn(bool(_editor_get("st").get("git_loaded", false))) +
      " terminal=" + common.yn(_terminal_open()) +
      " panels=" + to_str(_rail_motion) + "," + to_str(_dock_motion) + "," + to_str(_inspector_motion) +
      " motion=" + common.yn(_panels_moving()) +
      " term_grid=" + to_str(int(_editor_get("term_state").get("cols",0))) + "x" + to_str(int(_editor_get("term_state").get("rows",0))) +
      " term_tabs=" + to_str(termpane.tab_count(_editor_get("term_state"))) +
      " term_hot=" + common.yn(bool(_editor_get("term_state").get("hot", false))) +
      " term_bytes=" + to_str(int(_editor_get("term_state").get("last_update_bytes", 0))) +
      " popups={" + _editor_popup_summary() + "}" +
      " draws=" + to_str(int(rs.get("draws", 0))) +
      " text=" + to_str(int(rs.get("prim_text_calls", 0))) + "/" + to_str(int(rs.get("prim_text_glyphs", 0))) +
      " " + ui_diag.snapshot_text(_editor_get("win")))
   0
}

fn _request_full_redraw(int frames=2) int {
   if frames > int(_editor_get("force_full_redraw")) { _editor_values["force_full_redraw"] = frames }
   0
}

fn _clear_pending_destructive_prompts() int {
   _editor_get("st")["quit_prompt"] = false
   _editor_get("st")["kill_confirm"] = false
   _editor_get("st")["kill_confirm_buf"] = -1
   _editor_get("st")["reload_confirm"] = false
   _editor_get("st")["reload_confirm_buf"] = -1
   _editor_values["last_escape_ns"] = 0
   0
}

fn _editor_terminal_active() bool {
   _terminal_open() &&
   (bool(_editor_get("term_state").get("hot", false)) || int(_editor_get("term_state").get("last_update_bytes", 0)) > 0)
}

fn _editor_overlay_active() bool {
   if _editor_get("st").get("quit_prompt", false) { return true }
   if chord.pending(_editor_get("chord_state")) { return true }
   if pal.is_open(_editor_get("palette_state")) { return true }
   if find.is_open(_editor_get("find_state")) { return true }
   if prompt.rename_is_open(_editor_get("rename_state")) { return true }
   if prompt.context_is_open(_editor_get("context_state")) { return true }
   if colorpicker.is_open(_editor_get("color_state")) { return true }
   if bool(_editor_get("completion_state").get("open", false)) { return true }
   false
}

fn _editor_drag_active() bool {
   _editor_get("st").get("drag_terminal", false) || _editor_get("st").get("drag_divider", false) || _editor_get("st").get("drag_select", false) ||
   _editor_get("st").get("drag_scrollbar", false) || _editor_get("project_drag").get("active", false) || _editor_get("project_drag").get("armed", false) ||
   _editor_get("section_drag").get("active", false) || termpane.pointer_dragging(_editor_get("term_state"))
}

fn _editor_dynamic_ui_active() bool {
   _panels_moving() || !bool(_editor_values.get("boot_done",false)) || bool(_editor_get("audio_visible")) ||
   int(_editor_get("force_full_redraw")) > 0 || _editor_terminal_active() ||
   _editor_overlay_active() || _editor_drag_active()
}

def dict _reuse_disabled={"enabled":false}

fn _editor_reuse_opts(f64 sw, f64 sh) dict {
   def reuse_enabled = !_render_thread_handle && !_editor_get("sidebar_renderer") && _live_path=="" && ui_dump.env_truthy_cached("NY_UI_EDITOR_IDLE_REUSE")
   if !reuse_enabled { return _reuse_disabled }
   mut dict opts=dict(16)
   opts["enabled"] = true
   opts["gui_frame"] = true
   opts["win_w"] = int(sw)
   opts["win_h"] = int(sh)
   opts["terminal_open"] = _terminal_open()
   opts["first_frame_done"] = int(_editor_get("frame_count")) > 1
   opts["scene_active"] = true
   opts["input_active"] = bool(_editor_get("frame_events_seen"))
   opts["animation_busy"] = gui.animation_busy()
   opts["dynamic_active"] = bool(_editor_get("perf_visible")) || _editor_dynamic_ui_active()
   opts["capture_active"] = probe_flags.get("TERMINAL_DUMP", false) || ui_dump.env_truthy_cached("NYTRIX_AUTO_DUMP")
   opts["warmup"] = max(IDLE_REUSE_WARMUP, gfx.get_swapchain_image_count() + 2)
   opts["redraw_interval"] = IDLE_REUSE_INTERVAL
   opts
}

fn _bench_finish() int {
   if !probe_flags.get("BENCH", false) { return 0 }
   def int start_ns = int(_editor_get("fps_state").get("start", ticks()))
   def int elapsed_ns = ticks() - start_ns
   def f64 elapsed = elapsed_ns > 0 ? float(elapsed_ns) / 1000000000.0 : 0.000001
   def int total = int(_editor_get("fps_state").get("total", 0))
   def int avg = int(float(total) / elapsed)
   print("[editor:bench] avg_fps=" + to_str(avg) +
      " frames=" + to_str(total) +
      " workload=" + (MOCK_BENCH_FAST ? "lean-mock" : "full-ui") +
      " backend=" + gfx.get_active_backend_name() +
      " reused=" + to_str(int(_editor_get("reuse_present_count"))) +
      " reused_streak=" + to_str(ui_reuse.reused_frames(_editor_get("reuse_state"))) +
      " full_ready=" + to_str(ui_reuse.ready_frames(_editor_get("reuse_state"))))
   if gfx.get_active_backend_name() != "mock" {
      def rs = gfx.renderer_frame_stats()
      print("[editor:bench:renderer] backend=" + to_str(rs.get("backend", "")) +
         " draws=" + to_str(rs.get("draws", 0)) +
         " glyphs=" + to_str(rs.get("prim_text_glyphs", 0)) +
         " begin_ms=" + to_str(rs.get("begin_ms", 0.0)) +
         " end_ms=" + to_str(rs.get("end_ms", 0.0)) +
         " flush_ms=" + to_str(rs.get("flush_ms", 0.0)) +
         " syncpc_ms=" + to_str(rs.get("syncpc_ms", 0.0)))
   }
   0
}

fn _set_cursor_kind(str kind) int {
   if to_str(_editor_get("cursor_kind")) == kind { return 0 }
   _editor_values["cursor_kind"] = kind
   window.set_cursor(_editor_get("win"), kind == "resize-ew" ? cursor_resize : (kind == "resize-ns" ? cursor_resize_ns : kind == "arrow" ? cursor_arrow : cursor_text))
   0
}

fn _next_event() any {
   window.check_event(window.get_win(_editor_get("win")))
}

fn _editor_icon(str name,f64 size) any {
   if gfx.get_backend_type() == RENDER_BACKEND_MOCK { return -1 }
   def pixels = icons.sprite_pixels(size)
   def sprite = icons.icon_sprite(name,pixels)
   if is_dict(sprite) || name=="file" { return sprite }
   icons.icon_sprite("file",pixels)
}

fn _draw_icon(str name, f64 x, f64 y, f64 size, any tint=C_TEXT) int {
   if size <= 0.0 { return 0 }
   if gfx.get_backend_type() == RENDER_BACKEND_MOCK {
      if !MOCK_BENCH_FAST { _stroke_rect(x, y, size, size, tint, 1.0) }
      return 0
   }
   def sprite = _editor_icon(name,size)
   if !is_dict(sprite) { return 0 }
   def int tex = int(sprite.get("tex", -1))
   if tex < 0 { return 0 }
   def list uv = sprite.get("uv", [0.0, 0.0, 1.0, 1.0])
   def f64 edge = float(sprite.get("px", size))
   def f64 offset = (size - edge) * 0.5
   def bool ink = bool(sprite.get("tintable", false))
   def f64 gain = EDITOR_ICON_GAIN
   ui_batch.draw_tex_uv(_snap_px(x + offset), _snap_px(y + offset), edge, edge, tex,
      float(uv.get(0, 0.0)), float(uv.get(1, 0.0)), float(uv.get(2, 1.0)), float(uv.get(3, 1.0)),
      ink ? _color_at(tint, 0) : gain, ink ? _color_at(tint, 1) : gain, ink ? _color_at(tint, 2) : gain)
   0
}

fn _editor_file_icon(dict e) str {
   documents.icon(e)
}

fn _editor_symbol_icon(str kind) str {
   match kind {
      "fn" -> "callable"
      "struct" -> "collections"
      "enum" -> "dict"
      "module" -> "mod"
      "main" -> "play"
      "def", "mut" -> "tag"
      _ -> "atom"
   }
}

fn _fit_chrome_text(int font, str text, f64 width, str suffix="...") str {
   if width <= 0.0 || text.len == 0 { return "" }
   if _measure_ui(font, text, float(str.utf8_len(text)) * 8.0) <= width { return text }
   if _measure_ui(font, suffix, 24.0) > width { return "" }
   mut int lo = 0
   mut int hi = str.utf8_len(text)
   while lo < hi {
      def int mid = (lo + hi + 1) / 2
      def candidate = str.utf8_slice(text, 0, mid) + suffix
      if _measure_ui(font, candidate, float(mid + 3) * 8.0) <= width { lo = mid }
      else { hi = mid - 1 }
   }
   str.utf8_slice(text, 0, lo) + suffix
}

fn _fit_file_tab(int font, str label, f64 width) str {
   if _measure_ui(font, label, float(label.len) * 8.0) <= width { return label }
   def ext = ospath.extname(label)
   def suffix = ext.len > 0 && ext.len <= 6 && _measure_ui(font, ext, 0.0) + 32.0 <= width ? "…" + ext : "…"
   _fit_chrome_text(font, label, width, suffix)
}

fn _layout_sw(dict lay) f64 {
   if lay.contains("md_x") { return float(lay["md_x"])+float(lay["md_w"]) }
   float(lay.get("edit_x", 0.0)) + float(lay.get("edit_w", 0.0))
}

fn _layout_sh(dict lay) f64 {
   float(lay.get("status_y", 0.0)) + float(lay.get("status_h", _status_h()))
}

fn _fit_rect(f64 x, f64 y, f64 w, f64 h, f64 sw, f64 sh, f64 margin=8.0) list {
   chrome.fit_rect(x,y,w,h,sw,sh,margin)
}

fn _code_scaled_rect(list r) list {
   mut list out=[]
   for i in range(r.len) { out=__append(out,i<4 ? _ui_px(float(r[i])) : r[i]) }
   out
}

fn _palette_rect(f64 sw, f64 sh, int matches_len) list {
   _code_scaled_rect(chrome.palette_rect(sw/_code_ratio,sh/_code_ratio,matches_len,PALETTE_HEADER_H,PALETTE_ROW_H,PALETTE_DETAIL_H,PALETTE_MAX_ROWS,gui.overlay_offset("ed_palette",true)/_code_ratio))
}

fn _palette_contains(dict lay, f64 mx, f64 my) bool {
   if !pal.is_open(_editor_get("palette_state")) { return false }
   if !_gui_overlay_live { return false }
   def r=gui.window_rect("ed_palette")
   widgets.hit(mx,my,float(r.get(0,0.0)),float(r.get(1,0.0)),float(r.get(2,0.0)),float(r.get(3,0.0)))
}

fn _which_key_rect(f64 sw, f64 sh, int total) list {
   def status=bool(_editor_get("st").get("show_status",true)) ? _status_h() : 0.0
   _code_scaled_rect(chrome.which_key_rect(sw/_code_ratio,(sh-status)/_code_ratio,total,WHICH_KEY_ROW_H,WHICH_KEY_MAX_ROWS,gui.overlay_offset("ed_which_key",true)/_code_ratio))
}

fn _keymap_context() any {
   if !cmd.has_context_bindings() { return nil }
   def b = ed.current_buffer(_editor_get("st"))
   def bool readonly = bool(b.get("readonly", false))
   def bool file = to_str(b.get("path", "")).len > 0
   {"editor": true, "selection": _selection_any_valid(), "readonly": readonly, "writable": !readonly, "file": file, "scratch": !file}
}

fn _which_key_rows(str prefix) list {
   def context = _keymap_context()
   def int context_bits = !is_dict(context) ? 0 : 1 | (context.get("selection", false) ? 2 : 0) | (context.get("readonly", false) ? 4 : 0) | (context.get("file", false) ? 8 : 0)
   if prefix == to_str(_editor_get("which_key_prefix")) && int(_editor_values.get("which_key_context", 0)) == context_bits && is_list(_editor_get("which_key_rows_cache")) { return _editor_get("which_key_rows_cache") }
   _editor_values["which_key_prefix"] = prefix
   _editor_values["which_key_context"] = context_bits
   _editor_values["which_key_scroll"] = 0
   _editor_values["which_key_scroll_accum"] = 0.0
   _editor_values["which_key_rows_cache"] = cmd.which_key(prefix, context)
   _editor_get("which_key_rows_cache")
}

fn _which_key_contains(f64 sw, f64 sh, f64 mx, f64 my) bool {
   if !chord.pending(_editor_get("chord_state")) { return false }
   def rows = _which_key_rows(chord.describe(_editor_get("chord_state")))
   if rows.len <= 0 { return false }
   def r = _which_key_rect(sw, sh, rows.len)
   widgets.hit(mx, my, float(r.get(0, 0.0)), float(r.get(1, 0.0)), float(r.get(2, 0.0)), float(r.get(3, 0.0)))
}

fn _clamp_which_key_scroll(int total, int visible) int {
   def int visible_rows = visible > 0 ? visible : 1
   def int max_scroll = total > visible_rows ? total - visible_rows : 0
   _clamp_int(int(_editor_get("which_key_scroll")), 0, max_scroll)
}

fn _touch_content() int {
   _request_full_redraw(2)
   _editor_values["content_rev"] = int(_editor_get("content_rev")) + (1)
   _editor_values["semantic_path"] = ""
   _editor_values["semantic_requested_path"] = ""
   _editor_values["semantic_lines"] = dict(0)
   _editor_values["inlay_path"] = ""
   _editor_values["inlay_requested_path"] = ""
   _editor_values["inlay_lines"] = dict(0)
   _editor_values["code_lens_path"] = ""
   _editor_values["code_lens_requested_path"] = ""
   _editor_values["code_lens_lines"] = dict(0)
   _editor_values["fold_path"] = ""
   _editor_values["fold_requested_path"] = ""
   _editor_values["fold_ranges"] = []
   _editor_values["fold_collapsed"] = dict(0)
   _editor_values["blame_path"] = ""
   _editor_values["blame_lines"] = dict(0)
   _editor_values["blame_hunks"] = dict(0)
   _editor_values["git_inline_runs"] = []
   _editor_values["syntax_cache_rev"] = -1
   _editor_values["width_cache_rev"] = -1
   _editor_values["outline_cache_rev"] = -1
   _editor_values["definition_cache_rev"] = -1
   _editor_values["syntax_run_cache"] = borrow(dict(256))
   _editor_values["syntax_flat_cache"] = borrow(dict(256))
   _editor_values["width_cache"] = borrow(dict(512))
   _editor_values["find_content_rev"] = -1
   _editor_values["color_state"] = colorpicker.dismiss(_editor_get("color_state"))
   0
}

fn _invalidate_project_definitions() int {
   _editor_values["project_definition_cache_key"] = ""
   _editor_values["project_definition_cache"] = borrow(dict(512))
   _editor_values["project_definition_scanned"] = borrow(dict(256))
   _editor_values["project_definition_cache_complete"] = false
   0
}

fn _invalidate_text_metrics() int {
   _editor_values["syntax_cache_rev"] = -1
   _editor_values["width_cache_rev"] = -1
   _editor_values["modeline_cache_key"] = ""
   _editor_values["visible_runs_cache_key"] = ""
   _editor_values["syntax_run_cache"] = borrow(dict(256))
   _editor_values["syntax_flat_cache"] = borrow(dict(256))
   _editor_values["width_cache"] = borrow(dict(512))
   0
}

fn _editor_font_set() list {
   [int(_editor_get("font_title")), int(_editor_get("font_body")), int(_editor_get("font_small")), int(_editor_get("font_modeline"))]
}

fn _apply_editor_fonts() int {
   ;; Zoom can originate in a menu while the current frame still references
   ;; the previous handles. Drain its predecessor and retire on presentation.
   if _render_thread_handle { _editor_render_wait() }
   _retire_after_frame = _retire_after_frame.extend(_editor_font_set())
   _tree_draw_key, _outline_draw_key = "", ""
   _editor_values["font_title"] = _load_editor_font(TITLE_FONT_CANDIDATES, int(_editor_get("font_title_size")))
   _editor_values["font_body"] = _load_editor_font(UI_FONT_CANDIDATES, int(_editor_get("font_body_size")))
   _editor_values["font_small"] = _load_editor_font(CHROME_FONT_CANDIDATES, int(_editor_get("font_small_size")))
   _editor_values["font_modeline"] = _load_editor_font(MODELINE_FONT_CANDIDATES, int(_editor_get("font_modeline_size")))
   def body_advance = gfx.font_cell_advance(int(_editor_get("font_body")))
   def small_advance = gfx.font_cell_advance(int(_editor_get("font_small")))
   def modeline_advance = gfx.font_cell_advance(int(_editor_get("font_modeline")))
   _editor_values["FONT_BODY_ADV"] = body_advance >= 2.0 && body_advance <= float(int(_editor_get("font_body_size"))) * 2.0 ? body_advance : float(int(_editor_get("font_body_size"))) * 0.6
   _editor_values["FONT_SMALL_ADV"] = small_advance >= 2.0 && small_advance <= float(int(_editor_get("font_small_size"))) * 2.0 ? small_advance : float(int(_editor_get("font_small_size"))) * 0.6
   _editor_values["FONT_MODELINE_ADV"] = modeline_advance >= 2.0 && modeline_advance <= float(int(_editor_get("font_modeline_size"))) * 2.0 ? modeline_advance : float(int(_editor_get("font_modeline_size"))) * 0.6
   _editor_values["FONT_MODELINE_CLIP_ADV"] = _clamp_f64(float(_editor_get("FONT_MODELINE_ADV")) * 1.06, 4.0, 10000.0)
   _editor_values["term_state"] = termpane.set_font(_editor_get("term_state"), int(_editor_get("font_body")))
   _retire_keep = _editor_font_set().extend(scene_view.workspace_fonts())
   _invalidate_text_metrics()
   0
}

fn _code_font_px(int base) int { _clamp_int(int(float(base)*_code_ratio+0.5),8,96) }

fn _code_metrics(f64 effective) {
   _code_scale=effective
   _code_ratio=effective/0.85
   _editor_values["font_body_size"]=_code_font_px(FONT_BODY_SIZE)
   _editor_values["font_title_size"]=_code_font_px(FONT_TITLE_SIZE)
   _editor_values["font_small_size"]=_code_font_px(FONT_SMALL_SIZE)
   _editor_values["font_modeline_size"]=_code_font_px(FONT_MODELINE_SIZE)
   ;; Keep explicit font-size environment overrides readable, too.
   _code_line_h=float(int(max(_ui_px(22.0),float(_editor_get("font_body_size"))+_ui_px(6.0))+0.5))
   _code_status_h=float(int(max(_ui_px(27.0),float(_editor_get("font_modeline_size"))+_ui_px(8.0))+0.5))
   _code_top_h=max(_ui_px(TOP_H),float(_editor_get("font_modeline_size"))+_ui_px(8.0))
}

fn _code_monitor_dpi(f64 height=0.0) f64 {
   def win=_editor_get("win")
   def h=height>0.0 ? height : float(window.get_framebuffer_size(win).get(1,START_H))
   ui_app.app_dpi_scale_from_env_or_metrics(window.get_window_content_scale(win).get(0,1.0),h)
}

fn _sync_code_scale(f64 height=0.0,bool rebind=false) bool {
   ;; The lightweight sound player shares the code host metrics and fonts.
   if _editor_get("workspace")!="code" { return false }
   _code_dpi=_code_monitor_dpi(height)
   def f64 target=ui_app.app_effective_scale(_code_dpi,ui_app.app_preferred_zoom())
   def bool changed=ui_app.app_absf(target-_code_scale)>0.001
   if changed {
      _code_metrics(target)
      _apply_editor_fonts()
      _editor_values["md_key"]=""
      _editor_values["modeline_cells"]=[]
      _editor_values["inlay_hit_rects"]=[]
      _request_full_redraw(3)
   }
   if changed || rebind || gui.scale()!=target {
      gui.set_scale(target)
      gui.set_fonts(int(_editor_get("font_body")),int(_editor_get("font_title")),int(_editor_get("font_small")))
   }
   changed
}

fn _code_zoom_key(int k) int {
   def f64 current=ui_app.app_preferred_zoom()
   def f64 next=ui_app.app_ui_zoom_key(k,current,_code_monitor_dpi())
   if next<=0.0 { return 0 }
   if next!=current { _=ui_app.app_set_ui_zoom(next) }
   _=_sync_code_scale(0.0,true)
   _status("UI size "+to_str(int(next*100.0+0.5))+"%")
   0
}

fn _zoom_editor_font(int delta) int { _code_zoom_key(delta>0 ? key.KEY_EQUAL : key.KEY_MINUS) }

fn _reset_editor_font() int { _code_zoom_key(key.KEY_0) }

fn _line_limit(dict lay) int {
   mut f64 body_advance = float(float(_editor_get("FONT_BODY_ADV")))
   if body_advance < 1.0 { body_advance = 1.0 }
   def f64 limit = (float(lay.get("edit_w", 0.0))+float(lay.get("scroll_x",0.0))) / body_advance + float(LINE_DRAW_EXTRA_COLS)
   int(_clamp_f64(limit, 120.0, 1000000.0))
}

fn _draw_line_text(str line, int limit) str {
   if line.len <= limit { return line }
   str.str_slice(line, 0, limit > 3 ? limit - 3 : 0) + "..."
}

fn _highlight_on(str line) bool {
   line.len <= HIGHLIGHT_MAX_LINE_BYTES
}

fn _buffer_is_big(list lines) bool {
   lines.len > BIG_FILE_LINES
}

fn _follow_cursor() int {
   _editor_get("st")["scroll_follow"] = true
   0
}

fn _buffer_source_path(dict b) str {
   documents.source_path(b)
}

@returns_owned
fn _editor_context_entry() dict {
   def b = ed.current_buffer(_editor_get("st"))
   def path = _buffer_source_path(b)
   mut dict entry = dict(6)
   entry["scope"] = "editor"
   entry["name"] = to_str(b.get("name", "buffer"))
   entry["path"] = path
   entry["rel"] = path.len > 0 ? path : to_str(b.get("name", "buffer"))
   entry["dir"] = false
   entry["kind"] = to_str(b.get("kind", "file"))
   entry
}

fn _open_context(f64 x, f64 y, dict entry, str scope) int {
   mut e = is_dict(entry) ? clone(entry) : dict(8)
   e["scope"] = scope
   gui.reset_window_scroll("ed_context")
   _editor_values["context_state"] = prompt.context_open(_editor_get("context_state"), x, y, e)
   _editor_values["palette_state"] = pal.dismiss(_editor_get("palette_state"))
   0
}

@returns_owned
fn _timeline_context_entry(any row) dict {
   def typ = to_str(row.get(0, ""))
   if typ == "command" {
      mut dict command_entry = dict(6)
      command_entry["type"] = "command"
      command_entry["name"] = to_str(row.get(1, "command"))
      command_entry["id"] = to_str(row.get(2, ""))
      command_entry["path"] = ""
      command_entry["rel"] = to_str(row.get(2, ""))
      command_entry["dir"] = false
      return command_entry
   }
   def path = to_str(row.get(2, ""))
   mut dict file_entry = dict(6)
   file_entry["type"] = "file"
   file_entry["name"] = to_str(row.get(1, ospath.basename(path)))
   file_entry["path"] = path
   file_entry["rel"] = path
   file_entry["dir"] = false
   file_entry["kind"] = session.file_kind(path)
   file_entry
}

fn _is_svg_path(str path) bool {
   def str ext = str.lower(ospath.extname(path))
   ext == ".svg"
}

fn _svg_attr(str src, str name) str {
   def marker = name + "="
   def idx = str.find(src, marker)
   if idx < 0 { return "" }
   def qpos = idx + marker.len
   if qpos >= src.len { return "" }
   def q = load8(src, qpos)
   if q != 34 && q != 39 { return "" }
   mut end = qpos + 1
   while end < src.len && load8(src, end) != q { end += 1 }
   end > qpos + 1 ? str.str_slice(src, qpos + 1, end) : ""
}

@returns_owned
fn _svg_meta_lines(str path, any im=0) list {
   def src = session.read_text(path)
   def width = _svg_attr(src, "width")
   def height = _svg_attr(src, "height")
   def viewbox = _svg_attr(src, "viewBox")
   mut lines = [
      "type: SVG vector",
      "path: " + path,
      "backend: " + (svg_img.available() ? svg_img.backend_name() : "unavailable"),
      "bytes: " + to_str(src.len)
   ]
   if im && is_dict(im) {
      lines = lines.append("raster: " + to_str(int(im.get("width", 0))) + "x" + to_str(int(im.get("height", 0))))
   }
   if width.len > 0 || height.len > 0 { lines = lines.append("declared: " + width + " x " + height) }
   if viewbox.len > 0 { lines = lines.append("viewBox: " + viewbox) }
   if !svg_img.available() {
      def err = svg_img.last_error()
      if err.len > 0 { lines = lines.append("note: " + err) }
   }
   lines
}

fn _svg_preview_tex(str path) int {
   def im = svg_img.load_path(path)
   if !im || !is_dict(im) {
      return -1
   }
   def tex = icons.stable_texture_id(gfx.texture_upload_image_ex(im, path, 37, false, false, 1, 33071, 33071, "editor_svg:" + path, true))
   _editor_get("image_preview_cache")[path] = tex
   tex
}

fn _image_preview_tex(str path) int {
   if path.len <= 0 { return -1 }
   if _editor_get("image_preview_cache").contains(path) {
      def cached = int(_editor_get("image_preview_cache").get(path, -1))
      if cached > 0 {
         def sz = gfx.texture_size(cached)
         if is_list(sz) && int(sz.get(0, 0)) > 0 && int(sz.get(1, 0)) > 0 { return cached }
         _editor_values["image_preview_cache"] = _editor_get("image_preview_cache").delete(path)
      }
      if cached == -2 { return -1 }
   }
   _editor_render_wait()
   ;; GL textures must be created with the context current on this thread.
   def resume=!!_render_thread_handle && gfx.get_active_backend_name()=="opengl"
   if resume { _editor_render_stop() }
   defer { if resume { _start_render_worker() } }
   if _is_svg_path(path) {
      def tex=_svg_preview_tex(path)
      if tex<=0 { _editor_get("image_preview_cache")[path]=-2 }
      return tex
   }
   ;; Immutable, display-space image preview; never compress live editor
   ;; surfaces or font atlases. BC7 keeps the full RGBA image.
   def tex = gfx.texture_load_ex(path, 37, false, true, 1, 33071, 33071, true, "hero")
   _editor_get("image_preview_cache")[path] = tex>0 ? tex : -2
   tex
}

fn _release_image_preview_cache() int {
   def keys = dict_keys(_editor_get("image_preview_cache"))
   mut i = 0
   while i < keys.len {
      def tex = int(_editor_get("image_preview_cache").get(keys.get(i), -1))
      if tex > 0 { gfx.texture_destroy(tex) }
      i += 1
   }
   _editor_values["image_preview_cache"] = borrow(dict(32))
   _editor_values["md_key"]=""
   0
}

fn _draw_svg_metadata(dict lay, dict b, int tex, f64 iw, f64 ih) bool {
   def path = _buffer_source_path(b)
   if !_is_svg_path(path) { return false }
   def x = float(lay.get("edit_x", 0.0))
   def y = float(lay.get("edit_y", 0.0))
   def w = float(lay.get("edit_w", 0.0))
   def h = float(lay.get("edit_h", 0.0))
   def pad = 12.0
   _fill_rect(x + pad, y + pad, w - pad * 2.0, h - pad * 2.0, C_PANE_2)
   _stroke_rect(x + pad, y + pad, w - pad * 2.0, h - pad * 2.0, C_LINE_2, 1.0)
   if tex > 0 && iw > 0.0 && ih > 0.0 {
      def f64 max_w = _clamp_f64(w * 0.46, 64.0, 1000000.0)
      def f64 max_h = _clamp_f64(h - 92.0, 64.0, 1000000.0)
      mut f64 scale = max_w / iw
      def f64 scale_h = max_h / ih
      if scale_h < scale { scale = scale_h }
      _draw_tex_rect(tex, x + pad + 12.0, y + pad + 14.0, iw * scale, ih * scale, gfx.WHITE)
   } else {
      _draw_icon("image", x + pad + 24.0, y + pad + 24.0, 44.0, C_WARN)
      _text(int(_editor_get("font_body")), "SVG preview unavailable", x + pad + 82.0, y + pad + 24.0, C_WARN)
   }
   mut lines = _svg_meta_lines(path, 0)
   if tex > 0 { lines = lines.append("texture: " + to_str(int(iw)) + "x" + to_str(int(ih))) }
   def f64 mx = x + (tex > 0 ? _clamp_f64(w * 0.53, 220.0, 1000000.0) : pad + 82.0)
   mut i = 0
   while i < lines.len && y + pad + 50.0 + float(i) * 20.0 < y + h - pad {
      def int text_cols = int(_clamp_f64((x + w - pad - mx) / 7.2, 12.0, 1000000.0))
      _text(i == 0 ? int(_editor_get("font_body")) : int(_editor_get("font_small")), widgets.preview(to_str(lines.get(i, "")), text_cols), mx, y + pad + 24.0 + float(i) * 20.0, i == 0 ? C_ACCENT_2 : C_MUTED)
      i += 1
   }
   true
}

fn _draw_svg_preview(dict lay, dict b, int tex, f64 iw, f64 ih) bool {
   def path = _buffer_source_path(b)
   if !_is_svg_path(path) { return false }
   if tex <= 0 || iw <= 0.0 || ih <= 0.0 { return _draw_svg_metadata(lay, b, tex, iw, ih) }
   def x = float(lay.get("edit_x", 0.0))
   def y = float(lay.get("edit_y", 0.0))
   def w = float(lay.get("edit_w", 0.0))
   def h = float(lay.get("edit_h", 0.0))
   def f64 pad = 12.0
   def f64 label_h = 46.0
   def f64 meta_h = 38.0
   def f64 avail_w = _clamp_f64(w - pad * 2.0, 16.0, 1000000.0)
   def f64 avail_h = _clamp_f64(h - pad * 2.0 - label_h - meta_h, 16.0, 1000000.0)
   mut f64 scale = avail_w / iw
   def f64 scale_h = avail_h / ih
   if scale_h < scale { scale = scale_h }
   def f64 draw_w = max(1.0, iw * scale)
   def f64 draw_h = max(1.0, ih * scale)
   def f64 ix = x + (w - draw_w) * 0.5
   def f64 iy = y + pad + (avail_h - draw_h) * 0.5
   _fill_rect(x + pad, y + pad, w - pad * 2.0, h - pad * 2.0, C_PANE_2)
   _stroke_rect(x + pad, y + pad, w - pad * 2.0, h - pad * 2.0, C_LINE_2, 1.0)
   _draw_tex_rect(tex, ix, iy, draw_w, draw_h, gfx.WHITE)
   def name = to_str(b.get("name", ospath.basename(path)))
   def lines = _svg_meta_lines(path, 0)
   def declared = lines.len > 4 ? to_str(lines.get(4, "")) : "SVG vector"
   def info = "rendered " + to_str(int(iw)) + "x" + to_str(int(ih)) + "  " + declared + "  " + path
   _text(int(_editor_get("font_body")), widgets.preview(name, int(_clamp_f64((w - pad * 2.0) / 9.0, 8.0, 1000000.0))), x + pad + 12.0, y + h - pad - 42.0, C_ACCENT_2)
   _text(int(_editor_get("font_small")), widgets.preview(info, int(_clamp_f64((w - pad * 2.0) / 7.0, 8.0, 1000000.0))), x + pad + 12.0, y + h - pad - 20.0, C_DIM)
   true
}

fn _image_probe_path() str {
   "build/cache/editor_image_probe.svg"
}

fn _write_image_probe_fixture() str {
   def path = _image_probe_path()
   def src = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"96\" height=\"64\" viewBox=\"0 0 96 64\"><rect width=\"96\" height=\"64\" fill=\"#101014\"/><circle cx=\"32\" cy=\"32\" r=\"20\" fill=\"#8bdc9a\"/><path d=\"M52 14 L82 50 H52 Z\" fill=\"#ffd166\"/></svg>"
   file_write(path, src)
   path
}

fn _draw_image_preview(dict lay, dict b) bool {
   if to_str(b.get("kind", "")) != "image" { return false }
   def path = _buffer_source_path(b)
   def tex = _image_preview_tex(path)
   if _is_svg_path(path) {
      def sz = tex > 0 ? gfx.texture_size(tex) : [0, 0]
      return _draw_svg_preview(lay, b, tex, float(sz.get(0, 0)), float(sz.get(1, 0)))
   }
   if tex <= 0 { return false }
   def sz = gfx.texture_size(tex)
   def iw = float(sz.get(0, 0))
   def ih = float(sz.get(1, 0))
   if iw <= 0.0 || ih <= 0.0 { return false }
   def x = float(lay.get("edit_x", 0.0))
   def y = float(lay.get("edit_y", 0.0))
   def w = float(lay.get("edit_w", 0.0))
   def h = float(lay.get("edit_h", 0.0))
   def f64 pad = 12.0
   def f64 label_h = 42.0
   def f64 avail_w = _clamp_f64(w - pad * 2.0, 16.0, 1000000.0)
   def f64 avail_h = _clamp_f64(h - pad * 2.0 - label_h, 16.0, 1000000.0)
   mut f64 scale = avail_w / iw
   def f64 scale_h = avail_h / ih
   if scale_h < scale { scale = scale_h }
   def f64 draw_w = iw * scale
   def f64 draw_h = ih * scale
   def f64 ix = x + (w - draw_w) * 0.5
   def f64 iy = y + pad + (avail_h - draw_h) * 0.5
   _fill_rect(x + pad, y + pad, w - pad * 2.0, h - pad * 2.0, C_PANE_2)
   _stroke_rect(x + pad, y + pad, w - pad * 2.0, h - pad * 2.0, C_LINE_2, 1.0)
   _draw_tex_rect(tex, ix, iy, draw_w, draw_h, gfx.WHITE)
   def name = to_str(b.get("name", ospath.basename(path)))
   def info = to_str(int(iw)) + "x" + to_str(int(ih)) + "  " + path
   _text(int(_editor_get("font_body")), widgets.preview(name, int(_clamp_f64((w - pad * 2.0) / 9.0, 8.0, 1000000.0))), x + pad + 12.0, y + h - pad - 38.0, C_ACCENT_2)
   _text(int(_editor_get("font_small")), widgets.preview(info, int(_clamp_f64((w - pad * 2.0) / 7.0, 8.0, 1000000.0))), x + pad + 12.0, y + h - pad - 18.0, C_DIM)
   true
}

fn _git_color(str code) any {
   if code == "??" { return C_CYAN }
   if str.str_contains(code, "D") { return C_WARN }
   if str.str_contains(code, "A") { return C_OK }
   if str.str_contains(code, "R") { return C_ACCENT_2 }
   if str.str_contains(code, "M") { return C_WARN }
   C_DIM
}

fn _status(str msg) int {
   _editor_values["st"] = session.set_status(_editor_get("st"), msg)
   _editor_values["ui_state"] = interact.message(_editor_get("ui_state"), msg)
   0
}

@returns_owned
fn _cache_parse(str raw) dict {
   def rows = str.split(raw, "\n")
   def int cap = _clamp_int(rows.len * 2, 64, 1000000)
   mut out = dict(cap)
   mut i = 0
   while i < rows.len {
      def line = str.strip(to_str(rows.get(i, "")))
      def eq = str.find(line, "=")
      if eq > 0 {
         out[str.str_slice(line, 0, eq)] = str.str_slice(line, eq + 1, line.len)
      }
      i += 1
   }
   out
}

fn _cache_value(any raw, str key_name, str fallback) str {
   if is_dict(raw) { return to_str(raw.get(key_name, fallback)) }
   def prefix = key_name + "="
   def rows = str.split(raw, "\n")
   mut i = 0
   while i < rows.len {
      def line = str.strip(to_str(rows.get(i, "")))
      if str.startswith(line, prefix) { return str.str_slice(line, prefix.len, line.len) }
      i += 1
   }
   fallback
}

fn _cache_bool(any raw, str key_name, bool fallback) bool {
   def str v = str.lower(str.strip(_cache_value(raw, key_name, fallback ? "1" : "0")))
   v == "1" || v == "true" || v == "on" || v == "yes"
}

fn _cache_float(any raw, str key_name, f64 fallback, f64 lo, f64 hi) f64 {
   def v = str.strip(_cache_value(raw, key_name, ""))
   if v.len <= 0 { return fallback }
   _clamp_f64(float(str.atof(v)), lo, hi)
}

fn _cache_int(any raw, str key_name, int fallback, int lo, int hi) int {
   def v = str.strip(_cache_value(raw, key_name, ""))
   if v.len <= 0 { return fallback }
   _clamp_int(int(str.atoi(v)), lo, hi)
}

fn _cache_decode(any raw, str key_name) str {
   def v = str.strip(_cache_value(raw, key_name, ""))
   v.len > 0 ? b64.decode64(v) : ""
}

fn _cache_encode(str value) str {
   b64.encode64(value)
}

fn _cache_project_op(any raw, str prefix, int idx) dict {
   def p = prefix + "_" + to_str(idx) + "_"
   def action = _cache_value(raw, p + "action", "")
   if action.len <= 0 { return dict(0) }
   mut dict op = dict(7)
   op["action"] = action
   op["src_rel"] = _cache_decode(raw, p + "src_rel")
   op["src_path"] = _cache_decode(raw, p + "src_path")
   op["trash_path"] = _cache_decode(raw, p + "trash_path")
   op["name"] = _cache_decode(raw, p + "name")
   op["dir"] = _cache_bool(raw, p + "dir", false)
   op["time"] = _cache_value(raw, p + "time", "0")
   op
}

fn _restore_project_ops(any raw) int {
   def int undo_count = _cache_int(raw, "project_op_undo_count", 0, 0, 128)
   def int redo_count = _cache_int(raw, "project_op_redo_count", 0, 0, 128)
   mut undo = []
   mut redo = []
   mut int i = 0
   while i < undo_count {
      def op = _cache_project_op(raw, "project_op_undo", i)
      if is_dict(op) && op.len > 0 { undo = undo.append(op) }
      i += 1
   }
   i = 0
   while i < redo_count {
      def op2 = _cache_project_op(raw, "project_op_redo", i)
      if is_dict(op2) && op2.len > 0 { redo = redo.append(op2) }
      i += 1
   }
   if undo.len > 0 || redo.len > 0 { _editor_values["project_state"] = project.set_file_history(_editor_get("project_state"), undo, redo) }
   0
}

fn _cache_append_project_ops(list rows, str prefix, list ops) list {
   def int count = int(min(ops.len, 128))
   rows = rows.append(prefix + "_count=" + to_str(count))
   mut int i = 0
   while i < count {
      def op = ops.get(i, dict(8))
      def p = prefix + "_" + to_str(i) + "_"
      rows = rows.append(p + "action=" + to_str(op.get("action", "")))
      rows = rows.append(p + "src_rel=" + _cache_encode(to_str(op.get("src_rel", ""))))
      rows = rows.append(p + "src_path=" + _cache_encode(to_str(op.get("src_path", ""))))
      rows = rows.append(p + "trash_path=" + _cache_encode(to_str(op.get("trash_path", ""))))
      rows = rows.append(p + "name=" + _cache_encode(to_str(op.get("name", ""))))
      rows = rows.append(p + "dir=" + (bool(op.get("dir", false)) ? "1" : "0"))
      rows = rows.append(p + "time=" + to_str(op.get("time", "0")))
      i += 1
   }
   rows
}

fn _restore_session_allowed() bool {
   if common.env_truthy("NYTRIX_UI_REPLAY") || probe_flags.get("BUFFER_SEARCH", false) { return false }
   cli.args().len <= 1 && !probe_flags.get("INPUT", false) && !probe_flags.get("CONTEXT", false) && !probe_flags.get("TERMINAL", false) && !probe_flags.get("TERMINAL_DUMP", false) && !probe_flags.get("SYNTAX", false) && !probe_flags.get("NAV", false) && !probe_flags.get("UNDO", false) && !probe_flags.get("ESCAPE", false) && !probe_flags.get("MODELINE", false) && !probe_flags.get("CHORD", false) && !probe_flags.get("FIND", false) && !probe_flags.get("PALETTE", false) && !probe_flags.get("POPUPS", false) && !probe_flags.get("WHICH_KEY", false) && !probe_flags.get("MULTICURSOR", false) && !probe_flags.get("ZOOM", false) && !probe_flags.get("SCROLLBAR", false) && !probe_flags.get("GOTO", false) && !probe_flags.get("GIT", false) && !probe_flags.get("TAB", false) && !probe_flags.get("SELECT", false) && !probe_flags.get("TEXTGRID", false) && !probe_flags.get("IMAGE", false) && !probe_flags.get("BENCH", false)
}

@returns_owned
fn _restore_cached_buffers(any raw) list {
   mut args=["editor"]
   def count=_cache_int(raw,"buffer_count",0,0,128)
   for i in range(count) { args=args.append(_cache_decode(raw,"buffer_"+to_str(i))) }
   if args.len==1 { return [] }
   def restored=session.seed_buffers(args,"")
   if restored.len==1 && _buffer_source_path(restored[0])=="" { return [] }
   restored
}

fn _select_cached_active(any raw) int {
   def bs = _editor_get("st").get("buffers", [])
   if bs.len <= 0 { return 0 }
   def active=session.buffer_index_for_path(_editor_get("st"),_cache_decode(raw,"active_path"))
   if active>=0 { return active }
   _cache_int(raw, "active", int(_editor_get("st").get("active", 0)), 0, bs.len - 1)
}

fn _valid_focus(str pane) bool {
   pane == "editor" || pane == "project" || pane == "terminal"
}

@returns_owned
fn _session_paths() list {
   mut out = []
   def bs = _editor_get("st").get("buffers", [])
   mut i = 0
   while i < bs.len && out.len < 64 {
      def path = _buffer_source_path(bs.get(i, {}))
      if path.len > 0 && file_exists(path) { out = out.append(path) }
      i += 1
   }
   out
}

fn _restore_project_open(any raw) int {
   def count = _cache_int(raw, "project_open_count", 0, 0, 4096)
   mut open = dict(max(32, count * 2))
   mut i = 0
   while i < count {
      def rel = _cache_decode(raw, "project_open_" + to_str(i))
      if rel.len > 0 { open[rel] = _cache_bool(raw, "project_open_val_" + to_str(i), true) }
      i += 1
   }
   if count > 0 {
      _editor_get("project_state")["open"] = open
      _editor_values["project_state"] = project.refresh(_editor_get("project_state"))
      _editor_get("st")["project_loaded"] = true
   }
   0
}

fn _restore_terminal(any raw) int {
   if !_cache_bool(raw, "term_open", false) { return 0 }
   def m = _cache_value(raw, "term_mode", "terminal")
   if m == "repl" { _editor_values["term_state"] = termpane.open_repl(_editor_get("term_state")) }
   else { _editor_values["term_state"] = termpane.open_shell(_editor_get("term_state")) }
   0
}

fn _load_ui_cache() int {
   if !_restore_session_allowed() { return 0 }
   match file_read(EDITOR_CACHE_PATH) {
      ok(raw_any) -> {
         def raw = to_str(raw_any)
         def cache = _cache_parse(raw)
         _restore_project_open(cache)
         _restore_project_ops(cache)
         def restored = _restore_cached_buffers(cache)
         if restored.len > 0 { _editor_values["st"] = ed.state(restored) }
         _editor_get("st")["show_project"] = _cache_bool(cache, "show_project", bool(_editor_get("st").get("show_project", true)))
         _editor_get("st")["show_outline"] = _cache_bool(cache, "show_outline", bool(_editor_get("st").get("show_outline", true)))
         _editor_get("st")["show_hierarchy"] = _cache_bool(cache, "show_hierarchy", bool(_editor_get("st").get("show_hierarchy", true)))
         _editor_get("st")["show_status"] = _cache_bool(cache, "show_status", bool(_editor_get("st").get("show_status", true)))
         _editor_get("st")["show_titlebar"] = _cache_bool(cache, "show_titlebar", bool(_editor_get("st").get("show_titlebar", true)))
         _editor_get("st")["show_line_numbers"] = _cache_bool(cache, "show_line_numbers", bool(_editor_get("st").get("show_line_numbers", true)))
         _editor_get("st")["show_indent_guides"] = _cache_bool(cache, "show_indent_guides", bool(_editor_get("st").get("show_indent_guides", false)))
         _editor_get("st")["rail_w"] = _cache_float(cache, "rail_w", float(_editor_get("st").get("rail_w", 250.0)), RAIL_MIN_W, PANE_MAX)
         _editor_get("st")["rail_split"] = _cache_float(cache, "rail_split", float(_editor_get("st").get("rail_split", 0.0)), 0.0, 0.95)
         _editor_get("st")["term_h"] = _cache_float(cache, "term_h", float(_editor_get("st").get("term_h", 220.0)), DOCK_MIN_H, PANE_MAX)
         def tab = _cache_value(cache, "rail_tab", to_str(_editor_get("st").get("rail_tab", "files")))
         ;; Old sessions may remember the retired Input rail tab.
         _editor_get("st")["rail_tab"] = _normalize_rail_tab(tab)
         _editor_values["st"] = ed.select_buffer(_editor_get("st"), _select_cached_active(cache))
         _editor_get("st")["cursor_line"] = _cache_int(cache, "cursor_line", int(_editor_get("st").get("cursor_line", 0)), 0, 100000000)
         _editor_get("st")["cursor_col"] = _cache_int(cache, "cursor_col", int(_editor_get("st").get("cursor_col", 0)), 0, 100000000)
         _editor_get("st")["scroll"] = _cache_int(cache, "scroll", int(_editor_get("st").get("scroll", 0)), 0, 100000000)
         _editor_get("st")["tree_scroll"] = _cache_int(cache, "tree_scroll", int(_editor_get("st").get("tree_scroll", 0)), 0, 1000000)
         _editor_get("st")["outline_scroll"] = _cache_int(cache, "outline_scroll", int(_editor_get("st").get("outline_scroll", 0)), 0, 1000000)
         _editor_get("st")["git_scroll"] = _cache_int(cache, "git_scroll", int(_editor_get("st").get("git_scroll", 0)), 0, 1000000)
         _editor_get("st")["timeline_scroll"] = _cache_int(cache, "timeline_scroll", int(_editor_get("st").get("timeline_scroll", 0)), 0, 1000000)
         def focus = _cache_value(cache, "focus", to_str(_editor_get("st").get("focus", "editor")))
         if _valid_focus(focus) { _editor_get("st")["focus"] = focus }
         _restore_terminal(cache)
         if to_str(_editor_get("st").get("focus", "editor")) != "terminal" { _editor_get("term_state")["focus"] = false }
         _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
         _editor_get("st")["scroll_follow"] = false
      }
      err(_) -> { }
   }
   0
}

fn _save_ui_cache() int {
   if !_restore_session_allowed() { return 0 }
   mut rows = [
      "show_project=" + (bool(_editor_get("st").get("show_project", true)) ? "1" : "0"),
      "show_outline=" + (bool(_editor_get("st").get("show_outline", true)) ? "1" : "0"),
      "show_hierarchy=" + (bool(_editor_get("st").get("show_hierarchy", true)) ? "1" : "0"),
      "show_status=" + (bool(_editor_get("st").get("show_status", true)) ? "1" : "0"),
      "show_titlebar=" + (bool(_editor_get("st").get("show_titlebar", true)) ? "1" : "0"),
      "show_line_numbers=" + (bool(_editor_get("st").get("show_line_numbers", true)) ? "1" : "0"),
      "show_indent_guides=" + (bool(_editor_get("st").get("show_indent_guides", false)) ? "1" : "0"),
      "rail_w=" + to_str(float(_editor_get("st").get("rail_w", 250.0))),
      "rail_split=" + to_str(float(_editor_get("st").get("rail_split", 0.0))),
      "term_h=" + to_str(float(_editor_get("st").get("term_h", 220.0))),
      "rail_tab=" + to_str(_editor_get("st").get("rail_tab", "files")),
      "active=" + to_str(int(_editor_get("st").get("active", 0))),
      "active_path=" + _cache_encode(_current_path()),
      "cursor_line=" + to_str(int(_editor_get("st").get("cursor_line", 0))),
      "cursor_col=" + to_str(int(_editor_get("st").get("cursor_col", 0))),
      "scroll=" + to_str(int(_editor_get("st").get("scroll", 0))),
      "tree_scroll=" + to_str(int(_editor_get("st").get("tree_scroll", 0))),
      "outline_scroll=" + to_str(int(_editor_get("st").get("outline_scroll", 0))),
      "git_scroll=" + to_str(int(_editor_get("st").get("git_scroll", 0))),
      "timeline_scroll=" + to_str(int(_editor_get("st").get("timeline_scroll", 0))),
      "focus=" + to_str(_editor_get("st").get("focus", "editor")),
      "term_open=" + (_terminal_open() ? "1" : "0"),
      "term_mode=" + termpane.mode(_editor_get("term_state"))
   ]
   def paths = _session_paths()
   rows = rows.append("buffer_count=" + to_str(paths.len))
   mut int i = 0
   while i < paths.len {
      rows = rows.append("buffer_" + to_str(i) + "=" + _cache_encode(to_str(paths.get(i, ""))))
      i += 1
   }
   def open_map_raw = _editor_get("project_state").get("open", dict(8))
   def open_map = is_dict(open_map_raw) ? open_map_raw : dict(8)
   def open_keys = dict_keys(open_map)
   def int open_count = int(min(open_keys.len, PROJECT_OPEN_CACHE_LIMIT))
   rows = rows.append("project_open_count=" + to_str(open_count))
   i = 0
   while i < open_count {
      def rel = to_str(open_keys.get(i, ""))
      rows = rows.append("project_open_" + to_str(i) + "=" + _cache_encode(rel))
      rows = rows.append("project_open_val_" + to_str(i) + "=" + (bool(open_map.get(rel, true)) ? "1" : "0"))
      i += 1
   }
   rows = _cache_append_project_ops(rows, "project_op_undo", project.file_undo_stack(_editor_get("project_state")))
   rows = _cache_append_project_ops(rows, "project_op_redo", project.file_redo_stack(_editor_get("project_state")))
   def body = str.join(rows, "\n") + "\n"
   match file_write(EDITOR_CACHE_PATH, body) { ok(_) -> { } err(_) -> { } }
   0
}

fn _current_path() str { _buffer_source_path(ed.current_buffer(_editor_get("st"))) }

fn _current_text() str { ed.join_lines(ed.current_lines(_editor_get("st"))) }

fn _find_refresh_now() int {
   _editor_values["find_state"] = find.refresh(_editor_get("find_state"), ed.current_lines(_editor_get("st")), int(_editor_get("st").get("cursor_line", 0)), int(_editor_get("st").get("cursor_col", 0)))
   _editor_values["find_content_rev"] = int(_editor_get("content_rev"))
   0
}

fn _find_refresh_if_needed() int {
   if find.is_open(_editor_get("find_state")) && int(_editor_get("find_content_rev")) != int(_editor_get("content_rev")) { _find_refresh_now() }
   0
}

fn _find_message() str {
   def err = find.error(_editor_get("find_state"))
   err.len > 0 ? "find: bad regex" : "find " + find.summary(_editor_get("find_state"))
}

fn _find_open() int {
   def old = find.query(_editor_get("find_state"))
   def selected=_selected_text_all()
   def seed=selected.len>0 && selected.len<=160 && !str.str_contains(selected,"\n") ? selected : (old.len>0 ? old : _word_at_cursor())
   if seed.len > 0 { _editor_values["find_state"] = find.set_query(_editor_get("find_state"), seed) }
   _editor_values["find_state"] = find.open(_editor_get("find_state"))
   _editor_get("find_state")["field"]="find"
   _editor_values["find_focus"]=true
   _editor_values["context_state"] = prompt.context_close(_editor_get("context_state"))
   _editor_values["palette_state"] = pal.dismiss(_editor_get("palette_state"))
   _completion_close()
   _find_refresh_now()
   _status(seed.len > 0 ? _find_message() : "find")
   0
}

fn _find_replace_open() int {
   _find_open()
   _editor_values["find_state"] = find.show_replace(_editor_get("find_state"))
   _status("replace")
   0
}

fn _find_close() int {
   _editor_values["find_state"] = find.dismiss(_editor_get("find_state"))
   _status("find closed")
   0
}

fn _find_jump_current(bool announce=true) int {
   _find_refresh_if_needed()
   if find.count(_editor_get("find_state")) <= 0 {
      if announce { _status(_find_message()) }
      return 0
   }
   def cur = find.current(_editor_get("find_state"))
   _editor_get("st")["cursor_line"] = int(cur.get("line", 0))
   _editor_get("st")["cursor_col"] = int(cur.get("start", 0))
   _clear_selections()
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _follow_cursor()
   if announce { _status(_find_message()) }
   0
}

fn _find_step(int dir) int {
   if !find.is_open(_editor_get("find_state")) { _find_open() }
   if find.query(_editor_get("find_state")).len <= 0 { _status("find") return 0 }
   _find_refresh_if_needed()
   _editor_values["find_state"] = dir < 0 ? find.prev(_editor_get("find_state")) : find.next(_editor_get("find_state"))
   _find_jump_current(true)
}

fn _find_toggle(str what) int {
   if what == "regex" { _editor_values["find_state"] = find.toggle_regex(_editor_get("find_state")) }
   elif what == "case" { _editor_values["find_state"] = find.toggle_case(_editor_get("find_state")) }
   elif what == "word" { _editor_values["find_state"] = find.toggle_word(_editor_get("find_state")) }
   elif what == "replace" { _editor_values["find_state"] = find.toggle_replace(_editor_get("find_state")) }
   _editor_values["find_focus"]=true
   _find_refresh_now()
   _status(_find_message())
   0
}

fn _find_apply_replace(dict res, bool all=false) int {
   _editor_values["find_state"] = res.get("st", _editor_get("find_state"))
   def err = to_str(res.get("error", ""))
   if err.len > 0 || !bool(res.get("ok", false)) {
      _status("replace: " + (err.len > 0 ? err : "failed"))
      return 0
   }
   def n = int(res.get("count", 0))
   if n <= 0 { _status("replace: no matches") return 0 }
   _editor_values["hist"] = history.push(_editor_get("hist"), _editor_get("st"))
   _editor_values["st"] = ed.set_lines(_editor_get("st"), res.get("lines", ed.current_lines(_editor_get("st"))))
   _editor_get("st")["cursor_line"] = int(res.get("line", int(_editor_get("st").get("cursor_line", 0))))
   _editor_get("st")["cursor_col"] = int(res.get("col", int(_editor_get("st").get("cursor_col", 0))))
   _clear_selections()
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _touch_content()
   _find_refresh_now()
   _follow_cursor()
   _status(all ? ("replaced " + to_str(n)) : "replaced")
   0
}

fn _find_replace_current() int {
   if !find.is_open(_editor_get("find_state")) { _find_replace_open() }
   _find_refresh_now()
   _find_apply_replace(find.replace_current(_editor_get("find_state"), ed.current_lines(_editor_get("st"))), false)
}

fn _find_replace_all() int {
   if !find.is_open(_editor_get("find_state")) { _find_replace_open() }
   _find_refresh_now()
   _find_apply_replace(find.replace_all(_editor_get("find_state"), ed.current_lines(_editor_get("st"))), true)
}

fn _project_relative_path(str path) str {
   if path.len <= 0 { return "" }
   def root = str.str_replace(ospath.normalize(project.root(_editor_get("project_state"))), "\\", "/")
   def p = str.str_replace(ospath.normalize(path), "\\", "/")
   def prefix = root + "/"
   str.startswith(p, prefix) ? str.str_slice(p, prefix.len, p.len) : p
}

fn _copy_relative_path(str path) int {
   def rel = _project_relative_path(path)
   if rel.len <= 0 { _status("no path") return 0 }
   window.set_clipboard(_editor_get("win"), rel)
   _status("copied relative path")
   0
}

fn _lsp_sync_current(bool force=false) int {
   if !lsp.enabled_by_default() { return 0 }
   def b = ed.current_buffer(_editor_get("st"))
   if b.get("readonly", false) {
      if _editor_get("lsp_state").get("active", false) { _editor_values["lsp_state"] = lsp.stop(_editor_get("lsp_state")) }
      return 0
   }
   def path = _current_path()
   if path.len <= 0 { return 0 }
   def cur_path = to_str(_editor_get("lsp_state").get("path", ""))
   if !force && _editor_get("lsp_state").get("active", false) && cur_path == path { return 0 }
   _editor_values["lsp_state"] = lsp.start(_editor_get("lsp_state"), path, _current_text())
   0
}

fn _buffer_changed(bool force_lsp=true) int {
   _editor_values["md_pointer"]=false
   _editor_values["md_keyboard"]=false
   _editor_values["md_offset"]=0.0
   _editor_values["md_time"]=-1.0
   _editor_get("st")["drag_select"]=false
   _editor_values["md_edit"] = false
   _editor_values["md_key"] = ""
   _editor_values["md_rows"] = []
   _editor_values["md_anchor"] = -1
   _editor_values["md_scroll_accum"] = 0.0
   _request_full_redraw(2)
   _follow_cursor()
   _touch_content()
   if force_lsp { _lsp_sync_current(true) }
   0
}

fn _ensure_project_tree() int {
   if !bool(_editor_get("st").get("project_loaded", false)) {
      _editor_values["project_state"] = project.refresh(_editor_get("project_state"))
      _editor_get("st")["project_loaded"] = true
      _invalidate_project_definitions()
   }
   0
}

fn _refresh_project() {
   _editor_values["project_state"]=project.refresh_git(_editor_get("project_state"))
   def st=_editor_get("st")
   st["project_loaded"]=true
   st["git_loaded"]=true
   _invalidate_project_definitions()
   def host=_sidebar_host()
   if host.len>0 { files_workspace.sidebar_refresh(host) }
   _status("project refreshed")
}

fn _ensure_project_git() int {
   if !bool(_editor_get("st").get("git_loaded", false)) {
      _editor_values["project_state"] = project.refresh_status(_editor_get("project_state"))
      _editor_get("st")["git_loaded"] = true
   }
   0
}

fn _nav_location() list {
   [
      "",
      "",
      int(_editor_get("st").get("active", 0)),
      int(_editor_get("st").get("cursor_line", 0)),
      int(_editor_get("st").get("cursor_col", 0)),
      int(_editor_get("st").get("scroll", 0))
   ]
}

fn _nav_record_current() int {
   _editor_values["nav_live_loc"] = _nav_location()
   _editor_values["nav_live_idx"] = int(_editor_get("st").get("active", 0))
   0
}

fn _nav_push_current() int {
   _editor_values["nav_prev_idx"] = int(_editor_get("nav_live_idx"))
   _editor_values["nav_next_idx"] = -1
   0
}

fn _nav_push_current_if_target_diff(str target_path) int {
   _nav_push_current()
}

fn _nav_go(int dir) int {
   if dir < 0 {
      if int(_editor_get("nav_prev_idx")) < 0 { _status("no previous location") return 0 }
      def target = int(_editor_get("nav_prev_idx"))
      _editor_values["nav_next_idx"] = int(_editor_get("nav_live_idx"))
      _editor_values["nav_prev_idx"] = -1
      _editor_values["st"] = ed.select_buffer(_editor_get("st"), target)
      _buffer_changed(true)
      _editor_values["nav_live_idx"] = target
      _status("back")
      return 0
   }
   if int(_editor_get("nav_next_idx")) < 0 { _status("no next location") return 0 }
   def target2 = int(_editor_get("nav_next_idx"))
   _editor_values["nav_prev_idx"] = int(_editor_get("nav_live_idx"))
   _editor_values["nav_next_idx"] = -1
   _editor_values["st"] = ed.select_buffer(_editor_get("st"), target2)
   _buffer_changed(true)
   _editor_values["nav_live_idx"] = target2
   _status("forward")
   0
}

fn _extra_cursors() list { _editor_get("st").get("extra_cursors", []) }

fn _extra_cursor_count() int { _extra_cursors().len }

fn _cursor_row(any c) int { is_list(c) ? int(c.get(0, 0)) : int(c.get("line", 0)) }

fn _cursor_col(any c) int { is_list(c) ? int(c.get(1, 0)) : int(c.get("col", 0)) }

fn _cursor_make(int row, int col, bool primary=false) dict {
   mut dict cursor = dict(3)
   cursor["line"] = row
   cursor["col"] = col
   cursor["primary"] = primary
   cursor
}

fn _cursor_primary(any c) bool { is_dict(c) && bool(c.get("primary", false)) }

@returns_owned
fn _cursor_sorted_desc(list cursors) list {
   if cursors.len <= 1 { return cursors }
   mut keyed = []
   mut i = 0
   while i < cursors.len {
      def c = cursors.get(i)
      keyed = keyed.append([-_cursor_row(c), -_cursor_col(c), i, c])
      i += 1
   }
   sort(keyed)
   mut out = []
   i = 0
   while i < keyed.len {
      out = out.append(keyed.get(i, [0, 0, 0, []]).get(3, []))
      i += 1
   }
   out
}

@returns_owned
fn _all_cursors_desc() list {
   def lines = ed.current_lines(_editor_get("st"))
   def max_row = max(0, lines.len - 1)
   mut out = []
   def extras = _extra_cursors()
   mut i = 0
   while i < extras.len {
      def row = min(max(_cursor_row(extras.get(i)), 0), max_row)
      def col = min(max(_cursor_col(extras.get(i)), 0), to_str(lines.get(row, "")).len)
      out = out.append(_cursor_make(row, col, false))
      i += 1
   }
   def prow = min(max(int(_editor_get("st").get("cursor_line", 0)), 0), max_row)
   def pcol = min(max(int(_editor_get("st").get("cursor_col", 0)), 0), to_str(lines.get(prow, "")).len)
   _cursor_sorted_desc(out.append(_cursor_make(prow, pcol, true)))
}

fn _set_processed_cursors(list cursors) int {
   mut extras = []
   mut saw_primary = false
   mut i = 0
   while i < cursors.len {
      def c = cursors.get(i)
      def row = max(0, _cursor_row(c))
      def col = max(0, _cursor_col(c))
      if _cursor_primary(c) && !saw_primary {
         _editor_get("st")["cursor_line"] = row
         _editor_get("st")["cursor_col"] = col
         saw_primary = true
      } else {
         extras = extras.append([row, col])
      }
      i += 1
   }
   if !saw_primary && cursors.len > 0 {
      def first = cursors.get(0)
      _editor_get("st")["cursor_line"] = max(0, _cursor_row(first))
      _editor_get("st")["cursor_col"] = max(0, _cursor_col(first))
   }
   _editor_get("st")["extra_cursors"] = extras
   0
}

fn _clamp_extra_cursor(any c, list lines) list {
   def max_row = max(0, lines.len - 1)
   def row = min(max(_cursor_row(c), 0), max_row)
   def col = min(max(_cursor_col(c), 0), to_str(lines.get(row, "")).len)
   [row, col]
}

fn _move_extra_cursors_by(int drow, int dcol) int {
   if _extra_cursor_count() <= 0 || (drow == 0 && dcol == 0) { return 0 }
   def lines = ed.current_lines(_editor_get("st"))
   mut out = []
   def extras = _extra_cursors()
   mut i = 0
   while i < extras.len {
      def old = extras.get(i)
      mut c = [_cursor_row(old) + drow, _cursor_col(old) + dcol]
      c = _clamp_extra_cursor(c, lines)
      if _cursor_row(c) != int(_editor_get("st").get("cursor_line", 0)) && !_cursor_at_row(out, _cursor_row(c)) {
         out = out.append(c)
      }
      i += 1
   }
   _editor_get("st")["extra_cursors"] = out
   0
}

@returns_owned
fn _adjust_processed_insert(list cursors, int row, int col, int delta, int last_len, int text_len) list {
   mut out = []
   mut i = 0
   while i < cursors.len {
      def c = cursors.get(i)
      def cr = _cursor_row(c)
      def cc = _cursor_col(c)
      mut nr = cr
      mut nc = cc
      if delta <= 0 {
         if cr == row && cc >= col { nc = cc + text_len }
      } else {
         if cr > row { nr = cr + delta }
         elif cr == row && cc >= col {
            nr = row + delta
            nc = last_len + (cc - col)
         }
      }
      out = out.append(_cursor_make(nr, nc, _cursor_primary(c)))
      i += 1
   }
   out
}

@returns_owned
fn _adjust_processed_backspace(list cursors, int row, int col, int delta, int prev_len) list {
   mut out = []
   mut i = 0
   while i < cursors.len {
      def c = cursors.get(i)
      def cr = _cursor_row(c)
      def cc = _cursor_col(c)
      mut nr = cr
      mut nc = cc
      if delta == 0 {
         if cr == row && cc >= col { nc = max(0, cc - 1) }
      } else {
         if cr > row { nr = cr - 1 }
         elif cr == row {
            nr = row - 1
            nc = prev_len + cc
         }
      }
      out = out.append(_cursor_make(nr, nc, _cursor_primary(c)))
      i += 1
   }
   out
}

@returns_owned
fn _adjust_processed_delete(list cursors, int row, int col, int delta, int base_len) list {
   mut out = []
   mut i = 0
   while i < cursors.len {
      def c = cursors.get(i)
      def cr = _cursor_row(c)
      def cc = _cursor_col(c)
      mut nr = cr
      mut nc = cc
      if delta == 0 {
         if cr == row && cc > col { nc = max(0, cc - 1) }
      } else {
         if cr == row + 1 {
            nr = row
            nc = base_len + cc
         } elif cr > row + 1 {
            nr = cr - 1
         }
      }
      out = out.append(_cursor_make(nr, nc, _cursor_primary(c)))
      i += 1
   }
   out
}

fn _cursor_at_row(list cursors, int row) bool {
   mut i = 0
   while i < cursors.len {
      if _cursor_row(cursors.get(i)) == row { return true }
      i += 1
   }
   false
}

fn _cursor_stack_edge(int dir) int {
   mut row = int(_editor_get("st").get("cursor_line", 0))
   def extras = _extra_cursors()
   mut i = 0
   while i < extras.len {
      def erow = _cursor_row(extras.get(i))
      row = dir < 0 ? min(row, erow) : max(row, erow)
      i += 1
   }
   row
}

fn _clear_extra_cursors(bool announce=true) int {
   if _extra_cursor_count() <= 0 { return 0 }
   _editor_get("st")["extra_cursors"] = []
   _editor_get("st")["multi_selects"] = []
   if announce { _status("single cursor") }
   0
}

fn _add_extra_cursor(int dir) int {
   def lines = ed.current_lines(_editor_get("st"))
   if lines.len <= 0 { return 0 }
   def step = dir < 0 ? -1 : 1
   def primary_row = int(_editor_get("st").get("cursor_line", 0))
   mut row = _cursor_stack_edge(step) + step
   def cursors = _extra_cursors()
   while row >= 0 && row < lines.len && (row == primary_row || _cursor_at_row(cursors, row)) {
      row += step
   }
   if row < 0 || row >= lines.len {
      _status("no more lines")
      return 0
   }
   def col = min(max(int(_editor_get("st").get("cursor_col", 0)), 0), to_str(lines.get(row, "")).len)
   _add_extra_cursor_at(row, col)
}

fn _add_extra_cursor_at(int row, int col) int {
   def lines = ed.current_lines(_editor_get("st"))
   if lines.len <= 0 { return 0 }
   def int target_row = int(min(max(row, 0), lines.len - 1))
   def int target_col = int(min(max(col, 0), to_str(lines.get(target_row, "")).len))
   mut cursors = _extra_cursors()
   if target_row == int(_editor_get("st").get("cursor_line", 0)) || _cursor_at_row(cursors, target_row) {
      _status("cursor already on line")
      return 0
   }
   cursors = cursors.append([target_row, target_col])
   _editor_get("st")["extra_cursors"] = cursors
   _status(to_str(cursors.len + 1) + " cursors")
   0
}

fn _range_make(int al, int ac, int bl, int bc, bool primary=false) list {
   [al, ac, bl, bc, primary ? 1 : 0]
}

fn _range_primary(any r) bool { is_list(r) && int(r.get(4, 0)) != 0 }

fn _range_norm(any r) list {
   def al = int(r.get(0, 0))
   def ac = int(r.get(1, 0))
   def bl = int(r.get(2, 0))
   def bc = int(r.get(3, 0))
   if al > bl || (al == bl && ac > bc) { return _range_make(bl, bc, al, ac, _range_primary(r)) }
   _range_make(al, ac, bl, bc, _range_primary(r))
}

fn _range_valid(any r) bool {
   if !is_list(r) || r.len < 4 { return false }
   int(r.get(0, 0)) != int(r.get(2, 0)) || int(r.get(1, 0)) != int(r.get(3, 0))
}

@returns_owned
fn _ranges_sorted_desc(list ranges) list {
   if ranges.len <= 1 { return ranges }
   mut keyed = []
   mut int i = 0
   while i < ranges.len {
      def r = _range_norm(ranges.get(i, []))
      keyed = keyed.append([-int(r.get(0, 0)), -int(r.get(1, 0)), i, r])
      i += 1
   }
   sort(keyed)
   mut out = []
   i = 0
   while i < keyed.len {
      out = out.append(keyed.get(i, [0, 0, 0, []]).get(3, []))
      i += 1
   }
   out
}

fn _multi_selection_valid() bool {
   def ranges = _editor_get("st").get("multi_selects", [])
   mut i = 0
   while i < ranges.len {
      if _range_valid(ranges.get(i, [])) { return true }
      i += 1
   }
   false
}

fn _selection_any_valid() bool {
   _multi_selection_valid() || ed.selection_valid(_editor_get("st"))
}

@returns_owned
fn _selection_ranges_active() list {
   if _multi_selection_valid() {
      mut out = []
      def ranges = _editor_get("st").get("multi_selects", [])
      mut i = 0
      while i < ranges.len {
         def r = ranges.get(i, [])
         if _range_valid(r) { out = out.append(_range_norm(r)) }
         i += 1
      }
      return out
   }
   if ed.selection_valid(_editor_get("st")) {
      return [_range_norm(_range_make(
               int(_editor_get("st").get("sel_a_line", 0)), int(_editor_get("st").get("sel_a_col", 0)),
               int(_editor_get("st").get("sel_b_line", 0)), int(_editor_get("st").get("sel_b_col", 0)),
               true
            ))]
   }
   []
}

fn _multi_selection_anchor_if_needed() int {
   if _editor_get("st").get("multi_selects", []).len > 0 { return 0 }
   mut ranges = [_range_make(
         int(_editor_get("st").get("cursor_line", 0)), int(_editor_get("st").get("cursor_col", 0)),
         int(_editor_get("st").get("cursor_line", 0)), int(_editor_get("st").get("cursor_col", 0)),
         true
      )]
   def extras = _extra_cursors()
   mut i = 0
   while i < extras.len {
      def c = extras.get(i, [])
      ranges = ranges.append(_range_make(_cursor_row(c), _cursor_col(c), _cursor_row(c), _cursor_col(c), false))
      i += 1
   }
   _editor_get("st")["multi_selects"] = ranges
   _editor_get("st")["sel_a_line"] = int(_editor_get("st").get("cursor_line", 0))
   _editor_get("st")["sel_a_col"] = int(_editor_get("st").get("cursor_col", 0))
   _editor_get("st")["sel_b_line"] = int(_editor_get("st").get("cursor_line", 0))
   _editor_get("st")["sel_b_col"] = int(_editor_get("st").get("cursor_col", 0))
   _editor_get("st")["sel_active"] = false
   _editor_get("st")["drag_select"] = false
   0
}

fn _multi_selection_update() int {
   def ranges = _editor_get("st").get("multi_selects", [])
   if ranges.len <= 0 { return 0 }
   mut out = []
   mut idx = 0
   if ranges.len > 0 {
      def r = ranges.get(0, [])
      out = out.append(_range_make(
            int(r.get(0, 0)), int(r.get(1, 0)),
            int(_editor_get("st").get("cursor_line", 0)), int(_editor_get("st").get("cursor_col", 0)),
            true
         ))
      idx = 1
   }
   def extras = _extra_cursors()
   mut ei = 0
   while ei < extras.len && idx < ranges.len {
      def r2 = ranges.get(idx, [])
      def c = extras.get(ei, [])
      out = out.append(_range_make(int(r2.get(0, 0)), int(r2.get(1, 0)), _cursor_row(c), _cursor_col(c), false))
      ei += 1
      idx += 1
   }
   _editor_get("st")["multi_selects"] = out
   if out.len > 0 {
      def p = out.get(0, [])
      _editor_get("st")["sel_a_line"] = int(p.get(0, 0))
      _editor_get("st")["sel_a_col"] = int(p.get(1, 0))
      _editor_get("st")["sel_b_line"] = int(p.get(2, 0))
      _editor_get("st")["sel_b_col"] = int(p.get(3, 0))
      _editor_get("st")["sel_active"] = _range_valid(p)
   }
   0
}

;; A rectangular selection is represented as one independent range per row.
;; This plugs directly into copy, cut, replace, undo and multi-cursor editing.
fn _column_update(int anchor_row, int anchor_col, int end_row, int end_col) int {
   def lines = ed.current_lines(_editor_get("st"))
   if lines.len == 0 { return 0 }
   def int first = int(min(max(0, min(anchor_row, end_row)), lines.len - 1))
   def int last = int(min(max(0, max(anchor_row, end_row)), lines.len - 1))
   def int left = int(max(0, min(anchor_col, end_col)))
   def int right = int(max(0, max(anchor_col, end_col)))
   mut ranges = []
   mut extras = []
   mut int row = first
   while row <= last {
      def int len = str.utf8_len(to_str(lines.get(row, "")))
      def int a = int(min(left, len))
      def int b = int(min(right, len))
      if row != end_row { extras = extras.append([row, b]) }
      if b > a { ranges = ranges.append(_range_make(row, a, row, b, row == end_row)) }
      row += 1
   }
   _editor_get("st")["extra_cursors"] = extras
   _editor_get("st")["multi_selects"] = ranges
   _editor_get("st")["sel_active"] = false
   _editor_get("st")["cursor_line"] = end_row
   _editor_get("st")["cursor_col"] = min(end_col, str.utf8_len(to_str(lines.get(end_row, ""))))
   _request_full_redraw(2)
   0
}

fn _column_begin(int row, int col) int {
   _editor_get("st")["column_anchor_row"] = row
   _editor_get("st")["column_anchor_col"] = col
   _editor_get("st")["drag_column"] = true
   _clear_selections()
   _editor_get("st")["drag_column"] = true
   _editor_get("st")["extra_cursors"] = []
   0
}

;; Emacs mark/region (transient-mark-mode): `set-mark` drops the mark at
;; point; while it is active the region is mark..point and follows every
;; cursor motion; C-g, copy, cut, and typing deactivate it.
fn _set_mark() int {
   def st = _editor_get("st")
   st["mark_line"] = int(st.get("cursor_line", 0))
   st["mark_col"] = int(st.get("cursor_col", 0))
   st["mark_buffer"] = int(st.get("active", 0))
   st["mark_active"] = true
   st["multi_selects"] = []
   _sync_mark_region()
   _status("Mark set")
   0
}

fn _exchange_mark() int {
   def st = _editor_get("st")
   if int(st.get("mark_buffer", -1)) != int(st.get("active", 0)) { _status("No mark set in this buffer") return 0 }
   def ml = int(st.get("mark_line", 0))
   def mc = int(st.get("mark_col", 0))
   st["mark_line"] = int(st.get("cursor_line", 0))
   st["mark_col"] = int(st.get("cursor_col", 0))
   st["cursor_line"] = ml
   st["cursor_col"] = mc
   st["mark_active"] = true
   _sync_mark_region()
   0
}

fn _deactivate_mark() int {
   def st = _editor_get("st")
   if bool(st.get("mark_active", false)) {
      st["mark_active"] = false
      st["sel_active"] = false
   }
   0
}

fn _sync_mark_region() int {
   def st = _editor_get("st")
   if !bool(st.get("mark_active", false)) { return 0 }
   ;; The mark belongs to one buffer; switching away deactivates it.
   if int(st.get("mark_buffer", -1)) != int(st.get("active", 0)) {
      st["mark_active"] = false
      return 0
   }
   st["sel_a_line"] = int(st.get("mark_line", 0))
   st["sel_a_col"] = int(st.get("mark_col", 0))
   st["sel_b_line"] = int(st.get("cursor_line", 0))
   st["sel_b_col"] = int(st.get("cursor_col", 0))
   st["sel_active"] = true
   0
}

fn _clear_selections() int {
   _editor_get("st")["mark_active"] = false
   _editor_get("st")["sel_active"] = false
   _editor_get("st")["drag_select"] = false
   _editor_get("st")["multi_selects"] = []
   0
}

fn _range_text(list lines, any raw) str {
   def r = _range_norm(raw)
   def int sl = int(min(max(int(r.get(0, 0)), 0), max(0, lines.len - 1)))
   def int el = int(min(max(int(r.get(2, 0)), sl), max(0, lines.len - 1)))
   def int sc = int(max(0, int(r.get(1, 0))))
   def int ec = int(max(0, int(r.get(3, 0))))
   mut out = []
   mut int i = sl
   while i <= el && i < lines.len {
      def line = to_str(lines.get(i, ""))
      def int a = i == sl ? min(sc, line.len) : 0
      def int b = i == el ? min(ec, line.len) : line.len
      out = out.append(str.str_slice(line, a, max(a, b)))
      i += 1
   }
   ed.join_lines(out)
}

fn _selected_text_all() str {
   def ranges = _selection_ranges_active()
   if ranges.len <= 0 { return "" }
   def lines = ed.current_lines(_editor_get("st"))
   mut out = []
   mut int i = 0
   while i < ranges.len {
      out = out.append(_range_text(lines, ranges.get(i, [])))
      i += 1
   }
   str.join(out, "\n")
}

fn _delete_range_from_lines(list lines, any raw) dict {
   def r = _range_norm(raw)
   def int sl = int(min(max(int(r.get(0, 0)), 0), max(0, lines.len - 1)))
   def int el = int(min(max(int(r.get(2, 0)), sl), max(0, lines.len - 1)))
   def first = to_str(lines.get(sl, ""))
   def last = to_str(lines.get(el, ""))
   def int sc = int(min(max(int(r.get(1, 0)), 0), first.len))
   def int ec = int(min(max(int(r.get(3, 0)), 0), last.len))
   mut out = []
   mut int i = 0
   while i < sl { out = out.append(lines.get(i, "")) i += 1 }
   out = out.append(str.str_slice(first, 0, sc) + str.str_slice(last, ec, last.len))
   i = el + 1
   while i < lines.len { out = out.append(lines.get(i, "")) i += 1 }
   if out.len <= 0 { out = [""] }
   mut dict result = dict(3)
   result["lines"] = out
   result["row"] = sl
   result["col"] = sc
   result
}

fn _insert_text_in_lines(list lines, int row, int col, str text) dict {
   row = int(min(max(row, 0), max(0, lines.len - 1)))
   def line = to_str(lines.get(row, ""))
   col = int(min(max(col, 0), line.len))
   def list parts = ed.split_lines(text)
   if parts.len <= 1 {
      lines[row] = ed.line_insert(line, col, text)
      mut dict result = dict(3)
      result["lines"] = lines
      result["row"] = row
      result["col"] = col + str.utf8_len(text)
      return result
   }
   def before = str.str_slice(line, 0, col)
   def after = str.str_slice(line, col, line.len)
   mut out = []
   mut int i = 0
   while i < row { out = out.append(lines.get(i, "")) i += 1 }
   out = out.append(before + to_str(parts.get(0, "")))
   i = 1
   while i < parts.len - 1 { out = out.append(parts.get(i, "")) i += 1 }
   def tail = to_str(parts.get(parts.len - 1, ""))
   out = out.append(tail + after)
   i = row + 1
   while i < lines.len { out = out.append(lines.get(i, "")) i += 1 }
   mut dict result = dict(3)
   result["lines"] = out
   result["row"] = row + parts.len - 1
   result["col"] = str.utf8_len(tail)
   result
}

fn _replace_multi_selections(str text) int {
   if ed.current_buffer(_editor_get("st")).get("readonly",false) { _status("Read-only preview") return 0 }
   def ranges = _ranges_sorted_desc(_selection_ranges_active())
   if ranges.len <= 0 { return 0 }
   _editor_values["hist"] = history.push(_editor_get("hist"), _editor_get("st"))
   mut lines = ed.current_lines(_editor_get("st"))
   mut cursors = []
   mut i = 0
   while i < ranges.len {
      def r = ranges.get(i, [])
      def erased = _delete_range_from_lines(lines, r)
      lines = erased.get("lines", lines)
      mut row = int(erased.get("row", 0))
      mut col = int(erased.get("col", 0))
      if text.len > 0 {
         def ins = _insert_text_in_lines(lines, row, col, text)
         lines = ins.get("lines", lines)
         row = int(ins.get("row", row))
         col = int(ins.get("col", col))
      }
      cursors = cursors.append(_cursor_make(row, col, _range_primary(r)))
      i += 1
   }
   _editor_values["st"] = ed.set_lines(_editor_get("st"), lines)
   _set_processed_cursors(cursors)
   _clear_selections()
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _follow_cursor()
   _touch_content()
   _lsp_mark_dirty()
   0
}

fn _edit_insert_extra(str text) int {
   if text.len <= 0 { return 0 }
   if _selection_any_valid() { return _replace_multi_selections(text) }
   if _extra_cursor_count() <= 0 {
      return _apply_hist(history.insert_text(_editor_get("hist"), _editor_get("st"), text))
   }
   _editor_values["hist"] = history.push(_editor_get("hist"), _editor_get("st"))
   mut lines = ed.current_lines(_editor_get("st"))
   def cursors = _all_cursors_desc()
   mut updated = []
   mut int i = 0
   while i < cursors.len {
      def int row = int(min(max(_cursor_row(cursors.get(i)), 0), max(0, lines.len - 1)))
      def line = to_str(lines.get(row, ""))
      def int col = int(min(max(_cursor_col(cursors.get(i)), 0), line.len))
      def list parts = ed.split_lines(text)
      if parts.len <= 1 {
         lines[row] = ed.line_insert(line, col, text)
         updated = _adjust_processed_insert(updated, row, col, 0, 0, text.len)
         updated = updated.append(_cursor_make(row, col + text.len, _cursor_primary(cursors.get(i))))
      } else {
         def before = str.str_slice(line, 0, col)
         def after = str.str_slice(line, col, line.len)
         mut out = []
         mut int j = 0
         while j < row { out = out.append(lines.get(j, "")) j += 1 }
         out = out.append(before + to_str(parts.get(0, "")))
         j = 1
         while j < parts.len - 1 { out = out.append(parts.get(j, "")) j += 1 }
         def tail = to_str(parts.get(parts.len - 1, ""))
         out = out.append(tail + after)
         j = row + 1
         while j < lines.len { out = out.append(lines.get(j, "")) j += 1 }
         lines = out
         def int delta = parts.len - 1
         updated = _adjust_processed_insert(updated, row, col, delta, tail.len, text.len)
         updated = updated.append(_cursor_make(row + delta, tail.len, _cursor_primary(cursors.get(i))))
      }
      i += 1
   }
   _editor_values["st"] = ed.set_lines(_editor_get("st"), lines)
   _set_processed_cursors(updated)
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _follow_cursor()
   _touch_content()
   0
}

fn _edit_backspace_extra() int {
   if _selection_any_valid() { return _replace_multi_selections("") }
   if _extra_cursor_count() <= 0 { return _apply_hist(history.backspace(_editor_get("hist"), _editor_get("st"))) }
   _editor_values["hist"] = history.push(_editor_get("hist"), _editor_get("st"))
   mut lines = ed.current_lines(_editor_get("st"))
   def cursors = _all_cursors_desc()
   mut updated = []
   mut int i = 0
   while i < cursors.len {
      def int row = int(min(max(_cursor_row(cursors.get(i)), 0), max(0, lines.len - 1)))
      def line = to_str(lines.get(row, ""))
      def int col = int(min(max(_cursor_col(cursors.get(i)), 0), line.len))
      if col > 0 {
         lines[row] = ed.line_delete_before(line, col)
         updated = _adjust_processed_backspace(updated, row, col, 0, 0)
         updated = updated.append(_cursor_make(row, col - 1, _cursor_primary(cursors.get(i))))
      } elif row > 0 {
         def prev = to_str(lines.get(row - 1, ""))
         mut out = []
         mut int j = 0
         while j < row - 1 { out = out.append(lines.get(j, "")) j += 1 }
         out = out.append(prev + line)
         j = row + 1
         while j < lines.len { out = out.append(lines.get(j, "")) j += 1 }
         lines = out
         updated = _adjust_processed_backspace(updated, row, col, -1, prev.len)
         updated = updated.append(_cursor_make(row - 1, prev.len, _cursor_primary(cursors.get(i))))
      } else {
         updated = updated.append(_cursor_make(row, col, _cursor_primary(cursors.get(i))))
      }
      i += 1
   }
   _editor_values["st"] = ed.set_lines(_editor_get("st"), lines)
   _set_processed_cursors(updated)
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _follow_cursor()
   _touch_content()
   0
}

fn _edit_delete_extra() int {
   if _selection_any_valid() { return _replace_multi_selections("") }
   if _extra_cursor_count() <= 0 { return _apply_hist(history.delete_char(_editor_get("hist"), _editor_get("st"))) }
   _editor_values["hist"] = history.push(_editor_get("hist"), _editor_get("st"))
   mut lines = ed.current_lines(_editor_get("st"))
   def cursors = _all_cursors_desc()
   mut updated = []
   mut int i = 0
   while i < cursors.len {
      def int row = int(min(max(_cursor_row(cursors.get(i)), 0), max(0, lines.len - 1)))
      def line = to_str(lines.get(row, ""))
      def int col = int(min(max(_cursor_col(cursors.get(i)), 0), line.len))
      if col < line.len {
         lines[row] = str.str_slice(line, 0, col) + str.str_slice(line, col + 1, line.len)
         updated = _adjust_processed_delete(updated, row, col, 0, 0)
      } elif row + 1 < lines.len {
         mut out = []
         mut int j = 0
         while j < row { out = out.append(lines.get(j, "")) j += 1 }
         out = out.append(line + to_str(lines.get(row + 1, "")))
         j = row + 2
         while j < lines.len { out = out.append(lines.get(j, "")) j += 1 }
         lines = out
         updated = _adjust_processed_delete(updated, row, col, -1, line.len)
      }
      updated = updated.append(_cursor_make(row, col, _cursor_primary(cursors.get(i))))
      i += 1
   }
   _editor_values["st"] = ed.set_lines(_editor_get("st"), lines)
   _set_processed_cursors(updated)
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _follow_cursor()
   _touch_content()
   0
}

fn _apply_hist(dict res) int {
   _editor_values["hist"] = res.get("hist", _editor_get("hist"))
   _editor_values["st"] = res.get("st", _editor_get("st"))
   _follow_cursor()
   _touch_content()
   _lsp_mark_dirty()
   def msg = to_str(res.get("status", ""))
   if msg.len > 0 { _status(msg) }
   0
}

fn _undo() int { _apply_hist(history.undo(_editor_get("hist"), _editor_get("st"))) }

fn _redo() int { _apply_hist(history.redo(_editor_get("hist"), _editor_get("st"))) }

fn _preview_begin_edit() {
   if _editor_values.get("md_pointer",false) || _markdown_buffer() && _view_mode()=="preview" {
      _editor_values["md_pointer"]=false
      _editor_values["md_edit"]=true
   }
}

fn _edit_insert(str text) int {
   if ed.current_buffer(_editor_get("st")).get("readonly",false) { _status("Read-only preview") return 0 }
   _preview_begin_edit()
   _edit_insert_extra(text)
}

fn _edit_newline() int {
   if ed.current_buffer(_editor_get("st")).get("readonly",false) { _status("Read-only preview") return 0 }
   _preview_begin_edit()
   if _selection_any_valid() { return _replace_multi_selections("\n") }
   if _extra_cursor_count() <= 0 { return _apply_hist(history.newline(_editor_get("hist"), _editor_get("st"))) }
   _edit_insert_extra("\n")
}

fn _edit_backspace() int {
   if ed.current_buffer(_editor_get("st")).get("readonly",false) { _status("Read-only preview") return 0 }
   _preview_begin_edit()
   _edit_backspace_extra()
}

fn _edit_delete() int {
   if ed.current_buffer(_editor_get("st")).get("readonly",false) { _status("Read-only preview") return 0 }
   _preview_begin_edit()
   _edit_delete_extra()
}

fn _open_file(str path) int {
   if str.endswith(str.lower(path),".nydaw") { _=_launch_daw(session.file_identity(path)) return 0 }
   if sound_player.accepts(path) && osfs.is_file(path) { _audio_workspace_open(session.file_identity(path)) return 0 }
   _nav_push_current_if_target_diff(path)
   _editor_values["st"] = session.open_file(_editor_get("st"), path)
   _buffer_changed(true)
   _nav_record_current()
   0
}

fn _project_entry_at(dict lay, f64 mx, f64 my) dict {
   ;; The browser publishes its own row geometry and handles file drops.
   dict(0)
}

fn _project_rel(dict entry) str { to_str(entry.get("rel", "")) }

fn _project_selection_contains_rel(str rel) bool {
   if rel.len <= 0 { return false }
   mut i = 0
   while i < _editor_get("project_selection").len {
      if to_str(_editor_get("project_selection").get(i, "")) == rel { return true }
      i += 1
   }
   false
}

fn _project_selection_contains(dict entry) bool {
   _project_selection_contains_rel(_project_rel(entry))
}

fn _project_selection_status() int {
   def n = _editor_get("project_selection").len
   _status(n <= 0 ? "selection cleared" : (to_str(n) + " selected"))
}

@consumes(xs)
@forgets(xs)
fn _project_selection_replace(list xs) int {
   _editor_values["project_selection"] = borrow(xs)
   _editor_values["project_selection_rev"] = int(_editor_get("project_selection_rev")) + 1
   forget(xs)
   0
}

fn _project_selection_set(dict entry) int {
   def rel = _project_rel(entry)
   if rel.len <= 0 { return 0 }
   _project_selection_replace([rel])
   _editor_values["project_selection_anchor"] = rel
   0
}

fn _project_selection_toggle(dict entry) int {
   def rel = _project_rel(entry)
   if rel.len <= 0 { return 0 }
   mut out = []
   mut found = false
   mut i = 0
   while i < _editor_get("project_selection").len {
      def cur = to_str(_editor_get("project_selection").get(i, ""))
      if cur == rel { found = true }
      else { out = out.append(cur) }
      i += 1
   }
   if !found { out = out.append(rel) _editor_values["project_selection_anchor"] = rel }
   _project_selection_replace(out)
   _project_selection_status()
}

fn _project_tree_index(str rel) int {
   def rows = project.tree(_editor_get("project_state"))
   mut i = 0
   while i < rows.len {
      if _project_rel(rows.get(i, {})) == rel { return i }
      i += 1
   }
   -1
}

fn _project_selection_range(dict entry) int {
   def rel = _project_rel(entry)
   if rel.len <= 0 { return 0 }
   if to_str(_editor_get("project_selection_anchor")).len <= 0 { _editor_values["project_selection_anchor"] = rel }
   def a = _project_tree_index(to_str(_editor_get("project_selection_anchor")))
   def b = _project_tree_index(rel)
   if a < 0 || b < 0 {
      _project_selection_set(entry)
      _project_selection_status()
      return 0
   }
   def int lo = int(min(a, b))
   def int hi = int(max(a, b))
   def rows = project.tree(_editor_get("project_state"))
   mut out = []
   mut int i = lo
   while i <= hi && i < rows.len {
      def r = _project_rel(rows.get(i, {}))
      if r.len > 0 { out = out.append(r) }
      i += 1
   }
   _project_selection_replace(out)
   _project_selection_status()
}

@returns_owned
fn _project_selected_entries() list {
   def rows = project.tree(_editor_get("project_state"))
   mut out = []
   mut i = 0
   while i < rows.len {
      def e = rows.get(i, {})
      if is_dict(e) && _project_selection_contains(e) { out = out.append(e) }
      i += 1
   }
   out
}

@returns_owned
fn _project_action_entries(dict entry) list {
   def e = _project_entry_or_current(entry)
   if !is_dict(e) || e.len <= 0 { return [] }
   def scope = to_str(e.get("scope", "file"))
   if _editor_get("project_selection").len > 0 && (scope == "file" || scope.len <= 0 || _project_selection_contains(e)) {
      def rows = _project_selected_entries()
      if rows.len > 0 { return rows }
   }
   [e]
}

fn _project_rel_has_selected_parent(str rel, list rels) bool {
   mut i = 0
   while i < rels.len {
      def parent = to_str(rels.get(i, ""))
      if parent.len > 0 && parent != "." && parent != rel && str.startswith(rel, parent + "/") { return true }
      i += 1
   }
   false
}

@returns_owned
fn _project_filter_top_entries(list entries) list {
   mut rels = []
   mut i = 0
   while i < entries.len {
      def rel = _project_rel(entries.get(i, {}))
      if rel.len > 0 { rels = rels.append(rel) }
      i += 1
   }
   mut out = []
   i = 0
   while i < entries.len {
      def e = entries.get(i, {})
      def rel = _project_rel(e)
      if rel.len > 0 && !_project_rel_has_selected_parent(rel, rels) { out = out.append(e) }
      i += 1
   }
   out
}

fn _project_entry_in_or_under_any(dict entry, list entries) bool {
   def rel = _project_rel(entry)
   if rel.len <= 0 { return false }
   mut i = 0
   while i < entries.len {
      def src = _project_rel(entries.get(i, {}))
      if src.len > 0 && (rel == src || str.startswith(rel + "/", src + "/")) { return true }
      i += 1
   }
   false
}

fn _project_copy_entries(list entries, bool relative) int {
   if entries.len <= 0 { return 0 }
   mut vals = []
   mut i = 0
   while i < entries.len {
      def e = entries.get(i, {})
      def v = relative ? _project_rel(e) : to_str(e.get("path", ""))
      if v.len > 0 { vals = vals.append(v) }
      i += 1
   }
   if vals.len <= 0 { return 0 }
   window.set_clipboard(_editor_get("win"), str.join(vals, "\n"))
   _status(vals.len == 1 ? (relative ? "copied relative path" : "copied path") : ("copied " + to_str(vals.len) + " paths"))
}

fn _open_or_toggle_project_row(dict entry) int {
   def res = session.open_or_toggle_project_row(_editor_get("st"), _editor_get("project_state"), entry)
   _editor_values["st"] = res.get("st", _editor_get("st"))
   _editor_values["project_state"] = res.get("project", _editor_get("project_state"))
   _buffer_changed(!entry.get("dir", false))
   if !entry.get("dir", false) { _nav_record_current() }
   0
}

fn _new_file_path(dict entry, str name) str {
   def base = to_str(entry.get("path", project.root(_editor_get("project_state"))))
   def parent = entry.get("dir", false) ? base : ospath.dirname(base)
   ospath.join(parent, str.strip(name))
}

fn _start_new_file(dict entry) int {
   if !is_dict(entry) || entry.len <= 0 {
      entry = session.project_entry_for_path(_editor_get("project_state"), _current_path())
   }
   if !is_dict(entry) || entry.len <= 0 {
      mut dict root_entry = dict(4)
      root_entry["name"] = ospath.basename(project.root(_editor_get("project_state")))
      root_entry["path"] = project.root(_editor_get("project_state"))
      root_entry["rel"] = "."
      root_entry["dir"] = true
      entry = root_entry
   }
   entry["action"] = "new-file"
   entry["name"] = "untitled.ny"
   _editor_values["rename_state"] = prompt.rename_start(_editor_get("rename_state"), entry)
   _editor_values["palette_state"] = pal.dismiss(_editor_get("palette_state"))
   _editor_values["context_state"] = prompt.context_close(_editor_get("context_state"))
   _status("new file")
   0
}

fn _start_rename(dict entry) int {
   if !is_dict(entry) || entry.len <= 0 { entry = session.project_entry_for_path(_editor_get("project_state"), to_str(ed.current_buffer(_editor_get("st")).get("path", ""))) }
   if !is_dict(entry) || to_str(entry.get("rel", "")).len <= 0 || to_str(entry.get("rel", "")) == "." {
      _status("select a file first")
      return 0
   }
   _editor_values["rename_state"] = prompt.rename_start(_editor_get("rename_state"), entry)
   _editor_values["palette_state"] = pal.dismiss(_editor_get("palette_state"))
   _editor_values["context_state"] = prompt.context_close(_editor_get("context_state"))
   _status("rename")
   0
}

fn _save_as_open() int {
   def b = ed.current_buffer(_editor_get("st"))
   if bool(b.get("readonly", false)) { _status("read-only preview") return 0 }
   def path = to_str(b.get("path", ""))
   def name = to_str(b.get("name", "untitled.ny"))
   def suggested = path.len > 0 ? path : (str.startswith(name, "*scratch") || name.len == 0 ? "untitled.ny" : name)
   mut dict entry = dict(4)
   entry["action"] = "save-as"
   entry["name"] = suggested
   _editor_values["rename_state"] = prompt.rename_start(_editor_get("rename_state"), entry)
   _editor_get("rename_state")["save_as_confirm_path"] = ""
   _editor_values["palette_state"] = pal.dismiss(_editor_get("palette_state"))
   _editor_values["context_state"] = prompt.context_close(_editor_get("context_state"))
   _editor_values["find_state"] = find.dismiss(_editor_get("find_state"))
   _status("Save As: enter path, then Enter")
   0
}

fn _save_as_submit(str raw_path) int {
   def entered = str.strip(raw_path)
   if entered.len <= 0 { _status("Save As: enter a file path") return 0 }
   def root = project.root(_editor_get("project_state"))
   def base = ospath.is_abs(root) ? root : ospath.join(getcwd(), root)
   def path = ospath.normalize(ospath.is_abs(entered) ? entered : ospath.join(base, entered))
   if path.len <= 0 || osfs.is_dir(path) { _status("Save As: choose a file path") return 0 }
   def st = _editor_get("st")
   def active = int(st.get("active", 0))
   def b = ed.current_buffer(st)
   if bool(b.get("readonly", false)) { _status("read-only preview") return 0 }
   def old_path = to_str(b.get("path", ""))
   def other=session.buffer_index_for_path(st,path)
   if other>=0 && other!=active {
      _status("Save As: file already open in another buffer")
      return 0
   }
   if !_can_write(b,path) { return 0 }
   if file_exists(path) && session.file_identity(old_path) != path {
      if to_str(_editor_get("rename_state").get("save_as_confirm_path", "")) != path {
         _editor_get("rename_state")["save_as_confirm_path"] = path
         _status("File exists: Enter again to overwrite")
         return 0
      }
   }
   if !session.write_text(path, ed.join_lines(ed.current_lines(st))) {
      _status("Save As: write failed")
      return 0
   }
   mut bs = st.get("buffers", [])
   mut saved = bs.get(active, {})
   saved["path"] = path
   saved["source_path"] = path
   saved["name"] = ospath.basename(path)
   saved["kind"] = session.file_kind(path)
   saved["dirty"] = false
   saved["readonly"] = false
   bs[active] = saved
   st["buffers"] = bs
   _record_write(saved)
   _editor_values["rename_state"] = prompt.rename_close(_editor_get("rename_state"))
   _editor_values["project_state"] = project.refresh_git(_editor_get("project_state"))
   _invalidate_project_definitions()
   _buffer_changed(true)
   if _editor_get("lsp_state").get("active", false) {
      _editor_values["lsp_state"] = lsp.did_save(_editor_get("lsp_state"), path)
   }
   _status("saved " + ospath.basename(path))
   0
}

fn _finish_rename() int {
   if !prompt.rename_is_open(_editor_get("rename_state")) { return 0 }
   def entry = prompt.rename_entry(_editor_get("rename_state"))
   def action = to_str(entry.get("action", "rename"))
   def text = prompt.rename_text(_editor_get("rename_state"))
   if action == "symbol" {
      _editor_values["rename_state"] = prompt.rename_close(_editor_get("rename_state"))
      if text.len > 0 && text != to_str(entry.get("name", "")) { _lsp_rename(text) }
      return 0
   }
   if action == "save-as" { return _save_as_submit(text) }
   def created_path = action == "new-file" ? _new_file_path(entry, text) : ""
   if action == "new-file" {
      _editor_values["project_state"] = project.create_file(_editor_get("project_state"), prompt.rename_rel(_editor_get("rename_state")), text)
   } else {
      _editor_values["project_state"] = project.rename_entry(_editor_get("project_state"), prompt.rename_rel(_editor_get("rename_state")), text)
   }
   _invalidate_project_definitions()
   def err = to_str(_editor_get("project_state").get("last_error", ""))
   _editor_values["rename_state"] = prompt.rename_close(_editor_get("rename_state"))
   if err.len > 0 { _status(err) }
   else {
      if action == "new-file" && created_path.len > 0 { _open_file(created_path) }
      _status(action == "new-file" ? "created file" : "renamed")
   }
   0
}

fn _run_terminal_action(str id) bool {
   if id == "toggle-terminal" || id == "toggle-repl" {
      def repl=id=="toggle-repl"
      def term=_editor_get("term_state"),mode=repl ? "repl" : "terminal"
      if _terminal_open() && termpane.mode(term)==mode { _terminal_close_tab_animated() }
      else {
         _terminal_reopen()
         _editor_values["term_state"]=repl ? termpane.show_repl(term) : termpane.show_shell(term)
      }
      _set_focus(_terminal_open() ? "terminal" : "editor")
      return true
   }
   if id == "terminal-shell" { _terminal_reopen() _editor_values["term_state"] = termpane.show_shell(_editor_get("term_state")) _set_focus("terminal") return true }
   if id == "terminal-repl" { _terminal_reopen() _editor_values["term_state"] = termpane.show_repl(_editor_get("term_state")) _set_focus("terminal") return true }
   if id == "terminal-next" { _editor_values["term_state"] = termpane.next_tab(_editor_get("term_state")) _set_focus("terminal") return true }
   if id == "terminal-prev" { _editor_values["term_state"] = termpane.prev_tab(_editor_get("term_state")) _set_focus("terminal") return true }
   if id == "terminal-close" {
      if _terminal_open() { _terminal_close_tab_animated() }
      _set_focus(_terminal_open() ? "terminal" : "editor")
      return true
   }
   false
}

fn _context_action(str id) int {
   def entry = prompt.context_entry(_editor_get("context_state"))
   _editor_values["context_state"] = prompt.context_close(_editor_get("context_state"))
   def scope = to_str(entry.get("scope", "file"))
   def path = to_str(entry.get("path", ""))
   if id == "open" {
      if scope == "editor" {
         if path.len > 0 { _open_file(path) }
      } elif scope == "outline" {
         _editor_get("st")["cursor_line"] = int(entry.get("line", 0))
         _editor_get("st")["cursor_col"] = 0
         _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
         _follow_cursor()
         _status("symbol " + to_str(entry.get("name", "")))
      } elif scope == "timeline" {
         if to_str(entry.get("type", "")) == "command" { _run_command(to_str(entry.get("id", ""))) }
         elif path.len > 0 { _open_file(path) }
      } elif scope == "terminal" {
         _set_focus("terminal")
      } else { _open_or_toggle_project_row(entry) }
   }
   elif id == "new-file" { _sidebar_target_action("new-file",entry) }
   elif id == "delete-file" { _sidebar_target_action("trash-file",entry) }
   elif id == "undo-file-op" { _sidebar_target_action("undo-file-op") }
   elif id == "redo-file-op" { _sidebar_target_action("redo-file-op") }
   elif id == "git-diff" {
      if scope == "editor" {
         def hit = session.project_entry_for_path(_editor_get("project_state"), _current_path())
         if is_dict(hit) && hit.len > 0 { _open_git_diff(hit) } else { _status("no git entry") }
      } else { _open_git_diff(entry) }
   }
   elif id == "run" {
      if scope != "editor" {
         if entry.get("dir", false) { _status("select a runnable file") return 0 }
         _open_file(path)
      }
      _run_current_file()
   }
   elif id == "check" {
      if scope != "editor" {
         if entry.get("dir", false) { _status("select a file to check") return 0 }
         _open_file(path)
      }
      _check_current_file()
   }
   elif id == "format" {
      if scope != "editor" {
         if entry.get("dir", false) { _status("select a file to format") return 0 }
         _open_file(path)
      }
      _format_current_file()
   }
   elif id == "debug-start" {
      if scope != "editor" {
         if entry.get("dir", false) { _status("select a file to debug") return 0 }
         _open_file(path)
      }
      _dap_start()
   }
   elif id == "debug-break_point" {
      if scope != "editor" {
         if entry.get("dir", false) { _status("select a file for break_point") return 0 }
         _open_file(path)
      }
      _dap_toggle_breakpoint()
   }
   elif id == "diff-clipboard" {
      if scope != "editor" {
         if entry.get("dir", false) { _status("select a file to diff") return 0 }
         _open_file(path)
      }
      _diff_clipboard()
   }
   elif id == "rename" { _sidebar_target_action("rename-file",entry) }
   elif id == "refresh" { _refresh_project() }
   elif id == "copy-path" {
      if scope != "editor" && path.len > 0 { _project_copy_entries(_project_action_entries(entry), false) }
      else { _copy_file_path() }
   }
   elif id == "copy-relative-path" {
      if scope != "editor" && path.len > 0 { _project_copy_entries(_project_action_entries(entry), true) }
      else { _copy_relative_path(_current_path()) }
   }
   elif id == "copy-line-info" { _copy_line_info() }
   elif id == "copy" { _copy_selection_or_buffer() }
   elif id == "paste" { _paste_clipboard() }
   elif id == "paste-plain" { _paste_clipboard(true) }
   elif id == "markdown-preview" { _toggle_markdown() }
   elif id == "view-source" { _set_view_mode("source") }
   elif id == "view-split" { _set_view_mode("split") }
   elif id == "view-preview" { _set_view_mode("preview") }
   elif id == "go-definition" { _goto_definition() }
   elif id == "lsp-hover" { _lsp_request("hover") }
   elif id == "lsp-diagnostics" { _lsp_diagnostics() }
   elif _run_terminal_action(id) { }
   elif id == "pane-editor" { _set_focus("editor") }
   0
}

fn _run_current_file() int {
   def path = _current_path()
   if tools.shader_stage(path)!="" { return _compile_shader() }
   def selected = _selected_text_all()
   if selected.len > 0 {
      _editor_values["st"] = session.run_text(_editor_get("st"), path, selected, "selection")
   } else {
      def sec = runner.section_at(ed.current_lines(_editor_get("st")), int(_editor_get("st").get("cursor_line", 0)))
      if sec.get("found", false) && str.strip(to_str(sec.get("text", ""))).len > 0 {
         _editor_values["st"] = session.run_text(_editor_get("st"), path, to_str(sec.get("text", "")), "section")
      } else {
         def source=ed.current_buffer(_editor_get("st"))
         if !_can_write(source) { return 0 }
         _editor_values["st"] = session.run_current_file(_editor_get("st"))
         _record_write(source)
      }
   }
   _follow_cursor()
   _touch_content()
   0
}

fn _diff_clipboard() int {
   def clip = window.get_clipboard(_editor_get("win"))
   if clip.len <= 0 { _status("clipboard empty") return 0 }
   def b = ed.current_buffer(_editor_get("st"))
   def name = to_str(b.get("name", "buffer"))
   def text = ed.join_lines(ed.current_lines(_editor_get("st")))
   def out = eddiff.side_by_side(text, clip, name, "clipboard", 68)
   _editor_values["st"] = session.set_output_buffer(_editor_get("st"), "*diff: " + name + " clipboard*", out)
   _mark_current_output("diff", _buffer_source_path(b))
   _follow_cursor()
   _touch_content()
   _status("diff clipboard")
   0
}

fn _mark_current_output(str kind, str source_path="") int {
   mut bs = _editor_get("st").get("buffers", [])
   mut b = ed.current_buffer(_editor_get("st"))
   b["readonly"] = true
   b["kind"] = kind
   if source_path.len > 0 { b["source_path"] = source_path }
   bs[int(_editor_get("st").get("active", 0))] = b
   _editor_get("st")["buffers"] = bs
   0
}

fn _open_git_diff(dict entry) int {
   if !is_dict(entry) || entry.len <= 0 { _status("select changed file") return 0 }
   def rel = to_str(entry.get("rel", entry.get("name", "")))
   def body = project.diff_text(_editor_get("project_state"), entry)
   _editor_values["st"] = session.set_output_buffer(_editor_get("st"), "*git diff: " + rel + "*", body)
   _mark_current_output("diff", to_str(entry.get("path", "")))
   _follow_cursor()
   _touch_content()
   _status("git diff " + rel)
   0
}

fn _compile_shader(bool show_output=true) int {
   def path = _current_path()
   if tools.shader_stage(path) == "" { _status("Open a GLSL shader first") return 0 }
   def result = tools.check_shader(path, _current_text())
   def ok = bool(result.get("ok",false))
   def output = to_str(result.get("stdout",""))
   if show_output {
      _editor_values["st"] = session.set_output_buffer(_editor_get("st"), "*shader diagnostics*",
         (ok ? "Compilation succeeded" : "Compilation failed") + "\n" + path + "\n\n" + output)
      _mark_current_output("diagnostics")
      _follow_cursor()
      _touch_content()
   }
   _status(ok ? "Shader compiled" : "Shader compilation failed")
   0
}

fn _check_current_file() int {
   if tools.shader_stage(_current_path())!="" { return _compile_shader() }
   def source=ed.current_buffer(_editor_get("st"))
   if !_can_write(source) { return 0 }
   _editor_values["st"] = session.check_current_file(_editor_get("st"))
   _record_write(source)
   _follow_cursor()
   _touch_content()
   0
}

fn _format_current_file() int {
   def source=ed.current_buffer(_editor_get("st"))
   if !_can_write(source) { return 0 }
   _editor_values["st"] = session.format_current_file(_editor_get("st"))
   _record_write(source)
   _follow_cursor()
   _touch_content()
   0
}

@returns_owned
fn _argv_tail(list argv) list {
   mut out = []
   mut i = 1
   while i < argv.len {
      out = out.append(argv.get(i))
      i += 1
   }
   out
}

fn _debug_command_text(list argv) str {
   argv.len > 0 ? str.join(argv, " ") : "debug command missing"
}

fn _debug_start_current() int {
   def path = _current_path()
   if path.len <= 0 || !file_exists(path) { _status("save file before debug") return 0 }
   if !ed.current_buffer(_editor_get("st")).get("readonly", false) && ed.current_buffer(_editor_get("st")).get("dirty", false) {
      _save()
      if ed.current_buffer(_editor_get("st")).get("dirty",false) { return 0 }
   }
   def argv = tools.debug_command_for(path)
   if argv.len <= 0 { _status("debug command missing") return 0 }
   _terminal_reopen()
   _editor_values["term_state"] = termpane.open_command(_editor_get("term_state"), "debug", to_str(argv.get(0, "")), _argv_tail(argv), "$ " + _debug_command_text(argv) + "\n")
   _set_focus("terminal", false)
   _status("debug " + ospath.basename(path))
   0
}

fn _debug_send(str command) int {
   if !_terminal_open() || termpane.mode(_editor_get("term_state")) != "debug" { _debug_start_current() }
   if _terminal_open() {
      _editor_values["term_state"] = termpane.send_text(_editor_get("term_state"), command + "\n")
      _set_focus("terminal", false)
      _status("debug " + command)
   }
   0
}

fn _debug_line_target() str {
   def path = _current_path()
   if path.len <= 0 { return "" }
   path + ":" + to_str(int(_editor_get("st").get("cursor_line", 0)) + 1)
}

fn _debug_until_current_line() int {
   def target = _debug_line_target()
   if target.len <= 0 { _status("save file before until") return 0 }
   _debug_send("until " + target)
}

fn _debug_jump_current_line() int {
   def target = _debug_line_target()
   if target.len <= 0 { _status("save file before jump") return 0 }
   _debug_send("jump " + target)
}

def DEBUG_LINE_SKIP_WORDS = " and as bool break case continue def elif else false fn for if in int list match mut nil none return str true use while "

fn _debug_symbol_byte(int c) bool {
   (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95
}

fn _debug_symbol_start(int c) bool {
   (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
}

fn _debug_skip_symbol(str name) bool {
   name.len <= 0 || str.str_contains(DEBUG_LINE_SKIP_WORDS, " " + name + " ")
}

@returns_owned
fn _debug_line_symbols(str line, int limit=10) list {
   mut out = []
   mut seen = dict(16)
   mut i = 0
   while i < line.len && out.len < limit {
      def c = load8(line, i)
      if _debug_symbol_start(c) {
         def start = i
         i += 1
         while i < line.len && _debug_symbol_byte(load8(line, i)) { i += 1 }
         def name = str.str_slice(line, start, i)
         if !_debug_skip_symbol(name) && !seen.contains(name) {
            seen[name] = true
            out = out.append(name)
         }
      } else {
         i += 1
      }
   }
   out
}

fn _debug_inspect_line() int {
   def lines = ed.current_lines(_editor_get("st"))
   if lines.len <= 0 { _status("empty line") return 0 }
   def int row = int(min(max(0, int(_editor_get("st").get("cursor_line", 0))), lines.len - 1))
   def syms = _debug_line_symbols(to_str(lines.get(row, "")))
   if syms.len <= 0 { _status("no symbols on line") return 0 }
   _debug_start_current()
   mut int i = 0
   while i < syms.len {
      _editor_values["term_state"] = termpane.send_text(_editor_get("term_state"), "print " + to_str(syms.get(i, "")) + "\n")
      i += 1
   }
   _set_focus("terminal", false)
   _status("inspect line " + to_str(row + 1))
   0
}

fn _debug_load_coredump() int {
   _terminal_reopen()
   _editor_values["term_state"] = termpane.open_command(_editor_get("term_state"), "debug", "coredumpctl", ["-1", "gdb"], "$ coredumpctl -1 gdb\n")
   _set_focus("terminal", false)
   _status("latest coredump")
   0
}

fn _debug_breakpoint() int {
   def path = _current_path()
   if path.len <= 0 { _status("save file before break_point") return 0 }
   _debug_send("break " + path + ":" + to_str(int(_editor_get("st").get("cursor_line", 0)) + 1))
}

fn _can_write(dict b,str target="") bool {
   if _sidebar_busy() { _status("Finish the file operation first") return false }
   if !b.contains("workspace_path") { return true }
   def reason=workspace_files.save_guard(b,target)
   if reason=="" { return true }
   _status(reason)
   false
}

fn _record_write(dict b,bool sync=true) {
   def host=_sidebar_host()
   def file=to_str(b.get("path",""))
   if host.len>0 && file!="" { files_workspace.sidebar_refresh(host,ospath.dirname(session.file_identity(file))) }
   if !b.contains("workspace_path") || b.get("dirty",false) { return }
   _=workspace_files.accept_saved(b)
   if sync { _editor_values["hist"]=workspace_files.sync_history(_editor_get("hist"),_editor_get("st")) }
}

fn _save() int {
   def b = ed.current_buffer(_editor_get("st"))
   if !bool(b.get("readonly", false)) && to_str(b.get("path", "")).len <= 0 { return _save_as_open() }
   def path = _current_path()
   if !_can_write(b) { return 0 }
   def was_dirty = bool(b.get("dirty", false))
   _editor_values["st"] = session.save(_editor_get("st"))
   def now_dirty = bool(ed.current_buffer(_editor_get("st")).get("dirty", false))
   def save_status = to_str(_editor_get("st").get("status", ""))
   def save_ok = path.len > 0 && !str.startswith(save_status, "save failed") && save_status != "read-only preview" && save_status != "memory buffer"
   if save_ok { _record_write(b) }
   if save_ok && was_dirty && !now_dirty && tools.shader_stage(path) != "" && path!=_live_path { _compile_shader(false) }
   if _editor_get("lsp_state").get("active", false) && save_ok && (!now_dirty || !was_dirty) {
      _lsp_flush_change()
      _editor_values["lsp_state"] = lsp.did_save(_editor_get("lsp_state"), path)
   }
   0
}

fn _copy_buffer() int {
   def text=ed.join_lines(ed.current_lines(_editor_get("st")))
   _remember_clip(text)
   window.set_clipboard(_editor_get("win"),text)
   _status("copied buffer")
   0
}

fn _remember_clip(str text) {
   _editor_values["kill_ring"]=kills.remember(_editor_values.get("kill_ring",[]),text)
}

fn _kill_ring_open() {
   def ring=_editor_values.get("kill_ring",[])
   if ring.len==0 { _status("Kill ring empty — copy or cut text first") return }
   if ed.current_buffer(_editor_get("st")).get("readonly",false) { _status("Read-only preview") return }
   _editor_values["palette_state"]=pal.open_items(_editor_get("palette_state"),kills.rows(ring),"kill-ring")
   _editor_values["context_state"]=prompt.context_close(_editor_get("context_state"))
   _editor_values["find_state"]=find.dismiss(_editor_get("find_state"))
   _request_full_redraw(3)
   _status("Yank from kill ring")
}

fn _paste_clipboard(bool plain=false) int {
   if !plain && _markdown_buffer() {
      def html = window.get_clipboard(_editor_get("win"),true)
      if html.len > 0 {
         def converted = md.from_html(html)
         if converted.len > 0 {
            _edit_insert(converted)
            _status("Pasted as Markdown")
            return 0
         }
      }
   }
   def text = window.get_clipboard(_editor_get("win"))
   if text.len <= 0 { _status("clipboard empty") return 0 }
   _edit_insert(text)
   _status("pasted")
   0
}

fn _copy_selection_or_buffer() int {
   if ed.selection_valid(_editor_get("st")) && _markdown_buffer() && (_view_mode()=="preview" || _editor_values.get("md_pointer",false)) {
      def text=_preview_selection_text()
      if text!="" { _remember_clip(text) window.set_clipboard(_editor_get("win"),text) _status("Copied preview text") }
      return 0
   }
   def selected = _selected_text_all()
   if selected.len > 0 {
      _remember_clip(selected)
      window.set_clipboard(_editor_get("win"), selected)
      _status("copied selection")
   } else {
      _copy_buffer()
   }
   0
}

fn _cut_selection() int {
   if ed.current_buffer(_editor_get("st")).get("readonly",false) { _status("Read-only preview") return 0 }
   if !_selection_any_valid() { _status("no selection") return 0 }
   def text=_selected_text_all()
   _remember_clip(text)
   window.set_clipboard(_editor_get("win"), text)
   _replace_multi_selections("")
   _status("cut")
}

fn _mark_whole_buffer() int {
   def lines = ed.current_lines(_editor_get("st"))
   _editor_get("st")["sel_a_line"] = 0
   _editor_get("st")["sel_a_col"] = 0
   _editor_get("st")["sel_b_line"] = max(0, lines.len - 1)
   _editor_get("st")["sel_b_col"] = to_str(lines.get(max(0, lines.len - 1), "")).len
   _editor_get("st")["cursor_line"] = int(_editor_get("st").get("sel_b_line", 0))
   _editor_get("st")["cursor_col"] = int(_editor_get("st").get("sel_b_col", 0))
   _editor_get("st")["sel_active"] = true
   _editor_get("st")["multi_selects"] = []
   _status("marked buffer")
   0
}

fn _kill_line() int {
   if ed.current_buffer(_editor_get("st")).get("readonly",false) { _status("Read-only preview") return 0 }
   if _selection_any_valid() { return _cut_selection() }
   def lines = ed.current_lines(_editor_get("st"))
   def row = min(max(int(_editor_get("st").get("cursor_line", 0)), 0), max(0, lines.len - 1))
   def line = to_str(lines.get(row, ""))
   def length=str.utf8_len(line)
   def col = min(max(int(_editor_get("st").get("cursor_col", 0)), 0), length)
   def newline=col==length && row+1<lines.len
   _editor_get("st")["sel_a_line"] = row
   _editor_get("st")["sel_a_col"] = col
   _editor_get("st")["sel_b_line"] = newline ? row+1 : row
   _editor_get("st")["sel_b_col"] = newline ? 0 : length
   _editor_get("st")["sel_active"] = true
   _editor_get("st")["multi_selects"] = []
   _cut_selection()
}

fn _kill_word(bool backwards) int {
   if bool(ed.current_buffer(_editor_get("st")).get("readonly", false)) { _status("read-only preview") return 0 }
   if _selection_any_valid() { _cut_selection() return 0 }
   ;; Reuse the same transient region, clipboard and undo pipeline as C-k.
   ;; The word boundary is shared with M-b/M-f and Ctrl+arrow navigation.
   _set_mark()
   _move_cursor(backwards ? "left" : "right", true)
   if _selection_any_valid() { _cut_selection() }
   else { _clear_selections() }
   _deactivate_mark()
   0
}

fn _kill_buffer() int {
   mut bs = _editor_get("st").get("buffers", [])
   def active = int(_editor_get("st").get("active", 0))
   ;; Guard against accidentally discarding unsaved edits: require a second
   ;; kill-buffer invocation within a short window when the active buffer is
   ;; dirty. The first call only emits a status hint.
   def cur = bs.get(active, {})
   if bool(cur.get("dirty", false)) && !bool(cur.get("readonly", false)) {
      if !bool(_editor_get("st").get("kill_confirm", false)) || int(_editor_get("st").get("kill_confirm_buf", -1)) != active {
         _editor_get("st")["kill_confirm"] = true
         _editor_get("st")["kill_confirm_buf"] = active
         _status("unsaved changes — run kill-buffer again to discard")
         return 0
      }
      _editor_get("st")["kill_confirm"] = false
      _editor_get("st")["kill_confirm_buf"] = -1
   }
   if bs.len <= 1 {
      _editor_values["st"] = ed.state([ed.buffer("untitled.ny", "", "")])
      _buffer_changed(true)
      _nav_record_current()
      _status("new empty buffer")
      return 0
   }
   mut out = []
   mut i = 0
   while i < bs.len {
      if i != active { out = out.append(bs.get(i)) }
      i += 1
   }
   _editor_get("st")["buffers"] = out
   ;; The outgoing buffer is gone. Do not save its caret into the next tab.
   _editor_get("st")["active"] = -1
   _editor_values["st"] = ed.select_buffer(_editor_get("st"), min(max(0, active), out.len - 1))
   _clear_selections()
   _buffer_changed(true)
   _nav_record_current()
   _status("killed buffer")
   0
}

fn _new_scratch(str text="") int {
   mut bs = _editor_get("st").get("buffers", [])
   def idx = bs.len + 1
   mut b = ed.buffer(text=="" ? "*scratch " + to_str(idx) + "*" : "ASCII "+to_str(idx)+".txt", "", text)
   b["kind"] = "scratch"
   b["dirty"] = text!=""
   bs = bs.append(b)
   _editor_get("st")["buffers"] = bs
   _editor_values["st"] = ed.select_buffer(_editor_get("st"), bs.len - 1)
   _clear_selections()
   _buffer_changed(true)
   _nav_record_current()
   _status(text=="" ? "new scratch" : "Editable ASCII copy · Save As to keep it")
   0
}

fn _mutate_lines(list lines, str msg) int {
   _editor_values["hist"] = history.push(_editor_get("hist"), _editor_get("st"))
   _editor_values["st"] = ed.set_lines(_editor_get("st"), lines)
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _follow_cursor()
   _touch_content()
   if msg.len > 0 { _status(msg) }
   0
}

fn _save_all() int {
   def song=studio.dirty(_editor_get("studio"))
   def song_saved=song && studio.save(_editor_get("studio"))
   mut bs = _editor_get("st").get("buffers", [])
   mut saved = song_saved ? 1 : 0
   mut failed = song && !song_saved ? 1 : 0
   mut i = 0
   while i < bs.len {
      mut b = bs.get(i, {})
      def path = to_str(b.get("path", ""))
      if path.len > 0 && !b.get("readonly", false) && b.get("dirty",false) {
         if _can_write(b) && session.write_text(path, ed.join_lines(b.get("lines", [""]))) {
            b["dirty"] = false
            _record_write(b,false)
            bs[i] = b
            saved += 1
         } else {
            ;; write failed (disk full, permissions, etc.) — keep dirty=true
            ;; and surface the failure in the status line so the user knows
            ;; the modeline "MOD" did not actually clear.
            failed += 1
         }
      }
      i += 1
   }
   _editor_get("st")["buffers"] = bs
   if saved>0 && workspace_files.supported() { _editor_values["hist"]=workspace_files.sync_history(_editor_get("hist"),_editor_get("st")) }
   if failed > 0 {
      _status("saved " + to_str(saved) + ", " + to_str(failed) + " failed")
   } else {
      _status("saved " + to_str(saved) + " buffer" + (saved == 1 ? "" : "s"))
   }
   0
}

fn _reload_from_disk() int {
   def path = to_str(ed.current_buffer(_editor_get("st")).get("path", ""))
   if path.len <= 0 || !file_exists(path) { _status("no file to reload") return 0 }
   ;; Guard against clobbering unsaved in-memory edits: same double-tap pattern
   ;; as _kill_buffer. The first invocation only warns; the second one within
   ;; the same editor session actually reloads.
   if bool(ed.current_buffer(_editor_get("st")).get("dirty", false)) {
      def active = int(_editor_get("st").get("active", 0))
      if !bool(_editor_get("st").get("reload_confirm", false)) || int(_editor_get("st").get("reload_confirm_buf", -1)) != active {
         _editor_get("st")["reload_confirm"] = true
         _editor_get("st")["reload_confirm_buf"] = active
         _status("buffer dirty — run reload again to discard edits")
         return 0
      }
      _editor_get("st")["reload_confirm"] = false
      _editor_get("st")["reload_confirm_buf"] = -1
   }
   mut bs = _editor_get("st").get("buffers", [])
   bs[int(_editor_get("st").get("active", 0))] = session.read_buffer(path)
   _editor_get("st")["buffers"] = bs
   _editor_get("st")["cursor_line"] = 0
   _editor_get("st")["cursor_col"] = 0
   _editor_get("st")["scroll"] = 0
   _clear_selections()
   _follow_cursor()
   _touch_content()
   _lsp_sync_current(true)
   _status("reloaded " + ospath.basename(path))
   0
}

fn _copy_file_path() int {
   def path = _current_path()
   if path.len <= 0 { _status("memory buffer") return 0 }
   window.set_clipboard(_editor_get("win"), path)
   _status("copied path")
   0
}

fn _copy_line_info() int {
   def b = ed.current_buffer(_editor_get("st"))
   def path = _buffer_source_path(b)
   def info = (path.len > 0 ? path : to_str(b.get("name", "buffer"))) + ":" +
   to_str(int(_editor_get("st").get("cursor_line", 0)) + 1) + ":" + to_str(int(_editor_get("st").get("cursor_col", 0)) + 1)
   window.set_clipboard(_editor_get("win"), info)
   _status("copied line info")
   0
}

fn _word_byte(int c) bool {
   (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 95
}

fn _word_at_cursor() str {
   def lines = ed.current_lines(_editor_get("st"))
   def int row = int(min(max(int(_editor_get("st").get("cursor_line", 0)), 0), max(0, lines.len - 1)))
   def line = to_str(lines.get(row, ""))
   if line.len <= 0 { return "" }
   mut int col = int(min(max(int(_editor_get("st").get("cursor_col", 0)), 0), line.len - 1))
   if !_word_byte(load8(line, col)) && col > 0 { col -= 1 }
   if !_word_byte(load8(line, col)) { return "" }
   mut int a = col
   while a > 0 && _word_byte(load8(line, a - 1)) { a -= 1 }
   mut int b = col + 1
   while b < line.len && _word_byte(load8(line, b)) { b += 1 }
   str.str_slice(line, a, b)
}

fn _word_prefix_before_cursor() str {
   def lines = ed.current_lines(_editor_get("st"))
   def int row = int(min(max(int(_editor_get("st").get("cursor_line", 0)), 0), max(0, lines.len - 1)))
   def line = to_str(lines.get(row, ""))
   mut int col = int(min(max(int(_editor_get("st").get("cursor_col", 0)), 0), line.len))
   mut int a = col
   while a > 0 && _word_byte(load8(line, a - 1)) { a -= 1 }
   str.str_slice(line, a, col)
}

fn _completion_close() int {
   _editor_get("completion_state")["open"] = false
   _editor_get("completion_state")["items"] = []
   _editor_get("completion_state")["index"] = 0
   0
}

fn _completion_push(list items, str label, str detail, str kind="symbol", str insert="") list {
   if label.len <= 0 || items.len >= 22 { return items }
   mut i = 0
   while i < items.len {
      def row = items.get(i, dict(0))
      if is_dict(row) && to_str(row.get("label", "")) == label { return items }
      i += 1
   }
   mut dict item = dict(4)
   item["label"] = label
   item["detail"] = detail
   item["kind"] = kind
   item["insert"] = insert.len > 0 ? insert : label
   return items.append(item)
}

fn _completion_seed_items(str prefix) list {
   def words = ["fn", "def", "mut", "struct", "enum", "module", "use", "match", "case", "try", "catch", "return", "comptime", "nil", "true", "false", "self"]
   mut out = []
   mut i = 0
   while i < words.len {
      def w = to_str(words.get(i, ""))
      if prefix.len == 0 || str.startswith(w, prefix) { out = _completion_push(out, w, "language", "keyword", w) }
      i += 1
   }
   out
}

fn _completion_scan_line(list out, str prefix, list lines, int li) list {
   if li < 0 || li >= lines.len || out.len >= 22 { return out }
   def line = to_str(lines.get(li, ""))
   mut int i = 0
   while i < line.len && out.len < 22 {
      if !_word_byte(load8(line, i)) { i += 1 continue }
      def start = i
      while i < line.len && _word_byte(load8(line, i)) { i += 1 }
      def word = str.str_slice(line, start, i)
      if word.len > prefix.len && (prefix.len == 0 || str.startswith(word, prefix)) {
         out = _completion_push(out, word, "buffer line " + to_str(li + 1), "symbol", word)
      }
   }
   out
}

fn _completion_items(str prefix, bool lsp_hint=false) list {
   mut out = _completion_seed_items(prefix)
   def lines = ed.current_lines(_editor_get("st"))
   def int cursor = int(min(max(int(_editor_get("st").get("cursor_line", 0)), 0), max(0, lines.len - 1)))
   def int radius = int(min(COMPLETION_SCAN_RADIUS, max(lines.len, 1)))
   def int lo = int(max(0, cursor - radius))
   def int hi = int(min(lines.len, cursor + radius + 1))
   mut int li = lo
   while li < hi && out.len < 22 {
      out = _completion_scan_line(out, prefix, lines, li)
      li += 1
   }
   if out.len < 12 && lines.len <= COMPLETION_SCAN_MAX_LINES {
      li = 0
      while li < lines.len && out.len < 22 {
         if li < lo || li >= hi { out = _completion_scan_line(out, prefix, lines, li) }
         li += 1
      }
   }
   if lsp_hint {
      out = _completion_push(out, "LSP completion requested", to_str(_editor_get("lsp_state").get("last", "waiting for language server")), "lsp", prefix)
   }
   out
}

fn _completion_open(bool lsp_hint=false) int {
   def prefix = _word_prefix_before_cursor()
   def items = _completion_items(prefix, lsp_hint)
   _editor_get("completion_state")["open"] = items.len > 0
   _editor_get("completion_state")["items"] = items
   _editor_get("completion_state")["index"] = 0
   _editor_get("completion_state")["prefix"] = prefix
   if items.len <= 0 { _status("no completions") }
   0
}

fn _completion_help(str title, str detail) int {
   _editor_get("completion_state")["open"] = true
   mut dict item = dict(4)
   item["label"] = title
   item["detail"] = detail
   item["kind"] = "lsp"
   item["insert"] = ""
   _editor_get("completion_state")["items"] = [item]
   _editor_get("completion_state")["index"] = 0
   _editor_get("completion_state")["prefix"] = ""
   0
}

fn _completion_apply() int {
   if !bool(_editor_get("completion_state").get("open", false)) { return 0 }
   def items = _editor_get("completion_state").get("items", [])
   if items.len <= 0 { return _completion_close() }
   def idx = min(max(0, int(_editor_get("completion_state").get("index", 0))), items.len - 1)
   def item = items.get(idx, {})
   def insert = to_str(item.get("insert", ""))
   def prefix = to_str(_editor_get("completion_state").get("prefix", ""))
   if insert.len > prefix.len && str.startswith(insert, prefix) {
      _edit_insert(str.str_slice(insert, prefix.len, insert.len))
   } elif insert.len > 0 && insert != prefix {
      ;; The server's text replaces the typed prefix (case or fuzzy match).
      def int row = int(_editor_get("st").get("cursor_line", 0))
      def int col = int(_editor_get("st").get("cursor_col", 0))
      def int start = int(max(0, col - str.utf8_len(prefix)))
      def lines = ed.current_lines(_editor_get("st"))
      def line = to_str(lines.get(row, ""))
      _editor_values["hist"] = history.push(_editor_get("hist"), _editor_get("st"))
      mut nl = lines
      nl[row] = str.str_slice(line, 0, start) + str.str_slice(line, col, str.utf8_len(line))
      _editor_values["st"] = ed.set_lines(_editor_get("st"), nl)
      _editor_get("st")["cursor_col"] = start
      _edit_insert(insert)
   } else {
      _status(to_str(item.get("detail", item.get("label", ""))))
   }
   _completion_close()
}

fn _completion_handle_key(any data) bool {
   if !bool(_editor_get("completion_state").get("open", false)) {
      if _editor_get("lsp_popup").len > 0 && window.event_key_is(data, key.KEY_ESCAPE) { _lsp_popup_close() return true }
      return false
   }
   def items = _editor_get("completion_state").get("items", [])
   if window.event_key_is(data, key.KEY_ESCAPE) { _completion_close() return true }
   if window.event_key_is(data, key.KEY_DOWN) {
      _editor_get("completion_state")["index"] = items.len <= 0 ? 0 : (int(_editor_get("completion_state").get("index", 0)) + 1) % items.len
      return true
   }
   if window.event_key_is(data, key.KEY_UP) {
      _editor_get("completion_state")["index"] = items.len <= 0 ? 0 : (int(_editor_get("completion_state").get("index", 0)) + items.len - 1) % items.len
      return true
   }
   if window.event_key_is(data, key.KEY_ENTER) || window.event_key_is(data, key.KEY_TAB) { _completion_apply() return true }
   false
}

fn _definition_decl_name(str s, int start) str {
   mut i = start
   while i < s.len {
      def c = load8(s, i)
      if _word_byte(c) { break }
      i += 1
   }
   def first_start = i
   while i < s.len && _word_byte(load8(s, i)) { i += 1 }
   def first = str.str_slice(s, first_start, i)
   mut j = i
   while j < s.len && load8(s, j) == 32 { j += 1 }
   if j < s.len && load8(s, j) == 58 {
      j += 1
      while j < s.len && load8(s, j) == 32 { j += 1 }
      def second_start = j
      while j < s.len && _word_byte(load8(s, j)) { j += 1 }
      def second = str.str_slice(s, second_start, j)
      if second.len > 0 { return second }
   }
   first
}

fn _definition_add(dict idx, str kind, str name, str raw, int line, str path) dict {
   if name.len <= 0 || idx.contains(name) { return idx }
   def int col = int(max(0, str.find(raw, name)))
   mut dict definition = dict(5)
   definition["kind"] = kind
   definition["name"] = name
   definition["path"] = path
   definition["line"] = line
   definition["col"] = col
   idx[name] = definition
   idx
}

fn _definition_index_from_lines(list lines, str path="", int max_lines=0) dict {
   mut idx = dict(128)
   mut int i = 0
   def int n = max_lines > 0 ? min(lines.len, max_lines) : lines.len
   while i < n {
      def raw = to_str(lines.get(i, ""))
      def line = str.strip(raw)
      if str.startswith(line, "fn ") { idx = _definition_add(idx, "fn", _definition_decl_name(line, 3), raw, i, path) }
      elif str.startswith(line, "def ") { idx = _definition_add(idx, "def", _definition_decl_name(line, 4), raw, i, path) }
      elif str.startswith(line, "mut ") { idx = _definition_add(idx, "mut", _definition_decl_name(line, 4), raw, i, path) }
      elif str.startswith(line, "struct ") { idx = _definition_add(idx, "struct", _definition_decl_name(line, 7), raw, i, path) }
      elif str.startswith(line, "enum ") { idx = _definition_add(idx, "enum", _definition_decl_name(line, 5), raw, i, path) }
      elif str.startswith(line, "type ") { idx = _definition_add(idx, "type", _definition_decl_name(line, 5), raw, i, path) }
      elif str.startswith(line, "module ") { idx = _definition_add(idx, "module", _definition_decl_name(line, 7), raw, i, path) }
      i += 1
   }
   idx
}

fn _current_definition_index() dict {
   def b = ed.current_buffer(_editor_get("st"))
   def name = to_str(int(_editor_get("st").get("active", 0))) + ":" + to_str(b.get("name", ""))
   if int(_editor_get("definition_cache_rev")) == int(_editor_get("content_rev")) && to_str(_editor_get("definition_cache_name")) == name { return _editor_get("definition_cache") }
   _editor_values["definition_cache"] = _definition_index_from_lines(ed.current_lines(_editor_get("st")), _current_path())
   _editor_values["definition_cache_rev"] = int(_editor_get("content_rev"))
   _editor_values["definition_cache_name"] = name
   _editor_get("definition_cache")
}

fn _current_definition(str word) dict {
   def idx = _current_definition_index()
   idx.contains(word) ? idx.get(word, dict(0)) : dict(0)
}

fn _source_like_path(str path) bool {
   def str ext = str.lower(ospath.extname(path))
   ext == ".ny" || ext == ".c" || ext == ".h" || ext == ".cpp" || ext == ".hpp" || ext == ".cc" || ext == ".cxx" || ext == ".py" || ext == ".js" || ext == ".ts"
}

fn _goto_max_files() int { common.env_int_clamped("NY_EDITOR_GOTO_MAX_FILES", 160, 16, 2000) }

fn _goto_max_bytes() int { common.env_int_clamped("NY_EDITOR_GOTO_MAX_BYTES", 524288, 4096, 8388608) }

fn _project_definition_key(str active_path, int max_files, int max_bytes) str {
   project.root(_editor_get("project_state")) + "\t" + to_str(project.tree(_editor_get("project_state")).len) + "\t" + ospath.normalize(active_path) + "\t" + to_str(max_files) + "\t" + to_str(max_bytes)
}

fn _prepare_project_definition_cache(str active_path, int max_files, int max_bytes) int {
   def key = _project_definition_key(active_path, max_files, max_bytes)
   if to_str(_editor_get("project_definition_cache_key")) == key { return 0 }
   _editor_values["project_definition_cache_key"] = key
   _editor_values["project_definition_cache"] = borrow(dict(512))
   _editor_values["project_definition_scanned"] = borrow(dict(256))
   _editor_values["project_definition_cache_complete"] = false
   0
}

fn _project_cache_file_defs(str path, str active_path, int max_bytes) int {
   if path.len <= 0 || _editor_get("project_definition_scanned").contains(path) { return 0 }
   _editor_get("project_definition_scanned")[path] = true
   if ospath.normalize(path) == ospath.normalize(active_path) { return 0 }
   def text = session.read_text(path)
   if text.len <= 0 || text.len > max_bytes { return 0 }
   def defs = _definition_index_from_lines(ed.split_lines(text), path)
   def keys = dict_keys(defs)
   mut i = 0
   while i < keys.len {
      def k = to_str(keys.get(i, ""))
      if k.len > 0 && !_editor_get("project_definition_cache").contains(k) {
         _editor_get("project_definition_cache")[k] = defs.get(k, dict(0))
      }
      i += 1
   }
   0
}

fn _find_project_definition(str word) dict {
   if word.len <= 0 { return dict(0) }
   _ensure_project_tree()
   def active_path = ospath.normalize(_current_path())
   def rows = project.tree(_editor_get("project_state"))
   def max_files = _goto_max_files()
   def max_bytes = _goto_max_bytes()
   _prepare_project_definition_cache(active_path, max_files, max_bytes)
   if _editor_get("project_definition_cache").contains(word) { return _editor_get("project_definition_cache").get(word, dict(0)) }
   if bool(_editor_get("project_definition_cache_complete")) { return dict(0) }
   mut checked = _editor_get("project_definition_scanned").len
   mut i = 0
   while i < rows.len && checked < max_files {
      def entry = rows.get(i, {})
      def path = to_str(entry.get("path", ""))
      if !entry.get("dir", false) && path.len > 0 && _source_like_path(path) {
         if !_editor_get("project_definition_scanned").contains(path) {
            checked += 1
            _project_cache_file_defs(path, active_path, max_bytes)
            if _editor_get("project_definition_cache").contains(word) { return _editor_get("project_definition_cache").get(word, dict(0)) }
         }
      }
      i += 1
   }
   if i >= rows.len { _editor_values["project_definition_cache_complete"] = true }
   dict(0)
}

fn _goto_definition() int {
   def word = _word_at_cursor()
   if word.len <= 0 { _status("no symbol") return 0 }
   def here = _current_definition(word)
   if is_dict(here) && here.len > 0 {
      _nav_push_current()
      _editor_get("st")["cursor_line"] = int(here.get("line", 0))
      _editor_get("st")["cursor_col"] = int(here.get("col", 0))
      _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
      _follow_cursor()
      _status("definition " + word)
      return 0
   }
   def found = _find_project_definition(word)
   if is_dict(found) && found.len > 0 {
      _nav_push_current()
      _editor_values["st"] = session.open_file(_editor_get("st"), to_str(found.get("path", "")))
      _editor_get("st")["cursor_line"] = int(found.get("line", 0))
      _editor_get("st")["cursor_col"] = int(found.get("col", 0))
      _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
      _buffer_changed(true)
      _follow_cursor()
      _status("definition " + word)
      return 0
   }
   _lsp_request("definition")
   0
}

fn _select_line() int {
   def lines = ed.current_lines(_editor_get("st"))
   if _extra_cursor_count() > 0 {
      mut ranges = []
      def prow = min(max(int(_editor_get("st").get("cursor_line", 0)), 0), max(0, lines.len - 1))
      ranges = ranges.append(_range_make(prow, 0, prow, to_str(lines.get(prow, "")).len, true))
      def extras = _extra_cursors()
      mut i = 0
      while i < extras.len {
         def row2 = min(max(_cursor_row(extras.get(i)), 0), max(0, lines.len - 1))
         ranges = ranges.append(_range_make(row2, 0, row2, to_str(lines.get(row2, "")).len, false))
         i += 1
      }
      _editor_get("st")["multi_selects"] = ranges
      def p = ranges.get(0, [])
      _editor_get("st")["sel_a_line"] = int(p.get(0, 0))
      _editor_get("st")["sel_a_col"] = int(p.get(1, 0))
      _editor_get("st")["sel_b_line"] = int(p.get(2, 0))
      _editor_get("st")["sel_b_col"] = int(p.get(3, 0))
      _editor_get("st")["sel_active"] = true
      _status("selected " + to_str(ranges.len) + " lines")
      return 0
   }
   def int row = int(min(max(int(_editor_get("st").get("cursor_line", 0)), 0), max(0, lines.len - 1)))
   _editor_get("st")["cursor_line"] = row
   _editor_get("st")["cursor_col"] = to_str(lines.get(row, "")).len
   _editor_get("st")["sel_a_line"] = row
   _editor_get("st")["sel_a_col"] = 0
   _editor_get("st")["sel_b_line"] = row
   _editor_get("st")["sel_b_col"] = int(_editor_get("st").get("cursor_col", 0))
   _editor_get("st")["sel_active"] = true
   _editor_get("st")["multi_selects"] = []
   _status("selected line")
   0
}

fn _duplicate_line() int {
   def lines = ed.current_lines(_editor_get("st"))
   def int row = int(min(max(int(_editor_get("st").get("cursor_line", 0)), 0), max(0, lines.len - 1)))
   mut out = []
   mut int i = 0
   while i < lines.len {
      out = out.append(lines.get(i, ""))
      if i == row { out = out.append(lines.get(i, "")) }
      i += 1
   }
   _editor_get("st")["cursor_line"] = row + 1
   _mutate_lines(out, "duplicated line")
}

fn _delete_line() int {
   def lines = ed.current_lines(_editor_get("st"))
   if lines.len <= 1 {
      _editor_get("st")["cursor_line"] = 0
      _editor_get("st")["cursor_col"] = 0
      return _mutate_lines([""], "deleted line")
   }
   def int row = int(min(max(int(_editor_get("st").get("cursor_line", 0)), 0), lines.len - 1))
   mut out = []
   mut int i = 0
   while i < lines.len {
      if i != row { out = out.append(lines.get(i, "")) }
      i += 1
   }
   _editor_get("st")["cursor_line"] = min(row, out.len - 1)
   _editor_get("st")["cursor_col"] = min(int(_editor_get("st").get("cursor_col", 0)), to_str(out.get(int(_editor_get("st").get("cursor_line", 0)), "")).len)
   _mutate_lines(out, "deleted line")
}

fn _move_line(int dir) int {
   def lines = ed.current_lines(_editor_get("st"))
   if lines.len <= 1 { return 0 }
   def int row = int(min(max(int(_editor_get("st").get("cursor_line", 0)), 0), lines.len - 1))
   def int other = row + dir
   if other < 0 || other >= lines.len { return 0 }
   mut out = lines
   def a = out.get(row, "")
   out[row] = out.get(other, "")
   out[other] = a
   _editor_get("st")["cursor_line"] = other
   _mutate_lines(out, dir < 0 ? "moved line up" : "moved line down")
}

fn _join_line(bool tight=false) int {
   def lines = ed.current_lines(_editor_get("st"))
   def int row = int(min(max(int(_editor_get("st").get("cursor_line", 0)), 0), max(0, lines.len - 1)))
   if row + 1 >= lines.len { return 0 }
   def a = to_str(lines.get(row, ""))
   def b = to_str(lines.get(row + 1, ""))
   def mid = tight || a.len == 0 || b.len == 0 ? "" : " "
   mut out = []
   mut int i = 0
   while i < lines.len {
      if i == row { out = out.append(a + mid + str.strip(b)) }
      elif i != row + 1 { out = out.append(lines.get(i, "")) }
      i += 1
   }
   _editor_get("st")["cursor_col"] = a.len
   _mutate_lines(out, "joined lines")
}

fn _selection_line_span() list {
   def ranges = _selection_ranges_active()
   if ranges.len <= 0 { return [int(_editor_get("st").get("cursor_line", 0)), int(_editor_get("st").get("cursor_line", 0))] }
   mut int lo = 1000000000
   mut int hi = 0
   mut int i = 0
   while i < ranges.len {
      def r = _range_norm(ranges.get(i, []))
      lo = min(lo, int(r.get(0, 0)))
      hi = max(hi, int(r.get(2, 0)))
      i += 1
   }
   [lo, hi]
}

fn _sort_lines() int {
   def lines = ed.current_lines(_editor_get("st"))
   if lines.len <= 1 { return 0 }
   def span = _selection_line_span()
   def int start = int(min(max(int(span.get(0, 0)), 0), lines.len - 1))
   def int end = int(min(max(int(span.get(1, start)), start), lines.len - 1))
   mut part = []
   mut int i = start
   while i <= end { part = part.append(lines.get(i, "")) i += 1 }
   sort(part)
   mut out = lines
   i = 0
   while i < part.len { out[start + i] = part.get(i, "") i += 1 }
   _mutate_lines(out, "sorted lines")
}

fn _rstrip_ws(str s) str {
   mut n = s.len
   while n > 0 {
      def c = load8(s, n - 1)
      if c != 32 && c != 9 { break }
      n -= 1
   }
   str.str_slice(s, 0, n)
}

fn _strip_trailing_ws() int {
   def lines = ed.current_lines(_editor_get("st"))
   mut out = []
   mut changed = false
   mut i = 0
   while i < lines.len {
      def old = to_str(lines.get(i, ""))
      def clean = _rstrip_ws(old)
      if clean != old { changed = true }
      out = out.append(clean)
      i += 1
   }
   if !changed { _status("no trailing whitespace") return 0 }
   _mutate_lines(out, "stripped whitespace")
}

fn _comment_prefix() str {
   def str ext = str.lower(ospath.extname(to_str(ed.current_buffer(_editor_get("st")).get("name", ""))))
   if ext == ".py" || ext == ".sh" || ext == ".rb" || ext == ".pl" || ext == ".yaml" || ext == ".yml" { return "# " }
   if ext == ".lua" { return "-- " }
   "// "
}

fn _toggle_comment() int {
   def lines = ed.current_lines(_editor_get("st"))
   if lines.len <= 0 { return 0 }
   def span = _selection_line_span()
   def int start = int(min(max(int(span.get(0, 0)), 0), lines.len - 1))
   def int end = int(min(max(int(span.get(1, start)), start), lines.len - 1))
   def prefix = _comment_prefix()
   mut all_commented = true
   mut int i = start
   while i <= end {
      if !str.startswith(str.strip(to_str(lines.get(i, ""))), str.strip(prefix)) { all_commented = false break }
      i += 1
   }
   mut out = lines
   i = start
   while i <= end {
      def line = to_str(out.get(i, ""))
      if all_commented {
         def at = str.find(line, str.strip(prefix))
         if at >= 0 { out[i] = str.str_slice(line, 0, at) + str.str_slice(line, at + str.strip(prefix).len, line.len) }
      } else {
         out[i] = prefix + line
      }
      i += 1
   }
   _mutate_lines(out, all_commented ? "uncommented" : "commented")
}

fn _indent_lines(bool outdent=false) int {
   def lines = ed.current_lines(_editor_get("st"))
   if lines.len == 0 { return 0 }
   def span = _selection_line_span()
   def int first = int(min(max(0, int(span.get(0, 0))), lines.len - 1))
   def int last = int(min(max(first, int(span.get(1, first))), lines.len - 1))
   mut updated = lines
   mut int row = first
   mut int caret_shift = 0
   mut changed = false
   while row <= last {
      def line = to_str(updated.get(row, ""))
      mut int remove = 0
      if outdent {
         if line.len > 0 && load8(line, 0) == 9 { remove = 1 }
         else {
            while remove < 3 && remove < line.len && load8(line, remove) == 32 { remove += 1 }
         }
         if remove > 0 { updated[row] = str.str_slice(line, remove, line.len) changed = true }
         if row == int(_editor_get("st").get("cursor_line", 0)) { caret_shift = -remove }
      } else {
         updated[row] = "   " + line
         changed = true
         if row == int(_editor_get("st").get("cursor_line", 0)) { caret_shift = 3 }
      }
      row += 1
   }
   if !changed { return 0 }
   _editor_get("st")["cursor_col"] = max(0, int(_editor_get("st").get("cursor_col", 0)) + caret_shift)
   _clear_selections()
   _mutate_lines(updated, outdent ? "outdented" : "indented")
}

fn _insert_pair(str open, str close) int {
   _apply_hist(history.insert_pair(_editor_get("hist"), _editor_get("st"), open, close))
}

fn _mods_live(any data) int {
   int(data.get("mods", data.get("mod", window.get_modifiers(_editor_get("win")))))
}

fn _ctrl(any data) bool {
   (_mods_live(data) & key.MOD_CONTROL) != 0 || window.key_down(_editor_get("win"), key.KEY_LEFT_CONTROL) || window.key_down(_editor_get("win"), key.KEY_RIGHT_CONTROL) || window.key_down(_editor_get("win"), key.KEY_CTRL)
}

fn _cmd_mod(any data) bool {
   (_mods_live(data) & (key.MOD_CONTROL | key.MOD_SUPER | key.MOD_META)) != 0 || _ctrl(data) || window.key_down(_editor_get("win"), key.KEY_LEFT_SUPER) || window.key_down(_editor_get("win"), key.KEY_RIGHT_SUPER) || window.key_down(_editor_get("win"), key.KEY_SUPER)
}

fn _shift(any data) bool {
   (_mods_live(data) & key.MOD_SHIFT) != 0 || window.key_down(_editor_get("win"), key.KEY_LEFT_SHIFT) || window.key_down(_editor_get("win"), key.KEY_RIGHT_SHIFT) || window.key_down(_editor_get("win"), key.KEY_SHIFT)
}

fn _alt(any data) bool {
   (_mods_live(data) & key.MOD_ALT) != 0 || window.key_down(_editor_get("win"), key.KEY_LEFT_ALT) || window.key_down(_editor_get("win"), key.KEY_RIGHT_ALT) || window.key_down(_editor_get("win"), key.KEY_ALT)
}

fn _key_event_char_cp(any data) int {
   def k = int(data.get("key", key.KEY_NULL))
   def shifted = _shift(data)
   match k {
      key.KEY_A..key.KEY_Z -> shifted ? k : k + 32
      key.KEY_0..key.KEY_9 -> k
      key.KEY_SPACE -> 32
      key.KEY_MINUS -> shifted ? 95 : 45
      key.KEY_EQUAL -> shifted ? 43 : 61
      key.KEY_SEMICOLON -> shifted ? 58 : 59
      key.KEY_APOSTROPHE -> shifted ? 34 : 39
      key.KEY_COMMA -> shifted ? 60 : 44
      key.KEY_PERIOD -> shifted ? 62 : 46
      key.KEY_SLASH -> shifted ? 63 : 47
      key.KEY_GRAVE -> shifted ? 126 : 96
      key.KEY_LEFT_BRACKET -> shifted ? 123 : 91
      key.KEY_RIGHT_BRACKET -> shifted ? 125 : 93
      key.KEY_BACKSLASH -> shifted ? 124 : 92
      _ -> 0
   }
}

fn _same_char_fold(int a, int b) bool {
   if a == b { return true }
   if a >= 65 && a <= 90 && a + 32 == b { return true }
   if a >= 97 && a <= 122 && a - 32 == b { return true }
   false
}

fn _suppress_char_from_key(any data) int {
   def cp = _key_event_char_cp(data)
   if cp > 0 {
      _editor_values["suppress_char_cp"] = cp
      if INPUT_TRACE { print("[editor:key] suppress-char cp=" + to_str(cp)) }
   }
   0
}

fn _consume_suppressed_char(any data) bool {
   def cp = int(data.get("char", 0))
   if int(_editor_get("suppress_char_cp")) <= 0 || cp <= 0 { return false }
   def expected = int(_editor_get("suppress_char_cp"))
   _editor_values["suppress_char_cp"] = 0
   if _same_char_fold(cp, expected) {
      if INPUT_TRACE { print("[editor:char] suppressed cp=" + to_str(cp)) }
      return true
   }
   false
}

fn _line_text_x(dict lay) f64 {
   float(lay.get("edit_x", 0.0)) + _ui_px(bool(_editor_get("st").get("show_line_numbers", true)) ? 58.0 : 16.0) - float(lay.get("scroll_x",0.0))
}

fn _layout_with_terminal(dict lay, f64 sh) dict {
   def st=_editor_get("st")
   def term=_editor_get("term_state")
   lay=chrome.dock_layout(lay,termpane.is_open(term),float(st.get("term_h",0.0)),_dock_motion)
   if termpane.is_open(term) && float(lay.get("dock_full_h",0.0))>0.0 {
      ;; The dock slides as a complete terminal instead of repeatedly
      ;; resizing the shell's character grid on every animation frame.
      def rail_target=bool(st.get("show_hierarchy",true)) ? float(lay.get("rail_full_w",0.0)) : 0.0
      def final_w=float(lay.get("edit_x",0.0))+float(lay.get("edit_w",0.0))-rail_target
      _editor_values["term_state"]=termpane.resize(_editor_get("term_state"),
         float(lay.get("dock_x",0.0))+8.0,float(lay.get("dock_y",0.0))+_ui_px(TERM_TAB_H),
         max(1.0,final_w-16.0),max(1.0,float(lay.get("dock_full_h",1.0))-_ui_px(TERM_TAB_H)-1.0))
   }
   lay
}

fn _dock_resize_hit(dict lay, f64 mx, f64 my) bool {
   _terminal_open() && float(lay.get("dock_h",0.0))>=DOCK_MIN_H && chrome.dock_resize_hit(lay,mx,my,_ui_px(PANEL_SPLIT_HIT))
}

fn _rail_resize_hit(dict lay,f64 x,f64 y) bool {
   bool(_editor_get("st").get("show_hierarchy",true)) && float(lay.get("rail_w",0.0))>=RAIL_MIN_W && ed.divider_hit(lay,x,y)
}

fn _moving_panel_blocks(dict lay,int typ,any data) bool {
   ;; Closing surfaces and translated controls are visual only until
   ;; settled. Keep their visible area from clicking through to the editor.
   ;; Existing press owners still receive release/motion events.
   if !is_dict(data) || _gui_overlay_open() || prompt.rename_is_open(_editor_get("rename_state")) { return false }
   if typ!=window.EVENT_MOUSE_BUTTON_PRESSED && typ!=window.EVENT_MOUSE_SCROLL && typ!=window.EVENT_DATA_DROP { return false }
   if _sidebar_busy() || _editor_drag_active() { return false }
   def x=float(data.get("x",-1.0)),y=float(data.get("y",-1.0))
   def rail_closing=!bool(_editor_get("st").get("show_hierarchy",true))
   if (_rail_moving() || rail_closing) && widgets.hit(x,y,0.0,float(lay.get("rail_y",0.0)),
      float(lay.get("rail_w",0.0)),float(lay.get("rail_h",0.0))) {
      return !(typ==window.EVENT_MOUSE_BUTTON_PRESSED && _rail_resize_hit(lay,x,y))
   }
   if (_dock_moving() || _rail_moving() || !_terminal_open()) && bool(lay.get("dock_open",false)) &&
   widgets.hit(x,y,float(lay.get("dock_x",0.0)),float(lay.get("dock_y",0.0)),float(lay.get("dock_w",0.0)),float(lay.get("dock_h",0.0))) {
      return !(typ==window.EVENT_MOUSE_BUTTON_PRESSED && _dock_resize_hit(lay,x,y))
   }
   false
}

fn _dock_height_from_mouse(dict lay, f64 my) f64 { chrome.dock_height(lay,float(lay.get("status_y",0.0))-my) }

fn _tab_strip(bool terminal, f64 width, int count, int active) dict {
   def key=terminal ? "first_terminal_tab" : "first_file_tab"
   def previous=int(_editor_values.get(key,0))
   def strip_key=[terminal,width,count,active,previous]
   def cached=_editor_values.get("tab_strip_cache",nil)
   if is_dict(cached) && strip_key == _editor_values.get("tab_strip_key",nil) { return cached }
   def strip=chrome.tab_strip(width,count,active,previous,terminal ? _ui_px(TERM_TAB_MIN_W) : _ui_px(TOP_TAB_MIN_W),terminal ? _ui_px(TERM_TAB_MAX_W) : _ui_px(TOP_TAB_MAX_W),terminal,_code_ratio)
   if int(strip["first"])!=previous { _editor_values[key]=strip["first"] }
   _editor_values["tab_strip_key"]=strip_key
   _editor_values["tab_strip_cache"]=strip
   strip
}

fn _tab_row_hit(f64 mx, f64 width, int count, int active, bool terminal) dict {
   chrome.tab_hit(_tab_strip(terminal,width,count,active),mx)
}

fn _term_tab_hit(dict lay, f64 mx, f64 my) dict {
   if !bool(lay.get("dock_open",false)) || !_terminal_open() || _dock_moving() { return _tab_hit_result("", -1, false) }
   def y = float(lay.get("dock_y", 0.0))
   def w = float(lay.get("dock_w", 0.0))
   if my < y || my >= y + min(_ui_px(TERM_TAB_H),float(lay.get("dock_h",_ui_px(TERM_TAB_H)))) || w < _ui_px(36.0) { return _tab_hit_result("", -1, false) }
   def term = _editor_get("term_state")
   _tab_row_hit(mx - float(lay.get("dock_x", 0.0)) - _ui_px(6.0), w - _ui_px(36.0),
      termpane.tab_count(term), termpane.active_tab(term), true)
}

fn _tab_hit_result(str action, int idx, bool has_index) dict {
   mut dict result = dict(has_index ? 2 : 1)
   result["action"] = action
   if has_index { result["idx"] = idx }
   result
}

fn _scrollbar_value_from_mouse(f64 track_y, f64 track_h, int total, int visible, f64 my) int {
   def int max_scroll = max(0, total - visible)
   if max_scroll <= 0 || track_h <= 1.0 { return 0 }
   def f64 thumb_h = max(18.0, track_h * float(visible) / float(max(visible, total)))
   def f64 range = max(1.0, track_h - thumb_h)
   def f64 pos = min(max((my - track_y - thumb_h * 0.5) / range, 0.0), 1.0)
   int(min(max_scroll, max(0, int(pos * float(max_scroll) + 0.5))))
}

fn _scrollbar_track_hit(f64 mx, f64 my, f64 x, f64 y, f64 w, f64 h) bool {
   h > 8.0 && mx >= x && mx <= x + w && my >= y && my <= y + h
}

fn _editor_scrollbar_target(dict lay, f64 mx, f64 my) dict {
   def lines = ed.current_lines(_editor_get("st"))
   def visible = _code_visible_rows(float(lay.get("edit_h", 0.0)))
   if lines.len <= visible { return dict(0) }
   def x = float(lay.get("edit_x", 0.0)) + float(lay.get("edit_w", 0.0)) - 18.0
   def y = float(lay.get("edit_y", 0.0)) + 10.0
   def h = max(1.0, float(lay.get("edit_h", 0.0)) - 20.0)
   if !_scrollbar_track_hit(mx, my, x, y, 18.0, h) { return dict(0) }
   mut dict target = dict(5)
   target["kind"] = "editor"
   target["track_y"] = y
   target["track_h"] = h
   target["total"] = lines.len
   target["visible"] = visible
   target
}

fn _scrollbar_target(str kind, f64 y, f64 h, int total, int visible) dict {
   mut dict target = dict(5)
   target["kind"] = kind
   target["track_y"] = y
   target["track_h"] = h
   target["total"] = total
   target["visible"] = visible
   target
}

fn _rail_scrollbar_target(dict lay, f64 mx, f64 my) dict {
   if !bool(_editor_get("st").get("show_hierarchy", true)) { return dict(0) }
   def rail_x = float(lay.get("rail_x", 0.0))
   def rail_y = float(lay.get("rail_y", 0.0))
   def rail_w = float(lay.get("rail_w", 0.0))
   def rail_h = float(lay.get("rail_h", 0.0))
   if rail_w <= 1.0 || mx < rail_x + rail_w - 16.0 || mx > rail_x + rail_w { return dict(0) }
   def body_y = rail_y + _ui_px(RAIL_TABS_H)
   def body_h = rail_h - _ui_px(RAIL_TABS_H)
   def tab = _rail_tab()
   if tab == "git" {
      def rows_git = project.changes(_editor_get("project_state"))
      def visible_git = _code_tree_visible(body_h)
      def ty = body_y + _ui_px(project.TREE_HEADER_H)
      def th = max(1.0, body_h - _ui_px(project.TREE_HEADER_H))
      if rows_git.len > visible_git && _scrollbar_track_hit(mx, my, rail_x + rail_w - 16.0, ty, 16.0, th) {
         return _scrollbar_target("git", ty, th, rows_git.len, visible_git)
      }
      return dict(0)
   }
   if tab == "timeline" {
      def rows_time = _timeline_rows()
      def visible_time = _code_tree_visible(body_h)
      def ty = body_y + _ui_px(project.TREE_HEADER_H)
      def th = max(1.0, body_h - _ui_px(project.TREE_HEADER_H))
      if rows_time.len > visible_time && _scrollbar_track_hit(mx, my, rail_x + rail_w - 16.0, ty, 16.0, th) {
         return _scrollbar_target("timeline", ty, th, rows_time.len, visible_time)
      }
      return dict(0)
   }
   def show_project = bool(_editor_get("st").get("show_project", true))
   def show_outline = bool(_editor_get("st").get("show_outline", true))
   def syms = show_outline ? _outline_symbols() : []
   def tree_h = (!show_project) ? 0.0 : (show_outline ? _rail_tree_height(body_h, 0, syms.len) : body_h)
   if show_outline {
      def f64 outline_y = float(body_y) + (show_project ? float(tree_h) + 1.0 : 0.0)
      def f64 outline_h = float(body_h) - (outline_y - float(body_y))
      def visible_outline = _outline_visible(outline_h)
      def ty_outline = outline_y + _ui_px(SECTION_H)
      def th_outline = max(1.0, outline_h - _ui_px(SECTION_H))
      if syms.len > visible_outline && _scrollbar_track_hit(mx, my, rail_x + rail_w - 16.0, ty_outline, 16.0, th_outline) {
         return _scrollbar_target("outline", ty_outline, th_outline, syms.len, visible_outline)
      }
   }
   dict(0)
}

fn _scrollbar_target_at(dict lay, f64 mx, f64 my) dict {
   def edit = _editor_scrollbar_target(lay, mx, my)
   if edit.len > 0 { return edit }
   _rail_scrollbar_target(lay, mx, my)
}

fn _apply_scrollbar_target(dict target, f64 my) int {
   if !is_dict(target) || target.len <= 0 { return 0 }
   def value = _scrollbar_value_from_mouse(
      float(target.get("track_y", 0.0)),
      float(target.get("track_h", 1.0)),
      int(target.get("total", 0)),
      int(target.get("visible", 0)),
      my
   )
   match to_str(target.get("kind", "")) {
      "editor" -> { _editor_get("st")["scroll"] = value _editor_get("st")["scroll_follow"] = false }
      "tree" -> { _editor_get("st")["tree_scroll"] = value }
      "outline" -> { _editor_get("st")["outline_scroll"] = value }
      "git" -> { _editor_get("st")["git_scroll"] = value }
      "timeline" -> { _editor_get("st")["timeline_scroll"] = value }
      _ -> {}
   }
   0
}

fn _rail_width_from_mouse(dict lay, f64 mx) f64 {
   def sw=_layout_sw(lay)
   min(max(mx,RAIL_MIN_W),max(0.0,sw-min(320.0,sw*0.60)))
}

fn _place_cursor(dict lay, f64 x, f64 y) int {
   def lines = ed.current_lines(_editor_get("st"))
   if lines.len <= 0 { return 0 }
   def top = float(lay.get("edit_y", 0.0)) + 14.0
   def bottom = float(lay.get("edit_y", 0.0)) + float(lay.get("edit_h", 0.0)) - 8.0
   def view = _fold_visible_indices(lines)
   def int start = _fold_first_visible_at_or_after(view, int(_editor_get("st").get("scroll", 0)))
   def int screen_row = max(0, _code_row_at(lay, min(max(y, top), bottom), 0))
   def int view_row = min(max(0, start + screen_row), max(0, view.len - 1))
   def int row = int(view.get(view_row, 0))
   def line = to_str(lines.get(row, ""))
   _editor_get("st")["cursor_line"] = row
   _editor_get("st")["cursor_col"] = _visual_col_at(line, row, x - _line_text_x(lay))
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _follow_cursor()
   _editor_get("st")["quit_prompt"] = false
   _editor_values["last_escape_ns"] = 0
   0
}

fn _run_code_lens(any lens) int {
   if !is_dict(lens) { return 0 }
   def cmd = lens.get("command", dict(0))
   if !is_dict(cmd) || to_str(cmd.get("command", "")).len <= 0 { _status("code lens has no command") return 0 }
   _editor_values["lsp_state"] = lsp.execute_command(_lsp(), to_str(cmd.get("command", "")), cmd.get("arguments", []))
   _status("code lens: " + to_str(lens.get("title", "")))
   0
}

fn _code_lens_click(f64 x, f64 y) bool {
   def rects = _editor_get("code_lens_rects")
   mut int i = 0
   while i < rects.len {
      def r = rects.get(i, [])
      if is_list(r) && r.len >= 5 && widgets.hit(x, y, float(r.get(0)), float(r.get(1)), float(r.get(2)), float(r.get(3))) {
         _run_code_lens(r.get(4, dict(0)))
         return true
      }
      i += 1
   }
   false
}

fn _click_editor(dict lay, f64 x, f64 y) int {
   def lines = ed.current_lines(_editor_get("st"))
   def view = _fold_visible_indices(lines)
   def int start = _fold_first_visible_at_or_after(view, int(_editor_get("st").get("scroll", 0)))
   def int screen_row = max(0, _code_row_at(lay, y, 0))
   def row = int(view.get(start + screen_row, -1))
   if row < 0 || row >= lines.len { return 0 }
   ;; The gutter (line numbers) toggles breakpoints.
   if x >= float(lay.get("edit_x", 0.0)) && x < _line_text_x(lay) - 6.0 { return _dap_toggle_breakpoint(row) }
   _place_cursor(lay, x, y)
}

fn _palette_matches() list {
   pal.state_matches(_editor_get("palette_state"))
}

fn _palette_open() int {
   _editor_get("palette_state")["cfg"] = _editor_get("command_cfg")
   _editor_values["palette_state"] = pal.open(_editor_get("palette_state"))
   _editor_values["context_state"] = prompt.context_close(_editor_get("context_state"))
   _editor_values["find_state"] = find.dismiss(_editor_get("find_state"))
   _editor_values["rename_state"] = prompt.rename_close(_editor_get("rename_state"))
   _request_full_redraw(3)
   _status("command palette")
   0
}

;; Quick-open keeps its bounded file index while the picker is open. Searching
;; only runs after a query edit; draw frames consume the already ranked rows.
fn _quick_file_index() list {
   def root = project.root(_editor_get("project_state"))
   mut queue = [[root, "", 0]]
   mut files = []
   mut at = 0
   while at < queue.len && at < 900 && files.len < 6000 {
      def item = queue.get(at)
      at += 1
      def dir = to_str(item.get(0, ""))
      def rel = to_str(item.get(1, ""))
      def depth = int(item.get(2, 0))
      def names = sort(osfs.list_dir(dir))
      mut i = 0
      while i < names.len && files.len < 6000 {
         def name = to_str(names.get(i, ""))
         i += 1
         if name.len <= 0 || str.startswith(name, ".") { continue }
         def child = ospath.join(dir, name)
         def relative = rel.len > 0 ? rel + "/" + name : name
         if osfs.is_dir(child) {
            if depth < 8 && queue.len < 900 && name != "build" && name != "node_modules" && name != "target" && name != "__pycache__" && name != "vendor" && name != "dist" {
               queue = queue.append([child, relative, depth + 1])
            }
         } else { files = files.append([name, child, relative]) }
      }
   }
   files
}

fn _quick_file_refresh() int {
   def ps = _editor_get("palette_state")
   def items = _editor_get("quick_file_index")
   mut rows = []
   for i in finder.ranked(items,pal.query(ps),160) {
      def rel = to_str(items.get(i, []).get(2, ""))
      rows=rows.append([rel,"file:"+to_str(i),"",rel,"file"])
   }
   _editor_values["palette_state"] = pal.replace_results(ps, rows)
   0
}

fn _quick_file_open() int {
   _editor_values["quick_file_index"] = _quick_file_index()
   _editor_values["palette_state"] = pal.open_items(_editor_get("palette_state"), [], "files")
   _editor_values["context_state"] = prompt.context_close(_editor_get("context_state"))
   _editor_values["find_state"] = find.dismiss(_editor_get("find_state"))
   _completion_close()
   _quick_file_refresh()
   _request_full_redraw(3)
   _status("quick open project file")
   0
}

fn _goto_line_refresh() int {
   def ps = _editor_get("palette_state")
   def input = str.strip(pal.query(ps))
   mut int i = 0
   while i < input.len {
      def c = load8(input, i)
      if c < 48 || c > 57 { _editor_values["palette_state"] = pal.replace_results(ps, []) return 0 }
      i += 1
   }
   if input.len == 0 { _editor_values["palette_state"] = pal.replace_results(ps, []) return 0 }
   def lines = ed.current_lines(_editor_get("st"))
   def line = min(max(1, int(str.atof(input))), max(1, lines.len))
   _editor_values["palette_state"] = pal.replace_results(ps, [["Line " + to_str(line), "line:" + to_str(line), "", "of " + to_str(lines.len) + " lines", "cursor"]])
   0
}

fn _goto_line_open() int {
   _editor_values["palette_state"] = pal.open_items(_editor_get("palette_state"), [], "goto-line")
   _editor_values["find_state"] = find.dismiss(_editor_get("find_state"))
   _request_full_redraw(3)
   _status("go to line")
   0
}

fn _set_ui_toggle(str key_name) bool {
   def k = "show_" + key_name
   def on = !bool(_editor_get("st").get(k, true))
   _editor_get("st")[k] = on
   _request_full_redraw(2)
   _save_ui_cache()
   on
}

fn _set_focus(str pane, bool announce=true) int {
   _editor_get("st")["focus"] = pane
   _editor_get("term_state")["focus"] = pane == "terminal" && _terminal_open()
   _request_full_redraw(2)
   if announce { _status("focus " + pane) }
   0
}

fn _focus_next() int {
   def current=to_str(_editor_get("st").get("focus","editor"))
   def next=ed.focus_next(current=="files" ? "project" : current,bool(_editor_get("st").get("show_hierarchy",true)),_terminal_open())
   if next!="files" { gui.clear_focus(true) }
   _set_focus(next=="project" && _sidebar_visible() ? "files" : next)
}

fn _pane_resize(str dir) int {
   if dir == "left" {
      _editor_get("st")["rail_w"] = max(RAIL_MIN_W, float(_editor_get("st").get("rail_w", 250.0)) - 24.0)
   } elif dir == "right" {
      _editor_get("st")["show_hierarchy"] = true
      _editor_get("st")["rail_w"] = min(PANE_MAX, float(_editor_get("st").get("rail_w", 250.0)) + 24.0)
   } elif dir == "up" {
      _editor_get("st")["term_h"] = min(PANE_MAX, float(_editor_get("st").get("term_h", 0.0)) + 24.0)
   } elif dir == "down" {
      _editor_get("st")["term_h"] = max(DOCK_MIN_H, float(_editor_get("st").get("term_h", 0.0)) - 24.0)
   }
   _request_full_redraw(2)
   _save_ui_cache()
   _status("resize " + dir)
   0
}

fn _close_focused_pane() int {
   def focus = to_str(_editor_get("st").get("focus", "editor"))
   if focus == "terminal" {
      _terminal_dismiss_animated()
      _set_focus("editor")
   } elif focus == "project" || focus == "files" {
      _editor_get("st")["show_hierarchy"] = false
      _save_ui_cache()
      _set_focus("editor")
   } else {
      _status("editor stays open")
   }
   0
}

fn _lsp_output(str title, str body) int {
   def path = _current_path()
   _editor_values["st"] = session.set_output_buffer(_editor_get("st"), lsp.output_name(path), title + "\n\n" + body)
   0
}

fn _lsp_start() int {
   if ed.current_buffer(_editor_get("st")).get("readonly", false) { _status("lsp skipped for preview") return 0 }
   if _current_path().len <= 0 { _status("save before lsp") return 0 }
   _editor_values["lsp_state"] = lsp.start(_editor_get("lsp_state"), _current_path(), _current_text())
   _status(lsp.status(_editor_get("lsp_state")))
   0
}

;; ---- language server ---------------------------------------------------
;; Requests are asynchronous: _lsp_request sends, _lsp_pump (once per frame)
;; routes the answers. Text changes are debounced into one didChange.
def int LSP_CHANGE_DEBOUNCE_NS = 150000000
def int LSP_COMPLETION_LIMIT = 80

fn _lsp() dict { _editor_get("lsp_state") }

fn _lsp_line_text(int line) str {
   def lines = ed.current_lines(_editor_get("st"))
   line >= 0 && line < lines.len ? to_str(lines.get(line, "")) : ""
}

fn _lsp_cursor() list {
   def int line = int(_editor_get("st").get("cursor_line", 0))
   def int col = int(_editor_get("st").get("cursor_col", 0))
   [line, lsp.lsp_col(_lsp(), _lsp_line_text(line), col)]
}

fn _lsp_mark_dirty() int {
   if _editor_get("lsp_popup").len > 0 && to_str(_editor_get("lsp_popup").get("kind", "")) == "hover" { _lsp_popup_close() }
   if !bool(_lsp().get("active", false)) || _current_path().len <= 0 { return 0 }
   _editor_values["lsp_dirty_at"] = ticks()
   0
}

fn _lsp_flush_change() int {
   if int(_editor_get("lsp_dirty_at")) == 0 { return 0 }
   _editor_values["lsp_dirty_at"] = 0
   def path = _current_path()
   if path.len <= 0 || !bool(_lsp().get("active", false)) { return 0 }
   _editor_values["lsp_state"] = lsp.did_change(_lsp(), path, _current_text())
   _lsp_request_semantic(path)
   _lsp_request_inlay(path)
   _lsp_request_code_lens(path)
   _lsp_request_folding(path)
   0
}

fn _lsp_request_semantic(str path) int {
   if path.len == 0 || !lsp.ready(_lsp()) || !_lsp().get("docs", dict(0)).contains(lsp.uri_of(path)) { return 0 }
   if !_lsp().get("caps", dict(0)).contains("semanticTokensProvider") { return 0 }
   _editor_values["semantic_requested_path"] = path
   _editor_values["lsp_state"] = lsp.semantic_tokens(_lsp(), path)
   0
}

fn _lsp_request_inlay(str path) int {
   if path.len == 0 || !lsp.ready(_lsp()) || !_lsp().get("docs", dict(0)).contains(lsp.uri_of(path)) { return 0 }
   if !_lsp().get("caps", dict(0)).contains("inlayHintProvider") { return 0 }
   _editor_values["inlay_requested_path"] = path
   _editor_values["lsp_state"] = lsp.inlay_hints(_lsp(), path, 0, ed.current_lines(_editor_get("st")).len)
   0
}

fn _lsp_request_code_lens(str path) int {
   if path.len == 0 || !lsp.ready(_lsp()) || !_lsp().get("docs", dict(0)).contains(lsp.uri_of(path)) { return 0 }
   if !_lsp().get("caps", dict(0)).contains("codeLensProvider") { return 0 }
   _editor_values["code_lens_requested_path"] = path
   _editor_values["lsp_state"] = lsp.code_lens(_lsp(), path)
   0
}

fn _lsp_request_folding(str path) int {
   if path.len == 0 || !lsp.ready(_lsp()) || !_lsp().get("docs", dict(0)).contains(lsp.uri_of(path)) { return 0 }
   if !_lsp().get("caps", dict(0)).contains("foldingRangeProvider") { return 0 }
   _editor_values["fold_requested_path"] = path
   _editor_values["lsp_state"] = lsp.folding_ranges(_lsp(), path)
   0
}

fn _lsp_probe_at(str spec) int {
   ;; "line:col", 1-based
   def parts = str.split(spec, ":")
   _editor_get("st")["cursor_line"] = int(max(0, str.atoi(to_str(parts.get(0, "1"))) - 1))
   _editor_get("st")["cursor_col"] = int(max(0, str.atoi(to_str(parts.get(1, "1"))) - 1))
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   0
}

fn _lsp_probe_step() int {
   ;; NY_EDITOR_PROBE_LSP=1 with NY_EDITOR_PROBE_LSP_HOVER / _DEF / _COMPLETE
   ;; positions ("line:col"): drives the real request paths and prints results.
   def int phase = int(_editor_values.get("lsp_probe_phase", 0))
   def int frame = int(_editor_get("frame_count"))
   if frame > 1500 { print("LSP_PROBE timeout phase=" + to_str(phase)) window.set_should_close(_editor_get("win"), true) return 0 }
   if phase == 99 { return 0 }
   if phase == 0 { _lsp_start() _editor_values["lsp_probe_phase"] = 1 return 0 }
   if phase == 1 {
      if !lsp.ready(_lsp()) { return 0 }
      print("LSP_PROBE ready " + to_str(_lsp().get("server", "")))
      _lsp_probe_at(common.env_trim("NY_EDITOR_PROBE_LSP_HOVER"))
      _lsp_request("hover")
      _editor_values["lsp_probe_phase"] = 2
      return 0
   }
   if phase == 2 {
      if _editor_get("lsp_popup").len <= 0 { return 0 }
      print("LSP_PROBE hover " + str.str_replace(to_str(_editor_get("lsp_popup").get("text", "")), "\n", " | "))
      if common.env_trim("NY_EDITOR_PROBE_LSP_HOLD") == "hover" { _editor_values["lsp_probe_phase"] = 99 return 0 }
      _lsp_probe_at(common.env_trim("NY_EDITOR_PROBE_LSP_DEF"))
      _editor_values["lsp_probe_line0"] = int(_editor_get("st").get("cursor_line", 0))
      _lsp_request("definition")
      _editor_values["lsp_probe_phase"] = 3
      return 0
   }
   if phase == 3 {
      if int(_editor_get("st").get("cursor_line", 0)) == int(_editor_values.get("lsp_probe_line0", -1)) { return 0 }
      print("LSP_PROBE definition line=" + to_str(int(_editor_get("st").get("cursor_line", 0)) + 1) + " col=" + to_str(int(_editor_get("st").get("cursor_col", 0)) + 1))
      _lsp_probe_at(common.env_trim("NY_EDITOR_PROBE_LSP_COMPLETE"))
      _lsp_request("completion")
      _editor_values["lsp_probe_phase"] = 4
      return 0
   }
   if phase == 4 {
      if to_str(_editor_get("completion_state").get("source", "")) != "lsp" { return 0 }
      def items = _editor_get("completion_state").get("items", [])
      print("LSP_PROBE completion prefix=" + to_str(_editor_get("completion_state").get("prefix", "")) + " items=" + to_str(items.len) + " first=" + to_str(items.get(0, dict(0)).get("label", "")))
      _completion_close()
      _lsp_probe_at(common.env_trim("NY_EDITOR_PROBE_LSP_DEF"))
      _lsp_request("references")
      _editor_values["lsp_probe_phase"] = 5
      return 0
   }
   if phase == 5 {
      if !str.startswith(to_str(ed.current_buffer(_editor_get("st")).get("name", "")), "lsp:") { return 0 }
      def lines = ed.current_lines(_editor_get("st"))
      print("LSP_PROBE references " + to_str(lines.get(0, "")))
      print("LSP_PROBE diagnostics " + to_str(lsp.diagnostics_count(_lsp(), "")))
      print("LSP_PROBE_OK")
      _editor_values["lsp_probe_phase"] = 6
      window.set_should_close(_editor_get("win"), true)
   }
   0
}

@effects(all)
fn _git_inline_probe(dict lay) int {
   def int phase = int(_editor_values.get("git_inline_probe_phase", 0))
   if int(_editor_get("frame_count")) > 240 { panic("git inline probe timed out") }
   if phase == 0 {
      _git_inline_toggle()
      assert(bool(_editor_get("blame_on")), "git blame loads from the repository")
      _editor_values["git_inline_probe_phase"] = 1
   } elif phase == 1 {
      def info = _editor_get("blame_lines").get("0", dict(0))
      assert(_editor_get("blame_lines").len > 0 && to_str(info.get("author", "")).len > 0, "porcelain blame parsed")
      assert(_editor_get("git_inline_runs").len > 0, "blame annotation rendered")
      ;; Bars are drawn for visible rows only, so require one just when a hunk
      ;; sits in the first screenful (a dirty tree may change only deep lines).
      def hunk_map = _editor_get("blame_hunks")
      mut bool hunk_in_view = false
      mut int hi = 0
      while hi < 12 { if to_str(hunk_map.get(to_str(hi), "")).len > 0 { hunk_in_view = true } hi += 1 }
      if hunk_in_view { assert(int(_editor_get("git_hunk_bars")) > 0, "hunk bars rendered") }
      print("EDITOR-GIT-INLINE-OK")
      _editor_values["git_inline_probe_phase"] = 2
      window.set_should_close(_editor_get("win"), true)
   }
   0
}

@effects(all)
fn _inlay_live_probe(dict lay) int {
   def int phase = int(_editor_values.get("inlay_probe_phase", 0))
   if int(_editor_get("frame_count")) > 5900 {
      def diag = "INLAY-LIVE-DIAG phase=" + to_str(phase) + " hints=" + to_str(_inlays_for_line(0).len) +
      " lens=" + to_str(_editor_get("code_lens_rects").len) + " folds=" + to_str(_editor_get("fold_ranges").len) +
      " fold_rects=" + to_str(_editor_get("fold_rects").len) + " lsp=" + lsp.status(_editor_get("lsp_state"))
      print(diag)
      panic("live inlay probe timed out: " + diag)
   }
   if phase == 1 && (_inlays_for_line(0).len == 0 || _editor_get("code_lens_rects").len == 0 || _editor_get("fold_ranges").len == 0 || _editor_get("fold_rects").len == 0) { msleep(5) return 0 }
   def fb = gfx.read_framebuffer()
   def int width = int(fb.get("width", 0))
   def int height = int(fb.get("height", 0))
   def ptr pixels = __ffi_untag_ptr(fb.get("data", 0))
   assert(width > 0 && height > 0 && !!pixels, "inlay probe reads framebuffer")
   def int x0 = int(_line_text_x(lay) + _measure_prefix("def answer = 43", 10))
   def int y0 = int(_editor_row_y(float(lay.get("edit_y", 0.0)), 0)) + 2
   assert(x0 >= 0 && x0 + 90 < width && y0 >= 0 && y0 + 18 < height, "inlay probe region visible")
   mut samples = []
   mut int changed = 0
   def baseline = _editor_values.get("inlay_probe_pixels", [])
   mut int y = 0
   while y < 18 {
      mut int x = 0
      while x < 90 {
         def int pixel = int(load32(pixels, ((y0 + y) * width + x0 + x) * 4))
         if phase == 0 { samples = samples.append(pixel) }
         elif pixel != int(baseline.get(y * 90 + x, pixel)) { changed += 1 }
         x += 1
      }
      y += 1
   }
   free(pixels)
   if phase == 0 {
      _editor_values["inlay_probe_pixels"] = samples
      _editor_values["inlay_probe_phase"] = 1
      _lsp_start()
   } elif phase == 1 {
      def hints = _inlays_for_line(0)
      def hint = hints.get(0, dict(0))
      assert(to_str(hint.get("label", "")) == ": int" && int(hint.get("col", -1)) == 10, "live server delivered the expected hint")
      def runs = _editor_get("visible_text_runs_cache")
      mut bool displayed = false
      mut int i = 0
      while i + 3 < runs.len {
         def float dx = float(runs.get(i + 1, 0.0)) - float(x0)
         if to_str(runs.get(i, "")) == " : int " && int(runs.get(i + 3, 0)) == 10006 &&
         (dx < 1.0 && dx > -1.0) { displayed = true }
         i += 4
      }
      ;; The hint arrives between frames; the draw that shows it may land a few
      ;; frames later on a loaded host, so retry until the frame budget ends.
      if !displayed { msleep(5) return 0 }
      def lens_rects = _editor_get("code_lens_rects")
      def lens0 = lens_rects.get(0, [])
      def lens1 = lens_rects.get(1, [])
      assert(lens_rects.len == 2 && to_str(lens0.get(4, dict(0)).get("title", "")) == "▶ Run" && to_str(lens1.get(4, dict(0)).get("title", "")) == "Debug", "live code lenses rendered and hit-testable")
      assert(float(lens0.get(2, 0.0)) > 0.0 && float(lens0.get(1, -1.0)) >= _editor_row_y(float(lay.get("edit_y", 0.0)), 0) && float(lens0.get(1, 0.0)) < _editor_row_y(float(lay.get("edit_y", 0.0)), 1), "code lens is placed on its source row")
      if !(changed > 10 && _visual_prefix("def answer = 43", 0, 10) > _measure_prefix("def answer = 43", 10)) { msleep(5) return 0 }
      def folds = _editor_get("fold_ranges")
      def markers = _editor_get("fold_rects")
      def marker = markers.get(0, [])
      assert(folds.len == 1 && int(folds.get(0).get("start", -1)) == 1 && int(folds.get(0).get("end", -1)) == 3 && markers.len == 1, "live folding range rendered in the gutter")
      assert(_fold_rect_click(float(marker.get(0, 0.0)) + 2.0, float(marker.get(1, 0.0)) + 2.0), "fold marker routes a click to its range")
      _editor_values["inlay_probe_phase"] = 10
   } elif phase == 10 {
      def lines = ed.current_lines(_editor_get("st"))
      def view = _fold_visible_indices(lines)
      assert(lines.len == 5 && view.len == 3 && _editor_get("fold_collapsed").contains("1"), "collapsed fold hides its body lines")
      _fold_open_all()
      _editor_values["inlay_probe_phase"] = 11
   } elif phase == 11 {
      def lines = ed.current_lines(_editor_get("st"))
      def view = _fold_visible_indices(lines)
      assert(view.len == lines.len && _editor_get("fold_collapsed").len == 0, "opening all folds restores every line")
      def lens0 = _editor_get("code_lens_rects").get(0, [])
      assert(_code_lens_click(float(lens0.get(0, 0.0)) + 2.0, float(lens0.get(1, 0.0)) + 2.0), "code lens rect routes a click to its command")
      _editor_values["inlay_probe_phase"] = 2
   } elif phase == 2 {
      if !termpane.is_open(_editor_get("term_state")) { msleep(5) return 0 }
      assert(int(_editor_get("term_state").get("active", -1)) >= 0, "code lens process action opens a terminal")
      print("EDITOR-INLAY-LIVE-OK")
      _editor_values["inlay_probe_phase"] = 3
      _editor_values["lsp_state"] = lsp.stop(_lsp())
      window.set_should_close(_editor_get("win"), true)
   }
   0
}

fn _dap_probe_step() int {
   ;; NY_EDITOR_PROBE_DAP=1 NY_EDITOR_PROBE_DAP_BP=<1-based line>: breakpoint,
   ;; start, report the stop, step once, continue to the end.
   def int phase = int(_editor_values.get("dap_probe_phase", 0))
   if int(_editor_get("frame_count")) > 3000 { print("DAP_PROBE timeout phase=" + to_str(phase)) window.set_should_close(_editor_get("win"), true) return 0 }
   if phase == 99 { return 0 }
   if phase == 0 {
      _dap_toggle_breakpoint(int(max(0, str.atoi(common.env_trim("NY_EDITOR_PROBE_DAP_BP")) - 1)))
      _dap_start()
      _editor_values["dap_probe_phase"] = 1
      return 0
   }
   if phase == 1 {
      if !dap.stopped(_dap()) || dap.stack(_dap()).len <= 0 { return 0 }
      def loc = dap.stop_location(_dap())
      print("DAP_PROBE stopped " + to_str(loc.get("name", "")) + " line=" + to_str(int(loc.get("line", 0)) + 1) + " cursor=" + to_str(int(_editor_get("st").get("cursor_line", 0)) + 1) + " frames=" + to_str(dap.stack(_dap()).len))
      if common.env_trim("NY_EDITOR_PROBE_DAP_HOLD") == "stop" { _editor_values["dap_probe_phase"] = 99 return 0 }
      _editor_values["dap_probe_line"] = int(loc.get("line", 0))
      _dap_step("next")
      _editor_values["dap_probe_phase"] = 2
      return 0
   }
   if phase == 2 {
      if !dap.stopped(_dap()) || dap.stack(_dap()).len <= 0 { return 0 }
      print("DAP_PROBE stepped line=" + to_str(int(dap.stop_location(_dap()).get("line", 0)) + 1))
      _dap_toggle_breakpoint(int(max(0, str.atoi(common.env_trim("NY_EDITOR_PROBE_DAP_BP")) - 1)))
      _dap_step("continue")
      _editor_values["dap_probe_phase"] = 3
      return 0
   }
   if phase == 3 {
      if dap.running(_dap()) { return 0 }
      print("DAP_PROBE ended " + dap.status(_dap()))
      print("DAP_PROBE output " + str.str_replace(str.strip(dap.output_text(_dap())), "\n", " | "))
      print("DAP_PROBE_OK")
      _editor_values["dap_probe_phase"] = 99
      window.set_should_close(_editor_get("win"), true)
   }
   0
}

fn _lsp_auto(str kind) int {
   ;; Typing-driven request: only when a server is ready, coalesced per frame.
   if !lsp.ready(_lsp()) || !bool(_lsp().get("popups", true)) { return 0 }
   _editor_values["lsp_auto"] = kind
   _editor_values["lsp_auto_at"] = ticks()
   0
}

fn _lsp_pump() int {
   if !is_dict(_lsp().get("conn", nil)) { return 0 }
   def path = _current_path()
   if lsp.ready(_lsp()) && path.len > 0 && !ed.current_buffer(_editor_get("st")).get("readonly", false) {
      if !_lsp().get("docs", dict(0)).contains(lsp.uri_of(path)) {
         _editor_values["lsp_state"] = lsp.did_open(_lsp(), path, _current_text())
      }
      if to_str(_editor_values.get("semantic_requested_path", "")) != path && int(_editor_get("lsp_dirty_at")) == 0 { _lsp_request_semantic(path) }
      if to_str(_editor_values.get("inlay_requested_path", "")) != path && int(_editor_get("lsp_dirty_at")) == 0 { _lsp_request_inlay(path) }
      if to_str(_editor_values.get("code_lens_requested_path", "")) != path && int(_editor_get("lsp_dirty_at")) == 0 { _lsp_request_code_lens(path) }
      if to_str(_editor_values.get("fold_requested_path", "")) != path && int(_editor_get("lsp_dirty_at")) == 0 { _lsp_request_folding(path) }
   }
   def auto = to_str(_editor_get("lsp_auto"))
   if auto.len > 0 && ticks() - int(_editor_get("lsp_auto_at")) >= 60000000 {
      _editor_values["lsp_auto"] = ""
      _lsp_flush_change()
      def pos = _lsp_cursor()
      if auto == "completion" { _editor_values["lsp_state"] = lsp.completion(_lsp(), _current_path(), int(pos.get(0, 0)), int(pos.get(1, 0))) }
      else { _editor_values["lsp_state"] = lsp.signature_help(_lsp(), _current_path(), int(pos.get(0, 0)), int(pos.get(1, 0))) }
   }
   def int dirty = int(_editor_get("lsp_dirty_at"))
   if dirty > 0 && ticks() - dirty >= LSP_CHANGE_DEBOUNCE_NS { _lsp_flush_change() }
   def events = lsp.pump(_lsp())
   mut int i = 0
   while i < events.len {
      _lsp_event(events.get(i, dict(0)))
      i += 1
   }
   0
}

mut bool LSP_TRACE = false

fn _lsp_event(dict e) int {
   def kind = to_str(e.get("kind", ""))
   if LSP_TRACE { eprint("[lsp] event " + kind + " " + to_str(e.get("text", e.get("request", "")))) }
   if kind == "ready" { _editor_values["semantic_requested_path"] = "" _editor_values["inlay_requested_path"] = "" _editor_values["code_lens_requested_path"] = "" _editor_values["fold_requested_path"] = "" _status(to_str(_lsp().get("last", "lsp ready"))) }
   elif kind == "diagnostics" { _request_full_redraw(1) }
   elif kind == "semantic_tokens" {
      def path = to_str(e.get("path", ""))
      if path == _current_path() && int(_editor_get("lsp_dirty_at")) == 0 {
         mut dict by_line = dict(128)
         for token in e.get("items", []) {
            def key = to_str(int(token.get("line", 0)))
            by_line[key] = by_line.get(key, []).append(token)
         }
         _editor_values["semantic_path"] = path
         _editor_values["semantic_lines"] = by_line
         _editor_values["syntax_cache_rev"] = -1
         _editor_values["visible_runs_cache_key"] = ""
         _request_full_redraw(1)
      }
   }
   elif kind == "inlay_hints" {
      def path = to_str(e.get("path", ""))
      if path == _current_path() && int(_editor_get("lsp_dirty_at")) == 0 {
         mut dict by_line = dict(128)
         for hint in e.get("items", []) {
            def key = to_str(int(hint.get("line", 0)))
            by_line[key] = by_line.get(key, []).append(hint)
         }
         _editor_values["inlay_path"] = path
         _editor_values["inlay_lines"] = by_line
         _editor_values["visible_runs_cache_key"] = ""
         _request_full_redraw(1)
      }
   }
   elif kind == "folding_ranges" {
      def path = to_str(e.get("path", ""))
      if path == _current_path() && int(_editor_get("lsp_dirty_at")) == 0 {
         def ranges = e.get("items", [])
         mut dict keep = dict(0)
         def old = _editor_get("fold_collapsed")
         for r in ranges { def key = to_str(int(r.get("start", 0))) if old.contains(key) { keep[key] = true } }
         _editor_values["fold_path"] = path
         _editor_values["fold_ranges"] = ranges
         _editor_values["fold_collapsed"] = keep
         _editor_values["fold_view_cache_rev"] = -1
         _request_full_redraw(1)
      }
   }
   elif kind == "code_lenses" {
      def path = to_str(e.get("path", ""))
      if path == _current_path() && int(_editor_get("lsp_dirty_at")) == 0 {
         mut dict by_line = dict(32)
         for lens in e.get("items", []) {
            def key = to_str(int(lens.get("line", 0)))
            by_line[key] = by_line.get(key, []).append(lens)
         }
         _editor_values["code_lens_path"] = path
         _editor_values["code_lens_lines"] = by_line
         _request_full_redraw(1)
      }
   }
   elif kind == "command" { _lsp_command_result(e) }
   elif kind == "completion" { _lsp_show_completion(e) }
   elif kind == "hover" { _lsp_show_hover(e) }
   elif kind == "signature" { _lsp_show_signature(e) }
   elif kind == "definition" { _lsp_jump(e.get("locations", []), "definition") }
   elif kind == "references" { _lsp_show_locations(e.get("locations", []), "references") }
   elif kind == "rename" { _lsp_apply_workspace(e.get("edits", dict(0)), "rename") }
   elif kind == "apply_edit" { _lsp_apply_workspace(e.get("edits", dict(0)), "edit") }
   elif kind == "format" { _lsp_apply_current(e.get("edits", []), "format") }
   elif kind == "symbols" { _lsp_show_symbols(e) }
   elif kind == "actions" { _lsp_show_actions(e) }
   elif kind == "message" || kind == "error" { _status(to_str(e.get("text", ""))) }
   0
}

fn _lsp_request(str kind) int {
   if ed.current_buffer(_editor_get("st")).get("readonly", false) { _status("lsp skipped for preview") return 0 }
   def path = _current_path()
   if path.len <= 0 { _status("save before lsp") return 0 }
   if !is_dict(_lsp().get("conn", nil)) { _editor_values["lsp_state"] = lsp.start(_lsp(), path, _current_text()) }
   elif !_lsp().get("docs", dict(0)).contains(lsp.uri_of(path)) { _editor_values["lsp_state"] = lsp.did_open(_lsp(), path, _current_text()) }
   _lsp_flush_change()
   def pos = _lsp_cursor()
   def int line = int(pos.get(0, 0))
   def int col = int(pos.get(1, 0))
   if LSP_TRACE { eprint("[lsp] request " + kind + " " + path + " " + to_str(line) + ":" + to_str(col) + " ready=" + to_str(lsp.ready(_lsp()))) }
   if kind == "completion" {
      _completion_open(false)
      _editor_values["lsp_state"] = lsp.completion(_lsp(), path, line, col)
   } elif kind == "hover" {
      _editor_values["lsp_state"] = lsp.hover(_lsp(), path, line, col)
   } elif kind == "signature" {
      _editor_values["lsp_state"] = lsp.signature_help(_lsp(), path, line, col)
   } elif kind == "definition" {
      _editor_values["lsp_state"] = lsp.definition(_lsp(), path, line, col)
   } elif kind == "references" {
      _editor_values["lsp_state"] = lsp.references(_lsp(), path, line, col)
   } elif kind == "format" {
      _editor_values["lsp_state"] = lsp.formatting(_lsp(), path)
   } elif kind == "symbols" {
      _editor_values["lsp_state"] = lsp.document_symbols(_lsp(), path)
   } elif kind == "actions" {
      _editor_values["lsp_state"] = lsp.code_actions(_lsp(), path, line, col)
   }
   _status(to_str(_lsp().get("last", "lsp")))
   0
}

fn _lsp_command_result(dict e) int {
   def action = e.get("result", nil)
   if !is_dict(action) { _status("lsp command complete") return 0 }
   def kind = to_str(action.get("kind", ""))
   def save_uri = to_str(action.get("save", ""))
   if save_uri.len > 0 && save_uri == lsp.uri_of(_current_path()) && bool(ed.current_buffer(_editor_get("st")).get("dirty", false)) { _save() }
   if kind == "message" {
      _status(to_str(action.get("text", "lsp command")))
   } elif kind == "process" {
      def cmd = to_str(action.get("command", ""))
      mut argv = []
      for arg in action.get("args", []) { argv = argv.append(to_str(arg)) }
      if cmd.len > 0 {
         def title = to_str(action.get("title", "command"))
         _terminal_reopen()
         _editor_values["term_state"] = termpane.open_command(_editor_get("term_state"), title, cmd, argv, "$ " + str.join([cmd].extend(argv), " ") + "\n")
         _set_focus("terminal", false)
         _status(title)
      }
   } elif kind == "debug" {
      def cfg = action.get("configuration", dict(0))
      def program = to_str(cfg.get("program", ""))
      if program.len > 0 {
         _editor_values["dap_state"] = dap.launch(_dap(), program, [], to_str(cfg.get("cwd", "")))
         _editor_values["dap_panel"] = true
         _status(dap.status(_dap()))
      }
   } else { _status("lsp command complete") }
   0
}

fn _lsp_rename(str new_name) int {
   def path = _current_path()
   if path.len <= 0 || new_name.len <= 0 { return 0 }
   _lsp_flush_change()
   def pos = _lsp_cursor()
   _editor_values["lsp_state"] = lsp.rename(_lsp(), path, int(pos.get(0, 0)), int(pos.get(1, 0)), new_name)
   _status("rename to " + new_name)
   0
}

fn _lsp_diagnostics() int {
   def path = _current_path()
   if path.len <= 0 { _status("save before diagnostics") return 0 }
   if lsp.ready(_lsp()) {
      _editor_get("lsp_state")["diagnostics"] = lsp.diagnostics_for(_lsp(), path)
   } else {
      def res = tools.check_file(path)
      def ds = lsp.diagnostics_from_check(res)
      _editor_get("lsp_state")["diagnostics"] = ds
      _lsp().get("diag_by_path", dict(8))[path] = ds
   }
   _lsp_output("LSP diagnostics", lsp.diagnostics_text(_lsp()))
   _status(to_str(lsp.diagnostics_count(_lsp(), path)) + " diagnostics")
   0
}

;; ---- completion / hover / signature ----
fn _lsp_show_completion(dict e) int {
   if !bool(_lsp().get("popups", true)) { return 0 }
   if lsp.norm_path(to_str(e.get("path", ""))) != lsp.norm_path(_current_path()) || int(e.get("line", -1)) != int(_editor_get("st").get("cursor_line", 0)) { return 0 }
   def prefix = _word_prefix_before_cursor()
   def lp = str.lower(prefix)
   def items = e.get("items", [])
   mut exact = []
   mut loose = []
   mut int i = 0
   while i < items.len && exact.len < LSP_COMPLETION_LIMIT {
      def it = items.get(i, dict(0))
      i += 1
      def label = to_str(it.get("label", ""))
      def f = to_str(it.get("filter", label))
      if prefix.len > 0 {
         if str.startswith(f, prefix) { exact = exact.append(it) }
         elif loose.len < LSP_COMPLETION_LIMIT && str.startswith(str.lower(f), lp) { loose = loose.append(it) }
         continue
      }
      exact = exact.append(it)
   }
   mut out = exact
   mut int j = 0
   while j < loose.len && out.len < LSP_COMPLETION_LIMIT { out = out.append(loose.get(j)) j += 1 }
   if out.len <= 0 {
      if !bool(_editor_get("completion_state").get("open", false)) { _status("no completions") }
      return 0
   }
   _editor_get("completion_state")["open"] = true
   _editor_get("completion_state")["items"] = out
   _editor_get("completion_state")["index"] = 0
   _editor_get("completion_state")["top"] = 0
   _editor_get("completion_state")["prefix"] = prefix
   _editor_get("completion_state")["source"] = "lsp"
   0
}

fn _lsp_popup_open(str kind, str title, str text, int line, int col, int hl_start=-1, int hl_end=-1) int {
   def popup = {"kind": kind, "title": title, "text": text}
   popup["line"] = line
   popup["col"] = col
   popup["path"] = _current_path()
   popup["hl_start"] = hl_start
   popup["hl_end"] = hl_end
   _editor_values["lsp_popup"] = popup
   _request_full_redraw(1)
   0
}

fn _lsp_popup_close() int {
   if _editor_get("lsp_popup").len > 0 { _editor_values["lsp_popup"] = dict(0) _request_full_redraw(1) }
   0
}

fn _lsp_show_hover(dict e) int {
   def text = str.strip(to_str(e.get("text", "")))
   if text.len <= 0 { _status("no hover information") return 0 }
   if !bool(_lsp().get("popups", true)) { _lsp_output("hover", text) return 0 }
   _lsp_popup_open("hover", "", text, int(_editor_get("st").get("cursor_line", 0)), int(_editor_get("st").get("cursor_col", 0)))
}

fn _lsp_show_signature(dict e) int {
   def sig = e.get("signature", dict(0))
   def label = to_str(sig.get("label", ""))
   if label.len <= 0 { _lsp_popup_close() return 0 }
   def doc = str.strip(to_str(sig.get("doc", "")))
   _lsp_popup_open("signature", label, doc, int(_editor_get("st").get("cursor_line", 0)), int(_editor_get("st").get("cursor_col", 0)), int(sig.get("param_start", -1)), int(sig.get("param_end", -1)))
}

;; ---- locations ----
fn _show_line(int line) int {
   "Put the cursor on a line of the open buffer, counted from zero."
   _editor_get("st")["cursor_line"]=max(0,line)
   _editor_get("st")["cursor_col"]=0
   _clear_selections()
   ;; Some lines above it, so the code around it reads.
   _editor_get("st")["scroll"]=max(0,line-12)
   _editor_values["st"]=ed.clamp_cursor(_editor_get("st"))
   _follow_cursor()
   _nav_record_current()
   0
}

fn _lsp_goto(dict loc) int {
   def path = to_str(loc.get("path", ""))
   if path.len <= 0 { return 0 }
   if lsp.norm_path(path) != lsp.norm_path(_current_path()) { _open_file(path) } else { _nav_push_current() }
   def lines = ed.current_lines(_editor_get("st"))
   def int line = int(min(max(int(loc.get("line", 0)), 0), max(0, lines.len - 1)))
   _editor_get("st")["cursor_line"] = line
   _editor_get("st")["cursor_col"] = lsp.editor_col(_lsp(), to_str(lines.get(line, "")), int(loc.get("col", 0)))
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _follow_cursor()
   _nav_record_current()
   0
}

fn _lsp_jump(list locs, str what) int {
   if locs.len <= 0 { _status("no " + what + " found") return 0 }
   _lsp_goto(locs.get(0, dict(0)))
   if locs.len > 1 { _lsp_show_locations(locs, what) }
   _status(what + (locs.len > 1 ? " (" + to_str(locs.len) + " candidates)" : ""))
   0
}

fn _lsp_file_line(str path, int line) str {
   if lsp.norm_path(path) == lsp.norm_path(_current_path()) { return _lsp_line_text(line) }
   def r = file_read(path)
   if !is_ok(r) { return "" }
   to_str(ed.split_lines(unwrap(r)).get(line, ""))
}

fn _lsp_show_locations(list locs, str what) int {
   if locs.len <= 0 { _status("no " + what + " found") return 0 }
   mut rows = []
   mut int i = 0
   while i < locs.len && i < 500 {
      def l = locs.get(i, dict(0))
      def p = to_str(l.get("path", ""))
      def int ln = int(l.get("line", 0))
      rows = rows.append(p + ":" + to_str(ln + 1) + ":" + to_str(int(l.get("col", 0)) + 1) + ":  " + str.strip(_lsp_file_line(p, ln)))
      i += 1
   }
   _lsp_output(what + " (" + to_str(locs.len) + ")", str.join(rows, "\n"))
   _status(to_str(locs.len) + " " + what)
   0
}

fn _lsp_show_symbols(dict e) int {
   def syms = e.get("symbols", [])
   if syms.len <= 0 { _status("no symbols") return 0 }
   def path = to_str(e.get("path", _current_path()))
   mut rows = []
   mut int i = 0
   while i < syms.len {
      def s = syms.get(i, dict(0))
      def p = to_str(s.get("path", path))
      rows = rows.append(p + ":" + to_str(int(s.get("line", 0)) + 1) + ":" + to_str(int(s.get("col", 0)) + 1) + ":  " + str.repeat("  ", int(s.get("depth", 0))) + to_str(s.get("kind", "")) + " " + to_str(s.get("name", "")) + "  " + to_str(s.get("detail", "")))
      i += 1
   }
   _lsp_output("symbols (" + to_str(syms.len) + ")", str.join(rows, "\n"))
   0
}

fn _lsp_show_actions(dict e) int {
   def acts = e.get("actions", [])
   if acts.len <= 0 { _status("no code actions here") return 0 }
   ;; Apply the preferred (first) quick fix; list the rest.
   def first = acts.get(0, dict(0))
   def edits = first.get("edit", dict(0))
   if is_dict(edits) && edits.len > 0 { _lsp_apply_workspace(edits, to_str(first.get("title", "action"))) }
   def c = first.get("command", nil)
   if is_dict(c) { _editor_values["lsp_state"] = lsp.execute_command(_lsp(), to_str(c.get("command", "")), c.get("arguments", [])) }
   if acts.len > 1 {
      mut rows = []
      mut int i = 0
      while i < acts.len { rows = rows.append(to_str(i + 1) + ". " + to_str(acts.get(i, dict(0)).get("title", ""))) i += 1 }
      _lsp_output("code actions", str.join(rows, "\n"))
   }
   0
}

;; ---- edits ----
fn _lsp_edit_before(dict a, dict b) bool {
   def int al = int(a.get("line", 0))
   def int bl = int(b.get("line", 0))
   al > bl || (al == bl && int(a.get("col", 0)) > int(b.get("col", 0)))
}

fn _lsp_apply_lines(list lines, list edits) list {
   ;; Apply from the end of the document backwards so earlier ranges stay valid.
   mut order = []
   mut int i = 0
   while i < edits.len {
      def e = edits.get(i, dict(0))
      mut int k = 0
      while k < order.len && !_lsp_edit_before(e, order.get(k, dict(0))) { k += 1 }
      order = slice(order, 0, k).append(e).extend(slice(order, k, order.len))
      i += 1
   }
   mut out = lines
   i = 0
   while i < order.len {
      def e = order.get(i, dict(0))
      def int sl = int(max(0, int(e.get("line", 0))))
      def int el = int(max(sl, int(e.get("end_line", sl))))
      def sline = sl < out.len ? to_str(out.get(sl, "")) : ""
      def eline = el < out.len ? to_str(out.get(el, "")) : ""
      def int sc = lsp.editor_col(_lsp(), sline, int(e.get("col", 0)))
      def int ec = lsp.editor_col(_lsp(), eline, int(e.get("end_col", 0)))
      def merged = str.str_slice(sline, 0, sc) + to_str(e.get("text", "")) + str.str_slice(eline, ec, str.utf8_len(eline))
      def mid = ed.split_lines(merged)
      def int hi = int(min(out.len, el + 1))
      out = slice(out, 0, int(min(sl, out.len))).extend(mid).extend(slice(out, hi, out.len))
      i += 1
   }
   out.len > 0 ? out : [""]
}

fn _lsp_apply_current(list edits, str what) int {
   if edits.len <= 0 { _status(what + ": no changes") return 0 }
   _editor_values["hist"] = history.push(_editor_get("hist"), _editor_get("st"))
   _editor_values["st"] = ed.set_lines(_editor_get("st"), _lsp_apply_lines(ed.current_lines(_editor_get("st")), edits))
   _buffer_changed(true)
   _status(what + ": " + to_str(edits.len) + " edit" + (edits.len == 1 ? "" : "s"))
   0
}

fn _lsp_apply_workspace(dict by_path, str what) int {
   if by_path.len <= 0 { _status(what + ": no changes") return 0 }
   def cur = _current_path()
   mut int files = 0
   mut int total = 0
   for p in by_path.keys() {
      def path = to_str(p)
      def edits = by_path.get(p, [])
      if edits.len <= 0 { continue }
      total += edits.len
      files += 1
      if lsp.norm_path(path) == lsp.norm_path(cur) {
         _editor_values["hist"] = history.push(_editor_get("hist"), _editor_get("st"))
         _editor_values["st"] = ed.set_lines(_editor_get("st"), _lsp_apply_lines(ed.current_lines(_editor_get("st")), edits))
         continue
      }
      ;; Another open buffer: edit it in place; otherwise rewrite the file.
      mut bool done = false
      mut bs = _editor_get("st").get("buffers", [])
      mut int bi = 0
      while bi < bs.len {
         mut b = bs.get(bi, dict(0))
         if is_dict(b) && lsp.norm_path(_buffer_source_path(b)) == lsp.norm_path(path) {
            b["lines"] = _lsp_apply_lines(b.get("lines", [""]), edits)
            b["dirty"] = true
            bs[bi] = b
            done = true
            break
         }
         bi += 1
      }
      if done { _editor_get("st")["buffers"] = bs continue }
      def r = file_read(path)
      if is_ok(r) {
         def text = ed.join_lines(_lsp_apply_lines(ed.split_lines(unwrap(r)), edits))
         file_write(path, text)
      }
   }
   _buffer_changed(true)
   _status(what + ": " + to_str(total) + " edits in " + to_str(files) + " file" + (files == 1 ? "" : "s"))
   0
}

;; ---- drawing ----
fn _diag_color(int severity) any {
   severity == 1 ? C_DIAG_ERROR : (severity == 2 ? C_DIAG_WARN : (severity == 3 ? C_DIAG_INFO : C_DIAG_HINT))
}

fn _draw_squiggle(f64 x0, f64 x1, f64 y, any c) int {
   ;; A 2px zig-zag drawn as alternating dashes: cheap and crisp at any scale.
   mut f64 x = x0
   mut int k = 0
   while x < x1 {
      def f64 w = float(min(3.0, x1 - x))
      _fill_rect(x, y + (k % 2 == 0 ? 0.0 : 1.5), w, 1.5, c)
      x += 3.0
      k += 1
   }
   0
}

fn _draw_diagnostics(dict lay) int {
   def path = _current_path()
   if path.len <= 0 { return 0 }
   def ds = lsp.diagnostics_for(_lsp(), path)
   if ds.len <= 0 { return 0 }
   def lines = ed.current_lines(_editor_get("st"))
   def int scroll = int(_editor_get("st").get("scroll", 0))
   def int rows = _code_visible_rows(float(lay.get("edit_h", 0.0)))
   def view = _fold_visible_indices(lines)
   def int start = _fold_first_visible_at_or_after(view, scroll)
   def f64 text_x = _line_text_x(lay)
   def f64 edit_x = float(lay.get("edit_x", 0.0))
   def f64 right = edit_x + float(lay.get("edit_w", 0.0)) - 12.0
   def f64 top = float(lay.get("edit_y", 0.0))
   ;; Strongest diagnostic per line wins the gutter mark and the inline message.
   mut dict worst = dict(16)
   mut int i = 0
   while i < ds.len {
      def d = ds.get(i, dict(0))
      i += 1
      def int sl = int(d.get("line", 0))
      def int el = int(max(sl, int(d.get("end_line", sl))))
      if el < scroll { continue }
      def int sev = int(d.get("severity", 1))
      def c = _diag_color(sev)
      mut int ln = int(max(sl, scroll))
      while ln <= el && ln < lines.len {
         def int sr = _fold_visible_index(view, ln) - start
         if sr < 0 { ln += 1 continue }
         if sr >= rows { break }
         def text = to_str(lines.get(ln, ""))
         def int a = ln == sl ? lsp.editor_col(_lsp(), text, int(d.get("col", 0))) : 0
         mut int b = ln == el ? lsp.editor_col(_lsp(), text, int(d.get("end_col", 0))) : str.utf8_len(text)
         if b <= a { b = a + 1 }
         def f64 y = float(_editor_row_y(top, sr)) + float(_line_h()) - 3.0
         def f64 x0 = text_x + _visual_prefix(text, ln, a)
         def f64 x1 = float(min(right, float(max(x0 + 6.0, text_x + _visual_prefix(text, ln, b)))))
         _draw_squiggle(x0, x1, y, c)
         ln += 1
      }
      if sl >= scroll {
         def int sl_sr = _fold_visible_index(view, sl) - start
         if sl_sr >= 0 && sl_sr < rows {
            def key = to_str(sl)
            if !worst.contains(key) || int(worst.get(key, dict(0)).get("severity", 9)) > sev { worst[key] = d }
         }
      }
   }
   mut runs = []
   def int sf = int(_editor_get("font_small"))
   for k in worst.keys() {
      def d = worst.get(k, dict(0))
      def int ln = int(d.get("line", 0))
      def int sr = _fold_visible_index(view, ln) - start
      if sr < 0 || sr >= rows { continue }
      def int sev = int(d.get("severity", 1))
      def c = _diag_color(sev)
      def f64 row_y = float(_editor_row_y(top, sr))
      ;; gutter dot
      _fill_rect(edit_x + 4.0, row_y + float(_line_h()) * 0.5 - 3.0, 6.0, 6.0, c)
      ;; inline message after the code, faded, truncated to the pane
      def text = to_str(lines.get(ln, ""))
      def f64 mx = text_x + _visual_prefix(text, ln, str.utf8_len(text)) + 28.0
      if mx < right - 40.0 {
         def msg = _fit_chrome_text(sf, str.str_replace(to_str(d.get("message", "")), "\n", "  "), right - mx)
         _fill_rect(mx - 10.0, row_y + 3.0, _measure_ui(sf, msg, 0.0) + 20.0, float(_line_h()) - 6.0, gfx.color_alpha(c, 0.10))
         runs = _append_text_run(runs, msg, mx, _row_text_y(sf, row_y, float(_line_h())), _pack(gfx.color_alpha(c, 0.92)))
      }
   }
   _flush_rects()
   if runs.len > 0 { ui_batch.queue_text_runs_flat_colors(sf, runs) }
   0
}

fn _lsp_plain(str line) str {
   ;; Markdown to plain text for popups: drop emphasis and code markers,
   ;; turn headings and list markers into clean prefixes.
   mut t = str.str_replace(str.str_replace(str.str_replace(line, "**", ""), "__", ""), "`", "")
   def lead = str.strip(t)
   if str.startswith(lead, "- ") || str.startswith(lead, "* ") { t = "•  " + str.str_slice(lead, 2, str.utf8_len(lead)) }
   elif str.startswith(lead, "#") {
      mut int i = 0
      while i < lead.len && load8(lead, i) == 35 { i += 1 }
      t = str.strip(str.str_slice(lead, i, str.utf8_len(lead)))
   }
   t
}

fn _lsp_wrap(int font, str text, f64 width, int max_lines) list {
   mut out = []
   def paras = str.split(text, "\n")
   mut int p = 0
   mut bool last_blank = true
   while p < paras.len && out.len < max_lines {
      def raw = to_str(paras.get(p, ""))
      p += 1
      if str.startswith(str.strip(raw), "```") { continue }
      def para = _lsp_plain(raw)
      if str.strip(para).len == 0 {
         if !last_blank { out = out.append("") }
         last_blank = true
         continue
      }
      last_blank = false
      def words = str.split(para, " ")
      mut line = ""
      mut int w = 0
      while w < words.len {
         def word = to_str(words.get(w, ""))
         def cand = line.len > 0 ? line + " " + word : word
         if line.len > 0 && _measure_ui(font, cand, 0.0) > width {
            out = out.append(line)
            if out.len >= max_lines { break }
            line = word
         } else { line = cand }
         w += 1
      }
      if out.len < max_lines { out = out.append(line) }
   }
   out
}

fn _draw_lsp_popup(dict lay, f64 sw, f64 sh) int {
   def pop = _editor_get("lsp_popup")
   if pop.len <= 0 { return 0 }
   if to_str(pop.get("path", "")) != _current_path() || int(pop.get("line", -1)) != int(_editor_get("st").get("cursor_line", 0)) {
      _editor_values["lsp_popup"] = dict(0)
      return 0
   }
   if bool(_editor_get("completion_state").get("open", false)) { return 0 }
   def int bf = int(_editor_get("font_body"))
   def int sf = int(_editor_get("font_small"))
   def lines = ed.current_lines(_editor_get("st"))
   def int row = int(pop.get("line", 0))
   def int scroll = int(_editor_get("st").get("scroll", 0))
   def line = to_str(lines.get(int(min(max(row, 0), max(0, lines.len - 1))), ""))
   def f64 ax = _line_text_x(lay) + _visual_prefix(line, row, int(pop.get("col", 0)))
   def f64 row_y = float(_editor_row_y(float(lay.get("edit_y", 0.0)), int(max(0, row - scroll))))
   def f64 w = float(min(620.0, max(320.0, sw * 0.46)))
   def f64 pad = 12.0
   def title = to_str(pop.get("title", ""))
   def body = _lsp_wrap(sf, to_str(pop.get("text", "")), w - pad * 2.0, 14)
   def f64 lh = 18.0
   def f64 title_h = title.len > 0 ? 28.0 : 0.0
   def f64 h = pad * 2.0 + title_h + float(body.len) * lh
   ;; Prefer above the cursor line, like a tooltip; fall below when no room.
   mut f64 y = row_y - h - 6.0
   if y < float(lay.get("edit_y", 0.0)) { y = row_y + float(_line_h()) + 6.0 }
   def fit = _fit_rect(ax - pad, y, w, h, sw, sh - float(_status_h()), 8.0)
   def f64 x = float(fit.get(0, ax))
   y = float(fit.get(1, y))
   _fill_rect(x + 2.0, y + 3.0, w, h, gfx.color_alpha(C_BG, 0.45))
   _fill_rect(x, y, w, h, gfx.color_alpha(C_PANE_2, 0.985))
   _stroke_rect(x, y, w, h, C_LINE_2, 1.0)
   _fill_rect(x, y, 2.0, h, to_str(pop.get("kind", "")) == "signature" ? C_CYAN : C_ACCENT)
   mut body_runs = []
   mut small_runs = []
   if title.len > 0 {
      def ty = _row_text_y(bf, y + pad - 4.0, 28.0)
      def int hs = int(pop.get("hl_start", -1))
      def int he = int(pop.get("hl_end", -1))
      def t = _fit_chrome_text(bf, title, w - pad * 2.0)
      if hs >= 0 && he > hs && he <= t.len {
         def before = str.str_slice(t, 0, hs)
         def mid = str.str_slice(t, hs, he)
         def f64 bx = x + pad + _measure_ui(bf, before, 0.0)
         _fill_rect(bx - 2.0, y + pad, _measure_ui(bf, mid, 0.0) + 4.0, 22.0, gfx.color_alpha(C_CYAN, 0.18))
         body_runs = _append_text_run(body_runs, t, x + pad, ty, U_TEXT)
      } else {
         body_runs = _append_text_run(body_runs, t, x + pad, ty, U_TEXT)
      }
      _fill_rect(x + pad, y + pad + title_h - 3.0, w - pad * 2.0, 1.0, C_LINE)
   }
   mut int i = 0
   while i < body.len {
      def by = y + pad + title_h + float(i) * lh
      small_runs = _append_text_run(small_runs, to_str(body.get(i, "")), x + pad, _row_text_y(sf, by, lh), U_MUTED)
      i += 1
   }
   _flush_rects()
   if body_runs.len > 0 { ui_batch.queue_text_runs_flat_colors(bf, body_runs) }
   if small_runs.len > 0 { ui_batch.queue_text_runs_flat_colors(sf, small_runs) }
   0
}

;; ---- debugger (DAP) -------------------------------------------------------
;; F8 starts (or F5 continues), F9 toggles a breakpoint (also a gutter click),
;; C-SPC d n/s/f step over/in/out, C-SPC d q stops. Execution stops jump to
;; the source line; a panel shows the stack, variables and program output.
fn _dap() dict { _editor_get("dap_state") }

fn _dap_start() int {
   if dap.running(_dap()) {
      if dap.stopped(_dap()) { _editor_values["dap_state"] = dap.continue_run(_dap()) }
      _status(dap.status(_dap()))
      return 0
   }
   def path = _current_path()
   if path.len <= 0 || !file_exists(path) { _status("save the file before debugging") return 0 }
   if !ed.current_buffer(_editor_get("st")).get("readonly", false) && ed.current_buffer(_editor_get("st")).get("dirty", false) { _save() }
   _editor_values["dap_state"] = dap.launch(_dap(), path, [], project.root(_editor_get("project_state")))
   _editor_values["dap_panel"] = true
   _status(dap.status(_dap()))
   0
}

fn _dap_toggle_breakpoint(int line=-1) int {
   def path = _current_path()
   if path.len <= 0 { _status("save the file before adding breakpoints") return 0 }
   def int row = line >= 0 ? line : int(_editor_get("st").get("cursor_line", 0))
   _editor_values["dap_state"] = dap.toggle_breakpoint(_dap(), path, row)
   _status((dap.has_breakpoint(_dap(), path, row) ? "breakpoint at " : "removed breakpoint at ") + ospath.basename(path) + ":" + to_str(row + 1))
   _request_full_redraw(1)
   0
}

fn _dap_step(str how) int {
   if !dap.running(_dap()) { _status("no debug session (F8 starts one)") return 0 }
   if how == "pause" { _editor_values["dap_state"] = dap.pause(_dap()) }
   elif !dap.stopped(_dap()) { _status("program is running") return 0 }
   elif how == "continue" { _editor_values["dap_state"] = dap.continue_run(_dap()) }
   elif how == "next" { _editor_values["dap_state"] = dap.step_over(_dap()) }
   elif how == "step" { _editor_values["dap_state"] = dap.step_in(_dap()) }
   elif how == "finish" { _editor_values["dap_state"] = dap.step_out(_dap()) }
   _status(dap.status(_dap()))
   0
}

fn _dap_stop() int {
   if !dap.running(_dap()) { _status("no debug session") return 0 }
   _editor_values["dap_state"] = dap.stop(_dap())
   _status("debug session stopped")
   _request_full_redraw(1)
   0
}

fn _dap_evaluate() int {
   if !dap.stopped(_dap()) { _status("evaluate needs a stopped program") return 0 }
   def sel = ed.selection_valid(_editor_get("st")) ? ed.selection_text(_editor_get("st")) : _word_at_cursor()
   if sel.len <= 0 { _status("nothing to evaluate") return 0 }
   _editor_values["dap_state"] = dap.evaluate(_dap(), sel)
   0
}

fn _dap_show_location() int {
   def loc = dap.stop_location(_dap())
   def path = to_str(loc.get("path", ""))
   if path.len <= 0 || !file_exists(path) { return 0 }
   if lsp.norm_path(path) != lsp.norm_path(_current_path()) { _open_file(path) }
   def lines = ed.current_lines(_editor_get("st"))
   _editor_get("st")["cursor_line"] = int(min(max(int(loc.get("line", 0)), 0), max(0, lines.len - 1)))
   _editor_get("st")["cursor_col"] = 0
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _follow_cursor()
   _request_full_redraw(1)
   0
}

fn _dap_pump() int {
   if !is_dict(_dap().get("conn", nil)) { return 0 }
   def events = dap.pump(_dap())
   mut int i = 0
   while i < events.len {
      def e = events.get(i, dict(0))
      def kind = to_str(e.get("kind", ""))
      if kind == "frames" { _dap_show_location() _status(dap.status(_dap())) }
      elif kind == "evaluate" { _status(to_str(e.get("expr", "")) + " = " + to_str(e.get("value", ""))) }
      elif kind == "exited" || kind == "terminated" || kind == "error" { _status(dap.status(_dap())) _request_full_redraw(1) }
      elif kind == "output" || kind == "continued" || kind == "variables" { _request_full_redraw(1) }
      i += 1
   }
   0
}

fn _draw_debug_gutter(dict lay) int {
   def path = _current_path()
   if path.len <= 0 { return 0 }
   def bps = dap.breakpoints_for(_dap(), path)
   def loc = dap.stopped(_dap()) ? dap.stop_location(_dap()) : dict(0)
   def bool here = loc.len > 0 && lsp.norm_path(to_str(loc.get("path", ""))) == lsp.norm_path(path)
   if bps.len <= 0 && !here { return 0 }
   def int scroll = int(_editor_get("st").get("scroll", 0))
   def int rows = _code_visible_rows(float(lay.get("edit_h", 0.0)))
   def lines = ed.current_lines(_editor_get("st"))
   def view = _fold_visible_indices(lines)
   def int start = _fold_first_visible_at_or_after(view, scroll)
   def f64 top = float(lay.get("edit_y", 0.0))
   def f64 gx = float(lay.get("edit_x", 0.0))
   def f64 lh = float(_line_h())
   if here {
      def int ln = int(loc.get("line", 0))
      def int sr = _fold_visible_index(view, ln) - start
      if sr >= 0 && sr < rows {
         def f64 y = float(_editor_row_y(top, sr))
         _fill_rect(gx, y, float(lay.get("edit_w", 0.0)), lh, gfx.color_alpha(C_EXEC, 0.10))
         _fill_rect(gx, y, 3.0, lh, C_EXEC)
      }
   }
   mut int i = 0
   while i < bps.len {
      def int ln = int(bps.get(i, -1))
      i += 1
      def int sr = _fold_visible_index(view, ln) - start
      if sr < 0 || sr >= rows { continue }
      def f64 y = float(_editor_row_y(top, sr))
      def f64 d = float(min(9.0, lh - 8.0))
      ;; A rounded dot left of the line numbers: a cross of rects reads as a
      ;; circle at this size.
      def f64 cx = gx + 4.0
      def f64 cy = y + (lh - d) * 0.5
      _fill_rect(cx + 2.0, cy, d - 4.0, d, C_BREAK)
      _fill_rect(cx, cy + 2.0, d, d - 4.0, C_BREAK)
      _fill_rect(cx + 1.0, cy + 1.0, d - 2.0, d - 2.0, C_BREAK)
   }
   _flush_rects()
   0
}

fn _draw_debug_panel(dict lay, f64 sw, f64 sh) int {
   if !bool(_editor_values.get("dap_panel", false)) { return 0 }
   def st = _dap()
   if !dap.running(st) && dap.output_text(st).len <= 0 { return 0 }
   def int bf = int(_editor_get("font_body"))
   def int sf = int(_editor_get("font_small"))
   def f64 w = float(min(440.0, max(300.0, float(lay.get("edit_w", 0.0)) * 0.36)))
   def f64 x = float(lay.get("edit_x", 0.0)) + float(lay.get("edit_w", 0.0)) - w - 14.0
   def f64 y = float(lay.get("edit_y", 0.0)) + 12.0
   mut rows = []
   def frames = dap.stack(st)
   mut int i = 0
   while i < frames.len && i < 6 {
      def f = frames.get(i, dict(0))
      rows = rows.append([to_str(f.get("name", "?")), ospath.basename(to_str(f.get("path", ""))) + ":" + to_str(int(f.get("line", 0)) + 1), i == int(st.get("frame",0)) ? U_TEXT : U_MUTED])
      i += 1
   }
   for s in dap.variables(st) {
      def vars = s.get("vars", [])
      if vars.len <= 0 { continue }
      rows = rows.append([to_str(s.get("name", "")), "", U_ACCENT])
      mut int j = 0
      while j < vars.len && j < 8 {
         def v = vars.get(j, dict(0))
         rows = rows.append(["  " + to_str(v.get("name", "")), to_str(v.get("value", "")), U_MUTED])
         j += 1
      }
   }
   def out_lines = str.split(str.strip(dap.output_text(st)), "\n")
   mut tail = []
   mut int k = int(max(0, out_lines.len - 5))
   while k < out_lines.len { def l = to_str(out_lines.get(k, "")) if l.len > 0 && !str.startswith(l, "ny-dap: building") { tail = tail.append(l) } k += 1 }
   def f64 rh = 20.0
   def f64 head_h = 32.0
   def f64 h = head_h + float(rows.len) * rh + (tail.len > 0 ? 10.0 + float(tail.len) * 18.0 : 0.0) + 10.0
   _fill_rect(x + 2.0, y + 3.0, w, h, gfx.color_alpha(C_BG, 0.45))
   _fill_rect(x, y, w, h, gfx.color_alpha(C_PANE_2, 0.97))
   _stroke_rect(x, y, w, h, C_LINE_2, 1.0)
   def phase = dap.running(st) ? (dap.stopped(st) ? "Paused" : "Running") : "Ended"
   def pc = dap.stopped(st) ? C_EXEC : (dap.running(st) ? C_OK : C_DIM)
   _fill_rect(x + 12.0, y + 13.0, 7.0, 7.0, pc)
   mut body = []
   mut small = []
   body = _append_text_run(body, phase, x + 26.0, _row_text_y(bf, y + 2.0, 28.0), U_TEXT)
   small = _append_right_run(small, sf, _fit_chrome_text(sf, dap.status(st), w * 0.6), x + w - 12.0, _row_text_y(sf, y + 2.0, 28.0), U_DIM)
   _fill_rect(x + 10.0, y + head_h - 2.0, w - 20.0, 1.0, C_LINE)
   def int frame_count=int(min(6,frames.len))
   def int current=int(st.get("frame",0))
   mut int r = 0
   while r < rows.len {
      def row = rows.get(r, [])
      def f64 ry = y + head_h + float(r) * rh
      def left = _fit_chrome_text(sf, to_str(row.get(0, "")), w * 0.48 - (r<frame_count ? 16.0 : 0.0))
      small = _append_text_run(small, left, x + (r<frame_count ? 29.0 : 14.0), _row_text_y(sf, ry, rh), int(row.get(2, U_MUTED)))
      def right = _fit_chrome_text(sf, to_str(row.get(1, "")), w * 0.46)
      small = _append_right_run(small, sf, right, x + w - 14.0, _row_text_y(sf, ry, rh), U_DIM)
      r += 1
   }
   if tail.len > 0 {
      def f64 oy = y + head_h + float(rows.len) * rh + 6.0
      _fill_rect(x + 10.0, oy, w - 20.0, 1.0, C_LINE)
      mut int t = 0
      while t < tail.len {
         small = _append_text_run(small, _fit_chrome_text(sf, to_str(tail.get(t, "")), w - 28.0), x + 14.0, _row_text_y(sf, oy + 4.0 + float(t) * 18.0, 18.0), U_ACCENT_2)
         t += 1
      }
   }
   _flush_rects()
   if current>=0 && current<frame_count {
      _draw_icon("chevron",x+12.0,_center_y(y+head_h+float(current)*rh,rh,14.0),14.0,C_ACCENT)
   }
   if body.len > 0 { ui_batch.queue_text_runs_flat_colors(bf, body) }
   if small.len > 0 { ui_batch.queue_text_runs_flat_colors(sf, small) }
   0
}

fn _run_command(str id) int {
   _editor_values["ui_state"] = interact.history_add(_editor_get("ui_state"), id)
   _request_full_redraw(2)
   if id != "quit" {
      _editor_get("st")["quit_prompt"] = false
      _editor_values["last_escape_ns"] = 0
   }
   if id == "workspace-scene" { _workspace_request("scene") }
   elif id == "workspace-expo" { _workspace_request("expo") }
   elif id == "workspace-input" { _workspace_request("input") }
   elif id == "workspace-audio" { _audio_workspace_open() }
   elif id == "open-daw" { _=_launch_daw() }
   elif id == "workspace-files" { _workspace_request() }
   elif id=="browse-files" {
      if _sidebar_busy() { _status("Finish the current file operation first") return 0 }
      _editor_values["palette_state"]=pal.dismiss(_editor_get("palette_state"))
      _editor_values["context_state"]=prompt.context_close(_editor_get("context_state"))
      _sidebar_focus()
      _=files_workspace.sidebar_tool(_sidebar_host(),_editor_get("win"),id)
   }
   elif id=="file-manager" { _workspace_request("manager") }
   elif ["system-processes","system-performance","system-network","disk-usage"].contains(id) {
      if _sidebar_busy() { _status("Finish the current file operation first") return 0 }
      _editor_values["palette_state"]=pal.dismiss(_editor_get("palette_state"))
      _editor_values["context_state"]=prompt.context_close(_editor_get("context_state"))
      _sidebar_focus()
      if !files_workspace.sidebar_tool(_sidebar_host(),_editor_get("win"),id) { _status("This tool is unavailable") }
   }
   elif id == "reveal-in-files" || id == "inspect-file" {
      def file=_current_path()
      if file=="" || !osfs.is_file(file) { _status("No file on disk for this buffer") }
      else {
         _workspace_request()
         if _workspace_pending() {
            if id=="reveal-in-files" { _editor_values["reveal_file"]=file }
            else { _editor_values["preview_file"]=file }
         }
      }
   }
   elif id == "save" { _save() }
   elif id == "save-as" { _save_as_open() }
   elif id == "save-all" { _save_all() }
   elif id == "reload" { _reload_from_disk() }
   elif id == "copy-path" { _copy_file_path() }
   elif id == "copy-relative-path" { _copy_relative_path(_current_path()) }
   elif id == "copy-line-info" { _copy_line_info() }
   elif id == "open-file" { _quick_file_open() }
   elif id == "goto-line" { _goto_line_open() }
   elif id == "new-file" { _sidebar_target_action("new-file") }
   elif id == "delete-file" { _sidebar_target_action("trash-file") }
   elif id == "undo-file-op" { _sidebar_target_action("undo-file-op") }
   elif id == "redo-file-op" { _sidebar_target_action("redo-file-op") }
   elif id == "new-scratch" { _new_scratch() }
   elif id == "kill-buffer" { _kill_buffer() }
   elif id == "diff-clipboard" { _diff_clipboard() }
   elif id == "run" { _run_current_file() }
   elif id == "shader-compile" { _compile_shader() }
   elif id == "check" { _check_current_file() }
   elif id == "format" { _format_current_file() }
   elif id == "git-blame" { _git_inline_toggle() }
   elif id == "fold-toggle" { _fold_toggle_at_cursor() }
   elif id == "fold-close" { _fold_close_at_cursor() }
   elif id == "fold-open-all" { _fold_open_all() }
   elif id == "debug" || id == "dap-debug" || id == "debug-start" { _dap_start() }
   elif id == "debug-stop" { _dap_stop() }
   elif id == "debug-pause" { _dap_step("pause") }
   elif id == "debug-eval" { _dap_evaluate() }
   elif id == "debug-panel" { _editor_values["dap_panel"] = !bool(_editor_values.get("dap_panel", true)) _request_full_redraw(1) }
   elif id == "debug-terminal" { _debug_start_current() }
   elif id == "debug-break_point" { _dap_toggle_breakpoint() }
   elif id == "debug-continue" { if dap.running(_dap()) { _dap_step("continue") } else { _dap_start() } }
   elif id == "debug-next" { _dap_step("next") }
   elif id == "debug-step" { _dap_step("step") }
   elif id == "debug-finish" { _dap_step("finish") }
   elif id == "debug-backtrace" { _lsp_output("debugger", dap.state_text(_dap()) + "\n\nOutput\n" + dap.output_text(_dap()) + "\n\nDebugger\n" + dap.console_text(_dap())) }
   elif id == "debug-until-line" { _debug_until_current_line() }
   elif id == "debug-jump-line" { _debug_jump_current_line() }
   elif id == "debug-inspect-line" { _debug_inspect_line() }
   elif id == "debug-reverse-continue" { _debug_send("reverse-continue") }
   elif id == "debug-reverse-next" { _debug_send("reverse-next") }
   elif id == "debug-reverse-step" { _debug_send("reverse-step") }
   elif id == "debug-coredump" { _debug_load_coredump() }
   elif id == "refresh" { _refresh_project() }
   elif id == "rename" { _sidebar_target_action("rename-file") }
   elif id == "find" { _find_open() }
   elif id == "find-buffers" { _find_buffers_open() }
   elif id == "replace" { _find_replace_open() }
   elif id == "find-next" { _find_step(1) }
   elif id == "find-prev" { _find_step(-1) }
   elif id == "replace-current" { _find_replace_current() }
   elif id == "replace-all" { _find_replace_all() }
   elif id == "find-toggle-regex" { _find_toggle("regex") }
   elif id == "find-toggle-case" { _find_toggle("case") }
   elif id == "find-toggle-word" { _find_toggle("word") }
   elif id == "palette" { _palette_open() }
   elif id == "switch-buffer" { _switch_buffer_open() }
   elif id == "buffer-info" { _buffer_info_open() }
   elif id == "display-settings" { _inspector_open(1) }
   elif id == "project-changes" {
      _editor_get("st")["show_hierarchy"]=true
      _select_rail_tab("git")
      _save_ui_cache()
   }
   elif id == "describe-key" {
      _editor_values["describe_key"] = true
      _status("Describe key: press a key or chord")
   }
   elif id == "describe-bindings" {
      _palette_open()
      _editor_values["palette_state"]=pal.open_items(_editor_get("palette_state"),cmd.help_rows(_keymap_context()),"bindings")
      _status("Active bindings — search by key, command or description")
   }
   elif id == "toggle-show-keys" { SHOW_LAST_KEY=!SHOW_LAST_KEY _status(SHOW_LAST_KEY ? "Key display on" : "Key display off") }
   elif id == "describe-prefix" { _open_chord_prefix("C-SPC h") }
   elif id == "quit" {
      if _editor_get("st").get("quit_prompt", false) && _quit_dirty()==0 { _quit_commit() }
      else { _quit_open() }
   }
   elif id == "undo" { _undo() }
   elif id == "redo" { _redo() }
   elif id == "copy" {
      _copy_selection_or_buffer()
      _deactivate_mark()
   }
   elif id == "cut" {
      _cut_selection()
      _editor_get("st")["mark_active"] = false
   }
   elif id == "paste" { _paste_clipboard() }
   elif id == "paste-plain" { _paste_clipboard(true) }
   elif id == "kill-ring" { _kill_ring_open() }
   elif id == "markdown-preview" { _toggle_markdown() }
   elif id == "view-source" { _set_view_mode("source") }
   elif id == "view-split" { _set_view_mode("split") }
   elif id == "view-preview" { _set_view_mode("preview") }
   elif id == "mark-whole" { _mark_whole_buffer() }
   elif id == "set-mark" { _set_mark() }
   elif id == "exchange-mark" { _exchange_mark() }
   elif id == "select-line" { _select_line() }
   elif id == "kill-line" { _kill_line() }
   elif id == "kill-next-word" { _kill_word(false) }
   elif id == "kill-prev-word" { _kill_word(true) }
   elif id == "duplicate-line" { _duplicate_line() }
   elif id == "delete-line" { _delete_line() }
   elif id == "move-line-up" { _move_line(-1) }
   elif id == "move-line-down" { _move_line(1) }
   elif id == "join-lines" { _join_line(false) }
   elif id == "join-lines-tight" { _join_line(true) }
   elif id == "sort-lines" { _sort_lines() }
   elif id == "toggle-comment" { _toggle_comment() }
   elif id == "strip-trailing-whitespace" { _strip_trailing_ws() }
   elif id == "color-picker" { _color_picker_open() }
   elif id == "next" { _nav_push_current() _editor_values["st"] = ed.switch_buffer(_editor_get("st"), 1) _buffer_changed(true) _nav_record_current() _status("next buffer") }
   elif id == "prev" { _nav_push_current() _editor_values["st"] = ed.switch_buffer(_editor_get("st"), -1) _buffer_changed(true) _nav_record_current() _status("previous buffer") }
   elif id == "go-back" { _nav_go(-1) }
   elif id == "go-forward" { _nav_go(1) }
   elif id == "go-definition" { _goto_definition() }
   elif id == "toggle-sidebar" {
      def on = !bool(_editor_get("st").get("show_hierarchy", true))
      _editor_get("st")["show_hierarchy"] = on
      if on && !bool(_editor_get("st").get("show_project", true)) && !bool(_editor_get("st").get("show_outline", true)) { _editor_get("st")["show_project"] = true }
      if !on && ["project","files"].contains(to_str(_editor_get("st").get("focus", "editor"))) { _set_focus("editor", false) }
      _save_ui_cache()
      _status(on ? "hierarchy on" : "hierarchy off")
   }
   elif id == "toggle-titlebar" { _status(_set_ui_toggle("titlebar") ? "title bar on" : "title bar off") }
   elif id == "zoom-in" { _zoom_editor_font(1) }
   elif id == "zoom-out" { _zoom_editor_font(-1) }
   elif id == "zoom-reset" { _reset_editor_font() }
   elif id == "pane-next" { _focus_next() }
   elif id == "pane-project" { _editor_get("st")["show_hierarchy"] = true _save_ui_cache() _set_focus(_sidebar_visible() ? "files" : "project") }
   elif id == "pane-editor" { _set_focus("editor") }
   elif id == "pane-terminal" { if _terminal_open() { _set_focus("terminal") } else { _status("terminal closed") } }
   elif id == "pane-close" { _close_focused_pane() }
   elif id == "pane-only" { _editor_get("st")["show_hierarchy"] = false _terminal_dismiss_animated() _save_ui_cache() _set_focus("editor") }
   elif id == "pane-split-below" { _terminal_reopen() _editor_values["term_state"] = termpane.open_shell(_editor_get("term_state")) _set_focus("terminal") }
   elif id == "pane-split-right" { _editor_get("st")["show_hierarchy"] = true _editor_get("st")["show_project"] = true _editor_get("st")["show_outline"] = true _save_ui_cache() _set_focus(_sidebar_visible() ? "files" : "project") }
   elif id == "pane-balance" { _editor_get("st")["rail_w"] = 240.0 _editor_get("st")["rail_split"] = 0.0 _editor_get("st")["term_h"] = 200.0 _save_ui_cache() _status("panes balanced") }
   elif id == "toggle-fullscreen" { window.toggle_window_fullscreen(_editor_get("win")) _status("fullscreen") }
   elif id == "pane-resize-left" { _pane_resize("left") }
   elif id == "pane-resize-right" { _pane_resize("right") }
   elif id == "pane-resize-up" { _pane_resize("up") }
   elif id == "pane-resize-down" { _pane_resize("down") }
   elif id == "cancel" { _clear_selections() _status("cancel") }
   elif id == "backspace" { _edit_backspace() }
   elif id == "delete-char" { _edit_delete() }
   elif id == "newline" { _edit_newline() }
   elif id == "move-left" { _move_cursor("left", false) }
   elif id == "move-right" { _move_cursor("right", false) }
   elif id == "move-up" { _move_cursor("up", false) }
   elif id == "move-down" { _move_cursor("down", false) }
   elif id == "move-left-fast" { _move_cursor("left", true) }
   elif id == "move-right-fast" { _move_cursor("right", true) }
   elif id == "move-up-fast" { _move_cursor("up", true) }
   elif id == "move-down-fast" { _move_cursor("down", true) }
   elif id == "page-up" { _page_cursor(-1, false) }
   elif id == "page-down" { _page_cursor(1, false) }
   elif id == "line-start" { _line_edge("start", false) }
   elif id == "line-end" { _line_edge("end", false) }
   elif id == "buffer-start" { _buffer_edge("start", false) }
   elif id == "buffer-end" {
      _buffer_edge("end", false)
   }
   elif id == "cursor-add-above" { _add_extra_cursor(-1) }
   elif id == "cursor-add-below" { _add_extra_cursor(1) }
   elif id == "cursor-clear-extra" { _clear_extra_cursors() }
   elif id == "toggle-project" { _status(_set_ui_toggle("project") ? "project tree on" : "project tree off") }
   elif id == "toggle-outline" { _status(_set_ui_toggle("outline") ? "outline on" : "outline off") }
   elif id == "toggle-status" { _status(_set_ui_toggle("status") ? "status on" : "status off") }
   elif id == "toggle-perf" { _perf_toggle() }
   elif id == "toggle-line-numbers" { _status(_set_ui_toggle("line_numbers") ? "line numbers on" : "line numbers off") }
   elif id == "toggle-indent-guides" { _status(_set_ui_toggle("indent_guides") ? "indent guides on" : "indent guides off") }
   elif _run_terminal_action(id) { }
   elif id == "toggle-lsp-popups" { _editor_values["lsp_state"] = lsp.toggle_popups(_editor_get("lsp_state")) _status(to_str(_editor_get("lsp_state").get("last", "lsp"))) }
   elif id == "lsp-status" { _lsp_output("LSP status", lsp.status(_editor_get("lsp_state")) + "\n\n" + lsp.diagnostics_text(_editor_get("lsp_state"))) _status("lsp status") }
   elif id == "lsp-start" { _lsp_start() }
   elif id == "lsp-restart" { _editor_values["lsp_state"] = lsp.restart(_editor_get("lsp_state"), _current_path(), _current_text()) _lsp_output("LSP status", lsp.status(_editor_get("lsp_state"))) _status(lsp.status(_editor_get("lsp_state"))) }
   elif id == "lsp-stop" { _editor_values["lsp_state"] = lsp.stop(_editor_get("lsp_state")) _status(lsp.status(_editor_get("lsp_state"))) }
   elif id == "lsp-diagnostics" { _lsp_diagnostics() }
   elif id == "lsp-complete" { _lsp_request("completion") }
   elif id == "lsp-hover" { _lsp_request("hover") }
   elif id == "lsp-definition" { _lsp_request("definition") }
   elif id == "lsp-references" { _lsp_request("references") }
   elif id == "lsp-format" { _lsp_request("format") }
   elif id == "lsp-symbols" { _lsp_request("symbols") }
   elif id == "lsp-actions" { _lsp_request("actions") }
   elif id == "lsp-signature" { _lsp_request("signature") }
   elif id == "lsp-rename" {
      def word = _word_at_cursor()
      if word.len <= 0 { _status("no symbol under cursor") }
      else { _editor_values["rename_state"] = prompt.rename_start(_editor_get("rename_state"), {"name": word, "action": "symbol", "rel": word}) }
   }
   else { _status("unknown command " + id) }
   if !["palette","switch-buffer","find-buffers","open-file","goto-line","describe-bindings","kill-ring"].contains(id) { _editor_values["palette_state"] = pal.dismiss(_editor_get("palette_state")) }
   0
}

fn _buffer_switch_rows() list {
   documents.picker_rows(documents.snapshot(_editor_get("st").get("buffers",[])),int(_editor_get("st").get("active",0)))
}

fn _switch_buffer_open() int {
   _editor_get("palette_state")["cfg"] = _editor_get("command_cfg")
   _editor_values["palette_state"] = pal.open_items(_editor_get("palette_state"), _buffer_switch_rows(), "buffers")
   _editor_values["context_state"] = prompt.context_close(_editor_get("context_state"))
   _editor_values["find_state"] = find.dismiss(_editor_get("find_state"))
   _request_full_redraw(3)
   _status("switch to buffer")
   0
}

@inline
fn _ascii_fold(int byte_value) int {
   byte_value >= 65 && byte_value <= 90 ? byte_value + 32 : byte_value
}

fn _find_buffers_next(str line, str needle, int start) int {
   def last = line.len - needle.len
   mut i = start
   while i <= last {
      mut j = 0
      while j < needle.len && _ascii_fold(load8(line, i + j)) == load8(needle, j) { j += 1 }
      if j == needle.len { return i }
      i += 1
   }
   -1
}

fn _find_buffers_column(str line, int byte_at) int {
   "Maps a UTF-8 byte offset from the literal search to the editor's codepoint column."
   mut int col = 0
   mut int i = 0
   def int end = int(min(max(byte_at, 0), line.len))
   while i < end {
      def int b = load8(line, i) & 255
      if b < 128 || b >= 192 { col += 1 }
      i += 1
   }
   col
}

fn _find_buffers_refresh() int {
   def ps = _editor_get("palette_state")
   def q = to_str(str.lower(pal.query(ps)))
   mut rows = []
   def limit = 1000
   if q.len > 0 {
      def bs = _editor_get("st").get("buffers", [])
      mut bi = 0
      while bi < bs.len && rows.len < limit {
         def b = bs.get(bi, {})
         def name = to_str(b.get("name", "buffer"))
         def path = _buffer_source_path(b)
         def lines = b.get("lines", [])
         mut li = 0
         while li < lines.len && rows.len < limit {
            def line = to_str(lines.get(li, ""))
            if line.len >= q.len {
               mut at = _find_buffers_next(line, q, 0)
               while at >= 0 && rows.len < limit {
                  def end = at + q.len
                  def loc = to_str(li + 1) + ":" + to_str(_find_buffers_column(line, at) + 1)
                  mut int first = int(max(0, at - 12))
                  while first < at && (load8(line, first) & 192) == 128 { first += 1 }
                  mut int stop = int(min(line.len, first + 76))
                  while stop < line.len && (load8(line, stop) & 192) == 128 { stop -= 1 }
                  def preview = str.strip(str.str_slice(line, _find_buffers_column(line, first), _find_buffers_column(line, stop))) + (stop < line.len ? "…" : "")
                  ;; Palette rows are heterogeneous `any` lists; box the numeric
                  ;; coordinates explicitly so the selected result retains its
                  ;; buffer and byte offsets when the row is read back.
                  rows = rows.append([name + ":" + loc + "  " + preview, "", "", path.len > 0 ? path : name, "search", __box_i64(bi), __box_i64(li), __box_i64(at), __box_i64(end)])
                  at = _find_buffers_next(line, q, end)
               }
            }
            li += 1
         }
         bi += 1
      }
   }
   _editor_values["palette_state"] = pal.replace_results(ps, rows)
   0
}

fn _find_buffers_open() int {
   _editor_values["palette_state"] = pal.open_items(_editor_get("palette_state"), [], "find-buffers")
   _editor_values["context_state"] = prompt.context_close(_editor_get("context_state"))
   _editor_values["find_state"] = find.dismiss(_editor_get("find_state"))
   _completion_close()
   _request_full_redraw(3)
   _status("find in open buffers")
   0
}

fn _find_buffers_choose(list row) int {
   def st = _editor_get("st")
   def bi = int(row.get(5, -1))
   def li = int(row.get(6, -1))
   def first, last = int(row.get(7, 0)), int(row.get(8, 0))
   def buffers = st.get("buffers", [])
   if bi < 0 || bi >= buffers.len { return _find_buffers_refresh() }
   def lines = buffers.get(bi, {}).get("lines", [])
   if li < 0 || li >= lines.len { return _find_buffers_refresh() }
   def line = to_str(lines.get(li, ""))
   def ps = _editor_get("palette_state")
   def first_col = _find_buffers_column(line, first)
   def last_col = _find_buffers_column(line, last)
   if last > line.len || to_str(str.lower(str.str_slice(line, first_col, last_col))) != to_str(str.lower(pal.query(ps))) { return _find_buffers_refresh() }
   _editor_values["palette_state"] = pal.dismiss(ps)
   if bi == int(st.get("active", 0)) { _nav_push_current() }
   _select_top_tab(bi)
   _clear_selections()
   mut dict active = _editor_get("st")
   active["cursor_line"] = li
   active["cursor_col"] = last_col
   active["sel_a_line"] = li
   active["sel_a_col"] = first_col
   active["sel_b_line"] = li
   active["sel_b_col"] = last_col
   active["sel_active"] = true
   _editor_values["st"] = active
   _follow_cursor()
   _nav_record_current()
   _status(to_str(row.get(3, "")) + ":" + to_str(li + 1) + ":" + to_str(first + 1))
   0
}

fn _palette_choose() int {
   def ps = _editor_get("palette_state")
   def mode = pal.items_mode(ps)
   def row = pal.selected(ps)
   if row.len <= 0 { _status(mode == "find-buffers" ? "no matches in open buffers" : mode == "files" ? "no matching files" : "no command") return 0 }
   if mode == "find-buffers" { return _find_buffers_choose(row) }
   def id = to_str(row.get(1, ""))
   if mode=="bindings" {
      _status(to_str(row.get(2,""))+" — "+to_str(row.get(3,"")))
      return 0
   }
   if mode=="kill-ring" && str.startswith(id,"kill:") {
      if ed.current_buffer(_editor_get("st")).get("readonly",false) { _status("Read-only preview") return 0 }
      def text=kills.entry(_editor_values.get("kill_ring",[]),int(str.atoi(str.str_slice(id,5,id.len))))
      _editor_values["palette_state"]=pal.dismiss(ps)
      if text!="" { _edit_insert(text) _status("Yanked from kill ring") }
      return 0
   }
   if mode == "goto-line" && str.startswith(id, "line:") {
      _nav_push_current()
      _editor_get("st")["cursor_line"] = max(0, int(str.atof(str.str_slice(id, 5, id.len))) - 1)
      _editor_get("st")["cursor_col"] = 0
      _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
      _editor_values["palette_state"] = pal.dismiss(ps)
      _follow_cursor()
      _nav_record_current()
      _status("line " + to_str(int(_editor_get("st").get("cursor_line", 0)) + 1))
      return 0
   }
   if mode == "files" && str.startswith(id, "file:") {
      def idx = int(str.atof(str.str_slice(id, 5, id.len)))
      def files = _editor_get("quick_file_index")
      if idx >= 0 && idx < files.len {
         def path = to_str(files.get(idx).get(1, ""))
         _editor_values["palette_state"] = pal.dismiss(ps)
         _open_file(path)
         _set_focus("editor", false)
      }
      return 0
   }
   if mode == "buffers" && str.startswith(id, "buffer:") {
      _editor_values["palette_state"] = pal.dismiss(_editor_get("palette_state"))
      _select_top_tab(int(str.atof(str.str_slice(id, 7, id.len))))
      _status("buffer " + to_str(ed.current_buffer(_editor_get("st")).get("name", "")))
      return 0
   }
   _run_command(id)
}

fn _handle_palette_key(any data) int {
   def ps = _editor_get("palette_state")
   def searching = pal.items_mode(ps) == "find-buffers"
   def files_mode = pal.items_mode(ps) == "files"
   def line_mode = pal.items_mode(ps) == "goto-line"
   def previous = searching || files_mode || line_mode ? pal.query(ps) : ""
   def next = pal.handle_key(ps, data)
   _editor_values["palette_state"] = next
   if searching && pal.query(next) != previous { _find_buffers_refresh() }
   if files_mode && pal.query(next) != previous { _quick_file_refresh() }
   if line_mode && pal.query(next) != previous { _goto_line_refresh() }
   if pal.wants_choose(next) { _palette_choose() }
   0
}

fn _handle_palette_char(any data) int {
   def ps = _editor_get("palette_state")
   def searching = pal.items_mode(ps) == "find-buffers"
   def files_mode = pal.items_mode(ps) == "files"
   def line_mode = pal.items_mode(ps) == "goto-line"
   def previous = searching || files_mode || line_mode ? pal.query(ps) : ""
   def next = pal.handle_char(ps, data)
   _editor_values["palette_state"] = next
   if searching && pal.query(next) != previous { _find_buffers_refresh() }
   if files_mode && pal.query(next) != previous { _quick_file_refresh() }
   if line_mode && pal.query(next) != previous { _goto_line_refresh() }
   0
}

fn _find_editing() bool {
   if !_gui_overlay_live || !gui.editing_text() { return false }
   def id=gui.focused_id()
   id=="ed_find::query" || id=="ed_find::replacement"
}

fn _handle_find_key(any data) int {
   if _ctrl(data) && window.event_key_is(data,key.KEY_F) {
      _editor_get("find_state")["field"]="find"
      _editor_values["find_focus"]=true
      return 0
   }
   if _ctrl(data) && window.event_key_is(data, key.KEY_G) { _find_close() return 0 }
   if _ctrl(data) && window.event_key_is(data, key.KEY_R) { _find_toggle("regex") return 0 }
   if _ctrl(data) && window.event_key_is(data, key.KEY_C) { _find_toggle("case") return 0 }
   if _ctrl(data) && window.event_key_is(data, key.KEY_W) { _find_toggle("word") return 0 }
   if _ctrl(data) && window.event_key_is(data, key.KEY_H) { _find_toggle("replace") return 0 }
   if window.event_key_is(data, key.KEY_UP) { _find_step(-1) return 0 }
   if window.event_key_is(data, key.KEY_DOWN) { _find_step(1) return 0 }
   if window.event_key_is(data, key.KEY_F3) { _find_step(_shift(data) ? -1 : 1) return 0 }
   def k=int(data.get("key",0))
   if _find_editing() && ([key.KEY_LEFT,key.KEY_RIGHT,key.KEY_HOME,key.KEY_END,key.KEY_DELETE,key.KEY_BACKSPACE].contains(k) || (_ctrl(data) && [key.KEY_V,key.KEY_X,key.KEY_A].contains(k))) {
      _=gui.feed_event(key.EVENT_KEY_PRESSED,data)
      return 0
   }
   def res = find.handle_key(_editor_get("find_state"), data)
   _editor_values["find_state"] = res.get("st", _editor_get("find_state"))
   def action = to_str(res.get("action", ""))
   if action=="field" { _editor_values["find_focus"]=true }
   elif action == "refresh" {
      _find_refresh_now()
      _status(_find_message())
   } elif action == "jump" {
      _find_jump_current(true)
   } elif action == "replace-current" {
      _find_replace_current()
   } elif action == "replace-all" {
      _find_replace_all()
   } elif action == "close" {
      _find_close()
   }
   0
}

fn _handle_find_char(any data) int {
   if _find_editing() {
      if (int(data.get("mods",data.get("mod",0)))&(key.MOD_CONTROL|key.MOD_SUPER|key.MOD_META))==0 { _=gui.feed_event(key.EVENT_KEY_CHAR,data) }
      return 0
   }
   def before = find.query(_editor_get("find_state"))
   def repl_before = find.replacement(_editor_get("find_state"))
   _editor_values["find_state"] = find.handle_char(_editor_get("find_state"), data)
   if find.query(_editor_get("find_state")) != before {
      _find_refresh_now()
      _status(_find_message())
   } elif find.replacement(_editor_get("find_state")) != repl_before {
      _status("replace")
   }
   0
}

fn _handle_rename_key(any data) int {
   def res = prompt.rename_handle_key(_editor_get("rename_state"), data)
   _editor_values["rename_state"] = res.get("st", _editor_get("rename_state"))
   if res.get("submit", false) { _finish_rename() }
   0
}

fn _handle_rename_char(any data) int {
   _editor_values["rename_state"] = prompt.rename_handle_char(_editor_get("rename_state"), data)
   0
}

fn _selection_anchor_if_needed() int {
   if _extra_cursor_count() > 0 {
      _multi_selection_anchor_if_needed()
      return 0
   }
   if !ed.selection_valid(_editor_get("st")) && !bool(_editor_get("st").get("sel_active", false)) {
      _editor_values["st"] = ed.set_selection_anchor(_editor_get("st"))
      _editor_get("st")["multi_selects"] = []
      _editor_get("st")["drag_select"] = false
   }
   0
}

fn _cursor_word_char(str line, int col) bool {
   if col < 0 || col >= str.utf8_len(line) { return false }
   def cp = str.ord_at(line, col)
   if cp < 128 { return _word_byte(cp) }
   ;; Treat non-ASCII letters/marks as word constituents. Handle common
   ;; Unicode separators distinctly without indexing in the middle of UTF-8.
   cp != 0xa0 && cp != 0x1680 && (cp < 0x2000 || cp > 0x200b) &&
   cp != 0x2028 && cp != 0x2029 && cp != 0x202f && cp != 0x205f && cp != 0x3000
}

fn _word_target(list lines, int initial_row, int initial_col, bool backwards) list {
   if lines.len == 0 { return [0, 0] }
   mut int row = int(min(max(0, initial_row), lines.len - 1))
   mut int col = int(min(max(0, initial_col), str.utf8_len(to_str(lines.get(row, "")))))
   if backwards {
      while true {
         def line = to_str(lines.get(row, ""))
         while col > 0 && !_cursor_word_char(line, col - 1) { col -= 1 }
         if col > 0 {
            while col > 0 && _cursor_word_char(line, col - 1) { col -= 1 }
            return [row, col]
         }
         if row == 0 { return [0, 0] }
         row -= 1
         col = str.utf8_len(to_str(lines.get(row, "")))
      }
   }
   while true {
      def line = to_str(lines.get(row, ""))
      def int n = str.utf8_len(line)
      while col < n && !_cursor_word_char(line, col) { col += 1 }
      if col < n {
         while col < n && _cursor_word_char(line, col) { col += 1 }
         return [row, col]
      }
      if row + 1 >= lines.len { return [row, n] }
      row += 1
      col = 0
   }
   [row, col]
}

fn _move_cursor_ext(str dir, bool jump, bool extend=false) int {
   _follow_cursor()
   if extend { _selection_anchor_if_needed() }
   def old_row = int(_editor_get("st").get("cursor_line", 0))
   def old_col = int(_editor_get("st").get("cursor_col", 0))
   def lines = ed.current_lines(_editor_get("st"))
   mut row = int(_editor_get("st").get("cursor_line", 0))
   mut col = int(_editor_get("st").get("cursor_col", 0))
   if jump && (dir == "left" || dir == "right") {
      def target = _word_target(lines, row, col, dir == "left")
      _editor_get("st")["cursor_line"] = int(target.get(0, row))
      _editor_get("st")["cursor_col"] = int(target.get(1, col))
   } elif dir == "left" {
      mut steps = 1
      while steps > 0 {
         if col > 0 { col = ed.char_prev(to_str(lines.get(row, "")), col) }
         elif row > 0 {
            row -= 1
            col = str.utf8_len(to_str(lines.get(row, "")))
         }
         steps -= 1
      }
      _editor_get("st")["cursor_line"] = row
      _editor_get("st")["cursor_col"] = col
   } elif dir == "right" {
      mut steps2 = 1
      while steps2 > 0 {
         def line = to_str(lines.get(row, ""))
         if col < str.utf8_len(line) { col = ed.char_next(line, col) }
         elif row + 1 < lines.len {
            row += 1
            col = 0
         }
         steps2 -= 1
      }
      _editor_get("st")["cursor_line"] = row
      _editor_get("st")["cursor_col"] = col
   } elif dir == "up" {
      _editor_get("st")["cursor_line"] = row - (jump ? 8 : 1)
   } elif dir == "down" {
      _editor_get("st")["cursor_line"] = row + (jump ? 8 : 1)
   }
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _move_extra_cursors_by(int(_editor_get("st").get("cursor_line", 0)) - old_row, int(_editor_get("st").get("cursor_col", 0)) - old_col)
   if extend {
      _finish_selection_move(true)
   } else {
      _finish_selection_move(false)
   }
   0
}

fn _move_cursor(str dir, bool jump) int {
   _move_cursor_ext(dir, jump, false)
}

fn _finish_selection_move(bool extend) int {
   if extend {
      if _editor_get("st").get("multi_selects", []).len > 0 { _multi_selection_update() }
      else { _editor_values["st"] = ed.update_selection(_editor_get("st")) }
      _editor_get("st")["drag_select"] = false
   } elif bool(_editor_get("st").get("mark_active", false)) {
      ;; Emacs transient mark: motion extends the region from the mark.
      _sync_mark_region()
   } else {
      _clear_selections()
   }
   0
}

fn _page_cursor(int dir, bool extend=false) int {
   _follow_cursor()
   if extend { _selection_anchor_if_needed() }
   def old_row = int(_editor_get("st").get("cursor_line", 0))
   def old_col = int(_editor_get("st").get("cursor_col", 0))
   _editor_get("st")["cursor_line"] = int(_editor_get("st").get("cursor_line", 0)) + dir * 12
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _move_extra_cursors_by(int(_editor_get("st").get("cursor_line", 0)) - old_row, int(_editor_get("st").get("cursor_col", 0)) - old_col)
   _finish_selection_move(extend)
}

fn _line_edge(str edge, bool extend=false) int {
   _follow_cursor()
   if extend { _selection_anchor_if_needed() }
   def old_row = int(_editor_get("st").get("cursor_line", 0))
   def old_col = int(_editor_get("st").get("cursor_col", 0))
   if edge == "start" {
      _editor_get("st")["cursor_col"] = 0
   } else {
      _editor_get("st")["cursor_col"] = to_str(ed.current_lines(_editor_get("st")).get(int(_editor_get("st").get("cursor_line", 0)), "")).len
   }
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _move_extra_cursors_by(int(_editor_get("st").get("cursor_line", 0)) - old_row, int(_editor_get("st").get("cursor_col", 0)) - old_col)
   _finish_selection_move(extend)
}

fn _buffer_edge(str edge, bool extend=false) int {
   _follow_cursor()
   if extend { _selection_anchor_if_needed() }
   def old_row = int(_editor_get("st").get("cursor_line", 0))
   def old_col = int(_editor_get("st").get("cursor_col", 0))
   def lines = ed.current_lines(_editor_get("st"))
   if edge == "start" {
      _editor_get("st")["cursor_line"] = 0
      _editor_get("st")["cursor_col"] = 0
   } else {
      def last = max(0, lines.len - 1)
      _editor_get("st")["cursor_line"] = last
      _editor_get("st")["cursor_col"] = to_str(lines.get(last, "")).len
   }
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _move_extra_cursors_by(int(_editor_get("st").get("cursor_line", 0)) - old_row, int(_editor_get("st").get("cursor_col", 0)) - old_col)
   _finish_selection_move(extend)
}

fn _handle_command(str ch, any context) bool {
   if ch.len <= 0 {
      _status(chord.describe(_editor_get("chord_state")) + "-")
      return true
   }
   if ch == "cancel" { _editor_values["chord_state"] = chord.clear(_editor_get("chord_state")) _run_command("cancel") return true }
   def id = cmd.id_for_chord(ch, context)
   if id.len <= 0 { return false }
   _run_command(id)
   true
}

fn _open_chord_prefix(str prefix) int {
   _editor_get("chord_state")["prefix"] = prefix
   _editor_get("chord_state")["timer"] = chord.PREFIX_TIMEOUT
   _editor_values["which_key_prefix"] = ""
   _editor_values["which_key_rows_cache"] = borrow([])
   _editor_values["which_key_scroll"] = 0
   _editor_values["which_key_scroll_accum"] = 0.0
   _editor_values["ui_state"] = interact.key_seen(_editor_get("ui_state"), prefix)
   _request_full_redraw(2)
   _status(prefix + "-")
   0
}

fn _is_ctrl_space_event(any data) bool {
   ;; Ctrl+Shift+Space is the region mark. Never swallow it as the leader.
   if !_ctrl(data) || _shift(data) || _alt(data) { return false }
   if window.event_key_is(data, key.KEY_SPACE) { return true }
   def k = int(data.get("key", key.KEY_NULL))
   if k == key.KEY_SPACE { return true }
   def sc = int(data.get("scancode", data.get("scan", -1)))
   if sc == 65 { return true }
   def cp = int(data.get("char", -1))
   cp == 0 || cp == 32
}

fn _handle_ctrl_space(any data) bool {
   if !_is_ctrl_space_event(data) { return false }
   if chord.pending(_editor_get("chord_state")) && chord.describe(_editor_get("chord_state")) == "C-SPC" {
      _editor_values["chord_state"] = chord.clear(_editor_get("chord_state"))
      _run_command("palette")
   } else {
      _open_chord_prefix("C-SPC")
   }
   _suppress_char_from_key(data)
   true
}

fn _direct_key_fallback(any data) bool {
   if _ctrl(data) && _alt(data) && _shift(data) {
      mut dr = 0
      mut dc = 0
      if window.event_key_is(data, key.KEY_UP) { dr = -1 }
      elif window.event_key_is(data, key.KEY_DOWN) { dr = 1 }
      elif window.event_key_is(data, key.KEY_LEFT) { dc = -1 }
      elif window.event_key_is(data, key.KEY_RIGHT) { dc = 1 }
      if dr != 0 || dc != 0 {
         if !_editor_get("st").get("column_keyboard", false) {
            _editor_get("st")["column_anchor_row"] = int(_editor_get("st").get("cursor_line", 0))
            _editor_get("st")["column_anchor_col"] = int(_editor_get("st").get("cursor_col", 0))
            _editor_get("st")["column_keyboard"] = true
         }
         def lines = ed.current_lines(_editor_get("st"))
         def row = min(max(0, int(_editor_get("st").get("cursor_line", 0)) + dr), max(0, lines.len - 1))
         def col = min(max(0, int(_editor_get("st").get("cursor_col", 0)) + dc), str.utf8_len(to_str(lines.get(row, ""))))
         _column_update(int(_editor_get("st").get("column_anchor_row", 0)), int(_editor_get("st").get("column_anchor_col", 0)), row, col)
         return true
      }
   }
   if _alt(data) && _shift(data) && window.event_key_is(data, key.KEY_UP) { _run_command("cursor-add-above") return true }
   if _alt(data) && _shift(data) && window.event_key_is(data, key.KEY_DOWN) { _run_command("cursor-add-below") return true }
   ;; Text actions, navigation and common Ctrl shortcuts are handled by the
   ;; command registry above, not a second implicit keymap here. This keeps
   ;; custom rebinding/unbinding and command help aligned with actual input.
   if !_ctrl(data) && !_alt(data) && window.event_key_is(data, key.KEY_TAB) {
      if _shift(data) { _indent_lines(true) }
      elif _selection_any_valid() { _indent_lines(false) }
      else { _edit_insert("   ") }
      return true
   }
   if _ctrl(data) && (window.event_key_is(data, key.KEY_EQUAL) || window.event_key_is(data, key.KEY_KP_EQUAL) || window.event_key_is(data, key.KEY_KP_ADD)) {
      _run_command("zoom-in")
      return true
   }
   if _ctrl(data) && (window.event_key_is(data, key.KEY_MINUS) || window.event_key_is(data, key.KEY_KP_SUBTRACT)) {
      _run_command("zoom-out")
      return true
   }
   if _ctrl(data) && (window.event_key_is(data, key.KEY_0) || window.event_key_is(data, key.KEY_KP_0)) {
      _run_command("zoom-reset")
      return true
   }
   if window.event_key_is(data, key.KEY_LEFT) { _move_cursor_ext("left", _ctrl(data), _shift(data)) return true }
   if window.event_key_is(data, key.KEY_RIGHT) { _move_cursor_ext("right", _ctrl(data), _shift(data)) return true }
   if window.event_key_is(data, key.KEY_UP) { _move_cursor_ext("up", _ctrl(data), _shift(data)) return true }
   if window.event_key_is(data, key.KEY_DOWN) { _move_cursor_ext("down", _ctrl(data), _shift(data)) return true }
   if window.event_key_is(data, key.KEY_PAGE_UP) { _page_cursor(-1, _shift(data)) return true }
   if window.event_key_is(data, key.KEY_PAGE_DOWN) { _page_cursor(1, _shift(data)) return true }
   if window.event_key_is(data, key.KEY_HOME) { _line_edge("start", _shift(data)) return true }
   if window.event_key_is(data, key.KEY_END) { _line_edge("end", _shift(data)) return true }
   if window.event_key_is(data, key.KEY_BACKSPACE) { _run_command("backspace") return true }
   if window.event_key_is(data, key.KEY_DELETE) { _run_command("delete-char") return true }
   if window.event_key_is(data, key.KEY_ENTER) { _run_command("newline") return true }
   false
}

fn _quit_dirty() int {
   inspector.dirty_count(_editor_get("st").get("buffers",[]))+(studio.dirty(_editor_get("studio")) ? 1 : 0)
}

fn _quit_open() int {
   _inspector_close()
   _editor_values["palette_state"]=pal.dismiss(_editor_get("palette_state"))
   _editor_values["context_state"]=prompt.context_close(_editor_get("context_state"))
   _editor_values["find_state"]=find.dismiss(_editor_get("find_state"))
   _editor_values["color_state"]=colorpicker.dismiss(_editor_get("color_state"))
   _editor_values["rename_state"]=prompt.rename_close(_editor_get("rename_state"))
   _editor_values["chord_state"]=chord.empty_state()
   _completion_close()
   _lsp_popup_close()
   _clear_pending_destructive_prompts()
   _editor_get("st")["quit_prompt"]=true
   _editor_values["last_escape_ns"]=ticks()
   _editor_values["quit_choice"]=0
   _editor_values["quit_pressed"]=-1
   _editor_values["quit_notice"]=""
   _request_full_redraw(2)
   0
}

fn _quit_cancel() int {
   _clear_pending_destructive_prompts()
   _editor_values["quit_pressed"]=-1
   _request_full_redraw(2)
   _status("Continue editing")
   0
}

fn _quit_commit() int {
   _editor_values["quit_approved"]=true
   window.set_should_close(_editor_get("win"),true)
   0
}

fn _quit_action(int choice) int {
   if choice<=0 { return _quit_cancel() }
   if _quit_dirty()==0 { return _quit_commit() }
   if choice==1 {
      _save_all()
      if _quit_dirty()==0 { return _quit_commit() }
      _editor_values["quit_notice"]="Unsaved buffers remain. Cancel to save them individually."
      _editor_values["quit_choice"]=0
      _request_full_redraw(2)
      return 0
   }
   if choice==2 { return _quit_commit() }
   0
}

fn _quit_key(any data) bool {
   if !bool(_editor_get("st").get("quit_prompt",false)) { return false }
   if int(data.get("action",1))==ACTION_REPEAT { return true }
   def n=_quit_dirty()>0 ? 3 : 2
   def i=int(_editor_get("quit_choice"))
   if _is_escape_key(data) {
      if n==2 { _quit_commit() } else { _quit_cancel() }
   } elif window.event_key_is(data,key.KEY_TAB) || window.event_key_is(data,key.KEY_LEFT) || window.event_key_is(data,key.KEY_RIGHT) {
      def step=window.event_key_is(data,key.KEY_LEFT) || (_shift(data) && window.event_key_is(data,key.KEY_TAB)) ? -1 : 1
      _editor_values["quit_choice"]=(i+n+step)%n
      _request_full_redraw(2)
   } elif window.event_key_is(data,key.KEY_ENTER) || window.event_key_is(data,key.KEY_KP_ENTER) {
      _quit_action(i)
   } elif window.event_key_is(data,key.KEY_UP) || window.event_key_is(data,key.KEY_DOWN) || (_ctrl(data) && window.event_key_is(data,key.KEY_G)) {
      _quit_cancel()
   }
   true
}

fn _quit_pointer(dict lay,int typ,any data) {
   if !is_dict(data) || int(data.get("button",-1))!=0 { return }
   def dirty=_quit_dirty()>0
   def rows=inspector.quit_buttons(inspector.quit_rect(_layout_sw(lay),_layout_sh(lay),dirty),dirty)
   mut int hit=-1
   for i in range(rows.len) {
      if inspector.hit(rows[i],float(data.get("x",-1.0)),float(data.get("y",-1.0))) { hit=i }
   }
   if typ==window.EVENT_MOUSE_BUTTON_PRESSED {
      _editor_values["quit_pressed"]=hit
      if hit>=0 { _editor_values["quit_choice"]=hit }
   } elif typ==window.EVENT_MOUSE_BUTTON_RELEASED {
      def pressed=int(_editor_get("quit_pressed"))
      _editor_values["quit_pressed"]=-1
      if hit>=0 && hit==pressed { _quit_action(hit) }
   }
   _request_full_redraw(2)
}

fn _quit_native_guard() bool {
   if _sidebar_busy() {
      window.set_should_close(_editor_get("win"),false)
      _status("Finish or cancel the file operation before closing")
      return true
   }
   if bool(_editor_get("quit_approved")) || _quit_dirty()==0 { return false }
   window.set_should_close(_editor_get("win"),false)
   if _editor_get("workspace")!="code" {
      _editor_values["workspace_pending"]="code"
      if !_workspace_transition() { return true }
   }
   if bool(_editor_get("audio_visible")) { _audio_workspace_hide() }
   if !bool(_editor_get("st").get("quit_prompt",false)) { _quit_open() }
   true
}

fn _editor_should_close() bool {
   if !gfx.window_should_close(_editor_get("win")) { return false }
   ;; Internal probes and explicit bounded capture/timeout modes own their
   ;; exit policy. Ordinary window close requests must protect dirty buffers.
   if bool(_editor_get("quit_approved")) || int(_editor_get("begin_fail_count"))>=BEGIN_FAIL_LIMIT { return true }
   for name in probe_flags.keys() { if bool(probe_flags.get(name,false)) { return true } }
   if timeout_limit>0 || ui_dump.env_truthy_cached("NYTRIX_AUTO_DUMP_EXIT") || ui_dump.env_truthy_cached("NYTRIX_UI_REPLAY") || FRAME_HASH { return true }
   !_quit_native_guard()
}

fn _handle_key(any data) int {
   if !_ctrl(data) || !_alt(data) || !_shift(data) { _editor_get("st")["column_keyboard"] = false }
   if int(_editor_get("suppress_char_cp")) > 0 { _editor_values["suppress_char_cp"] = 0 }
   if INPUT_TRACE {
      print("[editor:key] enter rename=" + to_str(prompt.rename_is_open(_editor_get("rename_state"))) + " palette=" + to_str(pal.is_open(_editor_get("palette_state"))))
   }
   if _handle_escape_key(data) { return 0 }
   if _quit_key(data) { return 0 }
   if prompt.rename_is_open(_editor_get("rename_state")) { _handle_rename_key(data) return 0 }
   if pal.is_open(_editor_get("palette_state")) { _handle_palette_key(data) return 0 }
   if find.is_open(_editor_get("find_state")) { _handle_find_key(data) return 0 }
   if _ctrl(data) && window.event_key_is(data, key.KEY_PERIOD) {
      def model = _editor_get("project_state")
      def show = !model.get("show_hidden",false)
      model["show_hidden"]=show
      _editor_values["project_state"]=project.refresh(model)
      _editor_get("st")["tree_scroll"]=0
      _status(show ? "Showing hidden files" : "Hiding hidden files")
      return 0
   }
   if _handle_ctrl_space(data) { return 0 }
   if _completion_handle_key(data) { return 0 }
   def key_chord = chord.event_chord(data)
   def nav_key=int(data.get("key",-1))
   if nav_key>=key.KEY_RIGHT && nav_key<=key.KEY_END && !_editor_get("st").get("drag_select",false) && _markdown_buffer() {
      _editor_values["md_pointer"]=false
      _editor_values["md_keyboard"]=_view_mode()=="preview"
      _editor_values["md_anchor"]=-1
   }
   if INPUT_TRACE {
      print("[editor:key] chord=" + key_chord + " key=" + to_str(int(data.get("key", -1))) + " mods=" + to_str(int(data.get("mods", data.get("mod", 0)))))
   }
   def had_prefix = chord.pending(_editor_get("chord_state"))
   def context = _keymap_context()
   if SHOW_LAST_KEY || had_prefix { _editor_values["ui_state"] = interact.key_seen(_editor_get("ui_state"), key_chord) }
   def res = chord.command_chord(_editor_get("chord_state"), data, context)
   _editor_values["chord_state"] = res.get(0)
   def resolved = to_str(res.get(1, ""))
   ;; C-h k: the next complete chord is described instead of run.
   if resolved.len > 0 && resolved != "cancel" && bool(_editor_values.get("describe_key", false)) {
      _editor_values["describe_key"] = false
      _status(cmd.describe_chord(resolved, context))
      _suppress_char_from_key(data)
      return 0
   }
   if INPUT_TRACE { print("[editor:key] resolved=" + resolved + " prefix=" + chord.describe(_editor_get("chord_state"))) }
   if _handle_command(resolved, context) {
      _suppress_char_from_key(data)
      return 0
   }
   if had_prefix {
      _suppress_char_from_key(data)
      return 0
   }
   if INPUT_TRACE { print("[editor:key] fallback") }
   def fallback_handled = _direct_key_fallback(data)
   if fallback_handled && _editor_get("st").get("quit_prompt", false) { _clear_pending_destructive_prompts() }
   0
}

fn _handle_char(any data) int {
   if int(data.get("char",0))==27 {
      ;; Some input methods also send ESC as a character. It may close a
      ;; palette, but must never become a second quit-confirmation gesture.
      if pal.is_open(_editor_get("palette_state")) { _close_editor_palette() }
      return 0
   }
   if bool(_editor_get("st").get("quit_prompt",false)) { return 0 }
   if _consume_suppressed_char(data) { return 0 }
   if prompt.rename_is_open(_editor_get("rename_state")) { _handle_rename_char(data) return 0 }
   if pal.is_open(_editor_get("palette_state")) { _handle_palette_char(data) return 0 }
   if find.is_open(_editor_get("find_state")) { _handle_find_char(data) return 0 }
   if _ctrl(data) { return 0 }
   def cp = int(data.get("char", 0))
   if cp >= 32 && cp != 127 {
      _editor_get("st")["quit_prompt"] = false
      _editor_values["last_escape_ns"] = 0
      ;; Typing deactivates an Emacs region rather than replacing it.
      _deactivate_mark()
   }
   if cp == 40 { _insert_pair("(", ")") _lsp_auto("signature") return 0 }
   if cp == 91 { _insert_pair("[", "]") return 0 }
   if cp == 123 { _insert_pair("{", "}") return 0 }
   if cp == 34 { _insert_pair("\"", "\"") return 0 }
   if cp == 39 { _insert_pair("'", "'") return 0 }
   if cp >= 32 && cp != 127 {
      _edit_insert(chr(cp))
      if bool(_editor_get("lsp_state").get("popups", true)) && _word_byte(cp) && _word_prefix_before_cursor().len >= 2 {
         _completion_open(false)
         _lsp_auto("completion")
      } elif cp == 46 {
         _completion_close()
         _lsp_auto("completion")
      } else { _completion_close() }
      if cp == 44 { _lsp_auto("signature") }
      elif cp == 41 { _lsp_popup_close() }
   }
   0
}

fn _handle_mouse_nav_button(any data) bool {
   if !is_dict(data) { return false }
   def button = int(data.get("button", -1))
   if button == MOUSE_BACK { _run_command("go-back") return true }
   if button == MOUSE_FORWARD { _run_command("go-forward") return true }
   false
}

fn _is_escape_key(any data) bool {
   window.event_key_is(data, key.KEY_ESCAPE) || window.event_key_is(data, key.KEY_ESC)
}

fn _close_editor_palette() int {
   _editor_values["palette_state"]=pal.dismiss(_editor_get("palette_state"))
   gui.show_window("ed_palette",false)
   gui.clear_focus(true)
   _clear_pending_destructive_prompts()
   _request_full_redraw(3)
   _status("Command palette closed")
   0
}

fn _handle_escape_key(any data) bool {
   if !_is_escape_key(data) { return false }
   if int(data.get("action",1))==ACTION_REPEAT { return true }
   ;; Palette cancellation owns Escape, even with an inspector underneath.
   if pal.is_open(_editor_get("palette_state")) { _close_editor_palette() return true }
   if _quit_key(data) { return true }
   if bool(_editor_get("perf_visible")) && bool(_editor_get("inspector_focus")) && !_gui_overlay_open() { _inspector_close() return true }
   mut cleared = false
   if _editor_values.get("md_edit",false) { _editor_values["md_edit"]=false cleared=true }
   if _editor_values.get("describe_key",false) { _editor_values["describe_key"]=false cleared=true }
   if prompt.rename_is_open(_editor_get("rename_state")) { _editor_values["rename_state"] = prompt.rename_close(_editor_get("rename_state")) cleared = true }
   if find.is_open(_editor_get("find_state")) { _editor_values["find_state"] = find.dismiss(_editor_get("find_state")) cleared = true }
   if colorpicker.is_open(_editor_get("color_state")) {
      _editor_values["color_state"] = colorpicker.dismiss(_editor_get("color_state"))
      gui.clear_focus(true)
      cleared = true
   }
   if prompt.context_is_open(_editor_get("context_state")) { _editor_values["context_state"] = prompt.context_close(_editor_get("context_state")) cleared = true }
   if bool(_editor_get("completion_state").get("open", false)) { _completion_close() cleared = true }
   if bool(_editor_get("peek_state").get("open", false)) { _editor_get("peek_state")["open"] = false cleared = true }
   if chord.pending(_editor_get("chord_state")) { _editor_values["chord_state"] = chord.empty_state() cleared = true }
   if _extra_cursor_count() > 0 { _clear_extra_cursors(false) cleared = true }
   if _editor_get("st").get("drag_column", false) || _editor_get("st").get("column_keyboard", false) {
      _editor_get("st")["drag_column"] = false
      _editor_get("st")["column_keyboard"] = false
      cleared = true
   }
   if _selection_any_valid() || bool(_editor_get("st").get("sel_active", false)) { _clear_selections() cleared = true }
   if _editor_get("project_selection").len > 0 { _project_selection_replace([]) _editor_values["project_selection_anchor"] = "" cleared = true }
   _editor_get("st")["drag_select"] = false
   _editor_get("st")["drag_divider"] = false
   _editor_get("st")["drag_terminal"] = false
   if cleared {
      _clear_pending_destructive_prompts()
      _request_full_redraw(2)
      _status("cleared")
      return true
   }
   if bool(_editor_get("perf_visible")) { _inspector_close() return true }
   _quit_open()
   true
}

fn _handle_mouse_press(dict lay, any data) int {
   def p = window.mouse_pos(_editor_get("win"))
   def mx = float(data.get("x", p.get(0, 0.0)))
   def my = float(data.get("y", p.get(1, 0.0)))
   def button = int(data.get("button", 0))
   ;; The palette is modal: a click inside it belongs to its toolkit rows,
   ;; a click outside dismisses it. A click inside the context menu or the
   ;; find bar belongs to the toolkit too.
   if pal.is_open(_editor_get("palette_state")) {
      if !_palette_contains(lay, mx, my) { _editor_values["palette_state"] = pal.dismiss(_editor_get("palette_state")) }
      return 0
   }
   if chord.pending(_editor_get("chord_state")) {
      if button==0 && _which_key_contains(_layout_sw(lay),_layout_sh(lay),mx,my) {
         _which_key_click(_layout_sw(lay),_layout_sh(lay),mx,my)
         return 0
      }
      _editor_values["chord_state"]=chord.clear(_editor_get("chord_state"))
   }
   if _context_contains(lay, mx, my) { return 0 }
   if button==0 && bool(_editor_get("st").get("show_status",true)) && my>=float(lay.get("status_y",0.0)) && my<_layout_sh(lay) {
      def hit=_modeline_hit(lay,mx,my)
      if hit.len>0 { _modeline_action(to_str(hit[0])) }
      return 0
   }
   if button == 0 && _activate_inlay_hit(_inlay_hit_at(mx, my)) { return 0 }
   if _gui_overlay_live && gui.window_rect("ed_find").len >= 4 && find.is_open(_editor_get("find_state")) {
      def fr = gui.window_rect("ed_find")
      if widgets.hit(mx, my, float(fr.get(0, 0.0)), float(fr.get(1, 0.0)), float(fr.get(2, 0.0)), float(fr.get(3, 0.0))) { return 0 }
   }
   if _gui_overlay_live && colorpicker.is_open(_editor_get("color_state")) {
      def cr = gui.window_rect("ed_color")
      if cr.len >= 4 && widgets.hit(mx, my, float(cr.get(0, 0.0)), float(cr.get(1, 0.0)), float(cr.get(2, 0.0)), float(cr.get(3, 0.0))) { return 0 }
   }
   if button==0 && my>=0.0 && my<float(lay.get("top",0.0)) {
      for row in _top_toolbar(lay)["rows"] {
         if mx>=float(row[1]) && mx<float(row[2]) { return _toolbar_action(to_str(row[0])) }
      }
   }
   if button==0 && _markdown_hit(lay,mx,my) {
      if lay.get("live",false) { return _live_click(lay,mx,my) }
      if _preview_run_click(mx,my) { return 0 }
      return _preview_jump(lay,mx,my,true,_shift(data))
   }
   if button==0 { _editor_values["md_edit"]=false _editor_values["md_pointer"]=false }
   def tab_hit_top = _top_tab_hit(lay, mx, my)
   def top_action = to_str(tab_hit_top.get("action", ""))
   if top_action.len > 0 {
      def idx_top = int(tab_hit_top.get("idx", -1))
      if top_action == "close" { _close_top_tab(idx_top) }
      else { _select_top_tab(idx_top) }
      return 0
   }
   def top_h = float(lay.get("top", 0.0))
   if button == 0 && top_h > 1.0 && my >= 0.0 && my < top_h {
      if window.start_window_move(_editor_get("win")) { return 0 }
   }
   def term_hit = _term_tab_hit(lay, mx, my)
   def term_action = to_str(term_hit.get("action", ""))
   if term_action.len > 0 {
      if term_action == "new" { _editor_values["term_state"] = termpane.open_shell(_editor_get("term_state")) }
      elif term_action == "close" { _terminal_close_tab_animated(int(term_hit.get("idx", -1))) }
      elif term_action == "select" { _editor_values["term_state"] = termpane.select_tab(_editor_get("term_state"), int(term_hit.get("idx", 0))) }
      _request_full_redraw(3)
      _set_focus(_terminal_open() ? "terminal" : "editor", false)
      return 0
   }
   def pane = ed.pane_at(lay, mx, my)
   if pane == "editor" || pane == "project" || pane == "terminal" { _set_focus(pane, false) }
   _editor_get("st")["quit_prompt"] = false
   _editor_values["last_escape_ns"] = 0
   def rail_x = float(lay.get("rail_x", 0.0))
   def rail_y = float(lay.get("rail_y", 0.0))
   def rail_w = float(lay.get("rail_w", 0.0))
   def rail_h = float(lay.get("rail_h", 0.0))
   def tab_hit = (bool(_editor_get("st").get("show_hierarchy", true)) && rail_w > 1.0) ? _rail_tab_at(rail_x, rail_y, rail_w, mx, my) : ""
   if tab_hit.len > 0 {
      _select_rail_tab(tab_hit)
      return 0
   }
   _editor_values["context_state"] = prompt.context_close(_editor_get("context_state"))
   if (button == 0 || button == 1) && _dock_resize_hit(lay, mx, my) {
      if _dock_moving() {
         _editor_get("st")["term_h"]=float(lay.get("dock_h",DOCK_MIN_H))
         _dock_motion=chrome.panel_motion(_dock_transition,1.0,ticks(),true)
      }
      _editor_values["dock_drag_offset"]=my-float(lay.get("dock_y",my))
      _editor_get("st")["drag_terminal"] = true
      return 0
   }
   if button == 0 {
      def scroll_target = _scrollbar_target_at(lay, mx, my)
      if scroll_target.len > 0 {
         _editor_get("st")["drag_scrollbar"] = true
         _editor_get("st")["scrollbar_target"] = scroll_target
         _apply_scrollbar_target(scroll_target, my)
         return 0
      }
   }
   def section_hit = _rail_section_at(lay, mx, my)
   if section_hit.len > 0 && button == 0 {
      _editor_get("section_drag")["active"] = true
      _editor_get("section_drag")["section"] = section_hit
      _editor_get("section_drag")["x"] = mx
      _editor_get("section_drag")["y"] = my
      _set_focus("project", false)
      return 0
   }
   if button==0 && _rail_resize_hit(lay, mx, my) {
      if _rail_moving() {
         _editor_get("st")["rail_w"]=float(lay.get("rail_w",RAIL_MIN_W))
         _rail_motion=chrome.panel_motion(_rail_transition,1.0,ticks(),true)
      }
      _editor_values["rail_drag_offset"]=mx-float(lay.get("divider_x",mx))
      _editor_get("st")["drag_divider"] = true
      return 0
   }
   if pane == "editor" {
      if button == 0 && _fold_rect_click(mx, my) { return 0 }
      if button == 0 && _code_lens_click(mx, my) { return 0 }
      if button == 0 && _alt(data) && _shift(data) {
         def lines_alt = ed.current_lines(_editor_get("st"))
         if lines_alt.len > 0 {
            def row_alt = min(max(_code_row_at(lay, my, int(_editor_get("st").get("scroll", 0))), 0), lines_alt.len - 1)
            def line_alt = to_str(lines_alt.get(row_alt, ""))
            def col_alt = _visual_col_at(line_alt, row_alt, mx - _line_text_x(lay))
            _place_cursor(lay, mx, my)
            _column_begin(row_alt, col_alt)
         }
         _editor_get("st")["drag_select"] = false
         return 0
      }
      _click_editor(lay, mx, my)
      if button == 0 && bool(_editor_get("st").get("show_line_numbers", true)) && mx < _line_text_x(lay) - 8.0 {
         _debug_breakpoint()
         _editor_get("st")["drag_select"] = false
         return 0
      }
      if button == 1 {
         _open_context(mx, my, _editor_context_entry(), "editor")
         _editor_get("st")["drag_select"] = false
         return 0
      }
      _editor_get("st")["drag_select"] = button == 0
      if _shift(data) {
         _editor_values["st"] = ed.update_selection(_editor_get("st"))
      } else {
         _editor_values["st"] = ed.set_selection_anchor(_editor_get("st"))
      }
      return 0
   }
   if pane != "project" || rail_w <= 1.0 || !bool(_editor_get("st").get("show_hierarchy", true)) { return 0 }
   def tab = _rail_tab()
   def body_y = rail_y + _ui_px(RAIL_TABS_H)
   def body_h = rail_h - _ui_px(RAIL_TABS_H)
   if pane == "project" && tab == "git" {
      def rows_git = project.changes(_editor_get("project_state"))
      def visible_git = _code_tree_visible(body_h)
      def idx_git = _code_tree_at(rail_x, body_y, rail_w, body_h, mx, my, min(visible_git, rows_git.len - int(_editor_get("st").get("git_scroll", 0))))
      if idx_git >= 0 {
         def entry = rows_git.get(int(_editor_get("st").get("git_scroll", 0)) + idx_git, {})
         if button == 1 { _open_context(mx, my, entry, "git") }
         else { _open_git_diff(entry) }
         return 0
      }
   }
   if pane == "project" && tab == "timeline" {
      def rows_time = _timeline_rows()
      def visible_time = _code_tree_visible(body_h)
      def idx_time = _code_tree_at(rail_x, body_y, rail_w, body_h, mx, my, min(visible_time, rows_time.len - int(_editor_get("st").get("timeline_scroll", 0))))
      if idx_time >= 0 {
         def row = rows_time.get(int(_editor_get("st").get("timeline_scroll", 0)) + idx_time, [])
         if button == 1 {
            _open_context(mx, my, _timeline_context_entry(row), "timeline")
         } elif to_str(row.get(0, "")) == "command" { _run_command(to_str(row.get(2, ""))) }
         else {
            def path = to_str(row.get(2, ""))
            if path.len > 0 { _open_file(path) }
         }
         return 0
      }
   }
   def show_project = bool(_editor_get("st").get("show_project", true))
   def show_outline = bool(_editor_get("st").get("show_outline", true))
   def syms = _outline_symbols()
   def tree_h = (!show_project) ? 0.0 : (show_outline ? _rail_tree_height(body_h, 0, syms.len) : body_h)
   def outline_off = show_project ? tree_h + 1.0 : 0.0
   def outline_y = body_y + outline_off
   def outline_h = body_h - outline_off
   def outline_visible = _outline_visible(outline_h)
   def outline_scroll = _outline_clamp(int(_editor_get("st").get("outline_scroll", 0)), syms.len, outline_visible)
   _editor_get("st")["outline_scroll"] = outline_scroll
   def oi = (tab == "files" && show_outline) ? _code_outline_at(rail_x, outline_y, rail_w, outline_h, mx, my, min(outline_visible, syms.len - outline_scroll)) : -1
   if tab == "files" && show_outline && oi >= 0 {
      def sym = syms.get(outline_scroll + oi, {})
      if button == 1 {
         mut entry = sym
         entry["path"] = _current_path()
         entry["rel"] = _current_path()
         entry["dir"] = false
         _open_context(mx, my, entry, "outline")
         return 0
      }
      _editor_get("st")["cursor_line"] = int(sym.get("line", 0))
      _editor_get("st")["cursor_col"] = 0
      _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
      _follow_cursor()
      _status("symbol " + to_str(sym.get("name", "")))
      return 0
   }
   0
}

fn _handle_mouse_move(dict lay, any data) int {
   def p = window.mouse_pos(_editor_get("win"))
   def mx = float(data.get("x", p.get(0, 0.0)))
   def my = float(data.get("y", p.get(1, 0.0)))
   if _live_drag>=0 && lay.get("live",false) {
      if window.mouse_down(_editor_get("win"),0) { _live_adjust(lay,mx) } else { _live_drag=-1 }
      return 0
   }
   if _editor_get("st").get("drag_column", false) {
      _place_cursor(lay, mx, my)
      _column_update(int(_editor_get("st").get("column_anchor_row", 0)), int(_editor_get("st").get("column_anchor_col", 0)), int(_editor_get("st").get("cursor_line", 0)), int(_editor_get("st").get("cursor_col", 0)))
      return 0
   }
   if _editor_get("project_drag").get("armed", false) {
      def dx = mx - float(_editor_get("project_drag").get("x", mx))
      def dy = my - float(_editor_get("project_drag").get("y", my))
      if (dx * dx + dy * dy) > 36.0 {
         _editor_get("project_drag")["active"] = true
         if INPUT_TRACE {
            def drag_entry = _editor_get("project_drag").get("entry", dict(0))
            print("[editor:drag] project " + (is_dict(drag_entry) ? to_str(drag_entry.get("rel", "")) : ""))
         }
      }
   }
   if _editor_get("st").get("drag_select", false) {
      if _editor_values.get("md_pointer",false) { return _preview_drag(lay,mx,my) }
      _place_cursor(lay, mx, my)
      _editor_values["st"] = ed.update_selection(_editor_get("st"))
      return 0
   }
   if _editor_get("st").get("drag_terminal", false) {
      _editor_get("st")["term_h"] = _dock_height_from_mouse(lay,my-float(_editor_values.get("dock_drag_offset",0.0)))
      return 0
   }
   if _editor_get("st").get("drag_scrollbar", false) {
      _apply_scrollbar_target(_editor_get("st").get("scrollbar_target", dict(0)), my)
      return 0
   }
   if !_editor_get("st").get("drag_divider", false) { return 0 }
   _editor_get("st")["rail_w"] = _rail_width_from_mouse(lay,mx-float(_editor_values.get("rail_drag_offset",0.0)))
   0
}

fn _move_dst_path(dict src, dict dst) str {
   def base = to_str(dst.get("path", ""))
   if base.len <= 0 { return "" }
   def parent = dst.get("dir", false) ? base : ospath.dirname(base)
   ospath.join(parent, ospath.basename(to_str(src.get("path", ""))))
}

fn _retarget_open_buffers(str old_path, str new_path) int {
   if old_path.len <= 0 || new_path.len <= 0 { return 0 }
   def old_norm = session.file_identity(old_path)
   mut bs = _editor_get("st").get("buffers", [])
   mut i = 0
   while i < bs.len {
      mut b = bs.get(i, {})
      if session.file_identity(_buffer_source_path(b)) == old_norm {
         if b.get("path","")!="" { b["path"]=new_path }
         if b.contains("source_path") { b["source_path"]=new_path }
         b["kind"]=session.file_kind(new_path)
         if b.contains("workspace_path") && b.get("workspace_conflict","")=="" { _=workspace_files.accept_saved(b) }
         b["name"] = ospath.basename(new_path)
         bs[i] = b
      }
      i += 1
   }
   _editor_get("st")["buffers"] = bs
   0
}

fn _drop_open_buffer_path(str path) int {
   if path.len <= 0 { return 0 }
   def want = session.file_identity(path)
   def active = int(_editor_get("st").get("active", 0))
   def bs = _editor_get("st").get("buffers", [])
   mut out = []
   mut removed_before = 0
   mut removed = false
   mut i = 0
   while i < bs.len {
      def b = bs.get(i, {})
      def bp = session.file_identity(_buffer_source_path(b))
      if bp == want {
         removed = true
         if i < active { removed_before += 1 }
      } else {
         out = out.append(b)
      }
      i += 1
   }
   if !removed { return 0 }
   if out.len <= 0 { out = [ed.buffer("untitled.ny", "", "")] }
   _editor_get("st")["buffers"] = out
   _editor_get("st")["active"] = min(max(0, active - removed_before), out.len - 1)
   _editor_get("st")["cursor_line"] = 0
   _editor_get("st")["cursor_col"] = 0
   _editor_get("st")["scroll"] = 0
   _clear_selections()
   _buffer_changed(true)
   _nav_record_current()
   0
}

fn _project_entry_or_current(dict entry) dict {
   if is_dict(entry) && entry.len > 0 && to_str(entry.get("rel", "")).len > 0 { return entry }
   def cur = _current_path()
   if cur.len > 0 {
      def hit = session.project_entry_for_path(_editor_get("project_state"), cur)
      if is_dict(hit) && hit.len > 0 { return hit }
      mut dict current_entry = dict(4)
      current_entry["name"] = ospath.basename(cur)
      current_entry["path"] = cur
      current_entry["rel"] = str.str_replace(ospath.normalize(cur), ospath.normalize(project.root(_editor_get("project_state"))) + ospath.sep(), "")
      current_entry["dir"] = false
      return current_entry
   }
   dict(0)
}

fn _delete_project_entry(dict entry) int {
   def entries = _project_filter_top_entries(_project_action_entries(entry))
   if entries.len <= 0 { _status("select a file first") return 0 }
   mut deleted = 0
   mut first_name = ""
   mut i = 0
   while i < entries.len {
      def e = entries.get(i, {})
      def rel = to_str(e.get("rel", ""))
      def path = to_str(e.get("path", ""))
      if first_name.len <= 0 { first_name = to_str(e.get("name", ospath.basename(path))) }
      _editor_values["project_state"] = project.trash_entry(_editor_get("project_state"), rel)
      def err = to_str(_editor_get("project_state").get("last_error", ""))
      if err.len > 0 { _status(err) return 0 }
      if path.len > 0 { _drop_open_buffer_path(path) }
      deleted += 1
      i += 1
   }
   _project_selection_replace([])
   _editor_values["project_selection_anchor"] = ""
   _editor_get("st")["project_loaded"] = true
   _editor_get("st")["git_loaded"] = true
   _invalidate_project_definitions()
   _save_ui_cache()
   _status(deleted == 1 ? ("moved to trash " + first_name) : ("moved " + to_str(deleted) + " items to trash"))
   0
}

fn _undo_file_op() int {
   _editor_values["project_state"] = project.undo_file_op(_editor_get("project_state"))
   def err = to_str(_editor_get("project_state").get("last_error", ""))
   if err.len > 0 { _status(err) return 0 }
   _editor_get("st")["project_loaded"] = true
   _editor_get("st")["git_loaded"] = true
   _invalidate_project_definitions()
   _save_ui_cache()
   _status("file op undone")
   0
}

fn _redo_file_op() int {
   _editor_values["project_state"] = project.redo_file_op(_editor_get("project_state"))
   def err = to_str(_editor_get("project_state").get("last_error", ""))
   if err.len > 0 { _status(err) return 0 }
   _editor_get("st")["project_loaded"] = true
   _editor_get("st")["git_loaded"] = true
   _invalidate_project_definitions()
   _save_ui_cache()
   _status("file op redone")
   0
}

fn _finish_project_drag(dict lay, f64 mx, f64 my) int {
   if !_editor_get("project_drag").get("armed", false) { return 0 }
   def src = _editor_get("project_drag").get("entry", dict(8))
   def active = bool(_editor_get("project_drag").get("active", false))
   _editor_get("project_drag")["active"] = false
   _editor_get("project_drag")["armed"] = false
   _editor_get("project_drag")["entry"] = borrow(dict(8))
   _editor_get("project_drag")["x"] = 0.0
   _editor_get("project_drag")["y"] = 0.0
   if !active || !is_dict(src) || src.len <= 0 { return 0 }
   def dst = _project_entry_at(lay, mx, my)
   if !is_dict(dst) || dst.len <= 0 { _status("move cancelled") return 0 }
   def dst_rel = to_str(dst.get("rel", ""))
   def entries = _project_filter_top_entries(_project_selection_contains(src) ? _project_selected_entries() : [src])
   if entries.len <= 0 { _status("move cancelled") return 0 }
   if _project_entry_in_or_under_any(dst, entries) { _status("cannot move into selection") return 0 }
   mut moved = 0
   mut first_name = ""
   mut i = 0
   while i < entries.len {
      def e = entries.get(i, {})
      if first_name.len <= 0 { first_name = to_str(e.get("name", "")) }
      def new_path = _move_dst_path(e, dst)
      _editor_values["project_state"] = project.move_entry(_editor_get("project_state"), to_str(e.get("rel", "")), dst_rel)
      def err = to_str(_editor_get("project_state").get("last_error", ""))
      if err.len > 0 { _status(err) return 0 }
      _retarget_open_buffers(to_str(e.get("path", "")), new_path)
      moved += 1
      i += 1
   }
   _project_selection_replace([])
   _editor_values["project_selection_anchor"] = ""
   _editor_get("st")["project_loaded"] = true
   _editor_get("st")["git_loaded"] = true
   _invalidate_project_definitions()
   _buffer_changed(false)
   _status(moved == 1 ? ("moved " + first_name) : ("moved " + to_str(moved) + " items"))
   0
}

fn _finish_section_drag(f64 mx, f64 my) int {
   if !_editor_get("section_drag").get("active", false) { return 0 }
   def section = to_str(_editor_get("section_drag").get("section", ""))
   def dx = mx - float(_editor_get("section_drag").get("x", mx))
   def dy = my - float(_editor_get("section_drag").get("y", my))
   _editor_get("section_drag")["active"] = false
   _editor_get("section_drag")["section"] = ""
   _editor_get("section_drag")["x"] = 0.0
   _editor_get("section_drag")["y"] = 0.0
   if section.len <= 0 { return 0 }
   if (dx * dx + dy * dy) > 49.0 { _hide_rail_section(section) }
   else { _toggle_rail_section(section) }
   0
}

fn _handle_mouse_release(dict lay, any data) int {
   _live_drag=-1
   def p = window.mouse_pos(_editor_get("win"))
   def mx = is_dict(data) ? float(data.get("x", p.get(0, 0.0))) : float(p.get(0, 0.0))
   def my = is_dict(data) ? float(data.get("y", p.get(1, 0.0))) : float(p.get(1, 0.0))
   if _editor_values.get("md_pointer",false) && _editor_get("st").get("drag_select",false) { _preview_drag(lay,mx,my) }
   _finish_section_drag(mx, my)
   _finish_project_drag(lay, mx, my)
   _editor_get("st")["drag_divider"] = false
   _editor_get("st")["drag_terminal"] = false
   _editor_get("st")["drag_select"] = false
   _editor_get("st")["drag_column"] = false
   _editor_get("st")["drag_scrollbar"] = false
   _editor_get("st")["scrollbar_target"] = dict(0)
   0
}

fn _handle_scroll(dict lay, any data) int {
   def p = window.mouse_pos(_editor_get("win"))
   mut f64 mx = float(p.get(0, 0.0))
   mut f64 my = float(p.get(1, 0.0))
   if is_dict(data) {
      def data_x = data.get("x")
      def data_y = data.get("y")
      if !is_nil(data_x) { mx = float(data_x) }
      if !is_nil(data_y) { my = float(data_y) }
   }
   mut dy = 0.0
   if is_dict(data) { dy = float(data.get("dy", 0.0)) }
   elif is_list(data) { dy = float(data.get(1, 0.0)) }
   if dy == 0.0 { return 0 }
   if INPUT_TRACE { print("[editor:scroll] mx=" + to_str(mx) + " my=" + to_str(my) + " dy=" + to_str(dy)) }
   if pal.is_open(_editor_get("palette_state")) {
      if _palette_contains(lay, mx, my) {
         _editor_values["palette_scroll_accum"] = float(_editor_get("palette_scroll_accum")) + (-dy * 3.0)
         def step_pal = int(float(_editor_get("palette_scroll_accum")))
         if step_pal != 0 {
            _editor_values["palette_scroll_accum"] = float(_editor_get("palette_scroll_accum")) - (float(step_pal))
            _editor_values["palette_state"] = pal.scroll_by(_editor_get("palette_state"), step_pal)
         }
      }
      return 0
   }
   if _which_key_contains(_layout_sw(lay), _layout_sh(lay), mx, my) {
      def rows_key = _which_key_rows(chord.describe(_editor_get("chord_state")))
      def rect_key = _which_key_rect(_layout_sw(lay), _layout_sh(lay), rows_key.len)
      def visible_key = int(rect_key.get(5, 1))
      _editor_values["which_key_scroll_accum"] = float(_editor_get("which_key_scroll_accum")) + (-dy * 3.0)
      def step_key = int(float(_editor_get("which_key_scroll_accum")))
      if step_key != 0 {
         _editor_values["which_key_scroll_accum"] = float(_editor_get("which_key_scroll_accum")) - (float(step_key))
         _editor_values["which_key_scroll"] = int(_editor_get("which_key_scroll")) + (step_key)
         _editor_values["which_key_scroll"] = _clamp_which_key_scroll(rows_key.len, visible_key)
      }
      return 0
   }
   if widgets.hit(mx, my, float(lay.get("rail_x", 0.0)), float(lay.get("rail_y", 0.0)), float(lay.get("rail_w", 0.0)), float(lay.get("rail_h", 0.0))) {
      def rail_h = float(lay.get("rail_h", 0.0))
      def body_h = rail_h - _ui_px(RAIL_TABS_H)
      def tab = _rail_tab()
      if tab == "git" {
         def rows_git = project.changes(_editor_get("project_state"))
         def visible_git = _code_tree_visible(body_h)
         _editor_values["git_scroll_accum"] = float(_editor_get("git_scroll_accum")) + (-dy * 3.0)
         def step_git = int(float(_editor_get("git_scroll_accum")))
         if step_git != 0 {
            _editor_values["git_scroll_accum"] = float(_editor_get("git_scroll_accum")) - (float(step_git))
            _editor_get("st")["git_scroll"] = project.clamp_scroll(int(_editor_get("st").get("git_scroll", 0)) + step_git, rows_git.len, visible_git)
         }
         return 0
      }
      if tab == "timeline" {
         def rows_time = _timeline_rows()
         def visible_time = _code_tree_visible(body_h)
         _editor_values["timeline_scroll_accum"] = float(_editor_get("timeline_scroll_accum")) + (-dy * 3.0)
         def step_time = int(float(_editor_get("timeline_scroll_accum")))
         if step_time != 0 {
            _editor_values["timeline_scroll_accum"] = float(_editor_get("timeline_scroll_accum")) - (float(step_time))
            _editor_get("st")["timeline_scroll"] = project.clamp_scroll(int(_editor_get("st").get("timeline_scroll", 0)) + step_time, rows_time.len, visible_time)
         }
         return 0
      }
      def show_project = bool(_editor_get("st").get("show_project", true))
      def show_outline = bool(_editor_get("st").get("show_outline", true))
      def syms = _outline_symbols()
      def tree_h = (!show_project) ? 0.0 : (show_outline ? _rail_tree_height(body_h, 0, syms.len) : body_h)
      def outline_y = float(lay.get("rail_y", 0.0)) + _ui_px(RAIL_TABS_H) + (show_project ? tree_h + 1.0 : 0.0)
      if show_outline && my >= outline_y {
         def visible = _outline_visible(body_h - (outline_y - float(lay.get("rail_y", 0.0)) - _ui_px(RAIL_TABS_H)))
         _editor_values["outline_scroll_accum"] = float(_editor_get("outline_scroll_accum")) + (-dy * 3.0)
         def step = int(float(_editor_get("outline_scroll_accum")))
         if step != 0 {
            _editor_values["outline_scroll_accum"] = float(_editor_get("outline_scroll_accum")) - (float(step))
            _editor_get("st")["outline_scroll"] = _outline_clamp(int(_editor_get("st").get("outline_scroll", 0)) + step, syms.len, visible)
         }
         if INPUT_TRACE { print("[editor:scroll] outline step=" + to_str(step) + " scroll=" + to_str(int(_editor_get("st").get("outline_scroll", 0)))) }
         return 0
      }
      return 0
   }
   if !widgets.hit(mx, my, float(lay.get("edit_x", 0.0)), float(lay.get("edit_y", 0.0)), float(lay.get("edit_w", 0.0)), float(lay.get("edit_h", 0.0))) {
      if _markdown_hit(lay,mx,my) {
         if lay.get("live",false) { return 0 }
         def accum=float(_editor_values.get("md_scroll_accum",0.0))-dy*3.0
         def step=int(accum)
         _editor_values["md_scroll_accum"]=accum-float(step)
         _preview_scroll(step)
         return 0
      }
      if INPUT_TRACE { print("[editor:scroll] miss") }
      return 0
   }
   def lines = ed.current_lines(_editor_get("st"))
   def visible_rows = _code_visible_rows(float(lay.get("edit_h", 0.0)))
   def max_scroll = max(0, lines.len - visible_rows)
   _editor_values["edit_scroll_accum"] = float(_editor_get("edit_scroll_accum")) + (-dy * 5.0)
   def step = int(float(_editor_get("edit_scroll_accum")))
   if step != 0 {
      _editor_values["edit_scroll_accum"] = float(_editor_get("edit_scroll_accum")) - (float(step))
      _editor_get("st")["scroll"] = min(max_scroll, max(0, int(_editor_get("st").get("scroll", 0)) + step))
      _editor_get("st")["scroll_follow"] = false
   }
   if INPUT_TRACE { print("[editor:scroll] edit step=" + to_str(step) + " max=" + to_str(max_scroll) + " scroll=" + to_str(int(_editor_get("st").get("scroll", 0)))) }
   0
}

fn _outline_symbols() list {
   def name = to_str(ed.current_buffer(_editor_get("st")).get("name", ""))
   def cache_name = to_str(int(_editor_get("st").get("active", 0))) + ":" + name
   if int(_editor_get("outline_cache_rev")) == int(_editor_get("content_rev")) && to_str(_editor_get("outline_cache_name")) == cache_name { return _editor_get("outline_cache") }
   _editor_values["outline_cache"] = outline.symbols(ed.current_lines(_editor_get("st")), name, OUTLINE_MAX_LINES)
   _editor_values["outline_cache_rev"] = int(_editor_get("content_rev"))
   _editor_values["outline_cache_name"] = cache_name
   _editor_get("outline_cache")
}

fn _drop_paths(any data) list {
   if is_list(data) { return data }
   if is_str(data) { return [data] }
   if !is_dict(data) { return [] }
   def paths = data.get("paths", data.get("files", []))
   if is_list(paths) { return paths }
   if is_str(paths) { return [paths] }
   def one = data.get("path", data.get("file", ""))
   is_str(one) && one.len > 0 ? [one] : []
}

fn _drop_move_into(dict target, str src_path) str {
   if src_path.len <= 0 || !is_dict(target) || target.len <= 0 { return "" }
   def base = to_str(target.get("path", ""))
   if base.len <= 0 { return "" }
   def parent = target.get("dir", false) ? base : ospath.dirname(base)
   def dst = ospath.join(parent, ospath.basename(src_path))
   if ospath.normalize(src_path) == ospath.normalize(dst) { return src_path }
   if file_exists(dst) { _status("drop target exists") return "" }
   match osfs.rename(src_path, dst) {
      ok(_) -> {
         _editor_values["project_state"] = project.refresh_git(_editor_get("project_state"))
         _editor_get("st")["project_loaded"] = true
         _editor_get("st")["git_loaded"] = true
         _invalidate_project_definitions()
         dst
      }
      err(e) -> {
         _status("drop move failed " + to_str(e))
         ""
      }
   }
}

fn _handle_drop(dict lay, any data) int {
   def files = _drop_paths(data)
   if files.len <= 0 { _status("drop failed") return 0 }
   def p = window.mouse_pos(_editor_get("win"))
   def mx = is_dict(data) ? float(data.get("x", p.get(0, 0.0))) : float(p.get(0, 0.0))
   def my = is_dict(data) ? float(data.get("y", p.get(1, 0.0))) : float(p.get(1, 0.0))
   def target = _project_entry_at(lay, mx, my)
   if is_dict(target) && target.len > 0 {
      mut opened = false
      mut moved = 0
      mut failed = 0
      mut i = 0
      while i < files.len {
         def dst = _drop_move_into(target, to_str(files.get(i, "")))
         if dst.len > 0 {
            moved += 1
            if !opened && !osfs.is_dir(dst) { _open_file(dst) opened = true }
         } else {
            failed += 1
         }
         i += 1
      }
      ;; Preserve per-file failure messages instead of overwriting them with a
      ;; blanket success count.
      if moved > 0 && failed > 0 {
         _status("moved " + to_str(moved) + ", " + to_str(failed) + " failed")
      } elif moved > 0 {
         _status("moved " + to_str(moved) + " dropped item" + (moved == 1 ? "" : "s"))
      } elif failed > 0 {
         _status("drop failed: " + to_str(failed) + " item" + (failed == 1 ? "" : "s"))
      }
      return 0
   }
   _editor_values["st"] = session.append_file(_editor_get("st"), to_str(files.get(0, "")))
   _buffer_changed(true)
   0
}

fn _process_events(dict lay) int {
   _editor_get("term_state")["focus"] = to_str(_editor_get("st").get("focus", "editor")) == "terminal" && _terminal_open()
   def bool dock_visible=bool(lay.get("dock_open",false))
   def f64 input_scale=_code_scale
   mut e = _next_event()
   mut ev_count = 0
   mut motion_count = 0
   mut scroll_count = 0
   mut have_motion = false
   mut motion_data = dict(8)
   while e && ev_count < EVENT_FRAME_LIMIT {
      ev_count += 1
      def typ = window.event_type(e)
      def data = window.event_data(e)
      if _escape_filter(typ,data,pal.is_open(_editor_get("palette_state"))) {
         e=ev_count<EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if typ==window.EVENT_QUIT && _quit_native_guard() {
         e=ev_count<EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      ;; The start timestamp alone is not an input-capture flag. Once
      ;; the splash is dismissed or times out, all normal input must flow.
      if !bool(_editor_values.get("boot_done",false)) && int(_editor_values.get("boot_start",0))>0 &&
      (typ==key.EVENT_KEY_PRESSED || typ==key.EVENT_MOUSE_BUTTON_PRESSED) {
         if typ==key.EVENT_KEY_PRESSED && is_dict(data) && !_cmd_mod(data) && !_alt(data) {
            _suppress_char_from_key(data)
         }
         _finish_boot()
         e=ev_count<EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if _audio_event(typ,data) {
         have_motion=false
         _request_full_redraw(2)
         e=ev_count<EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if typ==window.EVENT_SCALE_UPDATED || typ==window.EVENT_WINDOW_RESIZED {
         _=_sync_code_scale()
         have_motion=false
         _request_full_redraw(2)
         break
      }
      if bool(_editor_get("st").get("quit_prompt",false)) {
         have_motion=false
         if typ==window.EVENT_KEY_PRESSED && is_dict(data) { _quit_key(data) }
         elif typ==window.EVENT_MOUSE_BUTTON_PRESSED || typ==window.EVENT_MOUSE_BUTTON_RELEASED { _quit_pointer(lay,typ,data) }
         elif typ==window.EVENT_FOCUS_OUT { _quit_cancel() }
         e=ev_count<EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if _inspector_event(lay,typ,data) {
         e=ev_count<EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if _workspace_filter_event(typ,data) {
         e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if typ == key.EVENT_KEY_PRESSED && _workspace_key(data) {
         if _editor_get("st").get("focus","")=="files" && !_sidebar_busy() && files_workspace.sidebar_can_return(_sidebar_host()) {
            _=files_workspace.sidebar_close_detail(_sidebar_host())
            gui.clear_focus(true)
            _set_focus("editor",false)
         } else { _workspace_request() }
         if _workspace_pending() { break }
         e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if typ==key.EVENT_KEY_PRESSED && is_dict(data) && _ctrl(data) && !_alt(data) &&
      !_gui_overlay_open() && !gui.any_popup_open() &&
      ["files","terminal"].contains(to_str(_editor_get("st").get("focus","editor"))) {
         def int k=int(data.get("key",0))
         def int zoom_key=k==key.KEY_KP_EQUAL ? key.KEY_EQUAL : k
         if ui_app.app_ui_zoom_key(zoom_key,ui_app.app_preferred_zoom(),_code_dpi)>0.0 {
            _=_code_zoom_key(zoom_key)
            _suppress_char_from_key(data)
            have_motion=false
            break
         }
      }
      mut sidebar_data=data
      if typ==window.EVENT_MOUSE_SCROLL && !is_dict(data) {
         def pos=window.mouse_pos(_editor_get("win"))
         sidebar_data={"dx":is_list(data) ? float(data.get(0,0.0)) : 0.0,
            "dy":is_list(data) ? float(data.get(1,0.0)) : float(data),"x":float(pos.get(0,0.0)),"y":float(pos.get(1,0.0))}
      } elif typ==window.EVENT_DATA_DROP && is_list(data) { sidebar_data={"paths":data} }
      if _moving_panel_blocks(lay,typ,sidebar_data) {
         have_motion=false
         e=ev_count<EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if _sidebar_event(lay,typ,sidebar_data) {
         have_motion=false
         e=ev_count<EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if INPUT_TRACE { print("[editor:event] type=" + to_str(typ) + " dict=" + to_str(is_dict(data)) + " data=" + to_str(data)) }
      def is_key_char = typ == window.EVENT_KEY_CHAR
      def is_mouse_press = typ == window.EVENT_MOUSE_BUTTON_PRESSED
      def is_mouse_release = typ == window.EVENT_MOUSE_BUTTON_RELEASED
      def is_mouse_move = typ == window.EVENT_MOUSE_POS_CHANGED
      def is_scroll = typ == window.EVENT_MOUSE_SCROLL
      def is_drop = typ == window.EVENT_DATA_DROP
      if (is_mouse_move || is_mouse_press || is_scroll) && prompt.context_is_open(_editor_get("context_state")) {
         _editor_get("context_state")["selection"] = -1
      }
      if is_mouse_press || is_mouse_release || is_mouse_move { _gui_feed_mouse(typ, data) }
      ;; Focus loss / mouse leave: drop any armed chord prefix and the quit
      ;; prompt so the user does not return to a half-armed editor that
      ;; silently runs C-x k on the next keystroke.
      if typ == window.EVENT_FOCUS_OUT || typ == window.EVENT_MOUSE_LEAVE {
         if chord.pending(_editor_get("chord_state")) { _editor_values["chord_state"] = chord.empty_state() }
         _clear_pending_destructive_prompts()
      }
      mut scroll_ev = 0
      if is_scroll {
         if is_dict(data) {
            scroll_ev = data
         } else {
            def p = window.mouse_pos(_editor_get("win"))
            if is_list(data) {
               scroll_ev = {"dx": float(data.get(0, 0.0)), "dy": float(data.get(1, 0.0)), "x": float(p.get(0, 0.0)), "y": float(p.get(1, 0.0))}
            } else {
               scroll_ev = {"dx": 0.0, "dy": float(data), "x": float(p.get(0, 0.0)), "y": float(p.get(1, 0.0))}
            }
         }
         _gui_feed_mouse(typ, scroll_ev)
      }
      if typ == key.EVENT_KEY_PRESSED {
         if INPUT_TRACE { print("[editor:event] dispatch-key") }
         if is_dict(data) {
            if _handle_escape_key(data) {
               e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
               continue
            }
            def menu_state = _editor_get("context_state")
            if prompt.context_is_open(menu_state) {
               def action = prompt.context_key(menu_state, int(data.get("key", 0)))
               if action.len > 0 { _context_action(action) }
               e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
               continue
            }
            if _color_keyboard_active() {
               _gui_feed_mouse(typ, data)
               e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
               continue
            }
            if !_gui_overlay_open() && (window.event_key_is(data, window.KEY_MENU) || (_shift(data) && window.event_key_is(data, window.KEY_F10))) {
               _open_context(_layout_sw(lay) * 0.42, _layout_sh(lay) * 0.3, _editor_context_entry(), "editor")
               prompt.context_key(_editor_get("context_state"), window.KEY_HOME)
               e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
               continue
            }
            if !_gui_overlay_open() && !prompt.rename_is_open(_editor_get("rename_state")) && _handle_tab_key(data) {
               e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
               continue
            }
            mut handled_terminal = false
            if !_gui_overlay_open() && !prompt.rename_is_open(_editor_get("rename_state")) && _terminal_open() && to_str(_editor_get("st").get("focus", "editor")) == "terminal" {
               def ch = chord.event_chord(data)
               if ch != "F6" && ch != "F7" && ch != "C-g" && ch != "C-M-p" {
                  def tres = termpane.handle_event(_editor_get("term_state"), typ, data)
                  _editor_values["term_state"] = tres.get(0, _editor_get("term_state"))
                  handled_terminal = bool(tres.get(1, false))
               }
            }
            if !handled_terminal {
               if INPUT_TRACE { print("[editor:event] call-editor-key") }
               _handle_key(data)
            }
         }
         if _workspace_pending() || _code_scale!=input_scale { have_motion=false break }
         e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if (typ==window.EVENT_TEXT_PREEDIT || typ==window.EVENT_TEXT_DELETE_SURROUNDING) && find.is_open(_editor_get("find_state")) && _find_editing() {
         _gui_feed_mouse(typ,data)
         e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      ;; The inline color picker's text/number fields belong to the toolkit.
      ;; Their input must never edit the source underneath the popup.
      if _color_keyboard_active() && (is_key_char || typ == key.EVENT_KEY_CHAR_MODS || typ == window.EVENT_TEXT_PREEDIT || typ == window.EVENT_TEXT_DELETE_SURROUNDING) {
         _gui_feed_mouse(typ, data)
         e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if is_key_char && (prompt.context_is_open(_editor_get("context_state")) || (is_dict(data) && _consume_suppressed_char(data))) {
         e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if is_mouse_move {
         if is_dict(data) {
            motion_data = data
            have_motion = true
            motion_count += 1
            e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
            continue
         }
      }
      if is_scroll {
         scroll_count += 1
         def ox=float(scroll_ev.get("x",-1.0)),oy=float(scroll_ev.get("y",-1.0))
         if _overlay_point(lay,ox,oy) && !pal.is_open(_editor_get("palette_state")) {
            e=ev_count<EVENT_FRAME_LIMIT ? _next_event() : nil
            continue
         }
         ;; The GUI has already received the wheel event. An open context
         ;; menu owns it even where the terminal or project tree lies below.
         if !prompt.context_is_open(_editor_get("context_state")) {
            def sx = float(scroll_ev.get("x", -1.0))
            def sy = float(scroll_ev.get("y", -1.0))
            if pal.is_open(_editor_get("palette_state")) || _which_key_contains(_layout_sw(lay), _layout_sh(lay), sx, sy) {
               _handle_scroll(lay, scroll_ev)
            } elif dock_visible && _terminal_open() && !_dock_moving() && !_rail_moving() && termpane.point_contains(_editor_get("term_state"), sx, sy) {
               def tres = termpane.handle_event(_editor_get("term_state"), window.EVENT_MOUSE_SCROLL, scroll_ev)
               _editor_values["term_state"] = tres.get(0, _editor_get("term_state"))
            } else {
               _handle_scroll(lay, scroll_ev)
            }
         }
         e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if is_mouse_press && is_dict(data) && (pal.is_open(_editor_get("palette_state")) || prompt.context_is_open(_editor_get("context_state")) || _overlay_point(lay,float(data.get("x",-1.0)),float(data.get("y",-1.0)))) {
         if pal.is_open(_editor_get("palette_state")) && !_palette_contains(lay,float(data.get("x",-1.0)),float(data.get("y",-1.0))) { _editor_values["palette_state"]=pal.dismiss(_editor_get("palette_state")) }
         elif prompt.context_is_open(_editor_get("context_state")) && !_context_contains(lay,float(data.get("x",-1.0)),float(data.get("y",-1.0))) { _editor_values["context_state"]=prompt.context_close(_editor_get("context_state")) }
         e=ev_count<EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if is_mouse_press && is_dict(data) && _color_keyboard_active() {
         ;; A press outside the picker returns focus to the clicked editor pane.
         _editor_values["color_state"]=colorpicker.dismiss(_editor_get("color_state"))
         gui.clear_focus(true)
      }
      if is_mouse_press && _handle_mouse_nav_button(data) {
         e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if is_mouse_release && is_dict(data) {
         def button = int(data.get("button", -1))
         if button == MOUSE_BACK || button == MOUSE_FORWARD {
            e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
            continue
         }
      }
      if is_mouse_press && is_dict(data) && int(data.get("button", 0)) == 1 && dock_visible && _terminal_open() && !_dock_moving() && !_rail_moving() && termpane.point_contains(_editor_get("term_state"), float(data.get("x", -1.0)), float(data.get("y", -1.0))) {
         mut dict target = dict(3)
         target["name"] = termpane.tab_title(_editor_get("term_state"), termpane.active_tab(_editor_get("term_state")))
         target["path"] = ""
         target["dir"] = false
         _open_context(float(data.get("x", 0.0)), float(data.get("y", 0.0)), target, "terminal")
         e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
         continue
      }
      if _terminal_open() {
         def mouse_ev = is_mouse_press || is_mouse_release || is_mouse_move
         def term_drag = termpane.pointer_dragging(_editor_get("term_state"))
         def term_mouse = mouse_ev && is_dict(data) &&
         ((dock_visible && !_dock_moving() && !_rail_moving() && termpane.point_contains(_editor_get("term_state"), float(data.get("x", -1.0)), float(data.get("y", -1.0)))) || ((is_mouse_release || is_mouse_move) && term_drag))
         if term_mouse || (!mouse_ev && !_gui_overlay_open() && !prompt.rename_is_open(_editor_get("rename_state")) && to_str(_editor_get("st").get("focus", "editor")) == "terminal") {
            def tres = termpane.handle_event(_editor_get("term_state"), typ, data)
            _editor_values["term_state"] = tres.get(0, _editor_get("term_state"))
            if tres.get(1, false) {
               if is_mouse_press && term_mouse { _set_focus("terminal", false) }
               e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
               continue
            }
         }
      }
      if is_key_char {
         if is_dict(data) { _handle_char(data) }
      } elif is_mouse_press {
         if is_dict(data) { _handle_mouse_press(lay, data) }
      } elif is_mouse_release {
         _handle_mouse_release(lay, data)
      } elif is_drop {
         _handle_drop(lay, data)
      }
      if _workspace_pending() { break }
      e = ev_count < EVENT_FRAME_LIMIT ? _next_event() : nil
   }
   if ev_count >= EVENT_FRAME_LIMIT {
      _editor_values["frame_events_seen"] = true
      _editor_values["force_full_redraw"] = max(int(_editor_get("force_full_redraw")), 1)
      _status("input queue throttled; continuing next frame")
   }
   if have_motion && !_workspace_pending() {
      mut consumed = false
      def editor_dragging = _editor_get("st").get("drag_terminal", false) || _editor_get("st").get("drag_divider", false) || _editor_get("st").get("drag_select", false) || _editor_get("st").get("drag_scrollbar", false) || _editor_get("project_drag").get("armed", false)
      if dock_visible && _terminal_open() && !_dock_moving() && !_rail_moving() && !editor_dragging && !_overlay_point(lay,float(motion_data.get("x",-1.0)),float(motion_data.get("y",-1.0))) {
         def tres = termpane.handle_event(_editor_get("term_state"), window.EVENT_MOUSE_POS_CHANGED, motion_data)
         _editor_values["term_state"] = tres.get(0, _editor_get("term_state"))
         consumed = bool(tres.get(1, false))
      }
      if !consumed { _handle_mouse_move(lay, motion_data) }
   } elif _editor_values.get("md_pointer",false) && _editor_get("st").get("drag_select",false) &&
   window.mouse_down(_editor_get("win"),0) && lay.contains("md_y") {
      def pos=window.mouse_pos(_editor_get("win"))
      def py=float(pos.get(1,0.0))
      if py<float(lay["md_y"]) || py>=float(lay["md_y"])+float(lay["md_h"]) {
         _preview_drag(lay,float(pos.get(0,0.0)),py)
      }
   }
   if INPUT_TRACE && ev_count > 0 {
      print("[editor:input] events=" + to_str(ev_count) + " motion=" + to_str(motion_count) + " scroll=" + to_str(scroll_count))
   }
   if !window.mouse_down(_editor_get("win"), 0) && !window.mouse_down(_editor_get("win"), 1) {
      _editor_get("st")["drag_divider"] = false
      _editor_get("st")["drag_terminal"] = false
      _editor_get("st")["drag_select"] = false
      _editor_get("st")["drag_scrollbar"] = false
      _editor_get("st")["scrollbar_target"] = dict(0)
      _editor_get("project_drag")["active"] = false
      _editor_get("project_drag")["armed"] = false
      _editor_get("section_drag")["active"] = false
      _editor_get("section_drag")["section"] = ""
   }
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _editor_values["frame_events_seen"] = ev_count > 0 || have_motion || scroll_count > 0
   0
}

fn _tok_color(int kind) any {
   match kind {
      syntax.TOK_KEYWORD, syntax.TOK_DIRECTIVE -> C_KEYWORD
      syntax.TOK_TYPE, syntax.TOK_STRUCT, syntax.TOK_TAG -> C_TYPE
      syntax.TOK_STRING -> C_STRING
      syntax.TOK_NUMBER, syntax.TOK_CONSTANT -> C_NUMBER
      syntax.TOK_COMMENT -> C_COMMENT
      syntax.TOK_FUNCTION -> C_FUNC
      syntax.TOK_OPERATOR -> C_OPERATOR
      syntax.TOK_PUNCT -> C_PUNCT
      syntax.TOK_PREPROC -> C_PREPROC
      syntax.TOK_PROPERTY, syntax.TOK_ATTR, syntax.TOK_KEY -> C_PROPERTY
      syntax.TOK_PARAM, syntax.TOK_LABEL, syntax.TOK_REGISTER -> C_PARAM
      syntax.TOK_VALUE -> C_STRING
      syntax.TOK_VARIABLE -> C_VAR
      _ -> C_VAR
   }
}

fn _syntax_lang(str filename) str {
   if _editor_get("syntax_lang_cache").contains(filename) { return to_str(_editor_get("syntax_lang_cache").get(filename, "text")) }
   def lang = tools.shader_stage(filename)!="" ? "c" : syntax.detect_language(filename)
   _editor_get("syntax_lang_cache")[filename] = lang
   lang
}

fn _syntax_alias(str raw) str {
   def s = str.lower(str.strip(raw))
   match s {
      "ny", "nytrix" -> "nytrix"
      "glsl", "frag", "vert", "c", "h", "cpp", "c++", "hpp", "cc", "cxx" -> "c"
      "py", "python" -> "python"
      "js", "javascript", "jsx", "mjs", "cjs" -> "javascript"
      "ts", "typescript", "tsx", "mts", "cts" -> "typescript"
      "lua" -> "lua"
      "sh", "shell", "bash", "zsh", "fish" -> "bash"
      "cmake" -> "cmake"
      "yaml", "yml" -> "yaml"
      "xml" -> "xml"
      "html", "htm" -> "html"
      "md", "markdown", "mdx" -> "markdown"
      "asm", "assembly", "s" -> "assembly"
      "json" -> "json"
      _ -> ""
   }
}

fn _markdown_fence_marker(str line) int {
   md.fence_marker(line)
}

fn _markdown_fence_lang(str line) str {
   def marker = _markdown_fence_marker(line) & 255
   if marker == 0 { return "" }
   mut i = 0
   while i < line.len && i < 4 && load8(line, i) == 32 { i += 1 }
   mut j = i
   while j < line.len && load8(line, j) == marker { j += 1 }
   mut raw = str.strip(str.str_slice(line, j, line.len))
   mut k = 0
   while k < raw.len {
      def c = load8(raw, k)
      if c == 32 || c == 9 { break }
      k += 1
   }
   if k < raw.len { raw = str.str_slice(raw, 0, k) }
   _syntax_alias(raw)
}

fn _markdown_fenced_lang_at(int target_li) str {
   if target_li<0 { return "" }
   def lines=ed.current_lines(_editor_get("st"))
   def rev=int(_editor_get("content_rev"))
   def active=int(_editor_get("st").get("active",0))
   ;; Extend the fence index on demand instead of rescanning the file for
   ;; every highlighted line and again for every preview line.
   if rev!=_editor_values.get("md_rev",-1) || active!=_editor_values.get("md_active",-1) {
      _editor_values["md_rev"]=rev
      _editor_values["md_active"]=active
      _editor_values["md_langs"]=[]
      _editor_values["md_visible"]=[]
      _editor_values["md_comment"]=false
      _editor_values["md_marker"]=0
      _editor_values["md_lang"]=""
   }
   mut langs=_editor_values.get("md_langs",[])
   if target_li<langs.len { return langs[target_li] }
   mut visible=_editor_values.get("md_visible",[])
   mut comment=bool(_editor_values.get("md_comment",false))
   mut marker=int(_editor_values.get("md_marker",0))
   mut lang=to_str(_editor_values.get("md_lang",""))
   while langs.len<=target_li && langs.len<lines.len {
      def raw=to_str(lines[langs.len])
      def row=marker==0 ? md.comment_row(raw,comment) : [0,false]
      comment=bool(row[1])
      def prefix=int(row[0])
      visible=visible.append(prefix)
      if prefix<0 { langs=langs.append("") continue }
      def line=prefix>0 ? str._substr(raw,prefix,raw.len) : raw
      def m=_markdown_fence_marker(line)
      mut boundary=false
      if m!=0 && marker==0 {
         boundary=true
         marker=m
         lang=_markdown_fence_lang(line)
         if lang.len==0 { lang="text" }
      } elif md.fence_closes(line,marker,m) {
         marker=0 lang="" boundary=true
      }
      langs=langs.append(boundary ? "" : lang)
   }
   _editor_values["md_marker"]=marker
   _editor_values["md_lang"]=lang
   _editor_values["md_langs"]=borrow(langs)
   _editor_values["md_visible"]=borrow(visible)
   _editor_values["md_comment"]=comment
   langs.get(target_li,"")
}

fn _tokenize_language(str lang, str line) list {
   match lang {
      "nytrix" -> syntax.nytrix_tokenize(line, [])
      "c" -> syntax.c_tokenize(line, [])
      "python" -> syntax.python_tokenize(line, [])
      "javascript" -> syntax.javascript_tokenize(line, [])
      "typescript" -> syntax.typescript_tokenize(line, [])
      "lua" -> syntax.lua_tokenize(line, [])
      "bash" -> syntax.bash_tokenize(line, [])
      "cmake" -> syntax.cmake_tokenize(line, [])
      "yaml" -> syntax.yaml_tokenize(line, [])
      "xml" -> syntax.xml_tokenize(line, [])
      "html" -> syntax.html_tokenize(line, [])
      "markdown" -> syntax.markdown_tokenize(line, [])
      "assembly" -> syntax.assembly_tokenize(line, [])
      "json" -> syntax.json_tokenize(line, [])
      _ -> []
   }
}

;; ---- multi-line syntax state --------------------------------------------
;; The tokenizers see one line at a time. A line that starts inside a block
;; comment or an open string gets that prefix coloured here, and the rest of
;; the line is tokenized normally. States: "" (code), "c" (block comment),
;; "s<delim>" (inside a string closed by <delim>).
def int SYNTAX_STATE_MAX_LINES = 60000

fn _syn_line_comment(str lang) str {
   match lang {
      "nytrix" -> ";"
      "c", "javascript", "typescript" -> "//"
      "python", "bash", "cmake", "yaml" -> "#"
      "lua" -> "--"
      _ -> ""
   }
}

fn _syn_block(str lang) list {
   match lang {
      "c", "javascript", "typescript" -> ["/*", "*/"]
      "lua" -> ["--[[", "]]"]
      "html", "xml", "markdown" -> ["<!--", "-->"]
      _ -> []
   }
}

;; Delimiters whose strings may continue onto the next line.
fn _syn_spanning(str lang, str delim) bool {
   match lang {
      "nytrix" -> true
      "python" -> delim.len == 3
      "javascript", "typescript" -> delim == "`"
      "bash" -> delim == "\"" || delim == "'"
      "lua" -> delim == "]]"
      _ -> false
   }
}

fn _syn_at(str line, int i, str pat) bool {
   if pat.len <= 0 || i + pat.len > line.len { return false }
   mut int k = 0
   while k < pat.len {
      if load8(line, i + k) != load8(pat, k) { return false }
      k += 1
   }
   true
}

;; Byte index just past `delim` closing a string that starts at `i`, or -1.
fn _syn_string_end(str line, int i, str delim) int {
   mut int j = i
   while j < line.len {
      def c = load8(line, j)
      if c == 92 && delim != "]]" { j += 2 continue }
      if _syn_at(line, j, delim) { return j + delim.len }
      j += 1
   }
   -1
}

;; Byte index just past the closer of `state` in `line`, or -1 when the
;; construct continues past this line.
fn _syn_close(str lang, str line, str state) int {
   if state == "c" {
      def blk = _syn_block(lang)
      if blk.len < 2 { return 0 }
      def close = to_str(blk.get(1, ""))
      mut int j = 0
      while j < line.len {
         if _syn_at(line, j, close) { return j + close.len }
         j += 1
      }
      return -1
   }
   _syn_string_end(line, 0, str.str_slice(state, 1, str.utf8_len(state)))
}

;; State at the end of `line` when it starts in `state`.
fn _syn_scan(str lang, str line, str state) str {
   mut st = state
   mut int i = 0
   if st.len > 0 {
      def e = _syn_close(lang, line, st)
      if e < 0 { return st }
      i = e
      st = ""
   }
   def lc = _syn_line_comment(lang)
   def blk = _syn_block(lang)
   def bopen = blk.len >= 2 ? to_str(blk.get(0, "")) : ""
   while i < line.len {
      if bopen.len > 0 && _syn_at(line, i, bopen) {
         ;; search for the closer after the opener only
         mut int j = i + bopen.len
         def close = to_str(blk.get(1, ""))
         mut int found = -1
         while j < line.len {
            if _syn_at(line, j, close) { found = j + close.len break }
            j += 1
         }
         if found < 0 { return "c" }
         i = found
         continue
      }
      if lc.len > 0 && _syn_at(line, i, lc) { return "" }
      def c = load8(line, i)
      if c == 34 || c == 39 || (c == 96 && (lang == "javascript" || lang == "typescript")) {
         mut delim = chr(c)
         if (lang == "python" || lang == "nytrix") && i + 2 < line.len && load8(line, i + 1) == c && load8(line, i + 2) == c { delim = delim + delim + delim }
         def e = _syn_string_end(line, i + delim.len, delim)
         if e < 0 { return _syn_spanning(lang, delim) ? "s" + delim : "" }
         i = e
         continue
      }
      if lang == "lua" && _syn_at(line, i, "[[") {
         def e = _syn_string_end(line, i + 2, "]]")
         if e < 0 { return "s]]" }
         i = e
         continue
      }
      i += 1
   }
   ""
}

fn _syntax_line_state(str lang, int li) str {
   if li <= 0 || _syn_line_comment(lang).len == 0 && _syn_block(lang).len == 0 && lang != "nytrix" { return "" }
   def lines = ed.current_lines(_editor_get("st"))
   if lines.len > SYNTAX_STATE_MAX_LINES || li >= lines.len + 1 { return "" }
   if int(_editor_values.get("syn_state_rev", -1)) != int(_editor_get("content_rev")) || to_str(_editor_values.get("syn_state_lang", "")) != lang {
      _editor_values["syn_state_rev"] = int(_editor_get("content_rev"))
      _editor_values["syn_state_lang"] = lang
      _editor_values["syn_states"] = borrow([""])
   }
   mut states = _editor_values.get("syn_states", [""])
   while states.len <= li && states.len - 1 < lines.len {
      def k = states.len - 1
      states = states.append(_syn_scan(lang, to_str(lines.get(k, "")), to_str(states.get(k, ""))))
   }
   _editor_values["syn_states"] = borrow(states)
   to_str(states.get(li, ""))
}

fn _tokenize_stateful(str lang, str line, int li) list {
   def state = li > 0 ? _syntax_line_state(lang, li) : ""
   if state.len == 0 { return _tokenize_language(lang, line) }
   def int kind = state == "c" ? int(syntax.TOK_COMMENT) : int(syntax.TOK_STRING)
   def int close = _syn_close(lang, line, state)
   if close < 0 { return [[kind, 0, line.len]] }
   mut out = [[kind, 0, close]]
   if close >= line.len { return out }
   ;; Tokenize the remainder (code-point slice) and shift back to bytes.
   def rest = str.str_slice(line, _byte_to_cp(line, close), str.utf8_len(line))
   for t in _tokenize_language(lang, rest) {
      out = out.append([int(t.get(0, 0)), int(t.get(1, 0)) + close, int(t.get(2, 0))])
   }
   out
}

fn _byte_to_cp(str line, int b) int {
   mut int i = 0
   mut int cps = 0
   while i < b && i < line.len {
      def c = load8(line, i)
      i += c < 0x80 ? 1 : (c < 0xE0 ? 2 : (c < 0xF0 ? 3 : 4))
      cps += 1
   }
   cps
}

fn _tokenize_line(str filename, str line, int li=-1) list {
   def lang = _syntax_lang(filename)
   if lang == "markdown" {
      def fenced_lang = _markdown_fenced_lang_at(li)
      if fenced_lang.len > 0 { return _tokenize_language(fenced_lang, line) }
   }
   _tokenize_stateful(lang, line, li)
}

fn _syntax_key(str filename, int li, str line) str {
   filename + ":" + to_str(li) + ":" + to_str(line.len) + ":" + to_str(hash(line))
}

fn _wide_cp(int cp) bool {
   (cp >= 0x1100 && cp <= 0x115F) || (cp >= 0x2E80 && cp <= 0xA4CF) || (cp >= 0xAC00 && cp <= 0xD7A3) ||
   (cp >= 0xF900 && cp <= 0xFAFF) || (cp >= 0xFE30 && cp <= 0xFE4F) || (cp >= 0xFF00 && cp <= 0xFF60) ||
   (cp >= 0xFFE0 && cp <= 0xFFE6) || (cp >= 0x1F300 && cp <= 0x1FAFF) || (cp >= 0x20000 && cp <= 0x3FFFD)
}

;; Pixel offset of code point column `col`: one cell per character, two for
;; East Asian wide characters and emoji, tabs to the next 4-cell stop.
fn _prefix_x(str line, int col) int {
   if col <= 0 { return 0 }
   ;; Count whole cells and snap once. Truncating a fractional advance
   ;; per character would pull the next syntax run into the previous one.
   def f64 advance = float(max(1.0, float(_editor_get("FONT_BODY_ADV"))))
   mut int cells = 0
   mut int i = 0
   mut int cps = 0
   while cps < col && i < line.len {
      def int c = load8(line, i)
      if c == 9 {
         cells = (cells / 4 + 1) * 4
         i += 1
      } elif c < 128 {
         cells += 1
         i += 1
      } else {
         def int n = c < 0xE0 ? 2 : (c < 0xF0 ? 3 : 4)
         mut int cp = n == 2 ? (c & 31) : (n == 3 ? (c & 15) : (c & 7))
         mut int k = 1
         while k < n && i + k < line.len { cp = (cp << 6) | (load8(line, i + k) & 63) k += 1 }
         cells += _wide_cp(cp) ? 2 : 1
         i += n
      }
      cps += 1
   }
   int(float(cells) * advance + 0.5)
}

fn _syntax_runs(str filename, str line, int li) list {
   if int(_editor_get("syntax_cache_rev")) != int(_editor_get("content_rev")) {
      _editor_values["syntax_cache_rev"] = int(_editor_get("content_rev"))
      _editor_values["syntax_run_cache"] = borrow(dict(256))
      _editor_values["syntax_flat_cache"] = borrow(dict(256))
   }
   def key = _syntax_key(filename, li, line)
   if _editor_get("syntax_run_cache").contains(key) { return _editor_get("syntax_run_cache").get(key, []) }
   mut toks = _tokenize_line(filename, line, li)
   if _current_path() == to_str(_editor_values.get("semantic_path", "")) && filename == to_str(ed.current_buffer(_editor_get("st")).get("name", "")) {
      def semantic = _editor_values.get("semantic_lines", dict(0)).get(to_str(li), [])
      if semantic.len > 0 { toks = lsp.merge_semantic_tokens(_lsp(), line, toks, semantic) }
   }
   mut runs = []
   ;; Tokenizers report byte offsets; slicing and x positions use code points.
   def int cp_len = str.utf8_len(line)
   def bool ascii = cp_len == line.len
   mut cp_at = []
   if !ascii {
      mut int b = 0
      mut int cps = 0
      while b < line.len {
         def c = load8(line, b)
         def int n = c < 0x80 ? 1 : (c < 0xE0 ? 2 : (c < 0xF0 ? 3 : 4))
         mut int k = 0
         while k < n { cp_at = cp_at.append(cps) k += 1 }
         b += n
         cps += 1
      }
      cp_at = cp_at.append(cps)
   }
   if toks.len == 0 {
      if line.len > 0 { runs = runs.append([line, syntax.TOK_TEXT, 0.0]) }
   } else {
      mut int cursor = 0
      mut int i = 0
      while i < toks.len {
         def tok = toks.get(i)
         def int kind = int(tok.get(0, syntax.TOK_TEXT))
         def int bstart = min(max(int(tok.get(1, 0)), 0), line.len)
         def int bend = int(min(line.len, bstart + int(max(0, int(tok.get(2, 0))))))
         def int start = ascii ? bstart : int(cp_at.get(bstart, cp_len))
         def int end = ascii ? bend : int(cp_at.get(bend, cp_len))
         if start > cursor {
            def int xoff = _prefix_x(line, cursor)
            runs = runs.append([str.str_slice(line, cursor, start), syntax.TOK_TEXT, xoff])
         }
         def int seg_start = max(start, cursor)
         if end > seg_start {
            def int xoff = _prefix_x(line, seg_start)
            runs = runs.append([str.str_slice(line, seg_start, end), kind, xoff])
            cursor = end
         }
         i += 1
      }
      if cursor < cp_len {
         def int xoff = _prefix_x(line, cursor)
         runs = runs.append([str.str_slice(line, cursor, cp_len), syntax.TOK_TEXT, xoff])
      }
   }
   _editor_get("syntax_run_cache")[key] = borrow(runs)
   forget(runs)
   _editor_get("syntax_run_cache").get(key, [])
}

fn _append_syntax_flat_run(list flat, str text, f64 x, int kind) list {
   if text.len <= 0 { return flat }
   flat = flat.append(text)
   flat = flat.append(x)
   flat = flat.append(kind)
   flat
}

fn _syntax_rel_runs(str filename, str line, int li) list {
   if int(_editor_get("syntax_cache_rev")) != int(_editor_get("content_rev")) {
      _editor_values["syntax_cache_rev"] = int(_editor_get("content_rev"))
      _editor_values["syntax_run_cache"] = borrow(dict(256))
      _editor_values["syntax_flat_cache"] = borrow(dict(256))
   }
   def key = _syntax_key(filename, li, line)
   if _editor_get("syntax_flat_cache").contains(key) { return _editor_get("syntax_flat_cache").get(key, []) }
   def runs = _syntax_runs(filename, line, li)
   mut flat = []
   mut str pending_text = ""
   mut f64 pending_x = 0.0
   mut f64 pending_end = 0.0
   mut int pending_kind = -1
   mut i = 0
   while i < runs.len {
      def run = runs.get(i)
      def text = to_str(run.get(0, ""))
      if text.len > 0 {
         def xoff = float(run.get(2, 0.0))
         def int kind = int(run.get(1, syntax.TOK_TEXT))
         def width = _measure_ui(int(_editor_get("font_body")), text, float(text.len) * float(_editor_get("FONT_BODY_ADV")))
         def f64 gap = abs(xoff - pending_end)
         if pending_text.len > 0 && pending_kind == kind && gap <= 0.75 {
            pending_text = pending_text + text
            pending_end = max(pending_end, xoff + width)
         } else {
            flat = _append_syntax_flat_run(flat, pending_text, pending_x, pending_kind)
            pending_text = text
            pending_x = xoff
            pending_end = xoff + width
            pending_kind = kind
         }
      }
      i += 1
   }
   flat = _append_syntax_flat_run(flat, pending_text, pending_x, pending_kind)
   _editor_get("syntax_flat_cache")[key] = borrow(flat)
   forget(flat)
   _editor_get("syntax_flat_cache").get(key, [])
}

fn _append_plain_run(list out, str line, f64 x, f64 y) list {
   if line.len <= 0 { return out }
   out = out.append(line)
   out = out.append(x)
   out = out.append(y)
   out = out.append(syntax.TOK_TEXT)
   out
}

fn _diff_buffer_name(str filename) bool {
   str.startswith(filename, "*git diff:") || str.startswith(filename, "*diff:")
}

fn _diff_line_color(str line) int {
   if str.startswith(line, "diff --git") { return 10001 }
   if str.startswith(line, "+++") || str.startswith(line, "---") { return 10001 }
   if str.startswith(line, "@@") { return 10002 }
   if str.startswith(line, "+") { return 10003 }
   if str.startswith(line, "-") { return 10004 }
   if str.startswith(line, ">") { return 10003 }
   if str.startswith(line, "<") { return 10004 }
   if str.startswith(line, "left:") || str.startswith(line, "right:") { return 10005 }
   10006
}

fn _body_run_color(int kind) any {
   if kind == 10001 { return C_CYAN }
   if kind == 10002 { return C_ACCENT }
   if kind == 10003 { return C_OK }
   if kind == 10004 { return C_WARN }
   if kind == 10005 { return C_ACCENT_2 }
   if kind == 10006 { return C_MUTED }
   if kind == 10007 { return C_MUTED }
   if kind == 10008 { return C_CYAN }
   if kind == 10009 { return C_ACCENT }
   if kind == 10010 { return C_ACCENT_2 }
   if kind == 10011 { return C_WARN }
   if kind == 10012 { return C_TYPE }
   if kind == 10013 { return C_FUNC }
   if kind == 10014 { return C_DIM }
   if kind == 10015 { return C_PROPERTY }
   _tok_color(kind)
}

fn _append_diff_run(list out, str line, f64 x, f64 y) list {
   if line.len <= 0 { return out }
   out = out.append(line)
   out = out.append(x)
   out = out.append(y)
   out = out.append(_diff_line_color(line))
   out
}

fn _append_text_run(list out, str text, f64 x, f64 y, int color) list {
   if text.len <= 0 { return out }
   out = out.append(text)
   out = out.append(x)
   out = out.append(y)
   out = out.append(color)
   out
}

fn _append_right_run(list out, int font, str text, f64 right_x, f64 y, int color) list {
   if text.len <= 0 { return out }
   def w = _measure_ui(font, text, widgets.text_w(font, text, 0, 0, 7.0))
   _append_text_run(out, text, right_x - w, y, color)
}

fn _append_center_run(list out, int font, str text, f64 cx, f64 y, int color) list {
   if text.len <= 0 { return out }
   def w = _measure_ui(font, text, 0.0)
   _append_text_run(out, text, cx - w * 0.5, y, color)
}

fn _append_highlight_runs(list out, str filename, str line, int li, f64 x, f64 y, bool highlight=true) list {
   if _diff_buffer_name(filename) { return _append_diff_run(out, line, x, y) }
   def hints = _inlays_for_line(li)
   if hints.len > 0 {
      mut result = out
      def runs = highlight ? _syntax_runs(filename, line, li) : [[line, syntax.TOK_TEXT, 0.0]]
      mut int col = 0
      mut f64 added = 0.0
      for run in runs {
         def text = to_str(run.get(0, ""))
         def int kind = int(run.get(1, syntax.TOK_TEXT))
         def int count = str.utf8_len(text)
         mut int c = 0
         while c < count {
            mut int next = count
            for hint in hints {
               def int at = _inlay_col(line, hint) - col
               if at >= c && at < next { next = at }
            }
            if next > c {
               result = result.append(str.str_slice(text, c, next)).append(x + _measure_prefix(line, col + c) + added).append(y).append(kind)
               c = next
            }
            if c >= count { break }
            for hint in hints {
               if _inlay_col(line, hint) == col + c {
                  def label = _inlay_label(hint)
                  _record_inlay_hit(hint, line, col + c, x, y, added)
                  result = result.append(label).append(x + _measure_prefix(line, col + c) + added).append(y).append(10006)
                  added += _inlay_width(hint)
               }
            }
            result = result.append(str.str_slice(text, c, c + 1)).append(x + _measure_prefix(line, col + c) + added).append(y).append(kind)
            c += 1
         }
         col += count
      }
      for hint in hints {
         if _inlay_col(line, hint) == col {
            def label = _inlay_label(hint)
            _record_inlay_hit(hint, line, col, x, y, added)
            result = result.append(label).append(x + _measure_prefix(line, col) + added).append(y).append(10006)
            added += _inlay_width(hint)
         }
      }
      return result
   }
   if !highlight { return _append_plain_run(out, line, x, y) }
   def runs = _syntax_rel_runs(filename, line, li)
   if runs.len == 0 { return _append_plain_run(out, line, x, y) }
   mut int i = 0
   while i + 2 < runs.len {
      out = out.append(to_str(runs.get(i, "")))
      out = out.append(x + float(runs.get(int(i + 1), 0)))
      out = out.append(y)
      out = out.append(int(runs.get(int(i + 2), syntax.TOK_TEXT)))
      i += 3
   }
   out
}

fn _draw_editor_body_runs(int font, list runs) int {
   ;; A syntax-colored viewport may contain hundreds of text fragments.
   ;; queue_text() makes a separate frame action and flush for every token,
   ;; multiplying packet allocations and GPU draw setup. Preserve the same
   ;; per-run colors and positions in one batched draw action instead.
   if runs.len < 4 { return 0 }
   def flat = _colored_editor_runs(runs)
   if flat.len == 0 { return 0 }
   ui_batch.queue_text_runs_flat_colors_shared(font, flat)
   1
}

fn _colored_editor_runs(list runs) list {
   mut flat = []
   mut int i = 0
   while i + 3 < runs.len {
      def str text = to_str(runs.get(i, ""))
      def f64 x = float(runs.get(int(i + 1), 0.0))
      def f64 y = float(runs.get(int(i + 2), 0.0))
      def int kind = int(runs.get(int(i + 3), syntax.TOK_TEXT))
      if text.len > 0 {
         flat = flat.append(text).append(x).append(y).append(_pack(_body_run_color(kind)))
      }
      i += 4
   }
   flat
}

fn _visible_runs_key(
   str filename,
   int scroll,
   int rows,
   f64 text_x,
   f64 y,
   f64 num_x,
   int draw_limit,
   bool show_numbers,
   bool big_file
) str {
   to_str(int(_editor_get("content_rev"))) + "\t" + filename + "\t" + to_str(scroll) + "\t" + to_str(rows) +
   "\t" + to_str(int(text_x * 10.0)) + "\t" + to_str(int(y * 10.0)) +
   "\t" + to_str(int(num_x * 10.0)) + "\t" + to_str(draw_limit) +
   "\t" + (show_numbers ? "1" : "0") + "\t" + (big_file ? "1" : "0")
}

fn _prepare_visible_runs(
   list lines,
   str filename,
   int scroll,
   int rows,
   f64 text_x,
   f64 y,
   f64 num_x,
   int draw_limit,
   bool show_numbers,
   bool big_file
) int {
   def key = [int(_editor_get("content_rev")), filename, scroll, rows, text_x, y, num_x, draw_limit, show_numbers, big_file]
   if key == _editor_get("visible_runs_cache_key") { return 0 }
   mut line_runs = []
   mut text_runs = []
   mut i = 0
   while i < rows && scroll + i < lines.len {
      def li = scroll + i
      def yy = _editor_row_y(y, i)
      def baseline_y = _editor_row_baseline_y(yy)
      def text_y = _row_text_y_from_baseline(int(_editor_get("font_body")), baseline_y, _line_h())
      def num_y = _row_text_y_from_baseline(int(_editor_get("font_small")), baseline_y, _line_h())
      def line = to_str(lines.get(li, ""))
      def draw_line = _draw_line_text(line, draw_limit)
      if show_numbers {
         line_runs = line_runs.append(to_str(li + 1))
         line_runs = line_runs.append(num_x)
         line_runs = line_runs.append(num_y)
      }
      text_runs = _append_highlight_runs(text_runs, filename, draw_line, li, text_x, text_y, _highlight_on(draw_line))
      i += 1
   }
   _editor_values["visible_runs_cache_key"] = key
   _editor_values["visible_line_runs_cache"] = borrow(line_runs)
   _editor_values["visible_text_runs_cache"] = borrow(text_runs)
   _editor_values["visible_color_runs_cache"] = borrow(_colored_editor_runs(text_runs))
   forget(line_runs)
   forget(text_runs)
   0
}

fn _syntax_runs_text(list runs) str {
   mut out = ""
   mut i = 0
   while i < runs.len {
      def run = runs.get(i, [])
      if is_list(run) { out = out + to_str(run.get(0, "")) }
      i += 1
   }
   out
}

fn _measure_prefix(str line, int col) f64 {
   if int(_editor_get("width_cache_rev")) != int(_editor_get("content_rev")) {
      _editor_values["width_cache_rev"] = int(_editor_get("content_rev"))
      _editor_values["width_cache"] = borrow(dict(512))
   }
   def int n = int(min(max(col, 0), line.len))
   if n <= 0 { return 0.0 }
   def key = to_str(n) + ":" + line
   if _editor_get("width_cache").contains(key) { return float(_editor_get("width_cache").get(key, 0.0)) }
   def w = float(_prefix_x(line, n))
   _editor_get("width_cache")[key] = w
   w
}

fn _inlays_for_line(int li) list {
   if _current_path().len == 0 || _current_path() != to_str(_editor_values.get("inlay_path", "")) { return [] }
   _editor_values.get("inlay_lines", dict(0)).get(to_str(li), [])
}

fn _inlay_label(dict hint) str {
   (bool(hint.get("padding_left", false)) ? " " : "") + to_str(hint.get("label", "")) + (bool(hint.get("padding_right", false)) ? " " : "")
}

fn _inlay_col(str line, dict hint) int {
   def int col = int(hint.get("col", -1))
   if col < 0 || col > lsp.lsp_col(_lsp(), line, str.utf8_len(line)) { return -1 }
   lsp.editor_col(_lsp(), line, col)
}

fn _inlay_width(dict hint) f64 {
   def label = _inlay_label(hint)
   _measure_ui(int(_editor_get("font_body")), label, float(str.utf8_len(label)) * float(_editor_get("FONT_BODY_ADV")))
}

fn _record_inlay_hit(dict hint, str line, int col, f64 x, f64 y, f64 added) any {
   def parts = hint.get("parts", [])
   def label_x = x + _measure_prefix(line, col) + added
   def padding = _measure_ui(int(_editor_get("font_body")), " ", float(_editor_get("FONT_BODY_ADV")))
   mut f64 at = label_x
   if bool(hint.get("padding_left", false)) { at += padding }
   if parts.len <= 0 {
      _editor_values["inlay_hit_rects"] = _editor_get("inlay_hit_rects").append([label_x, y, _inlay_width(hint), float(_line_h()), hint, dict(0)])
      return 0
   }
   for part in parts {
      def value = to_str(part.get("value", ""))
      def width = _measure_ui(int(_editor_get("font_body")), value, float(str.utf8_len(value)) * float(_editor_get("FONT_BODY_ADV")))
      _editor_values["inlay_hit_rects"] = _editor_get("inlay_hit_rects").append([at, y, width, float(_line_h()), hint, part])
      at += width
   }
   0
}

fn _inlay_hit_at(f64 x, f64 y) list {
   def hits = _editor_get("inlay_hit_rects")
   mut int i = hits.len - 1
   while i >= 0 {
      def hit = hits.get(i, [])
      if hit.len >= 6 && widgets.hit(x, y, float(hit.get(0, 0.0)), float(hit.get(1, 0.0)), float(hit.get(2, 0.0)), float(hit.get(3, 0.0))) { return hit }
      i -= 1
   }
   []
}

fn _draw_inlay_tooltip(dict lay) int {
   def p = window.mouse_pos(_editor_get("win"))
   def hit = _inlay_hit_at(float(p.get(0, 0.0)), float(p.get(1, 0.0)))
   if hit.len < 6 {
      _editor_values["inlay_hover_key"] = ""
      _editor_values["inlay_hover_frames"] = 0
      return 0
   }
   def hint = hit.get(4, dict(0))
   def part = hit.get(5, dict(0))
   mut tip = to_str(part.get("tooltip", hint.get("tooltip", "")))
   if tip.len <= 0 { return 0 }
   def key = to_str(hint.get("line", -1)) + ":" + to_str(hint.get("col", -1)) + ":" + to_str(hit.get(0, 0.0))
   if key == to_str(_editor_get("inlay_hover_key")) {
      _editor_values["inlay_hover_frames"] = int(_editor_get("inlay_hover_frames")) + 1
   } else {
      _editor_values["inlay_hover_key"] = key
      _editor_values["inlay_hover_frames"] = 1
   }
   if int(_editor_get("inlay_hover_frames")) < 18 { return 0 }
   def font = int(_editor_get("font_small"))
   def sw = _layout_sw(lay)
   def sh = _layout_sh(lay)
   def f64 width = float(min(max(_measure_ui(font, tip, 0.0) + 14.0, 72.0), max(72.0, sw - 16.0)))
   def height = float(_line_h()) + 8.0
   def f64 tx = float(min(max(float(p.get(0, 0.0)) + 14.0, 8.0), max(8.0, sw - width - 8.0)))
   def f64 ty = float(min(max(float(p.get(1, 0.0)) + 18.0, 8.0), max(8.0, sh - height - 8.0)))
   _fill_rect(tx, ty, width, height, C_RAIL)
   _stroke_rect(tx, ty, width, height, C_LINE_2, 1.0)
   _text(font, tip, tx + 7.0, ty + 5.0, C_TEXT)
   1
}

fn _activate_inlay_hit(list hit) bool {
   if hit.len < 6 { return false }
   def hint = hit.get(4, dict(0))
   def part = hit.get(5, dict(0))
   def edits = hint.get("text_edits", [])
   if edits.len > 0 { _lsp_apply_current(edits, "inlay hint") return true }
   def command = part.get("command", dict(0))
   if is_dict(command) && to_str(command.get("command", "")).len > 0 {
      _editor_values["lsp_state"] = lsp.execute_command(_lsp(), to_str(command.get("command", "")), command.get("arguments", []))
      return true
   }
   false
}

fn _visual_prefix(str line, int li, int col) f64 {
   mut f64 x = _measure_prefix(line, col)
   for hint in _inlays_for_line(li) {
      def int at = _inlay_col(line, hint)
      if at >= 0 && at <= col { x += _inlay_width(hint) }
   }
   x
}

fn _visual_col_at(str line, int li, f64 target) int {
   def hints = _inlays_for_line(li)
   if hints.len == 0 { return ed.col_at(int(_editor_get("font_body")), line, target, 0.0) }
   if target <= 0.0 { return 0 }
   def int length = str.utf8_len(line)
   mut int col = 0
   while col <= length {
      def f64 end = _visual_prefix(line, li, col)
      mut f64 hint_width = 0.0
      for hint in hints { if _inlay_col(line, hint) == col { hint_width += _inlay_width(hint) } }
      if hint_width > 0.0 && target >= end - hint_width && target <= end { return col }
      if col == length { return length }
      def f64 next = _visual_prefix(line, li, col + 1)
      mut f64 next_hints = 0.0
      for hint in hints { if _inlay_col(line, hint) == col + 1 { next_hints += _inlay_width(hint) } }
      if target < (end + next - next_hints) * 0.5 { return col }
      col += 1
   }
   length
}

fn _hex_color(str hex) any {
   hex.len >= 7 ? gfx.color_hex(hex) : C_ACCENT
}

fn _color_picker_open() int {
   def hit = colorpicker.at_cursor(ed.current_lines(_editor_get("st")), int(_editor_get("st").get("cursor_line", 0)), int(_editor_get("st").get("cursor_col", 0)))
   if !is_dict(hit) || hit.len <= 0 {
      _editor_values["color_state"] = colorpicker.dismiss(_editor_get("color_state"))
      _status("no hex color")
      return 0
   }
   _editor_values["color_state"] = colorpicker.open(_editor_get("color_state"), hit)
   gui.reset_window_scroll("ed_color")
   _status(to_str(hit.get("hex", "")) + " " + colorpicker.rgb_label(to_str(hit.get("hex", ""))))
   0
}

fn _draw_color_swatches_visible(list lines, list view, int start, int rows, f64 text_x, f64 y, int draw_limit) int {
   ;; Scan the rendered viewport only; the old call searched every remaining
   ;; line below scroll on *every frame*, even when no swatches were visible.
   mut int sr = 0
   while sr < rows && start + sr < view.len {
      def int li = int(view.get(start + sr, -1))
      if li < 0 || li >= lines.len { break }
      ;; Most source lines have no hex literal; avoid a swatch scan and
      ;; temporary allocations altogether in that common case.
      if str.find(to_str(lines.get(li, "")), "#") < 0 { sr += 1 continue }
      def swatches = colorpicker.swatches_visible(lines, li, 1, draw_limit)
      mut i = 0
      while i < swatches.len {
         def hit = swatches.get(i, {})
         def line = _draw_line_text(to_str(lines.get(li, "")), draw_limit)
         def int start = int(min(max(int(hit.get("start", 0)), 0), line.len))
         def int stop = int(min(max(int(hit.get("end", start)), start), line.len))
         def hex = to_str(hit.get("hex", ""))
         if hex.len >= 7 && stop > start {
            def f64 yy = _editor_row_y(y, sr)
            def f64 sx = text_x + _visual_prefix(line, li, start)
            def f64 ex = text_x + _visual_prefix(line, li, stop)
            def col = _hex_color(hex)
            _fill_rect(sx, yy + float(_line_h()) - 4.0, max(12.0, ex - sx), 2.0, gfx.color_alpha(col, 0.85))
            _fill_rect(sx - 13.0, yy + 3.0, 8.0, 8.0, col)
            _stroke_rect(sx - 13.0, yy + 3.0, 8.0, 8.0, C_LINE_2, 1.0)
         }
         i += 1
      }
      sr += 1
   }
   0
}

fn _draw_color_picker(dict lay, f64 sw, f64 sh) int {
   ;; The hex literal under the cursor, edited with the toolkit's picker; a
   ;; change is written back into the buffer as the same literal.
   if !colorpicker.is_open(_editor_get("color_state")) { return 0 }
   def hex = colorpicker.hex(_editor_get("color_state"))
   if hex.len < 7 { return 0 }
   def row = colorpicker.line(_editor_get("color_state"))
   def scroll = int(_editor_get("st").get("scroll", 0))
   def x0 = float(lay.get("edit_x", 0.0))
   def y0 = float(lay.get("edit_y", 0.0))
   def rows = _code_visible_rows(float(lay.get("edit_h", 0.0)))
   def bool alpha = hex.len == 9
   def avail_h = max(0.0,sh-float(lay.get("status_h",_status_h())))
   def f64 w = float(min(330.0*gui.scale(), max(1.0, sw - 16.0)))
   def f64 h = float(min((alpha ? 520.0 : 490.0)*gui.scale(), max(1.0, avail_h - 16.0)))
   mut fit0 = _fit_rect(x0 + 42.0, y0 + 40.0, w, h, sw, avail_h, 8.0)
   if row >= scroll && row < scroll + rows {
      def line = to_str(ed.current_lines(_editor_get("st")).get(row, ""))
      def f64 row_y = float(_editor_row_y(y0, row - scroll))
      fit0 = _fit_rect(_line_text_x(lay) + _visual_prefix(line, row, colorpicker.start(_editor_get("color_state"))) + 18.0, row_y + float(_line_h()) + 2.0, w, h, sw, avail_h, 8.0)
   }
   _gui_overlay_window("ed_color", float(fit0[0]), float(fit0[1]), float(fit0[2]), float(fit0[3]))
   gui.text_colored(hex + (alpha ? "   RGBA" : "   RGB"), "text")
   def list rgba = colorpicker.rgba(hex)
   def list picked = gui.color_picker4("ed_color_pick", "", rgba, {"show_alpha":alpha})
   gui.text_colored("Esc closes; edits write back to the buffer", "text_dim")
   gui.end_window()
   def str next_hex = colorpicker.rgba_hex(picked,alpha)
   if str.lower(next_hex) != str.lower(hex) { _color_picker_write(next_hex) }
   0
}

fn _color_picker_write(str hex) int {
   def cs = _editor_get("color_state")
   def int li = colorpicker.line(cs)
   def int a = colorpicker.start(cs)
   def int b = colorpicker.end(cs)
   def lines = ed.current_lines(_editor_get("st"))
   if li < 0 || li >= lines.len { return 0 }
   def line = to_str(lines.get(li, ""))
   if a < 0 || b > line.len || b <= a { return 0 }
   _editor_values["hist"] = history.push(_editor_get("hist"), _editor_get("st"))
   mut out = lines
   out[li] = str.str_slice(line, 0, a) + hex + str.str_slice(line, b, line.len)
   _editor_values["st"] = ed.set_lines(_editor_get("st"), out)
   _touch_content()
   def hit = colorpicker.at_cursor(out, li, a)
   if is_dict(hit) && hit.len > 0 { _editor_values["color_state"] = colorpicker.open(cs, hit) }
   _status(hex + " " + colorpicker.rgb_label(hex))
   0
}

fn _draw_selection_for_line(str line, int li, f64 text_x, f64 y, list r) int {
   if r.len < 4 { return 0 }
   def sl = int(r.get(0, 0))
   def sc = int(r.get(1, 0))
   def el = int(r.get(2, 0))
   def ec = int(r.get(3, 0))
   if li < sl || li > el { return 0 }
   def a = li == sl ? sc : 0
   def b = li == el ? ec : line.len
   if b <= a { return 0 }
   def sx = text_x + _visual_prefix(line, li, a)
   def ex = text_x + _visual_prefix(line, li, b)
   _fill_rect(sx, y - 2.0, max(4.0, ex - sx), _line_h(), C_SELECT)
   0
}

fn _draw_find_visible(list lines, list view, int start, int rows, f64 text_x, f64 y) int {
   if !find.is_open(_editor_get("find_state")) || find.count(_editor_get("find_state")) <= 0 { return 0 }
   def rs = find.results(_editor_get("find_state"))
   def active_idx = find.index(_editor_get("find_state"))
   if start >= view.len || rows <= 0 { return 0 }
   ;; Find results are sorted by document row. Skip matches before the
   ;; viewport in O(log N), then stop once rows pass its last visible line.
   def first_row = int(view.get(start, 0))
   def last_row = int(view.get(min(view.len - 1, start + rows - 1), first_row))
   mut int lo = 0
   mut int hi = rs.len
   while lo < hi {
      def int mid = (lo + hi) / 2
      if int(rs.get(mid, dict(0)).get("line", -1)) < first_row { lo = mid + 1 }
      else { hi = mid }
   }
   mut i = lo
   while i < rs.len {
      def r = rs.get(i)
      def row = int(r.get("line", -1))
      if row > last_row { break }
      def int sr = _fold_visible_index(view, row) - start
      if sr >= 0 && sr < rows && row < lines.len {
         def line = to_str(lines.get(row, ""))
         def int a = int(min(max(int(r.get("start", 0)), 0), line.len))
         def int b = int(min(max(int(r.get("end", a)), a), line.len))
         if b > a {
            def f64 yy = float(_editor_row_y(y, sr))
            def sx = text_x + _visual_prefix(line, row, a)
            def ex = text_x + _visual_prefix(line, row, b)
            def span = max(4.0, ex - sx)
            if i == active_idx { _fill_rect(sx, yy - 2.0, span, float(_line_h()), C_MATCH) }
            _fill_rect(sx, yy + float(_line_h()) - 4.0, span, i == active_idx ? 2.0 : 1.0, i == active_idx ? C_WARN : C_CYAN)
         }
      }
      i += 1
   }
   0
}

fn _draw_inspector_performance() {
   def z=gui.scale()
   gui.text_colored("FRAME PACING", "accent")
   gui.layout_row([0.0,0.0],6.0*z)
   gui.stat_card("fps","FPS",to_str(int(_editor_get("perf_pacing_fps"))),"Rolling frame intervals",0.0,76.0*z)
   gui.stat_card("p95","P95",_perf_ms_label(float(_editor_get("perf_p95_ms")))+" ms","95th percentile",0.0,76.0*z)
   gui.property_row("interval","Frame average / max",_perf_ms_label(float(_editor_get("perf_avg_ms")))+" / "+_perf_ms_label(float(_editor_get("perf_worst_ms")))+" ms")
   gui.property_row("spikes","Spikes >33 ms",to_str(int(_editor_get("perf_hitches")))+" / "+to_str(_editor_get("perf_samples").len)+" frames")
   gui.property_row("p99","P99 interval",_perf_ms_label(float(_editor_get("perf_p99_ms")))+" ms")
   gui.separator()
   gui.text_colored("HEAP COLLECTOR", "accent")
   gui.property_row("gc_collections","Collections / freed bytes",to_str(int(_editor_get("perf_gc_collections")))+" / "+to_str(int(_editor_get("perf_gc_freed_bytes"))))
   gui.property_row("gc_pause","Last / longest pause",to_str(int(_editor_get("perf_gc_last_pause_us")))+" / "+to_str(int(_editor_get("perf_gc_longest_pause_us")))+" µs")
   gui.property_row("gc_hitches","Hitch intervals matched to GC",to_str(int(_editor_get("perf_gc_hitch_matches"))))
   def r=gui.grid_canvas("pacing","Recent intervals · 50 ms scale",0.0,96.0*z,24.0*z,4)
   def history=_editor_get("perf_samples")
   def int n=int(min(70,history.len))
   def x=float(r[0])+6.0,y=float(r[1])+22.0,w=max(1.0,float(r[2])-12.0),h=max(1.0,float(r[3])-28.0)
   def stride=w/70.0
   def slot=int(_editor_get("perf_next_slot"))
   gui.push_clip_rect(r)
   for i in range(n) {
      def j=history.len>=PERF_HISTORY_LIMIT ? (slot+history.len-n+i)%history.len : history.len-n+i
      def ms=float(history.get(j,0.0))
      def bh=min(h,max(1.0,h*ms/50.0))
      gui.paint_rect(x+float(i)*stride,y+h-bh,max(1.0,stride-1.0),bh,gui.theme_color(ms>33.3 ? "warn" : "accent"))
   }
   gui.pop_clip_rect()
   gui.separator()
   gui.text_colored("CPU STAGES", "accent")
   for row in [["Update","perf_update_ms"],["Input","perf_events_ms"],["Draw","perf_draw_ms"],["Submit / wait","perf_submit_ms"],["Top bar","perf_top_ms"],["Sidebar","perf_rail_ms"],["Editor","perf_editor_ms"],["Status","perf_status_ms"]] {
      gui.property_row(row[1],row[0],_perf_ms_label(float(_editor_get(to_str(row[1]))))+" ms")
   }
}

fn _inspector_rect(dict lay,f64 sw,f64 sh) list {
   chrome.slide_right(inspector.panel_rect(sw,sh,float(lay.get("top",0.0))),sw,_inspector_motion)
}

fn _draw_inspector(dict lay,f64 sw,f64 sh) int {
   if _inspector_motion<=0.0 { return 0 }
   def r=_inspector_rect(lay,sw,sh)
   def interactive=bool(_editor_get("perf_visible")) && !_inspector_moving()
   gui.begin_disabled(!interactive)
   defer { gui.end_disabled() }
   gui.push_clip_rect(0.0,0.0,sw,sh)
   defer { gui.pop_clip_rect() }
   if !gui.begin_window("ed_inspector","",float(r[0]),float(r[1]),float(r[2]),float(r[3]),{"titlebar":false,"resizable":false,"movable":false,"collapsible":false,"closable":false,"pinned":true,"scrollable":false}) { return 0 }
   def z=gui.scale()
   gui.layout_row([0.0,28.0*z],6.0*z)
   gui.text_colored("INSPECTOR", "accent")
   def close=gui.button("inspector_close","×",0.0,24.0*z)
   def tab=int(_editor_get("inspector_tab"))
   def next=gui.tab_strip("inspector_tabs",["Performance","Display"],tab,0.0,30.0*z)
   gui.text_colored("Ctrl+Tab switches tabs · Esc closes", "text_dim")
   gui.separator()
   mut str action=""
   if tab==1 {
      display_frames.draw(_editor_get("inspector_display"),_editor_get("win"),int(_editor_get("st").get("fps",0)),sw,sh)
   } else {
      def h=max(1.0,gui.remaining_h())
      def reveal=bool(_editor_get("inspector_info_reveal"))
      if reveal { gui.scroll_area_ensure_visible("perf_content",0.0,1.0,h) }
      if gui.begin_scroll_area("perf_content",0.0,h) {
         def show_info=gui.collapsing_header("document_info","Document information",false,nil,reveal)
         _editor_values["inspector_info_reveal"]=false
         if show_info {
            ;; Content bytes are cached by revision, not rebuilt each frame.
            ;; Context rows remain live when the user edits outside the panel.
            def rows=_buffer_info_rows()
            for row in rows {
               def label=to_str(row.get(0,"")),detail=to_str(row.get(3,"")),shortcut=to_str(row.get(2,""))
               def id=to_str(row.get(1,"")),cmd_id=to_str(row.get(5,""))
               def desc=shortcut!="" ? shortcut+" · "+detail : detail
               if gui.selectable(id,label,false,gui.remaining_w(),40.0*z,desc,-1,true) {
                  if cmd_id!="" && cmd_id!="toggle-perf" { action=cmd_id } else { _status(detail) }
               }
            }
            gui.separator()
         }
         _draw_inspector_performance()
      }
      gui.end_scroll_area()
   }
   gui.end_window()
   if !interactive { return 0 }
   if close { return _inspector_close() }
   if next!=tab { return _inspector_switch(next) }
   if action!="" {
      _inspector_close()
      return _run_command(action)
   }
   0
}

fn _inspector_event(dict lay,int typ,any data) bool {
   def visible=bool(_editor_get("perf_visible"))
   if (!visible && _inspector_motion<=0.0) || _gui_overlay_open() || prompt.rename_is_open(_editor_get("rename_state")) { return false }
   if typ==window.EVENT_FOCUS_OUT { _editor_values["inspector_focus"]=false return false }
   if (typ==window.EVENT_MOUSE_BUTTON_PRESSED || typ==window.EVENT_MOUSE_SCROLL) && is_dict(data) {
      def r=_inspector_rect(lay,_layout_sw(lay),_layout_sh(lay))
      if inspector.hit(r,float(data.get("x",-1.0)),float(data.get("y",-1.0))) {
         if visible && !_inspector_moving() {
            if typ==window.EVENT_MOUSE_BUTTON_PRESSED { _editor_values["inspector_focus"]=true }
            _gui_feed_mouse(typ,data)
         }
         return true
      }
      if typ!=window.EVENT_MOUSE_BUTTON_PRESSED || !visible { return false }
      ;; Display controls own focus; the profiler can stay open while editing.
      if int(_editor_get("inspector_tab"))!=0 { _inspector_close() }
      else { _editor_values["inspector_focus"]=false gui.clear_focus(true) }
      return false
   }
   if !visible { return false }
   if !bool(_editor_get("inspector_focus")) { return false }
   if typ==window.EVENT_KEY_PRESSED && is_dict(data) {
      if _is_escape_key(data) { _inspector_close() return true }
      if _ctrl(data) && _alt(data) && window.event_key_is(data,key.KEY_P) { _perf_toggle() return true }
      if _ctrl(data) && window.event_key_is(data,key.KEY_TAB) {
         _inspector_switch(inspector.next_tab(int(_editor_get("inspector_tab")),_shift(data) ? -1 : 1))
         return true
      }
      if int(_editor_get("inspector_tab"))==1 && !_ctrl(data) && !_alt(data) {
         def k=int(data.get("key",0))
         if [key.KEY_F,key.KEY_B,key.KEY_R,key.KEY_C,key.KEY_M,key.KEY_T,key.KEY_H,key.KEY_N,key.KEY_V].contains(k) {
            if int(data.get("action",1))!=ACTION_REPEAT { _editor_get("inspector_display")["pending_key"]=k }
            return true
         }
      }
      _gui_feed_mouse(typ,data)
      return true
   }
   if typ==window.EVENT_KEY_CHAR || typ==key.EVENT_KEY_CHAR_MODS || typ==window.EVENT_TEXT_PREEDIT || typ==window.EVENT_TEXT_DELETE_SURROUNDING { return true }
   if typ==window.EVENT_KEY_RELEASED { _gui_feed_mouse(typ,data) return true }
   false
}

fn _inspector_poll() {
   def state=_editor_get("inspector_display")
   def switch_to=to_str(state.get("pending_backend",""))
   if switch_to=="gl" || switch_to=="vk" {
      state["pending_backend"]=""
      if _quit_dirty()>0 {
         state["renderer_error"]="Save your changes before restarting."
      } else {
         def resume=!!_render_thread_handle
         if resume { _editor_render_stop() }
         if !relaunch.with_backend(switch_to) { state["renderer_error"]="Could not restart the editor." }
         if resume { _start_render_worker() }
      }
      _request_full_redraw(2)
   }
   def k=int(state.get("pending_key",0))
   if k!=0 {
      state["pending_key"]=0
      ;; OpenGL swap interval and window transitions run with the context
      ;; on the application thread, not concurrently with render submission.
      def resume=!!_render_thread_handle
      if resume { _editor_render_stop() }
      display_frames.shortcut(state,_editor_get("win"),k)
      if resume { _start_render_worker() }
      _request_full_redraw(2)
   }
   display_frames.poll(state,_editor_get("win"),bool(_editor_get("perf_visible")) && int(_editor_get("inspector_tab"))==1)
}

fn _draw_minimap(dict lay, int rows, int start, int total) int {
   if total <= rows { return 0 }
   def x = float(lay.get("edit_x", 0.0)) + float(lay.get("edit_w", 0.0)) - 10.0
   def y = float(lay.get("edit_y", 0.0)) + 10.0
   def f64 h = float(lay.get("edit_h", 0.0)) - 20.0
   def f64 thumb_h = max(18.0, h * float(rows) / float(total))
   def int max_start = max(1, total - rows)
   def f64 thumb_y = y + (h - thumb_h) * float(start) / float(max_start)
   _fill_rect(x, y, 3.0, h, gfx.color_alpha(C_LINE, 0.65))
   _fill_rect(x - 1.0, thumb_y, 5.0, thumb_h, gfx.color_alpha(C_ACCENT, 0.78))
   0
}

fn _outline_visible(f64 h) int {
   max(0, int((h - float(_ui_px(SECTION_H))) / float(_ui_px(outline.ROW_H))))
}

fn _outline_clamp(int scroll, int total, int visible) int {
   min(max(0, scroll), max(0, total - visible))
}

fn _rail_tree_height(f64 body_h, int tree_rows, int outline_rows) f64 {
   ;; Files has its own independent scroll and navigation controls. Keep
   ;; enough vertical room for them even for an empty folder.
   def avail=max(1.0,body_h-1.0)
   def outline_height=min(avail*0.32,max(40.0,float(_ui_px(SECTION_H))+float(max(1,outline_rows))*float(_ui_px(outline.ROW_H))))
   max(1.0,avail-outline_height)
}

fn _top_tab_hit(dict lay, f64 mx, f64 my) dict {
   def top_h = float(lay.get("top", 0.0))
   def st = _editor_get("st")
   if !bool(st.get("show_titlebar", true)) || top_h <= 1.0 || my < 0.0 || my >= top_h { return _tab_hit_result("", -1, true) }
   _tab_row_hit(mx - _ui_px(6.0), float(_top_toolbar(lay)["tab_w"]), st.get("buffers", []).len, int(st.get("active", 0)), false)
}

fn _select_top_tab(int idx) int {
   if _sidebar_busy() { _status("Finish the file operation first") return 0 }
   def host=_sidebar_host()
   if host.len>0 { _=files_workspace.sidebar_close_detail(host) }
   def bs = _editor_get("st").get("buffers", [])
   if idx < 0 || idx >= bs.len { return 0 }
   _clear_pending_destructive_prompts()
   if idx != int(_editor_get("st").get("active", 0)) { _nav_push_current() }
   _editor_values["st"] = ed.select_buffer(_editor_get("st"), idx)
   _buffer_changed(true)
   _nav_record_current()
   _set_focus("editor", false)
   0
}

fn _close_top_tab(int idx) int {
   def bs = _editor_get("st").get("buffers", [])
   if idx < 0 || idx >= bs.len { return 0 }
   def previous = int(_editor_get("st").get("active", 0))
   _editor_values["st"] = ed.select_buffer(_editor_get("st"), idx)
   _kill_buffer()
   if previous != idx && _editor_get("st").get("buffers", []).len < bs.len {
      _editor_values["st"] = ed.select_buffer(_editor_get("st"), previous > idx ? previous - 1 : previous)
      _buffer_changed(true)
      _nav_record_current()
   }
   _set_focus("editor", false)
   0
}

fn _draw_tab_arrows(f64 x, f64 y, f64 h, int first, int end, int count, f64 mx, f64 my) {
   def iy = _center_y(y, h, _ui_px(16.0))
   if my >= y && my < y + h && mx >= x && mx < x + _ui_px(48.0) {
      if mx < x + _ui_px(24.0) && first > 0 { _fill_rect(x, y, _ui_px(24.0), h, C_LINE_2) }
      if mx >= x + _ui_px(24.0) && end < count { _fill_rect(x + _ui_px(24.0), y, _ui_px(24.0), h, C_LINE_2) }
   }
   if first > 0 { _draw_icon("shot_prev", x + _ui_px(4.0), iy, _ui_px(16.0)) }
   if end < count { _draw_icon("shot_next", x + _ui_px(28.0), iy, _ui_px(16.0)) }
}

fn _draw_top(dict lay, f64 mx, f64 my) int {
   def sw = _layout_sw(lay)
   def top_h = float(lay.get("top", _ui_px(32.0)))
   if top_h <= 1.0 { return 0 }
   _fill_rect(0.0, 0.0, sw, top_h, C_RAIL)
   _fill_rect(0.0, top_h - 1.0, sw, 1.0, C_LINE)
   def st = _editor_get("st")
   def bs = st.get("buffers", [])
   def active = int(st.get("active", 0))
   def toolbar=_top_toolbar(lay)
   def width=float(toolbar["tab_w"])
   def strip=_tab_strip(false,width,bs.len,active)
   def visible=int(strip["visible"]),first=int(strip["first"])
   def font = int(_editor_get("font_modeline"))
   def text_y = _text_center_y_for(font, 0.0, top_h - 1.0)
   def icon_y = _center_y(0.0, top_h - 1.0, _ui_px(16.0))
   def bool my_in = my >= 0.0 && my < top_h
   mut runs = []
   mut i = 0
   while i < visible {
      def tab=strip["tabs"][i]
      def b=bs.get(int(tab[0]),{})
      def x=_ui_px(6.0)+float(tab[1]),right=_ui_px(6.0)+float(tab[2])
      def on = first + i == active
      def hot = my_in && mx >= x && mx < right
      if on || hot { _fill_rect(x, 0.0, right - x, top_h - 1.0, on ? C_LINE_2 : C_PANE_2) }
      if on { _fill_rect(x, top_h - _ui_px(2.0), right - x, _ui_px(2.0), C_ACCENT) }
      _draw_icon(_editor_file_icon(b), x + _ui_px(7.0), icon_y, _ui_px(16.0), on ? C_ACCENT : C_MUTED)
      def close = float(tab[3])<float(tab[2])
      def label = _modeline_text(documents.label(b))
      def label_w = right - x - (right - x >= _ui_px(60.0) ? _ui_px(52.0) : _ui_px(32.0))
      runs = _append_text_run(runs, _fit_file_tab(font, label, label_w), x + _ui_px(28.0), text_y, on || hot ? U_TEXT : U_MUTED)
      if close { _draw_icon("close", right - _ui_px(19.0), icon_y, _ui_px(16.0)) }
      i += 1
   }
   if strip["overflow"] { _draw_tab_arrows(_ui_px(6.0)+float(strip["arrow_x"]),0.0,top_h,first,first+visible,bs.len,mx,my) }
   for row in toolbar["rows"] {
      def id=to_str(row[0]),left=float(row[1]),right=float(row[2])
      def edge=right-left
      if edge<1.0 { continue }
      def on=_toolbar_selected(id)
      def hot = my_in && mx >= left && mx < right
      _fill_rect(left,0.0,edge,top_h-1.0,on || hot ? C_LINE_2 : C_PANE_2)
      def size=min(_ui_px(16.0),max(1.0,edge-_ui_px(4.0)))
      def named=id=="scene" && edge>_ui_px(32.0)
      _draw_icon(_toolbar_icon(id),left+(named ? _ui_px(8.0) : (edge-size)*0.5),_center_y(0.0,top_h-1.0,size),size,on || named ? C_ACCENT : C_TEXT)
      if named {
         runs=_append_text_run(runs,_fit_file_tab(font,toolbar["scene_label"],edge-_ui_px(36.0)),left+_ui_px(28.0),text_y,U_TEXT)
      }
      if on { _fill_rect(left,top_h-_ui_px(2.0),edge,_ui_px(2.0),C_ACCENT) }
   }
   _flush_rects()
   if runs.len > 0 { ui_batch.queue_text_runs_flat_colors(font, runs) }
   0
}

fn _queue_git_badge(list runs, str code, f64 right_x, f64 y) list {
   def label = project.status_label(code)
   if label.len <= 0 { return runs }
   def col = _git_color(code)
   _fill_rect(right_x - 18.0, y + 3.0, 14.0, 14.0, gfx.color_alpha(col, 0.18))
   _stroke_rect(right_x - 18.0, y + 3.0, 14.0, 14.0, col, 1.0)
   _append_center_run(runs, int(_editor_get("font_small")), label, right_x - 11.0, y + 4.0, _pack(col))
}

fn _draw_section_title(str icon, str title, f64 x, f64 y, f64 w, str right="") int {
   _fill_rect(x, y, w, _ui_px(SECTION_H), C_PANE_2)
   def icon_y = _center_y(y, _ui_px(SECTION_H), 15.0)
   def text_y = _row_text_y(int(_editor_get("font_small")), y, _ui_px(SECTION_H))
   _draw_icon(icon, x + 8.0, icon_y, 15.0, C_MUTED)
   mut runs = []
   def int font = int(_editor_get("font_small"))
   def tail = _fit_chrome_text(font, right, max(0.0, w * 0.40 - 8.0))
   def f64 tail_w = _measure_ui(font, tail, 0.0)
   runs = _append_text_run(runs, _fit_chrome_text(font, title, w - 46.0 - tail_w), x + 30.0, text_y, U_MUTED)
   if tail.len > 0 { runs = _append_right_run(runs, font, tail, x + w - 8.0, text_y, U_MUTED) }
   _flush_rects()
   if runs.len > 0 { ui_batch.queue_text_runs_flat_colors(int(_editor_get("font_small")), runs) }
   0
}

fn _normalize_rail_tab(str tab) str {
   if tab=="timeline" || tab=="git" { return tab }
   "files"
}

fn _rail_tab() str { _normalize_rail_tab(to_str(_editor_get("st").get("rail_tab","files"))) }

fn _select_rail_tab(str requested) int {
   def str tab=_normalize_rail_tab(requested)
   if tab != to_str(_editor_get("st").get("rail_tab","files")) {
      _editor_get("st")["rail_tab"] = tab
      _request_full_redraw(3)
      if tab == "git" { _ensure_project_git() }
   }
   gui.clear_focus(true)
   _set_focus(tab=="files" && _sidebar_visible() ? "files" : "project", false)
}

fn _handle_tab_key(any data) bool {
   if int(data.get("mods", data.get("mod", 0))) != key.MOD_CONTROL ||
   _gui_overlay_open() || prompt.rename_is_open(_editor_get("rename_state")) ||
   chord.pending(_editor_get("chord_state")) { return false }
   def prev = window.event_key_is(data, key.KEY_PAGE_UP)
   if !prev && !window.event_key_is(data, key.KEY_PAGE_DOWN) { return false }
   def pane = to_str(_editor_get("st").get("focus", "editor"))
   def step = prev ? -1 : 1
   if pane == "terminal" && _terminal_open() {
      _run_command(prev ? "terminal-prev" : "terminal-next")
   } elif pane == "project" && bool(_editor_get("st").get("show_hierarchy", true)) {
      def current = _rail_tab()
      def int idx = current=="timeline" ? 1 : (current=="git" ? 2 : 0)
      def list tabs = ["files","timeline","git"]
      def int next=(idx+step+3)%3
      _select_rail_tab(to_str(tabs[next]))
   } else {
      def st = _editor_get("st")
      def count = st.get("buffers", []).len
      if count > 1 { _select_top_tab((int(st.get("active", 0)) + step + count) % count) }
   }
   true
}

fn _rail_tab_at(f64 x, f64 y, f64 w, f64 mx, f64 my) str {
   if mx < _snap_px(x) || mx >= _snap_px(x + w) || my < y || my >= y + _ui_px(RAIL_TABS_H) { return "" }
   def f64 step=w/3.0
   if mx < _snap_px(x+step) { return "files" }
   if mx < _snap_px(x+2.0*step) { return "timeline" }
   "git"
}

fn _rail_section_at(dict lay, f64 mx, f64 my) str {
   if !bool(_editor_get("st").get("show_hierarchy", true)) || _rail_tab() != "files" { return "" }
   def x = float(lay.get("rail_x", 0.0))
   def y = float(lay.get("rail_y", 0.0))
   def w = float(lay.get("rail_w", 0.0))
   def h = float(lay.get("rail_h", 0.0))
   if !widgets.hit(mx, my, x, y + _ui_px(RAIL_TABS_H), w, h - _ui_px(RAIL_TABS_H)) { return "" }
   def body_y = y + _ui_px(RAIL_TABS_H)
   def body_h = h - _ui_px(RAIL_TABS_H)
   def show_project = bool(_editor_get("st").get("show_project", true))
   def show_outline = bool(_editor_get("st").get("show_outline", true))
   def syms = show_outline ? _outline_symbols() : []
   def tree_h = (!show_project) ? 0.0 : (show_outline ? _rail_tree_height(body_h, 0, syms.len) : body_h)
   def f64 outline_y = body_y + (show_project ? tree_h + 1.0 : 0.0)
   if show_outline && my >= outline_y && my < outline_y + float(_ui_px(SECTION_H)) { return "outline" }
   ""
}

fn _hide_rail_section(str section) int {
   if section == "project" { _editor_get("st")["show_project"] = false }
   elif section == "outline" { _editor_get("st")["show_outline"] = false }
   if !bool(_editor_get("st").get("show_project", true)) && !bool(_editor_get("st").get("show_outline", true)) {
      _editor_get("st")["show_hierarchy"] = false
      _set_focus("editor", false)
   }
   _save_ui_cache()
   _status(section + " hidden")
   0
}

fn _toggle_rail_section(str section) int {
   if section == "project" { _editor_get("st")["show_project"] = !bool(_editor_get("st").get("show_project", true)) }
   elif section == "outline" { _editor_get("st")["show_outline"] = !bool(_editor_get("st").get("show_outline", true)) }
   if bool(_editor_get("st").get("show_project", true)) || bool(_editor_get("st").get("show_outline", true)) { _editor_get("st")["show_hierarchy"] = true }
   _save_ui_cache()
   _status(section + (section == "project" ? (bool(_editor_get("st").get("show_project", true)) ? " on" : " off") : (bool(_editor_get("st").get("show_outline", true)) ? " on" : " off")))
   0
}

fn _draw_rail_tabs(f64 x, f64 y, f64 w) int {
   def active = _rail_tab()
   def tabs = [["files","tree","Files"],["timeline","history","Time"],["git","git_branch","Git"]]
   def step = w / 3.0
   mut runs = []
   mut i = 0
   while i < tabs.len {
      def t = tabs.get(i)
      def id = to_str(t.get(0, ""))
      def tx = _snap_px(x + float(i) * step)
      def tab_w = _snap_px(x + float(i + 1) * step) - tx
      def on = id == active
      def text_y = _row_text_y(int(_editor_get("font_small")), y, _ui_px(RAIL_TABS_H))
      def bg_color = on ? _pack(gfx.color_alpha(C_ACCENT, 0.13)) : _pack(C_PANE_2)
      _fill_rect(tx, y, tab_w, _ui_px(RAIL_TABS_H), bg_color)
      _fill_rect(tx, y + _ui_px(RAIL_TABS_H) - 2.0, tab_w, on ? 2.0 : 1.0, on ? C_ACCENT : C_LINE)
      def int font = int(_editor_get("font_small"))
      def label = to_str(t.get(2, ""))
      def f64 label_w = _measure_ui(font, label, 32.0)
      def bool show_label = tab_w >= label_w + 31.0
      def label_only=!show_label && tab_w>=label_w+6.0
      def f64 group_w=show_label ? label_w+21.0 : (label_only ? label_w : 15.0)
      def f64 ix=_snap_px(tx+(tab_w-group_w)*0.5)
      if !label_only { _draw_icon(to_str(t.get(1,"")),ix,_center_y(y,_ui_px(RAIL_TABS_H),15.0),15.0,on ? C_ACCENT : C_MUTED) }
      if show_label || label_only { runs=_append_text_run(runs,label,ix+(show_label ? 21.0 : 0.0),text_y,on ? U_TEXT : U_MUTED) }
      i += 1
   }
   _flush_rects()
   if runs.len > 0 { ui_batch.queue_text_runs_flat_colors(int(_editor_get("font_small")), runs) }
   0
}

fn _append_path_run(list runs, str rel, f64 x, f64 y, f64 w, int color) list {
   "File name first, then as much of its folder as fits: a narrow rail must not cut the name."
   def int font=int(_editor_get("font_small"))
   def name=_fit_chrome_text(font,ospath.basename(rel),w)
   runs=_append_text_run(runs,name,x,y,color)
   def f64 used=_measure_ui(font,name,0.0)+8.0
   def folder=ospath.dirname(rel)
   if folder=="" || folder=="." || w-used<28.0 { return runs }
   ;; The nearest folder says most. Drop leading ones until the rest fits.
   mut tail=folder
   mut bool cut=false
   while _measure_ui(font,(cut ? "…/" : "")+tail,0.0)>w-used {
      def int slash=str.find(tail,"/")
      if slash<0 { return runs }
      tail=str._substr(tail,slash+1,tail.len)
      cut=true
   }
   _append_text_run(runs,(cut ? "…/" : "")+tail,x+used,y,U_DIM)
}

fn _draw_git_panel(f64 x, f64 y, f64 w, f64 h) int {
   _ensure_project_git()
   def rows = project.changes(_editor_get("project_state"))
   def counts = project.counts(_editor_get("project_state"))
   def dirty = int(counts.get("modified", 0)) + int(counts.get("added", 0)) + int(counts.get("deleted", 0)) + int(counts.get("untracked", 0))
   _draw_section_title("git_branch", "CHANGES", x, y, w, project.branch(_editor_get("project_state")) + (dirty > 0 ? " +" + to_str(dirty) : ""))
   def visible = _code_tree_visible(h)
   def scroll = project.clamp_scroll(int(_editor_get("st").get("git_scroll", 0)), rows.len, visible)
   _editor_get("st")["git_scroll"] = scroll
   mut runs = []
   mut i = 0
   while i < visible && scroll + i < rows.len {
      def yy = _code_tree_y(y, i)
      def e = rows.get(scroll + i, {})
      def code = to_str(e.get("git", ""))
      def col = _git_color(code)
      def baseline_y = _row_baseline_y(int(_editor_get("font_small")), yy, _ui_px(project.TREE_ROW_H))
      def text_y = _row_text_y_from_baseline(int(_editor_get("font_small")), baseline_y, _ui_px(project.TREE_ROW_H))
      _draw_icon(_editor_file_icon(e), x + 10.0, _center_y(yy, _ui_px(project.TREE_ROW_H), 16.0), 16.0, col)
      _=_append_path_run(runs, to_str(e.get("rel", "")), x + 34.0, text_y, w - 64.0, U_TEXT)
      runs = _queue_git_badge(runs, code, x + w - 8.0, yy)
      i += 1
   }
   if rows.len == 0 { runs = _append_text_run(runs, "working tree clean", x + 12.0, y + 36.0, U_MUTED) }
   _flush_rects()
   if runs.len > 0 { ui_batch.queue_text_runs_flat_colors(int(_editor_get("font_small")), runs) }
   i
}

@returns_owned
fn _timeline_rows() list {
   mut out = []
   def bs = _editor_get("st").get("buffers", [])
   mut bi = bs.len - 1
   while bi >= 0 && out.len < 12 {
      def b = bs.get(bi, {})
      out = out.append(["buffer", to_str(b.get("name", "buffer")), to_str(b.get("path", b.get("source_path", "")))])
      bi -= 1
   }
   def hist_rows = interact.history(_editor_get("ui_state"))
   mut hi = hist_rows.len - 1
   while hi >= 0 && out.len < 64 {
      def id = to_str(hist_rows.get(hi, ""))
      def row = cmd.by_id(id)
      out = out.append(["command", row.len > 0 ? to_str(row.get(0, id)) : id, row.len > 0 ? cmd.row_key(row) : ""])
      hi -= 1
   }
   out
}

fn _draw_timeline_panel(f64 x, f64 y, f64 w, f64 h) int {
   def rows = _timeline_rows()
   _draw_section_title("history", "TIMELINE", x, y, w, to_str(rows.len))
   def visible = _code_tree_visible(h)
   def scroll = project.clamp_scroll(int(_editor_get("st").get("timeline_scroll", 0)), rows.len, visible)
   _editor_get("st")["timeline_scroll"] = scroll
   mut runs = []
   mut i = 0
   while i < visible && scroll + i < rows.len {
      def yy = _code_tree_y(y, i)
      def row = rows.get(scroll + i, [])
      def kind = to_str(row.get(0, ""))
      def label = to_str(row.get(1, ""))
      def detail = to_str(row.get(2, ""))
      def baseline_y = _row_baseline_y(int(_editor_get("font_small")), yy, _ui_px(project.TREE_ROW_H))
      def text_y = _row_text_y_from_baseline(int(_editor_get("font_small")), baseline_y, _ui_px(project.TREE_ROW_H))
      _draw_icon(kind == "buffer" ? "text_file" : "info", x + 10.0, _center_y(yy, _ui_px(project.TREE_ROW_H), 16.0), 16.0, kind == "buffer" ? C_ACCENT_2 : C_MUTED)
      def int font = int(_editor_get("font_small"))
      if kind=="buffer" && detail!="" {
         _=_append_path_run(runs,_project_relative_path(detail),x+34.0,text_y,w-42.0,U_TEXT)
         i+=1
         continue
      }
      def tail = _fit_chrome_text(font, detail, max(0.0, w * 0.32 - 8.0))
      def f64 tail_w = _measure_ui(font, tail, 0.0)
      runs = _append_text_run(runs, _fit_chrome_text(font, label, w - 50.0 - tail_w), x + 34.0, text_y, kind == "buffer" ? U_TEXT : U_MUTED)
      if tail.len > 0 { runs = _append_right_run(runs, font, tail, x + w - 8.0, text_y, U_DIM) }
      i += 1
   }
   if rows.len == 0 { runs = _append_text_run(runs, "no timeline yet", x + 12.0, y + 36.0, U_MUTED) }
   _flush_rects()
   if runs.len > 0 { ui_batch.queue_text_runs_flat_colors(int(_editor_get("font_small")), runs) }
   i
}

fn _draw_tree_disclosure(bool open, f64 x, f64 y, any tint) int {
   mut i = 0
   while i < 4 {
      def f64 d = float(i)
      if open { _fill_rect(x + 2.0 + d, y + 4.0 + d, 8.0 - 2.0*d, 1.0, tint) }
      else { _fill_rect(x + 4.0 + d, y + 2.0 + d, 1.0, 8.0 - 2.0*d, tint) }
      i += 1
   }
   0
}

fn _draw_project_tree_uncached(f64 x, f64 y, f64 w, f64 h) int {
   _ensure_project_tree()
   def proj = _editor_get("project_state")
   def st = _editor_get("st")
   def sf = int(_editor_get("font_small"))
   def counts = project.counts(proj)
   def dirty = int(counts.get("modified", 0)) + int(counts.get("added", 0)) + int(counts.get("deleted", 0)) + int(counts.get("untracked", 0))
   def branch = project.branch(proj)
   def right = (branch.len > 0 ? branch : "") + (dirty > 0 ? " +" + to_str(dirty) : "")
   _draw_section_title("folder", "Project", x, y, w, right)
   def rows = project.tree(proj)
   def visible = _code_tree_visible(h)
   def scroll = project.clamp_scroll(int(st.get("tree_scroll", 0)), rows.len, visible)
   st["tree_scroll"] = scroll
   def active_path = _buffer_source_path(ed.current_buffer(st))
   def active_norm = active_path.len > 0 ? ospath.normalize(active_path) : ""
   def f64 row_h = float(_ui_px(project.TREE_ROW_H))
   def f64 y_end = y + h
   def f64 max_indent = max(0.0, w - 86.0)
   mut runs = []
   mut i = 0
   while i < visible && scroll + i < rows.len {
      def f64 yy = float(_code_tree_y(y, i))
      if yy + row_h > y_end { break }
      def e = rows.get(scroll + i, {})
      def depth = int(e.get("depth", 0))
      def path = to_str(e.get("path", ""))
      def active = path.len > 0 && active_norm.len > 0 && (path == active_path || path == active_norm)
      def selected = _project_selection_contains(e)
      if selected { _fill_rect(x + 4.0, yy, w - 8.0, row_h, gfx.color_alpha(C_ACCENT, active ? 0.25 : 0.14)) }
      elif active { _fill_rect(x + 4.0, yy, w - 8.0, row_h, gfx.color_alpha(C_ACCENT, 0.18)) }
      mut f64 ix = x + 8.0 + float(min(float(depth) * 12.0, max_indent))
      if e.get("dir", false) {
         _draw_tree_disclosure(bool(e.get("open", false)), ix + 1.0, _center_y(yy, row_h, 12.0), selected ? C_ACCENT : C_MUTED)
      }
      ix += 16.0
      def file_x = ix
      def text_x = file_x + 24.0
      def baseline_y = _row_baseline_y(sf, yy, row_h)
      def text_y = _row_text_y_from_baseline(sf, baseline_y, row_h)
      def file_icon = _editor_file_icon(e)
      def file_tint = file_icon == "nytrix" ? C_KEYWORD : (file_icon == "nyc" ? C_FUNC : C_MUTED)
      _draw_icon(file_icon, file_x, _center_y(yy, row_h, 16.0), 16.0, active || selected ? C_ACCENT : file_tint)
      runs = _append_text_run(runs, _fit_chrome_text(sf, to_str(e.get("name", "")), x + w - text_x - 30.0), text_x, text_y, (active || selected) ? U_TEXT : U_MUTED)
      runs = _queue_git_badge(runs, to_str(e.get("git", "")), x + w - 8.0, yy)
      i += 1
   }
   if rows.len > visible && visible > 0 {
      def f64 track_y = y + float(_ui_px(project.TREE_HEADER_H))
      def f64 track_h = h - float(_ui_px(project.TREE_HEADER_H))
      def f64 thumb_h = float(max(20.0, track_h * float(visible) / float(rows.len)))
      def f64 thumb_y = track_y + (track_h - thumb_h) * float(scroll) / float(max(1, rows.len - visible))
      _fill_rect(x + w - 4.0, track_y, 2.0, track_h, gfx.color_alpha(C_LINE, 0.65))
      _fill_rect(x + w - 5.0, thumb_y, 4.0, thumb_h, gfx.color_alpha(C_ACCENT, 0.55))
   }
   _flush_rects()
   if runs.len > 0 { ui_batch.queue_text_runs_flat_colors(int(_editor_get("font_small")), runs) }
   i
}

fn _draw_outline_uncached(f64 x, f64 y, f64 w, f64 h) int {
   def syms = _outline_symbols()
   def st = _editor_get("st")
   def sf = int(_editor_get("font_small"))
   def cursor_line = int(st.get("cursor_line", 0))
   _draw_section_title("list", "Outline", x, y, w, to_str(syms.len))
   def visible = _outline_visible(h)
   def scroll = _outline_clamp(int(st.get("outline_scroll", 0)), syms.len, visible)
   st["outline_scroll"] = scroll
   def f64 row_h = float(_ui_px(outline.ROW_H))
   def f64 y_end = y + h
   mut runs = []
   mut i = 0
   while i < visible && scroll + i < syms.len {
      def f64 yy = float(_code_outline_y(y, i))
      if yy + row_h > y_end { break }
      def s = syms.get(scroll + i, {})
      def line = int(s.get("line", 0))
      def line_str = to_str(line + 1)
      def active = line == cursor_line
      if active { _fill_rect(x + 4.0, yy, w - 8.0, row_h, gfx.color_alpha(C_ACCENT, 0.16)) }
      def text_y = _row_text_y(sf, yy, row_h)
      _draw_icon(_editor_symbol_icon(to_str(s.get("kind", ""))), x + 10.0, _center_y(yy, row_h, 15.0), 15.0, active ? C_ACCENT : C_MUTED)
      runs = _append_text_run(runs, _fit_chrome_text(sf, to_str(s.get("name", "")), w - 48.0 - _measure_ui(sf, line_str, 0.0)), x + 32.0, text_y, active ? U_TEXT : U_MUTED)
      runs = _append_right_run(runs, sf, line_str, x + w - 8.0, text_y, U_MUTED)
      i += 1
   }
   if syms.len > visible && visible > 0 {
      def f64 track_y = y + float(_ui_px(SECTION_H))
      def f64 track_h = h - float(_ui_px(SECTION_H))
      def f64 thumb_h = float(max(20.0, track_h * float(visible) / float(syms.len)))
      def f64 thumb_y = track_y + (track_h - thumb_h) * float(scroll) / float(max(1, syms.len - visible))
      _fill_rect(x + w - 4.0, track_y, 2.0, track_h, gfx.color_alpha(C_LINE, 0.65))
      _fill_rect(x + w - 5.0, thumb_y, 4.0, thumb_h, gfx.color_alpha(C_ACCENT, 0.55))
   }
   if syms.len == 0 { runs = _append_text_run(runs, "no symbols", x + 12.0, y + 34.0, U_MUTED) }
   _flush_rects()
   if runs.len > 0 { ui_batch.queue_text_runs_flat_colors(int(_editor_get("font_small")), runs) }
   0
}

fn _rail_geometry_key(f64 x, f64 y, f64 w, f64 h, int scroll) str {
   to_str(x) + ":" + to_str(y) + ":" + to_str(w) + ":" + to_str(h) + ":" +
   to_str(scroll) + ":" + to_str(int(_editor_get("font_small")))
}

fn _draw_project_tree(f64 x, f64 y, f64 w, f64 h) int {
   if !RAIL_CACHE || !ui_batch.packet_recording() { return _draw_project_tree_uncached(x, y, w, h) }
   _ensure_project_tree()
   def model = _editor_get("project_state")
   def scroll = project.clamp_scroll(int(_editor_get("st").get("tree_scroll", 0)), project.tree(model).len, _code_tree_visible(h))
   _editor_get("st")["tree_scroll"] = scroll
   def key = [x,y,w,h,scroll,int(_editor_get("font_small")),int(model.get("visual_rev",0)),int(_editor_get("project_selection_rev")),project.root(model),_buffer_source_path(ed.current_buffer(_editor_get("st")))]
   if key != _tree_draw_key {
      if _tree_draw_group.len > 0 {
         if _render_thread_handle { _editor_render_wait() }
         ui_batch.release_frame(_tree_draw_group)
      }
      def outer = ui_batch.begin_retained_group()
      _draw_project_tree_uncached(x, y, w, h)
      _tree_draw_group = ui_batch.end_retained_group(outer)
      _tree_draw_key = key
   }
   ui_batch.queue_retained_group(_tree_draw_group)
   0
}

fn _draw_outline(f64 x, f64 y, f64 w, f64 h) int {
   if !RAIL_CACHE || !ui_batch.packet_recording() { return _draw_outline_uncached(x, y, w, h) }
   def syms = _outline_symbols()
   def scroll = _outline_clamp(int(_editor_get("st").get("outline_scroll", 0)), syms.len, _outline_visible(h))
   _editor_get("st")["outline_scroll"] = scroll
   def key = [x,y,w,h,scroll,int(_editor_get("font_small")),int(_editor_get("outline_cache_rev")),int(_editor_get("st").get("cursor_line",0)),to_str(_editor_get("outline_cache_name"))]
   if key != _outline_draw_key {
      if _outline_draw_group.len > 0 {
         if _render_thread_handle { _editor_render_wait() }
         ui_batch.release_frame(_outline_draw_group)
      }
      def outer = ui_batch.begin_retained_group()
      _draw_outline_uncached(x, y, w, h)
      _outline_draw_group = ui_batch.end_retained_group(outer)
      _outline_draw_key = key
   }
   ui_batch.queue_retained_group(_outline_draw_group)
   0
}

fn _draw_rail(dict lay) int {
   def x = float(lay.get("rail_x", 0.0))
   def y = float(lay.get("rail_y", 0.0))
   def w = float(lay.get("rail_w", 0.0))
   def h = float(lay.get("rail_h", 0.0))
   if w <= 1.0 { return 0 }
   if MOCK_BENCH_FAST && int(_editor_get("frame_count")) >= BENCH_WARMUP_FRAMES { return 0 }
   _fill_rect(x, y, w, h, C_RAIL)
   def st = _editor_get("st")
   def focus = to_str(st.get("focus", "editor"))
   def focused = focus == "project" || focus == "files"
   _stroke_rect(x, y, w, h, focused ? C_ACCENT : C_LINE, focused ? 2.0 : 1.0)
   _draw_rail_tabs(x, y, w)
   def body_y = y + _ui_px(RAIL_TABS_H)
   def body_h = h - _ui_px(RAIL_TABS_H)
   def tab = _rail_tab()
   if tab == "git" { _draw_git_panel(x, body_y, w, body_h) return 0 }
   if tab == "timeline" { _draw_timeline_panel(x, body_y, w, body_h) return 0 }
   def show_project = bool(st.get("show_project", true))
   def show_outline = bool(st.get("show_outline", true))
   if !show_project && !show_outline {
      _draw_section_title("box", "PANES", x, body_y, w, "hidden")
      _text(int(_editor_get("font_small")), "C-SPC t p project  C-SPC t o outline", x + 12.0, body_y + 36.0, C_MUTED)
      return 0
   }
   if show_project && show_outline {
      def syms = _outline_symbols()
      def tree_h = _rail_tree_height(body_h, 0, syms.len)
      _fill_rect(x, body_y + tree_h, w, 1.0, C_LINE)
      _draw_outline(x, body_y + tree_h + 1.0, w, body_h - tree_h - 1.0)
   } elif !show_project {
      _draw_outline(x, body_y, w, body_h)
   }
   0
}

fn _fold_collapsed_end(int start) int {
   if !_editor_get("fold_collapsed").contains(to_str(start)) { return -1 }
   for r in _editor_get("fold_ranges") {
      if int(r.get("start", -1)) == start { return int(r.get("end", start)) }
   }
   -1
}

fn _fold_hidden_start(int line) int {
   for r in _editor_get("fold_ranges") {
      def int start = int(r.get("start", -1))
      def int end = int(r.get("end", -1))
      if _editor_get("fold_collapsed").contains(to_str(start)) && line > start && line <= end { return start }
   }
   -1
}

fn _fold_visible_indices(list lines) list {
   if int(_editor_get("fold_view_cache_rev")) == int(_editor_get("content_rev")) && int(_editor_get("fold_view_cache_len")) == lines.len {
      return _editor_get("fold_view_cache")
   }
   mut out = []
   mut int i = 0
   while i < lines.len {
      out = out.append(i)
      def int end = _fold_collapsed_end(i)
      i = end > i ? end + 1 : i + 1
   }
   _editor_values["fold_view_cache"] = borrow(out)
   _editor_values["fold_view_cache_rev"] = int(_editor_get("content_rev"))
   _editor_values["fold_view_cache_len"] = lines.len
   out
}

fn _fold_visible_index(list view, int doc_line) int {
   def at = _fold_first_visible_at_or_after(view, doc_line)
   at < view.len && int(view.get(at, -1)) == doc_line ? at : -1
}

fn _fold_first_visible_at_or_after(list view, int doc_line) int {
   ;; Visible document rows are strictly increasing. A lower-bound lookup
   ;; avoids scanning thousands of rows for the caret and every search hit.
   mut int lo = 0
   mut int hi = view.len
   while lo < hi {
      def int mid = lo + (hi - lo) / 2
      if int(view.get(mid, 0)) < doc_line { lo = mid + 1 }
      else { hi = mid }
   }
   lo
}

fn _fold_range_at(int line) dict {
   mut best = dict(0)
   for r in _editor_get("fold_ranges") {
      def int start = int(r.get("start", -1))
      def int end = int(r.get("end", -1))
      if line >= start && line <= end {
         if best.len == 0 || end - start < int(best.get("end", 0)) - int(best.get("start", 0)) { best = r }
      }
   }
   best
}

fn _fold_apply(int start, bool collapse) int {
   _editor_values["fold_view_cache_rev"] = -1
   def key = to_str(start)
   if collapse {
      _editor_get("fold_collapsed")[key] = true
   } else {
      mut dict next = dict(0)
      for k in _editor_get("fold_collapsed").keys() { if to_str(k) != key { next[k] = true } }
      _editor_values["fold_collapsed"] = next
   }
   def int cursor = int(_editor_get("st").get("cursor_line", 0))
   if collapse && cursor > start { _editor_get("st")["cursor_line"] = start _editor_get("st")["cursor_col"] = 0 }
   _editor_values["st"] = ed.clamp_cursor(_editor_get("st"))
   _follow_cursor()
   _editor_values["visible_runs_cache_key"] = ""
   _request_full_redraw(2)
   0
}

fn _fold_toggle_at_cursor() int {
   def r = _fold_range_at(int(_editor_get("st").get("cursor_line", 0)))
   if r.len == 0 { _status("no fold here") return 0 }
   def int start = int(r.get("start", 0))
   def bool collapsed = _editor_get("fold_collapsed").contains(to_str(start))
   _fold_apply(start, !collapsed)
   _status(collapsed ? "fold opened" : "fold closed")
}

fn _fold_close_at_cursor() int {
   def r = _fold_range_at(int(_editor_get("st").get("cursor_line", 0)))
   if r.len == 0 { _status("no fold here") return 0 }
   _fold_apply(int(r.get("start", 0)), true)
   _status("fold closed")
}

fn _fold_open_all() int {
   _editor_values["fold_view_cache_rev"] = -1
   _editor_values["fold_collapsed"] = dict(0)
   _editor_values["visible_runs_cache_key"] = ""
   _request_full_redraw(2)
   _status("folds opened")
}

fn _fold_rect_click(f64 x, f64 y) bool {
   def rects = _editor_get("fold_rects")
   mut int i = 0
   while i < rects.len {
      def r = rects.get(i, [])
      if is_list(r) && r.len >= 5 && widgets.hit(x, y, float(r.get(0)), float(r.get(1)), float(r.get(2)), float(r.get(3))) {
         def int start = int(r.get(4, -1))
         _fold_apply(start, !_editor_get("fold_collapsed").contains(to_str(start)))
         return true
      }
      i += 1
   }
   false
}

fn _sync_scroll(int rows, int total, list view=[]) int {
   def cursor = int(_editor_get("st").get("cursor_line", 0))
   mut scroll = int(_editor_get("st").get("scroll", 0))
   if view.len <= 0 {
      def max_scroll = max(0, total - rows)
      if bool(_editor_get("st").get("scroll_follow", true)) {
         if cursor < scroll { scroll = cursor }
         if cursor >= scroll + rows { scroll = cursor - rows + 1 }
      }
      _editor_get("st")["scroll"] = min(max_scroll, max(0, scroll))
      return 0
   }
   mut int ci = _fold_visible_index(view, cursor)
   if ci < 0 {
      def int hidden = _fold_hidden_start(cursor)
      if hidden >= 0 { _editor_get("st")["cursor_line"] = hidden _editor_get("st")["cursor_col"] = 0 ci = _fold_visible_index(view, hidden) }
   }
   if ci < 0 { ci = 0 }
   mut int start = _fold_first_visible_at_or_after(view, scroll)
   def max_start = max(0, view.len - rows)
   if bool(_editor_get("st").get("scroll_follow", true)) {
      if ci < start { start = ci }
      if ci >= start + rows { start = ci - rows + 1 }
   }
   start = min(max_start, max(0, start))
   _editor_get("st")["scroll"] = int(view.get(start, 0))
   0
}

fn _code_lenses_for_line(int li) list {
   if _current_path().len == 0 || _current_path() != to_str(_editor_values.get("code_lens_path", "")) { return [] }
   _editor_values.get("code_lens_lines", dict(0)).get(to_str(li), [])
}

fn _queue_code_lenses(list runs, dict lay, list view, int start, int rows) list {
   _editor_values["code_lens_rects"] = []
   def path = _current_path()
   if path.len == 0 || path != to_str(_editor_values.get("code_lens_path", "")) { return runs }
   def int sf = int(_editor_get("font_small"))
   def f64 top = float(lay.get("edit_y", 0.0))
   def f64 text_x = _line_text_x(lay)
   def f64 right_edge = float(lay.get("edit_x", 0.0)) + float(lay.get("edit_w", 0.0)) - 20.0
   def lines = ed.current_lines(_editor_get("st"))
   def draw_limit = _line_limit(lay)
   mut sprites=[]
   mut int i = 0
   while i < rows && start + i < view.len {
      def int li = int(view.get(start + i, -1))
      if li < 0 { break }
      def lenses = _code_lenses_for_line(li)
      if lenses.len > 0 {
         def yy = _editor_row_y(top, i)
         def line = _draw_line_text(to_str(lines.get(li, "")), draw_limit)
         mut f64 x = text_x + _visual_prefix(line, li, str.utf8_len(line)) + 12.0
         for lens in lenses {
            def str raw_title=to_str(lens.get("title",""))
            def str command=to_str(lens.get("command",{}).get("command",""))
            def bool decorated_run=str.startswith(raw_title,"▶ ")
            def str title=decorated_run ? str.str_slice(raw_title,4,raw_title.len) : raw_title
            def str icon=decorated_run ? "play" : command=="nytrix.debug" ? "debug" : ""
            def f64 leading=icon=="" ? 0.0 : 17.0
            def label = _fit_chrome_text(sf,title,max(0.0,right_edge-x-10.0-leading))
            if label.len <= 0 { break }
            def f64 ww = _measure_ui(sf, label, 0.0) + 10.0+leading
            if x + ww > right_edge { break }
            _fill_rect(x, yy + 2.0, ww, float(_line_h()) - 4.0, gfx.color_alpha(C_CHIP, 0.48))
            _stroke_rect(x, yy + 2.0, ww, float(_line_h()) - 4.0, gfx.color_alpha(C_CYAN, 0.45), 1.0)
            if icon!="" { sprites=sprites.append([icon,x+4.0,_center_y(yy,_line_h(),14.0)]) }
            runs = _append_text_run(runs, label, x + 5.0+leading, _row_text_y(sf, yy, _line_h()), U_CYAN)
            _editor_values["code_lens_rects"] = _editor_get("code_lens_rects").append([x, yy + 1.0, ww, float(_line_h()) - 2.0, lens])
            x += ww + 6.0
         }
      }
      i += 1
   }
   if sprites.len>0 {
      _flush_rects()
      for sprite in sprites { _draw_icon(sprite[0],float(sprite[1]),float(sprite[2]),14.0,C_CYAN) }
   }
   runs
}

@effects(all)
fn _git_inline_refresh() int {
   def path = _current_path()
   if path.len == 0 || !file_exists(path) { _status("save file before git blame") return 0 }
   def root = project.root(_editor_get("project_state"))
   if root.len == 0 { root = ospath.dirname(path) }
   def int cursor = int(_editor_get("st").get("cursor_line", 0))
   def int lo = max(1, cursor + 1 - 40)
   def cap = project.file_git(root, path, lo)
   if int(cap.get("code", 1)) != 0 {
      print("[git-inline] blame failed path=" + path + " root=" + root + " code=" + to_str(cap.get("code", -1)) + " err=" + to_str(cap.get("stdout", "")))
      _status("git blame unavailable")
      return 0
   }
   mut dict rows = dict(128)
   mut str author = ""
   mut str summary = ""
   mut int current_line = 0
   def blame_out = to_str(cap.get("stdout", ""))
   mut int bpos = 0
   while bpos <= blame_out.len {
      mut int bend = bpos
      while bend < blame_out.len && int(load8(blame_out, bend)) != 10 { bend += 1 }
      def t = str.str_slice(blame_out, bpos, bend)
      if t.len > 0 {
         if int(load8(t, 0)) == 9 {
            rows[to_str(current_line)] = {"author": author, "summary": summary}
         } else {
            def s1 = str.find(t, " ")
            if s1 == 40 {
               def rest = str.str_slice(t, s1 + 1, t.len)
               def s2 = str.find(rest, " ")
               if s2 > 0 {
                  def rest2 = str.str_slice(rest, s2 + 1, rest.len)
                  def s3 = str.find(rest2, " ")
                  if s3 > 0 {
                     def int n = int(str.str_slice(rest2, 0, s3))
                     if n > 0 { current_line = n - 1 }
                  }
               }
            }
            if str.startswith(t, "author ") { author = str.strip(str.str_slice(t, 7, t.len)) }
            elif str.startswith(t, "summary ") { summary = str.strip(str.str_slice(t, 8, t.len)) }
         }
      }
      if bend >= blame_out.len { break }
      bpos = bend + 1
   }
   if rows.len == 0 {
      print("[git-inline] no blame rows path=" + path + " root=" + root)
      _status("no blame for this file")
      return 0
   }
   def diff = project.file_git(root, path, 0)
   mut dict hunks = dict(32)
   def diff_out = to_str(diff.get("stdout", ""))
   mut int dpos = 0
   while dpos <= diff_out.len {
      mut int dend = dpos
      while dend < diff_out.len && int(load8(diff_out, dend)) != 10 { dend += 1 }
      def t = str.strip(str.str_slice(diff_out, dpos, dend))
      if str.startswith(t, "@@") {
         mut int old_count = 0
         mut int new_start = 0
         mut int new_count = 0
         def minus = str.find(t, "-")
         if minus >= 0 {
            def after = str.str_slice(t, minus + 1, t.len)
            def sp = str.find(after, " ")
            def tok = sp >= 0 ? str.str_slice(after, 0, sp) : after
            def comma = str.find(tok, ",")
            old_count = comma >= 0 ? int(str.str_slice(tok, comma + 1, tok.len)) : 1
         }
         def plus = str.find(t, "+")
         if plus >= 0 {
            def after = str.str_slice(t, plus + 1, t.len)
            def sp = str.find(after, " ")
            def tok = sp >= 0 ? str.str_slice(after, 0, sp) : after
            def comma = str.find(tok, ",")
            new_start = int(comma >= 0 ? str.str_slice(tok, 0, comma) : tok)
            new_count = comma >= 0 ? int(str.str_slice(tok, comma + 1, tok.len)) : 1
         }
         mut int i = 0
         while i < new_count { hunks[to_str(new_start + i)] = old_count > 0 ? "M" : "A" i += 1 }
         if new_count == 0 && old_count > 0 { hunks[to_str(new_start)] = "D" }
      }
      if dend >= diff_out.len { break }
      dpos = dend + 1
   }
   _editor_values["blame_on"] = true
   _editor_values["blame_path"] = path
   _editor_values["blame_lines"] = rows
   _editor_values["blame_hunks"] = hunks
   _request_full_redraw(2)
   0
}

fn _git_inline_toggle() int {
   if bool(_editor_values.get("blame_on", false)) {
      _editor_values["blame_on"] = false
      _editor_values["blame_path"] = ""
      _editor_values["blame_lines"] = dict(0)
      _editor_values["blame_hunks"] = dict(0)
      _editor_values["git_inline_runs"] = []
      _status("git blame off")
      return 0
   }
   _git_inline_refresh()
   if bool(_editor_values.get("blame_on", false)) { _status("git blame on") }
   0
}

fn _queue_git_inline(dict lay, int rows) list {
   _editor_values["git_inline_runs"] = []
   _editor_values["git_hunk_bars"] = 0
   if !bool(_editor_get("blame_on")) || to_str(_editor_values.get("blame_path", "")) != _current_path() { return [] }
   def lines = ed.current_lines(_editor_get("st"))
   def view = _fold_visible_indices(lines)
   def int scroll = int(_editor_get("st").get("scroll", 0))
   mut int start = 0
   while start < view.len && int(view.get(start, 0)) < scroll { start += 1 }
   def f64 top = float(lay.get("edit_y", 0.0))
   def f64 gx = float(lay.get("edit_x", 0.0)) + 1.0
   mut int bars = 0
   mut runs = []
   def hunks = _editor_get("blame_hunks")
   mut int si = 0
   while si < rows && start + si < view.len {
      def code = to_str(hunks.get(to_str(int(view.get(start + si, -1))), ""))
      if code.len > 0 {
         def color = code == "A" ? C_OK : (code == "M" ? C_WARN : C_DIAG_ERROR)
         _fill_rect(gx, _editor_row_y(top, si) + 2.0, 2.0, float(_line_h()) - 4.0, color)
         bars += 1
      }
      si += 1
   }
   def int cursor = int(_editor_get("st").get("cursor_line", 0))
   def int sr = _fold_visible_index(view, cursor) - start
   if sr >= 0 && sr < rows {
      def info = _editor_get("blame_lines").get(to_str(cursor), dict(0))
      if info.len > 0 {
         def author = to_str(info.get("author", ""))
         def summary = to_str(info.get("summary", ""))
         def label = author.len > 0 ? author + (summary.len > 0 ? " · " + summary : "") : "uncommitted"
         def int sf = int(_editor_get("font_small"))
         def fitted = _fit_chrome_text(sf, label, max(80.0, float(lay.get("edit_w", 0.0)) * 0.48))
         if fitted.len > 0 {
            def f64 lw = _measure_ui(sf, fitted, 0.0) + 12.0
            def f64 bx = float(lay.get("edit_x", 0.0)) + float(lay.get("edit_w", 0.0)) - lw - 14.0
            def f64 yy = _editor_row_y(top, sr)
            _fill_rect(bx, yy + 2.0, lw, float(_line_h()) - 4.0, gfx.color_alpha(C_PANE_2, 0.92))
            _stroke_rect(bx, yy + 2.0, lw, float(_line_h()) - 4.0, gfx.color_alpha(C_LINE_2, 0.75), 1.0)
            runs = _append_text_run(runs, fitted, bx + 6.0, _row_text_y(sf, yy, _line_h()), U_DIM)
         }
      }
   }
   _editor_values["git_inline_runs"] = runs
   _editor_values["git_hunk_bars"] = bars
   runs
}

fn _queue_fold_markers(dict lay, list view, int start, int rows) int {
   _editor_values["fold_rects"] = []
   def ranges = _editor_get("fold_ranges")
   if ranges.len <= 0 { return 0 }
   def f64 top = float(lay.get("edit_y", 0.0))
   def f64 gx = _line_text_x(lay) - 14.0
   mut int i = 0
   while i < rows && start + i < view.len {
      def int doc = int(view.get(start + i, -1))
      for r in ranges {
         if int(r.get("start", -1)) != doc { continue }
         def f64 yy = _editor_row_y(top, i)
         def bool collapsed = _editor_get("fold_collapsed").contains(to_str(doc))
         _fill_rect(gx - 4.0, yy + 2.0, 14.0, float(_line_h()) - 4.0, gfx.color_alpha(C_PANE_2, 0.72))
         _fill_rect(gx, yy + float(_line_h()) * 0.5 - 1.0, 8.0, 2.0, C_MUTED)
         if collapsed { _fill_rect(gx + 3.0, yy + float(_line_h()) * 0.5 - 4.0, 2.0, 8.0, C_MUTED) }
         _editor_values["fold_rects"] = _editor_get("fold_rects").append([gx - 6.0, yy + 1.0, 18.0, float(_line_h()) - 2.0, doc])
      }
      i += 1
   }
   0
}

fn _markdown_buffer() bool {
   def b=ed.current_buffer(_editor_get("st"))
   _syntax_lang(to_str(b.get("name",""))) == "markdown"
}

fn _preview_supported() bool {
   _markdown_buffer() || tools.shader_stage(_current_path())=="frag"
}

fn _view_mode() str {
   if !_preview_supported() { return "source" }
   to_str(ed.current_buffer(_editor_get("st")).get("preview_mode",_markdown_buffer() ? "preview" : "split"))
}

fn _set_view_mode(str mode) int {
   if !_preview_supported() { _status("No live preview for this buffer") return 0 }
   def b=ed.current_buffer(_editor_get("st"))
   b["preview_mode"]=mode
   _editor_values["md_pointer"]=false
   _editor_values["md_keyboard"]=false
   _editor_values["md_offset"]=0.0
   _editor_values["md_time"]=-1.0
   _editor_get("st")["drag_select"]=false
   _editor_values["md_edit"]=false
   _editor_values["md_key"]=""
   _editor_values["md_rows"]=[]
   _editor_values["md_anchor"]=-1
   _editor_values["md_scroll_accum"]=0.0
   if mode=="source" { _close_live() }
   _set_focus("editor",false)
   _request_full_redraw()
   _status(mode=="source" ? "Source" : (mode=="preview" ? "Full preview" : "Live split preview"))
   0
}

fn _top_toolbar(dict lay) dict {
   def file=_current_path()
   def preview_mode=_preview_supported() ? _view_mode() : "plain"
   def key=[float(lay.get("status_h",0.0)),_layout_sw(lay),gui.scale(),_code_ratio,file,to_str(_editor_values.get("scene_file","")),preview_mode,lay.contains("action")]
   if key == _editor_get("toolbar_cache_key") { return _editor_get("toolbar_cache") }
   mut actions=[]
   if _preview_supported() { actions=["source","split","preview"] }
   elif lay.contains("action") { actions=["asset"] }
   ;; The modeline owns workspace navigation. Preserve access if the user
   ;; hides it or shrinks the window below usable icon hit-target widths.
   def room=max(0.0,_layout_sw(lay)/_code_ratio-12.0)
   def hidden=float(lay.get("status_h",0.0))<=0.0
   if hidden || modeline.navigation_edge(room,3)<=0.0 {
      for spec in modeline.navigation_specs() {
         if hidden || spec[0]!="sidebar" || modeline.sidebar_edge(room,3)<=0.0 { actions=actions.append(spec[0]) }
      }
   }
   ;; Keep Scene at the same edge across documents and preview modes.
   def target=finder.scene_file(file) ? file : to_str(_editor_values.get("scene_file",""))
   def label=target=="" ? "Scene" : "Scene · "+_modeline_text(ospath.basename(target))
   def font=int(_editor_get("font_modeline"))
   def width=min(_ui_px(224.0),_measure_ui(font,label,_ui_px(48.0))+_ui_px(38.0))
   def bar=chrome.view_toolbar(_layout_sw(lay),actions.append("studio").append("scene"),width,_code_ratio)
   bar["scene_label"]=label
   _editor_values["toolbar_cache_key"]=key
   _editor_values["toolbar_cache"]=bar
   bar
}

fn _toolbar_selected(str id) bool {
   if id=="studio" { return studio.dirty(_editor_get("studio")) }
   if id=="sidebar" { return bool(_editor_get("st").get("show_hierarchy",true)) }
   if id=="terminal" { return _terminal_open() }
   _preview_supported() && id==_view_mode()
}

fn _toolbar_icon(str id) str {
   match id {
      "source" -> "code_edit"
      "split" -> "split_view"
      "preview" -> "preview"
      "studio" -> "sound"
      "scene" -> "file_3d"
      "asset" -> "play"
      "sidebar" -> "view_files"
      "terminal" -> "terminal"
      "help" -> "info"
      _ -> "folder"
   }
}

fn _toolbar_label(str id) str {
   match id {
      "source" -> "Source only"
      "split" -> "Live split preview"
      "preview" -> "Full preview"
      "sidebar" -> "Toggle sidebar   Ctrl+B"
      "terminal" -> "Toggle terminal   C-SPC t t"
      "help" -> "Commands and keybindings   F1"
      "studio" -> {
         def state=_editor_get("studio")
         def name=is_dict(state) ? ospath.basename(state["file"])+(studio.dirty(state) ? " *" : "") : "Music and mixer"
         "Studio · "+name+"   Ctrl+Shift+U"
      }
      "scene" -> {
         def file=_current_path()
         def last=to_str(_editor_values.get("scene_file",""))
         def target=finder.scene_file(file) ? "Open "+ospath.basename(file)+" in Scene" :
         (last!="" ? "Resume Scene · "+ospath.basename(last) : "Scene viewport")
         target+"   Ctrl+Shift+G"
      }
      "asset" -> "Open asset tools"
      _ -> "Browse files   Ctrl+Shift+M"
   }
}

fn _draw_toolbar_tip(dict lay,f64 mx,f64 my) {
   def h=float(lay.get("top",0.0))
   mut id=""
   if my>=0.0 && my<h {
      for row in _top_toolbar(lay)["rows"] {
         if mx>=float(row[1]) && mx<float(row[2]) { id=to_str(row[0]) break }
      }
   }
   if id!=_editor_values.get("toolbar_hover","") {
      _editor_values["toolbar_hover"]=id
      _editor_values["toolbar_hover_since"]=ticks()
   }
   if id=="" || ticks()-int(_editor_values.get("toolbar_hover_since",0))<450000000 { return }
   def font=int(_editor_get("font_small"))
   def label=_toolbar_label(id)
   def w=min(_layout_sw(lay),_measure_ui(font,label,120.0)+20.0)
   def x=max(0.0,min(mx-w*0.5,_layout_sw(lay)-w))
   _fill_rect(x,h+4.0,w,26.0,C_PANE_2)
   _stroke_rect(x,h+4.0,w,26.0,C_LINE_2)
   _text_center(font,_fit_chrome_text(font,label,w-12.0),x+w*0.5,_row_text_y(font,h+4.0,26.0),C_TEXT)
}

fn _toolbar_action(str id) int {
   if id=="studio" { return _run_command("open-daw") }
   if id=="scene" { return _workspace_request("scene") }
   if id=="source" || id=="split" || id=="preview" { return _set_view_mode(id) }
   if id=="sidebar" { return _run_command("toggle-sidebar") }
   if id=="help" { return _run_command("describe-bindings") }
   elif id=="terminal" { _=_run_terminal_action("toggle-terminal") }
   elif id=="asset" && tools.shader_stage(_current_path())!="" { return _compile_shader() }
   else {
      _workspace_request()
      if id=="asset" && _workspace_pending() { _editor_values["preview_file"]=_current_path() }
   }
   _request_full_redraw()
   0
}

fn _toggle_markdown() int {
   if !_preview_supported() { _status("Open a Markdown file or fragment shader to preview it") return 0 }
   _set_view_mode(_view_mode()=="source" ? (_markdown_buffer() ? "preview" : "split") : "source")
}

mut str _live_path=""
mut int _live_revision=-1
mut int _live_due=0
mut str _live_error=""
mut list _live_diagnostics=[]
mut list _live_error_rows=[]
mut f64 _live_error_width=-1.0
mut int _live_error_font=0
mut f64 _live_x=0.5
mut f64 _live_y=0.5
mut bool _live_alpha=false
mut int _live_drag=-1
mut bool _live_paused=false
mut f64 _live_time=0.0
mut f64 _live_origin=0.0
mut str _live_image=""
mut int _live_tex=0
mut str _live_hdr_key=""
mut f64 _live_hdr_w=-1.0
mut int _live_hdr_font=-1
mut str _live_hdr_text=""
mut str _live_ctl0_lbl=""
mut f64 _live_ctl0_val=-1.0
mut f64 _live_ctl0_w=-1.0
mut int _live_ctl0_font=-1
mut str _live_ctl0_text=""
mut str _live_ctl1_lbl=""
mut f64 _live_ctl1_val=-1.0
mut f64 _live_ctl1_w=-1.0
mut int _live_ctl1_font=-1
mut str _live_ctl1_text=""
mut str _live_ch_img=""
mut int _live_ch_tex=-1
mut f64 _live_ch_w=-1.0
mut int _live_ch_font=-1
mut str _live_ch_text=""

fn _close_live() {
   if _live_path=="" { return }
   _editor_render_wait()
   shader_view.release()
   _live_path=""
   _editor_values["reuse_state"]=ui_reuse.make()
   _live_drag=-1
   _live_revision=-1
   _live_due=0
   _live_error=""
   _live_diagnostics=[]
   _live_error_rows=[]
   _live_error_width=-1.0
   _live_image=""
   _live_tex=0
}

fn _live_adjust(dict lay,f64 mx) {
   def half=float(lay["md_w"])*0.5
   def x=mx-float(lay["md_x"])-float(_live_drag)*half
   def value=min(1.0,max(0.0,(x-8.0)/max(1.0,half-16.0)))
   if _live_drag==1 { _live_y=value } else { _live_x=value }
}

fn _live_click(dict lay,f64 mx,f64 my) int {
   def x=mx-float(lay["md_x"]), y=my-float(lay["md_y"])
   def w=float(lay["md_w"]), h=float(lay["md_h"])
   def ready=shader_view.valid()
   if ready && y<30.0 {
      if x>=w-58.0 { _live_alpha=!_live_alpha }
      elif x>=w-126.0 {
         if _live_paused { _live_origin=gfx.get_time()-_live_time }
         _live_paused=!_live_paused
      }
   } elif ready && y>=h-28.0 {
      mut next=""
      mut found=_live_image==""
      mut has_image=false
      for b in _editor_get("st").get("buffers",[]) {
         if b.get("kind","")!="image" { continue }
         has_image=true
         def file=_buffer_source_path(b)
         if found { next=file break }
         if file==_live_image { found=true }
      }
      _live_image=next
      _live_tex=next=="" ? 0 : _image_preview_tex(next)
      if !has_image { _status("Open an image tab to use it as iChannel0") }
   } elif ready && y>=h-60.0 {
      _live_drag=x>=w*0.5 ? 1 : 0
      _live_adjust(lay,mx)
   } elif _live_error_rows.len>0 {
      def top=_live_diagnostic_top(h)
      def idx=y>=top ? int((y-top)/18.0) : -1
      def line=idx>=0 ? int(_live_error_rows.get(idx,[]).get(1,-1)) : -1
      if line>=0 {
         _editor_get("st")["cursor_line"]=line
         _editor_get("st")["cursor_col"]=0
         _editor_values["st"]=ed.clamp_cursor(_editor_get("st"))
         _clear_selections()
         if _view_mode()=="preview" { _set_view_mode("split") }
         _follow_cursor()
      }
   }
   _request_full_redraw()
   0
}

fn _live_diagnostic_top(f64 height) f64 {
   shader_view.valid() ? max(34.0,height-106.0) : 34.0
}

fn _live_set_error(str error) {
   _live_error=error
   _live_diagnostics=shader_view.diagnostic_rows(error)
   _live_error_width=-1.0
   _live_error_rows=[]
}

fn _live_layout_errors(f64 width,int font,bool ready) {
   if _live_error_width==width && _live_error_font==font { return }
   _live_error_width=width
   _live_error_font=font
   mut rows=[]
   for item in _live_diagnostics {
      def message=to_str(item.get(0,""))
      def line=int(item.get(1,-1))
      def parts=ready ? [_preview_small(message,width)] : _lsp_wrap(font,message,width,5)
      for part in parts { rows=rows.append([part,line]) }
      if rows.len>=(ready ? 2 : 14) { break }
   }
   _live_error_rows=rows
}

fn _draw_live(dict lay) {
   if _live_path=="" || _current_path()!=_live_path || !lay.contains("md_x") { return }
   def rev=int(_editor_get("content_rev"))
   if rev!=_live_revision {
      _live_due=_live_revision<0 ? 1 : ticks()+350000000
      _live_revision=rev
   }
   if shader_view.completed() {
      _editor_render_wait()
      def result=shader_view.poll(rev)
      if result.len>0 { _live_set_error(result[0]) }
   }
   if _live_due==0 && !shader_view.pending() && _live_error=="" && !shader_view.valid() { _live_due=1 }
   if _live_due>0 && ticks()>=_live_due && !shader_view.pending() {
      _live_set_error(shader_view.start(_current_text(),rev))
      _live_due=0
   }
   def x=float(lay["md_x"]),y=float(lay["md_y"]),w=float(lay["md_w"]),h=float(lay["md_h"])
   def font=int(_editor_get("font_small"))
   _fill_rect(x,y,w,h,C_PANE)
   _fill_rect(x,y,1.0,h,C_LINE_2)
   _flush_rects()
   ui_batch.queue_scissor_push(x,y,w,h)
   if !_live_paused { _live_time=gfx.get_time()-_live_origin }
   def fail=_live_error.len>0
   def ready=shader_view.valid()
   def header=fail ? (ready ? "Last good build" : "Diagnostics") : (shader_view.pending() ? "Compiling…" : (_live_due>0 ? "Editing" : "Vulkan  ·  Fragment"))
   def hdr_w=w-(ready ? 132.0 : 20.0)
   if _live_hdr_key!=header || _live_hdr_w!=hdr_w || _live_hdr_font!=font {
      _live_hdr_key=header
      _live_hdr_w=hdr_w
      _live_hdr_font=font
      _live_hdr_text=_preview_small(header,hdr_w)
   }
   _text(font,_live_hdr_text,x+10.0,y+7.0,fail ? C_TEXT : C_ACCENT)
   if ready {
      _text_center(font,_live_paused ? "Resume" : "Pause",x+w-92.0,y+7.0,C_TEXT)
      _text_center(font,_live_alpha ? "Alpha" : "RGBA",x+w-29.0,y+7.0,C_ACCENT)
      def vh=h-90.0-(fail ? 50.0 : 0.0)
      if vh>0.0 { _=shader_view.queue(x+1.0,y+30.0,w-1.0,vh,_live_time,_live_x,_live_y,_live_tex,_live_alpha) }
   }
   if fail {
      def top=_live_diagnostic_top(h)
      _live_layout_errors(max(1.0,w-28.0),font,ready)
      mut i=0
      for row in _live_error_rows {
         if y+top+float(i+1)*18.0>y+h || (ready && i>=2) { break }
         def tone=int(row.get(1,-1))>=0 ? C_WARN : C_TEXT
         _fill_rect(x+8.0,y+top+float(i)*18.0,2.0,18.0,C_DIAG_ERROR)
         _text(font,to_str(row.get(0,"")),x+16.0,y+top+float(i)*18.0,tone)
         i+=1
      }
   }
   if !ready { ui_batch.queue_scissor_pop() return }
   def width=w*0.5-16.0
   for i in range(2) {
      def left=x+8.0+float(i)*w*0.5
      def value=i==0 ? _live_x : _live_y
      def lbl=shader_view.control_label(i)
      _fill_rect(left,y+h-36.0,width,3.0,C_LINE_2)
      _fill_rect(left,y+h-36.0,width*value,3.0,C_ACCENT)
      mut str ctl_text=""
      if i==0 {
         if _live_ctl0_lbl!=lbl || _live_ctl0_val!=value || _live_ctl0_w!=width || _live_ctl0_font!=font {
            _live_ctl0_lbl=lbl
            _live_ctl0_val=value
            _live_ctl0_w=width
            _live_ctl0_font=font
            _live_ctl0_text=_preview_small(lbl,width-56.0)+"   "+str.to_fixed(value,2)
         }
         ctl_text=_live_ctl0_text
      } else {
         if _live_ctl1_lbl!=lbl || _live_ctl1_val!=value || _live_ctl1_w!=width || _live_ctl1_font!=font {
            _live_ctl1_lbl=lbl
            _live_ctl1_val=value
            _live_ctl1_w=width
            _live_ctl1_font=font
            _live_ctl1_text=_preview_small(lbl,width-56.0)+"   "+str.to_fixed(value,2)
         }
         ctl_text=_live_ctl1_text
      }
      _text(font,ctl_text,left,y+h-57.0,C_TEXT)
   }
   def channel=_live_image=="" ? "Cycle open images" : (_live_tex>0 && _live_tex<1024 ? ospath.basename(_live_image) : "Texture unavailable")
   def ch_w=w-16.0
   if _live_ch_img!=_live_image || _live_ch_tex!=_live_tex || _live_ch_w!=ch_w || _live_ch_font!=font {
      _live_ch_img=_live_image
      _live_ch_tex=_live_tex
      _live_ch_w=ch_w
      _live_ch_font=font
      _live_ch_text=_preview_small("iChannel0   "+channel,ch_w)
   }
   _text(font,_live_ch_text,x+8.0,y+h-23.0,C_MUTED)
   ui_batch.queue_scissor_pop()
}

fn _preview_layout(dict lay) dict {
   def b=ed.current_buffer(_editor_get("st"))
   def kind=to_str(b.get("kind",""))
   def file=_buffer_source_path(b)
   if _live_path!="" && _live_path!=file { _close_live() }
   mut str mode="split"
   if _markdown_buffer() {
      mode=_view_mode()
      if mode=="source" { return lay }
   } elif kind=="shader" {
      def stage=tools.shader_stage(file)
      if stage=="" { return lay }
      if stage!="frag" { lay["action"]="Compile" return lay }
      mode=to_str(b.get("preview_mode","split"))
      if mode=="source" { _close_live() return lay }
      if _live_path=="" {
         _live_path=file
         _live_origin=gfx.get_time()
         _live_paused=false
         _live_alpha=false
      }
      lay["live"]=true
   } else {
      if b.get("readonly",false) && file!="" { lay["action"]="Inspect asset" }
      return lay
   }
   chrome.preview_panes(lay,mode,bool(lay.get("live",false)))
}

fn _markdown_hit(dict lay, f64 mx, f64 my) bool {
   lay.contains("md_x") && widgets.hit(mx,my,float(lay["md_x"]),float(lay["md_y"]),float(lay["md_w"]),float(lay["md_h"]))
}

fn _preview_scroll(int step) {
   if step==0 { return }
   def rows=_editor_values.get("md_rows",[])
   if rows.len==0 { return }
   def first=rows[0]
   mut line=int(first["line"])
   mut offset=float(first.get("inset",0.0))
   if step>0 {
      def row=rows[min(step,rows.len-1)]
      line=int(row["line"])
      offset=float(row.get("inset",0.0))
      if rows.len==1 && line+1<ed.current_lines(_editor_get("st")).len { line+=1 offset=0.0 }
   } else {
      ;; Retain the last measured continuation of wrapped paragraphs when
      ;; returning from the next source line. Hidden rows count as zero.
      def wraps=_editor_values.get("md_wraps",{})
      mut remain=min(100,-step)
      mut height=float(first["height"])
      while remain>0 {
         if offset>0.0 { offset=max(0.0,offset-height) }
         elif line>0 {
            line-=1
            if int(_editor_values.get("md_visible",[]).get(line,0))<0 { continue }
            def known=wraps.get(line,[])
            offset=float(known.get(0,0.0))
            height=float(known.get(1,height))
         } else { break }
         remain-=1
      }
   }
   _editor_values["md_anchor"]=line
   _editor_values["md_offset"]=offset
   _request_full_redraw()
}

fn _preview_selection_text() str {
   def st=_editor_get("st")
   def selection=ed.selection_range(st)
   _=_markdown_fenced_lang_at(int(selection[2]))
   def editing=_editor_values.get("md_edit",false) ? int(st["cursor_line"]) : -1
   md.visible_text(ed.current_lines(st),selection,_editor_values["md_langs"],_editor_values["md_visible"],editing)
}

fn _preview_row_at(f64 my) dict {
   def rows=_editor_values.get("md_rows",[])
   if rows.len==0 { return dict(0) }
   ;; Clamp in the margins so a drag can finish outside the pane.
   mut prev=rows[0]
   for row in rows {
      if my<float(row["y"]) {
         def edge=float(prev["y"])+float(prev["height"])
         if my-edge<float(row["y"])-my { return prev }
      }
      if my<float(row["y"])+float(row["height"]) { return row }
      prev=row
   }
   prev
}

fn _preview_position(dict row,f64 mx) list {
   def li=int(row["line"])
   if row["kind"]=="badges" {
      for badge in row["badges"] {
         if mx<float(badge["x"])+float(badge["w"]) {
            return [int(badge["line"]),int(badge["source_col"])]
         }
      }
      def last=_preview_row_last_line(row)
      return [last,str.utf8_len(to_str(ed.current_lines(_editor_get("st")).get(last,"")))]
   }
   def runs=row["runs"]
   def offsets=row.get("offsets",[])
   def font=int(row["font"])
   mut col=int(row.get("source_col",0))
   mut edge=-1.0
   for i in range(offsets.len) {
      def left=float(runs[i*4+1])
      if i>0 && mx<(edge+left)*0.5 { break }
      def value=to_str(runs[i*4])
      edge=left+_preview_text_width(font,value,max(1.0,gfx.font_cell_advance(font)))
      if mx<edge { return [li,int(offsets[i])+_preview_col_at(font,value,mx-left)] }
      col=int(offsets[i])+str.utf8_len(value)
   }
   [li,col]
}

fn _preview_jump(dict lay,f64 mx,f64 my,bool pointer=false,bool extend=false) int {
   def row=_preview_row_at(my)
   if row.len==0 { return 0 }
   def pos=_preview_position(row,mx)
   def li=int(pos[0]),col=int(pos[1])
   def st=_editor_get("st")
   def line=to_str(ed.current_lines(st).get(li,""))
   _clear_extra_cursors(false)
   _set_focus("editor",false)
   if extend && !ed.selection_valid(st) { _=ed.set_selection_anchor(st) }
   if !extend { _clear_selections() }
   st["cursor_line"]=li
   st["cursor_col"]=col
   _=ed.clamp_cursor(st)
   def marker_x=float(row.get("marker_x",-30.0))
   if !extend && !ed.current_buffer(st).get("readonly",false) && row["first"] &&
   (row["kind"]=="task" || row["kind"]=="done") && widgets.hit(mx,my,marker_x-3.0,float(row["y"]),19.0,float(row["height"])) {
      def at=str.find(line,"[")+1
      if at>0 && at<line.len {
         st["cursor_col"]=at
         _=ed.set_selection_anchor(st)
         st["cursor_col"]=at+1
         _=ed.update_selection(st)
         _=_edit_insert(row["kind"]=="task" ? "x" : " ")
         _editor_values["md_edit"]=false
         return 0
      }
   }
   def now=gfx.get_time()
   def repeat=pointer && !extend && now-float(_editor_values.get("md_time",-1.0))<0.38 &&
   abs(mx-float(_editor_values.get("md_mx",mx)))<4.0 && abs(my-float(_editor_values.get("md_my",my)))<4.0
   def clicks=repeat ? int(_editor_values.get("md_clicks",0))%3+1 : 1
   _editor_values["md_clicks"]=clicks
   _editor_values["md_time"]=pointer && !extend ? now : -1.0
   _editor_values["md_moved"]=false
   _editor_values["md_mx"]=mx
   _editor_values["md_my"]=my
   if extend { _=ed.update_selection(st) }
   elif clicks>1 {
      def bounds=clicks==2 ? md.word_range(line,col) : [0,str.utf8_len(line)]
      st["cursor_col"]=int(bounds[0])
      _=ed.set_selection_anchor(st)
      st["cursor_col"]=int(bounds[1])
      _=ed.update_selection(st)
   } else { _=ed.set_selection_anchor(st) }
   if _editor_values.get("md_edit",false) { _editor_values["md_offset"]=0.0 }
   _editor_values["md_edit"]=false
   _editor_values["md_pointer"]=true
   st["drag_select"]=pointer
   _editor_values["md_anchor"]=int(_editor_values.get("md_start",0))
   _follow_cursor()
   _request_full_redraw()
   0
}

fn _preview_drag(dict lay,f64 mx,f64 my) int {
   def st=_editor_get("st")
   if !lay.contains("md_x") || !st.get("drag_select",false) { return 0 }
   if abs(mx-float(_editor_values["md_mx"]))<2.0 && abs(my-float(_editor_values["md_my"]))<2.0 && !_editor_values.get("md_moved",false) { return 0 }
   _editor_values["md_moved"]=true
   _editor_values["md_time"]=-1.0
   def row=_preview_row_at(my)
   if row.len==0 { return 0 }
   def pos=_preview_position(row,mx)
   st["cursor_line"]=int(pos[0])
   st["cursor_col"]=int(pos[1])
   _=ed.clamp_cursor(st)
   _=ed.update_selection(st)
   def y=float(lay.get("md_y",0.0))
   def step=my<y ? -1 : (my>=y+float(lay.get("md_h",100000.0)) ? 1 : 0)
   if step!=0 && gfx.get_time()>=float(_editor_values.get("md_next_scroll",0.0)) {
      _editor_values["md_next_scroll"]=gfx.get_time()+0.055
      _preview_scroll(step)
   }
   _request_full_redraw()
   0
}

fn _preview_color(str style, str kind) int {
   if style=="link" || style=="image" { return U_CYAN }
   if style=="code" { return U_WARN }
   if style=="strong" || kind=="title" { return U_ACCENT }
   if style=="em" || kind=="heading" { return U_ACCENT_2 }
   if style=="strike" || kind=="done" || kind=="quote" { return U_MUTED }
   U_TEXT
}

fn _all_digits(str s) bool {
   if s.len==0 { return false }
   mut int i=0
   while i<s.len { if !str.ascii_is_digit(load8(s,i)) { return false } i+=1 }
   true
}

fn _markdown_image_path(str destination) str {
   if destination=="" || destination.len>4096 || str.startswith(destination,"//") { return "" }
   def target=encoding.percent_decode(destination)
   if str.find(target,":")>=0 && !ospath.is_abs(target) { return "" }
   if str.startswith(str.lower(target),"http:") || str.startswith(str.lower(target),"https:") || str.startswith(str.lower(target),"file:") { return "" }
   def file=_current_path()
   def base=file=="" ? getcwd() : ospath.dirname(file)
   def path=ospath.normalize(ospath.is_abs(target) ? target : ospath.join(base,target))
   if session.file_kind(path)!="image" { return "" }
   if osfs.is_file(path) { return path }
   ;; Project pages write image paths from the repository root, so a page kept
   ;; in a subfolder looks for `etc/logo.svg` or `/etc/logo.svg` in its parents.
   def inner=str.startswith(target,"/") ? str._substr(target,1,target.len) : target
   if inner=="" || str.startswith(inner,"..") { return "" }
   mut dir=base
   for _ in range(12) {
      def candidate=ospath.normalize(ospath.join(dir,inner))
      if osfs.is_file(candidate) { return candidate }
      def up=ospath.dirname(dir)
      if up==dir || up=="" { break }
      dir=up
   }
   ""
}

fn _preview_text_width(int font,str value,f64 advance) f64 {
   ;; The flat renderer draws the hinted atlas advances. Shaped measurement
   ;; can be narrower, especially for spaces at inline span boundaries.
   if str.ascii_all_printable(value) && font!=int(_editor_get("font_small")) { return float(value.len)*advance }
   def measured=_measure_ui(font,value,advance*float(str.utf8_len(value)))
   measured>0.0 ? measured : advance*float(str.utf8_len(value))
}

fn _preview_col_at(int font,str value,f64 x) int {
   if x<=0.0 { return 0 }
   def advance=max(1.0,gfx.font_cell_advance(font))
   mut lo=0
   mut hi=str.utf8_len(value)
   while lo<hi {
      def mid=(lo+hi)/2
      def a=_preview_text_width(font,str.utf8_slice(value,0,mid),advance)
      def b=_preview_text_width(font,str.utf8_slice(value,0,mid+1),advance)
      if x<(a+b)*0.5 { hi=mid } else { lo=mid+1 }
   }
   lo
}

fn _preview_center_row(dict row,bool centered,f64 left,f64 right,f64 used) dict {
   ;; Shift the completed visual row and all decoration geometry together;
   ;; source offsets remain unchanged for click-to-edit and wrapping.
   if !centered || used<=left || used>=right { return row }
   def dx=_snap_px((right-used)*0.5)
   def runs=row["runs"]
   mut int i=1
   while i<runs.len {
      runs[i]=float(runs[i])+dx
      i+=4
   }
   for mark in row["marks"] { mark[1]=float(mark[1])+dx }
   if row.contains("marker_x") { row["marker_x"]=float(row["marker_x"])+dx }
   row
}

fn _preview_row_last_line(dict row) int { int(row.get("last_line",row["line"])) }

fn _preview_center_rows(list lines) list {
   def key=to_str([_editor_get("content_rev"),_editor_get("st").get("active",0)])
   if key!=_editor_values.get("md_center_key","") {
      _editor_values["md_center_key"]=key
      _editor_values["md_center_rows"]=borrow(md.center_rows(lines))
   }
   _editor_values.get("md_center_rows",[])
}

fn _preview_badge_fit(int font,str value,f64 width,f64 advance) str {
   if width<=0.0 { return "" }
   if _preview_text_width(font,value,advance)<=width { return value }
   def suffix="..."
   if _preview_text_width(font,suffix,advance)>width { return "" }
   mut int lo=0
   mut int hi=str.utf8_len(value)
   while lo<hi {
      def mid=(lo+hi+1)/2
      if _preview_text_width(font,str.utf8_slice(value,0,mid)+suffix,advance)<=width { lo=mid }
      else { hi=mid-1 }
   }
   str.utf8_slice(value,0,lo)+suffix
}

fn _preview_badge_metrics(dict badge,int font,f64 available) dict {
   mut label=to_str(badge.get("label",""))
   mut message=to_str(badge.get("message",""))
   _=gfx.font_prepare(font,label+message+"...")
   def adv=max(1.0,float(_editor_get("FONT_SMALL_ADV")))
   def pad=min(7.0,available*0.10)
   mut lw=label=="" ? 0.0 : float(ceil(_preview_text_width(font,label,adv)+pad*2.0))
   mut mw=float(ceil(_preview_text_width(font,message,adv)+pad*2.0))
   ;; A lone very long badge must not spill out of a narrow split preview.
   ;; Allocate the clipped width to both fields, then fit their text.
   if lw+mw>available {
      if lw>0.0 {
         lw=min(available*0.68,max(available*0.32,available*lw/(lw+mw)))
         label=_preview_badge_fit(font,label,max(0.0,lw-pad*2.0),adv)
      }
      mw=max(0.0,available-lw)
      message=_preview_badge_fit(font,message,max(0.0,mw-pad*2.0),adv)
   }
   badge["label"]=label
   badge["message"]=message
   badge["label_w"]=lw
   badge["w"]=lw+mw
   badge
}

fn _preview_badge_line(list lines,int li,int editing,int font,f64 available) list {
   if li==editing || li>=lines.len { return [] }
   def line=to_str(lines[li])
   if str.find(line,"![")<0 || _markdown_fenced_lang_at(li)!="" { return [] }
   def prefix=int(_editor_values.get("md_visible",[]).get(li,0))
   if prefix<0 { return [] }
   def visible=prefix>0 ? str._substr(line,prefix,line.len) : line
   def block=md.block(visible)
   if block[0]!="text" { return [] }
   def body=to_str(block[1])
   def int base=int(max(0,str.find_from(line,body,prefix)))
   mut badges=[]
   for piece in md.spans(body) {
      if piece[1]=="text" && str.strip(to_str(piece[0]))=="" { continue }
      if piece[1]!="image" { return [] }
      def badge=md.badge(to_str(piece.get(3,"")))
      ;; Unsupported dynamic/remote images keep the existing alt-text
      ;; fallback. Only a parser-validated static badge reaches drawing.
      if !is_dict(badge) || badge.len==0 { return [] }
      badge["line"]=li
      def int source=base+int(piece[2])
      badge["source_col"]=__box_i64(str.utf8_len(str._substr(line,0,source)))
      badges=badges.append(_preview_badge_metrics(badge,font,available))
   }
   badges
}

fn _preview_badge_foreground(any color) int {
   ;; Dark text on very light shields, otherwise white. Both colors are
   ;; opaque and independent of the editor's light/dark theme.
   def light=0.2126*_color_at(color,0)+0.7152*_color_at(color,1)+0.0722*_color_at(color,2)
   light>0.61 ? _pack(gfx.color_hex("181818")) : _pack(gfx.color_hex("ffffff"))
}

fn _preview_badge_row(list badges,int font,f64 left,f64 right,f64 yy,f64 bh,f64 used,bool centered) dict {
   def gap=6.0
   mut xx=centered ? left+_snap_px(max(0.0,right-left-used)*0.5) : left
   mut runs=[]
   def adv=max(1.0,float(_editor_get("FONT_SMALL_ADV")))
   for badge in badges {
      def bw=float(badge["w"]),lw=float(badge["label_w"])
      def label=to_str(badge["label"]),message=to_str(badge["message"])
      def lc=gfx.color_hex(to_str(badge.get("label_color","555555")))
      def mc=gfx.color_hex(to_str(badge.get("color","9f9f9f")))
      badge["x"]=xx
      badge["y"]=yy+2.0
      badge["h"]=bh
      badge["lc"]=_pack(lc)
      badge["mc"]=_pack(mc)
      def ty=_row_text_y(font,yy+2.0,bh)
      if label!="" && lw>0.0 {
         def lx=xx+max(0.0,(lw-_preview_text_width(font,label,adv))*0.5)
         runs=_append_text_run(runs,label,lx,ty,_preview_badge_foreground(lc))
      }
      if message!="" && bw>lw {
         def mx=xx+lw+max(0.0,(bw-lw-_preview_text_width(font,message,adv))*0.5)
         runs=_append_text_run(runs,message,mx,ty,_preview_badge_foreground(mc))
      }
      xx+=bw+gap
   }
   {"line":badges[0]["line"],"last_line":badges[badges.len-1]["line"],
      "y":yy,"height":bh+6.0,"kind":"badges","font":font,"runs":runs,
      "offsets":[],"marks":[],"first":true,"badges":badges}
}

;; Cache only the visible rows, with their original document indices. Resizing
;; or editing reflows text without inserting hard breaks into the buffer.
fn _preview_rows(list lines, int start, f64 x, f64 y, f64 w, f64 h,f64 skip=0.0) list {
   def font=int(_editor_get("font_body"))
   def title=int(_editor_get("font_title"))
   def small=int(_editor_get("font_small"))
   def editing=_editor_values.get("md_edit",false) ? int(_editor_get("st").get("cursor_line",0)) : -1
   def filename=to_str(ed.current_buffer(_editor_get("st")).get("name",""))
   def key=[_editor_get("content_rev"),_editor_get("st").get("active",0),start,x,y,w,h,font,title,small,editing,skip]
   def cache_key=to_str(key)
   if cache_key==_editor_values.get("md_key","") { return _editor_values.get("md_rows",[]) }
   def bottom=y+h
   if w<=2.0 || h<=2.0 { return [] }
   ;; Reflow can rasterize new glyphs and upload document images. On GL the
   ;; producer must own the context for that work, not just wait for an idle
   ;; worker. A stable preview reuses its rows without a context handoff.
   _editor_render_wait()
   def resume=!!_render_thread_handle && gfx.get_active_backend_name()=="opengl"
   if resume { _editor_render_stop() }
   defer { if resume { _start_render_worker() } }
   def centers=_preview_center_rows(lines)
   mut rows=[]
   mut yy=y+14.0-skip
   mut li=start
   ;; Blank rows separated only by hidden HTML comments collapse into one
   ;; gap (README metadata comments otherwise left a tall empty band).
   mut bool after_space=false
   while li<lines.len && yy<bottom {
      def line=to_str(lines.get(li,""))
      def fenced=_markdown_fenced_lang_at(li)
      def prefix=int(_editor_values.get("md_visible",[]).get(li,0))
      if prefix<0 && li!=editing { li+=1 continue }
      def visible=prefix>0 && li!=editing ? str._substr(line,prefix,line.len) : line
      def marker=_markdown_fence_marker(visible)
      def block=li==editing && fenced=="" ? ["edit",line] :
      (marker!=0 && fenced=="" ? ["fence",_markdown_fence_lang(visible)] : md.block(visible,fenced.len>0))
      def str kind=to_str(block[0])
      if kind=="hidden" { li+=1 continue }
      if kind=="space" && after_space { li+=1 continue }
      after_space=kind=="space"
      def centered=li!=editing && bool(centers.get(li,false))
      def heading=kind=="title" || kind=="heading"
      def face=heading ? title : (kind=="fence" ? int(_editor_get("font_small")) : font)
      if str.utf8_len(line)!=line.len { _=gfx.font_prepare(face,line) }
      if heading && rows.len>0 { yy+=kind=="title" ? 13.0 : 9.0 }
      def lh=heading ? max(float(_line_h())+9.0,float(_editor_get("font_title_size"))+10.0) : float(_line_h())+(kind=="code" ? 1.0 : 4.0)
      def step=kind=="space" ? lh*0.42 : (kind=="rule" || kind=="table_rule" || (kind=="fence" && block[1]=="") ? 7.0 : lh)
      def indent=kind=="ordered" ? max(22.0,_measure_ui(font,to_str(block.get(2,"")),22.0)+10.0) : ((kind=="task" || kind=="done" || kind=="bullet") ? 22.0 : (kind=="quote" || kind=="code" ? 12.0 : 0.0))
      def pad=min(18.0,w*0.08)
      def right=x+w-pad
      mut depth=0
      if kind=="bullet" || kind=="task" || kind=="done" || kind=="ordered" {
         while depth<visible.len && load8(visible,depth)==32 { depth+=1 }
      }
      def marker_x=x+pad+min(float(depth)*5.5,w*0.25)
      def left=min(right-1.0,marker_x+indent)
      def adv=max(1.0,heading ? gfx.font_cell_advance(face) : (kind=="fence" ? float(_editor_get("FONT_SMALL_ADV")) : float(_editor_get("FONT_BODY_ADV"))))
      if kind=="text" && li!=editing {
         def available=max(1.0,right-left)
         mut pending=_preview_badge_line(lines,li,editing,small,available)
         if pending.len>0 {
            def bh=max(20.0,float(_editor_get("font_small_size"))+8.0)
            mut badges=[]
            mut f64 used=0.0
            ;; Coalesce consecutive badge-only source lines, preserving
            ;; each badge's source coordinates. Wrap whole badges, not
            ;; their individual text fragments.
            while pending.len>0 && yy<bottom {
               for badge in pending {
                  def bw=float(badge["w"])
                  if badges.len>0 && used+6.0+bw>available {
                     rows=rows.append(_preview_badge_row(badges,small,left,right,yy,bh,used,centered))
                     yy+=bh+6.0
                     badges=[]
                     used=0.0
                     if yy>=bottom { break }
                  }
                  used+=bw+(badges.len>0 ? 6.0 : 0.0)
                  badges=badges.append(badge)
               }
               li+=1
               if yy>=bottom || li>=lines.len || li==editing || bool(centers.get(li,false))!=centered { break }
               pending=_preview_badge_line(lines,li,editing,small,available)
            }
            if badges.len>0 && yy<bottom {
               rows=rows.append(_preview_badge_row(badges,small,left,right,yy,bh,used,centered))
               yy+=bh+6.0
            }
            continue
         }
      }
      if kind=="table" {
         def cells=md.table_cells(visible)
         def cols=max(1,cells.len)
         def cell_w=(right-left)/float(cols)
         def header=li+1<lines.len && md.block(to_str(lines[li+1]))[0]=="table_rule"
         mut bands=[]
         for j in range(cells.len) {
            def cell=cells[j]
            def origin=left+float(j)*cell_w+6.0
            def limit=origin+max(adv,cell_w-12.0)
            mut xx=origin
            mut band=0
            for piece in md.spans(to_str(cell[0])) {
               def int at=prefix+int(cell[1])+int(piece[2])
               def source=str.utf8_len(str._substr(line,0,at))
               def value=to_str(piece[0])
               def count=str.utf8_len(value)
               def style=to_str(piece[1])
               mut pos=0
               while pos<count && yy+float(band)*lh<bottom {
                  if xx+adv>limit && xx>origin { band+=1 xx=origin continue }
                  if bands.len<=band { bands=bands.append({"line":li,"y":yy+float(band)*lh,"height":lh,"kind":kind,"font":face,"runs":[],"offsets":[],"marks":[],"first":band==0,"header":header,"cols":cols}) }
                  def r=bands[band]
                  mut stop=min(count,pos+max(1,int((limit-xx)/adv)))
                  mut part=str.utf8_slice(value,pos,stop)
                  while stop>pos+1 && _preview_text_width(face,part,adv)>limit-xx {
                     stop-=1
                     part=str.utf8_slice(value,pos,stop)
                  }
                  if stop<count {
                     def space=str.find_last(part," ")
                     if space>0 {
                        part=str._substr(part,0,space+1)
                        stop=pos+str.utf8_len(part)
                     } elif xx>origin { band+=1 xx=origin continue }
                  }
                  def width=_preview_text_width(face,part,adv)
                  r["offsets"]=r["offsets"].append(__box_i64(source+pos))
                  r["runs"]=_append_text_run(r["runs"],part,xx,_row_text_y(face,float(r["y"]),lh),header ? U_ACCENT : _preview_color(style,kind))
                  if style=="link" || style=="code" || style=="strike" { r["marks"]=r["marks"].append([style,xx,width]) }
                  xx+=width
                  pos=stop
                  if pos<count { band+=1 xx=origin }
               }
            }
         }
         for band in bands { rows=rows.append(band) }
         yy+=lh*float(max(1,bands.len))
         li+=1
         continue
      }
      def raw=kind=="code" || kind=="edit"
      def center_text=centered && (heading || kind=="text")
      def body=to_str(block[1])
      mut int base=0
      if !raw && body!="" { base=int(max(0,str.find_from(line,body,max(0,prefix)))) }
      def ascii=raw || str.ascii_all_printable(line)
      def pieces=raw ? (_highlight_on(line) ? _syntax_runs(filename,line,li) : [[line,syntax.TOK_TEXT,0]]) : md.spans(body)
      mut int source_col=0
      mut offsets=[]
      mut xx=left
      mut runs=[]
      mut decorations=[]
      mut first=true
      for piece in pieces {
         mut value=to_str(piece[0])
         def style=raw ? "syntax" : to_str(piece[1])
         def color=raw ? _pack(_body_run_color(int(piece[1]))) : (kind=="fence" ? U_MUTED : _preview_color(style,kind))
         mut int source=source_col
         if !raw {
            source=base+int(piece[2])
            if !ascii { source=str.utf8_len(str._substr(line,0,source)) }
         }
         if style=="image" {
            def destination=to_str(piece.get(3,""))
            def badge=md.badge(destination)
            if is_dict(badge) && badge.len>0 {
               ;; Mixed prose/image lines use the ordinary image flow,
               ;; but still render recognized static badges locally.
               if runs.len>0 {
                  rows=rows.append(_preview_center_row({"line":li,"y":yy,"height":lh,"kind":kind,"font":face,"runs":runs,"offsets":offsets,"marks":decorations,"first":first},center_text,left,right,xx))
                  runs=[] offsets=[] decorations=[] first=false
                  yy+=lh xx=left
               }
               if yy>=bottom { break }
               badge["line"]=li
               def int badge_source=base+int(piece[2])
               badge["source_col"]=__box_i64(str.utf8_len(str._substr(line,0,badge_source)))
               def fitted=_preview_badge_metrics(badge,small,max(1.0,right-left))
               def bh=max(20.0,float(_editor_get("font_small_size"))+8.0)
               rows=rows.append(_preview_badge_row([fitted],small,left,right,yy,bh,float(fitted["w"]),center_text))
               yy+=bh+6.0
               first=false
               continue
            }
            def path=_markdown_image_path(destination)
            def tex=path!="" ? _image_preview_tex(path) : -1
            def size=tex>0 ? gfx.texture_size(tex) : [0,0]
            def iw=float(size.get(0,0)),ih=float(size.get(1,0))
            if iw>0.0 && ih>0.0 {
               if runs.len>0 {
                  rows=rows.append(_preview_center_row({"line":li,"y":yy,"height":lh,"kind":kind,"font":face,"runs":runs,"offsets":offsets,"marks":decorations,"first":first},center_text,left,right,xx))
                  runs=[] offsets=[] decorations=[] first=false
                  yy+=lh xx=left
               }
               ;; `![alt|150](src)` (also what a README `<img width="150">`
               ;; becomes) asks for that display width in pixels.
               mut f64 want_w=iw
               def bar=str.find_last(value,"|")
               if bar>=0 && bar+1<value.len {
                  def hint=str._substr(value,bar+1,value.len)
                  if hint.len<6 && _all_digits(hint) && int(hint)>0 { want_w=float(int(hint)) }
               }
               def scale=min(want_w/iw,min(max(1.0,right-left)/iw,max(1.0,min(want_w==iw ? 320.0 : 2048.0,h*0.55))/ih))
               def dw=iw*scale,dh=ih*scale
               def image_y=yy+4.0
               def image_x=center_text ? left+_snap_px(max(0.0,right-left-dw)*0.5) : left
               rows=rows.append({"line":li,"y":yy,"height":dh+8.0,"kind":"image","font":face,"runs":[],"offsets":[],"marks":[],"first":first,"marker_x":marker_x,"texture":tex,"image_rect":[image_x,image_y,dw,dh],"source_col":source})
               yy+=dh+8.0
               first=false
               continue
            }
            ;; The width in `alt|150` sizes the picture, it is not a caption.
            def bar=str.find_last(value,"|")
            if bar>=0 && bar+1<value.len && _all_digits(str._substr(value,bar+1,value.len)) { value=str._substr(value,0,bar) }
            if value=="" { value="Image" }
         }
         def int count=str.utf8_len(value)
         source_col+=count
         mut int pos=0
         while pos<count && yy<bottom {
            def cap=int(max(1.0,(right-xx)/adv))
            mut stop=int(min(count,pos+cap))
            mut part=str.utf8_slice(value,pos,stop)
            ;; Measure actual pixels for wide Unicode and proportional fonts.
            while stop>pos+1 && _preview_text_width(face,part,adv)>right-xx {
               stop-=1
               part=str.utf8_slice(value,pos,stop)
            }
            if stop<count && !raw {
               def space=str.find_last(part," ")
               if space>0 {
                  part=str._substr(part,0,space+1)
                  stop=pos+str.utf8_len(part)
               } elif xx>left { stop=pos part="" }
            }
            if part.len>0 {
               def width=_preview_text_width(face,part,adv)
               offsets=offsets.append(__box_i64(source+pos))
               runs=_append_text_run(runs,part,xx,_row_text_y(face,yy,lh),color)
               if style=="link" || style=="strike" || style=="code" { decorations=decorations.append([style,xx,width]) }
               xx+=width
            }
            pos=stop
            if pos<count || xx>=right-1.0 {
               rows=rows.append(_preview_center_row({"line":li,"y":yy,"height":lh,"kind":kind,"font":face,"runs":runs,"offsets":offsets,"marks":decorations,"first":first,"marker":block.get(2,""),"marker_x":marker_x},center_text,left,right,xx))
               runs=[] offsets=[] decorations=[] first=false
               yy+=lh xx=left
            }
         }
         if yy>=bottom { break }
      }
      if first || runs.len>0 {
         rows=rows.append(_preview_center_row({"line":li,"y":yy,"height":step,"kind":kind,"font":face,"runs":runs,"offsets":offsets,"marks":decorations,"first":first,"marker":block.get(2,""),"marker_x":marker_x},center_text,left,right,xx))
         yy+=step
      }
      if heading { yy+=kind=="title" ? 8.0 : 3.0 }
      li+=1
   }
   def geometry=to_str([_editor_get("content_rev"),_editor_get("st").get("active",0),w,h,font,title,small,editing])
   if _editor_values.get("md_geometry","")!=geometry {
      _editor_values["md_geometry"]=geometry
      _editor_values["md_wraps"]={}
   }
   def wraps=_editor_values["md_wraps"]
   mut last=-1
   mut origin=0.0
   mut shown=[]
   for row in rows {
      def line=int(row["line"])
      def top=float(row["y"])
      if last!=line { last=line origin=top }
      def inset=top-origin
      row["inset"]=inset
      if inset>0.0 { wraps[line]=[inset,row["height"]] }
      if top>=y+13.5 { shown=shown.append(row) }
   }
   rows=shown
   _editor_values["md_key"]=cache_key
   _editor_values["md_rows"]=borrow(rows)
   rows
}

fn _preview_paint_selection(dict row,list selection) {
   def li=int(row["line"])
   if li<int(selection[0]) || li>int(selection[2]) { return }
   def face=int(row["font"])
   def runs=row["runs"]
   def offsets=row.get("offsets",[])
   def adv=max(1.0,gfx.font_cell_advance(face))
   for i in range(offsets.len) {
      def value=to_str(runs[i*4])
      def start=int(offsets[i])
      def n=str.utf8_len(value)
      def a=li==int(selection[0]) ? max(0,int(selection[1])-start) : 0
      def b=li==int(selection[2]) ? min(n,int(selection[3])-start) : n
      if b<=a { continue }
      def x=float(runs[i*4+1])
      def left=_preview_text_width(face,str.utf8_slice(value,0,a),adv)
      def right=_preview_text_width(face,str.utf8_slice(value,0,b),adv)
      _fill_rect(x+left,float(row["y"])+1.0,max(1.0,right-left),float(row["height"])-2.0,C_SELECT)
   }
}

fn _draw_markdown(dict lay, bool caret) int {
   if !lay.contains("md_x") { return 0 }
   def pane_x=float(lay["md_x"]), y=float(lay["md_y"])
   def pane_w=float(lay["md_w"]), h=float(lay["md_h"])
   def w=min(pane_w,104.0*float(_editor_get("FONT_BODY_ADV"))+36.0)
   def x=pane_x+_snap_px((pane_w-w)*0.5)
   if w<=2.0 || h<=2.0 { return 0 }
   def lines=ed.current_lines(_editor_get("st"))
   def cursor=int(_editor_get("st").get("cursor_line",0))
   def scroll=int(_editor_get("st").get("scroll",0))
   def sync=to_str([_editor_get("content_rev"),_editor_get("st").get("active",0),scroll,cursor])
   if sync!=_editor_values.get("md_sync","") {
      _editor_values["md_sync"]=sync
      if !_editor_values.get("md_pointer",false) { _editor_values["md_anchor"]=-1 }
   }
   def anchor=int(_editor_values.get("md_anchor",-1))
   mut start=anchor<0 ? scroll : anchor
   if anchor<0 && lay.get("preview_only",false) && (_editor_values.get("md_edit",false) || _editor_values.get("md_keyboard",false)) {
      start=min(cursor,int(_editor_values.get("md_start",scroll)))
   }
   if anchor<0 || float(_editor_values.get("md_width",w))!=w { _editor_values["md_offset"]=0.0 }
   _editor_values["md_width"]=w
   def offset=float(_editor_values.get("md_offset",0.0))
   mut rows=_preview_rows(lines,start,x,y,w,h,offset)
   if offset>0.0 && rows.len==0 {
      _editor_values["md_offset"]=0.0
      rows=_preview_rows(lines,start,x,y,w,h)
   }
   if anchor<0 && _editor_get("st").get("scroll_follow",true) && rows.len>0 && _preview_row_last_line(rows[rows.len-1])<cursor {
      start=max(0,cursor-3)
      rows=_preview_rows(lines,start,x,y,w,h)
      if rows.len>0 && _preview_row_last_line(rows[rows.len-1])<cursor { start=cursor rows=_preview_rows(lines,start,x,y,w,h) }
   }
   _editor_values["md_start"]=start
   def selection=ed.selection_valid(_editor_get("st")) ? ed.selection_range(_editor_get("st")) : []
   _fill_rect(pane_x,y,pane_w,h,C_PANE)
   _fill_rect(pane_x,y,1.0,h,C_LINE_2)
   _fill_rect(pane_x,y,pane_w,1.0,C_LINE_2)
   _flush_rects()
   ui_batch.queue_scissor_push(x+1.0,y+1.0,max(1.0,w-2.0),max(1.0,h-2.0))
   mut list run_buttons=[]
   for row in rows {
      def yy=float(row["y"]), lh=float(row["height"])
      def str kind=to_str(row["kind"])
      if int(row["line"])<=cursor && _preview_row_last_line(row)>=cursor { _fill_rect(x+1.0,yy,2.0,lh,C_ACCENT) }
      if kind=="badges" {
         for badge in row["badges"] {
            def bx=float(badge["x"]),by=float(badge["y"]),bw=float(badge["w"]),bh=float(badge["h"]),lw=float(badge["label_w"])
            if lw>0.0 { _fill_rect(bx,by,lw,bh,int(badge["lc"])) }
            if bw>lw { _fill_rect(bx+lw,by,bw-lw,bh,int(badge["mc"])) }
         }
      }
      if kind=="code" || kind=="fence" || kind=="quote" {
         _fill_rect(x+12.0,yy,w-24.0,lh,C_PANE_2)
         _fill_rect(x+12.0,yy,3.0,lh,kind=="quote" ? C_ACCENT : C_LINE_2)
      }
      if kind=="fence" && _preview_runnable_fence(lines,int(row["line"])) {
         def sf=int(_editor_get("font_small"))
         def label=">  Run"
         def bw=_measure_ui(sf,label,48.0)+16.0
         def bh=max(16.0,lh-4.0)
         def bx=x+w-14.0-bw
         def by=yy+(lh-bh)*0.5
         _fill_rect(bx,by,bw,bh,C_ACTIVE_LINE)
         _fill_rect(bx,by,2.0,bh,C_ACCENT)
         run_buttons=run_buttons.append([bx,by,bw,bh,int(row["line"]),label,sf])
      }
      if kind=="title" { _fill_rect(x+18.0,yy+lh-1.0,w-36.0,1.0,C_LINE_2) }
      if kind=="table" {
         def header=bool(row.get("header",false))
         def cols=int(row.get("cols",1))
         def cell_w=(w-2.0*min(18.0,w*0.08))/float(cols)
         def edge=x+min(18.0,w*0.08)
         if header || int(row["line"])%2==0 { _fill_rect(edge,yy,cell_w*float(cols),lh,header ? C_ACTIVE_LINE : C_PANE_2) }
         for j in range(cols+1) { _fill_rect(edge+float(j)*cell_w,yy,1.0,lh,C_LINE_2) }
      }
      if int(row["line"])==cursor && selection.len==0 {
         if _editor_values.get("md_edit",false) { _fill_rect(x+3.0,yy,w-6.0,lh,C_ACTIVE_LINE) }
         if caret && (_editor_values.get("md_edit",false) || _editor_values.get("md_pointer",false) || _editor_values.get("md_keyboard",false)) {
            def col=int(_editor_get("st").get("cursor_col",0))
            def offsets=row.get("offsets",[])
            def runs=row["runs"]
            mut xx=x+(kind=="code" ? 30.0 : 18.0)
            mut visible=offsets.len==0 && (kind=="edit" || kind=="space" || kind=="code")
            for i in range(offsets.len) {
               def value=to_str(runs[i*4])
               def n=col-int(offsets[i])
               if n>=0 && (n<str.utf8_len(value) || (n==str.utf8_len(value) && (i+1==offsets.len || col<int(offsets[i+1])))) {
                  def face=int(row["font"])
                  xx=float(runs[i*4+1])+_preview_text_width(face,str.utf8_slice(value,0,n),max(1.0,gfx.font_cell_advance(face)))
                  visible=true
               }
            }
            if visible { _fill_rect(xx,yy+1.0,2.0,lh-2.0,C_ACCENT) }
         }
      }
      if kind=="rule" || kind=="table_rule" { _fill_rect(x+min(18.0,w*0.08),yy+lh*0.5,max(0.0,w-36.0),1.0,C_LINE_2) }
      def marker_x=float(row.get("marker_x",x+min(18.0,w*0.08)))
      if row["first"] && kind=="bullet" { _fill_rect(marker_x+4.0,yy+lh*0.5-2.0,4.0,4.0,C_ACCENT) }
      if row["first"] && (kind=="task" || kind=="done") {
         _stroke_rect(marker_x,yy+lh*0.5-6.0,12.0,12.0,C_ACCENT,1.0)
         if kind=="done" { _fill_rect(marker_x+3.0,yy+lh*0.5-3.0,6.0,6.0,C_ACCENT) }
      }
      for mark in row["marks"] {
         if mark[0]=="code" { _fill_rect(float(mark[1]),yy+1.0,float(mark[2]),lh-2.0,C_LINE_2) }
         else { _fill_rect(float(mark[1]),yy+(mark[0]=="strike" ? lh*0.5 : lh-2.0),float(mark[2]),1.0,mark[0]=="strike" ? C_MUTED : C_CYAN) }
      }
      if selection.len==4 { _preview_paint_selection(row,selection) }
   }
   _flush_rects()
   for row in rows {
      if row["kind"]=="image" {
         def r=row["image_rect"]
         _draw_tex_rect(int(row["texture"]),float(r[0]),float(r[1]),float(r[2]),float(r[3]))
      }
      if row["first"] && row["kind"]=="ordered" {
         _text(int(row["font"]),to_str(row.get("marker","")),float(row.get("marker_x",x+min(18.0,w*0.08))),_row_text_y(int(row["font"]),float(row["y"]),float(row["height"])),C_ACCENT)
      }
      if row["runs"].len>0 { ui_batch.queue_text_runs_flat_colors(int(row["font"]),row["runs"]) }
   }
   for b in run_buttons {
      def sf=int(b[6])
      _text(sf,to_str(b[5]),float(b[0])+8.0,_row_text_y(sf,float(b[1]),float(b[3])),C_TEXT)
   }
   _editor_values["md_run_rects"]=run_buttons
   ui_batch.queue_scissor_pop()
   0
}

fn _preview_runnable_fence(list lines,int li) bool {
   "True for the opening fence of a Nytrix code block (```ny / ```nytrix)."
   if li<0 || li>=lines.len { return false }
   if _markdown_fenced_lang_at(li)!="" { return false }
   def lang=str.lower(str.strip(_markdown_fence_lang(str.strip(to_str(lines[li])))))
   lang=="ny" || lang=="nytrix"
}

fn _preview_run_click(f64 mx,f64 my) bool {
   "Runs the Nytrix code block whose Run button is under the pointer."
   for b in _editor_values.get("md_run_rects",[]) {
      if !widgets.hit(mx,my,float(b[0]),float(b[1]),float(b[2]),float(b[3])) { continue }
      def lines=ed.current_lines(_editor_get("st"))
      def open=int(b[4])
      mut list body=[]
      mut int i=open+1
      while i<lines.len {
         def l=to_str(lines[i])
         if _markdown_fence_marker(str.strip(l))!=0 && _markdown_fence_lang(str.strip(l))=="" { break }
         body=body.append(l)
         i+=1
      }
      def path=_current_path()
      def base=path=="" ? ospath.join(getcwd(),"snippet") : path
      ;; The runner picks the interpreter from the extension, so run the
      ;; block as a .ny file next to the document (relative `use` works).
      def src=ospath.join(ospath.dirname(base),ospath.basename(base)+"-L"+to_str(open+1)+".ny")
      def res=runner.run_text(src,str.join(body,"\n"),"block")
      _editor_values["st"]=session.set_output_buffer(_editor_get("st"),runner.output_name(src),runner.output_text(res))
      _status(res.get("ok",false) ? "ran block at line "+to_str(open+1) : "block at line "+to_str(open+1)+" exit "+to_str(int(res.get("code",0))))
      _follow_cursor()
      _touch_content()
      return true
   }
   false
}

fn _draw_editor(dict lay, bool caret) int {
   _editor_values["inlay_hit_rects"] = []
   def x = float(lay.get("edit_x", 0.0))
   def y = float(lay.get("edit_y", 0.0))
   def w = float(lay.get("edit_w", 0.0))
   def h = float(lay.get("edit_h", 0.0))
   def st = _editor_get("st")
   def font_body_ed = int(_editor_get("font_body"))
   def font_small_ed = int(_editor_get("font_small"))
   def rows = _code_visible_rows(h)
   def cur_buf = ed.current_buffer(st)
   def lines = ed.current_lines(st)
   def view = _fold_visible_indices(lines)
   _sync_scroll(rows, lines.len, view)
   _editor_values["code_lens_rects"] = []
   _editor_values["fold_rects"] = []
   _find_refresh_if_needed()
   _fill_rect(x, y, w, h, C_PANE)
   _stroke_rect(x, y, w, h, C_LINE, 1.0)
   def div_x = float(lay.get("divider_x", x - 9.0))
   _fill_rect(div_x - 1.0, y, 2.0, h, st.get("drag_divider", false) ? C_ACCENT : C_LINE)
   if _draw_image_preview(lay, cur_buf) { return 0 }
   ;; Long lines, selections and carets stay inside the text viewport.
   def right_pad = view.len > rows ? 14.0 : 1.0
   ;; Follow the caret past the right edge, including in the narrow source
   ;; pane. The same offset is used by hit testing and selection.
   def cursor_row = int(st.get("cursor_line",0))
   def cursor_col = int(st.get("cursor_col",0))
   def gutter = _line_text_x(lay) - x + float(lay.get("scroll_x",0.0))
   def width = max(1.0,w-gutter-right_pad-10.0)
   def caret_x = _visual_prefix(to_str(lines.get(cursor_row,"")),cursor_row,cursor_col)
   def dx = max(0.0,caret_x-width)
   lay["scroll_x"]=dx
   _editor_values["scroll_x"]=dx
   def inset=dx>0.0 ? gutter : 0.0
   ui_batch.queue_scissor_push(x+inset, y, max(1.0, w - right_pad-inset), h)
   def text_x = _line_text_x(lay)
   def filename = to_str(cur_buf.get("name", ""))
   def scroll = int(st.get("scroll", 0))
   def int start_vis = _fold_first_visible_at_or_after(view, scroll)
   mut line_runs = []
   mut text_runs = []
   def show_numbers = bool(st.get("show_line_numbers", true))
   def show_guides = bool(st.get("show_indent_guides", false))
   def draw_limit = _line_limit(lay)
   def big_file = _buffer_is_big(lines)
   def selection_ranges = _selection_ranges_active()
   def bool folded_view = view.len != lines.len
   def int cursor_screen = _fold_visible_index(view, cursor_row) - start_vis
   if cursor_screen >= 0 && cursor_screen < rows {
      def cy0 = _editor_row_y(y, cursor_screen)
      _fill_rect(x + 1.0, cy0, w - 2.0, _line_h(), C_ACTIVE_LINE)
   }
   if show_guides || selection_ranges.len > 0 || folded_view {
      mut i = 0
      while i < rows && start_vis + i < view.len {
         def li = int(view.get(start_vis + i, -1))
         if li < 0 { break }
         def yy = _editor_row_y(y, i)
         def line = to_str(lines.get(li, ""))
         def draw_line = (show_guides || folded_view) ? _draw_line_text(line, draw_limit) : ""
         if show_guides {
            mut g = 0
            while g < draw_line.len && load8(draw_line, g) == 32 {
               if g > 0 && g % 3 == 0 { _fill_rect(text_x + float(g) * float(_editor_get("FONT_BODY_ADV")), yy + 1.0, 1.0, float(_line_h()) - 2.0, gfx.color_alpha(C_LINE_2, 0.58)) }
               g += 1
            }
         }
         mut si = 0
         while si < selection_ranges.len {
            _draw_selection_for_line(line, li, text_x, yy, selection_ranges.get(si, []))
            si += 1
         }
         if folded_view {
            def baseline_y = _editor_row_baseline_y(yy)
            if show_numbers {
               line_runs = line_runs.append(to_str(li + 1))
               line_runs = line_runs.append(x + 16.0)
               line_runs = line_runs.append(_row_text_y_from_baseline(int(_editor_get("font_small")), baseline_y, _line_h()))
            }
            text_runs = _append_highlight_runs(text_runs, filename, draw_line, li, text_x,
               _row_text_y_from_baseline(int(_editor_get("font_body")), baseline_y, _line_h()), _highlight_on(draw_line))
         }
         i += 1
      }
   }
   if !folded_view {
      _prepare_visible_runs(lines, filename, scroll, rows, text_x, y, x + 16.0, draw_limit, show_numbers, big_file)
      line_runs = _editor_get("visible_line_runs_cache")
      text_runs = _editor_get("visible_text_runs_cache")
   }
   _draw_find_visible(lines, view, start_vis, rows, text_x, y)
   if !big_file { _draw_color_swatches_visible(lines, view, start_vis, rows, text_x, y, draw_limit) }
   def lens_runs = _queue_code_lenses([], lay, view, start_vis, rows)
   def blame_runs = _queue_git_inline(lay, rows)
   _queue_fold_markers(lay, view, start_vis, rows)
   _flush_rects()
   if text_runs.len > 0 {
      if folded_view { _draw_editor_body_runs(font_body_ed, text_runs) }
      else {
         def color_runs = _editor_get("visible_color_runs_cache")
         if color_runs.len > 0 {
            ui_batch.queue_text_runs_flat_colors_shared(font_body_ed, color_runs)
         }
      }
   }
   _draw_inlay_tooltip(lay)
   if lens_runs.len > 0 { ui_batch.queue_text_runs_flat_colors_shared(font_small_ed, lens_runs) }
   if blame_runs.len > 0 { ui_batch.queue_text_runs_flat_colors_shared(font_small_ed, blame_runs) }
   if caret && cursor_screen >= 0 && cursor_screen < rows {
      def cx = text_x + caret_x
      def cy = _editor_row_y(y, cursor_screen)
      _fill_rect(cx, cy + 1.0, 2.0, float(_line_h()) - 2.0, C_ACCENT)
   }
   if caret && _extra_cursor_count() > 0 {
      def extras = _extra_cursors()
      mut ei = 0
      while ei < extras.len {
         def erow = _cursor_row(extras.get(ei))
         def int escreen = _fold_visible_index(view, erow) - start_vis
         if escreen >= 0 && escreen < rows {
            def eline = to_str(lines.get(erow, ""))
            def ecol = min(max(_cursor_col(extras.get(ei)), 0), eline.len)
            def ecx = text_x + _visual_prefix(eline, erow, ecol)
            def ecy = _editor_row_y(y, escreen)
            _fill_rect(ecx, ecy + 1.0, 2.0, float(_line_h()) - 2.0, C_ACCENT_2)
         }
         ei += 1
      }
   }
   ui_batch.queue_scissor_pop()
   if line_runs.len > 0 { ui_batch.queue_text_runs_flat(font_small_ed, line_runs, C_MUTED) }
   _draw_minimap(lay, rows, start_vis, view.len)
   0
}

fn _draw_terminal(dict lay, f64 mx, f64 my) int {
   def ts0 = _editor_get("term_state")
   if !bool(lay.get("dock_open",false)) || !termpane.is_open(ts0) { return 0 }
   def x = float(lay.get("dock_x", 0.0))
   def y = float(lay.get("dock_y", 0.0))
   def w = float(lay.get("dock_w", 0.0))
   def h = float(lay.get("dock_h", 0.0))
   def full=float(lay.get("dock_full_h",h))
   if h<=0.0 || w<=0.0 { return 0 }
   _flush_rects()
   ui_batch.queue_scissor_push(x,y,w,h)
   _fill_rect(x, y, w, h, C_RAIL)
   mut ts = ts0
   if h>_ui_px(TERM_TAB_H) {
      _flush_rects()
      ts = termpane.draw(ts0)
      _editor_values["term_state"] = ts
   }
   _fill_rect(x, y, w, _ui_px(TERM_TAB_H), C_PANE_2)
   mut runs = []
   def int n = int(termpane.tab_count(ts))
   def int active = int(termpane.active_tab(ts))
   def f64 width = float(max(0.0, w - _ui_px(36.0)))
   def strip=_tab_strip(true,width,n,active)
   def visible=int(strip["visible"]),first=int(strip["first"])
   def icon_y = _center_y(y, _ui_px(TERM_TAB_H), _ui_px(16.0))
   def font = int(_editor_get("font_small"))
   def text_y = _row_text_y(font, y, _ui_px(TERM_TAB_H))
   def bool my_in = my >= y && my < y + _ui_px(TERM_TAB_H)
   mut i = 0
   while i < visible {
      def tab=strip["tabs"][i]
      def tx=x+_ui_px(6.0)+float(tab[1]),right=x+_ui_px(6.0)+float(tab[2])
      def on = first + i == active
      def hot = my_in && mx >= tx && mx < right
      if on || hot { _fill_rect(tx, y, right - tx, _ui_px(TERM_TAB_H), on ? C_PANE : C_LINE_2) }
      if on { _fill_rect(tx, y + _ui_px(TERM_TAB_H) - _ui_px(2.0), right - tx, _ui_px(2.0), C_ACCENT) }
      _draw_icon("terminal", tx + _ui_px(6.0), icon_y, _ui_px(16.0))
      def title = termpane.tab_title(ts, first + i)
      def label_w = right - tx - (right - tx >= _ui_px(60.0) ? _ui_px(50.0) : _ui_px(30.0))
      runs = _append_text_run(runs, _fit_chrome_text(font, title, label_w), tx + _ui_px(26.0), text_y, on || hot ? U_TEXT : U_MUTED)
      if float(tab[3])<float(tab[2]) { _draw_icon("close", right - _ui_px(19.0), icon_y, _ui_px(16.0),on || hot ? C_TEXT : C_DIM) }
      i += 1
   }
   if strip["overflow"] { _draw_tab_arrows(x+_ui_px(6.0)+float(strip["arrow_x"]),y,_ui_px(TERM_TAB_H),first,first+visible,n,mx,my) }
   def plus_x=x+_ui_px(6.0)+float(strip["add_x"])
   if w >= _ui_px(36.0) { _draw_icon("add", plus_x + _ui_px(4.0), icon_y, _ui_px(16.0)) }
   def f64 hint_width = _measure_ui(font, "F6 shell  F7 repl", 0.0)
   if plus_x + _ui_px(34.0) + hint_width <= x + w - _ui_px(10.0) {
      runs = _append_right_run(runs, font, "F6 shell  F7 repl", x + w - _ui_px(10.0), _row_text_y(font, y + _ui_px(3.0), _ui_px(TERM_TAB_H) - _ui_px(5.0)), U_MUTED)
   }
   _flush_rects()
   if runs.len > 0 { ui_batch.queue_text_runs_flat_colors(font, runs) }
   def bool term_focused = to_str(_editor_get("st").get("focus", "editor")) == "terminal"
   _stroke_rect(x, y, w, full, term_focused ? C_ACCENT : C_LINE, term_focused ? _ui_px(2.0) : 1.0)
   _flush_rects()
   ui_batch.queue_scissor_pop()
   0
}

fn _command_icon(str tag, str id) str {
   if id == "save" || id == "save-all" { return "save" }
   if id == "terminal-repl" { return "repl" }
   if id == "terminal-next" { return "shot_next" }
   if id == "terminal-prev" { return "shot_prev" }
   if id == "pane-editor" { return "code_edit" }
   if id == "open" && tag == "buffer" { return "callable" }
   if id == "copy-path" { return "link" }
   if id == "copy-relative-path" { return "route" }
   if id == "copy-line-info" { return "text_file" }
   if id == "copy" || id == "duplicate-line" { return "copy" }
   if id == "cut" || id == "kill-line" { return "cut" }
   if id == "paste" { return "paste" }
   if id == "delete-file" || id == "delete-line" { return "trash" }
   if id == "new-file" || id == "new-scratch" { return "add" }
   if id == "kill-buffer" || id == "terminal-close" || id == "cancel" || id == "quit" { return "close" }
   if id == "undo" || id == "undo-file-op" || id == "go-back" || id == "prev" || id == "find-prev" { return "back" }
   if id == "redo" || id == "redo-file-op" || id == "go-forward" || id == "next" || id == "find-next" { return "forward" }
   if id == "open-file" || id == "open" { return "folder" }
   if id == "refresh" || id == "reload" { return "refresh" }
   if id == "rename" { return "code_edit" }
   if id == "go-definition" { return "callable" }
   if id == "lsp-hover" { return "info" }
   if id == "lsp-complete" { return "list" }
   if id == "run" { return "play" }
   if id == "check" { return "check" }
   if id == "lsp-diagnostics" { return "alert" }
   if id == "fold-toggle" { return "chevron" }
   if id == "fold-open-all" { return "collapse" }
   if id == "git-blame" { return "history" }
   if id == "format" { return "format" }
   if id == "diff-clipboard" { return "git_branch" }
   if id == "palette" || tag == "search" { return "search" }
   if id == "workspace-scene" || id == "workspace-expo" { return "asset_model" }
   if id == "workspace-input" { return "tool_precise" }
   if id == "workspace-audio" { return "sound" }
   if id == "open-daw" { return "piano_roll" }
   if id == "file-manager" || id == "browse-files" || id == "workspace-files" { return "view_files" }
   if id == "system-processes" { return "view_system" }
   if id == "system-performance" { return "gauge" }
   if id == "system-network" { return "network" }
   if id == "disk-usage" { return "database" }
   if tag == "git" { return "git_branch" }
   if tag == "view" { return "eye" }
   if tag == "file" { return "file" }
   if tag == "diff" { return "git_branch" }
   if tag == "run" { return "script" }
   if tag == "debug" { return "debug" }
   if tag == "project" { return "tree" }
   if tag == "edit" { return "code_edit" }
   if tag == "buffer" { return "text_file" }
   if tag == "pane" { return "box" }
   if tag == "terminal" { return "terminal" }
   if tag == "lsp" { return "globe" }
   if tag == "toggle" { return "check" }
   "info"
}

fn _command_color(str tag) any {
   if tag == "run" { return C_OK }
   if tag == "diff" { return C_WARN }
   if tag == "debug" || tag == "lsp" { return C_CYAN }
   if tag == "project" || tag == "pane" { return C_ACCENT_2 }
   if tag == "edit" || tag == "buffer" { return C_ACCENT }
   if tag == "search" { return C_CYAN }
   if tag == "terminal" { return C_MUTED }
   C_DIM
}

fn _queue_key_badge(list runs, str label, f64 x, f64 y, any col=C_MUTED) list {
   if label.len <= 0 { return runs }
   def f64 bw = float(max(24.0, _measure_ui(int(_editor_get("font_small")), label, 0.0) + 10.0))
   _fill_rect(x, y, bw, 17.0, gfx.color_alpha(C_CHIP, 0.50))
   _stroke_rect(x, y, bw, 17.0, gfx.color_alpha(col, 0.34), 1.0)
   _append_center_run(runs, int(_editor_get("font_small")), label, x + bw * 0.5, y + 3.0, _pack(col))
}

fn _draw_find_bar(f64 sw, f64 sh) int {
   if !find.is_open(_editor_get("find_state")) { return 0 }
   _find_refresh_if_needed()
   def fs=_editor_get("find_state"),replace_on=find.replace_on(fs)
   def scale=gui.scale()
   def fit=chrome.find_layout(sw,sh,bool(_editor_get("st").get("show_status",true)) ? _status_h() : 0.0,replace_on,scale,gui.overlay_offset("ed_find",true))
   _gui_overlay_window("ed_find",float(fit[0]),float(fit[1]),float(fit[2]),float(fit[3]))
   def q=find.query(fs),repl=find.replacement(fs),field=find.active_field(fs)
   def focus=_editor_values.get("find_focus",false)
   _editor_values["find_focus"]=false
   def f64 meter=min(108.0*scale,gui.remaining_w()*0.32)
   gui.layout_row([0.0,meter],6.0*scale)
   def entered=gui.query_field("query",q,"Find in buffer",focus && field=="find")
   if gui.focused_id()=="ed_find::query" { fs["field"]="find" }
   if entered!=q {
      _editor_values["find_state"]=find.set_query(fs,entered)
      _find_refresh_now()
      _status(_find_message())
   }
   def current=_editor_get("find_state")
   def issue=find.error(current)
   def total=find.count(current)
   def status=issue!="" ? "Bad regex" : (entered=="" ? "" : (total==0 ? "No matches" : find.summary(current)))
   gui.text_colored(status,issue!="" || (total==0 && entered!="") ? "warn" : "text_dim")
   if issue!="" { gui.tooltip(issue) }
   if replace_on {
      gui.layout_row([0.0,meter],6.0*scale)
      def next=gui.query_field("replacement",repl,"Replace with",focus && field=="replace")
      if gui.focused_id()=="ed_find::replacement" { current["field"]="replace" }
      if next!=repl { _editor_values["find_state"]=find.set_replacement(current,next) }
      gui.begin_disabled(total==0 || issue!="")
      def once=gui.small_button("f_once","Replace",meter,24.0*scale)
      gui.tooltip("Replace this match · Enter in the replacement field")
      gui.end_disabled()
      if once { _find_replace_current() _editor_values["find_focus"]=true }
   }
   mut str act=""
   def help={"regex":"Regular expression · Ctrl+R","case":"Match case · Ctrl+C","word":"Whole words · Ctrl+W","replace":"Show replacement · Ctrl+H","all":"Replace every match · Ctrl+Enter","next":"Next match · Enter","prev":"Previous match · Shift+Enter","close":"Close search · Esc"}
   for row in chrome.find_rows(gui.remaining_w(),replace_on,scale) {
      mut list widths=[]
      for item in row { widths=widths.append(float(item[2])) }
      gui.layout_row(widths,6.0*scale)
      for item in row {
         def id=to_str(item[0]),label=to_str(item[1]),width=float(item[2])
         def toggle=id=="regex" || id=="case" || id=="word" || id=="replace"
         if toggle {
            def on=id=="regex" ? find.regex_on(fs) : (id=="case" ? find.case_on(fs) : (id=="word" ? find.word_on(fs) : replace_on))
            if gui.icon_button(id=="replace" ? "f_repl" : "f_"+id,-1,label,width,24.0*scale,on,nil,label) { act=id }
         } else {
            if gui.small_button("f_"+id,label,width,24.0*scale) { act=id }
         }
         gui.tooltip(help.get(id,label))
         _probe_note_rect("f_"+id)
      }
   }
   gui.end_window()
   if act=="prev" { _find_step(-1) }
   elif act=="next" { _find_step(1) }
   elif act=="all" { _find_replace_all() }
   elif act=="close" { _find_close() }
   elif act.len>0 { _find_toggle(act) }
   0
}

fn _draw_palette(f64 sw, f64 sh) int {
   ;; The palette's query and keyboard selection live in the palette module;
   ;; the rows, hover and clicks are toolkit selectables.
   if !pal.is_open(_editor_get("palette_state")) { return 0 }
   def matches = _palette_matches()
   def rect = _palette_rect(sw, sh, matches.len)
   def x = float(rect.get(0, 0.0))
   def y = float(rect.get(1, 0.0))
   def w = float(rect.get(2, 0.0))
   def h = float(rect.get(3, 0.0))
   def rows = int(rect.get(4, 0))
   _editor_values["palette_state"] = pal.set_visible(_editor_get("palette_state"), rows)
   def ps = _editor_get("palette_state")
   def start = pal.scroll(ps)
   def int sel_idx = pal.index(ps)
   _gui_overlay_window("ed_palette", x, y, w, h)
   def q = pal.query(ps)
   def searching = pal.items_mode(ps) == "find-buffers"
   def files_mode = pal.items_mode(ps) == "files"
   def line_mode = pal.items_mode(ps) == "goto-line"
   def help_mode=pal.items_mode(ps)=="bindings"
   def ring_mode=pal.items_mode(ps)=="kill-ring"
   def buffers_mode=pal.items_mode(ps)=="buffers"
   def pos_label = matches.len > 0 ? to_str(min(matches.len, sel_idx + 1)) + "/" + to_str(matches.len) : "0/0"
   gui.layout_row([0.0,_measure_ui(int(_editor_get("font_body")),pos_label,70.0)+4.0],8.0)
   def prompt_text=help_mode ? "search keys, commands, descriptions" : (ring_mode ? "search kill ring" : (buffers_mode ? "switch buffer by name or path" : (searching ? "search open buffers" : files_mode ? "find project file" : line_mode ? "go to line number" : "type a command")))
   gui.text_colored("> " + (q.len > 0 ? q : prompt_text), q.len > 0 ? "text" : "text_dim")
   gui.text_colored(pos_label, "text_dim")
   gui.separator()
   mut int chosen = -1
   mut i = 0
   while i < rows && start + i < matches.len {
      def row = matches.get(start + i)
      def actual = start + i
      def shortcut = to_str(row.get(2, ""))
      def label = to_str(row.get(0, ""))
      def tex = _editor_icon(_command_icon(to_str(row.get(4, "")), to_str(row.get(1, ""))),16.0)
      if gui.selectable("pal_" + to_str(actual), label, actual == sel_idx, gui.remaining_w(), float(_ui_px(PALETTE_ROW_H)) - 4.0, shortcut, tex, false) { chosen = actual }
      _probe_note_rect("pal_" + to_str(i))
      i += 1
   }
   if matches.len == 0 && q.len > 0 { gui.text_colored(searching || files_mode || line_mode ? "No matches" : "No commands", "warn") }
   if matches.len > 0 {
      def sel = matches.get(min(max(sel_idx, 0), matches.len - 1), [])
      gui.separator()
      def detail=searching || files_mode || buffers_mode || ring_mode || help_mode ? to_str(sel.get(3,"")) : to_str(sel.get(3,""))
      gui.text_colored(detail,"accent")
      def hint=help_mode ? "Read-only help · Esc close" : (ring_mode ? "Enter insert · Esc cancel" : (searching || files_mode || buffers_mode ? "Enter open  Tab next" : "Enter run  Tab next"))
      def keys=to_str(sel.get(2,""))
      gui.text_colored(keys.len>0 ? keys+"  |  "+hint : hint,"text_dim")
   }
   gui.end_window()
   if chosen >= 0 {
      _editor_values["palette_state"] = pal.set_index(_editor_get("palette_state"), chosen)
      _palette_choose()
   }
   0
}

fn _completion_color(str kind) vec4 {
   if kind == "keyword" { return C_KEYWORD }
   if kind == "lsp" { return C_CYAN }
   C_ACCENT
}

fn _draw_completion(dict lay, f64 sw, f64 sh) int {
   if !bool(_editor_get("completion_state").get("open", false)) { return 0 }
   def items = _editor_get("completion_state").get("items", [])
   if items.len <= 0 { return 0 }
   def lines = ed.current_lines(_editor_get("st"))
   def row = int(_editor_get("st").get("cursor_line", 0))
   def scroll = int(_editor_get("st").get("scroll", 0))
   def line = to_str(lines.get(min(max(row, 0), max(0, lines.len - 1)), ""))
   def visible_row = row - scroll
   def base_x = _line_text_x(lay) + _visual_prefix(line, row, int(_editor_get("st").get("cursor_col", 0)))
   def caret_y=float(_editor_row_y(float(lay.get("edit_y",0.0)),max(0,visible_row)))
   if visible_row<0 || caret_y+float(_line_h())>float(lay.get("edit_y",0.0))+float(lay.get("edit_h",0.0)) { return 0 }
   def fit=_code_scaled_rect(chrome.completion_rect(sw/_code_ratio,sh/_code_ratio,base_x/_code_ratio,caret_y/_code_ratio,_line_h()/_code_ratio,items.len,float(lay.get("status_h",_status_h()))/_code_ratio))
   def rows=int(fit[4])
   if rows<=0 { return 0 }
   def int sel = int(_editor_get("completion_state").get("index", 0))
   mut int top = int(_editor_get("completion_state").get("top", 0))
   if sel < top { top = sel }
   if sel >= top + rows { top = sel - rows + 1 }
   top = int(max(0, min(top, items.len - rows)))
   _editor_get("completion_state")["top"] = top
   def x=float(fit[0]),y=float(fit[1]),w=float(fit[2]),h=float(fit[3])
   def prefix = to_str(_editor_get("completion_state").get("prefix", ""))
   _fill_rect(x, y, w, h, gfx.color_alpha(C_RAIL, 0.98))
   _stroke_rect(x, y, w, h, C_ACCENT, 1.0)
   _draw_icon("search", x + 12.0, _center_y(y, _ui_px(30.0), 16.0), 16.0, C_ACCENT)
   mut body_runs = []
   mut small_runs = []
   def header_body_y = _row_text_y(int(_editor_get("font_body")), y, _ui_px(30.0))
   def header_small_y = _row_text_y(int(_editor_get("font_small")), y, _ui_px(30.0))
   def int sf = int(_editor_get("font_small"))
   def hint = _fit_chrome_text(sf, "Enter accept  Esc close", w * 0.48)
   body_runs = _append_text_run(body_runs, _fit_chrome_text(int(_editor_get("font_body")), prefix.len > 0 ? prefix : "completion", w - 56.0 - _measure_ui(sf, hint, 0.0)), x + 36.0, header_body_y, U_TEXT)
   small_runs = _append_right_run(small_runs, sf, hint, x + w - 12.0, header_small_y, U_MUTED)
   _fill_rect(x + 12.0, y + _ui_px(30.0), w - _ui_px(24.0), 1.0, C_LINE)
   mut i = 0
   while i < rows {
      def item = items.get(top + i, {})
      def active = top + i == sel
      def yy = y + _ui_px(40.0) + float(i) * _ui_px(26.0)
      def kind = to_str(item.get("kind", "symbol"))
      def col = _completion_color(kind)
      def body_y = _row_text_y(int(_editor_get("font_body")), yy - 4.0, _ui_px(24.0))
      def small_y = _row_text_y(int(_editor_get("font_small")), yy - 4.0, _ui_px(24.0))
      if active { _fill_rect(x + 8.0, yy - 4.0, w - 16.0, _ui_px(24.0), gfx.color_alpha(C_ACCENT, 0.18)) }
      _draw_icon(kind == "lsp" ? "network" : (kind == "keyword" ? "code_edit" : "callable"), x + 14.0, _center_y(yy - 4.0, _ui_px(24.0), _ui_px(15.0)), _ui_px(15.0), active ? C_ACCENT : col)
      def tail = _fit_chrome_text(sf, to_str(item.get("detail", "")), w * 0.37)
      def f64 tail_w = _measure_ui(sf, tail, 0.0)
      body_runs = _append_text_run(body_runs, _fit_chrome_text(int(_editor_get("font_body")), to_str(item.get("label", "")), w - 64.0 - tail_w), x + 38.0, body_y, active ? U_TEXT : U_MUTED)
      small_runs = _append_right_run(small_runs, sf, tail, x + w - 14.0, small_y, active ? U_ACCENT_2 : U_DIM)
      i += 1
   }
   _flush_rects()
   if body_runs.len > 0 { ui_batch.queue_text_runs_flat_colors(int(_editor_get("font_body")), body_runs) }
   if small_runs.len > 0 { ui_batch.queue_text_runs_flat_colors(int(_editor_get("font_small")), small_runs) }
   0
}

fn _which_key_command_row(str prefix, str head) list {
   def full = str.strip(prefix + " " + head)
   def id = cmd.id_for_chord(full, _keymap_context())
   id.len > 0 ? cmd.by_id(id) : []
}

fn _which_key_tag(str prefix, str head) str {
   def row = _which_key_command_row(prefix, head)
   row.len > 0 ? cmd.row_tag(row) : "prefix"
}

fn _which_key_detail(str prefix, str head) str {
   def row = _which_key_command_row(prefix, head)
   if row.len > 0 { return to_str(row.get(3, "")) }
   "continue with " + str.strip(prefix + " " + head)
}

fn _which_key_click(f64 sw,f64 sh,f64 mx,f64 my) {
   def prefix=chord.describe(_editor_get("chord_state"))
   def rows=_which_key_rows(prefix)
   def r=_which_key_rect(sw,sh,rows.len)
   def x=float(r[0])+_ui_px(10.0),y=float(r[1])+_ui_px(42.0)
   def int cols=int(r[4]),visible=int(r[5])
   def cw=(float(r[2])-_ui_px(20.0))/float(max(1,cols))
   if mx<x || mx>=x+cw*float(cols) || my<y { return }
   def col=int((mx-x)/cw),line=int((my-y)/_ui_px(WHICH_KEY_ROW_H))
   def i=line*cols+col
   if i<0 || i>=visible { return }
   def at=int(_editor_get("which_key_scroll"))+i
   if at>=rows.len { return }
   def full=prefix+" "+to_str(rows.get(at,[]).get(0,""))
   def context=_keymap_context()
   if cmd.has_chord_prefix(full,context) { _open_chord_prefix(full) return }
   _editor_values["chord_state"]=chord.clear(_editor_get("chord_state"))
   if _editor_values.get("describe_key",false) {
      _editor_values["describe_key"]=false
      _status(cmd.describe_chord(full,context))
   } else { _handle_command(full,context) }
}

fn _draw_which_key(f64 sw, f64 sh) int {
   if pal.is_open(_editor_get("palette_state")) || prompt.rename_is_open(_editor_get("rename_state")) { return 0 }
   if !chord.pending(_editor_get("chord_state")) {
      if !SHOW_LAST_KEY || bool(_editor_get("st").get("show_status",true)) { return 0 }
      def seen = interact.show_key(_editor_get("ui_state"))
      if seen.len <= 0 { return 0 }
      def f64 w0 = float(min(_ui_px(320.0), max(_ui_px(130.0), float(seen.len) * float(_editor_get("FONT_SMALL_ADV")) + _ui_px(64.0))))
      def f64 x0 = sw - w0 - _ui_px(10.0)
      def f64 y0 = sh - _ui_px(42.0)
      _fill_rect(x0, y0, w0, _ui_px(28.0), gfx.color_alpha(C_RAIL, 0.88))
      _stroke_rect(x0, y0, w0, _ui_px(28.0), C_LINE_2, 1.0)
      mut kruns = []
      kruns = _append_text_run(kruns, _preview_small(seen, w0 - _ui_px(66.0)), x0 + _ui_px(10.0), _row_text_y(int(_editor_get("font_small")), y0, _ui_px(28.0)), U_TEXT)
      kruns = _append_right_run(kruns, int(_editor_get("font_small")), "key", x0 + w0 - _ui_px(10.0), _row_text_y(int(_editor_get("font_small")), y0, _ui_px(28.0)), U_DIM)
      _flush_rects()
      if kruns.len > 0 { ui_batch.queue_text_runs_flat_colors(int(_editor_get("font_small")), kruns) }
      return 0
   }
   def prefix = chord.describe(_editor_get("chord_state"))
   def rows = _which_key_rows(prefix)
   if rows.len <= 0 { return 0 }
   def rect = _which_key_rect(sw, sh, rows.len)
   def x = float(rect.get(0, 0.0))
   def y = float(rect.get(1, 0.0))
   def w = float(rect.get(2, 0.0))
   def h = float(rect.get(3, 0.0))
   def cols = int(rect.get(4, 3))
   def visible = int(rect.get(5, 1))
   _editor_values["which_key_scroll"] = _clamp_which_key_scroll(rows.len, visible)
   def start = int(_editor_get("which_key_scroll"))
   ;; Opaque: code showing through made the descriptions unreadable.
   _fill_rect(x, y, w, h, C_RAIL)
   _stroke_rect(x, y, w, h, C_LINE_2, 1.0)
   _fill_rect(x + _ui_px(10.0), y + _ui_px(34.0), w - _ui_px(20.0), 1.0, C_LINE)
   mut body_runs = []
   mut small_runs = []
   body_runs = _append_text_run(body_runs, prefix, x + _ui_px(12.0), y + _ui_px(8.0), U_TEXT)
   def key_pos = rows.len > 0 ? to_str(start + 1) + "-" + to_str(min(rows.len, start + visible)) + "/" + to_str(rows.len) : "0/0"
   small_runs = _append_right_run(small_runs, int(_editor_get("font_small")), key_pos + "  Key / click · Esc", x + w - _ui_px(12.0), y + _ui_px(10.0), U_MUTED)
   def col_w = (w - _ui_px(20.0)) / float(cols)
   def f64 key_row_h = float(_ui_px(WHICH_KEY_ROW_H))
   mut i = 0
   while i < visible && start+i<rows.len {
      def row = rows.get(start + i, ["", ""])
      def cx = x + _ui_px(10.0) + float(i % cols) * col_w
      ;; Whole rows: a fractional quotient set the second column half a row low.
      def f64 cy = y + _ui_px(42.0) + float(int(i / cols)) * key_row_h
      def mouse=window.mouse_pos(_editor_get("win"))
      if widgets.hit(float(mouse[0]),float(mouse[1]),cx,cy,col_w,key_row_h) { _fill_rect(cx,cy,col_w-_ui_px(2.0),key_row_h-1.0,C_LINE_2) }
      def head = to_str(row.get(0, ""))
      def key_label = _preview_small(head, min(_ui_px(62.0), col_w * 0.22))
      small_runs = _append_text_run(small_runs, key_label, cx + _ui_px(2.0), cy + _ui_px(3.0), U_ACCENT)
      body_runs = _append_text_run(body_runs, _preview_small(to_str(row.get(1, "")), col_w - _ui_px(80.0)), cx + _ui_px(62.0), cy + 1.0, U_TEXT)
      small_runs = _append_text_run(small_runs, _preview_small(to_str(row.get(3, "")), col_w - _ui_px(80.0)), cx + _ui_px(62.0), cy + _ui_px(18.0), U_DIM)
      i += 1
   }
   if rows.len > visible {
      def track_x = x + w - _ui_px(6.0)
      def f64 track_y = y + _ui_px(42.0)
      def f64 track_h = h - _ui_px(50.0)
      def f64 thumb_h = float(max(_ui_px(18.0), track_h * float(visible) / float(max(visible, rows.len))))
      def f64 thumb_y = track_y + (track_h - thumb_h) * float(start) / float(max(1, rows.len - visible))
      _fill_rect(track_x, track_y, _ui_px(2.0), track_h, gfx.color_alpha(C_LINE_2, 0.62))
      _fill_rect(track_x, thumb_y, _ui_px(2.0), thumb_h, gfx.color_alpha(C_ACCENT, 0.74))
   }
   _flush_rects()
   if body_runs.len > 0 { ui_batch.queue_text_runs_flat_colors(int(_editor_get("font_body")), body_runs) }
   if small_runs.len > 0 { ui_batch.queue_text_runs_flat_colors(int(_editor_get("font_small")), small_runs) }
   0
}

def CTX_POINTER = {"focused": false}
def CTX_KEY = {"focused": true, "keyboard": true}
def CTX_IDLE = {"focused": false, "keyboard": true}

fn _draw_context_menu(f64 sw, f64 sh) int {
   if !prompt.context_is_open(_editor_get("context_state")) { return 0 }
   def rect = _context_rect(sw, sh)
   def actions = prompt.context_actions_for(_editor_get("context_state"))
   _gui_overlay_window("ed_context", float(rect.get(0, 8.0)), float(rect.get(1, 8.0)), float(rect.get(2, _ui_px(CONTEXT_W))), float(rect.get(3, 84.0)))
   def state = _editor_get("context_state")
   def selected = int(state.get("selection", -1))
   def height = float(rect.get(3, 84.0))
   if selected != int(state.get("revealed", -1)) || height != float(state.get("menu_height", 0.0)) {
      gui.menu_reveal_row(selected, actions.len)
      state["revealed"] = selected
      state["menu_height"] = height
      state["page"] = gui.menu_capacity(height)
   }
   mut str chosen = ""
   mut i = 0
   while i < actions.len {
      def row = actions.get(i)
      def focused = i == selected
      def action = to_str(row.get(1, ""))
      def icon = _editor_icon(_command_icon(to_str(row.get(3, "")), action), 16.0)
      if gui.menu_item("ctx_" + to_str(i), to_str(row.get(0, "")), to_str(row.get(2, "")), false, true, selected < 0 ? CTX_POINTER : (focused ? CTX_KEY : CTX_IDLE), icon) { chosen = action }
      _probe_note_rect("ctx_" + to_str(i))
      def detail = to_str(row.get(4, ""))
      if selected < 0 && detail.len > 0 { gui.tooltip(detail) }
      i += 1
   }
   gui.end_window()
   if chosen.len > 0 { _context_action(chosen) }
   0
}

fn _context_rect(f64 sw, f64 sh) list {
   def actions=prompt.context_actions_for(_editor_get("context_state"))
   chrome.fit_rect(prompt.context_x(_editor_get("context_state")),prompt.context_y(_editor_get("context_state")),_ui_px(CONTEXT_W),gui.menu_height(actions.len),sw,sh,8.0,gui.overlay_offset("ed_context",true))
}

fn _context_contains(dict lay, f64 mx, f64 my) bool {
   if !prompt.context_is_open(_editor_get("context_state")) || !_gui_overlay_live { return false }
   def r=gui.window_rect("ed_context")
   widgets.hit(mx,my,float(r.get(0,0.0)),float(r.get(1,0.0)),float(r.get(2,0.0)),float(r.get(3,0.0)))
}

;; ---- toolkit overlays ------------------------------------------------------
;; The palette, context menu, find bar and colour picker are drawn with the
;; shared toolkit (viewer/gui.ny) in a gui frame after the editor's own
;; drawing. Mouse events reach the toolkit while one of them is open.
def GUI_OVERLAY_OPTS = {"titlebar":false,"resizable":false,"movable":false,"collapsible":false,"closable":false,"pinned":true,"scrollable":true}
mut bool _gui_overlay_live = false

fn _probe_note_rect(str name) any {
   if probe_flags.get("POPUPS", false) { _editor_values["probe_rect_" + name] = gui.last_item_rect() }
   0
}

fn _probe_click(str name, f64 fx=0.5, f64 fy=0.5) any {
   ;; Clicks the recorded widget through the window's event queue, the same
   ;; path a real pointer takes.
   def r = _editor_get("probe_rect_" + name)
   assert(is_list(r) && r.len >= 4 && float(r.get(2, 0.0)) > 0.0, "popup probe: widget " + name + " was drawn")
   _probe_click_at(float(r.get(0, 0.0)) + float(r.get(2, 0.0)) * fx, float(r.get(1, 0.0)) + float(r.get(3, 0.0)) * fy)
}

fn _probe_click_at(f64 x, f64 y) any {
   window.push_event(_editor_get("win"), window.EVENT_MOUSE_POS_CHANGED, {"x": x, "y": y})
   window.push_event(_editor_get("win"), window.EVENT_MOUSE_BUTTON_PRESSED, {"button": 0, "x": x, "y": y})
   _editor_values["probe_release"] = [x, y]
   0
}

fn _probe_gui_node(str id) dict {
   for win in gui.accessibility_tree().get("children", []) {
      for node in win.get("children", []) {
         if node.get("id","") == id { return node }
      }
   }
   dict(0)
}

fn _probe_popups_show(int f) any {
   ;; NY_EDITOR_PROBE_POPUPS_SHOW=palette|context|find|color opens that popup
   ;; with sample content and leaves it up for a compositor capture.
   def what = common.env_trim("NY_EDITOR_PROBE_POPUPS_SHOW")
   if f != 1 { return 0 }
   if what == "palette" {
      _handle_key({"key": key.KEY_P, "mods": key.MOD_CONTROL | key.MOD_SHIFT})
      _editor_values["palette_state"] = pal.handle_char(_editor_get("palette_state"), {"char": 102, "mods": 0})
   } elif what == "context" {
      _open_context(260.0, 180.0, _editor_context_entry(), "editor")
   } elif what == "find" {
      _find_replace_open()
      _editor_values["find_state"] = find.set_query(_editor_get("find_state"), "tw")
      _find_refresh_now()
   } elif what == "color" {
      _editor_values["st"] = ed.state([ed.buffer("theme.ny", "", "def accent = \"#9f86d9\"\ndef warn = \"#e0a030\"\n")])
      _editor_values["hist"] = history.new()
      _editor_get("st")["cursor_line"] = 0
      _editor_get("st")["cursor_col"] = 16
      _color_picker_open()
   }
   _request_full_redraw(2)
   0
}

fn _probe_popups_step(int f) any {
   if common.env_trim("NY_EDITOR_PROBE_POPUPS_SHOW").len > 0 { return _probe_popups_show(f) }
   ;; Each popup is drawn by the toolkit and answers a click on its widgets.
   ;; A click's release goes out a frame after its press, as a pointer's does.
   def rel = _editor_get("probe_release")
   if is_list(rel) && rel.len == 2 {
      window.push_event(_editor_get("win"), window.EVENT_MOUSE_BUTTON_RELEASED, {"button": 0, "x": float(rel.get(0, 0.0)), "y": float(rel.get(1, 0.0))})
      _editor_values["probe_release"] = []
   }
   if f == 0 {
      _handle_key({"key": key.KEY_P, "mods": key.MOD_CONTROL | key.MOD_SHIFT})
      assert(pal.is_open(_editor_get("palette_state")), "palette opens")
      ;; Filter to a command that keeps the editor in front: the unfiltered
      ;; second row switches the window to the input tool, after which this
      ;; probe (an editor frame hook) never runs again.
      _editor_get("palette_state")["query"] = "copy line info"
   } elif f == 1 {
      _editor_values["probe_palette_slide_y"] = float(gui.window_rect("ed_palette").get(1, 0.0))
   } elif f == 2 {
      assert(float(gui.window_rect("ed_palette").get(1, 0.0)) < float(_editor_values.get("probe_palette_slide_y", 0.0)), "the palette slides into place")
   } elif f == 3 {
      assert(float(gui.window_rect("ed_palette").get(2, 0.0)) > 0.0, "palette is a toolkit window")
      _probe_click("pal_0")
   } elif f == 6 {
      assert(!pal.is_open(_editor_get("palette_state")), "clicking a palette row runs it and closes the palette")
      _open_context(200.0, 160.0, _editor_context_entry(), "editor")
      assert(prompt.context_is_open(_editor_get("context_state")), "context menu opens")
   } elif f == 9 {
      assert(float(gui.window_rect("ed_context").get(2, 0.0)) > 0.0, "context menu is a toolkit window")
      _probe_click_at(4.0, float(START_H) - 4.0)
   } elif f == 12 {
      assert(!prompt.context_is_open(_editor_get("context_state")), "a click outside closes the context menu")
      _open_context(200.0, 160.0, _editor_context_entry(), "editor")
   } elif f == 15 {
      _probe_click("ctx_0")
   } elif f == 18 {
      assert(!prompt.context_is_open(_editor_get("context_state")), "clicking a menu item runs it and closes the menu")
      ;; The first context action can open a rename/save prompt. Dismiss
      ;; that prompt before testing the next independent overlay.
      if prompt.rename_is_open(_editor_get("rename_state")) { _handle_escape_key({"key":key.KEY_ESCAPE,"mods":0}) }
      _find_open()
      _editor_values["find_state"] = find.set_query(_editor_get("find_state"), "tw")
      _find_refresh_now()
   } elif f == 21 {
      assert(!find.case_on(_editor_get("find_state")), "case starts off")
      _probe_click("f_case")
   } elif f == 24 {
      assert(find.case_on(_editor_get("find_state")), "the find bar's Case toggle is a toolkit toggle")
      _find_close()
      _editor_values["st"] = ed.state([ed.buffer("color.ny", "", "def c = \"#ff0000\"\n")])
      _editor_values["hist"] = history.new()
      _editor_get("st")["cursor_line"] = 0
      _editor_get("st")["cursor_col"] = 10
      _color_picker_open()
      assert(colorpicker.is_open(_editor_get("color_state")), "colour picker opens on a hex literal")
   } elif f == 27 {
      assert(float(gui.window_rect("ed_color").get(2, 0.0)) > 0.0, "colour picker is a toolkit window")
      ;; The triangle's accessibility bounds are derived from its painted
      ;; vertices. Its bounding-box center is inside the triangle.
      assert(_probe_gui_node("ed_color::ed_color_pick.mode#tab0").get("selected", false), "triangle picker is default")
      assert(_probe_gui_node("ed_color::ed_color_pick.a").len == 0, "RGB literal has no alpha field")
      def sv = _probe_gui_node("ed_color::ed_color_pick#picker.sv").get("bounds", [])
      assert(sv.len == 4, "SV triangle visible")
      _probe_click_at(float(sv[0])+float(sv[2])*0.5,float(sv[1])+float(sv[3])*0.5)
   } elif f == 30 {
      def line = to_str(ed.current_lines(_editor_get("st")).get(0, ""))
      print("popup colour line " + line)
      assert(!str.str_contains(line, "#ff0000") && str.str_contains(line, "#"), "picking a colour writes the literal back")
      assert(colorpicker.hex(_editor_get("color_state")).len == 7, "RGB literal remains RGB")
      _editor_values["st"] = ed.state([ed.buffer("color.ny", "", "def c = \"#ff000080\"\n")])
      _editor_values["hist"] = history.new()
      _editor_get("st")["cursor_line"] = 0
      _editor_get("st")["cursor_col"] = 10
      _color_picker_open()
   } elif f == 33 {
      if _probe_gui_node("ed_color::ed_color_pick.a").len == 0 || _probe_gui_node("ed_color::ed_color_pick.hex").len == 0 {
         ;; A short window keeps the remaining controls reachable by scrolling.
         ;; Click the bottom of its scrollbar: injected wheel events do not
         ;; advance the platform's cumulative scroll counter.
         def wr = gui.window_rect("ed_color")
         _probe_click_at(float(wr[0])+float(wr[2])-5.0*gui.scale(),float(wr[1])+float(wr[3])-4.0)
      }
   } elif f == 36 {
      assert(gui.accessibility_action("ed_color::ed_color_pick.a", "set_value", 0.25), "RGBA alpha control reachable")
   } elif f == 39 {
      assert(str.lower(to_str(ed.current_lines(_editor_get("st")).get(0, ""))) == "def c = \"#ff000040\"", "alpha-only edit writes RGBA literal")
      def hx = _probe_gui_node("ed_color::ed_color_pick.hex").get("bounds", [])
      assert(hx.len == 4, "RGBA hex field reachable")
      _probe_click_at(float(hx[0])+float(hx[2])*0.5,float(hx[1])+float(hx[3])*0.5)
   } elif f == 42 {
      window.push_event(_editor_get("win"),window.EVENT_KEY_PRESSED,{"key":key.KEY_A,"mods":key.MOD_CONTROL})
   } elif f == 44 {
      def value="#00ff0080"
      for i in range(value.len) {
         window.push_event(_editor_get("win"),window.EVENT_KEY_CHAR,{"char":int(load8(value,i)),"mods":0})
      }
   } elif f == 47 {
      assert(str.lower(to_str(ed.current_lines(_editor_get("st")).get(0, ""))) == "def c = \"#ff000040\"", "typing into hex field does not edit the source before Enter")
      def typed=to_str(_probe_gui_node("ed_color::ed_color_pick.hex").get("value", ""))
      assert(str.lower(typed) == "#00ff0080", "hex keystrokes reach toolkit field: "+typed)
      window.push_event(_editor_get("win"),window.EVENT_KEY_PRESSED,{"key":key.KEY_ENTER,"mods":0})
   } elif f == 50 {
      assert(str.lower(to_str(ed.current_lines(_editor_get("st")).get(0, ""))) == "def c = \"#00ff0080\"", "Enter commits RGB and alpha from hex field")
      window.push_event(_editor_get("win"),window.EVENT_KEY_PRESSED,{"key":key.KEY_ESCAPE,"mods":0})
   } elif f == 53 {
      assert(!colorpicker.is_open(_editor_get("color_state")), "Escape closes color picker")
      print("EDITOR-GUI-POPUPS-OK")
      window.set_should_close(_editor_get("win"), true)
   }
   _request_full_redraw(2)
   0
}

fn _overlay_point(dict lay,f64 x,f64 y) bool {
   if _palette_contains(lay,x,y) || _context_contains(lay,x,y) { return true }
   if _inspector_motion>0.0 && inspector.hit(_inspector_rect(lay,_layout_sw(lay),_layout_sh(lay)),x,y) { return true }
   if !_gui_overlay_live { return false }
   if find.is_open(_editor_get("find_state")) {
      def r=gui.window_rect("ed_find")
      if widgets.hit(x,y,float(r[0]),float(r[1]),float(r[2]),float(r[3])) { return true }
   }
   if colorpicker.is_open(_editor_get("color_state")) {
      def r=gui.window_rect("ed_color")
      if widgets.hit(x,y,float(r[0]),float(r[1]),float(r[2]),float(r[3])) { return true }
   }
   false
}

fn _boot_enabled() bool {
   def cached = _editor_values.get("boot_enabled_cache", nil)
   if is_bool(cached) { return bool(cached) }
   ;; Only a game that is being played opens on the artwork. The editor and
   ;; its scenes start at once; NY_EDITOR_BOOT=1 or 0 overrides either.
   def enabled = common.env_toggle("NY_EDITOR_BOOT",boot_game.autoplay()) && !ui_dump.auto_dump_enabled() &&
   !common.env_truthy("NYTRIX_UI_REPLAY") && !common.env_truthy("NY_UI_HEADLESS") &&
   !cli.args().contains("--audio") && !cli.flag("--input")
   _editor_values["boot_enabled_cache"] = enabled
   enabled
}

fn _finish_boot() {
   _editor_values["boot_done"]=true
   _editor_values["boot_scene"]=false
   _editor_values["boot_start"]=0
   _editor_values["boot_presented_at"]=0
   _editor_values["boot_timeline"]=0.0
   ;; Boot textures are immutable and may still belong to an in-flight
   ;; frame. Release them on the renderer owner at shutdown.
   _request_full_redraw(3)
}

fn _boot_timeline() f64 {
   if bool(_editor_values.get("boot_done",false)) { return -1.0 }
   ;; Capture, automation and explicit tool launches should start immediately.
   if !_boot_enabled() {
      _editor_values["boot_done"]=true
      _editor_values["boot_start"]=0
      return -1.0
   }
   if int(_editor_values.get("boot_start",0))==0 {
      _editor_values["boot_start"]=ticks()
      _editor_values["boot_presented_at"]=0
      _editor_values["boot_timeline"]=0.0
   }
   float(_editor_values.get("boot_timeline",0.0))
}

fn _boot_presented(f64 timeline,int result,bool destination_ready=true) {
   if result<0 || bool(_editor_values.get("boot_done",false)) { return }
   if timeline>=boot_view.CYCLE {
      _finish_boot()
      return
   }
   def int now=ticks()
   def int previous=int(_editor_values.get("boot_presented_at",0))
   _editor_values["boot_presented_at"]=now
   ;; Start the destination only after the final opaque artwork has really
   ;; reached the screen. It remains visible through the renderer handoff.
   if timeline>=boot_view.REVEAL_END && _editor_values.get("boot_next","")=="scene" {
      _editor_values["workspace_pending"]="scene"
   }
   ;; Start timing only after the first actual present. A slow cold
   ;; shader/font initialization or resize cannot skip the title.
   if previous>0 {
      def bool ready=destination_ready && _editor_values.get("boot_next","")!="scene"
      _editor_values["boot_timeline"]=boot_view.advance(timeline,float(now-previous)/1000000.0,ready)
   }
}

fn _launch_daw(str file="") bool {
   _workspace_request("studio")
   if _editor_get("workspace_pending")!="studio" { return false }
   def state=studio.open(_editor_get("studio"),file,file=="" && cli.flag("--demo"))
   if !is_dict(state) {
      _editor_values["workspace_pending"]=""
      _status("Cannot open Studio project · "+file)
      return false
   }
   _editor_values["studio"]=state
   true
}

fn _audio_workspace_open(str file="") {
   if file!="" && str.endswith(str.lower(file),".nydaw") { _=_launch_daw(file) return }
   def host=_sidebar_host()
   if _sidebar_busy() || (host.len>0 && (files_workspace.native_drag(host) || !files_workspace.sidebar_can_return(host))) {
      _status("Finish or cancel the file operation first")
      return
   }
   def bool folder=file!="" && osfs.is_dir(file)
   if !is_dict(_editor_get("sound_player")) || (folder && _editor_get("sound_player").get("folder","")!=session.file_identity(file)) {
      if is_dict(_editor_get("sound_player")) { sound_player.close(_editor_get("sound_player")) }
      def root=folder ? session.file_identity(file) : (file!="" ? ospath.dirname(session.file_identity(file)) : project.root(_editor_get("project_state")))
      _editor_values["sound_player"]=sound_player.create(root)
   }
   if file!="" && !osfs.is_dir(file) && !sound_player.open(_editor_get("sound_player"),file) {
      _status("Cannot open audio file: "+file)
   }
   if !bool(_editor_get("audio_visible")) {
      _editor_values["audio_previous_dense"]=gui.dense()
      if host.len>0 {
         if _sidebar_detail() { _=files_workspace.sidebar_close_detail(host) }
         files_workspace.sidebar_hide(host)
      }
      _inspector_close()
      _completion_close()
      _lsp_popup_close()
      _editor_values["find_state"]=find.dismiss(_editor_get("find_state"))
      _editor_values["color_state"]=colorpicker.dismiss(_editor_get("color_state"))
   }
   _editor_values["audio_visible"]=true
   window.set_title(_editor_get("win"),"Nytrix Editor - Sound player")
   fixture_ready("audio-player")
   gui.show_window("audio_host",true)
   _editor_values["palette_state"]=pal.dismiss(_editor_get("palette_state"))
   _editor_values["context_state"]=prompt.context_close(_editor_get("context_state"))
   gui.clear_focus(true)
   _workspace_clear_input()
   _request_full_redraw(3)
}

fn _audio_workspace_hide() {
   if is_dict(_editor_get("sound_player")) { sound_player.close(_editor_get("sound_player")) }
   _editor_values["audio_visible"]=false
   gui.set_dense(bool(_editor_values.get("audio_previous_dense",true)))
   _=_sync_code_scale(0.0,true)
   window.set_title(_editor_get("win"),"Nytrix Editor")
   gui.show_window("audio_host",false)
   gui.clear_focus(true)
   _workspace_clear_input()
   _request_full_redraw(3)
}

fn _audio_event(int typ,any data) bool {
   if !bool(_editor_get("audio_visible")) { return false }
   if _workspace_filter_event(typ,data) { return true }
   if typ==key.EVENT_KEY_PRESSED && _workspace_key(data) {
      _audio_workspace_hide()
      return true
   }
   if typ==key.EVENT_KEY_PRESSED && _is_escape_key(data) && !gui.any_popup_open() && !gui.editing_text() {
      _audio_workspace_hide()
      return true
   }
   if typ==key.EVENT_KEY_PRESSED && !gui.editing_text() && !gui.any_popup_open() &&
   (int(data.get("mods",data.get("mod",0))) & key.MOD_CONTROL)!=0 {
      def int k=int(data.get("key",0))
      if ui_app.app_ui_zoom_key(k,ui_app.app_preferred_zoom(),_code_monitor_dpi())>0.0 {
         _=_code_zoom_key(k)
         return true
      }
   }
   if typ==window.EVENT_SCALE_UPDATED || typ==window.EVENT_WINDOW_RESIZED { _=_sync_code_scale() }
   if typ==window.EVENT_DATA_DROP {
      def list paths=is_list(data) ? data : (is_dict(data) ? data.get("paths",[]) : [])
      for file in paths {
         if sound_player.accepts(to_str(file)) && sound_player.open(_editor_get("sound_player"),to_str(file)) { break }
      }
      return true
   }
   if sound_player.event(_editor_get("sound_player"),typ,data) { return true }
   gui.feed_event(typ,data)
   true
}

fn _draw_audio_workspace(f64 sw,f64 sh) {
   def z=gui.scale()
   def margin=5.0*z
   def head=32.0*z
   def close_w=88.0*z
   def bool wide=sw>=510.0*z
   def str file=to_str(_editor_get("sound_player").get("file",""))
   def f64 send_w=wide && file!="" ? 172.0*z : 0.0
   def right=max(margin,sw-margin-close_w*2.0-send_w)
   def int font=int(_editor_get("font_body"))
   _fill_rect(0.0,0.0,sw,sh,C_BG)
   _fill_rect(margin,margin,max(1.0,sw-margin*2.0),head,C_RAIL)
   _fill_rect(margin,margin+head,max(1.0,sw-margin*2.0),1.0,C_LINE)
   if right>115.0*z { _text(font,right>310.0*z ? "Sound player  /  Audio assets" : "Player",margin+7.0*z,margin+6.0*z,C_TEXT) }
   _flush_rects()
   def f64 host_w=close_w*2.0+send_w
   gui.apply_window_rect("audio_host",[right,margin,host_w,head])
   if gui.begin_window("audio_host","",right,margin,host_w,head,GUI_OVERLAY_OPTS) {
      def f64 top=margin+3.0*z,h=head-6.0*z
      if send_w>0.0 {
         def state=_editor_get("studio")
         def int lane=is_dict(state) ? int(state["track"]) : 0
         if gui.button_at("audio_send","Use on track "+to_str(lane+1),[right+2.0*z,top,send_w-4.0*z,h]) {
            _editor_values["audio_send_pending"]=file
         }
         gui.tooltip("Load "+ospath.basename(file)+" as this track's instrument · Ctrl+Z to undo")
      }
      if gui.button_at("audio_studio","Studio",[right+send_w+2.0*z,top,close_w-4.0*z,h]) { _editor_values["audio_send_pending"]="" }
      gui.tooltip("Resume Studio without changing the song")
      if gui.button_at("audio_close","Editor",[right+send_w+close_w+2.0*z,top,close_w-4.0*z,h]) { _editor_values["audio_close_pending"]=true }
      gui.tooltip("Return to editor / Ctrl Shift M")
      gui.end_window()
   }
   if bool(_editor_get("audio_visible")) {
      def top=margin+head+3.0*z
      sound_player.draw(_editor_get("sound_player"),margin,top,max(1.0,sw-margin*2.0),max(1.0,sh-top-margin))
   }
}

fn _gui_overlay_open() bool {
   pal.is_open(_editor_get("palette_state")) || prompt.context_is_open(_editor_get("context_state")) || find.is_open(_editor_get("find_state")) || colorpicker.is_open(_editor_get("color_state"))
}

fn _color_keyboard_active() bool {
   colorpicker.is_open(_editor_get("color_state")) && !pal.is_open(_editor_get("palette_state")) &&
   !find.is_open(_editor_get("find_state")) && !prompt.context_is_open(_editor_get("context_state")) &&
   !prompt.rename_is_open(_editor_get("rename_state"))
}

fn _gui_overlay_window(str id, f64 x, f64 y, f64 w, f64 h) any {
   ;; Pinned windows take the host rectangle before drawing and hit testing.
   gui.begin_window(id,"",x,y,w,h,GUI_OVERLAY_OPTS)
   0
}

fn _gui_feed_mouse(int typ, any data) bool {
   if !_gui_overlay_live || !is_dict(data) { return false }
   gui.feed_event(typ, data)
}

mut _rail_clip_scratch = [0.0, 0.0, 0.0, 0.0]

fn _sync_gui_overlay_windows() any {
   ;; Closed host overlays must not keep stale toolkit hit rectangles.
   def bool vis_insp = _inspector_motion > 0.0
   if gui.window_visible("ed_inspector") != vis_insp { gui.show_window("ed_inspector", vis_insp) }
   def bool vis_ctx = prompt.context_is_open(_editor_get("context_state"))
   if gui.window_visible("ed_context") != vis_ctx { gui.show_window("ed_context", vis_ctx) }
   def bool vis_col = colorpicker.is_open(_editor_get("color_state"))
   if gui.window_visible("ed_color") != vis_col { gui.show_window("ed_color", vis_col) }
   def bool vis_find = find.is_open(_editor_get("find_state"))
   if gui.window_visible("ed_find") != vis_find { gui.show_window("ed_find", vis_find) }
   def bool vis_pal = pal.is_open(_editor_get("palette_state"))
   if gui.window_visible("ed_palette") != vis_pal { gui.show_window("ed_palette", vis_pal) }
   0
}

fn _draw_gui_overlays(dict lay, f64 sw, f64 sh) int {
   _sync_gui_overlay_windows()
   def sidebar=bool(_editor_get("sidebar_renderer"))
   def audio=bool(_editor_get("audio_visible"))
   if !sidebar && !audio && !_gui_overlay_open() && _inspector_motion<=0.0 {
      if _gui_overlay_live { gui.clear_focus(true) }
      _gui_overlay_live = false
      return 0
   }
   if !_gui_overlay_live {
      ;; A press from before the overlay opened must not count as a click.
      gui.feed_event(window.EVENT_MOUSE_BUTTON_RELEASED, {"button": 0, "x": -1.0, "y": -1.0})
      gui.prepare_input(0, sw, sh)
      _gui_overlay_live = true
   }
   _flush_rects()
   gui.set_enabled(true)
   def int body_font=int(_editor_get("font_body"))
   gui.set_fonts(body_font,int(_editor_get("font_title")),int(_editor_get("font_small")))
   if audio { gui.set_dense(true) }
   gui.prepare_input(_editor_get("win"), sw, sh)
   ui_batch.queue_ortho(0.0, sw, sh, 0.0)
   gui.begin_frame(0,body_font,sw,sh)
   if audio {
      _draw_audio_workspace(sw,sh)
      gui.end_frame()
      if is_str(_editor_get("audio_send_pending")) {
         def str file=_editor_get("audio_send_pending")
         _editor_values["audio_send_pending"]=nil
         if _launch_daw() && file!="" { _=studio.import_sample(_editor_get("studio"),file) }
      } elif _editor_values.get("audio_close_pending",false) {
         _editor_values["audio_close_pending"]=false
         _audio_workspace_hide()
      }
      return 0
   }
   if sidebar {
      gui.begin_disabled(_gui_overlay_open() || prompt.rename_is_open(_editor_get("rename_state")) || bool(_editor_get("st").get("quit_prompt",false)))
      _rail_clip_scratch[0]=0.0
      _rail_clip_scratch[1]=float(lay.get("rail_y",0.0))
      _rail_clip_scratch[2]=float(lay.get("rail_w",0.0))
      _rail_clip_scratch[3]=float(lay.get("rail_h",0.0))
      files_workspace.sidebar_draw(_sidebar_host(),_editor_get("win"),_sidebar_rect(_rail_draw_layout(lay)),_sidebar_detail_rect(lay),
         int(_editor_get("font_body")),int(_editor_get("font_small")),sw,sh,_rail_clip_scratch,_sidebar_visible() && !_rail_moving())
      gui.end_disabled()
      if _rail_moving() && !_sidebar_detail() { _=window.set_direct_save_targets(_editor_get("win"),[]) }
   }
   _draw_inspector(lay,sw,sh)
   _draw_context_menu(sw, sh)
   _draw_color_picker(lay, sw, sh)
   _draw_find_bar(sw, sh)
   _draw_palette(sw, sh)
   gui.end_frame()
   0
}

fn _draw_quit(f64 sw,f64 sh) int {
   if !bool(_editor_get("st").get("quit_prompt",false)) { return 0 }
   def n=_quit_dirty(),dirty=n>0
   def r=inspector.quit_rect(sw,sh,dirty)
   def x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   def pad=min(16.0,w*0.04)
   def title=int(_editor_get("font_title")),body=int(_editor_get("font_body")),small=int(_editor_get("font_small"))
   _fill_rect(0.0,0.0,sw,sh,gfx.color_alpha(C_BG,0.65))
   _fill_rect(x,y,w,h,C_RAIL)
   _stroke_rect(x,y,w,h,C_LINE_2)
   _fill_rect(x,y,w,3.0,dirty ? C_WARN : C_ACCENT)
   _text(title,_fit_chrome_text(title,"Quit editor?",w-2.0*pad),x+pad,y+14.0,C_TEXT)
   def message=dirty ? to_str(n)+" unsaved document"+(n==1 ? "" : "s")+(studio.dirty(_editor_get("studio")) ? " · Studio project" : "") : "All documents are saved."
   _text(body,_fit_chrome_text(body,message,w-2.0*pad),x+pad,y+45.0,dirty ? C_WARN : C_TEXT)
   def notice=to_str(_editor_get("quit_notice"))
   def hint=notice!="" ? "Save failed. Cancel and save each document." : (dirty ? "Save changes or explicitly discard them." : "Esc again quits · Enter activates selection")
   _text(small,_fit_chrome_text(small,hint,w-2.0*pad),x+pad,y+72.0,notice!="" ? C_WARN : C_MUTED)
   def buttons=inspector.quit_buttons(r,dirty)
   def labels=dirty ? ["Keep editing","Save & quit","Discard & quit"] : ["Keep editing","Quit editor"]
   if w>=400.0 && h>=170.0 { _text(small,"Tab / arrows select · Enter confirms"+(dirty ? " · Esc cancels" : ""),x+pad,y+98.0,C_MUTED) }
   def mouse=window.mouse_pos(_editor_get("win"))
   for i in range(buttons.len) {
      def b=buttons[i]
      def bx=float(b[0]),by=float(b[1]),bw=float(b[2]),bh=float(b[3])
      def selected=i==int(_editor_get("quit_choice"))
      def color=dirty && i==2 ? C_WARN : C_ACCENT
      def hovered=inspector.hit(b,float(mouse[0]),float(mouse[1]))
      _fill_rect(bx,by,bw,bh,selected || hovered ? C_PANE_2 : C_PANE)
      _stroke_rect(bx,by,bw,bh,selected ? color : C_LINE_2,selected ? 2.0 : 1.0)
      _text_center(small,_fit_chrome_text(small,to_str(labels[i]),bw-10.0),bx+bw*0.5,_row_text_y(small,by,bh),dirty && i==2 ? C_WARN : C_TEXT)
   }
   0
}

fn _draw_rename_prompt(f64 sw, f64 sh) int {
   if !prompt.rename_is_open(_editor_get("rename_state")) { return 0 }
   def f64 w0 = float(min(520.0, max(1.0, sw - 44.0)))
   def f64 h0 = 86.0
   def fit = _fit_rect(sw * 0.5 - w0 * 0.5, max(24.0, sh * 0.18), w0, h0, sw, sh, 8.0)
   def x = float(fit.get(0, 8.0))
   def y = float(fit.get(1, 8.0))
   def w = float(fit.get(2, w0))
   def h = float(fit.get(3, h0))
   _fill_rect(x, y, w, h, gfx.color_alpha(C_RAIL, 0.98))
   _stroke_rect(x, y, w, h, C_ACCENT, 2.0)
   def action = to_str(prompt.rename_entry(_editor_get("rename_state")).get("action", ""))
   def label = action == "save-as" ? "Save As (project-relative or absolute path)" : (action == "symbol" ? "rename symbol " + to_str(prompt.rename_entry(_editor_get("rename_state")).get("name", "")) : "rename " + prompt.rename_rel(_editor_get("rename_state")))
   _text(int(_editor_get("font_small")), label, x + 16.0, y + 14.0, C_MUTED)
   _fill_rect(x + 14.0, y + 42.0, w - 28.0, 30.0, C_PANE)
   _stroke_rect(x + 14.0, y + 42.0, w - 28.0, 30.0, C_LINE, 1.0)
   def text = prompt.rename_text(_editor_get("rename_state"))
   _text(int(_editor_get("font_body")), text, x + 24.0, y + 49.0, C_TEXT)
   _fill_rect(x + 25.0 + _measure_ui(int(_editor_get("font_body")), text, 0.0), y + 48.0, 2.0, 18.0, C_ACCENT)
   0
}

fn _modeline_path(str path, str fallback) str {
   modeline.relative_path(path,fallback,project.root(_editor_get("project_state")))
}

fn _modeline_safe(str text) str { modeline.safe(text) }

fn _modeline_utf8_clean(str text) bool { modeline.utf8_clean(text) }

fn _modeline_text(str text) str {
   _modeline_safe(text)
}

fn _modeline_meta(dict b) dict {
   def name = to_str(b.get("name", "buffer"))
   def kind = to_str(b.get("kind", ""))
   def path = _buffer_source_path(b)
   def key = name + "\t" + kind + "\t" + path + "\t" + to_str(bool(b.get("readonly", false)))
   if to_str(_editor_get("modeline_cache_key")) == key { return _editor_get("modeline_cache") }
   def run_cmd = b.get("readonly", false) ? [] : runner.command_for(path)
   _editor_values["modeline_cache_key"] = key
   _editor_values["modeline_cache"] = borrow({
         "name": name,
         "kind": kind,
         "path": path,
         "display_path": _modeline_path(path, name),
         "run_hint": run_cmd.len > 0 ? to_str(run_cmd.get(0, "")) : "no-runner",
         "language": kind.len > 0 && kind != "code" && kind != "doc" && kind != "file" ? kind : syntax.detect_language(name)
      })
   _editor_get("modeline_cache")
}

fn _modeline_selection() str {
   def ranges = _selection_ranges_active()
   if ranges.len <= 0 { return "" }
   if ranges.len > 1 { return "sel x" + to_str(ranges.len) }
   def r = ranges.get(0, [])
   def lines = int(r.get(2, 0)) - int(r.get(0, 0)) + 1
   if lines<=1 { return "Sel "+to_str(max(0,int(r.get(3,0))-int(r.get(1,0))))+"ch" }
   "Sel "+to_str(lines)+"L"
}

fn _preview_px(str text, f64 px, f64 adv) str {
   def f64 safe_adv = float(max(1.0, adv))
   widgets.preview(text, int(max(4.0, px / safe_adv)))
}

fn _preview_small(str text, f64 px) str { _preview_px(text, px, float(_editor_get("FONT_SMALL_ADV"))) }

fn _preview_body(str text, f64 px) str { _preview_px(text, px, float(_editor_get("FONT_BODY_ADV"))) }

fn _preview_utf8(str text, int limit) str { modeline.preview(text,limit) }

fn _preview_modeline(str text, f64 px) str {
   _preview_utf8(text, int(max(4.0, px / float(max(1.0, float(_editor_get("FONT_MODELINE_CLIP_ADV")))))))
}

fn _fit_modeline_fast(str text, f64 width) str {
   modeline.fit(text,width,float(_editor_get("FONT_MODELINE_CLIP_ADV")))
}

fn _modeline_specs() list {
   def st=_editor_get("st"),b=ed.current_buffer(st),meta=_modeline_meta(b)
   def file=to_str(meta.get("path","")),name=_modeline_text(to_str(meta.get("name","buffer")))
   def path=_modeline_text(to_str(meta.get("display_path",name)))
   def ro=bool(b.get("readonly",false)),dirty=bool(b.get("dirty",false))
   def flag=ro ? "RO " : (dirty ? "* " : "")
   def tone=ro ? "accent2" : (dirty ? "warn" : "text")
   def language=_modeline_text(to_str(meta.get("language","text")))
   def mode=ro ? "Read-only" : (_preview_supported() ? (_view_mode()=="split" ? "Live split" : (_view_mode()=="preview" ? "Preview" : "Source")) : "Edit")
   def focus=to_str(st.get("focus","editor"))
   def total=max(1,ed.current_lines(st).len)
   def line=int(st.get("cursor_line",0))+1,col=int(st.get("cursor_col",0))+1
   def point=to_str(line)+":"+to_str(col)
   def percent=total>1 ? to_str(int(100*(line-1)/(total-1)))+"%" : "All"
   def position="Ln "+point+"  "+percent
   def count=st.get("buffers",[]).len
   def index=int(st.get("active",0))+1
   def buffer_n=to_str(index)+"/"+to_str(count)
   def branch=_modeline_text(project.branch(_editor_get("project_state")))
   def changes=project.counts(_editor_get("project_state"))
   def modified=int(changes.get("modified",0)),added=int(changes.get("added",0)),removed=int(changes.get("deleted",0)),untracked=int(changes.get("untracked",0))
   def change_count=modified+added+removed+untracked
   def language_state=_lsp()
   mut errors=0,warnings=0
   if file!="" && !ro {
      for diagnostic in lsp.diagnostics_for(language_state,file) {
         def severity=int(diagnostic.get("severity",1))
         if severity==1 { errors+=1 }
         elif severity==2 { warnings+=1 }
      }
   }
   def lsp_on=bool(language_state.get("active",false)) && !ro
   def diag=errors+warnings>0 ? "E:"+to_str(errors)+" W:"+to_str(warnings) : (lsp_on ? (lsp.ready(language_state) ? "LSP ready" : "LSP starting") : "")
   def region=_modeline_selection()
   def cursors=_extra_cursor_count()+1
   def mark=bool(st.get("mark_active",false))
   def selection=(mark ? "Mark " : "")+region+(cursors>1 ? (region!="" || mark ? " · " : "")+to_str(cursors)+" cursors" : "")
   def ring=_editor_values.get("kill_ring",[]).len
   def past=_editor_get("hist").get("undo",[]).len,future=_editor_get("hist").get("redo",[]).len
   def fps=to_str(int(st.get("fps",0)))+" fps"
   def ms10=int(max(0,int(float(st.get("frame_ms",0.0))*10.0)))
   def performance=fps+"  "+to_str(ms10/10)+"."+to_str(ms10%10)+" ms"
   def pending=chord.pending(_editor_get("chord_state"))
   def last=SHOW_LAST_KEY ? _modeline_text(interact.show_key(_editor_get("ui_state"))) : ""
   def message=_modeline_text(interact.status(_editor_get("ui_state")))
   def feedback=pending ? chord.describe(_editor_get("chord_state"))+" …" : (message!="ready" ? message : (last!="" ? "Key "+last : ""))
   def keys="C-SPC"
   def spec_key=[flag,path,name,file,tone,buffer_n,language,mode,focus,selection,cursors>1,mark,region,branch,change_count,added,modified,removed,untracked,diag,errors,warnings,ring,past,future,feedback,performance,fps,line,total,col,point]
   def cached=_editor_values.get("modeline_specs_value",nil)
   if is_list(cached) && spec_key == _editor_values.get("modeline_specs_key",nil) {
      return cached
   }
   def git=branch!="" ? branch+(change_count>0 ? " +"+to_str(change_count) : "") : ""
   def git_detail="Project changes: "+branch+"  +"+to_str(added)+" ~"+to_str(modified)+" -"+to_str(removed)+" ?"+to_str(untracked)
   ;; Position, document and discoverable keys are the stable anchor cells.
   mut specs=[ ["document",flag+path,flag+name,(file!="" ? file : "Memory buffer")+" · Switch buffers (C-SPC x b)",tone,"left",0],
      ["buffer",buffer_n,buffer_n,"Open buffers · "+buffer_n+" · Click to switch","muted","left",3],
      ["mode",language+" · "+mode,language,"Document info · "+language+" · "+mode+" · "+focus,"accent","left",2],
      ["selection",selection,cursors>1 ? to_str(cursors)+" curs" : (mark ? "Mark" : region),"Region, mark and multicursor commands (C-SPC e)","accent","left",0],
      ["git",git,branch,git_detail+" · Open changes","muted","left",5],
      ["lsp",diag,errors+warnings>0 ? "!"+to_str(errors+warnings) : "LSP",diag+" · Inspect diagnostics",errors>0 ? "warn" : "accent2","left",errors+warnings>0 ? 1 : 6],
      ["ring",ring>0 ? "Kill "+to_str(ring) : "",ring>0 ? "K"+to_str(ring) : "","Kill ring · "+to_str(ring)+" entries · Alt+Y to browse","muted","left",7],
      ["history",past+future>0 ? "Undo "+to_str(past)+"/"+to_str(future) : "","","Undo / redo snapshots · C-Z / C-Shift-Z · Open timeline","muted","left",8],
      ["focus",focus!="editor" ? focus : "",focus,"Focused pane · Click to cycle (C-SPC w o)","accent2","left",1],
      ["message",feedback,feedback,feedback,"accent","right",0],
      ["performance",performance,fps,"Renderer performance · Click for frame profiler","muted","right",4],
      ["position",position,point,"Line "+to_str(line)+" of "+to_str(total)+", column "+to_str(col)+" · Go to line (Ctrl+G)","text","right",0],
      ["keys",keys,keys,"Ctrl+Space: command groups · Alt+X: search · F1: bindings · Click for commands","accent","right",0] ]
   for spec in modeline.navigation_specs() { specs=specs.append(spec) }
   _editor_values["modeline_specs_key"]=spec_key
   _editor_values["modeline_specs_value"]=specs
   specs
}

fn _modeline_hit(dict lay,f64 mx,f64 my) list {
   def y=float(lay.get("status_y",0.0)),h=float(lay.get("status_h",_status_h()))
   if h<=0.0 || my<y || my>=y+h { return [] }
   for row in _editor_values.get("modeline_cells",[]) {
      if widgets.hit(mx,my,float(row[1]),y,float(row[2]),h) { return row }
   }
   []
}

fn _modeline_action(str id) int {
   if id=="sidebar" || id=="terminal" || id=="help" { return _toolbar_action(id) }
   if id=="document" || id=="buffer" { return _run_command("switch-buffer") }
   if id=="position" { return _run_command("goto-line") }
   if id=="keys" { return _open_chord_prefix("C-SPC") }
   if id=="git" { return _run_command("project-changes") }
   if id=="lsp" { return _run_command("lsp-diagnostics") }
   if id=="ring" { return _run_command("kill-ring") }
   if id=="focus" { return _run_command("pane-next") }
   if id=="performance" { return _run_command("toggle-perf") }
   if id=="selection" { return _open_chord_prefix("C-SPC e") }
   if id=="history" {
      _editor_get("st")["show_hierarchy"]=true
      _select_rail_tab("timeline")
      return 0
   }
   _run_command("buffer-info")
}

fn _buffer_info_rows() list {
   def st=_editor_get("st"),b=ed.current_buffer(st),meta=_modeline_meta(b)
   def file=to_str(meta.get("path","")),readonly=bool(b.get("readonly",false))
   def lines=ed.current_lines(st)
   ;; Byte count is recomputed only when the document identity or revision changes.
   def rev=int(_editor_get("content_rev"))
   def active=int(st.get("active",0))
   if rev!=int(_editor_get("inspector_info_rev")) || active!=int(_editor_get("inspector_info_buffer")) {
      _editor_values["inspector_info_bytes"]=ed.join_lines(lines).len
      _editor_values["inspector_info_rev"]=rev
      _editor_values["inspector_info_buffer"]=active
   }
   def bytes=int(_editor_get("inspector_info_bytes"))
   mut rows=[
      ["Document: "+to_str(meta.get("name","buffer")),"info:document","",file!="" ? file : "Memory buffer","buffer",""],
      ["Status: "+(readonly ? "Read-only preview" : (b.get("dirty",false) ? "Unsaved changes" : "Unmodified")),"info:status","",readonly ? "Asset metadata is not editable file content" : "Save edits using Ctrl+S","buffer",""],
      ["Content: "+to_str(lines.len)+" lines · "+to_str(bytes)+" bytes","info:content","",readonly ? "Displayed preview text, not the asset's disk size" : "Current in-memory text","buffer",""],
      ["Switch buffer","info:switch","C-SPC x b","Find another open buffer by name or path","buffer","switch-buffer"],
      ["Go to line","info:goto","C-g","Jump to a line in this buffer","cursor","goto-line"],
      ["Search open buffers","info:search","C-Shift-f","Search unsaved and saved buffer contents","search","find-buffers"],
      ["Commands and keybindings","info:keys","F1","Search all active bindings and aliases","help","describe-bindings"]
   ]
   if file!="" {
      rows=rows.append(["Reveal source in Files","info:reveal","C-SPC f j",file,"file","reveal-in-files"])
      rows=rows.append(["Inspect disk source","info:preview","C-SPC f v","Open Quick Look without changing editor text","file","inspect-file"])
   }
   if _preview_supported() {
      rows=rows.append(["Source view","info:source","","Show only the editable source","ui","view-source"])
      rows=rows.append(["Live split","info:split","","Show source and preview together","ui","view-split"])
      rows=rows.append(["Full preview","info:live","","Focus the rendered preview","ui","view-preview"])
   }
   if _editor_values.get("kill_ring",[]).len>0 && !readonly { rows=rows.append(["Kill ring","info:ring","M-y","Search and paste copied text","edit","kill-ring"]) }
   for cell in _modeline_specs() {
      def id=to_str(cell[0]),label=to_str(cell[1])
      if label!="" && ["mode","selection","git","lsp","history","focus","performance","position"].contains(id) {
         rows=rows.append([label,"info:"+id,"",to_str(cell[3]),"ui",id=="git" ? "project-changes" : (id=="lsp" ? "lsp-diagnostics" : (id=="performance" ? "toggle-perf" : ""))])
      }
   }
   rows
}

fn _buffer_info_open() int {
   _inspector_open(0)
   _editor_values["inspector_info_reveal"]=true
   _editor_values["inspector_focus"]=true
   0
}

fn _draw_status(dict lay, f64 in_mx=0.0, f64 in_my=0.0, bool has_mouse=false) int {
   def y=float(lay.get("status_y",0.0)),h=float(lay.get("status_h",_status_h())),sw=_layout_sw(lay)
   if h<=0.0 { return 0 }
   _fill_rect(0.0,y,sw,h,C_PANE_2)
   _fill_rect(0.0,y,sw,1.0,C_LINE)
   def b=ed.current_buffer(_editor_get("st"))
   def state_color=b.get("readonly",false) ? C_CYAN : (b.get("dirty",false) ? C_WARN : C_ACCENT)
   _fill_rect(0.0,y,_ui_px(3.0),h,state_color)
   def font=int(_editor_get("font_modeline"))
   def adv=float(max(1.0,float(_editor_get("FONT_MODELINE_CLIP_ADV"))))
   mut list cells=[]
   def mspecs=_modeline_specs()
   def cell_key=[sw/_code_ratio,6.0,adv/_code_ratio,mspecs]
   def cached_cells=_editor_values.get("modeline_cells_cache",nil)
   mut mcells=cached_cells
   if !is_list(mcells) || cell_key != _editor_values.get("modeline_cells_key",nil) {
      mcells=modeline.cells(sw/_code_ratio,6.0,adv/_code_ratio,mspecs)
      _editor_values["modeline_cells_key"]=cell_key
      _editor_values["modeline_cells_cache"]=mcells
   }
   for row in mcells {
      cells=__append(cells,[row[0],_ui_px(float(row[1])),_ui_px(float(row[2])),row[3],row[4],row[5],row.get(6,"")])
   }
   _editor_values["modeline_cells"]=cells
   _editor_values["perf_hotspot"]=[]
   mut f64 mx=in_mx, my=in_my
   if !has_mouse {
      def mouse=window.mouse_pos(_editor_get("win"))
      mx=float(mouse[0])
      my=float(mouse[1])
   }
   def bool row_hot = my >= y && my < y + h
   def text_y=_text_center_y_for(font,y,h)
   mut runs=[]
   for row in cells {
      def id=to_str(row[0]),x=float(row[1]),w=float(row[2]),tone=to_str(row[5])
      def str icon=to_str(row.get(6,""))
      def hot=row_hot && mx >= x && mx < x + w
      if icon!="" {
         def on=_toolbar_selected(id)
         if on || hot { _fill_rect(x,y+_ui_px(2.0),w,h-_ui_px(4.0),C_LINE_2) }
         if id=="sidebar" { _fill_rect(x+w-1.0,y+_ui_px(5.0),1.0,max(0.0,h-_ui_px(10.0)),C_LINE) } elif id=="terminal" { _fill_rect(x,y+_ui_px(5.0),1.0,max(0.0,h-_ui_px(10.0)),C_LINE) }
         def edge=min(_ui_px(16.0),min(max(0.0,w-_ui_px(6.0)),max(0.0,h-_ui_px(6.0))))
         _draw_icon(icon,x+(w-edge)*0.5,_center_y(y,h,edge),edge,on ? C_ACCENT : (hot ? C_TEXT : C_MUTED))
         if on { _fill_rect(x+_ui_px(3.0),y+h-_ui_px(2.0),max(0.0,w-_ui_px(6.0)),_ui_px(2.0),C_ACCENT) }
         continue
      }
      def color=tone=="warn" ? U_WARN : (tone=="accent2" ? U_ACCENT_2 : (tone=="accent" ? U_ACCENT : (tone=="text" ? U_TEXT : U_MUTED)))
      if hot { _fill_rect(x,y+_ui_px(2.0),w,h-_ui_px(4.0),C_LINE_2) }
      if id!="message" && id!="document" { _fill_rect(x,y+_ui_px(7.0),1.0,max(0.0,h-_ui_px(14.0)),C_LINE) }
      runs=_append_text_run(runs,to_str(row[3]),x+_ui_px(6.0),text_y,color)
      if id=="performance" { _editor_values["perf_hotspot"]=[x,y,w,h] }
   }
   _flush_rects()
   if runs.len>0 { ui_batch.queue_text_runs_flat_colors(font,runs) }
   0
}

fn _draw_modeline_tip(dict lay,f64 mx,f64 my) {
   def f64 sy=float(lay.get("status_y",0.0))
   def f64 sh_bar=float(lay.get("status_h",_status_h()))
   if (my<sy || my>=sy+sh_bar) && _editor_values.get("modeline_hover","")=="" { return }
   if !bool(_editor_get("st").get("show_status",true)) || _editor_overlay_active() { return }
   def row=(my>=sy && my<sy+sh_bar) ? _modeline_hit(lay,mx,my) : []
   def id=row.len>0 ? to_str(row[0]) : ""
   if id!=_editor_values.get("modeline_hover","") {
      _editor_values["modeline_hover"]=id
      _editor_values["modeline_hover_since"]=ticks()
   }
   if id=="" || ticks()-int(_editor_values.get("modeline_hover_since",0))<450000000 { return }
   def tip=_modeline_text(to_str(row[4]))
   def font=int(_editor_get("font_small")),sw=_layout_sw(lay)
   def w=min(max(1.0,sw-12.0),_measure_ui(font,tip,120.0)+20.0)
   def x=max(6.0,min(mx-w*0.5,sw-w-6.0)),y=max(0.0,float(lay.get("status_y",0.0))-32.0)
   _fill_rect(x,y,w,26.0,C_PANE_2)
   _stroke_rect(x,y,w,26.0,C_LINE_2)
   _text_center(font,_fit_chrome_text(font,tip,w-12.0),x+w*0.5,_row_text_y(font,y,26.0),C_TEXT)
}

fn _bench_text() str {
   mut out = ""
   mut i = 0
   while i < 420 {
      out = out + "fn bench_" + to_str(i) + "() int { return " + to_str(i) + " + value_" + to_str(i % 17) + " }\n"
      i += 1
   }
   out
}

fn _initial_buffers() list {
   if probe_flags.get("GIT_INLINE", false) {
      ;; Blame a library with long history that keeps its place: a file moved
      ;; since the last commit has none.
      def p = ospath.join(getcwd(), "core/common.ny")
      match file_read(p) {
         ok(raw) -> { return [ed.buffer("common.ny", p, to_str(raw))] }
         err(_) -> { return [ed.buffer("common.ny", p, "")] }
      }
   }
   if probe_flags.get("INLAY_LIVE", false) { return [ed.buffer("inlay-live.ny", "/tmp/ny-inlay-live.ny", "def answer = 43\nfn demo() {\n   answer\n}\n")] }
   if probe_flags.get("TERMINAL_DUMP", false) { return [ed.buffer("terminal-visual.ny", "", "use core\nprint(\"terminal visual probe\")\n")] }
   if probe_flags.get("TEXTGRID", false) { return [ed.buffer("textgrid.ny", "", "fn main() int {\n\tprint(\"grid\")\n   return 0\n}\n")] }
   if probe_flags.get("BENCH", false) || probe_flags.get("SCROLLBAR", false) { return [ed.buffer(probe_flags.get("BENCH", false) ? "bench.ny" : "scrollbar.ny", "", _bench_text())] }
   if probe_flags.get("ZOOM", false) { return [ed.buffer("zoom-test.ny", "", "use core\n")] }
   if probe_flags.get("GOTO", false) { return [ed.buffer("goto-test.ny", "", "use core\nfn local_target() int { return 1 }\nfn main() int {\n   local_target()\n   project_target()\n}\n")] }
   if probe_flags.get("MULTICURSOR", false) || probe_flags.get("COLUMN", false) { return [ed.buffer("multi-cursor.ny", "", "aaa\nbbb\nccc")] }
   if probe_flags.get("BUFFER_SEARCH", false) { return [ed.buffer("first.ny", "", "alpha"), ed.buffer("second.ny", "", "warmup\nα ALPHA alpha")] }
   if probe_flags.get("FIND", false) || probe_flags.get("PALETTE", false) || probe_flags.get("POPUPS", false) || probe_flags.get("WHICH_KEY", false) || probe_flags.get("GOTO_LINE", false) { return [ed.buffer("ui-probe.ny", "", PROBE_TEXT)] }
   if probe_flags.get("UNIFIED_KEYS", false) { return [ed.buffer("unified-keys.ny", "", "alpha\nbravo\ncharlie")] }
   if probe_flags.get("ESCAPE", false) { return [ed.buffer("escape-test.ny", "", "use core\n")] }
   if probe_flags.get("NAV", false) || probe_flags.get("TAB", false) { return [ed.buffer("nav-a.ny", "", "alpha"), ed.buffer("nav-b.ny", "", "beta")] }
   if probe_flags.get("SELECT", false) { return [ed.buffer("select-all.ny", "", "one\ntwo\nthree")] }
   if probe_flags.get("IMAGE", false) { return [session.read_buffer(_write_image_probe_fixture())] }
   if probe_flags.get("GIT", false) { return [ed.buffer("git-panel.ny", "", "use core\n")] }
   if probe_flags.get("CHORD", false) { return [ed.buffer("chord-test.ny", "", "")] }
   if probe_flags.get("UNDO", false) { return [ed.buffer("undo-test.ny", "", "a")] }
   if probe_flags.get("INPUT", false) { return [ed.buffer("input-test.ny", "", PROBE_TEXT)] }
   if _editor_get("files_request").get("mode","")=="files" { return [ed.buffer("untitled.ny", "", "")] }
   def project_root = common.env_trim("NY_EDITOR_PROJECT_ROOT")
   def fallback = project_root.len > 0 ? ospath.join(project_root, "README.md") : "README.md"
   if _editor_get("scene_start").len>0 { return session.seed_buffers(_editor_get("scene_start")["documents"],fallback) }
   mut files=["editor"]
   if _editor_get("files_request").get("mode","")!="display" {
      def args=cli.args()
      for i in range(1,args.len) {
         def arg=args[i]
         if !str.endswith(str.lower(to_str(arg)),".nydaw") && !(args.contains("--audio") && (sound_player.accepts(to_str(arg)) || osfs.is_dir(to_str(arg)))) { files=files.append(arg) }
      }
   }
   session.seed_buffers(files,fallback)
}

;; Application lifecycle. These phases keep initialization side effects in the
;; same order as the original entrypoint, and are not run at import time.
fn _configure() {
   _rail_transition={}
   _dock_transition={}
   _inspector_transition={}
   _panel_motion_ready=false
   _terminal_closing=false
   def config = launch.startup_config()
   START_W = int(config.get("START_W", 0))
   START_H = int(config.get("START_H", 0))
   START_FLAGS = int(config.get("START_FLAGS", 0))
   EDITOR_PRESENT_MODE = str(config.get("EDITOR_PRESENT_MODE", ""))
   UI_DENSITY = f64(config.get("UI_DENSITY", 0.0))
   FONT_TITLE_SIZE = int(config.get("FONT_TITLE_SIZE", 0))
   FONT_BODY_SIZE = int(config.get("FONT_BODY_SIZE", 0))
   FONT_SMALL_SIZE = int(config.get("FONT_SMALL_SIZE", 0))
   FONT_MODELINE_SIZE = int(config.get("FONT_MODELINE_SIZE", 0))
   TOP_H = f64(config.get("TOP_H", 0.0))
   launch.configure_renderer()
   editor_state = EditorState(borrow(dict(128)))
   _editor_values = borrow(editor_state.data)
}

fn _initialize_window() bool {
   ;; Post passes that read scene depth (depth of field, TAA, FXAA) need
   ;; the single-sample scene, and so do the sun's shadow maps: resolving a
   ;; multisampled map averages depths across edges, which leaves halos and
   ;; teeth, and keeps the map at the window's size. Vulkan therefore starts
   ;; with one sample and FXAA, until play picks its own antialiasing.
   def bool post=dof.requested() || common.env_truthy("NY_UI_TAA") || common.env_truthy("NY_UI_FXAA")
   def int asked=gfx.get_backend_type()
   def bool vulkan=asked==int(gfx.BACKEND_VK) || asked==int(gfx.BACKEND_AUTO)
   def config=ui_app.app_startup_render_config(vulkan ? 1 : 4,false,false)
   if vulkan && int(config["msaa"])==1 && !common.env_present("NY_UI_TAA") && !common.env_present("NY_UI_FXAA") { _=scene_fxaa.set_enabled(true) }
   def int samples=post ? 1 : int(config["msaa"])
   _editor_values["win"] = gfx.init_window(START_W, START_H, "Nytrix Editor", START_FLAGS, EDITOR_PRESENT_MODE, false, samples)
   if !_editor_get("win") { panic("window init failed") }
   window.set_exit_key(_editor_get("win"), key.KEY_NULL)
   if is_dict(_editor_get("win")) && !!_editor_get("win").get("_mock", false) && !common.env_truthy("NYTRIX_UI_REPLAY") && !ui_dump.auto_dump_enabled() {
      if gfx.begin_frame_clear(gui.theme_color("bg_canvas")) { gfx.end_frame() }
      gfx.close_window()
      return false
   }
   if gfx.get_active_backend_name() == "opengl" {
      if gfx.begin_frame_clear(gui.theme_color("bg_canvas")) {
         gfx.set_ortho_2d(0.0, float(START_W), 0.0, float(START_H))
         gfx.draw_rect_fast(0.0, 0.0, float(START_W), 2.0, gui.theme_color_u32("accent"))
         gfx.end_frame()
      }
   }
   true
}

fn _initialize_resources() {
   _code_dpi=_code_monitor_dpi()
   _code_metrics(ui_app.app_effective_scale(_code_dpi,ui_app.app_preferred_zoom()))
   gui.set_scale(_code_scale)
   _editor_values["font_title"] = _load_editor_font(TITLE_FONT_CANDIDATES, int(_editor_get("font_title_size")))
   _editor_values["font_body"] = _load_editor_font(UI_FONT_CANDIDATES, int(_editor_get("font_body_size")))
   _editor_values["font_small"] = _load_editor_font(CHROME_FONT_CANDIDATES, int(_editor_get("font_small_size")))
   _editor_values["font_modeline"] = _load_editor_font(MODELINE_FONT_CANDIDATES, int(_editor_get("font_modeline_size")))
   cursor_arrow = window.create_standard_cursor(window.ARROW_CURSOR)
   cursor_text = window.create_standard_cursor(window.IBEAM_CURSOR)
   cursor_resize = window.create_standard_cursor(window.RESIZE_EW_CURSOR)
   cursor_resize_ns = window.create_standard_cursor(window.RESIZE_NS_CURSOR)
   def body_advance = gfx.font_cell_advance(int(_editor_get("font_body")))
   def small_advance = gfx.font_cell_advance(int(_editor_get("font_small")))
   def modeline_advance = gfx.font_cell_advance(int(_editor_get("font_modeline")))
   _editor_values["FONT_BODY_ADV"] = body_advance >= 2.0 && body_advance <= float(int(_editor_get("font_body_size"))) * 2.0 ? body_advance : float(int(_editor_get("font_body_size"))) * 0.6
   _editor_values["FONT_SMALL_ADV"] = small_advance >= 2.0 && small_advance <= float(int(_editor_get("font_small_size"))) * 2.0 ? small_advance : float(int(_editor_get("font_small_size"))) * 0.6
   _editor_values["FONT_MODELINE_ADV"] = modeline_advance >= 2.0 && modeline_advance <= float(int(_editor_get("font_modeline_size"))) * 2.0 ? modeline_advance : float(int(_editor_get("font_modeline_size"))) * 0.6
   ;; The modeline font is monospace and its advance is measured, so clipping
   ;; needs only a small margin. A 35% margin cut text a third too early.
   _editor_values["FONT_MODELINE_CLIP_ADV"] = max(4.0, float(_editor_get("FONT_MODELINE_ADV")) * 1.06)
   INPUT_TRACE = common.env_truthy("NY_EDITOR_INPUT_TRACE")
   SHOW_LAST_KEY = common.env_truthy("NY_EDITOR_SHOW_LAST_KEY")
   _apply_editor_colors()
}

fn _apply_editor_colors() {
   CODE_COLORS = gui.theme_syntax()
   C_BG = gfx.color_alpha(gui.theme_color("bg_canvas"), 1.0)
   EDITOR_ICON_GAIN = _light_canvas() ? 0.44 : 1.0
   C_RAIL = gfx.color_alpha(gui.theme_color("surface_dock"), 1.0)
   C_PANE = gfx.color_alpha(gui.theme_color("bg_canvas"), 1.0)
   C_PANE_2 = gui.theme_color("surface_panel")
   C_TEXT = gfx.color_alpha(gui.theme_color("text"), 1.0)
   C_MUTED = gfx.color_alpha(gui.theme_color("text_dim"), 1.0)
   C_DIM = gfx.color_alpha(gui.theme_color("text_muted"), 1.0)
   C_LINE = gfx.color_alpha(gui.theme_color("surface_panel"), 1.0)
   C_LINE_2 = gui.theme_color("surface_control")
   C_ACCENT = gfx.color_alpha(gui.theme_color("accent"), 1.0)
   C_ACCENT_2 = gfx.color_alpha(gui.theme_color("text_dim"), 1.0)
   C_CYAN = _code_color("cyan")
   C_OK = gfx.color_alpha(gui.theme_color("ok"), 1.0)
   C_CHIP = gfx.color_alpha(gui.theme_color("surface_panel"), 1.0)
   C_KEYWORD = _code_color("keyword")
   C_TYPE = _code_color("type")
   C_STRING = _code_color("string")
   C_NUMBER = _code_color("number")
   C_COMMENT = gfx.color_alpha(gui.theme_color("text_muted"), 1.0)
   C_FUNC = _code_color("func")
   C_OPERATOR = _code_color("operator")
   C_PUNCT = gfx.color_alpha(gui.theme_color("text_dim"), 1.0)
   C_PREPROC = _code_color("preproc")
   C_PROPERTY = _code_color("property")
   C_PARAM = _code_color("param")
   C_VAR = gfx.color_alpha(gui.theme_color("text"), 1.0)
   C_WARN = gfx.color_alpha(gui.theme_color("warn"), 1.0)
   ;; Resolve overlays once against the canvas. A selection over the current
   ;; line has the same contrast as the rest of the selected range.
   C_SELECT = gfx.color_lerp(C_BG, C_ACCENT, _light_canvas() ? 0.10 : 0.22)
   C_ACTIVE_LINE = _light_canvas() ? gfx.color_lerp(C_BG, gfx.WHITE, 0.31) : gfx.color_lerp(C_BG, C_ACCENT, 0.08)
   C_MATCH = _light_canvas() ? gfx.color_lerp(C_BG, _code_color("match"), 0.50) : gfx.color_lerp(C_BG, C_WARN, 0.20)
   U_TEXT = _pack(C_TEXT)
   U_MUTED = _pack(C_MUTED)
   U_DIM = _pack(C_DIM)
   U_ACCENT = _pack(C_ACCENT)
   U_ACCENT_2 = _pack(C_ACCENT_2)
   U_CYAN = _pack(C_CYAN)
   U_WARN = _pack(C_WARN)
   U_KEYWORD = _pack(C_KEYWORD)
   C_DIAG_ERROR = gfx.color_alpha(gui.theme_color("danger"), 1.0)
   C_DIAG_WARN = gfx.color_alpha(gui.theme_color("warn"), 1.0)
   C_DIAG_INFO = _code_color("diag_info")
   C_DIAG_HINT = gfx.color_alpha(gui.theme_color("text_muted"), 1.0)
   C_BREAK = gfx.color_alpha(gui.theme_color("danger"), 1.0)
   C_EXEC = gfx.color_alpha(gui.theme_color("warn"), 1.0)
}

fn _initialize_state() {
   _editor_values["st"] = dict(0)
   _editor_values["hist"] = borrow(history.new())
   _editor_values["find_state"] = borrow(find.state())
   _editor_values["find_content_rev"] = -1
   _editor_values["palette_state"] = borrow(pal.state())
   _editor_values["chord_state"] = borrow(chord.empty_state())
   _editor_values["command_cfg"] = borrow(cmd.config())
   _editor_values["lsp_state"] = borrow(lsp.new())
   _editor_values["lsp_popup"] = dict(0)
   _editor_values["dap_state"] = borrow(dap.new())
   _editor_values["dap_panel"] = true
   _editor_values["lsp_dirty_at"] = 0
   _editor_values["semantic_path"] = ""
   _editor_values["semantic_requested_path"] = ""
   _editor_values["semantic_lines"] = dict(0)
   _editor_values["inlay_path"] = ""
   _editor_values["inlay_requested_path"] = ""
   _editor_values["inlay_lines"] = dict(0)
   _editor_values["inlay_hit_rects"] = []
   _editor_values["inlay_hover_key"] = ""
   _editor_values["inlay_hover_frames"] = 0
   _editor_values["code_lens_path"] = ""
   _editor_values["code_lens_requested_path"] = ""
   _editor_values["code_lens_lines"] = dict(0)
   _editor_values["code_lens_rects"] = []
   _editor_values["fold_path"] = ""
   _editor_values["fold_requested_path"] = ""
   _editor_values["fold_ranges"] = []
   _editor_values["fold_collapsed"] = dict(0)
   _editor_values["fold_rects"] = []
   _editor_values["blame_on"] = false
   _editor_values["blame_path"] = ""
   _editor_values["blame_lines"] = dict(0)
   _editor_values["blame_hunks"] = dict(0)
   _editor_values["git_inline_runs"] = []
   _editor_values["lsp_auto"] = ""
   _editor_values["lsp_auto_at"] = 0
   _editor_values["ui_state"] = borrow(interact.new())
   _editor_values["term_state"] = borrow(termpane.new(int(_editor_get("font_body"))))
   _editor_values["completion_state"] = dict(6)
   _editor_get("completion_state")["open"] = false
   _editor_get("completion_state")["items"] = []
   _editor_get("completion_state")["index"] = 0
   _editor_get("completion_state")["prefix"] = ""
   _editor_get("completion_state")["x"] = 0.0
   _editor_get("completion_state")["y"] = 0.0
   _editor_values["peek_state"] = dict(6)
   _editor_get("peek_state")["open"] = false
   _editor_get("peek_state")["title"] = ""
   _editor_get("peek_state")["body"] = ""
   _editor_get("peek_state")["path"] = ""
   _editor_get("peek_state")["line"] = 0
   _editor_get("peek_state")["col"] = 0
   _editor_values["color_state"] = borrow(colorpicker.state())
   _editor_values["project_drag"] = dict(5)
   _editor_get("project_drag")["active"] = false
   _editor_get("project_drag")["armed"] = false
   _editor_get("project_drag")["entry"] = dict(8)
   _editor_get("project_drag")["x"] = 0.0
   _editor_get("project_drag")["y"] = 0.0
   _editor_values["project_selection"] = borrow([])
   _editor_values["project_selection_rev"] = 0
   _editor_values["project_selection_anchor"] = ""
   _editor_values["section_drag"] = dict(4)
   _editor_get("section_drag")["active"] = false
   _editor_get("section_drag")["section"] = ""
   _editor_get("section_drag")["x"] = 0.0
   _editor_get("section_drag")["y"] = 0.0
   ;; Process-lifetime frame caches: these globals are reused across frames and
   ;; reset as editor state changes. They are not function-scoped owned slots.
   _editor_values["image_preview_cache"] = borrow(dict(32))
   _editor_values["nav_back"] = borrow([])
   _editor_values["nav_forward"] = borrow([])
   _editor_values["nav_live_loc"] = borrow([])
   _editor_values["nav_live_idx"] = 0
   _editor_values["nav_prev_idx"] = -1
   _editor_values["nav_next_idx"] = -1
   _editor_values["nav_probe_phase"] = 0
   _editor_values["content_rev"] = 0
   _editor_values["fold_view_cache_rev"] = -1
   _editor_values["fold_view_cache_len"] = -1
   _editor_values["fold_view_cache"] = borrow([])
   _editor_values["syntax_cache_rev"] = -1
   _editor_values["syntax_run_cache"] = borrow(dict(256))
   _editor_values["syntax_flat_cache"] = borrow(dict(256))
   _editor_values["syntax_lang_cache"] = borrow(dict(32))
   _editor_values["visible_runs_cache_key"] = ""
   _editor_values["visible_line_runs_cache"] = borrow([])
   _editor_values["visible_text_runs_cache"] = borrow([])
   _editor_values["visible_color_runs_cache"] = borrow([])
   _editor_values["width_cache_rev"] = -1
   _editor_values["width_cache"] = borrow(dict(512))
   _editor_values["ui_measure_cache"] = borrow(dict(512))
   _editor_values["modeline_cache_key"] = ""
   _editor_values["modeline_cache"] = borrow(dict(8))
   _editor_values["outline_cache_rev"] = -1
   _editor_values["outline_cache_name"] = ""
   _editor_values["outline_cache"] = borrow([])
   _editor_values["definition_cache_rev"] = -1
   _editor_values["definition_cache_name"] = ""
   _editor_values["definition_cache"] = borrow(dict(64))
   _editor_values["project_definition_cache_key"] = ""
   _editor_values["project_definition_cache"] = borrow(dict(512))
   _editor_values["project_definition_scanned"] = borrow(dict(256))
   _editor_values["project_definition_cache_complete"] = false
   _editor_values["context_state"] = borrow(prompt.context_state())
   _editor_values["rename_state"] = borrow(prompt.rename_state())
   _editor_values["fps_state"] = borrow(ui_runtime.fps_begin())
   _editor_values["reuse_state"] = borrow(ui_reuse.make())
   _editor_values["frame_count"] = 0
   _editor_values["reuse_present_count"] = 0
   _editor_values["begin_fail_count"] = 0
   _editor_values["frame_events_seen"] = false
   _editor_values["next_cache_save_time"] = 0.0
   _editor_values["force_full_redraw"] = 0
   _editor_values["last_escape_ns"] = 0
   _editor_values["auto_dump_done"] = false
   _editor_values["cursor_kind"] = ""
   _editor_values["perf_advisor_reports"] = 0
   _editor_values["perf_visible"] = common.env_truthy("NY_EDITOR_PERF_MONITOR")
   _editor_values["inspector_tab"]=0
   _editor_values["inspector_focus"]=false
   _editor_values["inspector_info_reveal"]=false
   _editor_values["inspector_info_rev"]=-1
   _editor_values["inspector_info_buffer"]=-1
   _editor_values["inspector_info_bytes"]=0
   _editor_values["inspector_display"]=borrow(display_frames.create())
   _editor_get("inspector_display")["defer_controls"]=true
   _editor_values["quit_approved"]=false
   _editor_values["quit_choice"]=0
   _editor_values["quit_pressed"]=-1
   _editor_values["quit_notice"]=""
   _editor_values["escape_held"]=false
   _editor_values["perf_last_start_ns"] = 0
   _editor_values["perf_samples"] = borrow([])
   _editor_values["perf_next_slot"] = 0
   _editor_values["perf_sample_count"] = 0
   _editor_values["perf_avg_ms"] = 0.0
   _editor_values["perf_p95_ms"] = 0.0
   _editor_values["perf_worst_ms"] = 0.0
   _editor_values["perf_pacing_fps"] = 0
   _editor_values["perf_hitches"] = 0
   _editor_values["perf_p99_ms"] = 0.0
   _editor_values["perf_gc_collections"] = __heap_collect(10)
   _editor_values["perf_gc_freed_bytes"] = __heap_collect(13)
   _editor_values["perf_gc_last_pause_us"] = __heap_collect(14)
   _editor_values["perf_gc_longest_pause_us"] = __heap_collect(16)
   _editor_values["perf_gc_hitch_frames"] = 0
   _editor_values["perf_gc_hitch_matches"] = 0
   _editor_values["perf_gc_pending_collections"] = 0
   _editor_values["perf_alloc_total"] = 0
   _editor_values["perf_alloc_frames"] = 0
   _editor_values["perf_alloc_max"] = 0
   _editor_values["perf_update_ms"] = 0.0
   _editor_values["perf_events_ms"] = 0.0
   _editor_values["perf_draw_ms"] = 0.0
   _editor_values["perf_submit_ms"] = 0.0
   _editor_values["perf_total_ms"] = 0.0
   _editor_values["perf_top_ms"] = 0.0
   _editor_values["perf_rail_ms"] = 0.0
   _editor_values["perf_editor_ms"] = 0.0
   _editor_values["perf_status_ms"] = 0.0
   _editor_values["perf_hotspot"] = borrow([])
   _editor_values["frame_hash_done"] = false
   _editor_values["edit_scroll_accum"] = 0.0
   _editor_values["palette_scroll_accum"] = 0.0
   _editor_values["which_key_scroll_accum"] = 0.0
   _editor_values["which_key_scroll"] = 0
   _editor_values["which_key_prefix"] = ""
   _editor_values["which_key_rows_cache"] = borrow([])
   _editor_values["suppress_char_cp"] = 0
   _editor_values["tree_scroll_accum"] = 0.0
   _editor_values["outline_scroll_accum"] = 0.0
   _editor_values["git_scroll_accum"] = 0.0
   _editor_values["timeline_scroll_accum"] = 0.0
   _editor_values["project_state"] = project.new(common.env_trim("NY_EDITOR_PROJECT_ROOT"))
   _editor_get("project_state")["show_hidden"]=common.env_truthy("NY_EDITOR_SHOW_HIDDEN")
   auto_dump_delay = ui_dump.auto_dump_delay_frames(8)
   timeout_limit = ui_runtime.timeout_ns(0)
   probe_flags = launch.probe_flags()
   MOCK_BENCH_FAST = probe_flags.get("BENCH", false) && common.env_truthy("NY_UI_HEADLESS") && common.env_truthy("NY_EDITOR_BENCH_LEAN") && !common.env_truthy("NYTRIX_AUTO_DUMP")
   RAIL_CACHE = !common.env_truthy("NY_EDITOR_DISABLE_RAIL_CACHE")
   BENCH_FRAME_LIMIT = int(common.env_int_clamped("NY_EDITOR_BENCH_FRAMES", 240, 1, 100000))
   BENCH_WARMUP_FRAMES = int(common.env_int_clamped("NY_EDITOR_BENCH_WARMUP_FRAMES", 1, 0, 10000))
   FRAME_TRACE = common.env_truthy("NY_EDITOR_FRAME_TRACE")
   FRAME_TRACE_LIMIT = int(common.env_int_clamped("NY_EDITOR_FRAME_TRACE_FRAMES", 5, 1, 100000))
   ;; Replay without hash is a timing/interaction fixture, not a capture test.
   ;; Forcing the framebuffer hash in that mode introduces a GPU readback and
   ;; a render-worker barrier on every frame, obscuring real frame throughput.
   FRAME_HASH = common.env_truthy("NY_EDITOR_FRAME_HASH") || common.env_truthy("NY_UI_FRAME_HASH_LOCK") ||
   (common.env_truthy("NYTRIX_UI_REPLAY") && common.env_trim("NYTRIX_UI_REPLAY_HASH") != "0")
   FRAME_HASH_FRAME = int(common.env_int_clamped("NY_EDITOR_FRAME_HASH_FRAME", 2, 0, 1000000))
   FRAME_HASH_EXPECT = common.env_trim("NY_EDITOR_FRAME_HASH_EXPECT")
   OMNI_TRACE = common.env_truthy("NY_EDITOR_OMNI") || common.env_truthy("NY_EDITOR_STATE_DUMP")
   OMNI_TRACE_FRAMES = int(common.env_int_clamped("NY_EDITOR_OMNI_FRAMES", 8, 1, 100000))
   OMNI_TRACE_EVERY = int(common.env_int_clamped("NY_EDITOR_OMNI_EVERY", 1, 1, 100000))
   PERF_ADVISOR = FRAME_TRACE || common.env_truthy("NY_EDITOR_PERF_ADVISOR")
   PERF_LOG = common.env_truthy("NY_EDITOR_PERF_LOG")
   ALLOC_GATE = common.env_truthy("NY_EDITOR_ALLOC_GATE")
   ALLOC_GATE_WARMUP = int(common.env_int_clamped("NY_EDITOR_ALLOC_GATE_WARMUP", 8, 0, 100000))
   PERF_ADVISOR_MIN_MS = int(common.env_int_clamped("NY_EDITOR_PERF_ADVISOR_MIN_MS", 18, 1, 1000))
   PERF_ADVISOR_LIMIT = int(common.env_int_clamped("NY_EDITOR_PERF_ADVISOR_FRAMES", 12, 1, 10000))
   CACHE_SAVE_SECONDS = int(common.env_int_clamped("NY_EDITOR_CACHE_SAVE_SECONDS", 5, 1, 300))
   PROJECT_OPEN_CACHE_LIMIT = int(common.env_int_clamped("NY_EDITOR_PROJECT_OPEN_CACHE_LIMIT", 1024, 0, 10000))
   BEGIN_FAIL_LIMIT = int(common.env_int_clamped("NY_EDITOR_BEGIN_FAIL_LIMIT", 180, 1, 10000))
   EVENT_FRAME_LIMIT = int(common.env_int_clamped("NY_EDITOR_MAX_EVENTS_PER_FRAME", 384, 32, 8192))
   COMPLETION_SCAN_RADIUS = int(common.env_int_clamped("NY_EDITOR_COMPLETION_SCAN_RADIUS", 900, 64, 20000))
   COMPLETION_SCAN_MAX_LINES = int(common.env_int_clamped("NY_EDITOR_COMPLETION_SCAN_MAX_LINES", 4000, 128, 1000000))
   IDLE_REUSE_WARMUP = int(common.env_int_clamped("NY_EDITOR_IDLE_REUSE_WARMUP", 1, 0, 128))
   IDLE_REUSE_INTERVAL = int(common.env_int_clamped("NY_EDITOR_IDLE_REUSE_INTERVAL", 1200, 1, 100000))
   LSP_TRACE = common.env_truthy("NY_EDITOR_LSP_TRACE")
   _editor_get("palette_state")["cfg"] = _editor_get("command_cfg")
}

fn _initialize_buffers() {
   def initial_buffers = _initial_buffers()
   _editor_values["st"] = ed.state(initial_buffers)
   _editor_get("st")["focus"] = "editor"
   _editor_get("st")["show_hierarchy"] = true
   _editor_get("st")["show_titlebar"] = true
   _editor_get("st")["show_project"] = true
   _editor_get("st")["show_outline"] = true
   _editor_get("st")["show_status"] = true
   _editor_get("st")["show_line_numbers"] = true
   _editor_get("st")["show_indent_guides"] = false
   _editor_get("st")["scroll_follow"] = true
   _editor_get("st")["outline_scroll"] = 0
   _editor_get("st")["rail_tab"] = "files"
   _editor_get("st")["project_loaded"] = false
   _editor_get("st")["git_loaded"] = false
   _editor_get("st")["drag_terminal"] = false
   _editor_get("st")["drag_scrollbar"] = false
   _editor_get("st")["scrollbar_target"] = dict(0)
   _editor_get("st")["git_scroll"] = 0
   _editor_get("st")["timeline_scroll"] = 0
   _editor_get("st")["rail_split"] = 0.0
   _editor_get("st")["term_h"] = 220.0
   _load_ui_cache()
   if bool(_editor_get("st").get("show_project", true)) && bool(_editor_get("st").get("show_hierarchy", true)) { _ensure_project_tree() }
   if MOCK_BENCH_FAST {
      _editor_get("st")["show_hierarchy"] = false
      _editor_get("st")["show_project"] = false
      _editor_get("st")["show_outline"] = false
      _editor_get("st")["rail_w"] = 0.0
   }
   _editor_values["next_cache_save_time"] = gfx.get_time() + float(CACHE_SAVE_SECONDS)
   _nav_record_current()
   _editor_values["fps_state"] = ui_runtime.fps_begin()
   if probe_flags.get("NAV", false) {
      _nav_push_current()
      _editor_values["st"] = ed.select_buffer(_editor_get("st"), 1)
      _buffer_changed(false)
      _nav_record_current()
   }
   _lsp_sync_current(true)
}

fn _run_startup_probes() {
   if probe_flags.get("PERF", false) {
      _editor_get("st")["show_status"] = true
      _editor_values["perf_visible"] = false
      _perf_toggle()
      assert(bool(_editor_get("perf_visible")), "monitor toggles on")
      mut int pi = 0
      while pi < 120 {
         _perf_add_pacing_sample(pi < 108 ? 16.0 : 50.0)
         pi += 1
      }
      _perf_analyze_pacing()
      assert(_editor_get("perf_samples").len == PERF_HISTORY_LIMIT, "bounded pacing history")
      assert(int(_editor_get("perf_hitches")) == 12 && float(_editor_get("perf_p95_ms")) >= 50.0, "p95/hitch tracking")
      _perf_add_pacing_sample(8.0)
      assert(_editor_get("perf_samples").len == PERF_HISTORY_LIMIT, "bounded ring replacement")
      _perf_reset()
      print("EDITOR-PERF-OK")
   }
   if probe_flags.get("GOTO", false) {
      def root = common.env_trim("NY_EDITOR_PROBE_GOTO_ROOT")
      mut target_path = common.env_trim("NY_EDITOR_PROBE_GOTO_TARGET")
      if target_path.len <= 0 && root.len > 0 { target_path = ospath.join(root, "defs.ny") }
      _editor_values["project_state"] = project.new(root)
      _editor_values["project_state"] = project.refresh(_editor_get("project_state"), 1, 32)
      _editor_get("st")["project_loaded"] = true
      _invalidate_project_definitions()
      _editor_get("st")["cursor_line"] = 3
      _editor_get("st")["cursor_col"] = 6
      _goto_definition()
      assert(int(_editor_get("st").get("cursor_line", -1)) == 1 && int(_editor_get("st").get("cursor_col", -1)) == 3, "goto local definition")
      _editor_get("st")["cursor_line"] = 4
      _editor_get("st")["cursor_col"] = 7
      assert(root.len > 0 && file_exists(target_path), "goto project fixture")
      _goto_definition()
      assert(ospath.normalize(_current_path()) == ospath.normalize(target_path), "goto project definition path")
      assert(int(_editor_get("st").get("cursor_line", -1)) == 0, "goto project definition line")
      _editor_values["st"] = ed.state([ed.buffer("goto-empty.ny", "", "   \n")])
      _editor_get("st")["cursor_line"] = 0
      _editor_get("st")["cursor_col"] = 0
      _goto_definition()
      assert(int(_editor_get("st").get("cursor_line", -1)) == 0, "goto no symbol stays put")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("SOUND_PLAYER",false) {
      def file=common.env_trim("NY_EDITOR_PROBE_SOUND_PLAYER_FILE")
      assert(sound_player.accepts(file) && osfs.is_file(file),"sound player fixture")
      def str old_path=_current_path()
      def str old_text=_current_text()
      def int old_count=_editor_get("st").get("buffers",[]).len
      def f64 old_zoom=ui_app.app_preferred_zoom()
      _audio_workspace_open(file)
      assert(bool(_editor_get("audio_visible")),"open native player without DAW")
      def state=_editor_get("sound_player")
      def deadline=ticks()+10000000000
      while sound_player.busy(state) && ticks()<deadline { sound_player.prepare(state) msleep(5) }
      assert(!sound_player.busy(state) && state.get("item",{}).get("frames",0)>0,"sound player loaded source")
      assert(_audio_event(key.EVENT_KEY_PRESSED,{"key":key.KEY_M,"mods":key.MOD_CONTROL|key.MOD_SHIFT,"action":1}),"return shortcut")
      assert(!bool(_editor_get("audio_visible")) && !sound_player.busy(state),"return stops owned work")
      assert(_current_path()==old_path && _current_text()==old_text && _editor_get("st").get("buffers",[]).len==old_count,"original editor buffer unchanged")
      assert(ui_app.app_preferred_zoom()==old_zoom && gui.scale()==ui_app.app_effective_scale(_code_dpi,old_zoom),"shared scale restored")
      print("EDITOR-SOUND-PLAYER-HOST-OK")
      window.set_should_close(_editor_get("win"),true)
   }
   if probe_flags.get("ZOOM", false) {
      def f64 prior=ui_app.app_preferred_zoom()
      ;; Start away from either clamp; the probe must never write the user's
      ;; preference (fixture runs use NYTRIX_TEST_MODE / isolated config).
      def f64 baseline_zoom=_code_dpi<1.0 ? 1.25 : (_code_dpi>=2.0 ? 0.75 : 0.85)
      _=ui_app.app_set_ui_zoom(baseline_zoom)
      _=_sync_code_scale(0.0,true)
      def int start_size=int(_editor_get("font_body_size"))
      def f64 start_line_h=_line_h(),start_status_h=_status_h(),start_top_h=_top_h()
      def f64 start_scale=_code_scale
      def dict line_limit_lay={"edit_w":4000.0}
      def int start_line_limit=_line_limit(line_limit_lay)
      def int start_rows=_code_visible_rows(600.0)
      _run_command("zoom-in")
      def f64 expected=ui_app.app_ui_zoom_key(key.KEY_EQUAL,baseline_zoom,_code_dpi)
      assert(ui_app.app_absf(ui_app.app_preferred_zoom()-expected)<0.001,"editor zoom uses shared logical preference")
      assert(ui_app.app_absf(gui.scale()-ui_app.app_effective_scale(_code_dpi,expected))<0.001,"editor effective DPI scale")
      if _code_scale>start_scale {
         assert(int(_editor_get("font_body_size"))>start_size,"editor zoom scales body font")
         assert(_line_h()>start_line_h && _status_h()>start_status_h && _top_h()>start_top_h,"font and chrome metrics scale together")
         assert(_line_limit(line_limit_lay)<start_line_limit && _code_visible_rows(600.0)<start_rows,"visible text geometry follows scale")
      }
      def dict lay=_editor_shell_layout(900.0,740.0,_editor_get("st"))
      def f64 row_y=_editor_row_y(float(lay["edit_y"]),2)
      assert(_code_row_at(lay,row_y+_line_h()*0.5,0)==2,"scaled mouse row matches painted row")
      assert(int(_editor_get("term_state").get("font",0))==int(_editor_get("font_body")),"terminal font follows shared zoom")
      _run_command("zoom-out")
      assert(int(_editor_get("font_body_size"))==start_size && _line_h()==start_line_h,"reverse zoom restores font and row metrics")
      _run_command("zoom-reset")
      assert(ui_app.app_absf(ui_app.app_preferred_zoom()-ui_app.app_default_zoom())<0.001,"editor resets shared preference")
      _=ui_app.app_set_ui_zoom(prior)
      _=_sync_code_scale(0.0,true)
      print("EDITOR-SHARED-ZOOM-OK")
      window.set_should_close(_editor_get("win"),true)
   }
   if probe_flags.get("FIND", false) {
      _run_command("find")
      _editor_values["find_state"] = find.set_query(_editor_get("find_state"), "tw")
      _find_refresh_now()
      assert(find.is_open(_editor_get("find_state")) && find.count(_editor_get("find_state")) >= 2, "ctrl-f find opens and matches")
      _find_step(1)
      assert(int(_editor_get("st").get("cursor_line", -1)) >= 10, "find next jumps")
      _editor_values["st"] = ed.state([ed.buffer("find-replace.ny", "", "one two\ntwo two")])
      _editor_values["hist"] = history.new()
      _editor_values["find_state"] = find.state()
      _find_replace_open()
      _editor_values["find_state"] = find.set_query(_editor_get("find_state"), "(tw)(o)")
      _editor_values["find_state"] = find.toggle_regex(_editor_get("find_state"))
      _editor_values["find_state"] = find.set_replacement(_editor_get("find_state"), "\\2\\1")
      _find_refresh_now()
      _find_replace_all()
      assert(_current_text() == "one otw\notw otw", "regex replace all")
      _undo()
      assert(_current_text() == "one two\ntwo two", "replace undo")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("BUFFER_SEARCH", false) {
      _handle_key({"key": key.KEY_F, "mods": key.MOD_CONTROL | key.MOD_SHIFT})
      assert(pal.items_mode(_editor_get("palette_state")) == "find-buffers", "multi-buffer search opens from its keymap")
      def query_text = "alpha"
      mut query_byte = 0
      while query_byte < query_text.len {
         _handle_palette_char({"char": load8(query_text, query_byte), "mods": 0})
         query_byte += 1
      }
      assert(_palette_matches().len == 3, "results include repeated matches and case variants in other buffers")
      _handle_palette_char({"char": 122, "mods": 0})
      assert(_palette_matches().len == 0, "literal query ignores fuzzy matches")
      _handle_palette_key({"key": key.KEY_BACKSPACE, "mods": 0})
      assert(_palette_matches().len == 3, "deleting the extra byte restores the result list")
      _handle_palette_key({"key": key.KEY_DOWN, "mods": 0})
      assert(pal.index(_editor_get("palette_state")) == 1, "Down selects the result in the other buffer")
      _handle_palette_key({"key": key.KEY_ENTER, "mods": 0})
      assert(int(_editor_get("st").get("active", -1)) == 1, "Enter switches to the selected result's buffer")
      assert(int(_editor_get("st").get("cursor_line", -1)) == 1 && _selected_text_all() == "ALPHA", "jump selects the exact byte span in the other buffer")
      print("EDITOR-MULTI-BUFFER-SEARCH-OK")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("QUICK_OPEN", false) {
      _run_command("open-file")
      assert(pal.is_open(_editor_get("palette_state")) && pal.items_mode(_editor_get("palette_state")) == "files", "quick open shows project files")
      def target = "editor.ny"
      mut k = 0
      while k < target.len {
         _handle_palette_char({"char": load8(target, k), "mods": 0})
         k += 1
      }
      def matches = _palette_matches()
      mut found = false
      mut i = 0
      while i < matches.len {
         if to_str(matches.get(i).get(3, "")) == "etc/labs/editor.ny" {
            _editor_values["palette_state"] = pal.set_index(_editor_get("palette_state"), i)
            found = true
            break
         }
         i += 1
      }
      assert(found, "quick open finds nested editor source")
      _palette_choose()
      assert(!pal.is_open(_editor_get("palette_state")) && str.str_contains(_current_path(), "etc/labs/editor.ny"), "quick open selects file and closes picker")
      print("EDITOR-QUICK-OPEN-OK")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("COLUMN", false) {
      _editor_values["st"] = ed.state([ed.buffer("column.ny", "", "abc\nabc\nabc")])
      _column_update(0, 1, 2, 2)
      assert(_selection_ranges_active().len == 3 && _selected_text_all() == "b\nb\nb", "column selection selects independent character ranges")
      _edit_insert("Z")
      assert(_current_text() == "aZc\naZc\naZc", "column typing replaces each row")
      _undo()
      assert(_current_text() == "abc\nabc\nabc", "column edit undoes as one operation")
      _column_update(0, 1, 2, 1)
      _edit_insert("!")
      assert(_current_text() == "a!bc\na!bc\na!bc", "zero-width column adds aligned cursors")
      _editor_values["st"] = ed.state([ed.buffer("indent.ny", "", "one\ntwo")])
      _editor_get("st")["cursor_line"] = 1
      _direct_key_fallback({"key": key.KEY_TAB, "mods": 0})
      assert(_current_text() == "one\n   two", "Tab indents at cursor")
      _direct_key_fallback({"key": key.KEY_TAB, "mods": key.MOD_SHIFT})
      assert(_current_text() == "one\ntwo", "Shift-Tab outdents line")
      _editor_values["fold_ranges"] = [{"start": 0, "end": 1}]
      _fold_apply(0, true)
      assert(_fold_visible_indices(ed.current_lines(_editor_get("st"))).len == 1, "collapsed fold updates the cached visible rows")
      _fold_open_all()
      assert(_fold_visible_indices(ed.current_lines(_editor_get("st"))).len == 2, "opening folds invalidates the visible row cache")
      print("EDITOR-COLUMN-OK")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("GOTO_LINE", false) {
      _run_command("goto-line")
      assert(pal.is_open(_editor_get("palette_state")) && pal.items_mode(_editor_get("palette_state")) == "goto-line", "go to line opens")
      _handle_palette_char({"char": 49, "mods": 0})
      _handle_palette_char({"char": 50, "mods": 0})
      assert(_palette_matches().len == 1, "go to line accepts number")
      _palette_choose()
      assert(!pal.is_open(_editor_get("palette_state")) && int(_editor_get("st").get("cursor_line", -1)) == 11, "go to line navigates to requested row")
      print("EDITOR-GOTO-LINE-OK")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("CONTEXT", false) {
      _open_context(9999.0, 9999.0, _editor_context_entry(), "editor")
      assert(prompt.context_is_open(_editor_get("context_state")), "editor context opens")
      assert(to_str(prompt.context_entry(_editor_get("context_state")).get("scope", "")) == "editor", "editor context scope")
      def fit_ctx = _fit_rect(prompt.context_x(_editor_get("context_state")), prompt.context_y(_editor_get("context_state")), _ui_px(CONTEXT_W), _ui_px(CONTEXT_ROW_H) * 4.0, START_W, START_H, 8.0)
      assert(float(fit_ctx.get(0, 0.0)) + _ui_px(CONTEXT_W) <= START_W - 8.0 && float(fit_ctx.get(1, 0.0)) + _ui_px(CONTEXT_ROW_H) * 4.0 <= START_H - 8.0, "context menu fits viewport")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("PALETTE", false) {
      _handle_key({"key": key.KEY_P, "mods": key.MOD_CONTROL | key.MOD_SHIFT})
      assert(pal.is_open(_editor_get("palette_state")), "ctrl-shift-p opens palette")
      _editor_values["palette_state"] = pal.handle_char(_editor_get("palette_state"), {"char": 102, "mods": 0})
      _editor_values["palette_state"] = pal.handle_char(_editor_get("palette_state"), {"char": 105, "mods": 0})
      assert(pal.is_open(_editor_get("palette_state")) && pal.state_matches(_editor_get("palette_state")).len > 0, "palette filters commands")
      def win=_editor_get("win")
      def lay=chrome.shell_layout(START_W,START_H,250.0,_top_h(),_status_h())
      def text=_current_text()
      _editor_values["escape_held"]=true
      window.push_event(win,window.EVENT_KEY_PRESSED,{"key":key.KEY_ESCAPE,"mods":0,"action":1})
      window.push_event(win,window.EVENT_KEY_CHAR,{"char":27,"mods":0})
      window.push_event(win,window.EVENT_KEY_PRESSED,{"key":key.KEY_ESCAPE,"mods":0,"action":ACTION_REPEAT})
      _process_events(lay)
      assert(!pal.is_open(_editor_get("palette_state")) && !bool(_editor_get("st").get("quit_prompt",false)) && !window.should_close(win),"Escape closes palette even after stale latch; repeat and char cannot quit")
      window.push_event(win,window.EVENT_KEY_RELEASED,{"key":key.KEY_ESCAPE,"mods":0,"action":0})
      _process_events(lay)
      assert(!bool(_editor_get("escape_held")),"release clears Escape latch")
      _palette_open()
      window.push_event(win,window.EVENT_KEY_PRESSED,{"key":key.KEY_ESCAPE,"mods":0})
      window.push_event(win,window.EVENT_KEY_RELEASED,{"key":key.KEY_ESCAPE,"mods":0})
      _process_events(lay)
      assert(!pal.is_open(_editor_get("palette_state")) && _current_text()==text && !window.should_close(win),"reopened palette cancels without editing")
      print("EDITOR-PALETTE-ESCAPE-OK")
      window.set_should_close(win,true)
   }
   if probe_flags.get("WHICH_KEY", false) {
      def top_keys = pal.which_key("C-SPC")
      assert(top_keys.len > 0 && cmd.id_for_chord("C-f") == "find", "which-key and ctrl-f command registry")
      assert(cmd.id_for_chord("C-a") == "mark-whole", "ctrl-a command registry")
      assert(_which_key_tag("C-SPC", "SPC") == "ui", "which-key complete command metadata")
      assert(str.str_contains(_which_key_detail("C-SPC", "f"), "continue"), "which-key prefix detail")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("UNIFIED_KEYS", false) {
      assert(cmd.keymap() == "unified" && cmd.id_for_chord("C-c") == "copy" &&
         cmd.id_for_chord("C-x") == "cut" && cmd.id_for_chord("C-y") == "redo", "unified modern keys")
      _editor_get("st")["cursor_line"] = 0
      _editor_get("st")["cursor_col"] = 0
      _handle_key({"key": key.KEY_SPACE, "mods": key.MOD_CONTROL | key.MOD_SHIFT})
      assert(bool(_editor_get("st").get("mark_active", false)) &&
         !chord.pending(_editor_get("chord_state")), "Ctrl+Shift+Space sets region mark, not leader")
      _handle_key({"key": key.KEY_DOWN, "mods": 0})
      assert(_selection_any_valid() && int(_editor_get("st").get("cursor_line", -1)) == 1,
         "movement extends the active mark into a region")
      _handle_key({"key": key.KEY_SPACE, "mods": key.MOD_CONTROL})
      _handle_key({"key": key.KEY_E, "mods": 0})
      _handle_key({"key": key.KEY_X, "mods": 0})
      assert(int(_editor_get("st").get("cursor_line", -1)) == 0 &&
         int(_editor_get("st").get("mark_line", -1)) == 1 &&
         _selection_any_valid(), "leader exchange swaps point and mark")
      _handle_key({"key": key.KEY_SPACE, "mods": key.MOD_CONTROL})
      _handle_key({"key": key.KEY_E, "mods": 0})
      _handle_key({"key": key.KEY_Q, "mods": 0})
      assert(!_selection_any_valid() && !bool(_editor_get("st").get("mark_active", false)),
         "leader cancel clears the transient region")
      _editor_get("st")["cursor_line"] = 0
      _editor_get("st")["cursor_col"] = 0
      _handle_key({"key": key.KEY_F, "mods": key.MOD_ALT})
      assert(int(_editor_get("st").get("cursor_line", -1)) == 0 &&
         int(_editor_get("st").get("cursor_col", -1)) == 5, "Alt+F moves by whole word, not four characters")
      _handle_key({"key": key.KEY_F, "mods": key.MOD_ALT})
      assert(int(_editor_get("st").get("cursor_line", -1)) == 1 &&
         int(_editor_get("st").get("cursor_col", -1)) == 5, "word movement crosses newline")
      _handle_key({"key": key.KEY_B, "mods": key.MOD_ALT})
      assert(int(_editor_get("st").get("cursor_line", -1)) == 1 &&
         int(_editor_get("st").get("cursor_col", -1)) == 0, "Alt+B moves to word start")
      _editor_values["st"] = ed.state([ed.buffer("kill-word.ny", "", "alpha beta")])
      _editor_get("st")["cursor_col"] = 0
      _run_command("kill-next-word")
      assert(_current_text() == " beta", "Alt+D cuts next word using selection/clipboard pipeline")
      _editor_get("st")["cursor_col"] = 5
      _run_command("kill-prev-word")
      assert(_current_text() == " ", "Alt+Backspace cuts previous word")
      assert(cmd.id_for_chord("C-SPC x b") == "switch-buffer" && cmd.id_for_chord("C-SPC h k") == "describe-key",
         "buffer and help commands available without mode")
      print("EDITOR-UNIFIED-KEYS-OK")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("SELECT", false) {
      _editor_get("st")["cursor_line"] = 1
      _editor_get("st")["cursor_col"] = 1
      _handle_key({"key": key.KEY_A, "mods": key.MOD_CONTROL})
      assert(_selection_any_valid() && _selected_text_all() == "one\ntwo\nthree", "ctrl-a selects whole buffer")
      _handle_escape_key({"key": key.KEY_ESCAPE, "mods": 0})
      assert(!_selection_any_valid() && !bool(_editor_get("st").get("quit_prompt", false)), "escape clears select all")
      _editor_get("st")["quit_prompt"] = true
      _editor_values["last_escape_ns"] = 1
      _handle_key({"key": key.KEY_DOWN, "mods": 0})
      assert(!bool(_editor_get("st").get("quit_prompt", false)) && int(_editor_get("last_escape_ns")) == 0, "movement clears quit prompt")
      mut dirty_a = ed.buffer("dirty-a.ny", "", "a")
      mut dirty_b = ed.buffer("dirty-b.ny", "", "b")
      dirty_a["dirty"] = true
      dirty_b["dirty"] = true
      _editor_values["st"] = ed.state([dirty_a, dirty_b])
      _kill_buffer()
      assert(bool(_editor_get("st").get("kill_confirm", false)) && int(_editor_get("st").get("kill_confirm_buf", -1)) == 0, "dirty kill arms active buffer")
      _editor_values["st"] = ed.select_buffer(_editor_get("st"), 1)
      _kill_buffer()
      assert(_editor_get("st").get("buffers", []).len == 2 && bool(_editor_get("st").get("kill_confirm", false)) && int(_editor_get("st").get("kill_confirm_buf", -1)) == 1, "dirty kill confirm does not transfer")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("MULTICURSOR", false) {
      _editor_get("st")["cursor_line"] = 0
      _editor_get("st")["cursor_col"] = 2
      _direct_key_fallback({"key": key.KEY_DOWN, "mods": key.MOD_ALT | key.MOD_SHIFT})
      _direct_key_fallback({"key": key.KEY_DOWN, "mods": key.MOD_ALT | key.MOD_SHIFT})
      assert(_extra_cursor_count() == 2, "alt-shift-down grows cursor stack")
      _handle_escape_key({"key": key.KEY_ESCAPE, "mods": 0})
      assert(_extra_cursor_count() == 0 && !bool(_editor_get("st").get("quit_prompt", false)), "escape clears extra cursors")
      _direct_key_fallback({"key": key.KEY_DOWN, "mods": key.MOD_ALT | key.MOD_SHIFT})
      assert(_extra_cursor_count() == 1, "alt-shift-down adds cursor")
      _move_cursor_ext("right", false, false)
      assert(int(_editor_get("st").get("cursor_col", 0)) == 3 && _cursor_col(_extra_cursors().get(0, [])) == 3, "real cursor moves extra cursors")
      _move_cursor_ext("left", false, false)
      _edit_insert("!")
      assert(_current_text() == "aa!a\nbb!b\nccc", "multi cursor insert")
      _edit_newline()
      assert(_current_text() == "aa!\na\nbb!\nb\nccc", "multi cursor newline")
      _edit_backspace()
      assert(_current_text() == "aa!a\nbb!b\nccc", "multi cursor backspace merge")
      _undo()
      assert(_current_text() == "aa!\na\nbb!\nb\nccc" && _extra_cursor_count() == 1, "multi cursor undo restores state")
      _editor_values["st"] = ed.state([ed.buffer("multi-line-cursor.ny", "", "abc\ndef\nghi\njkl")])
      _editor_values["hist"] = history.new()
      _editor_get("st")["cursor_line"] = 0
      _editor_get("st")["cursor_col"] = 1
      _add_extra_cursor(1)
      _add_extra_cursor(1)
      assert(_extra_cursor_count() == 2, "repeated add-cursor below walks past existing cursors")
      _edit_insert("X\nY")
      assert(_current_text() == "aX\nYbc\ndX\nYef\ngX\nYhi\njkl", "multi cursor multiline insert")
      _handle_escape_key({"key": key.KEY_ESCAPE, "mods": 0})
      assert(_extra_cursor_count() == 0, "escape returns to one cursor after multiline edit")
      _editor_values["st"] = ed.state([ed.buffer("multi-select.ny", "", "abc\ndef\nghi")])
      _editor_values["hist"] = history.new()
      _editor_get("st")["cursor_line"] = 0
      _editor_get("st")["cursor_col"] = 1
      _add_extra_cursor(1)
      _move_cursor_ext("right", false, true)
      assert(_selection_ranges_active().len == 2 && _selected_text_all() == "b\ne", "shift-selection extends from all cursors")
      _edit_insert("Z")
      assert(_current_text() == "aZc\ndZf\nghi" && _extra_cursor_count() == 1, "typing replaces all cursor selections")
      _editor_values["st"] = ed.state([ed.buffer("multi-select-line.ny", "", "abc\ndef\nghi")])
      _editor_values["hist"] = history.new()
      _editor_get("st")["cursor_line"] = 0
      _editor_get("st")["cursor_col"] = 0
      _add_extra_cursor(1)
      _select_line()
      assert(_selection_ranges_active().len == 2 && _selected_text_all() == "abc\ndef", "select-line selects all cursor lines")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("TERMINAL_DUMP", false) {
      _editor_get("term_state")["open"] = true
      _editor_get("term_state")["focus"] = true
      _editor_get("term_state")["mode"] = "terminal"
      _editor_get("term_state")["tabs"] = [{"mode": "terminal", "vt": _editor_get("term_state").get("vt")}]
      _editor_get("term_state")["active"] = 0
      _editor_values["term_state"] = termpane.write_text(_editor_get("term_state"), "terminal visual probe\n")
      _editor_values["term_state"] = termpane.write_text(_editor_get("term_state"), "fg should be light, bg should be dark\n")
      _editor_values["term_state"] = termpane.write_text(_editor_get("term_state"), "0123456789 abcdefghijklmnopqrstuvwxyz\n")
      assert(termpane.visible_cell_count(_editor_get("term_state")) > 0, "terminal visual text written")
      _set_focus("terminal")
   } elif probe_flags.get("TERMINAL", false) {
      if common.env_truthy("NY_UI_HEADLESS") {
         _editor_get("term_state")["open"] = true
         _editor_get("term_state")["focus"] = true
         _editor_get("term_state")["mode"] = "terminal"
         _editor_get("term_state")["tabs"] = [{"mode": "terminal", "vt": _editor_get("term_state").get("vt")}]
         _editor_get("term_state")["active"] = 0
         _editor_values["term_state"] = termpane.write_text(_editor_get("term_state"), "EDITOR TERMINAL OK\n")
      } else {
         _editor_values["term_state"] = termpane.open_shell(_editor_get("term_state"))
         _editor_values["term_state"] = termpane.write_text(_editor_get("term_state"), "EDITOR TERMINAL OK\n")
         _editor_values["term_state"] = termpane.send_text(_editor_get("term_state"), "printf 'cwd: '; pwd\n")
      }
      _set_focus("terminal")
   }
   if probe_flags.get("SYNTAX", false) {
      def probe = "fn main() int { return 1 + value_name }"
      def runs = _syntax_runs("probe.ny", probe, 0)
      assert(_syntax_runs_text(runs) == probe, "syntax highlight preserves full line")
      assert(float(runs.get(0, []).get(2, -1.0)) == 0.0, "first syntax run starts at column zero")
      def old_buffers = _editor_get("st").get("buffers", [])
      def old_active = int(_editor_get("st").get("active", 0))
      _editor_get("st")["buffers"] = [ed.buffer("readme.md", "", "```ny\nfn main() int { return 1 }\n```\n- [ ] test\n**bold** and more\n~~~~ny\n~~~\nfn intact()\n~~~~")]
      _editor_get("st")["active"] = 0
      def md_runs = _syntax_runs("readme.md", "fn main() int { return 1 }", 1)
      assert(_syntax_runs_text(md_runs) == "fn main() int { return 1 }", "markdown ny fence preserves line")
      assert(md_runs.len > 0 && int(md_runs.get(0, []).get(1, syntax.TOK_TEXT)) == int(syntax.TOK_KEYWORD), "markdown ny fence uses nytrix syntax")
      def preview=_preview_rows(ed.current_lines(_editor_get("st")),0,0.0,0.0,500.0,300.0)
      assert(preview[1]["runs"][0]=="fn" && preview[1]["runs"][3]==_pack(C_KEYWORD),"preview shares ny colors")
      assert(preview[1]["offsets"][0]==0 && preview[1]["offsets"][1]==2,"preview source columns")
      assert(_markdown_fenced_lang_at(7)=="nytrix","shorter fence stays inside code")
      _preview_jump({"md_x":0.0},18.0,float(preview[4]["y"])+1.0)
      assert(_editor_get("st")["cursor_col"]==2 && _editor_get("st")["cursor_line"]==4,"click maps past bold markup")
      def hit_lay={"md_x":0.0,"md_y":0.0,"md_h":300.0}
      _preview_jump(hit_lay,18.0,float(preview[4]["y"])+1.0,true)
      _preview_drag(hit_lay,450.0,float(preview[4]["y"])+1.0)
      assert(_preview_selection_text()=="bold and more","drag copies visible runs without markup")
      _preview_drag(hit_lay,18.0,float(preview[3]["y"])+2.0)
      assert(_preview_selection_text()=="test\n","backward drag uses original anchor")
      _handle_mouse_release(hit_lay,{"x":450.0,"y":float(preview[4]["y"])+1.0})
      assert(!_editor_get("st").get("drag_select",false) && _preview_selection_text()=="bold and more","release commits last position")
      _preview_jump(hit_lay,18.0,float(preview[4]["y"])+1.0,true)
      _preview_jump(hit_lay,18.0,float(preview[4]["y"])+1.0,true)
      assert(ed.selection_text(_editor_get("st"))=="bold","double click selects word without markers")
      _preview_jump(hit_lay,450.0,float(preview[4]["y"])+1.0,true,true)
      assert(_preview_selection_text()=="bold and more","Shift extends preview selection")
      _preview_jump({"md_x":0.0},22.0,float(preview[3]["y"])+1.0)
      assert(ed.current_lines(_editor_get("st"))[3]=="- [x] test","click toggles task")
      _undo()
      assert(ed.current_lines(_editor_get("st"))[3]=="- [ ] test","undo restores task")
      ;; The page sits in a subfolder and names its picture from the top folder.
      def picture_root=ospath.join(ospath.temp_dir(),"ny_preview_picture_"+to_str(ticks()))
      def picture=ospath.join(ospath.join(picture_root,"art"),"mark.svg")
      for part in ["","art","docs","docs/notes"] { _=osfs.make_dir(part=="" ? picture_root : ospath.join(picture_root,part)) }
      _=file_write(picture,"<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 8 8\" width=\"8\" height=\"8\"><rect width=\"8\" height=\"8\" fill=\"#6366F1\"/></svg>")
      _editor_get("st")["buffers"]=[ed.buffer("page.md",ospath.join(picture_root,"docs/notes/page.md"),"![Mark](art/mark.svg)")]
      _buffer_changed(false)
      assert(_markdown_image_path("art/mark.svg")==ospath.normalize(picture) && _markdown_image_path("/art/mark.svg")==ospath.normalize(picture),"parent folder supplies the picture")
      assert(_markdown_image_path("art/none.svg")=="" && _markdown_image_path("../mark.svg")=="","missing picture keeps its caption")
      _=file_remove(picture)
      for part in ["docs/notes","docs","art",""] { _=osfs.remove_dir(part=="" ? picture_root : ospath.join(picture_root,part)) }
      _editor_get("st")["buffers"]=[ed.buffer("narrow.md","","**Café** long words wrap onto another line with more and more rows for scrolling")]
      _buffer_changed(false)
      def narrow=_preview_rows(ed.current_lines(_editor_get("st")),0,0.0,0.0,105.0,150.0)
      assert(narrow.len>=3,"narrow preview wraps")
      _preview_scroll(1)
      def shifted=_preview_rows(ed.current_lines(_editor_get("st")),0,0.0,0.0,105.0,150.0,float(_editor_values["md_offset"]))
      assert(shifted[0]["offsets"][0]==narrow[1]["offsets"][0],"scroll by a visual row within a single paragraph")
      _preview_scroll(-1)
      assert(float(_editor_values["md_offset"])==0.0,"scroll back to start")
      _editor_get("st")["buffers"]=[ed.buffer("table.md","","| Café | **été** |\n| --- | --- |\n| [one](page) | two |")]
      _buffer_changed(false)
      def table=_preview_rows(ed.current_lines(_editor_get("st")),0,0.0,0.0,500.0,300.0)
      assert(table[0]["header"] && table[0]["runs"][4]=="été" && table[0]["offsets"][1]==11,"table maps Unicode headings to source")
      _preview_jump(hit_lay,float(table[0]["runs"][5]),float(table[0]["y"])+1.0,true)
      _preview_drag(hit_lay,480.0,float(table[0]["y"])+1.0)
      assert(_preview_selection_text()=="été","table selection omits pipes and markup")
      _edit_insert("茶")
      assert(ed.current_lines(_editor_get("st"))[0]=="| Café | **茶** |" && _editor_get("st")["cursor_col"]==12,"replace selection with one Unicode character")
      _undo()
      assert(ed.current_lines(_editor_get("st"))[0]=="| Café | **été** |","undo rendered edit")
      _editor_get("st")["buffers"] = [ed.buffer("one.md", "", "# One"), ed.buffer("two.markdown", "", "<!-- site metadata\n# Hidden\n-->\n# Two")]
      _editor_get("st")["active"] = 0
      _buffer_changed(false)
      assert(_view_mode()=="preview","Markdown defaults to full live preview")
      _toolbar_action("source")
      assert(_view_mode()=="source" && !_preview_layout(chrome.shell_layout(1000.0,720.0,250.0,26.0,26.0)).contains("md_x"),"source toolbar hides preview")
      _editor_values["st"]=ed.select_buffer(_editor_get("st"),1)
      _buffer_changed(false)
      assert(_view_mode()=="preview","second Markdown buffer retains independent default")
      _toolbar_action("split")
      assert(_view_mode()=="split","split remains available")
      _toolbar_action("preview")
      def full=_preview_layout(chrome.shell_layout(1000.0,720.0,250.0,26.0,26.0))
      assert(full.get("preview_only",false) && float(full["edit_w"])==0.0,"full preview uses the editor body")
      def visible=_preview_rows(ed.current_lines(_editor_get("st")),0,0.0,0.0,500.0,300.0)
      assert(visible.len==1 && int(visible[0]["line"])==3,"site comment hidden while source indices remain intact")
      _editor_values["st"]=ed.select_buffer(_editor_get("st"),0)
      _buffer_changed(false)
      assert(_view_mode()=="source","return to first buffer preserves its view")
      _editor_get("st")["buffers"] = [ed.buffer("semantic.ny", "/tmp/semantic.ny", "thing")]
      _editor_get("st")["active"] = 0
      _editor_get("lsp_state")["encoding"] = "utf-8"
      def semantic_tokens_item = {"line": 0, "col": 0, "length": 5}
      semantic_tokens_item["type"] = "function"
      def semantic_tokens_event = {"kind": "semantic_tokens", "path": "/tmp/semantic.ny"}
      semantic_tokens_event["items"] = [semantic_tokens_item]
      _lsp_event(semantic_tokens_event)
      def semantic_runs = _syntax_runs("semantic.ny", "thing", 0)
      assert(semantic_runs.len == 1 && int(semantic_runs.get(0).get(1)) == int(syntax.TOK_FUNCTION), "semantic response changes visible syntax run")
      def inlay_hints_item = {"line": 0, "col": 2}
      inlay_hints_item["label"] = ": int"
      inlay_hints_item["padding_left"] = true
      inlay_hints_item["padding_right"] = true
      def inlay_hints_event = {"kind": "inlay_hints", "path": "/tmp/semantic.ny"}
      inlay_hints_event["items"] = [inlay_hints_item]
      _lsp_event(inlay_hints_event)
      def f64 before_hint = _measure_prefix("thing", 2)
      def f64 after_hint = _visual_prefix("thing", 0, 2)
      assert(after_hint > before_hint && _visual_col_at("thing", 0, (before_hint + after_hint) * 0.5) == 2, "inlay reserves space and maps pointer to source column")
      assert(_visual_col_at("thing", 0, _visual_prefix("thing", 0, 4)) == 4, "pointer after hint maps to source column")
      def virtual_runs = _append_highlight_runs([], "semantic.ny", "thing", 0, 0.0, 0.0)
      assert(virtual_runs.len >= 12 && to_str(virtual_runs.get(0)) == "th" && to_str(virtual_runs.get(4)) == " : int " && int(virtual_runs.get(7)) == 10006, "inlay renders between source characters")
      _editor_get("lsp_state")["encoding"] = "utf-16"
      def emoji_hint = {"col": 3}
      emoji_hint["label"] = ": T"
      def end_hint = {"col": 4}
      end_hint["label"] = "!"
      _editor_values["inlay_lines"] = {"0": [emoji_hint, end_hint]}
      def f64 unicode_before = _measure_prefix("a😀b", 2)
      def f64 unicode_after = _visual_prefix("a😀b", 0, 2)
      assert(unicode_after > unicode_before && _visual_col_at("a😀b", 0, (unicode_before + unicode_after) * 0.5) == 2, "UTF-16 hint position maps after emoji")
      def f64 end_before = _visual_prefix("a😀b", 0, 2) + _measure_prefix("a😀b", 3) - _measure_prefix("a😀b", 2)
      assert(_visual_prefix("a😀b", 0, 3) > end_before && _visual_col_at("a😀b", 0, end_before + 1.0) == 3, "end-of-line hint maps to final source column")
      _touch_content()
      assert(to_str(_editor_values.get("semantic_path", "")) == "", "editing clears stale semantic tokens")
      assert(_inlays_for_line(0).len == 0, "editing clears stale inlays")
      _editor_values["inlay_path"] = "/tmp/semantic.ny"
      def edit = {"line": 0, "col": 0, "end_line": 0, "end_col": 5}
      edit["text"] = "value"
      def editable_hint = {"line": 0, "col": 2}
      editable_hint["label"] = ": int"
      editable_hint["padding_left"] = true
      editable_hint["padding_right"] = true
      editable_hint["parts"] = [{"value": ": ", "tooltip": "inferred type"}, {"value": "int"}]
      editable_hint["text_edits"] = [edit]
      _editor_values["inlay_lines"] = {"0": [editable_hint]}
      _editor_values["inlay_hit_rects"] = []
      _append_highlight_runs([], "semantic.ny", "thing", 0, 0.0, 0.0, false)
      def inlay_rects = _editor_get("inlay_hit_rects")
      def inlay_rect = inlay_rects.get(0, [])
      def inlay_hit = _inlay_hit_at(float(inlay_rect.get(0, 0.0)) + 1.0, float(inlay_rect.get(1, 0.0)) + 1.0)
      assert(inlay_rects.len == 2 && to_str(inlay_hit.get(5, dict(0)).get("tooltip", "")) == "inferred type", "inlay label parts have tooltip hit regions")
      assert(_activate_inlay_hit(inlay_hit) && _current_text() == "value", "clicking an inlay applies its server text edit")
      _editor_get("st")["buffers"] = old_buffers
      _editor_get("st")["active"] = old_active
      mut big = []
      mut bi = 0
      while bi < BIG_FILE_LINES + 12 {
         big = big.append("fn big_" + to_str(bi) + "() int { return " + to_str(bi) + " }")
         bi += 1
      }
      _prepare_visible_runs(big, "huge.ny", BIG_FILE_LINES + 4, 4, 10.0, 10.0, 0.0, 180, false, true)
      assert(_editor_get("visible_text_runs_cache").len > 3 && int(_editor_get("visible_text_runs_cache").get(3, -1)) == int(syntax.TOK_KEYWORD), "big file visible syntax stays highlighted")
      assert(to_str(colorpicker.scan_hex_literal("bg: #b6a0ff;", 6).get("hex", "")) == "#b6a0ff", "hex color literal scanner")
      assert(to_str(colorpicker.scan_hex_literal("fg: #acf;", 6).get("hex", "")) == "#aaccff", "short hex color literal scanner")
      print("EDITOR-SYNTAX-PROBE-OK")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("MODELINE", false) {
      def safe = _modeline_safe("ok \tbox " + chr(0x03BB) + chr(0x2192) + chr(0x2713))
      assert(_modeline_utf8_clean(safe) && str.utf8_valid(safe), "modeline preserves valid utf8 and strips controls")
      assert(str.utf8_valid(_preview_modeline(safe, 36.0)), "modeline clips on utf8 boundaries")
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("TEXTGRID", false) {
      def row0 = _editor_row_y(32.0, 0)
      def row1 = _editor_row_y(32.0, 1)
      def baseline = _editor_row_baseline_y(row0)
      def body_y = _row_text_y_from_baseline(int(_editor_get("font_body")), baseline, _line_h())
      def num_y = _row_text_y_from_baseline(int(_editor_get("font_small")), baseline, _line_h())
      assert(row1 - row0 == float(_line_h()), "textgrid row origin stable")
      assert(_snap_px(row0) == row0 && _snap_px(body_y) == body_y && _snap_px(num_y) == num_y, "textgrid rows snap to pixels")
      assert(_snap_px(body_y + _font_ascent_px(int(_editor_get("font_body")), _line_h())) == baseline, "textgrid code baseline")
      assert(_snap_px(num_y + _font_ascent_px(int(_editor_get("font_small")), _line_h())) == baseline, "textgrid line-number baseline")
      assert(float(_editor_get("FONT_BODY_ADV")) >= 2.0 && float(_editor_get("FONT_BODY_ADV")) <= float(int(_editor_get("font_body_size"))) * 2.0, "textgrid body mono cell")
      def cell = float(_editor_get("FONT_BODY_ADV"))
      assert(_prefix_x("1234", 4) == int(cell * 4.0 + 0.5), "textgrid mono cell width")
      assert(_prefix_x("x\t", 2) == _prefix_x("1234", 4), "textgrid tab stop cell width")
      assert(_prefix_x("a界b", 3) == _prefix_x("1234", 4), "textgrid wide cell")
      _editor_values["FONT_BODY_ADV"] = 9.59375
      assert(_prefix_x("01234567890123456789", 20) == 192, "fractional advance across token boundaries")
      _editor_values["FONT_BODY_ADV"] = cell
      window.set_should_close(_editor_get("win"), true)
   }
   if probe_flags.get("IMAGE", false) {
      def ib = ed.current_buffer(_editor_get("st"))
      assert(to_str(ib.get("kind", "")) == "image", "image probe opens a preview buffer")
      assert(_is_svg_path(_buffer_source_path(ib)), "image probe uses svg source path")
   }
   if probe_flags.get("TERMINAL", false) && common.env_truthy("NY_UI_HEADLESS") {
      assert(termpane.is_open(_editor_get("term_state")), "terminal pane open")
   }
}

fn _start_render_worker() {
   if live.enabled() { live.set_render_wait(fn() { _editor_render_wait() }) }
   ;; Upload the two immutable splash layers while the application thread
   ;; still owns GL. Resume/restart paths reuse the existing texture IDs.
   if _boot_enabled() && !bool(_editor_values.get("boot_done",false)) && !boot_view.prepared() {
      _=boot_view.prepare()
   }
   _render_started = false
   _render_start_ok = false
   _render_stopping = false
   _render_busy = false
   _render_packet_ready = false
   _render_last_result = 0
   if gfx.get_active_backend_name() != "mock" {
      ;; Publish the atlas while the application thread still owns the GL
      ;; context. Recorded frames only carry the resulting texture and UVs.
      icons.warm_sprites(["nytrix","nyc","close","tree","shot_prev","shot_next","folder","file","file_code","text_file",
            "file_3d","dict","str","image","sound","play","package","compiler","asset_material",
            "terminal","history","git_branch","info","callable","collections","mod","tag","atom",
            "add","search","network","code_edit","split_view","preview","view_files","alert","lock","check","save","copy","cut","paste",
            "trash","back","forward","refresh","list","format","script","debug","box","globe","chevron","collapse","link","route","repl"],16)
      icons.warm_sprites(["image"],44)
      _render_mutex = mutex_new()
      if _render_mutex {
         def context_released = gfx.get_active_backend_name() != "opengl" || !!window.make_current(0)
         if context_released { _render_thread_handle = thread_spawn(_editor_render_worker, _editor_get("win")) }
         if _render_thread_handle {
            while true {
               mutex_lock(_render_mutex)
               def started = _render_started
               def start_ok = _render_start_ok
               mutex_unlock(_render_mutex)
               if started {
                  if !start_ok {
                     thread_join(_render_thread_handle)
                     _render_thread_handle = 0
                     if gfx.get_active_backend_name() == "opengl" { window.make_current(_editor_get("win")) }
                  }
                  break
               }
               msleep(1)
            }
         } else {
            if gfx.get_active_backend_name() == "opengl" { window.make_current(_editor_get("win")) }
         }
         if !_render_thread_handle {
            mutex_free(_render_mutex)
            _render_mutex = 0
         }
      }
   }
   if common.env_truthy("NY_EDITOR_RENDER_THREAD_REQUIRED") {
      assert(_render_thread_handle, "editor render worker starts and owns the renderer (backend=" + gfx.get_active_backend_name() + ", mutex=" + to_str(_render_mutex) + ", started=" + to_str(_render_started) + ", start_ok=" + to_str(_render_start_ok) + ")")
   }
   ui_batch.set_packet_recording(true)
}

fn _frame_loop() {
   def bool ui_replay = common.env_truthy("NYTRIX_UI_REPLAY")
   def int ui_replay_limit = ui_replay ? common.env_int_clamped("NYTRIX_FIXTURE_FRAMES", 3, 1, 100000) : 0
   def bool frame_hash_every = FRAME_HASH && common.env_truthy("NY_EDITOR_FRAME_HASH_EVERY")
   def bool auto_dump_on = ui_dump.auto_dump_enabled()
   def bool _pf_BENCH = bool(probe_flags.get("BENCH",false))
   def bool _pf_CHORD = bool(probe_flags.get("CHORD",false))
   def bool _pf_CONTEXT = bool(probe_flags.get("CONTEXT",false))
   def bool _pf_DAP = bool(probe_flags.get("DAP",false))
   def bool _pf_ESCAPE = bool(probe_flags.get("ESCAPE",false))
   def bool _pf_GIT = bool(probe_flags.get("GIT",false))
   def bool _pf_GIT_INLINE = bool(probe_flags.get("GIT_INLINE",false))
   def bool _pf_IMAGE = bool(probe_flags.get("IMAGE",false))
   def bool _pf_INLAY_LIVE = bool(probe_flags.get("INLAY_LIVE",false))
   def bool _pf_INPUT = bool(probe_flags.get("INPUT",false))
   def bool _pf_LSP = bool(probe_flags.get("LSP",false))
   def bool _pf_NAV = bool(probe_flags.get("NAV",false))
   def bool _pf_PERF = bool(probe_flags.get("PERF",false))
   def bool _pf_POPUPS = bool(probe_flags.get("POPUPS",false))
   def bool _pf_SCROLLBAR = bool(probe_flags.get("SCROLLBAR",false))
   def bool _pf_TAB = bool(probe_flags.get("TAB",false))
   def bool _pf_TERMINAL = bool(probe_flags.get("TERMINAL",false))
   def bool _pf_TERMINAL_DUMP = bool(probe_flags.get("TERMINAL_DUMP",false))
   def bool _pf_UNDO = bool(probe_flags.get("UNDO",false))
   while true {
      def int alloc_frame_start = ALLOC_GATE ? int(__runtime_alloc_count()) : 0
      if _editor_should_close() { break }
      _inspector_poll()
      if live.frame(hot.step()) { _status("Live · " + live.last()) }
      mut perf_visible = bool(_editor_get("perf_visible"))
      def bool profile_timing = FRAME_TRACE || PERF_ADVISOR || PERF_LOG || perf_visible || ALLOC_GATE
      def t_frame0 = profile_timing ? ticks() : 0
      def dt = gfx.get_delta_time()
      if !_panel_motion_ready { _=_panel_motion_tick(ticks()) }
      def win = _editor_get("win")
      def int fc = int(_editor_get("frame_count"))
      _editor_values["chord_state"] = chord.tick(_editor_get("chord_state"), dt)
      _editor_values["ui_state"] = interact.tick(_editor_get("ui_state"), dt)
      def term_st = _editor_get("term_state")
      if _terminal_open() { _editor_values["term_state"] = termpane.update(term_st) }
      _lsp_pump()
      _dap_pump()
      mut fps_st = ui_runtime.fps_tick(_editor_get("fps_state"), dt)
      _editor_values["fps_state"] = fps_st
      def fps = ui_runtime.fps_current(fps_st, dt)
      mut st = _editor_get("st")
      if int(st.get("fps", -1)) != fps { st["fps"] = fps }
      st["frame_ms"] = dt * 1000.0
      def f64 status_timer = float(st.get("status_timer", 0.0))
      if status_timer > 0.0 { st["status_timer"] = max(0.0, status_timer - dt) }
      def fb = gfx.framebuffer_size_f64(START_W, START_H)
      def f64 sw = float(max(1.0, float(fb.get(0, START_W))))
      def f64 sh = float(max(1.0, float(fb.get(1, START_H))))
      if bool(_editor_values.get("boot_done",false)) && _editor_values.get("boot_next","")=="scene" {
         _editor_values["boot_next"]=""
         _editor_values["workspace_pending"]="scene"
      }
      if _workspace_pending() { _ = _workspace_transition() }
      if _editor_get("workspace") != "code" {
         if _panels_moving() || _terminal_closing { _=_panel_motion_tick(ticks()) }
         _workspace_frame(sw,sh,fps,dt,ui_replay,ui_replay_limit,auto_dump_on)
         continue
      }
      _=_sync_code_scale(sh)
      if !bool(_editor_get("audio_visible")) {
         if _sidebar_visible() { _=_sidebar_ensure() }
         _sidebar_renderer()
         _sidebar_collect()
      }
      if _workspace_pending() && _workspace_transition() { continue }
      st = _editor_get("st")
      mut lay=_editor_shell_layout(sw,sh,st)
      lay = _preview_layout(_layout_with_terminal(lay, sh))
      lay["scroll_x"]=_editor_values.get("scroll_x",0.0)
      if ui_replay && !ALLOC_GATE {
         def replay_lines = ed.current_lines(_editor_get("st"))
         def replay_project_rows = project.tree(_editor_get("project_state"))
         print("NYTRIX_UI_APP_STATE demo=editor frame=" + to_str(int(_editor_get("frame_count")) + 1) +
            " workspace=code sidebar=" + (_sidebar_visible() ? "files" : _rail_tab()) +
            " files_detail=" + to_str(_sidebar_detail()) +
            " backend=" + gfx.get_active_backend_name() + " renderer_owner=" + (_render_thread_handle ? "worker" : "main") +
            " fps=" + to_str(fps) + " frame_ms=" + to_str(float(_editor_get("st").get("frame_ms", 0.0))) +
            " focus=" + to_str(_editor_get("st").get("focus", "")) +
            " active=" + to_str(int(_editor_get("st").get("active", 0))) +
            " buffers=" + to_str(_editor_get("st").get("buffers", []).len) +
            " lines=" + to_str(replay_lines.len) +
            " cursor=" + to_str(int(_editor_get("st").get("cursor_line", 0))) + ":" +
            to_str(int(_editor_get("st").get("cursor_col", 0))) +
            " scroll=" + to_str(int(_editor_get("st").get("scroll", 0))) +
            " project_rows=" + to_str(replay_project_rows.len) +
            " hierarchy=" + to_str(bool(_editor_get("st").get("show_hierarchy", true))) +
            " project=" + to_str(bool(_editor_get("st").get("show_project", true))) +
            " outline=" + to_str(bool(_editor_get("st").get("show_outline", true))) +
            " terminal=" + to_str(_terminal_open()))
      }
      def t_update = profile_timing ? ticks() : 0
      if _pf_TERMINAL_DUMP && int(_editor_get("frame_count")) == 0 {
         assert(termpane.visible_cell_count(_editor_get("term_state")) > 0, "terminal visual text survived layout")
         print("[terminal:dump]\n" + termpane.debug_text(_editor_get("term_state"), 3, 100))
      }
      if _pf_INPUT && !_pf_TERMINAL && int(_editor_get("frame_count")) == 0 {
         window.push_event(_editor_get("win"), window.EVENT_KEY_PRESSED, {"key": key.KEY_RIGHT, "mods": 0})
         window.push_event(_editor_get("win"), window.EVENT_KEY_PRESSED, {"key": key.KEY_DOWN, "mods": 0})
         window.push_event(_editor_get("win"), window.EVENT_MOUSE_SCROLL, {"dy": -2.0, "x": float(lay.get("edit_x", 0.0)) + 40.0, "y": float(lay.get("edit_y", 0.0)) + 40.0})
      }
      if _pf_PERF && int(_editor_get("frame_count")) == 1 {
         def hot = _editor_get("perf_hotspot")
         assert(is_list(hot) && hot.len >= 4, "FPS status hotspot exists")
         window.push_event(_editor_get("win"), window.EVENT_MOUSE_BUTTON_PRESSED,
            {"button": 0, "x": float(hot.get(0)) + 5.0, "y": float(hot.get(1)) + 5.0})
      }
      if _pf_CONTEXT && int(_editor_get("frame_count")) == 0 {
         def f64 click_x = float(lay.get("edit_x", 0.0)) + float(max(8.0, float(lay.get("edit_w", 0.0)) * 0.5))
         def f64 click_y = float(lay.get("edit_y", 0.0)) + float(max(8.0, min(42.0, float(lay.get("edit_h", 0.0)) * 0.5)))
         window.push_event(_editor_get("win"), window.EVENT_MOUSE_BUTTON_PRESSED, {"button": 1, "x": click_x, "y": click_y})
      }
      if _pf_NAV && int(_editor_get("frame_count")) == 0 && int(_editor_get("nav_probe_phase")) == 0 {
         window.push_event(_editor_get("win"), window.EVENT_MOUSE_BUTTON_PRESSED, {"button": MOUSE_BACK, "x": float(lay.get("edit_x", 0.0)) + 30.0, "y": float(lay.get("edit_y", 0.0)) + 30.0})
      }
      if _pf_TAB && int(_editor_get("frame_count")) == 0 {
         ;; Simulate a full row, move to its first hidden tab, then navigate back.
         for terminal in [false, true] {
            def minimum = terminal ? _ui_px(TERM_TAB_MIN_W) : _ui_px(TOP_TAB_MIN_W)
            def width = minimum * 3.0 + _ui_px(48.0)
            def next = _tab_row_hit(width - _ui_px(12.0), width, 16, 0, terminal)
            assert(to_str(next.get("action", "")) == "select" && int(next["idx"]) == 3, "overflow next")
            def close = _tab_row_hit(width - _ui_px(50.0), width, 16, 3, terminal)
            assert(to_str(close.get("action", "")) == "close" && int(close["idx"]) == 3, "close the visible active tab")
            def prev = _tab_row_hit(width - _ui_px(36.0), width, 16, 3, terminal)
            assert(to_str(prev.get("action", "")) == "select" && int(prev["idx"]) == 0, "overflow previous")
            def last = _tab_row_hit(width - _ui_px(12.0), width, 16, 15, terminal)
            assert(to_str(last.get("action", "")) == "", "no next after final tab")
            assert(to_str(_tab_row_hit(1.0, width, 16, 0, terminal).get("action", "")) == "select", "first tab after reset")
         }
         def tab_w_probe = tab_geom.tab_width(sw - _ui_px(12.0), 2, 2, _ui_px(TOP_TAB_MAX_W))
         window.push_event(_editor_get("win"), window.EVENT_MOUSE_BUTTON_PRESSED, {"button": 0, "x": _ui_px(6.0) + tab_w_probe + _ui_px(18.0), "y": _ui_px(10.0)})
      }
      if _pf_TAB && int(_editor_get("frame_count")) == 1 {
         window.push_event(_editor_get("win"), window.EVENT_KEY_PRESSED, {"key": key.KEY_PAGE_UP, "mods": key.MOD_CONTROL})
      }
      if _pf_TAB && int(_editor_get("frame_count")) == 2 {
         _set_focus("project", false)
         window.push_event(_editor_get("win"), window.EVENT_KEY_PRESSED, {"key": key.KEY_PAGE_DOWN, "mods": key.MOD_CONTROL})
      }
      if _pf_TAB && int(_editor_get("frame_count")) == 3 {
         def term = _editor_get("term_state")
         term["tabs"] = [{"mode": "first", "vt": 0}, {"mode": "second", "vt": 0}]
         _editor_values["term_state"] = termpane.select_tab(term, 0)
         _set_focus("terminal", false)
         window.push_event(_editor_get("win"), window.EVENT_KEY_PRESSED, {"key": key.KEY_PAGE_UP, "mods": key.MOD_CONTROL})
      }
      if _pf_GIT && fc == 0 {
         def rail_w = bool(st.get("show_hierarchy", true)) ? float(st.get("rail_w", 250.0)) : 0.0
         def tab_w_git = rail_w / 3.0
         def rail_x_probe = float(lay.get("rail_x", 0.0))
         def rail_y_probe = float(lay.get("rail_y", 0.0))
         window.push_event(_editor_get("win"), window.EVENT_MOUSE_BUTTON_PRESSED, {"button": 0, "x": rail_x_probe + tab_w_git * 2.0 + 12.0, "y": rail_y_probe + 10.0})
      }
      if _pf_UNDO && int(_editor_get("frame_count")) == 0 {
         window.push_event(_editor_get("win"), window.EVENT_KEY_CHAR, {"char": 98, "mods": 0})
         window.push_event(_editor_get("win"), window.EVENT_KEY_PRESSED, {"key": key.KEY_Z, "mods": key.MOD_CONTROL})
      }
      if _pf_ESCAPE && int(_editor_get("frame_count")) == 0 {
         window.push_event(_editor_get("win"), window.EVENT_KEY_PRESSED, {"key": key.KEY_ESCAPE, "mods": 0})
         window.push_event(_editor_get("win"), window.EVENT_KEY_CHAR, {"char": 27, "mods": 0})
      }
      if _pf_ESCAPE && int(_editor_get("frame_count")) == 1 {
         window.push_event(_editor_get("win"), window.EVENT_KEY_RELEASED, {"key": key.KEY_ESCAPE, "mods": 0})
         window.push_event(_editor_get("win"), window.EVENT_KEY_PRESSED, {"key": key.KEY_ESCAPE, "mods": 0})
         window.push_event(_editor_get("win"), window.EVENT_KEY_CHAR, {"char": 27, "mods": 0})
      }
      if _pf_CHORD && int(_editor_get("frame_count")) == 0 {
         window.push_event(_editor_get("win"), window.EVENT_KEY_PRESSED, {"key": key.KEY_SPACE, "mods": key.MOD_CONTROL})
         window.push_event(_editor_get("win"), window.EVENT_KEY_CHAR, {"char": 32, "mods": key.MOD_CONTROL})
         window.push_event(_editor_get("win"), window.EVENT_KEY_PRESSED, {"key": key.KEY_R, "mods": 0})
         window.push_event(_editor_get("win"), window.EVENT_KEY_CHAR, {"char": 114, "mods": 0})
         window.push_event(_editor_get("win"), window.EVENT_KEY_PRESSED, {"key": key.KEY_R, "mods": 0})
         window.push_event(_editor_get("win"), window.EVENT_KEY_CHAR, {"char": 114, "mods": 0})
         ;; Ctrl+C is copy, not a second run prefix. It must not swallow the
         ;; following characters or perform the run action again.
         window.push_event(_editor_get("win"), window.EVENT_KEY_PRESSED, {"key": key.KEY_C, "mods": key.MOD_CONTROL})
      }
      if _pf_SCROLLBAR && int(_editor_get("frame_count")) == 0 {
         def sx = float(lay.get("edit_x", 0.0)) + float(lay.get("edit_w", 0.0)) - 8.0
         def sy1 = float(lay.get("edit_y", 0.0)) + float(lay.get("edit_h", 0.0)) - 18.0
         window.push_event(_editor_get("win"), window.EVENT_MOUSE_BUTTON_PRESSED, {"button": 0, "x": sx, "y": sy1})
         window.push_event(_editor_get("win"), window.EVENT_MOUSE_POS_CHANGED, {"x": sx, "y": sy1})
         window.push_event(_editor_get("win"), window.EVENT_MOUSE_BUTTON_RELEASED, {"button": 0, "x": sx, "y": sy1})
      }
      if _pf_TERMINAL && int(_editor_get("frame_count")) == 0 {
         def ts = _editor_get("term_state")
         def px = float(ts.get("x", 0.0)) + 20.0
         def py = float(ts.get("y", 0.0)) + 20.0
         window.push_event(_editor_get("win"), window.EVENT_MOUSE_BUTTON_PRESSED, {"button": 0, "x": px, "y": py})
         window.push_event(_editor_get("win"), window.EVENT_MOUSE_POS_CHANGED, {"x": float(ts.get("x", 0.0)) + float(ts.get("w", 0.0)) + 80.0, "y": py + float(ts.get("h", 0.0)) + 80.0})
      }
      if _pf_TERMINAL && int(_editor_get("frame_count")) == 1 {
         assert(termpane.pointer_dragging(_editor_get("term_state")), "terminal pointer drag survives motion outside pane")
         def ts = _editor_get("term_state")
         window.push_event(_editor_get("win"), window.EVENT_MOUSE_BUTTON_RELEASED, {
               "button": 0,
               "x": float(ts.get("x", 0.0)) + float(ts.get("w", 0.0)) + 80.0,
               "y": float(ts.get("y", 0.0)) + float(ts.get("h", 0.0)) + 80.0
            })
      }
      def f64 before_input_scale=_code_scale
      _process_events(lay)
      if _workspace_pending() && _workspace_transition() { continue }
      def bool scale_changed=_sync_code_scale() || before_input_scale!=_code_scale
      def motion_changed=_panel_motion_tick(ticks())
      if !bool(_editor_get("audio_visible")) {
         if _sidebar_visible() { _=_sidebar_ensure() }
         _sidebar_renderer(true)
      }
      st = _editor_get("st")
      perf_visible = bool(_editor_get("perf_visible"))
      if motion_changed || scale_changed || bool(_editor_get("frame_events_seen")) {
         def rail=bool(st.get("show_hierarchy",true)) ? float(st.get("rail_w",250.0)) : 0.0
         def top=bool(st.get("show_titlebar",true)) ? _top_h() : 0.0
         lay=_preview_layout(_layout_with_terminal(_editor_shell_layout(sw,sh,st),sh))
         lay["scroll_x"]=_editor_values.get("scroll_x",0.0)
      }
      if _pf_TERMINAL && int(_editor_get("frame_count")) == 0 {
         assert(termpane.pointer_dragging(_editor_get("term_state")), "terminal drag remains active after outside motion")
      }
      if _pf_TERMINAL && int(_editor_get("frame_count")) == 1 {
         assert(!termpane.pointer_dragging(_editor_get("term_state")), "terminal drag releases outside pane")
         print("EDITOR-TERMINAL-DRAG-OK")
         window.set_should_close(_editor_get("win"), true)
      }
      if _pf_PERF && int(_editor_get("frame_count")) == 1 {
         assert(!bool(_editor_get("perf_visible")), "status FPS click toggles monitor")
         print("EDITOR-PERF-CLICK-OK")
      }
      _sync_mark_region()
      def t_events = profile_timing ? ticks() : 0
      _editor_omni_dump(lay, sw, sh)
      if _pf_INPUT && !_pf_TERMINAL && int(_editor_get("frame_count")) == 0 {
         if INPUT_TRACE {
            print("[editor:probe] line=" + to_str(int(_editor_get("st").get("cursor_line", -1))) + " col=" + to_str(int(_editor_get("st").get("cursor_col", -1))) + " scroll=" + to_str(int(_editor_get("st").get("scroll", -1))) + " follow=" + to_str(bool(_editor_get("st").get("scroll_follow", true))))
         }
         assert(int(_editor_get("st").get("cursor_line", -1)) == 1 && int(_editor_get("st").get("cursor_col", -1)) == 1 && int(_editor_get("st").get("scroll", 0)) > 0 && !bool(_editor_get("st").get("scroll_follow", true)), "editor input movement")
         window.set_should_close(_editor_get("win"), true)
      }
      if _pf_CONTEXT && int(_editor_get("frame_count")) == 0 {
         assert(prompt.context_is_open(_editor_get("context_state")), "editor right-click context")
         assert(to_str(prompt.context_entry(_editor_get("context_state")).get("scope", "")) == "editor", "editor context scope")
         window.set_should_close(_editor_get("win"), true)
      }
      if _pf_NAV {
         if int(_editor_get("nav_probe_phase")) == 0 {
            assert(int(_editor_get("st").get("active", -1)) == 0, "mouse back navigation")
            _editor_values["nav_probe_phase"] = 1
            window.push_event(_editor_get("win"), window.EVENT_MOUSE_BUTTON_PRESSED, {"button": MOUSE_FORWARD, "x": float(lay.get("edit_x", 0.0)) + 30.0, "y": float(lay.get("edit_y", 0.0)) + 30.0})
         } elif int(_editor_get("nav_probe_phase")) == 1 {
            assert(int(_editor_get("st").get("active", -1)) == 1, "mouse forward navigation")
            window.set_should_close(_editor_get("win"), true)
         }
      }
      if _pf_TAB && int(_editor_get("frame_count")) == 0 {
         assert(int(_editor_get("st").get("active", -1)) == 1, "top tab selects second buffer")
         assert(int(_editor_get("force_full_redraw")) > 0, "top tab switch requests redraw")
      }
      if _pf_TAB && int(_editor_get("frame_count")) == 1 {
         assert(int(_editor_get("st").get("active", -1)) == 0, "keyboard selects first file tab")
      }
      if _pf_TAB && int(_editor_get("frame_count")) == 2 {
         assert(_rail_tab() == "timeline", "keyboard selects next sidebar tab")
         assert(_normalize_rail_tab("input")=="files","retired rail tab migrates to Files")
         assert(_rail_tab_at(0.0,0.0,251.0,83.0,10.0)=="files","first rail tab")
         assert(_rail_tab_at(0.0,0.0,251.0,84.0,10.0)=="timeline","rounded sidebar boundary selects painted tab")
         assert(_rail_tab_at(0.0,0.0,251.0,167.0,10.0)=="git","third rail tab")
         assert(_rail_tab_at(0.0,0.0,251.0,250.0,10.0)=="git","no fourth rail tab")
      }
      if _pf_TAB && int(_editor_get("frame_count")) == 3 {
         assert(termpane.active_tab(_editor_get("term_state")) == 1, "keyboard wraps terminal tabs")
         assert(_term_tab_hit({"dock_x": 0.0, "dock_y": 0.0, "dock_w": 35.0}, 7.0, 9.0).get("action") == "",
            "terminal row has no hidden add target")
         print("EDITOR-TABS-OK")
         window.set_should_close(_editor_get("win"), true)
      }
      if _pf_GIT && int(_editor_get("frame_count")) == 0 {
         assert(_rail_tab() == "git", "git rail tab selected")
         assert(bool(_editor_get("st").get("git_loaded", false)), "git tab status loaded")
         assert(int(_editor_get("force_full_redraw")) > 0, "git tab requests redraw")
         window.set_should_close(_editor_get("win"), true)
      }
      if _pf_UNDO && int(_editor_get("frame_count")) == 0 {
         assert(_current_text() == "a", "ctrl-z undo")
         window.set_should_close(_editor_get("win"), true)
      }
      if _pf_ESCAPE && int(_editor_get("frame_count")) == 0 {
         assert(bool(_editor_get("st").get("quit_prompt", false)) && !window.should_close(_editor_get("win")), "first esc prompts")
      }
      if _pf_ESCAPE && int(_editor_get("frame_count")) == 1 {
         assert(window.should_close(_editor_get("win")), "esc esc closes editor")
      }
      if _pf_POPUPS { _probe_popups_step(int(_editor_get("frame_count"))) }
      if _pf_CHORD && int(_editor_get("frame_count")) == 0 {
         assert(_current_text() == "" && !chord.pending(_editor_get("chord_state")), "leader run does not insert characters and Ctrl+C is not a prefix")
         window.set_should_close(_editor_get("win"), true)
      }
      if _pf_SCROLLBAR && int(_editor_get("frame_count")) == 0 {
         assert(int(_editor_get("st").get("scroll", 0)) > 0 && !bool(_editor_get("st").get("scroll_follow", true)), "editor scrollbar drag scrolls")
         window.set_should_close(_editor_get("win"), true)
      }
      if fc == 30 && common.env_truthy("NY_EDITOR_PROBE_READY") { print("EDITOR_READY") }
      if _pf_LSP { _lsp_probe_step() }
      if _pf_DAP { _dap_probe_step() }
      if _pf_TERMINAL && int(_editor_get("frame_count")) >= 18 { window.set_should_close(_editor_get("win"), true) }
      if _pf_TERMINAL_DUMP && int(_editor_get("frame_count")) >= int(max(12, auto_dump_delay + 3)) { window.set_should_close(_editor_get("win"), true) }
      def mp = window.mouse_pos(win)
      def mpx = float(mp.get(0, 0.0))
      def mpy = float(mp.get(1, 0.0))
      def bool drag_term = bool(st.get("drag_terminal", false))
      def bool drag_div = bool(st.get("drag_divider", false))
      if bool(_editor_get("audio_visible")) { _set_cursor_kind("arrow") }
      elif _dock_resize_hit(lay, mpx, mpy) || drag_term {
         _set_cursor_kind("resize-ns")
      } elif _rail_resize_hit(lay, mpx, mpy) || drag_div {
         _set_cursor_kind("resize-ew")
      } elif _markdown_hit(lay,mpx,mpy) || mpy < float(lay.get("top", 0.0)) || mpx < float(lay.get("edit_x", 0.0)) {
         _set_cursor_kind("arrow")
      } else {
         _set_cursor_kind("text")
      }
      def bool events_seen = bool(_editor_get("frame_events_seen")) || drag_term || drag_div || bool(st.get("drag_select", false)) || bool(st.get("drag_scrollbar", false))
      _editor_values["frame_events_seen"] = events_seen
      def reuse_opts=_editor_reuse_opts(sw,sh)
      def bool reuse_enabled = bool(reuse_opts.get("enabled", false))
      if reuse_enabled { _editor_values["reuse_state"]=ui_reuse.note_events_seen(_editor_get("reuse_state"),events_seen) }
      if reuse_enabled && ui_reuse.try_present(_editor_get("reuse_state"),reuse_opts) {
         _editor_values["reuse_present_count"] = int(_editor_get("reuse_present_count")) + (1)
         def int next_fc = fc + 1
         _editor_values["frame_count"] = next_fc
         if _pf_BENCH && next_fc >= BENCH_FRAME_LIMIT { window.set_should_close(win, true) }
         ui_runtime.close_on_timeout(win, int(fps_st.get("start", 0)), timeout_limit)
         continue
      }
      def f64 boot_time=_boot_timeline()
      ;; The logo artwork sits on pure black; clear to the same black under
      ;; it so no theme colour shows around the lockup.
      ui_batch.queue_begin_frame(boot_time>=0.0 && boot_time<boot_view.REVEAL_END+60.0 ? [0.0,0.0,0.0,1.0] : C_BG)
      def t_begin = profile_timing ? ticks() : 0
      ui_batch.queue_ortho(0.0, sw, 0.0, sh)
      mut t_top= t_begin, t_rail=t_begin, t_editor=t_begin
      mut t_terminal=t_begin, t_status=t_begin, t_draw=t_begin
      ;; An explicit engine launch still hands off directly to its scene
      ;; workspace; never flash the temporary code workspace underneath.
      def bool boot_to_scene=boot_time>=0.0 && _editor_values.get("boot_next","")=="scene"
      ;; Warm the real editor under the final opaque splash frames so a
      ;; cold first editor draw does not begin in the middle of the fade.
      if (boot_time<0.0 || (boot_time>=boot_view.REVEAL_END && !boot_to_scene)) && bool(_editor_get("audio_visible")) {
         _draw_gui_overlays(lay,sw,sh)
         _draw_quit(sw,sh)
         t_draw=profile_timing ? ticks() : 0
      } elif boot_time<0.0 || (boot_time>=boot_view.REVEAL_END && !boot_to_scene) {
         def caret = int(gfx.get_time() / CARET_BLINK_SEC) % 2 == 0
         if bool(st.get("show_titlebar", true)) { _draw_top(lay, mpx, mpy) }
         t_top = profile_timing ? ticks() : 0
         if float(lay.get("rail_w",0.0))>1.0 {
            ui_batch.queue_scissor_push(0.0,float(lay.get("rail_y",0.0)),float(lay.get("rail_w",0.0)),float(lay.get("rail_h",0.0)))
            _draw_rail(_rail_draw_layout(lay))
            _flush_rects()
            ui_batch.queue_scissor_pop()
         }
         t_rail = profile_timing ? ticks() : 0
         if !_sidebar_detail() && lay.contains("md_x") && !lay.get("live",false) {
            if !lay.get("preview_only",false) {
               def lines=ed.current_lines(_editor_get("st"))
               _sync_scroll(_code_visible_rows(float(lay["edit_h"])),lines.len,_fold_visible_indices(lines))
            }
            _draw_markdown(lay,caret)
         }
         if !_sidebar_detail() {
            if !lay.get("preview_only",false) { _draw_editor(lay, caret && !_editor_values.get("md_edit",false)) }
            if lay.get("live",false) { _draw_live(lay) }
            if !lay.get("preview_only",false) { _draw_debug_gutter(lay) }
            if !lay.get("preview_only",false) { _draw_diagnostics(lay) }
         }
         t_editor = profile_timing ? ticks() : 0
         _draw_terminal(lay, mpx, mpy)
         t_terminal = profile_timing ? ticks() : 0
         if bool(st.get("show_status", true)) { _draw_status(lay, mpx, mpy, true) }
         t_status = profile_timing ? ticks() : 0
         _draw_rename_prompt(sw, sh)
         _draw_completion(lay, sw, sh)
         _draw_lsp_popup(lay, sw, sh)
         _draw_debug_panel(lay, sw, sh)
         _draw_which_key(sw, sh)
         _draw_gui_overlays(lay, sw, sh)
         _draw_toolbar_tip(lay,mpx,mpy)
         _draw_modeline_tip(lay,mpx,mpy)
         _draw_quit(sw,sh)
         t_draw = profile_timing ? ticks() : 0
         _trace_draw(fc, t_begin, t_top, t_rail, t_editor, t_terminal, t_status, t_draw)
      }
      if boot_time>=0.0 {
         ;; The same live editor frame becomes visible through the splash.
         ;; Restore the viewport after editor overlays and seal their
         ;; commands before appending the boot overlay.
         _flush_rects()
         ui_batch.queue_ortho(0.0,sw,0.0,sh)
         if boot_to_scene { _fill_rect(0.0,0.0,sw,sh,gfx.BLACK) }
         boot_view.overlay_in(boot_time,sw,sh)
      }
      _flush_rects()
      def t_flush = profile_timing ? ticks() : 0
      if auto_dump_on && !bool(_editor_get("auto_dump_done")) && fc + 1 >= auto_dump_delay { ui_batch.queue_frame_capture() }
      if FRAME_HASH && (!bool(_editor_get("frame_hash_done")) || frame_hash_every) && int(_editor_get("frame_count")) + 1 >= FRAME_HASH_FRAME { ui_batch.queue_frame_capture() }
      if _pf_INLAY_LIVE { ui_batch.queue_frame_capture() }
      def files_req = _editor_get("files_request")
      def int req_limit = int(files_req.get("frames", 0))
      def req_snapshot = req_limit == fc + 1 ? to_str(files_req.get("snapshot", "")) : ""
      def capture_route = req_snapshot != ""
      if capture_route { ui_batch.queue_frame_capture() }
      ui_batch.queue_end_frame()
      def render_packet = ui_batch.take_frame()
      mut render_result = _editor_render_submit(render_packet)
      if _editor_get("sidebar_renderer") {
         files_workspace.drag_tick(_sidebar_host(),win)
         if files_workspace.native_drag(_sidebar_host()) { _editor_values["sidebar_pointer"]=0 }
      }
      if FRAME_HASH || _pf_INLAY_LIVE || _pf_GIT_INLINE || auto_dump_on || capture_route { render_result = _editor_render_wait() }
      if boot_time>=0.0 {
         ;; The clock follows completed presents, not queued packets.
         ;; Ordinary editing retains the asynchronous render path.
         render_result=_editor_render_wait()
         _boot_presented(boot_time,render_result)
      }
      if capture_route && !gfx.snapshot(req_snapshot) { eprint("editor: could not save " + req_snapshot) }
      if render_result < 0 {
         _editor_values["begin_fail_count"] = int(_editor_get("begin_fail_count")) + 1
         if int(_editor_get("begin_fail_count")) >= BEGIN_FAIL_LIMIT { window.set_should_close(_editor_get("win"), true) }
      } else { _editor_values["begin_fail_count"] = 0 }
      if _pf_INLAY_LIVE { _inlay_live_probe(lay) }
      if _pf_GIT_INLINE { _git_inline_probe(lay) }
      def t_end = profile_timing ? ticks() : 0
      if FRAME_HASH && !bool(_editor_get("frame_hash_done")) && int(_editor_get("frame_count")) >= FRAME_HASH_FRAME {
         def hash_line = ui_dump.framebuffer_hash_line()
         if hash_line.len > 0 {
            _editor_values["frame_hash_done"] = true
            print("[editor:framehash] frame=" + to_str(int(_editor_get("frame_count"))) + " " + hash_line)
            if FRAME_HASH_EXPECT.len > 0 && !str.str_contains(hash_line, FRAME_HASH_EXPECT) {
               print("[editor:framehash:mismatch] expected=" + FRAME_HASH_EXPECT + " got=" + hash_line)
               window.set_should_close(_editor_get("win"), true)
            }
            if !frame_hash_every { window.set_should_close(_editor_get("win"), true) }
         } elif int(_editor_get("frame_count")) >= FRAME_HASH_FRAME + 4 {
            _editor_values["frame_hash_done"] = true
            print("[editor:framehash] frame=" + to_str(int(_editor_get("frame_count"))) + " unavailable backend=" + gfx.get_active_backend_name())
            window.set_should_close(_editor_get("win"), true)
         }
      }
      if reuse_enabled { _editor_values["reuse_state"]=ui_reuse.note_full_draw(_editor_get("reuse_state"),reuse_opts) }
      def int ffr = int(_editor_get("force_full_redraw"))
      if ffr > 0 { _editor_values["force_full_redraw"] = ffr - 1 }
      if perf_visible || PERF_LOG || ALLOC_GATE {
         _perf_record(t_frame0, t_update, t_events, t_begin, t_top, t_rail,
            t_editor, t_terminal, t_status, t_draw, t_flush, t_end, alloc_frame_start)
      }
      if PERF_ADVISOR { _perf_advisor_frame(fc, t_frame0, t_update, t_events, t_begin, t_draw, t_flush, t_end) }
      _trace_frame(fc, t_frame0, t_update, t_events, t_begin, t_draw, t_flush, t_end)
      def int next_fc = fc + 1
      _editor_values["frame_count"] = next_fc
      if _pf_BENCH && BENCH_WARMUP_FRAMES > 0 && next_fc == BENCH_WARMUP_FRAMES {
         fps_st = ui_runtime.fps_begin()
         _editor_values["fps_state"] = fps_st
         _perf_reset()
      }
      if ALLOC_GATE && ALLOC_GATE_WARMUP > 0 && next_fc == ALLOC_GATE_WARMUP { _perf_reset() }
      if _pf_IMAGE && next_fc >= 2 { window.set_should_close(win, true) }
      if _pf_BENCH && next_fc >= BENCH_FRAME_LIMIT { window.set_should_close(win, true) }
      if req_limit>0 && next_fc>=req_limit { window.set_should_close(win,true) }
      if ui_replay && next_fc >= ui_replay_limit {
         window.set_should_close(win, true)
      }
      if !_pf_BENCH && gfx.get_time() >= float(_editor_get("next_cache_save_time")) {
         _save_ui_cache()
         _editor_values["next_cache_save_time"] = gfx.get_time() + float(CACHE_SAVE_SECONDS)
      }
      _editor_values["auto_dump_done"] = ui_dump.auto_dump_post_frame(win, bool(_editor_get("auto_dump_done")), next_fc, auto_dump_delay, "build/cache/fb/ui/editor.png")
      ui_runtime.close_on_timeout(win, int(fps_st.get("start", 0)), timeout_limit)
   }
}

fn _shutdown() {
   _editor_render_stop()
   _close_live()
   if _editor_get("workspace")=="studio" { studio.suspend(_editor_get("studio")) }
   scene_view.close_workspace()
   if _editor_get("workspace")=="input" { input_view.suspend() }
   boot_view.release()
   if is_dict(_editor_get("sound_player")) { sound_player.close(_editor_get("sound_player")) }
   if is_dict(_editor_get("files_host")) { files_workspace.close(_editor_get("files_host")) }
   ui_batch.release_frame(_tree_draw_group)
   ui_batch.release_frame(_outline_draw_group)
   _tree_draw_group = []
   _outline_draw_group = []
   _bench_finish()
   _perf_log_summary()
   ui_batch.set_packet_recording(false)
   if common.env_truthy("NY_EDITOR_RENDER_THREAD_REQUIRED") { print("EDITOR-RENDER-THREAD-OK") }
   ui_runtime.fps_finish("editor", _editor_get("fps_state"))
   _save_ui_cache()
   _editor_values["term_state"] = termpane.dismiss(_editor_get("term_state"))
   _release_image_preview_cache()
   gfx.close_window()
}

mut bool _run_started = false

fn run(dict scene={},bool engine=false) int {
   "Run one editor session using the current process arguments and environment. engine opens the Scene workspace as --engine does (a game's own entry file)."
   def argv = cli.args()
   def req = files_workspace.request(argv)
   def first=to_str(argv.get(1,""))=="--" ? 2 : 1
   def token=to_str(argv.get(first,""))
   def display_alias=["display","monitor","framebuffer","windows"].contains(token) && !osfs.is_file(token) && !osfs.is_dir(token)
   def handled = files_workspace.dispatch_cli(req,argv)
   if handled >= 0 { return handled }
   if launch.help_requested() { launch.print_help() return 0 }
   ;; The renderer and editor globals have one process-wide owner.
   if _run_started { eprint("editor runtime already started") return 1 }
   _run_started = true
   _configure()
   if display_alias { req["mode"]="display" }
   _editor_values["files_request"] = req
   _editor_values["workspace"] = "code"
   _editor_values["workspace_pending"] = ""
   _editor_values["workspace_open"] = ""
   _editor_values["scene_start"]=scene
   if !_initialize_window() { return 0 }
   _initialize_resources()
   _initialize_state()
   _initialize_buffers()
   if cli.flag("--source") { _set_view_mode("source") }
   elif cli.flag("--split") { _set_view_mode("split") }
   elif cli.flag("--preview") { _set_view_mode("preview") }
   if common.env_truthy("NY_EDITOR_SHADER_PREVIEW") && tools.shader_stage(_current_path())=="frag" { _set_view_mode("split") }
   _run_startup_probes()
   if engine || cli.flag("--engine") {
      if _boot_enabled() {
         _editor_values["boot_next"]="scene"
         _start_render_worker()
      } else {
         _editor_values["workspace_pending"]="scene"
         _=_workspace_transition()
      }
   } elif req.get("standalone",false) {
      _editor_values["workspace_pending"] = "legacy-files"
      _ = _workspace_transition()
   } else {
      if display_alias { _inspector_open(1) }
      _start_render_worker()
      if cli.flag("--input") { _run_command("workspace-input") }
      mut str project_file="",audio_file=""
      def bool audio_mode=argv.contains("--audio")
      for i in range(1,argv.len) {
         def arg=to_str(argv[i])
         if str.endswith(str.lower(arg),".nydaw") && osfs.is_file(arg) && project_file=="" { project_file=session.file_identity(arg) }
         elif audio_file=="" && (sound_player.accepts(arg) && osfs.is_file(arg) || (audio_mode && osfs.is_dir(arg))) { audio_file=session.file_identity(arg) }
      }
      if project_file!="" || cli.flag("--studio") { _=_launch_daw(project_file) }
      elif audio_file!="" || (audio_mode && project_file=="") { _audio_workspace_open(audio_file) }
      if req.get("mode","")=="files" { _sidebar_focus() }
   }
   if probe_flags.get("STUDIO",false) {
      def win=_editor_get("win")
      def original=window.id(win)
      def file=_current_path()
      def shortcut={"key":key.KEY_U,"mods":key.MOD_CONTROL|key.MOD_SHIFT,"action":1}
      def before=_quit_dirty()
      for i in range(2) {
         if i==0 { _toolbar_action("studio") } else { _handle_key(shortcut) }
         assert(_workspace_transition() && _editor_get("workspace")=="studio","enter Studio")
         def state=_editor_get("studio")
         _workspace_frame(1000.0,720.0,60,0.016)
         if i==0 { state["doc"]["swing"]=0.173 state["dirty"]=true state["tab"]=5 }
         else {
            assert(state["tab"]==5 && state["undo"].len==1,"restore mixer and history")
            def retained=studio.open(state,"different.nydaw")
            assert(is_dict(retained) && retained["doc"]["swing"]==0.173 && studio.dirty(retained),"dirty project survives a replacement request")
         }
         _=window.push_event(win,key.EVENT_KEY_PRESSED,shortcut)
         _workspace_frame(1000.0,720.0,60,0.016)
         assert(_editor_get("workspace")=="code" && window.id(win)==original,"return to editor")
         assert(_current_path()==file && ui_batch.packet_recording(),"restore code renderer")
         assert(_quit_dirty()==before+1 && !state["engine"],"quit protects suspended edits")
      }
      print("EDITOR-STUDIO-OK")
      window.set_should_close(win,true)
   }
   if probe_flags.get("SCENE",false) {
      def win=_editor_get("win")
      def original=window.id(win)
      def file=_current_path()
      def count=_editor_get("st").get("buffers",[]).len
      def shortcut={"key":key.KEY_G,"mods":key.MOD_CONTROL|key.MOD_SHIFT,"action":1}
      def expected=to_str(scene.get("file",file))
      for i in range(2) {
         if _editor_get("workspace")=="code" {
            if i==0 { _toolbar_action("scene") } else { _handle_key(shortcut) }
            assert(_workspace_transition(),"enter scene from toolbar or keymap")
         }
         assert(_editor_get("workspace")=="scene","scene owns the window")
         for j in range(6) { assert(scene_view.workspace_frame(0.016)==1,"render scene") }
         _=window.push_event(win,key.EVENT_KEY_PRESSED,i==0 ? shortcut : {"key":key.KEY_M,"mod":key.MOD_CONTROL|key.MOD_SHIFT,"action":1})
         _workspace_frame(1000.0,720.0,60,0.016)
         assert(_editor_get("workspace")=="code" && window.id(_editor_get("win"))==original,"return to same editor window")
         assert(_current_path()==file && ui_batch.packet_recording(),"restore buffer and renderer")
         assert(_editor_get("st").get("buffers",[]).len==count,"no duplicate tabs")
         if finder.scene_file(expected) && osfs.is_file(expected) {
            assert(_editor_get("scene_file")==session.file_identity(expected),"resume the same model by path")
         }
      }
      print("EDITOR-SCENE-OK")
   }
   _frame_loop()
   _shutdown()
   0
}
