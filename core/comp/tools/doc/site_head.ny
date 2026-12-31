;; Keywords: documentation static site seo open graph json-ld html
;; Pure renderer for the main documentation site head metadata.
;; The native host still collects document metadata and writes the page.
module core.comp.tools.doc.site_head(render)
use core
use core.str as str
use core.comp.tools.records as records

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

fn _json(ptr out, str value) ptr {
   def str quoted = records.quote(value)
   mut int i = 0
   while i < quoted.len {
      def int byte = load8(quoted, i)
      if byte == 60 { out = str.builder_append(out, "\\u003c") }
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

fn _starts(str value, str prefix) bool {
   if prefix.len > value.len { return false }
   mut int i = 0
   while i < prefix.len {
      if load8(value, i) != load8(prefix, i) { return false }
      i += 1
   }
   true
}

fn _open_graph(ptr out, str site, str root_url, str logo_url,
   str feed_url) ptr {
   if site.len == 0 {
      return str.builder_append(out,
         "    <link rel=\"alternate\" type=\"application/rss+xml\" " +
         "title=\"Nytrix RSS feed\" href=\"feed.xml\" />\n")
   }
   out = str.builder_append(out, "    <link rel=\"canonical\" href=\"")
   out = _esc(out, root_url)
   out = str.builder_append(out, "\" />\n    <meta property=\"og:url\" content=\"")
   out = _esc(out, root_url)
   out = str.builder_append(out, "\" />\n    <meta property=\"og:image\" content=\"")
   out = _esc(out, logo_url)
   out = str.builder_append(out,
      "\" />\n    <meta property=\"og:image:secure_url\" content=\"")
   out = _esc(out, logo_url)
   out = str.builder_append(out,
      "\" />\n    <meta property=\"og:image:width\" content=\"1200\" />\n" +
      "    <meta property=\"og:image:height\" content=\"630\" />\n" +
      "    <meta name=\"twitter:image\" content=\"")
   out = _esc(out, logo_url)
   out = str.builder_append(out,
      "\" />\n    <link rel=\"sitemap\" type=\"application/xml\" " +
      "href=\"sitemap.xml\" />\n")
   out = str.builder_append(out,
      "    <link rel=\"alternate\" type=\"application/rss+xml\" " +
      "title=\"Nytrix RSS feed\" href=\"")
   out = _esc(out, feed_url)
   out = str.builder_append(out, "\" />\n")
   out
}

fn _ld_json(ptr out, str site, str doc_url, list docs) ptr {
   out = str.builder_append(out,
      "    <script type=\"application/ld+json\">\n        {\n" +
      "            \"@context\": \"https://schema.org\",\n" +
      "            \"@graph\": [\n" +
      "                {\n" +
      "                    \"@type\": \"WebSite\",\n" +
      "                    \"@id\": ")
   out = _json(out, doc_url)
   out = str.builder_append(out,
      ",\n                    \"name\": \"Nytrix Lang\",\n" +
      "                    \"headline\": \"Nytrix native programming " +
      "language manual\",\n" +
      "                    \"description\": \"Nytrix language manual, " +
      "quick start, examples, standard library API reference, and " +
      "local documentation search.\",\n" +
      "                    \"url\": ")
   out = _json(out, doc_url)
   out = str.builder_append(out,
      ",\n                    \"sameAs\": [")
   out = _json(out, "https://discord.gg/XQDR6DZWb")
   out = str.builder_append(out, ", ")
   out = _json(out, "https://mastodon.social/@nytrix")
   out = str.builder_append(out, "]")
   out = str.builder_append(out,
      ",\n                    \"about\": [\"native programming language\", " +
      "\"compiler\", \"compile-time execution\", \"native FFI\", \"C ABI\", " +
      "\"standard library\", \"networking\", \"native FFI\", \"parsing\"],\n" +
      "                    \"hasPart\": [")
   mut bool first_part = true
   for row in docs {
      def str route = str(row[0])
      if _starts(route, "info/") { continue }
      if !first_part { out = str.builder_append(out, ",") }
      first_part = false
      out = str.builder_append(out,
         "\n                        {\"@type\":\"WebPage\",\"name\":")
      out = _json(out, str(row[1]))
      out = str.builder_append(out, ",\"url\":")
      out = _json(out, _doc_url(site, route))
      out = str.builder_append(out, "}")
   }
   if docs.len > 0 {
      out = str.builder_append(out, "\n                    ")
   }
   out = str.builder_append(out,
      "],\n                    \"potentialAction\": {\n" +
      "                        \"@type\": \"SearchAction\",\n" +
      "                        \"target\": ")
   out = _json(out, site.len > 0 ? _site_url(site, "?q={search_term_string}")
      : "?q={search_term_string}")
   out = str.builder_append(out,
      ",\n                        \"query-input\": \"required " +
      "name=search_term_string\"\n" +
      "                    }\n" +
      "                },\n" +
      "                {\n" +
      "                    \"@type\": \"SoftwareSourceCode\",\n" +
      "                    \"name\": \"Nytrix\",\n" +
      "                    \"codeRepository\": ")
   out = _json(out, "https://github.com/nytrix-lang/nytrix")
   out = str.builder_append(out,
      ",\n                    \"programmingLanguage\": \"Nytrix\",\n" +
      "                    \"license\": " +
      "\"https://opensource.org/licenses/MIT\",\n" +
      "                    \"runtimePlatform\": [\"Linux\", \"macOS\", " +
      "\"Windows\"],\n" +
      "                    \"description\": \"Nytrix is a compact native " +
      "programming language with compile-time execution, native FFI, OS APIs, " +
      "networking, parsing, UI, and source-linked documentation.\"\n" +
      "                },\n" +
      "                {\n" +
      "                    \"@type\": \"TechArticle\",\n" +
      "                    \"name\": \"Nytrix Documentation\",\n" +
      "                    \"url\": ")
   out = _json(out, doc_url)
   out = str.builder_append(out,
      ",\n                    \"isPartOf\": {\"@id\": ")
   out = _json(out, doc_url)
   out = str.builder_append(out,
      "}\n                }\n            ]\n        }\n    </script>\n")
   out
}

fn render(str site, list docs) str {
   "Render the main documentation site SEO and structured-data head."
   def str root_url = site.len > 0 ? _site_url(site, "") : ""
   def str logo_url = site.len > 0 ? _site_url(site, "og.png") : ""
   def str feed_url = site.len > 0 ? _site_url(site, "feed.xml") : ""
   mut ptr out = str.Builder(8192 + site.len * 4 + docs.len * 128)
   out = _open_graph(out, site, root_url, logo_url, feed_url)
   for row in docs {
      def str route = str(row[0])
      def str title = str(row[1])
      if route.len == 0 || title.len == 0 || _starts(route, "info/") {
         continue
      }
      def str rel = _starts(route, "learn/") || _starts(route, "spec/")
      ? "help" : "section"
      out = str.builder_append(out, "    <link rel=\"")
      out = str.builder_append(out, rel)
      out = str.builder_append(out, "\" href=\"")
      out = _esc(out, _doc_url(site, route))
      out = str.builder_append(out, "\" title=\"")
      out = _esc(out, title)
      out = str.builder_append(out, "\" />\n")
   }
   def str doc_url = root_url.len > 0 ? root_url
   : "https://github.com/nytrix-lang/nytrix"
   out = _ld_json(out, site, doc_url, docs)
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

#main {
   def list docs = [
      ["learn/demo", "Demo <&> \"quoted\""],
      ["spec/api", "API"],
      ["info/manual", "Info"]
   ]
   def str local = render("", docs)
   assert(str.str_contains(local,
         "<link rel=\"alternate\" type=\"application/rss+xml\" " +
         "title=\"Nytrix RSS feed\" href=\"feed.xml\" />\n"),
      "uses the local feed link")
   assert(!str.str_contains(local, "rel=\"canonical\""),
      "omits canonical links without a site URL")
   assert(str.str_contains(local,
         "<link rel=\"help\" href=\"learn/demo/\" " +
         "title=\"Demo &lt;&amp;&gt; &quot;quoted&quot;\" />\n"),
      "renders escaped local help links")
   assert(!str.str_contains(local, "info/manual"),
      "skips info manuals in document links")
   assert(str.str_contains(local, "\"url\":\"learn/demo/\""),
      "includes local pages in structured data")
   assert(str.str_contains(local,
         "\"@id\": \"https://github.com/nytrix-lang/nytrix\""),
      "falls back to the repository URL without a site")
   def str hosted = render("https://example.test", docs)
   assert(str.str_contains(hosted,
         "<link rel=\"canonical\" href=\"https://example.test/\" />\n"),
      "emits canonical URLs for hosted sites")
   assert(str.str_contains(hosted,
         "<meta property=\"og:image\" content=\"https://example.test/og.png\" />"),
      "emits hosted Open Graph images")
   assert(str.str_contains(hosted,
         "<link rel=\"alternate\" type=\"application/rss+xml\" " +
         "title=\"Nytrix RSS feed\" href=\"https://example.test/feed.xml\" />\n"),
      "emits the hosted feed link")
   assert(str.str_contains(hosted,
         "<link rel=\"help\" href=\"https://example.test/learn/demo/\" "),
      "resolves hosted document links")
   assert(str.str_contains(hosted,
         "\"target\": \"https://example.test/?q={search_term_string}\""),
      "escapes the hosted search target in JSON")
   assert(str.str_contains(hosted, "\"url\":\"https://example.test/spec/api/\""),
      "resolves hosted structured-data page URLs")
   assert(str.str_contains(hosted,
         "\"name\":\"Demo \\u003c&> \\\"quoted\\\"\""),
      "escapes script-embedded JSON titles")
   print("core.comp.tools.doc.site_head tests passed")
}
