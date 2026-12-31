;; Keywords: data serialization json parse
;; JavaScript Object Notation (JSON) Parser and Generator for Nytrix
;; Reference:
;; - https://www.rfc-editor.org/rfc/rfc8259.html
;; References:
;; - core.math.parse.data
;; - core.math.parse
module core.math.parse.data.json(json_decode, json_try_decode,
   json_try_decode_bounded, json_last_error,
   json_encode)
use core
use core.dict
use core.str as str
use core.common as common
use core.math.float as f
use core.encoding as codec
use core.str (ascii_is_digit)

mut _json_error = ""

;; Decoder state is one raw block, so the hot paths read and write plain
;; integers instead of boxed list slots (the list version spent most of its
;; time in slot access and boxing). The source travels as a typed `str`.
;;   +0 cursor   +8 byte size   +16 error code (0 = none)   +24 depth limit
def int _JS_POS = 0
def int _JS_SIZE = 8
def int _JS_ERR = 16
def int _JS_DEPTH = 24

fn json_last_error() str {
   "Returns the error from the last decode attempt(empty string on success)."
   _json_error
}

fn _json_error_text(int code) str {
   match code {
      1 -> "unexpected end of input"
      2 -> "JSON nesting limit exceeded"
      3 -> "unexpected token"
      4 -> "expected '{'"
      5 -> "expected string key"
      6 -> "expected ':' after object key"
      7 -> "expected ',' or '}' in object"
      8 -> "expected '['"
      9 -> "expected ',' or ']' in array"
      10 -> "expected string"
      11 -> "invalid control character in string"
      12 -> "unterminated string"
      13 -> "unterminated escape sequence"
      14 -> "invalid unicode escape"
      15 -> "invalid unicode surrogate pair"
      16 -> "invalid escape sequence"
      17 -> "invalid number"
      18 -> "leading zero in number"
      19 -> "invalid fraction in number"
      20 -> "invalid exponent in number"
      21 -> "unexpected end while parsing literal"
      22 -> "invalid literal"
      23 -> "trailing characters after JSON value"
      _ -> "invalid JSON"
   }
}

@inline
fn _json_fail(ptr st, int code) int {
   "Records the first error only; later ones are consequences."
   if load64(st, _JS_ERR) == 0 { store64(st, code, _JS_ERR) }
   0
}

@inline
fn _json_failed(ptr st) bool { load64(st, _JS_ERR) != 0 }

fn _json_make_result(bool ok, any value, str err, int pos) dict {
   mut r = dict(8)
   r["ok"] = ok
   r["value"] = value
   r["error"] = err
   r["pos"] = pos
   r
}

@inline
fn _json_is_ws(int c) bool {
   c == 9 || c == 10 || c == 13 || c == 32
}

fn _json_skip_ws(str s, ptr st) int {
   "Moves the cursor past whitespace and returns the next byte, or -1 at the end."
   def int n = load64(st, _JS_SIZE)
   mut int pos = load64(st, _JS_POS)
   while pos < n {
      def int c = load8(s, pos)
      if !_json_is_ws(c) {
         store64(st, pos, _JS_POS)
         return c
      }
      pos += 1
   }
   store64(st, pos, _JS_POS)
   -1
}

fn _json_hex4(str s, int start) int {
   mut int cp = 0
   mut int k = 0
   while k < 4 {
      def hv = codec.hex_digit_value(load8(s, start + k))
      if hv < 0 { return -1 }
      cp = cp * 16 + hv
      k += 1
   }
   cp
}

fn _json_parse_literal(str s, ptr st, str lit, any value) any {
   def int n = load64(st, _JS_SIZE)
   def int pos = load64(st, _JS_POS)
   def int m = lit.len
   if pos + m > n { return _json_fail(st, 21) }
   mut int i = 0
   while i < m {
      if load8(s, pos + i) != load8(lit, i) { return _json_fail(st, 22) }
      i += 1
   }
   store64(st, pos + m, _JS_POS)
   value
}

fn _json_parse_val(str s, ptr st, int depth) any {
   def int c = _json_skip_ws(s, st)
   if c < 0 { return _json_fail(st, 1) }
   if c == 123 || c == 91 {
      def int max_depth = load64(st, _JS_DEPTH)
      if max_depth > 0 && depth >= max_depth { return _json_fail(st, 2) }
      if c == 123 { return _json_parse_obj(s, st, depth + 1) }
      return _json_parse_arr(s, st, depth + 1)
   }
   if c == 34 { return _json_parse_str(s, st) }
   if c == 116 { return _json_parse_literal(s, st, "true", true) }
   if c == 102 { return _json_parse_literal(s, st, "false", false) }
   if c == 110 { return _json_parse_literal(s, st, "null", nil) }
   if c == 45 || ascii_is_digit(c) { return _json_parse_num(s, st) }
   _json_fail(st, 3)
   ""
}

fn _json_parse_obj(str s, ptr st, int depth) any {
   ;; The caller saw '{' at the cursor.
   store64(st, load64(st, _JS_POS) + 1, _JS_POS)
   mut d = dict(8)
   if _json_skip_ws(s, st) == 125 {
      store64(st, load64(st, _JS_POS) + 1, _JS_POS)
      return d
   }
   while 1 {
      if _json_skip_ws(s, st) != 34 { return _json_fail(st, 5) }
      def key = _json_parse_str(s, st)
      if _json_failed(st) { return 0 }
      if _json_skip_ws(s, st) != 58 { return _json_fail(st, 6) }
      store64(st, load64(st, _JS_POS) + 1, _JS_POS)
      def val = _json_parse_val(s, st, depth)
      if _json_failed(st) { return 0 }
      d = dict_set(d, key, val)
      def int c = _json_skip_ws(s, st)
      if c == 44 {
         store64(st, load64(st, _JS_POS) + 1, _JS_POS)
         continue
      }
      if c == 125 {
         store64(st, load64(st, _JS_POS) + 1, _JS_POS)
         return d
      }
      return _json_fail(st, 7)
   }
}

fn _json_parse_arr(str s, ptr st, int depth) any {
   ;; The caller saw '[' at the cursor.
   store64(st, load64(st, _JS_POS) + 1, _JS_POS)
   mut list l = list(8)
   if _json_skip_ws(s, st) == 93 {
      store64(st, load64(st, _JS_POS) + 1, _JS_POS)
      return l
   }
   while 1 {
      def any val = _json_parse_val(s, st, depth)
      l = l.append(val)
      ;; On growth a mixed numeric list can store a boxed integer zero as nil.
      ;; Preserve JSON zero (not null) in long arrays, e.g. glTF matrices.
      if is_int(val) && val==0 && is_nil(l[l.len-1]) { l[l.len-1]=0 }
      if _json_failed(st) { return 0 }
      def int c = _json_skip_ws(s, st)
      if c == 44 {
         store64(st, load64(st, _JS_POS) + 1, _JS_POS)
         continue
      }
      if c == 93 {
         store64(st, load64(st, _JS_POS) + 1, _JS_POS)
         return l
      }
      return _json_fail(st, 9)
   }
}

fn _json_copy_str(str s, int start, int count) str {
   "Copies `count` bytes of `s` from `start` into a new counted string."
   if count <= 0 { return "" }
   def out = malloc(count + 1)
   if !out { return "" }
   init_str(out, count)
   memcpy(out, ptr_add(s, start), count)
   store8(out, 0, count)
   out
}

fn _json_parse_str(str s, ptr st) str {
   mut int pos = load64(st, _JS_POS)
   def int n = load64(st, _JS_SIZE)
   if pos >= n || load8(s, pos) != 34 {
      _json_fail(st, 10)
      return ""
   }
   pos += 1
   mut int scan_pos = pos
   mut bool has_esc = false
   while scan_pos < n {
      def int c = load8(s, scan_pos)
      if c >= 0 && c < 32 {
         _json_fail(st, 11)
         return ""
      }
      if c == 34 { break }
      if c == 92 {
         has_esc = true
         ;; Skip the escaped byte so an escaped quote does not terminate the
         ;; string. Unicode escape digits are scanned normally after `u`.
         scan_pos += 2
      } else {
         scan_pos += 1
      }
   }
   if scan_pos >= n {
      _json_fail(st, 12)
      return ""
   }
   if !has_esc {
      def str plain = _json_copy_str(s, pos, scan_pos - pos)
      store64(st, scan_pos + 1, _JS_POS)
      return plain
   }
   mut out = Builder(scan_pos - pos + 1)
   mut int cur = pos
   while cur < scan_pos {
      def int c = load8(s, cur)
      if c == 92 {
         cur += 1
         if cur >= scan_pos {
            _json_fail(st, 13)
            return ""
         }
         def int esc = load8(s, cur)
         if esc == 34 {
            out = builder_append_byte(out, 34)
         } elif esc == 92 {
            out = builder_append_byte(out, 92)
         } elif esc == 47 {
            out = builder_append_byte(out, 47)
         } elif esc == 98 {
            out = builder_append_byte(out, 8)
         } elif esc == 102 {
            out = builder_append_byte(out, 12)
         } elif esc == 110 {
            out = builder_append_byte(out, 10)
         } elif esc == 114 {
            out = builder_append_byte(out, 13)
         } elif esc == 116 {
            out = builder_append_byte(out, 9)
         } elif esc == 117 {
            if cur + 4 >= scan_pos {
               _json_fail(st, 14)
               return ""
            }
            mut int cp1 = _json_hex4(s, cur + 1)
            if cp1 < 0 {
               _json_fail(st, 14)
               return ""
            }
            cur = cur + 4
            mut int cp = cp1
            if cp1 >= 55296 && cp1 <= 56319 {
               if cur + 6 >= scan_pos {
                  _json_fail(st, 15)
                  return ""
               }
               if load8(s, cur + 1) != 92 || load8(s, cur + 2) != 117 {
                  _json_fail(st, 15)
                  return ""
               }
               def int cp2 = _json_hex4(s, cur + 3)
               if cp2 < 56320 || cp2 > 57343 {
                  _json_fail(st, 15)
                  return ""
               }
               cp = 65536 + ((cp1 - 55296) * 1024) + (cp2 - 56320)
               cur = cur + 6
            }
            if cp1 >= 56320 && cp1 <= 57343 {
               _json_fail(st, 15)
               return ""
            }
            if cp == 0 {
               out = builder_append_byte(out, 0)
            } elif cp < 128 {
               out = builder_append_byte(out, cp)
            } elif cp < 2048 {
               out = builder_append_byte(out, 192 | (cp >> 6))
               out = builder_append_byte(out, 128 | (cp & 63))
            } elif cp < 65536 {
               out = builder_append_byte(out, 224 | (cp >> 12))
               out = builder_append_byte(out, 128 | ((cp >> 6) & 63))
               out = builder_append_byte(out, 128 | (cp & 63))
            } else {
               out = builder_append_byte(out, 240 | (cp >> 18))
               out = builder_append_byte(out, 128 | ((cp >> 12) & 63))
               out = builder_append_byte(out, 128 | ((cp >> 6) & 63))
               out = builder_append_byte(out, 128 | (cp & 63))
            }
         } else {
            _json_fail(st, 16)
            return ""
         }
      } else {
         if c >= 0 && c < 32 {
            _json_fail(st, 11)
            return ""
         }
         out = builder_append_byte(out, c)
      }
      cur += 1
   }
   def str result = builder_to_str(out)
   builder_free(out)
   store64(st, scan_pos + 1, _JS_POS)
   result
}

fn _json_pow10(int k) f64 {
   "10^k for 0 <= k <= 22; every step is exact (5^22 < 2^53)."
   mut f64 p = 1.0
   mut int i = 0
   while i < k {
      p = p * 10.0
      i += 1
   }
   p
}

fn _json_parse_num(str s, ptr st) any {
   mut int pos = load64(st, _JS_POS)
   def int n = load64(st, _JS_SIZE)
   def int start = pos
   mut bool neg = false
   if pos < n && load8(s, pos) == 45 {
      neg = true
      pos += 1
   }
   if pos >= n { return _json_fail(st, 17) }
   ;; `mant` collects every significant digit (integer and fraction) while
   ;; there are at most 18 of them; `digits` counts them, `scale` is the
   ;; power of ten the fraction shifts by.
   mut int int_val = 0
   mut int mant = 0
   mut int digits = 0
   mut int scale = 0
   if load8(s, pos) == 48 {
      pos += 1
      if pos < n && ascii_is_digit(load8(s, pos)) { return _json_fail(st, 18) }
   } elif ascii_is_digit(load8(s, pos)) {
      while pos < n && ascii_is_digit(load8(s, pos)) {
         def int d = load8(s, pos) - 48
         int_val = int_val * 10 + d
         if mant != 0 || d != 0 {
            digits += 1
            if digits <= 18 { mant = mant * 10 + d } else { scale += 1 }
         }
         pos += 1
      }
   } else {
      return _json_fail(st, 17)
   }
   mut bool has_frac = false
   mut bool has_exp = false
   if pos < n && load8(s, pos) == 46 {
      has_frac = true
      pos += 1
      if pos >= n || !ascii_is_digit(load8(s, pos)) { return _json_fail(st, 19) }
      while pos < n && ascii_is_digit(load8(s, pos)) {
         def int d = load8(s, pos) - 48
         if mant != 0 || d != 0 {
            digits += 1
            if digits <= 18 {
               mant = mant * 10 + d
               scale -= 1
            }
         } else {
            scale -= 1
         }
         pos += 1
      }
   }
   mut int exp_val = 0
   mut bool exp_big = false
   if pos < n && (load8(s, pos) == 101 || load8(s, pos) == 69) {
      has_exp = true
      pos += 1
      mut bool exp_neg = false
      if pos < n && (load8(s, pos) == 43 || load8(s, pos) == 45) {
         exp_neg = load8(s, pos) == 45
         pos += 1
      }
      if pos >= n || !ascii_is_digit(load8(s, pos)) { return _json_fail(st, 20) }
      while pos < n && ascii_is_digit(load8(s, pos)) {
         if exp_val < 100000 { exp_val = exp_val * 10 + (load8(s, pos) - 48) } else { exp_big = true }
         pos += 1
      }
      if exp_neg { exp_val = 0 - exp_val }
   }
   if !has_frac && !has_exp {
      store64(st, pos, _JS_POS)
      return neg ? (0 - int_val) : int_val
   }
   ;; Exact fast path (Clinger): a mantissa below 2^53 times an exactly
   ;; representable power of ten rounds once, so it equals the correctly
   ;; rounded decimal. Anything else goes through the full conversion.
   def int e10 = scale + exp_val
   if !exp_big && digits <= 15 && e10 >= -22 && e10 <= 22 {
      mut f64 v = float(mant)
      if e10 >= 0 { v = v * _json_pow10(e10) } else { v = v / _json_pow10(0 - e10) }
      if neg { v = v * -1.0 }
      store64(st, pos, _JS_POS)
      return v
   }
   def str text = _json_copy_str(s, start, pos - start)
   def f64 res = str.atof(text)
   store64(st, pos, _JS_POS)
   return res
}

fn _json_try_decode(any s, int max_depth) dict {
   if !is_str(s) {
      _json_error = "json input must be a string"
      return _json_make_result(false, 0, _json_error, 0)
   }
   ;; Keep the input in a string-typed local before crossing the runtime ABI;
   ;; on Legacy LLVM a raw `any` can be passed as the boxed handle here.
   def str input = s
   def ptr st = zalloc(32)
   if !st {
      _json_error = "out of memory"
      return _json_make_result(false, 0, _json_error, 0)
   }
   defer { free(st) }
   store64(st, input.len, _JS_SIZE)
   store64(st, max_depth, _JS_DEPTH)
   def val = _json_parse_val(input, st, 0)
   _ = _json_skip_ws(input, st)
   if !_json_failed(st) && load64(st, _JS_POS) != input.len { _json_fail(st, 23) }
   def int pos = load64(st, _JS_POS)
   if !_json_failed(st) {
      _json_error = ""
      return _json_make_result(true, val, "", pos)
   }
   _json_error = _json_error_text(load64(st, _JS_ERR))
   _json_make_result(false, 0, _json_error, pos)
}

fn json_try_decode(any s) dict {
   "Decodes JSON and returns `{ok, value, error, pos}`."
   _json_try_decode(s, 0)
}

fn json_try_decode_bounded(any s, int max_depth) dict {
   "Decodes JSON while rejecting container nesting beyond `max_depth`."
   if max_depth <= 0 {
      return _json_make_result(false, nil,
         "maximum JSON depth must be positive", 0)
   }
   _json_try_decode(s, max_depth)
}

fn json_decode(any s) any {
   "Decodes JSON string and returns parsed value(`0` on error)."
   def res = json_try_decode(s)
   if res != 0 && res.get("ok", false) { return res.get("value", 0) }
   0
}

fn _json_hex_digit(int n) str {
   if n < 10 { return chr(48 + n) }
   chr(87 + n)
}

fn _json_escape_string(any s) str {
   if !is_str(s) { return "\"\"" }
   def n = s.len
   mut out = Builder(max(16, n + 8))
   out = builder_append(out, "\"")
   mut i = 0
   while i < n {
      def c = load8(s, i)
      match c {
         34 -> { out = builder_append(out, "\\\"") }
         92 -> { out = builder_append(out, "\\\\") }
         8 -> { out = builder_append(out, "\\b") }
         12 -> { out = builder_append(out, "\\f") }
         10 -> { out = builder_append(out, "\\n") }
         13 -> { out = builder_append(out, "\\r") }
         9 -> { out = builder_append(out, "\\t") }
         _ -> {
            if c < 32 {
               out = builder_append(out, "\\u00")
               out = builder_append(out, _json_hex_digit((c / 16) % 16))
               out = builder_append(out, _json_hex_digit(c % 16))
            } else {
               out = builder_append_byte(out, c)
            }
         }
      }
      i += 1
   }
   out = builder_append(out, "\"")
   def s_out = builder_to_str(out)
   builder_free(out)
   s_out
}

fn _json_encode_seq(any v) str {
   def n = v.len
   mut out = Builder(max(16, n * 8 + 8))
   out = builder_append(out, "[")
   mut i = 0
   while i < n {
      out = builder_append(out, json_encode(v.get(i)))
      if i + 1 < n { out = builder_append(out, ",") }
      i += 1
   }
   out = builder_append(out, "]")
   def s_out = builder_to_str(out)
   builder_free(out)
   s_out
}

fn json_encode(any obj) str {
   "Encodes Nytrix values into JSON string."
   if type(obj) == "bool" {
      if obj { return "true" }
      return "false"
   }
   if is_nil(obj) { return "null" }
   if is_int(obj) { return to_str(obj) }
   if f.is_float(obj) { return __f64_to_json_str(obj) }
   if is_str(obj) { return _json_escape_string(obj) }
   if is_list(obj) || is_tuple(obj) || is_set(obj) { return _json_encode_seq(obj) }
   if is_dict(obj) {
      ; Enumerate through the dictionary bridge: `dict_items` returns a typed
      ; list whose Legacy LLVM return ABI can be mistaken for a string.
      def keys = dict_keys(obj)
      def n = dict_len(obj)
      mut i = 0
      mut out = Builder(max(16, n * 12 + 8))
      out = builder_append(out, "{")
      while i < n {
         def k = keys.get(i)
         def v = dict_get(obj, k, 0)
         mut key = ""
         if is_str(k) { key = k }
         else { key = to_str(k) }
         out = builder_append(out, _json_escape_string(key))
         out = builder_append(out, ":")
         out = builder_append(out, json_encode(v))
         if i + 1 < n { out = builder_append(out, ",") }
         i += 1
      }
      out = builder_append(out, "}")
      def s_out = builder_to_str(out)
      builder_free(out)
      return s_out
   }
   "null"
}

#main {
   def raw = "{\"name\":\"ny\",\"version\":\"0.5.0\",\"tags\":[\"fast\",\"compiled\",\"llvm\"],\"meta\":{\"active\":true,\"score\":9}}"
   def parsed = json_decode(raw)
   assert_eq(parsed.get("name"), "ny", "json object string")
   assert_eq(parsed.get("version"), "0.5.0", "json object version")
   assert_eq(parsed.get("tags").get(2), "llvm", "json array")
   assert_eq(parsed.get("meta").get("score"), 9, "json nested object")
   def back = json_encode(parsed)
   assert(str_contains(back, "\"name\""), "json encoded name")
   assert(str_contains(back, "\"tags\""), "json encoded tags")
   print("✓ core.math.parse.data.json self-test passed")
}
