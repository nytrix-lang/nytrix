;; Keywords: data serialization zlib deflate compression parse
;; Native RFC 1950 zlib and RFC 1951 DEFLATE codec for Nytrix
;; References:
;; - core.math.parse.data
;; - core.math.parse
module core.math.parse.data.zlib(decompress_zlib, decompress_deflate, compress_zlib, error, last_out_len, decompress_zlib_limit, decompress_zlib_exact, decompress_zlib_exact_silent)
use core
use core.checksum as csum
use core.math.parse.data.huffman as huffman
use core.math.bin (bit_reverse)

mut _error = ""
mut _last_out_len = 0

fn error() str {
   "Returns the last codec error, or an empty string after success."
   _error
}

fn last_out_len() int {
   "Returns the number of bytes produced by the most recent successful operation."
   _last_out_len
}

fn _set_error(str msg) str {
   _error = msg
   _last_out_len = 0
   ""
}

fn _err_result(str msg, bool silent=false) str {
   silent ? "" : _set_error(msg)
}

fn _result(ptr p, int n, bool silent=false) str {
   def out = init_str(p, n)
   if !out {
      free(p)
      return _err_result("output string initialization failed", silent)
   }
   store8(out, 0, n)
   if !silent {
      _error = ""
      _last_out_len = n
   }
   out
}

;; Reader state is two raw integers: next bit and exclusive input bit limit.
fn _peek(any s, ptr r, int n) int {
   def p = load64_h(r, 0)
   def end = load64_h(r, 8)
   def off = p >> 3
   mut v = 0
   if p < end {
      v = load8(s, off)
      if (off + 1) * 8 < end { v = v | (load8(s, off + 1) << 8) }
      if (off + 2) * 8 < end { v = v | (load8(s, off + 2) << 16) }
   }
   (v >> (p & 7)) & ((1 << n) - 1)
}

fn _bits(any s, ptr r, int n) int {
   def p = load64_h(r, 0)
   if p + n > load64_h(r, 8) { return -1 }
   def v = _peek(s, r, n)
   store64_h(r, p + n, 0)
   v
}

;; Canonical codes, reversed for DEFLATE's LSB-first byte packing.
;; Tables contain (symbol << 4) | length, with zero denoting an invalid code.
fn _tree(ptr lens, int n, ptr table, int width, bool allow_single) bool {
   def t = huffman.canonical(lens, n, 15, false, allow_single, true)
   if !t { return false }
   ;; DEFLATE's lone distance code must be one bit long.
   if int(t[5]) >= 0 && int(t[6]) != 1 { return false }
   huffman.build_fast_lsb(t, table, width)
}

fn _symbol(any s, ptr r, ptr table, int width) int {
   def entry = load16(table, _peek(s, r, width) * 2)
   def n = entry & 15
   if n == 0 { return -1 }
   def p = load64_h(r, 0)
   if p + n > load64_h(r, 8) { return -1 }
   store64_h(r, p + n, 0)
   entry >> 4
}

fn _fixed_lengths(ptr lens) any {
   mut i = 0
   while i < 288 {
      mut n = 8
      if i >= 144 && i < 256 { n = 9 }
      elif i >= 256 && i < 280 { n = 7 }
      store8(lens, n, i)
      i += 1
   }
   while i < 320 {
      store8(lens, 5, i)
      i += 1
   }
}

fn _tree_width(ptr lens, int n) int {
   mut width = 1
   mut i = 0
   while i < n {
      def k = load8(lens, i)
      if k > width { width = k }
      i += 1
   }
   width
}

fn _dynamic(any s, ptr r, ptr lens, ptr lit, ptr dist, ptr clen) int {
   def a = _bits(s, r, 5)
   def b = _bits(s, r, 5)
   def c = _bits(s, r, 4)
   if a < 0 || a > 29 || b < 0 || c < 0 { return -1 }
   def nl, nd, nc = a + 257, b + 1, c + 4
   def order = [16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15]
   memset(lens, 0, 320)
   mut i = 0
   while i < nc {
      def v = _bits(s, r, 3)
      if v < 0 { return -1 }
      store8(lens, v, int(order.get(i)))
      i += 1
   }
   def cw = _tree_width(lens, 19)
   if !_tree(lens, 19, clen, cw, false) { return -1 }
   i = 0
   while i < nl + nd {
      def v = _symbol(s, r, clen, cw)
      if v < 0 { return -1 }
      if v < 16 {
         store8(lens, v, i)
         i += 1
      } else {
         mut count, value = 0, 0
         if v == 16 {
            if i == 0 { return -1 }
            def x = _bits(s, r, 2)
            if x < 0 { return -1 }
            count = x + 3
            value = load8(lens, i - 1)
         } elif v == 17 {
            def x = _bits(s, r, 3)
            if x < 0 { return -1 }
            count = x + 3
         } else {
            def x = _bits(s, r, 7)
            if x < 0 { return -1 }
            count = x + 11
         }
         if i + count > nl + nd { return -1 }
         while count > 0 {
            store8(lens, value, i)
            i += 1
            count -= 1
         }
      }
   }
   if load8(lens, 256) == 0 { return -1 }
   def lw = _tree_width(lens, nl)
   if !_tree(lens, nl, lit, lw, true) { return -1 }
   def dist_lens = ptr_add(lens, nl)
   def dw = _tree_width(dist_lens, nd)
   if !_tree(dist_lens, nd, dist, dw, true) { return -1 }
   lw | (dw << 4)
}

fn _length_extra(int i) int {
   if i < 8 || i == 28 { return 0 }
   (i - 4) / 4
}

fn _length_base(int i) int {
   if i < 8 { return i + 3 }
   if i == 28 { return 258 }
   def e = _length_extra(i)
   (((i & 3) + 4) << e) + 3
}

fn _distance_extra(int i) int {
   if i < 4 { return 0 }
   (i / 2) - 1
}

fn _distance_base(int i) int {
   if i < 4 { return i + 1 }
   (((i & 1) + 2) << _distance_extra(i)) + 1
}

;; The output buffer lives in `ob` = [ptr, capacity, grow]. A growable buffer
;; doubles in place and keeps the bytes already produced, so an unbounded
;; inflate is linear in its output; a bounded one reports -2 instead.
fn _out_grow(ptr ob, int need) bool {
   if load64(ob, 16) == 0 { return false }
   mut int cap = load64(ob, 8)
   while cap < need {
      if cap > (9223372036854775807 - 32) / 2 { return false }
      cap *= 2
   }
   def next = realloc(load64(ob, 0), cap + 32)
   if !next { return false }
   store64(ob, next, 0)
   store64(ob, cap, 8)
   true
}

;; LZ77 match: one memcpy when source and destination do not overlap,
;; otherwise doubling copies from the match start. Every chunk but the last
;; is a multiple of `back`, so the copied text stays periodic.
fn _match_copy(ptr out, int pos, int back, int count) {
   def src = ptr_add(out, pos - back)
   if back >= count {
      memcpy(ptr_add(out, pos), src, count)
      return
   }
   mut done = 0
   while done < count {
      mut n = back + done
      if n > count - done { n = count - done }
      memcpy(ptr_add(out, pos + done), src, n)
      done += n
   }
}

;; Return output length, -1 malformed stream, or -2 insufficient output space.
fn _inflate_blocks(any s, ptr r, ptr ob, int window, ptr lens, ptr lit, ptr dist, ptr clen) int {
   mut ptr out = load64(ob, 0)
   mut int cap = load64(ob, 8)
   mut pos = 0
   mut final = 0
   while final == 0 {
      final = _bits(s, r, 1)
      def typ = _bits(s, r, 2)
      if final < 0 || typ < 0 || typ == 3 { return -1 }
      if typ == 0 {
         store64_h(r, ((load64_h(r, 0) + 7) / 8) * 8, 0)
         def n = _bits(s, r, 16)
         def inv = _bits(s, r, 16)
         if n < 0 || inv < 0 || (n ^ inv) != 65535 { return -1 }
         def p = load64_h(r, 0)
         if p + n * 8 > load64_h(r, 8) { return -1 }
         if n > cap - pos {
            if !_out_grow(ob, pos + n) { return -2 }
            out = load64(ob, 0)
            cap = load64(ob, 8)
         }
         if n > 0 { memcpy(ptr_add(out, pos), ptr_add(s, p / 8), n) }
         pos += n
         store64_h(r, p + n * 8, 0)
      } else {
         mut lit_width, dist_width = 15, 15
         if typ == 1 {
            lit_width = 9
            dist_width = 5
            _fixed_lengths(lens)
            if !_tree(lens, 288, lit, lit_width, false) || !_tree(ptr_add(lens, 288), 32, dist, dist_width, false) { return -1 }
         } else {
            def widths = _dynamic(s, r, lens, lit, dist, clen)
            if widths < 0 { return -1 }
            lit_width = widths & 15
            dist_width = widths >> 4
         }
         mut done = false
         while !done {
            def sym = _symbol(s, r, lit, lit_width)
            if sym < 0 || sym > 285 { return -1 }
            if sym < 256 {
               if pos >= cap {
                  if !_out_grow(ob, pos + 1) { return -2 }
                  out = load64(ob, 0)
                  cap = load64(ob, 8)
               }
               store8(out, sym, pos)
               pos += 1
            } elif sym == 256 {
               done = true
            } else {
               def li = sym - 257
               def le = _bits(s, r, _length_extra(li))
               if le < 0 { return -1 }
               def count = _length_base(li) + le
               def ds = _symbol(s, r, dist, dist_width)
               if ds < 0 || ds > 29 { return -1 }
               def de = _bits(s, r, _distance_extra(ds))
               if de < 0 { return -1 }
               def back = _distance_base(ds) + de
               if back > pos || back > window { return -1 }
               if count > cap - pos {
                  if !_out_grow(ob, pos + count) { return -2 }
                  out = load64(ob, 0)
                  cap = load64(ob, 8)
               }
               _match_copy(out, pos, back, count)
               pos += count
            }
         }
      }
   }
   pos
}

;; Inflates into the buffer described by `ob` (see _out_grow); the buffer may
;; be replaced when it grows.
fn _inflate_raw(any s, ptr ob) int {
   "Inflate a bare deflate stream (gzip/zip members): no header, no checksum."
   def n = s.len
   if n < 2 { return -1 }
   def r = zalloc(16)
   def lens = zalloc(320)
   def lit = malloc(65536)
   def dist = malloc(65536)
   def clen = malloc(256)
   if !r || !lens || !lit || !dist || !clen {
      if r { free(r) }
      if lens { free(lens) }
      if lit { free(lit) }
      if dist { free(dist) }
      if clen { free(clen) }
      return -3
   }
   store64_h(r, 0, 0)
   store64_h(r, n * 8, 8)
   def size = _inflate_blocks(s, r, ob, 32768, lens, lit, dist, clen)
   free(r, lens, lit, dist, clen)
   size
}

fn decompress_deflate(any s, int out_cap=0) str {
   "Inflates a bare deflate stream (as found in gzip and zip)."
   mut cap = out_cap > 0 ? out_cap : s.len * 8
   if cap < 4096 { cap = 4096 }
   def ob = zalloc(24)
   if !ob { return "" }
   def raw0 = malloc(cap + 32)
   if !raw0 { free(ob) return "" }
   store64(ob, raw0, 0)
   store64(ob, cap, 8)
   store64(ob, out_cap > 0 ? 0 : 1, 16)
   def size = _inflate_raw(s, ob)
   def ptr raw = load64(ob, 0)
   free(ob)
   if size < 0 { free(raw) return "" }
   _result(raw, size, true)
}

fn _inflate(any s, ptr ob, bool exact=false) int {
   def n = s.len
   if n < 6 { return -1 }
   def cmf, flg = load8(s, 0), load8(s, 1)
   if (cmf & 15) != 8 || (cmf >> 4) > 7 || ((cmf << 8) | flg) % 31 != 0 || (flg & 32) != 0 { return -1 }
   def r = zalloc(16)
   def lens = zalloc(320)
   def lit = malloc(65536)
   def dist = malloc(65536)
   def clen = malloc(256)
   if !r || !lens || !lit || !dist || !clen {
      if r { free(r) }
      if lens { free(lens) }
      if lit { free(lit) }
      if dist { free(dist) }
      if clen { free(clen) }
      return -3
   }
   store64_h(r, 16, 0)
   store64_h(r, (n - 4) * 8, 8)
   mut size = _inflate_blocks(s, r, ob, 1 << ((cmf >> 4) + 8), lens, lit, dist, clen)
   if size >= 0 {
      def p = (load64_h(r, 0) + 7) / 8
      if p + 4 > n || (exact && p + 4 != n) { size = -1 }
      else {
         def checksum = (load8(s, p) << 24) | (load8(s, p + 1) << 16) | (load8(s, p + 2) << 8) | load8(s, p + 3)
         def int outp = load64(ob, 0)
         if csum.adler32_raw(1, outp, size) != checksum { size = -1 }
      }
   }
   free(r, lens, lit, dist, clen)
   size
}

fn _decompress(any s, int cap, bool grow, bool exact=false, bool silent=false) str {
   def ob = zalloc(24)
   if !ob { return _err_result("output alloc failed", silent) }
   def raw0 = malloc(cap + 32)
   if !raw0 {
      free(ob)
      return _err_result("output alloc failed", silent)
   }
   store64(ob, raw0, 0)
   store64(ob, cap, 8)
   store64(ob, grow ? 1 : 0, 16)
   def size = _inflate(s, ob, exact)
   def ptr raw = load64(ob, 0)
   free(ob)
   if size < 0 {
      free(raw)
      if size == -2 { return _err_result(grow ? "output allocation failed" : "output buffer too small", silent) }
      if size == -3 { return _err_result("inflate allocation failed", silent) }
      return _err_result("invalid zlib stream", silent)
   }
   _result(raw, size, silent)
}

fn decompress_zlib_limit(any s, int out_cap) str {
   "Inflates a zlib stream into a bounded output buffer."
   if out_cap < 256 { out_cap = 256 }
   if out_cap > 9223372036854775807 - 32 { return _set_error("output size overflow") }
   _decompress(s, out_cap, false)
}

fn decompress_zlib_exact(any s, int out_cap) str {
   "Inflates one zlib stream into a bounded buffer and rejects trailing input bytes."
   if out_cap < 256 { out_cap = 256 }
   if out_cap > 9223372036854775807 - 32 { return _set_error("output size overflow") }
   _decompress(s, out_cap, false, true, false)
}

fn decompress_zlib_exact_silent(any s, int out_cap) str {
   "Inflates one bounded zlib stream without touching shared error/size globals; safe for parallel PNG decode."
   if out_cap < 256 { out_cap = 256 }
   if out_cap > 9223372036854775807 - 32 { return "" }
   _decompress(s, out_cap, false, true, true)
}

fn decompress_zlib(any s, int out_cap=0) str {
   "Inflates zlib data. With no explicit capacity, retries with a larger buffer."
   if out_cap > 0 { return decompress_zlib_limit(s, out_cap) }
   if s.len > (9223372036854775807 - 32) / 4 { return _set_error("input size overflow") }
   mut cap = s.len * 4
   if cap < 4096 { cap = 4096 }
   _decompress(s, cap, true)
}

;; Bit writer: output is zero-initialized, position is returned to the caller.
fn _write_bits(ptr out, int p, int v, int n) int {
   while n > 0 {
      def off = p >> 3
      def shift = p & 7
      def space = 8 - shift
      def count = n < space ? n : space
      def bits = (v & ((1 << count) - 1)) << shift
      store8(out, load8(out, off) | bits, off)
      p += count
      v = v >> count
      n -= count
   }
   p
}

fn _write_fixed(ptr out, int p, int sym) int {
   if sym < 144 { return _write_bits(out, p, bit_reverse(sym + 48, 8), 8) }
   if sym < 256 { return _write_bits(out, p, bit_reverse(sym - 144 + 400, 9), 9) }
   if sym < 280 { return _write_bits(out, p, bit_reverse(sym - 256, 7), 7) }
   _write_bits(out, p, bit_reverse(sym - 280 + 192, 8), 8)
}

fn _write_match(ptr out, int p, int count, int back) int {
   mut li = 0
   while li < 28 && _length_base(li + 1) <= count { li += 1 }
   mut di = 0
   while di < 29 && _distance_base(di + 1) <= back { di += 1 }
   p = _write_fixed(out, p, li + 257)
   p = _write_bits(out, p, count - _length_base(li), _length_extra(li))
   p = _write_bits(out, p, bit_reverse(di, 5), 5)
   _write_bits(out, p, back - _distance_base(di), _distance_extra(di))
}

fn _hash3(any s, int i) int {
   ((load8(s, i) * 251 + load8(s, i + 1)) * 251 + load8(s, i + 2)) & 65535
}

fn _finish_stream(ptr out, int p, any s, int n) str {
   def v = csum.adler32(s, 0, n)
   store8(out, (v >> 24) & 255, p)
   store8(out, (v >> 16) & 255, p + 1)
   store8(out, (v >> 8) & 255, p + 2)
   store8(out, v & 255, p + 3)
   _result(out, p + 4)
}

fn _stored(any s, int n) str {
   def cap = n + ((n / 65535) + 1) * 5 + 6
   def out = malloc(cap + 32)
   if !out { return _set_error("output alloc failed") }
   store8(out, 120, 0)
   store8(out, 1, 1)
   mut i, p = 0, 2
   mut final = false
   while !final {
      mut count = n - i
      if count > 65535 { count = 65535 }
      final = i + count == n
      store8(out, final ? 1 : 0, p)
      store8(out, count & 255, p + 1)
      store8(out, count >> 8, p + 2)
      store8(out, (count ^ 65535) & 255, p + 3)
      store8(out, (count ^ 65535) >> 8, p + 4)
      p += 5
      mut j = 0
      while j < count {
         store8(out, load8(s, i + j), p + j)
         j += 1
      }
      p += count
      i += count
   }
   _finish_stream(out, p, s, n)
}

fn compress_zlib(any s, int level=6) str {
   "Compresses with native DEFLATE fixed Huffman LZ77; level zero uses stored blocks."
   def n = s.len
   if n < 0 || n > 2147483647 { return _set_error("input too large") }
   if level == 0 { return _stored(s, n) }
   def cap = n + n / 8 + 16
   def out = malloc(cap + 32)
   def table = zalloc(65536 * 4)
   if !out || !table {
      if out { free(out) }
      if table { free(table) }
      return _set_error("output alloc failed")
   }
   memset(out, 0, cap + 32)
   store8(out, 120, 0)
   store8(out, 156, 1)
   mut p = _write_bits(out, 16, 3, 3)
   mut i = 0
   while i < n {
      mut count, back = 0, 0
      if i + 2 < n {
         def h = _hash3(s, i)
         def prev = load32(table, h * 4) - 1
         store32(table, i + 1, h * 4)
         if prev >= 0 && i - prev <= 32768 {
            mut max_count = n - i
            if max_count > 258 { max_count = 258 }
            while count < max_count && load8(s, prev + count) == load8(s, i + count) { count += 1 }
            back = i - prev
         }
      }
      if count >= 4 {
         p = _write_match(out, p, count, back)
         mut j = 1
         while j < count && i + j + 2 < n {
            store32(table, i + j + 1, _hash3(s, i + j) * 4)
            j += 1
         }
         i += count
      } else {
         p = _write_fixed(out, p, load8(s, i))
         i += 1
      }
   }
   p = _write_fixed(out, p, 256)
   free(table)
   def end = (p + 7) / 8
   if end + 4 > n + ((n / 65535) + 1) * 5 + 6 {
      free(out)
      return _stored(s, n)
   }
   _finish_stream(out, end, s, n)
}

#main {
   def plain = "nytrix compression smoke abcabcabc"
   def packed = compress_zlib(plain)
   assert(packed.len > 0, "zlib compressed output")
   assert_eq(decompress_zlib(packed, 4096), plain, "zlib round trip")
   assert(error() == "", "zlib no error after round trip")
   print("✓ core.math.parse.data.zlib self-test passed")
}
