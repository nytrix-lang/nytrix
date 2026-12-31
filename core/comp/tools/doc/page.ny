;; Keywords: documentation static site page template html
;; Pure page-template renderer for generated documentation pages.
;; The native host still resolves routes, manages output paths and writes files.
module core.comp.tools.doc.page(render)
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

fn render(str has_site, str canonical, str app, str feed, str title,
   str summary, str body) str {
   "Render the complete static documentation page shell and stylesheet."
   def bool site = has_site != "0"
   mut ptr out = str.Builder(title.len + summary.len + body.len +
      canonical.len + app.len + feed.len + 8192)
   out = str.builder_append(out,
      "<!doctype html><html lang=\"en\"><head><meta charset=\"utf-8\"><meta " +
      "name=\"viewport\" " +
      "content=\"width=device-width,initial-scale=1\"><meta name=\"robots\" " +
      "content=\"index,follow\"><title>")
   out = str.builder_append(out, "Nytrix - ")
   out = _esc(out, title)
   out = str.builder_append(out,
      "</title><meta name=\"description\" content=\"")
   out = _esc(out, summary)
   out = str.builder_append(out, "\">")
   if site {
      out = str.builder_append(out, "<link rel=\"canonical\" href=\"")
      out = _esc(out, canonical)
      out = str.builder_append(out,
         "\"><link rel=\"alternate\" href=\"")
      out = _esc(out, app)
      out = str.builder_append(out, "\">")
   }
   out = str.builder_append(out,
      "<link rel=\"alternate\" type=\"application/rss+xml\" " +
      "title=\"Nytrix RSS feed\" href=\"")
   out = _esc(out, feed.len > 0 ? feed : "feed.xml")
   out = str.builder_append(out, "\">")
   out = str.builder_append(out,
      "<style>:root{color-scheme:light dark;--c1:#b6a0ff;--c2:#8ccfff;" +
      "--c3:#ffc27a;--ok:#7ee0a1;--warn:#ffc27a;--bad:#ff8a8a;" +
      "--border:#292832;--muted:#c6c6ca}body{margin:0;background:#000;color:#" +
      "f5f5f6;font:15px/1.62 " +
      "system-ui,-apple-system,Segoe " +
      "UI,sans-serif}body:before{content:\"\";position:fixed;inset:0;pointer-" +
      "events:none;" +
      "background:linear-gradient(90deg,rgba(182,160,255,.01) 1px,transparent " +
      "1px),linear-gradient(180deg,rgba(182,160,255,.007) 1px,transparent 1px);" +
      "background-size:48px 48px}main{max-width:920px;margin:0 " +
      "auto;padding:34px 16px 68px;position:relative}a{color:#8ccfff;" +
      "text-decoration:none;border-bottom:1px solid " +
      "rgba(182,160,255,.24)}h1,h2,h3,h4{line-height:1.18;color:#fff}h1{font-" +
      "size:31px;margin:0 0 17px}" +
      "h2{margin-top:27px;border-left:2px solid " +
      "#b6a0ff;padding-left:10px;font-size:21px}h3{font-size:17px}p,li{color:#" +
      "c6c6ca}" +
      "code,pre{font-family:JetBrains " +
      "Mono,ui-monospace,monospace}code{background:#030304;border:1px solid " +
      "#17171b;border-radius:2px;padding:1px 4px;color:#dedee3}" +
      "pre{overflow:auto;background:#010102;border:1px solid " +
      "#17171b;border-radius:2px;padding:11px}table{width:100%;border-collapse:" +
      "collapse;margin:14px 0;" +
      "background:#020203;border:1px solid #17171b}td{border-top:1px solid " +
      "#17171b;padding:7px 8px;color:#c6c6ca;vertical-align:top}tr:first-child " +
      "td{border-top:0;color:#f5f5f6}" +
      ".render-slideshow{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,240px),1fr));gap:16px}" +
      ".render-slideshow figure{margin:0;min-width:0}.render-slideshow img{width:100%;aspect-ratio:16/9;display:block}" +
      ".render-slideshow figcaption{display:grid;gap:4px;padding-block:8px;font-size:14px}" +
      "article svg{display:block;box-sizing:border-box;width:100%;height:auto;" +
      "margin:18px 0;padding:12px;border:1px solid #292832;border-radius:8px;" +
      "background:linear-gradient(135deg,rgba(182,160,255,.055)," +
      "rgba(140,207,255,.025))}article details{margin:16px 0;border:1px solid " +
      "#292832;border-radius:6px;background:#050506}article summary{padding:" +
      "10px 12px;color:#dedee3;font-weight:600;cursor:pointer}article " +
      "details[open]>summary{border-bottom:1px solid #292832}article " +
      "details>table{margin:0;border:0;border-radius:0}article " +
      "details>table tr:last-child td{border-bottom:0}" +
      ".open{display:inline-flex;margin:0 0 24px;padding:6px 8px;border:1px " +
      "solid #292832;border-radius:2px;color:#d6d3e6;background:#020203;" +
      "font:700 12px ui-monospace,monospace}.site-end{margin-top:26px;padding-" +
      "top:12px;border-top:1px solid #17171b}.site-end-head{display:flex;" +
      "align-items:end;justify-content:space-between;gap:10px;margin-bottom:" +
      "8px}.site-end h2{margin:0;border-left:0;padding-left:0;font-size:16px}" +
      ".site-end p{margin:0;color:#808087;font-size:12px}.site-links{display:" +
      "flex;flex-wrap:wrap;gap:6px}.site-links a{display:inline-flex;align-" +
      "items:center;min-height:24px;padding:3px 7px;border:1px solid #292832;" +
      "background:#020203;font:700 11px ui-monospace,monospace}.site-links " +
      "a.primary{color:#d6d3e6;border-color:rgba(182,160,255,.32)}" +
      "blockquote.callout{margin:12px 0;padding:8px 12px;border-left:3px solid " +
      "#b6a0ff;background:#15151d;color:#f5f5f6}" +
      "@media(prefers-color-scheme:light){body{background:#fff;color:#1b1b1f}" +
      "body:before{display:none}a{color:#005ea8}h1,h2,h3,h4{color:#17171b}" +
      "p,li,td{color:#303038}code{background:#f4f4f6;border-color:#d5d5dc;" +
      "color:#202027}pre,table{background:#fafafd;border-color:#d5d5dc}" +
      "td{border-color:#d5d5dc}tr:first-child td{color:#17171b}" +
      ":root{--c1:#5b3fa0;--c2:#155d83;--c3:#9a5b00;--ok:#1d7a45;" +
      "--warn:#9a5b00;--bad:#b42323;--border:#d5d5dc;--muted:#555560}" +
      ".render-slideshow{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,240px),1fr));gap:16px}" +
      ".render-slideshow figure{margin:0;min-width:0}.render-slideshow img{width:100%;aspect-ratio:16/9;display:block}" +
      ".render-slideshow figcaption{display:grid;gap:4px;padding-block:8px;font-size:14px}" +
      "article svg{border-color:#d5d5dc;background:linear-gradient(135deg," +
      "rgba(91,63,160,.065),rgba(21,93,131,.035))}article " +
      "details{background:#fafafd;border-color:#d5d5dc}article " +
      "summary{color:#30234f}article details[open]>summary{border-color:#" +
      "d5d5dc}" +
      ".open{background:#fafafd;color:#272333;border-color:#c7c3d4}" +
      ".site-end{border-color:#d5d5dc}.site-end p{color:#555560}" +
      ".site-links a{background:#fafafd;border-color:#c7c7ce}" +
      ".site-links a.primary{color:#30234f;border-color:#9f91c7}" +
      "blockquote.callout{background:#f3f0ff;color:#202027;border-color:#" +
      "6040a8}}@media(max-width:640px){main{padding:22px 12px 48px}h1{font-" +
      "size:27px}table{display:block;max-width:100%;overflow-x:auto}article " +
      "svg{padding:8px}}" +
      "</style></" +
      "head>" +
      "<body><main><a " +
      "class=\"open\" " +
      "href=\"")
   out = _esc(out, app)
   out = str.builder_append(out, "\">Open Manual</a><article>")
   out = str.builder_append(out, body)
   out = str.builder_append(out, "</article>")
   out = _footer(out, feed)
   out = str.builder_append(out, "</main></body></html>")
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

#main {
   def str plain = render("0", "", "../index.html#learn/demo",
      "../feed.xml", "Title <&>", "Summary \"quoted\"", "<p>Body</p>")
   assert(str.str_contains(plain, "<title>Nytrix - Title &lt;&amp;&gt;</title>"),
      "escapes the page title")
   assert(str.str_contains(plain, "content=\"Summary &quot;quoted&quot;\">"),
      "escapes the page summary")
   assert(!str.str_contains(plain, "rel=\"canonical\""),
      "omits canonical links without a site URL")
   assert(str.str_contains(plain, "\">Open Manual</a><article><p>Body</p></article>"),
      "keeps rendered body HTML")
   def str hosted = render("1", "https://example.test/learn/demo/",
      "https://example.test/#learn/demo", "https://example.test/feed.xml",
      "Demo", "Summary", "")
   assert(str.str_contains(hosted,
         "<link rel=\"canonical\" href=\"https://example.test/learn/demo/\">" +
         "<link rel=\"alternate\" href=\"https://example.test/#learn/demo\">"),
      "emits canonical and full-manual links for hosted sites")
   print("core.comp.tools.doc.page tests passed")
}
