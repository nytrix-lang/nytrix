;; Keywords: documentation static site hero project examples json
;; Pure renderer for the docs portal hero and project-example JSON fields.
;; The native host discovers and reads files and writes the final page JSON.
module core.comp.tools.doc.hero(render)
use core
use core.str as str
use core.comp.tools.records as records

fn render(str has_source, str source, list examples) str {
   "Render the hero_source and project_examples JSON fields."
   mut int capacity = 64 + source.len * 2
   for row in examples {
      capacity += str(row[0]).len * 2 + str(row[1]).len * 2 +
      str(row[2]).len * 2 + 64
   }
   mut ptr out = str.Builder(capacity)
   out = str.builder_append(out, ",\"hero_source\":")
   if has_source != "0" {
      out = str.builder_append(out, records.quote(source))
   } else {
      out = str.builder_append(out, "null")
   }
   out = str.builder_append(out, ",\"project_examples\":[")
   mut bool first = true
   for row in examples {
      if !first { out = str.builder_append(out, ",") }
      first = false
      out = str.builder_append(out, "{\"name\":")
      out = str.builder_append(out, records.quote(str(row[0])))
      out = str.builder_append(out, ",\"path\":")
      out = str.builder_append(out, records.quote(str(row[1])))
      out = str.builder_append(out, ",\"source\":")
      out = str.builder_append(out, records.quote(str(row[2])))
      out = str.builder_append(out, "}")
   }
   out = str.builder_append(out, "]")
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

#main {
   assert(render("0", "", []) ==
      ",\"hero_source\":null,\"project_examples\":[]",
      "renders missing hero source and no examples")
   assert(render("1", "a\n\"b\"", [
            ["x.ny", "etc/labs/demo/x.ny", "<src>"],
            ["y.ny", "etc/labs/demo/y.ny", "line"]
         ]) ==
      ",\"hero_source\":\"a\\n\\\"b\\\"\"," +
      "\"project_examples\":[{\"name\":\"x.ny\"," +
      "\"path\":\"etc/labs/demo/x.ny\",\"source\":\"<src>\"}," +
      "{\"name\":\"y.ny\",\"path\":\"etc/labs/demo/y.ny\"," +
      "\"source\":\"line\"}]",
      "renders escaped hero source and examples")
   print("core.comp.tools.doc.hero tests passed")
}
