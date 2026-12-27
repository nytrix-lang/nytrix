/*
 * Compact scalar loop transforms; large pipeline and vector passes live in
 * loop_pipeline.c and loop_vectorize.c. Shared analysis is declared by loop.h.
 */

#include "code/backend/passes/verify/loop.h"
#include "base/common.h"
#include "base/compat.h"
#include "base/debug.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include <assert.h>
#include <limits.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/*
 * Narrow counted-loop idioms that are exact under NyIR wrapping i64 semantics.
 */

static int idiom_root_copy(const nyr_func_t *f, const int *defs, int value) {
  return nyr_strip_copy_chain(f, defs, value, 0);
}

static bool const_i64_val(const nyr_func_t *f, const int *defs, int value,
                          int64_t *out) {
  value = idiom_root_copy(f, defs, value);
  if (value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  const nyr_inst_t *def = &f->data[defs[value]];
  if (def->op != NYIR_CONST_I64)
    return false;
  if (out)
    *out = def->imm;
  return true;
}

typedef struct {
  size_t pos;
  int src;
  int shift;
} nir_loop_idiom_mul_t;

/*
 * Bit-reassembly loop folding
 * A descending bit-extraction loop that assembles an index one key bit at a
 * time from the most significant bit down
 *
 *   node = init
 *   for (depth = trip - 1; depth >= 0; --depth)
 *     node = 2 * node + ((key >> depth) & 1)
 *
 * computes exactly
 *
 *   node = (init << trip) | (key & ((1 << trip) - 1))
 *
 * under NyIR's wrapping i64 semantics. After k steps the low k bits of `node`
 * hold the k consumed key bits in order, so shifting left by one never
 * disturbs them; `init << trip` has its low `trip` bits clear, so the `|` and
 * `+` readings agree. The dependent chain disappears when nothing the loop
 * computes escapes and the loop is pure, which makes the whole loop dead.
 *
 * Recognition is proof-driven: the trip count must be an exact constant, the
 * key must be loop-invariant, the shift must index the loop induction
 * variable, the bit must be masked to 0/1, and every value defined in the
 * loop must be used only inside it. NYTRACE_BITASM=1 prints the proof.
 */

typedef struct {
  size_t at;
  bool explicit_br;
  /*
   * Where to insert a label for a label-less exit block, or SIZE_MAX when the
   * exit already carries one.
   */
  size_t exit_label_pos;
  int node_phi;
  int key;
  int64_t init;
  uint64_t trip;
  int64_t exit_label;
} nir_bitasm_cand_t;

static bool nir_bitasm_trace(void) {
  static int on = -1;
  if (on < 0)
    on = getenv("NYTRACE_BITASM") != NULL ? 1 : 0;
  return on != 0;
}

static void bitasm_dump_block(const nyr_func_t *f, const nyr_cfg_t *cfg,
                              size_t block, const char *tag) {
  if (!nir_bitasm_trace() || block >= cfg->block_count)
    return;
  fprintf(stderr, "[bitasm] %s block=%zu label=%lld [%zu,%zu)\n", tag, block,
          (long long)cfg->block_label[block], cfg->block_start[block],
          cfg->block_end[block]);
  for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    fprintf(stderr, "[bitasm]   %zu op=%d dst=%d a=%d b=%d c=%d imm=%lld\n", i,
            (int)in->op, in->dst, in->a, in->b, in->c, (long long)in->imm);
  }
}

static const nyr_inst_t *bitasm_def(const nyr_func_t *f, const int *defs,
                                    int value) {
  value = idiom_root_copy(f, defs, value);
  if (value < 0 || value >= f->next_value)
    return NULL;
  int di = defs[value];
  if (di < 0 || (size_t)di >= f->len)
    return NULL;
  return &f->data[(size_t)di];
}

/*
 * True when `value` computes exactly `2 * node`.
 */
static bool bitasm_is_double(const nyr_func_t *f, const int *defs, int value,
                             int node) {
  const nyr_inst_t *in = bitasm_def(f, defs, value);
  if (!in)
    return false;
  int64_t c = 0;
  switch (in->op) {
  case NYIR_ADD_I64:
    return idiom_root_copy(f, defs, in->a) == node &&
           idiom_root_copy(f, defs, in->b) == node;
  case NYIR_MUL_I64:
    if (idiom_root_copy(f, defs, in->a) == node &&
        const_i64_val(f, defs, in->b, &c))
      return c == 2;
    if (idiom_root_copy(f, defs, in->b) == node &&
        const_i64_val(f, defs, in->a, &c))
      return c == 2;
    return false;
  case NYIR_SHL_I64:
    return idiom_root_copy(f, defs, in->a) == node &&
           const_i64_val(f, defs, in->b, &c) && c == 1;
  default:
    return false;
  }
}

/*
 * True when `value` is `2*node` or `2*node + 1`.
 */
static bool bitasm_arm(const nyr_func_t *f, const int *defs, int value,
                       int node, bool *incremented) {
  int root = idiom_root_copy(f, defs, value);
  const nyr_inst_t *in = bitasm_def(f, defs, root);
  if (!in)
    return false;
  if (in->op == NYIR_ADD_I64 || in->op == NYIR_OR_I64) {
    int64_t c = 0;
    int a = idiom_root_copy(f, defs, in->a);
    int b = idiom_root_copy(f, defs, in->b);
    if (const_i64_val(f, defs, b, &c) && c == 1 &&
        bitasm_is_double(f, defs, a, node)) {
      *incremented = true;
      return true;
    }
    if (const_i64_val(f, defs, a, &c) && c == 1 &&
        bitasm_is_double(f, defs, b, node)) {
      *incremented = true;
      return true;
    }
  }
  if (bitasm_is_double(f, defs, root, node)) {
    *incremented = false;
    return true;
  }
  return false;
}

/*
 * Match `((key >> (iv & mask)) & 1)`, where the shift-count mask is optional.
 * The frontend masks a variable shift count with a low-bits mask; that mask is
 * transparent when every induction value is representable inside it.
 */
static bool bitasm_bit_expr(const nyr_func_t *f, const int *defs, int value,
                            int iv, int64_t iv_min, int64_t iv_max,
                            int *key_out) {
  const nyr_inst_t *land = bitasm_def(f, defs, value);
  if (!land || land->op != NYIR_AND_I64)
    return false;
  int64_t one = 0;
  int shifted = -1;
  if (const_i64_val(f, defs, land->b, &one) && one == 1)
    shifted = land->a;
  else if (const_i64_val(f, defs, land->a, &one) && one == 1)
    shifted = land->b;
  if (shifted < 0)
    return false;
  const nyr_inst_t *sar = bitasm_def(f, defs, shifted);
  if (!sar || sar->op != NYIR_SAR_I64)
    return false;
  int amount = idiom_root_copy(f, defs, sar->b);
  if (amount != iv) {
    const nyr_inst_t *mask = bitasm_def(f, defs, amount);
    int64_t m = 0;
    int base = -1;
    if (!mask || mask->op != NYIR_AND_I64)
      return false;
    if (const_i64_val(f, defs, mask->b, &m))
      base = mask->a;
    else if (const_i64_val(f, defs, mask->a, &m))
      base = mask->b;
    if (base < 0 || idiom_root_copy(f, defs, base) != iv)
      return false;
    /*
     * The mask must be 2^k - 1 and must not truncate any induction value.
     */
    if (m < 0 || ((uint64_t)m & ((uint64_t)m + 1)) != 0 || iv_min < 0 ||
        iv_max > m)
      return false;
  }
  if (sar->a < 0 || sar->a >= f->next_value)
    return false;
  *key_out = sar->a;
  return true;
}

/*
 * Match `(key >> iv) & 1` compared against zero. `bit_true` reports whether
 * the compared condition holds for a set key bit (NE) or a clear one (EQ).
 */
static bool bitasm_bit_test(const nyr_func_t *f, const int *defs, int cond,
                            int iv, int64_t iv_min, int64_t iv_max,
                            bool *bit_true, int *key_out) {
  if (bitasm_bit_expr(f, defs, cond, iv, iv_min, iv_max, key_out)) {
    *bit_true = true;
    return true;
  }
  const nyr_inst_t *cmp = bitasm_def(f, defs, cond);
  if (!cmp || cmp->op != NYIR_CMP_I64)
    return false;
  if (cmp->cmp != NYIR_CMP_NE && cmp->cmp != NYIR_CMP_EQ)
    return false;
  int64_t z = 0;
  int tested = -1;
  if (const_i64_val(f, defs, cmp->b, &z) && z == 0)
    tested = cmp->a;
  else if (const_i64_val(f, defs, cmp->a, &z) && z == 0)
    tested = cmp->b;
  if (tested < 0)
    return false;
  if (!bitasm_bit_expr(f, defs, tested, iv, iv_min, iv_max, key_out))
    return false;
  *bit_true = cmp->cmp == NYIR_CMP_NE;
  return true;
}

/*
 * C may leave the two bit choices as a control-flow diamond.
 */
static bool bitasm_phi_choice(const nyr_func_t *f, const int *defs,
                              const nyr_cfg_t *cfg, const nyr_inst_t *phi,
                              size_t latch, int node, int iv, int64_t min,
                              int64_t max, int *key_out) {
  if (!phi || phi->op != NYIR_PHI || phi->phi_incoming_len != 2 ||
      cfg->inst_block[phi - f->data] != latch || cfg->idom[latch] < 0)
    return false;
  size_t split = (size_t)cfg->idom[latch];
  size_t term = nyr_block_last_non_nop(f, cfg, split);
  if (term <= cfg->block_start[split] || f->data[term - 1].op != NYIR_BR_IF ||
      cfg->succ_offsets[split + 1] - cfg->succ_offsets[split] != 2)
    return false;
  const nyr_inst_t *br = &f->data[term - 1];
  size_t taken = SIZE_MAX;
  if (!nyr_cfg_block_for_label(cfg, br->imm, &taken))
    return false;
  size_t other = cfg->succ_blocks[cfg->succ_offsets[split]];
  if (other == taken)
    other = cfg->succ_blocks[cfg->succ_offsets[split] + 1];
  if (other == taken ||
      cfg->pred_offsets[taken + 1] - cfg->pred_offsets[taken] != 1 ||
      cfg->pred_offsets[other + 1] - cfg->pred_offsets[other] != 1)
    return false;
  bool bit_true = false;
  if (!bitasm_bit_test(f, defs, br->a, iv, min, max, &bit_true, key_out))
    return false;
  bool saw_taken = false, saw_other = false;
  for (size_t i = 0; i < 2; ++i) {
    size_t arm = SIZE_MAX;
    bool increments = false;
    if (!nyr_cfg_block_for_label(cfg, phi->phi_incoming[i].predecessor_label,
                                 &arm) ||
        !bitasm_arm(f, defs, phi->phi_incoming[i].value, node, &increments))
      return false;
    if (nyr_cfg_dominates(cfg, taken, arm) && increments == bit_true)
      saw_taken = true;
    else if (nyr_cfg_dominates(cfg, other, arm) && increments != bit_true)
      saw_other = true;
    else
      return false;
  }
  return saw_taken && saw_other;
}

/*
 * The removed loop must not write memory, touch locals, call or trap.
 */
static bool bitasm_loop_is_pure(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                const bool *in_loop) {
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!in_loop[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      switch (in->op) {
      case NYIR_NOP:
      case NYIR_LABEL:
      case NYIR_BR:
      case NYIR_BR_IF:
      case NYIR_PHI:
      case NYIR_CONST_I64:
      case NYIR_COPY:
      case NYIR_ADD_I64:
      case NYIR_SUB_I64:
      case NYIR_MUL_I64:
      case NYIR_AND_I64:
      case NYIR_OR_I64:
      case NYIR_XOR_I64:
      case NYIR_SHL_I64:
      case NYIR_SAR_I64:
      case NYIR_CMP_I64:
      case NYIR_SELECT_I64:
        break;
      default:
        if (nir_bitasm_trace())
          fprintf(stderr, "[bitasm] impure op=%d at %zu (block %zu)\n",
                  (int)in->op, i, b);
        return false;
      }
      unsigned bad = (in->effects | nyr_inst_effects(in)) &
                     (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_WRITE_LOCAL |
                      NYIR_EFFECT_CALL | NYIR_EFFECT_IO | NYIR_EFFECT_THREAD |
                      NYIR_EFFECT_FFI | NYIR_EFFECT_VOLATILE |
                      NYIR_EFFECT_UNKNOWN_SIDE_EFFECT | NYIR_EFFECT_MAY_TRAP |
                      NYIR_EFFECT_ALLOCATION);
      if (bad) {
        if (nir_bitasm_trace())
          fprintf(stderr, "[bitasm] impure effects=%#x op=%d at %zu\n", bad,
                  (int)in->op, i);
        return false;
      }
    }
  }
  return true;
}

static bool bitasm_apply(nyr_func_t *f, const nyr_cfg_t *cfg,
                         const bool *in_loop, const nir_bitasm_cand_t *cand) {
  size_t payload = 4;
  size_t count = payload + (cand->explicit_br ? 0 : 1);
  size_t extra = cand->exit_label_pos == SIZE_MAX ? 0 : 1;
  if (f->next_value > INT_MAX - 4 || !nir_ensure_inst_space(f, count + extra))
    return false;
  int mask_v = f->next_value++;
  int and_v = f->next_value++;
  int shift_v = f->next_value++;
  int or_v = f->next_value++;
  int64_t mask = (int64_t)((UINT64_C(1) << cand->trip) - 1);
  int64_t shifted = (int64_t)((uint64_t)cand->init << cand->trip);

  /*
   * Retarget every surviving use of the assembled value. The loop is gone,
   * so all remaining uses are reached through its exit and are dominated by
   * the preheader insertion below.
   */
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    size_t b = cfg->inst_block[i];
    if (b < cfg->block_count && in_loop[b])
      continue;
    if (in->a == cand->node_phi)
      in->a = or_v;
    if (in->b == cand->node_phi)
      in->b = or_v;
    if (in->c == cand->node_phi)
      in->c = or_v;
    if (in->d == cand->node_phi)
      in->d = or_v;
    if (in->e == cand->node_phi)
      in->e = or_v;
    if (in->f == cand->node_phi)
      in->f = or_v;
    for (size_t k = 0; k < in->extra_args_len; ++k)
      if (in->extra_args[k] == cand->node_phi)
        in->extra_args[k] = or_v;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].value == cand->node_phi)
        in->phi_incoming[k].value = or_v;
  }

  /*
   * A loop exit reached by fallthrough has no label of its own. It needs one
   * before the preheader can branch there; the insertion point is after every
   * removed block, so the tombstone offsets below stay valid.
   */
  if (cand->exit_label_pos != SIZE_MAX) {
    size_t s = cand->exit_label_pos;
    memmove(&f->data[s + 1], &f->data[s], (f->len - s) * sizeof(*f->data));
    f->len += 1;
    f->data[s] = (nyr_inst_t){.op = NYIR_LABEL,
                              .dst = -1,
                              .a = -1,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = cand->exit_label};
    f->data[s].effects = nyr_inst_effects(&f->data[s]);
  }
  size_t at = cand->at;
  memmove(&f->data[at + count], &f->data[at], (f->len - at) * sizeof(*f->data));
  f->len += count;
  size_t w = at;
  f->data[w++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                              .dst = mask_v,
                              .a = -1,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = mask};
  f->data[w++] = (nyr_inst_t){.op = NYIR_AND_I64,
                              .dst = and_v,
                              .a = cand->key,
                              .b = mask_v,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1};
  f->data[w++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                              .dst = shift_v,
                              .a = -1,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = shifted};
  f->data[w++] = (nyr_inst_t){.op = NYIR_OR_I64,
                              .dst = or_v,
                              .a = and_v,
                              .b = shift_v,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1};
  if (cand->explicit_br) {
    f->data[at + count].imm = cand->exit_label;
  } else {
    f->data[w++] = (nyr_inst_t){.op = NYIR_BR,
                                .dst = -1,
                                .a = -1,
                                .b = -1,
                                .c = -1,
                                .d = -1,
                                .e = -1,
                                .f = -1,
                                .imm = cand->exit_label,
                                .effects = NYIR_EFFECT_CONTROL};
  }
  for (size_t k = at; k < at + count; ++k)
    f->data[k].effects = nyr_inst_effects(&f->data[k]);

  /*
   * Tombstone the loop; later compaction reclaims the NOPs. Nothing in the
   * removed blocks is referenced from outside (checked by the caller).
   *
   * An exit label may sit inside the removed region's instruction span (the
   * exit is often the header's fallthrough), so map each original index
   * through both insertions instead of assuming a single offset.
   */
  size_t label_at = cand->exit_label_pos;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!in_loop[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      size_t shift = label_at != SIZE_MAX && i >= label_at ? 1 : 0;
      (void)nyr_erase_instruction(f, i + count + shift);
    }
  }
  return true;
}

/*
 * Exact trip count for a descending induction variable that lands on its
 * limit. This mirrors compute_trip() in scev.c, but takes the start value
 * from the induction phi's preheader incoming because SCEV only publishes
 * `init` when it proved the constant on its own path.
 */
static bool bitasm_trip_count(const nyr_func_t *f, const int *defs,
                              const nyr_scev_loop_t *loop,
                              const nyr_inst_t *iv_phi, int64_t pre_label,
                              uint64_t *out, int64_t *start_out) {
  if (!loop->limit_is_const || loop->step >= 0 || !iv_phi ||
      iv_phi->phi_incoming_len != 2)
    return false;
  int64_t start = 0;
  bool found = false;
  for (size_t k = 0; k < iv_phi->phi_incoming_len; ++k)
    if (iv_phi->phi_incoming[k].predecessor_label == pre_label) {
      if (!const_i64_val(f, defs, iv_phi->phi_incoming[k].value, &start))
        return false;
      found = true;
    }
  if (!found)
    return false;
  ny_i128 mag = -(ny_i128)loop->step;
  ny_i128 limit = loop->limit;
  ny_i128 n = 0;
  if (loop->predicate == NYIR_CMP_GE) {
    if (start < limit)
      return false;
    n = (start - limit) / mag + 1;
  } else if (loop->predicate == NYIR_CMP_GT) {
    if (start <= limit)
      return false;
    n = (start - limit + mag - 1) / mag;
  } else {
    return false;
  }
  if (n < 1 || n > 62)
    return false;
  ny_i128 exit_value = (ny_i128)start + n * loop->step;
  if (exit_value < INT64_MIN || exit_value > INT64_MAX)
    return false;
  *out = (uint64_t)n;
  if (start_out)
    *start_out = start;
  return true;
}

/*
 * Fold one bit-reassembly loop. Returns true when a loop was removed; the
 * caller then rebuilds its analyses because instruction indices moved.
 */
#define BITASM_REJECT(why)                                                     \
  do {                                                                         \
    if (nir_bitasm_trace())                                                    \
      fprintf(stderr, "[bitasm] reject label=%lld: %s\n",                      \
              (long long)cfg.block_label[header], why);                        \
    goto bitasm_next_loop;                                                     \
  } while (0)

static bool nir_bitasm_fold_once(nyr_func_t *f) {
  nyr_cfg_t cfg = {0};
  nyr_scev_info_t info = {0};
  nyr_use_def_t uses = {0};
  int *defs = nyr_build_defs(f);
  if (!defs || !nyr_cfg_build(f, &cfg) || !nyr_scev_analyze_with_cfg(f, &info, &cfg, defs, NULL) ||
      !nyr_build_use_def(f, &uses)) {
    free(defs);
    nyr_cfg_free(&cfg);
    nyr_scev_free(&info);
    nyr_use_def_free(&uses);
    return false;
  }
  if (nir_bitasm_trace())
    fprintf(stderr, "[bitasm] enter len=%zu loops=%zu\n", f->len, info.count);
  bool *in_loop = calloc(cfg.block_count, sizeof(*in_loop));
  bool applied = false;
  if (in_loop) {
    for (size_t li = 0; li < info.count && !applied; ++li) {
      const nyr_scev_loop_t *loop = &info.loops[li];
      if (nir_bitasm_trace() && loop->step == -1)
        fprintf(stderr,
                "[bitasm] desc label=%lld limit=%lld const=%d tripk=%d "
                "trip=%llu step=%lld\n",
                (long long)cfg.block_label[loop->header_block],
                (long long)loop->limit, loop->limit_is_const ? 1 : 0,
                loop->trip_count_known ? 1 : 0,
                (unsigned long long)loop->trip_count, (long long)loop->step);
      if (loop->step != -1 || !loop->limit_is_const || loop->iv < 0)
        continue;
      if (loop->header_block >= cfg.block_count ||
          loop->preheader_block >= cfg.block_count)
        continue;
      memset(in_loop, 0, cfg.block_count * sizeof(*in_loop));
      if (nir_bitasm_trace())
        bitasm_dump_block(f, &cfg, loop->header_block, "header");
      if (!nyr_cfg_natural_loop_blocks(&cfg, loop->latch_block,
                                       loop->header_block, in_loop,
                                       cfg.block_count))
        continue;
      size_t pre = loop->preheader_block;
      size_t header = loop->header_block;
      /*
       * The preheader is the only entry and the loop has one exit.
       */
      if (cfg.succ_offsets[pre + 1] - cfg.succ_offsets[pre] != 1 ||
          cfg.succ_blocks[cfg.succ_offsets[pre]] != header)
        continue;
      size_t exit_block = SIZE_MAX;
      bool multi_exit = false;
      for (size_t pi = cfg.succ_offsets[header];
           pi < cfg.succ_offsets[header + 1]; ++pi) {
        size_t s = cfg.succ_blocks[pi];
        if (in_loop[s])
          continue;
        if (exit_block != SIZE_MAX)
          multi_exit = true;
        exit_block = s;
      }
      if (multi_exit || exit_block == SIZE_MAX || exit_block >= cfg.block_count)
        continue;
      for (size_t b = 0; b < cfg.block_count && !multi_exit; ++b) {
        if (!in_loop[b] || b == header)
          continue;
        for (size_t e = cfg.succ_offsets[b]; e < cfg.succ_offsets[b + 1]; ++e) {
          size_t succ = cfg.succ_blocks[e];
          if (!in_loop[succ] ||
              (succ <= b && (b != loop->latch_block || succ != header))) {
            multi_exit = true;
            break;
          }
        }
      }
      if (multi_exit)
        continue;
      /*
       * Adding the preheader as a new predecessor of the exit must not
       * invalidate an existing PHI, so require a PHI-free exit.
       */
      bool exit_has_phi = false;
      for (size_t i = cfg.block_start[exit_block];
           i < cfg.block_end[exit_block]; ++i)
        if (f->data[i].op == NYIR_PHI)
          exit_has_phi = true;
      if (exit_has_phi)
        continue;
      bool pure = bitasm_loop_is_pure(f, &cfg, in_loop);
      if (pure && nir_bitasm_trace())
        fprintf(stderr, "[bitasm] pure label=%lld\n",
                (long long)cfg.block_label[header]);
      if (!pure) {
        if (nir_bitasm_trace())
          fprintf(stderr, "[bitasm] reject label=%lld: impure loop\n",
                  (long long)cfg.block_label[header]);
        continue;
      }
      /*
       * Exactly one non-induction header PHI holds the assembled value.
       */
      int node_phi = -1;
      int other_phis = 0;
      const nyr_inst_t *iv_phi = NULL;
      for (size_t i = cfg.block_start[header]; i < cfg.block_end[header]; ++i) {
        const nyr_inst_t *in = &f->data[i];
        if (in->op != NYIR_PHI)
          continue;
        if (in->dst == loop->iv) {
          iv_phi = in;
          continue;
        }
        node_phi = (int)i;
        other_phis++;
      }
      if (!iv_phi)
        BITASM_REJECT("no induction phi");
      if (node_phi < 0 || other_phis != 1)
        BITASM_REJECT("header phi count");
      /*
       * Exact trip count for the descending recurrence, taken from the
       * induction phi when SCEV did not publish one.
       */
      uint64_t trip = 0;
      int64_t iv_start = 0;
      if (!bitasm_trip_count(f, defs, loop, iv_phi, cfg.block_label[pre], &trip,
                             &iv_start) ||
          iv_start != (int64_t)trip - 1)
        BITASM_REJECT("bit window is not a descending sequence through zero");
      const nyr_inst_t *phi = &f->data[(size_t)node_phi];
      if (phi->phi_incoming_len != 2)
        BITASM_REJECT("state phi arity");
      int64_t pre_label = cfg.block_label[pre];
      int init_v = -1;
      int back_v = -1;
      for (size_t k = 0; k < 2; ++k) {
        if (phi->phi_incoming[k].predecessor_label == pre_label)
          init_v = phi->phi_incoming[k].value;
        else
          back_v = phi->phi_incoming[k].value;
      }
      if (init_v < 0 || back_v < 0)
        BITASM_REJECT("preheader incoming");
      int64_t init = 0;
      if (!const_i64_val(f, defs, init_v, &init))
        BITASM_REJECT("init not constant");
      /*
       * Two equivalent backedge forms are accepted:
       *   arithmetic: node_next = 2*node + ((key >> iv) & 1)
       *   if-converted: node_next = select(bit != 0, 2*node + 1, 2*node)
       * The frontend uses the arithmetic form once the diamond is folded.
       */
      const nyr_inst_t *back = bitasm_def(f, defs, back_v);
      /*
       * Signed 32-bit storage is transparent when even the maximum possible
       * final assembly fits in a nonnegative int32_t.
       */
      int64_t right_shift = 0, left_shift = 0;
      if (back && back->op == NYIR_SAR_I64 && init >= 0 &&
          (((ny_i128)init + 1) << trip) - 1 <= INT32_MAX &&
          const_i64_val(f, defs, back->b, &right_shift) && right_shift == 32) {
        const nyr_inst_t *left = bitasm_def(f, defs, back->a);
        if (left && left->op == NYIR_SHL_I64 &&
            const_i64_val(f, defs, left->b, &left_shift) && left_shift == 32)
          back = bitasm_def(f, defs, left->a);
      }
      int key = -1;
      bool matched = false;
      if (back && (back->op == NYIR_ADD_I64 || back->op == NYIR_OR_I64)) {
        int a = idiom_root_copy(f, defs, back->a);
        int b = idiom_root_copy(f, defs, back->b);
        if (bitasm_is_double(f, defs, a, phi->dst) &&
            bitasm_bit_expr(f, defs, b, loop->iv, 0, iv_start, &key))
          matched = true;
        else if (bitasm_is_double(f, defs, b, phi->dst) &&
                 bitasm_bit_expr(f, defs, a, loop->iv, 0, iv_start, &key))
          matched = true;
      }
      if (!matched && back && back->op == NYIR_SELECT_I64) {
        bool inc_true = false;
        bool inc_false = false;
        bool bit_true = false;
        if (bitasm_arm(f, defs, back->b, phi->dst, &inc_true) &&
            bitasm_arm(f, defs, back->c, phi->dst, &inc_false) &&
            inc_true != inc_false &&
            bitasm_bit_test(f, defs, back->a, loop->iv, 0, iv_start, &bit_true,
                            &key) &&
            inc_true == bit_true)
          matched = true;
      }
      if (!matched)
        matched = bitasm_phi_choice(f, defs, &cfg, back, loop->latch_block,
                                    phi->dst, loop->iv, 0, iv_start, &key);
      if (!matched) {
        if (nir_bitasm_trace()) {
          int root = idiom_root_copy(f, defs, back_v);
          fprintf(stderr,
                  "[bitasm] backedge v=%d root=%d defop=%d ivphi=%d "
                  "nodephi=%d\n",
                  back_v, root, back ? (int)back->op : -1, loop->iv, phi->dst);
          fprintf(stderr, "[bitasm] --body--\n");
          for (size_t bb = 0; bb < cfg.block_count; ++bb)
            if (in_loop[bb])
              bitasm_dump_block(f, &cfg, bb, "body");
        }
        BITASM_REJECT("backedge is not a bit assembly");
      }
      /*
       * The key must be invariant: defined outside and dominating the loop.
       */
      int key_di = defs[key];
      if (key_di < 0 || (size_t)key_di >= f->len)
        BITASM_REJECT("key has no definition");
      size_t key_block = cfg.inst_block[key_di];
      if (in_loop[key_block] || !nyr_cfg_dominates(&cfg, key_block, header))
        BITASM_REJECT("key is not loop invariant");
      /*
       * Nothing computed in the loop may be observed after it. The assembled
       * value is rewritten, so it is the one permitted escape.
       */
      bool escapes = false;
      for (int v = 0; v < f->next_value && !escapes; ++v) {
        if (v == phi->dst)
          continue;
        int di = defs[v];
        if (di < 0 || (size_t)di >= f->len)
          continue;
        if (!in_loop[cfg.inst_block[di]])
          continue;
        if ((size_t)v >= uses.value_count)
          continue;
        for (size_t u = uses.offsets[v]; u < uses.offsets[v + 1]; ++u) {
          size_t user = uses.users[u];
          if (user >= f->len)
            continue;
          if (!in_loop[cfg.inst_block[user]]) {
            escapes = true;
            break;
          }
        }
      }
      if (escapes)
        BITASM_REJECT("loop value escapes");
      /*
       * Locate the insertion point: the preheader terminator when it branches
       * to the header, otherwise one past the preheader's last instruction.
       */
      size_t term = nyr_block_last_non_nop(f, &cfg, pre);
      int64_t exit_label = cfg.block_label[exit_block];
      size_t exit_label_pos = SIZE_MAX;
      if (exit_label < 0) {
        exit_label = nyr_fresh_label(f);
        exit_label_pos = cfg.block_start[exit_block];
      }
      nir_bitasm_cand_t cand = {.node_phi = phi->dst,
                                .key = key,
                                .init = init,
                                .trip = trip,
                                .exit_label_pos = exit_label_pos,
                                .exit_label = exit_label};
      if (term > cfg.block_start[pre] && f->data[term - 1].op == NYIR_BR &&
          f->data[term - 1].imm == cfg.block_label[header]) {
        cand.explicit_br = true;
        cand.at = term - 1;
      } else {
        cand.explicit_br = false;
        cand.at = cfg.block_end[pre];
      }
      /*
       * The insertion must precede every removed instruction so the fixed
       * tombstone offset stays correct.
       */
      bool at_ok = true;
      for (size_t b = 0; b < cfg.block_count; ++b)
        if (in_loop[b] && cfg.block_start[b] < cand.at)
          at_ok = false;
      if (!at_ok)
        BITASM_REJECT("loop precedes preheader in layout");
      if (bitasm_apply(f, &cfg, in_loop, &cand)) {
        applied = true;
        if (nir_bitasm_trace())
          fprintf(stderr,
                  "[bitasm] fold trip=%llu init=%lld key=v%d exit=%lld\n",
                  (unsigned long long)cand.trip, (long long)cand.init, key,
                  (long long)cand.exit_label);
      }
    bitasm_next_loop:;
    }
    free(in_loop);
  }
  free(defs);
  nyr_cfg_free(&cfg);
  nyr_scev_free(&info);
  nyr_use_def_free(&uses);
  return applied;
}

static bool nir_loop_bit_assembly(nyr_func_t *f) {
  if (!f || f->next_value <= 0 || f->len < 8)
    return true;
  /*
   * Skip CFG/SCEV construction when the bit extraction is absent. The
   * native C frontend can still have width-normalizing shifts on its IV.
   */
  int *defs = nyr_build_defs(f);
  if (!defs)
    return true;
  bool has_bit = false;
  for (size_t i = 0; i < f->len && !has_bit; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_AND_I64)
      continue;
    for (int side = 0; side < 2 && !has_bit; ++side) {
      const nyr_inst_t *shift = bitasm_def(f, defs, side ? in->a : in->b);
      int64_t mask = 0;
      has_bit = shift && shift->op == NYIR_SAR_I64 &&
                const_i64_val(f, defs, side ? in->b : in->a, &mask) &&
                mask == 1 && !const_i64_val(f, defs, shift->b, NULL);
    }
  }
  free(defs);
  if (!has_bit)
    return true;
  if (f->untagged_values)
    nyr_bits_simplify(f);
  /*
   * Each fold moves instruction indices, so rebuild before the next candidate.
   */
  for (size_t round = 0; round < 8; ++round)
    if (!nir_bitasm_fold_once(f))
      break;
  return true;
}

/*
 * Canonicalize `iv * C` (C a power of 2 >= 2) to `iv << log2(C)` inside
 * a counted positive-step natural loop.  Exact under Nytrix's wrapping i64
 * multiply for any shift in [1, 63): (iv * 2^s) mod 2^64 == (iv << s).
 *
 *   iv * 2  -> iv << 1
 *   iv * 4  -> iv << 2
 *   ... up to iv * (1<<62) -> iv << 62
 *
 * For non-power-of-2 multipliers, leave them for general strength-reduce.
 *
 * Candidates are collected first and applied in descending instruction
 * position, so inserting a CONST before a MUL never invalidates the
 * position of a MUL that has not been rewritten yet (the old approach of
 * bumping cfg.block_end per insertion left the block ranges of every later
 * block stale and silently skipped MULs near block ends).
 *
 * Fold a single-block unit-step counted recurrence of the form
 *
 *   for (i = start; i < start + N; i++)
 *     x = (x == i) ? (x + 1) : (x + 2);
 *
 * When x0 is within the safe arithmetic headroom so neither arm nor the exit
 * value can wrap/overflow (proven in 32-bit when sext32 wraps the update, or
 * half-range 64-bit otherwise):
 *   - If start - (N - 1) <= x0 <= start, x catches up to i and stays locked
 *     with x == i through the final iteration, yielding start + N.
 *   - Otherwise x never meets i on any iteration, yielding x0 + 2 * N.
 */
static int idiom_unwrap_sext32(const nyr_func_t *f, const int *defs, int value,
                               bool *had_sext32) {
  int v = idiom_root_copy(f, defs, value);
  if (v < 0 || v >= f->next_value || defs[v] < 0)
    return v;
  const nyr_inst_t *in = &f->data[defs[v]];
  int64_t sh_r = 0, sh_l = 0;
  if (in->op == NYIR_SAR_I64 && const_i64_val(f, defs, in->b, &sh_r) &&
      sh_r == 32) {
    int sv = idiom_root_copy(f, defs, in->a);
    if (sv >= 0 && sv < f->next_value && defs[sv] >= 0) {
      const nyr_inst_t *shl = &f->data[defs[sv]];
      if (shl->op == NYIR_SHL_I64 &&
          const_i64_val(f, defs, shl->b, &sh_l) && sh_l == 32) {
        if (had_sext32)
          *had_sext32 = true;
        return idiom_root_copy(f, defs, shl->a);
      }
    }
  }
  return v;
}

static bool idiom_is_var_plus_const(const nyr_func_t *f, const int *defs,
                                    int value, int target_var, int64_t cval) {
  int v = idiom_root_copy(f, defs, value);
  if (v < 0 || v >= f->next_value || defs[v] < 0)
    return false;
  const nyr_inst_t *in = &f->data[defs[v]];
  if (in->op != NYIR_ADD_I64)
    return false;
  int64_t imm = 0;
  if (idiom_root_copy(f, defs, in->a) == target_var &&
      const_i64_val(f, defs, in->b, &imm) && imm == cval)
    return true;
  if (idiom_root_copy(f, defs, in->b) == target_var &&
      const_i64_val(f, defs, in->a, &imm) && imm == cval)
    return true;
  return false;
}

static bool loop_idiom_fold_eq_step_once(nyr_func_t *f) {
  if (!f || f->next_value <= 0 || f->len < 8)
    return false;
  nyr_cfg_t cfg = {0};
  nyr_scev_info_t info = {0};
  int *defs = nyr_build_defs(f);
  nyr_use_def_t uses = {0};
  if (!defs || !nyr_cfg_build(f, &cfg) || !nyr_scev_analyze_with_cfg(f, &info, &cfg, defs, NULL) ||
      !nyr_build_use_def(f, &uses)) {
    free(defs);
    nyr_use_def_free(&uses);
    nyr_cfg_free(&cfg);
    nyr_scev_free(&info);
    return false;
  }
  bool *in_loop = calloc(cfg.block_count ? cfg.block_count : 1, 1);
  bool applied = false;
  if (in_loop) {
    for (size_t li = 0; li < info.count && !applied; ++li) {
      const nyr_scev_loop_t *loop = &info.loops[li];
      if (!loop->trip_count_known || loop->trip_count < 2 ||
          loop->trip_count > (1ULL << 28) || !loop->init_is_const ||
          loop->step != 1 || loop->iv < 0 ||
          (loop->predicate != NYIR_CMP_LT && loop->predicate != NYIR_CMP_LE))
        continue;
      if (loop->header_block >= cfg.block_count ||
          loop->preheader_block >= cfg.block_count)
        continue;
      memset(in_loop, 0, cfg.block_count);
      if (!nyr_cfg_natural_loop_blocks(&cfg, loop->latch_block,
                                       loop->header_block, in_loop,
                                       cfg.block_count))
        continue;
      size_t pre = loop->preheader_block;
      size_t header = loop->header_block;
      if (cfg.succ_offsets[pre + 1] - cfg.succ_offsets[pre] != 1 ||
          cfg.succ_blocks[cfg.succ_offsets[pre]] != header)
        continue;
      size_t exit_block = SIZE_MAX;
      bool multi_exit = false;
      for (size_t pi = cfg.succ_offsets[header];
           pi < cfg.succ_offsets[header + 1]; ++pi) {
        size_t s = cfg.succ_blocks[pi];
        if (in_loop[s])
          continue;
        if (exit_block != SIZE_MAX)
          multi_exit = true;
        exit_block = s;
      }
      if (multi_exit || exit_block == SIZE_MAX || exit_block >= cfg.block_count)
        continue;
      for (size_t b = 0; b < cfg.block_count && !multi_exit; ++b) {
        if (!in_loop[b] || b == header)
          continue;
        for (size_t e = cfg.succ_offsets[b]; e < cfg.succ_offsets[b + 1]; ++e) {
          size_t succ = cfg.succ_blocks[e];
          if (!in_loop[succ] ||
              (succ <= b && (b != loop->latch_block || succ != header))) {
            multi_exit = true;
            break;
          }
        }
      }
      if (multi_exit || !bitasm_loop_is_pure(f, &cfg, in_loop))
        continue;
      bool exit_has_phi = false;
      for (size_t i = cfg.block_start[exit_block];
           i < cfg.block_end[exit_block]; ++i)
        if (f->data[i].op == NYIR_PHI)
          exit_has_phi = true;
      if (exit_has_phi)
        continue;
      int x_phi_idx = -1;
      int other_phis = 0;
      for (size_t i = cfg.block_start[header]; i < cfg.block_end[header]; ++i) {
        const nyr_inst_t *in = &f->data[i];
        if (in->op != NYIR_PHI)
          continue;
        if (in->dst == loop->iv)
          continue;
        x_phi_idx = (int)i;
        other_phis++;
      }
      if (x_phi_idx < 0 || other_phis != 1)
        continue;
      const nyr_inst_t *x_phi = &f->data[(size_t)x_phi_idx];
      if (x_phi->phi_incoming_len != 2 || !x_phi->phi_incoming)
        continue;
      int64_t pre_label = cfg.block_label[pre];
      int x0 = -1, x_back = -1;
      for (size_t k = 0; k < 2; ++k) {
        if (x_phi->phi_incoming[k].predecessor_label == pre_label)
          x0 = x_phi->phi_incoming[k].value;
        else
          x_back = x_phi->phi_incoming[k].value;
      }
      if (x0 < 0 || x_back < 0)
        continue;
      bool had_sext32 = false;
      int sel_v = idiom_unwrap_sext32(f, defs, x_back, &had_sext32);
      if (sel_v < 0 || sel_v >= f->next_value || defs[sel_v] < 0)
        continue;
      const nyr_inst_t *sel = &f->data[defs[sel_v]];
      if (sel->op != NYIR_SELECT_I64)
        continue;
      int cmp_v = idiom_root_copy(f, defs, sel->a);
      if (cmp_v < 0 || cmp_v >= f->next_value || defs[cmp_v] < 0)
        continue;
      const nyr_inst_t *cmp = &f->data[defs[cmp_v]];
      if (cmp->op != NYIR_CMP_I64 ||
          (cmp->cmp != NYIR_CMP_EQ && cmp->cmp != NYIR_CMP_NE))
        continue;
      int ca = idiom_root_copy(f, defs, cmp->a);
      int cb = idiom_root_copy(f, defs, cmp->b);
      if (!((ca == x_phi->dst && cb == loop->iv) ||
            (cb == x_phi->dst && ca == loop->iv)))
        continue;
      int tv = cmp->cmp == NYIR_CMP_EQ ? sel->b : sel->c;
      int fv = cmp->cmp == NYIR_CMP_EQ ? sel->c : sel->b;
      int traw = idiom_unwrap_sext32(f, defs, tv, &had_sext32);
      int fraw = idiom_unwrap_sext32(f, defs, fv, &had_sext32);
      if (!idiom_is_var_plus_const(f, defs, traw, x_phi->dst, 1) ||
          !idiom_is_var_plus_const(f, defs, fraw, x_phi->dst, 2))
        continue;
      /*
       * Nothing computed in the loop may escape except x_phi.
       */
      bool escapes = false;
      for (int v = 0; v < f->next_value && !escapes; ++v) {
        if (v == x_phi->dst)
          continue;
        int di = defs[v];
        if (di < 0 || (size_t)di >= f->len || !in_loop[cfg.inst_block[di]])
          continue;
        if ((size_t)v >= uses.value_count)
          continue;
        for (size_t u = uses.offsets[v]; u < uses.offsets[v + 1]; ++u) {
          size_t user = uses.users[u];
          if (user < f->len && !in_loop[cfg.inst_block[user]]) {
            escapes = true;
            break;
          }
        }
      }
      if (escapes)
        continue;
      int64_t n = (int64_t)loop->trip_count;
      int64_t start = loop->init;
      if ((ny_i128)start + n > INT32_MAX || (ny_i128)start - n < INT32_MIN)
        continue;
      int x0_root = idiom_root_copy(f, defs, x0);
      if (x0_root < 0 || x0_root >= f->next_value || defs[x0_root] < 0)
        continue;
      const nyr_inst_t *x0_in = &f->data[defs[x0_root]];
      int64_t xmin = 0, xmax = 0;
      if (x0_in->op == NYIR_CONST_I64) {
        xmin = xmax = x0_in->imm;
      } else if (x0_in->range.has_min && x0_in->range.has_max) {
        xmin = x0_in->range.min;
        xmax = x0_in->range.max;
      } else if (x0_in->op == NYIR_MOD_I64 &&
                 const_i64_val(f, defs, x0_in->b, &xmax) && xmax > 0) {
        /*
         * Signed remainder is bounded even when the dividend is unknown.
         */
        --xmax;
        xmin = -xmax;
      } else {
        continue;
      }
      if (had_sext32) {
        if (xmin < INT32_MIN || (ny_i128)xmax + 2 * (ny_i128)n > INT32_MAX)
          continue;
      } else {
        if (xmin < INT64_MIN / 2 ||
            (ny_i128)xmax + 2 * (ny_i128)n > INT64_MAX / 2)
          continue;
      }
      size_t term = nyr_block_last_non_nop(f, &cfg, pre);
      bool explicit_br = term > cfg.block_start[pre] &&
                         f->data[term - 1].op == NYIR_BR &&
                         f->data[term - 1].imm == cfg.block_label[header];
      size_t at = explicit_br ? term - 1 : cfg.block_end[pre];
      bool at_ok = true;
      for (size_t b = 0; b < cfg.block_count; ++b)
        if (in_loop[b] && cfg.block_start[b] < at)
          at_ok = false;
      if (!at_ok)
        continue;
      int64_t exit_label = cfg.block_label[exit_block];
      size_t exit_label_pos = SIZE_MAX;
      if (exit_label < 0) {
        exit_label = nyr_fresh_label(f);
        exit_label_pos = cfg.block_start[exit_block];
        if (exit_label < 0)
          continue;
      }
      nyr_func_t cand = {0};
      if (!nyr_ir_func_clone(f, &cand))
        continue;
      size_t count = explicit_br ? 9u : 10u;
      if (!nir_ensure_inst_space(&cand, count + (exit_label_pos != SIZE_MAX ? 1u : 0u))) {
        nyr_ir_func_free(&cand);
        continue;
      }
      int c_start = cand.next_value++;
      int c_lo = cand.next_value++;
      int c_hit = cand.next_value++;
      int c_2n = cand.next_value++;
      int le_v = cand.next_value++;
      int ge_v = cand.next_value++;
      int hits_v = cand.next_value++;
      int x_miss = cand.next_value++;
      int x_final = cand.next_value++;
      for (size_t i = 0; i < cand.len; ++i) {
        size_t b = cfg.inst_block[i];
        if (b < cfg.block_count && in_loop[b])
          continue;
        nyr_inst_t *inst = &cand.data[i];
        if (inst->a == x_phi->dst)
          inst->a = x_final;
        if (inst->b == x_phi->dst)
          inst->b = x_final;
        if (inst->c == x_phi->dst)
          inst->c = x_final;
        if (inst->d == x_phi->dst)
          inst->d = x_final;
        if (inst->e == x_phi->dst)
          inst->e = x_final;
        if (inst->f == x_phi->dst)
          inst->f = x_final;
        for (size_t k = 0; k < inst->extra_args_len; ++k)
          if (inst->extra_args[k] == x_phi->dst)
            inst->extra_args[k] = x_final;
        for (size_t k = 0; k < inst->phi_incoming_len; ++k)
          if (inst->phi_incoming[k].value == x_phi->dst)
            inst->phi_incoming[k].value = x_final;
      }
      if (exit_label_pos != SIZE_MAX) {
        memmove(&cand.data[exit_label_pos + 1], &cand.data[exit_label_pos],
                (cand.len - exit_label_pos) * sizeof(*cand.data));
        cand.len += 1;
        cand.data[exit_label_pos] = (nyr_inst_t){.op = NYIR_LABEL,
                                                 .dst = -1,
                                                 .a = -1,
                                                 .b = -1,
                                                 .c = -1,
                                                 .d = -1,
                                                 .e = -1,
                                                 .f = -1,
                                                 .imm = exit_label};
        cand.data[exit_label_pos].effects =
            nyr_inst_effects(&cand.data[exit_label_pos]);
      }
      memmove(&cand.data[at + count], &cand.data[at],
              (cand.len - at) * sizeof(*cand.data));
      cand.len += count;
      size_t w = at;
      cand.data[w++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                    .dst = c_start,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = start};
      cand.data[w++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                    .dst = c_lo,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = start - (n - 1)};
      cand.data[w++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                    .dst = c_hit,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = start + n};
      cand.data[w++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                    .dst = c_2n,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = 2 * n};
      cand.data[w++] = (nyr_inst_t){.op = NYIR_CMP_I64,
                                    .dst = le_v,
                                    .a = x0,
                                    .b = c_start,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .cmp = NYIR_CMP_LE};
      cand.data[w++] = (nyr_inst_t){.op = NYIR_CMP_I64,
                                    .dst = ge_v,
                                    .a = x0,
                                    .b = c_lo,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .cmp = NYIR_CMP_GE};
      cand.data[w++] = (nyr_inst_t){.op = NYIR_AND_I64,
                                    .dst = hits_v,
                                    .a = le_v,
                                    .b = ge_v,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1};
      cand.data[w++] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                    .dst = x_miss,
                                    .a = x0,
                                    .b = c_2n,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1};
      cand.data[w++] = (nyr_inst_t){.op = NYIR_SELECT_I64,
                                    .dst = x_final,
                                    .a = hits_v,
                                    .b = c_hit,
                                    .c = x_miss,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1};
      if (explicit_br) {
        cand.data[at + count].imm = exit_label;
      } else {
        cand.data[w++] = (nyr_inst_t){.op = NYIR_BR,
                                      .dst = -1,
                                      .a = -1,
                                      .b = -1,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .imm = exit_label};
      }
      for (size_t k = at; k < at + count; ++k)
        cand.data[k].effects = nyr_inst_effects(&cand.data[k]);
      for (size_t b = 0; b < cfg.block_count; ++b) {
        if (!in_loop[b])
          continue;
        for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
          size_t shift =
              exit_label_pos != SIZE_MAX && i >= exit_label_pos ? 1 : 0;
          (void)nyr_erase_instruction(&cand, i + count + shift);
        }
      }
      char err[256] = {0};
      if (nyr_ir_verify(&cand, err, sizeof(err))) {
        nyr_func_replace(f, &cand);
        applied = true;
      } else {
        nyr_ir_func_free(&cand);
      }
    }
    free(in_loop);
  }
  free(defs);
  nyr_use_def_free(&uses);
  nyr_cfg_free(&cfg);
  nyr_scev_free(&info);
  return applied;
}

bool nyr_loop_eq_step(nyr_func_t *f) {
  if (!f)
    return true;
  /*
   * Do not build loop analyses for functions without a candidate select.
   */
  size_t i = 0;
  while (i < f->len && f->data[i].op != NYIR_SELECT_I64)
    ++i;
  if (i < f->len)
    for (size_t round = 0; round < 4; ++round)
      if (!loop_idiom_fold_eq_step_once(f))
        break;
  return true;
}

bool nyr_loop_idiom(nyr_func_t *f) {
  if (!f || f->next_value <= 0)
    return true;
  nyr_loop_eq_step(f);
  nyr_cfg_t cfg = {0};
  nyr_scev_info_t info = {0};
  int *defs = nyr_build_defs(f);
  if (!defs || !nyr_cfg_build(f, &cfg) || !nyr_scev_analyze_with_cfg(f, &info, &cfg, defs, NULL)) {
    free(defs);
    nyr_cfg_free(&cfg);
    nyr_scev_free(&info);
    return false;
  }
  bool *in_loop = calloc(cfg.block_count, sizeof(*in_loop));
  if (!in_loop) {
    free(defs);
    nyr_cfg_free(&cfg);
    nyr_scev_free(&info);
    return false;
  }
  nir_loop_idiom_mul_t *cands = NULL;
  size_t cand_count = 0, cand_cap = 0;
  for (size_t li = 0; li < info.count; ++li) {
    const nyr_scev_loop_t *loop = &info.loops[li];
    if (loop->step <= 0 || !loop->limit_is_const ||
        !nyr_cfg_natural_loop_blocks(&cfg, loop->latch_block,
                                     loop->header_block, in_loop,
                                     cfg.block_count))
      continue;
    for (size_t block = 0; block < cfg.block_count; ++block) {
      if (!in_loop[block])
        continue;
      for (size_t i = cfg.block_start[block]; i < cfg.block_end[block]; ++i) {
        const nyr_inst_t *in = &f->data[i];
        if (in->op != NYIR_MUL_I64)
          continue;
        /*
         * Identify the iv operand and the constant multiplier.
         */
        int iv_operand = -1;
        int64_t multiplier = 0;
        if (idiom_root_copy(f, defs, in->a) == loop->iv &&
            const_i64_val(f, defs, in->b, &multiplier)) {
          iv_operand = in->a;
        } else if (idiom_root_copy(f, defs, in->b) == loop->iv &&
                   const_i64_val(f, defs, in->a, &multiplier)) {
          iv_operand = in->b;
        }
        if (iv_operand < 0 || multiplier <= 1)
          continue;
        /*
         * Only handle exact powers of two.
         */
        if (multiplier <= 0 || (multiplier & (multiplier - 1)) != 0)
          continue;
        int shift = 0;
        int64_t v = multiplier;
        while (v > 1) {
          v >>= 1;
          shift++;
        }
        if (shift < 1 || shift > 62)
          continue;
        if (cand_count == cand_cap) {
          size_t new_cap = cand_cap ? cand_cap * 2 : 16;
          nir_loop_idiom_mul_t *grown =
              realloc(cands, new_cap * sizeof(*grown));
          if (!grown) {
            free(cands);
            free(in_loop);
            free(defs);
            nyr_cfg_free(&cfg);
            nyr_scev_free(&info);
            return false;
          }
          cands = grown;
          cand_cap = new_cap;
        }
        cands[cand_count++] =
            (nir_loop_idiom_mul_t){.pos = i, .src = iv_operand, .shift = shift};
      }
    }
  }
  for (size_t ci = cand_count; ci > 0; --ci) {
    const nir_loop_idiom_mul_t *c = &cands[ci - 1];
    size_t i = c->pos;
    /*
     * Another candidate may already have rewritten this position (nested
     * loops can match the same MUL twice); only rewrite a live MUL.
     */
    if (i >= f->len || f->data[i].op != NYIR_MUL_I64)
      continue;
    int shift_dst = f->next_value++;
    if (!nir_ensure_inst_space(f, 1)) {
      free(cands);
      free(in_loop);
      free(defs);
      nyr_cfg_free(&cfg);
      nyr_scev_free(&info);
      return false;
    }
    memmove(&f->data[i + 1], &f->data[i], (f->len - i) * sizeof(*f->data));
    f->len++;
    f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                              .dst = shift_dst,
                              .a = -1,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = (int64_t)c->shift};
    nyr_inst_t *mul = &f->data[i + 1];
    mul->op = NYIR_SHL_I64;
    mul->a = c->src;
    mul->b = shift_dst;
    mul->flags = 0;
    mul->effects = nyr_inst_effects(mul);
    /*
     * MUL is not an alias-producing operation in the alias contract.
     */
    mul->alias_class = 0;
  }
  free(cands);
  free(in_loop);
  free(defs);
  nyr_cfg_free(&cfg);
  nyr_scev_free(&info);
  /*
   * The DNA-complement rewrite (3 - x → x ^ 3) was removed: the
   * identity holds only for 2-bit bases (x in [0,3]) and only for the
   * const-on-the-left orientation, none of which is provable from
   * local pattern shape. Applied to an arbitrary loaded value it
   * changed results outright.
   */
  static _Atomic int no_bit_asm_cached = -1;
  int no_bit_asm = atomic_load_explicit(&no_bit_asm_cached, memory_order_relaxed);
  if (no_bit_asm < 0) {
    no_bit_asm = getenv("NYTRIX_NO_BIT_ASSEMBLY") != NULL ? 1 : 0;
    atomic_store_explicit(&no_bit_asm_cached, no_bit_asm, memory_order_relaxed);
  }
  if (!no_bit_asm)
    (void)nir_loop_bit_assembly(f);
  return true;
}

/*
 * Conservative loop interchange for rectangular nests with no loop-carried
 * state and only effects proven independent of the reordered iteration space.
 */

static int interchange_root_copy(const nyr_func_t *f, const int *defs,
                                 int value) {
  return nyr_strip_copy_chain(f, defs, value, 32);
}

static bool is_iv_control_use(const nyr_inst_t *in, int iv, int next) {
  if (in->op == NYIR_PHI || in->op == NYIR_COPY)
    return true;
  if (in->op == NYIR_CMP_I64 && in->a == iv)
    return true;
  if ((in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64) && in->dst == next)
    return true;
  return false;
}

static bool interchange_iv_use_allowed(const nyr_cfg_t *cfg,
                                       const bool *inner_blocks,
                                       const nyr_inst_t *in, size_t index,
                                       const bool *safe_stores, int iv,
                                       int next) {
  if (is_iv_control_use(in, iv, next) || (safe_stores && safe_stores[index]))
    return true;
  size_t block = cfg->inst_block[index];
  if (block >= cfg->block_count || !inner_blocks[block])
    return false;
  switch (in->op) {
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_MUL_I64:
  case NYIR_SHL_I64:
    return true;
  default:
    return false;
  }
}

static bool iv_has_only_control_uses(const nyr_func_t *f, const int *defs,
                                     const nyr_cfg_t *cfg,
                                     const bool *inner_blocks,
                                     const bool *safe_stores,
                                     const nyr_scev_loop_t *outer,
                                     const nyr_scev_loop_t *inner) {
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_PHI) {
      /*
       * The induction PHIs define the two loop variables. Other PHIs can
       * carry either variable out of the loop; that is an observable use,
       * even though the PHI itself is a control-flow merge.
       */
      if (in->dst == outer->iv || in->dst == inner->iv)
        continue;
      for (size_t k = 0; k < in->phi_incoming_len; ++k) {
        int incoming =
            interchange_root_copy(f, defs, in->phi_incoming[k].value);
        if (incoming == outer->iv || incoming == inner->iv)
          return false;
      }
      continue;
    }
    nyr_inst_t canonical = *in;
    canonical.a = interchange_root_copy(f, defs, canonical.a);
    canonical.b = interchange_root_copy(f, defs, canonical.b);
    canonical.c = interchange_root_copy(f, defs, canonical.c);
    canonical.d = interchange_root_copy(f, defs, canonical.d);
    canonical.e = interchange_root_copy(f, defs, canonical.e);
    canonical.f = interchange_root_copy(f, defs, canonical.f);
    bool uses_outer = canonical.a == outer->iv || canonical.b == outer->iv ||
                      canonical.c == outer->iv || canonical.d == outer->iv ||
                      canonical.e == outer->iv || canonical.f == outer->iv;
    bool uses_inner = canonical.a == inner->iv || canonical.b == inner->iv ||
                      canonical.c == inner->iv || canonical.d == inner->iv ||
                      canonical.e == inner->iv || canonical.f == inner->iv;
    for (size_t k = 0; k < canonical.extra_args_len; ++k) {
      int arg = interchange_root_copy(f, defs, canonical.extra_args[k]);
      uses_outer |= arg == outer->iv;
      uses_inner |= arg == inner->iv;
    }
    if (uses_outer &&
        !interchange_iv_use_allowed(cfg, inner_blocks, &canonical, i,
                                    safe_stores, outer->iv, outer->next_value))
      return false;
    if (uses_inner &&
        !interchange_iv_use_allowed(cfg, inner_blocks, &canonical, i,
                                    safe_stores, inner->iv, inner->next_value))
      return false;
  }
  return true;
}

static nyr_inst_t *loop_cmp(nyr_func_t *f, const nyr_cfg_t *cfg,
                            const int *defs, const nyr_scev_loop_t *l) {
  if (!f || !cfg || !l || l->header_block >= cfg->block_count)
    return NULL;
  for (size_t i = cfg->block_start[l->header_block];
       i < cfg->block_end[l->header_block]; ++i)
    if (f->data[i].op == NYIR_CMP_I64 &&
        interchange_root_copy(f, defs, f->data[i].a) == l->iv &&
        interchange_root_copy(f, defs, f->data[i].b) ==
            interchange_root_copy(f, defs, l->limit_value))
      return &f->data[i];
  return NULL;
}

static bool interchange_inst_uses_value(const nyr_inst_t *in, int value) {
  if (in->a == value || in->b == value || in->c == value || in->d == value ||
      in->e == value || in->f == value)
    return true;
  for (size_t i = 0; i < in->extra_args_len; ++i)
    if (in->extra_args[i] == value)
      return true;
  for (size_t i = 0; i < in->phi_incoming_len; ++i)
    if (in->phi_incoming[i].value == value)
      return true;
  return false;
}

static bool interchange_inst_uses_only_address(const nyr_inst_t *in,
                                               int address) {
  return in->a == address && in->b != address && in->c != address &&
         in->d != address && in->e != address && in->f != address &&
         in->extra_args_len == 0 && in->phi_incoming_len == 0;
}

typedef struct {
  int root;
  nyr_scev_affine_t offset;
} interchange_address_t;

static bool interchange_scalar_address_offset(
    const nyr_func_t *f, const nyr_scev_info_t *info, const int *defs,
    const nyr_cfg_t *cfg, const nyr_scev_loop_t *outer,
    const nyr_scev_loop_t *inner, int value, size_t at, unsigned depth,
    nyr_scev_affine_t *out);

static bool interchange_address_from_root(const nyr_func_t *f,
                                          const nyr_scev_info_t *info,
                                          const int *defs, const nyr_cfg_t *cfg,
                                          const nyr_scev_loop_t *outer,
                                          const nyr_scev_loop_t *inner,
                                          int value, size_t at, unsigned depth,
                                          interchange_address_t *out) {
  if (!f || !info || !defs || !cfg || !outer || !inner || !out || depth > 16)
    return false;
  value = interchange_root_copy(f, defs, value);
  if (value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  const nyr_inst_t *def = &f->data[(size_t)defs[value]];
  /*
   * A pointer-producing value is a provenance root.  ALLOCA roots carry a
   * statically known extent; external roots do not, so their individual
   * accesses must retain the frontend's in-bounds proof marker.
   */
  if (def->scalar_class == NYIR_SCALAR_POINTER && def->op != NYIR_ADD_I64) {
    out->root = value;
    out->offset = (nyr_scev_affine_t){
        .iv = {-1, -1},
        .range = {.has_min = true, .has_max = true, .min = 0, .max = 0}};
    return true;
  }
  if (def->op != NYIR_ADD_I64)
    return false;

  int operands[2] = {def->a, def->b};
  for (size_t base_index = 0; base_index < 2; ++base_index) {
    interchange_address_t base = {0};
    if (!interchange_address_from_root(f, info, defs, cfg, outer, inner,
                                       operands[base_index], at, depth + 1,
                                       &base))
      continue;
    nyr_scev_affine_t offset = {0};
    if (!interchange_scalar_address_offset(f, info, defs, cfg, outer, inner,
                                           operands[1 - base_index], at, 0,
                                           &offset))
      continue;
    ny_i128 constant = (ny_i128)base.offset.constant + offset.constant;
    ny_i128 minimum = (ny_i128)base.offset.range.min + offset.range.min;
    ny_i128 maximum = (ny_i128)base.offset.range.max + offset.range.max;
    if (constant < INT64_MIN || constant > INT64_MAX || minimum < INT64_MIN ||
        minimum > INT64_MAX || maximum < INT64_MIN || maximum > INT64_MAX)
      return false;
    out->root = base.root;
    out->offset = offset;
    out->offset.constant = (int64_t)constant;
    out->offset.range.min = (int64_t)minimum;
    out->offset.range.max = (int64_t)maximum;
    return true;
  }
  return false;
}

static bool interchange_scalar_address_offset(
    const nyr_func_t *f, const nyr_scev_info_t *info, const int *defs,
    const nyr_cfg_t *cfg, const nyr_scev_loop_t *outer,
    const nyr_scev_loop_t *inner, int value, size_t at, unsigned depth,
    nyr_scev_affine_t *out) {
  if (!f || !info || !defs || !cfg || !outer || !inner || !out || depth > 32 ||
      !nyr_scev_affine_at_cfg(f, info, defs, cfg, value, at, out) ||
      !out->range.has_min || !out->range.has_max)
    return false;
  for (size_t i = 0; i < 2; ++i)
    if (out->iv[i] >= 0 && out->iv[i] != outer->iv && out->iv[i] != inner->iv)
      return false;

  int resolved = interchange_root_copy(f, defs, value);
  if (resolved < 0 || resolved >= f->next_value || defs[resolved] < 0)
    return false;
  const nyr_inst_t *def = &f->data[(size_t)defs[resolved]];
  if (def->op == NYIR_CONST_I64 || resolved == outer->iv ||
      resolved == inner->iv)
    return true;
  if (def->op != NYIR_ADD_I64 && def->op != NYIR_SUB_I64 &&
      def->op != NYIR_MUL_I64 && def->op != NYIR_SHL_I64)
    return false;
  nyr_scev_affine_t checked = {0};
  if (!nyr_scev_affine_at_cfg(f, info, defs, cfg, resolved, at, &checked) ||
      !checked.range.has_min || !checked.range.has_max)
    return false;
  if (!interchange_scalar_address_offset(f, info, defs, cfg, outer, inner,
                                         def->a, at, depth + 1, &checked))
    return false;
  if (def->op != NYIR_SHL_I64 &&
      !interchange_scalar_address_offset(f, info, defs, cfg, outer, inner,
                                         def->b, at, depth + 1, &checked))
    return false;
  return true;
}

static int64_t interchange_affine_coefficient(const nyr_scev_affine_t *a,
                                              int iv) {
  if (!a || iv < 0)
    return 0;
  for (size_t i = 0; i < 2; ++i)
    if (a->iv[i] == iv)
      return a->coefficient[i];
  return 0;
}

static bool interchange_store_is_injective(const nyr_scev_affine_t *address,
                                           const nyr_scev_loop_t *outer,
                                           const nyr_scev_loop_t *inner) {
  if (!address || !outer || !inner || !outer->trip_count_known ||
      !inner->trip_count_known || outer->trip_count == 0 ||
      inner->trip_count == 0)
    return false;
  ny_i128 outer_delta =
      (ny_i128)interchange_affine_coefficient(address, outer->iv) *
      outer->step;
  ny_i128 inner_delta =
      (ny_i128)interchange_affine_coefficient(address, inner->iv) *
      inner->step;
  if (outer_delta < 0)
    outer_delta = -outer_delta;
  if (inner_delta < 0)
    inner_delta = -inner_delta;
  if ((outer->trip_count > 1 && outer_delta == 0) ||
      (inner->trip_count > 1 && inner_delta == 0))
    return false;
  if (outer->trip_count <= 1 || inner->trip_count <= 1)
    return true;
  ny_i128 outer_span = outer_delta * (outer->trip_count - 1);
  ny_i128 inner_span = inner_delta * (inner->trip_count - 1);
  return outer_delta > inner_span || inner_delta > outer_span;
}

static bool interchange_same_affine_store_map(const nyr_scev_affine_t *a,
                                              const nyr_scev_affine_t *b) {
  if (!a || !b || a->constant != b->constant)
    return false;
  for (size_t i = 0; i < 2; ++i)
    if (a->iv[i] != b->iv[i] || a->coefficient[i] != b->coefficient[i])
      return false;
  return true;
}

static bool interchange_store_ranges_disjoint(const nyr_scev_affine_t *a,
                                              const nyr_scev_affine_t *b) {
  if (!a || !b || !a->range.has_min || !a->range.has_max || !b->range.has_min ||
      !b->range.has_max)
    return false;
  return (ny_i128)a->range.max + 8 <= b->range.min ||
         (ny_i128)b->range.max + 8 <= a->range.min;
}

static bool interchange_allocation_uses_confined(
    const nyr_func_t *f, const nyr_scev_info_t *info, const int *defs,
    const nyr_cfg_t *cfg, const nyr_scev_loop_t *outer,
    const nyr_scev_loop_t *inner, int root) {
  if (!f || !info || !defs || !cfg || root < 0 || root >= f->next_value)
    return false;
  size_t value_count = (size_t)f->next_value;
  uint8_t *address_values = calloc(value_count ? value_count : 1, 1);
  if (!address_values)
    return false;
  address_values[root] = 1;
  for (size_t v = 0; v < value_count; ++v) {
    if (defs[v] < 0 || (size_t)defs[v] >= f->len)
      continue;
    interchange_address_t address = {0};
    if (interchange_address_from_root(f, info, defs, cfg, outer, inner, (int)v,
                                      (size_t)defs[v], 0, &address) &&
        address.root == root)
      address_values[v] = 1;
  }

  bool confined = true;
  for (size_t i = 0; i < f->len && confined; ++i) {
    const nyr_inst_t *in = &f->data[i];
    int operands[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < 6; ++k) {
      int value = operands[k];
      if (value < 0 || (size_t)value >= value_count || !address_values[value])
        continue;
      bool derived =
          in->dst >= 0 && (size_t)in->dst < value_count &&
          address_values[in->dst] &&
          ((in->op == NYIR_ADD_I64 && (k == 0 || k == 1) &&
            (operands[1 - k] < 0 || (size_t)operands[1 - k] >= value_count ||
             !address_values[operands[1 - k]])) ||
           (in->op == NYIR_COPY && k == 0));
      bool memory_use =
          (in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) && k == 0;
      if (!derived && !memory_use) {
        confined = false;
        break;
      }
    }
    for (size_t k = 0; k < in->extra_args_len && confined; ++k) {
      int value = in->extra_args[k];
      if (value >= 0 && (size_t)value < value_count && address_values[value])
        confined = false;
    }
    for (size_t k = 0; k < in->phi_incoming_len && confined; ++k) {
      int value = in->phi_incoming[k].value;
      if (value >= 0 && (size_t)value < value_count && address_values[value])
        confined = false;
    }
  }
  free(address_values);
  return confined;
}

static bool interchange_affine_store_candidate(
    const nyr_func_t *f, const nyr_scev_info_t *info, const int *defs,
    const nyr_cfg_t *cfg, const bool *inner_blocks,
    const nyr_scev_loop_t *outer, const nyr_scev_loop_t *inner,
    bool *safe_stores, size_t *store_count) {
  if (!f || !info || !defs || !cfg || !inner_blocks || !outer || !inner ||
      !safe_stores || !store_count)
    return false;
  *store_count = 0;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!inner_blocks[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op != NYIR_STORE_I64)
        continue;
      if (in->imm != 0 ||
          (in->flags & (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 |
                        NYIR_INST_F_MEM_I32)) ||
          in->scalar_class != NYIR_SCALAR_I64_RAW ||
          nyr_effective_effects(in) !=
              (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP))
        return false;
      interchange_address_t address = {0};
      if (!interchange_address_from_root(f, info, defs, cfg, outer, inner,
                                         in->a, i, 0, &address) ||
          address.root < 0 || address.root >= f->next_value ||
          defs[address.root] < 0)
        return false;
      const nyr_inst_t *root = &f->data[(size_t)defs[address.root]];
      bool private_stack = root->op == NYIR_ALLOCA;
      bool address_proven =
          defs[in->a] >= 0 && (f->data[(size_t)defs[in->a]].flags &
                               NYIR_INST_F_IN_BOUNDS_ADDR) != 0;
      if (!address.offset.range.has_min || !address.offset.range.has_max ||
          (private_stack &&
           (root->imm < 8 || address.offset.range.min < 0 ||
            address.offset.range.max > root->imm - 8 ||
            !interchange_allocation_uses_confined(f, info, defs, cfg, outer,
                                                  inner, address.root))) ||
          (!private_stack && !address_proven) ||
          !interchange_store_is_injective(&address.offset, outer, inner))
        return false;
      /*
       * Per-store injectivity does not rule out a dependence between two
       * affine stores into the same allocation. Their iteration order can
       * reverse when the loops are exchanged. Different maps are safe only
       * when their complete byte ranges are disjoint; otherwise require the
       * same element map, whose instruction order is unchanged.
       */
      for (size_t previous = 0; previous < i; ++previous) {
        if (!safe_stores[previous])
          continue;
        interchange_address_t previous_address = {0};
        if (!interchange_address_from_root(f, info, defs, cfg, outer, inner,
                                           f->data[previous].a, previous, 0,
                                           &previous_address))
          return false;
        const nyr_inst_t *previous_root =
            &f->data[(size_t)defs[previous_address.root]];
        /*
         * Two external pointer values may alias even when their SSA ids do
         * not.  Without a no-alias proof, only permit stores rooted at the
         * exact same pointer value.  Private allocas remain distinct.
         */
        if (previous_address.root != address.root &&
            (root->op != NYIR_ALLOCA || previous_root->op != NYIR_ALLOCA))
          return false;
        if (previous_address.root == address.root &&
            !interchange_same_affine_store_map(&previous_address.offset,
                                               &address.offset) &&
            !interchange_store_ranges_disjoint(&previous_address.offset,
                                               &address.offset))
          return false;
      }
      safe_stores[i] = true;
      ++*store_count;
    }
  }
  return true;
}

static bool interchange_inner_defs_do_not_escape(const nyr_func_t *f,
                                                 const nyr_cfg_t *cfg,
                                                 const bool *inner_blocks) {
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *def = &f->data[i];
    if (def->dst < 0 || cfg->inst_block[i] >= cfg->block_count ||
        !inner_blocks[cfg->inst_block[i]])
      continue;
    for (size_t j = 0; j < f->len; ++j) {
      if (i == j || !interchange_inst_uses_value(&f->data[j], def->dst))
        continue;
      size_t user_block = cfg->inst_block[j];
      if (user_block >= cfg->block_count || !inner_blocks[user_block])
        return false;
    }
  }
  return true;
}

static bool interchange_iv_copies_do_not_escape(const nyr_func_t *f,
                                                const int *defs,
                                                const nyr_cfg_t *cfg,
                                                const bool *inner_blocks,
                                                const nyr_scev_loop_t *outer,
                                                const nyr_scev_loop_t *inner) {
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *copy = &f->data[i];
    if (copy->op != NYIR_COPY || copy->dst < 0)
      continue;
    int source = interchange_root_copy(f, defs, copy->a);
    if (source != outer->iv && source != inner->iv)
      continue;
    for (size_t j = 0; j < f->len; ++j) {
      if (i == j || !interchange_inst_uses_value(&f->data[j], copy->dst))
        continue;
      size_t user_block = cfg->inst_block[j];
      if (user_block >= cfg->block_count || !inner_blocks[user_block])
        return false;
    }
  }
  return true;
}

static bool interchange_inst_dominates(const nyr_cfg_t *cfg, size_t dominator,
                                       size_t use) {
  size_t dominator_block = cfg->inst_block[dominator];
  size_t use_block = cfg->inst_block[use];
  if (dominator_block == use_block)
    return dominator < use;
  return nyr_cfg_dominates(cfg, dominator_block, use_block);
}

/*
 * Permit a memory read only when it is a direct read from an 8-byte stack
 * allocation whose final initialization store dominates every loop read and
 * has no other pointer uses. Earlier direct stores are harmless because the
 * dominating store overwrites them on every path to a read. This excludes
 * escaped/derived aliases and proves both that the address is valid and that
 * the loaded value is invariant across the reordered loop nest.
 */
static bool interchange_stack_read_proven(const nyr_func_t *f,
                                          const nyr_cfg_t *cfg, const int *defs,
                                          const bool *outer_blocks,
                                          const bool *inner_blocks,
                                          size_t read_index) {
  const nyr_inst_t *read = &f->data[read_index];
  int address = read->a;
  if (address < 0 || address >= f->next_value)
    return false;
  int alloca_index = defs[address];
  if (alloca_index < 0 || (size_t)alloca_index >= f->len)
    return false;
  const nyr_inst_t *alloca = &f->data[alloca_index];
  if (alloca->op != NYIR_ALLOCA || alloca->imm < 8 ||
      alloca->scalar_class != NYIR_SCALAR_POINTER)
    return false;
  size_t alloca_block = cfg->inst_block[alloca_index];
  if (outer_blocks[alloca_block] || inner_blocks[alloca_block] ||
      !cfg->reachable[alloca_block])
    return false;

  size_t store_index = SIZE_MAX;
  size_t read_count = 0;
  bool found_read = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (!interchange_inst_uses_value(in, address))
      continue;
    if (in->op == NYIR_LOAD_I64 &&
        interchange_inst_uses_only_address(in, address) &&
        !(in->flags &
          (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 | NYIR_INST_F_MEM_I32)) &&
        !(in->effects & NYIR_EFFECT_VOLATILE) &&
        !(nyr_effective_effects(in) & NYIR_EFFECT_VOLATILE) &&
        nyr_effective_effects(in) ==
            (NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP)) {
      size_t block = cfg->inst_block[i];
      if ((!outer_blocks[block] && !inner_blocks[block]) ||
          !cfg->reachable[block])
        return false;
      ++read_count;
      found_read |= i == read_index;
      continue;
    }
    if (in->op == NYIR_STORE_I64 &&
        interchange_inst_uses_only_address(in, address) &&
        !(in->flags &
          (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 | NYIR_INST_F_MEM_I32)) &&
        in->imm == 0 &&
        nyr_effective_effects(in) ==
            (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP)) {
      size_t block = cfg->inst_block[i];
      if ((outer_blocks[block] || inner_blocks[block]) ||
          !cfg->reachable[block])
        return false;
      /*
       * Keep the last store in instruction order; the dominance checks below
       * establish that this is the value observed on every loop path.
       */
      store_index = i;
      continue;
    }
    /*
     * A copy, derived pointer, call argument, or other use is an escape.
     */
    return false;
  }
  if (!found_read || read_count == 0 || store_index == SIZE_MAX ||
      !interchange_inst_dominates(cfg, (size_t)alloca_index, store_index))
    return false;

  size_t store_block = cfg->inst_block[store_index];
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_LOAD_I64 || in->a != address)
      continue;
    size_t block = cfg->inst_block[i];
    if ((!outer_blocks[block] && !inner_blocks[block]) ||
        !cfg->reachable[block] ||
        (store_block == block ? store_index >= i
                              : !nyr_cfg_dominates(cfg, store_block, block)))
      return false;
  }
  return true;
}

static bool
interchange_stack_read_is_invariant(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                    const int *defs, const bool *outer_blocks,
                                    const bool *inner_blocks,
                                    uint8_t *read_state, size_t read_index) {
  int address = f->data[read_index].a;
  if (address < 0 || address >= f->next_value)
    return false;
  if (read_state[address] != 0)
    return read_state[address] == 1;
  bool proven = interchange_stack_read_proven(f, cfg, defs, outer_blocks,
                                              inner_blocks, read_index);
  read_state[address] = proven ? 1 : 2;
  return proven;
}

/*
 * Interchange reorders the iteration schedule. Pure bodies and proven
 * invariant stack reads are safe; private, in-bounds, injective affine stores
 * are safe when cross-store mappings cannot change the final write order.
 * Other memory accesses, local writes, calls, traps, volatile operations, and
 * unknown effects reject the candidate. Also reject any loop-carried PHI
 * beyond the two induction variables (coupled recurrences reorder under swap).
 */
static bool bodies_stateless(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             const int *defs, const bool *outer_blocks,
                             const bool *inner_blocks, uint8_t *read_state,
                             int outer_iv, int inner_iv,
                             const bool *safe_stores) {
  const nyr_effect_t reorder_barriers =
      NYIR_EFFECT_CALL | NYIR_EFFECT_WRITE_LOCAL | NYIR_EFFECT_WRITE_MEMORY |
      NYIR_EFFECT_MAY_TRAP | NYIR_EFFECT_VOLATILE | NYIR_EFFECT_IO |
      NYIR_EFFECT_THREAD | NYIR_EFFECT_FFI | NYIR_EFFECT_ALLOCATION |
      NYIR_EFFECT_UNKNOWN_SIDE_EFFECT;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!outer_blocks[b] && !inner_blocks[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      nyr_effect_t effects = nyr_effective_effects(in);
      bool invariant_stack_read =
          in->op == NYIR_LOAD_I64 && (effects & NYIR_EFFECT_READ_MEMORY) &&
          interchange_stack_read_is_invariant(f, cfg, defs, outer_blocks,
                                              inner_blocks, read_state, i);
      nyr_effect_t forbidden = effects & reorder_barriers;
      if (safe_stores && safe_stores[i])
        forbidden &= ~(NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP);
      if (invariant_stack_read)
        forbidden &= ~NYIR_EFFECT_MAY_TRAP;
      if (((effects & NYIR_EFFECT_READ_MEMORY) && !invariant_stack_read) ||
          forbidden ||
          ((effects & NYIR_EFFECT_READ_LOCAL) &&
           (in->op != NYIR_LOAD_LOCAL || effects != NYIR_EFFECT_READ_LOCAL))) {
        if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
          ny_dbg_heuristic_event(
              "LOOP_INTERCHANGE",
              "reject body instruction=%zu op=%s effects=0x%x", i,
              nyr_op_name(in->op), effects);
        return false;
      }
      switch (in->op) {
      case NYIR_CALL:
      case NYIR_STORE_LOCAL:
      case NYIR_COPY_STRUCT:
      case NYIR_VEC4_STORE_F64:
      case NYIR_VEC8_STORE_F32:
      case NYIR_VEC4_STORE_I64:
        return false;
      case NYIR_STORE_I64:
        if (!safe_stores || !safe_stores[i])
          return false;
        break;
      case NYIR_PHI:
        if (in->dst != outer_iv && in->dst != inner_iv)
          return false;
        break;
      default:
        break;
      }
    }
  }
  return true;
}

static int interchange_swap_iv(const nyr_func_t *f, const int *defs, int value,
                               int outer_iv, int inner_iv) {
  int root = interchange_root_copy(f, defs, value);
  if (root == outer_iv)
    return inner_iv;
  if (root == inner_iv)
    return outer_iv;
  return value;
}

static void interchange_swap_body_ivs(nyr_func_t *f, const int *defs,
                                      const nyr_cfg_t *cfg,
                                      const bool *inner_blocks,
                                      const nyr_scev_loop_t *outer,
                                      const nyr_scev_loop_t *inner,
                                      size_t outer_cmp_index,
                                      size_t inner_cmp_index) {
  for (size_t i = 0; i < f->len; ++i) {
    if (i == outer_cmp_index || i == inner_cmp_index ||
        (f->data[i].dst >= 0 && (f->data[i].dst == outer->next_value ||
                                 f->data[i].dst == inner->next_value)))
      continue;
    size_t block = cfg->inst_block[i];
    if (block >= cfg->block_count || !inner_blocks[block])
      continue;
    nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL || in->op == NYIR_PHI || in->op == NYIR_BR ||
        in->op == NYIR_RET)
      continue;
    in->a = interchange_swap_iv(f, defs, in->a, outer->iv, inner->iv);
    in->b = interchange_swap_iv(f, defs, in->b, outer->iv, inner->iv);
    in->c = interchange_swap_iv(f, defs, in->c, outer->iv, inner->iv);
    in->d = interchange_swap_iv(f, defs, in->d, outer->iv, inner->iv);
    in->e = interchange_swap_iv(f, defs, in->e, outer->iv, inner->iv);
    in->f = interchange_swap_iv(f, defs, in->f, outer->iv, inner->iv);
    for (size_t k = 0; k < in->extra_args_len; ++k)
      in->extra_args[k] =
          interchange_swap_iv(f, defs, in->extra_args[k], outer->iv, inner->iv);
  }
}

static bool interchange_matmul_enabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *e = getenv("NYTRIX_NO_INTERCHANGE_MATMUL");
    disabled = (e && e[0] && e[0] != '0') ? 1 : 0;
  }
  return !disabled;
}

/*
 * Strip COPY chains to a freshly allocated non-escaping tbuf/alloca root.
 */
static int interchange_fresh_alloc_root(const nyr_func_t *f, const int *defs,
                                        int v, bool *is_tbuf_out) {
  v = interchange_root_copy(f, defs, v);
  for (unsigned steps = 0; steps < 16 && v >= 0 && v < f->next_value; ++steps) {
    if (defs[v] < 0)
      return -1;
    const nyr_inst_t *in = &f->data[(size_t)defs[v]];
    if (in->op == NYIR_COPY) {
      v = in->a;
      continue;
    }
    if (in->op == NYIR_ADD_I64 && in->a >= 0 && in->b >= 0) {
      /*
       * Follow whichever side is pointer-class or comes from an allocation.
       */
      int ra = interchange_fresh_alloc_root(f, defs, in->a, is_tbuf_out);
      if (ra >= 0)
        return ra;
      return interchange_fresh_alloc_root(f, defs, in->b, is_tbuf_out);
    }
    if (in->op == NYIR_ALLOCA) {
      if (is_tbuf_out)
        *is_tbuf_out = false;
      return v;
    }
    if ((in->op == NYIR_CALL && in->symbol &&
         strcmp(in->symbol, "rt_tbuf_new_typed_raw") == 0) ||
        nyr_is_hosted_fresh_alloc_call(f, in)) {
      if (is_tbuf_out)
        *is_tbuf_out = (in->symbol &&
                        strcmp(in->symbol, "rt_tbuf_new_typed_raw") == 0);
      return v;
    }
    return -1;
  }
  return -1;
}

/*
 * Verify a fresh root never escapes via calls, PHIs, stores, or non-ptr ops.
 */
static bool interchange_fresh_root_non_escaping(const nyr_func_t *f,
                                                const int *defs,
                                                const nyr_cfg_t *cfg,
                                                const bool *outer_blocks,
                                                int root) {
  if (!f || !defs || root < 0 || root >= f->next_value)
    return false;
  size_t nv = (size_t)f->next_value;
  uint8_t *ptr = calloc(nv, 1);
  if (!ptr)
    return false;
  ptr[root] = 1;
  for (unsigned pass = 0; pass < 12; ++pass) {
    bool changed = false;
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->dst < 0 || (size_t)in->dst >= nv)
        continue;
      bool derived = false;
      if (in->op == NYIR_COPY && in->a >= 0 && (size_t)in->a < nv &&
          ptr[in->a]) {
        derived = true;
      } else if (in->op == NYIR_ADD_I64 && in->a >= 0 && in->b >= 0 &&
                 (size_t)in->a < nv && (size_t)in->b < nv) {
        if (ptr[in->a] && ptr[in->b]) {
          free(ptr);
          return false;
        }
        derived = ptr[in->a] || ptr[in->b];
      }
      if (derived && !ptr[in->dst]) {
        ptr[in->dst] = 1;
        changed = true;
      }
    }
    if (!changed)
      break;
    if (pass == 11) {
      free(ptr);
      return false;
    }
  }
  bool ok = true;
  for (size_t i = 0; i < f->len && ok; ++i) {
    const nyr_inst_t *in = &f->data[i];
    int slots[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    if (in->op == NYIR_PHI) {
      if (in->dst >= 0 && (size_t)in->dst < nv && ptr[in->dst])
        ok = false;
      for (size_t k = 0; k < in->phi_incoming_len && ok; ++k) {
        int val = in->phi_incoming[k].value;
        if (val >= 0 && (size_t)val < nv && ptr[val])
          ok = false;
      }
      continue;
    }
    for (size_t k = 0; k < in->extra_args_len && ok; ++k) {
      int val = in->extra_args[k];
      if (val >= 0 && (size_t)val < nv && ptr[val])
        ok = false;
    }
    for (size_t k = 0; k < 6 && ok; ++k) {
      int v = slots[k];
      if (v < 0 || (size_t)v >= nv || !ptr[v])
        continue;
      if (in->op == NYIR_COPY && k == 0)
        continue;
      if (in->op == NYIR_ADD_I64 && (k == 0 || k == 1))
        continue;
      if ((in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) && k == 0)
        continue;
      if (in->op == NYIR_BOUNDS_CHECK && k == 0)
        continue;
      if (in->op == NYIR_CALL && in->symbol &&
          strcmp(in->symbol, "rt_memset") == 0 && k == 0)
        continue;
      if (!f->no_builtin && in->op == NYIR_CALL && in->symbol && k == 0 &&
          (strcmp(in->symbol, "free") == 0 ||
           strcmp(in->symbol, "memset") == 0) &&
          cfg && outer_blocks && i < f->len &&
          cfg->inst_block[i] < cfg->block_count &&
          !outer_blocks[cfg->inst_block[i]])
        continue;
      ok = false;
    }
  }
  free(ptr);
  return ok;
}

/*
 * Compute affine byte coefficients of (outer_iv, inner_iv) in an expression.
 */
static bool interchange_iv_linear_coeffs(const nyr_func_t *f, const int *defs,
                                         const nyr_cfg_t *cfg,
                                         const bool *outer_blocks, int val,
                                         int outer_iv, int inner_iv,
                                         unsigned depth, int64_t *c_outer,
                                         int64_t *c_inner) {
  if (depth > 24 || val < 0 || val >= f->next_value)
    return false;
  if (val == outer_iv) {
    *c_outer = 1;
    *c_inner = 0;
    return true;
  }
  if (val == inner_iv) {
    *c_outer = 0;
    *c_inner = 1;
    return true;
  }
  int di = defs[val];
  if (di < 0 || (size_t)di >= f->len) {
    *c_outer = 0;
    *c_inner = 0;
    return true;
  }
  size_t blk = cfg->inst_block[(size_t)di];
  if (blk >= cfg->block_count || !outer_blocks[blk]) {
    *c_outer = 0;
    *c_inner = 0;
    return true;
  }
  const nyr_inst_t *in = &f->data[(size_t)di];
  if (in->op == NYIR_CONST_I64) {
    *c_outer = 0;
    *c_inner = 0;
    return true;
  }
  if (in->op == NYIR_COPY)
    return interchange_iv_linear_coeffs(f, defs, cfg, outer_blocks, in->a,
                                        outer_iv, inner_iv, depth + 1, c_outer,
                                        c_inner);
  if (in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64) {
    int64_t ao = 0, ai = 0, bo = 0, bi = 0;
    if (!interchange_iv_linear_coeffs(f, defs, cfg, outer_blocks, in->a,
                                      outer_iv, inner_iv, depth + 1, &ao, &ai) ||
        !interchange_iv_linear_coeffs(f, defs, cfg, outer_blocks, in->b,
                                      outer_iv, inner_iv, depth + 1, &bo, &bi))
      return false;
    int64_t s = in->op == NYIR_ADD_I64 ? 1 : -1;
    ny_i128 co = (ny_i128)ao + s * (ny_i128)bo;
    ny_i128 ci = (ny_i128)ai + s * (ny_i128)bi;
    if (co < INT64_MIN || co > INT64_MAX || ci < INT64_MIN || ci > INT64_MAX)
      return false;
    *c_outer = (int64_t)co;
    *c_inner = (int64_t)ci;
    return true;
  }
  if (in->op == NYIR_SHL_I64) {
    int64_t sh = 0, ao = 0, ai = 0;
    if (!const_i64_val(f, defs, in->b, &sh) || sh < 0 || sh > 30 ||
        !interchange_iv_linear_coeffs(f, defs, cfg, outer_blocks, in->a,
                                      outer_iv, inner_iv, depth + 1, &ao, &ai))
      return false;
    int64_t mult = INT64_C(1) << (unsigned)sh;
    ny_i128 co = (ny_i128)ao * mult;
    ny_i128 ci = (ny_i128)ai * mult;
    if (co < INT64_MIN || co > INT64_MAX || ci < INT64_MIN || ci > INT64_MAX)
      return false;
    *c_outer = (int64_t)co;
    *c_inner = (int64_t)ci;
    return true;
  }
  if (in->op == NYIR_MUL_I64) {
    int64_t c = 0, vo = 0, vi = 0;
    int var_op = -1;
    if (const_i64_val(f, defs, in->b, &c))
      var_op = in->a;
    else if (const_i64_val(f, defs, in->a, &c))
      var_op = in->b;
    else
      return false;
    if (!interchange_iv_linear_coeffs(f, defs, cfg, outer_blocks, var_op,
                                      outer_iv, inner_iv, depth + 1, &vo, &vi))
      return false;
    ny_i128 co = (ny_i128)vo * c;
    ny_i128 ci = (ny_i128)vi * c;
    if (co < INT64_MIN || co > INT64_MAX || ci < INT64_MIN || ci > INT64_MAX)
      return false;
    *c_outer = (int64_t)co;
    *c_inner = (int64_t)ci;
    return true;
  }
  return false;
}

static bool interchange_addr_root_coeffs(const nyr_func_t *f, const int *defs,
                                         const nyr_cfg_t *cfg,
                                         const bool *outer_blocks, int addr_val,
                                         int outer_iv, int inner_iv,
                                         int *root_out, int64_t *c_outer,
                                         int64_t *c_inner) {
  int r = interchange_fresh_alloc_root(f, defs, addr_val, NULL);
  if (r < 0)
    return false;
  int64_t co = 0, ci = 0;
  int cur = addr_val;
  for (unsigned steps = 0; steps < 16; ++steps) {
    cur = interchange_root_copy(f, defs, cur);
    if (cur == r) {
      *root_out = r;
      *c_outer = co;
      *c_inner = ci;
      return true;
    }
    if (cur < 0 || cur >= f->next_value || defs[cur] < 0)
      return false;
    const nyr_inst_t *in = &f->data[(size_t)defs[cur]];
    if (in->op != NYIR_ADD_I64 || in->a < 0 || in->b < 0)
      return false;
    int ptr_side = -1, off_side = -1;
    if (interchange_fresh_alloc_root(f, defs, in->a, NULL) == r) {
      ptr_side = in->a;
      off_side = in->b;
    } else if (interchange_fresh_alloc_root(f, defs, in->b, NULL) == r) {
      ptr_side = in->b;
      off_side = in->a;
    } else {
      return false;
    }
    int64_t oo = 0, oi = 0;
    if (!interchange_iv_linear_coeffs(f, defs, cfg, outer_blocks, off_side,
                                      outer_iv, inner_iv, 0, &oo, &oi))
      return false;
    ny_i128 so = (ny_i128)co + oo;
    ny_i128 si = (ny_i128)ci + oi;
    if (so < INT64_MIN || so > INT64_MAX || si < INT64_MIN || si > INT64_MAX)
      return false;
    co = (int64_t)so;
    ci = (int64_t)si;
    cur = ptr_side;
  }
  return false;
}

static size_t interchange_count_uses(const nyr_func_t *f, int v) {
  size_t cnt = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_NOP)
      continue;
    int s[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (int k = 0; k < 6; ++k)
      cnt += s[k] == v;
    for (size_t k = 0; k < in->extra_args_len; ++k)
      cnt += in->extra_args[k] == v;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      cnt += in->phi_incoming[k].value == v;
  }
  return cnt;
}

/*
 * Collect pure backward slice inside `outer_blocks` computing `root_val`.
 */
static bool interchange_collect_addr_slice(const nyr_func_t *f, const int *defs,
                                           const nyr_cfg_t *cfg,
                                           const bool *outer_blocks,
                                           int outer_iv, int root_val,
                                           size_t *slice_out,
                                           size_t *slice_len,
                                           size_t slice_cap) {
  bool *visited = calloc(f->next_value > 0 ? (size_t)f->next_value : 1, 1);
  if (!visited)
    return false;
  int stack[128];
  size_t sp = 0;
  if (root_val >= 0 && root_val < f->next_value) {
    visited[root_val] = true;
    stack[sp++] = root_val;
  }
  bool ok = true;
  *slice_len = 0;
  while (sp > 0 && ok) {
    int v = stack[--sp];
    if (v == outer_iv)
      continue;
    int di = defs[v];
    if (di < 0 || (size_t)di >= f->len)
      continue;
    size_t blk = cfg->inst_block[(size_t)di];
    if (blk >= cfg->block_count || !outer_blocks[blk])
      continue;
    const nyr_inst_t *in = &f->data[(size_t)di];
    if (in->op != NYIR_CONST_I64 && in->op != NYIR_COPY &&
        in->op != NYIR_ADD_I64 && in->op != NYIR_SUB_I64 &&
        in->op != NYIR_SHL_I64 && in->op != NYIR_MUL_I64) {
      ok = false;
      break;
    }
    if (*slice_len >= slice_cap) {
      ok = false;
      break;
    }
    slice_out[(*slice_len)++] = (size_t)di;
    int ops[2] = {in->a, in->b};
    for (int k = 0; k < 2; ++k) {
      int opv = ops[k];
      if (opv >= 0 && opv < f->next_value && !visited[opv]) {
        if (sp >= sizeof(stack) / sizeof(stack[0])) {
          ok = false;
          break;
        }
        visited[opv] = true;
        stack[sp++] = opv;
      }
    }
  }
  free(visited);
  if (!ok)
    return false;
  for (size_t i = 1; i < *slice_len; ++i) {
    size_t k = slice_out[i];
    size_t j = i;
    while (j > 0 && slice_out[j - 1] > k) {
      slice_out[j] = slice_out[j - 1];
      --j;
    }
    slice_out[j] = k;
  }
  return true;
}

/*
 * Clone `slice` replacing `outer_iv` with `new_iv`, appending into `out_insts`.
 */
static bool interchange_clone_slice(nyr_func_t *cand, const nyr_func_t *orig,
                                    const size_t *slice, size_t slice_len,
                                    int outer_iv, int new_iv, int orig_addr,
                                    nyr_inst_t *out_insts, size_t *out_len,
                                    size_t out_cap, int *new_addr_out) {
  int *vmap = malloc((size_t)orig->next_value * sizeof(*vmap));
  if (!vmap)
    return false;
  for (int v = 0; v < orig->next_value; ++v)
    vmap[v] = v;
  vmap[outer_iv] = new_iv;
  for (size_t s = 0; s < slice_len; ++s) {
    if (*out_len >= out_cap) {
      free(vmap);
      return false;
    }
    nyr_inst_t copy = orig->data[slice[s]];
    if (copy.a >= 0 && copy.a < orig->next_value)
      copy.a = vmap[copy.a];
    if (copy.b >= 0 && copy.b < orig->next_value)
      copy.b = vmap[copy.b];
    if (copy.c >= 0 && copy.c < orig->next_value)
      copy.c = vmap[copy.c];
    if (copy.dst >= 0 && copy.dst < orig->next_value) {
      int nv = cand->next_value++;
      vmap[copy.dst] = nv;
      copy.dst = nv;
    }
    copy.range = (nyr_range_t){0};
    copy.extra_args = NULL;
    copy.extra_args_len = 0;
    copy.phi_incoming = NULL;
    copy.phi_incoming_len = 0;
    out_insts[(*out_len)++] = copy;
  }
  *new_addr_out =
      (orig_addr >= 0 && orig_addr < orig->next_value) ? vmap[orig_addr] : -1;
  free(vmap);
  return *new_addr_out >= 0;
}

typedef struct {
  size_t at;
  const nyr_inst_t *insts;
  size_t count;
} interchange_insert_group_t;

static bool interchange_apply_inserts(nyr_func_t *f,
                                      interchange_insert_group_t *groups,
                                      size_t ngroups) {
  size_t total = 0;
  for (size_t g = 0; g < ngroups; ++g)
    total += groups[g].count;
  if (!total || !nir_ensure_inst_space(f, total))
    return false;
  /*
   * Sort descending by insertion index to keep earlier indices intact.
   */
  for (size_t i = 1; i < ngroups; ++i) {
    interchange_insert_group_t key = groups[i];
    size_t j = i;
    while (j > 0 && groups[j - 1].at < key.at) {
      groups[j] = groups[j - 1];
      --j;
    }
    groups[j] = key;
  }
  for (size_t g = 0; g < ngroups; ++g) {
    size_t at = groups[g].at;
    size_t cnt = groups[g].count;
    memmove(&f->data[at + cnt], &f->data[at], (f->len - at) * sizeof(*f->data));
    memcpy(&f->data[at], groups[g].insts, cnt * sizeof(*f->data));
    f->len += cnt;
  }
  return true;
}

static size_t interchange_single_pred_through_tramp(const nyr_func_t *f,
                                                    const nyr_cfg_t *cfg,
                                                    size_t block,
                                                    size_t *tramp_out) {
  if (tramp_out)
    *tramp_out = SIZE_MAX;
  if (block >= cfg->block_count)
    return SIZE_MAX;
  if (cfg->pred_offsets[block + 1] - cfg->pred_offsets[block] != 1)
    return SIZE_MAX;
  size_t pred = cfg->pred_blocks[cfg->pred_offsets[block]];
  if (pred < cfg->block_count &&
      cfg->pred_offsets[pred + 1] - cfg->pred_offsets[pred] == 1 &&
      cfg->succ_offsets[pred + 1] - cfg->succ_offsets[pred] == 1 &&
      cfg->succ_blocks[cfg->succ_offsets[pred]] == block) {
    bool pure_br = true;
    for (size_t i = cfg->block_start[pred]; i < cfg->block_end[pred]; ++i) {
      nyr_op_t op = f->data[i].op;
      if (op != NYIR_LABEL && op != NYIR_NOP && op != NYIR_BR) {
        pure_br = false;
        break;
      }
    }
    if (pure_br) {
      if (tramp_out)
        *tramp_out = pred;
      pred = cfg->pred_blocks[cfg->pred_offsets[pred]];
    }
  }
  return pred;
}

/*
 * Support reduction-to-accumulation loop interchange for `outer(j) -> inner(k)`:
 *
 *   for j in 0..N:
 *     sum = 0
 *     for k in 0..M: sum += f(k, j)
 *     c[i, j] = sum
 *
 * Rewrites on a verified clone to:
 *
 *   for z in 0..N: c[i, z] = 0
 *   for k in 0..M:
 *     for j in 0..N:
 *       c[i, j] += f(k, j)
 *
 * when `c` is a non-escaping allocation distinct from all loads in `inner` and
 * swapping eliminates non-unit inner stride (> 8 bytes) in favor of outer
 * unit-stride / invariant accesses (e.g., `matmul-int` i-j-k -> i-k-j).
 */
static bool interchange_try_reduction_nest(
    nyr_func_t *f, const nyr_cfg_t *cfg,
    const int *defs, const bool *outer_blocks, const bool *inner_blocks,
    const nyr_scev_loop_t *outer, const nyr_scev_loop_t *inner) {
#define RED_REJECT(why)                                                        \
  do {                                                                         \
    if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))                                   \
      ny_dbg_heuristic_event("LOOP_INTERCHANGE",                               \
                             "reduction reject (oh=%zu ih=%zu): %s",           \
                             outer->header_block, inner->header_block, why);   \
    return false;                                                              \
  } while (0)
  if (!interchange_matmul_enabled() || !outer || !inner)
    return false;
  if (!outer->trip_count_known || !inner->trip_count_known ||
      outer->trip_count == 0 || inner->trip_count == 0 ||
      !outer->init_is_const || !inner->init_is_const ||
      outer->init != inner->init || outer->step != inner->step ||
      outer->predicate != inner->predicate || !outer->limit_is_const ||
      !inner->limit_is_const || outer->step <= 0)
    RED_REJECT("bounds");
  if (outer->preheader_block >= cfg->block_count ||
      inner->preheader_block >= cfg->block_count ||
      outer->latch_block >= cfg->block_count ||
      outer->header_block >= cfg->block_count ||
      inner->header_block >= cfg->block_count ||
      outer->preheader_block >= outer->header_block)
    RED_REJECT("blocks");
  size_t pre_tramp = SIZE_MAX, exit_tramp = SIZE_MAX;
  if (interchange_single_pred_through_tramp(f, cfg, inner->preheader_block,
                                            &pre_tramp) != outer->header_block)
    RED_REJECT("inner-pre-pred");
  if (interchange_single_pred_through_tramp(f, cfg, outer->latch_block,
                                            &exit_tramp) != inner->header_block)
    RED_REJECT("outer-latch-pred");
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!outer_blocks[b] || inner_blocks[b])
      continue;
    if (b != outer->header_block && b != inner->preheader_block &&
        b != outer->latch_block && b != pre_tramp && b != exit_tramp)
      RED_REJECT("outer-extra-block");
  }

  /*
   * Verify outer header has only outer->iv PHI and inner preheader is pure.
   */
  nyr_inst_t *outer_cmp = loop_cmp(f, cfg, defs, outer);
  nyr_inst_t *inner_cmp = loop_cmp(f, cfg, defs, inner);
  if (!outer_cmp || !inner_cmp)
    RED_REJECT("no-cmp");
  size_t outer_cmp_idx = (size_t)(outer_cmp - f->data);
  size_t inner_cmp_idx = (size_t)(inner_cmp - f->data);
  for (size_t i = cfg->block_start[outer->header_block];
       i < cfg->block_end[outer->header_block]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_PHI && in->dst != outer->iv)
      RED_REJECT("outer-hdr-phi");
    if (in->op != NYIR_LABEL && in->op != NYIR_NOP && in->op != NYIR_PHI &&
        in->op != NYIR_BR_IF && in->op != NYIR_BR &&
        (size_t)i != outer_cmp_idx &&
        !(in->op == NYIR_CONST_I64 &&
          interchange_root_copy(f, defs, outer_cmp->b) == in->dst))
      RED_REJECT("outer-hdr-op");
  }
  for (size_t i = cfg->block_start[inner->preheader_block];
       i < cfg->block_end[inner->preheader_block]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_LABEL && in->op != NYIR_NOP &&
        in->op != NYIR_CONST_I64 && in->op != NYIR_COPY && in->op != NYIR_BR)
      RED_REJECT("inner-pre-op");
  }

  /*
   * Inner header must contain only inner->iv and one zero-init ADD reduction.
   */
  size_t red_phi_idx = SIZE_MAX;
  int red_phi_dst = -1, red_next_val = -1;
  int64_t inner_latch_lbl = cfg->block_label[inner->latch_block];
  int64_t inner_pre_lbl = cfg->block_label[inner->preheader_block];
  for (size_t i = cfg->block_start[inner->header_block];
       i < cfg->block_end[inner->header_block]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_PHI)
      continue;
    if (in->dst == inner->iv)
      continue;
    if (red_phi_idx != SIZE_MAX || in->phi_incoming_len != 2 ||
        !in->phi_incoming || in->scalar_class == NYIR_SCALAR_F64 ||
        in->scalar_class == NYIR_SCALAR_F32)
      RED_REJECT("red-phi-shape");
    int init_v = -1, next_v = -1;
    for (size_t k = 0; k < 2; ++k) {
      if (in->phi_incoming[k].predecessor_label == inner_pre_lbl)
        init_v = in->phi_incoming[k].value;
      else if (in->phi_incoming[k].predecessor_label == inner_latch_lbl)
        next_v = in->phi_incoming[k].value;
    }
    int64_t init_c = -1;
    if (!const_i64_val(f, defs, init_v, &init_c) || init_c != 0 ||
        next_v < 0 || next_v >= f->next_value || defs[next_v] < 0)
      RED_REJECT("red-phi-init");
    red_phi_idx = i;
    red_phi_dst = in->dst;
    red_next_val = next_v;
  }
  if (red_phi_idx == SIZE_MAX || red_next_val < 0)
    RED_REJECT("no-red-phi");
  size_t acc_inst_idx = (size_t)defs[red_next_val];
  if (acc_inst_idx >= f->len ||
      cfg->inst_block[acc_inst_idx] >= cfg->block_count ||
      !inner_blocks[cfg->inst_block[acc_inst_idx]])
    RED_REJECT("acc-loc");
  const nyr_inst_t *acc_inst = &f->data[acc_inst_idx];
  if (acc_inst->op != NYIR_ADD_I64 || acc_inst->extra_args_len ||
      interchange_count_uses(f, acc_inst->dst) != 1 ||
      interchange_count_uses(f, red_phi_dst) != 2)
    RED_REJECT("acc-shape");
  int term_val = -1;
  if (interchange_root_copy(f, defs, acc_inst->a) == red_phi_dst)
    term_val = acc_inst->b;
  else if (interchange_root_copy(f, defs, acc_inst->b) == red_phi_dst)
    term_val = acc_inst->a;
  else
    RED_REJECT("acc-opnd");
  if (interchange_root_copy(f, defs, term_val) == red_phi_dst)
    RED_REJECT("acc-self");

  /*
   * Outer latch (inner exit) must contain only ONE reduction store + IV step.
   */
  size_t st_c_idx = SIZE_MAX;
  for (size_t i = cfg->block_start[outer->latch_block];
       i < cfg->block_end[outer->latch_block]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_STORE_I64) {
      if (st_c_idx != SIZE_MAX || in->imm != 0 ||
          (in->flags & (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 |
                        NYIR_INST_F_MEM_I32 | NYIR_INST_F_MEM_VOLATILE |
                        NYIR_INST_F_MEM_SEG_FS | NYIR_INST_F_MEM_SEG_GS)) ||
          !(in->scalar_class == NYIR_SCALAR_I64_RAW ||
            (f->untagged_values && in->scalar_class == NYIR_SCALAR_UNKNOWN)) ||
          interchange_root_copy(f, defs, in->c) != red_phi_dst)
        RED_REJECT("st-c-shape");
      st_c_idx = i;
    } else if (in->op != NYIR_LABEL && in->op != NYIR_NOP &&
               in->op != NYIR_BR && in->op != NYIR_CONST_I64 &&
               in->op != NYIR_COPY && in->op != NYIR_ADD_I64 &&
               in->op != NYIR_SUB_I64 && in->op != NYIR_SHL_I64 &&
               in->op != NYIR_MUL_I64) {
      RED_REJECT("latch-op");
    }
  }
  if (st_c_idx == SIZE_MAX)
    RED_REJECT("no-st-c");

  int c_addr_val = f->data[st_c_idx].a;
  int c_root = -1;
  int64_t c_so = 0, c_si = 0;
  if (!interchange_addr_root_coeffs(f, defs, cfg, outer_blocks, c_addr_val,
                                    outer->iv, inner->iv, &c_root, &c_so,
                                    &c_si) ||
      c_so == 0 || c_si != 0 ||
      !interchange_fresh_root_non_escaping(f, defs, cfg, outer_blocks, c_root))
    RED_REJECT("c-root");

  /*
   * Check inner body effects, non-escaping defs, and stride profitability.
   */
  size_t before_unit = 0, after_unit = 0, before_large = 0, after_large = 0;
  size_t inv_ld_idx = SIZE_MAX;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!inner_blocks[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_STORE_I64 || in->op == NYIR_STORE_LOCAL ||
          in->op == NYIR_CALL || in->op == NYIR_COPY_STRUCT ||
          in->op == NYIR_VEC4_STORE_F64 || in->op == NYIR_VEC8_STORE_F32 ||
          in->op == NYIR_VEC4_STORE_I64)
        RED_REJECT("inner-store-call");
      if (in->op == NYIR_PHI && in->dst != inner->iv && in->dst != red_phi_dst)
        RED_REJECT("inner-extra-phi");
      if (in->op == NYIR_LOAD_I64) {
        if (in->imm != 0 ||
            (in->flags & (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 |
                          NYIR_INST_F_MEM_I32 | NYIR_INST_F_MEM_VOLATILE |
                          NYIR_INST_F_MEM_SEG_FS | NYIR_INST_F_MEM_SEG_GS)) ||
            !(in->scalar_class == NYIR_SCALAR_I64_RAW ||
              (f->untagged_values && in->scalar_class == NYIR_SCALAR_UNKNOWN)))
          RED_REJECT("inner-ld-shape");
        int ld_root = -1;
        int64_t l_so = 0, l_si = 0;
        if (!interchange_addr_root_coeffs(f, defs, cfg, outer_blocks, in->a,
                                          outer->iv, inner->iv, &ld_root,
                                          &l_so, &l_si) ||
            ld_root == c_root ||
            !interchange_fresh_root_non_escaping(f, defs, cfg, outer_blocks,
                                                 ld_root))
          RED_REJECT("ld-root");
        if (l_so == 0 && inv_ld_idx == SIZE_MAX && b == inner->latch_block)
          inv_ld_idx = i;
        int64_t cur_s = l_si * inner->step;
        int64_t new_s = l_so * outer->step;
        if (cur_s < 0)
          cur_s = -cur_s;
        if (new_s < 0)
          new_s = -new_s;
        if (cur_s == 8)
          ++before_unit;
        else if (cur_s > 8)
          ++before_large;
        if (new_s == 8)
          ++after_unit;
        else if (new_s > 8)
          ++after_large;
      } else {
        nyr_effect_t eff = nyr_effective_effects(in);
        if (eff & (NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
                   NYIR_EFFECT_CALL | NYIR_EFFECT_WRITE_LOCAL |
                   NYIR_EFFECT_VOLATILE | NYIR_EFFECT_IO | NYIR_EFFECT_THREAD |
                   NYIR_EFFECT_FFI | NYIR_EFFECT_ALLOCATION |
                   NYIR_EFFECT_UNKNOWN_SIDE_EFFECT))
          RED_REJECT("inner-eff");
      }
      if (in->dst >= 0 && in->dst != red_phi_dst && i != acc_inst_idx) {
        for (size_t j = 0; j < f->len; ++j) {
          if (i == j || !interchange_inst_uses_value(&f->data[j], in->dst))
            continue;
          size_t ub = cfg->inst_block[j];
          if (ub >= cfg->block_count || !inner_blocks[ub])
            RED_REJECT("inner-def-escape");
        }
      }
    }
  }
  int64_t c_new_s = c_so * outer->step;
  if (c_new_s < 0)
    c_new_s = -c_new_s;
  if (c_new_s == 8)
    ++after_unit;
  else if (c_new_s > 8)
    ++after_large;

  /*
   * Swap only when elimination of large inner strides strictly pays off.
   */
  if (before_large == 0 || after_large > 0 || after_unit <= before_unit)
    RED_REJECT("stride-profit");
  if (!interchange_iv_copies_do_not_escape(f, defs, cfg, inner_blocks, outer,
                                           inner))
    RED_REJECT("iv-escape");

  /*
   * Collect the pure address slice for `c[i, j]` inside `outer_blocks`.
   */
  size_t c_slice[64];
  size_t c_slice_len = 0;
  if (!interchange_collect_addr_slice(f, defs, cfg, outer_blocks, outer->iv,
                                      c_addr_val, c_slice, &c_slice_len,
                                      sizeof(c_slice) / sizeof(c_slice[0])))
    RED_REJECT("c-slice");
#undef RED_REJECT

  nyr_func_t cand = {0};
  if (!nyr_ir_func_clone(f, &cand))
    return false;

  int64_t max_lbl = 0;
  for (size_t i = 0; i < cand.len; ++i)
    if (cand.data[i].op == NYIR_LABEL && cand.data[i].imm > max_lbl)
      max_lbl = cand.data[i].imm;
  int64_t z_hdr_lbl = max_lbl + 1;
  int64_t z_body_lbl = max_lbl + 2;
  int64_t z_done_lbl = max_lbl + 3;
  int64_t outer_pre_lbl = cfg->block_label[outer->preheader_block];
  int64_t outer_hdr_lbl = cfg->block_label[outer->header_block];

  /*
   * Build zero-init pre-loop blocks to insert right after outer preheader.
   */
  nyr_inst_t pre_buf[128];
  size_t pre_n = 0;
  size_t pre_end = cfg->block_end[outer->preheader_block];
  size_t pre_last = nyr_block_last_non_nop(f, cfg, outer->preheader_block);
  if (pre_last > cfg->block_start[outer->preheader_block] &&
      cand.data[pre_last - 1].op == NYIR_BR)
    nyr_inst_discard(&cand.data[pre_last - 1]);
  int z_init = cand.next_value++;
  int z_lim = cand.next_value++;
  int z_iv = cand.next_value++;
  int z_cmp = cand.next_value++;
  int z_zero = cand.next_value++;
  int z_step = cand.next_value++;
  int z_next = cand.next_value++;

  nyr_inst_t c_init = nyr_make_inst(NYIR_CONST_I64, z_init, -1, -1);
  c_init.imm = outer->init;
  c_init.scalar_class = NYIR_SCALAR_I64_RAW;
  pre_buf[pre_n++] = c_init;
  nyr_inst_t c_lim = nyr_make_inst(NYIR_CONST_I64, z_lim, -1, -1);
  c_lim.imm = outer->limit;
  c_lim.scalar_class = NYIR_SCALAR_I64_RAW;
  pre_buf[pre_n++] = c_lim;
  nyr_inst_t br_zh = nyr_make_inst(NYIR_BR, -1, -1, -1);
  br_zh.imm = z_hdr_lbl;
  pre_buf[pre_n++] = br_zh;
  nyr_inst_t lbl_zh = nyr_make_inst(NYIR_LABEL, -1, -1, -1);
  lbl_zh.imm = z_hdr_lbl;
  pre_buf[pre_n++] = lbl_zh;

  nyr_inst_t z_phi = nyr_make_inst(NYIR_PHI, z_iv, -1, -1);
  z_phi.scalar_class = NYIR_SCALAR_I64_RAW;
  z_phi.phi_incoming_len = 2;
  z_phi.phi_incoming = malloc(2 * sizeof(*z_phi.phi_incoming));
  if (!z_phi.phi_incoming) {
    nyr_ir_func_free(&cand);
    return false;
  }
  z_phi.phi_incoming[0].predecessor_label = outer_pre_lbl;
  z_phi.phi_incoming[0].value = z_init;
  z_phi.phi_incoming[1].predecessor_label = z_body_lbl;
  z_phi.phi_incoming[1].value = z_next;
  pre_buf[pre_n++] = z_phi;

  nyr_inst_t cmp_z = nyr_make_inst(NYIR_CMP_I64, z_cmp, z_iv, z_lim);
  cmp_z.cmp = outer->predicate;
  cmp_z.scalar_class = NYIR_SCALAR_I64_RAW;
  pre_buf[pre_n++] = cmp_z;
  nyr_inst_t br_zb = nyr_make_inst(NYIR_BR_IF, -1, z_cmp, -1);
  br_zb.imm = z_body_lbl;
  pre_buf[pre_n++] = br_zb;
  nyr_inst_t br_zd = nyr_make_inst(NYIR_BR, -1, -1, -1);
  br_zd.imm = z_done_lbl;
  pre_buf[pre_n++] = br_zd;

  nyr_inst_t lbl_zb = nyr_make_inst(NYIR_LABEL, -1, -1, -1);
  lbl_zb.imm = z_body_lbl;
  pre_buf[pre_n++] = lbl_zb;
  int z_addr = -1;
  if (!interchange_clone_slice(&cand, f, c_slice, c_slice_len, outer->iv, z_iv,
                               c_addr_val, pre_buf, &pre_n,
                               sizeof(pre_buf) / sizeof(pre_buf[0]) - 6,
                               &z_addr)) {
    free(z_phi.phi_incoming);
    nyr_ir_func_free(&cand);
    return false;
  }
  nyr_inst_t c_zero = nyr_make_inst(NYIR_CONST_I64, z_zero, -1, -1);
  c_zero.imm = 0;
  c_zero.scalar_class = NYIR_SCALAR_I64_RAW;
  pre_buf[pre_n++] = c_zero;
  nyr_inst_t st_z = nyr_make_inst(NYIR_STORE_I64, -1, z_addr, -1);
  st_z.c = z_zero;
  st_z.scalar_class = NYIR_SCALAR_I64_RAW;
  st_z.effects = nyr_inst_effects(&st_z);
  pre_buf[pre_n++] = st_z;
  nyr_inst_t c_step = nyr_make_inst(NYIR_CONST_I64, z_step, -1, -1);
  c_step.imm = outer->step;
  c_step.scalar_class = NYIR_SCALAR_I64_RAW;
  pre_buf[pre_n++] = c_step;
  nyr_inst_t add_zn = nyr_make_inst(NYIR_ADD_I64, z_next, z_iv, z_step);
  add_zn.scalar_class = NYIR_SCALAR_I64_RAW;
  pre_buf[pre_n++] = add_zn;
  nyr_inst_t br_back = nyr_make_inst(NYIR_BR, -1, -1, -1);
  br_back.imm = z_hdr_lbl;
  pre_buf[pre_n++] = br_back;

  nyr_inst_t lbl_zd = nyr_make_inst(NYIR_LABEL, -1, -1, -1);
  lbl_zd.imm = z_done_lbl;
  pre_buf[pre_n++] = lbl_zd;
  nyr_inst_t br_hdr = nyr_make_inst(NYIR_BR, -1, -1, -1);
  br_hdr.imm = outer_hdr_lbl;
  pre_buf[pre_n++] = br_hdr;

  /*
   * Build accumulation load+add+store replacement inside inner body (j loop).
   */
  nyr_inst_t acc_pre_buf[72];
  size_t acc_pre_n = 0;
  int j_addr = -1;
  if (!interchange_clone_slice(&cand, f, c_slice, c_slice_len, outer->iv,
                               inner->iv, c_addr_val, acc_pre_buf, &acc_pre_n,
                               sizeof(acc_pre_buf) / sizeof(acc_pre_buf[0]) - 2,
                               &j_addr)) {
    free(z_phi.phi_incoming);
    nyr_ir_func_free(&cand);
    return false;
  }
  int cur_c = cand.next_value++;
  nyr_inst_t ld_c = nyr_make_inst(NYIR_LOAD_I64, cur_c, j_addr, -1);
  ld_c.scalar_class = NYIR_SCALAR_I64_RAW;
  ld_c.effects = nyr_inst_effects(&ld_c);
  acc_pre_buf[acc_pre_n++] = ld_c;

  nyr_inst_t st_j = nyr_make_inst(NYIR_STORE_I64, -1, j_addr, -1);
  st_j.c = cand.data[acc_inst_idx].dst;
  st_j.scalar_class = NYIR_SCALAR_I64_RAW;
  st_j.effects = nyr_inst_effects(&st_j);

  /*
   * Swap IV uses inside inner loop body and rewrite accumulation + bounds.
   */
  interchange_swap_body_ivs(&cand, defs, cfg, inner_blocks, outer, inner,
                            outer_cmp_idx, inner_cmp_idx);
  nyr_inst_t *cand_acc = &cand.data[acc_inst_idx];
  if (interchange_root_copy(f, defs, f->data[acc_inst_idx].a) == red_phi_dst)
    cand_acc->a = cur_c;
  else
    cand_acc->b = cur_c;
  nyr_clear_derived_facts(cand_acc);

  /*
   * Update outer->iv preheader incoming label to z_done_lbl and swap limits.
   */
  for (size_t i = cfg->block_start[outer->header_block];
       i < cfg->block_end[outer->header_block]; ++i) {
    nyr_inst_t *in = &cand.data[i];
    if (in->op == NYIR_PHI && in->dst == outer->iv) {
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        if (in->phi_incoming[k].predecessor_label == outer_pre_lbl)
          in->phi_incoming[k].predecessor_label = z_done_lbl;
    }
  }

  nyr_inst_t o_lim_inst = {0}, i_lim_inst = {0};
  nyr_inst_t inv_buf[72];
  size_t inv_n = 0;
  interchange_insert_group_t groups[8];
  size_t ng = 0;
  groups[ng++] = (interchange_insert_group_t){pre_end, pre_buf, pre_n};
  groups[ng++] =
      (interchange_insert_group_t){acc_inst_idx, acc_pre_buf, acc_pre_n};
  groups[ng++] = (interchange_insert_group_t){acc_inst_idx + 1, &st_j, 1};

  if (inv_ld_idx != SIZE_MAX && inner->preheader_block < cfg->block_count &&
      outer_blocks[inner->preheader_block] &&
      !inner_blocks[inner->preheader_block] &&
      (outer->step > 0 ? outer->init < outer->limit
                       : outer->init > outer->limit)) {
    size_t inv_slice[64];
    size_t inv_slice_len = 0;
    int inv_addr = -1;
    if (interchange_collect_addr_slice(f, defs, cfg, inner_blocks, inner->iv,
                                       f->data[inv_ld_idx].a, inv_slice,
                                       &inv_slice_len, 64) &&
        interchange_clone_slice(&cand, f, inv_slice, inv_slice_len, inner->iv,
                                outer->iv, f->data[inv_ld_idx].a, inv_buf,
                                &inv_n, 70, &inv_addr)) {
      nyr_inst_t ld_inv = f->data[inv_ld_idx];
      ld_inv.a = inv_addr;
      nyr_clear_derived_facts(&ld_inv);
      inv_buf[inv_n++] = ld_inv;
      size_t inv_pos = cfg->block_end[inner->preheader_block];
      size_t ip_last = nyr_block_last_non_nop(f, cfg, inner->preheader_block);
      if (ip_last > cfg->block_start[inner->preheader_block] &&
          (f->data[ip_last - 1].op == NYIR_BR ||
           f->data[ip_last - 1].op == NYIR_BR_IF))
        inv_pos = ip_last - 1;
      groups[ng++] = (interchange_insert_group_t){inv_pos, inv_buf, inv_n};
      nyr_inst_discard(&cand.data[inv_ld_idx]);
    }
  }

  if (outer->limit != inner->limit) {
    int new_olim = cand.next_value++;
    int new_ilim = cand.next_value++;
    o_lim_inst = nyr_make_inst(NYIR_CONST_I64, new_olim, -1, -1);
    o_lim_inst.imm = inner->limit;
    o_lim_inst.scalar_class = NYIR_SCALAR_I64_RAW;
    i_lim_inst = nyr_make_inst(NYIR_CONST_I64, new_ilim, -1, -1);
    i_lim_inst.imm = outer->limit;
    i_lim_inst.scalar_class = NYIR_SCALAR_I64_RAW;
    cand.data[outer_cmp_idx].b = new_olim;
    cand.data[inner_cmp_idx].b = new_ilim;
    nyr_clear_derived_facts(&cand.data[outer_cmp_idx]);
    nyr_clear_derived_facts(&cand.data[inner_cmp_idx]);
    groups[ng++] = (interchange_insert_group_t){outer_cmp_idx, &o_lim_inst, 1};
    groups[ng++] = (interchange_insert_group_t){inner_cmp_idx, &i_lim_inst, 1};
  }

  nyr_inst_discard(&cand.data[red_phi_idx]);
  nyr_inst_discard(&cand.data[st_c_idx]);

  if (!interchange_apply_inserts(&cand, groups, ng)) {
    free(z_phi.phi_incoming);
    nyr_ir_func_free(&cand);
    return false;
  }
  /*
   * Note z_phi.phi_incoming ownership was copied into cand->data; do not free.
   */

  char err[256] = {0};
  if (!nyr_ir_verify(&cand, err, sizeof(err))) {
    if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
      ny_dbg_heuristic_event("LOOP_INTERCHANGE", "reduction verify failed: %s",
                             err);
    nyr_ir_func_free(&cand);
    return false;
  }
  nyr_func_replace(f, &cand);
  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event(
        "LOOP_INTERCHANGE",
        "accepted reduction-to-accumulation interchange "
        "before_unit=%zu after_unit=%zu before_large=%zu after_large=%zu",
        before_unit, after_unit, before_large, after_large);
  return true;
}

/*
 * Interchange requires equal starts/steps/predicates and invariant bounds,
 * rejects unsupported loop-carried state, and proves each memory access safe
 * under the changed iteration schedule. Multiple nonescaping, in-bounds,
 * injective affine stores are supported only when same-allocation stores use
 * the same affine map (or their allocations are distinct).
 */
bool nyr_loop_interchange(nyr_func_t *f) {
  if (!f)
    return true;
  nyr_scev_info_t info = {0};
  nyr_cfg_t cfg = {0};
  int *defs = nyr_build_defs(f);
  if (!defs || !nyr_cfg_build(f, &cfg) || !nyr_scev_analyze_with_cfg(f, &info, &cfg, defs, NULL)) {
    free(defs);
    nyr_scev_free(&info);
    nyr_cfg_free(&cfg);
    return false;
  }
  bool *outer_blocks = calloc(cfg.block_count, sizeof(*outer_blocks));
  bool *inner_blocks = calloc(cfg.block_count, sizeof(*inner_blocks));
  bool *safe_stores = calloc(f->len ? f->len : 1, sizeof(*safe_stores));
  bool has_memory_load = false;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_LOAD_I64 &&
        (nyr_effective_effects(&f->data[i]) & NYIR_EFFECT_READ_MEMORY)) {
      has_memory_load = true;
      break;
    }
  }
  size_t value_count = f->next_value > 0 ? (size_t)f->next_value : 1;
  uint8_t *read_state =
      has_memory_load ? calloc(value_count, sizeof(*read_state)) : NULL;
  if (!outer_blocks || !inner_blocks || !safe_stores ||
      (has_memory_load && !read_state)) {
    free(outer_blocks);
    free(inner_blocks);
    free(safe_stores);
    free(read_state);
    free(defs);
    nyr_scev_free(&info);
    nyr_cfg_free(&cfg);
    return false;
  }
  size_t pairs = 0;
  size_t rejected_nesting = 0, rejected_bounds = 0;
  size_t rejected_control_uses = 0, rejected_compare = 0;
  size_t rejected_constant = 0;
  size_t rejected_effects = 0;
  for (size_t oi = 0; oi < info.count; ++oi) {
    nyr_scev_loop_t *outer = &info.loops[oi];
    if (!nyr_cfg_natural_loop_blocks(&cfg, outer->latch_block,
                                     outer->header_block, outer_blocks,
                                     cfg.block_count))
      continue;
    for (size_t ii = 0; ii < info.count; ++ii) {
      nyr_scev_loop_t *inner = &info.loops[ii];
      if (outer == inner || !nyr_cfg_natural_loop_blocks(
                                &cfg, inner->latch_block, inner->header_block,
                                inner_blocks, cfg.block_count))
        continue;
      ++pairs;
      bool nested = inner->header_block != outer->header_block;
      for (size_t block = 0; block < cfg.block_count && nested; ++block)
        if (inner_blocks[block] && !outer_blocks[block])
          nested = false;
      if (!nested) {
        ++rejected_nesting;
        continue;
      }
      if (interchange_try_reduction_nest(f, &cfg, defs, outer_blocks,
                                         inner_blocks, outer, inner)) {
        free(outer_blocks);
        free(inner_blocks);
        free(safe_stores);
        free(read_state);
        free(defs);
        nyr_scev_free(&info);
        nyr_cfg_free(&cfg);
        return true;
      }
      if (!outer->trip_count_known || !inner->trip_count_known ||
          !outer->init_is_const || !inner->init_is_const ||
          outer->init != inner->init || outer->step != inner->step ||
          outer->predicate != inner->predicate || !outer->limit_is_const ||
          !inner->limit_is_const || outer->limit == inner->limit) {
        ++rejected_bounds;
        continue;
      }
      nyr_inst_t *outer_cmp = loop_cmp(f, &cfg, defs, outer);
      nyr_inst_t *inner_cmp = loop_cmp(f, &cfg, defs, inner);
      if (!outer_cmp || !inner_cmp) {
        ++rejected_compare;
        continue;
      }
      int outer_limit = interchange_root_copy(f, defs, outer_cmp->b);
      int inner_limit = interchange_root_copy(f, defs, inner_cmp->b);
      int outer_def = outer_limit >= 0 ? defs[outer_limit] : -1;
      int inner_def = inner_limit >= 0 ? defs[inner_limit] : -1;
      if (outer_def < 0 || inner_def < 0 ||
          f->data[outer_def].op != NYIR_CONST_I64 ||
          f->data[inner_def].op != NYIR_CONST_I64) {
        ++rejected_constant;
        continue;
      }
      memset(safe_stores, 0, f->len * sizeof(*safe_stores));
      size_t safe_store_count = 0;
      if (!interchange_affine_store_candidate(f, &info, defs, &cfg,
                                              inner_blocks, outer, inner,
                                              safe_stores, &safe_store_count) ||
          (safe_store_count != 0 &&
           (!interchange_inner_defs_do_not_escape(f, &cfg, inner_blocks) ||
            !interchange_iv_copies_do_not_escape(f, defs, &cfg, inner_blocks,
                                                 outer, inner)))) {
        ++rejected_effects;
        continue;
      }
      if (!iv_has_only_control_uses(f, defs, &cfg, inner_blocks, safe_stores,
                                    outer, inner)) {
        ++rejected_control_uses;
        continue;
      }
      if (read_state && f->next_value > 0)
        memset(read_state, 0, (size_t)f->next_value);
      if (!bodies_stateless(f, &cfg, defs, outer_blocks, inner_blocks,
                            read_state, outer->iv, inner->iv, safe_stores)) {
        ++rejected_effects;
        continue;
      }
      size_t outer_cmp_index = (size_t)(outer_cmp - f->data);
      size_t inner_cmp_index = (size_t)(inner_cmp - f->data);
      if (safe_store_count != 0)
        interchange_swap_body_ivs(f, defs, &cfg, inner_blocks, outer, inner,
                                  outer_cmp_index, inner_cmp_index);
      /*
       * Mutating shared constant definitions would alter unrelated uses and
       * leave their range metadata stale.
       */
      outer_cmp->b = inner_limit;
      inner_cmp->b = outer_limit;
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event(
            "LOOP_INTERCHANGE",
            "accepted pair=%zu proof=rectangular-same-init-step-predicate; "
            "distinct-constant-bounds; induction-remap=%s; "
            "private-affine-store=%s; stateless-bodies",
            pairs, safe_store_count == 0 ? "none" : "inner-body",
            safe_store_count == 0 ? "no" : "yes");
      free(outer_blocks);
      free(inner_blocks);
      free(safe_stores);
      free(read_state);
      free(defs);
      nyr_scev_free(&info);
      nyr_cfg_free(&cfg);
      return true;
    }
  }
  free(outer_blocks);
  free(inner_blocks);
  free(safe_stores);
  free(read_state);
  free(defs);
  nyr_scev_free(&info);
  nyr_cfg_free(&cfg);
  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event(
        "LOOP_INTERCHANGE",
        "no rewrite pairs=%zu rejected={nesting:%zu,bounds:%zu,iv-uses:%zu,"
        "compare:%zu,constant-limits:%zu,effects:%zu}",
        pairs, rejected_nesting, rejected_bounds, rejected_control_uses,
        rejected_compare, rejected_constant, rejected_effects);
  return true;
}

/*
 * Unroll-and-jam for canonical two-block counted loops.
 *
 * A canonical loop {header, latch} with a pure-scalar body and a known, even
 * trip count is unrolled by a factor of two inside the loop: each trip runs
 * the first body at `iv` and a fetched clone of the body at `iv + 1`, then
 * advances the induction by two.  The header guard (iv < T) is unchanged; the
 * step-2 induction halves the trip naturally and runs exactly the original T
 * body executions in order.
 *
 *   Before (step 1, T even):
 *     H: iv=phi(0, back); c=cmp(iv,T); br_if c -> L
 *     L: body(iv,...); next=phiBack(body outputs); iv'=iv+1; br -> H
 *
 *   After (step 2):
 *     H: iv=phi(0, back); c=cmp(iv,T); br_if c -> L
 *     L: body(iv,...); body(iv+1, carriedNext,...); next2=...; br -> H
 *
 * Correctness: the second body's uses of each header PHI value map to the
 * first body's carried output, and its own step writes iv+2; the guard still
 * runs while iv < T, i.e. T/2 trips of two bodies each.  Loop-carried values
 * flow through the first body into the second, preserving order and data
 * dependencies.
 *
 * Constraints: pure-scalar payload-free latch body (no memory/calls/traps/
 * control), SCEV-proven even trip count, canonical LT guard on the SCEV
 * induction with constant trip bound, step +1, exactly two natural-loop
 * blocks.
 *
 * Transactional: operates on a clone and commits only after nyr_ir_verify.
 */

static bool jam_body_pure(const nyr_inst_t *in) {
  if (!nyr_inst_payload_free(in))
    return false;
  if (nyr_inst_effects(in) != NYIR_EFFECT_NONE)
    return false;
  switch (in->op) {
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_MUL_I64:
  case NYIR_DIV_I64:
  case NYIR_MOD_I64:
  case NYIR_AND_I64:
  case NYIR_OR_I64:
  case NYIR_XOR_I64:
  case NYIR_SHL_I64:
  case NYIR_SAR_I64:
  case NYIR_COPY:
  case NYIR_CONST_I64:
  case NYIR_SELECT_I64:
  case NYIR_VEC8_SET1_I64:
  case NYIR_VEC8_ADD_I64:
  case NYIR_VEC8_SUB_I64:
  case NYIR_VEC8_MUL_I64:
  case NYIR_VEC8_AND_I64:
  case NYIR_VEC8_OR_I64:
  case NYIR_VEC8_XOR_I64:
  case NYIR_VEC8_CMP_I64:
  case NYIR_VEC8_SELECT_I64:
  case NYIR_VEC8_REDUCE_ADD_I64:
    return true;
  default:
    return false;
  }
}

static int jam_map_value(const int *map, size_t map_len, int value) {
  if (value < 0)
    return value;
  if ((size_t)value < map_len && map[value] >= 0)
    return map[value];
  return value;
}

static bool jam_try_one(nyr_func_t *work, const nyr_scev_loop_t *loop) {
  if (!work || !loop || !loop->trip_count_known || loop->trip_count < 2 ||
      (loop->trip_count & 1) != 0 || loop->step != 1)
    return false;

  nyr_cfg_t cfg = {0};
  bool *in_loop = NULL;
  int *map = NULL;
  bool changed = false;
  if (!nyr_cfg_build(work, &cfg))
    goto out;
  if (loop->header_block >= cfg.block_count ||
      loop->latch_block >= cfg.block_count ||
      loop->preheader_block >= cfg.block_count ||
      loop->header_block == loop->latch_block)
    goto out;

  in_loop = calloc(cfg.block_count, sizeof(*in_loop));
  if (!in_loop ||
      !nyr_cfg_natural_loop_blocks(&cfg, loop->latch_block, loop->header_block,
                                   in_loop, cfg.block_count))
    goto out;
  size_t loop_blocks = 0;
  for (size_t b = 0; b < cfg.block_count; ++b)
    loop_blocks += in_loop[b] ? 1u : 0u;
  if (loop_blocks != 2 || !in_loop[loop->header_block] ||
      !in_loop[loop->latch_block])
    goto out;

  const size_t h = loop->header_block, l = loop->latch_block;
  const size_t p = loop->preheader_block;
  int64_t hlabel = cfg.block_label[h];
  int64_t llabel = cfg.block_label[l];
  if (hlabel < 0 || llabel < 0)
    goto out;

  size_t pend = nyr_block_last_non_nop(work, &cfg, p);
  size_t hend = nyr_block_last_non_nop(work, &cfg, h);
  size_t lend = nyr_block_last_non_nop(work, &cfg, l);
  if (pend <= cfg.block_start[p] || hend <= cfg.block_start[h] ||
      lend <= cfg.block_start[l])
    goto out;
  nyr_inst_t *pterm = &work->data[pend - 1];
  const nyr_inst_t *hterm = &work->data[hend - 1];
  const nyr_inst_t *lterm = &work->data[lend - 1];
  if (pterm->op != NYIR_BR || pterm->imm != hlabel || hterm->op != NYIR_BR_IF ||
      lterm->op != NYIR_BR || lterm->imm != hlabel)
    goto out;
  size_t taken = SIZE_MAX;
  for (size_t b = 0; b < cfg.block_count; ++b)
    if (cfg.block_label[b] == hterm->imm) {
      taken = b;
      break;
    }
  if (taken != l)
    goto out;

  /*
   * Header scan: PHIs, then one LT cmp(iv, const), then the br_if at hend-1.
   */
  size_t phi_begin = cfg.block_start[h];
  if (phi_begin < cfg.block_end[h] && work->data[phi_begin].op == NYIR_LABEL)
    ++phi_begin;
  while (phi_begin < cfg.block_end[h] && work->data[phi_begin].op == NYIR_NOP)
    ++phi_begin;

  size_t map_len = (size_t)(work->next_value > 0 ? work->next_value : 1);
  map = malloc(map_len * sizeof(*map));
  if (!map)
    goto out;
  for (size_t i = 0; i < map_len; ++i)
    map[i] = -1;

  int phi_dst[32], phi_back[32];
  int phi_count = 0;
  bool saw_phi = false;
  int guard_iv = -1, guard_trip = -1;
  bool have_guard = false;
  for (size_t i = phi_begin; i < hend - 1; ++i) {
    nyr_inst_t *in = &work->data[i];
    if (in->op == NYIR_NOP)
      continue;
    if (in->op == NYIR_PHI) {
      saw_phi = true;
      if (in->dst < 0 || (size_t)in->dst >= map_len ||
          in->phi_incoming_len != 2 || phi_count >= 32)
        goto out;
      int back = -1;
      bool have_latch = false;
      for (size_t k = 0; k < in->phi_incoming_len; ++k) {
        const nyr_phi_incoming_t *inc = &in->phi_incoming[k];
        if (inc->predecessor_label == llabel) {
          back = inc->value;
          have_latch = true;
        }
      }
      if (!have_latch || back < 0)
        goto out;
      phi_dst[phi_count] = in->dst;
      phi_back[phi_count] = back;
      ++phi_count;
      continue;
    }
    if (in->op == NYIR_CMP_I64) {
      if (have_guard || in->cmp != NYIR_CMP_LT || in->a < 0 || in->b < 0)
        goto out;
      guard_iv = in->a;
      guard_trip = in->b;
      have_guard = true;
      continue;
    }
    goto out; /* unexpected instruction before the terminator */
  }
  if (!saw_phi || !have_guard)
    goto out;
  if (guard_iv != loop->iv)
    goto out;
  int64_t trip_imm = 0;
  bool trip_is_const = false;
  for (size_t i = 0; i <= pend; ++i) {
    if (work->data[i].op == NYIR_CONST_I64 && work->data[i].dst == guard_trip) {
      trip_imm = work->data[i].imm;
      trip_is_const = true;
      break;
    }
  }
  if (!trip_is_const || trip_imm != (int64_t)loop->trip_count)
    goto out;

  /*
   * Latch body boundaries.
   */
  size_t body_begin = cfg.block_start[l];
  if (body_begin < cfg.block_end[l] && work->data[body_begin].op == NYIR_LABEL)
    ++body_begin;
  while (body_begin < lend - 1 && work->data[body_begin].op == NYIR_NOP)
    ++body_begin;
  if (body_begin >= lend - 1)
    goto out;
  for (size_t i = body_begin; i + 1 < lend; ++i) {
    const nyr_inst_t *in = &work->data[i];
    if (in->op == NYIR_NOP)
      continue;
    if (!jam_body_pure(in))
      goto out;
  }

  /*
   * Each carried value must be defined exactly once inside the latch body.
   */
  for (int q = 0; q < phi_count; ++q) {
    int count = 0;
    for (size_t i = body_begin; i + 1 < lend; ++i)
      if (work->data[i].dst == phi_back[q])
        ++count;
    if (count != 1)
      goto out;
  }

  /*
   * Jamming halves the executions of body definitions that are NOT
   * carried through a header PHI: after the rewrite, only the cloned
   * (odd-iteration) copy produces them on the final iteration, so any
   * use outside the latch body would read the second-to-last
   * iteration's value. Require every non-carried body def to be dead
   * outside its own body region (same discipline as softpipe's
   * stage-A liveness check).
   */
  {
    for (size_t i = body_begin; i + 1 < lend; ++i) {
      const nyr_inst_t *in = &work->data[i];
      int d = in->dst;
      if (d < 0)
        continue;
      bool is_carried = false;
      for (int q = 0; q < phi_count; ++q)
        if (d == phi_back[q])
          is_carried = true;
      if (is_carried)
        continue;
      for (size_t j = 0; j < work->len; ++j) {
        if (j >= body_begin && j + 1 < lend)
          continue;
        const nyr_inst_t *user = &work->data[j];
        if (user->op == NYIR_NOP)
          continue;
        const int ops[6] = {user->a, user->b, user->c,
                            user->d, user->e, user->f};
        for (int o = 0; o < 6; ++o)
          if (ops[o] == d)
            goto out;
        for (size_t k = 0; k < user->extra_args_len; ++k)
          if (user->extra_args[k] == d)
            goto out;
        if (user->op == NYIR_PHI && user->phi_incoming) {
          for (size_t k = 0; k < user->phi_incoming_len; ++k)
            if (user->phi_incoming[k].value == d)
              goto out;
        }
      }
    }
  }

  /*
   * Mapping for the fetched second body: a use of a header PHI value (the
   * value at the start of this iteration) becomes the first body's carried
   * output for that PHI, i.e. the value at the start of the next iteration.
   */
  for (int q = 0; q < phi_count; ++q)
    map[phi_dst[q]] = phi_back[q];

  int new_back[32];
  for (int q = 0; q < phi_count; ++q)
    new_back[q] = -1;

  /*
   * Insert the fetched clone before the latch terminator.
   */
  size_t insert_at = lend; /* position of the trailing br; insert before it */
  for (size_t i = body_begin; i + 1 < lend; ++i) {
    const nyr_inst_t *src = &work->data[i];
    if (src->op == NYIR_NOP)
      continue;
    nyr_inst_t in = *src;
    int old_dst = in.dst;
    if (in.dst >= 0) {
      if ((size_t)in.dst >= map_len || work->next_value == INT_MAX)
        goto out;
      int fresh = work->next_value++;
      map[in.dst] = fresh;
      in.dst = fresh;
    }
    in.a = jam_map_value(map, map_len, in.a);
    in.b = jam_map_value(map, map_len, in.b);
    in.c = jam_map_value(map, map_len, in.c);
    in.d = jam_map_value(map, map_len, in.d);
    in.e = jam_map_value(map, map_len, in.e);
    in.f = jam_map_value(map, map_len, in.f);
    if (!nir_ensure_inst_space(work, 1))
      goto out;
    memmove(&work->data[insert_at + 1], &work->data[insert_at],
            (work->len - insert_at) * sizeof(*work->data));
    work->data[insert_at] = in;
    work->data[insert_at].effects = nyr_inst_effects(&work->data[insert_at]);
    work->len += 1;
    ++insert_at;
    if (old_dst >= 0)
      for (int q = 0; q < phi_count; ++q)
        if (old_dst == phi_back[q])
          new_back[q] = (int)map[phi_back[q]];
  }

  /*
   * Wire the header PHIs to the fetched body's outputs.
   */
  for (int q = 0; q < phi_count; ++q) {
    if (new_back[q] < 0)
      goto out;
    if ((size_t)new_back[q] >= map_len) {
      /*
       * Allocate a fresh id from map[phi_back] only when mapped.
       */
      continue;
    }
    for (size_t i = phi_begin; i < hend - 1; ++i) {
      nyr_inst_t *phi = &work->data[i];
      if (phi->op != NYIR_PHI || phi->dst != phi_dst[q])
        continue;
      for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
        nyr_phi_incoming_t *inc = &phi->phi_incoming[k];
        if (inc->predecessor_label == llabel) {
          inc->value = new_back[q];
        }
      }
    }
  }

  char err[256] = {0};
  changed = nyr_ir_verify(work, err, sizeof(err));

out:
  free(map);
  free(in_loop);
  nyr_cfg_free(&cfg);
  return changed;
}

bool nyr_unroll_jam(nyr_func_t *f) {
  if (!f || f->len == 0)
    return true;

  nyr_scev_info_t info = {0};
  if (!nyr_scev_analyze(f, &info))
    return false;

  size_t rejected_trip_proof = 0, rejected_trip_shape = 0;
  size_t rejected_legality = 0, rejected_verifier = 0;

  for (size_t i = 0; i < info.count; ++i) {
    const nyr_scev_loop_t *loop = &info.loops[i];
    if (!loop->trip_count_known) {
      ++rejected_trip_proof;
      continue;
    }
    if (loop->trip_count < 2 || (loop->trip_count & 1) != 0 ||
        loop->limit_value < 0 || loop->step != 1) {
      ++rejected_trip_shape;
      continue;
    }

    nyr_func_t candidate = {0};
    if (!nyr_ir_func_clone(f, &candidate)) {
      nyr_scev_free(&info);
      return false;
    }
    if (jam_try_one(&candidate, loop)) {
      char err[256] = {0};
      if (nyr_ir_verify(&candidate, err, sizeof(err))) {
        nyr_func_replace(f, &candidate);
        if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
          ny_dbg_heuristic_event(
              "UNROLL_JAM",
              "accepted loop=%zu trip=%lld factor=2 proof=even-constant-trip; "
              "canonical-two-block-pure-scalar-body; verifier=pass",
              i, (long long)loop->trip_count);
        nyr_scev_free(&info);
        return true;
      }
      ++rejected_verifier;
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event("UNROLL_JAM",
                               "rejected loop=%zu gate=verifier reason=%s", i,
                               err[0] ? err : "unknown verifier failure");
    } else {
      ++rejected_legality;
    }
    nyr_ir_func_free(&candidate);
  }

  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event(
        "UNROLL_JAM",
        "no rewrite loops=%zu rejected={trip-proof:%zu,trip-shape:%zu,"
        "body-legality:%zu,verifier:%zu}",
        info.count, rejected_trip_proof, rejected_trip_shape, rejected_legality,
        rejected_verifier);
  nyr_scev_free(&info);
  return true;
}
/*
 * First-iteration loop peeling for canonical two-block counted loops.
 *
 * The transform is intentionally transactional: operate on a deep clone and
 * commit only after the NYIR verifier accepts the rewritten CFG/SSA graph.
 * It accepts a loop only when SCEV proves at least one iteration, the natural
 * loop is exactly {header,latch}, the preheader/latch both branch directly to
 * the header, and the latch body contains no nested control flow or owned
 * instruction payloads.  Memory effects are allowed: a positive trip count
 * proves the original guard executes the first body iteration as well.
 *
 * Before:
 *   P -> H(phi init from P, backedge from L)
 *   H --true--> L --back--> H
 *
 * After:
 *   P -> PEEL(init-substituted clone of L) -> H
 *   H(phi first value from PEEL, backedge from L)
 */

/*
 * Peeling moves the latch body AHEAD of the header prefix. When BOTH
 * sides touch observable state (raw memory, local slots, calls), the
 * move reorders a store/load pair across the boundary and aliasing
 * programs observe a different final memory state. Rejecting only when
 * both sides touch state keeps every pure-guard peel legal.
 */
static bool peel_touches_state(const nyr_inst_t *in) {
  unsigned e = nyr_inst_effects(in);
  return (e & (NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
               NYIR_EFFECT_READ_LOCAL | NYIR_EFFECT_WRITE_LOCAL |
               NYIR_EFFECT_UNKNOWN_SIDE_EFFECT | NYIR_EFFECT_VOLATILE)) != 0;
}

static int peel_map_value(const int *map, size_t map_len, int value) {
  if (value < 0)
    return value;
  if ((size_t)value < map_len && map[value] >= 0)
    return map[value];
  return value;
}

/*
 * Probe mode: run a peel attempt's read-only analysis on the original
 * function and stop at its first write. The driver clones the function only
 * for loops that pass the probe, so rejected loops (the common case) cost no
 * whole-function clone. Rejection decisions are identical: the probe reads
 * the same IR the clone would hold. NYTRIX_NO_PEEL_PROBE=1 disables.
 */
static _Thread_local bool peel_probe_mode;

static bool peel_probe_disabled(void) {
  static _Atomic int cached = -1;
  int v = atomic_load_explicit(&cached, memory_order_relaxed);
  if (v < 0) {
    const char *env = getenv("NYTRIX_NO_PEEL_PROBE");
    v = env && *env && strcmp(env, "0") != 0;
    atomic_store_explicit(&cached, v, memory_order_relaxed);
  }
  return v != 0;
}

static bool peel_try_one(nyr_func_t *work, const nyr_scev_loop_t *loop) {
  if (!work || !loop || !loop->trip_count_known || loop->trip_count == 0)
    return false;

  nyr_cfg_t cfg = {0};
  bool *in_loop = NULL;
  int *map = NULL;
  nyr_inst_t *clone = NULL;
  bool changed = false;
  if (!nyr_cfg_build(work, &cfg))
    goto out;
  if (loop->header_block >= cfg.block_count ||
      loop->latch_block >= cfg.block_count ||
      loop->preheader_block >= cfg.block_count ||
      loop->header_block == loop->latch_block)
    goto out;

  in_loop = calloc(cfg.block_count, sizeof(*in_loop));
  if (!in_loop ||
      !nyr_cfg_natural_loop_blocks(&cfg, loop->latch_block, loop->header_block,
                                   in_loop, cfg.block_count))
    goto out;
  size_t loop_blocks = 0;
  for (size_t b = 0; b < cfg.block_count; ++b)
    loop_blocks += in_loop[b] ? 1u : 0u;
  if (loop_blocks != 2 || !in_loop[loop->header_block] ||
      !in_loop[loop->latch_block])
    goto out;

  const size_t h = loop->header_block, l = loop->latch_block;
  const size_t p = loop->preheader_block;
  int64_t hlabel = cfg.block_label[h];
  int64_t plabel = cfg.block_label[p];
  int64_t llabel = cfg.block_label[l];
  if (hlabel < 0 || llabel < 0)
    goto out;

  size_t pend = nyr_block_last_non_nop(work, &cfg, p);
  size_t hend = nyr_block_last_non_nop(work, &cfg, h);
  size_t lend = nyr_block_last_non_nop(work, &cfg, l);
  if (pend <= cfg.block_start[p] || hend <= cfg.block_start[h] ||
      lend <= cfg.block_start[l])
    goto out;
  nyr_inst_t *pterm = &work->data[pend - 1];
  const nyr_inst_t *hterm = &work->data[hend - 1];
  const nyr_inst_t *lterm = &work->data[lend - 1];
  if (pterm->op != NYIR_BR || pterm->imm != hlabel || hterm->op != NYIR_BR_IF ||
      lterm->op != NYIR_BR || lterm->imm != hlabel)
    goto out;
  size_t taken = SIZE_MAX;
  for (size_t b = 0; b < cfg.block_count; ++b)
    if (cfg.block_label[b] == hterm->imm) {
      taken = b;
      break;
    }
  if (taken != l)
    goto out;

  /*
   * Header must contain only PHIs/NOPs before ordinary guard computation.
   */
  size_t phi_begin = cfg.block_start[h];
  if (phi_begin < cfg.block_end[h] && work->data[phi_begin].op == NYIR_LABEL)
    ++phi_begin;
  while (phi_begin < cfg.block_end[h] && work->data[phi_begin].op == NYIR_NOP)
    ++phi_begin;

  size_t map_len = (size_t)(work->next_value > 0 ? work->next_value : 1);
  map = malloc(map_len * sizeof(*map));
  if (!map)
    goto out;
  for (size_t i = 0; i < map_len; ++i)
    map[i] = -1;

  bool saw_phi = false;
  for (size_t i = phi_begin; i < hend - 1; ++i) {
    nyr_inst_t *phi = &work->data[i];
    if (phi->op == NYIR_NOP)
      continue;
    if (phi->op != NYIR_PHI)
      break;
    saw_phi = true;
    if (phi->dst < 0 || (size_t)phi->dst >= map_len ||
        phi->phi_incoming_len != 2)
      goto out;
    int init = -1;
    bool have_pre = false, have_latch = false;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      const nyr_phi_incoming_t *inc = &phi->phi_incoming[k];
      if (inc->predecessor_label == plabel) {
        init = inc->value;
        have_pre = true;
      } else if (inc->predecessor_label == llabel) {
        have_latch = true;
      }
    }
    if (!have_pre || !have_latch || init < 0)
      goto out;
    map[phi->dst] = init;
  }
  if (!saw_phi)
    goto out;

  /*
   * Clone the latch body with first-iteration PHI substitutions.
   */
  size_t body_begin = cfg.block_start[l];
  if (body_begin < cfg.block_end[l] && work->data[body_begin].op == NYIR_LABEL)
    ++body_begin;
  while (body_begin < lend - 1 && work->data[body_begin].op == NYIR_NOP)
    ++body_begin;
  size_t body_cap = lend > body_begin ? lend - body_begin - 1 : 0;
  if (body_cap == 0)
    goto out;
  if (peel_probe_mode) {
    changed = true;
    goto out;
  }
  clone = calloc(body_cap, sizeof(*clone));
  if (!clone)
    goto out;
  size_t clone_len = 0;
  bool body_touches_state = false;
  for (size_t i = body_begin; i < lend - 1; ++i) {
    const nyr_inst_t *src = &work->data[i];
    if (src->op == NYIR_NOP)
      continue;
    if (src->op == NYIR_LABEL || src->op == NYIR_PHI || src->op == NYIR_BR ||
        src->op == NYIR_BR_IF || src->op == NYIR_RET ||
        !nyr_inst_payload_free(src))
      goto out;
    if (peel_touches_state(src))
      body_touches_state = true;
    nyr_inst_t in = *src;
    if (in.dst >= 0) {
      if ((size_t)in.dst >= map_len || work->next_value == INT_MAX)
        goto out;
      int fresh = work->next_value++;
      map[in.dst] = fresh;
      in.dst = fresh;
    }
    in.a = peel_map_value(map, map_len, in.a);
    in.b = peel_map_value(map, map_len, in.b);
    in.c = peel_map_value(map, map_len, in.c);
    in.d = peel_map_value(map, map_len, in.d);
    in.e = peel_map_value(map, map_len, in.e);
    in.f = peel_map_value(map, map_len, in.f);
    clone[clone_len++] = in;
  }
  if (clone_len == 0)
    goto out;

  /*
   * Header-prefix state check (see peel_touches_state): if the cloned
   * body AND the header prefix both touch observable state, the peel
   * would reorder them.
   */
  {
    bool prefix_touches_state = false;
    for (size_t i = phi_begin; i < hend - 1; ++i) {
      const nyr_inst_t *in = &work->data[i];
      if (in->op == NYIR_NOP || in->op == NYIR_PHI)
        continue;
      if (peel_touches_state(in))
        prefix_touches_state = true;
    }
    if (body_touches_state && prefix_touches_state)
      goto out;
  }

  int64_t peeled_label = nyr_fresh_label(work);
  if (peeled_label < 0)
    goto out;

  /*
   * Rewire each header PHI to consume the value produced by the peel.
   */
  for (size_t i = phi_begin; i < hend - 1; ++i) {
    nyr_inst_t *phi = &work->data[i];
    if (phi->op == NYIR_NOP)
      continue;
    if (phi->op != NYIR_PHI)
      break;
    int back_value = -1;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k)
      if (phi->phi_incoming[k].predecessor_label == llabel)
        back_value = phi->phi_incoming[k].value;
    if (back_value < 0)
      goto out;
    int first_result = peel_map_value(map, map_len, back_value);
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      nyr_phi_incoming_t *inc = &phi->phi_incoming[k];
      if (inc->predecessor_label == plabel) {
        inc->predecessor_label = peeled_label;
        inc->value = first_result;
      }
    }
  }
  pterm->imm = peeled_label;

  /*
   * Insert the peeled block immediately before the old header.
   */
  size_t insert = cfg.block_start[h];
  size_t add = clone_len + 2;
  if (!nir_ensure_inst_space(work, add))
    goto out;
  memmove(&work->data[insert + add], &work->data[insert],
          (work->len - insert) * sizeof(*work->data));
  work->len += add;
  work->data[insert] = (nyr_inst_t){.op = NYIR_LABEL,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = peeled_label};
  memcpy(&work->data[insert + 1], clone, clone_len * sizeof(*clone));
  work->data[insert + 1 + clone_len] =
      (nyr_inst_t){.op = NYIR_BR,
                   .dst = -1,
                   .a = -1,
                   .b = -1,
                   .c = -1,
                   .d = -1,
                   .e = -1,
                   .f = -1,
                   .imm = hlabel,
                   .effects = NYIR_EFFECT_CONTROL};

  char err[256] = {0};
  changed = nyr_ir_verify(work, err, sizeof(err));

out:
  free(clone);
  free(map);
  free(in_loop);
  nyr_cfg_free(&cfg);
  return changed;
}

/*
 * Single-trip loop collapse (NYTRIX_NO_SINGLE_TRIP_COLLAPSE=1 disables).
 *
 * Vectorizing and unrolling a short constant loop can leave a canonical
 * two-block loop whose SCEV trip count is exactly one (doitgen's 32-lane
 * multiply-accumulate becomes one 256-byte step). Kept as a loop, every
 * strided pointer stays a separate header PHI, nothing folds into base+disp
 * addressing, and the extra live values spill. Tiny unrolling rejects it
 * (body size, vector ops) even though one trip duplicates nothing.
 *
 * Invariant: the header runs twice (entry, then the exiting re-test) and
 * the latch once. So header PHIs equal their preheader value inside the
 * loop and their latch value after it. The rewrite:
 *   - each header PHI becomes `copy init`;
 *   - the header guard becomes an unconditional branch to the latch;
 *   - the latch branches to the loop's exit target instead of the header;
 *   - uses of a header PHI outside the loop read its latch value.
 * It bails when any other header value is used outside the loop, the exit
 * edge is not a lone branch, or the exit target has PHIs. The result is
 * committed only if the NYIR verifier accepts it.
 */
static void single_trip_replace_use(nyr_inst_t *in, int from, int to) {
  if (in->a == from) in->a = to;
  if (in->b == from) in->b = to;
  if (in->c == from) in->c = to;
  if (in->d == from) in->d = to;
  if (in->e == from) in->e = to;
  if (in->f == from) in->f = to;
  for (size_t k = 0; in->extra_args && k < in->extra_args_len; ++k)
    if (in->extra_args[k] == from) in->extra_args[k] = to;
  for (size_t k = 0; in->phi_incoming && k < in->phi_incoming_len; ++k)
    if (in->phi_incoming[k].value == from) in->phi_incoming[k].value = to;
}

static bool single_trip_uses(const nyr_inst_t *in, int v) {
  if (v < 0) return false;
  if (in->a == v || in->b == v || in->c == v || in->d == v || in->e == v ||
      in->f == v)
    return true;
  for (size_t k = 0; in->extra_args && k < in->extra_args_len; ++k)
    if (in->extra_args[k] == v) return true;
  for (size_t k = 0; in->phi_incoming && k < in->phi_incoming_len; ++k)
    if (in->phi_incoming[k].value == v) return true;
  return false;
}

static bool single_trip_try_one(nyr_func_t *work, const nyr_scev_loop_t *loop) {
  nyr_cfg_t cfg = {0};
  bool *in_loop = NULL;
  bool changed = false;
  if (!nyr_cfg_build(work, &cfg))
    goto out;
  const size_t h = loop->header_block, l = loop->latch_block,
               p = loop->preheader_block;
  if (h >= cfg.block_count || l >= cfg.block_count || p >= cfg.block_count ||
      h == l)
    goto out;
  in_loop = calloc(cfg.block_count, sizeof(*in_loop));
  if (!in_loop ||
      !nyr_cfg_natural_loop_blocks(&cfg, l, h, in_loop, cfg.block_count))
    goto out;
  size_t members = 0;
  for (size_t b = 0; b < cfg.block_count; ++b)
    members += in_loop[b] ? 1u : 0u;
  if (members != 2 || !in_loop[h] || !in_loop[l])
    goto out;
  int64_t hlabel = cfg.block_label[h], llabel = cfg.block_label[l],
          plabel = cfg.block_label[p];
  if (hlabel < 0 || llabel < 0 || plabel < 0)
    goto out;
  size_t hend = nyr_block_last_non_nop(work, &cfg, h);
  size_t lend = nyr_block_last_non_nop(work, &cfg, l);
  if (hend <= cfg.block_start[h] || lend <= cfg.block_start[l])
    goto out;
  nyr_inst_t *hterm = &work->data[hend - 1];
  nyr_inst_t *lterm = &work->data[lend - 1];
  if (hterm->op != NYIR_BR_IF || hterm->imm != llabel || lterm->op != NYIR_BR ||
      lterm->imm != hlabel)
    goto out;
  /*
   * The not-taken edge falls through to the next block, which must be a
   * lone branch to the real exit (the shape lowering produces).
   */
  size_t fall = SIZE_MAX;
  for (size_t b = 0; b < cfg.block_count; ++b)
    if (cfg.block_start[b] == cfg.block_end[h]) {
      fall = b;
      break;
    }
  if (fall == SIZE_MAX || in_loop[fall])
    goto out;
  size_t fall_first = cfg.block_start[fall], fall_end = nyr_block_last_non_nop(work, &cfg, fall);
  if (fall_end <= fall_first)
    goto out;
  const nyr_inst_t *fterm = &work->data[fall_end - 1];
  if (fterm->op != NYIR_BR)
    goto out;
  for (size_t i = fall_first; i + 1 < fall_end; ++i)
    if (work->data[i].op != NYIR_NOP && work->data[i].op != NYIR_LABEL)
      goto out;
  int64_t exit_label = fterm->imm;
  for (size_t b = 0; b < cfg.block_count; ++b) {
    if (cfg.block_label[b] != exit_label)
      continue;
    for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i)
      if (work->data[i].op == NYIR_PHI)
        goto out;
  }
  /*
   * Collect header PHIs; every other header value must stay in the loop.
   */
  size_t first = cfg.block_start[h];
  for (size_t i = first; i + 1 < hend; ++i) {
    const nyr_inst_t *in = &work->data[i];
    if (in->op == NYIR_PHI || in->op == NYIR_LABEL || in->op == NYIR_NOP)
      continue;
    /*
     * The original header also ran once more (the exiting re-test) with the
     * post-iteration values, so a header instruction with any effect (a
     * trapping division, load, store or call) would lose that execution.
     * The checked-division trap probes on mips64/powerpc64 caught this.
     */
    if (nyr_inst_effects(in) != 0)
      goto out;
    if (in->dst < 0)
      continue;
    if (in->dst == hterm->a)
      continue;
    for (size_t b = 0; b < cfg.block_count; ++b) {
      if (in_loop[b])
        continue;
      for (size_t k = cfg.block_start[b]; k < cfg.block_end[b]; ++k)
        if (single_trip_uses(&work->data[k], in->dst))
          goto out;
    }
  }
  for (size_t i = first; i + 1 < hend; ++i) {
    nyr_inst_t *phi = &work->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    if (phi->phi_incoming_len != 2 || phi->dst < 0)
      goto out;
    int init = -1, next = -1;
    for (size_t k = 0; k < 2; ++k) {
      if (phi->phi_incoming[k].predecessor_label == plabel)
        init = phi->phi_incoming[k].value;
      else if (phi->phi_incoming[k].predecessor_label == llabel)
        next = phi->phi_incoming[k].value;
    }
    if (init < 0 || next < 0)
      goto out;
    int dst = phi->dst;
    for (size_t b = 0; b < cfg.block_count; ++b) {
      if (in_loop[b])
        continue;
      for (size_t k = cfg.block_start[b]; k < cfg.block_end[b]; ++k)
        single_trip_replace_use(&work->data[k], dst, next);
    }
    nyr_scalar_class_t cls = phi->scalar_class;
    free(phi->phi_incoming);
    phi->phi_incoming = NULL;
    phi->phi_incoming_len = 0;
    phi->op = NYIR_COPY;
    phi->a = init;
    phi->b = phi->c = phi->d = phi->e = phi->f = -1;
    phi->scalar_class = cls;
  }
  hterm->op = NYIR_BR;
  hterm->a = -1;
  hterm->imm = llabel;
  lterm->imm = exit_label;
  changed = true;
out:
  free(in_loop);
  nyr_cfg_free(&cfg);
  return changed;
}

bool nyr_loop_single_trip(nyr_func_t *f) {
  static _Atomic int disabled_cached = -1;
  int disabled = atomic_load_explicit(&disabled_cached, memory_order_relaxed);
  if (disabled < 0) {
    disabled = getenv("NYTRIX_NO_SINGLE_TRIP_COLLAPSE") != NULL ? 1 : 0;
    atomic_store_explicit(&disabled_cached, disabled, memory_order_relaxed);
  }
  if (!f || f->len == 0 || disabled)
    return true;
  for (unsigned round = 0; round < 8; ++round) {
    nyr_scev_info_t info = {0};
    if (!nyr_scev_analyze(f, &info))
      return false;
    bool committed = false;
    for (size_t i = 0; i < info.count && !committed; ++i) {
      const nyr_scev_loop_t *loop = &info.loops[i];
      if (!loop->trip_count_known || loop->trip_count != 1)
        continue;
      nyr_func_t candidate = {0};
      if (!nyr_ir_func_clone(f, &candidate)) {
        nyr_scev_free(&info);
        return false;
      }
      char err[256] = {0};
      bool collapse_ok = single_trip_try_one(&candidate, loop) &&
                         nyr_ir_verify(&candidate, err, sizeof(err));
      /*
       * Collapsing can turn a loop-carried value into a constant that later
       * folding pushes somewhere the verifier rejects (a checked division
       * whose divisor becomes the constant 0: `mut d = 1; while d > 0 {
       * d -= 1 }; x / d`, which must trap at run time). Probe with
       * const_fold on a scratch copy and keep the loop if that fails.
       */
      if (collapse_ok) {
        nyr_func_t probe = {0};
        collapse_ok = nyr_ir_func_clone(&candidate, &probe) &&
                      nyr_const_fold(&probe) &&
                      nyr_ir_verify(&probe, err, sizeof(err));
        nyr_ir_func_free(&probe);
      }
      if (collapse_ok) {
        static _Atomic int trace_st_cached = -1;
        int trace_st = atomic_load_explicit(&trace_st_cached, memory_order_relaxed);
        if (trace_st < 0) {
          trace_st = getenv("NY_TRACE_SINGLE_TRIP") != NULL ? 1 : 0;
          atomic_store_explicit(&trace_st_cached, trace_st, memory_order_relaxed);
        }
        if (trace_st)
          fprintf(stderr, "[single-trip] %s:%u header=L%lld len=%zu\n",
                  f->data[loop->header_index].debug.file
                      ? f->data[loop->header_index].debug.file
                      : "?",
                  f->data[loop->header_index].debug.line,
                  (long long)loop->header_label, f->len);
        nyr_func_replace(f, &candidate);
        committed = true;
      }
      nyr_ir_func_free(&candidate);
    }
    nyr_scev_free(&info);
    if (!committed)
      break;
  }
  return true;
}

/*
 * A value-use index identifies instructions, not individual operand slots.
 * Recheck the slots: earlier guards in this round may have rewritten them.
 */
static bool exit_eq_rewrite_use(nyr_inst_t *in, const nyr_cfg_t *cfg,
                                size_t b, size_t h, size_t eq_blk, int value,
                                int replacement, bool apply) {
  bool changed = false;
  if (!cfg->reachable[b])
    return false;
  if (in->op == NYIR_PHI) {
    for (size_t q = 0; q < in->phi_incoming_len; ++q) {
      if (in->phi_incoming[q].value != value)
        continue;
      int64_t label = in->phi_incoming[q].predecessor_label;
      size_t pred = SIZE_MAX;
      /*
       * Ordinary PHIs name actual CFG predecessors. The negative implicit
       * label retains the original first-label lookup semantics.
       */
      if (label < 0) {
        (void)nyr_cfg_block_for_label(cfg, label, &pred);
      } else {
        for (size_t e = cfg->pred_offsets[b]; e < cfg->pred_offsets[b + 1];
             ++e) {
          size_t p = cfg->pred_blocks[e];
          if (cfg->block_label[p] == label) {
            pred = p;
            break;
          }
        }
      }
      if (pred < cfg->block_count && cfg->reachable[pred] &&
          (nyr_cfg_dominates(cfg, eq_blk, pred) || (b == eq_blk && pred == h))) {
        if (!apply)
          return true;
        in->phi_incoming[q].value = replacement;
        changed = true;
      }
    }
    return changed;
  }
  if (!nyr_cfg_dominates(cfg, eq_blk, b))
    return false;
  /*
   * Asm-goto's c operand is a label, not a value (see nyr_build_use_def).
   */
  bool c_is_label = in->op == NYIR_INLINE_ASM &&
                    (in->imm == -14 || in->imm == -82 || in->imm == -83);
  int *ops[] = {&in->a, &in->b, c_is_label ? NULL : &in->c,
                &in->d, &in->e, &in->f};
  for (size_t q = 0; q < sizeof(ops) / sizeof(*ops); ++q) {
    if (!ops[q] || *ops[q] != value)
      continue;
    if (!apply)
      return true;
    *ops[q] = replacement;
    changed = true;
  }
  for (size_t q = 0; q < in->extra_args_len; ++q) {
    if (in->extra_args[q] != value)
      continue;
    if (!apply)
      return true;
    in->extra_args[q] = replacement;
    changed = true;
  }
  return changed;
}

/*
 * Edge-dominated equality propagation: when a reachable block H ends with
 * `br.if (x == c) -> T; br -> F` (or `x != c` where the equality edge is F)
 * and the equality target E has H as its sole predecessor, every block B
 * dominated by E (and every incoming PHI edge from a block dominated by E)
 * can only be reached via H -> E after x and c were evaluated, so x == c holds
 * throughout E's dominance subtree. Any loop backedge to H exits E's dominance
 * subtree and must pass H -> E again to re-enter.
 *
 * Only replaces uses with a dominating NYIR_CONST_I64 (never changing H itself
 * or values defined inside E's dominance subtree), preserving traps and
 * side effects, and validates candidate rewrites with const_fold + nyr_ir_verify.
 */
bool nyr_loop_exit_eq_prop(nyr_func_t *f);
bool nyr_loop_exit_eq_prop(nyr_func_t *f) {
  static _Atomic int disabled_cached = -1;
  int disabled = atomic_load_explicit(&disabled_cached, memory_order_relaxed);
  if (disabled < 0) {
    disabled = getenv("NYTRIX_NO_LOOP_EXIT_EQ_PROP") != NULL ? 1 : 0;
    atomic_store_explicit(&disabled_cached, disabled, memory_order_relaxed);
  }
  if (!f || f->len < 4 || f->next_value <= 0 || disabled)
    return true;
  bool has_cmp = false, has_br_if = false;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_CMP_I64)
      has_cmp = true;
    else if (f->data[i].op == NYIR_BR_IF)
      has_br_if = true;
    if (has_cmp && has_br_if)
      break;
  }
  if (!has_cmp || !has_br_if)
    return true;

  for (unsigned round = 0; round < 3; ++round) {
    nyr_cfg_t cfg = {0};
    if (!nyr_cfg_build(f, &cfg))
      return false;
    int *defs = nyr_build_defs(f);
    if (!defs) {
      nyr_cfg_free(&cfg);
      return false;
    }
    nyr_func_t candidate = {0};
    nyr_use_def_t uses = {0};
    bool ok = true;

    const size_t nb = cfg.block_count;
    const unsigned forbidden =
        NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME | NYIR_INST_F_ASSUME;
    bool changed = false;

    for (size_t h = 0; h < nb && ok; ++h) {
      if (!cfg.reachable[h] ||
          cfg.succ_offsets[h + 1] - cfg.succ_offsets[h] != 2)
        continue;
      size_t guard = SIZE_MAX;
      bool bad_term = false;
      for (size_t i = cfg.block_start[h]; i < cfg.block_end[h]; ++i) {
        if (f->data[i].op == NYIR_BR_IF) {
          if (guard != SIZE_MAX) {
            bad_term = true;
            break;
          }
          guard = i;
        }
      }
      if (bad_term || guard == SIZE_MAX)
        continue;
      int cond_v = f->data[guard].a;
      if (cond_v < 0 || cond_v >= f->next_value || defs[cond_v] < 0)
        continue;
      const nyr_inst_t *cmp = &f->data[defs[cond_v]];
      if (cmp->op != NYIR_CMP_I64 || (cmp->flags & forbidden) ||
          nyr_effective_effects(cmp))
        continue;
      if (cmp->cmp != NYIR_CMP_EQ && cmp->cmp != NYIR_CMP_NE)
        continue;

      size_t taken = SIZE_MAX, other = SIZE_MAX;
      for (size_t e = cfg.succ_offsets[h]; e < cfg.succ_offsets[h + 1]; ++e) {
        size_t to = cfg.succ_blocks[e];
        if (cfg.block_label[to] == f->data[guard].imm)
          taken = to;
        else
          other = to;
      }
      if (taken >= nb || other >= nb || taken == other)
        continue;
      size_t eq_blk = (cmp->cmp == NYIR_CMP_EQ) ? taken : other;
      if (eq_blk == 0 || eq_blk == h || !cfg.reachable[eq_blk])
        continue;
      if (cfg.pred_offsets[eq_blk + 1] - cfg.pred_offsets[eq_blk] != 1 ||
          cfg.pred_blocks[cfg.pred_offsets[eq_blk]] != h)
        continue;

      /*
       * Resolve constant side (stripping pure NYIR_COPY chain).
       */
      int var_root = -1, const_val = -1;
      for (int side = 0; side < 2 && const_val < 0; ++side) {
        int cand = (side == 0) ? cmp->b : cmp->a;
        int other_side = (side == 0) ? cmp->a : cmp->b;
        int cur = cand;
        for (int depth = 0; depth < 8 && cur >= 0 && cur < f->next_value &&
                            defs[cur] >= 0;
             ++depth) {
          const nyr_inst_t *di = &f->data[defs[cur]];
          if ((di->flags & forbidden) || nyr_effective_effects(di))
            break;
          if (di->op == NYIR_CONST_I64) {
            const_val = cur;
            var_root = other_side;
            break;
          }
          if (di->op == NYIR_COPY) {
            cur = di->a;
            continue;
          }
          break;
        }
      }
      if (const_val < 0 || var_root < 0)
        continue;
      size_t c_blk = cfg.inst_block[(size_t)defs[const_val]];
      if (!cfg.reachable[c_blk] || nyr_cfg_dominates(&cfg, eq_blk, c_blk) ||
          !nyr_cfg_dominates(&cfg, c_blk, eq_blk))
        continue;

      /*
       * Collect pure NYIR_COPY chain equivalents of var_root dominating E.
       */
      int equiv[8];
      size_t n_equiv = 0;
      int cur = var_root;
      for (int depth = 0;
           depth < 8 && n_equiv < 8 && cur >= 0 && cur < f->next_value &&
           defs[cur] >= 0;
           ++depth) {
        if (cur == const_val)
          break;
        size_t db = cfg.inst_block[(size_t)defs[cur]];
        if (!cfg.reachable[db] || nyr_cfg_dominates(&cfg, eq_blk, db) ||
            !nyr_cfg_dominates(&cfg, db, eq_blk))
          break;
        const nyr_inst_t *di = &f->data[defs[cur]];
        if (di->op == NYIR_CONST_I64)
          break;
        equiv[n_equiv++] = cur;
        if (di->op == NYIR_COPY && !(di->flags & forbidden) &&
            !nyr_effective_effects(di)) {
          cur = di->a;
          continue;
        }
        break;
      }
      if (!n_equiv)
        continue;

      /*
       * Build once per round, only if a usable equality was found. All
       * replacements are constants, and constants never enter equiv[].
       * Consequently rewriting can remove indexed uses but cannot create a
       * new use of any eligible value. The original index remains complete.
       */
      if (!uses.offsets && !nyr_build_use_def(f, &uses)) {
        ok = false;
        break;
      }
      for (size_t v = 0; v < n_equiv && ok; ++v) {
        int value = equiv[v];
        size_t previous = SIZE_MAX;
        for (size_t u = uses.offsets[value]; u < uses.offsets[value + 1]; ++u) {
          size_t idx = uses.users[u];
          /*
           * Use-def lists are in instruction order; one instruction may
           * contain the same operand multiple times.
           */
          if (idx == previous)
            continue;
          previous = idx;
          size_t b = cfg.inst_block[idx];
          if (!changed) {
            if (!exit_eq_rewrite_use(&f->data[idx], &cfg, b, h, eq_blk,
                                     value, const_val, false))
              continue;
            if (!nyr_ir_func_clone(f, &candidate)) {
              ok = false;
              break;
            }
            changed = true;
          }
          (void)exit_eq_rewrite_use(&candidate.data[idx], &cfg, b, h, eq_blk,
                                    value, const_val, true);
        }
      }
    }

    bool committed = false;
    if (ok && changed) {
      char err[256] = {0};
      nyr_func_t probe = {0};
      if (nyr_ir_verify(&candidate, err, sizeof(err)) &&
          nyr_ir_func_clone(&candidate, &probe)) {
        if (nyr_const_fold(&probe) && nyr_ir_verify(&probe, err, sizeof(err))) {
          nyr_func_replace(f, &candidate);
          committed = true;
        }
        nyr_ir_func_free(&probe);
      }
    }
    nyr_ir_func_free(&candidate);
    nyr_use_def_free(&uses);
    free(defs);
    nyr_cfg_free(&cfg);
    if (!ok)
      return false;
    if (!committed)
      break;
  }
  return true;
}

static bool unswitch_copy_inst(const nyr_inst_t *src, nyr_inst_t *dst);

static bool peel_mb_uses_loop_def(const nyr_inst_t *in, const nyr_cfg_t *cfg,
                                  const int *defs, int nv,
                                  const bool *members) {
  const int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
  for (int q = 0; q < 6; ++q) {
    int v = ops[q];
    if (v >= 0 && v < nv && defs[v] >= 0 &&
        members[cfg->inst_block[(size_t)defs[v]]])
      return true;
  }
  for (size_t q = 0; q < in->extra_args_len; ++q) {
    int v = in->extra_args[q];
    if (v >= 0 && v < nv && defs[v] >= 0 &&
        members[cfg->inst_block[(size_t)defs[v]]])
      return true;
  }
  return false;
}

static bool peel_mb_derive_iv(const nyr_func_t *f, const nyr_cfg_t *cfg,
                              const int *defs, const bool *members, int v,
                              int iv, unsigned depth) {
  if (v == iv)
    return true;
  if (!depth || v < 0 || v >= f->next_value || defs[v] < 0)
    return false;
  if (!members[cfg->inst_block[(size_t)defs[v]]])
    return false;
  const nyr_inst_t *in = &f->data[defs[v]];
  switch (in->op) {
  case NYIR_COPY:
    return peel_mb_derive_iv(f, cfg, defs, members, in->a, iv, depth - 1);
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_MUL_I64:
  case NYIR_SHL_I64:
  case NYIR_AND_I64:
    return peel_mb_derive_iv(f, cfg, defs, members, in->a, iv, depth - 1) ||
           peel_mb_derive_iv(f, cfg, defs, members, in->b, iv, depth - 1);
  default:
    return false;
  }
}

/*
 * Multi-block front-peeling for loops with a constant initial IV whose first
 * 1-2 iterations unlock inner-loop or guard specialization (e.g. fannkuch's
 * rotation `while true` loop whose `r==1` and `r==2` trips collapse inner `i < r`
 * shift loops once exit-equality propagation proves initial `r == 1`).
 *
 * Soundness invariant: clones all loop blocks in source order K times before
 * the header, keeps all internal control flow and side exits intact, redirects
 * the unique preheader edge into clone 0, chains latch k -> header k+1 ->
 * original header, appends cloned incoming edges to external side-exit PHIs,
 * rejects any non-PHI escape of loop-defined values, and probes the rewrite
 * with nyr_const_fold + nyr_ir_verify before committing.
 */
static bool peel_mb_reject(const nyr_scev_loop_t *loop, const char *reason) {
  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event("PEEL_MB", "header=L%lld reject=%s",
                           (long long)(loop ? loop->header_label : -1), reason);
  return false;
}

static bool peel_multiblock_try_one(nyr_func_t *work,
                                    const nyr_scev_loop_t *loop) {
  if (!work || !loop || !loop->init_is_const || loop->step == 0 ||
      work->next_value <= 0)
    return peel_mb_reject(loop, "init-or-step");
  if (loop->trip_count_known && loop->trip_count <= 2)
    return peel_mb_reject(loop, "small-known-trips");

  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(work, &cfg))
    return false;
  int *defs = nyr_build_defs(work);
  const size_t nb = cfg.block_count;
  bool *members = calloc(nb ? nb : 1, sizeof(*members));
  if (!defs || !members) {
    free(defs);
    free(members);
    nyr_cfg_free(&cfg);
    return false;
  }

  bool ok = false;
  bool clones_transferred = false;
  nyr_inst_t *clones = NULL;
  size_t clone_len = 0;
  nyr_inst_t *rebuilt = NULL;
  int64_t *peeled_labels = NULL;
  int64_t *synth_exit_labels = NULL;
  int *maps[2] = {NULL, NULL};
  int *phi_init = NULL;
  int *phi_next = NULL;
  int *cur_phi = NULL;

  const size_t h = loop->header_block;
  const size_t l = loop->latch_block;
  const size_t p = loop->preheader_block;
  if (h >= nb || l >= nb || p >= nb || h == l) {
    peel_mb_reject(loop, "bad-blk-idx");
    goto cleanup;
  }
  if (!nyr_cfg_natural_loop_blocks(&cfg, l, h, members, nb)) {
    peel_mb_reject(loop, "nat-loop");
    goto cleanup;
  }
  if (!members[h] || !members[l] || members[p] || cfg.block_label[p] < 0 ||
      cfg.block_label[h] < 0 || cfg.block_label[l] < 0) {
    peel_mb_reject(loop, "preheader-label");
    goto cleanup;
  }

  size_t first_block = nb, last_block = 0, member_blocks = 0, loop_insts = 0;
  int64_t next_label = 0;
  for (size_t b = 0; b < nb; ++b) {
    if (cfg.block_label[b] >= next_label)
      next_label = cfg.block_label[b] + 1;
    if (!members[b])
      continue;
    if (cfg.block_start[b] >= cfg.block_end[b]) {
      peel_mb_reject(loop, "empty-member");
      goto cleanup;
    }
    if (b < first_block)
      first_block = b;
    if (b > last_block)
      last_block = b;
    ++member_blocks;
    for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i)
      if (work->data[i].op != NYIR_NOP)
        ++loop_insts;
  }
  if (member_blocks <= 2 || member_blocks > 12 || loop_insts == 0 ||
      loop_insts > 64 || next_label <= 0) {
    peel_mb_reject(loop, "size");
    goto cleanup;
  }
  const size_t K = (loop_insts <= 48) ? 2 : 1;

  /*
   * Unique entry p -> h and unique backedge l -> h.
   */
  if (cfg.pred_offsets[h + 1] - cfg.pred_offsets[h] != 2) {
    peel_mb_reject(loop, "header-preds");
    goto cleanup;
  }
  bool seen_p = false, seen_l = false;
  for (size_t e = cfg.pred_offsets[h]; e < cfg.pred_offsets[h + 1]; ++e) {
    size_t pr = cfg.pred_blocks[e];
    if (pr == p)
      seen_p = true;
    else if (pr == l)
      seen_l = true;
  }
  if (!seen_p || !seen_l) {
    peel_mb_reject(loop, "header-pred-match");
    goto cleanup;
  }
  for (size_t b = 0; b < nb; ++b) {
    if (members[b])
      continue;
    for (size_t e = cfg.succ_offsets[b]; e < cfg.succ_offsets[b + 1]; ++e) {
      size_t to = cfg.succ_blocks[e];
      if (members[to] && !(b == p && to == h)) {
        peel_mb_reject(loop, "multi-entry");
        goto cleanup;
      }
    }
  }
  if (cfg.succ_offsets[l + 1] - cfg.succ_offsets[l] != 1 ||
      cfg.succ_blocks[cfg.succ_offsets[l]] != h) {
    peel_mb_reject(loop, "latch-succ");
    goto cleanup;
  }

  /*
   * Require specialization trigger: inner loop or branch driven by header IV.
   */
  bool profitable = false;
  for (size_t b = first_block; b <= last_block && !profitable; ++b) {
    if (!members[b] || b == h)
      continue;
    for (size_t e = cfg.succ_offsets[b]; e < cfg.succ_offsets[b + 1]; ++e) {
      size_t to = cfg.succ_blocks[e];
      if (members[to] && to != h && nyr_cfg_dominates(&cfg, to, b)) {
        for (size_t j = cfg.block_start[to]; j < cfg.block_end[to]; ++j) {
          const nyr_inst_t *in = &work->data[j];
          if (in->op == NYIR_CMP_I64 &&
              (peel_mb_derive_iv(work, &cfg, defs, members, in->a, loop->iv,
                                 4) ||
               peel_mb_derive_iv(work, &cfg, defs, members, in->b, loop->iv,
                                 4))) {
            profitable = true;
            break;
          }
        }
      }
      if (profitable)
        break;
    }
    if (!profitable) {
      for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
        const nyr_inst_t *in = &work->data[i];
        if (in->op == NYIR_CMP_I64 &&
            (peel_mb_derive_iv(work, &cfg, defs, members, in->a, loop->iv, 4) ||
             peel_mb_derive_iv(work, &cfg, defs, members, in->b, loop->iv, 4))) {
          profitable = true;
          break;
        }
      }
    }
  }
  if (!profitable) {
    peel_mb_reject(loop, "not-profitable");
    goto cleanup;
  }

  /*
   * Check legality of loop body instructions, PHIs, and side exits.
   */
  size_t header_phi_count = 0;
  for (size_t b = first_block; b <= last_block; ++b) {
    if (!members[b])
      continue;
    for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
      const nyr_inst_t *in = &work->data[i];
      if (in->flags & (NYIR_INST_F_CONSTANT_TIME |
                       NYIR_INST_F_LABEL_ADDRESS_TAKEN | NYIR_INST_F_ASSUME)) {
        peel_mb_reject(loop, "flags");
        goto cleanup;
      }
      if (in->op == NYIR_CALL || in->op == NYIR_BR_INDIRECT ||
          in->op == NYIR_ALLOCA) {
        peel_mb_reject(loop, "op");
        goto cleanup;
      }
      if (in->op == NYIR_PHI) {
        if (b == h) {
          if (in->phi_incoming_len != 2 || in->dst < 0) {
            peel_mb_reject(loop, "h-phi");
            goto cleanup;
          }
          bool has_p = false, has_l = false;
          for (size_t q = 0; q < 2; ++q) {
            if (in->phi_incoming[q].predecessor_label == cfg.block_label[p])
              has_p = true;
            if (in->phi_incoming[q].predecessor_label == cfg.block_label[l])
              has_l = true;
          }
          if (!has_p || !has_l) {
            peel_mb_reject(loop, "h-phi-pred");
            goto cleanup;
          }
          ++header_phi_count;
        } else {
          if (in->dst < 0 || in->phi_incoming_len == 0) {
            peel_mb_reject(loop, "inner-phi");
            goto cleanup;
          }
          for (size_t q = 0; q < in->phi_incoming_len; ++q) {
            int64_t plbl = in->phi_incoming[q].predecessor_label;
            bool pred_in = false;
            for (size_t pb = first_block; pb <= last_block; ++pb)
              if (members[pb] && plbl >= 0 && cfg.block_label[pb] == plbl) {
                pred_in = true;
                break;
              }
            if (!pred_in) {
              peel_mb_reject(loop, "inner-phi-ext");
              goto cleanup;
            }
          }
        }
      }
    }
  }
  if (!header_phi_count) {
    peel_mb_reject(loop, "no-h-phi");
    goto cleanup;
  }

  /*
   * Reject any non-PHI escape of loop-defined values; validate side exits.
   */
  synth_exit_labels = malloc(nb * sizeof(*synth_exit_labels));
  if (!synth_exit_labels)
    goto cleanup;
  for (size_t b = 0; b < nb; ++b)
    synth_exit_labels[b] = -1;

  for (size_t b = 0; b < nb; ++b) {
    if (members[b]) {
      for (size_t e = cfg.succ_offsets[b]; e < cfg.succ_offsets[b + 1]; ++e) {
        size_t ext = cfg.succ_blocks[e];
        if (members[ext])
          continue;
        if (cfg.block_label[ext] < 0) {
          if (cfg.pred_offsets[ext + 1] - cfg.pred_offsets[ext] != 1 ||
              cfg.pred_blocks[cfg.pred_offsets[ext]] != b) {
            peel_mb_reject(loop, "unlabeled-exit-pred");
            goto cleanup;
          }
          for (size_t i = cfg.block_start[ext]; i < cfg.block_end[ext]; ++i)
            if (work->data[i].op == NYIR_PHI) {
              peel_mb_reject(loop, "unlabeled-exit-phi");
              goto cleanup;
            }
          if (synth_exit_labels[ext] < 0)
            synth_exit_labels[ext] = next_label++;
        } else {
          for (size_t i = cfg.block_start[ext]; i < cfg.block_end[ext]; ++i) {
            const nyr_inst_t *in = &work->data[i];
            if (in->op != NYIR_PHI)
              continue;
            bool found = false;
            for (size_t q = 0; q < in->phi_incoming_len; ++q)
              if (in->phi_incoming[q].predecessor_label == cfg.block_label[b]) {
                found = true;
                break;
              }
            if (!found) {
              peel_mb_reject(loop, "exit-phi-missing");
              goto cleanup;
            }
          }
        }
      }
      continue;
    }
    for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
      const nyr_inst_t *in = &work->data[i];
      if (in->op == NYIR_PHI) {
        for (size_t q = 0; q < in->phi_incoming_len; ++q) {
          int64_t plbl = in->phi_incoming[q].predecessor_label;
          size_t pb = SIZE_MAX;
          for (size_t xb = 0; xb < nb; ++xb)
            if (plbl >= 0 && cfg.block_label[xb] == plbl) {
              pb = xb;
              break;
            }
          if (pb >= nb || !members[pb]) {
            int v = in->phi_incoming[q].value;
            if (v >= 0 && v < work->next_value && defs[v] >= 0 &&
                members[cfg.inst_block[(size_t)defs[v]]]) {
              peel_mb_reject(loop, "phi-escape");
              goto cleanup;
            }
          }
        }
        continue;
      }
      if (peel_mb_uses_loop_def(in, &cfg, defs, work->next_value, members)) {
        peel_mb_reject(loop, "direct-escape");
        goto cleanup;
      }
    }
  }

  /*
   * Verify preheader has clean rewiring shape into h.
   */
  bool pre_has_explicit_edge = false;
  for (size_t i = cfg.block_start[p]; i < cfg.block_end[p]; ++i) {
    const nyr_inst_t *in = &work->data[i];
    if ((in->op == NYIR_BR || in->op == NYIR_BR_IF) &&
        in->imm == cfg.block_label[h])
      pre_has_explicit_edge = true;
  }
  if (!pre_has_explicit_edge) {
    size_t end_p = cfg.block_end[p];
    while (end_p > cfg.block_start[p] && work->data[end_p - 1].op == NYIR_NOP)
      --end_p;
    if (end_p == cfg.block_start[p] || work->data[end_p - 1].op == NYIR_BR ||
        work->data[end_p - 1].op == NYIR_RET)
      goto cleanup;
  }

  const size_t value_count = (size_t)work->next_value;
  peeled_labels = malloc(K * nb * sizeof(*peeled_labels));
  phi_init = malloc(header_phi_count * sizeof(*phi_init));
  phi_next = malloc(header_phi_count * sizeof(*phi_next));
  cur_phi = malloc(header_phi_count * sizeof(*cur_phi));
  if (!peeled_labels || !phi_init || !phi_next || !cur_phi)
    goto cleanup;

  for (size_t k = 0; k < K; ++k) {
    maps[k] = malloc(value_count * sizeof(*maps[k]));
    if (!maps[k])
      goto cleanup;
    for (size_t v = 0; v < value_count; ++v)
      maps[k][v] = -1;
    for (size_t b = 0; b < nb; ++b)
      peeled_labels[k * nb + b] = members[b] ? next_label++ : -1;
  }

  size_t phi_idx = 0;
  for (size_t i = cfg.block_start[h]; i < cfg.block_end[h]; ++i) {
    const nyr_inst_t *in = &work->data[i];
    if (in->op != NYIR_PHI)
      continue;
    for (size_t q = 0; q < 2; ++q) {
      if (in->phi_incoming[q].predecessor_label == cfg.block_label[p])
        phi_init[phi_idx] = in->phi_incoming[q].value;
      if (in->phi_incoming[q].predecessor_label == cfg.block_label[l])
        phi_next[phi_idx] = in->phi_incoming[q].value;
    }
    cur_phi[phi_idx] = phi_init[phi_idx];
    ++phi_idx;
  }

  size_t raw_loop_insts = 0;
  for (size_t b = first_block; b <= last_block; ++b)
    if (members[b])
      raw_loop_insts += cfg.block_end[b] - cfg.block_start[b] + 2;
  const size_t clone_cap = K * raw_loop_insts + 8;
  if (peel_probe_mode) {
    ok = true;
    goto cleanup;
  }
  clones = calloc(clone_cap, sizeof(*clones));
  if (!clones)
    goto cleanup;

  for (size_t k = 0; k < K; ++k) {
    /*
     * Pre-allocate SSA value ids for all definitions inside members (handles
     * inner-loop PHI backedges in a single cloning pass).
     */
    for (size_t b = first_block; b <= last_block; ++b) {
      if (!members[b])
        continue;
      for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
        int dst = work->data[i].dst;
        if (dst >= 0 && (size_t)dst < value_count && maps[k][dst] < 0)
          maps[k][dst] = work->next_value++;
      }
    }

    for (size_t b = first_block; b <= last_block; ++b) {
      if (!members[b])
        continue;
      clones[clone_len++] = (nyr_inst_t){.op = NYIR_LABEL,
                                         .dst = -1,
                                         .a = -1,
                                         .b = -1,
                                         .c = -1,
                                         .d = -1,
                                         .e = -1,
                                         .f = -1,
                                         .imm = peeled_labels[k * nb + b]};
      size_t p_idx = 0;
      bool ended_explicit = false;
      size_t br_if_idx = SIZE_MAX;
      for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
        const nyr_inst_t *src = &work->data[i];
        if (src->op == NYIR_LABEL || src->op == NYIR_NOP)
          continue;
        if (b == h && src->op == NYIR_PHI) {
          nyr_inst_t cp = nyr_make_inst(NYIR_COPY, maps[k][src->dst],
                                        cur_phi[p_idx++], -1);
          cp.scalar_class = src->scalar_class;
          cp.debug = src->debug;
          clones[clone_len++] = cp;
          continue;
        }
        nyr_inst_t copy;
        if (!unswitch_copy_inst(src, &copy))
          goto cleanup;
        nyr_clear_derived_facts(&copy);
        if (copy.dst >= 0 && (size_t)copy.dst < value_count &&
            maps[k][copy.dst] >= 0)
          copy.dst = maps[k][copy.dst];
        int *ops[] = {&copy.a, &copy.b, &copy.c, &copy.d, &copy.e, &copy.f};
        for (size_t q = 0; q < sizeof(ops) / sizeof(*ops); ++q) {
          int v = *ops[q];
          if (v >= 0 && (size_t)v < value_count && maps[k][v] >= 0)
            *ops[q] = maps[k][v];
        }
        for (size_t q = 0; q < copy.extra_args_len; ++q) {
          int v = copy.extra_args[q];
          if (v >= 0 && (size_t)v < value_count && maps[k][v] >= 0)
            copy.extra_args[q] = maps[k][v];
        }
        for (size_t q = 0; q < copy.phi_incoming_len; ++q) {
          int64_t plbl = copy.phi_incoming[q].predecessor_label;
          size_t pb = SIZE_MAX;
          for (size_t xb = first_block; xb <= last_block; ++xb)
            if (members[xb] && plbl >= 0 && cfg.block_label[xb] == plbl) {
              pb = xb;
              break;
            }
          if (pb >= nb) {
            nyr_inst_discard(&copy);
            goto cleanup;
          }
          copy.phi_incoming[q].predecessor_label = peeled_labels[k * nb + pb];
          int v = copy.phi_incoming[q].value;
          if (v >= 0 && (size_t)v < value_count && maps[k][v] >= 0)
            copy.phi_incoming[q].value = maps[k][v];
        }
        if (copy.op == NYIR_BR || copy.op == NYIR_BR_IF) {
          size_t target = SIZE_MAX;
          for (size_t tb = 0; tb < nb; ++tb)
            if (src->imm >= 0 && cfg.block_label[tb] == src->imm) {
              target = tb;
              break;
            }
          if (target >= nb) {
            nyr_inst_discard(&copy);
            goto cleanup;
          }
          if (b == l && target == h)
            copy.imm = (k + 1 < K) ? peeled_labels[(k + 1) * nb + h]
                                   : cfg.block_label[h];
          else if (members[target])
            copy.imm = peeled_labels[k * nb + target];
          else
            copy.imm = cfg.block_label[target] >= 0 ? cfg.block_label[target]
                                                    : synth_exit_labels[target];
          if (copy.op == NYIR_BR)
            ended_explicit = true;
          else
            br_if_idx = i;
        } else if (copy.op == NYIR_RET) {
          ended_explicit = true;
        }
        clones[clone_len++] = copy;
      }

      if (!ended_explicit) {
        size_t ft = SIZE_MAX;
        if (br_if_idx != SIZE_MAX) {
          for (size_t e = cfg.succ_offsets[b]; e < cfg.succ_offsets[b + 1]; ++e) {
            size_t to = cfg.succ_blocks[e];
            if (cfg.block_label[to] != work->data[br_if_idx].imm) {
              ft = to;
              break;
            }
          }
        } else if (cfg.succ_offsets[b + 1] - cfg.succ_offsets[b] == 1) {
          ft = cfg.succ_blocks[cfg.succ_offsets[b]];
        }
        if (ft >= nb)
          goto cleanup;
        int64_t ft_lbl;
        if (b == l && ft == h)
          ft_lbl = (k + 1 < K) ? peeled_labels[(k + 1) * nb + h]
                               : cfg.block_label[h];
        else if (members[ft])
          ft_lbl = peeled_labels[k * nb + ft];
        else
          ft_lbl = cfg.block_label[ft] >= 0 ? cfg.block_label[ft]
                                            : synth_exit_labels[ft];
        if (ft_lbl < 0)
          goto cleanup;
        clones[clone_len++] = (nyr_inst_t){.op = NYIR_BR,
                                           .dst = -1,
                                           .a = -1,
                                           .b = -1,
                                           .c = -1,
                                           .d = -1,
                                           .e = -1,
                                           .f = -1,
                                           .imm = ft_lbl,
                                           .effects = NYIR_EFFECT_CONTROL};
      }
    }

    for (size_t j = 0; j < header_phi_count; ++j) {
      int nv = phi_next[j];
      cur_phi[j] = (nv >= 0 && (size_t)nv < value_count && maps[k][nv] >= 0)
                       ? maps[k][nv]
                       : nv;
    }
  }

  /*
   * Rebuild function: splice clones before header h, rewire preheader p,
   * add synthesized exit labels, update original h PHIs and side-exit PHIs.
   */
  size_t extra_synth = 0;
  for (size_t b = 0; b < nb; ++b)
    if (synth_exit_labels[b] >= 0)
      ++extra_synth;
  size_t rebuilt_cap = work->len + clone_len + extra_synth + 2;
  rebuilt = calloc(rebuilt_cap, sizeof(*rebuilt));
  if (!rebuilt)
    goto cleanup;

  size_t out = 0;
  bool clones_emitted = false;
  for (size_t i = 0; i < work->len; ++i) {
    size_t b = cfg.inst_block[i];
    if (!clones_emitted && i == cfg.block_start[h]) {
      memcpy(&rebuilt[out], clones, clone_len * sizeof(*clones));
      out += clone_len;
      clones_emitted = true;
    }
    if (synth_exit_labels[b] >= 0 && i == cfg.block_start[b]) {
      rebuilt[out++] = (nyr_inst_t){.op = NYIR_LABEL,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = synth_exit_labels[b]};
    }
    nyr_inst_t moved = work->data[i];
    if (b == p && (moved.op == NYIR_BR || moved.op == NYIR_BR_IF) &&
        moved.imm == cfg.block_label[h]) {
      moved.imm = peeled_labels[0 * nb + h];
    }
    if (b == h && moved.op == NYIR_PHI) {
      size_t idx_p = 0;
      for (size_t ii = cfg.block_start[h]; ii < i; ++ii)
        if (work->data[ii].op == NYIR_PHI)
          ++idx_p;
      for (size_t q = 0; q < moved.phi_incoming_len; ++q) {
        if (moved.phi_incoming[q].predecessor_label == cfg.block_label[p]) {
          moved.phi_incoming[q].predecessor_label =
              peeled_labels[(K - 1) * nb + l];
          moved.phi_incoming[q].value = cur_phi[idx_p];
          break;
        }
      }
    }
    if (!members[b] && moved.op == NYIR_PHI && moved.phi_incoming_len > 0) {
      size_t extra_in = 0;
      for (size_t q = 0; q < moved.phi_incoming_len; ++q) {
        int64_t plbl = moved.phi_incoming[q].predecessor_label;
        for (size_t pb = first_block; pb <= last_block; ++pb)
          if (members[pb] && plbl >= 0 && cfg.block_label[pb] == plbl) {
            extra_in += K;
            break;
          }
      }
      if (extra_in > 0) {
        size_t orig_len = moved.phi_incoming_len;
        nyr_phi_incoming_t *grown = realloc(
            moved.phi_incoming, (orig_len + extra_in) * sizeof(*grown));
        if (!grown) {
          rebuilt[out++] = moved;
          for (size_t r = i + 1; r < work->len; ++r)
            rebuilt[out++] = work->data[r];
          free(work->data);
          work->data = rebuilt;
          work->len = out;
          work->cap = out;
          rebuilt = NULL;
          clones_transferred = true;
          goto cleanup;
        }
        moved.phi_incoming = grown;
        for (size_t q = 0; q < orig_len; ++q) {
          int64_t plbl = moved.phi_incoming[q].predecessor_label;
          int orig_v = moved.phi_incoming[q].value;
          size_t match_pb = SIZE_MAX;
          for (size_t pb = first_block; pb <= last_block; ++pb)
            if (members[pb] && plbl >= 0 && cfg.block_label[pb] == plbl) {
              match_pb = pb;
              break;
            }
          if (match_pb >= nb)
            continue;
          for (size_t k = 0; k < K; ++k) {
            int mv = (orig_v >= 0 && (size_t)orig_v < value_count &&
                      maps[k][orig_v] >= 0)
                         ? maps[k][orig_v]
                         : orig_v;
            moved.phi_incoming[moved.phi_incoming_len++] =
                (nyr_phi_incoming_t){
                    .predecessor_label = peeled_labels[k * nb + match_pb],
                    .value = mv};
          }
        }
      }
    }
    rebuilt[out++] = moved;
    if (!pre_has_explicit_edge && b == p && i + 1 == cfg.block_end[p]) {
      rebuilt[out++] = (nyr_inst_t){.op = NYIR_BR,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = peeled_labels[0 * nb + h],
                                    .effects = NYIR_EFFECT_CONTROL};
    }
  }
  if (!clones_emitted || out > rebuilt_cap)
    goto cleanup;

  free(work->data);
  work->data = rebuilt;
  work->len = out;
  work->cap = out;
  rebuilt = NULL;
  clones_transferred = true;

  char err[256] = {0};
  nyr_func_t probe = {0};
  if (nyr_ir_verify(work, err, sizeof(err))) {
    if (nyr_ir_func_clone(work, &probe)) {
      if (nyr_const_fold(&probe) && nyr_ir_verify(&probe, err, sizeof(err)))
        ok = true;
      else
        peel_mb_reject(loop, err[0] ? err : "probe-verify");
      nyr_ir_func_free(&probe);
    }
  } else {
    peel_mb_reject(loop, err[0] ? err : "verify");
  }

cleanup:
  if (!ok && !clones_transferred && clones)
    for (size_t i = 0; i < clone_len; ++i)
      nyr_inst_discard(&clones[i]);
  free(clones);
  free(rebuilt);
  free(peeled_labels);
  free(synth_exit_labels);
  free(maps[0]);
  free(maps[1]);
  free(phi_init);
  free(phi_next);
  free(cur_phi);
  free(defs);
  free(members);
  nyr_cfg_free(&cfg);
  return ok;
}

bool nyr_loop_peel(nyr_func_t *f) {
  if (!f || f->len == 0)
    return true;

  /*
   * Analyze the immutable source once.  Each candidate gets its own clone so
   * a rejected peel can never leak fresh SSA ids or partially rewritten PHIs
   * into the next candidate.
   */
  nyr_scev_info_t info = {0};
  if (!nyr_scev_analyze(f, &info))
    return false;

  for (size_t i = 0; i < info.count; ++i) {
    const nyr_scev_loop_t *loop = &info.loops[i];
    if (!loop->trip_count_known || loop->trip_count == 0 ||
        loop->limit_value < 0)
      continue;

    if (!peel_probe_disabled()) {
      peel_probe_mode = true;
      bool pass = peel_try_one(f, loop);
      peel_probe_mode = false;
      if (!pass)
        continue;
    }
    nyr_func_t candidate = {0};
    if (!nyr_ir_func_clone(f, &candidate)) {
      nyr_scev_free(&info);
      return false;
    }
    if (peel_try_one(&candidate, loop)) {
      char err[256] = {0};
      if (nyr_ir_verify(&candidate, err, sizeof(err))) {
        nyr_func_replace(f, &candidate);
        nyr_scev_free(&info);
        return true;
      }
    }
    nyr_ir_func_free(&candidate);
  }

  static _Atomic int no_mbp_cached = -1;
  int no_mbp = atomic_load_explicit(&no_mbp_cached, memory_order_relaxed);
  if (no_mbp < 0) {
    no_mbp = getenv("NYTRIX_NO_MULTI_BLOCK_PEEL") != NULL ? 1 : 0;
    atomic_store_explicit(&no_mbp_cached, no_mbp, memory_order_relaxed);
  }
  if (!no_mbp) {
    for (size_t i = 0; i < info.count; ++i) {
      const nyr_scev_loop_t *loop = &info.loops[i];
      if (!peel_probe_disabled()) {
        peel_probe_mode = true;
        bool pass = peel_multiblock_try_one(f, loop);
        peel_probe_mode = false;
        if (!pass)
          continue;
      }
      nyr_func_t candidate = {0};
      if (!nyr_ir_func_clone(f, &candidate)) {
        nyr_scev_free(&info);
        return false;
      }
      if (peel_multiblock_try_one(&candidate, loop)) {
        nyr_func_replace(f, &candidate);
        nyr_scev_free(&info);
        return true;
      }
      nyr_ir_func_free(&candidate);
    }
  }

  nyr_scev_free(&info);
  return true;
}

/*
 * Conservative loop predication for empty integer diamonds.
 *
 * Convert a loop-local control-only diamond selecting two already-computed
 * i64 values into wrapping arithmetic:
 *
 *   result = false_value + condition * (true_value - false_value)
 *
 * The transform is deliberately general (it is not a vector-tail guard), but
 * only fires when both arms contain no executable instruction other than their
 * branch to the same merge, both selected values dominate the condition, and
 * the condition is verifier-proven boolean.  Nothing is speculated and NyIR's
 * wrapping integer semantics make the select identity exact.
 */

typedef struct {
  int64_t target;
  int64_t local;
  int value;
} predicated_arm_t;

/*
 * Frontend conditionals commonly materialize their result through one local
 * even after mem2reg.  Accept exactly COPY*; STORE_LOCAL; BR and resolve the
 * copied value back to a definition that dominates the diamond.
 */
static bool parse_store_arm(const nyr_func_t *f, const nyr_cfg_t *cfg,
                            const int *defs, size_t block,
                            predicated_arm_t *arm) {
  if (!f || !cfg || !defs || !arm || block >= cfg->block_count)
    return false;
  *arm = (predicated_arm_t){.target = -1, .local = -1, .value = -1};
  bool saw_store = false, saw_branch = false;
  for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL || in->op == NYIR_NOP || in->op == NYIR_COPY)
      continue;
    if (in->op == NYIR_STORE_LOCAL && !saw_store && !saw_branch) {
      saw_store = true;
      arm->local = in->imm;
      arm->value = in->a;
      continue;
    }
    if (in->op == NYIR_BR && saw_store && !saw_branch) {
      saw_branch = true;
      arm->target = in->imm;
      continue;
    }
    return false;
  }
  while (arm->value >= 0 && arm->value < f->next_value &&
         defs[arm->value] >= 0 && f->data[defs[arm->value]].op == NYIR_COPY)
    arm->value = f->data[defs[arm->value]].a;
  if (saw_store && !saw_branch && block + 1 < cfg->block_count) {
    arm->target = cfg->block_label[block + 1];
    saw_branch = true;
  }
  return saw_store && saw_branch;
}

static size_t skip_branch_trampoline(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                     size_t block) {
  if (!f || !cfg || block >= cfg->block_count)
    return block;
  int64_t target = -1;
  for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
    if (f->data[i].op == NYIR_LABEL || f->data[i].op == NYIR_NOP)
      continue;
    if (f->data[i].op == NYIR_BR && target < 0) {
      target = f->data[i].imm;
      continue;
    }
    return block;
  }
  if (target < 0)
    return block;
  for (size_t b = 0; b < cfg->block_count; ++b)
    if (cfg->block_label[b] == target)
      return b;
  return block;
}

static bool bool_condition(const nyr_func_t *f, const int *defs, int value) {
  if (!f || !defs || value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  const nyr_inst_t *def = &f->data[defs[value]];
  return def->op == NYIR_CMP_I64 ||
         (def->range.has_min && def->range.has_max && def->range.min >= 0 &&
          def->range.max <= 1);
}

static bool value_dominates_block(const nyr_cfg_t *cfg, const int *defs,
                                  int value, size_t block) {
  return value >= 0 && defs[value] >= 0 &&
         nyr_cfg_dominates(cfg, cfg->inst_block[(size_t)defs[value]], block);
}

static bool replace_with_five(nyr_func_t *f, size_t at,
                              const nyr_inst_t replacement[5]) {
  if (!nir_ensure_inst_space(f, 4))
    return false;
  memmove(&f->data[at + 5], &f->data[at + 1],
          (f->len - at - 1) * sizeof(*f->data));
  memcpy(&f->data[at], replacement, 5 * sizeof(*replacement));
  f->len += 4;
  return true;
}

bool nyr_loop_predication(nyr_func_t *f) {
  if (!f || f->next_value <= 0)
    return true;
  nyr_cfg_t cfg = {0};
  int *defs = nyr_build_defs(f);
  if (!defs || !nyr_cfg_build(f, &cfg)) {
    free(defs);
    nyr_cfg_free(&cfg);
    return false;
  }

  bool *loop_member = calloc(cfg.block_count, sizeof(*loop_member));
  bool *natural = calloc(cfg.block_count, sizeof(*natural));
  if (!loop_member || !natural) {
    free(loop_member);
    free(natural);
    nyr_cfg_free(&cfg);
    free(defs);
    return false;
  }
  for (size_t latch = 0; latch < cfg.block_count; ++latch) {
    for (size_t edge = cfg.succ_offsets[latch];
         edge < cfg.succ_offsets[latch + 1]; ++edge) {
      size_t header = cfg.succ_blocks[edge];
      if (!nyr_cfg_is_backedge(&cfg, latch, header))
        continue;
      if (!nyr_cfg_natural_loop_blocks(&cfg, latch, header, natural,
                                       cfg.block_count)) {
        free(loop_member);
        free(natural);
        nyr_cfg_free(&cfg);
        free(defs);
        return false;
      }
      for (size_t block = 0; block < cfg.block_count; ++block)
        loop_member[block] = loop_member[block] || natural[block];
    }
  }

  for (size_t head = 0; head < cfg.block_count; ++head) {
    if (!loop_member[head])
      continue;
    size_t end = cfg.block_end[head];
    while (end > cfg.block_start[head] && f->data[end - 1].op == NYIR_NOP)
      --end;
    if (end == cfg.block_start[head] || f->data[end - 1].op != NYIR_BR_IF)
      continue;
    size_t br_i = end - 1;
    nyr_inst_t *br = &f->data[br_i];
    if (!bool_condition(f, defs, br->a))
      continue;

    size_t true_block = SIZE_MAX;
    for (size_t b = 0; b < cfg.block_count; ++b)
      if (cfg.block_label[b] == br->imm)
        true_block = b;
    size_t false_block = head + 1;
    if (true_block == SIZE_MAX || false_block >= cfg.block_count)
      continue;
    false_block = skip_branch_trampoline(f, &cfg, false_block);
    if (true_block == false_block)
      continue;
    predicated_arm_t true_arm, false_arm;
    if (!parse_store_arm(f, &cfg, defs, true_block, &true_arm) ||
        !parse_store_arm(f, &cfg, defs, false_block, &false_arm) ||
        true_arm.target != false_arm.target ||
        true_arm.local != false_arm.local || true_arm.local < 0 ||
        !value_dominates_block(&cfg, defs, true_arm.value, head) ||
        !value_dominates_block(&cfg, defs, false_arm.value, head))
      continue;

    int sub = f->next_value++;
    int mul = f->next_value++;
    int result = f->next_value++;
    nyr_debug_loc_t debug = br->debug;
    nyr_inst_t replacement[5] = {{.op = NYIR_SUB_I64,
                                  .dst = sub,
                                  .a = true_arm.value,
                                  .b = false_arm.value,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .debug = debug},
                                 {.op = NYIR_MUL_I64,
                                  .dst = mul,
                                  .a = br->a,
                                  .b = sub,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .debug = debug},
                                 {.op = NYIR_ADD_I64,
                                  .dst = result,
                                  .a = false_arm.value,
                                  .b = mul,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .debug = debug},
                                 {.op = NYIR_STORE_LOCAL,
                                  .dst = -1,
                                  .a = result,
                                  .b = -1,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .imm = true_arm.local,
                                  .debug = debug},
                                 {.op = NYIR_BR,
                                  .dst = -1,
                                  .a = -1,
                                  .b = -1,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .imm = true_arm.target,
                                  .debug = debug}};
    if (!replace_with_five(f, br_i, replacement)) {
      free(loop_member);
      free(natural);
      nyr_cfg_free(&cfg);
      free(defs);
      return false;
    }
    nyr_refresh_metadata(f);
    free(loop_member);
    free(natural);
    nyr_cfg_free(&cfg);
    free(defs);
    return true;
  }
  free(loop_member);
  free(natural);
  nyr_cfg_free(&cfg);
  free(defs);
  return true;
}

/*
 * The current NyIR loop representation is already rotated at its latch.
 * Removing a branch whose target is the following label is locally
 * equivalent, but it changes block boundaries in a way that has exposed an
 * O3 miscompile in later loop transforms. Keep this pass conservative until
 * those transforms can consume an explicitly rebuilt CFG here.
 */
bool nyr_loop_rotate(nyr_func_t *f) {
  (void)f;
  return true;
}

/*
 * A last-iteration reduction is valid only for a pure loop whose carried
 * values are overwritten from the induction variable and loop-invariant
 * inputs on every iteration. Replacing the induction variable's preheader
 * value with its statically proven final iteration value then executes the
 * same final body state once, while preserving the original exit value.
 *
 * This is intentionally a narrow integer transform. Unknown effects,
 * trapping operations, memory, local writes, early exits, and dependencies on
 * prior carried values all leave the loop untouched.
 */
static bool last_overwrite_pure_opcode(nyr_op_t op) {
  switch (op) {
  case NYIR_NOP:
  case NYIR_CONST_I64:
  case NYIR_COPY:
  case NYIR_PHI:
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_MUL_I64:
  case NYIR_AND_I64:
  case NYIR_OR_I64:
  case NYIR_XOR_I64:
  case NYIR_SHL_I64:
  case NYIR_SAR_I64:
  case NYIR_ROR_I64:
  case NYIR_CMP_I64:
  case NYIR_LABEL:
  case NYIR_LOAD_LOCAL:
  case NYIR_BR:
  case NYIR_BR_IF:
  case NYIR_SELECT_I64:
  case NYIR_ROR32_I64:
  case NYIR_BSWAP_I64:
  case NYIR_BSWAP32_I64:
    return true;
  default:
    return false;
  }
}

static bool last_overwrite_value_depends_only_on_iv(const nyr_func_t *f,
                                                    const int *defs,
                                                    const nyr_cfg_t *cfg,
                                                    const bool *in_loop,
                                                    const bool *carried, int iv,
                                                    int value, uint8_t *state) {
  if (value < 0 || value >= f->next_value)
    return false;
  if (value == iv)
    return true;
  if (carried[value])
    return false;
  if (defs[value] < 0)
    return false;
  size_t def_index = (size_t)defs[value];
  if (def_index >= f->len || cfg->inst_block[def_index] >= cfg->block_count)
    return false;
  if (!in_loop[cfg->inst_block[def_index]])
    return true;
  if (state[value] == 1)
    return false;
  if (state[value] == 2)
    return true;
  if (state[value] == 3)
    return false;

  const nyr_inst_t *in = &f->data[def_index];
  if (in->op == NYIR_LOAD_LOCAL)
    return true;
  if (!last_overwrite_pure_opcode(in->op)) {
    state[value] = 3;
    return false;
  }
  state[value] = 1;
  bool ok = true;
  if (in->op == NYIR_PHI) {
    for (size_t k = 0; k < in->phi_incoming_len && ok; ++k)
      ok = last_overwrite_value_depends_only_on_iv(
          f, defs, cfg, in_loop, carried, iv, in->phi_incoming[k].value, state);
  } else {
    const int operands[] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < sizeof(operands) / sizeof(operands[0]) && ok; ++k) {
      if (operands[k] >= 0)
        ok = last_overwrite_value_depends_only_on_iv(
            f, defs, cfg, in_loop, carried, iv, operands[k], state);
    }
  }
  state[value] = ok ? 2 : 3;
  return ok;
}

static bool last_overwrite_phi_input(const nyr_inst_t *phi, int64_t label,
                                     int *value) {
  if (!phi || phi->op != NYIR_PHI || !value)
    return false;
  bool found = false;
  for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
    if (phi->phi_incoming[k].predecessor_label != label)
      continue;
    if (found)
      return false;
    *value = phi->phi_incoming[k].value;
    found = true;
  }
  return found;
}

static void last_overwrite_replace_outside_uses(nyr_func_t *f,
                                                const nyr_cfg_t *cfg,
                                                const bool *in_loop, int from,
                                                int to) {
  for (size_t i = 0; i < f->len; ++i) {
    size_t block = cfg->inst_block[i];
    if (block >= cfg->block_count || in_loop[block])
      continue;
    nyr_inst_t *in = &f->data[i];
    int *operands[] = {&in->a, &in->b, &in->c, &in->d, &in->e, &in->f};
    for (size_t k = 0; k < sizeof(operands) / sizeof(operands[0]); ++k)
      if (*operands[k] == from)
        *operands[k] = to;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].value == from)
        in->phi_incoming[k].value = to;
  }
}

/*
 * The header runs once more than the body. A value it computes (not a phi or a
 * constant) and that is read after the loop takes its final value in that extra
 * run, which the one-trip rewrite does not perform.
 * NYTRIX_NO_LAST_OVERWRITE_HEADER_CHECK=1 restores the old (wrong) behaviour.
 */
static bool last_overwrite_header_value_escapes(const nyr_func_t *f,
                                                const nyr_cfg_t *cfg,
                                                const bool *in_loop,
                                                size_t header) {
  static _Atomic int no_low_hc_cached = -1;
  int no_low_hc = atomic_load_explicit(&no_low_hc_cached, memory_order_relaxed);
  if (no_low_hc < 0) {
    const char *env = getenv("NYTRIX_NO_LAST_OVERWRITE_HEADER_CHECK");
    no_low_hc = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
    atomic_store_explicit(&no_low_hc_cached, no_low_hc, memory_order_relaxed);
  }
  if (no_low_hc)
    return false;
  bool *computed = calloc((size_t)f->next_value, sizeof(*computed));
  if (!computed)
    return true;
  for (size_t i = cfg->block_start[header]; i < cfg->block_end[header]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_PHI && in->op != NYIR_CONST_I64 && in->dst >= 0 &&
        in->dst < f->next_value)
      computed[in->dst] = true;
  }
#define ESCAPED(v) ((v) >= 0 && (v) < f->next_value && computed[(v)])
  bool escapes = false;
  for (size_t i = 0; i < f->len && !escapes; ++i) {
    size_t block = cfg->inst_block[i];
    if (block < cfg->block_count && in_loop[block])
      continue;
    const nyr_inst_t *in = &f->data[i];
    escapes = ESCAPED(in->a) || ESCAPED(in->b) || ESCAPED(in->c) ||
              ESCAPED(in->d) || ESCAPED(in->e) || ESCAPED(in->f);
    for (size_t k = 0; k < in->extra_args_len && !escapes; ++k)
      escapes = ESCAPED(in->extra_args[k]);
    for (size_t k = 0; k < in->phi_incoming_len && !escapes; ++k)
      escapes = ESCAPED(in->phi_incoming[k].value);
  }
#undef ESCAPED
  free(computed);
  return escapes;
}

static bool last_overwrite_try_loop(nyr_func_t *f, const nyr_cfg_t *cfg,
                                    const int *defs,
                                    const nyr_scev_loop_t *loop,
                                    bool *in_loop) {
#define LAST_OVERWRITE_REJECT(reason)                                          \
  do {                                                                         \
    ny_dbg_heuristic_event("LOOP_LAST_OVERWRITE",                              \
                           "decision=reject header=L%lld reason=%s",           \
                           (long long)loop->header_label, reason);             \
    return false;                                                              \
  } while (0)
  ny_dbg_heuristic_event(
      "LOOP_LAST_OVERWRITE",
      "candidate header=L%lld trip-known=%d trips=%llu step=%lld",
      (long long)loop->header_label, loop->trip_count_known,
      (unsigned long long)loop->trip_count, (long long)loop->step);
  if (!loop->init_is_const || !loop->trip_count_known || loop->trip_count < 2 ||
      loop->step == 0 || loop->header_block >= cfg->block_count ||
      loop->latch_block >= cfg->block_count ||
      loop->preheader_block >= cfg->block_count || loop->iv < 0 ||
      loop->iv >= f->next_value ||
      !nyr_cfg_natural_loop_blocks(cfg, loop->latch_block, loop->header_block,
                                   in_loop, cfg->block_count))
    LAST_OVERWRITE_REJECT("unsupported-or-unknown-trip-count");

  /*
   * A known SCEV trip count is useful only when the final iteration and the
   * post-loop IV are representable in the language's wrapping i64 domain.
   */
  ny_i128 last_wide =
      (ny_i128)loop->init + (ny_i128)(loop->trip_count - 1u) * loop->step;
  ny_i128 exit_wide = last_wide + loop->step;
  if (last_wide < INT64_MIN || last_wide > INT64_MAX || exit_wide < INT64_MIN ||
      exit_wide > INT64_MAX)
    LAST_OVERWRITE_REJECT("final-induction-overflow");
  int64_t last = (int64_t)last_wide;

  /*
   * The SCEV loop must have one preheader and one backedge, and no early
   * exits. Otherwise the final body execution is not necessarily observable.
   */
  size_t header_backedges = 0;
  size_t header_exits = 0;
  for (size_t block = 0; block < cfg->block_count; ++block) {
    if (!in_loop[block])
      continue;
    for (size_t e = cfg->succ_offsets[block]; e < cfg->succ_offsets[block + 1];
         ++e) {
      size_t succ = cfg->succ_blocks[e];
      if (succ == loop->header_block) {
        if (block != loop->latch_block)
          LAST_OVERWRITE_REJECT("multiple-or-noncanonical-loop-edge");
        ++header_backedges;
      } else if (!in_loop[succ] && block != loop->header_block) {
        LAST_OVERWRITE_REJECT("early-exit-from-loop-body");
      } else if (block == loop->header_block && !in_loop[succ]) {
        ++header_exits;
      }
    }
    for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (!last_overwrite_pure_opcode(in->op))
        LAST_OVERWRITE_REJECT("body-contains-unsupported-opcode");
      unsigned effects = nyr_effective_effects(in);
      if (effects & ~(NYIR_EFFECT_READ_LOCAL | NYIR_EFFECT_CONTROL))
        LAST_OVERWRITE_REJECT("body-has-unmodeled-effects");
    }
  }
  if (header_backedges != 1 || header_exits != 1)
    LAST_OVERWRITE_REJECT("loop-needs-one-backedge-and-one-exit");

  /*
   * Collapse the one remaining trip as well as setting the final IV. The
   * canonical header has an explicit body branch and an explicit exit branch;
   * the loop exit must have no alternate predecessors or PHIs to repair.
   */
  size_t header_body_branch = SIZE_MAX;
  size_t header_exit_branch = SIZE_MAX;
  size_t header_exit_bridge = SIZE_MAX;
  size_t bridge_exit_branch = SIZE_MAX;
  size_t exit_block = SIZE_MAX;
  int64_t body_label = -1;
  int64_t exit_label = -1;
  for (size_t e = cfg->succ_offsets[loop->header_block];
       e < cfg->succ_offsets[loop->header_block + 1]; ++e) {
    size_t succ = cfg->succ_blocks[e];
    if (in_loop[succ]) {
      body_label = cfg->block_label[succ];
    } else if (cfg->block_label[succ] >= 0) {
      exit_label = cfg->block_label[succ];
      exit_block = succ;
    } else {
      header_exit_bridge = succ;
    }
  }
  if (exit_label < 0 && header_exit_bridge < cfg->block_count) {
    bool bridge_ok = true;
    for (size_t i = cfg->block_start[header_exit_bridge];
         i < cfg->block_end[header_exit_bridge]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_NOP)
        continue;
      if (in->op == NYIR_BR && bridge_exit_branch == SIZE_MAX) {
        bridge_exit_branch = i;
        exit_label = in->imm;
        continue;
      }
      bridge_ok = false;
      break;
    }
    if (!bridge_ok || bridge_exit_branch == SIZE_MAX ||
        cfg->succ_offsets[header_exit_bridge + 1] -
                cfg->succ_offsets[header_exit_bridge] !=
            1)
      LAST_OVERWRITE_REJECT("fallthrough-exit-bridge-not-trivial");
    for (size_t b = 0; b < cfg->block_count; ++b)
      if (cfg->block_label[b] == exit_label) {
        exit_block = b;
        break;
      }
  }
  if (body_label < 0 || exit_label < 0 || exit_block >= cfg->block_count) {
    ny_dbg_heuristic_event(
        "LOOP_LAST_OVERWRITE",
        "decision=reject header=L%lld reason=unlabeled-header-successor "
        "body=L%lld exit=L%lld",
        (long long)loop->header_label, (long long)body_label,
        (long long)exit_label);
    return false;
  }
  for (size_t i = cfg->block_start[loop->header_block];
       i < cfg->block_end[loop->header_block]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_BR_IF && in->imm == body_label)
      header_body_branch = i;
    else if (in->op == NYIR_BR && in->imm == exit_label)
      header_exit_branch = i;
  }
  if (header_body_branch == SIZE_MAX ||
      (header_exit_bridge >= cfg->block_count &&
       header_exit_branch == SIZE_MAX)) {
    ny_dbg_heuristic_event(
        "LOOP_LAST_OVERWRITE",
        "decision=reject header=L%lld reason=header-branch-target-mismatch "
        "body=L%lld exit=L%lld body-branch=%zu exit-branch=%zu",
        (long long)loop->header_label, (long long)body_label,
        (long long)exit_label, header_body_branch, header_exit_branch);
    return false;
  }
  if (exit_block == SIZE_MAX)
    LAST_OVERWRITE_REJECT("header-exit-block-missing");
  size_t expected_exit_pred = header_exit_bridge < cfg->block_count
                                  ? header_exit_bridge
                                  : loop->header_block;
  if (cfg->pred_offsets[exit_block + 1] - cfg->pred_offsets[exit_block] != 1 ||
      cfg->pred_blocks[cfg->pred_offsets[exit_block]] != expected_exit_pred)
    LAST_OVERWRITE_REJECT("header-exit-has-alternate-predecessor");
  if (header_exit_bridge < cfg->block_count &&
      (cfg->pred_offsets[header_exit_bridge + 1] -
               cfg->pred_offsets[header_exit_bridge] !=
           1 ||
       cfg->pred_blocks[cfg->pred_offsets[header_exit_bridge]] !=
           loop->header_block))
    LAST_OVERWRITE_REJECT("fallthrough-exit-bridge-has-alternate-predecessor");
  for (size_t i = cfg->block_start[exit_block]; i < cfg->block_end[exit_block];
       ++i)
    if (f->data[i].op == NYIR_PHI)
      LAST_OVERWRITE_REJECT("exit-phi-needs-edge-repair");

  if (last_overwrite_header_value_escapes(f, cfg, in_loop, loop->header_block))
    LAST_OVERWRITE_REJECT("header-value-read-after-loop");

  size_t latch_branch = SIZE_MAX;
  for (size_t i = cfg->block_start[loop->latch_block];
       i < cfg->block_end[loop->latch_block]; ++i)
    if (cfg->inst_block[i] == loop->latch_block && f->data[i].op == NYIR_BR &&
        f->data[i].imm == loop->header_label)
      latch_branch = i;
  if (latch_branch == SIZE_MAX)
    LAST_OVERWRITE_REJECT("latch-needs-direct-header-branch");

  int64_t preheader_label = cfg->block_label[loop->preheader_block];
  int64_t latch_label = cfg->block_label[loop->latch_block];
  bool *carried = calloc((size_t)f->next_value, sizeof(*carried));
  uint8_t *state = calloc((size_t)f->next_value, sizeof(*state));
  if (!carried || !state) {
    free(carried);
    free(state);
    ny_dbg_heuristic_event(
        "LOOP_LAST_OVERWRITE",
        "decision=reject header=L%lld reason=analysis-allocation-failed",
        (long long)loop->header_label);
    return false;
  }
  size_t iv_phi_index = SIZE_MAX;
  size_t iv_init_incoming_index = SIZE_MAX;
  size_t iv_backedge_incoming_index = SIZE_MAX;
  int iv_next = -1;
  int iv_init = -1;
  size_t non_iv_phis = 0;
  bool valid = true;
  for (size_t i = cfg->block_start[loop->header_block];
       i < cfg->block_end[loop->header_block]; ++i) {
    const nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    int init = -1, next = -1;
    if (phi->dst < 0 || phi->dst >= f->next_value ||
        phi->phi_incoming_len != 2 ||
        !last_overwrite_phi_input(phi, preheader_label, &init) ||
        !last_overwrite_phi_input(phi, latch_label, &next)) {
      valid = false;
      break;
    }
    if (phi->dst == loop->iv) {
      iv_phi_index = i;
      iv_init = init;
      iv_next = next;
      for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
        if (phi->phi_incoming[k].predecessor_label == preheader_label)
          iv_init_incoming_index = k;
        if (phi->phi_incoming[k].predecessor_label == latch_label)
          iv_backedge_incoming_index = k;
      }
      continue;
    }
    carried[phi->dst] = true;
    ++non_iv_phis;
  }
  if (!valid || iv_phi_index == SIZE_MAX ||
      iv_init_incoming_index == SIZE_MAX ||
      iv_backedge_incoming_index == SIZE_MAX || non_iv_phis == 0 ||
      iv_init < 0 || iv_next < 0) {
    free(carried);
    free(state);
    LAST_OVERWRITE_REJECT("header-phi-contract");
  }
  /*
   * Every carried result must be fully overwritten from the final IV and
   * invariant inputs. A reduction such as acc += iv fails this dependency
   * check and retains its original iteration count.
   */
  for (size_t i = cfg->block_start[loop->header_block];
       i < cfg->block_end[loop->header_block] && valid; ++i) {
    const nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI || phi->dst == loop->iv)
      continue;
    int next = -1;
    valid = last_overwrite_phi_input(phi, latch_label, &next);
    memset(state, 0, (size_t)f->next_value * sizeof(*state));
    if (valid)
      valid = last_overwrite_value_depends_only_on_iv(
          f, defs, cfg, in_loop, carried, loop->iv, next, state);
  }
  /*
   * Branch choices may depend on the IV and invariant values, but not on a
   * previous iteration's carried state. The header's own trip guard is the
   * one exception.
   */
  for (size_t block = 0; block < cfg->block_count && valid; ++block) {
    if (!in_loop[block] || block == loop->header_block)
      continue;
    for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op != NYIR_BR_IF)
        continue;
      memset(state, 0, (size_t)f->next_value * sizeof(*state));
      if (!last_overwrite_value_depends_only_on_iv(
              f, defs, cfg, in_loop, carried, loop->iv, in->a, state)) {
        valid = false;
        break;
      }
    }
  }
  /*
   * Validate every edge we will edit before changing any instruction. Keep
   * the rewrite atomic: a malformed or unexpectedly changed PHI must reject
   * the candidate while the original function is still intact.
   */
  for (size_t i = cfg->block_start[loop->header_block];
       i < cfg->block_end[loop->header_block] && valid; ++i) {
    const nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    size_t init_index = SIZE_MAX, backedge_index = SIZE_MAX;
    int next_value = -1;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      if (phi->phi_incoming[k].predecessor_label == preheader_label) {
        init_index = k;
      } else if (phi->phi_incoming[k].predecessor_label == latch_label) {
        backedge_index = k;
        next_value = phi->phi_incoming[k].value;
      }
    }
    valid = init_index != SIZE_MAX && backedge_index != SIZE_MAX &&
            next_value >= 0 && next_value < f->next_value;
  }
  size_t dead_header_compare = SIZE_MAX;
  nyr_use_def_t uses = {0};
  if (valid && nyr_build_use_def(f, &uses)) {
    int condition = f->data[header_body_branch].a;
    if (condition >= 0 && (size_t)condition < uses.value_count &&
        defs[condition] >= 0) {
      size_t begin = uses.offsets[condition];
      size_t end = uses.offsets[condition + 1];
      const nyr_inst_t *cmp = &f->data[defs[condition]];
      if (end - begin == 1 && uses.users[begin] == header_body_branch &&
          (cmp->op == NYIR_CMP_I64 || cmp->op == NYIR_CMP_F64 ||
           cmp->op == NYIR_CMP_F32) &&
          nyr_inst_effects(cmp) == NYIR_EFFECT_NONE)
        dead_header_compare = (size_t)defs[condition];
    }
  }
  nyr_use_def_free(&uses);
  free(carried);
  free(state);
  if (!valid)
    LAST_OVERWRITE_REJECT("carried-value-or-branch-depends-on-prior-state");

  /*
   * Insert a fresh final-IV constant immediately before the preheader branch
   * so it dominates the header and does not mutate a potentially shared
   * initializer constant.
   */
  size_t insertion = SIZE_MAX;
  for (size_t i = 0; i < f->len; ++i) {
    size_t block = cfg->inst_block[i];
    if (block < cfg->block_count && block != loop->latch_block &&
        f->data[i].op == NYIR_BR && f->data[i].imm == loop->header_label) {
      insertion = i;
      break;
    }
  }
  if (insertion == SIZE_MAX) {
    /*
     * A preheader may reach the header by fallthrough. Put the constant
     * before the header label so it executes on that edge and dominates the
     * header's PHIs.
     */
    for (size_t i = 0; i < f->len; ++i) {
      if (f->data[i].op == NYIR_LABEL && f->data[i].imm == loop->header_label) {
        insertion = i;
        break;
      }
    }
  }
  if (insertion == SIZE_MAX || !nir_ensure_inst_space(f, 1))
    LAST_OVERWRITE_REJECT("preheader-not-rewritable");

  const nyr_inst_t *iv_phi = &f->data[iv_phi_index];
  int fresh = f->next_value++;
  nyr_inst_t init = {
      .op = NYIR_CONST_I64,
      .dst = fresh,
      .a = -1,
      .b = -1,
      .c = -1,
      .d = -1,
      .e = -1,
      .f = -1,
      .imm = last,
      .effects = NYIR_EFFECT_NONE,
      .scalar_class = iv_phi->scalar_class,
      .semantic_ownership = iv_phi->semantic_ownership,
      .semantic_mutable = iv_phi->semantic_mutable,
      .range = {.has_min = true, .has_max = true, .min = last, .max = last}};
  if (defs[iv_init] >= 0)
    init.debug = f->data[defs[iv_init]].debug;

  /*
   * Replace the header test with a direct entry into the body, route the
   * single final body execution to the original exit, and remove the now-dead
   * backedge from every header PHI. Outside users observe the exact values
   * produced by that final execution (including the post-loop IV).
   */
  nyr_inst_t *body_branch = &f->data[header_body_branch];
  body_branch->op = NYIR_BR;
  body_branch->a = body_branch->b = body_branch->c = -1;
  body_branch->d = body_branch->e = body_branch->f = -1;
  body_branch->imm = body_label;
  if (dead_header_compare < f->len)
    nyr_inst_discard(&f->data[dead_header_compare]);
  if (header_exit_bridge < cfg->block_count) {
    /*
     * The conditional's false edge is a compiler-generated fallthrough
     * bridge. The header now jumps directly to the body, so keep the dead
     * bridge from contributing another static edge into the loop exit.
     */
    f->data[bridge_exit_branch].imm = body_label;
  } else {
    nyr_inst_discard(&f->data[header_exit_branch]);
  }
  f->data[latch_branch].imm = exit_label;
  /*
   * Rewrite outside uses of `loop->iv` BEFORE rewriting non-IV header PHIs so
   * a non-IV PHI whose backedge value IS `loop->iv` does not get double-replaced
   * into `iv_next` when `loop->iv` appears later in the header.
   */
  last_overwrite_replace_outside_uses(f, cfg, in_loop, loop->iv, iv_next);
  for (size_t i = cfg->block_start[loop->header_block];
       i < cfg->block_end[loop->header_block]; ++i) {
    nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    size_t init_index = SIZE_MAX, backedge_index = SIZE_MAX;
    int next_value = -1;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      if (phi->phi_incoming[k].predecessor_label == preheader_label) {
        init_index = k;
      } else if (phi->phi_incoming[k].predecessor_label == latch_label) {
        backedge_index = k;
        next_value = phi->phi_incoming[k].value;
      }
    }
    /*
     * All edges were checked before mutation, so these indices and values
     * remain valid until this loop finishes.
     */
    assert(init_index != SIZE_MAX && backedge_index != SIZE_MAX &&
           next_value >= 0 && next_value < f->next_value);
    if (phi->dst == loop->iv)
      phi->phi_incoming[init_index].value = fresh;
    else
      last_overwrite_replace_outside_uses(f, cfg, in_loop, phi->dst,
                                          next_value);
    memmove(&phi->phi_incoming[backedge_index],
            &phi->phi_incoming[backedge_index + 1],
            (phi->phi_incoming_len - backedge_index - 1) *
                sizeof(*phi->phi_incoming));
    --phi->phi_incoming_len;
  }
  memmove(&f->data[insertion + 1], &f->data[insertion],
          (f->len - insertion) * sizeof(*f->data));
  f->data[insertion] = init;
  ++f->len;
  ny_dbg_heuristic_event("LOOP_LAST_OVERWRITE",
                         "decision=apply header=L%lld final-iv=%lld "
                         "carried-phis=%zu body=%lld exit=%lld",
                         (long long)loop->header_label, (long long)last,
                         non_iv_phis, (long long)body_label,
                         (long long)exit_label);
#undef LAST_OVERWRITE_REJECT
  return true;
}

/*
 * A perfect counted nest which overwrites private memory can execute just its
 * final outer iteration. Every inner iteration still runs, in the original
 * order, but earlier sweeps cannot be observed: their destinations are never
 * read in the nest, and the same addresses are written in every sweep.
 *
 * Keep the original CFG and the final failing test. Changing only the outer
 * IV's incoming value also preserves the exit IV and all last-sweep liveouts.
 * This deliberately accepts only a single-path inner body, one IV per header,
 * and statically bounded affine accesses to distinct fresh allocations.
 */
static size_t sweep_succ_count(const nyr_cfg_t *cfg, size_t b) {
  return cfg->succ_offsets[b + 1] - cfg->succ_offsets[b];
}

static bool sweep_path(const nyr_cfg_t *cfg, size_t from, size_t to,
                       const bool *allowed, bool *seen) {
  while (from != to) {
    if (from >= cfg->block_count || !allowed[from] || seen[from] ||
        sweep_succ_count(cfg, from) != 1)
      return false;
    seen[from] = true;
    from = cfg->succ_blocks[cfg->succ_offsets[from]];
  }
  return true;
}

static bool sweep_header_edges(const nyr_cfg_t *cfg, size_t h,
                               const bool *inside, size_t *body,
                               size_t *exit) {
  if (sweep_succ_count(cfg, h) != 2)
    return false;
  *body = *exit = SIZE_MAX;
  for (size_t e = cfg->succ_offsets[h]; e < cfg->succ_offsets[h + 1]; ++e) {
    size_t b = cfg->succ_blocks[e];
    if (inside[b])
      *body = b;
    else
      *exit = b;
  }
  return *body != SIZE_MAX && *exit != SIZE_MAX;
}

static bool sweep_alloc_extent(const nyr_func_t *f, const int *defs, int root,
                               int64_t *bytes) {
  if (root < 0 || root >= f->next_value || defs[root] < 0)
    return false;
  const nyr_inst_t *a = &f->data[defs[root]];
  if (a->op == NYIR_ALLOCA && a->imm > 0) {
    *bytes = a->imm;
    return true;
  }
  int64_t n, width;
  if (a->op != NYIR_CALL || !a->symbol ||
      strcmp(a->symbol, "rt_tbuf_new_typed_raw") != 0 || a->imm != 2 ||
      !const_i64_val(f, defs, a->a, &n) ||
      !const_i64_val(f, defs, a->b, &width) || n <= 0 || width != 8 ||
      n > INT64_MAX / width)
    return false;
  *bytes = n * width;
  return true;
}

/*
 * Forward a sliding window in an exact, entered, single-path counted loop.
 * The trailing load in iteration i supplies the leading load in i+1. The
 * preheader seed reads exactly the first leading address, never a new tail
 * element. Restrict writes to independently allocated, in-bounds objects.
 */
static int window_root_copy(const nyr_func_t *f, const int *defs, int value) {
  for (unsigned d = 0; d < 32; ++d) {
    if (value < 0 || value >= f->next_value || defs[value] < 0) return -1;
    const nyr_inst_t *in = &f->data[defs[value]];
    if (in->op != NYIR_COPY) return value;
    if (in->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME)) return -1;
    value = in->a;
  }
  return -1;
}

static bool window_const(const nyr_func_t *f, const int *defs, int value,
                          int64_t *out) {
  value = window_root_copy(f, defs, value);
  if (value < 0) return false;
  const nyr_inst_t *in = &f->data[defs[value]];
  if (in->op != NYIR_CONST_I64 ||
      (in->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME))) return false;
  *out = in->imm;
  return true;
}

static bool window_extent(const nyr_func_t *f, const int *defs, int root,
                          int64_t *bytes) {
  if (root < 0 || root >= f->next_value || defs[root] < 0)
    return false;
  const nyr_inst_t *a = &f->data[defs[root]];
  if (a->op == NYIR_ALLOCA && a->imm > 0) {
    *bytes = a->imm;
    return true;
  }
  int64_t n, width;
  if (a->op != NYIR_CALL || !a->symbol ||
      (a->flags & (NYIR_INST_F_INDIRECT | NYIR_INST_F_SRET | NYIR_INST_F_VARIADIC)) ||
      strcmp(a->symbol, "rt_tbuf_new_typed_raw") || a->imm != 2 ||
      !window_const(f, defs, a->a, &n) ||
      !window_const(f, defs, a->b, &width) || n <= 0 ||
      (width != 1 && width != 2 && width != 4 && width != 8) || n > INT64_MAX / width)
    return false;
  *bytes = n * width;
  return true;
}

/*
 * The SCEV affine matcher is width-agnostic. Require full-width integer
 * arithmetic on every path from the offset back to this loop's IV.
 */
static bool window_exact_iv_update(const nyr_func_t *f, const int *defs,
                                   const nyr_scev_loop_t *l) {
  if (!l->init_is_const || !l->trip_count_known || l->next_value < 0 ||
      l->next_value >= f->next_value || defs[l->next_value] < 0) return false;
  const nyr_inst_t *in = &f->data[defs[l->next_value]];
  int64_t k;
  if (in->flags & (NYIR_INST_F_CONSTANT_TIME | NYIR_INST_F_ASSUME)) return false;
  if (in->op == NYIR_ADD_I64) {
    int c = in->a == l->iv ? in->b : in->b == l->iv ? in->a : -1;
    if (!window_const(f, defs, c, &k) || k != l->step) return false;
  } else if (in->op == NYIR_SUB_I64) {
    if (in->a != l->iv || !window_const(f, defs, in->b, &k) ||
        -(ny_i128)k != l->step) return false;
  } else return false;
  ny_i128 end = (ny_i128)l->init + (ny_i128)l->trip_count * l->step;
  if (end < INT64_MIN || end > INT64_MAX) return false;
  if (!(in->flags & NYIR_INST_F_NARROW32)) return true;
  return l->init >= 0 && l->init <= INT32_MAX && end >= 0 && end <= INT32_MAX;
}

static bool window_full_width(const nyr_func_t *f, const int *defs, int v,
                              const nyr_scev_loop_t *loop, unsigned depth,
                              unsigned *fuel) {
  if (!*fuel || depth > 16 || v < 0 || v >= f->next_value || defs[v] < 0)
    return false;
  --*fuel;
  const nyr_inst_t *in = &f->data[defs[v]];
  if (in->flags & NYIR_INST_F_CONSTANT_TIME) return false;
  if ((in->flags & NYIR_INST_F_NARROW32) &&
      (v != loop->next_value || !window_exact_iv_update(f, defs, loop))) return false;
  if (v == loop->iv || in->op == NYIR_CONST_I64) return true;
  if (in->op == NYIR_COPY)
    return window_full_width(f, defs, in->a, loop, depth + 1, fuel);
  if (in->op != NYIR_ADD_I64 && in->op != NYIR_SUB_I64 &&
      in->op != NYIR_SHL_I64 && in->op != NYIR_MUL_I64) return false;
  return window_full_width(f, defs, in->a, loop, depth + 1, fuel) &&
         window_full_width(f, defs, in->b, loop, depth + 1, fuel);
}

typedef struct { int root, offset; int64_t bytes; } window_addr_t;
static bool window_address(const nyr_func_t *f, const int *defs,
                            const nyr_cfg_t *cfg, const bool *member,
                            size_t header, const nyr_inst_t *in,
                            window_addr_t *out) {
  if (in->imm || in->b >= 0 || in->extra_args_len || in->phi_incoming_len ||
      in->arg_sizes || in->symbol ||
      (in->flags & (NYIR_INST_F_MEM_VOLATILE | NYIR_INST_F_MEM_SEG_FS |
                    NYIR_INST_F_MEM_SEG_GS | NYIR_INST_F_MEM_NONTEMPORAL |
                    NYIR_INST_F_CONSTANT_TIME)))
    return false;
  int addr = window_root_copy(f, defs, in->a);
  if (addr < 0 || addr >= f->next_value || defs[addr] < 0)
    return false;
  int root = addr, offset = -1;
  int64_t bytes;
  if (!window_extent(f, defs, root, &bytes)) {
    const nyr_inst_t *add = &f->data[defs[addr]];
    if (add->op != NYIR_ADD_I64 ||
        (add->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME)))
      return false;
    root = window_root_copy(f, defs, add->a);
    offset = add->b;
    if (!window_extent(f, defs, root, &bytes)) {
      root = window_root_copy(f, defs, add->b);
      offset = add->a;
      if (!window_extent(f, defs, root, &bytes))
        return false;
    }
  }
  size_t rb = cfg->inst_block[defs[root]];
  if (rb >= cfg->block_count || member[rb] || !nyr_cfg_dominates(cfg, rb, header))
    return false;
  *out = (window_addr_t){root, offset, bytes};
  return true;
}

static bool window_affine(const nyr_func_t *f, const int *defs,
                           const nyr_cfg_t *cfg, const nyr_scev_info_t *scev,
                           const nyr_scev_loop_t *loop, window_addr_t a,
                           size_t pc, unsigned width,
                           int64_t *start, int64_t *advance) {
  nyr_scev_affine_t off = {0};
  unsigned fuel = 128;
  if (a.offset < 0 ||
      !window_full_width(f, defs, a.offset, loop, 0, &fuel) ||
      !nyr_scev_affine_at_cfg(f, scev, defs, cfg, a.offset, pc, &off) ||
      !off.range.has_min || !off.range.has_max || off.range.min < 0 ||
      (ny_i128)off.range.max + width > a.bytes)
    return false;
  int64_t coeff = 0;
  for (unsigned j = 0; j < 2; ++j) {
    if (!off.coefficient[j]) continue;
    if (off.iv[j] != loop->iv || coeff) return false;
    coeff = off.coefficient[j];
  }
  ny_i128 init = (ny_i128)coeff * loop->init + off.constant;
  ny_i128 stride = (ny_i128)coeff * loop->step;
  if (!coeff || init < 0 || init + width > a.bytes ||
      stride < INT64_MIN || stride > INT64_MAX || !stride)
    return false;
  *start = (int64_t)init;
  *advance = (int64_t)stride;
  return true;
}

static bool window_rewrite(nyr_func_t *f, const nyr_cfg_t *cfg,
                            const nyr_scev_loop_t *l, size_t first,
                            size_t second, int root, int64_t start) {
  nyr_func_t work = {0};
  if (!nyr_ir_func_clone(f, &work)) return false;
  size_t pre = nyr_block_last_non_nop(f, cfg, l->preheader_block);
  if (pre > cfg->block_start[l->preheader_block] &&
      f->data[pre - 1].op == NYIR_BR) --pre;
  size_t head = cfg->block_start[l->header_block];
  while (head < cfg->block_end[l->header_block] &&
         (f->data[head].op == NYIR_LABEL || f->data[head].op == NYIR_PHI ||
          f->data[head].op == NYIR_NOP)) ++head;
  if (head <= pre || !nir_ensure_inst_space(&work, 4)) {
    nyr_ir_func_free(&work); return false;
  }
  nyr_inst_t seed[3] = {0};
  size_t n = 0;
  int addr = root;
  if (start) {
    int c = work.next_value++;
    addr = work.next_value++;
    seed[n++] = (nyr_inst_t){.op=NYIR_CONST_I64,.dst=c,.a=-1,.b=-1,
      .c=-1,.d=-1,.e=-1,.f=-1,.imm=start,.scalar_class=NYIR_SCALAR_I64_RAW};
    seed[n++] = (nyr_inst_t){.op=NYIR_ADD_I64,.dst=addr,.a=root,.b=c,
      .c=-1,.d=-1,.e=-1,.f=-1};
  }
  int initial = work.next_value++, carried = work.next_value++;
  seed[n] = work.data[first];
  seed[n].dst = initial;
  seed[n].a = addr;
  nyr_clear_derived_facts(&seed[n++]);
  nyr_inst_t phi = {.op=NYIR_PHI,.dst=carried,.a=-1,.b=-1,.c=-1,.d=-1,
    .e=-1,.f=-1,.scalar_class=work.data[first].scalar_class,
    .debug=work.data[first].debug,.phi_incoming_len=2};
  phi.phi_incoming = calloc(2,sizeof(*phi.phi_incoming));
  if (!phi.phi_incoming) { nyr_ir_func_free(&work); return false; }
  phi.phi_incoming[0] = (nyr_phi_incoming_t){cfg->block_label[l->preheader_block],initial};
  phi.phi_incoming[1] = (nyr_phi_incoming_t){cfg->block_label[l->latch_block],work.data[second].dst};
  nir_make_copy(&work.data[first],carried);
  memmove(work.data+head+1,work.data+head,(work.len-head)*sizeof(*work.data));
  work.data[head]=phi; ++work.len;
  memmove(work.data+pre+n,work.data+pre,(work.len-pre)*sizeof(*work.data));
  memcpy(work.data+pre,seed,n*sizeof(*seed)); work.len+=n;
  nyr_refresh_metadata(&work);
  if (!nyr_ir_verify(&work,NULL,0)) { nyr_ir_func_free(&work); return false; }
  nyr_func_replace(f, &work);
  return true;
}

bool nyr_loop_forward_window(nyr_func_t *f) {
  if (!f || f->is_constant_time || f->len > 4096 || f->next_value <= 0 ||
      f->next_value > 8192 || getenv("NYTRIX_NO_WINDOW_FORWARD")) return true;
  /*
   * Cheap gate: a sliding window needs at least two scalar loads.
   */
  size_t loads=0;
  for (size_t i=0;i<f->len;++i) {
    if (f->data[i].op==NYIR_LOAD_I64) ++loads;
    if ((f->data[i].op==NYIR_LABEL &&
         (f->data[i].flags&NYIR_INST_F_LABEL_ADDRESS_TAKEN)) ||
        (f->data[i].op==NYIR_CALL && f->data[i].symbol &&
         !strcmp(f->data[i].symbol,"free"))) return true;
  }
  if (loads<2) return true;
  nyr_cfg_t cfg={0}; nyr_scev_info_t scev={0};
  int *defs=NULL; bool *member=NULL; nyr_value_fact_t *facts=NULL;
  nyr_use_def_t use={0};
  if (!nyr_cfg_build(f,&cfg) || !nyr_scev_analyze_with_cfg(f,&scev,&cfg,NULL,NULL)) goto done;
  defs=nyr_build_defs(f); member=calloc(cfg.block_count,sizeof(*member));
  if (!defs || !member || !nyr_build_use_def(f,&use)) goto done;
  for (size_t li=0;li<scev.count && li<32;++li) {
    const nyr_scev_loop_t *l=&scev.loops[li];
    size_t h=l->header_block,b=l->latch_block,p=l->preheader_block;
    if (!l->init_is_const || !l->limit_is_const || !l->trip_count_known ||
        l->trip_count<8 || h==b || p>=cfg.block_count ||
        cfg.block_label[p]<0 || cfg.block_label[b]<0 ||
        cfg.pred_offsets[h+1]-cfg.pred_offsets[h]!=2 ||
        cfg.pred_offsets[b+1]-cfg.pred_offsets[b]!=1 ||
        cfg.pred_blocks[cfg.pred_offsets[b]]!=h ||
        sweep_succ_count(&cfg,p)!=1 || cfg.succ_blocks[cfg.succ_offsets[p]]!=h ||
        sweep_succ_count(&cfg,b)!=1 || cfg.succ_blocks[cfg.succ_offsets[b]]!=h ||
        !nyr_cfg_natural_loop_blocks(&cfg,b,h,member,cfg.block_count)) continue;
    size_t body,exit;
    if (!sweep_header_edges(&cfg,h,member,&body,&exit) || body!=b) continue;
    int64_t init, limit;
    if (!window_const(f, defs, l->limit_value, &limit) || limit != l->limit ||
        !window_exact_iv_update(f, defs, l) || l->iv < 0 ||
        l->iv >= f->next_value || defs[l->iv] < 0) continue;
    const nyr_inst_t *iv = &f->data[defs[l->iv]];
    bool have_init = false, have_next = false;
    if (iv->op != NYIR_PHI || iv->phi_incoming_len != 2) continue;
    for (size_t j=0;j<2;++j) {
      const nyr_phi_incoming_t *edge = &iv->phi_incoming[j];
      if (edge->predecessor_label == cfg.block_label[p])
        have_init = window_const(f, defs, edge->value, &init) && init == l->init;
      if (edge->predecessor_label == cfg.block_label[b])
        have_next = window_root_copy(f, defs, edge->value) == l->next_value;
    }
    if (!have_init || !have_next) continue;
    bool ok=true;
    for (size_t q=0;q<cfg.block_count;++q)
      if (member[q] && q!=h && q!=b) ok=false;
    for (size_t pc=cfg.block_start[h];ok&&pc<cfg.block_end[h];++pc) {
      nyr_op_t op=f->data[pc].op;
      if (f->data[pc].flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME | NYIR_INST_F_ASSUME)) ok=false;
      if (op!=NYIR_LABEL && op!=NYIR_PHI && op!=NYIR_NOP &&
          op!=NYIR_CONST_I64 && op!=NYIR_CMP_I64 &&
          op!=NYIR_BR_IF && op!=NYIR_BR && op!=NYIR_COPY) ok=false;
    }
    if (!ok) continue;
    size_t first=SIZE_MAX,second=SIZE_MAX;
    window_addr_t a={0}; int64_t start=0,stride=0;
    for (size_t pc=cfg.block_start[b];ok&&pc<cfg.block_end[b];++pc) {
      const nyr_inst_t *in=&f->data[pc];
      unsigned eff=nyr_effective_effects(in);
      if (in->op == NYIR_CALL ||
          (in->flags & (NYIR_INST_F_CONSTANT_TIME | NYIR_INST_F_ASSUME))) {ok=false;break;}
      if (in->op==NYIR_LOAD_I64) {
        if (in->dst<0 || in->dst>=f->next_value ||
            (in->scalar_class!=NYIR_SCALAR_I64_RAW &&
             in->scalar_class!=NYIR_SCALAR_UNKNOWN) ||
            (eff&~(NYIR_EFFECT_READ_MEMORY|NYIR_EFFECT_MAY_TRAP))) {ok=false;break;}
        if (second!=SIZE_MAX) continue;
        window_addr_t next; int64_t ns,na;
        if (!window_address(f,defs,&cfg,member,h,in,&next) ||
            !window_affine(f,defs,&cfg,&scev,l,next,pc,nyr_mem_access_width(in),&ns,&na)) {
          if (first==SIZE_MAX) ok=false;
          continue;
        }
        if (first==SIZE_MAX) {first=pc;a=next;start=ns;stride=na;}
        else if (next.root==a.root && na==stride &&
                 (ny_i128)start+stride==ns &&
                 in->flags==f->data[first].flags &&
                 in->scalar_class==f->data[first].scalar_class) second=pc;
      } else if (in->op==NYIR_STORE_I64) {
        window_addr_t st;
        if (first==SIZE_MAX || !window_address(f,defs,&cfg,member,h,in,&st) ||
            st.root==a.root ||
            (eff&~(NYIR_EFFECT_WRITE_MEMORY|NYIR_EFFECT_MAY_TRAP))) {ok=false;break;}
        if (st.offset>=0) {
          int64_t store_start, store_stride;
          if (window_affine(f,defs,&cfg,&scev,l,st,pc,nyr_mem_access_width(in),
                            &store_start,&store_stride)) continue;
          if (!facts) {
            facts=calloc((size_t)f->next_value,sizeof(*facts));
            if (!facts) goto done;
            if (!nyr_analyze_values(f,facts,(size_t)f->next_value,NULL,0))
              goto done;
          }
          nyr_range_t r={0};
          if (!nir_value_range_at_with_cfg(f,facts,&cfg,defs,st.offset,pc,&r)||
              !r.has_min||!r.has_max||r.min<0||
              (ny_i128)r.max+nyr_mem_access_width(in)>st.bytes) {
            if (getenv("NY_TRACE_WINDOW_FORWARD"))
              fprintf(stderr,"[window-forward] store extent unproved pc=%zu off=v%d extent=%lld range=%d:%lld..%d:%lld\n",pc,st.offset,(long long)st.bytes,r.has_min,(long long)r.min,r.has_max,(long long)r.max);
            ok=false;break;
          }
        } else if ((int64_t)nyr_mem_access_width(in)>st.bytes) {ok=false;break;}
      } else if (eff && in->op!=NYIR_BR && in->op!=NYIR_LABEL) {ok=false;break;}
    }
    if (!ok || first==SIZE_MAX || second==SIZE_MAX ||
        !interchange_fresh_root_non_escaping(f,defs,&cfg,member,a.root)) continue;
    int v=f->data[first].dst;
    for (size_t u=use.offsets[v];u<use.offsets[v+1];++u)
      if (!member[cfg.inst_block[use.users[u]]]) ok=false;
    if (ok && window_rewrite(f,&cfg,l,first,second,a.root,start)) {
      if (getenv("NY_TRACE_WINDOW_FORWARD")) fprintf(stderr,"[window-forward] two loads -> one per iteration\n");
      break;
    }
  }
done:
  free(defs);free(member);free(facts);nyr_use_def_free(&use);
  nyr_scev_free(&scev);nyr_cfg_free(&cfg);return true;
}

/*
 * Require one base plus one exact, outer-independent affine byte offset.
 */
static bool sweep_access(const nyr_func_t *f, const int *defs,
                         const nyr_cfg_t *cfg, const nyr_scev_info_t *scev,
                         const nyr_scev_loop_t *outer,
                         const nyr_scev_loop_t *inner, const bool *outer_set,
                         size_t pc, int *root_out) {
  const nyr_inst_t *in = &f->data[pc];
  if (in->imm != 0 ||
      (in->flags & (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 |
                    NYIR_INST_F_MEM_I32 | NYIR_INST_F_MEM_VOLATILE |
                    NYIR_INST_F_MEM_SEG_FS | NYIR_INST_F_MEM_SEG_GS |
                    NYIR_INST_F_MEM_NONTEMPORAL)))
    return false;
  int addr = interchange_root_copy(f, defs, in->a);
  if (addr < 0 || addr >= f->next_value || defs[addr] < 0)
    return false;
  const nyr_inst_t *a = &f->data[defs[addr]];
  if (a->op != NYIR_ADD_I64)
    return false;
  int operands[2] = {a->a, a->b};
  for (unsigned side = 0; side < 2; ++side) {
    int root = interchange_root_copy(f, defs, operands[side]);
    int64_t bytes;
    if (!sweep_alloc_extent(f, defs, root, &bytes))
      continue;
    size_t rb = cfg->inst_block[defs[root]];
    if (outer_set[rb] || !nyr_cfg_dominates(cfg, rb, outer->header_block))
      continue;
    nyr_scev_affine_t off = {0};
    if (!interchange_scalar_address_offset(f, scev, defs, cfg, outer, inner,
                                           operands[1 - side], pc, 0, &off) ||
        !off.range.has_min || !off.range.has_max || off.range.min < 0 ||
        (ny_i128)off.range.max + 8 > bytes ||
        interchange_affine_coefficient(&off, outer->iv) != 0)
      continue;
    /*
     * The exact coefficient is independent of every outer iteration.
     */
    *root_out = root;
    return true;
  }
  return false;
}

static bool sweep_try(nyr_func_t *f, const nyr_cfg_t *cfg, const int *defs,
                      const nyr_scev_info_t *scev,
                      const nyr_scev_loop_t *outer,
                      const nyr_scev_loop_t *inner, const bool *outer_set,
                      const bool *inner_set, bool *seen) {
  if (!outer->init_is_const || !outer->limit_is_const ||
      !outer->trip_count_known || outer->trip_count < 2 || outer->step == 0 ||
      !inner->init_is_const || !inner->limit_is_const ||
      !inner->trip_count_known || inner->trip_count == 0 || inner->step == 0 ||
      outer->preheader_block >= cfg->block_count ||
      inner->preheader_block >= cfg->block_count ||
      !outer_set[inner->preheader_block] || inner_set[outer->header_block] ||
      inner_set[outer->latch_block])
    return false;
  ny_i128 final = (ny_i128)outer->init +
                  (ny_i128)(outer->trip_count - 1) * outer->step;
  ny_i128 exit_iv = final + outer->step;
  ny_i128 inner_exit = (ny_i128)inner->init +
                       (ny_i128)inner->trip_count * inner->step;
  if (final < INT64_MIN || final > INT64_MAX || exit_iv < INT64_MIN ||
      exit_iv > INT64_MAX || inner_exit < INT64_MIN || inner_exit > INT64_MAX)
    return false;
  size_t oh = outer->header_block, ih = inner->header_block;
  size_t ob, oe, ib, ie;
  if (!sweep_header_edges(cfg, oh, outer_set, &ob, &oe) ||
      !sweep_header_edges(cfg, ih, inner_set, &ib, &ie))
    return false;
  memset(seen, 0, cfg->block_count * sizeof(*seen));
  seen[oh] = seen[ih] = true;
  if (!sweep_path(cfg, ob, ih, outer_set, seen) ||
      !seen[inner->preheader_block] ||
      !sweep_path(cfg, ib, ih, inner_set, seen) || !seen[inner->latch_block] ||
      !sweep_path(cfg, ie, oh, outer_set, seen) || !seen[outer->latch_block])
    return false;
  /*
   * A single entry for each counted loop; no additional header PHIs.
   */
  if (cfg->pred_offsets[oh + 1] - cfg->pred_offsets[oh] != 2 ||
      cfg->pred_offsets[ih + 1] - cfg->pred_offsets[ih] != 2 ||
      sweep_succ_count(cfg, outer->preheader_block) != 1 ||
      cfg->succ_blocks[cfg->succ_offsets[outer->preheader_block]] != oh)
    return false;
  size_t phi_pc = SIZE_MAX, phi_in = SIZE_MAX;
  unsigned inner_phis = 0;
  int roots[32];
  unsigned modes[32] = {0};
  size_t nr = 0;
  bool has_store = false;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!outer_set[b])
      continue;
    if (!seen[b])
      return false;
    for (size_t e = cfg->pred_offsets[b]; e < cfg->pred_offsets[b + 1]; ++e) {
      size_t pred = cfg->pred_blocks[e];
      if (!outer_set[pred] && !(b == oh && pred == outer->preheader_block))
        return false;
      if (inner_set[b] && !inner_set[pred] &&
          !(b == ih && pred == inner->preheader_block))
        return false;
    }
    for (size_t pc = cfg->block_start[b]; pc < cfg->block_end[b]; ++pc) {
      const nyr_inst_t *in = &f->data[pc];
      if ((in->flags & (NYIR_INST_F_CONSTANT_TIME | NYIR_INST_F_NARROW32)) ||
          (in->op == NYIR_LABEL &&
           (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN)) ||
          (in->op == NYIR_CMP_I64 && (in->flags & NYIR_INST_F_ASSUME)))
        return false;
      if (in->op == NYIR_PHI) {
        if (b == oh && in->dst == outer->iv && phi_pc == SIZE_MAX &&
            in->phi_incoming_len == 2) {
          phi_pc = pc;
          for (size_t k = 0; k < 2; ++k)
            if (in->phi_incoming[k].predecessor_label ==
                cfg->block_label[outer->preheader_block])
              phi_in = k;
        } else if (b == ih && in->dst == inner->iv &&
                   in->phi_incoming_len == 2 && !inner_phis) {
          ++inner_phis;
        } else {
          return false;
        }
      } else if (in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) {
        unsigned effects = nyr_effective_effects(in);
        int root;
        if (!inner_set[b] || b == ih ||
            (effects & ~(NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
                         NYIR_EFFECT_MAY_TRAP)) ||
            !sweep_access(f, defs, cfg, scev, outer, inner, outer_set, pc,
                          &root))
          return false;
        size_t k = 0;
        while (k < nr && roots[k] != root)
          ++k;
        if (k == nr) {
          if (nr == sizeof(roots) / sizeof(*roots) ||
              !interchange_fresh_root_non_escaping(f, defs, cfg, outer_set,
                                                   root))
            return false;
          roots[nr++] = root;
        }
        unsigned mode = in->op == NYIR_STORE_I64 ? 2 : 1;
        modes[k] |= mode;
        if (modes[k] == 3)
          return false; /* no read-after-write or read-before-write alias */
        has_store |= mode == 2;
      } else if (in->op == NYIR_DIV_I64 || in->op == NYIR_MOD_I64) {
        int64_t divisor;
        if (!const_i64_val(f, defs, in->b, &divisor) ||
            divisor == 0 || divisor == -1 ||
            (nyr_effective_effects(in) & ~NYIR_EFFECT_MAY_TRAP))
          return false;
      } else if (!last_overwrite_pure_opcode(in->op) ||
                 (nyr_effective_effects(in) & ~NYIR_EFFECT_CONTROL)) {
        return false;
      }
      if (in->op == NYIR_BR_IF && b != oh && b != ih)
        return false;
    }
  }
  if (!has_store || phi_pc == SIZE_MAX || phi_in == SIZE_MAX || inner_phis != 1)
    return false;
  /*
   * The other incoming value must be the genuine induction backedge.
   */
  const nyr_inst_t *phi = &f->data[phi_pc];
  if (phi->phi_incoming[1 - phi_in].predecessor_label !=
          cfg->block_label[outer->latch_block] ||
      phi->phi_incoming[1 - phi_in].value != outer->next_value)
    return false;
  size_t pre = outer->preheader_block;
  size_t at = nyr_block_last_non_nop(f, cfg, pre);
  if (at > cfg->block_start[pre] && f->data[at - 1].op == NYIR_BR)
    --at;
  else
    at = cfg->block_end[pre];
  if (at > phi_pc || f->next_value == INT_MAX || !nir_ensure_inst_space(f, 1))
    return false;
  int fresh = f->next_value++;
  nyr_inst_t init = {.op = NYIR_CONST_I64, .dst = fresh,
                     .a = -1, .b = -1, .c = -1, .d = -1, .e = -1, .f = -1,
                     .imm = (int64_t)final,
                     .scalar_class = f->data[phi_pc].scalar_class};
  f->data[phi_pc].phi_incoming[phi_in].value = fresh;
  memmove(&f->data[at + 1], &f->data[at], (f->len - at) * sizeof(*f->data));
  f->data[at] = init;
  ++f->len;
  ny_dbg_heuristic_event("LOOP_LAST_OVERWRITE",
                         "decision=apply-private-sweep header=L%lld trips=%llu",
                         (long long)outer->header_label,
                         (unsigned long long)outer->trip_count);
  return true;
}

static bool sweep_eliminate(nyr_func_t *f, const nyr_cfg_t *cfg,
                            const int *defs, const nyr_scev_info_t *scev) {
  if (scev->count < 2 || scev->count > 32 || cfg->block_count > 256 ||
      f->len > 4096 || getenv("NYTRIX_NO_LAST_PRIVATE_SWEEP"))
    return false;
  bool outer[256], inner[256], seen[256];
  for (size_t i = 0; i < scev->count; ++i) {
    const nyr_scev_loop_t *o = &scev->loops[i];
    if (!o->trip_count_known || o->trip_count < 2 ||
        !nyr_cfg_natural_loop_blocks(cfg, o->latch_block, o->header_block,
                                     outer, cfg->block_count))
      continue;
    for (size_t j = 0; j < scev->count; ++j) {
      const nyr_scev_loop_t *n = &scev->loops[j];
      if (i == j || !outer[n->header_block] || !outer[n->latch_block] ||
          !nyr_cfg_natural_loop_blocks(cfg, n->latch_block, n->header_block,
                                       inner, cfg->block_count))
        continue;
      if (sweep_try(f, cfg, defs, scev, o, n, outer, inner, seen))
        return true;
    }
  }
  return false;
}

/*
 * Perfect counted nests, with a private-memory footprint proof.  Unlike the
 * two-loop fast path, this handles deeper nests and reset scalar reductions.
 * For integer read/modify/write sweeps, each update must be a private
 * load/add/store of the same aligned cell, with a sweep-invariant increment.
 * In Z/(2^64), N identical additions equal one addition of N*x.
 */
#define DEEP_SWEEP_MAX_BLOCKS 256
#define DEEP_SWEEP_MAX_LOOPS 32
#define DEEP_SWEEP_MAX_ROOTS 32

typedef struct {
  const nyr_func_t *f;
  const nyr_cfg_t *cfg;
  const int *defs;
  const nyr_scev_info_t *scev;
  const nyr_scev_loop_t *outer;
  bool member[DEEP_SWEEP_MAX_LOOPS][DEEP_SWEEP_MAX_BLOCKS];
  int header[DEEP_SWEEP_MAX_BLOCKS];
  bool seen[DEEP_SWEEP_MAX_BLOCKS];
  size_t outer_index, nested_count;
  unsigned budget;
} deep_sweep_t;

typedef struct {
  int root;
  int64_t lo, hi;
  /*
   * -1 means unknown residue mod 8.
   */
  int residue;
} deep_sweep_addr_t;

static bool deep_sweep_walk(deep_sweep_t *d, size_t li, unsigned depth,
                            size_t *exit_out) {
  const nyr_cfg_t *cfg = d->cfg;
  const nyr_scev_loop_t *l = &d->scev->loops[li];
  size_t h = l->header_block, b, exit;
  if (depth > 8 || d->seen[h] || !l->init_is_const || !l->limit_is_const ||
      !l->trip_count_known || !l->trip_count || !l->step ||
      l->preheader_block >= cfg->block_count ||
      cfg->pred_offsets[h+1] - cfg->pred_offsets[h] != 2 ||
      sweep_succ_count(cfg, l->preheader_block) != 1 ||
      cfg->succ_blocks[cfg->succ_offsets[l->preheader_block]] != h ||
      !sweep_header_edges(cfg, h, d->member[li], &b, &exit))
    return false;
  ny_i128 end = (ny_i128)l->init + (ny_i128)l->trip_count * l->step;
  if (end < INT64_MIN || end > INT64_MAX)
    return false;
  bool pre = false, latch = false;
  for (size_t p = cfg->pred_offsets[h]; p < cfg->pred_offsets[h+1]; ++p) {
    pre |= cfg->pred_blocks[p] == l->preheader_block;
    latch |= cfg->pred_blocks[p] == l->latch_block;
  }
  if (!pre || !latch)
    return false;
  d->seen[h] = true;
  ++d->nested_count;
  while (b != h) {
    if (b >= cfg->block_count || !d->member[li][b] || d->seen[b])
      return false;
    int child = d->header[b];
    if (child >= 0) {
      const nyr_scev_loop_t *c = &d->scev->loops[child];
      if (!d->member[li][c->preheader_block] ||
          !d->member[li][c->latch_block] ||
          !deep_sweep_walk(d, (size_t)child, depth + 1, &b))
        return false;
    } else {
      if (sweep_succ_count(cfg, b) != 1)
        return false;
      d->seen[b] = true;
      b = cfg->succ_blocks[cfg->succ_offsets[b]];
    }
  }
  if (!d->seen[l->latch_block])
    return false;
  *exit_out = exit;
  return true;
}

/*
 * Range-check every intermediate integer expression rather than assuming a
 * wrapped affine address is in bounds. No address may depend on the outer IV.
 * Pointer roots are distinct fresh allocations, not arbitrary SSA pointers.
 */
static bool deep_sweep_address(deep_sweep_t *d, int v, size_t block,
                               unsigned depth, deep_sweep_addr_t *out) {
  const nyr_func_t *f = d->f;
  if (!d->budget || depth > 24 || v < 0 || v >= f->next_value ||
      d->defs[v] < 0)
    return false;
  --d->budget;
  v = interchange_root_copy(f, d->defs, v);
  if (v < 0 || v >= f->next_value || d->defs[v] < 0 || v == d->outer->iv)
    return false;
  const nyr_inst_t *in = &f->data[d->defs[v]];
  if (in->op == NYIR_CONST_I64) {
    *out = (deep_sweep_addr_t){-1, in->imm, in->imm, (int)((uint64_t)in->imm & 7)};
    return true;
  }
  int64_t bytes;
  if (sweep_alloc_extent(f, d->defs, v, &bytes)) {
    size_t rb = d->cfg->inst_block[d->defs[v]];
    if (d->member[d->outer_index][rb] ||
        !nyr_cfg_dominates(d->cfg, rb, d->outer->header_block))
      return false;
    *out = (deep_sweep_addr_t){v, 0, 0, 0};
    return true;
  }
  for (size_t j = 0; j < d->scev->count; ++j) {
    const nyr_scev_loop_t *l = &d->scev->loops[j];
    if (l->iv != v || !l->init_is_const || !l->trip_count_known ||
        !l->trip_count || d->header[l->header_block] < 0 ||
        !d->member[d->outer_index][l->header_block] ||
        l->header_block == d->outer->header_block ||
        !d->member[d->header[l->header_block]][block] ||
        block == l->header_block)
      continue;
    ny_i128 last = (ny_i128)l->init + (ny_i128)(l->trip_count - 1) * l->step;
    if (last < INT64_MIN || last > INT64_MAX)
      return false;
    int64_t end = (int64_t)last;
    *out = (deep_sweep_addr_t){-1, l->init < end ? l->init : end,
                             l->init > end ? l->init : end,
                             (l->step % 8 == 0 || l->trip_count == 1)
                               ? (int)((uint64_t)l->init & 7) : -1};
    return true;
  }
  if (in->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME))
    return false;
  if (in->op != NYIR_ADD_I64 && in->op != NYIR_SUB_I64 &&
      in->op != NYIR_MUL_I64 && in->op != NYIR_SHL_I64)
    return false;
  deep_sweep_addr_t a, b;
  if (!deep_sweep_address(d, in->a, block, depth + 1, &a) ||
      !deep_sweep_address(d, in->b, block, depth + 1, &b))
    return false;
  ny_i128 lo, hi;
  int root = -1, rem = -1;
  if (in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64) {
    if (a.root >= 0 && b.root >= 0)
      return false;
    if (in->op == NYIR_SUB_I64 && b.root >= 0)
      return false;
    root = a.root >= 0 ? a.root : b.root;
    lo = (ny_i128)a.lo + (in->op == NYIR_ADD_I64 ? (ny_i128)b.lo : -(ny_i128)b.hi);
    hi = (ny_i128)a.hi + (in->op == NYIR_ADD_I64 ? (ny_i128)b.hi : -(ny_i128)b.lo);
    if (a.residue >= 0 && b.residue >= 0)
      rem = (a.residue + (in->op == NYIR_ADD_I64 ? b.residue : 8-b.residue)) & 7;
  } else {
    if (a.root >= 0 || b.root >= 0)
      return false;
    if (in->op == NYIR_SHL_I64) {
      if (b.lo != b.hi || b.lo < 0 || b.lo > 62)
        return false;
      b.lo = b.hi = INT64_C(1) << b.lo;
      b.residue = (int)((uint64_t)b.lo & 7);
    }
    ny_i128 p[4] = {(ny_i128)a.lo*b.lo, (ny_i128)a.lo*b.hi,
                    (ny_i128)a.hi*b.lo, (ny_i128)a.hi*b.hi};
    lo = hi = p[0];
    for (unsigned k = 1; k < 4; ++k) {
      if (p[k] < lo) lo = p[k];
      if (p[k] > hi) hi = p[k];
    }
    if (a.residue == 0 || b.residue == 0) rem = 0;
    else if (a.residue >= 0 && b.residue >= 0) rem = (a.residue*b.residue) & 7;
  }
  if (lo < INT64_MIN || hi > INT64_MAX)
    return false;
  *out = (deep_sweep_addr_t){root, (int64_t)lo, (int64_t)hi, rem};
  return true;
}

static bool deep_sweep_memory(deep_sweep_t *d, size_t pc, deep_sweep_addr_t *a) {
  const nyr_inst_t *in = &d->f->data[pc];
  int64_t bytes;
  if (in->imm || (in->flags & (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 |
       NYIR_INST_F_MEM_I32 | NYIR_INST_F_MEM_VOLATILE | NYIR_INST_F_MEM_SEG_FS |
       NYIR_INST_F_MEM_SEG_GS | NYIR_INST_F_MEM_NONTEMPORAL)) ||
      !deep_sweep_address(d, in->a, d->cfg->inst_block[pc], 0, a) ||
      !sweep_alloc_extent(d->f, d->defs, a->root, &bytes) ||
      a->lo < 0 || (ny_i128)a->hi + 8 > bytes)
    return false;
  return true;
}

static unsigned deep_sweep_uses(const nyr_func_t *f, int v) {
  unsigned n = 0;
  for (size_t p = 0; p < f->len && n < 2; ++p) {
    const nyr_inst_t *in = &f->data[p];
    const int args[] = {in->a,in->b,in->c,in->d,in->e,in->f};
    for (unsigned k = 0; k < 6; ++k) n += args[k] == v;
    for (size_t k = 0; k < in->extra_args_len; ++k) n += in->extra_args[k] == v;
    for (size_t k = 0; k < in->phi_incoming_len; ++k) n += in->phi_incoming[k].value == v;
  }
  return n;
}

typedef struct { size_t add, load; int term; bool right; } deep_sweep_update_t;

/*
 * Identical affine address expressions need not have identical SSA numbers
 * before CSE. Compare their expression trees, never just their ranges.
 */
static bool deep_sweep_same_address(deep_sweep_t *d, int a, int b, unsigned depth) {
  const nyr_func_t *f = d->f;
  if (!d->budget || depth > 24) return false;
  --d->budget;
  a = interchange_root_copy(f,d->defs,a);
  b = interchange_root_copy(f,d->defs,b);
  if (a < 0 || b < 0 || a >= f->next_value || b >= f->next_value ||
      d->defs[a] < 0 || d->defs[b] < 0) return false;
  if (a == b) return true;
  const nyr_inst_t *x=&f->data[d->defs[a]], *y=&f->data[d->defs[b]];
  if (x->op != y->op || x->imm != y->imm ||
      ((x->flags | y->flags) & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME)))
    return false;
  if (x->op == NYIR_CONST_I64) return true;
  if (x->op != NYIR_ADD_I64 && x->op != NYIR_SUB_I64 &&
      x->op != NYIR_MUL_I64 && x->op != NYIR_SHL_I64) return false;
  if (deep_sweep_same_address(d,x->a,y->a,depth+1) &&
      deep_sweep_same_address(d,x->b,y->b,depth+1)) return true;
  return (x->op == NYIR_ADD_I64 || x->op == NYIR_MUL_I64) &&
      deep_sweep_same_address(d,x->a,y->b,depth+1) &&
      deep_sweep_same_address(d,x->b,y->a,depth+1);
}

static bool deep_sweep_add_update(deep_sweep_t *d, size_t pc,
                                  deep_sweep_update_t *u) {
  const nyr_func_t *f = d->f;
  const nyr_inst_t *st = &f->data[pc];
  int v = st->c;
  if (st->scalar_class != NYIR_SCALAR_I64_RAW || v < 0 || v >= f->next_value ||
      d->defs[v] < 0 || deep_sweep_uses(f, v) != 1)
    return false;
  size_t add = (size_t)d->defs[v];
  const nyr_inst_t *a = &f->data[add];
  if (a->op != NYIR_ADD_I64 || (a->flags & NYIR_INST_F_NARROW32) ||
      a->scalar_class != NYIR_SCALAR_I64_RAW ||
      d->cfg->inst_block[add] != d->cfg->inst_block[pc] || add >= pc)
    return false;
  const int args[] = {a->a,a->b};
  for (unsigned side = 0; side < 2; ++side) {
    int ld = args[side];
    if (ld < 0 || ld >= f->next_value || d->defs[ld] < 0 || deep_sweep_uses(f, ld) != 1)
      continue;
    size_t l = (size_t)d->defs[ld];
    const nyr_inst_t *load = &f->data[l];
    if (load->op != NYIR_LOAD_I64 || load->scalar_class != NYIR_SCALAR_I64_RAW ||
        d->cfg->inst_block[l] != d->cfg->inst_block[pc] || l >= add ||
        !deep_sweep_same_address(d,load->a,st->a,0))
      continue;
    bool clean = true;
    for (size_t k = l+1; k < pc; ++k)
      if (nyr_effective_effects(&f->data[k]) & NYIR_EFFECT_WRITE_MEMORY)
        clean = false;
    if (!clean) continue;
    *u = (deep_sweep_update_t){add,l,args[1-side],side == 0};
    return true;
  }
  return false;
}

static bool deep_sweep_try(nyr_func_t *f, deep_sweep_t *d, size_t oi) {
  const nyr_cfg_t *cfg = d->cfg;
  const nyr_scev_loop_t *o = &d->scev->loops[oi];
  size_t h = o->header_block, exit;
  d->outer = o; d->outer_index = oi; d->nested_count = 0; d->budget = 20000;
  memset(d->seen, 0, sizeof(d->seen));
  if (o->trip_count < 2 || !deep_sweep_walk(d, oi, 0, &exit) || d->nested_count < 2)
    return false;
  const bool *outer = d->member[oi];
  size_t phi_pc = SIZE_MAX, phi_in = SIZE_MAX;
  size_t control_end = nyr_block_last_non_nop(f, cfg, h);
  if (control_end <= cfg->block_start[h] || f->data[control_end-1].op != NYIR_BR_IF)
    return false;
  int control_cmp = f->data[control_end-1].a;
  int roots[DEEP_SWEEP_MAX_ROOTS]; unsigned modes[DEEP_SWEEP_MAX_ROOTS] = {0};
  bool aligned[DEEP_SWEEP_MAX_ROOTS]; size_t nr = 0;
  int *access = malloc(f->len*sizeof(*access));
  bool *paired = calloc(f->len,sizeof(*paired));
  deep_sweep_update_t *updates = malloc(f->len*sizeof(*updates));
  if (!access || !paired || !updates) { free(access); free(paired); free(updates); return false; }
  size_t nu = 0;
  bool has_store = false, add_mode = false, iv_used = false, ok = false;
  for (size_t p = 0; p < f->len; ++p) access[p] = -1;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (outer[b] != d->seen[b]) goto done;
    if (!outer[b]) continue;
    int li = d->header[b];
    for (size_t e = cfg->pred_offsets[b]; e < cfg->pred_offsets[b+1]; ++e) {
      size_t pred = cfg->pred_blocks[e];
      if (!outer[pred] && !(b == h && pred == o->preheader_block)) goto done;
      /*
       * Every non-header block on the proven path has exactly one entry.
       */
      if (li < 0 && cfg->pred_offsets[b+1]-cfg->pred_offsets[b] != 1) goto done;
    }
    for (size_t p = cfg->block_start[b]; p < cfg->block_end[b]; ++p) {
      const nyr_inst_t *in = &f->data[p];
      if ((in->flags & (NYIR_INST_F_CONSTANT_TIME | NYIR_INST_F_NARROW32)) ||
          (in->op == NYIR_LABEL && (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN)) ||
          (in->op == NYIR_CMP_I64 && (in->flags & NYIR_INST_F_ASSUME))) goto done;
      if (in->op == NYIR_PHI) {
        if (li < 0 || in->phi_incoming_len != 2) goto done;
        const nyr_scev_loop_t *l = &d->scev->loops[li];
        bool pre = false, latch = false;
        for (size_t k = 0; k < 2; ++k) {
          pre |= in->phi_incoming[k].predecessor_label == cfg->block_label[l->preheader_block];
          latch |= in->phi_incoming[k].predecessor_label == cfg->block_label[l->latch_block];
        }
        if (!pre || !latch) goto done;
        if (b == h) {
          if (in->dst != o->iv || phi_pc != SIZE_MAX) goto done;
          phi_pc = p;
          for (size_t k = 0; k < 2; ++k)
            if (in->phi_incoming[k].predecessor_label == cfg->block_label[o->preheader_block]) phi_in = k;
        }
      } else if (in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) {
        deep_sweep_addr_t a;
        if (li >= 0 || (nyr_effective_effects(in) & ~(NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP)) || !deep_sweep_memory(d,p,&a)) goto done;
        size_t k = 0; while (k < nr && roots[k] != a.root) ++k;
        if (k == nr) {
          if (nr == DEEP_SWEEP_MAX_ROOTS || !interchange_fresh_root_non_escaping(f,d->defs,cfg,outer,a.root)) goto done;
          roots[nr++] = a.root; aligned[k] = true;
        }
        aligned[k] &= a.residue == 0;
        access[p] = (int)k;
        modes[k] |= in->op == NYIR_STORE_I64 ? 2 : 1;
        has_store |= in->op == NYIR_STORE_I64;
      } else if (in->op == NYIR_DIV_I64 || in->op == NYIR_MOD_I64) {
        int64_t divisor;
        if (!const_i64_val(f,d->defs,in->b,&divisor) || divisor == 0 || divisor == -1 || (nyr_effective_effects(in) & ~NYIR_EFFECT_MAY_TRAP)) goto done;
      } else if (!last_overwrite_pure_opcode(in->op) ||
                 (nyr_effective_effects(in) & ~NYIR_EFFECT_CONTROL)) goto done;
      if (in->op == NYIR_BR_IF && li < 0) goto done;
      if (interchange_inst_uses_value(in,o->iv) &&
          !(in->op == NYIR_CMP_I64 && b == h && in->dst == control_cmp) && in->dst != o->next_value)
        iv_used = true;
    }
  }
  if (!has_store || phi_pc == SIZE_MAX || phi_in == SIZE_MAX ||
      f->data[phi_pc].phi_incoming[1-phi_in].value != o->next_value) goto done;
  for (size_t k = 0; k < nr; ++k) if (modes[k] == 3) {
    if (!aligned[k]) goto done;
    add_mode = true;
  }
  if (add_mode) {
    /*
     * The increment must not vary with the eliminated induction variable.
     */
    if (iv_used) goto done;
    for (size_t p = 0; p < f->len; ++p) {
      int k = access[p];
      if (k < 0 || modes[k] != 3 || f->data[p].op != NYIR_STORE_I64) continue;
      deep_sweep_update_t u;
      if (!deep_sweep_add_update(d,p,&u) || u.add <= phi_pc || access[u.load] != k || paired[u.load]) goto done;
      paired[u.load] = true; updates[nu++] = u;
    }
    for (size_t p = 0; p < f->len; ++p)
      if (access[p] >= 0 && modes[access[p]] == 3 && f->data[p].op == NYIR_LOAD_I64 && !paired[p]) goto done;
    /*
     * Do not let the outer control comparison or the increment leak into a
     * contribution through an otherwise allowed pure scalar expression.
     */
    for (size_t p = 0; p < f->len; ++p) {
      const nyr_inst_t *in = &f->data[p];
      if ((in->op == NYIR_CMP_I64 && in->dst == control_cmp && cfg->inst_block[p] == h && interchange_inst_uses_value(in,o->iv)) || in->dst == o->next_value)
        if (in->dst < 0 || deep_sweep_uses(f,in->dst) != 1) goto done;
    }
  } else if (d->nested_count == 2) goto done; /* keep existing fast path */
  /*
   * Insert from high to low PC so definition indices remain valid.
   */
  size_t pre = o->preheader_block, at = nyr_block_last_non_nop(f,cfg,pre);
  if (at > cfg->block_start[pre] && f->data[at-1].op == NYIR_BR) --at;
  else at = cfg->block_end[pre];
  if (at > phi_pc || f->next_value > INT_MAX - (int)nu - 2 ||
      !nir_ensure_inst_space(f, nu + (add_mode ? 2 : 1))) goto done;
  for (size_t k = 1; k < nu; ++k) {
    deep_sweep_update_t u = updates[k]; size_t j = k;
    while (j && updates[j-1].add > u.add) { updates[j] = updates[j-1]; --j; }
    updates[j] = u;
  }
  int final_v = f->next_value++, count_v = add_mode ? f->next_value++ : -1;
  for (size_t k = nu; k-- > 0;) {
    deep_sweep_update_t u = updates[k];
    int scaled = f->next_value++;
    nyr_inst_t mul = {.op=NYIR_MUL_I64,.dst=scaled,.a=u.term,.b=count_v,
      .c=-1,.d=-1,.e=-1,.f=-1,.scalar_class=NYIR_SCALAR_I64_RAW};
    /*
     * N*(a*b) == (N*a)*b for wrapping i64. If a is invariant in
     * the hot inner loop, expose a scalar scale for LICM/vector splatting
     * instead of multiplying every vector product by N. Keep the original
     * SSA product single-use and do not duplicate or move memory reads.
     */
    if (nu == 1 && !getenv("NYTRIX_NO_SWEEP_FACTOR") && u.term >= 0 &&
        u.term < f->next_value && d->defs[u.term] >= 0 &&
        (size_t)d->defs[u.term] < u.add && deep_sweep_uses(f,u.term) == 1) {
      size_t product_pc = (size_t)d->defs[u.term];
      nyr_inst_t *product = &f->data[product_pc];
      if (product->op == NYIR_MUL_I64 &&
          !(product->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME)) &&
          product->scalar_class == NYIR_SCALAR_I64_RAW &&
          product->a >= 0 && product->b >= 0 &&
          d->defs[product->a] >= 0 && d->defs[product->b] >= 0) {
        size_t pb = cfg->inst_block[product_pc];
        size_t ab = cfg->inst_block[d->defs[product->a]];
        size_t bb = cfg->inst_block[d->defs[product->b]];
        for (size_t li = 0; li < d->scev->count; ++li) {
          if (li == oi || !d->member[li][pb] ||
              d->member[li][ab] == d->member[li][bb]) continue;
          int invariant = d->member[li][ab] ? product->b : product->a;
          int varying = d->member[li][ab] ? product->a : product->b;
          product->a = invariant; product->b = count_v;
          product->flags &= ~NYIR_INST_F_NO_OVERFLOW;
          nyr_clear_derived_facts(product);
          mul.a = varying; mul.b = u.term;
          break;
        }
      }
    }
    nyr_inst_t *a = &f->data[u.add];
    if (u.right) a->b = scaled; else a->a = scaled;
    /*
     * Reassociation invalidates prior range/no-overflow metadata.
     */
    nyr_clear_derived_facts(a); a->flags &= ~NYIR_INST_F_NO_OVERFLOW;
    nyr_clear_derived_facts(&f->data[u.load]);
    memmove(a+1,a,(f->len-u.add)*sizeof(*a)); *a = mul; ++f->len;
  }
  f->data[phi_pc].phi_incoming[phi_in].value = final_v;
  nyr_inst_t init = {.op=NYIR_CONST_I64,.dst=final_v,.a=-1,.b=-1,.c=-1,.d=-1,.e=-1,.f=-1,
    .imm=(int64_t)((ny_i128)o->init+(ny_i128)(o->trip_count-1)*o->step),.scalar_class=f->data[phi_pc].scalar_class};
  size_t n = add_mode ? 2 : 1;
  memmove(f->data+at+n,f->data+at,(f->len-at)*sizeof(*f->data));
  f->data[at] = init;
  if (add_mode) { init.dst=count_v; init.imm=(int64_t)o->trip_count; init.scalar_class=NYIR_SCALAR_I64_RAW; f->data[at+1]=init; }
  f->len += n;
  ny_dbg_heuristic_event("LOOP_LAST_OVERWRITE","decision=apply-deep-sweep depth=%zu trips=%llu scaled=%zu",d->nested_count,(unsigned long long)o->trip_count,nu);
  ok = true;
done:
  free(access); free(paired); free(updates); return ok;
}

static bool deep_sweep_eliminate(nyr_func_t *f, const nyr_cfg_t *cfg,
                                 const int *defs, const nyr_scev_info_t *scev) {
  if (scev->count < 2 || scev->count > DEEP_SWEEP_MAX_LOOPS ||
      cfg->block_count > DEEP_SWEEP_MAX_BLOCKS || f->len > 4096 ||
      getenv("NYTRIX_NO_DEEP_PRIVATE_SWEEP")) return false;
  deep_sweep_t *d = calloc(1,sizeof(*d));
  if (!d) return false;
  d->f=f; d->cfg=cfg; d->defs=defs; d->scev=scev;
  for (size_t b=0;b<cfg->block_count;++b) d->header[b]=-1;
  for (size_t i=0;i<scev->count;++i) {
    const nyr_scev_loop_t *l=&scev->loops[i];
    if (l->limit_value < 0 || l->header_block>=cfg->block_count || l->latch_block>=cfg->block_count ||
        l->preheader_block>=cfg->block_count || !nyr_cfg_natural_loop_blocks(cfg,l->latch_block,l->header_block,d->member[i],cfg->block_count)) continue;
    if (d->header[l->header_block] != -1) { free(d); return false; }
    d->header[l->header_block]=(int)i;
  }
  bool ok=false;
  for (size_t i=0;i<scev->count && !ok;++i) {
    const nyr_scev_loop_t *l=&scev->loops[i];
    if (l->header_block<cfg->block_count && d->header[l->header_block]==(int)i)
      ok=deep_sweep_try(f,d,i);
  }
  free(d); return ok;
}

bool nyr_loop_last_overwrite(nyr_func_t *f) {
  if (!f || f->len < 8 || f->next_value <= 0)
    return true;
  nyr_cfg_t cfg = {0};
  nyr_scev_info_t scev = {0};
  int *defs = nyr_build_defs(f);
  if (!defs || !nyr_cfg_build(f, &cfg) || !nyr_scev_analyze_with_cfg(f, &scev, &cfg, defs, NULL)) {
    free(defs);
    nyr_cfg_free(&cfg);
    nyr_scev_free(&scev);
    return false;
  }
  bool *in_loop = calloc(cfg.block_count, sizeof(*in_loop));
  if (!in_loop) {
    free(defs);
    nyr_cfg_free(&cfg);
    nyr_scev_free(&scev);
    return false;
  }
  bool ok = true;
  bool swept = deep_sweep_eliminate(f, &cfg, defs, &scev) ||
               sweep_eliminate(f, &cfg, defs, &scev);
  for (size_t i = 0; !swept && i < scev.count; ++i) {
    if (last_overwrite_try_loop(f, &cfg, defs, &scev.loops[i], in_loop))
      break; /* CFG and definition indices are stale after insertion. */
  }
  free(in_loop);
  free(defs);
  nyr_cfg_free(&cfg);
  nyr_scev_free(&scev);
  return ok;
}

/*
 * Loop unswitching: duplicates loop bodies when a loop-invariant
 * conditional branch can be evaluated once outside the loop.
 */

/*
 * Clone owned per-instruction buffers; symbol and source-file strings remain
 * owned by the containing function and can be shared by its instructions.
 */
static bool unswitch_copy_inst(const nyr_inst_t *src, nyr_inst_t *dst) {
  *dst = *src;
  dst->extra_args = NULL;
  dst->arg_sizes = NULL;
  dst->phi_incoming = NULL;
  if (src->extra_args_len) {
    if (!src->extra_args ||
        src->extra_args_len > SIZE_MAX / sizeof(*dst->extra_args))
      return false;
    dst->extra_args = malloc(src->extra_args_len * sizeof(*dst->extra_args));
    if (!dst->extra_args)
      return false;
    memcpy(dst->extra_args, src->extra_args,
           src->extra_args_len * sizeof(*dst->extra_args));
  }
  if (src->arg_sizes && src->imm > 0) {
    if ((uint64_t)src->imm > SIZE_MAX / sizeof(*dst->arg_sizes))
      goto fail;
    dst->arg_sizes = malloc((size_t)src->imm * sizeof(*dst->arg_sizes));
    if (!dst->arg_sizes)
      goto fail;
    memcpy(dst->arg_sizes, src->arg_sizes,
           (size_t)src->imm * sizeof(*dst->arg_sizes));
  }
  if (src->phi_incoming_len) {
    if (!src->phi_incoming ||
        src->phi_incoming_len > SIZE_MAX / sizeof(*dst->phi_incoming))
      goto fail;
    dst->phi_incoming =
        malloc(src->phi_incoming_len * sizeof(*dst->phi_incoming));
    if (!dst->phi_incoming)
      goto fail;
    memcpy(dst->phi_incoming, src->phi_incoming,
           src->phi_incoming_len * sizeof(*dst->phi_incoming));
  }
  return true;

fail:
  nyr_inst_discard(dst);
  return false;
}

static size_t unswitch_resolve_exit(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                    size_t block) {
  for (size_t hops = 0; hops < cfg->block_count; ++hops) {
    if (block >= cfg->block_count)
      return SIZE_MAX;
    if (cfg->block_label[block] >= 0)
      return block;
    size_t branch = SIZE_MAX;
    for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
      if (f->data[i].op == NYIR_NOP)
        continue;
      if (f->data[i].op != NYIR_BR || branch != SIZE_MAX)
        return SIZE_MAX;
      branch = i;
    }
    if (branch == SIZE_MAX)
      return SIZE_MAX;
    block = nyr_cfg_label_block(cfg, f->data[branch].imm);
  }
  return SIZE_MAX;
}

static bool unswitch_control_inst_is_pure(const nyr_inst_t *in) {
  if (!in ||
      (nyr_effective_effects(in) &
       (NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_CALL |
        NYIR_EFFECT_READ_LOCAL | NYIR_EFFECT_WRITE_LOCAL |
        NYIR_EFFECT_MAY_TRAP | NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_VOLATILE |
        NYIR_EFFECT_UNKNOWN_SIDE_EFFECT | NYIR_EFFECT_IO | NYIR_EFFECT_THREAD |
        NYIR_EFFECT_FFI | NYIR_EFFECT_FENV)) != 0)
    return false;
  switch (in->op) {
  case NYIR_NOP:
  case NYIR_LABEL:
  case NYIR_PHI:
  case NYIR_CONST_I64:
  case NYIR_CONST_F64:
  case NYIR_COPY:
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_CMP_I64:
  case NYIR_BR:
  case NYIR_BR_IF:
    return true;
  default:
    return false;
  }
}

static bool unswitch_header_is_pure_control(const nyr_func_t *f,
                                            const nyr_cfg_t *cfg,
                                            size_t header) {
  for (size_t i = cfg->block_start[header]; i < cfg->block_end[header]; ++i)
    if (!unswitch_control_inst_is_pure(&f->data[i]))
      return false;
  return true;
}

static int unswitch_value(const int *map, size_t count, int value) {
  return value >= 0 && (size_t)value < count && map[value] >= 0 ? map[value]
                                                                : value;
}

static bool unswitch_iv_update_matches(const nyr_func_t *f, const int *defs,
                                       int iv, int value, int64_t step) {
  value = interchange_root_copy(f, defs, value);
  if (value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  const nyr_inst_t *update = &f->data[(size_t)defs[value]];
  int lhs = interchange_root_copy(f, defs, update->a);
  int rhs = interchange_root_copy(f, defs, update->b);
  int step_value = -1;
  bool negate_step = false;
  if (update->op == NYIR_ADD_I64) {
    if (lhs == iv)
      step_value = rhs;
    else if (rhs == iv)
      step_value = lhs;
  } else if (update->op == NYIR_SUB_I64 && lhs == iv) {
    step_value = rhs;
    negate_step = true;
  } else {
    return false;
  }
  if (step_value < 0 || step_value >= f->next_value || defs[step_value] < 0)
    return false;
  const nyr_inst_t *constant = &f->data[(size_t)defs[step_value]];
  if (constant->op != NYIR_CONST_I64 ||
      (negate_step && constant->imm == INT64_MIN))
    return false;
  int64_t actual_step = negate_step ? -constant->imm : constant->imm;
  return actual_step == step;
}

/*
 * Clone a natural loop with one preheader and direct latches sharing the
 * identified induction step. The preheader dispatches to the
 * true-specialized original or a false-specialized copy. Each exit retains
 * its own continuation and remapped exit-PHI edges.
 */
static bool unswitch_try_one(nyr_func_t *f, const nyr_cfg_t *cfg,
                             const nyr_scev_loop_t *loop) {
  if (!f || !cfg || !loop || loop->iv < 0 ||
      loop->header_block >= cfg->block_count ||
      loop->latch_block >= cfg->block_count ||
      loop->preheader_block >= cfg->block_count)
    return false;

  bool changed = false;
  const char *stage = "natural-loop";
  size_t rejected_block = SIZE_MAX;
  bool *members = calloc(cfg->block_count, sizeof(*members));
  bool *latches = calloc(cfg->block_count, sizeof(*latches));
  bool *latch_members = calloc(cfg->block_count, sizeof(*latch_members));
  bool *fallthrough_exits =
      calloc(cfg->block_count, sizeof(*fallthrough_exits));
  bool *exit_blocks = calloc(cfg->block_count, sizeof(*exit_blocks));
  bool *escape_phis_inserted =
      calloc(cfg->block_count, sizeof(*escape_phis_inserted));
  size_t *fallthrough_target =
      calloc(cfg->block_count, sizeof(*fallthrough_target));
  int *defs = nyr_build_defs(f);
  int *value_map = NULL;
  size_t *escape_block_by_value = NULL;
  size_t *escape_pred_by_value = NULL;
  int64_t *escape_pred_label_by_block = NULL;
  int *escape_phi_by_value = NULL;
  nyr_inst_t *escape_phis = NULL;
  int64_t *label_map = NULL;
  int64_t *exit_label_map = NULL;
  size_t *cloned_at = NULL;
  nyr_inst_t *clones = NULL;
  nyr_inst_t *rebuilt = NULL;
  size_t clone_count = 0, clone_built = 0;
  size_t value_count = 0, direct_escape_count = 0, extra_escape_labels = 0;
  size_t extra_exit_inst_count = 0;
  size_t branch_index = SIZE_MAX, false_branch_index = SIZE_MAX;
  size_t preheader_term = SIZE_MAX;
  bool preheader_fallthrough = false;
  if (!members || !latches || !latch_members || !fallthrough_exits ||
      !exit_blocks || !escape_phis_inserted || !fallthrough_target || !defs)
    goto done;

  stage = "header-shape";
  const size_t header = loop->header_block;
  const size_t preheader = loop->preheader_block;
  const int64_t header_label = cfg->block_label[header];
  if (header_label < 0 || members[preheader] ||
      cfg->succ_offsets[preheader + 1] - cfg->succ_offsets[preheader] != 1 ||
      cfg->succ_blocks[cfg->succ_offsets[preheader]] != header)
    goto done;

  bool have_preheader_pred = false;
  size_t latch_count = 0;
  for (size_t e = cfg->pred_offsets[header]; e < cfg->pred_offsets[header + 1];
       ++e) {
    size_t pred = cfg->pred_blocks[e];
    if (pred == preheader) {
      have_preheader_pred = true;
      continue;
    }
    memset(latch_members, 0, cfg->block_count * sizeof(*latch_members));
    if (!nyr_cfg_is_backedge(cfg, pred, header) ||
        !nyr_cfg_natural_loop_blocks(cfg, pred, header, latch_members,
                                     cfg->block_count))
      goto done;
    latches[pred] = true;
    ++latch_count;
    for (size_t b = 0; b < cfg->block_count; ++b)
      members[b] |= latch_members[b];
  }
  if (!have_preheader_pred || latch_count == 0 ||
      latch_count + 1 !=
          cfg->pred_offsets[header + 1] - cfg->pred_offsets[header] ||
      !latches[loop->latch_block] || !members[header])
    goto done;

  bool found_iv_phi = false;
  const nyr_inst_t *iv_phi = NULL;
  for (size_t i = cfg->block_start[header]; i < cfg->block_end[header]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_PHI)
      continue;
    if (in->dst == loop->iv) {
      if (found_iv_phi)
        goto done;
      found_iv_phi = true;
      iv_phi = in;
    }
    if (in->dst < 0)
      goto done;
  }
  if (!found_iv_phi || !iv_phi || iv_phi->phi_incoming_len != latch_count + 1)
    goto done;
  bool found_init = false;
  size_t found_latches = 0;
  for (size_t k = 0; k < iv_phi->phi_incoming_len; ++k) {
    int value = iv_phi->phi_incoming[k].value;
    size_t pred = nyr_cfg_label_block(
        cfg, iv_phi->phi_incoming[k].predecessor_label);
    if (pred == preheader) {
      if (found_init || interchange_root_copy(f, defs, value) !=
                            interchange_root_copy(f, defs, loop->init_value))
        goto done;
      found_init = true;
    } else if (pred < cfg->block_count && latches[pred]) {
      if (!unswitch_iv_update_matches(f, defs, loop->iv, value, loop->step))
        goto done;
      ++found_latches;
    } else {
      goto done;
    }
  }
  if (!found_init || found_latches != latch_count)
    goto done;
  for (size_t latch = 0; latch < cfg->block_count; ++latch) {
    if (!latches[latch])
      continue;
    if (cfg->block_label[latch] < 0 || !members[latch])
      goto done;
    size_t end = cfg->block_end[latch];
    while (end > cfg->block_start[latch] && f->data[end - 1].op == NYIR_NOP)
      --end;
    if (end == cfg->block_start[latch] || f->data[end - 1].op != NYIR_BR ||
        f->data[end - 1].imm != header_label)
      goto done;
  }

  /*
   * The preheader must end in its direct edge to the original header.
   */
  stage = "preheader";
  for (size_t i = cfg->block_start[preheader]; i < cfg->block_end[preheader];
       ++i) {
    if (f->data[i].op == NYIR_BR && f->data[i].imm == header_label)
      preheader_term = i;
  }
  if (preheader_term == SIZE_MAX) {
    size_t last_preheader_inst = cfg->block_end[preheader];
    while (last_preheader_inst > cfg->block_start[preheader] &&
           f->data[last_preheader_inst - 1].op == NYIR_NOP)
      --last_preheader_inst;
    if (preheader + 1 != header ||
        cfg->block_end[preheader] != cfg->block_start[header] ||
        last_preheader_inst != cfg->block_end[preheader])
      goto done;
    preheader_term = cfg->block_end[preheader];
    preheader_fallthrough = true;
  } else {
    size_t last_preheader_inst = cfg->block_end[preheader];
    while (last_preheader_inst > cfg->block_start[preheader] &&
           f->data[last_preheader_inst - 1].op == NYIR_NOP)
      --last_preheader_inst;
    if (last_preheader_inst == 0 || last_preheader_inst - 1 != preheader_term)
      goto done;
  }

  stage = "loop-exits";
  size_t loop_inst_count = 0;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!members[b])
      continue;
    stage = "loop-block-label";
    rejected_block = b;
    if (((b == header || latches[b]) && cfg->block_label[b] < 0) ||
        cfg->block_end[b] - cfg->block_start[b] > SIZE_MAX - loop_inst_count)
      goto done;
    loop_inst_count += cfg->block_end[b] - cfg->block_start[b];
    for (size_t e = cfg->succ_offsets[b]; e < cfg->succ_offsets[b + 1]; ++e) {
      size_t succ = cfg->succ_blocks[e];
      if (members[succ])
        continue;
      stage = "exit-target";
      size_t resolved = unswitch_resolve_exit(f, cfg, succ);
      if (resolved >= cfg->block_count || members[resolved])
        goto done;
      exit_blocks[resolved] = true;
    }
  }
  stage = "exit-validation";
  if (loop_inst_count == 0) {
    stage = "empty-loop";
    goto done;
  }
  if (loop_inst_count > f->len) {
    stage = "loop-size";
    goto done;
  }
  bool have_exit = false;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!exit_blocks[b])
      continue;
    have_exit = true;
    if (cfg->block_label[b] < 0) {
      stage = "unlabeled-exit";
      rejected_block = b;
      goto done;
    }
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op != NYIR_PHI)
        continue;
      for (size_t k = 0; k < in->phi_incoming_len; ++k) {
        size_t pred = nyr_cfg_label_block(
            cfg, in->phi_incoming[k].predecessor_label);
        if (pred >= cfg->block_count)
          goto done;
      }
    }
  }
  if (!have_exit) {
    stage = "missing-exit";
    goto done;
  }

  /*
   * Internal fallthrough is preserved by source order. Redirect external
   * fallthrough to its resolved exit after cloning; the original may use an
   * unlabeled branch trampoline that is not part of the loop.
   */
  stage = "fallthrough";
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!members[b])
      continue;
    size_t end = cfg->block_end[b];
    while (end > cfg->block_start[b] && f->data[end - 1].op == NYIR_NOP)
      --end;
    if (end == cfg->block_start[b])
      goto done;
    nyr_op_t terminal = f->data[end - 1].op;
    if (terminal == NYIR_RET)
      goto done;
    if (terminal == NYIR_BR) {
      const nyr_inst_t *branch = &f->data[end - 1];
      size_t target = nyr_cfg_label_block(cfg, branch->imm);
      size_t resolved = target < cfg->block_count
                            ? unswitch_resolve_exit(f, cfg, target)
                            : SIZE_MAX;
      if (target < cfg->block_count && !members[target] &&
          resolved < cfg->block_count && exit_blocks[resolved]) {
        fallthrough_exits[b] = true;
        fallthrough_target[b] = resolved;
      }
      continue;
    }
    if (b + 1 < cfg->block_count && members[b + 1])
      continue;
    if (b + 1 >= cfg->block_count)
      goto done;
    size_t resolved_exit = unswitch_resolve_exit(f, cfg, b + 1);
    if (resolved_exit >= cfg->block_count || !exit_blocks[resolved_exit])
      goto done;
    fallthrough_exits[b] = true;
    fallthrough_target[b] = resolved_exit;
  }
  size_t extra_exit_branches = 0;
  for (size_t b = 0; b < cfg->block_count; ++b)
    if (fallthrough_exits[b])
      ++extra_exit_branches;
  if (extra_exit_branches > SIZE_MAX - loop_inst_count)
    goto done;
  if (extra_exit_branches > SIZE_MAX / 2u)
    goto done;
  extra_exit_inst_count = extra_exit_branches * 2u;
  if (extra_exit_inst_count > SIZE_MAX - loop_inst_count)
    goto done;

  if ((size_t)f->next_value > SIZE_MAX / sizeof(*value_map))
    goto done;
  if (cfg->block_count > SIZE_MAX / sizeof(*label_map) ||
      f->len > SIZE_MAX / sizeof(*cloned_at))
    goto done;
  value_count = (size_t)f->next_value;
  value_map = malloc(value_count * sizeof(*value_map));
  escape_block_by_value = malloc(value_count * sizeof(*escape_block_by_value));
  escape_pred_by_value = malloc(value_count * sizeof(*escape_pred_by_value));
  escape_phi_by_value = malloc(value_count * sizeof(*escape_phi_by_value));
  escape_pred_label_by_block =
      malloc(cfg->block_count * sizeof(*escape_pred_label_by_block));
  label_map = malloc(cfg->block_count * sizeof(*label_map));
  exit_label_map = malloc(cfg->block_count * sizeof(*exit_label_map));
  cloned_at = malloc(f->len * sizeof(*cloned_at));
  if (!value_map || !escape_block_by_value || !escape_pred_by_value ||
      !escape_phi_by_value || !escape_pred_label_by_block || !label_map ||
      !exit_label_map || !cloned_at)
    goto done;
  for (size_t v = 0; v < value_count; ++v) {
    value_map[v] = -1;
    escape_block_by_value[v] = SIZE_MAX;
    escape_pred_by_value[v] = SIZE_MAX;
    escape_phi_by_value[v] = -1;
  }
  for (size_t b = 0; b < cfg->block_count; ++b)
    label_map[b] = -1;
  for (size_t b = 0; b < cfg->block_count; ++b)
    exit_label_map[b] = -1;
  for (size_t b = 0; b < cfg->block_count; ++b)
    escape_pred_label_by_block[b] = -1;
  for (size_t i = 0; i < f->len; ++i)
    cloned_at[i] = SIZE_MAX;

  stage = "clone-maps";
  int64_t max_label = -1;
  for (size_t b = 0; b < cfg->block_count; ++b)
    if (cfg->block_label[b] > max_label)
      max_label = cfg->block_label[b];
  size_t value_defs = 0;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!members[b])
      continue;
    if (cfg->block_label[b] >= 0) {
      if (max_label > INT64_MAX - 1)
        goto done;
      label_map[b] = ++max_label;
    }
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      int dst = f->data[i].dst;
      if (dst < 0)
        continue;
      if ((size_t)dst >= value_count || value_map[dst] >= 0 ||
          value_defs == SIZE_MAX)
        goto done;
      ++value_defs;
    }
  }
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!fallthrough_exits[b])
      continue;
    if (max_label > INT64_MAX - 1)
      goto done;
    exit_label_map[b] = ++max_label;
  }
  if (max_label >= INT64_MAX - 1)
    goto done;
  int64_t clone_preheader_label = ++max_label;
  size_t available_values = (size_t)(INT_MAX - f->next_value);
  if (value_defs > available_values)
    goto done;
  int next_value = f->next_value;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!members[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i)
      if (f->data[i].dst >= 0)
        value_map[f->data[i].dst] = next_value++;
  }

  /*
   * Loop-defined values normally escape through an exit PHI. Also allow a
   * direct use in a single exit block when every predecessor is a loop edge
   * and the value dominates each edge; a synthetic exit PHI will merge the
   * original and cloned loop values.
   */
  stage = "escaping-values";
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (members[b])
      continue;
    rejected_block = b;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      int uses[] = {in->a, in->b, in->c, in->d, in->e, in->f};
      size_t operand_count =
          (in->op == NYIR_PHI ? 0 : sizeof(uses) / sizeof(uses[0])) +
          (in->op == NYIR_PHI ? 0 : in->extra_args_len);
      for (size_t k = 0; k < operand_count; ++k) {
        int used = k < sizeof(uses) / sizeof(uses[0])
                       ? uses[k]
                       : in->extra_args[k - sizeof(uses) / sizeof(uses[0])];
        if (used < 0 || (size_t)used >= value_count || value_map[used] < 0)
          continue;
        if (!exit_blocks[b] || in->op == NYIR_PHI) {
          stage = "escaping-direct-shape";
          goto done;
        }
        if (escape_block_by_value[used] != SIZE_MAX) {
          if (escape_block_by_value[used] != b) {
            stage = "escaping-multiple-exits";
            goto done;
          }
          continue;
        }
        size_t def = defs[used] >= 0 ? (size_t)defs[used] : SIZE_MAX;
        if (def >= f->len) {
          stage = "escaping-no-definition";
          goto done;
        }
        size_t def_block = cfg->inst_block[def];
        size_t pred_count = cfg->pred_offsets[b + 1] - cfg->pred_offsets[b];
        if (pred_count == 0) {
          stage = "escaping-no-predecessor";
          goto done;
        }
        bool direct_preds = true;
        for (size_t e = cfg->pred_offsets[b]; e < cfg->pred_offsets[b + 1];
             ++e) {
          size_t pred = cfg->pred_blocks[e];
          if (!members[pred] || cfg->block_label[pred] < 0 ||
              (def_block != pred && !nyr_cfg_dominates(cfg, def_block, pred))) {
            direct_preds = false;
            break;
          }
        }
        if (!direct_preds) {
          /*
           * Frontends often put a one-branch trampoline between a loop
           * fallthrough and its labeled return block. Preserve that original
           * edge by giving the trampoline a label for the exit PHI.
           */
          if (pred_count != 1) {
            stage = "escaping-undominated-edge";
            goto done;
          }
          size_t pred = cfg->pred_blocks[cfg->pred_offsets[b]];
          size_t source = SIZE_MAX;
          for (size_t q = 0; q < cfg->block_count; ++q) {
            if (!members[q] || !fallthrough_exits[q] ||
                fallthrough_target[q] != b)
              continue;
            bool reaches_pred = false;
            for (size_t se = cfg->succ_offsets[q];
                 se < cfg->succ_offsets[q + 1]; ++se)
              reaches_pred |= cfg->succ_blocks[se] == pred;
            if (!reaches_pred)
              continue;
            source = q;
            break;
          }
          if (members[pred] || source == SIZE_MAX ||
              cfg->pred_offsets[pred + 1] - cfg->pred_offsets[pred] != 1 ||
              cfg->pred_blocks[cfg->pred_offsets[pred]] != source) {
            stage = "escaping-undominated-edge";
            goto done;
          }
          if (escape_pred_label_by_block[pred] < 0) {
            if (max_label >= INT64_MAX - 1 || extra_escape_labels == SIZE_MAX)
              goto done;
            escape_pred_label_by_block[pred] = ++max_label;
            ++extra_escape_labels;
          }
          escape_pred_by_value[used] = pred;
        }
        escape_block_by_value[used] = b;
        if (direct_escape_count == SIZE_MAX)
          goto done;
        ++direct_escape_count;
      }
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        if (in->phi_incoming[k].value >= 0 &&
            (size_t)in->phi_incoming[k].value < value_count &&
            value_map[in->phi_incoming[k].value] >= 0) {
          size_t pred = nyr_cfg_label_block(
              cfg, in->phi_incoming[k].predecessor_label);
          if (!exit_blocks[b] || in->op != NYIR_PHI ||
              pred >= cfg->block_count || !members[pred]) {
            stage = "escaping-phi-edge";
            goto done;
          }
        }
    }
  }
  if (direct_escape_count > available_values - value_defs)
    goto done;
  for (size_t v = 0; v < value_count; ++v)
    if (escape_block_by_value[v] != SIZE_MAX)
      escape_phi_by_value[v] = next_value++;

  /*
   * Prefer invariant conditionals whose two edges stay in the loop. The
   * bounded one-sided case below additionally specializes a proven-positive,
   * pure-control loop header when the opposite edge resolves to an exit.
   */
  stage = "invariant-branch";
  size_t branch_block = SIZE_MAX, false_block = SIZE_MAX;
  size_t one_sided_exit = SIZE_MAX, one_sided_internal = SIZE_MAX;
  bool one_sided_exit_on_true = false;
  int condition = -1;
  for (size_t b = 0; b < cfg->block_count && branch_index == SIZE_MAX; ++b) {
    if (!members[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op != NYIR_BR_IF || in->a < 0 || (size_t)in->a >= value_count ||
          value_map[in->a] >= 0)
        continue;
      size_t true_block = nyr_cfg_label_block(cfg, in->imm);
      if (true_block >= cfg->block_count)
        continue;
      size_t other = SIZE_MAX;
      for (size_t e = cfg->succ_offsets[b]; e < cfg->succ_offsets[b + 1]; ++e) {
        size_t succ = cfg->succ_blocks[e];
        if (succ != true_block) {
          if (other != SIZE_MAX)
            other = SIZE_MAX;
          else
            other = succ;
        }
      }
      if (other >= cfg->block_count || other == true_block)
        continue;
      size_t next = i + 1;
      while (next < cfg->block_end[b] && f->data[next].op == NYIR_NOP)
        ++next;
      size_t candidate_false = SIZE_MAX;
      size_t candidate_false_branch = SIZE_MAX;
      if (next < cfg->block_end[b]) {
        if (f->data[next].op != NYIR_BR)
          continue;
        candidate_false = nyr_cfg_label_block(cfg, f->data[next].imm);
        if (candidate_false != other)
          continue;
        candidate_false_branch = next;
      } else {
        if (b + 1 != other)
          continue;
      }
      bool true_inside = members[true_block];
      bool false_inside = members[other];
      if (true_inside != false_inside) {
        size_t exit_target = true_inside
                                 ? unswitch_resolve_exit(f, cfg, other)
                                 : unswitch_resolve_exit(f, cfg, true_block);
        size_t internal_target = true_inside ? true_block : other;
        if (exit_target >= cfg->block_count || !exit_blocks[exit_target])
          continue;
        branch_index = i;
        branch_block = b;
        false_block = candidate_false;
        false_branch_index = candidate_false_branch;
        condition = in->a;
        one_sided_exit = exit_target;
        one_sided_internal = internal_target;
        one_sided_exit_on_true = !true_inside;
        break;
      }
      if (!true_inside)
        continue;
      false_block = candidate_false;
      false_branch_index = candidate_false_branch;
      branch_index = i;
      branch_block = b;
      condition = in->a;
      break;
    }
  }
  if (branch_index == SIZE_MAX || condition < 0 || branch_block == SIZE_MAX)
    goto done;

  if (one_sided_exit < cfg->block_count) {
    if (preheader_fallthrough || direct_escape_count)
      goto done;
    /*
     * Moving an early exit to the preheader skips the loop header. Require
     * SCEV to prove at least one iteration and the header to be pure control;
     * the non-exiting dispatch still targets the header so its PHIs execute.
     */
    bool header_body_edge = false;
    for (size_t e = cfg->succ_offsets[header];
         e < cfg->succ_offsets[header + 1]; ++e)
      if (cfg->succ_blocks[e] == branch_block)
        header_body_edge = true;
    int64_t exit_label = cfg->block_label[one_sided_exit];
    int64_t internal_label = cfg->block_label[one_sided_internal];
    int64_t preheader_label = cfg->block_label[header];
    bool pure_prefix = true;
    for (size_t i = cfg->block_start[branch_block]; i < branch_index; ++i)
      if (!unswitch_control_inst_is_pure(&f->data[i]) ||
          f->data[i].op == NYIR_BR || f->data[i].op == NYIR_BR_IF)
        pure_prefix = false;
    if (!loop->trip_count_known || loop->trip_count == 0 || !header_body_edge ||
        !unswitch_header_is_pure_control(f, cfg, header) || !pure_prefix ||
        exit_label < 0 || internal_label < 0 || preheader_label < 0 ||
        preheader_term >= f->len || false_branch_index == preheader_term)
      goto done;
    stage = "one-sided-rebuild";
    if (f->len == SIZE_MAX || f->len + 1 > SIZE_MAX / sizeof(*rebuilt))
      goto done;
    size_t new_len = f->len + 1;
    rebuilt = calloc(new_len, sizeof(*rebuilt));
    if (!rebuilt)
      goto done;
    size_t out = 0;
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t moved = f->data[i];
      if (i == preheader_term) {
        nyr_inst_t dispatch = moved;
        dispatch.op = NYIR_BR_IF;
        dispatch.dst = dispatch.b = dispatch.c = dispatch.d = dispatch.e =
            dispatch.f = -1;
        dispatch.a = condition;
        dispatch.imm = one_sided_exit_on_true ? exit_label : preheader_label;
        rebuilt[out++] = dispatch;
        rebuilt[out++] = (nyr_inst_t){
            .op = NYIR_BR,
            .dst = -1,
            .a = -1,
            .b = -1,
            .c = -1,
            .d = -1,
            .e = -1,
            .f = -1,
            .effects = NYIR_EFFECT_CONTROL,
            .imm = one_sided_exit_on_true ? preheader_label : exit_label};
        continue;
      }
      if (i == branch_index) {
        moved.op = NYIR_BR;
        moved.dst = moved.a = moved.b = moved.c = moved.d = moved.e = moved.f =
            -1;
        moved.imm = internal_label;
      } else if (i == false_branch_index) {
        nyr_inst_discard(&moved);
      }
      rebuilt[out++] = moved;
    }
    if (out != new_len)
      goto done;
    free(f->data);
    f->data = rebuilt;
    f->len = new_len;
    f->cap = new_len;
    rebuilt = NULL;
    if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
      ny_dbg_heuristic_event(
          "LOOP_UNSWITCH",
          "decision=accept kind=one-sided header=L%lld branch=%zu block=L%lld "
          "condition=v%d exit=L%lld internal=L%lld trip=%llu",
          (long long)header_label, branch_index,
          (long long)cfg->block_label[branch_block], condition,
          (long long)exit_label,
          (long long)cfg->block_label[one_sided_internal],
          (unsigned long long)loop->trip_count);
    changed = true;
    goto done;
  }
  if (false_block < cfg->block_count && exit_blocks[false_block])
    goto done;

  /*
   * Duplicating a larger body needs profile evidence of a hot invariant
   * branch. This pass has no profile counts, so bound code growth instead of
   * cloning medium and large loops on a static guess.
   */
  if (loop_inst_count > 32) {
    if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
      ny_dbg_heuristic_event(
          "LOOP_UNSWITCH",
          "decision=reject stage=profitability reason=clone-budget "
          "body-insts=%zu limit=32",
          loop_inst_count);
    goto done;
  }

  stage = "clone-instructions";
  clones = calloc(loop_inst_count + extra_exit_inst_count, sizeof(*clones));
  if (!clones)
    goto done;
  for (size_t i = 0; i < f->len; ++i) {
    size_t b = cfg->inst_block[i];
    if (!members[b])
      continue;
    nyr_inst_t *copy = &clones[clone_built];
    if (!unswitch_copy_inst(&f->data[i], copy))
      goto done;
    cloned_at[i] = clone_built++;
    if (copy->dst >= 0)
      copy->dst = value_map[copy->dst];
    int *ops[] = {&copy->a, &copy->b, &copy->c, &copy->d, &copy->e, &copy->f};
    for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
      *ops[k] = unswitch_value(value_map, value_count, *ops[k]);
    for (size_t k = 0; k < copy->extra_args_len; ++k)
      copy->extra_args[k] =
          unswitch_value(value_map, value_count, copy->extra_args[k]);
    if (copy->op == NYIR_LABEL) {
      if (label_map[b] < 0)
        goto done;
      copy->imm = label_map[b];
    } else if (copy->op == NYIR_BR || copy->op == NYIR_BR_IF) {
      size_t target = nyr_cfg_label_block(cfg, copy->imm);
      size_t resolved_target = target < cfg->block_count
                                   ? unswitch_resolve_exit(f, cfg, target)
                                   : SIZE_MAX;
      if (target >= cfg->block_count ||
          (!members[target] && (resolved_target >= cfg->block_count ||
                                !exit_blocks[resolved_target])))
        goto done;
      if (members[target]) {
        if (label_map[target] < 0)
          goto done;
        copy->imm = label_map[target];
      } else if (fallthrough_exits[b]) {
        copy->imm = exit_label_map[b];
        if (copy->imm < 0)
          goto done;
      }
    }
    for (size_t k = 0; k < copy->phi_incoming_len; ++k) {
      nyr_phi_incoming_t *inc = &copy->phi_incoming[k];
      size_t pred = nyr_cfg_label_block(cfg, inc->predecessor_label);
      if (pred >= cfg->block_count || (!members[pred] && pred != preheader))
        goto done;
      if (members[pred]) {
        if (label_map[pred] < 0)
          goto done;
        inc->predecessor_label = label_map[pred];
      } else if (pred == preheader && b == header) {
        inc->predecessor_label = clone_preheader_label;
      }
      inc->value = unswitch_value(value_map, value_count, inc->value);
    }
    if (fallthrough_exits[b] && i + 1 == cfg->block_end[b]) {
      clones[clone_built++] = (nyr_inst_t){.op = NYIR_LABEL,
                                           .dst = -1,
                                           .a = -1,
                                           .b = -1,
                                           .c = -1,
                                           .d = -1,
                                           .e = -1,
                                           .f = -1,
                                           .imm = exit_label_map[b]};
      clones[clone_built++] =
          (nyr_inst_t){.op = NYIR_BR,
                       .dst = -1,
                       .a = -1,
                       .b = -1,
                       .c = -1,
                       .d = -1,
                       .e = -1,
                       .f = -1,
                       .effects = NYIR_EFFECT_CONTROL,
                       .imm = cfg->block_label[fallthrough_target[b]]};
    }
  }
  clone_count = clone_built;
  if (clone_count != loop_inst_count + extra_exit_inst_count ||
      cloned_at[branch_index] == SIZE_MAX)
    goto done;

  /*
   * The original specializes to the true edge. The clone keeps the false
   * edge by replacing only its invariant conditional with a NOP.
   */
  nyr_inst_t *original_branch = &f->data[branch_index];
  if (original_branch->op != NYIR_BR_IF)
    goto done;
  original_branch = &clones[cloned_at[branch_index]];
  nyr_inst_discard(original_branch);

  /*
   * A cloned exit adds one predecessor per original loop-exit edge. Duplicate
   * those exit-PHI inputs with the cloned predecessor label and cloned SSA
   * value; external predecessor inputs remain unchanged.
   */
  stage = "exit-phi-remap";
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!exit_blocks[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      nyr_inst_t *phi = &f->data[i];
      if (phi->op != NYIR_PHI)
        continue;
      size_t extra = 0;
      for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
        size_t pred = nyr_cfg_label_block(
            cfg, phi->phi_incoming[k].predecessor_label);
        if (pred < cfg->block_count && members[pred])
          ++extra;
      }
      if (extra == 0)
        continue;
      if (extra > SIZE_MAX - phi->phi_incoming_len ||
          phi->phi_incoming_len + extra > SIZE_MAX / sizeof(*phi->phi_incoming))
        goto done;
      size_t new_len = phi->phi_incoming_len + extra;
      nyr_phi_incoming_t *incoming =
          realloc(phi->phi_incoming, new_len * sizeof(*incoming));
      if (!incoming)
        goto done;
      phi->phi_incoming = incoming;
      size_t out = phi->phi_incoming_len;
      for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
        size_t pred = nyr_cfg_label_block(
            cfg, phi->phi_incoming[k].predecessor_label);
        if (pred >= cfg->block_count || !members[pred])
          continue;
        int64_t clone_pred =
            fallthrough_exits[pred] ? exit_label_map[pred] : label_map[pred];
        if (clone_pred < 0)
          goto done;
        phi->phi_incoming[out++] = (nyr_phi_incoming_t){
            .value = unswitch_value(value_map, value_count,
                                    phi->phi_incoming[k].value),
            .predecessor_label = clone_pred};
      }
      phi->phi_incoming_len = new_len;
    }
  }

  if (direct_escape_count) {
    escape_phis = calloc(value_count, sizeof(*escape_phis));
    if (!escape_phis)
      goto done;
    for (size_t v = 0; v < value_count; ++v) {
      size_t b = escape_block_by_value[v];
      if (b == SIZE_MAX)
        continue;
      size_t pred_count = cfg->pred_offsets[b + 1] - cfg->pred_offsets[b];
      if (pred_count == 0 || pred_count > SIZE_MAX / 2 ||
          pred_count * 2 > SIZE_MAX / sizeof(nyr_phi_incoming_t) ||
          escape_phi_by_value[v] < 0 || value_map[v] < 0)
        goto done;
      nyr_phi_incoming_t *incoming = malloc(pred_count * 2 * sizeof(*incoming));
      if (!incoming)
        goto done;
      size_t out = 0;
      size_t trampoline = escape_pred_by_value[v];
      if (trampoline != SIZE_MAX) {
        size_t source = SIZE_MAX;
        for (size_t q = 0; q < cfg->block_count; ++q)
          if (members[q] && fallthrough_exits[q] &&
              fallthrough_target[q] == b) {
            bool reaches_trampoline = false;
            for (size_t se = cfg->succ_offsets[q];
                 se < cfg->succ_offsets[q + 1]; ++se)
              reaches_trampoline |= cfg->succ_blocks[se] == trampoline;
            if (!reaches_trampoline)
              continue;
            source = q;
            break;
          }
        int64_t clone_pred =
            source < cfg->block_count ? exit_label_map[source] : -1;
        if (source == SIZE_MAX || clone_pred < 0 ||
            escape_pred_label_by_block[trampoline] < 0) {
          free(incoming);
          goto done;
        }
        incoming[out++] = (nyr_phi_incoming_t){
            .value = (int)v,
            .predecessor_label = escape_pred_label_by_block[trampoline]};
        incoming[out++] = (nyr_phi_incoming_t){.value = value_map[v],
                                               .predecessor_label = clone_pred};
      } else {
        for (size_t e = cfg->pred_offsets[b]; e < cfg->pred_offsets[b + 1];
             ++e) {
          size_t pred = cfg->pred_blocks[e];
          int64_t clone_pred =
              fallthrough_exits[pred] ? exit_label_map[pred] : label_map[pred];
          if (!members[pred] || cfg->block_label[pred] < 0 || clone_pred < 0) {
            free(incoming);
            goto done;
          }
          incoming[out++] = (nyr_phi_incoming_t){
              .value = (int)v, .predecessor_label = cfg->block_label[pred]};
          incoming[out++] = (nyr_phi_incoming_t){
              .value = value_map[v], .predecessor_label = clone_pred};
        }
      }
      escape_phis[v] = (nyr_inst_t){.op = NYIR_PHI,
                                    .dst = escape_phi_by_value[v],
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .phi_incoming = incoming,
                                    .phi_incoming_len = out};
    }
  }

  stage = "rebuild";
  if (clone_count == SIZE_MAX)
    goto done;
  size_t insert_count = clone_count + 1;
  if (insert_count > SIZE_MAX - f->len)
    goto done;
  size_t extra_preheader = preheader_fallthrough ? 1 : 0;
  if (extra_preheader > SIZE_MAX - f->len - insert_count)
    goto done;
  size_t new_len = f->len + insert_count + extra_preheader;
  if (direct_escape_count > SIZE_MAX - new_len ||
      extra_escape_labels > SIZE_MAX - new_len - direct_escape_count ||
      new_len + direct_escape_count + extra_escape_labels == SIZE_MAX ||
      new_len + direct_escape_count + extra_escape_labels + 1 >
          SIZE_MAX / sizeof(*rebuilt))
    goto done;
  new_len += direct_escape_count + extra_escape_labels + 1;
  rebuilt = calloc(new_len, sizeof(*rebuilt));
  if (!rebuilt)
    goto done;
  size_t out = 0;
  for (size_t i = 0; i < f->len; ++i) {
    size_t b = cfg->inst_block[i];
    nyr_inst_t moved = f->data[i];
    if (i == cfg->block_start[b] && escape_pred_label_by_block[b] >= 0)
      rebuilt[out++] = (nyr_inst_t){.op = NYIR_LABEL,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = escape_pred_label_by_block[b]};
    if (preheader_fallthrough && i == preheader_term) {
      nyr_inst_t dispatch = f->data[branch_index];
      dispatch.op = NYIR_BR_IF;
      dispatch.dst = dispatch.b = dispatch.c = dispatch.d = dispatch.e =
          dispatch.f = -1;
      dispatch.a = condition;
      dispatch.imm = header_label;
      dispatch.effects = NYIR_EFFECT_CONTROL;
      rebuilt[out++] = dispatch;
      rebuilt[out++] = (nyr_inst_t){.op = NYIR_LABEL,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = clone_preheader_label};
      rebuilt[out++] = (nyr_inst_t){.op = NYIR_BR,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .effects = NYIR_EFFECT_CONTROL,
                                    .imm = label_map[header]};
    } else if (!preheader_fallthrough && i == preheader_term) {
      nyr_inst_t dispatch = f->data[preheader_term];
      dispatch.op = NYIR_BR_IF;
      dispatch.dst = dispatch.b = dispatch.c = dispatch.d = dispatch.e =
          dispatch.f = -1;
      dispatch.a = condition;
      rebuilt[out++] = dispatch;
      rebuilt[out++] = (nyr_inst_t){.op = NYIR_LABEL,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = clone_preheader_label};
      rebuilt[out++] = (nyr_inst_t){.op = NYIR_BR,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .effects = NYIR_EFFECT_CONTROL,
                                    .imm = label_map[header]};
      continue;
    }
    if (!members[b] && !escape_phis_inserted[b] && moved.op != NYIR_LABEL &&
        moved.op != NYIR_PHI) {
      for (size_t v = 0; v < value_count; ++v) {
        if (escape_block_by_value[v] != b)
          continue;
        rebuilt[out++] = escape_phis[v];
        escape_phis[v].phi_incoming = NULL;
      }
      escape_phis_inserted[b] = true;
    }
    if (!members[b] && moved.op != NYIR_PHI) {
      for (size_t v = 0; v < value_count; ++v) {
        if (escape_block_by_value[v] != b)
          continue;
        int *ops[] = {&moved.a, &moved.b, &moved.c,
                      &moved.d, &moved.e, &moved.f};
        for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
          if (*ops[k] == (int)v)
            *ops[k] = escape_phi_by_value[v];
        for (size_t k = 0; k < moved.extra_args_len; ++k)
          if (moved.extra_args[k] == (int)v)
            moved.extra_args[k] = escape_phi_by_value[v];
      }
    }
    if (i == branch_index) {
      moved.op = NYIR_BR;
      moved.dst = moved.a = moved.b = moved.c = moved.d = moved.e = moved.f =
          -1;
    } else if (i == false_branch_index) {
      nyr_inst_discard(&moved);
    }
    rebuilt[out++] = moved;
  }
  if (out + clone_count != new_len)
    goto done;
  memcpy(&rebuilt[out], clones, clone_count * sizeof(*clones));
  out += clone_count;

  free(f->data);
  f->data = rebuilt;
  f->len = new_len;
  f->cap = new_len;
  f->next_value = next_value;
  rebuilt = NULL;
  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event(
        "LOOP_UNSWITCH",
        "decision=accept kind=clone header=L%lld branch=%zu block=L%lld "
        "condition=v%d body-insts=%zu escaping-values=%zu",
        (long long)header_label, branch_index,
        (long long)cfg->block_label[branch_block], condition, loop_inst_count,
        direct_escape_count);
  free(clones);
  clones = NULL;
  clone_count = 0;
  changed = true;

done:
  if (!changed && ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event("LOOP_UNSWITCH",
                           "decision=reject header=L%lld stage=%s block=%zu "
                           "label=L%lld",
                           (long long)loop->header_label, stage, rejected_block,
                           (long long)(rejected_block < cfg->block_count
                                           ? cfg->block_label[rejected_block]
                                           : -1));
  if (clones) {
    for (size_t i = 0; i < clone_built; ++i)
      nyr_inst_discard(&clones[i]);
  }
  free(clones);
  if (escape_phis) {
    for (size_t v = 0; v < value_count; ++v)
      if (escape_phis[v].phi_incoming)
        nyr_inst_discard(&escape_phis[v]);
  }
  free(escape_phis);
  free(rebuilt);
  free(cloned_at);
  free(exit_label_map);
  free(label_map);
  free(value_map);
  free(escape_phi_by_value);
  free(escape_pred_by_value);
  free(escape_pred_label_by_block);
  free(escape_block_by_value);
  free(fallthrough_target);
  free(exit_blocks);
  free(escape_phis_inserted);
  free(fallthrough_exits);
  free(latch_members);
  free(latches);
  free(members);
  free(defs);
  return changed;
}

/*
 * Loop unswitching is restricted to a verified natural loop with a single
 * preheader and direct latches sharing one induction step
 * with an identified induction PHI and any additional header recurrences
 * cloned by SSA remapping. Loop-defined values may escape only through
 * remapped exit PHIs; unsupported exits and noncanonical branch edges fail
 * closed.
 */
static bool unswitch_has_invariant_candidate(
    const nyr_func_t *f, const nyr_cfg_t *cfg, const int *defs,
    const nyr_scev_loop_t *loop, bool *members, bool *latch_members) {
  if (!f || !cfg || !defs || !loop || !members || !latch_members ||
      loop->iv < 0 || loop->header_block >= cfg->block_count ||
      loop->latch_block >= cfg->block_count ||
      loop->preheader_block >= cfg->block_count)
    return false;
  size_t header = loop->header_block;
  size_t preheader = loop->preheader_block;
  if (cfg->block_label[header] < 0 ||
      cfg->succ_offsets[preheader + 1] - cfg->succ_offsets[preheader] != 1 ||
      cfg->succ_blocks[cfg->succ_offsets[preheader]] != header)
    return false;
  memset(members, 0, cfg->block_count * sizeof(*members));
  bool have_preheader_pred = false;
  bool has_latch = false;
  size_t latch_count = 0;
  for (size_t e = cfg->pred_offsets[header]; e < cfg->pred_offsets[header + 1];
       ++e) {
    size_t pred = cfg->pred_blocks[e];
    if (pred == preheader) {
      have_preheader_pred = true;
      continue;
    }
    memset(latch_members, 0, cfg->block_count * sizeof(*latch_members));
    if (!nyr_cfg_is_backedge(cfg, pred, header) ||
        !nyr_cfg_natural_loop_blocks(cfg, pred, header, latch_members,
                                     cfg->block_count))
      return false;
    if (pred == loop->latch_block)
      has_latch = true;
    ++latch_count;
    for (size_t b = 0; b < cfg->block_count; ++b)
      members[b] |= latch_members[b];
  }
  if (!have_preheader_pred || latch_count == 0 ||
      latch_count + 1 !=
          cfg->pred_offsets[header + 1] - cfg->pred_offsets[header] ||
      !has_latch || !members[header] || members[preheader])
    return false;
  size_t value_count = (size_t)f->next_value;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!members[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op != NYIR_BR_IF || in->a < 0 || (size_t)in->a >= value_count)
        continue;
      int def_pc = defs[in->a];
      if (def_pc < 0 || !members[cfg->inst_block[(size_t)def_pc]])
        return true;
    }
  }
  return false;
}

bool nyr_loop_unswitch(nyr_func_t *f) {
  if (!f || f->len < 8 || f->next_value <= 0)
    return true;

  nyr_scev_info_t info = {0};
  if (!nyr_scev_analyze(f, &info)) {
    nyr_scev_free(&info);
    return false;
  }
  if (info.count == 0) {
    nyr_scev_free(&info);
    return true;
  }
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg)) {
    nyr_scev_free(&info);
    nyr_cfg_free(&cfg);
    return false;
  }
  int *defs = nyr_build_defs(f);
  bool *members = cfg.block_count
                      ? malloc(cfg.block_count * sizeof(*members))
                      : NULL;
  bool *latch_members =
      cfg.block_count ? malloc(cfg.block_count * sizeof(*latch_members)) : NULL;
  if (!defs || (cfg.block_count && (!members || !latch_members))) {
    free(latch_members);
    free(members);
    free(defs);
    nyr_scev_free(&info);
    nyr_cfg_free(&cfg);
    return false;
  }
  for (size_t li = 0; li < info.count; ++li) {
    const nyr_scev_loop_t *loop = &info.loops[li];
    if (!unswitch_has_invariant_candidate(f, &cfg, defs, loop, members,
                                          latch_members))
      continue;
    nyr_func_t candidate = {0};
    if (!nyr_ir_func_clone(f, &candidate)) {
      free(latch_members);
      free(members);
      free(defs);
      nyr_scev_free(&info);
      nyr_cfg_free(&cfg);
      return false;
    }
    nyr_cfg_t candidate_cfg = {0};
    if (!nyr_cfg_build(&candidate, &candidate_cfg)) {
      nyr_ir_func_free(&candidate);
      nyr_cfg_free(&candidate_cfg);
      continue;
    }
    bool changed = unswitch_try_one(&candidate, &candidate_cfg, loop);
    nyr_cfg_free(&candidate_cfg);
    char err[256] = {0};
    if (changed && nyr_ir_verify(&candidate, err, sizeof(err))) {
      nyr_func_replace(f, &candidate);
      nyr_ir_func_free(&candidate);
      free(latch_members);
      free(members);
      free(defs);
      nyr_scev_free(&info);
      nyr_cfg_free(&cfg);
      return true;
    }
    if (changed && ny_dbg_is_enabled(NY_DBG_HEURISTIC))
      ny_dbg_heuristic_event("LOOP_UNSWITCH",
                             "decision=reject stage=verify error=%s", err);
    nyr_ir_func_free(&candidate);
  }
  free(latch_members);
  free(members);
  free(defs);
  nyr_scev_free(&info);
  nyr_cfg_free(&cfg);
  return true;
}

/*
 * Fully unroll a small canonical SSA counted loop. This complements the
 * local-slot unroller in advanced.c: header PHIs are substituted with the
 * proven initial/backedge values, while the single-block body is cloned in
 * source order. The strict shape keeps CFG remapping local and makes this
 * useful before vectorization exposes constants in the unrolled body.
 */
static int lu_remap_value(const int *map, size_t count, int value) {
  if (value < 0 || (size_t)value >= count || map[value] < 0)
    return value;
  return map[value];
}

static bool lu_scalar_pure_op(const nyr_inst_t *in) {
  if (!in || in->symbol || in->extra_args || in->arg_sizes ||
      in->phi_incoming || nyr_effective_effects(in) != NYIR_EFFECT_NONE)
    return false;
  switch (in->op) {
  case NYIR_NOP:
  case NYIR_CONST_I64:
  case NYIR_CONST_F64:
  case NYIR_CONST_F32:
  case NYIR_COPY:
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_MUL_I64:
  case NYIR_AND_I64:
  case NYIR_OR_I64:
  case NYIR_XOR_I64:
  case NYIR_SHL_I64:
  case NYIR_SAR_I64:
  case NYIR_ROR_I64:
  case NYIR_CMP_I64:
  case NYIR_ADD_F64:
  case NYIR_SUB_F64:
  case NYIR_MUL_F64:
  case NYIR_CMP_F64:
  case NYIR_ADD_F32:
  case NYIR_SUB_F32:
  case NYIR_MUL_F32:
  case NYIR_CMP_F32:
  case NYIR_SELECT_I64:
  case NYIR_VEC8_SET1_I64:
  case NYIR_VEC8_ADD_I64:
  case NYIR_VEC8_SUB_I64:
  case NYIR_VEC8_MUL_I64:
  case NYIR_VEC8_AND_I64:
  case NYIR_VEC8_OR_I64:
  case NYIR_VEC8_XOR_I64:
  case NYIR_VEC8_CMP_I64:
  case NYIR_VEC8_SELECT_I64:
    return true;
  default:
    return false;
  }
}

/*
 * Division may trap, so preserve its original block and iteration order.
 */
static bool lu_clone_ordered_division(const nyr_inst_t *in) {
  return in &&
         (in->op == NYIR_DIV_I64 ||
          (in->op == NYIR_MOD_I64 && !getenv("NYTRIX_NO_UNROLL_MOD"))) &&
         !in->symbol && !in->extra_args && !in->arg_sizes &&
         !in->phi_incoming && nyr_effective_effects(in) == NYIR_EFFECT_MAY_TRAP;
}

/*
 * A raw scalar load is cloneable when the clone preserves source order and
 * the load cannot write memory, call, or touch locals. A read-only loop body
 * is otherwise pure, so repeating the same loads in the same iteration order
 * is equivalent to executing the original loop. A MAY_TRAP load remains
 * ordered with the surrounding cloned instructions.
 */
static bool lu_clone_memory_read_mode(const nyr_inst_t *in, bool tiny) {
  if (!in || (in->op != NYIR_LOAD_I64 && !(tiny && in->op == NYIR_VEC8_LOAD_I64)) ||
      in->symbol || in->extra_args ||
      in->arg_sizes || in->phi_incoming)
    return false;
  unsigned effects = nyr_effective_effects(in);
  return (effects &
          (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_CALL | NYIR_EFFECT_CONTROL |
           NYIR_EFFECT_WRITE_LOCAL | NYIR_EFFECT_READ_LOCAL)) == 0;
}

/*
 * A plain memory store is cloneable too: the unrolled body replays every
 * iteration in source order, so loads and stores keep their program order
 * (small fixed-trip limb loops such as mont64's write their accumulator).
 */
static bool lu_clone_memory_write_mode(const nyr_inst_t *in, bool tiny) {
  if (!in || (in->op != NYIR_STORE_I64 && !(tiny && in->op == NYIR_VEC8_STORE_I64)) ||
      in->symbol || in->extra_args ||
      in->arg_sizes || in->phi_incoming)
    return false;
  unsigned effects = nyr_effective_effects(in);
  return (effects & (NYIR_EFFECT_CALL | NYIR_EFFECT_CONTROL |
                     NYIR_EFFECT_WRITE_LOCAL | NYIR_EFFECT_READ_LOCAL)) == 0;
}

static bool lu_clone_memory_read(const nyr_inst_t *in) {
  return lu_clone_memory_read_mode(in, false);
}

static bool lu_clone_memory_write(const nyr_inst_t *in) {
  return lu_clone_memory_write_mode(in, false);
}

static bool lu_clone_reject(const nyr_scev_loop_t *loop, const char *reason) {
  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event("LOOP_UNROLL_SSA",
                           "multi-block clone rejected header=L%lld reason=%s",
                           (long long)(loop ? loop->header_label : -1), reason);
  return false;
}

/*
 * Clone a small counted loop whose body contains nested control flow. The
 * single-block unroller below remains the cheaper path; this path accepts
 * scalar operations and ordered calls, with one header guard, one latch, and
 * one exit. Calls are copied in iteration order, never hoisted or reordered.
 * It is useful when a short outer loop carries constants into a nested loop:
 * after cloning, ordinary propagation and unrolling can specialize the inner
 * loops independently.
 *
 * Nested-control loops that are profitable to unroll are often larger than a
 * single block. Keep a hard expanded-size cap, but allow a small counted
 * outer loop with several guarded bodies to be cloned when the trip count is
 * known. The block/value allocation below still bounds the clone at 4096
 * instructions.
 */
#define LU_CFG_CLONE_MAX_EXPANDED_INSTS 1024u

/*
 * A side exit every clone may keep branching to unchanged: a labeled block
 * outside the loop that only returns (`if count >= 4 { return true }` in a
 * search loop). It has no PHI and reads no loop-defined value, so it is
 * indifferent to which iteration reached it, and ending in RET it leads
 * nowhere else. NYTRIX_NO_UNROLL_SIDE_EXIT=1 rejects such loops again.
 */
static bool lu_side_exit_block(const nyr_func_t *work, const nyr_cfg_t *cfg,
                               const bool *members, size_t to) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_UNROLL_SIDE_EXIT");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  if (disabled || to >= cfg->block_count || members[to] ||
      cfg->block_label[to] < 0 ||
      cfg->succ_offsets[to + 1] != cfg->succ_offsets[to])
    return false;
  bool saw_ret = false;
  for (size_t i = cfg->block_start[to]; i < cfg->block_end[to]; ++i) {
    const nyr_inst_t *in = &work->data[i];
    switch (in->op) {
    case NYIR_LABEL:
    case NYIR_NOP:
    case NYIR_CONST_I64:
      break;
    case NYIR_RET:
      saw_ret = true;
      break;
    default:
      return false;
    }
    const int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (int k = 0; k < 6; ++k) {
      int v = ops[k];
      if (v < 0)
        continue;
      for (size_t b = 0; b < cfg->block_count; ++b) {
        if (!members[b])
          continue;
        for (size_t j = cfg->block_start[b]; j < cfg->block_end[b]; ++j)
          if (work->data[j].dst == v)
            return false;
      }
    }
    if (in->extra_args_len || in->phi_incoming_len)
      return false;
  }
  return saw_ret;
}

static bool lu_try_clone_cfg_values(nyr_func_t *work,
                                    const nyr_scev_loop_t *loop,
                                    const nyr_cfg_t *cfg, const bool *members,
                                    const int64_t *iv_values, bool tiny);

static bool lu_try_clone_cfg(nyr_func_t *work, const nyr_scev_loop_t *loop,
                             const nyr_cfg_t *cfg, const bool *members) {
  return lu_try_clone_cfg_values(work, loop, cfg, members, NULL, false);
}

static bool lu_try_clone_cfg_values(nyr_func_t *work,
                                    const nyr_scev_loop_t *loop,
                                    const nyr_cfg_t *cfg, const bool *members,
                                    const int64_t *iv_values, bool tiny) {
  if (!work || !loop || !cfg || !members || !loop->trip_count_known ||
      loop->trip_count < (tiny ? 1u : 2u) || loop->trip_count > 16 ||
      (!iv_values && loop->step == 0) ||
      loop->iv < 0 || loop->iv >= work->next_value)
    return lu_clone_reject(loop, "loop-shape");

  const size_t trips = (size_t)loop->trip_count;
  const size_t h = loop->header_block, l = loop->latch_block;
  const size_t p = loop->preheader_block, nb = cfg->block_count;
  if (h >= nb || l >= nb || p >= nb || h == l || !members[h] || !members[l])
    return lu_clone_reject(loop, "block-index");

  size_t first_block = nb, last_block = 0, member_count = 0;
  size_t loop_inst_count = 0;
  int64_t next_label = 0;
  for (size_t b = 0; b < nb; ++b) {
    if (cfg->block_label[b] == INT64_MAX)
      return lu_clone_reject(loop, "label-overflow");
    if (cfg->block_label[b] >= next_label)
      next_label = cfg->block_label[b] + 1;
    if (!members[b])
      continue;
    if (cfg->block_start[b] >= cfg->block_end[b]) {
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event(
            "LOOP_UNROLL_SSA",
            "multi-block clone invalid block header=L%lld block=%zu label=%lld "
            "start=%zu end=%zu",
            (long long)loop->header_label, b, (long long)cfg->block_label[b],
            cfg->block_start[b], cfg->block_end[b]);
      return lu_clone_reject(loop, "invalid-loop-block");
    }
    if (b < first_block)
      first_block = b;
    if (b > last_block)
      last_block = b;
    ++member_count;
    loop_inst_count += cfg->block_end[b] - cfg->block_start[b];
  }
  if (!member_count || next_label <= 0 ||
      loop_inst_count > LU_CFG_CLONE_MAX_EXPANDED_INSTS ||
      loop_inst_count > SIZE_MAX / trips ||
      loop_inst_count * trips > LU_CFG_CLONE_MAX_EXPANDED_INSTS ||
      member_count > (SIZE_MAX - loop_inst_count) / trips) {
    return lu_clone_reject(loop, "code-size");
  }

  /*
   * Outside control may enter only through the unique loop preheader.
   */
  size_t preheader_edges = 0;
  for (size_t b = 0; b < nb; ++b) {
    for (size_t e = cfg->succ_offsets[b]; e < cfg->succ_offsets[b + 1]; ++e) {
      size_t to = cfg->succ_blocks[e];
      if (!members[to] || members[b])
        continue;
      if (b != p || to != h)
        return lu_clone_reject(loop, "external-loop-entry");
      ++preheader_edges;
    }
  }
  if (preheader_edges != 1)
    return lu_clone_reject(loop, "preheader-edge-count");

  /*
   * The header has one counted-loop guard and one false edge out.
   */
  size_t guard = SIZE_MAX, guard_true = SIZE_MAX, exit_block = SIZE_MAX;
  size_t header_exit_branch = SIZE_MAX;
  bool synthesize_exit_label = false;
  int64_t exit_label = -1;
  size_t header_external_preds = 0;
  for (size_t e = cfg->pred_offsets[h]; e < cfg->pred_offsets[h + 1]; ++e) {
    size_t pred = cfg->pred_blocks[e];
    if (pred == p)
      ++header_external_preds;
    else if (pred != l)
      return lu_clone_reject(loop, "header-predecessor");
  }
  if (header_external_preds != 1 ||
      cfg->succ_offsets[h + 1] - cfg->succ_offsets[h] != 2)
    return lu_clone_reject(loop, "header-successor-count");
  for (size_t i = cfg->block_start[h]; i < cfg->block_end[h]; ++i) {
    const nyr_inst_t *in = &work->data[i];
    if (in->op == NYIR_BR_IF) {
      if (guard != SIZE_MAX)
        return lu_clone_reject(loop, "multiple-header-guards");
      guard = i;
    }
    if (in->op == NYIR_CALL || in->op == NYIR_RET)
      return lu_clone_reject(loop, "call-or-return-in-header");
  }
  if (guard == SIZE_MAX)
    return lu_clone_reject(loop, "missing-header-guard");
  int64_t guard_target_label = work->data[guard].imm;
  size_t guard_target = SIZE_MAX;
  for (size_t b = 0; b < nb; ++b)
    if (cfg->block_label[b] == guard_target_label) {
      guard_target = b;
      break;
    }
  if (guard_target >= nb)
    return lu_clone_reject(loop, "guard-target");
  /*
   * A rotated tiny loop can branch out of the loop and fall through into
   * its body. The counted guard still selects exactly one internal edge.
   */
  if (!members[guard_target] && !tiny)
    return lu_clone_reject(loop, "guard-target");
  size_t other_target = SIZE_MAX;
  for (size_t e = cfg->succ_offsets[h]; e < cfg->succ_offsets[h + 1]; ++e) {
    size_t to = cfg->succ_blocks[e];
    if (to != guard_target)
      other_target = to;
  }
  if (other_target >= nb || members[guard_target] == members[other_target])
    return lu_clone_reject(loop, "header-edge-shape");
  guard_true = members[guard_target] ? guard_target : other_target;
  exit_block = members[guard_target] ? other_target : guard_target;
  int64_t other_label = cfg->block_label[other_target];
  if (guard_true == SIZE_MAX || exit_block == SIZE_MAX)
    return lu_clone_reject(loop, "header-exit-shape");
  exit_label = cfg->block_label[exit_block];
  if (exit_label < 0) {
    size_t pred_count =
        cfg->pred_offsets[exit_block + 1] - cfg->pred_offsets[exit_block];
    if (pred_count != 1 || cfg->pred_blocks[cfg->pred_offsets[exit_block]] != h)
      return lu_clone_reject(loop, "unlabeled-exit-predecessor");
    for (size_t i = cfg->block_start[exit_block];
         i < cfg->block_end[exit_block]; ++i)
      if (work->data[i].op == NYIR_PHI)
        return lu_clone_reject(loop, "unlabeled-exit-phi");
    if (next_label == INT64_MAX)
      return lu_clone_reject(loop, "label-overflow");
    exit_label = next_label++;
    synthesize_exit_label = true;
  }
  for (size_t i = cfg->block_start[h]; i < cfg->block_end[h]; ++i) {
    const nyr_inst_t *in = &work->data[i];
    if (in->op != NYIR_BR)
      continue;
    if (other_label < 0 || in->imm != other_label ||
        header_exit_branch != SIZE_MAX)
      return lu_clone_reject(loop, "header-exit-branch");
    header_exit_branch = i;
  }
  size_t phi_count = 0;
  int64_t header_label = cfg->block_label[h];
  int64_t latch_label = cfg->block_label[l];
  int64_t preheader_label = cfg->block_label[p];
  size_t preheader_term = SIZE_MAX;
  for (size_t i = cfg->block_start[p]; i < cfg->block_end[p]; ++i)
    if (work->data[i].op == NYIR_BR && work->data[i].imm == header_label)
      preheader_term = i;
  bool synthesize_preheader_branch = preheader_term == SIZE_MAX;
  if (synthesize_preheader_branch) {
    size_t succ_count = cfg->succ_offsets[p + 1] - cfg->succ_offsets[p];
    size_t end = cfg->block_end[p];
    while (end > cfg->block_start[p] && work->data[end - 1].op == NYIR_NOP)
      --end;
    if (succ_count != 1 || cfg->succ_blocks[cfg->succ_offsets[p]] != h ||
        end == cfg->block_start[p] || end >= work->len ||
        work->data[end - 1].op == NYIR_BR ||
        work->data[end - 1].op == NYIR_BR_IF ||
        work->data[end - 1].op == NYIR_RET)
      return lu_clone_reject(loop, "preheader-fallthrough");
  }

  for (size_t b = first_block; b <= last_block; ++b) {
    if (!members[b])
      continue;
    bool has_terminator = false, saw_conditional = false;
    bool saw_unconditional = false;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &work->data[i];
      if (in->op == NYIR_PHI) {
        if (b == h)
          ++phi_count;
        else if (in->dst < 0 || in->phi_incoming_len == 0)
          return lu_clone_reject(loop, "nested-phi-shape");
      } else if (in->op == NYIR_BR_IF) {
        if (saw_conditional || saw_unconditional)
          return lu_clone_reject(loop, "multiple-conditional-branches");
        saw_conditional = true;
        has_terminator = true;
        if (b == h && i != guard)
          return lu_clone_reject(loop, "extra-header-branch");
      } else if (in->op == NYIR_BR) {
        if (saw_unconditional || (has_terminator && !saw_conditional))
          return lu_clone_reject(loop, "branch-order");
        saw_unconditional = true;
        has_terminator = true;
      } else if (in->op == NYIR_RET) {
        if (has_terminator)
          return lu_clone_reject(loop, "terminator-order");
        has_terminator = true;
      } else if (in->op != NYIR_LABEL && in->op != NYIR_NOP &&
                 in->op != NYIR_CALL && !lu_scalar_pure_op(in) &&
                 !lu_clone_memory_read_mode(in, tiny) && !lu_clone_ordered_division(in) &&
                 (!lu_clone_memory_write_mode(in, tiny) ||
                  getenv("NYTRIX_NO_UNROLL_STORES"))) {
        if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
          ny_dbg_heuristic_event(
              "LOOP_UNROLL_SSA",
              "unsupported loop instruction pc=%zu op=%s block=%zu label=L%lld",
              i, nyr_op_name(in->op), b, (long long)cfg->block_label[b]);
        return lu_clone_reject(loop, "unsupported-loop-op");
      }
      if (in->op == NYIR_RET)
        return lu_clone_reject(loop, "return-in-loop");
      if (in->op != NYIR_CALL &&
          (in->extra_args || in->arg_sizes || in->symbol))
        return lu_clone_reject(loop, "non-call-metadata");
    }
    if (cfg->succ_offsets[b + 1] == cfg->succ_offsets[b])
      return lu_clone_reject(loop, "block-without-successor");
    for (size_t e = cfg->succ_offsets[b]; e < cfg->succ_offsets[b + 1]; ++e) {
      size_t to = cfg->succ_blocks[e];
      if (b == h && to == exit_block)
        continue;
      if (b == l && to == h)
        continue;
      if (!members[to] && !lu_side_exit_block(work, cfg, members, to))
        return lu_clone_reject(loop, "edge-leaves-loop");
    }
  }
  if (!phi_count)
    return lu_clone_reject(loop, "missing-header-phi");

  /*
   * A remaining call has already survived the inliner. Replicating it
   * does not remove call/ABI overhead, and multiplies code and live ranges.
   * Keep the original ordered loop instead. For larger CFGs, charge each
   * copy for executable arithmetic (including address math), memory ops,
   * and branches, credit only operations that substituting the IV can
   * actually simplify. The limit is a code-growth budget, not a legality
   * proof; all the existing clone/verifier checks still apply.
   */
  if (!tiny) {
    size_t body_cost = 0, iv_credit = 0;
    int *defs = nyr_build_defs(work);
    if (!defs)
      return lu_clone_reject(loop, "profitability-allocation");
    bool call = false;
    /*
     * A pure value computed only from the induction variable and constants
     * folds to a constant in every unrolled copy. When such a slice is most
     * of the work around a surviving call (a direction table indexed by the
     * IV, as in knight's move loop), unrolling removes it outright even
     * though the call stays. NYTRIX_NO_UNROLL_CALL_FOLD=1 keeps every loop
     * with a surviving call rolled.
     */
    size_t iv_slice_cost = 0;
    const size_t slice_values =
        (size_t)(work->next_value > 0 ? work->next_value : 1);
    bool *iv_only = calloc(slice_values, sizeof(*iv_only));
    if (!iv_only) {
      free(defs);
      return lu_clone_reject(loop, "profitability-allocation");
    }
    iv_only[loop->iv] = true;
    for (size_t b = 0; b < nb; ++b) {
      if (!members[b] || b == h)
        continue;
      for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
        const nyr_inst_t *in = &work->data[i];
        if (in->op == NYIR_CALL) { call = true; continue; }
        /*
         * A join of IV-only values (a diamond on an IV-only condition)
         * folds as well once each copy knows its IV.
         */
        if (in->op == NYIR_PHI && in->dst >= 0 && (size_t)in->dst < slice_values &&
            in->phi_incoming_len > 0) {
          bool only = true;
          for (size_t k = 0; k < in->phi_incoming_len && only; ++k) {
            int v = in->phi_incoming[k].value;
            int64_t kv;
            only = v >= 0 && (((size_t)v < slice_values && iv_only[v]) ||
                              const_i64_val(work, defs, v, &kv));
          }
          iv_only[in->dst] = only;
          continue;
        }
        if (in->dst >= 0 && (size_t)in->dst < slice_values &&
            (in->op == NYIR_CONST_I64 ||
             (lu_scalar_pure_op(in) && !nyr_effective_effects(in) &&
              in->op != NYIR_PHI))) {
          const int operands[] = {in->a, in->b, in->c};
          bool only = true;
          for (size_t o = 0; o < 3 && only; ++o) {
            int v = operands[o];
            if (v < 0)
              continue;
            int64_t k;
            only = ((size_t)v < slice_values && iv_only[v]) ||
                   const_i64_val(work, defs, v, &k);
          }
          iv_only[in->dst] = only;
        }
        if (in->op == NYIR_NOP || in->op == NYIR_LABEL ||
            in->op == NYIR_PHI || in->op == NYIR_CONST_I64 ||
            in->op == NYIR_COPY || in->op == NYIR_BR)
          continue;
        if ((in->dst >= 0 && (size_t)in->dst < slice_values && iv_only[in->dst]) ||
            (in->op == NYIR_BR_IF && in->a >= 0 && (size_t)in->a < slice_values &&
             iv_only[in->a]))
          ++iv_slice_cost;
        size_t cost = (in->op == NYIR_DIV_I64 || in->op == NYIR_MOD_I64) ? 4 :
                      (lu_clone_memory_read(in) || lu_clone_memory_write(in)) ? 2 : 1;
        body_cost += cost;
        if (!nyr_effective_effects(in) &&
            (in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64 ||
             in->op == NYIR_MUL_I64 || in->op == NYIR_SHL_I64 ||
             in->op == NYIR_SAR_I64 || in->op == NYIR_AND_I64 ||
             in->op == NYIR_CMP_I64)) {
          int64_t k;
          int a = idiom_root_copy(work, defs, in->a);
          int d = idiom_root_copy(work, defs, in->b);
          if ((a == loop->iv && const_i64_val(work, defs, d, &k)) ||
              (d == loop->iv && const_i64_val(work, defs, a, &k)))
            iv_credit += cost;
        }
      }
    }
    free(defs);
    free(iv_only);
    if (call) {
      static int no_call_fold = -1;
      if (no_call_fold < 0) {
        const char *env = getenv("NYTRIX_NO_UNROLL_CALL_FOLD");
        no_call_fold = env && *env && strcmp(env, "0") != 0;
      }
      if (no_call_fold || trips > 8 || !body_cost || iv_slice_cost * 2 < body_cost)
        return lu_clone_reject(loop, "surviving-call");
      if (iv_slice_cost > iv_credit)
        iv_credit = iv_slice_cost;
    }
    /*
     * Four instructions per trip for the removed guard, increment, and
     * backedge; a larger multi-block body must earn its extra copies.
     */
    if (trips > 4 && (trips - 1) * body_cost >
                         192u + trips * (4u + iv_credit))
      return lu_clone_reject(loop, "estimated-clone-cost");
  }

  const size_t value_count =
      (size_t)(work->next_value > 0 ? work->next_value : 1);
  if ((size_t)loop->iv >= value_count || value_count > SIZE_MAX / trips ||
      nb > SIZE_MAX / trips || trips * value_count > SIZE_MAX / sizeof(int) ||
      trips * nb > SIZE_MAX / sizeof(int64_t))
    return lu_clone_reject(loop, "allocation-size-overflow");
  int *maps = malloc(trips * value_count * sizeof(*maps));
  int *phi_init = malloc(value_count * sizeof(*phi_init));
  int *phi_next = malloc(value_count * sizeof(*phi_next));
  int *exit_values = malloc(value_count * sizeof(*exit_values));
  int64_t *labels = malloc(trips * nb * sizeof(*labels));
  bool *inside_defs = calloc(value_count, sizeof(*inside_defs));
  nyr_inst_t *clones = NULL, *rebuilt = NULL;
  size_t clone_len = 0, clone_cap = 0;
  bool changed = false;
  const char *reject_stage = "allocation";
  if (!maps || !phi_init || !phi_next || !exit_values || !labels ||
      !inside_defs)
    goto done;
  for (size_t v = 0; v < value_count; ++v)
    phi_init[v] = phi_next[v] = exit_values[v] = -1;
  for (size_t i = 0; i < trips * value_count; ++i)
    maps[i] = -1;
  for (size_t i = 0; i < trips * nb; ++i)
    labels[i] = -1;
  /*
   * Identify the outer recurrences; nested-loop PHIs remain ordinary PHIs.
   */
  reject_stage = "header PHI setup";
  for (size_t i = cfg->block_start[h]; i < cfg->block_end[h]; ++i) {
    const nyr_inst_t *phi = &work->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    if (phi->dst < 0 || (size_t)phi->dst >= value_count ||
        phi->phi_incoming_len != 2)
      goto done;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      const nyr_phi_incoming_t *inc = &phi->phi_incoming[k];
      if (inc->predecessor_label == preheader_label)
        phi_init[phi->dst] = inc->value;
      else if (inc->predecessor_label == latch_label)
        phi_next[phi->dst] = inc->value;
    }
    if (phi_init[phi->dst] < 0 || phi_next[phi->dst] < 0)
      goto done;
  }
  if (phi_init[loop->iv] < 0 || phi_next[loop->iv] < 0)
    goto done;

  /*
   * Values defined inside the loop may escape only through a header PHI.
   */
  reject_stage = "loop-local value escape";
  for (size_t b = first_block; b <= last_block; ++b) {
    if (!members[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &work->data[i];
      if (in->dst >= 0 && (size_t)in->dst < value_count) {
        inside_defs[in->dst] = true;
        if (b == h && in->op == NYIR_PHI)
          inside_defs[in->dst] = false;
      }
    }
  }
  for (size_t i = 0; i < work->len; ++i) {
    size_t b = cfg->inst_block[i];
    if (b < nb && members[b])
      continue;
    const nyr_inst_t *in = &work->data[i];
    if (in->extra_args_len && !in->extra_args)
      goto done;
    const int ops[] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
      if (ops[k] >= 0 && (size_t)ops[k] < value_count && inside_defs[ops[k]])
        goto done;
    for (size_t k = 0; k < in->extra_args_len; ++k) {
      int v = in->extra_args[k];
      if (v >= 0 && (size_t)v < value_count && inside_defs[v])
        goto done;
    }
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      int v = in->phi_incoming[k].value;
      if (v >= 0 && (size_t)v < value_count && inside_defs[v])
        goto done;
    }
  }

  /*
   * Preserve source labels where possible. Fallthrough blocks have no source
   * label; give them one so cloned branches can target them explicitly.
   */
  reject_stage = "clone labels";
  for (size_t k = 0; k < trips; ++k) {
    for (size_t b = first_block; b <= last_block; ++b) {
      if (!members[b])
        continue;
      if (k == 0 && cfg->block_label[b] >= 0)
        labels[k * nb + b] = cfg->block_label[b];
      else {
        if (next_label == INT64_MAX)
          goto done;
        labels[k * nb + b] = next_label++;
      }
    }
  }

  /*
   * Make a fresh SSA mapping for every clone, including nested-loop PHIs.
   */
  reject_stage = "SSA mapping";
  int next_value = work->next_value;
  for (size_t k = 0; k < trips; ++k) {
    int *map = &maps[k * value_count];
    for (size_t i = cfg->block_start[h]; i < cfg->block_end[h]; ++i) {
      const nyr_inst_t *phi = &work->data[i];
      if (phi->op != NYIR_PHI)
        continue;
      int carry = phi_init[phi->dst];
      if (k > 0) {
        int prior = phi_next[phi->dst];
        if (prior < 0 || (size_t)prior >= value_count)
          goto done;
        int mapped = maps[(k - 1) * value_count + (size_t)prior];
        carry = mapped >= 0 ? mapped : prior;
      }
      if (phi->dst == loop->iv) {
        ny_i128 iv = iv_values ? (ny_i128)iv_values[k]
                               : (ny_i128)loop->init + (ny_i128)k * loop->step;
        if (iv < INT64_MIN || iv > INT64_MAX || next_value == INT_MAX)
          goto done;
        map[phi->dst] = next_value++;
      } else {
        map[phi->dst] = carry;
      }
    }
    for (size_t b = first_block; b <= last_block; ++b) {
      if (!members[b])
        continue;
      for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
        const nyr_inst_t *in = &work->data[i];
        if (in->dst < 0 || (b == h && in->op == NYIR_PHI))
          continue;
        if ((size_t)in->dst >= value_count || next_value == INT_MAX)
          goto done;
        map[in->dst] = next_value++;
      }
    }
  }

  size_t max_clone_count = (loop_inst_count + member_count + 1) * trips;
  if (max_clone_count > 4096 || max_clone_count > SIZE_MAX / sizeof(*clones))
    goto done;
  clone_cap = max_clone_count;
  clones = calloc(clone_cap, sizeof(*clones));
  if (!clones)
    goto done;

  reject_stage = "block and edge cloning";
  for (size_t k = 0; k < trips; ++k) {
    int *map = &maps[k * value_count];
    for (size_t b = first_block; b <= last_block; ++b) {
      if (!members[b])
        continue;
      if (clone_len >= clone_cap)
        goto done;
      clones[clone_len++] = (nyr_inst_t){.op = NYIR_LABEL,
                                         .dst = -1,
                                         .a = -1,
                                         .b = -1,
                                         .c = -1,
                                         .d = -1,
                                         .e = -1,
                                         .f = -1,
                                         .imm = labels[k * nb + b]};
      if (b == h) {
        int iv = map[loop->iv];
        ny_i128 value = iv_values
                            ? (ny_i128)iv_values[k]
                            : (ny_i128)loop->init + (ny_i128)k * loop->step;
        if (iv < 0 || value < INT64_MIN || value > INT64_MAX ||
            clone_len >= clone_cap)
          goto done;
        clones[clone_len++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                           .dst = iv,
                                           .a = -1,
                                           .b = -1,
                                           .c = -1,
                                           .d = -1,
                                           .e = -1,
                                           .f = -1,
                                           .imm = (int64_t)value,
                                           .scalar_class = NYIR_SCALAR_I64_RAW};
      }
      size_t succ_count = cfg->succ_offsets[b + 1] - cfg->succ_offsets[b];
      size_t branch_if = SIZE_MAX;
      size_t explicit_branch = SIZE_MAX;
      for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
        const nyr_inst_t *src = &work->data[i];
        if (b == h && src->op == NYIR_PHI)
          continue;
        if (src->op == NYIR_LABEL)
          continue;
        if (b == h && i == guard) {
          nyr_inst_t br = {.op = NYIR_BR,
                           .dst = -1,
                           .a = -1,
                           .b = -1,
                           .c = -1,
                           .d = -1,
                           .e = -1,
                           .f = -1,
                           .imm = labels[k * nb + guard_true],
                           .effects = NYIR_EFFECT_CONTROL};
          if (clone_len >= clone_cap)
            goto done;
          clones[clone_len++] = br;
          continue;
        }
        if (b == h && i == header_exit_branch)
          continue;
        if (b == l && src->op == NYIR_BR && src->imm == header_label) {
          int64_t target =
              k + 1 < trips ? labels[(k + 1) * nb + h] : exit_label;
          nyr_inst_t br = {.op = NYIR_BR,
                           .dst = -1,
                           .a = -1,
                           .b = -1,
                           .c = -1,
                           .d = -1,
                           .e = -1,
                           .f = -1,
                           .imm = target,
                           .effects = NYIR_EFFECT_CONTROL};
          if (clone_len >= clone_cap)
            goto done;
          clones[clone_len++] = br;
          explicit_branch = i;
          continue;
        }
        if (src->op == NYIR_BR_IF)
          branch_if = i;
        if (src->op == NYIR_BR)
          explicit_branch = i;
        if (clone_len >= clone_cap)
          goto done;
        nyr_inst_t copy;
        if (!unswitch_copy_inst(src, &copy))
          goto done;
        if (src->phi_incoming_len) {
          for (size_t q = 0; q < copy.phi_incoming_len; ++q) {
            if (copy.phi_incoming[q].predecessor_label < 0) {
              nyr_inst_discard(&copy);
              goto done;
            }
            int pred = -1;
            for (size_t pb = first_block; pb <= last_block; ++pb)
              if (members[pb] && cfg->block_label[pb] ==
                                     copy.phi_incoming[q].predecessor_label) {
                pred = (int)pb;
                break;
              }
            if (pred < 0 || !members[(size_t)pred]) {
              nyr_inst_discard(&copy);
              goto done;
            }
            copy.phi_incoming[q].predecessor_label =
                labels[k * nb + (size_t)pred];
            int v = copy.phi_incoming[q].value;
            if (v >= 0 && (size_t)v < value_count && map[v] >= 0)
              copy.phi_incoming[q].value = map[v];
          }
        }
        if (src->op == NYIR_BR) {
          size_t target = SIZE_MAX;
          for (size_t tb = 0; tb < nb; ++tb)
            if (cfg->block_label[tb] == src->imm) {
              target = tb;
              break;
            }
          if (target < nb && !members[target] &&
              lu_side_exit_block(work, cfg, members, target)) {
            /*
             * side exit: every clone keeps the original target
             */
          } else if (target >= nb || !members[target]) {
            nyr_inst_discard(&copy);
            goto done;
          } else {
            copy.imm = labels[k * nb + target];
          }
        } else if (src->op == NYIR_BR_IF) {
          size_t target = SIZE_MAX;
          for (size_t tb = 0; tb < nb; ++tb)
            if (cfg->block_label[tb] == src->imm) {
              target = tb;
              break;
            }
          if (target < nb && !members[target] &&
              lu_side_exit_block(work, cfg, members, target)) {
            /*
             * side exit: every clone keeps the original target
             */
          } else if (target >= nb || !members[target]) {
            nyr_inst_discard(&copy);
            goto done;
          } else {
            copy.imm = labels[k * nb + target];
          }
        }
        if (copy.dst >= 0 && (size_t)copy.dst < value_count &&
            map[copy.dst] >= 0)
          copy.dst = map[copy.dst];
        int *ops[] = {&copy.a, &copy.b, &copy.c, &copy.d, &copy.e, &copy.f};
        for (size_t q = 0; q < sizeof(ops) / sizeof(*ops); ++q) {
          int v = *ops[q];
          if (v >= 0 && (size_t)v < value_count && map[v] >= 0)
            *ops[q] = map[v];
        }
        for (size_t q = 0; q < copy.extra_args_len; ++q) {
          int v = copy.extra_args[q];
          if (v >= 0 && (size_t)v < value_count && map[v] >= 0)
            copy.extra_args[q] = map[v];
        }
        clones[clone_len++] = copy;
      }

      /*
       * Convert implicit fallthroughs into explicit clone-local branches.
       */
      if (b == h)
        continue; /* the counted guard was replaced by an unconditional edge */
      if (branch_if != SIZE_MAX) {
        int64_t true_label = work->data[branch_if].imm;
        size_t true_target = SIZE_MAX, false_target = SIZE_MAX;
        for (size_t tb = 0; tb < nb; ++tb)
          if (cfg->block_label[tb] == true_label) {
            true_target = tb;
            break;
          }
        for (size_t e = cfg->succ_offsets[b]; e < cfg->succ_offsets[b + 1];
             ++e) {
          size_t to = cfg->succ_blocks[e];
          if (to != true_target)
            false_target = to;
        }
        bool false_side_exit =
            false_target < nb && !members[false_target] &&
            lu_side_exit_block(work, cfg, members, false_target);
        if (true_target >= nb || false_target >= nb ||
            (!members[false_target] && !false_side_exit))
          goto done;
        if (explicit_branch == SIZE_MAX) {
          nyr_inst_t br = {.op = NYIR_BR,
                           .dst = -1,
                           .a = -1,
                           .b = -1,
                           .c = -1,
                           .d = -1,
                           .e = -1,
                           .f = -1,
                           .imm = false_side_exit
                                      ? cfg->block_label[false_target]
                                      : labels[k * nb + false_target],
                           .effects = NYIR_EFFECT_CONTROL};
          if (clone_len >= clone_cap)
            goto done;
          clones[clone_len++] = br;
        }
      } else if (explicit_branch == SIZE_MAX) {
        if (succ_count != 1)
          goto done;
        size_t to = cfg->succ_blocks[cfg->succ_offsets[b]];
        if (b == l && to == h)
          to = k + 1 < trips ? h : exit_block;
        if ((b == l && to == exit_block) || members[to] ||
            lu_side_exit_block(work, cfg, members, to)) {
          int64_t target_label =
              members[to] ? labels[k * nb + to] : cfg->block_label[to];
          nyr_inst_t br = {.op = NYIR_BR,
                           .dst = -1,
                           .a = -1,
                           .b = -1,
                           .c = -1,
                           .d = -1,
                           .e = -1,
                           .f = -1,
                           .imm = target_label,
                           .effects = NYIR_EFFECT_CONTROL};
          if (clone_len >= clone_cap)
            goto done;
          clones[clone_len++] = br;
        } else {
          goto done;
        }
      }
    }
  }

  /*
   * Rewire exit PHIs to the final cloned latch.
   */
  reject_stage = "exit PHI remapping";
  for (size_t i = cfg->block_start[exit_block]; i < cfg->block_end[exit_block];
       ++i) {
    nyr_inst_t *phi = &work->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    for (size_t q = 0; q < phi->phi_incoming_len; ++q)
      if (phi->phi_incoming[q].predecessor_label == header_label) {
        phi->phi_incoming[q].predecessor_label = labels[(trips - 1) * nb + l];
      }
  }
  for (size_t i = cfg->block_start[h]; i < cfg->block_end[h]; ++i) {
    const nyr_inst_t *phi = &work->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    int v = phi_next[phi->dst];
    if (v < 0 || (size_t)v >= value_count)
      goto done;
    int mapped = maps[(trips - 1) * value_count + (size_t)v];
    exit_values[phi->dst] = mapped >= 0 ? mapped : v;
  }

  size_t extra_labels = synthesize_exit_label ? 1 : 0;
  size_t extra_preheader_branches = synthesize_preheader_branch ? 1 : 0;
  if (clone_len > SIZE_MAX - extra_labels ||
      clone_len + extra_labels > SIZE_MAX - extra_preheader_branches ||
      work->len >
          SIZE_MAX - (clone_len + extra_labels + extra_preheader_branches))
    goto done;
  size_t rebuilt_cap =
      work->len + clone_len + extra_labels + extra_preheader_branches;
  rebuilt = calloc(rebuilt_cap, sizeof(*rebuilt));
  if (!rebuilt)
    goto done;
  reject_stage = "function rebuild";
  size_t out = 0;
  bool emitted = false;
  for (size_t i = 0; i < work->len; ++i) {
    if (synthesize_preheader_branch && i == cfg->block_end[p]) {
      rebuilt[out++] = (nyr_inst_t){.op = NYIR_BR,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = header_label,
                                    .effects = NYIR_EFFECT_CONTROL};
    }
    size_t b = cfg->inst_block[i];
    if (b >= first_block && b <= last_block && members[b]) {
      if (!emitted && i == cfg->block_start[first_block]) {
        memcpy(&rebuilt[out], clones, clone_len * sizeof(*clones));
        out += clone_len;
        emitted = true;
      }
      nyr_inst_discard(&work->data[i]);
      continue;
    }
    if (synthesize_exit_label && b == exit_block &&
        i == cfg->block_start[exit_block]) {
      rebuilt[out++] = (nyr_inst_t){.op = NYIR_LABEL,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = exit_label};
    }
    nyr_inst_t moved = work->data[i];
    int *ops[] = {&moved.a, &moved.b, &moved.c, &moved.d, &moved.e, &moved.f};
    for (size_t q = 0; q < sizeof(ops) / sizeof(*ops); ++q) {
      int v = *ops[q];
      if (v >= 0 && (size_t)v < value_count && exit_values[v] >= 0)
        *ops[q] = exit_values[v];
    }
    for (size_t q = 0; q < moved.phi_incoming_len; ++q) {
      int v = moved.phi_incoming[q].value;
      if (v >= 0 && (size_t)v < value_count && exit_values[v] >= 0)
        moved.phi_incoming[q].value = exit_values[v];
      if (moved.phi_incoming[q].predecessor_label == header_label)
        moved.phi_incoming[q].predecessor_label = labels[(trips - 1) * nb + l];
    }
    rebuilt[out++] = moved;
  }
  if (!emitted || out > rebuilt_cap)
    goto done;
  free(work->data);
  work->data = rebuilt;
  work->len = out;
  work->cap = work->len;
  work->next_value = next_value;
  rebuilt = NULL;
  changed = true;

done:
  if (clones && !changed)
    for (size_t i = 0; i < clone_len; ++i)
      nyr_inst_discard(&clones[i]);
  free(clones);
  free(rebuilt);
  free(maps);
  free(phi_init);
  free(phi_next);
  free(exit_values);
  free(labels);
  free(inside_defs);
  if (!changed && ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event("LOOP_UNROLL_SSA",
                           "multi-block clone rejected header=L%lld stage=%s",
                           (long long)loop->header_label, reject_stage);
  return changed;
}

static bool lu_try_one(nyr_func_t *work, const nyr_scev_loop_t *loop) {
  const char *reject_stage = "loop-shape";
  if (!work || !loop || !loop->init_is_const || !loop->trip_count_known ||
      loop->trip_count < 2 || loop->trip_count > 16 || loop->step == 0 ||
      loop->iv < 0)
    return false;

  nyr_cfg_t cfg = {0};
  size_t *phi_index = NULL, *body_index = NULL;
  int *phi_init = NULL, *phi_next = NULL;
  int **maps = NULL;
  int *exit_values = NULL;
  nyr_inst_t *clones = NULL, *rebuilt = NULL;
  bool *members = NULL;
  bool changed = false;
  reject_stage = "cfg-build";
  if (!nyr_cfg_build(work, &cfg))
    goto done;
  reject_stage = "block-shape";
  if (loop->header_block >= cfg.block_count ||
      loop->latch_block >= cfg.block_count ||
      loop->preheader_block >= cfg.block_count ||
      loop->header_block == loop->latch_block)
    goto done;

  const size_t h = loop->header_block;
  const size_t l = loop->latch_block;
  const size_t p = loop->preheader_block;
  members = calloc(cfg.block_count, sizeof(*members));
  if (!members ||
      !nyr_cfg_natural_loop_blocks(&cfg, l, h, members, cfg.block_count))
    goto done;
  size_t interior_blocks = 0;
  int64_t first_interior_label = -1;
  for (size_t b = 0; b < cfg.block_count; ++b) {
    if (!members[b] || b == h || b == l)
      continue;
    if (first_interior_label < 0)
      first_interior_label = cfg.block_label[b];
    ++interior_blocks;
  }
  if (interior_blocks) {
    changed = lu_try_clone_cfg(work, loop, &cfg, members);
    if (!changed && ny_dbg_is_enabled(NY_DBG_HEURISTIC))
      ny_dbg_heuristic_event(
          "LOOP_UNROLL_SSA",
          "decision=reject header=L%lld trips=%llu "
          "reason=multi-block-clone-legality interior_blocks=%zu first=L%lld",
          (long long)loop->header_label, (unsigned long long)loop->trip_count,
          interior_blocks, (long long)first_interior_label);
    goto done;
  }
  reject_stage = "entry-shape";
  if (!members[h] || !members[l] || cfg.block_label[h] < 0 ||
      cfg.block_label[l] < 0 || cfg.block_start[h] >= cfg.block_end[h] ||
      cfg.block_start[l] >= cfg.block_end[l])
    goto done;

  const int64_t hl = cfg.block_label[h];
  const int64_t ll = cfg.block_label[l];
  const int64_t pl = cfg.block_label[p];
  /*
   * The header may only be entered from its preheader and latch.
   */
  reject_stage = "preheader-edges";
  size_t header_external_preds = 0;
  for (size_t e = cfg.pred_offsets[h]; e < cfg.pred_offsets[h + 1]; ++e) {
    size_t pred = cfg.pred_blocks[e];
    if (pred != p && pred != l)
      goto done;
    if (pred == p)
      ++header_external_preds;
  }
  if (header_external_preds != 1)
    goto done;

  /*
   * The only loop exit must be the false edge of the header guard.
   */
  reject_stage = "exit-shape";
  size_t exit_block = SIZE_MAX;
  for (size_t b = 0; b < cfg.block_count; ++b) {
    if (!members[b])
      continue;
    for (size_t e = cfg.succ_offsets[b]; e < cfg.succ_offsets[b + 1]; ++e) {
      size_t succ = cfg.succ_blocks[e];
      if (members[succ])
        continue;
      if (b != h || exit_block != SIZE_MAX)
        goto done;
      exit_block = succ;
    }
  }
  if (exit_block == SIZE_MAX ||
      cfg.succ_offsets[h + 1] - cfg.succ_offsets[h] != 2)
    goto done;
  bool emit_exit_branch = cfg.block_label[exit_block] >= 0;
  if (!emit_exit_branch && exit_block != h + 1)
    goto done; /* preserve lexical fallthrough through an unlabeled trampoline
                */

  const size_t hs = cfg.block_start[h], he = cfg.block_end[h];
  const size_t ls = cfg.block_start[l], le = cfg.block_end[l];
  reject_stage = "header-and-latch-shape";
  size_t guard = SIZE_MAX, preheader_term = SIZE_MAX, latch_term = SIZE_MAX;
  size_t phi_count = 0, body_count = 0, heavy_arith_count = 0;
  for (size_t i = hs; i < he; ++i) {
    const nyr_inst_t *in = &work->data[i];
    if (in->op == NYIR_BR_IF)
      guard = i;
    else if (in->op == NYIR_PHI)
      ++phi_count;
    else if (in->op != NYIR_LABEL && in->op != NYIR_NOP && in->op != NYIR_BR &&
             !lu_scalar_pure_op(in))
      goto done;
  }
  for (size_t i = cfg.block_start[p]; i < cfg.block_end[p]; ++i)
    if (work->data[i].op == NYIR_BR && work->data[i].imm == hl)
      preheader_term = i;
  for (size_t i = ls; i < le; ++i) {
    const nyr_inst_t *in = &work->data[i];
    if (in->op == NYIR_BR && in->imm == hl) {
      latch_term = i;
      continue;
    }
    if (in->op == NYIR_LABEL || in->op == NYIR_NOP)
      continue;
    if (in->op == NYIR_PHI || in->op == NYIR_BR || in->op == NYIR_BR_IF ||
        in->op == NYIR_RET ||
        (!lu_scalar_pure_op(in) && !lu_clone_memory_read(in) &&
         !lu_clone_ordered_division(in) &&
         (!lu_clone_memory_write(in) || getenv("NYTRIX_NO_UNROLL_STORES"))))
      goto done;
    ++body_count;
    if (in->op == NYIR_MUL_I64 || in->op == NYIR_DIV_I64 ||
        in->op == NYIR_MOD_I64)
      ++heavy_arith_count;
  }
  reject_stage = "loop-size";
  /*
   * The preheader may fall through to the header instead of ending in an
   * explicit branch. The retained header label keeps that edge valid after
   * the body is replaced by clones.
   *
   * Keep unrolled straight-line blocks compact so live ranges don't spill
   * heavily on medium/large bodies (such as inlined branch_mix loops).
   */
  bool preheader_ok = preheader_term != SIZE_MAX ||
                      (cfg.block_end[p] == hs && cfg.block_start[h] == hs);
  bool heavy_arith = heavy_arith_count >= 4;
  size_t max_body = heavy_arith ? 14u : 24u;
  size_t max_total = heavy_arith ? 128u : 192u;
  size_t trips = (size_t)loop->trip_count;
  size_t total_unrolled =
      body_count > SIZE_MAX / trips ? SIZE_MAX : body_count * trips;
  bool too_large = body_count > max_body || total_unrolled > max_total ||
                   (body_count > 12 && loop->trip_count > 4);
  if (guard == SIZE_MAX || !preheader_ok || latch_term == SIZE_MAX ||
      !phi_count || !body_count || too_large)
    goto done;

  /*
   * Validate that the header's taken edge is the single latch block.
   */
  reject_stage = "successor-shape";
  size_t body_succ = SIZE_MAX, false_succ = SIZE_MAX;
  for (size_t e = cfg.succ_offsets[h]; e < cfg.succ_offsets[h + 1]; ++e) {
    size_t succ = cfg.succ_blocks[e];
    if (succ == l)
      body_succ = succ;
    else if (!members[succ])
      false_succ = succ;
    else
      goto done;
  }
  if (body_succ != l || false_succ != exit_block)
    goto done;

  reject_stage = "allocation";
  const size_t value_count =
      (size_t)(work->next_value > 0 ? work->next_value : 1);
  phi_index = malloc(phi_count * sizeof(*phi_index));
  body_index = malloc(body_count * sizeof(*body_index));
  phi_init = malloc(value_count * sizeof(*phi_init));
  phi_next = malloc(value_count * sizeof(*phi_next));
  maps = calloc((size_t)loop->trip_count, sizeof(*maps));
  exit_values = malloc(value_count * sizeof(*exit_values));
  clones = calloc(body_count * (size_t)loop->trip_count, sizeof(*clones));
  if (!phi_index || !body_index || !phi_init || !phi_next || !maps ||
      !exit_values || !clones)
    goto done;
  for (size_t v = 0; v < value_count; ++v)
    phi_init[v] = phi_next[v] = exit_values[v] = -1;

  size_t pi = 0, bi = 0;
  reject_stage = "phi-inputs";
  for (size_t i = hs; i < he; ++i) {
    const nyr_inst_t *in = &work->data[i];
    if (in->op != NYIR_PHI)
      continue;
    if (in->dst < 0 || (size_t)in->dst >= value_count ||
        in->phi_incoming_len != 2)
      goto done;
    phi_index[pi++] = i;
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      const nyr_phi_incoming_t *inc = &in->phi_incoming[k];
      if (inc->predecessor_label == pl)
        phi_init[in->dst] = inc->value;
      else if (inc->predecessor_label == ll)
        phi_next[in->dst] = inc->value;
    }
    if (phi_init[in->dst] < 0 || phi_next[in->dst] < 0)
      goto done;
  }
  if (pi != phi_count || phi_init[loop->iv] < 0 || phi_next[loop->iv] < 0)
    goto done;
  reject_stage = "body-index";
  for (size_t i = ls; i < le; ++i) {
    if (i == latch_term || work->data[i].op == NYIR_LABEL ||
        work->data[i].op == NYIR_NOP)
      continue;
    body_index[bi++] = i;
  }
  if (bi != body_count)
    goto done;

  /*
   * No outside PHI may name the removed latch as a predecessor.
   */
  reject_stage = "outside-phi";
  for (size_t b = 0; b < cfg.block_count; ++b) {
    if (members[b])
      continue;
    for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
      const nyr_inst_t *in = &work->data[i];
      if (in->op != NYIR_PHI)
        continue;
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        if (in->phi_incoming[k].predecessor_label == ll)
          goto done;
    }
  }

  reject_stage = "phi-maps";
  for (size_t k = 0; k < (size_t)loop->trip_count; ++k) {
    maps[k] = malloc(value_count * sizeof(**maps));
    if (!maps[k])
      goto done;
    for (size_t v = 0; v < value_count; ++v)
      maps[k][v] = -1;
    for (size_t q = 0; q < phi_count; ++q) {
      const nyr_inst_t *phi = &work->data[phi_index[q]];
      int carry = phi_init[phi->dst];
      if (k > 0) {
        int prior = phi_next[phi->dst];
        if (prior < 0 || (size_t)prior >= value_count || maps[k - 1][prior] < 0)
          goto done;
        carry = maps[k - 1][prior];
      }
      if (phi->dst == loop->iv) {
        ny_i128 iv = (ny_i128)loop->init + (ny_i128)k * loop->step;
        if (iv < INT64_MIN || iv > INT64_MAX || work->next_value == INT_MAX)
          goto done;
        int constant = work->next_value++;
        maps[k][phi->dst] = constant;
      } else {
        maps[k][phi->dst] = carry;
      }
    }
    for (size_t q = 0; q < body_count; ++q) {
      const nyr_inst_t *in = &work->data[body_index[q]];
      if (in->dst >= 0) {
        if ((size_t)in->dst >= value_count || work->next_value == INT_MAX)
          goto done;
        maps[k][in->dst] = work->next_value++;
      }
    }
  }

  /*
   * Build a compact straight-line clone stream; constants are separate.
   */
  reject_stage = "clone";
  size_t const_count = (size_t)loop->trip_count;
  size_t clone_count = body_count * (size_t)loop->trip_count;
  size_t extra_const_at = 0;
  nyr_inst_t *iv_consts = calloc(const_count, sizeof(*iv_consts));
  if (!iv_consts)
    goto done;
  for (size_t k = 0; k < const_count; ++k) {
    int iv_id = maps[k][loop->iv];
    ny_i128 iv = (ny_i128)loop->init + (ny_i128)k * loop->step;
    iv_consts[extra_const_at++] =
        (nyr_inst_t){.op = NYIR_CONST_I64,
                     .dst = iv_id,
                     .a = -1,
                     .b = -1,
                     .c = -1,
                     .d = -1,
                     .e = -1,
                     .f = -1,
                     .imm = (int64_t)iv,
                     .effects = NYIR_EFFECT_NONE,
                     .scalar_class = NYIR_SCALAR_I64_RAW};
  }
  for (size_t q = 0; q < phi_count; ++q) {
    const nyr_inst_t *phi = &work->data[phi_index[q]];
    int next = phi_next[phi->dst];
    if (next < 0 || (size_t)next >= value_count)
      goto done;
    exit_values[phi->dst] =
        maps[const_count - 1][next] >= 0 ? maps[const_count - 1][next] : next;
  }

  for (size_t k = 0; k < (size_t)loop->trip_count; ++k) {
    for (size_t q = 0; q < body_count; ++q) {
      const nyr_inst_t *src = &work->data[body_index[q]];
      nyr_inst_t *dst = &clones[k * body_count + q];
      *dst = *src;
      if (src->dst >= 0)
        dst->dst = maps[k][src->dst];
      int *ops[] = {&dst->a, &dst->b, &dst->c, &dst->d, &dst->e, &dst->f};
      for (size_t oi = 0; oi < sizeof(ops) / sizeof(ops[0]); ++oi)
        *ops[oi] = lu_remap_value(maps[k], value_count, *ops[oi]);
    }
  }

  reject_stage = "rebuilt";
  size_t add_count = clone_count + const_count + (emit_exit_branch ? 1u : 0u);
  if (add_count > SIZE_MAX - work->len)
    goto done;
  rebuilt = calloc(work->len + add_count, sizeof(*rebuilt));
  if (!rebuilt) {
    free(iv_consts);
    goto done;
  }
  size_t out = 0;
  bool emitted = false;
  for (size_t i = 0; i < work->len; ++i) {
    size_t b = cfg.inst_block[i];
    if (b == h) {
      if (!emitted && i == hs) {
        rebuilt[out++] = work->data[hs]; /* keep the original header label */
        for (size_t k = 0; k < const_count; ++k)
          rebuilt[out++] = iv_consts[k];
        for (size_t k = 0; k < clone_count; ++k)
          rebuilt[out++] = clones[k];
        if (emit_exit_branch)
          rebuilt[out++] = (nyr_inst_t){.op = NYIR_BR,
                                        .dst = -1,
                                        .a = -1,
                                        .b = -1,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1,
                                        .imm = cfg.block_label[exit_block],
                                        .effects = NYIR_EFFECT_CONTROL};
        emitted = true;
      }
      if (i != hs)
        nyr_inst_discard(&work->data[i]);
      continue;
    }
    if (b == l) {
      nyr_inst_discard(&work->data[i]);
      continue;
    }
    nyr_inst_t moved = work->data[i];
    if (!members[b]) {
      int *ops[] = {&moved.a, &moved.b, &moved.c, &moved.d, &moved.e, &moved.f};
      for (size_t oi = 0; oi < sizeof(ops) / sizeof(ops[0]); ++oi) {
        int v = *ops[oi];
        if (v >= 0 && (size_t)v < value_count && exit_values[v] >= 0)
          *ops[oi] = exit_values[v];
      }
      for (size_t q = 0; q < moved.phi_incoming_len; ++q) {
        int v = moved.phi_incoming[q].value;
        if (v >= 0 && (size_t)v < value_count && exit_values[v] >= 0)
          moved.phi_incoming[q].value = exit_values[v];
      }
    }
    rebuilt[out++] = moved;
  }
  free(iv_consts);
  if (!emitted || out > work->len + add_count)
    goto done;

  free(work->data);
  work->data = rebuilt;
  work->len = out;
  work->cap = out;
  rebuilt = NULL;
  changed = true;

done:
  if (!changed && ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event(
        "LOOP_UNROLL_SSA", "single-block clone rejected header=L%lld stage=%s",
        (long long)(loop ? loop->header_label : -1), reject_stage);
  if (!changed && rebuilt)
    free(rebuilt);
  if (maps) {
    for (size_t k = 0; k < (size_t)loop->trip_count; ++k)
      free(maps[k]);
  }
  free(maps);
  free(exit_values);
  free(clones);
  free(phi_index);
  free(body_index);
  free(phi_init);
  free(phi_next);
  free(members);
  nyr_cfg_free(&cfg);
  return changed;
}

/*
 * Fully unroll a small counted loop whose body contains nested control flow.
 * Clone each block in the natural loop with fresh labels and SSA values,
 * substitute the header recurrences at each iteration, and connect the
 * cloned latch directly to the next header. This remains deliberately
 * bounded: code size grows by at most 8x and no loop may have an exit other
 * than its header guard.
 */

static bool lu_divisor_proven_positive(const nyr_func_t *f, const int *defs,
                                       const nyr_scev_loop_t *loop, int value) {
  int64_t constant = 0;
  if (const_i64_val(f, defs, value, &constant))
    return constant > 0;
  if (idiom_root_copy(f, defs, value) != loop->iv)
    return false;
  return loop->init_is_const && loop->init > 0 && loop->step > 0 &&
         loop->trip_count_known &&
         (loop->predicate == NYIR_CMP_LT || loop->predicate == NYIR_CMP_LE);
}

static bool lu_geometric_unroll_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_UNROLL_GEOMETRIC");
    disabled = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
  }
  return disabled != 0;
}

static bool lu_geometric_match_header_cmp(const nyr_func_t *f, const int *defs,
                                          const nyr_inst_t *cmp, int iv,
                                          nyr_cmp_t *pred_out,
                                          int64_t *limit_out) {
  if (!cmp || cmp->op != NYIR_CMP_I64 || cmp->dst < 0 || !defs)
    return false;
  int a = idiom_root_copy(f, defs, cmp->a);
  int b = idiom_root_copy(f, defs, cmp->b);
  nyr_cmp_t pred = cmp->cmp;
  int lim_v = -1;
  if (a == iv) {
    lim_v = b;
  } else if (b == iv) {
    lim_v = a;
    if (pred == NYIR_CMP_LT)
      pred = NYIR_CMP_GT;
    else if (pred == NYIR_CMP_LE)
      pred = NYIR_CMP_GE;
    else if (pred == NYIR_CMP_GT)
      pred = NYIR_CMP_LT;
    else if (pred == NYIR_CMP_GE)
      pred = NYIR_CMP_LE;
    else
      return false;
  } else {
    return false;
  }
  if (pred != NYIR_CMP_LT && pred != NYIR_CMP_LE)
    return false;
  int64_t limit = 0;
  if (!const_i64_val(f, defs, lim_v, &limit) || limit <= 0)
    return false;
  *pred_out = pred;
  *limit_out = limit;
  return true;
}

static bool lu_geometric_match_step(const nyr_func_t *f, const int *defs,
                                    int iv, int next_v, bool *is_shl_out,
                                    int64_t *param_out,
                                    bool *wrapped_sext32_out) {
  if (!f || !defs || next_v < 0 || next_v >= f->next_value)
    return false;
  int di = defs[next_v];
  if (di < 0 || (size_t)di >= f->len)
    return false;
  const nyr_inst_t *inc = &f->data[(size_t)di];
  bool wrapped_sext32 = false;
  if (inc->op == NYIR_SAR_I64) {
    int64_t sh_r = 0, sh_l = 0;
    int shl_v = idiom_root_copy(f, defs, inc->a);
    int shl_di = (shl_v >= 0 && shl_v < f->next_value) ? defs[shl_v] : -1;
    if (const_i64_val(f, defs, inc->b, &sh_r) && sh_r == 32 && shl_di >= 0 &&
        (size_t)shl_di < f->len && f->data[(size_t)shl_di].op == NYIR_SHL_I64 &&
        const_i64_val(f, defs, f->data[(size_t)shl_di].b, &sh_l) &&
        sh_l == 32) {
      int raw_v = idiom_root_copy(f, defs, f->data[(size_t)shl_di].a);
      int raw_di = (raw_v >= 0 && raw_v < f->next_value) ? defs[raw_v] : -1;
      if (raw_di >= 0 && (size_t)raw_di < f->len) {
        inc = &f->data[(size_t)raw_di];
        wrapped_sext32 = true;
      }
    }
  }
  bool is_shl = false;
  int64_t param = 0;
  if (inc->op == NYIR_SHL_I64) {
    if (idiom_root_copy(f, defs, inc->a) != iv ||
        !const_i64_val(f, defs, inc->b, &param) || param < 1 || param > 8)
      return false;
    is_shl = true;
  } else if (inc->op == NYIR_MUL_I64) {
    int a = idiom_root_copy(f, defs, inc->a);
    int b = idiom_root_copy(f, defs, inc->b);
    if (a == iv && const_i64_val(f, defs, b, &param)) {
    } else if (b == iv && const_i64_val(f, defs, a, &param)) {
    } else {
      return false;
    }
    if (param < 2 || param > 256)
      return false;
  } else {
    return false;
  }
  *is_shl_out = is_shl;
  *param_out = param;
  *wrapped_sext32_out = wrapped_sext32;
  return true;
}

static bool lu_geometric_compute_trips(int64_t init, nyr_cmp_t pred,
                                       int64_t limit, bool is_shl,
                                       int64_t param, bool wrapped_sext32,
                                       int64_t iv_values[16],
                                       size_t *trips_out) {
  if (init <= 0 || limit <= 0)
    return false;
  if (wrapped_sext32 && init > INT32_MAX)
    return false;
  ny_i128 cur = init;
  ny_i128 max_val = wrapped_sext32 ? (ny_i128)INT32_MAX : (ny_i128)INT64_MAX;
  size_t trips = 0;
  for (;;) {
    bool cond = (pred == NYIR_CMP_LT) ? (cur < (ny_i128)limit)
                                      : (cur <= (ny_i128)limit);
    if (!cond)
      break;
    if (trips >= 16)
      return false;
    iv_values[trips++] = (int64_t)cur;
    ny_i128 next = is_shl ? (cur << param) : (cur * (ny_i128)param);
    if (next <= cur || next > max_val)
      return false;
    cur = next;
  }
  if (trips < 2)
    return false;
  *trips_out = trips;
  return true;
}

static bool lu_geometric_div_mod_safe(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                      const int *defs, const bool *members,
                                      int iv) {
  bool no_mod = getenv("NYTRIX_NO_UNROLL_MOD") != NULL;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!members[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op != NYIR_DIV_I64 && in->op != NYIR_MOD_I64)
        continue;
      if (in->op == NYIR_MOD_I64 && no_mod)
        return false;
      int64_t divisor = 0;
      if (const_i64_val(f, defs, in->b, &divisor)) {
        if (divisor <= 0)
          return false;
      } else if (idiom_root_copy(f, defs, in->b) != iv) {
        return false;
      }
    }
  }
  return true;
}

static bool lu_try_geometric_unroll_one(nyr_func_t *f, const nyr_cfg_t *cfg,
                                        const int *defs) {
  if (!f || !cfg || !defs)
    return false;
  for (size_t latch = 0; latch < cfg->block_count; ++latch) {
    for (size_t e = cfg->succ_offsets[latch]; e < cfg->succ_offsets[latch + 1];
         ++e) {
      size_t header = cfg->succ_blocks[e];
      if (!nyr_cfg_is_backedge(cfg, latch, header))
        continue;
      size_t preheader = SIZE_MAX, outside = 0, inside = 0;
      for (size_t p = cfg->pred_offsets[header];
           p < cfg->pred_offsets[header + 1]; ++p) {
        size_t pred = cfg->pred_blocks[p];
        if (!nyr_cfg_dominates(cfg, header, pred)) {
          preheader = pred;
          outside++;
        } else {
          inside++;
        }
      }
      if (outside != 1 || inside != 1 || preheader == SIZE_MAX)
        continue;
      if (cfg->block_label[preheader] < 0 || cfg->block_label[latch] < 0)
        continue;
      size_t header_end = nyr_block_last_non_nop(f, cfg, header);
      const nyr_inst_t *control =
          header_end > cfg->block_start[header] ? &f->data[header_end - 1u]
                                                : NULL;
      if (!control || control->op != NYIR_BR_IF)
        continue;
      size_t taken_block = cfg->block_count;
      for (size_t b = 0; b < cfg->block_count; ++b) {
        if (cfg->block_label[b] == control->imm) {
          taken_block = b;
          break;
        }
      }
      if (taken_block >= cfg->block_count)
        continue;
      bool *members = calloc(cfg->block_count, sizeof(*members));
      if (!members)
        return false;
      if (!nyr_cfg_natural_loop_blocks(cfg, latch, header, members,
                                       cfg->block_count) ||
          !members[taken_block]) {
        free(members);
        continue;
      }
      int cond_v = idiom_root_copy(f, defs, control->a);
      int cond_di = (cond_v >= 0 && cond_v < f->next_value) ? defs[cond_v] : -1;
      const nyr_inst_t *cmp =
          (cond_di >= 0 && (size_t)cond_di >= cfg->block_start[header] &&
           (size_t)cond_di < cfg->block_end[header])
              ? &f->data[(size_t)cond_di]
              : NULL;
      for (size_t i = cfg->block_start[header]; i < cfg->block_end[header];
           ++i) {
        const nyr_inst_t *phi = &f->data[i];
        if (phi->op != NYIR_PHI || phi->phi_incoming_len != 2 || phi->dst < 0)
          continue;
        int init_v = -1, next_v = -1;
        for (size_t k = 0; k < 2; ++k) {
          int64_t lbl = phi->phi_incoming[k].predecessor_label;
          int val = idiom_root_copy(f, defs, phi->phi_incoming[k].value);
          if (lbl == cfg->block_label[preheader])
            init_v = val;
          else if (lbl == cfg->block_label[latch])
            next_v = val;
        }
        int64_t init = 0;
        if (init_v < 0 || next_v < 0 || !const_i64_val(f, defs, init_v, &init) ||
            init <= 0)
          continue;
        nyr_cmp_t pred = NYIR_CMP_EQ;
        int64_t limit = 0;
        if (!lu_geometric_match_header_cmp(f, defs, cmp, phi->dst, &pred,
                                           &limit))
          continue;
        bool is_shl = false, wrapped_sext32 = false;
        int64_t param = 0;
        if (!lu_geometric_match_step(f, defs, phi->dst, next_v, &is_shl, &param,
                                     &wrapped_sext32))
          continue;
        int64_t iv_values[16];
        size_t trips = 0;
        if (!lu_geometric_compute_trips(init, pred, limit, is_shl, param,
                                        wrapped_sext32, iv_values, &trips))
          continue;
        if (!lu_geometric_div_mod_safe(f, cfg, defs, members, phi->dst))
          continue;
        nyr_scev_loop_t loop = {.header_block = header,
                                .latch_block = latch,
                                .preheader_block = preheader,
                                .header_index = cfg->block_start[header],
                                .latch_index = cfg->block_end[latch] - 1u,
                                .header_label = cfg->block_label[header],
                                .iv = phi->dst,
                                .init_value = init_v,
                                .next_value = next_v,
                                .limit_value = -1,
                                .init = init,
                                .init_is_const = true,
                                .step = 0,
                                .limit = limit,
                                .predicate = pred,
                                .limit_is_const = true,
                                .trip_count_known = true,
                                .trip_count = trips};
        nyr_func_t candidate = {0};
        if (!nyr_ir_func_clone(f, &candidate)) {
          free(members);
          return false;
        }
        bool changed =
            lu_try_clone_cfg_values(&candidate, &loop, cfg, members, iv_values, false);
        char err[128] = {0};
        if (changed && nyr_ir_verify(&candidate, err, sizeof(err))) {
          if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
            ny_dbg_heuristic_event("LOOP_UNROLL_GEOM",
                                   "decision=accept header=L%lld trips=%zu",
                                   (long long)loop.header_label, trips);
          nyr_func_replace(f, &candidate);
          free(members);
          return true;
        }
        if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
          ny_dbg_heuristic_event("LOOP_UNROLL_GEOM",
                                 "decision=reject header=L%lld reason=%s",
                                 (long long)loop.header_label,
                                 changed ? (err[0] ? err : "verification")
                                         : "clone-reject");
        nyr_ir_func_free(&candidate);
      }
      free(members);
    }
  }
  return false;
}

/*
 * A late exact-trip proof for tiny loops, including a rotated guard that
 * branches to the exit. Evaluate only the header's literal recurrence, not
 * the body or any workload-specific data.
 */
static bool lu_tiny_const_expr(const nyr_func_t *f, const int *defs, int v,
                               unsigned depth, int64_t *out) {
  if (!depth || v < 0 || v >= f->next_value || defs[v] < 0)
    return false;
  const nyr_inst_t *in = &f->data[defs[v]];
  if ((in->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME)) ||
      nyr_effective_effects(in))
    return false;
  if (in->op == NYIR_CONST_I64) {
    *out = in->imm;
    return true;
  }
  if (in->op == NYIR_COPY)
    return lu_tiny_const_expr(f, defs, in->a, depth - 1, out);
  /*
   * Vectorization synthesizes bounds like (N & -1) & -VF after the
   * scalar constant folder has already run. Prove these small literal
   * trees with wrapping arithmetic; do not evaluate arbitrary code.
   */
  switch (in->op) {
  case NYIR_ADD_I64: case NYIR_SUB_I64: case NYIR_MUL_I64:
  case NYIR_AND_I64: case NYIR_OR_I64: case NYIR_XOR_I64:
    break;
  default:
    return false;
  }
  int64_t a, b;
  if (!lu_tiny_const_expr(f, defs, in->a, depth - 1, &a) ||
      !lu_tiny_const_expr(f, defs, in->b, depth - 1, &b))
    return false;
  uint64_t x = (uint64_t)a, y = (uint64_t)b, z;
  switch (in->op) {
  case NYIR_ADD_I64: z = x + y; break;
  case NYIR_SUB_I64: z = x - y; break;
  case NYIR_MUL_I64: z = x * y; break;
  case NYIR_AND_I64: z = x & y; break;
  case NYIR_OR_I64: z = x | y; break;
  case NYIR_XOR_I64: z = x ^ y; break;
  default: return false;
  }
  memcpy(out, &z, sizeof(z));
  return true;
}

static bool lu_tiny_const(const nyr_func_t *f, const int *defs, int v,
                          int64_t *out) {
  return lu_tiny_const_expr(f, defs, v, 6, out);
}

static bool lu_tiny_trip(const nyr_func_t *f, const nyr_cfg_t *cfg,
                         const int *defs, size_t h, size_t l, const bool *members,
                         nyr_scev_loop_t *loop) {
  size_t pre = SIZE_MAX, guard = SIZE_MAX, target = SIZE_MAX;
  if (cfg->pred_offsets[h + 1] - cfg->pred_offsets[h] != 2 ||
      cfg->succ_offsets[h + 1] - cfg->succ_offsets[h] != 2)
    return false;
  for (size_t e = cfg->pred_offsets[h]; e < cfg->pred_offsets[h + 1]; ++e)
    if (cfg->pred_blocks[e] != l)
      pre = cfg->pred_blocks[e];
  if (pre >= cfg->block_count || members[pre])
    return false;
  for (size_t i = cfg->block_start[h]; i < cfg->block_end[h]; ++i)
    if (f->data[i].op == NYIR_BR_IF) {
      if (guard != SIZE_MAX)
        return false;
      guard = i;
    }
  if (guard == SIZE_MAX)
    return false;
  for (size_t e = cfg->succ_offsets[h]; e < cfg->succ_offsets[h + 1]; ++e)
    if (cfg->block_label[cfg->succ_blocks[e]] == f->data[guard].imm)
      target = cfg->succ_blocks[e];
  int c = f->data[guard].a;
  if (target >= cfg->block_count || c < 0 || c >= f->next_value || defs[c] < 0 ||
      cfg->inst_block[defs[c]] != h)
    return false;
  const nyr_inst_t *cmp = &f->data[defs[c]];
  const unsigned forbidden = NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME;
  if (cmp->op != NYIR_CMP_I64 || (cmp->flags & forbidden) ||
      nyr_effective_effects(cmp))
    return false;
  int iv = cmp->a;
  int64_t limit;
  if (!lu_tiny_const(f, defs, cmp->b, &limit) || iv < 0 ||
      iv >= f->next_value || defs[iv] < 0 || cfg->inst_block[defs[iv]] != h)
    return false;
  const nyr_inst_t *phi = &f->data[defs[iv]];
  if (phi->op != NYIR_PHI || phi->phi_incoming_len != 2 ||
      (phi->flags & forbidden))
    return false;
  int init = -1, next = -1;
  for (size_t k = 0; k < 2; ++k) {
    const nyr_phi_incoming_t *p = &phi->phi_incoming[k];
    if (p->predecessor_label == cfg->block_label[pre]) init = p->value;
    if (p->predecessor_label == cfg->block_label[l]) next = p->value;
  }
  int64_t start, step;
  if (!lu_tiny_const(f, defs, init, &start) || next < 0 || next >= f->next_value ||
      defs[next] < 0 || cfg->inst_block[defs[next]] != l)
    return false;
  const nyr_inst_t *up = &f->data[defs[next]];
  /*
   * narrow() marks NYIR_ADD_I64 with NYIR_INST_F_NARROW32 when both operands
   * and the result stay within [0, UINT32_MAX] (non-negative 32-bit register
   * ops zero-extend identically to 64-bit). Allow it on the tiny-trip step
   * update when the range metadata and simulated trips stay in [0, UINT32_MAX].
   */
  bool up_narrow_ok =
      !(up->flags & NYIR_INST_F_NARROW32) ||
      (!getenv("NYTRIX_NO_TINY_UNROLL_NARROW32") && up->range.has_min &&
       up->range.has_max && up->range.min >= 0 &&
       up->range.max <= (int64_t)UINT32_MAX);
  if ((up->flags & NYIR_INST_F_CONSTANT_TIME) || !up_narrow_ok ||
      nyr_effective_effects(up) || up->op != NYIR_ADD_I64 || up->a != iv ||
      !lu_tiny_const(f, defs, up->b, &step) || !step)
    return false;
  unsigned trips = 0;
  for (; trips <= 2; ++trips) {
    ny_i128 wide = (ny_i128)start + (ny_i128)step * trips;
    if (wide < INT64_MIN || wide > INT64_MAX)
      return false;
    if ((up->flags & NYIR_INST_F_NARROW32) &&
        (wide < 0 || wide > (ny_i128)UINT32_MAX))
      return false;
    int64_t x = (int64_t)wide;
    bool pred;
    switch (cmp->cmp) {
    case NYIR_CMP_EQ: pred = x == limit; break;
    case NYIR_CMP_NE: pred = x != limit; break;
    case NYIR_CMP_LT: pred = x < limit; break;
    case NYIR_CMP_LE: pred = x <= limit; break;
    case NYIR_CMP_GT: pred = x > limit; break;
    case NYIR_CMP_GE: pred = x >= limit; break;
    default: return false;
    }
    if (pred != members[target])
      break;
  }
  if (!trips || trips > 2)
    return false;
  *loop = (nyr_scev_loop_t){.header_block = h, .latch_block = l,
      .preheader_block = pre, .header_index = cfg->block_start[h],
      .latch_index = cfg->block_end[l] - 1, .header_label = cfg->block_label[h],
      .iv = iv, .init_value = init, .next_value = next, .limit_value = cmp->b,
      .init = start, .step = step, .limit = limit, .predicate = cmp->cmp,
      .init_is_const = true, .limit_is_const = true, .trip_count_known = true,
      .trip_count = trips};
  return true;
}

/*
 * Vectorization and pointer reduction can create one/two-trip loops after
 * the ordinary unroll pass. Reuse the ordered CFG cloner, but require a
 * pure header (its final failing test disappears), no nested cycles or
 * side exits, and a small body.
 */
bool nyr_loop_unroll_tiny(nyr_func_t *f) {
  if (!f || f->len < 8 || f->len > 4096 || f->next_value <= 0 ||
      getenv("NYTRIX_NO_TINY_UNROLL"))
    return true;
  for (unsigned round = 0; round < 4; ++round) {
    nyr_cfg_t cfg = {0};
    if (!nyr_cfg_build(f, &cfg))
      return false;
    int *defs = nyr_build_defs(f);
    bool *members = calloc(cfg.block_count ? cfg.block_count : 1, sizeof(bool));
    if (!defs || !members) {
      free(defs); free(members); nyr_cfg_free(&cfg);
      return false;
    }
    bool changed = false;
    for (size_t l = 0; l < cfg.block_count && !changed; ++l) {
      for (size_t e = cfg.succ_offsets[l]; e < cfg.succ_offsets[l + 1] && !changed; ++e) {
        size_t h = cfg.succ_blocks[e];
        if (h == l || !nyr_cfg_natural_loop_blocks(&cfg, l, h, members, cfg.block_count))
          continue;
        nyr_scev_loop_t loop;
        if (!lu_tiny_trip(f, &cfg, defs, h, l, members, &loop))
          continue;
        size_t count = 0, blocks = 0, exits = 0;
        bool legal = true;
        for (size_t b = 0; b < cfg.block_count && legal; ++b) {
          if (!members[b]) continue;
          ++blocks;
          count += cfg.block_end[b] - cfg.block_start[b];
          for (size_t k = cfg.succ_offsets[b]; k < cfg.succ_offsets[b + 1]; ++k) {
            size_t to = cfg.succ_blocks[k];
            if (!members[to]) { ++exits; if (b != h) legal = false; }
            else if (nyr_cfg_dominates(&cfg, to, b) && !(b == l && to == h))
              legal = false;
          }
          for (size_t k = cfg.block_start[b]; k < cfg.block_end[b]; ++k) {
            const nyr_inst_t *in = &f->data[k];
            if (in->flags & (NYIR_INST_F_CONSTANT_TIME | NYIR_INST_F_LABEL_ADDRESS_TAKEN |
                             NYIR_INST_F_ASSUME)) { legal = false; break; }
            if (in->op == NYIR_PHI || in->op == NYIR_LABEL || in->op == NYIR_BR ||
                in->op == NYIR_BR_IF || in->op == NYIR_NOP || lu_scalar_pure_op(in))
              continue;
            if (b != h && (lu_clone_memory_read_mode(in, true) ||
                           lu_clone_memory_write_mode(in, true)))
              continue;
            legal = false; break;
          }
        }
        if (!legal || blocks > 4 || count > 40 || exits != 1)
          continue;
        nyr_func_t candidate = {0};
        if (!nyr_ir_func_clone(f, &candidate)) {
          free(defs); free(members); nyr_cfg_free(&cfg); return false;
        }
        char err[256] = {0};
        if (lu_try_clone_cfg_values(&candidate, &loop, &cfg, members, NULL, true) &&
            nyr_ir_verify(&candidate, err, sizeof(err))) {
          nyr_func_replace(f, &candidate);
          changed = true;
        }
        nyr_ir_func_free(&candidate);
      }
    }
    free(defs); free(members); nyr_cfg_free(&cfg);
    if (!changed) break;
  }
  return true;
}

bool nyr_loop_unroll_ssa(nyr_func_t *f) {
  if (!f || f->len < 8 || f->next_value <= 0)
    return true;
  for (size_t round = 0; round < 8; ++round) {
    nyr_scev_info_t info = {0};
    nyr_cfg_t cfg = {0};
    if (!nyr_cfg_build(f, &cfg) || !nyr_scev_analyze_with_cfg(f, &info, &cfg, NULL, NULL)) {
      nyr_scev_free(&info);
      nyr_cfg_free(&cfg);
      return false;
    }
    bool applied = false;
    int *defs = NULL;
    bool defs_attempted = false;
    for (size_t i = 0; i < info.count; ++i) {
      const nyr_scev_loop_t *loop = &info.loops[i];
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event(
            "LOOP_UNROLL_SSA",
            "candidate header=L%lld latch=L%lld preheader=L%lld trip-known=%d "
            "trips=%llu step=%lld predicate=%d",
            (long long)loop->header_label,
            (long long)(loop->latch_block < cfg.block_count
                            ? cfg.block_label[loop->latch_block]
                            : -1),
            (long long)(loop->preheader_block < cfg.block_count
                            ? cfg.block_label[loop->preheader_block]
                            : -1),
            loop->trip_count_known, (unsigned long long)loop->trip_count,
            (long long)loop->step, (int)loop->predicate);
      /*
       * Counting down (`while d >= 0 { ... d -= 1 }`) is as regular as
       * counting up: the cloner substitutes init + k * step per iteration.
       * Bit-at-a-time loops run up to 32 trips; the body-size budget below
       * still bounds the expansion.
       */
      bool ascending =
          (loop->predicate == NYIR_CMP_LT || loop->predicate == NYIR_CMP_LE) &&
          loop->step > 0;
      bool descending =
          (loop->predicate == NYIR_CMP_GT || loop->predicate == NYIR_CMP_GE) &&
          loop->step < 0 && !getenv("NYTRIX_NO_UNROLL_DOWN");
      if (!loop->trip_count_known || loop->trip_count < 2 ||
          loop->trip_count > 32 || !(ascending || descending))
        continue;
      /*
       * Unrolling can expose a zero divisor in a branch that is statically
       * unreachable for that iteration. Keep unknown and modulo divisors
       * rolled. Positive constants and positive, non-wrapping induction
       * values make division non-trapping; the cloner preserves source order.
       */
      size_t loop_begin = loop->header_index;
      size_t loop_end = loop->latch_index;
      if (loop_begin >= f->len || loop_end >= f->len || loop_begin > loop_end)
        continue;
      bool unsafe_division = false;
      for (size_t k = loop_begin; k <= loop_end; ++k) {
        const nyr_inst_t *in = &f->data[k];
        /*
         * Remainder by a proven-positive divisor cannot trap either.
         */
        if (in->op == NYIR_MOD_I64 && getenv("NYTRIX_NO_UNROLL_MOD")) {
          unsafe_division = true;
          break;
        }
        if (in->op != NYIR_DIV_I64 && in->op != NYIR_MOD_I64)
          continue;
        if (!defs_attempted) {
          defs = nyr_build_defs(f);
          defs_attempted = true;
        }
        if (!defs || !lu_divisor_proven_positive(f, defs, loop, in->b)) {
          unsafe_division = true;
          break;
        }
      }
      if (unsafe_division)
        continue;
      nyr_func_t candidate = {0};
      if (!nyr_ir_func_clone(f, &candidate)) {
        free(defs);
        nyr_scev_free(&info);
        nyr_cfg_free(&cfg);
        return false;
      }
      bool changed = lu_try_one(&candidate, loop);

      char err[256] = {0};
      if (changed && nyr_ir_verify(&candidate, err, sizeof(err))) {
        if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
          ny_dbg_heuristic_event(
              "LOOP_UNROLL_SSA",
              "decision=apply header=L%lld trips=%llu insts=%zu",
              (long long)loop->header_label,
              (unsigned long long)loop->trip_count, candidate.len - f->len);
        nyr_func_replace(f, &candidate);
        applied = true;
        break;
      }
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event(
            "LOOP_UNROLL_SSA", "decision=reject header=L%lld reason=%s",
            (long long)loop->header_label,
            changed ? (err[0] ? err : "verification") : "shape-or-legality");
      nyr_ir_func_free(&candidate);
    }
    if (!applied && !lu_geometric_unroll_disabled()) {
      if (!defs_attempted) {
        defs = nyr_build_defs(f);
        defs_attempted = true;
      }
      if (defs)
        applied = lu_try_geometric_unroll_one(f, &cfg, defs);
    }
    free(defs);
    nyr_scev_free(&info);
    nyr_cfg_free(&cfg);
    if (!applied)
      break;
  }
  return true;
}
/*
 * Partial (2x) unrolling for a dynamic counted loop.
 *
 * `nyr_loop_unroll_ssa` fully unrolls loops with a known trip count of at
 * most 32. A data-dependent bound (`for (j = i + 1; j < n; j++)`) never
 * qualifies even when the body is a scalar reduction, and such a loop keeps
 * its compare, branch, and induction update for every element. This pass
 * clones the whole natural loop once and makes the pair the main loop, with
 * the original loop kept as the remainder for the last 0..1 elements:
 *
 *   header: ...; c = cmp.lt iv, bound; br.if c -> body, exit
 *   body...latch: ...; br -> header
 *
 * becomes
 *
 *   main.loop.header: m = phi(preheader: init, pair.latch: next')
 *                     iv2 = m + 1; c2 = cmp.lt iv2, bound
 *                     br.if c2 -> body, remainder
 *   body...latch:    ...; br -> pair.header
 *   pair.header:     ...; br -> pair.body            (guard discharged)
 *   pair...latch:    ...; br -> main.loop.header
 *   remainder:       br -> header                    (original loop)
 *
 * The guard runs once per pair instead of once per element: the original
 * header keeps its own compare for the remaining iteration, so no merge PHIs
 * and no second guard sit on the pair path. The body is replayed in source
 * order, so loads and stores keep their relative order, and loop state
 * crosses iterations only through header PHIs, which the main header
 * re-joins. The rewrite is fail-closed: one preheader edge, one header guard
 * `cmp.lt iv, bound` with unit step and a loop-invariant bound, one latch,
 * one loop exit, no calls or returns in the loop, every member block labeled
 * or phi-free, no value defined in the loop escaping except through a header
 * PHI, and a bounded body size. Anything else keeps the rolled loop.
 */
#define LUP_MAX_MEMBER_BLOCKS 12u
#define LUP_MAX_LOOP_INSTS 64u

static int lup_block_by_label(const nyr_cfg_t *cfg, int64_t label) {
  for (size_t b = 0; b < cfg->block_count; ++b)
    if (cfg->block_label[b] == label)
      return (int)b;
  return -1;
}

static nyr_inst_t lup_inst(nyr_op_t op) {
  return (nyr_inst_t){.op = op,
                      .dst = -1,
                      .a = -1,
                      .b = -1,
                      .c = -1,
                      .d = -1,
                      .e = -1,
                      .f = -1};
}

static bool lup_append(nyr_inst_t *out, size_t cap, size_t *len,
                       nyr_inst_t inst) {
  if (*len >= cap)
    return false;
  out[(*len)++] = inst;
  return true;
}

/*
 * Splice `n` instructions into the instruction stream at `pc`.
 */
static bool lup_insert_insts(nyr_func_t *w, size_t pc, const nyr_inst_t *in,
                             size_t n) {
  if (!w || pc > w->len || !n)
    return false;
  if (!nir_ensure_inst_space(w, n))
    return false;
  memmove(&w->data[pc + n], &w->data[pc], (w->len - pc) * sizeof(*w->data));
  memcpy(&w->data[pc], in, n * sizeof(*in));
  w->len += n;
  return true;
}

/*
 * One cloned loop body: values renamed through `map`, blocks relabelled
 * through `label`. The header guard is discharged by the caller (it proved
 * the pair is in range), so the copy header falls straight into its body, and
 * the latch leaves through `backedge` (the next copy, or the pair header).
 */
typedef struct {
  nyr_func_t *w;
  const nyr_cfg_t *cfg;
  const nyr_scev_loop_t *loop;
  const bool *members;
  int *map;
  const int64_t *label;
  int64_t backedge;
  int64_t guard_true;
  size_t skip_inst;
  size_t value_count;
  nyr_inst_t *out;
  size_t cap;
  size_t *len;
} lup_copy_t;

static bool lup_emit_copy(lup_copy_t *c) {
  nyr_func_t *w = c->w;
  const nyr_cfg_t *cfg = c->cfg;
  const size_t h = c->loop->header_block;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!c->members[b])
      continue;
    nyr_inst_t label = lup_inst(NYIR_LABEL);
    label.imm = c->label[b];
    if (!lup_append(c->out, c->cap, c->len, label))
      return false;
    size_t block_branch_if = SIZE_MAX;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *src = &w->data[i];
      if (src->op == NYIR_LABEL || src->op == NYIR_NOP || src->op == NYIR_BR ||
          src->op == NYIR_BR_IF)
        continue;
      if (i == c->skip_inst)
        continue;
      if (src->op == NYIR_PHI) {
        if (b == h)
          continue;
        nyr_inst_t copy;
        if (!unswitch_copy_inst(src, &copy))
          return false;
        copy.dst = c->map[src->dst];
        int *ops[] = {&copy.a, &copy.b, &copy.c, &copy.d, &copy.e, &copy.f};
        for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
          if (*ops[k] >= 0 && (size_t)*ops[k] < c->value_count &&
              c->map[*ops[k]] >= 0)
            *ops[k] = c->map[*ops[k]];
        for (size_t k = 0; k < copy.phi_incoming_len; ++k) {
          int pb = lup_block_by_label(
              cfg, copy.phi_incoming[k].predecessor_label);
          if (pb < 0 || !c->members[pb]) {
            nyr_inst_discard(&copy);
            return false;
          }
          copy.phi_incoming[k].predecessor_label = c->label[pb];
          int v = copy.phi_incoming[k].value;
          if (v >= 0 && (size_t)v < c->value_count && c->map[v] >= 0)
            copy.phi_incoming[k].value = c->map[v];
        }
        if (!lup_append(c->out, c->cap, c->len, copy)) {
          nyr_inst_discard(&copy);
          return false;
        }
        continue;
      }
      nyr_inst_t copy;
      if (!unswitch_copy_inst(src, &copy))
        return false;
      if (copy.dst >= 0)
        copy.dst = c->map[copy.dst];
      int *ops[] = {&copy.a, &copy.b, &copy.c, &copy.d, &copy.e, &copy.f};
      for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
        if (*ops[k] >= 0 && (size_t)*ops[k] < c->value_count &&
            c->map[*ops[k]] >= 0)
          *ops[k] = c->map[*ops[k]];
      for (size_t k = 0; k < copy.extra_args_len; ++k) {
        int v = copy.extra_args[k];
        if (v >= 0 && (size_t)v < c->value_count && c->map[v] >= 0)
          copy.extra_args[k] = c->map[v];
      }
      if (!lup_append(c->out, c->cap, c->len, copy)) {
        nyr_inst_discard(&copy);
        return false;
      }
    }
    /*
     * Terminators. The copy header's guard was discharged by the pair
     * header, so it falls into the body it guards. Other blocks replay their
     * successors with this copy's labels.
     */
    if (b == h) {
      nyr_inst_t br = lup_inst(NYIR_BR);
      br.imm = c->guard_true;
      br.effects = NYIR_EFFECT_CONTROL;
      if (!lup_append(c->out, c->cap, c->len, br))
        return false;
      continue;
    }
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i)
      if (w->data[i].op == NYIR_BR_IF)
        block_branch_if = i;
    size_t succ_count = cfg->succ_offsets[b + 1] - cfg->succ_offsets[b];
    if (block_branch_if != SIZE_MAX && succ_count != 2)
      return false;
    if (block_branch_if != SIZE_MAX) {
      int tb = lup_block_by_label(cfg, w->data[block_branch_if].imm);
      if (tb < 0 || !c->members[tb])
        return false;
      size_t other = SIZE_MAX;
      for (size_t e = cfg->succ_offsets[b]; e < cfg->succ_offsets[b + 1]; ++e)
        if (cfg->succ_blocks[e] != (size_t)tb)
          other = cfg->succ_blocks[e];
      /*
       * The false edge stays the lexical fallthrough: the next emitted copy
       * block is the copy of this block's successor, so PHIs there keep the
       * predecessor label they name.
       */
      if (other == SIZE_MAX || !c->members[other] || other != b + 1)
        return false;
      int branch_cond = w->data[block_branch_if].a;
      nyr_inst_t br_if = lup_inst(NYIR_BR_IF);
      br_if.a = branch_cond >= 0 && (size_t)branch_cond < c->value_count &&
                        c->map[branch_cond] >= 0
                    ? c->map[branch_cond]
                    : branch_cond;
      br_if.imm = c->label[tb];
      br_if.effects = NYIR_EFFECT_CONTROL;
      if (!lup_append(c->out, c->cap, c->len, br_if))
        return false;
      continue;
    }
    if (succ_count != 1)
      return false;
    size_t to = cfg->succ_blocks[cfg->succ_offsets[b]];
    if (!c->members[to] && to != h)
      return false;
    nyr_inst_t br = lup_inst(NYIR_BR);
    br.imm = to == h ? c->backedge : c->label[to];
    br.effects = NYIR_EFFECT_CONTROL;
    if (!lup_append(c->out, c->cap, c->len, br))
      return false;
  }
  return true;
}

static bool lup_apply(nyr_func_t *w, const nyr_scev_loop_t *loop) {
  if (!w || !loop || loop->trip_count_known || loop->step != 1 ||
      loop->iv < 0)
    return false;
  nyr_cfg_t cfg = {0};
  bool ok = false;
  int *defs = NULL;
  bool *members = NULL;
  bool *inside = NULL;
  int *phi_next = NULL;
  size_t *phi_index = NULL;
  int *mapA = NULL, *mapB = NULL;
  int *main_phi = NULL;
  int64_t *labelA = NULL, *labelB = NULL;
  nyr_inst_t *out = NULL;
  size_t out_len = 0, out_cap = 0;
  size_t h = loop->header_block, l = loop->latch_block, p = loop->preheader_block;
  int64_t hl = -1, ll = -1, pl = -1;
  size_t guard = SIZE_MAX, phi_count = 0;
  size_t value_count = (size_t)(w->next_value > 0 ? w->next_value : 1);
  int next_value = w->next_value;

  if (!nyr_cfg_build(w, &cfg))
    return false;
  if (h >= cfg.block_count || l >= cfg.block_count || p >= cfg.block_count ||
      h == l || value_count < 2)
    goto done;
  members = calloc(cfg.block_count, sizeof(*members));
  if (!members ||
      !nyr_cfg_natural_loop_blocks(&cfg, l, h, members, cfg.block_count))
    goto done;
  hl = cfg.block_label[h];
  ll = cfg.block_label[l];
  pl = cfg.block_label[p];
  if (hl < 0 || ll < 0 || pl < 0)
    goto done;
  /*
   * The header has exactly one outside predecessor (the preheader) and one
   * backedge, one counted guard, and one exit.
   */
  size_t preheader_preds = 0, exit_block = SIZE_MAX, guard_true = SIZE_MAX;
  for (size_t e = cfg.pred_offsets[h]; e < cfg.pred_offsets[h + 1]; ++e) {
    size_t pred = cfg.pred_blocks[e];
    if (pred == p)
      ++preheader_preds;
    else if (pred != l)
      goto done;
  }
  if (preheader_preds != 1 ||
      cfg.succ_offsets[h + 1] - cfg.succ_offsets[h] != 2)
    goto done;
  for (size_t i = cfg.block_start[h]; i < cfg.block_end[h]; ++i) {
    const nyr_inst_t *in = &w->data[i];
    if (in->op == NYIR_BR_IF) {
      if (guard != SIZE_MAX)
        goto done;
      guard = i;
    } else if (in->op == NYIR_CALL || in->op == NYIR_RET) {
      goto done;
    }
  }
  if (guard == SIZE_MAX)
    goto done;
  int gt = lup_block_by_label(&cfg, w->data[guard].imm);
  if (gt < 0 || !members[gt])
    goto done;
  guard_true = (size_t)gt;
  for (size_t e = cfg.succ_offsets[h]; e < cfg.succ_offsets[h + 1]; ++e) {
    size_t to = cfg.succ_blocks[e];
    if (to == guard_true)
      continue;
    if (members[to] || exit_block != SIZE_MAX)
      goto done;
    exit_block = to;
  }
  if (exit_block == SIZE_MAX || cfg.succ_offsets[l + 1] - cfg.succ_offsets[l] != 1 ||
      cfg.succ_blocks[cfg.succ_offsets[l]] != h)
    goto done;
  defs = nyr_build_defs(w);
  if (!defs)
    goto done;
  int cond = w->data[guard].a;
  if (cond < 0 || (size_t)cond >= value_count || defs[cond] < 0)
    goto done;
  const nyr_inst_t *cmp = &w->data[(size_t)defs[cond]];
  if (cmp->op != NYIR_CMP_I64 || cmp->cmp != NYIR_CMP_LT || cmp->a != loop->iv ||
      cmp->b < 0 || (size_t)cmp->b >= value_count)
    goto done;
  /*
   * Member blocks: bounded size, no calls or returns, only replayable
   * operations, and no edge leaving the loop other than the header guard.
   * The bound must be loop-invariant: the main header re-tests it.
   */
  size_t member_count = 0, inst_count = 0;
  for (size_t b = 0; b < cfg.block_count; ++b) {
    if (!members[b])
      continue;
    ++member_count;
    if (cfg.block_start[b] >= cfg.block_end[b])
      goto done;
    size_t block_len = cfg.block_end[b] - cfg.block_start[b];
    inst_count += block_len;
    if (inst_count > LUP_MAX_LOOP_INSTS)
      goto done;
    size_t conditional = 0;
    for (size_t e = cfg.succ_offsets[b]; e < cfg.succ_offsets[b + 1]; ++e) {
      size_t to = cfg.succ_blocks[e];
      if (members[to])
        continue;
      if (b != h || to != exit_block)
        goto done;
    }
    for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
      const nyr_inst_t *in = &w->data[i];
      if (in->op == NYIR_LABEL || in->op == NYIR_NOP || in->op == NYIR_PHI ||
          in->op == NYIR_BR)
        continue;
      if (in->op == NYIR_BR_IF) {
        if (++conditional > 1)
          goto done;
        continue;
      }
      if (in->op == NYIR_PHI) {
        if (b == h)
          continue;
        if (in->dst < 0 || (size_t)in->dst >= value_count)
          goto done;
        for (size_t k = 0; k < in->phi_incoming_len; ++k) {
          int pb = lup_block_by_label(
              &cfg, in->phi_incoming[k].predecessor_label);
          if (pb < 0 || !members[pb])
            goto done;
        }
        continue;
      }
      if (in->op == NYIR_CALL || in->op == NYIR_RET ||
          (!lu_scalar_pure_op(in) && !lu_clone_memory_read(in) &&
           !lu_clone_memory_write(in) && !lu_clone_ordered_division(in)))
        goto done;
      if (in->op != NYIR_CALL && (in->symbol || in->extra_args_len))
        goto done;
    }
  }
  if (member_count < 2 || member_count > LUP_MAX_MEMBER_BLOCKS)
    goto done;
  /*
   * Header PHIs are the only loop interface. Each carries exactly one
   * preheader and one latch input, and the induction variable is one of them.
   */
  phi_next = malloc(value_count * sizeof(*phi_next));
  phi_index = malloc(value_count * sizeof(*phi_index));
  if (!phi_next || !phi_index)
    goto done;
  for (size_t v = 0; v < value_count; ++v)
    phi_next[v] = -1;
  for (size_t i = cfg.block_start[h]; i < cfg.block_end[h]; ++i) {
    const nyr_inst_t *phi = &w->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    if (phi->dst < 0 || (size_t)phi->dst >= value_count ||
        phi->phi_incoming_len != 2 || !phi->phi_incoming)
      goto done;
    int init = -1, next = -1;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      int64_t label = phi->phi_incoming[k].predecessor_label;
      if (label == pl)
        init = phi->phi_incoming[k].value;
      else if (label == ll)
        next = phi->phi_incoming[k].value;
      else
        goto done;
    }
    if (init < 0 || next < 0)
      goto done;
    phi_next[phi->dst] = next;
    phi_index[phi_count++] = i;
  }
  if (!phi_count || phi_next[loop->iv] < 0)
    goto done;
  /*
   * A value defined inside the loop may not be read outside it, and no
   * outside PHI may name the latch (its backedge is redirected).
   */
  inside = calloc(value_count, sizeof(*inside));
  if (!inside)
    goto done;
  for (size_t b = 0; b < cfg.block_count; ++b) {
    if (!members[b])
      continue;
    for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
      const nyr_inst_t *in = &w->data[i];
      if (in->dst < 0 || (size_t)in->dst >= value_count)
        continue;
      if (in->op == NYIR_PHI && b == h)
        continue;
      inside[in->dst] = true;
    }
  }
  for (size_t i = 0; i < w->len; ++i) {
    size_t b = cfg.inst_block[i];
    if (b < cfg.block_count && members[b])
      continue;
    const nyr_inst_t *in = &w->data[i];
    const int ops[] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
      if (ops[k] >= 0 && (size_t)ops[k] < value_count && inside[ops[k]])
        goto done;
    for (size_t k = 0; k < in->extra_args_len; ++k) {
      int v = in->extra_args[k];
      if (v >= 0 && (size_t)v < value_count && inside[v])
        goto done;
    }
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      int v = in->phi_incoming[k].value;
      if (in->phi_incoming[k].predecessor_label == ll)
        goto done;
      if (v >= 0 && (size_t)v < value_count && inside[v])
        goto done;
    }
  }
  /*
   * The pair header re-tests the bound at the top of the loop, so it must be
   * loop-invariant.
   */
  if (inside[cmp->b])
    goto done;

  /*
   * Fresh labels and values for the pair. The original header stays in place
   * as the remainder loop, so only the two copies are new blocks.
   */
  int64_t next_label = 0;
  for (size_t b = 0; b < cfg.block_count; ++b)
    if (cfg.block_label[b] >= next_label)
      next_label = cfg.block_label[b] + 1;
  labelA = malloc(cfg.block_count * sizeof(*labelA));
  labelB = malloc(cfg.block_count * sizeof(*labelB));
  mapA = malloc(value_count * sizeof(*mapA));
  mapB = malloc(value_count * sizeof(*mapB));
  main_phi = malloc(phi_count * sizeof(*main_phi));
  if (!labelA || !labelB || !mapA || !mapB || !main_phi)
    goto done;
  for (size_t b = 0; b < cfg.block_count; ++b) {
    labelA[b] = -1;
    labelB[b] = -1;
  }
  for (size_t v = 0; v < value_count; ++v) {
    mapA[v] = -1;
    mapB[v] = -1;
  }
  for (size_t b = 0; b < cfg.block_count; ++b)
    if (members[b]) {
      labelA[b] = next_label++;
      labelB[b] = next_label++;
    }
  int64_t main_h = next_label++;
  int64_t main_fall = next_label++;
  if (next_label == INT64_MAX || next_value >= INT_MAX - 8)
    goto done;
  /*
   * Values defined inside the body get one fresh value per copy. Header PHI
   * results alias the pair header's PHIs in copy A and copy A's latch values
   * in copy B, so the pair needs no merge block.
   */
  for (size_t b = 0; b < cfg.block_count; ++b) {
    if (!members[b])
      continue;
    for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
      const nyr_inst_t *in = &w->data[i];
      if (in->dst < 0 || (size_t)in->dst >= value_count ||
          (in->op == NYIR_PHI && b == h))
        continue;
      if (next_value >= INT_MAX - 4)
        goto done;
      mapA[in->dst] = next_value++;
      mapB[in->dst] = next_value++;
    }
  }
  for (size_t q = 0; q < phi_count; ++q) {
    const nyr_inst_t *phi = &w->data[phi_index[q]];
    if (next_value >= INT_MAX - 4)
      goto done;
    main_phi[q] = next_value++;
    mapA[phi->dst] = main_phi[q];
    int next = phi_next[phi->dst];
    mapB[phi->dst] =
        next >= 0 && (size_t)next < value_count && mapA[next] >= 0 ? mapA[next]
                                                                  : next;
    if (mapB[phi->dst] < 0)
      goto done;
  }
  int one = next_value++;
  int ivp1 = next_value++;
  int cnd = next_value++;
  /*
   * The pair body discharges the header guard, so the compare that produced
   * `cond` is dead in both copies. Skip it only when nothing else reads it.
   */
  size_t skip_inst = SIZE_MAX;
  {
    size_t cmp_pc = (size_t)defs[cond];
    bool other_use = false;
    for (size_t b = 0; b < cfg.block_count && !other_use; ++b) {
      if (!members[b])
        continue;
      for (size_t i = cfg.block_start[b];
           i < cfg.block_end[b] && !other_use; ++i) {
        if (i == cmp_pc)
          continue;
        const nyr_inst_t *in = &w->data[i];
        const int ops[] = {in->a, in->b, in->c, in->d, in->e, in->f};
        for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
          if (ops[k] == cond)
            other_use = true;
        for (size_t k = 0; k < in->extra_args_len; ++k)
          if (in->extra_args[k] == cond)
            other_use = true;
        for (size_t k = 0; k < in->phi_incoming_len; ++k)
          if (in->phi_incoming[k].value == cond)
            other_use = true;
      }
    }
    if (!other_use && cmp_pc < w->len) {
      size_t cb = cfg.inst_block[cmp_pc];
      if (cb < cfg.block_count && members[cb])
        skip_inst = cmp_pc;
    }
  }
  out_cap = inst_count * 2 + member_count * 8 + phi_count * 3 + 32;
  out = calloc(out_cap, sizeof(*out));
  if (!out)
    goto done;
  /*
   * The pair header is entered from the preheader, possibly through a fresh
   * block when the preheader reaches the header by fallthrough.
   */
  size_t preheader_term = SIZE_MAX;
  for (size_t i = cfg.block_start[p]; i < cfg.block_end[p]; ++i)
    if (w->data[i].op == NYIR_BR && w->data[i].imm == hl)
      preheader_term = i;
  int64_t main_in = pl;
  if (preheader_term == SIZE_MAX) {
    main_in = next_label++;
    if (next_label == INT64_MAX)
      goto done;
  }

  /*
   * Pair header: one PHI per loop-carried value, `iv + 1 < bound`, and a
   * fallthrough edge into the original header, which is now the remainder.
   */
  {
    nyr_inst_t label = lup_inst(NYIR_LABEL);
    label.imm = main_h;
    if (!lup_append(out, out_cap, &out_len, label))
      goto done;
  }
  int iv_main = -1;
  for (size_t q = 0; q < phi_count; ++q) {
    const nyr_inst_t *phi = &w->data[phi_index[q]];
    int init = -1;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k)
      if (phi->phi_incoming[k].predecessor_label == pl)
        init = phi->phi_incoming[k].value;
    if (init < 0)
      goto done;
    if (phi->dst == loop->iv)
      iv_main = main_phi[q];
    nyr_inst_t m = lup_inst(NYIR_PHI);
    m.dst = main_phi[q];
    m.scalar_class = phi->scalar_class;
    m.phi_incoming = calloc(2, sizeof(*m.phi_incoming));
    if (!m.phi_incoming)
      goto done;
    m.phi_incoming_len = 2;
    m.phi_incoming[0].predecessor_label = main_in;
    m.phi_incoming[0].value = init;
    m.phi_incoming[1].predecessor_label = labelB[l];
    int pair_next = phi_next[phi->dst];
    m.phi_incoming[1].value =
        pair_next >= 0 && (size_t)pair_next < value_count &&
                mapB[pair_next] >= 0
            ? mapB[pair_next]
            : pair_next;
    if (m.phi_incoming[1].value < 0)
      goto done;
    if (!lup_append(out, out_cap, &out_len, m)) {
      nyr_inst_discard(&m);
      goto done;
    }
  }
  if (iv_main < 0)
    goto done;
  {
    nyr_inst_t one_inst = lup_inst(NYIR_CONST_I64);
    one_inst.dst = one;
    one_inst.imm = 1;
    one_inst.effects = NYIR_EFFECT_NONE;
    one_inst.scalar_class = NYIR_SCALAR_I64_RAW;
    nyr_inst_t add = lup_inst(NYIR_ADD_I64);
    add.dst = ivp1;
    add.a = iv_main;
    add.b = one;
    add.effects = NYIR_EFFECT_NONE;
    add.scalar_class = NYIR_SCALAR_I64_RAW;
    nyr_inst_t test = lup_inst(NYIR_CMP_I64);
    test.dst = cnd;
    test.a = ivp1;
    test.b = cmp->b;
    test.cmp = NYIR_CMP_LT;
    test.effects = NYIR_EFFECT_NONE;
    test.scalar_class = cmp->scalar_class;
    nyr_inst_t br_if = lup_inst(NYIR_BR_IF);
    br_if.a = cnd;
    br_if.imm = labelA[h];
    br_if.effects = NYIR_EFFECT_CONTROL;
    nyr_inst_t fall = lup_inst(NYIR_LABEL);
    fall.imm = main_fall;
    nyr_inst_t br = lup_inst(NYIR_BR);
    br.imm = hl;
    br.effects = NYIR_EFFECT_CONTROL;
    if (!lup_append(out, out_cap, &out_len, one_inst) ||
        !lup_append(out, out_cap, &out_len, add) ||
        !lup_append(out, out_cap, &out_len, test) ||
        !lup_append(out, out_cap, &out_len, br_if) ||
        !lup_append(out, out_cap, &out_len, fall) ||
        !lup_append(out, out_cap, &out_len, br))
      goto done;
  }
  /*
   * The pair body: copy A, then copy B, whose latch closes the pair loop.
   */
  {
    lup_copy_t copy = {.w = w,
                       .cfg = &cfg,
                       .loop = loop,
                       .members = members,
                       .map = mapA,
                       .label = labelA,
                       .backedge = labelB[h],
                       .guard_true = labelA[guard_true],
                       .skip_inst = skip_inst,
                       .value_count = value_count,
                       .out = out,
                       .cap = out_cap,
                       .len = &out_len};
    if (!lup_emit_copy(&copy))
      goto done;
    copy.map = mapB;
    copy.label = labelB;
    copy.backedge = main_h;
    copy.guard_true = labelB[guard_true];
    if (!lup_emit_copy(&copy))
      goto done;
  }
  /*
   * The pair header takes over the preheader edge, and the original header
   * PHIs take their values from the pair header through the fall block. The
   * original latch still branches to the original header, so the remainder
   * runs for the last 0..1 iterations.
   */
  {
    for (size_t q = 0; q < phi_count; ++q) {
      nyr_inst_t *phi = &w->data[phi_index[q]];
      bool matched = false;
      for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
        if (phi->phi_incoming[k].predecessor_label != pl)
          continue;
        phi->phi_incoming[k].predecessor_label = main_fall;
        phi->phi_incoming[k].value = main_phi[q];
        matched = true;
      }
      if (!matched)
        goto done;
    }
    if (preheader_term != SIZE_MAX) {
      w->data[preheader_term].imm = main_h;
    } else {
      /*
       * The preheader reaches the header by fallthrough: either it has no
       * terminator or the header is a conditional's false edge. Give the
       * fallthrough its own block so the pair loop runs first.
       */
      nyr_inst_t edge[2];
      edge[0] = lup_inst(NYIR_LABEL);
      edge[0].imm = main_in;
      edge[1] = lup_inst(NYIR_BR);
      edge[1].imm = main_h;
      edge[1].effects = NYIR_EFFECT_CONTROL;
      if (!lup_insert_insts(w, cfg.block_end[p], edge, 2))
        goto done;
    }
  }
  if (!nir_ensure_inst_space(w, out_len))
    goto done;
  memcpy(&w->data[w->len], out, out_len * sizeof(*out));
  w->len += out_len;
  w->next_value = next_value;
  out_len = 0; /* ownership moved into w */
  ok = true;

done:
  if (out)
    for (size_t i = 0; i < out_len; ++i)
      nyr_inst_discard(&out[i]);
  free(out);
  free(defs);
  free(members);
  free(inside);
  free(phi_next);
  free(phi_index);
  free(mapA);
  free(mapB);
  free(main_phi);
  free(labelA);
  free(labelB);
  nyr_cfg_free(&cfg);
  return ok;
}

bool nyr_loop_unroll_partial(nyr_func_t *f) {
  /*
   * Opt-in. With the pair as the main loop and the original loop kept as the
   * remainder, `cd` no longer pays a guard per element: 80.99 M -> 78.49 M
   * retired instructions with checksum `387`, and the loop-home allocator
   * keeps both `calloc` base pointers resident. The rolled build remains the
   * default until the other fixtures show the same gain; see the 2026-11-21
   * measurement entry.
   */
  const char *enabled = getenv("NYTRIX_UNROLL_PARTIAL");
  if (!enabled || !enabled[0] || strcmp(enabled, "0") == 0 ||
      strcmp(enabled, "off") == 0 || strcmp(enabled, "false") == 0)
    return true;
  if (!f || f->len < 8 || f->next_value <= 0)
    return true;
  nyr_scev_info_t info = {0};
  if (!nyr_scev_analyze(f, &info))
    return false;
  bool ok = true;
  for (size_t i = 0; i < info.count; ++i) {
    const nyr_scev_loop_t *loop = &info.loops[i];
    if (loop->trip_count_known || loop->step != 1 || loop->iv < 0)
      continue;
    nyr_func_t candidate = {0};
    if (!nyr_ir_func_clone(f, &candidate)) {
      ok = false;
      break;
    }
    char err[256] = {0};
    bool applied = lup_apply(&candidate, loop);
    bool verified = applied && nyr_ir_verify(&candidate, err, sizeof(err));
    if (verified) {
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event("LOOP_UNROLL_PARTIAL",
                               "apply header=L%lld insts=%zu->%zu",
                               (long long)loop->header_label, f->len,
                               candidate.len);
      nyr_func_replace(f, &candidate);
      break;
    }
    nyr_ir_func_free(&candidate);
    if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
      ny_dbg_heuristic_event("LOOP_UNROLL_PARTIAL",
                             "reject header=L%lld reason=%s",
                             (long long)loop->header_label,
                             err[0] ? err : "shape-or-legality");
  }
  nyr_scev_free(&info);
  return ok;
}

static int lper_resolve_copy(const nyr_func_t *w, const int *defs,
                             size_t value_count, int v) {
  for (int hops = 0; hops < 4; ++hops) {
    if (v < 0 || (size_t)v >= value_count || defs[v] < 0)
      break;
    const nyr_inst_t *in = &w->data[(size_t)defs[v]];
    if (in->op != NYIR_COPY || in->a < 0)
      break;
    v = in->a;
  }
  return v;
}

static bool lper_const_imm(const nyr_func_t *w, const int *defs,
                           size_t value_count, int v, int64_t *out) {
  v = lper_resolve_copy(w, defs, value_count, v);
  if (v < 0 || (size_t)v >= value_count || defs[v] < 0)
    return false;
  const nyr_inst_t *in = &w->data[(size_t)defs[v]];
  if (in->op != NYIR_CONST_I64)
    return false;
  *out = in->imm;
  return true;
}

static bool lper_periodic_mask(const nyr_func_t *w, const int *defs,
                               size_t value_count, const nyr_inst_t *in,
                               int iv, int64_t *mask_out) {
  if (!in || in->op != NYIR_AND_I64 || in->dst < 0)
    return false;
  int a = lper_resolve_copy(w, defs, value_count, in->a);
  int b = lper_resolve_copy(w, defs, value_count, in->b);
  int64_t m = 0;
  if (a == iv && lper_const_imm(w, defs, value_count, b, &m)) {
    if (m == 1 || m == 3 || m == 7) {
      *mask_out = m;
      return true;
    }
  }
  if (b == iv && lper_const_imm(w, defs, value_count, a, &m)) {
    if (m == 1 || m == 3 || m == 7) {
      *mask_out = m;
      return true;
    }
  }
  return false;
}

/*
 * Unroll a read-only single-body counted loop by a small power-of-two period K
 * (2, 4, or 8) when the body indexes by `iv & (K - 1)`. Folding each unrolled
 * copy's `(iv + r) & M` to a compile-time constant lets LICM hoist periodic
 * table loads and dependent arithmetic out of the hot loop.
 */
static bool lper_apply(nyr_func_t *w, const nyr_scev_loop_t *loop) {
  if (!w || !loop || loop->step != 1 || loop->iv < 0)
    return false;
  if (loop->trip_count_known && loop->trip_count < 16)
    return false;
  if (loop->trip_bound_known && loop->trip_bound < 16)
    return false;

  nyr_cfg_t cfg = {0};
  bool ok = false;
  int *defs = NULL;
  bool *members = NULL;
  bool *inside = NULL;
  int *phi_next = NULL;
  int *phi_init = NULL;
  size_t *phi_index = NULL;
  int *peel_phi = NULL;
  int *main_phi = NULL;
  int *copy_map = NULL;
  nyr_inst_t *out = NULL;
  size_t out_len = 0, out_cap = 0;
  size_t h = loop->header_block, l = loop->latch_block,
         p = loop->preheader_block;
  int64_t hl = -1, ll = -1, pl = -1;
  size_t guard = SIZE_MAX, phi_count = 0;
  size_t value_count = (size_t)(w->next_value > 0 ? w->next_value : 1);
  int next_value = w->next_value;

  if (!nyr_cfg_build(w, &cfg))
    return false;
  if (h >= cfg.block_count || l >= cfg.block_count || p >= cfg.block_count ||
      h == l || value_count < 2)
    goto done;
  members = calloc(cfg.block_count, sizeof(*members));
  if (!members ||
      !nyr_cfg_natural_loop_blocks(&cfg, l, h, members, cfg.block_count))
    goto done;
  size_t member_count = 0;
  for (size_t b = 0; b < cfg.block_count; ++b)
    if (members[b])
      ++member_count;
  if (member_count != 2 || !members[h] || !members[l])
    goto done;

  hl = cfg.block_label[h];
  ll = cfg.block_label[l];
  pl = cfg.block_label[p];
  if (hl < 0 || ll < 0 || pl < 0)
    goto done;

  /*
   * Single preheader + single backedge into header; header branches to latch
   * or a single exit; latch branches unconditionally back to header.
   */
  size_t preheader_preds = 0, exit_block = SIZE_MAX;
  for (size_t e = cfg.pred_offsets[h]; e < cfg.pred_offsets[h + 1]; ++e) {
    size_t pred = cfg.pred_blocks[e];
    if (pred == p)
      ++preheader_preds;
    else if (pred != l)
      goto done;
  }
  if (preheader_preds != 1 ||
      cfg.succ_offsets[h + 1] - cfg.succ_offsets[h] != 2 ||
      cfg.succ_offsets[l + 1] - cfg.succ_offsets[l] != 1 ||
      cfg.succ_blocks[cfg.succ_offsets[l]] != h)
    goto done;

  for (size_t i = cfg.block_start[h]; i < cfg.block_end[h]; ++i) {
    if (w->data[i].op == NYIR_BR_IF) {
      if (guard != SIZE_MAX)
        goto done;
      guard = i;
    }
  }
  if (guard == SIZE_MAX)
    goto done;
  int gt = lup_block_by_label(&cfg, w->data[guard].imm);
  if (gt < 0 || (size_t)gt != l)
    goto done;
  for (size_t e = cfg.succ_offsets[h]; e < cfg.succ_offsets[h + 1]; ++e) {
    size_t to = cfg.succ_blocks[e];
    if (to == l)
      continue;
    if (members[to] || exit_block != SIZE_MAX)
      goto done;
    exit_block = to;
  }
  if (exit_block == SIZE_MAX)
    goto done;

  defs = nyr_build_defs(w);
  if (!defs)
    goto done;
  int cond = w->data[guard].a;
  if (cond < 0 || (size_t)cond >= value_count || defs[cond] < 0)
    goto done;
  size_t cmp_pc = (size_t)defs[cond];
  const nyr_inst_t *cmp = &w->data[cmp_pc];
  if (cmp->op != NYIR_CMP_I64 || cmp->cmp != NYIR_CMP_LT ||
      cmp->a != loop->iv || cmp->b < 0 || (size_t)cmp->b >= value_count)
    goto done;
  int bound_v = cmp->b;

  /*
   * Header must contain only labels, PHIs, the guard compare, and branches.
   */
  for (size_t i = cfg.block_start[h]; i < cfg.block_end[h]; ++i) {
    nyr_op_t op = w->data[i].op;
    if (op == NYIR_LABEL || op == NYIR_NOP || op == NYIR_PHI ||
        op == NYIR_BR || op == NYIR_BR_IF || i == cmp_pc)
      continue;
    goto done;
  }

  /*
   * Latch must be a compact, read-only, call-free body containing at least one
   * periodic `iv & mask` expression with mask in {1, 3, 7}.
   */
  size_t latch_insts = cfg.block_end[l] - cfg.block_start[l];
  if (latch_insts == 0 || latch_insts > 48)
    goto done;
  int64_t period = 0;
  for (size_t i = cfg.block_start[l]; i < cfg.block_end[l]; ++i) {
    const nyr_inst_t *in = &w->data[i];
    if (in->op == NYIR_LABEL || in->op == NYIR_NOP || in->op == NYIR_BR)
      continue;
    if (in->op == NYIR_PHI || in->op == NYIR_BR_IF || in->op == NYIR_CALL ||
        in->op == NYIR_RET)
      goto done;
    if (!lu_scalar_pure_op(in) && !lu_clone_memory_read(in) &&
        !lu_clone_ordered_division(in))
      goto done;
    if (in->symbol || in->extra_args_len)
      goto done;
    int64_t m = 0;
    if (lper_periodic_mask(w, defs, value_count, in, loop->iv, &m)) {
      if (m + 1 > period)
        period = m + 1;
    }
  }
  if (period != 2 && period != 4 && period != 8)
    goto done;
  const int K = (int)period;

  /*
   * Collect header PHIs (exactly preheader + latch inputs).
   */
  phi_next = malloc(value_count * sizeof(*phi_next));
  phi_init = malloc(value_count * sizeof(*phi_init));
  phi_index = malloc(value_count * sizeof(*phi_index));
  if (!phi_next || !phi_init || !phi_index)
    goto done;
  for (size_t v = 0; v < value_count; ++v) {
    phi_next[v] = -1;
    phi_init[v] = -1;
  }
  size_t iv_phi_q = SIZE_MAX;
  for (size_t i = cfg.block_start[h]; i < cfg.block_end[h]; ++i) {
    const nyr_inst_t *phi = &w->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    if (phi->dst < 0 || (size_t)phi->dst >= value_count ||
        phi->phi_incoming_len != 2 || !phi->phi_incoming)
      goto done;
    int init = -1, next = -1;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      int64_t lbl = phi->phi_incoming[k].predecessor_label;
      if (lbl == pl)
        init = phi->phi_incoming[k].value;
      else if (lbl == ll)
        next = phi->phi_incoming[k].value;
      else
        goto done;
    }
    if (init < 0 || next < 0)
      goto done;
    if (phi->dst == loop->iv)
      iv_phi_q = phi_count;
    phi_init[phi->dst] = init;
    phi_next[phi->dst] = next;
    phi_index[phi_count++] = i;
  }
  if (!phi_count || iv_phi_q == SIZE_MAX)
    goto done;

  int iv_next_v = phi_next[loop->iv];
  if (iv_next_v < 0 || (size_t)iv_next_v >= value_count ||
      defs[iv_next_v] < 0)
    goto done;
  size_t iv_next_pc = (size_t)defs[iv_next_v];
  if (iv_next_pc < cfg.block_start[l] || iv_next_pc >= cfg.block_end[l])
    goto done;
  {
    const nyr_inst_t *step_in = &w->data[iv_next_pc];
    if (step_in->op != NYIR_ADD_I64)
      goto done;
    int sa = lper_resolve_copy(w, defs, value_count, step_in->a);
    int sb = lper_resolve_copy(w, defs, value_count, step_in->b);
    int64_t step_imm = 0;
    bool step_ok =
        (sa == loop->iv && lper_const_imm(w, defs, value_count, sb, &step_imm) &&
         step_imm == 1) ||
        (sb == loop->iv && lper_const_imm(w, defs, value_count, sa, &step_imm) &&
         step_imm == 1);
    if (!step_ok)
      goto done;
  }

  /*
   * Ensure no value defined in the loop escapes except through header PHIs,
   * and check whether `iv` or `iv_next_v` has other body uses.
   */
  inside = calloc(value_count, sizeof(*inside));
  if (!inside)
    goto done;
  for (size_t b = 0; b < cfg.block_count; ++b) {
    if (!members[b])
      continue;
    for (size_t i = cfg.block_start[b]; i < cfg.block_end[b]; ++i) {
      const nyr_inst_t *in = &w->data[i];
      if (in->dst < 0 || (size_t)in->dst >= value_count)
        continue;
      if (in->op == NYIR_PHI && b == h)
        continue;
      inside[in->dst] = true;
    }
  }
  if (inside[bound_v])
    goto done;
  for (size_t i = 0; i < w->len; ++i) {
    size_t b = cfg.inst_block[i];
    if (b < cfg.block_count && members[b])
      continue;
    const nyr_inst_t *in = &w->data[i];
    const int ops[] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
      if (ops[k] >= 0 && (size_t)ops[k] < value_count && inside[ops[k]])
        goto done;
    for (size_t k = 0; k < in->extra_args_len; ++k) {
      int v = in->extra_args[k];
      if (v >= 0 && (size_t)v < value_count && inside[v])
        goto done;
    }
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      int v = in->phi_incoming[k].value;
      if (in->phi_incoming[k].predecessor_label == ll)
        goto done;
      if (v >= 0 && (size_t)v < value_count && inside[v])
        goto done;
    }
  }
  for (size_t q = 0; q < phi_count; ++q) {
    int pdst = w->data[phi_index[q]].dst;
    if (pdst != loop->iv &&
        (phi_next[pdst] == loop->iv || phi_next[pdst] == iv_next_v))
      goto done;
  }
  bool uses_iv_other = false;
  for (size_t i = cfg.block_start[l]; i < cfg.block_end[l]; ++i) {
    if (i == iv_next_pc)
      continue;
    const nyr_inst_t *in = &w->data[i];
    int64_t m = 0;
    if (lper_periodic_mask(w, defs, value_count, in, loop->iv, &m))
      continue;
    const int ops[] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k) {
      if (ops[k] == iv_next_v)
        goto done;
      if (ops[k] == loop->iv ||
          lper_resolve_copy(w, defs, value_count, ops[k]) == loop->iv)
        uses_iv_other = true;
    }
  }

  int64_t init_c = 0;
  bool init_is_const =
      lper_const_imm(w, defs, value_count, phi_init[loop->iv], &init_c);
  int64_t base_phase =
      init_is_const ? (int64_t)((uint64_t)init_c & (uint64_t)(K - 1)) : 0;

  /*
   * Allocate fresh labels and value maps.
   */
  int64_t next_label = 0;
  for (size_t b = 0; b < cfg.block_count; ++b)
    if (cfg.block_label[b] >= next_label)
      next_label = cfg.block_label[b] + 1;
  size_t preheader_term = SIZE_MAX;
  for (size_t i = cfg.block_start[p]; i < cfg.block_end[p]; ++i)
    if (w->data[i].op == NYIR_BR && w->data[i].imm == hl)
      preheader_term = i;
  int64_t entry_in = pl;
  if (preheader_term == SIZE_MAX)
    entry_in = next_label++;
  int64_t peel_h = init_is_const ? -1 : next_label++;
  int64_t peel_body = init_is_const ? -1 : next_label++;
  int64_t main_pre = next_label++;
  int64_t main_h = next_label++;
  int64_t main_body = next_label++;
  int64_t main_fall = next_label++;
  if (next_label >= INT64_MAX - 16 || next_value >= INT_MAX - 64)
    goto done;

  peel_phi = malloc(phi_count * sizeof(*peel_phi));
  main_phi = malloc(phi_count * sizeof(*main_phi));
  copy_map = malloc(value_count * sizeof(*copy_map));
  if (!peel_phi || !main_phi || !copy_map)
    goto done;
  for (size_t q = 0; q < phi_count; ++q) {
    peel_phi[q] = init_is_const ? phi_init[w->data[phi_index[q]].dst]
                                : next_value++;
    main_phi[q] = next_value++;
  }

  out_cap = latch_insts * (size_t)(K + 2) + phi_count * 4 + 64;
  out = calloc(out_cap, sizeof(*out));
  if (!out)
    goto done;

  /*
   * Dynamic-init peel loop: run 0..K-1 iterations until iv >= bound or
   * (iv & (K - 1)) == 0, establishing base_phase = 0 for the main loop.
   */
  if (!init_is_const) {
    for (size_t v = 0; v < value_count; ++v)
      copy_map[v] = -1;
    for (size_t q = 0; q < phi_count; ++q)
      copy_map[w->data[phi_index[q]].dst] = peel_phi[q];
    for (size_t i = cfg.block_start[l]; i < cfg.block_end[l]; ++i) {
      const nyr_inst_t *in = &w->data[i];
      if (in->dst >= 0 && (size_t)in->dst < value_count) {
        if (next_value >= INT_MAX - 32)
          goto done;
        copy_map[in->dst] = next_value++;
      }
    }
    nyr_inst_t lbl = lup_inst(NYIR_LABEL);
    lbl.imm = peel_h;
    if (!lup_append(out, out_cap, &out_len, lbl))
      goto done;
    for (size_t q = 0; q < phi_count; ++q) {
      const nyr_inst_t *phi = &w->data[phi_index[q]];
      nyr_inst_t pphi = lup_inst(NYIR_PHI);
      pphi.dst = peel_phi[q];
      pphi.scalar_class = phi->scalar_class;
      pphi.phi_incoming = calloc(2, sizeof(*pphi.phi_incoming));
      if (!pphi.phi_incoming)
        goto done;
      pphi.phi_incoming_len = 2;
      pphi.phi_incoming[0].predecessor_label = entry_in;
      pphi.phi_incoming[0].value = phi_init[phi->dst];
      pphi.phi_incoming[1].predecessor_label = peel_body;
      int nxt = phi_next[phi->dst];
      pphi.phi_incoming[1].value =
          nxt >= 0 && (size_t)nxt < value_count && copy_map[nxt] >= 0
              ? copy_map[nxt]
              : nxt;
      if (!lup_append(out, out_cap, &out_len, pphi)) {
        nyr_inst_discard(&pphi);
        goto done;
      }
    }
    int c_lt = next_value++;
    int km1_v = next_value++;
    int rem_v = next_value++;
    int z_v = next_value++;
    int c_ne = next_value++;
    int c_go = next_value++;
    nyr_inst_t g0 = lup_inst(NYIR_CMP_I64);
    g0.dst = c_lt;
    g0.a = peel_phi[iv_phi_q];
    g0.b = bound_v;
    g0.cmp = NYIR_CMP_LT;
    g0.effects = NYIR_EFFECT_NONE;
    g0.scalar_class = NYIR_SCALAR_I64_RAW;
    nyr_inst_t g1 = lup_inst(NYIR_CONST_I64);
    g1.dst = km1_v;
    g1.imm = K - 1;
    g1.effects = NYIR_EFFECT_NONE;
    g1.scalar_class = NYIR_SCALAR_I64_RAW;
    nyr_inst_t g2 = lup_inst(NYIR_AND_I64);
    g2.dst = rem_v;
    g2.a = peel_phi[iv_phi_q];
    g2.b = km1_v;
    g2.effects = NYIR_EFFECT_NONE;
    g2.scalar_class = NYIR_SCALAR_I64_RAW;
    nyr_inst_t g3 = lup_inst(NYIR_CONST_I64);
    g3.dst = z_v;
    g3.imm = 0;
    g3.effects = NYIR_EFFECT_NONE;
    g3.scalar_class = NYIR_SCALAR_I64_RAW;
    nyr_inst_t g4 = lup_inst(NYIR_CMP_I64);
    g4.dst = c_ne;
    g4.a = rem_v;
    g4.b = z_v;
    g4.cmp = NYIR_CMP_NE;
    g4.effects = NYIR_EFFECT_NONE;
    g4.scalar_class = NYIR_SCALAR_I64_RAW;
    nyr_inst_t g5 = lup_inst(NYIR_AND_I64);
    g5.dst = c_go;
    g5.a = c_lt;
    g5.b = c_ne;
    g5.effects = NYIR_EFFECT_NONE;
    g5.scalar_class = NYIR_SCALAR_I64_RAW;
    nyr_inst_t g6 = lup_inst(NYIR_BR_IF);
    g6.a = c_go;
    g6.imm = peel_body;
    g6.effects = NYIR_EFFECT_CONTROL;
    nyr_inst_t g7 = lup_inst(NYIR_BR);
    g7.imm = main_pre;
    g7.effects = NYIR_EFFECT_CONTROL;
    nyr_inst_t pb_lbl = lup_inst(NYIR_LABEL);
    pb_lbl.imm = peel_body;
    if (!lup_append(out, out_cap, &out_len, g0) ||
        !lup_append(out, out_cap, &out_len, g1) ||
        !lup_append(out, out_cap, &out_len, g2) ||
        !lup_append(out, out_cap, &out_len, g3) ||
        !lup_append(out, out_cap, &out_len, g4) ||
        !lup_append(out, out_cap, &out_len, g5) ||
        !lup_append(out, out_cap, &out_len, g6) ||
        !lup_append(out, out_cap, &out_len, g7) ||
        !lup_append(out, out_cap, &out_len, pb_lbl))
      goto done;
    for (size_t i = cfg.block_start[l]; i < cfg.block_end[l]; ++i) {
      const nyr_inst_t *src = &w->data[i];
      if (src->op == NYIR_LABEL || src->op == NYIR_NOP || src->op == NYIR_BR)
        continue;
      nyr_inst_t copy;
      if (!unswitch_copy_inst(src, &copy))
        goto done;
      if (copy.dst >= 0)
        copy.dst = copy_map[copy.dst];
      int *ops[] = {&copy.a, &copy.b, &copy.c, &copy.d, &copy.e, &copy.f};
      for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
        if (*ops[k] >= 0 && (size_t)*ops[k] < value_count &&
            copy_map[*ops[k]] >= 0)
          *ops[k] = copy_map[*ops[k]];
      nyr_clear_derived_facts(&copy);
      if (!lup_append(out, out_cap, &out_len, copy)) {
        nyr_inst_discard(&copy);
        goto done;
      }
    }
    nyr_inst_t pback = lup_inst(NYIR_BR);
    pback.imm = peel_h;
    pback.effects = NYIR_EFFECT_CONTROL;
    if (!lup_append(out, out_cap, &out_len, pback))
      goto done;
  }

  /*
   * Dedicated main-loop preheader: compute overflow-safe `limit_main` so
   * `iv_main < limit_main` proves all K iterations `iv_main..iv_main+K-1` are
   * strictly `< bound` without signed overflow or underflow.
   */
  int limit_main = -1;
  {
    nyr_inst_t pre_lbl = lup_inst(NYIR_LABEL);
    pre_lbl.imm = main_pre;
    if (!lup_append(out, out_cap, &out_len, pre_lbl))
      goto done;
    int64_t bound_c = 0;
    if (lper_const_imm(w, defs, value_count, bound_v, &bound_c) &&
        bound_c >= INT64_MIN + (K - 1)) {
      limit_main = next_value++;
      nyr_inst_t lc = lup_inst(NYIR_CONST_I64);
      lc.dst = limit_main;
      lc.imm = bound_c - (K - 1);
      lc.effects = NYIR_EFFECT_NONE;
      lc.scalar_class = NYIR_SCALAR_I64_RAW;
      if (!lup_append(out, out_cap, &out_len, lc))
        goto done;
    } else {
      int km1_v = next_value++;
      int min_safe_v = next_value++;
      int min_i64_v = next_value++;
      int can_sub_v = next_value++;
      int sub_b_v = next_value++;
      limit_main = next_value++;
      nyr_inst_t s0 = lup_inst(NYIR_CONST_I64);
      s0.dst = km1_v;
      s0.imm = K - 1;
      s0.effects = NYIR_EFFECT_NONE;
      s0.scalar_class = NYIR_SCALAR_I64_RAW;
      nyr_inst_t s1 = lup_inst(NYIR_CONST_I64);
      s1.dst = min_safe_v;
      s1.imm = INT64_MIN + (K - 1);
      s1.effects = NYIR_EFFECT_NONE;
      s1.scalar_class = NYIR_SCALAR_I64_RAW;
      nyr_inst_t s2 = lup_inst(NYIR_CONST_I64);
      s2.dst = min_i64_v;
      s2.imm = INT64_MIN;
      s2.effects = NYIR_EFFECT_NONE;
      s2.scalar_class = NYIR_SCALAR_I64_RAW;
      nyr_inst_t s3 = lup_inst(NYIR_CMP_I64);
      s3.dst = can_sub_v;
      s3.a = bound_v;
      s3.b = min_safe_v;
      s3.cmp = NYIR_CMP_GE;
      s3.effects = NYIR_EFFECT_NONE;
      s3.scalar_class = NYIR_SCALAR_I64_RAW;
      nyr_inst_t s4 = lup_inst(NYIR_SUB_I64);
      s4.dst = sub_b_v;
      s4.a = bound_v;
      s4.b = km1_v;
      s4.effects = NYIR_EFFECT_NONE;
      s4.scalar_class = NYIR_SCALAR_I64_RAW;
      nyr_inst_t s5 = lup_inst(NYIR_SELECT_I64);
      s5.dst = limit_main;
      s5.a = can_sub_v;
      s5.b = sub_b_v;
      s5.c = min_i64_v;
      s5.effects = NYIR_EFFECT_NONE;
      s5.scalar_class = NYIR_SCALAR_I64_RAW;
      if (!lup_append(out, out_cap, &out_len, s0) ||
          !lup_append(out, out_cap, &out_len, s1) ||
          !lup_append(out, out_cap, &out_len, s2) ||
          !lup_append(out, out_cap, &out_len, s3) ||
          !lup_append(out, out_cap, &out_len, s4) ||
          !lup_append(out, out_cap, &out_len, s5))
        goto done;
    }
    nyr_inst_t pre_br = lup_inst(NYIR_BR);
    pre_br.imm = main_h;
    pre_br.effects = NYIR_EFFECT_CONTROL;
    if (!lup_append(out, out_cap, &out_len, pre_br))
      goto done;
  }

  /*
   * Emit main header (PHI backedge values are patched after emitting the K
   * unrolled copies in `main_body`).
   */
  size_t main_phi_out_start = 0;
  {
    nyr_inst_t mh_lbl = lup_inst(NYIR_LABEL);
    mh_lbl.imm = main_h;
    if (!lup_append(out, out_cap, &out_len, mh_lbl))
      goto done;
    main_phi_out_start = out_len;
    for (size_t q = 0; q < phi_count; ++q) {
      const nyr_inst_t *phi = &w->data[phi_index[q]];
      nyr_inst_t m = lup_inst(NYIR_PHI);
      m.dst = main_phi[q];
      m.scalar_class = phi->scalar_class;
      m.phi_incoming = calloc(2, sizeof(*m.phi_incoming));
      if (!m.phi_incoming)
        goto done;
      m.phi_incoming_len = 2;
      m.phi_incoming[0].predecessor_label = main_pre;
      m.phi_incoming[0].value = peel_phi[q];
      m.phi_incoming[1].predecessor_label = main_body;
      m.phi_incoming[1].value = -1;
      if (!lup_append(out, out_cap, &out_len, m)) {
        nyr_inst_discard(&m);
        goto done;
      }
    }
    int cnd = next_value++;
    nyr_inst_t mc = lup_inst(NYIR_CMP_I64);
    mc.dst = cnd;
    mc.a = main_phi[iv_phi_q];
    mc.b = limit_main;
    mc.cmp = NYIR_CMP_LT;
    mc.effects = NYIR_EFFECT_NONE;
    mc.scalar_class = cmp->scalar_class;
    nyr_inst_t mb = lup_inst(NYIR_BR_IF);
    mb.a = cnd;
    mb.imm = main_body;
    mb.effects = NYIR_EFFECT_CONTROL;
    nyr_inst_t mf_br = lup_inst(NYIR_BR);
    mf_br.imm = main_fall;
    mf_br.effects = NYIR_EFFECT_CONTROL;
    nyr_inst_t mf_lbl = lup_inst(NYIR_LABEL);
    mf_lbl.imm = main_fall;
    nyr_inst_t mf_to_rem = lup_inst(NYIR_BR);
    mf_to_rem.imm = hl;
    mf_to_rem.effects = NYIR_EFFECT_CONTROL;
    if (!lup_append(out, out_cap, &out_len, mc) ||
        !lup_append(out, out_cap, &out_len, mb) ||
        !lup_append(out, out_cap, &out_len, mf_br) ||
        !lup_append(out, out_cap, &out_len, mf_lbl) ||
        !lup_append(out, out_cap, &out_len, mf_to_rem))
      goto done;
  }

  /*
   * Single-block main body containing K consecutive copies with every periodic
   * `iv & M` folded to constant `(base_phase + r) & M`, followed by a single
   * `iv_main + K` update.
   */
  {
    nyr_inst_t body_lbl = lup_inst(NYIR_LABEL);
    body_lbl.imm = main_body;
    if (!lup_append(out, out_cap, &out_len, body_lbl))
      goto done;

    int cur_phi[64];
    if (phi_count > 64)
      goto done;
    for (size_t q = 0; q < phi_count; ++q)
      cur_phi[q] = main_phi[q];

    for (int r = 0; r < K; ++r) {
      for (size_t v = 0; v < value_count; ++v)
        copy_map[v] = -1;
      for (size_t q = 0; q < phi_count; ++q)
        copy_map[w->data[phi_index[q]].dst] = cur_phi[q];

      int iv_r = main_phi[iv_phi_q];
      if (r > 0 && uses_iv_other) {
        int rc = next_value++;
        iv_r = next_value++;
        nyr_inst_t rci = lup_inst(NYIR_CONST_I64);
        rci.dst = rc;
        rci.imm = r;
        rci.effects = NYIR_EFFECT_NONE;
        rci.scalar_class = NYIR_SCALAR_I64_RAW;
        nyr_inst_t rai = lup_inst(NYIR_ADD_I64);
        rai.dst = iv_r;
        rai.a = main_phi[iv_phi_q];
        rai.b = rc;
        rai.effects = NYIR_EFFECT_NONE;
        rai.scalar_class = NYIR_SCALAR_I64_RAW;
        if (!lup_append(out, out_cap, &out_len, rci) ||
            !lup_append(out, out_cap, &out_len, rai))
          goto done;
      }
      copy_map[loop->iv] = iv_r;

      for (size_t i = cfg.block_start[l]; i < cfg.block_end[l]; ++i) {
        if (i == iv_next_pc)
          continue;
        const nyr_inst_t *src = &w->data[i];
        if (src->op == NYIR_LABEL || src->op == NYIR_NOP || src->op == NYIR_BR)
          continue;
        if (next_value >= INT_MAX - 32)
          goto done;
        int64_t m = 0;
        if (lper_periodic_mask(w, defs, value_count, src, loop->iv, &m) &&
            (K % (int)(m + 1)) == 0) {
          int dst = next_value++;
          copy_map[src->dst] = dst;
          nyr_inst_t folded = lup_inst(NYIR_CONST_I64);
          folded.dst = dst;
          folded.imm = (base_phase + r) & m;
          folded.effects = NYIR_EFFECT_NONE;
          folded.scalar_class = NYIR_SCALAR_I64_RAW;
          if (!lup_append(out, out_cap, &out_len, folded))
            goto done;
          continue;
        }
        nyr_inst_t copy;
        if (!unswitch_copy_inst(src, &copy))
          goto done;
        if (copy.dst >= 0) {
          int dst = next_value++;
          copy_map[copy.dst] = dst;
          copy.dst = dst;
        }
        int *ops[] = {&copy.a, &copy.b, &copy.c, &copy.d, &copy.e, &copy.f};
        for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
          if (*ops[k] >= 0 && (size_t)*ops[k] < value_count &&
              copy_map[*ops[k]] >= 0)
            *ops[k] = copy_map[*ops[k]];
        nyr_clear_derived_facts(&copy);
        if (!lup_append(out, out_cap, &out_len, copy)) {
          nyr_inst_discard(&copy);
          goto done;
        }
      }
      for (size_t q = 0; q < phi_count; ++q) {
        int pdst = w->data[phi_index[q]].dst;
        if (pdst == loop->iv)
          continue;
        int nxt = phi_next[pdst];
        cur_phi[q] =
            nxt >= 0 && (size_t)nxt < value_count && copy_map[nxt] >= 0
                ? copy_map[nxt]
                : nxt;
      }
    }

    int k_v = next_value++;
    int iv_next_k = next_value++;
    nyr_inst_t ki = lup_inst(NYIR_CONST_I64);
    ki.dst = k_v;
    ki.imm = K;
    ki.effects = NYIR_EFFECT_NONE;
    ki.scalar_class = NYIR_SCALAR_I64_RAW;
    nyr_inst_t addi = lup_inst(NYIR_ADD_I64);
    addi.dst = iv_next_k;
    addi.a = main_phi[iv_phi_q];
    addi.b = k_v;
    addi.effects = NYIR_EFFECT_NONE;
    addi.scalar_class = NYIR_SCALAR_I64_RAW;
    nyr_inst_t back = lup_inst(NYIR_BR);
    back.imm = main_h;
    back.effects = NYIR_EFFECT_CONTROL;
    if (!lup_append(out, out_cap, &out_len, ki) ||
        !lup_append(out, out_cap, &out_len, addi) ||
        !lup_append(out, out_cap, &out_len, back))
      goto done;

    for (size_t q = 0; q < phi_count; ++q) {
      int pdst = w->data[phi_index[q]].dst;
      out[main_phi_out_start + q].phi_incoming[1].value =
          pdst == loop->iv ? iv_next_k : cur_phi[q];
    }
  }

  /*
   * Wire preheader -> entry_target and main_fall -> original remainder header.
   */
  int64_t entry_target = init_is_const ? main_pre : peel_h;
  for (size_t q = 0; q < phi_count; ++q) {
    nyr_inst_t *phi = &w->data[phi_index[q]];
    bool matched = false;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      if (phi->phi_incoming[k].predecessor_label != pl)
        continue;
      phi->phi_incoming[k].predecessor_label = main_fall;
      phi->phi_incoming[k].value = main_phi[q];
      matched = true;
    }
    if (!matched)
      goto done;
  }
  if (preheader_term != SIZE_MAX) {
    w->data[preheader_term].imm = entry_target;
  } else {
    nyr_inst_t edge[2];
    edge[0] = lup_inst(NYIR_LABEL);
    edge[0].imm = entry_in;
    edge[1] = lup_inst(NYIR_BR);
    edge[1].imm = entry_target;
    edge[1].effects = NYIR_EFFECT_CONTROL;
    if (!lup_insert_insts(w, cfg.block_end[p], edge, 2))
      goto done;
  }
  if (!nir_ensure_inst_space(w, out_len))
    goto done;
  memcpy(&w->data[w->len], out, out_len * sizeof(*out));
  w->len += out_len;
  w->next_value = next_value;
  out_len = 0;
  ok = true;

done:
  if (out)
    for (size_t i = 0; i < out_len; ++i)
      nyr_inst_discard(&out[i]);
  free(out);
  free(defs);
  free(members);
  free(inside);
  free(phi_next);
  free(phi_init);
  free(phi_index);
  free(peel_phi);
  free(main_phi);
  free(copy_map);
  nyr_cfg_free(&cfg);
  return ok;
}

static bool lper_prefilter(const nyr_func_t *f, const nyr_cfg_t *cfg,
                           const nyr_scev_loop_t *loop) {
  if (!f || !cfg || !loop || loop->step != 1 || loop->iv < 0)
    return false;
  if (loop->trip_count_known && loop->trip_count < 16)
    return false;
  if (loop->trip_bound_known && loop->trip_bound < 16)
    return false;
  size_t h = loop->header_block, l = loop->latch_block,
         p = loop->preheader_block;
  if (h >= cfg->block_count || l >= cfg->block_count || p >= cfg->block_count ||
      h == l)
    return false;
  if (cfg->block_label[h] < 0 || cfg->block_label[l] < 0 ||
      cfg->block_label[p] < 0)
    return false;
  if (cfg->succ_offsets[h + 1] - cfg->succ_offsets[h] != 2 ||
      cfg->succ_offsets[l + 1] - cfg->succ_offsets[l] != 1 ||
      cfg->succ_blocks[cfg->succ_offsets[l]] != h)
    return false;
  size_t latch_insts = cfg->block_end[l] - cfg->block_start[l];
  if (latch_insts == 0 || latch_insts > 48)
    return false;
  bool has_and = false;
  for (size_t i = cfg->block_start[l]; i < cfg->block_end[l]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL || in->op == NYIR_NOP || in->op == NYIR_BR)
      continue;
    if (in->op == NYIR_PHI || in->op == NYIR_BR_IF || in->op == NYIR_CALL ||
        in->op == NYIR_RET || in->symbol || in->extra_args_len)
      return false;
    if (in->op == NYIR_AND_I64 && in->dst >= 0)
      has_and = true;
  }
  return has_and;
}

bool nyr_loop_periodic_unroll(nyr_func_t *f) {
  if (!f || f->len < 8 || f->next_value <= 0 ||
      getenv("NYTRIX_NO_PERIODIC_UNROLL"))
    return true;
  nyr_scev_info_t info = {0};
  if (!nyr_scev_analyze(f, &info))
    return false;
  if (info.count == 0) {
    nyr_scev_free(&info);
    return true;
  }
  nyr_cfg_t cfg = {0};
  bool have_cfg = false;
  bool ok = true;
  for (size_t i = 0; i < info.count; ++i) {
    const nyr_scev_loop_t *loop = &info.loops[i];
    if (loop->step != 1 || loop->iv < 0)
      continue;
    if (loop->trip_count_known && loop->trip_count < 16)
      continue;
    if (loop->trip_bound_known && loop->trip_bound < 16)
      continue;
    if (!have_cfg) {
      if (!nyr_cfg_build(f, &cfg)) {
        ok = false;
        break;
      }
      have_cfg = true;
    }
    if (!lper_prefilter(f, &cfg, loop))
      continue;
    nyr_func_t candidate = {0};
    if (!nyr_ir_func_clone(f, &candidate)) {
      ok = false;
      break;
    }
    char err[256] = {0};
    bool applied = lper_apply(&candidate, loop);
    bool verified = applied && nyr_ir_verify(&candidate, err, sizeof(err));
    if (verified) {
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event("LOOP_PERIODIC_UNROLL",
                               "apply header=L%lld insts=%zu->%zu",
                               (long long)loop->header_label, f->len,
                               candidate.len);
      nyr_func_replace(f, &candidate);
      break;
    }
    nyr_ir_func_free(&candidate);
    if (applied && ny_dbg_is_enabled(NY_DBG_HEURISTIC))
      ny_dbg_heuristic_event("LOOP_PERIODIC_UNROLL",
                             "reject header=L%lld reason=%s",
                             (long long)loop->header_label,
                             err[0] ? err : "verify");
  }
  nyr_cfg_free(&cfg);
  nyr_scev_free(&info);
  return ok;
}

/*
 * Put a loop-invariant relational guard in constant-left canonical form.  It
 * is a concrete, verifier-safe specialization of the existing loop version;
 * guards involving the induction variable are deliberately left unchanged.
 */
bool nyr_loop_versioning(nyr_func_t *f) {
  if (!f || f->next_value <= 0)
    return true;
  nyr_cfg_t cfg = {0};
  int *defs = nyr_build_defs(f);
  if (!defs || !nyr_cfg_build(f, &cfg)) {
    free(defs);
    nyr_cfg_free(&cfg);
    return false;
  }
  bool *in_loop = calloc(cfg.block_count, sizeof(*in_loop));
  if (!in_loop) {
    free(defs);
    nyr_cfg_free(&cfg);
    return false;
  }
  for (size_t latch = 0; latch < cfg.block_count; ++latch) {
    for (size_t e = cfg.succ_offsets[latch]; e < cfg.succ_offsets[latch + 1];
         ++e) {
      size_t header = cfg.succ_blocks[e];
      if (!nyr_cfg_is_backedge(&cfg, latch, header) ||
          !nyr_cfg_natural_loop_blocks(&cfg, latch, header, in_loop,
                                       cfg.block_count))
        continue;
      for (size_t block = 0; block < cfg.block_count; ++block) {
        if (!in_loop[block])
          continue;
        for (size_t i = cfg.block_start[block]; i < cfg.block_end[block]; ++i) {
          nyr_inst_t *in = &f->data[i];
          if (in->op != NYIR_CMP_I64 || in->cmp == NYIR_CMP_EQ ||
              in->cmp == NYIR_CMP_NE)
            continue;
          int left = idiom_root_copy(f, defs, in->a);
          int right = idiom_root_copy(f, defs, in->b);
          if (left < 0 || right < 0 || defs[left] < 0 || defs[right] < 0 ||
              in_loop[cfg.inst_block[(size_t)defs[left]]] ||
              in_loop[cfg.inst_block[(size_t)defs[right]]] ||
              f->data[defs[right]].op != NYIR_CONST_I64)
            continue;
          int tmp = in->a;
          in->a = in->b;
          in->b = tmp;
          in->cmp = nyr_cmp_swap_operands(in->cmp);
          free(in_loop);
          free(defs);
          nyr_cfg_free(&cfg);
          return true;
        }
      }
    }
  }
  free(in_loop);
  free(defs);
  nyr_cfg_free(&cfg);
  return true;
}

/*
 * Counted zero-store loop -> memset.
 *
 * LLVM reference: lib/Transforms/Scalar/LoopIdiomRecognize.cpp (the memset
 * form). Reimplemented for NYIR per the opt/pipeline.c reuse rule: cite
 * upstream, reimplement, keep verify/rollback/oracle green.
 *
 * Bench kernels and top-level scripts keep their induction variable in a
 * named slot (`mut i` lowered to address-taken memory with per-iteration
 * loads and stores), which SCEV-lite does not model, so this pass matches
 * the memory-induction shape directly:
 *
 *   preheader: ... st slot, 0                      (last slot store)
 *   header:    iv = ld slot; cmp = iv < LIMIT; br.if cmp -> body
 *   body:      *(base + iv*ELEM) = 0 ... ; st slot, iv + 1 ; br header
 *
 * and replaces the whole loop with rt_memset(base, 0, LIMIT*ELEM) in the
 * preheader. The rewrite is fail-closed: a second exit, an extra loop
 * predecessor, any other store to the slot, any load of the slot outside
 * the loop (deleting the loop changes its final value), a loop-defined
 * value escaping the loop, or any unrecognized instruction cancels the
 * candidate. The loop's per-iteration bounds check is preserved as one
 * check of the last accessed offset, so an out-of-range loop still traps
 * exactly when the original loop's final iteration would have.
 */
typedef struct {
  size_t latch_block;  /* natural-loop latch for block-set rebuild */
  size_t header_block; /* natural-loop header */
  size_t br_pos;       /* preheader terminator index (retargeted) */
  int base_value;      /* loop-invariant base pointer */
  int64_t limit;       /* const trip count; stores span [0, limit) */
  int64_t elem;        /* store width in bytes: 1 or 8 */
  int64_t exit_label;  /* not-taken header successor */
  bool explicit_br;    /* preheader ends in BR (vs falling through) */
} nir_loop_memset_cand_t;

/*
 * Two address values name the same slot when their roots carry the same
 * symbol (ADDR_SYMBOL) or the same local frame slot (ADDR_LOCAL).
 */
static bool idiom_memset_same_slot(const nyr_func_t *f, const int *defs, int a,
                                   int b) {
  a = idiom_root_copy(f, defs, a);
  b = idiom_root_copy(f, defs, b);
  if (a < 0 || b < 0 || a >= f->next_value || b >= f->next_value)
    return false;
  if (a == b)
    return true;
  if (defs[a] < 0 || defs[b] < 0)
    return false;
  const nyr_inst_t *da = &f->data[defs[a]];
  const nyr_inst_t *db = &f->data[defs[b]];
  if (da->op != db->op)
    return false;
  if (da->op == NYIR_ADDR_SYMBOL)
    return da->symbol && db->symbol && strcmp(da->symbol, db->symbol) == 0;
  if (da->op == NYIR_ADDR_LOCAL)
    return da->imm == db->imm;
  return false;
}

/*
 * `value` must be a load of the induction slot named by `slot`.
 */
static bool idiom_memset_is_slot_load(const nyr_func_t *f, const int *defs,
                                      int value, int slot) {
  value = idiom_root_copy(f, defs, value);
  if (value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  const nyr_inst_t *ld = &f->data[defs[value]];
  if (ld->op != NYIR_LOAD_I64)
    return false;
  return idiom_memset_same_slot(f, defs, ld->a, slot);
}

/*
 * Match `off` against exactly `iv * elem` (or `iv` itself when elem == 1),
 * where `iv` is any load of the induction slot.
 */
static bool idiom_memset_offset_scale(const nyr_func_t *f, const int *defs,
                                      int value, int slot, int64_t elem) {
  int root = idiom_root_copy(f, defs, value);
  if (root < 0 || root >= f->next_value || defs[root] < 0)
    return false;
  const nyr_inst_t *def = &f->data[defs[root]];
  if (def->op == NYIR_LOAD_I64)
    return elem == 1 && idiom_memset_same_slot(f, defs, def->a, slot);
  int64_t factor = 0;
  if (def->op == NYIR_MUL_I64) {
    if (idiom_memset_is_slot_load(f, defs, def->a, slot) &&
        const_i64_val(f, defs, def->b, &factor))
      return factor == elem;
    if (idiom_memset_is_slot_load(f, defs, def->b, slot) &&
        const_i64_val(f, defs, def->a, &factor))
      return factor == elem;
    return false;
  }
  if (def->op == NYIR_SHL_I64) {
    if (!idiom_memset_is_slot_load(f, defs, def->a, slot))
      return false;
    if (!const_i64_val(f, defs, def->b, &factor) || factor < 0 || factor > 62)
      return false;
    return (INT64_C(1) << factor) == elem;
  }
  return false;
}

/*
 * The store at `store_pos` must be `*(base + iv*elem) = 0` with a
 * loop-invariant base. Returns false when the shape does not match exactly.
 */
static bool idiom_memset_match_store(const nyr_func_t *f, const int *defs,
                                     const nyr_cfg_t *cfg, const bool *in_loop,
                                     int slot, int64_t limit, size_t store_pos,
                                     int *base_out, int64_t *elem_out,
                                     int *off_out) {
  const nyr_inst_t *st = &f->data[store_pos];
  int64_t value = 0;
  if (!const_i64_val(f, defs, st->c, &value) || value != 0)
    return false;
  int64_t elem = (st->flags & NYIR_INST_F_MEM_BYTE) ? 1 : 8;

  int addr = idiom_root_copy(f, defs, st->a);
  if (addr < 0 || addr >= f->next_value || defs[addr] < 0)
    return false;
  const nyr_inst_t *add = &f->data[defs[addr]];
  if (add->op != NYIR_ADD_I64)
    return false;
  /*
   * One operand is the base pointer, the other the `iv * elem` offset.
   * The base is whichever side does not derive from the induction slot.
   */
  int off_value = -1, base_value = -1;
  bool a_is_offset = idiom_memset_offset_scale(f, defs, add->a, slot, elem);
  bool b_is_offset = idiom_memset_offset_scale(f, defs, add->b, slot, elem);
  if (a_is_offset == b_is_offset)
    return false;
  if (b_is_offset) {
    off_value = add->b;
    base_value = add->a;
  } else {
    off_value = add->a;
    base_value = add->b;
  }
  int base = idiom_root_copy(f, defs, base_value);
  if (base < 0 || base >= f->next_value || defs[base] < 0)
    return false;
  /*
   * Require a fresh, sufficiently large allocation to rule out aliases.
   */
  const nyr_inst_t *alloca = &f->data[defs[base]];
  if (alloca->op != NYIR_ALLOCA || in_loop[cfg->inst_block[defs[base]]] ||
      alloca->imm < 0 ||
      (uint64_t)alloca->imm < (uint64_t)limit * (uint64_t)elem)
    return false;
  *base_out = base;
  *elem_out = elem;
  *off_out = off_value;
  return true;
}

/*
 * The deleted loop leaves the induction slot at `limit`. It is safe to
 * remove only if the slot address is used exclusively by its initializer,
 * induction loads, and increment store.
 */
static bool idiom_memset_slot_private(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                      const bool *in_loop, const int *defs,
                                      int slot, size_t preheader,
                                      size_t incr_pos) {
  size_t init_stores = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    bool loop = in_loop[cfg->inst_block[i]];
    bool slot_load =
        in->op == NYIR_LOAD_I64 && idiom_memset_same_slot(f, defs, in->a, slot);
    bool slot_store = in->op == NYIR_STORE_I64 &&
                      idiom_memset_same_slot(f, defs, in->a, slot);
    if (slot_load) {
      if (!loop)
        return false;
    } else if (slot_store) {
      if (i == incr_pos && loop) {
        /*
         * expected induction update
         */
      } else if (!loop && cfg->inst_block[i] == preheader) {
        int64_t value = 0;
        if (!const_i64_val(f, defs, in->c, &value) || value != 0 ||
            ++init_stores != 1)
          return false;
      } else {
        return false;
      }
    }

    int operands[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    size_t operand_count = sizeof(operands) / sizeof(operands[0]);
    for (size_t k = 0; k < operand_count; ++k) {
      if (k == 0 && (slot_load || slot_store))
        continue;
      int value = operands[k];
      if (value >= 0 && value < f->next_value &&
          idiom_memset_same_slot(f, defs, value, slot))
        return false;
    }
    for (size_t k = 0; k < in->extra_args_len; ++k)
      if (idiom_memset_same_slot(f, defs, in->extra_args[k], slot))
        return false;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (idiom_memset_same_slot(f, defs, in->phi_incoming[k].value, slot))
        return false;
  }
  return init_stores == 1;
}

/*
 * No instruction outside the loop may reference a value defined inside it:
 * the entire loop is removed, so every such use would go stale.
 */
static bool idiom_memset_no_escape(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                   const bool *in_loop, const int *defs) {
  for (size_t i = 0; i < f->len; ++i) {
    if (in_loop[cfg->inst_block[i]])
      continue;
    const nyr_inst_t *in = &f->data[i];
    int operands[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < 6; ++k) {
      int v = operands[k];
      if (v >= 0 && v < f->next_value && defs[v] >= 0 &&
          in_loop[cfg->inst_block[defs[v]]])
        return false;
    }
    for (size_t k = 0; k < in->extra_args_len; ++k) {
      int v = in->extra_args[k];
      if (v >= 0 && v < f->next_value && defs[v] >= 0 &&
          in_loop[cfg->inst_block[defs[v]]])
        return false;
    }
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      int v = in->phi_incoming[k].value;
      if (v >= 0 && v < f->next_value && defs[v] >= 0 &&
          in_loop[cfg->inst_block[defs[v]]])
        return false;
    }
  }
  return true;
}

/*
 * Match the memory-induction counted zero-store loop formed by the natural
 * loop of backedge latch -> header. Everything is matched against the input
 * function; a failed match leaves the IR untouched.
 */
static bool idiom_memset_trace_enabled(void) {
  static int cached = -1;
  if (cached < 0)
    cached = getenv("NY_LOOP_MEMSET_DEBUG") != NULL;
  return cached;
}

static int64_t idiom_memset_exit_label(const nyr_func_t *f,
                                       const nyr_cfg_t *cfg, size_t block) {
  if (!f || !cfg || block >= cfg->block_count)
    return -1;
  if (cfg->block_label[block] >= 0)
    return cfg->block_label[block];
  int64_t target = -1;
  for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL || in->op == NYIR_NOP)
      continue;
    if (in->op != NYIR_BR || target >= 0)
      return -1;
    target = in->imm;
  }
  return target;
}

static bool idiom_memset_candidate(const nyr_func_t *f, const int *defs,
                                   const nyr_cfg_t *cfg, size_t latch,
                                   size_t header, nir_loop_memset_cand_t *out) {
  bool *in_loop = calloc(cfg->block_count, sizeof(*in_loop));
  if (!in_loop)
    return false;
  bool ok = true;
  const char *why = "ok";
  int slot = -1;      /* an address value naming the induction slot */
  int iv_load = -1;   /* the header's load of the slot */
  int cmp_value = -1; /* the header compare result feeding br.if */
  int base = -1;
  int off_value = -1;
  int64_t elem = 0, limit = 0;
  size_t store_pos = SIZE_MAX, store_block = SIZE_MAX;
  size_t incr_pos = SIZE_MAX, incr_block = SIZE_MAX;
  size_t br_if_count = 0;
  size_t outside_br_count = 0;
  int64_t exit_label = -1;

  do {
    if (!nyr_cfg_natural_loop_blocks(cfg, latch, header, in_loop,
                                     cfg->block_count)) {
      ok = false;
      why = "line 221";
      break;
    }
    if (idiom_memset_trace_enabled()) {
      for (size_t b = 0; b < cfg->block_count; ++b) {
        fprintf(stderr,
                "[loop-memset] B%zu label=%lld range=%zu..%zu loop=%d succ=", b,
                (long long)cfg->block_label[b], cfg->block_start[b],
                cfg->block_end[b], in_loop[b]);
        for (size_t e = cfg->succ_offsets[b]; e < cfg->succ_offsets[b + 1]; ++e)
          fprintf(stderr, "%s%zu", e == cfg->succ_offsets[b] ? "" : ",",
                  cfg->succ_blocks[e]);
        fputc('\n', stderr);
      }
    }

    /*
     * Exactly one outside predecessor, and it ends in a branch to header.
     */
    size_t outside_preds = 0;
    size_t the_pred = SIZE_MAX;
    for (size_t e = cfg->pred_offsets[header];
         e < cfg->pred_offsets[header + 1]; ++e) {
      size_t p = cfg->pred_blocks[e];
      if (in_loop[p])
        continue;
      ++outside_preds;
      the_pred = p;
    }
    if (outside_preds != 1 || the_pred == SIZE_MAX) {
      ok = false;
      why = "line 237";
      break;
    }
    if (cfg->block_end[the_pred] == cfg->block_start[the_pred]) {
      ok = false;
      why = "line 241";
      break;
    }
    size_t br_pos = cfg->block_end[the_pred] - 1;
    const nyr_inst_t *term = &f->data[br_pos];
    bool explicit_br;
    if (term->op == NYIR_BR && term->imm == cfg->block_label[header]) {
      explicit_br = true;
    } else if (term->op != NYIR_BR && term->op != NYIR_BR_IF &&
               cfg->block_start[header] == cfg->block_end[the_pred]) {
      /*
       * Fallthrough shape: the preheader drops into the header with no
       * terminator. The rewrite appends an exit branch after the memset
       * call instead of retargeting one.
       */
      explicit_br = false;
      br_pos = cfg->block_end[the_pred];
    } else {
      ok = false;
      why = "preheader terminator";
      break;
    }

    /*
     * Walk the whole loop. Allowed: pure address/IV arithmetic, the header's
     * slot load and compare, one zero store, its bounds check, and the
     * increment store. Everything else cancels the candidate.
     */
    for (size_t b = 0; b < cfg->block_count && ok; ++b) {
      if (!in_loop[b])
        continue;
      for (size_t i = cfg->block_start[b]; i < cfg->block_end[b] && ok; ++i) {
        const nyr_inst_t *in = &f->data[i];
        switch (in->op) {
        case NYIR_LABEL:
        case NYIR_PHI:
        case NYIR_CONST_I64:
        case NYIR_COPY:
        case NYIR_ADD_I64:
        case NYIR_SUB_I64:
        case NYIR_MUL_I64:
        case NYIR_SHL_I64:
          break;
        case NYIR_LOAD_I64:
          if (slot < 0 && b == header && in->dst >= 0) {
            /*
             * Adopt the first header load as the induction slot.
             */
            slot = idiom_root_copy(f, defs, in->a);
            iv_load = in->dst;
            if (slot < 0)
              ok = false;
          } else if (slot >= 0 && in->dst >= 0 &&
                     idiom_memset_is_slot_load(f, defs, in->dst, slot)) {
            /*
             * Additional pre-increment loads of the slot are fine; the
             * position rules below pin the ones that matter.
             */
          } else {
            ok = false;
          }
          break;
        case NYIR_CMP_I64:
          if (b == header && cmp_value < 0 && in->dst >= 0 &&
              in->cmp == NYIR_CMP_LT &&
              idiom_memset_is_slot_load(f, defs, in->a, slot) &&
              const_i64_val(f, defs, in->b, &limit) && limit > 0 &&
              limit <= INT64_MAX / 8) {
            cmp_value = in->dst;
          } else {
            ok = false;
          }
          break;
        case NYIR_BR_IF:
          if (b != header || ++br_if_count > 1 ||
              idiom_root_copy(f, defs, in->a) != cmp_value) {
            ok = false;
            why = "line 300";
            break;
          }
          {
            bool inside = false;
            for (size_t t = 0; t < cfg->block_count; ++t) {
              if (in_loop[t] && cfg->block_label[t] == in->imm) {
                inside = true;
                break;
              }
            }
            if (!inside)
              ok = false;
          }
          break;
        case NYIR_BR: {
          bool inside = false;
          for (size_t t = 0; t < cfg->block_count; ++t) {
            if (in_loop[t] && cfg->block_label[t] == in->imm) {
              inside = true;
              break;
            }
          }
          if (inside)
            break;
          if (b != header || ++outside_br_count > 1) {
            ok = false;
            why = "line 326";
            break;
          }
          exit_label = in->imm;
          break;
        }
        case NYIR_BOUNDS_CHECK:
          /*
           * Replacing per-iteration stores with a prevalidated bulk write
           * changes partial-write behavior if a later iteration traps.
           */
          ok = false;
          why = "bounds-checked loop is not eligible";
          break;
        case NYIR_STORE_I64:
          /*
           * Exactly two stores: the slot increment and the zero store. The
           * increment stores to the slot itself; any other store is the
           * zero store.
           */
          if (idiom_memset_same_slot(f, defs, in->a, slot)) {
            if (incr_pos != SIZE_MAX) {
              ok = false;
              why = "line 346";
              break;
            }
            incr_pos = i;
            incr_block = b;
          } else if (store_pos != SIZE_MAX) {
            ok = false;
          } else {
            store_pos = i;
            store_block = b;
          }
          break;
        default:
          ok = false;
          why = "line 359";
          break;
        }
      }
    }
    if (!ok)
      break;
    if (store_pos == SIZE_MAX || incr_pos == SIZE_MAX || cmp_value < 0 ||
        iv_load < 0 || outside_br_count > 1) {
      ok = false;
      why = "incomplete counted-loop shape";
      if (idiom_memset_trace_enabled())
        fprintf(stderr,
                "[loop-memset] shape store=%zu increment=%zu compare=%d "
                "iv-load=%d exit-branches=%zu exit-label=%lld\n",
                store_pos, incr_pos, cmp_value, iv_load, outside_br_count,
                (long long)exit_label);
      break;
    }
    if (outside_br_count == 0) {
      size_t outside_succ = SIZE_MAX;
      for (size_t e = cfg->succ_offsets[header];
           e < cfg->succ_offsets[header + 1]; ++e) {
        size_t succ = cfg->succ_blocks[e];
        if (in_loop[succ])
          continue;
        if (outside_succ != SIZE_MAX) {
          ok = false;
          why = "header has multiple loop exits";
          break;
        }
        outside_succ = succ;
      }
      if (!ok)
        break;
      if (outside_succ == SIZE_MAX ||
          (exit_label = idiom_memset_exit_label(f, cfg, outside_succ)) < 0) {
        ok = false;
        why = "cannot resolve header exit";
        break;
      }
    } else if (exit_label < 0) {
      ok = false;
      why = "missing direct loop exit";
      break;
    }
    /*
     * Ordering: the zero store and the increment share one block and the
     * zero store comes first, so every stored offset is the pre-increment
     * iteration value.
     */
    if (store_block != incr_block || store_pos > incr_pos) {
      ok = false;
      why = "line 377";
      break;
    }
    /*
     * The increment must be `st slot, slot_load + 1` with step exactly 1,
     * consuming a load that runs before it (the header load, or a body load
     * above the increment in the same block).
     */
    {
      int inc_src = idiom_root_copy(f, defs, f->data[incr_pos].c);
      if (inc_src < 0 || inc_src >= f->next_value || defs[inc_src] < 0) {
        ok = false;
        why = "line 388";
        break;
      }
      const nyr_inst_t *add = &f->data[defs[inc_src]];
      if (add->op != NYIR_ADD_I64) {
        ok = false;
        why = "line 393";
        break;
      }
      int64_t step = 0;
      int iv_side = -1;
      if (const_i64_val(f, defs, add->b, &step) && step == 1)
        iv_side = add->a;
      else if (const_i64_val(f, defs, add->a, &step) && step == 1)
        iv_side = add->b;
      else {
        ok = false;
        why = "line 403";
        break;
      }
      if (!idiom_memset_is_slot_load(f, defs, iv_side, slot)) {
        ok = false;
        why = "line 407";
        break;
      }
      int load_def = defs[idiom_root_copy(f, defs, iv_side)];
      size_t load_block = cfg->inst_block[load_def];
      if (load_block != header &&
          (load_block != incr_block || (size_t)load_def > incr_pos)) {
        ok = false;
        why = "line 414";
        break;
      }
    }
    if (!idiom_memset_match_store(f, defs, cfg, in_loop, slot, limit, store_pos,
                                  &base, &elem, &off_value)) {
      ok = false;
      why = "line 420";
      break;
    }
    /*
     * The induction slot must be initialized to zero in the preheader: the
     * preheader is straight-line, so its last slot store dominates the loop
     * and feeds the first iteration's offset.
     */
    {
      int init_pos = -1;
      bool saw_branch = false;
      for (size_t i = cfg->block_start[the_pred]; i < cfg->block_end[the_pred];
           ++i) {
        const nyr_inst_t *in = &f->data[i];
        if (in->op == NYIR_BR_IF) {
          saw_branch = true;
          break;
        }
        if (in->op == NYIR_STORE_I64 &&
            idiom_memset_same_slot(f, defs, in->a, slot))
          init_pos = (int)i;
      }
      int64_t init_value = 0;
      if (saw_branch || init_pos < 0 ||
          !const_i64_val(f, defs, f->data[init_pos].c, &init_value) ||
          init_value != 0) {
        ok = false;
        why = "no dominating zero init in preheader";
        break;
      }
    }
    if (!idiom_memset_slot_private(f, cfg, in_loop, defs, slot, the_pred,
                                   incr_pos)) {
      ok = false;
      why = "induction slot address escapes";
      break;
    }
    /*
     * The zero store's offset load must also read the pre-increment value:
     * it is either the header load or a body load above the zero store.
     */
    int off_root = -1;
    {
      off_root = idiom_root_copy(f, defs, off_value);
      if (off_root < 0 || off_root >= f->next_value || defs[off_root] < 0) {
        ok = false;
        why = "line 432";
        break;
      }
      const nyr_inst_t *off_def = &f->data[defs[off_root]];
      int load_value = -1;
      if (off_def->op == NYIR_LOAD_I64)
        load_value = off_root;
      else if (off_def->op == NYIR_MUL_I64 &&
               idiom_memset_is_slot_load(f, defs, off_def->a, slot))
        load_value = off_def->a;
      else if (off_def->op == NYIR_MUL_I64 &&
               idiom_memset_is_slot_load(f, defs, off_def->b, slot))
        load_value = off_def->b;
      else if (off_def->op == NYIR_SHL_I64 &&
               idiom_memset_is_slot_load(f, defs, off_def->a, slot))
        load_value = off_def->a;
      if (load_value < 0) {
        ok = false;
        why = "line 449";
        break;
      }
      int load_def = defs[idiom_root_copy(f, defs, load_value)];
      if (load_def < 0) {
        ok = false;
        why = "line 454";
        break;
      }
      size_t load_block = cfg->inst_block[load_def];
      if (load_block != header &&
          (load_block != store_block || (size_t)load_def > store_pos)) {
        ok = false;
        why = "line 460";
        break;
      }
    }
    if (!idiom_memset_no_escape(f, cfg, in_loop, defs)) {
      ok = false;
      why = "line 481";
      break;
    }
    /*
     * Deleting the loop changes the slot's final value from `limit` back to
     * the pre-loop 0. Any load of the slot outside the loop could observe
     * that difference, so none may exist.
     */
    for (size_t i = 0; i < f->len && ok; ++i) {
      if (in_loop[cfg->inst_block[i]])
        continue;
      const nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_LOAD_I64 &&
          idiom_memset_same_slot(f, defs, in->a, slot))
        ok = false;
    }
    if (!ok)
      break;

    *out = (nir_loop_memset_cand_t){.latch_block = latch,
                                    .header_block = header,
                                    .br_pos = br_pos,
                                    .base_value = base,
                                    .limit = limit,
                                    .elem = elem,
                                    .exit_label = exit_label,
                                    .explicit_br = explicit_br};
  } while (false);
  if (!ok && idiom_memset_trace_enabled())
    fprintf(stderr, "[loop-memset] reject h=%zu latch=%zu: %s\n", header, latch,
            why);
  free(in_loop);
  return ok;
}

static bool idiom_memset_apply(nyr_func_t *f,
                               const nir_loop_memset_cand_t *cand,
                               const nyr_cfg_t *cfg) {
  bool *in_loop = calloc(cfg->block_count, sizeof(*in_loop));
  if (!in_loop)
    return false;
  if (!nyr_cfg_natural_loop_blocks(cfg, cand->latch_block, cand->header_block,
                                   in_loop, cfg->block_count)) {
    free(in_loop);
    return false;
  }
  size_t count = 3;
  if (!cand->explicit_br)
    count += 1; /* appended exit branch */
  if (f->next_value > INT_MAX - 4 || !nir_ensure_inst_space(f, count)) {
    free(in_loop);
    return false;
  }
  int zero_v = f->next_value++;
  int bytes_v = f->next_value++;

  size_t at = cand->br_pos;
  memmove(&f->data[at + count], &f->data[at], (f->len - at) * sizeof(*f->data));
  f->len += (size_t)count;

  size_t w = at;
  f->data[w++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                              .dst = zero_v,
                              .a = -1,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = 0};
  f->data[w++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                              .dst = bytes_v,
                              .a = -1,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = cand->limit * cand->elem};
  f->data[w++] = (nyr_inst_t){.op = NYIR_CALL,
                              .dst = -1,
                              .a = cand->base_value,
                              .b = zero_v,
                              .c = bytes_v,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = 3,
                              .flags = NYIR_INST_F_EXTERN,
                              .symbol = "rt_memset_raw"};
  f->has_symbol_calls = true;
  for (size_t k = at; k < at + count; ++k)
    f->data[k].effects = nyr_inst_effects(&f->data[k]);

  if (cand->explicit_br) {
    /*
     * Retarget the preheader terminator past the deleted loop.
     */
    f->data[at + count].imm = cand->exit_label;
  } else {
    /*
     * Fallthrough shape: the deleted loop's label follows the inserted
     * sequence, so terminate the preheader with an explicit branch to the
     * exit block instead. The branch is the fourth inserted slot; writing
     * it at at + count overwrote the (shifted) header label and left a
     * stale copy of a loop instruction in the gap.
     */
    f->data[w] = (nyr_inst_t){.op = NYIR_BR,
                                       .dst = -1,
                                       .a = -1,
                                       .b = -1,
                                       .c = -1,
                                       .d = -1,
                                       .e = -1,
                                       .f = -1,
                                       .imm = cand->exit_label,
                                       .effects = NYIR_EFFECT_CONTROL};
  }

  /*
   * Tombstone the loop; a later compaction reclaims the NOPs.
   */
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!in_loop[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i)
      nyr_erase_instruction(f, i + count);
  }
  free(in_loop);
  return true;
}

/*
 * The same idiom after mem2reg, with the induction variable in SSA:
 *
 *   header: iv = phi [pre: 0], [latch: iv + 1]; c = iv < LIMIT; br.if c -> body
 *   body:   st (base + iv*ELEM), 0; br header        (body is the latch)
 *
 * A register induction cannot be clobbered by the stores, so unlike the slot
 * form the base need not be a fresh allocation: the loop writes exactly the
 * bytes [base, base + LIMIT*ELEM) and nothing else, which is what memset
 * writes. Every loop-defined value must be dead after the loop.
 * NYTRIX_NO_LOOP_MEMSET_SSA=1 disables it.
 */
static bool idiom_memset_ssa_candidate(const nyr_func_t *f, const int *defs,
                                       const nyr_cfg_t *cfg, size_t latch,
                                       size_t header,
                                       nir_loop_memset_cand_t *out) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_LOOP_MEMSET_SSA");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  /*
   * C translation units link against libc only; rt_memset_raw is a Nytrix
   * runtime symbol (NYC objects failed to link: qrsyndrome, doitgen, mont64).
   */
  if (disabled || latch == header || f->untagged_values)
    return false;
  bool *in_loop = calloc(cfg->block_count, sizeof(*in_loop));
  if (!in_loop)
    return false;
  bool ok = nyr_cfg_natural_loop_blocks(cfg, latch, header, in_loop,
                                        cfg->block_count);
  size_t the_pred = SIZE_MAX, br_pos = SIZE_MAX;
  bool explicit_br = false;
  int iv = -1, iv_next = -1, cmp_value = -1;
  int64_t limit = 0, exit_label = -1;
  size_t store_pos = SIZE_MAX, br_if_count = 0, outside_br_count = 0;
  for (size_t b = 0; ok && b < cfg->block_count; ++b)
    if (in_loop[b] && b != header && b != latch)
      ok = false;
  /*
   * One outside predecessor, ending in a branch (or falling) into header.
   */
  for (size_t e = cfg->pred_offsets[header];
       ok && e < cfg->pred_offsets[header + 1]; ++e) {
    size_t p = cfg->pred_blocks[e];
    if (in_loop[p])
      continue;
    if (the_pred != SIZE_MAX)
      ok = false;
    the_pred = p;
  }
  if (ok && (the_pred == SIZE_MAX ||
             cfg->block_end[the_pred] == cfg->block_start[the_pred]))
    ok = false;
  if (ok) {
    br_pos = cfg->block_end[the_pred] - 1;
    const nyr_inst_t *term = &f->data[br_pos];
    if (term->op == NYIR_BR && term->imm == cfg->block_label[header]) {
      explicit_br = true;
    } else if (term->op != NYIR_BR && term->op != NYIR_BR_IF &&
               cfg->block_start[header] == cfg->block_end[the_pred]) {
      explicit_br = false;
      br_pos = cfg->block_end[the_pred];
    } else {
      ok = false;
    }
  }
  for (size_t b = 0; ok && b < cfg->block_count; ++b) {
    if (!in_loop[b])
      continue;
    for (size_t i = cfg->block_start[b]; ok && i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      switch (in->op) {
      case NYIR_LABEL:
      case NYIR_NOP:
      case NYIR_CONST_I64:
      case NYIR_COPY:
      case NYIR_ADD_I64:
      case NYIR_SHL_I64:
      case NYIR_MUL_I64:
        break;
      case NYIR_PHI: {
        if (b != header || iv >= 0 || in->phi_incoming_len != 2) {
          ok = false;
          break;
        }
        int64_t init = -1;
        int from_pre = -1, from_latch = -1;
        for (size_t k = 0; k < 2; ++k) {
          int64_t lbl = in->phi_incoming[k].predecessor_label;
          if (lbl == cfg->block_label[latch])
            from_latch = in->phi_incoming[k].value;
          else
            from_pre = in->phi_incoming[k].value;
        }
        if (from_pre < 0 || from_latch < 0 ||
            !const_i64_val(f, defs, from_pre, &init) || init != 0) {
          ok = false;
          break;
        }
        iv = in->dst;
        iv_next = from_latch;
        break;
      }
      case NYIR_CMP_I64:
        if (b != header || cmp_value >= 0 || in->cmp != NYIR_CMP_LT ||
            iv < 0 || idiom_root_copy(f, defs, in->a) != iv ||
            !const_i64_val(f, defs, in->b, &limit) || limit <= 0 ||
            limit > INT64_MAX / 8)
          ok = false;
        else
          cmp_value = in->dst;
        break;
      case NYIR_BR_IF:
        if (b != header || ++br_if_count > 1 ||
            idiom_root_copy(f, defs, in->a) != cmp_value ||
            in->imm != cfg->block_label[latch])
          ok = false;
        break;
      case NYIR_BR: {
        bool inside = in->imm == cfg->block_label[header] ||
                      in->imm == cfg->block_label[latch];
        if (inside)
          break;
        if (b != header || ++outside_br_count > 1)
          ok = false;
        else
          exit_label = in->imm;
        break;
      }
      case NYIR_STORE_I64:
        if (b != latch || store_pos != SIZE_MAX)
          ok = false;
        else
          store_pos = i;
        break;
      default:
        ok = false;
        break;
      }
    }
  }
  if (ok && (iv < 0 || cmp_value < 0 || store_pos == SIZE_MAX))
    ok = false;
  /*
   * iv + 1 feeds the backedge.
   */
  if (ok) {
    int nx = idiom_root_copy(f, defs, iv_next);
    const nyr_inst_t *add =
        nx >= 0 && nx < f->next_value && defs[nx] >= 0 ? &f->data[defs[nx]]
                                                       : NULL;
    int64_t step = 0;
    if (!add || add->op != NYIR_ADD_I64 ||
        !((idiom_root_copy(f, defs, add->a) == iv &&
           const_i64_val(f, defs, add->b, &step) && step == 1) ||
          (idiom_root_copy(f, defs, add->b) == iv &&
           const_i64_val(f, defs, add->a, &step) && step == 1)))
      ok = false;
  }
  int base = -1;
  int64_t elem = 0;
  if (ok) {
    const nyr_inst_t *st = &f->data[store_pos];
    int64_t value = -1;
    elem = (st->flags & NYIR_INST_F_MEM_BYTE) ? 1 : 8;
    int addr = idiom_root_copy(f, defs, st->a);
    const nyr_inst_t *add = addr >= 0 && addr < f->next_value && defs[addr] >= 0
                                ? &f->data[defs[addr]]
                                : NULL;
    if (!const_i64_val(f, defs, st->c, &value) || value != 0 || !add ||
        add->op != NYIR_ADD_I64)
      ok = false;
    for (int side = 0; ok && side < 2 && base < 0; ++side) {
      int off = idiom_root_copy(f, defs, side ? add->a : add->b);
      int bv = idiom_root_copy(f, defs, side ? add->b : add->a);
      bool scaled = false;
      if (elem == 1) {
        scaled = off == iv;
      } else if (off >= 0 && off < f->next_value && defs[off] >= 0) {
        const nyr_inst_t *od = &f->data[defs[off]];
        int64_t k = 0;
        scaled = (od->op == NYIR_SHL_I64 &&
                  idiom_root_copy(f, defs, od->a) == iv &&
                  const_i64_val(f, defs, od->b, &k) && k == 3) ||
                 (od->op == NYIR_MUL_I64 &&
                  ((idiom_root_copy(f, defs, od->a) == iv &&
                    const_i64_val(f, defs, od->b, &k)) ||
                   (idiom_root_copy(f, defs, od->b) == iv &&
                    const_i64_val(f, defs, od->a, &k))) &&
                  k == 8);
      }
      if (scaled && bv >= 0 && bv < f->next_value && defs[bv] >= 0 &&
          !in_loop[cfg->inst_block[defs[bv]]])
        base = bv;
    }
    if (base < 0)
      ok = false;
  }
  if (ok && outside_br_count == 0) {
    size_t outside_succ = SIZE_MAX;
    for (size_t e = cfg->succ_offsets[header];
         ok && e < cfg->succ_offsets[header + 1]; ++e) {
      size_t succ = cfg->succ_blocks[e];
      if (in_loop[succ])
        continue;
      if (outside_succ != SIZE_MAX)
        ok = false;
      outside_succ = succ;
    }
    if (ok && (outside_succ == SIZE_MAX ||
               (exit_label = idiom_memset_exit_label(f, cfg, outside_succ)) <
                   0))
      ok = false;
  } else if (ok && exit_label < 0) {
    ok = false;
  }
  if (ok && !idiom_memset_no_escape(f, cfg, in_loop, defs))
    ok = false;
  /*
   * The rewrite retargets the preheader straight to the exit. A PHI there
   * names the deleted header as a predecessor, so keep such loops.
   */
  for (size_t b = 0; ok && b < cfg->block_count; ++b) {
    if (cfg->block_label[b] != exit_label)
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      if (f->data[i].op == NYIR_PHI) {
        ok = false;
        break;
      }
      if (f->data[i].op != NYIR_LABEL && f->data[i].op != NYIR_NOP)
        break;
    }
  }
  if (ok)
    *out = (nir_loop_memset_cand_t){.latch_block = latch,
                                    .header_block = header,
                                    .br_pos = br_pos,
                                    .base_value = base,
                                    .limit = limit,
                                    .elem = elem,
                                    .exit_label = exit_label,
                                    .explicit_br = explicit_br};
  if (idiom_memset_trace_enabled())
    fprintf(stderr, "[loop-memset-ssa] h=%zu latch=%zu %s\n", header, latch,
            ok ? "match" : "reject");
  free(in_loop);
  return ok;
}

static bool idiom_loop_is_nested(const nyr_cfg_t *cfg, size_t header) {
  if (!cfg || header >= cfg->block_count)
    return false;
  bool *outer = malloc(cfg->block_count * sizeof(*outer));
  if (!outer)
    return false;
  bool nested = false;
  for (size_t h2 = 0; h2 < cfg->block_count && !nested; ++h2) {
    if (h2 == header)
      continue;
    for (size_t pi = cfg->pred_offsets[h2];
         pi < cfg->pred_offsets[h2 + 1] && !nested; ++pi) {
      size_t p2 = cfg->pred_blocks[pi];
      if (!nyr_cfg_is_backedge(cfg, p2, h2))
        continue;
      memset(outer, 0, cfg->block_count * sizeof(*outer));
      if (nyr_cfg_natural_loop_blocks(cfg, p2, h2, outer, cfg->block_count) &&
          outer[header])
        nested = true;
    }
  }
  free(outer);
  return nested;
}

bool nyr_loop_memset(nyr_func_t *f) {
  if (!f || f->len == 0 || f->next_value <= 0)
    return true;
  nyr_cfg_t cfg = {0};
  int *defs = nyr_build_defs(f);
  if (!defs || !nyr_cfg_build(f, &cfg)) {
    free(defs);
    nyr_cfg_free(&cfg);
    return false;
  }
  nir_loop_memset_cand_t *cands = NULL;
  size_t cand_count = 0, cand_cap = 0;
  bool failed = false;
  /*
   * Candidates are matched against the input CFG, then applied in descending
   * preheader position so earlier insertions never shift a pending
   * candidate's instruction indices. Candidate regions are disjoint: a loop
   * containing another zero-store loop has two non-slot stores and never
   * matches twice.
   */
  for (size_t h = 0; h < cfg.block_count && !failed; ++h) {
    for (size_t pi = cfg.pred_offsets[h];
         pi < cfg.pred_offsets[h + 1] && !failed; ++pi) {
      size_t p = cfg.pred_blocks[pi];
      if (!nyr_cfg_is_backedge(&cfg, p, h))
        continue;
      nir_loop_memset_cand_t cand;
      if (!idiom_memset_candidate(f, defs, &cfg, p, h, &cand) &&
          !idiom_memset_ssa_candidate(f, defs, &cfg, p, h, &cand))
        continue;
      /*
       * A small constant zero-init loop nested inside an enclosing loop is
       * much better left for loop_unroll_ssa + RLE/SROA than turned into a
       * rt_memset_raw call: the call clobbers all caller-saved registers across
       * the outer loop and blocks store-to-load forwarding (e.g. mont64's
       * 6-limb tbuf clear).
       */
      if (cand.limit <= 16 && cand.limit * cand.elem <= 128 &&
          idiom_loop_is_nested(&cfg, h))
        continue;
      if (cand_count == cand_cap) {
        size_t new_cap = cand_cap ? cand_cap * 2 : 8;
        nir_loop_memset_cand_t *grown =
            realloc(cands, new_cap * sizeof(*grown));
        if (!grown) {
          failed = true;
          break;
        }
        cands = grown;
        cand_cap = new_cap;
      }
      cands[cand_count++] = cand;
    }
  }
  for (size_t ci = cand_count; ci > 0 && !failed; --ci) {
    if (!idiom_memset_apply(f, &cands[ci - 1], &cfg))
      failed = true;
  }
  if (cand_count && idiom_memset_trace_enabled()) {
    char err[512] = {0};
    if (!nyr_ir_verify(f, err, sizeof(err)))
      fprintf(stderr, "[loop-memset] verify after apply: %s\n", err);
  }
  free(cands);
  free(defs);
  nyr_cfg_free(&cfg);
  return !failed;
}
