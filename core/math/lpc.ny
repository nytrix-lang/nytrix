;; Keywords: lpc linear prediction levinson durbin autocorrelation synthesis flac
;; Linear prediction helpers shared by audio codecs.
;;  - Integer restoration (FLAC fixed and quantised-LPC predictors) on i64 tbufs.
;;  - Floating point autocorrelation, Levinson-Durbin, analysis and synthesis
;;    filters on f64 tbufs. Coefficient convention: x[i] ~ sum_j a[j] x[i-1-j].
module core.math.lpc(lpc_restore, lpc_fixed_restore, lpc_autocorr, lpc_levinson, lpc_residual, lpc_synthesis)
use core
use core.tbuf

fn lpc_restore(any samples, int start, int n, any coefs, int order, int shift) {
   "Adds the quantised-LPC prediction to samples[start..n) in place (residual in, signal out)."
   def p = int(samples)
   def c = int(coefs)
   mut i = start
   while i < n {
      mut pred = 0
      mut j = 0
      while j < order {
         pred += load64_i(c, j * 8) * load64_i(p, (i - j - 1) * 8)
         j += 1
      }
      if shift < 0 { pred = pred << (0 - shift) } else { pred = pred >> shift }
      store64_i(p, load64_i(p, i * 8) + pred, i * 8)
      i += 1
   }
}

fn lpc_fixed_restore(any samples, int start, int n, int order) {
   "Restores FLAC fixed predictor orders 0-4 in place."
   def p = int(samples)
   mut i = start
   while i < n {
      mut pred = 0
      if order == 1 { pred = load64_i(p, (i - 1) * 8) }
      elif order == 2 { pred = 2 * load64_i(p, (i - 1) * 8) - load64_i(p, (i - 2) * 8) }
      elif order == 3 { pred = 3 * (load64_i(p, (i - 1) * 8) - load64_i(p, (i - 2) * 8)) + load64_i(p, (i - 3) * 8) }
      elif order == 4 {
         pred = 4 * (load64_i(p, (i - 1) * 8) + load64_i(p, (i - 3) * 8)) - 6 * load64_i(p, (i - 2) * 8) - load64_i(p, (i - 4) * 8)
      }
      store64_i(p, load64_i(p, i * 8) + pred, i * 8)
      i += 1
   }
}

fn lpc_autocorr(any x, int n, int lags, any out) {
   "out[k] = sum_i x[i] x[i+k] for k in [0, lags]; out holds lags + 1 f64 values."
   def px = int(x)
   def po = int(out)
   mut k = 0
   while k <= lags {
      mut s = 0.0
      mut i = 0
      while i + k < n {
         s += load64_f64(px, i * 8) * load64_f64(px, (i + k) * 8)
         i += 1
      }
      store64_f64(po, s, k * 8)
      k += 1
   }
}

fn lpc_levinson(any r, int order, any a) float {
   "Levinson-Durbin: autocorrelation r[0..order] to predictor a[0..order-1]; returns the final error."
   def pr = int(r)
   def pa = int(a)
   def tmp = f64buf_new(order + 1)
   def pt = int(tmp)
   mut err = load64_f64(pr, 0)
   mut i = 0
   while i < order { store64_f64(pa, 0.0, i * 8) i += 1 }
   if err <= 0.0 { return 0.0 }
   i = 0
   while i < order {
      mut acc = load64_f64(pr, (i + 1) * 8)
      mut j = 0
      while j < i {
         acc -= load64_f64(pa, j * 8) * load64_f64(pr, (i - j) * 8)
         j += 1
      }
      def k = acc / err
      j = 0
      while j < i {
         store64_f64(pt, load64_f64(pa, j * 8) - k * load64_f64(pa, (i - 1 - j) * 8), j * 8)
         j += 1
      }
      j = 0
      while j < i { store64_f64(pa, load64_f64(pt, j * 8), j * 8) j += 1 }
      store64_f64(pa, k, i * 8)
      err = err * (1.0 - k * k)
      if err <= 0.0 { return 0.0 }
      i += 1
   }
   err
}

fn lpc_residual(any a, int order, any x, int n, any out) {
   "FIR analysis: out[i] = x[i] - sum_j a[j] x[i-1-j] (samples before 0 read as zero)."
   def pa = int(a)
   def px = int(x)
   def po = int(out)
   mut i = 0
   while i < n {
      mut s = load64_f64(px, i * 8)
      mut j = 0
      while j < order && j < i {
         s -= load64_f64(pa, j * 8) * load64_f64(px, (i - 1 - j) * 8)
         j += 1
      }
      store64_f64(po, s, i * 8)
      i += 1
   }
}

fn lpc_synthesis(any a, int order, any e, int n, any out) {
   "All-pole synthesis: out[i] = e[i] + sum_j a[j] out[i-1-j]. e and out may alias."
   def pa = int(a)
   def pe = int(e)
   def po = int(out)
   mut i = 0
   while i < n {
      mut s = load64_f64(pe, i * 8)
      mut j = 0
      while j < order && j < i {
         s += load64_f64(pa, j * 8) * load64_f64(po, (i - 1 - j) * 8)
         j += 1
      }
      store64_f64(po, s, i * 8)
      i += 1
   }
}
