;; Keywords: documentation static site manifest markdown json
;; Pure renderer for the documentation portal markdown_docs JSON array.
;; The native host discovers files, renders bodies, and writes the page.
module core.comp.tools.doc.manifest(render)
use core
use core.str as str
use core.comp.tools.records as records

fn render(list rows) str {
   "Render the markdown_docs JSON array from collected entries."
   mut int capacity = 8
   for row in rows {
      capacity += str(row[0]).len * 2 + str(row[1]).len * 2 +
      str(row[2]).len * 2 + str(row[4]).len * 2 + 96
   }
   mut ptr out = str.Builder(capacity)
   out = str.builder_append(out, "[")
   mut bool first = true
   for row in rows {
      if !first { out = str.builder_append(out, ",") }
      first = false
      out = str.builder_append(out, "{\"name\":")
      out = str.builder_append(out, records.quote(str(row[0])))
      out = str.builder_append(out, ",\"title\":")
      out = str.builder_append(out, records.quote(str(row[1])))
      out = str.builder_append(out, ",\"format\":")
      out = str.builder_append(out, records.quote(str(row[2])))
      out = str.builder_append(out, ",\"overview\":")
      out = str.builder_append(out, str(row[3]) == "1" ? "true" : "false")
      out = str.builder_append(out, ",\"html\":")
      out = str.builder_append(out, records.quote(str(row[4])))
      out = str.builder_append(out, "}")
   }
   out = str.builder_append(out, "]")
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

#main {
   assert(render([]) == "[]", "renders an empty manifest")
   assert(render([
            ["Demo", "Demo", "md", "0", "<p>Hi</p>"],
            ["Overview", "Overview", "html", "1", ""]
         ]) ==
      "[{\"name\":\"Demo\",\"title\":\"Demo\",\"format\":\"md\"," +
      "\"overview\":false,\"html\":\"<p>Hi</p>\"}," +
      "{\"name\":\"Overview\",\"title\":\"Overview\",\"format\":\"html\"," +
      "\"overview\":true,\"html\":\"\"}]",
      "renders manifest entries with booleans and html")
   print("core.comp.tools.doc.manifest tests passed")
}
