;; Keywords: antic number field polynomial discriminant signature dedekind maximal order
;; Number fields given by an irreducible integer polynomial (ascending coefficients).
;; Provides discriminants, signature via certified real-root isolation, and Dedekind's
;; p-maximality criterion. Full integral bases beyond the monogenic case are not computed.
;; References:
;; - core.math.arbpoly
module core.math.antic.nf(nf_new, nf_degree, nf_poly_disc, nf_signature, nf_dedekind_pmaximal, nf_field_disc_info, nf_is_squarefree,
   nf_poly_mod_p, nf_ddf_degrees, nf_derivative)
use core
use core.math.nt
use core.math.arb
use core.math.arbpoly

fn _gi(list l, int i) int { l.get(i) }

fn nf_degree(list f) int {
   "Returns the degree of a polynomial defining a number field."
   f.len - 1 }

fn _bz(any n) bigint { Z(n) }

;; fraction-free determinant (Bareiss) of a square matrix of bigints
fn _det_bareiss(list m0) bigint {
   def n = m0.len
   mut m = []
   mut i = 0
   while i < n {
      mut row = []
      mut j = 0
      while j < n { row = row.append(Z(m0.get(i).get(j)))  j = j + 1 }
      m = m.append(row)
      i = i + 1
   }
   mut bigint prev = Z(1)
   mut sign = 1
   mut k = 0
   while k < n - 1 {
      if Z(m.get(k).get(k)) == Z(0) {
         mut sw = -1
         mut r = k + 1
         while r < n && sw < 0 { if Z(m.get(r).get(k)) != Z(0) { sw = r }  r = r + 1 }
         if sw < 0 { return Z(0) }
         def tmp = m.get(k)
         m = m.set(k, m.get(sw))
         m = m.set(sw, tmp)
         sign = 0 - sign
      }
      def bigint pivot = Z(m.get(k).get(k))
      i = k + 1
      while i < n {
         mut row = m.get(i)
         mut j = k + 1
         while j < n {
            def bigint v = (Z(m.get(i).get(j)) * pivot - Z(m.get(i).get(k)) * Z(m.get(k).get(j))) / prev
            row = row.set(j, v)
            j = j + 1
         }
         m = m.set(i, row)
         i = i + 1
      }
      prev = pivot
      k = k + 1
   }
   def bigint d = Z(m.get(n - 1).get(n - 1))
   if sign < 0 { return Z(0) - d }
   d
}

fn nf_derivative(list f) list {
   "Returns the formal derivative of an integer polynomial."
   mut r = []
   mut i = 1
   while i < f.len { r = r.append(Z(f.get(i)) * Z(i))  i = i + 1 }
   if r.len == 0 { return [Z(0)] }
   r
}

;; discriminant of the polynomial (ascending coefficients)
fn nf_poly_disc(list f) bigint {
   def n = f.len - 1
   if n < 1 { return Z(0) }
   if n == 1 { return Z(1) }
   def df = nf_derivative(f)
   def sz = 2 * n - 1
   ;; Sylvester matrix of f (deg n) and f' (deg n-1), descending coefficient rows
   mut m = []
   mut r = 0
   while r < n - 1 {
      mut row = []
      mut c = 0
      while c < sz { row = row.append(Z(0))  c = c + 1 }
      mut k = 0
      while k <= n { row = row.set(r + k, Z(f.get(n - k)))  k = k + 1 }
      m = m.append(row)
      r = r + 1
   }
   r = 0
   while r < n {
      mut row = []
      mut c = 0
      while c < sz { row = row.append(Z(0))  c = c + 1 }
      mut k = 0
      while k <= n - 1 { row = row.set(r + k, Z(df.get(n - 1 - k)))  k = k + 1 }
      m = m.append(row)
      r = r + 1
   }
   def bigint res = _det_bareiss(m)
   def bigint lead = Z(f.get(n))
   mut bigint d = res / lead
   if (n * (n - 1) / 2) % 2 == 1 { d = Z(0) - d }
   d
}

fn nf_is_squarefree(list f) bool {
   "Reports whether the polynomial has nonzero discriminant."
   nf_poly_disc(f) != Z(0) }

;; [r1, r2] of the algebra Q[x]/(f), f squarefree
fn nf_signature(list f) list {
   "Returns the real and complex signature of the number field."
   def n = f.len - 1
   def roots = arb_poly_isolate_real_roots(arb_poly_from_bigints(f), 64)
   def r1 = roots.len
   [r1, (n - r1) / 2]
}

;; ---- polynomials over F_p with small p (ascending int lists) ------------------------
fn _pnorm(list a) list {
   mut n = a.len
   while n > 1 && _gi(a, n - 1) == 0 { n = n - 1 }
   if n == a.len { return a }
   mut r = []
   mut i = 0
   while i < n { r = r.append(_gi(a, i))  i = i + 1 }
   r
}

fn nf_poly_mod_p(list f, int p) list {
   "Reduces an integer polynomial to coefficients modulo p."
   mut r = []
   mut i = 0
   while i < f.len {
      def bigint v = Z(_gi(f, i)) % Z(p)
      mut w = bigint_to_int(v)
      if w < 0 { w = w + p }
      r = r.append(w)
      i = i + 1
   }
   _pnorm(r)
}

fn _pinv(int a, int p) int {
   mut r = 1
   mut base = a % p
   mut e = p - 2
   while e > 0 {
      if e % 2 == 1 { r = (r * base) % p }
      base = (base * base) % p
      e = e / 2
   }
   r
}

fn _pdivmod(list a0, list b, int p) list {
   ;; `set` mutates in place; work on a copy so the dividend survives
   ;; (_pnorm can hand back the caller's own list).
   mut a = clone(a0)
   def db = b.len - 1
   def inv = _pinv(_gi(b, db), p)
   mut q = []
   mut k = 0
   while k <= a.len - 1 - db && a.len - 1 >= db { q = q.append(0)  k = k + 1 }
   mut i = a.len - 1
   while i >= db && a.len - 1 >= db {
      def c = _gi(a, i)
      if c != 0 {
         def m = (c * inv) % p
         q = q.set(i - db, m)
         mut j = 0
         while j <= db {
            mut v = (_gi(a, i - db + j) - m * _gi(b, j)) % p
            if v < 0 { v = v + p }
            a = a.set(i - db + j, v)
            j = j + 1
         }
      }
      i = i - 1
   }
   mut r = []
   k = 0
   while k < db { r = r.append(_gi(a, k))  k = k + 1 }
   if r.len == 0 { r = [0] }
   [_pnorm(q), _pnorm(r)]
}

fn _pmul(list a, list b, int p) list {
   mut r = []
   mut k = 0
   while k < a.len + b.len - 1 { r = r.append(0)  k = k + 1 }
   mut i = 0
   while i < a.len {
      mut j = 0
      while j < b.len {
         r = r.set(i + j, (_gi(r, i + j) + _gi(a, i) * _gi(b, j)) % p)
         j = j + 1
      }
      i = i + 1
   }
   _pnorm(r)
}

fn _pgcd(list a, list b, int p) list {
   mut x = _pnorm(a)
   mut y = _pnorm(b)
   while !(y.len == 1 && _gi(y, 0) == 0) {
      def r = _pdivmod(x, y, p).get(1)
      x = y
      y = r
   }
   if x.len == 1 && _gi(x, 0) == 0 { return x }
   def inv = _pinv(_gi(x, x.len - 1), p)
   mut out = []
   mut i = 0
   while i < x.len { out = out.append((_gi(x, i) * inv) % p)  i = i + 1 }
   out
}

fn _pderiv(list f, int p) list {
   mut r = []
   mut i = 1
   while i < f.len { r = r.append((_gi(f, i) * i) % p)  i = i + 1 }
   if r.len == 0 { return [0] }
   _pnorm(r)
}

fn _ppth_root(list f, int p) list {
   mut r = []
   mut i = 0
   while i < f.len { r = r.append(_gi(f, i))  i = i + p }
   _pnorm(r)
}

;; product of the distinct monic irreducible factors of f mod p
fn _prad(list f0, int p) list {
   def f = _pnorm(f0)
   if f.len <= 1 { return [1] }
   def d = _pderiv(f, p)
   if d.len == 1 && _gi(d, 0) == 0 { return _prad(_ppth_root(f, p), p) }
   def c = _pgcd(f, d, p)
   def w = _pdivmod(f, c, p).get(0)
   if c.len <= 1 { return _pmonic(w, p) }
   def rc = _prad(c, p)
   def gg = _pgcd(w, rc, p)
   _pmonic(_pmul(w, _pdivmod(rc, gg, p).get(0), p), p)
}

fn _pmonic(list a, int p) list {
   def inv = _pinv(_gi(a, a.len - 1), p)
   mut out = []
   mut i = 0
   while i < a.len { out = out.append((_gi(a, i) * inv) % p)  i = i + 1 }
   out
}

;; Dedekind criterion: true iff Z[x]/(f) is maximal at the prime p
fn nf_dedekind_pmaximal(list f, int p) bool {
   def fb = nf_poly_mod_p(f, p)
   def g = _prad(fb, p)
   def h = _pdivmod(fb, g, p).get(0)
   ;; lifted product g*h over Z, then F = (f - g*h)/p
   mut gh = []
   mut k = 0
   while k < g.len + h.len - 1 { gh = gh.append(Z(0))  k = k + 1 }
   mut i = 0
   while i < g.len {
      mut j = 0
      while j < h.len {
         gh = gh.set(i + j, Z(gh.get(i + j)) + Z(g.get(i)) * Z(h.get(j)))
         j = j + 1
      }
      i = i + 1
   }
   mut fq = []
   k = 0
   while k < f.len {
      mut gv = Z(0)
      if k < gh.len { gv = Z(gh.get(k)) }
      def bigint diff = Z(f.get(k)) - gv
      fq = fq.append(diff / Z(p))
      k = k + 1
   }
   def fbar = nf_poly_mod_p(fq, p)
   def t = _pgcd(_pgcd(fbar, g, p), h, p)
   t.len == 1 && t.get(0) != 0
}

;; degrees of the irreducible factors of squarefree f mod p (distinct-degree factorization)
fn nf_ddf_degrees(list f0, int p) list {
   mut f = nf_poly_mod_p(f0, p)
   f = _pmonic(f, p)
   mut degs = []
   mut xp = [0, 1]
   mut d = 1
   while f.len - 1 >= 2 * d {
      ;; xp = x^(p^d) mod f
      mut e = p
      mut base = xp
      mut r = [1]
      while e > 0 {
         if e % 2 == 1 { r = _pdivmod(_pmul(r, base, p), f, p).get(1) }
         base = _pdivmod(_pmul(base, base, p), f, p).get(1)
         e = e / 2
      }
      xp = r
      mut diff = []
      mut i = 0
      while i < 2 || i < xp.len {
         mut v = 0
         if i < xp.len { v = _gi(xp, i) }
         if i == 1 { v = (v - 1 + p) % p }
         diff = diff.append(v)
         i = i + 1
      }
      def g = _pgcd(f, _pnorm(diff), p)
      if g.len > 1 {
         def cnt = (g.len - 1) / d
         mut c = 0
         while c < cnt { degs = degs.append(d)  c = c + 1 }
         f = _pdivmod(f, g, p).get(0)
         xp = _pdivmod(xp, f, p).get(1)
         if f.len == 1 { xp = [0, 1] }
      }
      d = d + 1
   }
   if f.len > 1 { degs = degs.append(f.len - 1) }
   degs
}

;; Information about the field discriminant: [disc_poly, maximal_known, failing_primes]
fn nf_field_disc_info(list f) list {
   def bigint d = nf_poly_disc(f)
   def fs = factor(bigint_abs(d))
   mut bad = []
   mut i = 0
   while i < fs.len {
      def bigint p = Z(fs.get(i).get(0))
      def e = bigint_to_int(Z(fs.get(i).get(1)))
      if e >= 2 && p < Z(1000000) {
         if !nf_dedekind_pmaximal(f, bigint_to_int(p)) { bad = bad.append(p) }
      }
      i = i + 1
   }
   [d, bad.len == 0, bad]
}

;; [f, degree, [r1, r2], disc_poly, maximal_at_all_square_primes, nonmaximal_primes]
fn nf_new(list f0) list {
   mut f = []
   mut i = 0
   while i < f0.len { f = f.append(Z(f0.get(i)))  i = i + 1 }
   def sig = nf_signature(f)
   def info = nf_field_disc_info(f)
   [f, f.len - 1, sig, info.get(0), info.get(1), info.get(2)]
}
