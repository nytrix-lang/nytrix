;; Keywords: integer modular-arithmetic math
;; Integer arithmetic, modular arithmetic, roots, divisibility, and number conversion.
;; References:
;; - core.math
module core.math.integer(Z, ZZ, Int, Integer, is_bigint, bigint, gcd, lcm, xgcd, egcd, extended_gcd, bezout_coefficients, igcd, ilcm, mod, inverse_mod)
use core.math.big

fn Z(any n) bigint { bigint(n) }

fn ZZ(any n) bigint { Z(n) }

fn Int(any n) bigint { Z(n) }

fn Integer(any n) bigint { Z(n) }

fn _abs_z(any x) bigint {
   def z = Z(x)
   z < Z(0) ? Z(0) - z : z
}

fn gcd(any a, any b) bigint {
   "Greatest common divisor(non-negative), computed by the native BigInt runtime."
   Z(__bigint_gcd(Z(a), Z(b)))
}

fn lcm(any a, any b) bigint {
   "Least common multiple(non-negative)."
   def za = Z(a)
   def zb = Z(b)
   if za == Z(0) || zb == Z(0) { return Z(0) }
   _abs_z((za / gcd(za, zb)) * zb)
}

fn igcd(int a, int b) int {
   "Greatest common divisor of two machine integers(non-negative)."
   mut int x = a
   mut int y = b
   if x < 0 { x = 0 - x }
   if y < 0 { y = 0 - y }
   while y != 0 {
      def t = x % y
      x = y
      y = t
   }
   x
}

fn ilcm(int a, int b) int {
   "Least common multiple of two machine integers(non-negative)."
   if a == 0 || b == 0 { return 0 }
   def p = (a / igcd(a, b)) * b
   if p < 0 { return 0 - p }
   p
}

fn mod(any a, any b) bigint {
   "Returns a non-negative modular remainder."
   def bb = Z(b)
   if bb == Z(0) { return Z(0) }
   mut r = Z(a) % bb
   if r < Z(0) { r = r + _abs_z(bb) }
   r
}

fn xgcd(any a, any b) list {
   "Extended GCD: returns [g, u, v] with a*u + b*v = g and g >= 0(native BigInt runtime)."
   __bigint_xgcd(Z(a), Z(b))
}

fn egcd(any a, any b) list {
   "Extended GCD alias."
   xgcd(a, b)
}

fn extended_gcd(int a, int b) list {
   "Extended Euclid on machine ints. Returns [g, x, y] with a*x + b*y = g and g >= 0."
   if b == 0 { return a < 0 ? [0 - a, -1, 0] : [a, 1, 0] }
   def res = extended_gcd(b, a % b)
   def g = res[0]
   def x1 = res[1]
   def y1 = res[2]
   [g, y1, x1 - (a / b) * y1]
}

fn bezout_coefficients(int a, int b) list {
   "Returns [x, y] such that a*x + b*y = gcd(a, b)."
   def res = extended_gcd(a, b)
   [res[1], res[2]]
}

fn inverse_mod(any a, any m) bigint {
   "Computes a modular inverse when it exists."
   def mm = Z(m)
   if mm == Z(0) { return Z(0) }
   def eg = xgcd(a, mm)
   if _abs_z(eg.get(0, Z(0))) != Z(1) { return Z(0) }
   mod(eg.get(1, Z(0)), mm)
}
