;; Keywords: antic order quadratic conductor discriminant index maximal
;; Orders in quadratic number fields: O_f = Z + f*O_K with discriminant f^2 * D_K.
;; References:
;; - core.math.antic.ideal
module core.math.antic.nzord(quad_fundamental_disc, quad_conductor, quad_order_disc, quad_order_index, quad_order_basis,
   quad_is_fundamental, quad_maximal_order_disc, quad_squarefree_part)
use core
use core.math.nt

;; squarefree part of an integer (sign kept)
fn quad_squarefree_part(any n0) bigint {
   def bigint n = Z(n0)
   def bigint a = bigint_abs(n)
   mut bigint sf = Z(1)
   def fs = factor(a)
   mut i = 0
   while i < fs.len {
      def bigint p = Z(fs.get(i).get(0))
      def e = bigint_to_int(Z(fs.get(i).get(1)))
      if e % 2 == 1 { sf = sf * p }
      i = i + 1
   }
   if n < Z(0) { return Z(0) - sf }
   sf
}

;; discriminant of the maximal order of Q(sqrt(n))
fn quad_fundamental_disc(any n0) bigint {
   def bigint s = quad_squarefree_part(n0)
   def bigint m = s % Z(4)
   if m == Z(1) || m == Z(-3) { return s }
   Z(4) * s
}

fn quad_is_fundamental(any d0) bool {
   def bigint d = Z(d0)
   if d == Z(0) || d == Z(1) { return false }
   quad_fundamental_disc(d) == d
}

;; conductor f with d = f^2 * D_K
fn quad_conductor(any d0) bigint {
   def bigint d = Z(d0)
   def bigint dk = quad_fundamental_disc(d)
   def bigint q = d / dk
   isqrt(q)
}

fn quad_order_disc(any dk0, any f0) bigint { Z(dk0) * Z(f0) * Z(f0) }

fn quad_order_index(any d0) bigint { quad_conductor(d0) }

fn quad_maximal_order_disc(any d0) bigint { quad_fundamental_disc(d0) }

;; Z-basis of the order of discriminant d: [1, (d + sqrt d)/2] given as [[1,0],[d mod 2 stuff]] -> returns [d mod 2, "w=(b+sqrt d)/2"]
fn quad_order_basis(any d0) list {
   def bigint d = Z(d0)
   mut b = Z(0)
   if d % Z(2) != Z(0) { b = Z(1) }
   ;; omega = (b + sqrt d)/2, minimal polynomial x^2 - b x + (b^2 - d)/4
   [Z(1), b, (b * b - d) / Z(4)]
}
