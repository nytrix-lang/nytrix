;; Keywords: autotune benchmark gemm ntt cache simd tuning
;; Micro-benchmarks and a persistent search for the SIMD kernel schedules. Results are cached in
;; ~/.ny/simmd_tune.cache (one "key=kc,mc" line per GEMM shape) and replayed on later runs.
;; References:
;; - core.math.schedule, core.math.simmd
module core.math.autotune(bench_gemm, bench_ntt, autotune_gemm, autotune_gemm_shape, autotune_lookup_gemm, autotune_cache_path, autotune_clear)
use core
use core.os (home_dir, file_read, file_write, file_exists, make_dir)
use core.os.time
use core.str
use core.math.simmd (f64_gemm_ex_ptr, ntt_u32_ptr)
use core.math.schedule

mut _TUNE_CACHE = []  ;; list of [key, value] string pairs
mut _TUNE_LOADED = false

fn autotune_cache_path() str { home_dir() + "/.ny/simmd_tune.cache" }

fn _load_cache() any {
   if _TUNE_LOADED { return 0 }
   _TUNE_LOADED = true
   def path = autotune_cache_path()
   if !file_exists(path) { return 0 }
   def r = file_read(path)
   if !is_ok(r) { return 0 }
   def lines = split(unwrap(r), "\n")
   mut i = 0
   while i < lines.len {
      def kv = split(lines.get(i), "=")
      if kv.len == 2 { _cache_put(kv.get(0), kv.get(1)) }
      i += 1
   }
   0
}

fn _cache_put(str key, str val) any {
   mut l = _TUNE_CACHE
   mut i = 0
   while i < l.len {
      if l.get(i).get(0) == key {
         l = l.set(i, [key, val])
         _TUNE_CACHE = l
         return 0
      }
      i += 1
   }
   _TUNE_CACHE = l.append([key, val])
   0
}

fn _cache_get(str key) any {
   def l = _TUNE_CACHE
   mut i = 0
   while i < l.len {
      if l.get(i).get(0) == key { return l.get(i).get(1) }
      i += 1
   }
   nil
}

fn _save_cache() any {
   def path = autotune_cache_path()
   make_dir(home_dir() + "/.ny")
   mut out = ""
   def l = _TUNE_CACHE
   mut i = 0
   while i < l.len {
      out = out + l.get(i).get(0) + "=" + l.get(i).get(1) + "\n"
      i += 1
   }
   file_write(path, out)
   0
}

fn autotune_clear() any {
   _TUNE_LOADED = true
   _TUNE_CACHE = []
   0
}

fn _median(list xs) int {
   "Robust timing statistic: the minimum over trials (least noisy for short kernels)."
   mut best = xs.get(0)
   mut i = 1
   while i < xs.len {
      if xs.get(i) < best { best = xs.get(i) }
      i += 1
   }
   best
}

fn bench_gemm(int m, int n, int k, int trials, int kc=256, int mc=96) int {
   "Best-of-trials microseconds of an m x k by k x n f64 GEMM with the given panel sizes."
   def a = malloc(m * k * 8)
   def b = malloc(k * n * 8)
   def c = malloc(m * n * 8)
   def cfg = malloc(32)
   mut i = 0
   while i < m * k { store64_f64(a, 0.25 + (0.0 + (i % 13)) * 0.125, i * 8)  i += 1 }
   i = 0
   while i < k * n { store64_f64(b, 0.5 + (0.0 + (i % 11)) * 0.0625, i * 8)  i += 1 }
   store64(cfg, kc, 0)
   store64(cfg, mc, 8)
   store64(cfg, 0, 16)
   store64(cfg, 0, 24)
   f64_gemm_ex_ptr(a, b, c, m, n, k, cfg)
   mut ts = []
   mut t = 0
   while t < trials {
      def t0 = ticks()
      f64_gemm_ex_ptr(a, b, c, m, n, k, cfg)
      ts = ts.append((ticks() - t0) / 1000)
      t += 1
   }
   free(a)
   free(b)
   free(c)
   free(cfg)
   _median(ts)
}

fn bench_ntt(int n, int p, int g, int trials) int {
   "Best-of-trials microseconds of an in-place forward u32 NTT of length n (g: primitive n-th root mod p)."
   def buf = malloc(n * 4)
   mut i = 0
   while i < n { store32(buf, (i * 7919 + 13) % p, i * 4)  i += 1 }
   ntt_u32_ptr(buf, n, p, g, 0)
   mut ts = []
   mut t = 0
   while t < trials {
      def t0 = ticks()
      ntt_u32_ptr(buf, n, p, g, 0)
      ts = ts.append((ticks() - t0) / 100)
      t += 1
   }
   free(buf)
   _median(ts) / 10
}

;; candidate (kc, mc) schedules
fn _gemm_configs() list { [[128, 60], [256, 96], [192, 192], [256, 60], [128, 96], [384, 96]] }

fn _key(int m, int n, int k) str { "gemm " + to_str(m) + " " + to_str(n) + " " + to_str(k) }

fn _bench_cfg(any c) any { bench_gemm(c.get(2), c.get(3), c.get(4), c.get(5), c.get(0), c.get(1)) }

fn autotune_gemm_shape(int m, int n, int k) list {
   "Search the schedules for one shape, cache and return [kc, mc]."
   def S = Schedule()
   def cfgs = _gemm_configs()
   def trials = (m * n * k < 1000000) ? 20 : 5
   mut full = []
   mut ci = 0
   while ci < cfgs.len {
      full = full.append([cfgs.get(ci).get(0), cfgs.get(ci).get(1), m, n, k, trials])
      ci += 1
   }
   def bw = autotune(S, _bench_cfg, full)
   def best = [bw.get(0), bw.get(1)]
   _load_cache()
   _cache_put(_key(m, n, k), to_str(best.get(0)) + "," + to_str(best.get(1)))
   _save_cache()
   best
}

fn autotune_gemm() any {
   "Tune the standard shape list once and write the cache."
   def shapes = [[64, 64, 64], [128, 128, 128], [256, 256, 256], [512, 512, 512], [128, 512, 128], [256, 128, 256]]
   def best = dict()
   mut i = 0
   while i < shapes.len {
      def s = shapes.get(i)
      best[_key(s.get(0), s.get(1), s.get(2))] = autotune_gemm_shape(s.get(0), s.get(1), s.get(2))
      i += 1
   }
   best
}

;; cached [kc, mc] for a shape (nearest tuned shape by volume), or the default
fn autotune_lookup_gemm(int m, int n, int k) list {
   _load_cache()
   def exact = _key(m, n, k)
   mut v = _cache_get(exact)
   if v == nil {
      ;; pick the cached shape with the closest volume
      mut bestd = -1
      def l = _TUNE_CACHE
      mut i = 0
      while i < l.len {
         def parts = split(l.get(i).get(0), " ")
         if parts.len == 4 {
            def vol = atoi(parts.get(1)) * atoi(parts.get(2)) * atoi(parts.get(3))
            mut d = vol - m * n * k
            if d < 0 { d = 0 - d }
            if bestd < 0 || d < bestd {
               bestd = d
               v = l.get(i).get(1)
            }
         }
         i += 1
      }
   }
   if v == nil { return [256, 96] }
   def kv = split(v, ",")
   [atoi(kv.get(0)), atoi(kv.get(1))]
}
