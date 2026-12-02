;; Keywords: acb complex ball rigorous arithmetic
;; Rigorous complex ball arithmetic: an acb is [re, im] with arb components.
;; Every operation takes a binary precision and returns an enclosure.
;; References:
;; - core.math.arb
module core.math.acb(acb, acb_zero, acb_one, acb_i, acb_set_si, acb_set_arb, acb_set_si_si, acb_re, acb_im,
   acb_is_finite, acb_is_exact, acb_contains_zero, acb_neg, acb_conj, acb_add, acb_sub, acb_mul, acb_div, acb_inv,
   acb_mul_arb, acb_mul_si, acb_mul_2exp, acb_sqr, acb_pow_ui, acb_abs, acb_arg, acb_sqrt, acb_exp, acb_log,
   acb_sin, acb_cos, acb_tan, acb_sinh, acb_cosh, acb_pow, acb_overlaps, acb_contains, acb_to_str, acb_cis,
   acb_mul_i, acb_accuracy_bits, acb_indeterminate, acb_union)
use core
use core.math.big
use core.math.arb

fn acb(list re, list im) list { [re, im] }

fn acb_zero() list { [arb_zero(), arb_zero()] }

fn acb_one() list { [arb_one(), arb_zero()] }

fn acb_i() list { [arb_zero(), arb_one()] }

fn acb_indeterminate() list { [arb_indeterminate(), arb_indeterminate()] }

fn acb_set_si(int n) list { [arb_set_si(n), arb_zero()] }

fn acb_set_si_si(int a, int b) list { [arb_set_si(a), arb_set_si(b)] }

fn acb_set_arb(list a) list { [a, arb_zero()] }

fn acb_re(list z) list { z.get(0) }

fn acb_im(list z) list { z.get(1) }

fn acb_is_finite(list z) bool { arb_is_finite(z.get(0)) && arb_is_finite(z.get(1)) }

fn acb_is_exact(list z) bool { arb_is_exact(z.get(0)) && arb_is_exact(z.get(1)) }

fn acb_contains_zero(list z) bool { arb_contains_zero(z.get(0)) && arb_contains_zero(z.get(1)) }

fn acb_neg(list z) list { [arb_neg(z.get(0)), arb_neg(z.get(1))] }

fn acb_conj(list z) list { [z.get(0), arb_neg(z.get(1))] }

fn acb_mul_i(list z) list { [arb_neg(z.get(1)), z.get(0)] }

fn acb_mul_2exp(list z, int k) list { [arb_set_mul_2exp(z.get(0), k), arb_set_mul_2exp(z.get(1), k)] }

fn acb_mul_arb(list z, list a, int p) list { [arb_mul(z.get(0), a, p), arb_mul(z.get(1), a, p)] }

fn acb_mul_si(list z, int n, int p) list { [arb_mul_si(z.get(0), n, p), arb_mul_si(z.get(1), n, p)] }

fn acb_add(list a, list b, int p) list { [arb_add(a.get(0), b.get(0), p), arb_add(a.get(1), b.get(1), p)] }

fn acb_sub(list a, list b, int p) list { [arb_sub(a.get(0), b.get(0), p), arb_sub(a.get(1), b.get(1), p)] }

fn acb_mul(list a, list b, int p) list {
   def q = p + 4
   def re = arb_sub(arb_mul(a.get(0), b.get(0), q), arb_mul(a.get(1), b.get(1), q), p)
   def im = arb_add(arb_mul(a.get(0), b.get(1), q), arb_mul(a.get(1), b.get(0), q), p)
   [re, im]
}

fn acb_sqr(list a, int p) list { acb_mul(a, a, p) }

fn _norm2(list z, int p) list {
   def q = p + 4
   arb_add(arb_mul(z.get(0), z.get(0), q), arb_mul(z.get(1), z.get(1), q), p)
}

fn acb_inv(list z, int p) list {
   def q = p + 8
   def n = _norm2(z, q)
   if arb_contains_zero(n) { return acb_indeterminate() }
   [arb_div(z.get(0), n, p), arb_div(arb_neg(z.get(1)), n, p)]
}

fn acb_div(list a, list b, int p) list { acb_mul(a, acb_inv(b, p + 8), p) }

fn acb_pow_ui(list z, int n, int p) list {
   mut res = acb_one()
   mut base = z
   mut k = n
   while k > 0 {
      if k % 2 == 1 { res = acb_mul(res, base, p + 8) }
      k = k / 2
      if k > 0 { base = acb_mul(base, base, p + 8) }
   }
   [arb_add(res.get(0), arb_zero(), p), arb_add(res.get(1), arb_zero(), p)]
}

fn acb_abs(list z, int p) list { arb_hypot(z.get(0), z.get(1), p) }

fn acb_arg(list z, int p) list { arb_atan2(z.get(1), z.get(0), p) }

fn acb_sqrt(list z, int p) list {
   def q = p + 8
   def x = z.get(0)
   def y = z.get(1)
   if arb_is_exact(y) && arb_is_zero(y) {
      if arb_sign(x) >= 0 && !arb_contains_zero(x) { return [arb_sqrt(x, p), arb_zero()] }
      if arb_sign(x) < 0 { return [arb_zero(), arb_sqrt(arb_neg(x), p)] }
   }
   def r = acb_abs(z, q)
   def a = arb_set_mul_2exp(arb_add(r, x, q), -1)
   def b = arb_set_mul_2exp(arb_sub(r, x, q), -1)
   def re = arb_sqrt(a, p)
   def imm = arb_sqrt(b, p)
   def sy = arb_sign(y)
   if sy < 0 { return [re, arb_neg(imm)] }
   if sy > 0 { return [re, imm] }
   ;; sign of im undecidable: im in +/- imm
   [re, arb_union(imm, arb_neg(imm), p)]
}

fn acb_cis(list t, int p) list { [arb_cos(t, p), arb_sin(t, p)] }

fn acb_exp(list z, int p) list {
   def q = p + 8
   def e = arb_exp(z.get(0), q)
   [arb_mul(e, arb_cos(z.get(1), q), p), arb_mul(e, arb_sin(z.get(1), q), p)]
}

fn acb_log(list z, int p) list {
   def q = p + 8
   def n = _norm2(z, q)
   if arb_sign(n) <= 0 { return acb_indeterminate() }
   [arb_set_mul_2exp(arb_log(n, p), -1), acb_arg(z, p)]
}

fn acb_sin(list z, int p) list {
   def q = p + 8
   def x = z.get(0)
   def y = z.get(1)
   [arb_mul(arb_sin(x, q), arb_cosh(y, q), p), arb_mul(arb_cos(x, q), arb_sinh(y, q), p)]
}

fn acb_cos(list z, int p) list {
   def q = p + 8
   def x = z.get(0)
   def y = z.get(1)
   [arb_mul(arb_cos(x, q), arb_cosh(y, q), p), arb_neg(arb_mul(arb_sin(x, q), arb_sinh(y, q), p))]
}

fn acb_tan(list z, int p) list { acb_div(acb_sin(z, p + 8), acb_cos(z, p + 8), p) }

fn acb_sinh(list z, int p) list {
   ;; sinh z = -i sin(i z)
   def w = acb_sin(acb_mul_i(z), p)
   [w.get(1), arb_neg(w.get(0))]
}

fn acb_cosh(list z, int p) list { acb_cos(acb_mul_i(z), p) }

fn acb_pow(list z, list w, int p) list {
   def q = p + 16
   acb_exp(acb_mul(w, acb_log(z, q), q), p)
}

fn acb_overlaps(list a, list b) bool {
   arb_overlaps(a.get(0), b.get(0)) && arb_overlaps(a.get(1), b.get(1))
}

fn acb_contains(list a, list b) bool {
   arb_contains(a.get(0), b.get(0)) && arb_contains(a.get(1), b.get(1))
}

fn acb_union(list a, list b, int p) list { [arb_union(a.get(0), b.get(0), p), arb_union(a.get(1), b.get(1), p)] }

fn acb_accuracy_bits(list z) int {
   def a = arb_accuracy_bits(z.get(0))
   def b = arb_accuracy_bits(z.get(1))
   if a < b { return a }
   b
}

fn acb_to_str(list z, int d) str { "(" + arb_to_str(z.get(0), d) + ") + (" + arb_to_str(z.get(1), d) + ")i" }
