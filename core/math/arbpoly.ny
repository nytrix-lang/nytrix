;; Keywords: arb poly polynomial ball root isolation interval newton
;; Polynomials with ball coefficients (ascending list of arbs) and certified
;; real root isolation/refinement (interval Newton), pure Ny.
;; References:
;; - core.math.arb
module core.math.arbpoly(arb_poly_from_si, arb_poly_from_bigints, arb_poly_degree, arb_poly_add, arb_poly_sub, arb_poly_mul, arb_poly_derivative,
   arb_poly_eval, arb_poly_scale, arb_poly_cauchy_bound, arb_poly_isolate_real_roots, arb_poly_refine_root,
   arb_poly_real_roots, arb_poly_trim, arb_poly_neg)
use core
use core.math.big
use core.math.arb

fn arb_poly_from_si(list c) list {
   mut r = []
   mut i = 0
   while i < c.len { r = r.append(arb_set_si(c.get(i)))  i = i + 1 }
   r
}

fn arb_poly_from_bigints(list c) list {
   mut r = []
   mut i = 0
   while i < c.len { r = r.append(arb_set_bigint(c.get(i)))  i = i + 1 }
   r
}

fn arb_poly_degree(list p) int { p.len - 1 }

fn arb_poly_trim(list p) list {
   mut n = p.len
   while n > 1 && arb_is_zero(p.get(n - 1)) { n = n - 1 }
   if n == p.len { return p }
   mut r = []
   mut i = 0
   while i < n { r = r.append(p.get(i))  i = i + 1 }
   r
}

fn arb_poly_neg(list p) list {
   mut r = []
   mut i = 0
   while i < p.len { r = r.append(arb_neg(p.get(i)))  i = i + 1 }
   r
}

fn arb_poly_add(list a, list b, int prec) list {
   def n = (a.len > b.len) ? a.len : b.len
   mut r = []
   mut i = 0
   while i < n {
      mut x = arb_zero()
      mut y = arb_zero()
      if i < a.len { x = a.get(i) }
      if i < b.len { y = b.get(i) }
      r = r.append(arb_add(x, y, prec))
      i = i + 1
   }
   r
}

fn arb_poly_sub(list a, list b, int prec) list { arb_poly_add(a, arb_poly_neg(b), prec) }

fn arb_poly_scale(list a, list c, int prec) list {
   mut r = []
   mut i = 0
   while i < a.len { r = r.append(arb_mul(a.get(i), c, prec))  i = i + 1 }
   r
}

fn arb_poly_mul(list a, list b, int prec) list {
   def n = a.len + b.len - 1
   mut r = []
   mut k = 0
   while k < n { r = r.append(arb_zero())  k = k + 1 }
   mut i = 0
   while i < a.len {
      mut j = 0
      while j < b.len {
         r = r.set(i + j, arb_add(r.get(i + j), arb_mul(a.get(i), b.get(j), prec + 8), prec))
         j = j + 1
      }
      i = i + 1
   }
   r
}

fn arb_poly_derivative(list p, int prec) list {
   if p.len <= 1 { return [arb_zero()] }
   mut r = []
   mut i = 1
   while i < p.len { r = r.append(arb_mul_si(p.get(i), i, prec))  i = i + 1 }
   r
}

fn arb_poly_eval(list p, list x, int prec) list {
   mut r = arb_zero()
   mut i = p.len - 1
   while i >= 0 {
      r = arb_add(arb_mul(r, x, prec + 8), p.get(i), prec)
      i = i - 1
   }
   r
}

;; integer B with all complex roots |z| < B (Cauchy): 1 + max|a_i/a_n|
fn arb_poly_cauchy_bound(list p) any {
   def q = arb_poly_trim(p)
   def n = q.len - 1
   def lead = arb_lb_abs(q.get(n))
   mut best = arb_zero()
   mut i = 0
   while i < n {
      def r = arb_div(arb_ub(q.get(i)), lead, 64)
      if arb_lt(best, r) { best = arb_ub(r) }
      i = i + 1
   }
   def ub = arb_ub(best)
   bigint_add(arb_trunc_bigint(ub), bigint_from_int(2))
}

;; Sign of p at an exact point, raising precision until certain (0 if inconclusive).
fn _sign_at(list p, list x, int prec) int {
   mut q = prec
   mut tries = 0
   while tries < 6 {
      def v = arb_poly_eval(p, x, q)
      def s = arb_sign(v)
      if s != 0 { return s }
      q = q * 2
      tries = tries + 1
   }
   0
}

fn _split_point(list lo, list hi, int prec) list {
   ;; lo + (hi-lo) * 25033/65536 (an arbitrary non-dyadic-friendly ratio)
   def d = arb_sub(hi, lo, prec * 4)
   def f = arb_mul(d, arb_set_si(25033), prec * 4)
   def r = arb_set_mul_2exp(f, -16)
   def m = arb_add(lo, r, prec * 4)
   [m.get(0), m.get(1), bigint_from_int(0), 0]
}

fn _iso(list p, list dp, list lo, list hi, int prec, int depth, list out) list {
   def box = arb_from_ends(lo, hi, prec * 4)
   def dv = arb_poly_eval(dp, box, prec)
   def slo = _sign_at(p, lo, prec)
   def shi = _sign_at(p, hi, prec)
   if !arb_contains_zero(dv) && slo != 0 && shi != 0 {
      if slo != shi { return out.append(box) }
      return out
   }
   ;; no root possible? p has constant nonzero sign on box
   def pv = arb_poly_eval(p, box, prec)
   if !arb_contains_zero(pv) { return out }
   if depth <= 0 { return out.append(box) }
   def m = _split_point(lo, hi, prec)
   mut o = _iso(p, dp, lo, m, prec, depth - 1, out)
   o = _iso(p, dp, m, hi, prec, depth - 1, o)
   o
}

;; Certified isolating intervals for the real roots of an (assumed squarefree) polynomial.
fn arb_poly_isolate_real_roots(list p0, int prec) list {
   def p = arb_poly_trim(p0)
   if p.len <= 1 { return [] }
   def dp = arb_poly_derivative(p, prec)
   def b = arb_poly_cauchy_bound(p)
   def bb = arb_set_bigint(b)
   def lo = arb_sub(arb_neg(bb), arb_set_str("0.3141592", 64), 64)
   def hi = arb_add(bb, arb_set_str("0.1618033", 64), 64)
   def lo2 = [lo.get(0), lo.get(1), bigint_from_int(0), 0]
   def hi2 = [hi.get(0), hi.get(1), bigint_from_int(0), 0]
   _iso(p, dp, lo2, hi2, prec, prec * 2 + 40, [])
}

;; Interval Newton on a box that contains exactly one sign-changing root; bisects when Newton stalls.
fn arb_poly_refine_root(list p, list box, int prec) list {
   def dp = arb_poly_derivative(p, prec + 16)
   mut x = box
   mut it = 0
   while it < 4000 {
      if arb_accuracy_bits(x) >= prec { return x }
      def lh = arb_lo_hi(x)
      def mid = [x.get(0), x.get(1), bigint_from_int(0), 0]
      def dv = arb_poly_eval(dp, x, prec + 16)
      mut shrunk = false
      if !arb_contains_zero(dv) {
         def fm = arb_poly_eval(p, mid, prec + 16)
         def nx = arb_sub(mid, arb_div(fm, dv, prec + 16), prec + 16)
         def y = arb_intersect(nx, x, prec + 16)
         if y.len != 0 && arb_rad_f64(y) < 0.7 * arb_rad_f64(x) {
            x = y
            shrunk = true
         }
      }
      if !shrunk {
         ;; bisection at an exact point, keep the half with a sign change
         def m = _split_point(lh.get(0), lh.get(1), prec)
         def sl = _sign_at(p, lh.get(0), prec)
         def sm = _sign_at(p, m, prec)
         if sl == 0 || sm == 0 { return x }
         if sl != sm { x = arb_from_ends(lh.get(0), m, prec * 4) }
         else { x = arb_from_ends(m, lh.get(1), prec * 4) }
      }
      it = it + 1
   }
   x
}

fn arb_poly_real_roots(list p, int prec) list {
   def iso = arb_poly_isolate_real_roots(p, 64)
   mut r = []
   mut i = 0
   while i < iso.len {
      r = r.append(arb_poly_refine_root(p, iso.get(i), prec))
      i = i + 1
   }
   r
}
