;; Keywords: crypto yescrypt native password hash crypt
;; yescrypt is a password-based key derivation function (KDF).
module core.math.password.yescrypt(crypt_yescrypt, crypt_yescrypt_salt, yescrypt_checksalt, yescrypt_encode64, yescrypt_decode64)
use core
use core.str as str
use core.math.hash as hash

def int _YESCRYPT_WORD_MASK = 0xFFFFFFFF
def _YESCRYPT_BASE64_ALPHABET = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"

fn _yescrypt_rot(int x, int n) int { ((x << n) | (x >> (32 - n))) & _YESCRYPT_WORD_MASK }

fn _salsa(ptr buf, int rounds) int {
   mut x0 = load32(buf, 0) & _YESCRYPT_WORD_MASK
   mut x5 = load32(buf, 4) & _YESCRYPT_WORD_MASK
   mut x10 = load32(buf, 8) & _YESCRYPT_WORD_MASK
   mut x15 = load32(buf, 12) & _YESCRYPT_WORD_MASK
   mut x4 = load32(buf, 16) & _YESCRYPT_WORD_MASK
   mut x9 = load32(buf, 20) & _YESCRYPT_WORD_MASK
   mut x14 = load32(buf, 24) & _YESCRYPT_WORD_MASK
   mut x3 = load32(buf, 28) & _YESCRYPT_WORD_MASK
   mut x8 = load32(buf, 32) & _YESCRYPT_WORD_MASK
   mut x13 = load32(buf, 36) & _YESCRYPT_WORD_MASK
   mut x2 = load32(buf, 40) & _YESCRYPT_WORD_MASK
   mut x7 = load32(buf, 44) & _YESCRYPT_WORD_MASK
   mut x12 = load32(buf, 48) & _YESCRYPT_WORD_MASK
   mut x1 = load32(buf, 52) & _YESCRYPT_WORD_MASK
   mut x6 = load32(buf, 56) & _YESCRYPT_WORD_MASK
   mut x11 = load32(buf, 60) & _YESCRYPT_WORD_MASK
   mut j = 0
   while j < rounds / 2 {
      x4 = (x4 ^ _yescrypt_rot(((x0 + x12) & _YESCRYPT_WORD_MASK), 7)) & _YESCRYPT_WORD_MASK
      x8 = (x8 ^ _yescrypt_rot(((x4 + x0) & _YESCRYPT_WORD_MASK), 9)) & _YESCRYPT_WORD_MASK
      x12 = (x12 ^ _yescrypt_rot(((x8 + x4) & _YESCRYPT_WORD_MASK), 13)) & _YESCRYPT_WORD_MASK
      x0 = (x0 ^ _yescrypt_rot(((x12 + x8) & _YESCRYPT_WORD_MASK), 18)) & _YESCRYPT_WORD_MASK
      x9 = (x9 ^ _yescrypt_rot(((x5 + x1) & _YESCRYPT_WORD_MASK), 7)) & _YESCRYPT_WORD_MASK
      x13 = (x13 ^ _yescrypt_rot(((x9 + x5) & _YESCRYPT_WORD_MASK), 9)) & _YESCRYPT_WORD_MASK
      x1 = (x1 ^ _yescrypt_rot(((x13 + x9) & _YESCRYPT_WORD_MASK), 13)) & _YESCRYPT_WORD_MASK
      x5 = (x5 ^ _yescrypt_rot(((x1 + x13) & _YESCRYPT_WORD_MASK), 18)) & _YESCRYPT_WORD_MASK
      x14 = (x14 ^ _yescrypt_rot(((x10 + x6) & _YESCRYPT_WORD_MASK), 7)) & _YESCRYPT_WORD_MASK
      x2 = (x2 ^ _yescrypt_rot(((x14 + x10) & _YESCRYPT_WORD_MASK), 9)) & _YESCRYPT_WORD_MASK
      x6 = (x6 ^ _yescrypt_rot(((x2 + x14) & _YESCRYPT_WORD_MASK), 13)) & _YESCRYPT_WORD_MASK
      x10 = (x10 ^ _yescrypt_rot(((x6 + x2) & _YESCRYPT_WORD_MASK), 18)) & _YESCRYPT_WORD_MASK
      x3 = (x3 ^ _yescrypt_rot(((x15 + x11) & _YESCRYPT_WORD_MASK), 7)) & _YESCRYPT_WORD_MASK
      x7 = (x7 ^ _yescrypt_rot(((x3 + x15) & _YESCRYPT_WORD_MASK), 9)) & _YESCRYPT_WORD_MASK
      x11 = (x11 ^ _yescrypt_rot(((x7 + x3) & _YESCRYPT_WORD_MASK), 13)) & _YESCRYPT_WORD_MASK
      x15 = (x15 ^ _yescrypt_rot(((x11 + x7) & _YESCRYPT_WORD_MASK), 18)) & _YESCRYPT_WORD_MASK
      x1 = (x1 ^ _yescrypt_rot(((x0 + x3) & _YESCRYPT_WORD_MASK), 7)) & _YESCRYPT_WORD_MASK
      x2 = (x2 ^ _yescrypt_rot(((x1 + x0) & _YESCRYPT_WORD_MASK), 9)) & _YESCRYPT_WORD_MASK
      x3 = (x3 ^ _yescrypt_rot(((x2 + x1) & _YESCRYPT_WORD_MASK), 13)) & _YESCRYPT_WORD_MASK
      x0 = (x0 ^ _yescrypt_rot(((x3 + x2) & _YESCRYPT_WORD_MASK), 18)) & _YESCRYPT_WORD_MASK
      x6 = (x6 ^ _yescrypt_rot(((x5 + x4) & _YESCRYPT_WORD_MASK), 7)) & _YESCRYPT_WORD_MASK
      x7 = (x7 ^ _yescrypt_rot(((x6 + x5) & _YESCRYPT_WORD_MASK), 9)) & _YESCRYPT_WORD_MASK
      x4 = (x4 ^ _yescrypt_rot(((x7 + x6) & _YESCRYPT_WORD_MASK), 13)) & _YESCRYPT_WORD_MASK
      x5 = (x5 ^ _yescrypt_rot(((x4 + x7) & _YESCRYPT_WORD_MASK), 18)) & _YESCRYPT_WORD_MASK
      x11 = (x11 ^ _yescrypt_rot(((x10 + x9) & _YESCRYPT_WORD_MASK), 7)) & _YESCRYPT_WORD_MASK
      x8 = (x8 ^ _yescrypt_rot(((x11 + x10) & _YESCRYPT_WORD_MASK), 9)) & _YESCRYPT_WORD_MASK
      x9 = (x9 ^ _yescrypt_rot(((x8 + x11) & _YESCRYPT_WORD_MASK), 13)) & _YESCRYPT_WORD_MASK
      x10 = (x10 ^ _yescrypt_rot(((x9 + x8) & _YESCRYPT_WORD_MASK), 18)) & _YESCRYPT_WORD_MASK
      x12 = (x12 ^ _yescrypt_rot(((x15 + x14) & _YESCRYPT_WORD_MASK), 7)) & _YESCRYPT_WORD_MASK
      x13 = (x13 ^ _yescrypt_rot(((x12 + x15) & _YESCRYPT_WORD_MASK), 9)) & _YESCRYPT_WORD_MASK
      x14 = (x14 ^ _yescrypt_rot(((x13 + x12) & _YESCRYPT_WORD_MASK), 13)) & _YESCRYPT_WORD_MASK
      x15 = (x15 ^ _yescrypt_rot(((x14 + x13) & _YESCRYPT_WORD_MASK), 18)) & _YESCRYPT_WORD_MASK
      j += 1
   }
   store32(buf, (load32(buf, 0) + x0) & _YESCRYPT_WORD_MASK, 0)
   store32(buf, (load32(buf, 4) + x5) & _YESCRYPT_WORD_MASK, 4)
   store32(buf, (load32(buf, 8) + x10) & _YESCRYPT_WORD_MASK, 8)
   store32(buf, (load32(buf, 12) + x15) & _YESCRYPT_WORD_MASK, 12)
   store32(buf, (load32(buf, 16) + x4) & _YESCRYPT_WORD_MASK, 16)
   store32(buf, (load32(buf, 20) + x9) & _YESCRYPT_WORD_MASK, 20)
   store32(buf, (load32(buf, 24) + x14) & _YESCRYPT_WORD_MASK, 24)
   store32(buf, (load32(buf, 28) + x3) & _YESCRYPT_WORD_MASK, 28)
   store32(buf, (load32(buf, 32) + x8) & _YESCRYPT_WORD_MASK, 32)
   store32(buf, (load32(buf, 36) + x13) & _YESCRYPT_WORD_MASK, 36)
   store32(buf, (load32(buf, 40) + x2) & _YESCRYPT_WORD_MASK, 40)
   store32(buf, (load32(buf, 44) + x7) & _YESCRYPT_WORD_MASK, 44)
   store32(buf, (load32(buf, 48) + x12) & _YESCRYPT_WORD_MASK, 48)
   store32(buf, (load32(buf, 52) + x1) & _YESCRYPT_WORD_MASK, 52)
   store32(buf, (load32(buf, 56) + x6) & _YESCRYPT_WORD_MASK, 56)
   store32(buf, (load32(buf, 60) + x11) & _YESCRYPT_WORD_MASK, 60)
   0
}

;; Reference mode PWX constants: 6 rounds, 4 gathers, 2-way lookup,
;; three 4096-byte S-boxes. Context entries are byte offsets within S and w.
fn _pwx(ptr B, ptr S, list ctx) int {
   mut s0 = int(ctx[0])
   mut s1 = int(ctx[1])
   mut s2 = int(ctx[2])
   mut w = int(ctx[3])
   mut round = 0
   while round < 6 {
      mut j = 0
      while j < 4 {
         def xl = load32(B, j * 16)
         def xh = load32(B, j * 16 + 4)
         def a_off = xl & 4080
         def b_off = xh & 4080
         mut k = 0
         while k < 2 {
            def x_lo = load32(B, j * 16 + k * 8)
            def x_hi = load32(B, j * 16 + k * 8 + 4)
            ;; Multiply two 32-bit unsigned integers into two 32-bit halves.
            ;; The intermediates fit signed 64-bit Ny registers.
            def low_product = (x_hi & 65535) * (x_lo & 65535)
            def cross = (x_hi >> 16) * (x_lo & 65535) + (x_lo >> 16) * (x_hi & 65535)
            def t = low_product + ((cross & 65535) << 16)
            def lo = t & _YESCRYPT_WORD_MASK
            def hi = (((x_hi >> 16) * (x_lo >> 16)) + (cross >> 16) + (t >> 32)) & _YESCRYPT_WORD_MASK
            def s0lo = load32(S, s0 + a_off + k * 8)
            def s0hi = load32(S, s0 + a_off + k * 8 + 4)
            def sum = lo + s0lo
            def outlo = ((sum & _YESCRYPT_WORD_MASK) ^ load32(S, s1 + b_off + k * 8)) & _YESCRYPT_WORD_MASK
            def outhi = ((hi + s0hi + (sum >> 32)) ^ load32(S, s1 + b_off + k * 8 + 4)) & _YESCRYPT_WORD_MASK
            store32(B, outlo, j * 16 + k * 8)
            store32(B, outhi, j * 16 + k * 8 + 4)
            if round > 0 && round < 5 {
               store32(S, outlo, s2 + w * 8)
               store32(S, outhi, s2 + w * 8 + 4)
               w += 1
            }
            k += 1
         }
         j += 1
      }
      round += 1
   }
   ctx[0] = s2
   ctx[1] = s0
   ctx[2] = s1
   ctx[3] = w & 511
   0
}

;; XOR two byte ranges in place. Process 64-bit words only when the pointers
;; can be aligned together; retain byte accesses for arbitrary alignment.
fn _xor_mem(ptr dst, ptr src, int length) int {
   def int dst_addr = int(dst)
   def int src_addr = int(src)
   mut off = 0
   if ((dst_addr ^ src_addr) & 7) == 0 {
      while off < length && ((dst_addr + off) & 7) != 0 {
         store8(dst, load8(dst, off) ^ load8(src, off), off)
         off += 1
      }
      while off + 8 <= length {
         store64(dst, load64(dst, off) ^ load64(src, off), off)
         off += 8
      }
   }
   while off < length {
      store8(dst, load8(dst, off) ^ load8(src, off), off)
      off += 1
   }
   0
}

fn _blockmix_pwx(ptr X, int r, ptr S, list ctx, ptr z) int {
   def blocks = 2 * r
   __copy_mem(z, X + (blocks - 1) * 64, 64)
   mut i = 0
   while i < blocks {
      if blocks > 1 {
         _xor_mem(z, X + i * 64, 64)
      }
      _pwx(z, S, ctx)
      __copy_mem(X + i * 64, z, 64)
      i += 1
   }
   _salsa(X + (blocks - 1) * 64, 2)
   0
}

fn _blockmix_salsa(ptr X, ptr Y, int r, ptr z) int {
   def blocks = r * 2
   __copy_mem(z, X + (blocks - 1) * 64, 64)
   mut i = 0
   while i < blocks {
      _xor_mem(z, X + i * 64, 64)
      _salsa(z, 8)
      __copy_mem(Y + i * 64, z, 64)
      i += 1
   }
   i = 0
   while i < r {
      __copy_mem(X + i * 64, Y + 2 * i * 64, 64)
      __copy_mem(X + (i + r) * 64, Y + (2 * i + 1) * 64, 64)
      i += 1
   }
   0
}

fn _integerify(ptr X, int r) int {
   ;; Only the lower 32 bits matter for the supported N <= 2^20.
   load32(X, (2 * r - 1) * 64)
}

fn _wrap(int x, int i) int {
   mut n = 1
   while n * 2 <= i { n *= 2 }
   (x & (n - 1)) + (i - n)
}

fn _shuffle_in(ptr X, ptr B, int r) int {
   mut segment = 0
   while segment < 2 * r {
      mut i = 0
      while i < 16 {
         store32(X, load32(B, segment * 64 + (i * 5 % 16) * 4), segment * 64 + i * 4)
         i += 1
      }
      segment += 1
   }
   0
}

fn _shuffle_out(ptr B, ptr X, int r) int {
   mut segment = 0
   while segment < 2 * r {
      mut i = 0
      while i < 16 {
         store32(B, load32(X, segment * 64 + i * 4), segment * 64 + (i * 5 % 16) * 4)
         i += 1
      }
      segment += 1
   }
   0
}

fn _smix1(ptr B, int r, int N, bool rw, ptr V, ptr S, any ctx) bool {
   def block_bytes = 128 * r
   def X = malloc(block_bytes)
   def Y = malloc(block_bytes)
   def z = malloc(64)
   if !X || !Y || !z {
      if X { free(X) }
      if Y { free(Y) }
      if z { free(z) }
      return false
   }
   _shuffle_in(X, B, r)
   mut i = 0
   while i < N {
      __copy_mem(V + i * block_bytes, X, block_bytes)
      if rw && i > 1 {
         def j = _wrap(_integerify(X, r), i)
         _xor_mem(X, V + j * block_bytes, block_bytes)
      }
      if ctx != nil { _blockmix_pwx(X, r, S, ctx, z) }
      else { _blockmix_salsa(X, Y, r, z) }
      i += 1
   }
   _shuffle_out(B, X, r)
   memset(X, 0, block_bytes)
   memset(Y, 0, block_bytes)
   memset(z, 0, 64)
   free(X, Y, z)
   true
}

fn _smix2(ptr B, int r, int N, int loops, bool rw, ptr V, ptr S, any ctx) bool {
   if loops == 0 { return true }
   def block_bytes = 128 * r
   def X = malloc(block_bytes)
   def Y = malloc(block_bytes)
   def z = malloc(64)
   if !X || !Y || !z {
      if X { free(X) }
      if Y { free(Y) }
      if z { free(z) }
      return false
   }
   _shuffle_in(X, B, r)
   mut i = 0
   while i < loops {
      def j = _integerify(X, r) & (N - 1)
      _xor_mem(X, V + j * block_bytes, block_bytes)
      if rw { __copy_mem(V + j * block_bytes, X, block_bytes) }
      if ctx != nil { _blockmix_pwx(X, r, S, ctx, z) }
      else { _blockmix_salsa(X, Y, r, z) }
      i += 1
   }
   _shuffle_out(B, X, r)
   memset(X, 0, block_bytes)
   memset(Y, 0, block_bytes)
   memset(z, 0, 64)
   free(X, Y, z)
   true
}

;; PBKDF2-HMAC-SHA256 with one iteration and arbitrary digest count.
fn _yescrypt_pbkdf2_once(any password, any salt, int salt_length, int count) ptr {
   def output = malloc(count + 1)
   if !output { return 0 }
   mut bytes input = bytes(salt_length + 4)
   mut i = 0
   while i < salt_length {
      store8(input, is_list(salt) ? int(salt[i]) : load8(salt, i), i)
      i += 1
   }
   mut pos = 0
   mut counter = 1
   while pos < count {
      store8(input, (counter >> 24) & 255, salt_length)
      store8(input, (counter >> 16) & 255, salt_length + 1)
      store8(input, (counter >> 8) & 255, salt_length + 2)
      store8(input, counter & 255, salt_length + 3)
      def digest = hash.sha256_hmac_bytes(password, input)
      mut j = 0
      while j < 32 && pos < count {
         store8(output, load8(digest, j), pos)
         pos += 1
         j += 1
      }
      counter += 1
   }
   output
}

fn _kdf_body(any password, list salt, int N, int r, bool prehash) list {
   def block_bytes = 128 * r
   def passwd = hash.sha256_hmac_bytes(prehash ? "yescrypt-prehash" : "yescrypt", password)
   def B = _yescrypt_pbkdf2_once(passwd, salt, salt.len, block_bytes)
   if !B { return [] }
   def V = malloc(block_bytes * N)
   def S = malloc(12288)
   if !V || !S {
      if V { free(V) }
      if S { free(S) }
      free(B)
      return []
   }
   mut bytes key = bytes(32)
   mut i = 0
   while i < 32 { store8(key, load8(B, i), i) i += 1 }
   mut failed = !_smix1(B, 1, 96, false, S, 0, nil)
   if !failed {
      mut bytes final64 = bytes(64)
      i = 0
      while i < 64 {
         store8(final64, load8(B, block_bytes - 64 + i), i)
         i += 1
      }
      key = hash.sha256_hmac_bytes(final64, key)
      def ctx = [8192, 4096, 0, 0]
      if !_smix1(B, r, N, true, V, S, ctx) { failed = true }
      if !failed {
         mut loops = (N + 2) / 3
         if (loops & 1) != 0 { loops += 1 }
         if !_smix2(B, r, N, loops, true, V, S, ctx) { failed = true }
      }
   }
   mut result = list(0)
   if !failed {
      def derived = _yescrypt_pbkdf2_once(key, B, block_bytes, 32)
      if derived {
         i = 0
         mut bytes intermediate = bytes(32)
         while i < 32 {
            store8(intermediate, load8(derived, i), i)
            i += 1
         }
         if prehash {
            i = 0
            while i < 32 { result = result.append(load8(intermediate, i)) i += 1 }
         } else {
            def clientkey = hash.sha256_hmac_bytes(intermediate, "Client Key")
            result = hash.sha256(clientkey)
         }
         memset(derived, 0, 32)
         free(derived)
      }
   }
   memset(B, 0, block_bytes)
   memset(V, 0, block_bytes * N)
   memset(S, 0, 12288)
   free(B, V, S)
   result
}

fn _yescrypt_kdf(str password, list salt, int N, int r, int max_mem=134217728) list {
   if N < 4 || (N & (N - 1)) != 0 || r < 1 || r > max_mem / 128 ||
   N > max_mem / (128 * r) { return [] }
   if N >= 256 && N * r >= 131072 {
      def prehash = _kdf_body(password, salt, N / 64, r, true)
      if prehash.len != 32 { return [] }
      return _kdf_body(prehash, salt, N, r, false)
   }
   _kdf_body(password, salt, N, r, false)
}

fn _yescrypt_decode6(int ch) int {
   mut i = 0
   while i < 64 { if load8(_YESCRYPT_BASE64_ALPHABET, i) == ch { return i } i += 1 }
   -1
}

;; yescrypt integer settings are compact variable-length integers. They
;; reserve the first 48 radix-64 characters for one-byte encodings.
fn _decode_uint(str setting, int pos, int minvalue) list {
   if pos >= setting.len { return [-1, pos] }
   mut start = 0
   mut end = 47
   mut chars = 1
   mut bits = 0
   mut c = _yescrypt_decode6(load8(setting, pos))
   pos += 1
   if c < 0 { return [-1, pos] }
   mut value = minvalue
   ;; ny-fmt: accept NYAUD1107 reason end grows monotonically and chars bounds this loop to six passes.
   while c > end {
      value += (end + 1 - start) << bits
      start = end + 1
      end = start + (62 - end) / 2
      chars += 1
      bits += 6
      if chars > 6 { return [-1, pos] }
   }
   value += (c - start) << bits
   while chars > 1 {
      if pos >= setting.len { return [-1, pos] }
      c = _yescrypt_decode6(load8(setting, pos))
      pos += 1
      if c < 0 { return [-1, pos] }
      bits -= 6
      value += c << bits
      chars -= 1
   }
   [value, pos]
}

fn _yescrypt_decode_salt(str s) list {
   if s.len % 4 == 1 { return [] }
   mut out = list(0)
   mut bits = 0
   mut value = 0
   mut i = 0
   while i < s.len {
      def d = _yescrypt_decode6(load8(s, i))
      if d < 0 { return [] }
      value = value | (d << bits)
      bits += 6
      if bits >= 8 {
         out = out.append(value & 255)
         value = value >> 8
         bits -= 8
      }
      i += 1
   }
   if value != 0 { return [] }
   out
}

fn _yescrypt_encode64(list data) str {
   mut out = str.Builder(data.len * 4 / 3 + 2)
   mut bits = 0
   mut value = 0
   mut i = 0
   while i < data.len {
      value = value | (int(data[i]) << bits)
      bits += 8
      while bits >= 6 {
         out = str.builder_append_byte(out, load8(_YESCRYPT_BASE64_ALPHABET, value & 63))
         value = value >> 6
         bits -= 6
      }
      i += 1
   }
   if bits > 0 { out = str.builder_append_byte(out, load8(_YESCRYPT_BASE64_ALPHABET, value & 63)) }
   def res = str.builder_to_str(out)
   str.builder_free(out)
   res
}

fn yescrypt_encode64(list data) str {
   "Encode binary bytes with yescrypt's little-endian crypt64 alphabet."
   _yescrypt_encode64(data)
}

fn yescrypt_decode64(str encoded) list {
   "Decode yescrypt crypt64 binary bytes; rejects malformed encodings."
   _yescrypt_decode_salt(encoded)
}

fn crypt_yescrypt(str password, str setting) str {
   "Hash a libxcrypt $y$ yescrypt setting(default RW flavor, p=1, t=0)."
   if !str.startswith(setting, "$y$") { return "" }
   def flavor = _decode_uint(setting, 3, 0)
   if int(flavor[0]) != 47 { return "" } ;; yescrypt RW default flavor 0xb6.
   def cost = _decode_uint(setting, int(flavor[1]), 1)
   if cost[0] < 2 || cost[0] > 20 { return "" }
   def block = _decode_uint(setting, int(cost[1]), 1)
   if block[0] < 1 { return "" }
   def pos = int(block[1])
   if pos >= setting.len || load8(setting, pos) != 36 { return "" }
   mut end = pos + 1
   while end < setting.len && load8(setting, end) != 36 {
      if _yescrypt_decode6(load8(setting, end)) < 0 { return "" }
      end += 1
   }
   if end == pos + 1 || end - pos - 1 > 86 { return "" }
   def salt = _yescrypt_decode_salt(str.str_slice(setting, pos + 1, end))
   if salt.len < 1 || salt.len > 64 { return "" }
   def key = _yescrypt_kdf(password, salt, 1 << int(cost[0]), int(block[0]))
   if key.len != 32 { return "" }
   str.str_slice(setting, 0, end) + "$" + _yescrypt_encode64(key)
}

fn yescrypt_checksalt(str setting) bool {
   "Check a native-supported yescrypt RW setting without computing a KDF."
   if !str.startswith(setting, "$y$") { return false }
   def flavor = _decode_uint(setting, 3, 0)
   if int(flavor[0]) != 47 { return false }
   def cost = _decode_uint(setting, int(flavor[1]), 1)
   if cost[0] < 2 || cost[0] > 20 { return false }
   def block = _decode_uint(setting, int(cost[1]), 1)
   if block[0] < 1 { return false }
   def pos = int(block[1])
   if pos >= setting.len || load8(setting, pos) != 36 { return false }
   mut end = pos + 1
   while end < setting.len && load8(setting, end) != 36 {
      if _yescrypt_decode6(load8(setting, end)) < 0 { return false }
      end += 1
   }
   if end == pos + 1 || end - pos - 1 > 86 { return false }
   def salt = _yescrypt_decode_salt(str.str_slice(setting, pos + 1, end))
   if salt.len < 1 || salt.len > 64 { return false }
   def r = int(block[0])
   r <= 134217728 / 128 && (1 << int(cost[0])) <= 134217728 / (128 * r)
}

fn crypt_yescrypt_salt(list entropy, int count=0) str {
   "Generate the standard $y$ yescrypt setting with 16-byte raw salt."
   if entropy.len < 16 { return "" }
   if count == 0 { count = 5 }
   if count < 1 || count > 11 { return "" }
   mut params = "j9T"
   if count == 1 { params = "j75" }
   elif count == 2 { params = "j85" }
   elif count == 3 { params = "j7T" }
   elif count == 4 { params = "j8T" }
   elif count >= 6 { params = "j" + str.str_slice(_YESCRYPT_BASE64_ALPHABET, count + 6, count + 7) + "T" }
   mut salt = list(0)
   mut i = 0
   while i < 16 { salt = salt.append(int(entropy[i])) i += 1 }
   "$y$" + params + "$" + _yescrypt_encode64(salt)
}
