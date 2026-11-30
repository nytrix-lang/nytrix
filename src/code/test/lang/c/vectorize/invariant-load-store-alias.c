/*
 * A loop that writes memory must keep its invariant-address loads in the
 * loop: the stores may change them. Cases: the store overwrites the loaded
 * element, a second pointer aliases the same buffer, and a call-free store of
 * an unrelated array. Reference loops carry a compiler barrier.
 */
#include <stdint.h>
#include <stdlib.h>

#define BARRIER() __asm__ __volatile__("" ::: "memory")

static int64_t self_fast(int64_t *p, int n) {
  int64_t s = 0;
  for (int i = 0; i < n; i++) {
    for (int j = 0; j < n; j++)
      p[j] = p[j] + p[i];
    s += p[i];
  }
  return s;
}

static int64_t self_ref(int64_t *p, int n) {
  int64_t s = 0;
  for (int i = 0; i < n; i++) {
    for (int j = 0; j < n; j++) {
      BARRIER();
      p[j] = p[j] + p[i];
    }
    s += p[i];
  }
  return s;
}

/*
 * a and b alias at runtime: b = a + 1
 */
static __attribute__((noinline)) int64_t alias_fast(int64_t *a, int64_t *b,
                                                    int n) {
  int64_t s = 0;
  for (int i = 0; i < n; i++) {
    for (int j = 0; j < n; j++) {
      a[j] = b[i] + j;
      s += b[i];
    }
  }
  return s;
}

static __attribute__((noinline)) int64_t alias_ref(int64_t *a, int64_t *b,
                                                  int n) {
  int64_t s = 0;
  for (int i = 0; i < n; i++) {
    for (int j = 0; j < n; j++) {
      BARRIER();
      a[j] = b[i] + j;
      s += b[i];
    }
  }
  return s;
}

/*
 * Constant-size private buffer: the allocation extent is known, so only the
 * in-loop store keeps the invariant load p[i] from being read once.
 */
enum { M = 67 };
static int fixed_size_self_update(void) {
  int64_t *x = calloc(M, 8), *y = calloc(M, 8);
  if (!x || !y)
    return 90;
  for (int i = 0; i < M; i++)
    x[i] = y[i] = i * 3 + 1;
  int64_t fast = 0, ref = 0;
  for (int i = 0; i < M; i++) {
    for (int j = 0; j < M; j++)
      x[j] = x[j] + x[i];
    fast += x[i];
  }
  for (int i = 0; i < M; i++) {
    for (int j = 0; j < M; j++) {
      BARRIER();
      y[j] = y[j] + y[i];
    }
    ref += y[i];
  }
  for (int i = 0; i < M; i++)
    if (x[i] != y[i])
      return 5;
  free(x);
  free(y);
  return fast == ref ? 0 : 4;
}

int main(void) {
  int fixed = fixed_size_self_update();
  if (fixed)
    return fixed;
  for (int n = 0; n < 40; n += 3) {
    int64_t *x = calloc((size_t)n + 2, 8), *y = calloc((size_t)n + 2, 8);
    int64_t *u = calloc((size_t)n + 2, 8), *w = calloc((size_t)n + 2, 8);
    if (!x || !y || !u || !w)
      return 90;
    for (int i = 0; i < n; i++)
      x[i] = y[i] = i * 3 + 1;
    if (self_fast(x, n) != self_ref(y, n))
      return 1;
    for (int i = 0; i < n + 1; i++)
      u[i] = w[i] = i * 5 - 7;
    int64_t fast = alias_fast(u, u + 1, n);
    int64_t ref = alias_ref(w, w + 1, n);
    if (fast != ref)
      return 2;
    for (int i = 0; i < n + 1; i++)
      if (u[i] != w[i])
        return 3;
    free(x);
    free(y);
    free(u);
    free(w);
  }
  return 0;
}
