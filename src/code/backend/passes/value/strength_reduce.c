/*
 * Strength reduction: replaces expensive operations (mul, div, mod
 * by constants) with cheaper equivalent sequences (shift, add, lea).
 */
#include "base/common.h"
#include "base/compat.h"
#include "base/debug.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include "code/backend/passes/verify/loop.h"
#include <limits.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool nyr_strength_trace_enabled(void) {
  return ny_dbg_is_enabled(NY_DBG_HEURISTIC) || ny_trace_enabled("NY_TRACE_SR");
}

/*
 * Value analysis can conservatively drop a singleton after loop motion even
 * though SSA still has an explicit CONST/COPY definition.  Strength
 * reduction runs late enough that this is common for loop invariant
 * divisors.  Recover the syntactic constant instead of leaving an expensive
 * hardware divide behind.  SSA has one definition per value, so the bounded
 * walk is unambiguous and does not require dominance assumptions.
 */
static bool nyr_strength_recover_const(const nyr_func_t *f,
                                       const nyr_value_fact_t *facts,
                                       int fact_count, int value,
                                       int64_t *out) {
  for (int depth = 0;
       f && out && value >= 0 && value < f->next_value && depth < 32; ++depth) {
    if (value < fact_count && nyr_value_fact_singleton(&facts[value], out))
      return true;
    const nyr_inst_t *definition = NULL;
    for (size_t i = 0; i < f->len; ++i) {
      if (f->data[i].dst == value) {
        definition = &f->data[i];
        break;
      }
    }
    if (!definition)
      return false;
    if (definition->op == NYIR_CONST_I64) {
      *out = definition->imm;
      return true;
    }
    if (definition->op != NYIR_COPY)
      return false;
    value = definition->a;
  }
  return false;
}

/*
 * max(0, x / 2^k) == max(0, x >> k): the two roundings differ only for
 * negative x, where both quotients are nonpositive. The comparison must
 * itself be private to the clamp, as it can distinguish negative from zero.
 */
static size_t nyr_strength_zero_clamp(const nyr_func_t *f,
                                      const nyr_value_fact_t *facts,
                                      int fact_count, const int *uses,
                                      size_t div) {
  int q = f->data[div].dst;
  if (q < 0 || q >= fact_count || uses[q] != 2 || div + 2 >= f->len)
    return SIZE_MAX;
  const nyr_inst_t *cmp = &f->data[div + 1];
  const nyr_inst_t *sel = &f->data[div + 2];
  if (cmp->op != NYIR_CMP_I64 || cmp->a != q || cmp->dst < 0 ||
      (cmp->flags & NYIR_INST_F_ASSUME) || cmp->dst >= fact_count ||
      uses[cmp->dst] != 1 || sel->op != NYIR_SELECT_I64 || sel->a != cmp->dst)
    return SIZE_MAX;
  int zero = cmp->b;
  bool negative_arm = cmp->cmp == NYIR_CMP_LT || cmp->cmp == NYIR_CMP_LE;
  bool positive_arm = cmp->cmp == NYIR_CMP_GT || cmp->cmp == NYIR_CMP_GE;
  if ((!negative_arm || sel->b != zero || sel->c != q) &&
      (!positive_arm || sel->b != q || sel->c != zero))
    return SIZE_MAX;
  int64_t value;
  return nyr_strength_recover_const(f, facts, fact_count, zero, &value) &&
                 value == 0
             ? div + 1
             : SIZE_MAX;
}

typedef struct {
  nyr_scalar_class_t scalar_class;
  uint8_t semantic_ownership;
  bool semantic_mutable;
  nyr_debug_loc_t debug;
  nyr_range_t range;
} nyr_strength_result_metadata_t;

static nyr_strength_result_metadata_t
nyr_strength_result_metadata(const nyr_inst_t *in) {
  return (nyr_strength_result_metadata_t){
      .scalar_class = in->scalar_class,
      .semantic_ownership = in->semantic_ownership,
      .semantic_mutable = in->semantic_mutable,
      .debug = in->debug,
      .range = in->range};
}

static void
nyr_strength_apply_result_metadata(nyr_inst_t *in,
                                   nyr_strength_result_metadata_t metadata) {
  in->scalar_class = metadata.scalar_class;
  in->semantic_ownership = metadata.semantic_ownership;
  in->semantic_mutable = metadata.semantic_mutable;
  in->debug = metadata.debug;
  in->range = metadata.range;
  /*
   * The old opcode's alias fact is not a proof for its replacement.
   */
  in->alias_class = 0;
}

static int nyr_strength_root_copy(const nyr_func_t *f, const int *defs,
                                  int value) {
  return nyr_strip_copy_chain(f, defs, value, 32);
}

static bool nyr_strength_const_value(const nyr_func_t *f, const int *defs,
                                     const nyr_value_fact_t *facts, int value,
                                     int64_t *out) {
  if (!f || !defs || !facts || !out || value < 0 || value >= f->next_value)
    return false;
  value = nyr_strength_root_copy(f, defs, value);
  if (value < 0 || value >= f->next_value)
    return false;
  return nyr_value_fact_singleton(&facts[value], out);
}

static void nyr_strength_count_uses(const nyr_func_t *f, int *uses) {
  if (!f || !uses)
    return;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    const int operands[] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < sizeof(operands) / sizeof(operands[0]); ++k)
      if (operands[k] >= 0 && operands[k] < f->next_value)
        uses[operands[k]]++;
    if (in->op == NYIR_CALL && in->extra_args)
      for (size_t k = 0; k < in->extra_args_len; ++k)
        if (in->extra_args[k] >= 0 && in->extra_args[k] < f->next_value)
          uses[in->extra_args[k]]++;
    if (in->op == NYIR_PHI && in->phi_incoming)
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        if (in->phi_incoming[k].value >= 0 &&
            in->phi_incoming[k].value < f->next_value)
          uses[in->phi_incoming[k].value]++;
  }
}

/*
 * Prove that `value` reaches `root` only through single-use COPYs. This lets
 * the combiner replace a nested arithmetic chain without leaving its original
 * intermediate work live for another consumer.
 */
static bool nyr_strength_single_use_copy_path(const nyr_func_t *f,
                                              const int *defs, const int *uses,
                                              int value, int root) {
  if (!f || !defs || !uses || value < 0 || root < 0)
    return false;
  for (int depth = 0; depth < 32; ++depth) {
    if (value < 0 || value >= f->next_value || uses[value] != 1)
      return false;
    if (value == root)
      return true;
    int di = defs[value];
    if (di < 0 || (size_t)di >= f->len || f->data[di].dst != value ||
        f->data[di].op != NYIR_COPY)
      return false;
    value = f->data[di].a;
  }
  return false;
}

/*
 * A reassociated expression is allowed to lose its intermediate operations
 * during DCE.  Only unflagged, payload-free wrapping arithmetic/copies can be
 * dropped in this way (in particular, not an overflow-checked operation).
 */
static bool nyr_strength_scaled_pure(const nyr_inst_t *in) {
  return in && nyr_inst_payload_free(in) && !in->flags &&
         nyr_inst_effects(in) == NYIR_EFFECT_NONE &&
         !in->semantic_ownership && !in->semantic_mutable &&
         (in->scalar_class == NYIR_SCALAR_UNKNOWN ||
          in->scalar_class == NYIR_SCALAR_I64_RAW);
}

static bool nyr_strength_scaled_copy_path(const nyr_func_t *f,
                                          const int *defs, int value,
                                          int root) {
  for (int depth = 0; f && defs && depth < 32; ++depth) {
    if (value == root)
      return true;
    if (value < 0 || value >= f->next_value || defs[value] < 0 ||
        (size_t)defs[value] >= f->len)
      return false;
    const nyr_inst_t *copy = &f->data[defs[value]];
    if (copy->op != NYIR_COPY || !nyr_strength_scaled_pure(copy))
      return false;
    value = copy->a;
  }
  return false;
}

static bool nyr_strength_scaled_dominates(const nyr_func_t *f,
                                          const nyr_cfg_t *cfg,
                                          const int *defs, int value,
                                          size_t use) {
  if (!f || !cfg || !defs || value < 0 || value >= f->next_value ||
      defs[value] < 0 || (size_t)defs[value] >= f->len || use >= f->len)
    return false;
  size_t def = (size_t)defs[value];
  size_t def_block = cfg->inst_block[def];
  size_t use_block = cfg->inst_block[use];
  if (!cfg->reachable[use_block])
    return false;
  return def_block == use_block ? def < use
                                : nyr_cfg_dominates(cfg, def_block, use_block);
}

/*
 * Collapse `(x +/- c) * 2^k + x` to `x * (2^k + 1) +/- 2^k*c`, k=1..3,
 * and distribute single-use `(x + c) << s`, s=1..3, into
 * `(x << s) + (c << s)`. Both identities hold modulo 2^64.
 */
static bool nyr_strength_combine_scaled_add(nyr_func_t *f) {
  if (!f || f->next_value <= 0)
    return true;
  static _Atomic int no_dist_shift = -1;
  if (no_dist_shift < 0) {
    const char *env = getenv("NYTRIX_NO_STRENGTH_DIST_SHIFT");
    no_dist_shift = env && *env && strcmp(env, "0") != 0;
  }
  const char *disable_ext = getenv("NYTRIX_NO_STRENGTH_SCALED_ADD_EXT");
  bool scaled_ext = !disable_ext || !*disable_ext ||
                    strcmp(disable_ext, "0") == 0;
  /*
   * The opt-out restores the original matcher and its iteration budget.
   */
  for (size_t round = 0;
       round < (scaled_ext ? 8u : (no_dist_shift ? 1u : 64u)); ++round) {
    size_t value_count = (size_t)f->next_value;
    int *defs = nyr_build_defs(f);
    int *uses = calloc(value_count, sizeof(*uses));
    nyr_value_fact_t *facts = calloc(value_count, sizeof(*facts));
    if (!defs || !uses || !facts ||
        !nyr_analyze_values(f, facts, value_count, NULL, 0)) {
      free(defs);
      free(uses);
      free(facts);
      return false;
    }
    nyr_strength_count_uses(f, uses);
    nyr_cfg_t cfg = {0};
    bool have_cfg = false;
    bool rewrote = false;
    /*
     * Preserve profitable scaled-add patterns before distributing their
     * producer shift: a distribution can obscure an adjacent x*3/5/9 LEA.
     * Batch independent shift distributions in the extended mode. The former
     * one-rewrite-per-round policy spent its eight rounds on the first eight
     * offsets in records, leaving a ninth `(index + 1) << 3` intact. That
     * changed address CSE and introduced an extra LEA on the common path.
     * Walking backwards keeps every earlier definition and its use count at
     * the original index, even as later SHLs grow by three instructions; it
     * also bounds value analysis to the original eight rounds. The opt-out
     * retains the old forward, single-rewrite behavior exactly.
     */
    for (int phase = 0; phase < (no_dist_shift ? 1 : 2) && !rewrote; ++phase) {
      size_t original_len = f->len;
      bool batch_shifts = scaled_ext && phase == 1;
      for (size_t cursor = 0; cursor < original_len; ++cursor) {
        size_t i = batch_shifts ? original_len - cursor - 1 : cursor;
        nyr_inst_t *sum = &f->data[i];
        /*
         * Raw C frontends express array element addresses as pointer-offset
         * shifts. Distributing an addend across those shifts changes the
         * shape recognized by the current loop vectorizer's alias analysis.
         * Until that analysis proves the transformed access safe, leave raw
         * C address calculations intact (the original scalar form remains
         * semantically exact and enables normal vectorization decisions).
         */
        if (phase == 1 && !f->untagged_values &&
            sum->op == NYIR_SHL_I64 && sum->dst >= 0 &&
            sum->a >= 0 && sum->b >= 0) {
          int64_t shift = 0;
          if (nyr_strength_const_value(f, defs, facts, sum->b, &shift) &&
              shift >= 1 && shift <= 3) {
            int plus_root = nyr_strength_root_copy(f, defs, sum->a);
            int plus_di = plus_root >= 0 && plus_root < f->next_value
                              ? defs[plus_root]
                              : -1;
            if (plus_di >= 0 && (size_t)plus_di < i &&
                f->data[plus_di].op == NYIR_ADD_I64 &&
                nyr_strength_single_use_copy_path(f, defs, uses, sum->a,
                                                  plus_root) &&
                uses[plus_root] == 1) {
              const nyr_inst_t *plus = &f->data[plus_di];
              int plus_ops[2] = {plus->a, plus->b};
              for (int constant_side = 0; constant_side < 2; ++constant_side) {
                int64_t addend = 0, other_const = 0;
                if (!nyr_strength_const_value(
                        f, defs, facts, plus_ops[constant_side], &addend) ||
                    addend == 0)
                  continue;
                int x = nyr_strength_root_copy(f, defs,
                                               plus_ops[1 - constant_side]);
                if (x < 0 || x >= f->next_value ||
                    nyr_strength_const_value(f, defs, facts, x, &other_const) ||
                    f->next_value > INT_MAX - 3)
                  continue;
                uint64_t bits = (uint64_t)addend << (unsigned)shift;
                int64_t shifted_addend;
                memcpy(&shifted_addend, &bits, sizeof(shifted_addend));
                int old_dst = sum->dst;
                nyr_strength_result_metadata_t metadata =
                    nyr_strength_result_metadata(sum);
                nyr_strength_result_metadata_t plus_meta =
                    nyr_strength_result_metadata(plus);
                int shift_val = f->next_value;
                int shifted_x = f->next_value + 1;
                int shifted_c = f->next_value + 2;
                if (!nir_ensure_inst_space(f, 3)) {
                  nyr_cfg_free(&cfg);
                  free(defs);
                  free(uses);
                  free(facts);
                  return false;
                }
                f->next_value += 3;
                memmove(&f->data[i + 4], &f->data[i + 1],
                        (f->len - i - 1) * sizeof(*f->data));
                f->len += 3;
                f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                          .dst = shift_val,
                                          .a = -1,
                                          .b = -1,
                                          .c = -1,
                                          .d = -1,
                                          .e = -1,
                                          .f = -1,
                                          .imm = shift,
                                          .range = {.has_min = true,
                                                    .has_max = true,
                                                    .min = shift,
                                                    .max = shift}};
                f->data[i + 1] = (nyr_inst_t){.op = NYIR_SHL_I64,
                                              .dst = shifted_x,
                                              .a = x,
                                              .b = shift_val,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1,
                                              .effects = NYIR_EFFECT_NONE};
                nyr_strength_apply_result_metadata(&f->data[i + 1], plus_meta);
                f->data[i + 1].range = (nyr_range_t){0};
                f->data[i + 2] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                              .dst = shifted_c,
                                              .a = -1,
                                              .b = -1,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1,
                                              .imm = shifted_addend,
                                              .range = {.has_min = true,
                                                        .has_max = true,
                                                        .min = shifted_addend,
                                                        .max = shifted_addend}};
                f->data[i + 3] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                              .dst = old_dst,
                                              .a = shifted_x,
                                              .b = shifted_c,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1,
                                              .effects = NYIR_EFFECT_NONE};
                nyr_strength_apply_result_metadata(&f->data[i + 3], metadata);
                rewrote = true;
                break;
              }
            }
          }
          if (rewrote && !batch_shifts)
            break;
          continue;
        }
        if (phase != 0)
          continue;
        if (sum->op != NYIR_ADD_I64 || sum->dst < 0 || sum->a < 0 ||
            sum->b < 0 ||
            (scaled_ext && !nyr_strength_scaled_pure(sum)))
          continue;

        int final_ops[2] = {sum->a, sum->b};
        bool matched = false;
        int x = -1;
        int64_t scaled_addend = 0, scale = 0;
        int scaled_def_idx = -1, plus_def_idx = -1;
        bool subtract_addend = false;
        for (int side = 0; side < 2 && !matched; ++side) {
          int scaled_value = final_ops[side];
          int other_value = final_ops[1 - side];
          int scaled_root = nyr_strength_root_copy(f, defs, scaled_value);
          int other_root = nyr_strength_root_copy(f, defs, other_value);
          if (scaled_root < 0 || scaled_root >= f->next_value ||
              other_root < 0 || other_root >= f->next_value)
            continue;
          int scaled_di = defs[scaled_root];
          if (scaled_di < 0 || (size_t)scaled_di >= i)
            continue;
          const nyr_inst_t *scaled = &f->data[scaled_di];
          int plus_value = -1;
          int64_t factor = 0;
          int64_t cand_scale = 0;
          if (scaled->op == NYIR_SHL_I64 &&
              nyr_strength_const_value(f, defs, facts, scaled->b, &factor) &&
              (factor == 1 ||
               ((scaled_ext || !no_dist_shift) &&
                (factor == 2 || factor == 3)))) {
            plus_value = scaled->a;
            cand_scale = INT64_C(1) << (unsigned)factor;
          } else if (scaled->op == NYIR_MUL_I64 &&
                     nyr_strength_const_value(f, defs, facts, scaled->b,
                                              &factor) &&
                     (factor == 2 ||
                      ((scaled_ext || !no_dist_shift) &&
                       (factor == 4 || factor == 8)))) {
            plus_value = scaled->a;
            cand_scale = factor;
          } else if (scaled->op == NYIR_MUL_I64 &&
                     nyr_strength_const_value(f, defs, facts, scaled->a,
                                              &factor) &&
                     (factor == 2 ||
                      ((scaled_ext || !no_dist_shift) &&
                       (factor == 4 || factor == 8)))) {
            plus_value = scaled->b;
            cand_scale = factor;
          }
          int plus_root = nyr_strength_root_copy(f, defs, plus_value);
          if (plus_root < 0 || plus_root >= f->next_value || other_root < 0 ||
              other_root >= f->next_value)
            continue;
          int plus_di = defs[plus_root];
          if (plus_di < 0 || (size_t)plus_di >= (size_t)scaled_di ||
              (size_t)plus_di >= f->len || (size_t)scaled_di >= f->len ||
              (f->data[plus_di].op != NYIR_ADD_I64 &&
               (!scaled_ext || f->data[plus_di].op != NYIR_SUB_I64)))
            continue;
          const nyr_inst_t *plus = &f->data[plus_di];
          if (scaled_ext &&
              (!nyr_strength_scaled_pure(scaled) ||
               !nyr_strength_scaled_pure(plus) ||
               !nyr_strength_scaled_copy_path(f, defs, scaled_value,
                                              scaled_root) ||
               !nyr_strength_scaled_copy_path(f, defs, plus_value,
                                              plus_root) ||
               !nyr_strength_scaled_copy_path(f, defs, other_value,
                                              other_root)))
            continue;
          int plus_ops[2] = {plus->a, plus->b};
          for (int constant_side = 0; constant_side < 2; ++constant_side) {
            int64_t addend = 0;
            if (plus->op == NYIR_SUB_I64 && constant_side != 1)
              continue; /* c - x is not x - c. */
            if (!nyr_strength_const_value(f, defs, facts,
                                          plus_ops[constant_side], &addend))
              continue;
            int candidate_x =
                nyr_strength_root_copy(f, defs, plus_ops[1 - constant_side]);
            if (candidate_x != other_root)
              continue;
            if (!nyr_strength_single_use_copy_path(f, defs, uses, scaled_value,
                                                   scaled_root) ||
                !nyr_strength_single_use_copy_path(f, defs, uses, plus_value,
                                                   plus_root) ||
                uses[scaled_root] != 1 || uses[plus_root] != 1)
              continue;
            if (scaled_ext) {
              if (!have_cfg) {
                if (!nyr_cfg_build(f, &cfg)) {
                  nyr_cfg_free(&cfg);
                  free(defs);
                  free(uses);
                  free(facts);
                  return false;
                }
                have_cfg = true;
              }
              if (!nyr_strength_scaled_dominates(f, &cfg, defs, candidate_x,
                                                  (size_t)plus_di) ||
                  !nyr_strength_scaled_dominates(f, &cfg, defs, plus_root,
                                                  (size_t)scaled_di) ||
                  !nyr_strength_scaled_dominates(f, &cfg, defs, scaled_root,
                                                  i) ||
                  !nyr_strength_scaled_dominates(f, &cfg, defs, candidate_x,
                                                  i))
                continue;
            }
            uint64_t bits = (uint64_t)addend * (uint64_t)cand_scale;
            memcpy(&scaled_addend, &bits, sizeof(scaled_addend));
            x = candidate_x;
            scale = cand_scale;
            scaled_def_idx = scaled_di;
            plus_def_idx = plus_di;
            subtract_addend = plus->op == NYIR_SUB_I64;
            matched = true;
            break;
          }
        }
        if (!matched || x < 0 || scale <= 0 || scaled_def_idx < 0 ||
            plus_def_idx < 0 ||
            f->next_value > INT_MAX - 3)
          continue;

        int old_dst = sum->dst;
        nyr_strength_result_metadata_t metadata =
            nyr_strength_result_metadata(sum);
        int64_t combined_factor = scale + 1;
        int multiply_by_k = f->next_value;
        int k_const = f->next_value + 1;
        int scaled_c = f->next_value + 2;
        if (!nir_ensure_inst_space(f, 3)) {
          nyr_cfg_free(&cfg);
          free(defs);
          free(uses);
          free(facts);
          return false;
        }
        f->next_value += 3;
        memmove(&f->data[i + 4], &f->data[i + 1],
                (f->len - i - 1) * sizeof(*f->data));
        f->len += 3;
        f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                  .dst = k_const,
                                  .a = -1,
                                  .b = -1,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .imm = combined_factor,
                                  .range = {.has_min = true,
                                            .has_max = true,
                                            .min = combined_factor,
                                            .max = combined_factor}};
        f->data[i + 1] = (nyr_inst_t){.op = NYIR_MUL_I64,
                                      .dst = multiply_by_k,
                                      .a = x,
                                      .b = k_const,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .effects = NYIR_EFFECT_NONE};
        nyr_strength_apply_result_metadata(
            &f->data[i + 1],
            nyr_strength_result_metadata(&f->data[scaled_def_idx]));
        f->data[i + 1].range = (nyr_range_t){0};
        f->data[i + 2] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                      .dst = scaled_c,
                                      .a = -1,
                                      .b = -1,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .imm = scaled_addend,
                                      .range = {.has_min = true,
                                                .has_max = true,
                                                .min = scaled_addend,
                                                .max = scaled_addend}};
        f->data[i + 3] = (nyr_inst_t){.op = subtract_addend ? NYIR_SUB_I64
                                                           : NYIR_ADD_I64,
                                      .dst = old_dst,
                                      .a = multiply_by_k,
                                      .b = scaled_c,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .effects = NYIR_EFFECT_NONE};
        nyr_strength_apply_result_metadata(&f->data[i + 3], metadata);
        if (nyr_strength_trace_enabled())
          ny_dbg_heuristic_event("STRENGTH_REDUCE",
                                 "accept reassociation @%zu dst=v%d: (v%d %c "
                                 "c)*%lld + v%d -> %lld*v%d %c %lld*c",
                                 i, old_dst, x, subtract_addend ? '-' : '+',
                                 (long long)scale, x,
                                 (long long)combined_factor, x,
                                 subtract_addend ? '-' : '+', (long long)scale);
        rewrote = true;
        break; /* defs/use counts index the pre-rewrite instruction stream. */
      }
    }
    nyr_cfg_free(&cfg);
    free(defs);
    free(uses);
    free(facts);
    if (!rewrote)
      break;
  }
  return true;
}

/*
 * Strength reduction: multiply/divide by known power-of-2
 *
 * x * 2^n  →  x << n
 * x / 2^n  →  x >> n  (only with a proven non-negative dividend; otherwise
 * preserve signed truncation semantics with the original division)
 * x % 2^n  →  x & (2^n - 1)  (for unsigned / non-negative)
 *
 * This is a single-pass peephole that runs AFTER const_fold has
 * propagated constants, so most multiplications by literal powers
 * already have CONST_I64 as operand b.
 */

static nyr_inst_t sr_make_inst(nyr_op_t op, int dst, int a, int b,
                               int64_t imm) {
  nyr_inst_t out = {.op = op,
                    .dst = dst,
                    .a = a,
                    .b = b,
                    .c = -1,
                    .d = -1,
                    .e = -1,
                    .f = -1,
                    .imm = imm};
  out.effects = nyr_inst_effects(&out);
  return out;
}

/*
 * Replace a nonnegative affine remainder inside a counted loop with a
 * bounded residue recurrence.  In contrast to carrying the reciprocal
 * product, this needs no multiply or shift in the loop.  Only handle an
 * exact single-IV form and a private dividend expression.
 *
 * The dividend may also be `y * (c*iv + k)` with y invariant in the loop
 * and proven to lie in [0, ymax] (qrsyndrome's `(j * p) % 255`, j an outer
 * induction variable). The seed and stride are then `(y*start) % d` and
 * `(y*delta) % d`, computed once in the preheader; every product must be
 * nonnegative and fit in i64. NYTRIX_NO_SR_SCALED_REMAINDER=1 keeps the
 * multiply.
 */
static int sr_affine_remainder_once(nyr_func_t *f) {
  bool has_mod = false, has_phi = false;
  for (size_t i = 0; i < f->len; ++i) {
    has_mod |= f->data[i].op == NYIR_MOD_I64;
    has_phi |= f->data[i].op == NYIR_PHI;
  }
  if (!has_mod || !has_phi || f->next_value > INT_MAX - 8)
    return 0;
  nyr_cfg_t cfg = {0};
  nyr_scev_info_t info = {0};
  int *defs = nyr_build_defs(f);
  int *uses = calloc((size_t)f->next_value, sizeof(*uses));
  nyr_value_fact_t *facts = calloc((size_t)f->next_value, sizeof(*facts));
  int result = 0;
  if (!defs || !uses || !facts || !nyr_cfg_build(f, &cfg) ||
      !nyr_analyze_values(f, facts, (size_t)f->next_value, NULL, 0) ||
      !nyr_scev_analyze_with_cfg(f, &info, &cfg, defs, NULL)) {
    result = -1;
    goto done;
  }
  nyr_strength_count_uses(f, uses);
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *mod = &f->data[i];
    int64_t d;
    if (mod->op != NYIR_MOD_I64 || mod->a < 0 || mod->dst < 0 ||
        mod->a >= f->next_value || uses[mod->a] != 1 ||
        !nyr_const_i64(f, defs, mod->b, &d) || d <= 1 || d > INT32_MAX ||
        ((uint64_t)d & ((uint64_t)d - 1)) == 0)
      continue;
    nyr_scev_affine_t a;
    int scale = -1; /* loop-invariant multiplier y, or -1 */
    int64_t scale_max = 0;
    int addend = -1; /* loop-invariant nonnegative addend, or -1 */
    int64_t addend_max = 0;
    /*
     * Both operand orders of `x * y`; each loop picks the one whose x is
     * its own induction variable.
     */
    nyr_scev_affine_t cand_a[2];
    int cand_y[2] = {-1, -1};
    int64_t cand_max[2] = {0, 0};
    bool is_addend_form = false;
    if (!nyr_scev_affine_at_cfg(f, &info, defs, &cfg, mod->a, i, &a) ||
        a.iv[0] < 0 || a.iv[1] >= 0 || a.coefficient[0] == 0 ||
        a.range.min < 0) {
      static _Atomic int no_scaled = -1;
      if (no_scaled < 0) {
        const char *env = getenv("NYTRIX_NO_SR_SCALED_REMAINDER");
        no_scaled = env && *env && strcmp(env, "0") != 0;
      }
      const nyr_inst_t *def = defs[mod->a] >= 0 ? &f->data[defs[mod->a]] : NULL;
      if (no_scaled || !def || def->a < 0 || def->b < 0 || def->c >= 0 ||
          def->flags)
        continue;
      if (def->op == NYIR_MUL_I64) {
        bool found = false;
        for (int side = 0; side < 2; ++side) {
          int x = side ? def->b : def->a, y = side ? def->a : def->b;
          nyr_scev_affine_t ya;
          if (y < 0 || y >= f->next_value || defs[y] < 0 ||
              !nyr_scev_affine_at_cfg(f, &info, defs, &cfg, x, i, &a) ||
              a.iv[0] < 0 || a.iv[1] >= 0 || a.coefficient[0] == 0 ||
              !nyr_scev_affine_at_cfg(f, &info, defs, &cfg, y, i, &ya) ||
              !ya.range.has_min || !ya.range.has_max || ya.range.min < 0 ||
              ya.range.max <= 0)
            continue;
          cand_a[side] = a;
          cand_y[side] = y;
          cand_max[side] = ya.range.max;
          found = true;
        }
        if (!found)
          continue;
        scale = -2; /* resolved per loop below */
      } else if (def->op == NYIR_ADD_I64) {
        bool found = false;
        for (int side = 0; side < 2; ++side) {
          int x = side ? def->b : def->a, y = side ? def->a : def->b;
          nyr_scev_affine_t xa, ya;
          if (y < 0 || y >= f->next_value || defs[y] < 0 ||
              !nyr_scev_affine_at_cfg(f, &info, defs, &cfg, x, i, &xa) ||
              xa.iv[0] < 0 || xa.iv[1] >= 0 || xa.coefficient[0] == 0)
            continue;
          int64_t ymax = -1;
          if (facts[y].range.has_min && facts[y].range.min >= 0 &&
              facts[y].range.has_max && facts[y].range.max >= 0) {
            ymax = facts[y].range.max;
          } else if (nyr_scev_affine_at_cfg(f, &info, defs, &cfg, y, i, &ya) &&
                     ya.range.has_min && ya.range.min >= 0 &&
                     ya.range.has_max && ya.range.max >= 0) {
            ymax = ya.range.max;
          }
          if (ymax < 0)
            continue;
          cand_a[side] = xa;
          cand_y[side] = y;
          cand_max[side] = ymax;
          found = true;
        }
        if (!found)
          continue;
        is_addend_form = true;
        addend = -2; /* resolved per loop below */
      } else {
        continue;
      }
    }
    bool scaled_form = scale == -2;
    bool add_form = is_addend_form && addend == -2;
    for (size_t j = 0; j < info.count; ++j) {
      const nyr_scev_loop_t *loop = &info.loops[j];
      if (scaled_form || add_form) {
        int pick = cand_y[0] >= 0 && cand_a[0].iv[0] == loop->iv   ? 0
                   : cand_y[1] >= 0 && cand_a[1].iv[0] == loop->iv ? 1
                                                                   : -1;
        if (pick < 0)
          continue;
        a = cand_a[pick];
        if (scaled_form) {
          scale = cand_y[pick];
          scale_max = cand_max[pick];
        } else {
          addend = cand_y[pick];
          addend_max = cand_max[pick];
        }
      }
      bool trip_ok = loop->trip_count_known && loop->trip_count >= 8 &&
                     loop->trip_count <= INT32_MAX;
      bool dynamic_trip_ok = false;
      if (!trip_ok && !scaled_form && !add_form && !loop->trip_count_known &&
          loop->init_is_const && loop->init >= 0 && loop->step > 0 &&
          a.coefficient[0] > 0 && a.constant >= 0 &&
          a.constant <= INT64_MAX - loop->step) {
        /*
         * Allow dynamic-trip cyclic remainder when the dividend itself is
         * proven nonnegative (either via facts or non-wrapping flag).
         */
        const nyr_inst_t *ad =
            defs[mod->a] >= 0 ? &f->data[defs[mod->a]] : NULL;
        bool mod_a_nonneg =
            facts[mod->a].range.has_min && facts[mod->a].range.min >= 0;
        bool mod_a_nowrap = ad && (ad->flags & NYIR_INST_F_NO_OVERFLOW);
        if (mod_a_nonneg || mod_a_nowrap)
          dynamic_trip_ok = true;
      }
      if (loop->iv != a.iv[0] || !loop->init_is_const ||
          (!trip_ok && !dynamic_trip_ok))
        continue;
      size_t h = loop->header_block, l = loop->latch_block,
             p = loop->preheader_block, b = cfg.inst_block[i];
      if (h >= cfg.block_count || l >= cfg.block_count ||
          p >= cfg.block_count || b == h || h == l || p == l || p == h ||
          cfg.block_label[h] < 0 || cfg.block_label[l] < 0 ||
          cfg.pred_offsets[h + 1] - cfg.pred_offsets[h] != 2 ||
          cfg.succ_offsets[p + 1] - cfg.succ_offsets[p] != 1 ||
          cfg.succ_blocks[cfg.succ_offsets[p]] != h ||
          cfg.succ_offsets[l + 1] - cfg.succ_offsets[l] != 1 ||
          cfg.succ_blocks[cfg.succ_offsets[l]] != h)
        continue;
      bool *members = calloc(cfg.block_count, sizeof(*members));
      if (!members) {
        result = -1;
        goto done;
      }
      bool inside = nyr_cfg_natural_loop_blocks(&cfg, l, h, members,
                                                cfg.block_count) && members[b];
      /*
       * The multiplier/addend is computed before the loop and dominates it.
       */
      int inv_v = scale >= 0 ? scale : addend;
      bool inv_ok =
          inv_v < 0 ||
          (!members[cfg.inst_block[(size_t)defs[inv_v]]] &&
           nyr_cfg_dominates(&cfg, cfg.inst_block[(size_t)defs[inv_v]], p));
      free(members);
      if (!inside || !inv_ok)
        continue;
      /*
       * Signed remainder agrees with a positive residue only when the
       * dividend is nonnegative.  Check both endpoints without overflow.
       */
      ny_i128 start = (ny_i128)a.coefficient[0] * loop->init + a.constant;
      ny_i128 delta = (ny_i128)a.coefficient[0] * loop->step;
      if (start < 0 || start > INT64_MAX || delta < INT64_MIN ||
          delta > INT64_MAX)
        continue;
      if (!dynamic_trip_ok) {
        ny_i128 last = start + delta * (loop->trip_count - 1);
        if (last < 0 || last > INT64_MAX)
          continue;
        if (scale >= 0) {
          /*
           * Every y * (c*iv + k) in [0, INT64_MAX], including y * delta.
           */
          ny_i128 hi = last > start ? last : start;
          ny_i128 ad = delta < 0 ? -delta : delta;
          if (delta < 0 || (ny_i128)scale_max * hi > INT64_MAX ||
              (ny_i128)scale_max * ad > INT64_MAX)
            continue;
        }
        if (addend >= 0) {
          ny_i128 hi = last > start ? last : start;
          if ((ny_i128)addend_max + hi > INT64_MAX)
            continue;
        }
      }
      int64_t step = (int64_t)delta % d;
      if (step < 0)
        step += d;
      if (!step && scale < 0 && addend < 0)
        continue;
      size_t pre_at = nyr_block_last_non_nop(f, &cfg, p);
      if (pre_at > cfg.block_start[p]) {
        nyr_op_t tail = f->data[pre_at - 1].op;
        if (tail == NYIR_BR)
          --pre_at;
        else if (tail == NYIR_BR_IF || tail == NYIR_RET)
          continue;
      }
      size_t latch_at = nyr_block_last_non_nop(f, &cfg, l);
      if (latch_at <= cfg.block_start[l] ||
          f->data[latch_at - 1].op != NYIR_BR)
        continue;
      --latch_at;
      size_t phi_at = cfg.block_start[h];
      if (f->data[phi_at].op != NYIR_LABEL)
        continue;
      ++phi_at;
      while (phi_at < cfg.block_end[h] &&
             (f->data[phi_at].op == NYIR_PHI || f->data[phi_at].op == NYIR_NOP))
        ++phi_at;
      /*
       * Preallocate everything before mutating the function.
       */
      nyr_phi_incoming_t *inc = malloc(2 * sizeof(*inc));
      if (!inc || !nir_ensure_inst_space(f, 12)) {
        free(inc);
        result = -1;
        goto done;
      }
      int seed = f->next_value++, stride = f->next_value++,
          divisor = f->next_value++;
      int residue = f->next_value++, sum = f->next_value++,
          wrapped = f->next_value++;
      int cmp = f->next_value++, next = f->next_value++;
      nyr_inst_t pre[7];
      size_t pre_count = 3;
      if (scale < 0 && addend < 0) {
        pre[0] = sr_make_inst(NYIR_CONST_I64, seed, -1, -1, (int64_t)(start % d));
        pre[1] = sr_make_inst(NYIR_CONST_I64, stride, -1, -1, step);
        pre[2] = sr_make_inst(NYIR_CONST_I64, divisor, -1, -1, d);
      } else if (addend >= 0) {
        if (start == 0 && addend_max < d) {
          seed = addend;
          pre[0] = sr_make_inst(NYIR_CONST_I64, stride, -1, -1, step);
          pre[1] = sr_make_inst(NYIR_CONST_I64, divisor, -1, -1, d);
          pre[0].scalar_class = pre[1].scalar_class = NYIR_SCALAR_I64_RAW;
          pre_count = 2;
        } else {
          int c_start = f->next_value++, init_sum = f->next_value++;
          pre[0] = sr_make_inst(NYIR_CONST_I64, stride, -1, -1, step);
          pre[1] = sr_make_inst(NYIR_CONST_I64, divisor, -1, -1, d);
          pre[2] = sr_make_inst(NYIR_CONST_I64, c_start, -1, -1, (int64_t)start);
          pre[3] = sr_make_inst(NYIR_ADD_I64, init_sum, addend, c_start, 0);
          pre[4] = sr_make_inst(NYIR_MOD_I64, seed, init_sum, divisor, 0);
          for (size_t k = 0; k < 5; ++k)
            pre[k].scalar_class = NYIR_SCALAR_I64_RAW;
          pre_count = 5;
        }
      } else {
        int c_start = f->next_value++, c_delta = f->next_value++;
        int prod_start = f->next_value++, prod_delta = f->next_value++;
        pre[0] = sr_make_inst(NYIR_CONST_I64, divisor, -1, -1, d);
        pre[1] = sr_make_inst(NYIR_CONST_I64, c_start, -1, -1, (int64_t)start);
        pre[2] = sr_make_inst(NYIR_CONST_I64, c_delta, -1, -1, (int64_t)delta);
        pre[3] = sr_make_inst(NYIR_MUL_I64, prod_start, scale, c_start, 0);
        pre[4] = sr_make_inst(NYIR_MOD_I64, seed, prod_start, divisor, 0);
        pre[5] = sr_make_inst(NYIR_MUL_I64, prod_delta, scale, c_delta, 0);
        pre[6] = sr_make_inst(NYIR_MOD_I64, stride, prod_delta, divisor, 0);
        for (size_t k = 0; k < 7; ++k)
          pre[k].scalar_class = NYIR_SCALAR_I64_RAW;
        pre_count = 7;
      }
      inc[0] = (nyr_phi_incoming_t){.predecessor_label = cfg.block_label[p],
                                    .value = seed};
      inc[1] = (nyr_phi_incoming_t){.predecessor_label = cfg.block_label[l],
                                    .value = next};
      nyr_inst_t phi = sr_make_inst(NYIR_PHI, residue, -1, -1, 0);
      phi.phi_incoming = inc;
      phi.phi_incoming_len = 2;
      phi.scalar_class = f->data[i].scalar_class;
      phi.range = (nyr_range_t){.has_min = true, .min = 0,
                                .has_max = true, .max = d - 1};
      nyr_inst_t updates[] = {
          sr_make_inst(NYIR_ADD_I64, sum, residue, stride, 0),
          sr_make_inst(NYIR_SUB_I64, wrapped, sum, divisor, 0),
          sr_make_inst(NYIR_CMP_I64, cmp, sum, divisor, 0),
          sr_make_inst(NYIR_SELECT_I64, next, cmp, wrapped, 0)};
      updates[2].cmp = NYIR_CMP_GE;
      updates[3].c = sum;
      updates[3].scalar_class = phi.scalar_class;
      updates[3].range = phi.range;
      nir_make_copy(&f->data[i], residue);
      /*
       * Insert from the end so all original CFG indices remain valid.
       */
      struct {
        size_t at, count;
        nyr_inst_t *inst;
      } inserts[] = {
          {pre_at, pre_count, pre}, {phi_at, 1, &phi}, {latch_at, 4, updates}};
      for (size_t k = 0; k < 3; ++k) {
        size_t best = k;
        for (size_t t = k + 1; t < 3; ++t)
          if (inserts[t].at > inserts[best].at)
            best = t;
        size_t at = inserts[best].at, count = inserts[best].count;
        memmove(f->data + at + count, f->data + at,
                (f->len - at) * sizeof(*f->data));
        memcpy(f->data + at, inserts[best].inst, count * sizeof(*f->data));
        f->len += count;
        inserts[best] = inserts[k];
      }
      result = 1;
      goto done;
    }
  }
done:
  free(defs);
  free(uses);
  free(facts);
  nyr_cfg_free(&cfg);
  nyr_scev_free(&info);
  return result;
}

/*
 * Backward demanded-low-bits over raw scalar SSA, including PHI cycles.
 * For positive D divisible by 2^k, (x % D) and x have equal low k bits,
 * regardless of signedness. Only discard high bits if all consumers prove
 * them unobservable. A nonnegative power-of-two remainder is a full-value
 * mask, so it can also serve as a projection boundary.
 */
static bool sr_low_raw(const nyr_inst_t *in) {
  return (in->scalar_class == NYIR_SCALAR_I64_RAW ||
          in->scalar_class == NYIR_SCALAR_UNKNOWN) &&
         !(in->flags & (NYIR_INST_F_CONSTANT_TIME | NYIR_INST_F_NARROW32)) &&
         !in->extra_args_len && (in->op == NYIR_PHI || !in->phi_incoming_len);
}

static bool sr_low_const(const nyr_func_t *f, const int *defs, int v,
                         int64_t *c) {
  v = nyr_strip_copy_chain(f, defs, v, 0);
  if (v < 0 || v >= f->next_value || defs[v] < 0 ||
      f->data[defs[v]].op != NYIR_CONST_I64)
    return false;
  *c = f->data[defs[v]].imm;
  return true;
}

static bool sr_low_demand(unsigned char *d, int n, int v, unsigned bits) {
  if (v < 0 || v >= n || d[v] >= bits) return false;
  d[v] = (unsigned char)bits;
  return true;
}

static unsigned sr_low_mask_bits(int64_t c) {
  return c ? 64u - (unsigned)__builtin_clzll((uint64_t)c) : 0;
}

static bool sr_project_low_bits(nyr_func_t *f) {
  if (getenv("NYTRIX_NO_LOWBIT_REMAINDER") || f->len > 8192 ||
      f->next_value <= 0 || f->next_value > 8192)
    return true;
  bool candidate = false;
  for (size_t p = 0; p < f->len; ++p)
    candidate |= f->data[p].op == NYIR_MOD_I64;
  if (!candidate) return true;
  int nv = f->next_value;
  int *defs = nyr_build_defs(f);
  unsigned char *d = calloc((size_t)nv, 1);
  unsigned char *kind = calloc(f->len, 1);
  unsigned char *mask_bits = calloc(f->len, 1);
  nyr_value_fact_t *facts = calloc((size_t)nv, sizeof(*facts));
  nyr_use_def_t ud = {0};
  if (!defs || !d || !kind || !mask_bits || !facts) goto done;
  /*
   * Avoid adding analysis cost when no positive even non-power-of-two
   * remainder can be projected.
   */
  candidate = false;
  for (size_t p = 0; p < f->len; ++p) {
    const nyr_inst_t *in = &f->data[p];
    int64_t c;
    if (in->op == NYIR_MOD_I64 && sr_low_raw(in) && in->imm == 0 &&
        sr_low_const(f,defs,in->b,&c) && c > 2 && !(c & 1) && (c & (c-1))) {
      candidate = true; break;
    }
  }
  if (!candidate || !nyr_analyze_values(f,facts,(size_t)nv,NULL,0)) goto done;
  for (size_t p = 0; p < f->len; ++p) {
    const nyr_inst_t *in = &f->data[p];
    if (!sr_low_raw(in) || in->dst < 0 || in->dst >= nv) continue;
    unsigned effects = nyr_effective_effects(in);
    if (in->op == NYIR_MOD_I64 && in->imm == 0 &&
        !(effects & ~NYIR_EFFECT_MAY_TRAP)) {
      int64_t c;
      if (in->a >= 0 && in->a < nv && sr_low_const(f,defs,in->b,&c) &&
          c > 1 && !(c & 1)) {
        mask_bits[p] = (unsigned char)__builtin_ctzll((uint64_t)c);
        kind[p] = (!(c & (c-1)) && facts[in->a].range.has_min &&
                   facts[in->a].range.min >= 0) ? 3 : 2;
      }
      continue;
    }
    if (effects != NYIR_EFFECT_NONE) continue;
    switch (in->op) {
    case NYIR_COPY: case NYIR_PHI: case NYIR_ADD_I64: case NYIR_SUB_I64:
    case NYIR_MUL_I64: case NYIR_AND_I64: case NYIR_OR_I64: case NYIR_XOR_I64:
    case NYIR_SHL_I64: case NYIR_SAR_I64: case NYIR_SELECT_I64:
      kind[p] = 1; break;
    default: break;
    }
  }
  /*
   * Use-def includes extended operand payloads (e.g. inline assembly), not
   * only the common instruction slots. Unknown users demand every bit.
   */
  if (!nyr_build_use_def(f,&ud)) goto done;
  for (size_t v=0; v<ud.value_count && v<(size_t)nv; ++v)
    for (size_t j=ud.offsets[v]; j<ud.offsets[v+1]; ++j)
      if (!kind[ud.users[j]]) d[v]=64;
  bool converged = false;
  for (unsigned pass = 0; pass < 64; ++pass) {
    bool changed = false;
#define DEM(v,bits) (changed |= sr_low_demand(d,nv,(v),(bits)))
    for (size_t p = f->len; p-- > 0;) {
      const nyr_inst_t *in = &f->data[p];
      unsigned k = in->dst >= 0 && in->dst < nv ? d[in->dst] : 64;
      if (!kind[p]) {
        const int slots[] = {in->a,in->b,in->c,in->d,in->e,in->f};
        for (unsigned j = 0; j < 6; ++j) DEM(slots[j],64);
        for (size_t j = 0; j < in->extra_args_len; ++j) DEM(in->extra_args[j],64);
        for (size_t j = 0; j < in->phi_incoming_len; ++j) DEM(in->phi_incoming[j].value,64);
        continue;
      }
      if (kind[p] >= 2) {
        unsigned n = mask_bits[p];
        /*
         * If a signed full-width result is demanded, keep the original
         * dividend intact unless the remainder is an exact low mask.
         */
        DEM(in->a,kind[p] == 3 ? (k < n ? k : n) : k <= n ? k : 64);
        DEM(in->b,64);
        continue;
      }
      int64_t c;
      switch (in->op) {
      case NYIR_PHI:
        for (size_t j = 0; j < in->phi_incoming_len; ++j) DEM(in->phi_incoming[j].value,k);
        break;
      case NYIR_COPY: DEM(in->a,k); break;
      case NYIR_AND_I64:
        if (sr_low_const(f,defs,in->b,&c)) {
          unsigned n = sr_low_mask_bits(c); DEM(in->a,k < n ? k : n); DEM(in->b,64);
        } else if (sr_low_const(f,defs,in->a,&c)) {
          unsigned n = sr_low_mask_bits(c); DEM(in->b,k < n ? k : n); DEM(in->a,64);
        } else { DEM(in->a,k); DEM(in->b,k); }
        break;
      case NYIR_SHL_I64: case NYIR_SAR_I64:
        if (sr_low_const(f,defs,in->b,&c) && c >= 0 && c < 64) {
          unsigned n = (unsigned)c;
          DEM(in->a,in->op == NYIR_SHL_I64 ? (k > n ? k-n : 0) :
                      k == 0 ? 0 : k+n < 64 ? k+n : 64);
        } else DEM(in->a,64);
        DEM(in->b,64); break;
      case NYIR_SELECT_I64: DEM(in->a,64); DEM(in->b,k); DEM(in->c,k); break;
      default: DEM(in->a,k); DEM(in->b,k); break;
      }
    }
#undef DEM
    if (!changed) { converged = true; break; }
  }
  if (!converged) goto done;
  size_t rewrites = 0;
  for (size_t p = 0; p < f->len; ++p) {
    const nyr_inst_t *in = &f->data[p];
    if (kind[p] == 2 && d[in->dst] && d[in->dst] <= mask_bits[p]) ++rewrites;
  }
  if (!rewrites) goto done;
  /*
   * Up to one new constant per MOD. Reserve before touching IR.
   */
  if (f->next_value > INT_MAX - (int)f->len ||
      !nir_ensure_inst_space(f,f->len)) goto done;
  size_t original_len = f->len;
  for (size_t p = original_len; p-- > 0;) {
    nyr_inst_t *in = &f->data[p];
    if (!kind[p]) continue;
    unsigned k = d[in->dst];
    if (k < 64) {
      /*
       * Every low-demand scalar may have a different full value. Drop facts
       * that were derived from the unprojected expression.
       */
      nyr_clear_derived_facts(in);
      if (in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64 ||
          in->op == NYIR_MUL_I64 || in->op == NYIR_SHL_I64)
        in->flags &= ~NYIR_INST_F_NO_OVERFLOW;
    }
    if (kind[p] >= 2) {
      if (kind[p] == 2 && (!k || k > mask_bits[p])) continue;
      unsigned bits = kind[p] == 3 ? mask_bits[p] : k;
      int v = f->next_value++;
      nyr_inst_t c = sr_make_inst(NYIR_CONST_I64,v,-1,-1,(int64_t)((UINT64_C(1)<<bits)-1));
      in->op = NYIR_AND_I64; in->b = v; in->flags = 0;
      in->effects = NYIR_EFFECT_NONE; nyr_clear_derived_facts(in);
      in->range = (nyr_range_t){.has_min=true,.min=0,.has_max=true,.max=c.imm};
      memmove(in+1,in,(f->len-p)*sizeof(*in)); *in=c; ++f->len;
      continue;
    }
    /*
     * The same demand proof permits replacing constants in modular
     * arithmetic by their low-bit representatives.  In particular,
     * multiplication by an odd value congruent to one becomes a copy.
     * Inspect only earlier direct constant definitions: reverse insertion
     * preserves those indices, even in a loop with later backedge defs.
     */
    if (!getenv("NYTRIX_NO_LOWBIT_CONSTANTS") && k > 0 && k < 32 &&
        (in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64 ||
         in->op == NYIR_MUL_I64)) {
      uint64_t mask = (UINT64_C(1) << k) - 1;
      for (int side = 0; side < 2; ++side) {
        int v = side ? in->b : in->a;
        int other = side ? in->a : in->b;
        if (v < 0 || v >= nv || defs[v] < 0 || (size_t)defs[v] >= p ||
            f->data[defs[v]].op != NYIR_CONST_I64)
          continue;
        int64_t old = f->data[defs[v]].imm;
        int64_t low = (int64_t)((uint64_t)old & mask);
        if (low == old)
          continue;
        bool identity = (in->op == NYIR_MUL_I64 && low == 1) ||
                        (in->op == NYIR_ADD_I64 && low == 0) ||
                        (in->op == NYIR_SUB_I64 && side && low == 0);
        if (identity || (in->op == NYIR_MUL_I64 && low == 0)) {
          nyr_strength_result_metadata_t metadata =
              nyr_strength_result_metadata(in);
          nyr_inst_t replacement = identity
              ? sr_make_inst(NYIR_COPY, in->dst, other, -1, 0)
              : sr_make_inst(NYIR_CONST_I64, in->dst, -1, -1, 0);
          nyr_strength_apply_result_metadata(&replacement, metadata);
          *in = replacement;
        } else {
          int c = f->next_value++;
          if (side) in->b = c; else in->a = c;
          nyr_inst_t constant = sr_make_inst(NYIR_CONST_I64,c,-1,-1,low);
          memmove(in+1,in,(f->len-p)*sizeof(*in));
          *in = constant;
          ++f->len;
        }
        break;
      }
    }

  }
  ny_dbg_heuristic_event("STRENGTH_REDUCE","projected %zu low-bit remainder(s)",rewrites);
done:
  nyr_use_def_free(&ud);
  free(defs); free(d); free(kind); free(mask_bits); free(facts); return true;
}

/*
 * Share a quotient between nearby signed div/rem operations. Both have
 * identical trap conditions (zero divisor and MIN/-1); retaining the first
 * division preserves their order relative to side effects. r = n - q*d is
 * exact for signed truncation, including negative inputs. Do not trade the
 * cheap shift/mask power-of-two lowering for a product.
 */
static bool sr_divrem_op(const nyr_inst_t *in) {
  return (in->op == NYIR_DIV_I64 || in->op == NYIR_MOD_I64) &&
         in->dst >= 0 && in->a >= 0 && in->b >= 0 && in->imm == 0 &&
         sr_low_raw(in) && !in->symbol && !in->arg_sizes &&
         !in->extra_args && !in->phi_incoming &&
         !(in->flags & ~(NYIR_INST_F_DIVIDEND_U31 | NYIR_INST_F_DIVIDEND_I31 |
                         NYIR_INST_F_NO_OVERFLOW)) &&
         !(nyr_effective_effects(in) & ~NYIR_EFFECT_MAY_TRAP);
}

static bool sr_share_divrem(nyr_func_t *f) {
  bool div = false, mod = false;
  for (size_t i = 0; i < f->len; ++i) {
    div |= f->data[i].op == NYIR_DIV_I64;
    mod |= f->data[i].op == NYIR_MOD_I64;
  }
  if (!div || !mod || f->len > 8192 || f->next_value > INT_MAX - 64)
    return true;
  int *defs = nyr_build_defs(f);
  int *uses = calloc((size_t)f->next_value, sizeof(*uses));
  if (!defs || !uses) { free(defs); free(uses); return false; }
  nyr_strength_count_uses(f, uses);
  /*
   * Match against the original indices, then insert backwards so earlier
   * positions remain valid. No pair overlaps another selected pair.
   */
  struct { size_t first, second; } pairs[32];
  size_t count = 0;
  for (size_t i = 0; i < f->len && count < 32; ++i) {
    const nyr_inst_t *a = &f->data[i];
    if (!sr_divrem_op(a) || a->dst >= f->next_value || !uses[a->dst])
      continue;
    int64_t d;
    bool literal_divisor = sr_low_const(f, defs, a->b, &d);
    if (literal_divisor) {
      uint64_t mag = d < 0 ? 0u - (uint64_t)d : (uint64_t)d;
      if (mag <= 1 || !(mag & (mag - 1))) continue;
      /*
       * Constant divisors already use reciprocal lowering. Extending the
       * quotient live range in a larger block can cost more than it saves.
       */
    }
    /*
     * Memory effects between the pair do not matter: both operations read
     * only SSA values, and the shared quotient is computed at the first
     * one's position, which is where the original first operation trapped
     * (same operands, same trap). pidigits' `store(a, i, cur / m); rem =
     * cur % m` put a store between them and paid two idivs per limb.
     * Control flow still ends the window. NYTRIX_NO_DIVREM_ACROSS_EFFECTS=1
     * restores the effect-free window.
     */
    static _Atomic int strict_window = -1;
    if (strict_window < 0) {
      const char *env = getenv("NYTRIX_NO_DIVREM_ACROSS_EFFECTS");
      strict_window = env && *env && strcmp(env, "0") != 0;
    }
    /*
     * `store(a, i, t % C); c = t / C` computes the reciprocal quotient twice.
     * A remainder that comes first produces that quotient anyway, so looking
     * a few instructions further adds no work.
     * NYTRIX_NO_DIVREM_CONST_WINDOW=1 keeps constant pairs adjacent.
     */
    static _Atomic int const_window_off = -1;
    if (const_window_off < 0) {
      const char *env = getenv("NYTRIX_NO_DIVREM_CONST_WINDOW");
      const_window_off = env && *env && strcmp(env, "0") != 0;
    }
    size_t const_window = !const_window_off && a->op == NYIR_MOD_I64 ? 8u : 1u;
    for (size_t j = i + 1;
         j < f->len && j - i <= (literal_divisor ? const_window : 8u); ++j) {
      const nyr_inst_t *b = &f->data[j];
      if (b->op == NYIR_LABEL || b->op == NYIR_BR || b->op == NYIR_BR_IF ||
          b->op == NYIR_RET || b->op == NYIR_PHI ||
          (strict_window &&
           (nyr_effective_effects(b) & ~NYIR_EFFECT_MAY_TRAP)))
        break;
      if (!sr_divrem_op(b) || a->op == b->op || a->a != b->a || a->b != b->b ||
          a->scalar_class != b->scalar_class || b->dst >= f->next_value ||
          !uses[b->dst])
        continue;
      pairs[count].first = i;
      pairs[count++].second = j;
      i = j;
      break;
    }
  }
  free(defs); free(uses);
  if (!count) return true;
  if (!nir_ensure_inst_space(f, 2 * count)) return false;
  while (count) {
    --count;
    size_t i = pairs[count].first, j = pairs[count].second;
    bool rem_first = f->data[i].op == NYIR_MOD_I64;
    nyr_inst_t quotient = f->data[rem_first ? j : i];
    nyr_inst_t remainder = f->data[rem_first ? i : j];
    nyr_inst_t product = {.op = NYIR_MUL_I64, .dst = f->next_value++,
        .a = quotient.dst, .b = quotient.b, .c = -1, .d = -1, .e = -1, .f = -1,
        .scalar_class = NYIR_SCALAR_I64_RAW, .debug = remainder.debug};
    remainder.op = NYIR_SUB_I64;
    remainder.b = product.dst;
    remainder.flags = remainder.effects = 0;
    remainder.alias_class = 0;
    if (rem_first) {
      /*
       * The first MOD used the same operands and traps as this DIV.
       */
      nyr_inst_discard(&f->data[j]);
      memmove(&f->data[i + 3], &f->data[i + 1],
              (f->len - i - 1) * sizeof(*f->data));
      f->len += 2;
      f->data[i] = quotient;
      f->data[i + 1] = product;
      f->data[i + 2] = remainder;
    } else {
      memmove(&f->data[j + 1], &f->data[j], (f->len - j) * sizeof(*f->data));
      ++f->len;
      f->data[j] = product;
      f->data[j + 1] = remainder;
    }
  }
  return true;
}

/*
 * Keep the already-executed signed division and reuse its quotient on
 * dominated paths. Never hoist or speculate a trapping operation, or make
 * the quotient live solely for this transformation. Restrict the search to
 * a short window and dynamic divisors, for which avoiding IDIV is valuable.
 */
static bool sr_share_dominated_remainders(nyr_func_t *f) {
  if (f->is_constant_time || f->len > 8192 || f->next_value > INT_MAX - 32)
    return true;
  bool div = false, mod = false, branch = false;
  for (size_t i = 0; i < f->len; ++i) {
    div |= f->data[i].op == NYIR_DIV_I64;
    mod |= f->data[i].op == NYIR_MOD_I64;
    branch |= f->data[i].op == NYIR_BR || f->data[i].op == NYIR_BR_IF;
    if (f->data[i].op == NYIR_BR_INDIRECT ||
        (f->data[i].op == NYIR_LABEL &&
         (f->data[i].flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN))) return true;
  }
  if (!div || !mod || !branch) return true;
  nyr_cfg_t cfg = {0};
  nyr_use_def_t ud = {0};
  int *defs = nyr_build_defs(f);
  if (!defs || !nyr_cfg_build(f, &cfg) || !nyr_build_use_def(f, &ud)) {
    free(defs); nyr_cfg_free(&cfg); nyr_use_def_free(&ud); return false;
  }
  /*
   * A dominating division is reusable only with single-definition SSA
   * operands, including across loop backedges.
   */
  for (size_t i = 0; i < f->len; ++i) {
    int v = f->data[i].dst;
    if (f->data[i].op != NYIR_NOP && v >= 0 &&
        (v >= f->next_value || defs[v] != (int)i)) {
      free(defs); nyr_cfg_free(&cfg); nyr_use_def_free(&ud); return true;
    }
  }
  struct { size_t rem; int quotient; } pairs[32];
  size_t count = 0;
  for (size_t j = 0; j < f->len && count < 32; ++j) {
    const nyr_inst_t *r = &f->data[j];
    int64_t d;
    if (r->op != NYIR_MOD_I64 || !sr_divrem_op(r) ||
        r->dst >= f->next_value || r->a >= f->next_value || r->b >= f->next_value ||
        sr_low_const(f, defs, r->b, &d) ||
        ud.offsets[r->dst] == ud.offsets[r->dst+1]) continue;
    size_t rb = cfg.inst_block[j], begin = j > 64 ? j-64 : 0;
    if (!cfg.reachable[rb]) continue;
    for (size_t i = j; i-- > begin;) {
      const nyr_inst_t *q = &f->data[i];
      size_t qb = cfg.inst_block[i];
      if (q->op != NYIR_DIV_I64 || !sr_divrem_op(q) ||
          q->dst >= f->next_value || q->a != r->a || q->b != r->b ||
          q->scalar_class != r->scalar_class || qb == rb ||
          !cfg.reachable[qb] || !nyr_cfg_dominates(&cfg, qb, rb) ||
          ud.offsets[q->dst] == ud.offsets[q->dst+1]) continue;
      pairs[count].rem = j; pairs[count++].quotient = q->dst;
      break;
    }
  }
  free(defs); nyr_cfg_free(&cfg); nyr_use_def_free(&ud);
  if (!count) return true;
  if (!nir_ensure_inst_space(f, count)) return false;
  while (count) {
    --count;
    size_t j = pairs[count].rem;
    nyr_inst_t product = {.op = NYIR_MUL_I64, .dst = f->next_value++,
        .a = pairs[count].quotient, .b = f->data[j].b,
        .c = -1, .d = -1, .e = -1, .f = -1,
        .scalar_class = NYIR_SCALAR_I64_RAW, .debug = f->data[j].debug};
    nyr_clear_derived_facts(&f->data[j]);
    f->data[j].op = NYIR_SUB_I64; f->data[j].b = product.dst;
    f->data[j].flags = f->data[j].effects = 0;
    f->data[j].alias_class = 0;
    memmove(f->data+j+1, f->data+j, (f->len-j)*sizeof(*f->data));
    f->data[j] = product; ++f->len;
  }
  return true;
}

static bool sr_has_affine_remainder_candidate(const nyr_func_t *f) {
  bool has_mod = false, has_phi = false;
  for (size_t i = 0; i < f->len; ++i) {
    has_mod |= f->data[i].op == NYIR_MOD_I64;
    has_phi |= f->data[i].op == NYIR_PHI;
  }
  return has_mod && has_phi && f->next_value <= INT_MAX - 8;
}

static bool sr_val_min_ge_one(const nyr_func_t *f,
                              const nyr_value_fact_t *facts, int fact_count,
                              int v, int assume_nonneg_v, int counter_v,
                              int depth) {
  if (depth > 4 || v < 0 || v >= fact_count)
    return false;
  if (counter_v >= 0 && v == counter_v)
    return true;
  if (facts[v].range.has_min && facts[v].range.min >= 1)
    return true;
  const nyr_inst_t *d = NULL;
  for (size_t k = f->len; k-- > 0;)
    if (f->data[k].dst == v) {
      d = &f->data[k];
      break;
    }
  if (!d)
    return false;
  if (d->op == NYIR_CONST_I64)
    return d->imm >= 1;
  if (d->op == NYIR_COPY)
    return sr_val_min_ge_one(f, facts, fact_count, d->a, assume_nonneg_v,
                             counter_v, depth + 1);
  if (d->op == NYIR_SELECT_I64)
    return sr_val_min_ge_one(f, facts, fact_count, d->b, assume_nonneg_v,
                             counter_v, depth + 1) &&
           sr_val_min_ge_one(f, facts, fact_count, d->c, assume_nonneg_v,
                             counter_v, depth + 1);
  if (d->op == NYIR_ADD_I64) {
    int64_t k = 0;
    if (nyr_strength_recover_const(f, facts, fact_count, d->b, &k) && k >= 1 &&
        ((d->a >= 0 && d->a < fact_count && facts[d->a].range.has_min &&
          facts[d->a].range.min >= 0) ||
         (assume_nonneg_v >= 0 && d->a == assume_nonneg_v)))
      return true;
    if (nyr_strength_recover_const(f, facts, fact_count, d->a, &k) && k >= 1 &&
        ((d->b >= 0 && d->b < fact_count && facts[d->b].range.has_min &&
          facts[d->b].range.min >= 0) ||
         (assume_nonneg_v >= 0 && d->b == assume_nonneg_v)))
      return true;
  }
  return false;
}

static bool sr_val_bounded_sub(const nyr_func_t *f,
                               const nyr_value_fact_t *facts, int fact_count,
                               int sub_v, int counter_v, int64_t max_sub,
                               int depth) {
  if (depth > 4 || sub_v < 0 || sub_v >= fact_count)
    return false;
  if (sub_v == counter_v)
    return true;
  if (facts[sub_v].range.has_min && facts[sub_v].range.min >= 0 &&
      facts[sub_v].range.has_max && facts[sub_v].range.max <= max_sub)
    return true;
  const nyr_inst_t *d = NULL;
  for (size_t k = f->len; k-- > 0;)
    if (f->data[k].dst == sub_v) {
      d = &f->data[k];
      break;
    }
  if (!d)
    return false;
  if (d->op == NYIR_CONST_I64)
    return d->imm >= 0 && d->imm <= max_sub;
  if (d->op == NYIR_COPY)
    return sr_val_bounded_sub(f, facts, fact_count, d->a, counter_v, max_sub,
                              depth + 1);
  if (d->op == NYIR_SELECT_I64)
    return sr_val_bounded_sub(f, facts, fact_count, d->b, counter_v, max_sub,
                              depth + 1) &&
           sr_val_bounded_sub(f, facts, fact_count, d->c, counter_v, max_sub,
                              depth + 1);
  if (d->op == NYIR_ADD_I64) {
    int64_t k = 0;
    if (nyr_strength_recover_const(f, facts, fact_count, d->b, &k) &&
        k >= 0 && k <= max_sub &&
        sr_val_bounded_sub(f, facts, fact_count, d->a, counter_v, max_sub - k,
                           depth + 1))
      return true;
  }
  if (d->op == NYIR_MOD_I64) {
    int64_t div = 0;
    if (nyr_strength_recover_const(f, facts, fact_count, d->b, &div) &&
        div > 1 && div - 1 <= max_sub)
      return true;
  }
  return false;
}

/*
 * Check if a loop header block has a strictly decreasing positive counter PHI
 * initialized to a small constant C (<= 1024), bounding the loop trip count.
 */
static bool sr_header_trip_bound(const nyr_func_t *f,
                                 const nyr_value_fact_t *facts, int fact_count,
                                 size_t phi_idx, int assume_nonneg_v,
                                 uint64_t *out_trips, int *out_counter_v,
                                 uint64_t *out_counter_max) {
  size_t hstart = phi_idx;
  while (hstart > 0 && f->data[hstart].op != NYIR_LABEL)
    --hstart;
  size_t hend = phi_idx;
  while (hend < f->len &&
         (f->data[hend].op == NYIR_PHI || f->data[hend].op == NYIR_LABEL ||
          f->data[hend].op == NYIR_NOP))
    ++hend;
  for (size_t p = hstart; p < hend; ++p) {
    const nyr_inst_t *c = &f->data[p];
    if (c->op != NYIR_PHI || c->phi_incoming_len != 2)
      continue;
    int64_t c_init = 0;
    bool found_init = false;
    int next_v = -1;
    for (size_t k = 0; k < 2; ++k) {
      int iv = c->phi_incoming[k].value;
      if (!found_init &&
          nyr_strength_recover_const(f, facts, fact_count, iv, &c_init) &&
          c_init > 0 && c_init <= 1024)
        found_init = true;
      else
        next_v = iv;
    }
    if (!found_init || next_v < 0 || next_v >= fact_count)
      continue;
    const nyr_inst_t *nd = NULL;
    for (size_t i = f->len; i-- > 0;)
      if (f->data[i].dst == next_v) {
        nd = &f->data[i];
        break;
      }
    if (!nd || nd->op != NYIR_SUB_I64 || nd->a != c->dst)
      continue;
    if (!sr_val_min_ge_one(f, facts, fact_count, nd->b, assume_nonneg_v, c->dst,
                           0))
      continue;
    if (!sr_val_bounded_sub(f, facts, fact_count, nd->b, c->dst, 1024, 0))
      continue;
    /*
     * Require a header guard requiring c > 0 (or c >= 1) to stay in loop.
     */
    bool guarded = false;
    for (size_t i = hend; i < f->len; ++i) {
      const nyr_inst_t *g = &f->data[i];
      if (g->op == NYIR_LABEL)
        break;
      if (g->op == NYIR_CMP_I64 && g->a == c->dst) {
        int64_t lim = 0;
        if (nyr_strength_recover_const(f, facts, fact_count, g->b, &lim) &&
            ((g->cmp == NYIR_CMP_GT && lim >= 0) ||
             (g->cmp == NYIR_CMP_GE && lim >= 1))) {
          guarded = true;
          break;
        }
      }
    }
    if (guarded) {
      *out_trips = (uint64_t)c_init;
      if (out_counter_v)
        *out_counter_v = c->dst;
      if (out_counter_max)
        *out_counter_max = (uint64_t)c_init;
      return true;
    }
  }
  return false;
}

static bool sr_drop_mod_zero_phi_addend(const nyr_func_t *f,
                                        const nyr_value_fact_t *facts,
                                        int fact_count, int sum_v,
                                        int assume_nonneg_v, int64_t divisor,
                                        int *out_base, uint64_t *out_phi_max,
                                        int *out_counter_v,
                                        uint64_t *out_counter_max) {
  if (divisor <= 1 || sum_v < 0 || sum_v >= fact_count)
    return false;
  const nyr_inst_t *add = NULL;
  for (size_t k = f->len; k-- > 0;)
    if (f->data[k].dst == sum_v) {
      add = &f->data[k];
      break;
    }
  if (!add || add->op != NYIR_ADD_I64)
    return false;
  for (int side = 0; side < 2; ++side) {
    int cand_phi = side ? add->b : add->a;
    int cand_base = side ? add->a : add->b;
    size_t phi_idx = SIZE_MAX;
    for (size_t k = f->len; k-- > 0;)
      if (f->data[k].dst == cand_phi) {
        phi_idx = k;
        break;
      }
    if (phi_idx == SIZE_MAX)
      continue;
    const nyr_inst_t *phi = &f->data[phi_idx];
    if (phi->op != NYIR_PHI || phi->phi_incoming_len != 2)
      continue;
    int64_t init = 0;
    bool have_init = false;
    int next_v = -1;
    for (size_t k = 0; k < 2; ++k) {
      int iv = phi->phi_incoming[k].value;
      if (!have_init &&
          nyr_strength_recover_const(f, facts, fact_count, iv, &init) &&
          init >= 0 && (init % divisor) == 0)
        have_init = true;
      else
        next_v = iv;
    }
    if (!have_init || next_v < 0 || next_v >= fact_count)
      continue;
    const nyr_inst_t *nd = NULL;
    for (size_t k = f->len; k-- > 0;)
      if (f->data[k].dst == next_v) {
        nd = &f->data[k];
        break;
      }
    if (!nd || nd->op != NYIR_ADD_I64)
      continue;
    int64_t step = 0;
    bool ok_step = false;
    if (nd->a == cand_phi &&
        nyr_strength_recover_const(f, facts, fact_count, nd->b, &step) &&
        step >= 0 && (step % divisor) == 0)
      ok_step = true;
    else if (nd->b == cand_phi &&
             nyr_strength_recover_const(f, facts, fact_count, nd->a, &step) &&
             step >= 0 && (step % divisor) == 0)
      ok_step = true;
    if (!ok_step)
      continue;
    uint64_t trips = 0;
    int cv = -1;
    uint64_t cmax = 0;
    if (!sr_header_trip_bound(f, facts, fact_count, phi_idx, assume_nonneg_v,
                              &trips, &cv, &cmax))
      continue;
    ny_u128 pmax = (ny_u128)init + (ny_u128)trips * (ny_u128)step;
    if (pmax > (ny_u128)(UINT64_C(1) << 28))
      continue;
    *out_base = cand_base;
    *out_phi_max = (uint64_t)pmax;
    if (out_counter_v)
      *out_counter_v = cv;
    if (out_counter_max)
      *out_counter_max = cmax;
    return true;
  }
  return false;
}

static bool sr_contains_val(const int *arr, int n, int v) {
  for (int i = 0; i < n; ++i)
    if (arr[i] == v)
      return true;
  return false;
}

static bool sr_recover_signed_abs_max(const nyr_func_t *f,
                                      const nyr_value_fact_t *facts,
                                      int fact_count, int v, int *all_vis,
                                      int n_all, int *phi_vis, int n_phi,
                                      uint64_t *out_abs_max, int depth) {
  if (depth > 8 || v < 0 || v >= fact_count)
    return false;
  if (sr_contains_val(all_vis, n_all, v))
    return false; /* any cycle crossing arithmetic is unbounded */
  const nyr_range_t *r = &facts[v].range;
  if (r->has_min && r->has_max && r->min > INT64_MIN) {
    uint64_t amin = r->min < 0 ? (uint64_t)(-r->min) : (uint64_t)r->min;
    uint64_t amax = r->max < 0 ? (uint64_t)(-r->max) : (uint64_t)r->max;
    *out_abs_max = amin > amax ? amin : amax;
    return true;
  }
  const nyr_inst_t *d = NULL;
  for (size_t k = f->len; k-- > 0;) {
    if (f->data[k].dst == v) {
      d = &f->data[k];
      break;
    }
  }
  if (!d)
    return false;
  if (d->op == NYIR_CONST_I64 && d->imm > INT64_MIN) {
    *out_abs_max = d->imm < 0 ? (uint64_t)(-d->imm) : (uint64_t)d->imm;
    return true;
  }
  if (d->op == NYIR_COPY)
    return sr_recover_signed_abs_max(f, facts, fact_count, d->a, all_vis,
                                     n_all, phi_vis, n_phi, out_abs_max,
                                     depth + 1);
  if (d->op == NYIR_MOD_I64) {
    int64_t div = 0;
    if (nyr_strength_recover_const(f, facts, fact_count, d->b, &div) &&
        div > 1) {
      *out_abs_max = (uint64_t)(div - 1);
      return true;
    }
    return false;
  }
  if (d->op == NYIR_PHI && d->phi_incoming_len > 0 && n_all < 16 &&
      n_phi < 16) {
    all_vis[n_all] = v;
    phi_vis[n_phi] = v;
    int next_all = n_all + 1;
    int next_phi = n_phi + 1;
    uint64_t hi = 0;
    bool got = false;
    for (size_t k = 0; k < d->phi_incoming_len; ++k) {
      int iv = d->phi_incoming[k].value;
      for (int hop = 0; hop < 16 && iv >= 0 && iv < fact_count; ++hop) {
        const nyr_inst_t *cd = NULL;
        for (size_t m = f->len; m-- > 0;)
          if (f->data[m].dst == iv) {
            cd = &f->data[m];
            break;
          }
        if (!cd || cd->op != NYIR_COPY)
          break;
        iv = cd->a;
      }
      if (sr_contains_val(phi_vis, next_phi, iv))
        continue; /* pure PHI/COPY identity cycle edge */
      if (sr_contains_val(all_vis, next_all, iv))
        return false; /* cycle crossed arithmetic */
      uint64_t sub = 0;
      if (!sr_recover_signed_abs_max(f, facts, fact_count, iv, all_vis,
                                     next_all, phi_vis, next_phi, &sub,
                                     depth + 1))
        return false;
      if (!got || sub > hi) {
        hi = sub;
        got = true;
      }
    }
    if (got) {
      *out_abs_max = hi;
      return true;
    }
    return false;
  }
  if (n_all >= 16)
    return false;
  all_vis[n_all] = v;
  int next_all = n_all + 1;
  if (d->op == NYIR_MUL_I64) {
    uint64_t ma = 0, mb = 0;
    /*
     * Clear phi_vis (n_phi = 0) across arithmetic so any cycle hits all_vis.
     */
    if (sr_recover_signed_abs_max(f, facts, fact_count, d->a, all_vis,
                                  next_all, phi_vis, 0, &ma, depth + 1) &&
        sr_recover_signed_abs_max(f, facts, fact_count, d->b, all_vis,
                                  next_all, phi_vis, 0, &mb, depth + 1) &&
        (ny_u128)ma * (ny_u128)mb <= (ny_u128)INT64_MAX) {
      *out_abs_max = ma * mb;
      return true;
    }
    return false;
  }
  if (d->op == NYIR_ADD_I64 || d->op == NYIR_SUB_I64) {
    uint64_t ma = 0, mb = 0;
    if (sr_recover_signed_abs_max(f, facts, fact_count, d->a, all_vis,
                                  next_all, phi_vis, 0, &ma, depth + 1) &&
        sr_recover_signed_abs_max(f, facts, fact_count, d->b, all_vis,
                                  next_all, phi_vis, 0, &mb, depth + 1) &&
        (ny_u128)ma + (ny_u128)mb <= (ny_u128)INT64_MAX) {
      *out_abs_max = ma + mb;
      return true;
    }
    return false;
  }
  return false;
}

static bool sr_recover_nonneg_max(const nyr_func_t *f,
                                  const nyr_value_fact_t *facts,
                                  int fact_count, int v, int known_v,
                                  uint64_t known_max, uint64_t *out_max,
                                  int depth) {
  if (depth > 6 || v < 0 || v >= fact_count)
    return false;
  if (known_v >= 0 && v == known_v) {
    *out_max = known_max;
    return true;
  }
  const nyr_range_t *r = &facts[v].range;
  if (r->has_min && r->min >= 0 && r->has_max && r->max >= 0) {
    *out_max = (uint64_t)r->max;
    return true;
  }
  size_t def_idx = SIZE_MAX;
  const nyr_inst_t *d = NULL;
  for (size_t k = f->len; k-- > 0;) {
    if (f->data[k].dst == v) {
      d = &f->data[k];
      def_idx = k;
      break;
    }
  }
  if (!d)
    return false;
  if (d->op == NYIR_CONST_I64 && d->imm >= 0) {
    *out_max = (uint64_t)d->imm;
    return true;
  }
  if (d->op == NYIR_COPY)
    return sr_recover_nonneg_max(f, facts, fact_count, d->a, known_v, known_max,
                                 out_max, depth + 1);
  if (d->op == NYIR_PHI && d->phi_incoming_len == 2) {
    /*
     * Recover upward-counted bounded PHI (e.g. g = phi(0, g + 13) guarded by
     * slt g, 2600000 in its header block).
     */
    int64_t init = 0;
    bool have_init = false;
    int next_v = -1;
    for (size_t k = 0; k < 2; ++k) {
      int iv = d->phi_incoming[k].value;
      if (!have_init &&
          nyr_strength_recover_const(f, facts, fact_count, iv, &init) &&
          init >= 0)
        have_init = true;
      else
        next_v = iv;
    }
    if (have_init && next_v >= 0 && next_v < fact_count) {
      const nyr_inst_t *nd = NULL;
      for (size_t k = f->len; k-- > 0;)
        if (f->data[k].dst == next_v) {
          nd = &f->data[k];
          break;
        }
      int64_t step = 0;
      bool inc_ok =
          nd && nd->op == NYIR_ADD_I64 &&
          ((nd->a == v &&
            nyr_strength_recover_const(f, facts, fact_count, nd->b, &step)) ||
           (nd->b == v &&
            nyr_strength_recover_const(f, facts, fact_count, nd->a, &step))) &&
          step > 0;
      if (inc_ok) {
        size_t hend = def_idx + 1;
        while (hend < f->len &&
               (f->data[hend].op == NYIR_PHI || f->data[hend].op == NYIR_NOP))
          ++hend;
        for (size_t k = hend; k < f->len; ++k) {
          const nyr_inst_t *g = &f->data[k];
          if (g->op == NYIR_LABEL)
            break;
          if (g->op == NYIR_CMP_I64 && g->a == v &&
              (g->cmp == NYIR_CMP_LT || g->cmp == NYIR_CMP_LE)) {
            int64_t lim = 0;
            if (nyr_strength_recover_const(f, facts, fact_count, g->b, &lim) &&
                lim >= 0 && lim <= INT64_MAX - step) {
              *out_max = (uint64_t)lim;
              return true;
            }
          }
        }
      }
    }
  }
  if (d->op == NYIR_ADD_I64) {
    /*
     * Recover (x - y) + (y << sh) == x + y * ((1 << sh) - 1) without losing
     * correlation in interval arithmetic (e.g. leela's pile * 7 + g * 13).
     */
    const nyr_inst_t *da = NULL, *db = NULL;
    for (size_t k = f->len; k-- > 0;) {
      if (f->data[k].dst == d->a)
        da = &f->data[k];
      if (f->data[k].dst == d->b)
        db = &f->data[k];
      if (da && db)
        break;
    }
    for (int side = 0; side < 2; ++side) {
      const nyr_inst_t *sub_i = side ? db : da;
      const nyr_inst_t *shl_i = side ? da : db;
      if (!sub_i || !shl_i || sub_i->op != NYIR_SUB_I64 ||
          shl_i->op != NYIR_SHL_I64 || sub_i->b != shl_i->a)
        continue;
      int64_t sh = 0;
      if (!nyr_strength_recover_const(f, facts, fact_count, shl_i->b, &sh) ||
          sh < 1 || sh > 30)
        continue;
      uint64_t mx = 0, my = 0;
      if (!sr_recover_nonneg_max(f, facts, fact_count, sub_i->a, known_v,
                                 known_max, &mx, depth + 1) ||
          !sr_recover_nonneg_max(f, facts, fact_count, sub_i->b, known_v,
                                 known_max, &my, depth + 1))
        continue;
      ny_u128 total = (ny_u128)mx + (ny_u128)my * (((ny_u128)1 << sh) - 1);
      if (total <= (ny_u128)INT64_MAX) {
        *out_max = (uint64_t)total;
        return true;
      }
    }
    uint64_t ma = 0, mb = 0;
    if (sr_recover_nonneg_max(f, facts, fact_count, d->a, known_v, known_max,
                              &ma, depth + 1) &&
        sr_recover_nonneg_max(f, facts, fact_count, d->b, known_v, known_max,
                              &mb, depth + 1)) {
      ny_u128 total = (ny_u128)ma + (ny_u128)mb;
      if (total <= (ny_u128)INT64_MAX) {
        *out_max = (uint64_t)total;
        return true;
      }
    }
  }
  if (d->op == NYIR_SUB_I64) {
    /*
     * Recover (y << sh) - y == y * ((1 << sh) - 1) (e.g. leela's pile * 7).
     */
    const nyr_inst_t *da = NULL;
    for (size_t k = f->len; k-- > 0;) {
      if (f->data[k].dst == d->a) {
        da = &f->data[k];
        break;
      }
    }
    int64_t sh = 0;
    uint64_t my = 0;
    if (da && da->op == NYIR_SHL_I64 && da->a == d->b &&
        nyr_strength_recover_const(f, facts, fact_count, da->b, &sh) &&
        sh >= 1 && sh <= 30 &&
        sr_recover_nonneg_max(f, facts, fact_count, d->b, known_v, known_max,
                              &my, depth + 1)) {
      ny_u128 total = (ny_u128)my * (((ny_u128)1 << sh) - 1);
      if (total <= (ny_u128)INT64_MAX) {
        *out_max = (uint64_t)total;
        return true;
      }
    }
  }
  if (d->op == NYIR_MUL_I64) {
    uint64_t ma = 0, mb = 0;
    if (sr_recover_nonneg_max(f, facts, fact_count, d->a, known_v, known_max,
                              &ma, depth + 1) &&
        sr_recover_nonneg_max(f, facts, fact_count, d->b, known_v, known_max,
                              &mb, depth + 1)) {
      ny_u128 total = (ny_u128)ma * (ny_u128)mb;
      if (total <= (ny_u128)INT64_MAX) {
        *out_max = (uint64_t)total;
        return true;
      }
    }
  }
  if (d->op == NYIR_SHL_I64) {
    int64_t sh = 0;
    uint64_t ma = 0;
    if (nyr_strength_recover_const(f, facts, fact_count, d->b, &sh) &&
        sh >= 0 && sh <= 30 &&
        sr_recover_nonneg_max(f, facts, fact_count, d->a, known_v, known_max,
                              &ma, depth + 1)) {
      ny_u128 total = (ny_u128)ma << sh;
      if (total <= (ny_u128)INT64_MAX) {
        *out_max = (uint64_t)total;
        return true;
      }
    }
  }
  return false;
}

bool nyr_strength_reduce(nyr_func_t *f) {
  if (!f || f->next_value <= 0)
    return true;
  if (!sr_share_divrem(f) || !sr_share_dominated_remainders(f) ||
      !sr_project_low_bits(f))
    return false;
  static _Atomic int no_affine_rem_skip = -1;
  if (no_affine_rem_skip < 0) {
    const char *env = getenv("NYTRIX_NO_SR_AFFINE_REMAINDER_GUARD");
    no_affine_rem_skip = env && *env && strcmp(env, "0") != 0;
  }
  /*
   * Rebuild SCEV after each insertion; cap the extra loop-carried state.
   */
  for (unsigned k = 0; k < 4; ++k) {
    if (!no_affine_rem_skip && !sr_has_affine_remainder_candidate(f))
      break;
    int changed = sr_affine_remainder_once(f);
    if (changed < 0)
      return false;
    if (!changed)
      break;
  }
  int sr_pass = 0;
  static _Atomic int no_scaled_ext_cached = -1;
  int no_scaled_ext_val =
      atomic_load_explicit(&no_scaled_ext_cached, memory_order_relaxed);
  if (no_scaled_ext_val < 0) {
    const char *env = getenv("NYTRIX_NO_STRENGTH_SCALED_ADD_EXT");
    no_scaled_ext_val = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
    atomic_store_explicit(&no_scaled_ext_cached, no_scaled_ext_val,
                          memory_order_relaxed);
  }
  bool scaled_ext = no_scaled_ext_val == 0;
  size_t prev_len = f->len;
  int prev_next_value = f->next_value;
  bool progress_in_place = false;
strength_reduce_pass:
  progress_in_place = false;
  /*
   * The extended matcher may rebuild value facts and CFG up to eight times.
   * Do not repeat that search on the second outer peephole pass. The opt-out
   * keeps the original repetition and its original match set.
   */
  if ((!scaled_ext || sr_pass == 0) && !nyr_strength_combine_scaled_add(f))
    return false;
  int fact_count = f->next_value;
  nyr_value_fact_t *facts = calloc((size_t)fact_count, sizeof(*facts));
  int *uses = calloc((size_t)fact_count, sizeof(*uses));
  if (!facts || !uses ||
      !nyr_analyze_values(f, facts, (size_t)fact_count, NULL, 0)) {
    free(facts);
    free(uses);
    return false;
  }
  nyr_strength_count_uses(f, uses);
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->dst < 0 || in->a < 0 || in->b < 0)
      continue;
    /*
     * x + x → x << 1 (same SSA value or load_local pair of one local).
     */
    if (in->op == NYIR_ADD_I64 && nir_operands_same_value(f, in->a, in->b, i)) {
      int saved_dst = in->dst;
      int saved_a = in->a;
      nyr_strength_result_metadata_t metadata =
          nyr_strength_result_metadata(in);
      if (nyr_strength_trace_enabled())
        ny_dbg_heuristic_event("STRENGTH_REDUCE",
                               "accept add @%zu dst=v%d: same SSA operand v%d; "
                               "replace x+x with x<<1",
                               i, saved_dst, saved_a);
      int shift_value = f->next_value++;
      if (!nir_ensure_inst_space(f, 1)) {
        free(facts);
        free(uses);
        return false;
      }
      memmove(&f->data[i + 1], &f->data[i], (f->len - i) * sizeof(nyr_inst_t));
      f->len++;
      f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                .dst = shift_value,
                                .a = -1,
                                .b = -1,
                                .c = -1,
                                .d = -1,
                                .e = -1,
                                .f = -1,
                                .imm = 1};
      f->data[i + 1] = (nyr_inst_t){.op = NYIR_SHL_I64,
                                    .dst = saved_dst,
                                    .a = saved_a,
                                    .b = shift_value,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .effects = NYIR_EFFECT_NONE};
      nyr_strength_apply_result_metadata(&f->data[i + 1], metadata);
      i++;
      continue;
    }
    if (in->op == NYIR_MUL_I64) {
      /*
       * Check if either operand is CONST_I64 with a power of 2.
       */
      int64_t imm = 0;
      int other = -1;
      int operands[2] = {in->b, in->a};
      int counterparts[2] = {in->a, in->b};
      for (size_t operand = 0; operand < 2 && other < 0; ++operand) {
        int value = operands[operand];
        if (value < 0 || value >= fact_count)
          continue;
        /*
         * Accept values proven singleton by analysis, not only a nearby
         * CONST_I64 definition. This lets copies/PHIs/range refinement feed
         * the same strength reductions without another backwards IR scan.
         */
        if (nyr_value_fact_singleton(&facts[value], &imm))
          other = counterparts[operand];
      }
      if (imm > 1 && (imm & (imm - 1)) == 0 && other >= 0) {
        int shift = 0;
        int64_t v = imm;
        while (v > 1) {
          v >>= 1;
          shift++;
        }
        /*
         * Save all operands before growing/moving data: realloc may invalidate
         * `in`, which previously produced dangling value IDs at O2/O3.
         */
        int saved_dst = in->dst;
        nyr_strength_result_metadata_t metadata =
            nyr_strength_result_metadata(in);
        if (nyr_strength_trace_enabled())
          ny_dbg_heuristic_event(
              "STRENGTH_REDUCE",
              "accept mul @%zu dst=v%d: operand v%d is proven singleton %lld; "
              "power-of-two exponent %d makes shift equivalent",
              i, saved_dst, other, (long long)imm, shift);
        int shift_value = f->next_value++;
        if (!nir_ensure_inst_space(f, 1)) {
          free(facts);
          free(uses);
          return false;
        }
        /*
         * Shift instructions [i..len) down by 1.
         */
        memmove(&f->data[i + 1], &f->data[i],
                (f->len - i) * sizeof(nyr_inst_t));
        f->len++;
        f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                  .dst = shift_value,
                                  .a = -1,
                                  .b = -1,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .imm = (int64_t)shift};
        f->data[i + 1] = (nyr_inst_t){.op = NYIR_SHL_I64,
                                      .dst = saved_dst,
                                      .a = other,
                                      .b = shift_value,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .effects = NYIR_EFFECT_NONE};
        nyr_strength_apply_result_metadata(&f->data[i + 1], metadata);
        i++; /* skip the SHL we just inserted */
        continue;
      }
      /*
       * Expand factors 5 and 9 into shift plus add unless the result feeds
       * one subtraction. In that case retain MUL_I64 so x86 can select a
       * single LEA for the scaled value instead of separate shift and add.
       */
      bool scaled_mul_feeds_sub = false;
      if ((imm == 5 || imm == 9) && other >= 0 &&
          (size_t)in->dst < (size_t)fact_count && uses[in->dst] == 1) {
        for (size_t user = i + 1; user < f->len; ++user) {
          const nyr_inst_t *use = &f->data[user];
          if (use->op == NYIR_SUB_I64 &&
              (use->a == in->dst || use->b == in->dst)) {
            scaled_mul_feeds_sub = true;
            break;
          }
        }
      }
      /*
       * Native x86-64 lowers MUL by 3/5/9 to one LEA (AArch64 to one shifted
       * ADD), so the shift-plus-add expansion only costs an instruction and
       * hands later reassociation an extra node to scatter across a
       * recurrence (binary's `acc * 5` became four instructions). Keep the
       * MUL; NYTRIX_STRENGTH_EXPAND_MUL59=1 restores the expansion.
       */
      static int expand_mul59 = -1;
      if (expand_mul59 < 0) {
        const char *env = getenv("NYTRIX_STRENGTH_EXPAND_MUL59");
        expand_mul59 = env && *env && strcmp(env, "0") != 0;
      }
      if (!expand_mul59)
        scaled_mul_feeds_sub = true;
      if ((imm == 5 || imm == 9) && other >= 0 && !scaled_mul_feeds_sub) {
        int shift_amt = imm == 5 ? 2 : 3;
        int saved_dst = in->dst;
        int saved_a = other;
        nyr_strength_result_metadata_t metadata =
            nyr_strength_result_metadata(in);
        if (nyr_strength_trace_enabled())
          ny_dbg_heuristic_event(
              "STRENGTH_REDUCE",
              "accept mul @%zu dst=v%d: constant %lld = 2^%d + 1; "
              "expand to shift plus add",
              i, saved_dst, (long long)imm, shift_amt);
        int shift_imm = f->next_value++;
        int shift_res = f->next_value++;
        if (!nir_ensure_inst_space(f, 2)) {
          free(facts);
          free(uses);
          return false;
        }
        memmove(&f->data[i + 2], &f->data[i],
                (f->len - i) * sizeof(nyr_inst_t));
        f->len += 2;
        f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                  .dst = shift_imm,
                                  .a = -1,
                                  .b = -1,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .imm = shift_amt};
        f->data[i + 1] = (nyr_inst_t){.op = NYIR_SHL_I64,
                                      .dst = shift_res,
                                      .a = saved_a,
                                      .b = shift_imm,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .effects = NYIR_EFFECT_NONE};
        f->data[i + 2] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                      .dst = saved_dst,
                                      .a = shift_res,
                                      .b = saved_a,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .effects = NYIR_EFFECT_NONE};
        nyr_strength_apply_result_metadata(&f->data[i + 2], metadata);
        i += 2;
        continue;
      }
      /*
       * Sub-style: x * (2^k - 1) → (x << k) - x for k in {3,4,5,6}
       * (factors 7, 15, 31, 63).
       */
      if ((imm == 7 || imm == 15 || imm == 31 || imm == 63) && other >= 0) {
        int shift_amt = imm == 7 ? 3 : imm == 15 ? 4 : imm == 31 ? 5 : 6;
        int saved_dst = in->dst;
        int saved_a = other;
        nyr_strength_result_metadata_t metadata =
            nyr_strength_result_metadata(in);
        if (nyr_strength_trace_enabled())
          ny_dbg_heuristic_event(
              "STRENGTH_REDUCE",
              "accept mul @%zu dst=v%d: constant %lld = 2^%d - 1; "
              "expand to shift minus operand",
              i, saved_dst, (long long)imm, shift_amt);
        int shift_imm = f->next_value++;
        int shift_res = f->next_value++;
        if (!nir_ensure_inst_space(f, 2)) {
          free(facts);
          free(uses);
          return false;
        }
        memmove(&f->data[i + 2], &f->data[i],
                (f->len - i) * sizeof(nyr_inst_t));
        f->len += 2;
        f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                  .dst = shift_imm,
                                  .a = -1,
                                  .b = -1,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .imm = shift_amt};
        f->data[i + 1] = (nyr_inst_t){.op = NYIR_SHL_I64,
                                      .dst = shift_res,
                                      .a = saved_a,
                                      .b = shift_imm,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .effects = NYIR_EFFECT_NONE};
        f->data[i + 2] = (nyr_inst_t){.op = NYIR_SUB_I64,
                                      .dst = saved_dst,
                                      .a = shift_res,
                                      .b = saved_a,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .effects = NYIR_EFFECT_NONE};
        nyr_strength_apply_result_metadata(&f->data[i + 2], metadata);
        i += 2;
        continue;
      }
    }
    bool is_udiv_asm = in->op == NYIR_INLINE_ASM && in->symbol &&
                       in->imm == -21 &&
                       strcmp(in->symbol, "unsigned-div") == 0;
    bool is_umod_asm = in->op == NYIR_INLINE_ASM && in->symbol &&
                       in->imm == -22 &&
                       strcmp(in->symbol, "unsigned-div") == 0;
    if (is_udiv_asm || is_umod_asm) {
      if (in->a < 0 || in->a >= fact_count || in->b < 0 || in->b >= fact_count)
        continue;
      int64_t divisor = 0;
      if (!nyr_strength_recover_const(f, facts, fact_count, in->b, &divisor) ||
          divisor <= 0)
        continue;
      if (divisor == 1) {
        if (is_udiv_asm) {
          in->op = NYIR_COPY;
          in->b = -1;
          in->imm = 0;
          in->symbol = NULL;
          in->effects = NYIR_EFFECT_NONE;
        } else {
          in->op = NYIR_CONST_I64;
          in->a = -1;
          in->b = -1;
          in->imm = 0;
          in->symbol = NULL;
          in->effects = NYIR_EFFECT_NONE;
        }
        progress_in_place = true;
        nyr_clear_derived_facts(in);
        continue;
      }
      if ((divisor & (divisor - 1)) == 0) {
        int shift = 0;
        for (int64_t v = divisor; v > 1; v >>= 1)
          ++shift;
        int saved_dst = in->dst;
        int saved_a = in->a;
        nyr_strength_result_metadata_t metadata =
            nyr_strength_result_metadata(in);
        int imm_value = f->next_value++;
        if (!nir_ensure_inst_space(f, 1)) {
          free(facts);
          free(uses);
          return false;
        }
        memmove(&f->data[i + 1], &f->data[i], (f->len - i) * sizeof(*f->data));
        ++f->len;
        f->data[i] = sr_make_inst(NYIR_CONST_I64, imm_value, -1, -1,
                                  is_umod_asm ? (divisor - 1) : shift);
        if (is_umod_asm) {
          f->data[i + 1] =
              sr_make_inst(NYIR_AND_I64, saved_dst, saved_a, imm_value, 0);
        } else {
          f->data[i + 1] = (nyr_inst_t){
              .op = NYIR_INLINE_ASM,
              .dst = saved_dst,
              .a = saved_a,
              .b = imm_value,
              .c = -1,
              .d = -1,
              .e = -1,
              .f = -1,
              .imm = -23,
              .symbol = nyr_func_own_symbol_copy(f, "unsigned-shift-right"),
              .effects = NYIR_EFFECT_NONE};
        }
        nyr_strength_apply_result_metadata(&f->data[i + 1], metadata);
        ++i;
        continue;
      }
      int64_t a_const = 0;
      if (nyr_strength_recover_const(f, facts, fact_count, in->a, &a_const))
        continue;
      const nyr_range_t *dr = &facts[in->a].range;
      bool nonneg = dr->has_min && dr->min >= 0;
      if (!nonneg) {
        for (size_t j = i; j > 0; --j) {
          const nyr_inst_t *def = &f->data[j - 1];
          if (def->dst != in->a)
            continue;
          if (def->op == NYIR_AND_I64) {
            int64_t m = 0;
            if ((nyr_strength_recover_const(f, facts, fact_count, def->b, &m) &&
                 m >= 0) ||
                (nyr_strength_recover_const(f, facts, fact_count, def->a, &m) &&
                 m >= 0))
              nonneg = true;
          }
          break;
        }
      }
      if (!nonneg)
        continue;
      in->op = is_udiv_asm ? NYIR_DIV_I64 : NYIR_MOD_I64;
      in->symbol = NULL;
      in->imm = 0;
      in->effects = nyr_inst_effects(in);
      progress_in_place = true;
    }
    if (in->op == NYIR_DIV_I64 || in->op == NYIR_MOD_I64) {
      if (in->a < 0 || in->a >= fact_count || in->b < 0 || in->b >= fact_count)
        continue;
      const nyr_range_t *dividend_range = &facts[in->a].range;
      /*
       * Loads intentionally do not carry an immutable range in NYIR. For a
       * local whose latest store dominates this straight-line use, recover the
       * stored value's fact without pretending this is general MemorySSA.
       */
      for (size_t j = i; !dividend_range->has_min && j > 0; --j) {
        const nyr_inst_t *def = &f->data[j - 1];
        if (def->dst != in->a)
          continue;
        if (def->op != NYIR_LOAD_LOCAL)
          break;
        for (size_t k = j - 1; k > 0; --k) {
          const nyr_inst_t *store = &f->data[k - 1];
          if (store->op == NYIR_STORE_LOCAL && store->imm == def->imm) {
            if (store->a >= 0 && store->a < fact_count)
              dividend_range = &facts[store->a].range;
            break;
          }
          if (store->op == NYIR_LABEL || store->op == NYIR_BR ||
              store->op == NYIR_BR_IF || store->op == NYIR_CALL)
            break;
        }
        break;
      }
      bool dividend_nonnegative =
          dividend_range->has_min && dividend_range->min >= 0;
      int64_t divisor = 0;
      if (!nyr_strength_recover_const(f, facts, fact_count, in->b, &divisor))
        continue;
      if (in->op == NYIR_MOD_I64 && divisor > 1) {
        for (size_t j = i; j > 0; --j) {
          const nyr_inst_t *inner = &f->data[j - 1];
          if (inner->dst != in->a)
            continue;
          if (inner->op == NYIR_MOD_I64 && inner->a >= 0 &&
              inner->a < fact_count && inner->b >= 0 &&
              inner->b < fact_count) {
            int64_t inner_div = 0;
            if (nyr_strength_recover_const(f, facts, fact_count, inner->b,
                                           &inner_div) &&
                inner_div > 0 && inner_div % divisor == 0) {
              in->a = inner->a;
              dividend_range = &facts[in->a].range;
              dividend_nonnegative =
                  dividend_range->has_min && dividend_range->min >= 0;
              progress_in_place = true;
            }
          }
          break;
        }
      }
      bool power_of_two = divisor > 1 && (divisor & (divisor - 1)) == 0;
      if (!dividend_nonnegative && in->op == NYIR_MOD_I64 && power_of_two) {
        int shift = 0;
        for (int64_t v = divisor; v > 1; v >>= 1)
          ++shift;
        if (shift >= 1 && shift <= 30) {
          int saved_dst = in->dst;
          int saved_a = in->a;
          nyr_strength_result_metadata_t metadata =
              nyr_strength_result_metadata(in);
          int64_t mask = divisor - 1;
          int c63_v = f->next_value++;
          int sign_v = f->next_value++;
          int cmask_v = f->next_value++;
          int adj_v = f->next_value++;
          int biased_v = f->next_value++;
          int cnot_v = f->next_value++;
          int qmul_v = f->next_value++;
          if (!nir_ensure_inst_space(f, 7)) {
            free(facts);
            free(uses);
            return false;
          }
          memmove(&f->data[i + 7], &f->data[i],
                  (f->len - i) * sizeof(*f->data));
          f->len += 7;
          f->data[i] = sr_make_inst(NYIR_CONST_I64, c63_v, -1, -1, 63);
          f->data[i + 1] = sr_make_inst(NYIR_SAR_I64, sign_v, saved_a, c63_v, 0);
          f->data[i + 2] = sr_make_inst(NYIR_CONST_I64, cmask_v, -1, -1, mask);
          f->data[i + 3] = sr_make_inst(NYIR_AND_I64, adj_v, sign_v, cmask_v, 0);
          f->data[i + 4] = sr_make_inst(NYIR_ADD_I64, biased_v, saved_a, adj_v, 0);
          f->data[i + 5] = sr_make_inst(NYIR_CONST_I64, cnot_v, -1, -1, ~mask);
          f->data[i + 6] = sr_make_inst(NYIR_AND_I64, qmul_v, biased_v, cnot_v, 0);
          f->data[i + 7] = sr_make_inst(NYIR_SUB_I64, saved_dst, saved_a, qmul_v, 0);
          nyr_strength_apply_result_metadata(&f->data[i + 7], metadata);
          if (nyr_strength_trace_enabled())
            ny_dbg_heuristic_event(
                "STRENGTH_REDUCE",
                "accept signed mod @%zu dst=v%d: divisor=%lld; overflow-free "
                "mask remainder",
                i, saved_dst, (long long)divisor);
          i += 7;
          continue;
        }
        if (nyr_strength_trace_enabled())
          ny_dbg_heuristic_event(
              "STRENGTH_REDUCE",
              "reject %s @%zu: divisor=%lld is power-of-two but shift out of "
              "range",
              in->op == NYIR_DIV_I64 ? "div" : "mod", i, (long long)divisor);
        continue;
      }
      if (power_of_two) {
        int64_t replacement = divisor - 1;
        int shift = 0;
        for (int64_t v = divisor; v > 1; v >>= 1)
          ++shift;
        int saved_dst = in->dst;
        int saved_a = in->a;
        nyr_strength_result_metadata_t metadata =
            nyr_strength_result_metadata(in);
        size_t clamp_cmp =
            in->op == NYIR_DIV_I64 && !dividend_nonnegative
                ? nyr_strength_zero_clamp(f, facts, fact_count, uses, i)
                : SIZE_MAX;
        if (clamp_cmp != SIZE_MAX) {
          metadata.range = (nyr_range_t){0};
          nyr_clear_derived_facts(&f->data[clamp_cmp]);
        }
        if (in->op == NYIR_DIV_I64 && !dividend_nonnegative &&
            clamp_cmp == SIZE_MAX) {
          /*
           * Truncating signed division by 2^shift is
           * (x + ((x >> 63) & (2^shift - 1))) >> shift.
           * x86 machine lowering fuses this exact single-use sequence back to
           * its immediate-divisor form, avoiding the old nested-loop emitter
           * bug while keeping the general IR semantics explicit.
           */
          if (shift >= 31)
            continue;
          int sign_shift_value = f->next_value++;
          int sign_value = f->next_value++;
          int mask_value = f->next_value++;
          int bias_value = f->next_value++;
          int biased_value = f->next_value++;
          int shift_value = f->next_value++;
          if (!nir_ensure_inst_space(f, 6)) {
            free(facts);
            free(uses);
            return false;
          }
          memmove(&f->data[i + 6], &f->data[i],
                  (f->len - i) * sizeof(*f->data));
          f->len += 6;
          f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                    .dst = sign_shift_value,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = 63};
          f->data[i + 1] = (nyr_inst_t){.op = NYIR_SAR_I64,
                                        .dst = sign_value,
                                        .a = saved_a,
                                        .b = sign_shift_value,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1};
          f->data[i + 2] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                        .dst = mask_value,
                                        .a = -1,
                                        .b = -1,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1,
                                        .imm = replacement};
          f->data[i + 3] = (nyr_inst_t){.op = NYIR_AND_I64,
                                        .dst = bias_value,
                                        .a = sign_value,
                                        .b = mask_value,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1};
          f->data[i + 4] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                        .dst = biased_value,
                                        .a = saved_a,
                                        .b = bias_value,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1};
          f->data[i + 5] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                        .dst = shift_value,
                                        .a = -1,
                                        .b = -1,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1,
                                        .imm = shift};
          f->data[i + 6] = (nyr_inst_t){.op = NYIR_SAR_I64,
                                        .dst = saved_dst,
                                        .a = biased_value,
                                        .b = shift_value,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1};
          nyr_strength_apply_result_metadata(&f->data[i + 6], metadata);
          if (nyr_strength_trace_enabled())
            ny_dbg_heuristic_event(
                "STRENGTH_REDUCE",
                "accept signed div @%zu dst=v%d: divisor=%lld; create "
                "truncating bias sequence for machine fusion",
                i, saved_dst, (long long)divisor);
          i += 6;
          continue;
        }
        if (in->op == NYIR_DIV_I64)
          replacement = shift;
        nyr_op_t replacement_op =
            in->op == NYIR_DIV_I64 ? NYIR_SAR_I64 : NYIR_AND_I64;
        if (nyr_strength_trace_enabled())
          ny_dbg_heuristic_event(
              "STRENGTH_REDUCE",
              "accept %s @%zu dst=v%d: divisor=%lld and %s; replace "
              "with %s %lld",
              in->op == NYIR_DIV_I64 ? "div" : "mod", i, saved_dst,
              (long long)divisor,
              clamp_cmp != SIZE_MAX ? "zero clamp hides rounding"
                                    : "dividend is nonnegative",
              in->op == NYIR_DIV_I64 ? "SAR" : "AND", (long long)replacement);
        int imm_value = f->next_value++;
        if (!nir_ensure_inst_space(f, 1)) {
          free(facts);
          free(uses);
          return false;
        }
        memmove(&f->data[i + 1], &f->data[i], (f->len - i) * sizeof(*f->data));
        ++f->len;
        f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                  .dst = imm_value,
                                  .a = -1,
                                  .b = -1,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .imm = replacement};
        f->data[i + 1] = (nyr_inst_t){.op = replacement_op,
                                      .dst = saved_dst,
                                      .a = saved_a,
                                      .b = imm_value,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1};
        nyr_strength_apply_result_metadata(&f->data[i + 1], metadata);
        ++i;
      } else if (divisor > 1) {
        bool reduced = false;
        uint64_t umax = 0;
        bool have_umax = false;
        if (in->op == NYIR_MOD_I64) {
          int stripped_base = -1;
          uint64_t phi_max = 0;
          int cv = -1;
          uint64_t cmax = 0;
          if (sr_drop_mod_zero_phi_addend(f, facts, fact_count, in->a, in->dst,
                                          divisor, &stripped_base, &phi_max,
                                          &cv, &cmax)) {
            uint64_t base_max = 0;
            if (sr_recover_nonneg_max(f, facts, fact_count, stripped_base, cv,
                                      cmax, &base_max, 0) &&
                (ny_u128)base_max + (ny_u128)phi_max <=
                    (ny_u128)(UINT64_C(1) << 28)) {
              in->a = stripped_base;
              umax = base_max;
              have_umax = true;
              progress_in_place = true;
            }
          }
        }
        if (!have_umax && dividend_nonnegative && dividend_range->has_max &&
            dividend_range->max >= 0 &&
            (uint64_t)dividend_range->max <= UINT32_MAX) {
          umax = (uint64_t)dividend_range->max;
          have_umax = true;
        } else if (!have_umax &&
                   sr_recover_nonneg_max(f, facts, fact_count, in->a, -1, 0,
                                         &umax, 0) &&
                   umax <= UINT32_MAX) {
          have_umax = true;
        } else if (!have_umax && dividend_nonnegative) {
          int all_vis[16], phi_vis[16];
          if (sr_recover_signed_abs_max(f, facts, fact_count, in->a, all_vis, 0,
                                        phi_vis, 0, &umax, 0) &&
              umax <= UINT32_MAX)
            have_umax = true;
        }
        if (have_umax && (uint64_t)divisor <= UINT32_MAX) {
          uint64_t ud = (uint64_t)divisor;
          int chosen_s = -1, fallback_s = -1;
          uint64_t chosen_m = 0, fallback_m = 0;
          for (int s = 16; s <= 54; ++s) {
            uint64_t pow2s = UINT64_C(1) << s;
            uint64_t m = (pow2s + ud - 1ULL) / ud;
            uint64_t err = m * ud - pow2s;
            if ((ny_u128)umax * (ny_u128)m <= (ny_u128)INT64_MAX &&
                ((ny_u128)(umax / ud) + 1u) * (ny_u128)err < (ny_u128)m) {
              if (m <= (uint64_t)INT32_MAX) {
                chosen_s = s;
                chosen_m = m;
                break;
              }
              if (fallback_s < 0) {
                fallback_s = s;
                fallback_m = m;
              }
            }
          }
          if (chosen_s < 0 && fallback_s > 0) {
            chosen_s = fallback_s;
            chosen_m = fallback_m;
          }
          if (chosen_s > 0) {
            bool is_div = in->op == NYIR_DIV_I64;
            int saved_dst = in->dst;
            int saved_a = in->a;
            nyr_strength_result_metadata_t metadata =
                nyr_strength_result_metadata(in);
            metadata.range = (nyr_range_t){
                .has_min = true,
                .has_max = true,
                .min = 0,
                .max = is_div ? (int64_t)(umax / ud) : divisor - 1};
            size_t extra = is_div ? 3u : 6u;
            int cm_v = f->next_value++;
            int prod_v = f->next_value++;
            int cs_v = f->next_value++;
            int q_v = is_div ? saved_dst : f->next_value++;
            if (!nir_ensure_inst_space(f, extra)) {
              free(facts);
              free(uses);
              return false;
            }
            memmove(&f->data[i + extra], &f->data[i],
                    (f->len - i) * sizeof(*f->data));
            f->len += extra;
            f->data[i] =
                sr_make_inst(NYIR_CONST_I64, cm_v, -1, -1, (int64_t)chosen_m);
            f->data[i + 1] = sr_make_inst(NYIR_MUL_I64, prod_v, saved_a, cm_v, 0);
            f->data[i + 1].range = (nyr_range_t){
                .has_min = true,
                .has_max = true,
                .min = 0,
                .max = (int64_t)(umax * chosen_m)};
            f->data[i + 2] =
                sr_make_inst(NYIR_CONST_I64, cs_v, -1, -1, chosen_s);
            f->data[i + 3] = sr_make_inst(NYIR_SAR_I64, q_v, prod_v, cs_v, 0);
            f->data[i + 3].range = (nyr_range_t){
                .has_min = true,
                .has_max = true,
                .min = 0,
                .max = (int64_t)(umax / ud)};
            if (is_div) {
              nyr_strength_apply_result_metadata(&f->data[i + 3], metadata);
            } else {
              int cd_v = f->next_value++;
              int qd_v = f->next_value++;
              f->data[i + 4] =
                  sr_make_inst(NYIR_CONST_I64, cd_v, -1, -1, divisor);
              f->data[i + 5] = sr_make_inst(NYIR_MUL_I64, qd_v, q_v, cd_v, 0);
              f->data[i + 6] =
                  sr_make_inst(NYIR_SUB_I64, saved_dst, saved_a, qd_v, 0);
              nyr_strength_apply_result_metadata(&f->data[i + 6], metadata);
            }
            if (nyr_strength_trace_enabled())
              ny_dbg_heuristic_event(
                  "STRENGTH_REDUCE",
                  "accept bounded %s @%zu dst=v%d: umax=%llu div=%lld M=%llu "
                  "S=%d",
                  is_div ? "div" : "mod", i, saved_dst,
                  (unsigned long long)umax, (long long)divisor,
                  (unsigned long long)chosen_m, chosen_s);
            i += extra;
            reduced = true;
          }
        }
        if (!reduced && !dividend_nonnegative &&
            (uint64_t)divisor <= UINT32_MAX) {
          uint64_t smax = 0;
          uint64_t abs_min = 0, abs_max = 0;
          bool have_smax = false;
          bool known_range = dividend_range->has_min &&
                             dividend_range->has_max &&
                             dividend_range->min > INT64_MIN;
          if (known_range) {
            abs_min = dividend_range->min < 0
                          ? (uint64_t)(-dividend_range->min)
                          : (uint64_t)dividend_range->min;
            abs_max = dividend_range->max < 0
                          ? (uint64_t)(-dividend_range->max)
                          : (uint64_t)dividend_range->max;
            smax = abs_min > abs_max ? abs_min : abs_max;
            have_smax = smax > 0 && smax <= UINT32_MAX;
          }
          if (!have_smax) {
            int all_vis[16], phi_vis[16];
            if (sr_recover_signed_abs_max(f, facts, fact_count, in->a, all_vis,
                                          0, phi_vis, 0, &smax, 0) &&
                smax > 0 && smax <= UINT32_MAX) {
              abs_min = abs_max = smax;
              have_smax = true;
            }
          }
          if (have_smax) {
            uint64_t ud = (uint64_t)divisor;
            int chosen_s = -1, fallback_s = -1;
            uint64_t chosen_m = 0, fallback_m = 0;
            for (int s = 16; s <= 54; ++s) {
              uint64_t pow2s = UINT64_C(1) << s;
              uint64_t m = (pow2s + ud - 1ULL) / ud;
              uint64_t err = m * ud - pow2s;
              int tz = m ? __builtin_ctzll(m) : 0;
              if (err > 0 && s > tz &&
                  (ny_u128)smax * (ny_u128)m <= (ny_u128)INT64_MAX &&
                  ((ny_u128)(smax / ud) + 1u) * (ny_u128)err < (ny_u128)m &&
                  smax < (UINT64_C(1) << (s - tz))) {
                if (m <= (uint64_t)INT32_MAX) {
                  chosen_s = s;
                  chosen_m = m;
                  break;
                }
                if (fallback_s < 0) {
                  fallback_s = s;
                  fallback_m = m;
                }
              }
            }
            if (chosen_s < 0 && fallback_s > 0) {
              chosen_s = fallback_s;
              chosen_m = fallback_m;
            }
            if (chosen_s > 0) {
              bool is_div = in->op == NYIR_DIV_I64;
              int saved_dst = in->dst;
              int saved_a = in->a;
              nyr_strength_result_metadata_t metadata =
                  nyr_strength_result_metadata(in);
              int64_t rlo = known_range
                                ? (is_div ? (dividend_range->min < 0
                                                 ? -(int64_t)(abs_min / ud)
                                                 : (int64_t)(abs_min / ud))
                                          : (dividend_range->min < 0
                                                 ? -(divisor - 1)
                                                 : 0))
                                : (is_div ? -(int64_t)(smax / ud)
                                          : -(divisor - 1));
              int64_t rhi = known_range
                                ? (is_div ? (dividend_range->max < 0
                                                 ? -(int64_t)(abs_max / ud)
                                                 : (int64_t)(abs_max / ud))
                                          : (dividend_range->max > 0
                                                 ? divisor - 1
                                                 : 0))
                                : (is_div ? (int64_t)(smax / ud)
                                          : divisor - 1);
              metadata.range = (nyr_range_t){
                  .has_min = true, .has_max = true, .min = rlo, .max = rhi};
              size_t extra = is_div ? 6u : 9u;
              int cm_v = f->next_value++;
              int prod_v = f->next_value++;
              int cs_v = f->next_value++;
              int q0_v = f->next_value++;
              int c63_v = f->next_value++;
              int sgn_v = f->next_value++;
              int q_v = is_div ? saved_dst : f->next_value++;
              if (!nir_ensure_inst_space(f, extra)) {
                free(facts);
                free(uses);
                return false;
              }
              memmove(&f->data[i + extra], &f->data[i],
                      (f->len - i) * sizeof(*f->data));
              f->len += extra;
              int64_t prod_max = (int64_t)(smax * chosen_m);
              f->data[i] =
                  sr_make_inst(NYIR_CONST_I64, cm_v, -1, -1, (int64_t)chosen_m);
              f->data[i + 1] =
                  sr_make_inst(NYIR_MUL_I64, prod_v, saved_a, cm_v, 0);
              f->data[i + 1].range = (nyr_range_t){
                  .has_min = true,
                  .has_max = true,
                  .min = -prod_max,
                  .max = prod_max};
              f->data[i + 2] =
                  sr_make_inst(NYIR_CONST_I64, cs_v, -1, -1, chosen_s);
              f->data[i + 3] =
                  sr_make_inst(NYIR_SAR_I64, q0_v, prod_v, cs_v, 0);
              f->data[i + 4] = sr_make_inst(NYIR_CONST_I64, c63_v, -1, -1, 63);
              f->data[i + 5] =
                  sr_make_inst(NYIR_SAR_I64, sgn_v, saved_a, c63_v, 0);
              f->data[i + 6] = sr_make_inst(NYIR_SUB_I64, q_v, q0_v, sgn_v, 0);
              if (is_div) {
                nyr_strength_apply_result_metadata(&f->data[i + 6], metadata);
              } else {
                int cd_v = f->next_value++;
                int qd_v = f->next_value++;
                f->data[i + 7] =
                    sr_make_inst(NYIR_CONST_I64, cd_v, -1, -1, divisor);
                f->data[i + 8] = sr_make_inst(NYIR_MUL_I64, qd_v, q_v, cd_v, 0);
                f->data[i + 9] =
                    sr_make_inst(NYIR_SUB_I64, saved_dst, saved_a, qd_v, 0);
                nyr_strength_apply_result_metadata(&f->data[i + 9], metadata);
              }
              if (nyr_strength_trace_enabled())
                ny_dbg_heuristic_event(
                    "STRENGTH_REDUCE",
                    "accept signed bounded %s @%zu dst=v%d: smax=%llu div=%lld "
                    "M=%llu S=%d",
                    is_div ? "div" : "mod", i, saved_dst,
                    (unsigned long long)smax, (long long)divisor,
                    (unsigned long long)chosen_m, chosen_s);
              i += extra;
              reduced = true;
            }
          }
        }
        if (!reduced && nyr_strength_trace_enabled())
          ny_dbg_heuristic_event(
              "STRENGTH_REDUCE",
              "keep %s @%zu: divisor=%lld is not a power of two",
              in->op == NYIR_DIV_I64 ? "div" : "mod", i, (long long)divisor);
      }
    }
  }
  free(facts);
  free(uses);
  bool changed = f->len != prev_len || f->next_value != prev_next_value ||
                 progress_in_place;
  if (changed && ++sr_pass < 2) {
    prev_len = f->len;
    prev_next_value = f->next_value;
    goto strength_reduce_pass;
  }
  return true;
}
