;; Keywords: modform modular form eisenstein delta ramanujan tau dimension q-expansion level
;; Modular forms of level 1 (exact integer q-expansions) and dimension formulas for Gamma_0(N).
;; q-expansions are lists a[0..N-1] of BigInts.
;; References:
;; - core.math.nt
module core.math.modform.mf(mf_dim, mf_cusp_dim, mf_cusp_dim_gamma0, mf_sigma, mf_series_mul, mf_series_add, mf_series_scale, mf_series_pow,
   mf_eisenstein_E4, mf_eisenstein_E6, mf_delta, mf_ramanujan_tau, mf_basis, mf_cusp_basis, mf_eisenstein_ek)
use core
use core.math.nt

fn _gb(list l, int i) bigint { Z(l.get(i)) }

;; dimension of M_k(SL2(Z)) (k even >= 0)
fn mf_dim(int k) int {
   if k < 0 || k % 2 == 1 { return 0 }
   if k == 2 { return 0 }
   if k % 12 == 2 { return k / 12 }
   k / 12 + 1
}

fn mf_cusp_dim(int k) int {
   if k < 12 || k % 2 == 1 { return 0 }
   mf_dim(k) - 1
}

fn _kron_m3(any p0) int { kronecker(Z(-3), Z(p0)) }
fn _kron_m1(any p0) int { kronecker(Z(-1), Z(p0)) }

;; dim S_k(Gamma_0(N)) with trivial character (k even >= 2); plain-int arithmetic, N < 2^31
fn _igcd(int a, int b) int {
   mut x = a
   mut y = b
   while y != 0 { def t = x % y  x = y  y = t }
   x
}
fn _iphi(int n) int {
   mut r = n
   mut m = n
   mut p = 2
   while p * p <= m {
      if m % p == 0 {
         while m % p == 0 { m = m / p }
         r = r / p * (p - 1)
      }
      p = p + 1
   }
   if m > 1 { r = r / m * (m - 1) }
   r
}
fn mf_cusp_dim_gamma0(int n, int k) int {
   if k % 2 == 1 || k < 2 { return 0 }
   mut mu = n
   mut e2 = 1
   mut e3 = 1
   mut m = n
   mut p = 2
   while p <= m {
      if m % p == 0 {
         while m % p == 0 { m = m / p }
         mu = mu / p * (p + 1)
         e2 = e2 * (1 + kronecker(Z(-1), Z(p)))
         e3 = e3 * (1 + kronecker(Z(-3), Z(p)))
      }
      p = p + 1
   }
   if n % 4 == 0 { e2 = 0 }
   if n % 9 == 0 { e3 = 0 }
   mut einf = 0
   mut d = 1
   while d <= n {
      if n % d == 0 { einf = einf + _iphi(_igcd(d, n / d)) }
      d = d + 1
   }
   def g = (12 + mu - 3 * e2 - 4 * e3 - 6 * einf) / 12
   if k == 2 { return g }
   (k - 1) * (g - 1) + (k / 4) * e2 + (k / 3) * e3 + (k / 2 - 1) * einf
}

fn mf_sigma(int n, int j) bigint {
   mut bigint s = Z(0)
   mut d = 1
   while d * d <= n {
      if n % d == 0 {
         s = s + bigint_pow(Z(d), Z(j))
         def e = n / d
         if e != d { s = s + bigint_pow(Z(e), Z(j)) }
      }
      d = d + 1
   }
   s
}

fn mf_series_add(list a, list b) list {
   mut r = []
   mut i = 0
   while i < a.len { r = r.append(_gb(a, i) + _gb(b, i))  i = i + 1 }
   r
}

fn mf_series_scale(list a, any c0) list {
   def bigint c = Z(c0)
   mut r = []
   mut i = 0
   while i < a.len { r = r.append(_gb(a, i) * c)  i = i + 1 }
   r
}

fn mf_series_mul(list a, list b) list {
   def n = a.len
   mut r = []
   mut i = 0
   while i < n {
      mut bigint s = Z(0)
      mut j = 0
      while j <= i {
         s = s + _gb(a, j) * _gb(b, i - j)
         j = j + 1
      }
      r = r.append(s)
      i = i + 1
   }
   r
}

fn mf_series_pow(list a, int e) list {
   mut one = [Z(1)]
   mut i = 1
   while i < a.len { one = one.append(Z(0))  i = i + 1 }
   mut res = one
   mut k = 0
   while k < e { res = mf_series_mul(res, a)  k = k + 1 }
   res
}

;; 1 + c * sum sigma_{k-1}(n) q^n with integer c (E4: 240, E6: -504, E8: 480, E10: -264, E14: -24)
fn mf_eisenstein_ek(int k, any c0, int n) list {
   def bigint c = Z(c0)
   mut r = [Z(1)]
   mut i = 1
   while i < n { r = r.append(c * mf_sigma(i, k - 1))  i = i + 1 }
   r
}

fn mf_eisenstein_E4(int n) list { mf_eisenstein_ek(4, 240, n) }
fn mf_eisenstein_E6(int n) list { mf_eisenstein_ek(6, -504, n) }

;; Delta = (E4^3 - E6^2) / 1728 = q - 24 q^2 + 252 q^3 - ...
fn mf_delta(int n) list {
   def e4 = mf_eisenstein_E4(n)
   def e6 = mf_eisenstein_E6(n)
   def e43 = mf_series_mul(mf_series_mul(e4, e4), e4)
   def e62 = mf_series_mul(e6, e6)
   mut r = []
   mut i = 0
   while i < n {
      r = r.append((_gb(e43, i) - _gb(e62, i)) / Z(1728))
      i = i + 1
   }
   r
}

fn mf_ramanujan_tau(int n) bigint {
   def d = mf_delta(n + 1)
   _gb(d, n)
}

;; basis of M_k: E4^a E6^b with 4a + 6b = k, ordered by increasing vanishing order at infinity
fn mf_basis(int k, int n) list {
   def e4 = mf_eisenstein_E4(n)
   def e6 = mf_eisenstein_E6(n)
   mut out = []
   mut b = 0
   while 6 * b <= k {
      if (k - 6 * b) % 4 == 0 {
         def a = (k - 6 * b) / 4
         out = out.append(mf_series_mul(mf_series_pow(e4, a), mf_series_pow(e6, b)))
      }
      b = b + 1
   }
   out
}

;; basis of S_k: Delta * M_{k-12}
fn mf_cusp_basis(int k, int n) list {
   if k < 12 { return [] }
   def d = mf_delta(n)
   def m = mf_basis(k - 12, n)
   mut out = []
   mut i = 0
   while i < m.len { out = out.append(mf_series_mul(d, m.get(i)))  i = i + 1 }
   out
}
