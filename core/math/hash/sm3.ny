;; Native SM3 digest (GB/T 32905-2016) and HMAC-SM3.
;; Keywords: pure Ny SM3 hash HMAC password compatibility
module core.math.hash.sm3(sm3_bytes, sm3_hex, sm3_hmac)
use core

def int _MASK32 = 0xffffffff
fn _sm3_rot(int x, int n) int {
   def bits = n & 31
   if bits == 0 { return x & _MASK32 }
   ((x << bits) | ((x & _MASK32) >> (32 - bits))) & _MASK32
}
fn _p0(int x) int { (x ^ _sm3_rot(x, 9) ^ _sm3_rot(x, 17)) & _MASK32 }
fn _p1(int x) int { (x ^ _sm3_rot(x, 15) ^ _sm3_rot(x, 23)) & _MASK32 }
fn _sm3_byte(any data, int index) int {
   if is_list(data) { return int(data[index]) & 255 }
   load8(data, index)
}

fn sm3_bytes(any data) list {
   "Compute the 256-bit SM3 digest as 32 unsigned bytes."
   if !is_list(data) && !is_str(data) && !is_bytes(data) { return [] }
   def n = data.len
   if n < 0 || n > 9223372036854775807 / 8 - 72 { return [] }
   def pad_len = (56 - ((n + 1) % 64) + 64) % 64
   def total = n + 1 + pad_len + 8
   def buf = zalloc(total)
   if !buf { return [] }
   mut i = 0
   while i < n {
      store8(buf, _sm3_byte(data, i), i)
      i += 1
   }
   store8(buf, 0x80, n)
   def len_bits = n * 8
   i = 0
   while i < 8 {
      store8(buf, (len_bits >> (i * 8)) & 255, total - 1 - i)
      i += 1
   }
   mut state = [0x7380166f,0x4914b2b9,0x172442d7,0xda8a0600,
                0xa96f30bc,0x163138aa,0xe38dee4d,0xb0fb0e4e]
   mut off = 0
   while off < total {
      mut W = list(68)
      __list_set_len(W, 68)
      i = 0
      while i < 16 {
         def pos = off + i * 4
         W[i] = (load8(buf, pos) << 24) | (load8(buf, pos + 1) << 16) |
             (load8(buf, pos + 2) << 8) | load8(buf, pos + 3)
         i += 1
      }
      while i < 68 {
         W[i] = (_p1(int(W[i - 16]) ^ int(W[i - 9]) ^ _sm3_rot(int(W[i - 3]), 15)) ^
              _sm3_rot(int(W[i - 13]), 7) ^ int(W[i - 6])) & _MASK32
         i += 1
      }
      mut A = int(state[0])
      mut B = int(state[1])
      mut C = int(state[2])
      mut D = int(state[3])
      mut E = int(state[4])
      mut F = int(state[5])
      mut G = int(state[6])
      mut H = int(state[7])
      i = 0
      while i < 64 {
         def t = i < 16 ? 0x79cc4519 : 0x7a879d8a
         def Ar = _sm3_rot(A, 12)
         def ss1 = _sm3_rot((Ar + E + _sm3_rot(t, i)) & _MASK32, 7)
         def ss2 = ss1 ^ Ar
         def ff = i < 16 ? (A ^ B ^ C) : ((A & B) | (A & C) | (B & C))
         def gg = i < 16 ? (E ^ F ^ G) : ((E & F) | ((~E) & G))
         def tt1 = (ff + D + ss2 + (int(W[i]) ^ int(W[i + 4]))) & _MASK32
         def tt2 = (gg + H + ss1 + int(W[i])) & _MASK32
         D = C
         C = _sm3_rot(B, 9)
         B = A
         A = tt1
         H = G
         G = _sm3_rot(F, 19)
         F = E
         E = _p0(tt2)
         i += 1
      }
      def int a0 = int(state[0])
      def int a1 = int(state[1])
      def int a2 = int(state[2])
      def int a3 = int(state[3])
      def int a4 = int(state[4])
      def int a5 = int(state[5])
      def int a6 = int(state[6])
      def int a7 = int(state[7])
      state[0] = a0 ^ int(A)
      state[1] = a1 ^ int(B)
      state[2] = a2 ^ int(C)
      state[3] = a3 ^ int(D)
      state[4] = a4 ^ int(E)
      state[5] = a5 ^ int(F)
      state[6] = a6 ^ int(G)
      state[7] = a7 ^ int(H)
      off += 64
   }
   free(buf)
   mut out = list(32)
   __list_set_len(out, 32)
   i = 0
   while i < 8 {
      def v = int(state[i])
      out[i * 4] = (v >> 24) & 255
      out[i * 4 + 1] = (v >> 16) & 255
      out[i * 4 + 2] = (v >> 8) & 255
      out[i * 4 + 3] = v & 255
      i += 1
   }
   out
}

fn sm3_hex(any data) str { sm3_bytes(data).hex }

fn sm3_hmac(any key, any message) list {
   "Compute HMAC-SM3 without external crypto libraries."
   if (!is_list(key) && !is_str(key) && !is_bytes(key)) ||
      (!is_list(message) && !is_str(message) && !is_bytes(message)) { return [] }
   mut k = list(0)
   if key.len > 64 { k = sm3_bytes(key) }
   else {
      mut i = 0
      while i < key.len { k = k.append(_sm3_byte(key, i)) i += 1 }
   }
   mut inner = list(0)
   mut outer = list(0)
   mut i = 0
   while i < 64 {
      def b = i < k.len ? int(k[i]) : 0
      inner = inner.append(b ^ 0x36)
      outer = outer.append(b ^ 0x5c)
      i += 1
   }
   i = 0
   while i < message.len { inner = inner.append(_sm3_byte(message, i)) i += 1 }
   def digest = sm3_bytes(inner)
   i = 0
   while i < digest.len { outer = outer.append(int(digest[i])) i += 1 }
   sm3_bytes(outer)
}

#main {
   assert_eq(sm3_hex(""), "1ab21d8355cfa17f8e61194831e81a8f22bec8c728fefb747ed035eb5082aa2b", "SM3 empty")
   assert_eq(sm3_hex("abc"), "66c7f0f462eeedd9d1f2d46bdc10e4e24167c4875cf2f7a2297da02b8f4ba8e0", "SM3 abc")
   print("native SM3 vectors passed")
}
