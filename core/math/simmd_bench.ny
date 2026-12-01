;; Keywords: simmd benchmark microbench gemm ntt
;; Micro-benchmark suite for the SIMD kernels; run with `ny core/math/simmd_bench.ny`.
;; Reports best-of-N microseconds and GFLOP/s so regressions are visible in CI logs.
;; References:
;; - core.math.autotune
module core.math.simmd_bench(simmd_bench_all)
use core
use core.math.nt
use core.math.autotune
use core.math.transform.ntt

fn simmd_bench_all() any {
   "Print GEMM and NTT timings."
   def shapes = [[64, 64, 64], [128, 128, 128], [256, 256, 256], [512, 512, 512], [128, 512, 128]]
   mut i = 0
   while i < shapes.len {
      def s = shapes.get(i)
      def sch = autotune_lookup_gemm(s.get(0), s.get(1), s.get(2))
      def us = bench_gemm(s.get(0), s.get(1), s.get(2), 5, sch.get(0), sch.get(1))
      def gf = (2.0 * s.get(0) * s.get(1) * s.get(2)) / (0.0 + us) / 1000.0
      print("gemm", s.get(0), s.get(1), s.get(2), "kc/mc", sch.get(0), sch.get(1), "us", us, "GFLOP/s", gf)
      i += 1
   }
   def p = 998244353
   mut n = 256
   while n <= 16384 {
      def g = bigint_to_int(Z(ntt_get_root(n, p)))
      print("ntt", n, "us", bench_ntt(n, p, g, 20))
      n = n * 4
   }
   0
}

#main {
   simmd_bench_all()
}
