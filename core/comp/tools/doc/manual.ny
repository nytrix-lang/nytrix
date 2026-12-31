;; Keywords: documentation static site manual text index
;; Pure renderer for the generated manual.txt documentation summary.
;; The native host collects document rows and writes the output file.
module core.comp.tools.doc.manual(render, render_full)
use core
use core.str as str

fn render(list docs) str {
   "Render the plain-text public manual index."
   mut int capacity = 512
   for row in docs {
      capacity += str(row[0]).len + str(row[1]).len + str(row[2]).len + 16
   }
   mut ptr out = str.Builder(capacity)
   out = str.builder_append(out,
      "# Nytrix\n\n" +
      "> Nytrix is a compact native programming language with compile-time " +
      "execution, native FFI, OS APIs, networking, parsing, UI, and " +
      "source-linked local documentation.\n\n" +
      "## Public Manual\n\n")
   for row in docs {
      out = str.builder_append(out, "- [")
      out = str.builder_append(out, str(row[1]))
      out = str.builder_append(out, "](")
      out = str.builder_append(out, str(row[0]))
      out = str.builder_append(out, "/): ")
      out = str.builder_append(out, str(row[2]))
      out = str.builder_append(out, "\n")
   }
   out = str.builder_append(out,
      "\n## API\n\n" +
      "- [Standard Library API](api/): source-linked map for the bundled " +
      "standard library.\n" +
      "\n## Feed and social\n\n" +
      "- [RSS](feed.xml): reader-ready feed for documentation, release " +
      "notes, and API index changes.\n" +
      "- [Discord](https://discord.gg/XQDR6DZWb)\n" +
      "- [Mastodon](https://mastodon.social/@nytrix)\n")
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn render_full(list docs) str {
   "Render the full plain-text concatenation of documentation bodies."
   mut int capacity = 64
   for row in docs {
      capacity += str(row[0]).len + str(row[1]).len + 8
   }
   mut ptr out = str.Builder(capacity)
   out = str.builder_append(out, "# Nytrix Full Documentation\n")
   for row in docs {
      out = str.builder_append(out, "\n\n# ")
      out = str.builder_append(out, str(row[0]))
      out = str.builder_append(out, "\n\n")
      out = str.builder_append(out, str(row[1]))
   }
   def str result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

#main {
   def str plain = render([
         ["learn/demo", "Demo", "Intro summary"],
         ["spec/api", "API", "Spec summary"]
      ])
   assert(str.startswith(plain,
         "# Nytrix\n\n> Nytrix is a compact native programming language with "),
      "keeps the manual preamble")
   assert(str.str_contains(plain,
         "## Public Manual\n\n- [Demo](learn/demo/): Intro summary\n" +
         "- [API](spec/api/): Spec summary\n\n## API\n\n"),
      "renders document summary lines")
   assert(str.str_contains(plain,
         "- [Standard Library API](api/): source-linked map for the bundled standard library.\n"),
      "renders the API entry")
   assert(str.endswith(plain,
         "- [RSS](feed.xml): reader-ready feed for documentation, release notes, and API index changes.\n" +
         "- [Discord](https://discord.gg/XQDR6DZWb)\n" +
         "- [Mastodon](https://mastodon.social/@nytrix)\n"),
      "keeps the feed and social footer")
   assert(render([]) ==
      "# Nytrix\n\n" +
      "> Nytrix is a compact native programming language with compile-time " +
      "execution, native FFI, OS APIs, networking, parsing, UI, and " +
      "source-linked local documentation.\n\n" +
      "## Public Manual\n\n" +
      "\n## API\n\n" +
      "- [Standard Library API](api/): source-linked map for the bundled " +
      "standard library.\n" +
      "\n## Feed and social\n\n" +
      "- [RSS](feed.xml): reader-ready feed for documentation, release " +
      "notes, and API index changes.\n" +
      "- [Discord](https://discord.gg/XQDR6DZWb)\n" +
      "- [Mastodon](https://mastodon.social/@nytrix)\n",
      "renders an empty manual")
   assert(render_full([["A", "body one"], ["B", "body two"]]) ==
      "# Nytrix Full Documentation\n\n\n# A\n\nbody one\n\n# B\n\nbody two",
      "renders the full manual")
   assert(render_full([]) == "# Nytrix Full Documentation\n",
      "renders an empty full manual")
   print("core.comp.tools.doc.manual tests passed")
}
