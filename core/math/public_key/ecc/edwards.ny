;; Keywords: ecc edwards math crypto public-key
;; Elliptic-curve routines for Edwards-curve arithmetic.
;; Complete addition formulas for Edwards: x^2 + y^2 = 1 + d*x^2*y^2
;; and Twisted Edwards: a*x^2 + y^2 = 1 + d*x^2*y^2
;; Reference:
;; - https://www.secg.org/sec1-v2.pdf
;; - https://www.rfc-editor.org/rfc/rfc8032
;; References:
module core.math.public_key.ecc.edwards(edwards_point_add, edwards_scalar_mult, edwards_is_on_curve, twisted_edwards_add, twisted_edwards_scalar_mult, ed25519_verify, ed25519_point_decode, ed25519_is_on_curve,
   v_ed25519_public_key, v_ed25519_sign, v_ed25519_verify,
   ed25519_public_key, ed25519_sign,
   ed25519_public_key_ct, ed25519_sign_ct
)

use core.math.bin (bytes_to_hex, hex_to_bytes, str_to_bytes, zero_list)
use core.math.nt
use core.math.hash (sha512_bytes)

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
   "VARIABLE-TIME reference signer; use for vectors/offline checks, never online or with long-term keys."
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

fn _edct_zero() list<int> { [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0] }

fn _edct_copy16(list<int> a) list<int> {
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<16 { out[i]=a[i] i+=1 }
   out
}

fn _edct_copy32(list<int> a) list<int> {
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<32 { out[i]=a[i] i+=1 }
   out
}

fn _edct_carry(list<int> a) list<int> {
   mut out=_edct_copy16(a)
   mut i=0
   while i<16 {
      out[i]+=65536
      def c=out[i]>>16
      if i<15 { out[i+1]+=c-1 } else { out[0]+=38*(c-1) }
      out[i]-=c*65536
      i+=1
   }
   out
}

fn _edct_select(list<int> p, list<int> q, int bit) list<int> {
   def mask=0-(bit&1)
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<16 {
      def x=p[i]^q[i]
      out[i]=p[i]^(x&mask)
      i+=1
   }
   out
}

fn _edct_addf(list<int> a, list<int> b) list<int> {
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<16 { out[i]=a[i]+b[i] i+=1 }
   out
}

fn _edct_subf(list<int> a, list<int> b) list<int> {
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<16 { out[i]=a[i]-b[i] i+=1 }
   out
}

fn _edct_mulf(list<int> a, list<int> b) list<int> {
   ;; Keep limb arithmetic on typed integer storage. Dynamic list reads can
   ;; interpret an intermediate word as a runtime handle in standalone builds.
   mut list<int> t=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<16 {
      mut j=0
      while j<16 { t[i+j]+=a[i]*b[j] j+=1 }
      i+=1
   }
   i=0
   while i<15 { t[i]+=38*t[i+16] i+=1 }
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<16 { out[i]=t[i] i+=1 }
   mut carry1=_edct_carry(out)
   _=_edct_wipe(out)
   mut result=_edct_carry(carry1)
   _=_edct_wipe(t)
   _=_edct_wipe(carry1)
   result
}

fn _edct_squaref(list<int> a) list<int> { _edct_mulf(a,a) }

fn _edct_pack25519(list<int> a) list<int> {
   mut t=_edct_copy16(a)
   mut next=_edct_carry(t)
   _=_edct_wipe(t)
   t=next
   next=_edct_carry(t)
   _=_edct_wipe(t)
   t=next
   next=_edct_carry(t)
   _=_edct_wipe(t)
   t=next
   mut j=0
   while j<2 {
      mut list<int> m=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
      m[0]=t[0]-0xffed
      mut i=1
      while i<15 {
         m[i]=t[i]-0xffff-((m[i-1]>>16)&1)
         m[i-1]=m[i-1]&0xffff
         i+=1
      }
      m[15]=t[15]-0x7fff-((m[14]>>16)&1)
      def b=(m[15]>>16)&1
      m[14]=m[14]&0xffff
      next=_edct_select(m,t,b)
      _=_edct_wipe(m)
      _=_edct_wipe(t)
      t=next
      j+=1
   }
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<16 {
      out[2*i]=t[i]&255
      out[2*i+1]=(t[i]>>8)&255
      i+=1
   }
   _=_edct_wipe(t)
   out
}

fn _edct_unpack25519(list<int> input_bytes) list<int> {
   mut out=_edct_zero()
   mut i=0
   while i<16 {
      out[i]=(int(input_bytes.get(2*i,0))&255)|((int(input_bytes.get(2*i+1,0))&255)<<8)
      i+=1
   }
   out[15]=out[15]&0x7fff
   out
}

fn _edct_invf(list<int> z) list<int> {
   mut c=_edct_copy16(z)
   mut i=253
   while i>=0 {
      mut next=_edct_squaref(c)
      _=_edct_wipe(c)
      c=next
      if i!=2 && i!=4 {
         next=_edct_mulf(c,z)
         _=_edct_wipe(c)
         c=next
      }
      i-=1
   }
   c
}

fn _edct_pow2523(list<int> z) list<int> {
   mut c=_edct_copy16(z)
   mut i=250
   while i>=0 {
      mut next=_edct_squaref(c)
      _=_edct_wipe(c)
      c=next
      if i!=1 {
         next=_edct_mulf(c,z)
         _=_edct_wipe(c)
         c=next
      }
      i-=1
   }
   c
}

fn _edct_gf1() list<int> {
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   out[0]=1
   out
}

fn _edct_d() list<int> {
   [0x78a3,0x1359,0x4dca,0x75eb,0xd8ab,0x4141,0x0a4d,0x0070,
      0xe898,0x7779,0x4079,0x8cc7,0xfe73,0x2b6f,0x6cee,0x5203]
}

fn _edct_d2() list<int> {
   [0xf159,0x26b2,0x9b94,0xebd6,0xb156,0x8283,0x149a,0x00e0,
      0xd130,0xeef3,0x80f2,0x198e,0xfce7,0x56df,0xd9dc,0x2406]
}

fn _edct_identity() list<list<int>> {
   [_edct_zero(),_edct_gf1(),_edct_gf1(),_edct_zero()]
}

fn _edct_point_copy(list<list<int>> p) list<list<int>> {
   [_edct_copy16(p[0]),_edct_copy16(p[1]),_edct_copy16(p[2]),_edct_copy16(p[3])]
}

fn _edct_wipe_point(list<list<int>> p) list<list<int>> {
   mut i=0
   while i<p.len { _=_edct_wipe(p[i]) i+=1 }
   p
}

fn _edct_point_cswap(list<list<int>> p, list<list<int>> q, int bit) list<list<list<int>>> {
   mut list<list<int>> a=[_edct_zero(),_edct_zero(),_edct_zero(),_edct_zero()]
   mut list<list<int>> b=[_edct_zero(),_edct_zero(),_edct_zero(),_edct_zero()]
   mut i=0
   while i<4 {
      a[i]=_edct_select(p[i],q[i],bit)
      b[i]=_edct_select(q[i],p[i],bit)
      i+=1
   }
   [a,b]
}

fn _edct_point_add(list<list<int>> p, list<list<int>> q) list<list<int>> {
   def py_minus_px=_edct_subf(p[1],p[0])
   def qy_minus_qx=_edct_subf(q[1],q[0])
   def py_plus_px=_edct_addf(p[0],p[1])
   def qy_plus_qx=_edct_addf(q[0],q[1])
   def a=_edct_mulf(py_minus_px,qy_minus_qx)
   def b=_edct_mulf(py_plus_px,qy_plus_qx)
   def pt=_edct_mulf(p[3],q[3])
   def d2=_edct_d2()
   def c=_edct_mulf(pt,d2)
   def pzqz=_edct_mulf(p[2],q[2])
   def d=_edct_addf(pzqz,pzqz)
   def e=_edct_subf(b,a)
   def f=_edct_subf(d,c)
   def g=_edct_addf(d,c)
   def h=_edct_addf(b,a)
   mut result=[_edct_mulf(e,f),_edct_mulf(h,g),_edct_mulf(g,f),_edct_mulf(e,h)]
   _=_edct_wipe(py_minus_px)
   _=_edct_wipe(qy_minus_qx)
   _=_edct_wipe(py_plus_px)
   _=_edct_wipe(qy_plus_qx)
   _=_edct_wipe(a)
   _=_edct_wipe(b)
   _=_edct_wipe(pt)
   _=_edct_wipe(c)
   _=_edct_wipe(pzqz)
   _=_edct_wipe(d)
   _=_edct_wipe(e)
   _=_edct_wipe(f)
   _=_edct_wipe(g)
   _=_edct_wipe(h)
   result
}

fn _edct_scalar_mult(list<int> scalar, list<list<int>> point) list<list<int>> {
   mut p=_edct_identity()
   mut q=_edct_point_copy(point)
   mut i=255
   while i>=0 {
      def bit=(scalar[i>>3]>>(i&7))&1
      mut sw=_edct_point_cswap(p,q,bit)
      mut old_p=p
      mut old_q=q
      p=sw[0]
      q=sw[1]
      _=_edct_wipe_point(old_p)
      _=_edct_wipe_point(old_q)
      mut next_q=_edct_point_add(q,p)
      mut next_p=_edct_point_add(p,p)
      _=_edct_wipe_point(p)
      _=_edct_wipe_point(q)
      p=next_p
      q=next_q
      sw=_edct_point_cswap(p,q,bit)
      old_p=p
      old_q=q
      p=sw[0]
      q=sw[1]
      _=_edct_wipe_point(old_p)
      _=_edct_wipe_point(old_q)
      i-=1
   }
   def out=_edct_point_copy(p)
   _=_edct_wipe_point(p)
   _=_edct_wipe_point(q)
   out
}

fn _edct_scalar_base(list<int> scalar) list<list<int>> {
   def x=[0xd51a,0x8f25,0x2d60,0xc956,0xa7b2,0x9525,0xc760,0x692c,
      0xdc5c,0xfdd6,0xe231,0xc0a4,0x53fe,0xcd6e,0x36d3,0x2169]
   def y=[0x6658,0x6666,0x6666,0x6666,0x6666,0x6666,0x6666,0x6666,
      0x6666,0x6666,0x6666,0x6666,0x6666,0x6666,0x6666,0x6666]
   _edct_scalar_mult(scalar,[x,y,_edct_gf1(),_edct_mulf(x,y)])
}

fn _edct_pack_point(list<list<int>> p) list<int> {
   mut zi=_edct_invf(p[2])
   mut x=_edct_mulf(p[0],zi)
   mut y=_edct_mulf(p[1],zi)
   mut out=_edct_pack25519(y)
   mut x_encoded=_edct_pack25519(x)
   out[31]=(int(out[31])&0x7f)|((int(x_encoded.get(0,0))&1)<<7)
   _=_edct_wipe(zi)
   _=_edct_wipe(x)
   _=_edct_wipe(y)
   _=_edct_wipe(x_encoded)
   out
}

fn _edct_l() list<int> {
   [0xed,0xd3,0xf5,0x5c,0x1a,0x63,0x12,0x58,0xd6,0x9c,0xf7,0xa2,0xde,0xf9,0xde,0x14,
      0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0x10]
}

fn _edct_mod_l(list<int> input) list<int> {
   mut list<int> x=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<64 { x[i]=input[i] i+=1 }
   def l=_edct_l()
   i=63
   while i>=32 {
      mut carry=0
      mut j=i-32
      while j<i-12 {
         x[j]+=carry-16*x[i]*l[j-(i-32)]
         carry=(x[j]+128)>>8
         x[j]-=carry*256
         j+=1
      }
      x[j]+=carry
      x[i]=0
      i-=1
   }
   mut carry=0
   i=0
   while i<32 {
      x[i]+=carry-(x[31]>>4)*l[i]
      carry=x[i]>>8
      x[i]=x[i]&255
      i+=1
   }
   i=0
   while i<32 { x[i]-=carry*l[i] i+=1 }
   mut list<int> out=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<32 {
      x[i+1]+=x[i]>>8
      out[i]=x[i]&255
      i+=1
   }
   _=_edct_wipe(x)
   out
}

fn _edct_cat2(list<int> a, list<int> b) list<int> {
   mut out=zero_list(a.len+b.len)
   mut i=0
   while i<a.len { out[i]=int(a.get(i,0))&255 i+=1 }
   i=0
   while i<b.len { out[a.len+i]=int(b.get(i,0))&255 i+=1 }
   out
}

fn _edct_cat3(list<int> a, list<int> b, list<int> c) list<int> {
   _edct_cat2(_edct_cat2(a,b),c)
}

fn _edct_wipe(list<int> a) list<int> {
   mut i=0
   while i<a.len { a[i]=0 i+=1 }
   a
}

fn _edct_bytes_valid(list a, int expected_len=-1) bool {
   if expected_len>=0 && a.len!=expected_len { return false }
   mut i=0
   while i<a.len {
      def value=a.get(i,nil)
      if !is_int(value) || int(value)<0 || int(value)>255 { return false }
      i+=1
   }
   true
}

fn ed25519_public_key(any seed32) list<int> {
   "Derive an Ed25519 public key from a 32-byte seed using fixed-loop arithmetic."
   def seed_is_text=is_str(seed32)
   if !seed_is_text && (!is_list(seed32) || !_edct_bytes_valid(seed32,32)) { return [] }
   mut seed=seed_is_text?str_to_bytes(seed32):_edct_copy32(seed32)
   if !is_list(seed) || !_edct_bytes_valid(seed,32) {
      if is_list(seed) { _=_edct_wipe(seed) }
      return []
   }
   mut digest=sha512_bytes(seed)
   if digest.len!=64 {
      _=_edct_wipe(seed)
      _=_edct_wipe(digest)
      return []
   }
   mut scalar=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<32 {
      scalar[i]=int(digest.get(i,0))&255
      i+=1
   }
   scalar[0]=scalar[0]&248
   scalar[31]=(scalar[31]&127)|64
   mut point=_edct_scalar_base(scalar)
   def public=_edct_pack_point(point)
   _=_edct_wipe(seed)
   _=_edct_wipe(digest)
   _=_edct_wipe(scalar)
   _=_edct_wipe_point(point)
   if public.len!=32 { return [] }
   public
}

fn ed25519_sign(any seed32, any message) dict {
   "Native Ed25519 signer with fixed-bound scalar and point loops."
   def seed_is_text=is_str(seed32)
   if !seed_is_text && (!is_list(seed32) || !_edct_bytes_valid(seed32,32)) {
      return {"ok":false,"public":[],"sig":[]}
   }
   mut seed=seed_is_text?str_to_bytes(seed32):_edct_copy32(seed32)
   def msg=is_str(message)?str_to_bytes(message):message
   if !is_list(seed) || !_edct_bytes_valid(seed,32) || !is_list(msg) ||
   msg.len>16777216 || !_edct_bytes_valid(msg) {
      if is_list(seed) { _=_edct_wipe(seed) }
      return {"ok":false,"public":[],"sig":[]}
   }
   mut digest=sha512_bytes(seed)
   if digest.len!=64 {
      _=_edct_wipe(seed)
      _=_edct_wipe(digest)
      return {"ok":false,"public":[],"sig":[]}
   }
   mut scalar=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut prefix=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   mut i=0
   while i<32 {
      scalar[i]=int(digest.get(i,0))&255
      prefix[i]=int(digest.get(i+32,0))&255
      i+=1
   }
   scalar[0]=scalar[0]&248
   scalar[31]=(scalar[31]&127)|64
   def public_point=_edct_scalar_base(scalar)
   def public=_edct_pack_point(public_point)
   _=_edct_wipe_point(public_point)
   mut r_input=_edct_cat2(prefix,msg)
   mut r_hash=sha512_bytes(r_input)
   _=_edct_wipe(r_input)
   if r_hash.len!=64 {
      _=_edct_wipe(seed)
      _=_edct_wipe(digest)
      _=_edct_wipe(scalar)
      _=_edct_wipe(prefix)
      _=_edct_wipe(r_hash)
      return {"ok":false,"public":[],"sig":[]}
   }
   def r=_edct_mod_l(r_hash)
   def r_point=_edct_scalar_base(r)
   def encoded_r=_edct_pack_point(r_point)
   _=_edct_wipe_point(r_point)
   mut challenge_hash=sha512_bytes(_edct_cat3(encoded_r,public,msg))
   if challenge_hash.len!=64 {
      _=_edct_wipe(seed)
      _=_edct_wipe(digest)
      _=_edct_wipe(scalar)
      _=_edct_wipe(prefix)
      _=_edct_wipe(r_hash)
      _=_edct_wipe(r)
      _=_edct_wipe(challenge_hash)
      return {"ok":false,"public":[],"sig":[]}
   }
   def challenge=_edct_mod_l(challenge_hash)
   mut product=[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   i=0
   while i<32 { product[i]=r[i] i+=1 }
   i=0
   while i<32 {
      mut j=0
      while j<32 {
         product[i+j]+=challenge[i]*scalar[j]
         j+=1
      }
      i+=1
   }
   mut carry=0
   i=0
   while i<64 {
      product[i]+=carry
      carry=product[i]>>8
      product[i]=product[i]&255
      i+=1
   }
   def s=_edct_mod_l(product)
   def signature=_edct_cat2(encoded_r,s)
   _=_edct_wipe(seed)
   _=_edct_wipe(digest)
   _=_edct_wipe(scalar)
   _=_edct_wipe(prefix)
   _=_edct_wipe(r_hash)
   _=_edct_wipe(r)
   _=_edct_wipe(challenge_hash)
   _=_edct_wipe(product)
   _=_edct_wipe(challenge)
   _=_edct_wipe(s)
   if !v_ed25519_verify(public,msg,signature) {
      return {"ok":false,"public":[],"sig":[]}
   }
   {"ok":true,"public":public,"sig":signature}
}

;; Compatibility aliases for callers that used the earlier suffix spelling.
fn ed25519_public_key_ct(any seed32) list<int> { ed25519_public_key(seed32) }

fn ed25519_sign_ct(any seed32, any message) dict { ed25519_sign(seed32,message) }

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
   ;; Native fixed-loop RFC 8032 signer KAT.
   def seed=hex_to_bytes("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
   def expected_pk="d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
   def expected_sig="e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
   def signed=ed25519_sign(seed,[])
   assert(signed.get("ok",false),"native Ed25519 signing succeeds")
   assert(bytes_to_hex(ed25519_public_key(seed))==expected_pk,"native Ed25519 public key RFC 8032 vector")
   assert(bytes_to_hex(signed.get("sig",[]))==expected_sig,"native Ed25519 signature RFC 8032 vector")
   ;; RFC 8032 §7.1 TEST 2 (one-byte message) exercises nonce and challenge
   ;; inputs through the fixed-loop native path.
   def seed2=hex_to_bytes("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
   def message2=[0x72]
   def expected_pk2="3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"
   def expected_sig2="92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"
   def signed2=ed25519_sign(seed2,message2)
   assert(signed2.get("ok",false),"native Ed25519 signing RFC 8032 test 2 succeeds")
   assert(bytes_to_hex(ed25519_public_key(seed2))==expected_pk2,"native Ed25519 public key RFC 8032 test 2")
   assert(bytes_to_hex(signed2.get("sig",[]))==expected_sig2,"native Ed25519 signature RFC 8032 test 2")
   ;; RFC 8032 §7.1 TEST 3 (two-byte message).
   def seed3=hex_to_bytes("c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7")
   def message3=hex_to_bytes("af82")
   def expected_pk3="fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025"
   def expected_sig3="6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"
   def signed3=ed25519_sign(seed3,message3)
   assert(signed3.get("ok",false),"native Ed25519 signing RFC 8032 test 3 succeeds")
   assert(bytes_to_hex(ed25519_public_key(seed3))==expected_pk3,"native Ed25519 public key RFC 8032 test 3")
   assert(bytes_to_hex(signed3.get("sig",[]))==expected_sig3,"native Ed25519 signature RFC 8032 test 3")
}
