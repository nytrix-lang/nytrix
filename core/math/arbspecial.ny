;; Keywords: arb gamma lgamma digamma zeta erf bessel hypergeometric euler catalan
;; Rigorous special functions on real balls, pure Ny.
;; Series are summed in ball arithmetic with an explicit tail bound, so results
;; are guaranteed enclosures (Stirling/Euler-Maclaurin bounds follow Johansson).
;; References:
;; - core.math.arb
module core.math.arbspecial(arb_bernoulli_2k, arb_hypgeom_pfq, arb_hypgeom_0f1, arb_hypgeom_1f1, arb_hypgeom_2f1,
   arb_lgamma, arb_gamma, arb_rgamma, arb_digamma, arb_zeta, arb_erf, arb_erfc, arb_pow, arb_const_euler, arb_const_catalan,
   arb_bessel_j, arb_bessel_y, arb_bessel_i, arb_bessel_k, arb_fac_ui, arb_rising_ui, arb_pow_si, arb_harmonic)
use core
use core.math.big
use core.math.arb

fn _z(any n) any { bigint_from_int(n) }
fn _two(int k) list { arb_set_mul_2exp(arb_one(), k) }

fn arb_fac_ui(int n, int prec) list {
   mut r = _z(1)
   mut i = 2
   while i <= n { r = bigint_mul(r, _z(i))  i = i + 1 }
   arb_add(arb_set_bigint(r), arb_zero(), prec)
}

fn arb_rising_ui(list x, int n, int prec) list {
   mut r = arb_one()
   mut i = 0
   while i < n {
      r = arb_mul(r, arb_add_si(x, i, prec + 8), prec + 8)
      i = i + 1
   }
   arb_add(r, arb_zero(), prec)
}

fn arb_pow_si(list x, int n, int prec) list {
   if n >= 0 { return arb_pow_ui(x, n, prec) }
   arb_inv(arb_pow_ui(x, 0 - n, prec + 8), prec)
}

;; x^y for real x > 0 (integer y goes through exact powers)
fn arb_pow(list x, list y, int prec) list {
   def p = prec + 16
   if arb_is_exact(y) {
      def yi = arb_trunc_bigint(y)
      if arb_contains(arb_set_bigint(yi), y) && arb_is_exact(y) && bigint_bit_length(yi) < 40 {
         return arb_pow_si(x, bigint_to_int(yi), prec)
      }
   }
   arb_exp(arb_mul(y, arb_log(x, p), p), prec)
}

fn arb_harmonic(int n, int prec) list {
   mut s = arb_zero()
   mut i = 1
   while i <= n { s = arb_add(s, arb_inv(arb_set_si(i), prec + 8), prec + 8)  i = i + 1 }
   arb_add(s, arb_zero(), prec)
}

;; ---- Bernoulli numbers via tangent numbers -------------------------------------

;; tangent numbers T_1..T_n (index 1-based; slot 0 unused)
fn _tangent(int n) list {
   mut t = [_z(0)]
   mut k = 1
   while k <= n { t = t.append(_z(0))  k = k + 1 }
   t = t.set(1, _z(1))
   k = 2
   while k <= n {
      t = t.set(k, bigint_mul(t.get(k - 1), _z(k - 1)))
      k = k + 1
   }
   k = 2
   while k <= n {
      mut j = k
      while j <= n {
         t = t.set(j, bigint_add(bigint_mul(t.get(j - 1), _z(j - k)), bigint_mul(t.get(j), _z(j - k + 2))))
         j = j + 1
      }
      k = k + 1
   }
   t
}

;; B_{2k} from tangent table
fn _bern_from(list t, int k, int prec) list {
   def p4 = bigint_lshift(_z(1), 2 * k)
   def den = bigint_mul(p4, bigint_sub(p4, _z(1)))
   mut num = bigint_mul(_z(2 * k), t.get(k))
   if k % 2 == 0 { num = bigint_neg(num) }
   arb_div(arb_set_bigint(num), arb_set_bigint(den), prec)
}

fn arb_bernoulli_2k(int k, int prec) list {
   if k == 0 { return arb_one() }
   _bern_from(_tangent(k), k, prec)
}

;; ---- hypergeometric series ---------------------------------------------------

;; sum_{n} prod(a_i)_n / prod(b_j)_n * z^n / n!  for p <= q+1 (|z|<1 when p = q+1)
fn arb_hypgeom_pfq(list avs, list bs, list z, int prec) list {
   def p = prec + 16
   def np = avs.len
   def nq = bs.len
   if np > nq + 1 { return arb_indeterminate() }
   def zub = arb_ub(z)
   mut bmax = arb_zero()
   mut j = 0
   while j < nq {
      def u = arb_ub(bs.get(j))
      if arb_lt(bmax, u) { bmax = u }
      j = j + 1
   }
   def bint = bigint_to_int(arb_trunc_bigint(bmax)) + 1
   mut sum = arb_zero()
   mut term = arb_one()
   mut n = 0
   def half = arb_div(arb_set_si(3), arb_set_si(4), 64)
   if np == nq + 1 && !arb_lt(zub, arb_one()) { return arb_indeterminate() }
   mut guard = 0
   while true {
      if n > bint {
         ;; rho = |z| * prod (n+|a|) / (prod (n-|b|) * (n+1))
         def nn = arb_set_si(n)
         mut rho = zub
         mut i = 0
         while i < np { rho = arb_mul(rho, arb_add(nn, arb_ub(avs.get(i)), 64), 64)  i = i + 1 }
         j = 0
         while j < nq { rho = arb_div(rho, arb_sub(nn, arb_ub(bs.get(j)), 64), 64)  j = j + 1 }
         rho = arb_div(rho, arb_set_si(n + 1), 64)
         if arb_lt(rho, half) {
            def tail = arb_mul_2exp_si(arb_ub(term), 2)
            if arb_lt(tail, _two(0 - p)) || arb_is_zero(term) { return arb_add_err(sum, tail, prec) }
         }
      }
      sum = arb_add(sum, term, p)
      ;; term *= prod(a+n)/prod(b+n)/(n+1) * z
      mut i2 = 0
      while i2 < np { term = arb_mul(term, arb_add_si(avs.get(i2), n, p), p)  i2 = i2 + 1 }
      j = 0
      while j < nq { term = arb_div(term, arb_add_si(bs.get(j), n, p), p)  j = j + 1 }
      term = arb_div_si(arb_mul(term, z, p), n + 1, p)
      n = n + 1
      guard = guard + 1
      if guard > 50000 { return arb_indeterminate() }
   }
   arb_indeterminate()
}

fn arb_hypgeom_0f1(list b, list z, int prec) list { arb_hypgeom_pfq([], [b], z, prec) }
fn arb_hypgeom_1f1(list a, list b, list z, int prec) list { arb_hypgeom_pfq([a], [b], z, prec) }
fn arb_hypgeom_2f1(list a, list b, list c, list z, int prec) list { arb_hypgeom_pfq([a, b], [c], z, prec) }

;; ---- gamma / lgamma / digamma --------------------------------------------------

fn _shift_target(int prec) int { prec / 4 + 12 }

;; Stirling series for lgamma at z (real, z >= shift target)
fn _lgamma_stirling(list z, int prec, int p) list {
   def kmax = prec / 2 + 24
   def t = _tangent(kmax)
   def lz = arb_log(z, p)
   mut r = arb_sub(arb_mul(arb_sub(z, _two(-1), p), lz, p), z, p)
   def pi2 = arb_set_mul_2exp(arb_const_pi(p), 1)
   r = arb_add(r, arb_set_mul_2exp(arb_log(pi2, p), -1), p)
   def lim = _two(0 - p)
   def zi = arb_inv(z, p)
   def z2i = arb_mul(zi, zi, p)
   mut zp = zi
   mut k = 1
   while k <= kmax {
      def bk = _bern_from(t, k, p)
      def term = arb_div(arb_mul(bk, zp, p), arb_set_si(2 * k * (2 * k - 1)), p)
      def tu = arb_ub(term)
      if arb_lt(tu, lim) { return arb_add_err(r, tu, prec) }
      r = arb_add(r, term, p)
      zp = arb_mul(zp, z2i, p)
      k = k + 1
   }
   arb_indeterminate()
}

fn arb_lgamma(list x, int prec) list {
   if arb_sign(x) <= 0 { return arb_indeterminate() }
   def p = prec + 24 + _bitsup(x)
   def xi = arb_trunc_bigint(arb_ub(x))
   mut n = _shift_target(p) - bigint_to_int(xi)
   if n < 0 { n = 0 }
   mut prod = arb_one()
   mut i = 0
   while i < n { prod = arb_mul(prod, arb_add_si(x, i, p), p)  i = i + 1 }
   def z = arb_add_si(x, n, p)
   def ls = _lgamma_stirling(z, p, p)
   arb_add(arb_sub(ls, arb_log(prod, p), p), arb_zero(), prec)
}

fn _bitsup(list x) int {
   def u = arb_ub(x)
   def b = bigint_bit_length(u.get(0)) + u.get(1)
   if b < 0 { return 0 }
   b
}

fn arb_gamma(list x, int prec) list {
   def p = prec + 16
   if arb_sign(x) > 0 { return arb_exp(arb_lgamma(x, p + _bitsup(x) * 2 + 8), prec) }
   ;; reflection: Gamma(x) = pi / (sin(pi x) Gamma(1 - x))
   def one_minus = arb_sub(arb_one(), x, p)
   if arb_sign(one_minus) <= 0 { return arb_indeterminate() }
   def pix = arb_mul(arb_const_pi(p), x, p)
   def s = arb_sin(pix, p)
   if arb_contains_zero(s) { return arb_indeterminate() }
   arb_div(arb_const_pi(p), arb_mul(s, arb_gamma(one_minus, p), p), prec)
}

fn arb_rgamma(list x, int prec) list {
   ;; 1/Gamma, exact zero at non-positive integers
   if arb_is_exact(x) && arb_sign(x) == 0 {
      def xi = arb_trunc_bigint(x)
      if arb_contains(arb_set_bigint(xi), x) && bigint_cmp(xi, _z(0)) <= 0 { return arb_zero() }
   }
   if arb_sign(x) < 0 && arb_contains_zero(arb_sin(arb_mul(arb_const_pi(prec + 16), x, prec + 16), prec + 16)) {
      return arb_indeterminate()
   }
   arb_inv(arb_gamma(x, prec + 8), prec)
}

fn arb_digamma(list x, int prec) list {
   if arb_sign(x) <= 0 { return arb_indeterminate() }
   def p = prec + 24 + _bitsup(x)
   def xi = arb_trunc_bigint(arb_ub(x))
   mut n = _shift_target(p) - bigint_to_int(xi)
   if n < 0 { n = 0 }
   mut shift = arb_zero()
   mut i = 0
   while i < n { shift = arb_add(shift, arb_inv(arb_add_si(x, i, p), p), p)  i = i + 1 }
   def z = arb_add_si(x, n, p)
   def kmax = prec / 2 + 24
   def t = _tangent(kmax)
   mut r = arb_sub(arb_log(z, p), arb_set_mul_2exp(arb_inv(z, p), -1), p)
   def lim = _two(0 - p)
   def zi = arb_inv(z, p)
   def z2i = arb_mul(zi, zi, p)
   mut zp = z2i
   mut k = 1
   while k <= kmax {
      def bk = _bern_from(t, k, p)
      def term = arb_div(arb_mul(bk, zp, p), arb_set_si(2 * k), p)
      def tu = arb_ub(term)
      if arb_lt(tu, lim) {
         r = arb_add_err(r, tu, p)
         return arb_add(arb_sub(r, shift, p), arb_zero(), prec)
      }
      r = arb_sub(r, term, p)
      zp = arb_mul(zp, z2i, p)
      k = k + 1
   }
   arb_indeterminate()
}

;; ---- zeta (real s > 0, s != 1; s < 0 by functional equation) -----------------------

fn _zeta_em(list s, int prec) list {
   def p = prec + 24
   def sb = _bitsup(s)
   def n = prec / 3 + sb + 12
   def nn = arb_set_si(n)
   ;; sum_{k=1}^{n-1} k^{-s}
   mut sum = arb_zero()
   def sint = arb_is_exact(s) && arb_contains(arb_set_bigint(arb_trunc_bigint(s)), s) && sb < 20
   mut k = 1
   while k < n {
      mut tk = arb_zero()
      if sint { tk = arb_pow_si(arb_set_si(k), 0 - bigint_to_int(arb_trunc_bigint(s)), p) }
      else { tk = arb_exp(arb_neg(arb_mul(s, arb_log(arb_set_si(k), p), p)), p) }
      sum = arb_add(sum, tk, p)
      k = k + 1
   }
   ;; N^{-s}
   mut nms = arb_zero()
   if sint { nms = arb_pow_si(nn, 0 - bigint_to_int(arb_trunc_bigint(s)), p) }
   else { nms = arb_exp(arb_neg(arb_mul(s, arb_log(nn, p), p)), p) }
   def sm1 = arb_sub(s, arb_one(), p)
   ;; + N^{1-s}/(s-1) + N^{-s}/2
   sum = arb_add(sum, arb_div(arb_mul(nms, nn, p), sm1, p), p)
   sum = arb_add(sum, arb_set_mul_2exp(nms, -1), p)
   ;; + sum_{j=1}^{M-1} B_2j/(2j)! * s(s+1)..(s+2j-2) * N^{-s-2j+1}
   def kmax = prec / 2 + 24
   def t = _tangent(kmax)
   def lim = _two(0 - p)
   def n2i = arb_inv(arb_mul(nn, nn, p), p)
   mut rise = s
   mut pw = arb_div(nms, nn, p)
   mut fact = arb_set_si(2)
   mut j = 1
   while j <= kmax {
      def bj = _bern_from(t, j, p)
      def term = arb_div(arb_mul(arb_mul(bj, rise, p), pw, p), fact, p)
      def tu = arb_ub(term)
      if arb_lt(tu, lim) { return arb_add_err(sum, tu, prec) }
      sum = arb_add(sum, term, p)
      rise = arb_mul(arb_mul(rise, arb_add_si(s, 2 * j - 1, p), p), arb_add_si(s, 2 * j, p), p)
      fact = arb_mul(fact, arb_set_si((2 * j + 1) * (2 * j + 2)), p)
      pw = arb_mul(pw, n2i, p)
      j = j + 1
   }
   arb_indeterminate()
}

fn arb_zeta(list s, int prec) list {
   def p = prec + 16
   if arb_sign(arb_sub(s, arb_one(), 64)) == 0 { return arb_indeterminate() }
   if arb_is_exact(s) && arb_is_zero(s) { return arb_neg(_two(-1)) }
   if arb_sign(s) > 0 { return _zeta_em(s, prec) }
   if arb_sign(s) == 0 { return arb_indeterminate() }
   ;; s < 0: zeta(s) = 2^s pi^(s-1) sin(pi s/2) Gamma(1-s) zeta(1-s)
   def one_s = arb_sub(arb_one(), s, p + 4 * _bitsup(s) + 8)
   def a = arb_pow(arb_set_si(2), s, p)
   def b = arb_pow(arb_const_pi(p), arb_sub(s, arb_one(), p), p)
   def c = arb_sin(arb_set_mul_2exp(arb_mul(arb_const_pi(p), s, p), -1), p)
   def g = arb_gamma(one_s, p)
   def z = _zeta_em(one_s, p)
   arb_add(arb_mul(arb_mul(a, b, p), arb_mul(c, arb_mul(g, z, p), p), p), arb_zero(), prec)
}

;; ---- erf / erfc ----------------------------------------------------------------

fn arb_erf(list x, int prec) list {
   def bu = _bitsup(x)
   mut extra = 8
   if bu > 0 {
      ;; 1F1 alternates with magnitude ~ exp(x^2): boost precision by ~1.45 x^2
      def xi = bigint_to_int(arb_trunc_bigint(arb_ub(x))) + 1
      extra = 8 + (xi * xi * 3) / 2 + 4
   }
   def p = prec + extra
   def x2 = arb_neg(arb_mul(x, x, p))
   def h = arb_hypgeom_1f1(_two(-1), arb_div(arb_set_si(3), arb_set_si(2), p), x2, p)
   def sqpi = arb_sqrt(arb_const_pi(p), p)
   arb_add(arb_div(arb_mul_2exp_si(arb_mul(x, h, p), 1), sqpi, p), arb_zero(), prec)
}

fn arb_erfc(list x, int prec) list {
   def bu = _bitsup(x)
   mut extra = 0
   if bu > 0 { extra = bu * 2 }
   arb_sub(arb_one(), arb_erf(x, prec + 16 + extra * extra), prec)
}

;; ---- Euler gamma, Catalan ----------------------------------------------------------

fn arb_const_euler(int prec) list {
   def p = prec + 32
   mut n = (prec * 7) / 40 + 4
   def nn = arb_set_si(n)
   ;; A = sum (n^k/k!)^2 H_k, B = sum (n^k/k!)^2
   mut term = arb_one()
   mut a = arb_zero()
   mut b = arb_one()
   mut h = arb_zero()
   mut k = 1
   def lim = _two(0 - p - 8)
   mut ta = arb_zero()
   while true {
      def r = arb_div(nn, arb_set_si(k), p)
      term = arb_mul(term, arb_mul(r, r, p), p)
      h = arb_add(h, arb_inv(arb_set_si(k), p), p)
      def tk = arb_mul(term, h, p)
      if k > 3 * n && arb_lt(arb_ub(tk), lim) {
         ;; tail: ratio <= 1/9 -> sum <= 1.125*term*H-ish; H grows slowly, bound by 2*(k+1)*term
         def eb = arb_mul(arb_ub(term), arb_set_si(4 * (k + 1)), p)
         a = arb_add_err(a, eb, p)
         b = arb_add_err(b, arb_mul_2exp_si(arb_ub(term), 1), p)
         break
      }
      a = arb_add(a, tk, p)
      b = arb_add(b, term, p)
      k = k + 1
   }
   def g = arb_sub(arb_div(a, b, p), arb_log(nn, p), p)
   ;; Brent-McMillan error < pi e^{-4n} < 4 * 2^{-5n}
   def eps = _two(2 - 5 * n)
   arb_add_err(g, eps, prec)
}

fn arb_const_catalan(int prec) list {
   def p = prec + 16
   def r3 = arb_sqrt(arb_set_si(3), p)
   def lg = arb_log(arb_add_si(r3, 2, p), p)
   def head = arb_mul(arb_div(arb_const_pi(p), arb_set_si(8), p), lg, p)
   ;; sum_{n>=0} 1/((2n+1)^2 C(2n,n)), ratio <= 1/3 for n >= 1
   mut sum = arb_zero()
   mut c = _z(1)
   mut n = 0
   def lim = _two(0 - p - 4)
   while true {
      def den = bigint_mul(c, _z((2 * n + 1) * (2 * n + 1)))
      def t = arb_inv(arb_set_bigint(den), p)
      if n > 2 && arb_lt(t, lim) {
         sum = arb_add_err(sum, t, p)
         break
      }
      sum = arb_add(sum, t, p)
      c = bigint_div(bigint_mul(c, _z(2 * (2 * n + 1))), _z(n + 1))
      n = n + 1
   }
   arb_add(head, arb_mul(arb_div(arb_set_si(3), arb_set_si(8), p), sum, p), prec)
}

;; ---- Bessel functions -------------------------------------------------------------------

fn _bessel_series(list nu, list x, int prec, int sgn) list {
   ;; (x/2)^nu / Gamma(nu+1) * 0F1(; nu+1; sgn * x^2/4)
   def p = prec + 16
   def half = arb_set_mul_2exp(x, -1)
   def z = arb_set_mul_2exp(arb_mul(x, x, p), -2)
   mut zz = z
   if sgn < 0 { zz = arb_neg(z) }
   def h = arb_hypgeom_0f1(arb_add_si(nu, 1, p), zz, p)
   def pw = arb_pow(half, nu, p)
   def rg = arb_rgamma(arb_add_si(nu, 1, p), p)
   arb_mul(arb_mul(pw, rg, p), h, prec)
}

fn _jboost(list x) int {
   def u = arb_ub(x)
   def xi = bigint_to_int(arb_trunc_bigint(u)) + 1
   (xi * 3) / 2 + 8
}

fn _is_int(list nu) bool {
   if !arb_is_exact(nu) { return false }
   def ni = arb_trunc_bigint(nu)
   arb_contains(arb_set_bigint(ni), nu)
}

fn arb_bessel_i(list nu, list x, int prec) list {
   if arb_sign(x) <= 0 { return arb_indeterminate() }
   _bessel_series(nu, x, prec, 1)
}

fn arb_bessel_j(list nu, list x, int prec) list {
   if arb_sign(x) <= 0 { return arb_indeterminate() }
   _bessel_series(nu, x, prec + _jboost(x), -1)
}

;; sum_k [ -2 gamma + H_k + H_{n+k} ] w^k / (k! (n+k)!)
fn _bessel_psi_sum(int n, list w, int prec) list {
   def p = prec + 16
   def gam = arb_const_euler(p)
   def wub = arb_ub(w)
   mut u = arb_inv(arb_fac_ui(n, p), p)
   mut sum = arb_zero()
   mut hk = arb_zero()
   mut hnk = arb_harmonic(n, p)
   mut k = 0
   while true {
      def c = arb_add(arb_sub(arb_add(hk, hnk, p), arb_mul_2exp_si(gam, 1), p), arb_zero(), p)
      if k > 2 * n + 4 {
         ;; ratio test: |w| / ((k+1)(n+k+1)) <= 1/2
         def q = arb_div(wub, arb_set_si((k + 1) * (n + k + 1)), 64)
         if arb_lt(q, _two(-1)) {
            def cb = arb_set_si(8 * (n + k + 4))
            def tail = arb_mul(arb_ub(u), cb, p)
            if arb_lt(tail, _two(0 - p)) { return arb_add_err(sum, tail, prec) }
         }
      }
      sum = arb_add(sum, arb_mul(c, u, p), p)
      u = arb_div(arb_mul(u, w, p), arb_set_si((k + 1) * (n + k + 1)), p)
      hk = arb_add(hk, arb_inv(arb_set_si(k + 1), p), p)
      hnk = arb_add(hnk, arb_inv(arb_set_si(n + k + 1), p), p)
      k = k + 1
      if k > 100000 { return arb_indeterminate() }
   }
   arb_indeterminate()
}

;; sum_{k<n} (n-k-1)!/k! * w^k
fn _bessel_finite_sum(int n, list w, int prec) list {
   mut s = arb_zero()
   mut wk = arb_one()
   mut k = 0
   while k < n {
      def c = arb_div(arb_fac_ui(n - k - 1, prec + 16), arb_fac_ui(k, prec + 16), prec + 16)
      s = arb_add(s, arb_mul(c, wk, prec + 16), prec + 16)
      wk = arb_mul(wk, w, prec + 16)
      k = k + 1
   }
   s
}

fn arb_bessel_y(list nu, list x, int prec) list {
   if arb_sign(x) <= 0 { return arb_indeterminate() }
   def pi = arb_const_pi(prec + 16 + _jboost(x))
   def q = prec + _jboost(x) + 16
   if _is_int(nu) {
      def n = bigint_to_int(arb_trunc_bigint(nu))
      if n < 0 { return arb_indeterminate() }
      def hx = arb_set_mul_2exp(x, -1)
      def w = arb_set_mul_2exp(arb_mul(x, x, q), -2)
      def jn = _bessel_series(arb_set_si(n), x, q, -1)
      def lx = arb_log(hx, q)
      mut r = arb_mul_2exp_si(arb_mul(jn, lx, q), 1)
      def fin = arb_mul(arb_pow_si(hx, 0 - n, q), _bessel_finite_sum(n, w, q), q)
      def ps = arb_mul(arb_pow_ui(hx, n, q), _bessel_psi_sum(n, arb_neg(w), q), q)
      r = arb_sub(arb_sub(r, fin, q), ps, q)
      return arb_div(r, pi, prec)
   }
   def jp = _bessel_series(nu, x, q, -1)
   def jm = _bessel_series(arb_neg(nu), x, q, -1)
   def vp = arb_mul(arb_const_pi(q), nu, q)
   arb_div(arb_sub(arb_mul(jp, arb_cos(vp, q), q), jm, q), arb_sin(vp, q), prec)
}

fn arb_bessel_k(list nu, list x, int prec) list {
   if arb_sign(x) <= 0 { return arb_indeterminate() }
   def q = prec + 24
   if _is_int(nu) {
      def n = bigint_to_int(arb_trunc_bigint(nu))
      if n < 0 { return arb_indeterminate() }
      def hx = arb_set_mul_2exp(x, -1)
      def w = arb_set_mul_2exp(arb_mul(x, x, q), -2)
      def a = arb_set_mul_2exp(arb_mul(arb_pow_si(hx, 0 - n, q), _bessel_finite_sum(n, arb_neg(w), q), q), -1)
      def i = _bessel_series(arb_set_si(n), x, q, 1)
      mut b = arb_mul(arb_log(hx, q), i, q)
      if n % 2 == 0 { b = arb_neg(b) }
      mut c = arb_set_mul_2exp(arb_mul(arb_pow_ui(hx, n, q), _bessel_psi_sum(n, w, q), q), -1)
      if n % 2 == 1 { c = arb_neg(c) }
      return arb_add(arb_add(a, b, q), c, prec)
   }
   def ip = _bessel_series(nu, x, q, 1)
   def im = _bessel_series(arb_neg(nu), x, q, 1)
   def vp = arb_mul(arb_const_pi(q), nu, q)
   arb_mul(arb_set_mul_2exp(arb_div(arb_const_pi(q), arb_sin(vp, q), q), -1), arb_sub(im, ip, q), prec)
}
