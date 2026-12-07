;; Keywords: hash hkdf tls13 math crypto
;; HKDF (RFC 5869) and the TLS 1.3 HKDF-Expand-Label key schedule (RFC 8446 §7.1).
;; References:
;; - core.math.hash
;; - https://www.rfc-editor.org/rfc/rfc5869
;; - https://www.rfc-editor.org/rfc/rfc8446
;; - https://www.rfc-editor.org/rfc/rfc8448
module core.math.hash.hkdf(
   hkdf_hash_len, hkdf_extract, hkdf_expand, hkdf, hkdf_expand_label, tls13_derive_secret,
   hkdf_extract_sha256, hkdf_expand_sha256, hkdf_sha256,
   hkdf_expand_label_sha256, tls13_derive_secret_sha256,
   hkdf_extract_sha384, hkdf_expand_sha384, hkdf_sha384,
   hkdf_expand_label_sha384, tls13_derive_secret_sha384,
   v_hkdf_extract, v_hkdf_expand, v_hkdf, v_hkdf_expand_label
)

use core
use core.math.bin (bytes_to_hex, zero_list, hex_to_bytes, str_to_bytes)
use core.math.hash (sha256_hmac, sha384_hmac)
use core.math.hash

fn hkdf_hash_len(str alg) int {
   "Hash output length in bytes for the `sha256` and `sha384` suites."
   if alg == "sha384" { return 48 }
   32
}

fn _hkdf_hmac(str alg, list key, list data) list {
   if alg == "sha384" { return sha384_hmac(key, data) }
   sha256_hmac(key, data)
}

fn _hkdf_hash(str alg, list data) list {
   if alg == "sha384" { return sha384_bytes(data) }
   sha256(data)
}

fn _ascii_bytes(str s) list {
   mut out = list(s.len)
   mut i = 0
   while i < s.len {
      out[i] = load8(s, i)
      i += 1
   }
   out
}

fn hkdf_extract(str alg, list salt, list ikm) list {
   "HKDF-Extract(RFC 5869 §2.2). An empty salt means HashLen zero octets."
   def hlen = hkdf_hash_len(alg)
   mut actual_salt = salt
   if actual_salt.len == 0 { actual_salt = zero_list(hlen) }
   _hkdf_hmac(alg, actual_salt, ikm)
}

fn hkdf_expand(str alg, list prk, list info, int length) list {
   "HKDF-Expand(RFC 5869 §2.3). Returns [] when length > 255*HashLen."
   def hlen = hkdf_hash_len(alg)
   if length < 0 || length > 255 * hlen { return [] }
   mut out = list(length)
   mut t = []
   mut counter = 1
   mut written = 0
   while written < length {
      ;; T(n) = HMAC(PRK, T(n-1) | info | n). Build the input explicitly:
      ;; chained list concatenation inside a loop is not effect-safe here.
      mut data = list(t.len + info.len + 1)
      mut j = 0
      while j < t.len {
         data[j] = int(t.get(j, 0)) & 255
         j += 1
      }
      j = 0
      while j < info.len {
         data[t.len + j] = int(info.get(j, 0)) & 255
         j += 1
      }
      data[t.len + info.len] = counter & 255
      def block = _hkdf_hmac(alg, prk, data)
      mut i = 0
      while i < block.len && written < length {
         out[written] = int(block.get(i)) & 255
         written += 1
         i += 1
      }
      t = block
      counter += 1
   }
   out
}

fn hkdf(str alg, list salt, list ikm, list info, int length) list {
   "HKDF-Extract followed by HKDF-Expand(RFC 5869 §2)."
   hkdf_expand(alg, hkdf_extract(alg, salt, ikm), info, length)
}

fn hkdf_expand_label(str alg, list secret, str label, list context, int length) list {
   "HKDF-Expand-Label(RFC 8446 §7.1).
   HkdfLabel = uint16 length || uint8(6 + len(label)) || \"tls13 \" || label
   || uint8(len(context)) || context."
   if label.len > 249 || context.len > 255 || length < 0 || length > 65535 { return [] }
   mut info = list(2 + 1 + 6 + label.len + 1 + context.len)
   info[0] = (length >> 8) & 255
   info[1] = length & 255
   info[2] = 6 + label.len
   def prefix = _ascii_bytes("tls13 ")
   def label_bytes = _ascii_bytes(label)
   mut i=0
   while i<prefix.len {
      info[3+i]=prefix[i]
      i+=1
   }
   i=0
   while i<label_bytes.len {
      info[3+prefix.len+i]=label_bytes[i]
      i+=1
   }
   def context_pos=3+prefix.len+label_bytes.len
   info[context_pos]=context.len
   i=0
   while i<context.len {
      info[context_pos+1+i]=context[i]
      i+=1
   }
   hkdf_expand(alg, secret, info, length)
}

fn tls13_derive_secret(str alg, list secret, str label, list transcript_hash) list {
   "Derive-Secret(RFC 8446 §7.1): Expand-Label with HashLen output."
   hkdf_expand_label(alg, secret, label, transcript_hash, hkdf_hash_len(alg))
}

fn hkdf_extract_sha256(list salt, list ikm) list { hkdf_extract("sha256", salt, ikm) }

fn hkdf_expand_sha256(list prk, list info, int length) list { hkdf_expand("sha256", prk, info, length) }

fn hkdf_sha256(list salt, list ikm, list info, int length) list { hkdf("sha256", salt, ikm, info, length) }

fn hkdf_expand_label_sha256(list secret, str label, list context, int length) list {
   hkdf_expand_label("sha256", secret, label, context, length)
}

fn tls13_derive_secret_sha256(list secret, str label, list transcript_hash) list {
   tls13_derive_secret("sha256", secret, label, transcript_hash)
}

fn hkdf_extract_sha384(list salt, list ikm) list { hkdf_extract("sha384", salt, ikm) }

fn hkdf_expand_sha384(list prk, list info, int length) list { hkdf_expand("sha384", prk, info, length) }

fn hkdf_sha384(list salt, list ikm, list info, int length) list { hkdf("sha384", salt, ikm, info, length) }

fn hkdf_expand_label_sha384(list secret, str label, list context, int length) list {
   hkdf_expand_label("sha384", secret, label, context, length)
}

fn tls13_derive_secret_sha384(list secret, str label, list transcript_hash) list {
   tls13_derive_secret("sha384", secret, label, transcript_hash)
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

fn _hash_len(str alg) int {
   if alg == "sha384" { return 48 }
   if alg == "sha256" { return 32 }
   -1
}

fn _hmac(str alg, list<int> key, list<int> data) list<int> {
   if alg == "sha384" { return sha384_hmac(key, data) }
   sha256_hmac(key, data)
}

fn v_hkdf_extract(str alg, any salt, any ikm) list<int> {
   def hlen = _hash_len(alg)
   if hlen < 0 { return [] }
   def sb = _to_u8(salt)
   def real_salt = sb.len > 0 ? sb : zero_list(hlen)
   _hmac(alg, real_salt, _to_u8(ikm))
}

fn v_hkdf_expand(str alg, any prk, any info, int length) list<int> {
   def hlen = _hash_len(alg)
   if hlen < 0 || length < 0 || length > 255 * hlen { return [] }
   def prkb = _to_u8(prk)
   if prkb.len < hlen { return [] }
   if length == 0 { return [] }
   def infob = _to_u8(info)
   mut okm = []
   mut t = []
   mut counter = 1
   while okm.len < length {
      mut inp = zero_list(t.len + infob.len + 1)
      mut p = 0
      mut i = 0
      while i < t.len { inp[p] = int(t[i]) & 255  p += 1  i += 1 }
      i = 0
      while i < infob.len { inp[p] = infob[i]  p += 1  i += 1 }
      inp[p] = counter & 255
      t = _hmac(alg, prkb, inp)
      i = 0
      while i < t.len && okm.len < length {
         okm = okm.append(int(t[i]) & 255)
         i += 1
      }
      counter += 1
   }
   okm
}

fn v_hkdf(str alg, any salt, any ikm, any info, int length) dict {
   def hlen = _hash_len(alg)
   if hlen < 0 || length < 0 || length > 255 * hlen {
      return {"ok": false, "prk": [], "okm": []}
   }
   def prk = v_hkdf_extract(alg, salt, ikm)
   def okm = v_hkdf_expand(alg, prk, info, length)
   if length > 0 && okm.len != length {
      return {"ok": false, "prk": [], "okm": []}
   }
   {"ok": true, "prk": prk, "okm": okm}
}

fn v_hkdf_expand_label(str alg, any secret, str label, any context, int length) list<int> {
   def full = str_to_bytes("tls13 " + label)
   def ctx = _to_u8(context)
   if full.len > 255 || ctx.len > 255 || length < 0 || length > 65535 { return [] }
   mut info = zero_list(4 + full.len + ctx.len)
   info[0] = (length >> 8) & 255
   info[1] = length & 255
   info[2] = full.len & 255
   mut p = 3
   mut i = 0
   while i < full.len { info[p] = full[i]  p += 1  i += 1 }
   info[p] = ctx.len & 255
   p += 1
   i = 0
   while i < ctx.len { info[p] = ctx[i]  p += 1  i += 1 }
   v_hkdf_expand(alg, secret, info, length)
}

#main {
   ;; RFC 5869 A.1: SHA-256 basic.
   def ikm1 = "0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b".unhex
   def salt1 = "000102030405060708090a0b0c".unhex
   def info1 = "f0f1f2f3f4f5f6f7f8f9".unhex
   def prk1 = hkdf_extract_sha256(salt1, ikm1)
   assert(bytes_to_hex(prk1) == "077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5", "rfc5869 a.1 prk")
   def okm1 = hkdf_expand_sha256(prk1, info1, 42)
   assert(bytes_to_hex(okm1) == "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865", "rfc5869 a.1 okm")
   ;; RFC 5869 A.3: SHA-256, zero-length salt and info.
   def prk3 = hkdf_extract_sha256([], ikm1)
   assert(bytes_to_hex(prk3) == "19ef24a32c717b167f33a91d6f648bdf96596776afdb6377ac434c1c293ccb04", "rfc5869 a.3 prk")
   def okm3 = hkdf_expand_sha256(prk3, [], 42)
   assert(bytes_to_hex(okm3) == "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8", "rfc5869 a.3 okm")
   ;; RFC 5869 A.2: longer inputs/outputs.
   def ikm2 = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d4e4f".unhex
   def salt2 = "606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9fa0a1a2a3a4a5a6a7a8a9aaabacadaeaf".unhex
   def info2 = "b0b1b2b3b4b5b6b7b8b9babbbcbdbebfc0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff".unhex
   def prk2 = hkdf_extract_sha256(salt2, ikm2)
   assert(bytes_to_hex(prk2) == "06a6b88c5853361a06104c9ceb35b45cef760014904671014a193f40c15fc244", "rfc5869 a.2 prk")
   def okm2 = hkdf_expand_sha256(prk2, info2, 82)
   assert(bytes_to_hex(okm2) == "b11e398dc80327a1c8e7f78c596a49344f012eda2d4efad8a050cc4c19afa97c59045a99cac7827271cb41c65e590e09da3275600c2f09b8367793a9aca3db71cc30c58179ec3e87c14c01d5c1f3434f1d87", "rfc5869 a.2 okm")
   assert(hkdf_expand_sha256(prk2, info2, 255 * 32 + 1) == [], "hkdf length bound")
   ;; RFC 8448 §3 key schedule (TLS_AES_128_GCM_SHA256).
   def early = hkdf_extract_sha256([], zero_list(32))
   assert(bytes_to_hex(early) == "33ad0a1c607ec03b09e6cd9893680ce210adf300aa1f2660e1b22e10f170f92a", "rfc8448 early secret")
   def empty_hash = sha256([])
   def derived = hkdf_expand_label_sha256(early, "derived", empty_hash, 32)
   assert(bytes_to_hex(derived) == "6f2615a108c702c5678f54fc9dbab69716c076189c48250cebeac3576c3611ba", "rfc8448 derived")
   def hs_secret = hkdf_extract_sha256(derived, "8bd4054fb55b9d63fdfbacf9f04b9f0d35e6d63f537563efd46272900f89492d".unhex)
   assert(bytes_to_hex(hs_secret) == "1dc826e93606aa6fdc0aadc12f741b01046aa6b99f691ed221a9f0ca043fbeac", "rfc8448 handshake secret")
   def th = "860c06edc07858ee8e78f0e7428c58edd6b43f2ca3e6e95f02ed063cf0e1cad8".unhex
   def c_hs = tls13_derive_secret_sha256(hs_secret, "c hs traffic", th)
   assert(bytes_to_hex(c_hs) == "b3eddb126e067f35a780b3abf45e2d8f3b1a950738f52e9600746a0e27a55a21", "rfc8448 c hs traffic")
   def s_hs = tls13_derive_secret_sha256(hs_secret, "s hs traffic", th)
   assert(bytes_to_hex(s_hs) == "b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38", "rfc8448 s hs traffic")
   assert(bytes_to_hex(hkdf_expand_label_sha256(s_hs, "key", [], 16)) == "3fce516009c21727d0f2e4e86ee403bc", "rfc8448 handshake key")
   assert(bytes_to_hex(hkdf_expand_label_sha256(s_hs, "iv", [], 12)) == "5d313eb2671276ee13000b30", "rfc8448 handshake iv")
   assert(bytes_to_hex(hkdf_expand_label_sha256(s_hs, "finished", [], 32)) == "008d3b66f816ea559f96b537e885c31fc068bf492c652f01f288a1d8cdc19fc8", "rfc8448 finished key")
   def master_derived = hkdf_expand_label_sha256(hs_secret, "derived", empty_hash, 32)
   assert(bytes_to_hex(master_derived) == "43de77e0c77713859a944db9db2590b53190a65b3ee2e4f12dd7a0bb7ce254b4", "rfc8448 master derived")
   def master = hkdf_extract_sha256(master_derived, zero_list(32))
   assert(bytes_to_hex(master) == "18df06843d13a08bf2a449844c5f8a478001bc4d4c627984d5a41da8d0402919", "rfc8448 master secret")
   def app_hash = "9608102a0f1ccc6db6250b7b7e417b1a000eaada3daae4777a7686c9ff83df13".unhex
   assert(bytes_to_hex(tls13_derive_secret_sha256(master, "c ap traffic", app_hash)) == "9e40646ce79a7f9dc05af8889bce6552875afa0b06df0087f792ebb7c17504a5", "rfc8448 c ap traffic")
   assert(bytes_to_hex(tls13_derive_secret_sha256(master, "s ap traffic", app_hash)) == "a11af9f05531f856ad47116b45a950328204b4f44bfb6b3a4b4f1f3fcb631643", "rfc8448 s ap traffic")
   ;; SHA-384 must be correct before it can back HKDF-SHA384 (FIPS 180-4).
   assert(bytes_to_hex(sha384_bytes("")) == "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b", "sha384 empty")
   assert(bytes_to_hex(sha384_bytes("abc")) == "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7", "sha384 abc")
   ;; No RFC 5869 SHA-384 vector exists; these are cross-checked with Python
   ;; hashlib/hmac using the RFC 5869 A.1 and A.3 inputs.
   def prk384 = hkdf_extract_sha384(salt1, ikm1)
   assert(bytes_to_hex(prk384) == "704b39990779ce1dc548052c7dc39f303570dd13fb39f7acc564680bef80e8dec70ee9a7e1f3e293ef68eceb072a5ade", "hkdf sha384 a.1 prk")
   assert(bytes_to_hex(hkdf_expand_sha384(prk384, info1, 42)) == "9b5097a86038b805309076a44b3a9f38063e25b516dcbf369f394cfab43685f748b6457763e4f0204fc5", "hkdf sha384 a.1 okm")
   def prk384z = hkdf_extract_sha384([], ikm1)
   assert(bytes_to_hex(prk384z) == "10e40cf072a4c5626e43dd22c1cf727d4bb140975c9ad0cbc8e45b40068f8f0ba57cdb598af9dfa6963a96899af047e5", "hkdf sha384 a.3 prk")
   assert(bytes_to_hex(hkdf_expand_sha384(prk384z, [], 42)) == "c8c96e710f89b0d7990bca68bcdec8cf854062e54c73a7abc743fade9b242daacc1cea5670415b52849c", "hkdf sha384 a.3 okm")
   def early384 = hkdf_extract_sha384([], zero_list(48))
   assert(bytes_to_hex(early384) == "7ee8206f5570023e6dc7519eb1073bc4e791ad37b5c382aa10ba18e2357e716971f9362f2c2fe2a76bfd78dfec4ea9b5", "hkdf sha384 early")
   assert(bytes_to_hex(hkdf_expand_label_sha384(early384, "derived", sha384_bytes([]), 48)) == "1591dac5cbbf0330a4a84de9c753330e92d01f0a88214b4464972fd668049e93e52f2b16fad922fdc0584478428f282b", "hkdf sha384 derived")
   assert(bytes_to_hex(hkdf_expand_label_sha384(early384, "finished", [], 48)) == "67821fe38fe191a64add771cd551ebe7ca5d291ff5bdaca60c86428d6f7338948611d7b79a4e4cd7999abdf215b02a66", "hkdf sha384 finished")
   assert(hkdf_expand_label_sha256(early, "x", [], 0) == [], "zero-length expand label")
   print("✓ core.math.hash.hkdf self-test passed")

   if true {
   mut total = 0
      mut passed = 0
      ;; RFC 5869 Appendix A.1 (SHA-256)
      def r1 = v_hkdf(
         "sha256",
         hex_to_bytes("000102030405060708090a0b0c"),
         hex_to_bytes("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"),
         hex_to_bytes("f0f1f2f3f4f5f6f7f8f9"),
         42
      )
      total += 1
      if r1.get("ok", false) &&
      bytes_to_hex(r1.get("prk", [])) == "077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5" &&
      bytes_to_hex(r1.get("okm", [])) == "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865" {
         passed += 1
      }
      ;; RFC 5869 Appendix A.3 (SHA-256 zero salt & empty info)
      def r3 = v_hkdf(
         "sha256",
         [],
         hex_to_bytes("0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b"),
         [],
         42
      )
      total += 1
      if r3.get("ok", false) &&
      bytes_to_hex(r3.get("prk", [])) == "19ef24a32c717b167f33a91d6f648bdf96596776afdb6377ac434c1c293ccb04" &&
      bytes_to_hex(r3.get("okm", [])) == "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8" {
         passed += 1
      }
      ;; TLS 1.3 Derive-Secret / Expand-Label check (non-empty deterministic SHA-256)
      def lbl = v_hkdf_expand_label("sha256", hex_to_bytes("19ef24a32c717b167f33a91d6f648bdf96596776afdb6377ac434c1c293ccb04"), "key", [], 16)
      total += 1
      if lbl.len == 16 { passed += 1 }
      ;; Wycheproof edge cases: oversize L > 255*HashLen rejected, negative L rejected, unknown alg rejected
      total += 1
      if !v_hkdf("sha256", [], [1, 2, 3], [], 255 * 32 + 1).get("ok", false) { passed += 1 }
      total += 1
      if !v_hkdf("sha256", [], [1, 2, 3], [], -1).get("ok", false) { passed += 1 }
      total += 1
      if !v_hkdf("md5", [], [1, 2, 3], [], 16).get("ok", false) { passed += 1 }
      assert(total == passed, "hkdf verified vectors")
      print("✓ core.math.hash.hkdf passed " + to_str(passed) + "/" + to_str(total))
   }
}
