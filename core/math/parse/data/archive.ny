;; Read a bounded directory from a ZIP or uncompressed TAR.
;; Names are display data only. No entry is opened or decompressed.
module core.math.parse.data.archive(zip_entries, zip_tail_entries, tar_entries)
use core
use core.str as str
use core.os.atomic as atom

fn _u16(str data, int i) int { load8(data, i) + load8(data, i + 1) * 256 }

fn _u32(str data, int i) int { _u16(data, i) + _u16(data, i + 2) * 65536 }

fn _u64(str data, int i) int {
   def hi = _u32(data, i + 4)
   if hi >= 2147483648 { return -1 }
   hi * 4294967296 + _u32(data, i)
}

;; In a ZIP64 extra field, the uncompressed size comes first when its
;; central directory value is the 32-bit sentinel.
fn _zip64_size(str data, int start, int end) int {
   mut pos = start
   while pos + 4 <= end {
      def kind = _u16(data, pos)
      def length = _u16(data, pos + 2)
      pos += 4
      if length > end - pos { return -1 }
      if kind == 1 { return length >= 8 ? _u64(data, pos) : -1 }
      pos += length
   }
   -1
}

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

fn zip_entries(str data, ptr stop=0) dict { zip_tail_entries(data, 0, stop) }

;; The input must end at EOF. Absolute offsets are relative to the file, not
;; this buffer, and every record we inspect must lie inside the supplied tail.
fn zip_tail_entries(str data, int file_offset, ptr stop=0) dict {
   if file_offset < 0 { return {} }
   ;; Locate the end record, accounting for a trailing ZIP comment.
   mut end = data.len - 22
   while end >= 0 && end >= data.len - 65557 {
      if stop && (end & 1023) == 0 && atom.atomic_load(stop) != 0 { return {} }
      if load8(data, end) == 80 && _u32(data, end) == 0x06054b50 && end + 22 + _u16(data, end + 20) == data.len { break }
      end -= 1
   }
   if end < 0 || end < data.len - 65557 || _u32(data, end + 4) != 0 { return {} }
   mut count = _u16(data, end + 10)
   mut pos = _u32(data, end + 16)
   mut length = _u32(data, end + 12)
   mut directory_end = end
   def count_on_disk = _u16(data, end + 8)
   def locator = end - 20
   if (pos < file_offset || pos - file_offset + length != end) && locator >= 0 && _u32(data, locator) == 0x07064b50 {
      if _u32(data, locator + 4) != 0 || _u32(data, locator + 16) != 1 { return {} }
      def absolute_record = _u64(data, locator + 8)
      if absolute_record < file_offset { return {} }
      def record = absolute_record - file_offset
      if record < 0 || record > locator - 56 || _u32(data, record) != 0x06064b50 { return {} }
      if _u64(data, record + 4) != locator - record - 12 { return {} }
      if _u32(data, record + 16) != 0 || _u32(data, record + 20) != 0 { return {} }
      def wide_count = _u64(data, record + 32)
      def wide_length = _u64(data, record + 40)
      def wide_pos = _u64(data, record + 48)
      if wide_count < 0 || _u64(data, record + 24) != wide_count { return {} }
      if (count != 65535 && count != wide_count) || (count_on_disk != 65535 && count_on_disk != wide_count) { return {} }
      if (length != 4294967295 && length != wide_length) || (pos != 4294967295 && pos != wide_pos) { return {} }
      count = wide_count
      length = wide_length
      pos = wide_pos
      directory_end = record
   } elif count == 65535 || count_on_disk != count {
      return {}
   }
   if pos < file_offset { return {} }
   pos -= file_offset
   if pos > directory_end || length != directory_end - pos || count > length / 46 { return {} }
   mut rows = []
   while rows.len < count && rows.len < 512 {
      if stop && atom.atomic_load(stop) != 0 { return {} }
      if pos + 46 > directory_end || _u32(data, pos) != 0x02014b50 { return {} }
      def length = _u16(data, pos + 28)
      def extra = pos + 46 + length
      def extra_end = extra + _u16(data, pos + 30)
      def next = extra_end + _u16(data, pos + 32)
      if length == 0 || next > directory_end { return {} }
      mut size = _u32(data, pos + 24)
      if size == 4294967295 { size = _zip64_size(data, extra, extra_end) }
      if size < 0 { return {} }
      def name = _name(data, pos + 46, length)
      rows = rows.append([name, size, str.endswith(name, "/")])
      pos = next
   }
   if rows.len == count && pos != directory_end { return {} }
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

;; PAX lengths count the decimal prefix, the record text, and its newline.
;; Only metadata that changes the listing or the next header offset is kept.
fn _pax(str data, int start, int end, ptr stop) dict {
   mut result = {"ok":true}
   mut pos = start
   while pos < end {
      if stop && atom.atomic_load(stop) != 0 { return {} }
      mut sep = pos
      mut length = 0
      while sep < end && load8(data, sep) != 32 {
         def digit = load8(data, sep) - 48
         if digit < 0 || digit > 9 { return {} }
         length = length * 10 + digit
         if length > end - pos { return {} }
         sep += 1
      }
      def next = pos + length
      if sep == pos || next <= sep + 3 || load8(data, next - 1) != 10 { return {} }
      mut eq = sep + 1
      while eq < next - 1 && load8(data, eq) != 61 { eq += 1 }
      if eq == sep + 1 || eq == next - 1 { return {} }
      def key = str._substr(data, sep + 1, eq)
      if str.startswith(key, "GNU.sparse.") || key == "SUN.holesdata" ||
      key == "SCHILY.realsize" || key == "SCHILY.filetype" { return {} }
      if key == "path" { result = result.set(key, _name(data, eq + 1, next - eq - 2)) }
      if key == "size" {
         mut size = 0
         if eq + 1 == next - 1 { size = -1 }
         for i in range(eq + 1, next - 1) {
            def digit = load8(data, i) - 48
            if digit < 0 || digit > 9 { return {} }
            size = size * 10 + digit
            if size > data.len { return {} }
         }
         result = result.set(key, size)
      }
      pos = next
   }
   result
}

fn tar_entries(str data, ptr stop=0) dict {
   mut pos = 0
   mut rows = []
   mut global_size = -1
   mut local_size = -2
   mut global_path = ""
   mut local_path = ""
   mut local_path_set = false
   mut pending = false
   while pos + 512 <= data.len {
      if stop && atom.atomic_load(stop) != 0 { return {} }
      mut sum = 0
      for i in range(512) { sum += load8(data, pos + i) }
      if sum == 0 { return pending ? {} : {"entries":rows, "limited":false} }
      if rows.len == 512 { return {"entries":rows, "limited":true} }
      for i in range(8) { sum += 32 - load8(data, pos + 148 + i) }
      if sum != _octal(data, pos + 148, 8) { return {} }
      mut size = _octal(data, pos + 124, 12)
      def kind = load8(data, pos + 156)
      def payload = pos + 512
      if kind == 120 || kind == 103 || kind == 76 || kind == 75 {
         if size <= 0 || size > 65536 || size > data.len - payload { return {} }
         if kind == 120 || kind == 103 {
            def fields = _pax(data, payload, payload + size, stop)
            if !fields.contains("ok") { return {} }
            if fields.contains("size") {
               def size_value = int(fields.get("size"))
               if kind == 103 { global_size = size_value }
               else { local_size = size_value }
            }
            if fields.contains("path") {
               def path_value = to_str(fields.get("path"))
               if kind == 103 { global_path = path_value }
               else {
                  local_path = path_value
                  local_path_set = true
               }
            }
         } elif kind == 76 {
            local_path = _name(data, payload, size)
            local_path_set = true
         }
         if kind != 103 { pending = true }
         pos = payload + ((size + 511) & -512)
         continue
      }
      if kind != 0 && (kind < 48 || kind > 55) { return {} }
      def override_size = local_size != -2 ? local_size : global_size
      if override_size >= 0 { size = override_size }
      if size < 0 || size > data.len - payload { return {} }
      mut name = _name(data, pos, 100)
      if str._substr(data, pos + 257, pos + 262) == "ustar" && load8(data, pos + 262) == 0 {
         def prefix = _name(data, pos + 345, 155)
         if prefix != "" { name = prefix + "/" + name }
      }
      def override_name = local_path_set ? local_path : global_path
      if override_name != "" { name = override_name }
      if name == "" { return {} }
      rows = rows.append([name, size, kind == 53 || str.endswith(name, "/")])
      pos = payload + ((size + 511) & -512)
      local_size = -2
      local_path_set = false
      pending = false
   }
   return {}
}
