;; Keywords: ecc montgomery math crypto public-key
;; Elliptic-curve routines for Montgomery-curve arithmetic.
;; X25519 secret operations use the fixed-workspace Montgomery ladder below.
;; Reference:
;; - https://cr.yp.to/ecdh/curve25519-20060209.pdf
;; References:
;; - core.math.public_key.ecc
module core.math.public_key.ecc.montgomery(montgomery_is_on_curve, montgomery_negate, montgomery_point_add, montgomery_point_double, montgomery_scalar_mult, montgomery_base_point, x25519_clamp, x25519_scalarmult, x25519_derive_shared, x25519_public_key, x25519_keypair, x25519_is_low_order,
   v_x25519_cswap_word_ct, v_x25519_clamp_ct, v_x25519_public_key, v_x25519_scalarmult, v_x25519_shared_secret
)

use core.math.nt
use core.math.random (rand)
use core.math.bin (bytes_to_hex, hex_to_bytes, zero_list)

fn _x_wipe_bytes(list bytes) list {
   rt_secure_zero_raw(bytes,bytes.len*8)
   bytes
}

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

;; RFC 7748 fixed-workspace production ladder. Scalar bits select field limbs
;; with masks, and ladder loops have fixed public bounds.
fn _x_ws_rd(ptr p,int n) int { load64_i(p,n*8) }

fn _x_ws_wr(ptr p,int n,int v) { store64_i(p,v,n*8) }

fn _x_ws_copyf(ptr out,ptr input) {
   mut i=0
   while i<16 { _x_ws_wr(out,i,_x_ws_rd(input,i)) i+=1 }
}

fn _x_ws_addf(ptr out,ptr a,ptr b) {
   mut i=0
   while i<16 { _x_ws_wr(out,i,_x_ws_rd(a,i)+_x_ws_rd(b,i)) i+=1 }
}

fn _x_ws_subf(ptr out,ptr a,ptr b) {
   mut i=0
   while i<16 { _x_ws_wr(out,i,_x_ws_rd(a,i)-_x_ws_rd(b,i)) i+=1 }
}

fn _x_ws_carry(ptr a) {
   mut i=0
   while i<16 {
      def v=_x_ws_rd(a,i)+65536
      def c=v>>16
      if i<15 { _x_ws_wr(a,i+1,_x_ws_rd(a,i+1)+c-1) }
      else { _x_ws_wr(a,0,_x_ws_rd(a,0)+38*(c-1)) }
      _x_ws_wr(a,i,v-c*65536)
      i+=1
   }
}

fn _x_ws_mulf(ptr out,ptr a,ptr b,ptr t) {
   mut i=0
   while i<31 { _x_ws_wr(t,i,0) i+=1 }
   i=0
   while i<16 {
      mut j=0
      while j<16 { _x_ws_wr(t,i+j,_x_ws_rd(t,i+j)+_x_ws_rd(a,i)*_x_ws_rd(b,j)) j+=1 }
      i+=1
   }
   i=0
   while i<15 { _x_ws_wr(t,i,_x_ws_rd(t,i)+38*_x_ws_rd(t,i+16)) i+=1 }
   i=0
   while i<16 { _x_ws_wr(out,i,_x_ws_rd(t,i)) i+=1 }
   _x_ws_carry(out) _x_ws_carry(out)
}

fn _x_ws_cswap(ptr a,ptr b,int bit) {
   def mask=0-(bit&1)
   mut i=0
   while i<16 {
      def av=_x_ws_rd(a,i)
      def bv=_x_ws_rd(b,i)
      def d=(av^bv)&mask
      _x_ws_wr(a,i,av^d) _x_ws_wr(b,i,bv^d)
      i+=1
   }
}

fn _x_ws_ladder(list<int> scalar,list<int> input) list<int> {
   if scalar.len!=32||input.len!=32 { return [] }
   ;; 20 field slots and a 31-word multiplication workspace.
   def ptr workspace=malloc(20*128+31*8)
   if !workspace { return [] }
   rt_secure_zero_raw(workspace,20*128+31*8)
   def ptr x1=workspace
   def ptr x2=workspace+128
   def ptr z2=workspace+256
   def ptr x3=workspace+384
   def ptr z3=workspace+512
   def ptr a=workspace+640
   def ptr aa=workspace+768
   def ptr b=workspace+896
   def ptr bb=workspace+1024
   def ptr e=workspace+1152
   def ptr c=workspace+1280
   def ptr d=workspace+1408
   def ptr da=workspace+1536
   def ptr cb=workspace+1664
   def ptr tmp=workspace+1792
   def ptr constant=workspace+1920
   def ptr inv=workspace+2048
   def ptr m=workspace+2176
   def ptr mulscratch=workspace+2560
   mut i=0
   while i<16 { _x_ws_wr(x1,i,(input[2*i]&255)|((input[2*i+1]&255)<<8)) i+=1 }
   _x_ws_wr(x1,15,_x_ws_rd(x1,15)&32767)
   _x_ws_copyf(x3,x1)
   _x_ws_wr(x2,0,1) _x_ws_wr(z3,0,1)
   _x_ws_wr(constant,0,56129) _x_ws_wr(constant,1,1)
   mut swap=0
   mut bit_index=254
   while bit_index>=0 {
      mut byte=scalar[bit_index>>3]&255
      if bit_index>>3==0 { byte=byte&248 }
      if bit_index>>3==31 { byte=(byte&127)|64 }
      def bit=(byte>>(bit_index&7))&1
      swap=swap^bit
      _x_ws_cswap(x2,x3,swap) _x_ws_cswap(z2,z3,swap)
      swap=bit
      _x_ws_addf(a,x2,z2) _x_ws_mulf(aa,a,a,mulscratch)
      _x_ws_subf(b,x2,z2) _x_ws_mulf(bb,b,b,mulscratch)
      _x_ws_subf(e,aa,bb) _x_ws_addf(c,x3,z3) _x_ws_subf(d,x3,z3)
      _x_ws_mulf(da,d,a,mulscratch) _x_ws_mulf(cb,c,b,mulscratch)
      _x_ws_addf(tmp,da,cb) _x_ws_mulf(x3,tmp,tmp,mulscratch)
      _x_ws_subf(tmp,da,cb) _x_ws_mulf(z3,tmp,tmp,mulscratch)
      _x_ws_mulf(z3,x1,z3,mulscratch) _x_ws_mulf(x2,aa,bb,mulscratch)
      _x_ws_mulf(tmp,constant,e,mulscratch) _x_ws_addf(tmp,aa,tmp)
      _x_ws_mulf(z2,e,tmp,mulscratch)
      bit_index-=1
   }
   _x_ws_cswap(x2,x3,swap) _x_ws_cswap(z2,z3,swap)
   _x_ws_copyf(inv,z2)
   i=253
   while i>=0 {
      _x_ws_mulf(inv,inv,inv,mulscratch)
      if i!=2&&i!=4 { _x_ws_mulf(inv,inv,z2,mulscratch) }
      i-=1
   }
   _x_ws_mulf(x2,x2,inv,mulscratch)
   _x_ws_carry(x2) _x_ws_carry(x2) _x_ws_carry(x2)
   mut round=0
   while round<2 {
      _x_ws_wr(m,0,_x_ws_rd(x2,0)-0xffed)
      i=1
      while i<15 {
         _x_ws_wr(m,i,_x_ws_rd(x2,i)-0xffff-((_x_ws_rd(m,i-1)>>16)&1))
         _x_ws_wr(m,i-1,_x_ws_rd(m,i-1)&0xffff)
         i+=1
      }
      _x_ws_wr(m,15,_x_ws_rd(x2,15)-0x7fff-((_x_ws_rd(m,14)>>16)&1))
      def borrow=(_x_ws_rd(m,15)>>16)&1
      _x_ws_wr(m,14,_x_ws_rd(m,14)&0xffff)
      _x_ws_cswap(x2,m,1-borrow)
      round+=1
   }
   mut list<int> out=zero_list(32)
   i=0
   while i<16 { out[2*i]=_x_ws_rd(x2,i)&255 out[2*i+1]=(_x_ws_rd(x2,i)>>8)&255 i+=1 }
   rt_secure_zero_raw(workspace,20*128+31*8)
   free(workspace)
   out
}

;; RFC 7748 X25519 byte API.
;; References:
;; - RFC 7748 §5 (Montgomery ladder, decode/encode), §6 (clamping, low order)
;; - RFC 8446 §4.2.8 (TLS 1.3 key_share uses X25519 with all-zero rejection)
fn _x_u8_at(any x, int i) int {
   ;; load8() truncates list<int> past a short inline window; index directly.
   if is_list(x) { return int(x[i]) & 255 }
   load8(x, i) & 255
}

fn _x_as_u8(any x, int want=0) list {
   mut out = []
   if is_list(x) || is_bytes(x) || is_str(x) {
      ;; Reject a wrong-sized input before copying it into a new buffer.
      if want > 0 && x.len != want { return [] }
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
   mut kb = x25519_clamp(priv)
   def ub = _x_as_u8(pub, 32)
   if kb.len != 32 { return [] }
   if ub.len != 32 { _=_x_wipe_bytes(kb) return [] }
   ub[31] = int(ub[31]) & 127
   def p = _x_p()
   def u = mod(_x_le_to_z(ub), p)
   if x25519_is_low_order(u) { _=_x_wipe_bytes(kb) return [] }
   def out = _x_ws_ladder(kb, ub)
   _=_x_wipe_bytes(kb)
   if out.len!=32 { return [] }
   mut nonzero=0
   mut i=0
   while i<32 { nonzero=nonzero|(int(out[i])&255) i+=1 }
   if nonzero==0 { return [] }
   out
}

fn x25519_derive_shared(any priv, any pub) list {
   x25519_scalarmult(priv, pub)
}

fn x25519_public_key(any priv) list {
   "X25519(clamp(priv), 9), the RFC 7748 §6.1 base point."
   mut kb=x25519_clamp(priv)
   if kb.len!=32 { return [] }
   mut base = []
   mut i = 0
   while i < 32 { base = base.append(0)  i += 1 }
   base[0] = 9
   def public_key=_x_ws_ladder(kb, base)
   _=_x_wipe_bytes(kb)
   public_key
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

@verified
@constant_time
fn v_x25519_cswap_word_ct(int a, int b, int bit) list<int> {
   def m = 0 - (bit & 1)
   def diff = (a ^ b) & m
   [a ^ diff, b ^ diff]
}

@verified
@constant_time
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

@verified
@constant_time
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

#main {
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
   assert(total == passed, "x25519 verified vectors")
   print("✓ core.math.public_key.ecc.montgomery passed " + to_str(passed) + "/" + to_str(total))
}
