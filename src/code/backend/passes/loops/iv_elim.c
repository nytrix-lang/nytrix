/*
 * Induction-variable elimination: strength-reduces and removes
 * loop induction variables, replacing multiplies with additions.
 *
 * Closed-form accumulation (s = s + i, s = s + i*c, s = s + (i << sh),
 * s = s + (i + c), s = s + i*i, or s = s + i*i*i; i = i + k) is implemented
 * in closed_form_constant_sum() and driven from iv_transform_once().
 *
 * For linear accumulators (acc_power == 1), a constant scale and offset are
 * factored in before the closed-form sum is evaluated:
 *   effective_i0 = i0 * acc_scale + acc_offset
 *   effective_k  = k  * acc_scale
 * This covers s = s + i*c (acc_scale = c), s = s + (i << sh) (acc_scale =
 * 1<<sh), and s = s + (i + c) / s = s + c + i (acc_offset = c).
 *
 * Constant bounds fold to a compile-time constant for constant counter
 * init/step and linear, quadratic, or cubic accumulators.  Runtime bounds
 * accept constant non-zero init/step values with strict or inclusive
 * increasing comparisons and emit a clamped, parity-halved formula.
 * Bounds are resolved through COPY and pure compile-time arithmetic. The
 * header block is rewritten as `L0: formula; br <exit>` so the CFG stays
 * verifier-clean.
 *
 * See also: strength_reduce.c, loop_vectorize.c.
 */
#include "base/common.h"
#include "base/compat.h"
#include "base/debug.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include <limits.h>
#include <stdatomic.h>
#include <stdlib.h>

static nyr_cmp_t iv_cmp_invert(nyr_cmp_t c) {
  switch (c) {
  case NYIR_CMP_LT:
    return NYIR_CMP_GE;
  case NYIR_CMP_LE:
    return NYIR_CMP_GT;
  case NYIR_CMP_GT:
    return NYIR_CMP_LE;
  case NYIR_CMP_GE:
    return NYIR_CMP_LT;
  case NYIR_CMP_EQ:
    return NYIR_CMP_NE;
  case NYIR_CMP_NE:
    return NYIR_CMP_EQ;
  }
  return c;
}
#include <string.h>

/*
 * Induction-variable elimination and strength reduction.
 *
 * Work from SSA PHIs rather than looking for impossible self-defining SSA
 * instructions.  Each transformation is performed on a clone and verified
 * before it replaces the input, so an unusual CFG simply misses the
 * optimization instead of corrupting IR.
 */

typedef struct {
  int iv;
  int init_v;
  bool init_is_const;
  int64_t init;
  int update_v;
  size_t phi_idx;
  size_t update_idx;
  int64_t step;
  int64_t pre_label;
  int64_t latch_label;
} basic_iv_t;

typedef struct {
  int64_t header_label;
  size_t header_idx;
  size_t back_idx;
  size_t header_block;
  size_t latch_block;
  basic_iv_t ivs[32];
  size_t iv_count;
} iv_loop_t;

static int iv_root_copy(const nyr_func_t *f, const int *defs, int value);

static bool iv_period_two_select(const nyr_func_t *f, const int *defs,
                                 const nyr_cfg_t *cfg, const bool *loop_member,
                                 int induction, int term_value,
                                 int64_t *true_value, int64_t *false_value) {
  int root = iv_root_copy(f, defs, term_value);
  if (root < 0 || root >= f->next_value || defs[root] < 0)
    return false;
  const nyr_inst_t *select = &f->data[(size_t)defs[root]];
  if (select->op != NYIR_SELECT_I64 || select->a < 0 || select->b < 0 ||
      select->c < 0 || !nyr_const_i64(f, defs, select->b, true_value) ||
      !nyr_const_i64(f, defs, select->c, false_value))
    return false;

  int condition = iv_root_copy(f, defs, select->a);
  if (condition < 0 || condition >= f->next_value || defs[condition] < 0)
    return false;
  const nyr_inst_t *compare = &f->data[(size_t)defs[condition]];
  if (compare->op != NYIR_CMP_I64 ||
      (compare->cmp != NYIR_CMP_EQ && compare->cmp != NYIR_CMP_NE))
    return false;
  int parity = -1;
  int64_t zero = 1;
  if (nyr_const_i64(f, defs, compare->a, &zero) && zero == 0)
    parity = compare->b;
  else {
    zero = 1;
    if (nyr_const_i64(f, defs, compare->b, &zero) && zero == 0)
      parity = compare->a;
  }
  if (parity < 0)
    return false;
  parity = iv_root_copy(f, defs, parity);
  if (parity < 0 || parity >= f->next_value || defs[parity] < 0)
    return false;
  const nyr_inst_t *mask = &f->data[(size_t)defs[parity]];
  if (mask->op != NYIR_AND_I64)
    return false;
  int parity_source = -1;
  int64_t one = 0;
  if (nyr_const_i64(f, defs, mask->a, &one) && one == 1)
    parity_source = mask->b;
  else if (nyr_const_i64(f, defs, mask->b, &one) && one == 1)
    parity_source = mask->a;
  if (parity_source < 0)
    return false;
  parity_source = iv_root_copy(f, defs, parity_source);
  if (parity_source == induction)
    return true;
  if (parity_source < 0 || parity_source >= f->next_value ||
      defs[parity_source] < 0)
    return false;
  const nyr_inst_t *sum = &f->data[(size_t)defs[parity_source]];
  if (sum->op != NYIR_ADD_I64)
    return false;
  int invariant = -1;
  if (iv_root_copy(f, defs, sum->a) == induction)
    invariant = iv_root_copy(f, defs, sum->b);
  else if (iv_root_copy(f, defs, sum->b) == induction)
    invariant = iv_root_copy(f, defs, sum->a);
  if (invariant < 0 || invariant == induction || invariant >= f->next_value ||
      defs[invariant] < 0)
    return false;
  size_t def_idx = (size_t)defs[invariant];
  if (def_idx >= f->len || cfg->inst_block[def_idx] >= cfg->block_count ||
      loop_member[cfg->inst_block[def_idx]])
    return false;
  return true;
}

/*
 * Resolve a value through COPY chains.  The front end and mem2reg leave
 * `mov` instructions between PHIs and their uses; matching through them
 * keeps every pattern below robust regardless of copy-propagation timing.
 */
static int iv_root_copy(const nyr_func_t *f, const int *defs, int value) {
  return nyr_strip_copy_chain(f, defs, value, 0);
}

static int64_t wrap_mul64(int64_t a, int64_t b) {
  return (int64_t)((uint64_t)a * (uint64_t)b);
}

static int64_t wrap_add(int64_t a, int64_t b) {
  return (int64_t)((uint64_t)a + (uint64_t)b);
}

/*
 * Exact floor/ceil division by a positive k for the representable i64 range
 * used by the trip-count formulas below (no overflow on a >= -(2^63-1)).
 */
static int64_t iv_div_floor(int64_t a, int64_t k) {
  if (a >= 0)
    return a / k;
  return -((-(a + 1)) / k + 1);
}

static int64_t iv_div_ceil(int64_t a, int64_t k) {
  return -iv_div_floor(-a, k);
}

/*
 * Resolve a compile-time i64 expression through COPY and pure arithmetic
 * definitions.  This deliberately refuses operations whose runtime behavior
 * is not a total, unambiguous i64 constant (for example division by zero).
 */
static bool iv_const_fold_depth(const nyr_func_t *f, const int *defs, int v,
                                int depth, int64_t *out) {
  if (!f || !defs || depth > 16 || v < 0 || v >= f->next_value)
    return false;
  if (nyr_const_i64(f, defs, v, out))
    return true;
  int di = defs[v];
  if (di < 0 || (size_t)di >= f->len)
    return false;
  const nyr_inst_t *in = &f->data[(size_t)di];
  if (in->op == NYIR_COPY)
    return iv_const_fold_depth(f, defs, in->a, depth + 1, out);
  int64_t a = 0, b = 0;
  if (in->a < 0 || in->b < 0 ||
      !iv_const_fold_depth(f, defs, in->a, depth + 1, &a) ||
      !iv_const_fold_depth(f, defs, in->b, depth + 1, &b))
    return false;
  uint64_t ua = (uint64_t)a, ub = (uint64_t)b;
  switch (in->op) {
  case NYIR_ADD_I64:
    *out = wrap_add(a, b);
    return true;
  case NYIR_SUB_I64:
    *out = (int64_t)(ua - ub);
    return true;
  case NYIR_MUL_I64:
    *out = wrap_mul64(a, b);
    return true;
  case NYIR_DIV_I64:
    if (b == 0 || (a == INT64_MIN && b == -1))
      return false;
    *out = a / b;
    return true;
  case NYIR_MOD_I64:
    if (b == 0 || (a == INT64_MIN && b == -1))
      return false;
    *out = a % b;
    return true;
  case NYIR_AND_I64:
    *out = (int64_t)(ua & ub);
    return true;
  case NYIR_OR_I64:
    *out = (int64_t)(ua | ub);
    return true;
  case NYIR_XOR_I64:
    *out = (int64_t)(ua ^ ub);
    return true;
  case NYIR_SHL_I64:
    if (b < 0 || b >= 64)
      return false;
    *out = (int64_t)(ua << (unsigned)b);
    return true;
  case NYIR_SAR_I64:
    if (b < 0 || b >= 64)
      return false;
    *out = a < 0 ? (int64_t)(ua >> (unsigned)b) : a >> (unsigned)b;
    if (a < 0 && b != 0)
      *out |= (int64_t)(UINT64_MAX << (64u - (unsigned)b));
    return true;
  default:
    return false;
  }
}

static bool iv_const_fold(const nyr_func_t *f, const int *defs, int v,
                          int64_t *out) {
  return iv_const_fold_depth(f, defs, v, 0, out);
}

/*
 * Front ends commonly materialize a boolean comparison as an i64 and then
 * compare that value with zero before branching.  Recover the source
 * comparison so counted-loop analysis sees the induction variable and bound.
 * `inverted` records whether the wrapper's truth value is the inverse of the
 * wrapped comparison; the caller folds that into the selected branch edge.
 */
static const nyr_inst_t *iv_unwrap_boolean_compare(const nyr_func_t *f,
                                                   const int *defs,
                                                   const nyr_inst_t *cmp,
                                                   bool *inverted) {
  if (!f || !defs || !cmp || !inverted)
    return cmp;
  for (unsigned depth = 0; depth < 4; ++depth) {
    if (cmp->op != NYIR_CMP_I64 ||
        (cmp->cmp != NYIR_CMP_EQ && cmp->cmp != NYIR_CMP_NE))
      break;
    int64_t constant = 0;
    const nyr_inst_t *inner = NULL;
    int left = iv_root_copy(f, defs, cmp->a);
    int right = iv_root_copy(f, defs, cmp->b);
    if (left >= 0 && left < f->next_value && defs[left] >= 0 &&
        f->data[(size_t)defs[left]].op == NYIR_CMP_I64 &&
        iv_const_fold(f, defs, cmp->b, &constant)) {
      inner = &f->data[(size_t)defs[left]];
    } else if (right >= 0 && right < f->next_value && defs[right] >= 0 &&
               f->data[(size_t)defs[right]].op == NYIR_CMP_I64 &&
               iv_const_fold(f, defs, cmp->a, &constant)) {
      inner = &f->data[(size_t)defs[right]];
    }
    /*
     * A comparison result is exactly 0 or 1. Other constants do not express
     * a transparent boolean conversion and must remain unsupported.
     */
    if (!inner || (constant != 0 && constant != 1))
      break;
    bool same_truth = (cmp->cmp == NYIR_CMP_EQ) == (constant == 1);
    if (!same_truth)
      *inverted = !*inverted;
    cmp = inner;
  }
  return cmp;
}

static bool insert_inst(nyr_func_t *f, size_t at, nyr_inst_t in) {
  if (!f || at > f->len || !nir_ensure_inst_space(f, 1))
    return false;
  memmove(&f->data[at + 1], &f->data[at], (f->len - at) * sizeof(*f->data));
  f->data[at] = in;
  f->len++;
  return true;
}

static size_t find_label_idx(const nyr_func_t *f, int64_t label) {
  if (!f)
    return SIZE_MAX;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_LABEL && f->data[i].imm == label)
      return i;
  return SIZE_MAX;
}

static size_t find_backedge_idx(const nyr_func_t *f, int64_t header_label,
                                int64_t latch_label) {
  size_t latch_idx = find_label_idx(f, latch_label);
  if (latch_idx == SIZE_MAX)
    return SIZE_MAX;
  for (size_t i = latch_idx + 1; i < f->len; ++i) {
    if (f->data[i].op == NYIR_LABEL)
      break;
    if (f->data[i].op == NYIR_BR && f->data[i].imm == header_label)
      return i;
  }
  return SIZE_MAX;
}

static size_t header_phi_end(const nyr_func_t *f, size_t header_idx) {
  size_t at = header_idx + 1;
  while (at < f->len &&
         (f->data[at].op == NYIR_PHI || f->data[at].op == NYIR_NOP))
    at++;
  return at;
}

static bool iv_loop_members(const nyr_cfg_t *cfg, const iv_loop_t *lp,
                            bool *member) {
  return cfg && lp && member &&
         nyr_cfg_natural_loop_blocks(cfg, lp->latch_block, lp->header_block,
                                     member, cfg->block_count);
}

/*
 * The closed-form rewrite deletes [header_idx+1, exit_idx) and replaces the
 * header with the formula plus an unconditional branch to the exit.  That is
 * only safe when every block overlapping the deleted range is either a
 * natural-loop member (deleted with the loop) or pure glue reachable
 * exclusively from inside the loop: a label/NOP/branch-only block whose
 * predecessors are all loop members.  This is deliberately more precise than
 * a naive "members fill the whole span" comparison: the front end routinely
 * leaves an empty exit-gate block (L: br <exit>) between the loop header and
 * the latch, which a member==span check rejects even though deleting it with
 * the loop is sound.
 *
 * A loop-member instruction survives deletion only when it has no
 * observable effect: pure scalar computation over SSA values. Stores,
 * calls, raw loads, allocation, division/modulo (implicit zero-divide
 * trap), and returns must abort the rewrite -- the closed-form sum
 * replaces the whole span, so any side effect inside it would vanish.
 */
static bool iv_member_deletable(const nyr_inst_t *in) {
  switch (in->op) {
  case NYIR_LABEL:
  case NYIR_NOP:
  case NYIR_BR:
  case NYIR_BR_IF:
    return true;
  case NYIR_RET:
  case NYIR_DIV_I64:
  case NYIR_MOD_I64:
    return false;
  default:
    break;
  }
  const unsigned forbidden =
      NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_WRITE_LOCAL |
      NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_READ_LOCAL | NYIR_EFFECT_CALL |
      NYIR_EFFECT_MAY_TRAP | NYIR_EFFECT_ALLOCATION |
      NYIR_EFFECT_UNKNOWN_SIDE_EFFECT | NYIR_EFFECT_IO | NYIR_EFFECT_THREAD |
      NYIR_EFFECT_FFI | NYIR_EFFECT_FENV | NYIR_EFFECT_VOLATILE;
  return (nyr_inst_effects(in) & forbidden) == 0;
}

static bool iv_trace_enabled(void) {
  static _Atomic int cached = -1;
  int v = cached;
  if (v < 0) {
    v = getenv("NY_TRACE_IV_ELIM") != NULL ? 1 : 0;
    cached = v;
  }
  return v != 0;
}

static bool iv_no_budget_enabled(void) {
  static _Atomic int cached = -1;
  int v = cached;
  if (v < 0) {
    v = getenv("NYTRIX_NO_IV_WORK_BUDGET") != NULL ? 1 : 0;
    cached = v;
  }
  return v != 0;
}

static bool iv_dump_enabled(void) {
  static _Atomic int cached = -1;
  int v = cached;
  if (v < 0) {
    v = getenv("NYTRIX_DUMP_IV_ELIM") != NULL ? 1 : 0;
    cached = v;
  }
  return v != 0;
}

static bool iv_loop_removal_safe(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                 const bool *member, const iv_loop_t *lp,
                                 size_t header_idx, size_t exit_idx,
                                 int acc_value, int iv_exit_ok) {
  if (!f || !cfg || !member || !lp || header_idx >= exit_idx)
    return false;
  size_t trailing_blocks = 0;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    size_t bs = cfg->block_start[b];
    size_t be = cfg->block_end[b];
    if (member[b]) {
      /*
       * Loop body: check every member block regardless of layout order so
       * trailing latch/body blocks removed after exit_idx are also safe.
       */
      if (bs >= exit_idx) {
        if (++trailing_blocks > 64)
          return false;
        if (b != lp->header_block)
          for (size_t e = cfg->pred_offsets[b]; e < cfg->pred_offsets[b + 1]; ++e)
            if (!member[cfg->pred_blocks[e]])
              return false;
      }
      for (size_t i = bs; i < be; ++i)
        if (!iv_member_deletable(&f->data[i])) {
          if (iv_trace_enabled())
            fprintf(stderr,
                    "[iv-elim] loop deletion rejects member block=%zu inst=%zu "
                    "op=%s effects=0x%x\n",
                    b, i, nyr_op_name(f->data[i].op),
                    nyr_effective_effects(&f->data[i]));
          return false;
        }
      continue;
    }
    if (be <= header_idx + 1 || bs >= exit_idx)
      continue; /* no overlap with the deleted range */
    /*
     * Non-member block inside the deletion range must be removable glue.
     */
    for (size_t e = cfg->pred_offsets[b]; e < cfg->pred_offsets[b + 1]; ++e)
      if (!member[cfg->pred_blocks[e]]) {
        if (iv_trace_enabled())
          fprintf(stderr,
                  "[iv-elim] loop deletion rejects glue block=%zu: predecessor "
                  "block=%zu is outside loop\n",
                  b, cfg->pred_blocks[e]);
        return false;
      }
    for (size_t i = bs; i < be; ++i) {
      nyr_op_t op = f->data[i].op;
      if (op != NYIR_LABEL && op != NYIR_NOP && op != NYIR_BR) {
        if (iv_trace_enabled())
          fprintf(stderr,
                  "[iv-elim] loop deletion rejects non-glue block=%zu inst=%zu "
                  "op=%s\n",
                  b, i, nyr_op_name(op));
        return false;
      }
    }
  }
  /*
   * Reject if any value other than acc_value (or static exit-known iv) defined
   * in a loop member block escapes to a non-member instruction.
   */
  bool *removed_def = calloc((size_t)(f->next_value > 0 ? f->next_value : 1),
                             sizeof(bool));
  if (!removed_def)
    return false;
  for (size_t b = 0; b < cfg->block_count; ++b)
    if (member[b])
      for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
        int dst = f->data[i].dst;
        if (dst >= 0 && dst < f->next_value && dst != acc_value &&
            dst != iv_exit_ok)
          removed_def[dst] = true;
      }
  bool ok = true;
  for (size_t i = 0; ok && i < f->len; ++i) {
    size_t ub = cfg->inst_block[i];
    if (ub < cfg->block_count && member[ub])
      continue;
    const nyr_inst_t *in = &f->data[i];
    const int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < 6; ++k)
      if (ops[k] >= 0 && ops[k] < f->next_value && removed_def[ops[k]])
        ok = false;
    for (size_t k = 0; k < in->extra_args_len; ++k)
      if (in->extra_args[k] >= 0 && in->extra_args[k] < f->next_value &&
          removed_def[in->extra_args[k]])
        ok = false;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].value >= 0 &&
          in->phi_incoming[k].value < f->next_value &&
          removed_def[in->phi_incoming[k].value])
        ok = false;
  }
  free(removed_def);
  return ok;
}

static bool find_loops(const nyr_func_t *f, const nyr_cfg_t *cfg,
                       const int *defs, iv_loop_t *loops, size_t *count) {
  if (!f || !cfg || !defs || !loops || !count)
    return false;
  *count = 0;
  for (size_t back = 0; back < f->len && *count < 32; ++back) {
    const nyr_inst_t *br = &f->data[back];
    if (br->op != NYIR_BR || br->imm < 0)
      continue;
    size_t latch = cfg->inst_block[back];
    size_t header = SIZE_MAX;
    if (!nyr_cfg_block_for_label(cfg, br->imm, &header) ||
        !nyr_cfg_is_backedge(cfg, latch, header))
      continue;

    iv_loop_t lp = {.header_label = br->imm,
                    .header_idx = cfg->block_start[header],
                    .back_idx = back,
                    .header_block = header,
                    .latch_block = latch};
    bool stk_member[256];
    bool heap_member = cfg->block_count > 256;
    bool *member = heap_member
                       ? calloc(cfg->block_count, sizeof(*member))
                       : stk_member;
    if (!member)
      return false;
    if (!heap_member)
      memset(member, 0, cfg->block_count * sizeof(*member));
    if (!iv_loop_members(cfg, &lp, member)) {
      if (heap_member)
        free(member);
      return false;
    }
    int64_t latch_label = cfg->block_label[latch];
    for (size_t i = cfg->block_start[header];
         i < cfg->block_end[header] && lp.iv_count < 32; ++i) {
      const nyr_inst_t *phi = &f->data[i];
      if (phi->op != NYIR_PHI || phi->dst < 0 || phi->phi_incoming_len != 2)
        continue;
      int init_v = -1, update_v = -1;
      int64_t pre_label = -1;
      for (size_t k = 0; k < 2; ++k) {
        if (phi->phi_incoming[k].predecessor_label == latch_label)
          update_v = phi->phi_incoming[k].value;
        else {
          init_v = phi->phi_incoming[k].value;
          pre_label = phi->phi_incoming[k].predecessor_label;
        }
      }
      if (init_v < 0 || update_v < 0 || update_v >= f->next_value ||
          defs[update_v] < 0)
        continue;
      size_t ui = (size_t)defs[update_v];
      if (ui == i || ui >= f->len || !member[cfg->inst_block[ui]])
        continue;
      const nyr_inst_t *up = &f->data[ui];
      int step_v = -1;
      int64_t step = 0;
      if (up->op == NYIR_ADD_I64 && up->dst == update_v) {
        if (iv_root_copy(f, defs, up->a) == phi->dst)
          step_v = up->b;
        else if (iv_root_copy(f, defs, up->b) == phi->dst)
          step_v = up->a;
      } else if (up->op == NYIR_SUB_I64 && up->dst == update_v &&
                 iv_root_copy(f, defs, up->a) == phi->dst) {
        step_v = up->b;
        if (nyr_const_i64(f, defs, step_v, &step))
          step = (int64_t)(0u - (uint64_t)step);
        step_v = -2; /* already decoded */
      }
      if (step_v == -1)
        continue;
      if (step_v >= 0 && !iv_const_fold(f, defs, step_v, &step))
        continue;
      if (step == 0)
        continue;
      basic_iv_t *iv = &lp.ivs[lp.iv_count++];
      *iv = (basic_iv_t){.iv = phi->dst,
                         .init_v = init_v,
                         .update_v = update_v,
                         .phi_idx = i,
                         .update_idx = ui,
                         .step = step,
                         .pre_label = pre_label,
                         .latch_label = latch_label};
      iv->init_is_const = iv_const_fold(f, defs, init_v, &iv->init);
    }
    if (lp.iv_count)
      loops[(*count)++] = lp;
    if (heap_member)
      free(member);
  }
  return true;
}

/*
 * Replace the canonical, constant-bound loop
 *
 *   i = phi(0, i + 1); sum = phi(0, sum + i)
 *   if i >= N: exit; otherwise backedge
 *
 * with a fall-through preheader-to-exit path returning N*(N-1)/2.  This is
 * intentionally narrow: deleting the whole header/body range keeps PHI
 * predecessor sets valid, unlike replacing the accumulator PHI in place.
 *
 * A header PHI `w = phi(w0, w + ws)` with constant w0/ws that advances once per
 * iteration of the controlling loop. Strength reduction rewrites `i * c` into
 * exactly this shape, so `s = s + i * c` reaches this pass as `s = s + w`.
 * Its value at iteration t is w0 + ws * t, which is the linear-accumulator
 * form the closed-form sum already handles.
 */
static bool iv_secondary_linear(const nyr_func_t *f, const int *defs,
                                size_t header_idx, size_t phi_end, int root,
                                int latch_label, int64_t *w0_out,
                                int64_t *ws_out) {
  if (root < 0 || root >= f->next_value || defs[root] < 0)
    return false;
  size_t di = (size_t)defs[root];
  if (di <= header_idx || di >= phi_end)
    return false;
  const nyr_inst_t *w = &f->data[di];
  if (w->op != NYIR_PHI || w->phi_incoming_len != 2)
    return false;
  int init = -1, update = -1;
  for (size_t k = 0; k < w->phi_incoming_len; ++k) {
    if (w->phi_incoming[k].predecessor_label == latch_label)
      update = w->phi_incoming[k].value;
    else
      init = w->phi_incoming[k].value;
  }
  int64_t w0 = 0;
  int update_root = iv_root_copy(f, defs, update);
  if (init < 0 || update < 0 || !nyr_const_i64(f, defs, init, &w0) ||
      update_root < 0 || update_root >= f->next_value || defs[update_root] < 0)
    return false;
  const nyr_inst_t *add = &f->data[(size_t)defs[update_root]];
  if (add->op != NYIR_ADD_I64 || add->dst != update_root)
    return false;
  int other = -1;
  if (iv_root_copy(f, defs, add->a) == root)
    other = add->b;
  else if (iv_root_copy(f, defs, add->b) == root)
    other = add->a;
  int64_t ws = 0;
  if (other < 0 || !nyr_const_i64(f, defs, other, &ws))
    return false;
  *w0_out = w0;
  *ws_out = ws;
  return true;
}

/*
 * Exact affine expressions over at most one invariant SSA value, evaluated
 * modulo 2^64. State transitions and predicates must be fully constant.
 */
typedef struct {
  uint64_t c, k;
} iv_cycle_expr_t;

typedef struct {
  const nyr_func_t *f;
  const nyr_cfg_t *cfg;
  const iv_loop_t *loop;
  const int *defs;
  int state, invariant;
  uint64_t current;
  unsigned state_count;
  int states[4];
  uint64_t currents[4];
  unsigned fuel;
} iv_cycle_eval_t;

static bool iv_cycle_raw(const nyr_inst_t *in) {
  return (in->scalar_class == NYIR_SCALAR_UNKNOWN ||
          in->scalar_class == NYIR_SCALAR_I64_RAW) &&
         !(in->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME));
}

/*
 * No guessed ranges or arbitrary constant execution. The fuel bounds both
 * expression depth and repeated traversal of DAGs. A runtime leaf must be a
 * previously computed scalar SSA value which dominates the loop.
 */
static bool iv_cycle_eval(iv_cycle_eval_t *ev, int value, unsigned depth,
                          bool symbolic, iv_cycle_expr_t *out) {
  if (depth > 24 || !ev->fuel || value < 0 || value >= ev->f->next_value)
    return false;
  --ev->fuel;
  if (value == ev->state) {
    *out = (iv_cycle_expr_t){ev->current, 0};
    return true;
  }
  for (unsigned j = 0; j < ev->state_count; ++j)
    if (value == ev->states[j]) {
      *out = (iv_cycle_expr_t){ev->currents[j], 0};
      return true;
    }
  int di = ev->defs[value];
  if (di < 0 || (size_t)di >= ev->f->len)
    return false;
  const nyr_inst_t *in = &ev->f->data[di];
  if (!iv_cycle_raw(in))
    return false;
  if (in->op == NYIR_CONST_I64) {
    *out = (iv_cycle_expr_t){(uint64_t)in->imm, 0};
    return true;
  }
  if (symbolic && (size_t)di < ev->loop->header_idx &&
      in->op != NYIR_COPY &&
      nyr_cfg_dominates(ev->cfg, ev->cfg->inst_block[di],
                        ev->loop->header_block)) {
    if (ev->invariant >= 0 && ev->invariant != value)
      return false;
    ev->invariant = value;
    *out = (iv_cycle_expr_t){0, 1};
    return true;
  }
  if (nyr_effective_effects(in) != NYIR_EFFECT_NONE)
    return false;
  iv_cycle_expr_t a, b;
  if (!iv_cycle_eval(ev, in->a, depth + 1, symbolic, &a))
    return false;
  if (in->op == NYIR_COPY) {
    *out = a;
    return true;
  }
  if (!iv_cycle_eval(ev, in->b, depth + 1, symbolic, &b))
    return false;
  switch (in->op) {
  case NYIR_ADD_I64:
    *out = (iv_cycle_expr_t){a.c + b.c, a.k + b.k}; return true;
  case NYIR_SUB_I64:
    *out = (iv_cycle_expr_t){a.c - b.c, a.k - b.k}; return true;
  case NYIR_MUL_I64:
    if (a.k && b.k) return false;
    *out = (iv_cycle_expr_t){a.c * b.c, a.k * b.c + a.c * b.k}; return true;
  case NYIR_SHL_I64:
    if (b.k || b.c >= 64) return false;
    *out = (iv_cycle_expr_t){a.c << b.c, a.k << b.c}; return true;
  case NYIR_SELECT_I64: {
    iv_cycle_expr_t c;
    if (a.k || !iv_cycle_eval(ev, in->c, depth + 1, symbolic, &c))
      return false;
    *out = a.c ? b : c;
    return true;
  }
  default: break;
  }
  if (a.k || b.k)
    return false;
  out->k = 0;
  switch (in->op) {
  case NYIR_AND_I64: out->c = a.c & b.c; return true;
  case NYIR_OR_I64: out->c = a.c | b.c; return true;
  case NYIR_XOR_I64: out->c = a.c ^ b.c; return true;
  case NYIR_SAR_I64:
    if (b.c >= 64) return false;
    out->c = a.c >> b.c;
    if ((int64_t)a.c < 0 && b.c) out->c |= UINT64_MAX << (64u - b.c);
    return true;
  case NYIR_CMP_I64:
    if (in->imm != 0) return false;
    switch (in->cmp) {
    case NYIR_CMP_EQ: out->c = a.c == b.c; return true;
    case NYIR_CMP_NE: out->c = a.c != b.c; return true;
    case NYIR_CMP_LT: out->c = (int64_t)a.c < (int64_t)b.c; return true;
    case NYIR_CMP_LE: out->c = (int64_t)a.c <= (int64_t)b.c; return true;
    case NYIR_CMP_GT: out->c = (int64_t)a.c > (int64_t)b.c; return true;
    case NYIR_CMP_GE: out->c = (int64_t)a.c >= (int64_t)b.c; return true;
    }
    return false;
  default: return false;
  }
}

/*
 * Fold a sum of a pure periodic state recurrence. Prove an exact cycle by
 * returning to the initial state, then multiply its contribution by the
 * number of whole cycles and account for the remainder. No workload names,
 * assumed periods or guessed ranges; unknown states simply stay in the loop.
 */
static int iv_periodic_sum_disabled(void) {
  static _Atomic int cached = -1;
  int v = atomic_load_explicit(&cached, memory_order_relaxed);
  if (v < 0) {
    v = getenv("NYTRIX_NO_PERIODIC_SUM") != NULL ? 1 : 0;
    atomic_store_explicit(&cached, v, memory_order_relaxed);
  }
  return v;
}

static int iv_invariant_sum_disabled(void) {
  static _Atomic int cached = -1;
  int v = atomic_load_explicit(&cached, memory_order_relaxed);
  if (v < 0) {
    v = getenv("NYTRIX_NO_IV_INVARIANT_SUM") != NULL ? 1 : 0;
    atomic_store_explicit(&cached, v, memory_order_relaxed);
  }
  return v;
}

static int iv_exit_value_disabled(void) {
  static _Atomic int cached = -1;
  int v = atomic_load_explicit(&cached, memory_order_relaxed);
  if (v < 0) {
    v = getenv("NYTRIX_NO_IV_EXIT_VALUE") != NULL ? 1 : 0;
    atomic_store_explicit(&cached, v, memory_order_relaxed);
  }
  return v;
}

static bool iv_periodic_sum(const nyr_func_t *f, const nyr_cfg_t *cfg,
                            const iv_loop_t *lp, const int *defs,
                            const bool *members, const basic_iv_t *index,
                            const nyr_inst_t *cmp, int64_t cmp_const,
                            size_t exit_idx, size_t exit_cond_block,
                            int accumulator, int term, int64_t extra,
                            int64_t trips,
                            iv_cycle_expr_t *total, int *invariant) {
  enum { MAX_PERIOD = 1024, MAX_EVAL_FUEL = 256, MAX_BODY = 128 };
  size_t phi_end = header_phi_end(f, lp->header_idx);
  if (iv_periodic_sum_disabled() || trips < 8 ||
      exit_cond_block != lp->header_block || exit_idx <= lp->back_idx ||
      exit_idx - lp->header_idx > MAX_BODY ||
      phi_end - lp->header_idx < 4 || phi_end - lp->header_idx > 9 ||
      !iv_cycle_raw(cmp) || cmp->imm != 0 ||
      (ny_i128)index->init + (ny_i128)trips * index->step > INT64_MAX)
    return false;
  /*
   * Independently validate the constant counter inputs with the same exact
   * evaluator used for the cycle. Do not rely on a width-changing constant
   * fold or a range assumption made by an earlier pass.
   */
  iv_cycle_eval_t counter = {.f = f, .cfg = cfg, .loop = lp, .defs = defs,
                              .state = -1, .invariant = -1,
                              .fuel = MAX_EVAL_FUEL};
  iv_cycle_expr_t initial, limit, increment;
  int limit_v = iv_root_copy(f, defs, cmp->a) == index->iv ? cmp->b : cmp->a;
  const nyr_inst_t *update = &f->data[index->update_idx];
  int step_v = iv_root_copy(f, defs, update->a) == index->iv ? update->b
                                                           : update->a;
  if (!iv_cycle_eval(&counter, index->init_v, 0, false, &initial) ||
      !iv_cycle_eval(&counter, limit_v, 0, false, &limit) ||
      !iv_cycle_eval(&counter, step_v, 0, false, &increment) ||
      initial.c != (uint64_t)index->init || limit.c != (uint64_t)cmp_const ||
      (update->op == NYIR_SUB_I64 ? 0u - increment.c : increment.c) !=
          (uint64_t)index->step)
    return false;
  /*
   * Every iteration must execute exactly one latch. Reject internal branches,
   * nested loops, nonlocal entries, address-taken labels and extra live-outs.
   */
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (members[b] && b != lp->header_block && b != lp->latch_block)
      return false;
  }
  size_t h = lp->header_block, l = lp->latch_block;
  if (h == l || cfg->pred_offsets[h + 1] - cfg->pred_offsets[h] != 2 ||
      cfg->pred_offsets[l + 1] - cfg->pred_offsets[l] != 1 ||
      cfg->pred_blocks[cfg->pred_offsets[l]] != h ||
      cfg->succ_offsets[l + 1] - cfg->succ_offsets[l] != 1 ||
      cfg->succ_blocks[cfg->succ_offsets[l]] != h)
    return false;
  for (size_t i = lp->header_idx; i < exit_idx; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL) {
      if (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN) return false;
      continue;
    }
    if (in->op == NYIR_NOP || in->op == NYIR_BR || in->op == NYIR_BR_IF) {
      if (in->flags & NYIR_INST_F_CONSTANT_TIME) return false;
      continue;
    }
    if (!iv_cycle_raw(in) || nyr_effective_effects(in) != NYIR_EFFECT_NONE)
      return false;
  }
  /*
   * The existing rewrite keeps only the accumulator's exit value.
   */
  nyr_use_def_t uses = {0};
  if (!nyr_build_use_def(f, &uses))
    return false;
  bool liveout_ok = true;
  for (size_t i = lp->header_idx + 1; i < exit_idx && liveout_ok; ++i) {
    int v = f->data[i].dst;
    if (v < 0 || v == accumulator || (size_t)v >= uses.value_count)
      continue;
    for (size_t u = uses.offsets[v]; u < uses.offsets[v + 1]; ++u)
      if (uses.users[u] <= lp->header_idx || uses.users[u] >= exit_idx) {
        liveout_ok = false;
        break;
      }
  }
  nyr_use_def_free(&uses);
  if (!liveout_ok)
    return false;
  /*
   * Try independent, constant-seeded state PHIs. The state evolution must
   * never depend on the symbolic invariant or on another loop-carried value.
   */
  for (size_t p = lp->header_idx + 1; p < phi_end; ++p) {
    const nyr_inst_t *phi = &f->data[p];
    if (phi->op != NYIR_PHI || phi->dst == index->iv ||
        phi->dst == accumulator || phi->phi_incoming_len != 2)
      continue;
    int seed_v = -1, next_v = -1;
    for (size_t k = 0; k < 2; ++k) {
      if (phi->phi_incoming[k].predecessor_label == index->latch_label)
        next_v = phi->phi_incoming[k].value;
      else if (phi->phi_incoming[k].predecessor_label == index->pre_label)
        seed_v = phi->phi_incoming[k].value;
    }
    iv_cycle_eval_t ev = {.f = f, .cfg = cfg, .loop = lp, .defs = defs,
                          .state = -1, .invariant = -1, .fuel = MAX_EVAL_FUEL};
    iv_cycle_expr_t seed;
    if (next_v < 0 || !iv_cycle_eval(&ev, seed_v, 0, false, &seed))
      continue;
    ev.state = phi->dst;
    ev.current = seed.c;
    iv_cycle_expr_t prefix[MAX_PERIOD + 1];
    prefix[0] = (iv_cycle_expr_t){0, 0};
    for (unsigned k = 1; k <= MAX_PERIOD && k <= (uint64_t)trips / 4; ++k) {
      iv_cycle_expr_t contribution, next;
      ev.fuel = MAX_EVAL_FUEL;
      if (!iv_cycle_eval(&ev, term, 0, true, &contribution) ||
          !iv_cycle_eval(&ev, next_v, 0, false, &next))
        break;
      prefix[k] = (iv_cycle_expr_t){prefix[k - 1].c + contribution.c +
                                        (uint64_t)extra,
                                    prefix[k - 1].k + contribution.k};
      if (next.c == seed.c) {
        uint64_t cycles = (uint64_t)trips / k, rem = (uint64_t)trips % k;
        *total = (iv_cycle_expr_t){prefix[k].c * cycles + prefix[rem].c,
                                   prefix[k].k * cycles + prefix[rem].k};
        *invariant = ev.invariant;
        return true;
      }
      ev.current = next.c;
    }
  }
  /*
   * A coupled recurrence may have a transient prefix before reaching a
   * cycle. Track the exact tuple, updating all state lanes simultaneously.
   */
  iv_cycle_eval_t ev = {.f=f, .cfg=cfg, .loop=lp, .defs=defs,
                        .state=-1, .invariant=-1, .fuel=MAX_EVAL_FUEL};
  int next_v[4];
  for (size_t p = lp->header_idx + 1; p < phi_end; ++p) {
    const nyr_inst_t *phi = &f->data[p];
    if (phi->op != NYIR_PHI || phi->dst == index->iv || phi->dst == accumulator)
      continue;
    if (phi->phi_incoming_len != 2 || ev.state_count == 4) return false;
    int seed_v = -1, nv = -1;
    for (size_t j = 0; j < 2; ++j) {
      if (phi->phi_incoming[j].predecessor_label == index->pre_label)
        seed_v = phi->phi_incoming[j].value;
      if (phi->phi_incoming[j].predecessor_label == index->latch_label)
        nv = phi->phi_incoming[j].value;
    }
    iv_cycle_expr_t seed;
    /*
     * Do not expose already collected loop PHIs to seed evaluation.
     */
    iv_cycle_eval_t se = ev; se.state_count = 0; se.fuel = MAX_EVAL_FUEL;
    if (nv < 0 || !iv_cycle_eval(&se, seed_v, 0, false, &seed)) return false;
    unsigned j = ev.state_count++;
    ev.states[j] = phi->dst; ev.currents[j] = seed.c; next_v[j] = nv;
  }
  if (!ev.state_count) return false;
  uint64_t history[MAX_PERIOD + 1][4];
  iv_cycle_expr_t prefix[MAX_PERIOD + 1];
  unsigned table[2 * MAX_PERIOD] = {0};
  prefix[0] = (iv_cycle_expr_t){0,0};
  for (unsigned k = 0; k <= MAX_PERIOD && k <= (uint64_t)trips / 4; ++k) {
    uint64_t hash = UINT64_C(0x9e3779b97f4a7c15);
    for (unsigned j = 0; j < ev.state_count; ++j)
      hash ^= ev.currents[j] + UINT64_C(0x9e3779b97f4a7c15) + (hash << 6) + (hash >> 2);
    unsigned slot = (unsigned)hash & (2 * MAX_PERIOD - 1);
    while (table[slot]) {
      unsigned start = table[slot] - 1;
      if (!memcmp(history[start], ev.currents, ev.state_count*sizeof(uint64_t))) {
        unsigned period = k-start;
        uint64_t count = ((uint64_t)trips-start)/period;
        unsigned rem = (unsigned)(((uint64_t)trips-start)%period);
        *total = (iv_cycle_expr_t){prefix[start].c + count*(prefix[k].c-prefix[start].c) + prefix[start+rem].c-prefix[start].c,
                                   prefix[start].k + count*(prefix[k].k-prefix[start].k) + prefix[start+rem].k-prefix[start].k};
        *invariant = ev.invariant;
        return true;
      }
      slot = (slot+1) & (2 * MAX_PERIOD - 1);
    }
    if (k == MAX_PERIOD) break;
    table[slot] = k+1;
    memcpy(history[k],ev.currents,ev.state_count*sizeof(uint64_t));
    ev.fuel = MAX_EVAL_FUEL;
    iv_cycle_expr_t contribution, next[4];
    if (!iv_cycle_eval(&ev,term,0,true,&contribution)) break;
    bool ok = true;
    for (unsigned j = 0; j < ev.state_count; ++j)
      if (!iv_cycle_eval(&ev,next_v[j],0,false,&next[j])) { ok=false; break; }
    if (!ok) break;
    prefix[k+1] = (iv_cycle_expr_t){prefix[k].c+contribution.c+(uint64_t)extra,
                                    prefix[k].k+contribution.k};
    for (unsigned j = 0; j < ev.state_count; ++j) ev.currents[j] = next[j].c;
  }
  return false;
}

static bool closed_form_constant_sum(nyr_func_t *f, const nyr_cfg_t *cfg,
                                     const iv_loop_t *lp, const int *defs) {
#define IV_CF_REJECT(reason)                                         \
  do {                                                               \
    free(loop_member);                                               \
    if (iv_trace_enabled())                                          \
      fprintf(stderr, "[iv-elim] rejected header=L%lld reason=%s\n", \
              (long long)lp->header_label, reason);                  \
    return false;                                                    \
  } while (0)
  if (!f || !cfg || !lp || !defs || lp->header_idx >= lp->back_idx)
    return false;
  bool *loop_member = calloc(cfg->block_count, sizeof(*loop_member));
  if (!loop_member ||
      !nyr_cfg_natural_loop_blocks(cfg, lp->latch_block, lp->header_block,
                                   loop_member, cfg->block_count))
    IV_CF_REJECT("natural-loop-analysis-failed");
  const nyr_inst_t *cmp = NULL;
  bool exit_taken_edge = false; /* exit is the BR_IF's TAKEN target */
  size_t exit_idx = SIZE_MAX;
  size_t exit_cond_block = SIZE_MAX;
  size_t exit_edge_block = SIZE_MAX;
  int64_t exit_label = -1;
  for (size_t i = lp->header_idx; i < lp->back_idx; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_BR_IF || in->a < 0 || in->imm < 0 ||
        in->a >= f->next_value || defs[in->a] < 0)
      continue;
    const nyr_inst_t *candidate = &f->data[(size_t)defs[in->a]];
    if (candidate->op != NYIR_CMP_I64)
      continue;
    size_t target_block = SIZE_MAX;
    for (size_t b = 0; b < cfg->block_count; ++b)
      if (cfg->block_label[b] == in->imm) {
        target_block = b;
        break;
      }
    const size_t cond_block = cfg->inst_block[i];
    if (cond_block >= cfg->block_count)
      continue;
    size_t outside_block = SIZE_MAX;
    bool taken_is_exit = false;
    for (size_t e = cfg->succ_offsets[cond_block];
         e < cfg->succ_offsets[cond_block + 1]; ++e) {
      size_t succ = cfg->succ_blocks[e];
      if (succ >= cfg->block_count || loop_member[succ])
        continue;
      outside_block = succ;
      taken_is_exit = succ == target_block;
      break;
    }
    if (outside_block == SIZE_MAX)
      continue;
    size_t resolved_block = outside_block;
    /*
     * A conditional's implicit false edge can first enter an unlabeled
     * branch-only glue block. Follow that edge to its explicit exit label;
     * the glue itself is removed with the loop and cannot be the new target.
     */
    for (size_t hop = 0;
         hop < cfg->block_count && cfg->block_label[resolved_block] < 0;
         ++hop) {
      size_t bs = cfg->block_start[resolved_block];
      size_t be = cfg->block_end[resolved_block];
      int64_t next_label = -1;
      bool only_glue = true;
      for (size_t j = bs; j < be; ++j) {
        const nyr_inst_t *glue = &f->data[j];
        if (glue->op == NYIR_BR)
          next_label = glue->imm;
        else if (glue->op != NYIR_LABEL && glue->op != NYIR_NOP)
          only_glue = false;
      }
      if (!only_glue || next_label < 0)
        break;
      size_t next_block = SIZE_MAX;
      for (size_t b = 0; b < cfg->block_count; ++b)
        if (cfg->block_label[b] == next_label) {
          next_block = b;
          break;
        }
      if (next_block >= cfg->block_count || loop_member[next_block])
        break;
      resolved_block = next_block;
    }
    exit_label = cfg->block_label[resolved_block];
    exit_idx = exit_label >= 0 ? find_label_idx(f, exit_label) : SIZE_MAX;
    if (exit_idx == SIZE_MAX || exit_idx <= lp->header_idx)
      continue;
    bool comparison_inverted = false;
    cmp = iv_unwrap_boolean_compare(f, defs, candidate, &comparison_inverted);
    exit_taken_edge = taken_is_exit ^ comparison_inverted;
    exit_cond_block = cond_block;
    exit_edge_block = outside_block;
    break;
  }
  if (exit_idx == SIZE_MAX || !cmp)
    IV_CF_REJECT("no-valid-exit-comparison");
  /*
   * The closed form assumes every iteration reaches the chosen induction
   * guard. A break or other early exit adds another edge out of the natural
   * loop; replacing that loop with the trip-count formula would execute
   * iterations the source never reaches. Keep those loops intact.
   */
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!loop_member[b])
      continue;
    for (size_t e = cfg->succ_offsets[b]; e < cfg->succ_offsets[b + 1]; ++e) {
      size_t succ = cfg->succ_blocks[e];
      if (succ < cfg->block_count && !loop_member[succ] &&
          (b != exit_cond_block || succ != exit_edge_block))
        IV_CF_REJECT("additional-loop-exit");
    }
  }
  if (iv_trace_enabled())
    fprintf(stderr,
            "[iv-elim] candidate header=L%lld back=%zu exit=%zu "
            "cmp_predicate=%d exit_taken=%d exit_label=L%lld\n",
            (long long)lp->header_label, lp->back_idx, exit_idx, cmp->cmp,
            exit_taken_edge, (long long)exit_label);

  /*
   * Trip-count math assumes `cmp` spells the CONTINUE condition
   * (continue while i < N). When the chosen exit is the BR_IF's taken
   * edge, the branch condition is the EXIT predicate and the continue
   * condition is its inversion. Keeping the raw polarity substituted a
   * finite formula for an inverted-orientation loop (zero-trip or
   * non-terminating).
   */
  nyr_cmp_t cont_cmp = exit_taken_edge ? iv_cmp_invert(cmp->cmp) : cmp->cmp;

  /*
   * Defer iv_loop_removal_safe until after acc_value is selected below so
   * member blocks placed after exit_idx and escaping uses of non-accumulator
   * values are both checked accurately.
   */

  /*
   * The loop counter has a constant init and step.  The bound is either a
   * compile-time expression or an SSA value, and the runtime path supports
   * increasing strict/inclusive upper bounds.
   */
  const basic_iv_t *index = NULL;
  bool index_on_a = false;
  int64_t cmp_const = 0;
  int cmp_value = -1;
  bool runtime_bound = false;
  for (size_t i = 0; i < lp->iv_count; ++i) {
    const basic_iv_t *iv = &lp->ivs[i];
    if (!iv->init_is_const || iv->step == 0)
      continue;
    if (iv_root_copy(f, defs, cmp->a) == iv->iv) {
      index = iv;
      index_on_a = true;
      if (iv_const_fold(f, defs, cmp->b, &cmp_const))
        break;
      cmp_value = cmp->b;
      runtime_bound = true;
      break;
    }
    if (iv_root_copy(f, defs, cmp->b) == iv->iv) {
      index = iv;
      index_on_a = false;
      if (iv_const_fold(f, defs, cmp->a, &cmp_const))
        break;
      cmp_value = cmp->a;
      runtime_bound = true;
      break;
    }
  }
  if (runtime_bound)
    cmp_value = iv_root_copy(f, defs, cmp_value);
  /*
   * Runtime formulas support increasing counters with either strict or
   * inclusive upper bounds.  The initial value and step remain constants,
   * while the bound is an SSA value.
   */
  if (!index || index->step <= 0 ||
      (runtime_bound &&
       (!index_on_a || (cont_cmp != NYIR_CMP_LT && cont_cmp != NYIR_CMP_LE)))) {
    if (iv_trace_enabled())
      fprintf(
          stderr,
          "[iv-elim] loop header=L%lld cmp=%s a=v%d(root=v%d) b=v%d(root=v%d) "
          "index=%s step=%lld runtime=%d orientation=%d continue_cmp=%d\n",
          (long long)lp->header_label, nyr_op_name(cmp->op), cmp->a,
          iv_root_copy(f, defs, cmp->a), cmp->b, iv_root_copy(f, defs, cmp->b),
          index ? "yes" : "no", (long long)(index ? index->step : 0),
          runtime_bound, index_on_a, cont_cmp);
    IV_CF_REJECT("unsupported-induction-or-comparison");
  }
  if (runtime_bound && (cmp_value < 0 || cmp_value >= f->next_value))
    IV_CF_REJECT("invalid-runtime-bound-value");
  /*
   * Iteration count.  For a counter increasing by k > 0, only the
   * `while i < N` / `while i <= N` forms terminate; their mirrored forms
   * (N < i, N <= i) either never run or loop forever and are never
   * eliminated.  With init i0 and bound N:
   *   i <  N / N > i  -> ceil((N-i0)/k)   iterations
   *   i <= N / N >= i -> floor((N-i0)/k) + 1
   * clamped to zero when the counter starts past the bound.
   */
  int64_t trip_count = 0;
  int64_t i0 = index->init;
  int64_t step = index->step;
  if (runtime_bound && i0 < 0)
    IV_CF_REJECT("negative-runtime-induction-init");
  if (!runtime_bound) {
    if (i0 < 0 || cmp_const < 0)
      IV_CF_REJECT("negative-constant-trip-range");
    switch (cont_cmp) {
    case NYIR_CMP_LT:
      trip_count = index_on_a ? iv_div_ceil(cmp_const - i0, step) : 0;
      break;
    case NYIR_CMP_LE:
      trip_count = index_on_a ? iv_div_floor(cmp_const - i0, step) + 1 : 0;
      break;
    case NYIR_CMP_GT:
      trip_count = index_on_a ? 0 : iv_div_ceil(cmp_const - i0, step);
      break;
    case NYIR_CMP_GE:
      trip_count = index_on_a ? 0 : iv_div_floor(cmp_const - i0, step) + 1;
      break;
    default:
      IV_CF_REJECT("unsupported-loop-comparison");
    }
    if (trip_count <= 0)
      IV_CF_REJECT("nonpositive-static-trip-count");
  }
  int64_t bound = trip_count;

  /*
   * A loop-invariant local bound may be loaded in the loop header itself.
   * The closed-form rewrite removes that load with the loop, so recreate it
   * once before the formula. Only do this when the local is not assigned in
   * any removed loop block; otherwise the original load is iteration-varying.
   */
  nyr_inst_t bound_reload = {0};
  bool need_bound_reload = false;
  if (runtime_bound && cmp_value >= 0 && cmp_value < f->next_value) {
    int cmp_def = defs[cmp_value];
    if (cmp_def >= 0 && (size_t)cmp_def > lp->header_idx &&
        (size_t)cmp_def < exit_idx) {
      const nyr_inst_t *load = &f->data[cmp_def];
      if (load->op != NYIR_LOAD_LOCAL) {
        if (iv_trace_enabled())
          fprintf(stderr,
                  "[iv-elim] runtime bound v%d is defined by %s at i%d inside "
                  "the removed loop\n",
                  cmp_value, nyr_op_name(load->op), cmp_def);
        IV_CF_REJECT("runtime-bound-not-rematerializable");
      }
      for (size_t b = 0; b < cfg->block_count; ++b) {
        if (!loop_member[b])
          continue;
        for (size_t j = cfg->block_start[b]; j < cfg->block_end[b]; ++j) {
          const nyr_inst_t *in = &f->data[j];
          if (in->op == NYIR_STORE_LOCAL && in->imm == load->imm)
            IV_CF_REJECT("runtime-bound-local-mutated-in-loop");
        }
      }
      bound_reload = *load;
      bound_reload.dst = f->next_value++;
      cmp_value = bound_reload.dst;
      need_bound_reload = true;
    }
  }

  int acc_value = -1;
  int64_t acc_init = 0;
  int acc_power = 0;
  int64_t acc_scale = 1;
  int64_t acc_offset = 0;
  int acc_offset_value = -1;
  bool acc_secondary = false;
  int64_t sec_i0 = 0, sec_step = 0;
  int64_t period_two_true = 0;
  int64_t period_two_false = 0;
  iv_cycle_expr_t periodic_total = {0, 0};
  int periodic_invariant = -1;
  for (size_t i = lp->header_idx + 1; i < header_phi_end(f, lp->header_idx);
       ++i) {
    const nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI || phi->dst == index->iv ||
        phi->phi_incoming_len != 2)
      continue;
    int init = -1, update = -1;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      if (phi->phi_incoming[k].predecessor_label == index->latch_label)
        update = phi->phi_incoming[k].value;
      else
        init = phi->phi_incoming[k].value;
    }
    int64_t initial = 0;
    int update_root = iv_root_copy(f, defs, update);
    if (init < 0 || update < 0 || !nyr_const_i64(f, defs, init, &initial) ||
        update_root < 0 || update_root >= f->next_value ||
        defs[update_root] < 0)
      continue;
    const nyr_inst_t *add = &f->data[(size_t)defs[update_root]];
    if (add->op != NYIR_ADD_I64 || add->dst != update_root)
      continue;
    int other = -1;
    int64_t extra_c = 0;
    int dynamic_extra = -1;
    int acc_root = phi->dst;
    if (iv_root_copy(f, defs, add->a) == acc_root && add->b >= 0)
      other = add->b;
    else if (iv_root_copy(f, defs, add->b) == acc_root && add->a >= 0)
      other = add->a;
    else if (add->a >= 0 && add->a < f->next_value && defs[add->a] >= 0 &&
             f->data[(size_t)defs[add->a]].op == NYIR_ADD_I64) {
      const nyr_inst_t *inner = &f->data[(size_t)defs[add->a]];
      int offset = iv_root_copy(f, defs, inner->a) == acc_root   ? inner->b
                   : iv_root_copy(f, defs, inner->b) == acc_root ? inner->a
                                                                 : -1;
      if (offset >= 0) {
        if (nyr_const_i64(f, defs, offset, &extra_c)) {
          other = add->b;
        } else if (nyr_const_i64(f, defs, add->b, &extra_c)) {
          other = offset;
        } else {
          int root = iv_root_copy(f, defs, offset);
          int def = root >= 0 && root < f->next_value ? defs[root] : -1;
          size_t block = def >= 0 && (size_t)def < lp->header_idx
                             ? cfg->inst_block[def]
                             : SIZE_MAX;
          if (block < cfg->block_count && !loop_member[block] &&
              nyr_cfg_dominates(cfg, block, lp->header_block)) {
            dynamic_extra = root;
            other = add->b;
          }
        }
      }
    } else if (add->b >= 0 && add->b < f->next_value && defs[add->b] >= 0 &&
               f->data[(size_t)defs[add->b]].op == NYIR_ADD_I64) {
      const nyr_inst_t *inner = &f->data[(size_t)defs[add->b]];
      int offset = iv_root_copy(f, defs, inner->a) == acc_root   ? inner->b
                   : iv_root_copy(f, defs, inner->b) == acc_root ? inner->a
                                                                 : -1;
      if (offset >= 0) {
        if (nyr_const_i64(f, defs, offset, &extra_c)) {
          other = add->a;
        } else if (nyr_const_i64(f, defs, add->a, &extra_c)) {
          other = offset;
        } else {
          int root = iv_root_copy(f, defs, offset);
          int def = root >= 0 && root < f->next_value ? defs[root] : -1;
          size_t block = def >= 0 && (size_t)def < lp->header_idx
                             ? cfg->inst_block[def]
                             : SIZE_MAX;
          if (block < cfg->block_count && !loop_member[block] &&
              nyr_cfg_dominates(cfg, block, lp->header_block)) {
            dynamic_extra = root;
            other = add->a;
          }
        }
      }
    }
    if (other < 0)
      continue;
    int other_root = iv_root_copy(f, defs, other);
    if (other_root == index->iv) {
      /*
       * s = s + i
       */
      acc_value = phi->dst;
      acc_init = initial;
      acc_power = 1;
      acc_scale = 1;
      acc_offset = extra_c;
      acc_offset_value = dynamic_extra;
      break;
    }
    if (dynamic_extra < 0 && other_root != phi->dst &&
        iv_secondary_linear(f, defs, lp->header_idx,
                            header_phi_end(f, lp->header_idx), other_root,
                            index->latch_label, &sec_i0, &sec_step)) {
      /*
       * s = s + w, with w a second linear induction variable (typically
       * the strength-reduced `i * c`).
       */
      acc_value = phi->dst;
      acc_init = initial;
      acc_power = 1;
      acc_scale = 1;
      acc_offset = extra_c;
      acc_secondary = true;
      break;
    }
    if (!runtime_bound && dynamic_extra < 0 &&
        iv_periodic_sum(f, cfg, lp, defs, loop_member, index, cmp, cmp_const,
                        exit_idx, exit_cond_block, phi->dst, other, extra_c,
                        bound, &periodic_total, &periodic_invariant)) {
      acc_value = phi->dst;
      acc_init = initial;
      acc_power = 5;
      break;
    }
    /*
     * Invariant: adding loop-invariant inv (+ extra_c) T times equals acc_init + T*extra_c + T*inv mod 2^64; NYTRIX_NO_IV_INVARIANT_SUM=1 disables.
     */
    if (!runtime_bound && dynamic_extra < 0 && other_root >= 0 &&
        other_root < f->next_value && other_root != phi->dst &&
        other_root != index->iv && !iv_invariant_sum_disabled()) {
      int def = defs[other_root];
      bool invariant = def < 0;
      if (!invariant && (size_t)def < f->len) {
        size_t db = cfg->inst_block[(size_t)def];
        invariant = db < cfg->block_count && !loop_member[db] &&
                    nyr_cfg_dominates(cfg, db, lp->header_block);
      }
      if (invariant) {
        acc_value = phi->dst;
        acc_init = initial;
        acc_power = 5;
        periodic_total = (iv_cycle_expr_t){
            .c = (uint64_t)wrap_mul64(bound, extra_c),
            .k = (uint64_t)bound};
        periodic_invariant = other_root;
        break;
      }
    }
    if (other_root >= 0 && other_root < f->next_value &&
        defs[other_root] >= 0) {
      const nyr_inst_t *term = &f->data[(size_t)defs[other_root]];
      if (term->op == NYIR_ADD_I64 &&
          ((iv_root_copy(f, defs, term->a) == index->iv && term->b >= 0) ||
           (iv_root_copy(f, defs, term->b) == index->iv && term->a >= 0))) {
        int const_op =
            iv_root_copy(f, defs, term->a) == index->iv ? term->b : term->a;
        int64_t c = 0;
        if (nyr_const_i64(f, defs, const_op, &c)) {
          /*
           * s = s + (i + c)
           */
          acc_value = phi->dst;
          acc_init = initial;
          acc_power = 1;
          acc_scale = 1;
          acc_offset = wrap_add(extra_c, c);
          break;
        }
      } else if (term->op == NYIR_MUL_I64 &&
                 ((iv_root_copy(f, defs, term->a) == index->iv &&
                   term->b >= 0) ||
                  (iv_root_copy(f, defs, term->b) == index->iv &&
                   term->a >= 0))) {
        int other_op =
            iv_root_copy(f, defs, term->a) == index->iv ? term->b : term->a;
        int64_t c = 0;
        if (nyr_const_i64(f, defs, other_op, &c)) {
          /*
           * s = s + i * c
           */
          acc_value = phi->dst;
          acc_init = initial;
          acc_power = 1;
          acc_scale = c;
          acc_offset = extra_c;
          break;
        }
        if (iv_root_copy(f, defs, other_op) == index->iv) {
          /*
           * s = s + i*i
           */
          acc_value = phi->dst;
          acc_init = initial;
          acc_power = 2;
          break;
        }
        if (other_op < f->next_value && defs[other_op] >= 0) {
          const nyr_inst_t *square_def = &f->data[(size_t)defs[other_op]];
          if (square_def->op == NYIR_MUL_I64 &&
              (iv_root_copy(f, defs, square_def->a) == index->iv &&
               iv_root_copy(f, defs, square_def->b) == index->iv)) {
            /*
             * s = s + i*i*i
             */
            acc_value = phi->dst;
            acc_init = initial;
            acc_power = 3;
            break;
          }
        }
      } else if (term->op == NYIR_SHL_I64 &&
                 iv_root_copy(f, defs, term->a) == index->iv && term->b >= 0) {
        int64_t shift = 0;
        if (nyr_const_i64(f, defs, term->b, &shift) && shift >= 0 &&
            shift < 62) {
          /*
           * s = s + (i << shift)
           */
          acc_value = phi->dst;
          acc_init = initial;
          acc_power = 1;
          acc_scale = (int64_t)1 << shift;
          acc_offset = extra_c;
          break;
        }
      } else if (term->op == NYIR_SELECT_I64 && extra_c == 0 &&
                 !runtime_bound && bound >= 0 && (bound & 1) == 0 &&
                 (index->step & 1) != 0 &&
                 iv_period_two_select(f, defs, cfg, loop_member, index->iv,
                                      other_root, &period_two_true,
                                      &period_two_false)) {
        /*
         * A select driven by the low bit of (iv + invariant) alternates
         * between its two arms when the induction step is odd. For a
         * compile-time even trip count, every pair contributes each arm
         * exactly once, independent of the initial parity. This is enough to
         * fold common parity-counting and two-way periodic reductions without
         * manufacturing a speculative dynamic formula for odd trip counts.
         */
        acc_value = phi->dst;
        acc_init = initial;
        acc_power = 4;
        break;
      }
    }
  }

  if (acc_value < 0)
    IV_CF_REJECT("no-supported-linear-accumulator");
  /*
   * Invariant: after T iterations from i0_for_trips by step, header IV equals i0_for_trips + T*step mod 2^64 at loop exit; NYTRIX_NO_IV_EXIT_VALUE=1 disables.
   */
  int iv_exit_ok = (!runtime_bound && !iv_exit_value_disabled())
                       ? index->iv
                       : -1;
  if (!iv_loop_removal_safe(f, cfg, loop_member, lp, lp->header_idx, exit_idx,
                            acc_value, iv_exit_ok))
    IV_CF_REJECT("loop-has-nonremovable-instructions");
  /*
   * Runtime formulas support linear accumulators (acc_power == 1) with any
   * constant initial value: the formula emits acc_init as a CONST_I64 and
   * adds it to the closed-form sum.  Quadratic/cubic sums require a
   * constant trip count because the higher-order closed forms need T at
   * compile time.
   */
  if (runtime_bound && acc_power != 1)
    IV_CF_REJECT("runtime-nonlinear-accumulator");

  int64_t i0_for_trips = i0;
  if (acc_power == 1 && acc_secondary) {
    i0 = wrap_add(sec_i0, acc_offset);
    step = sec_step;
  } else if (acc_power == 1) {
    i0 = wrap_add(wrap_mul64(i0, acc_scale), acc_offset);
    step = wrap_mul64(step, acc_scale);
  }

  nyr_inst_t formula[52] = {0};
  size_t formula_count = 0;
  if (need_bound_reload)
    formula[formula_count++] = bound_reload;
  int result_value = -1;
  int iv_exit_value = -1;
  if (!runtime_bound && acc_offset_value < 0) {
    int64_t T = bound;
    /*
     * T*(T-1)/2 with the even factor halved first (exact mod 2^64).
     */
    int64_t hl = T, hr = T - 1;
    if ((hl & 1) == 0)
      hl /= 2;
    else
      hr /= 2;
    int64_t sum_j = wrap_mul64(hl, hr);
    int64_t total;
    if (acc_power == 5) {
      total = wrap_add(acc_init, (int64_t)periodic_total.c);
    } else if (acc_power == 4) {
      int64_t pair_sum = wrap_add(period_two_true, period_two_false);
      total = wrap_add(acc_init, wrap_mul64(T / 2, pair_sum));
    } else if (acc_power >= 2) {
      /*
       * s = s + i^p, p in {2, 3}.  Expand i = i0 + k*j and use the
       * closed forms for sum(j^2) and sum(j^3).
       */
      if (T > ((int64_t)1 << 62))
        IV_CF_REJECT("closed-form-intermediate-overflow");
      int64_t f1 = T, f2 = T - 1, f3 = 2 * T - 1;
      if ((f1 & 1) == 0)
        f1 /= 2;
      else if ((f2 & 1) == 0)
        f2 /= 2;
      else
        f3 /= 2;
      if (f1 % 3 == 0)
        f1 /= 3;
      else if (f2 % 3 == 0)
        f2 /= 3;
      else
        f3 /= 3;
      int64_t sum_j2 = wrap_mul64(wrap_mul64(f1, f2), f3);
      int64_t i0_sq = wrap_mul64(i0, i0);
      int64_t k_sq = wrap_mul64(step, step);
      total = acc_init;
      if (acc_power == 2) {
        total = wrap_add(total, wrap_mul64(T, i0_sq));
        total = wrap_add(
            total, wrap_mul64(wrap_mul64(i0, 2), wrap_mul64(step, sum_j)));
        total = wrap_add(total, wrap_mul64(k_sq, sum_j2));
      } else {
        int64_t sum_j3 = wrap_mul64(sum_j, sum_j);
        int64_t i0_cube = wrap_mul64(i0_sq, i0);
        int64_t k_cube = wrap_mul64(k_sq, step);
        total = wrap_add(total, wrap_mul64(T, i0_cube));
        total = wrap_add(
            total, wrap_mul64(wrap_mul64(wrap_mul64(i0_sq, step), 3), sum_j));
        total = wrap_add(
            total, wrap_mul64(wrap_mul64(wrap_mul64(i0, k_sq), 3), sum_j2));
        total = wrap_add(total, wrap_mul64(k_cube, sum_j3));
      }
    } else {
      /*
       * s = s + i: closed form is s0 + T*i0 + k*sum_j.
       */
      total = acc_init;
      total = wrap_add(total, wrap_mul64(T, i0));
      total = wrap_add(total, wrap_mul64(step, sum_j));
    }
    result_value = f->next_value++;
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                            .dst = result_value,
                                            .a = -1,
                                            .b = -1,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1,
                                            .imm = total};
    if (acc_power == 5 && periodic_total.k) {
      int coefficient = f->next_value++;
      int scaled = f->next_value++;
      int combined = f->next_value++;
      formula[formula_count++] = (nyr_inst_t){
          .op = NYIR_CONST_I64, .dst = coefficient, .a = -1, .b = -1,
          .c = -1, .d = -1, .e = -1, .f = -1,
          .imm = (int64_t)periodic_total.k};
      formula[formula_count++] = (nyr_inst_t){
          .op = NYIR_MUL_I64, .dst = scaled, .a = periodic_invariant,
          .b = coefficient, .c = -1, .d = -1, .e = -1, .f = -1};
      formula[formula_count++] = (nyr_inst_t){
          .op = NYIR_ADD_I64, .dst = combined, .a = result_value,
          .b = scaled, .c = -1, .d = -1, .e = -1, .f = -1};
      result_value = combined;
    }
    if (iv_exit_ok >= 0) {
      iv_exit_value = f->next_value++;
      formula[formula_count++] = (nyr_inst_t){
          .op = NYIR_CONST_I64,
          .dst = iv_exit_value,
          .a = -1,
          .b = -1,
          .c = -1,
          .d = -1,
          .e = -1,
          .f = -1,
          .imm = wrap_add(i0_for_trips, wrap_mul64(bound, index->step))};
    }
  } else {
    int zero = f->next_value++;
    int one = f->next_value++;
    int trip_step_value = f->next_value++;
    int step_value = f->next_value++;
    int init_value_for_trips = f->next_value++;
    int init_value = f->next_value++;
    int diff = f->next_value++;
    int in_range = f->next_value++;
    int mask = f->next_value++;
    int clamped = f->next_value++;
    int raw_trips = f->next_value++;
    int remainder = f->next_value++;
    int has_remainder = f->next_value++;
    int normalized_trips = f->next_value++;
    int trips = f->next_value++;
    int trips_minus_one = f->next_value++;
    int half = f->next_value++;
    int bit = f->next_value++;
    int paired_factor = f->next_value++;
    int sum_j = f->next_value++;
    int step_term = f->next_value++;
    int init_term = f->next_value++;
    int acc_value_const = f->next_value++;
    int base_sum = f->next_value++;
    result_value = f->next_value++;
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                            .dst = zero,
                                            .a = -1,
                                            .b = -1,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1,
                                            .imm = 0};
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                            .dst = one,
                                            .a = -1,
                                            .b = -1,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1,
                                            .imm = 1};
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                            .dst = trip_step_value,
                                            .a = -1,
                                            .b = -1,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1,
                                            .imm = index->step};
    formula[formula_count++] =
        (nyr_inst_t){.op = NYIR_CONST_I64,
                     .dst = step_value,
                     .a = -1,
                     .b = -1,
                     .c = -1,
                     .d = -1,
                     .e = -1,
                     .f = -1,
                     .imm = (step % 2 == 0) ? step / 2 : step};
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                            .dst = init_value_for_trips,
                                            .a = -1,
                                            .b = -1,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1,
                                            .imm = i0_for_trips};
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                            .dst = init_value,
                                            .a = -1,
                                            .b = -1,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1,
                                            .imm = i0};
    /*
     * The trip count uses the *original* loop counter initial value
     * (i0_for_trips), not the accumulator-adjusted i0.  When acc_offset
     * is nonzero (e.g. sum += 200 + i), the adjusted i0 would shift the
     * trip-count window by the offset, computing max(0, N-200) instead of
     * N and zeroing the result for small bounds.
     */
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_SUB_I64,
                                            .dst = diff,
                                            .a = cmp_value,
                                            .b = init_value_for_trips,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1};
    /*
     * `diff = N - i0` wraps when N is far below i0 (e.g. i0 = 2^62 and
     * N = INT64_MIN), which would make a `diff > 0` test report a positive
     * trip count for a loop that never runs.  Test N against i0 directly
     * instead: N - i0 cannot overflow whenever the direct comparison says
     * the loop runs, so the clamped diff is always genuine there.
     */
    formula[formula_count++] = (nyr_inst_t){
        .op = NYIR_CMP_I64,
        .dst = in_range,
        .a = cmp_value,
        .b = init_value_for_trips,
        .c = -1,
        .d = -1,
        .e = -1,
        .f = -1,
        .cmp = cont_cmp == NYIR_CMP_LT ? NYIR_CMP_GT : NYIR_CMP_GE};
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_SUB_I64,
                                            .dst = mask,
                                            .a = zero,
                                            .b = in_range,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1};
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_AND_I64,
                                            .dst = clamped,
                                            .a = diff,
                                            .b = mask,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1};
    if (cont_cmp == NYIR_CMP_LT) {
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_DIV_I64,
                                              .dst = raw_trips,
                                              .a = clamped,
                                              .b = trip_step_value,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1,
                                              .effects = NYIR_EFFECT_MAY_TRAP};
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_MOD_I64,
                                              .dst = remainder,
                                              .a = clamped,
                                              .b = trip_step_value,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1,
                                              .effects = NYIR_EFFECT_MAY_TRAP};
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_CMP_I64,
                                              .dst = has_remainder,
                                              .a = remainder,
                                              .b = zero,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1,
                                              .cmp = NYIR_CMP_NE};
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                              .dst = normalized_trips,
                                              .a = raw_trips,
                                              .b = has_remainder,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1};
    } else {
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_DIV_I64,
                                              .dst = raw_trips,
                                              .a = clamped,
                                              .b = trip_step_value,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1,
                                              .effects = NYIR_EFFECT_MAY_TRAP};
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                              .dst = normalized_trips,
                                              .a = raw_trips,
                                              .b = one,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1};
    }
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_AND_I64,
                                            .dst = trips,
                                            .a = normalized_trips,
                                            .b = mask,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1};
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_SUB_I64,
                                            .dst = trips_minus_one,
                                            .a = trips,
                                            .b = one,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1};
    if (step % 2 == 0) {
      /*
       * An even accumulator step absorbs the exact division by two:
       * step * T*(T-1)/2 == (step/2) * T*(T-1), modulo 2^64.
       * Halve the constant coefficient before multiplication, so no runtime
       * parity selection or overflowing product followed by division remains.
       * Trip-count computation still uses the original induction step.
       */
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_MUL_I64,
                                              .dst = sum_j,
                                              .a = trips,
                                              .b = trips_minus_one,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1};
    } else {
      /*
       * Choose the even factor before multiplying: for even T use
       * (T/2)*(T-1), and for odd T use ((T-1)/2)*T. Arithmetic shift
       * computes the selected half exactly, including T=0. Each product
       * retains the original wrapping-i64 semantics.
       */
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_SAR_I64,
                                              .dst = half,
                                              .a = trips,
                                              .b = one,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1};
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_AND_I64,
                                              .dst = bit,
                                              .a = trips,
                                              .b = one,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1};
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                              .dst = paired_factor,
                                              .a = trips_minus_one,
                                              .b = bit,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1};
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_MUL_I64,
                                              .dst = sum_j,
                                              .a = half,
                                              .b = paired_factor,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1};
    }
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_MUL_I64,
                                            .dst = step_term,
                                            .a = step_value,
                                            .b = sum_j,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1};
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_MUL_I64,
                                            .dst = init_term,
                                            .a = trips,
                                            .b = init_value,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1};
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                            .dst = acc_value_const,
                                            .a = -1,
                                            .b = -1,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1,
                                            .imm = acc_init};
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                            .dst = base_sum,
                                            .a = acc_value_const,
                                            .b = init_term,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1};
    formula[formula_count++] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                            .dst = result_value,
                                            .a = base_sum,
                                            .b = step_term,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1};
    if (acc_offset_value >= 0) {
      int offset_term = f->next_value++;
      int with_offset = f->next_value++;
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_MUL_I64,
                                              .dst = offset_term,
                                              .a = trips,
                                              .b = acc_offset_value,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1};
      formula[formula_count++] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                              .dst = with_offset,
                                              .a = result_value,
                                              .b = offset_term,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1};
      result_value = with_offset;
    }
  }

  /*
   * Bail if the exit block feeds a PHI from the removed loop: any value that
   * entered through the header's exit branch is a header PHI result whose
   * definition disappears with the loop body.  Only the accumulator, which
   * is rewritten to the closed-form constant below, can survive.
   */
  for (size_t i = exit_idx + 1; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL)
      break;
    if (in->op == NYIR_PHI)
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        if (in->phi_incoming[k].value != acc_value &&
            (iv_exit_value < 0 || in->phi_incoming[k].value != index->iv))
          IV_CF_REJECT("exit-phi-uses-removed-loop-value");
  }

  /*
   * Free the header PHI incoming arrays before the loop body is shifted out;
   * otherwise the memmove below leaks every header PHI's heap edges.
   */
  for (size_t i = lp->header_idx + 1; i < header_phi_end(f, lp->header_idx);
       ++i) {
    nyr_inst_t *phi = &f->data[i];
    if (phi->op == NYIR_PHI && phi->phi_incoming) {
      free(phi->phi_incoming);
      phi->phi_incoming = NULL;
      phi->phi_incoming_len = 0;
    }
  }

  /*
   * Replace the loop with: L0: <formula>; br <exit label>, followed by the
   * exit block shifted into place.  The header label is kept (the preheader
   * still falls through to it) and the explicit branch keeps the exit block
   * reachable, so the CFG stays fully connected for the verifier; the loop
   * body [header_idx+1, exit_idx) is removed.
   *
   * Record any loop-member blocks located after exit_idx so they can be
   * neutralized once the tail is shifted; otherwise dangling instructions in
   * unreachable trailing blocks reference the deleted header PHIs.
   */
  size_t trailing_starts[64];
  size_t trailing_ends[64];
  size_t trailing_count = 0;
  for (size_t b = 0; b < cfg->block_count && trailing_count < 64; ++b) {
    if (loop_member[b] && cfg->block_start[b] >= exit_idx) {
      trailing_starts[trailing_count] = cfg->block_start[b];
      trailing_ends[trailing_count] = cfg->block_end[b];
      trailing_count++;
    }
  }
  size_t body_removed = exit_idx - (lp->header_idx + 1);
  size_t tail_len = f->len - exit_idx;
  if (!nir_ensure_inst_space(f, formula_count + 1))
    IV_CF_REJECT("formula-instruction-allocation-failed");
  memmove(&f->data[lp->header_idx + formula_count + 2], &f->data[exit_idx],
          tail_len * sizeof(*f->data));
  memcpy(&f->data[lp->header_idx + 1], formula,
         formula_count * sizeof(*formula));
  f->data[lp->header_idx + formula_count + 1] =
      (nyr_inst_t){.op = NYIR_BR,
                   .dst = -1,
                   .a = -1,
                   .b = -1,
                   .c = -1,
                   .d = -1,
                   .e = -1,
                   .f = -1,
                   .imm = exit_label,
                   .effects = NYIR_EFFECT_CONTROL};
  f->len = f->len - body_removed + formula_count + 1;
  ssize_t shift_delta = (ssize_t)(formula_count + 1) - (ssize_t)body_removed;
  for (size_t k = 0; k < trailing_count; ++k) {
    size_t s = (size_t)((ssize_t)trailing_starts[k] + shift_delta);
    size_t e = (size_t)((ssize_t)trailing_ends[k] + shift_delta);
    for (size_t i = s; i < e && i < f->len; ++i) {
      free(f->data[i].phi_incoming);
      free(f->data[i].extra_args);
      free(f->data[i].arg_sizes);
      f->data[i] = (nyr_inst_t){.op = NYIR_NOP, .dst = -1, .a = -1, .b = -1,
                                .c = -1, .d = -1, .e = -1, .f = -1};
    }
  }

  /*
   * The exit block now sits right after the constant + branch.  Fix its
   * PHIs: the latch incoming edge is gone with the loop, and any value that
   * entered from the latch (the accumulator) is now the closed-form
   * constant from the preheader edge.
   */
  size_t exit_now = lp->header_idx + formula_count + 2;
  if (exit_now < f->len && f->data[exit_now].op == NYIR_LABEL)
    exit_now++;
  for (size_t i = exit_now; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL)
      break; /* past the exit block */
    if (in->op != NYIR_PHI)
      continue;
    size_t out = 0;
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      if (in->phi_incoming[k].predecessor_label == index->latch_label)
        continue; /* latch edge died with the loop */
      if (in->phi_incoming[k].value == acc_value)
        in->phi_incoming[k].value = result_value;
      else if (iv_exit_value >= 0 && in->phi_incoming[k].value == index->iv)
        in->phi_incoming[k].value = iv_exit_value;
      if (out != k)
        in->phi_incoming[out] = in->phi_incoming[k];
      out++;
    }
    if (out == 0) {
      /*
       * The exit value was only reachable through the loop: rewrite the
       * PHI to the closed-form constant so downstream code stays valid.
       */
      nyr_inst_t *phi = in;
      /*
       * Preserve the PHI's semantic/debug identity while invalidating facts
       * derived from its former incoming edges.
       */
      nir_make_copy(phi, result_value);
    } else if (out < in->phi_incoming_len) {
      nyr_phi_incoming_t *keep = malloc(out * sizeof(*keep));
      if (!keep)
        IV_CF_REJECT("exit-phi-edge-allocation-failed");
      memcpy(keep, in->phi_incoming, out * sizeof(*keep));
      free(in->phi_incoming);
      in->phi_incoming = keep;
      in->phi_incoming_len = out;
    }
  }

  /*
   * Redirect every remaining use of the accumulator to the constant.
   */
  if (!nyr_replace_all_uses(f, acc_value, result_value))
    IV_CF_REJECT("accumulator-use-rewrite-failed");
  if (iv_exit_value >= 0 && !nyr_replace_all_uses(f, index->iv, iv_exit_value))
    IV_CF_REJECT("iv-exit-use-rewrite-failed");
#undef IV_CF_REJECT
  free(loop_member);
  return true;
}

static bool value_only_used_by(const nyr_use_def_t *uses, int value,
                               size_t only_user) {
  if (!uses || value < 0 || (size_t)value >= uses->value_count)
    return false;
  size_t begin = uses->offsets[value], end = uses->offsets[value + 1];
  if (begin == end)
    return false;
  for (size_t i = begin; i < end; ++i)
    if (uses->users[i] != only_user)
      return false;
  return true;
}

static bool iv_uses_local_to_loop(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                  const bool *member, const nyr_use_def_t *uses,
                                  int value, const iv_loop_t *lp,
                                  size_t update_idx) {
  if (!f || !cfg || !member || !uses || !lp || value < 0 ||
      (size_t)value >= uses->value_count)
    return false;
  for (size_t u = uses->offsets[value]; u < uses->offsets[value + 1]; ++u) {
    size_t user = uses->users[u];
    if (user == update_idx)
      continue;
    if (user >= f->len || !member[cfg->inst_block[user]] ||
        f->data[user].op == NYIR_PHI)
      return false;
  }
  return true;
}

/*
 * Eliminate one redundant recurrence.
 */
static int eliminate_redundant_once(nyr_func_t *f, const nyr_cfg_t *cfg,
                                    const iv_loop_t *lp,
                                    const nyr_use_def_t *uses) {
  bool *member = calloc(cfg->block_count, sizeof(*member));
  if (!member || !iv_loop_members(cfg, lp, member)) {
    free(member);
    return -1;
  }
  for (size_t i = 0; i < lp->iv_count; ++i) {
    for (size_t j = i + 1; j < lp->iv_count; ++j) {
      const basic_iv_t *a = &lp->ivs[i], *b = &lp->ivs[j];
      if (a->step != b->step)
        continue;
      bool same_init =
          a->init_v == b->init_v ||
          (a->init_is_const && b->init_is_const && a->init == b->init);
      if (same_init) {
        if (!nyr_replace_all_uses(f, b->iv, a->iv) ||
            !nyr_replace_all_uses(f, b->update_v, a->update_v)) {
          free(member);
          return -1;
        }
        nyr_erase_instruction(f, b->phi_idx);
        nyr_erase_instruction(f, b->update_idx);
        free(member);
        return 1;
      }
      if (!a->init_is_const || !b->init_is_const ||
          !value_only_used_by(uses, b->update_v, b->phi_idx) ||
          !iv_uses_local_to_loop(f, cfg, member, uses, b->iv, lp,
                                 b->update_idx))
        continue;

      int64_t delta = (int64_t)((uint64_t)b->init - (uint64_t)a->init);
      int delta_v = f->next_value++;
      int adjusted = f->next_value++;
      size_t at = header_phi_end(f, lp->header_idx);
      if (!nir_ensure_inst_space(f, 2)) {
        free(member);
        return -1;
      }
      nyr_inst_t c = {.op = NYIR_CONST_I64,
                      .dst = delta_v,
                      .a = -1,
                      .b = -1,
                      .c = -1,
                      .d = -1,
                      .e = -1,
                      .f = -1,
                      .imm = delta};
      nyr_inst_t add = {.op = NYIR_ADD_I64,
                        .dst = adjusted,
                        .a = a->iv,
                        .b = delta_v,
                        .c = -1,
                        .d = -1,
                        .e = -1,
                        .f = -1,
                        .effects = NYIR_EFFECT_NONE};
      memmove(&f->data[at + 2], &f->data[at], (f->len - at) * sizeof(*f->data));
      f->data[at] = c;
      f->data[at + 1] = add;
      f->len += 2;
      /*
       * Indices at/after insertion moved by two.
       */
      size_t b_phi = b->phi_idx >= at ? b->phi_idx + 2 : b->phi_idx;
      size_t b_update = b->update_idx >= at ? b->update_idx + 2 : b->update_idx;
      if (!nyr_replace_all_uses(f, b->iv, adjusted)) {
        free(member);
        return -1;
      }
      nyr_erase_instruction(f, b_phi);
      nyr_erase_instruction(f, b_update);
      free(member);
      return 1;
    }
  }
  free(member);
  return 0;
}

/*
 * Pointer-form induction fold.
 *
 * An offset induction `d` (a header PHI stepping by a constant) whose every
 * in-loop use is an address `base + d` for one common loop-invariant `base`
 * can carry the address itself instead of the offset:
 *
 *   preheader: d0' = base + d0
 *   header:    d'  = phi(pre: d0', latch: d' + step)
 *
 * The latch step is unchanged because both forms advance by the same amount,
 * so memory operands name the induction register directly instead of
 * recomposing `base + index` on every iteration. The transformation rewrites
 * the existing PHI in place (no new loop-carried value), and it preserves
 * wrapping arithmetic because both sides add the same offsets modulo 2^64.
 *
 * Returns the common base value, or -1 when the uses do not fit the shape.
 * The folded address destinations are recorded in add_dst.
 */
static int iv_pointer_base(const nyr_func_t *f, const nyr_cfg_t *cfg,
                           const int *defs, const bool *member,
                           const nyr_use_def_t *uses, int induction,
                           size_t update_idx, int *add_dst, size_t add_cap,
                           size_t *add_n) {
  *add_n = 0;
  if (!f || !cfg || !defs || !member || !uses || induction < 0 ||
      induction >= f->next_value || update_idx >= f->len ||
      uses->offsets[induction] == uses->offsets[induction + 1])
    return -1;
  /*
   * Shifting the PHI by +base also shifts its latch update value by +base.
   * Reject if the update result feeds anything other than the header PHI.
   */
  int upd_v = f->data[update_idx].dst;
  if (upd_v < 0 || upd_v >= f->next_value)
    return -1;
  for (size_t uu = uses->offsets[upd_v]; uu < uses->offsets[upd_v + 1]; ++uu) {
    size_t upd_user = uses->users[uu];
    if (upd_user >= f->len || f->data[upd_user].op != NYIR_PHI ||
        f->data[upd_user].dst != induction)
      return -1;
  }
  int base = -1;
  for (size_t u = uses->offsets[induction]; u < uses->offsets[induction + 1];
       ++u) {
    size_t user = uses->users[u];
    if (user >= f->len)
      return -1;
    const nyr_inst_t *in = &f->data[user];
    if (!member[cfg->inst_block[user]] || in->op != NYIR_ADD_I64 ||
        in->dst < 0 ||
        (in->flags & (NYIR_INST_F_AFFINE_ADDR_BASE |
                      NYIR_INST_F_NARROW32 | NYIR_INST_F_NO_OVERFLOW)))
      return -1;
    if (in->a != induction && in->b != induction)
      return -1;
    /*
     * The recurrence itself stays: `d' = d' + step` advances the address by
     * exactly the same amount the offset form did.
     */
    if (user == update_idx)
      continue;
    int other = in->a == induction ? in->b : in->a;
    int64_t konst = 0;
    if (other < 0 || other == induction ||
        nyr_const_i64(f, defs, other, &konst))
      return -1; /* the base must be a real pointer value, not a literal */
    if (other < f->next_value && defs[other] >= 0 &&
        (size_t)defs[other] < f->len &&
        member[cfg->inst_block[(size_t)defs[other]]])
      return -1; /* the base must be loop-invariant */
    if (base < 0)
      base = other;
    else if (base != other)
      return -1;
    if (*add_n >= add_cap)
      return -1;
    add_dst[(*add_n)++] = in->dst;
  }
  return base;
}

/*
 * Replace the induction's offset uses by the induction itself. The address
 * ADDs are redundant once the induction holds the address, so they collapse
 * to copies (kept only to carry the in-bounds marker) or disappear entirely.
 */
static bool iv_pointer_redirect(nyr_func_t *f, const int *add_dst,
                                size_t add_n, int induction, int zero_c) {
  for (size_t k = 0; k < add_n; ++k) {
    size_t at = SIZE_MAX;
    for (size_t m = f->len; m-- > 0;)
      if (f->data[m].dst == add_dst[k]) {
        at = m;
        break;
      }
    if (at == SIZE_MAX)
      return false;
    if (f->data[at].flags & NYIR_INST_F_IN_BOUNDS_ADDR) {
      /*
       * Later tbuf analyses read the in-bounds marker from an ADD, which is
       * the only opcode allowed to carry it. `induction + 0` is the same
       * address and the emitter folds a zero displacement into the memory
       * operand, so the add itself costs nothing when the address feeds the
       * very next access.
       */
      if (zero_c < 0)
        return false;
      nyr_inst_t *add = &f->data[at];
      add->a = induction;
      add->b = zero_c;
      add->c = -1;
      add->d = -1;
      add->e = -1;
      add->f = -1;
      add->effects = nyr_inst_effects(add);
      nyr_clear_derived_facts(add);
      continue;
    }
    if (!nyr_replace_all_uses(f, add_dst[k], induction))
      return false;
    nyr_erase_instruction(f, at);
  }
  return true;
}

/*
 * Convert one loop's offset inductions into pointer-form ones. Only
 * inductions whose sole remaining role is addressing through a single
 * invariant base are converted, so offset arithmetic that other expressions
 * still consume keeps its original meaning.
 */
static int pointer_reduce_once(nyr_func_t *f, const nyr_cfg_t *cfg,
                               const int *defs, const iv_loop_t *lp,
                               const nyr_use_def_t *uses) {
  bool *member = calloc(cfg->block_count, sizeof(*member));
  if (!member || !iv_loop_members(cfg, lp, member)) {
    free(member);
    return -1;
  }
  int rc = 0;
  for (size_t v = 0; v < lp->iv_count && rc == 0; ++v) {
    const basic_iv_t *iv = &lp->ivs[v];
    if (iv->iv < 0 || iv->init_v < 0 || iv->phi_idx >= f->len ||
        iv->step == 0 || iv->pre_label < 0)
      continue;
    const nyr_inst_t *phi = &f->data[iv->phi_idx];
    if (phi->op != NYIR_PHI || phi->dst != iv->iv ||
        phi->phi_incoming_len != 2)
      continue;
    /*
     * The initializer must dominate the loop preheader, so an initializer
     * computed inside the loop is not foldable.
     */
    if (iv->init_v < f->next_value && defs[iv->init_v] >= 0 &&
        (size_t)defs[iv->init_v] < f->len &&
        member[cfg->inst_block[(size_t)defs[iv->init_v]]])
      continue;
    int add_dst[8];
    size_t add_n = 0;
    int base = iv_pointer_base(f, cfg, defs, member, uses, iv->iv,
                               iv->update_idx, add_dst, 8, &add_n);
    if (base < 0 || add_n == 0)
      continue;
    size_t pre_block = SIZE_MAX;
    if (!nyr_cfg_block_for_label(cfg, iv->pre_label, &pre_block) ||
        member[pre_block])
      continue;
    size_t pre_at = nyr_block_last_non_nop(f, cfg, pre_block);
    while (pre_at > cfg->block_start[pre_block] &&
           (f->data[pre_at - 1].op == NYIR_BR ||
            f->data[pre_at - 1].op == NYIR_BR_IF ||
            f->data[pre_at - 1].op == NYIR_RET ||
            f->data[pre_at - 1].op == NYIR_NOP))
      pre_at--;
    int init_p = f->next_value++;
    int zero_c = -1;
    for (size_t k = 0; k < add_n; ++k)
      for (size_t m = f->len; m-- > 0;)
        if (f->data[m].dst == add_dst[k] &&
            (f->data[m].flags & NYIR_INST_F_IN_BOUNDS_ADDR)) {
          zero_c = f->next_value++;
          k = add_n;
          break;
        }
    nyr_inst_t prime = {.op = NYIR_ADD_I64,
                        .dst = init_p,
                        .a = base,
                        .b = iv->init_v,
                        .c = -1,
                        .d = -1,
                        .e = -1,
                        .f = -1,
                        .scalar_class = NYIR_SCALAR_I64_RAW,
                        .effects = NYIR_EFFECT_NONE};
    if (!insert_inst(f, pre_at, prime)) {
      rc = -1;
      break;
    }
    if (zero_c >= 0) {
      nyr_inst_t z = {.op = NYIR_CONST_I64,
                      .dst = zero_c,
                      .a = -1,
                      .b = -1,
                      .c = -1,
                      .d = -1,
                      .e = -1,
                      .f = -1,
                      .imm = 0};
      if (!insert_inst(f, pre_at + 1, z)) {
        rc = -1;
        break;
      }
    }
    /*
     * Re-find the PHI after the insertion shifted instruction indices.
     */
    size_t phi_at = SIZE_MAX;
    for (size_t k = 0; k < f->len; ++k)
      if (f->data[k].dst == iv->iv && f->data[k].op == NYIR_PHI) {
        phi_at = k;
        break;
      }
    if (phi_at == SIZE_MAX) {
      rc = -1;
      break;
    }
    bool primed = false;
    for (size_t k = 0; k < f->data[phi_at].phi_incoming_len; ++k) {
      nyr_phi_incoming_t *in = &f->data[phi_at].phi_incoming[k];
      if (in->predecessor_label != iv->pre_label)
        continue;
      if (in->value != iv->init_v)
        break;
      in->value = init_p;
      primed = true;
      break;
    }
    nyr_clear_derived_facts(&f->data[phi_at]);
    if (!primed) {
      rc = -1;
      break;
    }
    if (!iv_pointer_redirect(f, add_dst, add_n, iv->iv, zero_c)) {
      rc = -1;
      break;
    }
    if (iv_trace_enabled())
      fprintf(stderr,
              "[iv-elim] pointer IV loop L%lld v%d base v%d adds=%zu\n",
              (long long)lp->header_label, iv->iv, base, add_n);
    rc = 1;
    break;
  }
  free(member);
  return rc;
}

/*
 * Strength-reduce one d = iv * K into a derived PHI recurrence:
 * d0 = init*K; d = phi(d0,d.next); d.next = d + step*K.
 */
static int strength_reduce_once(nyr_func_t *f, const nyr_cfg_t *cfg,
                                const int *defs, const iv_loop_t *lp,
                                const nyr_use_def_t *uses) {
  bool *member = calloc(cfg->block_count, sizeof(*member));
  if (!member || !iv_loop_members(cfg, lp, member)) {
    free(member);
    return -1;
  }
  for (size_t v = 0; v < lp->iv_count; ++v) {
    const basic_iv_t *iv = &lp->ivs[v];
    if (!iv->init_is_const)
      continue;
    for (size_t idx = 0; idx < f->len; ++idx) {
      if (!member[cfg->inst_block[idx]])
        continue;
      const nyr_inst_t *in = &f->data[idx];
      if (idx == iv->update_idx || in->dst < 0)
        continue;
      bool is_mul = in->op == NYIR_MUL_I64;
      bool is_shl = in->op == NYIR_SHL_I64;
      if (!is_mul && !is_shl)
        continue;
      int factor_v = -1;
      bool iv_on_left = iv_root_copy(f, defs, in->a) == iv->iv;
      bool iv_on_right = iv_root_copy(f, defs, in->b) == iv->iv;
      if (!iv_on_left && !iv_on_right)
        continue;
      if (is_shl && !iv_on_left)
        continue; /* only iv << const, never const << iv */
      factor_v = iv_on_left ? in->b : in->a;
      int64_t factor = 0;
      int old_dst = in->dst;
      nyr_op_t old_op = in->op;
      if (!nyr_const_i64(f, defs, factor_v, &factor))
        continue;
      if (is_mul) {
        if (factor == 0 || factor == 1 || factor == -1)
          continue;
      } else {
        /*
         * SHL: factor is the shift amount; scale is a power of two.
         */
        if (factor < 1 || factor > 62)
          continue;
        int64_t scaled = (int64_t)((uint64_t)1 << (unsigned)factor);
        if (scaled <= 1)
          continue;
        factor = scaled;
      }
      /*
       * The old scalar result may be used outside the loop only where the
       * header value dominates; normal SSA permits that, but keeping this
       * local makes the transform independent of exit-PHI conventions.
       */
      bool local = true;
      for (size_t u = uses->offsets[old_dst]; u < uses->offsets[old_dst + 1];
           ++u) {
        size_t user = uses->users[u];
        if (user <= idx || user >= f->len || !member[cfg->inst_block[user]]) {
          local = false;
          break;
        }
      }
      if (!local)
        continue;

      size_t pre_block = SIZE_MAX;
      if (!nyr_cfg_block_for_label(cfg, iv->pre_label, &pre_block))
        continue;
      size_t pre_at = cfg->block_end[pre_block];
      if (pre_at > 0) {
        nyr_op_t tail = f->data[pre_at - 1].op;
        if (tail == NYIR_BR || tail == NYIR_BR_IF || tail == NYIR_RET)
          pre_at--;
      }

      int init_c = f->next_value++;
      int step_c = f->next_value++;
      int dphi = f->next_value++;
      int dnext = f->next_value++;
      int64_t d0 = wrap_mul64(iv->init, factor);
      int64_t ds = wrap_mul64(iv->step, factor);
      if (!nir_ensure_inst_space(f, 4)) {
        free(member);
        return -1;
      }
      nyr_inst_t c0 = {.op = NYIR_CONST_I64,
                       .dst = init_c,
                       .a = -1,
                       .b = -1,
                       .c = -1,
                       .d = -1,
                       .e = -1,
                       .f = -1,
                       .imm = d0};
      nyr_inst_t cs = {.op = NYIR_CONST_I64,
                       .dst = step_c,
                       .a = -1,
                       .b = -1,
                       .c = -1,
                       .d = -1,
                       .e = -1,
                       .f = -1,
                       .imm = ds};
      if (!insert_inst(f, pre_at, c0) || !insert_inst(f, pre_at + 1, cs)) {
        free(member);
        return -1;
      }

      size_t hidx = find_label_idx(f, lp->header_label);
      if (hidx == SIZE_MAX) {
        free(member);
        return -1;
      }
      size_t phi_at = header_phi_end(f, hidx);
      nyr_phi_incoming_t *incoming = malloc(2 * sizeof(*incoming));
      if (!incoming) {
        free(member);
        return -1;
      }
      incoming[0] = (nyr_phi_incoming_t){.predecessor_label = iv->pre_label,
                                         .value = init_c};
      incoming[1] = (nyr_phi_incoming_t){.predecessor_label = iv->latch_label,
                                         .value = dnext};
      nyr_inst_t phi = {.op = NYIR_PHI,
                        .dst = dphi,
                        .a = -1,
                        .b = -1,
                        .c = -1,
                        .d = -1,
                        .e = -1,
                        .f = -1,
                        .phi_incoming = incoming,
                        .phi_incoming_len = 2};
      if (!insert_inst(f, phi_at, phi)) {
        free(incoming);
        free(member);
        return -1;
      }

      /*
       * Find the original operation by destination after the insertions.
       */
      size_t mul_idx = SIZE_MAX;
      for (size_t k = 0; k < f->len; ++k)
        if (f->data[k].dst == old_dst && f->data[k].op == old_op) {
          mul_idx = k;
          break;
        }
      if (mul_idx == SIZE_MAX || !nyr_replace_all_uses(f, old_dst, dphi)) {
        free(member);
        return -1;
      }
      nyr_erase_instruction(f, mul_idx);

      size_t back = find_backedge_idx(f, lp->header_label, iv->latch_label);
      if (back == SIZE_MAX) {
        free(member);
        return -1;
      }
      nyr_inst_t next = {.op = NYIR_ADD_I64,
                         .dst = dnext,
                         .a = dphi,
                         .b = step_c,
                         .c = -1,
                         .d = -1,
                         .e = -1,
                         .f = -1,
                         .effects = NYIR_EFFECT_NONE};
      if (!insert_inst(f, back, next)) {
        free(member);
        return -1;
      }
      free(member);
      return 1;
    }
  }
  free(member);
  return 0;
}

/*
 * Affine strength reduction. A multiply or shift by a constant whose operand
 * is affine in a basic IV of this loop,
 *
 *   x = (a*iv + b) * C     (b loop-invariant, a and C constants)
 *
 * advances by a*step*C per iteration, so it becomes its own IV:
 *
 *   preheader: x0 = clone of x with iv := init
 *   header:    w = phi(pre: x0, latch: w + a*step*C)
 *
 * This covers what the plain `iv * C` rewrite above cannot: non-constant
 * (loop-invariant) IV inits such as `k = i + 1`, and products of whole
 * affine expressions such as `(3*i + 5*k) * M` from a divisibility test or
 * `((k + 1) << 8) + j` row addressing. Arithmetic wraps, so the identity
 * holds modulo 2^64 for any step.
 */
typedef struct {
  const nyr_func_t *f;
  const int *defs;
  const nyr_cfg_t *cfg;
  const bool *member;
  int iv;
} iv_affine_ctx_t;

static bool iv_affine_in_loop(const iv_affine_ctx_t *c, int v) {
  return v >= 0 && v < c->f->next_value && c->defs[v] >= 0 &&
         (size_t)c->defs[v] < c->f->len &&
         c->member[c->cfg->inst_block[(size_t)c->defs[v]]];
}

/*
 * Coefficient of the IV in `v`, or false when `v` is not affine in it.
 */
static bool iv_affine_coeff(const iv_affine_ctx_t *c, int v, unsigned depth,
                            int64_t *coeff) {
  if (v < 0 || v >= c->f->next_value || depth > 12)
    return false;
  if (v == c->iv) {
    *coeff = 1;
    return true;
  }
  if (!iv_affine_in_loop(c, v)) {
    *coeff = 0;
    return true;
  }
  const nyr_inst_t *in = &c->f->data[(size_t)c->defs[v]];
  int64_t k = 0, ca = 0, cb = 0;
  switch (in->op) {
  case NYIR_CONST_I64:
    *coeff = 0;
    return true;
  case NYIR_COPY:
    return iv_affine_coeff(c, in->a, depth + 1, coeff);
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
    if (!iv_affine_coeff(c, in->a, depth + 1, &ca) ||
        !iv_affine_coeff(c, in->b, depth + 1, &cb))
      return false;
    *coeff = in->op == NYIR_ADD_I64 ? wrap_add(ca, cb)
                                    : (int64_t)((uint64_t)ca - (uint64_t)cb);
    return true;
  case NYIR_MUL_I64:
    if (nyr_const_i64(c->f, c->defs, in->b, &k) &&
        iv_affine_coeff(c, in->a, depth + 1, &ca)) {
      *coeff = wrap_mul64(ca, k);
      return true;
    }
    if (nyr_const_i64(c->f, c->defs, in->a, &k) &&
        iv_affine_coeff(c, in->b, depth + 1, &cb)) {
      *coeff = wrap_mul64(cb, k);
      return true;
    }
    return false;
  case NYIR_SHL_I64:
    if (!nyr_const_i64(c->f, c->defs, in->b, &k) || k < 0 || k > 62 ||
        !iv_affine_coeff(c, in->a, depth + 1, &ca))
      return false;
    *coeff = wrap_mul64(ca, (int64_t)((uint64_t)1 << (unsigned)k));
    return true;
  default:
    return false;
  }
}

/*
 * Plan a copy of the in-loop expression `v` with the IV replaced by its
 * init: in-loop nodes are recorded in post-order (operands first) before
 * anything is inserted, because insertion shifts the indices `defs` and the
 * CFG refer to. Values defined outside the loop dominate the preheader end
 * and are used directly.
 */
typedef struct {
  int value[24];
  nyr_inst_t inst[24];
  size_t len;
} iv_affine_plan_t;

static bool iv_affine_plan(const iv_affine_ctx_t *c, int v, iv_affine_plan_t *p,
                           unsigned depth) {
  if (v == c->iv || !iv_affine_in_loop(c, v))
    return true;
  if (depth > 12)
    return false;
  for (size_t k = 0; k < p->len; ++k)
    if (p->value[k] == v)
      return true;
  const nyr_inst_t *in = &c->f->data[(size_t)c->defs[v]];
  if (in->op == NYIR_COPY)
    return iv_affine_plan(c, in->a, p, depth + 1) && p->len < 24 &&
           ((p->value[p->len] = v), (p->inst[p->len++] = *in), true);
  if (in->op != NYIR_CONST_I64 && (!iv_affine_plan(c, in->a, p, depth + 1) ||
                                   !iv_affine_plan(c, in->b, p, depth + 1)))
    return false;
  if (p->len >= 24)
    return false;
  p->value[p->len] = v;
  p->inst[p->len++] = *in;
  return true;
}

/*
 * The value standing for `x` in the planned copy: init for the IV, the new
 * definition for a planned node, `x` itself for loop-invariant leaves.
 */
static int iv_affine_mapped(const iv_affine_plan_t *p, const int *mapped,
                            size_t done, int iv, int init, int x) {
  for (size_t k = 0; k < done; ++k)
    if (p->value[k] == x)
      return mapped[k];
  return x == iv ? init : x;
}

/*
 * Insert the planned copy at `*at`; returns the value standing for `root`.
 */
static int iv_affine_emit(nyr_func_t *f, const iv_affine_plan_t *p, int iv,
                          int init, int root, size_t *at) {
  int mapped[24];
  for (size_t k = 0; k < p->len; ++k) {
    nyr_inst_t in = p->inst[k];
    if (in.op == NYIR_COPY) {
      mapped[k] = iv_affine_mapped(p, mapped, k, iv, init, in.a);
      continue;
    }
    if (in.op != NYIR_CONST_I64) {
      in.a = iv_affine_mapped(p, mapped, k, iv, init, in.a);
      in.b = iv_affine_mapped(p, mapped, k, iv, init, in.b);
    }
    in.dst = f->next_value++;
    in.flags &= ~NYIR_INST_F_EFFECTS_KNOWN;
    in.effects = NYIR_EFFECT_NONE;
    in.phi_incoming = NULL;
    in.phi_incoming_len = 0;
    if (!insert_inst(f, *at, in))
      return -1;
    ++*at;
    mapped[k] = in.dst;
  }
  return iv_affine_mapped(p, mapped, p->len, iv, init, root);
}

static int affine_reduce_once(nyr_func_t *f, const nyr_cfg_t *cfg,
                              const int *defs, const iv_loop_t *lp,
                              const nyr_use_def_t *uses) {
  static int disabled = -1;
  if (disabled < 0)
    disabled = getenv("NYTRIX_NO_AFFINE_SR") != NULL;
  if (disabled)
    return 0;
  bool *member = calloc(cfg->block_count, sizeof(*member));
  if (!member || !iv_loop_members(cfg, lp, member)) {
    free(member);
    return -1;
  }
  /*
   * Register pressure guard: every reduction adds a loop-carried value.
   */
  size_t header_phis = 0;
  for (size_t i = cfg->block_start[lp->header_block];
       i < cfg->block_end[lp->header_block]; ++i)
    if (f->data[i].op == NYIR_PHI)
      ++header_phis;
  int rc = 0;
  for (size_t v = 0; v < lp->iv_count && header_phis < 10 && rc == 0; ++v) {
    const basic_iv_t *iv = &lp->ivs[v];
    if (iv->pre_label < 0 || iv->latch_label < 0)
      continue;
    iv_affine_ctx_t ctx = {
        .f = f, .defs = defs, .cfg = cfg, .member = member, .iv = iv->iv};
    /*
     * Walk backwards so the outermost product of an expression is reduced
     * first; its inner products then die instead of each becoming a
     * loop-carried value of its own.
     */
    for (size_t idx = f->len; idx-- > 0;) {
      const nyr_inst_t *in = &f->data[idx];
      if (!member[cfg->inst_block[idx]] || in->dst < 0 ||
          (in->op != NYIR_MUL_I64 && in->op != NYIR_SHL_I64))
        continue;
      if (uses->offsets[in->dst] == uses->offsets[in->dst + 1])
        continue;
      /*
       * `iv * C` with a constant init is the plain rewrite's job.
       */
      int ra = iv_root_copy(f, defs, in->a), rb = iv_root_copy(f, defs, in->b);
      if (iv->init_is_const && (ra == iv->iv || rb == iv->iv))
        continue;
      int64_t coeff = 0;
      if (!iv_affine_coeff(&ctx, in->dst, 0, &coeff) || coeff == 0)
        continue;
      int old_dst = in->dst;
      bool local = true;
      for (size_t u = uses->offsets[old_dst]; u < uses->offsets[old_dst + 1];
           ++u) {
        size_t user = uses->users[u];
        if (user >= f->len || !member[cfg->inst_block[user]]) {
          local = false;
          break;
        }
      }
      if (!local)
        continue;
      size_t pre_block = SIZE_MAX;
      if (!nyr_cfg_block_for_label(cfg, iv->pre_label, &pre_block) ||
          member[pre_block])
        continue;
      size_t pre_at = nyr_block_last_non_nop(f, cfg, pre_block);
      while (pre_at > cfg->block_start[pre_block] &&
             (f->data[pre_at - 1].op == NYIR_BR ||
              f->data[pre_at - 1].op == NYIR_BR_IF ||
              f->data[pre_at - 1].op == NYIR_RET ||
              f->data[pre_at - 1].op == NYIR_NOP))
        pre_at--;
      if (find_backedge_idx(f, lp->header_label, iv->latch_label) ==
              SIZE_MAX ||
          find_label_idx(f, lp->header_label) == SIZE_MAX)
        continue;
      iv_affine_plan_t plan = {.len = 0};
      if (!iv_affine_plan(&ctx, old_dst, &plan, 0))
        continue;
      nyr_inst_t proto = *in;
      int64_t step = wrap_mul64(coeff, iv->step);
      /*
       * All analysis reads above are done; the function mutates now.
       */
      int x0 = iv_affine_emit(f, &plan, iv->iv, iv->init_v, old_dst, &pre_at);
      int step_c = f->next_value++;
      int wphi = f->next_value++;
      int wnext = f->next_value++;
      nyr_inst_t cs = {.op = NYIR_CONST_I64,
                       .dst = step_c,
                       .a = -1,
                       .b = -1,
                       .c = -1,
                       .d = -1,
                       .e = -1,
                       .f = -1,
                       .imm = step};
      if (x0 < 0 || !insert_inst(f, pre_at, cs)) {
        rc = -1;
        break;
      }
      size_t hidx = find_label_idx(f, lp->header_label);
      nyr_phi_incoming_t *incoming = malloc(2 * sizeof(*incoming));
      if (hidx == SIZE_MAX || !incoming) {
        free(incoming);
        rc = -1;
        break;
      }
      incoming[0] = (nyr_phi_incoming_t){.predecessor_label = iv->pre_label,
                                         .value = x0};
      incoming[1] = (nyr_phi_incoming_t){.predecessor_label = iv->latch_label,
                                         .value = wnext};
      nyr_inst_t phi = {.op = NYIR_PHI,
                        .dst = wphi,
                        .a = -1,
                        .b = -1,
                        .c = -1,
                        .d = -1,
                        .e = -1,
                        .f = -1,
                        .scalar_class = proto.scalar_class,
                        .phi_incoming = incoming,
                        .phi_incoming_len = 2};
      if (!insert_inst(f, header_phi_end(f, hidx), phi)) {
        free(incoming);
        rc = -1;
        break;
      }
      size_t op_idx = SIZE_MAX;
      for (size_t k = 0; k < f->len; ++k)
        if (f->data[k].dst == old_dst && f->data[k].op == proto.op) {
          op_idx = k;
          break;
        }
      if (op_idx == SIZE_MAX || !nyr_replace_all_uses(f, old_dst, wphi)) {
        rc = -1;
        break;
      }
      nyr_erase_instruction(f, op_idx);
      size_t back = find_backedge_idx(f, lp->header_label, iv->latch_label);
      nyr_inst_t next = {.op = NYIR_ADD_I64,
                         .dst = wnext,
                         .a = wphi,
                         .b = step_c,
                         .c = -1,
                         .d = -1,
                         .e = -1,
                         .f = -1,
                         .scalar_class = proto.scalar_class,
                         .effects = NYIR_EFFECT_NONE};
      if (back == SIZE_MAX || !insert_inst(f, back, next)) {
        rc = -1;
        break;
      }
      if (iv_trace_enabled())
        fprintf(stderr,
                "[iv-elim] affine SR loop L%lld v%d -> phi v%d step %lld\n",
                (long long)lp->header_label, old_dst, wphi, (long long)step);
      rc = 1;
      break;
    }
  }
  free(member);
  return rc;
}

/*
 * If a primary induction variable is only used in its own step and a single
 * header comparison against a constant bound, and the same loop carries a
 * positive-multiple scaled IV (e.g. byte offset i*4), rewrite the comparison
 * onto the scaled IV and erase the dead primary IV to save a loop GPR.
 */
static int eliminate_scaled_guard_iv_once(nyr_func_t *f, const nyr_cfg_t *cfg,
                                          const int *defs, const iv_loop_t *lp,
                                          const nyr_use_def_t *uses) {
  if (!f || !cfg || !defs || !lp || lp->iv_count < 2)
    return 0;
  size_t header_blk = cfg->inst_block[lp->header_idx];
  for (size_t i = 0; i < lp->iv_count; ++i) {
    const basic_iv_t *prim = &lp->ivs[i];
    if (!prim->init_is_const || prim->step <= 0 || prim->iv < 0 ||
        (size_t)prim->iv >= uses->value_count)
      continue;
    if (!value_only_used_by(uses, prim->update_v, prim->phi_idx))
      continue;
    size_t cmp_idx = SIZE_MAX;
    size_t copy_idx = SIZE_MAX;
    int cmp_val = prim->iv;
    bool ok_uses = true;
    for (size_t u = uses->offsets[prim->iv]; u < uses->offsets[prim->iv + 1];
         ++u) {
      size_t user = uses->users[u];
      if (user == prim->update_idx)
        continue;
      if (user >= f->len) {
        ok_uses = false;
        break;
      }
      if (f->data[user].op == NYIR_CMP_I64 &&
          cfg->inst_block[user] == header_blk && cmp_idx == SIZE_MAX &&
          copy_idx == SIZE_MAX) {
        cmp_idx = user;
        cmp_val = prim->iv;
      } else if (f->data[user].op == NYIR_COPY && f->data[user].dst >= 0 &&
                 (size_t)f->data[user].dst < uses->value_count &&
                 cfg->inst_block[user] == header_blk && cmp_idx == SIZE_MAX &&
                 copy_idx == SIZE_MAX) {
        int cv = f->data[user].dst;
        if (uses->offsets[cv + 1] != uses->offsets[cv] + 1) {
          ok_uses = false;
          break;
        }
        size_t cu = uses->users[uses->offsets[cv]];
        if (cu >= f->len || f->data[cu].op != NYIR_CMP_I64 ||
            cfg->inst_block[cu] != header_blk) {
          ok_uses = false;
          break;
        }
        copy_idx = user;
        cmp_idx = cu;
        cmp_val = cv;
      } else {
        ok_uses = false;
        break;
      }
    }
    if (!ok_uses || cmp_idx == SIZE_MAX)
      continue;
    const nyr_inst_t *cmp = &f->data[cmp_idx];
    bool iv_on_lhs = cmp->a == cmp_val;
    int bound_v = iv_on_lhs ? cmp->b : cmp->a;
    if ((!iv_on_lhs && cmp->b != cmp_val) || bound_v < 0 ||
        bound_v >= f->next_value || defs[bound_v] < 0)
      continue;
    const nyr_inst_t *bound_in = &f->data[(size_t)defs[bound_v]];
    if (bound_in->op != NYIR_CONST_I64)
      continue;
    int64_t bound_c = bound_in->imm;
    ny_i128 diff = (ny_i128)bound_c - (ny_i128)prim->init;
    if (diff < 0 || diff > (INT64_MAX / 4))
      continue;
    for (size_t j = 0; j < lp->iv_count; ++j) {
      if (j == i)
        continue;
      const basic_iv_t *sc = &lp->ivs[j];
      if (!sc->init_is_const || sc->step <= prim->step ||
          sc->step % prim->step != 0)
        continue;
      int64_t scale = sc->step / prim->step;
      if (scale <= 1 || sc->init < INT64_MIN / 4 || sc->init > INT64_MAX / 4)
        continue;
      ny_i128 new_bound = (ny_i128)sc->init + (ny_i128)scale * diff;
      if (new_bound < INT64_MIN / 4 || new_bound > INT64_MAX / 4)
        continue;
      if (new_bound + sc->step > INT64_MAX / 2)
        continue;
      int nb_v = f->next_value++;
      if (!nir_ensure_inst_space(f, 1)) {
        return -1;
      }
      memmove(&f->data[cmp_idx + 1], &f->data[cmp_idx],
              (f->len - cmp_idx) * sizeof(*f->data));
      f->data[cmp_idx] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                      .dst = nb_v,
                                      .a = -1,
                                      .b = -1,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .imm = (int64_t)new_bound,
                                      .scalar_class = NYIR_SCALAR_I64_RAW,
                                      .debug = f->data[cmp_idx + 1].debug};
      f->len += 1;
      size_t new_cmp = cmp_idx + 1;
      if (iv_on_lhs) {
        f->data[new_cmp].a = sc->iv;
        f->data[new_cmp].b = nb_v;
      } else {
        f->data[new_cmp].b = sc->iv;
        f->data[new_cmp].a = nb_v;
      }
      nyr_clear_derived_facts(&f->data[new_cmp]);
      size_t p_phi =
          prim->phi_idx >= cmp_idx ? prim->phi_idx + 1 : prim->phi_idx;
      size_t p_upd =
          prim->update_idx >= cmp_idx ? prim->update_idx + 1 : prim->update_idx;
      nyr_erase_instruction(f, p_phi);
      nyr_erase_instruction(f, p_upd);
      if (copy_idx != SIZE_MAX) {
        size_t p_cp = copy_idx >= cmp_idx ? copy_idx + 1 : copy_idx;
        nyr_erase_instruction(f, p_cp);
      }
      return 1;
    }
  }
  return 0;
}

/*
 * Return 1 for one transform, 0 for none, -1 for allocation/build failure.
 */
static int iv_transform_once(nyr_func_t *f) {
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg))
    return -1;
  int *defs = nyr_build_defs(f);
  if (!defs) {
    nyr_cfg_free(&cfg);
    return -1;
  }
  iv_loop_t loops[32];
  size_t loop_count = 0;
  if (!find_loops(f, &cfg, defs, loops, &loop_count)) {
    free(defs);
    nyr_cfg_free(&cfg);
    return -1;
  }
  if (iv_trace_enabled()) {
    for (size_t i = 0; i < loop_count; ++i) {
      iv_loop_t *loop = &loops[i];
      fprintf(stderr, "[iv-elim] loop header=L%lld latch=L%lld ivs=%zu",
              (long long)loop->header_label,
              (long long)loop->ivs[0].latch_label, loop->iv_count);
      for (size_t j = 0; j < loop->iv_count; ++j)
        fprintf(stderr, " v%d(init=%s%lld step=%lld)", loop->ivs[j].iv,
                loop->ivs[j].init_is_const ? "" : "?",
                (long long)loop->ivs[j].init, (long long)loop->ivs[j].step);
      fputc('\n', stderr);
    }
  }

  nyr_use_def_t uses = {0};
  int result = 0;
  if (loop_count && !nyr_build_use_def(f, &uses)) {
    result = -1;
    goto done;
  }
  /*
   * A successful rewrite ends this round. Until then every loop and
   * transform sees the same instruction stream and can share the use lists.
   */
  for (size_t i = 0; i < loop_count; ++i) {
    result = eliminate_redundant_once(f, &cfg, &loops[i], &uses);
    if (result != 0)
      goto done;
  }
  for (size_t i = 0; i < loop_count; ++i) {
    result = strength_reduce_once(f, &cfg, defs, &loops[i], &uses);
    if (result != 0)
      goto done;
  }
  for (size_t i = 0; i < loop_count; ++i) {
    result = affine_reduce_once(f, &cfg, defs, &loops[i], &uses);
    if (result != 0)
      goto done;
  }
  for (size_t i = 0; i < loop_count; ++i) {
    result = eliminate_scaled_guard_iv_once(f, &cfg, defs, &loops[i], &uses);
    if (result != 0)
      goto done;
  }
  for (size_t i = 0; i < loop_count; ++i) {
    if (closed_form_constant_sum(f, &cfg, &loops[i], defs)) {
      result = 1;
      break;
    }
  }
done:
  nyr_use_def_free(&uses);
  free(defs);
  nyr_cfg_free(&cfg);
  return result;
}

/*
 * Pointer promotion runs after the ordinary recurrence-merging fixpoint.
 * It can independently promote the load and store of the same address,
 * creating duplicate PHIs. Compare their invariant initializers structurally
 * (not by pointer provenance or alias assumptions) and remove one exact
 * recurrence. A small depth cap bounds the cost of shared expression DAGs.
 */
static bool iv_same_initial(const nyr_func_t *f, const int *defs,
                            int a, int b, unsigned depth) {
  if (a < 0 || b < 0 || a >= f->next_value || b >= f->next_value)
    return false;
  if (a == b)
    return true;
  if (!depth || defs[a] < 0 || defs[b] < 0)
    return false;
  const nyr_inst_t *x = &f->data[defs[a]], *y = &f->data[defs[b]];
  const unsigned forbidden = NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME;
  if (((x->flags ^ y->flags) & forbidden) ||
      nyr_effective_effects(x) || nyr_effective_effects(y) ||
      x->scalar_class != y->scalar_class)
    return false;
  if (x->op == NYIR_COPY)
    return iv_same_initial(f, defs, x->a, b, depth - 1);
  if (y->op == NYIR_COPY)
    return iv_same_initial(f, defs, a, y->a, depth - 1);
  if (x->op != y->op)
    return false;
  if (x->op == NYIR_CONST_I64)
    return x->imm == y->imm;
  if (x->op != NYIR_ADD_I64 && x->op != NYIR_SUB_I64 &&
      x->op != NYIR_SHL_I64 && x->op != NYIR_MUL_I64)
    return false;
  if (iv_same_initial(f, defs, x->a, y->a, depth - 1) &&
      iv_same_initial(f, defs, x->b, y->b, depth - 1))
    return true;
  return (x->op == NYIR_ADD_I64 || x->op == NYIR_MUL_I64) &&
         iv_same_initial(f, defs, x->a, y->b, depth - 1) &&
         iv_same_initial(f, defs, x->b, y->a, depth - 1);
}

static bool iv_exact_add_step(const nyr_func_t *f, const int *defs,
                              const basic_iv_t *iv, int64_t *step);
static bool iv_mem_addr_operand(const nyr_inst_t *in, int v) {
  if (!in || in->a != v || v < 0)
    return false;
  switch (in->op) {
  case NYIR_LOAD_I64:
  case NYIR_STORE_I64:
  case NYIR_VEC4_LOAD_F64:
  case NYIR_VEC4_STORE_F64:
  case NYIR_VEC8_LOAD_F32:
  case NYIR_VEC8_STORE_F32:
  case NYIR_VEC4_LOAD_I64:
  case NYIR_VEC4_STORE_I64:
  case NYIR_VEC8_LOAD_I64:
  case NYIR_VEC8_STORE_I64:
    return in->b != v && in->c != v;
  default:
    return false;
  }
}

static bool iv_phi_step_const(const nyr_func_t *f, const int *defs,
                              int up, int phi, int64_t *step) {
  if (up < 0 || up >= f->next_value || defs[up] < 0)
    return false;
  const nyr_inst_t *d = &f->data[defs[up]];
  if (d->op != NYIR_ADD_I64 || d->a < 0 || d->b < 0 ||
      (d->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME)))
    return false;
  if (d->a == phi && nyr_const_i64(f, defs, d->b, step))
    return true;
  if (d->b == phi && nyr_const_i64(f, defs, d->a, step))
    return true;
  return false;
}

static size_t iv_block_label_at(const nyr_func_t *f, size_t at) {
  while (at > 0) {
    --at;
    if (f->data[at].op == NYIR_LABEL)
      return (size_t)f->data[at].imm;
  }
  return SIZE_MAX;
}

/*
 * Prove `b == a + delta` modulo 2^64 for additive address expressions and
 * matched loop phis. Constants, copies, nested adds/subtracts, equal-constant
 * mul/shl and same-step phis are handled; every step is exact wrapping i64
 * arithmetic, and ambiguous shapes return false.
 */
static bool iv_expr_delta(const nyr_func_t *f, const int *defs, int a, int b,
                          unsigned depth, int64_t *out) {
  if (a == b) {
    *out = 0;
    return true;
  }
  if (depth == 0 || a < 0 || b < 0 || a >= f->next_value ||
      b >= f->next_value)
    return false;
  const nyr_inst_t *da = defs[a] >= 0 ? &f->data[defs[a]] : NULL;
  const nyr_inst_t *db = defs[b] >= 0 ? &f->data[defs[b]] : NULL;
  if (da && da->op == NYIR_COPY)
    return iv_expr_delta(f, defs, da->a, b, depth - 1, out);
  if (db && db->op == NYIR_COPY)
    return iv_expr_delta(f, defs, a, db->a, depth - 1, out);
  int64_t ca = 0, cb = 0;
  bool a_const = nyr_const_i64(f, defs, a, &ca);
  bool b_const = nyr_const_i64(f, defs, b, &cb);
  if (a_const && b_const) {
    uint64_t u = (uint64_t)cb - (uint64_t)ca;
    *out = (int64_t)u;
    return true;
  }
  if (db && db->op == NYIR_ADD_I64 && db->a >= 0 && db->b >= 0) {
    int other = -1;
    int64_t c = 0;
    if (nyr_const_i64(f, defs, db->b, &c))
      other = db->a;
    else if (nyr_const_i64(f, defs, db->a, &c))
      other = db->b;
    if (other >= 0) {
      int64_t d = 0, sum = 0;
      if (iv_expr_delta(f, defs, a, other, depth - 1, &d) &&
          !__builtin_add_overflow(d, c, &sum)) {
        *out = sum;
        return true;
      }
    }
  }
  if (da && da->op == NYIR_ADD_I64 && da->a >= 0 && da->b >= 0) {
    int other = -1;
    int64_t c = 0;
    if (nyr_const_i64(f, defs, da->b, &c))
      other = da->a;
    else if (nyr_const_i64(f, defs, da->a, &c))
      other = da->b;
    if (other >= 0) {
      int64_t d = 0, diff = 0;
      if (iv_expr_delta(f, defs, other, b, depth - 1, &d) &&
          !__builtin_sub_overflow(d, c, &diff)) {
        *out = diff;
        return true;
      }
    }
  }
  if (da && db && da->op == NYIR_SUB_I64 && db->op == NYIR_SUB_I64 &&
      da->a >= 0 && da->b >= 0 && db->a >= 0 && db->b >= 0) {
    int64_t csub_a = 0, csub_b = 0;
    if (iv_expr_delta(f, defs, da->a, db->a, depth - 1, &csub_a) &&
        iv_expr_delta(f, defs, da->b, db->b, depth - 1, &csub_b)) {
      int64_t diff = 0;
      if (!__builtin_sub_overflow(csub_a, csub_b, &diff)) {
        *out = diff;
        return true;
      }
    }
  }
  if (da && db && da->op == NYIR_ADD_I64 && db->op == NYIR_ADD_I64 &&
      da->a >= 0 && da->b >= 0 && db->a >= 0 && db->b >= 0) {
    int aa[2] = {da->a, da->b}, bb[2] = {db->a, db->b};
    for (int swap = 0; swap < 2; ++swap) {
      int x = bb[swap], y = bb[1 - swap];
      if (iv_same_initial(f, defs, aa[0], x, 5)) {
        int64_t d = 0;
        if (iv_expr_delta(f, defs, aa[1], y, depth - 1, &d)) {
          *out = d;
          return true;
        }
      }
      if (iv_same_initial(f, defs, aa[1], x, 5)) {
        int64_t d = 0;
        if (iv_expr_delta(f, defs, aa[0], y, depth - 1, &d)) {
          *out = d;
          return true;
        }
      }
    }
  }
  if (da && db && da->op == NYIR_SHL_I64 && db->op == NYIR_SHL_I64 &&
      da->a >= 0 && da->b >= 0 && db->a >= 0 && db->b >= 0) {
    if (iv_same_initial(f, defs, da->b, db->b, 4) || da->b == db->b) {
      int64_t shift = 0;
      if (nyr_const_i64(f, defs, da->b, &shift) && shift >= 0 && shift < 31) {
        int64_t d = 0, scaled = 0;
        if (iv_expr_delta(f, defs, da->a, db->a, depth - 1, &d) &&
            !__builtin_mul_overflow(d, (int64_t)1 << shift, &scaled)) {
          *out = scaled;
          return true;
        }
      }
    }
  }
  if (da && db && da->op == NYIR_MUL_I64 && db->op == NYIR_MUL_I64 &&
      da->a >= 0 && da->b >= 0 && db->a >= 0 && db->b >= 0) {
    int64_t c1 = 0, c2 = 0;
    int a_other = -1, b_other = -1;
    if (nyr_const_i64(f, defs, da->b, &c1))
      a_other = da->a;
    else if (nyr_const_i64(f, defs, da->a, &c1))
      a_other = da->b;
    if (nyr_const_i64(f, defs, db->b, &c2))
      b_other = db->a;
    else if (nyr_const_i64(f, defs, db->a, &c2))
      b_other = db->b;
    if (a_other >= 0 && b_other >= 0 && c1 == c2) {
      int64_t d = 0, scaled = 0;
      if (iv_expr_delta(f, defs, a_other, b_other, depth - 1, &d) &&
          !__builtin_mul_overflow(d, c1, &scaled)) {
        *out = scaled;
        return true;
      }
    }
  }
  if (da && db && da->op == NYIR_PHI && db->op == NYIR_PHI &&
      da->dst == a && db->dst == b &&
      da->phi_incoming_len == db->phi_incoming_len &&
      da->phi_incoming_len > 0 &&
      iv_block_label_at(f, defs[a]) == iv_block_label_at(f, defs[b])) {
    bool have = false;
    int64_t d = 0;
    bool ok = true;
    for (size_t i = 0; i < da->phi_incoming_len && ok; ++i) {
      int64_t label = da->phi_incoming[i].predecessor_label;
      int va = da->phi_incoming[i].value;
      int vb = -1;
      for (size_t j = 0; j < db->phi_incoming_len; ++j)
        if (db->phi_incoming[j].predecessor_label == label) {
          vb = db->phi_incoming[j].value;
          break;
        }
      if (vb < 0) {
        ok = false;
        break;
      }
      int64_t sa = 0, sb = 0;
      bool step_a = iv_phi_step_const(f, defs, va, a, &sa);
      bool step_b = iv_phi_step_const(f, defs, vb, b, &sb);
      if (va == a && vb == b)
        continue;
      if (step_a && step_b && sa == sb)
        continue;
      int64_t d2 = 0;
      if (!iv_expr_delta(f, defs, va, vb, depth - 1, &d2)) {
        ok = false;
        break;
      }
      if (!have) {
        d = d2;
        have = true;
      } else if (d != d2) {
        ok = false;
        break;
      }
    }
    if (ok && have) {
      *out = d;
      return true;
    }
  }
  return false;
}

static int iv_emit_preheader_const(nyr_func_t *f, int64_t pre_label,
                                   int64_t value) {
  size_t lbl = find_label_idx(f, pre_label);
  if (lbl == SIZE_MAX)
    return -1;
  size_t at = lbl + 1;
  while (at < f->len) {
    nyr_op_t op = f->data[at].op;
    if (op == NYIR_LABEL || op == NYIR_BR || op == NYIR_BR_IF ||
        op == NYIR_RET)
      break;
    ++at;
  }
  int dst = f->next_value++;
  nyr_inst_t c = {.op = NYIR_CONST_I64,
                  .dst = dst,
                  .a = -1, .b = -1, .c = -1, .d = -1, .e = -1, .f = -1,
                  .imm = value};
  c.effects = nyr_inst_effects(&c);
  if (!insert_inst(f, at, c))
    return -1;
  return dst;
}

/*
 * Merge a second pointer recurrence whose preheader init is base+C into the
 * base recurrence, rewriting each memory-address use as `shared + C` placed
 * directly before the access. The encoder folds that adjacent add into a
 * base+displacement memory operand, so one pointer increment serves both
 * unrolled chunks and the extra loop-home GPR color is freed.
 */
static int iv_merge_offset_promoted_once(nyr_func_t *f, const int *defs,
                                         const iv_loop_t *lp,
                                         const nyr_use_def_t *uses) {
  static _Atomic int disabled_cached = -1;
  int disabled = atomic_load_explicit(&disabled_cached, memory_order_relaxed);
  if (disabled < 0) {
    disabled = getenv("NYTRIX_NO_PROMOTED_IV_DISP_MERGE") != NULL ? 1 : 0;
    atomic_store_explicit(&disabled_cached, disabled, memory_order_relaxed);
  }
  if (disabled)
    return 0;
  for (size_t i = 0; i < lp->iv_count; ++i) {
    const basic_iv_t *a = &lp->ivs[i];
    int64_t sa;
    if (!iv_exact_add_step(f, defs, a, &sa))
      continue;
    for (size_t j = 0; j < lp->iv_count; ++j) {
      if (j == i)
        continue;
      const basic_iv_t *b = &lp->ivs[j];
      int64_t sb = 0, delta = 0;
      bool same_step = iv_exact_add_step(f, defs, b, &sb) && sa == sb;
      bool delta_ok = same_step &&
                      iv_expr_delta(f, defs, a->init_v, b->init_v, 24, &delta);
      if (a->pre_label != b->pre_label || a->latch_label != b->latch_label ||
          f->data[a->phi_idx].scalar_class != f->data[b->phi_idx].scalar_class ||
          !value_only_used_by(uses, b->update_v, b->phi_idx) ||
          !same_step || !delta_ok ||
          delta == 0 || delta > INT32_MAX || delta < INT32_MIN)
        continue;
      if (b->iv < 0 || b->iv >= f->next_value ||
          uses->offsets[b->iv] == uses->offsets[b->iv + 1])
        continue;
      /*
       * Every non-update use of b must be a direct memory-address operand.
       * Anything else (compare, return, phi incoming, another arithmetic
       * op) is left for a future exact rule rather than adding an unfolded
       * add per use.
       */
      size_t mem_uses = 0;
      bool ok = true;
      for (size_t u = uses->offsets[b->iv]; u < uses->offsets[b->iv + 1];
           ++u) {
        size_t user = uses->users[u];
        if (user >= f->len) {
          ok = false;
          break;
        }
        if (user == b->update_idx)
          continue;
        if (!iv_mem_addr_operand(&f->data[user], b->iv)) {
          ok = false;
          break;
        }
        ++mem_uses;
      }
      if (!ok || mem_uses == 0)
        continue;
      int const_v = iv_emit_preheader_const(f, a->pre_label, delta);
      if (const_v < 0)
        return -1;
      /*
       * The preheader insertion shifts indices; find each address use again.
       */
      size_t *sites = malloc(mem_uses * sizeof(*sites));
      if (!sites)
        return -1;
      size_t ns = 0;
      for (size_t k = 0; k < f->len; ++k)
        if (iv_mem_addr_operand(&f->data[k], b->iv)) {
          if (ns >= mem_uses) {
            free(sites);
            return -1;
          }
          sites[ns++] = k;
        }
      if (ns != mem_uses) {
        free(sites);
        return -1;
      }
      /*
       * Insert in descending index order so earlier sites stay valid.
       */
      for (size_t k = ns; k-- > 0;) {
        size_t at = sites[k];
        int t = f->next_value++;
        nyr_inst_t add = {.op = NYIR_ADD_I64,
                          .dst = t,
                          .a = a->iv,
                          .b = const_v,
                          .c = -1, .d = -1, .e = -1, .f = -1,
                          .scalar_class = NYIR_SCALAR_I64_RAW,
                          .effects = NYIR_EFFECT_NONE};
        add.effects = nyr_inst_effects(&add);
        if (!insert_inst(f, at, add)) {
          free(sites);
          return -1;
        }
        nyr_inst_t *use = &f->data[at + 1];
        if (use->a != b->iv) {
          free(sites);
          return -1;
        }
        use->a = t;
        nyr_clear_derived_facts(use);
      }
      free(sites);
      /*
       * Find the (possibly shifted) phi and update instructions.
       */
      size_t phi_at = SIZE_MAX, upd_at = SIZE_MAX;
      for (size_t k = 0; k < f->len; ++k) {
        if (f->data[k].op == NYIR_PHI && f->data[k].dst == b->iv &&
            phi_at == SIZE_MAX)
          phi_at = k;
        if (f->data[k].dst == b->update_v && upd_at == SIZE_MAX)
          upd_at = k;
      }
      if (phi_at == SIZE_MAX || upd_at == SIZE_MAX) {
        return -1;
      }
      if (phi_at > upd_at) {
        nyr_erase_instruction(f, phi_at);
        nyr_erase_instruction(f, upd_at);
      } else {
        nyr_erase_instruction(f, upd_at);
        nyr_erase_instruction(f, phi_at);
      }
      if (iv_trace_enabled())
        fprintf(stderr,
                "[iv-elim] merge offset pointer IV L%lld v%d into v%d delta=%lld\n",
                (long long)lp->header_label, b->iv, a->iv, (long long)delta);
      return 1;
    }
  }
  return 0;
}

static bool iv_exact_add_step(const nyr_func_t *f, const int *defs,
                              const basic_iv_t *iv, int64_t *step) {
  const nyr_inst_t *phi = &f->data[iv->phi_idx];
  const nyr_inst_t *up = &f->data[iv->update_idx];
  if ((phi->flags | up->flags) &
      (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME) ||
      up->op != NYIR_ADD_I64 || nyr_effective_effects(phi) ||
      nyr_effective_effects(up))
    return false;
  int k = up->a == iv->iv ? up->b : up->b == iv->iv ? up->a : -1;
  if (k < 0 || k >= f->next_value || defs[k] < 0)
    return false;
  const nyr_inst_t *c = &f->data[defs[k]];
  if (c->op != NYIR_CONST_I64 || (c->flags &
      (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME)))
    return false;
  *step = c->imm;
  return true;
}

static int iv_merge_promoted_once(nyr_func_t *f, const int *defs,
                                  const iv_loop_t *lp,
                                  const nyr_use_def_t *uses) {
  static _Atomic int disabled_cached = -1;
  int disabled = atomic_load_explicit(&disabled_cached, memory_order_relaxed);
  if (disabled < 0) {
    disabled = getenv("NYTRIX_NO_PROMOTED_IV_MERGE") != NULL ? 1 : 0;
    atomic_store_explicit(&disabled_cached, disabled, memory_order_relaxed);
  }
  if (disabled)
    return 0;
  for (size_t i = 0; i < lp->iv_count; ++i) {
    const basic_iv_t *a = &lp->ivs[i];
    int64_t sa;
    if (!iv_exact_add_step(f, defs, a, &sa))
      continue;
    for (size_t j = i + 1; j < lp->iv_count; ++j) {
      const basic_iv_t *b = &lp->ivs[j];
      int64_t sb;
      if (a->pre_label != b->pre_label || a->latch_label != b->latch_label ||
          f->data[a->phi_idx].scalar_class != f->data[b->phi_idx].scalar_class ||
          !value_only_used_by(uses, b->update_v, b->phi_idx) ||
          !iv_exact_add_step(f, defs, b, &sb) || sa != sb ||
          !iv_same_initial(f, defs, a->init_v, b->init_v, 5))
        continue;
      if (!nyr_replace_all_uses(f, b->iv, a->iv))
        return -1;
      nyr_erase_instruction(f, b->phi_idx);
      nyr_erase_instruction(f, b->update_idx);
      return 1;
    }
  }
  return iv_merge_offset_promoted_once(f, defs, lp, uses);
}

/*
 * One pointer-form promotion across all loops. Runs after the strength
 * reduction fixpoint settles: the promoted PHIs are ordinary loop-carried
 * values, and strength reduction must not see them as fresh offsets to
 * reduce again.
 */
static int pointer_promote_once(nyr_func_t *f) {
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg))
    return -1;
  int *defs = nyr_build_defs(f);
  if (!defs) {
    nyr_cfg_free(&cfg);
    return -1;
  }
  iv_loop_t loops[32];
  size_t loop_count = 0;
  nyr_use_def_t uses = {0};
  int result = -1;
  if (!find_loops(f, &cfg, defs, loops, &loop_count) ||
      (loop_count && !nyr_build_use_def(f, &uses)))
    goto done;
  result = 0;
  for (size_t i = 0; i < loop_count && result == 0; ++i)
    result = iv_merge_promoted_once(f, defs, &loops[i], &uses);
  for (size_t i = 0; i < loop_count && result == 0; ++i)
    result = pointer_reduce_once(f, &cfg, defs, &loops[i], &uses);
done:
  nyr_use_def_free(&uses);
  free(defs);
  nyr_cfg_free(&cfg);
  return result;
}

/*
 * Each successful rewrite clones, rebuilds and verifies the entire IR.
 * Charge the current instruction count instead of allowing a dense function
 * to consume the same number of whole-function rounds as a tiny loop.
 * This is a deterministic optimization budget, not a legality shortcut.
 */
static bool iv_charge_round(const nyr_func_t *f, size_t *remaining,
                            unsigned round) {
  if (iv_no_budget_enabled())
    return true;
  if (round >= 4 && f->len > *remaining)
    return false;
  *remaining = f->len < *remaining ? *remaining - f->len : 0;
  return true;
}

static bool iv_has_any_iv_loop(const nyr_func_t *f) {
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg))
    return true;
  bool has_back = false;
  if (cfg.backedge_edges && cfg.succ_offsets && cfg.block_count > 0) {
    size_t edge_count = cfg.succ_offsets[cfg.block_count];
    for (size_t e = 0; e < edge_count; ++e) {
      if (cfg.backedge_edges[e]) {
        has_back = true;
        break;
      }
    }
  } else {
    has_back = true;
  }
  if (!has_back) {
    nyr_cfg_free(&cfg);
    return false;
  }
  int *defs = nyr_build_defs(f);
  if (!defs) {
    nyr_cfg_free(&cfg);
    return true;
  }
  iv_loop_t loops[32];
  size_t loop_count = 0;
  bool ok = find_loops(f, &cfg, defs, loops, &loop_count);
  free(defs);
  nyr_cfg_free(&cfg);
  return !ok || loop_count > 0;
}

bool nyr_iv_elim_with_changes(nyr_func_t *f, bool *any_change) {
  if (any_change)
    *any_change = false;
  if (!f || f->len < 8 || f->next_value <= 0)
    return true;
  /*
   * Fast read-only pre-check: hit the CFG cache and skip cloning/verifying
   * functions with no basic-IV loops (majority of iv_elim calls).
   */
  if (!iv_has_any_iv_loop(f))
    return true;

  nyr_func_t work = {0};
  bool changed = false;
  size_t remaining = 16384;
  for (unsigned round = 0; round < 64; ++round) {
    if (!iv_charge_round(changed ? &work : f, &remaining, round))
      break;
    nyr_func_t candidate = {0};
    if (!nyr_ir_func_clone(changed ? &work : f, &candidate)) {
      nyr_ir_func_free(&work);
      return false;
    }
    int rc = iv_transform_once(&candidate);
    if (rc < 0) {
      nyr_ir_func_free(&candidate);
      nyr_ir_func_free(&work);
      return false;
    }
    if (rc == 0) {
      nyr_ir_func_free(&candidate);
      break;
    }
    char err[256] = {0};
    if (!nyr_ir_verify(&candidate, err, sizeof(err))) {
      if (iv_trace_enabled() && ny_dbg_function_selected(NULL))
        fprintf(stderr,
                "[iv-elim] candidate rejected after rewrite: verifier: %s\n",
                err[0] ? err : "unknown invariant failure");
      if (iv_trace_enabled() && ny_dbg_function_selected(NULL))
        nyr_dump(stderr, &candidate, "iv-elim rejected candidate");
      nyr_ir_func_free(&candidate);
      break; /* reject this conservative opportunity */
    }
    /*
     * Drop products an affine rewrite left dead before the next round.
     */
    (void)nyr_dce(&candidate);
    nyr_ir_func_free(&work);
    work = candidate;
    changed = true;
  }

  bool has_mem = false;
  const nyr_func_t *cur = changed ? &work : f;
  for (size_t i = 0; i < cur->len; ++i) {
    nyr_op_t op = cur->data[i].op;
    if (op == NYIR_LOAD_I64 || op == NYIR_STORE_I64) {
      has_mem = true;
      break;
    }
  }
  if (has_mem && changed && !iv_has_any_iv_loop(&work))
    has_mem = false;
  remaining = 8192;
  for (unsigned round = 0; has_mem && round < 32; ++round) {
    if (!iv_charge_round(changed ? &work : f, &remaining, round))
      break;
    nyr_func_t candidate = {0};
    if (!nyr_ir_func_clone(changed ? &work : f, &candidate)) {
      nyr_ir_func_free(&work);
      return false;
    }
    int rc = pointer_promote_once(&candidate);
    if (rc < 0) {
      nyr_ir_func_free(&candidate);
      nyr_ir_func_free(&work);
      return false;
    }
    if (rc == 0) {
      nyr_ir_func_free(&candidate);
      break;
    }
    char err[256] = {0};
    if (!nyr_ir_verify(&candidate, err, sizeof(err))) {
      if (iv_trace_enabled() && ny_dbg_function_selected(NULL))
        fprintf(stderr,
                "[iv-elim] pointer candidate rejected: verifier: %s\n",
                err[0] ? err : "unknown invariant failure");
      nyr_ir_func_free(&candidate);
      break;
    }
    (void)nyr_dce(&candidate);
    nyr_ir_func_free(&work);
    work = candidate;
    changed = true;
  }

  if (!changed) {
    nyr_ir_func_free(&work);
    return true;
  }
  if (iv_dump_enabled())
    nyr_dump(stderr, &work, "post-iv-elim");
  nyr_func_replace(f, &work);
  if (any_change)
    *any_change = true;
  return true;
}

bool nyr_iv_elim(nyr_func_t *f) {
  bool changed = false;
  return nyr_iv_elim_with_changes(f, &changed);
}
