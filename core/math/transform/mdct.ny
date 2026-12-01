;; Keywords: mdct imdct transform tdac overlap-add vorbis aac opus
;; Modified discrete cosine transform through an FFT-based DCT-IV.
;; For a window of n samples (m = n / 2 coefficients):
;;   imdct: y[i] = sum_k X[k] cos(2 pi / n (i + 1/2 + n/4)(k + 1/2)), i < n
;;   mdct:  X[k] = sum_i x[i] cos(2 pi / n (i + 1/2 + n/4)(k + 1/2)), k < m
;; Neither applies a window or scale; callers window and normalise.
module core.math.transform.mdct(mdct_plan, imdct, mdct)
use core
use core.tbuf
use core.math.transform.dct as dct

fn mdct_plan(int n) any {
   "Plan for window length n (power of two, n >= 8)."
   def m = n / 2
   def plan = i64buf_new(8)
   i64buf_store(plan, 0, n)
   i64buf_store(plan, 1, int(dct.dct4_plan(m)))
   i64buf_store(plan, 2, int(f64buf_new(m + 8)))
   i64buf_store(plan, 3, int(f64buf_new(m + 8)))
   plan
}

@inline
fn _fr(int p, int i) f64 { load64_f64(p, i * 8) }

@inline
fn _fw(int p, int i, f64 v) { store64_f64(p, v, i * 8) }

fn imdct(any plan, any x, any y) {
   "Inverse MDCT: m coefficients in x, n unwindowed samples out in y."
   def int pq = int(plan)
   def int n = load64_i(pq, 0)
   def int m = n >> 1
   def int hm = m >> 1
   def int q3 = 3 * hm
   def int u = load64_i(pq, 16)
   dct.dct4(load64_i(pq, 8), x, u)
   def int py = int(y)
   mut int k = 0
   while k < hm {
      def f64 v = _fr(u, k)
      _fw(py, k + q3, -v)
      _fw(py, q3 - 1 - k, -v)
      k += 1
   }
   while k < m {
      def f64 v = _fr(u, k)
      _fw(py, k - hm, v)
      _fw(py, q3 - 1 - k, -v)
      k += 1
   }
}

fn mdct(any plan, any x, any out) {
   "Forward MDCT: n samples in x, m coefficients out."
   def pq = int(plan)
   def n = load64_i(pq, 0)
   def m = n / 2
   def hm = m / 2
   def q3 = 3 * m / 2
   def v = load64_i(pq, 24)
   def px = int(x)
   mut k = 0
   while k < m {
      mut a = -load64_f64(px, (q3 - 1 - k) * 8)
      if k >= hm { a += load64_f64(px, (k - hm) * 8) }
      else { a -= load64_f64(px, (k + q3) * 8) }
      store64_f64(v, a, k * 8)
      k += 1
   }
   dct.dct4(load64_i(pq, 8), v, out)
}
