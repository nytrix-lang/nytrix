;; Keywords: core encoding base64 base64url hex url percent RFC4648 RFC3986
;; Strict byte codecs. Raw decoders return an owned pointer (free with free),
;; or null for malformed input. The caller knows the decoded byte count from
;; base64_decoded_len/base64url_decoded_len or hex source length / 2.
;; Text decoders reject malformed input with panic and preserve binary bytes.
module core.encoding(base64_encode, base64_decode, base64url_encode,
   base64url_decode, hex_encode, hex_decode, url_encode, url_decode,
   percent_encode, percent_decode, base64_decoded_len,
   base64url_decoded_len, base64_decode_text, base64url_decode_text,
   hex_decode_text, hex_digit_value, percent_is_valid)
use core
use core.math.simmd as simmd

def _ENC_MAX = 9223372036854775807
def _B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
def _B64URL = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_"
def _HEX = "0123456789abcdef"
def _HEX_UP = "0123456789ABCDEF"

fn _b64_value(int c, bool url) int {
   def upper = int(c >= 65) * int(c <= 90)
   def lower = int(c >= 97) * int(c <= 122)
   def digit = int(c >= 48) * int(c <= 57)
   def sym62 = int(c == (url ? 45 : 43))
   def sym63 = int(c == (url ? 95 : 47))
   def valid = upper + lower + digit + sym62 + sym63
   def value = upper * (c - 65) + lower * (c - 71) +
      digit * (c + 4) + sym62 * 62 + sym63 * 63
   valid * (value + 1) - 1
}

fn _hex_value(int c) int {
   def digit = int(c >= 48) * int(c <= 57)
   def upper = int(c >= 65) * int(c <= 70)
   def lower = int(c >= 97) * int(c <= 102)
   def valid = digit + upper + lower
   def value = digit * (c - 48) + upper * (c - 55) + lower * (c - 87)
   valid * (value + 1) - 1
}

fn hex_digit_value(int c) int {
   "Strict ASCII hexadecimal nibble, or -1 for an invalid byte."
   _hex_value(c)
}

fn _new_buffer(int n) ptr {
   if n < 0 || n >= _ENC_MAX { return 0 }
   malloc(n + 1)
}

fn _base64_encode(ptr data, int n, bool url) str {
   if n < 0 || (n > 0 && !data) || n > (_ENC_MAX - 4) / 4 * 3 { return "" }
   if n == 0 { return "" }
   def alphabet = url ? _B64URL : _B64
   def size = ((n + 2) / 3) * 4
   def out = _new_buffer(size)
   if !out { return "" }
   mut i = 0
   mut j = 0
   while i < n {
      def a = load8(data, i) & 255
      def b = i + 1 < n ? load8(data, i + 1) & 255 : 0
      def c = i + 2 < n ? load8(data, i + 2) & 255 : 0
      store8(out, load8(alphabet, a >> 2), j)
      store8(out, load8(alphabet, ((a & 3) << 4) | (b >> 4)), j + 1)
      store8(out, i + 1 < n ? load8(alphabet, ((b & 15) << 2) | (c >> 6)) : 61, j + 2)
      store8(out, i + 2 < n ? load8(alphabet, c & 63) : 61, j + 3)
      i += 3
      j += 4
   }
   store8(out, 0, size)
   init_str(out, size)
}

fn base64_encode(ptr data, int n) str {
   "Encode n bytes from data as padded RFC 4648 Base64."
   _base64_encode(data, n, false)
}

fn base64url_encode(ptr data, int n) str {
   "Encode n bytes as padded URL-safe RFC 4648 Base64."
   _base64_encode(data, n, true)
}

;; Validate every byte before reporting an error. No prefix-dependent early
;; rejection and no partial decoded output are exposed to the caller.
fn _base64_valid(str text, bool url) bool {
   def n = text.len
   if url {
      if n % 4 == 1 { return false }
   } elif n % 4 != 0 { return false }
   mut padding = 0
   if n > 0 && load8(text, n - 1) == 61 { padding += 1 }
   if n > 1 && load8(text, n - 2) == 61 { padding += 1 }
   mut bad = 0
   if padding > 0 && n % 4 != 0 { bad = 1 }
   if padding > 2 { bad = 1 }
   mut i = 0
   while i < n {
      def c = load8(text, i)
      def v = _b64_value(c, url)
      if c == 61 {
         if i < n - padding { bad = 1 }
      } elif v < 0 { bad = 1 }
      i += 1
   }
   ;; RFC 4648 requires unused trailing bits to be zero.
   if n > 0 {
      def meaningful = n - padding
      if meaningful % 4 == 2 && (_b64_value(load8(text, meaningful - 1), url) & 15) != 0 { bad = 1 }
      if meaningful % 4 == 3 && (_b64_value(load8(text, meaningful - 1), url) & 3) != 0 { bad = 1 }
      if meaningful % 4 == 1 { bad = 1 }
   }
   bad == 0
}

fn _base64_size(str text) int {
   def n = text.len
   mut padding = 0
   if n > 0 && load8(text, n - 1) == 61 { padding += 1 }
   if n > 1 && load8(text, n - 2) == 61 { padding += 1 }
   (n / 4) * 3 + (n % 4 == 2 ? 1 : (n % 4 == 3 ? 2 : 0)) - padding
}

fn base64_decoded_len(str text) int {
   "Decoded size, or -1 for malformed padded standard Base64."
   _base64_valid(text, false) ? _base64_size(text) : -1
}

fn base64url_decoded_len(str text) int {
   "Decoded size, or -1 for malformed padded or unpadded Base64URL."
   _base64_valid(text, true) ? _base64_size(text) : -1
}

@returns_owned
fn _base64_decode(str text, bool url) ptr {
   def valid = _base64_valid(text, url)
   ;; Process the same byte count for malformed and valid input. Delay the
   ;; error result until after the full decode pass, then discard bad output.
   def n = text.len
   def out = _new_buffer(n)
   if !out { return 0 }
   mut i = 0
   mut j = 0
   while i < n {
      def a = _b64_value(load8(text, i), url) & 63
      def b = i + 1 < n ? _b64_value(load8(text, i + 1), url) & 63 : 0
      def c = i + 2 < n ? _b64_value(load8(text, i + 2), url) : 0
      def d = i + 3 < n ? _b64_value(load8(text, i + 3), url) : 0
      store8(out, (a << 2) | (b >> 4), j)
      j += 1
      if j < n {
         store8(out, ((b & 15) << 4) | (c >> 2), j)
         j += 1
      }
      if j < n {
         store8(out, ((c & 3) << 6) | d, j)
         j += 1
      }
      i += 4
   }
   if !valid { free(out) return 0 }
   def size = _base64_size(text)
   store8(out, 0, size)
   out
}

@returns_owned
fn base64_decode(str text) ptr {
   "Decode strict standard Base64 to owned bytes, null on invalid input."
   _base64_decode(text, false)
}

@returns_owned
fn base64url_decode(str text) ptr {
   "Decode padded or unpadded URL-safe Base64 to owned bytes, null on invalid input."
   _base64_decode(text, true)
}

fn base64_decode_text(str text) str {
   "Strict standard Base64 decoder preserving embedded NUL and non-UTF8 bytes."
   def out = base64_decode(text)
   if !out { panic("invalid Base64 input") }
   init_str(out, _base64_size(text))
}

fn base64url_decode_text(str text) str {
   "Strict Base64URL decoder preserving embedded NUL and non-UTF8 bytes."
   def out = base64url_decode(text)
   if !out { panic("invalid Base64URL input") }
   init_str(out, _base64_size(text))
}

fn hex_encode(ptr data, int n) str {
   "Encode n bytes as lowercase hexadecimal."
   if n < 0 || (n > 0 && !data) || n > (_ENC_MAX - 1) / 2 { return "" }
   def out = _new_buffer(n * 2)
   if !out { return "" }
   mut i = 0
   while i < n {
      def b = load8(data, i) & 255
      store8(out, load8(_HEX, b >> 4), i * 2)
      store8(out, load8(_HEX, b & 15), i * 2 + 1)
      i += 1
   }
   store8(out, 0, n * 2)
   init_str(out, n * 2)
}

@returns_owned
fn hex_decode(str text) ptr {
   "Decode strict even-length hexadecimal to owned bytes, null on invalid input."
   def n = text.len
   if n % 2 != 0 { return 0 }
   def out = _new_buffer(n / 2)
   if !out { return 0 }
   mut i = 0
   mut bad = 0
   while i < n {
      def hi = _hex_value(load8(text, i))
      def lo = _hex_value(load8(text, i + 1))
      if hi < 0 || lo < 0 { bad = 1 }
      store8(out, ((hi & 15) << 4) | (lo & 15), i / 2)
      i += 2
   }
   if bad != 0 { free(out) return 0 }
   store8(out, 0, n / 2)
   out
}

fn hex_decode_text(str text) str {
   "Decode strict hex to a byte string; panic on malformed input."
   def out = hex_decode(text)
   if !out { panic("invalid hex input") }
   init_str(out, text.len / 2)
}

fn _unreserved(int c) bool {
   (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
   (c >= 48 && c <= 57) || c == 45 || c == 46 || c == 95 || c == 126
}

fn _percent_encode(str text, bool plus) str {
   def n = text.len
   if n > (_ENC_MAX - 1) / 3 { return "" }
   def out = _new_buffer(n * 3)
   if !out { return "" }
   mut i = 0
   mut j = 0
   while i < n {
      def c = load8(text, i) & 255
      if _unreserved(c) {
         store8(out, c, j)
         j += 1
      } elif plus && c == 32 {
         store8(out, 43, j)
         j += 1
      } else {
         store8(out, 37, j)
         store8(out, load8(_HEX_UP, c >> 4), j + 1)
         store8(out, load8(_HEX_UP, c & 15), j + 2)
         j += 3
      }
      i += 1
   }
   store8(out, 0, j)
   init_str(out, j)
}

fn percent_encode(str text) str {
   "Percent-encode RFC 3986 unreserved ASCII; space becomes %20."
   _percent_encode(text, false)
}

fn url_encode(str text) str {
   "Encode an application/x-www-form-urlencoded component; space becomes +."
   _percent_encode(text, true)
}

;; Vector scan for the common '%' free case, with a portable scalar fallback.
;; Even if an escape is invalid, validation scans the entire source.
fn _percent_valid(str text) bool {
   def n = text.len
   mut i = 0
   mut bad = 0
   if n >= 128 && (simmd.has_sse2() || simmd.has_neon()) {
      def needle = malloc(16)
      if needle {
         mut k = 0
         while k < 16 { store8(needle, 37, k) k += 1 }
         while i + 16 <= n {
            if simmd.u8x16_cmpeq_mask_ptr(ptr_add(text, i), needle) != 0 { break }
            i += 16
         }
         free(needle)
      }
   }
   while i < n {
      if load8(text, i) == 37 {
         if i + 2 >= n { bad = 1 }
         else {
            if _hex_value(load8(text, i + 1)) < 0 || _hex_value(load8(text, i + 2)) < 0 { bad = 1 }
         }
      }
      i += 1
   }
   bad == 0
}

fn percent_is_valid(str text) bool {
   "Check every byte for complete, valid percent escapes."
   _percent_valid(text)
}

fn _percent_decode(str text, bool plus) str {
   def valid = _percent_valid(text)
   def n = text.len
   def out = _new_buffer(n)
   if !out { return "" }
   mut i = 0
   mut j = 0
   while i < n {
      def c = load8(text, i)
      if c == 37 && i + 2 < n {
         def hi = _hex_value(load8(text, i + 1))
         def lo = _hex_value(load8(text, i + 2))
         if hi >= 0 && lo >= 0 {
            store8(out, (hi << 4) | lo, j)
            i += 3
         } else {
            store8(out, c, j)
            i += 1
         }
      } elif plus && c == 43 {
         store8(out, 32, j)
         i += 1
      } else {
         store8(out, c, j)
         i += 1
      }
      j += 1
   }
   if !valid { free(out) panic("invalid percent encoding") }
   store8(out, 0, j)
   init_str(out, j)
}

fn percent_decode(str text) str {
   "Decode strict percent escapes, leaving + as a literal plus."
   _percent_decode(text, false)
}

fn url_decode(str text) str {
   "Decode strict URL form escapes and convert + into space."
   _percent_decode(text, true)
}
