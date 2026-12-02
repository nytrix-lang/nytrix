;; Keywords: native scrypt password hash yescrypt crypt compatibility
;; Native RFC 7914 scrypt KDF and libxcrypt $7$ setting encoding.
module core.math.password.scrypt(crypt_scrypt, scrypt_kdf, crypt_scrypt_salt)
use core
use core.str as str
use core.math.hash as hash

def int _SCRYPT_WORD_MASK = 0xFFFFFFFF
def _SCRYPT_BASE64_ALPHABET = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"

fn _scrypt_rot(int x, int bits) int { ((x << bits) | (x >> (32 - bits))) & _SCRYPT_WORD_MASK }

;; Salsa20/8 core: 16 words are held in native registers for the round body.
fn _salsa8(ptr buf) int {
   mut x0 = load32(buf, 0) & _SCRYPT_WORD_MASK
   mut x1 = load32(buf, 4) & _SCRYPT_WORD_MASK
   mut x2 = load32(buf, 8) & _SCRYPT_WORD_MASK
   mut x3 = load32(buf, 12) & _SCRYPT_WORD_MASK
   mut x4 = load32(buf, 16) & _SCRYPT_WORD_MASK
   mut x5 = load32(buf, 20) & _SCRYPT_WORD_MASK
   mut x6 = load32(buf, 24) & _SCRYPT_WORD_MASK
   mut x7 = load32(buf, 28) & _SCRYPT_WORD_MASK
   mut x8 = load32(buf, 32) & _SCRYPT_WORD_MASK
   mut x9 = load32(buf, 36) & _SCRYPT_WORD_MASK
   mut x10 = load32(buf, 40) & _SCRYPT_WORD_MASK
   mut x11 = load32(buf, 44) & _SCRYPT_WORD_MASK
   mut x12 = load32(buf, 48) & _SCRYPT_WORD_MASK
   mut x13 = load32(buf, 52) & _SCRYPT_WORD_MASK
   mut x14 = load32(buf, 56) & _SCRYPT_WORD_MASK
   mut x15 = load32(buf, 60) & _SCRYPT_WORD_MASK
   mut j = 0
   while j < 4 {
      x4 = (x4 ^ _scrypt_rot(((x0 + x12) & _SCRYPT_WORD_MASK), 7)) & _SCRYPT_WORD_MASK
      x8 = (x8 ^ _scrypt_rot(((x4 + x0) & _SCRYPT_WORD_MASK), 9)) & _SCRYPT_WORD_MASK
      x12 = (x12 ^ _scrypt_rot(((x8 + x4) & _SCRYPT_WORD_MASK), 13)) & _SCRYPT_WORD_MASK
      x0 = (x0 ^ _scrypt_rot(((x12 + x8) & _SCRYPT_WORD_MASK), 18)) & _SCRYPT_WORD_MASK
      x9 = (x9 ^ _scrypt_rot(((x5 + x1) & _SCRYPT_WORD_MASK), 7)) & _SCRYPT_WORD_MASK
      x13 = (x13 ^ _scrypt_rot(((x9 + x5) & _SCRYPT_WORD_MASK), 9)) & _SCRYPT_WORD_MASK
      x1 = (x1 ^ _scrypt_rot(((x13 + x9) & _SCRYPT_WORD_MASK), 13)) & _SCRYPT_WORD_MASK
      x5 = (x5 ^ _scrypt_rot(((x1 + x13) & _SCRYPT_WORD_MASK), 18)) & _SCRYPT_WORD_MASK
      x14 = (x14 ^ _scrypt_rot(((x10 + x6) & _SCRYPT_WORD_MASK), 7)) & _SCRYPT_WORD_MASK
      x2 = (x2 ^ _scrypt_rot(((x14 + x10) & _SCRYPT_WORD_MASK), 9)) & _SCRYPT_WORD_MASK
      x6 = (x6 ^ _scrypt_rot(((x2 + x14) & _SCRYPT_WORD_MASK), 13)) & _SCRYPT_WORD_MASK
      x10 = (x10 ^ _scrypt_rot(((x6 + x2) & _SCRYPT_WORD_MASK), 18)) & _SCRYPT_WORD_MASK
      x3 = (x3 ^ _scrypt_rot(((x15 + x11) & _SCRYPT_WORD_MASK), 7)) & _SCRYPT_WORD_MASK
      x7 = (x7 ^ _scrypt_rot(((x3 + x15) & _SCRYPT_WORD_MASK), 9)) & _SCRYPT_WORD_MASK
      x11 = (x11 ^ _scrypt_rot(((x7 + x3) & _SCRYPT_WORD_MASK), 13)) & _SCRYPT_WORD_MASK
      x15 = (x15 ^ _scrypt_rot(((x11 + x7) & _SCRYPT_WORD_MASK), 18)) & _SCRYPT_WORD_MASK
      x1 = (x1 ^ _scrypt_rot(((x0 + x3) & _SCRYPT_WORD_MASK), 7)) & _SCRYPT_WORD_MASK
      x2 = (x2 ^ _scrypt_rot(((x1 + x0) & _SCRYPT_WORD_MASK), 9)) & _SCRYPT_WORD_MASK
      x3 = (x3 ^ _scrypt_rot(((x2 + x1) & _SCRYPT_WORD_MASK), 13)) & _SCRYPT_WORD_MASK
      x0 = (x0 ^ _scrypt_rot(((x3 + x2) & _SCRYPT_WORD_MASK), 18)) & _SCRYPT_WORD_MASK
      x6 = (x6 ^ _scrypt_rot(((x5 + x4) & _SCRYPT_WORD_MASK), 7)) & _SCRYPT_WORD_MASK
      x7 = (x7 ^ _scrypt_rot(((x6 + x5) & _SCRYPT_WORD_MASK), 9)) & _SCRYPT_WORD_MASK
      x4 = (x4 ^ _scrypt_rot(((x7 + x6) & _SCRYPT_WORD_MASK), 13)) & _SCRYPT_WORD_MASK
      x5 = (x5 ^ _scrypt_rot(((x4 + x7) & _SCRYPT_WORD_MASK), 18)) & _SCRYPT_WORD_MASK
      x11 = (x11 ^ _scrypt_rot(((x10 + x9) & _SCRYPT_WORD_MASK), 7)) & _SCRYPT_WORD_MASK
      x8 = (x8 ^ _scrypt_rot(((x11 + x10) & _SCRYPT_WORD_MASK), 9)) & _SCRYPT_WORD_MASK
      x9 = (x9 ^ _scrypt_rot(((x8 + x11) & _SCRYPT_WORD_MASK), 13)) & _SCRYPT_WORD_MASK
      x10 = (x10 ^ _scrypt_rot(((x9 + x8) & _SCRYPT_WORD_MASK), 18)) & _SCRYPT_WORD_MASK
      x12 = (x12 ^ _scrypt_rot(((x15 + x14) & _SCRYPT_WORD_MASK), 7)) & _SCRYPT_WORD_MASK
      x13 = (x13 ^ _scrypt_rot(((x12 + x15) & _SCRYPT_WORD_MASK), 9)) & _SCRYPT_WORD_MASK
      x14 = (x14 ^ _scrypt_rot(((x13 + x12) & _SCRYPT_WORD_MASK), 13)) & _SCRYPT_WORD_MASK
      x15 = (x15 ^ _scrypt_rot(((x14 + x13) & _SCRYPT_WORD_MASK), 18)) & _SCRYPT_WORD_MASK
      j += 1
   }
   store32(buf, (load32(buf, 0) + x0) & _SCRYPT_WORD_MASK, 0)
   store32(buf, (load32(buf, 4) + x1) & _SCRYPT_WORD_MASK, 4)
   store32(buf, (load32(buf, 8) + x2) & _SCRYPT_WORD_MASK, 8)
   store32(buf, (load32(buf, 12) + x3) & _SCRYPT_WORD_MASK, 12)
   store32(buf, (load32(buf, 16) + x4) & _SCRYPT_WORD_MASK, 16)
   store32(buf, (load32(buf, 20) + x5) & _SCRYPT_WORD_MASK, 20)
   store32(buf, (load32(buf, 24) + x6) & _SCRYPT_WORD_MASK, 24)
   store32(buf, (load32(buf, 28) + x7) & _SCRYPT_WORD_MASK, 28)
   store32(buf, (load32(buf, 32) + x8) & _SCRYPT_WORD_MASK, 32)
   store32(buf, (load32(buf, 36) + x9) & _SCRYPT_WORD_MASK, 36)
   store32(buf, (load32(buf, 40) + x10) & _SCRYPT_WORD_MASK, 40)
   store32(buf, (load32(buf, 44) + x11) & _SCRYPT_WORD_MASK, 44)
   store32(buf, (load32(buf, 48) + x12) & _SCRYPT_WORD_MASK, 48)
   store32(buf, (load32(buf, 52) + x13) & _SCRYPT_WORD_MASK, 52)
   store32(buf, (load32(buf, 56) + x14) & _SCRYPT_WORD_MASK, 56)
   store32(buf, (load32(buf, 60) + x15) & _SCRYPT_WORD_MASK, 60)
   0
}

;; XOR two byte ranges in place. Use 64-bit words only when both pointers can
;; be aligned together; keep a byte prefix/tail for arbitrary ranges.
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

fn _mix(ptr x, int r, ptr y, ptr z) int {
   def blocks = r * 2
   __copy_mem(z, x + (blocks - 1) * 64, 64)
   mut i = 0
   while i < blocks {
      _xor_mem(z, x + i * 64, 64)
      _salsa8(z)
      def dest = (i / 2 + (i % 2 == 0 ? 0 : r)) * 64
      __copy_mem(y + dest, z, 64)
      i += 1
   }
   __copy_mem(x, y, blocks * 64)
   0
}

fn _romix(ptr x, int N, int r) bool {
   def block_bytes = 128 * r
   def memory = malloc(N * block_bytes)
   def y = malloc(block_bytes)
   def z = malloc(64)
   if !memory || !y || !z {
      if memory { free(memory) }
      if y { free(y) }
      if z { free(z) }
      return false
   }
   mut i = 0
   while i < N {
      __copy_mem(memory + i * block_bytes, x, block_bytes)
      _mix(x, r, y, z)
      i += 1
   }
   i = 0
   while i < N {
      def index = load32(x, (2 * r - 1) * 64) & (N - 1)
      _xor_mem(x, memory + index * block_bytes, block_bytes)
      _mix(x, r, y, z)
      i += 1
   }
   memset(memory, 0, N * block_bytes)
   memset(y, 0, block_bytes)
   memset(z, 0, 64)
   free(memory, y, z)
   true
}

;; PBKDF2 with HMAC-SHA256 and exactly one iteration. Scrypt invokes it
;; twice with variable output lengths, unlike the 32-byte core PBKDF2 helper.
fn _scrypt_pbkdf2_once(str password, any salt, int salt_len, int count) ptr {
   def out = malloc(count + 1)
   if !out { return 0 }
   mut bytes input = bytes(salt_len + 4)
   mut i = 0
   while i < salt_len { store8(input, load8(salt, i), i) i += 1 }
   mut block = 1
   mut pos = 0
   while pos < count {
      store8(input, (block >> 24) & 255, salt_len)
      store8(input, (block >> 16) & 255, salt_len + 1)
      store8(input, (block >> 8) & 255, salt_len + 2)
      store8(input, block & 255, salt_len + 3)
      def digest = hash.sha256_hmac_bytes(password, input)
      mut j = 0
      while j < 32 && pos < count {
         store8(out, load8(digest, j), pos)
         pos += 1
         j += 1
      }
      block += 1
   }
   out
}

fn scrypt_kdf(str password, any salt, int N, int r, int p, int out_len=32, int max_mem=134217728) list {
   "Derive scrypt key bytes using native Ny Salsa20/8 ROMix and PBKDF2."
   if N < 2 || (N & (N - 1)) != 0 || r < 1 || p < 1 || out_len < 1 || out_len > 4096 ||
   max_mem <= 0 || r > max_mem / 128 || N > max_mem / (128 * r) || p > max_mem / (128 * r) {
      return []
   }
   def block_bytes = 128 * r
   def total = block_bytes * p
   def B = _scrypt_pbkdf2_once(password, salt, salt.len, total)
   if !B { return [] }
   mut i = 0
   mut failed = false
   while i < p {
      if !_romix(B + i * block_bytes, N, r) { failed = true break }
      i += 1
   }
   mut result = list(0)
   if !failed {
      def output = _scrypt_pbkdf2_once(password, B, total, out_len)
      if output {
         i = 0
         while i < out_len { result = result.append(load8(output, i)) i += 1 }
         memset(output, 0, out_len)
         free(output)
      }
   }
   memset(B, 0, total)
   free(B)
   result
}

fn _scrypt_decode6(int ch) int {
   mut i = 0
   while i < 64 {
      if load8(_SCRYPT_BASE64_ALPHABET, i) == ch { return i }
      i += 1
   }
   -1
}

fn _decode30(str s, int off) int {
   mut result = 0
   mut i = 0
   while i < 5 {
      def v = _scrypt_decode6(load8(s, off + i))
      if v < 0 { return -1 }
      result = result | (v << (6 * i))
      i += 1
   }
   result
}

fn _encode30(int v) str {
   mut out = str.Builder(5)
   mut i = 0
   while i < 5 {
      out = str.builder_append_byte(out, load8(_SCRYPT_BASE64_ALPHABET, v & 63))
      v = v >> 6
      i += 1
   }
   def res = str.builder_to_str(out)
   str.builder_free(out)
   res
}

fn _scrypt_encode64(list data) str {
   mut out = str.Builder(data.len * 4 / 3 + 2)
   mut bits = 0
   mut value = 0
   mut i = 0
   while i < data.len {
      value = value | (int(data[i]) << bits)
      bits += 8
      while bits >= 6 {
         out = str.builder_append_byte(out, load8(_SCRYPT_BASE64_ALPHABET, value & 63))
         value = value >> 6
         bits -= 6
      }
      i += 1
   }
   if bits > 0 { out = str.builder_append_byte(out, load8(_SCRYPT_BASE64_ALPHABET, value & 63)) }
   def res = str.builder_to_str(out)
   str.builder_free(out)
   res
}

fn crypt_scrypt_salt(list entropy, int count=0) str {
   "Build a $7$ scrypt setting from at least 16 entropy bytes."
   if entropy.len < 16 { return "" }
   if count == 0 { count = 7 }
   if count < 6 || count > 11 { return "" }
   def params = "$7$" + str.str_slice(_SCRYPT_BASE64_ALPHABET, count + 7, count + 8) + _encode30(32) + _encode30(1)
   mut salt = list(0)
   mut i = 0
   while i < 16 { salt = salt.append(int(entropy[i])) i += 1 }
   params + _scrypt_encode64(salt)
}

fn crypt_scrypt(str password, str setting) str {
   "Hash a Unix $7$ (scrypt) password setting without libcrypt."
   if !str.startswith(setting, "$7$") || setting.len < 14 { return "" }
   def logn = _scrypt_decode6(load8(setting, 3))
   def r = _decode30(setting, 4)
   def p = _decode30(setting, 9)
   if logn < 1 || logn > 20 || r < 1 || p < 1 { return "" }
   mut end = 14
   while end < setting.len && load8(setting, end) != 36 {
      if _scrypt_decode6(load8(setting, end)) < 0 { return "" }
      end += 1
   }
   if end == 14 || end - 14 > 86 { return "" }
   def salt = str.str_slice(setting, 14, end)
   def key = scrypt_kdf(password, salt, 1 << logn, r, p)
   if key.len != 32 { return "" }
   str.str_slice(setting, 0, end) + "$" + _scrypt_encode64(key)
}
