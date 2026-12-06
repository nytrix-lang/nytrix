;; Pure Nytrix Verified ECDSA/P-256 (FIPS 186-4 + RFC 6979 deterministic k).
;; Enforces strict canonical DER decoding, r,s in [1, n-1], and on-curve validation.
module core.math.verified.ecdsa_p256(
   v_p256_params, v_ecdsa_p256_public_key, v_ecdsa_p256_encode_der,
   v_ecdsa_p256_sign_rfc6979, v_ecdsa_p256_verify, v_ecdsa_p256_verify_der,
   v_ecdsa_p256_selftest
)

use core
use core.math.nt (Z, mod, mod_add, mod_mul, inverse_mod, bigint_le, bigint_ge)
use core.math.bin (bytes_to_hex, hex_to_bytes, str_to_bytes, zero_list)
use core.math.hash (sha256_bytes, sha256_hmac)
use core.math.public_key.ecc.ecc (ecc_scalar_mult, ecc_is_on_curve)
use core.math.public_key.ecc.ecdsa (ecdsa_sign, ecdsa_verify, ecdsa_parse_der_signature, ecdsa_sec1_decode_point, ecdsa_verify_der, ecdsa_verify_sec1)

fn v_p256_params() dict {
   def p = Z("115792089210356248762697446949407573530086143415290314195533631308867097853951")
   def a = p - Z(3)
   def b = Z("41058363725152142129326129780047268409114441015993725554835256314039467401291")
   def n = Z("115792089210356248762697446949407573529996955224135760342422259061068512044369")
   def gx = Z("48439561293906451759052585252797914202762949526041747995844080717082404635286")
   def gy = Z("36134250956749795798585127919587881956611106672985015071877198253568414405109")
   {"p": p, "a": a, "b": b, "n": n, "G": [gx, gy]}
}

fn _z_to_be32(any v) list<int> {
   mut x = Z(v)
   mut out = zero_list(32)
   mut i = 31
   while i >= 0 {
      out[i] = int(mod(x, Z(256))) & 255
      x = x / Z(256)
      i -= 1
   }
   out
}

fn _be_to_z(any b) bigint {
   mut acc = Z(0)
   mut i = 0
   while i < b.len {
      acc = acc * Z(256) + Z(int(b[i]) & 255)
      i += 1
   }
   acc
}

fn _to_scalar_z(any s) bigint {
   if is_bigint(s) { return Z(s) }
   if is_list(s) { return _be_to_z(s) }
   Z(s)
}

fn v_ecdsa_p256_public_key(any priv_scalar) list<int> {
   def prm = v_p256_params()
   def n = Z(prm.get("n"))
   def d = _to_scalar_z(priv_scalar)
   if bigint_le(d, Z(0)) || bigint_ge(d, n) { return [] }
   def Q = ecc_scalar_mult(d, prm.get("G"), prm.get("a"), prm.get("p"))
   if Q == nil || Q.len != 2 { return [] }
   def xb = _z_to_be32(Q[0])
   def yb = _z_to_be32(Q[1])
   mut sec1 = zero_list(65)
   sec1[0] = 0x04
   mut i = 0
   while i < 32 {
      sec1[1 + i] = xb[i]
      sec1[33 + i] = yb[i]
      i += 1
   }
   sec1
}

fn _der_encode_int(list<int> be) list<int> {
   mut s = 0
   while s < be.len - 1 && int(be[s]) == 0 { s += 1 }
   mut need_zero = (int(be[s]) & 0x80) != 0
   def vlen = (be.len - s) + (need_zero ? 1 : 0)
   mut out = [0x02, vlen]
   if need_zero { out = out.append(0x00) }
   while s < be.len { out = out.append(int(be[s]) & 255)  s += 1 }
   out
}

fn v_ecdsa_p256_encode_der(any r, any s) list<int> {
   def er = _der_encode_int(_z_to_be32(r))
   def es = _der_encode_int(_z_to_be32(s))
   mut out = [0x30, er.len + es.len]
   mut i = 0
   while i < er.len { out = out.append(er[i])  i += 1 }
   i = 0
   while i < es.len { out = out.append(es[i])  i += 1 }
   out
}

fn _rfc6979_k(list<int> priv32, list<int> h1) bigint {
   def prm = v_p256_params()
   def n = prm.get("n")
   mut v = zero_list(32)
   mut k = zero_list(32)
   mut i = 0
   while i < 32 { v[i] = 0x01  k[i] = 0x00  i += 1 }
   mut inp1 = []
   i = 0
   while i < 32 { inp1 = inp1.append(v[i])  i += 1 }
   inp1 = inp1.append(0x00)
   i = 0
   while i < 32 { inp1 = inp1.append(priv32[i])  i += 1 }
   i = 0
   while i < 32 { inp1 = inp1.append(h1[i])  i += 1 }
   k = sha256_hmac(k, inp1)
   v = sha256_hmac(k, v)
   mut inp2 = []
   i = 0
   while i < 32 { inp2 = inp2.append(v[i])  i += 1 }
   inp2 = inp2.append(0x01)
   i = 0
   while i < 32 { inp2 = inp2.append(priv32[i])  i += 1 }
   i = 0
   while i < 32 { inp2 = inp2.append(h1[i])  i += 1 }
   k = sha256_hmac(k, inp2)
   v = sha256_hmac(k, v)
   mut attempts = 0
   while attempts < 64 {
      v = sha256_hmac(k, v)
      def cand = _be_to_z(v)
      if cand >= Z(1) && cand < n { return cand }
      mut inp3 = []
      i = 0
      while i < 32 { inp3 = inp3.append(v[i])  i += 1 }
      inp3 = inp3.append(0x00)
      k = sha256_hmac(k, inp3)
      v = sha256_hmac(k, v)
      attempts += 1
   }
   Z(1)
}

fn v_ecdsa_p256_sign_rfc6979(any priv_scalar, list<int> msg_hash32) dict {
   def prm = v_p256_params()
   def p = Z(prm.get("p"))
   def a = Z(prm.get("a"))
   def n = Z(prm.get("n"))
   def G = prm.get("G")
   def d = _to_scalar_z(priv_scalar)
   if bigint_le(d, Z(0)) || bigint_ge(d, n) || msg_hash32.len != 32 { return {"ok": false, "der": []} }
   def d32 = _z_to_be32(d)
   def z = mod(_be_to_z(msg_hash32), n)
   def k = _rfc6979_k(d32, _z_to_be32(z))
   def rs = ecdsa_sign(z, k, G, d, a, p, n)
   if rs == nil || rs.len != 2 { return {"ok": false, "der": []} }
   def r = Z(rs[0])
   def s = Z(rs[1])
   if bigint_le(r, Z(0)) || bigint_ge(r, n) || bigint_le(s, Z(0)) || bigint_ge(s, n) { return {"ok": false, "der": []} }
   {"ok": true, "r": r, "s": s, "der": v_ecdsa_p256_encode_der(r, s)}
}

fn v_ecdsa_p256_verify(any msg_hash32, any r, any s, list<int> sec1_pub) bool {
   def prm = v_p256_params()
   def n = Z(prm.get("n"))
   def rz = Z(r)
   def sz = Z(s)
   if bigint_le(rz, Z(0)) || bigint_ge(rz, n) || bigint_le(sz, Z(0)) || bigint_ge(sz, n) { return false }
   def Q = ecdsa_sec1_decode_point(sec1_pub, "p256")
   if Q.len != 2 { return false }
   ecdsa_verify(_be_to_z(msg_hash32), [rz, sz], prm.get("G"), Q, prm.get("a"), prm.get("p"), n)
}

fn v_ecdsa_p256_verify_der(any msg_hash32, list<int> der_sig, list<int> sec1_pub) bool {
   def prm = v_p256_params()
   def n = Z(prm.get("n"))
   def rs = ecdsa_parse_der_signature(der_sig)
   if rs.len != 2 { return false }
   if bigint_le(Z(rs[0]), Z(0)) || bigint_ge(Z(rs[0]), n) || bigint_le(Z(rs[1]), Z(0)) || bigint_ge(Z(rs[1]), n) { return false }
   ecdsa_verify_sec1(msg_hash32, der_sig, sec1_pub, "p256")
}

fn v_ecdsa_p256_selftest() dict {
   mut total = 0
   mut passed = 0
   def sk = hex_to_bytes("c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721")
   def pub = v_ecdsa_p256_public_key(sk)
   total += 1
   if pub.len == 65 && int(pub[0]) == 0x04 { passed += 1 }

   def digest = sha256_bytes(str_to_bytes("sample"))
   def sig = v_ecdsa_p256_sign_rfc6979(sk, digest)
   total += 1
   if sig.get("ok", false) && v_ecdsa_p256_verify_der(digest, sig.get("der", []), pub) { passed += 1 }
   ;; Deterministic RFC 6979 check (twice yields identical DER)
   def sig2 = v_ecdsa_p256_sign_rfc6979(sk, digest)
   total += 1
   if bytes_to_hex(sig.get("der", [])) == bytes_to_hex(sig2.get("der", [])) { passed += 1 }
   ;; Compressed SEC1 point decode + verify
   mut comp = zero_list(33)
   comp[0] = ((int(pub[64]) & 1) == 1) ? 0x03 : 0x02
   mut i = 0
   while i < 32 { comp[1 + i] = pub[1 + i]  i += 1 }
   total += 1
   if v_ecdsa_p256_verify_der(digest, sig.get("der", []), comp) { passed += 1 }

   ;; Wycheproof edge cases: tampered message, tampered DER sig, r=0, s=n, bad SEC1 point
   def bad_digest = sha256_bytes(str_to_bytes("tampered"))
   total += 1
   if !v_ecdsa_p256_verify_der(bad_digest, sig.get("der", []), pub) { passed += 1 }
   mut bad_der = sig.get("der", [])
   bad_der[bad_der.len - 1] = int(bad_der[bad_der.len - 1]) ^ 1
   total += 1
   if !v_ecdsa_p256_verify_der(digest, bad_der, pub) { passed += 1 }
   total += 1
   if !v_ecdsa_p256_verify(digest, Z(0), sig.get("s"), pub) { passed += 1 }
   total += 1
   if !v_ecdsa_p256_verify(digest, sig.get("r"), v_p256_params().get("n"), pub) { passed += 1 }
   mut off_curve = pub
   off_curve[64] = int(off_curve[64]) ^ 1
   total += 1
   if !v_ecdsa_p256_verify_der(digest, sig.get("der", []), off_curve) { passed += 1 }
   {"primitive": "ecdsa_p256", "total": total, "passed": passed, "ok": total == passed}
}

#main {
   def r = v_ecdsa_p256_selftest()
   assert(r.get("ok", false), "ecdsa_p256 verified vectors")
   print("✓ core.math.verified.ecdsa_p256 passed " + to_str(r.get("passed", 0)) + "/" + to_str(r.get("total", 0)))
}
