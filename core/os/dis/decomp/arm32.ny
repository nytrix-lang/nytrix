;; Keywords: arm32 armv7 a32 decoder disassembler lift front-end
;; ARM (A32, ARMv7-A) front-end. Like a64.ny and rv64.ny it decodes one word into the shared semantic forms,
;; so ir.ny lifts it with the same code (32-bit forms: bits = 32). Thumb is not decoded.
;; Register ids: r0-r3 are argument slots 0-3, r4-r10 map to the callee-saved ids 19-25, r11 (fp) to 29,
;; r12 (ip) to 8, lr to 30, sp to 32; pc never appears as a value (pc-relative reads become constants).
;; Extra forms: ["ldm", load?, base, mask, mode(ia ib da db), writeback?], ["pred", cond, inner] for a
;; conditionally executed data instruction, ["pret", cond] for a conditional return.
module core.os.dis.decomp.arm32(decode, rows, regid)
use core
use core.str as str

fn _f(int w, int hi, int lo) int { (w >> lo) & ((1 << (hi - lo + 1)) - 1) }

fn _bit(int w, int n) int { (w >> n) & 1 }

fn _sx(int v, int bits) int { (v & (1 << (bits - 1))) != 0 ? v - (1 << bits) : v }

fn _hex(int n) str { n < 0 ? "-0x" + str.to_hex(0 - n, 0) : "0x" + str.to_hex(n, 0) }

;; ARM register number to the shared register id
fn _id(int r) int {
   if r <= 3 { return r }
   if r >= 4 && r <= 10 { return r + 15 }
   if r == 11 { return 29 }
   if r == 12 { return 8 }
   if r == 13 { return 32 }
   if r == 14 { return 30 }
   -1
}

fn regid(int r) int { _id(r) }

fn _name(int r) str {
   def t = ["r0", "r1", "r2", "r3", "r4", "r5", "r6", "r7", "r8", "r9", "r10", "fp", "ip", "sp", "lr", "pc"]
   str(t[r & 15])
}

fn _cc(int c) str {
   def t = ["eq", "ne", "cs", "cc", "mi", "pl", "vs", "vc", "hi", "ls", "ge", "lt", "gt", "le", "", "nv"]
   str(t[c & 15])
}

fn _ror32(int v, int n) int {
   if n == 0 { return v }
   ((v >> n) | (v << (32 - n))) & 0xffffffff
}

fn _unk(int w) list { ["unk", ".word " + _hex(w), ["unk", w]] }

;; wrap a data-path form so it runs only when the condition holds
fn _guard(int c, list d) list {
   if c == 14 { return d }
   [str(d[0]) + _cc(c), str(d[1]), ["pred", c, d[2]]]
}

fn _src_text(int w) str {
   def rm = _name(_f(w, 3, 0))
   def ty = _f(w, 6, 5)
   def amt = _f(w, 11, 7)
   if ty == 0 && amt == 0 { return rm }
   def tn = ty == 0 ? "lsl" : (ty == 1 ? "lsr" : (ty == 2 ? "asr" : "ror"))
   rm + ", " + tn + " #" + to_str(amt)
}

;; operand 2 as a shared source form, or [] when it needs machinery the forms lack
fn _op2(int w) list {
   if _bit(w, 25) == 1 {
      def v = _ror32(_f(w, 7, 0), _f(w, 11, 8) * 2)
      return ["i", v]
   }
   if _bit(w, 4) == 1 {
      if _bit(w, 7) == 1 { return [] }
      return ["sv", _id(_f(w, 3, 0)), _f(w, 6, 5), _id(_f(w, 11, 8))]
   }
   def ty = _f(w, 6, 5)
   mut amt = _f(w, 11, 7)
   if amt == 0 && ty == 3 { return [] }
   if amt == 0 && (ty == 1 || ty == 2) { amt = 32 }
   ["s", _id(_f(w, 3, 0)), ty, amt]
}

fn _op2_text(int w) str {
   if _bit(w, 25) == 1 { return "#" + to_str(_ror32(_f(w, 7, 0), _f(w, 11, 8) * 2)) }
   if _bit(w, 4) == 1 {
      def ty = _f(w, 6, 5)
      return _name(_f(w, 3, 0)) + ", " + (ty == 0 ? "lsl" : (ty == 1 ? "lsr" : (ty == 2 ? "asr" : "ror"))) + " " + _name(_f(w, 11, 8))
   }
   _src_text(w)
}

fn _dp(int w, int addr) list {
   def op = _f(w, 24, 21)
   def s = _bit(w, 20) == 1
   def rn = _f(w, 19, 16)
   def rd = _f(w, 15, 12)
   def mn = str(["and", "eor", "sub", "rsb", "add", "adc", "sbc", "rsc", "tst", "teq", "cmp", "cmn", "orr", "mov", "bic", "mvn"][op])
   def test = op >= 8 && op <= 11
   if test && !s { return _unk(w) }
   ;; shifts by register: mov rd, rm, <shift> rs
   if op == 13 && _bit(w, 25) == 0 && _bit(w, 4) == 1 && _bit(w, 7) == 0 {
      def ty = _f(w, 6, 5)
      def sn = ty == 0 ? "lsl" : (ty == 1 ? "lsr" : (ty == 2 ? "asr" : "ror"))
      if rd == 15 { return _unk(w) }
      return [sn + (s ? "s" : ""), _name(rd) + ", " + _name(_f(w, 3, 0)) + ", " + _name(_f(w, 11, 8)), ["shv", sn, _id(rd), _id(_f(w, 3, 0)), _id(_f(w, 11, 8)), 32]]
   }
   ;; rrx and carry-producing immediate shifts (the 64-bit shift/halve idiom around umull)
   if op == 13 && _bit(w, 25) == 0 && _bit(w, 4) == 0 && rd != 15 && _f(w, 3, 0) != 15 {
      def sty = _f(w, 6, 5)
      def samt = _f(w, 11, 7)
      def sname = sty == 0 ? "lsl" : (sty == 1 ? "lsr" : (sty == 2 ? "asr" : "ror"))
      if sty == 3 && samt == 0 && !s { return ["rrx", _name(rd) + ", " + _name(_f(w, 3, 0)), ["rrx", _id(rd), _id(_f(w, 3, 0))]] }
      if s && samt != 0 && sty != 3 { return [sname + "s", _name(rd) + ", " + _name(_f(w, 3, 0)) + ", #" + to_str(samt), ["shc", _id(rd), _id(_f(w, 3, 0)), sty, samt]] }
   }
   def src = _op2(w)
   if src.len == 0 { return _unk(w) }
   ;; pc as a base: adr
   if rn == 15 && (op == 4 || op == 2) && str(src[0]) == "i" && !s {
      def base = addr + 8
      def tgt = op == 4 ? base + int(src[1]) : base - int(src[1])
      return ["adr", _name(rd) + ", " + _hex(tgt), ["adr", _id(rd), tgt & 0xffffffff]]
   }
   if rn == 15 && op != 13 && op != 15 { return _unk(w) }
   if rd == 15 && !test {
      ;; mov pc, rm is an indirect jump (or a return through lr)
      if op == 13 && str(src[0]) == "s" && int(src[2]) == 0 && int(src[3]) == 0 {
         def rm = int(src[1])
         if rm == 14 { return ["ret", "", ["ret", 30]] }
         return ["br", _name(rm), ["br", _id(rm)]]
      }
      return _unk(w)
   }
   def txt = (test ? "" : _name(rd) + ", ") + ((op == 13 || op == 15) ? "" : _name(rn) + ", ") + _op2_text(w)
   def sfx = (s && !test) ? "s" : ""
   ;; stack-pointer arithmetic stays 64-bit so frame addresses keep their base-plus-offset shape
   def spmath = (rd == 13 || (rn == 13 && op != 13)) || (op == 13 && str(src[0]) == "s" && int(src[1]) == 32)
   def wbits = spmath ? 64 : 32
   if op == 13 || op == 15 {
      def aop = op == 13 ? "orr" : "orn"
      return [mn + sfx, txt, ["alu", aop, _id(rd), 31, src, wbits, s]]
   }
   def nrn = _id(rn)
   if test {
      def tops = ["and", "eor", "sub", "add"]
      def top = op == 8 ? "and" : (op == 9 ? "eor" : (op == 10 ? "sub" : "add"))
      return [mn, txt, ["alu", top, 31, nrn, src, 32, true]]
   }
   def amap = ["and", "eor", "sub", "rsub", "add", "adc", "sbc", "rsc", "", "", "", "", "orr", "", "bic", ""]
   def aop = str(amap[op])
   if aop == "rsc" || ((aop == "adc" || aop == "sbc") && s) { return _unk(w) }
   [mn + sfx, txt, ["alu", aop, _id(rd), nrn, src, wbits, s]]
}

fn _mem_text(int rt, int rn, str inside) str { _name(rt) + ", [" + _name(rn) + inside + "]" }

fn _ldst(int w, int addr) list {
   def load = _bit(w, 20) == 1
   def byte = _bit(w, 22) == 1
   def p = _bit(w, 24) == 1
   def u = _bit(w, 23) == 1
   def wb = _bit(w, 21) == 1
   def rn = _f(w, 19, 16)
   def rt = _f(w, 15, 12)
   def size = byte ? 1 : 4
   def mn = (load ? "ldr" : "str") + (byte ? "b" : "")
   if _bit(w, 25) == 0 {
      def imm = _f(w, 11, 0)
      def off = u ? imm : 0 - imm
      if rn == 15 && p && !wb {
         def lit = (addr + 8 + off) & 0xffffffff
         return [mn, _name(rt) + ", " + _hex(lit), ["mem", load, _id(rt), size, 0, ["lit", lit]]]
      }
      if rt == 15 && load && !byte && rn != 15 && p && !wb { return [mn, _mem_text(rt, rn, ", #" + to_str(off)), ["ldrpc", ["o", _id(rn), off]]] }
      if rn == 15 || rt == 15 { return _unk(w) }
      def a = (p && !wb) ? ["o", _id(rn), off] : (p ? ["pre", _id(rn), off] : ["post", _id(rn), off])
      return [mn, _mem_text(rt, rn, ", #" + to_str(off)), ["mem", load, _id(rt), size, 0, a]]
   }
   if _bit(w, 4) == 1 || !u || rn == 15 || !p || wb { return _unk(w) }
   def ty = _f(w, 6, 5)
   def amt = _f(w, 11, 7)
   if ty != 0 { return _unk(w) }
   def rm = _f(w, 3, 0)
   if rm == 15 { return _unk(w) }
   if rt == 15 && load && !byte { return [mn, _mem_text(rt, rn, ", " + _name(rm) + (amt == 0 ? "" : ", lsl #" + to_str(amt))), ["ldrpc", ["r", _id(rn), _id(rm), 3, amt]]] }
   if rt == 15 { return _unk(w) }
   [mn, _mem_text(rt, rn, ", " + _name(rm) + (amt == 0 ? "" : ", lsl #" + to_str(amt))), ["mem", load, _id(rt), size, 0, ["r", _id(rn), _id(rm), 3, amt]]]
}

;; halfword, signed byte and doubleword transfers
fn _ldsh(int w, int addr) list {
   def p = _bit(w, 24) == 1
   def u = _bit(w, 23) == 1
   def imm = _bit(w, 22) == 1
   def wb = _bit(w, 21) == 1
   def load = _bit(w, 20) == 1
   def rn = _f(w, 19, 16)
   def rt = _f(w, 15, 12)
   def sh = _f(w, 6, 5)
   if rn == 15 || rt == 15 { return _unk(w) }
   if !imm && _f(w, 11, 8) != 0 { return _unk(w) }
   def raw = imm ? ((_f(w, 11, 8) << 4) | _f(w, 3, 0)) : 0
   def off = u ? raw : 0 - raw
   if !imm && (!u || !p || wb) { return _unk(w) }
   def a = !imm ? ["r", _id(rn), _id(_f(w, 3, 0)), 3, 0] : ((p && !wb) ? ["o", _id(rn), off] : (p ? ["pre", _id(rn), off] : ["post", _id(rn), off]))
   if sh == 1 {
      return [load ? "ldrh" : "strh", _mem_text(rt, rn, ", #" + to_str(off)), ["mem", load, _id(rt), 2, 0, a]]
   }
   if load && sh == 2 { return ["ldrsb", _mem_text(rt, rn, ", #" + to_str(off)), ["mem", true, _id(rt), 1, 1, a]] }
   if load && sh == 3 { return ["ldrsh", _mem_text(rt, rn, ", #" + to_str(off)), ["mem", true, _id(rt), 2, 1, a]] }
   if !load && sh == 2 || sh == 3 {
      ;; ldrd / strd
      if rt == 14 || (rt & 1) == 1 { return _unk(w) }
      def isld = sh == 2
      return [isld ? "ldrd" : "strd", _mem_text(rt, rn, ", #" + to_str(off)), ["pair", isld, _id(rt), _id(rt + 1), 4, 0, a]]
   }
   _unk(w)
}

fn _ldm(int w) list {
   def load = _bit(w, 20) == 1
   def p = _bit(w, 24)
   def u = _bit(w, 23)
   def s = _bit(w, 22)
   def wb = _bit(w, 21) == 1
   def rn = _f(w, 19, 16)
   def mask = _f(w, 15, 0)
   if s == 1 || rn == 15 || mask == 0 { return _unk(w) }
   if (mask & 0x2000) != 0 && !load { return _unk(w) }
   def mode = u == 1 ? (p == 1 ? "ib" : "ia") : (p == 1 ? "db" : "da")
   mut regs = ""
   mut i = 0
   while i < 16 {
      if (mask & (1 << i)) != 0 { regs = regs + (regs.len > 0 ? ", " : "") + _name(i) }
      i += 1
   }
   def pushpop = rn == 13 && wb
   def mn = pushpop ? (load && mode == "ia" ? "pop" : (!load && mode == "db" ? "push" : (load ? "ldm" : "stm") + mode)) : (load ? "ldm" : "stm") + mode
   [mn, (pushpop && (mn == "pop" || mn == "push") ? "" : _name(rn) + (wb ? "!, " : ", ")) + "{" + regs + "}", ["ldm", load, _id(rn), mask, mode, wb]]
}

fn decode(int w, int addr) list {
   def c = _f(w, 31, 28)
   if c == 15 { return _unk(w) }
   def ty = _f(w, 27, 25)
   if w == 0xe320f000 || (w & 0x0fffffff) == 0x0320f000 { return ["nop", "", ["nop"]] }
   if (w & 0x0ff000f0) == 0x07f000f0 { return ["udf", "", ["trap"]] }
   if (w & 0x0ff000f0) == 0x01200070 { return ["bkpt", "", ["trap"]] }
   if (w & 0x0fff0ff0) == 0x016f0f10 {
      def rd = _f(w, 15, 12)
      return _guard(c, ["clz", _name(rd) + ", " + _name(_f(w, 3, 0)), ["rev", "clz", _id(rd), _id(_f(w, 3, 0)), 32]])
   }
   ;; branches and exchanges
   if (w & 0x0ffffff0) == 0x012fff10 {
      def rm = _f(w, 3, 0)
      if rm == 14 {
         if c == 14 { return ["ret", "", ["ret", 30]] }
         return ["bx" + _cc(c), "lr", ["pret", c]]
      }
      if c != 14 { return _unk(w) }
      return ["bx", _name(rm), ["br", _id(rm)]]
   }
   if (w & 0x0ffffff0) == 0x012fff30 {
      if c != 14 { return _unk(w) }
      return ["blx", _name(_f(w, 3, 0)), ["blr", _id(_f(w, 3, 0))]]
   }
   if ty == 5 {
      def off = _sx(_f(w, 23, 0), 24) << 2
      def t = (addr + 8 + off) & 0xffffffff
      def link = _bit(w, 24) == 1
      if link { return c == 14 ? ["bl", _hex(t), ["bl", t]] : _unk(w) }
      if c == 14 { return ["b", _hex(t), ["b", t]] }
      return ["b" + _cc(c), _hex(t), ["bcond", c, t]]
   }
   if ty == 7 && _bit(w, 24) == 1 { return _guard(c, ["svc", "#" + _hex(_f(w, 23, 0)), ["svc", _f(w, 23, 0)]]) }
   if ty == 4 { return _guard(c, _ldm(w)) }
   if ty == 2 || (ty == 3 && _bit(w, 4) == 0) { return _guard(c, _ldst(w, addr)) }
   if ty == 3 {
      ;; media instructions
      def rd = _f(w, 15, 12)
      if (w & 0x0fff03f0) == 0x06ef0070 || (w & 0x0fff03f0) == 0x06ff0070 || (w & 0x0fff03f0) == 0x06af0070 || (w & 0x0fff03f0) == 0x06bf0070 {
         def rot = _f(w, 11, 10) * 8
         if rot != 0 { return _unk(w) }
         def kind = (w & 0x00f00000) == 0x00e00000 || (w & 0x00f00000) == 0x00f00000 ? "u" : "s"
         def half = (w & 0x00100000) != 0
         def nm = (kind == "u" ? "uxt" : "sxt") + (half ? "h" : "b")
         return _guard(c, [nm, _name(rd) + ", " + _name(_f(w, 3, 0)), ["bfm", kind, _id(rd), _id(_f(w, 3, 0)), 0, half ? 15 : 7, 32]])
      }
      if (w & 0x0fe00070) == 0x07e00050 || (w & 0x0fe00070) == 0x07a00050 {
         def lsb = _f(w, 11, 7)
         def wd = _f(w, 24, 20) + 1
         def kind = _bit(w, 22) == 1 ? "u" : "s"
         return _guard(c, [kind == "u" ? "ubfx" : "sbfx", _name(rd) + ", " + _name(_f(w, 3, 0)), ["bfm", kind, _id(rd), _id(_f(w, 3, 0)), lsb, lsb + wd - 1, 32]])
      }
      if (w & 0x0ff0f0f0) == 0x0750f010 {
         return _guard(c, ["smmul", "", ["mulh32", _id(_f(w, 19, 16)), _id(_f(w, 3, 0)), _id(_f(w, 11, 8))]])
      }
      if (w & 0x0fff0ff0) == 0x06ff0f30 { return _guard(c, ["rbit", _name(rd) + ", " + _name(_f(w, 3, 0)), ["rev", "rbit", _id(rd), _id(_f(w, 3, 0)), 32]]) }
      if (w & 0x0fff0ff0) == 0x06bf0f30 { return _guard(c, ["rev", _name(rd) + ", " + _name(_f(w, 3, 0)), ["rev", "rev", _id(rd), _id(_f(w, 3, 0)), 32]]) }
      if (w & 0x0ff0f0f0) == 0x0710f010 {
         return _guard(c, ["sdiv", "", ["div", true, _id(_f(w, 19, 16)), _id(_f(w, 3, 0)), _id(_f(w, 11, 8)), 32]])
      }
      if (w & 0x0ff0f0f0) == 0x0730f010 {
         return _guard(c, ["udiv", "", ["div", false, _id(_f(w, 19, 16)), _id(_f(w, 3, 0)), _id(_f(w, 11, 8)), 32]])
      }
      return _unk(w)
   }
   if ty == 0 || ty == 1 {
      if ty == 0 && (w & 0x0ff000f0) == 0x00600090 {
         def rd = _f(w, 19, 16)
         return _guard(c, ["mls", _name(rd) + ", " + _name(_f(w, 3, 0)) + ", " + _name(_f(w, 11, 8)) + ", " + _name(_f(w, 15, 12)), ["madd", true, _id(rd), _id(_f(w, 3, 0)), _id(_f(w, 11, 8)), _id(_f(w, 15, 12)), 32]])
      }
      if ty == 0 && (w & 0x0fa000f0) == 0x00800090 && _bit(w, 21) == 0 && _bit(w, 20) == 0 {
         def sg = _bit(w, 22) == 1
         return _guard(c, [sg ? "smull" : "umull", _name(_f(w, 15, 12)) + ", " + _name(_f(w, 19, 16)) + ", " + _name(_f(w, 3, 0)) + ", " + _name(_f(w, 11, 8)), ["mull", sg, _id(_f(w, 15, 12)), _id(_f(w, 19, 16)), _id(_f(w, 3, 0)), _id(_f(w, 11, 8))]])
      }
      if ty == 0 && (w & 0x0fa000f0) == 0x00800090 { return _unk(w) }
      if ty == 0 && (w & 0x0fc000f0) == 0x00000090 {
         def rd = _f(w, 19, 16)
         def ra = _f(w, 15, 12)
         def rs = _f(w, 11, 8)
         def rm = _f(w, 3, 0)
         def acc = _bit(w, 21) == 1
         if _bit(w, 20) == 1 { return _unk(w) }
         return _guard(c, [acc ? "mla" : "mul", _name(rd) + ", " + _name(rm) + ", " + _name(rs), ["madd", false, _id(rd), _id(rm), _id(rs), acc ? _id(ra) : 31, 32]])
      }
      if ty == 0 && (w & 0x90) == 0x90 && _f(w, 6, 5) != 0 { return _guard(c, _ldsh(w, addr)) }
      if ty == 0 && (w & 0x90) == 0x90 { return _unk(w) }
      if ty == 1 && (w & 0x0ff00000) == 0x03000000 {
         def v = (_f(w, 19, 16) << 12) | _f(w, 11, 0)
         return _guard(c, ["movw", _name(_f(w, 15, 12)) + ", #" + _hex(v), ["movz", _id(_f(w, 15, 12)), v, 32]])
      }
      if ty == 1 && (w & 0x0ff00000) == 0x03400000 {
         def v = (_f(w, 19, 16) << 12) | _f(w, 11, 0)
         return _guard(c, ["movt", _name(_f(w, 15, 12)) + ", #" + _hex(v), ["movk", _id(_f(w, 15, 12)), v, 16, 32]])
      }
      return _guard(c, _dp(w, addr))
   }
   _unk(w)
}

fn rows(any data, int base) list {
   mut out = []
   mut i = 0
   while i + 4 <= data.len {
      def w = load8(data, i) | (load8(data, i + 1) << 8) | (load8(data, i + 2) << 16) | (load8(data, i + 3) << 24)
      def d = decode(w, base + i)
      mut row = [base + i, str(d[0]), str(d[1]), 4, str.to_hex(w, 8)]
      def sem = d[2]
      ;; a literal-pool load inside the decoded bytes carries its value, so the lifter folds it to a constant
      if str(sem[0]) == "pred" { sem = sem[2] }
      if str(sem[0]) == "mem" && bool(sem[1]) && int(sem[3]) == 4 && str(sem[5][0]) == "lit" {
         def at = int(sem[5][1]) - base
         if at >= 0 && at + 4 <= data.len {
            row = append(row, load8(data, at) | (load8(data, at + 1) << 8) | (load8(data, at + 2) << 16) | (load8(data, at + 3) << 24))
         }
      }
      out = append(out, row)
      i += 4
   }
   out
}
