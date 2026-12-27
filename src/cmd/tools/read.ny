;; AOT worker. The parent owns discovery, bounds, file access and diagnostics.
use core
use core.os (exit)
use core.comp.fuzz.fixtures as fuzz
use core.comp.tools.fmt.clones as clones
use core.comp.tools.fmt.constants (classify)
use core.comp.tools.fmt.source as formatter
use core.comp.tools.fixtures as fixtures
use core.comp.tools.records as records
use core.comp.tools.doc.markdown (render_static)
use core.comp.tools.reports as reports
use core.os.args (argv)
use core.str (atoi, _substr)
use core.comp.tools.doc.rank (score)
use core.comp.tools.doc.meta (parse)
use core.comp.tools.doc.index (markdown_sections)
use core.comp.tools.fmt.read (texinfo, count_lines, clone_groups)

fn run(str mode, int size) int {
   if size <= 0 || size > 16777216 { return 2 }
   def buf = malloc(size + 1)
   if !buf { return 2 }
   init_str(buf,size)
   store8(buf,0,size)
   mut n = 0
   while n < size {
      def int read = __read_fd_raw(0,ptr_add(buf,n),size - n)
      if read <= 0 { return 2 }
      n += read
   }
   mut fields = []
   mut rows = []
   mut suites = []
   mut scanning = false
   mut start = 0
   mut query = ""
   mut i = 0
   while i < size {
      if load8(buf,i) == 0 {
         def value = _substr(buf,start,i)
         if mode == "fuzz-va" {
            def src = fuzz.varargs_case(value)
            if src == "" { return 2 }
            print(src)
         } elif mode == "fuzz-summary" {
            if fields.len >= 10 { return 2 }
            fields = fields.append(value)
         } elif mode == "braces" {
            print(formatter.braces(value))
         } elif mode == "format-source" || mode == "constants" {
            def rendered = mode == "constants" ? classify(value) : formatter.format_source(value)
            print(rendered.len)
            print(rendered)
         } elif mode == "bench-index" {
            def list keys = records.benchmark_keys(value)
            if rows.len+keys.len > 100000 { return 2 }
            for key in keys { rows = rows.append(key) }
         } elif mode == "clone-occ" || mode == "audit-issue" || mode == "bench-row" || mode == "markdown" {
            fields = fields.append(value)
            if mode == "clone-occ" && fields.len == 6 {
               print(records.occurrence(fields))
               fields = []
            } elif mode == "audit-issue" && fields.len == 10 {
               print(records.issue(fields))
               fields = []
            } elif mode == "bench-row" && fields.len == 18 {
               print(records.comparison(fields))
               fields = []
            } elif mode == "markdown" && fields.len == 2 {
               def html = render_static(fields[0],fields[1])
               print(html.len)
               print(html)
               fields = []
            }
         } elif mode == "clone-extend" {
            if start == 0 { query = value }
            else {
               if value.len > 8 { return 2 }
               fields = fields.append(atoi(value))
               if fields.len == 5 {
                  def list span = clones.extend(query,fields[0],fields[1],fields[2],fields[3],fields[4])
                  if span.len != 2 { return 2 }
                  for item in span { print(item) }
                  fields = []
               }
            }
         } elif mode == "clone-baseline" {
            if !scanning && value == "" { scanning = true }
            elif value.len != 16 || fields.len+rows.len >= 100000 { return 2 }
            elif scanning { rows = rows.append(value) }
            else { fields = fields.append(value) }
         } elif mode == "clone-groups" {
            if value == "" {
               def ids = clone_groups(fields)
               if ids.len == 0 { return 2 }
               for id in ids { print(id) }
               fields = []
            } else {
               if fields.len >= 64 || value.len != 16 { return 2 }
               fields = fields.append(value)
            }
         } elif mode == "timing-profile" {
            fields = fields.append(value)
            if fields.len == 4 {
               if suites.len < 8 { suites = suites.append(fields) }
               elif rows.len < 100000 { rows = rows.append(fields) }
               else { return 2 }
               fields = []
            }
         } elif mode == "timing-order" {
            if rows.len >= 100000 { return 2 }
            rows = rows.append([value,"0","0",""])
         } elif mode == "test-route" {
            fields = fields.append(value)
            if fields.len == 6 {
               print(fixtures.route(fields))
               fields = []
            }
         } elif mode == "test-domain" {
            print(fixtures.domain(value))
         } elif mode == "test-signature" {
            def list words = fixtures.signature(value)
            if words.len != 4 { return 2 }
            for word in words { print(word) }
         } elif mode == "pattern" {
            if scanning {
               print(reports.matches(value,fields) ? 1 : 0)
            } elif value == "" {
               scanning = true
            } else {
               if fields.len >= 256 { return 2 }
               fields = fields.append(value)
            }
         } elif mode == "bench-order" || mode == "cloc-order" {
            fields = fields.append(value)
            if fields.len == 4 {
               if rows.len >= 100000 { return 2 }
               rows = rows.append(fields)
               fields = []
            }
         } elif mode == "meta" {
            def metadata = parse(value)
            print(metadata["title"])
            for word in metadata["keywords"] { print(word) }
         } elif mode == "sections" {
            for section in markdown_sections(value,"","") {
               print(to_str(section.get("line",0)) + " " + to_str(section.get("name","")))
            }
         } elif mode == "cloc" {
            print(count_lines(value))
         } elif mode == "rank" && start == 0 {
            query = value
         } else {
            fields = fields.append(value)
            if mode == "rank" && fields.len == 8 {
               def entry = {"full_name":fields[0],"name":fields[1],"signature":fields[2],"keywords":fields[3],"path":fields[4],"doc":fields[5],"code":fields[6],"kind":fields[7]}
               print(score(entry,query))
               fields = []
            }
            if fields.len > 8 { return 2 }
         }
         start = i + 1
      }
      i += 1
   }
   if start != size { return 2 }
   if mode == "timing-profile" {
      if fields.len != 0 || suites.len != 8 { return 2 }
      print(records.timing_profile(suites,rows))
      return 0
   }
   if mode == "bench-index" {
      for id in reports.order(rows,false) { print(id) }
      return 0
   }
   if mode == "clone-occ" || mode == "audit-issue" || mode == "bench-row" || mode == "markdown" {
      return fields.len == 0 ? 0 : 2
   }
   if mode == "clone-extend" && fields.len == 0 && query.len > 0 { return 0 }
   if mode == "clone-baseline" && scanning {
      for count in clones.baseline(fields,rows) { print(count) }
      return 0
   }
   if mode == "clone-align" && fields.len == 2 {
      def list edits = clones.alignment(fields[0],fields[1])
      if edits.len != 7 { return 2 }
      for edit in edits { print(edit) }
      return 0
   }
   if mode == "conv" && fields.len == 4 {
      print(texinfo(fields[0],fields[1],fields[2],fields[3]))
      return 0
   }
   if mode == "clone-groups" && fields.len == 0 { return 0 }
   if mode == "pattern" && scanning { return 0 }
   if mode == "bench-order" || mode == "cloc-order" || mode == "timing-order" {
      if fields.len != 0 { return 2 }
      for id in reports.order(rows,mode != "bench-order") { print(id) }
      return 0
   }
   if mode == "fuzz-va" { return 0 }
   if mode == "fuzz-summary" && fields.len == 10 {
      print(fuzz.summary(fields))
      return 0
   }
   if mode == "braces" || mode == "constants" || mode == "format-source" { return 0 }
   if mode == "test-route" && fields.len == 0 { return 0 }
   if mode == "test-domain" || mode == "test-signature" || mode == "meta" || mode == "sections" { return 0 }
   if fields.len != 0 || (mode != "rank" && mode != "cloc") { return 2 }
   0
}

exit(run(argv(1),atoi(argv(2))))
