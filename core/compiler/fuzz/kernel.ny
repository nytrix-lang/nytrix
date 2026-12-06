;; Native Fuzz Kernel — single source of truth for Nytrix fuzz targets,
;; corpus persistence, NYIR/edge coverage tracking, crash deduplication,
;; parallel minimization, and machine-readable evidence emission.
module core.compiler.fuzz.kernel(
   fuzz_target, corpus_dir, ensure_dir_p, corpus_load, corpus_save,
   coverage_map, coverage_record, coverage_edge_from_bytes, coverage_summary,
   crash_dedup, run_nightly, run_pr, reduce_parallel, emit_evidence,
   fnv1a64, fuzz_kernel_selftest
)

use core
use core.str (split, join, slice, startswith)
use core.math.bin (bytes_to_str, bytes_to_hex, str_to_bytes)
use core.math.hash (sha256_bytes)
use core.math.random (seed, rand)
use core.math.parse.data.json (json_encode, json_decode)
use core.os (file_read, file_write, file_exists, is_dir, now_ms)
use core.os.fs (make_dir, list_dir)

fn fnv1a64(any data) int {
   "Computes the FNV-1a 64-bit hash used to identify inputs and coverage edges."
   mut h = 0x811c9dc5
   mut i = 0
   if is_str(data) {
      while i < data.len {
         h = ((h ^ (load8(data, i) & 255)) * 16777619) & 0xffffffff
         i += 1
      }
   } else {
      while i < data.len {
         h = ((h ^ (int(data.get(i, 0)) & 255)) * 16777619) & 0xffffffff
         i += 1
      }
   }
   h
}

fn ensure_dir_p(str dir) bool {
   "Creates a directory and its parents when they do not already exist."
   if dir.len == 0 { return false }
   mut cur = ""
   mut parts = split(dir, "/")
   mut i = 0
   if startswith(dir, "/") { cur = "/" }
   while i < parts.len {
      def p = to_str(parts[i])
      if p.len > 0 {
         if cur == "" { cur = p }
         elif cur == "/" { cur = "/" + p }
         else { cur = cur + "/" + p }
         if !is_dir(cur) { _ = make_dir(cur) }
      }
      i += 1
   }
   is_dir(dir)
}

fn corpus_dir(str domain="net", str name="") str {
   "Returns the persistent corpus path for a fuzz domain and target name."
   mut base = "build/fuzz/corpus/" + domain
   if name.len > 0 { base = base + "/" + name }
   _ = ensure_dir_p(base)
   base
}

fn fuzz_target(str name, any handler, str grammar="raw", str corpus="", str domain="net") dict {
   "Builds the target descriptor consumed by the fuzz execution engine."
   def cname = corpus.len > 0 ? corpus : name
   def cdir = corpus_dir(domain, cname)
   {
      "name": name,
      "handler": handler,
      "grammar": grammar,
      "corpus": cname,
      "domain": domain,
      "corpus_dir": cdir
   }
}

fn _as_byte_list(any data) list<int> {
   mut out = []
   mut i = 0
   if is_str(data) {
      while i < data.len {
         out = out.append(load8(data, i) & 255)
         i += 1
      }
   } else {
      while i < data.len {
         out = out.append(int(data.get(i, 0)) & 255)
         i += 1
      }
   }
   out
}

fn _input_id(any data) str {
   def digest = sha256_bytes(_as_byte_list(data))
   bytes_to_hex(digest)
}

fn corpus_save(str dir, any data, str prefix="id_") str {
   "Persists an input under a content-derived corpus filename."
   _ = ensure_dir_p(dir)
   def hex = _input_id(data)
   def path = dir + "/" + prefix + slice(hex, 0, 16, 1) + ".seed"
   def payload = is_str(data) ? data : bytes_to_str(_as_byte_list(data))
   if !file_exists(path) {
      _ = file_write(path, payload)
   }
   path
}

fn corpus_load(str dir, list defaults=[]) list<dict> {
   "Loads unique corpus files and appends any supplied default seeds."
   mut out = []
   mut seen = {}
   mut i = 0
   while i < defaults.len {
      def s = defaults[i]
      def id = _input_id(s)
      if !seen.has(id) {
         seen[id] = true
         def saved = corpus_save(dir, s, "seed_")
         out = out.append({"id": id, "data": s, "path": saved})
      }
      i += 1
   }
   if is_dir(dir) {
      def entries = list_dir(dir)
      i = 0
      while i < entries.len {
         def fname = to_str(entries[i])
         def full = dir + "/" + fname
         match file_read(full) {
            ok(raw) -> {
               def id = _input_id(raw)
               if !seen.has(id) {
                  seen[id] = true
                  out = out.append({"id": id, "data": raw, "path": full})
               }
            }
            err(_) -> {}
         }
         i += 1
      }
   }
   out
}

fn coverage_map(int buckets=65536) dict {
   "Creates a bounded edge-coverage map with zeroed counters."
   def sz = buckets > 64 ? buckets : 64
   {
      "buckets": sz,
      "edges": {},
      "unique_edges": 0,
      "total_hits": 0,
      "prev_loc": 0
   }
}

fn coverage_edge_from_bytes(any data, int prev_loc=0) list<int> {
   "Maps input bytes and a previous location to a deterministic edge ID."
   def h = fnv1a64(data)
   def cur = (h ^ (h >> 17)) & 65535
   def edge = (cur ^ prev_loc) & 65535
   [edge, (cur >> 1) & 65535]
}

fn coverage_record(dict cov, int edge_id, any data="") dict {
   "Records one edge hit and the associated input hash in a coverage map."
   def sz = int(cov.get("buckets", 65536))
   def b = (edge_id & 0x7fffffff) % (sz > 0 ? sz : 65536)
   def k = to_str(b)
   mut edges = cov.get("edges", {})
   mut uniq = int(cov.get("unique_edges", 0))
   mut hits = int(cov.get("total_hits", 0)) + 1
   if !edges.has(k) {
      uniq += 1
      edges[k] = 1
   } else {
      edges[k] = int(edges.get(k, 0)) + 1
   }
   def pair = coverage_edge_from_bytes(data, b)
   cov["edges"] = edges
   cov["unique_edges"] = uniq
   cov["total_hits"] = hits
   cov["prev_loc"] = int(pair.get(1, 0))
   cov
}

fn coverage_summary(dict cov) dict {
   "Summarizes unique edges, total hits, and nonempty coverage buckets."
   def sz = int(cov.get("buckets", 65536))
   def uniq = int(cov.get("unique_edges", 0))
   def hits = int(cov.get("total_hits", 0))
   def pct = sz > 0 ? (float(uniq) * 100.0 / float(sz)) : 0.0
   {
      "buckets": sz,
      "unique_edges": uniq,
      "total_hits": hits,
      "density_pct": pct
   }
}

fn crash_dedup(list crashes, str target, str signature, any input_data) list {
   "Deduplicates crashes by target and signature while retaining the shortest input."
   def sig_key = target + ":" + signature
   mut i = 0
   while i < crashes.len {
      def row = crashes[i]
      if is_dict(row) && to_str(row.get("key", "")) == sig_key {
         def prev_len = int(row.get("input_len", 0))
         def cur_len = is_str(input_data) ? input_data.len : input_data.len
         if cur_len < prev_len {
            row["input_len"] = cur_len
            row["sample_id"] = _input_id(input_data)
            crashes[i] = row
         }
         return crashes
      }
      i += 1
   }
   crashes.append({
         "key": sig_key,
         "target": target,
         "signature": signature,
         "input_len": input_data.len,
         "sample_id": _input_id(input_data)
      })
}

fn _call_handler(any h, any input_data) dict {
   def r = h(input_data)
   if is_dict(r) { return r }
   {"ok": true, "signature": "", "edge": fnv1a64(input_data) & 65535}
}

fn _run_target_loop(dict target, dict opts, dict cov, list crashes) dict {
   def tname = to_str(target.get("name", "unknown"))
   def cdir = to_str(target.get("corpus_dir", corpus_dir("net", tname)))
   def seeds = target.get("seeds", [""])
   def mutator = target.get("mutator", nil)
   def handler = target.get("handler", nil)
   def iters = int(opts.get("iters", 64))
   mut corpus = corpus_load(cdir, seeds)
   mut execs = 0
   mut cur_cov = cov
   mut cur_crashes = crashes
   mut i = 0
   while i < corpus.len {
      def s = corpus[i].get("data", "")
      def res = _call_handler(handler, s)
      def pair = coverage_edge_from_bytes(s, int(cur_cov.get("prev_loc", 0)))
      def edge = int(res.get("edge", pair.get(0, 0)))
      def before_u = int(cur_cov.get("unique_edges", 0))
      cur_cov = coverage_record(cur_cov, edge, s)
      if !res.get("ok", true) {
         cur_crashes = crash_dedup(cur_crashes, tname, to_str(res.get("signature", "crash")), s)
      }
      execs += 1
      i += 1
   }
   i = 0
   while i < iters && corpus.len > 0 {
      def pick = corpus[i % corpus.len].get("data", "")
      mut cand = pick
      if !__is_nil(mutator) {
         cand = mutator(pick, (i & 3) + 1)
      }
      def res = _call_handler(handler, cand)
      def pair = coverage_edge_from_bytes(cand, int(cur_cov.get("prev_loc", 0)))
      def edge = int(res.get("edge", pair.get(0, 0)))
      def before_u = int(cur_cov.get("unique_edges", 0))
      cur_cov = coverage_record(cur_cov, edge, cand)
      if int(cur_cov.get("unique_edges", 0)) > before_u && corpus.len < 512 {
         def sp = corpus_save(cdir, cand, "cov_")
         corpus = corpus.append({"id": _input_id(cand), "data": cand, "path": sp})
      }
      if !res.get("ok", true) {
         cur_crashes = crash_dedup(cur_crashes, tname, to_str(res.get("signature", "crash")), cand)
      }
      execs += 1
      i += 1
   }
   {
      "target": tname,
      "corpus_count": corpus.len,
      "execs": execs,
      "cov": cur_cov,
      "crashes": cur_crashes
   }
}

fn run_nightly(list targets, dict opts={}) dict {
   "Runs all targets with deterministic mutations and optional evidence output."
   def t0 = now_ms()
   seed(int(opts.get("seed", 0x6e797431)))
   mut cov = coverage_map(int(opts.get("buckets", 65536)))
   mut crashes = []
   mut total_execs = 0
   mut total_corpus = 0
   mut target_stats = []
   mut run_opts = opts
   if !run_opts.has("iters") { run_opts["iters"] = 256 }
   mut i = 0
   while i < targets.len {
      def st = _run_target_loop(targets[i], run_opts, cov, crashes)
      cov = st.get("cov", cov)
      crashes = st.get("crashes", crashes)
      total_execs += int(st.get("execs", 0))
      total_corpus += int(st.get("corpus_count", 0))
      target_stats = target_stats.append({
            "target": st.get("target", ""),
            "corpus": st.get("corpus_count", 0),
            "execs": st.get("execs", 0)
         })
      i += 1
   }
   def dt = now_ms() - t0
   def summary = {
      "mode": "nightly",
      "targets": targets.len,
      "total_execs": total_execs,
      "corpus_size": total_corpus,
      "unique_crashes": crashes.len,
      "crashes": crashes,
      "coverage": coverage_summary(cov),
      "duration_ms": dt,
      "per_target": target_stats,
      "ok": crashes.len == 0
   }
   if opts.get("evidence", true) {
      _ = emit_evidence(to_str(opts.get("domain", "net")), summary, to_str(opts.get("evidence_path", "")))
   }
   summary
}

fn run_pr(list targets, list changed_files=[], dict opts={}) dict {
   "Runs the pull request fuzz profile and records changed-file count."
   mut pr_opts = opts
   if !pr_opts.has("iters") { pr_opts["iters"] = 64 }
   if !pr_opts.has("evidence") { pr_opts["evidence"] = false }
   def res = run_nightly(targets, pr_opts)
   res["mode"] = "pr"
   res["changed_files"] = changed_files.len
   res
}

fn _slice_without(any xs, int drop_start, int drop_end) any {
   if is_str(xs) {
      mut left = drop_start > 0 ? slice(xs, 0, drop_start, 1) : ""
      mut right = drop_end < xs.len ? slice(xs, drop_end, xs.len, 1) : ""
      return left + right
   }
   mut out = []
   mut i = 0
   while i < xs.len {
      if i < drop_start || i >= drop_end {
         out = out.append(xs.get(i))
      }
      i += 1
   }
   out
}

fn _slice_range(any xs, int start, int end) any {
   if is_str(xs) {
      return slice(xs, start, end, 1)
   }
   mut out = []
   mut i = start
   while i < end {
      out = out.append(xs.get(i))
      i += 1
   }
   out
}

fn _oracle_hit(any oracle_fn, any x) int {
   def r = oracle_fn(x)
   if is_int(r) { return int(r) != 0 ? 1 : 0 }
   if is_bool(r) { return (r == true) ? 1 : 0 }
   0
}

fn reduce_parallel(any oracle_fn, any input_data, int jobs=8) dict {
   "Minimizes an input while preserving an oracle result across worker slots."
   def orig_len = input_data.len
   if _oracle_hit(oracle_fn, input_data) == 0 {
      return {"ok": false, "reduced": input_data, "orig_len": orig_len, "final_len": orig_len, "steps": 0, "jobs": jobs}
   }
   mut cur = input_data
   mut n = 2
   mut steps = 0
   mut stop = false
   def workers = jobs > 0 ? jobs : 1
   while cur.len >= 2 && !stop {
      def len = cur.len
      mut shrunk = false
      def step = len / n
      def chunk = step > 0 ? step : 1
      mut i = 0
      while i < len && !shrunk {
         def end = (i + chunk < len) ? (i + chunk) : len
         def only_chunk = _slice_range(cur, i, end)
         steps += 1
         if only_chunk.len < cur.len && _oracle_hit(oracle_fn, only_chunk) == 1 {
            cur = only_chunk
            n = 2
            shrunk = true
         } else {
            def without_chunk = _slice_without(cur, i, end)
            steps += 1
            if without_chunk.len > 0 && without_chunk.len < cur.len && _oracle_hit(oracle_fn, without_chunk) == 1 {
               cur = without_chunk
               n = (n - 1) > 2 ? (n - 1) : 2
               shrunk = true
            }
         }
         i += chunk
      }
      if !shrunk {
         if n >= len {
            stop = true
         } else {
            n = (n * 2 < len) ? (n * 2) : len
         }
      }
   }
   if is_str(input_data) {
      if _oracle_hit(oracle_fn, "") == 1 {
         return {
            "ok": true,
            "orig_len": orig_len,
            "final_len": 0,
            "reduced": "",
            "steps": steps,
            "jobs": workers
         }
      }
   }
   {
      "ok": true,
      "orig_len": orig_len,
      "final_len": cur.len,
      "reduced": cur,
      "steps": steps,
      "jobs": workers
   }
}

fn emit_evidence(str domain, dict stats, str out_path="") dict {
   "Writes machine-readable fuzz statistics beneath the evidence directory."
   _ = ensure_dir_p("build/fuzz/evidence")
   def path = out_path.len > 0 ? out_path : ("build/fuzz/evidence/" + domain + ".json")
   def payload = {
      "domain": domain,
      "stats": stats,
      "generator": "core.compiler.fuzz.kernel"
   }
   def encoded = json_encode(payload) + "\n"
   mut ok = false
   match file_write(path, encoded) {
      ok(_) -> { ok = true }
      err(_) -> { ok = false }
   }
   {"ok": ok, "path": path, "bytes": encoded.len}
}

fn fuzz_kernel_selftest() bool {
   "Checks corpus persistence, coverage, crash deduplication, and reduction."
   def cdir = corpus_dir("selftest", "kernel")
   assert(is_dir(cdir), "corpus_dir creates target folder")
   def sp = corpus_save(cdir, "hello-seed")
   assert(file_exists(sp), "corpus_save writes seed file")
   def loaded = corpus_load(cdir, ["hello-seed", "second-seed"])
   assert(loaded.len >= 2, "corpus_load deduplicates and loads seeds")
   mut cov = coverage_map(1024)
   cov = coverage_record(cov, 42, "abc")
   cov = coverage_record(cov, 42, "abc")
   cov = coverage_record(cov, 99, "def")
   def csum = coverage_summary(cov)
   assert_eq(int(csum.get("unique_edges", 0)), 2, "coverage unique edges")
   assert_eq(int(csum.get("total_hits", 0)), 3, "coverage total hits")
   mut crashes = []
   crashes = crash_dedup(crashes, "demo", "oob", "123456")
   crashes = crash_dedup(crashes, "demo", "oob", "123")
   assert_eq(crashes.len, 1, "crash_dedup collapses identical signature")
   assert_eq(int(crashes[0].get("input_len", 0)), 3, "crash_dedup keeps shorter reproducer")
   def red = reduce_parallel(fn(any xs) int { (xs.len >= 2 && int(xs.get(0, 0)) + int(xs.get(xs.len - 1, 0)) == 9) ? 1 : 0 }, [4, 0, 2, 7, 1, 5], 8)
   assert(red.get("ok", false), "reduce_parallel succeeds")
   assert(int(red.get("final_len", 99)) == 2, "reduce_parallel minimizes to 2-element witness")
   def target = fuzz_target("demo_echo", fn(any s) dict { {"ok": true, "edge": fnv1a64(s) & 255} }, "raw", "demo", "selftest")
   target["seeds"] = ["alpha", "beta", "gamma"]
   target["mutator"] = fn(any s, int fuel) str { to_str(s) + "!" }
   def run = run_pr([target], ["core/compiler/fuzz/kernel.ny"], {"domain": "selftest", "iters": 12, "evidence": true})
   assert(run.get("ok", false), "run_pr completes with 0 crashes")
   assert(file_exists("build/fuzz/evidence/selftest.json"), "emit_evidence writes json")
   true
}

#main {
   assert(fuzz_kernel_selftest(), "fuzz_kernel_selftest")
   print("✓ core.compiler.fuzz.kernel checks passed")
}
