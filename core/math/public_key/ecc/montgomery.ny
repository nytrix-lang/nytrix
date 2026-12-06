;; Keywords: ecc montgomery math crypto public-key
;; Elliptic-curve routines for Montgomery-curve arithmetic.
;; Reference:
;; - https://cr.yp.to/ecdh/curve25519-20060209.pdf
;; References:
;; - core.math.public_key.ecc
module core.math.public_key.ecc.montgomery(montgomery_is_on_curve, montgomery_negate, montgomery_point_add, montgomery_point_double, montgomery_scalar_mult, montgomery_base_point, x25519_clamp, x25519_scalarmult, x25519_derive_shared, x25519_public_key, x25519_keypair, x25519_is_low_order)
use core.math.nt
use core.math.random (rand)

fn montgomery_is_on_curve(any P, any A, any B, any p) bool {
   "Return true when P=[x,y] lies on B*y^2 = x^3 + A*x^2 + x over Fp."
   if P == nil { return true }
   def x, y = Z(P[0]), Z(P[1])
   def lhs, rhs = mod(B * y * y, p), mod(x * x * x + A * x * x + x, p)
   lhs == rhs
}

fn montgomery_negate(any P, any p) any {
   "Return -P for a Montgomery affine point."
   if P == nil { return nil }
   [Z(P[0]), mod(-Z(P[1]), p)]
}

fn montgomery_point_double(any P, any A, any B, any p) any {
   "Double a Montgomery affine point."
   if P == nil { return nil }
   def x, y = Z(P[0]), Z(P[1])
   if mod(y, p) == Z(0) { return nil }
   def m = mod((Z(3) * x * x + Z(2) * A * x + Z(1)) * inverse_mod(Z(2) * B * y, p), p)
   def rx = mod(B * m * m - A - Z(2) * x, p)
   def ry = mod(m * (x - rx) - y, p)
   [rx, ry]
}

fn montgomery_point_add(any P, any Q, any A, any B, any p) any {
   "Add two Montgomery affine points."
   if P == nil { return Q }
   if Q == nil { return P }
   def px, py = Z(P[0]), Z(P[1])
   def qx, qy = Z(Q[0]), Z(Q[1])
   if px == qx {
      if mod(py + qy, p) == Z(0) { return nil }
      return montgomery_point_double(P, A, B, p)
   }
   def m = mod((qy - py) * inverse_mod(qx - px, p), p)
   def rx = mod(B * m * m - A - px - qx, p)
   def ry = mod(m * (px - rx) - py, p)
   [rx, ry]
}

fn montgomery_scalar_mult(any k, any P, any A, any B, any p) any {
   "Scalar multiply a Montgomery affine point with a left-to-right ladder."
   mut kk = Z(k)
   if P == nil || kk == Z(0) { return nil }
   mut base = P
   if kk < Z(0) {
      kk = -kk
      base = montgomery_negate(P, p)
   }
   mut r0, r1 = nil, base
   mut bit = bit_length(kk) - 1
   while bit >= 0 {
      def is_one = ((kk / (Z(1) << bit)) % Z(2)) != Z(0)
      if is_one {
         r0, r1 = montgomery_point_add(r0, r1, A, B, p), montgomery_point_double(r1, A, B, p)
      } else {
         r1, r0 = montgomery_point_add(r0, r1, A, B, p), montgomery_point_double(r0, A, B, p)
      }
      bit -= 1
   }
   r0
}

fn montgomery_base_point(any x, any A, any B, any p) any {
   "Return one affine point with the given x-coordinate, or nil if none exists."
   def xx = Z(x)
   def rhs = mod((xx * xx * xx + A * xx * xx + xx) * inverse_mod(B, p), p)
   def y = tonelli_shanks(rhs, p)
   if y == nil { return nil }
   [xx, y]
}

;; ---------------------------------------------------------------------------
;; RFC 7748 X25519 byte API.
;; References:
;; - RFC 7748 §5 (Montgomery ladder, decode/encode), §6 (clamping, low order)
;; - RFC 8446 §4.2.8.2 (TLS 1.3 key_share uses X25519 with all-zero rejection)
;; ---------------------------------------------------------------------------
fn _x_u8_at(any x, int i) int {
   ;; load8() truncates list<int> past a short inline window; index directly.
   if is_list(x) { return int(x[i]) & 255 }
   load8(x, i) & 255
}

fn _x_as_u8(any x, int want=0) list {
   mut out = []
   if is_list(x) || is_bytes(x) || is_str(x) {
      mut i = 0
      while i < x.len {
         out = out.append(_x_u8_at(x, i))
         i += 1
      }
   }
   if want > 0 && out.len != want { return [] }
   out
}

fn _x_p() bigint {
   hex_to_bigint("7fffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffed")
}

fn _x_le_to_z(list b) bigint {
   mut v = Z(0)
   mut i = b.len - 1
   while i >= 0 {
      v = bigint_add(bigint_lshift(v, 8), Z(int(b.get(i)) & 255))
      i -= 1
   }
   v
}

fn _x_z_to_le(any v, int n) list {
   mut x = mod(v, _x_p())
   mut out = []
   mut i = 0
   while i < n {
      out = out.append(bigint_to_int(bigint_and(x, Z(255))))
      x = bigint_rshift(x, 8)
      i += 1
   }
   out
}

fn x25519_clamp(any raw) list {
   "DecodeScalar25519: priv[0]&=248, priv[31]&=127, priv[31]|=64."
   def b = _x_as_u8(raw, 32)
   if b.len != 32 { return [] }
   b[0] = int(b[0]) & 248
   b[31] = (int(b[31]) & 127) | 64
   b
}

fn x25519_is_low_order(any u) bool {
   "RFC 7748 §6.1 small-order u-coordinates(canonical representatives)."
   def v = Z(u)
   if v == Z(0) || v == Z(1) { return true }
   def p = _x_p()
   if v == mod_sub(0, Z(1), p) { return true }
   if v == Z("325606250916557431795983626356110631294008115727848805560023387167927233504") { return true }
   if v == Z("39382357235489614581723060781553021112529911719440698176882885853963445705823") { return true }
   false
}

fn _x_sel(int cond, any a, any b, any p) bigint {
   ;; Branchless swap selector: cond is 0 or 1.
   mod(bigint_add(a, bigint_mul(Z(cond), bigint_sub(b, a))), p)
}

fn _x_bit(any k, int i) int {
   bigint_to_int(bigint_and(bigint_rshift(k, i), Z(1)))
}

fn _x_ladder(any k, any u, any p) bigint {
   def a24 = Z(121665)
   def x1 = mod(u, p)
   mut x2 = Z(1)
   mut z2 = Z(0)
   mut x3 = mod(u, p)
   mut z3 = Z(1)
   mut swap = 0
   mut t = 254
   while t >= 0 {
      def kt = _x_bit(k, t)
      swap = swap ^ kt
      def nx2 = _x_sel(swap, x2, x3, p)
      def nx3 = _x_sel(swap, x3, x2, p)
      def nz2 = _x_sel(swap, z2, z3, p)
      def nz3 = _x_sel(swap, z3, z2, p)
      x2 = nx2
      x3 = nx3
      z2 = nz2
      z3 = nz3
      swap = kt
      def A = mod_add(x2, z2, p)
      def AA = mod_mul(A, A, p)
      def B = mod_sub(x2, z2, p)
      def BB = mod_mul(B, B, p)
      def E = mod_sub(AA, BB, p)
      def C = mod_add(x3, z3, p)
      def D = mod_sub(x3, z3, p)
      def DA = mod_mul(D, A, p)
      def CB = mod_mul(C, B, p)
      def DA_CB = mod_add(DA, CB, p)
      def DA_CB2 = mod_sub(DA, CB, p)
      x3 = mod_mul(DA_CB, DA_CB, p)
      z3 = mod_mul(x1, mod_mul(DA_CB2, DA_CB2, p), p)
      x2 = mod_mul(AA, BB, p)
      z2 = mod_mul(E, mod_add(AA, mod_mul(a24, E, p), p), p)
      t -= 1
   }
   def fx2 = _x_sel(swap, x2, x3, p)
   def fz2 = _x_sel(swap, z2, z3, p)
   if fz2 == Z(0) { return Z(0) }
   mod_mul(fx2, inverse_mod(fz2, p), p)
}

fn x25519_scalarmult(any priv, any pub) list {
   "X25519(k,u): clamp, mask the u top bit, reject low-order and all-zero output."
   def kb = x25519_clamp(priv)
   def ub = _x_as_u8(pub, 32)
   if kb.len != 32 || ub.len != 32 { return [] }
   ub[31] = int(ub[31]) & 127
   def p = _x_p()
   def u = mod(_x_le_to_z(ub), p)
   if x25519_is_low_order(u) { return [] }
   def out = _x_ladder(_x_le_to_z(kb), u, p)
   if out == Z(0) { return [] }
   _x_z_to_le(out, 32)
}

fn x25519_derive_shared(any priv, any pub) list {
   x25519_scalarmult(priv, pub)
}

fn x25519_public_key(any priv) list {
   "X25519(clamp(priv), 9), the RFC 7748 §6.1 base point."
   mut base = []
   mut i = 0
   while i < 32 { base = base.append(0)  i += 1 }
   base[0] = 9
   x25519_scalarmult(priv, base)
}

fn x25519_keypair() dict {
   "CSPRNG-backed X25519 keypair; the private key is returned clamped."
   mut raw = []
   mut i = 0
   while i < 32 {
      raw = raw.append(bigint_to_int(bigint_and(Z(int(rand())), Z(255))))
      i += 1
   }
   def priv = x25519_clamp(raw)
   def pub = x25519_public_key(priv)
   {"ok": pub.len == 32, "private": priv, "public": pub}
}
