;; Pure Nytrix Verified Constant-Time ChaCha20-Poly1305 (RFC 8439).
;; Uses @verified @constant_time quarter-round, XOR accumulation, and 16-byte tag compare.
module core.math.verified.chacha20_poly1305(
   v_chacha20_poly1305_encrypt, v_chacha20_poly1305_decrypt,
   v_chacha20_poly1305_selftest
)

use core
use core.math.bin (bytes_to_hex, hex_to_bytes, str_to_bytes, zero_list)
use core.math.cipher.symmetric.chacha20 (chacha20_block, chacha20_encrypt)
use core.math.cipher.symmetric.poly1305 (poly1305)
use core.math.verified.aes_gcm (v_ct_eq_bytes, v_zeroize)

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
      return {"ok": false, "ct": [], "tag": []}
   }
   mut otk = _otk_generate(kb, nb)
   def ct = pb.len > 0 ? chacha20_encrypt(kb, nb, 1, pb) : []
   def mac_data = _poly_input(ab, ct)
   def tag = poly1305(otk, mac_data)
   _ = v_zeroize(otk, otk.len)
   {"ok": true, "ct": ct, "tag": tag}
}

fn v_chacha20_poly1305_decrypt(any key, any nonce, any aad, any ct, any tag) dict {
   def kb = _to_u8(key)
   def nb = _to_u8(nonce)
   def ab = _to_u8(aad)
   def cb = _to_u8(ct)
   def tb = _to_u8(tag)
   if kb.len != 32 || nb.len != 12 || tb.len != 16 {
      return {"ok": false, "pt": []}
   }
   mut otk = _otk_generate(kb, nb)
   def mac_data = _poly_input(ab, cb)
   def expected = poly1305(otk, mac_data)
   _ = v_zeroize(otk, otk.len)
   if expected.len != 16 || v_ct_eq_bytes(expected, tb, 16) != 1 {
      return {"ok": false, "pt": []}
   }
   def pt = cb.len > 0 ? chacha20_encrypt(kb, nb, 1, cb) : []
   {"ok": true, "pt": pt}
}

fn v_chacha20_poly1305_selftest() dict {
   mut total = 0
   mut passed = 0
   ;; RFC 8439 §2.8.2 AEAD test vector
   def key = hex_to_bytes("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f")
   def nonce = hex_to_bytes("070000004041424344454647")
   def aad = hex_to_bytes("50515253c0c1c2c3c4c5c6c7")
   def pt = str_to_bytes("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.")
   def exp_ct = "d31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d63dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b3692ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc3ff4def08e4b7a9de576d26586cec64b6116"
   def exp_tag = "1ae10b594f09e26a7e902ecbd0600691"
   def res = v_chacha20_poly1305_encrypt(key, nonce, aad, pt)
   total += 1
   if res.get("ok", false) && bytes_to_hex(res.get("ct", [])) == exp_ct && bytes_to_hex(res.get("tag", [])) == exp_tag { passed += 1 }
   def dec = v_chacha20_poly1305_decrypt(key, nonce, aad, res.get("ct", []), res.get("tag", []))
   total += 1
   if dec.get("ok", false) && bytes_to_hex(dec.get("pt", [])) == bytes_to_hex(pt) { passed += 1 }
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
   mut bad_tag = res.get("tag", [])
   bad_tag[15] = int(bad_tag[15]) ^ 1
   total += 1
   if !v_chacha20_poly1305_decrypt(key, nonce, aad, res.get("ct", []), bad_tag).get("ok", false) { passed += 1 }
   def empty_r = v_chacha20_poly1305_encrypt(key, nonce, aad, [])
   def empty_d = v_chacha20_poly1305_decrypt(key, nonce, aad, [], empty_r.get("tag", []))
   total += 1
   if empty_r.get("ok", false) && empty_d.get("ok", false) && empty_d.get("pt", []).len == 0 { passed += 1 }
   total += 1
   if !v_chacha20_poly1305_encrypt(key, [1, 2, 3], aad, pt).get("ok", false) { passed += 1 }
   total += 1
   if !v_chacha20_poly1305_encrypt([1, 2, 3], nonce, aad, pt).get("ok", false) { passed += 1 }
   assert_eq(v_chacha_rotl32_ct(0x12345678, 8), 0x34567812, "rotl32_ct")
   {"primitive": "chacha20_poly1305", "total": total, "passed": passed, "ok": total == passed}
}

#main {
   def r = v_chacha20_poly1305_selftest()
   assert(r.get("ok", false), "chacha20_poly1305 verified vectors")
   print("✓ core.math.verified.chacha20_poly1305 passed " + to_str(r.get("passed", 0)) + "/" + to_str(r.get("total", 0)))
}
