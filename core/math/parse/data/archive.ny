;; Read a bounded directory from a classic ZIP or uncompressed TAR.
;; Names are display data only. No entry is opened or decompressed.
module core.math.parse.data.archive(zip_entries, tar_entries)
use core
use core.str as str
use core.os.atomic as atom

fn _u16(str data, int i) int { load8(data, i) + load8(data, i + 1) * 256 }

fn _u32(str data, int i) int { _u16(data, i) + _u16(data, i + 2) * 65536 }

fn _name(str data, int start, int count) str {
   mut n = 0
   while n < count && n < 1024 && load8(data, start + n) != 0 {
      def c = load8(data, start + n)
      if c < 32 || c == 127 { return "(control characters in name)" }
      n += 1
   }
   if n == 1024 && count > n { return "(long name)" }
   def name = str._substr(data, start, start + n)
   str.utf8_valid(name) ? name : "(non-UTF-8 name)"
}

fn zip_entries(str data, ptr stop=0) dict {
   ;; Locate the end record, accounting for a trailing ZIP comment.
   mut end = data.len - 22
   while end >= 0 && end >= data.len - 65557 {
      if stop && (end & 1023) == 0 && atom.atomic_load(stop) != 0 { return {} }
      if load8(data, end) == 80 && _u32(data, end) == 0x06054b50 && end + 22 + _u16(data, end + 20) == data.len { break }
      end -= 1
   }
   if end < 0 || end < data.len - 65557 || _u32(data, end + 4) != 0 { return {} }
   def count = _u16(data, end + 10)
   mut pos = _u32(data, end + 16)
   if count == 65535 || _u16(data, end + 8) != count || pos + _u32(data, end + 12) != end { return {} }
   mut rows = []
   while rows.len < count && rows.len < 512 {
      if stop && atom.atomic_load(stop) != 0 { return {} }
      if pos + 46 > end || _u32(data, pos) != 0x02014b50 { return {} }
      def length = _u16(data, pos + 28)
      def next = pos + 46 + length + _u16(data, pos + 30) + _u16(data, pos + 32)
      def size = _u32(data, pos + 24)
      if length == 0 || next > end || size == 4294967295 { return {} }
      def name = _name(data, pos + 46, length)
      rows = rows.append([name, size, str.endswith(name, "/")])
      pos = next
   }
   if rows.len == count && pos != end { return {} }
   {"entries":rows, "limited":count > rows.len}
}

fn _octal(str data, int pos, int count) int {
   mut value = 0
   mut seen = false
   for i in range(count) {
      def c = load8(data, pos + i)
      if c == 0 || (seen && c == 32) { break }
      if c == 32 { continue }
      if c < 48 || c > 55 { return -1 }
      value = value * 8 + c - 48
      seen = true
   }
   seen ? value : -1
}

fn tar_entries(str data, ptr stop=0) dict {
   mut pos = 0
   mut rows = []
   while pos + 512 <= data.len {
      if stop && atom.atomic_load(stop) != 0 { return {} }
      mut sum = 0
      for i in range(512) { sum += load8(data, pos + i) }
      if sum == 0 { return {"entries":rows, "limited":false} }
      if rows.len == 512 { return {"entries":rows, "limited":true} }
      for i in range(8) { sum += 32 - load8(data, pos + 148 + i) }
      if sum != _octal(data, pos + 148, 8) { return {} }
      def size = _octal(data, pos + 124, 12)
      def kind = load8(data, pos + 156)
      ;; Extension records can override names or sizes. Fall back to the
      ;; raw view for those dialects instead of showing the wrong member.
      if size < 0 || (kind != 0 && (kind < 48 || kind > 55)) { return {} }
      mut name = _name(data, pos, 100)
      if name == "" { return {} }
      if str._substr(data, pos + 257, pos + 262) == "ustar" && load8(data, pos + 262) == 0 {
         def prefix = _name(data, pos + 345, 155)
         if prefix != "" { name = prefix + "/" + name }
      }
      rows = rows.append([name, size, kind == 53 || str.endswith(name, "/")])
      pos += 512 + ((size + 511) & -512)
   }
   return {}
}
