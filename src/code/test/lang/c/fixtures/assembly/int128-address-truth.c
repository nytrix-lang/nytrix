/*
 * File purpose: Regression fixture for int128 address truth in the assembly test group.
 */
typedef unsigned long u64;
__attribute__((noinline)) int probe(int set_high) {
  __uint128_t zero = 0, wide = 0;
  u64 *words = (u64 *)&wide;
  if (set_high)
    words[1] = 64;
  return (!zero ? 1 : 0) | (wide ? 2 : 0) | (!wide ? 4 : 0);
}
int main(void) { return probe(0) == 5 && probe(1) == 3 ? 0 : 1; }
