;; Keywords: benchmark report csv markdown geomean
;; Pure benchmark comparison and geomean report rendering helpers.
;; References:
;; - core
;; - core.str
;; - core.math.scalar
module core.comp.tools.bench(pack_args, pack_manifest, pack_summary, gate, matrix_csv, matrix_md, exec_csv, exec_md,
   bench_csv, bench_md, geomean_cell, ratio_cell, grid_rule, grid_row)
use core
use core.str as str
use core.math.scalar (exp, floor)

fn _csv_field(str s) str {
   mut out = Builder(s.len + 2)
   out = builder_append_byte(out, 34)
   mut i = 0
   while i < s.len {
      def int c = load8(s, i)
      if c == 34 { out = builder_append_byte(out, 34) }
      out = builder_append_byte(out, c)
      i += 1
   }
   out = builder_append_byte(out, 34)
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn matrix_csv(list rows) str {
   "Render ny-perf matrix summary.csv content."
   mut out = Builder(rows.len * 192 + 320)
   out = builder_append(out, "case,variant,ok,rc,wall_ms,wall_p95_ms," +
      "wall_min_ms,wall_max_ms,wall_noise_pct,unstable,benchmark_ms,total_ms," +
      "codegen_ms,jit_compile_ms,jit_run_ms,suspect,stdout,stderr\n")
   for r in rows {
      out = builder_append(out, _csv_field(r[0]))
      out = builder_append_byte(out, 44)
      out = builder_append(out, _csv_field(r[1]))
      out = builder_append(out, "," + r[2] + "," + r[3] + "," + r[4] + "," +
         r[5] + "," + r[6] + "," + r[7] + "," + r[8] + "," + r[9] + "," +
         r[10] + "," + r[11] + "," + r[12] + "," + r[13] + "," + r[14] + ",")
      out = builder_append(out, _csv_field(r[15]))
      out = builder_append_byte(out, 44)
      out = builder_append(out, _csv_field(r[16]))
      out = builder_append_byte(out, 44)
      out = builder_append(out, _csv_field(r[17]))
      out = builder_append_byte(out, 10)
   }
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn _matrix_md_header(list f) str {
   mut out = Builder(512)
   out = builder_append(out, "# Nytrix bench (matrix)\n\n```yaml\n" +
      "format: ny-perf-matrix-v1\nsamples: " + f[0] + "\nscale_percent: " +
      f[1] + "\nrows: " + f[2] + "\n")
   if f[3] == "1" {
      out = builder_append(out, "os: " + f[4] + "\ncpu: " + f[5] +
         "\ntarget: " + f[6] + "\nc_compiler: " + f[7] +
         "\nc_compiler_version: " + f[8] + "\nc_flags: " + f[9] +
         "\ncompiler_revision: " + f[10] + "\n")
   }
   out = builder_append(out, "artifacts: {csv: " + f[11] + ", json: " + f[12] +
      "}\n```\n\n")
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn matrix_md(list fields) str {
   "Render ny-perf matrix report.md content."
   def int row_count = str.atoi(fields[2])
   mut rows = []
   mut i = 13
   while i + 19 <= fields.len {
      mut row = []
      mut k = 0
      while k < 19 {
         row = row.append(fields[i + k])
         k += 1
      }
      rows = rows.append(row)
      i += 19
   }
   mut out = Builder(512)
   out = builder_append(out, _matrix_md_header(fields))
   def int top = row_count < 20 ? row_count : 20
   out = builder_append(out, "## Hotspots (wall, top " + str.to_str(top) +
      ")\n\n| # | case | variant | wall_ms | p95_ms | noise_pct | ok | stable " +
      "| bench_ms | total_ms | codegen_ms | jit_compile_ms | jit_run_ms | " +
      "suspect |\n| -: | --- | --- | -: | -: | -: | :-: | :-: | -: | -: | -: " +
      "| -: | -: | --- |\n")
   mut rank = 1
   while rank <= top {
      mut r = []
      mut found = false
      for row in rows {
         if str.atoi(row[18]) == rank {
            r = row
            found = true
            break
         }
      }
      if found {
         out = builder_append(out, "| " + str.to_str(rank) + " | `" + r[0] +
            "` | `" + r[1] + "` | " + r[4] + " | " + r[5] + " | " + r[8] +
            " | " + (r[2] == "true" ? "y" : "n") + " | " +
            (r[9] == "true" ? "n" : "y") + " | " + r[10] + " | " + r[11] +
            " | " + r[12] + " | " + r[13] + " | " + r[14] + " | " + r[15] +
            " |\n")
      }
      rank += 1
   }
   out = builder_append(out,
      "\n## Fastest per case\n\n| case | fastest | wall_ms | total_ms | " +
      "codegen_ms | jit_compile_ms | bench_ms |\n| --- | --- | -: | -: | -: " +
      "| -: | -: |\n")
   mut p = 0
   while p < rows.len {
      def cname = rows[p][0]
      mut best = -1
      mut best_wall = 0.0
      mut j = p
      while j < rows.len && rows[j][0] == cname {
         if rows[j][2] == "true" {
            def wall = str.atof(rows[j][4])
            if best < 0 || wall < best_wall {
               best = j
               best_wall = wall
            }
         }
         j += 1
      }
      if best >= 0 {
         def r = rows[best]
         out = builder_append(out, "| `" + r[0] + "` | `" + r[1] + "` | " +
            r[4] + " | " + r[11] + " | " + r[12] + " | " + r[13] + " | " +
            r[10] + " |\n")
      }
      p = j
   }
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn exec_csv(list rows) str {
   "Render ny-perf executable comparison summary.csv content."
   mut out = Builder(rows.len * 160 + 220)
   out = builder_append(out, "label,path,ok,rc,wall_ms,wall_p95_ms,wall_min_ms," +
      "wall_max_ms,wall_noise_pct,unstable,ratio_to_fastest,stdout,stderr\n")
   for r in rows {
      out = builder_append(out, _csv_field(r[0]))
      out = builder_append_byte(out, 44)
      out = builder_append(out, _csv_field(r[1]))
      out = builder_append(out, "," + r[2] + "," + r[3] + "," + r[4] + "," +
         r[5] + "," + r[6] + "," + r[7] + "," + r[8] + "," + r[9] + "," +
         r[10] + ",")
      out = builder_append(out, _csv_field(r[11]))
      out = builder_append_byte(out, 44)
      out = builder_append(out, _csv_field(r[12]))
      out = builder_append_byte(out, 10)
   }
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn exec_md(list fields) str {
   "Render ny-perf executable comparison report.md content."
   def int arg_count = str.atoi(fields[14])
   mut out = Builder(512)
   out = builder_append(out, "# Nytrix bench (exec)\n\n```yaml\n" +
      "format: ny-perf-exec-v1\nsamples: " + fields[0] + "\ntimeout_sec: " +
      fields[1] + "\ntargets: " + fields[2] + "\nnoise_limit_pct: " + fields[3] +
      "\n")
   if fields[4] == "1" {
      out = builder_append(out, "os: " + fields[5] + "\ncpu: " + fields[6] +
         "\ntarget: " + fields[7] + "\nc_compiler: " + fields[8] +
         "\nc_compiler_version: " + fields[9] + "\nc_flags: " + fields[10] +
         "\ncompiler_revision: " + fields[11] + "\n")
   }
   out = builder_append(out, "artifacts: {csv: " + fields[12] + ", json: " +
      fields[13] + "}\nargs: [")
   mut ai = 0
   while ai < arg_count {
      if ai > 0 { out = builder_append(out, ", ") }
      out = builder_append(out, fields[15 + ai])
      ai += 1
   }
   out = builder_append(out, "]\n```\n\n| # | target | ok | rc | wall_ms | " +
      "p95_ms | noise_pct | stable | x_fastest |\n| -: | --- | :-: | -: | -: " +
      "| -: | -: | :-: | -: |\n")
   mut pos = 15 + arg_count
   mut idx = 0
   def int row_count = (fields.len - 15 - arg_count) / 13
   while idx < row_count {
      def r = [fields[pos], fields[pos + 1], fields[pos + 2], fields[pos + 3],
         fields[pos + 4], fields[pos + 5], fields[pos + 6], fields[pos + 7],
         fields[pos + 8], fields[pos + 9], fields[pos + 10], fields[pos + 11],
         fields[pos + 12]]
      out = builder_append(out, "| " + str.to_str(idx + 1) + " | `" + r[0] +
         "` | " + (r[2] == "true" ? "y" : "n") + " | " + r[3] + " | " + r[4] +
         " | " + r[5] + " | " + r[8] + " | " +
         (r[9] == "true" ? "n" : "y") + " | " + r[10] + " |\n")
      pos += 13
      idx += 1
   }
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn _bench_csv_header() str {
   "benchmark,backend,engine,cache,status,checksum,ny_checksum,llvm_checksum,c_checksum,checksum_ok," +
   "ny_native_ms,ny_compile_ms,ny_link_ms,ny_opt_ms,ny_total_ms,ny_jit_compile_ms,ny_jit_run_ms," +
   "ny_code_bytes,ny_code_bytes_seen,ny_specialization_code_bytes,ny_specialization_code_functions," +
   "ny_specialization_max_function_bytes,ny_specialization_metrics_seen,ny_peak_compiler_rss_kb," +
   "ny_peak_compiler_rss_seen,ny_llvm_ms,llvm_total_ms,c_ms,c_total_ms,driver_wall_ms,native_ratio," +
   "llvm_ratio,native_llvm_ratio,native_ratio_valid,llvm_ratio_valid,native_llvm_ratio_valid,ny_rc," +
   "llvm_rc,c_rc,ny_failures,llvm_failures,c_failures,ny_runs,llvm_runs,c_runs,ny_min,ny_max,ny_p95," +
   "ny_dispersion_pct,ny_noise_pct,ny_unstable,llvm_min,llvm_max,llvm_p95,llvm_dispersion_pct," +
   "llvm_noise_pct,llvm_unstable,c_min,c_max,c_p95,c_dispersion_pct,c_noise_pct,c_unstable," +
   "native_c_budget,native_llvm_budget,compile_ms_budget,code_bytes_budget," +
   "specialization_code_bytes_budget,specialization_function_bytes_budget,compiler_rss_budget_kb," +
   "ny_static_metrics_seen,ny_runtime_calls,ny_dynamic_ops,ny_tag_checks,ny_box_unbox," +
   "ny_heap_allocations,ny_bounds_checks,ny_direct_calls,ny_indirect_calls,ny_unknown_effects," +
   "ny_alias_unresolved,ny_vector_attempted,ny_vector_rejected,ny_vectorized,ny_spills,ny_reloads," +
   "ny_hw_counters_seen,ny_hw_cycles,ny_hw_instructions,ny_hw_branches,ny_hw_branch_misses," +
   "ny_hw_cache_misses,llvm_hw_counters_seen,llvm_hw_cycles,llvm_hw_instructions,llvm_hw_branches," +
   "llvm_hw_branch_misses,llvm_hw_cache_misses,ny_runtime_counters_seen,ny_runtime_alloc_count," +
   "ny_runtime_realloc_count,static_budget_mask,heap_allocations_budget,runtime_calls_budget," +
   "bounds_checks_budget,indirect_calls_budget,unknown_effects_budget,alias_unresolved_budget," +
   "spills_budget,reloads_budget,budget_failed,ny_timing_source,llvm_timing_source,c_timing_source," +
   "os,arch,cpu_model,target,target_features,compiler_binary,compiler_binary_fnv64," +
   "compiler_revision,c_compiler,c_compiler_version,c_flags,opt_level,profile,tier,engine," +
   "cache_setting,samples,warmups,fixture_workers,route_workers,runtime_counters_enabled,nyc_ms," +
   "nyc_available,nyc_note,nyc_runs,nyc_rc,nyc_failures,nyc_checksum,nyc_timing_source,nyc_total_ms," +
   "nyc_min,nyc_max,nyc_p95,nyc_noise_pct,nyc_dispersion_pct,nyc_unstable,nyc_compiler," +
   "nyc_compiler_version,nyc_flags,nyc_c_ratio,nyc_c_comparable,llvm_compile_ms,c_compile_ms," +
   "nyc_compile_ms,gcc_ms,gcc_compile_ms,gcc_available,gcc_note,gcc_runs,gcc_rc,gcc_failures," +
   "gcc_checksum,gcc_timing_source,gcc_total_ms,gcc_min,gcc_max,gcc_p95,gcc_noise_pct," +
   "gcc_dispersion_pct,gcc_unstable,gcc_compiler,gcc_compiler_version,gcc_flags,ny_gcc_ratio," +
   "ny_gcc_comparable,gcc_c_ratio,gcc_c_comparable,native_llvm_confirmation_seen," +
   "native_llvm_confirmation_ratio,native_llvm_confirmation_passed,native_c_confirmation_seen," +
   "native_c_confirmation_ratio,native_c_confirmation_passed" + "\n"
}

fn bench_csv(list fields) str {
   "Render the full ny-test benchmark CSV from marked cells (R raw, Q quoted)."
   if fields.len == 0 || fields.len % 187 != 0 { return "" }
   mut out = Builder(fields.len * 3 + 4096)
   out = builder_append(out, _bench_csv_header())
   mut i = 0
   while i < fields.len {
      if i > 0 { out = builder_append_byte(out, 10) }
      mut col = 0
      while col < 187 {
         if col > 0 { out = builder_append_byte(out, 44) }
         def cell = fields[i + col]
         if cell.len < 1 {
            builder_free(out)
            return ""
         }
         def int kind = load8(cell, 0)
         def text = str._substr(cell, 1, cell.len)
         if kind == 81 {
            out = builder_append(out, _csv_field(text))
         } elif kind == 82 {
            out = builder_append(out, text)
         } else {
            builder_free(out)
            return ""
         }
         col += 1
      }
      i += 187
   }
   out = builder_append_byte(out, 10)
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn _bench_md_main_header() str {
   "| benchmark | backend | engine | status | NYR compile | LLVM compile | " +
   "GCC compile | NYR time | NYR p95 | Ny noise | Ny code bytes | mono " +
   "bytes | mono max fn bytes | compiler peak RSS KiB | LLVM time | LLVM " +
   "p95 | LLVM noise | C time | C p95 | C noise | GCC time | GCC p95 | " +
   "GCC noise | NYC time | NYC p95 | NYC noise | NYR/C | NYR/GCC | " +
   "NYR/LLVM | NYC/C |\n"
}

fn _bench_md_main_rule() str {
   "| --- | --- | --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | " +
   "---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | " +
   "---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | " +
   "---: | ---: |\n"
}

fn _bench_md_metrics_header() str {
   "\n| benchmark | alloc sites | runtime allocs | runtime reallocs | " +
   "runtime helpers | bounds checks | dynamic ops | indirect calls | " +
   "unknown effects | alias unresolved | spills | reloads | " +
   "vectorized/attempted | NYR cycles | LLVM cycles | NYR instructions " +
   "| LLVM instructions | NYR branch misses | LLVM branch misses | NYR " +
   "cache misses | LLVM cache misses |\n"
}

fn _bench_md_metrics_rule() str {
   "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | " +
   "---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | " +
   "---: | ---: | ---: |\n"
}

fn _bench_md_row(ptr out, list fields, int start, int cols) ptr {
   mut row = builder_append_byte(out, 124)
   mut col = 0
   while col < cols {
      if col > 0 {
         row = builder_append(row, " | ")
      } else {
         row = builder_append_byte(row, 32)
      }
      row = builder_append(row, fields[start + col])
      col += 1
   }
   row = builder_append(row, " |\n")
   row
}

fn bench_md(list fields) str {
   "Render the full ny-test benchmark Markdown report."
   if fields.len < 2 { return "" }
   mut int i = 0
   def str flag = fields[0]
   if flag != "0" && flag != "1" { return "" }
   mut out = Builder(fields.len * 2 + 4096)
   out = builder_append(out, "# Nytrix bench\n\n")
   i = 1
   if flag == "1" {
      if fields.len < i + 28 {
         builder_free(out)
         return ""
      }
      out = builder_append(out, "```yaml\nformat: ny-bench-v2\n" +
         "os: " + fields[i] + "\narch: " + fields[i+1] +
         "\ncpu: " + fields[i+2] + "\ntarget: " + fields[i+3] + "\n" +
         "target_features: " + fields[i+4] + "\ncompiler: " + fields[i+5] +
         "\ncompiler_fingerprint: " + fields[i+6] + "\ncompiler_revision: " +
         fields[i+7] + "\n" +
         "c_compiler: " + fields[i+8] + "\nc_compiler_version: " +
         fields[i+9] + "\nc_flags: " + fields[i+10] + "\n" +
         "gcc_compiler: " + fields[i+11] + "\ngcc_compiler_version: " +
         fields[i+12] + "\ngcc_flags: " + fields[i+13] + "\n" +
         "nyc_compiler: " + fields[i+14] + "\nnyc_compiler_version: " +
         fields[i+15] + "\nnyc_flags: " + fields[i+16] + "\n" +
         "opt: " + fields[i+17] + "\nprofile: " + fields[i+18] +
         "\ntier: " + fields[i+19] + "\nengine: " + fields[i+20] +
         "\ncache: " + fields[i+21] + "\n" +
         "samples: " + fields[i+22] + "\nwarmups: " + fields[i+23] +
         "\nfixture_workers: " + fields[i+24] + "\nruntime_counters: " +
         fields[i+25] + "\nnoise_limit_pct: " + fields[i+26] + "\n```\n\n")
      i += 27
   }
   if i >= fields.len {
      builder_free(out)
      return ""
   }
   def int rows = str.atoi(fields[i])
   i += 1
   if rows < 0 || rows > (fields.len - i) / 51 {
      builder_free(out)
      return ""
   }
   if fields.len != i + rows * 51 {
      builder_free(out)
      return ""
   }
   out = builder_append(out, _bench_md_main_header())
   out = builder_append(out, _bench_md_main_rule())
   mut int r = 0
   while r < rows {
      out = _bench_md_row(out, fields, i + r * 30, 30)
      r += 1
   }
   i += rows * 30
   out = builder_append(out, _bench_md_metrics_header())
   out = builder_append(out, _bench_md_metrics_rule())
   r = 0
   while r < rows {
      out = _bench_md_row(out, fields, i + r * 21, 21)
      r += 1
   }
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn _fixed2(f64 value) str {
   def int scaled = int(floor(value * 100.0 + 0.5))
   def int whole = scaled / 100
   def int frac = scaled - whole * 100
   str.to_str(whole) + "." +
   (frac < 10 ? "0" + str.to_str(frac) : str.to_str(frac))
}

fn ratio_cell(str value_text) str {
   "Format a positive ratio for the geomean tables."
   def f64 value = str.atof(value_text)
   if value > 0.0 && value < 0.01 { return "<0.01x" }
   _fixed2(value) + "x"
}

fn geomean_cell(str log_sum_text, str count_text) str {
   "Render one geomean ratio cell from a log-sum and sample count."
   def int count = str.atoi(count_text)
   if count <= 0 { return "—" }
   def f64 log_sum = str.atof(log_sum_text)
   def f64 ratio = exp(log_sum / float(count))
   ratio_cell(str.to_fixed(ratio, 10)) + " (n=" + str.to_str(count) + ")"
}

fn _disp_width(str s) int {
   mut width = 0
   mut i = 0
   while i < s.len {
      if (load8(s, i) & 192) != 128 { width += 1 }
      i += 1
   }
   width
}

fn grid_rule(int skip, list widths) str {
   "Render a geomean table horizontal rule."
   mut out = Builder(256)
   out = builder_append(out, "  +")
   mut i = 0
   while i < widths.len {
      if i != skip {
         out = builder_append(out, str.repeat("-", str.atoi(widths[i]) + 2))
         out = builder_append_byte(out, 43)
      }
      i += 1
   }
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn grid_row(int skip, list widths, list cells) str {
   "Render a geomean table row with fixed-width columns."
   mut out = Builder(256)
   out = builder_append(out, "  |")
   mut i = 0
   while i < widths.len {
      if i != skip {
         out = builder_append_byte(out, 32)
         def cell = i < cells.len ? str(cells[i]) : ""
         out = builder_append(out, cell)
         def int pad = str.atoi(widths[i]) - _disp_width(cell)
         if pad > 0 { out = builder_append(out, str.repeat(" ", pad)) }
         out = builder_append(out, " |")
      }
      i += 1
   }
   def result = builder_to_str(out)
   builder_free(out)
   result
}

fn gate(str baseline,str median) int {
   "Classify missing, stable, regressed and improved benchmark samples."
   def f64 base = str.atof(baseline)
   if base <= 0.0 { return 0 }
   def f64 pct = ((str.atof(median)-base)/base)*100.0
   if pct > 10.0 { return 2 }
   if pct < -10.0 { return 3 }
   1
}

fn pack_args(list v) list {
   "Build the benchmark invocation without parsing any path as command text."
   if v.len==4 {
      if v[0]=="nyc" { return [v[1],"-O3","--all",v[2],v[3]] }
      if v[0]=="objdump" { return [v[1],"-dr","-Mintel",v[2]] }
      if v[0]!="nyr" && v[0]!="llvm" { return [] }
      mut command=[v[1],"-O3","--no-progress"]
      if v[0]=="nyr" { command=command.append("--native-backend=x86_64").append("--native-only") }
      else { command=command.append("--native-backend=llvm") }
      return command.append("--run=none").append("--output").append(v[3]).append(v[2])
   }
   if v.len!=9 { return [] }
   mut args=[v[0],"--bin",v[1],"--bench","--jobs",v[2],"--bench-engine","native",
      "--bench-opt","O3","--bench-run",v[3],"--bench-warmup","1","--bench-timeout",v[4],
      "--bench-correctness","--bench-code-metrics","--bench-compare-llvm",
      "--bench-out-json",v[5],"--bench-out-csv",v[6],"--bench-report-md",v[7],"--bench-evidence"]
   if v[8]!="" { args=args.append("--pattern").append(v[8]) }
   args
}

fn pack_summary(list fields) str {
   if fields.len%4!=0 { return "" }
   mut failures=[]
   mut i=0
   while i<fields.len {
      if fields[i+2]!="0" {
         def label=fields[i+1]=="" ? "(suite)" : fields[i+1]
         failures=failures.append("- `"+fields[i]+"` "+label+": exit "+fields[i+2]+", `"+fields[i+3]+"`")
      }
      i+=4
   }
   str.join(["# Nytrix benchmark evidence","",
         "These results describe the build host, not the recipient host.",
         "Compare checksums and failures before performance. Do not compare unvalidated timings.",
         "Assembly generation finishes before benchmark timing begins.",
         "The native benchmark report already compares NYR, LLVM, C, and NYC.",
         "The NYC artifacts are compile/disassembly evidence, not NYC runtime speed measurements.","",
         "## Summary","","- Commands: "+to_str(int(fields.len/4)),"- Failures: "+to_str(failures.len),
         "- Benchmark report: `native/`","- Native/LLVM/NYC assembly: `disassembly/`",
         "- Complete command lines, exit codes, durations: `manifest.json`","","## Failures","",
         failures.len==0 ? "None" : str.join(failures,"\n")],"\n")
}

fn pack_manifest(list v) str {
   "Render a benchmark pack from JSON-escaped host values and ordered command records."
   if v.len<10 || (v.len-10)%8!=0 { return "" }
   mut lines=["{","  \"schema\": 1,","  \"generated_utc\": "+v[0]+",","  \"host\": {",
      "    \"platform\": "+v[1]+",","    \"machine\": "+v[2]+",","    \"python\": \"N/A\"","  },",
      "  \"settings\": {","    \"runs\": "+v[3]+",","    \"timeout\": "+v[4]+",",
      "    \"pattern\": "+v[5]+",","    \"opt\": 3,","    \"jobs\": "+v[6]+",",
      "    \"asm_jobs\": "+v[7]+",","    \"asm_all\": "+v[8]+",","    \"asm_cache\": "+v[9]+",",
      "    \"concurrent_asm\": false","  },","  \"routes\": {",
      "    \"native\": \"NYR benchmark runner with LLVM/C/NYC comparisons\",",
      "    \"nyr\": \"NYR relocatable object disassembly\",",
      "    \"llvm\": \"LLVM relocatable object disassembly\",",
      "    \"nyc\": \"NYC C frontend relocatable object disassembly\"","  },","  \"commands\": ["]
   mut i=10
   while i<v.len {
      lines=lines.append("    {").append("      \"route\": "+v[i]+",")
      if v[i+1]!="\"\"" { lines=lines.append("      \"fixture\": "+v[i+1]+",") }
      lines=lines.append("      \"argv\": "+v[i+2]+",").append("      \"exit_code\": "+v[i+3]+",")
      lines=lines.append("      \"seconds\": "+v[i+4]+",")
      mut last="      \"log\": "+v[i+5]
      if v[i+6]=="1" { last+=",\n      \"cached\": true" }
      if v[i+7]!="\"\"" { last+=",\n      \"error\": "+v[i+7] }
      i+=8
      lines=lines.append(last).append(i<v.len ? "    }," : "    }")
   }
   str.join(lines.append("  ]").append("}"),"\n")
}
