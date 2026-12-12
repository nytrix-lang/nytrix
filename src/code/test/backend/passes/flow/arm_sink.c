/*
 * Driver for nyr_arm_sink.
 *
 * Positive: select(c, (K1 >> s) & 15, (K2 >> s) & 15) becomes
 * ((select(c, K1, K2)) >> s) & 15, and the function value is unchanged.
 * Negative: arms whose differing leaves are not constant-like stay put.
 */
#include "opt.h"

static int build(nyr_func_t *f, bool constant_leaves, size_t *select_pc) {
  nyr_opt_begin(f);
  int s = nyr_opt_const(f, 4);
  int c = nyr_opt_cmp(f, nyr_opt_const(f, 1), nyr_opt_const(f, 2), NYIR_CMP_LT);
  int m = nyr_opt_const(f, 15);
  int k1 = constant_leaves ? nyr_opt_const(f, 0x5321)
                           : nyr_opt_binop(f, NYIR_ADD_I64, s, m);
  int k2 = nyr_opt_const(f, 0x5043);
  int a = nyr_opt_binop(f, NYIR_AND_I64, nyr_opt_binop(f, NYIR_SAR_I64, k1, s), m);
  int b = nyr_opt_binop(f, NYIR_AND_I64, nyr_opt_binop(f, NYIR_SAR_I64, k2, s), m);
  int r = nyr_opt_select(f, c, a, b);
  *select_pc = f->len - 1;
  nyr_opt_ret(f, r);
  return r;
}

static bool arm_sink_folds_table_arms(void) {
  nyr_func_t f;
  size_t pc = 0;
  build(&f, true, &pc);
  long long before = nyr_opt_eval(&f, "arm-sink/before");
  bool ok = nyr_opt_verify(&f, "arm-sink/before") && nyr_arm_sink(&f) &&
            nyr_opt_verify(&f, "arm-sink/after");
  /*
   * The select's slot now holds the shared AND; one SELECT picks K.
   */
  size_t selects = 0, root = SIZE_MAX;
  for (size_t i = 0; ok && i < f.len; ++i) {
    selects += f.data[i].op == NYIR_SELECT_I64;
    if (f.data[i].op == NYIR_RET)
      root = i - 1;
  }
  ok = ok && selects == 1 && root != SIZE_MAX &&
       f.data[root].op == NYIR_AND_I64 &&
       nyr_opt_eval(&f, "arm-sink/after") == before;
  if (!ok) nyr_dump(stderr, &f, "arm-sink");
  nyr_ir_func_free(&f);
  return ok;
}

static bool arm_sink_keeps_general_arms(void) {
  nyr_func_t f;
  size_t pc = 0;
  build(&f, false, &pc);
  bool ok = nyr_arm_sink(&f) && nyr_opt_verify(&f, "arm-sink/general") &&
            f.data[pc].op == NYIR_SELECT_I64;
  if (!ok) nyr_dump(stderr, &f, "arm-sink/general");
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  if (!arm_sink_folds_table_arms() || !arm_sink_keeps_general_arms())
    return 1;
  puts("[arm_sink] switch-table arms sink; general arms stay");
  return 0;
}
