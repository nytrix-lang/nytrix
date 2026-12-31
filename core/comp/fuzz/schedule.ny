;; Pure shape ranking and schedule selection for generated fuzz cases.
;; The native host still discovers shape files, reads/writes cases and owns
;; process management. Input fields arrive flat from the read-only worker.
module core.comp.fuzz.schedule(plan, campaign)
use core
use core.str as str
use core.str (atoi)

fn _str_cmp(str a, str b) int {
   mut int i = 0
   while i < a.len && i < b.len {
      def int ca = load8(a,i) & 255
      def int cb = load8(b,i) & 255
      if ca != cb { return ca < cb ? -1 : 1 }
      i += 1
   }
   if a.len == b.len { return 0 }
   a.len < b.len ? -1 : 1
}

fn _row_cmp(list a, list b) int {
   def int ar = a[2]
   def int br = b[2]
   if ar != br { return ar < br ? -1 : 1 }
   _str_cmp(a[0],b[0])
}

fn _rank_rows(list rows) list {
   mut list order = []
   for i in range(rows.len) { order = order.append(i) }
   mut int i = 1
   while i < order.len {
      def int key = order[i]
      mut int j = i - 1
      while j >= 0 && _row_cmp(rows[order[j]],rows[key]) > 0 {
         order[j+1] = order[j]
         j -= 1
      }
      order[j+1] = key
      i += 1
   }
   order
}

fn _normalize_schedule(str schedule) str {
   if schedule == "" { return "smart" }
   if schedule == "ranked" || schedule == "coverage" ||
   schedule == "weighted" || schedule == "smart" {
      return schedule
   }
   "smart"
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

fn _is_mixed(str generator) bool {
   generator == "" || generator == "mixed" || generator == "auto"
}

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

fn _xorshift64star_mod(int hi, int lo, int total) int {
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
   def product = _mul64(xlo,xhi,0x4f6cdd1d,0x2545f491)
   def int plo = product[0] & 0xffffffff
   def int phi = product[1] & 0xffffffff
   def int mod32 = 4294967296 % total
   ((phi % total) * mod32 + (plo % total)) % total
}

fn _weight_at(list row, int pi) int {
   def int w = row[3+pi]
   w > 0 ? w : 0
}

fn _choose_weighted(list rows, int idx, int seed, str profile) int {
   def int n = rows.len
   def int pi = _profile_index(profile)
   mut int total = 0
   mut int i = 0
   while i < n {
      total += _weight_at(rows[i],pi)
      i += 1
   }
   if total <= 0 { return idx % n }
   def int seed32 = seed & 0xffffffff
   def int idxprod = (idx * 0x9e3779b1) & 0xffffffff
   def int state_lo = idxprod ^ (profile.len & 0xffffffff)
   mut int pick = _xorshift64star_mod(seed32,state_lo,total)
   i = 0
   while i < n {
      def int w = _weight_at(rows[i],pi)
      if pick < w { return i }
      pick -= w
      i += 1
   }
   n - 1
}

fn _row_generator(list row) str {
   def str g = row[1]
   g != "" ? g : "typed"
}

fn _choose_coverage(list rows, int idx, int seed, bool mixed) int {
   def int n = rows.len
   if !mixed { return idx % n }
   mut list groups = []
   mut int i = 0
   while i < n {
      def str g = _row_generator(rows[i])
      mut bool seen = false
      mut int j = 0
      while j < groups.len {
         if groups[j] == g {
            seen = true
            break
         }
         j += 1
      }
      if !seen && groups.len < 32 { groups = groups.append(g) }
      i += 1
   }
   def int group_n = groups.len
   if group_n <= 1 { return idx % n }
   def int position = idx % n
   def int epoch = idx / n
   def int seed32 = seed & 0xffffffff
   def int start_group = ((seed32 + (epoch & 0xffffffff)) & 0xffffffff) % group_n
   mut int emitted = 0
   mut int rank = 0
   while rank < n {
      mut int slot = 0
      while slot < group_n {
         def str group = groups[(start_group + slot) % group_n]
         mut int seen_in_group = 0
         mut int p = 0
         while p < n {
            def str g = _row_generator(rows[p])
            if g != group {
               p += 1
               continue
            }
            if seen_in_group != rank {
               seen_in_group += 1
               p += 1
               continue
            }
            if emitted == position { return p }
            emitted += 1
            break
         }
         slot += 1
      }
      rank += 1
   }
   idx % n
}

fn _choose(list rows, int idx, int seed, str profile, int fast,
   str schedule, str generator) int {
   def int n = rows.len
   if n <= 0 { return -1 }
   def str sched = _normalize_schedule(schedule)
   def bool mixed = _is_mixed(generator)
   if sched == "weighted" { return _choose_weighted(rows,idx,seed,profile) }
   if sched == "coverage" { return _choose_coverage(rows,idx,seed,mixed) }
   if sched == "smart" && mixed { return _choose_coverage(rows,idx,seed,true) }
   if fast != 0 || idx < n { return idx % n }
   _choose_weighted(rows,idx,seed,profile)
}

fn plan(list fields) str {
   "Rank shapes by fast_rank/name, then select one shape per case."
   if fields.len < 7 { return "" }
   def str schedule = _normalize_schedule(fields[0])
   def str profile = fields[1]
   def str generator = fields[2]
   if fields[3] != "0" && fields[3] != "1" { return "" }
   def int fast = fields[3] == "1" ? 1 : 0
   def str seed_text = fields[4]
   if seed_text.len == 0 { return "" }
   def int seed = atoi(seed_text)
   def int cases = atoi(fields[5])
   def int pool_n = atoi(fields[6])
   if cases <= 0 || cases > 100000 || pool_n <= 0 || pool_n > 128 { return "" }
   if fields.len != 7 + pool_n * 8 { return "" }
   mut list rows = []
   mut int j = 7
   while j < fields.len {
      mut list row = [fields[j],fields[j+1],atoi(fields[j+2])]
      mut int k = 0
      while k < 5 {
         row = row.append(atoi(fields[j+3+k]))
         k += 1
      }
      rows = rows.append(row)
      j += 8
   }
   def order = _rank_rows(rows)
   mut list sorted = []
   mut list lines = []
   for i in order {
      sorted = sorted.append(rows[i])
      lines = lines.append(to_str(i))
   }
   mut int c = 0
   while c < cases {
      def int pick = _choose(sorted,c,seed,profile,fast,schedule,generator)
      if pick < 0 { return "" }
      lines = lines.append(to_str(pick))
      c += 1
   }
   str.join(lines,"\n")
}

fn campaign(list fields) list {
   "Interleave enabled generators in seed order. Encode seed offset and generator ID."
   if fields.len < 2 || fields.len > 4 { return [] }
   def seeds = atoi(fields[0])
   if seeds < 1 || seeds > 100000 / (fields.len-1) { return [] }
   mut generators = []
   for i in range(1,fields.len) {
      def id = atoi(fields[i])
      if id != 1 && id != 2 && id != 4 { return [] }
      generators = generators.append(id)
   }
   mut jobs = []
   for offset in range(seeds) {
      for id in generators { jobs = jobs.append(offset*8+id) }
   }
   jobs
}
