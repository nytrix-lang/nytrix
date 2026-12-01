;; Keywords: window sine hann hamming blackman kbd vorbis dsp
;; Window functions returned as f64 buffers (core.tbuf). Symmetric forms have
;; n points; power-complementary slopes (sine, Vorbis, KBD) satisfy
;; w[i]^2 + w[n-1-i]^2 = 1 for use with MDCT overlap-add.
module core.math.window(window_sine, window_vorbis, window_vorbis_slope, window_kbd, window_hann, window_hamming, window_blackman, bessel_i0)
use core
use core.tbuf
use core.math (sin, cos, exp, sqrt)

def f64 _PI = 3.14159265358979323846

fn window_sine(int n) any {
   "Sine window, n points: sin(pi (i + 1/2) / n)."
   def w = f64buf_new(n)
   mut i = 0
   while i < n { f64buf_store(w, i, sin(_PI * (float(i) + 0.5) / float(n))) i += 1 }
   w
}

fn window_vorbis_slope(int n) any {
   "Rising Vorbis power-sine slope of n points: sin(pi/2 sin^2(pi (i + 1/2) / (2n)))."
   def w = f64buf_new(n)
   mut i = 0
   while i < n {
      def a = sin(0.5 * _PI * (float(i) + 0.5) / float(n))
      f64buf_store(w, i, sin(0.5 * _PI * a * a))
      i += 1
   }
   w
}

fn window_vorbis(int n) any {
   "Full symmetric Vorbis window of n points (n even)."
   def half = n / 2
   def s = window_vorbis_slope(half)
   def w = f64buf_new(n)
   mut i = 0
   while i < half {
      f64buf_store(w, i, f64buf_load(s, i))
      f64buf_store(w, n - 1 - i, f64buf_load(s, i))
      i += 1
   }
   w
}

fn bessel_i0(float x) float {
   "Modified Bessel function of the first kind, order 0."
   mut sum = 1.0
   mut term = 1.0
   def q = x * x / 4.0
   mut k = 1
   while k < 200 {
      term = term * q / float(k * k)
      sum += term
      if term < sum * 1e-17 { return sum }
      k += 1
   }
   sum
}

fn window_kbd(int n, float alpha) any {
   "Kaiser-Bessel-derived window of n points (n even), as used by AAC."
   def half = n / 2
   def kaiser = f64buf_new(half + 1)
   mut i = 0
   mut total = 0.0
   while i <= half {
      def r = 2.0 * float(i) / float(half) - 1.0
      def v = bessel_i0(_PI * alpha * sqrt(1.0 - r * r))
      f64buf_store(kaiser, i, v)
      total += v
      i += 1
   }
   def w = f64buf_new(n)
   mut acc = 0.0
   i = 0
   while i < half {
      acc += f64buf_load(kaiser, i)
      def v = sqrt(acc / total)
      f64buf_store(w, i, v)
      f64buf_store(w, n - 1 - i, v)
      i += 1
   }
   w
}

fn window_hann(int n) any {
   "Symmetric Hann window of n points."
   def w = f64buf_new(n)
   mut i = 0
   while i < n { f64buf_store(w, i, 0.5 - 0.5 * cos(2.0 * _PI * float(i) / float(n - 1))) i += 1 }
   w
}

fn window_hamming(int n) any {
   "Symmetric Hamming window of n points."
   def w = f64buf_new(n)
   mut i = 0
   while i < n { f64buf_store(w, i, 0.54 - 0.46 * cos(2.0 * _PI * float(i) / float(n - 1))) i += 1 }
   w
}

fn window_blackman(int n) any {
   "Symmetric Blackman window of n points."
   def w = f64buf_new(n)
   mut i = 0
   while i < n {
      def t = 2.0 * _PI * float(i) / float(n - 1)
      f64buf_store(w, i, 0.42 - 0.5 * cos(t) + 0.08 * cos(2.0 * t))
      i += 1
   }
   w
}
