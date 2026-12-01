;; Keywords: decompiler pseudocode structure braces switches formatting
;; Structural normalization for rendered Ny pseudocode blocks and delimiters.
;; References:
;; - core.os.dis.decomp
module core.os.dis.decomp.structure *
use core
use core.str as str
use core.os.dis.decomp.render_text (_clean_noncode_end)

fn _clean_next_nonblank_index(list lines, int start) int {
   mut i = start
   while i < lines.len && str.strip(lines[i]).len == 0 { i += 1 }
   i
}

fn _clean_compact_blank_lines(str text) str {
   def lines = str.split(text, "\n")
   mut b = str.Builder(text.len)
   mut blank = 0
   mut i = 0
   while i < lines.len {
      if i == lines.len - 1 && lines[i].len == 0 { break }
      def raw = str.strip(lines[i])
      if raw.len == 0 {
         def next = _clean_next_nonblank_index(lines, i + 1)
         if next < lines.len && str.strip(lines[next]) == "}" { i += 1 continue }
         if blank > 0 { i += 1 continue }
         blank += 1
         b = str.builder_append(b, "\n")
         i += 1
         continue
      }
      blank = 0
      b = str.builder_append(b, lines[i] + "\n")
      i += 1
   }
   def out = str.builder_to_str(b)
   str.builder_free(b)
   out
}

fn _clean_structure_report(str text) dict {
   mut depth = 0
   mut min_depth = 0
   mut opens = 0
   mut closes = 0
   mut line = 1
   mut first_bad_line = 0
   mut i = 0
   while i < text.len {
      def end = _clean_noncode_end(text, i)
      if end > i {
         while i < end {
            if load8(text, i) == 10 { line += 1 }
            i += 1
         }
         continue
      }
      def c = load8(text, i)
      if c == 10 { line += 1 }
      elif c == 123 {
         depth += 1
         opens += 1
      } elif c == 125 {
         depth -= 1
         closes += 1
         if depth < min_depth {
            min_depth = depth
            if first_bad_line == 0 { first_bad_line = line }
         }
      }
      i += 1
   }
   {"ok": depth == 0 && min_depth >= 0, "open": opens, "close": closes,
      "depth": depth, "min_depth": min_depth, "first_bad_line": first_bad_line}
}

fn _clean_balance_trailing_braces(str text) str {
   def report = _clean_structure_report(text)
   mut depth = int(report.get("depth", 0))
   if int(report.get("min_depth", 0)) < 0 { return text }
   if depth <= 0 { return text }
   mut b = str.Builder(text.len + depth * 4)
   b = str.builder_append(b, text)
   if text.len == 0 || load8(text, text.len - 1) != 10 { b = str.builder_append(b, "\n") }
   while depth > 0 {
      b = str.builder_append(b, "}\n")
      depth -= 1
   }
   def out = str.builder_to_str(b)
   str.builder_free(b)
   out
}

fn _clean_switch_block_at(list lines, int start) dict {
   if start < 0 || start >= lines.len { return {"ok": false} }
   def head = str.strip(lines[start])
   if !str.startswith(head, "switch(") || !str.endswith(head, "{") { return {"ok": false} }
   def tail = str.join(slice(lines, start, lines.len, 1), "\n")
   mut depth = 0
   mut opened = false
   mut i = 0
   mut next = start
   while i < tail.len {
      def end = _clean_noncode_end(tail, i)
      if end > i {
         while i < end {
            if load8(tail, i) == 10 { next += 1 }
            i += 1
         }
         continue
      }
      def c = load8(tail, i)
      if c == 123 {
         depth += 1
         opened = true
      }
      elif c == 125 { depth -= 1 }
      if depth < 0 { return {"ok": false} }
      if c == 10 {
         next += 1
         if opened && depth == 0 { return {"ok": true, "text": slice(tail, 0, i + 1, 1), "next": next} }
      }
      i += 1
   }
   if opened && depth == 0 { return {"ok": true, "text": tail + "\n", "next": next + 1} }
   {"ok": false}
}

fn _clean_drop_repeated_switches(str text) str {
   def lines = str.split(text, "\n")
   mut b = str.Builder(text.len)
   mut last_switch = ""
   mut i = 0
   while i < lines.len {
      if i == lines.len - 1 && lines[i].len == 0 { break }
      def sw = _clean_switch_block_at(lines, i)
      if sw.get("ok", false) {
         def body = sw.get("text", "")
         if body == last_switch {
            i = int(sw.get("next", i + 1))
            continue
         }
         b = str.builder_append(b, body)
         last_switch = body
         i = int(sw.get("next", i + 1))
         continue
      }
      if str.strip(lines[i]).len > 0 { last_switch = "" }
      b = str.builder_append(b, lines[i] + "\n")
      i += 1
   }
   def out = str.builder_to_str(b)
   str.builder_free(b)
   out
}

#main {
   assert(_clean_next_nonblank_index(["", "  ", "value"], 0) == 2, "next nonblank")
   assert(_clean_structure_report("if ok{\n}\n").get("ok", false), "balanced report")
   def quoted = "if ok{\nprint(\"escaped \\\" } {\") ; }\n/* {\n} */\n'}'\n}\n"
   def report = _clean_structure_report(quoted)
   assert(report.get("ok", false) && report.get("open", 0) == 1 && report.get("close", 0) == 1, "ignore non-code braces")
   assert(_clean_structure_report(quoted + "}").get("first_bad_line", 0) == 7, "line number after multiline comment")
   assert(_clean_balance_trailing_braces("if ok{\n") == "if ok{\n}\n", "balance trailing brace")
   assert(_clean_balance_trailing_braces("if ok{\nprint(\"}\") ; }\n") == "if ok{\nprint(\"}\") ; }\n}\n", "repair actual structural opening")
   assert(_clean_balance_trailing_braces("}\nif ok{\n") == "}\nif ok{\n", "do not disguise unmatched closing brace")
   assert(_clean_drop_repeated_switches("switch(x){\n}\nswitch(x){\n}\n") == "switch(x){\n}\n", "deduplicate switch")
   def sw = "switch(x){\nprint(\"}\") ; }\n/* {\n} */\n}\n"
   assert(_clean_drop_repeated_switches(sw + sw) == sw, "deduplicate complete switch with non-code braces")
   print("✓ core.os.dis.decomp.structure self-test passed")
}
