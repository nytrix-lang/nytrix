;; Manager rename review, Trash and session history. One filesystem job at a time.
module core.os.render.viewer.apps.files.ops.actions(busy, review, reviewing, cancel_review, apply_review, rename_one, submit, history, poll, close, draw_review, begin_mutation, finish_mutation)
use core
use core.math (max, min)
use core.os (ticks)
use core.os.path as path
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render as gfx
use core.os.render.viewer.apps.files.ops.changes as changes
use core.os.render.viewer.apps.files.browser.panes as panes
use core.os.render.viewer.apps.files.browser.tree as tree
use core.os.render.viewer.apps.files.browser.selection as sel
use core.os.render.viewer.apps.editor.project.files as editor_files

fn busy(dict s) bool { s.get("editJob", {}).len > 0 }

fn reviewing(dict s) bool { s.get("review", {}).len > 0 }

fn _note(dict s, str message, bool error=false) {
   s["notice"] = message
   s["dismiss"] = error ? 0 : ticks() + 3500000000
}

fn _available(dict s) bool {
   if busy(s) || s.get("queue").len > 0 { return false }
   true
}

fn begin_mutation(dict s) {
   if s.get("sidebar",false) && editor_files.supported() && is_dict(s.get("editorState")) && !is_dict(s.get("editorBefore")) {
      s["editorBefore"]=editor_files.snapshot(s.get("editorState"))
   }
}

fn finish_mutation(dict s) {
   s["changeSerial"]=int(s.get("changeSerial",0))+1
}

fn submit(dict s, str action, list rows, list pairs=[], str direction="") bool {
   if !_available(s) { return false }
   def batch = changes.recall(s, direction)
   if direction != "" && batch.len == 0 { _note(s, "Nothing to " + direction + ".") return false }
   if direction == "" && rows.len == 0 { _note(s, "Select items first.") return false }
   begin_mutation(s)
   def job = changes.launch(action, rows, pairs, batch)
   if job.len == 0 { finish_mutation(s) _note(s, "Cannot start this operation.", true) return false }
   s["editJob"] = job
   s["direction"] = direction
   s["notice"] = "Updating files…"
   s["dismiss"] = 0
   gui.clear_focus()
   true
}

fn history(dict s, bool redo) {
   _ = submit(s, "", [], [], redo ? "redo" : "undo")
}

fn poll(dict s) {
   if !busy(s) { return }
   def batch = changes.poll(s.get("editJob"))
   if batch.len == 0 { return }
   s["editJob"] = {}
   finish_mutation(s)
   if batch.contains("error") {
      _note(s, batch.get("error"), true)
      return
   }
   def direction = s.get("direction")
   changes.remember(s, batch, direction)
   mut dirs = {}
   def steps = batch.get("steps")
   for step in steps {
      def from = path.dirname(step[0])
      def dest = path.dirname(step[1])
      dirs[from] = from
      dirs[dest] = dest
   }
   for dir in dict_values(dirs) {
      panes.refresh_folder(s, dir)
      tree.invalidate(s.get("tree"), dir)
   }
   def action = batch.get("action")
   mut msg = action == "trash" ? "Moved to Trash" : (action == "restore" ? "Restored" : "Renamed")
   if direction != "" { msg = direction == "undo" ? "Undone" : "Redone" }
   _note(s, msg + "    " + to_str(steps.len) + (steps.len == 1 ? " item" : " items"))
}

fn close(dict s) {
   if busy(s) { changes.close(s.get("editJob")) s["editJob"] = {} }
}

fn rename_one(dict s, dict tab, str name) bool {
   def rows = sel.selected_rows(tab)
   if rows.len != 1 { return false }
   submit(s, "rename", rows, [[rows[0][0], name, ""]])
}

fn _update(dict review, str spec) {
   review["draft"] = spec
   review["preview"] = changes.names(review.get("rows"), spec, review.get("taken"), review)
}

fn review(dict s, dict tab) {
   if !_available(s) { return }
   def rows = sel.selected_rows(tab)
   if rows.len < 2 { return }
   mut taken = {}
   for group in tab.get("groups") {
      for row in group { taken[row[0]] = true }
   }
   def review = {"rows":rows, "taken":taken, "focus":true, "mode":0, "upper":false, "offset":0, "replacement":"", "draft":"", "preview":{}}
   _update(review, "{name}-{nnn}{ext}")
   s["review"] = review
   s["notice"] = ""
   gui.clear_focus()
}

fn cancel_review(dict s) {
   s["review"] = {}
   gui.show_window("batchRename", false)
   gui.clear_focus()
}

fn apply_review(dict s) {
   def r = s.get("review")
   def p = r.get("preview")
   if p.get("error") != "" { return }
   if submit(s, "rename", r.get("rows"), p.get("pairs")) { cancel_review(s) }
}

fn _column(f64 x, f64 y, f64 w, f64 h, str text, str tone) {
   gui.push_clip_rect(x, y, w, h)
   gui.paint_text(x, y, text, gui.theme_color(tone))
   gui.pop_clip_rect()
}

fn _controls(dict r, f64 w, f64 scale) {
   def mode = int(r.get("mode", 0))
   def next = gui.combo_box("renameMode","",["Pattern / numbering","Insert text","Change case","Regular expression","Find and replace","Remove characters","Change extension"],mode,min(320.0*scale,w),7)
   mut changed = next != mode
   if changed {
      r["mode"] = next
      r["draft"] = next == 0 ? "{name}-{nnn}{ext}" : ""
      r["replacement"]=""
      r["focus"] = true
      gui.clear_focus()
   }
   gui.spacer_px(8.0 * scale)
   def draft = r.get("draft")
   mut spec = draft
   if next == 2 {
      def upper = gui.tab_strip("case", ["Lowercase", "Uppercase"], r.get("upper", false) ? 1 : 0, w, 28.0 * scale) == 1
      if upper != r.get("upper", false) { r["upper"] = upper changed = true }
   } elif next==5 {
      def half=max(1.0,(w-8.0*scale)*0.5)
      def start=gui.slider_int("offset","Start",int(r.get("offset",0)),0,128,half)
      gui.same_line(8.0*scale)
      def count=gui.slider_int("removeCount","Characters",int(r.get("removeCount",1)),1,128,half)
      if start!=int(r.get("offset",0)) || count!=int(r.get("removeCount",1)) {
         r["offset"]=start r["removeCount"]=count changed=true
      }
   } else {
      def hint = next == 0 ? "Rename pattern" : (next == 1 ? "Text to insert" : (next==6 ? "New extension (empty removes it)" : "Find text or expression"))
      def left = next == 0 || next==6 ? w : (w - 8.0 * scale) * 0.5
      spec = gui.input_text("pattern" + to_str(next), "", draft, hint, left)
      if r.get("focus") { gui.request_focus(gui.last_item_id()) r["focus"] = false }
      if next == 1 {
         gui.same_line(8.0 * scale)
         def offset = gui.slider_int("offset", "Position", int(r.get("offset", 0)), 0, 64, left)
         if offset != r.get("offset", 0) { r["offset"] = offset changed = true }
      } elif next == 3 || next==4 {
         gui.same_line(8.0 * scale)
         def replacement = gui.input_text("replace", "", r.get("replacement", ""), "Replace with", left)
         if replacement != r.get("replacement", "") { r["replacement"] = replacement changed = true }
      }
   }
   if next==0 {
      def half=max(1.0,(w-8.0*scale)*0.5)
      def first=gui.slider_int("sequenceStart","Start",int(r.get("start",1)),0,999,half)
      gui.same_line(8.0*scale)
      def step=gui.slider_int("sequenceStep","Step",int(r.get("step",1)),1,100,half)
      if first!=int(r.get("start",1)) || step!=int(r.get("step",1)) { r["start"]=first r["step"]=step changed=true }
   }
   if changed || spec != draft { _update(r, spec) }
}

fn draw_review(dict s, f64 y, f64 w, f64 h, dict fixed,f64 x=0.0) {
   def r = s.get("review")
   def scale = gui.scale()
   if !gui.window_visible("batchRename") { gui.show_window("batchRename", true) }
   gui.apply_window_rect("batchRename", [x, y, w, h])
   if !gui.begin_window("batchRename", "", x, y, w, h, fixed) { return }
   gui.text_colored("Rename selected items", "accent")
   gui.spacer_px(4.0 * scale)
   def stacked = w < 580.0 * scale
   _controls(r, gui.remaining_w() - (stacked ? 0.0 : 208.0 * scale), scale)
   def p = r.get("preview")
   def issue = p.get("error")
   if !stacked { gui.same_line(8.0 * scale) }
   gui.begin_disabled(issue != "")
   def accept = gui.button("apply", issue == "" ? "Rename " + to_str(p.get("count")) : "Rename", 112.0 * scale)
   gui.end_disabled()
   gui.same_line(6.0 * scale)
   def cancel = gui.button("cancel", "Cancel", 76.0 * scale)
   gui.spacer_px(4.0 * scale)
   if issue != "" { gui.text_colored(issue, "warn") }
   elif r.get("mode", 0) == 1 { gui.text_colored("Insert before character position. Zero adds a prefix.", "text_dim") }
   elif r.get("mode", 0) == 2 { gui.text_colored("Change A–Z only. Keep the extension.", "text_dim") }
   elif r.get("mode", 0) == 3 { gui.text_colored("Replace the first match in each stem. Use \\1 for group 1.", "text_dim") }
   elif int(r.get("mode",0))==4 { gui.text_colored("Replace every literal match in the filename stem.", "text_dim") }
   elif int(r.get("mode",0))==5 { gui.text_colored("Remove a character range from the stem; preserve the extension.", "text_dim") }
   elif int(r.get("mode",0))==6 { gui.text_colored("Replace or remove extensions. Folders stay unchanged.", "text_dim") }
   else { gui.text_colored("{name}   {nnn}   {ext}   {date} (modified, UTC)", "text_dim") }
   gui.spacer_px(6.0 * scale)
   gui.separator()
   gui.spacer_px(6.0 * scale)
   def width = float(int((gui.remaining_w() - 20.0 * scale) * 0.5))
   ;; Both Manager fonts are monospaced. Cache fitted labels separately from
   ;; the full paths used by the worker and discard them on edit or zoom.
   def font = int(s.get("body"))
   if r.get("font", -1) != font || r.get("width", -1.0) != width || r.get("scale", 0.0) != scale {
      def m = gfx.measure_text(font, "0000000000")
      def advance = max(1.0, float(m[0]) / 10.0)
      r["budget"] = max(1, int((width - 18.0 * scale) / advance))
      r["font"] = font
      r["scale"] = scale
      r["width"] = width
      p["labels"] = {}
   }
   if !p.contains("labels") { p["labels"] = {} }
   def labels = p.get("labels")
   def pitch = 26.0 * scale
   gui.spacer_px(pitch)
   def head = gui.last_item_rect()
   _column(float(head[0]) + 8.0 * scale, float(head[1]), width, pitch, "Current name", "text_dim")
   _column(float(head[0]) + 8.0 * scale + width, float(head[1]), width, pitch, "New name", "accent")
   gui.begin_scroll_area("names", 0.0, gui.remaining_h())
   def pairs = p.get("pairs")
   def skip = int(gui.scroll_area_scroll_y() / pitch)
   def end = min(pairs.len, skip + int(gui.scroll_area_visible_h() / pitch) + 2)
   gui.spacer_px(float(pairs.len) * pitch)
   def rect = gui.last_item_rect()
   mut i = skip
   while i < end {
      def yy = float(rect[1]) + float(i) * pitch
      def pair = pairs[i]
      def ok = pair[2] == ""
      def key = to_str(i)
      if !labels.contains(key) {
         def budget = int(r.get("budget"))
         def next = ok ? pair[1] : pair[2] + "   " + pair[1]
         labels[key] = [changes.compact_name(pair[0], budget), changes.compact_name(next, budget)]
      }
      def names = labels.get(key)
      _column(float(rect[0]), yy, width - 8.0 * scale, pitch, names[0], "text")
      _column(float(rect[0]) + width, yy, width, pitch, names[1], ok ? "accent" : "warn")
      i += 1
   }
   gui.end_scroll_area()
   gui.end_window()
   if cancel { cancel_review(s) }
   elif accept { apply_review(s) }
}
