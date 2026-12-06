;; Pure Nytrix Verified Constant-Time AES-128/256-GCM (NIST SP 800-38D).
;; - Zero lookup tables: algebraic GF(2^8) inversion x^254 + FIPS-197 affine map.
;; - Constant-time GF(2^128) GHASH using 32-bit limb masks (zero secret branches).
;; - Compiler-enforced @constant_time on S-box, GF multiply, GHASH step, tag compare, zeroize.
module core.math.verified.aes_gcm(
   v_ct_eq_bytes, v_zeroize, v_gf256_mul_ct, v_aes_sbox_ct,
   v_gf128_mul_ct, v_aes_encrypt_block, v_aes_gcm_encrypt,
   v_aes_gcm_decrypt, v_aes_gcm_selftest
)

use core
use core.math.bin (bytes_to_hex, hex_to_bytes, str_to_bytes, zero_list)

@verified
@constant_time
fn v_ct_select_i(int a, int b, int cond) int {
   def m = 0 - (cond & 1)
   (a & m) | (b & (m ^ (-1)))
}

@verified
@constant_time
fn v_ct_eq_bytes(list<int> a, list<int> b, int n=0) int {
   _ = n
   if a.len != b.len { return 0 }
   mut diff = 0
   mut i = 0
   while i < a.len {
      diff = diff | ((a[i] & 255) ^ (b[i] & 255))
      i += 1
   }
   def orv = diff | (0 - diff)
   1 - ((orv >> 63) & 1)
}

@verified
@constant_time
fn v_zeroize(list<int> buf, int n=0) list<int> {
   _ = n
   mut i = 0
   while i < buf.len {
      buf[i] = 0
      i += 1
   }
   buf
}

@verified
@constant_time
fn v_gf256_mul_ct(int a, int b) int {
   mut aa = a & 255
   mut bb = b & 255
   mut p = 0
   mut i = 0
   while i < 8 {
      def bit = bb & 1
      def mask = 0 - bit
      p = p ^ (aa & mask)
      def hi = (aa >> 7) & 1
      def hmask = 0 - hi
      aa = ((aa << 1) ^ (0x1b & hmask)) & 255
      bb = bb >> 1
      i += 1
   }
   p & 255
}

@verified
@constant_time
fn _gf256_sq_ct(int a) int {
   v_gf256_mul_ct(a, a)
}

@verified
@constant_time
fn v_aes_sbox_ct(int x) int {
   def x2 = _gf256_sq_ct(x & 255)
   def x3 = v_gf256_mul_ct(x2, x)
   def x6 = _gf256_sq_ct(x3)
   def x12 = _gf256_sq_ct(x6)
   def x15 = v_gf256_mul_ct(x12, x3)
   def x30 = _gf256_sq_ct(x15)
   def x60 = _gf256_sq_ct(x30)
   def x120 = _gf256_sq_ct(x60)
   def x240 = _gf256_sq_ct(x120)
   def x254 = v_gf256_mul_ct(v_gf256_mul_ct(x240, x12), x2)
   def s0 = x254 & 255
   def s1 = ((s0 << 1) | (s0 >> 7)) & 255
   def s2 = ((s0 << 2) | (s0 >> 6)) & 255
   def s3 = ((s0 << 3) | (s0 >> 5)) & 255
   def s4 = ((s0 << 4) | (s0 >> 4)) & 255
   (s0 ^ s1 ^ s2 ^ s3 ^ s4 ^ 0x63) & 255
}

fn _aes_key_schedule(list<int> key) list<int> {
   def nk = key.len / 4
   def nr = nk + 6
   def total_words = 4 * (nr + 1)
   def rcon = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36]
   mut rk = zero_list(total_words * 4)
   mut i = 0
   while i < key.len {
      rk[i] = int(key[i]) & 255
      i += 1
   }
   mut w = nk
   while w < total_words {
      mut t0 = int(rk[(w - 1) * 4])
      mut t1 = int(rk[(w - 1) * 4 + 1])
      mut t2 = int(rk[(w - 1) * 4 + 2])
      mut t3 = int(rk[(w - 1) * 4 + 3])
      if (w % nk) == 0 {
         def rot0 = v_aes_sbox_ct(t1)
         def rot1 = v_aes_sbox_ct(t2)
         def rot2 = v_aes_sbox_ct(t3)
         def rot3 = v_aes_sbox_ct(t0)
         t0 = rot0 ^ int(rcon[(w / nk) - 1])
         t1 = rot1
         t2 = rot2
         t3 = rot3
      } elif nk > 6 && (w % nk) == 4 {
         t0 = v_aes_sbox_ct(t0)
         t1 = v_aes_sbox_ct(t1)
         t2 = v_aes_sbox_ct(t2)
         t3 = v_aes_sbox_ct(t3)
      }
      def base = (w - nk) * 4
      def dst = w * 4
      rk[dst] = int(rk[base]) ^ t0
      rk[dst + 1] = int(rk[base + 1]) ^ t1
      rk[dst + 2] = int(rk[base + 2]) ^ t2
      rk[dst + 3] = int(rk[base + 3]) ^ t3
      w += 1
   }
   rk
}

@verified
@constant_time
fn _xtime_ct(int b) int {
   def hi = (b >> 7) & 1
   ((b << 1) ^ (0x1b & (0 - hi))) & 255
}

fn _aes_encrypt_block_rk(list<int> rk, int nr, list<int> block) list<int> {
   mut st = zero_list(16)
   mut i = 0
   while i < 16 {
      st[i] = (int(block[i]) & 255) ^ int(rk[i])
      i += 1
   }
   mut round = 1
   while round <= nr {
      mut sb = zero_list(16)
      i = 0
      while i < 16 {
         sb[i] = v_aes_sbox_ct(int(st[i]))
         i += 1
      }
      ;; ShiftRows
      mut sr = [
         sb[0], sb[5], sb[10], sb[15],
         sb[4], sb[9], sb[14], sb[3],
         sb[8], sb[13], sb[2], sb[7],
         sb[12], sb[1], sb[6], sb[11]
      ]
      if round < nr {
         mut col = 0
         while col < 4 {
            def off = col * 4
            def a0 = int(sr[off])
            def a1 = int(sr[off + 1])
            def a2 = int(sr[off + 2])
            def a3 = int(sr[off + 3])
            def tmp = a0 ^ a1 ^ a2 ^ a3
            sr[off] = a0 ^ tmp ^ _xtime_ct(a0 ^ a1)
            sr[off + 1] = a1 ^ tmp ^ _xtime_ct(a1 ^ a2)
            sr[off + 2] = a2 ^ tmp ^ _xtime_ct(a2 ^ a3)
            sr[off + 3] = a3 ^ tmp ^ _xtime_ct(a3 ^ a0)
            col += 1
         }
      }
      def rk_off = round * 16
      i = 0
      while i < 16 {
         st[i] = int(sr[i]) ^ int(rk[rk_off + i])
         i += 1
      }
      round += 1
   }
   st
}

fn v_aes_encrypt_block(list<int> key, list<int> block) list<int> {
   if (key.len != 16 && key.len != 24 && key.len != 32) || block.len != 16 { return [] }
   def rk = _aes_key_schedule(key)
   def nr = (key.len / 4) + 6
   _aes_encrypt_block_rk(rk, nr, block)
}

fn _be32_at(list<int> data, int off) int {
   mut v = 0
   mut j = 0
   while j < 4 {
      def idx = off + j
      def byte = idx < data.len ? (int(data[idx]) & 255) : 0
      v = ((v << 8) | byte) & 0xffffffff
      j += 1
   }
   v
}

@verified
@constant_time
fn _gf128_mul_limbs_ct(int x0_in, int x1_in, int x2_in, int x3_in, int y0_in, int y1_in, int y2_in, int y3_in) list<int> {
   mut x0 = x0_in & 0xffffffff
   mut x1 = x1_in & 0xffffffff
   mut x2 = x2_in & 0xffffffff
   mut x3 = x3_in & 0xffffffff
   mut v0 = y0_in & 0xffffffff
   mut v1 = y1_in & 0xffffffff
   mut v2 = y2_in & 0xffffffff
   mut v3 = y3_in & 0xffffffff
   mut z0 = 0
   mut z1 = 0
   mut z2 = 0
   mut z3 = 0
   mut w = 0
   while w < 4 {
      def m0 = w == 0 ? (-1) : 0
      def m1 = w == 1 ? (-1) : 0
      def m2 = w == 2 ? (-1) : 0
      def m3 = w == 3 ? (-1) : 0
      def xw = (x0 & m0) | (x1 & m1) | (x2 & m2) | (x3 & m3)
      mut b = 31
      while b >= 0 {
         def bit = (xw >> b) & 1
         def bmask = (0 - bit) & 0xffffffff
         z0 = z0 ^ (v0 & bmask)
         z1 = z1 ^ (v1 & bmask)
         z2 = z2 ^ (v2 & bmask)
         z3 = z3 ^ (v3 & bmask)
         def lsb = v3 & 1
         def rmask = (0 - lsb) & 0xffffffff
         v3 = ((v3 >> 1) | ((v2 & 1) << 31)) & 0xffffffff
         v2 = ((v2 >> 1) | ((v1 & 1) << 31)) & 0xffffffff
         v1 = ((v1 >> 1) | ((v0 & 1) << 31)) & 0xffffffff
         v0 = ((v0 >> 1) ^ (0xe1000000 & rmask)) & 0xffffffff
         b -= 1
      }
      w += 1
   }
   [z0, z1, z2, z3]
}

fn v_gf128_mul_ct(list<int> x, list<int> y) list<int> {
   if x.len != 16 || y.len != 16 { return [] }
   def z = _gf128_mul_limbs_ct(
      _be32_at(x, 0), _be32_at(x, 4), _be32_at(x, 8), _be32_at(x, 12),
      _be32_at(y, 0), _be32_at(y, 4), _be32_at(y, 8), _be32_at(y, 12)
   )
   mut out = zero_list(16)
   mut w = 0
   while w < 4 {
      def val = int(z[w]) & 0xffffffff
      out[w * 4] = (val >> 24) & 255
      out[w * 4 + 1] = (val >> 16) & 255
      out[w * 4 + 2] = (val >> 8) & 255
      out[w * 4 + 3] = val & 255
      w += 1
   }
   out
}

fn _gcm_xor_block_16(list<int> y, list<int> data, int off) list<int> {
   mut out = zero_list(16)
   mut j = 0
   while j < 16 {
      def idx = off + j
      def b = idx < data.len ? (int(data[idx]) & 255) : 0
      out[j] = (int(y[j]) & 255) ^ b
      j += 1
   }
   out
}

fn _gcm_ghash(list<int> h, list<int> aad, list<int> ct) list<int> {
   mut y = zero_list(16)
   mut off = 0
   while off < aad.len {
      y = v_gf128_mul_ct(_gcm_xor_block_16(y, aad, off), h)
      off += 16
   }
   off = 0
   while off < ct.len {
      y = v_gf128_mul_ct(_gcm_xor_block_16(y, ct, off), h)
      off += 16
   }
   mut abits = aad.len * 8
   mut cbits = ct.len * 8
   mut len_blk = zero_list(16)
   mut k = 7
   while k >= 0 {
      len_blk[k] = abits & 255
      abits = abits >> 8
      len_blk[8 + k] = cbits & 255
      cbits = cbits >> 8
      k -= 1
   }
   v_gf128_mul_ct(_gcm_xor_block_16(y, len_blk, 0), h)
}

fn _inc32(list<int> cb) list<int> {
   mut out = zero_list(16)
   mut i = 0
   while i < 12 {
      out[i] = int(cb[i]) & 255
      i += 1
   }
   def c = (((int(cb[12]) << 24) | (int(cb[13]) << 16) | (int(cb[14]) << 8) | int(cb[15])) + 1) & 0xffffffff
   out[12] = (c >> 24) & 255
   out[13] = (c >> 16) & 255
   out[14] = (c >> 8) & 255
   out[15] = c & 255
   out
}

fn _j0_compute(list<int> h, list<int> iv) list<int> {
   if iv.len == 12 {
      mut j0 = zero_list(16)
      mut i = 0
      while i < 12 { j0[i] = int(iv[i]) & 255  i += 1 }
      j0[12] = 0  j0[13] = 0  j0[14] = 0  j0[15] = 1
      return j0
   }
   _gcm_ghash(h, [], iv)
}

fn _gctr(list<int> rk, int nr, list<int> icb, list<int> data) list<int> {
   mut out = zero_list(data.len)
   mut cb = icb
   mut pos = 0
   while pos < data.len {
      def ks = _aes_encrypt_block_rk(rk, nr, cb)
      mut j = 0
      while j < 16 && (pos + j) < data.len {
         out[pos + j] = (int(data[pos + j]) & 255) ^ int(ks[j])
         j += 1
      }
      cb = _inc32(cb)
      pos += 16
   }
   out
}

fn _to_u8_list(any x) list<int> {
   if is_str(x) { return str_to_bytes(x) }
   mut out = zero_list(x.len)
   mut i = 0
   while i < x.len {
      out[i] = int(x[i]) & 255
      i += 1
   }
   out
}

fn v_aes_gcm_encrypt(any key, any iv, any aad, any pt) dict {
   def kb = _to_u8_list(key)
   def ivb = _to_u8_list(iv)
   def aadb = _to_u8_list(aad)
   def ptb = _to_u8_list(pt)
   if (kb.len != 16 && kb.len != 32) || ivb.len == 0 {
      return {"ok": false, "ct": [], "tag": []}
   }
   def nr = (kb.len / 4) + 6
   def rk = _aes_key_schedule(kb)
   def h = _aes_encrypt_block_rk(rk, nr, [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
   def j0 = _j0_compute(h, ivb)
   def ct = _gctr(rk, nr, _inc32(j0), ptb)
   def s = _gcm_ghash(h, aadb, ct)
   def s_enc = _gctr(rk, nr, j0, s)
   _ = v_zeroize(rk, rk.len)
   _ = v_zeroize(h, h.len)
   {"ok": true, "ct": ct, "tag": s_enc}
}

fn v_aes_gcm_decrypt(any key, any iv, any aad, any ct, any tag) dict {
   def kb = _to_u8_list(key)
   def ivb = _to_u8_list(iv)
   def aadb = _to_u8_list(aad)
   def ctb = _to_u8_list(ct)
   def tagb = _to_u8_list(tag)
   if (kb.len != 16 && kb.len != 32) || ivb.len == 0 || tagb.len != 16 {
      return {"ok": false, "pt": []}
   }
   def nr = (kb.len / 4) + 6
   def rk = _aes_key_schedule(kb)
   def h = _aes_encrypt_block_rk(rk, nr, [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
   def j0 = _j0_compute(h, ivb)
   def s = _gcm_ghash(h, aadb, ctb)
   def expected = _gctr(rk, nr, j0, s)
   def eq_ok = v_ct_eq_bytes(expected, tagb, 16)
   if eq_ok != 1 {
      _ = v_zeroize(rk, rk.len)
      _ = v_zeroize(h, h.len)
      return {"ok": false, "pt": []}
   }
   def pt = _gctr(rk, nr, _inc32(j0), ctb)
   _ = v_zeroize(rk, rk.len)
   _ = v_zeroize(h, h.len)
   {"ok": true, "pt": pt}
}

fn v_aes_gcm_selftest() dict {
   mut total = 0
   mut passed = 0
   ;; NIST SP 800-38D AES-128-GCM Test Case 1 (empty pt & aad)
   def tc1 = v_aes_gcm_encrypt(hex_to_bytes("00000000000000000000000000000000"), hex_to_bytes("000000000000000000000000"), [], [])
   total += 1
   if tc1.get("ok", false) && bytes_to_hex(tc1.get("tag", [])) == "58e2fccefa7e3061367f1d57a4e7455a" { passed += 1 }
   ;; NIST SP 800-38D AES-128-GCM Test Case 2 (16B zero pt)
   def tc2 = v_aes_gcm_encrypt(hex_to_bytes("00000000000000000000000000000000"), hex_to_bytes("000000000000000000000000"), [], hex_to_bytes("00000000000000000000000000000000"))
   total += 1
   if tc2.get("ok", false) && bytes_to_hex(tc2.get("ct", [])) == "0388dace60b6a392f328c2b971b2fe78" && bytes_to_hex(tc2.get("tag", [])) == "ab6e47d42cec13bdf53a67b21257bddf" { passed += 1 }
   ;; NIST SP 800-38D AES-128-GCM Test Case 3 (64B pt, no aad)
   def k3 = hex_to_bytes("feffe9928665731c6d6a8f9467308308")
   def iv3 = hex_to_bytes("cafebabefacedbaddecaf888")
   def p3 = hex_to_bytes("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255")
   def tc3 = v_aes_gcm_encrypt(k3, iv3, [], p3)
   total += 1
   if tc3.get("ok", false) && bytes_to_hex(tc3.get("ct", [])) == "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091473f5985" && bytes_to_hex(tc3.get("tag", [])) == "4d5c2af327cd64a62cf35abd2ba6fab4" { passed += 1 }
   ;; NIST SP 800-38D AES-128-GCM Test Case 4 (60B pt + 20B AAD)
   def p4 = hex_to_bytes("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39")
   def aad4 = hex_to_bytes("feedfacedeadbeeffeedfacedeadbeefabaddad2")
   def tc4 = v_aes_gcm_encrypt(k3, iv3, aad4, p4)
   total += 1
   if tc4.get("ok", false) && bytes_to_hex(tc4.get("ct", [])) == "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091" && bytes_to_hex(tc4.get("tag", [])) == "5bc94fbc3221a5db94fae95ae7121a47" { passed += 1 }
   def tc4_dec = v_aes_gcm_decrypt(k3, iv3, aad4, tc4.get("ct", []), tc4.get("tag", []))
   total += 1
   if tc4_dec.get("ok", false) && bytes_to_hex(tc4_dec.get("pt", [])) == bytes_to_hex(p4) { passed += 1 }
   ;; NIST SP 800-38D AES-256-GCM Test Case 14 (zero key, zero 16B pt)
   def k256 = hex_to_bytes("0000000000000000000000000000000000000000000000000000000000000000")
   def tc14 = v_aes_gcm_encrypt(k256, hex_to_bytes("000000000000000000000000"), [], hex_to_bytes("00000000000000000000000000000000"))
   total += 1
   if tc14.get("ok", false) && bytes_to_hex(tc14.get("ct", [])) == "cea7403d4d606b6e074ec5d3baf39d18" && bytes_to_hex(tc14.get("tag", [])) == "d0d1c8a799996bf0265b98b5d48ab919" { passed += 1 }
   ;; Wycheproof edge cases: forged tag bit, tampered AAD, zero IV, invalid key length
   mut bad_tag = tc4.get("tag", [])
   bad_tag[0] = int(bad_tag[0]) ^ 1
   total += 1
   if !v_aes_gcm_decrypt(k3, iv3, aad4, tc4.get("ct", []), bad_tag).get("ok", false) { passed += 1 }
   total += 1
   if !v_aes_gcm_decrypt(k3, iv3, [1, 2, 3], tc4.get("ct", []), tc4.get("tag", [])).get("ok", false) { passed += 1 }
   total += 1
   if !v_aes_gcm_encrypt(k3, [], [], p4).get("ok", false) { passed += 1 }
   total += 1
   if !v_aes_gcm_encrypt([1, 2, 3], iv3, [], p4).get("ok", false) { passed += 1 }
   {"primitive": "aes_gcm", "total": total, "passed": passed, "ok": total == passed}
}

#main {
   def r = v_aes_gcm_selftest()
   assert(r.get("ok", false), "aes_gcm verified vectors")
   print("✓ core.math.verified.aes_gcm passed " + to_str(r.get("passed", 0)) + "/" + to_str(r.get("total", 0)))
}
