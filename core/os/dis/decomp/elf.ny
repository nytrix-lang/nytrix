;; Keywords: elf sections symbols relocations imports disassembly flirt
;; ELF loading, recovery, symbols, imports, disassembly, and FLIRT signatures.
;; References:
;; - core.os.dis.decomp
module core.os.dis.decomp.elf *
use core
use core.primitives (band, bshr)
use core.str as str
use core.os as os
use core.os.path as path
use core.os.time as ostime
use core.os.disasm as dasm
use core.os.dis.decomp.a64 as a64
use core.os.dis.decomp.rv64 as rv64
use core.os.dis.decomp.arm32 as arm32
use core.os.dis.strings as rev_strings
use core.os.dis.decomp.tools (tool_status, demangle)
use core.os.dis.decomp.elfdefs (machine, file_type, symbol_bind, symbol_type, segment_perms)
use core.os.dis.decomp.bytes (_u16, _u32, _u64, _slice, _slice_list, _cstring)
use core.os.dis.decomp.source (_read, _source_data, _looks_path)
use core.os.dis.decomp.collections (_list_has, _append_unique, _append_all_unique, _symbols_intersect)
use core.os.dis.decomp.pe as pe
use core.os.dis.decomp.macho as macho

def SHT_SYMTAB = 2
def SHT_STRTAB = 3
def SHT_RELA = 4
def SHT_REL = 9
def SHT_DYNSYM = 11
def PT_LOAD = 1
def PF_X = 1
def SHF_ALLOC = 2
def SHF_EXECINSTR = 4
mut _smt_archetype_proof_cache = dict()

fn _has_analysis_header(any source) bool {
   if !is_dict(source) { return false }
   def h = source.get("header", dict())
   is_dict(h) && h.len > 0
}

fn _elf_safe_name(str n, str fallback) str {
   if n.len == 0 { return fallback }
   mut out = ""
   mut i = 0
   while i < n.len {
      def c = load8(n, i)
      out = out + ((str.ascii_is_alnum(c) || c == 95) ? chr(c) : "_")
      i += 1
   }
   out.len == 0 ? fallback : out
}

fn sleep(any seconds) any {
   "Pause the current thread for `seconds`; useful for paced reversing automation."
   ostime.sleep(int(seconds))
}

fn msleep(any ms) any {
   "Pause the current thread for `ms` milliseconds."
   ostime.msleep(int(ms))
}

fn _machine(int id) str {
   machine(id)
}

fn _elf_type(int id) str {
   file_type(id)
}

fn _sym_bind(int info) str {
   symbol_bind(info)
}

fn _sym_type(int info) str {
   symbol_type(info)
}

fn _hex(int v) str { "0x" + str.to_hex(v, 0) }

fn _seg_perms(int flags) str {
   segment_perms(flags)
}

fn _section_call_targets(dict bin, dict section, int max_bytes=512) list {
   "Find direct call destinations while recovering functions from one ELF section."
   def rows = disassemble(bin, section, max_bytes)
   def a = arch(bin)
   mut out = []
   mut i = 0
   while i < rows.len {
      def row = rows[i]
      if dasm.instruction_kind(a, row[1]) == "call" && str.find(row[2], "[") < 0 {
         def target = dasm.target_address(row, a)
         if target != 0 { out = out.append({"target": target, "name": "sub_" + str.to_hex(target, 0), "kind": "direct"}) }
      }
      i += 1
   }
   out
}

@returns_owned
fn _elf_source_data(any source) str {
   def raw = is_dict(source) && source.contains("data") ? source.get("data", "") : source
   if is_bytes(raw) {
      mut buf = str.Builder(raw.len)
      mut i = 0
      while i < raw.len {
         buf = str.builder_append_byte(buf, load8(raw, i))
         i += 1
      }
      def data = str.builder_to_str(buf)
      str.builder_free(buf)
      return data
   }
   _source_data(source)
}

fn elf_header(any source) dict {
   "Parse an ELF header from a path, bytes, or an analysis record."
   def b = _elf_source_data(source)
   if b.len < 16 { return {"ok": false, "format": "unknown", "reason": "too_small"} }
   if load8(b, 0) != 0x7f || load8(b, 1) != 69 || load8(b, 2) != 76 || load8(b, 3) != 70 {
      return {"ok": false, "format": "unknown", "reason": "not_elf"}
   }
   def cls = load8(b, 4)
   def encoding = load8(b, 5)
   if (cls != 1 && cls != 2) || (encoding != 1 && encoding != 2) || load8(b, 6) != 1 {
      return {"ok": false, "format": "elf", "reason": "invalid_ident"}
   }
   def le = encoding == 1
   def bits = cls == 2 ? 64 : 32
   def header_size = bits == 64 ? 64 : 52
   if b.len < header_size { return {"ok": false, "format": "elf", "reason": "truncated_header"} }
   def ehsize = _u16(b, bits == 64 ? 52 : 40, le)
   if ehsize != header_size || _u32(b, 20, le) != 1 {
      return {"ok": false, "format": "elf", "reason": "invalid_header"}
   }
   if bits == 64 {
      return {"ok": true, "format": "elf", "bits": 64, "little": le, "type": _elf_type(_u16(b, 16, le)),
         "machine": _machine(_u16(b, 18, le)), "machine_id": _u16(b, 18, le),
         "entry": _u64(b, 24, le), "phoff": _u64(b, 32, le), "shoff": _u64(b, 40, le),
         "flags": _u32(b, 48, le), "ehsize": _u16(b, 52, le), "phentsize": _u16(b, 54, le),
         "phnum": _u16(b, 56, le), "shentsize": _u16(b, 58, le), "shnum": _u16(b, 60, le),
         "shstrndx": _u16(b, 62, le)}
   }
   return {"ok": true, "format": "elf", "bits": 32, "little": le, "type": _elf_type(_u16(b, 16, le)),
      "machine": _machine(_u16(b, 18, le)), "machine_id": _u16(b, 18, le),
      "entry": _u32(b, 24, le), "phoff": _u32(b, 28, le), "shoff": _u32(b, 32, le),
      "flags": _u32(b, 36, le), "ehsize": _u16(b, 40, le), "phentsize": _u16(b, 42, le),
      "phnum": _u16(b, 44, le), "shentsize": _u16(b, 46, le), "shnum": _u16(b, 48, le),
      "shstrndx": _u16(b, 50, le)}
}

fn _section_record(str b, int off, int i, bool le, int bits) dict {
   def name_off = _u32(b, off, le)
   def section_type = _u32(b, off + 4, le)
   if bits == 64 {
      def flags = _u64(b, off + 8, le)
      def addr = _u64(b, off + 16, le)
      def file_off = _u64(b, off + 24, le)
      def size = _u64(b, off + 32, le)
      def link = _u32(b, off + 40, le)
      def info = _u32(b, off + 44, le)
      def align = _u64(b, off + 48, le)
      def entsize = _u64(b, off + 56, le)
      return {"index": i, "name_off": name_off, "type": section_type, "flags": flags,
         "addr": addr, "offset": file_off, "size": size, "link": link, "info": info,
         "align": align, "entsize": entsize}
   }
   {"index": i, "name_off": name_off, "type": section_type,
      "flags": _u32(b, off + 8, le), "addr": _u32(b, off + 12, le), "offset": _u32(b, off + 16, le),
      "size": _u32(b, off + 20, le), "link": _u32(b, off + 24, le), "info": _u32(b, off + 28, le),
      "align": _u32(b, off + 32, le), "entsize": _u32(b, off + 36, le)}
}

fn _file_range(str b, int off, int size) bool {
   off >= 0 && off <= b.len && size >= 0 && size <= b.len - off
}

fn _section_table(str b, dict h) list {
   if !h.get("ok", false) { return [] }
   def le = h.get("little", true)
   def bits = h.get("bits", 64)
   def shoff = int(h.get("shoff", 0))
   def entsz = int(h.get("shentsize", 0))
   def n = int(h.get("shnum", 0))
   if shoff <= 0 || shoff > b.len || entsz < (bits == 64 ? 64 : 40) || n <= 0 { return [] }
   if n > (b.len - shoff) / entsz { return [] }
   mut raw = []
   mut i = 0
   while i < n {
      def off = shoff + i * entsz
      if off + entsz > b.len { break }
      raw = raw.append(_section_record(b, off, i, le, bits))
      i += 1
   }
   def shidx = int(h.get("shstrndx", -1))
   mut names_base = -1
   mut names_size = 0
   if shidx >= 0 && shidx < raw.len {
      def sh = raw[shidx]
      def base = int(sh.get("offset", 0))
      def size = int(sh.get("size", 0))
      if sh.get("type", 0) == SHT_STRTAB && _file_range(b, base, size) {
         names_base = base
         names_size = size
      }
   }
   mut out = []
   i = 0
   while i < raw.len {
      def s = raw[i]
      def noff = int(s.get("name_off", 0))
      out = out.append(s.set("name", names_base >= 0 && noff >= 0 && noff < names_size ? _cstring(b, names_base + noff, min(4096, names_size - noff)) : ""))
      i += 1
   }
   out
}

fn sections(any source) list {
   "Return section records. Loaded records return their cached sections; raw
   sources are parsed as ELF(or the containing format's loader)."
   if is_dict(source) && source.contains("sections") { return source.get("sections", []) }
   def b = _elf_source_data(source)
   _section_table(b, elf_header(b))
}

fn section(any source, str name) dict {
   "Find one ELF section by name."
   def ss = is_dict(source) && source.contains("sections") ? source.get("sections", []) : sections(source)
   def wanted = to_str(name)
   mut i = 0
   while i < ss.len {
      def row = ss[i]
      def found_name = to_str(row.get("name", ""))
      if found_name == wanted { return row }
      i += 1
   }
   dict()
}

fn section_bytes(any source, str name) str {
   "Return raw bytes for a section name."
   def b = _elf_source_data(source)
   def s = section(source, name)
   if s.len == 0 || s.get("type", 0) == 8 { return "" }
   def off = int(s.get("offset", 0))
   def size = int(s.get("size", 0))
   if !_file_range(b, off, size) { return "" }
   _slice(b, off, size)
}

@returns_owned
fn _segment_record(str b, int off, int i, bool le, int bits) dict {
   def segment_type = _u32(b, off, le)
   if bits == 64 {
      def flags = _u32(b, off + 4, le)
      def file_off = _u64(b, off + 8, le)
      def vaddr = _u64(b, off + 16, le)
      def filesz = _u64(b, off + 32, le)
      def memsz = _u64(b, off + 40, le)
      def align = _u64(b, off + 48, le)
      return {"index": i, "type": segment_type, "flags": flags, "offset": file_off,
         "vaddr": vaddr, "filesz": filesz, "memsz": memsz, "align": align,
         "load": segment_type == PT_LOAD}
   }
   def file_off = _u32(b, off + 4, le)
   def vaddr = _u32(b, off + 8, le)
   def filesz = _u32(b, off + 16, le)
   def memsz = _u32(b, off + 20, le)
   def flags = _u32(b, off + 24, le)
   def align = _u32(b, off + 28, le)
   {"index": i, "type": segment_type, "offset": file_off, "vaddr": vaddr,
      "filesz": filesz, "memsz": memsz, "flags": flags, "align": align,
      "load": segment_type == PT_LOAD}
}

@returns_owned
fn segments(any source) list {
   "Return segment/load records. Loaded records return their cached segments;
   raw sources are parsed as ELF(or the containing format's loader)."
   if is_dict(source) && source.contains("segments") {
      mut copied = []
      def existing = source.get("segments", [])
      mut index = 0
      while index < existing.len {
         copied = copied.append(dict_clone(existing[index]))
         index += 1
      }
      return copied
   }
   def b = _elf_source_data(source)
   def h = elf_header(b)
   if !h.get("ok", false) { return [] }
   def le = h.get("little", true)
   def bits = h.get("bits", 64)
   def phoff = int(h.get("phoff", 0))
   def entsz = int(h.get("phentsize", 0))
   def n = int(h.get("phnum", 0))
   if phoff <= 0 || phoff > b.len || entsz < (bits == 64 ? 56 : 32) || n <= 0 { return [] }
   if n > (b.len - phoff) / entsz { return [] }
   mut out = []
   mut i = 0
   while i < n {
      def off = phoff + i * entsz
      if off + entsz > b.len { break }
      out = out.append(_segment_record(b, off, i, le, bits))
      i += 1
   }
   out
}

fn _symbol_info(str b, int off, int bits) int {
   bits == 64 ? load8(b, off + 4) : load8(b, off + 12)
}

fn _symbol_shndx(str b, int off, bool le, int bits) int {
   bits == 64 ? _u16(b, off + 6, le) : _u16(b, off + 14, le)
}

fn _symbol_value(str b, int off, bool le, int bits) int {
   bits == 64 ? _u64(b, off + 8, le) : _u32(b, off + 4, le)
}

fn _symbol_size(str b, int off, bool le, int bits) int {
   bits == 64 ? _u64(b, off + 16, le) : _u32(b, off + 8, le)
}

@returns_owned
fn _symbol_record(str b, dict h, int off, int idx, str nm, any source_name) dict {
   def le = h.get("little", true)
   def bits = h.get("bits", 64)
   {"index": idx, "name": nm, "value": _symbol_value(b, off, le, bits),
      "size": _symbol_size(b, off, le, bits), "shndx": _symbol_shndx(b, off, le, bits),
      "bind": _sym_bind(_symbol_info(b, off, bits)),
      "type": _sym_type(_symbol_info(b, off, bits)), "source": source_name}
}

@returns_owned
fn _symbols_from_section(str b, dict h, list ss, dict symsec) list {
   def le = h.get("little", true)
   def bits = h.get("bits", 64)
   def ent = int(symsec.get("entsize", bits == 64 ? 24 : 16))
   if ent < (bits == 64 ? 24 : 16) { return [] }
   def stridx = int(symsec.get("link", -1))
   mut tab_base = -1
   mut tab_size = 0
   if stridx >= 0 && stridx < ss.len {
      def st = ss[stridx]
      def base = int(st.get("offset", 0))
      def size = int(st.get("size", 0))
      if st.get("type", 0) == SHT_STRTAB && _file_range(b, base, size) {
         tab_base = base
         tab_size = size
      }
   }
   mut out = []
   mut off = int(symsec.get("offset", 0))
   def size = int(symsec.get("size", 0))
   if !_file_range(b, off, size) { return [] }
   def end = off + size
   mut idx = 0
   ;; ny-fmt: accept NYAUD1107 reason off advances by the validated entry size on each pass.
   while ent <= end - off {
      def name_off = _u32(b, off, le)
      def nm = tab_base >= 0 && name_off >= 0 && name_off < tab_size ? _cstring(b, tab_base + name_off, min(4096, tab_size - name_off)) : ""
      def symbol = _symbol_record(b, h, off, idx, nm, symsec.get("name", ""))
      if nm.len > 0 || symbol.get("value", 0) != 0 {
         out = out.append(symbol)
      }
      off += ent
      idx += 1
   }
   out
}

@returns_owned
fn symbols(any source) list {
   "Return symbol records. Loaded records return their cached symbols; raw
   sources are parsed as ELF(or the containing format's loader)."
   if is_dict(source) && source.contains("symbols") {
      mut copied = []
      def existing = source.get("symbols", [])
      mut index = 0
      while index < existing.len {
         copied = copied.append(dict_clone(existing[index]))
         index += 1
      }
      return copied
   }
   def b = _elf_source_data(source)
   def h = elf_header(b)
   def ss = _section_table(b, h)
   mut out = []
   mut i = 0
   while i < ss.len {
      def s = ss[i]
      def t = int(s.get("type", 0))
      if t == SHT_SYMTAB || t == SHT_DYNSYM {
         def part = _symbols_from_section(b, h, ss, s)
         mut j = 0
         while j < part.len {
            ;; Clone into the result list: records returned by the temporary
            ;; section list do not remain valid after `part` leaves scope.
            out = out.append(dict_clone(part[j]))
            j += 1
         }
      }
      i += 1
   }
   out
}

fn _display_symbol(str name) str {
   def d = demangle(name)
   if d == name { return name }
   def p = str.find(d, "(")
   mut base = p > 0 ? str.strip(slice(d, 0, p, 1)) : d
   base = str.str_replace(base, "::", "_")
   base = str.str_replace(base, "~", "dtor_")
   base = str.str_replace(base, " ", "_")
   base
}

@returns_owned
fn functions(any source) list {
   "Return recovered functions for loaded binaries, or function symbols for raw sources."
   if is_dict(source) && source.contains("functions") {
      mut copied = []
      def existing = source.get("functions", [])
      mut index = 0
      while index < existing.len {
         copied = copied.append(dict_clone(existing[index]))
         index += 1
      }
      return copied
   }
   mut out = []
   def sy = is_dict(source) && source.contains("symbols") ? source.get("symbols", []) : symbols(source)
   mut i = 0
   while i < sy.len {
      def s = sy[i]
      if str(s.get("type", "")) == "function" &&
      int(s.get("value", 0)) > 0 {
         out = out.append(dict_clone(s))
      }
      i += 1
   }
   out
}

@returns_owned
fn executable_sections(any source) list {
   "Return executable sections, usually `.init`, `.plt`, `.text`, `.fini`."
   def ss = is_dict(source) && source.contains("sections") ? source.get("sections", []) : sections(source)
   mut out = []
   mut i = 0
   while i < ss.len {
      def s = ss[i]
      def exe = s.contains("exec") ? s.get("exec", false) : (int(s.get("flags", 0)) & SHF_EXECINSTR) != 0
      if exe && s.get("type", 0) != 8 && int(s.get("size", 0)) > 0 {
         def raw_name = s.get("name", "")
         def name = is_str(raw_name) ? str._substr(raw_name, 0, raw_name.len) : ""
         out = out.append({"index": int(s.get("index", i)), "name": name,
               "addr": int(s.get("addr", 0)), "offset": int(s.get("offset", 0)),
               "size": int(s.get("size", 0)), "flags": int(s.get("flags", 0)),
               "type": int(s.get("type", 0)), "exec": true})
      }
      i += 1
   }
   if out.len == 0 {
      def segs = is_dict(source) && source.contains("segments") ? source.get("segments", []) : segments(source)
      mut i = 0
      while i < segs.len {
         def s = segs[i]
         if s.get("load", false) && (int(s.get("flags", 0)) & PF_X) != 0 && int(s.get("filesz", 0)) > 0 {
            def index = int(s.get("index", i))
            def name = "load_" + to_str(index)
            def owned_name = str._substr(name, 0, name.len)
            out = out.append({"index": index, "name": owned_name,
                  "addr": int(s.get("vaddr", 0)), "vaddr": int(s.get("vaddr", 0)),
                  "offset": int(s.get("offset", 0)), "size": int(s.get("filesz", 0)),
                  "filesz": int(s.get("filesz", 0)), "memsz": int(s.get("memsz", 0)),
                  "flags": int(s.get("flags", 0)), "type": int(s.get("type", 0)),
                  "load": true, "exec": true})
         }
         i += 1
      }
   }
   out
}

@returns_owned
fn _section_for_addr(dict bin, int addr) dict {
   def xs = executable_sections(bin)
   mut i = 0
   while i < xs.len {
      def s = xs[i]
      def start = int(s.get("addr", 0))
      def size = int(s.get("size", 0))
      def end = start + size
      if addr >= start && addr < end {
         def raw_name = s.get("name", "")
         def name = is_str(raw_name) ? str._substr(raw_name, 0, raw_name.len) : ""
         return {"name": name, "addr": start, "size": size}
      }
      i += 1
   }
   dict()
}

fn _any_section_for_addr(dict bin, int addr) dict {
   def xs = bin.get("sections", [])
   mut i = 0
   while i < xs.len {
      def s = xs[i]
      def start = int(s.get("addr", 0))
      def end = start + int(s.get("size", 0))
      if addr >= start && addr < end { return s }
      i += 1
   }
   dict()
}

fn _function_origin(dict f) str {
   def origin = f.get("origin", "")
   if is_str(origin) && origin.len > 0 { return origin }
   def source = f.get("source", "")
   if source == "entry" || source == "exec_section" || source == "prologue" || source == "call_target" || source == "symbol" {
      return source
   }
   "symbol"
}

fn _next_function_addr(list fs, int addr) int {
   ;; Callers pass a sorted, normalized snapshot. Find the first strict
   ;; successor without rescanning every record for each extent query.
   mut lo = 0
   mut hi = fs.len
   while lo < hi {
      def mid = (lo + hi) / 2
      def value = int(fs[mid].get("value", fs[mid].get("addr", 0)))
      if value <= addr { lo = mid + 1 } else { hi = mid }
   }
   lo < fs.len ? int(fs[lo].get("value", fs[lo].get("addr", 0))) : 0
}

@returns_owned
fn _extent_from_functions(dict bin, dict f, list fs, int max_bytes=4096, int indexed_next=-1) dict {
   def start = int(f.get("value", f.get("addr", 0)))
   def origin = _function_origin(f)
   ;; `function_at` exposes an inferred size to callers. It remains inferred
   ;; when passed back through `function_extent`, rather than becoming a new
   ;; declared boundary. Executable-section records are section markers too.
   mut int declared = max(0, int(f.get("size", 0)))
   if f.get("inferred_size", false) || origin == "exec_section" { declared = 0 }
   def sec = _section_for_addr(bin, start)
   def sec_end = sec.len > 0 ? int(sec.get("addr", 0)) + int(sec.get("size", 0)) : start + max_bytes
   def next = indexed_next >= 0 ? indexed_next : _next_function_addr(fs, start)
   mut int natural_end = sec_end
   if next > 0 { natural_end = next }
   if declared > 0 { natural_end = start + declared }
   mut int extent_end = int(natural_end)
   if extent_end <= start { extent_end = start + max(1, max_bytes) }
   if max_bytes > 0 && extent_end > start + max_bytes { extent_end = start + max_bytes }
   if sec_end > start && extent_end > sec_end { extent_end = sec_end }
   def mapping = _file_mapping(bin, start)
   if mapping.len > 0 {
      def int file_end = start + int(mapping.get("size", 0))
      if extent_end > file_end { extent_end = file_end }
   }
   {"name": f.get("name", "sub_" + str.to_hex(start, 0)), "start": start, "end": extent_end,
      "size": max(0, extent_end - start), "declared_size": declared, "inferred": declared <= 0,
      "next": next, "section": sec.get("name", ""), "clipped": extent_end < natural_end}
}

@returns_owned
fn _normalize_function_records(dict bin, list records0) dict {
   ;; Validate before exact-start lookup or ownership checks. Every accepted
   ;; record must begin in an executable section and in file-backed bytes;
   ;; declared extents are clipped to both boundaries.
   mut records = []
   mut addresses = []
   mut by_addr = dict()
   mut rejected = []
   mut clamped = []
   mut i = 0
   while i < records0.len {
      def f = records0[i]
      if !is_dict(f) {
         rejected = rejected.append({"index": i, "reason": "not_a_record"})
         i += 1
         continue
      }
      def raw_addr = f.get("value", f.get("addr", nil))
      if !is_int(raw_addr) || type(raw_addr) == "bool" || int(raw_addr) <= 0 {
         rejected = rejected.append({"index": i, "reason": "invalid_address"})
         i += 1
         continue
      }
      def addr = int(raw_addr)
      def sec = _section_for_addr(bin, addr)
      def mapping = _file_mapping(bin, addr)
      if sec.len == 0 || mapping.len == 0 || int(mapping.get("size", 0)) <= 0 {
         rejected = rejected.append({"index": i, "address": addr, "reason": "outside_executable_file_bytes"})
         i += 1
         continue
      }
      def sec_remaining = int(sec.get("addr", 0)) + int(sec.get("size", 0)) - addr
      def limit = min(sec_remaining, int(mapping.get("size", 0)))
      if limit <= 0 {
         rejected = rejected.append({"index": i, "address": addr, "reason": "empty_executable_extent"})
         i += 1
         continue
      }
      def raw_size = f.get("size", 0)
      if !is_int(raw_size) || type(raw_size) == "bool" || int(raw_size) < 0 {
         rejected = rejected.append({"index": i, "address": addr, "reason": "invalid_size"})
         i += 1
         continue
      }
      def requested_size = int(raw_size)
      def bounded_size = min(requested_size, limit)
      def origin = _function_origin(f)
      def raw_source = f.get("source", "")
      def source = is_str(raw_source) && raw_source.len > 0 ? raw_source : origin
      def raw_name = f.get("name", "")
      def name = is_str(raw_name) ? _display_symbol(raw_name) : ""
      def normalized = dict_clone(f)
      .set("name", _elf_safe_name(name, "sub_" + str.to_hex(addr, 0)))
      .set("value", addr)
      .set("size", bounded_size)
      .set("type", "function")
      .set("source", source)
      .set("origin", origin)
      .set("section", sec.get("name", ""))
      .set("size_clamped", f.get("size_clamped", false) || bounded_size < requested_size)
      if bounded_size < requested_size {
         clamped = clamped.append({"index": i, "address": addr, "requested_size": raw_size, "size": bounded_size, "limit": limit})
      }
      def key = to_str(addr)
      if !by_addr.contains(key) {
         addresses = addresses.append(addr)
         by_addr = by_addr.set(key, [records.len])
      } else {
         by_addr = by_addr.set(key, by_addr.get(key, []).append(records.len))
      }
      records = records.append(normalized)
      i += 1
   }
   def ordered = sorted(addresses)
   mut out = []
   i = 0
   while i < ordered.len {
      def indices = by_addr.get(to_str(int(ordered[i])), [])
      mut j = 0
      while j < indices.len {
         def index = int(indices[j])
         if index >= 0 && index < records.len { out = out.append(dict_clone(records[index])) }
         j += 1
      }
      i += 1
   }
   {"records": out, "input_records": records, "rejected": rejected, "clamped": clamped}
}

fn _function_lower_bound(list fs, int addr) int {
   mut lo = 0
   mut hi = fs.len
   while lo < hi {
      def mid = (lo + hi) / 2
      def value = int(fs[mid].get("value", fs[mid].get("addr", 0)))
      if value < addr { lo = mid + 1 } else { hi = mid }
   }
   lo
}

@returns_owned
fn _function_lookup_index(dict bin, list fs) dict {
   ;; Per-query prefix maxima let a predecessor lookup stop as soon as no
   ;; earlier function extent can overlap the address. The index is never
   ;; cached on `bin`, so caller mutations cannot leave it stale.
   mut ends = []
   mut prefix_ends = []
   mut max_end = 0
   mut i = 0
   while i < fs.len {
      def start = int(fs[i].get("value", fs[i].get("addr", 0)))
      def next = _next_function_addr(fs, start)
      def extent = _extent_from_functions(bin, fs[i], fs, 1 << 30, next)
      def end = int(extent.get("end", start))
      ends = ends.append(end)
      max_end = max(max_end, end)
      prefix_ends = prefix_ends.append(max_end)
      i += 1
   }
   {"ends": ends, "prefix_ends": prefix_ends}
}

@returns_owned
fn function_extent(any source, any fn_or_addr, int max_bytes=4096) dict {
   "Return one inferred function extent as `{start,end,size,inferred}`."
   def bin = analyze(source)
   def raw_fs = bin.contains("functions") ? bin.get("functions", []) : recover_functions(bin)
   def snapshot = _normalize_function_records(bin, raw_fs)
   def fs = snapshot.get("records", [])
   if is_dict(fn_or_addr) {
      if fn_or_addr.len == 0 { return {"ok": false, "reason": "function_not_found", "start": 0, "end": 0, "size": 0} }
      def one = _normalize_function_records(bin, [fn_or_addr]).get("records", [])
      if one.len == 0 { return {"ok": false, "reason": "function_not_found", "start": 0, "end": 0, "size": 0} }
      return _extent_from_functions(bin, one[0], fs, max_bytes).set("ok", true)
   } elif is_str(fn_or_addr) {
      mut i = 0
      while i < fs.len {
         if fs[i].get("name", "") == fn_or_addr {
            return _extent_from_functions(bin, fs[i], fs, max_bytes).set("ok", true)
         }
         i += 1
      }
      return {"ok": false, "reason": "function_not_found", "start": 0, "end": 0, "size": 0}
   }
   def f = function_at(bin.clone().set("functions", fs), int(fn_or_addr))
   if f.len == 0 { return {"ok": false, "reason": "function_not_found", "start": 0, "end": 0, "size": 0} }
   _extent_from_functions(bin, f, fs, max_bytes).set("ok", true)
}

@returns_owned
fn function_ranges(any source) list {
   "Return compact inferred function ranges for UI/reversing scripts."
   def bin = analyze(source)
   def raw_fs = bin.contains("functions") ? bin.get("functions", []) : recover_functions(bin)
   def normalized = _normalize_function_records(bin, raw_fs)
   def fs = normalized.get("records", [])
   def input_fs = normalized.get("input_records", [])
   mut out = []
   mut i = 0
   while i < input_fs.len {
      def next = _next_function_addr(fs, int(input_fs[i].get("value", input_fs[i].get("addr", 0))))
      out = out.append(_extent_from_functions(bin, input_fs[i], fs, 1 << 30, next))
      i += 1
   }
   out
}

fn _candidate_index(dict bin, int addr) bool {
   addr > 0 && _section_for_addr(bin, addr).len > 0 && _vaddr_to_offset(bin, addr) >= 0
}

fn _inside_sized_function(list fs, int addr) bool {
   mut i = 0
   while i < fs.len {
      def f = fs[i]
      def start = int(f.get("value", f.get("addr", 0)))
      def size = int(f.get("size", 0))
      if _function_origin(f) != "exec_section" && !f.get("inferred_size", false) &&
      size > 0 && addr > start && addr - start < size { return true }
      i += 1
   }
   false
}

fn _x86_recovery_padding_byte(int c) bool {
   c == 0x00 || c == 0x90 || c == 0x66 || c == 0x2e || c == 0x0f ||
   c == 0x1f || c == 0x44 || c == 0x80 || c == 0x84
}

fn _x86_recent_ret_padding(str data, int off, int pos) bool {
   mut j = pos - 1
   mut seen = 0
   while j >= 0 && seen < 16 {
      def c = load8(data, off + j)
      if c == 0xc3 || c == 0xcb || c == 0xc2 || c == 0xca { return true }
      if !_x86_recovery_padding_byte(c) { return false }
      j -= 1
      seen += 1
   }
   false
}

fn _x86_rip_entry_pattern(str data, int off, int pos, int cap) bool {
   if pos + 6 >= cap { return false }
   if load8(data, off + pos) != 0x48 || load8(data, off + pos + 1) != 0x8d { return false }
   def modrm = load8(data, off + pos + 2)
   modrm == 0x05 || modrm == 0x35 || modrm == 0x3d
}

fn _recover_x86_prologue_addresses(dict bin, dict sec, int scan_bytes) list {
   def fam = dasm.arch_family(arch(bin))
   if fam != "x86" { return [] }
   def data = bin.get("data", "")
   def off = int(sec.get("offset", 0))
   def size = min(int(sec.get("size", 0)), scan_bytes)
   if off < 0 || off >= data.len || size <= 0 { return [] }
   def cap = min(size, data.len - off)
   def base = int(sec.get("addr", 0))
   mut out = []
   mut i = 0
   while i + 3 < cap {
      mut pro = false
      mut pstart = i
      if (load8(data, off + i) == 0x55 && load8(data, off + i + 1) == 0x48 &&
         load8(data, off + i + 2) == 0x89 && load8(data, off + i + 3) == 0xe5){
         pro = true
      } elif (load8(data, off + i) == 0x55 && load8(data, off + i + 1) == 0x89 &&
         load8(data, off + i + 2) == 0xe5){
         pro = true
      } elif (i + 7 < cap && load8(data, off + i) == 0xf3 && load8(data, off + i + 1) == 0x0f &&
         load8(data, off + i + 2) == 0x1e && load8(data, off + i + 3) == 0xfa &&
         load8(data, off + i + 4) == 0x55 && load8(data, off + i + 5) == 0x48 &&
         load8(data, off + i + 6) == 0x89 && load8(data, off + i + 7) == 0xe5){
         pro = true
         pstart = i
      } elif (i + 3 < cap && load8(data, off + i) == 0xf3 && load8(data, off + i + 1) == 0x0f &&
         load8(data, off + i + 2) == 0x1e && load8(data, off + i + 3) == 0xfa &&
         _x86_recent_ret_padding(data, off, i)){
         pro = true
         pstart = i
      } elif _x86_recent_ret_padding(data, off, i) && _x86_rip_entry_pattern(data, off, i, cap) {
         pro = true
         pstart = i
      }
      if pro {
         def addr = base + pstart
         out = out.append(addr)
      }
      i += 1
   }
   out
}

@returns_owned
fn _recover_functions_report(any source, int scan_bytes=65536) dict {
   "Recover functions and retain validation/scan diagnostics with the snapshot."
   def bin = analyze(source, {"recover_functions": false})
   if !bin.get("ok", false) {
      return {"functions": [], "diagnostics": {"rejected_records": [], "clamped_records": [], "scan_coverage": [], "scan_bytes": max(0, scan_bytes)}}
   }
   def normalized = _normalize_function_records(bin, bin.get("functions", []))
   mut out = normalized.get("records", [])
   mut seen = dict()
   mut i = 0
   while i < out.len {
      seen = seen.set(to_str(int(out[i].get("value", 0))), true)
      i += 1
   }
   def scan_limit = max(0, scan_bytes)
   def e = entry(bin)
   if _candidate_index(bin, e) && !seen.contains(to_str(e)) && !_inside_sized_function(out, e) {
      def sec = _section_for_addr(bin, e)
      seen = seen.set(to_str(e), true)
      out = out.append({"name": "entry_" + str.to_hex(e, 0), "value": e, "size": 0,
            "type": "function", "source": "entry", "origin": "entry", "section": sec.get("name", "")})
   }
   def xs = executable_sections(bin)
   def data = bin.get("data", "")
   mut scan_coverage = []
   i = 0
   while i < xs.len {
      def s = xs[i]
      def start = int(s.get("addr", 0))
      def sname = s.get("name", "")
      if sname != ".plt" && sname != ".plt.sec" && sname != ".got.plt" && sname != ".plt.got" {
         def off = int(s.get("offset", -1))
         def section_size = max(0, int(s.get("size", 0)))
         def available = off >= 0 && off < data.len ? min(section_size, data.len - off) : 0
         def scanned = min(scan_limit, available)
         scan_coverage = scan_coverage.append({"section": sname, "requested_bytes": scan_limit,
               "available_bytes": available, "scanned_bytes": scanned, "truncated": scanned < available})
         if _candidate_index(bin, start) && !seen.contains(to_str(start)) && !_inside_sized_function(out, start) {
            def sec = _section_for_addr(bin, start)
            seen = seen.set(to_str(start), true)
            out = out.append({"name": sname + "_start", "value": start, "size": section_size,
                  "type": "function", "source": "exec_section", "origin": "exec_section", "section": sec.get("name", sname)})
         }
         def pros = _recover_x86_prologue_addresses(bin, s, scan_limit)
         mut j = 0
         while j < pros.len {
            def addr = int(pros[j])
            def key = to_str(addr)
            ;; `endbr64; push rbp` is one function: the second candidate belongs to the first
            def poff = _vaddr_to_offset(bin, addr - 4)
            def after_endbr = seen.contains(to_str(addr - 4)) && poff >= 0 && poff + 4 <= data.len &&
            load8(data, poff) == 0xf3 && load8(data, poff + 1) == 0x0f && load8(data, poff + 2) == 0x1e && load8(data, poff + 3) == 0xfa
            if _candidate_index(bin, addr) && !seen.contains(key) && !after_endbr && !_inside_sized_function(out, addr) {
               def sec = _section_for_addr(bin, addr)
               seen = seen.set(key, true)
               out = out.append({"name": "sub_" + str.to_hex(addr, 0), "value": addr, "size": 0,
                     "type": "function", "source": "prologue", "origin": "prologue", "section": sec.get("name", "")})
            }
            j += 1
         }
         def calls = _section_call_targets(bin, s, min(scan_limit, section_size))
         j = 0
         while j < calls.len {
            def ck = calls[j].get("kind", "")
            def addr = int(calls[j].get("target", 0))
            def key = to_str(addr)
            if ck != "import_plt" && ck != "import_indirect" && _candidate_index(bin, addr) &&
            !seen.contains(key) && !_inside_sized_function(out, addr) {
               def target_sec = _section_for_addr(bin, addr)
               def target_name = target_sec.get("name", "")
               if target_name != ".plt" && target_name != ".plt.sec" && target_name != ".plt.got" {
                  seen = seen.set(key, true)
                  out = out.append({"name": "sub_" + str.to_hex(addr, 0), "value": addr, "size": 0,
                        "type": "function", "source": "call_target", "origin": "call_target", "section": target_name})
               }
            }
            j += 1
         }
      }
      i += 1
   }
   def final_records = _normalize_function_records(bin, out)
   mut rejected = normalized.get("rejected", [])
   mut clamped = normalized.get("clamped", [])
   def final_rejected = final_records.get("rejected", [])
   def final_clamped = final_records.get("clamped", [])
   i = 0
   while i < final_rejected.len {
      rejected = rejected.append(final_rejected[i])
      i += 1
   }
   i = 0
   while i < final_clamped.len {
      clamped = clamped.append(final_clamped[i])
      i += 1
   }
   {"functions": final_records.get("records", []), "diagnostics": {"rejected_records": rejected,
         "clamped_records": clamped, "scan_coverage": scan_coverage, "scan_bytes": scan_limit,
         "function_count": final_records.get("records", []).len}}
}

@returns_owned
fn recover_functions(any source, int scan_bytes=65536) list {
   "Recover function candidates from symbols, entry, executable sections, and direct call targets."
   _recover_functions_report(source, scan_bytes).get("functions", [])
}

fn imports(any source) list {
   "Return imported/undefined symbols."
   mut out = []
   def sy = is_dict(source) && source.contains("symbols") ? source.get("symbols", []) : symbols(source)
   mut i = 0
   while i < sy.len {
      def s = sy[i]
      if int(s.get("shndx", 0)) == 0 && s.get("name", "").len > 0 {
         out = out.append(s.set("raw_name", s.get("name", "")).set("display_name", _display_symbol(s.get("name", ""))))
      }
      i += 1
   }
   out
}

fn _reloc_type_name(int machine, int typ) str {
   if machine == 62 {
      match typ {
         1 -> "x86_64_64"
         2 -> "x86_64_pc32"
         3 -> "x86_64_got32"
         4 -> "x86_64_plt32"
         5 -> "x86_64_copy"
         6 -> "x86_64_glob_dat"
         7 -> "x86_64_jump_slot"
         8 -> "x86_64_relative"
         9 -> "x86_64_gotpcrel"
         10 -> "x86_64_32"
         11 -> "x86_64_32s"
         16 -> "x86_64_pc64"
         18 -> "x86_64_size32"
         19 -> "x86_64_size64"
         24 -> "x86_64_gotpcrelx"
         25 -> "x86_64_rex_gotpcrelx"
         37 -> "x86_64_gotpcrel64"
         41 -> "x86_64_irelative"
         _ -> "x86_64_" + to_str(typ)
      }
   } else if machine == 183 {
      match typ {
         257 -> "aarch64_none"
         276 -> "aarch64_abs64"
         277 -> "aarch64_abs32"
         278 -> "aarch64_abs16"
         279 -> "aarch64_prel64"
         280 -> "aarch64_prel32"
         281 -> "aarch64_prel16"
         282 -> "aarch64_movw_uabs_g0"
         283 -> "aarch64_movw_uabs_g0_nc"
         284 -> "aarch64_movw_uabs_g1"
         285 -> "aarch64_movw_uabs_g1_nc"
         286 -> "aarch64_movw_uabs_g2"
         287 -> "aarch64_movw_uabs_g2_nc"
         288 -> "aarch64_movw_uabs_g3"
         295 -> "aarch64_ld_prel_lo19"
         296 -> "aarch64_adr_prel_lo21"
         297 -> "aarch64_adr_prel_pg_hi21"
         298 -> "aarch64_adr_prel_pg_hi21_nc"
         299 -> "aarch64_add_abs_lo12_nc"
         300 -> "aarch64_ldst8_abs_lo12_nc"
         301 -> "aarch64_tstbr14"
         302 -> "aarch64_condbr19"
         303 -> "aarch64_jump26"
         304 -> "aarch64_call26"
         305 -> "aarch64_ldst16_abs_lo12_nc"
         306 -> "aarch64_ldst32_abs_lo12_nc"
         307 -> "aarch64_ldst64_abs_lo12_nc"
         308 -> "aarch64_ldst128_abs_lo12_nc"
         309 -> "aarch64_adr_got_page"
         310 -> "aarch64_ld64_got_lo12_nc"
         313 -> "aarch64_ld32_got_lo12_nc"
         320 -> "aarch64_adr_gotpage_lo21"
         1024 -> "aarch64_copy"
         1025 -> "aarch64_glob_dat"
         1026 -> "aarch64_jump_slot"
         1027 -> "aarch64_relative"
         1028 -> "aarch64_tls_dtpmod"
         1029 -> "aarch64_tls_dtprel"
         1030 -> "aarch64_tls_tprel"
         1031 -> "aarch64_tlsdesc"
         1032 -> "aarch64_irelative"
         _ -> "aarch64_" + to_str(typ)
      }
   } else if machine == 40 {
      match typ {
         0 -> "arm_none"
         1 -> "arm_pc24"
         2 -> "arm_abs32"
         3 -> "arm_rel32"
         8 -> "arm_abs8"
         17 -> "arm_tls_dtpmod32"
         18 -> "arm_tls_dtpoff32"
         19 -> "arm_tls_tpoff32"
         20 -> "arm_copy"
         21 -> "arm_glob_dat"
         22 -> "arm_jump_slot"
         23 -> "arm_relative"
         24 -> "arm_gotoff32"
         26 -> "arm_got_brel"
         27 -> "arm_plt32"
         28 -> "arm_call"
         29 -> "arm_jump24"
         30 -> "arm_thm_jump24"
         38 -> "arm_target1"
         41 -> "arm_target2"
         42 -> "arm_prel31"
         160 -> "arm_irelative"
         _ -> "arm_" + to_str(typ)
      }
   } else if machine == 243 {
      match typ {
         0 -> "riscv_none"
         1 -> "riscv_32"
         2 -> "riscv_64"
         3 -> "riscv_relative"
         4 -> "riscv_copy"
         5 -> "riscv_jump_slot"
         6 -> "riscv_tls_dtpmod32"
         7 -> "riscv_tls_dtpmod64"
         8 -> "riscv_tls_dtprel32"
         9 -> "riscv_tls_dtprel64"
         10 -> "riscv_tls_tprel32"
         11 -> "riscv_tls_tprel64"
         12 -> "riscv_branch"
         13 -> "riscv_jal"
         14 -> "riscv_call"
         15 -> "riscv_call_plt"
         16 -> "riscv_got_hi20"
         18 -> "riscv_tls_gd_hi20"
         19 -> "riscv_pcrel_hi20"
         20 -> "riscv_pcrel_lo12_i"
         21 -> "riscv_pcrel_lo12_s"
         22 -> "riscv_hi20"
         23 -> "riscv_lo12_i"
         24 -> "riscv_lo12_s"
         25 -> "riscv_tprel_hi20"
         26 -> "riscv_tprel_lo12_i"
         27 -> "riscv_tprel_lo12_s"
         29 -> "riscv_add8"
         30 -> "riscv_add16"
         31 -> "riscv_add32"
         32 -> "riscv_add64"
         33 -> "riscv_sub8"
         34 -> "riscv_sub16"
         35 -> "riscv_sub32"
         36 -> "riscv_sub64"
         41 -> "riscv_gprel_i"
         42 -> "riscv_gprel_s"
         43 -> "riscv_tprel_i"
         44 -> "riscv_tprel_s"
         45 -> "riscv_relax"
         51 -> "riscv_32_pcrel"
         55 -> "riscv_irelative"
         _ -> "riscv_" + to_str(typ)
      }
   } else {
      "reloc_" + to_str(typ)
   }
}

@returns_owned
fn _symbols_by_index(list syms) dict {
   mut out = dict()
   mut i = 0
   while i < syms.len {
      def sym = syms[i]
      def key = sym.get("source", "") + ":" + to_str(sym.get("index", -1))
      out[key] = dict_clone(sym)
      i += 1
   }
   out
}

fn _symbol_by_index(any syms, int idx, str source_name) dict {
   if is_dict(syms) {
      def exact = syms.get(source_name + ":" + to_str(idx), dict())
      if exact.len > 0 { return exact }
      def suffix = ":" + to_str(idx)
      def keys = syms.keys()
      mut k = 0
      while k < keys.len {
         def key = to_str(keys[k])
         if str.endswith(key, suffix) { return syms.get(key, dict()) }
         k += 1
      }
      return dict()
   }
   mut fallback = dict()
   mut i = 0
   while i < syms.len {
      def s = syms[i]
      if int(s.get("index", -1)) == idx {
         if source_name.len == 0 || s.get("source", "") == source_name { return s }
         if fallback.len == 0 { fallback = s }
      }
      i += 1
   }
   fallback
}

fn _relocation_info(str b, int off, int bits, bool le) int {
   bits == 64 ? _u64(b, off + 8, le) : _u32(b, off + 4, le)
}

fn _relocation_symbol_index(str b, int off, int bits, bool le) int {
   if bits == 64 {
      return le ? _u32(b, off + 12, le) : _u32(b, off + 8, le)
   }
   bshr(_u32(b, off + 4, le), 8)
}

fn _relocation_type(str b, int off, int bits, bool le) int {
   if bits == 64 {
      return le ? _u32(b, off + 8, le) : _u32(b, off + 12, le)
   }
   band(_u32(b, off + 4, le), 255)
}

@returns_owned
fn _relocations_from_section(str b, dict h, list ss, any syms, dict relsec) list {
   def le = h.get("little", true)
   def bits = h.get("bits", 64)
   def rela = int(relsec.get("type", 0)) == SHT_RELA
   def ent = int(relsec.get("entsize", bits == 64 ? (rela ? 24 : 16) : (rela ? 12 : 8)))
   if ent < (bits == 64 ? (rela ? 24 : 16) : (rela ? 12 : 8)) { return [] }
   def symtab_idx = int(relsec.get("link", -1))
   def sym_source = (symtab_idx >= 0 && symtab_idx < ss.len) ? ss[symtab_idx].get("name", "") : ""
   mut out = []
   mut off = int(relsec.get("offset", 0))
   def size = int(relsec.get("size", 0))
   if !_file_range(b, off, size) { return [] }
   def end = off + size
   mut idx = 0
   ;; ny-fmt: accept NYAUD1107 reason off advances by the validated relocation size on each pass.
   while ent <= end - off {
      def r_off = bits == 64 ? _u64(b, off, le) : _u32(b, off, le)
      def packed_info = _relocation_info(b, off, bits, le)
      def addend = rela ? (bits == 64 ? _u64(b, off + 16, le) : _u32(b, off + 8, le)) : 0
      def relocation_symbol = _relocation_symbol_index(b, off, bits, le)
      def relocation_type = _relocation_type(b, off, bits, le)
      def sym = _symbol_by_index(syms, relocation_symbol, sym_source)
      out = out.append({"index": idx, "section": relsec.get("name", ""), "offset": r_off,
            "info": packed_info, "sym_index": relocation_symbol, "type": relocation_type,
            "type_name": _reloc_type_name(int(h.get("machine_id", 0)), relocation_type),
            "symbol": sym.get("name", ""), "symbol_record": sym, "addend": addend,
            "rela": rela})
      off += ent
      idx += 1
   }
   out
}

@returns_owned
fn relocations(any source) list {
   "Return ELF relocation records with symbol names when available."
   def b = _elf_source_data(source)
   def h = elf_header(b)
   def ss = is_dict(source) && source.contains("sections") ? source.get("sections", []) : _section_table(b, h)
   def sy = is_dict(source) && source.contains("symbols") ? source.get("symbols", []) : symbols({"data": b})
   def sy_index = _symbols_by_index(sy)
   mut out = []
   mut i = 0
   while i < ss.len {
      def dict s = ss[i]
      def t = int(s.get("type", 0))
      if t == SHT_RELA || t == SHT_REL {
         def part = _relocations_from_section(b, h, ss, sy_index, s)
         mut j = 0
         while j < part.len {
            ;; Records come from a temporary per-section list.
            out = out.append(dict_clone(part[j]))
            j += 1
         }
      }
      i += 1
   }
   out
}

fn _reloc_by_offset(list rels, int addr) dict {
   mut i = 0
   while i < rels.len {
      if int(rels[i].get("offset", 0)) == addr { return rels[i] }
      i += 1
   }
   dict()
}

fn _plt_import_sites(dict bin) list {
   mut plt = section(bin, ".plt")
   if plt.len == 0 { plt = section(bin, ".plt.sec") }
   if plt.len == 0 { return [] }
   def rels = bin.contains("relocations") ? bin.get("relocations", []) : relocations(bin)
   mut jump = []
   mut i = 0
   while i < rels.len {
      def r = rels[i]
      def rn = r.get("section", "")
      if r.get("symbol", "").len > 0 && (rn == ".rela.plt" || rn == ".rel.plt" || rn == ".rela.plt.sec") {
         jump = jump.append(r)
      }
      i += 1
   }
   mut out = []
   i = 0
   while i < jump.len {
      def addr = int(plt.get("addr", 0)) + 16 * (i + 1)
      def raw = jump[i].get("symbol", "")
      out = out.append({"addr": addr, "name": _elf_safe_name(_display_symbol(raw), "import_" + str.to_hex(addr, 0)),
            "symbol": raw, "display_name": _display_symbol(raw), "relocation": jump[i], "kind": "plt"})
      i += 1
   }
   out
}

fn import_sites(any source) list {
   "Return best-effort import call sites such as x86_64 PLT stubs."
   def bin = analyze(source)
   _plt_import_sites(bin)
}

fn strings(any source, int min_len=4, int limit=512) list {
   "Extract printable ASCII strings from a binary."
   rev_strings.scan(_elf_source_data(source), min_len, limit)
}

fn _detect_format(str data) str {
   if data.len >= 4 {
      if load8(data, 0) == 0x7f && load8(data, 1) == 69 && load8(data, 2) == 76 && load8(data, 3) == 70 {
         return "elf"
      }
      if load8(data, 0) == 77 && load8(data, 1) == 90 {
         return "pe"
      }
      def m = _u32(data, 0, false)
      if m == 0xfeedfacf || m == 0xfeedface || m == 0xcffaedfe || m == 0xcefaedfe ||
      m == 0xcafebabe || m == 0xbebafeca || m == 0xcafebabf || m == 0xbfbafeca {
         return "macho"
      }
   }
   "unknown"
}

@returns_owned
fn _elf_analysis(str data, str p, any opts) dict {
   def h = elf_header(data)
   def ss = _section_table(data, h)
   def segs = segments(data)
   def sy = symbols({"data": data})
   def rel = relocations({"data": data, "sections": ss, "symbols": sy, "header": h})
   def sym_funcs = functions({"symbols": sy})
   {"ok": h.get("ok", false), "path": p, "name": path.basename(p), "data": data, "header": h,
      "sections": ss, "segments": segs, "symbols": sy, "functions": sym_funcs,
      "imports": imports({"symbols": sy}), "relocations": rel, "import_sites": _plt_import_sites({"sections": ss, "relocations": rel}),
      "strings": strings(data, int(opts.get("min_string", 4)), int(opts.get("string_limit", 256))),
      "tools": tool_status()}
}

@returns_owned
fn load(str p, any opts=dict()) dict {
   "Load and analyze a binary file(ELF, PE, or Mach-O). The returned record is
   intentionally compact and stable for scripts, UI panels, and later
   symbolic/decompiler passes."
   def r = _read(p)
   if !r.get("ok", false) { return r }
   def data = r.get("data", "")
   def fmt = _detect_format(data)
   mut bin = dict()
   if fmt == "pe" {
      bin = pe.load(p, opts)
   } elif fmt == "macho" {
      bin = macho.load(p, opts)
   } else {
      bin = _elf_analysis(data, p, opts)
   }
   if fmt == "elf" && bin.get("ok", false) && bool(opts.get("recover_functions", true)) {
      def report = _recover_functions_report(bin, int(opts.get("scan_bytes", 65536)))
      bin = bin.set("functions", report.get("functions", []))
      .set("recovery_diagnostics", report.get("diagnostics", dict()))
   }
   bin
}

fn analyze(any source, any opts=dict()) dict {
   "Load a path, analyze raw ELF bytes, or return an existing analysis record."
   if _has_analysis_header(source) {
      if is_bytes(source.get("data", "")) { return source.clone().set("data", _elf_source_data(source)) }
      return source
   }
   if is_dict(source) && !source.contains("data") && source.contains("path") {
      return load(to_str(source.get("path", "")), opts)
   }
   if is_dict(source) || is_bytes(source) || (is_str(source) && !_looks_path(source)) {
      def data = _elf_source_data(source)
      mut bin = _elf_analysis(data, "", opts)
      if bin.get("ok", false) && bool(opts.get("recover_functions", true)) {
         def report = _recover_functions_report(bin, int(opts.get("scan_bytes", 65536)))
         bin = bin.set("functions", report.get("functions", []))
         .set("recovery_diagnostics", report.get("diagnostics", dict()))
      }
      return bin
   }
   load(to_str(source), opts)
}

fn entry(any source) int {
   "Return the binary entry point."
   def h = _has_analysis_header(source) ? source.get("header", dict()) : elf_header(source)
   int(h.get("entry", 0))
}

fn arch(any source) str {
   "Return normalized architecture name."
   def h = _has_analysis_header(source) ? source.get("header", dict()) : elf_header(source)
   h.get("machine", "unknown")
}

fn arch_profile(any source) dict {
   "Return architecture metadata shared by disassembly, lifting, and emulation."
   def h = _has_analysis_header(source) ? source.get("header", dict()) : elf_header(source)
   def a = dasm.normalize_arch(h.get("machine", "unknown"))
   {"arch": a, "family": dasm.arch_family(a), "bits": int(h.get("bits", a == "aarch64" || a == "x86_64" ? 64 : 32)),
      "machine": h.get("machine", "unknown"), "machine_id": h.get("machine_id", 0),
      "entry": int(h.get("entry", 0)), "disassembler": "nytrix-x86-64"}
}

@returns_owned
fn function_at(any source, int addr) dict {
   "Return a function symbol covering or starting at `addr`."
   def bin = analyze(source)
   def raw_fs = bin.contains("functions") ? bin.get("functions", []) : recover_functions(bin)
   def fs = _normalize_function_records(bin, raw_fs).get("records", [])
   ;; One sorted, validated snapshot serves exact-start and covering queries.
   ;; No persistent index is stored on the mutable analysis record.
   def lower = _function_lower_bound(fs, addr)
   if lower < fs.len && int(fs[lower].get("value", fs[lower].get("addr", 0))) == addr {
      return fs[lower].clone()
   }
   def lookup = _function_lookup_index(bin, fs)
   def ends = lookup.get("ends", [])
   def prefix_ends = lookup.get("prefix_ends", [])
   mut i = lower - 1
   while i >= 0 {
      if i >= prefix_ends.len || int(prefix_ends[i]) <= addr { break }
      def group_start = int(fs[i].get("value", fs[i].get("addr", 0)))
      mut best_index = -1
      mut best_end = 0
      mut j = i
      ;; Same-start aliases may overlap. Prefer the narrowest valid extent,
      ;; but only among records that actually cover this query address.
      while j >= 0 && int(fs[j].get("value", fs[j].get("addr", 0))) == group_start {
         def end = int(ends[j])
         if end > group_start && addr >= group_start && addr < end &&
         (best_index < 0 || end < best_end) {
            best_index = j
            best_end = end
         }
         j -= 1
      }
      if best_index >= 0 {
         def f = fs[best_index]
         def result = f.clone()
         def inferred = f.get("inferred_size", false) || _function_origin(f) == "exec_section" || int(f.get("size", 0)) <= 0
         if inferred && best_end > group_start {
            result = result.set("size", best_end - group_start).set("inferred_size", true)
         }
         return result
      }
      i = j
   }
   dict()
}

@returns_owned
fn _file_mapping(dict bin, int addr) dict {
   def data = bin.get("data", "")
   def segs = bin.get("segments", [])
   mut i = 0
   while i < segs.len {
      def seg = segs[i]
      if seg.get("load", false) {
         def va = int(seg.get("vaddr", 0))
         def off = int(seg.get("offset", -1))
         def size = int(seg.get("filesz", 0))
         if off >= 0 && off < data.len && addr >= va && addr - va < size {
            def delta = addr - va
            def cap = min(size, data.len - off)
            if delta < cap { return {"offset": off + delta, "size": cap - delta} }
         }
      }
      i += 1
   }
   dict()
}

fn _vaddr_to_offset(dict bin, int addr) int {
   int(_file_mapping(bin, addr).get("offset", -1))
}

fn _offset_to_vaddr(dict bin, int off) int {
   def segs = bin.get("segments", [])
   mut i = 0
   while i < segs.len {
      def s = segs[i]
      if s.get("load", false) {
         def so = int(s.get("offset", 0))
         def sz = int(s.get("filesz", 0))
         if off >= so && off < so + sz { return int(s.get("vaddr", 0)) + (off - so) }
      }
      i += 1
   }
   0
}

fn _target_bytes(any source, any target=0, int max_bytes=512) dict {
   def bin = analyze(source)
   if !bin.get("ok", false) || max_bytes <= 0 {
      return {"ok": false, "bytes": "", "addr": 0, "name": "", "analysis": bin}
   }
   def data = bin.get("data", "")
   mut addr = 0
   mut name = ""
   mut off = -1
   mut n = 1 << 30
   mut known_extent = false
   if is_str(target) {
      def sec = section(bin, target)
      if sec.len > 0 {
         addr = int(sec.get("addr", 0))
         if sec.get("type", 0) != 8 {
            off = int(sec.get("offset", -1))
            n = min(n, int(sec.get("size", 0)))
            known_extent = true
         }
         name = target
      } else {
         def fs = bin.get("functions", [])
         mut i = 0
         while i < fs.len {
            def f = fs[i]
            if to_str(f.get("name", "")) == target { return _target_bytes(bin, f, max_bytes) }
            i += 1
         }
      }
   } else {
      if is_dict(target) {
         if target.len == 0 || (!target.contains("value") && !target.contains("addr")) {
            return {"ok": false, "bytes": "", "addr": 0, "name": "", "analysis": bin}
         }
         addr = int(target.get("value", target.get("addr", 0)))
      } else {
         addr = target == 0 ? entry(bin) : int(target)
      }
      def mapping = _file_mapping(bin, addr)
      off = int(mapping.get("offset", -1))
      n = min(n, int(mapping.get("size", 0)))
      ;; A numeric address still has a known safe file-backed extent even
      ;; when no recovered function owns it. Report budget truncation for it.
      known_extent = mapping.len > 0 && int(mapping.get("size", 0)) > 0
      def is_section_dict = is_dict(target) && target.contains("offset") && !target.contains("value")
      if is_section_dict {
         if target.get("type", 0) == 8 { n = 0 }
         else {
            off = int(target.get("offset", -1))
            n = int(target.get("size", 0))
            known_extent = true
         }
         name = to_str(target.get("name", "section_" + str.to_hex(addr, 0)))
      }
      if !is_section_dict {
         def f = is_dict(target) && (target.contains("value") || target.contains("addr")) ? target : function_at(bin, addr)
         if f.len > 0 {
            def ext = function_extent(bin, f, 1 << 30)
            n = min(n, max(0, int(ext.get("end", addr)) - addr))
            known_extent = true
            name = f.get("name", "sub_" + str.to_hex(addr, 0))
         } else {
            name = "sub_" + str.to_hex(addr, 0)
         }
      }
      def sec = _section_for_addr(bin, addr)
      if sec.len > 0 {
         n = min(n, int(sec.get("size", 0)) - (addr - int(sec.get("addr", 0))))
      }
   }
   n = off >= 0 && off < data.len ? max(0, min(n, data.len - off)) : 0
   def budget_truncated = known_extent && n > max_bytes
   n = min(n, max_bytes)
   def bytes = _slice(data, off, n)
   def byte_list = _slice_list(data, off, n)
   {"ok": byte_list.len > 0, "bytes": bytes, "byte_list": byte_list, "addr": addr, "offset": off, "size": byte_list.len, "budget_truncated": budget_truncated, "name": name, "analysis": bin}
}

@returns_owned
fn disassemble(any source, any target=".text", int max_bytes=512) list {
   "Disassemble a section name, address, or function record. Returns internal-decoder rows."
   def tb = _target_bytes(source, target, max_bytes)
   _decode_target_bytes(tb)
}

@returns_owned
fn _decode_target_bytes(dict tb) list {
   if !tb.get("ok", false) { return [] }
   def an = tb.get("analysis", dict())
   def a = str(an.get("header", dict()).get("machine", "x86_64"))
   def bytes = tb.get("byte_list", [])
   if a == "aarch64" { return a64.rows(tb.get("bytes", ""), int(tb.get("addr", 0))) }
   if a == "arm" && int(an.get("header", dict()).get("bits", 32)) == 32 { return arm32.rows(tb.get("bytes", ""), int(tb.get("addr", 0))) }
   if (a == "riscv" || a == "riscv64") && int(an.get("header", dict()).get("bits", 64)) == 64 { return rv64.rows(tb.get("bytes", ""), int(tb.get("addr", 0))) }
   mut rows = dasm.disasm_lines(bytes, a, int(tb.get("addr", 0)))
   if a == "x86_64" && rows.len == 1 && rows[0][1] == "streq" && bytes.len > 8 {
      rows = dasm.disasm_lines(bytes, a, int(tb.get("addr", 0)))
   }
   rows
}

@returns_owned
fn disassemble_function(any source, any fn_name_or_addr, int max_bytes=512) list {
   "Disassemble one known function by name or address."
   def bin = analyze(source)
   if is_dict(fn_name_or_addr) {
      if fn_name_or_addr.len == 0 { return [] }
      return disassemble(bin, fn_name_or_addr, max_bytes)
   } elif is_str(fn_name_or_addr) {
      def fs = bin.get("functions", [])
      mut i = 0
      while i < fs.len {
         def f = fs[i]
         if to_str(f.get("name", "")) == to_str(fn_name_or_addr) {
            return disassemble(bin, f, max_bytes)
         }
         i += 1
      }
      return []
   }
   def f = function_at(bin, int(fn_name_or_addr))
   if f.len == 0 { return [] }
   disassemble(bin, f, max_bytes)
}

fn _crc16_ccitt(list bytes, int start, int count) int {
   mut crc = 0xffff
   mut i = 0
   while i < count && start + i < bytes.len {
      crc = crc ^ ((int(bytes[start + i]) & 255) << 8)
      mut bit = 0
      while bit < 8 {
         if (crc & 0x8000) != 0 { crc = ((crc << 1) ^ 0x1021) & 0xffff }
         else { crc = (crc << 1) & 0xffff }
         bit += 1
      }
      i += 1
   }
   crc & 0xffff
}

fn _flirt_mask_range(list mask0, int start, int count) list {
   mut mask = mask0
   mut i = 0
   while i < count && start + i < mask.len {
      if start + i >= 0 { mask = mask.set(start + i, true) }
      i += 1
   }
   mask
}

fn _flirt_variant_mask(list rows, int base, int size, str family) list {
   mut mask = []
   mut i = 0
   while i < size { mask = mask.append(false) i += 1 }
   i = 0
   while i < rows.len {
      def r = rows[i]
      def off = int(r[0]) - base
      def m = str.lower(str.strip(r[1]))
      def ops = r[2]
      def sz = int(r[3])
      if off >= 0 && off < size {
         if m == "call" || str.startswith(m, "j") || m == "bl" || m == "b" || m == "cbz" || m == "cbnz" || m == "tbz" || m == "tbnz" || m == "jal" || m == "jalr" {
            if family == "x86" && sz > 1 { mask = _flirt_mask_range(mask, off + 1, sz - 1) }
            else { mask = _flirt_mask_range(mask, off, sz) }
         } elif str.find(ops, "rip") >= 0 && sz >= 4 {
            mask = _flirt_mask_range(mask, off + sz - 4, 4)
         } elif m == "adr" || m == "adrp" {
            mask = _flirt_mask_range(mask, off, sz)
         }
      }
      i += 1
   }
   mask
}

fn _flirt_pattern(list bytes, list mask, int n) str {
   mut out = ""
   mut i = 0
   while i < n && i < bytes.len {
      out = out + (mask[i] ? ".." : str.to_hex(int(bytes[i]) & 255, 2))
      i += 1
   }
   out
}

fn _flirt_tail_len(list mask, int start, int max_len) int {
   mut n = 0
   while start + n < mask.len && n < max_len && !mask[start + n] { n += 1 }
   n
}

fn _flirt_variant_offsets(list mask) list {
   mut out = []
   mut i = 0
   while i < mask.len {
      if mask[i] { out = out.append(i) }
      i += 1
   }
   out
}

fn _flirt_refs_from_rows(list rows) list {
   mut out = []
   mut i = 0
   while i < rows.len {
      def r = rows[i]
      if r.get("op", "") == "call" {
         def name = r.get("target_name", "")
         if name.len > 0 { out = _append_unique(out, name) }
         elif int(r.get("target", 0)) != 0 { out = _append_unique(out, "sub_" + str.to_hex(int(r.get("target", 0)), 0)) }
      }
      def ref_name = r.get("ref_name", "")
      if ref_name.len > 0 { out = _append_unique(out, ref_name) }
      i += 1
   }
   out
}

fn _flirt_refs_from_disassembly(list rows, str arch_name) list {
   "Collect stable direct-call references without depending on high-level lifting."
   mut out = []
   mut i = 0
   while i < rows.len {
      def row = rows[i]
      if dasm.instruction_kind(arch_name, row[1]) == "call" && str.find(row[2], "[") < 0 {
         def target = dasm.target_address(row, arch_name)
         if target != 0 { out = _append_unique(out, "sub_" + str.to_hex(target, 0)) }
      }
      i += 1
   }
   out
}

fn flirt_signature(any source, any target=0, any opts=dict()) dict {
   "Build a conservative FLIRT-style signature for one function.
   The signature stores a masked first-byte pattern, CRC16 over the next stable
   byte run, and named references used to disambiguate otherwise identical code."
   def bin = analyze(source)
   def o = is_dict(opts) ? opts : dict()
   def maxb = int(o.get("max_bytes", 256))
   def pat_cap = int(o.get("pattern_bytes", 32))
   def tail_cap = int(o.get("tail_bytes", 64))
   def min_len = int(o.get("min_len", 4))
   def tb = _target_bytes(bin, target, maxb)
   if !tb.get("ok", false) { return {"ok": false, "reason": "target_unavailable"} }
   def bytes = tb.get("byte_list", [])
   def a = arch(bin)
   def family = dasm.arch_family(a)
   def rows = disassemble(bin, target, maxb)
   def mask = _flirt_variant_mask(rows, int(tb.get("addr", 0)), bytes.len, family)
   def plen = min(pat_cap, bytes.len)
   def tail_len = _flirt_tail_len(mask, plen, tail_cap)
   def crc = _crc16_ccitt(bytes, plen, tail_len)
   def refs = _flirt_refs_from_disassembly(rows, a)
   def accepted = bytes.len >= min_len || refs.len > 0
   def strength = !accepted ? "rejected" : ((refs.len > 0 || tail_len >= 8 || bytes.len >= pat_cap) ? "strong" : "weak")
   {"ok": true, "kind": "flirt_signature", "name": tb.get("name", ""), "addr": int(tb.get("addr", 0)),
      "arch": a, "family": family, "size": bytes.len, "accepted": accepted,
      "pattern": _flirt_pattern(bytes, mask, plen), "pattern_len": plen,
      "pattern_bytes": _slice_list(tb.get("bytes", ""), 0, plen),
      "mask": mask, "tail_start": plen, "tail_len": tail_len, "tail_crc16": crc,
      "variant_offsets": _flirt_variant_offsets(mask), "refs": refs, "row_count": rows.len,
      "strength": strength,
      "reason": accepted ? "ok" : "too_short_without_reference"}
}

fn flirt_signatures(any source, any opts=dict()) list {
   "Build FLIRT-style signatures for recovered functions in a binary."
   def bin = analyze(source)
   def o = is_dict(opts) ? opts : dict()
   def scan = int(o.get("scan_bytes", 65536))
   def include_rejected = o.get("include_rejected", false)
   def fs = bin.contains("functions") && bin.get("functions", []).len > 0 ? bin.get("functions", []) : recover_functions(bin, scan)
   mut out = []
   mut i = 0
   while i < fs.len {
      def sig = flirt_signature(bin, fs[i], o)
      if sig.get("ok", false) && (include_rejected || sig.get("accepted", false)) { out = out.append(sig) }
      i += 1
   }
   out
}

fn _flirt_ref_compatible(list sig_refs, list target_refs) dict {
   if sig_refs.len == 0 { return {"ok": true, "deferred": false, "matched": []} }
   if target_refs.len == 0 { return {"ok": true, "deferred": true, "matched": []} }
   mut matched = []
   mut i = 0
   while i < sig_refs.len {
      if _list_has(target_refs, sig_refs[i]) { matched = matched.append(sig_refs[i]) }
      i += 1
   }
   {"ok": matched.len == sig_refs.len, "deferred": false, "matched": matched}
}

fn _flirt_signature_match(dict sig, dict target, bool strict_refs=false) dict {
   if !sig.get("accepted", false) || !target.get("accepted", false) { return dict() }
   if sig.get("arch", "") != target.get("arch", "") { return dict() }
   def plen = int(sig.get("pattern_len", 0))
   if plen <= 0 || int(target.get("pattern_len", 0)) < plen { return dict() }
   def sbytes = sig.get("pattern_bytes", [])
   def tbytes = target.get("pattern_bytes", [])
   def mask = sig.get("mask", [])
   mut i = 0
   while i < plen {
      if i >= sbytes.len || i >= tbytes.len { return dict() }
      if !(i < mask.len && mask[i]) && (int(sbytes[i]) & 255) != (int(tbytes[i]) & 255) { return dict() }
      i += 1
   }
   def stail = int(sig.get("tail_len", 0))
   if stail != int(target.get("tail_len", 0)) { return dict() }
   if stail > 0 && int(sig.get("tail_crc16", -1)) != int(target.get("tail_crc16", -2)) { return dict() }
   def ref = _flirt_ref_compatible(sig.get("refs", []), target.get("refs", []))
   if !ref.get("ok", false) { return dict() }
   if strict_refs && ref.get("deferred", false) { return dict() }
   def same_size = int(sig.get("size", 0)) == int(target.get("size", -1))
   def score = plen * 2 + stail + sig.get("refs", []).len * 16 + (same_size ? 8 : 0) - (ref.get("deferred", false) ? 12 : 0)
   {"ok": true, "name": sig.get("name", ""), "addr": int(target.get("addr", 0)),
      "target_name": target.get("name", ""), "score": score, "confidence": min(99, score),
      "pattern_len": plen, "tail_len": stail, "tail_crc16": int(sig.get("tail_crc16", 0)),
      "refs": sig.get("refs", []), "matched_refs": ref.get("matched", []),
      "deferred": ref.get("deferred", false), "same_size": same_size}
}

fn flirt_match(any source, list signatures, any opts=dict()) list {
   "Match FLIRT-style signatures against recovered functions.
   Ambiguous collisions are reported but not considered safe for automatic renaming."
   def bin = analyze(source)
   def o = is_dict(opts) ? opts : dict()
   def targets = flirt_signatures(bin, o)
   def strict_refs = o.get("strict_refs", false)
   mut raw = []
   mut ti = 0
   while ti < targets.len {
      mut names = []
      mut best = dict()
      mut si = 0
      while si < signatures.len {
         def m = _flirt_signature_match(signatures[si], targets[ti], strict_refs)
         if m.len > 0 {
            names = _append_unique(names, m.get("name", ""))
            if best.len == 0 || int(m.get("score", 0)) > int(best.get("score", 0)) { best = m }
         }
         si += 1
      }
      if best.len > 0 {
         raw = raw.append(best.set("ambiguous", names.len > 1).set("candidates", names)
            .set("safe", names.len == 1 && !best.get("deferred", false)))
      }
      ti += 1
   }
   raw
}

fn flirt_apply(any source, list signatures, any opts=dict()) dict {
   "Return an analysis record with safe FLIRT-style matches applied as renames."
   def bin = analyze(source)
   def o = is_dict(opts) ? opts : dict()
   def matches = flirt_match(bin, signatures, o)
   mut renames = dict()
   mut i = 0
   while i < matches.len {
      def m = matches[i]
      if m.get("safe", false) {
         renames = renames.set(_hex(int(m.get("addr", 0))), m.get("name", ""))
      }
      i += 1
   }
   bin.set("renames", bin.get("renames", dict()).merge(renames)).set("flirt_matches", matches).set("flirt_renames", renames)
}

#main {
   assert(_reloc_type_name(62, 8) == "x86_64_relative", "x86_64 relocation names")
   assert(_reloc_type_name(62, 41) == "x86_64_irelative", "x86_64 irelative")
   assert(_reloc_type_name(183, 1026) == "aarch64_jump_slot", "aarch64 relocation names")
   assert(_reloc_type_name(183, 304) == "aarch64_call26", "aarch64 call26")
   assert(_reloc_type_name(40, 22) == "arm_jump_slot", "arm relocation names")
   assert(_reloc_type_name(40, 160) == "arm_irelative", "arm irelative")
   assert(_reloc_type_name(243, 5) == "riscv_jump_slot", "riscv relocation names")
   assert(_reloc_type_name(243, 19) == "riscv_pcrel_hi20", "riscv pcrel_hi20")
   assert(_reloc_type_name(8, 3) == "reloc_3", "unknown machine falls back")
   print("✓ core.os.dis.decomp.elf relocation names passed")
}
