;; Candidate checks use opaque fingerprints. The adapter owns source ranges.
module core.comp.tools.fmt.clones(extend, alignment, baseline, family)
use core
use core.str (_substr)
use core.iter (repeat)

;; Each token is K + a 16-digit profile key or R + a 16-digit symbol ID.
fn _equal(str tape, int i, int j) bool {
   mut k = 1
   while k < 17 {
      if load8(tape,i+k) != load8(tape,j+k) { return false }
      k += 1
   }
   true
}

;; Keep offsets into the immutable tape. The native map has 192 pairs.
fn _same(str tape, int a, int b, list pairs) bool {
   def i = a*17
   def j = b*17
   if load8(tape,i) != load8(tape,j) { return false }
   if load8(tape,i) != 82 { return _equal(tape,i,j) }
   mut k = 1
   while k < pairs[0] {
      if _equal(tape,i,pairs[k]) { return _equal(tape,j,pairs[k+1]) }
      if _equal(tape,j,pairs[k+1]) { return false }
      k += 2
   }
   if k >= 385 { return false }
   pairs[k] = i
   pairs[k+1] = j
   pairs[0] = k+2
   true
}

fn extend(str tape, int a, int b, int width, int left, int right) list {
   "Returns one-based extension lengths, or two zeros for a rejected seed."
   def n = int(tape.len / 17)
   if tape.len % 17 != 0 || width < 1 || left < 0 || right < 0 ||
   min(a,b) < left || max(a,b) > n || width > n || right > n ||
   max(a,b)+width+right > n { return [] }
   def pairs = repeat(0,385)
   pairs[0] = 1
   mut i = 0
   while i < width {
      if !_same(tape,a+i,b+i,pairs) { return [0,0] }
      i += 1
   }
   mut l = 0
   mut r = 0
   while l < left && _same(tape,a-l-1,b-l-1,pairs) { l += 1 }
   while r < right && _same(tape,a+width+r,b+width+r,pairs) { r += 1 }
   [l+1,r+1]
}

fn alignment(str x, str y) list {
   "LCS length and up to six edits, backtracking substitutions before deletions."
   def n = x.len >> 4
   def m = y.len >> 4
   if n == 0 || m == 0 || x.len%16 != 0 || y.len%16 != 0 ||
   (n+1)*(m+1) > 262144 { return [] }
   mut a = []
   mut b = []
   for i in range(n) { a = a.append(_substr(x,16*i,16*i+16)) }
   for j in range(m) { b = b.append(_substr(y,16*j,16*j+16)) }
   def int stride = m+1
   mut list<int> dp = []
   for k in range((n+1)*stride) { dp = dp.append(0) }
   for i in range(n) {
      for j in range(m) {
         def int p = i*stride+j
         dp[p+stride+1] = a[i] == b[j] ? dp[p]+1 : max(dp[p+1],dp[p+stride])
      }
   }
   def int score = dp[n*stride+m]
   mut result = [score]
   mut u = n
   mut v = m
   while (u > 0 || v > 0) && result.len < 7 {
      def int p = u*stride+v
      if u > 0 && v > 0 && a[u-1] == b[v-1] {
         u -= 1
         v -= 1
         continue
      }
      ;; Encode the operation and both coordinates in one bounded integer.
      if u > 0 && v > 0 && dp[p-stride-1] == dp[p] {
         result = result.append(p*3)
         u -= 1
         v -= 1
      } elif v == 0 || (u > 0 && dp[p-stride] >= dp[p-1]) {
         result = result.append(p*3+2)
         u -= 1
      } else {
         result = result.append(p*3+1)
         v -= 1
      }
   }
   while result.len < 7 { result = result.append(0) }
   result
}

fn baseline(list old, list current) list {
   "Count new and existing families, then resolved baseline IDs."
   def prior = {}
   def live = {}
   for id in old { prior[id] = true }
   mut existing = 0
   for id in current {
      live[id] = true
      if prior.get(id,false) { existing += 1 }
   }
   mut resolved = 0
   for id in old {
      if !live.get(id,false) { resolved += 1 }
   }
   [current.len-existing,existing,resolved]
}

;; One near/structural family is a single pair. The host quantizes the
;; similarity band and confidence points using the original double values.
;; Reasons: structural, divergent, weak, side effects, extract, review.
fn family(list row) list {
   if row.len!=6 { return [] }
   def int structural=row[0], tokens=row[1], band=row[2], points=row[3]
   def int divergent=row[4], effects=row[5]
   if structural>1 || tokens<1 || band>2 || points>300 || divergent>1 || effects>1 { return [] }
   mut int reason=5
   if structural==1 { reason=0 }
   elif divergent==1 { reason=1 }
   elif tokens<60 && band==0 { reason=2 }
   elif band==2 { reason=effects==1 ? 3 : 4 }
   def int score=(tokens>1000000 ? 1000000 : tokens)+points+240+250*divergent-80*effects
   [reason,score]
}
