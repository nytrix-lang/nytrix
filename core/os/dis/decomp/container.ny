;; Keywords: decompiler container unpack gzip zip ar tar fat macho entropy packer raw
;; Format-agnostic front end: peel wrappers (gzip, zlib, lz4, zip, tar, ar, fat Mach-O, user rules)
;; until a loadable image appears, measure entropy, and wrap headerless blobs as images.
;; References:
;; - core.os.dis.decomp
module core.os.dis.decomp.container(detect, unwrap, entropy, entropy_map, raw_image, guess_arch, packer_hints)
use core
use core.str as str
use core.math.scalar as scalar
use core.math.parse.data.zlib as zl
use core.math.parse.data.lz4 as lz4
use core.os.disasm as dasm
use core.os.dis.decomp.bytes (_u16, _u32)
use core.os.dis.decomp.arm32 as arm32
use core.os.dis.decomp.packers as packers

fn _bytes_at(str d, int a, int b) str { str._substr(d, a, b) }

fn _starts(str d, str hex) bool {
   def want = dasm.unhex(hex)
   if d.len < want.len { return false }
   mut i = 0
   while i < want.len {
      if load8(d, i) != load8(want, i) { return false }
      i += 1
   }
   true
}

fn detect(str d) str {
   "Name the outermost layer of a byte string."
   if d.len < 4 { return "raw" }
   if _starts(d, "7f454c46") { return "elf" }
   if load8(d, 0) == 77 && load8(d, 1) == 90 { return "pe" }
   def m = _u32(d, 0, false)
   if m == 0xcafebabe && d.len > 8 && _u32(d, 4, false) < 32 { return "fat" }
   if m == 0xfeedfacf || m == 0xfeedface || m == 0xcffaedfe || m == 0xcefaedfe { return "macho" }
   if load8(d, 0) == 0x1f && load8(d, 1) == 0x8b { return "gzip" }
   if load8(d, 0) == 0x78 && (load8(d, 1) == 0x9c || load8(d, 1) == 0x01 || load8(d, 1) == 0xda || load8(d, 1) == 0x5e) { return "zlib" }
   if m == 0x04224d18 || _u32(d, 0, true) == 0x184d2204 { return "lz4" }
   if load8(d, 0) == 80 && load8(d, 1) == 75 && (load8(d, 2) == 3 || load8(d, 2) == 5) { return "zip" }
   if d.len > 8 && _bytes_at(d, 0, 8) == "!<arch>\n" { return "ar" }
   if d.len > 262 && _bytes_at(d, 257, 262) == "ustar" { return "tar" }
   "raw"
}

;; ---------------------------------------------------------------- entropy
fn entropy(str d, int off=0, int n=65536) f64 {
   "Shannon entropy in bits per byte of d[off, off+n)."
   def end = off + n > d.len ? d.len : off + n
   if end - off < 16 { return 0.0 }
   mut counts = []
   mut i = 0
   while i < 256 { counts = append(counts, 0) i += 1 }
   i = off
   while i < end {
      def b = load8(d, i)
      counts[b] = int(counts[b]) + 1
      i += 1
   }
   def total = float(end - off)
   mut e = 0.0
   i = 0
   while i < 256 {
      def c = int(counts[i])
      if c > 0 {
         def p = float(c) / total
         e -= p * scalar.log2(p)
      }
      i += 1
   }
   e
}

fn entropy_map(str d, int block=4096, int limit=64) list {
   "[offset, entropy] per block; packed or encrypted regions stand out above ~7.2."
   mut out = []
   mut off = 0
   while off < d.len && out.len < limit {
      out = append(out, [off, entropy(d, off, block)])
      off += block
   }
   out
}

;; ---------------------------------------------------------------- codecs
fn _gunzip(str d) str {
   if d.len < 18 { return "" }
   def flags = load8(d, 3)
   mut pos = 10
   if (flags & 4) != 0 { pos += 2 + _u16(d, pos) }
   if (flags & 8) != 0 { while pos < d.len && load8(d, pos) != 0 { pos += 1 } pos += 1 }
   if (flags & 16) != 0 { while pos < d.len && load8(d, pos) != 0 { pos += 1 } pos += 1 }
   if (flags & 2) != 0 { pos += 2 }
   if pos >= d.len - 8 { return "" }
   _raw_inflate(_bytes_at(d, pos, d.len - 8))
}

;; raw deflate -> wrap as a zlib stream (the checksum trailer is not verified by the inflater)
fn _raw_inflate(str body) str { zl.decompress_deflate(body) }

fn _codec(str name, any d) any {
   if name == "gzip" { return _gunzip(d) }
   if name == "zlib" { return zl.decompress_zlib(d) }
   if name == "lz4" { return lz4.decompress_frame(d) }
   if name == "deflate" { return _raw_inflate(d) }
   if name == "none" { return d }
   ""
}

fn _xor(any d, int key) str {
   mut b = str.Builder(d.len + 16)
   mut i = 0
   while i < d.len {
      b = str.builder_append_byte(b, load8(d, i) ^ key)
      i += 1
   }
   def out = str.builder_to_str(b)
   str.builder_free(b)
   out
}

;; ---------------------------------------------------------------- archives
fn _looks_image(str d) bool {
   def k = detect(d)
   k == "elf" || k == "pe" || k == "macho" || k == "fat"
}

fn _pick(list members) str {
   ;; prefer a loadable image, then the largest member
   mut best = ""
   mut i = 0
   while i < members.len {
      def m = str(members[i])
      if _looks_image(m) && !_looks_image(best) { best = m }
      elif _looks_image(m) == _looks_image(best) && m.len > best.len { best = m }
      i += 1
   }
   best
}

fn _zip_members(str d) list {
   mut end = d.len - 22
   while end >= 0 && end >= d.len - 65557 {
      if _u32(d, end) == 0x06054b50 { break }
      end -= 1
   }
   if end < 0 { return [] }
   mut count = _u16(d, end + 10)
   mut pos = _u32(d, end + 16)
   mut out = []
   while count > 0 && pos + 46 <= d.len && _u32(d, pos) == 0x02014b50 {
      def method = _u16(d, pos + 10)
      def csize = _u32(d, pos + 20)
      def nlen = _u16(d, pos + 28)
      def elen = _u16(d, pos + 30)
      def clen = _u16(d, pos + 32)
      def lho = _u32(d, pos + 42)
      if lho + 30 <= d.len && _u32(d, lho) == 0x04034b50 {
         def ds = lho + 30 + _u16(d, lho + 26) + _u16(d, lho + 28)
         if ds + csize <= d.len && csize > 0 {
            def body = _bytes_at(d, ds, ds + csize)
            if method == 0 { out = append(out, body) }
            elif method == 8 { def inf = _raw_inflate(body) if inf.len > 0 { out = append(out, inf) } }
         }
      }
      pos += 46 + nlen + elen + clen
      count -= 1
   }
   out
}

fn _tar_members(str d) list {
   mut out = []
   mut pos = 0
   while pos + 512 <= d.len {
      if load8(d, pos) == 0 { break }
      mut size = 0
      mut i = 0
      while i < 11 {
         def c = load8(d, pos + 124 + i)
         if c >= 48 && c <= 55 { size = size * 8 + (c - 48) }
         i += 1
      }
      if pos + 512 + size > d.len { break }
      if size > 0 && load8(d, pos + 156) != 53 { out = append(out, _bytes_at(d, pos + 512, pos + 512 + size)) }
      pos += 512 + ((size + 511) / 512) * 512
   }
   out
}

fn _ar_members(str d) list {
   mut out = []
   mut pos = 8
   while pos + 60 <= d.len {
      mut size = 0
      mut i = 0
      while i < 10 {
         def c = load8(d, pos + 48 + i)
         if c >= 48 && c <= 57 { size = size * 10 + (c - 48) }
         i += 1
      }
      def start = pos + 60
      if start + size > d.len { break }
      if size > 0 { out = append(out, _bytes_at(d, start, start + size)) }
      pos = start + size + (size & 1)
   }
   out
}

fn _fat_slice(str d) str {
   ;; big-endian header: magic, count, then 20-byte records (cputype, subtype, offset, size, align)
   def n = _u32(d, 4, false)
   mut first = ""
   mut i = 0
   while i < n && i < 16 {
      def rec = 8 + i * 20
      def cpu = _u32(d, rec, false)
      def off = _u32(d, rec + 8, false)
      def sz = _u32(d, rec + 12, false)
      if off + sz <= d.len && sz > 0 {
         def sl = _bytes_at(d, off, off + sz)
         if cpu == 0x01000007 { return sl }
         if first.len == 0 { first = sl }
      }
      i += 1
   }
   first
}

;; ---------------------------------------------------------------- unwrap
fn _apply_rule(any d, dict rule) any {
   ;; declarative unpacker: {"magic": hex, "skip": n, "xor": k, "codec": gzip|zlib|lz4|deflate|none}
   def magic = str(rule.get("magic", ""))
   if magic.len > 0 && !_starts(d, magic) { return "" }
   def skip = int(rule.get("skip", 0))
   if skip >= d.len { return "" }
   mut body = skip > 0 ? _bytes_at(d, skip, d.len) : d
   if int(rule.get("xor", -1)) >= 0 { body = _xor(body, int(rule.get("xor", 0))) }
   def codec = str(rule.get("codec", "none"))
   _codec(codec, body)
}

fn unwrap(str data, any opts=dict()) dict {
   "Peel known and user-declared wrappers. Returns {data, chain, kind}; chain lists each layer removed."
   mut d = data
   mut chain = []
   mut depth = 0
   def rules = opts.get("unpackers", [])
   while depth < 8 {
      depth += 1
      mut next = ""
      mut layer = ""
      mut ri = 0
      while ri < rules.len && next.len == 0 {
         def r = rules[ri]
         def out = _apply_rule(d, r)
         if out.len > 0 && out != d { next = out layer = str(r.get("name", "rule")) }
         ri += 1
      }
      if next.len == 0 {
         def k = detect(d)
         if k == "gzip" || k == "zlib" || k == "lz4" { next = _codec(k, d) layer = k }
         elif k == "fat" { next = _fat_slice(d) layer = "fat" }
         elif k == "zip" { next = _pick(_zip_members(d)) layer = "zip" }
         elif k == "tar" { next = _pick(_tar_members(d)) layer = "tar" }
         elif k == "ar" { next = _pick(_ar_members(d)) layer = "ar" }
         if next.len == 0 && (k == "elf" || k == "pe" || k == "macho") && str.find(d, "UPX!") >= 0 {
            def up = packers.upx_unpack(d)
            if up.get("ok", false) { next = str(up.get("data", "")) layer = "upx" }
         }
      }
      if next.len == 0 { break }
      chain = append(chain, layer)
      d = next
   }
   {"data": d, "chain": chain, "kind": detect(d)}
}

;; ---------------------------------------------------------------- headerless blobs
fn guess_arch(str d) str {
   "Pick the architecture whose decoder accepts the most of the leading bytes and sees code-shaped instructions."
   def n = d.len > 384 ? 384 : d.len
   if n < 8 { return "x86_64" }
   mut probe = []
   mut k = 0
   while k < n { probe = append(probe, load8(d, k)) k += 1 }
   mut probe4 = []
   k = 0
   while k < (n & -4) { probe4 = append(probe4, load8(d, k)) k += 1 }
   mut best = "x86_64"
   mut best_score = -1
   def names = ["x86_64", "aarch64", "riscv64", "arm"]
   mut i = 0
   while i < names.len {
      def a = str(names[i])
      def rows = a == "arm" ? arm32.rows(str._substr(d, 0, n & -4), 0) : dasm.disasm_lines(a == "x86_64" ? probe : probe4, a, 0)
      mut covered = 0
      mut shape = 0
      mut j = 0
      while j < rows.len {
         def m = str(rows[j][1])
         def ln = int(rows[j][3])
         if m != "unsupported" && m != "(bad)" && !str.startswith(m, "unk") {
            covered += ln
            if m == "ret" || m == "call" || m == "bl" || m == "push" || m == "stp" || m == "jal" || m == "jalr" || m == "bx" { shape += 1 }
         }
         j += 1
      }
      def score = covered * 100 / (n > 0 ? n : 1) + shape * 8
      if score > best_score { best_score = score best = a }
      i += 1
   }
   best
}

fn raw_image(str d, any opts=dict()) dict {
   "Wrap a headerless blob as a single-segment image at opts.base (default 0x1000)."
   def base = int(opts.get("base", 4096))
   def arch = str(opts.get("arch", "")).len > 0 ? str(opts.get("arch", "")) : guess_arch(d)
   {"ok": true, "path": "", "name": "blob", "raw": true,
      "header": {"machine": arch, "bits": arch == "arm" ? 32 : 64, "entry": base + int(opts.get("entry", 0)), "ok": true},
      "data": d, "sections": [{"index": 1, "name": ".text", "type": 1, "flags": 6, "addr": base, "offset": 0, "size": d.len, "exec": true, "align": 16}],
      "segments": [{"index": 0, "type": 1, "flags": 5, "offset": 0, "vaddr": base, "filesz": d.len, "memsz": d.len, "align": 16, "load": true}],
      "symbols": [], "functions": [], "imports": [], "relocations": [], "import_sites": [], "strings": []}
}

;; ---------------------------------------------------------------- packer hints
fn packer_hints(str d, dict bin) list {
   "Format-independent evidence that code is compressed, encrypted or self-modifying."
   mut hints = []
   def whole = entropy(d, 0, 262144)
   if whole > 7.2 { hints = append(hints, "high overall entropy " + to_str(int(whole * 100) / 100.0)) }
   def secs = bin.get("sections", [])
   mut i = 0
   mut exec_high = 0
   mut writable_exec = 0
   while i < secs.len {
      def s = secs[i]
      def off = int(s.get("offset", 0))
      def sz = int(s.get("size", 0))
      def fl = int(s.get("flags", 0))
      if sz > 256 && off + sz <= d.len {
         def e = entropy(d, off, sz > 65536 ? 65536 : sz)
         if e > 7.0 && (fl & 4) != 0 { exec_high += 1 }
      }
      if (fl & 4) != 0 && (fl & 1) != 0 { writable_exec += 1 }
      i += 1
   }
   if exec_high > 0 { hints = append(hints, "executable section with entropy above 7.0") }
   if writable_exec > 0 { hints = append(hints, "section both writable and executable") }
   def imports = bin.get("imports", [])
   if !bin.get("raw", false) && imports.len > 0 && imports.len < 6 { hints = append(hints, "almost no imports (" + to_str(imports.len) + ")") }
   if secs.len > 0 && secs.len < 4 && !bin.get("raw", false) { hints = append(hints, "unusually few sections") }
   hints
}
