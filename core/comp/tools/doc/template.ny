;; Keywords: documentation static site html template placeholders
;; Pure template assembler for the generated documentation portal page.
;; The native host still reads template files and writes the output page.
module core.comp.tools.doc.template(render)
use core
use core.str as str

fn _at(str text, int pos, str needle) bool {
   if pos + needle.len > text.len { return false }
   mut int i = 0
   while i < needle.len {
      if load8(text, pos + i) != load8(needle, i) { return false }
      i += 1
   }
   true
}

fn _script_json(ptr out, str value) ptr {
   mut int i = 0
   while i < value.len {
      def int byte = load8(value, i)
      if byte == 60 { out = str.builder_append(out, "\\u003c") }
      else { out = str.builder_append_byte(out, byte) }
      i += 1
   }
   out
}

fn render(str template, str data, str script, str css, str seo_head) str {
   "Substitute the DATA, SCRIPT, CSS and SEO placeholders in one pass."
   mut ptr out = str.Builder(template.len + script.len + css.len +
      seo_head.len + data.len + 64)
   mut int i = 0
   while i < template.len {
      if _at(template, i, "DATA_PLACEHOLDER") {
         out = _script_json(out, data)
         i += 16
      } elif _at(template, i, "SCRIPT_PLACEHOLDER") {
         out = str.builder_append(out, script)
         i += 18
      } elif _at(template, i, "CSS_PLACEHOLDER") {
         out = str.builder_append(out, css)
         i += 15
      } elif _at(template, i, "SEO_PLACEHOLDER") {
         out = str.builder_append(out, seo_head)
         i += 15
      } else {
         out = str.builder_append_byte(out, load8(template, i))
         i += 1
      }
   }
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

#main {
   def str plain = render(
      "A DATA_PLACEHOLDER B SCRIPT_PLACEHOLDER C CSS_PLACEHOLDER D SEO_PLACEHOLDER E",
      "{\"x\":\"<y>\"}", "js", "css", "seo")
   assert(plain == "A {\"x\":\"\\u003cy>\"} B js C css D seo E",
      "substitutes each placeholder and escapes script-JSON '<'")
   assert(render("DATA_PLACEHOLD SCRIPT_PLACEHOLDE CSS_PLACEHOLDE SEO_PLACEHOLDE",
         "data", "s", "c", "h") ==
      "DATA_PLACEHOLD SCRIPT_PLACEHOLDE CSS_PLACEHOLDE SEO_PLACEHOLDE",
      "leaves unknown placeholder-like text untouched")
   assert(render("DATA_PLACEHOLDER-Data_PLACEHOLDER DATA_PLACEHOLDER",
         "<a><b>", "s", "c", "h") ==
      "\\u003ca>\\u003cb>-Data_PLACEHOLDER \\u003ca>\\u003cb>",
      "handles repeated placeholders and preserves case")
   print("core.comp.tools.doc.template tests passed")
}
