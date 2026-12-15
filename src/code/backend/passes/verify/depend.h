/*
 * Loop dependence testing for the vectorizer.
 *
 * A dependence test gets two affine references and a trip count. It answers
 * INDEPENDENT only when it can prove that no iteration pair touches the same
 * byte, and DEPENDENT otherwise (may-depend, not must-depend). Callers must
 * treat DEPENDENT as "stay scalar", so a wrong answer here can only cost
 * speed, never correctness.
 */
#ifndef NYR_PASSES_VERIFY_DEPEND_H
#define NYR_PASSES_VERIFY_DEPEND_H

#include <stddef.h>
#include <stdint.h>

#define NYR_DEPEND_MAX_DIMS 3

typedef struct {
  /* Reference a[k] = base + k * stride, k in [0, trip). */
  int64_t base;
  int64_t stride;
  /* Access width in bytes; the two references conflict when they overlap. */
  unsigned width;
  int is_store;
} nyr_depend_acc_t;

typedef struct {
  /* One affine term per loop dimension of the nest. */
  int64_t base[NYR_DEPEND_MAX_DIMS];
  int64_t stride[NYR_DEPEND_MAX_DIMS];
  unsigned width;
  int dims;
  int is_store;
} nyr_depend_acc_nd_t;

typedef enum {
  NYR_DEPEND_UNKNOWN = 0,
  NYR_DEPEND_INDEPENDENT,
  NYR_DEPEND_DEPENDENT,
} nyr_depend_result_t;

/* Single-dimension test. `trip` is the iteration count, not the bound. */
nyr_depend_result_t nyr_depend_pair_1d(const nyr_depend_acc_t *a,
                                       const nyr_depend_acc_t *b, int64_t trip);

/* Multi-dimension test with direction per dimension. */
nyr_depend_result_t nyr_depend_pair_nd(const nyr_depend_acc_nd_t *a,
                                       const nyr_depend_acc_nd_t *b,
                                       const int64_t trip[NYR_DEPEND_MAX_DIMS]);

/* Exact necessary condition: can any multiple of gcd(stride_a, stride_b) bring
 * the two byte ranges together? Returns 1 when it can (may depend). */
int nyr_depend_gcd_solvable(int64_t base_a, int64_t stride_a, int64_t base_b,
                            int64_t stride_b, unsigned width_a,
                            unsigned width_b);

/*
 * Self-test over a fixed table of known-answer cases. Returns the number of
 * failures (0 = pass) and writes the first failure to `err` when non-NULL.
 * `cases` receives the number of cases checked.
 */
size_t nyr_depend_selftest(char *err, size_t err_len, size_t *cases);

#endif
