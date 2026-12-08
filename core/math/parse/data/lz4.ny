;; Keywords: data compression lz4 native block frame
;; Pure Ny implementation of the LZ4 block and frame formats.
;; https://github.com/lz4/lz4/blob/dev/doc/lz4_Block_format.md
;; https://github.com/lz4/lz4/blob/dev/doc/lz4_Frame_format.md
module core.math.parse.data.lz4(available, version, error, compress_bound, compress, compress_hc, decompress, frame_bound, compress_frame, decompress_frame, HC_DEFAULT, HC_MAX)
use core

def int HC_DEFAULT = 9
def int HC_MAX = 12
def int _MAX_INPUT = 0x7E000000
def int _BLOCK_SIZE = 4194304
def int _U32 = 4294967295
mut _error = ""

fn available() bool {
   "The LZ4 codec is implemented in Ny and is available on every supported platform."
   true
}

fn version() int {
   "Returns the native codec implementation version(major*10000 + minor*100 + patch)."
   10000
}

fn error() str {
   "Returns the last error message, or an empty string after success."
   _error
}

fn _fail(str msg) str {
   _error = msg
   ""
}

fn _bytes_out(ptr buf, int n) str {
   def out = init_str(buf, n)
   if !out {
      free(buf)
      return _fail("output string allocation failed")
   }
   store8(out, 0, n)
   _error = ""
   out
}

fn _le32(any s, int p) int {
   load8(s, p) | (load8(s, p + 1) << 8) | (load8(s, p + 2) << 16) | (load8(s, p + 3) << 24)
}

fn _put32(ptr out, int p, int v) int {
   store8(out, v & 255, p)
   store8(out, (v >> 8) & 255, p + 1)
   store8(out, (v >> 16) & 255, p + 2)
   store8(out, (v >> 24) & 255, p + 3)
   p + 4
}

;; 32-bit multiplication without overflowing a signed 64-bit Ny integer.
fn _mul32(int a, int b) int {
   (((a & 65535) * (b & 65535)) +
      ((((a >> 16) * (b & 65535)) + ((a & 65535) * (b >> 16))) << 16)) & _U32
}

fn _rot32(int v, int bits) int {
   ((v << bits) | (v >> (32 - bits))) & _U32
}

fn _xxround(int acc, int word) int {
   _mul32(_rot32((acc + _mul32(word, 2246822519)) & _U32, 13), 2654435761)
}

;; The frame format uses XXH32 for descriptor, block and content checksums.
;; Operates directly on Ny byte strings or raw buffers without a C hash library.
fn _xxh32(any s, int start, int count) int {
   mut i = start
   def end = start + count
   mut h = 0
   if count >= 16 {
      mut v1 = (2654435761 + 2246822519) & _U32
      mut v2 = 2246822519
      mut v3 = 0
      mut v4 = (0 - 2654435761) & _U32
      while i <= end - 16 {
         v1 = _xxround(v1, _le32(s, i))
         v2 = _xxround(v2, _le32(s, i + 4))
         v3 = _xxround(v3, _le32(s, i + 8))
         v4 = _xxround(v4, _le32(s, i + 12))
         i += 16
      }
      h = (_rot32(v1, 1) + _rot32(v2, 7) + _rot32(v3, 12) + _rot32(v4, 18)) & _U32
   } else { h = 374761393 }
   h = (h + count) & _U32
   while i <= end - 4 {
      h = _mul32(_rot32((h + _mul32(_le32(s, i), 3266489917)) & _U32, 17), 668265263)
      i += 4
   }
   while i < end {
      h = _mul32(_rot32((h + _mul32(load8(s, i), 374761393)) & _U32, 11), 2654435761)
      i += 1
   }
   h = h ^ (h >> 15)
   h = _mul32(h, 2246822519)
   h = h ^ (h >> 13)
   h = _mul32(h, 3266489917)
   (h ^ (h >> 16)) & _U32
}

fn compress_bound(int n) int {
   "Returns the largest block-compressed size for an input of `n` bytes."
   if n < 0 || n > _MAX_INPUT { return 0 }
   n + n / 255 + 16
}

fn _hash4(any s, int i) int {
   (_mul32(_le32(s, i), 2654435761) >> 16) & 65535
}

;; Encodes an arbitrary input slice as an LZ4 block. HC searches prior matches
;; through a bounded hash chain; the fast route uses a single candidate.
fn _encode_block(any s, int begin, int n, int acceleration, int level) str {
   def cap = compress_bound(n)
   if cap <= 0 { return _fail("input too large for an LZ4 block") }
   def out = malloc(cap + 1)
   def table = zalloc(65536 * 8)
   def chain = level > 0 ? zalloc(65536 * 8) : 0
   if !out || !table || (level > 0 && !chain) {
      if out { free(out) }
      if table { free(table) }
      if chain { free(chain) }
      return _fail("output alloc failed")
   }
   mut i = 0
   mut anchor = 0
   mut w = 0
   def search_end = n - 12
   def match_end = n - 5
   def step = acceleration < 1 ? 1 : acceleration
   mut max_tries = 1
   if level > 0 { max_tries = level * 8 }
   while i <= search_end {
      def at = begin + i
      def slot = _hash4(s, at) * 8
      def prev = load64(table, slot) - 1
      store64(table, i + 1, slot)
      if level > 0 { store64(chain, prev + 1, (i & 65535) * 8) }
      mut candidate = prev
      mut best_len = 3
      mut best_pos = -1
      mut tried = 0
      while candidate >= 0 && candidate < i && i - candidate <= 65535 && tried < max_tries {
         if load8(s, begin + candidate) == load8(s, at) &&
         load8(s, begin + candidate + 1) == load8(s, at + 1) &&
         load8(s, begin + candidate + 2) == load8(s, at + 2) &&
         load8(s, begin + candidate + 3) == load8(s, at + 3) {
            mut length = 4
            while i + length < match_end && load8(s, at + length) == load8(s, begin + candidate + length) {
               length += 1
            }
            if length > best_len {
               best_len = length
               best_pos = candidate
               if i + length >= match_end { break }
            }
         }
         if level == 0 { break }
         def next = load64(chain, (candidate & 65535) * 8) - 1
         if next >= candidate { break }
         candidate = next
         tried += 1
      }
      if best_pos < 0 { i += (level > 0 ? 1 : step) continue }
      def literals = i - anchor
      def match_len = best_len - 4
      store8(out, ((literals < 15 ? literals : 15) << 4) | (match_len < 15 ? match_len : 15), w)
      w += 1
      if literals >= 15 {
         mut extra = literals - 15
         while extra >= 255 { store8(out, 255, w) w += 1 extra -= 255 }
         store8(out, extra, w)
         w += 1
      }
      mut k = 0
      while k < literals {
         store8(out, load8(s, begin + anchor + k), w + k)
         k += 1
      }
      w += literals
      def offset = i - best_pos
      store8(out, offset & 255, w)
      store8(out, (offset >> 8) & 255, w + 1)
      w += 2
      if match_len >= 15 {
         mut extra = match_len - 15
         while extra >= 255 { store8(out, 255, w) w += 1 extra -= 255 }
         store8(out, extra, w)
         w += 1
      }
      def old_i = i
      i += best_len
      anchor = i
      ;; Populate intervening positions so subsequent sequences can refer to
      ;; repetitions starting inside this match.
      mut j = old_i + 1
      while j < i && j <= search_end {
         def h = _hash4(s, begin + j) * 8
         def old = load64(table, h) - 1
         store64(table, j + 1, h)
         if level > 0 { store64(chain, old + 1, (j & 65535) * 8) }
         j += 1
      }
   }
   def tail = n - anchor
   store8(out, (tail < 15 ? tail : 15) << 4, w)
   w += 1
   if tail >= 15 {
      mut extra = tail - 15
      while extra >= 255 { store8(out, 255, w) w += 1 extra -= 255 }
      store8(out, extra, w)
      w += 1
   }
   mut k = 0
   while k < tail {
      store8(out, load8(s, begin + anchor + k), w + k)
      k += 1
   }
   w += tail
   free(table)
   if chain { free(chain) }
   _bytes_out(out, w)
}

fn compress(any s, int acceleration=1) str {
   "Compresses `s` into one LZ4 block. The caller must retain the original size."
   if !is_str(s) && !is_bytes(s) { return _fail("expected byte string") }
   if s.len > _MAX_INPUT { return _fail("input too large for an LZ4 block") }
   _encode_block(s, 0, s.len, acceleration, 0)
}

fn compress_hc(any s, int level=HC_DEFAULT) str {
   "Compresses `s` with a deeper hash-chain search(level 1..12)."
   if !is_str(s) && !is_bytes(s) { return _fail("expected byte string") }
   if s.len > _MAX_INPUT { return _fail("input too large for an LZ4 block") }
   def lv = level < 1 ? HC_DEFAULT : (level > HC_MAX ? HC_MAX : level)
   def hc = _encode_block(s, 0, s.len, 1, lv)
   if error() != "" { return "" }
   def fast = _encode_block(s, 0, s.len, 1, 0)
   if error() != "" {
      free(hc)
      return ""
   }
   if hc.len <= fast.len {
      free(fast)
      return hc
   }
   free(hc)
   fast
}

;; Returns the absolute next output index, or -1 on malformed input. The history
;; start identifies the first byte allowed as a match reference; linked frames
;; can refer to bytes decoded by previous blocks, independent blocks cannot.
fn _decode_into(any s, int src_pos, int src_len, ptr out, int out_pos, int out_cap, int history_start) int {
   mut i = src_pos
   def end = src_pos + src_len
   mut w = out_pos
   while i < end {
      def token = load8(s, i)
      i += 1
      mut lit = token >> 4
      if lit == 15 {
         mut b = 255
         while b == 255 {
            if i >= end { return -1 }
            b = load8(s, i)
            i += 1
            if lit > out_cap - w - b { return -1 }
            lit += b
         }
      }
      if lit > end - i || lit > out_cap - w { return -1 }
      mut k = 0
      while k < lit {
         store8(out, load8(s, i + k), w + k)
         k += 1
      }
      i += lit
      w += lit
      if i == end { return w }
      if end - i < 2 { return -1 }
      def offset = load8(s, i) | (load8(s, i + 1) << 8)
      i += 2
      if offset == 0 || offset > w - history_start { return -1 }
      mut match_len = (token & 15) + 4
      if (token & 15) == 15 {
         mut b = 255
         while b == 255 {
            if i >= end { return -1 }
            b = load8(s, i)
            i += 1
            if match_len > out_cap - w - b { return -1 }
            match_len += b
         }
      }
      if match_len > out_cap - w { return -1 }
      mut k = 0
      while k < match_len {
         store8(out, load8(out, w - offset), w)
         w += 1
         k += 1
      }
   }
   -1
}

fn decompress(any s, int original_size) str {
   "Decompresses one LZ4 block with the exact expected uncompressed byte count."
   if !is_str(s) && !is_bytes(s) { return _fail("expected byte string") }
   if original_size < 0 { return _fail("negative original size") }
   if original_size == 9223372036854775807 { return _fail("output size overflow") }
   def out = malloc(original_size + 1)
   if !out { return _fail("output alloc failed") }
   def got = _decode_into(s, 0, s.len, out, 0, original_size, 0)
   if got != original_size {
      free(out)
      return _fail("malformed LZ4 block or wrong original size")
   }
   _bytes_out(out, got)
}

fn frame_bound(int n) int {
   "Returns the largest frame size this encoder can produce for `n` input bytes."
   if n < 0 { return 0 }
   def blocks = n / _BLOCK_SIZE + (n % _BLOCK_SIZE != 0 ? 1 : 0)
   if n > 9223372036854775807 - 11 - blocks * 4 { return 0 }
   n + 11 + blocks * 4
}

fn compress_frame(any s) str {
   "Compresses `s` into an interoperable, independent-block LZ4 frame."
   if !is_str(s) && !is_bytes(s) { return _fail("expected byte string") }
   def n = s.len
   def cap = frame_bound(n)
   if cap <= 0 { return _fail("frame size overflow") }
   def out = malloc(cap + 1)
   if !out { return _fail("output alloc failed") }
   mut w = _put32(out, 0, 0x184D2204)
   store8(out, 0x60, w)
   store8(out, 0x70, w + 1)
   store8(out, (_xxh32(out, w, 2) >> 8) & 255, w + 2)
   w += 3
   mut p = 0
   while p < n {
      def length = (n - p < _BLOCK_SIZE) ? n - p : _BLOCK_SIZE
      def packed = _encode_block(s, p, length, 1, 0)
      if error() != "" { free(out) return "" }
      if packed.len >= length {
         w = _put32(out, w, length | 0x80000000)
         mut k = 0
         while k < length {
            store8(out, load8(s, p + k), w + k)
            k += 1
         }
         w += length
      } else {
         w = _put32(out, w, packed.len)
         mut k = 0
         while k < packed.len {
            store8(out, load8(packed, k), w + k)
            k += 1
         }
         w += packed.len
      }
      free(packed)
      p += length
   }
   w = _put32(out, w, 0)
   _bytes_out(out, w)
}

fn _next_frame_capacity(int cap, int required, int max_out) int {
   if required > max_out { return -1 }
   mut next = cap
   if next < 4096 { next = 4096 }
   if next > max_out { next = max_out }
   while next < required {
      if next > max_out / 2 { next = max_out break }
      next *= 2
   }
   next
}

fn decompress_frame(any s, int max_out=268435456) str {
   "Decodes complete LZ4 frames, with header/block/content checksums and a hard output limit."
   if !is_str(s) && !is_bytes(s) { return _fail("expected byte string") }
   if max_out < 0 { return _fail("negative max_out") }
   if max_out == 9223372036854775807 { return _fail("output size overflow") }
   mut out = malloc(1)
   if !out { return _fail("output alloc failed") }
   mut cap = 0
   mut used = 0
   mut p = 0
   mut frames = 0
   def n = s.len
   mut failure = ""
   while p < n {
      if n - p < 4 { failure = "truncated LZ4 frame magic" break }
      def magic = _le32(s, p)
      p += 4
      if (magic & 0xFFFFFFF0) == 0x184D2A50 {
         if n - p < 4 { failure = "truncated skippable LZ4 frame" break }
         def skip = _le32(s, p)
         p += 4
         if skip > n - p { failure = "truncated skippable LZ4 frame" break }
         p += skip
         continue
      }
      if magic != 0x184D2204 { failure = "invalid LZ4 frame magic" break }
      frames += 1
      if n - p < 3 { failure = "truncated LZ4 frame header" break }
      def descriptor_start = p
      def flg = load8(s, p)
      def bd = load8(s, p + 1)
      p += 2
      if (flg & 0xC0) != 0x40 || (flg & 0x02) != 0 || (bd & 0x8F) != 0 {
         failure = "invalid LZ4 frame descriptor"
         break
      }
      def block_code = (bd >> 4) & 7
      if block_code < 4 || block_code > 7 { failure = "invalid LZ4 block size" break }
      mut block_limit = 65536
      if block_code == 5 { block_limit = 262144 }
      elif block_code == 6 { block_limit = 1048576 }
      elif block_code == 7 { block_limit = _BLOCK_SIZE }
      mut expected_size = -1
      if (flg & 0x08) != 0 {
         if n - p < 8 { failure = "truncated LZ4 content size" break }
         def lo = _le32(s, p)
         def hi = _le32(s, p + 4)
         if hi > 2147483647 { failure = "LZ4 content size too large" break }
         expected_size = lo | (hi << 32)
         p += 8
         if expected_size > max_out - used { failure = "frame output exceeds max_out" break }
      }
      if (flg & 1) != 0 {
         if n - p < 4 { failure = "truncated LZ4 dictionary ID" break }
         failure = "LZ4 external dictionaries are unsupported"
         break
      }
      if p >= n { failure = "truncated LZ4 header checksum" break }
      def header_check = (_xxh32(s, descriptor_start, p - descriptor_start) >> 8) & 255
      if load8(s, p) != header_check { failure = "invalid LZ4 header checksum" break }
      p += 1
      def frame_start = used
      mut done = false
      while !done {
         if n - p < 4 { failure = "truncated LZ4 block header" break }
         def block_header = _le32(s, p)
         p += 4
         if block_header == 0 { done = true break }
         def uncompressed = (block_header & 0x80000000) != 0
         def block_len = block_header & 0x7FFFFFFF
         if block_len == 0 || block_len > block_limit || block_len > n - p {
            failure = "invalid or truncated LZ4 block"
            break
         }
         def payload = p
         p += block_len
         if (flg & 0x10) != 0 {
            if n - p < 4 { failure = "truncated LZ4 block checksum" break }
            if _xxh32(s, payload, block_len) != _le32(s, p) {
               failure = "invalid LZ4 block checksum"
               break
            }
            p += 4
         }
         if uncompressed {
            if block_len > max_out - used { failure = "frame output exceeds max_out" break }
            if used + block_len > cap {
               def next_cap = _next_frame_capacity(cap, used + block_len, max_out)
               def grown = realloc(out, next_cap + 1)
               if !grown { failure = "output alloc failed" break }
               out = grown
               cap = next_cap
            }
            mut k = 0
            while k < block_len {
               store8(out, load8(s, payload + k), used + k)
               k += 1
            }
            used += block_len
         } else {
            def room = max_out - used < block_limit ? max_out - used : block_limit
            if used + room > cap {
               def next_cap = _next_frame_capacity(cap, used + room, max_out)
               def grown = realloc(out, next_cap + 1)
               if !grown { failure = "output alloc failed" break }
               out = grown
               cap = next_cap
            }
            def history_start = (flg & 0x20) != 0 ? used : frame_start
            def decoded = _decode_into(s, payload, block_len, out, used, used + room, history_start)
            if decoded < 0 {
               failure = "malformed LZ4 block or frame output exceeds max_out"
               break
            }
            used = decoded
         }
      }
      if failure != "" { break }
      if expected_size >= 0 && used - frame_start != expected_size {
         failure = "incorrect LZ4 content size"
         break
      }
      if (flg & 0x04) != 0 {
         if n - p < 4 { failure = "truncated LZ4 content checksum" break }
         if _xxh32(out, frame_start, used - frame_start) != _le32(s, p) {
            failure = "invalid LZ4 content checksum"
            break
         }
         p += 4
      }
   }
   if frames == 0 && failure == "" { failure = "missing LZ4 frame" }
   if failure != "" {
      free(out)
      return _fail(failure)
   }
   _bytes_out(out, used)
}

fn _selftest_lz4_bytes(str hex) str {
   def decoded = hex.unhex
   def buf = malloc(decoded.len + 1)
   mut i = 0
   while i < decoded.len {
      store8(buf, int(decoded[i]), i)
      i += 1
   }
   store8(buf, 0, decoded.len)
   init_str(buf, decoded.len)
}

#main {
   assert(available(), "native LZ4 is available")
   mut text = ""
   mut i = 0
   while i < 400 {
      text = text + "nytrix lz4 round trip " + to_str(i % 17) + " "
      i += 1
   }
   def packed = compress(text)
   assert(packed.len > 0 && packed.len < text.len, "block compresses repetitive text")
   assert_eq(decompress(packed, text.len), text, "block round trip")
   def hc = compress_hc(text, HC_MAX)
   assert(hc.len > 0 && hc.len <= packed.len, "HC is at least as small as fast")
   assert_eq(decompress(hc, text.len), text, "HC round trip")
   assert_eq(decompress(packed, text.len - 1), "", "wrong size is rejected")
   assert(error() != "", "wrong size sets an error")
   def frame = compress_frame(text)
   assert(frame.len > 4 && load8(frame, 0) == 0x04 && load8(frame, 1) == 0x22, "frame magic")
   assert_eq(decompress_frame(frame), text, "frame round trip")
   assert_eq(decompress_frame("not a frame"), "", "garbage frame is rejected")
   assert_eq(decompress(compress(""), 0), "", "empty block round trip")
   assert_eq(error(), "", "empty block succeeds")
   for sample in ["", "a", "abc", "abcabcabcabcabc", "012345678901234567890123456789", _selftest_lz4_bytes("00010203ff00ff808100")] {
      for speed in [0, 1, 4, 17] {
         def encoded = compress(sample, speed)
         assert(encoded.len > 0 && encoded.len <= compress_bound(sample.len), "fast block bound")
         assert_eq(decompress(encoded, sample.len), sample, "fast block input variety")
      }
      for depth in [1, HC_DEFAULT, HC_MAX] {
         def encoded = compress_hc(sample, depth)
         assert(encoded.len > 0 && encoded.len <= compress_bound(sample.len), "HC block bound")
         assert_eq(decompress(encoded, sample.len), sample, "HC block input variety")
      }
      assert_eq(decompress_frame(compress_frame(sample), sample.len), sample, "frame input variety")
   }
   assert_eq(decompress(_selftest_lz4_bytes("00"), 0), "", "canonical empty block")
   assert_eq(error(), "", "canonical empty block succeeds")
   assert_eq(decompress(_selftest_lz4_bytes("5068656c6c6f"), 5), "hello", "literal block")
   assert_eq(decompress(_selftest_lz4_bytes("1f410100015068656c6c6f"), 26), "AAAAAAAAAAAAAAAAAAAAAhello", "overlapping extended match")
   assert_eq(decompress(_selftest_lz4_bytes("f0006162636465666768696a6b6c6d6e6f"), 15), "abcdefghijklmno", "extended literal length")
   assert_eq(decompress(_selftest_lz4_bytes("104100005068656c6c6f"), 10), "", "zero offset rejected")
   assert(error() != "", "zero offset error")
   assert_eq(decompress(_selftest_lz4_bytes("104102005068656c6c6f"), 10), "", "offset before output rejected")
   assert(error() != "", "invalid offset error")
   assert_eq(decompress(_selftest_lz4_bytes("f0ff"), 16), "", "truncated literal length rejected")
   assert(error() != "", "truncated literal length error")
   assert_eq(decompress(_selftest_lz4_bytes("1f410100"), 26), "", "truncated match length rejected")
   assert(error() != "", "truncated match length error")
   def raw_frame = _selftest_lz4_bytes("04224d186040820500008068656c6c6f00000000")
   assert_eq(decompress_frame(raw_frame), "hello", "uncompressed frame block")
   assert_eq(decompress_frame(raw_frame, 5), "hello", "exact output limit")
   assert_eq(decompress_frame(raw_frame, 4), "", "frame output limit")
   assert(error() != "", "frame output limit error")
   def checked_frame = _selftest_lz4_bytes("04224d187c400500000000000000030500008068656c6c6ff97700fb00000000f97700fb")
   assert_eq(decompress_frame(checked_frame), "hello", "frame with content size and both checksums")
   assert_eq(decompress_frame(_selftest_lz4_bytes("04224d1860408300000000")), "", "bad header checksum")
   assert(error() != "", "header checksum error")
   assert_eq(decompress_frame(_selftest_lz4_bytes("04224d186040820000008000000000")), "", "zero-length nonterminal block rejected")
   assert(error() != "", "zero-length block error")
   assert_eq(decompress_frame(_selftest_lz4_bytes("04224d186040820500008068656c6c6f")), "", "missing frame end mark")
   assert(error() != "", "truncated frame error")
   assert_eq(decompress_frame(_selftest_lz4_bytes("04224d187c400500000000000000030500008068656c6c6ff87700fb00000000f97700fb")), "", "bad block checksum")
   assert(error() != "", "block checksum error")
   assert_eq(decompress_frame(_selftest_lz4_bytes("04224d187c400500000000000000030500008068656c6c6ff97700fb00000000f87700fb")), "", "bad content checksum")
   assert(error() != "", "content checksum error")
   assert_eq(decompress_frame(compress_frame(""), 0), "", "empty frame with zero limit")
   assert_eq(error(), "", "empty frame succeeds")
   def linked_frame = _selftest_lz4_bytes("04224d184040c0080000806162636465666768090000000408005068656c6c6f00000000")
   assert_eq(decompress_frame(linked_frame, 21), "abcdefghabcdefghhello", "linked block history")
   def independent_frame = _selftest_lz4_bytes("04224d18604082080000806162636465666768090000000408005068656c6c6f00000000")
   assert_eq(decompress_frame(independent_frame), "", "independent blocks cannot use history")
   assert(error() != "", "independent history error")
   def frame_stream = _selftest_lz4_bytes("502a4d180300000061626304224d186040820500008068656c6c6f000000005f2a4d180000000004224d187c400500000000000000030500008068656c6c6ff97700fb00000000f97700fb502a4d180100000000")
   assert_eq(decompress_frame(frame_stream, 10), "hellohello", "concatenated and skippable frames")
   assert_eq(decompress_frame(frame_stream, 9), "", "limit applies across frames")
   assert(error() != "", "concatenated output limit error")
   assert_eq(decompress_frame(_selftest_lz4_bytes("502a4d1804000000616263")), "", "truncated skippable payload")
   assert(error() != "", "skippable payload error")
   assert(compress_bound(text.len) >= packed.len && compress_bound(text.len) >= hc.len, "block output bound")
   assert(frame_bound(text.len) >= frame.len && frame_bound(0) >= compress_frame("").len, "frame output bound")
   assert_eq(compress_bound(-1), 0, "negative block bound")
   assert_eq(compress_bound(0x7e000001), 0, "oversized block bound")
   assert_eq(frame_bound(-1), 0, "negative frame bound")
   assert_eq(decompress(packed, -1), "", "negative original size")
   assert(error() != "", "negative original size error")
   assert_eq(decompress_frame(raw_frame, -1), "", "negative frame output limit")
   assert(error() != "", "negative frame output limit error")
   assert_eq(compress(123), "", "reject non-byte compression input")
   assert(error() != "", "non-byte compression error")
   assert_eq(compress_hc([]), "", "reject non-byte HC input")
   assert_eq(decompress([], 0), "", "reject non-byte block input")
   assert_eq(compress_frame(nil), "", "reject non-byte frame input")
   assert_eq(decompress_frame([]), "", "reject non-byte framed input")
   assert(error() != "", "non-byte frame error")
   assert_eq(decompress_frame(raw_frame), "hello", "success after failure")
   assert_eq(error(), "", "success clears last error")
   print("✓ core.math.parse.data.lz4 self-test passed")
}
