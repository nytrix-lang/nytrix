;; Keywords: sound vorbis ogg mdct floor residue codebook lsp
;; Ogg Vorbis I decoder in Nytrix. Reference: the Vorbis I specification
;; (Xiph.org) and stb_vorbis (public domain). Floor types 0 and 1, residue
;; types 0, 1 and 2, channel coupling and mixed block sizes are supported.
;; Output is 16-bit PCM. Chained streams decode only their first logical stream.
module core.os.sound.vorbis(open_bytes, read_range, decode_bytes, probe, last_error)
use core
use core.tbuf
use core.math (sin, cos, exp, pow, atan, sqrt)
use core.os.sound.source
use core.math.window as window
use core.math.transform.mdct as mdct
use core.checksum as csum
use core.math.parse.data.huffman as huffman

def f64 _PI = 3.14159265358979323846

;; Why the last open_bytes/decode_bytes call failed ("" after success).
;; A malformed stream fails as a whole: no silence or truncated PCM.
mut _last_error = ""

fn last_error() str { _last_error }

fn _fail(str msg) any {
   _last_error = msg
   0
}

@inline
fn _r(int p, int i) int { load64_i(p, i * 8) }

@inline
fn _w(int p, int i, int v) { store64_i(p, v, i * 8) }

@inline
fn _fr(int p, int i) float { load64_f64(p, i * 8) }

@inline
fn _fw(int p, int i, float v) { store64_f64(p, v, i * 8) }

fn _tag(any d, int at, str s) bool {
   if at < 0 || s.len > d.len - at { return false }
   mut i = 0
   while i < s.len {
      if load8(d, at + i) != load8(s, i) { return false }
      i += 1
   }
   true
}

fn _le(any d, int at, int n) int {
   mut v = 0
   mut i = n - 1
   while i >= 0 { v = (v << 8) | load8(d, at + i) i -= 1 }
   v
}

fn _ilog(int x) int {
   mut n = 0
   mut v = x
   while v > 0 { n += 1 v = v >> 1 }
   n
}

;; Bit reader slots: 0 position (bits), 1 sticky end-of-packet flag, 2 end (bits),
;; 3 setup budget words, 4 raw data pointer (int(ptr_add(d, 0))).
fn _rd(any d, any r, int n) int {
   if n <= 0 { return 0 }
   def int ri = int(r)
   def int pos = _r(ri, 0)
   def int end = _r(ri, 2)
   if n > 32 || pos + n > end {
      _w(ri, 1, 1)
      _w(ri, 0, end)
      return 0
   }
   def int dp = _r(ri, 4)
   if dp != 0 && n <= 24 && pos + 32 <= end {
      def int v = (load32(dp, pos >> 3) >> (pos & 7)) & ((1 << n) - 1)
      _w(ri, 0, pos + n)
      return v
   }
   mut int v = 0
   mut int got = 0
   mut int at = pos
   while got < n {
      def int sh = at & 7
      mut int take = 8 - sh
      if take > n - got { take = n - got }
      def int byte = dp != 0 ? load8(dp, at >> 3) : load8(d, at >> 3)
      v = v | (((byte >> sh) & ((1 << take) - 1)) << got)
      got += take
      at += take
   }
   _w(ri, 0, at)
   v
}

;; ---------------------------------------------------------------------------
;; Ogg demux: first Vorbis logical stream, packets assembled contiguously.
;; Every page is checked (version, CRC-32 over the page with the checksum
;; field zeroed, length); the Vorbis stream must start with BOS, number its
;; pages consecutively and set the continued flag exactly when a packet is
;; still open. Pages after its EOS (a chained stream) are ignored.

fn _page_crc_ok(any d, int at, int end) bool {
   mut crc = csum.crc_msb_update(0, d, at, 22, 32, 0x04c11db7)
   crc = csum.crc_msb_zeros(crc, 4, 32, 0x04c11db7)
   crc = csum.crc_msb_update(crc, d, at + 26, end - at - 26, 32, 0x04c11db7)
   crc == _le(d, at + 22, 4)
}

fn _demux(any d) any {
   ;; Pass 1: validate page structure and count lacing values.
   mut at = 0
   mut segs = 0
   while at < d.len {
      if at + 27 > d.len || !_tag(d, at, "OggS") { return _fail("truncated or misaligned Ogg page") }
      if load8(d, at + 4) != 0 { return _fail("unsupported Ogg page version") }
      def n = load8(d, at + 26)
      if at + 27 + n > d.len { return _fail("truncated Ogg segment table") }
      mut size = 0
      mut i = 0
      while i < n { size += load8(d, at + 27 + i) i += 1 }
      if at + 27 + n + size > d.len { return _fail("truncated Ogg page") }
      if !_page_crc_ok(d, at, at + 27 + n + size) { return _fail("Ogg page CRC mismatch") }
      segs += n
      at += 27 + n + size
   }
   def out = bytes(d.len + 1)
   def pstart = i64buf_new(segs + 1)
   def plen = i64buf_new(segs + 1)
   def pgran = i64buf_new(segs + 1)
   if !out || !pstart || !plen || !pgran { return _fail("out of memory demuxing Ogg") }
   mut written = 0
   mut np = 0
   mut serial = -1
   mut sequence = 0
   mut ended = false
   mut cur_start = 0
   at = 0
   while at < d.len {
      def n = load8(d, at + 26)
      mut size = 0
      mut i = 0
      while i < n { size += load8(d, at + 27 + i) i += 1 }
      def payload = at + 27 + n
      def flags = load8(d, at + 5)
      def page_serial = _le(d, at + 14, 4)
      if serial == -1 && (flags & 2) != 0 && size >= 7 &&
         load8(d, payload) == 1 && _tag(d, payload + 1, "vorbis") {
         serial = page_serial
         sequence = _le(d, at + 18, 4)
      }
      if page_serial == serial && !ended {
         if _le(d, at + 18, 4) != sequence { return _fail("Ogg page sequence gap") }
         sequence = (sequence + 1) & 0xffffffff
         def open_packet = written > cur_start
         if ((flags & 1) != 0) != open_packet { return _fail("Ogg continued-packet flag mismatch") }
         if np > 0 && (flags & 2) != 0 { return _fail("Ogg BOS flag inside the stream") }
         ;; Page payloads of one stream are contiguous: one copy per page.
         if size > 0 { memcpy(ptr_add(out, written), ptr_add(d, payload), size) }
         def before = np
         mut pos = written
         i = 0
         while i < n {
            def lace = load8(d, at + 27 + i)
            pos += lace
            if lace < 255 {
               _w(pstart, np, cur_start)
               _w(plen, np, pos - cur_start)
               _w(pgran, np, -1)
               np += 1
               cur_start = pos
            }
            i += 1
         }
         written = pos
         if np > before { _w(pgran, np - 1, _le(d, at + 6, 8)) }
         if (flags & 4) != 0 {
            ended = true
            if written > cur_start { return _fail("Ogg stream ends inside a packet") }
         }
      }
      at = payload + size
   }
   if serial == -1 { return _fail("no Vorbis stream") }
   if written > cur_start { return _fail("truncated final Vorbis packet") }
   if np < 3 { return _fail("missing Vorbis header packets") }
   {"data": out, "pstart": pstart, "plen": plen, "pgran": pgran, "count": np}
}

;; ---------------------------------------------------------------------------
;; Codebooks. A codebook is [dims, entries, tree, vq, lookup_type].

fn _unpack_float(int x) float {
   def mant = x & 0x1fffff
   def e = ((x & 0x7fe00000) >> 21) - 788
   mut v = float(mant) * pow(2.0, float(e))
   if (x & 0x80000000) != 0 { v = -v }
   v
}

fn _lookup1_values(int entries, int dims) int {
   mut r = 1
   while true {
      mut p = 1
      mut i = 0
      while i < dims && p <= entries { p = p * (r + 1) i += 1 }
      if p > entries { return r }
      r += 1
   }
   r
}

;; Setup-header memory budget. Codebook sizes come from attacker-controlled
;; 16/24-bit fields, so every allocation is checked against fixed caps, the
;; bits left in the setup packet, and a cumulative budget (bit reader slot 3
;; counts 8-byte words allocated for codebooks). Real encoders stay far below.
def _CB_MAX_ENTRIES = 1 << 20
def _CB_MAX_VALUES = 1 << 22
def _SETUP_BUDGET_WORDS = 1 << 24

fn _budget(any r, int words) bool {
   if words < 0 || words > _SETUP_BUDGET_WORDS - _r(r, 3) { return false }
   _w(r, 3, _r(r, 3) + words)
   true
}

fn _bits_left(any r) int { _r(r, 2) - _r(r, 0) }

fn _cb_parse(any d, any r) any {
   if _rd(d, r, 24) != 0x564342 { return 0 }
   def dims = _rd(d, r, 16)
   def entries = _rd(d, r, 24)
   if dims < 1 || entries < 1 || entries > _CB_MAX_ENTRIES { return 0 }
   if !_budget(r, entries) { return 0 }
   def lens = i64buf_new(entries)
   if !lens { return 0 }
   mut i = 0
   while i < entries { _w(lens, i, 0) i += 1 }
   if _rd(d, r, 1) != 0 {
      mut cur = _rd(d, r, 5) + 1
      i = 0
      while i < entries {
         def num = _rd(d, r, _ilog(entries - i))
         if num > entries - i || cur > 32 || _r(r, 1) != 0 { return 0 }
         mut j = 0
         while j < num { _w(lens, i + j, cur) j += 1 }
         i += num
         cur += 1
      }
   } else {
      def sparse = _rd(d, r, 1)
      ;; Each entry costs at least one (sparse) or five (dense) bits.
      if entries > _bits_left(r) / (sparse != 0 ? 1 : 5) { return 0 }
      i = 0
      while i < entries {
         if sparse != 0 {
            if _rd(d, r, 1) != 0 { _w(lens, i, _rd(d, r, 5) + 1) }
         } else { _w(lens, i, _rd(d, r, 5) + 1) }
         i += 1
      }
   }
   if _r(r, 1) != 0 { return 0 }
   ;; Codeword assignment (Vorbis I 3.2.1) building both a 10-bit fast LSB
   ;; lookup table (shared via core.math.parse.data.huffman) and a binary tree
   ;; fallback for codes longer than 10 bits.
   mut total = 2
   i = 0
   while i < entries { total += _r(lens, i) i += 1 }
   if !_budget(r, total * 2 + 4 + 34 + 1024) { return 0 }
   def tree = i64buf_new(total * 2 + 4)
   def lut = i64buf_new(1024)
   if !tree || !lut { return 0 }
   i = 0
   while i < total * 2 + 4 { _w(tree, i, 0) i += 1 }
   i = 0
   while i < 1024 { _w(lut, i, 0) i += 1 }
   def avail = i64buf_new(34)
   if !avail { return 0 }
   i = 0
   while i < 34 { _w(avail, i, 0) i += 1 }
   mut nodes = 1
   mut used = 0
   i = 0
   while i < entries {
      def cl = _r(lens, i)
      if cl > 0 {
         mut code = 0
         if used == 0 {
            mut y = 1
            while y <= cl { _w(avail, y, 1 << (32 - y)) y += 1 }
         } else {
            mut z = cl
            while z > 0 && _r(avail, z) == 0 { z -= 1 }
            if z == 0 { return 0 }
            def res = _r(avail, z)
            _w(avail, z, 0)
            code = res >> (32 - cl)
            mut y = cl
            while y > z { _w(avail, y, res + (1 << (32 - y))) y -= 1 }
         }
         used += 1
         if cl <= 10 { huffman.fill_fast_lsb_code(lut, 10, code, cl, i) }
         mut node = 0
         mut b = cl - 1
         while b >= 0 {
            def bit = (code >> b) & 1
            def slot = node * 2 + bit
            if b == 0 { _w(tree, slot, -(i + 1)) }
            else {
               mut nxt = _r(tree, slot)
               if nxt < 0 { return 0 }
               if nxt == 0 { nxt = nodes nodes += 1 _w(tree, slot, nxt) }
               node = nxt
            }
            b -= 1
         }
      }
      i += 1
   }
   ;; A single used entry of length 1 decodes with either bit value.
   if used == 1 {
      i = 0
      while i < entries && _r(lens, i) == 0 { i += 1 }
      _w(tree, 0, -(i + 1))
      _w(tree, 1, -(i + 1))
      def int only_ent = (1 << 32) | (i & 0xffffffff)
      mut int li = 0
      while li < 1024 { _w(lut, li, only_ent) li += 1 }
   }
   def lookup = _rd(d, r, 4)
   mut vq = 0
   if lookup > 2 { return 0 }
   if lookup != 0 {
      def minv = _unpack_float(_rd(d, r, 32))
      def delta = _unpack_float(_rd(d, r, 32))
      def vbits = _rd(d, r, 4) + 1
      def seq = _rd(d, r, 1)
      if entries > _CB_MAX_VALUES / dims { return 0 }
      def nvals = lookup == 1 ? _lookup1_values(entries, dims) : entries * dims
      ;; The multiplicands are stored in the packet: nvals * vbits bits.
      if nvals < 1 || nvals > _bits_left(r) / vbits { return 0 }
      if !_budget(r, nvals + 1 + entries * dims) { return 0 }
      def mult = i64buf_new(nvals + 1)
      if !mult { return 0 }
      i = 0
      while i < nvals { _w(mult, i, _rd(d, r, vbits)) i += 1 }
      if _r(r, 1) != 0 { return 0 }
      vq = f64buf_new(entries * dims)
      if !vq { return 0 }
      i = 0
      while i < entries {
         mut last = 0.0
         mut idiv = 1
         mut k = 0
         while k < dims {
            def moff = lookup == 1 ? (i / idiv) % nvals : i * dims + k
            def v = float(_r(mult, moff)) * delta + minv + last
            _fw(vq, i * dims + k, v)
            if seq != 0 { last = v }
            if lookup == 1 { idiv = idiv * nvals }
            k += 1
         }
         i += 1
      }
   }
   def meta = i64buf_new(6)
   if !meta { return 0 }
   _w(meta, 0, dims)
   _w(meta, 1, entries)
   _w(meta, 2, int(tree))
   _w(meta, 3, vq == 0 ? 0 : int(vq))
   _w(meta, 4, lookup)
   _w(meta, 5, int(lut))
   [meta, tree, vq, lut]
}

;; Fast Huffman decode using the 10-bit LSB LUT with binary-tree fallback.
fn _scalar_raw(int dp, int r, int cb) int {
   mut int pos = _r(r, 0)
   def int end = _r(r, 2)
   def int lut = _r(cb, 5)
   if lut != 0 && pos + 32 <= end {
      def int word = (load32(dp, pos >> 3) >> (pos & 7)) & 1023
      def int ent = _r(lut, word)
      if ent != 0 {
         _w(r, 0, pos + (ent >> 32))
         return ent & 0xffffffff
      }
   }
   def int tree = _r(cb, 2)
   mut int node = 0
   while true {
      if pos >= end { _w(r, 1, 1) _w(r, 0, end) return -1 }
      def int bit = (load8(dp, pos >> 3) >> (pos & 7)) & 1
      pos += 1
      def int c = _r(tree, node * 2 + bit)
      if c < 0 { _w(r, 0, pos) return -c - 1 }
      if c == 0 { _w(r, 0, pos) return -1 }
      node = c
   }
   -1
}

;; Returns the decoded entry or -1 on end of packet / invalid code.
fn _scalar(any d, any r, any cb) int {
   def int ri = int(r)
   def int dp = _r(ri, 4)
   if dp != 0 { return _scalar_raw(dp, ri, int(cb)) }
   _scalar_raw(int(ptr_add(d, 0)), ri, int(cb))
}

;; ---------------------------------------------------------------------------
;; Setup header.

fn _floor_parse(any d, any r, int ncb) any {
   def kind = _rd(d, r, 16)
   if kind == 0 {
      def order = _rd(d, r, 8)
      def rate = _rd(d, r, 16)
      def bark = _rd(d, r, 16)
      def abits = _rd(d, r, 6)
      def aoff = _rd(d, r, 8)
      def nb = _rd(d, r, 4) + 1
      mut books = []
      mut i = 0
      while i < nb {
         def b = _rd(d, r, 8)
         if b >= ncb { return 0 }
         books = books.append(b)
         i += 1
      }
      if order < 1 || bark < 1 || rate < 1 { return 0 }
      return [0, order, rate, bark, abits, aoff, books]
   }
   if kind != 1 { return 0 }
   def parts = _rd(d, r, 5)
   mut clist = []
   mut maxc = -1
   mut i = 0
   while i < parts {
      def c = _rd(d, r, 4)
      if c > maxc { maxc = c }
      clist = clist.append(c)
      i += 1
   }
   mut cdims = []
   mut csubs = []
   mut cmaster = []
   mut cbooks = []
   i = 0
   while i <= maxc {
      def dm = _rd(d, r, 3) + 1
      def sb = _rd(d, r, 2)
      mut master = 0
      if sb != 0 {
         master = _rd(d, r, 8)
         if master >= ncb { return 0 }
      }
      mut bl = []
      mut j = 0
      while j < (1 << sb) {
         def b = _rd(d, r, 8) - 1
         if b >= ncb { return 0 }
         bl = bl.append(b)
         j += 1
      }
      cdims = cdims.append(dm)
      csubs = csubs.append(sb)
      cmaster = cmaster.append(master)
      cbooks = cbooks.append(bl)
      i += 1
   }
   def mult = _rd(d, r, 2) + 1
   def rbits = _rd(d, r, 4)
   mut xs = [0, 1 << rbits]
   i = 0
   while i < parts {
      def dm = int(cdims[int(clist[i])])
      mut j = 0
      while j < dm { xs = xs.append(_rd(d, r, rbits)) j += 1 }
      i += 1
   }
   if _r(r, 1) != 0 || xs.len > 65 { return 0 }
   def n = xs.len
   def order = i64buf_new(n)
   def lowi = i64buf_new(n)
   def highi = i64buf_new(n)
   i = 0
   while i < n { _w(order, i, i) i += 1 }
   i = 1
   while i < n {
      def key = _r(order, i)
      mut j = i - 1
      while j >= 0 && int(xs[_r(order, j)]) > int(xs[key]) { _w(order, j + 1, _r(order, j)) j -= 1 }
      _w(order, j + 1, key)
      i += 1
   }
   i = 2
   while i < n {
      mut lo = 0
      mut hi = 1
      mut j = 0
      while j < i {
         def xj = int(xs[j])
         if xj < int(xs[i]) && xj > int(xs[lo]) { lo = j }
         if xj > int(xs[i]) && xj < int(xs[hi]) { hi = j }
         j += 1
      }
      _w(lowi, i, lo)
      _w(highi, i, hi)
      i += 1
   }
   def xsb = i64buf_new(n)
   i = 0
   while i < n { _w(xsb, i, int(xs[i])) i += 1 }
   [1, parts, clist, cdims, csubs, cmaster, cbooks, mult, rbits, xsb, order, lowi, highi, n]
}

fn _residue_parse(any d, any r, int ncb) any {
   def kind = _rd(d, r, 16)
   if kind > 2 { return 0 }
   def begin = _rd(d, r, 24)
   def end = _rd(d, r, 24)
   def psize = _rd(d, r, 24) + 1
   def nclass = _rd(d, r, 6) + 1
   def cbook = _rd(d, r, 8)
   if cbook >= ncb || end < begin { return 0 }
   mut cascade = []
   mut i = 0
   while i < nclass {
      mut hi = 0
      def lo = _rd(d, r, 3)
      if _rd(d, r, 1) != 0 { hi = _rd(d, r, 5) }
      cascade = cascade.append(hi * 8 + lo)
      i += 1
   }
   def books_flat = i64buf_new(nclass * 8)
   if !books_flat { return 0 }
   mut books = []
   i = 0
   while i < nclass {
      mut row = []
      mut j = 0
      while j < 8 {
         if (int(cascade[i]) & (1 << j)) != 0 {
            def b = _rd(d, r, 8)
            if b >= ncb { return 0 }
            row = row.append(b)
            _w(books_flat, i * 8 + j, b)
         } else {
            row = row.append(-1)
            _w(books_flat, i * 8 + j, -1)
         }
         j += 1
      }
      books = books.append(row)
      i += 1
   }
   [kind, begin, end, psize, nclass, cbook, books, books_flat]
}

fn _setup_parse(any d, int start, int len, int channels, any cbsout) any {
   def r = i64buf_new(6)
   if !r { return 0 }
   _w(r, 0, start * 8 + 56)
   _w(r, 1, 0)
   _w(r, 2, (start + len) * 8)
   _w(r, 3, 0)
   _w(r, 4, int(ptr_add(d, 0)))
   if load8(d, start) != 5 || !_tag(d, start + 1, "vorbis") { return 0 }
   def ncb = _rd(d, r, 8) + 1
   def cbs_flat = i64buf_new(ncb + 1)
   if !cbs_flat { return 0 }
   mut cbs = []
   mut keep = []
   mut i = 0
   while i < ncb {
      def cb = _cb_parse(d, r)
      if !cb { return 0 }
      cbs = cbs.append(cb[0])
      _w(cbs_flat, i, int(cb[0]))
      keep = keep.append(cb)
      i += 1
   }
   def nt = _rd(d, r, 6) + 1
   i = 0
   while i < nt { _rd(d, r, 16) i += 1 }
   def nf = _rd(d, r, 6) + 1
   mut floors = []
   i = 0
   while i < nf {
      def f = _floor_parse(d, r, ncb)
      if !f { return 0 }
      floors = floors.append(f)
      i += 1
   }
   def nr = _rd(d, r, 6) + 1
   mut residues = []
   i = 0
   while i < nr {
      def rs = _residue_parse(d, r, ncb)
      if !rs { return 0 }
      residues = residues.append(rs)
      i += 1
   }
   def nm = _rd(d, r, 6) + 1
   mut mappings = []
   i = 0
   while i < nm {
      if _rd(d, r, 16) != 0 { return 0 }
      mut subs = 1
      if _rd(d, r, 1) != 0 { subs = _rd(d, r, 4) + 1 }
      mut cmag = []
      mut cang = []
      if _rd(d, r, 1) != 0 {
         def steps = _rd(d, r, 8) + 1
         mut j = 0
         while j < steps {
            def mg = _rd(d, r, _ilog(channels - 1))
            def an = _rd(d, r, _ilog(channels - 1))
            if mg == an || mg >= channels || an >= channels { return 0 }
            cmag = cmag.append(mg)
            cang = cang.append(an)
            j += 1
         }
      }
      if _rd(d, r, 2) != 0 { return 0 }
      mut mux = []
      mut j = 0
      while j < channels {
         mut m = 0
         if subs > 1 { m = _rd(d, r, 4) }
         if m >= subs { return 0 }
         mux = mux.append(m)
         j += 1
      }
      mut fl = []
      mut rl = []
      j = 0
      while j < subs {
         _rd(d, r, 8)
         def fi = _rd(d, r, 8)
         def ri = _rd(d, r, 8)
         if fi >= nf || ri >= nr { return 0 }
         fl = fl.append(fi)
         rl = rl.append(ri)
         j += 1
      }
      mappings = mappings.append([subs, cmag, cang, mux, fl, rl])
      i += 1
   }
   def nmodes = _rd(d, r, 6) + 1
   mut modes = []
   i = 0
   while i < nmodes {
      def flag = _rd(d, r, 1)
      _rd(d, r, 16)
      _rd(d, r, 16)
      def mp = _rd(d, r, 8)
      if mp >= nm { return 0 }
      modes = modes.append([flag, mp])
      i += 1
   }
   if _rd(d, r, 1) == 0 || _r(r, 1) != 0 { return 0 }
   {"keep": keep, "codebooks": cbs, "cbs_flat": cbs_flat, "floors": floors, "residues": residues, "mappings": mappings, "modes": modes}
}

;; ---------------------------------------------------------------------------
;; Floor decoding. Floor 1 writes a linear amplitude curve of n samples.

fn _db_table() any {
   def t = f64buf_new(256)
   mut i = 0
   while i < 256 {
      _fw(t, i, pow(10.0, float(i - 255) * (140.0 / 256.0) / 20.0))
      i += 1
   }
   t
}

fn _render_line(any fl, int n, int x0, int y0, int x1, int y1) {
   def dy = y1 - y0
   def adx = x1 - x0
   if adx <= 0 { return }
   def base = dy / adx
   mut ady = (dy < 0 ? -dy : dy) - (base < 0 ? -base : base) * adx
   def sy = dy < 0 ? base - 1 : base + 1
   mut x = x0
   mut y = y0
   mut err = 0
   if x < n { _fw(fl, x, float(y)) }
   x += 1
   while x < x1 {
      err += ady
      if err >= adx { err -= adx y += sy } else { y += base }
      if x < n { _fw(fl, x, float(y)) }
      x += 1
   }
}

;; Floor results: 1 the channel carries a floor, 0 "unused" (a zero flag
;; bit, or end of packet, which the Vorbis I spec defines as unused), -1 a
;; malformed packet (an invalid codeword).
fn _eop_or_bad(any r) int { _r(r, 1) != 0 ? 0 : -1 }

fn _floor1(any d, any r, any cbs, any f, any fl, int n, any dbt, any ybuf, any fy, any flag) int {
   if _rd(d, r, 1) == 0 { return 0 }
   def mult = int(f[7])
   def rbits = int(f[8])
   def xs = f[9]
   def rng = mult == 1 ? 256 : (mult == 2 ? 128 : (mult == 3 ? 86 : 64))
   def rb = _ilog(rng - 1)
   def parts = int(f[1])
   def clist = f[2]
   def cdims = f[3]
   def csubs = f[4]
   def cmaster = f[5]
   def cbooks = f[6]
   _w(ybuf, 0, _rd(d, r, rb))
   _w(ybuf, 1, _rd(d, r, rb))
   mut offset = 2
   mut i = 0
   while i < parts {
      def cls = int(clist[i])
      def cdim = int(cdims[cls])
      def cbits = int(csubs[cls])
      def csub = (1 << cbits) - 1
      mut cval = 0
      if cbits > 0 {
         cval = _scalar(d, r, cbs[int(cmaster[cls])])
         if cval < 0 { return _eop_or_bad(r) }
      }
      mut j = 0
      while j < cdim {
         def book = int(cbooks[cls][cval & csub])
         cval = cval >> cbits
         if book >= 0 {
            def v = _scalar(d, r, cbs[book])
            if v < 0 { return _eop_or_bad(r) }
            _w(ybuf, offset + j, v)
         } else { _w(ybuf, offset + j, 0) }
         j += 1
      }
      offset += cdim
      i += 1
   }
   if _r(r, 1) != 0 { return 0 }
   def cnt = int(f[13])
   def lowi = f[11]
   def highi = f[12]
   _w(fy, 0, _r(ybuf, 0))
   _w(fy, 1, _r(ybuf, 1))
   _w(flag, 0, 1)
   _w(flag, 1, 1)
   i = 2
   while i < cnt {
      def lo = _r(lowi, i)
      def hi = _r(highi, i)
      def x0 = _r(xs, lo)
      def x1 = _r(xs, hi)
      def y0 = _r(fy, lo)
      def y1 = _r(fy, hi)
      def dy = y1 - y0
      def adx = x1 - x0
      def ady = dy < 0 ? -dy : dy
      def off = adx > 0 ? (ady * (_r(xs, i) - x0)) / adx : 0
      def pred = dy < 0 ? y0 - off : y0 + off
      def val = _r(ybuf, i)
      def highroom = rng - pred
      def lowroom = pred
      def room = highroom < lowroom ? highroom * 2 : lowroom * 2
      if val != 0 {
         _w(flag, lo, 1)
         _w(flag, hi, 1)
         _w(flag, i, 1)
         if val >= room {
            _w(fy, i, highroom > lowroom ? val - lowroom + pred : pred - val + highroom - 1)
         } else if (val & 1) != 0 { _w(fy, i, pred - ((val + 1) >> 1)) }
         else { _w(fy, i, pred + (val >> 1)) }
      } else {
         _w(flag, i, 0)
         _w(fy, i, pred)
      }
      i += 1
   }
   def order = f[10]
   mut hx = 0
   mut hy = 0
   mut lx = 0
   mut ly = _r(fy, _r(order, 0)) * mult
   i = 1
   while i < cnt {
      def idx = _r(order, i)
      if _r(flag, idx) != 0 {
         hy = _r(fy, idx) * mult
         hx = _r(xs, idx)
         _render_line(fl, n, lx, ly, hx, hy)
         lx = hx
         ly = hy
      }
      i += 1
   }
   if hx < n { _render_line(fl, n, hx, hy, n, hy) }
   i = 0
   while i < n {
      mut v = int(_fr(fl, i))
      if v < 0 { v = 0 }
      if v > 255 { v = 255 }
      _fw(fl, i, _fr(dbt, v))
      i += 1
   }
   1
}

fn _bark(float x) float {
   13.1 * atan(0.00074 * x) + 2.24 * atan(1.85e-8 * x * x) + 1e-4 * x
}

fn _floor0(any d, any r, any cbs, any f, any fl, int n) int {
   def order = int(f[1])
   def rate = int(f[2])
   def bsize = int(f[3])
   def abits = int(f[4])
   def aoff = int(f[5])
   def books = f[6]
   def amp = _rd(d, r, abits)
   if amp <= 0 || _r(r, 1) != 0 { return 0 }
   def bk = _rd(d, r, _ilog(books.len))
   if _r(r, 1) != 0 { return 0 }
   if bk >= books.len { return -1 }
   def cb = cbs[int(books[bk])]
   def dims = _r(cb, 0)
   def vq = _r(cb, 3)
   if vq == 0 { return -1 }
   def coef = f64buf_new(order + dims + 1)
   if !coef { return -1 }
   mut cnt = 0
   mut last = 0.0
   while cnt < order {
      def e = _scalar(d, r, cb)
      if e < 0 { return _eop_or_bad(r) }
      mut k = 0
      while k < dims && cnt < order {
         def v = _fr(vq, e * dims + k) + last
         _fw(coef, cnt, v)
         cnt += 1
         k += 1
      }
      last = _fr(coef, cnt - 1)
   }
   def bmap = i64buf_new(n + 1)
   if !bmap { return -1 }
   def scale = float(bsize) / _bark(0.5 * float(rate))
   mut i = 0
   while i < n {
      mut v = int(_bark(float(rate) * float(i) / float(2 * n)) * scale)
      if v > bsize - 1 { v = bsize - 1 }
      _w(bmap, i, v)
      i += 1
   }
   _w(bmap, n, -1)
   i = 0
   while i < n {
      def cw = cos(_PI * float(_r(bmap, i)) / float(bsize))
      mut p = 1.0
      mut q = 1.0
      mut j = 0
      if (order & 1) != 0 {
         while j < (order - 3) / 2 + 1 {
            def t = cos(_fr(coef, 2 * j + 1)) - cw
            p = p * 4.0 * t * t
            j += 1
         }
         j = 0
         while j < (order - 1) / 2 + 1 {
            def t = cos(_fr(coef, 2 * j)) - cw
            q = q * 4.0 * t * t
            j += 1
         }
         p = p * (1.0 - cw * cw)
         q = q * 0.25
      } else {
         while j < order / 2 {
            def t1 = cos(_fr(coef, 2 * j + 1)) - cw
            p = p * 4.0 * t1 * t1
            def t0 = cos(_fr(coef, 2 * j)) - cw
            q = q * 4.0 * t0 * t0
            j += 1
         }
         p = p * (1.0 - cw) * 0.5
         q = q * (1.0 + cw) * 0.5
      }
      def lin = exp(0.11512925 * (float(amp) * float(aoff) / (float((1 << abits) - 1) * sqrt(p + q)) - float(aoff)))
      def mv = _r(bmap, i)
      mut k = i
      while k < n && _r(bmap, k) == mv { _fw(fl, k, lin) k += 1 }
      i = k
   }
   1
}

;; ---------------------------------------------------------------------------
;; Residue decoding. bufs: list of f64bufs; dnd: i64buf of do-not-decode flags.

;; Returns 0 (decoded; an end of packet leaves the remaining vectors zero, as
;; the spec requires) or -1 for a malformed packet.
fn _residue(int dp, int r, int cbs_flat, any rs, int bufs_flat, int dnd, int nvec, int vlen, int ctmp) int {
   def int kind = int(rs[0])
   def int begin = int(rs[1])
   def int psize = int(rs[3])
   def int nclass = int(rs[4])
   def int classbook = _r(cbs_flat, int(rs[5]))
   def int books_flat = int(rs[7])
   def int lim_begin = begin < vlen ? begin : vlen
   def int lim_end = int(rs[2]) < vlen ? int(rs[2]) : vlen
   def int classwords = _r(classbook, 0)
   def int nread = lim_end - lim_begin
   if nread <= 0 { return 0 }
   def int pcount = nread / psize
   if pcount <= 0 { return 0 }
   if classwords > 1024 || classwords < 1 { return -1 }
   def int cstride = pcount + classwords + 1
   mut int pass = 0
   while pass < 8 {
      mut int part = 0
      while part < pcount {
         if pass == 0 {
            mut int j = 0
            while j < nvec {
               if _r(dnd, j) == 0 {
                  mut int temp = _scalar_raw(dp, r, classbook)
                  if temp < 0 { return _eop_or_bad(r) }
                  mut int i = classwords - 1
                  while i >= 0 {
                     _w(ctmp, j * cstride + part + i, temp % nclass)
                     temp = temp / nclass
                     i -= 1
                  }
               }
               j += 1
            }
         }
         mut int i = 0
         while i < classwords && part < pcount {
            mut int j = 0
            while j < nvec {
               if _r(dnd, j) == 0 {
                  def int cls = _r(ctmp, j * cstride + part)
                  def int book = _r(books_flat, cls * 8 + pass)
                  if book >= 0 {
                     def int cb = _r(cbs_flat, book)
                     def int dims = _r(cb, 0)
                     def int vq = _r(cb, 3)
                     if vq == 0 { return -1 }
                     def int buf = _r(bufs_flat, j)
                     def int offset = lim_begin + part * psize
                     if kind == 0 {
                        def int step = psize / dims
                        mut int k = 0
                        while k < step {
                           def int e = _scalar_raw(dp, r, cb)
                           if e < 0 { return _eop_or_bad(r) }
                           def int vbase = e * dims
                           mut int l = 0
                           while l < dims {
                              def int at = offset + k + l * step
                              _fw(buf, at, _fr(buf, at) + _fr(vq, vbase + l))
                              l += 1
                           }
                           k += 1
                        }
                     } else {
                        mut int k = 0
                        while k < psize {
                           def int e = _scalar_raw(dp, r, cb)
                           if e < 0 { return _eop_or_bad(r) }
                           def int vbase = e * dims
                           def int obase = offset + k
                           mut int l = 0
                           while l < dims {
                              _fw(buf, obase + l, _fr(buf, obase + l) + _fr(vq, vbase + l))
                              l += 1
                           }
                           k += dims
                        }
                     }
                  }
               }
               j += 1
            }
            part += 1
            i += 1
         }
      }
      pass += 1
   }
   0
}

;; ---------------------------------------------------------------------------
;; Stream state and packet decoding.

fn _headers(any dm) any {
   def d = dm.get("data")
   def ps = dm.get("pstart")
   def pl = dm.get("plen")
   def p0 = _r(ps, 0)
   if _r(pl, 0) < 30 || load8(d, p0) != 1 || !_tag(d, p0 + 1, "vorbis") { return 0 }
   if _le(d, p0 + 7, 4) != 0 { return 0 }
   def channels = load8(d, p0 + 11)
   def rate = _le(d, p0 + 12, 4)
   def bs = load8(d, p0 + 28)
   def e0 = bs & 15
   def e1 = bs >> 4
   if channels < 1 || rate < 1 || e0 < 6 || e0 > 13 || e1 < e0 || e1 > 13 { return 0 }
   if (load8(d, p0 + 29) & 1) == 0 { return 0 }
   if load8(d, _r(ps, 1)) != 3 || !_tag(d, _r(ps, 1) + 1, "vorbis") { return 0 }
   def setup = _setup_parse(d, _r(ps, 2), _r(pl, 2), channels, 0)
   if !setup { return 0 }
   def bs0 = 1 << e0
   def bs1 = 1 << e1
   mut st = setup
   st = st.set("channels", channels)
   st = st.set("rate", rate)
   st = st.set("bs0", bs0)
   st = st.set("bs1", bs1)
   st
}

fn _block_size(any st, any d, int start, int len) int {
   if len < 1 { return -1 }
   def r = i64buf_new(6)
   if !r { return -1 }
   _w(r, 0, start * 8)
   _w(r, 1, 0)
   _w(r, 2, (start + len) * 8)
   _w(r, 3, 0)
   _w(r, 4, int(ptr_add(d, 0)))
   if _rd(d, r, 1) != 0 { return -1 }
   def modes = st.get("modes")
   def mi = _rd(d, r, _ilog(modes.len - 1))
   if mi >= modes.len || _r(r, 1) != 0 { return -1 }
   int(modes[mi][0]) != 0 ? int(st.get("bs1")) : int(st.get("bs0"))
}

;; Decodes one audio packet. Returns frames written (0 for the first packet) or -1.
fn _packet(any st, any w, any d, int start, int len, any out, int outpos) int {
   def channels = int(st.get("channels"))
   def bs0 = int(st.get("bs0"))
   def bs1 = int(st.get("bs1"))
   def cbs = st.get("codebooks")
   def int cbs_flat = int(st.get("cbs_flat"))
   def r = w[0]
   def int dp = int(ptr_add(d, 0))
   ;; A zero-length packet carries no audio and is skipped.
   if len < 1 { return 0 }
   _w(r, 0, start * 8)
   _w(r, 1, 0)
   _w(r, 2, (start + len) * 8)
   _w(r, 3, 0)
   _w(r, 4, dp)
   if _rd(d, r, 1) != 0 { return -1 }
   def modes = st.get("modes")
   def mi = _rd(d, r, _ilog(modes.len - 1))
   if mi >= modes.len || _r(r, 1) != 0 { return -1 }
   def mode = modes[mi]
   def islong = int(mode[0]) != 0
   mut prevlong = true
   mut nextlong = true
   if islong {
      prevlong = _rd(d, r, 1) != 0
      nextlong = _rd(d, r, 1) != 0
   }
   def n = islong ? bs1 : bs0
   def half = n / 2
   def mp = st.get("mappings")[int(mode[1])]
   def submaps = int(mp[0])
   def cmag = mp[1]
   def cang = mp[2]
   def mux = mp[3]
   def specs = w[1]
   def floors = st.get("floors")
   def nores = w[2]
   def ybuf = w[3]
   def fy = w[4]
   def flag = w[5]
   def dbt = w[6]
   def fbuf = w[7]
   mut c = 0
   while c < channels {
      def f = floors[int(mp[4][int(mux[c])])]
      def sp = specs[c]
      mut i = 0
      while i < half { _fw(sp, i, 0.0) i += 1 }
      def fl = fbuf[c]
      mut fres = 0
      if int(f[0]) == 1 { fres = _floor1(d, r, cbs, f, fl, half, dbt, ybuf, fy, flag) }
      else { fres = _floor0(d, r, cbs, f, fl, half) }
      if fres < 0 { return -1 }
      def ok = fres > 0
      _w(nores, c, ok ? 0 : 1)
      _w(w[18], c, ok ? 0 : 1)
      c += 1
   }
   mut i = 0
   while i < cmag.len {
      if _r(nores, int(cmag[i])) == 0 || _r(nores, int(cang[i])) == 0 {
         _w(nores, int(cmag[i]), 0)
         _w(nores, int(cang[i]), 0)
      }
      i += 1
   }
   def residues = st.get("residues")
   def int ctmp = int(w[8])
   def int dnd = int(w[9])
   def int bufs_flat = int(w[19])
   def int ri = int(r)
   mut s = 0
   while s < submaps {
      def rs = residues[int(mp[5][s])]
      mut count = 0
      c = 0
      while c < channels {
         if int(mux[c]) == s {
            _w(dnd, count, _r(nores, c))
            _w(bufs_flat, count, int(specs[c]))
            count += 1
         }
         c += 1
      }
      if count > 0 {
         if int(rs[0]) == 2 {
            mut any_on = false
            i = 0
            while i < count { if _r(dnd, i) == 0 { any_on = true } i += 1 }
            if any_on {
               def big = w[10]
               def int big_wrap = int(w[20])
               i = 0
               while i < count * half { _fw(big, i, 0.0) i += 1 }
               _w(dnd, 0, 0)
               _w(big_wrap, 0, int(big))
               if _residue(dp, ri, cbs_flat, rs, big_wrap, dnd, 1, count * half, ctmp) < 0 { return -1 }
               i = 0
               while i < half {
                  mut j = 0
                  while j < count {
                     _fw(_r(bufs_flat, j), i, _fr(big, i * count + j))
                     j += 1
                  }
                  i += 1
               }
            }
         } else {
            if _residue(dp, ri, cbs_flat, rs, bufs_flat, dnd, count, half, ctmp) < 0 { return -1 }
         }
      }
      s += 1
   }
   ;; Inverse channel coupling.
   i = cmag.len - 1
   while i >= 0 {
      def mb = specs[int(cmag[i])]
      def ab = specs[int(cang[i])]
      mut j = 0
      while j < half {
         def m = _fr(mb, j)
         def a = _fr(ab, j)
         mut nm = m
         mut na = a
         if m > 0.0 {
            if a > 0.0 { na = m - a } else { na = m nm = m + a }
         } else {
            if a > 0.0 { na = m + a } else { na = m nm = m - a }
         }
         _fw(mb, j, nm)
         _fw(ab, j, na)
         j += 1
      }
      i -= 1
   }
   ;; Floor multiply, IMDCT, window, overlap-add.
   def prev_n = _r(w[11], 0)
   def count = prev_n > 0 ? (prev_n + n) / 4 : 0
   def off = prev_n > 0 ? prev_n / 4 - n / 4 : 0
   def mdct_plan = n == bs1 ? w[12] : w[13]
   def slope_n = n == bs1 ? w[14] : w[15]
   def slope0 = w[15]
   def tmp = w[16]
   def prevs = w[17]
   c = 0
   while c < channels {
      def sp = specs[c]
      def pv = prevs[c]
      if _r(w[18], c) != 0 {
         i = 0
         while i < n { _fw(tmp, i, 0.0) i += 1 }
      } else {
         def fl = fbuf[c]
         i = 0
         while i < half { _fw(sp, i, _fr(sp, i) * _fr(fl, i)) i += 1 }
         mdct.imdct(mdct_plan, sp, tmp)
      }
      ;; window
      def h0 = bs0 / 2
      def ls = n / 4 - bs0 / 4
      i = 0
      while i < half {
         mut wl = 1.0
         if islong && !prevlong {
            if i < ls { wl = 0.0 } else if i < ls + h0 { wl = _fr(slope0, i - ls) }
         } else { wl = _fr(slope_n, i) }
         _fw(tmp, i, _fr(tmp, i) * wl)
         def jj = i
         mut wr = 1.0
         if islong && !nextlong {
            if jj < ls { wr = 1.0 } else if jj < ls + h0 { wr = _fr(slope0, h0 - 1 - (jj - ls)) }
            else { wr = 0.0 }
         } else { wr = _fr(slope_n, half - 1 - jj) }
         _fw(tmp, half + i, _fr(tmp, half + i) * wr)
         i += 1
      }
      if prev_n > 0 {
         def ph = prev_n / 2
         i = 0
         while i < count {
            mut v = i < ph ? _fr(pv, i) : 0.0
            def k = i - off
            if k >= 0 && k < half { v = v + _fr(tmp, k) }
            v = v * 32768.0
            mut q = 0
            if v >= 32767.0 { q = 32767 }
            else if v <= -32768.0 { q = -32768 }
            else { q = int(v + (v < 0.0 ? -0.5 : 0.5)) }
            store16(out, q, ((outpos + i) * channels + c) * 2)
            i += 1
         }
      }
      i = 0
      while i < half { _fw(pv, i, _fr(tmp, half + i)) i += 1 }
      c += 1
   }
   _w(w[11], 0, n)
   count
}

fn _work(any st) any {
   def channels = int(st.get("channels"))
   def bs0 = int(st.get("bs0"))
   def bs1 = int(st.get("bs1"))
   mut specs = []
   mut fbuf = []
   mut prevs = []
   mut c = 0
   while c < channels {
      specs = specs.append(f64buf_new(bs1 / 2 + 1))
      fbuf = fbuf.append(f64buf_new(bs1 / 2 + 1))
      prevs = prevs.append(f64buf_new(bs1 / 2 + 1))
      c += 1
   }
   def ctmp = i64buf_new(channels * (bs1 + 1024))
   def sc = i64buf_new(1)
   if !sc { return 0 }
   _w(sc, 0, 0)
   def w = [i64buf_new(6), specs, i64buf_new(channels + 1), i64buf_new(70), i64buf_new(70),
    i64buf_new(70), _db_table(), fbuf, ctmp, i64buf_new(channels + 1),
    f64buf_new(channels * (bs1 / 2) + 1), sc, mdct.mdct_plan(bs1), mdct.mdct_plan(bs0),
    window.window_vorbis_slope(bs1 / 2), window.window_vorbis_slope(bs0 / 2), f64buf_new(bs1 + 1), prevs, i64buf_new(channels + 1), i64buf_new(channels + 1), i64buf_new(2)]
   ;; Every buffer must exist before decoding writes into it.
   mut k = 0
   while k < w.len {
      if !w[k] { return 0 }
      k += 1
   }
   c = 0
   while c < channels {
      if !specs[c] || !fbuf[c] || !prevs[c] { return 0 }
      c += 1
   }
   w
}

fn probe(any d) bool {
   if d.len < 64 || !_tag(d, 0, "OggS") { return false }
   def n = load8(d, 26)
   if 27 + n + 7 > d.len { return false }
   load8(d, 27 + n) == 1 && _tag(d, 27 + n + 1, "vorbis")
}

;; Decodes the whole stream. Returns {"pcm", "frames", "channels", "rate"} or
;; 0; after a 0, last_error() says why. Any malformed page or packet fails the
;; whole stream rather than yielding silence or truncated PCM.
fn open_bytes(any input) any {
   _last_error = ""
   if !probe(input) { return _fail("not an Ogg Vorbis stream") }
   def dm = _demux(input)
   if !dm { return 0 }
   def st = _headers(dm)
   if !st { return _fail("invalid Vorbis headers") }
   def d = dm.get("data")
   def ps = dm.get("pstart")
   def pl = dm.get("plen")
   def pg = dm.get("pgran")
   def np = dm.get("count")
   def channels = int(st.get("channels"))
   mut total = 0
   mut prev = 0
   mut i = 3
   while i < np {
      def bsz = _block_size(st, d, _r(ps, i), _r(pl, i))
      if bsz > 0 {
         if prev > 0 { total += (prev + bsz) / 4 }
         prev = bsz
      }
      i += 1
   }
   if total <= 0 { return _fail("Vorbis stream has no audio packets") }
   def out = malloc(total * channels * 2 + 16)
   if !out { return _fail("out of memory for Vorbis PCM") }
   def w = _work(st)
   if !w {
      free(out)
      return _fail("out of memory for Vorbis decode state")
   }
   mut produced = 0
   i = 3
   while i < np {
      def n = _packet(st, w, d, _r(ps, i), _r(pl, i), out, produced)
      if n < 0 {
         free(out)
         return _fail("malformed Vorbis audio packet " + to_str(i - 3))
      }
      produced += n
      i += 1
   }
   mut frames = produced
   def last = _r(pg, np - 1)
   if last >= 0 && last < frames { frames = last }
   {"pcm": out, "frames": frames, "channels": channels, "rate": st.get("rate"), "bits": 16}
}

fn read_range(any ctx, int start, int count) any {
   if !is_dict(ctx) || start < 0 || count < 0 { return 0 }
   def total = int(ctx.get("frames"))
   if start > total { start = total }
   if count > total - start { count = total - start }
   def channels = int(ctx.get("channels"))
   def out = malloc(count * channels * 2 + 1)
   if !out { return 0 }
   def base = int(ctx.get("pcm"))
   memcpy(out, base + start * channels * 2, count * channels * 2)
   make_memory_source(out, count * channels * 2, channels, ctx.get("rate"), 16, SAMPLE_FMT_S16, 1)
}

fn decode_bytes(any d) any {
   def ctx = open_bytes(d)
   if !ctx { return 0 }
   def frames = int(ctx.get("frames"))
   def channels = int(ctx.get("channels"))
   make_memory_source(ctx.get("pcm"), frames * channels * 2, channels, ctx.get("rate"), 16, SAMPLE_FMT_S16, 1)
}
