;; Keywords: benchmark metrics checksum parse timing
;; Pure parsers for benchmark output markers, checksums, timings and counters.
;; References:
;; - core
;; - core.str
module core.comp.tools.metrics(marker, size_value, report_size, perf_counter,
   isolate_checksums, spill_split, elapsed, phase_ms, label_seconds)
use core
use core.str as str

fn _isdigit(int c) bool {
   c >= 48 && c <= 57
}

fn _canonical_uint(str digits, str max_value) str {
   if digits.len == 0 || max_value.len == 0 { return "" }
   mut i = 0
   while i < digits.len && load8(digits, i) == 48 { i += 1 }
   def str canon = i >= digits.len ? "0" : str._substr(digits, i, digits.len)
   if canon.len > max_value.len { return "" }
   if canon.len == max_value.len {
      mut j = 0
      while j < canon.len {
         def int a = load8(canon, j)
         def int b = load8(max_value, j)
         if a > b { return "" }
         if a < b { return canon }
         j += 1
      }
   }
   canon
}

fn _digits_until(str s, int start, int end) str {
   mut p = start
   while p < end && _isdigit(load8(s, p)) { p += 1 }
   if p == start { return "" }
   str._substr(s, start, p)
}

fn marker(str out, str label, int cap) str {
   "Extract a line-oriented marker payload such as checksum=..."
   if label.len == 0 || cap <= 0 { return "0" }
   mut search = 0
   mut hit = -1
   while search <= out.len {
      def int at = str.find_from(out, label, search)
      if at < 0 { return "0" }
      if at > 0 && load8(out, at - 1) == 34 {
         search = at + label.len
         continue
      }
      hit = at
      break
   }
   if hit < 0 { return "0" }
   mut p = hit + label.len
   while p < out.len {
      def int c = load8(out, p)
      if c == 10 || c == 13 || !str.ascii_is_space(c) { break }
      p += 1
   }
   mut end = p
   while end < out.len {
      def int c = load8(out, end)
      if c == 10 || c == 13 { break }
      end += 1
   }
   while end > p && str.ascii_is_space(load8(out, end - 1)) { end -= 1 }
   def int n = end - p
   if n <= 0 || n >= cap { return "0" }
   "1\n" + str._substr(out, p, end)
}

fn size_value(str text, str key, str max_value) str {
   "Parse the first key= decimal size in arbitrary text."
   if key.len == 0 || max_value.len == 0 { return "0" }
   def int hit = str.find(text, key)
   if hit < 0 { return "0" }
   def int p = hit + key.len
   if p >= text.len || !_isdigit(load8(text, p)) { return "0" }
   def str digits = _digits_until(text, p, text.len)
   def str canon = _canonical_uint(digits, max_value)
   if canon == "" { return "0" }
   "1\n" + canon
}

fn report_size(str text, str line_prefix, str key, str max_value) str {
   "Parse key=value from the first report line with the given prefix."
   if line_prefix.len == 0 || key.len == 0 || max_value.len == 0 { return "0" }
   mut line = 0
   while line <= text.len {
      def int next = str.find_from(text, "\n", line)
      def int line_end = next < 0 ? text.len : next
      if line_end - line >= line_prefix.len &&
      str._substr(text, line, line + line_prefix.len) == line_prefix {
         mut p = line + line_prefix.len
         while p < line_end {
            def int hit = str.find_from(text, key, p)
            if hit < 0 || hit >= line_end || hit + key.len > line_end { break }
            def bool at_start = hit == line
            def bool spaced = hit > 0 && str.ascii_is_space(load8(text, hit - 1))
            if (at_start || spaced) && hit + key.len < line_end &&
            _isdigit(load8(text, hit + key.len)) {
               def str digits = _digits_until(text, hit + key.len, line_end)
               def str canon = _canonical_uint(digits, max_value)
               if canon != "" { return "1\n" + canon }
            }
            p = hit + key.len
         }
         return "0"
      }
      if next < 0 { break }
      line = next + 1
   }
   "0"
}

fn perf_counter(str text, str event) str {
   "Parse one perf stat CSV counter line for the requested event."
   if event.len < 2 || event.len >= 128 { return "0" }
   def str event_name = str._substr(event, 0, event.len - 1)
   def int sep_off = event.len - 1
   mut line = 0
   while line < text.len {
      def int next = str.find_from(text, "\n", line)
      def int line_end = next < 0 ? text.len : next
      def int hit = str.find_from(text, event_name, line)
      if hit >= 0 && hit + sep_off < line_end {
         def int sep = load8(text, hit + sep_off)
         if sep == 44 || sep == 58 {
            mut p = line
            while p < line_end && str.ascii_is_space(load8(text, p)) { p += 1 }
            if p < line_end && _isdigit(load8(text, p)) {
               def str digits = _digits_until(text, p, line_end)
               def str canon = _canonical_uint(digits, "18446744073709551615")
               if canon != "" { return "1\n" + canon }
            }
         }
      }
      if next < 0 { break }
      line = next + 1
   }
   "0"
}

fn isolate_checksums(str out, str checksum, int runs) str {
   "Check that every checksum= marker in repeated isolated output matches."
   mut checks = 0
   mut cursor = 0
   def str label = "checksum="
   while cursor <= out.len {
      def int hit = str.find_from(out, label, cursor)
      if hit < 0 { break }
      mut p = hit + label.len
      while p < out.len && (load8(out, p) == 32 || load8(out, p) == 9) { p += 1 }
      mut end = p
      while end < out.len && !str.ascii_is_space(load8(out, end)) { end += 1 }
      def int n = end - p
      if n == 0 || n != checksum.len || str._substr(out, p, end) != checksum {
         return "0"
      }
      checks += 1
      cursor = end
   }
   checks == runs ? "1" : "0"
}

fn _field_between(str text, int start, int end, str key) int {
   if key.len == 0 { return 0 }
   mut p = start
   while p < end {
      def int hit = str.find_from(text, key, p)
      if hit < 0 || hit >= end { return 0 }
      mut v = hit + key.len
      mut n = 0
      mut any = false
      while v < end && _isdigit(load8(text, v)) {
         n = n * 10 + (load8(text, v) - 48)
         v += 1
         any = true
      }
      if any { return n }
      p = hit + key.len
   }
   0
}

fn spill_split(str text) str {
   "Split function_regalloc spill/reload totals into program and core sums."
   mut prog_spills = 0
   mut core_spills = 0
   mut prog_reloads = 0
   mut core_reloads = 0
   def str marker = "function_regalloc name="
   mut p = 0
   while p < text.len {
      def int hit = str.find_from(text, marker, p)
      if hit < 0 { break }
      def int name = hit + marker.len
      def int nl = str.find_from(text, "\n", name)
      def int line_end = nl >= 0 && nl < text.len ? nl : text.len
      if name >= line_end {
         p = line_end
         continue
      }
      def int sp = _field_between(text, name, line_end, "gpr_spilled=") +
      _field_between(text, name, line_end, "fpr_spilled=") +
      _field_between(text, name, line_end, "vector_spilled=")
      def int rl = _field_between(text, name, line_end, "gpr_reloads=") +
      _field_between(text, name, line_end, "fpr_reloads=") +
      _field_between(text, name, line_end, "vector_reloads=")
      if (name + 5 <= line_end &&
         str._substr(text, name, name + 5) == "core.") ||
      (name + 3 <= line_end &&
         str._substr(text, name, name + 3) == "rt_") {
         core_spills += sp
         core_reloads += rl
      } else {
         prog_spills += sp
         prog_reloads += rl
      }
      p = line_end
   }
   str.to_str(prog_spills) + " " + str.to_str(core_spills) + " " +
   str.to_str(prog_reloads) + " " + str.to_str(core_reloads)
}

fn _line_marker(str out, str label) int {
   if label.len == 0 { return -1 }
   mut p = 0
   while p <= out.len {
      def int hit = str.find_from(out, label, p)
      if hit < 0 { return -1 }
      if hit == 0 || load8(out, hit - 1) == 10 || load8(out, hit - 1) == 13 {
         return hit
      }
      p = hit + label.len
   }
   -1
}

fn elapsed(str out) str {
   "Extract the preferred elapsed marker mode and integer token in milliseconds."
   if out.len == 0 { return "0" }
   mut ns = _line_marker(out, "bench_elapsed_ns=")
   if ns < 0 { ns = _line_marker(out, "elapsed_ns=") }
   def int ms = _line_marker(out, "elapsed_ms=")
   if ns < 0 && ms < 0 { ns = _line_marker(out, "bench_process_elapsed_ns=") }
   def int start = ns >= 0 ? ns : ms
   if start < 0 { return "0" }
   def bool is_ns = ns >= 0
   def int eq = str.find_from(out, "=", start)
   if eq < 0 { return "0" }
   mut p = eq + 1
   while p < out.len && str.ascii_is_space(load8(out, p)) { p += 1 }
   if p >= out.len || !_isdigit(load8(out, p)) { return "0" }
   def int tok_start = p
   while p < out.len && _isdigit(load8(out, p)) { p += 1 }
   "1\n" + (is_ns ? "ns" : "ms") + "\n" +
   str._substr(out, tok_start, p)
}

fn _scan_number(str s, int start) int {
   mut p = start
   if p < s.len {
      def int c = load8(s, p)
      if c == 43 || c == 45 { p += 1 }
   }
   mut digits = 0
   while p < s.len && _isdigit(load8(s, p)) {
      p += 1
      digits += 1
   }
   if p < s.len && load8(s, p) == 46 {
      p += 1
      while p < s.len && _isdigit(load8(s, p)) {
         p += 1
         digits += 1
      }
   }
   if digits == 0 { return start }
   if p < s.len && (load8(s, p) == 101 || load8(s, p) == 69) {
      mut q = p + 1
      if q < s.len && (load8(s, q) == 43 || load8(s, q) == 45) { q += 1 }
      mut exp_digits = 0
      while q < s.len && _isdigit(load8(s, q)) {
         q += 1
         exp_digits += 1
      }
      if exp_digits > 0 { p = q }
   }
   p
}

fn _number_start(str s, int start) int {
   mut p = start
   while p < s.len {
      def int c = load8(s, p)
      if _isdigit(c) || c == 45 || c == 43 { return p }
      p += 1
   }
   -1
}

fn label_seconds(str out, str label) str {
   "Parse the first number after a label, accepting any trailing unit."
   if label.len == 0 { return "0" }
   def int hit = str.find(out, label)
   if hit < 0 { return "0" }
   def int start = _number_start(out, hit + label.len)
   if start < 0 { return "0" }
   def int end = _scan_number(out, start)
   if end == start { return "0" }
   "1\n" + str._substr(out, start, end)
}

fn phase_ms(str out, str label) str {
   "Parse one compiler timing line such as Optimization: 0.0123s."
   if label.len == 0 { return "0" }
   def int hit = str.find(out, label)
   if hit < 0 { return "0" }
   mut p = hit + label.len
   while p < out.len && str.ascii_is_space(load8(out, p)) { p += 1 }
   if p >= out.len { return "0" }
   def int end = _scan_number(out, p)
   if end == p { return "0" }
   def str token = str._substr(out, p, end)
   if str.atof(token) < 0.0 { return "0" }
   mut suffix = end
   while suffix < out.len && str.ascii_is_space(load8(out, suffix)) { suffix += 1 }
   if suffix >= out.len || load8(out, suffix) != 115 { return "0" }
   "1\n" + token
}
