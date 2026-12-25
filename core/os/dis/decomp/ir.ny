;; Keywords: decompiler ir lift ssa liveness structuring x86-64 aarch64 riscv64
;; The one decompiler IR and middle-end. Every architecture is a front-end that lowers a decoded
;; instruction into the same block-local statements and expressions, so flag recovery, slot promotion,
;; copy propagation, liveness, loop/if structuring and Ny emission are written once.
;;   front-ends : x86-64 (the body of _lift_insn), AArch64 (a64.ny) and RISC-V RV64GC (rv64.ny);
;;                the last two decode to shared semantic forms that _lift_a64 lowers.
;;   IR         : ["c" n] ["v" name] ["sp" off] ["op" name a b] ["un" name a] ["zx" bits a] ["sx" bits a]
;;                ["ld" bytes addr] ["sel" c a b] ["callx" name _ args...]; lazy flags via _set_flags/_cc_cond.
;;   ABI model  : abstract registers rdi,rsi,rdx,rcx,r8,r9,... are argument slots, rax is the result,
;;                so a new architecture only maps its registers onto these names (see _a_var).
;;   Adding one : write <arch>.ny returning [mnemonic, text, semantic form, size], add its family to
;;                core.ny::_risc_arch and its row source to elf.ny::_decode_target_bytes.
;; References:
;; - core.os.dis.decomp
module core.os.dis.decomp.ir *
use core
use core.str as str
use core.os.disasm as dasm
use core.os.dis.decomp.a64 as a64
use core.os.dis.decomp.rv64 as rv64
use core.os.dis.decomp.arm32 as arm32

;; ---------------------------------------------------------------- state
;; Block-local symbolic state. Within a block every register read sees the
;; block-entry value (or a temp), so assignments are a parallel copy at the
;; end of the block.
mut _ir_vals = dict()
mut _ir_stmts = []
mut _ir_tmp = 0
mut _ir_fail = ""
mut _ir_trace = 0
mut _ir_promote = dict()
mut _ir_abi = ""
mut _ir_arch = "x86_64"
mut _ir_names = dict()
mut _ir_fdesc = []
mut _ir_wide = false
mut _ir_slotlog = []
mut _ir_out = []
mut _ir_visited = dict()
mut _ir_goto = dict()
mut _ir_lcont = dict()
mut _ir_lstack = []
mut _ir_blocks = []
mut _ir_term = []
mut _ir_idom = []
mut _ir_ipdom = []
mut _ir_succ = []
mut _ir_lheader = dict()
mut _ir_latches = dict()
mut _ir_aidx = dict()
mut _ir_retval = false
mut _ir_nlabels = 0
mut _ir_addrs = []
mut _ir_preds = []
mut _ir_dup = 0
mut opts_lenient = true
mut _ir_arity_user = dict()
mut _ir_facts = []
mut _last_live_in = []

fn _tr(str msg) int {
   if _ir_trace == 1 { print("IRTRACE " + msg) }
   0
}

fn _bi(int x) int { __box_i64(x) }

;; Re-tag an int list: values read back from containers may be raw words.
fn _clean_ints(list xs) list {
   mut out = []
   mut i = 0
   while i < xs.len {
      def el = xs[i]
      def tv = str.parse_int(to_str(el), 10)
      out = out.append(tv)
      i += 1
   }
   out
}

fn _row_add(list rows, int idx, int val) list {
   def cur = rows[idx]
   mut nl = []
   mut q = 0
   while q < cur.len {
      def el = cur[q]
      nl = nl.append(el)
      q += 1
   }
   nl = nl.append(val)
   rows.set(idx, nl)
}

fn _latch_add(list cur, int val) list {
   mut nl = []
   mut q = 0
   while q < cur.len {
      def el = cur[q]
      nl = nl.append(el)
      q += 1
   }
   nl = nl.append(val)
   nl
}

fn _fail(str why) int {
   if _ir_fail.len == 0 { _ir_fail = why }
   0
}

;; ---------------------------------------------------------------- registers
fn _reg_lists() list {
   [
      ["rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15"],
      ["eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi", "r8d", "r9d", "r10d", "r11d", "r12d", "r13d", "r14d", "r15d"],
      ["ax", "cx", "dx", "bx", "sp", "bp", "si", "di", "r8w", "r9w", "r10w", "r11w", "r12w", "r13w", "r14w", "r15w"],
      ["al", "cl", "dl", "bl", "spl", "bpl", "sil", "dil", "r8b", "r9b", "r10b", "r11b", "r12b", "r13b", "r14b", "r15b"],
   ]
}

fn _list_index(list xs, str name) int {
   mut i = 0
   while i < xs.len {
      if xs[i] == name { return i }
      i += 1
   }
   -1
}

;; Returns [canon, bits, shift] or [] when `name` is not a general register.
fn _reg_info(str name) list {
   def tabs = _reg_lists()
   mut t = 0
   while t < 4 {
      def k = _list_index(tabs[t], name)
      if k >= 0 {
         def bits = t == 0 ? 64 : (t == 1 ? 32 : (t == 2 ? 16 : 8))
         return [tabs[0][k], bits, 0]
      }
      t += 1
   }
   if name == "ah" { return ["rax", 8, 8] }
   if name == "ch" { return ["rcx", 8, 8] }
   if name == "dh" { return ["rdx", 8, 8] }
   if name == "bh" { return ["rbx", 8, 8] }
   []
}

;; ---------------------------------------------------------------- expressions
;; ["c", n] ["v", name] ["sp", off] ["op", name, a, b] ["un", name, a]
;; ["zx", bits, a] ["sx", bits, a] ["ld", bytes, addr] ["sel", c, a, b]
;; ["call", name, args] ["u"]
fn _c(int n) list { ["c", n + 0] }

fn _v(str name) list { ["v", name] }

fn _tag(any e) str { is_list(e) && e.len > 0 ? str(e[0]) : "" }

fn _is_c(any e) bool { _tag(e) == "c" }

fn _cv(any e) int { int(e[1]) }

fn _mask_for(int bits) int {
   if bits >= 64 { return -1 }
   (1 << bits) - 1
}

fn _fits(int n) bool { n < 1099511627776 && n > -1099511627776 }

fn _is_arith_ring(str op) bool {
   op == "add" || op == "sub" || op == "mul" || op == "and" || op == "or" || op == "xor" || op == "shl"
}

;; Remove zx/sx wrappers that cannot change the low `bits` bits of a ring op.
fn _strip_low(any e, int bits) any {
   def t = _tag(e)
   if t == "zx" || t == "sx" {
      if int(e[1]) >= bits { return _strip_low(e[2], bits) }
      return e
   }
   if t == "op" && _is_arith_ring(str(e[1])) {
      def a = _strip_low(e[2], bits)
      def b = str(e[1]) == "shl" ? e[3] : _strip_low(e[3], bits)
      return ["op", e[1], a, b]
   }
   if t == "un" && (str(e[1]) == "neg" || str(e[1]) == "not") {
      return ["un", e[1], _strip_low(e[2], bits)]
   }
   e
}

fn _w32(any e) any {
   "Force an explicit 32-bit truncation node (the simplifier may otherwise strip it under wrapping arithmetic)."
   if _tag(e) == "zx" && int(e[1]) <= 32 { return e }
   if _tag(e) == "c" { return _c(_cv(e) & 4294967295) }
   ["zx", 32, e]
}

fn _zx(int bits, any e0) any {
   if bits >= 64 { return e0 }
   def e = _strip_low(e0, bits)
   def t = _tag(e)
   if t == "c" { return _c(_cv(e) & _mask_for(bits)) }
   if t == "zx" && int(e[1]) <= bits { return e }
   if t == "ld" && int(e[1]) * 8 <= bits { return e }
   if t == "sel" {
      def km = _known_max(e)
      if km >= 0 && km <= _mask_for(bits) { return e }
   }
   if t == "op" && str(e[1]) == "and" && _is_c(e[3]) && _cv(e[3]) >= 0 && _cv(e[3]) <= _mask_for(bits) { return e }
   if t == "op" && str(e[1]) == "and" && _is_c(e[3]) {
      def k = _cv(e[3]) & _mask_for(bits)
      if k == 0 { return _c(0) }
      return _mk("and", e[2], _c(k))
   }
   if t == "op" && (str(e[1]) == "or" || str(e[1]) == "xor") {
      ;; the low bits of a bitwise op depend only on the low bits of its operands
      def l = _zx(bits, e[2])
      def r = _zx(bits, e[3])
      if _is_c(l) && _cv(l) == 0 { return r }
      if _is_c(r) && _cv(r) == 0 { return l }
      return ["op", e[1], l, r]
   }
   if t == "op" && str(e[1]) == "and" {
      return _mk("and", _zx(bits, e[2]), _zx(bits, e[3]))
   }
   ["zx", bits, e]
}

fn _sx(int bits, any e0) any {
   if bits >= 64 { return e0 }
   def e = _strip_low(e0, bits)
   def t = _tag(e)
   if t == "c" {
      def m = e[1] & _mask_for(bits)
      def half = 1 << (bits - 1)
      return _c(m >= half ? m - (1 << bits) : m)
   }
   if t == "sx" && int(e[1]) <= bits { return e }
   ["sx", bits, e]
}

fn _sp_add(any a, int n) any { ["sp", int(a[1]) + n] }

fn _bits_of_mask(int m) int {
   mut n = 0
   mut v = m
   while v > 0 { n += 1 v = v >> 1 }
   n
}

;; Upper bound of an unsigned expression, or -1 when unknown.
fn _known_max(any e) int {
   def t = _tag(e)
   if t == "c" { return _cv(e) >= 0 ? _cv(e) : -1 }
   if t == "zx" { return _mask_for(int(e[1])) }
   if t == "ld" { return int(e[1]) < 8 ? _mask_for(int(e[1]) * 8) : -1 }
   if t == "op" && str(e[1]) == "shr" && _is_c(e[3]) && _cv(e[3]) >= 0 && _cv(e[3]) < 64 {
      def base = _known_max(e[2])
      if base >= 0 { return base >> _cv(e[3]) }
   }
   if t == "sel" {
      def x = _known_max(e[2])
      def y = _known_max(e[3])
      if x >= 0 && y >= 0 { return x > y ? x : y }
      return -1
   }
   if t == "op" && str(e[1]) == "and" {
      def x = _known_max(e[2])
      def y = _known_max(e[3])
      if x >= 0 && y >= 0 { return x < y ? x : y }
      if x >= 0 { return x }
      if y >= 0 { return y }
   }
   if t == "op" && (str(e[1]) == "or" || str(e[1]) == "xor") {
      def x = _known_max(e[2])
      def y = _known_max(e[3])
      if x >= 0 && y >= 0 {
         def m = x > y ? x : y
         return _mask_for(_bits_of_mask(m))
      }
   }
   -1
}

fn _bare(any e) any {
   mut x = e
   while _tag(x) == "sx" || _tag(x) == "zx" { x = x[2] }
   x
}

;; (x * M >> K) - (x >> 31)  with M = ceil(2^K / d)  is the signed 32-bit  x / d
fn _magic_sdiv(any a0, any b0) any {
   def a = _tag(a0) == "zx" && int(a0[1]) == 32 ? a0[2] : a0
   def b = _tag(b0) == "zx" && int(b0[1]) == 32 ? b0[2] : b0
   if _tag(a) != "op" || _tag(b) != "op" { return nil }
   def sa = str(a[1])
   def sb = str(b[1])
   if (sa != "sar" && sa != "shr") || (sb != "sar" && sb != "shr") { return nil }
   if !_is_c(a[3]) || !_is_c(b[3]) || _cv(b[3]) != 31 { return nil }
   def k = _cv(a[3])
   def m = a[2]
   if k < 32 || k > 40 || _tag(m) != "op" || str(m[1]) != "mul" || !_is_c(m[3]) { return nil }
   def mc = _cv(m[3])
   if mc <= 1 || mc >= 4294967296 { return nil }
   if !_same(_bare(m[2]), _bare(b[2])) { return nil }
   def pw = 1 << k
   def d = (pw + mc / 2) / mc
   if d < 2 || d > 1000000 { return nil }
   if (pw + d - 1) / d != mc { return nil }
   ["op", "sdiv", _sx(32, _bare(b[2])), _c(d)]
}

;; x - (x / d) * d  is  x % d
fn _magic_smod(any a, any b0) any {
   def b = _tag(b0) == "zx" && int(b0[1]) == 32 ? b0[2] : b0
   if _tag(b) != "op" || str(b[1]) != "mul" || !_is_c(b[3]) { return nil }
   def q = b[2]
   if _tag(q) != "op" || str(q[1]) != "sdiv" || !_is_c(q[3]) || _cv(q[3]) != _cv(b[3]) { return nil }
   if !_same(_bare(q[2]), _bare(a)) { return nil }
   ["op", "smod", q[2], q[3]]
}

;; divisibility by an odd constant: (x * inv mod 2^32) <= (2^32-1)/d  is  x % d == 0
fn _magic_cmp(any c) any {
   if _tag(c) != "op" { return c }
   def o = str(c[1])
   if (o != "ule" && o != "ugt" && o != "ult" && o != "uge") || !_is_c(c[3]) { return c }
   def l = c[2]
   if _tag(l) != "zx" || int(l[1]) != 32 { return c }
   def m = l[2]
   if _tag(m) != "op" || str(m[1]) != "mul" || !_is_c(m[3]) { return c }
   def inv = _cv(m[3]) & 4294967295
   mut t = _cv(c[3])
   if o == "ult" || o == "uge" { t = t - 1 }
   if t <= 0 || t >= 2147483648 { return c }
   def d = 4294967295 / t
   if d < 3 || d > 100000 || (d & 1) == 0 { return c }
   if ((inv * d) & 4294967295) != 1 { return c }
   def eqz = ["op", "eq", ["op", "umod", _zx(32, m[2]), _c(d)], _c(0)]
   if o == "ule" || o == "ult" { return eqz }
   _not_cond(eqz)
}

fn _mk(str op, any a, any b) any {
   def ta = _tag(a)
   def tb = _tag(b)
   if ta == "c" && tb == "c" {
      def x = _cv(a)
      def y = _cv(b)
      if op == "add" && _fits(x) && _fits(y) { return _c(x + y) }
      if op == "sub" && _fits(x) && _fits(y) { return _c(x - y) }
      if op == "mul" && _fits(x) && _fits(y) && x < 2147483648 && x > -2147483648 && y < 2147483648 && y > -2147483648 { return _c(x * y) }
      if op == "and" { return _c(x & y) }
      if op == "or" { return _c(x | y) }
      if op == "xor" { return _c(x ^ y) }
      if op == "shl" && y >= 0 && y < 32 && _fits(x) { return _c(x << y) }
   }
   if op == "sub" {
      def md = _magic_sdiv(a, b)
      if md != nil { return md }
      def mm = _magic_smod(a, b)
      if mm != nil { return mm }
      if tb == "c" { return _mk("add", a, _c(0 - _cv(b))) }
      if ta == "sp" && tb == "sp" { return _c(int(a[1]) - int(b[1])) }
      if _same(a, b) { return _c(0) }
   }
   if op == "add" {
      if ta == "c" && tb != "c" { return _mk("add", b, a) }
      if tb == "c" {
         def k = _cv(b)
         if k == 0 { return a }
         if ta == "sp" { return _sp_add(a, k) }
         if ta == "op" && str(a[1]) == "add" && _is_c(a[3]) { return _mk("add", a[2], _c(_cv(a[3]) + k)) }
      }
      if ta == "sp" && tb != "c" && tb != "sp" { return ["op", "add", b, a] }
      if _same(a, b) && ta != "sp" { return ["op", "mul", a, _c(2)] }
      def am = _tag(a) == "zx" && int(a[1]) == 32 ? a[2] : a
      if _tag(am) == "op" && str(am[1]) == "mul" && _is_c(am[3]) && _same(_bare(am[2]), _bare(b)) && _cv(am[3]) > 0 && _cv(am[3]) < 1000 { return _zx(32, ["op", "mul", _bare(b), _c(_cv(am[3]) + 1)]) }
   }
   if op == "xor" && _same(a, b) { return _c(0) }
   if op == "and" && ta != "c" && tb != "c" {
      ;; a bounded operand lets the other side be narrowed to the same low mask
      def ma = _known_max(a)
      def mb = _known_max(b)
      if ma >= 0 && (ma & (ma + 1)) == 0 && ma < 4294967295 {
         def nb = _zx(_bits_of_mask(ma), b)
         if !_same(nb, b) { return _mk("and", a, nb) }
      }
      if mb >= 0 && (mb & (mb + 1)) == 0 && mb < 4294967295 {
         def na = _zx(_bits_of_mask(mb), a)
         if !_same(na, a) { return _mk("and", na, b) }
      }
   }
   if op == "and" && tb == "c" && ta == "op" && str(a[1]) == "and" && _is_c(a[3]) {
      return _mk("and", a[2], _c(_cv(a[3]) & _cv(b)))
   }
   if op == "and" && tb == "c" && _cv(b) >= 0 {
      ;; and with a constant over or/xor distributes; dead operands collapse to 0
      if ta == "op" && (str(a[1]) == "or" || str(a[1]) == "xor") {
         def l = _mk("and", a[2], b)
         def r = _mk("and", a[3], b)
         if _is_c(l) && _cv(l) == 0 { return r }
         if _is_c(r) && _cv(r) == 0 { return l }
         return ["op", str(a[1]), l, r]
      }
      def kmx = _known_max(a)
      if kmx >= 0 && kmx <= _cv(b) && (_cv(b) & (_cv(b) + 1)) == 0 { return a }
   }
   if op == "and" {
      if _same(a, b) { return a }
      if tb == "c" && _cv(b) == 0 { return _c(0) }
      if ta == "c" && tb != "c" { return _mk("and", b, a) }
      if tb == "c" && _cv(b) == 4294967295 { return _zx(32, a) }
      if tb == "c" && _cv(b) == 255 { return _zx(8, a) }
      if tb == "c" && _cv(b) == 65535 { return _zx(16, a) }
   }
   if (op == "or" || op == "xor" || op == "add") && tb == "c" && _cv(b) == 0 { return a }
   if op == "or" && ta == "c" && _cv(a) == 0 { return b }
   if op == "xor" && ta == "c" && _cv(a) == 0 { return b }
   if op == "mul" {
      if ta == "c" && tb != "c" { return _mk("mul", b, a) }
      if tb == "c" && _cv(b) == 1 { return a }
      if tb == "c" && _cv(b) == 0 { return _c(0) }
      if tb == "c" && _cv(b) > 1 && _cv(b) < 4294967296 && (_cv(b) & (_cv(b) - 1)) == 0 && false { return a }
   }
   if op == "shl" && tb == "c" && _cv(b) == 0 { return a }
   ["op", op, a, b]
}

fn _same(any a, any b) bool {
   if !is_list(a) || !is_list(b) { return a == b }
   if a.len != b.len { return false }
   mut i = 0
   while i < a.len {
      if is_list(a[i]) {
         if !_same(a[i], b[i]) { return false }
      } elif a[i] != b[i] { return false }
      i += 1
   }
   true
}

;; ---------------------------------------------------------------- operands
fn _parse_int(str t0) int {
   mut t = str.strip(t0)
   mut neg = false
   if t.len > 0 && load8(t, 0) == 45 { neg = true t = _sub(t, 1, t.len) }
   elif t.len > 0 && load8(t, 0) == 43 { t = _sub(t, 1, t.len) }
   mut v = 0
   if t.len > 2 && load8(t, 0) == 48 && (load8(t, 1) == 120 || load8(t, 1) == 88) {
      v = str.parse_int(_sub(t, 2, t.len), 16)
   } else { v = str.parse_int(t, 10) }
   neg ? 0 - v : v
}

fn _sub(str t, int a, int b) str { str._substr(t, a, b) }

fn _is_num_text(str t0) bool {
   def t = str.strip(t0)
   if t.len == 0 { return false }
   mut c = load8(t, 0)
   if c == 45 || c == 43 {
      if t.len < 2 { return false }
      c = load8(t, 1)
   }
   c >= 48 && c <= 57
}

fn _strip_ptr(str op) list {
   ;; returns [size, rest]
   mut t = str.strip(op)
   mut size = 0
   def kinds = ["byte ptr ", "word ptr ", "dword ptr ", "qword ptr ", "xmmword ptr ", "ymmword ptr ", "tbyte ptr "]
   def sizes = [1, 2, 4, 8, 16, 32, 10]
   mut i = 0
   while i < kinds.len {
      if startswith(t, kinds[i]) {
         size = sizes[i]
         t = str.strip(_sub(t, kinds[i].len, t.len))
         break
      }
      i += 1
   }
   [size, t]
}

;; ["r", canon, bits, shift] | ["i", n] | ["m", size, base, index, scale, disp, seg, riprel]
fn _is_packed_op(str m) bool {
   if m.len < 3 { return false }
   if str._substr(m, 0, 1) == "p" { return m != "push" && m != "pop" && m != "pause" && m != "prefetch" && str._substr(m, 0, 4) != "prefetch" }
   if startswith(m, "cmp") && m.len >= 6 && m != "cmpxchg" && m != "cmpxchg16b" && (endswith(m, "sd") || endswith(m, "ss") || endswith(m, "pd") || endswith(m, "ps")) { return true }
   if m == "addsd" || m == "subsd" || m == "mulsd" || m == "divsd" || m == "addss" || m == "subss" || m == "mulss" || m == "divss" || m == "sqrtsd" || m == "sqrtss" || m == "maxsd" || m == "minsd" || m == "cvtsi2sd" || m == "andnpd" || m == "andnps" { return true }
   if m == "movhps" || m == "movlps" || m == "movhpd" || m == "movlpd" || m == "movss" || m == "movsd" || m == "movlhps" || m == "movhlps" || m == "cvtss2sd" || m == "cvtsd2ss" || m == "cvtdq2pd" || m == "cvtdq2ps" || m == "cvttps2dq" || m == "cvttpd2dq" || m == "sqrtps" || m == "sqrtpd" || m == "maxps" || m == "minps" || m == "maxpd" || m == "minpd" || m == "divps" || m == "divpd" { return true }
   return m == "unpcklps" || m == "unpcklpd" || m == "unpckhps" || m == "unpckhpd" || m == "shufps" || m == "shufpd" || m == "andps" || m == "andpd" || m == "andnps" || m == "orps" || m == "orpd" || m == "xorps" || m == "xorpd" || m == "addps" || m == "addpd" || m == "subps" || m == "subpd" || m == "mulps" || m == "mulpd"
}

fn _is_xmm(str t) bool { startswith(str.strip(t), "xmm") && !startswith(str.strip(t), "xmmword") }

fn _parse_operand(str op0) list {
   def sp = _strip_ptr(op0)
   def size = int(sp[0])
   def t = str.strip(sp[1])
   if t.len == 0 { return [] }
   def lb = str.find(t, "[")
   if lb >= 0 {
      mut seg = ""
      if lb > 0 { seg = str.strip(_sub(t, 0, lb)) }
      if seg.len > 0 && load8(seg, seg.len - 1) == 58 { seg = _sub(seg, 0, seg.len - 1) }
      def rb = str.find(t, "]")
      def inner = _sub(t, lb + 1, rb)
      mut base = ""
      mut index = ""
      mut scale = 1
      mut disp = 0
      mut rip = false
      mut i = 0
      mut sign = 1
      mut tok = ""
      mut pieces = []
      while i <= inner.len {
         def ch = i < inner.len ? load8(inner, i) : 43
         if ch == 43 || ch == 45 {
            def tt = str.strip(tok)
            if tt.len > 0 { pieces = pieces.append([sign, tt]) }
            tok = ""
            sign = ch == 45 ? -1 : 1
         } elif ch != 32 { tok = tok + str.chr(ch) }
         i += 1
      }
      i = 0
      while i < pieces.len {
         def sg = int(pieces[i][0])
         def tt = str(pieces[i][1])
         def star = str.find(tt, "*")
         if star >= 0 {
            def rn = _sub(tt, 0, star)
            def sc = _parse_int(_sub(tt, star + 1, tt.len))
            index = rn
            scale = sc
         } elif _is_num_text(tt) { disp = disp + sg * _parse_int(tt) }
         elif tt == "rip" { rip = true }
         elif base.len == 0 { base = tt }
         else { index = tt scale = 1 }
         i += 1
      }
      return ["m", size, base, index, scale, disp, seg, rip]
   }
   def ri = _reg_info(t)
   if ri.len > 0 { return ["r", ri[0], ri[1], ri[2]] }
   if _is_num_text(t) { return ["i", _parse_int(t)] }
   ["x", t]
}

;; ---------------------------------------------------------------- block state
fn _rd_var(str name) any {
   def cur = _ir_vals.get(name, nil)
   if cur == nil { return _v(name) }
   cur
}

fn _wr_var(str name, any e) int {
   _ir_vals = _ir_vals.set(name, e)
   0
}

fn _new_tmp() str {
   _ir_tmp += 1
   "t" + to_str(_ir_tmp)
}

fn _emit_stmt(any s) int {
   _ir_stmts = _ir_stmts.append(s)
   0
}

;; Convert a pending expression into a temp when it observes memory.
fn _has_mem(any e) bool {
   if !is_list(e) { return false }
   def t = _tag(e)
   if t == "ld" || t == "call" || t == "callx" { return true }
   mut i = 1
   while i < e.len {
      if is_list(e[i]) && _has_mem(e[i]) { return true }
      i += 1
   }
   false
}

fn _flush_mem_values() int {
   def keys = _ir_vals.keys()
   mut i = 0
   while i < keys.len {
      def k = str(keys[i])
      def val = _ir_vals.get(k, nil)
      if _has_mem(val) {
         def tn = _new_tmp()
         _emit_stmt(["set", tn, val])
         _wr_var(k, _v(tn))
      }
      i += 1
   }
   0
}

fn _read_reg(str canon, int bits, int shift) any {
   def full = _rd_var(canon)
   if bits >= 64 { return full }
   if shift == 8 { return _zx(8, _mk("shr", full, _c(8))) }
   _zx(bits, full)
}

fn _write_reg(str canon, int bits, int shift, any val) int {
   if canon == "rsp" && bits >= 32 { _wr_var("rsp", val) return 0 }
   if bits == 64 { _wr_var(canon, val) return 0 }
   if bits == 32 { _wr_var(canon, _zx(32, val)) return 0 }
   def old = _rd_var(canon)
   if bits == 16 {
      _wr_var(canon, _mk("or", _mk("and", old, _c(-65536)), _zx(16, val)))
      return 0
   }
   if shift == 8 {
      _wr_var(canon, _mk("or", _mk("and", old, _c(-65281)), _mk("shl", _zx(8, val), _c(8))))
      return 0
   }
   if _is_c(old) && _cv(old) == 0 { _wr_var(canon, _zx(8, val)) return 0 }
   _wr_var(canon, _mk("or", _mk("and", old, _c(-256)), _zx(8, val)))
   0
}

;; ---- memory
fn _addr_of(list m, int next_addr) any {
   def base = str(m[2])
   def index = str(m[3])
   def scale = int(m[4])
   def disp = int(m[5])
   mut e = _c(0)
   if m[7] == true { return _c(next_addr + disp) }
   if base.len > 0 {
      def bi = _reg_info(base)
      if bi.len == 0 { _fail("addr base " + base) return _c(0) }
      e = _read_reg(bi[0], 64, 0)
      if int(bi[1]) == 32 { e = _zx(32, e) }
   }
   if index.len > 0 {
      def ii = _reg_info(index)
      if ii.len == 0 { _fail("addr index " + index) return _c(0) }
      mut iv = _read_reg(ii[0], 64, 0)
      if int(ii[1]) == 32 { iv = _zx(32, iv) }
      e = _mk("add", e, scale == 1 ? iv : _mk("mul", iv, _c(scale)))
   }
   if disp != 0 || base.len == 0 && index.len == 0 { e = _mk("add", e, _c(disp)) }
   e
}

fn _slot_name(int k) str { "s" + (k < 0 ? "m" + to_str(0 - k) : to_str(k)) }

fn _promoted(int k, int size) bool {
   def pv = _ir_promote.get(to_str(k), [])
   pv.len > 0 && int(pv[0]) == size
}

fn _load_mem(any addr, int size, str seg) any {
   if seg.len > 0 && seg != "ds" { return ["ld", size, ["seg", seg, addr]] }
   if _tag(addr) == "sp" && _promoted(int(addr[1]), size) { return _rd_var(_slot_name(int(addr[1]))) }
   if _ir_abi == "nytrix" && _tag(addr) == "sp" && size == 8 {
      ;; Nytrix calling convention: arg0=rdi, arg1=rcx, arg k>=2 at [entry_rsp + 8 + 24*(k-2)]
      def off = int(addr[1]) - 8
      if off >= 0 && off % 24 == 0 && off / 24 < 12 { return _rd_var("stk" + to_str(off / 24)) }
   }
   ["ld", size, addr]
}

fn _store_mem(any addr, int size, any val, str seg) int {
   if seg.len > 0 && seg != "ds" { _flush_mem_values() _emit_stmt(["store", size, ["seg", seg, addr], val]) return 0 }
   if _tag(addr) == "sp" && _promoted(int(addr[1]), size) {
      _wr_var(_slot_name(int(addr[1])), _zx(size * 8, val))
      return 0
   }
   _flush_mem_values()
   _emit_stmt(["store", size, addr, _zx(size * 8, val)])
   0
}

;; operand read at `bits` width (zero-extended); `size_hint` is the width when
;; the operand has no intrinsic one (immediates, memory without ptr prefix).
fn _read_op(list o, int bits, int next_addr) any {
   if o.len == 0 { _fail("empty operand") return _c(0) }
   def k = str(o[0])
   if k == "r" { return _read_reg(str(o[1]), int(o[2]), int(o[3])) }
   if k == "i" { return _c(_zx_int(int(o[1]), bits)) }
   if k == "m" {
      def sz = int(o[1]) > 0 ? int(o[1]) : bits / 8
      return _load_mem(_addr_of(o, next_addr), sz, str(o[6]))
   }
   _fail("operand " + str(o))
   _c(0)
}

fn _zx_int(int n, int bits) int {
   if bits >= 64 { return n }
   n & _mask_for(bits)
}

fn _op_bits(list o, int dflt) int {
   def k = str(o[0])
   if k == "r" { return int(o[2]) }
   if k == "m" { return int(o[1]) > 0 ? int(o[1]) * 8 : dflt }
   dflt
}

fn _write_op(list o, any val, int bits, int next_addr) int {
   def k = str(o[0])
   if k == "r" { _write_reg(str(o[1]), int(o[2]), int(o[3]), val) return 0 }
   if k == "m" {
      def sz = int(o[1]) > 0 ? int(o[1]) : bits / 8
      _store_mem(_addr_of(o, next_addr), sz, val, str(o[6]))
      return 0
   }
   _fail("write operand")
   0
}

;; ---------------------------------------------------------------- flags
;; Flag state is carried as variables Fa/Fb plus a static [kind, bits] pair.
fn _set_flags(str kind, int bits, any a, any b) int {
   _wr_var("Fa", a)
   _wr_var("Fb", b)
   _ir_fdesc = [kind, bits]
   0
}

fn _cc_cond(str cc) any {
   if _ir_fdesc.len == 0 { _fail("flags consumer without producer") return _c(0) }
   def kind = str(_ir_fdesc[0])
   def bits = int(_ir_fdesc[1])
   def a = _rd_var("Fa")
   def b = _rd_var("Fb")
   mut cmp_a = a
   mut cmp_b = b
   mut neg = false
   mut c = cc
   if startswith(c, "n") && c != "ne" && c != "nz" && c.len > 1 { neg = true c = _sub(c, 1, c.len) }
   if c == "ne" || c == "nz" { neg = true c = "e" }
   if c == "z" { c = "e" }
   if c == "nge" { c = "l" }
   if c == "nl" { c = "ge" }
   if kind == "ccmp" {
      ;; conditional compare: the live compare when the guard held, else the constant NZCV nibble
      def nzcv = int(_ir_fdesc[2])
      def isadd = bool(_ir_fdesc[3])
      def guard = _rd_var("Fc")
      def fn_ = _ir_fdesc
      _ir_fdesc = [isadd ? "add" : "cmp", bits]
      def live = _cc_cond(cc)
      _ir_fdesc = fn_
      def fN = (nzcv >> 3) & 1
      def fZ = (nzcv >> 2) & 1
      def fC = (nzcv >> 1) & 1
      def fV = nzcv & 1
      mut tv = 0
      if c == "e" { tv = fZ }
      elif c == "l" { tv = fN != fV ? 1 : 0 }
      elif c == "ge" { tv = fN == fV ? 1 : 0 }
      elif c == "le" { tv = (fZ == 1 || fN != fV) ? 1 : 0 }
      elif c == "g" { tv = (fZ == 0 && fN == fV) ? 1 : 0 }
      elif c == "b" || c == "c" || c == "nae" { tv = 1 - fC }
      elif c == "ae" || c == "nb" { tv = fC }
      elif c == "be" || c == "na" { tv = (fC == 0 || fZ == 1) ? 1 : 0 }
      elif c == "a" || c == "nbe" { tv = (fC == 1 && fZ == 0) ? 1 : 0 }
      elif c == "s" { tv = fN }
      elif c == "o" { tv = fV }
      else { _fail("cc " + cc + " after ccmp") return _c(0) }
      if neg { tv = 1 - tv }
      return ["sel", guard, live, _c(tv)]
   }
   mut res = _c(0)
   if kind == "fcmp" {
      ;; comisd: CF = a < b (or unordered), ZF = a == b, PF = unordered
      mut fn_name = ""
      if c == "a" || c == "nbe" { fn_name = "fgt" }
      elif c == "ae" || c == "nb" { fn_name = "fge" }
      elif c == "b" || c == "nae" || c == "c" { fn_name = "flt" }
      elif c == "be" || c == "na" { fn_name = "fle" }
      elif c == "e" { fn_name = "feq" }
      elif c == "p" { fn_name = "funord" }
      else { _fail("cc " + cc + " after fcmp") return _c(0) }
      def fc = ["callx", fn_name, _c(0), a, b]
      if neg { return _not_cond(fc) }
      return fc
   }
   if kind == "mulo" {
      ;; mul/imul one-operand: CF = OF = high half is not the extension of the low half
      def wide = c == "o" || c == "c" || c == "b" || c == "nae"
      def narrow = c == "ae" || c == "nb"
      if !wide && !narrow { _fail("cc " + cc + " after mul") return _c(0) }
      def hi_nz = ["op", "ne", a, b]
      if neg != narrow { return _not_cond(hi_nz) }
      return hi_nz
   }
   if kind == "cmp" {
      def sa = _sx(bits, a)
      def sb = _sx(bits, b)
      def ua = _zx(bits, a)
      def ub = _zx(bits, b)
      if c == "e" { res = ["op", "eq", ua, ub] }
      elif c == "l" { res = ["op", "slt", sa, sb] }
      elif c == "ge" { res = ["op", "sge", sa, sb] }
      elif c == "le" { res = ["op", "sle", sa, sb] }
      elif c == "g" { res = ["op", "sgt", sa, sb] }
      elif c == "b" || c == "c" || c == "nae" { res = ["op", "ult", ua, ub] }
      elif c == "ae" || c == "nb" { res = ["op", "uge", ua, ub] }
      elif c == "be" || c == "na" { res = ["op", "ule", ua, ub] }
      elif c == "a" || c == "nbe" { res = ["op", "ugt", ua, ub] }
      elif c == "s" { res = ["op", "slt", _sx(bits, _mk("sub", a, b)), _c(0)] }
      else { _fail("cc " + cc) }
   } else {
      ;; test/logic/result flags: CF=OF=0, ZF/SF from the (width-masked) result
      def r = kind == "test" ? _mk("and", a, b) : (kind == "add" ? _mk("add", a, b) : a)
      def sr = _sx(bits, r)
      def ur = _zx(bits, r)
      if c == "e" { res = ["op", "eq", ur, _c(0)] }
      elif c == "s" { res = ["op", "slt", sr, _c(0)] }
      elif c == "l" { res = ["op", "slt", sr, _c(0)] }
      elif c == "ge" { res = ["op", "sge", sr, _c(0)] }
      elif c == "le" { res = ["op", "sle", sr, _c(0)] }
      elif c == "g" { res = ["op", "sgt", sr, _c(0)] }
      elif kind == "test" && (c == "be" || c == "na") { res = ["op", "eq", ur, _c(0)] }
      elif kind == "test" && (c == "a" || c == "nbe") { res = ["op", "ne", ur, _c(0)] }
      elif kind == "add" && (c == "b" || c == "c" || c == "nae") { res = ["op", "ult", ur, _zx(bits, a)] }
      elif kind == "add" && (c == "ae" || c == "nb") { res = ["op", "uge", ur, _zx(bits, a)] }
      elif kind == "add" && (c == "be" || c == "na") { res = ["op", "ule", ur, _zx(bits, a)] }
      elif kind == "add" && (c == "a" || c == "nbe") { res = ["op", "ugt", ur, _zx(bits, a)] }
      elif kind == "bt" && (c == "b" || c == "c") { res = ["op", "ne", _mk("and", ["op", "shr", _zx(bits, a), _mk("and", b, _c(bits - 1))], _c(1)), _c(0)] }
      elif kind == "bt" && (c == "ae" || c == "nb") { res = ["op", "eq", _mk("and", ["op", "shr", _zx(bits, a), _mk("and", b, _c(bits - 1))], _c(1)), _c(0)] }
      elif kind == "test" && (c == "b" || c == "c") { res = _c(0) }
      elif kind == "test" && (c == "ae" || c == "nb") { res = _c(1) }
      else { _fail("cc " + cc + " after " + kind) }
   }
   if neg { return _not_cond(_magic_cmp(res)) }
   _magic_cmp(res)
}

fn _not_cond(any c) any {
   if _tag(c) == "op" {
      def op = str(c[1])
      if op == "lor" { return ["op", "land", _not_cond(c[2]), _not_cond(c[3])] }
      if op == "land" { return ["op", "lor", _not_cond(c[2]), _not_cond(c[3])] }
      def inv = _inv_cmp(op)
      if inv.len > 0 { return ["op", inv, c[2], c[3]] }
   }
   if _is_c(c) { return _c(_cv(c) == 0 ? 1 : 0) }
   ["un", "lnot", c]
}

fn _inv_cmp(str op) str {
   if op == "eq" { return "ne" }
   if op == "ne" { return "eq" }
   if op == "slt" { return "sge" }
   if op == "sge" { return "slt" }
   if op == "sle" { return "sgt" }
   if op == "sgt" { return "sle" }
   if op == "ult" { return "uge" }
   if op == "uge" { return "ult" }
   if op == "ule" { return "ugt" }
   if op == "ugt" { return "ule" }
   ""
}

fn _jcc_name(str m) str {
   if startswith(m, "j") && m != "jmp" { return _sub(m, 1, m.len) }
   ""
}

fn _is_cmp_kind(str k) bool { k == "cmp" }

;; ---------------------------------------------------------------- lifting
;; Returns terminator-or-nil. term kinds: ["jmp", addr] ["br", cond, taddr, faddr]
;; ["ret", e] ["call-noreturn"] ["indirect", e]
fn _hex(int n) str { "0x" + str.to_hex(n, 0) }

;; Number of integer argument registers a function reads before writing them
;; (linear scan of its first instructions; a standard System V heuristic).
;; occurrences of the stack-slot token `&local_X` (X followed by a non-hex character)
fn _slot_refs(list lines, str tok) int {
   mut n = 0
   mut i = 0
   while i < lines.len {
      def ln = str(lines[i])
      mut from = 0
      while from < ln.len {
         def at = str.find(_sub(ln, from, ln.len), tok)
         if at < 0 { break }
         def e = from + at + tok.len
         def c = e < ln.len ? load8(ln, e) : 32
         if !(c >= 48 && c <= 57 || c >= 97 && c <= 102) { n += 1 }
         from = e
      }
      i += 1
   }
   n
}

;; Hide compiler scaffolding: stack-protector canary traffic and spills of
;; callee-saved registers into slots nothing else reads.
fn _strip_noise(list lines0) list {
   def list lines1 = _canary_filter(lines0)
   _strip_noise2(lines1)
}

fn _strip_noise2(list lines) list {
   mut out = []
   mut i = 0
   while i < lines.len {
      def tr = str.strip(str(lines[i]))
      def eqi = str.find(tr, " = ")
      if eqi > 0 && _sub(tr, 0, eqi) == _sub(tr, eqi + 3, tr.len) { i += 1 continue }
      if startswith(tr, "store64(&local_") && endswith(tr, ", load64_fs(0x28))") { i += 1 continue }
      if startswith(tr, "if load64(&local_") && endswith(tr, ") != load64_fs(0x28) {") && i + 2 < lines.len &&
      str.strip(str(lines[i + 1])) == "__stack_chk_fail()" && str.strip(str(lines[i + 2])) == "}" { i += 3 continue }
      out = out.append(lines[i])
      i += 1
   }
   mut res = []
   i = 0
   while i < out.len {
      def tr = str.strip(str(out[i]))
      if startswith(tr, "store") && str.find(tr, "(&local_") > 0 {
         def at = str.find(tr, "&local_")
         mut e = at + 7
         while e < tr.len && (load8(tr, e) >= 48 && load8(tr, e) <= 57 || load8(tr, e) >= 97 && load8(tr, e) <= 102) { e += 1 }
         if _slot_refs(out, _sub(tr, at, e)) == 1 { i += 1 continue }
      }
      res = res.append(out[i])
      i += 1
   }
   res
}

fn _canary_filter(list lines0) list {
   ;; the stack protector: `t = load64_fs(0x28)`, `local_N = t`, and every `if local_N != load64_fs(0x28) { __stack_chk_fail() }`
   mut lines = []
   mut canary_tmp = ""
   mut canary_slot = ""
   mut ci = 0
   while ci < lines0.len {
      def ct = str.strip(str(lines0[ci]))
      if endswith(ct, " = load64_fs(0x28)") && canary_tmp.len == 0 { canary_tmp = _sub(ct, 0, str.find(ct, " = ")) }
      elif canary_tmp.len > 0 && canary_slot.len == 0 && startswith(ct, "local_") && endswith(ct, " = " + canary_tmp) { canary_slot = _sub(ct, 0, str.find(ct, " = ")) }
      ci += 1
   }
   ci = 0
   while ci < lines0.len {
      def ct = str.strip(str(lines0[ci]))
      mut skip = 0
      if canary_slot.len > 0 {
         if ct == canary_tmp + " = load64_fs(0x28)" || ct == canary_slot + " = " + canary_tmp { skip = 1 }
         elif ct == "if " + canary_slot + " != load64_fs(0x28) {" && ci + 2 < lines0.len && str.strip(str(lines0[ci + 1])) == "__stack_chk_fail()" && str.strip(str(lines0[ci + 2])) == "}" { skip = 3 }
      }
      if skip == 0 { lines = append(lines, lines0[ci]) skip = 1 }
      ci += skip
   }
   lines
}

;; spilled branch-condition temporaries (t9016) get short sequential names (c0, c1, ...)
fn _hexval(str h) int { str.parse_int(h, 16) }

fn _is_hexc(int c) bool { c >= 48 && c <= 57 || c >= 97 && c <= 102 }

;; [start, end, hexdigits] of every `&local_XX` in t
fn _local_refs(str t) list {
   mut refs = []
   mut j = 0
   while j + 7 < t.len {
      if load8(t, j) == 38 && _sub(t, j, j + 7) == "&local_" {
         mut e = j + 7
         while e < t.len && _is_hexc(load8(t, e)) { e += 1 }
         if e > j + 7 { refs = append(refs, [j, e, _sub(t, j + 7, e)]) }
         j = e
      } else { j += 1 }
   }
   refs
}

fn _is_access_head(str head) bool {
   endswith(head, "load8(") || endswith(head, "load16(") || endswith(head, "load32(") || endswith(head, "load64(") ||
   endswith(head, "store8(") || endswith(head, "store16(") || endswith(head, "store32(") || endswith(head, "store64(")
}

;; `&local_38` handed to a call is a buffer; the slots above it up to the next buffer are its elements
;; `v0 = 1` immediately followed by `return v0` is just `return 1`
fn _fold_return_assign(list lines) list {
   mut out = []
   mut i = 0
   while i < lines.len {
      def tr = str.strip(str(lines[i]))
      def eqi = str.find(tr, " = ")
      if eqi > 0 && i + 1 < lines.len && !startswith(tr, "return") && !startswith(tr, "if") && str.find(_sub(tr, 0, eqi), "[") < 0 && str.find(_sub(tr, 0, eqi), "(") < 0 && str.find(_sub(tr, 0, eqi), " ") < 0 {
         def nm = _sub(tr, 0, eqi)
         def nxt = str.strip(str(lines[i + 1]))
         if nxt == "return " + nm {
            def ind = _sub(str(lines[i]), 0, str(lines[i]).len - tr.len)
            out = append(out, ind + "return " + _sub(tr, eqi + 3, tr.len))
            i += 2
            continue
         }
      }
      out = append(out, lines[i])
      i += 1
   }
   out
}

fn _name_buffers(list lines) list {
   mut escaped = dict()
   mut bytes_seen = dict()
   mut li = 0
   while li < lines.len {
      def t = str(lines[li])
      def refs = _local_refs(t)
      mut ri = 0
      while ri < refs.len {
         def r = refs[ri]
         def st = int(r[0])
         def head = _sub(t, st >= 8 ? st - 8 : 0, st)
         if !_is_access_head(head) && (endswith(head, "(") || endswith(head, ", ")) { escaped = escaped.set(str(r[2]), true) }
         if endswith(head, "load8(") || endswith(head, "store8(") { bytes_seen = bytes_seen.set(str(r[2]), true) }
         ri += 1
      }
      li += 1
   }
   def ek = escaped.keys()
   if ek.len == 0 { return lines }
   mut bases = []
   mut i = 0
   while i < ek.len { bases = append(bases, _bi(_hexval(str(ek[i])))) i += 1 }
   ;; descending: lowest address (largest magnitude) first
   mut a = 1
   while a < bases.len {
      def x = int(bases[a])
      mut j = a - 1
      mut going = true
      while going && j >= 0 {
         if int(bases[j]) < x { bases = bases.set(j + 1, bases[j]) j -= 1 } else { going = false }
      }
      bases = bases.set(j + 1, _bi(x))
      a += 1
   }
   ;; all slot tokens seen
   mut all = dict()
   li = 0
   while li < lines.len {
      def refs = _local_refs(str(lines[li]))
      mut ri = 0
      while ri < refs.len { all = all.set(str(refs[ri][2]), true) ri += 1 }
      li += 1
   }
   def ak = all.keys()
   mut map = dict()
   mut nbuf = 0
   mut bi = 0
   while bi < bases.len {
      def bv = int(bases[bi])
      def lo = bi + 1 < bases.len ? int(bases[bi + 1]) : -1
      mut members = []
      mut hasbyte = false
      mut k = 0
      while k < ak.len {
         def hk = str(ak[k])
         def xv = _hexval(hk)
         if xv <= bv && xv > lo && bv - xv < 256 {
            members = append(members, hk)
            if bytes_seen.get(hk, false) { hasbyte = true }
         }
         k += 1
      }
      if members.len >= 2 || hasbyte {
         nbuf += 1
         def nm = nbuf == 1 ? "buf" : "buf" + to_str(nbuf)
         k = 0
         while k < members.len {
            def hk = str(members[k])
            map = map.set(hk, [nm, bv - _hexval(hk)])
            k += 1
         }
      }
      bi += 1
   }
   if map.keys().len == 0 { return lines }
   mut out = []
   li = 0
   while li < lines.len {
      def t = str(lines[li])
      def tr = str.strip(t)
      def refs = _local_refs(t)
      if refs.len == 0 { out = append(out, t) li += 1 continue }
      ;; store8(&local_X, v)  ->  buf[i] = v
      def r0 = refs[0]
      def m0 = map.get(str(r0[2]), nil)
      if m0 != nil && startswith(tr, "store8(&local_" + str(r0[2]) + ", ") && endswith(tr, ")") {
         def pre = _sub(t, 0, t.len - tr.len)
         def inner = _sub(tr, 8 + 7 + str(r0[2]).len + 2, tr.len - 1)
         out = append(out, pre + str(m0[0]) + "[" + to_str(int(m0[1])) + "] = " + inner)
         li += 1
         continue
      }
      mut nt = ""
      mut pos = 0
      mut ri = 0
      while ri < refs.len {
         def r = refs[ri]
         def st = int(r[0])
         def en = int(r[1])
         def mm = map.get(str(r[2]), nil)
         if mm == nil { nt = nt + _sub(t, pos, en) }
         else {
            def pre = _sub(t, pos, st)
            def nm = str(mm[0])
            def ix = int(mm[1])
            if endswith(pre, "load8(") && en < t.len && load8(t, en) == 41 {
               nt = nt + _sub(pre, 0, pre.len - 6) + nm + "[" + to_str(ix) + "]"
               pos = en + 1
               ri += 1
               continue
            }
            nt = nt + pre + (ix == 0 ? nm : "&" + nm + "[" + to_str(ix) + "]")
         }
         pos = en
         ri += 1
      }
      out = append(out, nt + _sub(t, pos, t.len))
      li += 1
   }
   out
}

fn _rename_temps(list lines) list {
   mut keys = []
   mut out = []
   mut i = 0
   while i < lines.len {
      def ln = str(lines[i])
      mut res = ""
      mut j = 0
      while j < ln.len {
         def c = load8(ln, j)
         def prev = j > 0 ? load8(ln, j - 1) : 32
         def pident = prev >= 48 && prev <= 57 || prev >= 65 && prev <= 90 || prev >= 97 && prev <= 122 || prev == 95
         if c == 116 && !pident {
            mut e = j + 1
            while e < ln.len && load8(ln, e) >= 48 && load8(ln, e) <= 57 { e += 1 }
            def nx = e < ln.len ? load8(ln, e) : 32
            def nident = nx >= 65 && nx <= 90 || nx >= 97 && nx <= 122 || nx == 95
            if e - j >= 5 && !nident {
               def key = _sub(ln, j, e)
               mut idx = _list_index(keys, key)
               if idx < 0 { keys = keys.append(key) idx = keys.len - 1 }
               res = res + "c" + to_str(idx)
               j = e
               continue
            }
         }
         res = res + chr(c)
         j += 1
      }
      out = out.append(res)
      i += 1
   }
   out
}

;; variables stepped by a constant (`v0 = v0 + 1`) read better as loop counters i, j, k, m
fn _name_counters(list lines) list {
   mut cands = []
   mut i = 0
   while i < lines.len && cands.len < 4 {
      def tr = str.strip(str(lines[i]))
      if startswith(tr, "v") {
         def eq = str.find(tr, " = ")
         if eq > 1 {
            def nm = _sub(tr, 0, eq)
            def rest = _sub(tr, eq + 3, tr.len)
            if (startswith(rest, nm + " + ") || startswith(rest, nm + " - ")) && _list_index(cands, nm) < 0 {
               def tail = _sub(rest, nm.len + 3, rest.len)
               mut num = tail.len > 0
               mut k = 0
               while k < tail.len { def c = load8(tail, k) if c < 48 || c > 57 { num = false } k += 1 }
               if num { cands = cands.append(nm) }
            }
         }
      }
      i += 1
   }
   if cands.len == 0 { return lines }
   def names = ["i", "j", "k", "m"]
   mut out = []
   i = 0
   while i < lines.len {
      mut ln = str(lines[i])
      mut ci = 0
      while ci < cands.len {
         ln = _replace_word(ln, str(cands[ci]), str(names[ci]))
         ci += 1
      }
      out = out.append(ln)
      i += 1
   }
   out
}

fn _is_wordc(int c) bool { c >= 48 && c <= 57 || c >= 65 && c <= 90 || c >= 97 && c <= 122 || c == 95 }

fn _replace_word(str t, str name, str rep) str {
   mut out = ""
   mut j = 0
   while j < t.len {
      if load8(t, j) == load8(name, 0) && j + name.len <= t.len && _sub(t, j, j + name.len) == name &&
      (j == 0 || !_is_wordc(load8(t, j - 1))) && (j + name.len >= t.len || !_is_wordc(load8(t, j + name.len))) {
         out = out + rep
         j += name.len
      } else {
         out = out + chr(load8(t, j))
         j += 1
      }
   }
   out
}

fn ir_arity(list rows, dict names) int {
   def ar = _arg_regs()
   mut written = dict()
   mut used = -1
   mut i = 0
   while i < rows.len && i < 96 {
      def r = rows[i]
      def m = str(r[1])
      if m == "call" {
         ;; the callee reads its own arguments from the registers still holding ours
         def ca = int(names.get("a" + to_str(int(r[0])), [-1])[0])
         mut ci = 0
         while ci < ca && ci < ar.len {
            if written.get(str(ar[ci]), false) == false && ci > used { used = ci }
            ci += 1
         }
      }
      if m == "call" || m == "ret" || m == "jmp" { break }
      def parts = str(r[2]).len > 0 ? dasm.split_operands(str(r[2])) : []
      mut pure_write = m == "mov" || m == "lea" || m == "movzx" || m == "movsx" || m == "movsxd" || m == "pop" || m == "cdqe" || m == "cvtsi2sd" || m == "setne" || m == "sete"
      if (m == "xor" || m == "sub") && parts.len == 2 && str(parts[0]) == str(parts[1]) { pure_write = true }
      mut pj = 0
      while pj < parts.len {
         def op = str(parts[pj])
         def isreg = _reg_info(op).len > 0
         def inmem = str.find(op, "[") >= 0
         if isreg {
            def info = _reg_info(op)
            def full = str(info[0])
            def k = _list_index(ar, full)
            if k >= 0 {
               def reading = pj > 0 || !pure_write
               if reading && written.get(full, false) == false && k > used { used = k }
               if pj == 0 && (pure_write || m == "xor") { written = written.set(full, true) }
               if pj == 0 && !pure_write && int(info[1]) >= 32 { written = written.set(full, true) }
            }
         } elif inmem {
            mut ki = 0
            while ki < ar.len {
               if str.find(op, ar[ki]) >= 0 && written.get(ar[ki], false) == false && ki > used { used = ki }
               ki += 1
            }
            ;; 32-bit aliases inside address expressions are rare; the 64-bit form is the norm
         }
         pj += 1
      }
      i += 1
   }
   used + 1
}

fn _arg_regs() list {
   if _ir_arch == "arm32" { return ["rdi", "rsi", "rdx", "rcx"] }
   if _ir_arch == "aarch64" || _ir_arch == "riscv64" { return ["rdi", "rsi", "rdx", "rcx", "r8", "r9", "r10", "r11"] }
   ["rdi", "rsi", "rdx", "rcx", "r8", "r9"]
}

fn _libc_arity(str name) int {
   def userar = _ir_arity_user.get(name, nil)
   if userar != nil { return int(str.parse_int(str(userar), 10)) }
   def one = ["free", "malloc", "strlen", "puts", "close", "putchar", "abs", "atoi", "exit", "_exit", "fclose", "fflush", "getenv", "rand_r", "toupper", "tolower", "isalpha", "isdigit", "isspace", "sleep", "usleep", "pthread_mutex_lock", "pthread_mutex_unlock", "pthread_mutex_destroy", "__errno_location_x", "fileno", "ftell", "rewind", "perror", "unlink", "rmdir", "chdir", "opendir", "closedir", "readdir", "dup", "pipe", "srand", "time", "localtime", "gmtime", "ctime", "asctime", "strdup", "realpath_x", "mktime", "alarm", "umask", "system", "basename", "dirname", "atol", "atof", "ferror", "feof", "getc", "fgetc", "getchar_x"]
   def two = ["calloc", "realloc", "strcmp", "strcpy", "strcat", "strchr", "strrchr", "strstr", "strcasecmp", "fputs", "fopen", "access", "mkdir", "rename", "stat", "fstat", "lstat", "pthread_mutex_init", "pthread_create_x", "gettimeofday", "clock_gettime", "fgetc_x", "putc", "fputc", "ungetc", "nanosleep", "listen", "shutdown", "memccpy_x", "strtok", "strpbrk", "strspn", "strcspn", "strcoll", "signal", "kill", "setenv_x", "getcwd", "ftruncate", "truncate", "gets_x", "qsort_x", "tmpnam_x", "popen", "fnmatch_x", "strndup", "strnlen", "wcslen_x"]
   def three = ["memcpy", "memmove", "memset", "memcmp", "strncmp", "strncpy", "strncat", "read", "write", "open", "lseek", "strncasecmp", "fgets", "bcmp", "memchr", "strtol", "strtoul", "strtoll", "strtoull", "strtod", "fread_x", "socket", "bind", "connect", "accept", "getsockname", "getpeername", "execve", "mmap_x", "fcntl", "ioctl", "poll", "fseek", "setvbuf_x", "snprintf_x", "waitpid", "readlink", "send_x", "recv_x", "mprotect", "pread_x", "memrchr", "stpcpy_x", "mempcpy"]
   def four = ["fread", "fwrite", "qsort_x", "bsearch_x", "setvbuf", "pread", "pwrite", "send", "recv", "select_x", "setsockopt_x", "getsockopt_x"]
   if _list_index(one, name) >= 0 { return 1 }
   if _list_index(two, name) >= 0 { return 2 }
   if _list_index(three, name) >= 0 { return 3 }
   if _list_index(four, name) >= 0 { return 4 }
   if name == "__stack_chk_fail" || name == "abort" || name == "__errno_location" || name == "getpid" || name == "getuid" || name == "rand" || name == "clock" { return 0 }
   -1
}

fn _lift_call(any target_expr, str name, int next_addr, int arity0) int {
   _flush_mem_values()
   def arity = arity0 >= 0 ? arity0 : _libc_arity(name)
   mut args = []
   def ar = _arg_regs()
   mut last = -1
   mut i = 0
   while i < ar.len {
      def cv = _ir_vals.get(ar[i], nil)
      if cv != nil && _tag(cv) != "u" { last = i }
      i += 1
   }
   if arity >= 0 { last = arity - 1 }
   i = 0
   while i <= last {
      def av = _rd_var(ar[i])
      args = args.append(_tag(av) == "u" ? _c(0) : av)
      i += 1
   }
   def rt = _new_tmp()
   _emit_stmt(["call", name, target_expr, args, rt])
   ;; caller-saved registers are clobbered
   def clob = ["rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10", "r11"]
   i = 0
   while i < clob.len { _wr_var(clob[i], ["u"]) i += 1 }
   _wr_var("rax", _v(rt))
   _ir_fdesc = []
   0
}

fn _binop_name(str m) str {
   if m == "add" { return "add" }
   if m == "sub" { return "sub" }
   if m == "and" { return "and" }
   if m == "or" { return "or" }
   if m == "xor" { return "xor" }
   ""
}

;; ---------------------------------------------------------------- AArch64 front-end
;; General registers live in the same variable file as every other front-end; the names
;; are abstract slots (argument slots first, then callee-saved), not x86 hardware.
fn _a_var(int r) str {
   if r == 32 { return "rsp" }
   def t = ["rdi", "rsi", "rdx", "rcx", "r8", "r9", "r10", "r11", "x8", "x9", "x10", "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x18", "rbx", "r12", "r13", "r14", "r15", "x24", "x25", "x26", "x27", "x28", "rbp", "x30"]
   str(t[r])
}

fn _a_rd(int r, int bits) any {
   if r == 31 { return _c(0) }
   def v = _rd_var(_a_var(r))
   bits == 32 ? _zx(32, v) : v
}

fn _a_wr(int r, int bits, any v) int {
   if r == 31 { return 0 }
   _wr_var(_a_var(r), bits == 32 ? _zx(32, v) : v)
   0
}

fn _sem_sx32(list sem) bool {
   def k = str(sem[0])
   if k == "alu" { return sem.len > 7 && bool(sem[7]) }
   if k == "madd" { return sem.len > 7 && bool(sem[7]) }
   if k == "div" || k == "shv" || k == "shi" || k == "rem" { return sem.len > (k == "div" ? 6 : 6) && bool(sem[6]) }
   false
}

fn _a_cond(int c) any {
   if c >= 14 { return _c(1) }
   if _ir_fdesc.len > 0 && str(_ir_fdesc[0]) == "fcmp" {
      ;; after fcmp the flags are ordered/unordered compare results, not integer compares
      def t = ["e", "ne", "ae", "b", "b", "ae", "p", "np", "a", "be", "ae", "b", "a", "be"]
      return _cc_cond(str(t[c]))
   }
   _cc_cond(a64.cond_x86(c))
}

fn _a_varg(str a) any {
   def c = load8(a, 0)
   def n = str.parse_int(str._substr(a, 1, a.len), 10)
   if c == 118 { return _rd_var("q" + to_str(n)) }
   if c == 120 { return _a_rd(n, 64) }
   if c == 119 { return _a_rd(n, 32) }
   _c(n)
}

fn _a_vop(list sem) int {
   def name = str(sem[1])
   def dest = sem[2]
   def argn = sem[3]
   mut args = []
   mut i = 0
   while i < argn.len { args = args.append(_a_varg(str(argn[i]))) i += 1 }
   mut val = _c(0)
   if (name == "fmov" || name == "fmov_to_gpr" || name == "fmov_from_gpr") && args.len == 1 { val = args[0] }
   elif name == "vmovi" && args.len == 4 && _is_c(args[0]) && _cv(args[0]) == 0 && _cv(args[2]) == 0 && (_cv(args[1]) & 1) == 0 && _cv(args[1]) < 12 { val = _c(0) }
   else {
      mut call = ["callx", name, _c(0)]
      i = 0
      while i < args.len { call = call.append(args[i]) i += 1 }
      val = call
   }
   if str(dest[0]) == "x" { _a_wr(int(dest[1]), int(dest[2]), name == "fmov_to_gpr" && int(dest[2]) == 32 ? _zx(32, val) : val) }
   else { _wr_var("q" + to_str(int(dest[1])), val) }
   0
}

fn _a_rot(any v, any n, int bits) any {
   ["callx", "rotr" + to_str(bits), _c(0), _zx(bits, v), _mk("and", _strip_low(n, 8), _c(bits - 1))]
}

fn _a_shift(any v, int kind, any amt, int bits) any {
   if kind == 0 { return _zx(bits, _mk("shl", v, amt)) }
   if kind == 1 { return ["op", "shr", _zx(bits, v), amt] }
   if kind == 2 { return _zx(bits, ["op", "sar", _sx(bits, v), amt]) }
   _a_rot(v, amt, bits)
}

fn _a_extend(any v, int opt) any {
   def k = opt & 7
   if k == 0 { return _zx(8, v) }
   if k == 1 { return _zx(16, v) }
   if k == 2 { return _zx(32, v) }
   if k == 3 { return v }
   if k == 4 { return _sx(8, v) }
   if k == 5 { return _sx(16, v) }
   if k == 6 { return _sx(32, v) }
   v
}

fn _a_src(list src, int bits) any {
   def k = str(src[0])
   if k == "i" { return _c(bits == 32 ? int(src[1]) & 0xffffffff : int(src[1])) }
   if k == "sv" {
      return _a_shift(_a_rd(int(src[1]), bits), int(src[2]), _mk("and", _a_rd(int(src[3]), bits), _c(bits - 1)), bits)
   }
   if k == "s" {
      def v = _a_rd(int(src[1]), bits)
      def amt = int(src[3])
      if amt == 0 && int(src[2]) == 0 { return v }
      return _a_shift(v, int(src[2]), _c(amt), bits)
   }
   def opt = int(src[2])
   def v = _a_extend(_a_rd(int(src[1]), (opt & 3) == 3 ? 64 : 32), opt)
   def e = int(src[3]) == 0 ? v : _mk("shl", v, _c(int(src[3])))
   bits == 32 ? _zx(32, e) : e
}

fn _a_addr(list a) any {
   def k = str(a[0])
   if k == "lit" { return _c(int(a[1])) }
   def base = _a_rd(int(a[1]), 64)
   if k == "o" { return int(a[2]) == 0 ? base : _mk("add", base, _c(int(a[2]))) }
   if k == "pre" { return _mk("add", base, _c(int(a[2]))) }
   if k == "post" { return base }
   def opt = int(a[3])
   def idx = _a_extend(_a_rd(int(a[2]), (opt & 1) == 1 ? 64 : 32), opt)
   _mk("add", base, int(a[4]) == 0 ? idx : _mk("shl", idx, _c(int(a[4]))))
}

fn _a_writeback(list a) int {
   def k = str(a[0])
   if k == "pre" || k == "post" { _a_wr(int(a[1]), 64, _mk("add", _a_rd(int(a[1]), 64), _c(int(a[2])))) }
   0
}

fn _a_load(any addr, int size, int sx, int rt) int {
   def raw = _load_mem(addr, size, "")
   mut v = raw
   if sx == 1 { v = _zx(32, _sx(size * 8, raw)) }
   elif sx == 2 { v = _sx(size * 8, raw) }
   _a_wr(rt, (sx == 2 || size == 8) ? 64 : 32, v)
   0
}

fn _a_store(any addr, int size, int rt) int {
   _store_mem(addr, size, _a_rd(rt, size == 8 ? 64 : 32), "")
   0
}

fn _lift_a64(list row, dict names) list {
   def addr = int(row[0])
   def next_addr = addr + (row.len > 3 && int(row[3]) > 0 ? int(row[3]) : 4)
   if str(row[1]) == "tailcall" {
      def tgt0 = dasm.target_address(str(row[2]), "x86_64", addr)
      def tcn = str(names.get("c" + to_str(addr), ""))
      _lift_call(_c(tgt0), tcn.len > 0 ? tcn : "sub_" + str.to_hex(tgt0, 0), next_addr, -1)
      return ["ret"]
   }
   if row.len >= 5 && str(row[4]).len == 0 {
      ;; synthetic rows from the jump-table rewrite (table.ny): remember the case index, then compare chain
      def sm = str(row[1])
      if sm == "swset" { _wr_var("Fsw", _zx(32, _a_rd(int(str.parse_int(str(row[2]), 10)), 64))) return [] }
      if sm == "jsw" {
         def parts = str.split(str(row[2]), ",")
         return ["br", ["op", "eq", _rd_var("Fsw"), _c(int(str.parse_int(str.strip(str(parts[0])), 10)))], dasm.target_address(str.strip(str(parts[1])), "x86_64", addr), next_addr]
      }
      if sm == "jmp" { return ["jmp", dasm.target_address(str(row[2]), "x86_64", addr)] }
      if sm == "ret" { _wr_var("rax", _rd_var("rdi")) return ["ret"] }
   }
   if row.len < 5 { _fail("a64 synthetic row " + str(row[1])) return [] }
   def w = str.parse_int(str(row[4]), 16)
   def d = _ir_arch == "riscv64" ? rv64.decode(w, addr) : (_ir_arch == "arm32" ? arm32.decode(w, addr) : a64.decode(w, addr))
   _lift_sem(row, names, d[2], addr, next_addr)
}

;; The destination register a conditional data instruction writes, or -1.
fn _pred_dest(list inner) int {
   def ik = str(inner[0])
   if ik == "alu" { return bool(inner[6]) ? -1 : int(inner[2]) }
   if ik == "movz" || ik == "movk" || ik == "adr" || ik == "rrx" || ik == "shc" { return int(inner[1]) }
   if ik == "bfm" || ik == "madd" || ik == "div" || ik == "shv" || ik == "shi" { return int(inner[2]) }
   if ik == "mem" && bool(inner[1]) { return int(inner[2]) }
   -1
}

fn _lift_sem(list row, dict names, list sem, int addr, int next_addr) list {
   def k = str(sem[0])
   def sx32 = _sem_sx32(sem)
   if k == "nop" { return [] }
   if k == "trap" { return ["halt"] }
   if k == "unk" { _fail("a64 word " + str(sem[1])) return [] }
   if k == "mem" && row.len > 5 && bool(sem[1]) && str(sem[5][0]) == "lit" && int(sem[3]) == 4 {
      _a_wr(int(sem[2]), 32, _c(int(row[5])))
      return []
   }
   if k == "pred" {
      ;; ARM conditional execution: compute unconditionally, keep the old value when the condition fails
      def inner = sem[2]
      def dest = _pred_dest(inner)
      if dest < 0 { _fail("conditional " + str(inner[0])) return [] }
      def old = _a_rd(dest, 32)
      def cv = _a_cond(int(sem[1]))
      def r = _lift_sem(row, names, inner, addr, next_addr)
      _a_wr(dest, 32, ["sel", cv, _a_rd(dest, 32), old])
      return r
   }
   if k == "ldrpc" {
      _lift_call(_load_mem(_a_addr(sem[1]), 4, ""), "", next_addr, -1)
      return ["ret"]
   }
   if k == "pret" { return ["br", _a_cond(int(sem[1])), 1999999999, next_addr] }
   if k == "ldm" {
      def isld = bool(sem[1])
      def base = int(sem[2])
      def mask = int(sem[3])
      def mode = str(sem[4])
      mut cnt = 0
      mut ci = 0
      while ci < 16 { if (mask & (1 << ci)) != 0 { cnt += 1 } ci += 1 }
      def b0 = _a_rd(base, 64)
      def first = mode == "ia" ? 0 : (mode == "ib" ? 4 : (mode == "da" ? 0 - 4 * (cnt - 1) : 0 - 4 * cnt))
      mut j = 0
      mut ri = 0
      mut has_pc = false
      while ri < 16 {
         if (mask & (1 << ri)) != 0 {
            def off = first + 4 * j
            def at = off == 0 ? b0 : _mk("add", b0, _c(off))
            def rid = arm32.regid(ri)
            if ri == 15 { has_pc = true }
            elif isld { _a_wr(rid, 32, _load_mem(at, 4, "")) }
            else { _store_mem(at, 4, _a_rd(rid, 32), "") }
            j += 1
         }
         ri += 1
      }
      if bool(sem[5]) { _a_wr(base, 64, _mk("add", b0, _c((mode == "ia" || mode == "ib") ? 4 * cnt : 0 - 4 * cnt))) }
      if has_pc && isld {
         _wr_var("rax", _rd_var("rdi"))
         return ["ret"]
      }
      return []
   }
   if k == "alu" {
      def op = str(sem[1])
      def rd = int(sem[2])
      def bits = int(sem[5])
      def setf = bool(sem[6])
      def a = _a_rd(int(sem[3]), bits)
      def b = _a_src(sem[4], bits)
      mut bb = b
      mut mop = op
      if op == "adc" || op == "sbc" {
         if setf { _fail("flag-setting " + op) return [] }
         ;; ARM C is the add carry, or NOT borrow after a subtract/compare
         def cin = (_ir_fdesc.len > 0 && str(_ir_fdesc[0]) == "cmp") ? _cc_cond("ae") : _cc_cond("b")
         def cv = ["sel", cin, _c(1), _c(0)]
         def rc = op == "adc" ? _mk("add", _mk("add", a, b), cv) : _mk("sub", _mk("sub", a, b), _mk("sub", _c(1), cv))
         _a_wr(rd, bits, bits < 64 ? _zx(bits, rc) : rc)
         return []
      }
      if op == "orr" { mop = "or" }
      if op == "eor" { mop = "xor" }
      if op == "bic" { mop = "and" bb = ["un", "not", b] }
      if op == "orn" { mop = "or" bb = ["un", "not", b] }
      if op == "eon" { mop = "xor" bb = ["un", "not", b] }
      def r0 = op == "rsub" ? _mk("sub", b, a) : _mk(mop, a, bb)
      def r = bits < 64 ? _zx(bits, r0) : r0
      if !(setf && rd == 31) { if sx32 { _a_wr(rd, 64, _sx(32, r)) } else { _a_wr(rd, bits, r) } }
      if setf {
         if op == "rsub" { _set_flags("cmp", bits, b, a) }
         elif op == "sub" { _set_flags("cmp", bits, a, b) }
         elif op == "add" { _set_flags("add", bits, a, b) }
         elif mop == "and" { _set_flags("test", bits, a, bb) }
         else { _set_flags("test", bits, r, r) }
      }
      return []
   }
   if k == "rrx" {
      _a_wr(int(sem[1]), 32, _mk("or", _mk("shl", _rd_var("Fcy"), _c(31)), ["op", "shr", _a_rd(int(sem[2]), 32), _c(1)]))
      return []
   }
   if k == "shc" {
      def v = _a_rd(int(sem[2]), 32)
      def ty = int(sem[3])
      def amt = int(sem[4])
      def res = _a_shift(v, ty, _c(amt), 32)
      def cv = ty == 0 ? _mk("and", ["op", "shr", v, _c(32 - amt)], _c(1)) : (amt == 1 ? _mk("and", v, _c(1)) : _mk("and", ["op", "shr", ty == 2 ? _sx(32, v) : v, _c(amt - 1)], _c(1)))
      _wr_var("Fcy", cv)
      _a_wr(int(sem[1]), 32, res)
      _set_flags("test", 32, res, res)
      return []
   }
   if k == "movz" { _a_wr(int(sem[1]), int(sem[3]), _c(int(sem[2]))) return [] }
   if k == "movk" {
      def rd = int(sem[1])
      def sh = int(sem[3])
      def bits = int(sem[4])
      def imm = int(sem[2])
      if sh == 48 && imm != 0 { _fail("movk lsl 48") return [] }
      def old = _a_rd(rd, bits)
      def keep = sh == 48 ? 0xffffffffffff : (-1 - (0xffff << sh))
      def nv = _mk("or", sh == 48 ? _mk("and", old, _c(keep)) : _mk("and", old, _c(bits == 32 ? keep & 0xffffffff : keep)), _c(imm << sh))
      _a_wr(rd, bits, nv)
      return []
   }
   if k == "adr" { _a_wr(int(sem[1]), 64, _c(int(sem[2]))) return [] }
   if k == "bfm" {
      def kind = str(sem[1])
      def rd = int(sem[2])
      def immr = int(sem[4])
      def imms = int(sem[5])
      def bits = int(sem[6])
      def src = _a_rd(int(sem[3]), bits)
      if kind == "u" {
         if imms >= immr {
            def width = imms - immr + 1
            _a_wr(rd, bits, immr == 0 ? _zx(width, src) : (width + immr >= bits ? ["op", "shr", _zx(bits, src), _c(immr)] : _zx(width, ["op", "shr", _zx(bits, src), _c(immr)])))
         } else {
            _a_wr(rd, bits, _zx(bits, _mk("shl", _zx(imms + 1, src), _c(bits - immr))))
         }
         return []
      }
      if kind == "s" {
         if imms >= immr {
            def width = imms - immr + 1
            if width + immr >= bits { _a_wr(rd, bits, _zx(bits, ["op", "sar", _sx(bits, src), _c(immr)])) }
            elif width == 1 { _a_wr(rd, bits, _zx(bits, _mk("sub", _c(0), _zx(1, immr == 0 ? src : ["op", "shr", _zx(bits, src), _c(immr)])))) }
            else { _a_wr(rd, bits, _zx(bits, _sx(width, immr == 0 ? src : ["op", "shr", _zx(bits, src), _c(immr)]))) }
         } else {
            _a_wr(rd, bits, _zx(bits, _mk("shl", _sx(imms + 1, src), _c(bits - immr))))
         }
         return []
      }
      def old = _a_rd(rd, bits)
      if imms >= immr {
         def width = imms - immr + 1
         if width >= 60 { _fail("wide bfxil") return [] }
         def m = (1 << width) - 1
         _a_wr(rd, bits, _mk("or", _mk("and", old, _c(-1 - m)), _mk("and", ["op", "shr", _zx(bits, src), _c(immr)], _c(m))))
      } else {
         def width = imms + 1
         def pos = bits - immr
         if pos + width >= 61 { _fail("wide bfi") return [] }
         def m = ((1 << width) - 1) << pos
         _a_wr(rd, bits, _mk("or", _mk("and", old, _c(-1 - m)), _mk("and", _mk("shl", src, _c(pos)), _c(m))))
      }
      return []
   }
   if k == "extr" {
      def bits = int(sem[5])
      def hi = _a_rd(int(sem[2]), bits)
      def lo = _a_rd(int(sem[3]), bits)
      def lsb = int(sem[4])
      if int(sem[2]) == int(sem[3]) { _a_wr(int(sem[1]), bits, _a_rot(hi, _c(lsb), bits)) return [] }
      _a_wr(int(sem[1]), bits, _zx(bits, _mk("or", ["op", "shr", _zx(bits, lo), _c(lsb)], _mk("shl", hi, _c(bits - lsb)))))
      return []
   }
   if k == "shv" {
      def bits = int(sem[5])
      def nm = str(sem[1])
      def kind = nm == "lsl" ? 0 : (nm == "lsr" ? 1 : (nm == "asr" ? 2 : 3))
      def sres = _a_shift(_a_rd(int(sem[3]), bits), kind, _mk("and", _a_rd(int(sem[4]), bits), _c(bits - 1)), bits)
      if sx32 { _a_wr(int(sem[2]), 64, _sx(32, sres)) } else { _a_wr(int(sem[2]), bits, sres) }
      return []
   }
   if k == "shi" {
      def bits = int(sem[5])
      def nm = str(sem[1])
      def kind = nm == "lsl" ? 0 : (nm == "lsr" ? 1 : (nm == "asr" ? 2 : 3))
      def hres = _a_shift(_a_rd(int(sem[3]), bits), kind, _c(int(sem[4])), bits)
      if sx32 { _a_wr(int(sem[2]), 64, _sx(32, hres)) } else { _a_wr(int(sem[2]), bits, hres) }
      return []
   }
   if k == "rem" {
      def bits = int(sem[5])
      def x = _a_rd(int(sem[3]), bits)
      def y = _a_rd(int(sem[4]), bits)
      def rq = bool(sem[1]) ? ["op", "smod", _sx(bits, x), _sx(bits, y)] : ["op", "umod", _zx(bits, x), _zx(bits, y)]
      def rr = _zx(bits, rq)
      if sx32 { _a_wr(int(sem[2]), 64, _sx(32, rr)) } else { _a_wr(int(sem[2]), bits, rr) }
      return []
   }
   if k == "setcc" {
      def x = _a_rd(int(sem[3]), 64)
      def y = _a_src(sem[4], 64)
      def cnd = str(sem[1]) == "lt" ? ["op", "slt", x, y] : ["op", "ult", x, y]
      _a_wr(int(sem[2]), 64, ["sel", cnd, _c(1), _c(0)])
      return []
   }
   if k == "bcmp" {
      def x = _a_rd(int(sem[2]), 64)
      def y = _a_rd(int(sem[3]), 64)
      def cn = str(sem[1])
      def opn = cn == "eq" ? "eq" : (cn == "ne" ? "ne" : (cn == "lt" ? "slt" : (cn == "ge" ? "sge" : (cn == "ltu" ? "ult" : "uge"))))
      return ["br", ["op", opn, x, y], int(sem[4]), next_addr]
   }
   if k == "amo" {
      def asz = int(sem[5])
      def ba = _a_rd(int(sem[3]), 64)
      def old = _load_mem(ba, asz, "")
      def v2 = _a_rd(int(sem[4]), asz == 8 ? 64 : 32)
      def an = str(sem[1])
      mut nv = v2
      if an == "amoadd" { nv = _mk("add", old, v2) }
      elif an == "amoxor" { nv = _mk("xor", old, v2) }
      elif an == "amoor" { nv = _mk("or", old, v2) }
      elif an == "amoand" { nv = _mk("and", old, v2) }
      elif an != "amoswap" { nv = ["callx", an, _c(0), old, v2] }
      _store_mem(ba, asz, nv, "")
      _a_wr(int(sem[2]), 64, asz == 4 ? _sx(32, old) : old)
      return []
   }
   if k == "madd" {
      def bits = int(sem[6])
      def prod = _mk("mul", _a_rd(int(sem[3]), bits), _a_rd(int(sem[4]), bits))
      def ra = int(sem[5])
      mut r = prod
      if ra != 31 { r = bool(sem[1]) ? _mk("sub", _a_rd(ra, bits), prod) : _mk("add", _a_rd(ra, bits), prod) }
      elif bool(sem[1]) { r = ["un", "neg", prod] }
      def r2 = bits < 64 ? _zx(bits, r) : r
      if sx32 { _a_wr(int(sem[2]), 64, _sx(32, r2)) } else { _a_wr(int(sem[2]), bits, r2) }
      return []
   }
   if k == "maddl" {
      def sg = bool(sem[1])
      def x = _a_rd(int(sem[4]), 32)
      def y = _a_rd(int(sem[5]), 32)
      def prod = sg ? _mk("mul", _sx(32, x), _sx(32, y)) : _mk("mul", x, y)
      def ra = int(sem[6])
      mut r = prod
      if ra != 31 { r = bool(sem[2]) ? _mk("sub", _a_rd(ra, 64), prod) : _mk("add", _a_rd(ra, 64), prod) }
      elif bool(sem[2]) { r = ["un", "neg", prod] }
      _a_wr(int(sem[3]), 64, r)
      return []
   }
   if k == "mull" {
      def x = _a_rd(int(sem[4]), 32)
      def y = _a_rd(int(sem[5]), 32)
      def sg = bool(sem[1])
      _a_wr(int(sem[2]), 32, _zx(32, _mk("mul", x, y)))
      _a_wr(int(sem[3]), 32, ["callx", sg ? "smulh32" : "umulh32", _c(0), x, y])
      return []
   }
   if k == "mulh32" {
      _a_wr(int(sem[1]), 32, ["callx", "smulh32", _c(0), _a_rd(int(sem[2]), 32), _a_rd(int(sem[3]), 32)])
      return []
   }
   if k == "mulh" {
      _a_wr(int(sem[2]), 64, ["callx", bool(sem[1]) ? "smulh" : "umulh", _c(0), _a_rd(int(sem[3]), 64), _a_rd(int(sem[4]), 64)])
      return []
   }
   if k == "div" {
      def bits = int(sem[5])
      def x = _a_rd(int(sem[3]), bits)
      def y = _a_rd(int(sem[4]), bits)
      def q = bool(sem[1]) ? ["op", "sdiv", _sx(bits, x), _sx(bits, y)] : ["op", "udiv", _zx(bits, x), _zx(bits, y)]
      if sx32 { _a_wr(int(sem[2]), 64, _sx(32, _zx(bits, q))) } else { _a_wr(int(sem[2]), bits, _zx(bits, q)) }
      return []
   }
   if k == "csel" {
      def variant = int(sem[1])
      def rd = int(sem[2])
      def bits = int(sem[6])
      def c = int(sem[5])
      def rn = int(sem[3])
      def rm = int(sem[4])
      if variant == 1 && rn == 31 && rm == 31 && c < 14 {
         _a_wr(rd, bits, ["sel", _a_cond(c ^ 1), _c(1), _c(0)])
         return []
      }
      if variant == 2 && rn == 31 && rm == 31 && c < 14 {
         _a_wr(rd, bits, ["sel", _a_cond(c ^ 1), _c(bits == 32 ? 0xffffffff : -1), _c(0)])
         return []
      }
      def a = _a_rd(rn, bits)
      def b0 = _a_rd(rm, bits)
      def b = variant == 0 ? b0 : (variant == 1 ? _zx(bits, _mk("add", b0, _c(1))) : (variant == 2 ? _zx(bits, ["un", "not", b0]) : _zx(bits, ["un", "neg", b0])))
      _a_wr(rd, bits, ["sel", _a_cond(c), a, b])
      return []
   }
   if k == "ccmp" {
      def bits = int(sem[6])
      def a = _a_rd(int(sem[2]), bits)
      def b = _a_src(sem[3], bits)
      def guard = _a_cond(int(sem[5]))
      _wr_var("Fc", guard)
      _wr_var("Fa", a)
      _wr_var("Fb", b)
      _ir_fdesc = ["ccmp", bits, int(sem[4]), bool(sem[1])]
      return []
   }
   if k == "rev" {
      def kind = str(sem[1])
      def bits = int(sem[4])
      def v = _a_rd(int(sem[3]), bits)
      mut nm = kind
      if kind == "rev" { nm = bits == 64 ? "bswap64" : "bswap32" }
      _a_wr(int(sem[2]), bits, ["callx", nm == "clz" || nm == "cls" ? nm + to_str(bits) : (nm == "rbit" ? "rbit" + to_str(bits) : nm), _c(0), v])
      return []
   }
   if k == "mem" {
      def a = sem[5]
      def size = int(sem[3])
      def ea = _a_addr(a)
      def rt = int(sem[2])
      if bool(sem[1]) { _a_load(ea, size, int(sem[4]), rt) } else { _a_store(ea, size, rt) }
      _a_writeback(a)
      return []
   }
   if k == "pair" {
      def a = sem[6]
      def size = int(sem[4])
      def ea = _a_addr(a)
      def r1 = int(sem[2])
      def r2 = int(sem[3])
      if bool(sem[1]) {
         def v1 = _load_mem(ea, size, "")
         def v2 = _load_mem(_mk("add", ea, _c(size)), size, "")
         def sx = int(sem[5])
         _a_wr(r1, (sx == 2 || size == 8) ? 64 : 32, sx == 2 ? _sx(32, v1) : v1)
         _a_wr(r2, (sx == 2 || size == 8) ? 64 : 32, sx == 2 ? _sx(32, v2) : v2)
      } else {
         _store_mem(ea, size, _a_rd(r1, size == 8 ? 64 : 32), "")
         _store_mem(_mk("add", ea, _c(size)), size, _a_rd(r2, size == 8 ? 64 : 32), "")
      }
      _a_writeback(a)
      return []
   }
   if k == "stx" {
      _a_store(_a_addr(sem[4]), int(sem[3]), int(sem[2]))
      _a_wr(int(sem[1]), 32, _c(0))
      return []
   }
   if k == "vop" { _a_vop(sem) return [] }
   if k == "fcmp" {
      _set_flags("fcmp", 64, _rd_var("q" + to_str(int(sem[1]))), int(sem[2]) < 0 ? _c(0) : _rd_var("q" + to_str(int(sem[2]))))
      return []
   }
   if k == "fcsel" {
      _wr_var("q" + to_str(int(sem[1])), ["sel", _a_cond(int(sem[4])), _rd_var("q" + to_str(int(sem[2]))), _rd_var("q" + to_str(int(sem[3])))])
      return []
   }
   if k == "vmem" {
      def ea = _a_addr(sem[4])
      def rt = int(sem[2])
      if bool(sem[1]) { _wr_var("q" + to_str(rt), _load_mem(ea, int(sem[3]), "")) }
      else { _store_mem(ea, int(sem[3]), _rd_var("q" + to_str(rt)), "") }
      _a_writeback(sem[4])
      return []
   }
   if k == "vpair" {
      def ea = _a_addr(sem[5])
      def b = int(sem[4])
      if bool(sem[1]) {
         _wr_var("q" + to_str(int(sem[2])), _load_mem(ea, b, ""))
         _wr_var("q" + to_str(int(sem[3])), _load_mem(_mk("add", ea, _c(b)), b, ""))
      } else {
         _store_mem(ea, b, _rd_var("q" + to_str(int(sem[2]))), "")
         _store_mem(_mk("add", ea, _c(b)), b, _rd_var("q" + to_str(int(sem[3]))), "")
      }
      _a_writeback(sem[5])
      return []
   }
   if k == "vmemn" {
      def ea = _a_addr(sem[5])
      def n = int(sem[3])
      def b = int(sem[4])
      mut j = 0
      while j < n {
         def reg = "q" + to_str((int(sem[2]) + j) & 31)
         def at = j == 0 ? ea : _mk("add", ea, _c(b * j))
         if bool(sem[1]) { _wr_var(reg, _load_mem(at, b, "")) } else { _store_mem(at, b, _rd_var(reg), "") }
         j += 1
      }
      _a_writeback(sem[5])
      return []
   }
   if k == "mrs" { _a_wr(int(sem[1]), 64, ["callx", "mrs_" + str.to_hex(int(sem[2]), 0), _c(0)]) return [] }
   if k == "b" { return ["jmp", int(sem[1])] }
   if k == "bcond" {
      def c = int(sem[1])
      if c >= 14 { return ["jmp", int(sem[2])] }
      return ["br", _a_cond(c), int(sem[2]), next_addr]
   }
   if k == "cb" {
      def v = _a_rd(int(sem[2]), int(sem[3]))
      return ["br", ["op", bool(sem[1]) ? "ne" : "eq", v, _c(0)], int(sem[4]), next_addr]
   }
   if k == "tb" {
      def v = _a_rd(int(sem[2]), 64)
      def bt = ["op", "shr", v, _c(int(sem[3]))]
      return ["br", ["op", bool(sem[1]) ? "ne" : "eq", _mk("and", bt, _c(1)), _c(0)], int(sem[4]), next_addr]
   }
   if k == "bl" {
      def tgt = int(sem[1])
      def cname = str(names.get("c" + to_str(addr), ""))
      def nm = cname.len > 0 ? cname : "sub_" + str.to_hex(tgt, 0)
      def ar0 = names.get("a" + to_str(addr), [-1])
      _lift_call(_c(tgt), nm, next_addr, int(ar0[0]))
      _wr_var("rdi", _rd_var("rax"))
      return []
   }
   if k == "blr" {
      def cname = str(names.get("c" + to_str(addr), ""))
      _lift_call(cname.len > 0 && cname != "call_indirect" ? _c(0) : _a_rd(int(sem[1]), 64), cname == "call_indirect" ? "" : cname, next_addr, -1)
      _wr_var("rdi", _rd_var("rax"))
      return []
   }
   if k == "br" {
      _lift_call(_a_rd(int(sem[1]), 64), "", next_addr, -1)
      return ["ret"]
   }
   if k == "ret" {
      if _ir_wide && _ir_arch == "aarch64" { _wr_var("rax", ["callx", "pair128", _c(0), _rd_var("rdi"), _rd_var("rsi")]) }
      elif _ir_wide { _wr_var("rax", _mk("or", _w32(_rd_var("rdi")), _mk("shl", _w32(_rd_var("rsi")), _c(32)))) }
      else { _wr_var("rax", _rd_var("rdi")) }
      return ["ret"]
   }
   if k == "svc" {
      _flush_mem_values()
      def rt = _new_tmp()
      _emit_stmt(["call", "syscall", _c(0), [_ir_arch == "riscv64" ? _rd_var("r11") : (_ir_arch == "arm32" ? _rd_var("r14") : _rd_var("x8")), _rd_var("rdi"), _rd_var("rsi"), _rd_var("rdx"), _rd_var("rcx"), _rd_var("r8"), _rd_var("r9")], rt])
      _wr_var("rdi", _v(rt))
      return []
   }
   _fail("a64 form " + k)
   []
}

fn _lift_insn(list row, dict names) list {
   if _ir_arch == "aarch64" || _ir_arch == "riscv64" || _ir_arch == "arm32" { return _lift_a64(row, names) }
   def addr = int(row[0])
   def m = str(row[1])
   def ops_txt = str(row[2])
   def next_addr = addr + int(row[3])
   def parts = ops_txt.len > 0 ? dasm.split_operands(ops_txt) : []
   mut ops = []
   mut pi = 0
   while pi < parts.len { ops = ops.append(_parse_operand(str(parts[pi]))) pi += 1 }
   if startswith(m, "lock ") {
      ;; the lock prefix only makes the access atomic; lift the plain operation
      mut r2 = [row[0], str._substr(m, 5, m.len), row[2], row[3]]
      mut ri = 4
      while ri < row.len { r2 = r2.append(row[ri]) ri += 1 }
      return _lift_insn(r2, names)
   }
   if startswith(m, "prefetch") || m == "pushf" || m == "popf" || m == "pushfq" || m == "popfq" || m == "cld" || m == "std" || m == "lfence" || m == "mfence" || m == "sfence" || m == "xgetbv" && false { return [] }
   if m == "nop" || m == "endbr64" || m == "int3" || m == "pause" || m == "ud2" && false { return [] }
   if m == "ret" || m == "retn" {
      return ["ret"]
   }
   if m == "ud2" || m == "hlt" { return ["halt"] }
   if m == "tailcall" {
      def tcn = str(names.get("c" + to_str(addr), ""))
      _lift_call(_c(int(ops[0][1])), tcn.len > 0 ? tcn : "sub_" + str.to_hex(int(ops[0][1]), 0), next_addr, -1)
      return ["ret"]
   }
   if m == "swset" {
      ;; synthetic row from the switch rewrite: remember the table index
      _wr_var("Fsw", _zx(32, _read_op(ops[0], 64, next_addr)))
      return []
   }
   if m == "jsw" && ops.len == 2 {
      def kv = int(ops[0][1])
      def tg = int(ops[1][1])
      return ["br", ["op", "eq", _rd_var("Fsw"), _c(kv)], tg, next_addr]
   }
   if m == "jmp" {
      if ops.len == 1 && str(ops[0][0]) == "i" { return ["jmp", int(ops[0][1]) + 0] }
      if ops.len == 1 && str(ops[0][0]) == "x" { return ["jmp", dasm.target_address(ops_txt, "x86_64", addr)] }
      if ops.len == 1 {
         ;; computed jump with no recovered table: treat as a tail call through the target
         _lift_call(_read_op(ops[0], 64, next_addr), "", next_addr, -1)
         return ["ret"]
      }
      _fail("indirect jmp")
      return []
   }
   def cc = _jcc_name(m)
   if cc.len > 0 && ops.len == 1 && m != "jmp" {
      def tgt = dasm.target_address(ops_txt, "x86_64", addr)
      def cond = _cc_cond(cc)
      return ["br", cond, tgt, next_addr]
   }
   if m == "call" {
      def tgt = dasm.target_address(ops_txt, "x86_64", addr)
      def cname = str(names.get("c" + to_str(addr), ""))
      if ops.len == 1 && (str(ops[0][0]) == "i" || str(ops[0][0]) == "x") && tgt != 0 {
         def nm = cname.len > 0 ? cname : "sub_" + str.to_hex(tgt, 0)
         def ar0 = names.get("a" + to_str(addr), [-1])
         _lift_call(_c(tgt), nm, next_addr, int(ar0[0]))
         return []
      }
      if cname.len > 0 && cname != "call_indirect" {
         def ar1 = names.get("a" + to_str(addr), [-1])
         _lift_call(_c(0), cname, next_addr, int(ar1[0]))
         return []
      }
      def te = ops.len == 1 ? _read_op(ops[0], 64, next_addr) : _c(0)
      _lift_call(te, "", next_addr, -1)
      return []
   }
   if m == "push" && ops.len == 1 {
      def sp0 = _rd_var("rsp")
      def nsp = _mk("add", sp0, _c(-8))
      def val = _read_op(ops[0], 64, next_addr)
      _store_mem(nsp, 8, val, "")
      _wr_var("rsp", nsp)
      return []
   }
   if m == "pop" && ops.len == 1 {
      def sp0 = _rd_var("rsp")
      def val = _load_mem(sp0, 8, "")
      _wr_var("rsp", _mk("add", sp0, _c(8)))
      _write_op(ops[0], val, 64, next_addr)
      return []
   }
   if m == "leave" {
      def bp = _rd_var("rbp")
      _wr_var("rsp", _mk("add", bp, _c(8)))
      _wr_var("rbp", _load_mem(bp, 8, ""))
      return []
   }
   if m == "mov" && ops.len == 2 {
      def bits = _op_bits(ops[0], _op_bits(ops[1], 64))
      def v = _read_op(ops[1], bits, next_addr)
      _write_op(ops[0], v, bits, next_addr)
      return []
   }
   if (m == "movzx" || m == "movsx" || m == "movsxd") && ops.len == 2 {
      def sbits = _op_bits(ops[1], 8)
      def dbits = _op_bits(ops[0], 32)
      def sv = _read_op(ops[1], sbits, next_addr)
      def v = m == "movzx" ? sv : _sx(sbits, sv)
      _write_op(ops[0], dbits == 32 && m != "movzx" ? _zx(32, v) : v, dbits, next_addr)
      return []
   }
   if m == "cdqe" { _wr_var("rax", _sx(32, _rd_var("rax"))) return [] }
   if m == "cwde" { _wr_var("rax", _zx(32, _sx(16, _rd_var("rax")))) return [] }
   if m == "cdq" || m == "cltd" {
      _wr_var("rdx", _zx(32, ["op", "sar", _sx(32, _rd_var("rax")), _c(31)]))
      return []
   }
   if m == "cqo" { _wr_var("rdx", ["op", "sar", _rd_var("rax"), _c(63)]) return [] }
   if m == "lea" && ops.len == 2 {
      def bits = _op_bits(ops[0], 64)
      def a = _addr_of(ops[1], next_addr)
      _write_op(ops[0], bits == 32 ? _zx(32, a) : a, bits, next_addr)
      return []
   }
   def bop = _binop_name(m)
   if bop.len > 0 && ops.len == 2 {
      def bits = _op_bits(ops[0], _op_bits(ops[1], 64))
      def a = _read_op(ops[0], bits, next_addr)
      mut b = _read_op(ops[1], bits, next_addr)
      if str(ops[1][0]) == "i" && bits == 64 { b = _c(int(ops[1][1])) }
      def r = bits < 64 ? _zx(bits, _mk(bop, a, b)) : _mk(bop, a, b)
      if bop == "xor" && str(ops[0][0]) == "r" && str(ops[1][0]) == "r" && ops[0][1] == ops[1][1] && ops[0][2] == ops[1][2] {
         _write_op(ops[0], _c(0), bits, next_addr)
         _set_flags("res", bits, _c(0), _c(0))
         return []
      }
      _write_op(ops[0], r, bits, next_addr)
      if bop == "sub" { _set_flags("cmp", bits, a, b) }
      elif bop == "and" || bop == "or" || bop == "xor" { _set_flags("res", bits, r, _c(0)) }
      elif bop == "add" { _set_flags("add", bits, a, b) }
      else { _set_flags("res", bits, r, _c(0)) }
      return []
   }
   if (m == "cmp" || m == "test") && ops.len == 2 {
      def bits = _op_bits(ops[0], _op_bits(ops[1], 64))
      def a = _read_op(ops[0], bits, next_addr)
      mut b = _read_op(ops[1], bits, next_addr)
      if str(ops[1][0]) == "i" { b = _c(_zx_int(int(ops[1][1]), bits)) }
      _set_flags(m == "cmp" ? "cmp" : "test", bits, a, b)
      return []
   }
   if (m == "inc" || m == "dec") && ops.len == 1 {
      def bits = _op_bits(ops[0], 64)
      def a = _read_op(ops[0], bits, next_addr)
      def r = _zx(bits, _mk("add", a, _c(m == "inc" ? 1 : -1)))
      _write_op(ops[0], r, bits, next_addr)
      _set_flags("res", bits, r, _c(0))
      return []
   }
   if (m == "neg" || m == "not") && ops.len == 1 {
      def bits = _op_bits(ops[0], 64)
      def a = _read_op(ops[0], bits, next_addr)
      def r = _zx(bits, ["un", m, a])
      _write_op(ops[0], r, bits, next_addr)
      if m == "neg" { _set_flags("cmp", bits, _c(0), a) }
      return []
   }
   if (m == "shl" || m == "sal" || m == "shr" || m == "sar") && (ops.len == 2 || ops.len == 1) {
      def bits = _op_bits(ops[0], 64)
      def a = _read_op(ops[0], bits, next_addr)
      def cnt = ops.len == 2 ? _read_op(ops[1], 8, next_addr) : _c(1)
      mut r = a
      if m == "shl" || m == "sal" { r = _zx(bits, _mk("shl", a, cnt)) }
      elif m == "shr" { r = _zx(bits, ["op", "shr", _zx(bits, a), cnt]) }
      else { r = _zx(bits, ["op", "sar", _sx(bits, a), cnt]) }
      _write_op(ops[0], r, bits, next_addr)
      _set_flags("res", bits, r, _c(0))
      return []
   }
   if (m == "rol" || m == "ror") && ops.len == 2 {
      def bits = _op_bits(ops[0], 64)
      def a = _read_op(ops[0], bits, next_addr)
      def cnt = _read_op(ops[1], 8, next_addr)
      def rn = (m == "rol" ? "rotl" : "rotr") + to_str(bits)
      _write_op(ops[0], _zx(bits, ["callx", rn, _c(0), _zx(bits, a), _mk("and", _strip_low(cnt, 8), _c(bits - 1))]), bits, next_addr)
      _ir_fdesc = []
      return []
   }
   if (m == "mul" || m == "imul") && ops.len == 1 {
      ;; widening multiply: rdx:rax = rax * src (low half in rax, high half via umulh/smulh)
      def bits = _op_bits(ops[0], 64)
      def src = _read_op(ops[0], bits, next_addr)
      def acc = _rd_var(bits == 64 ? "rax" : "rax")
      def sg = m == "imul"
      if bits == 64 {
         def lo = _mk("mul", acc, src)
         def hi = ["callx", sg ? "smulh" : "umulh", _c(0), acc, src]
         _wr_var("rdx", hi)
         _wr_var("rax", lo)
         _set_flags("mulo", 64, sg ? ["op", "xor", hi, ["op", "sar", lo, _c(63)]] : hi, _c(0))
         return []
      } elif bits == 32 {
         def prod = sg ? _mk("mul", _sx(32, acc), _sx(32, src)) : _mk("mul", _zx(32, acc), _zx(32, src))
         _wr_var("rdx", _zx(32, ["op", "shr", prod, _c(32)]))
         _wr_var("rax", _zx(32, prod))
         _set_flags("mulo", 32, sg ? ["op", "xor", prod, _sx(32, prod)] : ["op", "shr", prod, _c(32)], _c(0))
         return []
      } else { _fail("widening multiply width " + to_str(bits)) }
      _ir_fdesc = []
      return []
   }
   if (m == "adc" || m == "sbb") && ops.len == 2 {
      ;; carry-in comes from the producing compare/add: CF = (cc "b")
      def bits = _op_bits(ops[0], _op_bits(ops[1], 64))
      def a = _read_op(ops[0], bits, next_addr)
      def b = _read_op(ops[1], bits, next_addr)
      def cf = ["sel", _cc_cond("b"), _c(1), _c(0)]
      def r = m == "adc" ? _mk("add", _mk("add", a, b), cf) : _mk("sub", _mk("sub", a, b), cf)
      _write_op(ops[0], bits < 64 ? _zx(bits, r) : r, bits, next_addr)
      _ir_fdesc = []
      return []
   }
   if m == "movq" && ops.len == 2 && (_is_xmm(str(parts[0])) || _is_xmm(str(parts[1]))) {
      if _is_xmm(str(parts[0])) {
         def v = _is_xmm(str(parts[1])) ? _rd_var(str.strip(str(parts[1]))) : (str(ops[1][0]) == "m" ? _load_mem(_addr_of(ops[1], next_addr), 8, str(ops[1][6])) : _read_op(ops[1], 64, next_addr))
         _wr_var(str.strip(str(parts[0])), v)
         return []
      }
      if str(ops[0][0]) == "m" {
         _flush_mem_values()
         _emit_stmt(["store", 8, _addr_of(ops[0], next_addr), _rd_var(str.strip(str(parts[1])))])
         return []
      }
      _write_op(ops[0], _rd_var(str.strip(str(parts[1]))), 64, next_addr)
      return []
   }
   if m == "movd" && ops.len == 2 && (_is_xmm(str(parts[0])) || _is_xmm(str(parts[1]))) {
      if _is_xmm(str(parts[0])) {
         def v = _is_xmm(str(parts[1])) ? _rd_var(str.strip(str(parts[1]))) : (str(ops[1][0]) == "m" ? _load_mem(_addr_of(ops[1], next_addr), 4, str(ops[1][6])) : _zx(32, _read_op(ops[1], 32, next_addr)))
         _wr_var(str.strip(str(parts[0])), _zx(32, v))
         return []
      }
      def lo = _zx(32, _rd_var(str.strip(str(parts[1]))))
      if str(ops[0][0]) == "m" {
         _flush_mem_values()
         _emit_stmt(["store", 4, _addr_of(ops[0], next_addr), lo])
      } else { _write_op(ops[0], lo, 32, next_addr) }
      return []
   }
   if ops.len >= 2 && _is_xmm(str(parts[0])) && _is_packed_op(m) {
      ;; packed-integer / shuffle ops: the register is an opaque value derived from its inputs
      mut args = [_rd_var(str.strip(str(parts[0])))]
      mut oi = 1
      while oi < ops.len {
         def op = ops[oi]
         if _is_xmm(str.strip(str(parts[oi]))) { args = args.append(_rd_var(str.strip(str(parts[oi])))) }
         elif str(op[0]) == "m" { args = args.append(_load_mem(_addr_of(op, next_addr), 16, str(op[6]))) }
         else { args = args.append(_read_op(op, 64, next_addr)) }
         oi += 1
      }
      mut call = ["callx", m, _c(0)]
      mut ai = 0
      while ai < args.len { call = call.append(args[ai]) ai += 1 }
      _wr_var(str.strip(str(parts[0])), call)
      return []
   }
   if (m == "bsr" || m == "bsf" || m == "tzcnt" || m == "lzcnt" || m == "popcnt") && ops.len == 2 {
      def bits = _op_bits(ops[0], 64)
      def v = _read_op(ops[1], bits, next_addr)
      _write_op(ops[0], ["callx", m + to_str(bits), _c(0), v], bits, next_addr)
      _ir_fdesc = []
      return []
   }
   def full_insn = m + " " + ops_txt
   if startswith(m, "rep") && (str.find(full_insn, "stos") >= 0 || str.find(full_insn, "movs") >= 0) && str.find(full_insn, "movsx") < 0 {
      ;; rep stos / rep movs: a block fill or copy of rcx elements
      def isstos = str.find(full_insn, "stos") >= 0
      def sc = str.find(full_insn, "q ") >= 0 || full_insn[full_insn.len - 1] == 113 ? 8 : (str.find(full_insn, "d") >= 0 && str.find(full_insn, "movsd") >= 0 || str.find(full_insn, "stosd") >= 0 ? 4 : (str.find(full_insn, "w") >= 0 && (str.find(full_insn, "stosw") >= 0 || str.find(full_insn, "movsw") >= 0) ? 2 : 1))
      def n = _mk("mul", _rd_var("rcx"), _c(sc))
      _flush_mem_values()
      def rt = _new_tmp()
      if isstos {
         _emit_stmt(["call", "memset", _c(0), [_rd_var("rdi"), _rd_var("rax"), n], rt])
      } else {
         _emit_stmt(["call", "memcpy", _c(0), [_rd_var("rdi"), _rd_var("rsi"), n], rt])
         _wr_var("rsi", _mk("add", _rd_var("rsi"), n))
      }
      _wr_var("rdi", _mk("add", _rd_var("rdi"), n))
      _wr_var("rcx", _c(0))
      _ir_fdesc = []
      return []
   }
   if (m == "comisd" || m == "ucomisd" || m == "comiss" || m == "ucomiss") && ops.len == 2 {
      def fb = str(ops[1][0]) == "m" ? _load_mem(_addr_of(ops[1], next_addr), 8, str(ops[1][6])) : _rd_var(str.strip(str(parts[1])))
      _set_flags("fcmp", 64, _rd_var(str.strip(str(parts[0]))), fb)
      return []
   }
   if (m == "cvtsi2sd" || m == "cvtsi2ss") && ops.len == 2 && _is_xmm(str(parts[0])) {
      _wr_var(str.strip(str(parts[0])), ["callx", m, _c(0), _read_op(ops[1], _op_bits(ops[1], 64), next_addr)])
      return []
   }
   if (m == "cvttsd2si" || m == "cvttss2si" || m == "cvtsd2si" || m == "cvtss2si") && ops.len == 2 {
      def fv = str(ops[1][0]) == "m" ? _load_mem(_addr_of(ops[1], next_addr), 8, str(ops[1][6])) : _rd_var(str.strip(str(parts[1])))
      def bits = _op_bits(ops[0], 64)
      _write_op(ops[0], ["callx", m, _c(0), fv], bits, next_addr)
      return []
   }
   if (m == "movsd" || m == "movss") && ops.len == 2 && str(ops[0][0]) == "m" && _is_xmm(str(parts[1])) {
      _flush_mem_values()
      _emit_stmt(["store", m == "movsd" ? 8 : 4, _addr_of(ops[0], next_addr), _rd_var(str.strip(str(parts[1])))])
      return []
   }
   if m == "cpuid" {
      def leaf = _rd_var("rax")
      def sub = _rd_var("rcx")
      _wr_var("rax", ["callx", "cpuid_eax", _c(0), leaf, sub])
      _wr_var("rbx", ["callx", "cpuid_ebx", _c(0), leaf, sub])
      _wr_var("rcx", ["callx", "cpuid_ecx", _c(0), leaf, sub])
      _wr_var("rdx", ["callx", "cpuid_edx", _c(0), leaf, sub])
      _ir_fdesc = []
      return []
   }
   if (m == "bts" || m == "btr" || m == "btc") && ops.len == 2 {
      def bits = _op_bits(ops[0], 64)
      def val = _read_op(ops[0], bits, next_addr)
      def idx = _read_op(ops[1], bits, next_addr)
      def mask = ["op", "shl", _c(1), _mk("and", idx, _c(bits - 1))]
      _set_flags("bt", bits, val, idx)
      def nv = m == "bts" ? _mk("or", val, mask) : (m == "btr" ? _mk("and", val, ["un", "not", mask]) : _mk("xor", val, mask))
      _write_op(ops[0], bits < 64 ? _zx(bits, nv) : nv, bits, next_addr)
      return []
   }
   if m == "bswap" && ops.len == 1 {
      def bits = _op_bits(ops[0], 64)
      def v = _read_op(ops[0], bits, next_addr)
      _write_op(ops[0], bits == 64 ? ["callx", "bswap64", _c(0), v] : _zx(32, ["callx", "bswap32", _c(0), v]), bits, next_addr)
      return []
   }
   if m == "bt" && ops.len == 2 {
      def bits = _op_bits(ops[0], 64)
      _set_flags("bt", bits, _read_op(ops[0], bits, next_addr), _read_op(ops[1], bits, next_addr))
      return []
   }
   if (m == "movdqu" || m == "movdqa" || m == "movaps" || m == "movups" || m == "movapd" || m == "movupd") && ops.len == 2 {
      ;; 128-bit moves: xmm registers are opaque 16-byte values
      if _is_xmm(str(parts[0])) {
         def v = _is_xmm(str(parts[1])) ? _rd_var(str.strip(str(parts[1]))) : _load_mem(_addr_of(ops[1], next_addr), 16, str(ops[1][6]))
         _wr_var(str.strip(str(parts[0])), v)
         return []
      }
      if _is_xmm(str(parts[1])) && str(ops[0][0]) == "m" {
         _flush_mem_values()
         _emit_stmt(["store", 16, _addr_of(ops[0], next_addr), _rd_var(str.strip(str(parts[1])))])
         return []
      }
   }
   if (m == "pxor" || m == "xorps" || m == "xorpd") && ops.len == 2 && _is_xmm(str(parts[0])) && str.strip(str(parts[0])) == str.strip(str(parts[1])) {
      _wr_var(str.strip(str(parts[0])), _c(0))
      return []
   }
   if m == "imul" && ops.len >= 2 {
      def bits = _op_bits(ops[0], 64)
      def a = ops.len == 3 ? _read_op(ops[1], bits, next_addr) : _read_op(ops[0], bits, next_addr)
      def b = ops.len == 3 ? _read_op(ops[2], bits, next_addr) : _read_op(ops[1], bits, next_addr)
      _write_op(ops[0], _zx(bits, _mk("mul", a, b)), bits, next_addr)
      _ir_fdesc = []
      return []
   }
   if (m == "idiv" || m == "div") && ops.len == 1 {
      def bits = _op_bits(ops[0], 32)
      def d = _read_op(ops[0], bits, next_addr)
      def num = bits == 64 ? _rd_var("rax") : _rd_var("rax")
      def sg = m == "idiv"
      def q = sg ? ["op", "sdiv", _sx(bits, num), _sx(bits, d)] : ["op", "udiv", _zx(bits, num), _zx(bits, d)]
      def rm = sg ? ["op", "smod", _sx(bits, num), _sx(bits, d)] : ["op", "umod", _zx(bits, num), _zx(bits, d)]
      _wr_var("rdx", _zx(bits, rm))
      _wr_var("rax", _zx(bits, q))
      _ir_fdesc = []
      return []
   }
   if startswith(m, "cmov") && ops.len == 2 {
      def bits = _op_bits(ops[0], 64)
      def c = _cc_cond(_sub(m, 4, m.len))
      def old = _read_op(ops[0], bits, next_addr)
      def nw = _read_op(ops[1], bits, next_addr)
      _write_op(ops[0], ["sel", c, nw, old], bits, next_addr)
      return []
   }
   if startswith(m, "set") && ops.len == 1 {
      def c = _cc_cond(_sub(m, 3, m.len))
      _write_op(ops[0], ["sel", c, _c(1), _c(0)], 8, next_addr)
      return []
   }
   if m == "xchg" && ops.len == 2 {
      def bits = _op_bits(ops[0], 64)
      def a = _read_op(ops[0], bits, next_addr)
      def b = _read_op(ops[1], bits, next_addr)
      _write_op(ops[0], b, bits, next_addr)
      _write_op(ops[1], a, bits, next_addr)
      return []
   }
   ;; Nothing models this instruction: keep going with an opaque operation instead of giving up on the function.
   if opts_lenient && m.len > 0 && m != "(bad)" && m != "unsupported" {
      mut nm = ""
      mut ni = 0
      while ni < m.len { def ch = load8(m, ni) nm = nm + ((ch >= 97 && ch <= 122 || ch >= 48 && ch <= 57) ? chr(ch) : "_") ni += 1 }
      mut args = []
      mut oi = 0
      while oi < ops.len {
         if str(ops[oi][0]) == "m" { args = append(args, _load_mem(_addr_of(ops[oi], next_addr), 8, str(ops[oi][6]))) }
         elif _is_xmm(str.strip(str(parts[oi]))) { args = append(args, _rd_var(str.strip(str(parts[oi])))) }
         else { args = append(args, _read_op(ops[oi], _op_bits(ops[oi], 64), next_addr)) }
         oi += 1
      }
      if ops.len >= 1 && _is_xmm(str.strip(str(parts[0]))) {
         mut call = ["callx", "asm_" + nm, _c(0)]
         mut ai = 0
         while ai < args.len { call = append(call, args[ai]) ai += 1 }
         _wr_var(str.strip(str(parts[0])), call)
         return []
      }
      if ops.len >= 1 && str(ops[0][0]) != "m" && _reg_info(str.strip(str(parts[0]))).len > 0 {
         mut call = ["callx", "asm_" + nm, _c(0)]
         mut ai = 0
         while ai < args.len { call = append(call, args[ai]) ai += 1 }
         _write_op(ops[0], call, _op_bits(ops[0], 64), next_addr)
         _ir_fdesc = []
         return []
      }
      _flush_mem_values()
      _emit_stmt(["call", "asm_" + nm, _c(0), args, _new_tmp()])
      _ir_fdesc = []
      return []
   }
   _fail("insn " + m + " " + ops_txt)
   []
}

;; ---------------------------------------------------------------- blocks
fn _row_is_term(str m) bool {
   m == "jmp" || m == "ret" || m == "retn" || (startswith(m, "j") && m != "jmp") || m == "ud2" || m == "hlt"
}

fn _noreturn_name(str n) bool {
   n == "exit" || n == "_exit" || n == "abort" || n == "__stack_chk_fail" || n == "__assert_fail" ||
   n == "longjmp" || n == "_Exit" || n == "quick_exit" || n == "__cxa_throw" || n == "pthread_exit"
}

;; Returns blocks as [start_idx, end_idx_exclusive]; leaders via address map.
fn _find_blocks(list rows, dict names) list {
   mut leaders = dict()
   mut i = 0
   leaders = leaders.set("0", true)
   mut by_addr = dict()
   while i < rows.len { if !by_addr.contains(to_str(int(rows[i][0]))) { by_addr = by_addr.set(to_str(int(rows[i][0])), [i]) } i += 1 }
   i = 0
   while i < rows.len {
      def r = rows[i]
      def m = str(r[1])
      def ops_txt = str(r[2])
      if _row_is_term(m) {
         if m != "ret" && m != "retn" && m != "ud2" && m != "hlt" {
            def tgt = _row_target(r)
            def tiv = by_addr.get(to_str(tgt), [])
            def ti = tiv.len > 0 ? int(tiv[0]) : -1
            if ti >= 0 { leaders = leaders.set(to_str(ti), true) }
         }
         if i + 1 < rows.len { leaders = leaders.set(to_str(i + 1), true) }
      } elif m == "call" {
         def nm = str(names.get("c" + to_str(int(r[0])), ""))
         if _noreturn_name(nm) && i + 1 < rows.len { leaders = leaders.set(to_str(i + 1), true) }
      }
      i += 1
   }
   mut blocks = []
   mut start = 0
   i = 1
   while i <= rows.len {
      if i == rows.len || leaders.get(to_str(i), false) {
         blocks = blocks.append([start, i])
         start = i
      }
      i += 1
   }
   blocks
}

fn _row_target(list r) int {
   if str(r[1]) == "jsw" {
      def parts = dasm.split_operands(str(r[2]))
      return parts.len == 2 ? _parse_int(str(parts[1])) : 0
   }
   dasm.target_address(str(r[2]), "x86_64", int(r[0]))
}

fn _push_block_at(list out, list blocks, list rows, int addr) list {
   mut k = 0
   while k < blocks.len {
      if int(rows[int(blocks[k][0])][0]) == addr { return out.append(_bi(k)) }
      k += 1
   }
   out
}

;; Successor block indices derived from the last instruction.
fn _static_succ(list blocks, list rows, int b, dict names) list {
   def last = rows[int(blocks[b][1]) - 1]
   def m = str(last[1])
   def has_next = b + 1 < blocks.len
   if m == "ret" || m == "retn" || m == "ud2" || m == "hlt" { return [] }
   if m == "jmp" {
      return _push_block_at([], blocks, rows, _row_target(last))
   }
   if startswith(m, "j") {
      mut out = _push_block_at([], blocks, rows, _row_target(last))
      if has_next {
         mut dup = false
         if out.len > 0 { if int(out[0]) == b + 1 { dup = true } }
         if !dup { out = out.append(_bi(b + 1)) }
      }
      return out
   }
   if m == "call" {
      if _noreturn_name(str(names.get("c" + to_str(int(last[0])), ""))) { return [] }
   }
   if has_next { return [_bi(b + 1)] }
   []
}

;; ---------------------------------------------------------------- expression walkers
fn _uses_into(any e, list acc) list {
   if !is_list(e) { return acc }
   def t = _tag(e)
   if t == "v" {
      def n = str(e[1])
      if !_list_has_str(acc, n) { return acc.append(n) }
      return acc
   }
   mut out = acc
   mut i = 1
   while i < e.len {
      if is_list(e[i]) { out = _uses_into(e[i], out) }
      i += 1
   }
   out
}

fn _list_has_str(list xs, str n) bool {
   mut i = 0
   while i < xs.len { if xs[i] == n { return true } i += 1 }
   false
}

fn _subst_var(any e, str name, any rep) any {
   if !is_list(e) { return e }
   def t = _tag(e)
   if t == "v" { return str(e[1]) == name ? rep : e }
   mut out = [e[0]]
   mut i = 1
   while i < e.len {
      def ei = e[i]
      out = out.append(is_list(ei) ? _subst_var(ei, name, rep) : ei)
      i += 1
   }
   out
}

fn _count_var(any e, str name) int {
   if !is_list(e) { return 0 }
   if _tag(e) == "v" { return str(e[1]) == name ? 1 : 0 }
   mut n = 0
   mut i = 1
   while i < e.len { if is_list(e[i]) { n += _count_var(e[i], name) } i += 1 }
   n
}

fn _stmt_exprs(list st) list {
   def k = str(st[0])
   if k == "set" { return [st[2]] }
   if k == "store" { return [st[2], st[3]] }
   if k == "call" {
      mut xs = [st[2]]
      mut i = 0
      while i < st[3].len {
         def ai = st[3][i]
         xs = xs.append(ai)
         i += 1
      }
      return xs
   }
   []
}

fn _term_exprs(list t) list {
   if t.len == 0 { return [] }
   def k = str(t[0])
   if k == "br" { return [t[1]] }
   if k == "ret" && t.len > 1 && is_list(t[1]) { return [t[1]] }
   []
}

;; ---------------------------------------------------------------- lifting driver
;; block record: [stmts, term, entry_sp, entry_bp, exit_sp, exit_bp, fdesc_exit]
fn _fix_ret(any t) list {
   def k = str(t.get(0, ""))
   if k == "ret" { return _ret_term() }
   t
}

fn _ret_term() list { ["ret", _rd_var("rax")] }

fn _lift_block(list rows, list blocks, int b, dict names, list entry_info) list {
   _ir_vals = dict()
   _ir_stmts = []
   _ir_fdesc = entry_info.len > 2 ? entry_info[2] : []
   mut entry_vals = dict()
   def e_sp = entry_info.len > 0 ? entry_info[0] : nil
   def e_bp = entry_info.len > 1 ? entry_info[1] : nil
   if e_sp != nil { entry_vals = entry_vals.set("rsp", e_sp) }
   if e_bp != nil { entry_vals = entry_vals.set("rbp", e_bp) }
   _ir_vals = dict()
   mut ek = entry_vals.keys()
   mut eki = 0
   while eki < ek.len {
      _ir_vals = _ir_vals.set(str(ek[eki]), entry_vals.get(str(ek[eki]), nil))
      eki += 1
   }
   mut term = []
   mut i = int(blocks[b][0])
   def endi = int(blocks[b][1])
   while i < endi {
      def r = _lift_insn(rows[i], names)
      if r.len > 0 { term = r }
      if _ir_fail.len > 0 { return [] }
      i += 1
   }
   if term.len == 0 {
      ;; fallthrough (or noreturn call end)
      def last = rows[endi - 1]
      def m = str(last[1])
      if m == "call" {
         if _noreturn_name(str(names.get("c" + to_str(int(last[0])), ""))) { term = ["halt"] }
      }
      if term.len == 0 && b + 1 < blocks.len { term = ["jmp", int(rows[int(blocks[b + 1][0])][0])] }
      if term.len == 0 { term = ["halt"] }
   }
   def final_term = _fix_ret(term)
   ;; parallel-copy the final register values
   mut pend = []
   def keys = _ir_vals.keys()
   mut k = 0
   while k < keys.len {
      def name = str(keys[k])
      def val = _ir_vals.get(name, nil)
      def entry_val = entry_vals.get(name, nil)
      mut skip = false
      if name == "rsp" { skip = true }
      elif _tag(val) == "u" { skip = true }
      elif entry_val == nil && _tag(val) == "v" && str(val[1]) == name { skip = true }
      elif entry_val != nil && _same(val, entry_val) { skip = true }
      elif name == "rbp" && _tag(val) == "sp" { skip = true }
      if !skip { pend = pend.append([name, val]) }
      k += 1
   }
   def stmts = _ir_stmts.append(["par", pend])
   def exit_sp = _tag(_ir_vals.get("rsp", nil)) == "sp" ? _ir_vals.get("rsp", nil) : nil
   def exit_bp = _tag(_ir_vals.get("rbp", nil)) == "sp" ? _ir_vals.get("rbp", nil) : nil
   [stmts, final_term, exit_sp, exit_bp, _ir_fdesc]
}

;; ---------------------------------------------------------------- parallel copy
fn _sequentialize(list pend) list {
   mut rest = pend
   mut out = []
   mut guard = 0
   while rest.len > 0 && guard < 4096 {
      guard += 1
      mut pick = -1
      mut i = 0
      while i < rest.len {
         def nm = str(rest[i][0])
         mut read_by_other = false
         mut j = 0
         while j < rest.len {
            if j != i && _count_var(rest[j][1], nm) > 0 { read_by_other = true break }
            j += 1
         }
         if !read_by_other { pick = i break }
         i += 1
      }
      if pick < 0 {
         ;; cycle: spill the first variable to a temp
         def nm = str(rest[0][0])
         def tn = _new_tmp()
         out = out.append(["set", tn, _v(nm)])
         mut nr = []
         mut j = 0
         while j < rest.len {
            nr = nr.append([rest[j][0], _subst_var(rest[j][1], nm, _v(tn))])
            j += 1
         }
         rest = nr
      } else {
         def pk = rest[pick]
         def pk_name = pk[0]
         def pk_val = pk[1]
         out = out.append(["set", pk_name, pk_val])
         mut nr = []
         mut j = 0
         while j < rest.len {
            def rj = rest[j]
            if j != pick { nr = nr.append(rj) }
            j += 1
         }
         rest = nr
      }
   }
   out
}

fn _is_temp(str n) bool {
   n.len > 1 && load8(n, 0) == 116 && str.ascii_is_digit(load8(n, 1))
}

;; collect stack-slot accesses/escapes from lifted blocks
fn _scan_slots(list lifted) dict {
   mut acc = dict()
   mut esc = dict()
   mut bi = 0
   while bi < lifted.len {
      def stmts = lifted[bi][0]
      mut si = 0
      while si < stmts.len {
         def st = stmts[si]
         mut xs = []
         if str(st[0]) == "par" { xs = _par_exprs(st[1]) }
         elif str(st[0]) == "store" && _tag(st[2]) == "sp" {
            def skey = to_str(int(st[2][1]))
            def scur = acc.get(skey, [])
            acc = acc.set(skey, _list_has_int(scur, int(st[1])) ? scur : scur.append(int(st[1]) + 0))
            xs = [st[3]]
         } else { xs = _stmt_exprs(st) }
         mut xi = 0
         while xi < xs.len {
            def r = _scan_expr(xs[xi], acc, esc, false)
            acc = r[0]
            esc = r[1]
            xi += 1
         }
         si += 1
      }
      def te = _term_exprs(lifted[bi][1])
      mut ti = 0
      while ti < te.len {
         def r = _scan_expr(te[ti], acc, esc, false)
         acc = r[0]
         esc = r[1]
         ti += 1
      }
      bi += 1
   }
   {"acc": acc, "esc": esc}
}

fn _par_exprs(list pend) list {
   mut out = []
   mut i = 0
   while i < pend.len {
      def nm = str(pend[i][0])
      def pv = pend[i][1]
      if nm != "rbp" || _tag(pv) != "sp" { out = out.append(pv) }
      i += 1
   }
   out
}

;; acc: key=to_str(off) -> list of sizes; esc: key -> true
fn _scan_expr(any e, dict acc0, dict esc0, bool as_addr) list {
   mut acc = acc0
   mut esc = esc0
   if !is_list(e) { return [acc, esc] }
   def t = _tag(e)
   if t == "sp" {
      if as_addr { return [acc, esc] }
      esc = esc.set(to_str(int(e[1])), true)
      return [acc, esc]
   }
   if t == "ld" && _tag(e[2]) == "sp" {
      def key = to_str(int(e[2][1]))
      def cur = acc.get(key, [])
      acc = acc.set(key, _list_has_int(cur, int(e[1])) ? cur : cur.append(int(e[1]) + 0))
      return [acc, esc]
   }
   mut i = 1
   while i < e.len {
      if is_list(e[i]) {
         def r = _scan_expr(e[i], acc, esc, false)
         acc = r[0]
         esc = r[1]
      }
      i += 1
   }
   [acc, esc]
}

fn _list_has_int(list xs, int n) bool {
   mut i = 0
   while i < xs.len { if int(xs[i]) == n { return true } i += 1 }
   false
}

;; ---------------------------------------------------------------- slot promotion
fn _slot_size(dict acc, int k) int {
   def sizes = acc.get(to_str(k), [])
   if sizes.len == 0 { return 8 }
   def first = sizes[0]
   int(first)
}

fn _decide_promote(dict scan) dict {
   def acc = scan.get("acc", dict())
   def esc = scan.get("esc", dict())
   def keys = acc.keys()
   mut offs = []
   mut i = 0
   while i < keys.len { offs = offs.append(_parse_int(str(keys[i]))) i += 1 }
   ;; sort ascending (insertion sort; frames are small)
   mut a = 1
   while a < offs.len {
      def x = offs[a]
      mut j = a - 1
      mut going = true
      while going && j >= 0 {
         def vj = offs[j]
         if vj > x { offs = offs.set(j + 1, vj) j -= 1 } else { going = false }
      }
      offs = offs.set(j + 1, x)
      a += 1
   }
   mut bad = dict()
   ;; mixed sizes / overlaps
   i = 0
   while i < offs.len {
      def k = offs[i]
      def sizes = acc.get(to_str(k), [])
      if sizes.len != 1 || k >= 0 { bad = bad.set(to_str(k), true) }
      def sz = sizes.len > 0 ? int(sizes[0]) : 8
      mut j = 0
      while j < offs.len {
         def k2 = offs[j]
         if k2 != k {
            def sz2 = _slot_size(acc, k2)
            if k2 < k + sz && k2 + sz2 > k { bad = bad.set(to_str(k), true) bad = bad.set(to_str(k2), true) }
         }
         j += 1
      }
      i += 1
   }
   ;; address-taken runs
   def ekeys = esc.keys()
   i = 0
   while i < ekeys.len {
      def e = _parse_int(str(ekeys[i]))
      mut cur_end = e
      mut j = 0
      while j < offs.len {
         def k = offs[j]
         def sz = _slot_size(acc, k)
         if k + sz > e && k <= cur_end {
            bad = bad.set(to_str(k), true)
            if k + sz > cur_end { cur_end = k + sz }
         } elif k >= e && sz == 1 && k < e + 4096 {
            ;; a byte slot above an escaped address is an element of the buffer the
            ;; pointer reaches (the extent is unknown), so it must stay memory
            bad = bad.set(to_str(k), true)
         }
         j += 1
      }
      i += 1
   }
   mut out = dict()
   i = 0
   while i < offs.len {
      def k = offs[i]
      if !bad.get(to_str(k), false) {
         out = out.set(to_str(k), [_slot_size(acc, k)])
      }
      i += 1
   }
   out
}

;; ---------------------------------------------------------------- lift all blocks
fn _lift_all(list rows, list blocks, dict names, list succ, list preds) list {
   def n = blocks.len
   mut out = []
   mut i = 0
   while i < n { out = out.append(nil) i += 1 }
   mut order = [0]
   mut seen = dict()
   seen = seen.set("0", true)
   mut qi = 0
   while qi < order.len {
      def b = int(order[qi])
      qi += 1
      def info = _entry_info(out, preds[b], b)
      _ir_fail = ""
      def rec = _lift_block(rows, blocks, b, names, info)
      if _ir_fail.len > 0 { return [] }
      out = out.set(b, rec)
      def ss = succ[b]
      mut si = 0
      while si < ss.len {
         def s = int(ss[si])
         if !seen.get(to_str(s), false) { seen = seen.set(to_str(s), true) order = order.append(_bi(s)) }
         si += 1
      }
   }
   out
}

fn _entry_info(list done, list preds, int b) list {
   if b == 0 { return [["sp", 0], nil, []] }
   mut i = 0
   while i < preds.len {
      def p = int(preds[i])
      def rec = done[p]
      if rec != nil {
         def r2 = rec[2]
         def r3 = rec[3]
         def r4 = rec[4]
         return [r2, r3, r4]
      }
      i += 1
   }
   [nil, nil, []]
}

;; ---------------------------------------------------------------- dominators
fn _rpo_order(int n, list succ, int entry) list {
   mut post = []
   mut state = []
   mut i = 0
   while i < n { state = state.append(0) i += 1 }
   mut stack = [[_bi(entry), 0]]
   state = state.set(entry, 1)
   while stack.len > 0 {
      def top = stack[stack.len - 1]
      def b = int(top[0])
      def k = int(top[1])
      def ss = succ[b]
      if k < ss.len {
         stack = stack.set(stack.len - 1, [_bi(b), _bi(k + 1)])
         def s = int(ss[k])
         if state[s] == 0 { state = state.set(s, 1) stack = stack.append([_bi(s), 0]) }
      } else {
         post = post.append(_bi(b))
         mut ns = []
         mut j = 0
         while j < stack.len - 1 {
            def el = stack[j]
            ns = ns.append(el)
            j += 1
         }
         stack = ns
      }
   }
   post
}

fn _idoms(int n, list succ, list preds, int entry) list {
   def post = _rpo_order(n, succ, entry)
   mut pnum = []
   mut i = 0
   while i < n { pnum = pnum.append(-1) i += 1 }
   i = 0
   while i < post.len { pnum = pnum.set(int(post[i]), _bi(i)) i += 1 }
   mut idom = []
   i = 0
   while i < n { idom = idom.append(-1) i += 1 }
   idom = idom.set(entry, entry)
   mut changed = true
   mut rounds = 0
   while changed && rounds < 64 {
      changed = false
      rounds += 1
      mut k = post.len - 1
      while k >= 0 {
         def b = int(post[k])
         if b != entry {
            mut ni = -1
            def ps = preds[b]
            mut j = 0
            while j < ps.len {
               def p = int(ps[j])
               if pnum[p] >= 0 && idom[p] != -1 {
                  if ni == -1 { ni = p }
                  else {
                     mut x = p
                     mut y = ni
                     mut guard = 0
                     while x != y && guard < 100000 {
                        guard += 1
                        while pnum[x] < pnum[y] { x = int(idom[x]) }
                        while pnum[y] < pnum[x] { y = int(idom[y]) }
                     }
                     ni = x
                  }
               }
               j += 1
            }
            if ni != -1 && idom[b] != ni { idom = idom.set(b, _bi(ni)) changed = true }
         }
         k -= 1
      }
   }
   idom
}

fn _dominates(list idom, int a, int b) bool {
   mut x = b
   mut guard = 0
   while guard < 100000 {
      guard += 1
      if x == a { return true }
      if x < 0 { return false }
      def nx = int(idom[x])
      if nx == x { return false }
      x = nx
   }
   false
}

;; ---------------------------------------------------------------- emission state
fn _pad(int ind) str {
   mut s2 = ""
   mut i = 0
   while i < ind { s2 = s2 + "  " i += 1 }
   s2
}

fn _line(int ind, str text) int {
   _ir_out = _ir_out.append(_pad(ind) + text)
   0
}

;; ---------------------------------------------------------------- expression printing
fn _vname(str n) str {
   def mv = _ir_names.get(n, [])
   if mv.len > 0 {
      def m0 = mv[0]
      return m0
   }
   n
}

;; a left shift can leave bits above 32 set, so a 32-bit wrap around it is not droppable under a right shift
fn _has_shl(any e) bool {
   if _tag(e) != "op" { return false }
   def o = str(e[1])
   if o == "shl" { return true }
   if o == "add" || o == "sub" || o == "mul" || o == "and" || o == "or" || o == "xor" { return _has_shl(e[2]) || _has_shl(e[3]) }
   false
}

fn _hexs(int n) str {
   if n < 0 { return "-0x" + str.to_hex(0 - n, 0) }
   "0x" + str.to_hex(n, 0)
}

fn _cstr(int n, int w, bool hexy) str {
   mut v = n
   if w == 32 && v >= 2147483648 && v <= 4294967295 {
      if hexy { return _hexs(v) }
      v = v - 4294967296
   }
   if v >= -9 && v <= 9 { return to_str(v) }
   if v < 0 && !hexy { return to_str(v) }
   _hexs(v)
}

fn _binprec(str op) int {
   if op == "lor" { return 2 }
   if op == "land" { return 3 }
   if op == "or" { return 3 }
   if op == "xor" { return 4 }
   if op == "and" { return 5 }
   if op == "eq" || op == "ne" { return 6 }
   if op == "slt" || op == "sle" || op == "sgt" || op == "sge" || op == "ult" || op == "ule" || op == "ugt" || op == "uge" { return 7 }
   if op == "shl" || op == "shr" || op == "sar" { return 8 }
   if op == "add" || op == "sub" { return 9 }
   if op == "mul" || op == "sdiv" || op == "udiv" || op == "smod" || op == "umod" { return 10 }
   11
}

fn _binsym(str op) str {
   if op == "lor" { return "||" }
   if op == "land" { return "&&" }
   if op == "or" { return "|" }
   if op == "xor" { return "^" }
   if op == "and" { return "&" }
   if op == "eq" { return "==" }
   if op == "ne" { return "!=" }
   if op == "slt" || op == "ult" { return "<" }
   if op == "sle" || op == "ule" { return "<=" }
   if op == "sgt" || op == "ugt" { return ">" }
   if op == "sge" || op == "uge" { return ">=" }
   if op == "shl" { return "<<" }
   if op == "shr" || op == "sar" { return ">>" }
   if op == "add" { return "+" }
   if op == "sub" { return "-" }
   if op == "mul" { return "*" }
   if op == "sdiv" || op == "udiv" { return "/" }
   if op == "smod" || op == "umod" { return "%" }
   "?"
}

fn _width_of(any e) int {
   def t = _tag(e)
   if (t == "zx" || t == "sx") && int(e[1]) <= 32 { return 32 }
   if t == "ld" && int(e[1]) <= 4 { return 32 }
   if t == "op" {
      def op = str(e[1])
      if _binprec(op) == 7 || op == "eq" || op == "ne" { return 64 }
      if op == "shl" && _is_c(e[3]) && _cv(e[3]) >= 32 { return 64 }
      def a = _width_of(e[2])
      def b = _width_of(e[3])
      if a == 32 && (b == 32 || _is_c(e[3])) { return 32 }
      if b == 32 && _is_c(e[2]) { return 32 }
   }
   64
}

fn _par(str text, int prec, int need) str {
   prec < need ? "(" + text + ")" : text
}

fn _ex(any e, int w, int need) str {
   def t = _tag(e)
   if t == "c" { return _cstr(_cv(e), w, false) }
   if t == "v" { return _vname(str(e[1])) }
   if t == "u" { return "undef" }
   if t == "sp" { return "&local_" + str.to_hex(0 - int(e[1]), 0) }
   if t == "zx" && _is_c(e[2]) { return _cstr(_cv(e[2]) & _mask_for(int(e[1])), w, true) }
   if t == "zx" {
      def bits = int(e[1])
      if bits == 32 && w == 32 && !_has_shl(e[2]) { return _ex(e[2], 32, need) }
      if bits == 32 { return "u32(" + _ex(e[2], 32, 0) + ")" }
      return _par(_ex(e[2], 64, 5) + " & " + _hexs(_mask_for(bits)), 5, need)
   }
   if t == "sx" {
      def bits = int(e[1])
      if bits == 32 && w == 32 && !_has_shl(e[2]) { return _ex(e[2], 32, need) }
      return "i" + to_str(bits) + "(" + _ex(e[2], bits == 32 ? 32 : 64, 0) + ")"
   }
   if t == "ld" {
      def a = e[2]
      if _tag(a) == "seg" { return "load" + to_str(int(e[1]) * 8) + "_" + str(a[1]) + "(" + _ex(a[2], 64, 0) + ")" }
      return "load" + to_str(int(e[1]) * 8) + "(" + _ex(a, 64, 0) + ")"
   }
   if t == "sel" {
      return _par(_ex(e[1], 64, 2) + " ? " + _ex(e[2], w, 2) + " : " + _ex(e[3], w, 2), 1, need)
   }
   if t == "callx" { return _call_text(e) }
   if t == "un" {
      def op = str(e[1])
      if op == "lnot" { return "!" + _ex(e[2], 64, 11) }
      if op == "neg" { return "-" + _ex(e[2], w, 11) }
      if op == "not" { return "~" + _ex(e[2], w, 11) }
   }
   if t == "op" && _is_c(e[2]) && _is_c(e[3]) {
      ;; constants that met after substitution
      def ca = _cv(e[2])
      def cb = _cv(e[3])
      def fo = str(e[1])
      if fo == "and" { return _cstr(ca & cb, w, true) }
      if fo == "or" { return _cstr(ca | cb, w, true) }
      if fo == "xor" { return _cstr(ca ^ cb, w, true) }
      if fo == "add" { return _cstr(ca + cb, w, false) }
      if fo == "sub" { return _cstr(ca - cb, w, false) }
      if fo == "mul" && ca < 1000000000 && cb < 1000000000 && ca > -1000000000 && cb > -1000000000 { return _cstr(ca * cb, w, false) }
      if fo == "shl" && cb >= 0 && cb < 30 && ca < 1000000000 && ca > -1000000000 { return _cstr(ca << cb, w, false) }
   }
   if t == "op" {
      def op = str(e[1])
      def pr = _binprec(op)
      mut cw = w
      if pr == 7 || op == "eq" || op == "ne" { cw = _width_of(e[2]) == 32 && _width_of(e[3]) == 32 ? 32 : (_width_of(e[2]) == 32 && _is_c(e[3]) ? 32 : (_width_of(e[3]) == 32 && _is_c(e[2]) ? 32 : 64)) }
      if op == "add" && _is_c(e[3]) && _cv(e[3]) < 0 {
         return _par(_ex(e[2], cw, 9) + " - " + _cstr(0 - _cv(e[3]), cw, false), 9, need)
      }
      if op == "shr" {
         def a = e[2]
         def sh = _ex(e[3], 64, 9)
         if _tag(a) == "zx" && int(a[1]) == 32 { return _par("u32(" + _ex(a[2], 32, 0) + ") >> " + sh, 8, need) }
         if w == 64 && _tag(a) != "zx" && _known_max(a) < 0 && _is_c(e[3]) && _cv(e[3]) > 0 && _cv(e[3]) < 64 {
            ;; a logical shift of a possibly negative 64-bit value: shift, then clear the sign-filled bits
            return _par("(" + _ex(a, 64, 8) + " >> " + sh + ") & " + _hexs((1 << (64 - _cv(e[3]))) - 1), 5, need)
         }
         return _par(_ex(a, (w == 32 && _tag(a) == "sel" && _known_max(a) >= 0) ? 64 : w, 8) + " >> " + sh, 8, need)
      }
      def hexy = op == "and" || op == "or" || op == "xor"
      if op == "mul" && _tag(e[2]) == "sx" && int(e[2][1]) == 32 {
         def idx = _ex(e[2][2], 32, 10)
         return _par(idx + " * " + _ex(e[3], cw, 11), 10, need)
      }
      mut lt = _ex(e[2], cw, pr)
      mut rt = ""
      if _is_c(e[3]) { rt = _cstr(_cv(e[3]), cw, hexy) } else { rt = _ex(e[3], cw, pr + 1) }
      if (op == "eq" || op == "ne") && cw == 64 {
         ;; a zero-extended 32-bit side compared with a bare variable: that variable is a wrapped 32-bit value
         if _width_of(e[2]) == 32 && _tag(e[3]) == "v" { rt = "u32(" + rt + ")" }
         elif _width_of(e[3]) == 32 && _tag(e[2]) == "v" { lt = "u32(" + lt + ")" }
      }
      if op == "ult" || op == "ule" || op == "ugt" || op == "uge" {
         ;; full-width unsigned compares have no operator: spell them as calls unless a side is a narrow zero-extension
         def narrow = (_tag(e[2]) == "zx" && int(e[2][1]) < 64) || (_tag(e[3]) == "zx" && int(e[3][1]) < 64) || (_known_max(e[2]) >= 0 && _known_max(e[3]) >= 0)
         if !narrow { return op + "(" + _ex(e[2], 64, 0) + ", " + _ex(e[3], 64, 0) + ")" }
         def ua = _ucmp_operand(e[2], 7)
         def ub = _ucmp_operand(e[3], 8)
         return _par(ua + " " + _binsym(op) + " " + ub, 7, need)
      }
      return _par(lt + " " + _binsym(op) + " " + rt, pr, need)
   }
   "?" + to_str(t)
}

fn _ucmp_operand(any x, int pr) str {
   if _tag(x) == "zx" && int(x[1]) < 64 {
      return "u" + to_str(int(x[1])) + "(" + _ex(x[2], int(x[1]), 0) + ")"
   }
   if _is_c(x) { return _cstr(_cv(x), 64, false) }
   _ex(x, 64, pr)
}

fn _call_text(any e) str {
   mut args = ""
   mut i = 3
   while i < e.len {
      if i > 3 { args = args + ", " }
      def ai = e[i]
      def w = _width_of(ai) == 32 ? 32 : 64
      args = args + _ex(ai, w, 0)
      i += 1
   }
   def nm = str(e[1])
   if nm.len == 0 { return "call(" + _ex(e[2], 64, 0) + (e.len > 3 ? ", " : "") + args + ")" }
   nm + "(" + args + ")"
}

fn _cond_text(any c0) str {
   def c = _magic_cmp(c0)
   if _tag(c) == "un" && str(c[1]) == "lnot" { return "!" + _ex(c[2], 64, 11) }
   _ex(c, 64, 0)
}

fn _ret_norm(any e) any {
   ;; a 32-bit return is read as a signed int: drop the zero-extension and print -1
   def t = _tag(e)
   if t == "c" && _cv(e) == 4294967295 { return _c(-1) }
   if t == "zx" && int(e[1]) == 32 { return _ret_norm(e[2]) }
   if t == "sel" { return ["sel", e[1], _ret_norm(e[2]), _ret_norm(e[3])] }
   e
}

fn _ret_text(any e0) str {
   if !_ir_retval { return "return" }
   def e = _ret_norm(e0)
   ;; a small negative status code returned from a 32-bit function reads better as -2 than 0xfffffffe
   if _is_c(e) && _cv(e) >= 4294967280 && _cv(e) <= 4294967295 { return "return " + to_str(_cv(e) - 4294967296) }
   def w = _width_of(e) == 32 || _tag(e0) == "zx" && int(e0[1]) == 32 ? 32 : 64
   "return " + _ex(e, w, 0)
}

;; ---------------------------------------------------------------- statement printing
fn _stmt_text(list st) str {
   def k = str(st[0])
   if k == "set" {
      def nm = str(st[1])
      def e = st[2]
      def w = (_tag(e) == "zx" && int(e[1]) == 32) || _width_of(e) == 32 ? 32 : 64
      return _vname(nm) + " = " + _ex(e, w, 0)
   }
   if k == "store" {
      def a = st[2]
      def sz = int(st[1]) * 8
      def ap = _tag(a) == "seg" ? _ex(a[2], 64, 0) : _ex(a, 64, 0)
      def nm = "store" + to_str(sz) + (_tag(a) == "seg" ? "_" + str(a[1]) : "")
      return nm + "(" + ap + ", " + _ex(st[3], sz <= 32 ? 32 : 64, 0) + ")"
   }
   if k == "call" {
      def txt = _call_text(_callx(st))
      if str(st[4]).len > 0 { return _vname(str(st[4])) + " = " + txt }
      return txt
   }
   ""
}

;; ---------------------------------------------------------------- block cleanup
fn _count_in_block(list stmts, list term, str name, int from) int {
   mut n = 0
   mut i = from
   while i < stmts.len {
      def xs = _stmt_exprs(stmts[i])
      mut j = 0
      while j < xs.len { n += _count_var(xs[j], name) j += 1 }
      i += 1
   }
   def te = _term_exprs(term)
   mut j = 0
   while j < te.len { n += _count_var(te[j], name) j += 1 }
   n
}

fn _subst_stmt(list st, str name, any rep) list {
   def k = str(st[0])
   if k == "set" { return ["set", st[1], _subst_var(st[2], name, rep)] }
   if k == "store" { return ["store", st[1], _subst_var(st[2], name, rep), _subst_var(st[3], name, rep)] }
   if k == "call" {
      mut args = []
      mut i = 0
      while i < st[3].len { args = args.append(_subst_var(st[3][i], name, rep)) i += 1 }
      return ["call", st[1], _subst_var(st[2], name, rep), args, st[4]]
   }
   st
}

fn _subst_term(list t, str name, any rep) list {
   if t.len == 0 { return t }
   def k = str(t[0])
   if k == "br" { return ["br", _subst_var(t[1], name, rep), t[2], t[3]] }
   if k == "ret" && t.len > 1 && is_list(t[1]) { return ["ret", _subst_var(t[1], name, rep)] }
   t
}

;; Inline single-use temps into the one place that reads them.
fn _drop_index(list xs, int skip) list {
   mut ns = []
   mut q = 0
   while q < xs.len {
      def el = xs[q]
      if q != skip { ns = ns.append(el) }
      q += 1
   }
   ns
}

fn _reads_any_var_set(any rep, list stmts, int from, int upto) bool {
   mut j = from
   while j < upto {
      def sj = stmts[j]
      if str(sj[0]) == "set" && !_is_temp(str(sj[1])) {
         if _count_var(rep, str(sj[1])) > 0 { return true }
      }
      j += 1
   }
   false
}

;; Inline single-use temps into the one place that reads them, when no store,
;; call or assignment between the definition and the use can change the result.
fn _inline_temps(list stmts0, list term0) list {
   mut stmts = stmts0
   mut term = term0
   mut i = 0
   while i < stmts.len {
      def st = stmts[i]
      def k = str(st[0])
      mut tn = ""
      mut rep = nil
      if k == "set" && _is_temp(str(st[1])) { tn = str(st[1]) rep = st[2] }
      elif k == "call" && str(st[4]).len > 0 { tn = str(st[4]) rep = _callx(st) }
      if tn.len > 0 {
         def uses = _count_in_block(stmts, term, tn, i + 1)
         if uses == 1 {
            mut j = i + 1
            mut found = -1
            while j < stmts.len && found < 0 {
               def xs = _stmt_exprs(stmts[j])
               mut xi = 0
               while xi < xs.len { if _count_var(xs[xi], tn) > 0 { found = j } xi += 1 }
               if found < 0 { j += 1 }
            }
            def upto = found >= 0 ? found : stmts.len
            mut ok = !_reads_any_var_set(rep, stmts, i + 1, upto)
            if ok && _has_mem(rep) {
               mut q = i + 1
               while q < upto {
                  def kq = str(stmts[q][0])
                  if kq == "store" || kq == "call" { ok = false }
                  q += 1
               }
            }
            if ok && found < 0 && _tag(term) != "" {
               ;; the use is the terminator, evaluated after every statement
               if _term_is_after_sets(stmts, i + 1) && _reads_any_var_set(rep, stmts, i + 1, stmts.len) { ok = false }
            }
            if ok {
               if found >= 0 { stmts = stmts.set(found, _subst_stmt(stmts[found], tn, rep)) }
               else { term = _subst_term(term, tn, rep) }
               stmts = _drop_index(stmts, i)
               i -= 1
            }
         } elif uses == 0 {
            if k == "set" {
               stmts = _drop_index(stmts, i)
               i -= 1
            } else {
               stmts = stmts.set(i, ["call", st[1], st[2], st[3], ""])
            }
         }
      }
      i += 1
   }
   [stmts, term]
}

fn _term_is_after_sets(list stmts, int from) bool { true }

fn _callx(list st) list {
   mut out = ["callx", st[1], st[2]]
   def args = st[3]
   mut i = 0
   while i < args.len {
      def ai = args[i]
      out = out.append(ai)
      i += 1
   }
   out
}

;; The terminator reads entry values, but the block's assignments run first.
;; Spill the condition to a temp when an assignment would clobber an input.
fn _replace_sub(any e, any pat, any rep) any {
   if _same(e, pat) { return rep }
   if !is_list(e) { return e }
   mut out = [e[0]]
   mut i = 1
   while i < e.len {
      def ei = e[i]
      out = out.append(is_list(ei) ? _replace_sub(ei, pat, rep) : ei)
      i += 1
   }
   out
}

fn _post_to_v(any e) any {
   if !is_list(e) { return e }
   if _tag(e) == "post" { return _v(str(e[1])) }
   mut out = [e[0]]
   mut i = 1
   while i < e.len {
      def ei = e[i]
      out = out.append(is_list(ei) ? _post_to_v(ei) : ei)
      i += 1
   }
   out
}

fn _is_bare(any e) bool {
   def t = _tag(e)
   t == "v" || t == "c" || t == "sp"
}

fn _spill_term(list stmts0, list term0, int seed) list {
   if str(term0.get(0, "")) != "br" { return [stmts0, term0, seed] }
   def cond0 = term0[1]
   mut cond = cond0
   ;; express the condition on the freshly assigned variables where possible
   mut pi = 0
   while pi < stmts0.len {
      def ps = stmts0[pi]
      if str(ps[0]) == "set" && !_is_temp(str(ps[1])) && !_is_bare(ps[2]) {
         cond = _replace_sub(cond, ps[2], ["post", str(ps[1])])
      }
      pi += 1
   }
   mut first_set = -1
   mut conflict = false
   mut i = 0
   while i < stmts0.len {
      def si = stmts0[i]
      if str(si[0]) == "set" && !_is_temp(str(si[1])) {
         if first_set < 0 { first_set = i }
         if _count_var(cond, str(si[1])) > 0 { conflict = true }
      }
      i += 1
   }
   if !conflict {
      def t2 = ["br", _post_to_v(cond), term0[2], term0[3]]
      return [stmts0, t2, seed]
   }
   cond = cond0
   def tn = "t" + to_str(seed)
   mut ns = []
   i = 0
   while i < stmts0.len {
      def si = stmts0[i]
      if i == first_set { ns = ns.append(["set", tn, cond]) }
      ns = ns.append(si)
      i += 1
   }
   def tt = ["br", _v(tn), term0[2], term0[3]]
   [ns, tt, seed + 1]
}

;; ---------------------------------------------------------------- structuring
fn _is_ret_block(int b) bool {
   def rec = _ir_blocks[b]
   if rec == nil { return false }
   str(rec[1][0]) == "ret" && rec[0].len <= 2
}

fn _block_text(int b, int ind) int {
   def rec = _ir_blocks[b]
   def stmts = rec[0]
   mut i = 0
   while i < stmts.len {
      def tx = _stmt_text(stmts[i])
      if tx.len > 0 { _line(ind, tx) }
      _facts_kill(stmts[i])
      i += 1
   }
   0
}

fn _mentions(any e, str vname) bool {
   if !is_list(e) { return false }
   if _tag(e) == "v" { return str(e[1]) == vname }
   if _tag(e) == "ld" { return vname == "*mem" }
   mut i = 1
   while i < e.len {
      if is_list(e[i]) && _mentions(e[i], vname) { return true }
      i += 1
   }
   false
}

fn _facts_kill(list st) int {
   if _ir_facts.len == 0 { return 0 }
   def k = str(st[0])
   mut vname = "*mem"
   if k == "set" { vname = str(st[1]) }
   elif k == "call" { vname = "*mem" }
   elif k != "store" { return 0 }
   mut keep = []
   mut i = 0
   while i < _ir_facts.len {
      def f = _ir_facts[i]
      def dead = _mentions(f[0], vname) || (vname == "*mem" && _mentions(f[0], "*mem"))
      def dead2 = k == "call" && _mentions(f[0], "*mem")
      if !(dead || dead2) { keep = append(keep, f) }
      i += 1
   }
   _ir_facts = keep
   0
}

fn _fact_value(any cond) int {
   ;; 1 = known true, 0 = known false, -1 = unknown
   mut i = _ir_facts.len - 1
   while i >= 0 {
      def f = _ir_facts[i]
      if _same(f[0], cond) { return f[1] ? 1 : 0 }
      def nc = _not_cond(cond)
      if _same(f[0], nc) { return f[1] ? 0 : 1 }
      i -= 1
   }
   -1
}

fn _push_fact(any cond, bool truth) int {
   _ir_facts = append(_ir_facts, [cond, truth])
   0
}

fn _pop_fact() int {
   _ir_facts = _pop_list(_ir_facts)
   0
}

fn _target_idx(any addr) int {
   def v = _ir_aidx.get(to_str(int(addr)), [])
   if v.len == 0 { return -1 }
   int(v[0])
}

fn _lstack_has(int b) bool {
   mut i = 0
   while i < _ir_lstack.len {
      if int(_ir_lstack[i][0]) == b { return true }
      i += 1
   }
   false
}

fn _emit_goto(int b, int ind) int {
   _ir_goto = _ir_goto.set(to_str(b), true)
   _line(ind, "goto loc_" + str.to_hex(int(_ir_addrs[b]), 0))
   0
}

;; Returns true when control reaches `stop` normally.
;; Blocks reachable from `n` when they form a small acyclic region whose every
;; leaf returns; [] otherwise.
fn _tail_blocks(int n) list {
   mut seen = []
   mut work = [_bi(n)]
   mut wi = 0
   while wi < work.len {
      def b = int(work[wi])
      wi += 1
      if _list_has_int(seen, b) { continue }
      if _ir_lheader.get(to_str(b), false) { return [] }
      seen = append(seen, _bi(b))
      if seen.len > (_ir_blocks.len <= 40 ? 14 : 8) { return [] }
      def rec = _ir_blocks[b]
      if rec == nil { return [] }
      def k = str(rec[1][0])
      if k == "jmp" || k == "br" {
         def ss = _ir_succ[b]
         mut j = 0
         while j < ss.len { work = append(work, _bi(int(ss[j]))) j += 1 }
      } elif k != "ret" && k != "halt" { return [] }
   }
   seen
}

fn _list_has_int(list xs, int v) bool {
   mut i = 0
   while i < xs.len {
      if int(xs[i]) == v { return true }
      i += 1
   }
   false
}

;; Blocks from n up to (not including) j when they form a small acyclic region; [] otherwise.
fn _region_until(int n, int j) list {
   mut seen = []
   mut work = [_bi(n)]
   mut wi = 0
   while wi < work.len {
      def b = int(work[wi])
      wi += 1
      if b == j || _list_has_int(seen, b) { continue }
      if _lstack_has(b) { continue }
      if _ir_lheader.get(to_str(b), false) { return [] }
      seen = append(seen, _bi(b))
      if seen.len > 8 { return [] }
      def rec = _ir_blocks[b]
      if rec == nil { return [] }
      def ss = _ir_succ[b]
      mut q = 0
      while q < ss.len { work = append(work, _bi(int(ss[q]))) q += 1 }
   }
   seen
}

fn _emit_seq(int n0, int stop, int ind, bool first_is_header) bool {
   mut n = n0
   mut first = first_is_header
   mut guard = 0
   while guard < 100000 {
      guard += 1
      if n == stop && !first { return true }
      if n < 0 { return false }
      if !first {
         if _ir_lstack.len > 0 {
            def top = _ir_lstack[_ir_lstack.len - 1]
            if n == int(top[0]) { _line(ind, "continue") return false }
            if n == int(top[1]) { _line(ind, "break") return false }
            if _lstack_has(n) {
               ;; a jump to an outer loop's head or exit is a labelled continue / break
               mut si = _ir_lstack.len - 2
               while si >= 0 {
                  def ent = _ir_lstack[si]
                  if n == int(ent[0]) {
                     _ir_lcont = _ir_lcont.set(to_str(int(ent[0])), true)
                     _line(ind, "continue loop_" + str.to_hex(int(_ir_addrs[int(ent[0])]), 0))
                     return false
                  }
                  if n == int(ent[1]) {
                     _ir_lcont = _ir_lcont.set(to_str(int(ent[0])), true)
                     _line(ind, "break loop_" + str.to_hex(int(_ir_addrs[int(ent[0])]), 0))
                     return false
                  }
                  si -= 1
               }
               _emit_goto(n, ind)
               return false
            }
         }
         if _ir_visited.get(to_str(n), false) {
            if _is_ret_block(n) {
               _block_text(n, ind)
               _line(ind, _ret_text(_ir_blocks[n][1][1]))
               return false
            }
            if _ir_lstack.len > 0 {
               ;; a short latch (a few statements, then back to the loop header) is repeated instead of jumped to
               def ltop2 = _ir_lstack[_ir_lstack.len - 1]
               def nrec = _ir_blocks[n]
               if nrec != nil && str(nrec[1][0]) == "jmp" && _target_idx(nrec[1][1]) == int(ltop2[0]) && nrec[0].len <= 8 {
                  _block_text(n, ind)
                  _line(ind, "continue")
                  return false
               }
            }
            def tail = _tail_blocks(n)
            if tail.len > 0 {
               ;; a small acyclic tail that ends in returns is cheaper to repeat than to goto
               def saved = _ir_visited
               mut ti = 0
               while ti < tail.len { _ir_visited = _ir_visited.set(to_str(int(tail[ti])), false) ti += 1 }
               _ir_dup += 1
               _emit_seq(n, -3, ind, true)
               _ir_dup -= 1
               _ir_visited = saved
               return false
            }
            def jn = int(_ir_ipdom[n])
            if jn >= 0 && _ir_dup < 2 && !_ir_lheader.get(to_str(n), false) {
               ;; a small region that rejoins at its post-dominator is repeated, then control goes on from there
               def reg = _region_until(n, jn)
               if reg.len > 0 && !_list_has_int(reg, jn) {
                  def saved2 = _ir_visited
                  mut ri = 0
                  while ri < reg.len { _ir_visited = _ir_visited.set(to_str(int(reg[ri])), false) ri += 1 }
                  _ir_dup += 1
                  def rx = _emit_seq(n, jn, ind, true)
                  _ir_dup -= 1
                  _ir_visited = saved2
                  if !rx { return false }
                  n = jn
                  continue
               }
            }
            if _ir_lheader.get(to_str(n), false) && _ir_dup < 2 {
               ;; second entry into a small loop (peeled iteration): repeat the loop instead of jumping into it
               def lbody = _natural_loop(n)
               def lkeys = lbody.keys()
               if lkeys.len <= 6 {
                  mut ki = 0
                  while ki < lkeys.len { _ir_visited = _ir_visited.set(str(lkeys[ki]), false) ki += 1 }
                  _ir_dup += 1
                  def dex = _emit_loop(n, ind)
                  _ir_dup -= 1
                  ki = 0
                  while ki < lkeys.len { _ir_visited = _ir_visited.set(str(lkeys[ki]), true) ki += 1 }
                  if dex < 0 { return false }
                  n = dex
                  continue
               }
            }
            _emit_goto(n, ind)
            return false
         }
         if _ir_lheader.get(to_str(n), false) {
            def ex = _emit_loop(n, ind)
            if ex < 0 { return false }
            n = ex
            continue
         }
      }
      first = false
      _ir_visited = _ir_visited.set(to_str(n), true)
      if _ir_dup == 0 { _line(ind, "@@L" + to_str(n)) }
      else { _line(ind, "@@D" + to_str(n)) }
      _block_text(n, ind)
      def rec = _ir_blocks[n]
      def term = rec[1]
      def k = str(term[0])
      if k == "ret" { _line(ind, _ret_text(term[1])) return false }
      if k == "halt" { return false }
      if k == "jmp" {
         n = _target_idx(term[1])
         if n < 0 { _line(ind, "goto unknown") return false }
         continue
      }
      if k == "br" {
         def tb = _target_idx(term[2])
         def fb = _target_idx(term[3])
         if tb == fb { n = tb continue }
         def cond = term[1]
         if _ir_lstack.len > 0 {
            def ltop = _ir_lstack[_ir_lstack.len - 1]
            def lh = int(ltop[0])
            def lx = int(ltop[1])
            if tb == lh && fb == lx {
               _line(ind, "if " + _cond_text(_not_cond(cond)) + " {")
               _line(ind + 1, "break")
               _line(ind, "}")
               if stop == lh { return true }
               _line(ind, "continue")
               return false
            }
            if fb == lh && tb == lx {
               _line(ind, "if " + _cond_text(cond) + " {")
               _line(ind + 1, "break")
               _line(ind, "}")
               if stop == lh { return true }
               _line(ind, "continue")
               return false
            }
         }
         def known = _fact_value(cond)
         if known == 1 { n = tb continue }
         if known == 0 { n = fb continue }
         mut join = int(_ir_ipdom[n])
         ;; arms that partly return merge before their post-dominator: join where their remaining paths meet
         def dj = _dom_join(n, tb, fb)
         if dj >= 0 && dj != join { join = dj }
         if stop >= 0 && stop != join && stop != n {
            ;; the enclosing sequence ends at `stop`: arms that reach it end there, not at a later post-dominator
            def rs1 = _fwd_reach(tb, n)
            def rs2 = _fwd_reach(fb, n)
            if (rs1.get(to_str(stop), false) || rs2.get(to_str(stop), false)) && (join < 0 || _fwd_reach(stop, -1).get(to_str(join), false)) { join = stop }
         }
         def armstop = join >= 0 ? join : stop
         mut fall_a = true
         mut fall_b = true
         if tb == armstop && fb != armstop {
            _line(ind, "if " + _cond_text(_not_cond(cond)) + " {")
            _push_fact(cond, false)
            fall_b = _emit_seq(fb, armstop, ind + 1, false)
            _pop_fact()
            _line(ind, "}")
         } elif fb == armstop && tb != armstop {
            _line(ind, "if " + _cond_text(cond) + " {")
            _push_fact(cond, true)
            fall_a = _emit_seq(tb, armstop, ind + 1, false)
            _pop_fact()
            _line(ind, "}")
         } else {
            _line(ind, "if " + _cond_text(cond) + " {")
            _push_fact(cond, true)
            fall_a = _emit_seq(tb, armstop, ind + 1, false)
            _pop_fact()
            if fall_a {
               _line(ind, "} else {")
               _push_fact(cond, false)
               fall_b = _emit_seq(fb, armstop, ind + 1, false)
               _pop_fact()
               _line(ind, "}")
            } else {
               _line(ind, "}")
               _push_fact(cond, false)
               fall_b = _emit_seq(fb, armstop, ind, false)
               _pop_fact()
            }
         }
         if !(fall_a || fall_b) { return false }
         if join < 0 { return stop != -2 }
         n = join
         continue
      }
      return false
   }
   false
}

;; Blocks reachable from `start` without crossing loop back edges or `block`.
fn _fwd_reach(int start, int block) dict {
   mut seen = dict()
   mut work = [_bi(start)]
   mut wi = 0
   while wi < work.len && wi < 400 {
      def x = int(work[wi])
      wi += 1
      if x == block || seen.get(to_str(x), false) { continue }
      seen = seen.set(to_str(x), true)
      def ss = _ir_succ[x]
      mut j = 0
      while j < ss.len {
         def y = int(ss[j])
         if !_dominates(_ir_idom, y, x) { work = work.append(_bi(y)) }
         j += 1
      }
   }
   seen
}

;; The merge block of a two-way branch whose arms may return early: dominated by `n`, entered from both arms.
fn _dom_join(int n, int tb, int fb) int {
   def ra = _fwd_reach(tb, n)
   def rb = _fwd_reach(fb, n)
   mut best = -1
   mut best_size = 1000000
   def keys = ra.keys()
   mut i = 0
   while i < keys.len {
      def c = int(str.parse_int(str(keys[i]), 10))
      if rb.get(str(keys[i]), false) && int(_ir_idom[c]) == n && !_ir_lheader.get(str(keys[i]), false) && !_ir_visited.get(str(keys[i]), false) {
         def sz = _fwd_reach(c, -1).keys().len
         if sz < best_size { best = c best_size = sz }
      }
      i += 1
   }
   best
}

fn _natural_loop(int h) dict {
   mut body = dict()
   body = body.set(to_str(h), true)
   def latches = _ir_latches.get(to_str(h), [])
   mut work = []
   mut i = 0
   while i < latches.len { work = work.append(_bi(int(latches[i]))) i += 1 }
   mut wi = 0
   while wi < work.len {
      def x = int(work[wi])
      wi += 1
      if !body.get(to_str(x), false) {
         body = body.set(to_str(x), true)
         def ps = _ir_preds_of(x)
         mut j = 0
         while j < ps.len { work = work.append(_bi(int(ps[j]))) j += 1 }
      }
   }
   body
}

fn _ir_preds_of(int b) list { _ir_preds[b] }

fn _in_body(dict body, int b) bool { body.get(to_str(b), false) }

fn _emit_loop(int h, int ind) int {
   _ir_facts = []
   def r = _emit_loop_inner(h, ind)
   _ir_facts = []
   r
}

fn _emit_loop_inner(int h, int ind) int {
   def body = _natural_loop(h)
   def hrec = _ir_blocks[h]
   def hterm = hrec[1]
   _ir_visited = _ir_visited.set(to_str(h), true)
   if str(hterm[0]) == "br" && hrec[0].len == 0 {
      def tb = _target_idx(hterm[2])
      def fb = _target_idx(hterm[3])
      def tin = _in_body(body, tb)
      def fin = _in_body(body, fb)
      if tin != fin {
         def stay = tin ? tb : fb
         def leave = tin ? fb : tb
         def cond = tin ? hterm[1] : _not_cond(hterm[1])
         _line(ind, "@@L" + to_str(h))
         _line(ind, "@@C" + to_str(h))
         _line(ind, "while " + _cond_text(cond) + " {")
         _ir_lstack = _ir_lstack.append([h + 0, leave])
         _emit_seq(stay, h, ind + 1, false)
         _ir_lstack = _pop_list(_ir_lstack)
         _line(ind, "}")
         return leave
      }
   }
   ;; general form: collect exits in block order
   mut ex = -1
   mut b = 0
   while b < _ir_blocks.len && ex < 0 {
      if _in_body(body, b) {
         def ss = _ir_succ[b]
         mut j = 0
         while j < ss.len {
            if !_in_body(body, int(ss[j])) && ex < 0 { ex = int(ss[j]) }
            j += 1
         }
      }
      b += 1
   }
   _line(ind, "@@C" + to_str(h))
   _line(ind, "while true {")
   _ir_lstack = _ir_lstack.append([h + 0, ex])
   _emit_seq(h, h, ind + 1, true)
   _ir_lstack = _pop_list(_ir_lstack)
   _line(ind, "}")
   ex
}

fn _pop_list(list xs) list {
   mut out = []
   mut i = 0
   while i < xs.len - 1 {
      def xi = xs[i]
      out = out.append(xi)
      i += 1
   }
   out
}

;; ---------------------------------------------------------------- public driver
fn _reverse_graph(int n, list succ, list preds) list {
   ;; virtual exit node n; reverse edges
   mut rsucc = []
   mut rpreds = []
   mut i = 0
   while i <= n { rsucc = rsucc.append([]) rpreds = rpreds.append([]) i += 1 }
   i = 0
   while i < n {
      def ps = preds[i]
      mut j = 0
      while j < ps.len {
         def pj = int(ps[j])
         rsucc = _row_add(rsucc, i, pj)
         rpreds = _row_add(rpreds, pj, i)
         j += 1
      }
      if succ[i].len == 0 {
         rsucc = _row_add(rsucc, n, i)
         rpreds = _row_add(rpreds, i, n)
      }
      i += 1
   }
   [rsucc, rpreds]
}

fn _arg_index(str reg) int { _list_index(_arg_regs(), reg) }

fn _count_defs(list recs, int n, str name) int {
   mut c = 0
   mut i = 0
   while i < n {
      if recs[i] != nil {
         def stmts = recs[i][0]
         mut si = 0
         while si < stmts.len {
            def st = stmts[si]
            if str(st[0]) == "set" && str(st[1]) == name { c += 1 }
            si += 1
         }
      }
      i += 1
   }
   c
}

fn _simple_param_expr(any e, list recs, int n) bool {
   if !is_list(e) { return false }
   def t = _tag(e)
   if t == "c" { return true }
   if t == "v" {
      def nm = str(e[1])
      return !_is_temp(nm) && _count_defs(recs, n, nm) == 0
   }
   if t == "zx" || t == "sx" { return _simple_param_expr(e[2], recs, n) }
   false
}

fn _replace_uses_everywhere(list recs, int n, str name, any val) list {
   mut out = recs
   mut i = 0
   while i < n {
      if out[i] != nil {
         def stmts = out[i][0]
         mut ns = []
         mut si = 0
         while si < stmts.len {
            def st = stmts[si]
            ns = ns.append(_subst_stmt(st, name, val))
            si += 1
         }
         def term = out[i][1]
         def nt = _subst_term(term, name, val)
         out = out.set(i, [ns, nt])
      }
      i += 1
   }
   out
}

;; X = <param or constant>, assigned once in the entry block: forward it.
fn _entry_copyprop(list recs0, int n) list {
   mut recs = recs0
   if recs[0] == nil { return recs }
   mut round = 0
   while round < 8 {
      round += 1
      mut changed = false
      def stmts = recs[0][0]
      mut si = 0
      while si < stmts.len {
         def st = stmts[si]
         if str(st[0]) == "set" && !_is_temp(str(st[1])) {
            def nm = str(st[1])
            def val = st[2]
            if _count_defs(recs, n, nm) == 1 && _simple_param_expr(val, recs, n) {
               def stripped = _drop_set(recs, nm)
               ;; the entry block reads the pre-assignment value (its copies are parallel); only later blocks see the new one
               def entry_blk = stripped[0]
               recs = _replace_uses_everywhere(stripped, n, nm, val).set(0, entry_blk)
               changed = true
               break
            }
         }
         si += 1
      }
      if !changed { break }
   }
   recs
}

fn _drop_set(list recs, str name) list {
   def stmts = recs[0][0]
   mut ns = []
   mut si = 0
   while si < stmts.len {
      def st = stmts[si]
      if !(str(st[0]) == "set" && str(st[1]) == name) { ns = ns.append(st) }
      si += 1
   }
   def term = recs[0][1]
   recs.set(0, [ns, term])
}

fn _build_preds(list succ, int n) list {
   mut preds = []
   mut i = 0
   while i < n { preds = preds.append([]) i += 1 }
   i = 0
   while i < n {
      mut j = 0
      def row = succ[i]
      while j < row.len {
         def s = int(row[j])
         preds = _row_add(preds, s, i)
         j += 1
      }
      i += 1
   }
   preds
}

fn _indent_of(str ln) int {
   mut k = 0
   while k < ln.len && load8(ln, k) == 32 { k += 1 }
   k
}

fn _ends_with(str ln, str suffix) bool {
   ln.len >= suffix.len && _sub(ln, ln.len - suffix.len, ln.len) == suffix
}

;; `} else {` + a single nested `if` chain -> `} elif cond {`
fn _flatten_else_if(list lines0) list {
   mut lines = lines0
   mut pass = 0
   while pass < 40 {
      pass += 1
      mut changed = false
      mut i = 0
      while i + 2 < lines.len && !changed {
         def la = str(lines[i])
         def lb = str(lines[i + 1])
         if _ends_with(la, "} else {") {
            def ind = _indent_of(la)
            def trimmed_b = _sub(lb, _indent_of(lb), lb.len)
            if _indent_of(lb) == ind + 2 && startswith(trimmed_b, "if ") {
               ;; find the end of the nested chain
               mut j = i + 2
               mut endj = -1
               while j < lines.len && endj < 0 {
                  def lj = str(lines[j])
                  if _indent_of(lj) <= ind + 2 {
                     if _indent_of(lj) == ind + 2 && (_sub(lj, ind + 2, lj.len) == "}") { endj = j }
                     elif _indent_of(lj) < ind + 2 { endj = -2 }
                  }
                  j += 1
               }
               if endj > 0 && endj + 1 < lines.len && _sub(str(lines[endj + 1]), 0, str(lines[endj + 1]).len) == _pad_n(ind) + "}" {
                  mut out = []
                  mut k = 0
                  while k < lines.len {
                     def lk = str(lines[k])
                     if k == i { out = append(out, _sub(la, 0, la.len - 8) + "} elif " + _sub(trimmed_b, 3, trimmed_b.len)) }
                     elif k == i + 1 { k += 0 }
                     elif k == endj + 1 { k += 0 }
                     elif k > i + 1 && k <= endj {
                        out = append(out, _sub(lk, 2, lk.len))
                     } else { out = append(out, lk) }
                     k += 1
                  }
                  lines = out
                  changed = true
               }
            }
         }
         i += 1
      }
      if !changed { break }
   }
   lines
}

fn _pad_n(int n) str {
   mut o = ""
   mut i = 0
   while i < n { o = o + " " i += 1 }
   o
}

;; Short-circuit conditions: a block that only tests and whose other exit is shared with its single
;; predecessor folds into that predecessor's branch (`a || b`), so no goto is needed to reach the shared exit.
fn _aidx_first(dict aidx, any addr) int {
   def v = aidx.get(to_str(int(addr)), [])
   v.len > 0 ? int(v[0]) : -1
}

fn _merge_conds(list recs0, dict aidx, int n) list {
   mut recs = recs0
   mut changed = true
   mut rounds = 0
   while changed && rounds < 24 {
      changed = false
      rounds += 1
      mut pc = []
      mut z = 0
      while z < n { pc = pc.append(0) z += 1 }
      z = 0
      while z < n {
         if recs[z] != nil {
            def ss = _succ_of_term(recs[z][1], aidx)
            mut q = 0
            while q < ss.len { def sv = int(ss[q]) pc = pc.set(sv, int(pc[sv]) + 1) q += 1 }
         }
         z += 1
      }
      mut i = 0
      while i < n && !changed {
         if recs[i] != nil && str(recs[i][1][0]) == "br" {
            def t = recs[i][1]
            def c = t[1]
            def ta = _aidx_first(aidx, t[2])
            def fa = _aidx_first(aidx, t[3])
            if fa >= 0 && fa != i && fa != ta && int(pc[fa]) == 1 && recs[fa] != nil && recs[fa][0].len == 0 && str(recs[fa][1][0]) == "br" {
               def u = recs[fa][1]
               if int(u[2]) == int(t[2]) {
                  recs = recs.set(i, [recs[i][0], ["br", ["op", "lor", c, u[1]], t[2], u[3]]])
                  recs = recs.set(fa, nil)
                  changed = true
               } elif int(u[3]) == int(t[2]) {
                  recs = recs.set(i, [recs[i][0], ["br", ["op", "lor", c, _not_cond(u[1])], t[2], u[2]]])
                  recs = recs.set(fa, nil)
                  changed = true
               }
            }
            if !changed && ta >= 0 && ta != i && ta != fa && int(pc[ta]) == 1 && recs[ta] != nil && recs[ta][0].len == 0 && str(recs[ta][1][0]) == "br" {
               def u = recs[ta][1]
               if int(u[2]) == int(t[3]) {
                  recs = recs.set(i, [recs[i][0], ["br", ["op", "lor", _not_cond(c), u[1]], t[3], u[3]]])
                  recs = recs.set(ta, nil)
                  changed = true
               } elif int(u[3]) == int(t[3]) {
                  recs = recs.set(i, [recs[i][0], ["br", ["op", "lor", _not_cond(c), _not_cond(u[1])], t[3], u[2]]])
                  recs = recs.set(ta, nil)
                  changed = true
               }
            }
         }
         i += 1
      }
   }
   recs
}

;; Compiler scaffolding that carries no meaning: callee-saved register spills and the stack canary.
fn _callee_saved(str v) bool { v == "rbx" || v == "rbp" || v == "r12" || v == "r13" || v == "r14" || v == "r15" }

fn _is_canary_load(any e) bool {
   _tag(e) == "ld" && _tag(e[2]) == "seg" && str(e[2][1]) == "fs" && _is_c(e[2][2]) && _cv(e[2][2]) == 40
}

fn _strip_scaffold(list recs0, int n, dict aidx) list {
   mut recs = recs0
   if n == 0 || recs[0] == nil { return recs }
   mut saved = dict()
   mut canary = dict()
   mut restored = dict()
   mut bi = 0
   while bi < n {
      if recs[bi] != nil {
         mut written = dict()
         def sts0 = recs[bi][0]
         mut i = 0
         while i < sts0.len {
            def st = sts0[i]
            def k = str(st[0])
            if k == "store" && _tag(st[2]) == "sp" && _tag(st[3]) == "v" && _callee_saved(str(st[3][1])) && int(st[1]) == 8 && !written.get(str(st[3][1]), false) {
               saved = saved.set(to_str(int(st[2][1])), str(st[3][1]))
            }
            if k == "store" && _tag(st[2]) == "sp" && _is_canary_load(st[3]) { canary = canary.set(to_str(int(st[2][1])), true) }
            if k == "set" && _callee_saved(str(st[1])) && _tag(st[2]) == "ld" && _tag(st[2][2]) == "sp" { restored = restored.set(to_str(int(st[2][2][1])), true) }
            if k == "set" { written = written.set(str(st[1]), true) }
            i += 1
         }
      }
      bi += 1
   }
   ;; a spill is only scaffolding when the same slot is loaded back into the register somewhere
   mut kept = dict()
   def skeys = saved.keys()
   mut ki = 0
   while ki < skeys.len {
      if restored.contains(str(skeys[ki])) { kept = kept.set(str(skeys[ki]), saved.get(str(skeys[ki]), "")) }
      ki += 1
   }
   saved = kept
   if saved.keys().len == 0 && canary.keys().len == 0 { return recs }
   mut b = 0
   while b < n {
      if recs[b] != nil {
         mut ns = []
         mut dropped_tmp = dict()
         def sts = recs[b][0]
         mut j = 0
         while j < sts.len {
            def st = sts[j]
            def k = str(st[0])
            mut drop = false
            if k == "store" && _tag(st[2]) == "sp" {
               def off = to_str(int(st[2][1]))
               if saved.contains(off) && _tag(st[3]) == "v" && str(st[3][1]) == str(saved.get(off, "")) { drop = true }
               if canary.contains(off) && _is_canary_load(st[3]) { drop = true }
            }
            if k == "set" && _tag(st[2]) == "ld" && _tag(st[2][2]) == "sp" {
               def off2 = to_str(int(st[2][2][1]))
               if saved.contains(off2) && (str(saved.get(off2, "")) == str(st[1]) || _is_temp(str(st[1]))) {
                  drop = true
                  if _is_temp(str(st[1])) { dropped_tmp = dropped_tmp.set(str(st[1]), str(saved.get(off2, ""))) }
               }
            }
            if k == "set" && _callee_saved(str(st[1])) && _tag(st[2]) == "v" && dropped_tmp.get(str(st[2][1]), "") == str(st[1]) { drop = true }
            if !drop { ns = ns.append(st) }
            j += 1
         }
         def term = recs[b][1]
         mut nt = term
         if canary.keys().len > 0 && str(term[0]) == "br" {
            def cnd = term[1]
            if _tag(cnd) == "op" && (str(cnd[1]) == "ne" || str(cnd[1]) == "eq") {
               def l = cnd[2]
               def r = cnd[3]
               def canary_cmp = (_is_canary_load(r) && _tag(l) == "ld" && _tag(l[2]) == "sp" && canary.contains(to_str(int(l[2][1])))) || (_is_canary_load(l) && _tag(r) == "ld" && _tag(r[2]) == "sp" && canary.contains(to_str(int(r[2][1]))))
               if canary_cmp {
                  ;; the arm that calls __stack_chk_fail is the failure path
                  def ta = _aidx_first(aidx, term[2])
                  def fa = _aidx_first(aidx, term[3])
                  def fail_t = ta >= 0 && recs[ta] != nil && _calls_named(recs[ta][0], "__stack_chk_fail")
                  def fail_f = fa >= 0 && recs[fa] != nil && _calls_named(recs[fa][0], "__stack_chk_fail")
                  if fail_t { nt = ["jmp", term[3]] }
                  elif fail_f { nt = ["jmp", term[2]] }
               }
            }
         }
         recs = recs.set(b, [ns, nt])
      }
      b += 1
   }
   recs
}

fn _calls_named(list stmts, str name) bool {
   mut i = 0
   while i < stmts.len {
      def st = stmts[i]
      if str(st[0]) == "call" && str(st[1]) == name { return true }
      i += 1
   }
   false
}

fn _succ_of_term(list t, dict aidx) list {
   def k = str(t.get(0, ""))
   mut out = []
   if k == "jmp" {
      def v = aidx.get(to_str(int(t[1])), [])
      if v.len > 0 {
         def x0 = v[0]
         out = out.append(x0)
      }
   } elif k == "br" {
      def v1 = aidx.get(to_str(int(t[2])), [])
      def v2 = aidx.get(to_str(int(t[3])), [])
      if v1.len > 0 {
         def x1 = v1[0]
         out = out.append(x1)
         if v2.len > 0 {
            def x2 = v2[0]
            if x2 != x1 { out = out.append(x2) }
         }
      } elif v2.len > 0 {
         def y2 = v2[0]
         out = out.append(y2)
      }
   }
   _clean_ints(out)
}

fn _pend_get(list pend, str name) any {
   mut i = 0
   while i < pend.len {
      def pe = pend[i]
      if str(pe[0]) == name { return pe[1] }
      i += 1
   }
   nil
}

fn _par_pend(list stmts) list {
   mut i = 0
   while i < stmts.len {
      def st = stmts[i]
      if str(st[0]) == "par" { return st[1] }
      i += 1
   }
   []
}

fn _subst_pend(any e, list pend) any {
   if !is_list(e) { return e }
   def t = _tag(e)
   if t == "v" {
      def nv = _pend_get(pend, str(e[1]))
      if nv == nil { return e }
      return nv
   }
   mut out = [e[0]]
   mut i = 1
   while i < e.len {
      def ei = e[i]
      out = out.append(is_list(ei) ? _subst_pend(ei, pend) : ei)
      i += 1
   }
   out
}

fn _only_par(list stmts) bool {
   mut i = 0
   while i < stmts.len {
      def st = stmts[i]
      if str(st[0]) != "par" { return false }
      i += 1
   }
   true
}

;; A block that only returns, reached by an unconditional jump, is copied into
;; the jumping block so the structurer emits `return expr` directly.
fn _merge_ret_blocks(list recs0, dict aidx, int n) list {
   mut recs = recs0
   mut p = 0
   while p < n {
      def rec = recs[p]
      if rec != nil {
         def term = rec[1]
         if str(term.get(0, "")) == "jmp" {
            def tv = aidx.get(to_str(int(term[1])), [])
            if tv.len > 0 {
               def tgt = recs[tv[0]]
               if tgt != nil && str(tgt[1].get(0, "")) == "ret" && _only_par(tgt[0]) {
                  def pend = _par_pend(rec[0])
                  def rexpr = tgt[1][1]
                  def e2 = _subst_pend(rexpr, pend)
                  def nterm = ["ret", e2]
                  def rstmts = rec[0]
                  recs = recs.set(p, [rstmts, nterm])
               }
            }
         }
      }
      p += 1
   }
   recs
}

;; rows: decoded instruction rows for ONE function. names: to_str(addr) -> callee name.
fn _has_label(list kept, str lab) bool {
   mut i = 0
   while i < kept.len {
      if str.strip(str(kept[i])) == lab + ":" { return true }
      i += 1
   }
   false
}

fn _block_lines(int b) list {
   def saved = _ir_out
   _ir_out = []
   _block_text(b, 0)
   def ls = _ir_out
   _ir_out = saved
   ls
}

fn _resolve_dangling(list kept0, list addrs) list {
   "A goto whose target block was emitted without a label (inlined tails, empty forwarding blocks) is redirected or the copy is labelled."
   mut kept = kept0
   mut round = 0
   while round < 8 {
      round += 1
      mut changed = false
      def gkeys = _ir_goto.keys()
      mut gi = 0
      while gi < gkeys.len {
         def b = int(str.parse_int(str(gkeys[gi]), 10))
         gi += 1
         def lab = "loc_" + str.to_hex(int(addrs[b]), 0)
         if _has_label(kept, lab) { continue }
         def lines = _block_lines(b)
         def rec = _ir_blocks[b]
         if lines.len == 0 && rec != nil && str(rec[1][0]) == "jmp" {
            def sb = _target_idx(rec[1][1])
            if sb >= 0 && sb != b {
               def nlab = "loc_" + str.to_hex(int(addrs[sb]), 0)
               mut out = []
               mut ki = 0
               while ki < kept.len {
                  def ln = str(kept[ki])
                  if str.strip(ln) == "goto " + lab { out = out.append(_sub(ln, 0, ln.find("goto")) + "goto " + nlab) }
                  else { out = out.append(ln) }
                  ki += 1
               }
               kept = out
               _ir_goto = _ir_goto.set(to_str(sb), true)
               changed = true
               continue
            }
         }
         if lines.len == 0 && rec != nil && str(rec[1][0]) == "br" {
            ;; an empty block that only branches: label the first `if` testing the same condition
            def want = "if " + _cond_text(rec[1][1]) + " {"
            mut at2 = -1
            mut k2 = 0
            while k2 < kept.len && at2 < 0 {
               if str.strip(str(kept[k2])) == want { at2 = k2 }
               k2 += 1
            }
            if at2 >= 0 {
               mut out3 = []
               k2 = 0
               while k2 < kept.len {
                  if k2 == at2 { out3 = out3.append(_sub(str(kept[k2]), 0, str(kept[k2]).len - str.strip(str(kept[k2])).len) + lab + ":") }
                  out3 = out3.append(kept[k2])
                  k2 += 1
               }
               kept = out3
               changed = true
            }
         }
         if lines.len > 0 {
            ;; label the first emitted copy of the block's statements
            def first = str.strip(str(lines[0]))
            mut at = -1
            mut ki = 0
            while ki < kept.len && at < 0 {
               if str.strip(str(kept[ki])) == first {
                  mut ok = true
                  mut q = 1
                  while q < lines.len && ok {
                     if ki + q >= kept.len || str.strip(str(kept[ki + q])) != str.strip(str(lines[q])) { ok = false }
                     q += 1
                  }
                  if ok { at = ki }
               }
               ki += 1
            }
            if at >= 0 {
               mut out2 = []
               ki = 0
               while ki < kept.len {
                  if ki == at { out2 = out2.append(lab + ":") }
                  out2 = out2.append(kept[ki])
                  ki += 1
               }
               kept = out2
               changed = true
            }
         }
      }
      if !changed { break }
   }
   kept
}

fn _name_shared_exit(list kept) list {
   "A label that many gotos converge on is the function's common exit (a C `goto out`/`inf_leave`): name it so."
   mut counts = dict()
   mut i = 0
   while i < kept.len {
      def tr = str.strip(str(kept[i]))
      if startswith(tr, "goto loc_") {
         def k = _sub(tr, 5, tr.len)
         counts = counts.set(k, int(counts.get(k, 0)) + 1)
      }
      i += 1
   }
   def ks = counts.keys()
   mut best = ""
   mut bn = 7
   i = 0
   while i < ks.len {
      def n = int(counts.get(str(ks[i]), 0))
      if n > bn { bn = n best = str(ks[i]) }
      i += 1
   }
   if best.len == 0 { return kept }
   def nn = "shared_exit_" + _sub(best, 4, best.len)
   mut out = []
   i = 0
   while i < kept.len {
      def ln = str(kept[i])
      def tr = str.strip(ln)
      if tr == "goto " + best { out = out.append(_sub(ln, 0, ln.len - tr.len) + "goto " + nn) }
      elif tr == best + ":" { out = out.append(_sub(ln, 0, ln.len - tr.len) + nn + ":") }
      else { out = out.append(ln) }
      i += 1
   }
   out
}

fn ir_decompile(list rows, str fname, dict names, dict opts) dict {
   _ir_arch = str(names.get("__arch", "x86_64"))
   _ir_wide = false
   if _ir_arch == "aarch64" {
      ;; a carry chain ending in x1 returns a 128-bit pair (x1:x0); Ny has no 128-bit integer, so it prints as pair128(lo, hi)
      mut wa = 0
      while wa < rows.len {
         def wam = str(rows[wa][1])
         if (startswith(wam, "adc") || startswith(wam, "sbc")) && startswith(str(rows[wa][2]), "x1,") { _ir_wide = true }
         wa += 1
      }
   }
   if _ir_arch == "arm32" {
      ;; a function whose carry chain ends in r1 returns a 64-bit pair (r1:r0)
      mut wi = 0
      while wi < rows.len {
         def wm = str(rows[wi][1])
         if (startswith(wm, "adc") || startswith(wm, "sbc") || startswith(wm, "rsc")) && startswith(str(rows[wi][2]), "r1,") { _ir_wide = true }
         wi += 1
      }
   }
   _ir_fail = ""
   _ir_trace = opts.get("trace", false) ? 1 : 0
   _ir_tmp = 0
   _ir_promote = dict()
   _ir_names = dict()
   _ir_abi = str(opts.get("abi", ""))
   _ir_arity_user = opts.get("arity", dict())
   _tr("stage 0")
   def blocks = _find_blocks(rows, names)
   if blocks.len == 0 { return {"ok": false, "diagnostic": "no blocks"} }
   def n = blocks.len
   mut succ = []
   mut i = 0
   while i < n { succ = succ.append(_static_succ(blocks, rows, i, names)) i += 1 }
   def preds = _build_preds(succ, n)
   ;; phase A: lift without promotion, scan slots
   _tr("stage 1")
   mut lifted = _lift_all(rows, blocks, names, succ, preds)
   if lifted.len == 0 { return {"ok": false, "diagnostic": "lift: " + _ir_fail} }
   _tr("stage 2")
   def scan0 = _scan_slots(_nonnil(lifted))
   _tr("scan " + to_str(scan0))
   _ir_promote = _decide_promote(scan0)
   _tr("promote " + to_str(_ir_promote))
   lifted = _lift_all(rows, blocks, names, succ, preds)
   if lifted.len == 0 { return {"ok": false, "diagnostic": "lift: " + _ir_fail} }
   ;; collect blocks (par kept), merge shared return blocks, then sequentialize
   mut recs = []
   mut aidx = dict()
   mut addrs = []
   i = 0
   while i < n {
      addrs = addrs.append(int(rows[int(blocks[i][0])][0]))
      aidx = aidx.set(to_str(int(rows[int(blocks[i][0])][0])), [i])
      def rec = lifted[i]
      if rec == nil { recs = recs.append(nil) }
      else {
         def rstmts = rec[0]
         def rterm = rec[1]
         recs = recs.append([rstmts, rterm])
      }
      i += 1
   }
   recs = _merge_ret_blocks(recs, aidx, n)
   i = 0
   while i < n {
      def rec = recs[i]
      if rec != nil {
         mut stmts = []
         def old = rec[0]
         mut si = 0
         while si < old.len {
            def st = old[si]
            if str(st[0]) == "par" {
               def sq = _sequentialize(st[1])
               mut q = 0
               while q < sq.len {
                  def sqq = sq[q]
                  stmts = stmts.append(sqq)
                  q += 1
               }
            } else { stmts = stmts.append(st) }
            si += 1
         }
         def rterm = rec[1]
         recs = recs.set(i, [stmts, rterm])
      }
      i += 1
   }
   ;; branches an SMT proof showed constant: fold, then drop what became unreachable
   def fold = opts.get("fold", nil)
   if fold != nil {
      i = 0
      while i < n {
         if recs[i] != nil && str(recs[i][1][0]) == "br" {
            def fv = fold.get(to_str(int(addrs[i])), nil)
            if fv != nil {
               def t0 = recs[i][1]
               recs = recs.set(i, [recs[i][0], ["jmp", int(fv[0]) != 0 ? t0[2] : t0[3]]])
            }
         }
         i += 1
      }
      mut reach = dict()
      mut work = [0]
      mut wi = 0
      while wi < work.len {
         def x = int(work[wi])
         wi += 1
         if !reach.get(to_str(x), false) && recs[x] != nil {
            reach = reach.set(to_str(x), true)
            def ss = _succ_of_term(recs[x][1], aidx)
            mut q = 0
            while q < ss.len { work = work.append(_bi(int(ss[q]))) q += 1 }
         }
      }
      i = 0
      while i < n {
         if !reach.get(to_str(i), false) { recs = recs.set(i, nil) }
         i += 1
      }
   }
   ;; successors from the final terminators
   mut live_succ = []
   i = 0
   while i < n {
      if recs[i] == nil { live_succ = live_succ.append([]) }
      else {
         def rterm = recs[i][1]
         live_succ = live_succ.append(_succ_of_term(rterm, aidx))
      }
      i += 1
   }
   if opts.get("cfg", false) {
      ;; raw semantic CFG for symbolic execution: no DCE/inlining/renaming
      return {"ok": true, "blocks": recs, "addrs": addrs, "succ": live_succ, "aidx": aidx}
   }
   ;; does the function return a value? rax assigned on some path to a ret
   _tr("stage 3")
   _ir_retval = _function_returns_value(recs, live_succ, preds, n)
   _tr("stage 4")
   recs = _dce(recs, live_succ, n, _ir_retval)
   ;; params
   _tr("stage 5")
   def live_in0 = _last_live_in
   mut nparams = 0
   mut ar = _arg_regs()
   if _ir_abi == "nytrix" {
      ar = ["rdi", "rcx", "stk0", "stk1", "stk2", "stk3", "stk4", "stk5", "stk6", "stk7", "stk8", "stk9", "stk10", "stk11"]
   }
   i = 0
   while i < ar.len { if _list_has_str(live_in0, ar[i]) { nparams = i + 1 } i += 1 }
   mut pnames = []
   i = 0
   while i < nparams {
      _ir_names = _ir_names.set(ar[i], ["arg" + to_str(i)])
      pnames = pnames.append("arg" + to_str(i))
      i += 1
   }
   recs = _strip_scaffold(recs, n, aidx)
   recs = _entry_copyprop(recs, n)
   ;; clean blocks: inline temps
   i = 0
   while i < n {
      if recs[i] != nil {
         def r2 = _inline_temps(recs[i][0], recs[i][1])
         def r3 = _spill_term(r2[0], r2[1], 9000 + i * 4)
         recs = recs.set(i, [r3[0], r3[1]])
      }
      i += 1
   }
   _tr("stage 6")
   recs = _merge_conds(recs, aidx, n)
   live_succ = []
   i = 0
   while i < n {
      if recs[i] == nil { live_succ = live_succ.append([]) }
      else { live_succ = live_succ.append(_succ_of_term(recs[i][1], aidx)) }
      i += 1
   }
   _name_vars(recs, n)
   ;; structuring
   _tr("stage 7")
   _ir_blocks = recs
   _ir_succ = live_succ
   _ir_preds = _build_preds(live_succ, n)
   _ir_aidx = aidx
   _ir_addrs = addrs
   _tr("stage 8")
   _tr("succ " + to_str(live_succ) + " preds " + to_str(_ir_preds))
   _ir_idom = _idoms(n, live_succ, _ir_preds, 0)
   _tr("idom " + to_str(_ir_idom))
   def rg = _reverse_graph(n, live_succ, _ir_preds)
   _tr("rg " + to_str(rg))
   def pd = _idoms(n + 1, rg[0], rg[1], n)
   _tr("pd " + to_str(pd))
   mut ip = []
   i = 0
   while i < n {
      def v = int(pd[i])
      ip = ip.append((v >= n ? -1 : (v == i ? -1 : v)))
      i += 1
   }
   _ir_ipdom = ip
   _ir_lheader = dict()
   _ir_latches = dict()
   i = 0
   while i < n {
      if recs[i] != nil {
         mut j = 0
         while j < live_succ[i].len {
            def s = int(live_succ[i][j])
            if _dominates(_ir_idom, s, i) {
               _ir_lheader = _ir_lheader.set(to_str(s), true)
               _ir_latches = _ir_latches.set(to_str(s), _latch_add(_ir_latches.get(to_str(s), []), i))
            }
            j += 1
         }
      }
      i += 1
   }
   _tr("stage 9")
   _ir_out = []
   _ir_visited = dict()
   _ir_facts = []
   _ir_dup = 0
   _ir_goto = dict()
   _ir_lcont = dict()
   _ir_lstack = []
   _tr("stage 10")
   _emit_seq(0, -2, 1, false)
   ;; render
   mut sig = ""
   i = 0
   while i < pnames.len { if i > 0 { sig = sig + ", " } sig = sig + str(pnames[i]) i += 1 }
   mut text = "fn " + fname + "(" + sig + ") {\n"
   mut li = 0
   mut kept = []
   mut prim = dict()
   while li < _ir_out.len {
      def pl = str(_ir_out[li])
      def pm = str.find(pl, "@@L")
      if pm >= 0 { prim = prim.set(_sub(pl, pm + 3, pl.len), true) }
      li += 1
   }
   mut used_dup = dict()
   li = 0
   while li < _ir_out.len {
      def ln = str(_ir_out[li])
      def mk = str.find(ln, "@@L")
      def md = str.find(ln, "@@D")
      def mc = str.find(ln, "@@C")
      if mc >= 0 {
         def cidx = int(str.parse_int(_sub(ln, mc + 3, ln.len), 10))
         if _ir_lcont.get(to_str(cidx), false) { kept = kept.append("loop_" + str.to_hex(int(addrs[cidx]), 0) + ":") }
      } elif mk >= 0 {
         def bidx = int(str.parse_int(_sub(ln, mk + 3, ln.len), 10))
         if _ir_goto.get(to_str(bidx), false) { kept = kept.append("loc_" + str.to_hex(int(addrs[bidx]), 0) + ":") }
      } elif md >= 0 {
         ;; a goto target only ever emitted inside a duplicated tail: label its first copy
         def key = _sub(ln, md + 3, ln.len)
         def didx = int(str.parse_int(key, 10))
         if _ir_goto.get(to_str(didx), false) && !prim.get(key, false) && !used_dup.get(key, false) {
            used_dup = used_dup.set(key, true)
            kept = kept.append("loc_" + str.to_hex(int(addrs[didx]), 0) + ":")
         }
      } else { kept = kept.append(ln) }
      li += 1
   }
   kept = _flatten_else_if(kept)
   kept = _strip_noise(kept)
   kept = _name_buffers(kept)
   kept = _fold_return_assign(kept)
   kept = _rename_temps(kept)
   kept = _name_counters(kept)
   kept = _resolve_dangling(kept, addrs)
   kept = _name_shared_exit(kept)
   ;; drop a trailing bare return
   if kept.len > 0 && str.strip(str(kept[kept.len - 1])) == "return" { kept = _pop_list(kept) }
   li = 0
   while li < kept.len { text = text + str(kept[li]) + "\n" li += 1 }
   text = text + "}\n"
   {"ok": true, "text": text, "params": nparams, "returns_value": _ir_retval, "blocks": n}
}

fn _nonnil(list xs) list {
   mut out = []
   mut i = 0
   while i < xs.len {
      def xe = xs[i]
      if xe != nil { out = out.append(xe) }
      i += 1
   }
   out
}

fn _function_returns_value(list recs, list succ, list preds, int n) bool {
   ;; forward "rax defined" propagation
   mut defd = []
   mut i = 0
   while i < n { defd = defd.append(false) i += 1 }
   mut changed = true
   mut rounds = 0
   while changed && rounds < 50 {
      changed = false
      rounds += 1
      i = 0
      while i < n {
         if recs[i] != nil && !defd[i] {
            mut v = _block_sets_rax(recs[i][0])
            mut j = 0
            while j < preds[i].len { if defd[int(preds[i][j])] { v = true } j += 1 }
            if v { defd = defd.set(i, true) changed = true }
         }
         i += 1
      }
   }
   i = 0
   while i < n {
      if recs[i] != nil && str(recs[i][1][0]) == "ret" && defd[i] { return true }
      i += 1
   }
   false
}

fn _block_sets_rax(list stmts) bool {
   mut i = 0
   while i < stmts.len {
      if str(stmts[i][0]) == "set" && str(stmts[i][1]) == "rax" { return true }
      i += 1
   }
   false
}

fn _dce(list recs0, list succ, int n, bool retval) list {
   mut recs = recs0
   mut round = 0
   while round < 8 {
      round += 1
      ;; per-block use/def
      mut uses = []
      mut defs = []
      mut i = 0
      while i < n {
         if recs[i] == nil { uses = uses.append([]) defs = defs.append([]) }
         else {
            mut u = []
            mut d = []
            def stmts = recs[i][0]
            mut si = 0
            while si < stmts.len {
               def xs = _stmt_exprs(stmts[si])
               mut xi = 0
               while xi < xs.len { u = _uses_into(xs[xi], u) xi += 1 }
               if str(stmts[si][0]) == "set" && !_is_temp(str(stmts[si][1])) { d = _push_unique(d, str(stmts[si][1])) }
               si += 1
            }
            def term = recs[i][1]
            if str(term[0]) != "ret" || retval {
               def te = _term_exprs(term)
               mut ti = 0
               while ti < te.len { u = _uses_into(te[ti], u) ti += 1 }
            }
            uses = uses.append(_drop_temps(u))
            defs = defs.append(d)
         }
         i += 1
      }
      ;; backward fixpoint
      mut live_in = []
      i = 0
      while i < n { live_in = live_in.append([]) i += 1 }
      mut changed = true
      mut rr = 0
      while changed && rr < 200 {
         changed = false
         rr += 1
         i = n - 1
         while i >= 0 {
            if recs[i] != nil {
               mut out = []
               mut j = 0
               while j < succ[i].len { out = _union(out, live_in[int(succ[i][j])]) j += 1 }
               mut li = uses[i]
               mut q = 0
               while q < out.len {
                  if !_list_has_str(defs[i], str(out[q])) { li = _push_unique(li, str(out[q])) }
                  q += 1
               }
               if li.len != live_in[i].len { live_in = live_in.set(i, li) changed = true }
            }
            i -= 1
         }
      }
      _last_live_in = live_in[0]
      ;; remove dead sets
      mut removed = false
      i = 0
      while i < n {
         if recs[i] != nil {
            mut out = []
            mut j = 0
            while j < succ[i].len { out = _union(out, live_in[int(succ[i][j])]) j += 1 }
            def stmts = recs[i][0]
            mut ns = []
            mut si = 0
            while si < stmts.len {
               def st = stmts[si]
               mut keep = true
               if str(st[0]) == "set" {
                  def nm = str(st[1])
                  if _is_temp(nm) { keep = _count_in_block(stmts, recs[i][1], nm, 0) > 0 || _tmp_used_later(stmts, si, nm) }
                  else { keep = _list_has_str(out, nm) }
               }
               if keep { ns = ns.append(st) } else { removed = true }
               si += 1
            }
            def keep_term = recs[i][1]
            recs = recs.set(i, [ns, keep_term])
         }
         i += 1
      }
      if !removed { break }
   }
   recs
}

fn _tmp_used_later(list stmts, int si, str nm) bool {
   mut i = si + 1
   while i < stmts.len {
      def xs = _stmt_exprs(stmts[i])
      mut j = 0
      while j < xs.len { if _count_var(xs[j], nm) > 0 { return true } j += 1 }
      i += 1
   }
   false
}

fn _push_unique(list xs, str n) list {
   if _list_has_str(xs, n) { return xs }
   xs.append(n)
}

fn _union(list a, list b) list {
   mut out = a
   mut i = 0
   while i < b.len { out = _push_unique(out, str(b[i])) i += 1 }
   out
}

fn _drop_temps(list xs) list {
   mut out = []
   mut i = 0
   while i < xs.len {
      def xe = xs[i]
      if !_is_temp(str(xe)) { out = out.append(xe) }
      i += 1
   }
   out
}

;; Give remaining register/slot variables readable names.
fn _name_vars(list recs, int n) int {
   mut seen = []
   mut i = 0
   while i < n {
      _tr("nv block " + to_str(i))
      if recs[i] != nil {
         mut names = []
         def stmts = recs[i][0]
         mut si = 0
         while si < stmts.len {
            def xs = _stmt_exprs(stmts[si])
            mut xi = 0
            while xi < xs.len { names = _uses_into(xs[xi], names) xi += 1 }
            if str(stmts[si][0]) == "set" { names = _push_unique(names, str(stmts[si][1])) }
            if str(stmts[si][0]) == "call" && str(stmts[si][4]).len > 0 { names = _push_unique(names, str(stmts[si][4])) }
            si += 1
         }
         _tr("nv term " + to_str(recs[i][1]))
         def te = _term_exprs(recs[i][1])
         mut ti = 0
         while ti < te.len { names = _uses_into(te[ti], names) ti += 1 }
         mut q = 0
         while q < names.len { seen = _push_unique(seen, str(names[q])) q += 1 }
      }
      i += 1
   }
   mut counter = 0
   i = 0
   _tr("nv seen " + to_str(seen))
   while i < seen.len {
      def nm = str(seen[i])
      _tr("nv name " + nm)
      def curname = _ir_names.get(nm, [])
      if curname.len == 0 {
         if startswith(nm, "sm") && nm.len > 2 && str.ascii_is_digit(load8(nm, 2)) {
            _ir_names = _ir_names.set(nm, ["local_" + _sub(nm, 2, nm.len)])
         } elif nm == "Fa" || nm == "Fb" {
            _ir_names = _ir_names.set(nm, ["flag_" + _sub(nm, 1, nm.len)])
         } elif !_is_temp(nm) {
            _ir_names = _ir_names.set(nm, ["v" + to_str(counter)])
            counter += 1
         }
      }
      i += 1
   }
   0
}
