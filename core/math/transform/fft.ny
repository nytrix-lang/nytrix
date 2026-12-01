;; Keywords: fft ifft dft complex radix-2 transform
;; Complex FFT on f64 buffers (core.tbuf). Power-of-two sizes use an in-place
;; iterative radix-2 kernel; any other size uses a recursive mixed-radix
;; Cooley-Tukey transform (radix 2, 3, 5, or the remaining prime).
;; A plan is an i64 tbuf of addresses: 0 n, 1 cos table, 2 sin table, 3 bit-reversal
;; table, 4 work re, 5 work im, 6 is_pow2, 7 factor table, 8 scratch re, 9 scratch im.
;; (Plans are address tbufs, not lists of tbufs: lists of tbufs can misbehave.)
module core.math.transform.fft(fft_plan, fft_size, fft_is_pow2, fft_rev, fft_permute, fft_butterflies, fft, ifft)
use core
use core.tbuf
use core.math (sin, cos)

def f64 _PI = 3.14159265358979323846

fn fft_plan(int n) any {
   "Creates a plan for n points (any n >= 1; powers of two are fastest)."
   def c = f64buf_new(n + 1)
   def sn = f64buf_new(n + 1)
   mut j = 0
   while j < n {
      def a = -2.0 * _PI * float(j) / float(n)
      f64buf_store(c, j, cos(a))
      f64buf_store(sn, j, sin(a))
      j += 1
   }
   def pow2 = (n & (n - 1)) == 0
   def rev = i64buf_new(n + 16)
   if pow2 {
      mut bits = 0
      while (1 << bits) < n { bits += 1 }
      j = 0
      while j < n {
         mut v = 0
         mut b = 0
         while b < bits {
            if ((j >> b) & 1) != 0 { v = v | (1 << (bits - 1 - b)) }
            b += 1
         }
         i64buf_store(rev, j, v)
         j += 1
      }
   }
   ;; factor table for the mixed-radix path
   def fac = i64buf_new(40)
   mut nf = 0
   mut r = n
   while r > 1 {
      mut p = 2
      if r % 4 == 0 && false { p = 4 }
      elif r % 2 == 0 { p = 2 }
      elif r % 3 == 0 { p = 3 }
      elif r % 5 == 0 { p = 5 }
      else {
         p = 7
         while r % p != 0 { p += 2 }
      }
      i64buf_store(fac, nf, p)
      nf += 1
      r = r / p
   }
   i64buf_store(fac, nf, 0)
   def plan = i64buf_new(16)
   i64buf_store(plan, 0, n)
   i64buf_store(plan, 1, int(c))
   i64buf_store(plan, 2, int(sn))
   i64buf_store(plan, 3, int(rev))
   i64buf_store(plan, 4, int(f64buf_new(n + 16)))
   i64buf_store(plan, 5, int(f64buf_new(n + 16)))
   i64buf_store(plan, 6, pow2 ? 1 : 0)
   i64buf_store(plan, 7, int(fac))
   i64buf_store(plan, 8, int(f64buf_new(n + 64)))
   i64buf_store(plan, 9, int(f64buf_new(n + 64)))
   plan
}

fn fft_is_pow2(any plan) bool { load64_i(int(plan), 48) == 1 }

fn fft_size(any plan) int { load64_i(int(plan), 0) }

fn fft_rev(any plan) any {
   "Bit-reversal table (i64buf); fused loaders can write inputs at rev[j] and call fft_butterflies."
   load64_i(int(plan), 24)
}

fn fft_permute(any plan, any re, any im) {
   "Applies the bit-reversal permutation in place."
   def pp = int(plan)
   def n = load64_i(pp, 0)
   def rev = load64_i(pp, 24)
   def pr = int(re)
   def pi = int(im)
   mut i = 0
   while i < n {
      def j = load64_i(rev, i * 8)
      if j > i {
         def tr = load64_f64(pr, i * 8)
         def ti = load64_f64(pi, i * 8)
         store64_f64(pr, load64_f64(pr, j * 8), i * 8)
         store64_f64(pi, load64_f64(pi, j * 8), i * 8)
         store64_f64(pr, tr, j * 8)
         store64_f64(pi, ti, j * 8)
      }
      i += 1
   }
}

@inline
fn _fr(int p, int i) f64 { load64_f64(p, i * 8) }

@inline
fn _fw(int p, int i, f64 v) { store64_f64(p, v, i * 8) }

fn fft_butterflies(any plan, any re, any im) {
   "Radix-2 stages on bit-reversed input (forward kernel e^-2*pi*i*jk/n)."
   def int pp = int(plan)
   def int n = load64_i(pp, 0)
   def int pc = load64_i(pp, 8)
   def int ps = load64_i(pp, 16)
   def int pr = int(re)
   def int pi = int(im)
   ;; Stage 1 (ln == 2): twiddle is always (1, 0).
   if n >= 2 {
      mut int i = 0
      while i < n {
         def f64 ar = _fr(pr, i)
         def f64 ai = _fr(pi, i)
         def f64 br = _fr(pr, i + 1)
         def f64 bi = _fr(pi, i + 1)
         _fw(pr, i, ar + br)
         _fw(pi, i, ai + bi)
         _fw(pr, i + 1, ar - br)
         _fw(pi, i + 1, ai - bi)
         i += 2
      }
   }
   ;; Stage 2 (ln == 4): twiddles are (1, 0) and (0, -1).
   if n >= 4 {
      mut int i = 0
      while i < n {
         def f64 a0r = _fr(pr, i)
         def f64 a0i = _fr(pi, i)
         def f64 b0r = _fr(pr, i + 2)
         def f64 b0i = _fr(pi, i + 2)
         _fw(pr, i, a0r + b0r)
         _fw(pi, i, a0i + b0i)
         _fw(pr, i + 2, a0r - b0r)
         _fw(pi, i + 2, a0i - b0i)
         def f64 a1r = _fr(pr, i + 1)
         def f64 a1i = _fr(pi, i + 1)
         def f64 b1r = _fr(pr, i + 3)
         def f64 b1i = _fr(pi, i + 3)
         ;; (b1r + i*b1i) * (-i) = b1i - i*b1r
         _fw(pr, i + 1, a1r + b1i)
         _fw(pi, i + 1, a1i - b1r)
         _fw(pr, i + 3, a1r - b1i)
         _fw(pi, i + 3, a1i + b1r)
         i += 4
      }
   }
   mut int ln = 8
   while ln <= n {
      def int half = ln >> 1
      def int step = n / ln
      mut int i = 0
      while i < n {
         mut int k = 0
         mut int tw = 0
         while k < half {
            def f64 wr = _fr(pc, tw)
            def f64 wi = _fr(ps, tw)
            def int a = i + k
            def int b = a + half
            def f64 br = _fr(pr, b)
            def f64 bi = _fr(pi, b)
            def f64 tr = br * wr - bi * wi
            def f64 ti = br * wi + bi * wr
            def f64 ar = _fr(pr, a)
            def f64 ai = _fr(pi, a)
            _fw(pr, b, ar - tr)
            _fw(pi, b, ai - ti)
            _fw(pr, a, ar + tr)
            _fw(pi, a, ai + ti)
            tw += step
            k += 1
         }
         i += ln
      }
      ln = ln << 1
   }
}

fn _rec(int n_total, int tc, int ts, int fac, int level, int xr, int xi, int xo, int xs, int yr, int yi, int yo, int n, int tr, int ti) {
   if n == 1 {
      store64_f64(yr, load64_f64(xr, xo * 8), yo * 8)
      store64_f64(yi, load64_f64(xi, xo * 8), yo * 8)
      return
   }
   def p = load64_i(fac, level * 8)
   def m = n / p
   mut r = 0
   while r < p {
      _rec(n_total, tc, ts, fac, level + 1, xr, xi, xo + r * xs, xs * p, yr, yi, yo + r * m, m, tr, ti)
      r += 1
   }
   def step = n_total / n
   def pstep = n_total / p
   mut k = 0
   while k < m {
      ;; twiddled inputs
      r = 0
      while r < p {
         def idx = (r * k * step) % n_total
         def wr = load64_f64(tc, idx * 8)
         def wi = load64_f64(ts, idx * 8)
         def ar = load64_f64(yr, (yo + r * m + k) * 8)
         def ai = load64_f64(yi, (yo + r * m + k) * 8)
         store64_f64(tr, ar * wr - ai * wi, r * 8)
         store64_f64(ti, ar * wi + ai * wr, r * 8)
         r += 1
      }
      mut q = 0
      while q < p {
         mut sr = 0.0
         mut si = 0.0
         r = 0
         while r < p {
            def idx = ((r * q) % p) * pstep
            def wr = load64_f64(tc, idx * 8)
            def wi = load64_f64(ts, idx * 8)
            def ar = load64_f64(tr, r * 8)
            def ai = load64_f64(ti, r * 8)
            sr += ar * wr - ai * wi
            si += ar * wi + ai * wr
            r += 1
         }
         store64_f64(yr, sr, (yo + k + q * m) * 8)
         store64_f64(yi, si, (yo + k + q * m) * 8)
         q += 1
      }
      k += 1
   }
}

fn fft(any plan, any re, any im) {
   "Forward FFT in place: X[k] = sum x[j] e^(-2 pi i j k / n)."
   def pq = int(plan)
   if load64_i(pq, 48) == 1 {
      fft_permute(plan, re, im)
      fft_butterflies(plan, re, im)
      return
   }
   def n = load64_i(pq, 0)
   def wr = load64_i(pq, 32)
   def wi = load64_i(pq, 40)
   _rec(n, load64_i(pq, 8), load64_i(pq, 16), load64_i(pq, 56), 0, int(re), int(im), 0, 1, wr, wi, 0, n, load64_i(pq, 64), load64_i(pq, 72))
   def pr = int(re)
   def pi = int(im)
   mut i = 0
   while i < n {
      store64_f64(pr, load64_f64(wr, i * 8), i * 8)
      store64_f64(pi, load64_f64(wi, i * 8), i * 8)
      i += 1
   }
}

fn ifft(any plan, any re, any im) {
   "Unnormalised inverse FFT in place (divide by n for the true inverse)."
   fft(plan, im, re)
}
