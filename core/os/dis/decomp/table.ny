;; Keywords: jump table switch recovery riscv aarch64 indirect branch
;; Architecture-neutral jump-table recovery for the semantic front-ends (a64.ny, rv64.ny).
;; A tiny forward evaluator replays the instructions before an indirect `jmp reg` and rebuilds the register as
;; an expression over the entry registers: constants, `reg`, `x << k`, `a + b` and table loads. A load from
;; `T + idx*size` is an absolute-pointer table; `B + (load << k)` is a relative table. The table is read from the
;; image, trimmed to targets inside the function and to the bounds check when one is visible, and the jump is
;; rewritten into the same swset/jsw rows the x86 path produces.
module core.os.dis.decomp.table(rewrite)
use core
use core.str as str
use core.os.dis.decomp.a64 as a64
use core.os.dis.decomp.rv64 as rv64
use core.os.dis.decomp.arm32 as arm32
use core.os.dis.decomp.bytes (_u32, _u64)
use core.os.dis.decomp.elf (_vaddr_to_offset)

fn _c(int n) list { ["c", n] }

fn _is_c(any e) bool { str(e[0]) == "c" }

fn _add(any a, any b) any {
   if _is_c(a) && _is_c(b) { return _c(int(a[1]) + int(b[1])) }
   if _is_c(a) && int(a[1]) == 0 { return b }
   if _is_c(b) && int(b[1]) == 0 { return a }
   ["add", a, b]
}

fn _shl(any a, int k) any {
   if k == 0 { return a }
   if _is_c(a) { return _c(int(a[1]) << k) }
   if str(a[0]) == "shl" { return ["shl", a[1], int(a[2]) + k] }
   if str(a[0]) == "add" && (_is_c(a[1]) || _is_c(a[2])) { return _add(_shl(a[1], k), _shl(a[2], k)) }
   ["shl", a, k]
}

fn _src_expr(dict env, list src) any {
   def k = str(src[0])
   if k == "i" { return _c(int(src[1])) }
   if k == "s" {
      def v = _reg(env, int(src[1]))
      if int(src[2]) == 0 { return _shl(v, int(src[3])) }
      if int(src[3]) == 0 { return v }
      return ["opaque"]
   }
   ;; extended register: a signed option makes a loaded table entry signed
   mut v = _reg(env, int(src[1]))
   if int(src[2]) >= 4 && int(src[2]) <= 6 && str(v[0]) == "ld" { v = ["ld", v[1], 1, v[3]] }
   _shl(v, int(src[3]))
}

fn _reg(dict env, int r) any {
   if r == 31 { return _c(0) }
   def v = env.get(to_str(r), nil)
   v == nil ? ["r", r, -1] : v
}

fn _addr_expr(dict env, list a) any {
   def k = str(a[0])
   if k == "o" { return _add(_reg(env, int(a[1])), _c(int(a[2]))) }
   if k == "r" { return _add(_reg(env, int(a[1])), _shl(_reg(env, int(a[2])), int(a[4]))) }
   if k == "lit" { return _c(int(a[1])) }
   ["opaque"]
}

;; Replay one decoded instruction on the register environment.
fn _step(dict env0, list sem, int pos) dict {
   mut env = env0
   def k = str(sem[0])
   if k == "movz" { return env.set(to_str(int(sem[1])), _c(int(sem[2]))) }
   if k == "adr" { return env.set(to_str(int(sem[1])), _c(int(sem[2]))) }
   if k == "alu" && !bool(sem[6]) {
      def rd = int(sem[2])
      def a = _reg(env, int(sem[3]))
      def b = _src_expr(env, sem[4])
      def op = str(sem[1])
      ;; an immediate adjustment of an unknown value (case base) makes a new value defined here
      if (op == "add" || op == "sub") && str(sem[4][0]) == "i" && str(a[0]) == "r" { return env.set(to_str(rd), ["r", rd, pos]) }
      if op == "add" { return env.set(to_str(rd), _add(a, b)) }
      if op == "sub" && _is_c(b) { return env.set(to_str(rd), _add(a, _c(0 - int(b[1])))) }
      if op == "orr" && _is_c(a) && int(a[1]) == 0 { return env.set(to_str(rd), b) }
      return env.set(to_str(rd), ["opaque"])
   }
   if k == "shi" && str(sem[1]) == "lsl" { return env.set(to_str(int(sem[2])), _shl(_reg(env, int(sem[3])), int(sem[4]))) }
   if k == "mem" && bool(sem[1]) {
      def sg = int(sem[4]) != 0 ? 1 : 0
      def ad = _addr_expr(env, sem[5])
      def lin = _linear(ad)
      ;; a load from `table + index*size` stays symbolic; any other load is just a value defined here
      if lin.len > 0 && int(lin[1]) >= 0 && int(lin[0]) != 0 && int(lin[2]) == int(sem[3]) { return env.set(to_str(int(sem[2])), ["ld", int(sem[3]), sg, ad]) }
      return env.set(to_str(int(sem[2])), ["r", int(sem[2]), pos])
   }
   def rw = a64.reads_writes(sem)
   mut w = 0
   while w < rw[1].len { env = env.set(to_str(int(rw[1][w])), ["r", int(rw[1][w]), pos]) w += 1 }
   env
}

;; Sum terms of an address expression: [const, index reg, scale] or [] when it is not `c + idx*scale`.
fn _linear(any e) list {
   def t = str(e[0])
   if t == "c" { return [int(e[1]), -1, 0, -1] }
   if t == "r" { return [0, int(e[1]), 1, int(e[2])] }
   if t == "shl" {
      def inner = _linear(e[1])
      if inner.len == 0 || int(inner[1]) < 0 || int(inner[0]) != 0 { return [] }
      return [0, int(inner[1]), int(inner[2]) << int(e[2]), int(inner[3])]
   }
   if t == "add" {
      def a = _linear(e[1])
      def b = _linear(e[2])
      if a.len == 0 || b.len == 0 { return [] }
      if int(a[1]) >= 0 && int(b[1]) >= 0 { return [] }
      def idx = int(a[1]) >= 0 ? a : b
      return [int(a[0]) + int(b[0]), int(idx[1]), int(idx[2]), int(idx[3])]
   }
   []
}

fn _entry(dict bin, int addr, int size, bool signed) int {
   def off = _vaddr_to_offset(bin, addr)
   if off < 0 { return 0 }
   def d = str(bin.get("data", ""))
   if off + size > d.len { return 0 }
   def le = bool(bin.get("header", dict()).get("little", true))
   if size == 1 {
      def v = load8(d, off)
      return signed && v >= 128 ? v - 256 : v
   }
   if size == 2 {
      def v = le ? (load8(d, off) | (load8(d, off + 1) << 8)) : ((load8(d, off) << 8) | load8(d, off + 1))
      return signed && v >= 32768 ? v - 65536 : v
   }
   if size == 4 {
      def v = _u32(d, off, le)
      return signed && v >= 2147483648 ? v - 4294967296 : v
   }
   _u64(d, off, le)
}

;; The jump's target list and the register holding the case index, or [] when the shape is not a table.
fn _analyze(dict bin, list sems, int jpos, int lo, int hi) list {
   def jr = int(sems[jpos][1])
   mut env = dict()
   mut start = jpos - 14
   if start < 0 { start = 0 }
   mut bound = -1
   mut cmp_reg = -1
   mut cmp_n = -1
   mut p = start
   while p < jpos {
      def sem = sems[p][0]
      def k = str(sem[0])
      if k == "bcmp" {
         def x = _reg(env, int(sem[2]))
         def y = _reg(env, int(sem[3]))
         def cn = str(sem[1])
         if cn == "ltu" && _is_c(x) && str(y[0]) == "r" { bound = int(x[1]) + 1 }
         elif cn == "geu" && _is_c(y) && str(x[0]) == "r" { bound = int(y[1]) }
         elif cn == "ltu" && _is_c(y) && str(x[0]) == "r" { bound = int(y[1]) }
         elif cn == "geu" && _is_c(x) && str(y[0]) == "r" { bound = int(x[1]) + 1 }
      }
      if k == "alu" && bool(sem[6]) && str(sem[1]) == "sub" && int(sem[2]) == 31 && str(sem[4][0]) == "i" {
         cmp_reg = int(sem[3])
         cmp_n = int(sem[4][1])
      }
      if k == "bcond" && cmp_n >= 0 {
         def cc = int(sem[1])
         if cc == 8 || cc == 9 { bound = cmp_n + 1 }
         elif cc == 2 || cc == 3 { bound = cmp_n }
      }
      env = _step(env, sem, p)
      p += 1
   }
   mut target = _reg(env, jr)
   if jr == 33 {
      ;; ldr pc, [table + idx*4]
      def pad = _addr_expr(env, sems[jpos][0][2])
      target = ["ld", 4, 0, pad]
   }
   mut ptr_mode = false
   mut table = 0
   mut size = 0
   mut signed = false
   mut shift = 0
   mut base = 0
   mut idx = -1
   mut idxpos = -1
   if str(target[0]) == "ld" {
      def lin = _linear(target[3])
      if lin.len == 0 || int(lin[1]) < 0 || int(lin[2]) != int(target[1]) { return [] }
      ptr_mode = true
      table = int(lin[0])
      size = int(target[1])
      signed = int(target[2]) != 0
      idx = int(lin[1])
      idxpos = int(lin[3])
   } elif str(target[0]) == "add" {
      mut ld = nil
      mut bs = nil
      mut sh = 0
      def a = target[1]
      def b = target[2]
      mut cand = b
      mut other = a
      if _is_c(b) { cand = a other = b }
      if str(cand[0]) == "shl" && str(cand[1][0]) == "ld" { sh = int(cand[2]) ld = cand[1] bs = other }
      elif str(cand[0]) == "ld" { ld = cand bs = other }
      if ld == nil || !_is_c(bs) { return [] }
      def lin = _linear(ld[3])
      if lin.len == 0 || int(lin[1]) < 0 || int(lin[2]) != int(ld[1]) { return [] }
      table = int(lin[0])
      size = int(ld[1])
      signed = int(ld[2]) != 0
      shift = sh
      base = int(bs[1])
      idx = int(lin[1])
      idxpos = int(lin[3])
   } else { return [] }
   if table == 0 || size < 1 { return [] }
   mut targets = []
   mut i = 0
   def cap = bound > 1 && bound <= 256 ? bound : 128
   while i < cap {
      def raw = _entry(bin, table + i * size, size, signed)
      def t = ptr_mode ? raw : base + (raw << shift)
      if t < lo || t > hi { break }
      targets = targets.append(t)
      i += 1
   }
   if targets.len < 2 { return [] }
   [idx, targets, idxpos]
}

;; Row positions: the first row after the bounds check that reads the index register.
fn _first_reader(list sems, int jpos, int idx) int {
   mut p = jpos - 1
   mut first = -1
   while p >= 0 && jpos - p <= 14 {
      def sem = sems[p][0]
      def rw = a64.reads_writes(sem)
      def k = str(sem[0])
      if k == "bcmp" || k == "bcond" || k == "cb" || k == "tb" || k == "b" { break }
      mut q = 0
      mut reads = false
      while q < rw[0].len { if int(rw[0][q]) == idx { reads = true } q += 1 }
      if reads { first = p }
      p -= 1
   }
   first
}

fn rewrite(dict bin, list rows, str family) list {
   "Expand register-indirect jumps whose table is recognised into compare chains the lifter understands."
   mut sems = []
   mut lo = 0
   mut hi = 0
   mut i = 0
   while i < rows.len {
      def r = rows[i]
      def a = int(r[0])
      if i == 0 || a < lo { lo = a }
      if a > hi { hi = a }
      def w = str.parse_int(str(r[4]), 16)
      def d = family == "riscv64" ? rv64.decode(w, a) : (family == "arm32" ? arm32.decode(w, a) : a64.decode(w, a))
      sems = sems.append([d[2], 0])
      i += 1
   }
   ;; the register of an indirect branch is its sem operand
   i = 0
   while i < rows.len {
      def sem = sems[i][0]
      if str(sem[0]) == "br" { sems = sems.set(i, [sem, int(sem[1])]) }
      if str(sem[0]) == "ldrpc" { sems = sems.set(i, [["br", 33, sem[1]], 33]) }
      i += 1
   }
   ;; pass 1: plans keyed by the row that gets a `swset` in front of it, and by the jump row that becomes the chain
   mut before = dict()
   mut after = dict()
   mut chain = dict()
   i = 0
   while i < rows.len {
      def r = rows[i]
      def sem = sems[i][0]
      if str(sem[0]) == "br" && str(r[1]) == "jmp" && !(str(r[2]).len > 1 && load8(str(r[2]), 0) == 48) {
         def plan = _analyze(bin, sems, i, lo, hi + 4)
         if plan.len > 0 {
            def idx = int(plan[0])
            def ipos = int(plan[2])
            if ipos >= 0 && !after.contains(to_str(ipos)) {
               after = after.set(to_str(ipos), [2000000000 + int(r[0]) * 64 + 63, idx])
               chain = chain.set(to_str(i), plan[1])
            } elif ipos < 0 {
               def fr = _first_reader(sems, i, idx)
               if fr >= 0 && !before.contains(to_str(fr)) {
                  before = before.set(to_str(fr), [int(rows[fr][0]), idx])
                  chain = chain.set(to_str(i), plan[1])
               }
            }
         }
      }
      i += 1
   }
   mut out = []
   i = 0
   while i < rows.len {
      def r = rows[i]
      def sw = before.get(to_str(i), nil)
      if sw != nil { out = out.append([int(sw[0]), "swset", to_str(int(sw[1])), 0, ""]) }
      def tg = chain.get(to_str(i), nil)
      if tg == nil { out = out.append(r) }
      else {
         def base_addr = 2000000000 + int(r[0]) * 64
         mut k = 0
         while k < tg.len {
            def t = int(tg[k])
            if k + 1 == tg.len { out = out.append([base_addr + k, "jmp", "0x" + str.to_hex(t, 0), 1, ""]) }
            else { out = out.append([base_addr + k, "jsw", to_str(k) + ", 0x" + str.to_hex(t, 0), 1, ""]) }
            k += 1
         }
      }
      def aw = after.get(to_str(i), nil)
      if aw != nil { out = out.append([int(aw[0]), "swset", to_str(int(aw[1])), 0, ""]) }
      i += 1
   }
   out
}
