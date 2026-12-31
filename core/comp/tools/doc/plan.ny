;; Keywords: documentation route assets publication staging
;; Pure path planning and validation for static documentation publication.
;; References:
;; - core
;; - core.str
;; - core.comp.tools.doc.meta
;; - core.comp.tools.doc.route
module core.comp.tools.doc.plan(relative_path, asset_plan, route_plan,
   publish_plan)
use core
use core.str as str
use core.comp.tools.doc.meta (route_name)
use core.comp.tools.doc.route (safe_path)

fn _compare_bytes(str left, str right) int {
   def int limit = left.len < right.len ? left.len : right.len
   mut int i = 0
   while i < limit {
      def int a = load8(left, i)
      def int b = load8(right, i)
      if a < b { return -1 }
      if a > b { return 1 }
      i += 1
   }
   if left.len < right.len { return -1 }
   if left.len > right.len { return 1 }
   0
}

fn _insert_sorted(list items, str value) list {
   mut at = items.len
   items = items.append(value)
   while at > 0 && _compare_bytes(str(items.get(at - 1)), value) > 0 {
      items[at] = items.get(at - 1)
      at -= 1
   }
   items[at] = value
   items
}

fn relative_path(str value) str {
   "Normalize a relative publication path or return an empty string when unsafe."
   if value.len == 0 || value.len >= 4096 { return "" }
   def int first = load8(value, 0)
   def int last = load8(value, value.len - 1)
   if first == 47 || first == 92 || last == 47 || last == 92 { return "" }
   mut out = Builder(value.len + 1)
   mut int used = 0
   mut bool pending_slash = false
   mut bool overflow = false
   mut i = 0
   while i < value.len {
      mut int c = load8(value, i)
      if c == 92 { c = 47 }
      if c < 32 || c == 127 {
         overflow = true
         break
      }
      if c == 47 {
         if used > 0 { pending_slash = true }
      } else {
         if pending_slash {
            if used + 1 >= 4096 {
               overflow = true
               break
            }
            out = builder_append_byte(out, 47)
            used += 1
            pending_slash = false
         }
         if used + 1 >= 4096 {
            overflow = true
            break
         }
         out = builder_append_byte(out, c)
         used += 1
      }
      i += 1
   }
   def result = builder_to_str(out)
   builder_free(out)
   if overflow || result.len == 0 { return "" }
   mut int start = 0
   mut i = 0
   while i <= result.len {
      if i == result.len || load8(result, i) == 47 {
         def component = str._substr(result, start, i)
         if component == "." || component == ".." { return "" }
         start = i + 1
      }
      i += 1
   }
   result
}

fn asset_plan(list paths) list {
   "Validate, deduplicate and byte-sort relative asset paths; empty list rejects."
   mut seen = dict(128)
   mut ordered = []
   for path in paths {
      def value = relative_path(str(path))
      if value == "" || seen.contains(value) { return [] }
      seen[value] = true
      ordered = _insert_sorted(ordered, value)
   }
   ordered
}

fn publish_plan(list paths) list {
   "Validate and byte-sort the staged publication manifest."
   asset_plan(paths)
}

fn route_plan(str base, list paths) any {
   "Plan route and safe output paths; returns nil when any route is unsafe."
   mut planned = []
   for path in paths {
      def route = route_name(base, str(path))
      def safe = safe_path(route)
      if safe == "" { return nil }
      planned = planned.append([route, safe])
   }
   planned
}
