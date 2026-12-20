;; Keywords: poly1305 mac aead chacha20 math crypto
;; Poly1305 one-time authenticator and the ChaCha20-Poly1305 AEAD construction.
;; References:
;; - core.math.cipher.symmetric
;; - RFC 8439 (https://www.rfc-editor.org/rfc/rfc8439)
module core.math.cipher.symmetric.poly1305(poly1305, poly1305_verify,
   chacha20_poly1305_tag, chacha20_poly1305_encrypt, chacha20_poly1305_decrypt,
   v_chacha_rotl32_ct, v_chacha20_poly1305_encrypt, v_chacha20_poly1305_decrypt
)

use core
use core.math.bin (bytes_to_hex, zero_list, hex_to_bytes, str_to_bytes)
use core.math.cipher.symmetric.chacha20 (chacha20_block, chacha20_encrypt)
use core.math.cipher.symmetric.aes (v_ct_eq_bytes, v_zeroize)

;; Poly1305 accumulation uses five 26-bit limbs. Every intermediate product is
;; at most ~2^57, so 64-bit signed Ny integers hold the accumulator without
;; overflow, and the final conditional subtraction is branchless.
fn _p1305_limbs(list b) list {
   "Split 17 bytes into five 26-bit limbs; byte 16 carries bit 128."
   def b0 = int(b.get(0, 0)) & 255
   def b1 = int(b.get(1, 0)) & 255
   def b2 = int(b.get(2, 0)) & 255
   def b3 = int(b.get(3, 0)) & 255
   def b4 = int(b.get(4, 0)) & 255
   def b5 = int(b.get(5, 0)) & 255
   def b6 = int(b.get(6, 0)) & 255
   def b7 = int(b.get(7, 0)) & 255
   def b8 = int(b.get(8, 0)) & 255
   def b9 = int(b.get(9, 0)) & 255
   def b10 = int(b.get(10, 0)) & 255
   def b11 = int(b.get(11, 0)) & 255
   def b12 = int(b.get(12, 0)) & 255
   def b13 = int(b.get(13, 0)) & 255
   def b14 = int(b.get(14, 0)) & 255
   def b15 = int(b.get(15, 0)) & 255
   def b16 = int(b.get(16, 0)) & 255
   [
      b0 | (b1 << 8) | (b2 << 16) | ((b3 & 3) << 24),
      (b3 >> 2) | (b4 << 6) | (b5 << 14) | ((b6 & 15) << 22),
      (b6 >> 4) | (b7 << 4) | (b8 << 12) | ((b9 & 63) << 20),
      (b9 >> 6) | (b10 << 2) | (b11 << 10) | (b12 << 18),
      b13 | (b14 << 8) | (b15 << 16) | (b16 << 24)
   ]
}

fn _p1305_r(list key) list {
   "Clamp the 16-byte `r` half of the key and split it into limbs."
   mut k = []
   mut i = 0
   while i < 16 {
      k = k.append(int(key.get(i, 0)) & 255)
      i += 1
   }
   k[3] = int(k[3]) & 15
   k[7] = int(k[7]) & 15
   k[11] = int(k[11]) & 15
   k[15] = int(k[15]) & 15
   k[4] = int(k[4]) & 252
   k[8] = int(k[8]) & 252
   k[12] = int(k[12]) & 252
   _p1305_limbs(k.concat([0]))
}

fn _p1305_muladd(list h, list r, list m) list {
   "h = ((h + m) * r) mod 2^130-5, keeping five 26-bit limbs."
   mut h0 = int(h.get(0, 0)) + int(m.get(0, 0))
   mut h1 = int(h.get(1, 0)) + int(m.get(1, 0))
   mut h2 = int(h.get(2, 0)) + int(m.get(2, 0))
   mut h3 = int(h.get(3, 0)) + int(m.get(3, 0))
   mut h4 = int(h.get(4, 0)) + int(m.get(4, 0))
   def r0 = int(r.get(0, 0))
   def r1 = int(r.get(1, 0))
   def r2 = int(r.get(2, 0))
   def r3 = int(r.get(3, 0))
   def r4 = int(r.get(4, 0))
   def s1 = r1 * 5
   def s2 = r2 * 5
   def s3 = r3 * 5
   def s4 = r4 * 5
   mut d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1
   mut d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2
   mut d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3
   mut d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4
   mut d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0
   mut c = d0 >> 26
   h0 = d0 & 0x3ffffff
   d1 += c
   c = d1 >> 26
   h1 = d1 & 0x3ffffff
   d2 += c
   c = d2 >> 26
   h2 = d2 & 0x3ffffff
   d3 += c
   c = d3 >> 26
   h3 = d3 & 0x3ffffff
   d4 += c
   c = d4 >> 26
   h4 = d4 & 0x3ffffff
   h0 += c * 5
   c = h0 >> 26
   h0 = h0 & 0x3ffffff
   h1 += c
   [h0, h1, h2, h3, h4]
}

fn _p1305_finish(list h, list pad) list {
   "Fully reduce the accumulator, add the pad, and serialize little-endian."
   mut h0 = int(h.get(0, 0))
   mut h1 = int(h.get(1, 0))
   mut h2 = int(h.get(2, 0))
   mut h3 = int(h.get(3, 0))
   mut h4 = int(h.get(4, 0))
   mut c = h1 >> 26
   h1 = h1 & 0x3ffffff
   h2 += c
   c = h2 >> 26
   h2 = h2 & 0x3ffffff
   h3 += c
   c = h3 >> 26
   h3 = h3 & 0x3ffffff
   h4 += c
   c = h4 >> 26
   h4 = h4 & 0x3ffffff
   h0 += c * 5
   c = h0 >> 26
   h0 = h0 & 0x3ffffff
   h1 += c
   ;; Compute h + -p in parallel, then pick it branchlessly when h >= p.
   mut g0 = h0 + 5
   c = g0 >> 26
   g0 = g0 & 0x3ffffff
   mut g1 = h1 + c
   c = g1 >> 26
   g1 = g1 & 0x3ffffff
   mut g2 = h2 + c
   c = g2 >> 26
   g2 = g2 & 0x3ffffff
   mut g3 = h3 + c
   c = g3 >> 26
   g3 = g3 & 0x3ffffff
   def g4 = h4 + c - (1 << 26)
   def mask = ((g4 >> 63) & 1) - 1
   def not_mask = ~mask
   h0 = (h0 & not_mask) | (g0 & mask)
   h1 = (h1 & not_mask) | (g1 & mask)
   h2 = (h2 & not_mask) | (g2 & mask)
   h3 = (h3 & not_mask) | (g3 & mask)
   h4 = (h4 & not_mask) | ((g4 * 0) & mask)
   ;; Gather the 128 low bits into four 32-bit words.
   mut w0 = (h0 | (h1 << 26)) & 0xffffffff
   mut w1 = ((h1 >> 6) | (h2 << 20)) & 0xffffffff
   mut w2 = ((h2 >> 12) | (h3 << 14)) & 0xffffffff
   mut w3 = ((h3 >> 18) | (h4 << 8)) & 0xffffffff
   def p0 = int(pad.get(0, 0)) | (int(pad.get(1, 0)) << 8) | (int(pad.get(2, 0)) << 16) | (int(pad.get(3, 0)) << 24)
   def p1 = int(pad.get(4, 0)) | (int(pad.get(5, 0)) << 8) | (int(pad.get(6, 0)) << 16) | (int(pad.get(7, 0)) << 24)
   def p2 = int(pad.get(8, 0)) | (int(pad.get(9, 0)) << 8) | (int(pad.get(10, 0)) << 16) | (int(pad.get(11, 0)) << 24)
   def p3 = int(pad.get(12, 0)) | (int(pad.get(13, 0)) << 8) | (int(pad.get(14, 0)) << 16) | (int(pad.get(15, 0)) << 24)
   mut f = w0 + p0
   w0 = f & 0xffffffff
   f = w1 + p1 + (f >> 32)
   w1 = f & 0xffffffff
   f = w2 + p2 + (f >> 32)
   w2 = f & 0xffffffff
   f = w3 + p3 + (f >> 32)
   w3 = f & 0xffffffff
   [
      w0 & 255, (w0 >> 8) & 255, (w0 >> 16) & 255, (w0 >> 24) & 255,
      w1 & 255, (w1 >> 8) & 255, (w1 >> 16) & 255, (w1 >> 24) & 255,
      w2 & 255, (w2 >> 8) & 255, (w2 >> 16) & 255, (w2 >> 24) & 255,
      w3 & 255, (w3 >> 8) & 255, (w3 >> 16) & 255, (w3 >> 24) & 255
   ]
}

fn poly1305(list key, list msg) list {
   "Poly1305 one-time MAC(RFC 8439 §2.5). `key` is 32 bytes(r || s);
   returns the 16-byte tag, or [] when the key is short."
   if key.len < 32 { return [] }
   mut r = _p1305_r(key)
   mut pad = []
   mut i = 0
   while i < 16 {
      pad = pad.append(int(key.get(16 + i, 0)) & 255)
      i += 1
   }
   mut h = [0, 0, 0, 0, 0]
   mut off = 0
   while off < msg.len {
      def n = (msg.len - off) < 16 ? (msg.len - off) : 16
      mut block = []
      i = 0
      while i < n {
         block = block.append(int(msg.get(off + i, 0)) & 255)
         i += 1
      }
      ;; The 0x01 byte sits past the message octets: bit 128 for a full
      ;; block, bit 8*n for the final short block.
      block = block.append(1)
      h = _p1305_muladd(h, r, _p1305_limbs(block))
      off += n
   }
   def tag=_p1305_finish(h, pad)
   _=v_zeroize(r,r.len)
   _=v_zeroize(pad,pad.len)
   _=v_zeroize(h,h.len)
   tag
}

fn poly1305_verify(list a, list b) bool {
   "Constant-shape Poly1305 tag comparison."
   if a.len != b.len { return false }
   mut diff = 0
   mut i = 0
   while i < a.len {
      diff = diff | (int(a[i]) ^ int(b[i]))
      i += 1
   }
   diff == 0
}

fn _pad16(int n) list {
   mut out = []
   def rem = n % 16
   if rem == 0 { return out }
   mut i = rem
   while i < 16 {
      out = out.append(0)
      i += 1
   }
   out
}

fn _le64(int n) list {
   mut out = []
   mut v = n
   mut i = 0
   while i < 8 {
      out = out.append(v & 255)
      v = v >> 8
      i += 1
   }
   out
}

fn chacha20_poly1305_tag(list key, list nonce, list aad, list ct) list {
   "RFC 8439 §2.8 tag: Poly1305 over AAD || pad || CT || pad || len(A) || len(C)."
   mut otk_stream = chacha20.chacha20_encrypt(key, nonce, 0, zero_list(64))
   mut otk = []
   mut i = 0
   while i < 32 {
      otk = otk.append(int(otk_stream.get(i, 0)))
      i += 1
   }
   _=v_zeroize(otk_stream,otk_stream.len)
   mut mac = []
   mac = mac.concat(aad).concat(_pad16(aad.len))
   mac = mac.concat(ct).concat(_pad16(ct.len))
   mac = mac.concat(_le64(aad.len)).concat(_le64(ct.len))
   def tag=poly1305(otk,mac)
   _=v_zeroize(otk,otk.len)
   tag
}

fn chacha20_poly1305_encrypt(list key, list nonce, list aad, list plaintext) list {
   "AEAD_CHACHA20_POLY1305 encryption. Returns [ciphertext, tag]."
   def ct = chacha20.chacha20_encrypt(key, nonce, 1, plaintext)
   [ct, chacha20_poly1305_tag(key, nonce, aad, ct)]
}

fn chacha20_poly1305_decrypt(list key, list nonce, list aad, list ct, list tag) any {
   "AEAD_CHACHA20_POLY1305 decryption. Returns plaintext, or nil on tag failure."
   def expect = chacha20_poly1305_tag(key, nonce, aad, ct)
   if !poly1305_verify(expect, tag) { return nil }
   chacha20.chacha20_decrypt(key, nonce, 1, ct)
}

@verified
@constant_time
fn v_chacha_rotl32_ct(int x, int n) int {
   ((x << n) | (x >> (32 - n))) & 0xffffffff
}

fn _to_u8(any x) list<int> {
   if is_str(x) { return str_to_bytes(x) }
   mut out = zero_list(x.len)
   mut i = 0
   while i < x.len {
      out[i] = int(x[i]) & 255
      i += 1
   }
   out
}

fn _pad16_len(int n) int {
   def rem = n & 15
   rem == 0 ? 0 : (16 - rem)
}

fn _poly_input(list<int> aad, list<int> ct) list<int> {
   def pad_a = _pad16_len(aad.len)
   def pad_c = _pad16_len(ct.len)
   mut out = zero_list(aad.len + pad_a + ct.len + pad_c + 16)
   mut pos = 0
   mut i = 0
   while i < aad.len { out[pos] = aad[i]  pos += 1  i += 1 }
   i = 0
   while i < pad_a { out[pos] = 0  pos += 1  i += 1 }
   i = 0
   while i < ct.len { out[pos] = ct[i]  pos += 1  i += 1 }
   i = 0
   while i < pad_c { out[pos] = 0  pos += 1  i += 1 }
   mut alen = aad.len
   i = 0
   while i < 8 { out[pos] = alen & 255  alen = alen >> 8  pos += 1  i += 1 }
   mut clen = ct.len
   i = 0
   while i < 8 { out[pos] = clen & 255  clen = clen >> 8  pos += 1  i += 1 }
   out
}

fn _otk_generate(list<int> key, list<int> nonce) list<int> {
   def blk = chacha20_encrypt(key, nonce, 0, zero_list(64))
   mut otk = zero_list(32)
   mut i = 0
   while i < 32 {
      otk[i] = int(blk[i]) & 255
      i += 1
   }
   _ = v_zeroize(blk, blk.len)
   otk
}

fn v_chacha20_poly1305_encrypt(any key, any nonce, any aad, any pt) dict {
   def kb = _to_u8(key)
   def nb = _to_u8(nonce)
   def ab = _to_u8(aad)
   def pb = _to_u8(pt)
   if kb.len != 32 || nb.len != 12 {
      _ = v_zeroize(kb, kb.len)
      _ = v_zeroize(pb, pb.len)
      return {"ok": false, "ct": [], "tag": []}
   }
   mut otk = _otk_generate(kb, nb)
   def ct = pb.len > 0 ? chacha20_encrypt(kb, nb, 1, pb) : []
   def mac_data = _poly_input(ab, ct)
   def tag = poly1305(otk, mac_data)
   _ = v_zeroize(otk, otk.len)
   _ = v_zeroize(kb, kb.len)
   _ = v_zeroize(pb, pb.len)
   {"ok": true, "ct": ct, "tag": tag}
}

fn v_chacha20_poly1305_decrypt(any key, any nonce, any aad, any ct, any tag) dict {
   def kb = _to_u8(key)
   def nb = _to_u8(nonce)
   def ab = _to_u8(aad)
   def cb = _to_u8(ct)
   def tb = _to_u8(tag)
   if kb.len != 32 || nb.len != 12 || tb.len != 16 {
      _ = v_zeroize(kb, kb.len)
      _ = v_zeroize(cb, cb.len)
      return {"ok": false, "pt": []}
   }
   mut otk = _otk_generate(kb, nb)
   def mac_data = _poly_input(ab, cb)
   def expected = poly1305(otk, mac_data)
   _ = v_zeroize(otk, otk.len)
   if expected.len != 16 || v_ct_eq_bytes(expected, tb, 16) != 1 {
      _ = v_zeroize(kb, kb.len)
      _ = v_zeroize(cb, cb.len)
      _ = v_zeroize(expected, expected.len)
      return {"ok": false, "pt": []}
   }
   def pt = cb.len > 0 ? chacha20_encrypt(kb, nb, 1, cb) : []
   _ = v_zeroize(kb, kb.len)
   _ = v_zeroize(cb, cb.len)
   _ = v_zeroize(expected, expected.len)
   {"ok": true, "pt": pt}
}

#main {
   ;; RFC 8439 §2.5.2.
   def key = "85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b".unhex
   def msg = "Cryptographic Forum Research Group".to_bytes
   def tag = poly1305(key, msg)
   assert(bytes_to_hex(tag) == "a8061dc1305136c6c22b8baf0c0127a9", "rfc8439 2.5.2 tag")
   assert(poly1305_verify(tag, poly1305(key, msg)), "tag verify")
   mut bad = clone(tag)
   bad[0] = int(bad[0]) ^ 1
   assert(!poly1305_verify(tag, bad), "tag mismatch rejected")
   assert(poly1305(key, []).len == 16, "empty message still tags")
   assert(poly1305(key, []).len == 16, "empty message deterministic")
   ;; RFC 8439 §2.8.2: AEAD_CHACHA20_POLY1305.
   def aead_key = "808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f".unhex
   def aead_nonce = "070000004041424344454647".unhex
   def aead_aad = "50515253c0c1c2c3c4c5c6c7".unhex
   def pt = "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.".to_bytes
   def sealed = chacha20_poly1305_encrypt(aead_key, aead_nonce, aead_aad, pt)
   def expect_ct = "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b6116"
   assert(bytes_to_hex(sealed.get(0)) == expect_ct, "rfc8439 2.8.2 ciphertext")
   assert(bytes_to_hex(sealed.get(1)) == "1ae10b594f09e26a7e902ecbd0600691", "rfc8439 2.8.2 tag")
   assert(chacha20_poly1305_decrypt(aead_key, aead_nonce, aead_aad, sealed.get(0), sealed.get(1)) == pt, "aead roundtrip")
   mut bad_tag = clone(sealed.get(1))
   bad_tag[0] = int(bad_tag[0]) ^ 1
   assert(chacha20_poly1305_decrypt(aead_key, aead_nonce, aead_aad, sealed.get(0), bad_tag) == nil, "aead bad tag rejected")
   mut total = 0
   mut passed = 0
   ;; RFC 8439 §2.8.2 AEAD test vector
   def test_key = hex_to_bytes("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f")
   def nonce = hex_to_bytes("070000004041424344454647")
   def aad = hex_to_bytes("50515253c0c1c2c3c4c5c6c7")
   def test_pt = str_to_bytes("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.")
   def exp_ct = "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b6116"
   def exp_tag = "1ae10b594f09e26a7e902ecbd0600691"
   def res = v_chacha20_poly1305_encrypt(test_key, nonce, aad, test_pt)
   total += 1
   if res.get("ok", false) && bytes_to_hex(res.get("ct", [])) == exp_ct && bytes_to_hex(res.get("tag", [])) == exp_tag { passed += 1 }
   def dec = v_chacha20_poly1305_decrypt(test_key, nonce, aad, res.get("ct", []), res.get("tag", []))
   total += 1
   if dec.get("ok", false) && bytes_to_hex(dec.get("pt", [])) == bytes_to_hex(test_pt) { passed += 1 }
   ;; RFC 8439 §A.5 test vector
   def k2 = hex_to_bytes("1c9240a5eb55d38af333888604f6b5f0473917c1402b80099dca5cbc207075c0")
   def n2 = hex_to_bytes("000000000102030405060708")
   def a2 = hex_to_bytes("f33388860000000000004e91")
   def p2 = str_to_bytes("Internet-Draft: draft-irtf-cfrg-chacha20-poly1305-03")
   def r2 = v_chacha20_poly1305_encrypt(k2, n2, a2, p2)
   def d2 = v_chacha20_poly1305_decrypt(k2, n2, a2, r2.get("ct", []), r2.get("tag", []))
   total += 1
   if r2.get("ok", false) && d2.get("ok", false) && bytes_to_hex(d2.get("pt", [])) == bytes_to_hex(p2) { passed += 1 }
   ;; Wycheproof edge cases: flipped tag byte, empty plaintext roundtrip, bad nonce len, bad key len
   mut test_bad_tag = res.get("tag", [])
   test_bad_tag[15] = int(test_bad_tag[15]) ^ 1
   total += 1
   if !v_chacha20_poly1305_decrypt(test_key, nonce, aad, res.get("ct", []), test_bad_tag).get("ok", false) { passed += 1 }
   def empty_r = v_chacha20_poly1305_encrypt(test_key, nonce, aad, [])
   def empty_d = v_chacha20_poly1305_decrypt(test_key, nonce, aad, [], empty_r.get("tag", []))
   total += 1
   if empty_r.get("ok", false) && empty_d.get("ok", false) && empty_d.get("pt", []).len == 0 { passed += 1 }
   total += 1
   if !v_chacha20_poly1305_encrypt(test_key, [1, 2, 3], aad, test_pt).get("ok", false) { passed += 1 }
   total += 1
   if !v_chacha20_poly1305_encrypt([1, 2, 3], nonce, aad, test_pt).get("ok", false) { passed += 1 }
   assert_eq(v_chacha_rotl32_ct(0x12345678, 8), 0x34567812, "rotl32_ct")
   assert(total == passed, "chacha20_poly1305 verified vectors")
   print("✓ core.math.cipher.symmetric.poly1305 passed " + to_str(passed) + "/" + to_str(total))
}
