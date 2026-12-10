/*
 * Strength reduction: replaces expensive operations (mul, div, mod
 * by constants) with cheaper equivalent sequences (shift, add, lea).
 */
#include "base/common.h"
#include "base/compat.h"
#include "base/debug.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include <limits.h>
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
 * Collapse `(x + c) * 2^k + x` to `x * (2^k + 1) + 2^k*c`, k=1..3,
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
  for (size_t round = 0; round < (no_dist_shift ? 1u : 64u); ++round) {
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
    bool rewrote = false;
    /*
     * Preserve profitable scaled-add patterns before distributing their
     * producer shift: a distribution can obscure an adjacent x*3/5/9 LEA.
     */
    for (int phase = 0; phase < (no_dist_shift ? 1 : 2) && !rewrote; ++phase) {
      for (size_t i = 0; i < f->len; ++i) {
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
                int shift_val = f->next_value++;
                int shifted_x = f->next_value++;
                int shifted_c = f->next_value++;
                if (!nir_ensure_inst_space(f, 3)) {
                  free(defs);
                  free(uses);
                  free(facts);
                  return false;
                }
                memmove(&f->data[i + 4], &f->data[i + 1],
                        (f->len - i - 1) * sizeof(*f->data));
                f->len += 3;
                f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                          .dst = shift_val,
                                          .a = -1,
                                          .b = -1,
                                          .imm = shift,
                                          .range = {.has_min = true,
                                                    .has_max = true,
                                                    .min = shift,
                                                    .max = shift}};
                f->data[i + 1] = (nyr_inst_t){.op = NYIR_SHL_I64,
                                              .dst = shifted_x,
                                              .a = x,
                                              .b = shift_val,
                                              .effects = NYIR_EFFECT_NONE};
                nyr_strength_apply_result_metadata(&f->data[i + 1], plus_meta);
                f->data[i + 1].range = (nyr_range_t){0};
                f->data[i + 2] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                              .dst = shifted_c,
                                              .a = -1,
                                              .b = -1,
                                              .imm = shifted_addend,
                                              .range = {.has_min = true,
                                                        .has_max = true,
                                                        .min = shifted_addend,
                                                        .max = shifted_addend}};
                f->data[i + 3] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                              .dst = old_dst,
                                              .a = shifted_x,
                                              .b = shifted_c,
                                              .effects = NYIR_EFFECT_NONE};
                nyr_strength_apply_result_metadata(&f->data[i + 3], metadata);
                rewrote = true;
                break;
              }
            }
          }
          if (rewrote)
            break;
          continue;
        }
        if (phase != 0)
          continue;
        if (sum->op != NYIR_ADD_I64 || sum->dst < 0 || sum->a < 0 || sum->b < 0)
          continue;

        int final_ops[2] = {sum->a, sum->b};
        bool matched = false;
        int x = -1;
        int64_t scaled_addend = 0, scale = 0;
        int scaled_def_idx = -1;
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
               (!no_dist_shift && (factor == 2 || factor == 3)))) {
            plus_value = scaled->a;
            cand_scale = INT64_C(1) << (unsigned)factor;
          } else if (scaled->op == NYIR_MUL_I64 &&
                     nyr_strength_const_value(f, defs, facts, scaled->b,
                                              &factor) &&
                     (factor == 2 ||
                      (!no_dist_shift && (factor == 4 || factor == 8)))) {
            plus_value = scaled->a;
            cand_scale = factor;
          } else if (scaled->op == NYIR_MUL_I64 &&
                     nyr_strength_const_value(f, defs, facts, scaled->a,
                                              &factor) &&
                     (factor == 2 ||
                      (!no_dist_shift && (factor == 4 || factor == 8)))) {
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
              f->data[plus_di].op != NYIR_ADD_I64)
            continue;
          const nyr_inst_t *plus = &f->data[plus_di];
          int plus_ops[2] = {plus->a, plus->b};
          for (int constant_side = 0; constant_side < 2; ++constant_side) {
            int64_t addend = 0;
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
            uint64_t bits = (uint64_t)addend * (uint64_t)cand_scale;
            memcpy(&scaled_addend, &bits, sizeof(scaled_addend));
            x = candidate_x;
            scale = cand_scale;
            scaled_def_idx = scaled_di;
            matched = true;
            break;
          }
        }
        if (!matched || x < 0 || scale <= 0 || scaled_def_idx < 0 ||
            f->next_value > INT_MAX - 3)
          continue;

        int old_dst = sum->dst;
        nyr_strength_result_metadata_t metadata =
            nyr_strength_result_metadata(sum);
        int64_t combined_factor = scale + 1;
        int multiply_by_k = f->next_value++;
        int k_const = f->next_value++;
        int scaled_c = f->next_value++;
        if (!nir_ensure_inst_space(f, 3)) {
          free(defs);
          free(uses);
          free(facts);
          return false;
        }
        memmove(&f->data[i + 4], &f->data[i + 1],
                (f->len - i - 1) * sizeof(*f->data));
        f->len += 3;
        f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                  .dst = k_const,
                                  .a = -1,
                                  .b = -1,
                                  .imm = combined_factor,
                                  .range = {.has_min = true,
                                            .has_max = true,
                                            .min = combined_factor,
                                            .max = combined_factor}};
        f->data[i + 1] = (nyr_inst_t){.op = NYIR_MUL_I64,
                                      .dst = multiply_by_k,
                                      .a = x,
                                      .b = k_const,
                                      .effects = NYIR_EFFECT_NONE};
        nyr_strength_apply_result_metadata(
            &f->data[i + 1],
            nyr_strength_result_metadata(&f->data[scaled_def_idx]));
        f->data[i + 1].range = (nyr_range_t){0};
        f->data[i + 2] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                      .dst = scaled_c,
                                      .a = -1,
                                      .b = -1,
                                      .imm = scaled_addend,
                                      .range = {.has_min = true,
                                                .has_max = true,
                                                .min = scaled_addend,
                                                .max = scaled_addend}};
        f->data[i + 3] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                      .dst = old_dst,
                                      .a = multiply_by_k,
                                      .b = scaled_c,
                                      .effects = NYIR_EFFECT_NONE};
        nyr_strength_apply_result_metadata(&f->data[i + 3], metadata);
        if (nyr_strength_trace_enabled())
          ny_dbg_heuristic_event("STRENGTH_REDUCE",
                                 "accept reassociation @%zu dst=v%d: (v%d + "
                                 "c)*%lld + v%d -> %lld*v%d + %lld*c",
                                 i, old_dst, x, (long long)scale, x,
                                 (long long)combined_factor, x,
                                 (long long)scale);
        rewrote = true;
        break; /* defs/use counts index the pre-rewrite instruction stream. */
      }
    }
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

bool nyr_strength_reduce(nyr_func_t *f) {
  if (!f || f->next_value <= 0)
    return true;
  int sr_pass = 0;
  size_t prev_len = f->len;
  int prev_next_value = f->next_value;
  bool progress_in_place = false;
strength_reduce_pass:
  progress_in_place = false;
  if (!nyr_strength_combine_scaled_add(f))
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
      f->data[i] = (nyr_inst_t){
          .op = NYIR_CONST_I64, .dst = shift_value, .a = -1, .b = -1, .imm = 1};
      f->data[i + 1] = (nyr_inst_t){.op = NYIR_SHL_I64,
                                    .dst = saved_dst,
                                    .a = saved_a,
                                    .b = shift_value,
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
                                  .imm = (int64_t)shift};
        f->data[i + 1] = (nyr_inst_t){.op = NYIR_SHL_I64,
                                      .dst = saved_dst,
                                      .a = other,
                                      .b = shift_value,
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
                                  .imm = shift_amt};
        f->data[i + 1] = (nyr_inst_t){.op = NYIR_SHL_I64,
                                      .dst = shift_res,
                                      .a = saved_a,
                                      .b = shift_imm,
                                      .effects = NYIR_EFFECT_NONE};
        f->data[i + 2] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                      .dst = saved_dst,
                                      .a = shift_res,
                                      .b = saved_a,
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
                                  .imm = shift_amt};
        f->data[i + 1] = (nyr_inst_t){.op = NYIR_SHL_I64,
                                      .dst = shift_res,
                                      .a = saved_a,
                                      .b = shift_imm,
                                      .effects = NYIR_EFFECT_NONE};
        f->data[i + 2] = (nyr_inst_t){.op = NYIR_SUB_I64,
                                      .dst = saved_dst,
                                      .a = shift_res,
                                      .b = saved_a,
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
                                    .imm = 63};
          f->data[i + 1] = (nyr_inst_t){.op = NYIR_SAR_I64,
                                        .dst = sign_value,
                                        .a = saved_a,
                                        .b = sign_shift_value};
          f->data[i + 2] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                        .dst = mask_value,
                                        .a = -1,
                                        .b = -1,
                                        .imm = replacement};
          f->data[i + 3] = (nyr_inst_t){.op = NYIR_AND_I64,
                                        .dst = bias_value,
                                        .a = sign_value,
                                        .b = mask_value};
          f->data[i + 4] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                        .dst = biased_value,
                                        .a = saved_a,
                                        .b = bias_value};
          f->data[i + 5] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                        .dst = shift_value,
                                        .a = -1,
                                        .b = -1,
                                        .imm = shift};
          f->data[i + 6] = (nyr_inst_t){.op = NYIR_SAR_I64,
                                        .dst = saved_dst,
                                        .a = biased_value,
                                        .b = shift_value};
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
                                  .imm = replacement};
        f->data[i + 1] = (nyr_inst_t){.op = replacement_op,
                                      .dst = saved_dst,
                                      .a = saved_a,
                                      .b = imm_value};
        nyr_strength_apply_result_metadata(&f->data[i + 1], metadata);
        ++i;
      } else if (divisor > 1) {
        bool reduced = false;
        if (dividend_nonnegative && dividend_range->has_max &&
            dividend_range->max >= 0 && dividend_range->max <= (1LL << 28)) {
          uint64_t umax = (uint64_t)dividend_range->max;
          uint64_t ud = (uint64_t)divisor;
          int chosen_s = -1;
          uint64_t chosen_m = 0;
          for (int s = 16; s <= 34; ++s) {
            uint64_t pow2s = UINT64_C(1) << s;
            uint64_t m = (pow2s + ud - 1ULL) / ud;
            uint64_t err = m * ud - pow2s;
            if ((ny_u128)umax * (ny_u128)m <=
                    (ny_u128)INT64_MAX &&
                (ny_u128)err * (ny_u128)umax <
                    (ny_u128)pow2s) {
              chosen_s = s;
              chosen_m = m;
              break;
            }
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
