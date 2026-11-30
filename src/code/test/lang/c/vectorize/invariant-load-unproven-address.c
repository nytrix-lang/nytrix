/*
 * Private constant-size buffers, so the allocation extent is known, but the
 * invariant address is not provably in bounds before the loop runs:
 *   - k is a runtime value with no range;
 *   - the load is conditional on a bounds guard inside the loop;
 *   - the only lower bound on n (n >= 1) comes from the loop's own guard.
 * No load may be moved before its loop; the fixture driver also asserts that
 * the vectorizer reports no hoisted load for this file. Results are compared
 * with reference loops that carry a compiler barrier.
 */
#include <stdint.h>
#include <stdlib.h>

#define BARRIER() __asm__ __volatile__("" ::: "memory")
enum { E = 64 };

int main(int argc, char **argv) {
  (void)argv;
  int64_t *p = calloc(E, 8);
  if (!p)
    return 90;
  for (int i = 0; i < E; i++)
    p[i] = i + 1;
  volatile int64_t trips[] = {0, 1, 7, E};
  volatile int64_t ks[] = {0, 5, E - 1};
  for (unsigned t = 0; t < 4; t++)
    for (unsigned c = 0; c < 3; c++) {
      int64_t n = trips[t], k = ks[c] + argc - 1;
      int64_t a = 0, b = 0;
      /*
       * unproven runtime index
       */
      for (int64_t j = 0; j < n; j++)
        a += p[k] + p[j];
      for (int64_t j = 0; j < n; j++) {
        BARRIER();
        b += p[k] + p[j];
      }
      if (a != b)
        return 1;
      /*
       * load guarded inside the loop
       */
      a = b = 0;
      for (int64_t j = 0; j < n; j++) {
        if ((uint64_t)(k + 1000 * (argc - 1)) < E)
          a += p[k];
        a += p[j];
      }
      for (int64_t j = 0; j < n; j++) {
        BARRIER();
        if ((uint64_t)(k + 1000 * (argc - 1)) < E)
          b += p[k];
        b += p[j];
      }
      if (a != b)
        return 2;
      /*
       * lower bound known only when the body runs
       */
      int64_t m = n > E ? E : n;
      a = b = 0;
      for (int64_t j = 0; j < m; j++)
        a += p[m - 1] + p[j];
      for (int64_t j = 0; j < m; j++) {
        BARRIER();
        b += p[m - 1] + p[j];
      }
      if (a != b)
        return 3;
    }
  free(p);
  return 0;
}
