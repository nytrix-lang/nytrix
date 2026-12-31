;; Pure failure classification for fuzz comparison rows and worker reports.
;; Process execution and failure capture stay in the native host.
module core.comp.fuzz.classify(failure_kind, worker_failure_kind, ir_blockers, stale_cache, old_writer, artifact_kind, artifact_stale, canonical_generator_method, source_kind, case_prefix, safe_case_name, emission_shape, normalize_schedule)
use core
use core.str as strings

fn _lower(int c) int {
   c >= 65 && c <= 90 ? c + 32 : c
}

fn _contains_ci(str haystack, str needle) bool {
   if needle.len == 0 || haystack.len < needle.len { return false }
   mut int p = 0
   while p + needle.len <= haystack.len {
      mut int i = 0
      while i < needle.len &&
      _lower(load8(haystack,p+i) & 255) == _lower(load8(needle,i) & 255) {
         i += 1
      }
      if i == needle.len { return true }
      p += 1
   }
   false
}

fn _has_crash(str stderr_text, str stdout_text) bool {
   def list needles = [
      "segmentation fault",
      "segmentationfault",
      "signal 11",
      "sigsegv",
      "internal compiler error",
      "addresssanitizer",
      "undefinedbehavior",
      "assertion",
      "panic"
   ]
   for needle in needles {
      if _contains_ci(stderr_text,needle) || _contains_ci(stdout_text,needle) {
         return true
      }
   }
   false
}

fn failure_kind(str phase, int rc, bool timed_out, str stderr_text,
   str stdout_text) str {
   "Classify a captured compare failure from its phase, exit code and output."
   if timed_out || rc == 124 { return "timeout" }
   if phase == "prepare" { return "prepare_error" }
   if phase == "diff" { return "output_diff" }
   def bool crashed = rc >= 128 || _has_crash(stderr_text,stdout_text)
   if phase == "compile" { return crashed ? "compiler_crash" : "compile_error" }
   if phase == "run" { return "runtime_error" }
   crashed ? "compiler_crash" : "prepare_error"
}

fn worker_failure_kind(str phase, int rc, str out, str err) str {
   "Classify a worker failure row using phase substring matching."
   if rc == 124 { return "timeout" }
   if _contains_ci(phase,"diff") { return "output_diff" }
   if _contains_ci(phase,"prepare") { return "prepare_error" }
   def bool crash = rc >= 128 || _has_crash(err,out)
   if _contains_ci(phase,"compile") {
      return crash ? "compiler_crash" : "compile_error"
   }
   if _contains_ci(phase,"run") { return "runtime_error" }
   crash ? "compiler_crash" : "prepare_error"
}

fn ir_blockers(list counts) str {
   "JSON array contents, in the order emitted by analyze-ir."
   def names=["hot-runtime-calls","reflective-calls","rt-mod","std-core-mod",
      "float-int-guards","reflect-arith","no-vector-markers","list-construction",
      "list-store-helper","list-mutation","tagged-int-arithmetic","top-entry-string-init"]
   if counts.len!=names.len { return "" }
   mut str result=""
   for i in range(names.len) {
      def int n=int(counts[i])
      if i==6 {
         if n!=0 { continue }
      } elif i==10 {
         if n<4 || counts[0]!=0 || counts[1]!=0 { continue }
      } elif i==11 {
         if n<64 { continue }
      } elif n==0 { continue }
      if result!="" { result+="," }
      result+="\""+to_str(names[i])+(i>=6 && i<=9 ? "" : ":"+to_str(n))+"\""
   }
   result
}

;; Match generated accessors only inside linker undefined-symbol diagnostics.
fn _byte(str s, int i) int {
   if i < 0 || i >= s.len { return 0 }
   load8(s,i) & 255
}

fn _space(int c) bool {
   c == 32 || (c >= 9 && c <= 13)
}

fn _path_boundary(int c) bool {
   c == 0 || _space(c) || c == 39 || c == 34 || c == 61 || c == 58 ||
   c == 44 || c == 40 || c == 41
}

;; Case-sensitive substring search, matching C strstr boundaries.
fn _find(str haystack, str needle, int from) int {
   if needle.len == 0 || haystack.len < needle.len { return -1 }
   mut int p = from
   while p + needle.len <= haystack.len {
      mut int i = 0
      while i < needle.len && _byte(haystack,p+i) == _byte(needle,i) { i += 1 }
      if i == needle.len { return p }
      p += 1
   }
   -1
}

fn _has(str haystack, str needle) bool {
   _find(haystack,needle,0) >= 0
}

fn _tool_token(str cmdline, str tool) bool {
   if cmdline.len == 0 || tool.len == 0 { return false }
   mut int p = 0
   while p < cmdline.len {
      def int hit = _find(cmdline,tool,p)
      if hit < 0 { return false }
      def int before = hit == 0 ? 32 : _byte(cmdline,hit - 1)
      def int after = _byte(cmdline,hit + tool.len)
      def bool before_ok = _space(before) || before == 47 || before == 40
      def bool after_ok = after == 0 || _space(after) || after == 58 || after == 61
      if before_ok && after_ok { return true }
      p = hit + tool.len
   }
   false
}

fn _relative_start_ok(str cmdline, int p) bool {
   mut int start = p
   while start > 0 && _byte(cmdline,start - 1) == 47 {
      if start >= 3 && _byte(cmdline,start - 2) == 46 &&
      _byte(cmdline,start - 3) == 46 {
         start -= 3
      } elif start >= 2 && _byte(cmdline,start - 2) == 46 {
         start -= 2
      } else { break }
   }
   start == 0 || _path_boundary(_byte(cmdline,start - 1))
}

fn _mentions_relative(str cmdline, str rel_path) bool {
   if cmdline.len == 0 || rel_path.len == 0 { return false }
   mut int p = 0
   while p < cmdline.len {
      def int hit = _find(cmdline,rel_path,p)
      if hit < 0 { return false }
      def int after = _byte(cmdline,hit + rel_path.len)
      def bool after_ok = after == 0 || after == 47 || _path_boundary(after)
      if _relative_start_ok(cmdline,hit) && after_ok { return true }
      p = hit + rel_path.len
   }
   false
}

fn _readonly_probe(str cmdline) bool {
   def list tools = ["rg","grep","git","jq","sed","cat","head","tail",
      "find","pgrep","awk","wc","less"]
   for tool in tools {
      if _tool_token(cmdline,to_str(tool)) { return true }
   }
   _has(cmdline,"http.server") && _has(cmdline,"--directory")
}

fn _mentions_old_output(str cmdline) bool {
   _has(cmdline,"/home/e/nytrix/fuzz") || _has(cmdline,"../nytrix/fuzz") ||
   _has(cmdline,"/home/e/nytrix/build/cache") ||
   _has(cmdline,"../nytrix/build/cache")
}

fn _repo_cache_writer(str cmdline) bool {
   def list markers = ["build/cache/tools/public publish","build/cache/tools/public",
      "ny tools web","build/release/ny tools web","build/debug/ny tools web",
      "make public","make docs"]
   for marker in markers {
      if _has(cmdline,to_str(marker)) { return true }
   }
   false
}

fn _rev_cache_spawner(str cmdline) bool {
   if !_has(cmdline,"build/cache/tools/rev/tool") { return false }
   _tool_token(cmdline,"dec") || _tool_token(cmdline,"triage") ||
   _tool_token(cmdline,"parity") || _tool_token(cmdline,"replay")
}

fn _cwd_marker(str cmdline) bool {
   _has(cmdline,"--command-cwd /home/e/nytrix") ||
   _has(cmdline,"--sandbox-policy-cwd /home/e/nytrix") ||
   _has(cmdline,"--command-cwd /tmp/nytrix") ||
   _has(cmdline,"--sandbox-policy-cwd /tmp/nytrix")
}

fn _inside_dir(str path, str dir) bool {
   if path.len == 0 || dir.len == 0 || path.len < dir.len { return false }
   mut int i = 0
   while i < dir.len {
      if _byte(path,i) != _byte(dir,i) { return false }
      i += 1
   }
   path.len == dir.len || _byte(path,dir.len) == 47
}

fn old_writer(str cmdline, str cwd) bool {
   "Match the old Nytrix output-writer process classifier."
   if cmdline.len == 0 { return false }
   if _has(cmdline,"fuzz all old-paths") || _has(cmdline,"fuzz all old-path") {
      return false
   }
   if _readonly_probe(cmdline) { return false }
   if _mentions_old_output(cmdline) { return true }
   mut bool in_nytrix = _inside_dir(cwd,"/home/e/nytrix") ||
   _inside_dir(cwd,"/tmp/nytrix")
   if !in_nytrix && _cwd_marker(cmdline) { in_nytrix = true }
   if !in_nytrix { return false }
   if _tool_token(cmdline,"ny-lsp") { return true }
   if _repo_cache_writer(cmdline) { return true }
   if _rev_cache_spawner(cmdline) { return true }
   if _has(cmdline,"--no-write") &&
   !_mentions_relative(cmdline,"build/cache") &&
   !_mentions_relative(cmdline,"build/cache/test/probe") {
      return false
   }
   _mentions_relative(cmdline,"build/cache/test/probe") ||
   _mentions_relative(cmdline,"build/cache")
}

fn _suffix(str text, str suffix) bool {
   if suffix.len > text.len { return false }
   mut int i = 0
   while i < suffix.len {
      if _byte(text,text.len - suffix.len + i) != _byte(suffix,i) { return false }
      i += 1
   }
   true
}

fn _basename(str path) str {
   mut int i = path.len - 1
   while i >= 0 {
      if _byte(path,i) == 47 { return strings._substr(path,i + 1,path.len) }
      i -= 1
   }
   path
}

fn _candidate_file(str path) bool {
   _suffix(path,".json") || _suffix(path,".md") || _suffix(path,".txt") ||
   _suffix(path,".sh")
}

fn _revision_snapshot(str path) bool {
   if path.len == 0 { return false }
   def str name = _basename(path)
   _has(name,"-r") && (_suffix(name,".json") || _suffix(name,".md"))
}

fn _live_cockpit(str path) bool {
   if path.len == 0 || !_has(path,"/build/fuzz/all/") { return false }
   def str name = _basename(path)
   name == "status.json" || name == "status.md" || name == "progress.json" ||
   name == "progress.md" || name == "old-paths.json" ||
   name == "old-paths.md"
}

fn artifact_kind(str path) str {
   "Classify an old-path artifact candidate path."
   if _live_cockpit(path) { return "live" }
   if _revision_snapshot(path) { return "revision" }
   if _candidate_file(path) { return "candidate" }
   ""
}

fn _stale_report_text(str path, str data) bool {
   if !_candidate_file(path) || _live_cockpit(path) { return false }
   def bool stale_cockpit_command =
   _has(data,"selftest run --only fuzz_all_help --only fuzz_all_default_pressure") ||
   _has(data,"--only fuzz_all_full_pressure_remediation --only fuzz_all_plan_coverage_next") ||
   _has(data,"--only fuzz_all_full_pressure_remediation --only fuzz_all_old_paths")
   def bool stale_revision_run_good = _revision_snapshot(path) &&
   (_has(data,"NYTRIX_RUN_REPEAT=good ./build/fuzz/all/run-next.sh") ||
      _has(data,"NYTRIX_RUN_DRY_RUN=1 NYTRIX_RUN_REPEAT=good"))
   _has(data,"/home/e/nytrix/fuzz") || _has(data,"../nytrix/fuzz") ||
   _has(data,"/home/e/nytrix/build/cache") ||
   _has(data,"../nytrix/build/cache") || stale_cockpit_command ||
   stale_revision_run_good
}

fn artifact_stale(str path, str data) bool {
   "Whether an old-path artifact file contains stale references."
   _stale_report_text(path,data)
}

fn _matches(str s, int at, str text) bool {
   if at < 0 || at + text.len > s.len { return false }
   mut int i = 0
   while i < text.len && _byte(s,at+i) == _byte(text,i) { i += 1 }
   i == text.len
}

fn _alnum(int c) bool {
   (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
}

fn canonical_generator_method(str generator) str {
   "Normalize the generator selector used by corpus cases."
   if generator == "" || generator == "mixed" || generator == "auto" {
      return "mixed"
   }
   if generator == "generate" || generator == "typed" { return "typed" }
   if generator == "ir" { return "ir" }
   if generator == "stress" { return "stress" }
   generator
}

fn source_kind(str method, str shape_generator) str {
   "Classify the emitted corpus case source kind."
   if method == "ir" { return "nytrix-core-ir-typed-ast" }
   if method == "stress" { return "nytrix-core-stress-optimizer" }
   if shape_generator == "optimizer" { return "nytrix-core-optimizer-pattern" }
   if shape_generator == "torture" { return "nytrix-core-gcc-torture-inspired" }
   "nytrix-core-typed-ast"
}

fn case_prefix(str method) str {
   "Return the corpus case filename prefix for a generator method."
   if method == "ir" { return "ir" }
   if method == "stress" { return "stress" }
   "nytrix"
}

fn _decimal3(int value) str {
   if value < 0 { return to_str(value) }
   if value < 10 { return "00" + to_str(value) }
   if value < 100 { return "0" + to_str(value) }
   to_str(value)
}

fn safe_case_name(str prefix, str shape, int idx) str {
   "Sanitize the shape name and combine it with prefix and case index."
   mut int offset = 0
   if prefix == "stress" && shape.len >= 7 && _matches(shape,0,"stress-") {
      offset = 7
   }
   mut out = ""
   mut int p = offset
   while p < shape.len && out.len < 127 {
      def int c = _byte(shape,p)
      if _alnum(c) { out += strings._substr(shape,p,p+1) }
      elif c == 45 || c == 95 || c == 46 { out += "_" }
      p += 1
   }
   def str base = out == "" ? "case" : out
   def str stem = prefix == "" ? "nytrix" : prefix
   stem + "_" + _decimal3(idx) + "_" + base
}

fn emission_shape(str shape) str {
   "Map legacy stress shape names to the canonical emission shape."
   if shape == "stress-induction-affine" { return "optimizer-induction-affine" }
   if shape == "stress-two-level-reduction" { return "optimizer-two-level-reduction" }
   if shape == "stress-histogram-update" { return "optimizer-histogram-update" }
   if shape == "stress-byte-scan-load8" { return "optimizer-byte-scan-load8" }
   if shape == "stress-emi-dead-guard" { return "optimizer-emi-dead-guard" }
   shape
}

fn normalize_schedule(str schedule) str {
   "Normalize the corpus shape schedule selector."
   if schedule == "" { return "smart" }
   if schedule == "ranked" || schedule == "coverage" ||
   schedule == "weighted" || schedule == "smart" {
      return schedule
   }
   "smart"
}

fn stale_cache(str err) bool {
   def str marker="undefined symbol:"
   mut int pos=0
   while pos<err.len {
      def int hit=strings.find_from(err,marker,pos)
      if hit<0 { return false }
      pos=hit+marker.len
      while pos<err.len {
         def int c=load8(err,pos)
         if c!=32 && (c<9 || c>13) { break }
         pos+=1
      }
      if pos<err.len {
         def int quote=load8(err,pos)
         if quote==34 || quote==39 || quote==96 { pos+=1 }
      }
      def int start=pos
      while pos<err.len {
         def int c=load8(err,pos)
         if c!=95 && c!=46 && !(c>=48 && c<=57) && !(c>=65 && c<=90) && !(c>=97 && c<=122) { break }
         pos+=1
      }
      def str name=strings._substr(err,start,pos)
      if strings.find(name,"_load_")>=0 || strings.endswith(name,"_from") ||
      strings.endswith(name,"_store") || strings.endswith(name,"_zero") ||
      strings.endswith(name,"_debug_str") { return true }
   }
   false
}
