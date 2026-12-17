/*
 * Loop dependence testing: GCD (exact, necessary) plus a Banerjee-style
 * interval bound (conservative, sufficient for independence).
 *
 * Both tests are used the way the vectorizer needs them: an INDEPENDENT answer
 * must be a proof, because it lets the caller run iterations in parallel. A
 * DEPENDENT answer only means "not proven independent", and keeps the loop
 * scalar. Getting DEPENDENT where the truth is independence costs performance;
 * the reverse would be a miscompile, so every unproven case lands there.
 */

#include "code/backend/passes/verify/depend.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int64_t dep_gcd(int64_t a, int64_t b) {
  if (a < 0)
    a = -a;
  if (b < 0)
    b = -b;
  while (b) {
    int64_t t = a % b;
    a = b;
    b = t;
  }
  return a;
}

int nyr_depend_gcd_solvable(int64_t base_a, int64_t stride_a, int64_t base_b,
                            int64_t stride_b, unsigned width_a,
                            unsigned width_b) {
  /*
   * The accesses overlap when (base_a + i*stride_a) - (base_b + j*stride_b)
   * lies in [-(width_a - 1), width_b - 1]. i*stride_a - j*stride_b takes every
   * multiple of g = gcd(strides), so a solution exists iff some value of that
   * window is congruent to base_b - base_a modulo g.
   */
  __int128 wa = width_a ? width_a : 1, wb = width_b ? width_b : 1;
  __int128 d = (__int128)base_a - base_b;
  if (stride_a == INT64_MIN || stride_b == INT64_MIN)
    return 1;
  __int128 g = dep_gcd(stride_a, stride_b);
  if (g == 0)
    return d > -wa && d < wb;
  __int128 r = d % g;
  if (r < 0)
    r += g;
  return r < wb || g - r < wa;
}

static nyr_depend_result_t dep_pair_1d(int64_t base_a, int64_t stride_a,
                                       int64_t base_b, int64_t stride_b,
                                       int64_t width_a, int64_t width_b,
                                       int64_t trip, int is_store_a,
                                       int is_store_b) {
  if (!is_store_a && !is_store_b)
    return NYR_DEPEND_INDEPENDENT; /* read/read never conflicts */
  if (trip <= 0)
    return NYR_DEPEND_INDEPENDENT;
  if (width_a <= 0)
    width_a = 1;
  if (width_b <= 0)
    width_b = 1;

  /*
   * Exact: no integer pair can make the byte ranges overlap.
   */
  if (!nyr_depend_gcd_solvable(base_a, stride_a, base_b, stride_b,
                               (unsigned)width_a, (unsigned)width_b))
    return NYR_DEPEND_INDEPENDENT;

  /*
   * Bounds of i*stride_a - j*stride_b over i,j in [0, trip-1]: the extremes are
   * at the corners. 128-bit, so long trips with wide strides cannot wrap.
   */
  __int128 n = (__int128)trip - 1;
  __int128 sa = n * stride_a, sb = n * stride_b;
  __int128 lo = (sa < 0 ? sa : 0) - (sb > 0 ? sb : 0);
  __int128 hi = (sa > 0 ? sa : 0) - (sb < 0 ? sb : 0);
  __int128 d = (__int128)base_b - base_a; /* overlap iff i*sa - j*sb is near d */
  if (d + width_b - 1 < lo || d - width_a + 1 > hi)
    return NYR_DEPEND_INDEPENDENT;
  return NYR_DEPEND_DEPENDENT;
}

nyr_depend_result_t nyr_depend_pair_1d(const nyr_depend_acc_t *a,
                                       const nyr_depend_acc_t *b, int64_t trip) {
  if (!a || !b)
    return NYR_DEPEND_DEPENDENT;
  return dep_pair_1d(a->base, a->stride, b->base, b->stride, a->width, b->width,
                     trip, a->is_store, b->is_store);
}

nyr_depend_result_t nyr_depend_pair_nd(const nyr_depend_acc_nd_t *a,
                                       const nyr_depend_acc_nd_t *b,
                                       const int64_t trip[NYR_DEPEND_MAX_DIMS]) {
  if (!a || !b || !trip)
    return NYR_DEPEND_DEPENDENT;
  if (!a->is_store && !b->is_store)
    return NYR_DEPEND_INDEPENDENT;
  if (a->dims <= 0 || b->dims <= 0 || a->dims != b->dims)
    return NYR_DEPEND_DEPENDENT;

  /*
   * A dependence must hold in every dimension, so one proven-independent
   * dimension is enough to prove the pair independent.
   */
  int unproven = 0;
  for (int k = 0; k < a->dims && k < NYR_DEPEND_MAX_DIMS; ++k) {
    if (trip[k] <= 0)
      continue;
    if (dep_pair_1d(a->base[k], a->stride[k], b->base[k], b->stride[k],
                    k + 1 == a->dims ? a->width : 1,
                    k + 1 == b->dims ? b->width : 1, trip[k], 1, 1) ==
        NYR_DEPEND_INDEPENDENT)
      return NYR_DEPEND_INDEPENDENT;
    ++unproven;
  }
  return unproven ? NYR_DEPEND_DEPENDENT : NYR_DEPEND_INDEPENDENT;
}

typedef struct {
  const char *name;
  nyr_depend_acc_t a;
  nyr_depend_acc_t b;
  int64_t trip;
  nyr_depend_result_t want;
} dep_case_t;

static const dep_case_t dep_cases[] = {
    {"read/read", {0, 1, 8, 0}, {0, 1, 8, 0}, 128, NYR_DEPEND_INDEPENDENT},
    {"same-root store/load", {0, 1, 8, 1}, {0, 1, 8, 0}, 128,
     NYR_DEPEND_DEPENDENT},
    /*
     * a[i] = a[i+1]: stencil shift of one element overlaps by width - stride.
     */
    {"shifted by one", {0, 1, 4, 1}, {1, 1, 4, 0}, 128,
     NYR_DEPEND_DEPENDENT},
    /*
     * Disjoint arrays: offset 1000, span 128*8 = 1024 - 8 + 8 stays clear.
     */
    {"separate buffers", {0, 1, 8, 1}, {4096, 1, 8, 0}, 128,
     NYR_DEPEND_INDEPENDENT},
    /*
     * Stride 2 vs stride 2 at an odd offset: no integer solution.
     */
    {"even strides, odd offset", {0, 2, 1, 1}, {1, 2, 1, 0}, 64,
     NYR_DEPEND_INDEPENDENT},
    /*
     * Stride 2 at offset 2 does meet.
     */
    {"even strides, even offset", {0, 2, 4, 1}, {2, 2, 4, 0}, 64,
     NYR_DEPEND_DEPENDENT},
    /*
     * Widening store vs narrow load, stride 4, offset 2: 0,4,8 vs 2,6,10 with
     * widths 2/2 -> the ranges touch at 2..? no: [0,2) [2,4) disjoint.
     */
    {"narrow, stride-wide", {0, 4, 2, 1}, {2, 4, 2, 0}, 32,
     NYR_DEPEND_INDEPENDENT},
    {"negative stride", {0, -1, 8, 1}, {0, -1, 8, 0}, 64,
     NYR_DEPEND_DEPENDENT},
    /*
     * Descending from 63 to 0 meets ascending from 0 to 63.
     */
    {"negative vs positive", {63, -1, 8, 1}, {0, 1, 8, 0}, 64,
     NYR_DEPEND_DEPENDENT},
    /*
     * Descending into negative indices never meets an ascending positive run.
     */
    {"negative run, positive run", {0, -1, 8, 1}, {63, 1, 8, 0}, 64,
     NYR_DEPEND_INDEPENDENT},
    {"trip 1 same address", {0, 1, 8, 1}, {0, 1, 8, 0}, 1,
     NYR_DEPEND_DEPENDENT},
    {"trip 0", {0, 1, 8, 1}, {0, 1, 8, 0}, 0, NYR_DEPEND_INDEPENDENT},
    /*
     * Addresses never equal, but the 8-byte ranges overlap by four.
     */
    {"partial overlap", {0, 8, 8, 1}, {4, 8, 8, 0}, 16,
     NYR_DEPEND_DEPENDENT},
    {"gap between wide strides", {0, 16, 8, 1}, {8, 16, 8, 0}, 16,
     NYR_DEPEND_INDEPENDENT},
    /*
     * (trip-1)*stride exceeds int64: must not wrap into "independent".
     */
    {"huge stride", {0, INT64_MAX / 2, 8, 1}, {0, 1, 8, 0}, 8,
     NYR_DEPEND_DEPENDENT},
};

static const char *dep_result_name(nyr_depend_result_t r) {
  switch (r) {
  case NYR_DEPEND_INDEPENDENT:
    return "independent";
  case NYR_DEPEND_DEPENDENT:
    return "dependent";
  case NYR_DEPEND_UNKNOWN:
  default:
    return "unknown";
  }
}

size_t nyr_depend_selftest(char *err, size_t err_len, size_t *cases) {
  size_t failures = 0;
  size_t n = sizeof(dep_cases) / sizeof(dep_cases[0]);
  if (cases)
    *cases = n;
  for (size_t i = 0; i < n; ++i) {
    const dep_case_t *c = &dep_cases[i];
    nyr_depend_result_t got = nyr_depend_pair_1d(&c->a, &c->b, c->trip);
    if (got == c->want)
      continue;
    if (err && err_len && *err == '\0')
      snprintf(err, err_len, "%s: expected %s, got %s", c->name,
               dep_result_name(c->want), dep_result_name(got));
    ++failures;
  }

  /*
   * Multi-dimension: a 2D nest whose column stride separates the references
   * is independent even though the row stride alone would look dependent.
   */
  nyr_depend_acc_nd_t na = {{0, 0}, {1, 8}, 8, 2, 1};
  nyr_depend_acc_nd_t nb = {{0, 0}, {1, 8}, 8, 2, 0};
  int64_t trip2[NYR_DEPEND_MAX_DIMS] = {64, 64};
  if (nyr_depend_pair_nd(&na, &nb, trip2) != NYR_DEPEND_DEPENDENT) {
    if (err && err_len && *err == '\0')
      snprintf(err, err_len, "2d same layout: expected dependent");
    ++failures;
  }
  nyr_depend_acc_nd_t nc = {{0, 0}, {1, 8}, 8, 2, 0};
  nc.base[0] = 4096;
  if (nyr_depend_pair_nd(&na, &nc, trip2) != NYR_DEPEND_INDEPENDENT) {
    if (err && err_len && *err == '\0')
      snprintf(err, err_len, "2d separate rows: expected independent");
    ++failures;
  }
  if (cases)
    *cases = n + 2;
  return failures;
}
