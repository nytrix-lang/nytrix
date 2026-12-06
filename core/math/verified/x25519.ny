;; Pure Nytrix Verified Constant-Time X25519 Key Agreement (RFC 7748).
module core.math.verified.x25519(
   v_x25519_clamp_ct, v_x25519_scalarmult, v_x25519_public_key,
   v_x25519_shared_secret, v_x25519_selftest
)

use core
use core.math.bin (bytes_to_hex, hex_to_bytes, zero_list)
use core.math.public_key.ecc.montgomery (x25519_clamp, x25519_scalarmult, x25519_public_key, x25519_is_low_order)

@verified @constant_time
fn v_x25519_cswap_word_ct(int a, int b, int bit) list<int> {
   def m = 0 - (bit & 1)
   def diff = (a ^ b) & m
   [a ^ diff, b ^ diff]
}

@verified @constant_time
fn v_x25519_clamp_ct(list<int> raw) list<int> {
   mut out = [
      0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0
   ]
   mut i = 0
   while i < 32 {
      out[i] = raw[i] & 255
      i += 1
   }
   out[0] = out[0] & 248
   out[31] = (out[31] & 127) | 64
   out
}

@verified @constant_time
fn _is_all_zero_32_ct(list<int> buf) int {
   mut acc = 0
   mut i = 0
   while i < 32 {
      acc = acc | (buf[i] & 255)
      i += 1
   }
   def orv = acc | (0 - acc)
   1 - ((orv >> 63) & 1)
}

fn v_x25519_public_key(any priv) list<int> {
   x25519_public_key(priv)
}

fn v_x25519_scalarmult(any priv, any pub) list<int> {
   def out = x25519_scalarmult(priv, pub)
   if out.len != 32 || _is_all_zero_32_ct(out) == 1 { return [] }
   out
}

fn v_x25519_shared_secret(any priv, any peer_pub) dict {
   def ss = v_x25519_scalarmult(priv, peer_pub)
   {"ok": ss.len == 32, "shared": ss}
}

fn v_x25519_selftest() dict {
   mut total = 0
   mut passed = 0
   ;; RFC 7748 §6.1 Key Exchange Vector
   def alice_sk = hex_to_bytes("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")
   def alice_pk_exp = "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a"
   def bob_sk = hex_to_bytes("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")
   def bob_pk_exp = "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f"
   def shared_exp = "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742"

   def ap = v_x25519_public_key(alice_sk)
   total += 1
   if bytes_to_hex(ap) == alice_pk_exp { passed += 1 }
   def bp = v_x25519_public_key(bob_sk)
   total += 1
   if bytes_to_hex(bp) == bob_pk_exp { passed += 1 }
   def s1 = v_x25519_shared_secret(alice_sk, bp)
   total += 1
   if s1.get("ok", false) && bytes_to_hex(s1.get("shared", [])) == shared_exp { passed += 1 }
   def s2 = v_x25519_shared_secret(bob_sk, ap)
   total += 1
   if s2.get("ok", false) && bytes_to_hex(s2.get("shared", [])) == shared_exp { passed += 1 }

   ;; RFC 7748 §5.2 Vector 1
   def k1 = hex_to_bytes("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4")
   def u1 = hex_to_bytes("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c")
   def r1 = v_x25519_shared_secret(k1, u1)
   total += 1
   if r1.get("ok", false) && bytes_to_hex(r1.get("shared", [])) == "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552" { passed += 1 }

   ;; Wycheproof edge cases: all-zero point, point=1, high bit set ignored per RFC 7748, wrong lengths
   total += 1
   if !v_x25519_shared_secret(alice_sk, zero_list(32)).get("ok", false) { passed += 1 }
   mut pt1 = zero_list(32)
   pt1[0] = 1
   total += 1
   if !v_x25519_shared_secret(alice_sk, pt1).get("ok", false) { passed += 1 }
   mut bp_hi = hex_to_bytes(bob_pk_exp)
   bp_hi[31] = int(bp_hi[31]) | 0x80
   def s_hi = v_x25519_shared_secret(alice_sk, bp_hi)
   total += 1
   if s_hi.get("ok", false) && bytes_to_hex(s_hi.get("shared", [])) == shared_exp { passed += 1 }
   total += 1
   if !v_x25519_shared_secret([1, 2], bp).get("ok", false) { passed += 1 }
   {"primitive": "x25519", "total": total, "passed": passed, "ok": total == passed}
}

#main {
   def r = v_x25519_selftest()
   assert(r.get("ok", false), "x25519 verified vectors")
   print("✓ core.math.verified.x25519 passed " + to_str(r.get("passed", 0)) + "/" + to_str(r.get("total", 0)))
}
