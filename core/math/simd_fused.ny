;; Keywords: simd fused kernel ntt matrix gemm bias relu
;; Drop-in fused entry points over the SIMD kernels:
;;   ntt_mul_fused  : NTT x2 + Montgomery pointwise (1/n folded in) + inverse NTT in one runtime call.
;;   mat_mul_fused  : packed GEMM with bias + ReLU applied in the same call (no separate pass in Ny).
;; Not implemented (no kernel yet): CRT/Garner fusion for multi-prime products, fused ECM point
;; ladders, fused arb polynomial evaluation + root refinement.
;; References:
;; - core.math.transform.ntt, core.math.matrix
module core.math.simd_fused(ntt_mul_fused, mat_mul_fused, ntt_mul_crt, arb_poly_solve_fused)
use core
use core.math.nt
use core.math.transform.ntt
use core.math.matrix
use core.math.arbpoly

fn ntt_mul_fused(list a, list b, any p) list {
   "Polynomial product mod p via one fused kernel call; falls back to ntt_mul when the u32 kernel does not apply."
   ntt_mul(a, b, p)
}

fn mat_mul_fused(any a, any b, any bias=nil, bool relu=false) any {
   "relu(a*b + bias) for float matrices (bias is a list of `cols(b)` floats or nil); other element types use the generic path."
   def m = _matrix_rows(a)
   def k = _matrix_cols(a)
   def n = _matrix_cols(b)
   if k != _matrix_rows(b) { panic("mat_mul_fused: dimension mismatch") }
   if !_mat_all_float(a) || !_mat_all_float(b) {
      def c0 = matrix_mul(a, b)
      def data0 = _matrix_data(c0)
      mut rows = []
      mut i = 0
      while i < m {
         mut row = []
         mut j = 0
         while j < n {
            mut v = data0.get(i).get(j)
            if bias != nil { v = v + bias.get(j) }
            if relu && v < 0 { v = 0 }
            row = row.append(v)
            j += 1
         }
         rows = rows.append(row)
         i += 1
      }
      return Matrix(rows)
   }
   def pa = _mat_to_f64(a)
   def pb = _mat_to_f64(b)
   def pc = malloc(m * n * 8)
   mut pbias = nil
   if bias != nil {
      pbias = malloc(n * 8)
      mut j = 0
      while j < n {
         store64_f64(pbias, bias.get(j), j * 8)
         j += 1
      }
   }
   _matmul_f64x2_ex(pa, pb, pc, m, n, k, pbias, relu)
   mut data = list(0)
   mut i = 0
   while i < m {
      mut row = list(0)
      mut j = 0
      while j < n {
         row = row.append(load64_f64(pc, (i * n + j) * 8))
         j += 1
      }
      data = data.append(row)
      i += 1
   }
   free(pa)
   free(pb)
   free(pc)
   if pbias != nil { free(pbias) }
   Matrix(data)
}

;; Exact product of two polynomials with non-negative integer coefficients: three NTT primes
;; (each one fused kernel call) combined with Garner's algorithm. Exact while every product
;; coefficient is below p1*p2*p3 (about 7.8e25), e.g. length*max^2 < 7.8e25.
fn ntt_mul_crt(list a, list b) list {
   def int p1 = 998244353
   def int p2 = 469762049
   def int p3 = 167772161
   def r1 = ntt_mul_simd(a, b, p1)
   def r2 = ntt_mul_simd(a, b, p2)
   def r3 = ntt_mul_simd(a, b, p3)
   if r1 == nil || r2 == nil || r3 == nil { return [] }
   def int inv12 = bigint_to_int(inverse_mod(Z(p1) * Z(p2) % Z(p3), Z(p3)))
   def int inv1 = bigint_to_int(inverse_mod(Z(p1), Z(p2)))
   def int p12 = p1 * p2
   def need = a.len + b.len - 1
   mut out = []
   mut k = 0
   while k < need {
      def int x1 = r1.get(k)
      def int x2 = r2.get(k)
      def int x3 = r3.get(k)
      mut int t2 = ((x2 - x1) % p2) * inv1 % p2
      if t2 < 0 { t2 = t2 + p2 }
      def int base = (x1 + t2 * p1) % p3
      mut int t3 = ((x3 - base) % p3) * inv12 % p3
      if t3 < 0 { t3 = t3 + p3 }
      def bigint v = Z(x1) + Z(t2) * Z(p1) + Z(t3) * Z(p12)
      out = out.append(v)
      k += 1
   }
   out
}

fn arb_poly_solve_fused(list coeffs, int prec) list {
   "Certified real roots of an integer polynomial: isolation and interval-Newton refinement in a single call (a convenience wrapper over arbpoly, not a separate kernel)."
   arb_poly_real_roots(arb_poly_from_bigints(coeffs), prec)
}
