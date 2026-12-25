;; Keywords: riscv rv64 decoder disassembler lift front-end
;; RISC-V (RV64IMAFDC) front-end. Compressed instructions are expanded to their 32-bit equivalents, then decoded
;; into the same semantic forms the AArch64 front-end produces (see a64.ny), so one lifter serves both.
;; Extra forms used here: ["bcmp", cond, rs1, rs2, target], ["rem", signed?, rd, rn, rm, bits, sx32?],
;; ["setcc", cond, rd, rn, src], ["shi", op, rd, rn, amount, bits, sx32?], ["amo", op, rd, base, rs2, size];
;; "alu"/"madd"/"div"/"shv" carry a trailing sx32? flag (W-form results are sign-extended to 64 bits).
;; Register ids (shared with a64): 0..7 = a0..a7, 8..16 temporaries, 18..28 s1..s11, 29 s0/fp, 30 ra, 31 zero, 32 sp.
module core.os.dis.decomp.rv64(decode, rows, size_at)
use core
use core.str as str

fn _f(int w, int hi, int lo) int { (w >> lo) & ((1 << (hi - lo + 1)) - 1) }

fn _bit(int w, int n) int { (w >> n) & 1 }

fn _sx(int v, int bits) int { (v & (1 << (bits - 1))) != 0 ? v - (1 << bits) : v }

fn _hex(int n) str { n < 0 ? "-0x" + str.to_hex(0 - n, 0) : "0x" + str.to_hex(n, 0) }

;; raw x-register number to the shared register id
fn _id(int x) int {
   if x == 0 { return 31 }
   if x == 1 { return 30 }
   if x == 2 { return 32 }
   if x == 3 { return 8 }
   if x == 4 { return 9 }
   if x >= 5 && x <= 7 { return x + 5 }
   if x == 8 { return 29 }
   if x == 9 { return 18 }
   if x >= 10 && x <= 17 { return x - 10 }
   if x >= 18 && x <= 27 { return x + 1 }
   x - 15
}

fn _abi(int x) str {
   def t = ["zero", "ra", "sp", "gp", "tp", "t0", "t1", "t2", "s0", "s1", "a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "s2", "s3", "s4", "s5", "s6", "s7", "s8", "s9", "s10", "s11", "t3", "t4", "t5", "t6"]
   str(t[x & 31])
}

fn _fabi(int x) str {
   def t = ["ft0", "ft1", "ft2", "ft3", "ft4", "ft5", "ft6", "ft7", "fs0", "fs1", "fa0", "fa1", "fa2", "fa3", "fa4", "fa5", "fa6", "fa7", "fs2", "fs3", "fs4", "fs5", "fs6", "fs7", "fs8", "fs9", "fs10", "fs11", "ft8", "ft9", "ft10", "ft11"]
   str(t[x & 31])
}

fn size_at(any data, int off) int {
   (load8(data, off) & 3) == 3 ? 4 : 2
}

;; ---------------------------------------------------------------- compressed expansion
fn _r_(int op, int f3, int f7, int rd, int rs1, int rs2) int { op | (rd << 7) | (f3 << 12) | (rs1 << 15) | (rs2 << 20) | (f7 << 25) }

fn _i_(int op, int f3, int rd, int rs1, int imm) int { op | (rd << 7) | (f3 << 12) | (rs1 << 15) | ((imm & 0xfff) << 20) }

fn _s_(int op, int f3, int rs1, int rs2, int imm) int { op | ((imm & 31) << 7) | (f3 << 12) | (rs1 << 15) | (rs2 << 20) | (((imm >> 5) & 127) << 25) }

fn _b_(int f3, int rs1, int rs2, int imm) int {
   0x63 | (((imm >> 11) & 1) << 7) | (((imm >> 1) & 15) << 8) | (f3 << 12) | (rs1 << 15) | (rs2 << 20) | (((imm >> 5) & 63) << 25) | (((imm >> 12) & 1) << 31)
}

fn _j_(int rd, int imm) int {
   0x6f | (rd << 7) | (((imm >> 12) & 255) << 12) | (((imm >> 11) & 1) << 20) | (((imm >> 1) & 1023) << 21) | (((imm >> 20) & 1) << 31)
}

fn _expand(int h) int {
   def q = h & 3
   def f3 = _f(h, 15, 13)
   def rdp = 8 + _f(h, 4, 2)
   def rs1p = 8 + _f(h, 9, 7)
   def rd = _f(h, 11, 7)
   def rs2 = _f(h, 6, 2)
   if q == 0 {
      if f3 == 0 {
         def imm = (_f(h, 10, 7) << 6) | (_f(h, 12, 11) << 4) | (_bit(h, 5) << 3) | (_bit(h, 6) << 2)
         if imm == 0 { return 0 }
         return _i_(0x13, 0, rdp, 2, imm)
      }
      def lw = (_bit(h, 5) << 6) | (_f(h, 12, 10) << 3) | (_bit(h, 6) << 2)
      def ld = (_f(h, 6, 5) << 6) | (_f(h, 12, 10) << 3)
      if f3 == 1 { return _i_(0x07, 3, rdp, rs1p, ld) }
      if f3 == 2 { return _i_(0x03, 2, rdp, rs1p, lw) }
      if f3 == 3 { return _i_(0x03, 3, rdp, rs1p, ld) }
      if f3 == 5 { return _s_(0x27, 3, rs1p, rdp, ld) }
      if f3 == 6 { return _s_(0x23, 2, rs1p, rdp, lw) }
      if f3 == 7 { return _s_(0x23, 3, rs1p, rdp, ld) }
      return 0
   }
   if q == 1 {
      def imm6 = _sx((_bit(h, 12) << 5) | rs2, 6)
      if f3 == 0 { return _i_(0x13, 0, rd, rd, imm6) }
      if f3 == 1 { return rd == 0 ? 0 : _i_(0x1b, 0, rd, rd, imm6) }
      if f3 == 2 { return _i_(0x13, 0, rd, 0, imm6) }
      if f3 == 3 {
         if rd == 2 {
            def imm = _sx((_bit(h, 12) << 9) | (_f(h, 4, 3) << 7) | (_bit(h, 5) << 6) | (_bit(h, 2) << 5) | (_bit(h, 6) << 4), 10)
            if imm == 0 { return 0 }
            return _i_(0x13, 0, 2, 2, imm)
         }
         def u = _sx((_bit(h, 12) << 17) | (rs2 << 12), 18)
         if u == 0 { return 0 }
         return 0x37 | (rd << 7) | ((u >> 12) << 12 & 0xfffff000)
      }
      if f3 == 4 {
         def sub = _f(h, 11, 10)
         def sh = (_bit(h, 12) << 5) | rs2
         if sub == 0 { return _i_(0x13, 5, rs1p, rs1p, sh) }
         if sub == 1 { return _i_(0x13, 5, rs1p, rs1p, sh | 0x400) }
         if sub == 2 { return _i_(0x13, 7, rs1p, rs1p, imm6) }
         def r2 = rdp
         def sel = _f(h, 6, 5)
         if _bit(h, 12) == 0 {
            if sel == 0 { return _r_(0x33, 0, 0x20, rs1p, rs1p, r2) }
            if sel == 1 { return _r_(0x33, 4, 0, rs1p, rs1p, r2) }
            if sel == 2 { return _r_(0x33, 6, 0, rs1p, rs1p, r2) }
            return _r_(0x33, 7, 0, rs1p, rs1p, r2)
         }
         if sel == 0 { return _r_(0x3b, 0, 0x20, rs1p, rs1p, r2) }
         if sel == 1 { return _r_(0x3b, 0, 0, rs1p, rs1p, r2) }
         return 0
      }
      if f3 == 5 {
         def imm = _sx((_bit(h, 12) << 11) | (_bit(h, 8) << 10) | (_f(h, 10, 9) << 8) | (_bit(h, 6) << 7) | (_bit(h, 7) << 6) | (_bit(h, 2) << 5) | (_bit(h, 11) << 4) | (_f(h, 5, 3) << 1), 12)
         return _j_(0, imm)
      }
      def bimm = _sx((_bit(h, 12) << 8) | (_f(h, 6, 5) << 6) | (_bit(h, 2) << 5) | (_f(h, 11, 10) << 3) | (_f(h, 4, 3) << 1), 9)
      return _b_(f3 == 6 ? 0 : 1, rs1p, 0, bimm)
   }
   if q == 2 {
      if f3 == 0 { return _i_(0x13, 1, rd, rd, (_bit(h, 12) << 5) | rs2) }
      def lwsp = (_f(h, 3, 2) << 6) | (_bit(h, 12) << 5) | (_f(h, 6, 4) << 2)
      def ldsp = (_f(h, 4, 2) << 6) | (_bit(h, 12) << 5) | (_f(h, 6, 5) << 3)
      if f3 == 1 { return _i_(0x07, 3, rd, 2, ldsp) }
      if f3 == 2 { return rd == 0 ? 0 : _i_(0x03, 2, rd, 2, lwsp) }
      if f3 == 3 { return rd == 0 ? 0 : _i_(0x03, 3, rd, 2, ldsp) }
      if f3 == 4 {
         if _bit(h, 12) == 0 {
            if rs2 == 0 { return rd == 0 ? 0 : _i_(0x67, 0, 0, rd, 0) }
            return _r_(0x33, 0, 0, rd, 0, rs2)
         }
         if rs2 == 0 {
            if rd == 0 { return 0x00100073 }
            return _i_(0x67, 0, 1, rd, 0)
         }
         return _r_(0x33, 0, 0, rd, rd, rs2)
      }
      if f3 == 5 { return _s_(0x27, 3, 2, rs2, (_f(h, 9, 7) << 6) | (_f(h, 12, 10) << 3)) }
      if f3 == 6 { return _s_(0x23, 2, 2, rs2, (_f(h, 8, 7) << 6) | (_f(h, 12, 9) << 2)) }
      if f3 == 7 { return _s_(0x23, 3, 2, rs2, (_f(h, 9, 7) << 6) | (_f(h, 12, 10) << 3)) }
   }
   0
}

;; ---------------------------------------------------------------- 32-bit decode
fn _unk(int w) list { ["unk", ".word " + _hex(w), ["unk", w]] }

fn _alu(str mn, str op, int rd, int rs1, list src, int bits, bool sx32, str txt) list {
   [mn, txt, ["alu", op, _id(rd), _id(rs1), src, bits, false, sx32]]
}

fn _mem_text(int rt, int base, int imm) str { _abi(rt) + ", " + to_str(imm) + "(" + _abi(base) + ")" }

fn _vf(str name, list dest, list args) list { ["vop", name, dest, args] }

fn _fp(int w) list {
   def rd = _f(w, 11, 7)
   def rs1 = _f(w, 19, 15)
   def rs2 = _f(w, 24, 20)
   def f7 = _f(w, 31, 25)
   def f3 = _f(w, 14, 12)
   def dbl = (f7 & 3) == 1
   def sfx = dbl ? "64" : "32"
   def sz = dbl ? ".d" : ".s"
   def fr = "v"
   def op = f7 >> 2
   def t3 = _fabi(rd) + ", " + _fabi(rs1) + ", " + _fabi(rs2)
   if op == 0 { return ["fadd" + sz, t3, _vf("fadd" + sfx, ["v", rd], ["v" + to_str(rs1), "v" + to_str(rs2)])] }
   if op == 1 { return ["fsub" + sz, t3, _vf("fsub" + sfx, ["v", rd], ["v" + to_str(rs1), "v" + to_str(rs2)])] }
   if op == 2 { return ["fmul" + sz, t3, _vf("fmul" + sfx, ["v", rd], ["v" + to_str(rs1), "v" + to_str(rs2)])] }
   if op == 3 { return ["fdiv" + sz, t3, _vf("fdiv" + sfx, ["v", rd], ["v" + to_str(rs1), "v" + to_str(rs2)])] }
   if op == 11 { return ["fsqrt" + sz, _fabi(rd) + ", " + _fabi(rs1), _vf("fsqrt" + sfx, ["v", rd], ["v" + to_str(rs1)])] }
   if op == 4 {
      if rs1 == rs2 {
         if f3 == 0 { return ["fmv" + sz, _fabi(rd) + ", " + _fabi(rs1), _vf("fmov", ["v", rd], ["v" + to_str(rs1)])] }
         if f3 == 1 { return ["fneg" + sz, _fabi(rd) + ", " + _fabi(rs1), _vf("fneg" + sfx, ["v", rd], ["v" + to_str(rs1)])] }
         if f3 == 2 { return ["fabs" + sz, _fabi(rd) + ", " + _fabi(rs1), _vf("fabs" + sfx, ["v", rd], ["v" + to_str(rs1)])] }
      }
      return ["fsgnj" + sz, t3, _vf("fsgnj" + to_str(f3) + "_" + sfx, ["v", rd], ["v" + to_str(rs1), "v" + to_str(rs2)])]
   }
   if op == 5 { return [(f3 == 0 ? "fmin" : "fmax") + sz, t3, _vf((f3 == 0 ? "fmin" : "fmax") + sfx, ["v", rd], ["v" + to_str(rs1), "v" + to_str(rs2)])] }
   if op == 20 {
      def nm = f3 == 2 ? "feq" : (f3 == 1 ? "flt" : "fle")
      return [nm + sz, _abi(rd) + ", " + _fabi(rs1) + ", " + _fabi(rs2), _vf(nm + sfx, ["x", _id(rd), 64], ["v" + to_str(rs1), "v" + to_str(rs2)])]
   }
   if op == 24 {
      ;; fcvt.{w,wu,l,lu}.{s,d}
      def to64 = rs2 >= 2
      def nm = (rs2 & 1) == 0 ? "fcvtzs" : "fcvtzu"
      return ["fcvt" + (to64 ? ".l" : ".w") + sz, _abi(rd) + ", " + _fabi(rs1), _vf(nm + sfx, ["x", _id(rd), to64 ? 64 : 32], ["v" + to_str(rs1)])]
   }
   if op == 26 {
      def from64 = rs2 >= 2
      def nm = (rs2 & 1) == 0 ? "scvtf" : "ucvtf"
      return ["fcvt" + sz + (from64 ? ".l" : ".w"), _fabi(rd) + ", " + _abi(rs1), _vf(nm + sfx, ["v", rd], [(from64 ? "x" : "w") + to_str(_id(rs1))])]
   }
   if op == 8 {
      ;; fcvt.s.d / fcvt.d.s
      def to_d = (f7 & 3) == 1
      return [to_d ? "fcvt.d.s" : "fcvt.s.d", _fabi(rd) + ", " + _fabi(rs1), _vf(to_d ? "fcvt_s2d" : "fcvt_d2s", ["v", rd], ["v" + to_str(rs1)])]
   }
   if op == 28 && f3 == 0 { return ["fmv.x" + (dbl ? ".d" : ".w"), _abi(rd) + ", " + _fabi(rs1), _vf("fmov_to_gpr", ["x", _id(rd), dbl ? 64 : 32], ["v" + to_str(rs1)])] }
   if op == 30 && f3 == 0 { return ["fmv" + (dbl ? ".d.x" : ".w.x"), _fabi(rd) + ", " + _abi(rs1), _vf("fmov_from_gpr", ["v", rd], [(dbl ? "x" : "w") + to_str(_id(rs1))])] }
   _unk(w)
}

fn _decode32(int w, int addr) list {
   def opc = w & 127
   def rd = _f(w, 11, 7)
   def rs1 = _f(w, 19, 15)
   def rs2 = _f(w, 24, 20)
   def f3 = _f(w, 14, 12)
   def f7 = _f(w, 31, 25)
   def immi = _sx(_f(w, 31, 20), 12)
   if opc == 0x37 {
      def v = _sx(w & 0xfffff000, 32)
      return ["lui", _abi(rd) + ", " + _hex(_f(w, 31, 12)), ["movz", _id(rd), v, 64]]
   }
   if opc == 0x17 { return ["auipc", _abi(rd) + ", " + _hex(_f(w, 31, 12)), ["adr", _id(rd), addr + _sx(w & 0xfffff000, 32)]] }
   if opc == 0x6f {
      def imm = _sx((_bit(w, 31) << 20) | (_f(w, 19, 12) << 12) | (_bit(w, 20) << 11) | (_f(w, 30, 21) << 1), 21)
      def t = addr + imm
      if rd == 0 { return ["j", _hex(t), ["b", t]] }
      return ["jal", _hex(t), ["bl", t]]
   }
   if opc == 0x67 {
      if immi != 0 { return _unk(w) }
      if rd == 0 && rs1 == 1 { return ["ret", "", ["ret", 30]] }
      if rd == 0 { return ["jr", _abi(rs1), ["br", _id(rs1)]] }
      return ["jalr", _abi(rs1), ["blr", _id(rs1)]]
   }
   if opc == 0x63 {
      def imm = _sx((_bit(w, 31) << 12) | (_bit(w, 7) << 11) | (_f(w, 30, 25) << 5) | (_f(w, 11, 8) << 1), 13)
      def names = ["beq", "bne", "", "", "blt", "bge", "bltu", "bgeu"]
      def conds = ["eq", "ne", "", "", "lt", "ge", "ltu", "geu"]
      if f3 == 2 || f3 == 3 { return _unk(w) }
      def t = addr + imm
      return [str(names[f3]), _abi(rs1) + ", " + _abi(rs2) + ", " + _hex(t), ["bcmp", str(conds[f3]), _id(rs1), _id(rs2), t]]
   }
   if opc == 0x03 {
      def sizes = [1, 2, 4, 8, 1, 2, 4, 8]
      def names = ["lb", "lh", "lw", "ld", "lbu", "lhu", "lwu", ""]
      if f3 == 7 { return _unk(w) }
      def sx = f3 < 3 ? 2 : 0
      return [str(names[f3]), _mem_text(rd, rs1, immi), ["mem", true, _id(rd), int(sizes[f3]), sx, ["o", _id(rs1), immi]]]
   }
   if opc == 0x23 {
      def imm = _sx((f7 << 5) | rd, 12)
      def names = ["sb", "sh", "sw", "sd"]
      if f3 > 3 { return _unk(w) }
      return [str(names[f3]), _mem_text(rs2, rs1, imm), ["mem", false, _id(rs2), 1 << f3, 0, ["o", _id(rs1), imm]]]
   }
   if opc == 0x07 || opc == 0x27 {
      def load = opc == 0x07
      if f3 != 2 && f3 != 3 { return _unk(w) }
      def bytes = f3 == 3 ? 8 : 4
      def imm = load ? immi : _sx((f7 << 5) | rd, 12)
      def reg = load ? rd : rs2
      return [(load ? "fl" : "fs") + (f3 == 3 ? "d" : "w"), _fabi(reg) + ", " + to_str(imm) + "(" + _abi(rs1) + ")", ["vmem", load, reg, bytes, ["o", _id(rs1), imm]]]
   }
   if opc == 0x13 || opc == 0x1b {
      def w32 = opc == 0x1b
      def bits = w32 ? 32 : 64
      def sfx = w32 ? "w" : ""
      if f3 == 0 {
         if rs1 == 0 && !w32 { return ["li", _abi(rd) + ", " + to_str(immi), ["movz", _id(rd), immi, 64]] }
         return _alu("addi" + sfx, "add", rd, rs1, ["i", immi], bits, w32, _abi(rd) + ", " + _abi(rs1) + ", " + to_str(immi))
      }
      if f3 == 2 || f3 == 3 && !w32 {
         return ["slti" + (f3 == 3 ? "u" : ""), _abi(rd) + ", " + _abi(rs1) + ", " + to_str(immi), ["setcc", f3 == 2 ? "lt" : "ltu", _id(rd), _id(rs1), ["i", immi]]]
      }
      if f3 == 4 || f3 == 6 || f3 == 7 {
         def opn = f3 == 4 ? "eor" : (f3 == 6 ? "orr" : "and")
         return _alu(f3 == 4 ? "xori" : (f3 == 6 ? "ori" : "andi"), opn, rd, rs1, ["i", immi], 64, false, _abi(rd) + ", " + _abi(rs1) + ", " + to_str(immi))
      }
      def sh = w32 ? _f(w, 24, 20) : _f(w, 25, 20)
      if f3 == 1 { return ["slli" + sfx, _abi(rd) + ", " + _abi(rs1) + ", " + to_str(sh), ["shi", "lsl", _id(rd), _id(rs1), sh, bits, w32]] }
      if f3 == 5 {
         def arith = _bit(w, 30) == 1
         return [(arith ? "srai" : "srli") + sfx, _abi(rd) + ", " + _abi(rs1) + ", " + to_str(sh), ["shi", arith ? "asr" : "lsr", _id(rd), _id(rs1), sh, bits, w32]]
      }
      return _unk(w)
   }
   if opc == 0x33 || opc == 0x3b {
      def w32 = opc == 0x3b
      def bits = w32 ? 32 : 64
      def sfx = w32 ? "w" : ""
      def t3 = _abi(rd) + ", " + _abi(rs1) + ", " + _abi(rs2)
      if f7 == 1 {
         if f3 == 0 { return ["mul" + sfx, t3, ["madd", false, _id(rd), _id(rs1), _id(rs2), 31, bits, w32]] }
         if f3 >= 1 && f3 <= 3 && !w32 { return [str(["", "mulh", "mulhsu", "mulhu"][f3]), t3, ["mulh", f3 != 3, _id(rd), _id(rs1), _id(rs2)]] }
         if f3 == 4 || f3 == 5 { return [(f3 == 4 ? "div" : "divu") + sfx, t3, ["div", f3 == 4, _id(rd), _id(rs1), _id(rs2), bits, w32]] }
         if f3 == 6 || f3 == 7 { return [(f3 == 6 ? "rem" : "remu") + sfx, t3, ["rem", f3 == 6, _id(rd), _id(rs1), _id(rs2), bits, w32]] }
         return _unk(w)
      }
      if f7 != 0 && f7 != 0x20 { return _unk(w) }
      def sub = f7 == 0x20
      if f3 == 0 {
         def src = ["s", _id(rs2), 0, 0]
         if sub && rs1 == 0 { return _alu("neg" + sfx, "sub", rd, 0, src, bits, w32, _abi(rd) + ", " + _abi(rs2)) }
         return _alu((sub ? "sub" : "add") + sfx, sub ? "sub" : "add", rd, rs1, src, bits, w32, t3)
      }
      if f3 == 1 { return ["sll" + sfx, t3, ["shv", "lsl", _id(rd), _id(rs1), _id(rs2), bits, w32]] }
      if f3 == 5 { return [(sub ? "sra" : "srl") + sfx, t3, ["shv", sub ? "asr" : "lsr", _id(rd), _id(rs1), _id(rs2), bits, w32]] }
      if f3 == 2 || f3 == 3 { return [f3 == 2 ? "slt" : "sltu", t3, ["setcc", f3 == 2 ? "lt" : "ltu", _id(rd), _id(rs1), ["s", _id(rs2), 0, 0]]] }
      def opn = f3 == 4 ? "eor" : (f3 == 6 ? "orr" : "and")
      return _alu(f3 == 4 ? "xor" : (f3 == 6 ? "or" : "and"), opn, rd, rs1, ["s", _id(rs2), 0, 0], 64, false, t3)
   }
   if opc == 0x0f { return ["fence", "", ["nop"]] }
   if opc == 0x73 {
      if w == 0x73 { return ["ecall", "", ["svc", 1]] }
      if w == 0x100073 { return ["ebreak", "", ["trap"]] }
      if f3 == 2 || f3 == 1 || f3 == 3 || f3 >= 5 {
         if f3 == 2 && rs1 == 0 { return ["csrr", _abi(rd) + ", " + _hex(_f(w, 31, 20)), ["mrs", _id(rd), _f(w, 31, 20)]] }
         return ["csrw", _hex(_f(w, 31, 20)), ["nop"]]
      }
      return _unk(w)
   }
   if opc == 0x2f {
      def size = f3 == 2 ? 4 : 8
      if f3 != 2 && f3 != 3 { return _unk(w) }
      def af = f7 >> 2
      def a = ["o", _id(rs1), 0]
      def sfx = f3 == 2 ? ".w" : ".d"
      if af == 2 { return ["lr" + sfx, _abi(rd) + ", (" + _abi(rs1) + ")", ["mem", true, _id(rd), size, f3 == 2 ? 2 : 0, a]] }
      if af == 3 { return ["sc" + sfx, _abi(rd) + ", " + _abi(rs2) + ", (" + _abi(rs1) + ")", ["stx", _id(rd), _id(rs2), size, a]] }
      mut nm = ""
      if af == 0 { nm = "amoadd" }
      elif af == 1 { nm = "amoswap" }
      elif af == 4 { nm = "amoxor" }
      elif af == 8 { nm = "amoor" }
      elif af == 12 { nm = "amoand" }
      elif af == 16 { nm = "amomin" }
      elif af == 20 { nm = "amomax" }
      elif af == 24 { nm = "amominu" }
      elif af == 28 { nm = "amomaxu" }
      else { return _unk(w) }
      return [nm + sfx, _abi(rd) + ", " + _abi(rs2) + ", (" + _abi(rs1) + ")", ["amo", nm, _id(rd), _id(rs1), _id(rs2), size]]
   }
   if opc == 0x53 { return _fp(w) }
   if opc == 0x43 || opc == 0x47 || opc == 0x4b || opc == 0x4f {
      ;; fmadd / fmsub / fnmsub / fnmadd
      def fmt = _f(w, 26, 25)
      def sfx = fmt == 1 ? "64" : "32"
      def ra = _f(w, 31, 27)
      def kinds = ["fmadd", "fmsub", "fnmsub", "fnmadd"]
      def nm = str(kinds[(opc - 0x43) >> 2])
      return [nm + (fmt == 1 ? ".d" : ".s"), _fabi(rd) + ", " + _fabi(rs1) + ", " + _fabi(rs2) + ", " + _fabi(ra), _vf(nm + sfx, ["v", rd], ["v" + to_str(rs1), "v" + to_str(rs2), "v" + to_str(ra)])]
   }
   _unk(w)
}

;; Decode one instruction at `addr`: [mnemonic, operand text, semantic form, size].
fn decode(int w, int addr) list {
   if (w & 3) != 3 {
      def e = _expand(w & 0xffff)
      if e == 0 { return ["c.unimp", "", ["trap"], 2] }
      def d = _decode32(e, addr)
      return [d[0], d[1], d[2], 2]
   }
   def d = _decode32(w, addr)
   [d[0], d[1], d[2], 4]
}

fn rows(any data, int base) list {
   mut out = []
   mut i = 0
   while i + 2 <= data.len {
      def sz = size_at(data, i)
      if i + sz > data.len { break }
      def w = sz == 4 ? (load8(data, i) | (load8(data, i + 1) << 8) | (load8(data, i + 2) << 16) | (load8(data, i + 3) << 24)) : (load8(data, i) | (load8(data, i + 1) << 8))
      def d = decode(w, base + i)
      out = append(out, [base + i, str(d[0]), str(d[1]), sz, str.to_hex(w, sz * 2)])
      i += sz
   }
   out
}
