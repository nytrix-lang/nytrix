;; Keywords: modform lfun l-function dirichlet series functional equation critical value rigorous
;; Rigorous L-values of level-1 cusp eigenforms at integer critical points 1 <= s <= k-1 from the
;; smoothed functional-equation series
;;   Lambda(s) = sum_n a(n) [ G(s, 2 pi n) (2 pi n)^-s + eps G(k-s, 2 pi n) (2 pi n)^-(k-s) ],  eps = (-1)^(k/2)
;; with exact finite incomplete gamma G(m, x) = (m-1)! e^-x sum_{j<m} x^j / j!, ball arithmetic, and an
;; explicit tail bound from |a(n)| <= 2 n^(k/2).
;; References:
;; - core.math.arb, core.math.modform.mf
module core.math.modform.lfun(lfun_level1, lfun_delta, lfun_completed_level1, lfun_terms_needed, lfun_dirichlet_direct)
use core
use core.math.nt
use core.math.arb
use core.math.arbspecial
use core.math.modform.mf

fn _gb(list l, int i) bigint { Z(l.get(i)) }

;; G(m, x) for integer m >= 1
fn _inc_gamma(int m, list x, int prec) list {
   mut sum = arb_zero()
   mut term = arb_one()
   mut j = 0
   while j < m {
      sum = arb_add(sum, term, prec)
      term = arb_div_si(arb_mul(term, x, prec), j + 1, prec)
      j = j + 1
   }
   def ex = arb_exp(arb_neg(x), prec)
   arb_mul(arb_mul(arb_fac_ui(m - 1, prec), ex, prec), sum, prec)
}

;; number of terms N so that the tail is below 2^-prec
fn lfun_terms_needed(int k, int prec) int {
   def p = prec + 32
   def lim = arb_set_mul_2exp(arb_one(), 0 - prec - 4)
   def twopi = arb_set_mul_2exp(arb_const_pi(p), 1)
   def kf = arb_fac_ui(k, p)
   mut n = 1
   while n < 100000 {
      def nn = arb_set_si(n + 1)
      def tb = arb_mul(arb_mul_si(kf, 8, p), arb_mul(arb_pow_ui(nn, k / 2 + 1, p), arb_exp(arb_neg(arb_mul(twopi, nn, p)), p), p), p)
      if arb_lt(tb, lim) { return n }
      n = n + 1
   }
   n
}

fn _eps(int k) int { if (k / 2) % 2 == 0 { return 1 }  -1 }

;; completed L-function Lambda(s) = (2 pi)^-s Gamma(s) L(s) at integer s
fn lfun_completed_level1(list a, int k, int s, int prec) list {
   def p = prec + 24
   def nmax = lfun_terms_needed(k, prec)
   if a.len <= nmax { return arb_indeterminate() }
   def twopi = arb_set_mul_2exp(arb_const_pi(p), 1)
   def eps = _eps(k)
   mut sum = arb_zero()
   mut n = 1
   while n <= nmax {
      def x = arb_mul_si(twopi, n, p)
      def t1 = arb_mul(_inc_gamma(s, x, p), arb_pow_si(x, 0 - s, p), p)
      def t2 = arb_mul(_inc_gamma(k - s, x, p), arb_pow_si(x, s - k, p), p)
      def t = arb_add(t1, arb_mul_si(t2, eps, p), p)
      sum = arb_add(sum, arb_mul(arb_set_bigint(_gb(a, n)), t, p), p)
      n = n + 1
   }
   ;; tail bound
   def nn = arb_set_si(nmax + 1)
   def kf = arb_fac_ui(k, p)
   def tb = arb_mul(arb_mul_si(kf, 8, p), arb_mul(arb_pow_ui(nn, k / 2 + 1, p), arb_exp(arb_neg(arb_mul(twopi, nn, p)), p), p), p)
   arb_add_err(sum, tb, prec)
}

;; L(f, s) for a level-1 eigenform with q-expansion a (a[0] = 0), integer 1 <= s <= k-1
fn lfun_level1(list a, int k, int s, int prec) list {
   def p = prec + 24
   def lam = lfun_completed_level1(a, k, s, p)
   def twopi = arb_set_mul_2exp(arb_const_pi(p), 1)
   arb_div(arb_mul(arb_pow_si(twopi, s, p), lam, p), arb_fac_ui(s - 1, p), prec)
}

fn lfun_delta(int s, int prec) list {
   def n = lfun_terms_needed(12, prec + 64) + 3
   lfun_level1(mf_delta(n), 12, s, prec)
}

;; direct Dirichlet partial sum (converges for s > (k+1)/2), with tail bound sum_{n>N} 2 n^(k/2-s)
fn lfun_dirichlet_direct(list a, int k, int s, int nmax, int prec) list {
   def p = prec + 16
   mut sum = arb_zero()
   mut n = 1
   while n <= nmax {
      sum = arb_add(sum, arb_div(arb_set_bigint(_gb(a, n)), arb_pow_ui(arb_set_si(n), s, p), p), p)
      n = n + 1
   }
   ;; tail <= 2 * integral_{N}^{inf} x^(k/2 - s) dx = 2 N^(k/2 - s + 1) / (s - k/2 - 1)
   def e = s - k / 2 - 1
   if e <= 0 { return arb_indeterminate() }
   def tb = arb_div(arb_mul_si(arb_set_si(1), 2, p), arb_mul_si(arb_pow_ui(arb_set_si(nmax), e, p), e, p), p)
   arb_add_err(sum, tb, prec)
}
