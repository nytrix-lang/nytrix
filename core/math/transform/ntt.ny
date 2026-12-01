;; Keywords: ntt number-theoretic-transform math crypto
;; Number Theoretic Transform (NTT) for fast polynomial multiplication.
;; Reference:
;; - https://en.wikipedia.org/wiki/Number-theoretic_transform
;; - https://cacr.uwaterloo.ca/hac/about/chap14.pdf
;; References:
;; - core.math.transform
module core.math.transform.ntt(ntt, intt, ntt_mul, ntt_is_power_of_2, ntt_get_root, ntt_simd, intt_simd, ntt_mul_simd)
use core
use core.math.nt
use core.math.simmd (ntt_u32_ptr, ntt_mul_u32_ptr)
use core.math.bin as bin
use core.os (env)

fn ntt_is_power_of_2(int n) bool {
   "Returns true when n is a positive power of two."
   if n <= 0 { return false }
   (n & (n - 1)) == 0
}

fn ntt_get_root(int n, any p) any {
   "Find an n-th root of unity in GF(p). p must be prime and n | (p - 1)."
   def q = Z(p)
   if (q - 1) % n != 0 { return nil }
   def phi = q - 1
   def k = phi / n
   mut g = Z(2)
   while g < q {
      def root = power_mod(g, k, q)
      if power_mod(root, n / 2, q) != 1 { return root }
      g += 1
   }
   nil
}

fn _ntt_mod(any x, any p) any {
   def r = mod(x, p)
   r < 0 ? r + p : r
}

fn _ntt_bit_reverse_copy(list a, int n) list {
   mut res = list(n)
   __list_set_len(res, n)
   mut i = 0
   while i < n {
      res[i] = 0
      i += 1
   }
   i = 0
   def bits = bit_length(n) - 1
   while i < n {
      mut rev = 0
      mut t = i
      mut b = 0
      while b < bits {
         rev = (rev << 1) | (t & 1)
         t = t >> 1
         b += 1
      }
      res[rev] = a.get(i)
      i += 1
   }
   res
}

mut any _ntt_root_cache = 0

fn _ntt_get_root_i(int n, int p) int {
   if _ntt_root_cache == 0 { _ntt_root_cache = dict(32) }
   def int key = (p << 26) ^ n
   def hit = _ntt_root_cache.get(key, 0)
   if hit != 0 { return int(hit) }
   if (p - 1) % n != 0 { return 0 }
   def int k = (p - 1) / n
   def int half = n >> 1
   mut int g = 2
   while g < p {
      def int root = _ipowmod(g, k, p)
      if _ipowmod(root, half, p) != 1 {
         _ntt_root_cache = _ntt_root_cache.set(key, root)
         return root
      }
      g += 1
   }
   0
}

fn ntt_simd(ptr a, int n, int p, int g) int {
   "In-place u32 NTT of a flat buffer (SIMD Montgomery butterflies). g is a primitive n-th root of unity mod p."
   ntt_u32_ptr(a, n, p, g, 0)
}

fn intt_simd(ptr a, int n, int p, int g) int {
   "In-place inverse u32 NTT of a flat buffer; g is the same primitive n-th root used forward."
   ntt_u32_ptr(a, n, p, _ipowmod(g % p, p - 2, p), 1)
}

;; Flat-buffer fast path used by ntt() when the modulus fits the u32 kernel (odd p < 2^31).
fn _ntt_try_simd(list a, any p, any g, bool inverse) any {
   def n = a.len
   def bigint q = Z(p)
   if n < 8 || q >= Z(2147483648) || q < Z(3) || q % Z(2) == Z(0) { return nil }
   def int pi = bigint_to_int(q)
   def buf = malloc(n * 4)
   if !buf { return nil }
   mut i = 0
   while i < n {
      def any ev = a.get(i)
      if is_int(ev) {
         def int ei = ev
         mut int er = ei % pi
         if er < 0 { er = er + pi }
         store32(buf, er, i * 4)
      } else {
         def bigint v = _ntt_mod(ev, q)
         store32(buf, bigint_to_int(v), i * 4)
      }
      i += 1
   }
   def int gi = bigint_to_int(Z(g))
   def ok = ntt_u32_ptr(buf, n, pi, gi, inverse ? 1 : 0)
   if ok != 1 {
      free(buf)
      return nil
   }
   mut res = list(n)
   __list_set_len(res, n)
   i = 0
   while i < n {
      res[i] = load32(buf, i * 4)
      i += 1
   }
   free(buf)
   res
}

fn ntt(list a, any p, any g) list {
   "Iterative NTT on list a modulo p with n-th root of unity g.
   n must be a power of 2 and a.len == n."
   def n = a.len
   if !ntt_is_power_of_2(n) { panic("NTT: length must be power of 2") }
   def fast = _ntt_try_simd(a, p, g, false)
   if fast != nil {
      if env("NY_SIMMD_DEBUG") != nil {
         def slow = _ntt_scalar_i64(a, bigint_to_int(Z(p)), bigint_to_int(Z(g)))
         mut i = 0
         while i < n {
            if to_str(slow.get(i)) != to_str(fast.get(i)) { panic("NY_SIMMD_DEBUG: ntt simd/scalar mismatch at " + to_str(i) + " fast=" + to_str(fast.get(i)) + " slow=" + to_str(slow.get(i))) }
            i += 1
         }
      }
      return fast
   }
   _ntt_scalar(a, p, g)
}

fn _ipowmod(int b, int e, int m) int {
   mut r = 1
   mut x = b % m
   mut k = e
   while k > 0 {
      if k % 2 == 1 { r = (r * x) % m }
      x = (x * x) % m
      k = k / 2
   }
   r
}

fn _ntt_scalar_i64(list a, int p, int g) list {
   "Scalar reference NTT for p < 2^31 using plain int arithmetic (also the NY_SIMMD_DEBUG oracle)."
   def n = a.len
   mut v = list(n)
   __list_set_len(v, n)
   def bits = bit_length(n) - 1
   mut i = 0
   while i < n {
      mut rev = 0
      mut t = i
      mut b = 0
      while b < bits {
         rev = (rev << 1) | (t & 1)
         t = t >> 1
         b += 1
      }
      def int ai = bigint_to_int(bigint_mod(Z(a.get(i)), Z(p)))
      v[rev] = ai
      i += 1
   }
   mut ln = 2
   while ln <= n {
      def half = ln / 2
      def wl = _ipowmod(g, n / ln, p)
      mut st = 0
      while st < n {
         mut w = 1
         mut j = 0
         while j < half {
            def int u = v.get(st + j)
            def int y0 = v.get(st + j + half)
            def int x = (y0 * w) % p
            mut s1 = u + x
            if s1 >= p { s1 = s1 - p }
            mut d1 = u - x
            if d1 < 0 { d1 = d1 + p }
            v[st + j] = s1
            v[st + j + half] = d1
            w = (w * wl) % p
            j += 1
         }
         st += ln
      }
      ln = ln * 2
   }
   v
}

fn _ntt_scalar(list a, any p, any g) list {
   def n = a.len
   def q = Z(p)
   def root = Z(g)
   mut A, s = _ntt_bit_reverse_copy(a, n), 1
   while (1 << s) <= n {
      def m = 1 << s
      def m2 = m / 2
      def wm = power_mod(root, n / m, q)
      mut k = 0
      while k < n {
         mut w, j = Z(1), 0
         while j < m2 {
            def t, u = _ntt_mod(w * A.get(k + j + m2), q), A.get(k + j)
            A[k + j] = _ntt_mod(u + t, q)
            A[k + j + m2] = _ntt_mod(u - t, q)
            w = _ntt_mod(w * wm, q)
            j += 1
         }
         k += m
      }
      s += 1
   }
   A
}

fn intt(list a, any p, any g) list {
   "Inverse NTT: returns original polynomial coefficients mod p."
   def n, q = a.len, Z(p)
   def gi = inverse_mod(Z(g), q)
   if ntt_is_power_of_2(n) {
      def fast = _ntt_try_simd(a, q, gi, true)
      if fast != nil { return fast }
   }
   def res = ntt(a, q, gi)
   def ni = inverse_mod(Z(n), q)
   mut i = 0
   while i < n {
      res[i] = _ntt_mod(res.get(i) * ni, q)
      i += 1
   }
   res
}

fn ntt_mul_simd(list a, list b, any p) any {
   "Fused SIMD polynomial product mod p (two NTTs + pointwise + inverse in one kernel call). Returns the padded n-length list like ntt_mul, or nil when p does not fit the u32 kernel or no root exists."
   def int na = a.len
   def int nb = b.len
   if na == 0 || nb == 0 { return nil }
   mut int pi = 0
   if is_int(p) {
      pi = int(p)
      if pi >= 2147483648 || pi < 3 || (pi & 1) == 0 { return nil }
   } else {
      def bigint q = Z(p)
      if q >= Z(2147483648) || q < Z(3) || q % Z(2) == Z(0) { return nil }
      pi = bigint_to_int(q)
   }
   def int need = na + nb - 1
   mut int n = 2
   while n < need { n = n << 1 }
   if (pi - 1) % n != 0 { return nil }
   def int root = _ntt_get_root_i(n, pi)
   if root == 0 { return nil }
   def pa = malloc(na * 4)
   def pb = malloc(nb * 4)
   def po = malloc(n * 4)
   if !pa || !pb || !po {
      if pa { free(pa) }
      if pb { free(pb) }
      if po { free(po) }
      return nil
   }
   mut int i = 0
   while i < na {
      def any ev = a.get(i)
      mut int er = 0
      if is_int(ev) {
         er = int(ev)
         if er < 0 || er >= pi { er = er % pi }
      } else {
         er = bigint_to_int(_ntt_mod(ev, Z(pi)))
      }
      if er < 0 { er = er + pi }
      store32(pa, er, i * 4)
      i += 1
   }
   i = 0
   while i < nb {
      def any ev = b.get(i)
      mut int er = 0
      if is_int(ev) {
         er = int(ev)
         if er < 0 || er >= pi { er = er % pi }
      } else {
         er = bigint_to_int(_ntt_mod(ev, Z(pi)))
      }
      if er < 0 { er = er + pi }
      store32(pb, er, i * 4)
      i += 1
   }
   def ok = ntt_mul_u32_ptr(pa, na, pb, nb, po, pi, root)
   mut res = nil
   if ok == 1 {
      res = list(n)
      __list_set_len(res, n)
      i = 0
      while i < need { res[i] = load32(po, i * 4)  i += 1 }
      while i < n { res[i] = 0  i += 1 }
   }
   free(pa)
   free(pb)
   free(po)
   res
}

fn ntt_mul(list a, list b, any p) list {
   "Fast polynomial multiplication mod p using NTT.
   Pads input to next power of 2."
   def fused = ntt_mul_simd(a, b, p)
   if fused != nil { return fused }
   def n1, n2 = a.len, b.len
   def min_n = n1 + n2 - 1
   mut n = 1
   while n < min_n { n = n << 1 }
   mut a_padded = clone(a)
   while a_padded.len < n { a_padded = a_padded.append(0) }
   mut b_padded = clone(b)
   while b_padded.len < n { b_padded = b_padded.append(0) }
   def q, g = Z(p), ntt_get_root(n, q)
   if g == nil { panic(f"NTT: no {n}-th root of unity modulo {p}") }
   def fa, fb = ntt(a_padded, q, g), ntt(b_padded, q, g)
   mut fc = list(n)
   __list_set_len(fc, n)
   mut i = 0
   while i < n {
      def bigint x1 = Z(fa.get(i))
      def bigint x2 = Z(fb.get(i))
      fc[i] = _ntt_mod(x1 * x2, q)
      i += 1
   }
   intt(fc, q, g)
}

#main {
   def p = 7681
   assert(ntt_is_power_of_2(1), "power of two 1")
   assert(ntt_is_power_of_2(8), "power of two 8")
   assert(!ntt_is_power_of_2(0), "power of two rejects zero")
   assert(!ntt_is_power_of_2(6), "power of two rejects six")
   def g4 = ntt_get_root(4, p)
   assert(g4 != nil, "root exists")
   assert(ntt_get_root(7, p) == nil, "missing root returns nil")
   def a = [1, 2, 3, 4]
   def transformed = ntt(a, p, g4)
   assert(transformed == [10, 6764, 7679, 913], "ntt transform")
   assert(intt(transformed, p, g4) == a, "ntt inverse roundtrip")
   def product = ntt_mul([1, 2, 3, 4], [1, 1, 1, 1], p)
   assert(product.get(0) == 1, "ntt_mul[0]")
   assert(product.get(1) == 3, "ntt_mul[1]")
   assert(product.get(2) == 6, "ntt_mul[2]")
   assert(product.get(3) == 10, "ntt_mul[3]")
   assert(product.get(4) == 9, "ntt_mul[4]")
   assert(product.get(5) == 7, "ntt_mul[5]")
   assert(product.get(6) == 4, "ntt_mul[6]")
   print("✓ math.transform.ntt self-test passed")
}
