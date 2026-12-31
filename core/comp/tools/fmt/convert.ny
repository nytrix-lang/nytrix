;; Keywords: formatter converter c2ny py2ny
;; Practical C/Python syntax converter subset for the opt-in Ny worker.
;; The host validates every result against the native converter before use.
;; References:
;; - core
;; - core.str
module core.comp.tools.fmt.convert(py_convert, c_convert)
use core
use core.str as str

def _PNTK_EOF = 0
def _PNTK_NEWLINE = 1
def _PNTK_INDENT = 2
def _PNTK_DEDENT = 3
def _PNTK_IDENT = 4
def _PNTK_INT = 5
def _PNTK_FLT = 6
def _PNTK_STR = 7
def _PNTK_OP = 8

fn _is_digit(int c) bool { c >= 48 && c <= 57 }

fn _is_alpha(int c) bool {
   (c >= 97 && c <= 122) || (c >= 65 && c <= 90) || c == 95
}

fn _is_alnum(int c) bool { _is_alpha(c) || _is_digit(c) }

fn _is_xdigit(int c) bool {
   _is_digit(c) || (c >= 97 && c <= 102) || (c >= 65 && c <= 70)
}

fn _is_odigit(int c) bool { c >= 48 && c <= 55 }

fn _is_prefix_char(int c) bool {
   c == 114 || c == 82 || c == 98 || c == 66 || c == 117 || c == 85 ||
   c == 102 || c == 70
}

fn _py_is_prefix(str s) bool {
   if s.len == 0 || s.len > 2 { return false }
   mut i = 0
   while i < s.len {
      if !_is_prefix_char(load8(s, i)) { return false }
      i += 1
   }
   true
}

fn _py_scan_string(str src, int start, int line) list {
   mut i = start
   while i < src.len && _is_alpha(load8(src, i)) { i += 1 }
   if i >= src.len { return [i, line, str._substr(src, start, i)] }
   def int q = load8(src, i)
   def bool triple = i + 2 < src.len && load8(src, i + 1) == q &&
   load8(src, i + 2) == q
   mut cur_line = line
   if triple {
      i += 3
      while i < src.len {
         if load8(src, i) == 92 && i + 1 < src.len {
            if load8(src, i + 1) == 10 { cur_line += 1 }
            i += 2
            continue
         }
         if load8(src, i) == q && i + 2 < src.len &&
         load8(src, i + 1) == q && load8(src, i + 2) == q {
            i += 3
            break
         }
         if load8(src, i) == q && i + 2 >= src.len {
            i += 1
            break
         }
         if load8(src, i) == 10 { cur_line += 1 }
         i += 1
      }
   } else {
      i += 1
      while i < src.len {
         if load8(src, i) == 92 && i + 1 < src.len {
            i += 2
            continue
         }
         if load8(src, i) == q {
            i += 1
            break
         }
         if load8(src, i) == 10 || load8(src, i) == 13 { break }
         i += 1
      }
   }
   [i, cur_line, str._substr(src, start, i)]
}

fn _py_op_at(str src, int i) int {
   mut ops = ["**=", "//=", ">>=", "<<=", "...", "**", "//", ">>", "<<",
      "<=", ">=", "==", "!=", "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=",
      "->", ":=", "@=", "+", "-", "*", "/", "%", "&", "|", "^", "~", "<",
      ">", "=", "(", ")", "[", "]", "{", "}", ",", ":", ".", "@"]
   for op in ops {
      def int ol = op.len
      if i + ol <= src.len && str._substr(src, i, i + ol) == op { return ol }
   }
   0
}

fn _py_lex(str src) list {
   mut toks = []
   mut mut_i = 0
   def state = {"i": 0, "line": 1, "indent": 0, "at_line": true,
      "bracket": 0, "stack": [0]}
   while int(state["i"]) < src.len {
      mut int i = int(state["i"])
      if bool(state["at_line"]) && int(state["bracket"]) == 0 {
         mut int j = i
         while j < src.len &&
         (load8(src, j) == 32 || load8(src, j) == 9) { j += 1 }
         if j >= src.len || load8(src, j) == 10 || load8(src, j) == 13 ||
         load8(src, j) == 35 {
            i = j
            if i < src.len && load8(src, i) == 35 {
               while i < src.len && load8(src, i) != 10 &&
               load8(src, i) != 13 { i += 1 }
            }
            if i < src.len && load8(src, i) == 13 { i += 1 }
            if i < src.len && load8(src, i) == 10 {
               i += 1
               state["line"] = int(state["line"]) + 1
            }
            state["i"] = i
            continue
         }
         mut int ind = 0
         while i < src.len && load8(src, i) == 32 {
            ind += 1
            i += 1
         }
         while i < src.len && load8(src, i) == 9 {
            ind += 8 - (ind % 8)
            i += 1
         }
         def list stack = state["stack"]
         if ind > int(stack[stack.len - 1]) {
            if stack.len < 256 {
               state["stack"] = stack.append(ind)
               toks = toks.append([_PNTK_INDENT, "", int(state["line"])])
            }
         } elif ind < int(stack[stack.len - 1]) {
            while stack.len > 1 && int(stack[stack.len - 1]) > ind {
               state["stack"] = stack.slice(0, stack.len - 1)
               toks = toks.append([_PNTK_DEDENT, "", int(state["line"])])
               stack = state["stack"]
            }
         }
         state["at_line"] = false
         state["i"] = i
         continue
      }
      def int c = load8(src, i)
      if c == 13 { state["i"] = i + 1 continue }
      if c == 92 && i + 1 < src.len &&
      (load8(src, i + 1) == 10 || load8(src, i + 1) == 13) {
         i += 1
         if i < src.len && load8(src, i) == 13 { i += 1 }
         if i < src.len && load8(src, i) == 10 {
            i += 1
            state["line"] = int(state["line"]) + 1
         }
         state["i"] = i
         continue
      }
      if c == 10 {
         if int(state["bracket"]) == 0 {
            toks = toks.append([_PNTK_NEWLINE, "", int(state["line"])])
            state["line"] = int(state["line"]) + 1
            state["at_line"] = true
         } else {
            state["line"] = int(state["line"]) + 1
         }
         state["i"] = i + 1
         continue
      }
      if c == 35 {
         while i < src.len && load8(src, i) != 10 && load8(src, i) != 13 {
            i += 1
         }
         state["i"] = i
         continue
      }
      if c == 32 || c == 9 || c == 12 { state["i"] = i + 1 continue }
      if _is_alpha(c) {
         def int start = i
         while i < src.len && _is_alnum(load8(src, i)) { i += 1 }
         if i < src.len && (load8(src, i) == 34 || load8(src, i) == 39) &&
         _py_is_prefix(str._substr(src, start, i)) {
            def scanned = _py_scan_string(src, start, int(state["line"]))
            toks = toks.append([_PNTK_STR, scanned[2], int(state["line"])])
            state["line"] = scanned[1]
            state["i"] = scanned[0]
            continue
         }
         toks = toks.append([_PNTK_IDENT, str._substr(src, start, i),
               int(state["line"])])
         state["i"] = i
         continue
      }
      if _is_digit(c) ||
      (c == 46 && i + 1 < src.len && _is_digit(load8(src, i + 1))) {
         def int start = i
         mut bool isflt = false
         if c == 48 && i + 1 < src.len &&
         (load8(src, i + 1) == 120 || load8(src, i + 1) == 88) {
            i += 2
            while i < src.len &&
            (_is_xdigit(load8(src, i)) || load8(src, i) == 95) { i += 1 }
         } elif c == 48 && i + 1 < src.len &&
         (load8(src, i + 1) == 111 || load8(src, i + 1) == 79) {
            i += 2
            while i < src.len &&
            (_is_odigit(load8(src, i)) || load8(src, i) == 95) { i += 1 }
         } elif c == 48 && i + 1 < src.len &&
         (load8(src, i + 1) == 98 || load8(src, i + 1) == 66) {
            i += 2
            while i < src.len && (load8(src, i) == 48 ||
               load8(src, i) == 49 || load8(src, i) == 95) { i += 1 }
         } else {
            while i < src.len &&
            (_is_digit(load8(src, i)) || load8(src, i) == 95) { i += 1 }
            if i < src.len && load8(src, i) == 46 {
               isflt = true
               i += 1
               while i < src.len &&
               (_is_digit(load8(src, i)) || load8(src, i) == 95) { i += 1 }
            }
            if i < src.len && (load8(src, i) == 101 || load8(src, i) == 69) {
               isflt = true
               i += 1
               if i < src.len && (load8(src, i) == 43 || load8(src, i) == 45) {
                  i += 1
               }
               while i < src.len &&
               (_is_digit(load8(src, i)) || load8(src, i) == 95) { i += 1 }
            }
            if i < src.len && (load8(src, i) == 106 || load8(src, i) == 74) {
               isflt = true
               i += 1
            }
         }
         toks = toks.append([isflt ? _PNTK_FLT : _PNTK_INT,
               str._substr(src, start, i), int(state["line"])])
         state["i"] = i
         continue
      }
      if c == 34 || c == 39 {
         def scanned = _py_scan_string(src, i, int(state["line"]))
         toks = toks.append([_PNTK_STR, scanned[2], int(state["line"])])
         state["line"] = scanned[1]
         state["i"] = scanned[0]
         continue
      }
      def int ol = _py_op_at(src, i)
      if ol > 0 {
         def int opch = load8(src, i)
         if opch == 40 || opch == 91 || opch == 123 {
            state["bracket"] = int(state["bracket"]) + 1
         } elif opch == 41 || opch == 93 || opch == 125 {
            if int(state["bracket"]) > 0 {
               state["bracket"] = int(state["bracket"]) - 1
            }
         }
         toks = toks.append([_PNTK_OP, str._substr(src, i, i + ol),
               int(state["line"])])
         state["i"] = i + ol
         continue
      }
      state["i"] = i + 1
   }
   if toks.len == 0 || int(toks[toks.len - 1][0]) != _PNTK_NEWLINE {
      toks = toks.append([_PNTK_NEWLINE, "", int(state["line"])])
   }
   while int(state["stack"].len) > 1 {
      state["stack"] = state["stack"].slice(0, state["stack"].len - 1)
      toks = toks.append([_PNTK_DEDENT, "", int(state["line"])])
   }
   toks.append([_PNTK_EOF, "", int(state["line"])])
}

fn _py_cur(p) list { p["toks"][int(p["ti"])] }

fn _py_at_kind(p, int kind) bool { int(_py_cur(p)[0]) == kind }

fn _py_word_eq(tok, str w) bool {
   int(tok[0]) == _PNTK_IDENT && to_str(tok[1]).len == w.len && tok[1] == w
}

fn _py_at_word(p, str w) bool { _py_word_eq(_py_cur(p), w) }

fn _py_at_op(p, str w) bool {
   def tok = _py_cur(p)
   int(tok[0]) == _PNTK_OP && to_str(tok[1]) == w
}

fn _py_advance(p) {
   if int(p["ti"]) < int(p["nt"]) - 1 { p["ti"] = int(p["ti"]) + 1 }
}

fn _py_word_at_off(p, int off, str w) bool {
   if int(p["ti"]) + off >= int(p["nt"]) { return false }
   _py_word_eq(p["toks"][int(p["ti"]) + off], w)
}

fn _py_emit(p, str s) { p["ln"] = to_str(p["ln"]) + s }

fn _py_ebuf(p, out, str s) {
   p["nbuf"] = to_str(p["nbuf"]) + s
}

fn _py_warn_at(p, int line, str kind, str message) {
   p["warn"] = to_str(p["warn"]) + " py2ny: " + kind + ": " + message +
   " (line " + to_str(line) + ")"
   if kind == "unsupported" { p["errors"] = int(p["errors"]) + 1 }
}

fn _py_flush(p) {
   if to_str(p["ln"]).len > 0 || to_str(p["warn"]).len > 0 {
      if to_str(p["warn"]).len > 0 {
         mut int k = 0
         while k < int(p["indent"]) {
            p["out"] = p["out"].append("   ")
            k += 1
         }
         p["out"] = p["out"].append(";;" + to_str(p["warn"]) + "\n")
      }
      mut int k = 0
      while k < int(p["indent"]) {
         p["out"] = p["out"].append("   ")
         k += 1
      }
      p["out"] = p["out"].append(to_str(p["ln"]) + "\n")
   }
   p["ln"] = ""
   p["warn"] = ""
}

fn _py_decl_known(p, str name) bool {
   for item in p["decls"] {
      if to_str(item) == name { return true }
   }
   false
}

fn _py_decl_add(p, str name) {
   if !_py_decl_known(p, name) { p["decls"] = p["decls"].append(name) }
}

fn _py_emit_number(p, out, tok) {
   mut str raw = to_str(tok[1])
   mut bool dropped = false
   if raw.len > 0 {
      def int last = load8(raw, raw.len - 1)
      if last == 106 || last == 74 {
         raw = str._substr(raw, 0, raw.len - 1)
         dropped = true
      }
   }
   mut str clean = ""
   mut i = 0
   while i < raw.len {
      if load8(raw, i) != 95 {
         clean += str._substr(raw, i, i + 1)
      }
      i += 1
   }
   _py_ebuf(p, out, clean)
   if dropped {
      _py_warn_at(p, int(tok[2]), "note", "complex number suffix dropped")
   }
}

fn _py_emit_str(p, out, tok) {
   def str s = to_str(tok[1])
   mut i = 0
   mut bool is_f = false
   mut bool other = false
   while i < s.len && _is_alpha(load8(s, i)) {
      def int c = load8(s, i)
      if c == 102 || c == 70 { is_f = true } else { other = true }
      i += 1
   }
   if other {
      _py_warn_at(p, int(tok[2]), "note", "string prefix normalized")
   }
   if is_f { _py_ebuf(p, out, "f") }
   _py_ebuf(p, out, str._substr(s, i, s.len))
}

fn _py_postfix(p, out) {
   _py_atom(p, out)
   mut bool running = true
   while running {
      if _py_at_op(p, "(") {
         _py_advance(p)
         _py_ebuf(p, out, "(")
         if !_py_at_op(p, ")") {
            mut bool more = true
            while more {
               if _py_at_op(p, "**") { _py_ebuf(p, out, "**") _py_advance(p) }
               elif _py_at_op(p, "*") { _py_ebuf(p, out, "*") _py_advance(p) }
               _py_expr(p, out)
               if _py_at_op(p, "=") {
                  _py_ebuf(p, out, " = ")
                  _py_advance(p)
                  _py_expr(p, out)
               }
               if _py_at_op(p, ",") {
                  _py_ebuf(p, out, ", ")
                  _py_advance(p)
                  if _py_at_op(p, ")") { more = false }
               } else { more = false }
            }
         }
         if _py_at_op(p, ")") { _py_advance(p) }
         _py_ebuf(p, out, ")")
      } elif _py_at_op(p, "[") {
         _py_advance(p)
         _py_ebuf(p, out, "[")
         if !_py_at_op(p, "]") && !_py_at_op(p, ":") { _py_expr(p, out) }
         if _py_at_op(p, ":") {
            _py_ebuf(p, out, ":")
            _py_advance(p)
            if !_py_at_op(p, "]") && !_py_at_op(p, ":") { _py_expr(p, out) }
            if _py_at_op(p, ":") {
               _py_ebuf(p, out, ":")
               _py_advance(p)
               if !_py_at_op(p, "]") { _py_expr(p, out) }
            }
         }
         if _py_at_op(p, "]") { _py_advance(p) }
         _py_ebuf(p, out, "]")
      } elif _py_at_op(p, ".") {
         _py_advance(p)
         _py_ebuf(p, out, ".")
         def tok = _py_cur(p)
         if int(tok[0]) == _PNTK_IDENT || int(tok[0]) == _PNTK_INT {
            _py_ebuf(p, out, to_str(tok[1]))
            _py_advance(p)
         }
      } else { running = false }
   }
}

fn _py_power(p, out) {
   mut base = ""
   p["nbuf"] = ""
   _py_postfix(p, nil)
   base = to_str(p["nbuf"])
   p["nbuf"] = ""
   if _py_at_op(p, "**") {
      _py_advance(p)
      _py_factor(p, nil)
      def str rhs = to_str(p["nbuf"])
      p["nbuf"] = ""
      _py_ebuf(p, out, "((" + base + ") ** (" + rhs + "))")
      return
   }
   _py_ebuf(p, out, base)
}

fn _py_factor(p, out) {
   if _py_at_op(p, "+") || _py_at_op(p, "-") || _py_at_op(p, "~") {
      def str op = to_str(_py_cur(p)[1])
      _py_advance(p)
      p["nbuf"] = ""
      _py_factor(p, nil)
      def str operand = to_str(p["nbuf"])
      p["nbuf"] = ""
      _py_ebuf(p, out, op + operand)
      return
   }
   _py_power(p, out)
}

fn _py_bin_op(str op) list {
   if op == "|" { return [1, "|", 4] }
   if op == "^" { return [1, "^", 5] }
   if op == "&" { return [1, "&", 6] }
   if op == "<<" || op == ">>" { return [1, op, 7] }
   if op == "+" || op == "-" { return [1, op, 8] }
   if op == "*" || op == "/" || op == "%" { return [1, op, 9] }
   if op == "//" { return [1, "/", 9] }
   [0, "", 0]
}

fn _py_binexpr(p, out, int minprec) {
   p["nbuf"] = ""
   _py_factor(p, nil)
   mut str left = to_str(p["nbuf"])
   p["nbuf"] = ""
   mut bool running = true
   while running {
      def tok = _py_cur(p)
      if int(tok[0]) != _PNTK_OP { running = false break }
      def info = _py_bin_op(to_str(tok[1]))
      if int(info[0]) == 0 || int(info[2]) < minprec { running = false break }
      if to_str(tok[1]) == "/" && !bool(p["noted_truediv"]) {
         p["noted_truediv"] = true
         _py_warn_at(p, int(tok[2]), "note",
            "Python `/` is true division; Ny `/` on ints truncates \u2014 verify operand types")
      }
      _py_advance(p)
      p["nbuf"] = ""
      _py_binexpr(p, nil, int(info[2]) + 1)
      def str right = to_str(p["nbuf"])
      p["nbuf"] = ""
      left = left + " " + to_str(info[1]) + " " + right
   }
   _py_ebuf(p, out, left)
}

fn _py_take_comp_op(p) list {
   if _py_at_word(p, "is") {
      _py_advance(p)
      if _py_at_word(p, "not") { _py_advance(p) return [1, "!="] }
      return [1, "=="]
   }
   if _py_at_word(p, "in") { _py_advance(p) return [2, ""] }
   if _py_word_at_off(p, 0, "not") && _py_word_at_off(p, 1, "in") {
      _py_advance(p)
      _py_advance(p)
      return [3, ""]
   }
   for op in ["<=", ">=", "==", "!=", "<", ">"] {
      if _py_at_op(p, to_str(op)) {
         _py_advance(p)
         return [1, to_str(op)]
      }
   }
   [0, ""]
}

fn _py_emit_membership(p, out, str left, bool negate) {
   p["nbuf"] = ""
   _py_binexpr(p, nil, 4)
   def str right = to_str(p["nbuf"])
   p["nbuf"] = ""
   _py_ebuf(p, out, (negate ? "!" : "") + "contains(" + right + ", " +
      left + ")")
}

fn _py_comparison(p, out) {
   p["nbuf"] = ""
   _py_binexpr(p, nil, 4)
   mut str first = to_str(p["nbuf"])
   p["nbuf"] = ""
   def op = _py_take_comp_op(p)
   if int(op[0]) == 0 {
      _py_ebuf(p, out, first)
      return
   }
   if int(op[0]) == 2 || int(op[0]) == 3 {
      _py_emit_membership(p, out, first, int(op[0]) == 3)
      return
   }
   mut str acc = ""
   mut str prev = first
   mut bool firstc = true
   mut bool running = true
   while running {
      if !firstc { acc += " && " }
      firstc = false
      acc += prev + " " + to_str(op[1]) + " "
      p["nbuf"] = ""
      _py_binexpr(p, nil, 4)
      def str right = to_str(p["nbuf"])
      p["nbuf"] = ""
      acc += right
      prev = right
      def next_op = _py_take_comp_op(p)
      if int(next_op[0]) == 2 || int(next_op[0]) == 3 {
         mut str mb = ""
         p["nbuf"] = ""
         _py_emit_membership(p, nil, prev, int(next_op[0]) == 3)
         mb = to_str(p["nbuf"])
         p["nbuf"] = ""
         acc += " && " + mb
         running = false
         break
      }
      if int(next_op[0]) == 1 {
         op[0] = 1
         op[1] = next_op[1]
      } else { running = false }
   }
   _py_ebuf(p, out, acc)
}

fn _py_not_test(p, out) {
   if _py_at_word(p, "not") && _py_word_at_off(p, 1, "in") {
      _py_comparison(p, out)
      return
   }
   if _py_at_word(p, "not") {
      _py_advance(p)
      p["nbuf"] = ""
      _py_not_test(p, nil)
      def str inner = to_str(p["nbuf"])
      p["nbuf"] = ""
      _py_ebuf(p, out, "!(" + inner + ")")
      return
   }
   _py_comparison(p, out)
}

fn _py_and_test(p, out) {
   p["nbuf"] = ""
   _py_not_test(p, nil)
   mut str left = to_str(p["nbuf"])
   p["nbuf"] = ""
   _py_ebuf(p, out, left)
   while _py_at_word(p, "and") {
      _py_advance(p)
      p["nbuf"] = ""
      _py_not_test(p, nil)
      def str r = to_str(p["nbuf"])
      p["nbuf"] = ""
      _py_ebuf(p, out, " && " + r)
   }
}

fn _py_or_test(p, out) {
   p["nbuf"] = ""
   _py_and_test(p, nil)
   mut str left = to_str(p["nbuf"])
   p["nbuf"] = ""
   _py_ebuf(p, out, left)
   while _py_at_word(p, "or") {
      _py_advance(p)
      p["nbuf"] = ""
      _py_and_test(p, nil)
      def str r = to_str(p["nbuf"])
      p["nbuf"] = ""
      _py_ebuf(p, out, " || " + r)
   }
}

fn _py_ternary(p, out) {
   p["nbuf"] = ""
   _py_or_test(p, nil)
   def str body = to_str(p["nbuf"])
   p["nbuf"] = ""
   if _py_at_word(p, "if") {
      _py_advance(p)
      p["nbuf"] = ""
      _py_or_test(p, nil)
      def str cond = to_str(p["nbuf"])
      p["nbuf"] = ""
      if !_py_at_word(p, "else") {
         _py_warn_at(p, int(_py_cur(p)[2]), "unsupported",
            "conditional expression without 'else'")
         _py_ebuf(p, out, body)
         return
      }
      _py_advance(p)
      p["nbuf"] = ""
      _py_ternary(p, nil)
      def str els = to_str(p["nbuf"])
      p["nbuf"] = ""
      _py_ebuf(p, out, cond + " ? " + body + " : " + els)
      return
   }
   _py_ebuf(p, out, body)
}

fn _py_parse_lambda(p, out) {
   def int line = int(_py_cur(p)[2])
   _py_advance(p)
   mut str head = "fn("
   mut bool first = true
   while !_py_at_op(p, ":") && !_py_at_kind(p, _PNTK_EOF) &&
   !_py_at_kind(p, _PNTK_NEWLINE) {
      if !first { head += ", " }
      first = false
      if int(_py_cur(p)[0]) == _PNTK_IDENT {
         head += to_str(_py_cur(p)[1])
         _py_advance(p)
         if _py_at_op(p, "=") {
            head += " = "
            _py_advance(p)
            p["nbuf"] = ""
            _py_expr(p, nil)
            head += to_str(p["nbuf"])
            p["nbuf"] = ""
         }
      } else { _py_advance(p) }
      if _py_at_op(p, ",") { _py_advance(p) } else { break }
   }
   head += "){ "
   if _py_at_op(p, ":") { _py_advance(p) }
   else { _py_warn_at(p, line, "unsupported", "lambda without ':'") }
   p["nbuf"] = ""
   _py_expr(p, nil)
   _py_ebuf(p, out, head + to_str(p["nbuf"]) + " }")
   p["nbuf"] = ""
}

fn _py_expr(p, out) {
   if _py_at_word(p, "lambda") {
      _py_parse_lambda(p, out)
      return
   }
   _py_ternary(p, out)
}

fn _py_skip_comprehension(p, str closer) {
   _py_warn_at(p, int(_py_cur(p)[2]), "unsupported", "comprehension")
   mut int depth = 1
   while depth > 0 && !_py_at_kind(p, _PNTK_EOF) {
      if _py_at_op(p, "[") || _py_at_op(p, "(") || _py_at_op(p, "{") {
         depth += 1
      } elif int(_py_cur(p)[0]) == _PNTK_OP &&
      to_str(_py_cur(p)[1]) == closer {
         depth -= 1
      }
      if depth > 0 { _py_advance(p) }
   }
}

fn _py_atom(p, out) {
   def tok = _py_cur(p)
   if int(tok[0]) == _PNTK_INT || int(tok[0]) == _PNTK_FLT {
      _py_emit_number(p, out, tok)
      _py_advance(p)
      return
   }
   if int(tok[0]) == _PNTK_STR {
      _py_emit_str(p, out, tok)
      _py_advance(p)
      return
   }
   if int(tok[0]) == _PNTK_IDENT {
      if _py_word_eq(tok, "True") { _py_ebuf(p, out, "true") }
      elif _py_word_eq(tok, "False") { _py_ebuf(p, out, "false") }
      elif _py_word_eq(tok, "None") { _py_ebuf(p, out, "nil") }
      else { _py_ebuf(p, out, to_str(tok[1])) }
      _py_advance(p)
      return
   }
   if _py_at_op(p, "(") {
      _py_advance(p)
      _py_ebuf(p, out, "(")
      if !_py_at_op(p, ")") {
         _py_expr(p, out)
         if _py_at_word(p, "for") { _py_skip_comprehension(p, ")") }
         else {
            while _py_at_op(p, ",") {
               _py_ebuf(p, out, ", ")
               _py_advance(p)
               if _py_at_op(p, ")") { break }
               _py_expr(p, out)
            }
         }
      }
      if _py_at_op(p, ")") { _py_advance(p) }
      _py_ebuf(p, out, ")")
      return
   }
   if _py_at_op(p, "[") {
      _py_advance(p)
      _py_ebuf(p, out, "[")
      if !_py_at_op(p, "]") {
         _py_expr(p, out)
         if _py_at_word(p, "for") { _py_skip_comprehension(p, "]") }
         else {
            while _py_at_op(p, ",") {
               _py_ebuf(p, out, ", ")
               _py_advance(p)
               if _py_at_op(p, "]") { break }
               _py_expr(p, out)
            }
         }
      }
      if _py_at_op(p, "]") { _py_advance(p) }
      _py_ebuf(p, out, "]")
      return
   }
   if _py_at_op(p, "{") {
      _py_advance(p)
      _py_ebuf(p, out, "{")
      if !_py_at_op(p, "}") {
         _py_expr(p, out)
         if _py_at_word(p, "for") { _py_skip_comprehension(p, "}") }
         else {
            if _py_at_op(p, ":") {
               _py_ebuf(p, out, ": ")
               _py_advance(p)
               _py_expr(p, out)
            }
            while _py_at_op(p, ",") {
               _py_ebuf(p, out, ", ")
               _py_advance(p)
               if _py_at_op(p, "}") { break }
               _py_expr(p, out)
               if _py_at_op(p, ":") {
                  _py_ebuf(p, out, ": ")
                  _py_advance(p)
                  _py_expr(p, out)
               }
            }
         }
      }
      if _py_at_op(p, "}") { _py_advance(p) }
      _py_ebuf(p, out, "}")
      return
   }
   _py_warn_at(p, int(tok[2]), "unsupported",
      "unexpected token '" + to_str(tok[1]) + "' in expression")
   _py_advance(p)
}

fn _py_parse_type(p) str {
   mut str tb = ""
   mut int depth = 0
   while !_py_at_kind(p, _PNTK_EOF) {
      def tok = _py_cur(p)
      if depth == 0 {
         if int(tok[0]) == _PNTK_OP && (_py_at_op(p, ",") ||
            _py_at_op(p, ")") || _py_at_op(p, "=") || _py_at_op(p, ":")) {
            break
         }
         if int(tok[0]) == _PNTK_NEWLINE || int(tok[0]) == _PNTK_INDENT ||
         int(tok[0]) == _PNTK_DEDENT { break }
      }
      if _py_at_op(p, "[") || _py_at_op(p, "(") { depth += 1 }
      elif _py_at_op(p, "]") || _py_at_op(p, ")") { depth -= 1 }
      if tb.len > 0 && int(tok[0]) == _PNTK_IDENT { tb += " " }
      tb += to_str(tok[1])
      _py_advance(p)
      if depth < 0 { break }
   }
   mut str mapped = "any"
   if tb == "int" { mapped = "int" }
   elif tb == "float" { mapped = "f64" }
   elif tb == "bool" { mapped = "bool" }
   elif tb == "str" { mapped = "string" }
   elif tb == "None" || tb == "NoneType" { mapped = "any" }
   if str.find(tb, "[") >= 0 || str.find(tb, "|") >= 0 ||
   str.find(tb, "(") >= 0 || str.find(tb, ".") >= 0 { mapped = "any" }
   mapped
}

fn _py_skip_to_newline(p) {
   while !_py_at_kind(p, _PNTK_NEWLINE) && !_py_at_kind(p, _PNTK_EOF) &&
   !_py_at_kind(p, _PNTK_INDENT) && !_py_at_kind(p, _PNTK_DEDENT) {
      _py_advance(p)
   }
   if _py_at_kind(p, _PNTK_NEWLINE) { _py_advance(p) }
}

fn _py_skip_suite(p) {
   while !_py_at_op(p, ":") && !_py_at_kind(p, _PNTK_NEWLINE) &&
   !_py_at_kind(p, _PNTK_EOF) { _py_advance(p) }
   if _py_at_op(p, ":") { _py_advance(p) }
   if _py_at_kind(p, _PNTK_NEWLINE) {
      _py_advance(p)
      while _py_at_kind(p, _PNTK_NEWLINE) { _py_advance(p) }
      if _py_at_kind(p, _PNTK_INDENT) {
         _py_advance(p)
         mut int depth = 1
         while depth > 0 && !_py_at_kind(p, _PNTK_EOF) {
            if _py_at_kind(p, _PNTK_INDENT) {
               _py_advance(p)
               depth += 1
            } elif _py_at_kind(p, _PNTK_DEDENT) {
               _py_advance(p)
               depth -= 1
            } else { _py_advance(p) }
         }
      }
   } else { _py_skip_to_newline(p) }
}

fn _py_parse_suite(p) {
   while _py_at_kind(p, _PNTK_NEWLINE) { _py_advance(p) }
   if _py_at_kind(p, _PNTK_INDENT) {
      _py_advance(p)
      p["indent"] = int(p["indent"]) + 1
      while !_py_at_kind(p, _PNTK_DEDENT) && !_py_at_kind(p, _PNTK_EOF) {
         if _py_at_kind(p, _PNTK_NEWLINE) { _py_advance(p) continue }
         _py_parse_stmt(p)
      }
      if _py_at_kind(p, _PNTK_DEDENT) { _py_advance(p) }
      p["indent"] = int(p["indent"]) - 1
   } else {
      p["indent"] = int(p["indent"]) + 1
      _py_parse_simple_stmt(p)
      p["indent"] = int(p["indent"]) - 1
   }
}

fn _py_parse_if(p) {
   _py_advance(p)
   _py_emit(p, "if (")
   _py_expr(p, nil)
   _py_emit(p, to_str(p["nbuf"]) + ") {")
   p["nbuf"] = ""
   _py_flush(p)
   if _py_at_op(p, ":") { _py_advance(p) }
   _py_parse_suite(p)
   while _py_at_word(p, "elif") {
      _py_advance(p)
      _py_emit(p, "} elif (")
      _py_expr(p, nil)
      _py_emit(p, to_str(p["nbuf"]) + ") {")
      p["nbuf"] = ""
      _py_flush(p)
      if _py_at_op(p, ":") { _py_advance(p) }
      _py_parse_suite(p)
   }
   if _py_at_word(p, "else") {
      _py_advance(p)
      _py_emit(p, "} else {")
      _py_flush(p)
      if _py_at_op(p, ":") { _py_advance(p) }
      _py_parse_suite(p)
   }
   _py_emit(p, "}")
   _py_flush(p)
}

fn _py_parse_while(p) {
   _py_advance(p)
   _py_emit(p, "while (")
   _py_expr(p, nil)
   _py_emit(p, to_str(p["nbuf"]) + ") {")
   p["nbuf"] = ""
   _py_flush(p)
   if _py_at_op(p, ":") { _py_advance(p) }
   _py_parse_suite(p)
   if _py_at_word(p, "else") {
      _py_warn_at(p, int(_py_cur(p)[2]), "note", "while-else clause dropped")
      _py_advance(p)
      if _py_at_op(p, ":") { _py_advance(p) }
      _py_skip_suite(p)
   }
   _py_emit(p, "}")
   _py_flush(p)
}

fn _py_parse_targets(p) list {
   mut names = []
   mut bool had_paren = false
   if _py_at_op(p, "(") {
      had_paren = true
      _py_advance(p)
   }
   mut bool running = true
   while names.len < 4 && running {
      def tok = _py_cur(p)
      if int(tok[0]) != _PNTK_IDENT { running = false break }
      names = names.append(to_str(tok[1]))
      _py_advance(p)
      if _py_at_op(p, ",") { _py_advance(p) } else { running = false }
   }
   if had_paren && _py_at_op(p, ")") { _py_advance(p) }
   names
}

fn _py_parse_for(p) {
   def int line = int(_py_cur(p)[2])
   _py_advance(p)
   def names = _py_parse_targets(p)
   if !_py_at_word(p, "in") {
      _py_warn_at(p, line, "unsupported", "malformed for loop")
      _py_skip_suite(p)
      return
   }
   _py_advance(p)
   if _py_at_word(p, "range") {
      def next_tok = p["toks"][int(p["ti"]) + 1]
      if int(next_tok[0]) == _PNTK_OP && to_str(next_tok[1]) == "(" {
         if names.len != 1 {
            _py_warn_at(p, line, "unsupported",
               "for-range with multiple targets")
            _py_skip_suite(p)
            return
         }
         _py_advance(p)
         _py_advance(p)
         mut str a = ""
         mut str b = ""
         mut str s = ""
         p["nbuf"] = ""
         if !_py_at_op(p, ")") { _py_expr(p, nil) }
         a = to_str(p["nbuf"])
         p["nbuf"] = ""
         if _py_at_op(p, ",") {
            _py_advance(p)
            if !_py_at_op(p, ")") { _py_expr(p, nil) }
            b = to_str(p["nbuf"])
            p["nbuf"] = ""
            if _py_at_op(p, ",") {
               _py_advance(p)
               if !_py_at_op(p, ")") { _py_expr(p, nil) }
               s = to_str(p["nbuf"])
               p["nbuf"] = ""
            }
         }
         if _py_at_op(p, ")") { _py_advance(p) }
         mut str start = a == "" ? "0" : a
         mut str stop = b
         if b == "" {
            stop = a == "" ? "0" : a
            start = "0"
         }
         mut str step = s == "" ? "1" : s
         def str name = to_str(names[0])
         _py_emit(p, "for (mut " + name + " = " + start + " " + name +
            " < " + stop + " " + name + " += " + step + ") {")
         _py_flush(p)
         if _py_at_op(p, ":") { _py_advance(p) }
         _py_decl_add(p, name)
         _py_parse_suite(p)
         if _py_at_word(p, "else") {
            _py_warn_at(p, int(_py_cur(p)[2]), "note",
               "for-else clause dropped")
            _py_advance(p)
            if _py_at_op(p, ":") { _py_advance(p) }
            _py_skip_suite(p)
         }
         _py_emit(p, "}")
         _py_flush(p)
         return
      }
   }
   if _py_at_word(p, "enumerate") {
      def next_tok = p["toks"][int(p["ti"]) + 1]
      if int(next_tok[0]) == _PNTK_OP && to_str(next_tok[1]) == "(" {
         if names.len != 2 {
            _py_warn_at(p, line, "unsupported",
               "for-enumerate needs two targets")
            _py_skip_suite(p)
            return
         }
         _py_advance(p)
         _py_advance(p)
         p["nbuf"] = ""
         _py_expr(p, nil)
         def str it = to_str(p["nbuf"])
         p["nbuf"] = ""
         if _py_at_op(p, ")") { _py_advance(p) }
         _py_emit(p, "for " + to_str(names[1]) + ", " + to_str(names[0]) +
            " in " + it + " {")
         _py_flush(p)
         _py_decl_add(p, to_str(names[0]))
         _py_decl_add(p, to_str(names[1]))
         if _py_at_op(p, ":") { _py_advance(p) }
         _py_parse_suite(p)
         if _py_at_word(p, "else") {
            _py_warn_at(p, int(_py_cur(p)[2]), "note",
               "for-else clause dropped")
            _py_advance(p)
            if _py_at_op(p, ":") { _py_advance(p) }
            _py_skip_suite(p)
         }
         _py_emit(p, "}")
         _py_flush(p)
         return
      }
   }
   p["nbuf"] = ""
   _py_expr(p, nil)
   def str it = to_str(p["nbuf"])
   p["nbuf"] = ""
   mut str target_text = ""
   mut int k = 0
   while k < names.len {
      if k > 0 { target_text += ", " }
      target_text += to_str(names[k])
      _py_decl_add(p, to_str(names[k]))
      k += 1
   }
   _py_emit(p, "for " + target_text + " in " + it + " {")
   _py_flush(p)
   if _py_at_op(p, ":") { _py_advance(p) }
   _py_parse_suite(p)
   if _py_at_word(p, "else") {
      _py_warn_at(p, int(_py_cur(p)[2]), "note", "for-else clause dropped")
      _py_advance(p)
      if _py_at_op(p, ":") { _py_advance(p) }
      _py_skip_suite(p)
   }
   _py_emit(p, "}")
   _py_flush(p)
}

fn _py_parse_def(p) {
   def int line = int(_py_cur(p)[2])
   _py_advance(p)
   mut str name = "_anon"
   if int(_py_cur(p)[0]) == _PNTK_IDENT {
      name = to_str(_py_cur(p)[1])
      _py_advance(p)
   }
   _py_emit(p, "fn " + name + "(")
   if _py_at_op(p, "(") {
      _py_advance(p)
      mut bool first = true
      def saved_decls = p["decls"]
      p["decls"] = []
      while !_py_at_op(p, ")") && !_py_at_kind(p, _PNTK_EOF) {
         if _py_at_op(p, ",") { _py_advance(p) continue }
         if !first { _py_emit(p, ", ") }
         first = false
         if _py_at_op(p, "**") {
            _py_advance(p)
            _py_warn_at(p, line, "unsupported", "**kwargs parameter")
            if int(_py_cur(p)[0]) == _PNTK_IDENT { _py_advance(p) }
            continue
         }
         if _py_at_op(p, "*") {
            _py_advance(p)
            _py_emit(p, "...")
            if int(_py_cur(p)[0]) == _PNTK_IDENT {
               _py_emit(p, to_str(_py_cur(p)[1]))
               _py_decl_add(p, to_str(_py_cur(p)[1]))
               _py_advance(p)
            }
            continue
         }
         if int(_py_cur(p)[0]) != _PNTK_IDENT {
            _py_advance(p)
            continue
         }
         def str pname = to_str(_py_cur(p)[1])
         _py_advance(p)
         mut str ty = ""
         if _py_at_op(p, ":") {
            _py_advance(p)
            ty = _py_parse_type(p)
         }
         mut str defv = ""
         if _py_at_op(p, "=") {
            _py_advance(p)
            p["nbuf"] = ""
            _py_expr(p, nil)
            defv = to_str(p["nbuf"])
            p["nbuf"] = ""
         }
         if ty.len > 0 { _py_emit(p, ty + " ") }
         _py_emit(p, pname)
         if defv.len > 0 { _py_emit(p, " = " + defv) }
         _py_decl_add(p, pname)
      }
      if _py_at_op(p, ")") { _py_advance(p) }
      _py_emit(p, ") ")
      mut str ret = "any"
      if _py_at_op(p, "->") {
         _py_advance(p)
         ret = _py_parse_type(p)
      }
      _py_emit(p, ret + " {")
      _py_flush(p)
      if _py_at_op(p, ":") { _py_advance(p) }
      _py_parse_suite(p)
      _py_emit(p, "}")
      _py_flush(p)
      p["decls"] = saved_decls
   } else {
      _py_emit(p, ") any {")
      _py_flush(p)
      if _py_at_op(p, ":") { _py_advance(p) }
      _py_parse_suite(p)
      _py_emit(p, "}")
      _py_flush(p)
   }
}

fn _py_parse_return(p) {
   _py_advance(p)
   _py_emit(p, "return")
   if !_py_at_kind(p, _PNTK_NEWLINE) && !_py_at_kind(p, _PNTK_EOF) &&
   !_py_at_kind(p, _PNTK_DEDENT) && !_py_at_op(p, ";") {
      _py_emit(p, " ")
      p["nbuf"] = ""
      _py_expr(p, nil)
      mut str first = to_str(p["nbuf"])
      p["nbuf"] = ""
      if _py_at_op(p, ",") {
         mut str val = "[" + first
         while _py_at_op(p, ",") {
            _py_advance(p)
            if _py_at_kind(p, _PNTK_NEWLINE) ||
            _py_at_kind(p, _PNTK_DEDENT) || _py_at_kind(p, _PNTK_EOF) ||
            _py_at_op(p, ";") { break }
            p["nbuf"] = ""
            _py_expr(p, nil)
            val += ", " + to_str(p["nbuf"])
            p["nbuf"] = ""
         }
         _py_emit(p, val + "]")
      } else { _py_emit(p, first) }
   }
   while _py_at_op(p, ";") { _py_advance(p) }
   if _py_at_kind(p, _PNTK_NEWLINE) { _py_advance(p) }
   _py_flush(p)
}

fn _py_take_aug(p) list {
   def tok = _py_cur(p)
   if int(tok[0]) != _PNTK_OP { return [0, ""] }
   def str s = to_str(tok[1])
   for op in ["+=", "-=", "*=", "**=", "/=", "%="] {
      if s == to_str(op) {
         _py_advance(p)
         return [1, " " + s + " "]
      }
   }
   if s == "//=" {
      _py_advance(p)
      return [1, " /= "]
   }
   if s == ">>=" || s == "<<=" || s == "&=" || s == "|=" || s == "^=" {
      _py_advance(p)
      return [2, str._substr(s, 0, s.len - 1)]
   }
   if s == "@=" {
      _py_warn_at(p, int(tok[2]), "unsupported", "'@=' augmented assignment")
      _py_advance(p)
      return [1, ""]
   }
   [0, ""]
}

fn _py_is_bare_ident(str text) bool {
   if text.len == 0 || !_is_alpha(load8(text, 0)) { return false }
   mut i = 1
   while i < text.len {
      if !_is_alnum(load8(text, i)) { return false }
      i += 1
   }
   true
}

fn _py_parse_simple_stmt(p) {
   p["nbuf"] = ""
   _py_expr(p, nil)
   def str first = to_str(p["nbuf"])
   p["nbuf"] = ""
   if _py_at_op(p, "=") {
      _py_advance(p)
      p["nbuf"] = ""
      _py_expr(p, nil)
      def str val = to_str(p["nbuf"])
      p["nbuf"] = ""
      if _py_is_bare_ident(first) {
         if !_py_decl_known(p, first) {
            _py_emit(p, "mut ")
            _py_decl_add(p, first)
         }
      }
      _py_emit(p, first + " = " + val)
   } else {
      def aug = _py_take_aug(p)
      if int(aug[0]) != 0 {
         p["nbuf"] = ""
         _py_expr(p, nil)
         def str val = to_str(p["nbuf"])
         p["nbuf"] = ""
         if int(aug[0]) == 2 {
            if _py_is_bare_ident(first) {
               _py_emit(p, first + " = " + first + " " + to_str(aug[1]) +
                  " (" + val + ")")
            } else {
               _py_warn_at(p, int(_py_cur(p)[2]), "unsupported",
                  "bitwise compound assignment to a complex target")
            }
         } else { _py_emit(p, first + to_str(aug[1]) + val) }
      } elif _py_at_op(p, ",") {
         mut str tup = first
         mut int ntargets = 1
         mut bool all_new = _py_is_bare_ident(first)
         while _py_at_op(p, ",") {
            _py_advance(p)
            if _py_at_op(p, "=") { break }
            p["nbuf"] = ""
            _py_expr(p, nil)
            def str e = to_str(p["nbuf"])
            p["nbuf"] = ""
            tup += ", " + e
            ntargets += 1
            if !_py_is_bare_ident(e) || _py_decl_known(p, e) {
               all_new = false
            }
         }
         if _py_at_op(p, "=") && ntargets > 1 {
            _py_advance(p)
            p["nbuf"] = ""
            _py_expr(p, nil)
            mut str val = to_str(p["nbuf"])
            p["nbuf"] = ""
            while _py_at_op(p, ",") {
               _py_advance(p)
               p["nbuf"] = ""
               _py_expr(p, nil)
               val += ", " + to_str(p["nbuf"])
               p["nbuf"] = ""
            }
            if all_new {
               _py_emit(p, "mut ")
               for name in str.split(tup, ",") {
                  def trimmed = str.strip(str(name))
                  if trimmed.len > 0 { _py_decl_add(p, trimmed) }
               }
            }
            _py_emit(p, tup + " = " + val)
         } else { _py_emit(p, tup) }
      } else { _py_emit(p, first) }
   }
   while _py_at_op(p, ";") { _py_advance(p) }
   if _py_at_kind(p, _PNTK_NEWLINE) { _py_advance(p) }
   _py_flush(p)
}

fn _py_parse_stmt(p) {
   while _py_at_kind(p, _PNTK_NEWLINE) { _py_advance(p) }
   def tok = _py_cur(p)
   if int(tok[0]) == _PNTK_EOF || int(tok[0]) == _PNTK_DEDENT { return }
   if int(tok[0]) == _PNTK_IDENT {
      def str word = to_str(tok[1])
      if word == "if" { _py_parse_if(p) return }
      if word == "while" { _py_parse_while(p) return }
      if word == "for" { _py_parse_for(p) return }
      if word == "def" { _py_parse_def(p) return }
      if word == "return" { _py_parse_return(p) return }
      if word == "break" || word == "continue" {
         _py_advance(p)
         _py_emit(p, word)
         while _py_at_op(p, ";") { _py_advance(p) }
         if _py_at_kind(p, _PNTK_NEWLINE) { _py_advance(p) }
         _py_flush(p)
         return
      }
      if word == "pass" {
         _py_advance(p)
         _py_emit(p, "; pass")
         while _py_at_op(p, ";") { _py_advance(p) }
         if _py_at_kind(p, _PNTK_NEWLINE) { _py_advance(p) }
         _py_flush(p)
         return
      }
      if word == "class" {
         _py_warn_at(p, int(tok[2]), "unsupported", "class definition")
         _py_skip_suite(p)
         return
      }
      if word == "try" || word == "with" || word == "raise" {
         _py_warn_at(p, int(tok[2]), "unsupported",
            "'" + word + "' statement")
         _py_skip_suite(p)
         return
      }
      if word == "import" || word == "from" {
         _py_warn_at(p, int(tok[2]), "note", "import dropped")
         _py_skip_to_newline(p)
         return
      }
      if word == "global" || word == "nonlocal" {
         _py_warn_at(p, int(tok[2]), "note", "'" + word + "' dropped")
         _py_skip_to_newline(p)
         return
      }
      if word == "assert" {
         _py_warn_at(p, int(tok[2]), "note", "assert dropped")
         _py_skip_to_newline(p)
         return
      }
      if word == "del" {
         _py_advance(p)
         _py_emit(p, "del ")
         if !_py_at_kind(p, _PNTK_NEWLINE) { _py_expr(p, nil) }
         while _py_at_op(p, ";") { _py_advance(p) }
         if _py_at_kind(p, _PNTK_NEWLINE) { _py_advance(p) }
         _py_flush(p)
         return
      }
      if word == "elif" || word == "else" || word == "except" ||
      word == "finally" {
         _py_skip_to_newline(p)
         return
      }
   }
   _py_parse_simple_stmt(p)
}

fn _py_parse_top(p) {
   while !_py_at_kind(p, _PNTK_EOF) {
      if _py_at_kind(p, _PNTK_NEWLINE) || _py_at_kind(p, _PNTK_INDENT) ||
      _py_at_kind(p, _PNTK_DEDENT) {
         _py_advance(p)
         continue
      }
      def tok = _py_cur(p)
      if int(tok[0]) == _PNTK_IDENT {
         def str word = to_str(tok[1])
         if word == "def" { _py_parse_def(p) continue }
         if word == "class" {
            _py_warn_at(p, int(tok[2]), "unsupported", "class definition")
            _py_skip_suite(p)
            continue
         }
         if word == "import" || word == "from" {
            _py_warn_at(p, int(tok[2]), "note", "import dropped")
            _py_skip_to_newline(p)
            continue
         }
         if word == "global" || word == "nonlocal" {
            _py_warn_at(p, int(tok[2]), "note", "'" + word + "' dropped")
            _py_skip_to_newline(p)
            continue
         }
      }
      def saved_out = p["out"]
      def int saved_indent = int(p["indent"])
      p["out"] = []
      p["indent"] = 1
      _py_parse_stmt(p)
      for part in p["out"] { p["main"] = p["main"].append(to_str(part)) }
      p["out"] = saved_out
      p["indent"] = saved_indent
   }
}

fn py_convert(str src) list {
   "Convert a practical Python subset to Nytrix text."
   def list toks = _py_lex(src)
   def p = {"toks": toks, "nt": toks.len, "ti": 0, "out": [], "ln": "",
      "warn": "", "indent": 0, "errors": 0, "main": [], "decls": [],
      "noted_truediv": false, "nbuf": ""}
   _py_parse_top(p)
   mut str text = str.join(p["out"], "")
   if p["main"].len > 0 {
      text += "#main {\n" + str.join(p["main"], "") + "}\n"
   }
   [int(p["errors"]) == 0 ? 0 : 1, text]
}

fn c_convert(str src) list {
   "Lower scalar NYR from the C frontend into Ny functions."
   def ops = {"add.i64":"+","sub.i64":"-","mul.i64":"*","div.i64":"/",
      "mod.i64":"%","and.i64":"&","or.i64":"|","xor.i64":"^",
      "shl.i64":"<<","sar.i64":">>"}
   mut lines = [";; NYC C frontend -> typed NYIR -> validated NYR -> Ny","use core",""]
   mut count = 0
   mut folded = dict(32)
   mut compact = false
   mut result = ""
   mut signature = ""
   mut ty = ""
   mut params = 0
   mut locals = 0
   mut values = 0
   mut body = []
   for raw in str.split(src,"\n") {
      def line = str.strip(raw)
      if line == "" { continue }
      if str.startswith(line,";; c2ny source_functions=") {
         lines = lines.append(line).append("")
         continue
      }
      if str.startswith(line,";;") { continue }
      if signature == "" {
         if !str.startswith(line,"pub fn ") && !str.startswith(line,"fn ") { return [1,""] }
         signature = str.startswith(line,"pub ") ? str._substr(line,4,line.len) : line
         def parts = str.split(signature,") ")
         if parts.len != 2 { return [1,""] }
         ty = str.split(parts[1]," ")[0]
         params = str.find(signature,"()") >= 0 ? 0 : str.split(parts[0],",").len
         folded = dict(32)
         compact = params <= 8
         result = ""
         locals = params
         values = 0
         body = []
         continue
      }
      if line == "}" {
         if result == "" { return [1,""] }
         lines = lines.append(signature)
         if compact && body.len <= 16 && folded.contains(result) {
            lines = lines.append("  return "+folded[result]).append("}").append("")
            count += 1
            signature = ""
            continue
         }
         mut i = 0
         while i < locals {
            lines = lines.append("  mut "+ty+" local"+to_str(i)+" = 0")
            i += 1
         }
         i = 0
         while i < params {
            lines = lines.append("  local"+to_str(i)+" = p"+to_str(i))
            i += 1
         }
         i = 0
         while i < values {
            lines = lines.append("  mut "+ty+" v"+to_str(i)+" = 0")
            i += 1
         }
         for stmt in body { lines = lines.append(stmt) }
         lines = lines.append("}").append("")
         signature = ""
         count += 1
         continue
      }
      def f = str.split(str.str_replace(str.str_replace(line,"%",""),",","")," ")
      if f.len == 2 && f[0] == "ret" {
         result = f[1]
         body = body.append("  return "+f[1])
         continue
      }
      if f.len == 3 && f[0] == "store.local" {
         compact = false
         def slot = str.atoi(f[1])
         if slot < 0 || slot >= 1024 { return [1,""] }
         locals = max(locals,slot+1)
         body = body.append("  local"+f[1]+" = "+f[2])
         continue
      }
      if f.len < 4 || f[0] != "v"+to_str(values) || f[1] != "=" { return [1,""] }
      values += 1
      mut expr = f[3]
      if f[2] == "load.local" {
         def slot = str.atoi(f[3])
         if slot < 0 || slot >= 1024 { return [1,""] }
         locals = max(locals,slot+1)
         expr = "local"+f[3]
      } elif f.len == 5 && ops.contains(f[2]) {
         expr = f[3]+" "+ops[f[2]]+" "+f[4]
      } elif f[2] != "const.i64" && f[2] != "copy" { return [1,""] }
      if compact && values <= 16 {
         mut leaf = ""
         if f[2] == "load.local" && str.atoi(f[3]) < params { leaf = "p"+f[3] }
         elif f[2] == "const.i64" { leaf = f[3] }
         elif f[2] == "copy" { leaf = folded.get(f[3],"") }
         elif f.len == 5 && folded.contains(f[3]) && folded.contains(f[4]) {
            leaf = "("+folded[f[3]]+" "+ops[f[2]]+" "+folded[f[4]]+")"
         }
         if leaf.len == 0 || leaf.len >= 512 { compact = false }
         else { folded[f[0]] = leaf }
      }
      body = body.append("  "+f[0]+" = "+expr)
   }
   if count == 0 || signature != "" { return [1,""] }
   lines = lines.append(";; c2ny ny_scalar_emitted="+to_str(count)+" ny_scalar_skipped=0")
   lines = lines.append(";; c2ny note: u64 lowering is limited to accepted typed NYIR bodies; functions with unverified wide constants remain withheld")
   [0,str.join(lines,"\n")+"\n"]
}
