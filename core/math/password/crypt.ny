;; Native Unix crypt compatibility (legacy DES, BSDi DES, MD5, SHA-256, SHA-512).
;; Use only for verifying existing hashes; prefer modern password hash schemes for new credentials.
module core.math.password.crypt(crypt_decode6, crypt_encode6, crypt_des, crypt_bsdi, crypt_bigcrypt, crypt_nt, crypt_md5, crypt_sha256, crypt_sha512, crypt_sm3, crypt_sha1, crypt_bcrypt, crypt_scrypt, crypt_yescrypt, crypt_sm3_yescrypt, crypt_gost_yescrypt, crypt_sunmd5, crypt_hash, crypt, crypt_r, crypt_rn, crypt_ra, crypt_verify, crypt_checksalt, crypt_preferred_method, crypt_gensalt, crypt_gensalt_from_bytes, crypt_gensalt_rn, crypt_gensalt_ra, crypt_gensalt_r)
use core
use core.str as str
use core.math.hash as hash
use core.math.hash.sm3 as sm3
use core.math.password.bcrypt as bc
use core.math.password.scrypt as sc
use core.math.password.yescrypt as yc
use core.math.password.sm3yescrypt as sm3yc
use core.math.password.gostyescrypt as gostyc
use core.math.password.sunmd5 as sun
use core.os.sys (sys_open, sys_read, sys_close_quiet)

fn _bytes(str s) list {
   mut out = list(s.len)
   __list_set_len(out, s.len)
   mut i = 0
   while i < s.len {
      out[i] = load8(s, i)
      i += 1
   }
   out
}

def _UNIX_CRYPT_ALPHABET = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"

fn crypt_decode6(str ch) int {
   "Returns the 6-bit value of a crypt alphabet character."
   mut i = 0
   while i < 64 {
      if str.str_slice(_UNIX_CRYPT_ALPHABET, i, i + 1) == ch { return i }
      i += 1
   }
   return -1
}

fn crypt_encode6(int x) str {
   "Returns the crypt alphabet character for a 6-bit value, or an empty string."
   if x < 0 || x > 63 { return "" }
   str.str_slice(_UNIX_CRYPT_ALPHABET, x, x + 1)
}

fn _b64(int value, int count) str {
   mut out = str.Builder(count)
   mut i = 0
   while i < count {
      out = str.builder_append(out, crypt_encode6(value & 63))
      value = value >> 6
      i += 1
   }
   def result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn _join(list a, list b) list {
   mut out = []
   mut i = 0
   while i < a.len { out = out.append(a[i]) i += 1 }
   i = 0
   while i < b.len { out = out.append(b[i]) i += 1 }
   out
}

fn _repeat(list data, int count) list {
   mut out = []
   mut i = 0
   while i < count {
      mut j = 0
      while j < data.len { out = out.append(data[j]) j += 1 }
      i += 1
   }
   out
}

fn _repeat_prefix(list data, int n) list {
   mut out = []
   if data.len == 0 { return out }
   mut i = 0
   while i < n { out = out.append(data[i % data.len]) i += 1 }
   out
}

fn _digest(list data, int kind) list {
   if kind == 1 { return hash.md5_bytes(data) }
   if kind == 5 { return hash.sha256(data) }
   if kind == 8 { return sm3.sm3_bytes(data) }
   hash.sha512(data).unhex
}

fn _store_list(ptr dst, int off, list src) int {
   mut i = 0
   while i < src.len {
      store8(dst, src[i], off + i)
      i += 1
   }
   off + src.len
}

fn _salt(str setting, int kind) list {
   def magic = kind == 8 ? "$sm3$" : "$" + to_str(kind) + "$"
   if !str.startswith(setting, magic) { return ["", 0, false, false] }
   mut body = str.str_slice(setting, magic.len, setting.len)
   mut rounds = 5000
   mut explicit = false
   if kind != 1 && str.startswith(body, "rounds=") {
      mut j = 7
      mut value = 0
      if j >= body.len || load8(body, j) < 48 || load8(body, j) > 57 { return ["", 0, false, false] }
      if load8(body, j) == 48 { return ["", 0, false, false] }
      while j < body.len && load8(body, j) >= 48 && load8(body, j) <= 57 {
         def digit = load8(body, j) - 48
         if value > (999999999 - digit) / 10 { return ["", 0, false, false] }
         value = value * 10 + digit
         j += 1
      }
      if j >= body.len || load8(body, j) != 36 { return ["", 0, false, false] }
      rounds = value
      if rounds < 1000 { return ["", 0, false, false] }
      explicit = true
      body = str.str_slice(body, j + 1, body.len)
   }
   def max_len = kind == 1 ? 8 : 16
   mut n = 0
   while n < body.len && n < max_len && load8(body, n) != 36 { n += 1 }
   def salt = str.str_slice(body, 0, n)
   mut i = 0
   while i < salt.len {
      if crypt_decode6(str.str_slice(salt, i, i + 1)) < 0 { return ["", 0, false, false] }
      i += 1
   }
   [salt, rounds, explicit, true]
}

fn _digest_b64(list digest, list order) str {
   mut out = str.Builder(90)
   mut i = 0
   while i < order.len {
      def t = order[i]
      mut int value = 0
      mut int n = 0
      if t.len == 3 {
         def int b0 = digest[t[0]]
         def int b1 = digest[t[1]]
         def int b2 = digest[t[2]]
         value = (b0 << 16) | (b1 << 8) | b2
         n = 4
      } elif t.len == 2 {
         def int b0 = digest[t[0]]
         def int b1 = digest[t[1]]
         value = (b0 << 8) | b1
         n = 3
      } else {
         def int b0 = digest[t[0]]
         value = b0
         n = 2
      }
      out = str.builder_append(out, _b64(value, n))
      i += 1
   }
   def result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn crypt_md5(str word, str setting) str {
   "Hashes `word` with MD5-crypt using the salt in `setting`."
   def p = _salt(setting, 1)
   if !p[3] { return "" }
   def s = p[0]
   def pass = _bytes(word)
   def sb = _bytes(s)
   def alternate = _digest(_join(_join(pass, sb), pass), 1)
   mut ctx = _join(_join(pass, _bytes("$1$")), sb)
   ctx = _join(ctx, _repeat_prefix(alternate, pass.len))
   mut n = pass.len
   while n > 0 {
      if (n & 1) == 1 { ctx = ctx.append(0) }
      else { ctx = ctx.append(load8(word, 0)) }
      n = n >> 1
   }
   mut digest = _digest(ctx, 1)
   def max_size = 9223372036854775807
   if sb.len > max_size - 64 || pass.len > (max_size - 64 - sb.len) / 2 {
      return ""
   }
   def scratch = malloc(pass.len * 2 + sb.len + 64)
   if !scratch { return "" }
   mut i = 0
   while i < 1000 {
      mut n = 0
      if (i & 1) == 1 { n = _store_list(scratch, n, pass) }
      else { n = _store_list(scratch, n, digest) }
      if i % 3 != 0 { n = _store_list(scratch, n, sb) }
      if i % 7 != 0 { n = _store_list(scratch, n, pass) }
      if (i & 1) == 1 { n = _store_list(scratch, n, digest) }
      else { n = _store_list(scratch, n, pass) }
      digest = hash.digest_mem(1, scratch, n)
      i += 1
   }
   free(scratch)
   def order = [[0,6,12], [1,7,13], [2,8,14], [3,9,15], [4,10,5], [11]]
   "$1$" + s + "$" + _digest_b64(digest, order)
}

fn _sha_crypt(str word, str setting, int kind) str {
   def p = _salt(setting, kind)
   if !p[3] { return "" }
   def salt = p[0]
   def rounds = int(p[1])
   def pw = _bytes(word)
   def sb = _bytes(salt)
   def alternate = _digest(_join(_join(pw, sb), pw), kind)
   mut ctx = _join(pw, sb)
   ctx = _join(ctx, _repeat_prefix(alternate, pw.len))
   mut n = pw.len
   while n > 0 {
      if (n & 1) == 1 { ctx = _join(ctx, alternate) }
      else { ctx = _join(ctx, pw) }
      n = n >> 1
   }
   mut digest = _digest(ctx, kind)
   def P = _repeat_prefix(_digest(_repeat(pw, pw.len), kind), pw.len)
   def S = _repeat_prefix(_digest(_repeat(sb, 16 + digest[0]), kind), sb.len)
   def max_size = 9223372036854775807
   if digest.len > (max_size - 8) / 2 { return "" }
   def digest_bytes = digest.len * 2
   if S.len > max_size - 8 - digest_bytes ||
   P.len > (max_size - 8 - digest_bytes - S.len) / 2 {
      return ""
   }
   def scratch = malloc(P.len * 2 + S.len + digest.len * 2 + 8)
   if !scratch { return "" }
   mut i = 0
   while i < rounds {
      mut n = 0
      if (i & 1) == 1 { n = _store_list(scratch, n, P) }
      else { n = _store_list(scratch, n, digest) }
      if i % 3 != 0 { n = _store_list(scratch, n, S) }
      if i % 7 != 0 { n = _store_list(scratch, n, P) }
      if (i & 1) == 1 { n = _store_list(scratch, n, digest) }
      else { n = _store_list(scratch, n, P) }
      if kind == 8 {
         mut scratch_bytes = list(n)
         __list_set_len(scratch_bytes, n)
         mut j = 0
         while j < n {
            scratch_bytes[j] = load8(scratch, j)
            j += 1
         }
         digest = sm3.sm3_bytes(scratch_bytes)
      } else {
         digest = hash.digest_mem(kind, scratch, n)
      }
      i += 1
   }
   free(scratch)
   mut order = []
   if kind == 5 || kind == 8 {
      order = [[0,10,20],[21,1,11],[12,22,2],[3,13,23],[24,4,14],[15,25,5],[6,16,26],[27,7,17],[18,28,8],[9,19,29],[31,30]]
   } else {
      order = [[0,21,42],[22,43,1],[44,2,23],[3,24,45],[25,46,4],[47,5,26],[6,27,48],[28,49,7],[50,8,29],[9,30,51],[31,52,10],[53,11,32],[12,33,54],[34,55,13],[56,14,35],[15,36,57],[37,58,16],[59,17,38],[18,39,60],[40,61,19],[62,20,41],[63]]
   }
   def magic = kind == 8 ? "$sm3$" : "$" + to_str(kind) + "$"
   def prefix = p[2] ? magic + "rounds=" + to_str(rounds) + "$" : magic
   prefix + salt + "$" + _digest_b64(digest, order)
}

fn crypt_sha256(str word, str setting) str { _sha_crypt(word, setting, 5) }

fn crypt_sha512(str word, str setting) str { _sha_crypt(word, setting, 6) }

fn crypt_sm3(str word, str setting) str {
   "Hash a Unix SM3-crypt($sm3$) setting with native Ny SM3."
   _sha_crypt(word, setting, 8)
}

def _CDES_IP = [
   58,50,42,34,26,18,10,2,60,52,44,36,28,20,12,4,
   62,54,46,38,30,22,14,6,64,56,48,40,32,24,16,8,
   57,49,41,33,25,17,9,1,59,51,43,35,27,19,11,3,
   61,53,45,37,29,21,13,5,63,55,47,39,31,23,15,7
]

def _CDES_FP = [
   40,8,48,16,56,24,64,32,39,7,47,15,55,23,63,31,
   38,6,46,14,54,22,62,30,37,5,45,13,53,21,61,29,
   36,4,44,12,52,20,60,28,35,3,43,11,51,19,59,27,
   34,2,42,10,50,18,58,26,33,1,41,9,49,17,57,25
]

def _CDES_E = [
   32,1,2,3,4,5,4,5,6,7,8,9,8,9,10,11,12,13,
   12,13,14,15,16,17,16,17,18,19,20,21,20,21,22,23,24,25,
   24,25,26,27,28,29,28,29,30,31,32,1
]

def _CDES_P = [
   16,7,20,21,29,12,28,17,1,15,23,26,5,18,31,10,
   2,8,24,14,32,27,3,9,19,13,30,6,22,11,4,25
]

def _CDES_PC1 = [
   57,49,41,33,25,17,9,1,58,50,42,34,26,18,
   10,2,59,51,43,35,27,19,11,3,60,52,44,36,
   63,55,47,39,31,23,15,7,62,54,46,38,30,22,
   14,6,61,53,45,37,29,21,13,5,28,20,12,4
]

def _CDES_PC2 = [
   14,17,11,24,1,5,3,28,15,6,21,10,
   23,19,12,4,26,8,16,7,27,20,13,2,
   41,52,31,37,47,55,30,40,51,45,33,48,
   44,49,39,56,34,53,46,42,50,36,29,32
]

def _CDES_SHIFTS = [1,1,2,2,2,2,2,2,1,2,2,2,2,2,2,1]
def _CDES_S = [[ 14,4,13,1,2,15,11,8,3,10,6,12,5,9,0,7, 0,15,7,4,14,2,13,1,10,6,12,11,9,5,3,8, 4,1,14,8,13,6,2,11,15,12,9,7,3,10,5,0, 15,12,8,2,4,9,1,7,5,11,3,14,10,0,6,13 ], [ 15,1,8,14,6,11,3,4,9,7,2,13,12,0,5,10, 3,13,4,7,15,2,8,14,12,0,1,10,6,9,11,5, 0,14,7,11,10,4,13,1,5,8,12,6,9,3,2,15, 13,8,10,1,3,15,4,2,11,6,7,12,0,5,14,9 ], [ 10,0,9,14,6,3,15,5,1,13,12,7,11,4,2,8, 13,7,0,9,3,4,6,10,2,8,5,14,12,11,15,1, 13,6,4,9,8,15,3,0,11,1,2,12,5,10,14,7, 1,10,13,0,6,9,8,7,4,15,14,3,11,5,2,12 ], [ 7,13,14,3,0,6,9,10,1,2,8,5,11,12,4,15, 13,8,11,5,6,15,0,3,4,7,2,12,1,10,14,9, 10,6,9,0,12,11,7,13,15,1,3,14,5,2,8,4, 3,15,0,6,10,1,13,8,9,4,5,11,12,7,2,14 ], [ 2,12,4,1,7,10,11,6,8,5,3,15,13,0,14,9, 14,11,2,12,4,7,13,1,5,0,15,10,3,9,8,6, 4,2,1,11,10,13,7,8,15,9,12,5,6,3,0,14, 11,8,12,7,1,14,2,13,6,15,0,9,10,4,5,3 ], [ 12,1,10,15,9,2,6,8,0,13,3,4,14,7,5,11, 10,15,4,2,7,12,9,5,6,1,13,14,0,11,3,8, 9,14,15,5,2,8,12,3,7,0,4,10,1,13,11,6, 4,3,2,12,9,5,15,10,11,14,1,7,6,0,8,13 ], [ 4,11,2,14,15,0,8,13,3,12,9,7,5,10,6,1, 13,0,11,7,4,9,1,10,14,3,5,12,2,15,8,6, 1,4,11,13,12,3,7,14,10,15,6,8,0,5,9,2, 6,11,13,8,1,4,10,7,9,5,0,15,14,2,3,12 ], [ 13,2,8,4,6,15,11,1,10,9,3,14,5,0,12,7, 1,15,13,8,10,3,7,4,12,5,6,11,0,14,9,2, 7,11,4,1,9,12,14,2,0,6,10,13,15,3,5,8, 2,1,14,7,4,10,8,13,15,12,9,0,3,5,6,11 ]]

fn _des_permute(int x, int width, list table) int {
   mut y = 0
   mut i = 0
   while i < table.len {
      y = (y << 1) | ((x >> (width - table[i])) & 1)
      i += 1
   }
   y
}

fn _des_bytebit(list bytes, int bit) int {
   (bytes[(bit - 1) / 8] >> (7 - ((bit - 1) % 8))) & 1
}

fn _des_key(list key) list {
   mut bits = 0
   mut i = 0
   while i < _CDES_PC1.len {
      bits = (bits << 1) | _des_bytebit(key, _CDES_PC1[i])
      i += 1
   }
   mut c = bits >> 28
   mut d = bits & 0x0fffffff
   mut keys = []
   i = 0
   while i < 16 {
      def step = _CDES_SHIFTS[i]
      c = ((c << step) | (c >> (28 - step))) & 0x0fffffff
      d = ((d << step) | (d >> (28 - step))) & 0x0fffffff
      def subkey = _des_permute((c << 28) | d, 56, _CDES_PC2)
      keys = keys.append(subkey)
      i += 1
   }
   keys
}

fn _des_f(int right, int key, list expansion) int {
   def x = _des_permute(right, 32, expansion) ^ key
   mut s = 0
   mut box = 0
   while box < 8 {
      def chunk = (x >> (42 - box * 6)) & 63
      def row = ((chunk & 32) >> 4) | (chunk & 1)
      def column = (chunk >> 1) & 15
      s = (s << 4) | _CDES_S[box][row * 16 + column]
      box += 1
   }
   _des_permute(s, 32, _CDES_P)
}

fn _des_enc(list block, list keys, list expansion) list {
   mut l = 0
   mut r = 0
   mut i = 0
   while i < 32 {
      l = (l << 1) | _des_bytebit(block, _CDES_IP[i])
      r = (r << 1) | _des_bytebit(block, _CDES_IP[i + 32])
      i += 1
   }
   i = 0
   while i < 16 {
      def t = (l ^ _des_f(r, keys[i], expansion)) & 0xffffffff
      l = r
      r = t
      i += 1
   }
   i = 0
   while i < 8 {
      mut byte = 0
      mut j = 0
      while j < 8 {
         def bit = _CDES_FP[i * 8 + j]
         byte = (byte << 1) | (bit <= 32 ? ((r >> (32 - bit)) & 1) : ((l >> (64 - bit)) & 1))
         j += 1
      }
      block[i] = byte
      i += 1
   }
   block
}

fn crypt_des(str word, str setting) str {
   "Hashes `word` with traditional DES crypt using the salt in `setting`."
   if setting.len < 2 { return "" }
   def salt = str.str_slice(setting, 0, 2)
   def a = crypt_decode6(str.str_slice(salt, 0, 1))
   def b = crypt_decode6(str.str_slice(salt, 1, 2))
   if a < 0 || b < 0 { return "" }
   def salt_bits = a | (b << 6)
   mut expansion = []
   mut ei = 0
   while ei < _CDES_E.len { expansion = expansion.append(_CDES_E[ei]) ei += 1 }
   mut i = 0
   while i < 12 {
      if ((salt_bits >> i) & 1) != 0 {
         def v = expansion[i]
         expansion[i] = expansion[i + 24]
         expansion[i + 24] = v
      }
      i += 1
   }
   mut key = [0,0,0,0,0,0,0,0]
   i = 0
   while i < 8 && i < word.len {
      key[i] = (load8(word, i) & 127) << 1
      i += 1
   }
   def keys = _des_key(key)
   mut block = [0,0,0,0,0,0,0,0]
   i = 0
   while i < 25 {
      block = _des_enc(block, keys, expansion)
      i += 1
   }
   mut out = str.Builder(13)
   out = str.builder_append(out, salt)
   i = 0
   while i < 11 {
      mut v = 0
      mut j = 0
      while j < 6 {
         def pos = 6 * i + j
         v = (v << 1) | (pos < 64 ? ((block[pos / 8] >> (7 - (pos % 8))) & 1) : 0)
         j += 1
      }
      out = str.builder_append(out, crypt_encode6(v))
      i += 1
   }
   def result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn _decode24(str setting, int offset) int {
   if setting.len < offset + 4 { return -1 }
   mut n = 0
   mut i = 0
   while i < 4 {
      def digit = crypt_decode6(str.str_slice(setting, offset + i, offset + i + 1))
      if digit < 0 { return -1 }
      n = n | (digit << (i * 6))
      i += 1
   }
   n
}

;; BSDi permits up to 2^24-1 DES iterations. Run its tight loop over fixed
;; byte tables and 64-bit words so that high iteration counts do not build
;; millions of boxed list elements in the Ny runtime.
fn _des_table_ptr(list values) ptr {
   def out = malloc(values.len)
   if !out { return 0 }
   mut i = 0
   while i < values.len {
      store8(out, int(values[i]), i)
      i += 1
   }
   out
}

fn _des_permute_ptr(int value, int width, ptr table, int n) int {
   mut result = 0
   mut i = 0
   while i < n {
      result = (result << 1) | ((value >> (width - load8(table, i))) & 1)
      i += 1
   }
   result
}

fn _des_f_ptr(int right, int key, ptr expansion, ptr permutation, ptr boxes) int {
   def x = _des_permute_ptr(right, 32, expansion, 48) ^ key
   mut value = 0
   mut box = 0
   while box < 8 {
      def chunk = (x >> (42 - box * 6)) & 63
      def row = ((chunk & 32) >> 4) | (chunk & 1)
      def column = (chunk >> 1) & 15
      value = (value << 4) | load8(boxes, box * 64 + row * 16 + column)
      box += 1
   }
   _des_permute_ptr(value, 32, permutation, 32)
}

fn _des_enc_ptr(int block, list keys, ptr expansion, ptr ip, ptr fp, ptr permutation, ptr boxes) int {
   def state = _des_permute_ptr(block, 64, ip, 64)
   mut left = (state >> 32) & 0xFFFFFFFF
   mut right = state & 0xFFFFFFFF
   mut i = 0
   while i < 16 {
      def tmp = (left ^ _des_f_ptr(right, int(keys[i]), expansion, permutation, boxes)) & 0xFFFFFFFF
      left = right
      right = tmp
      i += 1
   }
   _des_permute_ptr((right << 32) | left, 64, fp, 64)
}

fn crypt_bsdi(str word, str setting) str {
   "Hash an existing BSDi extended DES setting: _ + four iteration digits + four salt digits."
   if setting.len < 9 || load8(setting, 0) != 95 { return "" }
   def iterations = _decode24(setting, 1)
   def salt_bits = _decode24(setting, 5)
   if iterations <= 0 || salt_bits < 0 { return "" }
   mut expansion = []
   mut ei = 0
   while ei < _CDES_E.len { expansion = expansion.append(_CDES_E[ei]) ei += 1 }
   mut i = 0
   while i < 24 {
      if ((salt_bits >> i) & 1) != 0 {
         def v = expansion[i]
         expansion[i] = expansion[i + 24]
         expansion[i + 24] = v
      }
      i += 1
   }
   mut key = [0,0,0,0,0,0,0,0]
   i = 0
   while i < 8 && i < word.len {
      key[i] = (load8(word, i) & 127) << 1
      i += 1
   }
   mut pos = 8
   while pos < word.len {
      ;; Fold additional password bytes into the current DES key using
      ;; one ordinary DES encryption before incorporating each group of eight.
      key = _des_enc(key, _des_key(key), _CDES_E)
      mut j = 0
      while j < 8 && pos < word.len {
         key[j] = key[j] ^ ((load8(word, pos) & 127) << 1)
         pos += 1
         j += 1
      }
   }
   def keys = _des_key(key)
   def ex = _des_table_ptr(expansion)
   def ip = _des_table_ptr(_CDES_IP)
   def fp = _des_table_ptr(_CDES_FP)
   def permutation = _des_table_ptr(_CDES_P)
   def boxes = malloc(512)
   if !ex || !ip || !fp || !permutation || !boxes {
      if ex { free(ex) }
      if ip { free(ip) }
      if fp { free(fp) }
      if permutation { free(permutation) }
      if boxes { free(boxes) }
      return ""
   }
   mut box = 0
   while box < 8 {
      mut j = 0
      while j < 64 {
         store8(boxes, int(_CDES_S[box][j]), box * 64 + j)
         j += 1
      }
      box += 1
   }
   mut block = 0
   i = 0
   while i < iterations {
      block = _des_enc_ptr(block, keys, ex, ip, fp, permutation, boxes)
      i += 1
   }
   free(ex, ip, fp, permutation, boxes)
   mut out = str.Builder(21)
   out = str.builder_append(out, str.str_slice(setting, 0, 9))
   i = 0
   while i < 11 {
      mut v = 0
      mut j = 0
      while j < 6 {
         def bit = 6 * i + j
         v = (v << 1) | (bit < 64 ? ((block >> (63 - bit)) & 1) : 0)
         j += 1
      }
      out = str.builder_append(out, crypt_encode6(v))
      i += 1
   }
   def result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn crypt_bigcrypt(str word, str setting) str {
   "Hash a legacy long password using bigcrypt's chained DES blocks(up to 128 bytes)."
   if setting.len < 2 { return "" }
   def first = crypt_des(word, setting)
   if first.len != 13 { return "" }
   mut result = first
   mut offset = 8
   while offset < word.len && offset < 128 {
      def limit = offset + 8 < word.len ? offset + 8 : word.len
      def segment = str.str_slice(word, offset, limit)
      def previous = str.str_slice(result, result.len - 11, result.len)
      def checksum = crypt_des(segment, previous)
      if checksum.len != 13 { return "" }
      result = result + str.str_slice(checksum, 2, 13)
      offset += 8
   }
   result
}

fn crypt_nt(str word, str setting) str {
   "Hash a legacy libxcrypt NT($3$) setting using MD4 over byte-wise UCS-2LE."
   if !str.startswith(setting, "$3$") { return "" }
   ;; libxcrypt's NT format treats each passphrase byte as ISO-8859-1
   ;; (zero-extended), unlike Unicode NTLM implementations.
   mut data = list(word.len * 2)
   __list_set_len(data, word.len * 2)
   mut i = 0
   while i < word.len {
      data[i * 2] = load8(word, i)
      data[i * 2 + 1] = 0
      i += 1
   }
   "$3$$" + hash.md4_hex(data)
}

fn crypt_bcrypt(str word, str setting) str {
   "Hash a bcrypt setting with native Ny EksBlowfish."
   bc.bcrypt_hash(word, setting)
}

fn crypt_scrypt(str word, str setting) str {
   "Hash a Unix scrypt($7$) setting with native Ny ROMix and Salsa20/8."
   sc.crypt_scrypt(word, setting)
}

fn crypt_yescrypt(str word, str setting) str {
   "Hash a Unix yescrypt($y$) setting with native Ny ROMix and PWXform."
   yc.crypt_yescrypt(word, setting)
}

fn crypt_sm3_yescrypt(str word, str setting) str {
   "Hash a Unix SM3-yescrypt($sm3y$) setting with native Ny HMAC-SM3."
   sm3yc.crypt_sm3_yescrypt(word, setting)
}

fn crypt_gost_yescrypt(str word, str setting) str {
   "Hash a GOST-yescrypt($gy$) setting with native Ny HMAC-Streebog."
   gostyc.crypt_gost_yescrypt(word, setting)
}

fn crypt_sunmd5(str word, str setting) str {
   "Hash a legacy Solaris MD5 setting with native Ny Muffett coin toss rounds."
   sun.crypt_sunmd5(word, setting)
}

fn _sha1_hex_nibble(int ch) int {
   if ch >= 48 && ch <= 57 { return ch - 48 }
   if ch >= 97 && ch <= 102 { return ch - 87 }
   0
}

fn _hmac_sha1(str word, any message) bytes {
   mut key = _bytes(word)
   if key.len > 64 { key = hash.sha1(key).unhex }
   ;; Use fixed byte buffers for HMAC inputs.  The 40,000-round SHA1 crypt
   ;; path must not repeatedly build boxed lists, which are unstable across
   ;; a large combined native/LLVM module build.
   mut bytes inner = bytes(64 + message.len)
   mut bytes outer = bytes(64 + 20)
   mut i = 0
   while i < 64 {
      def b = i < key.len ? int(key[i]) : 0
      store8(inner, b ^ 0x36, i)
      store8(outer, b ^ 0x5c, i)
      i += 1
   }
   i = 0
   while i < message.len {
      store8(inner, is_list(message) ? int(message[i]) & 255 : load8(message, i), 64 + i)
      i += 1
   }
   def middle_hex = hash.sha1(inner)
   i = 0
   while i < 20 {
      store8(outer, (_sha1_hex_nibble(load8(middle_hex, i * 2)) << 4) |
         _sha1_hex_nibble(load8(middle_hex, i * 2 + 1)), 64 + i)
      i += 1
   }
   def result_hex = hash.sha1(outer)
   mut bytes result = bytes(20)
   i = 0
   while i < 20 {
      store8(result, (_sha1_hex_nibble(load8(result_hex, i * 2)) << 4) |
         _sha1_hex_nibble(load8(result_hex, i * 2 + 1)), i)
      i += 1
   }
   result
}

fn crypt_sha1(str word, str setting) str {
   "Hash a NetBSD SHA1-crypt setting($sha1$rounds$salt) with HMAC-SHA1."
   if !str.startswith(setting, "$sha1$") { return "" }
   mut pos = 6
   if pos >= setting.len { return "" }
   mut rounds = 0
   if load8(setting, pos) == 48 { return "" }
   while pos < setting.len {
      def c = load8(setting, pos)
      if c == 36 { break }
      if c < 48 || c > 57 { return "" }
      if rounds > (4294967295 - (c - 48)) / 10 { return "" }
      rounds = rounds * 10 + c - 48
      pos += 1
   }
   if rounds <= 0 || pos >= setting.len || load8(setting, pos) != 36 { return "" }
   pos += 1
   mut stop = pos
   while stop < setting.len && stop - pos < 64 && load8(setting, stop) != 36 {
      if crypt_decode6(str.str_slice(setting, stop, stop + 1)) < 0 { return "" }
      stop += 1
   }
   if stop < setting.len && stop - pos >= 64 && load8(setting, stop) != 36 { return "" }
   def salt = str.str_slice(setting, pos, stop)
   def input = _bytes(salt + "$sha1$" + to_str(rounds))
   mut digest = _hmac_sha1(word, input)
   mut i = 1
   while i < rounds {
      digest = _hmac_sha1(word, digest)
      i += 1
   }
   mut encoded = str.Builder(28)
   i = 0
   while i < 20 {
      def a = int(digest[i])
      def b = int(digest[(i + 1) % 20])
      def c = int(digest[(i + 2) % 20])
      encoded = str.builder_append(encoded, _b64((a << 16) | (b << 8) | c, 4))
      i += 3
   }
   def result = "$sha1$" + to_str(rounds) + "$" + salt + "$" + str.builder_to_str(encoded)
   str.builder_free(encoded)
   result
}

fn _crypt_cstr(str value) str {
   "Keep the bytes before the first NUL, matching crypt(3)'s C-string input."
   mut n = 0
   while n < value.len && load8(value, n) != 0 { n += 1 }
   if n == value.len { return value }
   str.str_slice(value, 0, n)
}

fn crypt_hash(str word, str setting) str {
   "Hashes `word` with the scheme named by the prefix of `setting`."
   def password = _crypt_cstr(word)
   def format = _crypt_cstr(setting)
   if str.startswith(format, "$1$") { return crypt_md5(password, format) }
   if str.startswith(format, "$5$") { return crypt_sha256(password, format) }
   if str.startswith(format, "$6$") { return crypt_sha512(password, format) }
   if str.startswith(format, "$sm3$") { return crypt_sm3(password, format) }
   if str.startswith(format, "$sha1$") { return crypt_sha1(password, format) }
   if str.startswith(format, "$3$") { return crypt_nt(password, format) }
   if str.startswith(format, "$7$") { return crypt_scrypt(password, format) }
   if str.startswith(format, "$y$") { return crypt_yescrypt(password, format) }
   if str.startswith(format, "$sm3y$") { return crypt_sm3_yescrypt(password, format) }
   if str.startswith(format, "$gy$") { return crypt_gost_yescrypt(password, format) }
   if str.startswith(format, "$md5$") || str.startswith(format, "$md5,") {
      return crypt_sunmd5(password, format)
   }
   if str.startswith(format, "$2a$") || str.startswith(format, "$2b$") ||
   str.startswith(format, "$2x$") || str.startswith(format, "$2y$") {
      return crypt_bcrypt(password, format)
   }
   if str.startswith(format, "_") { return crypt_bsdi(password, format) }
   if format.len > 0 && load8(format, 0) == 36 { return "" }
   if format.len > 13 { return crypt_bigcrypt(password, format) }
   crypt_des(password, format)
}

fn crypt(str word, str setting) str {
   "Native Ny crypt(3)-compatible hash dispatch."
   crypt_hash(word, setting)
}

fn crypt_r(str word, str setting) str {
   "Reentrant crypt: every call returns its own Ny string, without shared C buffers."
   crypt_hash(word, setting)
}

fn crypt_rn(str word, str setting, int output_size) str {
   "Reentrant crypt with a C-ABI-style output capacity including its terminating NUL."
   if output_size <= 0 { return "" }
   def hashed = crypt_hash(word, setting)
   if hashed.len >= output_size { return "" }
   hashed
}

fn crypt_ra(str word, str setting) str {
   "Allocate and return a reentrant crypt result as an owned Ny string."
   crypt_hash(word, setting)
}

fn crypt_verify(str word, str stored) bool {
   "Verify one stored Unix password hash; compare all output bytes."
   if stored.len == 0 { return false }
   def actual = crypt_hash(word, stored)
   if actual.len != stored.len { return false }
   mut difference = 0
   mut i = 0
   while i < stored.len {
      difference = difference | (load8(actual, i) ^ load8(stored, i))
      i += 1
   }
   difference == 0
}

fn crypt_checksalt(str setting) bool {
   "Check whether a setting describes a supported native Unix crypt method."
   if setting.len == 0 { return false }
   if str.startswith(setting, "$y$") { return yc.yescrypt_checksalt(setting) }
   if str.startswith(setting, "$sm3y$") {
      return yc.yescrypt_checksalt("$y$" + str.str_slice(setting, 6, setting.len))
   }
   if str.startswith(setting, "$gy$") {
      return yc.yescrypt_checksalt("$y$" + str.str_slice(setting, 4, setting.len))
   }
   if str.startswith(setting, "$md5$") || str.startswith(setting, "$md5,") {
      return sun.sunmd5_checksalt(setting)
   }
   if str.startswith(setting, "$7$") {
      if setting.len < 15 { return false }
      mut i = 3
      while i < 14 {
         if crypt_decode6(str.str_slice(setting, i, i + 1)) < 0 { return false }
         i += 1
      }
      def logn = crypt_decode6(str.str_slice(setting, 3, 4))
      if logn < 1 || logn > 20 { return false }
      mut r = 0
      mut p = 0
      i = 0
      while i < 5 {
         r = r | (crypt_decode6(str.str_slice(setting, 4 + i, 5 + i)) << (6 * i))
         p = p | (crypt_decode6(str.str_slice(setting, 9 + i, 10 + i)) << (6 * i))
         i += 1
      }
      if r < 1 || p < 1 || r > 134217728 / 128 ||
      (1 << logn) > 134217728 / (128 * r) || p > 134217728 / (128 * r) { return false }
      i = 14
      while i < setting.len && load8(setting, i) != 36 {
         if i >= 100 || crypt_decode6(str.str_slice(setting, i, i + 1)) < 0 { return false }
         i += 1
      }
      return i > 14
   }
   if str.startswith(setting, "$2a$") || str.startswith(setting, "$2b$") ||
   str.startswith(setting, "$2x$") || str.startswith(setting, "$2y$") {
      if setting.len < 29 || load8(setting, 6) != 36 { return false }
      def a = load8(setting, 4)
      def b = load8(setting, 5)
      if a < 48 || a > 57 || b < 48 || b > 57 { return false }
      def cost = (a - 48) * 10 + b - 48
      if cost < 4 || cost > 16 { return false }
      mut i = 7
      while i < 29 {
         def c = load8(setting, i)
         if c != 46 && c != 47 && (c < 65 || c > 90) && (c < 97 || c > 122) &&
         (c < 48 || c > 57) { return false }
         i += 1
      }
      ;; bcrypt uses a different 64-character ordering from Unix crypt64.
      def final_char = load8(setting, 28)
      if final_char != 46 && final_char != 79 && final_char != 101 && final_char != 117 { return false }
      return true
   }
   if str.startswith(setting, "$1$") { return bool(_salt(setting, 1)[3]) }
   if str.startswith(setting, "$5$") { return bool(_salt(setting, 5)[3]) }
   if str.startswith(setting, "$6$") { return bool(_salt(setting, 6)[3]) }
   if str.startswith(setting, "$sm3$") { return bool(_salt(setting, 8)[3]) }
   if str.startswith(setting, "$sha1$") {
      mut pos = 6
      if pos >= setting.len || load8(setting, pos) == 48 { return false }
      while pos < setting.len && load8(setting, pos) != 36 {
         def c = load8(setting, pos)
         if c < 48 || c > 57 { return false }
         pos += 1
      }
      if pos >= setting.len { return false }
      pos += 1
      mut i = 0
      while pos < setting.len && load8(setting, pos) != 36 && i < 64 {
         if crypt_decode6(str.str_slice(setting, pos, pos + 1)) < 0 { return false }
         pos += 1
         i += 1
      }
      return pos >= setting.len || load8(setting, pos) == 36
   }
   if str.startswith(setting, "$3$") { return true }
   if load8(setting, 0) == 95 { return _decode24(setting, 1) > 0 && _decode24(setting, 5) >= 0 }
   if load8(setting, 0) == 36 || setting.len < 2 { return false }
   crypt_decode6(str.str_slice(setting, 0, 1)) >= 0 && crypt_decode6(str.str_slice(setting, 1, 2)) >= 0
}

fn crypt_preferred_method() str {
   "Returns the default native password-hash setting prefix."
   "$y$"
}

fn _salt64_from_bytes(list entropy, int count) str {
   mut out = str.Builder(count)
   mut bits = 0
   mut value = 0
   mut i = 0
   mut used = 0
   while i < count {
      while bits < 6 {
         value = value | (int(entropy[used]) << bits)
         used += 1
         bits += 8
      }
      out = str.builder_append_byte(out, load8(_UNIX_CRYPT_ALPHABET, value & 63))
      value = value >> 6
      bits -= 6
      i += 1
   }
   def result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn crypt_gensalt_from_bytes(str prefix, int count, list entropy) str {
   "Build a crypt setting from caller-provided secure entropy bytes."
   if prefix == "" { prefix = crypt_preferred_method() }
   if prefix == "$y$" { return yc.crypt_yescrypt_salt(entropy, count) }
   if prefix == "$sm3y$" { return sm3yc.crypt_sm3_yescrypt_salt(entropy, count) }
   if prefix == "$gy$" { return gostyc.crypt_gost_yescrypt_salt(entropy, count) }
   if prefix == "$md5$" || prefix == "$md5," || prefix == "$md5" {
      return sun.crypt_sunmd5_salt(entropy, count)
   }
   if prefix == "$7$" { return sc.crypt_scrypt_salt(entropy, count) }
   if prefix == "$2a$" || prefix == "$2b$" || prefix == "$2y$" {
      if entropy.len < 16 { return "" }
      if count == 0 { count = 12 }
      if count < 4 || count > 16 { return "" }
      mut salt = list(16)
      mut i = 0
      while i < 16 {
         salt = salt.append(int(entropy[i]))
         i += 1
      }
      def encoded = bc.bcrypt_salt_from_bytes(salt)
      if encoded.len != 22 { return "" }
      prefix + (count < 10 ? "0" : "") + to_str(count) + "$" + encoded
   } elif prefix == "$1$" {
      if entropy.len < 6 || count != 0 { return "" }
      "$1$" + _salt64_from_bytes(entropy, 8)
   } elif prefix == "$5$" || prefix == "$6$" || prefix == "$sm3$" {
      if entropy.len < 12 { return "" }
      if count != 0 && count < 1000 { return "" }
      if count > 999999999 { return "" }
      def rounds = count > 0 ? "rounds=" + to_str(count) + "$" : ""
      prefix + rounds + _salt64_from_bytes(entropy, 16)
   } elif prefix == "$sha1$" {
      if entropy.len < 6 { return "" }
      if count == 0 { count = 40000 }
      if count < 1 { return "" }
      "$sha1$" + to_str(count) + "$" + _salt64_from_bytes(entropy, 8)
   } elif prefix == "_" {
      if entropy.len < 3 { return "" }
      if count == 0 { count = 725 }
      if count < 1 || count > 16777215 { return "" }
      "_" + _b64(count, 4) + _salt64_from_bytes(entropy, 4)
   } elif prefix == "des" {
      if entropy.len < 2 || count != 0 { return "" }
      _salt64_from_bytes(entropy, 2)
   } else { "" }
}

fn crypt_gensalt_r(str prefix, int count, list entropy) str {
   "Reentrant salt generation from caller-provided secure entropy bytes."
   crypt_gensalt_from_bytes(prefix, count, entropy)
}

fn crypt_gensalt_rn(str prefix, int count, list entropy, int output_size) str {
   "Generate a salt from entropy, checking the C-ABI-style output capacity."
   if output_size <= 0 { return "" }
   def generated = crypt_gensalt_from_bytes(prefix, count, entropy)
   if generated.len >= output_size { return "" }
   generated
}

fn crypt_gensalt_ra(str prefix, int count, list entropy) str {
   "Allocate and return a salt from caller-provided secure entropy bytes."
   crypt_gensalt_from_bytes(prefix, count, entropy)
}

fn crypt_gensalt(str prefix="$y$", int count=0) str {
   "Generate a native Unix crypt setting using OS cryptographic entropy.
   Returns empty if the OS entropy source is unavailable."
   ;; Unix urandom is a kernel CSPRNG.  Never fall back to core.math.random.
   def opened = sys_open("/dev/urandom", 0, 0)
   match opened {
      err(code) -> { code return "" }
      ok(fd) -> {
         def buf = malloc(16)
         if !buf { sys_close_quiet(int(fd)) return "" }
         mut n = 0
         mut failed = false
         while n < 16 {
            match sys_read(int(fd), buf + n, 16 - n) {
               err(code) -> { code failed = true }
               ok(got) -> { if int(got) <= 0 { failed = true } else { n += int(got) } }
            }
            if failed { break }
         }
         sys_close_quiet(int(fd))
         mut entropy = list(16)
         if !failed {
            mut i = 0
            while i < 16 {
               entropy = entropy.append(load8(buf, i))
               i += 1
            }
         }
         memset(buf, 0, 16)
         free(buf)
         if failed { return "" }
         crypt_gensalt_from_bytes(prefix, count, entropy)
      }
   }
}

#main {
   def setting = "$2b$04$abcdefghijklmnopqrstuu"
   def expected = "$2b$04$abcdefghijklmnopqrstuughE8Ev8uGFaUgY2cNEySvxngrb/Jzdm"
   assert(crypt_hash("password", setting) == expected, "bcrypt crypt dispatch")
   assert(crypt("password", setting) == expected, "crypt entry point")
   assert(crypt_r("password", setting) == expected, "crypt_r entry point")
   assert(crypt_ra("password", setting) == expected, "crypt_ra entry point")
   assert(crypt_rn("password", setting, 61) == expected, "crypt_rn output capacity")
   assert(crypt_rn("password", setting, 60) == "", "crypt_rn insufficient capacity")
   assert(crypt_verify("password", expected), "crypt facade verification")
   assert(!crypt_verify("wrong", expected), "crypt facade rejects wrong password")
   assert(crypt_checksalt(setting) && !crypt_checksalt("$2b$03$abcdefghijklmnopqrstuu"), "bcrypt setting validation")
   def entropy = [0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15]
   def salt = "$2b$04$..CA.uOD/eaGAOmJB.yMBu"
   assert(crypt_gensalt_from_bytes("$2b$", 4, entropy) == salt, "fixed-entropy salt generation")
   assert(crypt_gensalt_r("$2b$", 4, entropy) == salt, "crypt_gensalt_r")
   assert(crypt_gensalt_ra("$2b$", 4, entropy) == salt, "crypt_gensalt_ra")
   assert(crypt_gensalt_rn("$2b$", 4, entropy, 30) == salt, "crypt_gensalt_rn")
   assert(crypt_gensalt_rn("$2b$", 4, entropy, 29) == "", "crypt_gensalt_rn insufficient capacity")
   assert(crypt_preferred_method() == "$y$", "preferred method")
   assert(crypt_checksalt(crypt_gensalt("$2b$", 4)), "OS CSPRNG bcrypt setting")
   assert(crypt_checksalt(crypt_gensalt()), "OS CSPRNG preferred setting")
   assert(crypt_des("password", "ab") == "abJnggxhB/yWI", "DES password vector")
   assert(crypt_des("", "xx") == "xx95eIq3U1EUg", "DES empty vector")
   assert(crypt_hash("123456789", "./") == "./qw5JW./79Vg", "DES eight-byte truncation")
   assert(crypt_hash("password", "zz") == "zzXUHfURnGg8I", "DES maximum salt")
   assert(crypt_md5("password", "$1$salt") == "$1$salt$qJH7.N4xYta3aEG/dfqo/0", "MD5 crypt vector")
   assert(crypt_md5("", "$1$salt") == "$1$salt$UsdFqFVB.FsuinRDK5eE..", "MD5 crypt empty")
   assert(crypt_md5("password", "$1$1234567890") == "$1$12345678$o2n/JiO/h5VviOInWJ4OQ/", "MD5 crypt salt truncation")
   assert(crypt_sha256("password", "$5$salt") == "$5$salt$Gcm6FsVtF/Qa77ZKD.iwsJlCVPY0XSMgLJL0Hnww/c1", "SHA256 crypt vector")
   assert(crypt_sha256("", "$5$salt") == "$5$salt$HrcUzzoef72uxM/YhTU5BAi419Fblqlq//zyM.rIOG0", "SHA256 crypt empty")
   assert(crypt_sha512("password", "$6$salt") == "$6$salt$IxDD3jeSOb5eB1CX5LBsqZFVkJdido3OUILO5Ifz5iwMuTS4XMS130MTSuDDl3aCI6WouIL9AjRbLCelDCy.g.", "SHA512 crypt vector")
   assert(crypt_sha512("", "$6$salt") == "$6$salt$r6qPcj2UeIkfklWHvleGJk8OKTInFYR/fxyuwcC656IWiZBpIFZ9.hMRG2ZQnnyMFrKOe461f9iT9Ljn0wJ5l.", "SHA512 crypt empty")
   assert(crypt_sha256("password", "$5$rounds=1000$salt") == "$5$rounds=1000$salt$p.wiWs2zrZ7irikO2AL64QDIJo00A3KDq2xWHpLJGgB", "SHA256 crypt rounds")
   assert(crypt_sha512("password", "$6$rounds=10000$salt") == "$6$rounds=10000$salt$dE5fLfpn2uXfkz.eouwYK/BjrHRu.piovQPjwlE06fDJHwMlg2l.IqEBUIfWBzf7YPXOAddB3FM7rnXHHKVNt.", "SHA512 crypt rounds")
   assert(crypt_sha512("password", "$6$longsalt0123456789") == "$6$longsalt01234567$7VT0MHBTsGu2OmxDDaLth3ZoH.4PEIpJ69CSAnswJoL4uiZBywVD7tSxI6ZBdAvUOQ.zwl6eXZFp1wnFlux5W/", "SHA512 crypt salt truncation")
   assert(crypt_bsdi("password", "_EQ0.jzhS") == "_EQ0.jzhSVeUyoSqLupI", "BSDi published vector")
   assert(crypt_bsdi("x", "_........") == "", "BSDi zero rounds rejected")
   assert(crypt_bigcrypt("passphrase", "qiyh4XPJGsOZ2MEAyLkfWqeQ") == "qiyh4XPJGsOZ2MEAyLkfWqeQ", "bigcrypt published vector")
   assert(crypt_bigcrypt("This is very long passwd", "f8.SVpL2fvwjkAnxn8/rgTkwvrif6bjYB5c") == "f8.SVpL2fvwjkAnxn8/rgTkwvrif6bjYB5c", "bigcrypt long password")
   assert(crypt_nt("password", "$3$") == "$3$$8846f7eaee8fb117ad06bdd830b7586c", "NT hash format")
   assert(hash.md4_hex([97,98,99]) == "a448017aaf21d8525fc10ae87aa6729d", "MD4 abc vector")
   assert(hash.md4_hex([]) == "31d6cfe0d16ae931b73c59d7e0c089c0", "MD4 empty vector")
   assert(crypt_hash("password", "$1$") == "$1$$I2o9Z7NcvQAKp7wyCTlia0", "MD5 empty salt")
   assert(crypt_hash("pässwörd", "$1$./Az09") == "$1$./Az09$gYkHfTLZrKEdTy6GAVvsY1", "MD5 UTF-8 bytes")
   assert(crypt_hash("password", "$5$rounds=1000$$") == "$5$rounds=1000$$YwQnHQDOPsCJlryuA75uU221CK6G/vNP6xF0y89gq18", "SHA256 empty salt")
   assert(crypt_hash("password", "$5$rounds=1000$abcdefghijklmnopq") == "$5$rounds=1000$abcdefghijklmnop$0.i7pTkgRcrwt4JftU7Ve3MEMb/4W.rkuUQqGV6THd8", "SHA256 truncated salt")
   assert(crypt_hash("password", "$6$rounds=1000$") == "$6$rounds=1000$$6TFP.7u1vZP5A9fccvmUPteI8f29BLhgfqL1XEQqcrvqTSKKw5SBa2qw1sOwLEQ41Dhl1u/Jbi2hRHRYCdxuv0", "SHA512 empty salt")
   assert(crypt_hash("password", "") == "", "empty setting rejected")
   assert(crypt_hash("password", "a!") == "", "invalid DES alphabet rejected")
   assert(crypt_hash("password", "$5$rounds=x$salt") == "", "nondecimal rounds rejected")
   assert(crypt_hash("password", "$6$rounds=1000salt") == "", "missing rounds separator rejected")
   assert(crypt_hash("password", "$5$rounds=999$salt") == "", "rounds below minimum rejected")
   assert(crypt_hash("password", "$6$rounds=01000$salt") == "", "leading zero rounds rejected")
   assert(crypt_hash("password", "$1$bad:salt") == "", "invalid MD5 salt rejected")
   assert(crypt_hash("password", "$5$rounds=1000$salt with space") == "", "invalid SHA salt rejected")
   print("✓ core.math.password.crypt self-test passed")
}
