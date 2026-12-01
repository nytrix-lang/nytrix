;; Keywords: antic unit group regulator fundamental unit pell quadratic
;; Unit groups of quadratic fields: roots of unity (imaginary) and fundamental unit /
;; regulator (real) from continued fractions of sqrt(D).
;; References:
;; - core.math.arb
module core.math.antic.unitgrp(quad_fundamental_unit, quad_regulator, quad_unit_rank, quad_roots_of_unity, quad_unit_norm)
use core
use core.math.nt
use core.math.big
use core.math.arb

fn quad_unit_rank(any d0) int {
   if Z(d0) < Z(0) { return 0 }
   1
}

;; number of roots of unity (imaginary): 6 for D=-3, 4 for D=-4, else 2
fn quad_roots_of_unity(any d0) int {
   def bigint d = Z(d0)
   if d == Z(-3) { return 6 }
   if d == Z(-4) { return 4 }
   2
}

;; fundamental unit (t + u sqrt D)/2 of the maximal order of disc D > 0 as [t, u] (bigints)
fn quad_fundamental_unit(any d0) list {
   def bigint d = Z(d0)
   def bigint s = isqrt(d)
   ;; brute force for tiny D
   if d <= Z(16) {
      mut u = 1
      while u < 50 {
         mut t = 1
         while t < 200 {
            def bigint v = Z(t) * Z(t) - d * Z(u) * Z(u)
            if (v == Z(4) || v == Z(-4)) && (Z(t) - Z(u) * d) % Z(2) == Z(0) { return [Z(t), Z(u)] }
            t = t + 1
         }
         u = u + 1
      }
   }
   ;; convergents of sqrt(D): m_{k+1} = d_k a_k - m_k, d_{k+1} = (D - m_{k+1}^2)/d_k
   mut bigint m = Z(0)
   mut bigint dd = Z(1)
   mut bigint a = s
   mut bigint pm = Z(1)
   mut bigint p = s
   mut bigint qm = Z(0)
   mut bigint q = Z(1)
   mut it = 0
   while it < 200000 {
      it = it + 1
      def bigint nrm = p * p - d * q * q
      if (nrm == Z(4) || nrm == Z(-4)) && (p - q * d) % Z(2) == Z(0) { return [p, q] }
      if nrm == Z(1) || nrm == Z(-1) { return [Z(2) * p, Z(2) * q] }
      m = dd * a - m
      dd = (d - m * m) / dd
      a = (s + m) / dd
      def bigint np = a * p + pm
      def bigint nq = a * q + qm
      pm = p
      p = np
      qm = q
      q = nq
   }
   [Z(0), Z(0)]
}

fn quad_unit_norm(any d0) int {
   def bigint d = Z(d0)
   def e = quad_fundamental_unit(d)
   def bigint t = Z(e.get(0))
   def bigint u = Z(e.get(1))
   def bigint v = t * t - d * u * u
   if v == Z(4) { return 1 }
   -1
}

;; regulator ln((t + u sqrt D)/2) as an arb
fn quad_regulator(any d0, int prec) list {
   def bigint d = Z(d0)
   def e = quad_fundamental_unit(d)
   def p = prec + 16
   def sq = arb_sqrt(arb_set_bigint(d), p)
   def eps = arb_set_mul_2exp(arb_add(arb_set_bigint(e.get(0)), arb_mul(arb_set_bigint(e.get(1)), sq, p), p), -1)
   arb_log(eps, prec)
}
