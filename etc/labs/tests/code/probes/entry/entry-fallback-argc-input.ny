use core
use core.tbuf

;; The register-allocating encoder rejects this program's entry (a fused select
;; compare it cannot keep in registers) and the older direct encoder takes
;; over. That encoder never called _ny_aot_set_args, so argc() was 0 in the
;; built executable.
def int z = argc() - 1
print(argc() >= 1)

fn run(int n, int k0, int z) int {
   def a = i64buf_new(1100)
   def b = i64buf_new(1100)
   def c = i64buf_new(1100)
   mut int f = 0
   while f < 1100 { i64buf_store(a, f, (f * 7919) % 1000 - 500)  i64buf_store(b, f, (f * f) % 911)  i64buf_store(c, f, 1100 - f)  f += 1 }
   mut int s = k0
   mut int t = z + 3
   mut int u = 0
   mut int i1 = 2
   while i1 < 17 {
      if (k0 & 1) == 0 { s += ((i1) ^ (k0)) } else { t ^= ((((i1) ^ (k0))) + (((i1) / 1024))) }
      i1 += 7
   }
   print(i1, s, t, u)
   f = 0
   while f < 1100 { u = (u * 31 + i64buf_load(a, f) + i64buf_load(b, f) * 3 + i64buf_load(c, f) * 7) % 1000000007  f += 1 }
   print(s, t, u)
}

print(run(0, -1 + z, z))
print(run(63, 7 + z, z))
