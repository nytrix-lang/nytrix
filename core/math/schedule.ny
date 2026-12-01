;; Keywords: schedule simd tile unroll vectorize autotune kernel halide
;; A small schedule description for the SIMD kernels in the runtime. A Schedule records *how*
;; a kernel should run (tiling, vector width, target ...); lower() resolves it to the concrete
;; parameters the C kernels accept and reports which directives the runtime honours.
;; Honoured today: tile("k"/"m") -> kc/mc panel sizes of the packed GEMM, specialize("avx2"),
;; fuse(...,"epilogue") -> fused bias/ReLU. Recorded but not (yet) implemented by the runtime:
;; unroll/vectorize widths other than the fixed 4x f64 / 8x u32 lanes, prefetch, parallel,
;; avx512/neon/sve targets. lower() lists those under "ignored" instead of silently dropping them.
;; References:
;; - core.math.simmd
module core.math.schedule(Schedule, tile, unroll, vectorize, parallel, prefetch, fuse, specialize, autotune, lower, schedule_target, schedule_get)
use core
use core.math.simmd (has_avx2, has_avx512f, has_fma, has_neon)

;; A schedule is an association list of [key, value] pairs; tables such as "tiles" are nested
;; association lists. (Plain lists are used instead of dicts: nested dict writes are not value-stable.)

fn schedule_get(any rec, str key, any default=nil) any {
   "Look up `key` in a schedule/association list."
   mut i = 0
   while i < rec.len {
      if rec.get(i).get(0) == key { return rec.get(i).get(1) }
      i += 1
   }
   default
}

fn _put(list rec, str key, any val) list {
   mut out = []
   mut found = false
   mut i = 0
   while i < rec.len {
      if rec.get(i).get(0) == key {
         out = out.append([key, val])
         found = true
      } else {
         out = out.append(rec.get(i))
      }
      i += 1
   }
   if !found { out = out.append([key, val]) }
   out
}

fn Schedule() list {
   "Create an empty schedule."
   [["tiles", []], ["unrolls", []], ["vecs", []], ["par", []], ["prefetch", []], ["fuse", []], ["target", "auto"]]
}

fn tile(list S, str dim, int outer, int inner) list {
   "Tile loop `dim`: outer = panel size, inner = register tile."
   _put(S, "tiles", _put(schedule_get(S, "tiles"), dim, [outer, inner]))
}

fn unroll(list S, str loop, int factor) list { _put(S, "unrolls", _put(schedule_get(S, "unrolls"), loop, factor)) }

fn vectorize(list S, str loop, int width) list { _put(S, "vecs", _put(schedule_get(S, "vecs"), loop, width)) }

fn parallel(list S, str loop, int threads=0) list { _put(S, "par", _put(schedule_get(S, "par"), loop, threads)) }

fn prefetch(list S, str array, int distance, int rw) list {
   _put(S, "prefetch", _put(schedule_get(S, "prefetch"), array, [distance, rw]))
}

fn fuse(list S, str producer, str consumer, str loop) list {
   _put(S, "fuse", schedule_get(S, "fuse").append([producer, consumer, loop]))
}

fn specialize(list S, str target) list { _put(S, "target", target) }

;; best target the host can actually run
fn schedule_target() str {
   if has_neon() { return "neon" }
   if has_avx2() && has_fma() { return "avx2" }
   "scalar"
}

fn autotune(list S, any bench, list configs) any {
   "Run bench(cfg) (microseconds, lower is better) for every config and return the fastest config."
   mut best = nil
   mut best_t = 0
   mut i = 0
   while i < configs.len {
      def cfg = configs.get(i)
      def t = bench(cfg)
      if best == nil || t < best_t {
         best = cfg
         best_t = t
      }
      i += 1
   }
   best
}

;; Resolve a schedule for the kernel named "gemm" or "ntt" into runtime parameters
;; (an association list; read with schedule_get). "ignored" lists directives the runtime cannot honour.
fn lower(list S, str kernel) list {
   mut out = []
   mut ignored = []
   mut target = schedule_get(S, "target")
   if target == "auto" { target = schedule_target() }
   mut effective = target
   if target == "avx512" {
      ignored = ignored.append("target=avx512 (runtime has no AVX-512 kernels; using " + schedule_target() + ")")
      effective = schedule_target()
   }
   if target == "sve" || target == "skylake" {
      ignored = ignored.append("target=" + target + " (no dedicated kernel; using " + schedule_target() + ")")
      effective = schedule_target()
   }
   out = _put(out, "target", effective)
   def tiles = schedule_get(S, "tiles")
   if kernel == "gemm" {
      mut kc = 256
      mut mc = 96
      def tk = schedule_get(tiles, "k")
      def tm = schedule_get(tiles, "m")
      if tk != nil { kc = tk.get(0) }
      if tm != nil { mc = tm.get(0) }
      out = _put(out, "kc", kc)
      out = _put(out, "mc", mc)
      mut flags = 0
      def fz = schedule_get(S, "fuse")
      mut fi = 0
      while fi < fz.len {
         if fz.get(fi).get(2) == "epilogue" { flags = 3 }
         fi += 1
      }
      out = _put(out, "flags", flags)
      if schedule_get(tiles, "n") != nil { ignored = ignored.append("tile(n): the 8-wide column tile is fixed") }
   } else if kernel == "ntt" {
      out = _put(out, "radix", 4)
      def vj = schedule_get(schedule_get(S, "vecs"), "j")
      if vj != nil && vj != 8 { ignored = ignored.append("vectorize(j," + to_str(vj) + "): u32 kernels use 8 lanes") }
   }
   if schedule_get(S, "unrolls").len > 0 { ignored = ignored.append("unroll: unroll factors are fixed in the kernels") }
   if schedule_get(S, "prefetch").len > 0 { ignored = ignored.append("prefetch: hardware prefetch only") }
   if schedule_get(S, "par").len > 0 { ignored = ignored.append("parallel: kernels are single-threaded") }
   _put(out, "ignored", ignored)
}
