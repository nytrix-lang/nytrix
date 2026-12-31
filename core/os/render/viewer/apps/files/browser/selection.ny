;; Selection belongs to one folder tab and one ordering of its filtered rows.
module core.os.render.viewer.apps.files.browser.selection(clear_marks, visible, choose, all_rows, invert, selected_rows, navigate, rectangle, mark_count)
use core
use core.math (min, max)
use core.os.render.viewer.apps.files.browser.finder as finder
use core.os.render.window.consts as key

fn clear_marks(dict tab) {
   tab["marks"] = {}
   tab["anchor"] = -1
   tab["selected"] = ""
   tab["lastPath"] = ""
   tab["marquee"] = []
}

fn visible(dict tab, str query, bool hidden, bool desc) list {
   if tab.get("dirty", true) || tab.get("query") != query || tab.get("hidden") != hidden ||
   tab.get("descending") != desc { clear_marks(tab) }
   finder.visible(tab, query, false, hidden, desc)
}

fn mark_count(dict tab) int { tab.get("marks", {}).len }

fn _focus(dict tab, dict marks, int lead) {
   tab["marks"] = marks
   if marks.len == 0 { tab["selected"] = "" return }
   if marks.contains(to_str(lead)) { _ = finder.select_row(tab, lead) }
   else { _ = finder.select_row(tab, int(dict_values(marks)[0])) }
}

fn choose(dict tab, int index, bool toggle=false, bool extend=false) {
   def rows = tab.get("filtered", [])
   if index < 0 || index >= rows.len { return }
   mut marks = {}
   if toggle { marks = tab.get("marks", {}) }
   def anchor = int(tab.get("anchor", -1))
   if extend && anchor >= 0 && anchor < rows.len {
      mut i = min(index, anchor)
      def last = max(index, anchor)
      while i <= last { marks[to_str(i)] = i i += 1 }
   } else {
      tab["anchor"] = index
      if toggle && marks.contains(to_str(index)) { marks = marks.delete(to_str(index)) }
      else { marks[to_str(index)] = index }
   }
   _focus(tab, marks, index)
}

fn all_rows(dict tab) {
   def rows = tab.get("filtered", [])
   if rows.len == 0 { clear_marks(tab) return }
   tab["anchor"] = 0
   choose(tab, rows.len - 1, false, true)
}

fn invert(dict tab) {
   def rows=tab.get("filtered",[])
   def old=tab.get("marks",{})
   mut marks={}
   mut lead=-1
   for i in range(rows.len) {
      if !old.contains(to_str(i)) { marks[to_str(i)]=i lead=i }
   }
   tab["anchor"]=lead
   _focus(tab,marks,lead)
   tab["reveal"]=true
}

fn selected_rows(dict tab) list {
   "Snapshot selected rows in display order for commands that outlive navigation."
   def rows = tab.get("filtered", [])
   def marks = tab.get("marks", {})
   mut result = []
   for i in sort(dict_values(marks)) {
      if i >= 0 && i < rows.len { result = result.append(rows[i]) }
   }
   result
}

fn navigate(dict tab, int k, bool shift) bool {
   def rows = tab.get("filtered", [])
   def cols = max(1, int(tab.get("columns", 1)))
   def page = cols * max(1, int(tab.get("pageRows", 1)))
   def current = finder.selected(tab).len == 0 ? -1 : int(tab.get("index"))
   mut index = current
   if k == key.KEY_HOME { index = 0 }
   elif k == key.KEY_END { index = rows.len - 1 }
   elif k == key.KEY_LEFT && cols > 1 { index -= 1 }
   elif k == key.KEY_RIGHT && cols > 1 { index += 1 }
   elif k == key.KEY_UP { index -= cols }
   elif k == key.KEY_DOWN { index += cols }
   elif k == key.KEY_PAGE_UP { index -= page }
   elif k == key.KEY_PAGE_DOWN { index += page }
   else { return false }
   if rows.len == 0 { return true }
   if current < 0 && k != key.KEY_END { index = 0 }
   choose(tab, max(0, min(rows.len - 1, index)), false, shift)
   tab["reveal"] = true
   tab["lastPath"] = ""
   true
}

fn rectangle(dict tab, int columns, f64 pitch, f64 step, f64 width, f64 height,
   f64 x0, f64 y0, f64 x1, f64 y1) {
   "Coordinates are relative to the scrolled content. Exclude gaps between tiles."
   def rows = tab.get("filtered", [])
   if columns < 1 || pitch <= 0.0 || step <= 0.0 || rows.len == 0 { return }
   def left = max(0.0, min(x0, x1))
   def top = max(0.0, min(y0, y1))
   def right = max(x0, x1)
   def bottom = max(y0, y1)
   def first = int(left / pitch)
   mut r = int(top / step)
   mut marks = {}
   mut lead = -1
   while r * columns < rows.len && float(r) * step <= bottom {
      if float(r) * step + height > top {
         mut col = first
         while col < columns && float(col) * pitch <= right {
            def index = r * columns + col
            if index < rows.len && float(col) * pitch + width > left {
               marks[to_str(index)] = index
               lead = index
            }
            col += 1
         }
      }
      r += 1
   }
   tab["anchor"] = lead
   _focus(tab, marks, lead)
}
