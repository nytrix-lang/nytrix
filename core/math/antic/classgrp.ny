;; Keywords: antic class group imaginary real quadratic class number analytic
;; Class groups of quadratic fields. Imaginary: enumeration of reduced forms, group law by
;; composition, structure from Sylow counts. Real: class number from the analytic class
;; number formula evaluated in ball arithmetic (h*R = -sum chi(a) ln sin(pi a/D)).
;; References:
;; - core.math.antic.ideal, core.math.arb
module core.math.antic.classgrp(quad_reduced_forms, quad_class_number, quad_class_group, quad_class_group_structure, quad_real_class_number,
   quad_class_number_any)
use core
use core.math.nt
use core.math.big
use core.math.arb
use core.math.antic.ideal
use core.math.antic.unitgrp

;; all reduced primitive forms of negative discriminant d (small |d|)
fn quad_reduced_forms(any d0) list {
   def bigint d = Z(d0)
   if d >= Z(0) { return [] }
   def bigint nd = Z(0) - d
   def bigint amax = isqrt(nd / Z(3)) + Z(1)
   def int am = bigint_to_int(amax)
   mut out = []
   mut a = 1
   while a <= am {
      mut b = 0 - a + 1
      while b <= a {
         def bigint num = Z(b) * Z(b) - d
         if num % Z(4 * a) == Z(0) {
            def bigint c = num / Z(4 * a)
            if c >= Z(a) && gcd(gcd(Z(a), Z(b)), c) == Z(1) {
               if !(Z(a) == c && b < 0) && !(b < 0 && 0 - b == a) { out = out.append([Z(a), Z(b), c]) }
            }
         }
         b = b + 1
      }
      a = a + 1
   }
   out
}

fn quad_class_group(any d0) list { quad_reduced_forms(d0) }

fn quad_class_number(any d0) int {
   "Returns the class number of a quadratic field."
   if Z(d0) < Z(0) { return quad_reduced_forms(d0).len }
   quad_real_class_number(d0)
}

fn quad_class_number_any(any d0) int { quad_class_number(d0) }

fn _fidx(list forms, list f) int {
   mut i = 0
   while i < forms.len {
      if qf_eq(forms.get(i), f) { return i }
      i = i + 1
   }
   -1
}

;; invariant factors (ascending divisibility chain, e.g. [2, 6]) of the class group of d < 0
fn quad_class_group_structure(any d0) list {
   def forms = quad_reduced_forms(d0)
   def h = forms.len
   if h <= 1 { return [] }
   def fs = factor(Z(h))
   ;; per prime p: exponents e_1>=e_2>=... of the cyclic p-parts from counts #{x: x^(p^k)=1}
   mut parts = []
   mut pi = 0
   while pi < fs.len {
      def bigint p = Z(fs.get(pi).get(0))
      def int pe = bigint_to_int(Z(fs.get(pi).get(1)))
      mut counts = [1]
      mut k = 1
      while k <= pe {
         def bigint pk = bigint_pow(p, Z(k))
         mut c = 0
         mut i = 0
         while i < h {
            def g = qf_pow(forms.get(i), pk)
            if qf_eq(g, forms.get(0)) || qf_eq(g, qf_reduce(qf_identity(Z(d0)))) { c = c + 1 }
            i = i + 1
         }
         counts = counts.append(c)
         k = k + 1
      }
      ;; m_k = log_p(counts[k] / counts[k-1]) = number of cyclic factors with exponent >= k
      mut ms = []
      k = 1
      while k <= pe {
         def ratio = counts.get(k) / counts.get(k - 1)
         mut lg = 0
         mut t = 1
         while t < ratio { t = t * bigint_to_int(p)  lg = lg + 1 }
         ms = ms.append(lg)
         k = k + 1
      }
      ;; factor j (1-based) has exponent = number of k with m_k >= j
      mut js = []
      mut m0 = 0
      if ms.len > 0 { m0 = ms.get(0) }
      mut j = 1
      while j <= m0 {
         mut e = 0
         k = 0
         while k < ms.len { if ms.get(k) >= j { e = e + 1 }  k = k + 1 }
         js = js.append(bigint_pow(p, Z(e)))
         j = j + 1
      }
      parts = parts.append(js)
      pi = pi + 1
   }
   ;; combine: invariant factor i (from the largest) = product of i-th largest prime-power of each prime
   mut maxlen = 0
   mut i = 0
   while i < parts.len { if parts.get(i).len > maxlen { maxlen = parts.get(i).len }  i = i + 1 }
   mut inv = []
   mut j = 0
   while j < maxlen {
      mut prod = Z(1)
      i = 0
      while i < parts.len {
         ;; parts are sorted by decreasing exponent already (j increases => exponent non-increasing)
         if j < parts.get(i).len { prod = prod * Z(parts.get(i).get(j)) }
         i = i + 1
      }
      inv = inv.append(prod)
      j = j + 1
   }
   ;; report ascending
   mut out = []
   i = inv.len - 1
   while i >= 0 { out = out.append(bigint_to_int(Z(inv.get(i))))  i = i - 1 }
   out
}

;; class number of a real quadratic field (fundamental discriminant d > 0)
fn quad_real_class_number(any d0) int {
   def bigint d = Z(d0)
   def int dn = bigint_to_int(d)
   def prec = 80 + 4 * bigint_bit_length(d)
   def eps = quad_fundamental_unit(d)
   def R = quad_regulator(d, prec)
   def pi = arb_const_pi(prec)
   mut s = arb_zero()
   mut a = 1
   def half = (dn - 1) / 2
   while a <= half {
      def k = kronecker(d, Z(a))
      if k != 0 {
         def ang = arb_div(arb_mul_si(pi, a, prec), arb_set_si(dn), prec)
         def ls = arb_log(arb_sin(ang, prec), prec)
         if k > 0 { s = arb_sub(s, ls, prec) } else { s = arb_add(s, ls, prec) }
      }
      a = a + 1
   }
   def hq = arb_div(s, R, prec)
   def nearest = arb_floor_bigint(arb_add(hq, arb_div(arb_one(), arb_set_si(2), prec), prec))
   bigint_to_int(nearest)
}
