;; Keywords: nytrix nyr binary source extraction runtime idioms
;; Nytrix-aware cleanup for decompiled Ny output: demangles `ny_fn_` symbols,
;; folds runtime helper calls (`rt_any_add`, `rt_box_i64`, `rt_print_*`) back to
;; operators and `print(...)`, drops prologue register spills.
module core.os.dis.decomp.nytrix *
use core
use core.str as str

fn _sub(str t, int a, int b) str { str._substr(t, a, b) }

fn demangle(str name) str {
   "Source-level function name for a Nytrix symbol (`ny_fn_foo` -> `foo`)."
   if startswith(name, "ny_fn_") { return _sub(name, 6, name.len) }
   if startswith(name, "sym.ny_fn_") { return _sub(name, 10, name.len) }
   name
}

fn is_user_symbol(str name) bool {
   startswith(name, "ny_fn_")
}

fn is_runtime_symbol(str name) bool {
   startswith(name, "rt_") || startswith(name, "__") || startswith(name, "ny_rt_") ||
   startswith(name, "_") || name == "main" && false
}

fn _opname(str helper) str {
   if helper == "rt_any_add" { return "+" }
   if helper == "rt_any_sub" { return "-" }
   if helper == "rt_any_mul" { return "*" }
   if helper == "rt_any_div" { return "/" }
   if helper == "rt_any_mod" { return "%" }
   if helper == "rt_any_eq" { return "==" }
   if helper == "rt_any_ne" { return "!=" }
   if helper == "rt_any_lt" { return "<" }
   if helper == "rt_any_le" { return "<=" }
   if helper == "rt_any_gt" { return ">" }
   if helper == "rt_any_ge" { return ">=" }
   if helper == "rt_any_and" { return "&" }
   if helper == "rt_any_or" { return "|" }
   if helper == "rt_any_xor" { return "^" }
   if helper == "rt_any_shl" { return "<<" }
   if helper == "rt_any_shr" { return ">>" }
   ""
}

;; index of the ')' matching the '(' at `open`, or -1
fn _match(str t, int open) int {
   mut depth = 0
   mut i = open
   while i < t.len {
      def c = load8(t, i)
      if c == 40 { depth += 1 }
      elif c == 41 {
         depth -= 1
         if depth == 0 { return i }
      }
      i += 1
   }
   -1
}

;; split top-level comma separated arguments
fn _args(str t) list {
   mut out = []
   mut depth = 0
   mut start = 0
   mut i = 0
   while i < t.len {
      def c = load8(t, i)
      if c == 40 || c == 91 { depth += 1 }
      elif c == 41 || c == 93 { depth -= 1 }
      elif c == 44 && depth == 0 {
         out = append(out, str.strip(_sub(t, start, i)))
         start = i + 1
      }
      i += 1
   }
   def last = str.strip(_sub(t, start, t.len))
   if last.len > 0 { out = append(out, last) }
   out
}

;; rewrite every `helper(a, b)` into `(a op b)` (innermost first)
fn _ident_end(str t, int from) int {
   mut e = from
   while e < t.len && _is_ident_char(load8(t, e)) { e += 1 }
   e
}

;; replacement for a known runtime helper call, or "" when unknown
fn _rewrite_one(str helper, list a, dict lits) str {
   def op = _opname(helper)
   if op.len > 0 && a.len == 2 { return "(" + str(a[0]) + " " + op + " " + str(a[1]) + ")" }
   if a.len == 1 {
      if helper == "rt_any_to_i64" || helper == "rt_any_to_f64" || helper == "rt_tag" || helper == "rt_untag" ||
         helper == "rt_box_i64" || helper == "rt_unbox_i64" { return str(a[0]) }
      if helper == "rt_tbuf_len_raw" || helper == "rt_len" { return str(a[0]) + ".len" }
      if helper == "rt_cstr_to_str" || helper == "rt_alloc_string" || helper == "rt_str_const" {
         def hit = lits.get(str.strip(str(a[0])), nil)
         if hit != nil { return _quote(str(hit[0])) }
      }
      if helper == "rt_panic" { return "panic(" + str(a[0]) + ")" }
   }
   if helper == "rt_cstr_concat" && a.len == 2 { return "(" + str(a[0]) + " + " + str(a[1]) + ")" }
   if helper == "rt_tbuf_get_any" && a.len >= 2 { return str(a[0]) + "[" + str(a[1]) + "]" }
   ""
}

;; fold every known `rt_*` helper call in `text` (arguments first, so nesting collapses)
fn _fold_calls(str text, dict lits) str {
   mut out = ""
   mut i = 0
   while i < text.len {
      if load8(text, i) == 114 && i + 2 < text.len && load8(text, i + 1) == 116 && load8(text, i + 2) == 95 &&
         (i == 0 || !_is_ident_char(load8(text, i - 1))) {
         def e = _ident_end(text, i)
         def helper = _sub(text, i, e)
         if e < text.len && load8(text, e) == 40 {
            def close = _match(text, e)
            if close > 0 {
               def inner = _fold_calls(_sub(text, e + 1, close), lits)
               def rep = _rewrite_one(helper, _args(inner), lits)
               if rep.len > 0 { out = out + rep i = close + 1 continue }
               out = out + helper + "(" + inner + ")"
               i = close + 1
               continue
            }
         }
         out = out + helper
         i = e
         continue
      }
      out = out + chr(load8(text, i))
      i += 1
   }
   out
}

;; the runtime's tagged booleans: `true` is 8, so `(a == b) != 8` is `!(a == b)`
fn _fold_tagged_bool(str text) str {
   mut t = text
   mut guard = 0
   while guard < 50 {
      guard += 1
      mut at = str.find(t, ") != 8")
      mut neg = true
      def at2 = str.find(t, ") == 8")
      if at < 0 || (at2 >= 0 && at2 < at) { at = at2 neg = false }
      if at < 0 { break }
      ;; matching open paren, scanning backwards
      mut depth = 0
      mut k = at
      mut open = -1
      while k >= 0 {
         def c = load8(t, k)
         if c == 41 { depth += 1 }
         elif c == 40 { depth -= 1 if depth == 0 { open = k break } }
         k -= 1
      }
      if open < 0 { break }
      def inner = _sub(t, open + 1, at)
      def rep = neg ? "!(" + inner + ")" : "(" + inner + ")"
      t = _sub(t, 0, open) + rep + _sub(t, at + 6, t.len)
   }
   t
}

fn _fold_binops(str text) str { _fold_calls(text, dict()) }

fn _unwrap_call(str expr, str helper) str {
   ;; `helper(x)` -> x, else ""
   def e = str.strip(expr)
   if !startswith(e, helper + "(") || !endswith(e, ")") { return "" }
   _sub(e, helper.len + 1, e.len - 1)
}

fn _quote(str s) str {
   mut out = "\""
   mut i = 0
   while i < s.len {
      def c = load8(s, i)
      if c == 34 { out = out + "\\\"" }
      elif c == 92 { out = out + "\\\\" }
      elif c == 10 { out = out + "\\n" }
      elif c == 9 { out = out + "\\t" }
      elif c < 32 || c > 126 { out = out + "\\x" + str.to_hex(c, 2) }
      else { out = out + chr(c) }
      i += 1
   }
   out + "\""
}

;; literal text for a pointer expression ("0x234538"), or ""
fn _lit(str expr, dict lits) str {
   def e = str.strip(expr)
   def hit = lits.get(e, nil)
   if hit == nil { return "" }
   str(hit[0])
}

;; `rt_print_*` runs ending in `rt_print_newline()` become one print(...)
fn _fold_prints(list lines, dict lits) list {
   mut out = []
   mut pending = []
   mut indent = ""
   mut open = false
   mut i = 0
   while i < lines.len {
      def ln = str(lines[i])
      def tr = str.strip(ln)
      def ind = _sub(ln, 0, ln.len - tr.len)
      if startswith(tr, "rt_print_") {
         def lp = str.find(tr, "(")
         def name = _sub(tr, 0, lp)
         def arg = _sub(tr, lp + 1, tr.len - 1)
         if !open { open = true indent = ind pending = [] }
         if name == "rt_print_newline" {
            mut parts = ""
            mut pi = 0
            while pi < pending.len {
               if pi > 0 { parts = parts + ", " }
               parts = parts + str(pending[pi])
               pi += 1
            }
            out = append(out, indent + "print(" + parts + ")")
            open = false
            pending = []
         } elif name == "rt_print_cstr" {
            def inner = _unwrap_call(arg, "rt_any_to_cstr")
            def lit = _lit(arg, lits)
            if inner.len > 0 { pending = append(pending, inner) }
            elif startswith(str.strip(arg), "\"") || startswith(str.strip(arg), "(") { pending = append(pending, str.strip(arg)) }
            elif lit == " " { }
            elif lit.len > 0 || lits.contains(str.strip(arg)) { pending = append(pending, _quote(lit)) }
            else { pending = append(pending, "cstr(" + arg + ")") }
         } else { pending = append(pending, arg) }
      } else {
         if open {
            ;; unterminated print run: emit what we have without newline
            mut parts = ""
            mut pi = 0
            while pi < pending.len {
               if pi > 0 { parts = parts + ", " }
               parts = parts + str(pending[pi])
               pi += 1
            }
            out = append(out, indent + "print_raw(" + parts + ")")
            open = false
            pending = []
         }
         out = append(out, ln)
      }
      i += 1
   }
   out
}

fn _is_spill(str tr) bool {
   ;; store64(&local_N, vK): entry value of a callee-saved register saved by the prologue
   if !startswith(tr, "store64(&local_") { return false }
   def c = str.find(tr, ", v")
   if c < 0 { return false }
   mut i = c + 3
   if i >= tr.len { return false }
   while i < tr.len - 1 {
      def ch = load8(tr, i)
      if ch < 48 || ch > 57 { return false }
      i += 1
   }
   true
}

fn clean(str text, dict lits) str {
   "Fold Nytrix runtime idioms in decompiled text."
   mut lines = []
   mut cur = ""
   mut i = 0
   while i < text.len {
      def c = load8(text, i)
      if c == 10 { lines = append(lines, cur) cur = "" } else { cur = cur + chr(c) }
      i += 1
   }
   if cur.len > 0 { lines = append(lines, cur) }
   mut kept = []
   i = 0
   while i < lines.len {
      def tr = str.strip(str(lines[i]))
      if !_is_spill(tr) { kept = append(kept, lines[i]) }
      i += 1
   }
   def printed = _fold_prints(_inline_single_temps(_unbox_lines(kept, lits)), lits)
   mut out = ""
   i = 0
   while i < printed.len {
      def ln = _demangle_text(_fold_tagged_bool(_fold_calls(str(printed[i]), lits)))
      out = out + ln + "\n"
      i += 1
   }
   _prune_params(out)
}

;; Nytrix functions get a hidden context register; trailing parameters the body never reads are dropped.
fn _prune_params(str text) str {
   def nl = str.find(text, "\n")
   if nl < 0 { return text }
   def head = _sub(text, 0, nl)
   def body = _sub(text, nl, text.len)
   def lp = str.find(head, "(")
   def rp = str.find(head, ")")
   if lp < 0 || rp < lp { return text }
   mut ps = []
   def raw = _sub(head, lp + 1, rp)
   if raw.len > 0 { ps = _args(raw) }
   while ps.len > 0 && _count_token(body, str(ps[ps.len - 1])) == 0 {
      mut np = []
      mut k = 0
      while k < ps.len - 1 { np = append(np, ps[k]) k += 1 }
      ps = np
   }
   mut joined = ""
   mut k = 0
   while k < ps.len { if k > 0 { joined = joined + ", " } joined = joined + str(ps[k]) k += 1 }
   _sub(head, 0, lp + 1) + joined + _sub(head, rp, head.len) + body
}

fn _strip_helper(str t0, str helper) str {
   mut t = t0
   mut guard = 0
   while guard < 200 {
      guard += 1
      def at = str.find(t, helper + "(")
      if at < 0 { break }
      def open = at + helper.len
      def close = _match(t, open)
      if close < 0 { break }
      t = _sub(t, 0, at) + _sub(t, open + 1, close) + _sub(t, close + 1, t.len)
   }
   t
}

fn _demangle_text(str t) str {
   mut out = ""
   mut rest = t
   mut guard = 0
   while guard < 200 {
      guard += 1
      def at = str.find(rest, "ny_fn_")
      if at < 0 { break }
      out = out + _sub(rest, 0, at)
      rest = _sub(rest, at + 6, rest.len)
   }
   out + rest
}


fn _is_ident_char(int c) bool {
   c >= 48 && c <= 57 || c >= 65 && c <= 90 || c >= 97 && c <= 122 || c == 95
}

;; occurrences of `name` as a whole identifier in `t`
fn _count_token(str t, str name) int {
   mut n = 0
   mut from = 0
   while from <= t.len - name.len {
      def at = str.find(_sub(t, from, t.len), name)
      if at < 0 { break }
      def pos = from + at
      def before = pos > 0 ? load8(t, pos - 1) : 32
      def after = pos + name.len < t.len ? load8(t, pos + name.len) : 32
      if !_is_ident_char(before) && !_is_ident_char(after) { n += 1 }
      from = pos + name.len
   }
   n
}

fn _replace_token(str t, str name, str rep) str {
   mut out = ""
   mut from = 0
   while from <= t.len {
      def at = str.find(_sub(t, from, t.len), name)
      if at < 0 { break }
      def pos = from + at
      def before = pos > 0 ? load8(t, pos - 1) : 32
      def after = pos + name.len < t.len ? load8(t, pos + name.len) : 32
      out = out + _sub(t, from, pos)
      if !_is_ident_char(before) && !_is_ident_char(after) { out = out + rep } else { out = out + name }
      from = pos + name.len
   }
   out + _sub(t, from, t.len)
}

fn _is_dead_call(str tr) bool {
   ;; value-less runtime probes whose result was discarded
   startswith(tr, "rt_len(") || startswith(tr, "rt_value_tag(") || startswith(tr, "rt_tbuf_len_raw(")
}

fn _unbox_lines(list lines, dict lits) list {
   mut out = []
   mut i = 0
   while i < lines.len {
      def tr = str.strip(str(lines[i]))
      if _is_dead_call(tr) { i += 1 continue }
      out = append(out, _fold_calls(str(lines[i]), lits))
      i += 1
   }
   out
}

fn _is_literal(str e) bool {
   if e.len == 0 { return false }
   mut i = 0
   while i < e.len {
      def c = load8(e, i)
      if !(c >= 48 && c <= 57 || c >= 97 && c <= 102 || c == 120 || c == 45 || c == 34) { return false }
      i += 1
   }
   true
}

;; `tN = expr` with a single later usei is folded into that usei: literals anywhere,
;; other expressions only when the usei is on the very next line (keeps call order).
fn _inline_single_temps(list lines0) list {
   mut lines = lines0
   mut i = 0
   while i < lines.len {
      def tr = str.strip(str(lines[i]))
      def eq = str.find(tr, " = ")
      if eq > 1 && load8(tr, 0) == 116 && !startswith(tr, "t_") {
         def name = _sub(tr, 0, eq)
         def rhs = _sub(tr, eq + 3, tr.len)
         mut ok = true
         mut k = 1
         while k < name.len { def c = load8(name, k) if c < 48 || c > 57 { ok = false } k += 1 }
         if ok {
            mut total = 0
            mut usei = -1
            mut j = 0
            while j < lines.len {
               if j != i {
                  def c = _count_token(str(lines[j]), name)
                  total += c
                  if c > 0 && usei < 0 { usei = j }
               }
               j += 1
            }
            def simple = _is_literal(rhs)
            if total == 1 && usei > i && (simple || usei == i + 1) {
               def wrapped = simple || _is_ident_only(rhs) ? rhs : "(" + rhs + ")"
               def target = str(lines[usei])
               ;; a bare `return tN` / `x = tN` / call argument needs no parentheses
               lines = lines.set(usei, _replace_token(target, name, simple || _is_ident_only(rhs) ? rhs : _paren_if_needed(target, name, rhs)))
               mut rest = []
               j = 0
               while j < lines.len { if j != i { rest = append(rest, lines[j]) } j += 1 }
               lines = rest
               continue
            }
         }
      }
      i += 1
   }
   lines
}

fn _is_ident_only(str e) bool {
   if e.len == 0 { return false }
   ;; a single call `name(...)` is atomic too
   def lp = str.find(e, "(")
   if lp > 0 && endswith(e, ")") && _match(e, lp) == e.len - 1 {
      mut k = 0
      while k < lp { if !_is_ident_char(load8(e, k)) && load8(e, k) != 46 { return false } k += 1 }
      return true
   }
   mut i = 0
   while i < e.len { if !_is_ident_char(load8(e, i)) { return false } i += 1 }
   true
}

fn _paren_if_needed(str target, str name, str rhs) str {
   ;; the use stands alone as a statement operand: `return t`, `x = t`, `f(t)` / `f(a, t)`
   def tr = str.strip(target)
   if tr == "return " + name || endswith(tr, " = " + name) { return rhs }
   if str.find(tr, "(" + name + ")") >= 0 || str.find(tr, "(" + name + ",") >= 0 || str.find(tr, ", " + name + ")") >= 0 || str.find(tr, ", " + name + ",") >= 0 { return rhs }
   "(" + rhs + ")"
}
