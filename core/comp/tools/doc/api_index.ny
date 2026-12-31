;; Keywords: documentation static site api index html
;; Pure renderer for the generated Standard Library API index page.
;; The native host still parses docs_json, sorts modules and writes outputs.
module core.comp.tools.doc.api_index(render, modules_txt)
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

fn _footer(ptr out, str feed) ptr {
   out = str.builder_append(out,
      "<footer class=\"site-end\" aria-label=\"Nytrix feeds and social " +
      "links\"><div class=\"site-end-head\"><h2>Updates</h2><p>Reader-ready " +
      "RSS for docs, release notes, and API changes.</p></div><nav " +
      "class=\"site-links\" aria-label=\"Nytrix social links\"><a " +
      "class=\"primary\" href=\"")
   out = _esc(out, feed.len > 0 ? feed : "feed.xml")
   out = str.builder_append(out,
      "\" rel=\"noopener noreferrer\" title=\"Open RSS feed\">RSS</a>" +
      "<a href=\"https://discord.gg/XQDR6DZWb\" target=\"_blank\" " +
      "rel=\"me noopener noreferrer\" title=\"Open Discord\">Discord</a>" +
      "<a href=\"https://mastodon.social/@nytrix\" target=\"_blank\" " +
      "rel=\"me noopener noreferrer\" title=\"Open Mastodon\">Mastodon</a>" +
      "</nav></footer>")
   out
}

fn render(str has_site, str api_url, str feed, list names) str {
   "Render the complete static Standard Library API index page."
   def bool site = has_site != "0"
   mut int capacity = 8192 + api_url.len + feed.len
   for name in names {
      capacity += str(name).len * 2 + 64
   }
   mut ptr out = str.Builder(capacity)
   out = str.builder_append(out,
      "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta " +
      "name=\"viewport\" content=\"width=device-width,initial-scale=1\"><meta " +
      "name=\"robots\" content=\"index,follow\">" +
      "<title>Nytrix - Standard Library API</title><meta " +
      "name=\"description\" content=\"Source-linked Nytrix " +
      "standard library reference for core APIs, OS integration, " +
      "native FFI, networking, parsers, math, media, and UI.\">")
   if site {
      out = str.builder_append(out, "<link rel=\"canonical\" href=\"")
      out = _esc(out, api_url)
      out = str.builder_append(out, "\">")
   }
   out = str.builder_append(out,
      "<link rel=\"alternate\" type=\"application/rss+xml\" " +
      "title=\"Nytrix RSS feed\" href=\"")
   out = _esc(out, feed.len > 0 ? feed : "feed.xml")
   out = str.builder_append(out, "\">")
   out = str.builder_append(out,
      "<style>:root{color-scheme:dark}body{margin:0;background:#000;color:#" +
      "f5f5f6;font:15px/1.58 " +
      "system-ui,-apple-system,Segoe " +
      "UI,sans-serif}body:before{content:\"\";position:fixed;inset:0;pointer-" +
      "events:none;" +
      "background:linear-gradient(90deg,rgba(182,160,255,.01) 1px,transparent " +
      "1px),linear-gradient(180deg,rgba(182,160,255,.007) 1px,transparent 1px);" +
      "background-size:48px 48px}main{max-width:980px;margin:0 " +
      "auto;padding:34px 16px 68px;position:relative}" +
      "a{color:#8ccfff;text-decoration:none;border-bottom:1px solid " +
      "rgba(182,160,255,.22)}h1{font-size:31px;line-height:1.15;margin:0 0 " +
      "12px}" +
      "p{color:#808087}ul{columns:3;column-gap:28px;padding-left:18px}li{break-" +
      "inside:avoid;margin:3px 0;color:#c6c6ca}" +
      ".site-end{margin-top:26px;padding-top:12px;border-top:1px solid " +
      "#17171b}.site-end-head{display:flex;align-items:end;justify-content:" +
      "space-between;gap:10px;margin-bottom:8px}.site-end h2{margin:0;font-" +
      "size:16px}.site-end p{margin:0;color:#808087;font-size:12px}.site-" +
      "links{display:flex;flex-wrap:wrap;gap:6px}.site-links a{display:inline-" +
      "flex;align-items:center;min-height:24px;padding:3px 7px;border:1px " +
      "solid #292832;background:#020203;font:700 11px ui-monospace,monospace}" +
      ".site-links a.primary{color:#d6d3e6;border-color:rgba(182,160,255,.32)}" +
      "@media(max-width:800px){ul{columns:1}}</style></" +
      "head><body><main><h1>Nytrix Standard Library " +
      "API</h1><p>")
   out = str.builder_append(out, "Source-indexed API pages for local lookup.")
   out = str.builder_append(out, "</p><ul>")
   for name in names {
      def str text = str(name)
      out = str.builder_append(out, "<li><a href=\"../index.html#")
      out = _esc(out, text)
      out = str.builder_append(out, "\">")
      out = _esc(out, text)
      out = str.builder_append(out, "</a></li>")
   }
   out = str.builder_append(out, "</ul>")
   out = _footer(out, feed)
   out = str.builder_append(out, "</main></body></html>")
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn modules_txt(list names) str {
   "Render the compact modules.txt API listing."
   mut int capacity = 64
   for name in names { capacity += str(name).len + 1 }
   mut ptr out = str.Builder(capacity)
   out = str.builder_append(out, "Nytrix Standard Library API\n\n")
   for name in names {
      out = str.builder_append(out, str(name))
      out = str.builder_append(out, "\n")
   }
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

#main {
   def list names = ["core.str", "core<a&b>"]
   def str plain = render("0", "", "../feed.xml", names)
   assert(str.str_contains(plain,
         "<title>Nytrix - Standard Library API</title>"), "keeps the API title")
   assert(!str.str_contains(plain, "rel=\"canonical\""),
      "omits canonical links without a site URL")
   assert(str.str_contains(plain,
         "<li><a href=\"../index.html#core.str\">core.str</a></li>"),
      "renders module links")
   assert(str.str_contains(plain,
         "<li><a href=\"../index.html#core&lt;a&amp;b&gt;\">core&lt;a&amp;b&gt;</a></li>"),
      "escapes module names")
   assert(str.str_contains(plain,
         "href=\"../feed.xml\" rel=\"noopener noreferrer\""),
      "uses the local feed href in the footer")
   def str hosted = render("1", "https://example.test/api/",
      "https://example.test/feed.xml", [])
   assert(str.str_contains(hosted,
         "<link rel=\"canonical\" href=\"https://example.test/api/\">"),
      "emits canonical links for hosted sites")
   assert(str.str_contains(hosted, "<ul></ul>"),
      "renders an empty module list")
   assert(modules_txt(["core.str", "core<a&b>"]) ==
      "Nytrix Standard Library API\n\ncore.str\ncore<a&b>\n",
      "renders modules.txt")
   assert(modules_txt([]) == "Nytrix Standard Library API\n\n",
      "renders an empty modules.txt")
   print("core.comp.tools.doc.api_index tests passed")
}
