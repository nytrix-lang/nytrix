;; Keywords: cm hilbert class polynomial imaginary quadratic j-invariant
;; Hilbert class polynomials H_D(x) for negative discriminants via ball arithmetic.
;; j(tau) is summed from the q-expansions of E4 and E6 in acb balls with explicit
;; tails; the integer coefficients are recovered by certified rounding.
;; References:
;; - core.math.acb
;; - https://en.wikipedia.org/wiki/Hilbert_class_polynomial
module core.math.cm.hilbert(cm_reduced_forms, cm_class_number, cm_is_discriminant, cm_form_tau, cm_j_invariant_acb, cm_hilbert_poly,
   cm_hilbert_poly_prec, cm_round_acb_poly, cm_poly_to_str, cm_hilbert_precision_bits, cm_eisenstein_acb)
use core
use core.math.big
use core.math.arb
use core.math.acb

fn _iabs(int n) int { if n < 0 { return 0 - n } n }
fn _igcd(int a, int b) int {
   mut x = _iabs(a)
   mut y = _iabs(b)
   while y != 0 { def t = x % y  x = y  y = t }
   x
}
fn _isqrt(int n) int {
   if n < 2 { return n }
   mut x = n
   mut y = (x + 1) / 2
   while y < x { x = y  y = (x + n / x) / 2 }
   x
}

fn cm_is_discriminant(int d) bool { d < 0 && (d % 4 == 0 || d % 4 == -3) }

;; primitive reduced forms [a, b, c] of discriminant d < 0
fn cm_reduced_forms(int d) list {
   mut out = []
   if !cm_is_discriminant(d) { return out }
   def nd = 0 - d
   def amax = _isqrt(nd / 3) + 1
   mut a = 1
   while a <= amax {
      mut b = 0 - a + 1
      while b <= a {
         def num = b * b - d
         if num % (4 * a) == 0 {
            def c = num / (4 * a)
            if c >= a && _igcd(_igcd(a, b), c) == 1 {
               if !(a == c && b < 0) && !(b < 0 && 0 - b == a) {
                  out = out.append([a, b, c])
               }
            }
         }
         b = b + 1
      }
      a = a + 1
   }
   out
}

fn cm_class_number(int d) int { cm_reduced_forms(d).len }

;; tau = (-b + sqrt(d)) / (2a) as an acb
fn cm_form_tau(list f, int d, int prec) list {
   def s = arb_sqrt(arb_set_si(0 - d), prec)
   def den = arb_set_si(2 * f.get(0))
   [arb_div(arb_set_si(0 - f.get(1)), den, prec), arb_div(s, den, prec)]
}

;; E4 and E6 at tau via q-expansions; returns [E4, E6]
fn cm_eisenstein_acb(list tau, int prec) list {
   def p = prec + 24
   def twopi = arb_set_mul_2exp(arb_const_pi(p), 1)
   def arg = [arb_neg(arb_mul(twopi, tau.get(1), p)), arb_mul(twopi, tau.get(0), p)]
   def q = acb_exp(arg, p)
   def qabs = acb_abs(q, p)
   def lim = arb_set_mul_2exp(arb_one(), 0 - p)
   mut qn = q
   mut e4 = acb_one()
   mut e6 = acb_one()
   mut n = 1
   while true {
      ;; sigma_3(n), sigma_5(n)
      mut s3 = bigint_from_int(0)
      mut s5 = bigint_from_int(0)
      mut dd = 1
      while dd * dd <= n {
         if n % dd == 0 {
            def e = n / dd
            def d3 = bigint_pow(bigint_from_int(dd), bigint_from_int(3))
            def d5 = bigint_pow(bigint_from_int(dd), bigint_from_int(5))
            s3 = bigint_add(s3, d3)
            s5 = bigint_add(s5, d5)
            if e != dd {
               s3 = bigint_add(s3, bigint_pow(bigint_from_int(e), bigint_from_int(3)))
               s5 = bigint_add(s5, bigint_pow(bigint_from_int(e), bigint_from_int(5)))
            }
         }
         dd = dd + 1
      }
      def t4 = acb_mul_arb(qn, arb_mul_si(arb_set_bigint(s3), 240, p), p)
      def t6 = acb_mul_arb(qn, arb_mul_si(arb_set_bigint(s5), 504, p), p)
      e4 = acb_add(e4, t4, p)
      e6 = acb_sub(e6, t6, p)
      ;; stop when n^6 |q|^n * 2 is below 2^-p and |q|(1+1/n)^6 <= 1/2
      def nb = arb_pow_ui(arb_set_si(n + 1), 6, 64)
      def tailb = arb_mul_2exp_si(arb_mul(nb, arb_pow_ui(qabs, n + 1, p), p), 1)
      def ratio = arb_mul(qabs, arb_pow_ui(arb_div(arb_set_si(n + 1), arb_set_si(n), 64), 6, 64), 64)
      if arb_lt(ratio, arb_div(arb_one(), arb_set_si(2), 64)) && arb_lt(arb_mul_si(tailb, 504, p), lim) {
         def er = arb_rad_ball(arb_mul_si(tailb, 504, p))
         def eball = [er, er]
         return [acb_add(e4, eball, prec), acb_add(e6, eball, prec)]
      }
      qn = acb_mul(qn, q, p)
      n = n + 1
      if n > 100000 { return [acb_indeterminate(), acb_indeterminate()] }
   }
   [acb_indeterminate(), acb_indeterminate()]
}

fn cm_j_invariant_acb(list tau, int prec) list {
   def p = prec + 16
   def e = cm_eisenstein_acb(tau, p)
   def e4 = e.get(0)
   def e6 = e.get(1)
   def e43 = acb_pow_ui(e4, 3, p)
   def e62 = acb_sqr(e6, p)
   def diff = acb_sub(e43, e62, p)
   acb_mul_arb(acb_div(e43, diff, p), arb_set_si(1728), prec)
}

;; estimated bits needed for the coefficients of H_D
fn cm_hilbert_precision_bits(int d) int {
   def forms = cm_reduced_forms(d)
   mut s = 0.0
   mut i = 0
   while i < forms.len { s = s + 1.0 / (0.0 + forms.get(i).get(0))  i = i + 1 }
   def nd = 0.0 - (0.0 + d)
   def sq = __flt_sqrt(nd)
   def bits = 3.14159265358979 * sq * s / 0.69314718055994
   __flt_to_int(bits) + 2 * forms.len + 40
}

;; Round an acb polynomial (ascending) to integers; returns [ok, coeffs]
fn cm_round_acb_poly(list c) list {
   mut out = []
   mut i = 0
   while i < c.len {
      def re = c.get(i).get(0)
      def im = c.get(i).get(1)
      if !arb_contains_zero(im) { return [false, []] }
      if arb_rad_f64(re) > 0.2 { return [false, []] }
      def y = arb_add(re, arb_set_mul_2exp(arb_one(), -1), 1000000)
      def fl = arb_floor_bigint(y)
      out = out.append(fl)
      i = i + 1
   }
   [true, out]
}

fn cm_hilbert_poly_prec(int d, int prec) list {
   def forms = cm_reduced_forms(d)
   def p = prec
   mut poly = [acb_one()]
   mut i = 0
   while i < forms.len {
      def tau = cm_form_tau(forms.get(i), d, p + 16)
      def j = cm_j_invariant_acb(tau, p)
      ;; poly *= (x - j)
      def nj = acb_neg(j)
      mut np = []
      mut k = 0
      while k <= poly.len {
         mut v = acb_zero()
         if k < poly.len { v = acb_mul(poly.get(k), nj, p) }
         if k > 0 { v = acb_add(v, poly.get(k - 1), p) }
         np = np.append(v)
         k = k + 1
      }
      poly = np
      i = i + 1
   }
   poly
}

;; integer coefficients [c0, ..., c_h] (monic) of the Hilbert class polynomial
fn cm_hilbert_poly(int d) list {
   if !cm_is_discriminant(d) { return [] }
   mut p = cm_hilbert_precision_bits(d)
   mut tries = 0
   while tries < 5 {
      def poly = cm_hilbert_poly_prec(d, p)
      def r = cm_round_acb_poly(poly)
      if r.get(0) {
         ;; certify: every rounded coefficient lies within its ball
         mut ok = true
         def co = r.get(1)
         mut i = 0
         while i < co.len {
            if !arb_contains(poly.get(i).get(0), arb_set_bigint(co.get(i))) { ok = false }
            i = i + 1
         }
         if ok { return co }
      }
      p = p * 2
      tries = tries + 1
   }
   []
}

fn cm_poly_to_str(list c) str {
   mut s = ""
   mut i = c.len - 1
   while i >= 0 {
      def v = bigint_to_str(c.get(i))
      if s.len > 0 { s = s + " + " }
      s = s + "(" + v + ")x^" + to_str(i)
      i = i - 1
   }
   s
}
