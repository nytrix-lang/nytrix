;; Keywords: checksum crc crc32 adler32 crc16 crc8 ogg png zlib
;; Shared checksums: reflected CRC-32 (zlib/PNG/gzip), Adler-32, and a generic
;; MSB-first CRC (8 to 32 bits) for Ogg pages, FLAC frames, and similar formats.
;; The plain functions read `bytes` or `str`; the `_raw` variants read memory at a
;; raw pointer. `count < 0` means "to the end" for bytes/str.
module core.checksum(crc32, crc32_update, crc32_raw, adler32, adler32_update, adler32_raw, crc_msb, crc_msb_update, crc_msb_raw, crc_msb_zeros, ogg_page_crc)
use core
use core.tbuf

mut _ck_table_cache = 0
mut _msb_ogg_cache = 0
mut _msb_flac16_cache = 0
mut _msb_flac8_cache = 0
mut _msb_dict_cache = 0

fn _ck_table() int {
   if _ck_table_cache != 0 { return int(_ck_table_cache) }
   def t = i64buf_new(2048)
   if t == 0 { return 0 }
   mut n = 0
   while n < 256 {
      mut c = n
      mut k = 0
      while k < 8 {
         if (c & 1) != 0 { c = (c >> 1) ^ 0xedb88320 } else { c = c >> 1 }
         k += 1
      }
      i64buf_store(t, n, c)
      n += 1
   }
   mut slice = 1
   while slice < 8 {
      mut idx = 0
      while idx < 256 {
         def prev = i64buf_load(t, (slice - 1) * 256 + idx)
         def next = (prev >> 8) ^ i64buf_load(t, prev & 255)
         i64buf_store(t, slice * 256 + idx, next)
         idx += 1
      }
      slice += 1
   }
   _ck_table_cache = t
   int(t)
}

fn _ck_count(any s, int start, int count) int {
   if count >= 0 { return count }
   def n = s.len - start
   n < 0 ? 0 : n
}

fn _crc32_run_raw_off(int crc, int p, int start, int n) int {
   if n <= 0 { return crc & 0xffffffff }
   def int t = _ck_table()
   mut int c = (crc ^ 0xffffffff) & 0xffffffff
   if t == 0 {
      mut int i = 0
      while i < n {
         c = c ^ load8(p, start + i)
         mut int k = 0
         while k < 8 {
            if (c & 1) != 0 { c = (c >> 1) ^ 0xedb88320 } else { c = c >> 1 }
            k += 1
         }
         i += 1
      }
      return (c ^ 0xffffffff) & 0xffffffff
   }
   mut int i = 0
   def int limit8 = n - 7
   while i < limit8 {
      def int pos = start + i
      def int lo = (c ^ load32(p, pos)) & 0xffffffff
      def int hi = load32(p, pos + 4) & 0xffffffff
      c = load64_i(t, (1792 + (lo & 255)) * 8) ^
      load64_i(t, (1536 + ((lo >> 8) & 255)) * 8) ^
      load64_i(t, (1280 + ((lo >> 16) & 255)) * 8) ^
      load64_i(t, (1024 + ((lo >> 24) & 255)) * 8) ^
      load64_i(t, (768 + (hi & 255)) * 8) ^
      load64_i(t, (512 + ((hi >> 8) & 255)) * 8) ^
      load64_i(t, (256 + ((hi >> 16) & 255)) * 8) ^
      load64_i(t, ((hi >> 24) & 255) * 8)
      i += 8
   }
   while i < n {
      c = load64_i(t, ((c ^ load8(p, start + i)) & 255) * 8) ^ (c >> 8)
      i += 1
   }
   (c ^ 0xffffffff) & 0xffffffff
}

fn _crc32_run_raw(int crc, int p, int n) int {
   _crc32_run_raw_off(crc, p, 0, n)
}

fn _crc32_run(int crc, any s, int start, int n) int {
   if n <= 0 { return crc & 0xffffffff }
   _crc32_run_raw_off(crc, int(ptr_add(s, 0)), start, n)
}

fn crc32_update(int crc, any s, int start=0, int count=-1) int {
   "Continues a CRC-32(IEEE 802.3, reflected) over bytes/str; start with `crc = 0`."
   _crc32_run(crc, s, start, _ck_count(s, start, count))
}

fn crc32(any s, int start=0, int count=-1) int {
   "Returns the CRC-32 of a bytes/str range; crc32(\"123456789\") is 0xcbf43926."
   _crc32_run(0, s, start, _ck_count(s, start, count))
}

fn crc32_raw(int crc, int p, int count) int {
   "Continues a CRC-32 over `count` bytes at raw address `p`; start with `crc = 0`."
   _crc32_run_raw(crc, p, count)
}

fn _adler_run_raw_off(int adler, int p, int start, int n) int {
   mut int a = adler & 0xffff
   mut int b = (adler >> 16) & 0xffff
   if n <= 0 { return (b << 16) | a }
   mut int i = 0
   while i < n {
      def int stop = i + 5552 < n ? i + 5552 : n
      def int stop8 = stop - 7
      while i < stop8 {
         def int pos = start + i
         def int w0 = load32(p, pos) & 0xffffffff
         def int w1 = load32(p, pos + 4) & 0xffffffff
         def int b0 = w0 & 255
         def int b1 = (w0 >> 8) & 255
         def int b2 = (w0 >> 16) & 255
         def int b3 = (w0 >> 24) & 255
         def int b4 = w1 & 255
         def int b5 = (w1 >> 8) & 255
         def int b6 = (w1 >> 16) & 255
         def int b7 = (w1 >> 24) & 255
         b += 8 * a + 8 * b0 + 7 * b1 + 6 * b2 + 5 * b3 + 4 * b4 + 3 * b5 + 2 * b6 + b7
         a += b0 + b1 + b2 + b3 + b4 + b5 + b6 + b7
         i += 8
      }
      while i < stop {
         a += load8(p, start + i)
         b += a
         i += 1
      }
      a = a % 65521
      b = b % 65521
   }
   (b << 16) | a
}

fn _adler_run_raw(int adler, int p, int n) int {
   _adler_run_raw_off(adler, p, 0, n)
}

fn _adler_run(int adler, any s, int start, int n) int {
   if n <= 0 { return ((adler >> 16) & 0xffff) << 16 | (adler & 0xffff) }
   _adler_run_raw_off(adler, int(ptr_add(s, 0)), start, n)
}

fn adler32_update(int adler, any s, int start=0, int count=-1) int {
   "Continues an Adler-32 over bytes/str; start with `adler = 1`."
   _adler_run(adler, s, start, _ck_count(s, start, count))
}

fn adler32(any s, int start=0, int count=-1) int {
   "Returns the Adler-32 of a bytes/str range; adler32(\"Wikipedia\") is 0x11e60398."
   _adler_run(1, s, start, _ck_count(s, start, count))
}

fn adler32_raw(int adler, int p, int count) int {
   "Continues an Adler-32 over `count` bytes at raw address `p`; start with `adler = 1`."
   _adler_run_raw(adler, p, count)
}

fn _msb_build_table(int width, int poly, bool slice4) int {
   def cmask = (1 << width) - 1
   def ctop = 1 << (width - 1)
   def shift = width - 8
   def cap = slice4 ? 1024 : 256
   def t = i64buf_new(cap)
   if t == 0 { return 0 }
   mut n = 0
   while n < 256 {
      mut acc = n << shift
      mut bit = 0
      while bit < 8 {
         acc = ((acc << 1) ^ ((acc & ctop) != 0 ? poly : 0)) & cmask
         bit += 1
      }
      i64buf_store(t, n, acc)
      n += 1
   }
   if slice4 {
      mut s = 1
      while s < 4 {
         mut idx = 0
         while idx < 256 {
            def prev = i64buf_load(t, (s - 1) * 256 + idx)
            def next = ((prev << 8) ^ i64buf_load(t, (prev >> 24) & 255)) & 0xffffffff
            i64buf_store(t, s * 256 + idx, next)
            idx += 1
         }
         s += 1
      }
   }
   int(t)
}

fn _msb_table(int width, int poly) int {
   if width == 32 && poly == 0x04c11db7 {
      if _msb_ogg_cache == 0 { _msb_ogg_cache = _msb_build_table(32, 0x04c11db7, true) }
      return int(_msb_ogg_cache)
   }
   if width == 16 && poly == 0x8005 {
      if _msb_flac16_cache == 0 { _msb_flac16_cache = _msb_build_table(16, 0x8005, false) }
      return int(_msb_flac16_cache)
   }
   if width == 8 && poly == 7 {
      if _msb_flac8_cache == 0 { _msb_flac8_cache = _msb_build_table(8, 7, false) }
      return int(_msb_flac8_cache)
   }
   if width < 8 || width > 32 { return 0 }
   if _msb_dict_cache == 0 { _msb_dict_cache = dict(16) }
   def key = (width << 40) ^ (poly & 0xffffffff)
   def hit = _msb_dict_cache.get(key)
   if hit { return int(hit) }
   def t = _msb_build_table(width, poly, width == 32)
   if t != 0 { _msb_dict_cache = _msb_dict_cache.set(key, t) }
   t
}

fn _msb_run_raw_off(int crc, int p, int start, int count, int width, int poly) int {
   def int cmask = (1 << width) - 1
   mut int acc = crc & cmask
   if count <= 0 { return acc }
   def int t = _msb_table(width, poly)
   if t == 0 {
      def int ctop = 1 << (width - 1)
      mut int idx = 0
      while idx < count {
         acc = acc ^ (load8(p, start + idx) << (width - 8))
         mut int bit = 0
         while bit < 8 {
            acc = ((acc << 1) ^ ((acc & ctop) != 0 ? poly : 0)) & cmask
            bit += 1
         }
         idx += 1
      }
      return acc
   }
   mut int idx = 0
   if width == 32 {
      def int limit4 = count - 3
      while idx < limit4 {
         def int w = load32(p, start + idx) & 0xffffffff
         def int b0 = ((acc >> 24) ^ (w & 255)) & 255
         def int b1 = ((acc >> 16) ^ ((w >> 8) & 255)) & 255
         def int b2 = ((acc >> 8) ^ ((w >> 16) & 255)) & 255
         def int b3 = (acc ^ ((w >> 24) & 255)) & 255
         acc = load64_i(t, (768 + b0) * 8) ^
         load64_i(t, (512 + b1) * 8) ^
         load64_i(t, (256 + b2) * 8) ^
         load64_i(t, b3 * 8)
         idx += 4
      }
      while idx < count {
         acc = ((acc << 8) ^ load64_i(t, (((acc >> 24) ^ load8(p, start + idx)) & 255) * 8)) & 0xffffffff
         idx += 1
      }
      return acc
   }
   if width == 8 {
      while idx < count {
         acc = load64_i(t, ((acc ^ load8(p, start + idx)) & 255) * 8)
         idx += 1
      }
      return acc
   }
   def int shift = width - 8
   while idx < count {
      acc = ((acc << 8) ^ load64_i(t, (((acc >> shift) ^ load8(p, start + idx)) & 255) * 8)) & cmask
      idx += 1
   }
   acc
}

fn _msb_run_raw(int crc, int p, int count, int width, int poly) int {
   _msb_run_raw_off(crc, p, 0, count, width, poly)
}

fn _msb_run(int crc, any s, int start, int count, int width, int poly) int {
   if count <= 0 { return crc & ((1 << width) - 1) }
   _msb_run_raw_off(crc, int(ptr_add(s, 0)), start, count, width, poly)
}

fn crc_msb_update(int crc, any s, int start, int count, int width, int poly) int {
   "Continues a non-reflected(MSB-first) CRC of `width` bits(8 to 32) over bytes/str."
   _msb_run(crc, s, start, count, width, poly)
}

fn crc_msb_raw(int crc, int p, int count, int width, int poly) int {
   "Continues an MSB-first CRC over `count` bytes at raw address `p`."
   _msb_run_raw(crc, p, count, width, poly)
}

fn crc_msb_zeros(int crc, int n, int width, int poly) int {
   "Feeds `n` zero bytes into an MSB-first CRC."
   def mask = (1 << width) - 1
   def t = _msb_table(width, poly)
   mut c = crc & mask
   if t == 0 {
      def top = 1 << (width - 1)
      mut i = 0
      while i < n * 8 {
         c = ((c << 1) ^ ((c & top) != 0 ? poly : 0)) & mask
         i += 1
      }
      return c
   }
   mut i = 0
   if width == 32 {
      def limit4 = n - 3
      while i < limit4 {
         c = load64_i(t, (768 + ((c >> 24) & 255)) * 8) ^
         load64_i(t, (512 + ((c >> 16) & 255)) * 8) ^
         load64_i(t, (256 + ((c >> 8) & 255)) * 8) ^
         load64_i(t, (c & 255) * 8)
         i += 4
      }
      while i < n {
         c = ((c << 8) ^ load64_i(t, ((c >> 24) & 255) * 8)) & 0xffffffff
         i += 1
      }
      return c
   }
   if width == 8 {
      while i < n {
         c = load64_i(t, (c & 255) * 8)
         i += 1
      }
      return c
   }
   def shift = width - 8
   while i < n {
      c = ((c << 8) ^ load64_i(t, ((c >> shift) & 255) * 8)) & mask
      i += 1
   }
   c
}

fn crc_msb(any s, int start, int count, int width, int poly, int init=0) int {
   "Returns an MSB-first CRC: Ogg is(32, 0x04c11db7), FLAC is(8, 7) and(16, 0x8005)."
   _msb_run(init, s, start, count, width, poly)
}

fn ogg_page_crc(any d, int at, int end) int {
   "Returns the CRC-32 of the Ogg page d[at:end], with its stored checksum field (bytes 22..25) read as zero."
   mut crc = crc_msb_update(0, d, at, 22, 32, 0x04c11db7)
   crc = crc_msb_zeros(crc, 4, 32, 0x04c11db7)
   crc_msb_update(crc, d, at + 26, end - at - 26, 32, 0x04c11db7)
}

fn _selftest_ref_crc32(any b, int start, int n) int {
   mut c = 0xffffffff
   mut i = 0
   while i < n {
      c = c ^ load8(b, start + i)
      mut k = 0
      while k < 8 {
         c = (c & 1) != 0 ? ((c >> 1) ^ 0xedb88320) : (c >> 1)
         k += 1
      }
      i += 1
   }
   (c ^ 0xffffffff) & 0xffffffff
}

fn _selftest_ref_msb(any b, int start, int n, int width, int poly) int {
   def mask = (1 << width) - 1
   def top = 1 << (width - 1)
   mut c = 0
   mut i = 0
   while i < n {
      c = c ^ (load8(b, start + i) << (width - 8))
      mut k = 0
      while k < 8 {
         c = ((c << 1) ^ ((c & top) != 0 ? poly : 0)) & mask
         k += 1
      }
      i += 1
   }
   c
}

fn _selftest_ref_adler(any b, int start, int n) int {
   mut a = 1
   mut bb = 0
   mut i = 0
   while i < n {
      a = (a + load8(b, start + i)) % 65521
      bb = (bb + a) % 65521
      i += 1
   }
   (bb << 16) | a
}

#main {
   assert(crc32("") == 0, "empty crc32")
   assert(crc32("123456789") == 0xcbf43926, "IEEE CRC-32 check vector")
   assert(adler32("") == 1, "empty adler32")
   assert(adler32("Wikipedia") == 0x11e60398, "Adler-32 Wikipedia vector")
   assert(crc_msb("123456789", 0, 9, 32, 0x04c11db7) == 0x89a1897f, "Ogg MSB CRC-32 vector")
   assert(crc_msb("123456789", 0, 9, 16, 0x8005) == 0xfee8, "FLAC MSB CRC-16 vector")
   assert(crc_msb("123456789", 0, 9, 8, 7) == 0xf4, "FLAC MSB CRC-8 vector")
   def buf = bytes(128)
   mut i = 0
   while i < 128 {
      store8(buf, (i * 73 + 29) & 255, i)
      i += 1
   }
   def raw_buf = malloc(128)
   assert(raw_buf, "raw scratch buffer")
   defer { free(raw_buf) }
   mut n = 0
   while n <= 67 {
      def off = n & 7
      mut ri = 0
      while ri < n { store8(raw_buf, load8(buf, off + ri), ri) ri += 1 }
      def p = int(raw_buf)
      assert(crc32(buf, off, n) == _selftest_ref_crc32(buf, off, n), "crc32 len=" + to_str(n))
      assert(crc32_raw(0, p, n) == _selftest_ref_crc32(raw_buf, 0, n), "crc32_raw len=" + to_str(n))
      assert(adler32(buf, off, n) == _selftest_ref_adler(buf, off, n), "adler32 len=" + to_str(n))
      assert(adler32_raw(1, p, n) == _selftest_ref_adler(raw_buf, 0, n), "adler32_raw len=" + to_str(n))
      assert(crc_msb(buf, off, n, 32, 0x04c11db7) == _selftest_ref_msb(buf, off, n, 32, 0x04c11db7), "ogg crc32 len=" + to_str(n))
      assert(crc_msb_raw(0, p, n, 32, 0x04c11db7) == _selftest_ref_msb(raw_buf, 0, n, 32, 0x04c11db7), "ogg raw len=" + to_str(n))
      assert(crc_msb(buf, off, n, 16, 0x8005) == _selftest_ref_msb(buf, off, n, 16, 0x8005), "flac16 len=" + to_str(n))
      assert(crc_msb(buf, off, n, 8, 7) == _selftest_ref_msb(buf, off, n, 8, 7), "flac8 len=" + to_str(n))
      assert(crc_msb(buf, off, n, 24, 0x864cfb) == _selftest_ref_msb(buf, off, n, 24, 0x864cfb), "crc24 len=" + to_str(n))
      n += 1
   }
   def half = 31
   mut cc = crc32_update(0, buf, 0, half)
   cc = crc32_update(cc, buf, half, 67 - half)
   assert(cc == crc32(buf, 0, 67), "chunked crc32_update")
   mut ca = adler32_update(1, buf, 0, half)
   ca = adler32_update(ca, buf, half, 67 - half)
   assert(ca == adler32(buf, 0, 67), "chunked adler32_update")
   def zbuf = bytes(23)
   mut k = 0
   while k < 15 { store8(zbuf, (k * 19 + 5) & 255, k) k += 1 }
   while k < 23 { store8(zbuf, 0, k) k += 1 }
   for spec in [[32, 0x04c11db7], [16, 0x8005], [8, 7], [24, 0x864cfb]] {
      def w = spec[0]
      def poly = spec[1]
      def direct = crc_msb(zbuf, 0, 23, w, poly)
      def split = crc_msb_zeros(crc_msb(zbuf, 0, 15, w, poly), 8, w, poly)
      assert(direct == split, "crc_msb_zeros width=" + to_str(w))
   }
   def big = bytes(12003)
   mut j = 0
   while j < 12003 { store8(big, (j * 41 + 3) & 255, j) j += 1 }
   assert(adler32(big) == _selftest_ref_adler(big, 0, 12003), "adler32 crosses NMAX")
   assert(crc32(big) == _selftest_ref_crc32(big, 0, 12003), "crc32 12003 bytes")
   assert(crc_msb(big, 0, 12003, 32, 0x04c11db7) == _selftest_ref_msb(big, 0, 12003, 32, 0x04c11db7), "ogg crc32 12003 bytes")
   def page = bytes(40)
   mut pi = 0
   while pi < 40 { store8(page, (pi * 7 + 11) & 255, pi) pi += 1 }
   def zeroed = bytes(40)
   pi = 0
   while pi < 40 { store8(zeroed, (pi >= 22 && pi < 26) ? 0 : load8(page, pi), pi) pi += 1 }
   assert(ogg_page_crc(page, 0, 40) == crc_msb(zeroed, 0, 40, 32, 0x04c11db7), "ogg_page_crc zeroes the checksum field")
   print("✓ core.checksum self-test passed")
}
