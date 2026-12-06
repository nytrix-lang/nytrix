;; Pure Nytrix Verified HKDF-SHA256/SHA384 (RFC 5869 + TLS 1.3 Expand-Label).
module core.math.verified.hkdf(
   v_hkdf_extract, v_hkdf_expand, v_hkdf, v_hkdf_expand_label, v_hkdf_selftest
)

use core
use core.math.bin (bytes_to_hex, hex_to_bytes, str_to_bytes, zero_list)
use core.math.hash (sha256_hmac, sha384_hmac)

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

fn v_hkdf_selftest() dict {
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
   {"primitive": "hkdf", "total": total, "passed": passed, "ok": total == passed}
}

#main {
   def r = v_hkdf_selftest()
   assert(r.get("ok", false), "hkdf verified vectors")
   print("✓ core.math.verified.hkdf passed " + to_str(r.get("passed", 0)) + "/" + to_str(r.get("total", 0)))
}
