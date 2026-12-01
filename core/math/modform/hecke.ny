;; Keywords: modform hecke operator eigenvalue newform characteristic polynomial
;; Hecke operators on level-1 q-expansions, the matrix of T_p on the cusp space S_k
;; (rational entries from echelon reduction) and its characteristic polynomial.
;; References:
;; - core.math.modform.mf
module core.math.modform.hecke(hecke_apply, hecke_matrix_cusp, hecke_charpoly_cusp, hecke_eigenform_dim1, hecke_is_multiplicative)
use core
use core.math.nt
use core.math.modform.mf

fn _gb(list l, int i) bigint { Z(l.get(i)) }

;; (T_n f)(m) = sum_{d | gcd(m, n)} d^(k-1) a(m n / d^2), returns coefficients 0..len/n-1 (exact where defined)
fn _igcd(int a, int b) int {
   mut x = a
   mut y = b
   while y != 0 { def t = x % y  x = y  y = t }
   x
}

fn hecke_apply(list a, int n, int k) list {
   def len = a.len
   def lim = (len - 1) / n + 1
   mut r = []
   mut m = 0
   while m < lim {
      def g = _igcd(m, n)
      mut bigint s = Z(0)
      mut d = 1
      while d <= (g == 0 ? n : g) {
         if (g == 0 ? n : g) % d == 0 {
            def idx = (m * n) / (d * d)
            s = s + bigint_pow(Z(d), Z(k - 1)) * _gb(a, idx)
         }
         d = d + 1
      }
      r = r.append(s)
      m = m + 1
   }
   r
}

;; multiplicativity check a(mn) = a(m) a(n) for coprime m, n within the stored range
fn hecke_is_multiplicative(list a) bool {
   def n = a.len
   mut m = 2
   while m < n {
      mut j = 2
      while j < n && m * j < n {
         if gcd(Z(m), Z(j)) == Z(1) {
            if _gb(a, m * j) != _gb(a, m) * _gb(a, j) { return false }
         }
         j = j + 1
      }
      m = m + 1
   }
   true
}

;; --- small rational linear algebra: numbers are [num, den] with den > 0 ---

fn _rn(any a, any b) list {
   mut bigint n = Z(a)
   mut bigint d = Z(b)
   if d < Z(0) { n = Z(0) - n  d = Z(0) - d }
   def bigint g = gcd(bigint_abs(n), d)
   if g > Z(1) { n = n / g  d = d / g }
   [n, d]
}
fn _radd(list x, list y) list { _rn(Z(x.get(0)) * Z(y.get(1)) + Z(y.get(0)) * Z(x.get(1)), Z(x.get(1)) * Z(y.get(1))) }
fn _rsub(list x, list y) list { _rn(Z(x.get(0)) * Z(y.get(1)) - Z(y.get(0)) * Z(x.get(1)), Z(x.get(1)) * Z(y.get(1))) }
fn _rmul(list x, list y) list { _rn(Z(x.get(0)) * Z(y.get(0)), Z(x.get(1)) * Z(y.get(1))) }
fn _rdiv(list x, list y) list { _rn(Z(x.get(0)) * Z(y.get(1)), Z(x.get(1)) * Z(y.get(0))) }

;; matrix of T_p on S_k in the echelon basis (f_j = q^j + O(q^(d+1))), as rows of rationals:
;; column j of the matrix = coefficients of T_p f_j at q^1..q^d.
fn hecke_matrix_cusp(int k, int p) list {
   def d = mf_cusp_dim(k)
   if d == 0 { return [] }
   def nterms = p * (d + 2) + 2
   def raw = mf_cusp_basis(k, nterms)
   ;; echelonize raw (d forms) on coefficients 1..d to get f_j with f_j(i) = delta_ij
   mut rows = []
   mut i = 0
   while i < d {
      mut row = []
      mut j = 0
      while j < nterms { row = row.append(_rn(_gb(raw.get(i), j), Z(1)))  j = j + 1 }
      rows = rows.append(row)
      i = i + 1
   }
   mut c = 1
   while c <= d {
      ;; pivot in column c among rows c-1..d-1
      mut piv = -1
      mut r = c - 1
      while r < d && piv < 0 {
         if Z(rows.get(r).get(c).get(0)) != Z(0) { piv = r }
         r = r + 1
      }
      if piv >= 0 {
         def tmp = rows.get(c - 1)
         rows = rows.set(c - 1, rows.get(piv))
         rows = rows.set(piv, tmp)
         def pv = rows.get(c - 1).get(c)
         mut norm = []
         mut j = 0
         while j < nterms { norm = norm.append(_rdiv(rows.get(c - 1).get(j), pv))  j = j + 1 }
         rows = rows.set(c - 1, norm)
         r = 0
         while r < d {
            if r != c - 1 {
               def fac = rows.get(r).get(c)
               if Z(fac.get(0)) != Z(0) {
                  mut nr = []
                  j = 0
                  while j < nterms {
                     nr = nr.append(_rsub(rows.get(r).get(j), _rmul(fac, rows.get(c - 1).get(j))))
                     j = j + 1
                  }
                  rows = rows.set(r, nr)
               }
            }
            r = r + 1
         }
      }
      c = c + 1
   }
   ;; T_p f_j coefficients at 1..d (a basis form's coefficient for T_p: sum_{e|gcd(m,p)} e^(k-1) a(mp/e^2))
   mut mat = []
   i = 0
   while i < d {
      mut row = []
      mut j = 0
      while j < d { row = row.append(_rn(Z(0), Z(1)))  j = j + 1 }
      mat = mat.append(row)
      i = i + 1
   }
   mut jj = 0
   while jj < d {
      def f = rows.get(jj)
      mut m = 1
      while m <= d {
         mut s = _rn(Z(0), Z(1))
         def idx = m * p
         s = _radd(s, f.get(idx))
         if m % p == 0 {
            def pk = bigint_pow(Z(p), Z(k - 1))
            s = _radd(s, _rmul(_rn(pk, Z(1)), f.get(m / p)))
         }
         mat = mat.set(m - 1, mat.get(m - 1).set(jj, s))
         m = m + 1
      }
      jj = jj + 1
   }
   mat
}

;; characteristic polynomial of T_p on S_k (ascending integer coefficients) via Faddeev-LeVerrier
fn hecke_charpoly_cusp(int k, int p) list {
   def m = hecke_matrix_cusp(k, p)
   def n = m.len
   if n == 0 { return [Z(1)] }
   ;; c_n = 1, M_0 = 0; M_j = A M_{j-1} + c_{n-j+1} I ; c_{n-j} = -tr(A M_j)/j
   mut cs = []
   mut i = 0
   while i <= n { cs = cs.append(_rn(Z(0), Z(1)))  i = i + 1 }
   cs = cs.set(n, _rn(Z(1), Z(1)))
   mut mk = []
   i = 0
   while i < n {
      mut row = []
      mut j = 0
      while j < n { row = row.append(_rn(Z(0), Z(1)))  j = j + 1 }
      mk = mk.append(row)
      i = i + 1
   }
   mut j = 1
   while j <= n {
      ;; mk = A * mk + c_{n-j+1} I
      mut nm = []
      i = 0
      while i < n {
         mut row = []
         mut l = 0
         while l < n {
            mut s = _rn(Z(0), Z(1))
            mut t = 0
            while t < n { s = _radd(s, _rmul(m.get(i).get(t), mk.get(t).get(l)))  t = t + 1 }
            if i == l { s = _radd(s, cs.get(n - j + 1)) }
            row = row.append(s)
            l = l + 1
         }
         nm = nm.append(row)
         i = i + 1
      }
      mk = nm
      ;; trace of A * mk
      mut tr = _rn(Z(0), Z(1))
      i = 0
      while i < n {
         mut t = 0
         while t < n { tr = _radd(tr, _rmul(m.get(i).get(t), mk.get(t).get(i)))  t = t + 1 }
         i = i + 1
      }
      cs = cs.set(n - j, _rdiv(_rsub(_rn(Z(0), Z(1)), tr), _rn(Z(j), Z(1))))
      j = j + 1
   }
   mut out = []
   i = 0
   while i <= n { out = out.append(Z(cs.get(i).get(0)) / Z(cs.get(i).get(1)))  i = i + 1 }
   out
}

;; for dim S_k = 1 the unique normalized eigenform: q-expansion a[0..n-1]
fn hecke_eigenform_dim1(int k, int n) list {
   def b = mf_cusp_basis(k, n)
   if b.len != 1 { return [] }
   def f = b.get(0)
   mut r = []
   mut i = 0
   while i < n { r = r.append(_gb(f, i))  i = i + 1 }
   r
}
