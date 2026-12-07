;; Keywords: ecc edwards math crypto public-key
;; Elliptic-curve routines for Edwards-curve arithmetic.
;; Complete addition formulas for Edwards: x^2 + y^2 = 1 + d*x^2*y^2
;; and Twisted Edwards: a*x^2 + y^2 = 1 + d*x^2*y^2
;; Reference:
;; - https://www.secg.org/sec1-v2.pdf
;; - https://www.rfc-editor.org/rfc/rfc8032
;; References:
;; - core.math.public_key.ecc
module core.math.public_key.ecc.edwards(edwards_point_add, edwards_scalar_mult, edwards_is_on_curve, twisted_edwards_add, twisted_edwards_scalar_mult, ed25519_verify, ed25519_point_decode, ed25519_is_on_curve,
   v_ed25519_public_key, v_ed25519_sign, v_ed25519_verify
)
use core.math.bin (bytes_to_hex, hex_to_bytes, str_to_bytes, zero_list)
use core.math.nt
use core.math.hash (sha512_bytes)
use core.math.public_key.ecc

fn edwards_is_on_curve(any x, any y, any d, any p) bool {
   "Check whether(x,y) lies on Edwards curve x^2 + y^2 = 1 + d*x^2*y^2 over F_p."
   def x2, y2 = (x * x) % p, (y * y) % p
   def lhs, rhs = (x2 + y2) % p, (1 + d * x2 % p * y2 % p) % p
   lhs == rhs
}

fn edwards_point_add(any P, any Q, any d, any p) any {
   "Add points P and Q on Edwards curve x^2 + y^2 = 1 + d*x^2*y^2 over F_p " +
   "using complete addition. Returns [x3,y3] or nil."
   if P == nil { return Q }
   if Q == nil { return P }
   def x1, y1 = P[0], P[1]
   def x2, y2 = Q[0], Q[1]
   def x1x2 = (x1 * x2) % p
   def y1y2 = (y1 * y2) % p
   def dx1x2y1y2 = (d * x1x2 % p * y1y2 % p) % p
   def den1 = (1 + dx1x2y1y2) % p
   mut den2 = (1 - dx1x2y1y2) % p
   if den2 < 0 { den2 = den2 + p }
   def den1_inv, den2_inv = inverse_mod(den1, p), inverse_mod(den2, p)
   mut x3, y3 = ((x1 * y2 + y1 * x2) % p * den1_inv) % p, ((y1 * y2 - x1 * x2) % p * den2_inv) % p
   if y3 < 0 { y3 = y3 + p }
   if x3 < 0 { x3 = x3 + p }
   [x3, y3]
}

fn edwards_scalar_mult(any k, any P, any d, any p) any {
   "Multiply Edwards point P by scalar k via double-and-add on x^2 + y^2 = 1 + d*x^2*y^2."
   if k == 0 { return nil }
   if P == nil { return nil }
   mut Q, R = nil, P
   mut kb = k
   while kb > 0 {
      if kb & 1 != 0 { Q = edwards_point_add(Q, R, d, p) }
      R = edwards_point_add(R, R, d, p)
      kb = kb >> 1
   }
   Q
}

fn twisted_edwards_add(any P, any Q, any a, any d, any p) any {
   "Add points P and Q on Twisted Edwards a*x^2 + y^2 = 1 + d*x^2*y^2 over F_p. " +
   "Returns [x3,y3] or nil."
   if P == nil { return Q }
   if Q == nil { return P }
   def x1, y1 = P[0], P[1]
   def x2, y2 = Q[0], Q[1]
   def x1x2 = (x1 * x2) % p
   def y1y2 = (y1 * y2) % p
   def dx1x2y1y2 = (d * x1x2 % p * y1y2 % p) % p
   def den1 = (1 + dx1x2y1y2) % p
   mut den2 = (1 - dx1x2y1y2) % p
   if den2 < 0 { den2 = den2 + p }
   def den1_inv, den2_inv = inverse_mod(den1, p), inverse_mod(den2, p)
   mut x3 = ((x1 * y2 + y1 * x2) % p * den1_inv) % p
   def a_x1x2 = (a * x1 * x2) % p
   mut y3 = ((y1 * y2 - a_x1x2) % p * den2_inv) % p
   if y3 < 0 { y3 = y3 + p }
   if x3 < 0 { x3 = x3 + p }
   [x3, y3]
}

fn twisted_edwards_scalar_mult(any k, any P, any a, any d, any p) any {
   "Multiply Twisted Edwards point P by scalar k via double-and-add on " +
   "a*x^2 + y^2 = 1 + d*x^2*y^2."
   if k == 0 { return nil }
   if P == nil { return nil }
   mut Q, R = nil, P
   mut kb = k
   while kb > 0 {
      if kb & 1 != 0 { Q = twisted_edwards_add(Q, R, a, d, p) }
      R = twisted_edwards_add(R, R, a, d, p)
      kb = kb >> 1
   }
   Q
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

#main {
   def d1, p1 = 123456789, 1000000007
   assert(edwards_is_on_curve(0, 1, d1, p1), "(0,1) on Edwards")
   assert(edwards_is_on_curve(1, 0, d1, p1), "(1,0) on Edwards")
   def P1, P2 = [0, 1], [1, 0]
   assert(edwards_point_add(P1, nil, d1, p1) == P1, "add identity")
   assert(edwards_point_add(P1, P2, d1, p1) == P2, "add identity exact")
   def Q1 = edwards_scalar_mult(1, P1, d1, p1)
   assert(Q1[0] == 0 && Q1[1] == 1, "scalar mult by 1")
   def Q2 = edwards_scalar_mult(2, P1, d1, p1)
   assert(Q2 == P1, "scalar mult 2 identity")
   assert(edwards_is_on_curve(Q2[0], Q2[1], d1, p1), "result on curve")
   def a2, d2, p2 = 2, 3, 1000000007
   def TE_P = [0, 1]
   def TE_Q1 = twisted_edwards_scalar_mult(1, TE_P, a2, d2, p2)
   assert(TE_Q1[0] == 0 && TE_Q1[1] == 1, "twisted mult 1")
   def TE_Q2 = twisted_edwards_scalar_mult(2, TE_P, a2, d2, p2)
   assert(TE_Q2 == TE_P, "twisted mult 2 identity")
   print("✓ core.math.public_key.ecc.edwards self-test passed")

   if true {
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
      assert(total == passed, "ed25519 verified vectors")
      print("✓ core.math.public_key.ecc.edwards passed " + to_str(passed) + "/" + to_str(total))
   }
}

;; RFC 8032 Ed25519 verification over edwards25519 (a = -1, d = -121665/121666).
;; Extended coordinates (X:Y:Z:T) avoid an inversion per point addition.
;; References:
;; - RFC 8032 §5.1.3 (encoding), §5.1.7 (verify), §7.1 (test vectors)
;; - RFC 8446 §4.2.3 (Ed25519 CertificateVerify)
fn _ed_p() bigint {
   hex_to_bigint("7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffed")
}

fn _ed_l() bigint { Z("7237005577332262213973186563042994240857116359379907606001950938285454250989") }

fn _ed_d() bigint {
   mod(bigint_mul(Z(-121665), inverse_mod(Z(121666), _ed_p())), _ed_p())
}

fn _ed_u8_at(any x, int i) int {
   ;; load8() truncates list<int> past a short inline window; index directly.
   if is_list(x) { return int(x[i]) & 255 }
   load8(x, i) & 255
}

fn _ed_u8(any x, int want=0) list {
   mut out = []
   if is_list(x) || is_bytes(x) || is_str(x) {
      out = list(x.len)
      mut i = 0
      while i < x.len { out[i] = _ed_u8_at(x, i)  i += 1 }
   }
   if want > 0 && out.len != want { return [] }
   out
}

fn _ed_le(list b) bigint {
   mut v = Z(0)
   mut i = b.len - 1
   while i >= 0 {
      v = bigint_add(bigint_lshift(v, 8), Z(int(b.get(i)) & 255))
      i -= 1
   }
   v
}

fn _ed_bit(any k, int i) int {
   bigint_to_int(bigint_and(bigint_rshift(k, i), Z(1)))
}

fn _ed_add(list P, list Q, any p, any d) list {
   def x1 = P[0]
   def y1 = P[1]
   def z1 = P[2]
   def t1 = P[3]
   def x2 = Q[0]
   def y2 = Q[1]
   def z2 = Q[2]
   def t2 = Q[3]
   def A = mod_mul(mod_sub(y1, x1, p), mod_sub(y2, x2, p), p)
   def B = mod_mul(mod_add(y1, x1, p), mod_add(y2, x2, p), p)
   def C = mod_mul(mod_mul(t1, Z(2), p), mod_mul(d, t2, p), p)
   def D = mod_mul(mod_mul(z1, z2, p), Z(2), p)
   def E = mod_sub(B, A, p)
   def F = mod_sub(D, C, p)
   def G = mod_add(D, C, p)
   def H = mod_add(B, A, p)
   [mod_mul(E, F, p), mod_mul(G, H, p), mod_mul(F, G, p), mod_mul(E, H, p)]
}

fn _ed_double(list P, any p) list {
   def X = P[0]
   def Y = P[1]
   def Zc = P[2]
   def A = mod_mul(X, X, p)
   def B = mod_mul(Y, Y, p)
   def C = mod_mul(mod_mul(Zc, Zc, p), Z(2), p)
   def D = mod_sub(0, A, p)
   def E = mod_sub(mod_sub(mod_mul(mod_add(X, Y, p), mod_add(X, Y, p), p), A, p), B, p)
   def G = mod_add(D, B, p)
   def F = mod_sub(G, C, p)
   def H = mod_sub(D, B, p)
   [mod_mul(E, F, p), mod_mul(G, H, p), mod_mul(F, G, p), mod_mul(E, H, p)]
}

fn _ed_identity() list { [Z(0), Z(1), Z(1), Z(0)] }

fn _ed_mul(any k, list P, any p, any d) list {
   mut kk = Z(k)
   mut R = _ed_identity()
   mut Q = P
   while kk != Z(0) {
      if _ed_bit(kk, 0) == 1 { R = _ed_add(R, Q, p, d) }
      Q = _ed_double(Q, p)
      kk = bigint_rshift(kk, 1)
   }
   R
}

fn _ed_equal(list P, list Q, any p) bool {
   def x1z2 = mod_mul(P[0], Q[2], p)
   def x2z1 = mod_mul(Q[0], P[2], p)
   if x1z2 != x2z1 { return false }
   mod_mul(P[1], Q[2], p) == mod_mul(Q[1], P[2], p)
}

fn _ed_base() list {
   def p = _ed_p()
   def d = _ed_d()
   def x = Z("15112221349535400772501151409588531511454012693041857206046113283949847762202")
   def y = Z("46316835694926478169428394003475163141307993866256225615783033603165251855960")
   [x, y, Z(1), mod_mul(x, y, p)]
}

fn ed25519_point_decode(any enc) list {
   "Decode a 32-byte Ed25519 point; returns [x,y,z,t] or []."
   def b = _ed_u8(enc, 32)
   if b.len != 32 { return [] }
   def p = _ed_p()
   def sign = (int(b[31]) >> 7) & 1
   def yb = _ed_u8(b, 32)
   yb[31] = int(yb[31]) & 127
   def y = _ed_le(yb)
   if y >= p { return [] }
   def y2 = mod_mul(y, y, p)
   def u = mod_sub(y2, Z(1), p)
   def d = _ed_d()
   def v = mod_add(mod_mul(d, y2, p), Z(1), p)
   def x2 = mod_mul(u, inverse_mod(v, p), p)
   mut x = tonelli_shanks(x2, p)
   if bigint_lt(x, Z(0)) { return [] }
   if x == Z(0) && sign == 1 { return [] }
   if bigint_to_int(bigint_and(x, Z(1))) != sign { x = mod_sub(0, x, p) }
   [x, y, Z(1), mod_mul(x, y, p)]
}

fn ed25519_is_on_curve(any x, any y) bool {
   def p = _ed_p()
   def d = _ed_d()
   def x2 = mod_mul(x, x, p)
   def y2 = mod_mul(y, y, p)
   ;; edwards25519 is twisted with a = -1: -x^2 + y^2 = 1 + d*x^2*y^2.
   mod_sub(y2, x2, p) == mod_add(Z(1), mod_mul(d, mod_mul(x2, y2, p), p), p)
}

fn _ed_cat3(list a, list b, list c) list {
   mut out = list(a.len + b.len + c.len)
   mut pos = 0
   mut i = 0
   while i < a.len { out[pos] = int(a.get(i)) & 255  i += 1  pos += 1 }
   i = 0
   while i < b.len { out[pos] = int(b.get(i)) & 255  i += 1  pos += 1 }
   i = 0
   while i < c.len { out[pos] = int(c.get(i)) & 255  i += 1  pos += 1 }
   out
}

fn ed25519_verify(any pubkey, any msg, any sig) bool {
   "Strict RFC 8032 §5.1.7 verify: S<L and [S]B = R + [k]A."
   def pk = _ed_u8(pubkey, 32)
   def sg = _ed_u8(sig, 64)
   if pk.len != 32 || sg.len != 64 { return false }
   def p, L, d = _ed_p(), _ed_l(), _ed_d()
   def A = ed25519_point_decode(pk)
   if A.len != 4 { return false }
   mut rb = list(32)
   mut i = 0
   while i < 32 { rb[i] = int(sg.get(i)) & 255  i += 1 }
   def R = ed25519_point_decode(rb)
   if R.len != 4 { return false }
   mut sb = list(32)
   i = 32
   while i < 64 { sb[i - 32] = int(sg.get(i)) & 255  i += 1 }
   def S = _ed_le(sb)
   if S >= L { return false }
   def mb = _ed_u8(msg)
   def h = sha512_bytes(_ed_cat3(rb, pk, mb))
   def k = mod(_ed_le(h), L)
   def B = _ed_base()
   def left = _ed_mul(S, B, p, d)
   def right = _ed_add(R, _ed_mul(k, A, p, d), p, d)
   _ed_equal(left, right, p)
}
