;; Keywords: documentation route href static site
;; Pure route, href and feed-category helpers for the static documentation site.
;; References:
;; - core
;; - core.str
module core.comp.tools.doc.route(safe_path, href_is_external, route_from_href,
   static_href, feed_category)
use core
use core.str as str

fn _starts(str s, str prefix) bool {
   if prefix.len > s.len { return false }
   mut i = 0
   while i < prefix.len {
      if load8(s, i) != load8(prefix, i) { return false }
      i += 1
   }
   true
}

fn _ends(str s, str suffix) bool {
   if suffix.len > s.len { return false }
   mut i = 0
   def int start = s.len - suffix.len
   while i < suffix.len {
      if load8(s, start + i) != load8(suffix, i) { return false }
      i += 1
   }
   true
}

fn _find_byte(str s, int ch) int {
   mut i = 0
   while i < s.len {
      if load8(s, i) == ch { return i }
      i += 1
   }
   -1
}

fn _last_byte(str s, int ch) int {
   mut found = -1
   mut i = 0
   while i < s.len {
      if load8(s, i) == ch { found = i }
      i += 1
   }
   found
}

fn _replace_backslashes(str s) str {
   mut out = Builder(s.len + 1)
   mut i = 0
   while i < s.len {
      def int c = load8(s, i)
      out = builder_append_byte(out, c == 92 ? 47 : c)
      i += 1
   }
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn safe_path(str route) str {
   "Sanitize a logical documentation route into a relative output path."
   mut out = Builder(route.len + 1)
   mut int used = 0
   mut bool pending_slash = false
   mut bool overflow = false
   mut i = 0
   while i < route.len {
      def int c = load8(route, i)
      mut int ch = 45
      if (c >= 48 && c <= 57) || (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) || c == 95 || c == 45 {
         ch = c
      } elif c == 47 || c == 92 {
         ch = 47
      }
      if used + 1 >= 4096 { overflow = true break }
      if ch == 47 {
         if used > 0 { pending_slash = true }
      } else {
         if pending_slash {
            if used + 1 >= 4096 { overflow = true break }
            out = builder_append_byte(out, 47)
            used += 1
            pending_slash = false
         }
         out = builder_append_byte(out, ch)
         used += 1
      }
      i += 1
   }
   def result = builder_to_str(out)
   builder_free(out)
   if overflow || result.len == 0 || str.find(result, "..") >= 0 { return "" }
   result
}

fn href_is_external(str href) int {
   "Report whether an href carries a scheme or protocol-relative authority."
   if href.len > 1 && load8(href, 0) == 47 && load8(href, 1) == 47 { return 1 }
   mut i = 0
   while i < href.len {
      def int c = load8(href, i)
      if c == 58 { return 1 }
      if c == 47 || c == 35 || c == 63 { return 0 }
      i += 1
   }
   0
}

fn route_from_href(str base_route, str href) list {
   "Resolve a relative or root documentation href to a route and suffix."
   if href.len == 0 || href_is_external(href) != 0 { return ["0", "", ""] }
   mut int path_n = href.len
   def int hash = _find_byte(href, 35)
   def int query = _find_byte(href, 63)
   if hash >= 0 && hash < path_n { path_n = hash }
   if query >= 0 && query < path_n { path_n = query }
   if path_n >= 4096 || (path_n == 0 && base_route.len >= 4096) { return ["0", "", ""] }
   def suffix = path_n < href.len
   ? str._substr(href, path_n, href.len) : ""
   if path_n == 0 {
      return ["1", base_route.len > 0 ? base_route : "", suffix]
   }
   mut path = _replace_backslashes(str._substr(href, 0, path_n))
   mut int start = 0
   while start < path.len &&
   (start + 2 <= path.len && load8(path, start) == 46 &&
      load8(path, start + 1) == 47) {
      start += 2
   }
   while start < path.len && load8(path, start) == 47 { start += 1 }
   if start + 9 <= path.len && _starts(str._substr(path, start, path.len), "etc/docs/") {
      start += 9
   }
   mut path_start = str._substr(path, start, path.len)
   def int dot = _last_byte(path_start, 46)
   mut bool source_markdown = false
   if dot >= 0 {
      def ext = str._substr(path_start, dot, path_start.len)
      source_markdown = ext == ".md"
      if source_markdown || ext == ".html" || ext == ".htm" {
         path_start = str._substr(path_start, 0, dot)
      }
   }
   if !source_markdown && path_start.len >= 6 && _ends(path_start, "/index") {
      path_start = str._substr(path_start, 0, path_start.len - 6)
   }
   mut combined = ""
   def bool root_doc_path = _starts(path_start, "learn/") ||
   _starts(path_start, "spec/")
   if load8(href, 0) != 47 && !_starts(href, "etc/docs/") &&
   !root_doc_path && base_route.len > 0 {
      combined = base_route
      def int slash = _last_byte(combined, 47)
      if slash >= 0 {
         combined = str._substr(combined, 0, slash)
      } else {
         combined = ""
      }
   }
   def sep = combined.len > 0 && path_start.len > 0 ? 1 : 0
   if combined.len + sep + path_start.len >= 4096 { return ["0", "", ""] }
   mut out = Builder(combined.len + path_start.len + 2)
   if combined.len > 0 {
      out = builder_append(out, combined)
      if path_start.len > 0 { out = builder_append_byte(out, 47) }
   }
   out = builder_append(out, path_start)
   def joined = builder_to_str(out)
   builder_free(out)
   mut parts = []
   mut token_start = 0
   mut i = 0
   while i <= joined.len {
      if i == joined.len || load8(joined, i) == 47 {
         if i > token_start {
            def token = str._substr(joined, token_start, i)
            if token != "." {
               if token == ".." {
                  if parts.len > 0 { parts = parts.slice(0, parts.len - 1) }
               } else {
                  if parts.len >= 128 { return ["0", "", ""] }
                  parts = parts.append(token)
               }
            }
         }
         token_start = i + 1
      }
      i += 1
   }
   mut route = Builder(joined.len + 1)
   mut k = 0
   while k < parts.len {
      if k > 0 { route = builder_append_byte(route, 47) }
      route = builder_append(route, str(parts[k]))
      k += 1
   }
   def route_text = builder_to_str(route)
   builder_free(route)
   ["1", route_text, suffix]
}

fn static_href(int has_to, str from_route, str to_route, int has_suffix,
   str suffix) str {
   "Render a static-site href for a target documentation route."
   if has_to == 0 { return "" }
   def effective_suffix = has_suffix != 0 ? suffix : ""
   if _starts(to_route, "src/") || _starts(to_route, "core/") ||
   _starts(to_route, "etc/") || _starts(to_route, "info/") ||
   to_route == "LICENSE" {
      def int slash = _last_byte(to_route, 47)
      def name = slash >= 0 ? str._substr(to_route, slash + 1, to_route.len)
      : to_route
      mut out = Builder(to_route.len + effective_suffix.len + 96)
      out = builder_append(out, _find_byte(name, 46) >= 0 || name == "LICENSE"
         ? "https://github.com/nytrix-lang/nytrix/blob/main/"
         : "https://github.com/nytrix-lang/nytrix/tree/main/")
      if _starts(to_route, "info/") { out = builder_append(out, "etc/docs/") }
      out = builder_append(out, to_route)
      if has_suffix != 0 { out = builder_append(out, effective_suffix) }
      def result = builder_to_str(out)
      builder_free(out)
      return result
   }
   if from_route == to_route {
      return effective_suffix.len > 0 ? effective_suffix : "#"
   }
   mut int depth = 0
   if from_route.len > 0 {
      depth = 1
      mut i = 0
      while i < from_route.len {
         if load8(from_route, i) == 47 { depth += 1 }
         i += 1
      }
   }
   mut out = Builder(from_route.len + to_route.len + effective_suffix.len + 8)
   mut i = 0
   while i < depth {
      out = builder_append(out, "../")
      i += 1
   }
   out = builder_append(out, to_route.len > 0 ? to_route : ".")
   def partial = builder_to_str(out)
   if partial.len == 0 || load8(partial, partial.len - 1) != 47 {
      out = builder_append_byte(out, 47)
   }
   if has_suffix != 0 { out = builder_append(out, effective_suffix) }
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn feed_category(int has_route, str route) str {
   "Classify a documentation route for the RSS feed."
   if has_route == 0 { return "Documentation" }
   if _starts(route, "learn/") { return "Learn" }
   if _starts(route, "spec/") { return "Specification" }
   "Project"
}
