;; Pure ordering and path predicates for native command adapters.
module core.comp.tools.reports(order, matches)
use core
use core.str (str_replace, str_contains, atoi)

fn matches(str path, list patterns) bool {
   "Case-sensitive substring selection with interchangeable directory separators."
   def normalized = str_replace(path,"\\","/")
   for pattern in patterns {
      if pattern == "" || str_contains(normalized,str_replace(pattern,"\\","/")) {
         return true
      }
   }
   patterns.len == 0
}

fn _compare(str a, str b) int {
   mut i = 0
   while i < a.len && i < b.len {
      def diff = load8(a,i) - load8(b,i)
      if diff != 0 { return diff }
      i += 1
   }
   a.len - b.len
}

fn _before(list a, list b, bool cloc) bool {
   mut k = 0
   while k < 4 {
      mut diff = 0
      if cloc && k < 3 { diff = atoi(b[k]) - atoi(a[k]) }
      else { diff = _compare(a[k],b[k]) }
      if diff != 0 { return diff < 0 }
      k += 1
   }
   true
}

fn order(list rows, bool cloc=false) list {
   "Stable permutation of four-field benchmark keys or descending churn/net/LOC and path."
   mut ids = []
   mut scratch = []
   mut i = 0
   while i < rows.len {
      if rows[i].len != 4 { return [] }
      ids = ids.append(i)
      scratch = scratch.append(i)
      i += 1
   }
   mut width = 1
   while width < rows.len {
      mut base = 0
      while base < rows.len {
         mut left = base
         def mid = min(base+width,rows.len)
         mut right = mid
         def end = min(mid+width,rows.len)
         mut dest = base
         while dest < end {
            if right == end || (left < mid && _before(rows[ids[left]],rows[ids[right]],cloc)) {
               scratch[dest] = ids[left]
               left += 1
            } else {
               scratch[dest] = ids[right]
               right += 1
            }
            dest += 1
         }
         base = end
      }
      def old = ids
      ids = scratch
      scratch = old
      width *= 2
   }
   ids
}
