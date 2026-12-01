;; Keywords: ecpp elliptic curve primality proving atkin morain complex multiplication certificate
;; Atkin-Morain ECPP in pure Ny: Hilbert class polynomials come from core.math.cm.hilbert
;; (ball arithmetic), curves from CM roots mod N, certificates are
;; [N, a, b, m, q, Qx, Qy] chains ending at a deterministic-Miller-Rabin-sized prime.
;; Reference:
;; - https://en.wikipedia.org/wiki/Elliptic_curve_primality
;; References:
;; - core.math.cm.hilbert
;; - core.math.crypto.factorization.primality
module core.math.crypto.factorization.ecpp(ecpp_prove, ecpp_verify, ecpp_is_prime, ecpp_step, ecpp_cert_str,
   ecpp_poly_roots_mod, ecpp_fundamental_discriminants, ecpp_ec_mul)
use core
use core.math.nt
use core.math.cm.hilbert

fn _rand_mod(bigint n) bigint { Z(bigint_random_bits(bigint_bit_length(n) + 64)) % n }

fn _g(list l, int i) bigint { Z(l.get(i)) }

def _ECPP_SMALL = 18446744073709551616

;; ---- curve arithmetic over Z/N (affine). [] = infinity, [g] = factor g found ----

fn _ec_add(list p, list q, bigint a, bigint n) list {
   if p.len == 0 { return q }
   if q.len == 0 { return p }
   if p.len == 1 { return p }
   if q.len == 1 { return q }
   def bigint x1 = _g(p, 0)
   def bigint y1 = _g(p, 1)
   def bigint x2 = _g(q, 0)
   def bigint y2 = _g(q, 1)
   mut bigint num = Z(0)
   mut bigint den = Z(0)
   if x1 == x2 {
      if (y1 + y2) % n == Z(0) { return [] }
      num = (Z(3) * x1 * x1 + a) % n
      den = (Z(2) * y1) % n
   } else {
      num = (y2 - y1) % n
      den = (x2 - x1) % n
   }
   if den < Z(0) { den = den + n }
   def g = gcd(den, n)
   if g != Z(1) { return [g] }
   def lam = (num * inverse_mod(den, n)) % n
   mut bigint x3 = (lam * lam - x1 - x2) % n
   if x3 < Z(0) { x3 = x3 + n }
   mut bigint y3 = (lam * (x1 - x3) - y1) % n
   if y3 < Z(0) { y3 = y3 + n }
   [x3, y3]
}

fn ecpp_ec_mul(any k, list p, bigint a, bigint n) list {
   mut r = []
   mut base = p
   mut bigint e = Z(k)
   while e > Z(0) {
      if e % Z(2) == Z(1) {
         r = _ec_add(r, base, a, n)
         if r.len == 1 { return r }
      }
      e = e / Z(2)
      if e > Z(0) {
         base = _ec_add(base, base, a, n)
         if base.len == 1 { return base }
      }
   }
   r
}

;; ---- polynomials over Z/N (ascending lists of Z) ---------------------------------

fn _pm_trim(list p) list {
   mut n = p.len
   while n > 1 && _g(p, n - 1) == Z(0) { n = n - 1 }
   if n == p.len { return p }
   mut r = []
   mut i = 0
   while i < n { r = r.append(_g(p, i))  i = i + 1 }
   r
}

fn _pm_mulmod(list a, list b, list f, bigint n) list {
   def da = a.len
   def db = b.len
   mut r = []
   mut k = 0
   while k < da + db - 1 { r = r.append(Z(0))  k = k + 1 }
   mut i = 0
   while i < da {
      mut j = 0
      while j < db {
         r = r.set(i + j, (_g(r, i + j) + _g(a, i) * _g(b, j)) % n)
         j = j + 1
      }
      i = i + 1
   }
   _pm_rem(r, f, n)
}

;; remainder of a by monic-or-invertible-lead f
fn _pm_rem(list a0, list f, bigint n) list {
   def df = f.len - 1
   if df <= 0 { return [Z(0)] }
   def bigint linv = inverse_mod(_g(f, df), n)
   mut a = a0
   mut i = a.len - 1
   while i >= df {
      def bigint c = _g(a, i)
      if c != Z(0) {
         def m = (c * linv) % n
         mut j = 0
         while j <= df {
            def idx = i - df + j
            mut v = (_g(a, idx) - m * _g(f, j)) % n
            if v < Z(0) { v = v + n }
            a = a.set(idx, v)
            j = j + 1
         }
      }
      i = i - 1
   }
   mut r = []
   mut k = 0
   while k < df { r = r.append(_g(a, k))  k = k + 1 }
   _pm_trim(r)
}

fn _pm_gcd(list a, list b, bigint n) list {
   mut x = _pm_trim(a)
   mut y = _pm_trim(b)
   while !(y.len == 1 && _g(y, 0) == Z(0)) {
      def r = _pm_rem(x, y, n)
      x = y
      y = r
   }
   ;; make monic
   def inv = inverse_mod(_g(x, x.len - 1), n)
   mut out = []
   mut i = 0
   while i < x.len { out = out.append((_g(x, i) * inv) % n)  i = i + 1 }
   out
}

fn _pm_powmod(list base, bigint e, list f, bigint n) list {
   mut r = [Z(1)]
   mut b = _pm_rem(base, f, n)
   mut k = Z(e)
   while k > Z(0) {
      if k % Z(2) == Z(1) { r = _pm_mulmod(r, b, f, n) }
      k = k / Z(2)
      if k > Z(0) { b = _pm_mulmod(b, b, f, n) }
   }
   r
}

fn _pm_sub1(list a, bigint c, bigint n) list {
   mut r = []
   mut i = 0
   while i < a.len { r = r.append(_g(a, i))  i = i + 1 }
   if r.len == 0 { r = [Z(0)] }
   mut v = (_g(r, 0) - c) % n
   if v < Z(0) { v = v + n }
   r = r.set(0, v)
   _pm_trim(r)
}

;; one root of f in F_N per call attempt (N odd prime); returns -1 if none
fn _pm_find_root(list f0, bigint n) bigint {
   mut f = f0
   if f.len == 2 {
      def inv = inverse_mod(_g(f, 1), n)
      return (n - (_g(f, 0) * inv) % n) % n
   }
   mut tries = 0
   while tries < 200 {
      def a = _rand_mod(n)
      ;; g = gcd((x+a)^((N-1)/2) - 1, f)
      def base = [a, Z(1)]
      def pw = _pm_powmod(base, (n - Z(1)) / Z(2), f, n)
      def t = _pm_sub1(pw, Z(1), n)
      if !(t.len == 1 && _g(t, 0) == Z(0)) {
         def g = _pm_gcd(f, t, n)
         if g.len > 1 && g.len < f.len {
            ;; recurse into the smaller factor
            def r = _pm_find_root(g, n)
            if r != Z(-1) { return r }
         }
      }
      tries = tries + 1
   }
   Z(-1)
}

;; roots of a polynomial in F_N: first take the part dividing x^N - x
fn ecpp_poly_roots_mod(list h, any n0) bigint {
   def bigint n = Z(n0)
   def hm = _pm_trim_mod(h, n)
   if hm.len == 1 { return Z(-1) }
   if hm.len == 2 { return _pm_find_root(hm, n) }
   def xn = _pm_powmod([Z(0), Z(1)], n, hm, n)
   ;; xn - x
   mut d = []
   mut i = 0
   while i < 2 || i < xn.len {
      mut v = Z(0)
      if i < xn.len { v = _g(xn, i) }
      if i == 1 { v = (v - Z(1)) % n  if v < Z(0) { v = v + n } }
      d = d.append(v)
      i = i + 1
   }
   d = _pm_trim(d)
   if d.len == 1 && _g(d, 0) == Z(0) { return _pm_find_root(hm, n) }
   def g = _pm_gcd(hm, d, n)
   if g.len == 1 { return Z(-1) }
   _pm_find_root(g, n)
}

fn _pm_trim_mod(list h, bigint n) list {
   mut r = []
   mut i = 0
   while i < h.len {
      mut v = Z(_g(h, i)) % n
      if v < Z(0) { v = v + n }
      r = r.append(v)
      i = i + 1
   }
   _pm_trim(r)
}

;; ---- discriminants ------------------------------------------------------------------

fn _squarefree(int n) bool {
   mut p = 2
   while p * p <= n {
      if n % (p * p) == 0 { return false }
      p = p + 1
   }
   true
}

fn _is_fund(int d) bool {
   if d >= 0 { return false }
   def m = 0 - d
   if d % 4 == -3 || d % 4 == 1 { return _squarefree(m) }
   if d % 4 == 0 {
      def q = d / 4
      if q % 4 == -1 || q % 4 == 3 { return _squarefree(0 - q) }
      if q % 4 == -2 || q % 4 == 2 { return _squarefree(0 - q) }
   }
   false
}

;; fundamental discriminants D < -4 with class number <= hmax and |D| <= dmax, sorted by (h, |D|)
fn ecpp_fundamental_discriminants(int hmax, int dmax) list {
   mut byh = []
   mut h = 1
   while h <= hmax { byh = byh.append([])  h = h + 1 }
   mut m = 5
   while m <= dmax {
      def d = 0 - m
      if _is_fund(d) {
         def hh = cm_class_number(d)
         if hh <= hmax { byh = byh.set(hh - 1, byh.get(hh - 1).append(d)) }
      }
      m = m + 1
   }
   mut out = []
   h = 0
   while h < hmax {
      mut i = 0
      while i < byh.get(h).len { out = out.append(byh.get(h).get(i))  i = i + 1 }
      h = h + 1
   }
   out
}

;; ---- one ECPP step -------------------------------------------------------------------

;; Cornacchia: t with 4N = t^2 + |D| y^2, or -1
fn _cornacchia4(int d, bigint n) bigint {
   def dm = Z(d) % n
   def r = tonelli_shanks(dm, n)
   if r < Z(0) { return Z(-1) }
   mut bigint x0 = r
   if (x0 - Z(d)) % Z(2) != Z(0) { x0 = n - x0 }
   def x0sq = x0 * x0
   def chk = (x0sq - Z(d)) % (Z(4) * n)
   if chk != Z(0) { return Z(-1) }
   mut bigint a = Z(2) * n
   mut bigint b = x0
   def lim = isqrt(Z(4) * n)
   while b > lim {
      def t = a % b
      a = b
      b = t
   }
   def bsq = b * b
   def rem = Z(4) * n - bsq
   def dd = Z(0) - Z(d)
   if rem < Z(0) || rem % dd != Z(0) { return Z(-1) }
   def y2 = rem / dd
   def y = isqrt(y2)
   if y * y != y2 { return Z(-1) }
   b
}

fn _small_factor_split(bigint m, int bound) list {
   ;; returns [k, q] with m = k*q after removing prime factors <= bound
   mut bigint q = Z(m)
   mut bigint k = Z(1)
   mut p = 2
   while p <= bound {
      while q % Z(p) == Z(0) && q > Z(p) {
         q = q / Z(p)
         k = k * Z(p)
      }
      p = (p == 2) ? 3 : p + 2
    }
   [k, q]
}

fn _q_bound(bigint n) bigint {
   ;; q must exceed (N^(1/4) + 1)^2
   def r4 = nth_root(Z(n), 4)
   (r4 + Z(2)) * (r4 + Z(2))
}

;; Try to find one certificate step for N (N odd, not tiny). Returns [] on failure.
fn _cmp_cand(list a, list b) bool { _g(a, 2) < _g(b, 2) }

;; Build the curve for candidate [d, m, q]; returns a certificate step or [].
fn _ecpp_build(bigint n, list cand) list {
   def d = cand.get(0)
   def bigint m = _g(cand, 1)
   def bigint q = _g(cand, 2)
   def hp = cm_hilbert_poly(d)
   if hp.len == 0 { return [] }
   def bigint j = ecpp_poly_roots_mod(hp, n)
   if j < Z(0) { return [] }
   def bigint jj = j % n
   def bigint den = (Z(1728) - jj) % n
   if jj == Z(0) || den == Z(0) { return [] }
   def bigint kk = (jj * inverse_mod(den, n)) % n
   def bigint a0 = (Z(3) * kk) % n
   def bigint b0 = (Z(2) * kk) % n
   mut bigint g = Z(2)
   while jacobi(g, n) != -1 { g = g + Z(1) }
   def bigint g2 = (g * g) % n
   def bigint g3 = (g2 * g) % n
   def bigint aT = (a0 * g2) % n
   def bigint bT = (b0 * g3) % n
   def bigint qq = m / q
   mut ci = 0
   while ci < 2 {
      def bigint a = (ci == 0) ? a0 : aT
      def bigint b = (ci == 0) ? b0 : bT
      ci = ci + 1
      mut tr = 0
      while tr < 12 {
         tr = tr + 1
         def bigint x = _rand_mod(n)
         def bigint rhs = (x * x * x + a * x + b) % n
         def bigint y = tonelli_shanks(rhs, n)
         if y < Z(0) { continue }
         def p = [x, y]
         def mp = ecpp_ec_mul(m, p, a, n)
         if mp.len == 1 { return [] }
         if mp.len != 0 { break }
         def qpt = ecpp_ec_mul(qq, p, a, n)
         if qpt.len == 1 { return [] }
         if qpt.len == 0 { continue }
         return [n, a, b, m, q, _g(qpt, 0), _g(qpt, 1)]
      }
   }
   []
}

;; Try to find one certificate step for N (N odd, not tiny). Returns [] on failure.
fn ecpp_step(any n0, list discs, int start) list {
   def bigint n = Z(n0)
   def bound = _q_bound(n)
   mut cands = []
   mut di = start
   while di < discs.len && cands.len < 6 {
      def d = discs.get(di)
      di = di + 1
      if jacobi(Z(d), n) != 1 { continue }
      def bigint t = _cornacchia4(d, n)
      if t < Z(0) { continue }
      mut oi = 0
      while oi < 2 {
         def bigint m = (oi == 0) ? (n + Z(1) - t) : (n + Z(1) + t)
         oi = oi + 1
         def split = _small_factor_split(m, 30000)
         def bigint q = _g(split, 1)
         if q > bound && q * Z(2) <= m && is_prime(q) { cands = cands.append([d, m, q]) }
      }
   }
   ;; smallest q first (insertion sort on q)
   mut order = []
   mut i = 0
   while i < cands.len {
      mut pos = order.len
      mut k = 0
      while k < order.len {
         if _g(cands.get(i), 2) < _g(order.get(k), 2) { pos = k  break }
         k = k + 1
      }
      mut out = []
      mut w = 0
      while w < pos { out = out.append(order.get(w))  w = w + 1 }
      out = out.append(cands.get(i))
      while w < order.len { out = out.append(order.get(w))  w = w + 1 }
      order = out
      i = i + 1
   }
   i = 0
   while i < order.len {
      def r = _ecpp_build(n, order.get(i))
      if r.len != 0 { return r }
      i = i + 1
   }
   []
}

;; ---- prove / verify ----------------------------------------------------------------------

fn ecpp_prove(any n0) list {
   "Prove n prime. Returns the certificate chain (list of [N,a,b,m,q,Qx,Qy]) or [] when n is composite, tiny or no step was found."
   mut n = Z(n0)
   mut cert = []
   if !is_prime(n) { return [] }
   def discs = ecpp_fundamental_discriminants(8, 2500)
   while n > Z(_ECPP_SMALL) {
      def step = ecpp_step(n, discs, 0)
      if step.len == 0 { return [] }
      cert = cert.append(step)
      n = _g(step, 4)
   }
   cert
}

fn ecpp_verify(list cert) bool {
   "Verify a certificate chain: each q is proven prime by the next link; last q is below 2^64 and checked deterministically."
   if cert.len == 0 { return false }
   mut i = 0
   while i < cert.len {
      def c = cert.get(i)
      def n = Z(c.get(0))
      def a = Z(c.get(1))
      def b = Z(c.get(2))
      def m = Z(c.get(3))
      def q = Z(c.get(4))
      def qx = Z(c.get(5))
      def qy = Z(c.get(6))
      if n % Z(2) == Z(0) || n < Z(5) { return false }
      if gcd(n, Z(6)) != Z(1) { return false }
      def disc = (Z(4) * a * a * a + Z(27) * b * b) % n
      if gcd(disc, n) != Z(1) { return false }
      ;; Q on the curve
      if (qy * qy - (qx * qx * qx + a * qx + b)) % n != Z(0) { return false }
      if q <= _q_bound(n) { return false }
      if m % q != Z(0) { return false }
      ;; q Q = O with no non-invertible step, and Q != O (it is an affine point)
      def r = ecpp_ec_mul(q, [qx, qy], a, n)
      if r.len != 0 { return false }
      ;; chain: q is the next N
      if i + 1 < cert.len {
         if Z(cert.get(i + 1).get(0)) != q { return false }
      } else {
         if q > Z(_ECPP_SMALL) || !is_prime(q) { return false }
      }
      i = i + 1
   }
   true
}

fn ecpp_is_prime(any n) bool {
   "Primality with proof: true only if an ECPP certificate (or deterministic MR for n < 2^64) verifies."
   def nn = Z(n)
   if nn < Z(2) { return false }
   if nn <= Z(_ECPP_SMALL) { return is_prime(nn) }
   def c = ecpp_prove(nn)
   ecpp_verify(c)
}

fn ecpp_cert_str(list cert) str {
   mut s = ""
   mut i = 0
   while i < cert.len {
      def c = cert.get(i)
      s = s + "N=" + bigint_to_str(Z(c.get(0))) + " m=" + bigint_to_str(Z(c.get(3))) + " q=" + bigint_to_str(Z(c.get(4))) + "\n"
      i = i + 1
   }
   s
}
