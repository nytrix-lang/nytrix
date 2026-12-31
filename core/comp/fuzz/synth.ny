;; Pure program-shape selection for synth print.
;; Shape discovery, sorting, emission and file writes stay in the native host.
module core.comp.fuzz.synth(choose)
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

fn _fnv(str text) list {
   mut int hi = 0xcbf29ce4
   mut int lo = 0x84222325
   mut int i = 0
   while i < text.len {
      def int mixed = lo ^ load8(text,i)
      def product = _mul64(mixed,hi,0x1b3,0x100)
      lo = product[0]
      hi = product[1]
      i += 1
   }
   [hi,lo]
}

fn _mod64(int hi, int lo, int total) int {
   def int mod32 = 4294967296 % total
   ((hi % total) * mod32 + (lo % total)) % total
}

fn _xorshift(int hi0, int lo0) list {
   mut int xhi = hi0 & 0xffffffff
   mut int xlo = lo0 & 0xffffffff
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
   [xhi & 0xffffffff,xlo & 0xffffffff]
}

fn _product_mod(int hi, int lo, int total) int {
   def product = _mul64(lo,hi,0x4f6cdd1d,0x2545f491)
   _mod64(product[1],product[0],total)
}

fn _profile_index(str profile) int {
   def list names = ["balanced","optimizer","memory","strings","state"]
   mut int i = 0
   while i < names.len {
      if profile == names[i] { return i }
      i += 1
   }
   0
}

fn _weight(list row, int pi) int {
   def int w = row[pi]
   w > 0 ? w : 0
}

fn choose(list fields) str {
   "Select a sorted program shape by exact name or deterministic profile weight."
   if fields.len < 5 { return "" }
   def str wanted = fields[0]
   def str profile = fields[1]
   def int seed = atoi(fields[2])
   def str generator = fields[3]
   def int count = atoi(fields[4])
   if count <= 0 || count > 64 || fields.len != 5 + count * 6 { return "" }
   mut list names = []
   mut list rows = []
   mut int j = 5
   mut int i = 0
   while i < count {
      mut list row = []
      mut int k = 0
      while k < 5 {
         row = row.append(atoi(fields[j + 1 + k]))
         k += 1
      }
      names = names.append(fields[j])
      rows = rows.append(row)
      j += 6
      i += 1
   }
   if wanted != "" {
      i = 0
      while i < count {
         if names[i] == wanted { return to_str(i) }
         i += 1
      }
      return "-1"
   }
   def int pi = _profile_index(profile)
   mut int total = 0
   i = 0
   while i < count {
      total += _weight(rows[i],pi)
      i += 1
   }
   def prof = _fnv(profile)
   def gen = _fnv(generator)
   def int shifted_hi = (((gen[0] << 1) & 0xffffffff) | ((gen[1] >> 31) & 1))
   def int shifted_lo = (gen[1] << 1) & 0xffffffff
   def int state_hi = (seed & 0xffffffff) ^ prof[0] ^ shifted_hi
   def int state_lo = prof[1] ^ shifted_lo
   if total <= 0 {
      return to_str(_mod64(state_hi,state_lo,count))
   }
   def next = _xorshift(state_hi,state_lo)
   mut int pick = _product_mod(next[0],next[1],total)
   i = 0
   while i < count {
      def int w = _weight(rows[i],pi)
      if pick < w { return to_str(i) }
      pick -= w
      i += 1
   }
   to_str(count - 1)
}
