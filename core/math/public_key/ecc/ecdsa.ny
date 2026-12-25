;; Keywords: ecc ecdsa math crypto public-key
;; Elliptic-curve routines for ECDSA signing and nonce-reuse analysis.
;; Reference:
;; - https://www.secg.org/sec1-v2.pdf
;; - https://eprint.iacr.org/2019/023.pdf (HNP via lattice)
;; References:
;; - core.math.public_key.ecc
module core.math.public_key.ecc.ecdsa(ecdsa_nonce_reuse, ecdsa_recover_key_from_two_sigs, ecdsa_forge_with_known_k, ecdsa_partial_nonce_leak, ecdsa_sign, ecdsa_verify, ecdsa_private_key_from_nonce, ecdsa_nonce_from_private_key, ecdsa_hnp_parse_signature_hex, ecdsa_hnp_parse_line, ecdsa_hnp_sample_residual, ecdsa_hnp_lsb_sample, ecdsa_hnp_msb_sample, ecdsa_hnp_lsb_samples, ecdsa_hnp_msb_samples, ecdsa_hnp_lsb_line, ecdsa_hnp_msb_line, ecdsa_hnp_lsb_lines, ecdsa_hnp_msb_lines, ecdsa_hnp_residuals, ecdsa_hnp_residual_width, ecdsa_hnp_count_valid_samples, ecdsa_hnp_check_samples, ecdsa_hnp_check_lsb_lines, ecdsa_hnp_check_msb_lines, ecdsa_hnp_recover, ecdsa_recover_key_from_lsb_lines, ecdsa_recover_key_from_msb_lines, ecdsa_recover_key_from_nonce_lsb, ecdsa_recover_key_from_nonce_msb, ecdsa_parse_der_signature, ecdsa_sec1_decode_point, ecdsa_verify_der, ecdsa_verify_sec1,
   v_p256_params, v_ecdsa_p256_public_key, v_ecdsa_p256_encode_der, v_ecdsa_p256_sign_rfc6979, v_ecdsa_p256_verify, v_ecdsa_p256_verify_der
)

use core.math.hash (sha256_bytes, sha256_hmac)
use core.math.bin (bytes_to_hex, hex_to_bytes, str_to_bytes, zero_list)
use core.math.public_key.ecc.p256 (p256_sign_rfc6979)
use core.math.nt
use core.math.bin (bytes_to_long)
use core.math.public_key.ecc.ecc
use core.math.hnp.hnp as hnp
use core.str as str
use core.math.matrix as matrix

fn ecdsa_nonce_reuse(list sig1, list sig2, any msg1, any msg2, any curve_n) any {
   "Recover nonce k and private key d when two ECDSA signatures share the same k.
   sig1, sig2: [r, s] pairs. msg1, msg2: message hashes(integers).
   curve_n: curve order.
   Returns [k, d] or nil if r values differ or s-difference is zero."
   def r1, s1 = sig1[0], sig1[1]
   def r2, s2 = sig2[0], sig2[1]
   if r1 != r2 { return nil }
   def s_diff = ((s1 - s2) % curve_n + curve_n) % curve_n
   if s_diff == 0 { return nil }
   def k = ((((msg1 - msg2) % curve_n + curve_n) % curve_n) * inverse_mod(s_diff, curve_n)) % curve_n
   def r_inv = inverse_mod(r1, curve_n)
   def d = ((((s1 * k - msg1) % curve_n + curve_n) % curve_n) * r_inv) % curve_n
   [k, d]
}

fn ecdsa_recover_key_from_two_sigs(any r1, any s1, any m1, any r2, any s2, any m2, any curve_n) any {
   "Recover ECDSA private key d from two signatures with the same nonce k.
   r1,s1,m1: first(r,s,hash). r2,s2,m2: second(r,s,hash). curve_n: order.
   Returns [k, d] or nil."
   ecdsa_nonce_reuse([r1, s1], [r2, s2], m1, m2, curve_n)
}

fn ecdsa_forge_with_known_k(any m, any k, list G, any d, any a, any p, any curve_n) any {
   "Forge an ECDSA signature given the private key d and nonce k.
   m: message hash. k: nonce. G: base point [x,y]. d: private key.
   a, p: curve parameters. curve_n: curve order.
   Returns [r, s] or nil if r or s is zero."
   def R = ecc_scalar_mult(k, G, a, p)
   if R == nil { return nil }
   def nn = Z(curve_n)
   ;; Keep every operand a bigint: `%` on `any` values lowers to int modulo.
   def r = mod(Z(R[0]), nn)
   if r == Z(0) { return nil }
   def k_inv = inverse_mod(Z(k), nn)
   def t = mod(bigint_add(Z(m), bigint_mul(r, Z(d))), nn)
   def s = mod(bigint_mul(k_inv, t), nn)
   if s == Z(0) { return nil }
   [r, s]
}

fn ecdsa_sign(any m, any k, list G, any d, any a, any p, any curve_n) any {
   "VARIABLE-TIME math helper. Do not use for online signing or long-term keys.
   Compute ECDSA signature for message hash m with nonce k and private key d.
   Returns [r, s] or nil."
   ecdsa_forge_with_known_k(m, k, G, d, a, p, curve_n)
}

fn ecdsa_verify(any m, list sig, list G, any Q, any a, any p, any curve_n) bool {
   "Verify ECDSA signature [r,s] for message hash m.
   G: base point. Q: public key = d*G. a,p: curve params. curve_n: order.
   Returns true if valid, false otherwise."
   if sig.len != 2 || G.len != 2 || Q == nil || Q.len != 2 { return false }
   def pp = Z(p)
   if bigint_le(pp, Z(3)) { return false }
   def gx = Z(G[0])
   def gy = Z(G[1])
   def qx = Z(Q[0])
   def qy = Z(Q[1])
   if bigint_lt(gx, Z(0)) || bigint_ge(gx, pp) || bigint_lt(gy, Z(0)) || bigint_ge(gy, pp) ||
   bigint_lt(qx, Z(0)) || bigint_ge(qx, pp) || bigint_lt(qy, Z(0)) || bigint_ge(qy, pp) { return false }
   ;; The generic verifier receives a, p, and G but not b. Derive b from
   ;; the supplied generator, then reject malformed/off-curve public points.
   def b = mod(bigint_sub(bigint_sub(bigint_mul(gy, gy), bigint_mul(bigint_mul(gx, gx), gx)), bigint_mul(Z(a), gx)), pp)
   if !ecc_is_on_curve([gx, gy], Z(a), b, pp) || !ecc_is_on_curve([qx, qy], Z(a), b, pp) { return false }
   def rr = Z(sig[0])
   def ss = Z(sig[1])
   def nn = Z(curve_n)
   if rr <= Z(0) || rr >= nn { return false }
   if ss <= Z(0) || ss >= nn { return false }
   def s_inv = inverse_mod(ss, nn)
   def u1 = mod(bigint_mul(Z(m), s_inv), nn)
   def u2 = mod(bigint_mul(rr, s_inv), nn)
   def P1 = ecc_scalar_mult(u1, G, a, p)
   def P2 = ecc_scalar_mult(u2, Q, a, p)
   def R = ecc_point_add(P1, P2, a, p)
   if R == nil { return false }
   mod(Z(R[0]), nn) == rr
}

fn ecdsa_private_key_from_nonce(list sig, any msg, any curve_n, any nonce) any {
   "Recover an ECDSA private key from one signature when the exact nonce is known."
   def rs = _ecdsa_sig_rs(sig, curve_n)
   if rs == nil { return nil }
   def r, s = rs[0], rs[1]
   ((s * nonce - msg) % curve_n + curve_n) % curve_n * inverse_mod(r, curve_n) % curve_n
}

fn ecdsa_nonce_from_private_key(list sig, any msg, any curve_n, any priv) any {
   "Recover the ECDSA nonce used by a signature when the private key is known."
   def rs = _ecdsa_sig_rs(sig, curve_n)
   if rs == nil { return nil }
   def r, s = rs[0], rs[1]
   ((msg + r * priv) % curve_n + curve_n) % curve_n * inverse_mod(s, curve_n) % curve_n
}

fn _ecdsa_pos_mod(any x, any n) any { ((Z(x) % n) + n) % n }

fn _ecdsa_sig_rs(list sig, any curve_n) any {
   def r, s = _ecdsa_pos_mod(sig[0], curve_n), _ecdsa_pos_mod(sig[1], curve_n)
   (r == 0 || s == 0) ? nil : [r, s]
}

fn _ecdsa_hex_clean(str hex) str {
   mut h = str.strip(hex)
   if str.startswith(h, "0x") || str.startswith(h, "0X") { h = slice(h, 2, h.len) }
   h
}

fn _ecdsa_hex_to_z(str hex) any { _ecdsa_hex_clean(hex).hex_bigint }

fn ecdsa_hnp_parse_signature_hex(str signature_hex, any baselen=nil) any {
   "Parse a concatenated ECDSA r||s hex signature into [r,s].
   `baselen` is the byte length of r and s ; nil splits the hex string in half."
   def h = _ecdsa_hex_clean(signature_hex)
   mut half = 0
   if baselen == nil {
      if h.len % 2 != 0 { return nil }
      half = h.len / 2
   } else {
      half = int(baselen) * 2
      if h.len < half * 2 { return nil }
   }
   [_ecdsa_hex_to_z(slice(h, 0, half)), _ecdsa_hex_to_z(slice(h, half, half * 2))]
}

fn ecdsa_hnp_parse_line(str line, any baselen=nil) any {
   "Parse a compact HNP signature line: '<hash_hex> <r||s hex>'. Returns [hash, [r,s]]."
   def parts = str.split(str.strip(line), " ")
   if parts.len < 2 { return nil }
   def sig = ecdsa_hnp_parse_signature_hex(parts[1], baselen)
   if sig == nil { return nil }
   [_ecdsa_hex_to_z(parts[0]), sig]
}

fn ecdsa_hnp_sample_residual(list sample, any priv, any curve_n) any {
   "Return t*priv-a modulo curve_n for an ECDSA-derived HNP sample."
   ((Z(sample[0]) * Z(priv) - Z(sample[1])) % curve_n + curve_n) % curve_n
}

fn ecdsa_hnp_residuals(list samples, any priv, any curve_n) list {
   "Return all HNP residuals t*priv-a modulo curve_n for a sample list."
   mut out = []
   mut i = 0
   while i < samples.len {
      out = out.append(ecdsa_hnp_sample_residual(samples[i], priv, curve_n))
      i += 1
   }
   out
}

fn ecdsa_hnp_residual_width(any curve_n, any leaked_bits) any {
   "Return the positive residual width q / 2^leaked_bits, rounded up."
   def denom = Z(1) << int(leaked_bits)
   (Z(curve_n) + denom - Z(1)) / denom
}

fn ecdsa_hnp_count_valid_samples(list samples, any priv, any curve_n, any leaked_bits) int {
   "Count samples whose residual is inside the nonce-leak interval."
   def width = ecdsa_hnp_residual_width(curve_n, leaked_bits)
   mut ok = 0
   mut i = 0
   while i < samples.len {
      def r = ecdsa_hnp_sample_residual(samples[i], priv, curve_n)
      if r >= 0 && r < width { ok += 1 }
      i += 1
   }
   ok
}

fn ecdsa_hnp_check_samples(list samples, any priv, any curve_n, any leaked_bits, int max_errors=0) bool {
   "Validate ECDSA HNP samples against a candidate private key and leakage width."
   def valid = ecdsa_hnp_count_valid_samples(samples, priv, curve_n, leaked_bits)
   samples.len - valid <= int(max_errors)
}

fn ecdsa_hnp_lsb_sample(list sig, any msg, any leaked_lsb, any leaked_bits, any curve_n) any {
   "Convert one ECDSA signature with leaked nonce LSBs into an HNP [t,a] sample.
   The resulting relation is t*d - a = (k - leaked_lsb) / 2^leaked_bits(mod n)."
   def rs = _ecdsa_sig_rs(sig, curve_n)
   if rs == nil { return nil }
   def r, s = rs[0], rs[1]
   def scale = inverse_mod(Z(1) << int(leaked_bits), curve_n)
   def s_inv = inverse_mod(s, curve_n)
   def t = scale * s_inv % curve_n * r % curve_n
   def a = scale * ((Z(leaked_lsb) - s_inv * Z(msg)) % curve_n) % curve_n
   [t, a]
}

fn ecdsa_hnp_msb_sample(list sig, any msg, any leaked_msb, any leaked_bits, any curve_n, any nonce_bits=nil) any {
   "Convert one ECDSA signature with leaked nonce MSBs into an HNP [t,a] sample.
   `nonce_bits` defaults to bit_length(n-1)."
   def rs = _ecdsa_sig_rs(sig, curve_n)
   if rs == nil { return nil }
   def r, s = rs[0], rs[1]
   def bits = nonce_bits == nil ? bit_length(curve_n - Z(1)) : int(nonce_bits)
   def shift = bits - int(leaked_bits)
   if shift < 0 { return nil }
   def s_inv = inverse_mod(s, curve_n)
   def t = s_inv * r % curve_n
   def a = (Z(leaked_msb) * (Z(1) << shift) - s_inv * Z(msg)) % curve_n
   [t, a]
}

fn _ecdsa_hnp_sample(list sig, any msg, any leak, any leaked_bits, any curve_n, str mode, any nonce_bits=nil) any {
   if mode == "msb" { return ecdsa_hnp_msb_sample(sig, msg, leak, leaked_bits, curve_n, nonce_bits) }
   ecdsa_hnp_lsb_sample(sig, msg, leak, leaked_bits, curve_n)
}

fn _ecdsa_hnp_line(str line, any leak, any leaked_bits, any curve_n, any baselen, str mode, any nonce_bits=nil) any {
   def parsed = ecdsa_hnp_parse_line(line, baselen)
   parsed == nil ? nil : _ecdsa_hnp_sample(parsed[1], parsed[0], leak, leaked_bits, curve_n, mode, nonce_bits)
}

fn _ecdsa_hnp_samples(list sigs, list msgs, list leaks, any leaked_bits, any curve_n, str mode, any nonce_bits=nil) any {
   mut out = []
   mut i = 0
   while i < sigs.len && i < msgs.len && i < leaks.len {
      def sample = _ecdsa_hnp_sample(sigs[i], msgs[i], leaks[i], leaked_bits, curve_n, mode, nonce_bits)
      if sample == nil { return nil }
      out = out.append(sample)
      i += 1
   }
   out
}

fn _ecdsa_hnp_lines(list lines, list leaks, any leaked_bits, any curve_n, any baselen, str mode, any nonce_bits=nil) any {
   mut out = []
   mut i = 0
   while i < lines.len && i < leaks.len {
      def sample = _ecdsa_hnp_line(lines[i], leaks[i], leaked_bits, curve_n, baselen, mode, nonce_bits)
      if sample == nil { return nil }
      out = out.append(sample)
      i += 1
   }
   out
}

fn ecdsa_hnp_lsb_line(str line, any leaked_lsb, any leaked_bits, any curve_n, any baselen=nil) any {
   "Convert one '<hash_hex> <r||s hex>' line plus leaked nonce LSBs into an HNP sample."
   _ecdsa_hnp_line(line, leaked_lsb, leaked_bits, curve_n, baselen, "lsb")
}

fn ecdsa_hnp_msb_line(str line, any leaked_msb, any leaked_bits, any curve_n, any baselen=nil, any nonce_bits=nil) any {
   "Convert one '<hash_hex> <r||s hex>' line plus leaked nonce MSBs into an HNP sample."
   _ecdsa_hnp_line(line, leaked_msb, leaked_bits, curve_n, baselen, "msb", nonce_bits)
}

fn ecdsa_hnp_lsb_samples(list sigs, list msgs, list leaked_lsbs, any leaked_bits, any curve_n) any {
   "Convert lists of ECDSA signatures, hashes, and nonce LSB leaks into HNP samples."
   _ecdsa_hnp_samples(sigs, msgs, leaked_lsbs, leaked_bits, curve_n, "lsb")
}

fn ecdsa_hnp_lsb_lines(list lines, list leaked_lsbs, any leaked_bits, any curve_n, any baselen=nil) any {
   "Convert compact signature lines and LSB leaks into HNP samples."
   _ecdsa_hnp_lines(lines, leaked_lsbs, leaked_bits, curve_n, baselen, "lsb")
}

fn ecdsa_hnp_msb_lines(list lines, list leaked_msbs, any leaked_bits, any curve_n, any baselen=nil, any nonce_bits=nil) any {
   "Convert compact signature lines and MSB leaks into HNP samples."
   _ecdsa_hnp_lines(lines, leaked_msbs, leaked_bits, curve_n, baselen, "msb", nonce_bits)
}

fn ecdsa_hnp_check_lsb_lines(list lines, list leaked_lsbs, any leaked_bits, any curve_n, any priv, any baselen=nil, int max_errors=0) bool {
   "Parse and validate compact LSB line/leak datasets for a candidate key."
   def samples = ecdsa_hnp_lsb_lines(lines, leaked_lsbs, leaked_bits, curve_n, baselen)
   if samples == nil { return false }
   ecdsa_hnp_check_samples(samples, priv, curve_n, leaked_bits, max_errors)
}

fn ecdsa_hnp_check_msb_lines(list lines, list leaked_msbs, any leaked_bits, any curve_n, any priv, any baselen=nil, any nonce_bits=nil, int max_errors=0) bool {
   "Parse and validate compact MSB line/leak datasets for a candidate key."
   def samples = ecdsa_hnp_msb_lines(lines, leaked_msbs, leaked_bits, curve_n, baselen, nonce_bits)
   if samples == nil { return false }
   ecdsa_hnp_check_samples(samples, priv, curve_n, leaked_bits, max_errors)
}

fn ecdsa_hnp_msb_samples(list sigs, list msgs, list leaked_msbs, any leaked_bits, any curve_n, any nonce_bits=nil) any {
   "Convert lists of ECDSA signatures, hashes, and nonce MSB leaks into HNP samples."
   _ecdsa_hnp_samples(sigs, msgs, leaked_msbs, leaked_bits, curve_n, "msb", nonce_bits)
}

fn _ecdsa_hnp_fail(str reason, str mode, int sample_count=0) dict {
   mut out = dict(8)
   out = out.set("ok", false)
   out = out.set("key", nil)
   out = out.set("alpha", nil)
   out = out.set("reason", reason)
   out = out.set("mode", mode)
   out = out.set("samples", sample_count)
   out
}

fn ecdsa_hnp_recover(list samples, any curve_n, any leaked_bits, any opts=nil) any {
   "Recover an ECDSA private key from already-built HNP [t,a] samples.
   Returns the HNP result dict ; recovered key is available as `key`."
   if samples == nil { return _ecdsa_hnp_fail("invalid samples", "samples") }
   def res = hnp.hnp_recover(samples, curve_n, leaked_bits, opts)
   is_dict(res) ? res.set("mode", "samples") : _ecdsa_hnp_fail("hnp recovery failed", "samples", samples.len)
}

fn ecdsa_recover_key_from_lsb_lines(list lines, list leaked_lsbs, any leaked_bits, any curve_n, any baselen=nil, any opts=nil) any {
   "Recover an ECDSA private key from '<hash_hex> <r||s hex>' lines and nonce LSB leaks."
   def samples = ecdsa_hnp_lsb_lines(lines, leaked_lsbs, leaked_bits, curve_n, baselen)
   if samples == nil { return _ecdsa_hnp_fail("invalid lsb dataset", "lsb") }
   def res = hnp.hnp_recover(samples, curve_n, leaked_bits, opts)
   is_dict(res) ? res.set("mode", "lsb") : _ecdsa_hnp_fail("hnp recovery failed", "lsb", samples.len)
}

fn ecdsa_recover_key_from_msb_lines(list lines, list leaked_msbs, any leaked_bits, any curve_n, any baselen=nil, any nonce_bits=nil, any opts=nil) any {
   "Recover an ECDSA private key from '<hash_hex> <r||s hex>' lines and nonce MSB leaks."
   def samples = ecdsa_hnp_msb_lines(lines, leaked_msbs, leaked_bits, curve_n, baselen, nonce_bits)
   if samples == nil { return _ecdsa_hnp_fail("invalid msb dataset", "msb") }
   def res = hnp.hnp_recover(samples, curve_n, leaked_bits, opts)
   is_dict(res) ? res.set("mode", "msb") : _ecdsa_hnp_fail("hnp recovery failed", "msb", samples.len)
}

fn ecdsa_partial_nonce_leak(list sig, any msg, any curve_n, any k_high_bits, int unknown_bits) any {
   "Recover ECDSA private key d when high bits of nonce k are known.
   Searches 2^unknown_bits candidates. Practical when unknown_bits < 16.
   sig: [r,s]. msg: hash. k_high_bits: known high portion. unknown_bits: missing bits.
   Returns d or nil."
   def r, s = sig[0], sig[1]
   def k_base = k_high_bits << unknown_bits
   def r_inv = inverse_mod(r, curve_n)
   def limit = 1 << unknown_bits
   mut lo = 0
   while lo < limit {
      def k, d = k_base + lo, ((s * k - msg) % curve_n + curve_n) % curve_n * r_inv % curve_n
      def k_check = (msg + r * d) % curve_n * inverse_mod(s, curve_n) % curve_n
      if k_check == k { return d }
      lo += 1
   }
   nil
}

fn _ecdsa_key_matches_public(any d, any G, any Q, any a, any p) bool {
   if G == nil || Q == nil || a == nil || p == nil { return true }
   ecc_scalar_mult(d, G, a, p) == Q
}

fn ecdsa_recover_key_from_nonce_lsb(list sig, any msg, any n, any leak, any bits, any hi_bits, any G=nil, any Q=nil, any a=nil, any p=nil) any {
   "Brute-force a private key when nonce LSBs are known and few high bits are unknown.
   Provide G/Q/a/p to reject false keys against the public key."
   def low_mask = Z(1) << int(bits)
   def limit = Z(1) << int(hi_bits)
   mut hi = Z(0)
   while hi < limit {
      def k = hi * low_mask + Z(leak)
      if k > 0 && k < n {
         def d = ecdsa_private_key_from_nonce(sig, msg, n, k)
         if d != nil && _ecdsa_key_matches_public(d, G, Q, a, p) { return d }
      }
      hi += Z(1)
   }
   nil
}

fn ecdsa_recover_key_from_nonce_msb(list sig, any msg, any n, any leak, any bits, any lo_bits, any G=nil, any Q=nil, any a=nil, any p=nil) any {
   "Brute-force a private key when nonce MSBs are known and few low bits are unknown.
   Provide G/Q/a/p to reject false keys against the public key."
   def low_limit = Z(1) << int(lo_bits)
   def high = Z(leak) << int(lo_bits)
   mut lo = Z(0)
   while lo < low_limit {
      def k = high + lo
      if k > 0 && k < n {
         def d = ecdsa_private_key_from_nonce(sig, msg, n, k)
         if d != nil && _ecdsa_key_matches_public(d, G, Q, a, p) { return d }
      }
      lo += Z(1)
   }
   nil
}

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
   "Native fixed-width RFC 6979 P-256/SHA-256 signer."
   if msg_hash32.len != 32 { return {"ok": false, "der": []} }
   mut private_bytes=[]
   if is_list(priv_scalar) {
      if priv_scalar.len != 32 { return {"ok": false, "der": []} }
      mut i=0
      while i<32 {
         def byte=int(priv_scalar[i])
         if byte<0 || byte>255 { return {"ok": false, "der": []} }
         private_bytes=private_bytes.append(byte)
         i+=1
      }
   } else {
      ;; Preserve the legacy bigint input form. Callers handling private keys
      ;; should pass the fixed-width byte list to avoid this public adapter.
      def d=_to_scalar_z(priv_scalar)
      def n=Z(v_p256_params().get("n"))
      if bigint_le(d,Z(0)) || bigint_ge(d,n) { return {"ok": false, "der": []} }
      private_bytes=_z_to_be32(d)
   }
   def signed=p256_sign_rfc6979(private_bytes,msg_hash32)
   if !signed.get("ok",false) { return {"ok": false, "der": []} }
   {"ok": true,"r":_be_to_z(signed.get("r",[])),"s":_be_to_z(signed.get("s",[])),
      "der":signed.get("der",[])}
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

;; DER / SEC1 wire glue for TLS 1.3 and X.509.
;; References:
;; - RFC 3279 §2.2.3 (ECDSA-Sig-Value ::= SEQUENCE { r INTEGER, s INTEGER })
;; - RFC 5480 §2.2 (ECPoint ::= octet string, 0x04 or 0x02/0x03 prefixes)
;; - SEC1 v2 §4.1 (DER), §2.3.3/§2.3.4 (uncompressed/compressed points)
fn _ec_u8_at(any x, int i) int {
   ;; load8() truncates list<int> past a short inline window; index directly.
   if is_list(x) { return int(x[i]) & 255 }
   load8(x, i) & 255
}

fn _ec_as_u8(any x) list {
   mut out = []
   if is_list(x) || is_bytes(x) || is_str(x) {
      out = list(x.len)
      mut i = 0
      while i < x.len {
         out[i] = _ec_u8_at(x, i)
         i += 1
      }
   }
   out
}

fn _ec_be_z(list b, int from, int to) bigint {
   if from<0||to<from||to>b.len { return Z(0) }
   def count=to-from
   mut octets=list(count)
   mut i=0
   while i<count {
      octets[i]=int(b[from+i])&255
      i+=1
   }
   bytes_to_long(octets)
}

fn _ec_hash_z(any h) bigint {
   ;; ECDSA consumes the hash as a big-endian integer; also accept raw bytes.
   if is_list(h) || is_bytes(h) || is_str(h) {
      def b = _ec_as_u8(h)
      return _ec_be_z(b, 0, b.len)
   }
   Z(h)
}

fn _ec_curve(str name) any {
   if name == "p256" { return ecc_curve_p256() }
   if name == "p384" { return ecc_curve_p384() }
   if name == "p521" { return ecc_curve_p521() }
   nil
}

fn _der_len(any d, int pos, int end) any {
   "Strict DER length: short form, or 1-4 byte long form with no leading zero."
   if pos >= end { return nil }
   def b0 = _ec_u8_at(d, pos)
   if b0 < 128 { return [b0, pos + 1] }
   def n = b0 & 127
   if n == 0 || n > 4 { return nil }
   if pos + 1 + n > end { return nil }
   if _ec_u8_at(d, pos + 1) == 0 { return nil }
   mut v = 0
   mut i = 0
   while i < n {
      v = v * 256 + _ec_u8_at(d, pos + 1 + i)
      i += 1
   }
   if v < 128 { return nil }
   [v, pos + 1 + n]
}

fn _der_int_at(any d, int pos, int end) any {
   "Strict DER INTEGER: tag 02, positive, minimally encoded. Returns [value,next]."
   if pos >= end { return nil }
   if _ec_u8_at(d, pos) != 0x02 { return nil }
   def lh = _der_len(d, pos + 1, end)
   if lh == nil { return nil }
   def ilen = int(lh[0])
   def start = int(lh[1])
   if ilen == 0 || start + ilen > end { return nil }
   def first = _ec_u8_at(d, start)
   if first >= 128 { return nil }
   if ilen > 1 && first == 0 && _ec_u8_at(d, start + 1) < 128 { return nil }
   mut v = Z(0)
   mut i = 0
   while i < ilen {
      v = bigint_add(bigint_lshift(v, 8), Z(_ec_u8_at(d, start + i)))
      i += 1
   }
   [v, start + ilen]
}

fn ecdsa_parse_der_signature(any der) list<bigint> {
   "Parse a bounded DER ECDSA signature; returns [r,s] or [] when malformed."
   if !(is_list(der) || is_bytes(der) || is_str(der)) || der.len<8 || der.len>141 { return [] }
   def b = _ec_as_u8(der)
   def total = b.len
   if (int(b[0]) & 255) != 0x30 { return [] }
   def lh = _der_len(b, 1, total)
   if lh == nil { return [] }
   if int(lh[1]) + int(lh[0]) != total { return [] }
   def endp = total
   def ri = _der_int_at(b, int(lh[1]), endp)
   if ri == nil { return [] }
   def si = _der_int_at(b, int(ri[1]), endp)
   if si == nil { return [] }
   if int(si[1]) != endp { return [] }
   def r = Z(ri[0])
   def s = Z(si[0])
   if r <= Z(0) || s <= Z(0) { return [] }
   [r, s]
}

fn ecdsa_sec1_decode_point(any enc, str curve="p256") list<bigint> {
   "Decode a bounded SEC1 point; returns [x,y] or [] on failure."
   if !(is_list(enc) || is_bytes(enc) || is_str(enc)) { return [] }
   def prm = _ec_curve(curve)
   if prm == nil || enc.len<1 { return [] }
   def p = prm[0]
   def a = prm[1]
   def bc = prm[2]
   def size = (bigint_bit_length(p) + 7) / 8
   if enc.len!=1+size && enc.len!=1+2*size { return [] }
   def b = _ec_as_u8(enc)
   def pre = int(b[0]) & 255
   if pre == 0x04 {
      if b.len != 1 + 2 * size { return [] }
      def x = _ec_be_z(b, 1, 1 + size)
      def y = _ec_be_z(b, 1 + size, 1 + 2 * size)
      if x >= p || y >= p { return [] }
      if !ecc_is_on_curve([x, y], a, bc, p) { return [] }
      return [x, y]
   }
   if pre == 0x02 || pre == 0x03 {
      if b.len != 1 + size { return [] }
      def x = _ec_be_z(b, 1, 1 + size)
      if x >= p { return [] }
      def rhs = mod_add(mod_add(bigint_pow(x, Z(3)), mod_mul(a, x, p), p), bc, p)
      def y0 = tonelli_shanks(rhs, p)
      if y0 == nil || bigint_lt(y0, Z(0)) { return [] }
      def y = mod(y0, p)
      mut out_y = y
      if bigint_to_int(bigint_and(y, Z(1))) != (pre & 1) {
         out_y = mod_sub(0, y, p)
      }
      if out_y == Z(0) && (pre & 1) == 1 { return [] }
      return [x, out_y]
   }
   []
}

fn ecdsa_verify_der(any msg_hash, any der_sig, any point, str curve="p256") bool {
   "Verify a DER ECDSA signature against an affine public key point."
   def prm = _ec_curve(curve)
   if prm == nil || point == nil { return false }
   if point.len < 2 { return false }
   def rs = ecdsa_parse_der_signature(der_sig)
   if rs.len != 2 { return false }
   def h = _ec_hash_z(msg_hash)
   ecdsa_verify(h, [Z(rs[0]), Z(rs[1])], prm[3], [Z(point[0]), Z(point[1])], prm[1], prm[0], prm[4])
}

fn ecdsa_verify_sec1(any msg_hash, any der_sig, any sec1_point, str curve="p256") bool {
   "Decode a SEC1 ECPoint then verify a DER ECDSA signature against it."
   def P = ecdsa_sec1_decode_point(sec1_point, curve)
   if P.len != 2 { return false }
   ecdsa_verify_der(msg_hash, der_sig, P, curve)
}

#main {
   def curve = ecc_curve_p256()
   def ecc_p256_p = curve[0]
   def ecc_p256_a = curve[1]
   def ecc_p256_b = curve[2]
   def ecc_p256_G = curve[3]
   def ecc_p256_n = curve[4]
   def ecc_p256_gx = ecc_p256_G[0]
   def ecc_p256_gy = ecc_p256_G[1]
   def h = Z(12345)
   def d = Z(67890)
   def k = Z(98765)
   def sig = ecdsa_sign(h, k, ecc_p256_G, d, ecc_p256_a, ecc_p256_p, ecc_p256_n)
   assert(sig != nil, "ecdsa sign returns sig")
   def Q = ecc_scalar_mult(d, ecc_p256_G, ecc_p256_a, ecc_p256_p)
   assert(ecdsa_verify(h, sig, ecc_p256_G, Q, ecc_p256_a, ecc_p256_p, ecc_p256_n), "ecdsa verify passes")
   assert(!ecdsa_verify(h, [], ecc_p256_G, Q, ecc_p256_a, ecc_p256_p, ecc_p256_n), "ecdsa rejects short signature")
   assert(!ecdsa_verify(h, sig, ecc_p256_G, [Z(1), Z(1)], ecc_p256_a, ecc_p256_p, ecc_p256_n), "ecdsa rejects off-curve public key")
   def pk = ecdsa_private_key_from_nonce(sig, h, ecc_p256_n, k)
   assert(pk == d, "ecdsa private key from nonce")
   def parsed = ecdsa_hnp_parse_line("0xdeadbeef cafebabedeadbeef")
   assert(parsed != nil, "hnp parse line succeeds")
   assert(parsed[0] == Z(3735928559), "hnp parse line hash")
   assert(parsed[1][0] == Z(3405691582), "hnp parse line r")
   assert(parsed[1][1] == Z(3735928559), "hnp parse line s")
   def leaked_bits = 8
   def leaked_lsb = k % (Z(1) << leaked_bits)
   def sample = ecdsa_hnp_lsb_sample(sig, h, leaked_lsb, leaked_bits, ecc_p256_n)
   assert(sample != nil, "hnp lsb sample built")
   def residual = ecdsa_hnp_sample_residual(sample, d, ecc_p256_n)
   def expected_residual = ((k - leaked_lsb) * inverse_mod(Z(1) << leaked_bits, ecc_p256_n)) % ecc_p256_n
   assert(residual == ((expected_residual % ecc_p256_n) + ecc_p256_n) % ecc_p256_n, "hnp residual matches expected relation")
   assert(ecdsa_hnp_check_samples([sample], d, ecc_p256_n, leaked_bits) == true, "hnp check samples")
   def samples = ecdsa_hnp_lsb_samples([sig], [h], [leaked_lsb], leaked_bits, ecc_p256_n)
   assert(samples.len == 1, "hnp lsb samples count")
   assert(samples[0] == sample, "hnp lsb samples matches single sample")
   def h3 = Z(54321)
   def sig3 = ecdsa_sign(h3, k, ecc_p256_G, d, ecc_p256_a, ecc_p256_p, ecc_p256_n)
   def reused = ecdsa_nonce_reuse(sig, sig3, h, h3, ecc_p256_n)
   assert(reused != nil, "nonce reuse detection")
   assert(reused[0] == k, "nonce reuse recovers k")
   assert(reused[1] == d, "nonce reuse recovers d")
   def k2 = Z(123456)
   def sig2 = ecdsa_sign(h, k2, ecc_p256_G, d, ecc_p256_a, ecc_p256_p, ecc_p256_n)
   assert(sig2 != nil, "second ecdsa sign")
   def recovered = ecdsa_recover_key_from_two_sigs(sig[0], sig[1], h, sig2[0], sig2[1], h, ecc_p256_n)
   assert(recovered == nil, "nonce reuse with distinct ks returns nil")
   assert(ecdsa_forge_with_known_k(h, k, ecc_p256_G, d, ecc_p256_a, ecc_p256_p, ecc_p256_n) == sig, "forge with known k reproduces signature")
   mut total = 0
   mut passed = 0
   def sk = hex_to_bytes("c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721")
   def pub = v_ecdsa_p256_public_key(sk)
   total += 1
   if pub.len == 65 && int(pub[0]) == 0x04 { passed += 1 }
   def digest = sha256_bytes(str_to_bytes("sample"))
   def p256_sig = v_ecdsa_p256_sign_rfc6979(sk, digest)
   total += 1
   if p256_sig.get("ok", false) && v_ecdsa_p256_verify_der(digest, p256_sig.get("der", []), pub) { passed += 1 }
   ;; Deterministic RFC 6979 check (twice yields identical DER)
   def p256_sig2 = v_ecdsa_p256_sign_rfc6979(sk, digest)
   total += 1
   if bytes_to_hex(p256_sig.get("der", [])) == bytes_to_hex(p256_sig2.get("der", [])) { passed += 1 }
   ;; Compressed SEC1 point decode + verify
   mut comp = zero_list(33)
   comp[0] = ((int(pub[64]) & 1) == 1) ? 0x03 : 0x02
   mut i = 0
   while i < 32 { comp[1 + i] = pub[1 + i]  i += 1 }
   total += 1
   if v_ecdsa_p256_verify_der(digest, p256_sig.get("der", []), comp) { passed += 1 }
   ;; Wycheproof edge cases: tampered message, tampered DER signature, r=0, s=n, bad SEC1 point
   def bad_digest = sha256_bytes(str_to_bytes("tampered"))
   total += 1
   if !v_ecdsa_p256_verify_der(bad_digest, p256_sig.get("der", []), pub) { passed += 1 }
   mut bad_der = p256_sig.get("der", [])
   bad_der[bad_der.len - 1] = int(bad_der[bad_der.len - 1]) ^ 1
   total += 1
   if !v_ecdsa_p256_verify_der(digest, bad_der, pub) { passed += 1 }
   total += 1
   if !v_ecdsa_p256_verify(digest, Z(0), p256_sig.get("s"), pub) { passed += 1 }
   total += 1
   if !v_ecdsa_p256_verify(digest, p256_sig.get("r"), v_p256_params().get("n"), pub) { passed += 1 }
   mut off_curve = pub
   off_curve[64] = int(off_curve[64]) ^ 1
   total += 1
   if !v_ecdsa_p256_verify_der(digest, p256_sig.get("der", []), off_curve) { passed += 1 }
   assert(total == passed, "ecdsa_p256 verified vectors")
   print("✓ core.math.public_key.ecc.ecdsa passed " + to_str(passed) + "/" + to_str(total))
}
