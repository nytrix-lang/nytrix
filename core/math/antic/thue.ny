;; Keywords: antic thue equation binary form diophantine search
;; Thue equations F(x, y) = m for a binary form of degree >= 3.
;; thue_solve enumerates |y| <= bound and recovers x from certified real-root isolation of
;; F(x, y) - m followed by exact verification, so every returned pair is a true solution.
;; Completeness holds only inside the search box; Baker-type bounds are not implemented.
;; References:
;; - core.math.arbpoly
module core.math.antic.thue(thue_solve, thue_eval)
use core
use core.math.nt
use core.math.arb
use core.math.arbpoly
use core.math.antic.nf

;; form coefficients c[0..n]: F(x, y) = sum c[i] x^(n-i) y^i
fn thue_eval(list c, any x0, any y0) bigint {
   def n = c.len - 1
   def bigint x = Z(x0)
   def bigint y = Z(y0)
   mut bigint r = Z(0)
   mut i = 0
   while i <= n {
      def bigint t = Z(c.get(i)) * bigint_pow(x, Z(n - i)) * bigint_pow(y, Z(i))
      r = r + t
      i = i + 1
   }
   r
}

fn thue_solve(list c, any m0, int bound) list {
   def bigint m = Z(m0)
   def n = c.len - 1
   mut sols = []
   mut y = 0 - bound
   while y <= bound {
      ;; polynomial in x (ascending): coefficient of x^(n-i) is c[i] y^i, constant shifted by -m
      mut coef = []
      mut k = 0
      while k <= n { coef = coef.append(Z(0))  k = k + 1 }
      mut i = 0
      while i <= n {
         def bigint t = Z(c.get(i)) * bigint_pow(Z(y), Z(i))
         coef = coef.set(n - i, t)
         i = i + 1
      }
      coef = coef.set(0, Z(coef.get(0)) - m)
      ;; strip leading zeros
      mut deg = n
      while deg > 0 && Z(coef.get(deg)) == Z(0) { deg = deg - 1 }
      if deg >= 1 {
         mut pc = []
         i = 0
         while i <= deg { pc = pc.append(Z(coef.get(i)))  i = i + 1 }
         if nf_squarefree_ok(pc) {
            def roots = arb_poly_isolate_real_roots(arb_poly_from_bigints(pc), 64)
            mut r = 0
            while r < roots.len {
               def ball = arb_poly_refine_root(arb_poly_from_bigints(pc), roots.get(r), 64)
               def cand = arb_trunc_bigint(arb_add(ball, arb_set_mul_2exp(arb_one(), -1), 128))
               ;; try neighbours of the rounded value
               mut dx = 0 - 1
               while dx <= 1 {
                  def bigint x = Z(cand) + Z(dx)
                  if thue_eval(c, x, Z(y)) == m {
                     if !_seen(sols, x, y) { sols = sols.append([x, Z(y)]) }
                  }
                  dx = dx + 1
               }
               r = r + 1
            }
         } else {
            ;; non-squarefree in x: brute force a small window around 0
            mut xs = 0 - 200
            while xs <= 200 {
               if thue_eval(c, Z(xs), Z(y)) == m && !_seen(sols, Z(xs), y) { sols = sols.append([Z(xs), Z(y)]) }
               xs = xs + 1
            }
         }
      } else if deg == 0 && Z(coef.get(0)) == Z(0) {
         ;; identically zero in x for this y (degenerate), skip
      }
      y = y + 1
   }
   sols
}

fn nf_squarefree_ok(list pc) bool {
   mut d = pc
   mut i = 1
   mut der = []
   while i < pc.len { der = der.append(Z(pc.get(i)) * Z(i))  i = i + 1 }
   if der.len == 0 { return false }
   def g = gcd_poly_nonzero(pc, der)
   g
}

;; true when the polynomial and its derivative are coprime over Q (checked via resultant sign)
fn gcd_poly_nonzero(list a, list b) bool {
   ;; use the discriminant from antic.nf lazily: nonzero discriminant <=> squarefree
   def d = _disc(a)
   d != Z(0)
}

fn _disc(list a) bigint { nf_poly_disc(a) }

fn _seen(list sols, bigint x, int y) bool {
   mut i = 0
   while i < sols.len {
      if Z(sols.get(i).get(0)) == x && Z(sols.get(i).get(1)) == Z(y) { return true }
      i = i + 1
   }
   false
}
