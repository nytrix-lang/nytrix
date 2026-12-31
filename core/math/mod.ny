;; Keywords: math scalar integer float bigint rational complex vector matrix ring finite-field polynomial random statistics simd number-theory
;; Numeric types, algorithms, vectors, matrices, parsers, and cryptographic tools.
;; References:
;; - core
;; Documentation:
;; ## Scope
;; `core.math` groups numeric representations, algorithms, and parsers. Use the
;; narrowest owning namespace so type and performance expectations remain clear.
;;
;; ## Namespaces
;; - **Integers and floating point:** `core.math.integer`, `core.math.float`,
;;   and `core.math.scalar`
;; - **Big integers and rational values:** `core.math.big` and `core.math.bigrat`
;; - **Vectors, matrices, quaternions, and statistics:** `core.math.vector`,
;;   `core.math.matrix`, `core.math.quat`, and `core.math.stat`
;; - **Data formats and parsers:** `core.math.parse.data`
;; - **Images, fonts, and 3D assets:** `core.math.parse.img`,
;;   `core.math.parse.font`, and `core.math.parse.3d`
;; - **Hashes and checksums:** `core.math.hash`
;; - **Classical, symmetric, and block ciphers:** `core.math.cipher`
;; - **Public-key schemes:** `core.math.public_key`
;; - **Number theory, factorization, and lattices:** `core.math.number`,
;;   `core.math.factorization`, and `core.math.lattice`
;; - **Algebra, transforms, and coding:** `core.math.algebra`,
;;   `core.math.transform`, and `core.math.coding`
;;
;; ## Notes
;; The algorithm namespaces are focused tools. For example,
;; `core.math.factorization.xor` searches factor pairs under an XOR
;; constraint; it is not a general factorization engine.
module core.math(backends,
   PI, PHI, E, TAU, LN2, LN10,
   abs, min, max, pow, mod, clamp, clamp01, sign, sqrt, gcd, lcm, factorial, lerp,
   sin, cos, tan, asin, acos, atan, atan2,
   log, log2, log10, exp,
   floor, ceil, round, fmod,
   Complex, complex, c64, c128, is_complex, real, imag, re, im, conj, abs2,
   ring, Zmod, Integers, ZmodElem, zmod_ring, zmod_elem, is_zmod_ring, is_zmod,
   PolynomialRing, Poly, poly_ring, poly_elem, is_poly_ring, is_poly_elem)
use core
use core.math.float
use core.math.integer (igcd, ilcm)
use core.math.ring
use core.math.backends
use core.math.complex as cmplx

def f64 PI   = 3.14159265358979323846
def f64 PHI  = 1.61803398874989484820
def f64 E    = 2.71828182845904523536
def f64 TAU  = 2.0 * PI
def f64 LN2  = 0.69314718055994530941
def f64 LN10 = 2.30258509299404568402

fn abs(any x) any {
   "Absolute value."
   if is_float(x) {
      if flt(float(x), float(0)) { return fsub(float(0), float(x)) }
      return float(x)
   }
   if x < 0 { return 0 - x }
   return x
}

;; min/max/clamp/mod/pow return their operands' kind (int stays int), like
;; abs above. A `number` return type made native lowering treat them as f64,
;; which broke integer callers once selective imports took precedence over
;; the core prelude (`use core.math (max, min)` in core.os.render.viewer.interface.toolkit.flex).
fn min(any a, any b) any {
   "Minimum of two values."
   if a < b { return a }
   return b
}

fn max(any a, any b) any {
   "Maximum of two values."
   if a > b { return a }
   return b
}

fn pow(any a, any b) any {
   "Power: a^b."
   if is_float(a) || is_float(b) { return __flt_pow(float(a), float(b)) }
   if b == 0 { return 1.0 }
   if b < 0 { return 1.0 / pow(a, -b) }
   mut res = 1.0
   mut i = 0
   while i < b {
      res = res * a
      i += 1
   }
   return res
}

fn mod(any a, any b) any {
   "Modulo: a mod b."
   if is_float(a) || is_float(b) { return __flt_fmod(float(a), float(b)) }
   if b == 0 { return 0 }
   mut res = a - (a / b) * b
   if res < 0 { res = res + abs(b) }
   return res
}

fn clamp(any x, any lo, any hi) any {
   "Clamp x to [lo, hi]."
   if x < lo { return lo }
   if x > hi { return hi }
   return x
}

fn clamp01(number x) f64 {
   "Clamp x to [0.0, 1.0]."
   def v = float(x)
   if v < 0.0 { return 0.0 }
   if v > 1.0 { return 1.0 }
   v
}

fn sign(number x) int {
   "Sign of x: -1, 0, or 1."
   if x == 0 { return 0 }
   if x < 0 { return -1 }
   return 1
}

fn sqrt(number x) f64 {
   "Square root via Newton's method."
   if x == 0 { return 0.0 }
   __flt_sqrt(float(x))
}

fn gcd(int a, int b) int {
   "Greatest common divisor."
   igcd(a, b)
}

fn lcm(int a, int b) int {
   "Least common multiple."
   ilcm(a, b)
}

fn factorial(number n) number {
   "Factorial: n!"
   if n <= 1 { return 1 }
   mut res = 1
   mut i = 2
   while i <= n {
      res = res * i
      i += 1
   }
   return res
}

fn _math_lerp(number a, number b, number t) number { return a + (b - a) * t }

fn lerp(number a, number b, number t) number {
   "Linear interpolation: a + (b-a)*t."
   _math_lerp(a, b, t)
}

fn complex(any real_part=0.0, any imag_part=0.0) complex { cmplx.complex(real_part, imag_part) }

fn Complex(any real_part=0.0, any imag_part=0.0) complex { cmplx.Complex(real_part, imag_part) }

fn c64(any real_part=0.0, any imag_part=0.0) c64 { cmplx.c64(real_part, imag_part) }

fn c128(any real_part=0.0, any imag_part=0.0) c128 { cmplx.c128(real_part, imag_part) }

fn is_complex(any z) bool { cmplx.is_complex(z) }

fn real(complex z) f64 { cmplx.real(z) }

fn imag(complex z) f64 { cmplx.imag(z) }

fn re(complex z) f64 { cmplx.re(z) }

fn im(complex z) f64 { cmplx.im(z) }

fn conj(complex z) complex { cmplx.conj(z) }

fn abs2(complex z) f64 { cmplx.abs2(z) }
def f64 _HALF_PI = PI / 2.0

fn sin(number x) f64 {
   "Sine(radians)."
   __flt_sin(float(x))
}

fn cos(number x) f64 {
   "Cosine(radians)."
   __flt_cos(float(x))
}

fn tan(number x) f64 {
   "Tangent(radians)."
   __flt_tan(float(x))
}

fn atan(number x) f64 {
   "Arc tangent(radians)."
   __flt_atan(float(x))
}

fn atan2(number y, number x) f64 {
   "Arc tangent with quadrant handling."
   __flt_atan2(float(y), float(x))
}

fn asin(number x) f64 {
   "Arc sine(radians)."
   __flt_asin(clamp(float(x), -1.0, 1.0))
}

fn acos(number x) f64 {
   "Arc cosine(radians)."
   __flt_acos(clamp(float(x), -1.0, 1.0))
}

fn exp(number x) f64 {
   "Natural exponential: e^x."
   __flt_exp(float(x))
}

fn log(number x) f64 {
   "Natural logarithm."
   __flt_log(float(x))
}

fn log2(number x) f64 {
   "Base-2 logarithm."
   __flt_log2(float(x))
}

fn log10(number x) f64 {
   "Base-10 logarithm."
   __flt_log10(float(x))
}

fn fmod(number a, number b) f64 {
   "Floating point modulo."
   __flt_fmod(float(a), float(b))
}

fn floor(number x) int {
   "Floor function."
   __flt_floor(float(x))
}

fn ceil(number x) int {
   "Ceiling function."
   __flt_ceil(float(x))
}

fn round(number x) int {
   "Round to nearest integer."
   __flt_round(float(x))
}

impl int, f64, f32 {
   @inline
   fn abs(self x) number { abs(x) }
   @inline
   fn min(self x, number y) number { min(x, y) }
   @inline
   fn max(self x, number y) number { max(x, y) }
   @inline
   fn pow(self x, number y) number { pow(x, y) }
   @inline
   fn mod(self x, number y) number { mod(x, y) }
   @inline
   fn clamp(self x, number lo, number hi) number { clamp(x, lo, hi) }
   @inline
   fn clamp01(self x) f64 { clamp01(x) }
   @inline
   fn sign(self x) int { sign(x) }
   @inline
   fn sqrt(self x) f64 { sqrt(x) }
   @inline
   fn lerp(self x, number y, number t) number { _math_lerp(x, y, t) }
   @inline
   fn sin(self x) f64 { sin(x) }
   @inline
   fn cos(self x) f64 { cos(x) }
   @inline
   fn tan(self x) f64 { tan(x) }
   @inline
   fn atan(self x) f64 { atan(x) }
   @inline
   fn asin(self x) f64 { asin(x) }
   @inline
   fn acos(self x) f64 { acos(x) }
   @inline
   fn exp(self x) f64 { exp(x) }
   @inline
   fn log(self x) f64 { log(x) }
   @inline
   fn log2(self x) f64 { log2(x) }
   @inline
   fn log10(self x) f64 { log10(x) }
   @inline
   fn fmod(self x, number y) f64 { fmod(x, y) }
   @inline
   fn floor(self x) int { floor(x) }
   @inline
   fn ceil(self x) int { ceil(x) }
   @inline
   fn round(self x) int { round(x) }
}

impl int {
   @inline
   fn gcd(self x, number y) number { gcd(x, y) }
   @inline
   fn lcm(self x, number y) number { lcm(x, y) }
   @inline
   fn factorial(self x) number { factorial(x) }
}
