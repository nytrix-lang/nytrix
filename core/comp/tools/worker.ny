;; AOT worker. The parent owns discovery, bounds, file access and diagnostics.
module core.comp.tools.worker(run)
use core
use core.os (exit)
use core.comp.fuzz.fixtures as fuzz
use core.comp.fuzz.schedule as schedule
use core.comp.fuzz.classify as classifier
use core.comp.fuzz.params as params
use core.comp.fuzz.synth as synthsel
use core.comp.fuzz.shape as shapefields
use core.comp.fuzz.reduce as reducer
use core.comp.tools.fmt.clones as clones
use core.comp.tools.fmt.constants (classify)
use core.comp.tools.fmt.audit as fmt_audit
use core.comp.tools.fmt.source as formatter
use core.comp.tools.fixtures as fixtures
use core.comp.tools.records as records
use core.comp.tools.shapes as shapes
use core.comp.tools.doc.markdown (render_static, summary)
use core.comp.tools.doc.page as doc_page
use core.comp.tools.doc.api_index as doc_api_index
use core.comp.tools.doc.feed as doc_feed
use core.comp.tools.doc.site_head as doc_site_head
use core.comp.tools.doc.seo_files as doc_seo_files
use core.comp.tools.doc.manual as doc_manual
use core.comp.tools.doc.template as doc_template
use core.comp.tools.doc.hero as doc_hero
use core.comp.tools.doc.manifest as doc_manifest
use core.comp.tools.reports as reports
use core.os.args (argv)
use core.str (atoi, _substr)
use core.comp.tools.doc.rank (score)
use core.comp.tools.doc.meta (parse, route_name, title_from_route)
use core.comp.tools.doc.route as doc_route
use core.comp.tools.doc.plan as doc_plan
use core.comp.tools.fmt.convert as convert
use core.comp.tools.bench as bench
use core.comp.tools.metrics as metrics
use core.comp.tools.fingerprints as fingerprints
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
   if mode=="fuzz-trial" {
      def decision=reducer.trial(buf,size)
      if decision==2 { return 2 }
      print(decision)
      return 0
   }
   if mode=="test-elf-sections" {
      def sections=fixtures.elf_sections(buf,size)
      if sections.len!=5 { return 2 }
      for index in sections { print(index) }
      return 0
   }
   if mode == "test-ar-offsets" {
      def offsets = fixtures.archive_offsets(buf,size)
      if offsets.len == 0 { return 2 }
      for offset in offsets { print(offset) }
      return 0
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
         } elif mode == "fuzz-int" || mode == "fuzz-struct" || mode == "fuzz-bits" ||
         mode == "fuzz-atomic" || mode == "fuzz-alias" || mode == "fuzz-gnu" ||
         mode == "fuzz-atomic-supported" {
            if fields.len >= 2 { return 2 }
            fields = fields.append(value)
         } elif mode == "fuzz-campaign" || mode == "fuzz-pool" {
            if fields.len >= 5 { return 2 }
            fields = fields.append(value)
         } elif mode == "fuzz-summary" {
            if fields.len >= 10 { return 2 }
            fields = fields.append(value)
         } elif mode == "fuzz-repro" {
            if fields.len >= 300 { return 2 }
            fields = fields.append(value)
         } elif mode == "py2ny" || mode == "c2ny" {
            if fields.len >= 1 { return 2 }
            fields = fields.append(value)
         } elif mode == "fmt-migrate" {
            print(formatter.migrate_operators(value))
         } elif mode == "fmt-diagnostic" {
            if fields.len >= 6 { return 2 }
            fields = fields.append(value)
         } elif mode == "braces" {
            print(formatter.braces(value))
         } elif mode == "format-source" || mode == "format-fix" || mode == "constants" {
            mut rendered = mode == "constants" ? classify(value) : formatter.format_source(value)
            if mode == "format-fix" && rendered != "" && formatter.format_source(rendered) != rendered {
               rendered = ""
            }
            print(rendered.len)
            print(rendered)
         } elif mode == "bench-index" {
            def list keys = records.benchmark_keys(value)
            if rows.len+keys.len > 100000 { return 2 }
            for key in keys { rows = rows.append(key) }
         } elif mode == "bench-config" {
            if fields.len >= 256 { return 2 }
            fields = fields.append(value)
         } elif mode == "cloc-json" {
            if fields.len >= 400021 { return 2 }
            fields = fields.append(value)
         } elif mode == "shape-meta" {
            if fields.len >= 3 { return 2 }
            fields = fields.append(value)
         } elif mode == "fuzz-synth-shape" {
            if fields.len >= 400 { return 2 }
            fields = fields.append(value)
         } elif mode == "fuzz-shape" || mode == "fuzz-synth-fields" {
            if fields.len >= 2 { return 2 }
            fields = fields.append(value)
         } elif mode == "fuzz-program-errors" || mode == "fuzz-fixture-entries" ||
         mode == "fuzz-shape-file" || mode == "fuzz-split-lines" || mode == "fuzz-cache" {
            if fields.len >= 1 { return 2 }
            fields = fields.append(value)
         } elif mode == "fuzz-ir-blockers" {
            if fields.len>=12 || value.len==0 || value.len>10 { return 2 }
            def n=atoi(value)
            if n<0 || n>2147483647 || to_str(n)!=value { return 2 }
            fields=fields.append(n)
         } elif mode == "fmt-audit-pattern-lines" {
            def list counts = fmt_audit.pattern_counts(value)
            if counts.len != 5 { return 2 }
            for count in counts { print(count) }
         } elif mode == "fuzz-classify" || mode == "fuzz-worker-classify" ||
         mode == "fuzz-old-writer" || mode == "fuzz-artifact-stale" ||
         mode == "fuzz-artifact-kind" || mode == "fuzz-case" ||
         mode == "fuzz-corpus-meta" ||
         mode == "fmt-audit-param-type" || mode == "fmt-audit-return-type" ||
         mode == "fmt-audit-discarded" || mode == "fmt-audit-empty-dict" ||
         mode == "fmt-audit-receiver-set" {
            if fields.len >= 5 { return 2 }
            fields = fields.append(value)
         } elif mode == "fmt-audit-bug-lines" {
            if fields.len >= 300000 { return 2 }
            fields = fields.append(value)
         } elif mode == "fmt-audit-summary" {
            if fields.len>=20 || value.len>10 { return 2 }
            fields=fields.append(value)
         } elif mode == "fmt-audit-pressure" {
            fields=fields.append(value)
            if fields.len==13 {
               def str row=fmt_audit.pressure_text(fields)
               if row=="" { return 2 }
               print(row)
               fields=[]
            }
         } elif mode == "fmt-audit-issue-text" {
            fields = fields.append(value)
            if fields.len == 15 {
               print(fmt_audit.issue_text(fields))
               fields = []
            }
         } elif mode == "fmt-audit-more-text" {
            if fields.len >= 4 { return 2 }
            fields = fields.append(value)
         } elif mode == "shape-list-meta" {
            if fields.len >= 300000 { return 2 }
            fields = fields.append(value)
         } elif mode == "doc-meta-list" {
            if fields.len >= 300000 { return 2 }
            fields = fields.append(value)
         } elif mode == "doc-summary" {
            if fields.len >= 1 { return 2 }
            fields = fields.append(value)
         } elif mode == "doc-page" {
            if fields.len >= 7 { return 2 }
            fields = fields.append(value)
         } elif mode == "doc-route-safe" || mode == "doc-route-href" ||
         mode == "doc-href" || mode == "doc-feed-category" ||
         mode == "doc-api-index" || mode == "doc-api-modules" ||
         mode == "doc-feed" || mode == "doc-site-head" ||
         mode == "doc-sitemap" || mode == "doc-robots" ||
         mode == "doc-site-txt" || mode == "doc-manual" ||
         mode == "doc-manual-full" || mode == "doc-template" ||
         mode == "doc-hero" || mode == "doc-manifest" ||
         mode == "doc-route-plan" || mode == "doc-asset-plan" ||
         mode == "doc-publish-plan" ||
         mode == "bench-geomean" || mode == "bench-ratio" ||
         mode == "bench-grid-rule" || mode == "bench-grid-row" ||
         mode == "perf-matrix-csv" || mode == "perf-matrix-md" ||
         mode == "perf-exec-csv" || mode == "perf-exec-md" ||
         mode == "bench-csv" || mode == "bench-md" ||
         mode == "bench-marker" || mode == "bench-size-value" ||
         mode == "bench-report-size" || mode == "bench-perf-counter" ||
         mode == "bench-isolate-checksums" || mode == "bench-spill-split" ||
         mode == "bench-elapsed" || mode == "bench-phase-ms" ||
         mode == "bench-label-seconds" ||
         mode == "test-scan" || mode == "test-fingerprint" ||
         mode == "test-config" || mode == "test-sig-bin" ||
         mode == "test-sig-batch" || mode == "fuzz-plan" ||
         mode == "fuzz-join-lines" || mode == "fuzz-temp-lines" {
            if fields.len >= 300000 { return 2 }
            fields = fields.append(value)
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
         } elif mode == "clone-family" {
            if value.len==0 || value.len>10 { return 2 }
            def int n=atoi(value)
            if n<0 || n>2147483647 || to_str(n)!=value { return 2 }
            fields=fields.append(n)
            if fields.len==6 {
               def list result=clones.family(fields)
               if result.len!=2 { return 2 }
               print(result[0])
               print(result[1])
               fields=[]
            }
         } elif mode == "clone-align" {
            if fields.len>=96 || value.len==0 || value.len%16!=0 || value.len>65534*16 { return 2 }
            fields=fields.append(value)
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
         } elif mode == "path-order" {
            if rows.len>=100000 { return 2 }
            rows=rows.append([value,"","",""])
         } elif mode == "fuzz-deletions" || mode=="fuzz-promote" {
            if fields.len>=2 { return 2 }
            fields=fields.append(value)
         } elif mode == "timing-order" {
            if rows.len >= 100000 { return 2 }
            rows = rows.append([value,"0","0",""])
         } elif mode == "test-route" {
            fields = fields.append(value)
            if fields.len == 6 {
               print(fixtures.route(fields))
               fields = []
            }
         } elif mode=="bench-pack-argv" || mode=="bench-pack-report" || mode=="bench-pack-manifest" {
            if fields.len>=(mode=="bench-pack-argv" ? 9 : 400000) { return 2 }
            fields=fields.append(value)
         } elif mode == "bench-source" {
            if fields.len >= 3 { return 2 }
            fields = fields.append(value)
         } elif mode == "test-debugger" {
            if fields.len>=3 { return 2 }
            fields=fields.append(value)
         } elif mode == "test-host" {
            if fields.len>=2 { return 2 }
            fields=fields.append(value)
         } elif mode=="test-cache-hit" || mode=="test-variants" {
            fields=fields.append(value)
            if mode=="test-cache-hit" && fields.len==4 {
               print(fields[0]!="0" && fields[0]==fields[1] && fields[2]=="1" && fields[3]=="0" ? 1 : 0)
               fields=[]
            } elif mode=="test-variants" && fields.len==2 {
               def count=atoi(fields[0])
               print(count>1 && atoi(fields[1])>=20000 ? count : 0)
               fields=[]
            }
         } elif mode=="fuzz-duplicate" {
            if fields.len>=100001 { return 2 }
            fields=fields.append(value)
         } elif mode == "test-cache-row" {
            fields=fields.append(value)
            if fields.len==6 {
               def row=fixtures.cache_row(fields)
               if row=="" { return 2 }
               print(row)
               fields=[]
            }
         } elif mode == "test-resources" {
            print(fixtures.resources(value))
         } elif mode == "bench-gate" {
            fields = fields.append(value)
            if fields.len == 2 {
               print(bench.gate(fields[0],fields[1]))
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
   if mode == "bench-config" && fields.len >= 3 {
      def int count = atoi(fields[0])
      if count < 0 || count > 250 || fields.len != count+3 { return 2 }
      mut list keys = []
      for j in range(count) { keys = keys.append(fields[j+1]) }
      def report = records.config_report(fields[count+1],fields[count+2],keys)
      if report == "" { return 2 }
      print(report)
      return 0
   }
   if mode == "cloc-json" && fields.len >= 21 {
      def int row_n = atoi(fields[18])
      if row_n < 0 || row_n > 100000 || fields.len != 21 + row_n*4 { return 2 }
      def report = records.cloc_json(fields)
      if report == "" { return 2 }
      print(report)
      return 0
   }
   if mode == "shape-meta" && fields.len == 3 {
      def value = shapes.meta_string(fields[0],fields[1],fields[2])
      if is_str(value) {
         print("1\n"+value)
      } else {
         print("0")
      }
      return 0
   }
   if mode == "shape-list-meta" && fields.len >= 3 && fields.len % 3 == 0 {
      mut list lines = []
      mut j = 0
      while j < fields.len {
         def value = shapes.meta_string(fields[j+2],fields[j+1],"meta")
         if is_str(value) && value != "" {
            lines = lines.append(fields[j]+": "+value)
         }
         j += 3
      }
      print(str.join(lines,"\n"))
      return 0
   }
   if mode == "doc-summary" && fields.len == 1 {
      print(summary(fields[0]))
      return 0
   }
   if mode == "doc-page" {
      if fields.len != 7 || (fields[0] != "0" && fields[0] != "1") { return 2 }
      print(doc_page.render(fields[0], fields[1], fields[2], fields[3],
            fields[4], fields[5], fields[6]))
      return 0
   }
   if mode == "doc-api-index" {
      if fields.len < 3 || (fields[0] != "0" && fields[0] != "1") { return 2 }
      mut list names = []
      mut int j = 3
      while j < fields.len {
         names = names.append(fields[j])
         j += 1
      }
      print(doc_api_index.render(fields[0], fields[1], fields[2], names))
      return 0
   }
   if mode == "doc-api-modules" {
      if fields.len < 1 { return 2 }
      def int count = atoi(fields[0])
      if count < 0 || to_str(count) != fields[0] ||
      fields.len != 1 + count { return 2 }
      mut list names = []
      mut int j = 1
      while j < fields.len {
         names = names.append(fields[j])
         j += 1
      }
      print(doc_api_index.modules_txt(names))
      return 0
   }
   if mode == "doc-feed" {
      if fields.len < 2 || (fields.len - 2) % 4 != 0 { return 2 }
      mut list docs = []
      mut int j = 2
      while j < fields.len {
         docs = docs.append([fields[j], fields[j+1], fields[j+2], fields[j+3]])
         j += 4
      }
      print(doc_feed.render(fields[0], fields[1], docs))
      return 0
   }
   if mode == "doc-site-head" {
      if fields.len < 1 || (fields.len - 1) % 2 != 0 { return 2 }
      mut list docs = []
      mut int j = 1
      while j < fields.len {
         docs = docs.append([fields[j], fields[j+1]])
         j += 2
      }
      print(doc_site_head.render(fields[0], docs))
      return 0
   }
   if mode == "doc-sitemap" {
      if fields.len < 1 || (fields.len - 1) % 2 != 0 { return 2 }
      mut list entries = []
      mut int j = 1
      while j < fields.len {
         entries = entries.append([fields[j], fields[j+1]])
         j += 2
      }
      print(doc_seo_files.sitemap(fields[0], entries))
      return 0
   }
   if mode == "doc-robots" {
      if fields.len != 1 { return 2 }
      print(doc_seo_files.robots(fields[0]))
      return 0
   }
   if mode == "doc-site-txt" {
      if fields.len != 3 || (fields[0] != "0" && fields[0] != "1") { return 2 }
      def int count = atoi(fields[2])
      if count < 0 || to_str(count) != fields[2] { return 2 }
      print(doc_seo_files.site_txt(fields[0], fields[1], fields[2]))
      return 0
   }
   if mode == "doc-manual" {
      if fields.len < 1 { return 2 }
      def int count = atoi(fields[0])
      if count < 0 || to_str(count) != fields[0] ||
      fields.len != 1 + count * 3 { return 2 }
      mut list docs = []
      mut int j = 1
      while j < fields.len {
         docs = docs.append([fields[j], fields[j+1], fields[j+2]])
         j += 3
      }
      print(doc_manual.render(docs))
      return 0
   }
   if mode == "doc-manual-full" {
      if fields.len < 1 { return 2 }
      def int count = atoi(fields[0])
      if count < 0 || to_str(count) != fields[0] ||
      fields.len != 1 + count * 2 { return 2 }
      mut list docs = []
      mut int j = 1
      while j < fields.len {
         docs = docs.append([fields[j], fields[j+1]])
         j += 2
      }
      print(doc_manual.render_full(docs))
      return 0
   }
   if mode == "doc-template" {
      if fields.len != 5 { return 2 }
      print(doc_template.render(fields[0], fields[1], fields[2], fields[3],
            fields[4]))
      return 0
   }
   if mode == "doc-hero" {
      if fields.len < 3 || (fields[0] != "0" && fields[0] != "1") { return 2 }
      def int count = atoi(fields[2])
      if count < 0 || to_str(count) != fields[2] ||
      fields.len != 3 + count * 3 { return 2 }
      mut list examples = []
      mut int j = 3
      while j < fields.len {
         examples = examples.append([fields[j], fields[j+1], fields[j+2]])
         j += 3
      }
      print(doc_hero.render(fields[0], fields[1], examples))
      return 0
   }
   if mode == "doc-manifest" {
      if fields.len < 1 { return 2 }
      def int count = atoi(fields[0])
      if count < 0 || to_str(count) != fields[0] ||
      fields.len != 1 + count * 5 { return 2 }
      mut list rows = []
      mut int j = 1
      while j < fields.len {
         if fields[j+3] != "0" && fields[j+3] != "1" { return 2 }
         rows = rows.append([fields[j], fields[j+1], fields[j+2],
               fields[j+3], fields[j+4]])
         j += 5
      }
      print(doc_manifest.render(rows))
      return 0
   }
   if mode == "doc-route-safe" && fields.len == 1 {
      def value = doc_route.safe_path(fields[0])
      if value.len > 0 { print("1\n"+value) } else { print("0") }
      return 0
   }
   if (mode == "py2ny" || mode == "c2ny") && fields.len == 1 {
      def result = mode == "py2ny" ? convert.py_convert(fields[0]) : convert.c_convert(fields[0])
      if result[0] != 0 { return 2 }
      print(result[1])
      return 0
   }
   if mode == "fmt-migrate" { return 0 }
   if mode == "fmt-diagnostic" && fields.len == 6 {
      print(formatter.diagnostic(fields[0],fields[1],fields[2],fields[3],fields[4],fields[5]))
      return 0
   }
   if mode == "doc-route-href" && fields.len == 2 {
      def list r = doc_route.route_from_href(fields[0],fields[1])
      if r.len != 3 { return 2 }
      if r[0] == "0" {
         print("0")
         return 0
      }
      print("1")
      print(r[1].len)
      print(r[2].len)
      print(r[1]+r[2])
      return 0
   }
   if mode == "doc-href" && fields.len == 5 {
      if fields[0] == "0" {
         print("0")
         return 0
      }
      def result = doc_route.static_href(1,fields[1],fields[2],
         fields[3] == "1" ? 1 : 0,fields[4])
      print("1")
      print(result.len)
      print(result)
      return 0
   }
   if mode == "doc-feed-category" && fields.len == 2 {
      print(doc_route.feed_category(fields[0] == "1" ? 1 : 0,fields[1]))
      return 0
   }
   if mode == "doc-route-plan" {
      if fields.len < 1 { return 2 }
      def planned = doc_plan.route_plan(fields[0],fields.slice(1,fields.len))
      if is_nil(planned) {
         print("0")
         return 0
      }
      for pair in planned {
         print(pair[0])
         print(pair[1])
      }
      return 0
   }
   if mode == "doc-asset-plan" || mode == "doc-publish-plan" {
      if fields.len < 1 { return 2 }
      def ordered = mode == "doc-asset-plan"
      ? doc_plan.asset_plan(fields)
      : doc_plan.publish_plan(fields)
      if ordered.len != fields.len {
         print("0")
         return 0
      }
      print("1")
      for item in ordered { print(item) }
      return 0
   }
   if mode == "bench-geomean" && fields.len == 2 {
      print(bench.geomean_cell(fields[0],fields[1]))
      return 0
   }
   if mode == "bench-ratio" && fields.len == 1 {
      print(bench.ratio_cell(fields[0]))
      return 0
   }
   if mode == "bench-grid-rule" && fields.len >= 2 {
      def int skip = atoi(fields[0])
      mut list widths = []
      mut j = 1
      while j < fields.len {
         widths = widths.append(fields[j])
         j += 1
      }
      print(bench.grid_rule(skip,widths))
      return 0
   }
   if mode == "bench-grid-row" && fields.len >= 2 {
      def int skip = atoi(fields[0])
      def int count = atoi(fields[1])
      if count < 0 || fields.len != 2 + count * 2 { return 2 }
      mut list widths = []
      mut list cells = []
      mut j = 0
      while j < count {
         widths = widths.append(fields[2 + j])
         cells = cells.append(fields[2 + count + j])
         j += 1
      }
      print(bench.grid_row(skip,widths,cells))
      return 0
   }
   if mode == "perf-matrix-csv" {
      if fields.len % 18 != 0 { return 2 }
      mut list rows = []
      mut j = 0
      while j < fields.len {
         mut list row = []
         mut k = 0
         while k < 18 {
            row = row.append(fields[j + k])
            k += 1
         }
         rows = rows.append(row)
         j += 18
      }
      def text = bench.matrix_csv(rows)
      print(text.len)
      print(text)
      return 0
   }
   if mode == "perf-matrix-md" {
      if fields.len < 13 || (fields.len - 13) % 19 != 0 { return 2 }
      def text = bench.matrix_md(fields)
      print(text.len)
      print(text)
      return 0
   }
   if mode == "perf-exec-csv" {
      if fields.len % 13 != 0 { return 2 }
      mut list rows = []
      mut j = 0
      while j < fields.len {
         mut list row = []
         mut k = 0
         while k < 13 {
            row = row.append(fields[j + k])
            k += 1
         }
         rows = rows.append(row)
         j += 13
      }
      def text = bench.exec_csv(rows)
      print(text.len)
      print(text)
      return 0
   }
   if mode == "perf-exec-md" {
      if fields.len < 15 { return 2 }
      def int arg_count = atoi(fields[14])
      def int row_count = atoi(fields[2])
      if arg_count < 0 || row_count < 0 ||
      fields.len != 15 + arg_count + row_count * 13 { return 2 }
      def text = bench.exec_md(fields)
      print(text.len)
      print(text)
      return 0
   }
   if mode == "bench-csv" {
      def text = bench.bench_csv(fields)
      if text == "" { return 2 }
      print(text.len)
      print(text)
      return 0
   }
   if mode == "bench-md" {
      def text = bench.bench_md(fields)
      if text == "" { return 2 }
      print(text.len)
      print(text)
      return 0
   }
   if mode == "bench-marker" {
      if fields.len != 3 { return 2 }
      print(metrics.marker(fields[0],fields[1],atoi(fields[2])))
      return 0
   }
   if mode == "bench-size-value" {
      if fields.len != 3 { return 2 }
      print(metrics.size_value(fields[0],fields[1],fields[2]))
      return 0
   }
   if mode == "bench-report-size" {
      if fields.len != 4 { return 2 }
      print(metrics.report_size(fields[0],fields[1],fields[2],fields[3]))
      return 0
   }
   if mode == "bench-perf-counter" {
      if fields.len != 2 { return 2 }
      print(metrics.perf_counter(fields[0],fields[1]))
      return 0
   }
   if mode == "bench-isolate-checksums" {
      if fields.len != 3 { return 2 }
      print(metrics.isolate_checksums(fields[0],fields[1],atoi(fields[2])))
      return 0
   }
   if mode == "bench-spill-split" {
      if fields.len != 1 { return 2 }
      print(metrics.spill_split(fields[0]))
      return 0
   }
   if mode == "bench-elapsed" {
      if fields.len != 1 { return 2 }
      print(metrics.elapsed(fields[0]))
      return 0
   }
   if mode == "bench-phase-ms" {
      if fields.len != 2 { return 2 }
      print(metrics.phase_ms(fields[0],fields[1]))
      return 0
   }
   if mode == "bench-label-seconds" {
      if fields.len != 2 { return 2 }
      print(metrics.label_seconds(fields[0],fields[1]))
      return 0
   }
   if mode == "test-scan" {
      if fields.len != 2 { return 2 }
      def text = fingerprints.scan(fields[0],atoi(fields[1]))
      if text == "" { return 2 }
      print(text)
      return 0
   }
   if mode == "test-fingerprint" {
      if fields.len < 3 || (fields.len - 3) % 2 != 0 { return 2 }
      def text = fingerprints.fingerprint(fields)
      if text == "" { return 2 }
      print(text)
      return 0
   }
   if mode == "test-config" {
      def text = fingerprints.configuration(fields)
      if text == "" { return 2 }
      print(text)
      return 0
   }
   if mode == "test-sig-bin" {
      if fields.len != 4 { return 2 }
      def text = fingerprints.signature_bin(fields)
      if text == "" { return 2 }
      print(text)
      return 0
   }
   if mode == "test-sig-batch" {
      if fields.len == 0 || fields.len % 5 != 0 { return 2 }
      mut list lines = []
      mut int j = 0
      while j < fields.len {
         def list item = [fields[j],fields[j+1],fields[j+2],fields[j+3],fields[j+4]]
         def text = fingerprints.signature_prefix(item)
         if text == "" { return 2 }
         lines = lines.append(text)
         j += 5
      }
      print(str.join(lines,"\n"))
      return 0
   }
   if mode == "fuzz-campaign" || mode == "fuzz-pool" {
      mut plan=[]
      def start=mode=="fuzz-pool" ? 1 : 0
      for i in range(start,fields.len) { plan=plan.append(fields[i]) }
      def jobs = schedule.campaign(plan)
      if jobs.len == 0 { return 2 }
      if start==1 {
         def requested=atoi(fields[0])
         if requested<1 || requested>1024 { return 2 }
         print(requested>jobs.len ? jobs.len : requested)
      }
      for job in jobs { print(job) }
      return 0
   }
   if mode == "fuzz-plan" {
      def text = schedule.plan(fields)
      if text == "" { return 2 }
      print(text)
      return 0
   }
   if mode == "fuzz-synth-shape" {
      def text = synthsel.choose(fields)
      if text == "" { return 2 }
      print(text)
      return 0
   }
   if mode == "fuzz-program-errors" {
      if fields.len != 1 { return 2 }
      for reason in shapefields.program_errors(fields[0]) {
         print(to_str(reason))
      }
      return 0
   }
   if mode == "fuzz-fixture-entries" {
      if fields.len != 1 { return 2 }
      for item in shapefields.fixture_entries(fields[0]) {
         print(to_str(item[0])+" "+to_str(item[1])+" "+to_str(item[2]))
      }
      return 0
   }
   if mode == "fuzz-shape-file" {
      if fields.len != 1 { return 2 }
      for item in shapefields.file_info(fields[0]) { print(to_str(item)) }
      return 0
   }
   if mode == "fuzz-split-lines" {
      if fields.len != 1 { return 2 }
      for line in reducer.split_lines(fields[0]) {
         def text = to_str(line)
         print(to_str(text.len))
         print(text)
      }
      return 0
   }
   if mode == "fuzz-join-lines" {
      if fields.len < 4 { return 2 }
      def int skip_from = atoi(fields[0])
      def int skip_len = atoi(fields[1])
      def int replace_at = atoi(fields[2])
      if skip_from < -1 || skip_len < 0 || replace_at < -1 { return 2 }
      mut list lines = []
      mut int j = 4
      while j < fields.len {
         lines = lines.append(fields[j])
         j += 1
      }
      def text = reducer.join_lines(lines,skip_from,skip_len,replace_at,
         to_str(fields[3]))
      print(to_str(text.len))
      print(text)
      return 0
   }
   if mode == "fuzz-temp-lines" {
      if fields.len == 0 { return 2 }
      for line in fields {
         def text = reducer.temp_prefix(to_str(line))
         print(to_str(text.len))
         print(text)
      }
      return 0
   }
   if mode == "fuzz-shape" || mode == "fuzz-synth-fields" {
      if fields.len != 2 { return 2 }
      def parsed = mode == "fuzz-shape" ?
      shapefields.parse_gen(fields[0],fields[1]) :
      shapefields.parse_synth(fields[0],fields[1])
      if parsed.len != (mode == "fuzz-shape" ? 11 : 37) { return 2 }
      for item in parsed {
         def text = to_str(item)
         print(to_str(text.len))
         print(text)
      }
      return 0
   }
   if mode == "fuzz-case" {
      if fields.len != 5 { return 2 }
      if (fields[3] != "0" && fields[3] != "1") ||
      (fields[4] != "0" && fields[4] != "1") { return 2 }
      def text = params.derive(fields[0],atoi(fields[1]),atoi(fields[2]),
         fields[3] == "1",fields[4] == "1")
      if text == "" { return 2 }
      print(text)
      return 0
   }
   if mode == "fuzz-corpus-meta" {
      if fields.len != 5 { return 2 }
      def int idx = atoi(fields[3])
      if idx < 0 || to_str(idx) != fields[3] { return 2 }
      mut str method = classifier.canonical_generator_method(fields[0])
      if method == "mixed" { method = fields[1] }
      def str prefix = classifier.case_prefix(method)
      print(method)
      print(classifier.source_kind(method,fields[1]))
      print(prefix)
      print(classifier.safe_case_name(prefix,fields[2],idx))
      print(classifier.emission_shape(fields[2]))
      print(classifier.normalize_schedule(fields[4]))
      return 0
   }
   if mode == "fuzz-cache" {
      if fields.len!=1 { return 2 }
      print(classifier.stale_cache(fields[0]) ? 1 : 0)
      return 0
   }
   if mode == "fmt-audit-param-type" {
      if fields.len != 3 { return 2 }
      def list result = fmt_audit.suggest_param_type(fields[0],fields[1],fields[2])
      if result.len != 2 { return 2 }
      def str suggestion = result[0]
      print(suggestion == "" ? "-" : suggestion)
      print(result[1])
      return 0
   }
   if mode == "fmt-audit-return-type" {
      if fields.len != 1 { return 2 }
      def list result = fmt_audit.suggest_return_type(fields[0])
      if result.len != 2 { return 2 }
      def str suggestion = result[0]
      print(suggestion == "" ? "-" : suggestion)
      print(result[1])
      return 0
   }
   if mode == "fmt-audit-discarded" {
      if fields.len != 1 { return 2 }
      def list result = fmt_audit.discarded_list_update(fields[0])
      if result.len != 3 { return 2 }
      if bool(result[0]) {
         print("1")
         print(result[1])
         print(result[2])
      } else { print("0") }
      return 0
   }
   if mode == "fmt-audit-empty-dict" {
      if fields.len != 1 { return 2 }
      def list result = fmt_audit.empty_dict_binding(fields[0])
      if result.len != 2 { return 2 }
      if bool(result[0]) {
         print("1")
         print(result[1])
      } else { print("0") }
      return 0
   }
   if mode == "fmt-audit-receiver-set" {
      if fields.len != 2 { return 2 }
      print(fmt_audit.receiver_set_call(fields[0],fields[1]) ? 1 : 0)
      return 0
   }
   if mode == "fmt-audit-pressure" && fields.len==0 { return 0 }
   if mode == "fmt-audit-summary" {
      def str report=fmt_audit.summary_text(fields)
      if report=="" { return 2 }
      print(report)
      return 0
   }
   if mode == "fmt-audit-more-text" {
      if fields.len != 4 { return 2 }
      def int visible = atoi(fields[0])
      def int shown = atoi(fields[1])
      if visible < 0 || shown < 0 || visible > 1000000 || shown > 1000000 ||
      to_str(visible) != fields[0] || to_str(shown) != fields[1] { return 2 }
      print(fmt_audit.more_text(visible,shown,fields[2],fields[3]))
      return 0
   }
   if mode == "fmt-audit-bug-lines" {
      if fields.len == 0 || fields.len % 3 != 0 { return 2 }
      mut list frozen_names = []
      mut list frozen_lines = []
      mut list frozen_reported = []
      mut list out = []
      mut int j = 0
      while j < fields.len {
         def str ln_text = fields[j]
         def int ln = atoi(ln_text)
         if ln <= 0 || to_str(ln) != ln_text { return 2 }
         def str code = fields[j+1]
         def str blocked = fields[j+2]
         if blocked != "0" && blocked != "1" { return 2 }
         mut str empty = "-"
         if code.len > 0 {
            def list bound = fmt_audit.empty_dict_binding(code)
            if bound.len != 2 { return 2 }
            if bool(bound[0]) {
               empty = to_str(bound[1])
               if frozen_names.len < 32 {
                  frozen_names = frozen_names.append(empty)
                  frozen_lines = frozen_lines.append(ln)
                  frozen_reported = frozen_reported.append(0)
               }
            }
         }
         mut str hits = ""
         mut int k = 0
         while k < frozen_names.len {
            if int(frozen_reported[k]) == 0 &&
            fmt_audit.receiver_set_call(code,to_str(frozen_names[k])) {
               if hits != "" { hits += "," }
               hits += to_str(frozen_names[k])+":"+to_str(frozen_lines[k])
               frozen_reported[k] = 1
            }
            k += 1
         }
         mut str discard = "0"
         mut str receiver = "-"
         mut str method = "-"
         if blocked == "0" && code.len > 0 {
            def list dropped = fmt_audit.discarded_list_update(code)
            if dropped.len != 3 { return 2 }
            if bool(dropped[0]) {
               discard = "1"
               receiver = to_str(dropped[1])
               method = to_str(dropped[2])
            }
         }
         out = out.append(empty+"\t"+discard+"\t"+receiver+"\t"+method+"\t"+
            (hits == "" ? "-" : hits))
         j += 3
      }
      print(str.join(out,"\n"))
      return 0
   }
   if mode == "fuzz-old-writer" {
      if fields.len != 2 { return 2 }
      print(classifier.old_writer(fields[0],fields[1]) ? 1 : 0)
      return 0
   }
   if mode == "fuzz-artifact-kind" {
      if fields.len != 1 { return 2 }
      def kind = classifier.artifact_kind(fields[0])
      print(kind == "" ? "none" : kind)
      return 0
   }
   if mode == "fuzz-artifact-stale" {
      if fields.len != 2 { return 2 }
      print(classifier.artifact_stale(fields[0],fields[1]) ? 1 : 0)
      return 0
   }
   if mode == "fuzz-ir-blockers" {
      if fields.len!=12 { return 2 }
      print(classifier.ir_blockers(fields))
      return 0
   }
   if mode == "fuzz-classify" {
      if fields.len != 5 { return 2 }
      if fields[2] != "0" && fields[2] != "1" { return 2 }
      print(classifier.failure_kind(fields[0],atoi(fields[1]),fields[2] == "1",fields[3],fields[4]))
      return 0
   }
   if mode == "fuzz-worker-classify" {
      if fields.len != 4 { return 2 }
      print(classifier.worker_failure_kind(fields[0],atoi(fields[1]),fields[2],fields[3]))
      return 0
   }
   if mode == "doc-meta-list" && fields.len >= 3 && fields.len % 3 == 0 {
      mut list items = []
      mut j = 0
      while j < fields.len {
         def base = fields[j]
         def path = fields[j+1]
         def source = fields[j+2]
         def metadata = parse(source)
         def route = route_name(base,path)
         mut str title = str(metadata.get("title",""))
         if title == "" { title = title_from_route(route) }
         def keywords = metadata.get("keywords",[])
         mut list quoted_keywords = []
         for word in keywords {
            quoted_keywords = quoted_keywords.append(records.quote(str(word)))
         }
         items = items.append("{\"route\":"+records.quote(route)+",\"title\":"+
            records.quote(title)+",\"keywords\":["+str.join(quoted_keywords,",")+
            "],\"path\":"+records.quote(path)+"}")
         j += 3
      }
      print("["+str.join(items,",")+"]")
      return 0
   }
   if mode == "timing-profile" {
      if fields.len != 0 || suites.len != 8 { return 2 }
      print(records.timing_profile(suites,rows))
      return 0
   }
   if mode=="test-debugger" && fields.len==3 {
      def args=fixtures.debugger(fields[0],fields[1],fields[2])
      if args.len==0 { return 2 }
      for arg in args { print(arg) }
      return 0
   }
   if mode=="test-host" && fields.len==2 {
      if fields[1]!="0" && fields[1]!="1" { return 2 }
      def mask=fixtures.host_services(fields[0],fields[1]=="1")
      if mask<0 { return 2 }
      print(mask)
      return 0
   }
   if mode=="fuzz-promote" && fields.len==2 {
      def leaves=fuzz.promotion(fields[0],fields[1])
      if leaves.len==0 { return 2 }
      for leaf in leaves { print(leaf) }
      return 0
   }
   if mode=="fuzz-deletions" && fields.len==2 {
      def offsets=reducer.deletions(atoi(fields[0]),atoi(fields[1]))
      if offsets.len==0 { return 2 }
      for offset in offsets { print(offset) }
      return 0
   }
   if mode == "bench-index" || mode=="path-order" {
      for id in reports.order(rows,false) { print(id) }
      return 0
   }
   if mode == "clone-occ" || mode == "audit-issue" || mode == "bench-row" ||
   mode == "markdown" || mode == "fmt-audit-issue-text" {
      return fields.len == 0 ? 0 : 2
   }
   if mode == "clone-extend" && fields.len == 0 && query.len > 0 { return 0 }
   if mode == "clone-baseline" && scanning {
      for count in clones.baseline(fields,rows) { print(count) }
      return 0
   }
   if mode == "clone-family" && size>0 && fields.len==0 { return 0 }
   if mode == "clone-align" {
      if fields.len==0 || fields.len%2!=0 { return 2 }
      ;; Bound the entire request before publishing the first result.
      mut int budget=262144
      for i in range(0,fields.len,2) {
         budget-=((fields[i].len>>4)+1)*((fields[i+1].len>>4)+1)
         if budget<0 { return 2 }
      }
      for i in range(0,fields.len,2) {
         def list edits=clones.alignment(fields[i],fields[i+1])
         if edits.len!=7 { return 2 }
         for edit in edits { print(edit) }
      }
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
   if mode == "fuzz-int" && fields.len == 2 {
      def str flag = fields[1]
      if flag != "small" && flag != "wide" { return 2 }
      def str seed = fields[0]
      def src = fuzz.integer_case(seed,flag == "small")
      if src == "" { return 2 }
      print(src)
      return 0
   }
   if (mode == "fuzz-struct" || mode == "fuzz-bits" || mode == "fuzz-atomic" ||
      mode == "fuzz-alias" || mode == "fuzz-gnu" || mode == "fuzz-atomic-supported") &&
   fields.len == 1 {
      def str seed = fields[0]
      mut str src = ""
      if mode == "fuzz-struct" { src = fuzz.struct_case(seed) }
      elif mode == "fuzz-bits" { src = fuzz.bits_case(seed) }
      elif mode == "fuzz-atomic" { src = fuzz.atomic_case(seed) }
      elif mode == "fuzz-alias" { src = fuzz.alias_case(seed) }
      elif mode == "fuzz-gnu" { src = fuzz.gnu_case(seed) }
      else { src = fuzz.atomic_supported_case(seed) }
      if src == "" { return 2 }
      print(src)
      return 0
   }
   if mode == "fuzz-summary" && fields.len == 10 {
      print(fuzz.summary(fields))
      return 0
   }
   if mode == "fuzz-repro" && fields.len >= 13 {
      def report = fuzz.repro(fields)
      if report == "" { return 2 }
      print(report)
      return 0
   }
   if mode == "braces" || mode == "constants" || mode == "format-source" || mode == "format-fix" ||
   mode == "fmt-audit-pattern-lines" || mode == "fmt-audit-param-type" ||
   mode == "fmt-audit-return-type" || mode == "fmt-audit-discarded" ||
   mode == "fmt-audit-empty-dict" || mode == "fmt-audit-receiver-set" ||
   mode == "fmt-audit-bug-lines" || mode == "fmt-audit-more-text" {
      return 0
   }
   if mode=="fuzz-duplicate" && fields.len>0 {
      for i in range(1,fields.len) {
         if fields[i]==fields[0] { print(1) return 0 }
      }
      print(0)
      return 0
   }
   if (mode == "test-route" || mode == "test-cache-row" || mode=="test-cache-hit" || mode=="test-variants") && fields.len == 0 { return 0 }
   if mode=="bench-pack-argv" {
      def args=bench.pack_args(fields)
      if args.len==0 { return 2 }
      for arg in args { print(arg) }
      return 0
   }
   if mode=="bench-pack-manifest" {
      def manifest=bench.pack_manifest(fields)
      if manifest=="" { return 2 }
      print(manifest)
      return 0
   }
   if mode=="bench-pack-report" {
      def report=bench.pack_summary(fields)
      if report=="" { return 2 }
      print(report)
      return 0
   }
   if mode == "bench-source" && fields.len == 3 {
      def source = shapes.source_block(fields[0],fields[1],fields[2])
      if source == "" { return 2 }
      print(source)
      return 0
   }
   if mode == "test-resources" || (mode == "bench-gate" && fields.len == 0) { return 0 }
   if mode == "test-domain" || mode == "test-signature" || mode == "meta" || mode == "sections" { return 0 }
   if fields.len != 0 || (mode != "rank" && mode != "cloc") { return 2 }
   0
}

fn _main() int { run(argv(1),atoi(argv(2))) }

#main { exit(_main()) }
