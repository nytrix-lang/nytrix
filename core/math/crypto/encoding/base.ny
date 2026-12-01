;; Keywords: encoding base math crypto
;; Encoding routines for base/radix encoding and decoding.
;; Reference:
;; References:
;; - core.math.crypto.encoding
;; - core.math.crypto
module core.math.crypto.encoding.base(encode64, decode64, encode64_url, decode64_url, encode32, decode32, encode32_hex, decode32_hex, encode16, decode16)
use core
use core.str as str
use core.math.checked (checked_add, checked_mul)
use core.encoding as codec


fn _base_encode_capacity(int n, int input_chunk, int output_chunk) int {
   if n < 0 || input_chunk <= 0 || output_chunk <= 0 { return -1 }
   mut blocks = n / input_chunk
   if n % input_chunk != 0 { blocks += 1 }
   def body_result = checked_mul(blocks, output_chunk)
   if !is_ok(body_result) { return -1 }
   def capacity_result = checked_add(int(unwrap(body_result)), 8)
   if !is_ok(capacity_result) { return -1 }
   int(unwrap(capacity_result))
}

fn _base_builder_take(ptr b) str {
   def out = str.builder_to_str(b)
   str.builder_free(b)
   out
}

fn encode64(str data) str {
   "Encodes a byte string into Base64(RFC 4648 Section 4)."
   codec.base64_encode(ptr_add(data, 0), data.len)
}

fn decode64(str s) str {
   "Decodes a Base64 string into bytes(RFC 4648 Section 4)."
   codec.base64_decode_text(s)
}

fn encode64_url(str data) str {
   "Encodes a byte string into Base64 URL and Filename Safe(RFC 4648 Section 5)."
   codec.base64url_encode(ptr_add(data, 0), data.len)
}

fn decode64_url(str s) str {
   "Decodes a Base64 URL and Filename Safe string into bytes(RFC 4648 Section 5)."
   codec.base64url_decode_text(s)
}

fn _b32_unmap(int c, bool hex=false) int {
   if hex {
      return match c {
         48..57 -> c - 48
         65..86 -> c - 55
         97..118 -> c - 87
         _ -> -1
      }
   }
   return match c {
      65..90 -> c - 65
      97..122 -> c - 97
      50..55 -> c - 24
      _ -> -1
   }
}

fn _encode32_internal(str data, str alphabet, bool padding=true) str {
   if !is_str(data) { return "" }
   def n = data.len
   def capacity = _base_encode_capacity(n, 5, 8)
   if capacity < 0 { return "" }
   mut out = str.Builder(max(16, capacity))
   mut i = 0
   while i < n {
      def b1, b2 = load8(data, i) & 255, (i + 1 < n) ? (load8(data, i + 1) & 255) : 0
      def b3, b4 = (i + 2 < n) ? (load8(data, i + 2) & 255) : 0, (i + 3 < n) ? (load8(data, i + 3) & 255) : 0
      def b5 = (i + 4 < n) ? (load8(data, i + 4) & 255) : 0
      out = str.builder_append(out, chr(load8(alphabet, b1 >> 3)))
      out = str.builder_append(out, chr(load8(alphabet, ((b1 & 7) << 2) | (b2 >> 6))))
      if i + 1 < n {
         out = str.builder_append(out, chr(load8(alphabet, (b2 >> 1) & 31)))
         out = str.builder_append(out, chr(load8(alphabet, ((b2 & 1) << 4) | (b3 >> 4))))
      } elif padding {
         out = str.builder_append(out, "======")
         break
      }
      if i + 2 < n { out = str.builder_append(out, chr(load8(alphabet, ((b3 & 15) << 1) | (b4 >> 7)))) } elif padding {
         out = str.builder_append(out, "====")
         break
      }
      if i + 3 < n {
         out = str.builder_append(out, chr(load8(alphabet, (b4 >> 2) & 31)))
         out = str.builder_append(out, chr(load8(alphabet, ((b4 & 3) << 3) | (b5 >> 5))))
      } elif padding {
         out = str.builder_append(out, "===")
         break
      }
      if i + 4 < n { out = str.builder_append(out, chr(load8(alphabet, b5 & 31))) } elif padding {
         out = str.builder_append(out, "=")
         break
      }
      i += 5
   }
   _base_builder_take(out)
}

fn _decode32_internal(str s, bool hex=false) str {
   if !is_str(s) { return "" }
   def n = s.len
   mut out = malloc(n)
   if !out { return "" }
   mut p = 0
   mut bits = 0
   mut val = 0
   mut i = 0
   while i < n {
      def c = load8(s, i)
      if c == 61 { break }
      def v = _b32_unmap(c, hex)
      if v == -1 {
         i += 1
         continue
      }
      val = (val << 5) | v
      bits += 5
      if bits >= 8 {
         store8(out, (val >> (bits - 8)) & 255, p)
         p += 1
         bits -= 8
      }
      i += 1
   }
   init_str(out, p)
   out
}

fn encode32(str data) str {
   "Encodes a byte string into Base32(RFC 4648 Section 6)."
   _encode32_internal(data, "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
}

fn decode32(str s) str {
   "Decodes a Base32 string into bytes(RFC 4648 Section 6)."
   _decode32_internal(s, false)
}

fn encode32_hex(str data) str {
   "Encodes a byte string into Base32 with Hex Alphabet(RFC 4648 Section 7)."
   _encode32_internal(data, "0123456789ABCDEFGHIJKLMNOPQRSTUV")
}

fn decode32_hex(str s) str {
   "Decodes a Base32 Hex string into bytes(RFC 4648 Section 7)."
   _decode32_internal(s, true)
}

fn encode16(str data) str {
   "Encodes a byte string into Base16(Hex) (RFC 4648 Section 8)."
   str.upper(codec.hex_encode(ptr_add(data, 0), data.len))
}

fn decode16(str s) str {
   "Decodes a Base16(Hex) string into bytes(RFC 4648 Section 8)."
   codec.hex_decode_text(s)
}

#main {
   def s = "hello"
   def enc64 = encode64(s)
   assert(enc64 == "aGVsbG8=", "base64 encode")
   assert(decode64(enc64) == s, "base64 decode")
   def enc32 = encode32(s)
   assert(enc32 == "NBSWY3DP", "base32 encode")
   assert(decode32(enc32) == s, "base32 decode")
   def enc32hex = encode32_hex(s)
   assert(enc32hex == "D1IMOR3F", "base32 hex encode")
   assert(decode32_hex(enc32hex) == s, "base32 hex decode")
   assert(encode32_hex("") == "", "base32 hex vector 1")
   assert(encode32_hex("f") == "CO======", "base32 hex vector 2")
   assert(encode32_hex("fo") == "CPNG====", "base32 hex vector 3")
   assert(encode32_hex("foo") == "CPNMU===", "base32 hex vector 4")
   assert(encode32_hex("foob") == "CPNMUOG=", "base32 hex vector 5")
   assert(encode32_hex("fooba") == "CPNMUOJ1", "base32 hex vector 6")
   assert(encode32_hex("foobar") == "CPNMUOJ1E8======", "base32 hex vector 7")
   assert(decode32_hex("") == "", "base32 hex decode vector 1")
   assert(decode32_hex("CO======") == "f", "base32 hex decode vector 2")
   assert(decode32_hex("CPNG====") == "fo", "base32 hex decode vector 3")
   assert(decode32_hex("CPNMU===") == "foo", "base32 hex decode vector 4")
   assert(decode32_hex("CPNMUOG=") == "foob", "base32 hex decode vector 5")
   assert(decode32_hex("CPNMUOJ1") == "fooba", "base32 hex decode vector 6")
   assert(decode32_hex("CPNMUOJ1E8======") == "foobar", "base32 hex decode vector 7")
   def enc16 = encode16(s)
   assert(enc16 == "68656C6C6F", "base16 encode")
   assert(decode16(enc16) == s, "base16 decode")
   assert(decode16("68656c6c6f") == s, "base16 decode lowercase")
   assert(encode64_url("\xff\xff\xff") == "____", "base64 url encode")
   assert(decode64_url("____") == "\xff\xff\xff", "base64 url decode")
   assert(encode16("ABC") == "414243", "base16 encode uppercase hex")
   assert(decode16("414243") == "ABC", "base16 decode uppercase hex")
   assert(decode16("616263") == "abc", "base16 decode lowercase hex")
   assert(codec.hex_decode("41zz42") == 0, "base16 rejects invalid pairs")
   print("✓ core.math.crypto.encoding.base self-test passed")
}
