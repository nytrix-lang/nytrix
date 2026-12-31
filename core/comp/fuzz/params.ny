;; Pure deterministic parameter derivation for generated fuzz cases.
;; The native host still emits programs, writes files and owns process limits.
module core.comp.fuzz.params(derive)
use core

fn _mul32(int a, int b) list {
   def int a0 = a & 0xffff
   def int a1 = (a >> 16) & 0xffff
   def int b0 = b & 0xffff
   def int b1 = (b >> 16) & 0xffff
   def int p0 = a0 * b0
   def int p1 = a0 * b1
   def int p2 = a1 * b0
   def int p3 = a1 * b1
   def int mid = p1 + p2 + (p0 >> 16)
   def int lo = (p0 & 0xffff) | ((mid & 0xffff) << 16)
   def int hi = (p3 + (mid >> 16)) & 0xffffffff
   [lo,hi]
}

fn _mul64(int alo, int ahi, int blo, int bhi) list {
   def low = _mul32(alo,blo)
   def cross1 = _mul32(alo,bhi)
   def cross2 = _mul32(ahi,blo)
   def int hi = (low[1] + cross1[0] + cross2[0]) & 0xffffffff
   [low[0],hi]
}

fn _step(int hi, int lo, int total) list {
   mut int xhi = hi & 0xffffffff
   mut int xlo = lo & 0xffffffff
   if xhi == 0 && xlo == 0 {
      xhi = 0x9e3779b9
      xlo = 0x7f4a7c15
   }
   def int r1lo = (xlo >> 12) | ((xhi & 0xfff) << 20)
   def int r1hi = xhi >> 12
   xlo = xlo ^ r1lo
   xhi = xhi ^ r1hi
   def int l1lo = (xlo << 25) & 0xffffffff
   def int l1hi = (((xhi << 25) & 0xffffffff) + (xlo >> 7)) & 0xffffffff
   xlo = xlo ^ l1lo
   xhi = xhi ^ l1hi
   def int r2lo = (xlo >> 27) | ((xhi & 0x7ffffff) << 5)
   def int r2hi = xhi >> 27
   xlo = xlo ^ r2lo
   xhi = xhi ^ r2hi
   xhi = xhi & 0xffffffff
   xlo = xlo & 0xffffffff
   def product = _mul64(xlo,xhi,0x4f6cdd1d,0x2545f491)
   def int plo = product[0] & 0xffffffff
   def int phi = product[1] & 0xffffffff
   def int mod32 = 4294967296 % total
   def int rem = ((phi % total) * mod32 + (plo % total)) % total
   [xhi,xlo,rem]
}

fn _range(int hi, int lo, int low, int high) list {
   def step = _step(hi,lo,high - low + 1)
   [step[0],step[1],low + step[2]]
}

fn derive(str shape, int seed, int idx, bool fast, bool insane) str {
   "Derive case size, values and salts from the shape name, seed and index."
   mut int hi = 0xcbf29ce4
   mut int lo = 0x84222325
   mut int i = 0
   while i < shape.len {
      def int mixed = lo ^ load8(shape,i)
      def product = _mul64(mixed,hi,0x1b3,0x100)
      lo = product[0]
      hi = product[1]
      i += 1
   }
   def int term = (seed + idx * 0x45d9f3b) & 0xffffffff
   hi = hi ^ (term >= 0x80000000 ? 0xffffffff : 0)
   lo = lo ^ term
   hi = hi ^ ((idx * 2) & 0xffffffff)
   def nstep = _range(hi,lo,insane ? 32 : 5,insane ? 96 : 11)
   hi = nstep[0]
   lo = nstep[1]
   def int count = nstep[2]
   def rstep = _range(hi,lo,insane ? 512 : 24,insane ? 4096 : 72)
   hi = rstep[0]
   lo = rstep[1]
   mut int rounds = rstep[2]
   if fast && !insane && rounds > 32 { rounds = 32 }
   if fast && insane && rounds > 1024 { rounds = 1024 }
   mut list lines = [to_str(count),to_str(rounds)]
   mut int k = 0
   while k < count {
      def vstep = _range(hi,lo,1,31)
      hi = vstep[0]
      lo = vstep[1]
      lines = lines.append(to_str(vstep[2]))
      k += 1
   }
   def sstep = _range(hi,lo,3,47)
   lines = lines.append(to_str(sstep[2]))
   def bstep = _range(sstep[0],sstep[1],2,19)
   lines = lines.append(to_str(bstep[2]))
   str.join(lines,"\n")
}
