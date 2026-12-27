/*
 * Dead-code elimination: removes unused instructions and unreachable
 * basic blocks from NYIR after other passes produce dead values.
 */
#include "base/common.h"
#include "base/compat.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/*
 * These runtime entry points return a valid, NUL-terminated string (managed
 * or raw) or zero on failure. In particular rt_cstr_to_str is NOT in this
 * list: it can return the tagged nil immediate, which rt_cstr_len cannot
 * safely treat as a C-string address.
 */
static bool dce_cstr_producer(const char *symbol) {
  if (!symbol)
    return false;
  static const char *const producers[] = {
      "rt_cstr_concat",          "rt_cstr_replace",
      "rt_cstr_slice",           "rt_cstr_reverse",
      "rt_cstr_repeat",          "rt_cstr_builder_finalize",
      "rt_i64_to_cstr_raw",      "rt_bigint_to_cstr_raw",
      "rt_str_repeat",           "rt_str_repeat_raw",
      "rt_str_chr",              "rt_str_chr_raw"};
  for (size_t i = 0; i < sizeof(producers) / sizeof(*producers); ++i)
    if (strcmp(symbol, producers[i]) == 0)
      return true;
  return false;
}

/*
 * The value must still be a valid string at the length call. Follow only
 * single-definition copies and keep the producer in the same basic block;
 * intervening calls, stores, control edges or synchronization may free or
 * mutate it. The producer's own effects are never suppressed.
 */
static bool dce_cstr_len_safe(const nyr_func_t *f, const int *defs,
                              const nyr_inst_t *in, size_t at) {
  if (!defs || !in || in->a < 0 || in->a >= f->next_value || in->imm != 1)
    return false;
  size_t before = at;
  int value = in->a;
  for (unsigned depth = 0; depth < 8; ++depth) {
    int position = defs[value];
    if (position < 0 || (size_t)position >= before)
      return false;
    const nyr_inst_t *def = &f->data[position];
    if (def->op == NYIR_COPY && def->a >= 0 && def->a < f->next_value) {
      value = def->a;
      before = (size_t)position;
      continue;
    }
    if (def->op == NYIR_CONST_I64 && def->imm == 0)
      return true; /* rt_cstr_len(0) returns zero without reading memory. */
    if (def->op != NYIR_CALL ||
        (def->flags & (NYIR_INST_F_INDIRECT | NYIR_INST_F_SRET |
                       NYIR_INST_F_VARIADIC)) ||
        !dce_cstr_producer(def->symbol))
      return false;
    for (size_t j = (size_t)position + 1; j < at; ++j) {
      const nyr_inst_t *between = &f->data[j];
      if (between->op == NYIR_LABEL || between->op == NYIR_PHI ||
          (nyr_effective_effects(between) &
           (NYIR_EFFECT_CALL | NYIR_EFFECT_WRITE_MEMORY |
            NYIR_EFFECT_WRITE_LOCAL | NYIR_EFFECT_CONTROL |
            NYIR_EFFECT_VOLATILE | NYIR_EFFECT_IO | NYIR_EFFECT_THREAD |
            NYIR_EFFECT_FFI | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT)))
        return false;
    }
    return true;
  }
  return false;
}

static unsigned dce_observable_effects(const nyr_func_t *f,
                                        const int *defs,
                                        const nyr_inst_t *in, size_t at) {
  unsigned effects = nyr_effective_effects(in);
  /*
   * C mode can discard an unused nonvolatile read. Keep MAY_TRAP on the
   * instruction itself: motion/speculation passes still need that fact.
   */
  if (f->untagged_values && in->op == NYIR_LOAD_I64 &&
      !(in->flags & NYIR_INST_F_MEM_VOLATILE) &&
      !(effects & (NYIR_EFFECT_VOLATILE | NYIR_EFFECT_IO)))
    effects &= ~NYIR_EFFECT_MAY_TRAP;
  /*
   * A dead length query over a known valid string has no observable effect.
   * Never erase calls carrying writes, I/O, FFI, unknown effects or any other
   * contract beyond a read and a potentially trapping call.
   */
  if (in->op == NYIR_CALL && in->symbol &&
      strcmp(in->symbol, "rt_cstr_len") == 0 &&
      !(in->flags & (NYIR_INST_F_INDIRECT | NYIR_INST_F_SRET |
                     NYIR_INST_F_VARIADIC |
                     NYIR_INST_F_CONSTANT_TIME)) &&
      !(effects & ~(NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY |
                    NYIR_EFFECT_READ_LOCAL | NYIR_EFFECT_MAY_TRAP)) &&
      defs) {
    const char *disable = getenv("NYTRIX_NO_DCE_CSTR_LEN");
    if ((!disable || !*disable || strcmp(disable, "0") == 0) &&
        dce_cstr_len_safe(f, defs, in, at))
      effects &= ~NYIR_EFFECT_MAY_TRAP;
  }
  return effects;
}

static void dce_mark_value(int value, size_t nv, bool *used, int *work,
                           size_t *work_len) {
  if (value >= 0 && (size_t)value < nv && !used[value]) {
    used[value] = true;
    work[(*work_len)++] = value;
  }
}

static void dce_mark_operands(const nyr_inst_t *in, size_t nv, bool *used,
                              int *work, size_t *work_len) {
  dce_mark_value(in->a, nv, used, work, work_len);
  dce_mark_value(in->b, nv, used, work, work_len);
  if (!(in->op == NYIR_INLINE_ASM &&
        (in->imm == -14 || in->imm == -82 || in->imm == -83)))
    dce_mark_value(in->c, nv, used, work, work_len);
  dce_mark_value(in->d, nv, used, work, work_len);
  dce_mark_value(in->e, nv, used, work, work_len);
  dce_mark_value(in->f, nv, used, work, work_len);
  for (size_t k = 0; k < in->extra_args_len; ++k)
    dce_mark_value(in->extra_args[k], nv, used, work, work_len);
  for (size_t k = 0; k < in->phi_incoming_len; ++k)
    dce_mark_value(in->phi_incoming[k].value, nv, used, work, work_len);
}

static void dce_mark_operands_linear(const nyr_inst_t *in, size_t nv,
                                     bool *used) {
  const int fixed[] = {
      in->a,
      in->b,
      in->op == NYIR_INLINE_ASM &&
              (in->imm == -14 || in->imm == -82 || in->imm == -83)
          ? -1
          : in->c,
      in->d,
      in->e,
      in->f};
  for (size_t k = 0; k < sizeof(fixed) / sizeof(fixed[0]); ++k)
    if (fixed[k] >= 0 && (size_t)fixed[k] < nv)
      used[fixed[k]] = true;
  for (size_t k = 0; k < in->extra_args_len; ++k) {
    int value = in->extra_args[k];
    if (value >= 0 && (size_t)value < nv)
      used[value] = true;
  }
  for (size_t k = 0; k < in->phi_incoming_len; ++k) {
    int value = in->phi_incoming[k].value;
    if (value >= 0 && (size_t)value < nv)
      used[value] = true;
  }
}

/*
 * Sparse label IDs are common after inlining and unrolling. An open-addressed
 * index avoids a full instruction scan for each label and for every computed
 * label address. All keys are nonnegative; -1 is the empty-slot sentinel.
 */
typedef struct {
  int64_t *keys;
  size_t *blocks;
  size_t capacity;
} dce_label_index_t;

static void dce_label_index_free(dce_label_index_t *idx) {
  free(idx->keys);
  free(idx->blocks);
  *idx = (dce_label_index_t){0};
}

static bool dce_label_index_init(dce_label_index_t *idx, size_t expected,
                                 bool with_blocks) {
  if (!expected)
    return true;
  if (expected > SIZE_MAX / 2)
    return false;
  size_t cap = 8;
  while (cap < expected * 2) {
    if (cap > SIZE_MAX / 2)
      return false;
    cap *= 2;
  }
  if (cap > SIZE_MAX / sizeof(*idx->keys) ||
      (with_blocks && cap > SIZE_MAX / sizeof(*idx->blocks)))
    return false;
  idx->keys = malloc(cap * sizeof(*idx->keys));
  idx->blocks = with_blocks ? malloc(cap * sizeof(*idx->blocks)) : NULL;
  if (!idx->keys || (with_blocks && !idx->blocks)) {
    dce_label_index_free(idx);
    return false;
  }
  for (size_t i = 0; i < cap; ++i)
    idx->keys[i] = -1;
  idx->capacity = cap;
  return true;
}

static size_t dce_label_index_slot(const dce_label_index_t *idx,
                                   int64_t label) {
  uint64_t hash = (uint64_t)label;
  hash ^= hash >> 33;
  hash *= UINT64_C(0xff51afd7ed558ccd);
  hash ^= hash >> 33;
  size_t at = (size_t)hash & (idx->capacity - 1);
  while (idx->keys[at] >= 0 && idx->keys[at] != label)
    at = (at + 1) & (idx->capacity - 1);
  return at;
}

static void dce_label_index_add(dce_label_index_t *idx, int64_t label,
                                size_t block) {
  if (label < 0 || !idx->capacity)
    return;
  size_t slot = dce_label_index_slot(idx, label);
  idx->keys[slot] = label;
  if (idx->blocks)
    idx->blocks[slot] = block;
}

static size_t dce_label_index_get(const dce_label_index_t *idx,
                                  int64_t label) {
  if (label < 0 || !idx->capacity)
    return SIZE_MAX;
  size_t slot = dce_label_index_slot(idx, label);
  return idx->keys[slot] == label
             ? (idx->blocks ? idx->blocks[slot] : slot)
             : SIZE_MAX;
}

static bool dce_mark_address_taken_blocks(const nyr_func_t *f, nyr_cfg_t *cfg) {
  if (!f || !cfg || !cfg->block_count)
    return true;
  /*
   * Fully reachable functions need no additional address-taken roots.
   */
  bool all_reachable = true;
  for (size_t b = 0; b < cfg->block_count; ++b)
    all_reachable &= cfg->reachable[b];
  if (all_reachable)
    return true;
  if (cfg->block_count > SIZE_MAX / sizeof(size_t))
    return false;
  dce_label_index_t labels = {0};
  if (cfg->block_count > 16) {
    if (!dce_label_index_init(&labels, cfg->block_count, true))
      return false;
    for (size_t b = 0; b < cfg->block_count; ++b)
      dce_label_index_add(&labels, cfg->block_label[b], b);
  }
  size_t *work = malloc(cfg->block_count * sizeof(*work));
  if (!work) {
    dce_label_index_free(&labels);
    return false;
  }
  size_t work_len = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    int64_t label = -1;
    if (in->op == NYIR_LABEL && (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN)) {
      label = in->imm;
    } else if (in->op != NYIR_ADDR_SYMBOL ||
               !nyr_local_label_symbol_id(in->symbol, &label)) {
      continue;
    }
    size_t block = dce_label_index_get(&labels, label);
    if (!labels.capacity)
      for (size_t b = 0; b < cfg->block_count; ++b)
        if (cfg->block_label[b] == label) {
          block = b;
          break;
        }
    if (block != SIZE_MAX && !cfg->reachable[block]) {
      cfg->reachable[block] = true;
      work[work_len++] = block;
    }
  }
  for (size_t next = 0; next < work_len; ++next) {
    size_t block = work[next];
    for (size_t edge = cfg->succ_offsets[block];
         edge < cfg->succ_offsets[block + 1]; ++edge) {
      size_t successor = cfg->succ_blocks[edge];
      if (!cfg->reachable[successor]) {
        cfg->reachable[successor] = true;
        work[work_len++] = successor;
      }
    }
  }
  free(work);
  dce_label_index_free(&labels);
  return true;
}

/*
 * The label a PHI uses for predecessor block `pred`. A block holding only
 * NOPs (a discarded branch left behind) is transparent: control reaches the
 * successor from that block's own single predecessor.
 */
static int64_t dce_effective_pred_label(const nyr_func_t *f,
                                        const nyr_cfg_t *cfg, size_t pred) {
  for (int hops = 0; hops < 8; ++hops) {
    if (cfg->block_label[pred] >= 0)
      return cfg->block_label[pred];
    for (size_t i = cfg->block_start[pred]; i < cfg->block_end[pred]; ++i)
      if (f->data[i].op != NYIR_NOP)
        return cfg->block_label[pred];
    size_t edges = cfg->pred_offsets[pred + 1] - cfg->pred_offsets[pred];
    if (edges != 1)
      return cfg->block_label[pred];
    pred = cfg->pred_blocks[cfg->pred_offsets[pred]];
  }
  return cfg->block_label[pred];
}

bool nyr_dce_with_changes(nyr_func_t *f, bool *changed) {
  *changed = false;
  if (!f || f->next_value <= 0)
    return true;
  size_t nv = (size_t)f->next_value;
  if (nv > SIZE_MAX / sizeof(int))
    return false;
  bool has_phi = false;
  bool has_control_flow = false;
  bool non_nop_after = false;
  bool return_with_live_tail = false;
  bool has_cstr_len = false;
  for (size_t i = f->len; i > 0; --i) {
    const nyr_inst_t *in = &f->data[i - 1];
    nyr_op_t op = in->op;
    has_phi |= op == NYIR_PHI;
    has_control_flow |= op == NYIR_LABEL || op == NYIR_BR ||
                        op == NYIR_BR_IF || op == NYIR_BR_INDIRECT;
    if (op == NYIR_CALL && in->symbol && strcmp(in->symbol, "rt_cstr_len") == 0)
      has_cstr_len = true;
    if (op == NYIR_RET && non_nop_after)
      return_with_live_tail = true;
    non_nop_after |= op != NYIR_NOP;
  }
  bool stk_used[256] = {0};
  int stk_work[256];
  bool *used = nv <= 256 ? stk_used : (bool *)calloc(nv, sizeof(bool));
  int *work = has_phi ? (nv <= 256 ? stk_work : (int *)malloc(nv * sizeof(*work))) : NULL;
  if (!used || (has_phi && !work)) {
    if (nv > 256)
      free(used);
    if (nv > 256)
      free(work);
    return false;
  }

  /*
   * A label referenced only by an already-dead block must not keep its target
   * alive.  Use the canonical CFG instead of the former linear heuristic,
   * which could retain chains reachable solely from unreachable code.
   */
  bool needs_reachability =
      has_phi || has_control_flow || return_with_live_tail;
  bool pruned_phis = false;
  bool phi_changed = false;
  if (needs_reachability) {
    nyr_cfg_t cfg = {0};
    if (!nyr_cfg_build_topology(f, &cfg)) {
      if (nv > 256) {
        free(used);
        free(work);
      }
      return false;
    }
    if (!dce_mark_address_taken_blocks(f, &cfg)) {
      nyr_cfg_free(&cfg);
      if (nv > 256) {
        free(used);
        free(work);
      }
      return false;
    }
    bool has_dead_blocks = false;
    for (size_t b = 0; b < cfg.block_count; ++b)
      has_dead_blocks |= !cfg.reachable[b];
    if (has_dead_blocks) {
      *changed = true;
      /*
       * Filter PHIs before erasing terminators: turning dead branches into
       * fallthrough would otherwise invent predecessors of live joins.
       */
      for (size_t i = 0; i < f->len; ++i) {
        nyr_inst_t *phi = &f->data[i];
        if (phi->op != NYIR_PHI)
          continue;
        size_t block = cfg.inst_block[i];
        if (!cfg.reachable[block])
          continue;
        size_t out = 0;
        for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
          bool live = false;
          for (size_t edge = cfg.pred_offsets[block];
               edge < cfg.pred_offsets[block + 1]; ++edge) {
            size_t pred = cfg.pred_blocks[edge];
            if (cfg.reachable[pred] &&
                (cfg.block_label[pred] == phi->phi_incoming[k].predecessor_label ||
                 dce_effective_pred_label(f, &cfg, pred) ==
                     phi->phi_incoming[k].predecessor_label)) {
              live = true;
              break;
            }
          }
          if (live)
            phi->phi_incoming[out++] = phi->phi_incoming[k];
        }
        phi->phi_incoming_len = out;
      }
      for (size_t i = f->len; i > 0; --i) {
        size_t inst = i - 1;
        if (cfg.inst_block && !cfg.reachable[cfg.inst_block[inst]])
          (void)nyr_erase_instruction(f, inst);
      }
    }
    /*
     * With no block removal the CFG is still current, including all PHI
     * predecessor edges. Prune using it rather than rebuilding topology.
     */
    if (has_phi && !has_dead_blocks) {
      bool ok = nyr_prune_phis_with_cfg_changes(f, &cfg, &phi_changed);
      *changed |= phi_changed;
      if (!ok) {
        nyr_cfg_free(&cfg);
        if (nv > 256) {
          free(used);
          free(work);
        }
        return false;
      }
      pruned_phis = true;
    }
    nyr_cfg_free(&cfg);
    /*
     * Most optimization rounds have already reachable CFGs. Avoid repeatedly
     * copying the entire instruction array when no block was removed.
     */
    if (has_dead_blocks && !nyr_compact(f)) {
      if (nv > 256) {
        free(used);
        free(work);
      }
      return false;
    }
  }
  if (has_phi && !pruned_phis) {
    bool ok = nyr_prune_phis_with_cfg_changes(f, NULL, &phi_changed);
    *changed |= phi_changed;
    if (!ok) {
      if (nv > 256) {
        free(used);
        free(work);
      }
      return false;
    }
  }

  size_t label_ref_count = 0;
  bool track_labels = has_control_flow || has_phi;
  if (track_labels) {
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      bool reference =
          ((in->op == NYIR_BR || in->op == NYIR_BR_IF) && in->imm >= 0) ||
          (in->op == NYIR_LABEL &&
           (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN) && in->imm >= 0) ||
          (in->op == NYIR_INLINE_ASM &&
           (in->imm == -14 || in->imm == -82 || in->imm == -83) && in->c >= 0);
      int64_t addressed_label = -1;
      reference |= in->op == NYIR_ADDR_SYMBOL &&
                   nyr_local_label_symbol_id(in->symbol, &addressed_label);
      if (label_ref_count > SIZE_MAX - (size_t)reference ||
          label_ref_count + (size_t)reference >
              SIZE_MAX - in->phi_incoming_len) {
        if (nv > 256) {
          free(used);
          free(work);
        }
        return false;
      }
      label_ref_count += (size_t)reference + in->phi_incoming_len;
    }
  }
  dce_label_index_t labels = {0};
  if (track_labels) {
    if (!dce_label_index_init(&labels, label_ref_count, false)) {
      if (nv > 256) {
        free(used);
        free(work);
      }
      return false;
    }
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if ((in->op == NYIR_BR || in->op == NYIR_BR_IF ||
           (in->op == NYIR_LABEL &&
            (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN))) &&
          in->imm >= 0)
        dce_label_index_add(&labels, in->imm, 0);
      if (in->op == NYIR_INLINE_ASM &&
          (in->imm == -14 || in->imm == -82 || in->imm == -83))
        dce_label_index_add(&labels, in->c, 0);
      int64_t addressed_label = -1;
      if (in->op == NYIR_ADDR_SYMBOL &&
          nyr_local_label_symbol_id(in->symbol, &addressed_label))
        dce_label_index_add(&labels, addressed_label, 0);
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        dce_label_index_add(&labels,
                            in->phi_incoming[k].predecessor_label, 0);
    }
  }
#define DCE_LABEL_REFERENCED(label)                                   \
  (track_labels && dce_label_index_get(&labels, (label)) != SIZE_MAX)

  /*
   * Build definitions only when the optional cstring proof has a candidate;
   * it must refer to the post-pruning indices used by the sweeps below. An
   * allocation failure merely declines the optional proof.
   */
  int *defs = has_cstr_len ? nyr_build_defs(f) : NULL;

  if (!has_phi) {
    /*
     * Acyclic SSA is already definition ordered; fuse mark and erase into
     * one reverse sweep so observable effects are computed only once.
     */
    for (size_t i = f->len; i > 0; --i) {
      nyr_inst_t *in = &f->data[i - 1];
      unsigned eff = dce_observable_effects(f, defs, in, i - 1);
      bool keep = (eff & ~(NYIR_EFFECT_CALL | NYIR_EFFECT_ALLOCATION |
                           NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_READ_LOCAL)) !=
                      NYIR_EFFECT_NONE ||
                  in->op == NYIR_RET || in->op == NYIR_BR ||
                  in->op == NYIR_BR_IF || in->op == NYIR_BR_INDIRECT ||
                  (in->op == NYIR_LABEL && DCE_LABEL_REFERENCED(in->imm)) ||
                  (in->dst >= 0 && used[in->dst]);
      if (keep)
        dce_mark_operands_linear(in, nv, used);
      else {
        *changed = true;
        (void)nyr_erase_instruction(f, i - 1);
      }
    }
  } else {
    /*
     * Seed from observable instructions and follow SSA definitions. Each
     * value enters once, so cyclic PHI webs need no whole-function rescans.
     */
    size_t work_len = 0;
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *in = &f->data[i];
      unsigned eff = dce_observable_effects(f, defs, in, i);
      bool side_effect =
          (eff & ~(NYIR_EFFECT_CALL | NYIR_EFFECT_ALLOCATION |
                   NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_READ_LOCAL)) !=
              NYIR_EFFECT_NONE ||
          in->op == NYIR_RET || in->op == NYIR_BR ||
          in->op == NYIR_BR_IF || in->op == NYIR_BR_INDIRECT;
      if (in->op == NYIR_LABEL)
        side_effect = DCE_LABEL_REFERENCED(in->imm);
      if (side_effect)
        dce_mark_operands(in, nv, used, work, &work_len);
    }
    if (nv > SIZE_MAX / sizeof(size_t) || f->len > SIZE_MAX / sizeof(size_t)) {
      dce_label_index_free(&labels);
      free(defs);
      if (nv > 256) {
        free(used);
        free(work);
      }
      return false;
    }
    size_t *def_head = (size_t *)malloc(nv * sizeof(*def_head));
    size_t *def_next =
        f->len ? (size_t *)malloc(f->len * sizeof(*def_next)) : NULL;
    if (!def_head || (f->len && !def_next)) {
      free(def_head);
      free(def_next);
      dce_label_index_free(&labels);
      free(defs);
      if (nv > 256) {
        free(used);
        free(work);
      }
      return false;
    }
    for (size_t v = 0; v < nv; ++v)
      def_head[v] = SIZE_MAX;
    for (size_t i = 0; i < f->len; ++i) {
      int value = f->data[i].dst;
      if (value >= 0 && (size_t)value < nv) {
        def_next[i] = def_head[value];
        def_head[value] = i;
      } else {
        def_next[i] = SIZE_MAX;
      }
    }
    for (size_t head = 0; head < work_len; ++head) {
      int value = work[head];
      for (size_t def = def_head[value]; def != SIZE_MAX; def = def_next[def]) {
        dce_mark_operands(&f->data[def], nv, used, work, &work_len);
      }
    }
    free(def_head);
    free(def_next);
  }

  if (has_phi) {
    for (size_t i = f->len; i > 0; --i) {
      nyr_inst_t *in = &f->data[i - 1];
      unsigned eff = dce_observable_effects(f, defs, in, i - 1);
      bool side_effect =
          (eff & ~(NYIR_EFFECT_CALL | NYIR_EFFECT_ALLOCATION |
                   NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_READ_LOCAL)) !=
              NYIR_EFFECT_NONE ||
          in->op == NYIR_RET || in->op == NYIR_BR ||
          in->op == NYIR_BR_IF || in->op == NYIR_BR_INDIRECT;
      if (in->op == NYIR_LABEL)
        side_effect = DCE_LABEL_REFERENCED(in->imm);
      if (!side_effect && !(in->dst >= 0 && used[in->dst])) {
        *changed = true;
        (void)nyr_erase_instruction(f, i - 1);
      }
    }
  }
  dce_label_index_free(&labels);
  free(defs);
  if (nv > 256) {
    free(used);
    free(work);
  }
#undef DCE_LABEL_REFERENCED
  return true;
}

bool nyr_dce(nyr_func_t *f) {
  bool changed;
  return nyr_dce_with_changes(f, &changed);
}
