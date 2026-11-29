;; Analyze per-model Vulkan frame timings produced by engine.ny.
;; ny etc/labs/tests/visual/gltf_perf_report.ny [results.csv] [report.html]
use core
use core.str as str
use core.os (file_read, file_write)
use core.os.args (args)

fn esc(str value) str {
   str.str_replace(str.str_replace(str.str_replace(value, "&", "&amp;"), "<", "&lt;"), ">", "&gt;")
}

fn row_ms(str raw) f64 {
   def cells = str.split(raw, ",")
   str.atof(to_str(cells.get(2, "0")))
}

fn parse_results(str csv) list {
   ;; Keep raw rows in a flat list; avoid nested temporary records and
   ;; preserve the original numeric precision of the recorded timings.
   mut ordered = []
   def lines = str.split(csv, "\n")
   mut i = 1
   while i < lines.len {
      def raw = str.strip(to_str(lines.get(i, "")))
      def cells = str.split(raw, ",")
      if cells.len == 10 && str.atof(to_str(cells.get(2, "0"))) > 0.0 {
         def ms = row_ms(raw)
         mut idx = 0
         while idx < ordered.len && row_ms(to_str(ordered.get(idx, ""))) >= ms { idx += 1 }
         mut next = []
         mut pos = 0
         while pos < ordered.len {
            if pos == idx { next = next.append(raw) }
            next = next.append(to_str(ordered.get(pos, "")))
            pos += 1
         }
         if idx == ordered.len { next = next.append(raw) }
         ordered = next
      }
      i += 1
   }
   ordered
}

fn make_report(str csv_path, str html_path, str comparison_report) int {
   def content = file_read(csv_path)
   if is_err(content) { print("gltf_perf: cannot read " + csv_path) return 1 }
   def rows = parse_results(unwrap(content))
   if rows.len == 0 { print("gltf_perf: no model results") return 1 }
   mut slow_30, slow_60 = 0, 0
   mut worst = 0.0
   mut total_ms = 0.0
   mut html = "<!doctype html><html lang='en'><meta charset='utf-8'>" +
      "<title>Nytrix glTF Vulkan performance</title><style>" +
      "body{font:15px system-ui;background:#161820;color:#eee;max-width:1200px;margin:32px auto}" +
      "table{width:100%;border-collapse:collapse}th{text-align:left;position:sticky;top:0;background:#222733}" +
      "td,th{padding:8px;border-bottom:1px solid #383d49}tr:hover{background:#282d39}" +
      "td.num{font-variant-numeric:tabular-nums;text-align:right}" +
      "p{color:#bac1cc}a{color:#a7c9ff}</style>" +
      "<h1>Nytrix glTF Vulkan performance</h1>" +
      "<p>CPU wall time per submitted frame, after four warmup frames. FPS is an estimated submission rate, " +
      "not GPU timestamp throughput. Each model is measured with the full Editor/Inspector panel visible. " +
      "Reference screenshots use different lighting, cameras, and animation frames.</p>"
   mut body = "<table><thead><tr><th>Model (slowest first)</th><th>Frames</th><th>FPS est.</th><th>Mean ms</th><th>Min ms</th><th>Max ms</th><th>Draws</th><th>Vertices</th><th>Load ms</th></tr></thead><tbody>"
   for raw in rows {
      def row = str.split(to_str(raw), ",")
      if row.len != 10 { print("gltf_perf: invalid sorted row") return 1 }
      def fps = str.atof(to_str(row.get(5, "0")))
      def ms = str.atof(to_str(row.get(2, "0")))
      total_ms += ms
      if ms > worst { worst = ms }
      if fps < 30.0 { slow_30 += 1 }
      if fps < 60.0 { slow_60 += 1 }
      def name = to_str(row.get(0, ""))
      def anchor = str.str_replace(name, " ", "_")
      body += "<tr><td><a href='" + esc(comparison_report) + "#" + esc(anchor) + "'>" + esc(name) + "</a></td>" +
         "<td class='num'>" + esc(to_str(row.get(1, "0"))) + "</td>" +
         "<td class='num'>" + str.to_fixed(fps, 1) + "</td>" +
         "<td class='num'>" + str.to_fixed(ms, 2) + "</td>" +
         "<td class='num'>" + esc(to_str(row.get(3, "0"))) + "</td>" +
         "<td class='num'>" + esc(to_str(row.get(4, "0"))) + "</td>" +
         "<td class='num'>" + esc(to_str(row.get(6, "0"))) + "</td>" +
         "<td class='num'>" + esc(to_str(row.get(7, "0"))) + "</td>" +
         "<td class='num'>" + esc(to_str(row.get(9, "0"))) + "</td></tr>"
   }
   body += "</tbody></table></html>"
   html += "<p>Models: " + to_str(rows.len) + " · under 30 FPS: " + to_str(slow_30) +
      " · under 60 FPS: " + to_str(slow_60) +
      " · mean of model frame times: " + str.to_fixed(total_ms / float(rows.len), 2) + " ms</p>"
   html += body
   if is_err(file_write(html_path, html)) { print("gltf_perf: cannot write " + html_path) return 1 }
   print("gltf_perf: " + to_str(rows.len) + " models; <30 FPS=" + to_str(slow_30) +
      " <60 FPS=" + to_str(slow_60) + " report=" + html_path)
   0
}

def cli = args()
exit(make_report(to_str(cli.get(1, "build/gltf-testing-perf.csv")),
   to_str(cli.get(2, "build/gltf-testing-perf.html")),
   to_str(cli.get(3, "gltf-testing-panel-report.html"))))
