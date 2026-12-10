/*
 * Private-memory short-circuit if-conversion: exact positive examples and
 * fail-closed negative examples.  This test runs the standalone NYIR pass;
 * vectorizer legality and lowering are tested separately.
 */
#include "opt.h"

typedef enum {
  PRIVATE_OK,
  PRIVATE_NO_INITIALIZER,
  PRIVATE_UNKNOWN_ROOT,
  PRIVATE_OUT_OF_BOUNDS,
  PRIVATE_POINTER_ESCAPES,
  PRIVATE_VOLATILE_LOAD,
  PRIVATE_VOLATILE_STORE,
  PRIVATE_DIFFERENT_ADDRESS,
  PRIVATE_SECOND_MEMORY_READ,
} private_case_t;

static size_t count_op(const nyr_func_t *f, nyr_op_t op) {
  size_t count = 0;
  for (size_t i = 0; i < f->len; ++i)
    count += f->data[i].op == op;
  return count;
}

static bool build_case(nyr_func_t *f, private_case_t kind, int first_true,
                       int64_t candidate) {
  nyr_opt_begin(f);
  int zero = nyr_opt_const(f, 0);
  int one = nyr_opt_const(f, 1);
  int initial = nyr_opt_const(f, 31);
  int candidate_v = nyr_opt_const(f, candidate);
  int on = nyr_opt_const(f, first_true);
  int base = kind == PRIVATE_UNKNOWN_ROOT
                 ? nyr_opt_const(f, 0)
                 : nyr_opt_emit_imm(f, NYIR_ALLOCA, 16);
  int displacement = nyr_opt_const(f, kind == PRIVATE_OUT_OF_BOUNDS ? 16 : 8);
  int address = nyr_opt_binop(f, NYIR_ADD_I64, base, displacement);
  if (address >= 0)
    f->data[f->len - 1].scalar_class = NYIR_SCALAR_POINTER;
  int other_address = nyr_opt_binop(f, NYIR_ADD_I64, base, zero);
  if (base < 0 || address < 0 || other_address < 0 || on < 0)
    return false;
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_POINTER;

  int first = nyr_opt_cmp(f, on, one, NYIR_CMP_EQ);
  nyr_opt_label(f, 10);
  if (kind != PRIVATE_NO_INITIALIZER) {
    int st = nyr_opt_emit_abc(f, NYIR_STORE_I64, address, -1, initial);
    if (st >= 0)
      return false; /* STORE_I64 is effect-only. */
    f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  }
  if (kind == PRIVATE_POINTER_ESCAPES) {
    nyr_inst_t escaped = nyr_opt_inst(NYIR_STORE_LOCAL);
    escaped.imm = 4;
    escaped.a = address;
    escaped.scalar_class = NYIR_SCALAR_POINTER;
    (void)nyr_ir_emit(f, escaped);
  }
  nyr_opt_br_if(f, first, 20);
  nyr_opt_br(f, 50);
  nyr_opt_label(f, 20);
  if (kind == PRIVATE_SECOND_MEMORY_READ)
    (void)nyr_opt_emit_abc(f, NYIR_LOAD_I64, other_address, -1, -1);
  int old = nyr_opt_emit_abc(f, NYIR_LOAD_I64, address, -1, -1);
  if (old < 0)
    return false;
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  if (kind == PRIVATE_VOLATILE_LOAD) {
    f->data[f->len - 1].flags |= NYIR_INST_F_MEM_VOLATILE;
    f->data[f->len - 1].effects = nyr_inst_effects(&f->data[f->len - 1]);
  }
  int second = nyr_opt_cmp(f, candidate_v, old, NYIR_CMP_LT);
  nyr_opt_br_if(f, second, 40);
  nyr_opt_br(f, 50);
  nyr_opt_label(f, 40);
  (void)nyr_opt_emit_abc(f, NYIR_STORE_I64,
                         kind == PRIVATE_DIFFERENT_ADDRESS ? other_address
                                                           : address,
                         -1, candidate_v);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  if (kind == PRIVATE_VOLATILE_STORE) {
    f->data[f->len - 1].flags |= NYIR_INST_F_MEM_VOLATILE;
    f->data[f->len - 1].effects = nyr_inst_effects(&f->data[f->len - 1]);
  }
  nyr_opt_br(f, 50);
  nyr_opt_label(f, 50);
  int result = nyr_opt_emit_abc(f, NYIR_LOAD_I64, address, -1, -1);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  nyr_opt_ret(f, result);
  return true;
}

static bool run_case(const char *name, private_case_t kind, int first_true,
                     int64_t candidate, bool expect_conversion,
                     bool can_evaluate, int64_t expected) {
  nyr_func_t f;
  if (!build_case(&f, kind, first_true, candidate)) {
    nyr_ir_func_free(&f);
    return false;
  }
  if (kind == PRIVATE_OK && !first_true) {
    /*
     * Force nir_ensure_inst_space to grow the instruction array during the
     * conversion. The moved instructions must be fetched after that growth,
     * and their old slots must not retain ownership of transferred data.
     */
    nyr_inst_t *tight = malloc(f.len * sizeof(*tight));
    if (!tight) {
      nyr_ir_func_free(&f);
      return false;
    }
    memcpy(tight, f.data, f.len * sizeof(*tight));
    free(f.data);
    f.data = tight;
    f.cap = f.len;
  }
  bool ok = nyr_opt_verify(&f, name);
  int64_t before = 0, after = 0;
  if (ok && can_evaluate)
    before = nyr_opt_eval(&f, name);
  if (ok)
    ok = nyr_if_convert(&f) && nyr_opt_verify(&f, name);
  if (ok && can_evaluate)
    after = nyr_opt_eval(&f, name);
  if (ok)
    ok = count_op(&f, NYIR_SELECT_I64) == (expect_conversion ? 1u : 0u) &&
         (!expect_conversion ||
          (count_op(&f, NYIR_BR_IF) == 0 && count_op(&f, NYIR_STORE_I64) == 2 &&
           count_op(&f, NYIR_LOAD_I64) == 2));
  if (ok && can_evaluate)
    ok = before == expected && after == expected;
  if (!ok) {
    fprintf(stderr, "[if-convert-private] failed %s, before=%lld after=%lld\n",
            name, (long long)before, (long long)after);
    nyr_dump(stderr, &f, name);
  }
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * This is the general raw-pointer relaxation shape produced by Dijkstra:
 * check done[u], and only when it is zero load dist[u] and maybe write it.
 * Unlike an ALLOCA, neither caller-provided pointer has a verified extent or
 * noalias fact. A speculative dist load must not run when done is nonzero;
 * a speculative "write old value" must never replace a skipped store.
 */
static bool build_external_relax(nyr_func_t *f) {
  nyr_opt_begin(f);
  f->param_types = malloc(2 * sizeof(*f->param_types));
  if (!f->param_types)
    return false;
  f->param_types[0] = NYIR_PARAM_I64;
  f->param_types[1] = NYIR_PARAM_I64;
  f->param_count = 2;
  int dist = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, 0);
  if (dist >= 0)
    f->data[f->len - 1].scalar_class = NYIR_SCALAR_POINTER;
  int done = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, 1);
  if (done >= 0)
    f->data[f->len - 1].scalar_class = NYIR_SCALAR_POINTER;
  int zero = nyr_opt_const(f, 0);
  int next = nyr_opt_const(f, 25);
  int ret = nyr_opt_const(f, 42);
  int done_val = nyr_opt_emit_abc(f, NYIR_LOAD_I64, done, -1, -1);
  if (done_val >= 0)
    f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int first = nyr_opt_cmp(f, done_val, zero, NYIR_CMP_EQ);
  nyr_opt_br_if(f, first, 20);
  nyr_opt_br(f, 50);
  nyr_opt_label(f, 20);
  int old = nyr_opt_emit_abc(f, NYIR_LOAD_I64, dist, -1, -1);
  if (old >= 0)
    f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int second = nyr_opt_cmp(f, next, old, NYIR_CMP_LT);
  nyr_opt_br_if(f, second, 40);
  nyr_opt_br(f, 50);
  nyr_opt_label(f, 40);
  (void)nyr_opt_emit_abc(f, NYIR_STORE_I64, dist, -1, next);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  nyr_opt_br(f, 50);
  nyr_opt_label(f, 50);
  nyr_opt_ret(f, ret);
  return dist >= 0 && done >= 0 && done_val >= 0 && old >= 0 && first >= 0 &&
         second >= 0;
}

static bool external_relax_evaluate(nyr_func_t *f, const char *tag,
                                    int64_t *dist, int64_t *done,
                                    size_t expected_loads,
                                    size_t expected_stores,
                                    int64_t expected_dist) {
  int64_t locals[2] = {(int64_t)(uintptr_t)dist, (int64_t)(uintptr_t)done};
  nyr_eval_result_t result = {0};
  char err[256] = {0};
  bool ok = nyr_ir_eval(f, locals, 2, 100, &result, err, sizeof(err));
  if (ok)
    ok = result.returned && result.result == 42 &&
         result.op_counts[NYIR_LOAD_I64] == expected_loads &&
         result.op_counts[NYIR_STORE_I64] == expected_stores &&
         (!dist || *dist == expected_dist);
  if (!ok)
    fprintf(stderr, "[if-convert-private] external %s failed: %s\n", tag, err);
  nyr_eval_result_free(&result);
  return ok;
}

static bool run_external_relax_negative(void) {
  const char *name = "private-external-relax";
  nyr_func_t f;
  if (!build_external_relax(&f)) {
    nyr_ir_func_free(&f);
    return false;
  }
  bool ok = nyr_opt_verify(&f, name);
  int64_t dist_value = 31, done_value = 1;

  /*
   * Unknown/null dist is not even readable when the first condition fails.
   */
  if (ok)
    ok = external_relax_evaluate(&f, "null-dist-before", NULL, &done_value, 1,
                                 0, 0);
  if (ok)
    ok = external_relax_evaluate(&f, "alias-before", &dist_value, &dist_value,
                                 1, 0, 31);
  if (ok) {
    done_value = 0;
    dist_value = 31;
    ok = external_relax_evaluate(&f, "write-before", &dist_value, &done_value,
                                 2, 1, 25);
  }
  if (ok)
    ok = nyr_if_convert(&f) && nyr_opt_verify(&f, name) &&
         count_op(&f, NYIR_SELECT_I64) == 0 && count_op(&f, NYIR_BR_IF) == 2;
  if (ok) {
    done_value = 1;
    dist_value = 31;
    ok = external_relax_evaluate(&f, "null-dist-after", NULL, &done_value, 1, 0,
                                 0);
  }
  if (ok)
    ok = external_relax_evaluate(&f, "alias-after", &dist_value, &dist_value, 1,
                                 0, 31);
  if (ok) {
    done_value = 0;
    dist_value = 31;
    ok = external_relax_evaluate(&f, "write-after", &dist_value, &done_value, 2,
                                 1, 25);
  }
  if (!ok)
    nyr_dump(stderr, &f, name);
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  const char *old = getenv("NYTRIX_IFCONV_PRIVATE_MEMORY");
  char *saved = old ? malloc(strlen(old) + 1) : NULL;
  if (saved)
    memcpy(saved, old, strlen(old) + 1);
  if ((old && !saved) ||
      nyr_opt_unsetenv("NYTRIX_IFCONV_PRIVATE_MEMORY") != 0) {
    free(saved);
    return 1;
  }

  /*
   * Default behavior retains the branch, even for this private alloca.
   */
  bool ok = run_case("private-disabled", PRIVATE_OK, 1, 25, false, true, 25);
  ok = ok && nyr_opt_setenv("NYTRIX_IFCONV_PRIVATE_MEMORY", "1") == 0;
  ok = ok && run_case("private-first-false", PRIVATE_OK, 0, 25, true, true, 31);
  ok =
      ok && run_case("private-second-false", PRIVATE_OK, 1, 40, true, true, 31);
  ok = ok && run_case("private-both-true", PRIVATE_OK, 1, 25, true, true, 25);
  /*
   * Rejection must not depend on the input taking a favorable branch.
   */
  ok = ok && run_case("private-no-init", PRIVATE_NO_INITIALIZER, 0, 25, false,
                      false, 0);
  ok = ok && run_case("private-external", PRIVATE_UNKNOWN_ROOT, 0, 25, false,
                      false, 0);
  ok = ok &&
       run_case("private-oob", PRIVATE_OUT_OF_BOUNDS, 0, 25, false, false, 0);
  ok = ok && run_case("private-escape", PRIVATE_POINTER_ESCAPES, 1, 25, false,
                      true, 25);
  ok = ok && run_case("private-volatile-load", PRIVATE_VOLATILE_LOAD, 1, 25,
                      false, true, 25);
  ok = ok && run_case("private-volatile-store", PRIVATE_VOLATILE_STORE, 1, 25,
                      false, true, 25);
  ok = ok && run_case("private-alias", PRIVATE_DIFFERENT_ADDRESS, 1, 25, false,
                      true, 31);
  ok = ok && run_case("private-extra-memory", PRIVATE_SECOND_MEMORY_READ, 1, 25,
                      false, false, 0);
  ok = ok && run_external_relax_negative();

  bool restored =
      saved ? nyr_opt_setenv("NYTRIX_IFCONV_PRIVATE_MEMORY", saved) == 0
            : nyr_opt_unsetenv("NYTRIX_IFCONV_PRIVATE_MEMORY") == 0;
  free(saved);
  if (ok && restored)
    puts("[if-convert-private] private conditional memory conversion and "
         "safety gates pass");
  return ok && restored ? 0 : 1;
}
