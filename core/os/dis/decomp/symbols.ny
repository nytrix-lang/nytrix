;; Keywords: symbols registers aliases tokens def-use slicing
;; Register aliases and token extraction for def-use and slicing passes.
;; References:
;; - core.os.dis.decomp
module core.os.dis.decomp.symbols(_symbol_is_name_char, _symbol_token_ok, _symbols_from_text, _slice_symbol_aliases, _x86_register_slice, _x86_slice_overlap, _x86_slice_covers, _x86_slice_read, _x86_slice_write)
use core
use core.str as str
use core.os.dis.decomp.collections (_append_unique)

fn _symbol_is_name_char(int ch) bool { str.ascii_is_alnum(ch) || ch == 95 }

fn _symbol_token_ok(str tok) bool {
   if tok.len == 0 { return false }
   if tok == "mem" || tok == "mem_fs" || tok == "mem_gs" || tok == "ptr" { return false }
   if tok == "byte" || tok == "word" || tok == "dword" || tok == "qword" { return false }
   if str.startswith(tok, "0x") { return false }
   !str.ascii_is_digit(load8(tok, 0))
}

fn _symbols_from_text(str raw) list {
   def s = str.lower(raw)
   mut out = []
   mut i = 0
   while i < s.len {
      while i < s.len && !_symbol_is_name_char(load8(s, i)) { i += 1 }
      def start = i
      while i < s.len && _symbol_is_name_char(load8(s, i)) { i += 1 }
      if i > start {
         def tok = slice(s, start, i, 1)
         if _symbol_token_ok(tok) { out = _append_unique(out, tok) }
      }
   }
   out
}

;; Physical register interval, independent of textual aliases. Legacy SSE
;; writes preserve upper vector lanes; scalar dword writes zero upper GPR bits.
@returns_owned
fn _x86_register_slice(str name) dict {
   def s = str.lower(str.strip(name))
   if s == "rax" { return {"base": "rax", "offset": 0, "bits": 64, "zero_upper": false} }
   if s == "eax" { return {"base": "rax", "offset": 0, "bits": 32, "zero_upper": true} }
   if s == "ax" { return {"base": "rax", "offset": 0, "bits": 16, "zero_upper": false} }
   if s == "al" { return {"base": "rax", "offset": 0, "bits": 8, "zero_upper": false} }
   if s == "ah" { return {"base": "rax", "offset": 8, "bits": 8, "zero_upper": false} }
   if s == "rbx" { return {"base": "rbx", "offset": 0, "bits": 64, "zero_upper": false} }
   if s == "ebx" { return {"base": "rbx", "offset": 0, "bits": 32, "zero_upper": true} }
   if s == "bx" { return {"base": "rbx", "offset": 0, "bits": 16, "zero_upper": false} }
   if s == "bl" { return {"base": "rbx", "offset": 0, "bits": 8, "zero_upper": false} }
   if s == "bh" { return {"base": "rbx", "offset": 8, "bits": 8, "zero_upper": false} }
   if s == "rcx" { return {"base": "rcx", "offset": 0, "bits": 64, "zero_upper": false} }
   if s == "ecx" { return {"base": "rcx", "offset": 0, "bits": 32, "zero_upper": true} }
   if s == "cx" { return {"base": "rcx", "offset": 0, "bits": 16, "zero_upper": false} }
   if s == "cl" { return {"base": "rcx", "offset": 0, "bits": 8, "zero_upper": false} }
   if s == "ch" { return {"base": "rcx", "offset": 8, "bits": 8, "zero_upper": false} }
   if s == "rdx" { return {"base": "rdx", "offset": 0, "bits": 64, "zero_upper": false} }
   if s == "edx" { return {"base": "rdx", "offset": 0, "bits": 32, "zero_upper": true} }
   if s == "dx" { return {"base": "rdx", "offset": 0, "bits": 16, "zero_upper": false} }
   if s == "dl" { return {"base": "rdx", "offset": 0, "bits": 8, "zero_upper": false} }
   if s == "dh" { return {"base": "rdx", "offset": 8, "bits": 8, "zero_upper": false} }
   if s == "rsi" { return {"base": "rsi", "offset": 0, "bits": 64, "zero_upper": false} }
   if s == "esi" { return {"base": "rsi", "offset": 0, "bits": 32, "zero_upper": true} }
   if s == "si" { return {"base": "rsi", "offset": 0, "bits": 16, "zero_upper": false} }
   if s == "sil" { return {"base": "rsi", "offset": 0, "bits": 8, "zero_upper": false} }
   if s == "rdi" { return {"base": "rdi", "offset": 0, "bits": 64, "zero_upper": false} }
   if s == "edi" { return {"base": "rdi", "offset": 0, "bits": 32, "zero_upper": true} }
   if s == "di" { return {"base": "rdi", "offset": 0, "bits": 16, "zero_upper": false} }
   if s == "dil" { return {"base": "rdi", "offset": 0, "bits": 8, "zero_upper": false} }
   if s == "rbp" { return {"base": "rbp", "offset": 0, "bits": 64, "zero_upper": false} }
   if s == "ebp" { return {"base": "rbp", "offset": 0, "bits": 32, "zero_upper": true} }
   if s == "bp" { return {"base": "rbp", "offset": 0, "bits": 16, "zero_upper": false} }
   if s == "bpl" { return {"base": "rbp", "offset": 0, "bits": 8, "zero_upper": false} }
   if s == "rsp" { return {"base": "rsp", "offset": 0, "bits": 64, "zero_upper": false} }
   if s == "esp" { return {"base": "rsp", "offset": 0, "bits": 32, "zero_upper": true} }
   if s == "sp" { return {"base": "rsp", "offset": 0, "bits": 16, "zero_upper": false} }
   if s == "spl" { return {"base": "rsp", "offset": 0, "bits": 8, "zero_upper": false} }
   mut n = 8
   while n < 16 {
      def base = "r" + to_str(n)
      if s == base || s == base + "d" || s == base + "w" || s == base + "b" {
         return {"base": base, "offset": 0, "bits": s == base ? 64 : (s == base + "d" ? 32 : (s == base + "w" ? 16 : 8)), "zero_upper": s == base + "d"}
      }
      n += 1
   }
   n = 0
   while n < 32 {
      def suffix = to_str(n)
      if s == "xmm" + suffix || s == "ymm" + suffix || s == "zmm" + suffix {
         return {"base": "zmm" + suffix, "offset": 0, "bits": str.startswith(s,"xmm") ? 128 : (str.startswith(s,"ymm") ? 256 : 512), "zero_upper": false}
      }
      n += 1
   }
   dict()
}

;; Physical intervals distinguish disjoint AL/AH lanes even though both
;; belong to RAX. Write coverage additionally accounts for dword zeroing.
fn _x86_slice_overlap(dict a, dict b) bool {
   if a.len == 0 || b.len == 0 || a.get("base", "") != b.get("base", "") { return false }
   def al = int(a.get("offset", 0))
   def bl = int(b.get("offset", 0))
   al < bl + int(b.get("bits", 0)) && bl < al + int(a.get("bits", 0))
}

;; Effective architectural writes include implicit zero extension.
fn _x86_write_end(dict write) int {
   def base = write.get("base", "")
   int(write.get("offset", 0)) + (write.get("zero_upper", false) ? (str.startswith(base, "zmm") ? 512 : 64) : int(write.get("bits", 0)))
}

fn _x86_write_intersects(dict write, dict read) bool {
   if write.len == 0 || read.len == 0 || write.get("base", "") != read.get("base", "") { return false }
   def start = int(read.get("offset", 0))
   int(write.get("offset", 0)) < start + int(read.get("bits", 0)) && start < _x86_write_end(write)
}

fn _x86_slice_covers(dict write, dict read) bool {
   if !_x86_write_intersects(write, read) { return false }
   def start = int(read.get("offset", 0))
   int(write.get("offset", 0)) <= start && _x86_write_end(write) >= start + int(read.get("bits", 0))
}

;; Return which independently written result fully supplies a read.
;; A read spanning both outputs needs a merge, not either result alone.
fn _x86_result_slot(dict low, dict high, dict read) int {
   if _x86_slice_covers(low, read) { return 1 }
   if _x86_slice_covers(high, read) { return 2 }
   0
}

;; Scalar register bit operations. The full-width case avoids shifting by 64.
fn _x86_scalar_mask(int bits) int {
   if bits >= 64 { return -1 }
   if bits <= 0 { return 0 }
   (1 << bits) - 1
}

fn _x86_slice_read(int parent, dict reg) int {
   def bits = int(reg.get("bits", 0))
   def offset = int(reg.get("offset", 0))
   if bits <= 0 || bits > 64 || offset < 0 || offset + bits > 64 { return 0 }
   (parent >> offset) & _x86_scalar_mask(bits)
}

fn _x86_slice_write(int parent, dict reg, int value) int {
   def bits = int(reg.get("bits", 0))
   def offset = int(reg.get("offset", 0))
   if bits <= 0 || bits > 64 || offset < 0 || offset + bits > 64 { return parent }
   def mask = _x86_scalar_mask(bits)
   if bits == 64 || reg.get("zero_upper", false) { return value & mask }
   (parent & ~(mask << offset)) | ((value & mask) << offset)
}

fn _slice_symbol_aliases(str sym) list {
   def s = str.lower(sym)
   match s {
      "rax", "eax", "ax", "al" -> ["rax", "eax", "ax", "al"]
      "ah" -> ["rax", "eax", "ax", "ah"]
      "rbx", "ebx", "bx", "bl" -> ["rbx", "ebx", "bx", "bl"]
      "bh" -> ["rbx", "ebx", "bx", "bh"]
      "rcx", "ecx", "cx", "cl" -> ["rcx", "ecx", "cx", "cl"]
      "ch" -> ["rcx", "ecx", "cx", "ch"]
      "rdx", "edx", "dx", "dl" -> ["rdx", "edx", "dx", "dl"]
      "dh" -> ["rdx", "edx", "dx", "dh"]
      "rsi", "esi", "si", "sil" -> ["rsi", "esi", "si", "sil"]
      "rdi", "edi", "di", "dil" -> ["rdi", "edi", "di", "dil"]
      "rbp", "ebp", "bp", "bpl" -> ["rbp", "ebp", "bp", "bpl"]
      "rsp", "esp", "sp", "spl" -> ["rsp", "esp", "sp", "spl"]
      "r8", "r8d", "r8w", "r8b" -> ["r8", "r8d", "r8w", "r8b"]
      "r9", "r9d", "r9w", "r9b" -> ["r9", "r9d", "r9w", "r9b"]
      "r10", "r10d", "r10w", "r10b" -> ["r10", "r10d", "r10w", "r10b"]
      "r11", "r11d", "r11w", "r11b" -> ["r11", "r11d", "r11w", "r11b"]
      "r12", "r12d", "r12w", "r12b" -> ["r12", "r12d", "r12w", "r12b"]
      "r13", "r13d", "r13w", "r13b" -> ["r13", "r13d", "r13w", "r13b"]
      "r14", "r14d", "r14w", "r14b" -> ["r14", "r14d", "r14w", "r14b"]
      "r15", "r15d", "r15w", "r15b" -> ["r15", "r15d", "r15w", "r15b"]
      "rip", "eip" -> ["rip", "eip"]
      _ -> [s]
   }
}

#main {
   assert(_symbols_from_text("mem(rax + item_1)").len == 2, "symbol extraction")
   assert(_slice_symbol_aliases("eax").len == 4, "register aliases")
   print("✓ core.os.dis.decomp.symbols self-test passed")
}
