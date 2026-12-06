;; Keywords: ecc edwards math crypto public-key
;; Elliptic-curve routines for Edwards-curve arithmetic.
;; Complete addition formulas for Edwards: x^2 + y^2 = 1 + d*x^2*y^2
;; and Twisted Edwards: a*x^2 + y^2 = 1 + d*x^2*y^2
;; Reference:
;; - https://www.secg.org/sec1-v2.pdf
;; - https://www.rfc-editor.org/rfc/rfc8032
;; References:
;; - core.math.public_key.ecc
module core.math.public_key.ecc.edwards(edwards_point_add, edwards_scalar_mult, edwards_is_on_curve, twisted_edwards_add, twisted_edwards_scalar_mult, ed25519_verify, ed25519_point_decode, ed25519_is_on_curve)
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
}

;; ---------------------------------------------------------------------------
;; RFC 8032 Ed25519 verification over edwards25519 (a = -1, d = -121665/121666).
;; Extended coordinates (X:Y:Z:T) avoid an inversion per point addition.
;; References:
;; - RFC 8032 §5.1.3 (encoding), §5.1.7 (verify), §7.1 (test vectors)
;; - RFC 8446 §4.2.3 (Ed25519 CertificateVerify)
;; ---------------------------------------------------------------------------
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
