;; Keywords: platform window backend linux x11 common shared os ui input
;; Portable X11 utility operations shared by the native Linux window backend.
;; References:
;; - core.os.ui.window.platform.linux.x11
;; - core.os.ui.window
;; - core.os.ui.window.consts
module core.os.ui.window.platform.linux.x11.common(encodeUTF8, encodeUTF8String, decodeUTF8, convertLatin1toUTF8, parseUriList, dup_string)
use core
use core.str as str
use core.math.checked (checked_add)

fn _hex_value(int c) int {
   match c {
      48..57 -> c - 48
      65..70 -> c - 55
      97..102 -> c - 87
      _ -> -1
   }
}

fn _percent_decode_uri(any line) any {
   if !is_str(line) { return "" }
   def n = line.len
   def size_result = checked_add(n, 1)
   if !is_ok(size_result) { return 0 }
   def out = malloc(int(unwrap(size_result)))
   if !out { return 0 }
   mut src = 0
   mut dst = 0
   while src < n {
      if load8(line, src) == 37 && src + 2 < n {
         def hi = _hex_value(load8(line, src + 1))
         def lo = _hex_value(load8(line, src + 2))
         if hi >= 0 && lo >= 0 {
            store8(out, hi * 16 + lo, dst)
            src += 3
            dst += 1
            continue
         }
      }
      store8(out, load8(line, src), dst)
      src += 1
      dst += 1
   }
   store8(out, 0, dst)
   init_str(out, dst)
   out
}

fn encodeUTF8(any s, int codepoint) int {
   "Encode one Unicode codepoint into a caller-provided UTF-8 byte buffer."
   mut count = 0
   if codepoint < 0x80 {
      store8(s, codepoint, count)
      count += 1
   } elif codepoint < 0x800 {
      store8(s, 0xc0 + (codepoint / 64), count)
      count += 1
      store8(s, 0x80 + (codepoint % 64), count)
      count += 1
   } elif codepoint < 0x10000 {
      store8(s, 0xe0 + (codepoint / 4096), count)
      count += 1
      store8(s, 0x80 + ((codepoint / 64) % 64), count)
      count += 1
      store8(s, 0x80 + (codepoint % 64), count)
      count += 1
   } elif codepoint < 0x110000 {
      store8(s, 0xf0 + (codepoint / 262144), count)
      count += 1
      store8(s, 0x80 + ((codepoint / 4096) % 64), count)
      count += 1
      store8(s, 0x80 + ((codepoint / 64) % 64), count)
      count += 1
      store8(s, 0x80 + (codepoint % 64), count)
      count += 1
   }
   count
}

fn encodeUTF8String(int codepoint) any {
   "Returns a Ny string containing the UTF-8 sequence for `codepoint`."
   def out = malloc(5)
   if !out { return 0 }
   def n = encodeUTF8(out, codepoint)
   store8(out, 0, n)
   init_str(out, n)
   out
}

fn decodeUTF8(str s, int start=0) list {
   "Decode one UTF-8 sequence and return `[codepoint, next_index]`."
   if !is_str(s) { return [0, start] }
   def int n = __str_len(s)
   if start < 0 || start >= n { return [0, start] }
   def int first = load8(s, start)
   if first < 0x80 { return [first, from_int(start + 1)] }
   if first < 0xe0 {
      def int b1 = start + 1 < n ? load8(s, start + 1) : 0
      return [((first - 0xc0) * 64) + (b1 - 0x80), from_int(start + 2)]
   }
   if first < 0xf0 {
      def int b1 = start + 1 < n ? load8(s, start + 1) : 0
      def int b2 = start + 2 < n ? load8(s, start + 2) : 0
      return [((first - 0xe0) * 4096) + ((b1 - 0x80) * 64) +
         (b2 - 0x80), from_int(start + 3)]
   }
   def int b1 = start + 1 < n ? load8(s, start + 1) : 0
   def int b2 = start + 2 < n ? load8(s, start + 2) : 0
   def int b3 = start + 3 < n ? load8(s, start + 3) : 0
   [((first - 0xf0) * 262144) + ((b1 - 0x80) * 4096) +
      ((b2 - 0x80) * 64) + (b3 - 0x80), from_int(start + 4)]
}

fn convertLatin1toUTF8(any source) any {
   "Convert a Latin-1 byte string to UTF-8."
   if !is_str(source) { return "" }
   def n = source.len
   mut high_bytes = 0
   mut i = 0
   while i < n {
      if band(load8(source, i), 0x80) { high_bytes += 1 }
      i += 1
   }
   def data_size_result = checked_add(n, high_bytes)
   if !is_ok(data_size_result) { return 0 }
   def size_result = checked_add(int(unwrap(data_size_result)), 1)
   if !is_ok(size_result) { return 0 }
   def size = int(unwrap(size_result))
   def out = malloc(size)
   if !out { return 0 }
   mut src = 0
   mut dst = 0
   while src < n {
      dst += encodeUTF8(out + dst, load8(source, src))
      src += 1
   }
   store8(out, 0, dst)
   init_str(out, dst)
   out
}

fn parseUriList(any text) list {
   "Parse a text/uri-list payload and return decoded filesystem paths."
   if !is_str(text) { return list(0) }
   mut paths = list(8)
   def n = text.len
   mut i = 0
   while i < n {
      while i < n && (load8(text, i) == 10 || load8(text, i) == 13) { i += 1 }
      if i >= n { break }
      def start = i
      while i < n && load8(text, i) != 10 && load8(text, i) != 13 { i += 1 }
      mut line = str.str_slice(text, start, i)
      if line.len == 0 { continue }
      if load8(line, 0) == 35 { continue }
      if str.startswith(line, "file://") {
         line = str.str_slice(line, 7, line.len)
         mut slash = 0
         while slash < line.len && load8(line, slash) != 47 { slash += 1 }
         if slash < line.len { line = str.str_slice(line, slash, line.len) }
      }
      paths = paths.append(_percent_decode_uri(line))
   }
   paths
}

fn dup_string(any source) any {
   "Copy a Ny string into owned NUL-terminated string storage."
   if !is_str(source) { return "" }
   def n = source.len
   def size_result = checked_add(n, 1)
   if !is_ok(size_result) { return 0 }
   def out = malloc(int(unwrap(size_result)))
   if !out { return 0 }
   init_str(out, n)
   mut i = 0
   while i < n {
      store8(out, load8(source, i), i)
      i += 1
   }
   store8(out, 0, n)
   out
}

fn _x11_common_test_latin1(list bytes) any {
   def n = bytes.len
   def size_result = checked_add(n, 1)
   if !is_ok(size_result) { return "" }
   def out = malloc(int(unwrap(size_result)))
   if !out { return "" }
   init_str(out, n)
   mut i = 0
   while i < n {
      store8(out, bytes.get(i), i)
      i += 1
   }
   store8(out, 0, n)
   out
}

#main {
   def euro = encodeUTF8String(0x20ac)
   def decoded = decodeUTF8(euro, 0)
   assert(euro == str.chr(0x20ac) && decoded.get(0) == 0x20ac && decoded.get(1) == euro.len, "x11 common utf8")
   def latin1 = _x11_common_test_latin1([65, 233])
   assert(convertLatin1toUTF8(latin1) == ("A" + str.chr(233)), "convertLatin1toUTF8")
   def parsed = parseUriList("file:///var/demo/a%20b\r\n#ignored\nfile://host/opt/demo/test")
   assert(parsed.len == 2 && parsed.get(0) == "/var/demo/a b" && parsed.get(1) == "/opt/demo/test" && dup_string("copy") == "copy", "x11 common uri/string")
   print("✓ core.os.ui.window.platform.linux.x11.common self-test passed")
}
