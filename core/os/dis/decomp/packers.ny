;; Keywords: decompiler packer unpacker upx nrv2b nrv2d nrv2e lzma ucl elf native
;; Native multi-packer front end: identify executable packers from their structure and unpack them
;; without running anything. UPX (ELF 32/64, every method UPX emits: NRV2B/2D/2E in 8/16/32-bit
;; bit-buffer flavours and LZMA, with the x86 call/jump filters) is implemented end to end; other
;; packers are identified from section names and entry-point shape and reported as detect-only.
;; References:
;; - core.os.dis.decomp.container
module core.os.dis.decomp.packers(identify, unpack, upx_info, upx_unpack, nrv_decode, lzma_decode, unfilter_x86)
use core
use core.str as str

def int _U32 = 4294967295

fn _le16(any s, int p) int { load8(s, p) | (load8(s, p + 1) << 8) }

fn _le32(any s, int p) int {
   load8(s, p) | (load8(s, p + 1) << 8) | (load8(s, p + 2) << 16) | (load8(s, p + 3) << 24)
}

fn _le64(any s, int p) int { _le32(s, p) | (_le32(s, p + 4) << 32) }

fn _bytes_out(ptr buf, int n) str {
   def out = init_str(buf, n)
   if !out {
      free(buf)
      return ""
   }
   store8(out, 0, n)
   out
}

;; ---------------------------------------------------------------- NRV (UCL) decoders
;; State block: [0]=ip [4]=bit buffer [8]=bits left [12]=error flag
fn _nrv_bit(ptr st, any src, int end, int mode) int {
   mut bc = load32(st, 8)
   mut bb = load32(st, 4)
   mut ip = load32(st, 0)
   if mode == 8 {
      if (bb & 127) != 0 { bb = (bb * 2) & 511 }
      else {
         if ip >= end { store32(st, 1, 12) return 0 }
         bb = load8(src, ip) * 2 + 1
         ip += 1
      }
      store32(st, bb, 4)
      store32(st, ip, 0)
      return (bb >> 8) & 1
   }
   if bc > 0 {
      bc -= 1
      store32(st, bc, 8)
      return (bb >> bc) & 1
   }
   if mode == 16 {
      if ip + 2 > end { store32(st, 1, 12) return 0 }
      bb = _le16(src, ip)
      ip += 2
      store32(st, 15, 8)
      store32(st, bb, 4)
      store32(st, ip, 0)
      return (bb >> 15) & 1
   }
   if ip + 4 > end { store32(st, 1, 12) return 0 }
   bb = _le32(src, ip)
   ip += 4
   store32(st, 31, 8)
   store32(st, bb, 4)
   store32(st, ip, 0)
   (bb >> 31) & 1
}

fn _nrv_byte(ptr st, any src, int end) int {
   def ip = load32(st, 0)
   if ip >= end { store32(st, 1, 12) return 0 }
   store32(st, ip + 1, 0)
   load8(src, ip)
}

fn nrv_decode(any src, int start, int end, int out_len, int kind, int mode) str {
   "Decode one UCL NRV block. kind: 2=NRV2B 5=NRV2D 8=NRV2E; mode: 8, 16 or 32 (bit buffer width). Returns \"\" on malformed input."
   def out = malloc(out_len + 1)
   if !out { return "" }
   def st = malloc(16)
   if !st { free(out) return "" }
   store32(st, start, 0)
   store32(st, 0, 4)
   store32(st, 0, 8)
   store32(st, 0, 12)
   mut o = 0
   mut last = 1
   mut done = false
   mut bad = false
   while !done && !bad {
      while _nrv_bit(st, src, end, mode) == 1 && load32(st, 12) == 0 {
         if o >= out_len { bad = true break }
         store8(out, _nrv_byte(st, src, end), o)
         o += 1
      }
      if bad || load32(st, 12) != 0 { bad = true break }
      mut off = 1
      mut ml = 0
      if kind == 2 {
         mut more = true
         while more && load32(st, 12) == 0 {
            off = (off * 2 + _nrv_bit(st, src, end, mode)) & _U32
            if _nrv_bit(st, src, end, mode) == 1 { more = false }
         }
         if off == 2 { off = last }
         else {
            off = ((off - 3) * 256 + _nrv_byte(st, src, end)) & _U32
            if off == _U32 { done = true }
            else { off += 1 last = off }
         }
         if !done {
            ml = _nrv_bit(st, src, end, mode)
            ml = ml * 2 + _nrv_bit(st, src, end, mode)
            if ml == 0 {
               ml = 1
               mut more2 = true
               while more2 && load32(st, 12) == 0 {
                  ml = ml * 2 + _nrv_bit(st, src, end, mode)
                  if _nrv_bit(st, src, end, mode) == 1 { more2 = false }
               }
               ml += 2
            }
            if off > 3328 { ml += 1 }
         }
      } else {
         mut more = true
         while more && load32(st, 12) == 0 {
            off = (off * 2 + _nrv_bit(st, src, end, mode)) & _U32
            if _nrv_bit(st, src, end, mode) == 1 { more = false }
            else { off = ((off - 1) * 2 + _nrv_bit(st, src, end, mode)) & _U32 }
         }
         if off == 2 {
            off = last
            ml = _nrv_bit(st, src, end, mode)
         } else {
            off = ((off - 3) * 256 + _nrv_byte(st, src, end)) & _U32
            if off == _U32 { done = true }
            else {
               ml = (off ^ _U32) & 1
               off = (off >> 1) + 1
               last = off
            }
         }
         if !done {
            if kind == 5 {
               ml = ml * 2 + _nrv_bit(st, src, end, mode)
               if ml == 0 {
                  ml = 1
                  mut more3 = true
                  while more3 && load32(st, 12) == 0 {
                     ml = ml * 2 + _nrv_bit(st, src, end, mode)
                     if _nrv_bit(st, src, end, mode) == 1 { more3 = false }
                  }
                  ml += 2
               }
            } else {
               if ml != 0 { ml = 1 + _nrv_bit(st, src, end, mode) }
               elif _nrv_bit(st, src, end, mode) == 1 { ml = 3 + _nrv_bit(st, src, end, mode) }
               else {
                  ml = 1
                  mut more4 = true
                  while more4 && load32(st, 12) == 0 {
                     ml = ml * 2 + _nrv_bit(st, src, end, mode)
                     if _nrv_bit(st, src, end, mode) == 1 { more4 = false }
                  }
                  ml += 3
               }
            }
            if off > 1280 { ml += 1 }
         }
      }
      if load32(st, 12) != 0 { bad = true }
      elif !done {
         if off > o || o + ml + 1 > out_len { bad = true }
         else {
            mut k = 0
            while k <= ml {
               store8(out, load8(out, o - off), o)
               o += 1
               k += 1
            }
         }
      }
   }
   free(st)
   if bad || o != out_len {
      free(out)
      return ""
   }
   _bytes_out(out, o)
}

;; ---------------------------------------------------------------- LZMA (raw stream, known size)
;; Range coder block: [0]=range [4]=code [8]=ip [12]=error
fn _rc_norm(ptr st, any src, int end) int {
   mut range = load32(st, 0)
   if range < 16777216 {
      def ip = load32(st, 8)
      if ip >= end { store32(st, 1, 12) return 0 }
      store32(st, (range << 8) & _U32, 0)
      store32(st, ((load32(st, 4) << 8) | load8(src, ip)) & _U32, 4)
      store32(st, ip + 1, 8)
   }
   0
}

fn _lz_bit(ptr st, ptr probs, any src, int end, int idx) int {
   def p = load16(probs, idx * 2)
   def range = load32(st, 0)
   def code = load32(st, 4)
   def bound = (range >> 11) * p
   mut bit = 0
   if code < bound {
      store32(st, bound, 0)
      store16(probs, p + ((2048 - p) >> 5), idx * 2)
   } else {
      store32(st, range - bound, 0)
      store32(st, code - bound, 4)
      store16(probs, p - (p >> 5), idx * 2)
      bit = 1
   }
   _rc_norm(st, src, end)
   bit
}

fn _lz_tree(ptr st, ptr probs, any src, int end, int base, int bits) int {
   mut m = 1
   mut i = 0
   while i < bits {
      m = (m << 1) + _lz_bit(st, probs, src, end, base + m)
      i += 1
   }
   m - (1 << bits)
}

fn _lz_rtree(ptr st, ptr probs, any src, int end, int base, int bits) int {
   mut m = 1
   mut sym = 0
   mut i = 0
   while i < bits {
      def b = _lz_bit(st, probs, src, end, base + m)
      m = (m << 1) + b
      sym = sym | (b << i)
      i += 1
   }
   sym
}

fn _lz_direct(ptr st, any src, int end, int n) int {
   mut res = 0
   mut i = 0
   while i < n {
      def range = load32(st, 0) >> 1
      mut code = load32(st, 4)
      store32(st, range, 0)
      mut b = 0
      if code >= range { code -= range b = 1 }
      store32(st, code, 4)
      res = (res << 1) | b
      _rc_norm(st, src, end)
      i += 1
   }
   res
}

fn _lz_len(ptr st, ptr probs, any src, int end, int base, int pos_state) int {
   if _lz_bit(st, probs, src, end, base) == 0 {
      return _lz_tree(st, probs, src, end, base + 2 + pos_state * 8, 3)
   }
   if _lz_bit(st, probs, src, end, base + 1) == 0 {
      return 8 + _lz_tree(st, probs, src, end, base + 2 + 128 + pos_state * 8, 3)
   }
   16 + _lz_tree(st, probs, src, end, base + 2 + 256, 8)
}

fn lzma_decode(any src, int start, int end, int out_len, int lc, int lp, int pb) str {
   "Decode a raw LZMA stream (no header) of known uncompressed size."
   if lc > 8 || lp > 4 || pb > 4 || end - start < 5 { return "" }
   def n_lit = 768 << (lc + lp)
   def n_probs = 1847 + n_lit
   def probs = malloc(n_probs * 2 + 16)
   def st = malloc(16)
   def out = malloc(out_len + 1)
   if !probs || !st || !out {
      if probs { free(probs) }
      if st { free(st) }
      if out { free(out) }
      return ""
   }
   mut i = 0
   while i < n_probs { store16(probs, 1024, i * 2) i += 1 }
   if load8(src, start) != 0 { free(probs) free(st) free(out) return "" }
   store32(st, _U32, 0)
   store32(st, (load8(src, start + 1) << 24) | (load8(src, start + 2) << 16) | (load8(src, start + 3) << 8) | load8(src, start + 4), 4)
   store32(st, start + 5, 8)
   store32(st, 0, 12)
   def pb_mask = (1 << pb) - 1
   def lp_mask = (1 << lp) - 1
   mut state = 0
   mut rep0 = 0
   mut rep1 = 0
   mut rep2 = 0
   mut rep3 = 0
   mut o = 0
   mut bad = false
   mut fin = false
   while o < out_len && !bad && !fin {
      def pos_state = o & pb_mask
      if _lz_bit(st, probs, src, end, (state << 4) + pos_state) == 0 {
         mut prev = 0
         if o > 0 { prev = load8(out, o - 1) }
         def base = 1847 + 768 * (((o & lp_mask) << lc) + (prev >> (8 - lc)))
         mut sym = 1
         if state >= 7 {
            if rep0 >= o { bad = true }
            else {
               mut mb = load8(out, o - rep0 - 1)
               mut going = true
               while going && sym < 256 {
                  def match_bit = (mb >> 7) & 1
                  mb = (mb << 1) & 255
                  def b = _lz_bit(st, probs, src, end, base + ((1 + match_bit) << 8) + sym)
                  sym = (sym << 1) | b
                  if match_bit != b { going = false }
               }
            }
         }
         while sym < 256 && !bad {
            sym = (sym << 1) | _lz_bit(st, probs, src, end, base + sym)
         }
         if !bad {
            store8(out, sym & 255, o)
            o += 1
            if state < 4 { state = 0 }
            elif state < 10 { state -= 3 }
            else { state -= 6 }
         }
      } else {
         mut ml = 0
         mut skip_copy = false
         if _lz_bit(st, probs, src, end, 192 + state) != 0 {
            if o == 0 { bad = true }
            elif _lz_bit(st, probs, src, end, 204 + state) == 0 {
               if _lz_bit(st, probs, src, end, 240 + (state << 4) + pos_state) == 0 {
                  if rep0 >= o { bad = true }
                  else {
                     state = state < 7 ? 9 : 11
                     store8(out, load8(out, o - rep0 - 1), o)
                     o += 1
                     skip_copy = true
                  }
               }
            } else {
               mut dist = 0
               if _lz_bit(st, probs, src, end, 216 + state) == 0 { dist = rep1 }
               else {
                  if _lz_bit(st, probs, src, end, 228 + state) == 0 { dist = rep2 }
                  else { dist = rep3 rep3 = rep2 }
                  rep2 = rep1
               }
               rep1 = rep0
               rep0 = dist
            }
            if !bad && !skip_copy {
               ml = _lz_len(st, probs, src, end, 1333, pos_state)
               state = state < 7 ? 8 : 11
            }
         } else {
            rep3 = rep2
            rep2 = rep1
            rep1 = rep0
            ml = _lz_len(st, probs, src, end, 819, pos_state)
            state = state < 7 ? 7 : 10
            def len_state = ml < 4 ? ml : 3
            def slot = _lz_tree(st, probs, src, end, 432 + len_state * 64, 6)
            if slot < 4 { rep0 = slot }
            else {
               def nbits = (slot >> 1) - 1
               mut d = (2 | (slot & 1)) << nbits
               if slot < 14 { d += _lz_rtree(st, probs, src, end, 688 + d - slot, nbits) }
               else {
                  d += _lz_direct(st, src, end, nbits - 4) << 4
                  d += _lz_rtree(st, probs, src, end, 803, 4)
               }
               rep0 = d & _U32
               if rep0 == _U32 { fin = true }
            }
         }
         if !bad && !fin && !skip_copy {
            ml += 2
            if rep0 >= o { bad = true }
            else {
               mut k = 0
               while k < ml && o < out_len {
                  store8(out, load8(out, o - rep0 - 1), o)
                  o += 1
                  k += 1
               }
            }
         }
      }
      if load32(st, 12) != 0 { bad = true }
   }
   free(probs)
   free(st)
   if bad || o != out_len {
      free(out)
      return ""
   }
   _bytes_out(out, o)
}

;; ---------------------------------------------------------------- x86 call/jump filters
fn unfilter_x86(any buf, int n, int cto, bool jcc) str {
   "Undo UPX's CALL/JMP(/Jcc) trick: a 24-bit absolute big-endian target tagged with `cto` becomes a relative displacement again."
   def out = malloc(n + 1)
   if !out { return "" }
   mut i = 0
   while i < n { store8(out, load8(buf, i), i) i += 1 }
   mut k = 0
   while k + 4 < n {
      def op = load8(out, k)
      mut o = 0
      if op == 232 || op == 233 { o = k + 1 }
      elif jcc && op == 15 && k + 5 < n && (load8(out, k + 1) & 240) == 128 { o = k + 2 }
      if o != 0 && o + 4 <= n {
         def jc = (load8(out, o) << 24) | (load8(out, o + 1) << 16) | (load8(out, o + 2) << 8) | load8(out, o + 3)
         if (jc >> 24) == cto {
            def rel = ((jc & 16777215) - o) & _U32
            store8(out, rel & 255, o)
            store8(out, (rel >> 8) & 255, o + 1)
            store8(out, (rel >> 16) & 255, o + 2)
            store8(out, (rel >> 24) & 255, o + 3)
            k = o + 4
         } else { k += 1 }
      } else { k += 1 }
   }
   _bytes_out(out, n)
}

;; ---------------------------------------------------------------- UPX
fn _upx_method_name(int m) str {
   if m == 2 || m == 3 || m == 4 { return "nrv2b" }
   if m == 5 || m == 6 || m == 7 { return "nrv2d" }
   if m == 8 || m == 9 || m == 10 { return "nrv2e" }
   if m == 14 { return "lzma" }
   if m == 0 { return "stored" }
   "method " + to_str(m)
}

fn _upx_format_name(int f) str {
   if f == 12 { return "linux/i386" }
   if f == 22 { return "linux/amd64" }
   if f == 23 { return "linux/arm" }
   if f == 25 { return "linux/arm64" }
   if f == 26 { return "linux/ppc64le" }
   if f == 3 { return "dos/exe" }
   if f == 9 { return "win32/pe" }
   if f == 36 { return "win64/pe" }
   "format " + to_str(f)
}

fn _upx_locate(str d) int {
   "Offset of the l_info 'UPX!' magic that belongs to the loader, or -1."
   mut i = 0
   mut found = -1
   while i + 32 < d.len && found < 0 {
      def p = str.find_from(d, "UPX!", i)
      if p < 0 { break }
      ;; l_info: checksum(4) magic(4) lsize(2) version(1) format(1), then p_info(12) and b_info(12)
      if p >= 4 && p + 32 <= d.len {
         def fmt = load8(d, p + 7)
         def ver = load8(d, p + 6)
         def lsize = _le16(d, p + 4)
         def bsz = _le32(d, p + 20)
         def bcp = _le32(d, p + 24)
         def meth = load8(d, p + 28)
         if ver >= 8 && ver < 32 && fmt > 0 && fmt < 64 && lsize < 65536 && bsz > 0 && bsz < 536870912 && bcp > 0 && bcp <= bsz + 64 && meth < 32 { found = p }
      }
      i = p + 1
   }
   found
}

fn _upx_locate_pe(str d) int {
   "Offset of a PE-style PackHeader ('UPX!' then version, format, method, level), or -1."
   mut i = 0
   while i + 32 < d.len {
      def p = str.find_from(d, "UPX!", i)
      if p < 0 { return -1 }
      if p + 32 <= d.len {
         def ver = load8(d, p + 4)
         def fmt = load8(d, p + 5)
         def meth = load8(d, p + 6)
         def u = _le32(d, p + 16)
         def c = _le32(d, p + 20)
         if ver >= 8 && ver < 32 && (fmt == 9 || fmt == 20 || fmt == 21 || fmt == 36) && meth < 32 && u > 0 && c > 0 && c <= u + 64 && p + 32 + c <= d.len { return p }
      }
      i = p + 1
   }
   -1
}

fn upx_info(any data) dict {
   "Describe a UPX-packed image without unpacking it."
   def d = data
   def p = _upx_locate(d)
   if p < 0 {
      def pp = _upx_locate_pe(d)
      if pp < 0 { return {"packed": false} }
      return {"packed": true, "packer": "upx", "format": _upx_format_name(load8(d, pp + 5)), "format_id": load8(d, pp + 5),
         "version": load8(d, pp + 4), "methods": _upx_method_name(load8(d, pp + 6)), "blocks": 1, "unpacked_bytes": _le32(d, pp + 16),
         "original_size": _le32(d, pp + 24), "offset": pp}
   }
   mut blocks = 0
   mut total = 0
   mut meths = ""
   mut pos = p + 20
   mut guard = 0
   while pos + 12 <= d.len && guard < 4096 {
      def u = _le32(d, pos)
      def c = _le32(d, pos + 4)
      if u == 0 || u > 268435456 || pos + 12 + c > d.len { break }
      def m = load8(d, pos + 8)
      if m > 20 && m != 14 { break }
      def nm = _upx_method_name(m)
      if str.find(meths, nm) < 0 { meths = meths.len > 0 ? meths + "," + nm : nm }
      blocks += 1
      total += u
      pos += 12 + c
      guard += 1
   }
   {"packed": true, "packer": "upx", "format": _upx_format_name(load8(d, p + 7)), "format_id": load8(d, p + 7),
      "version": load8(d, p + 6), "methods": meths, "blocks": blocks, "unpacked_bytes": total,
      "original_size": _le32(d, p + 12), "offset": p}
}

fn _elf_rebuild(str stream, int file_size) str {
   "Put the concatenated PT_LOAD contents of an unpacked ELF back at their file offsets."
   if stream.len < 64 || load8(stream, 0) != 127 || load8(stream, 1) != 69 { return "" }
   def cls = load8(stream, 4)
   mut phoff = 0
   mut phsz = 0
   mut phnum = 0
   if cls == 2 { phoff = _le64(stream, 32) phsz = _le16(stream, 54) phnum = _le16(stream, 56) }
   else { phoff = _le32(stream, 28) phsz = _le16(stream, 42) phnum = _le16(stream, 44) }
   if phoff <= 0 || phsz < 32 || phnum <= 0 || phnum > 256 { return "" }
   def out = malloc(file_size + 1)
   if !out { return "" }
   mut z = 0
   while z <= file_size { store8(out, 0, z) z += 1 }
   mut taken = 0
   mut i = 0
   while i < phnum {
      def ph = phoff + i * phsz
      if ph + phsz > stream.len { free(out) return "" }
      if _le32(stream, ph) == 1 {
         mut off = 0
         mut fsz = 0
         if cls == 2 { off = _le64(stream, ph + 8) fsz = _le64(stream, ph + 32) }
         else { off = _le32(stream, ph + 4) fsz = _le32(stream, ph + 16) }
         if fsz > 0 {
            if taken + fsz > stream.len || off + fsz > file_size { free(out) return "" }
            mut k = 0
            while k < fsz { store8(out, load8(stream, taken + k), off + k) k += 1 }
            taken += fsz
         }
      }
      i += 1
   }
   _bytes_out(out, file_size)
}

fn _elf_load_total(str s) int {
   "Sum of PT_LOAD file sizes named by an ELF header, or -1 when the header is not fully present."
   if s.len < 64 || load8(s, 0) != 127 || load8(s, 1) != 69 { return -1 }
   def cls = load8(s, 4)
   mut phoff = 0
   mut phsz = 0
   mut phnum = 0
   if cls == 2 { phoff = _le64(s, 32) phsz = _le16(s, 54) phnum = _le16(s, 56) }
   else { phoff = _le32(s, 28) phsz = _le16(s, 42) phnum = _le16(s, 44) }
   if phoff <= 0 || phsz < 32 || phnum <= 0 || phnum > 256 || phoff + phnum * phsz > s.len { return -1 }
   mut sum = 0
   mut i = 0
   while i < phnum {
      def ph = phoff + i * phsz
      if _le32(s, ph) == 1 {
         if cls == 2 { sum += _le64(s, ph + 32) } else { sum += _le32(s, ph + 16) }
      }
      i += 1
   }
   sum
}

fn _put(ptr b, int off, int size, int v) int {
   mut i = 0
   while i < size { store8(b, (v >> (8 * i)) & 255, off + i) i += 1 }
   off + size
}

fn _vaddr_off(str s, int phoff, int phnum, int phsz, int va) int {
   mut i = 0
   while i < phnum {
      def ph = phoff + i * phsz
      if _le32(s, ph) == 1 {
         def off = _le64(s, ph + 8)
         def pv = _le64(s, ph + 16)
         def fsz = _le64(s, ph + 32)
         if va >= pv && va < pv + fsz { return va - pv + off }
      }
      i += 1
   }
   -1
}

fn _synth_sections(str s) str {
   "UPX drops the section table. Rebuild one for ELF64 from PT_DYNAMIC and the PT_LOADs so symbol, import and relocation tools work on the result."
   if s.len < 64 || load8(s, 4) != 2 { return s }
   def phoff = _le64(s, 32)
   def phsz = _le16(s, 54)
   def phnum = _le16(s, 56)
   mut dyn_off = -1
   mut dyn_sz = 0
   mut dyn_va = 0
   mut tx_off = -1
   mut tx_sz = 0
   mut tx_va = 0
   mut i = 0
   while i < phnum {
      def ph = phoff + i * phsz
      def t = _le32(s, ph)
      if t == 2 { dyn_off = _le64(s, ph + 8) dyn_sz = _le64(s, ph + 32) dyn_va = _le64(s, ph + 16) }
      if t == 1 && (_le32(s, ph + 4) & 1) != 0 && tx_off < 0 { tx_off = _le64(s, ph + 8) tx_sz = _le64(s, ph + 32) tx_va = _le64(s, ph + 16) }
      i += 1
   }
   if dyn_off < 0 { return s }
   mut symtab = 0
   mut strtab = 0
   mut strsz = 0
   mut rela = 0
   mut relasz = 0
   mut jmprel = 0
   mut pltrelsz = 0
   mut k = dyn_off
   while k + 16 <= dyn_off + dyn_sz && k + 16 <= s.len {
      def tag = _le64(s, k)
      def val = _le64(s, k + 8)
      if tag == 0 { break }
      if tag == 6 { symtab = val }
      elif tag == 5 { strtab = val }
      elif tag == 10 { strsz = val }
      elif tag == 7 { rela = val }
      elif tag == 8 { relasz = val }
      elif tag == 23 { jmprel = val }
      elif tag == 2 { pltrelsz = val }
      k += 16
   }
   mut names = "\0"
   mut recs = []
   mut dynstr_idx = 0
   if symtab != 0 && strtab > symtab {
      recs = append(recs, [".dynsym", 11, 2, symtab, _vaddr_off(s, phoff, phnum, phsz, symtab), strtab - symtab, 2, 1, 8, 24])
   }
   if strtab != 0 && strsz > 0 { recs = append(recs, [".dynstr", 3, 2, strtab, _vaddr_off(s, phoff, phnum, phsz, strtab), strsz, 0, 0, 1, 0]) }
   if rela != 0 && relasz > 0 { recs = append(recs, [".rela.dyn", 4, 2, rela, _vaddr_off(s, phoff, phnum, phsz, rela), relasz, 1, 0, 8, 24]) }
   if jmprel != 0 && pltrelsz > 0 { recs = append(recs, [".rela.plt", 4, 66, jmprel, _vaddr_off(s, phoff, phnum, phsz, jmprel), pltrelsz, 1, 0, 8, 24]) }
   recs = append(recs, [".dynamic", 6, 3, dyn_va, dyn_off, dyn_sz, 2, 0, 8, 16])
   if tx_off >= 0 { recs = append(recs, [".text", 1, 6, tx_va, tx_off, tx_sz, 0, 0, 16, 0]) }
   mut name_offs = []
   mut r = 0
   while r < recs.len {
      name_offs = append(name_offs, names.len)
      names = names + str(recs[r][0]) + "\0"
      r += 1
   }
   def shstr_name = names.len
   names = names + ".shstrtab\0"
   def shstr_off = (s.len + 7) & -8
   def sh_off = (shstr_off + names.len + 7) & -8
   def nsec = recs.len + 2
   def total = sh_off + nsec * 64
   def out = malloc(total + 1)
   if !out { return s }
   mut z = 0
   while z <= total { store8(out, 0, z) z += 1 }
   z = 0
   while z < s.len { store8(out, load8(s, z), z) z += 1 }
   z = 0
   while z < names.len { store8(out, load8(names, z), shstr_off + z) z += 1 }
   _put(out, 40, 8, sh_off)
   _put(out, 58, 2, 64)
   _put(out, 60, 2, nsec)
   _put(out, 62, 2, nsec - 1)
   r = 0
   while r < recs.len {
      def rec = recs[r]
      def at = sh_off + (r + 1) * 64
      _put(out, at, 4, int(name_offs[r]))
      _put(out, at + 4, 4, int(rec[1]))
      _put(out, at + 8, 8, int(rec[2]))
      _put(out, at + 16, 8, int(rec[3]))
      _put(out, at + 24, 8, int(rec[4]))
      _put(out, at + 32, 8, int(rec[5]))
      _put(out, at + 40, 4, int(rec[6]))
      _put(out, at + 44, 4, int(rec[7]))
      _put(out, at + 48, 8, int(rec[8]))
      _put(out, at + 56, 8, int(rec[9]))
      r += 1
   }
   def la = sh_off + (nsec - 1) * 64
   _put(out, la, 4, shstr_name)
   _put(out, la + 4, 4, 3)
   _put(out, la + 24, 8, shstr_off)
   _put(out, la + 32, 8, names.len)
   _put(out, la + 48, 8, 1)
   _bytes_out(out, total)
}

fn _method_decode(any d, int body, int c, int u, int m) str {
   if c == u { return str._substr(d, body, body + c) }
   if m == 2 { return nrv_decode(d, body, body + c, u, 2, 32) }
   if m == 3 { return nrv_decode(d, body, body + c, u, 2, 8) }
   if m == 4 { return nrv_decode(d, body, body + c, u, 2, 16) }
   if m == 5 { return nrv_decode(d, body, body + c, u, 5, 32) }
   if m == 6 { return nrv_decode(d, body, body + c, u, 5, 8) }
   if m == 7 { return nrv_decode(d, body, body + c, u, 5, 16) }
   if m == 8 { return nrv_decode(d, body, body + c, u, 8, 32) }
   if m == 9 { return nrv_decode(d, body, body + c, u, 8, 8) }
   if m == 10 { return nrv_decode(d, body, body + c, u, 8, 16) }
   if m == 14 && c >= 8 { return lzma_decode(d, body + 2, body + c, u, load8(d, body + 1) & 15, load8(d, body + 1) >> 4, load8(d, body) & 7) }
   ""
}

fn _upx_pe(any d, int p) dict {
   "UPX for PE (win32/win64): one PackHeader at the start of UPX1 followed by a single compressed block holding every section's memory image. Returns the flat unpacked image (imports, relocations and resources are stored in UPX's own encoding and are not rebuilt)."
   ;; PackHeader: magic(4) version(1) format(1) method(1) level(1) u_adler(4) c_adler(4) u_len(4) c_len(4) u_file_size(4) filter(1) cto(1) n_mru(1) checksum(1)
   if p + 32 > d.len { return {"ok": false, "packer": "upx", "diagnostic": "truncated PE PackHeader"} }
   def meth = load8(d, p + 6)
   def u_len = _le32(d, p + 16)
   def c_len = _le32(d, p + 20)
   def ft = load8(d, p + 28)
   def cto = load8(d, p + 29)
   def body = p + 32
   if u_len <= 0 || u_len > 536870912 || c_len <= 0 || body + c_len > d.len { return {"ok": false, "packer": "upx", "diagnostic": "PE PackHeader sizes do not fit the file"} }
   mut raw = _method_decode(d, body, c_len, u_len, meth)
   if raw.len != u_len { return {"ok": false, "packer": "upx", "diagnostic": "PE block did not decompress (" + _upx_method_name(meth) + ")"} }
   if ft == 73 { raw = unfilter_x86(raw, raw.len, cto, true) }
   elif ft == 70 { raw = unfilter_x86(raw, raw.len, cto, false) }
   elif ft != 0 { return {"ok": false, "packer": "upx", "diagnostic": "unsupported UPX filter 0x" + str.to_hex(ft, 0)} }
   {"ok": true, "packer": "upx", "format": "pe", "flat": true, "methods": _upx_method_name(meth), "blocks": 1, "data": raw, "bytes": raw.len,
      "note": "flat memory image of the sections; imports/relocations not rebuilt"}
}

fn _upx_flat(any d, int p) dict {
   "Formats that chain b_info blocks like the ELF ones (Mach-O, PE-less stubs): concatenate the decompressed blocks."
   mut pos = p + 20
   mut parts = []
   mut guard = 0
   while guard < 4096 && pos + 12 <= d.len {
      guard += 1
      def u = _le32(d, pos)
      def c = _le32(d, pos + 4)
      if u == 0 { break }
      if u > 268435456 || pos + 12 + c > d.len { break }
      def m = load8(d, pos + 8)
      def ft = load8(d, pos + 9)
      def cto = load8(d, pos + 10)
      mut raw = _method_decode(d, pos + 12, c, u, m)
      if raw.len != u { return {"ok": false, "packer": "upx", "diagnostic": "block " + to_str(parts.len) + " did not decompress"} }
      if ft == 73 { raw = unfilter_x86(raw, raw.len, cto, true) }
      elif ft == 70 { raw = unfilter_x86(raw, raw.len, cto, false) }
      elif ft != 0 { return {"ok": false, "packer": "upx", "diagnostic": "unsupported UPX filter 0x" + str.to_hex(ft, 0)} }
      parts = append(parts, raw)
      pos += 12 + c
   }
   if parts.len == 0 { return {"ok": false, "packer": "upx", "diagnostic": "no blocks"} }
   def whole = str.join(parts, "")
   {"ok": true, "packer": "upx", "flat": true, "blocks": parts.len, "data": whole, "bytes": whole.len,
      "note": "concatenated segment contents; the container loader rebuilds it when it carries a Mach-O/ELF header"}
}

fn upx_unpack(any data) dict {
   "Unpack a UPX-packed ELF. Returns {ok, data, ...} or {ok: false, diagnostic}."
   def d = data
   def info = upx_info(d)
   if !info.get("packed", false) { return {"ok": false, "diagnostic": "not a UPX image"} }
   def p = int(info.get("offset", 0))
   def fmt = int(info.get("format_id", 0))
   if fmt == 9 || fmt == 36 || fmt == 21 || fmt == 20 { return _upx_pe(d, p) }
   if fmt != 12 && fmt != 22 && fmt != 23 && fmt != 25 && fmt != 26 { return _upx_flat(d, p) }
   def file_size = _le32(d, p + 12)
   mut pos = p + 20
   mut parts = []
   mut total = 0
   mut guard = 0
   mut diag = ""
   mut expect = -1
   while diag.len == 0 && guard < 4096 {
      guard += 1
      if expect >= 0 && total >= expect { break }
      if pos + 12 > d.len { diag = "block list runs past the end of the file" break }
      def u = _le32(d, pos)
      def c = _le32(d, pos + 4)
      if u == 0 { break }
      def m = load8(d, pos + 8)
      def ft = load8(d, pos + 9)
      def cto = load8(d, pos + 10)
      def body = pos + 12
      if body + c > d.len || u > 268435456 { diag = "corrupt block header" break }
      mut raw = ""
      if c == u { raw = str._substr(d, body, body + c) }
      elif m == 2 { raw = nrv_decode(d, body, body + c, u, 2, 32) }
      elif m == 3 { raw = nrv_decode(d, body, body + c, u, 2, 8) }
      elif m == 4 { raw = nrv_decode(d, body, body + c, u, 2, 16) }
      elif m == 5 { raw = nrv_decode(d, body, body + c, u, 5, 32) }
      elif m == 6 { raw = nrv_decode(d, body, body + c, u, 5, 8) }
      elif m == 7 { raw = nrv_decode(d, body, body + c, u, 5, 16) }
      elif m == 8 { raw = nrv_decode(d, body, body + c, u, 8, 32) }
      elif m == 9 { raw = nrv_decode(d, body, body + c, u, 8, 8) }
      elif m == 10 { raw = nrv_decode(d, body, body + c, u, 8, 16) }
      elif m == 14 {
         if c < 8 { diag = "short LZMA block" }
         else { raw = lzma_decode(d, body + 2, body + c, u, load8(d, body + 1) & 15, load8(d, body + 1) >> 4, load8(d, body) & 7) }
      } else { diag = "unsupported UPX method " + to_str(m) }
      if diag.len == 0 && raw.len != u { diag = "block " + to_str(parts.len) + " did not decompress (" + _upx_method_name(m) + ")" }
      if diag.len == 0 && ft != 0 {
         if ft == 73 { raw = unfilter_x86(raw, raw.len, cto, true) }
         elif ft == 70 { raw = unfilter_x86(raw, raw.len, cto, false) }
         else { diag = "unsupported UPX filter 0x" + str.to_hex(ft, 0) }
      }
      if diag.len == 0 {
         parts = append(parts, raw)
         total += u
         if expect < 0 { expect = _elf_load_total(str.join(parts, "")) }
      }
      pos = body + c
   }
   if diag.len > 0 { return {"ok": false, "packer": "upx", "diagnostic": diag} }
   def stream = str.join(parts, "")
   def rebuilt = _elf_rebuild(stream, file_size)
   if rebuilt.len == 0 { return {"ok": false, "packer": "upx", "diagnostic": "the unpacked stream is not a loadable ELF", "stream": stream} }
   def full = _synth_sections(rebuilt)
   {"ok": true, "packer": "upx", "format": info.get("format", ""), "methods": info.get("methods", ""),
      "version": info.get("version", 0), "blocks": parts.len, "data": full, "bytes": full.len}
}

;; ---------------------------------------------------------------- registry
fn _section_names(str d) list {
   "Section names of a PE or ELF image, enough to recognise packer-typical layouts."
   mut out = []
   if d.len > 64 && load8(d, 0) == 77 && load8(d, 1) == 90 {
      def pe = _le32(d, 60)
      if pe > 0 && pe + 24 < d.len && load8(d, pe) == 80 && load8(d, pe + 1) == 69 {
         def n = _le16(d, pe + 6)
         def opt = _le16(d, pe + 20)
         mut at = pe + 24 + opt
         mut i = 0
         while i < n && i < 96 && at + 40 <= d.len {
            mut nm = ""
            mut k = 0
            while k < 8 && load8(d, at + k) != 0 { nm = nm + chr(load8(d, at + k)) k += 1 }
            out = append(out, nm)
            at += 40
            i += 1
         }
      }
   }
   out
}

fn identify(any data) list {
   "Name every packer the image shows evidence of: [{name, confidence, unpack, evidence}]."
   def d = data
   mut found = []
   def u = upx_info(d)
   if u.get("packed", false) {
      def ok = true
      found = append(found, {"name": "upx", "confidence": 100, "unpack": ok,
            "evidence": "l_info magic, " + str(u.get("format", "")) + ", " + str(u.get("methods", "")) + ", " + to_str(u.get("blocks", 0)) + " blocks"})
   }
   def secs = _section_names(d)
   mut i = 0
   while i < secs.len {
      def s = str(secs[i])
      mut nm = ""
      if s == "UPX0" || s == "UPX1" || s == "UPX2" { if !u.get("packed", false) { nm = "upx" } }
      elif s == ".aspack" || s == ".adata" { nm = "aspack" }
      elif s == "PEC2TO" || s == "PECompact" || s == "pec1" || s == "pec2" { nm = "pecompact" }
      elif s == ".themida" || s == ".winlice" { nm = "themida" }
      elif s == ".vmp0" || s == ".vmp1" { nm = "vmprotect" }
      elif s == ".petite" { nm = "petite" }
      elif s == "MPRESS1" || s == "MPRESS2" { nm = "mpress" }
      elif s == ".nsp0" || s == ".nsp1" || s == "nsp0" { nm = "nspack" }
      elif s == ".mew" || s == "MEW" { nm = "mew" }
      if nm.len > 0 {
         found = append(found, {"name": nm, "confidence": 80, "unpack": false, "evidence": "section " + s})
      }
      i += 1
   }
   found
}

fn unpack(any data, any opts=dict()) dict {
   "Try every unpacker that recognises the image. Returns {ok, packer, data, layers, ...}; layers lists each packer peeled."
   mut cur = data
   mut layers = []
   mut last = dict()
   mut depth = 0
   while depth < 8 {
      depth += 1
      def ids = identify(cur)
      mut progressed = false
      mut i = 0
      while i < ids.len && !progressed {
         def nm = str(ids[i].get("name", ""))
         if nm == "upx" && ids[i].get("unpack", false) {
            def r = upx_unpack(cur)
            last = r
            if r.get("ok", false) {
               cur = str(r.get("data", ""))
               layers = append(layers, "upx")
               progressed = true
            }
         }
         i += 1
      }
      if !progressed { break }
   }
   if layers.len > 0 { return {"ok": true, "packer": str(layers[0]), "layers": layers, "data": cur, "detail": last} }
   def seen = identify(cur)
   if seen.len > 0 {
      return {"ok": false, "packer": str(seen[0].get("name", "")), "layers": [], "identified": seen,
         "diagnostic": last.len > 0 ? str(last.get("diagnostic", "")) : "identified but no native unpacker for " + str(seen[0].get("name", ""))}
   }
   {"ok": false, "packer": "", "layers": [], "diagnostic": "no known packer"}
}
