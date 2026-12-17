;; Immediate-mode Manager layout. Keep folder state independent of the window.
module core.os.ui.render.viewer.files.ui(create, external_drop, drag_out, event, draw, draw_navigation, close, open_preview, prepare_preview)
use core
use core.encoding as encoding
use core.str as str
use core.math (min, max)
use core.os (ticks, getcwd)
use core.os.path as path
use core.os.proc as proc
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render.viewer.icons as icons
use core.os.ui.render.viewer.finder as finder
use core.os.ui.render.viewer.files.panes as panes
use core.os.ui.render.viewer.files.frames as frames
use core.os.ui.render.viewer.files.ops as ops
use core.os.ui.render.viewer.files.changes as changes
use core.os.ui.render.viewer.files.actions as actions
use core.os.ui.render.viewer.files.audio as audio
use core.os.ui.render.viewer.files.turntable as orbit
use core.os.ui.render.viewer.files.desktop as desktop
use core.os.ui.render.viewer.files.transfers as jobs
use core.os.ui.render.viewer.files.staging as stage
use core.os.ui.render.viewer.files.preview as preview
use core.os.ui.render as gfx
use core.os.ui.window.consts as key
use core.os.ui.window
use core.os.ui.render.viewer.files.selection as sel
use core.os.ui.render.viewer.files.tree as tree
use core.os.ui.render.viewer.files.scans as scans
use core.os.ui.render.viewer.files.system as tasks
use core.os.ui.render.viewer.files.effects as effects
use core.os.ui.render.viewer.files.terminal_image as terminal
use core.os.ui.render.viewer.files.hexview as hexview

def fixed = {"pinned":true, "titlebar":false, "movable":false, "resizable":false,
   "collapsible":false, "closable":false, "scrollable":false}
def pages = ["Files", "Monitor", "Framebuffer", "Windows", "System"]
def page_icons = ["view_files", "view_monitor", "view_pixels", "view_windows", "view_system"]
def page_style = {"icons":page_icons}
def compact_style = {"icons":page_icons, "compact":true}

fn create(str root, bool background=true) dict {
   def s = panes.create(root, background)
   s["page"] = 0
   s["frames"] = frames.create()
   s["preview"] = preview.create()
   s["orbit"] = dict(24)
   s["queue"] = dict(32)
   s["tree"] = tree.create(panes.current(s, 0).get("dir"), background)
   _ = tree.rows(s.get("tree"), false)
   if ops.supported() { s["trash"] = changes.trash_dir() }
   s["home"] = path.home_dir()
   s["cwd"] = getcwd()
   s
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
   preview.cancel(p)
   gui.show_window("quick", false)
   gui.show_window("fx_panel", false)
   gui.clear_focus()
}

fn _release_texture(dict p) {
   def tex = int(p.get("texture", -1))
   if tex > 0 { _ = gfx.texture_destroy(tex) }
   p["texture"] = -1
}

fn _open(dict s, dict tab) {
   def row = finder.selected(tab)
   if row.len == 0 { return }
   if row[3] { _ = finder.visit(tab, row[1]) }
   else { open_preview(s, row[1]) }
}

fn open_preview(dict s, str file, bool demo=false, bool raw=false) {
   def p = s.get("preview")
   p["inline"] = false
   p["new"] = true
   p["zoom"] = 1.0
   p["demo"] = demo
   p["original"] = false
   effects.init_effects(demo)
   if demo {
      p["file"] = "Test scene"
      p["active"] = true
      p["result"] = {"kind":"Image"}
   } else { preview.request(p, file, raw) }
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
   preview.request(p, row[1], false, 0, true)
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
   elif finder.change(tab, action, draft) {
      tab["editing"] = ""
      panes.refresh_folder(s, tab.get("dir"))
      tree.invalidate(s.get("tree"), tab.get("dir"))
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
   if folder == s.get("trash", "") {
      _ = actions.submit(s, "trash", rows)
      return
   }
   if path.dirname(rows[0][1]) == s.get("trash", "") && move {
      tab["message"] = "Use Restore to move items out of Trash."
      return
   }
   if path.dirname(rows[0][1]) == folder { tab["message"] = "Choose a different destination folder." return }
   def q = jobs.batch(rows, folder, move, s.get("queue"), link)
   if q.len == 0 { tab["message"] = "Cannot transfer this selection." return }
   tab["message"] = ""
   s["notice"] = ""
   s["dismiss"] = 0
   s["applyAll"] = false
}

fn drag_out(dict s,any win) bool {
   "Hand a held Manager selection to the operating system when it leaves the app."
   if !gui.drag_active("manager-files") || !gui.mouse_down() { return false }
   def rows=s.get("drag",{}).get("rows",[])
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
   if uri_list=="" || !window.start_file_drag(win,uri_list) { return false }
   gui.cancel_drag()
   s["drag"]={}
   true
}

fn external_drop(dict s, any data) bool {
   "Preview drops are read-only. File panes use the normal copy queue and conflict policy."
   if !is_dict(data) || s.get("page")!=0 || actions.reviewing(s) || gui.any_popup_open() { return false }
   def rows=jobs.incoming(data.get("paths",[]))
   def p=s.get("preview")
   if _quick(p) {
      if rows.len==0 || rows[0][3] { return false }
      open_preview(s,rows[0][1])
      return true
   }
   mut int side=int(s.get("active"))
   ;; Some native drop events carry only a URI list. In that case the
   ;; focused pane is the destination. Coordinates, when present, must
   ;; resolve to the visible file area.
   if data.contains("x") && data.contains("y") {
      def x,y=float(data["x"]),float(data["y"])
      if y<float(s.get("paneTop",0.0)) || y>=float(s.get("paneBottom",0.0)) ||
      x<float(s.get("paneLeft",0.0)) || x>=float(s.get("paneRight",0.0)) { return false }
      def f64 split=float(s.get("paneSplit",0.0))
      if split>0.0 { side=x>=split ? 1 : 0 }
   }
   def tab=panes.current(s,side)
   if tab.get("editing","")!="" || tab.get("pending",{}).len>0 { return false }
   if rows.len==0 { tab["message"]="Drop existing local files or folders." return false }
   def folder=tab.get("dir")
   if folder==s.get("trash","") { tab["message"]="Use Delete in Files to move items to Trash." return false }
   s["active"]=side
   _enqueue(s,tab,rows,folder,false)
   tab.get("message","")==""
}

fn _archive(dict s, dict tab, bool unpack) {
   if tab.get("dir") == s.get("trash", "") { return }
   if actions.busy(s) || s.get("queue").len > 0 { return }
   def q = jobs.archive(sel.selected_rows(tab), unpack, s.get("queue"))
   if q.len == 0 { tab["message"] = "Select items to compress or one archive to extract. Requires bsdtar." return }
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
   orbit.close(s.get("orbit"))
   audio.close(s.get("playing", {}))
   actions.close(s)
   scans.close(s)
   tasks.system_close()
   jobs.shutdown(s.get("queue"))
   preview.close(s.get("preview"))
   _release_texture(s.get("preview"))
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
   jobs.release_batch(q)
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

fn event(dict s, any win, dict data) bool {
   def k = int(data.get("key", 0))
   def mods = int(data.get("mods", data.get("mod", 0)))
   def ctrl = (mods & key.MOD_CONTROL) != 0
   if gui.drag_active("manager-files") {
      if k == key.KEY_ESCAPE { gui.cancel_drag() s["drag"] = {} }
      return true
   }
   if s.get("page") == 4 { return false }
   if s.get("page") != 0 {
      if !ctrl { frames.shortcut(s.get("frames"), win, k) }
      return k == key.KEY_ENTER || k == key.KEY_SPACE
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
      if k == key.KEY_SPACE || k == key.KEY_ESCAPE || k == key.KEY_ENTER { _dismiss(s) }
      elif _picture(item) {
         if k >= key.KEY_0 && k <= key.KEY_8 { s.get("preview")["original"] = false }
         effects.effect_key(k)
      }
      return true
   }
   def action = tab.get("editing", "")
   if gui.any_popup_open() { return false }
   if k == key.KEY_ESCAPE {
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
   } elif ctrl && k == key.KEY_TAB {
      def p = s.get("panes")[side]
      def delta = (mods & key.MOD_SHIFT) != 0 ? -1 : 1
      p["index"] = (int(p.get("index")) + delta + p.get("tabs").len) % p.get("tabs").len
      gui.clear_focus()
   } elif ctrl && k == key.KEY_T { panes.open_tab(s, side) gui.clear_focus() }
   elif ctrl && k == key.KEY_W { panes.close_tab(s, side) gui.clear_focus() }
   elif ctrl && k == key.KEY_F { tab["focus"] = "filter" }
   elif ctrl && k == key.KEY_H { tab["hidden"] = !tab.get("hidden") tab["dirty"] = true }
   elif ctrl && k == key.KEY_N && tab.get("dir") != s.get("trash", "") { _edit(tab, "folder") }
   elif k == key.KEY_F3 { panes.split_view(s) gui.clear_focus() }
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
   } elif ctrl && k == key.KEY_A && (mods & key.MOD_SHIFT) == 0 { sel.all_rows(tab) }
   elif ctrl && k == key.KEY_C { _copy_paths(win, tab) }
   elif ops.supported() && ctrl && (mods & key.MOD_SHIFT) != 0 && k == key.KEY_A { _archive(s, tab, false) }
   elif ops.supported() && ctrl && (mods & key.MOD_SHIFT) != 0 && k == key.KEY_E { _archive(s, tab, true) }
   elif k == key.KEY_F5 || k == key.KEY_F6 { _transfer(s, k == key.KEY_F6) }
   elif k == key.KEY_F2 && tab.get("dir") != s.get("trash", "") { _rename(s, tab) }
   elif ops.supported() && k == key.KEY_F7 { _terminal(tab, tab.get("dir")) }
   elif ops.supported() && ctrl && (k == key.KEY_Z || k == key.KEY_Y) {
      actions.history(s, k == key.KEY_Y || (mods & key.MOD_SHIFT) != 0)
   }
   elif ops.supported() && k == key.KEY_DELETE && tab.get("dir") != s.get("trash") {
      _ = actions.submit(s, "trash", sel.selected_rows(tab))
   }
   elif ops.supported() && ctrl && k == key.KEY_R && tab.get("dir") == s.get("trash") {
      _ = actions.submit(s, "restore", sel.selected_rows(tab))
   }
   elif k == key.KEY_BACKSPACE { _ = finder.visit(tab, "..") }
   elif k == key.KEY_ENTER && (mods & key.MOD_ALT) != 0 && ops.supported() { _properties(s, tab) }
   elif k == key.KEY_ENTER { _open(s, tab) }
   elif k == key.KEY_SPACE {
      def row = finder.selected(tab)
      if row.len > 0 && !row[3] { _open(s, tab) }
      else { return false }
   }
   else { return sel.navigate(tab, k, (mods & key.MOD_SHIFT) != 0) }
   true
}

fn _tool(str id, str icon, str tip, bool active=false) bool {
   def edge = 28.0 * gui.scale()
   def hit = gui.icon_button(id, icons.icon_sprite(icon), "", edge, edge, active)
   gui.tooltip(tip)
   hit
}

fn _feedback(dict s, dict drag) {
   def n = drag.get("rows").len
   def op = drag.get("trash", false) ? "Move to Trash" : s.get("alt") ? "Link" : (s.get("shift") ? "Move" : "Copy")
   gui.drag_feedback(op + "  " + to_str(n) + (n == 1 ? " item" : " items"))
}

fn _source(dict s, dict tab) {
   if !gui.mouse_down() || gui.drag_active() || !ops.supported() { return }
   if !gui.drag_source("manager-files", "selection") { return }
   def rows = sel.selected_rows(tab)
   if rows.len == 0 { gui.cancel_drag() return }
   ;; Navigation during a drag must never change which files will be sent.
   def drag = {"rows":rows, "target":"", "hover":false}
   s["drag"] = drag
   tab["lastPath"] = ""
   _feedback(s, drag)
}

fn _drop(dict s, dict tab, str dir, any bounds=nil, int slot=-1, int side=-1, bool spring=true) {
   def drag = s.get("drag")
   if drag.get("hover") || is_nil(gui.drop_target("manager-files", bounds, true)) { return }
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

fn _place(dict s, dict tab, str id, str title, str dir, str icon) {
   if gui.selectable(id, title, tab.get("dir") == dir, 0.0, 29.0 * gui.scale(), "", icons.icon_sprite(icon), false) {
      _ = finder.visit(tab, dir)
   }
   if gui.drag_active("manager-files") { _drop(s, tab, dir) }
   gui.tooltip(dir)
}

fn _drives(dict s, dict tab) {
   #linux {
      if !gui.collapsing_header("drives", "Drives", false) { return }
      if ticks() >= int(s.get("mountRefresh", 0)) {
         s["mounts"] = proc.mounts()
         s["mountRefresh"] = ticks() + 10000000000
      }
      for drive in s.get("mounts", []) {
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

fn _places(dict s, f64 y, f64 w, f64 h) {
   if !gui.window_visible("places") { gui.show_window("places", true) }
   if !gui.begin_window("places", "", 0.0, y, w, h, fixed) { return }
   def tab = panes.current(s, int(s.get("active")))
   def dir = tab.get("dir")
   if s.get("placeDir", "") != dir {
      s["placeDir"] = dir
      s["path"] = panes.crumbs(dir)
   }
   def trail = s.get("path")
   gui.begin_scroll_area("bookmarks", 0.0, gui.remaining_h())
   if gui.collapsing_header("places", "Places") {
      _place(s, tab, "home", "Home", s.get("home"), "home")
      _place(s, tab, "cwd", "Workspace", s.get("cwd"), "nytrix")
      _place(s, tab, "root", "File system", trail[0][1], "database")
      if ops.supported() {
         def bin = s.get("trash")
         if gui.selectable("trash", "Trash", dir == bin, 0.0, 29.0 * gui.scale(), "", icons.icon_sprite("trash"), false) {
            if changes.ensure_trash() { _ = finder.visit(tab, bin) }
            else { tab["message"] = "Cannot open the desktop Trash." }
         }
         if gui.drag_active("manager-files") && !is_nil(gui.drop_target("manager-files", nil, true)) {
            def drag = s.get("drag")
            drag["hover"] = true
            drag["trash"] = true
            drag["target"] = ""
            if !gui.mouse_down() { _ = actions.submit(s, "trash", drag.get("rows")) }
         }
      }
      for pin in s.get("pins") { _place(s, tab, "pin" + pin, path.basename(pin), pin, "tag") }
   }
   _drives(s, tab)
   gui.end_scroll_area()
   gui.end_window()
}

fn _folders(dict s, f64 y, f64 w, f64 h) {
   if !gui.window_visible("folders") { gui.show_window("folders", true) }
   if !gui.begin_window("folders", "", 0.0, y, w, h, fixed) { return }
   def scale = gui.scale()
   def tab = panes.current(s, int(s.get("active")))
   def t = s.get("tree")
   if gui.button("parent", "Up", 42.0 * scale, 26.0 * scale) {
      tree.reset(t, path.dirname(t.get("root")))
   }
   gui.same_line(4.0 * scale)
   if gui.button("here", "Show current", gui.remaining_w() - 48.0 * scale, 26.0 * scale) {
      tree.reset(t, tab.get("dir"))
   }
   def nodes = tree.rows(t, tab.get("hidden"))
   def line = float(int(26.0 * scale + 0.5))
   def step = line + float(int(gui.layout_gap() + 0.5))
   gui.set_scroll_area_content_hint("branches", step * float(nodes.len))
   gui.begin_scroll_area("branches", 0.0, gui.remaining_h())
   def span = panes.visible_range(nodes.len, 1, step, gui.scroll_area_scroll_y(), gui.scroll_area_visible_h())
   mut i = int(span[0])
   if i > 0 { gui.spacer_px(float(i) * step) }
   while i < int(span[1]) {
      def node = nodes[i]
      def folder = node[0]
      def indent = float(min(5, node[2])) * 10.0 * scale
      if indent > 0.0 { gui.indent(indent) }
      def arrow = icons.icon_sprite(node[3] ? "collapse" : "chevron")
      if gui.icon_button("expand" + folder, arrow, "", 22.0 * scale, line) { tree.toggle(t, folder) }
      gui.tooltip(node[3] ? "Collapse folder" : "Expand folder")
      gui.same_line(2.0 * scale)
      if gui.selectable("branch" + folder, node[1], folder == tab.get("dir"),
         max(1.0, gui.remaining_w() - 24.0 * scale), line, "", icons.icon_sprite("folder"), false) {
         _ = finder.visit(tab, folder)
      }
      if gui.drag_active("manager-files") { _drop(s, tab, folder) }
      gui.tooltip(folder)
      if indent > 0.0 { gui.unindent() }
      i += 1
   }
   if i < nodes.len { gui.spacer_px(float(nodes.len - i) * step) }
   gui.end_scroll_area()
   gui.end_window()
}

fn _tabs(dict s, int side) {
   def p = s.get("panes")[side]
   def tabs = p.get("tabs")
   def scale = gui.scale()
   def room = gui.remaining_w() - 66.0 * scale
   def overflow = float(tabs.len) * 106.0 * scale > room
   def w = room - (overflow ? 62.0 * scale : 0.0)
   def slots = max(1, int(w / (106.0 * scale)))
   def index = int(p.get("index"))
   def start = max(0, min(tabs.len - slots, index - slots / 2))
   if overflow {
      if _tool("prevTab", "back", "Previous tab   Ctrl+Shift+Tab") {
         p["index"] = (index + tabs.len - 1) % tabs.len
         gui.clear_focus()
      }
      gui.same_line(3.0 * scale)
   }
   mut names = []
   mut i = start
   while i < tabs.len && names.len < slots {
      names = names.append(path.basename(tabs[i].get("dir")))
      i += 1
   }
   def next = start + gui.tab_strip("folders", names, index - start, w, 28.0 * scale)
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
   gui.same_line(3.0 * scale)
   if overflow {
      if _tool("nextTab", "forward", "Next tab   Ctrl+Tab") {
         p["index"] = (index + 1) % tabs.len
         gui.clear_focus()
      }
      gui.same_line(3.0 * scale)
   }
   if _tool("add", "add", "New tab   Ctrl+T") { panes.open_tab(s, side) }
   if tabs.len > 1 {
      gui.same_line(3.0 * scale)
      if _tool("close", "close", "Close tab   Ctrl+W") { panes.close_tab(s, side) }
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

fn _address(dict s, dict tab) {
   def scale = gui.scale()
   def gap = 3.0 * scale
   if _tool("back", "back", "Back") { _ = finder.travel(tab, -1) }
   gui.same_line(gap)
   if _tool("forward", "forward", "Forward") { _ = finder.travel(tab, 1) }
   gui.same_line(gap)
   if _tool("refresh", "refresh", "Reload folder") { _ = finder.refresh(tab) s["mountRefresh"] = 0 tree.invalidate(s.get("tree"), tab.get("dir")) }
   gui.same_line(gap)
   def edit = tab.get("editing", "")
   if edit == "location" || edit == "folder" {
      def hint = edit == "folder" ? "New folder name" : "Location"
      tab["draft"] = _input(tab, "draft", tab.get("draft"), hint, gui.remaining_w() - 159.0 * scale)
      gui.same_line(gap)
      if _tool("accept", "check", "Confirm   Enter") { _apply(s, tab) }
      gui.same_line(gap)
      if _tool("cancel", "close", "Cancel   Esc") { tab["editing"] = "" gui.clear_focus() }
      return
   }
   def dir = tab.get("dir")
   if tab.get("crumbDir", "") != dir {
      tab["crumbDir"] = dir
      tab["trail"] = panes.crumbs(dir)
   }
   def trail = tab.get("trail")
   ;; remaining_w is the whole row. Reserve both sets of actions and
   ;; account for integer rounding at fractional scale.
   def room = gui.remaining_w() - (ops.supported() ? 224.0 : 193.0) * scale
   mut first = trail.len - 1
   mut width = 0.0
   while first >= 0 {
      def part = (21.0 + 8.5 * float(trail[first][0].len)) * scale
      if first < trail.len - 1 && width + part > room { break }
      width += part
      first -= 1
   }
   mut j = first + 1
   while j < trail.len {
      def segment = trail[j]
      def bw = min(room, (18.0 + 8.5 * float(segment[0].len)) * scale)
      if gui.button("path" + to_str(j), segment[0], bw, 28.0 * scale) { _ = finder.visit(tab, segment[1]) }
      if gui.drag_active("manager-files") { _drop(s, tab, segment[1]) }
      gui.tooltip(segment[1])
      gui.same_line(gap)
      j += 1
   }
   if _tool("edit", "code_edit", "Edit location   Ctrl+L") { _edit(tab, "location") }
   gui.same_line(gap)
   if dir == s.get("trash", "") {
      if _tool("restoreItems", "back", "Restore selected items   Ctrl+R") { _ = actions.submit(s, "restore", sel.selected_rows(tab)) }
   } elif _tool("folder", "new", "New folder   Ctrl+N") { _edit(tab, "folder") }
   if ops.supported() {
      gui.same_line(gap)
      if _tool("terminal", "terminal", "Open terminal here   F7") { _terminal(tab, dir) }
   }
   gui.same_line(gap)
   tab["pins"] = s.get("pins")
   if _tool("pin", "tag", "Pin or unpin folder", _has(s.get("pins"), dir)) {
      finder.pin(tab)
      s["pins"] = tab.get("pins")
   }
}

fn _kind(list row) list {
   if row[3] { return ["folder", "Folder"] }
   def ext = path.extname(row[2])
   if row[4] || _has([".obj", ".stl"], ext) { return ["file_3d", "3D model"] }
   if _has([".png", ".jpg", ".jpeg", ".svg", ".webp"], ext) { return ["image", "Image"] }
   if _has([".ttf", ".otf"], ext) { return ["text_file", "Font"] }
   if _has([".zip", ".tar"], ext) { return ["file", "Archive"] }
   if _has([".bin", ".exe", ".so", ".o"], ext) { return ["file", "Binary"] }
   if _has([".wav", ".ogg", ".mp3", ".flac", ".opus", ".aiff", ".aif", ".au"], ext) { return ["sound", "Audio"] }
   if _has([".ny", ".c", ".h", ".py", ".js", ".sh"], ext) { return ["file_code", "Source"] }
   if _has([".md", ".txt"], ext) { return ["text_file", "Text"] }
   ["file", "File"]
}

fn _copy_paths(any win, dict tab) {
   mut names = []
   for row in sel.selected_rows(tab) { names = names.append(row[1]) }
   if names.len > 0 { window.set_clipboard(win, str.join(names, "\n"), names) }
}

fn _context(dict s, dict tab, int i, list row, int side) {
   if !gui.begin_context_menu("entry" + to_str(i)) { return }
   s["active"] = side
   if !tab.get("marks", {}).contains(to_str(i)) { sel.choose(tab, i) }
   def single = sel.mark_count(tab) == 1
   if gui.menu_item("open", row[3] ? "Open folder" : "Quick Look", "Enter", false, single) { _open(s, tab) }
   if !row[3] && gui.menu_item("hex", "View as hex", "", false, single) { open_preview(s, row[1], false, true) }
   if row[3] && gui.menu_item("newtab", "Open in new tab", "", false, single) {
      panes.open_tab(s, side)
      _ = finder.visit(panes.current(s, side), row[1])
   }
   #linux {
      if gui.menu_item("terminal", "Open in terminal", row[3] ? "" : "F7", false, single) {
         _terminal(tab, row[3] ? row[1] : tab.get("dir"))
      }
      if row[3] && gui.menu_item("analyze", "Analyze disk usage", "", false, single) {
         tasks.analyze_folder(row[1])
         s["page"] = 4
         gui.clear_focus()
      }
   } #endif
   if ops.supported() && gui.menu_item("properties", "Properties", "Alt+Enter", false, single) { _properties(s, tab) }
   if gui.menu_item("paths", "Copy path", "Ctrl+C") { _copy_paths(s.get("win"), tab) }
   if ops.supported() && tab.get("dir") != s.get("trash", "") && stage.archive_tool() {
      if single && !row[3] && _has([".zip", ".tar", ".gz", ".xz", ".bz2", ".7z", ".tgz"], path.extname(row[2])) {
         if gui.menu_item("extract", "Extract to folder", "Ctrl+Shift+E") { _archive(s, tab, true) }
      }
      if gui.menu_item("compress", "Compress to ZIP", "Ctrl+Shift+A") { _archive(s, tab, false) }
   }
   if tab.get("dir") == s.get("trash", "") {
      if gui.menu_item("restore", "Restore", "Ctrl+R") { _ = actions.submit(s, "restore", sel.selected_rows(tab)) }
   } else {
      if gui.menu_item("rename", single ? "Rename" : "Rename selected", "F2", false, single || ops.supported()) { _rename(s, tab) }
      if ops.supported() && gui.menu_item("trash", "Move to Trash", "Del") { _ = actions.submit(s, "trash", sel.selected_rows(tab)) }
   }
   if s.get("dual") && ops.supported() {
      gui.menu_separator()
      if gui.menu_item("copy", "Copy to other pane", "F5") { _transfer(s, false) }
      if gui.menu_item("move", "Move to other pane", "F6") { _transfer(s, true) }
   }
   gui.menu_separator()
   if tab.get("dir") != s.get("trash", "") && gui.menu_item("folder", "New folder", "Ctrl+N") { _edit(tab, "folder") }
   if gui.menu_item("all", "Select all", "Ctrl+A") { sel.all_rows(tab) }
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
      def index = int(y / step) * cols + int(x / pitch)
      if !tab.get("marks", {}).contains(to_str(index)) && tab.get("editing", "") == "" {
         tab["marquee"] = [x, y]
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
   def scale = gui.scale()
   def mode = tab.get("editing", "") == "rename" ? 0 : int(tab.get("view", 0))
   def cols = mode == 1 ? max(1, int(gui.remaining_w() / (162.0 * scale))) : 1
   def h = float(int((mode == 0 ? 31.0 : (mode == 1 ? 84.0 : 23.0)) * scale + 0.5))
   def step = h + float(int(gui.layout_gap() + 0.5))
   def total = (rows.len + cols - 1) / cols
   mut any row_style = nil
   if mode == 1 { row_style = {"tile":true} }
   def area = "items" + to_str(tab.get("serial", 0))
   gui.set_scroll_area_content_hint(area, float(total) * step + 4.0)
   if tab.get("reveal", false) {
      def top = finder.selected(tab).len == 0 ? 0.0 : float(int(tab.get("index")) / cols) * step
      gui.scroll_area_ensure_visible(area, top, top + h, max(1.0, height - 8.0))
      tab["reveal"] = false
   }
   gui.begin_scroll_area(area, 0.0, height)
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
      def info = _kind(row)
      def selected = tab.get("marks", {}).contains(to_str(i))
      def detail = mode == 0 && w > 300.0 * scale ? info[1] : ""
      if selected && tab.get("editing", "") == "rename" {
         tab["draft"] = _input(tab, "draft", tab.get("draft"), "Rename", w)
      } elif gui.selectable("row" + to_str(i), row[0], selected, w, h, detail, icons.icon_sprite(info[0]), false, row_style) &&
      marquee.len == 0 && !gui.drag_active() && !s.get("popup") && !gui.any_popup_open() {
         s["active"] = side
         def now = ticks()
         if selected && !s.get("ctrl") && !s.get("shift") && tab.get("lastPath", "") == row[1] && now - int(tab.get("click", 0)) < 420000000 { _open(s, tab) }
         else { sel.choose(tab, i, s.get("ctrl"), s.get("shift")) }
         tab["click"] = now
         tab["lastPath"] = row[1]
      }
      if tab.get("editing", "") == "" {
         if selected && marquee.len == 0 { _source(s, tab) }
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
   gui.end_scroll_area()
}

fn _pane(dict s, int side, f64 x, f64 y, f64 w, f64 h) {
   def scale = gui.scale()
   def id = "pane" + to_str(side)
   if !gui.window_visible(id) { gui.show_window(id, true) }
   if !gui.begin_window(id, "", x, y, w, h, fixed) { return }
   if gui.mouse_down() {
      def mouse = gui.mouse_xy()
      if mouse[0] >= x && mouse[0] < x + w && mouse[1] >= y { s["active"] = side }
   }
   def full = w > 345.0 * scale && h > 200.0 * scale
   if full { _tabs(s, side) }
   def tab = panes.current(s, side)
   mut query = tab.get("query")
   mut hidden = tab.get("hidden")
   mut desc = tab.get("descending")
   if full {
      _address(s, tab)
      def labels = w >= 540.0 * scale
      def filter_w = gui.remaining_w() - (labels ? 316.0 : 168.0) * scale
      query = _input(tab, "filter", tab.get("query"), "Filter files   Ctrl+F", filter_w)
      gui.same_line(4.0 * scale)
      if _tool("hidden", "layers", "Show hidden files   Ctrl+H", hidden) { hidden = !hidden }
      gui.same_line(4.0 * scale)
      if _tool("order", "indexed", "Reverse name order", desc) { desc = !desc }
      gui.same_line(4.0 * scale)
      def view = int(tab.get("view", 0))
      if labels {
         tab["view"] = gui.tab_strip("view", ["Details", "Grid", "Compact"], view, 242.0 * scale, 28.0 * scale)
      } else {
         if _tool("details", "list", "Details", view == 0) { tab["view"] = 0 }
         gui.same_line(4.0 * scale)
         if _tool("grid", "asset_grid", "Grid", view == 1) { tab["view"] = 1 }
         gui.same_line(4.0 * scale)
         if _tool("compact", "format", "Compact", view == 2) { tab["view"] = 2 }
      }
      if view != int(tab.get("view", 0)) { tab["reveal"] = true }
      gui.separator()
   }
   if tab.get("dirty",true) {
      tab["interrupted"]=changes.interrupted(tab["dir"],tab.get("groups",[]).get(0,[]))
   }
   def interrupted=tab.get("interrupted",[])
   if full && interrupted.len>0 && tab.get("pending",{}).len==0 {
      gui.text_colored("Interrupted transfer · files may be incomplete","warn")
      if gui.button("recoverStage","Recover in a separate folder") {
         def saved=changes.recover(tab["dir"],interrupted)
         panes.refresh_folder(s,tab["dir"])
         tab["message"]=saved=="" ? "Folder changed or already recovered. Refresh to check." : saved+" · check contents before using"
         if saved!="" { query="" }
      }
   }
   def rows = sel.visible(tab, query, hidden, desc)
   _rows(s, tab, rows, max(20.0, gui.remaining_h(full ? 28.0 * scale : 0.0)), side)
   if full {
      def loading = tab.get("pending", {}).len > 0
      def message = loading ? "Loading folder…" : tab.get("message", "")
      def selected = finder.selected(tab)
      mut status = selected.len == 0 ? "" : "    " + to_str(selected[0])
      if sel.mark_count(tab) > 1 { status = "    " + to_str(sel.mark_count(tab)) + " selected" }
      if tab.get("editing", "") == "rename" { status = "    Enter to rename    Esc to cancel" }
      gui.text_colored(message != "" ? message : to_str(rows.len) + (rows.len == 1 ? " item" : " items") + status,
         message != "" && !loading ? "warn" : (side == s.get("active") ? "text" : "text_dim"))
   }
   gui.end_window()
}

fn _picture(dict item) bool {
   item.get("kind", "") == "Image" && int(item.get("mode", 0)) == 0
}

fn prepare_preview(dict s, f64 sw, f64 sh) {
   def p = s.get("preview")
   def rotation = s.get("orbit")
   def changed = p.get("new", false) || !p.get("active")
   def ready = orbit.poll(rotation, changed)
   if changed {
      rotation["dirty"] = false
      rotation["hold"] = false
      rotation["yaw"] = 0.55
      rotation["tilt"] = 0.22
      rotation["magnify"] = 1.0
      if int(p.get("texture", -1)) > 0 { _release_texture(p) }
      if p.get("new", false) { p["texture"] = -1 p["new"] = false p["reset"] = true }
   }
   def playing = s.get("playing", {})
   if playing.len > 0 {
      if p.get("reset", false) || !p.get("active") || s.get("page") != 0 || p.get("result").get("mode", 0) != 0 {
         audio.stop(playing)
      }
      def status = audio.poll(playing)
      if status != 0 {
         if status < 0 { playing.get("job").get("item")["audioError"] = true }
         s["playing"] = {}
      }
   }
   def item = preview.poll(p)
   def model = item.get("kind") == "Model"
   if s.get("page") != 0 || !p.get("active") || (!_picture(item) && item.get("kind") != "Font" && !model) { return }
   if !p.get("demo") && int(p.get("texture", -1)) == -1 {
      def file = p.get("file")
      def tex = gfx.texture_upload_image_ex(item.get("image"), file, 37, false, false, 1, 33071, 33071, "preview:" + file, true)
      if tex <= 0 {
         item["kind"] = "Error"
         item["error"] = "The renderer could not upload this image."
         return
      }
      p["texture"] = tex
   }
   if model {
      if ready && !gfx.texture_update_rgba(int(p.get("texture")), orbit.edge, orbit.edge, rotation.get("orbitPixels")) {
         item["error"] = "Could not update the model preview."
      }
      if rotation.get("dirty", false) && !rotation.get("rotation", 0) {
         rotation["dirty"] = false
         if !orbit.launch(rotation, item.get("points")) { item["error"] = "Could not start the turntable." }
      }
   }
   if _picture(item) && !p.get("inline", false) { effects.backdrop(p, sw, sh, 98.0 * gui.scale()) }
}

fn _line_view(list lines, f64 pitch, list runs=[], int font=0) {
   if lines.len == 0 { return }
   def skip = int(gui.scroll_area_scroll_y() / pitch)
   def end = min(lines.len, skip + int(gui.scroll_area_visible_h() / pitch) + 2)
   gui.spacer_px(pitch * float(lines.len))
   def r = gui.last_item_rect()
   def width = gui.remaining_w()
   gui.push_clip_rect(float(r[0]), float(r[1]) + gui.scroll_area_scroll_y(), width, gui.scroll_area_visible_h())
   mut i = skip
   while i < end {
      def y = float(r[1]) + float(i) * pitch
      mut x = float(r[0])
      if i < runs.len && font > 0 {
         def right = x + width
         for run in runs[i] {
            if x >= right { break }
            gui.paint_text(x, y, run[0], gui.theme_color(run[1]))
            x += float(gfx.measure_text_fast(font, run[0])[0])
         }
      } else { gui.paint_text(x, y, lines[i]) }
      i += 1
   }
   gui.pop_clip_rect()
}

fn _ascii_view(dict item, f64 scale) {
   if !item.contains("ascii") { item["ascii"] = terminal.ascii_preview(item.get("image")) }
   _line_view(item.get("ascii", []), 16.0 * scale)
}

fn _hex_view(dict item, f64 width, f64 scale) {
   def cols = width >= 688.0 * scale ? 16 : (width >= 408.0 * scale ? 8 : 4)
   if item.get("kind") == "Hex" && cols == 16 {
      _line_view(item.get("lines"), 20.0 * scale)
      return
   }
   if item.get("columns", 0) != cols {
      def rows = hexview.hex_lines(item.get("bytes"), cols, int(item.get("offset", 0)))
      item["hexRows"] = rows
      item["columns"] = cols
   }
   _line_view(item.get("hexRows", []), 20.0 * scale)
}

fn _property_view(dict s, dict item, f64 scale) {
   def p = s.get("preview")
   def file = p.get("file")
   gui.text_colored("Properties", "text")
   gui.property_row("type", "Type", item.get("type"))
   gui.property_row("location", "Location", path.dirname(file))
   gui.tooltip(file)
   if item.get("regular") { gui.property_row("size", "Size", to_str(item.get("size")) + " bytes") }
   gui.property_row("modified", "Modified", item.get("modified"))
   gui.property_row("access", "Permissions", item.get("permissions"))
   gui.property_row("owner", "User / Group", to_str(item.get("uid")) + " / " + to_str(item.get("gid")))
   gui.separator()
   if gui.button("copyPath", "Copy path", 116.0 * scale) { window.set_clipboard(s.get("win"), file) }
   if !item.get("regular") { return }
   if gui.remaining_w() >= 326.0 * scale { gui.same_line(8.0 * scale) }
   def hash = item.get("digest", "")
   if hash == "" {
      if gui.button("compute", "Calculate SHA-256", 176.0 * scale) { preview.request(p, file, false, 0, true, true) }
      if item.contains("digest") { gui.text_colored("File changed or could not be read. Try again.", "warn") }
   } else {
      if gui.button("copyHash", "Copy SHA-256", 152.0 * scale) {
         window.set_clipboard(s.get("win"), hash)
         item["copied"] = true
      }
      gui.text_colored(item.get("copied", false) ? "SHA-256 copied" : "SHA-256", "text_dim")
      def columns = gui.remaining_w() >= 680.0 * scale ? 64 : (gui.remaining_w() >= 348.0 * scale ? 32 : 16)
      mut start = 0
      while start < hash.len {
         gui.text(str.str_slice(hash, start, start + columns))
         start += columns
      }
   }
}

fn _model_view(dict s, dict item, f64 scale) {
   def state = s.get("orbit")
   def available = gui.remaining_w() - 6.0 * scale
   def edge = min(available, max(120.0 * scale, gui.scroll_area_visible_h() - 90.0 * scale))
   def pad = (available - edge) * 0.5
   if pad > 0.0 { gui.indent(pad) }
   def texture = s.get("preview").get("texture")
   def bounds = gui.image("turntable", texture, edge, edge)
   def mouse = gui.mouse_xy()
   def x = float(mouse[0])
   def y = float(mouse[1])
   if s.get("pressed") && x >= bounds[0] && y >= bounds[1] && x < bounds[0] + edge && y < bounds[1] + edge {
      state["hold"] = true
      state["x"] = x
      state["y"] = y
   }
   if !s.get("down") { state["hold"] = false }
   if state.get("hold", false) && (x != state.get("x") || y != state.get("y")) {
      state["yaw"] = float(state.get("yaw")) + (x - float(state.get("x"))) * 5.0 / edge
      state["tilt"] = max(-1.55, min(1.55, float(state.get("tilt")) + (y - float(state.get("y"))) * 4.0 / edge))
      state["x"] = x
      state["y"] = y
      state["dirty"] = true
   }
   gui.spacer_px(4.0 * scale)
   if gui.button("left", "Left", 56.0 * scale) { state["yaw"] = float(state.get("yaw")) - 0.4 state["dirty"] = true }
   gui.same_line(4.0 * scale)
   if gui.button("right", "Right", 60.0 * scale) { state["yaw"] = float(state.get("yaw")) + 0.4 state["dirty"] = true }
   gui.same_line(8.0 * scale)
   if _tool("out", "zoom_out", "Zoom out") { state["magnify"] = max(0.35, float(state.get("magnify")) * 0.8) state["dirty"] = true }
   gui.same_line(4.0 * scale)
   if gui.button("reset", "Fit", 40.0 * scale) {
      state["yaw"] = 0.55
      state["tilt"] = 0.22
      state["magnify"] = 1.0
      state["dirty"] = true
   }
   gui.same_line(4.0 * scale)
   if _tool("in", "zoom_in", "Zoom in") { state["magnify"] = min(2.5, float(state.get("magnify")) * 1.25) state["dirty"] = true }
   def note = item.get("limited", false) ? "First " : ""
   gui.text_colored(note + to_str(item.get("triangles")) + " triangles    Drag to rotate", "text_dim")
   if pad > 0.0 { gui.unindent() }
}

fn _audio_view(dict s, dict item, f64 scale) {
   def playing = s.get("playing", {})
   def active = playing.len > 0
   def frames = int(item.get("frames"))
   def rate = int(item.get("rate"))
   def elapsed = float(playing.get("cursor", 0)) / float(rate)
   def seconds = float(frames) / float(rate)
   def channels = item.get("channels") == 1 ? "Mono" : "Stereo"
   gui.text_colored(channels + "    " + to_str(rate) + " Hz", "text_dim")
   gui.spacer_px(8.0 * scale)
   def w = gui.remaining_w() - 6.0 * scale
   def h = min(210.0 * scale, max(96.0 * scale, w * 0.32))
   gui.spacer_px(h)
   def rect = gui.last_item_rect()
   def x = float(rect[0])
   def mid = float(rect[1]) + h * 0.5
   def peaks = item.get("peaks")
   def step = w / float(peaks.len)
   def accent = gui.theme_color("accent")
   def passed = gui.theme_color("text")
   def axis = gui.theme_color("border")
   gui.paint_rect(x, mid, w, 1.0, axis)
   def split = int(float(peaks.len) * elapsed / seconds)
   mut i = 0
   while i < peaks.len {
      def amplitude = max(1.0, float(peaks[i]) * h * 0.48)
      gui.paint_rect(x + step * float(i), mid - amplitude, max(1.0, step - 1.0), amplitude * 2.0, i < split ? passed : accent)
      i += 1
   }
   gui.spacer_px(8.0 * scale)
   if gui.button("play", active ? "Stop" : "Play", 86.0 * scale) {
      if active { audio.stop(playing) }
      else {
         s["playing"] = audio.play(item)
         item["audioError"] = s.get("playing").len == 0
      }
   }
   gui.same_line(10.0 * scale)
   gui.text(str.to_fixed(elapsed, 1) + " / " + str.to_fixed(seconds, 1) + " s")
   if item.get("limited", false) { gui.text_colored("Start of track only", "text_dim") }
   if item.get("audioError", false) { gui.text_colored("Cannot open the audio output.", "warn") }
}

fn _font_view(dict p, dict item, f64 scale) {
   def w = min(gui.remaining_w() - 8.0 * scale, 1200.0)
   if w < 1.0 { return }
   gui.text_colored(to_str(item.get("glyphs")) + " glyphs", "text_dim")
   gui.spacer_px(8.0 * scale)
   gui.image("specimen", p.get("texture"), w, w * 0.75, gui.theme_color("text"))
}

fn _preview_pane(dict s, f64 x, f64 y, f64 w, f64 h) {
   def tab = panes.current(s, int(s.get("active")))
   def row = finder.selected(tab)
   def p = s.get("preview")
   def scale = gui.scale()
   def single = row.len > 0 && sel.mark_count(tab) == 1
   def file = single ? row[1] : ""
   if file == "" {
      if p.get("active") { preview.cancel(p) }
   } elif !p.get("active") || p.get("file") != file {
      p["inline"] = true
      p["new"] = true
      p["demo"] = false
      preview.request(p, file, false, 0, row[3])
   }
   if !gui.window_visible("previewPane") { gui.show_window("previewPane", true) }
   if !gui.begin_window("previewPane", "", x, y, w, h, fixed) { return }
   if _tool("hide", "close", "Hide preview   F4") { s["peek"] = false }
   gui.same_line(6.0 * scale)
   gui.text(single ? row[0] : "Preview")
   if single { gui.tooltip(file) }
   gui.separator()
   def item = p.get("result")
   def kind = item.get("kind", "")
   if !single { gui.text_colored("Select one item to preview", "text_dim") }
   elif item.len == 0 { gui.text_colored("Loading…", "text_dim") }
   elif item.contains("error") { gui.text_colored(item.get("error"), "warn") }
   elif kind == "Image" {
      def iw = float(item.get("width"))
      def ih = float(item.get("height"))
      def fit = min(gui.remaining_w() / iw, max(1.0, gui.remaining_h(68.0 * scale)) / ih)
      def margin = (gui.remaining_w() - iw * fit) * 0.5
      if margin > 0.0 { gui.indent(margin) }
      gui.image("picture", p.get("texture"), iw * fit, ih * fit)
      if margin > 0.0 { gui.unindent() }
      gui.text_colored(to_str(item.get("width")) + " × " + to_str(item.get("height")), "text_dim")
      if gui.button("inspect", "Open with effects", 182.0 * scale) { _open(s, tab) }
   } else {
      if p.get("reset", false) {
         gui.scroll_area_ensure_visible("peekRows", 0.0, 1.0, gui.remaining_h())
         p["reset"] = false
      }
      gui.begin_scroll_area("peekRows", 0.0, gui.remaining_h())
      if kind == "Properties" { _property_view(s, item, scale) }
      elif kind == "Model" { _model_view(s, item, scale) }
      elif kind == "Audio" { _audio_view(s, item, scale) }
      elif kind == "Font" { _font_view(p, item, scale) }
      elif kind == "Hex" { _hex_view(item, gui.remaining_w(), scale) }
      else { _line_view(item.get("lines", []), 20.0 * scale, item.get("runs", []), int(s.get("body"))) }
      gui.end_scroll_area()
   }
   gui.end_window()
}

fn _quick_look(dict s, dict item, f64 y, f64 sw, f64 h) {
   def p = s.get("preview")
   def scale = gui.scale()
   def kind = item.get("kind", "")
   def picture = _picture(item)
   def height = picture ? 47.0 * scale : h
   def id = "quick"
   if !gui.window_visible(id) { gui.show_window(id, true) }
   if !picture || !effects.panel_visible() { _hide("fx_panel") }
   gui.apply_window_rect(id, [0.0, y, sw, height])
   if !gui.begin_window(id, "", 0.0, y, sw, height, fixed) { return }
   if _tool("dismiss", "close", "Close preview   Space or Esc") {
      _dismiss(s)
      gui.end_window()
      return
   }
   gui.same_line(8.0 * scale)
   if item.contains("bytes") {
      def label = match kind {
         "Archive" -> "Contents"
         "Font" -> "Specimen"
         "Model" -> "Model"
         "Audio" -> "Audio"
         _ -> "Text"
      }
      def modes = kind == "Image" ? ["Image", "ASCII", "Hex"] : [label, "Hex"]
      if kind != "Hex" {
         def choice = gui.tab_strip("format", modes, int(item.get("mode", 0)), min(216.0 * scale, sw * 0.48), 28.0 * scale)
         item["mode"] = choice
         gui.same_line(8.0 * scale)
      }
   }
   def mode = int(item.get("mode", 0))
   def hex = kind == "Hex" || (kind == "Image" ? mode == 2 : mode == 1)
   if picture && sw > 290.0 * scale {
      if gui.button("effects", effects.panel_visible() ? "Hide effects" : "Show effects", 126.0 * scale) { effects.toggle_panel() }
      gui.same_line(8.0 * scale)
   }
   if picture && !p.get("demo") && sw > 590.0 * scale {
      if _tool("smaller", "zoom_out", "Zoom out") { p["zoom"] = max(0.125, float(p.get("zoom")) * 0.75) }
      gui.same_line(3.0 * scale)
      if gui.button("fit", "Fit", 54.0 * scale) { p["zoom"] = 1.0 }
      gui.same_line(3.0 * scale)
      if _tool("larger", "zoom_in", "Zoom in") { p["zoom"] = min(4.0, float(p.get("zoom")) / 0.75) }
      gui.same_line(12.0 * scale)
   }
   def file = p.get("file")
   if kind == "Hex" {
      def offset = int(item.get("offset", 0))
      if offset > 0 {
         if gui.button("prev", "Previous", 90.0 * scale) { preview.request(p, file, true, offset - 4096) p["reset"] = true }
         gui.same_line(5.0 * scale)
      }
      if item.get("limited", false) {
         if gui.button("next", "Next", 62.0 * scale) { preview.request(p, file, true, offset + 4096) p["reset"] = true }
         gui.same_line(8.0 * scale)
      }
      gui.text(path.basename(file) + "    Hex    0x" + str.to_hex(offset, 8) + "    " + to_str(item.get("bytes").len) + " bytes")
   } elif sw > 646.0 * scale || kind != "Image" {
      gui.text(path.basename(file) + (hex ? "    Hex preview" : (item.get("limited", false) ? "    Partial preview" : "")))
   }
   if picture {
      gui.end_window()
      effects.controls(p, y + height, sw, h - height)
      return
   }
   gui.separator()
   if item.len == 0 {
      gui.text_colored(p.get("checksum", false) ? "Calculating SHA-256…   Esc to cancel" : "Loading preview…", "text_dim")
   }
   elif item.contains("error") { gui.text_colored(item.get("error"), "warn") }
   else {
      def area = "content" + to_str(mode)
      if p.get("reset", false) {
         gui.scroll_area_ensure_visible(area, 0.0, 1.0, gui.remaining_h())
         p["reset"] = false
      }
      gui.begin_scroll_area(area, 0.0, gui.remaining_h())
      if hex { _hex_view(item, gui.remaining_w(), scale) }
      elif kind == "Model" { _model_view(s, item, scale) }
      elif kind == "Audio" { _audio_view(s, item, scale) }
      elif kind == "Font" { _font_view(p, item, scale) }
      elif kind == "Image" { _ascii_view(item, scale) }
      elif kind == "Properties" { _property_view(s, item, scale) }
      else { _line_view(item.get("lines", []), 20.0 * scale, item.get("runs", []), int(s.get("body"))) }
      gui.end_scroll_area()
   }
   gui.end_window()
}

fn _hide(str id) {
   if gui.window_visible(id) { gui.show_window(id, false) }
}

fn draw_navigation(dict s,f64 sw) {
   "Draws Manager views and shared folder actions."
   def f64 scale=gui.scale()
   def f64 bar=48.0*scale
   def bool wide=sw>=740.0*scale
   def int page=int(s.get("page",0))
   def dict p=s.get("preview",{})
   if !gui.window_visible("navigation") { gui.show_window("navigation", true) }
   if gui.begin_window("navigation", "", 0.0, 0.0, sw, bar, fixed) {
      def room = gui.remaining_w()
      def reserve = !wide ? 0.0 : (sw > 960.0 * scale ? 346.0 : sw >= 880.0 * scale ? 270.0 : 130.0)
      def width = min(680.0 * scale, room - reserve * scale)
      def style = width < 635.0 * scale ? compact_style : page_style
      def next = gui.tab_strip("views", pages, page, width, 32.0 * scale, style)
      if next != page {
         if page == 4 { tasks.system_suspend() }
         s["page"] = next
         s.get("frames")["sample"] = 0
         gui.close_all_popups()
      }
      if next == 0 && wide && !_quick(p) {
         gui.same_line(12.0 * scale)
         if gui.button("split", s.get("dual") ? "Single   F3" : "Split   F3", 110.0 * scale, 30.0 * scale) {
            panes.split_view(s)
         }
         if !s.get("dual") && sw >= 880.0 * scale {
            gui.same_line(8.0 * scale)
            if gui.button("previewPane", s.get("peek", false) ? "Hide preview" : "Preview   F4", 132.0 * scale) {
               s["peek"] = !s.get("peek", false)
            }
         }
         if s.get("dual") && ops.supported() && sw > 960.0 * scale {
            gui.same_line(10.0 * scale)
            if gui.button("copy", "Copy   F5", 102.0 * scale, 30.0 * scale) { _transfer(s, false) }
            gui.same_line(4.0 * scale)
            if gui.button("move", "Move   F6", 102.0 * scale, 30.0 * scale) { _transfer(s, true) }
         }
      }
      gui.end_window()
   }
}

fn draw(dict s, any win, f64 sw, f64 sh, int fps, int body, int small) {
   def scale = gui.scale()
   s["win"] = win
   s["body"] = body
   s["ctrl"] = window.key_down(win, key.KEY_LEFT_CONTROL) || window.key_down(win, key.KEY_RIGHT_CONTROL)
   s["shift"] = window.key_down(win, key.KEY_LEFT_SHIFT) || window.key_down(win, key.KEY_RIGHT_SHIFT)
   s["alt"] = window.key_down(win, key.KEY_LEFT_ALT) || window.key_down(win, key.KEY_RIGHT_ALT)
   if gui.drag_active("manager-files") {
      def drag = s.get("drag")
      if !drag.get("hover") { drag["target"] = "" }
      drag["hover"] = false
      _feedback(s, drag)
      drag["trash"] = false
   } elif s.get("drag", {}).len > 0 { s["drag"] = {} }
   s["pressed"] = gui.mouse_down() && !s.get("down", false)
   s["down"] = gui.mouse_down()
   s["popup"] = gui.any_popup_open()
   _poll(s)
   actions.poll(s)
   if s.get("deferred") { scans.poll(s) }
   def p = s.get("preview")
   def item = p.get("result")
   def bar = 48.0 * scale
   def gap = 3.0 * scale
   def wide = sw >= 740.0 * scale
   if actions.reviewing(s) {
      _hide("navigation")
      _hide("pane0")
      _hide("pane1")
      _hide("transfer")
      _hide("places")
      _hide("folders")
      _hide("previewPane")
      actions.draw_review(s, 0.0, sw, sh, fixed)
      return
   }
   draw_navigation(s,sw)
   def current = int(s.get("page"))
   def show_peek = current == 0 && !s.get("dual") && !_quick(p) && s.get("peek", false) && wide && s.get("deferred")
   if !show_peek {
      _hide("previewPane")
      if p.get("inline", false) && p.get("active") { preview.cancel(p) }
   }
   if current != 0 || _quick(p) {
      _hide("pane0")
      _hide("pane1")
      _hide("places")
      _hide("folders")
   }
   if current != 0 {
      _hide("transfer")
      _hide("quick")
      _hide("fx_panel")
   }
   if current == 0 || current > 3 { _hide("diagnostics") }
   def y = bar + gap
   def h = sh - y - (s.get("page") == 0 ? _banner(s, sw, sh) : 0.0)
   if h <= 0.0 { return }
   if s.get("page") == 4 {
      #linux {
         tasks.system_draw(y, sw, sh, body, small)
      } #else {
         if gui.begin_window("system", "", 0.0, y, sw, h, fixed) {
            gui.text("System monitoring requires Linux.")
            gui.end_window()
         }
      } #endif
      return
   }
   if s.get("page") != 0 {
      if !gui.window_visible("diagnostics") { gui.show_window("diagnostics", true) }
      if gui.begin_window("diagnostics", "", 0.0, y, sw, h, fixed) {
         frames.draw(s.get("frames"), win, s.get("page"), fps, sw, sh)
         gui.end_window()
      }
      return
   }
   if _quick(p) { _quick_look(s, item, y, sw, h) return }
   def dual = wide && s.get("dual")
   def places = sw > (dual || show_peek ? 940.0 : 630.0) * scale
   def sidebar = places ? 198.0 * scale : 0.0
   if !dual { _hide(s.get("active") == 0 ? "pane1" : "pane0") }
   if !places { _hide("places") _hide("folders") }
   if places {
      def top = min(h, max(180.0 * scale, float(int(h * 0.45))))
      _places(s, y, sidebar - gap, top)
      if h - top > 88.0 * scale { _folders(s, y + top + gap, sidebar - gap, h - top - gap) }
   }
   def peek_w = show_peek ? min(480.0 * scale, float(int(sw * 0.34))) : 0.0
   def pane_w = dual ? float(int((sw - sidebar - gap) * 0.5)) : sw - sidebar - (show_peek ? peek_w + gap : 0.0)
   ;; Use the last displayed geometry, including compact single-pane fallback.
   s["paneTop"]=y
   s["paneBottom"]=y+h
   s["paneLeft"]=sidebar
   s["paneSplit"]=dual ? sidebar+pane_w+gap : 0.0
   s["paneRight"]=dual ? sw : sidebar+pane_w
   _pane(s, dual ? 0 : s.get("active"), sidebar, y, pane_w, h)
   if dual { _pane(s, 1, sidebar + pane_w + gap, y, pane_w, h) }
   elif show_peek && !_quick(p) { _preview_pane(s, sw - peek_w, y, peek_w, h) }
}
