;; Linear unsigned radiance in tightly packed little-endian RGBA16F.
module core.math.parse.img.hdr(half_value, radiance_half, float_bits_half, clean_half, half_units, average_half_units)
use core
use core.math

fn clean_half(int bits) int {
   ;; Environment radiance cannot be negative. Saturate infinities and map
   ;; NaNs to zero, not to an invalid BC6H endpoint.
   if (bits & 0x8000) != 0 { return 0 }
   if bits >= 0x7c00 { return bits == 0x7c00 ? 0x7bff : 0 }
   bits
}

fn half_value(int bits) f64 {
   def int h = clean_half(bits & 65535)
   def int e = h >> 10
   def int m = h & 1023
   if e == 0 { return float(m) * 0.000000059604644775390625 }
   (1.0 + float(m) / 1024.0) * pow(2.0, float(e - 15))
}

@inline
fn half_units(int bits) int {
   ;; Exact integer multiples of the smallest binary16 subnormal (2^-24).
   def int h = clean_half(bits & 65535)
   def int e = h >> 10
   def int m = h & 1023
   e == 0 ? m : (1024 + m) << (e - 1)
}

fn average_half_units(int sum, int count) int {
   ;; Linear radiance averaging without pow/log or host floating rounding.
   ;; Find the binary16 exponent in five integer tests, then round to even.
   if sum <= 0 || count <= 0 { return 0 }
   mut int q = sum / count
   mut int shift = 0
   if q >= (1024 << 16) { q = q >> 16 shift += 16 }
   if q >= (1024 << 8) { q = q >> 8 shift += 8 }
   if q >= (1024 << 4) { q = q >> 4 shift += 4 }
   if q >= (1024 << 2) { q = q >> 2 shift += 2 }
   if q >= 2048 { shift += 1 }
   def int divisor = count << shift
   mut int mant = sum / divisor
   def int remainder = sum % divisor
   if remainder * 2 > divisor || (remainder * 2 == divisor && (mant & 1) != 0) { mant += 1 }
   min(0x7bff, (shift << 10) + mant)
}

fn float_bits_half(int bits) int {
   ;; Round binary32 to binary16, ties to even. Unsigned finite radiance.
   if (bits & 0x80000000) != 0 { return 0 }
   def int e = (bits >> 23) & 255
   def int m = bits & 0x7fffff
   if e == 255 { return m == 0 ? 0x7bff : 0 }
   if e > 142 { return 0x7bff }
   if e < 102 { return 0 }
   if e < 113 {
      def int shift = 126 - e
      def int mant = m | 0x800000
      def int q = mant >> shift
      def int r = mant & ((1 << shift) - 1)
      def int mid = 1 << (shift - 1)
      return q + ((r > mid || (r == mid && (q & 1) != 0)) ? 1 : 0)
   }
   def int q = ((e - 112) << 10) | (m >> 13)
   def int r = m & 8191
   min(0x7bff, q + ((r > 4096 || (r == 4096 && (q & 1) != 0)) ? 1 : 0))
}

fn radiance_half(f64 v) int {
   if !(v > 0.0) { return 0 }
   if v >= 65504.0 { return 0x7bff }
   if v < 0.00006103515625 { return int(v * 16777216.0 + 0.5) }
   def int e = int(floor(log2(v)))
   min(0x7bff, ((e + 15) << 10) + int((v / pow(2.0, float(e)) - 1.0) * 1024.0 + 0.5))
}
