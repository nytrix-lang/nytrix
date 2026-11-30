/*
 * Loop-invariant loads in a read-only loop are read once for the vector loop.
 * Every result is checked against a reference loop whose body carries a
 * compiler barrier, which keeps that loop scalar, so the two paths share no
 * code. Sizes cover empty, shorter-than-vector, exact multiples and tails.
 */
#include <stdint.h>
#include <stdlib.h>

#define BARRIER() __asm__ __volatile__("" ::: "memory")

static int64_t pairs_fast(const int64_t *p, const int64_t *q, int n) {
  int64_t h = 0;
  for (int i = 0; i < n; i++)
    for (int j = i + 1; j < n; j++) {
      int64_t a = p[i] - p[j], b = q[i] - q[j];
      if (a < 0)
        a = -a;
      if (b < 0)
        b = -b;
      if (a < 8 && b < 8)
        h++;
    }
  return h;
}

static int64_t pairs_ref(const int64_t *p, const int64_t *q, int n) {
  int64_t h = 0;
  for (int i = 0; i < n; i++)
    for (int j = i + 1; j < n; j++) {
      BARRIER();
      int64_t a = p[i] - p[j], b = q[i] - q[j];
      if (a < 0)
        a = -a;
      if (b < 0)
        b = -b;
      if (a < 8 && b < 8)
        h++;
    }
  return h;
}

/*
 * The invariant address depends on the outer index through a row offset.
 */
static int64_t rows_fast(const int64_t *m, const int64_t *v, int r, int c) {
  int64_t tot = 0;
  for (int i = 0; i < r; i++) {
    int64_t dot = 0, cnt = 0;
    for (int j = 0; j < c; j++) {
      dot += m[i * c + j] * v[j];
      cnt += m[i * c + j] < v[j];
    }
    tot += dot * 3 + cnt;
  }
  return tot;
}

static int64_t rows_ref(const int64_t *m, const int64_t *v, int r, int c) {
  int64_t tot = 0;
  for (int i = 0; i < r; i++) {
    int64_t dot = 0, cnt = 0;
    for (int j = 0; j < c; j++) {
      BARRIER();
      dot += m[i * c + j] * v[j];
      cnt += m[i * c + j] < v[j];
    }
    tot += dot * 3 + cnt;
  }
  return tot;
}

/*
 * Wrapping arithmetic on invariant operands stays modulo 2^64.
 */
static int64_t wrap_fast(const int64_t *p, int n) {
  int64_t h = 0;
  for (int i = 0; i < n; i++)
    for (int j = i + 1; j < n; j++)
      h += (int64_t)((uint64_t)p[i] * 3u + (uint64_t)p[j]) < 0;
  return h;
}

static int64_t wrap_ref(const int64_t *p, int n) {
  int64_t h = 0;
  for (int i = 0; i < n; i++)
    for (int j = i + 1; j < n; j++) {
      BARRIER();
      h += (int64_t)((uint64_t)p[i] * 3u + (uint64_t)p[j]) < 0;
    }
  return h;
}

/*
 * Constant-sized private buffers: the address proof knows the allocation, so
 * the invariant loads of the inner loop are read once per outer iteration.
 */
#define N 203
static int fixed_size_pairs(void) {
  int64_t *p = calloc(N, 8), *q = calloc(N, 8);
  if (!p || !q)
    return 90;
  for (int i = 0; i < N; i++) {
    p[i] = (i * 37 + 11) % 101;
    q[i] = (i * 53 + 7) % 97;
  }
  int64_t fast = 0, ref = 0;
  for (int i = 0; i < N; i++)
    for (int j = i + 1; j < N; j++) {
      int64_t a = p[i] - p[j], b = q[i] - q[j];
      if (a < 0)
        a = -a;
      if (b < 0)
        b = -b;
      if (a < 8 && b < 8)
        fast++;
    }
  for (int i = 0; i < N; i++)
    for (int j = i + 1; j < N; j++) {
      BARRIER();
      int64_t a = p[i] - p[j], b = q[i] - q[j];
      if (a < 0)
        a = -a;
      if (b < 0)
        b = -b;
      if (a < 8 && b < 8)
        ref++;
    }
  free(p);
  free(q);
  return fast == ref ? 0 : 4;
}

int main(void) {
  int fixed = fixed_size_pairs();
  if (fixed)
    return fixed;
  static const int sizes[] = {0, 1, 2, 3, 4, 5, 7, 8, 9, 31, 64, 67, 203};
  for (unsigned s = 0; s < sizeof sizes / sizeof *sizes; s++) {
    int n = sizes[s];
    int64_t *p = calloc((size_t)n + 1, 8), *q = calloc((size_t)n + 1, 8);
    if (!p || !q)
      return 90;
    for (int i = 0; i < n; i++) {
      p[i] = (i * 37 + 11) % 101;
      q[i] = (i * 53 + 7) % 97;
    }
    if (pairs_fast(p, q, n) != pairs_ref(p, q, n))
      return 1;
    for (int i = 0; i < n; i++)
      p[i] = (i & 1) ? INT64_MAX - i : INT64_MIN + i * 7;
    if (wrap_fast(p, n) != wrap_ref(p, n))
      return 2;
    free(p);
    free(q);
  }
  for (int r = 0; r < 9; r++)
    for (int c = 0; c < 23; c += 3) {
      int64_t *m = calloc((size_t)r * c + 1, 8), *v = calloc((size_t)c + 1, 8);
      if (!m || !v)
        return 91;
      for (int i = 0; i < r * c; i++)
        m[i] = (i * 7919) % 1009 - 500;
      for (int i = 0; i < c; i++)
        v[i] = (i * 31) % 17 - 8;
      if (rows_fast(m, v, r, c) != rows_ref(m, v, r, c))
        return 3;
      free(m);
      free(v);
    }
  return 0;
}
