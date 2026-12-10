/*
 * Track 2 Dijkstra loop-vectorization regressions. Keep these tests at the
 * NYIR boundary so they pin the exact range and lane-mask shapes consumed by
 * the vectorizer, without depending on one source fixture's lowering choices.
 */
#include "opt.h"
#include <inttypes.h>

static bool has_vector_i64_load(const nyr_func_t *f) {
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_VEC4_LOAD_I64 ||
        f->data[i].op == NYIR_VEC8_LOAD_I64)
      return true;
  return false;
}

static bool verify_stage(nyr_func_t *f, const char *stage) {
  return nyr_opt_verify(f, stage);
}

static bool eval_result(nyr_func_t *f, const char *tag, int64_t *value) {
  int64_t locals[8] = {0};
  return nyr_opt_eval_locals(f, tag, locals, 8, value);
}

static int emit_alloca_i64(nyr_func_t *f, int64_t count) {
  nyr_inst_t alloc = nyr_opt_inst(NYIR_ALLOCA);
  alloc.imm = count * (int64_t)sizeof(int64_t);
  alloc.scalar_class = NYIR_SCALAR_POINTER;
  return nyr_ir_emit(f, alloc);
}

static int emit_pointer_add(nyr_func_t *f, int base, int offset) {
  int address = nyr_opt_binop(f, NYIR_ADD_I64, base, offset);
  if (address >= 0)
    f->data[f->len - 1].scalar_class = NYIR_SCALAR_POINTER;
  return address;
}

/*
 * A private bounded allocation feeds a pointer PHI with p += step.
 */
static bool build_pointer_induction(nyr_func_t *f, bool private_root,
                                    int64_t extent, int64_t trip,
                                    int64_t step, int64_t start_index) {
  nyr_opt_begin(f);
  int base = -1;
  if (private_root) {
    base = emit_alloca_i64(f, extent);
    if (base < 0)
      return false;
    for (int64_t i = 0; i < extent; ++i) {
      int offset = nyr_opt_const(f, i * (int64_t)sizeof(int64_t));
      int address = emit_pointer_add(f, base, offset);
      int value = nyr_opt_const(f, i + 1);
      if (address < 0 || value < 0)
        return false;
      nyr_opt_emit_abc(f, NYIR_STORE_I64, address, -1, value);
    }
  } else {
    f->param_types = malloc(sizeof(*f->param_types));
    if (!f->param_types)
      return false;
    f->param_count = 1;
    f->param_types[0] = NYIR_PARAM_I64;
    base = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, 0);
    if (base < 0)
      return false;
    f->data[f->len - 1].scalar_class = NYIR_SCALAR_POINTER;
  }

  int zero = nyr_opt_const(f, 0);
  int one = nyr_opt_const(f, 1);
  int limit = nyr_opt_const(f, trip);
  int step_value = nyr_opt_const(f, step);
  int seed_offset = nyr_opt_const(f, start_index * (int64_t)sizeof(int64_t));
  int seed = emit_pointer_add(f, base, seed_offset);
  if (zero < 0 || one < 0 || limit < 0 || step_value < 0 || seed < 0)
    return false;

  nyr_opt_label(f, 1);
  nyr_opt_br(f, 10);
  nyr_opt_label(f, 10);
  size_t iv_phi = f->len;
  int iv = f->next_value;
  nyr_opt_phi(f, 1, zero, 11, zero);
  size_t ptr_phi = f->len;
  int ptr = f->next_value;
  nyr_opt_phi(f, 1, seed, 11, seed);
  f->data[ptr_phi].scalar_class = NYIR_SCALAR_POINTER;
  size_t sum_phi = f->len;
  int sum = f->next_value;
  nyr_opt_phi(f, 1, zero, 11, zero);
  f->data[sum_phi].scalar_class = NYIR_SCALAR_I64_RAW;
  int cond = nyr_opt_cmp(f, iv, limit, NYIR_CMP_LT);
  nyr_opt_br_if(f, cond, 11);
  nyr_opt_br(f, 12);
  nyr_opt_label(f, 11);
  int loaded = nyr_opt_emit_abc(f, NYIR_LOAD_I64, ptr, -1, -1);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int next_sum = nyr_opt_binop(f, NYIR_ADD_I64, sum, loaded);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int next_iv = nyr_opt_binop(f, NYIR_ADD_I64, iv, one);
  int next_ptr = nyr_opt_binop(f, NYIR_ADD_I64, ptr, step_value);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_POINTER;
  nyr_opt_br(f, 10);
  f->data[iv_phi].phi_incoming[1].value = next_iv;
  f->data[ptr_phi].phi_incoming[1].value = next_ptr;
  f->data[sum_phi].phi_incoming[1].value = next_sum;
  nyr_opt_label(f, 12);
  nyr_opt_ret(f, sum);
  return verify_stage(f, "pointer-induction-before");
}

static bool check_pointer_induction_phi(void) {
  nyr_func_t f;
  if (!build_pointer_induction(&f, true, 8, 8, 8, 0)) {
    nyr_ir_func_free(&f);
    return false;
  }
  int64_t before = nyr_opt_eval(&f, "pointer-induction-before");
  bool ok = before == 36 && nyr_loop_vectorize_avx2(&f) &&
            verify_stage(&f, "pointer-induction-after") &&
            f.vectorized_loops > 0 && has_vector_i64_load(&f) &&
            nyr_opt_eval(&f, "pointer-induction-after") == before;
  if (!ok)
    nyr_dump(stderr, &f, "pointer-induction-failed");
  nyr_ir_func_free(&f);
  if (!ok)
    return false;

  /*
   * A caller-provided base has no private-allocation provenance.
   */
  if (!build_pointer_induction(&f, false, 8, 8, 8, 0)) {
    nyr_ir_func_free(&f);
    return false;
  }
  bool pass_ok = nyr_loop_vectorize_avx2(&f);
  ok = pass_ok && verify_stage(&f, "pointer-induction-external-root") &&
       !has_vector_i64_load(&f);
  nyr_ir_func_free(&f);
  if (!ok)
    return false;

  /*
   * Positive step but an extent too small for the full iteration window.
   */
  if (!build_pointer_induction(&f, true, 4, 8, 8, 0)) {
    nyr_ir_func_free(&f);
    return false;
  }
  pass_ok = nyr_loop_vectorize_avx2(&f);
  ok = pass_ok && verify_stage(&f, "pointer-induction-out-of-bounds") &&
       !has_vector_i64_load(&f);
  nyr_ir_func_free(&f);
  if (!ok)
    return false;

  /*
   * A safe descending recurrence is still outside the positive-step proof.
   */
  if (!build_pointer_induction(&f, true, 8, 8, -8, 7)) {
    nyr_ir_func_free(&f);
    return false;
  }
  pass_ok = nyr_loop_vectorize_avx2(&f);
  ok = pass_ok && verify_stage(&f, "pointer-induction-negative-step") &&
       !has_vector_i64_load(&f);
  if (!ok)
    nyr_dump(stderr, &f, "pointer-induction-negative-step-failed");
  nyr_ir_func_free(&f);
  if (ok)
    puts("[dijkstra-pointer-phi] private bounded +8 recurrence vectorizes; "
         "external, out-of-bounds and descending recurrences stay scalar");
  return ok;
}

typedef enum {
  BEST_UPDATE_SELECT,
  BEST_UPDATE_PHI,
  BEST_UPDATE_SHARED_DAG
} best_update_t;

typedef enum {
  BEST_GUARD_OUTER_IV,
  BEST_GUARD_DOMINATING,
  BEST_GUARD_AFTER_LOAD,
  BEST_GUARD_SELF_TARGET
} best_guard_t;

/*
 * Outer best-index loop plus an inner row scan. The inner address is
 * base + best*64 + column*8. A loop-carried SELECT or merge PHI carries the
 * previous best index; the inner access can vectorize only when the union of
 * its seed and guarded candidate is bounded and nonnegative at the load.
 */
static bool build_best_indexed_scan(nyr_func_t *f, best_update_t update_kind,
                                    best_guard_t guard_kind,
                                    int64_t seed_best) {
  nyr_opt_begin(f);
  int base = emit_alloca_i64(f, 64);
  if (base < 0)
    return false;
  for (int64_t i = 0; i < 64; ++i) {
    int offset = nyr_opt_const(f, i * (int64_t)sizeof(int64_t));
    int address = emit_pointer_add(f, base, offset);
    int value = nyr_opt_const(f, (i / 8) * 100 + (i % 8) + 1);
    if (address < 0 || value < 0)
      return false;
    nyr_opt_emit_abc(f, NYIR_STORE_I64, address, -1, value);
  }
  int zero = nyr_opt_const(f, 0);
  int one = nyr_opt_const(f, 1);
  int eight = nyr_opt_const(f, 8);
  int row_bytes = nyr_opt_const(f, 64);
  int seed = nyr_opt_const(f, seed_best);
  if (zero < 0 || one < 0 || eight < 0 || row_bytes < 0 || seed < 0)
    return false;

  nyr_opt_label(f, 1);
  nyr_opt_br(f, 10);
  nyr_opt_label(f, 10);
  size_t outer_iv_phi = f->len;
  int outer_iv = f->next_value;
  nyr_opt_phi(f, 1, zero, 40, zero);
  size_t best_phi = f->len;
  int best = f->next_value;
  nyr_opt_phi(f, 1, seed, 40, seed);
  f->data[best_phi].scalar_class = NYIR_SCALAR_I64_RAW;
  size_t total_phi = f->len;
  int total = f->next_value;
  nyr_opt_phi(f, 1, zero, 40, zero);
  f->data[total_phi].scalar_class = NYIR_SCALAR_I64_RAW;
  int outer_cond = nyr_opt_cmp(f, outer_iv, eight, NYIR_CMP_LT);
  nyr_opt_br_if(f, outer_cond, 11);
  nyr_opt_br(f, 50);

  nyr_opt_label(f, 11);
  if (guard_kind == BEST_GUARD_SELF_TARGET) {
    int guard = nyr_opt_cmp(f, best, zero, NYIR_CMP_GE);
    nyr_opt_br_if(f, guard, 11);
    nyr_opt_br(f, 18);
  } else {
    int guard_value = guard_kind == BEST_GUARD_DOMINATING ? best : outer_iv;
    int guard = nyr_opt_cmp(f, guard_value, zero, NYIR_CMP_GE);
    nyr_opt_br_if(f, guard, 18);
    nyr_opt_br(f, 17);
    nyr_opt_label(f, 17);
    nyr_opt_br(f, 24);
  }
  nyr_opt_label(f, 18);
  nyr_opt_br(f, 20);

  nyr_opt_label(f, 20);
  size_t inner_iv_phi = f->len;
  int inner_iv = f->next_value;
  nyr_opt_phi(f, 18, zero, 23, zero);
  size_t inner_sum_phi = f->len;
  int inner_sum = f->next_value;
  nyr_opt_phi(f, 18, zero, 23, zero);
  f->data[inner_sum_phi].scalar_class = NYIR_SCALAR_I64_RAW;
  int inner_cond = nyr_opt_cmp(f, inner_iv, eight, NYIR_CMP_LT);
  nyr_opt_br_if(f, inner_cond, 21);
  nyr_opt_br(f, 25);
  nyr_opt_label(f, 25);
  nyr_opt_br(f, 24);
  nyr_opt_label(f, 21);
  int row_offset = nyr_opt_binop(f, NYIR_MUL_I64, best, row_bytes);
  int col_offset = nyr_opt_binop(f, NYIR_MUL_I64, inner_iv, one);
  int col_bytes = nyr_opt_binop(f, NYIR_MUL_I64, col_offset, eight);
  int offset = nyr_opt_binop(f, NYIR_ADD_I64, row_offset, col_bytes);
  int address = nyr_opt_binop(f, NYIR_ADD_I64, base, offset);
  if (address >= 0)
    f->data[f->len - 1].scalar_class = NYIR_SCALAR_POINTER;
  int loaded = nyr_opt_emit_abc(f, NYIR_LOAD_I64, address, -1, -1);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int after_load_guard = -1;
  if (guard_kind == BEST_GUARD_AFTER_LOAD)
    after_load_guard = nyr_opt_cmp(f, best, zero, NYIR_CMP_GE);
  int next_inner_sum = nyr_opt_binop(f, NYIR_ADD_I64, inner_sum, loaded);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int next_inner_iv = nyr_opt_binop(f, NYIR_ADD_I64, inner_iv, one);
  if (guard_kind == BEST_GUARD_AFTER_LOAD) {
    nyr_opt_br_if(f, after_load_guard, 26);
    nyr_opt_br(f, 23);
    nyr_opt_label(f, 26);
    nyr_opt_br(f, 23);
  } else {
    nyr_opt_br(f, 23);
  }
  nyr_opt_label(f, 23);
  nyr_opt_br(f, 20);
  f->data[inner_iv_phi].phi_incoming[1].value = next_inner_iv;
  f->data[inner_sum_phi].phi_incoming[1].value = next_inner_sum;

  nyr_opt_label(f, 24);
  int inner_result = inner_sum;
  if (guard_kind != BEST_GUARD_SELF_TARGET) {
    size_t inner_result_phi = f->len;
    inner_result = f->next_value;
    nyr_opt_phi(f, 17, zero, 25, inner_sum);
    f->data[inner_result_phi].scalar_class = NYIR_SCALAR_I64_RAW;
  }
  int next_total = nyr_opt_binop(f, NYIR_ADD_I64, total, inner_result);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int better = nyr_opt_cmp(f, outer_iv, best, NYIR_CMP_GT);
  int next_best = -1;
  if (update_kind == BEST_UPDATE_SELECT ||
      update_kind == BEST_UPDATE_SHARED_DAG) {
    int candidate = outer_iv;
    if (update_kind == BEST_UPDATE_SHARED_DAG) {
      /*
       * This is a linear-size SSA DAG, but recursively expanding both arms
       * of every SELECT as a tree would visit over a million leaves.
       * The range analysis must be able to abandon the proof and leave the
       * scalar loop intact. Both arms deliberately carry the same value.
       */
      for (unsigned i = 0; i < 20; ++i) {
        candidate = nyr_opt_select(f, better, candidate, candidate);
        f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
      }
    }
    next_best = nyr_opt_select(f, better, candidate, best);
    f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
    nyr_opt_br(f, 40);
  } else {
    nyr_opt_br_if(f, better, 31);
    nyr_opt_br(f, 32);
    nyr_opt_label(f, 31);
    nyr_opt_br(f, 33);
    nyr_opt_label(f, 32);
    nyr_opt_br(f, 33);
    nyr_opt_label(f, 33);
    size_t update_phi = f->len;
    next_best = f->next_value;
    nyr_opt_phi(f, 31, outer_iv, 32, best);
    f->data[update_phi].scalar_class = NYIR_SCALAR_I64_RAW;
    nyr_opt_br(f, 40);
  }
  nyr_opt_label(f, 40);
  int next_outer_iv = nyr_opt_binop(f, NYIR_ADD_I64, outer_iv, one);
  nyr_opt_br(f, 10);
  f->data[outer_iv_phi].phi_incoming[1].value = next_outer_iv;
  f->data[best_phi].phi_incoming[1].value = next_best;
  f->data[total_phi].phi_incoming[1].value = next_total;

  nyr_opt_label(f, 50);
  int result = nyr_opt_binop(f, NYIR_ADD_I64, total, best);
  nyr_opt_ret(f, result);
  return verify_stage(f, "best-indexed-scan-before");
}

static bool check_best_range_union(void) {
  struct {
    best_update_t update;
    best_guard_t guard;
    int64_t seed;
    int64_t expected;
    const char *name;
  } cases[] = {
      {BEST_UPDATE_SELECT, BEST_GUARD_OUTER_IV, 0, 17095,
       "select-seed-zero"},
      {BEST_UPDATE_PHI, BEST_GUARD_DOMINATING, -1, 17059,
       "phi-negative-seed-guarded"},
  };
  for (size_t k = 0; k < sizeof(cases) / sizeof(cases[0]); ++k) {
    nyr_func_t f;
    if (!build_best_indexed_scan(&f, cases[k].update, cases[k].guard,
                                 cases[k].seed)) {
      nyr_ir_func_free(&f);
      return false;
    }
    int64_t before = 0, after = 0;
    bool ok = eval_result(&f, cases[k].name, &before) &&
              before == cases[k].expected && nyr_loop_vectorize_avx2(&f) &&
              verify_stage(&f, cases[k].name) && f.vectorized_loops > 0 &&
              has_vector_i64_load(&f) && eval_result(&f, cases[k].name, &after) &&
              after == before;
    if (!ok) {
      fprintf(stderr, "[dijkstra-best-range] %s before=%" PRId64
                      " expected=%" PRId64 " vectorized=%zu vector-load=%d\n",
              cases[k].name, before, cases[k].expected, f.vectorized_loops,
              has_vector_i64_load(&f));
      nyr_dump(stderr, &f, "best-range-union-failed");
    }
    nyr_ir_func_free(&f);
    if (!ok)
      return false;
  }

  /*
   * The same -1 seed without a best>=0 guard must not widen its load.
   */
  nyr_func_t f;
  if (!build_best_indexed_scan(&f, BEST_UPDATE_PHI, BEST_GUARD_OUTER_IV, -1)) {
    nyr_ir_func_free(&f);
    return false;
  }
  bool ok = nyr_loop_vectorize_avx2(&f) &&
            verify_stage(&f, "best-indexed-scan-unguarded") &&
            !has_vector_i64_load(&f);
  if (!ok)
    nyr_dump(stderr, &f, "best-range-unguarded-failed");
  nyr_ir_func_free(&f);
  if (ok)
    puts("[dijkstra-best-range] SELECT/PHI union and dominating best>=0 "
         "guard prove the inner row; unguarded -1 stays scalar");
  nyr_func_t after_use;
  if (!ok || !build_best_indexed_scan(&after_use, BEST_UPDATE_PHI,
                                      BEST_GUARD_AFTER_LOAD, -1)) {
    if (ok)
      nyr_ir_func_free(&after_use);
    return false;
  }
  ok = nyr_loop_vectorize_avx2(&after_use) &&
       verify_stage(&after_use, "best-guard-after-use") &&
       !has_vector_i64_load(&after_use);
  if (!ok)
    nyr_dump(stderr, &after_use, "best-guard-after-use-failed");
  nyr_ir_func_free(&after_use);
  if (!ok)
    return false;

  nyr_func_t self_target;
  if (!build_best_indexed_scan(&self_target, BEST_UPDATE_PHI,
                               BEST_GUARD_SELF_TARGET, -1)) {
    nyr_ir_func_free(&self_target);
    return false;
  }
  ok = nyr_loop_vectorize_avx2(&self_target) &&
       verify_stage(&self_target, "best-guard-self-target") &&
       !has_vector_i64_load(&self_target);
  if (!ok)
    nyr_dump(stderr, &self_target, "best-guard-self-target-failed");
  nyr_ir_func_free(&self_target);
  return ok;
}

static bool check_shared_range_dag(void) {
  nyr_func_t f;
  if (!build_best_indexed_scan(&f, BEST_UPDATE_SHARED_DAG,
                               BEST_GUARD_OUTER_IV, 0)) {
    nyr_ir_func_free(&f);
    return false;
  }
  int64_t before = 0, after = 0;
  bool ok = eval_result(&f, "shared-range-dag-before", &before) &&
            before == 17095 && nyr_loop_vectorize_avx2(&f) &&
            verify_stage(&f, "shared-range-dag-after") &&
            eval_result(&f, "shared-range-dag-after", &after) &&
            after == before;
  if (!ok)
    nyr_dump(stderr, &f, "shared-range-dag-failed");
  nyr_ir_func_free(&f);
  if (ok)
    puts("[shared-range-dag] bounded analysis preserves the result");
  return ok;
}

static bool build_lane_mask_loop(nyr_func_t *f, int *mask_value_out,
                                 int *bool_value_out) {
  nyr_opt_begin(f);
  int base = emit_alloca_i64(f, 8);
  if (base < 0)
    return false;
  for (int i = 0; i < 8; ++i) {
    int offset = nyr_opt_const(f, i * (int)sizeof(int64_t));
    int address = emit_pointer_add(f, base, offset);
    int value = nyr_opt_const(f, i);
    if (address < 0 || value < 0)
      return false;
    nyr_opt_emit_abc(f, NYIR_STORE_I64, address, -1, value);
  }
  int zero = nyr_opt_const(f, 0);
  int one = nyr_opt_const(f, 1);
  int eight = nyr_opt_const(f, 8);
  int stride = nyr_opt_const(f, 8);
  int threshold = nyr_opt_const(f, 3);
  if (zero < 0 || one < 0 || eight < 0 || stride < 0 || threshold < 0)
    return false;
  nyr_opt_label(f, 1);
  nyr_opt_br(f, 10);
  nyr_opt_label(f, 10);
  size_t iv_phi = f->len;
  int iv = f->next_value;
  nyr_opt_phi(f, 1, zero, 11, zero);
  size_t sum_phi = f->len;
  int sum = f->next_value;
  nyr_opt_phi(f, 1, zero, 11, zero);
  f->data[sum_phi].scalar_class = NYIR_SCALAR_I64_RAW;
  int cond = nyr_opt_cmp(f, iv, eight, NYIR_CMP_LT);
  nyr_opt_br_if(f, cond, 11);
  nyr_opt_br(f, 12);
  nyr_opt_label(f, 11);
  int offset = nyr_opt_binop(f, NYIR_MUL_I64, iv, stride);
  int address = nyr_opt_binop(f, NYIR_ADD_I64, base, offset);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_POINTER;
  int loaded = nyr_opt_emit_abc(f, NYIR_LOAD_I64, address, -1, -1);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int mask = nyr_opt_cmp(f, loaded, threshold, NYIR_CMP_GT);
  int bool_value = nyr_opt_cmp(f, mask, zero, NYIR_CMP_NE);
  int next_sum = nyr_opt_binop(f, NYIR_ADD_I64, sum, bool_value);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int next_iv = nyr_opt_binop(f, NYIR_ADD_I64, iv, one);
  nyr_opt_br(f, 10);
  f->data[iv_phi].phi_incoming[1].value = next_iv;
  f->data[sum_phi].phi_incoming[1].value = next_sum;
  nyr_opt_label(f, 12);
  nyr_opt_ret(f, sum);
  if (mask_value_out)
    *mask_value_out = mask;
  if (bool_value_out)
    *bool_value_out = bool_value;
  return verify_stage(f, "lane-mask-ne-zero-before");
}

static bool check_canonical_lane_mask_ne_zero(void) {
  nyr_func_t f;
  int mask = -1, bool_value = -1;
  if (!build_lane_mask_loop(&f, &mask, &bool_value)) {
    nyr_ir_func_free(&f);
    return false;
  }
  int64_t before = nyr_opt_eval(&f, "lane-mask-ne-zero-before");
  bool ok = before == 4 && nyr_loop_vectorize_avx2(&f) &&
            verify_stage(&f, "lane-mask-ne-zero-after") &&
            f.vectorized_loops > 0 && has_vector_i64_load(&f) &&
            nyr_opt_eval(&f, "lane-mask-ne-zero-after") == before;
  const nyr_inst_t *mask_def = NULL, *bool_def = NULL;
  for (size_t i = 0; ok && i < f.len; ++i) {
    if (f.data[i].dst == mask)
      mask_def = &f.data[i];
    if (f.data[i].dst == bool_value)
      bool_def = &f.data[i];
  }
  ok = ok && mask_def && mask_def->op == NYIR_VEC8_CMP_I64 && bool_def &&
       bool_def->op == NYIR_COPY && bool_def->a == mask;
  if (!ok) {
    fprintf(stderr, "[dijkstra-lane-mask] expected NE(mask,0) to become "
                    "COPY(mask); mask=%s bool=%s\n",
            mask_def ? nyr_op_name(mask_def->op) : "missing",
            bool_def ? nyr_op_name(bool_def->op) : "missing");
    nyr_dump(stderr, &f, "lane-mask-ne-zero-failed");
  }
  nyr_ir_func_free(&f);
  if (ok)
    puts("[dijkstra-lane-mask] canonical vector mask != 0 becomes a vector copy");
  return ok;
}

int main(void) {
  if (!check_pointer_induction_phi())
    return 1;
  if (!check_best_range_union())
    return 1;
  if (!check_shared_range_dag())
    return 1;
  if (!check_canonical_lane_mask_ne_zero())
    return 1;
  return 0;
}
