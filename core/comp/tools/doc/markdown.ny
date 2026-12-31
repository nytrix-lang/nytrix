;; Keywords: static site Markdown HTML renderer
;; Small deterministic Markdown renderer used by generated documentation pages.
;; References:
;; - core
;; - core.str
module core.comp.tools.doc.markdown(render_static, render_static_batch, summary)
use core
use core.str as str

fn _append_html_range(ptr out, str value, int start, int end) ptr {
   mut int i = start
   mut int plain_start = start
   while i < end {
      def int byte = load8(value, i)
      if byte == 38 || byte == 60 || byte == 62 || byte == 34 {
         if i > plain_start {
            out = str.builder_append(out, str._substr(value, plain_start, i))
         }
         if byte == 38 { out = str.builder_append(out, "&amp;") }
         elif byte == 60 { out = str.builder_append(out, "&lt;") }
         elif byte == 62 { out = str.builder_append(out, "&gt;") }
         else { out = str.builder_append(out, "&quot;") }
         plain_start = i + 1
      }
      i += 1
   }
   if end > plain_start {
      out = str.builder_append(out, str._substr(value, plain_start, end))
   }
   out
}

fn _append_html(ptr out, str value) ptr {
   _append_html_range(out, value, 0, value.len)
}

fn _external(str href) int {
   if href.len == 0 { return 0 }
   if href.len > 1 && load8(href, 0) == 47 && load8(href, 1) == 47 { return 1 }
   mut int i = 0
   while i < href.len {
      def int byte = load8(href, i)
      if byte == 58 { return 1 }
      if byte == 47 || byte == 35 || byte == 63 { return 0 }
      i += 1
   }
   0
}

fn _route_for(str base, str href) dict {
   if href.len == 0 || _external(href) != 0 { return {"found":false} }
   def int hash = str.find(href, "#")
   def int query = str.find(href, "?")
   mut int end = href.len
   if hash >= 0 && hash < end { end = hash }
   if query >= 0 && query < end { end = query }
   def str anchor = hash >= 0 ? str._substr(href, hash + 1, href.len) : ""
   mut str path = str._substr(href, 0, end)
   if path.len == 0 { return {"found":true, "route":base, "anchor":anchor} }
   path = str.str_replace(path, "\\", "/")
   while str.startswith(path, "./") { path = str._substr(path, 2, path.len) }
   while str.startswith(path, "/") { path = str._substr(path, 1, path.len) }
   if str.startswith(path, "etc/docs/") { path = str._substr(path, 10, path.len) }
   def bool source_markdown = str.endswith(path, ".md")
   if str.endswith(path, ".md") { path = str._substr(path, 0, path.len - 3) }
   elif str.endswith(path, ".html") { path = str._substr(path, 0, path.len - 5) }
   elif str.endswith(path, ".htm") { path = str._substr(path, 0, path.len - 4) }
   if !source_markdown && str.endswith(path, "/index") { path = str._substr(path, 0, path.len - 6) }
   def bool rooted = href.len > 0 && load8(href, 0) == 47 ||
   str.startswith(href, "etc/docs/") || str.startswith(path, "learn/") ||
   str.startswith(path, "spec/")
   mut str combined = path
   if !rooted && base.len > 0 {
      def int slash = str.find_last(base, "/")
      def str parent = slash >= 0 ? str._substr(base, 0, slash) : ""
      combined = parent.len > 0 ? parent + "/" + path : path
   }
   mut parts = []
   mut int part_count = 0
   def segments = str.split(combined, "/")
   for segment in segments {
      def str item = segment
      if item.len == 0 || item == "." { continue }
      if item == ".." {
         if part_count > 0 { part_count -= 1 }
      } else {
         if part_count < parts.len { parts[part_count] = item }
         else { parts = parts.append(item) }
         part_count += 1
      }
   }
   mut str route = ""
   mut int part_idx = 0
   while part_idx < part_count {
      def str part = parts.get(part_idx)
      if route.len > 0 { route += "/" }
      route += part
      part_idx += 1
   }
   {"found":true, "route":route, "anchor":anchor}
}

fn _href(str from, str to, str anchor) str {
   if str.startswith(to, "src/") || str.startswith(to, "core/") || str.startswith(to, "etc/") || str.startswith(to, "info/") || to == "LICENSE" {
      def int slash = str.find_last(to, "/")
      def str name = slash >= 0 ? str._substr(to, slash + 1, to.len) : to
      mut str kind = "tree"
      if str.find(name, ".") >= 0 { kind = "blob" }
      elif name == "LICENSE" { kind = "blob" }
      return "https://github.com/nytrix-lang/nytrix/" + kind + "/main/" +
      (str.startswith(to, "info/") ? "etc/docs/" : "") + to +
      (anchor.len > 0 ? "#" + anchor : "")
   }
   if from == to { return "#" + anchor }
   mut int depth = from.len > 0 ? 1 : 0
   mut int i = 0
   while i < from.len {
      if load8(from, i) == 47 { depth += 1 }
      i += 1
   }
   mut str result = ""
   while depth > 0 {
      result += "../"
      depth -= 1
   }
   result += to.len > 0 ? to : "."
   if result.len == 0 || load8(result, result.len - 1) != 47 { result += "/" }
   if anchor.len > 0 { result += "#" + anchor }
   result
}

fn _inline(str text, str route) str {
   mut ptr out = str.Builder(text.len + 32)
   mut int code = 0
   mut int i = 0
   while i < text.len {
      def int byte = load8(text, i)
      if byte == 10 || byte == 13 {
         out = str.builder_append(out, " ")
         i += 1
         if byte == 13 && i < text.len && load8(text, i) == 10 { i += 1 }
         while i < text.len && (load8(text, i) == 32 || load8(text, i) == 9) { i += 1 }
         continue
      }
      if byte == 92 && i + 1 < text.len {
         def int next = load8(text, i + 1)
         if next == 124 || (code == 0 && ((next >= 33 && next <= 47) || (next >= 58 && next <= 64) || (next >= 91 && next <= 96) || (next >= 123 && next <= 126))) {
            out = _append_html_range(out, text, i + 1, i + 2)
            i += 2
            continue
         }
      }
      if code == 0 && (byte == 42 || byte == 95) {
         mut int width = 1
         if i + 1 < text.len && load8(text, i + 1) == byte { width = 2 }
         mut int end = i + width
         while end < text.len {
            if load8(text, end) == byte && (width == 1 || (end + 1 < text.len && load8(text, end + 1) == byte)) { break }
            end += 1
         }
         if end < text.len {
            out = str.builder_append(out, width == 2 ? "<strong>" : "<em>")
            out = str.builder_append(out, _inline(str._substr(text, i + width, end), route))
            out = str.builder_append(out, width == 2 ? "</strong>" : "</em>")
            i = end + width
            continue
         }
      }
      if byte == 96 {
         out = str.builder_append(out, code != 0 ? "</code>" : "<code>")
         code = code == 0 ? 1 : 0
         i += 1
         continue
      }
      if code == 0 && byte == 91 {
         def int label_end = str.find(str._substr(text, i + 1, text.len), "](")
         if label_end >= 0 {
            def int close_label = i + 1 + label_end
            def int href_end = str.find(str._substr(text, close_label + 2, text.len), ")")
            if href_end >= 0 {
               def str label = str._substr(text, i + 1, close_label)
               def str href = str._substr(text, close_label + 2, close_label + 2 + href_end)
               mut str final_href = href
               if _external(href) == 0 {
                  def dict resolved = _route_for(route, href)
                  def str target_route = resolved.get("route", "")
                  def str target_anchor = resolved.get("anchor", "")
                  final_href = _href(route, target_route, target_anchor)
               }
               out = str.builder_append(out, "<a href=\"")
               out = _append_html(out, final_href)
               out = str.builder_append(out, _external(href) != 0 ? "\" rel=\"noopener noreferrer\">" : "\">")
               out = str.builder_append(out, _inline(label, route))
               out = str.builder_append(out, "</a>")
               i = close_label + 2 + href_end + 1
               continue
            }
         }
      }
      def int span_start = i
      i += 1
      while i < text.len {
         def int next_byte = load8(text, i)
         if next_byte == 10 || next_byte == 13 || next_byte == 96 || next_byte == 92 || (code == 0 && (next_byte == 91 || next_byte == 42 || next_byte == 95)) { break }
         i += 1
      }
      out = _append_html_range(out, text, span_start, i)
   }
   if code != 0 { out = str.builder_append(out, "</code>") }
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn _trim(str line) str {
   mut int start = 0
   mut int end = line.len
   while start < end && (load8(line, start) == 32 || load8(line, start) == 9 || load8(line, start) == 13) { start += 1 }
   while end > start && (load8(line, end - 1) == 32 || load8(line, end - 1) == 9 || load8(line, end - 1) == 13) { end -= 1 }
   str._substr(line, start, end)
}

fn _close(ptr out, int ul, int table) ptr {
   if ul != 0 { out = str.builder_append(out, "</ul>\n") }
   if table != 0 { out = str.builder_append(out, "</tbody></table>\n") }
   out
}

fn _table_row(ptr out, str line, str route) ptr {
   mut int i = 0
   while i < line.len {
      def int byte = load8(line, i)
      if byte != 124 && byte != 45 && byte != 58 && byte != 32 && byte != 9 { break }
      i += 1
   }
   if i == line.len { return out }
   out = str.builder_append(out, "<tr>")
   mut int start = load8(line, 0) == 124 ? 1 : 0
   while start < line.len {
      mut int end = start
      while end < line.len {
         if load8(line, end) == 92 && end + 1 < line.len {
            end += 2
            continue
         }
         if load8(line, end) == 124 { break }
         end += 1
      }
      mut int left = start
      mut int right = end
      while left < right && (load8(line, left) == 32 || load8(line, left) == 9) { left += 1 }
      while right > left && (load8(line, right - 1) == 32 || load8(line, right - 1) == 9) { right -= 1 }
      out = str.builder_append(out, "<td>")
      out = str.builder_append(out, _inline(str._substr(line, left, right), route))
      out = str.builder_append(out, "</td>")
      start = end < line.len ? end + 1 : end
   }
   str.builder_append(out, "</tr>\n")
}

fn _code_fence(ptr out, str line, int closing) ptr {
   if closing != 0 { return str.builder_append(out, "</code></pre>\n") }
   out = str.builder_append(out, "<pre><code")
   mut int start = 3
   while start < line.len && (load8(line, start) == 32 || load8(line, start) == 9) { start += 1 }
   mut int end = start
   while end < line.len {
      def int byte = load8(line, end)
      if _is_lang_byte(byte) == 0 { break }
      end += 1
   }
   if end > start {
      out = str.builder_append(out, " class=\"language-")
      out = _append_html(out, str._substr(line, start, end))
      out = str.builder_append(out, "\"")
   } else { out = str.builder_append(out, " class=\"language-ny\"") }
   str.builder_append(out, ">")
}

fn _is_lang_byte(int byte) int {
   if byte >= 65 && byte <= 90 { return 1 }
   if byte >= 97 && byte <= 122 { return 1 }
   if byte >= 48 && byte <= 57 { return 1 }
   if byte == 95 || byte == 45 { return 1 }
   return 0
}

fn _raw_html(str line) int {
   if str.startswith(line, "<div") { return 1 }
   if str.startswith(line, "</div>") { return 1 }
   if str.startswith(line, "<figure data-clip=") && str.endswith(line, "</figure>") { return 1 }
   if str.startswith(line, "<img ") { return 1 }
   if str.startswith(line, "<details>") { return 1 }
   if str.startswith(line, "</details>") { return 1 }
   if str.startswith(line, "<summary>") { return 1 }
   if str.startswith(line, "</summary>") { return 1 }
   return 0
}

fn _is_fence(str source, int start, int stop) int {
   if stop - start < 3 { return 0 }
   if load8(source, start) != 96 { return 0 }
   if load8(source, start + 1) != 96 { return 0 }
   if load8(source, start + 2) != 96 { return 0 }
   return 1
}

fn _heading_id(str text) str {
   mut ptr out = str.Builder(text.len + 1)
   mut int i = 0
   while i < text.len {
      def int byte = load8(text, i)
      if str.ascii_is_alnum(byte) || byte == 95 || byte == 45 || byte >= 128 {
         if byte >= 65 && byte <= 90 {
            out = str.builder_append_byte(out, byte + 32)
         } else { out = str.builder_append(out, str._substr(text, i, i + 1)) }
      } elif byte == 32 || byte == 9 { out = str.builder_append(out, "-") }
      i += 1
   }
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn _line(str line, str route, int ul, int table) dict {
   mut ptr out = str.Builder(128)
   if line.len == 0 {
      out = _close(out, ul, table)
      def str html = str.builder_to_str(out)
      str.builder_free(out)
      return {"html":html, "ul":0, "table":0}
   }
   if load8(line, 0) == 35 {
      out = _close(out, ul, table)
      mut int level = 0
      while level < line.len && load8(line, level) == 35 { level += 1 }
      if level < 1 { level = 1 }
      if level > 4 { level = 4 }
      mut int start = level
      while start < line.len && (load8(line, start) == 32 || load8(line, start) == 9) { start += 1 }
      def str tag = "h" + str(level)
      out = str.builder_append(out, "<" + tag + " id=\"" + _heading_id(str._substr(line, start, line.len)) + "\">")
      out = str.builder_append(out, _inline(str._substr(line, start, line.len), route))
      out = str.builder_append(out, "</" + tag + ">\n")
      def str html = str.builder_to_str(out)
      str.builder_free(out)
      return {"html":html, "ul":0, "table":0}
   }
   if line.len >= 2 && load8(line, 0) == 45 && (load8(line, 1) == 32 || load8(line, 1) == 9) {
      if table != 0 { out = str.builder_append(out, "</tbody></table>\n") }
      if ul == 0 { out = str.builder_append(out, "<ul>\n") }
      mut int start = 2
      while start < line.len && (load8(line, start) == 32 || load8(line, start) == 9) { start += 1 }
      out = str.builder_append(out, "<li>" + _inline(str._substr(line, start, line.len), route) + "</li>\n")
      def str html = str.builder_to_str(out)
      str.builder_free(out)
      return {"html":html, "ul":1, "table":0}
   }
   if load8(line, 0) == 124 {
      if ul != 0 { out = str.builder_append(out, "</ul>\n") }
      if table == 0 { out = str.builder_append(out, "<table><tbody>\n") }
      out = _table_row(out, line, route)
      def str html = str.builder_to_str(out)
      str.builder_free(out)
      return {"html":html, "ul":0, "table":1}
   }
   out = _close(out, ul, table)
   out = str.builder_append(out, "<p>" + _inline(line, route) + "</p>\n")
   def str html = str.builder_to_str(out)
   str.builder_free(out)
   {"html":html, "ul":0, "table":0}
}

fn _list_marker(str line) dict {
   mut int marker = 0
   mut int ordered = 0
   if line.len >= 2 && (load8(line, 0) == 45 || load8(line, 0) == 42) && (load8(line, 1) == 32 || load8(line, 1) == 9) {
      marker = 2
   } else {
      while marker < line.len && load8(line, marker) >= 48 && load8(line, marker) <= 57 { marker += 1 }
      if marker > 0 && marker + 1 < line.len && (load8(line, marker) == 46 || load8(line, marker) == 41) && (load8(line, marker + 1) == 32 || load8(line, marker + 1) == 9) {
         marker += 2
         ordered = 1
      } else { marker = 0 }
   }
   {"marker":marker, "ordered":ordered}
}

fn _render_quote(str line, str route, str markdown, int quote_block, int paragraph_start,
   int paragraph_end, int list_item, int ul, int ordered) dict {
   mut ptr out = str.Builder(128)
   def str quote_text = _trim(str._substr(line, 1, line.len))
   if quote_block == 0 {
      if paragraph_start >= 0 {
         out = str.builder_append(out, list_item != 0 ? "<li>" : "<p>")
         out = str.builder_append(out, _inline(str._substr(markdown, paragraph_start, paragraph_end), route))
         out = str.builder_append(out, list_item != 0 ? "</li>\n" : "</p>\n")
         paragraph_start = -1
         list_item = false
      }
      if ul != 0 {
         out = str.builder_append(out, ordered != 0 ? "</ol>\n" : "</ul>\n")
         ul = 0
      }
      mut int callout = 0
      if str.startswith(quote_text, "**Warning:**") { callout = 1 }
      elif str.startswith(quote_text, "**Note:**") { callout = 1 }
      elif str.startswith(quote_text, "**Tip:**") { callout = 1 }
      elif str.startswith(quote_text, "**Important:**") { callout = 1 }
      if callout != 0 {
         out = str.builder_append(out, "<blockquote class=\"callout\">\n")
      } else {
         out = str.builder_append(out, "<blockquote>\n")
      }
      quote_block = 1
   }
   out = str.builder_append(out, "<p>")
   out = str.builder_append(out, _inline(quote_text, route))
   out = str.builder_append(out, "</p>\n")
   def str html = str.builder_to_str(out)
   str.builder_free(out)
   {"html":html, "quote_block":quote_block, "paragraph_start":paragraph_start, "list_item":list_item, "ul":ul}
}

fn _render_static_finish(ptr out, str markdown, str route, int code, int quote_block,
   int paragraph_start, int paragraph_end, int list_item, int ul,
   int ordered, int table) str {
   if code != 0 { out = str.builder_append(out, "</code></pre>\n") }
   if quote_block != 0 { out = str.builder_append(out, "</blockquote>\n") }
   if paragraph_start >= 0 {
      out = str.builder_append(out, list_item != 0 ? "<li>" : "<p>")
      out = str.builder_append(out, _inline(str._substr(markdown, paragraph_start, paragraph_end), route))
      out = str.builder_append(out, list_item != 0 ? "</li>\n" : "</p>\n")
   }
   if ul != 0 {
      out = str.builder_append(out, ordered != 0 ? "</ol>\n" : "</ul>\n")
      ul = 0
   }
   out = _close(out, ul, table)
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn render_static(str markdown, str route) str {
   "Renders trusted documentation Markdown, including div, img, details, and summary HTML blocks. Not an HTML sanitizer."
   mut ptr out = str.Builder(markdown.len + 128)
   mut int code = 0
   mut int ul = 0
   mut int table = 0
   mut int comment = 0
   mut int ordered = 0
   mut int list_item = 0
   mut int quote_block = 0
   mut int paragraph_start = -1
   mut int paragraph_end = 0
   mut int start = 0
   mut int i = 0
   while i <= markdown.len {
      if i < markdown.len && load8(markdown, i) != 10 {
         i += 1
         continue
      }
      mut str line = str._substr(markdown, start, i)
      if str.endswith(line, "\r") { line = str._substr(line, 0, line.len - 1) }
      mut int content_start = start
      while content_start < i && (load8(markdown, content_start) == 32 || load8(markdown, content_start) == 9) { content_start += 1 }
      def int fence = _is_fence(markdown, content_start, i)
      if code != 0 && fence == 0 {
         out = _append_html(out, line)
         out = str.builder_append(out, "\n")
      } else {
         line = _trim(line)
         if comment != 0 || str.startswith(line, "<!--") {
            comment = str.find(line, "-->") < 0 ? 1 : 0
            start = i + 1
            i += 1
            continue
         }
         if str.startswith(line, ">") {
            def dict quote = _render_quote(line, route, markdown, quote_block,
               paragraph_start, paragraph_end, list_item, ul, ordered)
            out = str.builder_append(out, str(quote.get("html")))
            quote_block = int(quote.get("quote_block"))
            paragraph_start = int(quote.get("paragraph_start"))
            list_item = int(quote.get("list_item"))
            ul = int(quote.get("ul"))
            start = i + 1
            i += 1
            continue
         }
         if quote_block {
            out = str.builder_append(out, "</blockquote>\n")
            quote_block = 0
         }
         def dict item = _list_marker(line)
         def int marker = item.get("marker")
         def int next_ordered = item.get("ordered")
         def int raw = _raw_html(line)
         mut int boundary = 0
         if line.len == 0 { boundary = 1 }
         elif load8(line, 0) == 35 || load8(line, 0) == 124 { boundary = 1 }
         elif fence != 0 || marker > 0 || raw != 0 { boundary = 1 }
         if boundary != 0 && paragraph_start >= 0 {
            out = str.builder_append(out, list_item != 0 ? "<li>" : "<p>")
            out = str.builder_append(out, _inline(str._substr(markdown, paragraph_start, paragraph_end), route))
            out = str.builder_append(out, list_item != 0 ? "</li>\n" : "</p>\n")
            paragraph_start = -1
         }
         if marker > 0 {
            if table != 0 {
               out = str.builder_append(out, "</tbody></table>\n")
               table = 0
            }
            if ul != 0 && ordered != next_ordered {
               out = str.builder_append(out, ordered != 0 ? "</ol>\n" : "</ul>\n")
               ul = 0
            }
            ordered = next_ordered
            if ul == 0 {
               out = str.builder_append(out, ordered != 0 ? "<ol>\n" : "<ul>\n")
               ul = 1
            }
            list_item = 1
            paragraph_start = content_start + marker
            paragraph_end = i
         } elif boundary {
            if ul != 0 {
               out = str.builder_append(out, ordered != 0 ? "</ol>\n" : "</ul>\n")
               ul = 0
            }
            list_item = 0
            if raw != 0 {
               out = _close(out, ul, table)
               table = 0
               out = str.builder_append(out, line + "\n")
            } elif fence != 0 {
               out = _close(out, ul, table)
               table = 0
               out = _code_fence(out, line, code)
               code = code == 0 ? 1 : 0
            } else {
               def dict next = _line(line, route, ul, table)
               out = str.builder_append(out, str(next.get("html")))
               table = int(next.get("table"))
            }
         } else {
            if table != 0 {
               out = str.builder_append(out, "</tbody></table>\n")
               table = 0
            }
            if paragraph_start < 0 { paragraph_start = start }
            paragraph_end = i
         }
      }
      start = i + 1
      i += 1
   }
   _render_static_finish(out, markdown, route, code, quote_block, paragraph_start,
      paragraph_end, list_item, ul, ordered, table)
}

fn render_static_batch(any markdowns, any routes) any {
   "Renders parallel source and route lists in one compiler invocation."
   if !is_list(markdowns) || !is_list(routes) || markdowns.len != routes.len { return nil }
   mut results = []
   mut int i = 0
   while i < markdowns.len {
      def str markdown = markdowns.get(i)
      def str route = routes.get(i)
      results = results.append(render_static(markdown, route))
      i += 1
   }
   results
}

fn _summary_space(int byte) bool {
   byte == 32 || (byte >= 9 && byte <= 13)
}

fn summary(str markdown) str {
   "Returns the first plain prose line as a bounded page summary."
   mut int limit = markdown.len
   mut int scan = 0
   while scan < limit {
      if load8(markdown, scan) == 0 { limit = scan break }
      scan += 1
   }
   mut int in_code = 0
   mut int pos = 0
   while pos < limit {
      mut int next = pos
      while next < limit && load8(markdown, next) != 10 { next += 1 }
      mut int start = pos
      mut int stop = next
      while start < stop && _summary_space(load8(markdown, start)) { start += 1 }
      while stop > start && _summary_space(load8(markdown, stop - 1)) { stop -= 1 }
      if stop - start >= 3 && load8(markdown, start) == 96 &&
      load8(markdown, start + 1) == 96 && load8(markdown, start + 2) == 96 {
         in_code = in_code == 0 ? 1 : 0
      } elif in_code == 0 && stop > start && load8(markdown, start) != 35 &&
      load8(markdown, start) != 124 &&
      !(stop - start >= 4 && load8(markdown, start) == 60 &&
         load8(markdown, start + 1) == 33 && load8(markdown, start + 2) == 45 &&
         load8(markdown, start + 3) == 45) &&
      !(stop - start >= 2 && load8(markdown, start) == 45 &&
         load8(markdown, start + 1) == 32) {
         mut ptr out = str.Builder(190)
         mut int bracket = 0
         mut int paren = 0
         mut int i = start
         mut int written = 0
         while i < stop && written < 190 {
            def int byte = load8(markdown, i)
            i += 1
            if byte == 91 { bracket = 1 continue }
            if byte == 93 { bracket = 0 continue }
            if bracket == 0 && byte == 40 { paren = 1 continue }
            if paren != 0 {
               if byte == 41 { paren = 0 }
               continue
            }
            if byte == 96 || byte == 42 || byte == 95 || byte == 126 { continue }
            out = str.builder_append_byte(out, byte)
            written += 1
         }
         if written > 0 {
            def str result = str.builder_to_str(out)
            str.builder_free(out)
            return result
         }
         str.builder_free(out)
         return "Nytrix documentation page."
      }
      if next >= limit { break }
      pos = next + 1
   }
   "Nytrix documentation page."
}
