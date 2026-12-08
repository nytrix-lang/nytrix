;; Keywords: reed-solomon rs ecc gf256 berlekamp-massey forney chien error-correction
;; Systematic Reed-Solomon codes over GF(2^8) (primitive polynomial 0x11d by default).
;; A codeword is `data` followed by `nsym` parity bytes; up to nsym / 2 byte errors
;; per codeword are corrected. Syndrome roots are alpha^(fcr + i).
module core.math.coding.rs(rs_new, rs_encode, rs_syndromes, rs_check, rs_decode)
use core
use core.tbuf

;; A code is [nsym, fcr, exp table (512), log table (256), generator (nsym + 1)].
fn _mul(int et, int lt, int a, int b) int {
   if a == 0 || b == 0 { return 0 }
   load64_i(et, (load64_i(lt, a * 8) + load64_i(lt, b * 8)) * 8)
}

fn _div(int et, int lt, int a, int b) int {
   if a == 0 { return 0 }
   load64_i(et, (load64_i(lt, a * 8) + 255 - load64_i(lt, b * 8)) * 8)
}

fn rs_new(int nsym, int fcr=0, int prim=0x11d) any {
   "Creates a code with nsym parity bytes(1 to 254), first consecutive root " +
   "alpha^fcr(0 to 254) and a primitive degree-8 polynomial; returns 0 for " +
   "invalid parameters or on allocation failure."
   if nsym < 1 || nsym > 254 || fcr < 0 || fcr > 254 { return 0 }
   if prim < 0x100 || prim > 0x1ff { return 0 }
   def et = i64buf_new(512)
   def lt = i64buf_new(256)
   if !et || !lt { return 0 }
   ;; alpha = x must generate all 255 nonzero elements exactly once; a
   ;; reducible or non-primitive polynomial revisits one early.
   mut i = 0
   while i < 256 { i64buf_store(lt, i, -1) i += 1 }
   mut x = 1
   i = 0
   while i < 255 {
      if load64_i(int(lt), x * 8) != -1 { return 0 }
      i64buf_store(et, i, x)
      i64buf_store(lt, x, i)
      x = x << 1
      if x >= 256 { x = x ^ prim }
      i += 1
   }
   if x != 1 { return 0 }
   while i < 512 { i64buf_store(et, i, load64_i(int(et), (i - 255) * 8)) i += 1 }
   i64buf_store(lt, 0, 0)
   def g = i64buf_new(nsym + 1)
   if !g { return 0 }
   i = 0
   while i <= nsym { i64buf_store(g, i, 0) i += 1 }
   i64buf_store(g, 0, 1)
   i = 0
   while i < nsym {
      ;; multiply g by (x + alpha^(fcr + i)); g is highest degree first
      def root = load64_i(int(et), ((fcr + i) % 255) * 8)
      mut j = i + 1
      while j >= 1 {
         i64buf_store(g, j, load64_i(int(g), j * 8) ^ _mul(int(et), int(lt), load64_i(int(g), (j - 1) * 8), root))
         j -= 1
      }
      i += 1
   }
   [nsym, fcr, et, lt, g]
}

fn _code_ok(any code) bool {
   if !is_list(code) || code.len != 5 { return false }
   def nsym = int(code[0])
   def fcr = int(code[1])
   nsym >= 1 && nsym <= 254 && fcr >= 0 && fcr <= 254
}

;; A received codeword holds at most 255 symbols and at least one data
;; symbol beyond the nsym parity bytes.
fn _codeword_ok(any code, any msg) bool {
   if !_code_ok(code) || !(is_str(msg) || is_bytes(msg) || is_list(msg)) { return false }
   def n = msg.len
   n >= 1 && n <= 255 && n > int(code[0])
}

fn rs_encode(any code, any data) any {
   "Returns data followed by nsym parity bytes, or 0 when the code is invalid " +
   "or the codeword would exceed 255 bytes."
   if !_code_ok(code) || !(is_str(data) || is_bytes(data) || is_list(data)) { return 0 }
   if data.len < 1 || data.len + int(code[0]) > 255 { return 0 }
   def nsym = int(code[0])
   def et = int(code[2])
   def lt = int(code[3])
   def g = int(code[4])
   def k = data.len
   def out = bytes(k + nsym)
   mut i = 0
   while i < k { store8(out, load8(data, i), i) i += 1 }
   while i < k + nsym { store8(out, 0, i) i += 1 }
   i = 0
   while i < k {
      def c = load8(out, i)
      if c != 0 {
         mut j = 1
         while j <= nsym {
            store8(out, load8(out, i + j) ^ _mul(et, lt, load64_i(g, j * 8), c), i + j)
            j += 1
         }
      }
      i += 1
   }
   i = 0
   while i < k { store8(out, load8(data, i), i) i += 1 }
   out
}

fn rs_syndromes(any code, any msg) any {
   "Returns the nsym syndromes of a received codeword as an i64 tbuf, or 0 " +
   "for an invalid code or a codeword outside nsym < len <= 255."
   if !_codeword_ok(code, msg) { return 0 }
   def nsym = int(code[0])
   def fcr = int(code[1])
   def et = int(code[2])
   def lt = int(code[3])
   def s = i64buf_new(nsym)
   if !s { return 0 }
   def n = msg.len
   mut i = 0
   while i < nsym {
      def root = load64_i(et, ((fcr + i) % 255) * 8)
      mut acc = 0
      mut p = 0
      while p < n {
         acc = _mul(et, lt, acc, root) ^ load8(msg, p)
         p += 1
      }
      i64buf_store(s, i, acc)
      i += 1
   }
   s
}

fn rs_check(any code, any msg) bool {
   "True when every syndrome of the codeword is zero; false for an invalid " +
   "code or codeword length."
   if !_codeword_ok(code, msg) { return false }
   def nsym = int(code[0])
   def syn = rs_syndromes(code, msg)
   if !syn { return false }
   def s = int(syn)
   mut i = 0
   while i < nsym {
      if load64_i(s, i * 8) != 0 { return false }
      i += 1
   }
   true
}

fn rs_decode(any code, any msg) any {
   "Corrects up to nsym / 2 byte errors; returns the repaired codeword(bytes) or 0."
   if !_codeword_ok(code, msg) { return 0 }
   def nsym = int(code[0])
   def fcr = int(code[1])
   def et = int(code[2])
   def lt = int(code[3])
   def n = msg.len
   def out = bytes(n)
   mut i = 0
   while i < n { store8(out, load8(msg, i), i) i += 1 }
   def syn = rs_syndromes(code, out)
   if !syn { return 0 }
   def s = int(syn)
   mut clean = true
   i = 0
   while i < nsym { if load64_i(s, i * 8) != 0 { clean = false } i += 1 }
   if clean { return out }
   ;; Berlekamp-Massey, polynomials lowest degree first.
   def c = i64buf_new(nsym + 2)
   def b = i64buf_new(nsym + 2)
   def t = i64buf_new(nsym + 2)
   if !c || !b || !t { return 0 }
   i = 0
   while i < nsym + 2 { i64buf_store(c, i, 0) i64buf_store(b, i, 0) i += 1 }
   i64buf_store(c, 0, 1)
   i64buf_store(b, 0, 1)
   mut l = 0
   mut m = 1
   mut bb = 1
   mut step = 0
   while step < nsym {
      mut d = load64_i(s, step * 8)
      i = 1
      while i <= l { d = d ^ _mul(et, lt, load64_i(c, i * 8), load64_i(s, (step - i) * 8)) i += 1 }
      if d == 0 { m += 1 }
      else {
         def scale = _div(et, lt, d, bb)
         if 2 * l <= step {
            tbuf_copy(int(t), 0, int(c), 0, nsym + 2, 8)
            i = 0
            while i + m < nsym + 2 {
               i64buf_store(c, i + m, load64_i(c, (i + m) * 8) ^ _mul(et, lt, scale, load64_i(b, i * 8)))
               i += 1
            }
            l = step + 1 - l
            tbuf_copy(int(b), 0, int(t), 0, nsym + 2, 8)
            bb = d
            m = 1
         } else {
            i = 0
            while i + m < nsym + 2 {
               i64buf_store(c, i + m, load64_i(c, (i + m) * 8) ^ _mul(et, lt, scale, load64_i(b, i * 8)))
               i += 1
            }
            m += 1
         }
      }
      step += 1
   }
   if l * 2 > nsym { return 0 }
   ;; Omega = S(x) * Lambda(x) mod x^nsym
   def omega = i64buf_new(nsym)
   if !omega { return 0 }
   i = 0
   while i < nsym {
      mut acc = 0
      mut j = 0
      while j <= i && j <= l {
         acc = acc ^ _mul(et, lt, load64_i(c, j * 8), load64_i(s, (i - j) * 8))
         j += 1
      }
      i64buf_store(omega, i, acc)
      i += 1
   }
   ;; Chien search over the n positions; position p has degree n - 1 - p.
   mut found = 0
   mut p = 0
   while p < n {
      def deg = n - 1 - p
      def xinv = load64_i(et, ((255 - deg) % 255) * 8)
      mut lam = 0
      mut j = l
      while j >= 0 { lam = _mul(et, lt, lam, xinv) ^ load64_i(c, j * 8) j -= 1 }
      if lam == 0 {
         mut num = 0
         j = nsym - 1
         while j >= 0 { num = _mul(et, lt, num, xinv) ^ load64_i(omega, j * 8) j -= 1 }
         ;; formal derivative: odd-degree terms of Lambda
         mut den = 0
         j = 1
         while j <= l {
            if (j & 1) == 1 {
               mut pw = 1
               mut e = 0
               while e < j - 1 { pw = _mul(et, lt, pw, xinv) e += 1 }
               den = den ^ _mul(et, lt, load64_i(c, j * 8), pw)
            }
            j += 1
         }
         if den == 0 { return 0 }
         def xk = load64_i(et, deg % 255 * 8)
         mut xpow = 1
         mut e = 0
         ;; X^(1 - fcr)
         def expo = ((1 - fcr) % 255 + 255) % 255
         xpow = load64_i(et, ((deg * expo) % 255) * 8)
         def mag = _mul(et, lt, xpow, _div(et, lt, num, den))
         store8(out, load8(out, p) ^ mag, p)
         found += 1
      }
      p += 1
   }
   if found != l { return 0 }
   if !rs_check(code, out) { return 0 }
   out
}

#main {
   assert(!rs_new(0), "nsym 0 rejected")
   assert(!rs_new(-1), "negative nsym rejected")
   assert(!rs_new(100000000), "huge nsym rejected without allocating")
   assert(!rs_new(255), "nsym 255 rejected")
   assert(rs_new(254), "nsym 254 accepted")
   assert(rs_new(1), "nsym 1 accepted")
   assert(!rs_new(10, -1), "negative fcr rejected")
   assert(!rs_new(10, 255), "fcr 255 rejected")
   assert(rs_new(10, 254), "fcr 254 accepted")
   assert(!rs_new(10, 0, 0x11b), "0x11b is irreducible but not primitive for alpha = x")
   assert(!rs_new(10, 0, 0x100), "reducible polynomial rejected")
   assert(!rs_new(10, 0, 0x3ff), "polynomial above degree 8 rejected")
   assert(rs_new(10, 0, 0x12d), "0x12d is primitive")

   ;; QR code example (Wikiversity, Reed-Solomon codes for coders).
   def code = rs_new(10)
   def data = bytes(16)
   def data_vals = [0x40, 0xd2, 0x75, 0x47, 0x76, 0x17, 0x32, 0x06, 0x27, 0x26, 0x96, 0xc6, 0xc6, 0x96, 0x70, 0xec]
   mut i = 0
   while i < 16 {
      store8(data, int(data_vals[i]), i)
      i += 1
   }
   def cw = rs_encode(code, data)
   def parity = [0xbc, 0x2a, 0x90, 0x13, 0x6b, 0xaf, 0xef, 0xfd, 0x4b, 0xe0]
   assert(cw.len == 26, "codeword length")
   i = 0
   while i < 10 {
      assert(load8(cw, 16 + i) == int(parity[i]), "parity byte " + to_str(i))
      i += 1
   }
   assert(rs_check(code, cw), "known codeword checks")
   store8(cw, load8(cw, 3) ^ 0x5a, 3)
   store8(cw, load8(cw, 20) ^ 0x01, 20)
   def fixed = rs_decode(code, cw)
   assert(fixed && rs_check(code, fixed) && load8(fixed, 3) == 0x47, "two errors corrected")

   def long = bytes(256)
   assert(!rs_syndromes(code, long), "syndromes reject 256 bytes")
   assert(!rs_check(code, long), "check rejects 256 bytes")
   assert(!rs_decode(code, long), "decode rejects 256 bytes")
   def short = bytes(10)
   assert(!rs_syndromes(code, short), "syndromes reject len <= nsym")
   assert(!rs_check(code, short), "check rejects len <= nsym")
   assert(!rs_decode(code, short), "decode rejects len <= nsym")
   assert(!rs_encode(code, bytes(246)), "encode rejects codewords over 255 bytes")
   assert(rs_encode(code, bytes(245)), "encode accepts exactly 255 bytes")
   assert(!rs_check(0, cw), "check rejects an invalid code")
   assert(!rs_decode([300, 0, 0, 0, 0], cw), "decode rejects a forged nsym")
   print("✓ core.math.coding.rs self-test passed")
}
