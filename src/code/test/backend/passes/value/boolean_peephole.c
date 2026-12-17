/*
 * Canonical tagged boolean wrappers around comparisons should reduce to the
 * underlying predicate without changing its zero/one semantics.
 */
#include "opt.h"
#include <stdint.h>

static int64_t bool_cell_left = 8;
static int64_t bool_cell_right = 5;

static int count_op(const nyr_func_t *f, nyr_op_t op) {
  int count = 0;
  for (size_t i = 0; i < f->len; ++i)
    count += f->data[i].op == op;
  return count;
}

static bool test_subtract_constants(void) {
  const int64_t inputs[] = {INT64_MIN, -1, 0, 1, INT64_MAX};
  nyr_func_t f;
  nyr_opt_begin(&f);
  int address = nyr_opt_const(&f, (int64_t)(intptr_t)&bool_cell_left);
  int input = nyr_opt_emit_abc(&f, NYIR_LOAD_I64, address, -1, -1);
  int first = nyr_opt_const(&f, INT64_MAX);
  int second = nyr_opt_const(&f, 7);
  int intermediate = nyr_opt_binop(&f, NYIR_SUB_I64, input, first);
  int result = nyr_opt_binop(&f, NYIR_SUB_I64, intermediate, second);
  nyr_opt_ret(&f, result);
  bool ok = nyr_opt_verify(&f, "subtract-before") && nyr_peephole(&f) &&
            nyr_opt_verify(&f, "subtract-after");
  const nyr_inst_t *def = NULL;
  for (size_t i = 0; i < f.len; ++i)
    if (f.data[i].dst == result) def = &f.data[i];
  ok = ok && def && def->op == NYIR_ADD_I64 && def->a == input;
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i) {
    bool_cell_left = inputs[i];
    int64_t expected = (int64_t)((uint64_t)inputs[i] - (uint64_t)INT64_MAX - 7);
    ok = nyr_opt_eval(&f, "subtract-after") == expected;
  }
  bool_cell_left = 8;
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_mask_boolean(void) {
  const int64_t inputs[] = {INT64_MIN, -9, -2, -1, 0, 1, 2, 9, INT64_MAX};
  const int64_t constants[] = {-1, 0, 1, 2};
  bool ok = true;
  for (unsigned side = 0; side < 2; ++side) {
    for (unsigned neq = 0; neq < 2; ++neq) {
      for (size_t c = 0; c < sizeof(constants) / sizeof(constants[0]); ++c) {
        nyr_func_t f;
        nyr_opt_begin(&f);
        int address = nyr_opt_const(&f, (int64_t)(intptr_t)&bool_cell_left);
        int input = nyr_opt_emit_abc(&f, NYIR_LOAD_I64, address, -1, -1);
        int one = nyr_opt_const(&f, 1);
        int mask = nyr_opt_binop(&f, NYIR_AND_I64,
                                side ? one : input, side ? input : one);
        int copy = nyr_opt_emit_abc(&f, NYIR_COPY, mask, -1, -1);
        int constant = nyr_opt_const(&f, constants[c]);
        int result = nyr_opt_cmp(&f, copy, constant,
                                 neq ? NYIR_CMP_NE : NYIR_CMP_EQ);
        nyr_opt_ret(&f, result);
        ok = nyr_opt_verify(&f, "mask-boolean-before") &&
             nyr_peephole(&f) && nyr_opt_verify(&f, "mask-boolean-after");
        if ((neq && constants[c] == 0) || (!neq && constants[c] == 1))
          ok = ok && count_op(&f, NYIR_CMP_I64) == 0;
        for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i) {
          bool_cell_left = inputs[i];
          int64_t expected = neq ? ((inputs[i] & 1) != constants[c])
                                 : ((inputs[i] & 1) == constants[c]);
          ok = nyr_opt_eval(&f, "mask-boolean-after") == expected;
        }
        if (!ok)
          nyr_dump(stderr, &f, "mask-boolean-failed");
        nyr_ir_func_free(&f);
        if (!ok) {
          bool_cell_left = 8;
          return false;
        }
      }
    }
  }
  bool_cell_left = 8;
  return true;
}

static bool test_mod_parity(void) {
  const char *name = "mod-parity-compare-peephole";
  nyr_func_t f;
  nyr_opt_begin(&f);
  int address = nyr_opt_const(&f, (int64_t)(intptr_t)&bool_cell_left);
  int dividend = nyr_opt_emit_abc(&f, NYIR_LOAD_I64, address, -1, -1);
  int two = nyr_opt_const(&f, 2);
  int zero = nyr_opt_const(&f, 0);
  int remainder =
      nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_MOD_I64,
                                   .dst = -1,
                                   .a = dividend,
                                   .b = two,
                                   .c = -1,
                                   .d = -1,
                                   .e = -1,
                                   .f = -1,
                                   .effects = NYIR_EFFECT_MAY_TRAP});
  for (size_t i = 0; i < f.len; ++i) {
    if (f.data[i].dst != remainder)
      continue;
    f.data[i].alias_class = 81;
    f.data[i].range =
        (nyr_range_t){.has_min = true, .has_max = true, .min = -1, .max = 1};
  }
  int copied = nyr_opt_emit_abc(&f, NYIR_COPY, remainder, -1, -1);
  int odd = nyr_opt_cmp(&f, copied, zero, NYIR_CMP_NE);
  nyr_opt_ret(&f, odd);
  if (!nyr_opt_verify(&f, name)) {
    nyr_ir_func_free(&f);
    return false;
  }

  const int64_t values[] = {INT64_MIN, -9, -2, -1, 0, 1, 2, 9, INT64_MAX};
  bool ok = true;
  for (size_t i = 0; i < sizeof(values) / sizeof(values[0]); ++i) {
    bool_cell_left = values[i];
    int64_t before = nyr_opt_eval(&f, name);
    if (before != (values[i] % 2 != 0) || !nyr_peephole(&f) ||
        !nyr_opt_verify(&f, name) || count_op(&f, NYIR_MOD_I64) != 0 ||
        count_op(&f, NYIR_AND_I64) != 1 || nyr_opt_eval(&f, name) != before) {
      fprintf(stderr, "[%s] parity rewrite failed for %lld\n", name,
              (long long)values[i]);
      nyr_dump(stderr, &f, name);
      ok = false;
      break;
    }
    for (size_t k = 0; k < f.len; ++k) {
      const nyr_inst_t *in = &f.data[k];
      if (in->dst == remainder && in->op == NYIR_AND_I64)
        ok = in->alias_class == 0 && !in->range.has_min && !in->range.has_max;
    }
    if (!ok) {
      fprintf(stderr, "[%s] parity rewrite retained stale derived facts\n",
              name);
      nyr_ir_func_free(&f);
      bool_cell_left = 8;
      return false;
    }
  }
  nyr_ir_func_free(&f);
  bool_cell_left = 8;
  return ok;
}

static bool test_rotate_clears_alias(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int input = nyr_opt_const(&f, INT64_C(0x12345678));
  int right_count = nyr_opt_const(&f, 7);
  int left_count = nyr_opt_const(&f, 25);
  int shr = nyr_opt_binop(&f, NYIR_SAR_I64, input, right_count);
  int shl = nyr_opt_binop(&f, NYIR_SHL_I64, input, left_count);
  int joined = nyr_opt_binop(&f, NYIR_OR_I64, shr, shl);
  int mask = nyr_opt_const(&f, INT64_C(0xffffffff));
  int result = nyr_opt_binop(&f, NYIR_AND_I64, joined, mask);
  nyr_opt_ret(&f, result);
  size_t result_inst = f.len - 2;
  f.data[result_inst].alias_class = 55;
  f.data[result_inst].range = (nyr_range_t){
      .has_min = true, .has_max = true, .min = 0, .max = INT64_C(0xffffffff)};
  int64_t before = nyr_opt_eval(&f, "rotate-alias-before");
  bool ok = nyr_opt_verify(&f, "rotate-alias-before") && nyr_peephole(&f) &&
            nyr_opt_verify(&f, "rotate-alias-after") &&
            nyr_opt_eval(&f, "rotate-alias-after") == before;
  bool saw_result = false;
  for (size_t i = 0; ok && i < f.len; ++i) {
    const nyr_inst_t *in = &f.data[i];
    if (in->dst != result)
      continue;
    saw_result = true;
    ok = in->op == NYIR_ROR32_I64 && in->alias_class == 0 &&
         !in->range.has_min && !in->range.has_max;
  }
  ok = ok && saw_result;
  if (!ok)
    nyr_dump(stderr, &f, "rotate-alias-after");
  nyr_ir_func_free(&f);
  if (ok)
    puts("[peephole] rotate rewrite clears stale range and alias facts");
  return ok;
}

/*
 * Several matching multiplications, including one consuming the result of
 * another, must retain their original execution and definition order.
 */
static bool test_multiple_masked_multiplications(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int address = nyr_opt_const(&f, (int64_t)(intptr_t)&bool_cell_left);
  int x = nyr_opt_emit_abc(&f, NYIR_LOAD_I64, address, -1, -1);
  int boundary = nyr_opt_const(&f, 5);
  int a = nyr_opt_cmp(&f, x, boundary, NYIR_CMP_LT);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int b = nyr_opt_cmp(&f, x, boundary, NYIR_CMP_GT);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int u = nyr_opt_binop(&f, NYIR_MUL_I64, a, x);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int v = nyr_opt_binop(&f, NYIR_MUL_I64, x, b);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int w = nyr_opt_binop(&f, NYIR_MUL_I64, b, u);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int total = nyr_opt_binop(&f, NYIR_ADD_I64, u, v);
  int result = nyr_opt_binop(&f, NYIR_ADD_I64, total, w);
  nyr_opt_ret(&f, result);
  bool ok = nyr_opt_verify(&f, "multi-mask-before") && nyr_peephole(&f) &&
            nyr_opt_verify(&f, "multi-mask-after") &&
            count_op(&f, NYIR_MUL_I64) == 0;
  const int64_t inputs[] = {-8, 5, 8};
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(inputs[0]); ++i) {
    bool_cell_left = inputs[i];
    ok = nyr_opt_eval(&f, "multi-mask-after") ==
         (inputs[i] == 5 ? 0 : inputs[i]);
  }
  if (!ok) nyr_dump(stderr, &f, "multi-mask-after");
  bool_cell_left = 8;
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  const char *name = "boolean-compare-peephole";
  nyr_func_t f;
  nyr_opt_begin(&f);
  int left_address = nyr_opt_const(&f, (int64_t)(intptr_t)&bool_cell_left);
  int right_address = nyr_opt_const(&f, (int64_t)(intptr_t)&bool_cell_right);
  int left = nyr_opt_emit_abc(&f, NYIR_LOAD_I64, left_address, -1, -1);
  int right = nyr_opt_emit_abc(&f, NYIR_LOAD_I64, right_address, -1, -1);
  int zero = nyr_opt_const(&f, 0);
  int one = nyr_opt_const(&f, 1);
  int comparison = nyr_opt_cmp(&f, left, right, NYIR_CMP_LT);
  int normalized = nyr_opt_cmp(&f, comparison, zero, NYIR_CMP_NE);
  int masked = nyr_opt_binop(&f, NYIR_AND_I64, normalized, one);
  int inverted = nyr_opt_cmp(&f, masked, zero, NYIR_CMP_EQ);
  nyr_opt_ret(&f, inverted);
  if (!nyr_opt_verify(&f, name)) {
    nyr_ir_func_free(&f);
    return 1;
  }
  long long before = nyr_opt_eval(&f, name);
  bool ok = nyr_peephole(&f) && nyr_opt_verify(&f, name) &&
            count_op(&f, NYIR_AND_I64) == 1;
  const nyr_inst_t *normalized_def = NULL;
  for (size_t i = 0; ok && i < f.len; ++i)
    if (f.data[i].dst == normalized)
      normalized_def = &f.data[i];
  ok = ok && normalized_def && normalized_def->op == NYIR_COPY &&
       normalized_def->a == comparison;
  const nyr_inst_t *mask_def = NULL;
  for (size_t i = 0; ok && i < f.len; ++i)
    if (f.data[i].op == NYIR_AND_I64) mask_def = &f.data[i];
  ok = ok && mask_def &&
       ((mask_def->a == normalized && mask_def->b == one) ||
        (mask_def->b == normalized && mask_def->a == one));
  const nyr_inst_t *result_def = NULL;
  for (size_t i = 0; ok && i < f.len; ++i)
    if (f.data[i].dst == inverted)
      result_def = &f.data[i];
  ok = ok && result_def && result_def->op == NYIR_CMP_I64 &&
       result_def->cmp == NYIR_CMP_EQ && result_def->b == zero;
  long long after = ok ? nyr_opt_eval(&f, name) : 0;
  if (!ok) {
    fprintf(stderr, "[%s] comparison boolean wrapper was not preserved\n",
            name);
    nyr_dump(stderr, &f, name);
  } else {
    nyr_opt_check(name, before, after, 1);
  }
  nyr_ir_func_free(&f);
  return ok && before == after && test_subtract_constants() && test_mask_boolean() && test_mod_parity() &&
                 test_rotate_clears_alias() && test_multiple_masked_multiplications()
             ? 0
             : 1;
}
