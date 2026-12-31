;; Keywords: documentation static site sitemap robots seo text
;; Pure renderers for generated static documentation text artifacts.
;; The native host still decides output paths, site presence and writes files.
module core.comp.tools.doc.seo_files(sitemap, robots, site_txt)
use core
use core.str as str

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

fn _basename_has_dot(str rel) bool {
   mut int slash = -1
   mut int i = 0
   while i < rel.len {
      if load8(rel, i) == 47 { slash = i }
      i += 1
   }
   mut int dot = slash + 1
   while dot < rel.len {
      if load8(rel, dot) == 46 { return true }
      dot += 1
   }
   false
}

fn sitemap(str site, list entries) str {
   "Render the static XML sitemap for the configured site URL."
   mut int capacity = 512 + site.len
   for row in entries {
      capacity += str(row[0]).len * 2 + site.len * 2 + str(row[1]).len + 128
   }
   mut ptr out = str.Builder(capacity)
   out = str.builder_append(out,
      "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<urlset " +
      "xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n")
   for row in entries {
      def str rel = str(row[0])
      def str priority = str(row[1])
      mut str loc = _site_url(site, rel)
      if loc.len > 0 && load8(loc, loc.len - 1) != 47 &&
      !_basename_has_dot(rel) {
         loc += "/"
      }
      out = str.builder_append(out, "  <url><loc>")
      out = _esc(out, loc)
      out = str.builder_append(out,
         "</loc><changefreq>weekly</changefreq><priority>")
      out = str.builder_append(out, priority)
      out = str.builder_append(out, "</priority></url>\n")
   }
   out = str.builder_append(out, "</urlset>\n")
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn robots(str site) str {
   "Render robots.txt with the sitemap location for the configured site URL."
   def str url = _site_url(site, "sitemap.xml")
   "User-agent: *\nAllow: /\nSitemap: " + url + "\n"
}

fn site_txt(str has_site, str site, str doc_count) str {
   "Render the compact static site summary text."
   "Nytrix Lang native programming language documentation\n" +
   "URL: " + (has_site != "0" ? site : "local") + "\n" +
   "Docs pages: " + doc_count + "\n" +
   "API index: source-linked\n" +
   "RSS feed: feed.xml\n" +
   "Discord: https://discord.gg/XQDR6DZWb\n" +
   "Mastodon: https://mastodon.social/@nytrix\n"
}

#main {
   def str map = sitemap("https://example.test", [
         ["", "1.0"],
         ["learn/demo", "0.84"],
         ["feed.xml", "0.5"]
      ])
   assert(str.str_contains(map,
         "<urlset xmlns=\"http://www.sitemaps.org/schemas/sitemap/0.9\">\n"),
      "keeps the sitemap header")
   assert(str.str_contains(map,
         "  <url><loc>https://example.test/</loc><changefreq>weekly</changefreq><priority>1.0</priority></url>\n"),
      "renders the site root without a duplicate slash")
   assert(str.str_contains(map,
         "  <url><loc>https://example.test/learn/demo/</loc><changefreq>weekly</changefreq><priority>0.84</priority></url>\n"),
      "adds a slash to directory routes")
   assert(str.str_contains(map,
         "  <url><loc>https://example.test/feed.xml</loc><changefreq>weekly</changefreq><priority>0.5</priority></url>\n"),
      "keeps file routes without a trailing slash")
   def str escaped = sitemap("https://example.test", [["a&b", "0.7"]])
   assert(str.str_contains(escaped,
         "<loc>https://example.test/a&amp;b/</loc>"),
      "escapes sitemap locations")
   assert(robots("https://example.test") ==
      "User-agent: *\nAllow: /\nSitemap: https://example.test/sitemap.xml\n",
      "renders robots.txt")
   assert(site_txt("0", "", "3") ==
      "Nytrix Lang native programming language documentation\n" +
      "URL: local\nDocs pages: 3\nAPI index: source-linked\n" +
      "RSS feed: feed.xml\nDiscord: https://discord.gg/XQDR6DZWb\n" +
      "Mastodon: https://mastodon.social/@nytrix\n",
      "renders local site.txt")
   assert(str.str_contains(site_txt("1", "https://example.test", "8"),
         "URL: https://example.test\nDocs pages: 8\n"),
      "renders hosted site.txt")
   print("core.comp.tools.doc.seo_files tests passed")
}
