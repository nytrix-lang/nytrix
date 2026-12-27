;; Constant pressure audit for Ny sources. References include comments and
;; strings, matching the formatter's whole-word source count.
module core.comp.tools.fmt.constants(classify)
use core
use core.str as str

fn _word(int c) bool { c == 95 || str.ascii_is_alnum(c) }

fn _skip(str s, int i, int end) int {
   while i < end && (load8(s,i) == 32 || load8(s,i) == 9) { i += 1 }
   i
}

fn _name(str s, int start, int end) str {
   mut i = _skip(s,start,end)
   if i+4 >= end || str._substr(s,i,i+3) != "def" { return "" }
   def first = _skip(s,i+3,end)
   if first == i+3 || first >= end || str.ascii_is_digit(load8(s,first)) { return "" }
   i = first
   mut upper = false
   while i < end && _word(load8(s,i)) {
      def c = load8(s,i)
      if c >= 97 && c <= 122 { return "" }
      if str.ascii_is_upper(c) { upper = true }
      i += 1
   }
   def eq = _skip(s,i,end)
   if !upper || i-first > 127 || eq == end || load8(s,eq) != 61 { return "" }
   str._substr(s,first,i)
}

fn _api(str name) bool {
   for prefix in ["KEY_","VK_","WM_","XK_","WL_","XDG_","XI_","RR_","SM_","SW_",
      "WS_","CS_","PM_","KF_","RID_","RIDEV_","RIM_","XBUTTON","IDC_","IDI_",
      "ICON_","GWL_","GCLP_","DWM_","MAPVK_","DM_","CDS_","DISP_","MDT_",
      "CF_","CP_","HWND_"] {
      if str.startswith(name,prefix) { return true }
   }
   false
}

fn _depth(str s, int i, int end, int depth) int {
   mut q = 0
   while i < end {
      def c = load8(s,i)
      i += 1
      if q != 0 {
         if c == 92 { i += 1 }
         elif c == q { q = 0 }
      } elif c == 59 { break }
      elif c == 34 || c == 39 { q = c }
      elif c == 123 { depth += 1 }
      elif c == 125 { depth -= 1 }
   }
   max(0,depth)
}

fn _used(str s, str name) bool {
   mut i = 0
   mut found = false
   while i < s.len {
      def pos = str.find_from(s,name,i)
      if pos < 0 { break }
      i = pos+name.len
      if (pos == 0 || !_word(load8(s,pos-1))) && (i == s.len || !_word(load8(s,i))) {
         if found { return true }
         found = true
      }
   }
   false
}

fn classify(str source) str {
   "One byte per line. U and K mark dead declarations, B marks live button constants."
   mut depth = 0
   mut start = 0
   mut result = str.Builder(256)
   while start < source.len {
      mut end = start
      while end < source.len && load8(source,end) != 10 { end += 1 }
      def name = depth == 0 ? _name(source,start,end) : ""
      mut mark = 45
      if name == "" || !_api(name) {
         if name != "" {
            def key = str.startswith(name,"BUTTON")
            if !_used(source,name) { mark = key ? 75 : 85 }
            elif key { mark = 66 }
         }
         depth = _depth(source,start,end,depth)
      }
      result = str.builder_append_byte(result,mark)
      start = end+1
   }
   def text = str.builder_to_str(result)
   str.builder_free(result)
   text
}
