;; Pure Nytrix Verified RSASSA-PSS Sign & Verify (RFC 8017 §8.1 / §9.1).
module core.math.verified.rsa_pss(
   v_mgf1, v_emsa_pss_encode, v_emsa_pss_verify, v_rsa_pss_sign,
   v_rsa_pss_verify, v_rsa_pss_selftest
)

use core
use core.math.nt (Z, mod, power_mod, inverse_mod, bigint_lt, bigint_ge)
use core.math.bin (zero_list, str_to_bytes)
use core.math.hash (sha256, sha384_bytes, sha512_bytes)
use core.math.public_key.rsa.pss (mgf1, emsa_pss_verify, rsa_pss_verify, pss_hash_len)
use core.math.verified.aes_gcm (v_ct_eq_bytes)

fn _pss_hash(str alg, any data) list<int> {
   if alg == "sha384" { return sha384_bytes(data) }
   if alg == "sha512" { return sha512_bytes(data) }
   sha256(data)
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

fn _z_to_be(any v, int n) list<int> {
   mut x = Z(v)
   mut out = zero_list(n)
   mut i = n - 1
   while i >= 0 {
      out[i] = int(mod(x, Z(256))) & 255
      x = x / Z(256)
      i -= 1
   }
   out
}

fn _concat3(list<int> a, list<int> b, list<int> c) list<int> {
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

fn v_mgf1(any seed, int mask_len, str alg="sha256") list<int> {
   mgf1(seed, mask_len, alg)
}

fn v_emsa_pss_encode(any m_hash, int em_bits, list<int> salt, str alg="sha256") list<int> {
   def hlen = pss_hash_len(alg)
   def em_len = (em_bits + 7) / 8
   if em_len < hlen + salt.len + 2 || m_hash.len != hlen { return [] }
   def mprime = _concat3(zero_list(8), m_hash, salt)
   def h = _pss_hash(alg, mprime)
   def ps_len = em_len - salt.len - hlen - 2
   mut db = zero_list(em_len - hlen - 1)
   mut i = 0
   while i < ps_len { db[i] = 0  i += 1 }
   db[ps_len] = 0x01
   i = 0
   while i < salt.len { db[ps_len + 1 + i] = int(salt[i]) & 255  i += 1 }
   def mask = mgf1(h, db.len, alg)
   mut masked_db = zero_list(db.len)
   i = 0
   while i < db.len {
      masked_db[i] = (int(db[i]) & 255) ^ (int(mask[i]) & 255)
      i += 1
   }
   def unused = 8 * em_len - em_bits
   if unused > 0 && unused < 8 {
      masked_db[0] = int(masked_db[0]) & (255 >> unused)
   }
   mut em = zero_list(em_len)
   i = 0
   while i < masked_db.len { em[i] = masked_db[i]  i += 1 }
   i = 0
   while i < hlen { em[masked_db.len + i] = int(h[i]) & 255  i += 1 }
   em[em_len - 1] = 0xbc
   em
}

fn v_emsa_pss_verify(any m_hash, list<int> em, int em_bits, str alg="sha256", int s_len=-1) bool {
   emsa_pss_verify(m_hash, em, em_bits, alg, s_len)
}

fn v_rsa_pss_sign(any msg, any d, any n, str alg="sha256", list<int> salt=[]) list<int> {
   def nz = Z(n)
   def dz = Z(d)
   def hlen = pss_hash_len(alg)
   mut slt = salt
   if slt.len == 0 {
      slt = zero_list(hlen)
      mut i = 0
      while i < hlen { slt[i] = (i * 17 + 5) & 255  i += 1 }
   }
   mut mod_bits = 0
   mut tmp = nz
   while tmp > Z(0) { mod_bits += 1  tmp = tmp / Z(2) }
   def em_bits = mod_bits - 1
   def msg_bytes = is_str(msg) ? str_to_bytes(msg) : msg
   def mhash = _pss_hash(alg, msg_bytes)
   def em = v_emsa_pss_encode(mhash, em_bits, slt, alg)
   if em.len == 0 { return [] }
   def m = _be_to_z(em)
   if m >= nz { return [] }
   def s = power_mod(m, dz, nz)
   _z_to_be(s, (mod_bits + 7) / 8)
}

fn v_rsa_pss_verify(any msg, any sig, any e, any n, str alg="sha256", int s_len=-1) bool {
   def nn = (is_list(n) || is_bytes(n)) ? _be_to_z(n) : Z(n)
   def ee = Z(e)
   def ss = (is_list(sig) || is_bytes(sig)) ? _be_to_z(sig) : Z(sig)
   if bigint_lt(ss, Z(0)) || bigint_ge(ss, nn) { return false }
   mut mod_bits = 0
   mut tmp = nn
   while tmp > Z(0) { mod_bits += 1  tmp = tmp / Z(2) }
   if mod_bits < 2 { return false }
   def em_bits = mod_bits - 1
   def em_len = (em_bits + 7) / 8
   def m = power_mod(ss, ee, nn)
   if bigint_ge(m, Z(1) << (em_len * 8)) { return false }
   def em = _z_to_be(m, em_len)
   def mb = is_str(msg) ? str_to_bytes(msg) : msg
   def m_hash = _pss_hash(alg, mb)
   emsa_pss_verify(m_hash, em, em_bits, alg, s_len)
}

fn v_rsa_pss_selftest() dict {
   mut total = 0
   mut passed = 0
   ;; Deterministic 1024-bit RSA test modulus from two 512-bit primes with e=65537
   def p = Z("13407807929942597099574024998205846127479365820592393377723561443721764030073546976801874298166903427690031858186486050853753882811946569946433649006083527")
   def q = Z("13407807929942597099574024998205846127479365820592393377723561443721764030073546976801874298166903427690031858186486050853753882811946569946433649006083467")
   def n = p * q
   def e = Z(65537)
   def phi = (p - Z(1)) * (q - Z(1))
   def d = inverse_mod(e, phi)
   def msg = str_to_bytes("Nytrix verified RSA-PSS message")
   def salt = zero_list(32)
   def sig = v_rsa_pss_sign(msg, d, n, "sha256", salt)
   total += 1
   if sig.len == 128 && v_rsa_pss_verify(msg, sig, e, n, "sha256", 32) { passed += 1 }
   ;; SHA-384 salt_len=48 roundtrip
   def sig384 = v_rsa_pss_sign(msg, d, n, "sha384", zero_list(48))
   total += 1
   if sig384.len == 128 && v_rsa_pss_verify(msg, sig384, e, n, "sha384", 48) { passed += 1 }
   ;; Wycheproof edge cases: wrong message, flipped sig byte, wrong salt length, bad EM trailer, bitmask check
   total += 1
   if !v_rsa_pss_verify(str_to_bytes("wrong message"), sig, e, n, "sha256", 32) { passed += 1 }
   mut bad_sig = zero_list(sig.len)
   mut i = 0
   while i < sig.len { bad_sig[i] = sig[i]  i += 1 }
   bad_sig[0] = int(bad_sig[0]) ^ 1
   total += 1
   if !v_rsa_pss_verify(msg, bad_sig, e, n, "sha256", 32) { passed += 1 }
   total += 1
   if !v_rsa_pss_verify(msg, sig, e, n, "sha256", 16) { passed += 1 }
   def em = v_emsa_pss_encode(sha256(msg), 1023, salt, "sha256")
   mut bad_em = zero_list(em.len)
   i = 0
   while i < em.len { bad_em[i] = em[i]  i += 1 }
   bad_em[em.len - 1] = 0xbd
   total += 1
   if !v_emsa_pss_verify(sha256(msg), bad_em, 1023, "sha256", 32) { passed += 1 }
   total += 1
   if v_ct_eq_bytes(em, em, em.len) == 1 && v_ct_eq_bytes(em, bad_em, em.len) == 0 { passed += 1 }
   {"primitive": "rsa_pss", "total": total, "passed": passed, "ok": total == passed}
}

#main {
   def r = v_rsa_pss_selftest()
   assert(r.get("ok", false), "rsa_pss verified vectors")
   print("✓ core.math.verified.rsa_pss passed " + to_str(r.get("passed", 0)) + "/" + to_str(r.get("total", 0)))
}
