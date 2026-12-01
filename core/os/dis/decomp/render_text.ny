;; Keywords: decompiler pseudocode rendering tokens renames text
;; Quote-aware token replacement and symbol normalization for rendered Ny text.
;; References:
;; - core.os.dis.decomp
module core.os.dis.decomp.render_text *
use core
use core.str as str
use core.os.dis.decomp.annotations (_safe_name)
use core.os.dis.decomp.symbols (_symbol_is_name_char)

fn _clean_token_char(int c) bool { str.ascii_is_alnum(c) || c == 95 }

;; Return the first byte after a quoted literal or rendered comment.
;; A normal code byte returns its own index.
fn _clean_noncode_end(str text, int start) int {
   def ch = load8(text, start)
   def next = start + 1 < text.len ? load8(text, start + 1) : 0
   mut i = start + 1
   if ch == 34 || ch == 39 {
      while i < text.len {
         def c = load8(text, i)
         i += 1
         if c == 92 && i < text.len { i += 1 }
         elif c == ch { break }
      }
      return i
   }
   if ch == 59 || (ch == 47 && next == 47) {
      while i < text.len && load8(text, i) != 10 { i += 1 }
      return i
   }
   if ch == 47 && next == 42 {
      i += 1
      while i + 1 < text.len {
         if load8(text, i) == 42 && load8(text, i + 1) == 47 { return i + 2 }
         i += 1
      }
      return text.len
   }
   start
}

fn _clean_replace_token(str text, str needle, str repl) str {
   _clean_replace_token_code(text, needle, repl)
}

fn _clean_replace_token_code(str text, str needle, str repl) str {
   if needle.len == 0 || text.len < needle.len { return text }
   mut b = str.Builder(text.len + repl.len)
   mut i = 0
   while i < text.len {
      def end = _clean_noncode_end(text, i)
      if end > i {
         b = str.builder_append(b, slice(text, i, end, 1))
         i = end
         continue
      }
      if i + needle.len <= text.len && slice(text, i, i + needle.len, 1) == needle {
         def before_ok = i == 0 || !_clean_token_char(load8(text, i - 1))
         def after_ok = i + needle.len >= text.len || !_clean_token_char(load8(text, i + needle.len))
         if before_ok && after_ok {
            b = str.builder_append(b, repl)
            i += needle.len
            continue
         }
      }
      b = str.builder_append(b, slice(text, i, i + 1, 1))
      i += 1
   }
   def out = str.builder_to_str(b)
   str.builder_free(b)
   out
}

fn _clean_apply_render_renames(str text, any renames0) str {
   if !is_dict(renames0) || renames0.len == 0 { return text }
   mut b = str.Builder(text.len)
   mut i = 0
   while i < text.len {
      def end = _clean_noncode_end(text, i)
      if end > i {
         b = str.builder_append(b, slice(text, i, end, 1))
         i = end
         continue
      }
      if _clean_token_char(load8(text, i)) {
         def start = i
         while i < text.len && _clean_token_char(load8(text, i)) { i += 1 }
         def old = slice(text, start, i, 1)
         def fresh = str.startswith(old, "local_") ? _safe_name(to_str(renames0.get(old, "")), "") : ""
         b = str.builder_append(b, fresh.len > 0 ? fresh : old)
         continue
      }
      b = str.builder_append(b, slice(text, i, i + 1, 1))
      i += 1
   }
   def out = str.builder_to_str(b)
   str.builder_free(b)
   out
}

fn _clean_normalize_rip_relative_data_symbols(str text) str {
   if str.find(text, "[rip]") < 0 { return text }
   mut b = str.Builder(text.len)
   mut changed = false
   mut i = 0
   while i < text.len {
      def end = _clean_noncode_end(text, i)
      if end > i {
         b = str.builder_append(b, slice(text, i, end, 1))
         i = end
         continue
      }
      def boundary = i == 0 || !_symbol_is_name_char(load8(text, i - 1))
      def is_data = i + 5 <= text.len && slice(text, i, i + 5, 1) == "data_"
      def is_string = i + 4 <= text.len && slice(text, i, i + 4, 1) == "str_"
      if boundary && (is_data || is_string) {
         def start = i
         while i < text.len && _symbol_is_name_char(load8(text, i)) { i += 1 }
         def name = slice(text, start, i, 1)
         if i + 5 <= text.len && slice(text, i, i + 5, 1) == "[rip]" {
            b = str.builder_append(b, name)
            i += 5
            changed = true
            continue
         }
         b = str.builder_append(b, name)
         continue
      }
      b = str.builder_append(b, slice(text, i, i + 1, 1))
      i += 1
   }
   def out = str.builder_to_str(b)
   str.builder_free(b)
   changed ? out : text
}

#main {
   assert(_clean_replace_token("rax + rax1", "rax", "value") == "value + rax1", "token boundary")
   assert(_clean_replace_token_code("rax + \"rax\"", "rax", "value") == "value + \"rax\"", "quoted token")
   assert(_clean_replace_token_code("rax ; rax\nrax /* rax */ + rax // rax\n'rax'", "rax", "value") == "value ; rax\nvalue /* rax */ + value // rax\n'rax'", "comment and character literal preservation")
   assert(_clean_replace_token_code("\"escaped \\\" rax\" + rax", "rax", "value") == "\"escaped \\\" rax\" + value", "escaped quote")
   assert(_clean_apply_render_renames("local_a + local_b + local_ab ; local_a\n\"local_b\"", {"local_a": "local_b", "local_b": "local_a"}) == "local_b + local_a + local_ab ; local_a\n\"local_b\"", "simultaneous local renames")
   assert(_clean_normalize_rip_relative_data_symbols("data_flag[rip] = str_ok[rip]") == "data_flag = str_ok", "rip symbols")
   assert(_clean_normalize_rip_relative_data_symbols("mydata_flag[rip] + data_flag[rip] ; str_ok[rip]\n\"str_ok[rip]\"") == "mydata_flag[rip] + data_flag ; str_ok[rip]\n\"str_ok[rip]\"", "rip token and comment boundaries")
   print("✓ core.os.dis.decomp.render_text self-test passed")
}
