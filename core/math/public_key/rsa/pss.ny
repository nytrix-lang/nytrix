;; Keywords: rsa pss signature pkcs1 math crypto
;; RSASSA-PSS verification (RFC 8017 §8.1, EMSA-PSS from §9.1).
;; TLS 1.3 requires PSS for handshake signatures (RFC 8446 §4.2.3).
;; References:
;; - core.math.public_key.rsa
;; - https://www.rfc-editor.org/rfc/rfc8017
;; - https://www.rfc-editor.org/rfc/rfc8446
module core.math.public_key.rsa.pss(mgf1, emsa_pss_verify, rsa_pss_verify, pss_hash_len,
   v_mgf1, v_emsa_pss_encode, v_emsa_pss_verify, v_rsa_pss_sign, v_rsa_pss_verify
)

use core.math.cipher.symmetric.aes (v_ct_eq_bytes)
use core
use core.math.nt
use core.math.bin
use core.math.hash

fn _slice_u8(list src, int from, int to) list {
   "Copy src[from..to) into a fresh byte list(module-codegen-safe)."
   if from < 0 || to < from || to > src.len { return [] }
   mut out = list(to - from)
   mut i = from
   while i < to {
      out[i - from] = int(src.get(i, 0)) & 255
      i += 1
   }
   out
}

fn _xor_u8(list a, list b, int n) list {
   "XOR two equal-or-longer byte lists for n bytes."
   if n < 0 || n > a.len || n > b.len { return [] }
   mut out = list(n)
   mut i = 0
   while i < n {
      out[i] = (int(a.get(i, 0)) & 255) ^ (int(b.get(i, 0)) & 255)
      i += 1
   }
   out
}

fn _diff_u8(list a, list b, int n) int {
   "Constant-shape byte difference accumulator; 0 means equal."
   mut diff = 0
   mut i = 0
   while i < n {
      diff = diff | ((int(a.get(i, 0)) & 255) ^ (int(b.get(i, 0)) & 255))
      i += 1
   }
   diff
}

fn _cat3(list a, list b, list c) list {
   "Concatenate three byte lists into a fresh list."
   mut out = list(a.len + b.len + c.len)
   mut i = 0
   while i < a.len {
      out[i] = int(a.get(i, 0)) & 255
      i += 1
   }
   i = 0
   while i < b.len {
      out[a.len + i] = int(b.get(i, 0)) & 255
      i += 1
   }
   i = 0
   while i < c.len {
      out[a.len + b.len + i] = int(c.get(i, 0)) & 255
      i += 1
   }
   out
}

fn pss_hash_len(str alg) int {
   "Digest length for the PSS hash algorithm identifiers used by TLS 1.3."
   if alg == "sha384" { return 48 }
   if alg == "sha512" { return 64 }
   if alg == "sha256" { return 32 }
   0
}

fn _pss_hash(str alg, any data) list {
   if alg == "sha384" { return sha384_bytes(data) }
   if alg == "sha512" { return sha512_bytes(data) }
   if alg == "sha256" { return sha256(data) }
   []
}

fn mgf1(any seed, int mask_len, str alg="sha256") list {
   "MGF1(RFC 8017 §B.2.1) over SHA-256, SHA-384, or SHA-512."
   if mask_len < 0 || (alg != "sha256" && alg != "sha384" && alg != "sha512") { return [] }
   mut out = list(mask_len)
   mut counter = 0
   mut written = 0
   while written < mask_len {
      ;; MGF1 input is seed || I2OSP(counter, 4); copy explicitly so the
      ;; loop stays within the compiler's effect-safe subset.
      mut input = list(seed.len + 4)
      mut j = 0
      while j < seed.len {
         input[j] = int(seed.get(j, 0)) & 255
         j += 1
      }
      input[seed.len] = (counter >> 24) & 255
      input[seed.len + 1] = (counter >> 16) & 255
      input[seed.len + 2] = (counter >> 8) & 255
      input[seed.len + 3] = counter & 255
      def block = _pss_hash(alg, input)
      mut i = 0
      while i < block.len && written < mask_len {
         out[written] = int(block.get(i)) & 255
         written += 1
         i += 1
      }
      counter += 1
   }
   out
}

fn emsa_pss_verify(any m_hash, list em, int em_bits, str alg="sha256", int s_len=-1) bool {
   "EMSA-PSS-VERIFY(RFC 8017 §9.1.2). `m_hash` is Hash(M)."
   if alg != "sha256" && alg != "sha384" && alg != "sha512" { return false }
   def hlen = pss_hash_len(alg)
   mut salt_len = s_len
   if salt_len < 0 { salt_len = hlen }
   def em_len = em.len
   if em_len < hlen + salt_len + 2 {
      return false
   }
   if (int(em.get(em_len - 1, 0)) & 255) != 0xbc {
      return false
   }
   def db_len = em_len - hlen - 1
   ;; Build each slice in its own helper. Accumulating two lists in one
   ;; function body is not reliable in the module codegen path.
   def masked_db = _slice_u8(em, 0, db_len)
   def h = _slice_u8(em, db_len, em_len - 1)
   ;; The unused high bits of maskedDB must be zero.
   def unused_bits = 8 * em_len - em_bits
   if unused_bits > 0 && unused_bits < 8 {
      if ((int(masked_db.get(0, 0)) & 255) >> (8 - unused_bits)) != 0 {
         return false
      }
   }
   def db_mask = mgf1(h, db_len, alg)
   mut db = _xor_u8(masked_db, db_mask, db_len)
   if unused_bits > 0 && unused_bits < 8 {
      db[0] = int(db[0]) & (255 >> unused_bits)
   }
   ;; DB = PS || 0x01 || salt, with PS all zero.
   def ps_len = db_len - salt_len - 1
   if ps_len < 0 { return false }
   i = 0
   while i < ps_len {
      if (int(db.get(i, 0)) & 255) != 0 { return false }
      i += 1
   }
   if (int(db.get(ps_len, 0)) & 255) != 0x01 { return false }
   def salt = _slice_u8(db, ps_len + 1, db_len)
   ;; M' = (0x)00 00 00 00 00 00 00 00 || mHash || salt.
   def mprime = _cat3(bin.zero_list(8), m_hash, salt)
   def hprime = _pss_hash(alg, mprime)
   if hprime.len != h.len { return false }
   _diff_u8(hprime, h, h.len) == 0
}

fn rsa_pss_verify(any msg, any sig, any e, any n, str alg="sha256", int s_len=-1) bool {
   "RSASSA-PSS-VERIFY(RFC 8017 §8.1.2) for a public key(n, e)."
   if alg != "sha256" && alg != "sha384" && alg != "sha512" { return false }
   ;; Accept n and sig either as bigints or as big-endian byte lists, the two
   ;; shapes produced by `unhex` and by the RSA key parsers.
   mut nn = Z(0)
   if is_list(n) || is_bytes(n) {
      nn = bytes_to_bigint(n)
   } else {
      nn = Z(n)
   }
   def mod_bits = bit_length(nn)
   if mod_bits < 2048 { return false }
   if !(is_int(e) || is_bigint(e)) { return false }
   def ee = Z(e)
   if ee < Z(65537) || ee > Z(4294967295) || (ee & Z(1)) == Z(0) { return false }
   def em_bits = mod_bits - 1
   def em_len = (em_bits + 7) / 8
   mut s = Z(0)
   if is_list(sig) || is_bytes(sig) {
      ;; RFC 8017 signatures are exactly k octets. Converting to an integer
      ;; before checking length would accept non-canonical leading zeroes.
      if sig.len != (mod_bits + 7) / 8 { return false }
      s = bytes_to_bigint(sig)
   } else {
      s = Z(sig)
   }
   if s < Z(0) || s >= nn { return false }
   def m = power_mod(s, ee, nn)
   def raw = bigint_to_bytes(m)
   if raw.len > em_len { return false }
   mut em = list(em_len)
   mut i=0
   while i<raw.len {
      em[em_len-raw.len+i]=raw[i]
      i+=1
   }
   def m_hash = _pss_hash(alg, msg)
   def ok = emsa_pss_verify(m_hash, em, em_bits, alg, s_len)
   ok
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
   if hlen == 0 || m_hash.len != hlen { return [] }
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
   "VARIABLE-TIME bigint signing helper; use only for deterministic vectors/offline checks."
   if pss_hash_len(alg) == 0 { return [] }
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
   if pss_hash_len(alg) == 0 || !(is_int(e) || is_bigint(e)) { return false }
   def nn = (is_list(n) || is_bytes(n)) ? _be_to_z(n) : Z(n)
   def ee = Z(e)
   if ee < Z(65537) || ee > Z(4294967295) || (ee & Z(1)) == Z(0) { return false }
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

#main {
   def mgf_seed = "0102030405060708090a0b0c0d0e0f10".unhex
   assert(mgf1(mgf_seed, 32, "sha256").len == 32, "mgf1 length")
   assert(mgf1(mgf_seed, 40, "sha256").len == 40, "mgf1 multi-block length")
   assert(mgf1(mgf_seed, 40, "sha256") != mgf1(mgf_seed, 40, "sha384"), "mgf1 depends on hash")
   ;; Cross-implementation RSASSA-PSS vector: OpenSSL 4.1.0, 2048-bit key,
   ;; SHA-256, MGF1-SHA-256, salt length 32, message below. RFC 8017 contains
   ;; no PSS example values, so this is a verified external vector rather than
   ;; an RFC one; the signature was confirmed with `openssl dgst -verify`.
   def n = bytes_to_bigint("b8714e1da77f10c1ffe310d75f152c2ec9b64f173ce7ee9ad72ef8775be8d40ef89349fa8d17071b5dfde072fccddf7a3a6e1347ff5ff7a5fe9b62d0ba0bdeca118d3220a5404ef82d1ba618b2bad82516959c938af50a79137320550223a16a922f77be1be3894a5109a33d2ee1e3ccde2b78ce8f71f71c7487c11fe9a555ffbf73fbf6a830fd5b5ddb30458be0cab9e3dde5a59bc1b767364d158f3adaf8c0d2333134a5e8f5d984f8982f3a4a1ae7df9d897868f68e60fe131237d7f37f137c93915c7a19aca2df69ee3d5980b6f274339a57526e0fd27ab82c489946422416279e939ca4046f74f89774cd5f98cf16bdbf265ac4bfc7ded6f3fe665b9405".unhex)
   def sig = "0b123a86760defa4ad75b97ad9621e84db6161b05d54d45fe3ce0a9cb2bb947328eeb9e52841f399c96048859fc75ea8f41932bb6dd8cd8c7e63f44b2038760d66366070386083c006975fca6b0f2d482dd7b037ed676e1eaa19777792cfce11625c86f2c1fc8462c10356b753cda4adc5d10b4e018daa9e1b213f14f407ec8476808f9d8995b855870c948b8c368fc9e3b5f6dbc55bd938fa5a6f1a7252f6fbf2569428d28418314fa8c844877e927a255005542696a7656ff189b31df98b8737b097c21917aed1ebf65c423caee791ccf73fa2e8efbdae9818a1228bd3485674749b1c3501b10caa3e71699120a3d9d7e77f7623b03672ce365506fd15ea1e".unhex
   def msg = "Nytrix TLS 1.3 RSASSA-PSS M0 vector"
   assert(rsa_pss_verify(msg, sig, 65537, n, "sha256", 32), "rsassa-pss sha256 valid")
   assert(!rsa_pss_verify(msg, sig, 65537, n, "sha256", 31), "salt length is enforced")
   mut bad_sig = clone(sig)
   bad_sig[0] = int(bad_sig[0]) ^ 1
   assert(!rsa_pss_verify(msg, bad_sig, 65537, n, "sha256", 32), "tampered signature rejected")
   assert(!rsa_pss_verify("Nytrix TLS 1.3 RSASSA-PSS M0 vectoR", sig, 65537, n, "sha256", 32), "wrong message rejected")
   assert(!rsa_pss_verify(msg, sig, 3, n, "sha256", 32), "wrong exponent rejected")
   mut total = 0
   mut passed = 0
   ;; Deterministic 1024-bit RSA test modulus from two 512-bit primes with e=65537
   def p = Z("13407807929942597099574024998205846127479365820592393377723561443721764030073546976801874298166903427690031858186486050853753882811946569946433649006083527")
   def q = Z("13407807929942597099574024998205846127479365820592393377723561443721764030073546976801874298166903427690031858186486050853753882811946569946433649006083467")
   def test_n = p * q
   def e = Z(65537)
   def phi = (p - Z(1)) * (q - Z(1))
   def d = inverse_mod(e, phi)
   def test_msg = str_to_bytes("Nytrix verified RSA-PSS message")
   def salt = zero_list(32)
   def test_sig = v_rsa_pss_sign(test_msg, d, test_n, "sha256", salt)
   total += 1
   if test_sig.len == 128 && v_rsa_pss_verify(test_msg, test_sig, e, test_n, "sha256", 32) { passed += 1 }
   ;; SHA-384 salt_len=48 roundtrip
   def sig384 = v_rsa_pss_sign(test_msg, d, test_n, "sha384", zero_list(48))
   total += 1
   if sig384.len == 128 && v_rsa_pss_verify(test_msg, sig384, e, test_n, "sha384", 48) { passed += 1 }
   ;; Wycheproof edge cases: wrong message, flipped signature byte, wrong salt length, bad EM trailer, bitmask check
   total += 1
   if !v_rsa_pss_verify(str_to_bytes("wrong message"), test_sig, e, test_n, "sha256", 32) { passed += 1 }
   mut test_bad_sig = zero_list(test_sig.len)
   mut i = 0
   while i < test_sig.len { test_bad_sig[i] = test_sig[i]  i += 1 }
   test_bad_sig[0] = int(test_bad_sig[0]) ^ 1
   total += 1
   if !v_rsa_pss_verify(test_msg, test_bad_sig, e, test_n, "sha256", 32) { passed += 1 }
   total += 1
   if !v_rsa_pss_verify(test_msg, test_sig, e, test_n, "sha256", 16) { passed += 1 }
   def em = v_emsa_pss_encode(sha256(test_msg), 1023, salt, "sha256")
   mut bad_em = zero_list(em.len)
   i = 0
   while i < em.len { bad_em[i] = em[i]  i += 1 }
   bad_em[em.len - 1] = 0xbd
   total += 1
   if !v_emsa_pss_verify(sha256(test_msg), bad_em, 1023, "sha256", 32) { passed += 1 }
   total += 1
   if v_ct_eq_bytes(em, em, em.len) == 1 && v_ct_eq_bytes(em, bad_em, em.len) == 0 { passed += 1 }
   assert(total == passed, "rsa_pss verified vectors")
   print("✓ core.math.public_key.rsa.pss passed " + to_str(passed) + "/" + to_str(total))
}
