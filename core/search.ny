;; Keywords: core search binary-search lower-bound upper-bound sorted-list
;; Binary search and insertion bounds for sorted lists.
;; References:
;; - core
module core.search(binary_search, lower_bound, upper_bound, binary_search_by)
use core

;; Comparator contract: cmp(element, value) is negative, zero, or positive
;; when the element is less than, equal to, or greater than the value.
fn _search_bound(list xs, any value, fnptr cmp, bool upper) int {
   mut lo = 0
   mut hi = xs.len
   while lo < hi {
      def mid = lo + (hi - lo) / 2
      def order = cmp(xs.get(mid), value)
      if order < 0 || (upper && order == 0) {
         lo = mid + 1
      } else {
         hi = mid
      }
   }
   lo
}

fn lower_bound(list xs, any value, fnptr cmp) int {
   "First insertion index whose element compares >= value (or xs.len)."
   _search_bound(xs, value, cmp, false)
}

fn upper_bound(list xs, any value, fnptr cmp) int {
   "First insertion index whose element compares > value (or xs.len)."
   _search_bound(xs, value, cmp, true)
}

fn binary_search(list xs, any value, fnptr cmp) int {
   "Index of the first matching element, or -1 when absent. Input must be sorted by cmp."
   def i = lower_bound(xs, value, cmp)
   if i < xs.len && cmp(xs.get(i), value) == 0 { return i }
   -1
}

fn binary_search_by(list xs, any value, fnptr cmp) int {
   "Binary search with a custom comparator; returns the first match or -1."
   binary_search(xs, value, cmp)
}
