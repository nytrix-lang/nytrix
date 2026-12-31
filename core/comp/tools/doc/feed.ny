;; Keywords: documentation static site rss feed xml
;; Pure renderer for the generated documentation RSS feed.
;; The native host supplies sorted metadata, summaries and formatted dates.
module core.comp.tools.doc.feed(render)
use core
use core.str as str
use core.comp.tools.doc.route as doc_route

fn _esc(ptr out, str value) ptr {
   mut int i = 0
   while i < value.len {
      def int byte = load8(value, i)
      if byte == 38 { out = str.builder_append(out, "&amp;") }
      elif byte == 60 { out = str.builder_append(out, "&lt;") }
      elif byte == 62 { out = str.builder_append(out, "&gt;") }
      elif byte == 34 { out = str.builder_append(out, "&quot;") }
      else { out = str.builder_append_byte(out, byte) }
      i += 1
   }
   out
}

fn _site_url(str site, str rel) str {
   if site.len == 0 {
      mut int start = 0
      while start < rel.len && load8(rel, start) == 47 { start += 1 }
      return start < rel.len ? str._substr(rel, start, rel.len) : ""
   }
   mut ptr out = str.Builder(site.len + rel.len + 2)
   out = str.builder_append(out, site)
   if load8(site, site.len - 1) != 47 {
      out = str.builder_append_byte(out, 47)
   }
   mut int start = 0
   while start < rel.len && load8(rel, start) == 47 { start += 1 }
   if start < rel.len {
      out = str.builder_append(out, str._substr(rel, start, rel.len))
   }
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn _doc_url(str site, str route) str {
   if site.len > 0 {
      return _site_url(site, route + "/")
   }
   if route.len > 0 { return route + "/" }
   "."
}

fn _item(ptr out, str title, str link, str description, str category,
   str date) ptr {
   out = str.builder_append(out, "    <item>\n      <title>")
   out = _esc(out, title)
   out = str.builder_append(out, "</title>\n      <link>")
   out = _esc(out, link)
   out = str.builder_append(out, "</link>\n      <guid isPermaLink=\"true\">")
   out = _esc(out, link)
   out = str.builder_append(out, "</guid>\n      <pubDate>")
   out = _esc(out, date)
   out = str.builder_append(out, "</pubDate>\n")
   if category.len > 0 {
      out = str.builder_append(out, "      <category>")
      out = _esc(out, category)
      out = str.builder_append(out, "</category>\n")
   }
   out = str.builder_append(out, "      <description>")
   out = _esc(out, description)
   out = str.builder_append(out, "</description>\n    </item>\n")
   out
}

fn render(str site, str latest_date, list docs) str {
   "Render the documentation RSS feed from prepared metadata rows."
   def str root_url = site.len > 0 ? _site_url(site, "") : "."
   def str api_url = _site_url(site, "api/")
   mut str feed_url = _site_url(site, "feed.xml")
   if feed_url.len == 0 { feed_url = "feed.xml" }
   mut int capacity = 4096 + root_url.len + api_url.len + feed_url.len
   for row in docs {
      def str route = str(row[0])
      capacity += route.len * 2 + str(row[1]).len * 2 +
      str(row[2]).len * 2 + str(row[3]).len + 512
   }
   mut ptr out = str.Builder(capacity)
   out = str.builder_append(out,
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<rss version=\"2.0\" " +
      "xmlns:atom=\"http://www.w3.org/2005/Atom\">\n  <channel>\n" +
      "    <title>Nytrix RSS feed</title>\n    <link>")
   out = _esc(out, root_url)
   out = str.builder_append(out,
      "</link>\n    <description>Nytrix updates: documentation, release " +
      "notes, and API index changes.</description>\n    <language>en</language>\n" +
      "    <generator>ny tools web</generator>\n" +
      "    <docs>https://www.rssboard.org/rss-specification</docs>\n" +
      "    <ttl>60</ttl>\n    <lastBuildDate>")
   out = _esc(out, latest_date)
   out = str.builder_append(out, "</lastBuildDate>\n    <pubDate>")
   out = _esc(out, latest_date)
   out = str.builder_append(out, "</pubDate>\n    <atom:link href=\"")
   out = _esc(out, feed_url)
   out = str.builder_append(out,
      "\" rel=\"self\" type=\"application/rss+xml\" />\n")
   out = _item(out, "Nytrix Manual", root_url,
      "Nytrix manual, specification, examples, and source-linked API reference.",
      "Documentation", latest_date)
   for row in docs {
      def str route = str(row[0])
      def str title = str(row[1])
      def str summary = str(row[2])
      def str date = str(row[3])
      out = _item(out, title, _doc_url(site, route), summary,
         doc_route.feed_category(1, route), date)
   }
   out = _item(out, "Nytrix Standard Library API", api_url,
      "Source-linked map for the bundled standard library.", "API",
      latest_date)
   out = str.builder_append(out, "  </channel>\n</rss>\n")
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

#main {
   def str plain = render("", "Thu, 01 Jan 1970 00:00:00 GMT", [
         ["learn/demo", "Demo <&>", "Summary \"quoted\"", "Thu, 01 Jan 1970 00:00:00 GMT"],
         ["spec/api", "API", "Spec summary", "Thu, 01 Jan 1970 00:00:00 GMT"]
      ])
   assert(str.str_contains(plain, "<link>.</link>"),
      "uses a local root link without a site URL")
   assert(str.str_contains(plain,
         "<link>learn/demo/</link>\n      <guid isPermaLink=\"true\">learn/demo/</guid>"),
      "renders local documentation links")
   assert(str.str_contains(plain,
         "<title>Demo &lt;&amp;&gt;</title>"), "escapes XML titles")
   assert(str.str_contains(plain,
         "<description>Summary &quot;quoted&quot;</description>"),
      "escapes XML descriptions")
   assert(str.str_contains(plain, "<category>Learn</category>"),
      "classifies learn routes")
   assert(str.str_contains(plain, "<category>Specification</category>"),
      "classifies spec routes")
   assert(str.str_contains(plain, "<link>api/</link>"),
      "renders the local API link")
   def str hosted = render("https://example.test", "Thu, 01 Jan 1970 00:00:00 GMT", [
         ["learn/demo", "Demo", "Summary", "Thu, 01 Jan 1970 00:00:00 GMT"]
      ])
   assert(str.str_contains(hosted,
         "<link>https://example.test/</link>"), "normalizes the hosted root URL")
   assert(str.str_contains(hosted,
         "<link>https://example.test/learn/demo/</link>"),
      "resolves hosted page URLs")
   assert(str.str_contains(hosted,
         "<atom:link href=\"https://example.test/feed.xml\""),
      "resolves the self feed URL")
   assert(str.str_contains(hosted,
         "<link>https://example.test/api/</link>"), "resolves the API URL")
   print("core.comp.tools.doc.feed tests passed")
}
