;; Keywords: image jpeg jpg parse
;; JPEG Image Loader and Encoder for Nytrix
;; Reference:
;; - https://jpeg.org/jpeg/index.html
;; - https://en.wikipedia.org/wiki/JPEG
;; - https://www.w3.org/Graphics/JPEG/itu-t81.pdf
;; - https://www.youtube.com/playlist?list=PLzH6n4zXuckoAod3z31QEST1ZaizBuNHh
;; References:
;; - core.math.parse.img
;; - core.math.parse
module core.math.parse.img.jpeg(encode, decode)
use core
use core.tbuf
use core.dict
use core.math
use core.math.bin as pbin
use core.math.parse.data.huffman as huffman
use core.str as str

def _QY = [16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62, 18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99]
def _QC = [17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99]
def _DCL = [0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]
def _DCC = [0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0]
def _VDC = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
def _ACL = [0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 125]
def _VAL = [1, 2, 3, 0, 4, 17, 5, 18, 33, 49, 65, 6, 19, 81, 97, 7, 34, 113, 20, 50, 129, 145, 161, 8, 35, 66, 177, 193, 21, 82, 209, 240, 36, 51, 98, 114, 130, 9, 10, 22, 23, 24, 25, 26, 37, 38, 39, 40, 41, 42, 52, 53, 54, 55, 56, 57, 58, 67, 68, 69, 70, 71, 72, 73, 74, 83, 84, 85, 86, 87, 88, 89, 90, 99, 100, 101, 102, 103, 104, 105, 106, 115, 116, 117, 118, 119, 120, 121, 122, 131, 132, 133, 134, 135, 136, 137, 138, 146, 147, 148, 149, 150, 151, 152, 153, 154, 162, 163, 164, 165, 166, 167, 168, 169, 170, 178, 179, 180, 181, 182, 183, 184, 185, 186, 194, 195, 196, 197, 198, 199, 200, 201, 202, 210, 211, 212, 213, 214, 215, 216, 217, 218, 225, 226, 227, 228, 229, 230, 231, 232, 233, 234, 241, 242, 243, 244, 245, 246, 247, 248, 249, 250]
def _ACC = [0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 119]
def _VAC = [0, 1, 2, 3, 17, 4, 5, 33, 49, 6, 18, 65, 81, 7, 97, 113, 19, 34, 50, 129, 8, 20, 66, 145, 161, 177, 193, 9, 35, 51, 82, 240, 21, 98, 114, 209, 10, 22, 36, 52, 225, 37, 241, 23, 24, 25, 26, 38, 39, 40, 41, 42, 53, 54, 55, 56, 57, 58, 67, 68, 69, 70, 71, 72, 73, 74, 83, 84, 85, 86, 87, 88, 89, 90, 99, 100, 101, 102, 103, 104, 105, 106, 115, 116, 117, 118, 119, 120, 121, 122, 130, 131, 132, 133, 134, 135, 136, 137, 138, 146, 147, 148, 149, 150, 151, 152, 153, 154, 162, 163, 164, 165, 166, 167, 168, 169, 170, 178, 179, 180, 181, 182, 183, 184, 185, 186, 194, 195, 196, 197, 198, 199, 200, 201, 202, 210, 211, 212, 213, 214, 215, 216, 217, 218, 226, 227, 228, 229, 230, 231, 232, 233, 234, 242, 243, 244, 245, 246, 247, 248, 249, 250]
def _ZZ = [0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5, 12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28, 35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51, 58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63]
fn _c_u8(any v) int {
   if v < 0 { return 0 }
   if v > 255 { return 255 }
   v
}

fn _m_hm(list b, list val_list) list {
   mut cm, sm = pbin.zero_list(256), pbin.zero_list(256)
   mut cCount, kCount = 0, 0
   mut lIdx = 1
   while lIdx <= 16 {
      def ctVal = b.get((lIdx - 1))
      mut j = 0
      while j < ctVal {
         def sSym = val_list.get(kCount)
         cm[sSym] = cCount
         sm[sSym] = lIdx
         cCount += 1
         kCount += 1
         j += 1
      }
      cCount = cCount << 1
      lIdx += 1
   }
   return [cm, sm]
}

fn _h_parse(any data, int off) list {
   ;; Per-symbol lengths feed the shared canonical Huffman builder. JPEG trees
   ;; may be incomplete, but they must not over-subscribe or repeat a symbol.
   def lens = zalloc(256)
   if !lens { return [] }
   defer { free(lens) }
   mut pos = off + 16
   mut length = 1
   mut total = 0
   while length <= 16 {
      def count = load8(data, off + length - 1)
      if pos + count > data.len { return [] }
      mut j = 0
      while j < count {
         def sym = load8(data, pos)
         if load8(lens, sym) != 0 { return [] }
         store8(lens, length, sym)
         total += 1
         pos += 1
         j += 1
      }
      length += 1
   }
   if total == 0 { return [] }
   def t = huffman.canonical(lens, 256, 16, false, true, false)
   if !t { return [] }
   ;; JPEG DHT explicitly orders symbols within each code length.
   ;; The shared builder orders by symbol number, so replace that view.
   mut symbols = list(total)
   mut i = 0
   while i < total { symbols = symbols.append(load8(data, off + 16 + i)) i += 1 }
   ;; Build a fresh tree record instead of mutating the canonical builder's
   ;; record in place. The parser retains earlier per-scan tables while later
   ;; DHT segments redefine table zero; mutating the shared record can erase
   ;; a previously captured AC symbol vector.
   def ordered = [t.get(0), t.get(1), t.get(2), t.get(3), symbols, t.get(5), t.get(6), t.get(7)]
   [ordered, pos - off]
}

fn _h_res(any symbol, any stream) list {
   "Packs a Huffman decode result as [symbol, bitstream state]."
   [symbol, stream]
}

;; Reads one entropy-coded bit, honoring byte stuffing and stopping at markers.
fn _h_next(any state) list {
   def db = state.get(0)
   mut int bp = int(state.get(1))
   mut int byte = int(state.get(2))
   mut int bits_left = int(state.get(3))
   if bits_left == 0 {
      if bp >= db.len { return [-1, [db,bp,byte,0,state.get(4),1]] }
      byte = load8(db,bp)
      bp += 1
      if byte == 255 {
         if bp < db.len && load8(db,bp) == 0 { bp += 1 }
         else { return [-1,[db,bp-1,byte,0,state.get(4),1]] }
      }
      bits_left = 8
   }
   bits_left -= 1
   def bit = (byte >> bits_left) & 1
   [bit, [db,bp,byte,bits_left,state.get(4),state.get(5,0)]]
}

fn _h_dec(any nodes, list bs) list {
   if !is_list(nodes) { return _h_res(-1, bs) }
   def r = huffman.decode(nodes, bs, fn(state) { _h_next(state) })
   _h_res(r[0], r[1])
}

;; A compact immutable JPEG Huffman table with a 10-bit fast lookup table.
;; Layout (uint32 entries):
;;   0..16:     count[1..16] at k
;;   17..33:    first[1..16] at 17+k
;;   34..50:    offset[1..16] at 34+k
;;   51..306:   symbols[0..total-1]
;;   307..1330: 10-bit LUT: (bit_len << 8) | sym for codes <= 10 bits, else 0.
fn _jpeg_huff_ptr(any data, int table_offset, int table_length) any {
   if table_offset < 0 || table_length < 18 || table_offset + table_length > data.len { return 0 }
   mut total = 0
   mut k = 1
   while k <= 16 { total += load8(data, table_offset + k) k += 1 }
   if total < 1 || total > 256 || table_length != 17 + total || table_offset + 17 + total > data.len { return 0 }
   def table = zalloc((307 + 1024) * 4)
   if !table { return 0 }
   mut code = 0
   mut previous = 0
   mut symbol_offset = 0
   k = 1
   while k <= 16 {
      def count = load8(data, table_offset + k)
      code = (code + previous) << 1
      if code + count > (1 << k) { free(table) return 0 }
      store32(table, count, k * 4)
      store32(table, code, (17 + k) * 4)
      store32(table, symbol_offset, (34 + k) * 4)
      previous = count
      symbol_offset += count
      k += 1
   }
   mut i = 0
   while i < total {
      store32(table, load8(data, table_offset + 17 + i), (51 + i) * 4)
      i += 1
   }
   ;; Populate 10-bit fast lookup table for codes of length 1..10.
   k = 1
   while k <= 10 {
      def count = int(load32(table, k * 4))
      def first = int(load32(table, (17 + k) * 4))
      def offset = int(load32(table, (34 + k) * 4))
      def shift = 10 - k
      def fill = 1 << shift
      mut j = 0
      while j < count {
         def sym = int(load32(table, (51 + offset + j) * 4))
         def entry = (k << 8) | (sym & 255)
         def base = (first + j) << shift
         mut f = 0
         while f < fill {
            store32(table, entry, (307 + base + f) * 4)
            f += 1
         }
         j += 1
      }
      k += 1
   }
   table
}

;; Mutable fast bitstream cursor stored in an i64buf(8):
;;   0=data_ptr, 1=data_len, 2=bp, 3=bitbuf, 4=nbits, 5=eof, 6=err
fn _fbs_init(any data, int start) any {
   def fbs = i64buf_new(8)
   if !fbs { return 0 }
   i64buf_store(fbs, 0, int(ptr_add(data, 0)))
   i64buf_store(fbs, 1, data.len)
   i64buf_store(fbs, 2, start)
   i64buf_store(fbs, 3, 0)
   i64buf_store(fbs, 4, 0)
   i64buf_store(fbs, 5, 0)
   i64buf_store(fbs, 6, 0)
   fbs
}

fn _fbs_refill(int fbs) {
   def int dp = load64_i(fbs, 0)
   def int dlen = load64_i(fbs, 8)
   mut int bp = load64_i(fbs, 16)
   mut int bitbuf = load64_i(fbs, 24)
   mut int nbits = load64_i(fbs, 32)
   mut int eof = load64_i(fbs, 40)
   while nbits <= 24 && eof == 0 {
      if bp >= dlen { eof = 1 break }
      def int b = load8(dp, bp)
      if b == 255 {
         if bp + 1 < dlen && load8(dp, bp + 1) == 0 {
            bp += 2
         } else {
            eof = 1
            break
         }
      } else {
         bp += 1
      }
      bitbuf = ((bitbuf << 8) | b) & 0xffffffff
      nbits += 8
   }
   store64_i(fbs, bp, 16)
   store64_i(fbs, bitbuf, 24)
   store64_i(fbs, nbits, 32)
   store64_i(fbs, eof, 40)
}

fn _fbs_huff(int table, int fbs) int {
   if table == 0 { store64_i(fbs, 1, 48) return -1 }
   mut int nbits = load64_i(fbs, 32)
   if nbits < 10 && load64_i(fbs, 40) == 0 {
      _fbs_refill(fbs)
      nbits = load64_i(fbs, 32)
   }
   mut int bitbuf = load64_i(fbs, 24)
   if nbits >= 10 {
      def int peek = (bitbuf >> (nbits - 10)) & 1023
      def int entry = load32(table, (307 + peek) * 4)
      if entry != 0 {
         store64_i(fbs, nbits - (entry >> 8), 32)
         return entry & 255
      }
   }
   ;; Fallback for 11..16-bit codes or near end-of-segment (< 10 bits left).
   mut int code = 0
   mut int k = 1
   while k <= 16 {
      if nbits == 0 {
         store64_i(fbs, 0, 32)
         if load64_i(fbs, 40) != 0 {
            store64_i(fbs, 1, 48)
            return -1
         }
         _fbs_refill(fbs)
         nbits = load64_i(fbs, 32)
         bitbuf = load64_i(fbs, 24)
         if nbits == 0 {
            store64_i(fbs, 1, 48)
            return -1
         }
      }
      nbits -= 1
      code = (code << 1) | ((bitbuf >> nbits) & 1)
      def int count = load32(table, k * 4)
      def int first = load32(table, (17 + k) * 4)
      def int delta = code - first
      if delta >= 0 && delta < count {
         store64_i(fbs, nbits, 32)
         def int offset = load32(table, (34 + k) * 4)
         return load32(table, (51 + offset + delta) * 4)
      }
      k += 1
   }
   store64_i(fbs, nbits, 32)
   store64_i(fbs, 1, 48)
   -1
}

fn _fbs_bits(int fbs, int n) int {
   if n <= 0 { return 0 }
   mut int nbits = load64_i(fbs, 32)
   if nbits < n && load64_i(fbs, 40) == 0 {
      _fbs_refill(fbs)
      nbits = load64_i(fbs, 32)
   }
   if nbits < n {
      store64_i(fbs, 1, 48)
      return 0
   }
   nbits -= n
   store64_i(fbs, nbits, 32)
   (load64_i(fbs, 24) >> nbits) & ((1 << n) - 1)
}

fn _fbs_skip_restart(int fbs, int expected_rst) bool {
   def int dp = load64_i(fbs, 0)
   def int dlen = load64_i(fbs, 8)
   mut int bp = load64_i(fbs, 16)
   def int bitbuf = load64_i(fbs, 24)
   def int nbits = load64_i(fbs, 32)
   if nbits >= 8 { return false }
   if nbits > 0 {
      def int mask = (1 << nbits) - 1
      if (bitbuf & mask) != mask { return false }
   }
   if bp < 0 || bp + 1 >= dlen { return false }
   while bp + 1 < dlen && load8(dp, bp) == 255 && load8(dp, bp + 1) == 255 { bp += 1 }
   if bp + 1 >= dlen || load8(dp, bp) != 255 { return false }
   def int mk = load8(dp, bp + 1)
   if mk < 208 || mk > 215 { return false }
   if expected_rst >= 0 && mk != (208 + (expected_rst & 7)) { return false }
   store64_i(fbs, bp + 2, 16)
   store64_i(fbs, 0, 24)
   store64_i(fbs, 0, 32)
   store64_i(fbs, 0, 40)
   true
}

fn _jpeg_huff_ptr_decode(any table, list bs) list {
   if !table { return [-1, bs] }
   mut code = 0
   mut state = bs
   mut k = 1
   while k <= 16 {
      def bit_res = _h_next(state)
      def bit = int(bit_res.get(0))
      state = bit_res.get(1)
      if bit < 0 { return [-1, state] }
      code = (code << 1) | bit
      def count = int(load32(table, k * 4))
      def first = int(load32(table, (17 + k) * 4))
      def delta = code - first
      if delta >= 0 && delta < count {
         def offset = int(load32(table, (34 + k) * 4))
         return [int(load32(table, (51 + offset + delta) * 4)), state]
      }
      k += 1
   }
   [-1, state]
}

fn _bs_m(any data, int start) list {
   return [data, start, 0, 0, 0, 0]
}

fn _bs_skip_restart(list bs, int expected_rst=-1) list {
   if !is_list(bs) { return [false, bs] }
   def db = bs.get(0)
   def bp = bs.get(1)
   def bits_left = int(bs.get(3, 0))
   def byte = int(bs.get(2, 0))
   if bits_left > 0 {
      def mask = (1 << bits_left) - 1
      if (byte & mask) != mask { return [false, bs] }
   }
   if !is_str(db) || bp < 0 || bp + 1 >= db.len { return [false, bs] }
   while bp + 1 < db.len && load8(db, bp) == 255 && load8(db, bp + 1) == 255 { bp += 1 }
   if bp + 1 >= db.len || load8(db, bp) != 255 { return [false, bs] }
   def mk = load8(db, bp + 1)
   if mk < 208 || mk > 215 { return [false, bs] }
   if expected_rst >= 0 && mk != (208 + (expected_rst & 7)) { return [false, bs] }
   bp += 2
   return [true, [db, bp, bs.get(2), 0, bs.get(4), 0]]
}

fn _bs_at_marker(list bs, int marker_offset) bool {
   if !is_list(bs) || bs.get(5, 0) { return false }
   def db = bs.get(0)
   def bp = int(bs.get(1))
   def bits_left = int(bs.get(3, 0))
   def byte = int(bs.get(2, 0))
   if !is_str(db) || bp != marker_offset { return false }
   if bits_left > 0 {
      def mask = (1 << bits_left) - 1
      if (byte & mask) != mask { return false }
   }
   true
}

fn _bs_gbs(list bs, int n) list {
   mut int result = 0
   mut int consumed = 0
   mut state = bs
   while consumed < n {
      def db = state.get(0)
      mut int bp = int(state.get(1))
      mut int byte = int(state.get(2))
      mut int bits_left = int(state.get(3))
      if bits_left == 0 {
         if bp >= db.len { return [result,[db,bp,byte,0,state.get(4),1]] }
         byte = load8(db,bp)
         bp += 1
         if byte == 255 {
            if bp < db.len && load8(db,bp) == 0 { bp += 1 }
            else { return [result,[db,bp-1,byte,0,state.get(4),1]] }
         }
         bits_left = 8
      }
      bits_left -= 1
      result = result * 2 + ((byte >> bits_left) & 1)
      state = [db,bp,byte,bits_left,state.get(4),state.get(5,0)]
      consumed += 1
   }
   [result,state]
}

fn _d_cf(int sz, int bits) int {
   if sz == 0 { return 0 }
   if (bits >> (sz - 1)) & 1 { return bits }
   return bits - (1 << sz) + 1
}

fn _jpeg_find_next_marker(any data, int start) int {
   if !is_str(data) { return data.len }
   mut i = start
   def n = data.len
   while i + 1 < n {
      def b = load8(data, i)
      if b != 255 {
         i += 1
         continue
      }
      mut j = i + 1
      while j < n && load8(data, j) == 255 { j += 1 }
      if j >= n { return n }
      def c = load8(data, j)
      if c == 0 {
         i = j + 1
         continue
      }
      if c >= 208 && c <= 215 {
         i = j + 1
         continue
      }
      return i
   }
   n
}

fn _jpeg_prog_block_dims(int wVal, int hVal, int mh, int mv, int hs, int vs) list {
   def mcu_w, mcu_h = mh * 8, mv * 8
   def bw, bh = max(1, ((wVal + mcu_w - 1) / mcu_w) * hs), max(1, ((hVal + mcu_h - 1) / mcu_h) * vs)
   [bw, bh, bw * bh]
}

fn _jpeg_prog_alloc_component(int wVal, int hVal, int mh, int mv, any dobj) list {
   def hs, vs = int(dobj.get(1, 1)), int(dobj.get(2, 1))
   def dims = _jpeg_prog_block_dims(wVal, hVal, mh, mv, hs, vs)
   def bw = int(dims.get(0, 0))
   def bh = int(dims.get(1, 0))
   def full_blocks = max(1, ((wVal + 7) / 8) * ((hVal + 7) / 8))
   def blocks = max(int(dims.get(2, 0)), full_blocks)
   def coeff_bytes = blocks * 64 * 4
   if coeff_bytes <= 0 || coeff_bytes > (256 * 1024 * 1024) { return [bw, bh, blocks, 0] }
   def coeff = malloc(coeff_bytes)
   if !coeff { return [bw, bh, blocks, 0] }
   mut zi = 0
   while zi < coeff_bytes {
      store8(coeff, 0, zi)
      zi += 1
   }
   [bw, bh, blocks, coeff]
}

fn _jpeg_prog_coeff_at(any coeff, int block_idx, int pos) int {
   mut v = load32(coeff, (block_idx * 64 + pos) * 4)
   if v >= 2147483648 { v -= 4294967296 }
   v
}

fn _jpeg_prog_set_coeff(any coeff, int block_idx, int pos, any value) any {
   store32(coeff, int(value), (block_idx * 64 + pos) * 4)
   0
}

;; Successive approximation refines a signed DC coefficient by magnitude.
;; Bitwise OR is not equivalent for negative two's-complement values: e.g.
;; -2 | 1 is -1, whereas the JPEG refinement bit represents -3.
fn _jpeg_prog_refine_dc(any coeff, int block_idx, int al, int bit) any {
   if bit != 0 {
      def cur = _jpeg_prog_coeff_at(coeff, block_idx, 0)
      def step = 1 << al
      _jpeg_prog_set_coeff(coeff, block_idx, 0, cur + (cur < 0 ? 0 - step : step))
   }
   0
}

fn _jpeg_prog_refine_nonzero(any coeff, int block_idx, int pos, int al, list bs) list {
   def cur = _jpeg_prog_coeff_at(coeff, block_idx, pos)
   if cur == 0 { return bs }
   def bit_res = _bs_gbs(bs, 1)
   def bit = bit_res.get(0)
   def bs2 = bit_res.get(1)
   if bit == 0 { return bs2 }
   def step = 1 << al
   if cur > 0 {
      if (cur & step) == 0 { _jpeg_prog_set_coeff(coeff, block_idx, pos, cur + step) }
   } else {
      def mag = -cur
      if (mag & step) == 0 { _jpeg_prog_set_coeff(coeff, block_idx, pos, cur - step) }
   }
   bs2
}

fn _jpeg_prog_render_component(any plane, int plane_len, int plane_w, any coeff, any qtbl, int bw, int bh, int step_x, int step_y) any {
   if !plane || !coeff || bw <= 0 || bh <= 0 || !is_list(qtbl) { return 0 }
   mut cf = pbin.zero_list(64)
   mut blk = pbin.zero_list(64)
   mut nat = pbin.zero_list(64)
   mut by = 0
   while by < bh {
      mut bx = 0
      while bx < bw {
         def bi = by * bw + bx
         mut k = 0
         while k < 64 {
            cf[k] = _jpeg_prog_coeff_at(coeff, bi, k)
            k += 1
         }
         def off = (by * 8 * step_y * plane_w) + (bx * 8 * step_x)
         _idct_fast(cf, qtbl, plane, plane_len, off, step_x, step_y, plane_w, blk, nat)
         bx += 1
      }
      by += 1
   }
   0
}

fn _jpeg_alloc_planes(int plane_sz) any {
   def alloc_sz = plane_sz + 32
   def cy_raw = malloc(alloc_sz)
   def ccb_raw = malloc(alloc_sz)
   def ccr_raw = malloc(alloc_sz)
   def ck_raw = malloc(alloc_sz)
   if !cy_raw || !ccb_raw || !ccr_raw || !ck_raw {
      if cy_raw { free(cy_raw) }
      if ccb_raw { free(ccb_raw) }
      if ccr_raw { free(ccr_raw) }
      if ck_raw { free(ck_raw) }
      return 0
   }
   def cyB = init_str(cy_raw, plane_sz)
   def ccbB = init_str(ccb_raw, plane_sz)
   def ccrB = init_str(ccr_raw, plane_sz)
   def ckB = init_str(ck_raw, plane_sz)
   mut i = 0
   while i < plane_sz {
      store8(cyB, 128, i)
      store8(ccbB, 128, i)
      store8(ccrB, 128, i)
      store8(ckB, 255, i)
      i += 1
   }
   [cyB, ccbB, ccrB, ckB]
}

;; Center-aligned triangular interpolation of replicated component samples.
fn _jpeg_chroma(any plane, int x, int y, int w, int h, int stride, int sx, int sy) int {
   def bx = x / sx
   def by = y / sy
   def rx = 2*(x % sx)+1-sx
   def ry = 2*(y % sy)+1-sy
   def nx = max(0, min((w-1)/sx, bx + (rx < 0 ? -1 : 1)))
   def ny = max(0, min((h-1)/sy, by + (ry < 0 ? -1 : 1)))
   def wx = abs(rx)
   def wy = abs(ry)
   def dx = 2*sx
   def dy = 2*sy
   def a = load8(plane, by*sy*stride+bx*sx)
   def b = load8(plane, by*sy*stride+nx*sx)
   def c = load8(plane, ny*sy*stride+bx*sx)
   def d = load8(plane, ny*sy*stride+nx*sx)
   (a*(dx-wx)*(dy-wy)+b*wx*(dy-wy)+c*(dx-wx)*wy+d*wx*wy+dx*dy/2)/(dx*dy)
}

fn _jpeg_planes_to_rgba(any cyB, any ccbB, any ccrB, int wVal, int hVal, int stride, int cbx=1, int cby=1, int crx=1, int cry=1, any ckB=0, int ncomp=3, int adobe=-1) any {
   def tpx = wVal * hVal
   def pix_raw = malloc(tpx * 4 + 32)
   if !pix_raw { return 0 }
   def pix = init_str(pix_raw, (tpx * 4))
   mut yy = 0
   while yy < hVal {
      mut xx = 0
      while xx < wVal {
         def i = yy * stride + xx
         def y = load8(cyB, i)
         mut r = y

         mut g = y
         mut b = y
         if ncomp == 4 && ckB {
            def kval = load8(ckB, i)
            if adobe == 2 {
               def cb = _jpeg_chroma(ccbB, xx, yy, wVal, hVal, stride, cbx, cby) - 128
               def cr = _jpeg_chroma(ccrB, xx, yy, wVal, hVal, stride, crx, cry) - 128
               def c = _c_u8(255 - (y + ((91881 * cr + 32768) >> 16)))
               def m = _c_u8(255 - (y - ((22554 * cb + 46802 * cr + 32768) >> 16)))
               def yyv = _c_u8(255 - (y + ((116130 * cb + 32768) >> 16)))
               r = (c * kval + 127) / 255
               g = (m * kval + 127) / 255
               b = (yyv * kval + 127) / 255
            } elif adobe == 0 {
               def c = y
               def m = load8(ccbB, i)
               def yyv = load8(ccrB, i)
               r = (c * kval + 127) / 255
               g = (m * kval + 127) / 255
               b = (yyv * kval + 127) / 255
            } else {
               def c = y
               def m = load8(ccbB, i)
               def yyv = load8(ccrB, i)
               r = ((255-c)*(255-kval)+127)/255
               g = ((255-m)*(255-kval)+127)/255
               b = ((255-yyv)*(255-kval)+127)/255
            }
         } else if ncomp == 3 && adobe == 0 {
            r = y
            g = load8(ccbB, i)
            b = load8(ccrB, i)
         } else if ncomp == 3 {
            def cb = _jpeg_chroma(ccbB, xx, yy, wVal, hVal, stride, cbx, cby) - 128
            def cr = _jpeg_chroma(ccrB, xx, yy, wVal, hVal, stride, crx, cry) - 128
            r = y + ((91881 * cr + 32768) >> 16)
            g = y - ((22554 * cb + 46802 * cr + 32768) >> 16)
            b = y + ((116130 * cb + 32768) >> 16)
         }
         store32(pix, _c_u8(r)|(_c_u8(g)<<8)|(_c_u8(b)<<16)|(255<<24), (yy*wVal+xx)*4)
         xx += 1
      }
      yy += 1
   }
   pix
}

fn _jpeg_image_result(any pix, int wVal, int hVal) any {
   mut rd = dict(8)
   rd = rd.set("data", pix)
   rd = rd.set("width", wVal)
   rd = rd.set("height", hVal)
   rd = rd.set("channels", 4)
   rd
}

fn _jpeg_prog_component_info(int wVal, int hVal, int mh, int mv, list cidMap, list cord) any {
   mut comp_info = dict(16)
   def cord_n = cord.len
   mut ci = 0
   while ci < cord_n {
      def cid = cord.get(ci, -1)
      def dobj = cidMap.get(cid)
      if is_list(dobj) {
         def alloc = _jpeg_prog_alloc_component(wVal, hVal, mh, mv, dobj)
         def bw = int(alloc.get(0, 0))
         def bh = int(alloc.get(1, 0))
         def coeff = alloc.get(3, 0)
         if coeff {
            mut nd = list(6)
            nd = nd.append(dobj.get(0, 0))
            nd = nd.append(dobj.get(1, 1))
            nd = nd.append(dobj.get(2, 1))
            nd = nd.append(bw)
            nd = nd.append(bh)
            nd = nd.append(coeff)
            comp_info = comp_info.set(cid, nd)
         }
      }
      ci += 1
   }
   comp_info
}

fn _jpeg_prog_free_component_info(any comp_info, list cord) any {
   mut ci = 0
   while ci < cord.len {
      def info = comp_info.get(cord.get(ci), 0)
      if is_list(info) {
         def coeff = info.get(5, 0)
         if coeff { free(coeff) }
      }
      ci += 1
   }
   0
}

fn _jpeg_progressive_result(list planes, int plane_sz, int wVal, int hVal, int mh, int mv, list cord, any comp_info, list qts, int adobe) any {
   def cyB, ccbB = planes.get(0), planes.get(1)
   def ccrB = planes.get(2)
   def ckB = planes.get(3)
   def padded_w = ((wVal + mh*8 - 1) / (mh*8)) * mh*8
   mut Yid = 1
   if cord.len > 0 { Yid = cord.get(0) }
   mut Cbid = Yid
   if cord.len > 1 { Cbid = cord.get(1) }
   mut Crid = Cbid
   if cord.len > 2 { Crid = cord.get(2) }
   mut yInfo = comp_info.get(Yid, 0)
   mut cbInfo = comp_info.get(Cbid, 0)
   mut crInfo = comp_info.get(Crid, 0)
   if !is_list(yInfo) || !is_list(cbInfo) || !is_list(crInfo) {
      free(cyB) free(ccbB) free(ccrB) free(ckB)
      return 0
   }
   def yCoeff = yInfo.get(5, 0)
   def cbCoeff = cbInfo.get(5, 0)
   def crCoeff = crInfo.get(5, 0)
   def yQt = qts.get(int(yInfo.get(0, 0)), 0)
   def cbQt = qts.get(int(cbInfo.get(0, 0)), 0)
   def crQt = qts.get(int(crInfo.get(0, 0)), 0)
   def yStepX = max(1, mh / max(1, int(yInfo.get(1, 1))))
   def yStepY = max(1, mv / max(1, int(yInfo.get(2, 1))))
   def cbStepX = max(1, mh / max(1, int(cbInfo.get(1, 1))))
   def cbStepY = max(1, mv / max(1, int(cbInfo.get(2, 1))))
   def crStepX = max(1, mh / max(1, int(crInfo.get(1, 1))))
   def crStepY = max(1, mv / max(1, int(crInfo.get(2, 1))))
   _jpeg_prog_render_component(cyB, plane_sz, padded_w, yCoeff, yQt, int(yInfo.get(3, 0)), int(yInfo.get(4, 0)), yStepX, yStepY)
   if cord.len > 1 { _jpeg_prog_render_component(ccbB, plane_sz, padded_w, cbCoeff, cbQt, int(cbInfo.get(3, 0)), int(cbInfo.get(4, 0)), cbStepX, cbStepY) }
   if cord.len > 2 { _jpeg_prog_render_component(ccrB, plane_sz, padded_w, crCoeff, crQt, int(crInfo.get(3, 0)), int(crInfo.get(4, 0)), crStepX, crStepY) }
   if cord.len == 4 { def kInfo=comp_info.get(cord.get(3),0) _jpeg_prog_render_component(ckB, plane_sz, padded_w, kInfo.get(5,0), qts.get(int(kInfo.get(0,0)),0), int(kInfo.get(3,0)), int(kInfo.get(4,0)), 1, 1) }
   def pix = _jpeg_planes_to_rgba(cyB, ccbB, ccrB, wVal, hVal, padded_w, cbStepX, cbStepY, crStepX, crStepY, ckB, cord.len, adobe)
   def rd = _jpeg_image_result(pix, wVal, hVal)
   free(cyB, ccbB, ccrB, ckB)
   rd
}

fn _jpeg_seq_ac_block(any coeff, int bi, any ac_tbl, list bs0) list {
   "Decodes the AC band 1..63 of one sequential (baseline) block; returns [ok, bitstream]."
   mut bs = bs0
   mut k = 1
   while k <= 63 {
      def sym_res = _jpeg_huff_ptr_decode(ac_tbl, bs)
      def sym = int(sym_res.get(0))
      bs = sym_res.get(1)
      if sym < 0 { return [false, bs] }
      def run = sym >> 4
      def size = sym & 15
      if size == 0 {
         if run != 15 { return [true, bs] }
         k += 16
         if k > 64 { return [false, bs] }
         continue
      }
      if size > 10 { return [false, bs] }
      k += run
      ;; A run that passes coefficient 63 is a malformed block.
      if k > 63 { return [false, bs] }
      def bits_res = _bs_gbs(bs, size)
      bs = bits_res.get(1)
      if bs.get(5,0) { return [false, bs] }
      _jpeg_prog_set_coeff(coeff, bi, k, _d_cf(size, int(bits_res.get(0))))
      k += 1
   }
   [true, bs]
}

fn _jpeg_seq_decode_raster(any coeff, int stride, int blocks_w, int blocks_h, any dc_tbl, any ac_tbl, int restart_interval, list bs0) list {
   "Decodes a non-interleaved sequential scan (DC and AC) over the component's block raster."
   mut bs = bs0
   mut pdc = 0
   mut restart_seq = 0
   mut block_count = 0
   mut by = 0
   while by < blocks_h {
      mut bx = 0
      while bx < blocks_w {
         def bi = by * stride + bx
         def sz_res = _jpeg_huff_ptr_decode(dc_tbl, bs)
         def sz = int(sz_res.get(0))
         if sz < 0 || sz > 11 { return [false, bs] }
         def bits_res = _bs_gbs(sz_res.get(1), sz)
         bs = bits_res.get(1)
         if bs.get(5,0) { return [false, bs] }
         pdc += _d_cf(sz, int(bits_res.get(0)))
         _jpeg_prog_set_coeff(coeff, bi, 0, pdc)
         def ac_res = _jpeg_seq_ac_block(coeff, bi, ac_tbl, bs)
         bs = ac_res.get(1)
         if !bool(ac_res.get(0)) { return [false, bs] }
         block_count += 1
         if restart_interval > 0 && (block_count % restart_interval) == 0 && block_count < (blocks_w * blocks_h) {
            def skip_res = _bs_skip_restart(bs, restart_seq)
            if !bool(skip_res.get(0)) { return [false, bs] }
            bs = skip_res.get(1)
            restart_seq = (restart_seq + 1) & 7
            pdc = 0
         }
         bx += 1
      }
      by += 1
   }
   [true, bs]
}

fn _jpeg_prog_decode_interleaved_dc(any data, int wVal, int hVal, int mh, int mv, any comp_info, any comps, any comp_meta, int comps_n, int comp_meta_n, int ah, int al, int restart_interval, list initial_bs, int se=0) list {
   ;; Keep the mutable scan cursor and per-component predictors in explicit
   ;; storage rather than rebinding the incoming argument in nested loops.
   def cursor = [initial_bs]
   def predictors = zalloc(256 * 4)
   if !predictors { return [false, initial_bs] }
   defer { free(predictors) }
   ;; Build each component's DC/AC Huffman tables once per scan, never per MCU.
   def dc_tables = i64buf_new(comps_n + 1)
   def ac_tables = i64buf_new(comps_n + 1)
   if !dc_tables || !ac_tables { return [false, initial_bs] }
   mut init_ci = 0
   while init_ci < comps_n {
      i64buf_store(dc_tables, init_ci, 0)
      i64buf_store(ac_tables, init_ci, 0)
      init_ci += 1
   }
   defer {
      mut fi = 0
      while fi < comps_n {
         def dt = i64buf_load(dc_tables, fi)
         def at = i64buf_load(ac_tables, fi)
         if dt != 0 { free(dt) }
         if at != 0 { free(at) }
         fi += 1
      }
   }
   mut ci = 0
   while ci < comps_n {
      def cid = int(comps.get(ci, -1))
      def info = comp_info.get(cid, 0)
      if cid < 0 || cid > 255 || !is_list(info) || ci >= comp_meta_n { return [false, initial_bs] }
      def meta = comp_meta.get(ci, 0)
      if ah == 0 {
         def dc_desc = meta.get(3, 0)
         def dc_off = is_list(dc_desc) ? int(dc_desc.get(0, 0)) : 0
         def dc_len = is_list(dc_desc) ? int(dc_desc.get(1, 0)) : 0
         def dt = _jpeg_huff_ptr(data, dc_off, dc_len)
         if !dt { return [false, initial_bs] }
         i64buf_store(dc_tables, ci, int(dt))
      }
      if se > 0 {
         def ac_desc = meta.get(4, 0)
         def ac_off = is_list(ac_desc) ? int(ac_desc.get(0, 0)) : 0
         def ac_len = is_list(ac_desc) ? int(ac_desc.get(1, 0)) : 0
         def at = _jpeg_huff_ptr(data, ac_off, ac_len)
         if !at { return [false, initial_bs] }
         i64buf_store(ac_tables, ci, int(at))
      }
      ci += 1
   }
   def mw = (wVal + mh*8 - 1)/(mh*8)
   def rows = (hVal + mv*8 - 1)/(mv*8)
   mut m = 0
   mut restart_seq = 0
   while m < mw*rows {
      ci = 0
      while ci < comps_n {
         def cid = int(comps.get(ci,-1))
         def info = comp_info.get(cid,0)
         def hs = int(info.get(1,1))
         def vs = int(info.get(2,1))
         def bw = int(info.get(3,0))
         def coeff = info.get(5,0)
         def dc_table = i64buf_load(dc_tables, ci)
         def ac_table = i64buf_load(ac_tables, ci)
         mut k = 0
         while k < hs*vs {
            def bi = ((m/mw)*vs+k/hs)*bw+(m%mw)*hs+k%hs
            if ah==0 {
               def r = _jpeg_huff_ptr_decode(dc_table,cursor.get(0))
               def sz = int(r.get(0))
               if sz<0 || sz>11 { return [false, cursor.get(0)] }
               def bits = _bs_gbs(r.get(1),sz)
               def next = bits.get(1)
               if next.get(5,0) { return [false, cursor.get(0)] }
               mut pred = int(load32(predictors,cid*4))
               if pred>=2147483648 { pred-=4294967296 }
               def dc = pred+_d_cf(sz,int(bits.get(0)))
               store32(predictors,dc,cid*4)
               _jpeg_prog_set_coeff(coeff,bi,0,dc*(1<<al))
               cursor[0]=next
               if ac_table {
                  def ac_res = _jpeg_seq_ac_block(coeff, bi, ac_table, cursor.get(0))
                  cursor[0] = ac_res.get(1)
                  if !bool(ac_res.get(0)) { return [false, cursor.get(0)] }
               }
            } else {
               def bits = _bs_gbs(cursor.get(0),1)
               def next = bits.get(1)
               if next.get(5,0) { return [false, cursor.get(0)] }
               _jpeg_prog_refine_dc(coeff, bi, al, int(bits.get(0)))
               cursor[0]=next
            }
            k+=1
         }
         ci+=1
      }
      if restart_interval > 0 && ((m + 1) % restart_interval) == 0 && (m + 1) < (mw * rows) {
         def skip_res = _bs_skip_restart(cursor.get(0), restart_seq)
         if !bool(skip_res.get(0)) { return [false, cursor.get(0)] }
         cursor[0] = skip_res.get(1)
         restart_seq = (restart_seq + 1) & 7
         mut pi = 0
         while pi < 256 { store32(predictors, 0, pi * 4) pi += 1 }
      }
      m+=1
   }
   [true, cursor.get(0)]
}

fn _jpeg_prog_ac_first_block(any coeff, int bi, int ss, int se, int al, any ah_tbl, list bs0) list {
   "Decodes one first-pass AC band; returns [pending EOB run, bitstream] or [-1, bitstream]."
   mut bs = bs0
   mut k = ss
   while k <= se {
      def sym_res = _jpeg_huff_ptr_decode(ah_tbl, bs)
      def sym = int(sym_res.get(0))
      bs = sym_res.get(1)
      if sym < 0 { return [-1, bs] }
      def run = sym >> 4
      def size = sym & 15
      if size == 0 {
         if run < 15 {
            mut eob = (1 << run) - 1
            if run > 0 {
               def extra = _bs_gbs(bs, run)
               eob += int(extra.get(0))
               bs = extra.get(1)
               if bs.get(5,0) { return [-1, bs] }
            }
            return [eob, bs]
         }
         if k + 16 > se + 1 { return [-1, bs] }
         k += 16
         continue
      }
      if size > 10 { return [-1, bs] }
      k += run
      if k > se { return [-1, bs] }
      def bits_res = _bs_gbs(bs, size)
      bs = bits_res.get(1)
      if bs.get(5,0) { return [-1, bs] }
      _jpeg_prog_set_coeff(coeff, bi, k, _d_cf(size, int(bits_res.get(0))) * (1 << al))
      k += 1
   }
   [0, bs]
}

fn _jpeg_prog_ac_refine_block(any coeff, int bi, int ss, int se, int al, any ah_tbl, list bs0, int eobrun0) list {
   "Applies one AC refinement band; returns [pending EOB run, bitstream] or [-1, bitstream]."
   mut bs = bs0
   mut eobrun = eobrun0
   mut k = ss
   def p1 = 1 << al
   if eobrun == 0 {
      while k <= se {
         def sym_res = _jpeg_huff_ptr_decode(ah_tbl, bs)
         def sym = int(sym_res.get(0))
         bs = sym_res.get(1)
         if sym < 0 { return [-1, bs] }
         mut run = sym >> 4
         def size = sym & 15
         if size > 1 { return [-1, bs] }
         mut value = 0
         if size != 0 {
            def bit_res = _bs_gbs(bs, 1)
            bs = bit_res.get(1)
            if bs.get(5,0) { return [-1, bs] }
            value = int(bit_res.get(0)) != 0 ? p1 : 0 - p1
         } elif run != 15 {
            eobrun = 1 << run
            if run > 0 {
               def extra = _bs_gbs(bs, run)
               eobrun += int(extra.get(0))
               bs = extra.get(1)
               if bs.get(5,0) { return [-1, bs] }
            }
            break
         }
         while k <= se {
            if _jpeg_prog_coeff_at(coeff, bi, k) != 0 {
               bs = _jpeg_prog_refine_nonzero(coeff, bi, k, al, bs)
               if bs.get(5,0) { return [-1, bs] }
            } else {
               if run == 0 { break }
               run -= 1
            }
            k += 1
         }
         ;; A nonzero run nibble on a zero-size EOBRUN symbol is the EOB
         ;; exponent, not an unfinished ZRL. Only the 0xF0 ZRL must consume
         ;; exactly sixteen zero coefficients within this spectral band.
         if size == 0 && (sym >> 4) == 15 && run != 0 { return [-1, bs] }
         if value != 0 && k > se { return [-1, bs] }
         if value != 0 { _jpeg_prog_set_coeff(coeff, bi, k, value) }
         k += 1
      }
   }
   if eobrun > 0 {
      while k <= se {
         if _jpeg_prog_coeff_at(coeff, bi, k) != 0 {
            bs = _jpeg_prog_refine_nonzero(coeff, bi, k, al, bs)
            if bs.get(5,0) { return [-1, bs] }
         }
         k += 1
      }
      eobrun -= 1
   }
   [eobrun, bs]
}

fn _jpeg_prog_decode_ac_raster(any coeff, int stride, int blocks_w, int blocks_h, int ss, int se, int ah, int al, any ah_tbl, int restart_interval, list bs0) list {
   "Decodes a non-interleaved AC scan over the component's natural block raster."
   mut bs = bs0
   mut eobrun = 0
   def table_hold = ah_tbl
   mut restart_seq = 0
   mut block_count = 0
   mut by = 0
   while by < blocks_h {
      mut bx = 0
      while bx < blocks_w {
         def bi = by * stride + bx
         if ah == 0 && eobrun > 0 {
            eobrun -= 1
         } else {
            def res = ah == 0 ? _jpeg_prog_ac_first_block(coeff, bi, ss, se, al, table_hold, bs) : _jpeg_prog_ac_refine_block(coeff, bi, ss, se, al, table_hold, bs, eobrun)
            eobrun = int(res.get(0))
            bs = res.get(1)
            if eobrun < 0 { return [false, bs] }
         }
         block_count += 1
         if restart_interval > 0 && (block_count % restart_interval) == 0 && block_count < (blocks_w * blocks_h) {
            if eobrun != 0 { return [false, bs] }
            def skip_res = _bs_skip_restart(bs, restart_seq)
            if !bool(skip_res.get(0)) { return [false, bs] }
            bs = skip_res.get(1)
            restart_seq = (restart_seq + 1) & 7
            eobrun = 0
         }
         bx += 1
      }
      by += 1
   }
   [eobrun == 0, bs]
}

fn _jpeg_prog_decode_dc_raster(any coeff, int stride, int blocks_w, int blocks_h, int ah, int al, any dc_tbl, int restart_interval, list bs0) list {
   "Decodes a non-interleaved DC scan over the component's natural block raster."
   mut bs = bs0
   mut pdc = 0
   mut restart_seq = 0
   mut block_count = 0
   mut by = 0
   while by < blocks_h {
      mut bx = 0
      while bx < blocks_w {
         def bi = by * stride + bx
         if ah == 0 {
            def sz_res = _jpeg_huff_ptr_decode(dc_tbl, bs)
            def sz = int(sz_res.get(0))
            if sz < 0 || sz > 11 { return [false, bs] }
            def bits_res = _bs_gbs(sz_res.get(1), sz)
            bs = bits_res.get(1)
            if bs.get(5,0) { return [false, bs] }
            pdc += _d_cf(sz, int(bits_res.get(0)))
            _jpeg_prog_set_coeff(coeff, bi, 0, pdc * (1 << al))
         } else {
            def bit_res = _bs_gbs(bs, 1)
            bs = bit_res.get(1)
            if bs.get(5,0) { return [false, bs] }
            _jpeg_prog_refine_dc(coeff, bi, al, int(bit_res.get(0)))
         }
         block_count += 1
         if restart_interval > 0 && (block_count % restart_interval) == 0 && block_count < (blocks_w * blocks_h) {
            def skip_res = _bs_skip_restart(bs, restart_seq)
            if !bool(skip_res.get(0)) { return [false, bs] }
            bs = skip_res.get(1)
            restart_seq = (restart_seq + 1) & 7
            pdc = 0
         }
         bx += 1
      }
      by += 1
   }
   [true, bs]
}

fn _jpeg_decode_progressive(any data, int wVal, int hVal, int mh, int mv, list qts, any hdc, any hac, list cidMap, list cord, list scan_list, int restart_interval, int adobe) any {
   def tpx = wVal * hVal
   def mcu_w = mh * 8
   def mcu_h = mv * 8
   def plane_sz = ((wVal + mcu_w - 1) / mcu_w) * mcu_w * ((hVal + mcu_h - 1) / mcu_h) * mcu_h
   def planes = _jpeg_alloc_planes(plane_sz)
   if !planes { return 0 }
   def comp_info = _jpeg_prog_component_info(wVal, hVal, mh, mv, cidMap, cord)
   def scan_list_n = scan_list.len
   mut si = 0
   while si < scan_list_n {
      def scan = scan_list.get(si, 0)
      if is_list(scan) && scan.len >= 8 {
         def scan_start = int(scan.get(0, 0))
         def comps = scan.get(2, 0)
         def comp_meta = scan.get(3, 0)
         def ss = int(scan.get(4, 0))
         def se = int(scan.get(5, 0))
         def ah = int(scan.get(6, 0))
         def al = int(scan.get(7, 0))
         def scan_restart_interval = int(scan.get(8, restart_interval))
         mut bs = _bs_m(data, scan_start)
         def scan_end = int(scan.get(1, 0))
         def comps_n = is_list(comps) ? comps.len : 0
         def comp_meta_n = is_list(comp_meta) ? comp_meta.len : 0
         def interleaved = comps_n > 1
         if interleaved && ss == 0 {
            def scan_result = _jpeg_prog_decode_interleaved_dc(data, wVal, hVal, mh, mv, comp_info, comps, comp_meta, comps_n, comp_meta_n, ah, al, scan_restart_interval, bs, se)
            if !bool(scan_result.get(0)) || !_bs_at_marker(scan_result.get(1), scan_end) {
               free(planes.get(0), planes.get(1), planes.get(2), planes.get(3))
               _jpeg_prog_free_component_info(comp_info, cord)
               return 0
            }
            si += 1
            continue
         }
         mut cii = 0
         while cii < comps_n {
            def cid = comps.get(cii, -1)
            def info = comp_info.get(cid, 0)
            if is_list(info) {
               mut meta = 0
               if cii < comp_meta_n { meta = comp_meta.get(cii, 0) }
               def hs, vs = int(info.get(1, 1)), int(info.get(2, 1))
               mut dcid, acid = 0, 0
               mut dc_off = 0
               mut dc_len = 0
               mut ac_off = 0
               mut ac_len = 0
               if is_list(meta) {
                  dcid, acid = int(meta.get(1, 0)), int(meta.get(2, 0))
                  def dc_desc = meta.get(3, 0)
                  def ac_desc = meta.get(4, 0)
                  if is_list(dc_desc) { dc_off = int(dc_desc.get(0, 0)) dc_len = int(dc_desc.get(1, 0)) }
                  if is_list(ac_desc) { ac_off = int(ac_desc.get(0, 0)) ac_len = int(ac_desc.get(1, 0)) }
               }
               def bw, bh = int(info.get(3, 0)), int(info.get(4, 0))
               def coeff = info.get(5, 0)
               mut pdc = 0
               ;; A non-interleaved scan covers the component natural size, not its MCU-padded plane.
               def blocks_w = (((wVal * hs + mh - 1) / mh) + 7) / 8
               def blocks_h = (((hVal * vs + mv - 1) / mv) + 7) / 8
               if ss == 0 && se > 0 {
                  ;; Sequential scan of one component: DC and AC per block.
                  def dc_tbl = _jpeg_huff_ptr(data, dc_off, dc_len)
                  def ac_tbl = dc_tbl ? _jpeg_huff_ptr(data, ac_off, ac_len) : 0
                  if !dc_tbl || !ac_tbl {
                     if dc_tbl { free(dc_tbl) }
                     free(planes.get(0), planes.get(1), planes.get(2), planes.get(3))
                     _jpeg_prog_free_component_info(comp_info, cord)
                     return 0
                  }
                  def scan_result = _jpeg_seq_decode_raster(coeff, bw, min(blocks_w, bw), min(blocks_h, bh), dc_tbl, ac_tbl, scan_restart_interval, bs)
                  free(dc_tbl, ac_tbl)
                  bs = scan_result.get(1)
                  if !bool(scan_result.get(0)) || !_bs_at_marker(bs, scan_end) {
                     free(planes.get(0), planes.get(1), planes.get(2), planes.get(3))
                     _jpeg_prog_free_component_info(comp_info, cord)
                     return 0
                  }
               } elif ss > 0 {
                  def ah_tbl = _jpeg_huff_ptr(data, ac_off, ac_len)
                  if !ah_tbl {
                     free(planes.get(0), planes.get(1), planes.get(2), planes.get(3))
                     _jpeg_prog_free_component_info(comp_info, cord)
                     return 0
                  }
                  def scan_result = _jpeg_prog_decode_ac_raster(coeff, bw, min(blocks_w, bw), min(blocks_h, bh), ss, se, ah, al, ah_tbl, scan_restart_interval, bs)
                  free(ah_tbl)
                  bs = scan_result.get(1)
                  if !bool(scan_result.get(0)) || !_bs_at_marker(bs, scan_end) {
                     free(planes.get(0), planes.get(1), planes.get(2), planes.get(3))
                     _jpeg_prog_free_component_info(comp_info, cord)
                     return 0
                  }
               } else {
                  mut dc_tbl = 0
                  if ah == 0 {
                     dc_tbl = _jpeg_huff_ptr(data, dc_off, dc_len)
                     if !dc_tbl {
                        free(planes.get(0), planes.get(1), planes.get(2), planes.get(3))
                        _jpeg_prog_free_component_info(comp_info, cord)
                        return 0
                     }
                  }
                  def scan_result = _jpeg_prog_decode_dc_raster(coeff, bw, min(blocks_w, bw), min(blocks_h, bh), ah, al, dc_tbl, scan_restart_interval, bs)
                  if dc_tbl { free(dc_tbl) }
                  bs = scan_result.get(1)
                  if !bool(scan_result.get(0)) || !_bs_at_marker(bs, scan_end) {
                     free(planes.get(0), planes.get(1), planes.get(2), planes.get(3))
                     _jpeg_prog_free_component_info(comp_info, cord)
                     return 0
                  }
               }
            }
            cii += 1
         }
      }
      si += 1
   }
   def result = _jpeg_progressive_result(planes, plane_sz, wVal, hVal, mh, mv, cord, comp_info, qts, adobe)
   _jpeg_prog_free_component_info(comp_info, cord)
   result
}

def _JIDCT_CONST_BITS = 13
def _JIDCT_PASS1_BITS = 2
def _JIDCT_FIX_0_298631336 = 2446
def _JIDCT_FIX_0_390180644 = 3196
def _JIDCT_FIX_0_541196100 = 4433
def _JIDCT_FIX_0_765366865 = 6270
def _JIDCT_FIX_0_899976223 = 7373
def _JIDCT_FIX_1_175875602 = 9633
def _JIDCT_FIX_1_501321110 = 12299
def _JIDCT_FIX_1_847759065 = 15137
def _JIDCT_FIX_1_961570560 = 16069
def _JIDCT_FIX_2_053119869 = 16819
def _JIDCT_FIX_2_562915447 = 20995
def _JIDCT_FIX_3_072711026 = 25172

fn _jpeg_descale(int v, int n) int {
   if n <= 0 { return v }
   def add = 1 << (n - 1)
   if v >= 0 { return (v + add) >> n }
   -(((-v) + add) >> n)
}

fn _idct_has_ac(list cf) bool {
   mut ci = 1
   while ci < 64 {
      if cf.get(ci) != 0 { return true }
      ci += 1
   }
   false
}

fn _idct_store_sample(any out, int out_len, int plane_w, int off, int step_x, int step_y, int x, int y, int fv) any {
   def py, px = (off / plane_w) + y * step_y, (off % plane_w) + x * step_x
   mut dy = 0
   while dy < step_y {
      mut dx = 0
      while dx < step_x {
         def pidx = (py + dy) * plane_w + (px + dx)
         if pidx < out_len { store8(out, fv, pidx) }
         dx += 1
      }
      dy += 1
   }
   0
}

fn _idct_store_dc(list cf, list qt, any out, int out_len, int off, int step_x, int step_y, int plane_w) any {
   def dcv = cf.get(0) * qt.get(0)
   def fv = _c_u8(_jpeg_descale(dcv, 3) + 128)
   mut y = 0
   while y < 8 {
      mut x = 0
      while x < 8 {
         _idct_store_sample(out, out_len, plane_w, off, step_x, step_y, x, y, fv)
         x += 1
      }
      y += 1
   }
   0
}

def _DCT_BASIS = [5793, 8035, 7568, 6811, 5793, 4551, 3135, 1598, 5793, 6811, 3135, -1598, -5793, -8035, -7568, -4551, 5793, 4551, -3135, -8035, -5793, 1598, 7568, 6811, 5793, 1598, -7568, -4551, 5793, 6811, -3135, -8035, 5793, -1598, -7568, 4551, 5793, -6811, -3135, 8035, 5793, -4551, -3135, 8035, -5793, -1598, 7568, -6811, 5793, -6811, 3135, 1598, -5793, 8035, -7568, 4551, 5793, -8035, 7568, -6811, 5793, -4551, 3135, -1598]

fn _idct(list cf, list qt, any out, int out_len, int off, int step_x, int step_y, int plane_w, list blk, list natural) any {
   if !_idct_has_ac(cf) {
      _idct_store_dc(cf, qt, out, out_len, off, step_x, step_y, plane_w)
      return 0
   }
   mut k = 0
   while k < 64 {
      def at = int(_ZZ.get(k))
      natural[at] = int(cf.get(k)) * int(qt.get(k))
      k += 1
   }
   mut v = 0
   while v < 8 {
      mut x = 0
      while x < 8 {
         mut int acc = 0
         mut u = 0
         while u < 8 {
            acc += int(natural.get(v*8+u)) * int(_DCT_BASIS.get(x*8+u))
            u += 1
         }
         blk[v*8+x] = acc
         x += 1
      }
      v += 1
   }
   mut y = 0
   while y < 8 {
      mut x = 0
      while x < 8 {
         mut int acc = 0
         mut v2 = 0
         while v2 < 8 {
            acc += int(blk.get(v2*8+x)) * int(_DCT_BASIS.get(y*8+v2))
            v2 += 1
         }
         _idct_store_sample(out, out_len, plane_w, off, step_x, step_y, x, y, _c_u8(((acc + 134217728) >> 28) + 128))
         x += 1
      }
      y += 1
   }
   0
}

;; Straight-line 64-bit dot product avoids the native backend's incorrect
;; loop-carried integer accumulator lowering for high-amplitude CMYK blocks.
fn _idct_dot8(list values, int value_off, int value_step, int basis_off) i64 {
   __any_to_i64(values.get(value_off)) * __any_to_i64(_DCT_BASIS.get(basis_off)) +
   __any_to_i64(values.get(value_off + value_step)) * __any_to_i64(_DCT_BASIS.get(basis_off + 1)) +
   __any_to_i64(values.get(value_off + value_step*2)) * __any_to_i64(_DCT_BASIS.get(basis_off + 2)) +
   __any_to_i64(values.get(value_off + value_step*3)) * __any_to_i64(_DCT_BASIS.get(basis_off + 3)) +
   __any_to_i64(values.get(value_off + value_step*4)) * __any_to_i64(_DCT_BASIS.get(basis_off + 4)) +
   __any_to_i64(values.get(value_off + value_step*5)) * __any_to_i64(_DCT_BASIS.get(basis_off + 5)) +
   __any_to_i64(values.get(value_off + value_step*6)) * __any_to_i64(_DCT_BASIS.get(basis_off + 6)) +
   __any_to_i64(values.get(value_off + value_step*7)) * __any_to_i64(_DCT_BASIS.get(basis_off + 7))
}

fn _idct_fast(list cf, list qt, any out, int out_len, int off, int step_x, int step_y, int plane_w, list blk, list natural) any {
   if !_idct_has_ac(cf) {
      _idct_store_dc(cf, qt, out, out_len, off, step_x, step_y, plane_w)
      return 0
   }
   mut k = 0
   while k < 64 {
      def at = int(_ZZ.get(k))
      natural[at] = int(cf.get(k)) * int(qt.get(k))
      k += 1
   }
   mut v = 0
   while v < 8 {
      mut x = 0
      while x < 8 {
         blk[v*8+x] = _idct_dot8(natural, v*8, 1, x*8)
         x += 1
      }
      v += 1
   }
   mut y = 0
   while y < 8 {
      mut x = 0
      while x < 8 {
         def acc = _idct_dot8(blk, x, 8, y*8)
         _idct_store_sample(out, out_len, plane_w, off, step_x, step_y, x, y, _c_u8(((acc + 134217728) >> 28) + 128))
         x += 1
      }
      y += 1
   }
   0
}

mut any _J_BASIS_BUF = 0
mut any _J_ZZ_BUF = 0

fn _jpeg_basis_buf() int {
   if _J_BASIS_BUF != 0 { return int(_J_BASIS_BUF) }
   def b = i64buf_new(64)
   if !b { return 0 }
   mut i = 0
   while i < 64 {
      def int v = _DCT_BASIS.get(i)
      i64buf_store(b, i, v)
      i += 1
   }
   _J_BASIS_BUF = b
   int(b)
}

fn _jpeg_zz_buf() int {
   if _J_ZZ_BUF != 0 { return int(_J_ZZ_BUF) }
   def b = i64buf_new(64)
   if !b { return 0 }
   mut i = 0
   while i < 64 {
      def int v = _ZZ.get(i)
      i64buf_store(b, i, v)
      i += 1
   }
   _J_ZZ_BUF = b
   int(b)
}

fn _idct_dot8_buf(int values, int value_off, int value_step, int basis, int basis_off) int {
   load64_i(values, value_off * 8) * load64_i(basis, basis_off * 8) +
   load64_i(values, (value_off + value_step) * 8) * load64_i(basis, (basis_off + 1) * 8) +
   load64_i(values, (value_off + value_step * 2) * 8) * load64_i(basis, (basis_off + 2) * 8) +
   load64_i(values, (value_off + value_step * 3) * 8) * load64_i(basis, (basis_off + 3) * 8) +
   load64_i(values, (value_off + value_step * 4) * 8) * load64_i(basis, (basis_off + 4) * 8) +
   load64_i(values, (value_off + value_step * 5) * 8) * load64_i(basis, (basis_off + 5) * 8) +
   load64_i(values, (value_off + value_step * 6) * 8) * load64_i(basis, (basis_off + 6) * 8) +
   load64_i(values, (value_off + value_step * 7) * 8) * load64_i(basis, (basis_off + 7) * 8)
}

fn _idct_fast_buf(int cf, int qt, int has_ac, int out, int out_len, int off, int step_x, int step_y, int plane_w, int blk, int natural, int basis, int zz) {
   def int base_y = off / plane_w
   def int base_x = off % plane_w
   if has_ac == 0 {
      def int dcv = load64_i(cf, 0) * load64_i(qt, 0)
      def int fv = _c_u8(_jpeg_descale(dcv, 3) + 128)
      if step_x == 1 && step_y == 1 {
         mut int y = 0
         while y < 8 {
            def int row_off = (base_y + y) * plane_w + base_x
            if row_off + 7 < out_len {
               mut int x = 0
               while x < 8 { store8(out, fv, row_off + x) x += 1 }
            }
            y += 1
         }
      } else {
         mut int y = 0
         while y < 8 {
            mut int x = 0
            while x < 8 {
               _idct_store_sample(out, out_len, plane_w, off, step_x, step_y, x, y, fv)
               x += 1
            }
            y += 1
         }
      }
      return
   }
   mut int k = 0
   while k < 64 {
      def int at = load64_i(zz, k * 8)
      store64_i(natural, load64_i(cf, k * 8) * load64_i(qt, k * 8), at * 8)
      k += 1
   }
   mut int v = 0
   while v < 8 {
      def int v8 = v * 8
      mut int x = 0
      while x < 8 {
         store64_i(blk, _idct_dot8_buf(natural, v8, 1, basis, x * 8), (v8 + x) * 8)
         x += 1
      }
      v += 1
   }
   if step_x == 1 && step_y == 1 {
      mut int y = 0
      while y < 8 {
         def int y8 = y * 8
         def int row_off = (base_y + y) * plane_w + base_x
         mut int x = 0
         while x < 8 {
            def int acc = _idct_dot8_buf(blk, x, 8, basis, y8)
            def int pidx = row_off + x
            if pidx < out_len { store8(out, _c_u8(((acc + 134217728) >> 28) + 128), pidx) }
            x += 1
         }
         y += 1
      }
   } else {
      mut int y = 0
      while y < 8 {
         def int y8 = y * 8
         mut int x = 0
         while x < 8 {
            def int acc = _idct_dot8_buf(blk, x, 8, basis, y8)
            _idct_store_sample(out, out_len, plane_w, off, step_x, step_y, x, y, _c_u8(((acc + 134217728) >> 28) + 128))
            x += 1
         }
         y += 1
      }
   }
}

fn _d_du_fast(int fbs, int dh, int ah, int qt, int pdc, int plane, int plane_len, int off, int step_x, int step_y, int pw, int cf, int blk, int natural, int basis, int zz) int {
   def int sz = _fbs_huff(dh, fbs)
   if sz < 0 { return pdc }
   def int bits = _fbs_bits(fbs, sz)
   if load64_i(fbs, 48) != 0 { return pdc }
   def int ndc = pdc + _d_cf(sz, bits)
   store64_i(cf, ndc, 0)
   mut int iC = 1
   while iC < 64 {
      store64_i(cf, 0, iC * 8)
      iC += 1
   }
   mut int has_ac = 0
   mut int jI = 1
   while jI < 64 {
      def int sym = _fbs_huff(ah, fbs)
      if sym < 0 { break }
      def int run = sym >> 4
      def int asz = sym & 15
      if asz == 0 {
         if run == 15 {
            jI += 16
            if jI > 64 { store64_i(fbs, 1, 48) return ndc }
         } else {
            break
         }
      } else {
         jI += run
         if jI > 63 { store64_i(fbs, 1, 48) return ndc }
         def int bV = _fbs_bits(fbs, asz)
         if load64_i(fbs, 48) != 0 { return ndc }
         def int cv = _d_cf(asz, bV)
         if cv != 0 { has_ac = 1 }
         store64_i(cf, cv, jI * 8)
         jI += 1
      }
   }
   _idct_fast_buf(cf, qt, has_ac, plane, plane_len, off, step_x, step_y, pw, blk, natural, basis, zz)
   ndc
}

fn _d_du(list bs, any dh, any ah, any qt, int pdc, any plane, int plane_len, int off, int step_x, int step_y, int pw, list cf, list blk, list natural) list {
   def sz_res = _h_dec(dh, bs)
   def sz = sz_res.get(0)
   def bs2 = sz_res.get(1)
   if sz < 0 {
      return [bs2.get(0), bs2.get(1), bs2.get(2), bs2.get(3), pdc, bs2.get(5, 0)]
   }
   def bits_res = _bs_gbs(bs2, sz)
   def bits = bits_res.get(0)
   def bs3 = bits_res.get(1)
   def d_val = _d_cf(sz, bits)
   def ndc = pdc + d_val
   def bs4 = [bs3.get(0), bs3.get(1), bs3.get(2), bs3.get(3), ndc, bs3.get(5, 0)]
   cf[0] = ndc
   mut iC = 1
   while iC < 64 {
      cf[iC] = 0
      iC += 1
   }
   mut jI = 1
   mut bs5 = bs4
   while jI < 64 {
      def sym_res = _h_dec(ah, bs5)
      def sym = sym_res.get(0)
      def bs6 = sym_res.get(1)
      if sym < 0 {
         break
      }
      bs5 = bs6
      def run = sym >> 4
      def asz = sym & 15
      if asz == 0 {
         if run == 15 { jI += 16 if jI > 64 { return [bs5.get(0), bs5.get(1), bs5.get(2), bs5.get(3), ndc, 1] } } else { break }
      } else {
         jI += run
         ;; A nonzero coefficient after a run past index 63 is malformed;
         ;; falling out of the loop decoded the block anyway.
         if jI > 63 { return [bs5.get(0), bs5.get(1), bs5.get(2), bs5.get(3), ndc, 1] }
         if jI < 64 {
            def bV_res = _bs_gbs(bs6, asz)
            def bV = bV_res.get(0)
            def bs7 = bV_res.get(1)
            def at = int(jI)
            if at >= 64 { return [bs6.get(0), bs6.get(1), bs6.get(2), bs6.get(3), ndc, 1] }
            cf[at] = _d_cf(asz, bV)
            jI += 1
            bs5 = bs7
         }
      }
   }
   _idct_fast(cf, qt, plane, plane_len, off, step_x, step_y, pw, blk, natural)
   bs5
}

fn _jpeg_object_list(int n) list {
   mut list<any> out = list(n)
   mut i = 0
   while i < n { out = out.append(0) i += 1 }
   out
}

fn _jpeg_parse_headers(any data) any {
   mut wVal, hVal = 0, 0
   mut ncVal = 0
   mut ssVal = 0
   mut ptr = 2
   mut qts = _jpeg_object_list(16)
   ;; Store DC tables at keys 0..3 and AC tables at keys 4..7.
   mut huff_tables = _jpeg_object_list(8)
   ;; Progressive scans retain offsets into the original DHT segments rather
   ;; than nested Huffman lists, so later DHT redefinitions cannot invalidate
   ;; an earlier scan's table.
   mut huff_offsets = _jpeg_object_list(10)
   mut huff_lengths = _jpeg_object_list(11)
   mut cidMap = _jpeg_object_list(256)
   mut cord = list(0)
   mut scan = list(0)
   mut scan_list = list(0)
   mut is_prog = false
   mut mh = 1
   mut mv = 1
   mut restart_interval = 0
   mut adobe = -1
   mut progression = 0
   mut seen_eoi = false
   defer { if progression { free(progression) } }
   while ptr < (data.len - 1) {
      if load8(data, ptr) != 255 { return 0 }
      while ptr+1 < data.len && load8(data,ptr+1)==255 { ptr += 1 }
      if ptr+1 >= data.len { return 0 }
      def mark = (load8(data, ptr) << 8) | load8(data, (ptr + 1))
      ptr += 2
      if mark == 0xFFD9 { seen_eoi = true break }
      if ptr+1 >= data.len { return 0 }
      def sl = (load8(data, ptr) << 8) | load8(data, (ptr + 1))
      if sl < 2 || (ptr + sl) > data.len { return 0 }
      def soff = ptr + 2
      if mark == 0xFFC0 || mark == 0xFFC2 {
         if sl < 8 || cord.len || load8(data,soff)!=8 { return 0 }
         if mark == 0xFFC2 {
            is_prog = true
            progression = malloc(256 * 64 + 32)
            if !progression { return 0 }
            mut pi = 0
            while pi < 256 * 64 { store8(progression, 255, pi) pi += 1 }
         }
         hVal, wVal = (load8(data, (soff + 1)) << 8) | load8(data, (soff + 2)), (load8(data, (soff + 3)) << 8) | load8(data, (soff + 4))
         if wVal > 16384 || hVal > 16384 || wVal == 0 || hVal == 0 { return 0 }
         ncVal = load8(data, (soff + 5))
         if (ncVal != 1 && ncVal != 3 && ncVal != 4) || sl != 8+3*ncVal || wVal*hVal>16777216 { return 0 }
         mut kC = 0
         while kC < ncVal {
            def idV = load8(data, (soff + 6 + kC * 3))
            def sV = load8(data, (soff + 7 + kC * 3))
            def qV = load8(data, (soff + 8 + kC * 3))
            def hsV = sV >> 4
            def vsV = sV & 15
            if hsV<1 || hsV>4 || vsV<1 || vsV>4 || qV>3 || is_list(cidMap.get(idV)) { return 0 }
            if hsV > mh { mh = hsV }
            if vsV > mv { mv = vsV }
            mut dobj = list(5)
            dobj = dobj.append(qV)
            dobj = dobj.append(hsV)
            dobj = dobj.append(vsV)
            dobj = dobj.append(0)
            dobj = dobj.append(0)
            cidMap[idV] = dobj
            cord = cord.append(idV)
            kC += 1
         }
         mut sample_blocks = 0
         mut kV = 0
         while kV < ncVal {
            def ciV = cord.get(kV)
            def component = cidMap.get(ciV)
            def chs = int(component.get(1))
            def cvs = int(component.get(2))
            if mh % chs != 0 || mv % cvs != 0 { return 0 }
            sample_blocks += chs * cvs
            kV += 1
         }
         if sample_blocks > 10 { return 0 }
      } elif mark == 0xFFDB {
         mut qoff = soff
         while qoff < (soff + sl - 2) {
            def spec = load8(data,qoff)
            def qid = spec & 15
            def precision = spec >> 4
            if qid>3 || precision>1 || qoff+1+64*(precision+1)>ptr+sl { return 0 }
            qoff += 1
            mut qtl = list(64)
            mut kq = 0
            while kq < 64 {
               mut value = load8(data,qoff+kq*(precision+1))
               if precision { value = (value<<8)|load8(data,qoff+2*kq+1) }
               if !value { return 0 }
               qtl = qtl.append(value)
               kq += 1
            }
            qoff += 64*(precision+1)
            qts[qid] = qtl
         }
      } elif mark == 0xFFC4 {
         mut hoff = soff
         while hoff < (soff + sl - 2) {
            def tiV = load8(data, hoff)
            def tcV = tiV >> 4
            def tidV = tiV & 15
            if tcV>1 || tidV>3 || hoff+17>ptr+sl { return 0 }
            def table_offset = hoff
            def h_res = _h_parse(data, (hoff + 1))
            if h_res.len != 2 || hoff+1+int(h_res.get(1))>ptr+sl { return 0 }
            def table_length = 1 + int(h_res.get(1))
            hoff += table_length
            if tcV == 0 { huff_tables[tidV] = h_res.get(0) } else { huff_tables[tidV + 4] = h_res.get(0) }
            if tcV == 0 { huff_offsets[tidV] = table_offset huff_lengths[tidV] = table_length } else { huff_offsets[tidV + 4] = table_offset huff_lengths[tidV + 4] = table_length }
         }
      } elif mark == 0xFFEE {
         if sl>=14 && load8(data,soff)==65 && load8(data,soff+1)==100 && load8(data,soff+2)==111 && load8(data,soff+3)==98 && load8(data,soff+4)==101 { adobe = load8(data,soff+11) }
      } elif mark == 0xFFDD {
         if sl != 4 { return 0 }
         restart_interval = (load8(data, soff) << 8) | load8(data, (soff + 1))
      } elif mark == 0xFFDA {
         scan = list(4)
         mut scan_meta = list(0)
         if sl<6 || !cord.len { return 0 }
         def countC = load8(data, soff)
         if countC<1 || countC>ncVal || sl!=6+2*countC { return 0 }
         mut sidx = 0
         while sidx < countC {
            def sid = load8(data, (soff + 1 + sidx * 2))
            def tiv = load8(data, (soff + 2 + sidx * 2))
            def dobj = cidMap.get(sid)
            if !is_list(dobj) || (tiv>>4)>3 || (tiv&15)>3 { return 0 }
            if !is_list(qts.get(int(dobj.get(0)), 0)) { return 0 }
            if !is_prog && (!is_list(huff_tables.get(tiv >> 4, 0)) || !is_list(huff_tables.get((tiv & 15) + 4, 0))) { return 0 }
            if is_list(dobj) {
               dobj[3] = (tiv >> 4)
               dobj[4] = (tiv & 15)
            }
            scan = scan.append(sid)
            mut sm = list(0)
            sm = sm.append(sid)
            sm = sm.append(tiv >> 4)
            sm = sm.append(tiv & 15)
            ;; Capture the DHT definitions as binary strings; decode builds a
            ;; fresh canonical tree for each scan from these immutable bytes.
            def dc_key = tiv >> 4
            def ac_key = (tiv & 15) + 4
            sm = sm.append([huff_offsets.get(dc_key, 0), huff_lengths.get(dc_key, 0)])
            sm = sm.append([huff_offsets.get(ac_key, 0), huff_lengths.get(ac_key, 0)])
            scan_meta = scan_meta.append(sm)
            sidx += 1
         }
         ssVal = (soff + sl - 2)
         if is_prog {
            def scan_ss, scan_se = load8(data, (soff + 1 + countC * 2)), load8(data, (soff + 2 + countC * 2))
            def scan_ahal = load8(data, (soff + 3 + countC * 2))
            def scan_ah, scan_al = scan_ahal >> 4, scan_ahal & 15
            if !progression || scan_ss > scan_se || scan_se > 63 || scan_ah > 13 || scan_al > 13 || (scan_ah != 0 && scan_ah != scan_al + 1) { return 0 }
            if (scan_ss == 0 && scan_se != 0) || (scan_ss > 0 && countC != 1) { return 0 }
            mut sidx = 0
            while sidx < countC {
               def sid = scan.get(sidx)
               mut k = scan_ss
               while k <= scan_se {
                  def state_off = sid * 64 + k
                  def prior_al = load8(progression, state_off)
                  if (scan_ah == 0 && prior_al != 255) || (scan_ah != 0 && prior_al != scan_ah) { return 0 }
                  store8(progression, scan_al, state_off)
                  k += 1
               }
               sidx += 1
            }
            mut rec = list(0)
            rec = rec.append(ssVal)
            rec = rec.append(_jpeg_find_next_marker(data, ssVal))
            rec = rec.append(scan)
            rec = rec.append(scan_meta)
            rec = rec.append(scan_ss)
            rec = rec.append(scan_se)
            rec = rec.append(scan_ah)
            rec = rec.append(scan_al)
            rec = rec.append(restart_interval)
            scan_list = scan_list.append(rec)
            ptr = _jpeg_find_next_marker(data, ssVal)
            continue
         }
         ;; Sequential (baseline/extended) data: a single scan holding every
         ;; component keeps the fast interleaved path. A frame split into
         ;; several scans (one per component, or Y then Cb+Cr) is decoded
         ;; scan by scan through the coefficient path below; stopping at the
         ;; first SOS decoded only its components.
         if scan_list.len == 0 && countC == cord.len { break }
         def seq_ss, seq_se = load8(data, (soff + 1 + countC * 2)), load8(data, (soff + 2 + countC * 2))
         if seq_ss != 0 || seq_se != 63 || load8(data, (soff + 3 + countC * 2)) != 0 { return 0 }
         mut seq_rec = list(0)
         seq_rec = seq_rec.append(ssVal)
         seq_rec = seq_rec.append(_jpeg_find_next_marker(data, ssVal))
         seq_rec = seq_rec.append(scan)
         seq_rec = seq_rec.append(scan_meta)
         seq_rec = seq_rec.append(0)
         seq_rec = seq_rec.append(63)
         seq_rec = seq_rec.append(0)
         seq_rec = seq_rec.append(0)
         seq_rec = seq_rec.append(restart_interval)
         scan_list = scan_list.append(seq_rec)
         ptr = _jpeg_find_next_marker(data, ssVal)
         continue
      }
      ptr = (soff + sl - 2)
   }
   if !is_prog && scan_list.len > 0 {
      ;; Every component of a multi-scan sequential frame appears in exactly
      ;; one scan, and the stream must reach EOI.
      if !seen_eoi { return 0 }
      def seen_comp = zalloc(256)
      if !seen_comp { return 0 }
      mut covered = 0
      mut dup = false
      mut li = 0
      while li < scan_list.len {
         def comps_l = scan_list.get(li).get(2)
         mut cj = 0
         while cj < comps_l.len {
            def sid = int(comps_l.get(cj))
            if load8(seen_comp, sid) { dup = true }
            store8(seen_comp, 1, sid)
            covered += 1
            cj += 1
         }
         li += 1
      }
      free(seen_comp)
      if dup || covered != cord.len { return 0 }
   }
   if is_prog {
      if !seen_eoi || scan_list.len == 0 { return 0 }
      mut ci = 0
      while ci < cord.len {
         def sid = cord.get(ci)
         if load8(progression, sid * 64) == 255 { return 0 }
         ci += 1
      }
   }
   [wVal, hVal, ncVal, ssVal, qts, huff_tables, huff_tables, cidMap, cord, scan, scan_list, is_prog, mh, mv, restart_interval, adobe, huff_offsets, huff_lengths]
}

fn decode(any data) any {
   "Decodes a baseline JPEG byte string into an image dictionary."
   if !is_str(data) || data.len < 4 { return 0 }
   if load8(data, 0) != 255 || load8(data, 1) != 216 { return 0 }
   def parsed = _jpeg_parse_headers(data)
   if !parsed { return 0 }
   def wVal, hVal = int(parsed.get(0, 0)), int(parsed.get(1, 0))
   def ssVal = int(parsed.get(3, 0))
   def qts, hdc = parsed.get(4), parsed.get(5)
   def hac, cidMap = parsed.get(6), parsed.get(7)
   def cord, scan = parsed.get(8), parsed.get(9)
   def scan_list = parsed.get(10)
   def is_prog = parsed.get(11)
   def mh, mv = int(parsed.get(12, 1)), int(parsed.get(13, 1))
   def restart_interval = int(parsed.get(14, 0))
   def adobe = int(parsed.get(15, -1))
   def huff_offsets = parsed.get(16)
   def huff_lengths = parsed.get(17)
   if cord.len != 1 && cord.len != 3 && cord.len != 4 { return 0 }
   if cord.len == 4 && adobe != 0 && adobe != 2 { return 0 }
   ;; Progressive frames and sequential frames split over several scans share
   ;; the coefficient path: each scan decodes over its components' rasters.
   if is_prog || scan_list.len > 0 { return _jpeg_decode_progressive(data, wVal, hVal, mh, mv, qts, hdc, hac, cidMap, cord, scan_list, restart_interval, adobe) }
   if wVal == 0 || hVal == 0 || ssVal == 0 { return 0 }
   def tpx = wVal * hVal
   def mcu_w, mcu_h = mh * 8, mv * 8
   def padded_w, padded_h = ((wVal + mcu_w - 1) / mcu_w) * mcu_w, ((hVal + mcu_h - 1) / mcu_h) * mcu_h
   def tpx_pad = padded_w * padded_h
   mut plane_sz = tpx
   if tpx_pad > tpx { plane_sz = tpx_pad }
   def planes = _jpeg_alloc_planes(plane_sz)
   if !planes { return 0 }
   def cyB, ccbB = planes.get(0), planes.get(1)
   def ccrB = planes.get(2)
   def ckB = planes.get(3)
   ;; Build one 10-bit LUT Huffman table per DHT slot and flat i64buf quant
   ;; tables once per image, reused across all MCUs.
   def fast_huff = i64buf_new(8)
   def fast_qt = i64buf_new(4)
   def fbs = _fbs_init(data, ssVal)
   def cf_buf = i64buf_new(64)
   def blk_buf = i64buf_new(64)
   def nat_buf = i64buf_new(64)
   def basis_buf = _jpeg_basis_buf()
   def zz_buf = _jpeg_zz_buf()
   if !fast_huff || !fast_qt || !fbs || !cf_buf || !blk_buf || !nat_buf || !basis_buf || !zz_buf {
      free(cyB, ccbB, ccrB, ckB)
      return 0
   }
   mut hi = 0
   while hi < 8 { i64buf_store(fast_huff, hi, 0) hi += 1 }
   mut qi = 0
   while qi < 4 { i64buf_store(fast_qt, qi, 0) qi += 1 }
   defer {
      mut fi = 0
      while fi < 8 {
         def ht = i64buf_load(fast_huff, fi)
         if ht != 0 { free(ht) }
         fi += 1
      }
   }
   hi = 0
   while hi < 8 {
      def ho = int(huff_offsets.get(hi, 0))
      def hl = int(huff_lengths.get(hi, 0))
      if hl >= 18 {
         def ht = _jpeg_huff_ptr(data, ho, hl)
         if !ht { free(cyB, ccbB, ccrB, ckB) return 0 }
         i64buf_store(fast_huff, hi, int(ht))
      }
      hi += 1
   }
   qi = 0
   while qi < 4 {
      def ql = qts.get(qi, 0)
      if is_list(ql) && ql.len >= 64 {
         def qb = i64buf_new(64)
         if !qb { free(cyB, ccbB, ccrB, ckB) return 0 }
         mut kq = 0
         while kq < 64 {
            def int qv = ql.get(kq)
            i64buf_store(qb, kq, qv)
            kq += 1
         }
         i64buf_store(fast_qt, qi, int(qb))
      }
      qi += 1
   }
   ;; Precompute per-scan-component parameters outside the MCU loop.
   def scan_n = scan.len
   def sc_cid = i64buf_new(scan_n + 1)
   def sc_hs = i64buf_new(scan_n + 1)
   def sc_vs = i64buf_new(scan_n + 1)
   def sc_qt = i64buf_new(scan_n + 1)
   def sc_dh = i64buf_new(scan_n + 1)
   def sc_ah = i64buf_new(scan_n + 1)
   def sc_sx = i64buf_new(scan_n + 1)
   def sc_sy = i64buf_new(scan_n + 1)
   def sc_pl = i64buf_new(scan_n + 1)
   def sc_slot = i64buf_new(scan_n + 1)
   def pdcs = i64buf_new(4)
   if !sc_cid || !sc_hs || !sc_vs || !sc_qt || !sc_dh || !sc_ah || !sc_sx || !sc_sy || !sc_pl || !sc_slot || !pdcs {
      free(cyB, ccbB, ccrB, ckB)
      return 0
   }
   mut Yid = 1
   if cord.len > 0 { Yid = int(cord.get(0)) }
   mut Cbid = 2
   if cord.len > 1 { Cbid = int(cord.get(1)) }
   mut Kid = -1
   if cord.len == 4 { Kid = int(cord.get(3)) }
   mut pi = 0
   while pi < 4 { i64buf_store(pdcs, pi, 0) pi += 1 }
   mut si = 0
   while si < scan_n {
      def cid = int(scan.get(si))
      def dobj = cidMap.get(cid)
      if !is_list(dobj) { free(cyB, ccbB, ccrB, ckB) return 0 }
      def hsV = int(dobj.get(1))
      def vsV = int(dobj.get(2))
      def qtP = i64buf_load(fast_qt, int(dobj.get(0)))
      def dhP = i64buf_load(fast_huff, int(dobj.get(3)))
      def ahP = i64buf_load(fast_huff, int(dobj.get(4)) + 4)
      if qtP == 0 || dhP == 0 || ahP == 0 { free(cyB, ccbB, ccrB, ckB) return 0 }
      i64buf_store(sc_cid, si, cid)
      i64buf_store(sc_hs, si, hsV)
      i64buf_store(sc_vs, si, vsV)
      i64buf_store(sc_qt, si, qtP)
      i64buf_store(sc_dh, si, dhP)
      i64buf_store(sc_ah, si, ahP)
      i64buf_store(sc_sx, si, max(1, mh / max(1, hsV)))
      i64buf_store(sc_sy, si, max(1, mv / max(1, vsV)))
      if cid == Yid {
         i64buf_store(sc_pl, si, int(cyB))
         i64buf_store(sc_slot, si, 0)
      } elif cid == Cbid {
         i64buf_store(sc_pl, si, int(ccbB))
         i64buf_store(sc_slot, si, 1)
      } elif cid == Kid {
         i64buf_store(sc_pl, si, int(ckB))
         i64buf_store(sc_slot, si, 3)
      } else {
         i64buf_store(sc_pl, si, int(ccrB))
         i64buf_store(sc_slot, si, 2)
      }
      si += 1
   }
   def int fbs_i = int(fbs)
   def int cf_i = int(cf_buf)
   def int blk_i = int(blk_buf)
   def int nat_i = int(nat_buf)
   def int pdcs_i = int(pdcs)
   mut int mcu_count = 0
   mut int restart_seq = 0
   mut int mcy = 0
   while (mcy * 8 * mv) < hVal {
      mut int mcx = 0
      while (mcx * 8 * mh) < wVal {
         if restart_interval > 0 && mcu_count > 0 && (mcu_count % restart_interval) == 0 {
            if !_fbs_skip_restart(fbs_i, restart_seq) { free(cyB, ccbB, ccrB, ckB) return 0 }
            restart_seq = (restart_seq + 1) & 7
            store64_i(pdcs_i, 0, 0)
            store64_i(pdcs_i, 0, 8)
            store64_i(pdcs_i, 0, 16)
            store64_i(pdcs_i, 0, 24)
         }
         mut int sidx_l = 0
         while sidx_l < scan_n {
            def int hsV = i64buf_load(sc_hs, sidx_l)
            def int vsV = i64buf_load(sc_vs, sidx_l)
            def int qtV = i64buf_load(sc_qt, sidx_l)
            def int dhV = i64buf_load(sc_dh, sidx_l)
            def int ahV = i64buf_load(sc_ah, sidx_l)
            def int step_x = i64buf_load(sc_sx, sidx_l)
            def int step_y = i64buf_load(sc_sy, sidx_l)
            def int planeL = i64buf_load(sc_pl, sidx_l)
            def int slot = i64buf_load(sc_slot, sidx_l)
            mut int pdcV = load64_i(pdcs_i, slot * 8)
            mut int vb = 0
            while vb < vsV {
               mut int hb = 0
               while hb < hsV {
                  def int boff = (mcy * 8 * mv + vb * 8 * step_y) * padded_w + (mcx * 8 * mh + hb * 8 * step_x)
                  pdcV = _d_du_fast(fbs_i, dhV, ahV, qtV, pdcV, planeL, plane_sz, boff, step_x, step_y, padded_w, cf_i, blk_i, nat_i, basis_buf, zz_buf)
                  if load64_i(fbs_i, 48) != 0 { free(cyB, ccbB, ccrB, ckB) return 0 }
                  hb += 1
               }
               vb += 1
            }
            store64_i(pdcs_i, pdcV, slot * 8)
            sidx_l += 1
         }
         mcu_count += 1
         mcx += 1
      }
      mcy += 1
   }
   mut cbx = 1
   mut cby = 1
   mut crx = 1
   mut cry = 1
   if cord.len >= 3 {
      def cbinfo = cidMap.get(cord.get(1))
      def crinfo = cidMap.get(cord.get(2))
      cbx = mh / int(cbinfo.get(1))
      cby = mv / int(cbinfo.get(2))
      crx = mh / int(crinfo.get(1))
      cry = mv / int(crinfo.get(2))
   }
   def pix = _jpeg_planes_to_rgba(cyB, ccbB, ccrB, wVal, hVal, padded_w, cbx, cby, crx, cry, ckB, cord.len, adobe)
   def rd = _jpeg_image_result(pix, wVal, hVal)
   free(cyB, ccbB, ccrB, ckB)
   return rd
}

fn _mgb(any v) int {
   mut xV = (v < 0) ? -v : v
   mut nC = 0
   while xV > 0 {
      xV = xV >> 1
      nC += 1
   }
   return nC
}

fn _apb(int v, int n) int {
   if n == 0 { return 0 }
   if v < 0 { return v + (1 << n) - 1 }
   return v
}

fn _ebn() list {
   mut eb = list(3)
   eb = eb.append(0)
   eb = eb.append(0)
   eb = eb.append(list(1024))
   return eb
}

fn _eeb(list eb, int b) any {
   def bV = b & 255
   mut bL = eb.get(2)
   bL = bL.append(bV)
   if bV == 255 { bL = bL.append(0) }
   eb[2] = bL
   0
}

fn _epb(list eb, int b, int n) any {
   if n == 0 { return 0 }
   mut acc = eb.get(0)
   mut num = eb.get(1)
   mut iC = n
   while iC > 0 {
      iC -= 1
      acc = (acc << 1) | ((b >> iC) & 1)
      num += 1
      if num == 8 {
         _eeb(eb, acc)
         acc = 0
         num = 0
      }
   }
   eb[0] = acc
   eb[1] = num
   0
}

fn _ebf(list eb) any {
   if eb.get(1) > 0 {
      def acc = eb.get(0)
      def num = eb.get(1)
      def pushV = (acc << (8 - num)) | ((1 << (8 - num)) - 1)
      _eeb(eb, pushV)
      eb[0] = 0
      eb[1] = 0
   }
   0
}

mut any _FDCT_COS = 0
mut any _FDCT_TMP = 0
mut any _FDCT_BLK = 0
mut any _FDCT_NAT = 0

fn _fdct_ensure_tables() bool {
   if _FDCT_COS != 0 && _FDCT_TMP != 0 && _FDCT_BLK != 0 && _FDCT_NAT != 0 { return true }
   def ct = f64buf_new(64)
   def tmp = f64buf_new(64)
   def bf = f64buf_new(64)
   def nat = i64buf_new(64)
   if !ct || !tmp || !bf || !nat { return false }
   mut int ci = 0
   while ci < 64 {
      def int freq = ci / 8
      def int pos = ci % 8
      f64buf_store(ct, ci, cos(((2.0 * float(pos) + 1.0) * float(freq) * 3.141592653589793) / 16.0))
      ci += 1
   }
   _FDCT_COS = ct
   _FDCT_TMP = tmp
   _FDCT_BLK = bf
   _FDCT_NAT = nat
   true
}

fn _fdct(list blk, list qn) list {
   ;; Separable 2-D DCT-II using cached cosine/scratch tbufs: zero cos() calls
   ;; and zero intermediate list allocations per block.
   if !_fdct_ensure_tables() { return pbin.zero_list(64) }
   def ct = _FDCT_COS
   def tmp = _FDCT_TMP
   def bf = _FDCT_BLK
   def nat = _FDCT_NAT
   def int zz_buf = _jpeg_zz_buf()
   mut int bi = 0
   while bi < 64 {
      f64buf_store(bf, bi, float(blk.get(bi)))
      bi += 1
   }
   ;; tmp[v][x] = sum_y blk[y][x] * cos((2y+1) v pi / 16)
   mut int tv = 0
   while tv < 8 {
      def int cbase = tv * 8
      def int tbase = tv * 8
      mut int tx = 0
      while tx < 8 {
         mut acc = 0.0
         mut int ty = 0
         while ty < 8 {
            acc = acc + f64buf_load(bf, ty * 8 + tx) * f64buf_load(ct, cbase + ty)
            ty += 1
         }
         f64buf_store(tmp, tbase + tx, acc)
         tx += 1
      }
      tv += 1
   }
   mut int vL = 0
   while vL < 8 {
      def cv = (vL == 0) ? 0.707106 : 1.0
      def int rbase = vL * 8
      mut int uL = 0
      while uL < 8 {
         def int kbase = uL * 8
         mut sA = 0.0
         mut int xC = 0
         while xC < 8 {
            sA = sA + f64buf_load(tmp, rbase + xC) * f64buf_load(ct, kbase + xC)
            xC += 1
         }
         def cu = (uL == 0) ? 0.707106 : 1.0
         def int quant_index = rbase + uL
         def qv = float(qn.get(quant_index))
         def qv_safe = (qv == 0.0) ? 1.0 : qv
         def resF = (0.25 * cu * cv * sA) / qv_safe
         def int ri = int(resF >= 0.0 ? (resF + 0.5) : (resF - 0.5))
         i64buf_store(nat, quant_index, ri)
         uL += 1
      }
      vL += 1
   }
   mut zz = pbin.zero_list(64)
   mut int kI = 0
   while kI < 64 {
      zz[kI] = i64buf_load(nat, load64_i(zz_buf, kI * 8))
      kI += 1
   }
   return zz
}

fn _ebk(list eb, list zz, int pdc, list dm, list am) int {
   def dc = zz.get(0)
   def dff = dc - pdc
   def nb = _mgb(dff)
   _epb(eb, dm.get(0).get(nb), dm.get(1).get(nb))
   if nb > 0 { _epb(eb, _apb(dff, nb), nb) }
   mut run = 0
   mut iI = 1
   while iI < 64 {
      def cV = zz.get(iI)
      if cV == 0 { run += 1 } else {
         while run >= 16 {
            _epb(eb, am.get(0).get(0xF0), am.get(1).get(0xF0))
            run -= 16
         }
         def an = _mgb(cV)
         def sym = (run << 4) | an
         _epb(eb, am.get(0).get(sym), am.get(1).get(sym))
         _epb(eb, _apb(cV, an), an)
         run = 0
      }
      iI += 1
   }
   if run > 0 { _epb(eb, am.get(0).get(0), am.get(1).get(0)) }
   return dc
}

fn _jpeg_append_bytes(list out, list bytes) list {
   def n = bytes.len
   mut i = 0
   while i < n {
      out = out.append(bytes.get(i))
      i += 1
   }
   out
}

fn _jpeg_scaled_quant_tables(int qual) list {
   mut q1Val = qual
   if q1Val < 1 { q1Val = 1 }
   if q1Val > 100 { q1Val = 100 }
   def sc = (q1Val < 50) ? (5000 / q1Val) : (200 - q1Val * 2)
   mut qyn, qcn = list(64), list(64)
   mut iI = 0
   while iI < 64 {
      mut v1, v2 = (_QY.get(iI) * sc + 50) / 100, (_QC.get(iI) * sc + 50) / 100
      if v1 < 1 { v1 = 1 }
      if v1 > 255 { v1 = 255 }
      if v2 < 1 { v2 = 1 }
      if v2 > 255 { v2 = 255 }
      qyn, qcn = qyn.append(v1), qcn.append(v2)
      iI += 1
   }
   mut qyz, qcz = list(64), list(64)
   mut jI = 0
   while jI < 64 {
      qyz, qcz = qyz.append(qyn.get(_ZZ.get(jI))), qcz.append(qcn.get(_ZZ.get(jI)))
      jI += 1
   }
   [qyn, qcn, qyz, qcz]
}

fn _jpeg_append_quant_table(list out, int table_id, list qz) list {
   out = _jpeg_append_bytes(out, [255, 219, 0, 67, table_id])
   mut kQ = 0
   while kQ < 64 {
      out = out.append(qz.get(kQ))
      kQ += 1
   }
   out
}

fn _jpeg_append_huffman_table(list out, int table_class_id, list counts, list vals, int val_count) list {
   def seg_len = 3 + 16 + val_count
   out = _jpeg_append_bytes(out, [255, 196, (seg_len >> 8) & 255, seg_len & 255, table_class_id])
   mut kD = 0
   while kD < 16 {
      out = out.append(counts.get(kD))
      kD += 1
   }
   kD = 0
   while kD < val_count {
      out = out.append(vals.get(kD))
      kD += 1
   }
   out
}

fn _jpeg_append_sof0(list out, int wVal, int hVal) list {
   _jpeg_append_bytes(out, [
         255, 192, 0, 17, 8,
         (hVal >> 8), (hVal & 255), (wVal >> 8), (wVal & 255),
         3,
         1, 17, 0,
         2, 17, 1,
         3, 17, 1
      ])
}

fn _jpeg_append_scan_header(list out) list {
   _jpeg_append_bytes(out, [255, 218, 0, 12, 3, 1, 0, 2, 17, 3, 17, 0, 63, 0])
}

fn _jpeg_append_baseline_headers(list out, int wVal, int hVal, list qyz, list qcz) list {
   out = _jpeg_append_bytes(out, [
         255, 216,
         255, 224, 0, 16, 74, 70, 73, 70, 0, 1, 1, 1, 0, 72, 0, 72, 0, 0
      ])
   out = _jpeg_append_quant_table(out, 0, qyz)
   out = _jpeg_append_quant_table(out, 1, qcz)
   out = _jpeg_append_sof0(out, wVal, hVal)
   out = _jpeg_append_huffman_table(out, 0, _DCL, _VDC, 12)
   out = _jpeg_append_huffman_table(out, 16, _ACL, _VAL, 162)
   out = _jpeg_append_huffman_table(out, 1, _DCC, _VDC, 12)
   out = _jpeg_append_huffman_table(out, 17, _ACC, _VAC, 162)
   out = _jpeg_append_scan_header(out)
   out
}

fn _jpeg_sample_ycc_blocks(any dataV, int wVal, int hVal, int chV, int bx, int by) list {
   mut bYData = list(64)
   mut bCbData = list(64)
   mut bCrData = list(64)
   mut yI = 0
   while yI < 8 {
      mut xI = 0
      while xI < 8 {
         def px, py = ((bx + xI) < wVal) ? (bx + xI) : (wVal - 1), ((by + yI) < hVal) ? (by + yI) : (hVal - 1)
         def po = (py * wVal + px) * chV
         def rR = load8(dataV, po)
         mut rV, gV = rR, rR
         mut bV = rR
         if chV >= 3 { gV, bV = load8(dataV, (po + 1)), load8(dataV, (po + 2)) }
         if chV == 4 {
            def aV_raw = load8(dataV, (po + 3))
            def ai = aV_raw
            def bi = 255 - ai
            rV, gV = (rV * ai + 255 * bi) / 255, (gV * ai + 255 * bi) / 255
            bV = (bV * ai + 255 * bi) / 255
         }
         def yV = (rV * 306 + gV * 601 + bV * 117) / 1024 - 128
         def cbV = (rV * -173 + gV * -339 + bV * 512) / 1024
         def crV = (rV * 512 + gV * -429 + bV * -83) / 1024
         bYData = bYData.append(yV)
         bCbData = bCbData.append(cbV)
         bCrData = bCrData.append(crV)
         xI += 1
      }
      yI += 1
   }
   [bYData, bCbData, bCrData]
}

fn _jpeg_append_entropy_payload(list out, list eb) list {
   _ebf(eb)
   def fb = eb.get(2)
   def fb_n = fb.len
   mut kI = 0
   while kI < fb_n {
      out = out.append(fb.get(kI))
      kI += 1
   }
   out = out.append(255)
   out = out.append(217)
   out
}

fn _jpeg_bytes_from_list(list out) any {
   def resL = out.len
   def res_raw = malloc(resL + 32)
   if !res_raw { return 0 }
   def resP = init_str(res_raw, resL)
   mut rI = 0
   while rI < resL {
      store8(resP, out.get(rI), rI)
      rI += 1
   }
   resP
}

fn encode(any img, int qual=90) any {
   "Encodes an image dictionary into a baseline JPEG byte string."
   def wVal, hVal = img.get("width"), img.get("height")
   def dataV = img.get("data")
   def chV = img.get("channels", 4)
   def qtabs = _jpeg_scaled_quant_tables(qual)
   def qyn, qcn = qtabs.get(0), qtabs.get(1)
   def qyz, qcz = qtabs.get(2), qtabs.get(3)
   def dmY, dmC = _m_hm(_DCL, _VDC), _m_hm(_DCC, _VDC)
   def amY, amC = _m_hm(_ACL, _VAL), _m_hm(_ACC, _VAC)
   mut out = list(4096)
   out = _jpeg_append_baseline_headers(out, wVal, hVal, qyz, qcz)
   def eb = _ebn()
   mut d1, d2 = 0, 0
   mut d3 = 0
   mut by = 0
   while by < hVal {
      mut bx = 0
      while bx < wVal {
         def blocks = _jpeg_sample_ycc_blocks(dataV, wVal, hVal, chV, bx, by)
         d1, d2 = _ebk(eb, _fdct(blocks.get(0), qyn), d1, dmY, amY), _ebk(eb, _fdct(blocks.get(1), qcn), d2, dmC, amC)
         d3 = _ebk(eb, _fdct(blocks.get(2), qcn), d3, dmC, amC)
         bx += 8
      }
      by += 8
   }
   out = _jpeg_append_entropy_payload(out, eb)
   _jpeg_bytes_from_list(out)
}
