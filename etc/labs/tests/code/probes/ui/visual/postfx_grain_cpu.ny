;; Compare the actual legacy/current grain functions without raster or upload.
;; 100% Nytrix port of postfx_grain_cpu.py.
;;
;; The baseline is a saved pre-change postfx.ny. Extract exactly the affected
;; functions, substitute a pointer/count recording draw sink and no-op blend,
;; and share the real vertex layout and color packing helpers.
use core
use core.str as str
use core.os (file_read, file_write, getcwd)
use core.os.fs as fs
use core.os.path as path
use core.os.args as cli
use core.os.subprocess (run_capture)

fn _is_ident_byte(int c) bool {
   (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
}

fn _in_list(list names, str token) bool {
   mut i = 0
   while i < names.len {
      if to_str(names.get(i, "")) == token { return true }
      i += 1
   }
   false
}

fn _replace_idents(str source, list names, str prefix) str {
   mut int i = 0
   def int n = source.len
   mut str out = ""
   while i < n {
      def int c = load8(source, i)
      if _is_ident_byte(c) {
         mut int j = i + 1
         while j < n && _is_ident_byte(load8(source, j)) { j += 1 }
         def tok = str.str_slice(source, i, j)
         if _in_list(names, tok) { out = out + prefix + tok }
         else { out = out + tok }
         i = j
      } else {
         out = out + str.str_slice(source, i, i + 1)
         i += 1
      }
   }
   out
}

fn _function(str source, str name) str {
   def lines = str.split(source, "\n")
   mut int found = -1
   mut int i = 0
   while i < lines.len {
      def line = to_str(lines.get(i, ""))
      if str.startswith(line, "fn " + name + "(") {
         found = i
         break
      }
      i += 1
   }
   if found < 0 { panic("Missing function: " + name) }
   mut str out = to_str(lines.get(found, ""))
   i = found + 1
   while i < lines.len {
      def line = to_str(lines.get(i, ""))
      out = out + "\n" + line
      if str.startswith(line, "}") { return out }
      i += 1
   }
   panic("Missing function terminator: " + name)
}

fn _count_substr(str text, str sub) int {
   if sub.len == 0 { return 0 }
   mut int count = 0
   mut int pos = 0
   while true {
      def at = str.find_from(text, sub, pos)
      if at < 0 { break }
      count += 1
      pos = at + sub.len
   }
   count
}

fn _slice_between(str text, str start_marker, str end_marker) str {
   def start = str.find(text, start_marker)
   if start < 0 { panic("Missing marker: " + start_marker) }
   def end = str.find_from(text, end_marker, start + start_marker.len)
   if end < 0 { panic("Missing marker: " + end_marker) }
   str.str_slice(text, start, end)
}

fn _extract(str before, str after) str {
   def baseline_parts = [
      _function(before, "_reserve"),
      _function(before, "_v"),
      _function(before, "_quad"),
      _function(before, "_flush"),
      _function(before, "_grain")
   ]
   mut baseline = str.join(baseline_parts, "\n\n")
   baseline = _replace_idents(baseline, ["_reserve", "_v", "_quad", "_flush", "_grain", "_vb", "_vb_cap", "_vb_n", "_passes"], "_old")
   def globals_ = _slice_between(after, "def int _GRAIN_MAX_VERTICES", "fn _grain_generate(")
   def current_parts = [
      globals_,
      _function(after, "_reserve"),
      _function(after, "_v"),
      _function(after, "_quad"),
      _function(after, "_flush"),
      _function(after, "_grain_generate"),
      _function(after, "_grain_vertices"),
      _function(after, "_grain")
   ]
   mut current = str.join(current_parts, "\n\n")
   ;; Inject a failure only in the new cache allocation, leaving the
   ;; original scratch allocator operational for the fallback oracle.
   def allocation = "      def ptr next = malloc(cap * shared.VERTEX_STRIDE)"
   assert(_count_substr(current, allocation) == 1, "single cache allocation")
   current = str.str_replace(current, allocation, "      if _fail_grain_alloc { return 0 }\n" + allocation)
   current = _replace_idents(current, ["_grain", "_passes"], "_new")
   def combined = baseline + "\n\n" + current
   combined = str.str_replace(combined, "gfx.draw_vertices(", "capture(")
   str.str_replace(combined, "gfx.set_blend_mode(0)", "capture_blend(0)")
}

def PRELUDE = """use core
use core.math (min,max,floor)
use core.mem (memcmp)
use core.os (ticks)
use core.os.render.viewer.shared as shared

mut ptr _old_vb=0
mut int _old_vb_cap=0
mut int _old_vb_n=0
mut int _old_passes=0
mut ptr _vb=0
mut int _vb_cap=0
mut int _vb_n=0
mut bool _fail_grain_alloc=false
mut int _new_passes=0
mut f64 _amount=0.25
mut ptr _draw_ptr=0
mut int _draw_n=0
mut int _draw_calls=0
mut int _blend_calls=0

fn _amt(int i) f64 { _amount }
fn _pack(f64 r,f64 g,f64 b,f64 a) int { shared.pack_rgba_u32(r,g,b,a) }
fn capture(ptr p,int n,int tex) bool {
   assert(p && n>0 && tex==-1,"valid submitted stream")
   _draw_ptr=p
   _draw_n=n
   _draw_calls+=1
   true
}
fn capture_blend(int mode) bool {
   assert(mode==0,"straight alpha")
   _blend_calls+=1
   true
}
"""

def TEST = """
fn check_vertices(f64 w,f64 h,f64 t,f64 a) {
   _amount=a
   _draw_ptr=0
   _draw_n=0
   def int old_draws=_draw_calls
   def int old_blends=_blend_calls
   _old_passes=0
   _old_grain(w,h,t)
   def ptr ref=_draw_ptr
   def int n=_draw_n
   def int passes=_old_passes
   def int draws=_draw_calls-old_draws
   def int blends=_blend_calls-old_blends
   _draw_ptr=0
   _draw_n=0
   _new_passes=0
   _new_grain(w,h,t)
   assert(_new_passes==passes && _draw_calls-old_draws==draws*2,"fresh draw and pass parity")
   assert(_blend_calls-old_blends==blends*2 && _draw_n==n,"blend and count parity")
   assert(n==0 || memcmp(ref,_draw_ptr,n*shared.VERTEX_STRIDE)==0,"all vertex bytes equal")
   assert(_grain_cap<=144000,"bounded cache")
   print("EXACT",w,h,t,a,n)
}

check_vertices(0.25,0.25,0.0,0.25)
check_vertices(180.0,144.0,0.125,0.25)
check_vertices(180.0,144.0,0.130,0.25)
check_vertices(180.0,144.0,0.170,0.25)
check_vertices(144.0,180.0,0.170,0.25)
check_vertices(144.5,180.5,0.170,0.25)
check_vertices(144.5,180.5,0.170,0.25001)
check_vertices(144.5,180.5,0.170,0.75)
check_vertices(144.5,180.5,0.170,1.5)
check_vertices(144.5,180.5,0.170,1.0)
check_vertices(144.5,180.5,0.170,0.0001)
check_vertices(144.5,180.5,0.170,0.0)
def int prior_cap=_grain_cap
def int prior_seed=_grain_seed
_fail_grain_alloc=true
check_vertices(1600.0,900.0,-0.05,0.25)
assert(_grain_cap==prior_cap && _grain_seed==prior_seed && _draw_ptr==_vb,"allocation failure uses fresh scratch and preserves cache key")
_fail_grain_alloc=false
check_vertices(144.5,180.5,0.170,0.0001)
print("GRAIN-ALLOC-FALLBACK-OK")
check_vertices(1600.0,900.0,-0.05,0.25)
check_vertices(1600.0,900.0,-0.05,0.25)
check_vertices(2560.0,1440.0,1000.0,0.38)
check_vertices(2560.0,1440.0,1000.01,0.38)
check_vertices(48.0,39.0,0.125,0.25)
check_vertices(1600.0,900.0,0.125,0.25)
assert(_grain_cap==144000 && _grain_n==144000,"maximum vertex stream")
print("VERTEX-ORACLE-OK",_grain_cap*shared.VERTEX_STRIDE)

fn timed(bool old,bool changing,int iterations,int sample) {
   _amount=0.25
   def f64 t=20000.0+float(sample)*1000.0
   if old { _old_grain(1600.0,900.0,t) }
   else { _new_grain(1600.0,900.0,t) }
   def int start=ticks()
   mut int i=0
   while i<iterations {
      def f64 time=changing ? t+float(i+1) : t
      if old { _old_grain(1600.0,900.0,time) }
      else { _new_grain(1600.0,900.0,time) }
      i+=1
   }
   def f64 elapsed=float(ticks()-start)/float(iterations)/1000.0
   assert(_draw_n==144000,"timed stream still submitted")
   print("TIMING",old ? "baseline" : "cached",changing ? "changing" : "repeat",elapsed)
}

for sample in range(7) {
   timed(true,false,20,sample)
   timed(false,false,2000,sample)
   timed(true,true,20,sample)
   timed(false,true,20,sample)
}
print("POSTFX-GRAIN-GENERATION-OK")
"""

fn _abs_path(str value, str root) str {
   if value.len == 0 { return "" }
   if path.is_abs(value) { return path.normalize(value) }
   path.normalize(path.join(root, value))
}

fn _read_text(str file) str {
   def loaded = file_read(file)
   if is_err(loaded) { panic("Cannot read " + file) }
   unwrap(loaded)
}

fn _write_text(str file, str text) {
   def written = file_write(file, text)
   if is_err(written) { panic("Cannot write " + file) }
}

fn _mkdir_p(str dir_path) {
   if dir_path.len == 0 { return }
   def norm = path.normalize(dir_path)
   if fs.is_dir(norm) { return }
   def parts = str.split(norm, "/")
   mut str prefix = ""
   mut i = 0
   while i < parts.len {
      def part = to_str(parts.get(i, ""))
      if part.len > 0 && part != "." {
         if prefix.len == 0 {
            prefix = path.is_abs(norm) ? ("/" + part) : part
         } else {
            prefix = prefix + "/" + part
         }
         if !fs.is_dir(prefix) { _ = fs.make_dir(prefix) }
      }
      i += 1
   }
}

fn _print_raw(str text) {
   if text.len == 0 { return }
   if str.endswith(text, "\n") {
      print(str.str_slice(text, 0, text.len - 1))
   } else {
      print(text)
   }
}

fn _root_dir() str {
   def cwd = getcwd()
   if fs.is_file(path.join(cwd, "core/os/render/viewer/effects/postfx.ny")) { return cwd }
   mut dir = cwd
   mut i = 0
   while i < 8 {
      if fs.is_file(path.join(dir, "core/os/render/viewer/effects/postfx.ny")) { return dir }
      dir = path.dirname(dir)
      i += 1
   }
   cwd
}

fn _median(any values) f64 {
   mut vals = []
   mut i = 0
   while i < values.len {
      vals = vals.append(float(values.get(i, 0.0)))
      i += 1
   }
   mut a = 0
   while a < vals.len {
      mut b = a + 1
      while b < vals.len {
         if float(vals.get(b, 0.0)) < float(vals.get(a, 0.0)) {
            def tmp = vals.get(a, 0.0)
            vals[a] = vals.get(b, 0.0)
            vals[b] = tmp
         }
         b += 1
      }
      a += 1
   }
   def int n = vals.len
   if n <= 0 { return 0.0 }
   def int mid = n >> 1
   if n % 2 == 1 { return float(vals.get(mid, 0.0)) }
   def int idx = mid - 1
   def f64 lo = float(vals.get(idx, 0.0))
   def f64 hi = float(vals.get(mid, 0.0))
   (lo + hi) * 0.5
}

fn main() int {
   def root = _root_dir()
   def baseline_arg = cli.value("--baseline", "")
   def out_arg = cli.value("--out", "")
   if baseline_arg.len == 0 || out_arg.len == 0 {
      print("usage: postfx_grain_cpu.ny --baseline PATH --out DIR [--ny PATH] [--opt 0|2]")
      return 2
   }
   def opt = cli.value("--opt", "0")
   if opt != "0" && opt != "2" {
      print("postfx_grain_cpu: --opt must be 0 or 2")
      return 2
   }
   def ny_arg = cli.value("--ny", "")
   def ny_path = ny_arg.len == 0 ? path.join(root, "build/release/ny") : _abs_path(ny_arg, root)
   def baseline_path = _abs_path(baseline_arg, root)
   def out_dir = _abs_path(out_arg, root)
   _mkdir_p(out_dir)
   def current_path = path.join(root, "core/os/render/viewer/effects/postfx.ny")
   def generated = PRELUDE + "\n" + _extract(_read_text(baseline_path), _read_text(current_path)) + "\n" + TEST
   def source_path = path.join(out_dir, "generation-O" + opt + ".ny")
   _write_text(source_path, generated)
   def binary_path = path.join(out_dir, "generation-O" + opt)
   def build_argv = [ny_path, "--native-only", "-O" + opt, "--run=none", "--output=" + binary_path, source_path]
   def build = run_capture(build_argv, [], nil, false)
   def build_output = to_str(build.get("stdout", ""))
   _write_text(path.join(out_dir, "generation-build-O" + opt + ".log"), build_output)
   if !bool(build.get("ok", false)) {
      _print_raw(build_output)
      print("postfx_grain_cpu: generation build failed")
      return 1
   }
   def run = run_capture([binary_path], [], nil, false)
   def run_output = to_str(run.get("stdout", ""))
   _write_text(path.join(out_dir, "generation-run-O" + opt + ".log"), run_output)
   _print_raw(run_output)
   if !bool(run.get("ok", false)) {
      print("postfx_grain_cpu: generation binary failed")
      return 1
   }
   if !str.str_contains(run_output, "POSTFX-GRAIN-GENERATION-OK") {
      print("postfx_grain_cpu: missing generation oracle marker")
      return 1
   }
   mut timings = dict(8)
   def lines = str.split(run_output, "\n")
   mut i = 0
   while i < lines.len {
      def line = to_str(lines.get(i, ""))
      if str.startswith(line, "TIMING ") {
         def words = str.split_words(line)
         if words.len >= 4 {
            def key = to_str(words.get(1, "")) + "|" + to_str(words.get(2, ""))
            def prev = timings.get(key, [])
            timings[key] = prev.append(str.atof(to_str(words.get(3, ""))))
         }
      }
      i += 1
   }
   for pattern in ["repeat", "changing"] {
      def before = _median(timings.get("baseline|" + pattern, []))
      def after = _median(timings.get("cached|" + pattern, []))
      print("MEDIAN O" + opt + " " + pattern + ": " + str.to_fixed(before, 3) + " -> " + str.to_fixed(after, 3) + " us; speedup " + str.to_fixed(before / after, 2) + "x")
   }
   0
}

exit(main())
