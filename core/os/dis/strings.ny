;; Keywords: reverse engineering binary strings printable scanner
;; Scans binary data for printable ASCII strings with stable offsets.
;; References:
;; - core
module core.os.dis.strings(scan)
use core

fn _scan_byte(any data, int i) int {
   ;; load8 is only valid on str/bytes; a list holds tagged words.
   if is_list(data) || is_tuple(data) { return int(data.get(i, 0)) & 255 }
   load8(data, i) & 255
}

fn scan(any bytes, int min_len=4, int limit=512) list {
   "Returns printable ASCII string records from bytes (str, bytes or a list of octets) with stable offsets."
   mut out = []
   if !(is_str(bytes) || is_bytes(bytes) || is_list(bytes) || is_tuple(bytes)) { return out }
   mut i = 0
   while i < bytes.len && out.len < limit {
      mut j = i
      while j < bytes.len {
         def c = _scan_byte(bytes, j)
         if c < 32 || c > 126 { break }
         j += 1
      }
      if j - i >= min_len {
         def raw = malloc(max(1, j - i) + 16)
         if raw == 0 { return out }
         def p = raw + 16
         mut k = i
         while k < j {
            store8(p, _scan_byte(bytes, k), k - i)
            k += 1
         }
         out = out.append({"offset": i, "len": j - i, "value": init_str(p, j - i)})
      }
      i = max(j + 1, i + 1)
   }
   out
}

#main {
   def found = scan("\x00hello\x00nytrix\x00", 4)
   assert(found.len == 2 && found.get(0).get("value") == "hello" && found.get(1).get("offset") == 7, "reverse string scanner")
   print("✓ core.os.dis.strings self-test passed")
}
