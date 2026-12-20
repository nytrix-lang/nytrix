;; Keywords: symbolic execution angr smt decompiler path exploration
;; Symbolic executor over the decompiler's semantic IR (ir.ny).
;;
;; Values are either small concrete ints or 64-bit bit-vector expressions of
;; core.math.smt. Branches fork when both sides are satisfiable; the native
;; QF_BV solver produces models for found paths.
;;
;; Memory is byte addressed with concrete addresses (symbolic pointers are
;; concretised through the solver). In-binary calls are executed
;; inter-procedurally; library calls use small models (exit, puts, strlen,
;; memcmp, ...) or return an unconstrained value.
module core.os.dis.decomp.symex *
use core
use core.str as str
use core.math.smt as smt
use core.os.dis.decomp.ir as ir

def STACK_TOP = 2146435072
def BUF_BASE = 268435456
def BIG = 2305843009213693952

;; working copy of the state being executed (loaded/stored per step)
mut _sx_env = dict()
mut _sx_mem = dict()
mut _sx_cons = []
mut _sx_nsym = 0
mut _sx_out = ""
mut _sx_syms = dict()
mut _sx_fail = ""
mut _sx_image = []
mut _sx_calls = []
mut _sx_cache = dict()
mut _fok = true
mut _sx_loose = false
mut _sx_stdin_n = 0
mut _cost_nodes = 0
mut _cost_heavy = false
mut _sx_rand = 0
mut _sx_seed = 12345
mut _sx_ent = dict()
mut _sx_env0 = dict()

fn _bi(int x) int { __box_i64(x) }

;; persistent append: states share lists, so never mutate in place
fn _plus(list xs, any v) list {
   mut out = []
   mut i = 0
   while i < xs.len {
      def el = xs[i]
      out = append(out, el)
      i += 1
   }
   out = append(out, v)
   out
}

;; ---------------------------------------------------------------- values
fn _small(int v) bool { v < 1073741824 && v > -1073741824 }
fn _fits(int v) bool { v < BIG && v > 0 - BIG }

fn _mkc(int v) any {
   if _fits(v) { return v }
   smt.expr_bv_const(64, v)
}

fn _E(any v) dict {
   if is_dict(v) { return v }
   smt.expr_bv_const(64, int(v))
}

fn _is_sym(any v) bool { is_dict(v) }

fn _one() dict { smt.expr_bv_const(64, 1) }
fn _zero() dict { smt.expr_bv_const(64, 0) }

fn _ult_c(int a, int b) bool {
   if a >= 0 && b >= 0 { return a < b }
   if a < 0 && b < 0 { return a < b }
   a >= 0
}

;; returns [true, value] when folded
fn _fold(str op, int a, int b) int {
   _fok = true
   def r = _fold_inner(op, a, b)
   r
}

fn _fold_inner(str op, int a, int b) int {
   if op == "add" { if _fits(a + b) { return a + b } _fok = false return 0 }
   if op == "sub" { if _fits(a - b) { return a - b } _fok = false return 0 }
   if op == "mul" { if _small(a) && _small(b) { return a * b } _fok = false return 0 }
   if op == "and" { return a & b }
   if op == "or" { return a | b }
   if op == "xor" { return a ^ b }
   if op == "shl" {
      def n = b & 63
      if _small(a) && n < 30 { return a << n } _fok = false return 0
   }
   if op == "shr" {
      def n = b & 63
      if a >= 0 { return a >> n }
      _fok = false return 0
   }
   if op == "sar" {
      def n = b & 63
      return a >> n
   }
   if op == "sdiv" { if b == 0 { _fok = false return 0 } return _tdiv(a, b) }
   if op == "smod" { if b == 0 { _fok = false return 0 } return a - _tdiv(a, b) * b }
   if op == "udiv" { if b == 0 || a < 0 || b < 0 { _fok = false return 0 } return a / b }
   if op == "umod" { if b == 0 || a < 0 || b < 0 { _fok = false return 0 } return a % b }
   if op == "eq" { return a == b ? 1 : 0 }
   if op == "ne" { return a != b ? 1 : 0 }
   if op == "slt" { return a < b ? 1 : 0 }
   if op == "sle" { return a <= b ? 1 : 0 }
   if op == "sgt" { return a > b ? 1 : 0 }
   if op == "sge" { return a >= b ? 1 : 0 }
   if op == "ult" { return _ult_c(a, b) ? 1 : 0 }
   if op == "ule" { return a == b || _ult_c(a, b) ? 1 : 0 }
   if op == "ugt" { return _ult_c(b, a) ? 1 : 0 }
   if op == "uge" { return a == b || _ult_c(b, a) ? 1 : 0 }
   _fok = false
   0
}

fn _tdiv(int a, int b) int {
   def q = (a < 0 ? 0 - a : a) / (b < 0 ? 0 - b : b)
   (a < 0) == (b < 0) ? q : 0 - q
}

fn _is_cmp(str op) bool {
   op == "eq" || op == "ne" || op == "slt" || op == "sle" || op == "sgt" || op == "sge" ||
   op == "ult" || op == "ule" || op == "ugt" || op == "uge"
}

;; boolean expression for a comparison
fn _cmp_expr(str op, dict a, dict b) dict {
   if op == "eq" { return smt.expr_eq(a, b) }
   if op == "ne" { return smt.expr_ne(a, b) }
   if op == "slt" { return smt.expr_slt(a, b) }
   if op == "sle" { return smt.expr_sle(a, b) }
   if op == "sgt" { return smt.expr_sgt(a, b) }
   if op == "sge" { return smt.expr_sge(a, b) }
   if op == "ult" { return smt.expr_ult(a, b) }
   if op == "ule" { return smt.expr_ule(a, b) }
   if op == "ugt" { return smt.expr_ugt(a, b) }
   smt.expr_uge(a, b)
}

fn _and_narrow(dict e, int m) dict {
   mut bits = 1
   while bits < 32 && (m >> bits) != 0 { bits += 1 }
   def t = _trunc(e, bits)
   smt.expr_zero_extend(smt.expr_and(t, smt.expr_bv_const(bits, m)), 64 - bits)
}

;; Terms are shared as a DAG but the solver front-end walks them as trees, so a long
;; chain (a hash loop) would blow up. A large result is named: t = expr, then t is used.
fn _size_upto(any e, int cap) int {
   if !is_dict(e) { return 0 }
   def k = str(e.get("kind", ""))
   if k == "var" || k == "const" { return 1 }
   mut n = 1
   def ks = e.keys()
   mut i = 0
   while i < ks.len && n < cap {
      def v = e.get(ks[i], nil)
      if is_dict(v) { n += _size_upto(v, cap - n) }
      i += 1
   }
   n
}

fn _abbrev(any v) any {
   if !is_dict(v) || _sx_rand > 0 || _sx_loose { return v }
   if str(v.get("sort", "bv")) == "bool" { return v }
   if _size_upto(v, 48) < 48 { return v }
   if str(v.get("kind", "")) == "zero_extend" {
      ;; name the narrow value, keep the cheap widening
      def inner = v.get("value", dict())
      def ib = int(inner.get("bits", 32))
      _sx_nsym += 1
      def nm = "t_" + to_str(_sx_nsym)
      def tv = smt.expr_bv_var(nm, ib)
      _sx_syms = _sx_syms.set(nm, [_bi(ib)])
      _sx_cons = _plus(_sx_cons, smt.expr_eq(tv, inner))
      return smt.expr_zero_extend(tv, 64 - ib)
   }
   def nv = _fresh("t", int(v.get("bits", 64)))
   if !is_dict(nv) { return v }
   _sx_cons = _plus(_sx_cons, smt.expr_eq(nv, v))
   nv
}

fn _binop(str op, any a, any b) any { _abbrev(_binop0(op, a, b)) }

fn _binop0(str op, any a, any b) any {
   if !is_dict(a) && !is_dict(b) {
      def f = _fold(op, int(a), int(b))
      if _fok { return f }
   }
   if (op == "umod" || op == "udiv") && is_dict(a) && !is_dict(b) && int(b) > 1 && (int(b) & (int(b) - 1)) != 0 &&
      str(a.get("kind", "")) == "zero_extend" && int(a.get("value", dict()).get("bits", 64)) <= 32 {
      ;; x / d and x % d for a 32-bit x and constant d: a divider circuit is quadratic, so
      ;; instead introduce q, r with x = q*d + r and r < d (const multiply + compare only)
      def q = _fresh("q", 32)
      def r = _fresh("r", 32)
      def dc = smt.expr_bv_const(64, int(b))
      _sx_cons = _plus(_sx_cons, smt.expr_eq(smt.expr_add(smt.expr_mul(q, dc), r), a))
      _sx_cons = _plus(_sx_cons, smt.expr_ult(r, dc))
      return op == "umod" ? r : q
   }
   def ea = _E(a)
   def eb = _E(b)
   if _is_cmp(op) { return smt.expr_ite(_cmp_expr(op, ea, eb), _one(), _zero()) }
   if op == "add" { return smt.expr_add(ea, eb) }
   if op == "sub" { return smt.expr_sub(ea, eb) }
   if op == "mul" { return smt.expr_mul(ea, eb) }
   if op == "and" {
      ;; masking with a small constant: only the low bits matter, so narrow the operand
      if !is_dict(b) && int(b) > 0 && int(b) < 4294967296 { return _and_narrow(ea, int(b)) }
      if !is_dict(a) && int(a) > 0 && int(a) < 4294967296 { return _and_narrow(eb, int(a)) }
      return smt.expr_and(ea, eb)
   }
   if op == "or" { return smt.expr_or(ea, eb) }
   if op == "xor" { return smt.expr_xor(ea, eb) }
   def cnt = smt.expr_and(eb, smt.expr_bv_const(64, 63))
   if op == "shl" { return smt.expr_shl(ea, cnt) }
   if op == "shr" { return smt.expr_lshr(ea, cnt) }
   if op == "sar" { return smt.expr_ashr(ea, cnt) }
   if op == "sdiv" { return smt.expr_sdiv(ea, eb) }
   if op == "smod" { return smt.expr_srem(ea, eb) }
   if op == "udiv" { return smt.expr_udiv(ea, eb) }
   if op == "umod" { return smt.expr_urem(ea, eb) }
   _sx_fail = "binop " + op
   0
}

fn _mask(int bits) int { (1 << bits) - 1 }

fn _zxv(int bits, any a) any {
   if bits >= 64 { return a }
   if !is_dict(a) {
      def v = int(a)
      return v & _mask(bits)
   }
   smt.expr_zero_extend(_trunc(a, bits), 64 - bits)
}

;; Low `bits` bits of a 64-bit expression, pushed down through ring operations so
;; the solver multiplies/adds `bits`-wide values instead of 64-wide ones.
fn _trunc(any a, int bits) any {
   def k = str(a.get("kind", ""))
   def w = int(a.get("bits", 64))
   if w == bits { return a }
   if k == "const" { return smt.expr_bv_const(bits, a.get("value", 0)) }
   if k == "zero_extend" {
      def inner = a.get("value", dict())
      def iw = int(inner.get("bits", 64))
      if iw >= bits { return _trunc(inner, bits) }
      return smt.expr_zero_extend(inner, bits - iw)
   }
   if k == "add" || k == "sub" || k == "mul" || k == "and" || k == "or" || k == "xor" {
      def l = _trunc(a.get("left", dict()), bits)
      def r = _trunc(a.get("right", dict()), bits)
      if k == "add" { return smt.expr_add(l, r) }
      if k == "sub" { return smt.expr_sub(l, r) }
      if k == "mul" { return smt.expr_mul(l, r) }
      if k == "and" { return smt.expr_and(l, r) }
      if k == "or" { return smt.expr_or(l, r) }
      return smt.expr_xor(l, r)
   }
   smt.expr_extract(a, bits - 1, 0)
}

fn _sxv(int bits, any a) any {
   if bits >= 64 { return a }
   if !is_dict(a) {
      def m = int(a) & _mask(bits)
      def half = 1 << (bits - 1)
      return m >= half ? m - (1 << bits) : m
   }
   def sh = smt.expr_bv_const(64, 64 - bits)
   smt.expr_ashr(smt.expr_shl(a, sh), sh)
}

;; ---------------------------------------------------------------- symbols
fn _rand_val() int {
   _sx_seed = (_sx_seed * 1103515245 + 12345) & 2147483647
   def r = _sx_seed >> 7
   if _sx_rand % 3 == 0 { return (r % 11) - 4 }
   (r % 2000001) - 1000000
}

fn _fresh(str prefix, int bits) any {
   if _sx_rand > 0 { return _rand_val() }
   _sx_nsym += 1
   def nm = prefix + "_" + to_str(_sx_nsym)
   def v = smt.expr_bv_var(nm, bits)
   _sx_syms = _sx_syms.set(nm, [bits])
   bits == 64 ? v : smt.expr_zero_extend(v, 64 - bits)
}

fn _fresh_byte(str name) any {
   def v = smt.expr_bv_var(name, 8)
   _sx_syms = _sx_syms.set(name, [8])
   v
}

;; ---------------------------------------------------------------- memory
fn _byte_of(any v, int i) any {
   if !is_dict(v) {
      def x = int(v)
      return (x >> (8 * i)) & 255
   }
   smt.expr_extract(v, 8 * i + 7, 8 * i)
}

fn _mem_put(int addr, any b) int {
   _sx_mem = _sx_mem.set(to_str(addr), [b])
   0
}

fn _img_byte(int addr) int {
   mut i = 0
   while i < _sx_image.len {
      def ld = _sx_image[i]
      def base = int(ld[0])
      def data = ld[1]
      def off = addr - base
      if off >= 0 && off < data.len { return load8(data, off) & 255 }
      i += 1
   }
   -1
}

fn _mem_byte(int addr) any {
   def hit = _sx_mem.get(to_str(addr), nil)
   if hit != nil { return hit[0] }
   def ib = _img_byte(addr)
   if ib >= 0 { return ib }
   0
}

;; byte as a 64-bit value (int or expr)
fn _byte64(any b) any {
   if is_dict(b) { return smt.expr_zero_extend(b, 56) }
   int(b)
}

fn _mem_read(int addr, int size) any {
   mut any acc = 0
   mut i = size - 1
   while i >= 0 {
      def b = _byte64(_mem_byte(addr + i))
      acc = _binop("or", _binop("shl", acc, 8), b)
      i -= 1
   }
   acc
}

fn _mem_write(int addr, int size, any v) int {
   mut i = 0
   while i < size {
      def b = _byte_of(v, i)
      _mem_put(addr + i, b)
      i += 1
   }
   0
}

;; ---------------------------------------------------------------- solving
;; The native bit-blaster's memory grows roughly with the square of the gate count
;; (a 64-bit x*y query used 6.9 GB), so every query is priced first and refused
;; ("unknown") when it would not fit in about a gigabyte.
fn _cost(any e) int {
   if !is_dict(e) { return 0 }
   _cost_nodes += 1
   if _cost_nodes > 4000 { _cost_heavy = true return 0 }
   def k = str(e.get("kind", ""))
   def w = int(e.get("bits", 1))
   if k == "var" || k == "const" { return 0 }
   mut c = 0
   if k == "mul" {
      def l = e.get("left", dict())
      def r = e.get("right", dict())
      c = (str(l.get("kind", "")) == "const" || str(r.get("kind", "")) == "const") ? w * 3 : w * w
   } elif k == "udiv" || k == "urem" || k == "sdiv" || k == "srem" || k == "smod" {
      def r = e.get("right", dict())
      c = (str(r.get("kind", "")) == "const" && int(r.get("value", 0)) > 0 && (int(r.get("value", 0)) & (int(r.get("value", 0)) - 1)) == 0) ? 0 : 2 * w * w
   } elif k == "add" || k == "sub" || k == "and" || k == "or" || k == "xor" || k == "ite" || k == "ult" || k == "ule" || k == "ugt" || k == "uge" || k == "slt" || k == "sle" || k == "eq" {
      c = w
   }
   def ks = e.keys()
   mut i = 0
   while i < ks.len && !_cost_heavy {
      def v = e.get(ks[i], nil)
      if is_dict(v) { c += _cost(v) }
      i += 1
   }
   c
}

fn _query_cost(list cons) int {
   _cost_nodes = 0
   _cost_heavy = false
   mut total = 0
   mut i = 0
   while i < cons.len && !_cost_heavy { total += _cost(cons[i]) i += 1 }
   _cost_heavy ? 1000000 : total
}

fn _check(list cons) dict {
   if cons.len == 0 { return {"status": "sat", "model": dict()} }
   if _query_cost(cons) > 40000 { return {"status": "unknown", "model": dict()} }
   smt.sat_solver_check_qfbv(cons, 400000, true)
}

fn _model_val(dict model, str name) int {
   def v = model.get(name, 0)
   int(v)
}

fn _eval_under(any v, dict model) int {
   if !is_dict(v) { return int(v) }
   def r = smt.expr_eval(v, model)
   if is_dict(r) { return int(r.get("value", 0)) }
   int(r)
}

fn _concretize(any v) int {
   if !is_dict(v) { return int(v) }
   def r = _check(_sx_cons)
   if str(r.get("status", "")) != "sat" { _sx_fail = "unsat pointer" return 0 }
   def val = _eval_under(v, r.get("model", dict()))
   _sx_cons = _plus(_sx_cons, smt.expr_eq(v, smt.expr_bv_const(64, val)))
   val
}

;; ---------------------------------------------------------------- evaluation
fn _rd(str name) any {
   def hit = _sx_env.get(name, nil)
   if hit != nil { return hit[0] }
   ;; unset register/flag at function entry: unconstrained input
   def v = _fresh("init_" + name, 64)
   _sx_env = _sx_env.set(name, [v])
   _sx_ent = _sx_ent.set(name, [v])
   v
}

fn _wr(str name, any v) int {
   _sx_env = _sx_env.set(name, [v])
   0
}

fn _ev(any e) any {
   def t = ir._tag(e)
   if t == "c" { return _mkc(int(e[1])) }
   if t == "v" { return _rd(str(e[1])) }
   if t == "sp" { return STACK_TOP + int(e[1]) }
   if t == "u" { return _fresh("undef", 64) }
   if t == "zx" { return _zxv(int(e[1]), _ev(e[2])) }
   if t == "sx" { return _sxv(int(e[1]), _ev(e[2])) }
   if t == "op" {
      def op = str(e[1])
      def a = _ev(e[2])
      def b = _ev(e[3])
      return _binop(op, a, b)
   }
   if t == "un" {
      def op = str(e[1])
      def a = _ev(e[2])
      if op == "neg" { return _binop("sub", 0, a) }
      if op == "not" { return _binop("xor", a, -1) }
      if op == "lnot" { return _binop("eq", a, 0) }
      _sx_fail = "un " + op
      return 0
   }
   if t == "ld" && _sx_loose { return _fresh("ld", int(e[1]) * 8) }
   if t == "ld" {
      def sz = int(e[1])
      def addr = _concretize(_ev(e[2]))
      return _mem_read(addr, sz)
   }
   if t == "sel" {
      def c = _bool(e[1])
      def a = _ev(e[2])
      def b = _ev(e[3])
      if c[0] { return c[1] ? a : b }
      return smt.expr_ite(c[1], _E(a), _E(b))
   }
   if t == "callx" {
      def nm = str(e[1])
      def a = _ev(e[3])
      def b = e.len > 4 ? _ev(e[4]) : 0
      if nm == "rotl32" || nm == "rotr32" {
         def x = _zxv(32, a)
         def n = _binop("and", b, 31)
         def inv = _binop("and", _binop("sub", 32, n), 31)
         def l = nm == "rotl32" ? n : inv
         def r = nm == "rotl32" ? inv : n
         return _zxv(32, _binop("or", _binop("shl", x, l), _binop("shr", x, r)))
      }
      if nm == "bswap32" || nm == "bswap64" {
         def nb = nm == "bswap32" ? 4 : 8
         mut acc = 0
         mut bi = 0
         while bi < nb {
            def byte = _binop("and", _binop("shr", a, 8 * bi), 255)
            acc = _binop("or", acc, _binop("shl", byte, 8 * (nb - 1 - bi)))
            bi += 1
         }
         return acc
      }
      if nm == "umulh" || nm == "smulh" {
         if !is_dict(a) && !is_dict(b) {
            if int(a) >= 0 && int(b) >= 0 && int(a) < 2147483648 && int(b) < 2147483648 { return 0 }
            _sx_fail = "concrete wide multiply"
            return 0
         }
         def wa = nm == "umulh" ? smt.expr_zero_extend(_E(a), 64) : smt.expr_sign_extend(_E(a), 64)
         def wb = nm == "umulh" ? smt.expr_zero_extend(_E(b), 64) : smt.expr_sign_extend(_E(b), 64)
         return smt.expr_zero_extend(smt.expr_extract(smt.expr_mul(wa, wb), 127, 64), 0)
      }
      _sx_fail = "callx " + nm
      return 0
   }
   if t == "seg" { return 0 }
   _sx_fail = "expr " + t
   0
}

;; [is_const, bool | expr]
fn _bool(any e) list {
   def t = ir._tag(e)
   if t == "op" && _is_cmp(str(e[1])) {
      def a = _ev(e[2])
      def b = _ev(e[3])
      if !is_dict(a) && !is_dict(b) {
         def f = _fold(str(e[1]), int(a), int(b))
         if _fok { return [true, f != 0] }
      }
      return [false, _cmp_expr(str(e[1]), _E(a), _E(b))]
   }
   if t == "un" && str(e[1]) == "lnot" {
      def inner = _bool(e[2])
      if inner[0] { return [true, !inner[1]] }
      return [false, smt.expr_bool_not(inner[1])]
   }
   def v = _ev(e)
   if !is_dict(v) { return [true, int(v) != 0] }
   [false, smt.expr_ne(v, _zero())]
}

;; ---------------------------------------------------------------- library models
fn _cstring_at(int addr, int limit) str {
   mut out = ""
   mut i = 0
   while i < limit {
      def b = _mem_byte(addr + i)
      if is_dict(b) { return out + "?" }
      def c = int(b)
      if c == 0 { return out }
      out = out + chr(c)
      i += 1
   }
   out
}

;; ---- symbolic stdin: opts.stdin = N makes N unconstrained-printable bytes "stdin_i"
fn _stdin_pos() int { int(_rd_pos()) }
fn _rd_pos() int {
   def hit = _sx_mem.get("stdinpos", nil)
   if hit == nil { return 0 }
   int(str.parse_int(str(hit[0]), 10))
}
fn _stdin_left() int { _sx_stdin_n - _rd_pos() }
fn _stdin_next() any {
   def i = _rd_pos()
   def v = _fresh_byte("stdin_" + to_str(i))
   _sx_cons = _plus(_sx_cons, smt.expr_uge(v, smt.expr_bv_const(8, 32)))
   _sx_cons = _plus(_sx_cons, smt.expr_ule(v, smt.expr_bv_const(8, 126)))
   _sx_mem = _sx_mem.set("stdinpos", [to_str(i + 1)])
   v
}
;; copy up to n stdin bytes to dst; word=1 forbids whitespace (scanf %s); nul terminates
fn _stdin_fill(int dst, int n, bool nul, int word) int {
   mut k = 0
   while k < n && _stdin_left() > 0 && k < 4096 {
      def i = _rd_pos()
      def v = _stdin_next()
      if word == 1 { _sx_cons = _plus(_sx_cons, smt.expr_ugt(v, smt.expr_bv_const(8, 32))) }
      _mem_put(dst + k, v)
      k += 1
   }
   if nul { _mem_put(dst + k, 0) }
   k
}

fn _model_call(str name, list args) list {
   ;; returns [handled, retval, terminate]
   if name == "exit" || name == "_exit" || name == "abort" || name == "__stack_chk_fail" || name == "__assert_fail" {
      return [true, 0, true]
   }
   if name == "puts" {
      def s = _cstring_at(_concretize(args[0]), 256)
      _sx_out = _sx_out + s + "\n"
      return [true, _bi(s.len + 1), false]
   }
   if name == "putchar" {
      _sx_out = _sx_out + chr(int(_zxv(8, args[0])))
      return [true, args[0], false]
   }
   if name == "printf" || name == "__printf_chk" {
      def fmt_arg = name == "printf" ? args[0] : args[1]
      def s = _cstring_at(_concretize(fmt_arg), 256)
      _sx_out = _sx_out + s
      return [true, s.len, false]
   }
   if name == "read" && int(_concretize(args[0])) == 0 {
      def n = _concretize(args[2])
      def k = _stdin_fill(_concretize(args[1]), n, false, 0)
      return [true, _bi(k), false]
   }
   if name == "fgets" {
      def n = _concretize(args[1])
      def k = _stdin_fill(_concretize(args[0]), n - 1, true, 0)
      if k == 0 && _stdin_left() == 0 { return [true, 0, false] }
      return [true, args[0], false]
   }
   if name == "gets" {
      _stdin_fill(_concretize(args[0]), 4096, true, 0)
      return [true, args[0], false]
   }
   if name == "getchar" || name == "getc" || name == "fgetc" {
      if _stdin_left() == 0 { return [true, _bi(-1), false] }
      return [true, _stdin_next(), false]
   }
   if name == "scanf" || name == "__isoc99_scanf" || name == "__scanf_chk" {
      def fmt = _cstring_at(_concretize(name == "__scanf_chk" ? args[1] : args[0]), 64)
      def dst = _concretize(name == "__scanf_chk" ? args[2] : args[1])
      if str.find(fmt, "%d") >= 0 {
         ;; a 32-bit symbolic integer read from stdin
         def v = _fresh("scanf_int", 32)
         _mem_write(dst, 4, v)
         return [true, _bi(1), false]
      }
      mut lim = 4096
      def pc = str.find(fmt, "%")
      if pc >= 0 {
         mut e = pc + 1
         mut num = 0
         while e < fmt.len && load8(fmt, e) >= 48 && load8(fmt, e) <= 57 { num = num * 10 + load8(fmt, e) - 48 e += 1 }
         if num > 0 { lim = num }
      }
      def k = _stdin_fill(dst, lim, true, 1)
      return [true, _bi(k > 0 ? 1 : -1), false]
   }
   if name == "strcpy" || name == "__strcpy_chk" || name == "stpcpy" {
      def d = _concretize(args[0])
      def sp = _concretize(args[1])
      mut i = 0
      while i < 4096 {
         def b = _mem_byte(sp + i)
         _mem_put(d + i, b)
         if !is_dict(b) && int(b) == 0 { break }
         i += 1
      }
      return [true, args[0], false]
   }
   if name == "strcspn" {
      def p = _concretize(args[0])
      def rej = _cstring_at(_concretize(args[1]), 32)
      mut n = 0
      while n < 4096 {
         def b = _mem_byte(p + n)
         if is_dict(b) { n += 1 continue }
         if int(b) == 0 || str.find(rej, chr(int(b))) >= 0 { break }
         n += 1
      }
      return [true, _bi(n), false]
   }
   if name == "strlen" {
      def p = _concretize(args[0])
      mut n = 0
      while n < 512 {
         def b = _mem_byte(p + n)
         if !is_dict(b) && int(b) == 0 { break }
         n += 1
      }
      return [true, _bi(n), false]
   }
   if name == "memcmp" || name == "strncmp" || name == "bcmp" {
      def p = _concretize(args[0])
      def q = _concretize(args[1])
      def n = _concretize(args[2])
      return [true, _compare_bytes(p, q, n), false]
   }
   if name == "strcmp" {
      def p = _concretize(args[0])
      def q = _concretize(args[1])
      return [true, _compare_cstr(p, q), false]
   }
   if name == "memcpy" || name == "memmove" {
      def d = _concretize(args[0])
      def s = _concretize(args[1])
      def n = _concretize(args[2])
      mut i = 0
      while i < n && i < 4096 {
         _mem_put(d + i, _mem_byte(s + i))
         i += 1
      }
      return [true, args[0], false]
   }
   if name == "memset" {
      def d = _concretize(args[0])
      def n = _concretize(args[2])
      mut i = 0
      while i < n && i < 4096 {
         _mem_put(d + i, _byte_of(args[1], 0))
         i += 1
      }
      return [true, args[0], false]
   }
   [false, 0, false]
}

;; 0 when equal, 1 otherwise (sign of the C result is not modelled for symbolic bytes)
fn _compare_bytes(int p, int q, int n) any {
   mut eq = true
   mut conj = []
   mut i = 0
   while i < n && i < 512 {
      def a = _mem_byte(p + i)
      def b = _mem_byte(q + i)
      if !is_dict(a) && !is_dict(b) {
         if int(a) != int(b) { return int(a) - int(b) }
      } else {
         def ea = is_dict(a) ? a : smt.expr_bv_const(8, int(a))
         def eb = is_dict(b) ? b : smt.expr_bv_const(8, int(b))
         conj = append(conj, smt.expr_eq(ea, eb))
         eq = false
      }
      i += 1
   }
   if conj.len == 0 { return 0 }
   mut all = conj[0]
   mut k = 1
   while k < conj.len {
      def nx = conj[k]
      all = smt.expr_bool_and(all, nx)
      k += 1
   }
   smt.expr_ite(all, _zero(), _one())
}

fn _compare_cstr(int p, int q) any {
   mut i = 0
   mut conj = []
   while i < 512 {
      def a = _mem_byte(p + i)
      def b = _mem_byte(q + i)
      if !is_dict(a) && !is_dict(b) {
         if int(a) != int(b) { return int(a) - int(b) }
         if int(a) == 0 { break }
      } else {
         def ea = is_dict(a) ? a : smt.expr_bv_const(8, int(a))
         def eb = is_dict(b) ? b : smt.expr_bv_const(8, int(b))
         conj = append(conj, smt.expr_eq(ea, eb))
         if !is_dict(b) && int(b) == 0 { break }
         if !is_dict(a) && int(a) == 0 { break }
      }
      i += 1
   }
   if conj.len == 0 { return 0 }
   mut all = conj[0]
   mut k = 1
   while k < conj.len {
      def nx = conj[k]
      all = smt.expr_bool_and(all, nx)
      k += 1
   }
   smt.expr_ite(all, _zero(), _one())
}

;; ---------------------------------------------------------------- state save/load
fn _save(dict st) dict {
   st.set("env", _sx_env).set("mem", _sx_mem).set("cons", _sx_cons).set("nsym", [_bi(_sx_nsym)])
      .set("out", _sx_out).set("syms", _sx_syms)
}

fn _load(dict st) int {
   _sx_env = dict_clone(st.get("env", dict()))
   _sx_mem = dict_clone(st.get("mem", dict()))
   _sx_cons = st.get("cons", [])
   _sx_nsym = int(st.get("nsym", [0])[0])
   _sx_out = str(st.get("out", ""))
   _sx_syms = dict_clone(st.get("syms", dict()))
   0
}

fn _name_matches(str have, str want) bool {
   have == want || have == "sym." + want
}

fn _parse_addr(str t) int {
   if t.len > 2 && load8(t, 0) == 48 && load8(t, 1) == 120 { return str.parse_int(str._substr(t, 2, t.len), 16) }
   str.parse_int(t, 10)
}

fn _hit(list targets, str kind, int addr, str name) bool {
   mut i = 0
   while i < targets.len {
      def t = targets[i]
      if is_str(t) && str(t).len > 0 && load8(str(t), 0) >= 48 && load8(str(t), 0) <= 57 {
         ;; numeric text ("4198678" or "0x401116") is a block/function address
         if kind == "blk" && _parse_addr(str(t)) == addr { return true }
         if kind == "call" && addr != 0 && _parse_addr(str(t)) == addr { return true }
      } elif is_str(t) {
         if kind == "call" && _name_matches(name, str(t)) { return true }
         if kind == "ret" && str(t) == "ret" { return true }
         if kind == "out" && str.find(name, str(t)) >= 0 && str(t).len > 0 && str(t) != "ret" && false { return true }
      } elif kind == "blk" && int(t) == addr { return true }
      i += 1
   }
   false
}

fn _out_hit(list targets, str out) bool {
   mut i = 0
   while i < targets.len {
      def t = targets[i]
      if is_list(t) && t.len == 2 && str(t[0]) == "stdout" {
         if str.find(out, str(t[1])) >= 0 { return true }
      }
      i += 1
   }
   false
}

;; ---------------------------------------------------------------- execution
fn _fk(any addr) str { to_str(int(addr)) }

fn _cfg_of(dict ctx, str fk) any {
   ctx.get("funcs", dict()).get(fk, nil)
}

;; Execute one state until it forks, finishes or hits a target. Returns the
;; list of resulting states (each with a "status").
fn _run_state(dict ctx, dict st0) list {
   _load(st0)
   mut st = st0
   def find = ctx.get("find", [])
   def avoid = ctx.get("avoid", [])
   def limit = int(ctx.get("max_block_steps", 20000))
   def loop_bound = int(ctx.get("loop_bound", 8))
   mut fk = str(st.get("fk", ""))
   mut cfg = _cfg_of(ctx, fk)
   mut bi = str.parse_int(str(st.get("blk", "0")), 10)
   mut si = str.parse_int(str(st.get("si", "0")), 10)
   mut frames = st.get("frames", [])
   mut visits = dict_clone(st.get("visits", dict()))
   mut trace = st.get("trace", [])
   mut guard = 0
   mut steps = str.parse_int(str(st.get("steps", "0")), 10)
   if int(ctx.get("debug", 0)) > 0 { print("RUN find", find, "fk", fk, "bi", bi, "si", si, "frames", frames.len, "cons", _sx_cons.len) }
   _sx_fail = ""
   while guard < limit {
      guard += 1
      if cfg == nil { return [_finish(st, "error", "no function " + fk)] }
      def blocks = cfg["blocks"]
      def rec = blocks[bi]
      if rec == nil { return [_finish(st, "error", "empty block")] }
      def baddr = int(cfg["addrs"][bi])
      if si == 0 {
         ;; entering a block: loop bound, find/avoid by block address
         def vk = fk + ":" + to_str(bi)
         def vc = int(visits.get(vk, [0])[0]) + 1
         visits = visits.set(vk, [_bi(vc)])
         _sx_env0 = dict_clone(_sx_env)
         if vc > loop_bound { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "dead", "loop bound")] }
         trace = _plus(trace, _bi(baddr))
         if _hit(find, "blk", baddr, "") { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "found", "block")] }
         if _hit(avoid, "blk", baddr, "") { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "avoid", "block")] }
      }
      def stmts = rec[0]
      while si < stmts.len {
         def s = stmts[si]
         def k = str(s[0])
         steps += 1
         if k == "set" {
            _wr(str(s[1]), _ev(s[2]))
         } elif k == "store" {
            def sz = int(s[1])
            def addr = _concretize(_ev(s[2]))
            _mem_write(addr, sz, _ev(s[3]))
         } elif k == "call" {
            def cname = str(s[1])
            def cargs = s[3]
            mut av = []
            mut ai = 0
            while ai < cargs.len {
               def one = _ev(cargs[ai])
               av = _plus(av, one)
               ai += 1
            }
            def tgt = ir._tag(s[2]) == "c" ? int(s[2][1]) : 0
            def callee = _cfg_of(ctx, _fk(tgt))
            if _hit(find, "call", tgt, cname) { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "found", "call " + cname)] }
            if _hit(avoid, "call", tgt, cname) { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "avoid", "call " + cname)] }
            if callee != nil && frames.len < int(ctx.get("max_depth", 24)) {
               ;; inter-procedural: push a frame and enter the callee
               def fr = {"fk": fk, "blk": to_str(bi), "si": to_str(si + 1), "env": dict_clone(_sx_env), "env0": dict_clone(_sx_env0), "ret": str(s[4])}
               frames = _plus(frames, fr)
               fk = _fk(tgt)
               cfg = callee
               _sx_env = dict()
               def regs = ["rdi", "rsi", "rdx", "rcx", "r8", "r9"]
               mut ri = 0
               while ri < av.len && ri < regs.len {
                  def one = av[ri]
                  _wr(regs[ri], one)
                  ri += 1
               }
               bi = 0
               si = 0
               break
            }
            def mres = _model_call(cname, av)
            if mres[0] {
               if _out_hit(find, _sx_out) { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "found", "stdout")] }
               if _out_hit(avoid, _sx_out) { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "avoid", "stdout")] }
               if mres[2] { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "dead", "exit")] }
               _wr(str(s[4]), mres[1])
            } else {
               _wr(str(s[4]), _fresh("ret_" + (cname.len > 0 ? cname : "call"), 64))
            }
         }
         if _sx_fail.len > 0 { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "error", _sx_fail)] }
         si += 1
      }
      if si < stmts.len {
         ;; entered a callee: restart at its first block
         continue
      }
      def term = rec[1]
      def tk = str(term[0])
      if tk == "halt" { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "dead", "halt")] }
      if tk == "ret" {
         def cur_env = _sx_env
         _sx_env = _term_env()
         def rv = term.len > 1 ? _ev(term[1]) : _rd("rax")
         _sx_env = cur_env
         _wr("rax", rv)
         if frames.len == 0 {
            if _hit(find, "ret", 0, "") { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "found", "ret")] }
            ;; ["retval", n]: the path returns n for some input
            mut fi2 = 0
            while fi2 < find.len {
               def ft = find[fi2]
               if is_list(ft) && ft.len == 2 && str(ft[0]) == "retval" {
                  def want = _zxv(32, _parse_addr(str(ft[1])))
                  def eqc = _bool(["op", "eq", ["zx", 32, ["c", 0]], ["c", 0]])
                  def cexpr = _cmp_expr("eq", _E(_zxv(32, rv)), _E(want))
                  def fine = !is_dict(rv) ? (_zxv(32, rv) == want) : true
                  if fine {
                     def probe = is_dict(rv) ? _plus(_sx_cons, cexpr) : _sx_cons
                     def pst = _check(probe)
                     if str(pst.get("status", "")) == "sat" {
                        _sx_cons = probe
                        return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "found", "retval")]
                     }
                  }
               }
               fi2 += 1
            }
            return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "deadended", "ret")]
         }
         def fr = frames[frames.len - 1]
         frames = ir._pop_list(frames)
         def rtmp = str(fr["ret"])
         def saved = fr["env"]
         _sx_env = dict_clone(saved)
         _sx_env0 = dict_clone(fr["env0"])
         _wr(rtmp, rv)
         _wr("rax", rv)
         fk = str(fr["fk"])
         cfg = _cfg_of(ctx, fk)
         bi = str.parse_int(str(fr["blk"]), 10)
         si = str.parse_int(str(fr["si"]), 10)
         continue
      }
      if tk == "jmp" {
         def ni = _lookup(cfg, int(term[1]))
         if ni < 0 { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "error", "jump out of function")] }
         bi = ni
         si = 0
         continue
      }
      if tk == "br" {
         def cur_env = _sx_env
         _sx_env = _term_env()
         def c = _bool(term[1])
         _sx_env = cur_env
         if _sx_fail.len > 0 { return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "error", _sx_fail)] }
         def ti = _lookup(cfg, int(term[2]))
         def fi = _lookup(cfg, int(term[3]))
         if c[0] {
            bi = c[1] ? ti : fi
            si = 0
            continue
         }
         ;; symbolic branch: fork on satisfiable sides
         def cond_t = c[1]
         def cond_f = smt.expr_bool_not(c[1])
         def base = _sx_cons
         def rt = _check(_plus(base, cond_t))
         def rf = _check(_plus(base, cond_f))
         def sat_t = str(rt.get("status", "")) != "unsat"
         def sat_f = str(rf.get("status", "")) != "unsat"
         if int(ctx.get("debug", 0)) > 0 { print("FORK blk", bi, "ti", ti, "fi", fi, "term", term, "t", str(rt.get("status", "")), "f", str(rf.get("status", "")), "ncons", base.len) }
         def snap = _pack(st, fk, bi, si, frames, visits, trace, steps)
         mut outs = []
         if sat_t {
            _load(snap)
            _sx_cons = _plus(base, cond_t)
            def s1 = _pack(_save(snap), fk, ti, 0, frames, visits, trace, steps)
            outs = append(outs, s1)
         }
         if sat_f {
            _load(snap)
            _sx_cons = _plus(base, cond_f)
            def s2 = _pack(_save(snap), fk, fi, 0, frames, visits, trace, steps)
            outs = append(outs, s2)
         }
         if outs.len == 0 { return [_finish(snap, "unsat", "branch t=" + str(rt.get("status", "")) + " f=" + str(rf.get("status", "")) + " constraints=" + to_str(base.len))] }
         return outs
      }
      return [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "error", "terminator " + tk)]
   }
   [_finish(_pack(st, fk, bi, si, frames, visits, trace, steps), "dead", "step limit")]
}

fn _is_temp(str n) bool {
   if n.len < 2 || load8(n, 0) != 116 { return false }
   mut i = 1
   while i < n.len {
      def c = load8(n, i)
      if c < 48 || c > 57 { return false }
      i += 1
   }
   true
}

;; Terminator expressions read block-entry values (the lifter is block-local);
;; block temporaries come from the current state.
fn _term_env() dict {
   def env = dict_clone(_sx_env)
   def ks = _sx_env0.keys()
   mut i = 0
   while i < ks.len {
      def k = str(ks[i])
      if !_is_temp(k) { env.set(k, _sx_env0.get(k, [0])) }
      i += 1
   }
   env
}

fn _lookup(any cfg, int addr) int {
   def v = cfg["aidx"].get(to_str(addr), [])
   if v.len == 0 { return -1 }
   int(v[0])
}

fn _pack(dict st0, str fk, int bi, int si, list frames, dict visits, list trace, int steps) dict {
   def st = dict_clone(_save(dict_clone(st0)))
   st.set("fk", fk).set("blk", to_str(bi)).set("si", to_str(si)).set("frames", frames)
      .set("visits", visits).set("trace", trace).set("steps", to_str(steps))
}

fn _finish(dict st0, str status, str msg) dict {
   def st = dict_clone(st0)
   st.set("status", status).set("msg", msg)
}

;; ---------------------------------------------------------------- public API
;; lift one function to a semantic CFG record (nil when the lifter fails)
fn lift_function(list rows, dict names, str name) any {
   def r = ir.ir_decompile(rows, name, names, {"cfg": true})
   if !r.get("ok", false) { return nil }
   {"blocks": r["blocks"], "addrs": r["addrs"], "aidx": r["aidx"], "name": name}
}

;; spec: args = list of
;;   ["sym", bits]            symbolic integer
;;   ["buf", n]               pointer to n symbolic bytes (optional [lo, hi] range as items 2/3)
;;   ["cstr", "text"]         pointer to concrete NUL-terminated bytes
;;   ["int", n]               concrete integer
fn run(dict funcs, str entry_fk, list args, dict opts) dict {
   mut ctx = {"funcs": funcs, "find": opts.get("find", []), "avoid": opts.get("avoid", []),
      "loop_bound": opts.get("loop_bound", 8), "max_depth": opts.get("max_depth", 24),
      "max_block_steps": opts.get("max_block_steps", 20000), "debug": opts.get("debug", 0)}
   _sx_image = opts.get("image", [])
   _sx_env = dict()
   _sx_mem = dict()
   _sx_cons = []
   _sx_nsym = 0
   _sx_out = ""
   _sx_syms = dict()
   _sx_fail = ""
   def regs = ["rdi", "rsi", "rdx", "rcx", "r8", "r9"]
   mut inputs = []
   mut next_buf = BUF_BASE
   _sx_stdin_n = int(opts.get("stdin", 0))
   _sx_mem = _sx_mem.set("stdinpos", ["0"])
   if _sx_stdin_n > 0 { inputs = append(inputs, {"kind": "buf", "name": "stdin_", "len": _sx_stdin_n, "addr": 0}) }
   mut ai = 0
   while ai < args.len && ai < regs.len {
      def a = args[ai]
      def kind = str(a[0])
      if kind == "sym" {
         def bits = int(a[1])
         def nm = "arg" + to_str(ai)
         def v = smt.expr_bv_var(nm, bits)
         _sx_syms = _sx_syms.set(nm, [_bi(bits)])
         def v64 = bits == 64 ? v : smt.expr_zero_extend(v, 64 - bits)
         _wr(regs[ai], v64)
         inputs = append(inputs, {"kind": "sym", "name": nm, "bits": bits})
      } elif kind == "buf" {
         def n = int(a[1])
         def base = next_buf
         next_buf += ((n + 15) / 16 + 1) * 16 + 16
         mut bi = 0
         while bi < n {
            def nm = "arg" + to_str(ai) + "_" + to_str(bi)
            def bv = _fresh_byte(nm)
            _mem_put(base + bi, bv)
            if a.len > 3 {
               _sx_cons = _plus(_sx_cons, smt.expr_uge(bv, smt.expr_bv_const(8, int(a[2]))))
               _sx_cons = _plus(_sx_cons, smt.expr_ule(bv, smt.expr_bv_const(8, int(a[3]))))
            }
            bi += 1
         }
         if a.len > 4 && a[4] == "nul" { _mem_put(base + n, 0) }
         _wr(regs[ai], base)
         inputs = append(inputs, {"kind": "buf", "name": "arg" + to_str(ai) + "_", "len": n, "addr": base})
      } elif kind == "bytes" {
         ;; concrete byte buffer: ["bytes", [b0, b1, ...]] (values as numeric text or ints)
         def lst = a[1]
         def base = next_buf
         next_buf += lst.len + 32
         mut ci = 0
         while ci < lst.len {
            _mem_put(base + ci, _parse_addr(to_str(lst[ci])))
            ci += 1
         }
         _wr(regs[ai], base)
         inputs = append(inputs, {"kind": "bytes", "addr": base})
      } elif kind == "cstr" {
         def text = str(a[1])
         def base = next_buf
         next_buf += text.len + 32
         mut ci = 0
         while ci < text.len {
            _mem_put(base + ci, load8(text, ci) & 255)
            ci += 1
         }
         _mem_put(base + text.len, 0)
         _wr(regs[ai], base)
         inputs = append(inputs, {"kind": "cstr", "addr": base})
      } else {
         _wr(regs[ai], int(a[1]))
         inputs = append(inputs, {"kind": "int", "value": int(a[1])})
      }
      ai += 1
   }
   ;; stack pointer and a sentinel return address
   _wr("rsp", STACK_TOP)
   _wr("rbp", STACK_TOP)
   mut start = {"fk": entry_fk, "blk": "0", "si": "0", "frames": [], "visits": dict(), "trace": [], "steps": "0", "status": "active"}
   start = _save(start).set("fk", entry_fk)
   mut active = [start]
   mut found = []
   mut avoided = []
   mut dead = []
   mut errored = []
   mut unsat = []
   def max_states = int(opts.get("max_states", 256))
   def max_iter = int(opts.get("max_iterations", 4000))
   mut iter = 0
   while active.len > 0 && iter < max_iter {
      iter += 1
      ;; depth-first: take the newest state
      def cur = active[active.len - 1]
      active = ir._pop_list(active)
      def res = _run_state(ctx, cur)
      mut ri = 0
      while ri < res.len {
         def r = res[ri]
         def stt = str(r.get("status", "active"))
         if int(opts.get("debug", 0)) > 0 { print("RES", stt, str(r.get("msg", "")), "blk", r.get("blk", []), "si", r.get("si", []), "fk", r.get("fk", "")) }
         if stt == "active" {
            if active.len < max_states { active = append(active, r) }
         } elif stt == "found" { found = append(found, r) }
         elif stt == "avoid" { avoided = append(avoided, r) }
         elif stt == "deadended" { dead = append(dead, r) }
         elif stt == "unsat" { unsat = append(unsat, r) }
         elif stt == "error" { errored = append(errored, r) }
         else { dead = append(dead, r) }
         ri += 1
      }
      if found.len >= int(opts.get("find_limit", 1)) && int(opts.get("find_limit", 1)) > 0 { break }
   }
   ;; solve found states
   mut solutions = []
   mut fi = 0
   while fi < found.len {
      def fs = found[fi]
      def r = _check(fs.get("cons", []))
      if int(opts.get("debug", 0)) > 0 { print("SOLVE", str(r.get("status", "")), "cost", _query_cost(fs.get("cons", [])), "cons", fs.get("cons", []).len, "r", r) }
      if str(r.get("status", "")) == "sat" {
         solutions = append(solutions, _solution(fs, inputs, r.get("model", dict())))
      } elif str(r.get("status", "")) == "unknown" {
         ;; path reached but the constraints are too large to solve within the memory budget
         solutions = append(solutions, _solution(fs, inputs, dict()).set("unsolved", true))
      }
      fi += 1
   }
   {"ok": true, "found": solutions, "found_states": found.len, "avoided": avoided.len, "deadended": dead.len,
      "errored": errored.len, "unsat": unsat.len, "iterations": iter, "active": active.len,
      "errors": _error_msgs(errored), "dead_reasons": _error_msgs(dead), "dead_traces": _traces(dead), "unsat_reasons": _error_msgs(unsat)}
}

fn _first_unsat(list cons) int {
   mut pre = []
   mut i = 0
   while i < cons.len {
      def one = cons[i]
      pre = append(pre, one)
      if str(_check(pre).get("status", "")) != "sat" { return i }
      i += 1
   }
   -1
}

fn _traces(list sts) list {
   mut out = []
   mut i = 0
   while i < sts.len && i < 8 {
      out = append(out, sts[i].get("trace", []))
      i += 1
   }
   out
}

fn _error_msgs(list errored) list {
   mut out = []
   mut i = 0
   while i < errored.len && i < 8 {
      def m = str(errored[i].get("msg", ""))
      out = append(out, m)
      i += 1
   }
   out
}

fn _solution(dict st, list inputs, dict model) dict {
   mut vals = dict()
   mut bufs = []
   mut ii = 0
   while ii < inputs.len {
      def inp = inputs[ii]
      def kind = str(inp.get("kind", ""))
      if kind == "sym" { vals = vals.set(str(inp.get("name", "")), [_model_val(model, str(inp.get("name", "")))]) }
      elif kind == "buf" {
         def n = int(inp.get("len", 0))
         mut text = ""
         mut raw = []
         mut bi = 0
         while bi < n {
            def nm = str(inp.get("name", "")) + to_str(bi)
            def bv = int(model.get(nm, 0)) & 255
            raw = append(raw, bv)
            text = text + (bv >= 32 && bv < 127 ? chr(bv) : ".")
            bi += 1
         }
         bufs = append(bufs, {"name": str(inp.get("name", "")), "bytes": raw, "text": text})
      }
      ii += 1
   }
   {"values": vals, "buffers": bufs, "stdout": str(st.get("out", "")), "trace": st.get("trace", []),
      "reason": str(st.get("msg", "")), "model": model}
}


;; ---------------------------------------------------------------- SMT branch proofs
;; Every conditional branch is evaluated over fresh symbolic inputs (loads are
;; unconstrained, so the result is sound for any memory contents). A branch whose
;; condition or its negation is UNSAT is an opaque predicate: returns
;; {block_addr: [1|0]} for the side that is always taken.
;; Bit-blasting a variable multiply/divide costs memory quadratic in the width
;; (a 64-bit x*y needs ~7 GB in the native solver), so such conditions are not sent.
fn _walk_cost(any e) int {
   if !is_dict(e) { return 0 }
   _cost_nodes += 1
   if _cost_nodes > 3000 { _cost_heavy = true return 0 }
   def k = str(e.get("kind", ""))
   def w = int(e.get("bits", 0))
   if k == "mul" || k == "udiv" || k == "urem" || k == "sdiv" || k == "srem" || k == "smod" {
      def l = e.get("left", dict())
      def r = e.get("right", dict())
      if str(l.get("kind", "")) != "const" && str(r.get("kind", "")) != "const" && w > (k == "mul" ? 40 : 24) { _cost_heavy = true }
      if (k != "mul") && str(r.get("kind", "")) != "const" && w > 24 { _cost_heavy = true }
   }
   def ks = e.keys()
   mut i = 0
   while i < ks.len && !_cost_heavy {
      def v = e.get(ks[i], nil)
      if is_dict(v) { _walk_cost(v) }
      i += 1
   }
   0
}

fn _too_heavy(any e) bool {
   _cost_nodes = 0
   _cost_heavy = false
   _walk_cost(e)
   _cost_heavy
}

fn _exec_block_for_proof(any rec) any {
   _sx_env = dict()
   _sx_ent = dict()
   _sx_cons = []
   _sx_fail = ""
   def stmts = rec[0]
   mut si = 0
   mut assigned = []
   while si < stmts.len {
      def st = stmts[si]
      def k = str(st[0])
      if k == "set" { _wr(str(st[1]), _ev(st[2])) assigned = _plus(assigned, str(st[1])) }
      elif k == "call" { _wr("rax", _fresh("ret", 64)) if st.len > 4 && st[4] != nil && str(st[4]).len > 0 { _wr(str(st[4]), _fresh("ret", 64)) } }
      si += 1
   }
   ;; the terminator reads block-entry values of non-temporaries
   mut ai = 0
   while ai < assigned.len {
      def an = str(assigned[ai])
      if !_is_temp(an) {
         def ev = _sx_ent.get(an, nil)
         if ev == nil { _sx_env = _sx_env.set(an, [_fresh("init_" + an, 64)]) } else { _sx_env = _sx_env.set(an, ev) }
      }
      ai += 1
   }
   _bool(rec[1][1])
}

;; Sampling first: a branch that goes both ways on any concrete input is not an
;; opaque predicate, which settles almost every branch without touching the solver.
;; Only a branch that always agreed is proven, and only the opposite side is checked.
fn prove_branches(any cfg) dict {
   mut out = dict()
   if cfg == nil { return out }
   def blocks = cfg["blocks"]
   def addrs = cfg["addrs"]
   mut i = 0
   _sx_loose = true
   while i < blocks.len {
      def rec = blocks[i]
      if rec != nil && str(rec[1][0]) == "br" {
         mut seen_t = false
         mut seen_f = false
         mut unknown = false
         mut s = 1
         while s <= 14 && !unknown && !(seen_t && seen_f) {
            _sx_rand = s
            def c = _exec_block_for_proof(rec)
            if _sx_fail.len > 0 || !c[0] { unknown = true }
            elif c[1] { seen_t = true } else { seen_f = true }
            s += 1
         }
         _sx_rand = 0
         if !unknown && !(seen_t && seen_f) {
            def key = to_str(int(addrs[i]))
            def c = _exec_block_for_proof(rec)
            if _sx_fail.len == 0 {
               if c[0] { out = out.set(key, [c[1] ? 1 : 0]) }
               else {
                  ;; all samples took one side: prove the other side impossible
                  def other = seen_t ? smt.expr_bool_not(c[1]) : c[1]
                  def r = _too_heavy(other) ? {"status": "skipped"} : smt.sat_solver_check_qfbv([other], 20000, true)
                  if str(r.get("status", "")) == "unsat" { out = out.set(key, [seen_t ? 1 : 0]) }
               }
            }
         }
      }
      i += 1
   }
   _sx_loose = false
   _sx_rand = 0
   _sx_fail = ""
   ;; release solver-side state so nothing accumulates across functions
   _sx_env = dict()
   _sx_ent = dict()
   _sx_env0 = dict()
   _sx_cons = []
   _sx_syms = dict()
   _sx_nsym = 0
   out
}
