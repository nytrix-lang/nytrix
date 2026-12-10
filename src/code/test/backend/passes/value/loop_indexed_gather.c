/*
 * Gather instructions have a scalar address and a four-lane vector of byte
 * offsets. Exercise their verifier/type/effect contract directly, then prove
 * the loop vectorizer actually introduces a gather for a private bounded
 * indexed reduction (and declines an unbounded one).
 */
#include "code/backend/core/internal.h"
#include "opt.h"
#include <inttypes.h>

static bool has_gather(const nyr_func_t *f) {
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_VEC8_GATHER_I64)
      return true;
  return false;
}

static bool expect_verify(nyr_func_t *f, const char *description, bool accept) {
  char err[256] = {0};
  bool verified = nyr_ir_verify(f, err, sizeof(err));
  if (verified == accept)
    return true;
  fprintf(stderr, "[indexed-gather] %s: expected %s, got %s: %s\n",
          description, accept ? "accept" : "reject",
          verified ? "accept" : "reject", err);
  nyr_dump(stderr, f, description);
  return false;
}

static bool check_gather_contract(void) {
  int64_t source[64];
  unsigned char unaligned[sizeof(source) + 1];
  for (int i = 0; i < 64; ++i)
    source[i] = i * 11 - 29;
  memcpy(unaligned + 1, source, sizeof(source));
  int64_t offsets[4] = {31 * 8, 0, 17 * 8, 31 * 8};
  int64_t expected = source[31] + source[0] + source[17] + source[31];

  nyr_func_t f;
  nyr_opt_begin(&f);
  int base = nyr_opt_const(&f, (int64_t)(uintptr_t)(unaligned + 1));
  int offset_base = nyr_opt_const(&f, (int64_t)(uintptr_t)offsets);
  int lanes = nyr_opt_emit_abc(&f, NYIR_VEC8_LOAD_I64, offset_base, -1, -1);
  int gathered = nyr_opt_emit_abc(&f, NYIR_VEC8_GATHER_I64, base, lanes, -1);
  int zero = nyr_opt_const(&f, 0);
  int sum = nyr_opt_emit_abc(&f, NYIR_VEC8_REDUCE_ADD_I64, zero, gathered, -1);
  nyr_opt_ret(&f, sum);

  bool ok = base >= 0 && lanes >= 0 && gathered >= 0 &&
            expect_verify(&f, "gather with a scalar base and vector offsets",
                          true);
  const unsigned expected_effects = NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP;
  if (ok) {
    nyr_inst_t *gather = NULL;
    for (size_t i = 0; i < f.len; ++i)
      if (f.data[i].dst == gathered)
        gather = &f.data[i];
    ok = gather && gather->op == NYIR_VEC8_GATHER_I64 &&
         gather->a == base && gather->b == lanes &&
         gather->effects == expected_effects &&
         nyr_inst_effects(gather) == expected_effects;
  }

  nyr_type_map_t types = {0};
  if (ok) {
    ok = nyr_type_map_init(&types, &f, 12) &&
         types.value_v256_i64[lanes] && types.value_v256_i64[gathered] &&
         !types.value_v256_i64[base];
    if (!ok)
      fprintf(stderr, "[indexed-gather] incorrect scalar/vector type mapping\n");
  }
  nyr_type_map_free(&types);

  int64_t locals[8] = {0}, result = 0;
  if (ok)
    ok = nyr_opt_eval_locals(&f, "unaligned-gather", locals, 8, &result) &&
         result == expected;
  if (ok) {
    /*
     * A scalar offset is not a vector, even though its bits are i64.
     */
    for (size_t i = 0; i < f.len; ++i)
      if (f.data[i].dst == gathered) {
        f.data[i].b = zero;
        ok = expect_verify(&f, "scalar offset operand", false);
        f.data[i].b = lanes;
        if (!ok)
          break;
        f.data[i].a = lanes;
        ok = expect_verify(&f, "vector base operand", false);
        f.data[i].a = base;
        if (!ok)
          break;
        f.data[i].effects = NYIR_EFFECT_NONE;
        ok = expect_verify(&f, "missing read/trap effects", false);
        f.data[i].effects = expected_effects;
        break;
      }
  }
  if (!ok) {
    fprintf(stderr, "[indexed-gather] contract/eval result=%" PRId64
                    " want=%" PRId64 "\n", result, expected);
    nyr_dump(stderr, &f, "gather-contract-failure");
  }
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * Known private 64-element allocation; all valid masked indices are in
 * [0,63]. The index permutation makes the read non-contiguous, while the
 * loop's 64 iterations require no scalar tail for a four-lane gather.
 */
static bool build_indexed_sum(nyr_func_t *f, int64_t mask) {
  nyr_opt_begin(f);
  nyr_inst_t alloc = nyr_opt_inst(NYIR_ALLOCA);
  alloc.imm = 64 * (int64_t)sizeof(int64_t);
  alloc.scalar_class = NYIR_SCALAR_POINTER;
  int base = nyr_ir_emit(f, alloc);
  int zero = nyr_opt_const(f, 0);
  int one = nyr_opt_const(f, 1);
  int three = nyr_opt_const(f, 3);
  int salt = nyr_opt_const(f, 83);
  int limit = nyr_opt_const(f, 64);
  int mask_value = nyr_opt_const(f, mask);
  if (base < 0 || zero < 0 || one < 0 || three < 0 ||
      salt < 0 || limit < 0 || mask_value < 0)
    return false;

  for (int i = 0; i < 64; ++i) {
    int byte_off = nyr_opt_const(f, i * (int)sizeof(int64_t));
    int addr = nyr_opt_binop(f, NYIR_ADD_I64, base, byte_off);
    int data = nyr_opt_const(f, i * 11 - 29);
    nyr_opt_emit_abc(f, NYIR_STORE_I64, addr, -1, data);
  }
  nyr_opt_label(f, 9);
  nyr_opt_br(f, 10);
  nyr_opt_label(f, 10);
  size_t iv_phi = f->len;
  int iv = f->next_value;
  nyr_opt_phi(f, 9, zero, 11, zero);
  size_t sum_phi = f->len;
  int sum = f->next_value;
  nyr_opt_phi(f, 9, zero, 11, zero);
  int cond = nyr_opt_cmp(f, iv, limit, NYIR_CMP_LT);
  nyr_opt_br_if(f, cond, 11);
  nyr_opt_br(f, 12);
  nyr_opt_label(f, 11);

  int mixed = nyr_opt_binop(f, NYIR_XOR_I64, iv, salt);
  int index = nyr_opt_binop(f, NYIR_AND_I64, mixed, mask_value);
  int offset = nyr_opt_binop(f, NYIR_SHL_I64, index, three);
  int address = nyr_opt_binop(f, NYIR_ADD_I64, base, offset);
  int item = nyr_opt_emit_abc(f, NYIR_LOAD_I64, address, -1, -1);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int next_sum = nyr_opt_binop(f, NYIR_ADD_I64, sum, item);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int next_iv = nyr_opt_binop(f, NYIR_ADD_I64, iv, one);
  nyr_opt_br(f, 10);
  f->data[iv_phi].phi_incoming[1].value = next_iv;
  f->data[sum_phi].phi_incoming[1].value = next_sum;
  nyr_opt_label(f, 12);
  nyr_opt_ret(f, sum);
  return expect_verify(f, "indexed scalar loop", true);
}

static bool check_vectorizer_gather(bool enabled) {
  nyr_func_t f;
  if (!build_indexed_sum(&f, 63)) {
    nyr_ir_func_free(&f);
    return false;
  }
  int64_t expected = 0;
  for (int i = 0; i < 64; ++i)
    expected += (((i ^ 83) & 63) * 11 - 29);
  int64_t locals[8] = {0};
  int64_t before = 0, after = 0;
  bool ok = nyr_opt_eval_locals(&f, "indexed-before", locals, 8, &before) &&
            before == expected && nyr_loop_vectorize_avx2(&f) &&
            expect_verify(&f, "bounded indexed vector loop", true) &&
            (enabled ? f.vectorized_loops > 0 && has_gather(&f)
                     : f.vectorized_loops == 0 && !has_gather(&f)) &&
            nyr_opt_eval_locals(&f, "indexed-after", locals, 8, &after) &&
            after == expected;
  if (!ok) {
    fprintf(stderr, "[indexed-gather] vectorizer before=%" PRId64
                    " after=%" PRId64 " want=%" PRId64
                    " vectorized=%zu gather=%d\n", before, after, expected,
            f.vectorized_loops, has_gather(&f));
    nyr_dump(stderr, &f, "bounded-indexed-reduction-failure");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool check_oob_rejection(void) {
  nyr_func_t f;
  /*
   * The 127 mask permits 128 i64 slots, but only 64 were allocated. The
   * i^83 positions exceed 63, so this loop must stay scalar. Do not execute
   * the deliberately unsafe input.
   */
  if (!build_indexed_sum(&f, 127)) {
    nyr_ir_func_free(&f);
    return false;
  }
  (void)nyr_loop_vectorize_avx2(&f);
  bool ok = expect_verify(&f, "unproven indexed memory bounds", true) &&
            !has_gather(&f) && f.vectorized_loops == 0;
  if (!ok)
    nyr_dump(stderr, &f, "unbounded-indexed-reduction-failure");
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  if (!check_gather_contract())
    return 1;

  /*
   * Exercise the default, explicit opt-in, and all documented opt-outs.
   * Restore the process environment after checking scalar parity.
   */
  const char *old = getenv("NYTRIX_VEC_INDEXED_READS");
  char *saved = old ? malloc(strlen(old) + 1) : NULL;
  if (saved)
    memcpy(saved, old, strlen(old) + 1);
  if ((old && !saved) || nyr_opt_unsetenv("NYTRIX_VEC_INDEXED_READS") != 0) {
    free(saved);
    return 1;
  }
  bool ok = check_vectorizer_gather(true) && check_oob_rejection();
  const char *const modes[] = {"1", "0", "off", "false"};
  for (size_t i = 0; ok && i < sizeof(modes) / sizeof(modes[0]); ++i)
    ok = nyr_opt_setenv("NYTRIX_VEC_INDEXED_READS", modes[i]) == 0 &&
         check_vectorizer_gather(i == 0) && check_oob_rejection();
  if (saved) {
    if (nyr_opt_setenv("NYTRIX_VEC_INDEXED_READS", saved) != 0)
      ok = false;
  } else if (nyr_opt_unsetenv("NYTRIX_VEC_INDEXED_READS") != 0) {
    ok = false;
  }
  free(saved);
  if (ok)
    puts("[indexed-gather] verifier, evaluator, vectorizer and bounds checks pass");
  return ok ? 0 : 1;
}
