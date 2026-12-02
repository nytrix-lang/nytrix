;; Keywords: arb ball interval rigorous real arithmetic transcendental
;; Rigorous real ball arithmetic in pure Ny (no FLINT/MPFR).
;;
;; An arb is [mid, mexp, rad, rexp] and encloses every real in
;;   [(mid - rad') * 2^mexp, ...] i.e. |x - mid*2^mexp| <= rad*2^rexp.
;; mid is a signed BigInt rounded to at most `prec` bits, rad a small
;; non-negative BigInt. rad < 0 marks an indeterminate (unbounded) ball.
;; Every operation takes a binary precision `prec` and returns a ball that
;; is guaranteed to contain the exact result; radii only ever round up.
;;
;; Transcendentals evaluate the midpoint in guarded fixed point with a
;; conservative ulp error bound, then add Lipschitz * input radius.
;; References:
;; - core.math.big
;; - https://arblib.org/
module core.math.arb(arb_zero, arb_one, arb_indeterminate, arb_set_si, arb_set_bigint, arb_set_str,
   arb_set_mul_2exp, arb_is_finite, arb_is_exact, arb_is_zero, arb_contains_zero, arb_sign,
   arb_neg, arb_abs, arb_add, arb_sub, arb_mul, arb_div, arb_sqrt, arb_inv, arb_pow_ui,
   arb_exp, arb_log, arb_sin, arb_cos, arb_tan, arb_atan, arb_asin, arb_acos,
   arb_const_pi, arb_const_e, arb_const_log2, arb_overlaps, arb_contains, arb_contains_bigint,
   arb_accuracy_bits, arb_to_str, arb_mid_to_str, arb_get_mid_f64, arb_rad_f64, arb_union,
   arb_lt, arb_gt, arb_floor_bigint, arb_atan2, arb_sinh, arb_cosh, arb_tanh, arb_hypot, arb_mul_si, arb_div_si, arb_add_si, arb_mul_2exp_si, arb_set_f64, arb_bits_mid, arb_trunc_bigint, arb_ldexp_exact, arb_cmp_mid, arb_rad_ball, arb_ub, arb_lb_abs, arb_add_err, arb_intersect, arb_from_ends, arb_lo_hi)
use core
use core.math.big

fn _z(any n) any { bigint_from_int(n) }

fn _sg(any x) int { bigint_cmp(x, _z(0)) }

fn _bl(any x) int { bigint_bit_length(x) }

fn _shl(any x, int k) any {
   if k >= 0 { return bigint_lshift(x, k) }
   bigint_rshift(x, 0 - k)
}

fn _shr_ceil(any x, int k) any {
   ;; ceil(x / 2^k) for x >= 0
   if k <= 0 { return bigint_lshift(x, 0 - k) }
   bigint_rshift(bigint_add(x, bigint_sub(bigint_lshift(_z(1), k), _z(1))), k)
}

fn _cmax(int a, int b) int { if a > b { return a } b }

fn _cmin(int a, int b) int { if a < b { return a } b }

;; ---- radius helpers: rad pairs are [r, e] with r >= 0 -----------------------
fn _rnorm(any r, int e) list {
   def b = _bl(r)
   if b > 30 {
      def k = b - 30
      return [_shr_ceil(r, k), e + k]
   }
   if _sg(r) == 0 { return [_z(0), 0] }
   [r, e]
}

fn _radd(any r1, int e1, any r2, int e2) list {
   if _sg(r1) == 0 { return _rnorm(r2, e2) }
   if _sg(r2) == 0 { return _rnorm(r1, e1) }
   def e = _cmin(e1, e2)
   _rnorm(bigint_add(_shl(r1, e1 - e), _shl(r2, e2 - e)), e)
}

;; ---- constructors ------------------------------------------------------------
fn arb_zero() list { [_z(0), 0, _z(0), 0] }

fn arb_one() list { [_z(1), 0, _z(0), 0] }

fn arb_indeterminate() list { [_z(0), 0, _z(-1), 0] }

fn arb_set_si(int n) list { [_z(n), 0, _z(0), 0] }

fn arb_set_bigint(any n) list { [bigint(n), 0, _z(0), 0] }

fn arb_is_finite(list x) bool { _sg(x.get(2)) >= 0 }

fn arb_is_exact(list x) bool { _sg(x.get(2)) == 0 }

fn arb_is_zero(list x) bool { _sg(x.get(0)) == 0 && _sg(x.get(2)) == 0 }

;; Round mid to `prec` bits (toward zero) and charge the error to rad.
fn _mk(any m, int me, any r, int re, int prec) list {
   if _sg(r) < 0 { return arb_indeterminate() }
   def b = _bl(m)
   if b > prec {
      def k = b - prec
      def nm = bigint_rshift(m, k)
      def rr = _radd(r, re, _z(1), me + k)
      return [nm, me + k, rr.get(0), rr.get(1)]
   }
   def rn = _rnorm(r, re)
   [m, me, rn.get(0), rn.get(1)]
}

fn arb_set_mul_2exp(list x, int k) list { [x.get(0), x.get(1) + k, x.get(2), x.get(3) + k] }

fn arb_neg(list x) list { [bigint_neg(x.get(0)), x.get(1), x.get(2), x.get(3)] }

fn arb_abs(list x) list {
   if _sg(x.get(0)) < 0 { return arb_neg(x) }
   x
}

;; Upper bound of the radius as (value >= 0, exp) is just the rad pair.
;; Lower bound for |x|: returns [l, e] with |x| >= l*2^e (l may be 0).
fn _lower_abs(list x) list {
   def m = bigint_abs(x.get(0))
   def me = x.get(1)
   def e = _cmin(me, x.get(3))
   def d = bigint_sub(_shl(m, me - e), _shl(x.get(2), x.get(3) - e))
   if _sg(d) <= 0 { return [_z(0), e] }
   [d, e]
}

fn arb_contains_zero(list x) bool {
   if !arb_is_finite(x) { return true }
   def l = _lower_abs(x)
   _sg(l.get(0)) == 0
}

;; -1 / 0 / 1 when the sign is certain, 0 when the ball contains zero.
fn arb_sign(list x) int {
   if arb_contains_zero(x) { return 0 }
   _sg(x.get(0))
}

;; ---- field operations --------------------------------------------------------
fn arb_add(list a, list b, int prec) list {
   if !arb_is_finite(a) || !arb_is_finite(b) { return arb_indeterminate() }
   def e = _cmin(a.get(1), b.get(1))
   def m = bigint_add(_shl(a.get(0), a.get(1) - e), _shl(b.get(0), b.get(1) - e))
   def r = _radd(a.get(2), a.get(3), b.get(2), b.get(3))
   _mk(m, e, r.get(0), r.get(1), prec)
}

fn arb_sub(list a, list b, int prec) list { arb_add(a, arb_neg(b), prec) }

fn arb_mul(list a, list b, int prec) list {
   if !arb_is_finite(a) || !arb_is_finite(b) { return arb_indeterminate() }
   def am = bigint_abs(a.get(0))
   def bm = bigint_abs(b.get(0))
   def m = bigint_mul(a.get(0), b.get(0))
   def me = a.get(1) + b.get(1)
   ;; rad = |am|*rb + |bm|*ra + ra*rb with exponents (ae+rbe), (be+rae), (rae+rbe)
   def t1 = _rnorm(bigint_mul(am, b.get(2)), a.get(1) + b.get(3))
   def t2 = _rnorm(bigint_mul(bm, a.get(2)), b.get(1) + a.get(3))
   def t3 = _rnorm(bigint_mul(a.get(2), b.get(2)), a.get(3) + b.get(3))
   def s = _radd(t1.get(0), t1.get(1), t2.get(0), t2.get(1))
   def r = _radd(s.get(0), s.get(1), t3.get(0), t3.get(1))
   _mk(m, me, r.get(0), r.get(1), prec)
}

;; ceil(a*2^ae / (b*2^be)) as a rad pair, a >= 0, b > 0.
fn _rdiv_up(any a, int ae, any b, int be) list {
   if _sg(a) == 0 { return [_z(0), 0] }
   def s = 40 + _cmax(0, _bl(b) - _bl(a))
   def q = bigint_div(bigint_add(bigint_lshift(a, s), bigint_sub(b, _z(1))), b)
   _rnorm(q, ae - be - s)
}

fn arb_div(list a, list b, int prec) list {
   if !arb_is_finite(a) || !arb_is_finite(b) { return arb_indeterminate() }
   if arb_contains_zero(b) { return arb_indeterminate() }
   def bm = bigint_abs(b.get(0))
   def neg = _sg(a.get(0)) * _sg(b.get(0))
   def s = prec + _bl(bm) - _bl(a.get(0)) + 4
   def sh = _cmax(s, 0)
   def am = bigint_abs(a.get(0))
   def q = bigint_div(bigint_lshift(am, sh), bm)
   def qe = a.get(1) - b.get(1) - sh
   ;; error: |x/y - am/bm| <= (xr*bm + am*yr) / (bm*(bm - yr)), plus 1 ulp from q
   def lo = _lower_abs(b)
   def t1 = _rnorm(bigint_mul(a.get(2), bm), a.get(3) + b.get(1))
   def t2 = _rnorm(bigint_mul(am, b.get(2)), a.get(1) + b.get(3))
   def num = _radd(t1.get(0), t1.get(1), t2.get(0), t2.get(1))
   def den_r = _rnorm(bigint_mul(bm, lo.get(0)), b.get(1) + lo.get(1))
   def pe = _rdiv_up(num.get(0), num.get(1), den_r.get(0), den_r.get(1))
   def rr = _radd(pe.get(0), pe.get(1), _z(1), qe)
   mut qq = q
   if neg < 0 { qq = bigint_neg(q) }
   _mk(qq, qe, rr.get(0), rr.get(1), prec)
}

fn arb_inv(list a, int prec) list { arb_div(arb_one(), a, prec) }

fn arb_sqrt(list a, int prec) list {
   if !arb_is_finite(a) { return arb_indeterminate() }
   def am = a.get(0)
   if _sg(am) < 0 && arb_sign(a) < 0 { return arb_indeterminate() }
   if arb_contains_zero(a) {
      ;; enclose [0, sqrt(upper)]: sqrt(u) <= isqrt(u)+1
      def up = arb_add(arb_abs(a), [_z(0), a.get(3), a.get(2), a.get(3)], prec)
      def um = bigint_add(bigint_abs(up.get(0)), _shl(up.get(2), up.get(3) - up.get(1)))
      mut ue = up.get(1)
      mut um2 = um
      if ue % 2 != 0 { um2 = bigint_lshift(um2, 1)  ue = ue - 1 }
      def sq = bigint_add(bigint_nth_root(um2, 2), _z(1))
      def half = bigint_rshift(bigint_add(sq, _z(1)), 1)
      return _mk(half, ue / 2, half, ue / 2, prec)
   }
   ;; positive ball: mid >= rad guaranteed
   mut me = a.get(1)
   mut m = bigint_abs(am)
   def sh0 = 2 * prec + 4 - _bl(m)
   mut sh = _cmax(sh0, 0)
   if (me - sh) % 2 != 0 { sh = sh + 1 }
   m = bigint_lshift(m, sh)
   me = me - sh
   def s = bigint_nth_root(m, 2)
   def se = me / 2
   ;; |sqrt(x)-sqrt(xm)| <= xr / sqrt(xm); sqrt(xm) >= s*2^se
   def pe = _rdiv_up(a.get(2), a.get(3), s, se)
   def rr = _radd(pe.get(0), pe.get(1), _z(1), se)
   _mk(s, se, rr.get(0), rr.get(1), prec)
}

fn arb_pow_ui(list a, int n, int prec) list {
   mut res = arb_one()
   mut base = a
   mut k = n
   while k > 0 {
      if k % 2 == 1 { res = arb_mul(res, base, prec + 8) }
      k = k / 2
      if k > 0 { base = arb_mul(base, base, prec + 8) }
   }
   _mk(res.get(0), res.get(1), res.get(2), res.get(3), prec)
}

;; ---- comparison / inspection -------------------------------------------------
;; endpoints at a common exponent: [lo, hi, e]
fn _ends(list x) list {
   def e = _cmin(x.get(1), x.get(3))
   def m = _shl(x.get(0), x.get(1) - e)
   def r = _shl(x.get(2), x.get(3) - e)
   [bigint_sub(m, r), bigint_add(m, r), e]
}

fn arb_overlaps(list a, list b) bool {
   if !arb_is_finite(a) || !arb_is_finite(b) { return true }
   def ea = _ends(a)
   def eb = _ends(b)
   def e = _cmin(ea.get(2), eb.get(2))
   def alo = _shl(ea.get(0), ea.get(2) - e)
   def ahi = _shl(ea.get(1), ea.get(2) - e)
   def blo = _shl(eb.get(0), eb.get(2) - e)
   def bhi = _shl(eb.get(1), eb.get(2) - e)
   if bigint_cmp(ahi, blo) < 0 { return false }
   if bigint_cmp(bhi, alo) < 0 { return false }
   true
}

;; true iff every point of b lies inside a
fn arb_contains(list a, list b) bool {
   if !arb_is_finite(a) { return true }
   if !arb_is_finite(b) { return false }
   def ea = _ends(a)
   def eb = _ends(b)
   def e = _cmin(ea.get(2), eb.get(2))
   def alo = _shl(ea.get(0), ea.get(2) - e)
   def ahi = _shl(ea.get(1), ea.get(2) - e)
   def blo = _shl(eb.get(0), eb.get(2) - e)
   def bhi = _shl(eb.get(1), eb.get(2) - e)
   bigint_cmp(alo, blo) <= 0 && bigint_cmp(bhi, ahi) <= 0
}

fn arb_contains_bigint(list a, any n) bool { arb_contains(a, arb_set_bigint(n)) }

fn arb_union(list a, list b, int prec) list {
   if !arb_is_finite(a) || !arb_is_finite(b) { return arb_indeterminate() }
   def ea = _ends(a)
   def eb = _ends(b)
   def e = _cmin(ea.get(2), eb.get(2))
   def lo = _shl(ea.get(0), ea.get(2) - e)
   def hi = _shl(ea.get(1), ea.get(2) - e)
   def lo2 = _shl(eb.get(0), eb.get(2) - e)
   def hi2 = _shl(eb.get(1), eb.get(2) - e)
   mut l = lo
   if bigint_cmp(lo2, l) < 0 { l = lo2 }
   mut h = hi
   if bigint_cmp(hi2, h) > 0 { h = hi2 }
   def sum = bigint_add(l, h)
   ;; mid = (l+h)/2 at exponent e-1, rad = (h-l)/2 at exponent e-1 (exact)
   _mk(sum, e - 1, bigint_sub(h, l), e - 1, prec)
}

fn arb_lt(list a, list b) bool {
   if !arb_is_finite(a) || !arb_is_finite(b) { return false }
   def ea = _ends(a)
   def eb = _ends(b)
   def e = _cmin(ea.get(2), eb.get(2))
   bigint_cmp(_shl(ea.get(1), ea.get(2) - e), _shl(eb.get(0), eb.get(2) - e)) < 0
}

fn arb_gt(list a, list b) bool { arb_lt(b, a) }

;; floor of the ball's midpoint-agnostic value when all points share it, else null
fn arb_floor_bigint(list a) any {
   if !arb_is_finite(a) { return 0 }
   def ea = _ends(a)
   def lo = _fl_shift(ea.get(0), ea.get(2))
   def hi = _fl_shift(ea.get(1), ea.get(2))
   if bigint_cmp(lo, hi) == 0 { return lo }
   0
}

fn _fl_shift(any v, int e) any {
   if e >= 0 { return bigint_lshift(v, e) }
   def k = 0 - e
   if _sg(v) >= 0 { return bigint_rshift(v, k) }
   bigint_neg(_shr_ceil(bigint_neg(v), k))
}

;; Bits of relative accuracy (large when exact).
fn arb_accuracy_bits(list x) int {
   if !arb_is_finite(x) { return -1000000 }
   if _sg(x.get(2)) == 0 { return 1000000 }
   if _sg(x.get(0)) == 0 { return -1000000 }
   (_bl(x.get(0)) + x.get(1)) - (_bl(x.get(2)) + x.get(3))
}

fn arb_get_mid_f64(list x) f64 {
   def b = _bl(x.get(0))
   if b == 0 { return 0.0 }
   def k = _cmax(b - 60, 0)
   def top = bigint_to_int(bigint_rshift(x.get(0), k))
   mut f = 0.0 + top
   mut e = x.get(1) + k
   while e > 0 { f = f * 2.0  e = e - 1 }
   while e < 0 { f = f * 0.5  e = e + 1 }
   f
}

fn arb_rad_f64(list x) f64 {
   if !arb_is_finite(x) { return 1.0e300 }
   mut f = 0.0 + bigint_to_int(x.get(2))
   mut e = x.get(3)
   while e > 0 { f = f * 2.0  e = e - 1 }
   while e < 0 { f = f * 0.5  e = e + 1 }
   f
}

;; ---- decimal I/O -------------------------------------------------------------
fn _pow10(int n) any { bigint_pow(_z(10), _z(n)) }

;; mid * 10^d * 2^e truncated toward zero, as a signed BigInt
fn _scaled_dec(any m, int e, int d) any {
   def p = bigint_mul(bigint_abs(m), _pow10(d))
   mut r = p
   if e >= 0 { r = bigint_lshift(p, e) } else { r = bigint_rshift(p, 0 - e) }
   if _sg(m) < 0 { return bigint_neg(r) }
   r
}

fn _fmt_fixed(any n, int d) str {
   mut neg = false
   mut s = bigint_to_str(bigint_abs(n))
   if _sg(n) < 0 { neg = true }
   while s.len <= d { s = "0" + s }
   def ip = slice(s, 0, s.len - d)
   def fp = slice(s, s.len - d, s.len)
   mut out = ip
   if d > 0 { out = out + "." + fp }
   if neg { out = "-" + out }
   out
}

fn arb_mid_to_str(list x, int digits) str {
   _fmt_fixed(_scaled_dec(x.get(0), x.get(1), digits), digits)
}

fn arb_to_str(list x, int digits) str {
   if !arb_is_finite(x) { return "[+/- inf]" }
   def m = arb_mid_to_str(x, digits)
   if _sg(x.get(2)) == 0 { return m }
   ;; radius rounded up at `digits` decimals
   def p = bigint_mul(x.get(2), _pow10(digits))
   mut r = p
   if x.get(3) >= 0 { r = bigint_lshift(p, x.get(3)) } else { r = _shr_ceil(p, 0 - x.get(3)) }
   m + " +/- " + _fmt_fixed(r, digits)
}

;; "[-]ddd[.ddd][e[-+]nn]" as an exact (or correctly enclosed) ball.
fn arb_set_str(str s, int prec) list {
   mut neg = false
   mut i = 0
   mut digs = ""
   mut fd = 0
   mut seen_dot = false
   mut ex = 0
   def n = s.len
   if n > 0 && slice(s, 0, 1) == "-" { neg = true  i = 1 }
   if n > i && slice(s, i, i + 1) == "+" { i = i + 1 }
   while i < n {
      def c = slice(s, i, i + 1)
      if c == "." { seen_dot = true }
      else if c == "e" || c == "E" {
         ex = atoi(slice(s, i + 1, n))
         i = n
      } else {
         digs = digs + c
         if seen_dot { fd = fd + 1 }
      }
      i = i + 1
   }
   if digs.len == 0 { return arb_indeterminate() }
   mut m = bigint_from_str(digs)
   if neg { m = bigint_neg(m) }
   def sc = ex - fd
   def mm = arb_set_bigint(m)
   if sc >= 0 { return arb_mul(mm, arb_set_bigint(_pow10(sc)), prec) }
   arb_div(mm, arb_set_bigint(_pow10(0 - sc)), prec)
}

;; ---- fixed-point kernels -----------------------------------------------------
;; Values are BigInts at scale 2^w. Kernels return [value, err_ulps].
fn _fx_one(int w) any { bigint_lshift(_z(1), w) }

fn _fx_mul(any a, any b, int w) any { bigint_rshift(bigint_mul(a, b), w) }

fn _isqrt_int(int w) int {
   mut k = 1
   while k * k < w { k = k + 1 }
   k
}

;; atan(1/n) * 2^w via alternating series; error <= 2N+3 ulps. Returns [v, err].
fn _fx_atan_inv(int n, int w) list {
   def nn = _z(n * n)
   mut term = bigint_div(_fx_one(w), _z(n))
   mut sum = term
   mut i = 1
   mut sgn = -1
   while _sg(term) != 0 {
      term = bigint_div(term, nn)
      def t = bigint_div(term, _z(2 * i + 1))
      if sgn < 0 { sum = bigint_sub(sum, t) } else { sum = bigint_add(sum, t) }
      sgn = 0 - sgn
      i = i + 1
   }
   [sum, _z(3 * i + 3)]
}

;; pi * 2^w with error bound in ulps: 16 atan(1/5) - 4 atan(1/239)
fn _fx_pi(int w) list {
   def g = 16
   def wp = w + g
   def a = _fx_atan_inv(5, wp)
   def b = _fx_atan_inv(239, wp)
   def v = bigint_sub(bigint_mul(a.get(0), _z(16)), bigint_mul(b.get(0), _z(4)))
   def e = bigint_add(bigint_mul(a.get(1), _z(16)), bigint_mul(b.get(1), _z(4)))
   [bigint_rshift(v, g), bigint_add(bigint_rshift(e, g), _z(2))]
}

;; exp(x) with |x| = |xf| / 2^w. Returns [value, err_ulps] at scale w.
fn _fx_exp(any xf, int w) list {
   def ib = _bl(xf) - w
   def k = _cmax(0, ib) + _isqrt_int(w) + 1
   def mb = (ib > 0) ? ((1 << ib) * 3 / 2 + 2) : 0
   def g = k + 2 * _bl(_z(w)) + mb + 20
   def wp = w + g
   def xs = bigint_lshift(xf, g)
   def t = bigint_rshift(xs, k)
   def one = _fx_one(wp)
   mut sum = one
   mut term = one
   mut i = 1
   while true {
      term = bigint_div(_fx_mul(term, t, wp), _z(i))
      if _sg(term) == 0 { break }
      sum = bigint_add(sum, term)
      i = i + 1
   }
   def e0 = 3 * i + 10
   mut j = 0
   while j < k {
      sum = _fx_mul(sum, sum, wp)
      j = j + 1
   }
   def err = bigint_lshift(_z(e0), k + mb + 2)
   [bigint_rshift(sum, g), bigint_add(bigint_rshift(err, g), _z(2))]
}

;; sin and cos of xf/2^w, any sign. Returns [s, c, err_ulps].
fn _fx_sincos(any xf, int w) list {
   def ib = _cmax(0, _bl(xf) - w)
   def g = ib + 2 * _bl(_z(w)) + 24
   def wp = w + g
   def pw = _fx_pi(wp + 4)
   def hp = bigint_rshift(bigint_rshift(pw.get(0), 4), 1)
   def perr = bigint_add(bigint_rshift(pw.get(1), 4), _z(2))
   def xs = bigint_lshift(bigint_abs(xf), g)
   ;; q = round(x / (pi/2))
   def q = bigint_div(bigint_add(xs, bigint_rshift(hp, 1)), hp)
   def r = bigint_sub(xs, bigint_mul(q, hp))
   def rerr = bigint_mul(bigint_add(q, _z(1)), perr)
   ;; Taylor for sin r and cos r, |r| <= pi/4 + eps
   def r2 = _fx_mul(r, r, wp)
   mut s = r
   mut c = _fx_one(wp)
   mut ts = r
   mut tc = _fx_one(wp)
   mut i = 1
   while _sg(ts) != 0 || _sg(tc) != 0 {
      tc = bigint_neg(bigint_div(_fx_mul(tc, r2, wp), _z((2 * i - 1) * (2 * i))))
      ts = bigint_neg(bigint_div(_fx_mul(ts, r2, wp), _z((2 * i) * (2 * i + 1))))
      c = bigint_add(c, tc)
      s = bigint_add(s, ts)
      i = i + 1
   }
   def e0 = bigint_add(_z(6 * i + 12), bigint_mul(rerr, _z(2)))
   def qm = bigint_to_int(bigint_mod(q, _z(4)))
   mut rs = s
   mut rc = c
   if qm == 1 { rs = c  rc = bigint_neg(s) }
   if qm == 2 { rs = bigint_neg(s)  rc = bigint_neg(c) }
   if qm == 3 { rs = bigint_neg(c)  rc = s }
   if _sg(xf) < 0 { rs = bigint_neg(rs) }
   def e1 = bigint_add(bigint_rshift(e0, g), _z(2))
   [bigint_rshift(rs, g), bigint_rshift(rc, g), e1]
}

;; ln(2) * 2^w  with error bound: 2 atanh(1/3)
fn _fx_log2(int w) list {
   def g = 16
   def wp = w + g
   def z = bigint_div(_fx_one(wp), _z(3))
   def z2 = bigint_div(z, _z(3))
   mut sum = z
   mut term = z
   mut i = 1
   while true {
      term = bigint_div(term, _z(9))
      if _sg(term) == 0 { break }
      sum = bigint_add(sum, bigint_div(term, _z(2 * i + 1)))
      i = i + 1
   }
   [bigint_rshift(bigint_mul(sum, _z(2)), g), bigint_add(bigint_rshift(_z(6 * i + 12), g), _z(2))]
}

;; ln(y) for fixed y in about [0.7, 1.5] via 2 atanh((y-1)/(y+1)); returns [v, err] at scale wp
fn _fx_log_near1(any y, int wp) list {
   def one = _fx_one(wp)
   def num = bigint_lshift(bigint_sub(y, one), wp)
   def z = bigint_div(bigint_abs(num), bigint_add(y, one))
   def z2 = _fx_mul(z, z, wp)
   mut sum = z
   mut term = z
   mut i = 1
   while true {
      term = _fx_mul(term, z2, wp)
      if _sg(term) == 0 { break }
      sum = bigint_add(sum, bigint_div(term, _z(2 * i + 1)))
      i = i + 1
   }
   mut v = bigint_mul(sum, _z(2))
   if _sg(num) < 0 { v = bigint_neg(v) }
   [v, _z(6 * i + 12)]
}

;; atan(xf/2^w); returns [v, err_ulps] at scale w
fn _fx_atan(any xf, int w) list {
   def g = 2 * _bl(_z(w)) + 40
   def wp = w + g
   def one = _fx_one(wp)
   mut x = bigint_abs(bigint_lshift(xf, g))
   mut inv = false
   mut err = _z(2)
   if bigint_cmp(x, one) > 0 {
      ;; atan(x) = pi/2 - atan(1/x)
      x = bigint_div(bigint_lshift(one, wp), x)
      inv = true
      err = _z(4)
   }
   ;; halve k times: x <- x / (1 + sqrt(1 + x^2))
   def k = _isqrt_int(w) + 2
   mut j = 0
   while j < k {
      def x2 = _fx_mul(x, x, wp)
      def rt = bigint_nth_root(bigint_lshift(bigint_add(one, x2), wp), 2)
      x = bigint_div(bigint_lshift(x, wp), bigint_add(one, rt))
      err = bigint_add(err, _z(8))
      j = j + 1
   }
   def x2 = _fx_mul(x, x, wp)
   mut sum = x
   mut term = x
   mut i = 1
   mut sgn = -1
   while true {
      term = _fx_mul(term, x2, wp)
      if _sg(term) == 0 { break }
      def t = bigint_div(term, _z(2 * i + 1))
      if sgn < 0 { sum = bigint_sub(sum, t) } else { sum = bigint_add(sum, t) }
      sgn = 0 - sgn
      i = i + 1
   }
   err = bigint_add(err, _z(3 * i + 6))
   mut res = bigint_lshift(sum, k)
   mut rerr = bigint_lshift(err, k)
   if inv {
      def pw = _fx_pi(wp)
      res = bigint_sub(bigint_rshift(pw.get(0), 1), res)
      rerr = bigint_add(rerr, pw.get(1))
   }
   if _sg(xf) < 0 { res = bigint_neg(res) }
   [bigint_rshift(res, g), bigint_add(bigint_rshift(rerr, g), _z(2))]
}

;; ---- transcendental drivers ------------------------------------------------
;; Midpoint as fixed point at scale w, plus conversion radius pair.
fn _to_fixed(list x, int w) list {
   def sh = x.get(1) + w
   def m = x.get(0)
   if sh >= 0 { return [bigint_lshift(m, sh), _z(0)] }
   [bigint_rshift(m, 0 - sh), _z(1)]
}

;; Build the ball from a fixed-point value, ulp error and extra radius pair.
fn _from_fixed(any v, any errulps, int w, list extra, int prec) list {
   def rr = _radd(errulps, 0 - w, extra.get(0), extra.get(1))
   _mk(v, 0 - w, rr.get(0), rr.get(1), prec)
}

;; input uncertainty radius (rad + conversion) times Lipschitz (l, le) as rad pair
fn _lip(list x, int w, any l, int le, any trunc) list {
   def rin = _radd(x.get(2), x.get(3), trunc, 0 - w)
   if _sg(rin.get(0)) == 0 { return rin }
   _rnorm(bigint_mul(rin.get(0), l), rin.get(1) + le)
}

fn arb_exp(list x, int prec) list {
   if !arb_is_finite(x) { return arb_indeterminate() }
   def top = _bl(x.get(0)) + x.get(1)
   if top > 20 { return arb_indeterminate() }
   if top >= 2 && arb_sign(x) < 0 { return arb_inv(arb_exp(arb_neg(x), prec + 8), prec) }
   def w = prec + 16 + _cmax(0, top)
   def fx = _to_fixed(x, w)
   def ev = _fx_exp(fx.get(0), w)
   ;; Lipschitz of exp over the ball: exp(mid + r) <= 2^(ceil(1.45*(|mid|+r))) * ... use (y+err) * 2^ceil(1.45 r)
   def rb = _shr_ceil(x.get(2), 0 - x.get(3))
   def rbi = bigint_to_int(rb)
   if x.get(3) > 20 || rbi > 100000 { return arb_indeterminate() }
   def amp = (rbi * 3) / 2 + 2
   def yup = bigint_add(bigint_add(ev.get(0), ev.get(1)), _z(1))
   def tr = fx.get(1)
   mut yy = yup
   ;; y can be tiny for negative x; the Lipschitz constant is exp(mid+r) <= y*e^(r+tr)
   def lip = _lip(x, w, bigint_lshift(yy, amp), 0 - w, tr)
   _from_fixed(ev.get(0), ev.get(1), w, lip, prec)
}

fn arb_const_pi(int prec) list {
   def w = prec + 8
   def p = _fx_pi(w)
   _from_fixed(p.get(0), p.get(1), w, [_z(0), 0], prec)
}

fn arb_const_e(int prec) list { arb_exp(arb_one(), prec) }

fn arb_const_log2(int prec) list {
   def w = prec + 8
   def p = _fx_log2(w)
   _from_fixed(p.get(0), p.get(1), w, [_z(0), 0], prec)
}

fn arb_sin(list x, int prec) list {
   if !arb_is_finite(x) { return arb_indeterminate() }
   def top = _bl(x.get(0)) + x.get(1)
   if top > 40 { return arb_indeterminate() }
   def w = prec + 16 + _cmax(0, top)
   def fx = _to_fixed(x, w)
   def ev = _fx_sincos(fx.get(0), w)
   def lip = _lip(x, w, _z(1), 0, fx.get(1))
   _from_fixed(ev.get(0), ev.get(2), w, lip, prec)
}

fn arb_cos(list x, int prec) list {
   if !arb_is_finite(x) { return arb_indeterminate() }
   def top = _bl(x.get(0)) + x.get(1)
   if top > 40 { return arb_indeterminate() }
   def w = prec + 16 + _cmax(0, top)
   def fx = _to_fixed(x, w)
   def ev = _fx_sincos(fx.get(0), w)
   def lip = _lip(x, w, _z(1), 0, fx.get(1))
   _from_fixed(ev.get(1), ev.get(2), w, lip, prec)
}

fn arb_tan(list x, int prec) list {
   def s = arb_sin(x, prec + 10)
   def c = arb_cos(x, prec + 10)
   arb_div(s, c, prec)
}

fn arb_atan(list x, int prec) list {
   if !arb_is_finite(x) { return arb_indeterminate() }
   def top = _bl(x.get(0)) + x.get(1)
   if top > 200 { return arb_indeterminate() }
   def w = prec + 16 + _cmax(0, top)
   def fx = _to_fixed(x, w)
   def ev = _fx_atan(fx.get(0), w)
   def lip = _lip(x, w, _z(1), 0, fx.get(1))
   _from_fixed(ev.get(0), ev.get(1), w, lip, prec)
}

fn arb_log(list x, int prec) list {
   if !arb_is_finite(x) { return arb_indeterminate() }
   if arb_sign(x) <= 0 { return arb_indeterminate() }
   def w = prec + 24
   def g = 2 * _bl(_z(w)) + 24
   def wp = w + g
   mut m = x.get(0)
   mut e = x.get(1)
   ;; normalize y = m / 2^bl in [0.5, 1); move to [0.7, 1.5)
   def b = _bl(m)
   mut ex = e + b
   ;; y at scale wp (truncate; adds <= 1 ulp)
   mut y = _shl(m, wp - b)
   def lim = bigint_div(bigint_mul(_fx_one(wp), _z(7)), _z(10))
   if bigint_cmp(y, lim) < 0 {
      y = bigint_lshift(y, 1)
      ex = ex - 1
   }
   def ln = _fx_log_near1(y, wp)
   def l2 = _fx_log2(wp)
   def exz = _z(ex)
   def v = bigint_add(ln.get(0), bigint_mul(exz, l2.get(0)))
   def er = bigint_add(bigint_add(bigint_mul(ln.get(1), _z(3)), _z(8)), bigint_mul(bigint_abs(exz), l2.get(1)))
   ;; Lipschitz 1/|x_lo| = 1/(m-r)
   def lo = _lower_abs(x)
   def lipp = _rdiv_up(x.get(2), x.get(3), lo.get(0), lo.get(1))
   def extra = lipp
   _from_fixed(bigint_rshift(v, g), bigint_add(bigint_rshift(er, g), _z(3)), w, extra, prec)
}

fn arb_asin(list x, int prec) list {
   def p = prec + 10
   def x2 = arb_mul(x, x, p)
   def d = arb_sub(arb_one(), x2, p)
   if arb_sign(d) <= 0 { return arb_indeterminate() }
   def r = arb_sqrt(d, p)
   arb_atan(arb_div(x, r, p), prec)
}

fn arb_acos(list x, int prec) list {
   def p = prec + 10
   def hp = arb_set_mul_2exp(arb_const_pi(p), -1)
   arb_sub(hp, arb_asin(x, p), prec)
}

fn arb_mul_si(list a, int n, int prec) list { arb_mul(a, arb_set_si(n), prec) }

fn arb_div_si(list a, int n, int prec) list { arb_div(a, arb_set_si(n), prec) }

fn arb_add_si(list a, int n, int prec) list { arb_add(a, arb_set_si(n), prec) }

fn arb_mul_2exp_si(list a, int k) list { arb_set_mul_2exp(a, k) }

fn arb_ldexp_exact(list a, int k) list { arb_set_mul_2exp(a, k) }

fn arb_bits_mid(list a) int { _bl(a.get(0)) }

;; exact conversion of a finite f64 (via decimal-free binary decomposition)
fn arb_set_f64(f64 f) list {
   mut x = f
   mut neg = false
   if x < 0.0 { neg = true  x = 0.0 - x }
   if x == 0.0 { return arb_zero() }
   mut e = 0
   while x >= 9007199254740992.0 { x = x * 0.5  e = e + 1 }
   while x < 4503599627370496.0 { x = x * 2.0  e = e - 1 }
   mut m = _z(__flt_to_int(x))
   if neg { m = bigint_neg(m) }
   [m, e, _z(0), 0]
}

;; midpoint comparison: -1/0/1
fn arb_cmp_mid(list a, list b) int {
   def e = _cmin(a.get(1), b.get(1))
   bigint_cmp(_shl(a.get(0), a.get(1) - e), _shl(b.get(0), b.get(1) - e))
}

fn arb_trunc_bigint(list a) any { _fl_shift(a.get(0), a.get(1)) }

fn arb_hypot(list x, list y, int prec) list {
   def p = prec + 8
   arb_sqrt(arb_add(arb_mul(x, x, p), arb_mul(y, y, p), p), prec)
}

fn arb_cosh(list x, int prec) list {
   def p = prec + 8
   def ex = arb_exp(x, p)
   arb_set_mul_2exp(arb_add(ex, arb_inv(ex, p), prec), -1)
}

fn arb_sinh(list x, int prec) list {
   def p = prec + 8
   ;; small |x|: avoid cancellation with extra precision proportional to -log|x|
   def top = _bl(x.get(0)) + x.get(1)
   mut q = p
   if top < 0 { q = p + 2 * (0 - top) }
   def ex = arb_exp(x, q)
   arb_set_mul_2exp(arb_sub(ex, arb_inv(ex, q), q), -1)
}

fn arb_tanh(list x, int prec) list { arb_div(arb_sinh(x, prec + 8), arb_cosh(x, prec + 8), prec) }

;; atan2(y, x) with quadrant handling; wide [-pi, pi] when undecidable
fn arb_atan2(list y, list x, int prec) list {
   def p = prec + 8
   def pi = arb_const_pi(p)
   def sx = arb_sign(x)
   def sy = arb_sign(y)
   if sx > 0 { return arb_atan(arb_div(y, x, p), prec) }
   if sx < 0 && sy > 0 { return arb_add(arb_atan(arb_div(y, x, p), p), pi, prec) }
   if sx < 0 && sy < 0 { return arb_sub(arb_atan(arb_div(y, x, p), p), pi, prec) }
   if sx == 0 && sy > 0 {
      if arb_is_finite(x) && arb_is_zero(x) { return arb_set_mul_2exp(pi, -1) }
      ;; x straddles 0, y > 0: angle in [atan-ish, pi - ...] use (0, pi)
      return arb_union(arb_zero(), pi, prec)
   }
   if sx == 0 && sy < 0 {
      if arb_is_zero(x) { return arb_neg(arb_set_mul_2exp(pi, -1)) }
      return arb_union(arb_neg(pi), arb_zero(), prec)
   }
   ;; y contains zero and x <= 0 side unknown
   if sx < 0 { return arb_union(arb_neg(pi), pi, prec) }
   arb_union(arb_neg(pi), pi, prec)
}

;; centered ball of radius = upper bound of |x|
fn arb_rad_ball(list x) list {
   def en = _ends(arb_abs(x))
   def rn = _rnorm(en.get(1), en.get(2))
   [_z(0), 0, rn.get(0), rn.get(1)]
}

;; exact ball at the upper endpoint of |x|
fn arb_ub(list x) list {
   def en = _ends(arb_abs(x))
   [en.get(1), en.get(2), _z(0), 0]
}

;; exact ball at a lower bound of |x| (0 if x contains 0)
fn arb_lb_abs(list x) list {
   def l = _lower_abs(x)
   [l.get(0), l.get(1), _z(0), 0]
}

fn arb_add_err(list x, list ub, int prec) list { arb_add(x, arb_rad_ball(ub), prec) }

;; exact-endpoint ball [lo, hi] given as arbs (uses upper end of hi, lower end of lo)
fn arb_from_ends(list lo, list hi, int prec) list {
   def a = _ends(lo)
   def b = _ends(hi)
   def e = _cmin(a.get(2), b.get(2))
   def l = _shl(a.get(0), a.get(2) - e)
   def h = _shl(b.get(1), b.get(2) - e)
   _mk(bigint_add(l, h), e - 1, bigint_sub(h, l), e - 1, prec)
}

;; [lo, hi] exact endpoints as two exact arbs
fn arb_lo_hi(list x) list {
   def en = _ends(x)
   [[en.get(0), en.get(2), _z(0), 0], [en.get(1), en.get(2), _z(0), 0]]
}

;; intersection of two finite balls; returns [] when disjoint
fn arb_intersect(list a, list b, int prec) list {
   if !arb_is_finite(a) { return b }
   if !arb_is_finite(b) { return a }
   def ea = _ends(a)
   def eb = _ends(b)
   def e = _cmin(ea.get(2), eb.get(2))
   def alo = _shl(ea.get(0), ea.get(2) - e)
   def ahi = _shl(ea.get(1), ea.get(2) - e)
   def blo = _shl(eb.get(0), eb.get(2) - e)
   def bhi = _shl(eb.get(1), eb.get(2) - e)
   mut lo = alo
   if bigint_cmp(blo, lo) > 0 { lo = blo }
   mut hi = ahi
   if bigint_cmp(bhi, hi) < 0 { hi = bhi }
   if bigint_cmp(lo, hi) > 0 { return [] }
   _mk(bigint_add(lo, hi), e - 1, bigint_sub(hi, lo), e - 1, prec)
}
