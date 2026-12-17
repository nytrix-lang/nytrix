/*
 * Null Check Elimination: removes redundant null pointer checks when the
 * pointer is proven non-null by range facts, dominating checks, or
 * control flow implications.
 *
 * References:
 *  Kawahito, Shizawa, Nishiyama — "Effective Null Pointer Check
 *   Elimination for Java" (OOPSLA 2000). Dominator-based BCE for
 *   null checks.
 *  Cooper & Torczon — Engineering a Compiler, 2nd Ed., Ch.10 §10.4:
 *   redundant null check elimination via value range analysis.
 *  Muchnick — Advanced Compiler Design and Implementation, Ch.14 §14.3:
 *   redundancy elimination for null checks.
 */
#include "base/debug.h"
#include "code/backend/passes/verify/loop.h"
#include "code/backend/passes/util.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool nyr_nce_trace_enabled(void) {
  return ny_dbg_is_enabled(NY_DBG_HEURISTIC) ||
         ny_trace_enabled("NY_TRACE_NCE");
}

static void nyr_nce_trace(const nyr_func_t *f, size_t at, const char *action,
                           const char *reason) {
  if (!nyr_nce_trace_enabled())
    return;
  const nyr_inst_t *in = &f->data[at];
  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event(
        "NULL_CHECK", "%s @%zu (dst=%d a=%d b=%d imm=%lld): %s", action, at,
        in->dst, in->a, in->b, (long long)in->imm, reason);
  else
    ny_trace_line("NCE", "nce: %s @%zu (dst=%d a=%d b=%d imm=%lld): %s", action,
                  at, in->dst, in->a, in->b, (long long)in->imm, reason);
}

static int nce_strip_copies(const nyr_func_t *f, const int *defs, int value) {
  for (unsigned d = 0;
       d < 16 && value >= 0 && value < f->next_value && defs[value] >= 0; ++d) {
    const nyr_inst_t *def = &f->data[defs[value]];
    if (def->op != NYIR_COPY)
      break;
    value = def->a;
  }
  return value;
}

static bool facts_is_const_zero(const nyr_func_t *f, const int *defs,
                                int value) {
  value = nce_strip_copies(f, defs, value);
  if (value < 0 || value >= f->next_value)
    return false;
  const nyr_inst_t *def = defs[value] >= 0 ? &f->data[defs[value]] : NULL;
  if (!def)
    return false;
  if (def->op == NYIR_CONST_I64 && def->imm == 0)
    return true;
  if (def->op == NYIR_CONST_F64 &&
      ((uint64_t)def->imm == 0 || (uint64_t)def->imm == UINT64_C(0x8000000000000000)))
    return true;
  return false;
}

typedef struct {
  int val;
  size_t nonnull_block;
} nce_dom_guard_t;

static bool nce_dominated_nonzero(const nyr_cfg_t *cfg,
                                  const nce_dom_guard_t *guards,
                                  size_t guard_count, int val, size_t block) {
  for (size_t i = 0; i < guard_count; ++i) {
    if (guards[i].val == val && guards[i].nonnull_block < cfg->block_count &&
        nyr_cfg_dominates(cfg, guards[i].nonnull_block, block))
      return true;
  }
  return false;
}

/*
 * Check if a value is proven non-null at a given program point.
 * Uses range facts, known constants, address roots, and counted-loop
 * induction facts.  All checks are position-insensitive and therefore
 * valid wherever the value's single SSA definition reaches.
 */
static bool value_nonnull_at(const nyr_func_t *f, const int *defs,
                             const nyr_value_fact_t *facts,
                             const nyr_scev_info_t *scev_info, int value,
                             size_t at) {
  (void)at;
  if (value < 0 || value >= f->next_value)
    return false;

  if (facts && facts[value].range.has_min && facts[value].range.min > 0)
    return true;

  if (defs) {
    const nyr_inst_t *def = defs[value] >= 0 && (size_t)defs[value] < f->len
                                 ? &f->data[defs[value]]
                                 : NULL;
    if (def && def->dst == value) {
      if (def->range.has_min && def->range.min > 0)
        return true;
      if (def->op == NYIR_CONST_I64 && def->imm != 0)
        return true;
      if (def->op == NYIR_ADDR_LOCAL || def->op == NYIR_ALLOCA ||
          def->op == NYIR_ADDR_SYMBOL)
        return true;
      if (def->scalar_class == NYIR_SCALAR_OBJECT ||
          def->scalar_class == NYIR_SCALAR_STRING)
        return true;
    }
  }

  /*
   * A counted IV with a strictly positive constant start and positive step
   * never takes the value 0 -- but ONLY once wraparound is excluded:
   * NyIR i64 induction updates wrap, so e.g. init = 2^62 with step = 2^62
   * passes through 0. Require a known positive trip count whose final
   * value still fits int64; then the sequence is strictly increasing
   * from init > 0 and can never reach zero.
   */
  if (scev_info) {
    for (size_t li = 0; li < scev_info->count; ++li) {
      const nyr_scev_loop_t *l = &scev_info->loops[li];
      if (l->iv == value && l->init_is_const && l->init > 0 && l->step > 0 &&
          l->trip_count_known && l->trip_count > 0) {
        ny_i128 last = (ny_i128)l->init +
                        (ny_i128)(l->trip_count - 1) * (ny_i128)l->step;
        if (last <= INT64_MAX)
          return true;
      }
    }
  }

  return false;
}

bool nyr_null_check_elim(nyr_func_t *f) {
  if (!f || f->next_value <= 0)
    return true;

  int *defs = nyr_build_defs(f);
  nyr_value_fact_t *facts = calloc((size_t)f->next_value, sizeof(*facts));
  nyr_cfg_t cfg = {0};
  nyr_scev_info_t scev_info = {0};

  if (!defs || !facts || !nyr_cfg_build(f, &cfg) ||
      !nyr_analyze_values(f, facts, (size_t)f->next_value, NULL, 0)) {
    free(defs);
    free(facts);
    nyr_cfg_free(&cfg);
    return false;
  }

  (void)nyr_scev_analyze_with_cfg(f, &scev_info, &cfg, defs, facts);

  bool changed = false;

  /*
   * Collect dominating non-zero guards: when block B branches on (x == 0) or
   * (x != 0) and the non-zero successor S has B as its sole predecessor, every
   * block dominated by S proves x != 0.
   */
  nce_dom_guard_t *dom_guards = NULL;
  size_t dom_guard_count = 0, dom_guard_cap = 0;
  for (size_t b = 0; b < cfg.block_count; ++b) {
    size_t start = cfg.block_start[b];
    size_t end = cfg.block_end[b];
    while (end > start && f->data[end - 1].op == NYIR_NOP)
      --end;
    size_t br_idx = SIZE_MAX;
    size_t fall_succ = SIZE_MAX;
    if (end > start && f->data[end - 1].op == NYIR_BR) {
      int64_t fall_lbl = f->data[end - 1].imm;
      size_t prev = end - 1;
      while (prev > start && f->data[prev - 1].op == NYIR_NOP)
        --prev;
      if (prev > start && f->data[prev - 1].op == NYIR_BR_IF) {
        br_idx = prev - 1;
        (void)nyr_cfg_block_for_label(&cfg, fall_lbl, &fall_succ);
      }
    } else if (end > start && f->data[end - 1].op == NYIR_BR_IF) {
      br_idx = end - 1;
      if (b + 1 < cfg.block_count)
        fall_succ = b + 1;
    }
    if (br_idx == SIZE_MAX || fall_succ >= cfg.block_count)
      continue;
    const nyr_inst_t *br = &f->data[br_idx];
    size_t true_succ = SIZE_MAX;
    if (!nyr_cfg_block_for_label(&cfg, br->imm, &true_succ) ||
        true_succ == fall_succ)
      continue;
    int cond_v = nce_strip_copies(f, defs, br->a);
    if (cond_v < 0 || cond_v >= f->next_value || defs[cond_v] < 0)
      continue;
    const nyr_inst_t *cdef = &f->data[defs[cond_v]];
    if ((cdef->op != NYIR_CMP_I64 && cdef->op != NYIR_CMP_F64) ||
        (cdef->cmp != NYIR_CMP_EQ && cdef->cmp != NYIR_CMP_NE))
      continue;
    int checked = -1;
    if (facts_is_const_zero(f, defs, cdef->b))
      checked = nce_strip_copies(f, defs, cdef->a);
    else if (facts_is_const_zero(f, defs, cdef->a))
      checked = nce_strip_copies(f, defs, cdef->b);
    if (checked < 0)
      continue;
    size_t nonzero_succ = cdef->cmp == NYIR_CMP_EQ ? fall_succ : true_succ;
    if (cfg.pred_offsets[nonzero_succ + 1] - cfg.pred_offsets[nonzero_succ] !=
            1 ||
        cfg.pred_blocks[cfg.pred_offsets[nonzero_succ]] != b)
      continue;
    if (dom_guard_count == dom_guard_cap) {
      size_t ncap = dom_guard_cap ? dom_guard_cap * 2 : 16;
      nce_dom_guard_t *grown = realloc(dom_guards, ncap * sizeof(*grown));
      if (!grown)
        break;
      dom_guards = grown;
      dom_guard_cap = ncap;
    }
    dom_guards[dom_guard_count++] =
        (nce_dom_guard_t){.val = checked, .nonnull_block = nonzero_succ};
  }

  /*
   * Simplify branch users before folding their compare definitions. If the
   * compare is replaced first, its BR_IF user can no longer see the proof
   * that justified taking or dropping the edge.
   */
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_BR_IF || in->a < 0 || in->a >= f->next_value)
      continue;
    int cond_v = nce_strip_copies(f, defs, in->a);
    const nyr_inst_t *cond_def =
        cond_v >= 0 && cond_v < f->next_value && defs[cond_v] >= 0
            ? &f->data[defs[cond_v]]
            : NULL;
    if (!cond_def ||
        (cond_def->op != NYIR_CMP_I64 && cond_def->op != NYIR_CMP_F64))
      continue;
    int checked = -1;
    if (facts_is_const_zero(f, defs, cond_def->b))
      checked = nce_strip_copies(f, defs, cond_def->a);
    else if ((cond_def->cmp == NYIR_CMP_EQ || cond_def->cmp == NYIR_CMP_NE) &&
             facts_is_const_zero(f, defs, cond_def->a))
      checked = nce_strip_copies(f, defs, cond_def->b);
    if (checked < 0)
      continue;
    size_t cur_blk = cfg.inst_block[i];
    bool is_i64_cmp = cond_def->op == NYIR_CMP_I64;
    bool proven =
        (is_i64_cmp &&
         value_nonnull_at(f, defs, facts, &scev_info, checked, i)) ||
        nce_dominated_nonzero(&cfg, dom_guards, dom_guard_count, checked,
                              cur_blk);
    if (!proven)
      continue;
    if (cond_def->cmp == NYIR_CMP_NE ||
        (is_i64_cmp && cond_def->cmp == NYIR_CMP_GT &&
         value_nonnull_at(f, defs, facts, &scev_info, checked, i))) {
      nyr_nce_trace(f, i, "eliminate br.if",
                     "null check condition proven always true");
      nyr_debug_loc_t debug = in->debug;
      *in = (nyr_inst_t){.op = NYIR_BR,
                          .dst = -1,
                          .a = -1,
                          .b = -1,
                          .c = -1,
                          .d = -1,
                          .imm = in->imm,
                          .effects = NYIR_EFFECT_CONTROL,
                          .debug = debug};
      changed = true;
    } else if (cond_def->cmp == NYIR_CMP_EQ ||
               (is_i64_cmp && cond_def->cmp == NYIR_CMP_LE &&
                value_nonnull_at(f, defs, facts, &scev_info, checked, i))) {
      nyr_nce_trace(f, i, "eliminate br.if",
                     "null check condition proven always false");
      nyr_debug_loc_t debug = in->debug;
      nyr_inst_discard(in);
      in->debug = debug;
      changed = true;
    }
  }

  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];

    if (in->op == NYIR_CMP_I64 && in->dst >= 0 &&
        (in->cmp == NYIR_CMP_NE || in->cmp == NYIR_CMP_GT) &&
        facts_is_const_zero(f, defs, in->b)) {
      if (value_nonnull_at(f, defs, facts, &scev_info, in->a, i)) {
        nyr_nce_trace(f, i, "eliminate cmp",
                       "value proven non-null by range facts / SCEV");
        nir_make_const(in, 1);
        in->range = (nyr_range_t){
            .has_min = true, .has_max = true, .min = 1, .max = 1};
        changed = true;
        continue;
      }
    }
  }

  free(dom_guards);
  free(defs);
  free(facts);
  nyr_cfg_free(&cfg);
  nyr_scev_free(&scev_info);
  return changed || true;
}
