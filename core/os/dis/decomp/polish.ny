;; Keywords: decompiler polish struct fields globals naming
;; Output polish shared by every front-end, applied to the emitted Ny text:
;;  - memory behind a pointer parameter becomes a field access: `load32(arg0 + 0x10)` -> `arg0->d10`,
;;    `store64(arg1 + 8, v)` -> `arg1->q8 = v` (b/w/d/q = 1/2/4/8 bytes, offset in hex);
;;  - fixed addresses inside data segments become named globals: `store64(0x70d98, v)` -> `qword_70d98 = v`,
;;    using the symbol table name when there is one.
;; A parameter that the function reassigns is left alone, since it no longer names one object.
module core.os.dis.decomp.polish(fields, globals, fold_masks)
use core
use core.str as str

fn _ident(int c) bool { (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 }

fn _close(str t, int open) int {
   mut depth = 0
   mut i = open
   mut inq = false
   while i < t.len {
      def c = load8(t, i)
      if inq {
         if c == 92 { i += 1 }
         if c == 34 { inq = false }
         i += 1
         continue
      }
      if c == 34 { inq = true }
      if c == 40 { depth += 1 }
      if c == 41 {
         depth -= 1
         if depth == 0 { return i }
      }
      i += 1
   }
   -1
}

fn _top_comma(str t) int {
   mut depth = 0
   mut i = 0
   mut inq = false
   while i < t.len {
      def c = load8(t, i)
      if inq {
         if c == 92 { i += 1 }
         if c == 34 { inq = false }
         i += 1
         continue
      }
      if c == 34 { inq = true }
      if c == 40 || c == 91 { depth += 1 }
      if c == 41 || c == 93 { depth -= 1 }
      if c == 44 && depth == 0 { return i }
      i += 1
   }
   -1
}

fn _prefix(int w) str { w == 1 ? "b" : (w == 2 ? "w" : (w == 4 ? "d" : "q")) }

fn _gprefix(int w) str { w == 1 ? "byte" : (w == 2 ? "word" : (w == 4 ? "dword" : "qword")) }

fn _is_hex(str s) bool {
   if s.len < 3 || load8(s, 0) != 48 || load8(s, 1) != 120 { return false }
   mut i = 2
   while i < s.len {
      def c = load8(s, i)
      if !((c >= 48 && c <= 57) || (c >= 97 && c <= 102)) { return false }
      i += 1
   }
   true
}

fn _is_dec(str s) bool {
   if s.len == 0 { return false }
   mut i = 0
   while i < s.len {
      def c = load8(s, i)
      if c < 48 || c > 57 { return false }
      i += 1
   }
   true
}

fn _num(str s) int { _is_hex(s) ? str.parse_int(str._substr(s, 2, s.len), 16) : str.parse_int(s, 10) }

;; `base` or `base + off` where base is `argK`, a single-assignment temp `tN`, or a field chain on one of them.
fn _arg_off(str a) list {
   def t = str.strip(a)
   if t.len < 2 { return [] }
   mut e = 0
   while e < t.len && load8(t, e) != 32 { e += 1 }
   def base = str._substr(t, 0, e)
   def lead = load8(base, 0)
   mut rootlen = 0
   while rootlen < base.len && _ident(load8(base, rootlen)) { rootlen += 1 }
   def root = str._substr(base, 0, rootlen)
   mut ok = false
   if str._substr(root, 0, 3) == "arg" && root.len > 3 && _is_dec(str._substr(root, 3, root.len)) { ok = true }
   if lead == 116 && root.len > 1 && _is_dec(str._substr(root, 1, root.len)) { ok = true }
   if !ok { return [] }
   ;; the rest of the base must be `->field` links only
   mut r = rootlen
   while r < base.len {
      if str._substr(base, r, r + 2) != "->" { return [] }
      r += 2
      if r >= base.len || !_ident(load8(base, r)) { return [] }
      while r < base.len && _ident(load8(base, r)) { r += 1 }
   }
   if e == t.len { return [base, 0, root] }
   if str._substr(t, e, e + 3) != " + " { return [] }
   def rest = str._substr(t, e + 3, t.len)
   if !(_is_hex(rest) || _is_dec(rest)) { return [] }
   [base, _num(rest), root]
}

fn _count(str text, str needle) int {
   mut n = 0
   mut at = 0
   while true {
      def p = str.find(str._substr(text, at, text.len), needle)
      if p < 0 { break }
      n += 1
      at = at + p + needle.len
      if n > 2 { break }
   }
   n
}

fn _stable(str text, str root) bool {
   if str._substr(root, 0, 3) == "arg" { return !_assigned(text, root) }
   _count(text, root + " = ") == 1 && str.find(text, root + " += ") < 0 && str.find(text, root + " -= ") < 0
}

fn _assigned(str text, str name) bool {
   str.find(text, name + " = ") >= 0 || str.find(text, name + " += ") >= 0 || str.find(text, name + " -= ") >= 0 || str.find(text, name + " <<= ") >= 0
}

;; The replacement for a memory operand, or "" when it is not a recognised field or global.
fn _target(str text, str addr, int w, list segs, dict syms) str {
   def a = str.strip(addr)
   if _is_hex(a) {
      def v = _num(a)
      mut si = 0
      mut inside = false
      while si < segs.len {
         def s = segs[si]
         if v >= int(s[0]) && v < int(s[1]) { inside = true }
         si += 1
      }
      if !inside { return "" }
      def known = str(syms.get(to_str(v), ""))
      if known.len > 0 { return known }
      return _gprefix(w) + "_" + str.to_hex(v, 0)
   }
   def ao = _arg_off(a)
   if ao.len == 0 { return "" }
   if !_stable(text, str(ao[2])) { return "" }
   str(ao[0]) + "->" + _prefix(w) + str.to_hex(int(ao[1]), 0)
}

fn _rewrite(str text, str whole, list segs, dict syms) str {
   mut b = str.Builder(text.len + 64)
   mut i = 0
   while i < text.len {
      def c = load8(text, i)
      mut w = 0
      mut is_store = false
      if (c == 108 || c == 115) && (i == 0 || !_ident(load8(text, i - 1))) {
         def h6 = str._substr(text, i, i + 6)
         def h7 = str._substr(text, i, i + 7)
         def h8 = str._substr(text, i, i + 8)
         if h6 == "load8(" {
            w = 1
         } elif h7 == "load16(" {
            w = 2
         } elif h7 == "load32(" {
            w = 4
         } elif h7 == "load64(" {
            w = 8
         } elif h7 == "store8(" {
            w = 1
            is_store = true
         } elif h8 == "store16(" {
            w = 2
            is_store = true
         } elif h8 == "store32(" {
            w = 4
            is_store = true
         } elif h8 == "store64(" {
            w = 8
            is_store = true
         }
      }
      if w == 0 {
         b = str.builder_append_byte(b, c)
         i += 1
         continue
      }
      def open = i + (is_store ? (w == 1 ? 6 : 7) : (w == 1 ? 5 : 6))
      def close = _close(text, open)
      if close < 0 {
         b = str.builder_append_byte(b, c)
         i += 1
         continue
      }
      def inner = _rewrite(str._substr(text, open + 1, close), whole, segs, syms)
      def head = str._substr(text, i, open + 1)
      if !is_store {
         def tgt = _target(whole, inner, w, segs, syms)
         if tgt.len > 0 {
            b = str.builder_append(b, tgt)
         } else {
            b = str.builder_append(b, head + inner + ")")
         }
         i = close + 1
         continue
      }
      def comma = _top_comma(inner)
      def after = close + 1
      mut done = false
      if comma > 0 && (after >= text.len || load8(text, after) == 10) {
         def tgt = _target(whole, str._substr(inner, 0, comma), w, segs, syms)
         if tgt.len > 0 {
            b = str.builder_append(b, tgt + " = " + str.strip(str._substr(inner, comma + 1, inner.len)))
            done = true
         }
      }
      if !done { b = str.builder_append(b, head + inner + ")") }
      i = after
   }
   str.builder_to_str(b)
}

fn fields(str text, list segs, dict syms) str {
   "Rewrite pointer-parameter and fixed-address memory operands into field and global names."
   _rewrite(text, text, segs, syms)
}

fn globals(str text, list segs, dict syms) str { fields(text, segs, syms) }

;; `3 & 0xff` left behind by constant propagation: a literal already inside the mask needs no mask.
fn fold_masks(str text) str {
   mut b = str.Builder(text.len)
   mut i = 0
   while i < text.len {
      def c = load8(text, i)
      if c >= 48 && c <= 57 && (i == 0 || !_ident(load8(text, i - 1))) {
         mut j = i
         while j < text.len && load8(text, j) >= 48 && load8(text, j) <= 57 { j += 1 }
         def lit = str._substr(text, i, j)
         if j + 8 <= text.len && str._substr(text, j, j + 3) == " & " && lit.len <= 9 && load8(text, i) != 48 {
            mut k = j + 3
            if str._substr(text, k, k + 2) == "0x" {
               mut e = k + 2
               while e < text.len && _ident(load8(text, e)) { e += 1 }
               def mk = str._substr(text, k, e)
               def v = str.parse_int(lit, 10)
               if (mk == "0xff" && v <= 255) || (mk == "0xffff" && v <= 65535) || (mk == "0xffffffff" && v <= 4294967295) {
                  b = str.builder_append(b, lit)
                  i = e
                  continue
               }
            }
         }
         b = str.builder_append(b, lit)
         i = j
         continue
      }
      b = str.builder_append_byte(b, c)
      i += 1
   }
   str.builder_to_str(b)
}
