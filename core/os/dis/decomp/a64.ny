;; Keywords: aarch64 arm64 decoder disassembler lift front-end
;; AArch64 front-end: one 32-bit word becomes a compact semantic form plus display text.
;; The decompiler's single IR (see ir.ny) consumes the semantic form; nothing here knows about x86.
;; Semantic forms (lists, first element names the shape):
;;   ["alu", op, rd, rn, src, bits, setflags]   op: add sub and orr eor bic orn eon
;;        src: ["i", n] | ["s", rm, shift(0 lsl 1 lsr 2 asr 3 ror), amount] | ["x", rm, option, amount]
;;   ["movz", rd, value, bits]  ["movk", rd, imm16, shift, bits]  ["adr", rd, absolute]
;;   ["bfm", kind(s u b), rd, rn, immr, imms, bits]  ["extr", rd, rn, rm, lsb, bits]
;;   ["shv", op(lsl lsr asr ror), rd, rn, rm, bits]
;;   ["madd", sub?, rd, rn, rm, ra, bits]  ["maddl", signed?, sub?, rd, rn, rm, ra]  ["mulh", signed?, rd, rn, rm]
;;   ["div", signed?, rd, rn, rm, bits]  ["csel", variant(0 csel 1 csinc 2 csinv 3 csneg), rd, rn, rm, cond, bits]
;;   ["ccmp", neg?, rn, src, nzcv, cond, bits]  ["rev", kind, rd, rn, bits]
;;   ["mem", load?, rt, size, signext(0 none 1 to w 2 to x), addr]  ["pair", load?, rt, rt2, size, signext, addr]
;;        addr: ["o", base, off] | ["pre", base, off] | ["post", base, off] | ["r", base, rm, option, amount] | ["lit", absolute]
;;   ["b", target] ["bl", target] ["bcond", cond, target] ["cb", nz?, rt, bits, target] ["tb", nz?, rt, bit, target]
;;   ["br", rn] ["blr", rn] ["ret", rn] ["nop"] ["trap"] ["svc", n] ["unk", word]
;; Register ids: 0..30 general, 31 zero register, 32 stack pointer.
module core.os.dis.decomp.a64(decode, rows, word_at, cond_name, cond_x86, reads_writes, arity)
use core
use core.str as str
use core.os.dis.decomp.rv64 as rv
use core.os.dis.decomp.arm32 as arm

fn _f(int w, int hi, int lo) int { (w >> lo) & ((1 << (hi - lo + 1)) - 1) }

fn _bit(int w, int n) int { (w >> n) & 1 }

fn _sx(int v, int bits) int { (v & (1 << (bits - 1))) != 0 ? v - (1 << bits) : v }

fn _hex(int n) str { n < 0 ? "-0x" + str.to_hex(0 - n, 0) : "0x" + str.to_hex(n, 0) }

fn _gp(int n, bool sp_ok) int { n == 31 ? (sp_ok ? 32 : 31) : n }

fn _rn(int r, int bits) str {
   if r == 31 { return bits == 64 ? "xzr" : "wzr" }
   if r == 32 { return bits == 64 ? "sp" : "wsp" }
   (bits == 64 ? "x" : "w") + to_str(r)
}

fn cond_name(int c) str {
   def t = ["eq", "ne", "cs", "cc", "mi", "pl", "vs", "vc", "hi", "ls", "ge", "lt", "gt", "le", "al", "nv"]
   str(t[c & 15])
}

;; The IR's condition vocabulary (shared with every other front-end).
fn cond_x86(int c) str {
   def t = ["e", "ne", "ae", "b", "s", "ns", "o", "no", "a", "be", "ge", "l", "g", "le", "", ""]
   str(t[c & 15])
}

fn word_at(any data, int off) int {
   load8(data, off) | (load8(data, off + 1) << 8) | (load8(data, off + 2) << 16) | (load8(data, off + 3) << 24)
}

;; DecodeBitMasks for logical immediates; returns -1 when the pattern is reserved or too wide for a tagged int.
fn _logical_imm(int n, int imms, int immr, int bits) int {
   def selector = (n << 6) | ((~imms) & 63)
   mut len = 0
   mut t = selector
   while t > 1 { t = t >> 1 len += 1 }
   if selector == 0 || len < 1 { return -1 }
   def esize = 1 << len
   if esize > bits { return -1 }
   def levels = esize - 1
   def s = imms & levels
   def r = immr & levels
   if s == levels { return -1 }
   mut elem = 0
   mut i = 0
   while i <= s { elem = elem | (1 << i) i += 1 }
   if r != 0 {
      def emask = esize == 64 ? -1 : (1 << esize) - 1
      elem = ((elem >> r) | (elem << (esize - r))) & emask
   }
   ;; replicate the element across the register in two 32-bit halves
   mut lo = 0
   mut hi = 0
   mut sh = 0
   while sh < 32 {
      lo = lo | ((elem & (esize >= 32 ? 0xffffffff : ((1 << esize) - 1))) << sh)
      sh += esize
      if esize >= 32 { break }
   }
   if esize == 64 {
      lo = elem & 0xffffffff
      hi = (elem >> 32) & 0xffffffff
   } else { hi = lo }
   lo = lo & 0xffffffff
   if bits == 32 { return lo }
   def shi = _sx(hi, 32)
   if shi > 268435455 || shi < -268435456 { return -1 }
   (shi << 32) | lo
}

fn _shift_name(int s) str { str(["lsl", "lsr", "asr", "ror"][s & 3]) }

fn _ext_name(int o) str { str(["uxtb", "uxth", "uxtw", "uxtx", "sxtb", "sxth", "sxtw", "sxtx"][o & 7]) }

fn _src_text(list src, int bits) str {
   def k = str(src[0])
   if k == "i" { return "#" + _hex(int(src[1])) }
   if k == "s" {
      def amt = int(src[3])
      return _rn(int(src[1]), bits) + (amt != 0 || int(src[2]) != 0 ? ", " + _shift_name(int(src[2])) + " #" + to_str(amt) : "")
   }
   def opt = int(src[2])
   if opt == 3 { return _rn(int(src[1]), 64) + (int(src[3]) != 0 ? ", lsl #" + to_str(int(src[3])) : "") }
   _rn(int(src[1]), (opt & 3) == 3 ? 64 : 32) + ", " + _ext_name(opt) + (int(src[3]) != 0 ? " #" + to_str(int(src[3])) : "")
}

fn _addr_text(list a) str {
   def k = str(a[0])
   if k == "lit" { return _hex(int(a[1])) }
   def base = _rn(int(a[1]), 64)
   if k == "o" { return int(a[2]) == 0 ? "[" + base + "]" : "[" + base + ", #" + to_str(int(a[2])) + "]" }
   if k == "pre" { return "[" + base + ", #" + to_str(int(a[2])) + "]!" }
   if k == "post" { return "[" + base + "], #" + to_str(int(a[2])) }
   def opt = int(a[3])
   def idx = _rn(int(a[2]), (opt & 1) == 1 ? 64 : 32)
   if opt == 3 { return "[" + base + ", " + idx + (int(a[4]) != 0 ? ", lsl #" + to_str(int(a[4])) : "") + "]" }
   "[" + base + ", " + idx + ", " + _ext_name(opt) + (int(a[4]) != 0 ? " #" + to_str(int(a[4])) : "") + "]"
}

fn _mem_mnemonic(bool load, int size, int sx) str {
   def sfx = size == 1 ? "b" : (size == 2 ? "h" : "")
   if load {
      if sx != 0 { return "ldrs" + (size == 4 ? "w" : sfx) }
      return "ldr" + sfx
   }
   "str" + sfx
}

;; ---------------------------------------------------------------- decoders per encoding group
fn _dp_imm(int w, int addr) list {
   def sf = _bit(w, 31)
   def bits = sf == 1 ? 64 : 32
   def rd = _f(w, 4, 0)
   def rn = _f(w, 9, 5)
   def sel = _f(w, 25, 23)
   if sel == 0 || sel == 1 {
      def imm = _sx((_f(w, 23, 5) << 2) | _f(w, 30, 29), 21)
      if _bit(w, 31) == 1 {
         def target = ((addr >> 12) << 12) + (imm << 12)
         return ["adrp", _rn(rd, 64) + ", " + _hex(target), ["adr", _gp(rd, false), target]]
      }
      return ["adr", _rn(rd, 64) + ", " + _hex(addr + imm), ["adr", _gp(rd, false), addr + imm]]
   }
   if sel == 2 {
      def sh = _bit(w, 22)
      def imm = _f(w, 21, 10) << (sh == 1 ? 12 : 0)
      def sub = _bit(w, 30) == 1
      def s = _bit(w, 29) == 1
      def rdr = _gp(rd, !s)
      def rnr = _gp(rn, true)
      def op = sub ? "sub" : "add"
      def sem = ["alu", op, rdr, rnr, ["i", imm], bits, s]
      if s && rd == 31 { return [sub ? "cmp" : "cmn", _rn(rnr, bits) + ", #" + _hex(imm), sem] }
      if !s && !sub && imm == 0 && (rd == 31 || rn == 31) { return ["mov", _rn(rdr, bits) + ", " + _rn(rnr, bits), sem] }
      return [op + (s ? "s" : ""), _rn(rdr, bits) + ", " + _rn(rnr, bits) + ", #" + _hex(imm), sem]
   }
   if sel == 4 {
      def opc = _f(w, 30, 29)
      def v = _logical_imm(_bit(w, 22), _f(w, 15, 10), _f(w, 21, 16), bits)
      if v == -1 { return ["unk", ".word " + _hex(w), ["unk", w]] }
      def ops = ["and", "orr", "eor", "and"]
      def s = opc == 3
      def rdr = _gp(rd, !s)
      def sem = ["alu", str(ops[opc]), rdr, _gp(rn, false), ["i", v], bits, s]
      if s && rd == 31 { return ["tst", _rn(rn, bits) + ", #" + _hex(v), sem] }
      if opc == 1 && rn == 31 { return ["mov", _rn(rdr, bits) + ", #" + _hex(v), sem] }
      return [str(ops[opc]) + (s ? "s" : ""), _rn(rdr, bits) + ", " + _rn(rn, bits) + ", #" + _hex(v), sem]
   }
   if sel == 5 {
      def opc = _f(w, 30, 29)
      def hw = _f(w, 22, 21)
      def imm16 = _f(w, 20, 5)
      if opc == 1 || (bits == 32 && hw > 1) { return ["unk", ".word " + _hex(w), ["unk", w]] }
      def shift = hw * 16
      if opc == 3 { return ["movk", _rn(rd, bits) + ", #" + _hex(imm16) + (shift != 0 ? ", lsl #" + to_str(shift) : ""), ["movk", _gp(rd, false), imm16, shift, bits]] }
      mut v = imm16 << shift
      if opc == 0 {
         if bits == 32 { v = (~v) & 0xffffffff } else { v = ~v }
      }
      if shift == 48 && imm16 >= 0x1000 { return ["unk", ".word " + _hex(w), ["unk", w]] }
      return ["mov", _rn(rd, bits) + ", #" + _hex(v), ["movz", _gp(rd, false), v, bits]]
   }
   if sel == 6 {
      def opc = _f(w, 30, 29)
      def immr = _f(w, 21, 16)
      def imms = _f(w, 15, 10)
      if opc == 3 { return ["unk", ".word " + _hex(w), ["unk", w]] }
      def kind = opc == 0 ? "s" : (opc == 1 ? "b" : "u")
      def sem = ["bfm", kind, _gp(rd, false), _gp(rn, false), immr, imms, bits]
      def top = bits - 1
      if kind == "u" {
         if imms == top && immr != 0 { return ["lsr", _rn(rd, bits) + ", " + _rn(rn, bits) + ", #" + to_str(immr), sem] }
         if imms + 1 == immr && imms != top { return ["lsl", _rn(rd, bits) + ", " + _rn(rn, bits) + ", #" + to_str(top - imms), sem] }
         if imms < immr { return ["ubfiz", _rn(rd, bits) + ", " + _rn(rn, bits) + ", #" + to_str(bits - immr) + ", #" + to_str(imms + 1), sem] }
         if immr == 0 && imms == 7 { return ["uxtb", _rn(rd, 32) + ", " + _rn(rn, 32), sem] }
         if immr == 0 && imms == 15 { return ["uxth", _rn(rd, 32) + ", " + _rn(rn, 32), sem] }
         return ["ubfx", _rn(rd, bits) + ", " + _rn(rn, bits) + ", #" + to_str(immr) + ", #" + to_str(imms - immr + 1), sem]
      }
      if kind == "s" {
         if imms == top { return ["asr", _rn(rd, bits) + ", " + _rn(rn, bits) + ", #" + to_str(immr), sem] }
         if immr == 0 && imms == 7 { return ["sxtb", _rn(rd, bits) + ", " + _rn(rn, 32), sem] }
         if immr == 0 && imms == 15 { return ["sxth", _rn(rd, bits) + ", " + _rn(rn, 32), sem] }
         if immr == 0 && imms == 31 && bits == 64 { return ["sxtw", _rn(rd, 64) + ", " + _rn(rn, 32), sem] }
         if imms < immr { return ["sbfiz", _rn(rd, bits) + ", " + _rn(rn, bits) + ", #" + to_str(bits - immr) + ", #" + to_str(imms + 1), sem] }
         return ["sbfx", _rn(rd, bits) + ", " + _rn(rn, bits) + ", #" + to_str(immr) + ", #" + to_str(imms - immr + 1), sem]
      }
      if imms < immr { return ["bfi", _rn(rd, bits) + ", " + _rn(rn, bits) + ", #" + to_str(bits - immr) + ", #" + to_str(imms + 1), sem] }
      return ["bfxil", _rn(rd, bits) + ", " + _rn(rn, bits) + ", #" + to_str(immr) + ", #" + to_str(imms - immr + 1), sem]
   }
   ;; extract
   def rm = _f(w, 20, 16)
   def lsb = _f(w, 15, 10)
   def sem = ["extr", _gp(rd, false), _gp(rn, false), _gp(rm, false), lsb, bits]
   if rn == rm { return ["ror", _rn(rd, bits) + ", " + _rn(rn, bits) + ", #" + to_str(lsb), sem] }
   ["extr", _rn(rd, bits) + ", " + _rn(rn, bits) + ", " + _rn(rm, bits) + ", #" + to_str(lsb), sem]
}

fn _branch_sys(int w, int addr) list {
   if _f(w, 30, 26) == 5 {
      def t = addr + (_sx(_f(w, 25, 0), 26) << 2)
      return _bit(w, 31) == 1 ? ["bl", _hex(t), ["bl", t]] : ["b", _hex(t), ["b", t]]
   }
   if _f(w, 31, 24) == 0x54 && _bit(w, 4) == 0 {
      def c = _f(w, 3, 0)
      def t = addr + (_sx(_f(w, 23, 5), 19) << 2)
      return ["b." + cond_name(c), _hex(t), ["bcond", c, t]]
   }
   if _f(w, 30, 25) == 0x1a {
      def bits = _bit(w, 31) == 1 ? 64 : 32
      def nz = _bit(w, 24)
      def t = addr + (_sx(_f(w, 23, 5), 19) << 2)
      def rt = _f(w, 4, 0)
      return [nz == 1 ? "cbnz" : "cbz", _rn(rt, bits) + ", " + _hex(t), ["cb", nz == 1, rt, bits, t]]
   }
   if _f(w, 30, 25) == 0x1b {
      def nz = _bit(w, 24)
      def bitn = (_bit(w, 31) << 5) | _f(w, 23, 19)
      def t = addr + (_sx(_f(w, 18, 5), 14) << 2)
      def rt = _f(w, 4, 0)
      return [nz == 1 ? "tbnz" : "tbz", _rn(rt, bitn >= 32 ? 64 : 32) + ", #" + to_str(bitn) + ", " + _hex(t), ["tb", nz == 1, rt, bitn, t]]
   }
   if _f(w, 31, 25) == 0x6b && _f(w, 20, 16) == 31 {
      def opc = _f(w, 24, 21)
      def rn = _f(w, 9, 5)
      if opc == 0 { return ["br", _rn(rn, 64), ["br", rn]] }
      if opc == 1 { return ["blr", _rn(rn, 64), ["blr", rn]] }
      if opc == 2 { return ["ret", rn == 30 ? "" : _rn(rn, 64), ["ret", rn]] }
   }
   if _f(w, 31, 22) == 0x354 {
      if w == 0xd503201f { return ["nop", "", ["nop"]] }
      if _f(w, 31, 20) == 0xd53 { return ["mrs", _rn(_f(w, 4, 0), 64) + ", s" + to_str(_f(w, 20, 5)), ["mrs", _gp(_f(w, 4, 0), false), _f(w, 20, 5)]] }
      return ["hint", "", ["nop"]]
   }
   if _f(w, 31, 24) == 0xd4 {
      def opc = _f(w, 23, 21)
      def imm = _f(w, 20, 5)
      if opc == 0 && _f(w, 1, 0) == 1 { return ["svc", "#" + to_str(imm), ["svc", imm]] }
      return [opc == 1 ? "brk" : "hlt", "#" + to_str(imm), ["trap"]]
   }
   if _f(w, 31, 16) == 0 { return ["udf", "#" + to_str(_f(w, 15, 0)), ["trap"]] }
   ["unk", ".word " + _hex(w), ["unk", w]]
}

fn _ldst(int w, int addr) list {
   def rt = _f(w, 4, 0)
   def rn = _f(w, 9, 5)
   if _bit(w, 26) == 0 && _f(w, 29, 24) == 8 { return _ldex(w) }
   def vec = _bit(w, 26) == 1
   if _f(w, 29, 27) != 7 { return ["unk", ".word " + _hex(w), ["unk", w]] }
   def kind = _f(w, 25, 24)
   def reg_off = kind == 0 && _bit(w, 21) == 1 && _f(w, 11, 10) == 2
   if kind > 1 || (kind == 0 && _bit(w, 21) == 1 && !reg_off) { return ["unk", ".word " + _hex(w), ["unk", w]] }
   def size = _f(w, 31, 30)
   def opc = _f(w, 23, 22)
   if vec {
      def vb = (opc >= 2 && size == 0) ? 16 : (1 << size)
      if opc >= 2 && size != 0 { return ["unk", ".word " + _hex(w), ["unk", w]] }
      def vload = (opc & 1) == 1
      mut va = []
      mut vmn = vload ? "ldr" : "str"
      if kind == 1 { va = ["o", _gp(rn, true), _f(w, 21, 10) * vb] }
      elif reg_off { va = ["r", _gp(rn, true), _gp(_f(w, 20, 16), false), _f(w, 15, 13), _bit(w, 12) == 1 ? (vb == 16 ? 4 : size) : 0] }
      else {
         def vimm = _sx(_f(w, 20, 12), 9)
         def vm2 = _f(w, 11, 10)
         if vm2 == 0 { va = ["o", _gp(rn, true), vimm] vmn = vload ? "ldur" : "stur" }
         elif vm2 == 1 { va = ["post", _gp(rn, true), vimm] }
         elif vm2 == 3 { va = ["pre", _gp(rn, true), vimm] }
         else { return ["unk", ".word " + _hex(w), ["unk", w]] }
      }
      return [vmn, _vreg(rt, vb) + ", " + _addr_text(va), ["vmem", vload, rt, vb, va]]
   }
   mut load = opc != 0
   mut sx = 0
   if opc == 2 { sx = 2 }
   if opc == 3 { sx = 1 }
   if size == 3 && opc >= 2 { return ["prfm", "", ["nop"]] }
   if size == 2 && opc == 3 { return ["unk", ".word " + _hex(w), ["unk", w]] }
   if opc == 1 { sx = 0 }
   def bytes = 1 << size
   mut a = []
   mut mn = _mem_mnemonic(load, bytes, sx)
   if kind == 1 {
      a = ["o", _gp(rn, true), _f(w, 21, 10) * bytes]
   } elif reg_off {
      a = ["r", _gp(rn, true), _gp(_f(w, 20, 16), false), _f(w, 15, 13), _bit(w, 12) == 1 ? size : 0]
   } else {
      def imm = _sx(_f(w, 20, 12), 9)
      def m2 = _f(w, 11, 10)
      if m2 == 0 {
         a = ["o", _gp(rn, true), imm]
         mn = (load ? "ldur" : "stur") + (sx != 0 ? "s" : "") + (bytes == 1 ? "b" : (bytes == 2 ? "h" : (sx != 0 && bytes == 4 ? "w" : "")))
      }
      elif m2 == 1 { a = ["post", _gp(rn, true), imm] }
      elif m2 == 3 { a = ["pre", _gp(rn, true), imm] }
      else { return ["unk", ".word " + _hex(w), ["unk", w]] }
   }
   def regbits = (sx == 2 || (sx == 0 && size == 3)) ? 64 : 32
   [mn, _rn(rt, regbits) + ", " + _addr_text(a), ["mem", load, _gp(rt, false), bytes, sx, a]]
}

;; exclusive and acquire/release accesses: modelled as the plain access (a retry loop stays visible)
fn _ldex(int w) list {
   def rt = _f(w, 4, 0)
   def rn = _f(w, 9, 5)
   def rs = _f(w, 20, 16)
   def size = _f(w, 31, 30)
   def bytes = 1 << size
   def load = _bit(w, 22) == 1
   if _bit(w, 21) == 1 { return ["unk", ".word " + _hex(w), ["unk", w]] }
   def o2 = _bit(w, 23)
   def o0 = _bit(w, 15)
   def a = ["o", _gp(rn, true), 0]
   def regbits = size == 3 ? 64 : 32
   def sfx = size == 0 ? "b" : (size == 1 ? "h" : "")
   if o2 == 1 {
      return [(load ? (o0 == 1 ? "ldar" : "ldlar") : (o0 == 1 ? "stlr" : "stllr")) + sfx, _rn(rt, regbits) + ", [" + _rn(_gp(rn, true), 64) + "]", ["mem", load, _gp(rt, false), bytes, 0, a]]
   }
   if load { return [(o0 == 1 ? "ldaxr" : "ldxr") + sfx, _rn(rt, regbits) + ", [" + _rn(_gp(rn, true), 64) + "]", ["mem", true, _gp(rt, false), bytes, 0, a]] }
   [(o0 == 1 ? "stlxr" : "stxr") + sfx, _rn(rs, 32) + ", " + _rn(rt, regbits) + ", [" + _rn(_gp(rn, true), 64) + "]", ["stx", _gp(rs, false), _gp(rt, false), bytes, a]]
}

fn _ldst_pair_lit(int w, int addr) list {
   def rt = _f(w, 4, 0)
   def rn = _f(w, 9, 5)
   def vec = _bit(w, 26) == 1
   if vec && _f(w, 29, 27) == 3 {
      def vo = _f(w, 31, 30)
      if vo > 2 { return ["unk", ".word " + _hex(w), ["unk", w]] }
      def vt = addr + (_sx(_f(w, 23, 5), 19) << 2)
      def vb = 4 << vo
      return ["ldr", _vreg(rt, vb) + ", " + _hex(vt), ["vmem", true, rt, vb, ["lit", vt]]]
   }
   if vec {
      def vo = _f(w, 31, 30)
      if vo > 2 { return ["unk", ".word " + _hex(w), ["unk", w]] }
      def vb = 4 << vo
      def vload = _bit(w, 22) == 1
      def vmd = _f(w, 24, 23)
      def vrt2 = _f(w, 14, 10)
      def vimm = _sx(_f(w, 21, 15), 7) * vb
      if vmd == 0 { return ["unk", ".word " + _hex(w), ["unk", w]] }
      def va = vmd == 1 ? ["post", _gp(rn, true), vimm] : (vmd == 3 ? ["pre", _gp(rn, true), vimm] : ["o", _gp(rn, true), vimm])
      return [vload ? "ldp" : "stp", _vreg(rt, vb) + ", " + _vreg(vrt2, vb) + ", " + _addr_text(va), ["vpair", vload, rt, vrt2, vb, va]]
   }
   if _f(w, 29, 27) == 3 && _f(w, 25, 24) == 0 {
      ;; load literal
      def opc = _f(w, 31, 30)
      def t = addr + (_sx(_f(w, 23, 5), 19) << 2)
      def size = opc == 0 ? 4 : 8
      def sx = opc == 2 ? 2 : 0
      return [opc == 2 ? "ldrsw" : "ldr", _rn(rt, opc == 0 ? 32 : 64) + ", " + _hex(t), ["mem", true, _gp(rt, false), opc == 2 ? 4 : size, sx, ["lit", t]]]
   }
   def opc = _f(w, 31, 30)
   def load = _bit(w, 22) == 1
   def md = _f(w, 24, 23)
   def rt2 = _f(w, 14, 10)
   def size = opc == 2 ? 8 : 4
   def imm = _sx(_f(w, 21, 15), 7) * size
   def sx = (opc == 1 && load) ? 2 : 0
   if opc == 3 || (opc == 1 && !load) || md == 0 { return ["unk", ".word " + _hex(w), ["unk", w]] }
   def a = md == 1 ? ["post", _gp(rn, true), imm] : (md == 3 ? ["pre", _gp(rn, true), imm] : ["o", _gp(rn, true), imm])
   def regbits = size == 8 || sx == 2 ? 64 : 32
   [(load ? "ldp" : "stp") + (sx == 2 ? "sw" : ""), _rn(rt, regbits) + ", " + _rn(rt2, regbits) + ", " + _addr_text(a), ["pair", load, _gp(rt, false), _gp(rt2, false), sx == 2 ? 4 : size, sx, a]]
}

fn _dp_reg(int w, int addr) list {
   def sf = _bit(w, 31)
   def bits = sf == 1 ? 64 : 32
   def rd = _f(w, 4, 0)
   def rn = _f(w, 9, 5)
   def rm = _f(w, 20, 16)
   def hi = _f(w, 28, 24)
   if hi == 10 {
      ;; logical, shifted register
      def opc = _f(w, 30, 29)
      def n = _bit(w, 21)
      def sh = _f(w, 23, 22)
      def amt = _f(w, 15, 10)
      if bits == 32 && amt > 31 { return ["unk", ".word " + _hex(w), ["unk", w]] }
      def names = n == 0 ? ["and", "orr", "eor", "and"] : ["bic", "orn", "eon", "bic"]
      def opn = str(names[opc])
      def s = opc == 3
      def src = ["s", _gp(rm, false), sh, amt]
      def sem = ["alu", opn, _gp(rd, false), _gp(rn, false), src, bits, s]
      if s && rd == 31 && n == 0 { return ["tst", _rn(rn, bits) + ", " + _src_text(src, bits), sem] }
      if opc == 1 && n == 0 && rn == 31 {
         if sh == 0 && amt == 0 { return ["mov", _rn(rd, bits) + ", " + _rn(rm, bits), sem] }
         return ["mov", _rn(rd, bits) + ", " + _src_text(src, bits), sem]
      }
      if opc == 1 && n == 1 && rn == 31 { return ["mvn", _rn(rd, bits) + ", " + _src_text(src, bits), sem] }
      return [opn + (s ? "s" : ""), _rn(rd, bits) + ", " + _rn(rn, bits) + ", " + _src_text(src, bits), sem]
   }
   if hi == 11 {
      def sub = _bit(w, 30) == 1
      def s = _bit(w, 29) == 1
      def opn = sub ? "sub" : "add"
      mut src = []
      mut rdr = _gp(rd, !s)
      mut rnr = _gp(rn, false)
      if _bit(w, 21) == 0 {
         if _f(w, 23, 22) == 3 || (bits == 32 && _f(w, 15, 10) > 31) { return ["unk", ".word " + _hex(w), ["unk", w]] }
         src = ["s", _gp(rm, false), _f(w, 23, 22), _f(w, 15, 10)]
      } else {
         src = ["x", _gp(rm, false), _f(w, 15, 13), _f(w, 12, 10)]
         rnr = _gp(rn, true)
      }
      def sem = ["alu", opn, rdr, rnr, src, bits, s]
      if s && rd == 31 { return [sub ? "cmp" : "cmn", _rn(rnr, bits) + ", " + _src_text(src, bits), sem] }
      if sub && rn == 31 && str(src[0]) == "s" && !s { return ["neg", _rn(rdr, bits) + ", " + _src_text(src, bits), sem] }
      return [opn + (s ? "s" : ""), _rn(rdr, bits) + ", " + _rn(rnr, bits) + ", " + _src_text(src, bits), sem]
   }
   def g = _f(w, 28, 21)
   if g == 0xd0 {
      if _f(w, 15, 10) != 0 { return ["unk", ".word " + _hex(w), ["unk", w]] }
      def asub = _bit(w, 30) == 1
      def aset = _bit(w, 29) == 1
      def aname = asub ? "sbc" : "adc"
      def ard = _gp(rd, false)
      def arn = _gp(rn, false)
      def asrc = ["s", _gp(rm, false), 0, 0]
      return [aname + (aset ? "s" : ""), _rn(ard, bits) + ", " + _rn(arn, bits) + ", " + _src_text(asrc, bits), ["alu", aname, ard, arn, asrc, bits, aset]]
   }
   if g == 0xd2 {
      def sub = _bit(w, 30) == 1
      def c = _f(w, 15, 12)
      def nz = _f(w, 3, 0)
      def src = _bit(w, 11) == 1 ? ["i", rm] : ["s", rm, 0, 0]
      return [sub ? "ccmp" : "ccmn", _rn(rn, bits) + ", " + (_bit(w, 11) == 1 ? "#" + to_str(rm) : _rn(rm, bits)) + ", #" + to_str(nz) + ", " + cond_name(c), ["ccmp", !sub, _gp(rn, false), src, nz, c, bits]]
   }
   if g == 0xd4 {
      def op = _bit(w, 30)
      def o2 = _f(w, 11, 10)
      def c = _f(w, 15, 12)
      def variant = op == 0 ? (o2 == 0 ? 0 : 1) : (o2 == 0 ? 2 : 3)
      if _bit(w, 29) == 1 || o2 > 1 { return ["unk", ".word " + _hex(w), ["unk", w]] }
      def sem = ["csel", variant, _gp(rd, false), _gp(rn, false), _gp(rm, false), c, bits]
      def nm = str(["csel", "csinc", "csinv", "csneg"][variant])
      if variant == 1 && rn == 31 && rm == 31 && c < 14 { return ["cset", _rn(rd, bits) + ", " + cond_name(c ^ 1), sem] }
      if variant == 2 && rn == 31 && rm == 31 && c < 14 { return ["csetm", _rn(rd, bits) + ", " + cond_name(c ^ 1), sem] }
      return [nm, _rn(rd, bits) + ", " + _rn(rn, bits) + ", " + _rn(rm, bits) + ", " + cond_name(c), sem]
   }
   if g == 0xd6 {
      def op = _f(w, 15, 10)
      if _bit(w, 30) == 1 {
         def r1 = _f(w, 20, 16)
         def kinds = ["rbit", "rev16", "rev32", "rev", "clz", "cls"]
         if r1 != 0 || op > 5 { return ["unk", ".word " + _hex(w), ["unk", w]] }
         mut k = str(kinds[op])
         if op == 2 && bits == 32 { k = "rev" }
         return [k, _rn(rd, bits) + ", " + _rn(rn, bits), ["rev", k, _gp(rd, false), _gp(rn, false), bits]]
      }
      if _bit(w, 29) == 1 { return ["unk", ".word " + _hex(w), ["unk", w]] }
      if op == 2 || op == 3 {
         return [op == 2 ? "udiv" : "sdiv", _rn(rd, bits) + ", " + _rn(rn, bits) + ", " + _rn(rm, bits), ["div", op == 3, _gp(rd, false), _gp(rn, false), _gp(rm, false), bits]]
      }
      if op >= 8 && op <= 11 {
         def nm = str(["lsl", "lsr", "asr", "ror"][op - 8])
         return [nm, _rn(rd, bits) + ", " + _rn(rn, bits) + ", " + _rn(rm, bits), ["shv", nm, _gp(rd, false), _gp(rn, false), _gp(rm, false), bits]]
      }
      return ["unk", ".word " + _hex(w), ["unk", w]]
   }
   if hi == 27 {
      def ra = _f(w, 14, 10)
      def o0 = _bit(w, 15)
      def op31 = _f(w, 23, 21)
      if _f(w, 30, 29) != 0 { return ["unk", ".word " + _hex(w), ["unk", w]] }
      if op31 == 0 {
         def sem = ["madd", o0 == 1, _gp(rd, false), _gp(rn, false), _gp(rm, false), _gp(ra, false), bits]
         if ra == 31 { return [o0 == 1 ? "mneg" : "mul", _rn(rd, bits) + ", " + _rn(rn, bits) + ", " + _rn(rm, bits), sem] }
         return [o0 == 1 ? "msub" : "madd", _rn(rd, bits) + ", " + _rn(rn, bits) + ", " + _rn(rm, bits) + ", " + _rn(ra, bits), sem]
      }
      if op31 == 1 || op31 == 5 {
         def sg = op31 == 1
         def nm = (sg ? "s" : "u") + (o0 == 1 ? "msubl" : "maddl")
         def sem = ["maddl", sg, o0 == 1, _gp(rd, false), _gp(rn, false), _gp(rm, false), _gp(ra, false)]
         if ra == 31 { return [(sg ? "smull" : "umull"), _rn(rd, 64) + ", " + _rn(rn, 32) + ", " + _rn(rm, 32), sem] }
         return [nm, _rn(rd, 64) + ", " + _rn(rn, 32) + ", " + _rn(rm, 32) + ", " + _rn(ra, 64), sem]
      }
      if (op31 == 2 || op31 == 6) && o0 == 0 {
         return [op31 == 2 ? "smulh" : "umulh", _rn(rd, 64) + ", " + _rn(rn, 64) + ", " + _rn(rm, 64), ["mulh", op31 == 2, _gp(rd, false), _gp(rn, false), _gp(rm, false)]]
      }
   }
   ["unk", ".word " + _hex(w), ["unk", w]]
}

;; ---------------------------------------------------------------- scalar FP and AdvSIMD
;; Vector and floating-point operations are modelled as named operations on the 128-bit register file (opaque, like
;; the x86 packed ops): ["vop", name, dest, [args]] with dest ["v", n] | ["x", n, bits] and args "v12" | "x3" | "w3" | "#imm".
fn _vreg(int n, int bytes) str {
   (bytes == 16 ? "q" : (bytes == 8 ? "d" : (bytes == 4 ? "s" : (bytes == 2 ? "h" : "b")))) + to_str(n)
}

fn _arr(int size, int q) str {
   def t = ["8b", "16b", "4h", "8h", "2s", "4s", "1d", "2d"]
   str(t[size * 2 + q])
}

fn _vop(str mn, str ops, str name, list dest, list args) list {
   [mn, ops, ["vop", name, dest, args]]
}

fn _fp_imm8(int imm8, int dbl) str {
   ;; VFPExpandImm: (16 + f) / 16 * 2^exp, printed with up to six decimals
   def sign = (imm8 >> 7) & 1
   def e = (imm8 >> 4) & 7
   def f = imm8 & 15
   mut z = (e ^ 4) - 4 + 3
   mut r = (16 + f) * 1000000 / 16
   while z > 0 { r = r * 2 z -= 1 }
   while z < 0 { r = r / 2 z += 1 }
   mut fs = to_str(r % 1000000)
   while fs.len < 6 { fs = "0" + fs }
   while fs.len > 1 && load8(fs, fs.len - 1) == 48 { fs = str._substr(fs, 0, fs.len - 1) }
   (sign == 1 ? "-" : "") + to_str(r / 1000000) + "." + fs
}

fn _fpsimd(int w, int addr) list {
   def rd = _f(w, 4, 0)
   def rn = _f(w, 9, 5)
   def rm = _f(w, 20, 16)
   def bad = ["unk", ".word " + _hex(w), ["unk", w]]
   if _f(w, 28, 24) == 0x1e && _bit(w, 29) == 0 && _bit(w, 31) == 0 && !(_bit(w, 21) == 1 && _f(w, 15, 10) == 0) {
      def ft = _f(w, 23, 22)
      if ft > 1 { return bad }
      def sz = ft == 1 ? 8 : 4
      def sfx = ft == 1 ? "64" : "32"
      def r1 = _vreg(rd, sz)
      def r2 = _vreg(rn, sz)
      def r3 = _vreg(rm, sz)
      if _bit(w, 21) == 1 && _f(w, 11, 10) == 2 {
         def names = ["fmul", "fdiv", "fadd", "fsub", "fmax", "fmin", "fmaxnm", "fminnm", "fnmul"]
         def op = _f(w, 15, 12)
         if op > 8 { return bad }
         return _vop(str(names[op]), r1 + ", " + r2 + ", " + r3, str(names[op]) + sfx, ["v", rd], ["v" + to_str(rn), "v" + to_str(rm)])
      }
      if _bit(w, 21) == 1 && _f(w, 14, 10) == 16 {
         def op = _f(w, 20, 15)
         if op == 0 { return _vop("fmov", r1 + ", " + r2, "fmov", ["v", rd], ["v" + to_str(rn)]) }
         if op == 1 { return _vop("fabs", r1 + ", " + r2, "fabs" + sfx, ["v", rd], ["v" + to_str(rn)]) }
         if op == 2 { return _vop("fneg", r1 + ", " + r2, "fneg" + sfx, ["v", rd], ["v" + to_str(rn)]) }
         if op == 3 { return _vop("fsqrt", r1 + ", " + r2, "fsqrt" + sfx, ["v", rd], ["v" + to_str(rn)]) }
         if op == 4 || op == 5 {
            def to_d = op == 5
            return _vop("fcvt", _vreg(rd, to_d ? 8 : 4) + ", " + r2, to_d ? "fcvt_s2d" : "fcvt_d2s", ["v", rd], ["v" + to_str(rn)])
         }
         if op >= 8 && op <= 15 {
            def rn_names = ["frintn", "frintp", "frintm", "frintz", "frinta", "", "frintx", "frinti"]
            def nm = str(rn_names[op - 8])
            if nm.len == 0 { return bad }
            return _vop(nm, r1 + ", " + r2, nm + sfx, ["v", rd], ["v" + to_str(rn)])
         }
         return bad
      }
      if _bit(w, 21) == 1 && _f(w, 13, 10) == 8 && _f(w, 2, 0) == 0 {
         def zero = _bit(w, 3) == 1
         def nm = _bit(w, 4) == 1 ? "fcmpe" : "fcmp"
         return [nm, r2 + ", " + (zero ? "#0.0" : r3), ["fcmp", rn, zero ? -1 : rm]]
      }
      if _bit(w, 21) == 1 && _f(w, 12, 10) == 4 {
         def imm8 = _f(w, 20, 13)
         return _vop("fmov", r1 + ", #" + _fp_imm8(imm8, ft), "fmovi" + sfx, ["v", rd], ["#" + to_str(imm8)])
      }
      if _bit(w, 21) == 1 && _f(w, 11, 10) == 3 {
         def c = _f(w, 15, 12)
         return ["fcsel", r1 + ", " + r2 + ", " + r3 + ", " + cond_name(c), ["fcsel", rd, rn, rm, c]]
      }
      return bad
   }
   if _f(w, 28, 24) == 0x1e && _bit(w, 29) == 0 && _bit(w, 21) == 1 && _f(w, 15, 10) == 0 {
      def sf = _bit(w, 31)
      def ft = _f(w, 23, 22)
      def rmode = _f(w, 20, 19)
      def opc = _f(w, 18, 16)
      def gb = sf == 1 ? 64 : 32
      def sz = ft == 1 ? 8 : 4
      def sfx = ft == 1 ? "64" : "32"
      if rmode == 0 && opc == 2 || rmode == 0 && opc == 3 {
         def nm = opc == 2 ? "scvtf" : "ucvtf"
         return _vop(nm, _vreg(rd, sz) + ", " + _rn(rn, gb), nm + sfx, ["v", rd], [(sf == 1 ? "x" : "w") + to_str(rn)])
      }
      if rmode == 3 && opc <= 1 {
         def nm = opc == 0 ? "fcvtzs" : "fcvtzu"
         return _vop(nm, _rn(rd, gb) + ", " + _vreg(rn, sz), nm + sfx, ["x", rd, gb], ["v" + to_str(rn)])
      }
      if rmode == 0 && opc == 6 { return _vop("fmov", _rn(rd, gb) + ", " + _vreg(rn, sz), "fmov_to_gpr", ["x", rd, gb], ["v" + to_str(rn)]) }
      if rmode == 0 && opc == 7 { return _vop("fmov", _vreg(rd, sz) + ", " + _rn(rn, gb), "fmov_from_gpr", ["v", rd], [(sf == 1 ? "x" : "w") + to_str(rn)]) }
      if opc <= 1 && (rmode == 0 || rmode == 1 || rmode == 2) {
         def nm = (rmode == 0 ? "fcvtn" : (rmode == 1 ? "fcvtp" : "fcvtm")) + (opc == 0 ? "s" : "u")
         return _vop(nm, _rn(rd, gb) + ", " + _vreg(rn, sz), nm + sfx, ["x", rd, gb], ["v" + to_str(rn)])
      }
      return bad
   }
   if _f(w, 28, 24) == 0x1f && _bit(w, 31) == 0 {
      def ft = _f(w, 23, 22)
      if ft > 1 { return bad }
      def sz = ft == 1 ? 8 : 4
      def ra = _f(w, 14, 10)
      def o1 = _bit(w, 21)
      def o0 = _bit(w, 15)
      def nm = o1 == 0 ? (o0 == 0 ? "fmadd" : "fmsub") : (o0 == 0 ? "fnmadd" : "fnmsub")
      return _vop(nm, _vreg(rd, sz) + ", " + _vreg(rn, sz) + ", " + _vreg(rm, sz) + ", " + _vreg(ra, sz), nm + (ft == 1 ? "64" : "32"), ["v", rd], ["v" + to_str(rn), "v" + to_str(rm), "v" + to_str(ra)])
   }
   ;; AdvSIMD
   def q = _bit(w, 30)
   def u = _bit(w, 29)
   if _bit(w, 31) == 0 && _f(w, 28, 24) == 0xe && _bit(w, 21) == 1 && _bit(w, 10) == 1 {
      def size = _f(w, 23, 22)
      def opc = _f(w, 15, 11)
      def arr = _arr(size, q)
      mut nm = ""
      if opc == 3 {
         def lg = u == 0 ? ["and", "bic", "orr", "orn"] : ["eor", "bsl", "bit", "bif"]
         nm = str(lg[size])
         def a2 = q == 1 ? "16b" : "8b"
         return _vop(nm, "v" + to_str(rd) + "." + a2 + ", v" + to_str(rn) + "." + a2 + ", v" + to_str(rm) + "." + a2, "v" + nm, ["v", rd], ["v" + to_str(rd), "v" + to_str(rn), "v" + to_str(rm)])
      }
      if opc == 0x10 { nm = u == 0 ? "add" : "sub" }
      elif opc == 0x11 { nm = u == 0 ? "cmtst" : "cmeq" }
      elif opc == 0x13 { nm = u == 0 ? "mul" : "pmul" }
      elif opc == 0x12 { nm = u == 0 ? "mla" : "mls" }
      elif opc == 0 { nm = u == 0 ? "shadd" : "uhadd" }
      elif opc == 2 { nm = u == 0 ? "srhadd" : "urhadd" }
      elif opc == 6 { nm = u == 0 ? "cmgt" : "cmhi" }
      elif opc == 7 { nm = u == 0 ? "cmge" : "cmhs" }
      elif opc == 0xc { nm = u == 0 ? "smax" : "umax" }
      elif opc == 0xd { nm = u == 0 ? "smin" : "umin" }
      elif opc == 0x17 && u == 0 { nm = "addp" }
      elif opc == 0x14 { nm = u == 0 ? "smaxp" : "umaxp" }
      elif opc == 0x15 { nm = u == 0 ? "sminp" : "uminp" }
      elif opc == 8 { nm = u == 0 ? "sshl" : "ushl" }
      else { return bad }
      return _vop(nm, "v" + to_str(rd) + "." + arr + ", v" + to_str(rn) + "." + arr + ", v" + to_str(rm) + "." + arr, "v" + nm + "_" + arr, ["v", rd], ["v" + to_str(rn), "v" + to_str(rm)])
   }
   if _bit(w, 31) == 0 && _f(w, 28, 24) == 0xe && _f(w, 21, 17) == 0x18 && _f(w, 11, 10) == 2 {
      def size = _f(w, 23, 22)
      def opc = _f(w, 16, 12)
      mut nm = ""
      if opc == 0x1b && u == 0 { nm = "addv" }
      elif opc == 0xa { nm = u == 0 ? "smaxv" : "umaxv" }
      elif opc == 0x1a { nm = u == 0 ? "sminv" : "uminv" }
      elif opc == 3 { nm = u == 0 ? "saddlv" : "uaddlv" }
      else { return bad }
      def dbytes = nm == "saddlv" || nm == "uaddlv" ? (1 << (size + 1)) : (1 << size)
      return _vop(nm, _vreg(rd, dbytes) + ", v" + to_str(rn) + "." + _arr(size, q), "v" + nm, ["v", rd], ["v" + to_str(rn)])
   }
   if _bit(w, 31) == 0 && _f(w, 28, 21) == 0x70 && _bit(w, 15) == 0 && _bit(w, 10) == 1 {
      def imm5 = _f(w, 20, 16)
      def imm4 = _f(w, 14, 11)
      mut sh = 0
      while sh < 4 && ((imm5 >> sh) & 1) == 0 { sh += 1 }
      def idx = imm5 >> (sh + 1)
      def esz = ["b", "h", "s", "d"]
      if u == 0 && imm4 == 1 { return _vop("dup", "v" + to_str(rd) + "." + _arr(sh, q) + ", " + _rn(rn, sh == 3 ? 64 : 32), "vdup" + to_str(1 << sh), ["v", rd], [(sh == 3 ? "x" : "w") + to_str(rn)]) }
      if u == 0 && imm4 == 0 { return _vop("dup", "v" + to_str(rd) + "." + _arr(sh, q) + ", v" + to_str(rn) + "." + str(esz[sh]) + "[" + to_str(idx) + "]", "vdupe" + to_str(1 << sh), ["v", rd], ["v" + to_str(rn), "#" + to_str(idx)]) }
      if u == 0 && imm4 == 7 { return _vop("umov", _rn(rd, q == 1 ? 64 : 32) + ", v" + to_str(rn) + "." + str(esz[sh]) + "[" + to_str(idx) + "]", "vumov" + to_str(1 << sh), ["x", rd, q == 1 ? 64 : 32], ["v" + to_str(rn), "#" + to_str(idx)]) }
      if u == 0 && imm4 == 5 { return _vop("smov", _rn(rd, q == 1 ? 64 : 32) + ", v" + to_str(rn) + "." + str(esz[sh]) + "[" + to_str(idx) + "]", "vsmov" + to_str(1 << sh), ["x", rd, q == 1 ? 64 : 32], ["v" + to_str(rn), "#" + to_str(idx)]) }
      if u == 0 && imm4 == 3 { return _vop("ins", "v" + to_str(rd) + "." + str(esz[sh]) + "[" + to_str(idx) + "], " + _rn(rn, sh == 3 ? 64 : 32), "vins" + to_str(1 << sh), ["v", rd], ["v" + to_str(rd), (sh == 3 ? "x" : "w") + to_str(rn), "#" + to_str(idx)]) }
      return bad
   }
   if _bit(w, 31) == 0 && _f(w, 28, 19) == 0x3c0 / 2 && _bit(w, 10) == 1 {
      def imm8 = (_f(w, 18, 16) << 5) | _f(w, 9, 5)
      def cmode = _f(w, 15, 12)
      def op = u
      mut nm = op == 1 ? "mvni" : "movi"
      if cmode >= 12 && cmode <= 13 && op == 0 { nm = "movi" }
      if cmode == 15 { nm = "fmov" }
      return _vop(nm, "v" + to_str(rd) + "." + (cmode == 14 ? (q == 1 ? "16b" : "8b") : (q == 1 ? "4s" : "2s")) + ", #" + _hex(imm8), "v" + nm, ["v", rd], ["#" + to_str(imm8), "#" + to_str(cmode), "#" + to_str(op), "#" + to_str(q)])
   }
   if _bit(w, 31) == 0 && _f(w, 28, 23) == 0x1e && _bit(w, 10) == 1 {
      def immh = _f(w, 22, 19)
      def immb = _f(w, 18, 16)
      def opc = _f(w, 15, 11)
      if immh == 0 { return bad }
      mut hb = 0
      while hb < 3 && (immh >> (hb + 1)) != 0 { hb += 1 }
      def esize = 8 << hb
      def immhb = (immh << 3) | immb
      mut nm = ""
      mut amt = 0
      if opc == 0 { nm = u == 0 ? "sshr" : "ushr" amt = 2 * esize - immhb }
      elif opc == 2 { nm = u == 0 ? "ssra" : "usra" amt = 2 * esize - immhb }
      elif opc == 0xa && u == 0 { nm = "shl" amt = immhb - esize }
      elif opc == 0x14 { nm = u == 0 ? "sshll" : "ushll" amt = immhb - esize }
      else { return bad }
      def arr = _arr(hb, q)
      return _vop(nm, "v" + to_str(rd) + "." + arr + ", v" + to_str(rn) + "." + arr + ", #" + to_str(amt), "v" + nm + "_" + arr, ["v", rd], ["v" + to_str(rn), "#" + to_str(amt)])
   }
   if _bit(w, 31) == 0 && _f(w, 28, 24) == 0xe && _f(w, 21, 17) == 0x10 && _f(w, 11, 10) == 2 {
      def size = _f(w, 23, 22)
      def opc = _f(w, 16, 12)
      mut nm = ""
      if opc == 0 { nm = u == 0 ? "rev64" : "rev32" }
      elif opc == 1 && u == 0 { nm = "rev16" }
      elif opc == 5 { nm = u == 0 ? "cnt" : (size == 0 ? "not" : "rbit") }
      elif opc == 0xb { nm = u == 0 ? "abs" : "neg" }
      elif opc == 4 { nm = u == 0 ? "cls" : "clz" }
      elif opc == 8 { nm = u == 0 ? "cmgt0" : "cmge0" }
      elif opc == 9 { nm = u == 0 ? "cmeq0" : "cmle0" }
      elif opc == 0xa && u == 0 { nm = "cmlt0" }
      elif opc == 0x12 { nm = u == 0 ? "xtn" : "sqxtun" }
      elif opc == 0x14 { nm = u == 0 ? "sqxtn" : "uqxtn" }
      else { return bad }
      def arr = _arr(size, q)
      return _vop(nm, "v" + to_str(rd) + "." + arr + ", v" + to_str(rn) + "." + arr, "v" + nm + "_" + arr, ["v", rd], ["v" + to_str(rn)])
   }
   if _bit(w, 31) == 0 && u == 0 && _f(w, 28, 24) == 0xe && _bit(w, 21) == 0 && _bit(w, 15) == 0 && _f(w, 11, 10) == 2 {
      def size = _f(w, 23, 22)
      def opc = _f(w, 14, 12)
      def names = ["", "uzp1", "trn1", "zip1", "", "uzp2", "trn2", "zip2"]
      def nm = str(names[opc])
      if nm.len == 0 { return bad }
      def arr = _arr(size, q)
      return _vop(nm, "v" + to_str(rd) + "." + arr + ", v" + to_str(rn) + "." + arr + ", v" + to_str(rm) + "." + arr, "v" + nm + "_" + arr, ["v", rd], ["v" + to_str(rn), "v" + to_str(rm)])
   }
   if _bit(w, 31) == 0 && _f(w, 29, 24) == 0x2e && _f(w, 23, 22) == 0 && _bit(w, 21) == 0 && _bit(w, 15) == 0 && _bit(w, 10) == 0 {
      def idx = _f(w, 14, 11)
      def arr = q == 1 ? "16b" : "8b"
      return _vop("ext", "v" + to_str(rd) + "." + arr + ", v" + to_str(rn) + "." + arr + ", v" + to_str(rm) + "." + arr + ", #" + to_str(idx), "vext", ["v", rd], ["v" + to_str(rn), "v" + to_str(rm), "#" + to_str(idx)])
   }
   if _bit(w, 31) == 0 && _f(w, 29, 24) == 0xe && _f(w, 23, 22) == 0 && _bit(w, 21) == 0 && _bit(w, 15) == 0 && _f(w, 11, 10) == 0 {
      def len = _f(w, 14, 13) + 1
      def isx = _bit(w, 12) == 1
      def arr = q == 1 ? "16b" : "8b"
      mut args = ["v" + to_str(rm)]
      mut ti = 0
      while ti < len { args = append(args, "v" + to_str((rn + ti) & 31)) ti += 1 }
      if isx { args = append(args, "v" + to_str(rd)) }
      return _vop(isx ? "tbx" : "tbl", "v" + to_str(rd) + "." + arr + ", {v" + to_str(rn) + "." + arr + "}, v" + to_str(rm) + "." + arr, isx ? "vtbx" : "vtbl", ["v", rd], args)
   }
   if _bit(w, 31) == 0 && (_f(w, 29, 23) == 0x18 || _f(w, 29, 23) == 0x19) && (_f(w, 15, 12) == 7 || _f(w, 15, 12) == 10 || _f(w, 15, 12) == 6 || _f(w, 15, 12) == 2) {
      return _ld1(w)
   }
   bad
}

fn _ld1(int w) list {
   def q = _bit(w, 30)
   def load = _bit(w, 22) == 1
   def rt = _f(w, 4, 0)
   def rn = _f(w, 9, 5)
   def post = _f(w, 29, 23) == 0x19
   def opc = _f(w, 15, 12)
   def n = opc == 7 ? 1 : (opc == 10 ? 2 : (opc == 6 ? 3 : 4))
   def size = _f(w, 11, 10)
   def per = q == 1 ? 16 : 8
   def rm = _f(w, 20, 16)
   mut a = ["o", _gp(rn, true), 0]
   mut tx = "[" + _rn(_gp(rn, true), 64) + "]"
   if post {
      if rm == 31 { a = ["post", _gp(rn, true), n * per] tx = "[" + _rn(_gp(rn, true), 64) + "], #" + to_str(n * per) }
      else { return ["unk", ".word " + _hex(w), ["unk", w]] }
   }
   mut regs = ""
   mut i = 0
   while i < n { regs = regs + (i > 0 ? ", " : "") + "v" + to_str((rt + i) & 31) + "." + _arr(size, q) i += 1 }
   [load ? "ld1" : "st1", "{" + regs + "}, " + tx, ["vmemn", load, rt, n, per, a]]
}

;; Decode one word at `addr`: [mnemonic, operand text, semantic form].
fn decode(int w, int addr) list {
   def op0 = _f(w, 28, 25)
   if (op0 >> 1) == 4 { return _dp_imm(w, addr) }
   if (op0 >> 1) == 5 { return _branch_sys(w, addr) }
   if (op0 & 5) == 4 {
      if _f(w, 29, 27) == 1 { return _ldst(w, addr) }
      if _f(w, 29, 27) == 5 || (_f(w, 29, 27) == 3 && _f(w, 25, 24) == 0) { return _ldst_pair_lit(w, addr) }
      return _ldst(w, addr)
   }
   if (op0 & 7) == 5 { return _dp_reg(w, addr) }
   if (op0 & 7) == 7 { return _fpsimd(w, addr) }
   ["unk", ".word " + _hex(w), ["unk", w]]
}

;; Rows in the shared decoder format: [addr, mnemonic, operands, size, hex bytes].
fn rows(any data, int base) list {
   mut out = []
   mut i = 0
   while i + 4 <= data.len {
      def w = word_at(data, i)
      def d = decode(w, base + i)
      def hx = str.to_hex(w, 8)
      out = append(out, [base + i, str(d[0]), str(d[1]), 4, hx])
      i += 4
   }
   out
}

;; Registers a semantic form reads and writes (general registers 0..30 only), for arity inference.
fn _src_regs(list src) list {
   def k = str(src[0])
   if k == "i" { return [] }
   if k == "sv" { return [int(src[1]), int(src[3])] }
   [int(src[1])]
}

fn _addr_regs(list a) list {
   def k = str(a[0])
   if k == "lit" { return [] }
   if k == "r" { return [int(a[1]), int(a[2])] }
   [int(a[1])]
}

fn reads_writes(list sem) list {
   def k = str(sem[0])
   if k == "pred" {
      ;; a conditional data instruction reads its sources but never definitely writes
      def prw = reads_writes(sem[2])
      return [prw[0], []]
   }
   if k == "ldm" {
      mut lr = []
      mut i = 0
      while i < 16 {
         if (int(sem[3]) & (1 << i)) != 0 && i != 15 { lr = append(lr, arm.regid(i)) }
         i += 1
      }
      if bool(sem[1]) { return [[int(sem[2])], lr] }
      return [append(lr, int(sem[2])), []]
   }
   if k == "alu" {
      mut r = _src_regs(sem[4])
      r = append(r, int(sem[3]))
      return [r, [int(sem[2])]]
   }
   if k == "rrx" || k == "shc" { return [[int(sem[2])], [int(sem[1])]] }
   if k == "mull" { return [[int(sem[4]), int(sem[5])], [int(sem[2]), int(sem[3])]] }
   if k == "mulh32" { return [[int(sem[2]), int(sem[3])], [int(sem[1])]] }
   if k == "movz" || k == "adr" || k == "mrs" { return [[], [int(sem[1])]] }
   if k == "movk" { return [[int(sem[1])], [int(sem[1])]] }
   if k == "bfm" { return [[int(sem[3]), int(sem[2])], [int(sem[2])]] }
   if k == "extr" { return [[int(sem[2]), int(sem[3])], [int(sem[1])]] }
   if k == "shv" || k == "div" && false { return [[int(sem[3]), int(sem[4])], [int(sem[2])]] }
   if k == "div" { return [[int(sem[3]), int(sem[4])], [int(sem[2])]] }
   if k == "madd" { return [[int(sem[3]), int(sem[4]), int(sem[5])], [int(sem[2])]] }
   if k == "maddl" { return [[int(sem[4]), int(sem[5]), int(sem[6])], [int(sem[3])]] }
   if k == "mulh" { return [[int(sem[3]), int(sem[4])], [int(sem[2])]] }
   if k == "csel" { return [[int(sem[3]), int(sem[4])], [int(sem[2])]] }
   if k == "ccmp" { return [append(_src_regs(sem[3]), int(sem[2])), []] }
   if k == "rev" { return [[int(sem[3])], [int(sem[2])]] }
   if k == "bcmp" { return [[int(sem[2]), int(sem[3])], []] }
   if k == "rem" { return [[int(sem[3]), int(sem[4])], [int(sem[2])]] }
   if k == "setcc" { return [append(_src_regs(sem[4]), int(sem[3])), [int(sem[2])]] }
   if k == "shi" { return [[int(sem[3])], [int(sem[2])]] }
   if k == "amo" { return [[int(sem[3]), int(sem[4])], [int(sem[2])]] }
   if k == "mem" {
      def a = sem[5]
      if bool(sem[1]) { return [_addr_regs(a), [int(sem[2])]] }
      return [append(_addr_regs(a), int(sem[2])), []]
   }
   if k == "pair" {
      def a = sem[6]
      if bool(sem[1]) { return [_addr_regs(a), [int(sem[2]), int(sem[3])]] }
      return [append(append(_addr_regs(a), int(sem[2])), int(sem[3])), []]
   }
   if k == "stx" { return [append(_addr_regs(sem[4]), int(sem[2])), [int(sem[1])]] }
   if k == "vop" {
      mut rr = []
      def args = sem[3]
      mut ai = 0
      while ai < args.len {
         def at = str(args[ai])
         if load8(at, 0) == 120 || load8(at, 0) == 119 { rr = append(rr, str.parse_int(str._substr(at, 1, at.len), 10)) }
         ai += 1
      }
      def dst = sem[2]
      return [rr, str(dst[0]) == "x" ? [int(dst[1])] : []]
   }
   if k == "vmem" { return [_addr_regs(sem[4]), []] }
   if k == "vpair" { return [_addr_regs(sem[5]), []] }
   if k == "vmemn" { return [_addr_regs(sem[5]), []] }
   if k == "cb" || k == "tb" { return [[int(sem[2])], []] }
   if k == "br" || k == "blr" { return [[int(sem[1])], []] }
   [[], []]
}

;; Number of leading argument registers (x0..x7) a function reads before writing them.
fn _arg_bit(int r) int { r >= 0 && r < 8 ? (1 << r) : 0 }

fn arity(list rows, int kind) int {
   "Argument registers (0..7) read before any write on some path from the entry: a small forward dataflow over the rows' control flow."
   def n = rows.len < 256 ? rows.len : 256
   mut index = dict()
   mut sems = []
   mut i = 0
   while i < n {
      def r = rows[i]
      index = index.set(to_str(int(r[0])), i)
      def w = str.parse_int(str(r[4]), 16)
      def d = kind == 1 ? rv.decode(w, int(r[0])) : (kind == 2 ? arm.decode(w, int(r[0])) : decode(w, int(r[0])))
      sems = sems.append(d[2])
      i += 1
   }
   mut used = -1
   mut seen = dict()
   mut work = [[0, 0]]
   mut steps = 0
   while work.len > 0 && steps < 2000 {
      steps += 1
      def top = work[work.len - 1]
      work = work.slice(0, work.len - 1)
      mut at = int(top[0])
      mut mask = int(top[1])
      while at >= 0 && at < n {
         def key = to_str(at) + ":" + to_str(mask)
         if seen.get(key, false) { break }
         seen = seen.set(key, true)
         def sem = sems[at]
         def k = str(sem[0])
         def rw = reads_writes(sem)
         mut q = 0
         while q < rw[0].len {
            def rr = int(rw[0][q])
            if rr >= 0 && rr < 8 && (mask & _arg_bit(rr)) == 0 && rr > used { used = rr }
            q += 1
         }
         if k == "bl" || k == "blr" || k == "br" || k == "ret" || k == "trap" || k == "ldrpc" { break }
         if k == "ldm" && bool(sem[1]) && (int(sem[3]) & 0x8000) != 0 { break }
         q = 0
         while q < rw[1].len { mask = mask | _arg_bit(int(rw[1][q])) q += 1 }
         mut tgt = -1
         if k == "b" { tgt = int(sem[1]) }
         elif k == "bcond" { tgt = int(sem[2]) }
         elif k == "cb" || k == "tb" || k == "bcmp" { tgt = int(sem[4]) }
         if tgt >= 0 {
            def ti = index.get(to_str(tgt), -1)
            if k == "b" {
               if ti < 0 { break }
               at = ti
               continue
            }
            if ti >= 0 { work = work.append([ti, mask]) }
         }
         at += 1
      }
   }
   used + 1
}
