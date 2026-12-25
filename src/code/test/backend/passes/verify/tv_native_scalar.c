/*
 * Differential check of NYIR scalar semantics against the host native path.
 * This test is intentionally outside production compilation: it evaluates a
 * deterministic corpus in the NYIR interpreter and through the native JIT.
 */
#include "opt.h"

#include <inttypes.h>
#include <nyr/nyr.h>
#include <stdio.h>
#include <stdlib.h>

#if defined(__x86_64__) || defined(_M_X64)

static uint64_t next_word(uint64_t *state) {
  uint64_t x = *state;
  x ^= x >> 12;
  x ^= x << 25;
  x ^= x >> 27;
  *state = x;
  return x * UINT64_C(2685821657736338717);
}

static bool build_case(nyr_func_t *f, size_t seed) {
  static const nyr_op_t ops[] = {
      NYIR_ADD_I64, NYIR_SUB_I64, NYIR_MUL_I64,
      NYIR_AND_I64, NYIR_OR_I64,  NYIR_XOR_I64,
  };
  uint64_t state = UINT64_C(0x9e3779b97f4a7c15) ^ (uint64_t)seed;
  nyr_opt_begin(f);
  int value = nyr_opt_const(f, (int64_t)(next_word(&state) % 101) - 50);
  if (value < 0)
    return false;
  for (size_t i = 0; i < 12; ++i) {
    int rhs = nyr_opt_const(f, (int64_t)(next_word(&state) % 17) - 8);
    nyr_op_t op = ops[next_word(&state) % (sizeof(ops) / sizeof(ops[0]))];
    value = nyr_opt_binop(f, op, value, rhs);
    if (value < 0)
      return false;
  }
  nyr_opt_ret(f, value);
  return nyr_opt_verify(f, "tv-native-scalar");
}

static bool check_case(size_t seed) {
  nyr_func_t f = {0};
  char err[256] = {0};
  int64_t interpreted = 0;
  int64_t native = 0;
  bool ok = build_case(&f, seed) &&
            nyr_opt_eval_outcome(&f, NULL, 0, 1000, &interpreted, err,
                                 sizeof(err)) &&
            nyr_jit_run(&f, &native, err, sizeof(err)) &&
            interpreted == native;
  if (!ok) {
    fprintf(stderr,
            "[tv-native-scalar] seed=%zu interpreted=%" PRId64
            " native=%" PRId64 " error=%s\n",
            seed, interpreted, native, err[0] ? err : "result mismatch");
    nyr_dump(stderr, &f, "tv-native-scalar-failure");
  }
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  enum { CASES = 64 };
  for (size_t seed = 1; seed <= CASES; ++seed)
    if (!check_case(seed))
      return 1;
  printf("[tv-native-scalar] %d deterministic NYIR/native cases agree\n",
         CASES);
  return 0;
}

#else

int main(void) {
  puts("[tv-native-scalar] host native JIT target unsupported; skipped");
  return 0;
}

#endif
