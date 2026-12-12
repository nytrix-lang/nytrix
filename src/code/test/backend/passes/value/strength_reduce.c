/*
 * NYIR regression tests for integer strength-reduction transformations.
 */
#include "opt.h"

#include <stdint.h>

static const nyr_inst_t *find_def(const nyr_func_t *f, int value) {
  if (!f || value < 0)
    return NULL;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].dst == value)
      return &f->data[i];
  return NULL;
}

static int64_t eval_input(nyr_func_t *f, int64_t input) {
  int64_t locals[8] = {input};
  nyr_eval_result_t result = {0};
  char err[256] = {0};
  if (!nyr_ir_eval(f, locals, 8, 500, &result, err, sizeof(err))) {
    fprintf(stderr, "[strength-reduce] eval failed: %s\n", err);
    exit(1);
  }
  int64_t value = result.result;
  nyr_eval_result_free(&result);
  return value;
}

static void build_scaled_add(nyr_func_t *f, bool extra_scaled_use,
                             int *result_out) {
  nyr_opt_begin(f);
  int x = nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                      .dst = -1,
                                      .a = -1,
                                      .b = -1,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .imm = 0,
                                      .scalar_class = NYIR_SCALAR_I64_RAW});
  int one = nyr_opt_const(f, 1);
  int plus = nyr_opt_binop(f, NYIR_ADD_I64, x, one);
  int shift_one = nyr_opt_const(f, 1);
  int scaled = nyr_opt_binop(f, NYIR_SHL_I64, plus, shift_one);
  int scaled_copy = nyr_opt_emit_abc(f, NYIR_COPY, scaled, -1, -1);
  int x_copy = nyr_opt_emit_abc(f, NYIR_COPY, x, -1, -1);
  int result = nyr_opt_binop(f, NYIR_ADD_I64, scaled_copy, x_copy);
  if (extra_scaled_use)
    (void)nyr_opt_binop(f, NYIR_ADD_I64, scaled, one);
  nyr_opt_ret(f, result);
  *result_out = result;
}

static bool test_wraparound_reassociation(void) {
  static const int64_t inputs[] = {
      0, 1, -1, 17, -9223372036854775807LL - 1, 9223372036854775807LL};
  nyr_func_t f;
  int result = -1;
  build_scaled_add(&f, false, &result);
  bool ok = nyr_opt_verify(&f, "strength-reduce/before");
  int64_t before[sizeof(inputs) / sizeof(inputs[0])];
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i)
    before[i] = eval_input(&f, inputs[i]);
  ok = ok && nyr_strength_reduce(&f) &&
       nyr_opt_verify(&f, "strength-reduce/after");
  bool saw_reassociated_result = false;
  for (size_t i = 0; i < f.len; ++i) {
    const nyr_inst_t *in = &f.data[i];
    if (in->dst != result || in->op != NYIR_ADD_I64)
      continue;
    const nyr_inst_t *mul = find_def(&f, in->a);
    saw_reassociated_result = mul && mul->op == NYIR_MUL_I64;
    int64_t multiplier = 0, addend = 0;
    if (saw_reassociated_result) {
      const nyr_inst_t *mult = find_def(&f, mul->b);
      const nyr_inst_t *add = find_def(&f, in->b);
      saw_reassociated_result = mult && add && mult->op == NYIR_CONST_I64 &&
                                add->op == NYIR_CONST_I64;
      if (saw_reassociated_result) {
        multiplier = mult->imm;
        addend = add->imm;
        saw_reassociated_result = multiplier == 3 && addend == 2;
      }
    }
    break;
  }
  ok = ok && saw_reassociated_result;
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i)
    ok = before[i] == eval_input(&f, inputs[i]);
  if (!ok) {
    fprintf(stderr, "[strength-reduce] wrapping reassociation failed\n");
    nyr_dump(stderr, &f, "strength-reduce/wrapping");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_shared_intermediate_is_not_rewritten(void) {
  nyr_func_t f;
  int result = -1;
  build_scaled_add(&f, true, &result);
  int64_t before = eval_input(&f, 123);
  bool ok = nyr_strength_reduce(&f) &&
            nyr_opt_verify(&f, "strength-reduce/shared-intermediate") &&
            eval_input(&f, 123) == before;
  for (size_t i = 0; ok && i < f.len; ++i)
    if (f.data[i].op == NYIR_MUL_I64 && f.data[i].b >= 0 &&
        f.data[i].b < f.next_value) {
      const nyr_inst_t *mult = find_def(&f, f.data[i].b);
      bool is_three = mult && mult->op == NYIR_CONST_I64 && mult->imm == 3;
      if (is_three)
        ok = false;
    }
  if (!ok) {
    fprintf(stderr, "[strength-reduce] shared intermediate should retain "
                    "original expression\n");
    nyr_dump(stderr, &f, "strength-reduce/shared");
  }
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * Three eligible sites in one function exercise the bounded fixpoint.
 */
static bool test_multisite_scaled_add(void) {
  static const int64_t inputs[] = {INT64_MIN, -31, -1, 0, 1, 17, INT64_MAX};
  nyr_func_t f;
  nyr_opt_begin(&f);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int partial[3];
  for (int i = 0; i < 3; ++i) {
    int scale = 1 << (i + 1);
    int c = nyr_opt_const(&f, i + 2);
    int plus = nyr_opt_binop(&f, NYIR_ADD_I64, x, c);
    int multiplier = nyr_opt_const(&f, scale);
    int product = nyr_opt_binop(&f, NYIR_MUL_I64, plus, multiplier);
    partial[i] = nyr_opt_binop(&f, NYIR_ADD_I64, product, x);
  }
  int total = nyr_opt_binop(&f, NYIR_ADD_I64, partial[0], partial[1]);
  total = nyr_opt_binop(&f, NYIR_ADD_I64, total, partial[2]);
  nyr_opt_ret(&f, total);
  bool ok = nyr_opt_verify(&f, "strength-reduce/multisite-before");
  int64_t expected[sizeof(inputs) / sizeof(inputs[0])];
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i)
    expected[i] = eval_input(&f, inputs[i]);
  ok = ok && nyr_strength_reduce(&f) &&
       nyr_opt_verify(&f, "strength-reduce/multisite-after");
  for (int k = 0; ok && k < 3; ++k) {
    const nyr_inst_t *sum = find_def(&f, partial[k]);
    const nyr_inst_t *mul = sum && sum->op == NYIR_ADD_I64
                                ? find_def(&f, sum->a)
                                : NULL;
    const nyr_inst_t *factor = mul && mul->op == NYIR_MUL_I64
                                   ? find_def(&f, mul->b)
                                   : NULL;
    const nyr_inst_t *offset = sum ? find_def(&f, sum->b) : NULL;
    ok = factor && factor->op == NYIR_CONST_I64 &&
         factor->imm == (1 << (k + 1)) + 1 &&
         offset && offset->op == NYIR_CONST_I64 &&
         offset->imm == (int64_t)(k + 2) * (1 << (k + 1));
  }
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i)
    ok = expected[i] == eval_input(&f, inputs[i]);
  if (!ok) {
    fprintf(stderr, "[strength-reduce] multisite scaled-add failed\n");
    nyr_dump(stderr, &f, "strength-reduce/multisite");
  }
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * Subtraction uses the same LEA-shaped coefficient but a negative scaled
 * offset.  Multiplication of signed extremes is deliberately done in u64 so
 * the test checks modulo-2^64 semantics without signed C overflow.
 */
static bool test_scaled_add_extension(int scale, bool subtract, bool shift,
                                      bool swapped, int64_t c,
                                      const char *optout, bool shared_plus,
                                      bool source_debug) {
  static const int64_t inputs[] = {INT64_MIN, INT64_MIN + 1, -999, -1,
                                   0, 1, 999, INT64_MAX - 1, INT64_MAX};
  nyr_func_t f;
  nyr_opt_begin(&f);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int constant = nyr_opt_const(&f, c);
  int offset = nyr_opt_binop(&f, subtract ? NYIR_SUB_I64 : NYIR_ADD_I64,
                            x, constant);
  if (source_debug) {
    f.data[f.len - 1].debug.file = "strength-test.ny";
    f.data[f.len - 1].debug.line = 1;
  }
  int factor = nyr_opt_const(&f, shift ? (scale == 2 ? 1 : scale == 4 ? 2 : 3)
                                          : scale);
  int scaled = shift ? nyr_opt_binop(&f, NYIR_SHL_I64, offset, factor)
                     : nyr_opt_binop(&f, NYIR_MUL_I64,
                                     swapped ? factor : offset,
                                     swapped ? offset : factor);
  int copied = nyr_opt_emit_abc(&f, NYIR_COPY, scaled, -1, -1);
  int x_copy = nyr_opt_emit_abc(&f, NYIR_COPY, x, -1, -1);
  int result = nyr_opt_binop(&f, NYIR_ADD_I64, swapped ? x_copy : copied,
                             swapped ? copied : x_copy);
  if (shared_plus)
    (void)nyr_opt_binop(&f, NYIR_ADD_I64, offset, constant);
  nyr_opt_ret(&f, result);

  bool disabled = optout && *optout && strcmp(optout, "0") != 0;
  bool combined = !shared_plus && !source_debug && (!disabled || !subtract);
  bool ok = nyr_opt_verify(&f, "strength-reduce/ext-before");
  int64_t before[sizeof(inputs) / sizeof(*inputs)];
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(*inputs); ++i)
    before[i] = eval_input(&f, inputs[i]);
  if (optout && nyr_opt_setenv("NYTRIX_NO_STRENGTH_SCALED_ADD_EXT", optout))
    ok = false;
  if (ok)
    ok = nyr_strength_reduce(&f);
  if (optout)
    nyr_opt_unsetenv("NYTRIX_NO_STRENGTH_SCALED_ADD_EXT");
  ok = ok && nyr_opt_verify(&f, "strength-reduce/ext-after");
  const nyr_inst_t *sum = find_def(&f, result);
  const nyr_inst_t *mul = sum ? find_def(&f, sum->a) : NULL;
  const nyr_inst_t *k = mul && mul->op == NYIR_MUL_I64
                            ? find_def(&f, mul->b) : NULL;
  const nyr_inst_t *scaled_c = sum ? find_def(&f, sum->b) : NULL;
  uint64_t scaled_bits = (uint64_t)c * (uint64_t)scale;
  int64_t expected_scaled;
  memcpy(&expected_scaled, &scaled_bits, sizeof(expected_scaled));
  if (combined) {
    ok = ok && sum && sum->op == (subtract ? NYIR_SUB_I64 : NYIR_ADD_I64) &&
         mul && mul->op == NYIR_MUL_I64 && mul->a == x &&
         k && k->op == NYIR_CONST_I64 && k->imm == scale + 1 &&
         scaled_c && scaled_c->op == NYIR_CONST_I64 &&
         scaled_c->imm == expected_scaled;
  } else {
    /*
     * A disabled or shared/annotated intermediate cannot be reassociated.
     */
    ok = ok && !(k && k->op == NYIR_CONST_I64 && k->imm == scale + 1);
  }
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(*inputs); ++i)
    ok = before[i] == eval_input(&f, inputs[i]);
  if (!ok) {
    fprintf(stderr,
            "[strength-reduce] scaled extension scale=%d sub=%d shift=%d "
            "swapped=%d optout=%s shared=%d debug=%d failed\n",
            scale, subtract, shift, swapped, optout ? optout : "unset",
            shared_plus, source_debug);
    nyr_dump(stderr, &f, "strength-reduce/scaled-ext");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_multisite_scaled_sub(void) {
  static const int64_t inputs[] = {INT64_MIN, INT64_MIN + 1, -31, -1,
                                   0, 1, INT64_MAX - 1, INT64_MAX};
  nyr_func_t f;
  nyr_opt_begin(&f);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int results[3];
  const int64_t offsets[] = {INT64_MIN, INT64_MAX, -7};
  for (int i = 0; i < 3; ++i) {
    int scale = 1 << (i + 1);
    int c = nyr_opt_const(&f, offsets[i]);
    int sub = nyr_opt_binop(&f, NYIR_SUB_I64, x, c);
    int factor = nyr_opt_const(&f, scale);
    int prod = nyr_opt_binop(&f, NYIR_MUL_I64, sub, factor);
    results[i] = nyr_opt_binop(&f, NYIR_ADD_I64, prod, x);
  }
  int total = nyr_opt_binop(&f, NYIR_XOR_I64, results[0], results[1]);
  total = nyr_opt_binop(&f, NYIR_XOR_I64, total, results[2]);
  nyr_opt_ret(&f, total);
  bool ok = nyr_opt_verify(&f, "strength-reduce/multisub-before");
  int64_t expected[sizeof(inputs) / sizeof(*inputs)];
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(*inputs); ++i)
    expected[i] = eval_input(&f, inputs[i]);
  ok = ok && nyr_strength_reduce(&f) &&
       nyr_opt_verify(&f, "strength-reduce/multisub-after");
  for (int i = 0; ok && i < 3; ++i) {
    const nyr_inst_t *sub = find_def(&f, results[i]);
    const nyr_inst_t *mul = sub && sub->op == NYIR_SUB_I64
                                ? find_def(&f, sub->a)
                                : NULL;
    const nyr_inst_t *factor = mul && mul->op == NYIR_MUL_I64
                                   ? find_def(&f, mul->b)
                                   : NULL;
    const nyr_inst_t *offset = sub ? find_def(&f, sub->b) : NULL;
    uint64_t bits = (uint64_t)offsets[i] * (uint64_t)(1 << (i + 1));
    int64_t expected_c;
    memcpy(&expected_c, &bits, sizeof(expected_c));
    ok = factor && factor->op == NYIR_CONST_I64 &&
         factor->imm == (1 << (i + 1)) + 1 &&
         offset && offset->op == NYIR_CONST_I64 && offset->imm == expected_c;
  }
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(*inputs); ++i)
    ok = expected[i] == eval_input(&f, inputs[i]);
  if (!ok)
    nyr_dump(stderr, &f, "strength-reduce/multisub");
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_scaled_add_iteration_budget(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int sums[10];
  int result = nyr_opt_const(&f, 0);
  for (int i = 0; i < 10; ++i) {
    int scale = 1 << (i % 3 + 1);
    int c = nyr_opt_const(&f, i + 1);
    int minus = nyr_opt_binop(&f, NYIR_SUB_I64, x, c);
    int product = nyr_opt_binop(&f, NYIR_MUL_I64, minus,
                                 nyr_opt_const(&f, scale));
    sums[i] = nyr_opt_binop(&f, NYIR_ADD_I64, product, x);
    result = nyr_opt_binop(&f, NYIR_XOR_I64, result, sums[i]);
  }
  nyr_opt_ret(&f, result);
  const int64_t inputs[] = {INT64_MIN, -31, -1, 0, 1, 31, INT64_MAX};
  int64_t expected[sizeof(inputs) / sizeof(*inputs)];
  bool ok = nyr_opt_verify(&f, "strength-reduce/budget-before");
  for (size_t j = 0; ok && j < sizeof(inputs) / sizeof(*inputs); ++j)
    expected[j] = eval_input(&f, inputs[j]);
  ok = ok && nyr_strength_reduce(&f) &&
       nyr_opt_verify(&f, "strength-reduce/budget-after");
  size_t rewrites = 0;
  for (int i = 0; ok && i < 10; ++i) {
    const nyr_inst_t *sum = find_def(&f, sums[i]);
    const nyr_inst_t *mul = sum && sum->op == NYIR_SUB_I64
                                ? find_def(&f, sum->a) : NULL;
    const nyr_inst_t *factor = mul && mul->op == NYIR_MUL_I64
                                   ? find_def(&f, mul->b) : NULL;
    if (factor && factor->op == NYIR_CONST_I64 &&
        factor->imm == (1 << (i % 3 + 1)) + 1)
      ++rewrites;
  }
  ok = ok && rewrites == 8;
  for (size_t j = 0; ok && j < sizeof(inputs) / sizeof(*inputs); ++j)
    ok = expected[j] == eval_input(&f, inputs[j]);
  if (!ok) {
    fprintf(stderr, "[strength-reduce] scaled-add iteration budget failed "
                    "(rewrites=%zu)\n", rewrites);
    nyr_dump(stderr, &f, "strength-reduce/budget");
  }
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * A bounded eight-round analysis must not arbitrarily stop at the eighth
 * independent address-offset distribution. In records the ninth site was a
 * load address in a different branch and the missed fold introduced one
 * extra LEA on the common path. All sites here are independent and may be
 * rewritten against one pre-rewrite definition/use-count snapshot.
 */
static bool test_multisite_shift_distribution(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int shifts[11];
  int result = nyr_opt_const(&f, 0);
  for (int i = 0; i < 11; ++i) {
    int plus = nyr_opt_binop(&f, NYIR_ADD_I64, x,
                            nyr_opt_const(&f, i + 1));
    shifts[i] = nyr_opt_binop(&f, NYIR_SHL_I64, plus,
                              nyr_opt_const(&f, i % 3 + 1));
    result = nyr_opt_binop(&f, NYIR_XOR_I64, result, shifts[i]);
  }
  nyr_opt_ret(&f, result);
  const int64_t inputs[] = {INT64_MIN, INT64_MIN + 1, -31, -1,
                            0, 1, 31, INT64_MAX - 1, INT64_MAX};
  int64_t expected[sizeof(inputs) / sizeof(*inputs)];
  bool ok = nyr_opt_verify(&f, "strength-reduce/shift-batch-before");
  for (size_t j = 0; ok && j < sizeof(inputs) / sizeof(*inputs); ++j)
    expected[j] = eval_input(&f, inputs[j]);
  ok = ok && nyr_strength_reduce(&f) &&
       nyr_opt_verify(&f, "strength-reduce/shift-batch-after");
  for (int i = 0; ok && i < 11; ++i) {
    const nyr_inst_t *sum = find_def(&f, shifts[i]);
    const nyr_inst_t *shifted_x = sum && sum->op == NYIR_ADD_I64
                                      ? find_def(&f, sum->a) : NULL;
    const nyr_inst_t *offset = sum ? find_def(&f, sum->b) : NULL;
    ok = shifted_x && shifted_x->op == NYIR_SHL_I64 &&
         shifted_x->a == x && offset && offset->op == NYIR_CONST_I64 &&
         offset->imm == (int64_t)(i + 1) * (1 << (i % 3 + 1));
  }
  for (size_t j = 0; ok && j < sizeof(inputs) / sizeof(*inputs); ++j)
    ok = expected[j] == eval_input(&f, inputs[j]);
  if (!ok) {
    fprintf(stderr, "[strength-reduce] independent shift batching failed\n");
    nyr_dump(stderr, &f, "strength-reduce/shift-batch");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_scaled_add_guarded_metadata(void) {
  for (int guarded = 0; guarded < 2; ++guarded) {
    nyr_func_t f;
    nyr_opt_begin(&f);
    int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
    int c = nyr_opt_const(&f, 3);
    int sub = nyr_opt_binop(&f, NYIR_SUB_I64, x, c);
    if (guarded == 0)
      f.data[f.len - 1].flags |= NYIR_INST_F_NO_OVERFLOW;
    int four = nyr_opt_const(&f, 4);
    int scaled = nyr_opt_binop(&f, NYIR_MUL_I64, sub, four);
    int result = nyr_opt_binop(&f, NYIR_ADD_I64, scaled, x);
    if (guarded == 1)
      f.data[f.len - 1].flags |= NYIR_INST_F_NO_OVERFLOW;
    nyr_opt_ret(&f, result);
    bool ok = nyr_opt_verify(&f, "strength-reduce/guard-before");
    int64_t before[2];
    const int64_t inputs[] = {4, 17};
    for (size_t j = 0; ok && j < 2; ++j)
      before[j] = eval_input(&f, inputs[j]);
    ok = ok && nyr_strength_reduce(&f) &&
         nyr_opt_verify(&f, "strength-reduce/guard-after");
    const nyr_inst_t *sum = find_def(&f, result);
    const nyr_inst_t *mul = sum ? find_def(&f, sum->a) : NULL;
    const nyr_inst_t *factor = mul && mul->op == NYIR_MUL_I64
                                   ? find_def(&f, mul->b)
                                   : NULL;
    ok = ok && !(factor && factor->op == NYIR_CONST_I64 && factor->imm == 5);
    for (size_t j = 0; ok && j < 2; ++j)
      ok = before[j] == eval_input(&f, inputs[j]);
    if (!ok) {
      fprintf(stderr, "[strength-reduce] guarded expression %d rewritten\n",
              guarded);
      nyr_dump(stderr, &f, "strength-reduce/guarded");
    }
    nyr_ir_func_free(&f);
    if (!ok)
      return false;
  }
  return true;
}

static bool test_distribute_single_use_shift(void) {
  static const int64_t inputs[] = {INT64_MIN, -9, -1, 0, 1, 23, INT64_MAX};
  nyr_func_t f;
  nyr_opt_begin(&f);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int c = nyr_opt_const(&f, 9);
  int plus = nyr_opt_binop(&f, NYIR_ADD_I64, x, c);
  int sh = nyr_opt_const(&f, 3);
  int result = nyr_opt_binop(&f, NYIR_SHL_I64, plus, sh);
  nyr_opt_ret(&f, result);
  bool ok = nyr_opt_verify(&f, "strength-reduce/distribute-before");
  int64_t expected[sizeof(inputs) / sizeof(inputs[0])];
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i)
    expected[i] = eval_input(&f, inputs[i]);
  ok = ok && nyr_strength_reduce(&f) &&
       nyr_opt_verify(&f, "strength-reduce/distribute-after");
  const nyr_inst_t *sum = find_def(&f, result);
  const nyr_inst_t *shifted_x = sum && sum->op == NYIR_ADD_I64
                                  ? find_def(&f, sum->a)
                                  : NULL;
  const nyr_inst_t *offset = sum ? find_def(&f, sum->b) : NULL;
  ok = ok && shifted_x && shifted_x->op == NYIR_SHL_I64 &&
       shifted_x->a == x && offset && offset->op == NYIR_CONST_I64 &&
       offset->imm == 72;
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i)
    ok = expected[i] == eval_input(&f, inputs[i]);
  if (!ok) {
    fprintf(stderr, "[strength-reduce] shift distribution failed\n");
    nyr_dump(stderr, &f, "strength-reduce/distribute");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_signed_power_of_two_division_without_nonnegative_proof(void) {
  static const int64_t inputs[] = {INT64_MIN, -17, -3, -1,       0,
                                   1,         3,   17, INT64_MAX};
  nyr_func_t f;
  nyr_opt_begin(&f);
  int dividend =
      nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                   .dst = -1,
                                   .a = -1,
                                   .b = -1,
                                   .c = -1,
                                   .d = -1,
                                   .e = -1,
                                   .f = -1,
                                   .imm = 0,
                                   .scalar_class = NYIR_SCALAR_I64_RAW});
  int two = nyr_opt_const(&f, 2);
  int quotient = nyr_opt_binop(&f, NYIR_DIV_I64, dividend, two);
  nyr_opt_ret(&f, quotient);
  bool ok = nyr_opt_verify(&f, "strength-reduce/signed-div-before");
  int64_t before[sizeof(inputs) / sizeof(inputs[0])];
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i)
    before[i] = eval_input(&f, inputs[i]);
  ok = ok && nyr_strength_reduce(&f) &&
       nyr_opt_verify(&f, "strength-reduce/signed-div-after");
  size_t div_count = 0;
  size_t sar_count = 0;
  size_t and_count = 0;
  size_t add_count = 0;
  for (size_t i = 0; ok && i < f.len; ++i)
    switch (f.data[i].op) {
    case NYIR_DIV_I64:
      ++div_count;
      break;
    case NYIR_CONST_I64:
      break;
    case NYIR_SAR_I64:
      ++sar_count;
      break;
    case NYIR_AND_I64:
      ++and_count;
      break;
    case NYIR_ADD_I64:
      ++add_count;
      break;
    default:
      break;
    }
  ok = ok && div_count == 0 && sar_count == 2 && and_count == 1 &&
       add_count == 1;
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i)
    ok = before[i] == eval_input(&f, inputs[i]);
  if (!ok) {
    fprintf(stderr, "[strength-reduce] signed power-of-two division rewrite "
                    "must preserve truncation toward zero\n");
    nyr_dump(stderr, &f, "strength-reduce/signed-div");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_power_of_two_rewrite_preserves_dividend(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int dividend = nyr_opt_const(&f, 12);
  int divisor = nyr_opt_const(&f, 8);
  int quotient = nyr_opt_binop(&f, NYIR_DIV_I64, dividend, divisor);
  int remainder = nyr_opt_binop(&f, NYIR_MOD_I64, dividend, divisor);
  int result = nyr_opt_binop(&f, NYIR_ADD_I64, quotient, remainder);
  nyr_opt_ret(&f, result);

  int64_t before = eval_input(&f, 0);
  bool ok = nyr_opt_verify(&f, "strength-reduce/power-two-before") &&
            nyr_strength_reduce(&f) &&
            nyr_opt_verify(&f, "strength-reduce/power-two-after");
  const nyr_inst_t *quotient_def = find_def(&f, quotient);
  const nyr_inst_t *remainder_def = find_def(&f, remainder);
  ok = ok && quotient_def && quotient_def->op == NYIR_SAR_I64 &&
       quotient_def->a == dividend && remainder_def &&
       remainder_def->op == NYIR_AND_I64 && remainder_def->a == dividend &&
       eval_input(&f, 0) == before;
  if (!ok) {
    fprintf(stderr,
            "[strength-reduce] power-of-two rewrite lost its dividend\n");
    nyr_dump(stderr, &f, "strength-reduce/power-two-operands");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_in_place_rewrite_reanalyzes_following_ops(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int dividend = nyr_opt_const(&f, 9);
  int divisor = nyr_opt_const(&f, 1);
  int two = nyr_opt_const(&f, 2);
  int quotient = f.next_value;
  int emitted = nyr_ir_emit(
      &f, (nyr_inst_t){.op = NYIR_INLINE_ASM,
                       .dst = quotient,
                       .a = dividend,
                       .b = divisor,
                       .c = -1,
                       .d = -1,
                       .e = -1,
                       .f = -1,
                       .imm = -21,
                       .symbol = nyr_func_own_symbol_copy(&f, "unsigned-div"),
                       .effects = NYIR_EFFECT_NONE});
  if (emitted != quotient) {
    nyr_ir_func_free(&f);
    return false;
  }
  f.next_value = quotient + 1;
  int result = nyr_opt_binop(&f, NYIR_MUL_I64, quotient, two);
  nyr_opt_ret(&f, result);

  bool ok = nyr_strength_reduce(&f) &&
            nyr_opt_verify(&f, "strength-reduce/in-place-rerun");
  const nyr_inst_t *result_def = find_def(&f, result);
  ok = ok && result_def && result_def->op == NYIR_SHL_I64 &&
       eval_input(&f, 0) == 18;
  if (!ok) {
    fprintf(stderr,
            "[strength-reduce] in-place div-by-one rewrite did not trigger "
            "a fresh value analysis\n");
    nyr_dump(stderr, &f, "strength-reduce/in-place-rerun");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_clamped_signed_division(void) {
  const int64_t inputs[] = {INT64_MIN, -17, -8, -7, -1, 0, 7, 8, INT64_MAX};
  for (int live_predicate = 0; live_predicate <= 1; ++live_predicate) {
    nyr_func_t f;
    nyr_opt_begin(&f);
    int input = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
    int zero = nyr_opt_const(&f, 0);
    int eight = nyr_opt_const(&f, 8);
    int quotient = nyr_opt_binop(&f, NYIR_DIV_I64, input, eight);
    int negative = nyr_opt_cmp(&f, quotient, zero, NYIR_CMP_LT);
    int result =
        nyr_opt_emit_abc(&f, NYIR_SELECT_I64, negative, zero, quotient);
    if (live_predicate)
      result = nyr_opt_binop(&f, NYIR_ADD_I64, result, negative);
    nyr_opt_ret(&f, result);

    bool ok = nyr_strength_reduce(&f) &&
              nyr_opt_verify(&f, "strength-reduce/clamped-div");
    for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i) {
      int64_t q = inputs[i] / 8;
      int64_t expected = (q < 0 ? 0 : q) + (live_predicate && q < 0);
      int64_t actual = eval_input(&f, inputs[i]);
      if (actual != expected) {
        fprintf(stderr, "[clamped-div] x=%lld predicate=%d: %lld != %lld\n",
                (long long)inputs[i], live_predicate, (long long)actual,
                (long long)expected);
        ok = false;
      }
    }
    nyr_ir_func_free(&f);
    if (!ok)
      return false;
  }
  return true;
}

/*
 * Compare the new recurrence with the original for both signs of the
 * induction step. A dividend that crosses zero must retain signed semantics.
 */
static bool test_affine_remainder(void) {
  for (int mode = 0; mode < 3; ++mode) {
    nyr_func_t f;
    nyr_opt_begin(&f);
    int64_t start = mode == 1 ? 17 : 0;
    int64_t limit = mode == 1 ? 0 : 17;
    int init = nyr_opt_const(&f, start), end = nyr_opt_const(&f, limit);
    int step = nyr_opt_const(&f, mode == 1 ? -1 : 1);
    int zero = nyr_opt_const(&f, 0), mul = nyr_opt_const(&f, 7);
    int bias = nyr_opt_const(&f, mode == 2 ? -13 : 3);
    int divisor = nyr_opt_const(&f, 96);
    nyr_opt_br(&f, 10);
    nyr_opt_label(&f, 10);
    size_t iv_at = f.len;
    int iv = f.next_value;
    nyr_opt_phi(&f, -1, init, 11, init);
    size_t acc_at = f.len;
    int acc = f.next_value;
    nyr_opt_phi(&f, -1, zero, 11, zero);
    int condition = nyr_opt_cmp(&f, iv, end, mode == 1 ? NYIR_CMP_GT : NYIR_CMP_LT);
    nyr_opt_br_if(&f, condition, 11);
    nyr_opt_label(&f, 12);
    nyr_opt_ret(&f, acc);
    nyr_opt_label(&f, 11);
    int product = nyr_opt_binop(&f, NYIR_MUL_I64, iv, mul);
    int dividend = nyr_opt_binop(&f, NYIR_ADD_I64, product, bias);
    int remainder = nyr_opt_binop(&f, NYIR_MOD_I64, dividend, divisor);
    int sum = nyr_opt_binop(&f, NYIR_ADD_I64, acc, remainder);
    int next = nyr_opt_binop(&f, NYIR_ADD_I64, iv, step);
    nyr_opt_br(&f, 10);
    f.data[iv_at].phi_incoming[1].value = next;
    f.data[acc_at].phi_incoming[1].value = sum;
    bool ok = nyr_opt_verify(&f, "affine-remainder/before");
    int64_t expected = eval_input(&f, 0);
    ok = ok && nyr_strength_reduce(&f) &&
         nyr_opt_verify(&f, "affine-remainder/after") &&
         eval_input(&f, 0) == expected;
    size_t phis = 0;
    for (size_t i = 0; i < f.len; ++i)
      phis += f.data[i].op == NYIR_PHI;
    ok = ok && phis == (mode == 2 ? 2u : 3u);
    if (!ok)
      nyr_dump(stderr, &f, "affine-remainder");
    nyr_ir_func_free(&f);
    if (!ok)
      return false;
  }
  return true;
}

/*
 * A check on the base must not block promotion of a constant field.
 * Retain the dynamic check and the original stores for a variable-index read.
 */
static bool test_checked_stack_field(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  f.untagged_values = true;
  f.param_count = 1;
  f.param_types = malloc(sizeof(*f.param_types));
  if (!f.param_types)
    return false;
  f.param_types[0] = NYIR_PARAM_I64;
  int base = nyr_opt_emit_imm(&f, NYIR_ALLOCA, 16);
  int eight = nyr_opt_const(&f, 8);
  int second = nyr_opt_binop(&f, NYIR_ADD_I64, base, eight);
  int seven = nyr_opt_const(&f, 7), nine = nyr_opt_const(&f, 9);
  nyr_opt_emit_abc(&f, NYIR_STORE_I64, base, -1, seven);
  nyr_opt_emit_abc(&f, NYIR_STORE_I64, second, -1, nine);
  int index = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  nyr_inst_t check = nyr_opt_inst(NYIR_BOUNDS_CHECK);
  check.a = base;
  check.b = index;
  check.imm = 16;
  nyr_ir_emit(&f, check);
  int addr = nyr_opt_binop(&f, NYIR_ADD_I64, base, index);
  int dynamic = nyr_opt_emit_abc(&f, NYIR_LOAD_I64, addr, -1, -1);
  int fixed = nyr_opt_emit_abc(&f, NYIR_LOAD_I64, second, -1, -1);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, fixed, dynamic));
  bool ok = nyr_opt_verify(&f, "checked-stack/before") &&
            eval_input(&f, 0) == 16 && eval_input(&f, 8) == 18 &&
            nyr_sroa_scalar(&f) &&
            nyr_opt_verify(&f, "checked-stack/after") &&
            eval_input(&f, 0) == 16 && eval_input(&f, 8) == 18;
  const nyr_inst_t *promoted = find_def(&f, fixed);
  const nyr_inst_t *indexed = find_def(&f, dynamic);
  size_t checks = 0;
  for (size_t i = 0; i < f.len; ++i)
    checks += f.data[i].op == NYIR_BOUNDS_CHECK;
  ok = ok && promoted && promoted->op != NYIR_LOAD_I64 && indexed &&
       indexed->op == NYIR_LOAD_I64 && checks == 1;
  if (!ok)
    nyr_dump(stderr, &f, "checked-stack");
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * Signed remainder and its dividend agree modulo the low power-of-two
 * factor even for negative values. A full-width use must block projection.
 */
static bool test_lowbit_remainder(void) {
  const int64_t inputs[] = {INT64_MIN, INT64_MIN+1, -999, -13, -1, 0, 1, 13, INT64_MAX};
  for (int kind=0; kind<3; ++kind) {
    nyr_func_t f; nyr_opt_begin(&f);
    int x=nyr_opt_emit_imm(&f,NYIR_LOAD_LOCAL,0);
    int d=nyr_opt_const(&f,kind==2 ? 13 : 12);
    int rem=nyr_opt_binop(&f,NYIR_MOD_I64,x,d);
    int mask=nyr_opt_const(&f,3);
    int val=nyr_opt_binop(&f,NYIR_AND_I64,rem,mask);
    if (kind==1) val=nyr_opt_binop(&f,NYIR_ADD_I64,val,rem);
    nyr_opt_ret(&f,val);
    bool ok=nyr_opt_verify(&f,"lowbit/before");
    int64_t before[sizeof(inputs)/sizeof(inputs[0])];
    for (size_t j=0;ok && j<sizeof(inputs)/sizeof(inputs[0]);++j) before[j]=eval_input(&f,inputs[j]);
    ok=ok && nyr_strength_reduce(&f) && nyr_opt_verify(&f,"lowbit/after");
    const nyr_inst_t *r=find_def(&f,rem);
    ok=ok && r && (kind==0 ? r->op==NYIR_AND_I64 : r->op==NYIR_MOD_I64);
    for (size_t j=0;ok && j<sizeof(inputs)/sizeof(inputs[0]);++j) ok=eval_input(&f,inputs[j])==before[j];
    if (!ok) nyr_dump(stderr,&f,"lowbit/failed");
    nyr_ir_func_free(&f);
    if (!ok) return false;
  }
  return true;
}

/*
 * Reduce constants only in the demanded residue ring. A full-width use
 * of the product must prevent changing the multiplier.
 */
static bool test_lowbit_constants(void) {
  const int64_t inputs[] = {INT64_MIN, INT64_MIN+1, -999, -1, 0, 1, 999, INT64_MAX};
  for (int live = 0; live < 2; ++live) {
    nyr_func_t f;
    nyr_opt_begin(&f);
    int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
    int product = nyr_opt_binop(&f, NYIR_MUL_I64, x, nyr_opt_const(&f, 13));
    int sum = nyr_opt_binop(&f, NYIR_ADD_I64, product, nyr_opt_const(&f, 29));
    int rem = nyr_opt_binop(&f, NYIR_MOD_I64, sum, nyr_opt_const(&f, 12));
    int result = nyr_opt_binop(&f, NYIR_AND_I64, rem, nyr_opt_const(&f, 3));
    if (live) result = nyr_opt_binop(&f, NYIR_ADD_I64, result, product);
    nyr_opt_ret(&f, result);
    int64_t expect[sizeof(inputs)/sizeof(*inputs)];
    bool ok = nyr_opt_verify(&f, "lowbit-constants/before");
    for (size_t j = 0; ok && j < sizeof(inputs)/sizeof(*inputs); ++j)
      expect[j] = eval_input(&f, inputs[j]);
    ok = ok && nyr_strength_reduce(&f) && nyr_opt_verify(&f, "lowbit-constants/after");
    const nyr_inst_t *p = find_def(&f, product);
    ok = ok && p && p->op == (live || getenv("NYTRIX_NO_LOWBIT_CONSTANTS")
                             ? NYIR_MUL_I64 : NYIR_COPY);
    for (size_t j = 0; ok && j < sizeof(inputs)/sizeof(*inputs); ++j)
      ok = eval_input(&f, inputs[j]) == expect[j];
    if (!ok) nyr_dump(stderr, &f, "lowbit-constants/failed");
    nyr_ir_func_free(&f);
    if (!ok) return false;
  }
  return true;
}

/*
 * Both orders, runtime divisors and signed extremes. Keep the second
 * operation when control flow can bypass the first.
 */
static bool test_shared_divrem(void) {
  const int64_t xs[] = {INT64_MIN, INT64_MIN + 1, -999, -13, -1, 0, 1, 13, INT64_MAX};
  const int64_t ds[] = {-13, -1, 1, 3, 13, INT64_MAX, INT64_MIN};
  for (int order = 0; order < 2; ++order) {
    for (int variable = 0; variable < 2; ++variable) {
      nyr_func_t f; nyr_opt_begin(&f);
      int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
      int d = variable ? nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 1) : nyr_opt_const(&f, 13);
      int a = nyr_opt_binop(&f, order ? NYIR_MOD_I64 : NYIR_DIV_I64, x, d);
      int b = nyr_opt_binop(&f, order ? NYIR_DIV_I64 : NYIR_MOD_I64, x, d);
      nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_XOR_I64, a, b));
      bool ok = nyr_opt_verify(&f, "divrem/before") && nyr_strength_reduce(&f) &&
                nyr_opt_verify(&f, "divrem/after");
      size_t divs = 0, mods = 0;
      for (size_t k = 0; k < f.len; ++k) {
        divs += f.data[k].op == NYIR_DIV_I64;
        mods += f.data[k].op == NYIR_MOD_I64;
      }
      ok = ok && divs <= 1 && mods == 0;
      for (size_t i = 0; ok && i < sizeof(xs)/sizeof(*xs); ++i)
        for (size_t j = 0; ok && j < sizeof(ds)/sizeof(*ds); ++j) {
          int64_t y = variable ? ds[j] : 13;
          if (xs[i] == INT64_MIN && y == -1) continue;
          int64_t slots[2] = {xs[i], y}, got = 0;
          ok = nyr_opt_eval_locals(&f, "divrem/after", slots, 2, &got) &&
               got == ((xs[i] / y) ^ (xs[i] % y));
        }
      if (!ok) nyr_dump(stderr, &f, "divrem/failed");
      nyr_ir_func_free(&f);
      if (!ok) return false;
    }
  }
  return true;
}

static bool test_dominated_divrem(bool bypass) {
  nyr_func_t f; nyr_opt_begin(&f); nyr_opt_label(&f, 1);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int d = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 1);
  int choose = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 2);
  int z = nyr_opt_const(&f, 0);
  if (bypass) { nyr_opt_br_if(&f, choose, 2); nyr_opt_br(&f, 3); nyr_opt_label(&f, 2); }
  int q = nyr_opt_binop(&f, NYIR_DIV_I64, x, d);
  if (bypass) {
    nyr_opt_br(&f, 4); nyr_opt_label(&f, 3); nyr_opt_br(&f, 4); nyr_opt_label(&f, 4);
    int merged = f.next_value; nyr_opt_phi(&f, 2, q, 3, z); q = merged;
  } else {
    nyr_opt_br_if(&f, choose, 4); nyr_opt_br(&f, 3); nyr_opt_label(&f, 3);
    nyr_opt_ret(&f, q); nyr_opt_label(&f, 4);
  }
  int r = nyr_opt_binop(&f, NYIR_MOD_I64, x, d);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_XOR_I64, q, r));
  bool ok = nyr_opt_verify(&f,"dom-divrem-before") && nyr_strength_reduce(&f) &&
            nyr_opt_verify(&f,"dom-divrem-after");
  size_t mods = 0;
  for (size_t j=0;j<f.len;++j) mods += f.data[j].op==NYIR_MOD_I64;
  ok = ok && mods == (size_t)bypass;
  const int64_t xs[] = {INT64_MIN,-57,-1,0,1,57,INT64_MAX};
  for (size_t j=0;ok && j<sizeof(xs)/sizeof(*xs);++j)
    for (int d0=-9;ok && d0<=9;++d0) {
      if (!d0 || (xs[j]==INT64_MIN && d0==-1)) continue;
      for (int take=0;ok && take<2;++take) {
        int64_t slots[]={xs[j],d0,take}, got=0;
        int64_t want = bypass ? ((take ? xs[j]/d0 : 0) ^ (xs[j]%d0)) :
          (take ? (xs[j]/d0)^(xs[j]%d0) : xs[j]/d0);
        ok = nyr_opt_eval_locals(&f,"dom-divrem",slots,3,&got) && got==want;
      }
    }
  if (!ok) nyr_dump(stderr,&f,"dom-divrem");
  nyr_ir_func_free(&f);return ok;
}

extern bool nyr_addr_reassoc(nyr_func_t *f);
static bool test_nested_address_offsets(void) {
  nyr_func_t f; nyr_opt_begin(&f);
  int base = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 1);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int sh = nyr_opt_const(&f, 3), result = nyr_opt_const(&f, 0);
  for (int k = 1; k <= 3; ++k) {
    int plus = nyr_opt_binop(&f, NYIR_ADD_I64, x, nyr_opt_const(&f, k * 3));
    int sub = nyr_opt_binop(&f, NYIR_SUB_I64, plus, nyr_opt_const(&f, k));
    int cp = nyr_opt_emit_abc(&f, NYIR_COPY, sub, -1, -1);
    int addr = nyr_opt_binop(&f, NYIR_ADD_I64, base,
                     nyr_opt_binop(&f, NYIR_SHL_I64, cp, sh));
    result = nyr_opt_binop(&f, NYIR_XOR_I64, result, addr);
  }
  nyr_opt_ret(&f, result);
  const int64_t inputs[] = {INT64_MIN, -99, 0, 7, INT64_MAX};
  int64_t expected[5];
  bool ok = nyr_opt_verify(&f, "nested-addr/before");
  for (size_t k = 0; ok && k < 5; ++k) {
    int64_t slots[2] = {inputs[k], INT64_MAX};
    ok = nyr_opt_eval_locals(&f, "nested-addr/before", slots, 2, &expected[k]);
  }
  ok = ok && nyr_addr_reassoc(&f) && nyr_dce(&f) && nyr_opt_verify(&f, "nested-addr/after");
  size_t shifts = 0;
  for (size_t k = 0; k < f.len; ++k) shifts += f.data[k].op == NYIR_SHL_I64;
  ok = ok && shifts == 1;
  for (size_t k = 0; ok && k < 5; ++k) {
    int64_t slots[2] = {inputs[k], INT64_MAX}, got = 0;
    ok = nyr_opt_eval_locals(&f, "nested-addr/after", slots, 2, &got) && got == expected[k];
  }
  if (!ok) nyr_dump(stderr, &f, "nested-addr/failed");
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * Odd nonzero remainder folding needs a live range-fact snapshot.
 * Signed inputs cannot use the shifted divisibility identity blindly.
 */
static bool test_odd_residue_facts(void) {
  for (int masked = 0; masked < 2; ++masked) {
    nyr_func_t f; nyr_opt_begin(&f);
    int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
    if (masked) x = nyr_opt_binop(&f, NYIR_AND_I64, x, nyr_opt_const(&f, 255));
    int rem = nyr_opt_binop(&f, NYIR_MOD_I64, x, nyr_opt_const(&f, 13));
    nyr_opt_ret(&f, nyr_opt_cmp(&f, rem, nyr_opt_const(&f, 3), NYIR_CMP_EQ));
    bool ok = nyr_opt_verify(&f, "residue/before") && nyr_peephole(&f) &&
              nyr_opt_verify(&f, "residue/after");
    for (int64_t n = -256; ok && n <= 256; ++n)
      ok = eval_input(&f, n) == (((masked ? n & 255 : n) % 13) == 3);
    if (!ok) nyr_dump(stderr, &f, "residue/failed");
    nyr_ir_func_free(&f);
    if (!ok) return false;
  }
  return true;
}

/*
 * Both fixed and exactly bounded two-field dynamic accesses become SSA.
 */
static bool test_full_private_scalarization(int dynamic) {
  nyr_func_t f; nyr_opt_begin(&f); nyr_opt_label(&f,1);
  f.param_count = 1;
  f.param_types = malloc(sizeof(*f.param_types));
  if (!f.param_types) { nyr_ir_func_free(&f); return false; }
  f.param_types[0] = NYIR_PARAM_I64;
  nyr_inst_t al=nyr_opt_inst(NYIR_ALLOCA); al.imm=16; al.scalar_class=NYIR_SCALAR_POINTER;
  int root=nyr_ir_emit(&f,al);
  int input=nyr_opt_emit_imm(&f,NYIR_LOAD_LOCAL,0);
  int eight=nyr_opt_const(&f,8);
  int addr=nyr_opt_binop(&f,NYIR_ADD_I64,root,eight);
  nyr_inst_t st=nyr_opt_inst(NYIR_STORE_I64);st.scalar_class=NYIR_SCALAR_I64_RAW;
  st.a=root;st.c=input;nyr_ir_emit(&f,st);
  st.a=addr;st.c=nyr_opt_const(&f,19);nyr_ir_emit(&f,st);
  nyr_inst_t ld=nyr_opt_inst(NYIR_LOAD_I64);ld.scalar_class=NYIR_SCALAR_I64_RAW;
  ld.a=root;int a=nyr_ir_emit(&f,ld);
  ld.a=dynamic?nyr_opt_binop(&f,NYIR_ADD_I64,root,
                  nyr_opt_binop(&f,NYIR_AND_I64,input,eight)):addr;
  if (dynamic==3) ld.flags = NYIR_INST_F_MEM_VOLATILE;
  int b=nyr_ir_emit(&f,ld);
  if (dynamic==2) {
    st.a=ld.a;st.c=nyr_opt_const(&f,37);nyr_ir_emit(&f,st);
    ld.a=root; int lo=nyr_ir_emit(&f,ld);
    ld.a=addr; int hi=nyr_ir_emit(&f,ld);
    b=nyr_opt_binop(&f,NYIR_ADD_I64,b,nyr_opt_binop(&f,NYIR_SUB_I64,lo,hi));
  }
  nyr_opt_ret(&f,nyr_opt_binop(&f,NYIR_ADD_I64,a,b));
  bool ok=nyr_opt_verify(&f,"private-scalar-before");
  long long ref[16];for(int j=0;j<16;++j)ref[j]=eval_input(&f,j);
  ok=ok && nyr_sroa_scalar(&f) && nyr_opt_verify(&f,"private-scalar-after");
  size_t stores=0,loads=0;
  for(size_t j=0;j<f.len;++j){stores+=f.data[j].op==NYIR_STORE_I64;loads+=f.data[j].op==NYIR_LOAD_I64;}
  ok=ok && (dynamic==3 ? stores>0 && loads>0 : stores==0 && loads==0);
  for(int j=0;ok&&j<16;++j)ok=eval_input(&f,j)==ref[j];
  if(!ok)nyr_dump(stderr,&f,"private-scalar");
  nyr_ir_func_free(&f);return ok;
}

int main(void) {
  for (int mode=0;mode<4;++mode) if (!test_full_private_scalarization(mode)) return 1;
  if (!test_odd_residue_facts() ||
      !test_nested_address_offsets() ||
      !test_shared_divrem() ||
      !test_dominated_divrem(false) || !test_dominated_divrem(true) ||
      !test_lowbit_constants() ||
      !test_lowbit_remainder() ||
      !test_checked_stack_field() ||
      !test_affine_remainder() ||
      !test_wraparound_reassociation() ||
      !test_multisite_scaled_add() ||
      !test_multisite_scaled_sub() ||
      !test_scaled_add_iteration_budget() ||
      !test_multisite_shift_distribution() ||
      !test_scaled_add_extension(2, true, true, false, INT64_MIN, NULL,
                                 false, false) ||
      !test_scaled_add_extension(4, true, false, true, INT64_MAX, NULL,
                                 false, false) ||
      !test_scaled_add_extension(8, true, false, false, -9, "0",
                                 false, false) ||
      !test_scaled_add_extension(2, false, false, true, INT64_MAX, NULL,
                                 false, false) ||
      !test_scaled_add_extension(2, false, false, false, 5, "1",
                                 false, false) ||
      !test_scaled_add_extension(4, true, false, false, 17, "1",
                                 false, false) ||
      !test_scaled_add_extension(8, true, true, false, 31, NULL,
                                 true, false) ||
      !test_scaled_add_extension(8, true, false, false, 31, NULL,
                                 false, true) ||
      !test_scaled_add_guarded_metadata() ||
      !test_distribute_single_use_shift() ||
      !test_shared_intermediate_is_not_rewritten() ||
      !test_signed_power_of_two_division_without_nonnegative_proof() ||
      !test_power_of_two_rewrite_preserves_dividend() ||
      !test_in_place_rewrite_reanalyzes_following_ops() ||
      !test_clamped_signed_division())
    return 1;
  puts("[strength-reduce] wrapping reassociation, use checks, and signed "
       "division semantics ok");
  return 0;
}
