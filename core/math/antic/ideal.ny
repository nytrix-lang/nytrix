;; Keywords: antic ideal quadratic form composition prime decomposition norm valuation
;; Ideals of quadratic number fields as primitive binary quadratic forms (a, b, c)
;; with discriminant D = b^2 - 4ac, plus prime decomposition and valuations.
;; References:
;; - core.math.nt
;; - Cohen, A Course in Computational Algebraic Number Theory, ch. 5
module core.math.antic.ideal(qf_new, qf_disc, qf_is_primitive, qf_reduce, qf_compose, qf_square, qf_pow, qf_inverse, qf_identity,
   qf_eq, qf_to_str, qf_order, qf_prime_form, quad_prime_decomposition, quad_ideal_norm, quad_ideal_valuation_int,
   qf_fdiv, qf_basis_hnf)
use core
use core.math.nt

fn qf_fdiv(bigint x, bigint y) bigint {
   "Returns the floor quotient of two integers."
   def bigint q = x / y
   def bigint r = x - q * y
   if r != Z(0) && ((r < Z(0)) != (y < Z(0))) { return q - Z(1) }
   q
}

fn _f(list l, int i) bigint { Z(l.get(i)) }

fn qf_new(any a, any b, any c) list {
   "Constructs a binary quadratic form from its coefficients."
   [Z(a), Z(b), Z(c)] }

fn qf_disc(list f) bigint {
   "Returns the discriminant of a binary quadratic form."
   def bigint b = _f(f, 1)
   def bigint ac = _f(f, 0) * _f(f, 2)
   b * b - Z(4) * ac
}

fn qf_is_primitive(list f) bool {
   "Reports whether the form coefficients have gcd one."
   gcd(gcd(_f(f, 0), _f(f, 1)), _f(f, 2)) == Z(1) }

fn qf_eq(list f, list g) bool {
   "Reports whether two forms have identical coefficients."
   _f(f, 0) == _f(g, 0) && _f(f, 1) == _f(g, 1) && _f(f, 2) == _f(g, 2) }

fn qf_to_str(list f) str {
   "(" + bigint_to_str(_f(f, 0)) + ", " + bigint_to_str(_f(f, 1)) + ", " + bigint_to_str(_f(f, 2)) + ")"
}

;; principal form of discriminant d
fn qf_identity(any d0) list {
   def bigint d = Z(d0)
   if d % Z(4) == Z(0) { return [Z(1), Z(0), (Z(0) - d) / Z(4)] }
   [Z(1), Z(1), (Z(1) - d) / Z(4)]
}

fn qf_inverse(list f) list {
   "Returns the inverse form by negating its middle coefficient."
   [_f(f, 0), Z(0) - _f(f, 1), _f(f, 2)] }

;; positive definite reduction (d < 0)
fn qf_reduce(list f0) list {
   def bigint d = qf_disc(f0)
   if d >= Z(0) { return _qf_reduce_indef(f0) }
   mut bigint a = _f(f0, 0)
   mut bigint b = _f(f0, 1)
   mut bigint c = _f(f0, 2)
   while true {
      ;; normalize b into (-a, a]
      def bigint k = qf_fdiv(a - b, Z(2) * a)
      b = b + Z(2) * a * k
      c = (b * b - d) / (Z(4) * a)
      if a > c {
         def bigint t = a
         a = c
         b = Z(0) - b
         c = t
      } else {
         if a == c && b < Z(0) { b = Z(0) - b }
         break
      }
   }
   [a, b, c]
}

;; indefinite: one reduction step cycle until reduced-ish (|sqrt d - 2|a|| < b < sqrt d); returns a reduced form
fn _qf_reduce_indef(list f0) list {
   def bigint d = qf_disc(f0)
   def bigint s = isqrt(d)
   mut bigint a = _f(f0, 0)
   mut bigint b = _f(f0, 1)
   mut bigint c = _f(f0, 2)
   mut it = 0
   while it < 100000 {
      it = it + 1
      def bigint aa = bigint_abs(a)
      ;; reduced iff 0 < b <= s and s - b < 2|a| <= s + b ... (Buchmann-Vollmer)
      if b > Z(0) && b <= s && s - b < Z(2) * aa && Z(2) * aa <= s + b { return [a, b, c] }
      ;; rho step: (a,b,c) -> (c, b', a') with b' = -b + 2 c k, |sqrt d - 2|c|| < b' < sqrt d
      def bigint cc = bigint_abs(c)
      mut bigint nb = Z(0)
      if cc > s {
         ;; b' = -b mod 2c with b' in (-|c|, |c|]
         def bigint r = qf_fdiv(Z(0) - b + cc, Z(2) * cc)
         nb = Z(0) - b + Z(2) * cc * r
      } else {
         def bigint k = qf_fdiv(s + b, Z(2) * cc)
         nb = Z(2) * cc * k - b
      }
      def bigint nc = (nb * nb - d) / (Z(4) * c)
      a = c
      b = nb
      c = nc
   }
   [a, b, c]
}

;; Composition of primitive forms of the same discriminant (Cohen Alg. 5.4.7), then reduction
fn qf_compose(list f1, list f2) list {
   mut bigint a1 = _f(f1, 0)
   mut bigint b1 = _f(f1, 1)
   mut bigint a2 = _f(f2, 0)
   mut bigint b2 = _f(f2, 1)
   mut bigint c2 = _f(f2, 2)
   if a1 > a2 && a1 > Z(0) && a2 > Z(0) {
      a1 = _f(f2, 0)
      b1 = _f(f2, 1)
      a2 = _f(f1, 0)
      b2 = _f(f1, 1)
      c2 = _f(f1, 2)
   }
   def bigint s = (b1 + b2) / Z(2)
   def bigint n = b2 - s
   mut bigint y1 = Z(0)
   mut bigint d = Z(0)
   if a2 % a1 == Z(0) {
      y1 = Z(0)
      d = a1
   } else {
      def l = xgcd(a2, a1)
      d = Z(l.get(0))
      y1 = Z(l.get(1))
   }
   mut bigint y2 = Z(0)
   mut bigint x2 = Z(0)
   mut bigint d1 = Z(0)
   if s % d == Z(0) {
      y2 = Z(-1)
      x2 = Z(0)
      d1 = d
   } else {
      def l2 = xgcd(s, d)
      d1 = Z(l2.get(0))
      x2 = Z(l2.get(1))
      y2 = Z(0) - Z(l2.get(2))
   }
   def bigint v1 = a1 / d1
   def bigint v2 = a2 / d1
   def bigint rr = y1 * y2 * n - x2 * c2
   mut bigint r = rr % v1
   if r < Z(0) { r = r + v1 }
   def bigint b3 = b2 + Z(2) * v2 * r
   def bigint a3 = v1 * v2
   def bigint c3 = (c2 * d1 + r * (b2 + v2 * r)) / v1
   qf_reduce([a3, b3, c3])
}

fn qf_square(list f) list { qf_compose(f, f) }

fn qf_pow(list f, any e0) list {
   "Raises a form to an integer power in its class group."
   mut bigint e = Z(e0)
   def d = qf_disc(f)
   if e < Z(0) { return qf_pow(qf_inverse(f), Z(0) - e) }
   mut res = qf_reduce(qf_identity(d))
   mut base = qf_reduce(f)
   while e > Z(0) {
      if e % Z(2) == Z(1) { res = qf_compose(res, base) }
      e = e / Z(2)
      if e > Z(0) { base = qf_square(base) }
   }
   res
}

;; order of a form in the class group by repeated multiplication (bounded)
fn qf_order(list f, int limit) int {
   def id = qf_reduce(qf_identity(qf_disc(f)))
   mut g = qf_reduce(f)
   mut k = 1
   while !qf_eq(g, id) && k <= limit {
      g = qf_compose(g, qf_reduce(f))
      k = k + 1
   }
   if k > limit { return -1 }
   k
}

;; form (p, b, c) for a prime p with b^2 = D mod 4p, or [] when p is inert
fn qf_prime_form(any p0, any d0) list {
   def bigint p = Z(p0)
   def bigint d = Z(d0)
   if p == Z(2) {
      def dm = d % Z(8)
      mut b = Z(0)
      if d % Z(2) != Z(0) { b = Z(1) }
      if d % Z(4) == Z(0) {
         b = Z(0)
      }
      if (b * b - d) % Z(8) != Z(0) { return [] }
      return qf_reduce([Z(2), b, (b * b - d) / Z(8)])
   }
   def k = kronecker(d, p)
   if k == -1 { return [] }
   def bigint r = tonelli_shanks(d % p, p)
   if r < Z(0) { return [] }
   mut bigint b = r
   if (b % Z(2)) != (d % Z(2)) && (b % Z(2)) != ((Z(0) - d) % Z(2)) { b = p - b }
   if (b * b - d) % (Z(4) * p) != Z(0) { b = p - b }
   qf_reduce([p, b, (b * b - d) / (Z(4) * p)])
}

;; Decomposition of the rational prime p in the quadratic order of discriminant d (fundamental):
;; returns [type, forms] with type "split" | "inert" | "ramified"
fn quad_prime_decomposition(any p0, any d0) list {
   def bigint p = Z(p0)
   def bigint d = Z(d0)
   def k = kronecker(d, p)
   if k == 0 { return ["ramified", [qf_prime_form(p, d)]] }
   if k == -1 { return ["inert", []] }
   def f = qf_prime_form(p, d)
   ["split", [f, qf_inverse(f)]]
}

fn quad_ideal_norm(list f) bigint { _f(f, 0) }

;; p-adic valuation of an integer
fn quad_ideal_valuation_int(any n0, any p0) int {
   mut bigint n = bigint_abs(Z(n0))
   def bigint p = Z(p0)
   if n == Z(0) { return -1 }
   mut v = 0
   while n % p == Z(0) {
      n = n / p
      v = v + 1
   }
   v
}

;; Z-basis of the ideal as [a, (b + sqrt D)/2]: returns [a, b]
fn qf_basis_hnf(list f) list { [_f(f, 0), _f(f, 1)] }
