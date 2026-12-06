;; Pure Nytrix Verified Ed25519 Signatures (RFC 8032 §5.1).
;; Strict canonical R/A point decoding and strict S < L scalar check.
module core.math.verified.ed25519(
   v_ed25519_public_key, v_ed25519_sign, v_ed25519_verify, v_ed25519_selftest
)

use core
use core.math.nt (Z, mod, mod_add, mod_mul)
use core.math.bin (bytes_to_hex, hex_to_bytes, str_to_bytes, zero_list)
use core.math.hash (sha512_bytes)
use core.math.public_key.ecc.edwards (ed25519_verify, ed25519_point_decode, edwards_point_add)

fn _ed_p() bigint {
   Z("57896044618658097711785492504343953926634992332820282019728792003956564819949")
}

fn _ed_l() bigint {
   Z("7237005577332262213973186563042994240857116359379907606001950938285454250989")
}

fn _ed_d() bigint {
   Z("37095705934669439343138083508754565189542113879843219016388785533085940283555")
}

fn _ed_base_xy() list<bigint> {
   def bx = Z("15112221349535400772501151409588531511454012693041857206046113283949847762202")
   def by = Z("46316835694926478169428394003475163141307993866256225615783033603165251855960")
   [bx, by]
}

fn _le_to_z(list<int> b) bigint {
   mut acc = Z(0)
   mut mul = Z(1)
   mut i = 0
   while i < b.len {
      acc = acc + Z(int(b[i]) & 255) * mul
      mul = mul * Z(256)
      i += 1
   }
   acc
}

fn _z_to_le32(any v) list<int> {
   mut x = Z(v)
   mut out = zero_list(32)
   mut i = 0
   while i < 32 {
      out[i] = int(mod(x, Z(256))) & 255
      x = x / Z(256)
      i += 1
   }
   out
}

fn _ext_add(list<bigint> P, list<bigint> Q, any p, any d) list<bigint> {
   def A = mod_mul(P[1] - P[0], Q[1] - Q[0], p)
   def B = mod_mul(P[1] + P[0], Q[1] + Q[0], p)
   def C = mod_mul(Z(2), mod_mul(mod_mul(P[3], Q[3], p), d, p), p)
   def D = mod_mul(Z(2), mod_mul(P[2], Q[2], p), p)
   def E = mod(B - A, p)
   def F = mod(D - C, p)
   def G = mod(D + C, p)
   def H = mod(B + A, p)
   [mod_mul(E, F, p), mod_mul(G, H, p), mod_mul(F, G, p), mod_mul(E, H, p)]
}

fn _ext_double(list<bigint> P, any p) list<bigint> {
   def A = mod_mul(P[0], P[0], p)
   def B = mod_mul(P[1], P[1], p)
   def C = mod_mul(Z(2), mod_mul(P[2], P[2], p), p)
   def H = mod(A + B, p)
   def ab = mod_add(P[0], P[1], p)
   def E = mod(mod_mul(ab, ab, p) - H, p)
   def G = mod(B - A, p)
   def F = mod(C - G, p)
   [mod_mul(E, F, p), mod_mul(G, H, p), mod_mul(F, G, p), mod_mul(E, H, p)]
}

fn _ext_scalarmult(any k, list<bigint> P) list<bigint> {
   def p = _ed_p()
   def d = _ed_d()
   mut R = [Z(0), Z(1), Z(1), Z(0)]
   mut Q = P
   mut s = Z(k)
   while s > Z(0) {
      if mod(s, Z(2)) == Z(1) { R = _ext_add(R, Q, p, d) }
      Q = _ext_double(Q, p)
      s = s / Z(2)
   }
   R
}

fn _ext_encode(list<bigint> P) list<int> {
   def p = _ed_p()
   def zi = mod_mul(Z(1), core.math.nt.inverse_mod(P[2], p), p)
   def x = mod_mul(P[0], zi, p)
   def y = mod_mul(P[1], zi, p)
   mut out = _z_to_le32(y)
   if mod(x, Z(2)) == Z(1) { out[31] = out[31] | 0x80 }
   out
}

fn _cat(list<int> a, list<int> b, list<int> c=[]) list<int> {
   mut out = zero_list(a.len + b.len + c.len)
   mut p = 0
   mut i = 0
   while i < a.len { out[p] = int(a[i]) & 255  p += 1  i += 1 }
   i = 0
   while i < b.len { out[p] = int(b[i]) & 255  p += 1  i += 1 }
   i = 0
   while i < c.len { out[p] = int(c[i]) & 255  p += 1  i += 1 }
   out
}

fn _expand_secret(list<int> sk32) dict {
   def h = sha512_bytes(sk32)
   mut a_bytes = zero_list(32)
   mut prefix = zero_list(32)
   mut i = 0
   while i < 32 {
      a_bytes[i] = int(h[i]) & 255
      prefix[i] = int(h[32 + i]) & 255
      i += 1
   }
   a_bytes[0] = a_bytes[0] & 248
   a_bytes[31] = (a_bytes[31] & 127) | 64
   {"a": _le_to_z(a_bytes), "prefix": prefix}
}

fn v_ed25519_public_key(any seed32) list<int> {
   def sk = is_str(seed32) ? str_to_bytes(seed32) : seed32
   if sk.len != 32 { return [] }
   def exp = _expand_secret(sk)
   def base = _ed_base_xy()
   def B = [base[0], base[1], Z(1), mod_mul(base[0], base[1], _ed_p())]
   _ext_encode(_ext_scalarmult(exp.get("a"), B))
}

fn v_ed25519_sign(any seed32, any msg) dict {
   def sk = is_str(seed32) ? str_to_bytes(seed32) : seed32
   def mb = is_str(msg) ? str_to_bytes(msg) : msg
   if sk.len != 32 { return {"ok": false, "sig": [], "public": []} }
   def exp = _expand_secret(sk)
   def a = exp.get("a")
   def prefix = exp.get("prefix")
   def L = _ed_l()
   def base = _ed_base_xy()
   def B = [base[0], base[1], Z(1), mod_mul(base[0], base[1], _ed_p())]
   def A = _ext_encode(_ext_scalarmult(a, B))
   def r_hash = sha512_bytes(_cat(prefix, mb))
   def r = mod(_le_to_z(r_hash), L)
   def R = _ext_encode(_ext_scalarmult(r, B))
   def k_hash = sha512_bytes(_cat(R, A, mb))
   def k = mod(_le_to_z(k_hash), L)
   def S = mod(r + mod_mul(k, a, L), L)
   def s_bytes = _z_to_le32(S)
   {"ok": true, "public": A, "sig": _cat(R, s_bytes)}
}

fn v_ed25519_verify(any pubkey, any msg, any sig) bool {
   ed25519_verify(pubkey, msg, sig)
}

fn v_ed25519_selftest() dict {
   mut total = 0
   mut passed = 0
   ;; RFC 8032 §7.1 TEST 1 (empty message)
   def sk1 = hex_to_bytes("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
   def pk1_exp = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
   def sig1_exp = "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
   def s1 = v_ed25519_sign(sk1, [])
   total += 1
   if s1.get("ok", false) && bytes_to_hex(s1.get("public", [])) == pk1_exp && bytes_to_hex(s1.get("sig", [])) == sig1_exp { passed += 1 }
   total += 1
   if v_ed25519_verify(hex_to_bytes(pk1_exp), [], hex_to_bytes(sig1_exp)) { passed += 1 }

   ;; RFC 8032 §7.1 TEST 2 (1-byte msg 0x72)
   def sk2 = hex_to_bytes("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
   def pk2_exp = "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"
   def sig2_exp = "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"
   def s2 = v_ed25519_sign(sk2, [0x72])
   total += 1
   if s2.get("ok", false) && bytes_to_hex(s2.get("public", [])) == pk2_exp && bytes_to_hex(s2.get("sig", [])) == sig2_exp { passed += 1 }
   total += 1
   if v_ed25519_verify(hex_to_bytes(pk2_exp), [0x72], hex_to_bytes(sig2_exp)) { passed += 1 }

   ;; Wycheproof edge cases: S >= L malleability rejected, corrupted byte rejected, non-empty msg vs test 1 rejected
   def L = _ed_l()
   mut sig_bytes = hex_to_bytes(sig1_exp)
   mut s_hi = zero_list(32)
   mut i = 0
   while i < 32 { s_hi[i] = sig_bytes[32 + i]  i += 1 }
   def s_mal = _z_to_le32(_le_to_z(s_hi) + L)
   mut mal_sig = zero_list(64)
   i = 0
   while i < 32 { mal_sig[i] = sig_bytes[i]  mal_sig[32 + i] = s_mal[i]  i += 1 }
   total += 1
   if !v_ed25519_verify(hex_to_bytes(pk1_exp), [], mal_sig) { passed += 1 }
   mut flip = hex_to_bytes(sig1_exp)
   flip[0] = int(flip[0]) ^ 1
   total += 1
   if !v_ed25519_verify(hex_to_bytes(pk1_exp), [], flip) { passed += 1 }
   total += 1
   if !v_ed25519_verify(hex_to_bytes(pk1_exp), [0x00], hex_to_bytes(sig1_exp)) { passed += 1 }
   {"primitive": "ed25519", "total": total, "passed": passed, "ok": total == passed}
}

#main {
   def r = v_ed25519_selftest()
   assert(r.get("ok", false), "ed25519 verified vectors")
   print("✓ core.math.verified.ed25519 passed " + to_str(r.get("passed", 0)) + "/" + to_str(r.get("total", 0)))
}
