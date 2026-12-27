/*
 * Exact i64 diamond if-conversion.
 *
 * The pass only speculates a whitelist of non-trapping scalar operations.  It
 * requires header -> {false,true} -> join with two exclusive predecessors and
 * exactly one join PHI, then moves both bounded arms before SELECT_I64.
 */
#include "code/backend/passes/util.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/*
 * Set by the pipeline around its final if-conversion, after the loop and
 * vectorizer passes: splitting a shared join before them hides shapes the
 * vectorizer handles itself (cd's nested conditional count).
 */
_Thread_local bool nyr_ifconv_late = false;

typedef struct {
  size_t insts[8];
  size_t count;
  size_t branch;
  int value;
  int64_t label;
} ifc_arm_t;

typedef struct {
  int64_t slot;
  int false_value;
  int true_value;
} ifc_store_pair_t;

typedef struct {
  size_t phi_index;
  int false_value;
  int true_value;
} ifc_phi_pair_t;

static bool ifc_single_predecessor(const nyr_cfg_t *cfg, size_t block,
                                   size_t predecessor) {
  return cfg && block < cfg->block_count &&
         cfg->pred_offsets[block + 1] - cfg->pred_offsets[block] == 1 &&
         cfg->pred_blocks[cfg->pred_offsets[block]] == predecessor;
}

static bool ifc_has_predecessors(const nyr_cfg_t *cfg, size_t block,
                                 size_t first, size_t second,
                                 size_t *pred_count_out) {
  if (!cfg || block >= cfg->block_count || first == second)
    return false;
  size_t begin = cfg->pred_offsets[block];
  size_t end = cfg->pred_offsets[block + 1];
  if (end - begin < 2)
    return false;
  bool seen_first = false, seen_second = false;
  for (size_t i = begin; i < end; ++i) {
    if (cfg->pred_blocks[i] == first)
      seen_first = true;
    else if (cfg->pred_blocks[i] == second)
      seen_second = true;
  }
  if (pred_count_out)
    *pred_count_out = end - begin;
  return seen_first && seen_second;
}

static bool ifc_diamond_is_in_loop(const nyr_cfg_t *cfg, size_t header,
                                   size_t false_block, size_t true_block,
                                   size_t join, bool *cache, bool *cache_valid) {
  if (!cfg || !cfg->block_count)
    return false;
  if (cache && *cache_valid && cache[header] && cache[false_block] &&
      cache[true_block] && cache[join])
    return true;
  bool *members = calloc(cfg->block_count, sizeof(*members));
  if (!members)
    return false;
  bool in_loop = false;
  for (size_t latch = 0; latch < cfg->block_count && !in_loop; ++latch) {
    for (size_t edge = cfg->succ_offsets[latch];
         edge < cfg->succ_offsets[latch + 1]; ++edge) {
      size_t loop_header = cfg->succ_blocks[edge];
      if (!nyr_cfg_is_backedge(cfg, latch, loop_header) ||
          !nyr_cfg_natural_loop_blocks(cfg, latch, loop_header, members,
                                       cfg->block_count))
        continue;
      in_loop = members[header] && members[false_block] &&
                members[true_block] && members[join];
      if (in_loop)
        break;
    }
  }
  if (in_loop && cache) {
    memcpy(cache, members, cfg->block_count * sizeof(*members));
    *cache_valid = true;
  }
  free(members);
  return in_loop;
}

static size_t ifc_arm_cost(const nyr_func_t *f, const ifc_arm_t *arm) {
  size_t cost = 0;
  for (size_t i = 0; i < arm->count; ++i) {
    nyr_op_t op = f->data[arm->insts[i]].op;
    if (op == NYIR_MUL_I64)
      cost += 4;
    else if (op != NYIR_CONST_I64 && op != NYIR_COPY)
      ++cost;
  }
  return cost;
}

/*
 * Source lowering can leave empty forward blocks on either diamond edge,
 * including an unlabeled fallthrough block after BR_IF. The exclusive-edge
 * check below still requires a unique predecessor through every bridge.
 */
static size_t ifc_resolve_empty_bridges(const nyr_func_t *f,
                                        const nyr_cfg_t *cfg, size_t block) {
  for (size_t hops = 0;
       f && cfg && block < cfg->block_count && hops < cfg->block_count;
       ++hops) {
    if (cfg->succ_offsets[block + 1] - cfg->succ_offsets[block] != 1)
      return block;
    size_t branch = SIZE_MAX;
    bool empty = true;
    for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
      nyr_op_t op = f->data[i].op;
      if (op == NYIR_LABEL || op == NYIR_NOP)
        continue;
      if (op == NYIR_BR && branch == SIZE_MAX)
        branch = i;
      else
        empty = false;
    }
    if (!empty || branch == SIZE_MAX)
      return block;
    block = cfg->succ_blocks[cfg->succ_offsets[block]];
  }
  return block;
}

static bool ifc_exclusive_edge(const nyr_func_t *f, const nyr_cfg_t *cfg,
                               size_t header, size_t edge_entry,
                               size_t resolved) {
  size_t predecessor = header;
  for (size_t hops = 0;
       hops < cfg->block_count && edge_entry < cfg->block_count; ++hops) {
    if (!ifc_single_predecessor(cfg, edge_entry, predecessor))
      return false;
    if (edge_entry == resolved)
      return true;
    size_t branch = SIZE_MAX;
    for (size_t i = cfg->block_start[edge_entry];
         i < cfg->block_end[edge_entry]; ++i) {
      nyr_op_t op = f->data[i].op;
      if (op == NYIR_LABEL || op == NYIR_NOP)
        continue;
      if (op != NYIR_BR || branch != SIZE_MAX)
        return false;
      branch = i;
    }
    if (branch == SIZE_MAX ||
        cfg->succ_offsets[edge_entry + 1] - cfg->succ_offsets[edge_entry] != 1)
      return false;
    predecessor = edge_entry;
    edge_entry = cfg->succ_blocks[cfg->succ_offsets[edge_entry]];
  }
  return false;
}

/*
 * A resolved arm may be the join itself when the arm block only branches to
 * it.  That edge is still exclusive: every block on the way down to the join
 * has exactly one predecessor, and the join owns the diamond's two.
 */
static bool ifc_exclusive_bridge(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                 size_t header, size_t entry, size_t join,
                                 size_t *arm_block) {
  size_t predecessor = header;
  size_t last = SIZE_MAX;
  for (size_t hops = 0; hops < cfg->block_count && entry < cfg->block_count;
       ++hops) {
    if (entry == join) {
      if (arm_block)
        *arm_block = last;
      return last != SIZE_MAX;
    }
    if (!ifc_single_predecessor(cfg, entry, predecessor))
      return false;
    last = entry;
    size_t branch = SIZE_MAX;
    for (size_t i = cfg->block_start[entry]; i < cfg->block_end[entry]; ++i) {
      nyr_op_t op = f->data[i].op;
      if (op == NYIR_LABEL || op == NYIR_NOP)
        continue;
      if (op != NYIR_BR || branch != SIZE_MAX)
        return false;
      branch = i;
    }
    if (branch == SIZE_MAX ||
        cfg->succ_offsets[entry + 1] - cfg->succ_offsets[entry] != 1)
      return false;
    predecessor = entry;
    entry = cfg->succ_blocks[cfg->succ_offsets[entry]];
  }
  return false;
}

static bool ifc_boolean_condition(const nyr_func_t *f, const int *defs,
                                  int value, unsigned depth) {
  if (!f || !defs || value < 0 || value >= f->next_value || depth > 16 ||
      defs[value] < 0)
    return false;
  const nyr_inst_t *def = &f->data[(size_t)defs[value]];
  if (def->op == NYIR_CMP_I64 || def->op == NYIR_CMP_F64 ||
      def->op == NYIR_CMP_F32)
    return true;
  if (def->op == NYIR_CONST_I64)
    return def->imm == 0 || def->imm == 1;
  if (def->op == NYIR_SELECT_I64)
    return ifc_boolean_condition(f, defs, def->b, depth + 1) &&
           ifc_boolean_condition(f, defs, def->c, depth + 1);
  if (def->op == NYIR_AND_I64 || def->op == NYIR_OR_I64 ||
      def->op == NYIR_XOR_I64)
    return ifc_boolean_condition(f, defs, def->a, depth + 1) &&
           ifc_boolean_condition(f, defs, def->b, depth + 1);
  return def->op == NYIR_COPY &&
         ifc_boolean_condition(f, defs, def->a, depth + 1);
}

static bool ifc_safe_arm_op(const nyr_inst_t *in) {
  bool local_load = in && in->op == NYIR_LOAD_LOCAL &&
                    nyr_inst_effects(in) == NYIR_EFFECT_READ_LOCAL &&
                    in->scalar_class == NYIR_SCALAR_I64_RAW;
  bool local_store = in && in->op == NYIR_STORE_LOCAL &&
                     nyr_inst_effects(in) == NYIR_EFFECT_WRITE_LOCAL &&
                     in->scalar_class == NYIR_SCALAR_I64_RAW;
  if (!in || (in->dst < 0 && !local_store) ||
      (!local_load && !local_store &&
       nyr_inst_effects(in) != NYIR_EFFECT_NONE) ||
      in->extra_args || in->extra_args_len || in->arg_sizes ||
      in->phi_incoming || in->phi_incoming_len || in->symbol)
    return false;
  switch (in->op) {
  case NYIR_LOAD_LOCAL:
    return local_load && in->imm >= 0;
  case NYIR_STORE_LOCAL:
    return local_store && in->imm >= 0 && in->a >= 0;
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
  case NYIR_ROR_I64:
  case NYIR_ROR32_I64:
  case NYIR_BSWAP_I64:
  case NYIR_BSWAP32_I64:
  case NYIR_CMP_I64:
  case NYIR_SELECT_I64:
    return true;
  default:
    return false;
  }
}

static bool ifc_value_available(const nyr_cfg_t *cfg, const int *defs,
                                const ifc_arm_t *arm, size_t header,
                                size_t header_branch, int value) {
  if (!cfg || !defs || !arm || value < 0 || defs[value] < 0)
    return false;
  size_t def = (size_t)defs[value];
  for (size_t i = 0; i < arm->count; ++i)
    if (arm->insts[i] == def)
      return true;
  size_t def_block = cfg->inst_block[def];
  return (def_block == header && def < header_branch) ||
         (def_block != header && nyr_cfg_dominates(cfg, def_block, header));
}

static bool ifc_arm_operands_available(const nyr_cfg_t *cfg, const int *defs,
                                       const ifc_arm_t *arm, size_t header,
                                       size_t header_branch,
                                       const nyr_inst_t *in) {
  if (in->op == NYIR_CONST_I64 || in->op == NYIR_LOAD_LOCAL)
    return true;
  if (!ifc_value_available(cfg, defs, arm, header, header_branch, in->a))
    return false;
  if (in->op == NYIR_COPY || in->op == NYIR_STORE_LOCAL)
    return true;
  if (!ifc_value_available(cfg, defs, arm, header, header_branch, in->b))
    return false;
  if (in->op == NYIR_SELECT_I64)
    return ifc_value_available(cfg, defs, arm, header, header_branch, in->c);
  return true;
}

typedef struct {
  size_t count;
  size_t *first_store;
  bool *escaped;
} ifc_local_index_t;

static void ifc_local_index_free(ifc_local_index_t *index) {
  free(index->first_store);
  free(index->escaped);
  *index = (ifc_local_index_t){0};
}

/*
 * The CFG snapshot remains immutable while collecting a batch. Most loads
 * in a long chain of diamonds have the same dominating initialization.
 */
static bool ifc_no_batch(void) {
  static int c = -1;
  if (c < 0) c = getenv("NYTRIX_NO_IFCONV_BATCH") != NULL ? 1 : 0;
  return c != 0;
}
static bool ifc_no_phi_raw(void) {
  static int c = -1;
  if (c < 0) c = getenv("NYTRIX_NO_IFCONV_PHI_RAW") != NULL ? 1 : 0;
  return c != 0;
}
static bool ifc_no_both_empty(void) {
  static int c = -1;
  if (c < 0) c = getenv("NYTRIX_NO_IFCONV_BOTH_EMPTY") != NULL ? 1 : 0;
  return c != 0;
}
static bool ifc_trace_batch(void) {
  static int c = -1;
  if (c < 0) c = getenv("NY_TRACE_IFCONV_BATCH") != NULL ? 1 : 0;
  return c != 0;
}

static void ifc_local_index_init(ifc_local_index_t *index, const nyr_func_t *f) {
  size_t count = nyr_max_local(f);
  if (f->len < 512 || count == 0 || count > 65536 ||
      ifc_no_batch())
    return;
  index->first_store = malloc(count * sizeof(*index->first_store));
  index->escaped = calloc(count, sizeof(*index->escaped));
  if (!index->first_store || !index->escaped) {
    ifc_local_index_free(index);
    return;
  }
  index->count = count;
  for (size_t slot = 0; slot < count; ++slot)
    index->first_store[slot] = SIZE_MAX;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->imm < 0 || (uint64_t)in->imm >= count) continue;
    if (in->op == NYIR_ADDR_LOCAL) index->escaped[in->imm] = true;
    if (in->op == NYIR_STORE_LOCAL && index->first_store[in->imm] == SIZE_MAX)
      index->first_store[in->imm] = i;
  }
}

static bool ifc_local_load_is_initialized(const nyr_func_t *f,
                                          const nyr_cfg_t *cfg, size_t header,
                                          size_t header_branch, int64_t slot,
                                          const ifc_local_index_t *index) {
  if (!f || !cfg || slot < 0)
    return false;
  bool initialized = (uint64_t)slot < f->param_count;
  bool indexed = index && (uint64_t)slot < index->count;
  if (indexed) {
    if (index->escaped[slot]) return false;
    if (initialized) return true;
    size_t i = index->first_store[slot];
    if (i == SIZE_MAX) return false;
    size_t block = cfg->inst_block[i];
    if ((block == header && i < header_branch) ||
        (block != header && nyr_cfg_dominates(cfg, block, header)))
      return true;
  }
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (!indexed && in->op == NYIR_ADDR_LOCAL && in->imm == slot)
      return false;
    if (in->op != NYIR_STORE_LOCAL || in->imm != slot)
      continue;
    size_t block = cfg->inst_block[i];
    if ((block == header && i < header_branch) ||
        (block != header && nyr_cfg_dominates(cfg, block, header)))
      initialized = true;
  }
  return initialized;
}

static bool ifc_arm_store_pairs(const nyr_func_t *f, const ifc_arm_t *false_arm,
                                const ifc_arm_t *true_arm,
                                ifc_store_pair_t *pairs, size_t *pair_count,
                                const ifc_local_index_t *index) {
  if (!f || !false_arm || !true_arm || !pairs || !pair_count)
    return false;
  *pair_count = 0;
  bool matched[8] = {false};
  for (size_t i = 0; i < false_arm->count; ++i) {
    const nyr_inst_t *false_store = &f->data[false_arm->insts[i]];
    if (false_store->op != NYIR_STORE_LOCAL)
      continue;
    if (*pair_count >= 8)
      return false;
    if (index && false_store->imm >= 0 &&
        (uint64_t)false_store->imm < index->count) {
      if (index->escaped[false_store->imm]) return false;
    } else {
      for (size_t at = 0; at < f->len; ++at)
        if (f->data[at].op == NYIR_ADDR_LOCAL &&
            f->data[at].imm == false_store->imm)
          return false;
    }
    size_t match = SIZE_MAX;
    for (size_t j = 0; j < true_arm->count; ++j) {
      const nyr_inst_t *true_store = &f->data[true_arm->insts[j]];
      if (true_store->op != NYIR_STORE_LOCAL ||
          true_store->imm != false_store->imm)
        continue;
      if (match != SIZE_MAX)
        return false;
      match = j;
    }
    if (match == SIZE_MAX || matched[match])
      return false;
    const nyr_inst_t *true_store = &f->data[true_arm->insts[match]];
    matched[match] = true;
    pairs[(*pair_count)++] = (ifc_store_pair_t){
        .slot = false_store->imm,
        .false_value = false_store->a,
        .true_value = true_store->a,
    };
  }
  for (size_t j = 0; j < true_arm->count; ++j)
    if (f->data[true_arm->insts[j]].op == NYIR_STORE_LOCAL && !matched[j])
      return false;
  return true;
}

static bool ifc_arms_have_stable_local_loads(const nyr_func_t *f,
                                             const nyr_cfg_t *cfg,
                                             size_t header,
                                             size_t header_branch,
                                             const ifc_arm_t *false_arm,
                                             const ifc_arm_t *true_arm,
                                             const ifc_local_index_t *index) {
  const ifc_arm_t *arms[] = {false_arm, true_arm};
  for (size_t a = 0; a < 2; ++a) {
    const ifc_arm_t *arm = arms[a];
    for (size_t i = 0; i < arm->count; ++i) {
      const nyr_inst_t *load = &f->data[arm->insts[i]];
      if (load->op != NYIR_LOAD_LOCAL)
        continue;
      if (!ifc_local_load_is_initialized(f, cfg, header, header_branch,
                                         load->imm, index))
        return false;
      for (size_t other_arm = 0; other_arm < 2; ++other_arm) {
        const ifc_arm_t *writes = arms[other_arm];
        for (size_t j = 0; j < writes->count; ++j) {
          const nyr_inst_t *write = &f->data[writes->insts[j]];
          if (write->op == NYIR_STORE_LOCAL && write->imm == load->imm &&
              other_arm == a && writes->insts[j] < arm->insts[i])
            return false;
        }
      }
    }
  }
  return true;
}

static bool ifc_parse_arm(const nyr_func_t *f, const nyr_cfg_t *cfg,
                          const int *defs, size_t block, size_t header,
                          size_t header_branch, int64_t join_label,
                          ifc_arm_t *arm) {
  if (!f || !cfg || !defs || !arm || block >= cfg->block_count ||
      cfg->block_label[block] < 0 ||
      cfg->succ_offsets[block + 1] - cfg->succ_offsets[block] != 1 ||
      cfg->block_label[cfg->succ_blocks[cfg->succ_offsets[block]]] !=
          join_label)
    return false;
  *arm = (ifc_arm_t){
      .branch = SIZE_MAX, .value = -1, .label = cfg->block_label[block]};
  for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL || in->op == NYIR_NOP)
      continue;
    if (in->op == NYIR_BR) {
      if (in->imm != join_label || arm->branch != SIZE_MAX)
        return false;
      arm->branch = i;
      continue;
    }
    if (arm->branch != SIZE_MAX || arm->count == 8 || !ifc_safe_arm_op(in) ||
        !ifc_arm_operands_available(cfg, defs, arm, header, header_branch, in))
      return false;
    arm->insts[arm->count++] = i;
  }
  /*
   * An arm that only branches to the join contributes no speculation: its
   * value is the one the PHI already names for this edge.
   */
  return arm->count != 0 || arm->branch != SIZE_MAX;
}

static bool ifc_arm_defines(const nyr_func_t *f, const ifc_arm_t *arm,
                            int value);

static bool ifc_arm_value_ok(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             const int *defs, const ifc_arm_t *arm,
                             size_t header, size_t header_branch, int value) {
  if (ifc_arm_defines(f, arm, value))
    return true;
  return ifc_value_available(cfg, defs, arm, header, header_branch, value);
}

/*
 * A join may merge several values; convert them all so the arm blocks can be
 * removed without leaving PHIs that name dead predecessors.
 */
static bool ifc_join_phis(const nyr_func_t *f, const nyr_cfg_t *cfg,
                          size_t join, const ifc_arm_t *false_arm,
                          const ifc_arm_t *true_arm, int64_t header_label,
                          bool multi_pred_join, ifc_phi_pair_t *pairs,
                          size_t *pair_count) {
  if (!f || !cfg || !false_arm || !true_arm || !pairs || !pair_count ||
      join >= cfg->block_count || cfg->block_label[join] < 0)
    return false;
  if (multi_pred_join && header_label < 0)
    return false;
  *pair_count = 0;
  for (size_t i = cfg->block_start[join]; i < cfg->block_end[join]; ++i) {
    const nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    if (*pair_count >= 8)
      return false;
    if (phi->dst < 0 || !phi->phi_incoming ||
        (multi_pred_join ? phi->phi_incoming_len < 2
                         : phi->phi_incoming_len != 2))
      return false;
    int false_value = -1, true_value = -1;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      int64_t lbl = phi->phi_incoming[k].predecessor_label;
      if (lbl == false_arm->label) {
        if (false_value >= 0)
          return false;
        false_value = phi->phi_incoming[k].value;
      } else if (lbl == true_arm->label) {
        if (true_value >= 0)
          return false;
        true_value = phi->phi_incoming[k].value;
      } else if (!multi_pred_join || lbl == header_label) {
        return false;
      }
    }
    if (false_value < 0 || true_value < 0)
      return false;
    pairs[(*pair_count)++] = (ifc_phi_pair_t){i, false_value, true_value};
  }
  return *pair_count > 0;
}

static bool ifc_arm_defines(const nyr_func_t *f, const ifc_arm_t *arm,
                            int value) {
  if (!f || !arm)
    return false;
  for (size_t i = 0; i < arm->count; ++i)
    if (f->data[arm->insts[i]].dst == value)
      return true;
  return false;
}

/*
 * A converted arm keeps its label while its body and branch become NOPs, so
 * the dead block falls through into whatever follows it. When that is a
 * join block (a split join sits right after its arms) the dead edge counts
 * as a predecessor and blocks threading. Drop the label once nothing names
 * it: the NOP run then follows an unconditional terminator and has no edge.
 */
static void ifc_erase_dead_arm_label(nyr_func_t *f, int64_t label) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_IFCONV_SPLIT_JOIN");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  if (disabled || label < 0)
    return;
  size_t at = SIZE_MAX;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if ((in->op == NYIR_BR || in->op == NYIR_BR_IF) && in->imm == label)
      return;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].predecessor_label == label)
        return;
    if (in->op == NYIR_LABEL && in->imm == label)
      at = i;
  }
  if (at == SIZE_MAX || at == 0)
    return;
  /*
   * The block before the label must end in an unconditional terminator.
   */
  size_t prev = at;
  while (prev > 0 && f->data[prev - 1].op == NYIR_NOP)
    --prev;
  if (prev == 0 || (f->data[prev - 1].op != NYIR_BR &&
                    f->data[prev - 1].op != NYIR_RET))
    return;
  /*
   * Only NOPs may remain in the dead block.
   */
  for (size_t i = at + 1; i < f->len && f->data[i].op != NYIR_LABEL; ++i)
    if (f->data[i].op != NYIR_NOP)
      return;
  (void)nyr_erase_instruction(f, at);
}

/*
 * A multi-predecessor join keeps its PHIs, so every PHI must still name
 * exactly the join's CFG predecessors after the arms are folded. An arm
 * block that cannot be erased (its label is still referenced elsewhere)
 * stays a predecessor, and the rewrite must then be undone.
 */
static bool ifc_join_phis_match_cfg(const nyr_func_t *f, int64_t join_label) {
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg))
    return false;
  bool ok = true, found = false;
  for (size_t b = 0; ok && b < cfg.block_count; ++b) {
    if (cfg.block_label[b] != join_label)
      continue;
    found = true;
    size_t pb = cfg.pred_offsets[b], pe = cfg.pred_offsets[b + 1];
    for (size_t i = cfg.block_start[b]; ok && i < cfg.block_end[b]; ++i) {
      const nyr_inst_t *phi = &f->data[i];
      if (phi->op != NYIR_PHI)
        continue;
      for (size_t q = pb; ok && q < pe; ++q) {
        int64_t want = cfg.block_label[cfg.pred_blocks[q]];
        bool seen = false;
        for (size_t k = 0; k < phi->phi_incoming_len && !seen; ++k)
          seen = phi->phi_incoming[k].predecessor_label == want;
        ok = seen;
      }
      for (size_t k = 0; ok && k < phi->phi_incoming_len; ++k) {
        bool seen = false;
        for (size_t q = pb; q < pe && !seen; ++q)
          seen = cfg.block_label[cfg.pred_blocks[q]] ==
                 phi->phi_incoming[k].predecessor_label;
        ok = seen;
      }
    }
  }
  nyr_cfg_free(&cfg);
  return ok && found;
}

static bool ifc_rewrite(nyr_func_t *f, size_t branch, size_t trailing_br,
                        const ifc_arm_t *false_arm, const ifc_arm_t *true_arm,
                        const ifc_phi_pair_t *phis, size_t phi_count,
                        const ifc_store_pair_t *store_pairs,
                        size_t store_pair_count, int64_t header_label,
                        int64_t join_label, bool multi_pred_join,
                        bool normalize_condition, bool refresh, size_t region_end) {
  if (!f || !phis || phi_count == 0 || phi_count > 8)
    return false;
  size_t moved_count = 0;
  for (size_t i = 0; i < false_arm->count; ++i)
    moved_count += f->data[false_arm->insts[i]].op != NYIR_STORE_LOCAL;
  for (size_t i = 0; i < true_arm->count; ++i)
    moved_count += f->data[true_arm->insts[i]].op != NYIR_STORE_LOCAL;
  if (moved_count > 32)
    return false;
  size_t inserted = moved_count + 2 * store_pair_count + phi_count + 1 +
                    (normalize_condition ? 2 : 0);
  size_t delta = inserted - 1;
  nyr_inst_t moved[32];
  size_t n = 0;
  for (size_t i = 0; i < false_arm->count; ++i)
    if (f->data[false_arm->insts[i]].op != NYIR_STORE_LOCAL)
      moved[n++] = f->data[false_arm->insts[i]];
  for (size_t i = 0; i < true_arm->count; ++i)
    if (f->data[true_arm->insts[i]].op != NYIR_STORE_LOCAL)
      moved[n++] = f->data[true_arm->insts[i]];
  nyr_inst_t old_branch = f->data[branch];
  nyr_inst_t old_phis[8];
  for (size_t i = 0; i < phi_count; ++i)
    old_phis[i] = f->data[phis[i].phi_index];
  int condition = old_branch.a;
  int zero = -1;
  if (normalize_condition) {
    zero = f->next_value++;
    condition = f->next_value++;
  }
  int selected_stores[8];
  for (size_t i = 0; i < store_pair_count; ++i)
    selected_stores[i] = f->next_value++;
  int selected_phis[8];
  for (size_t i = 0; i < phi_count; ++i)
    selected_phis[i] = multi_pred_join ? f->next_value++ : old_phis[i].dst;
  bool in_place = !multi_pred_join && region_end != SIZE_MAX &&
                  region_end <= f->len && region_end >= branch &&
                  region_end - branch >= inserted;
  if (in_place) {
    for (size_t i = branch; i < region_end; ++i)
      (void)nyr_erase_instruction(f, i);
    delta = 0;
  } else {
    if (!nir_ensure_inst_space(f, delta))
      return false;
    memmove(&f->data[branch + inserted], &f->data[branch + 1],
            (f->len - branch - 1) * sizeof(*f->data));
    f->len += delta;
  }
  for (size_t i = 0; i < n; ++i)
    f->data[branch + i] = moved[i];
  size_t select_at = branch + n;
  if (normalize_condition) {
    f->data[select_at++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                        .dst = zero,
                                        .a = -1,
                                        .b = -1,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1,
                                        .imm = 0};
    f->data[select_at++] = (nyr_inst_t){.op = NYIR_CMP_I64,
                                        .dst = condition,
                                        .a = old_branch.a,
                                        .b = zero,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1,
                                        .cmp = NYIR_CMP_NE};
  }
  for (size_t i = 0; i < store_pair_count; ++i) {
    f->data[select_at++] = (nyr_inst_t){.op = NYIR_SELECT_I64,
                                        .dst = selected_stores[i],
                                        .a = condition,
                                        .b = store_pairs[i].true_value,
                                        .c = store_pairs[i].false_value,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1,
                                        .scalar_class = NYIR_SCALAR_I64_RAW};
    f->data[select_at++] = (nyr_inst_t){.op = NYIR_STORE_LOCAL,
                                        .dst = -1,
                                        .a = selected_stores[i],
                                        .b = -1,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1,
                                        .imm = store_pairs[i].slot,
                                        .scalar_class = NYIR_SCALAR_I64_RAW};
  }
  for (size_t i = 0; i < phi_count; ++i) {
    /*
     * The SELECT replaces the PHI result (for a 2-predecessor join) or feeds
     * the remaining multi-predecessor PHI from `header_label`. The incoming-
     * edge allocation remains owned by the old PHI and must not be copied to
     * the scalar instruction.
     */
    nyr_inst_t select = old_phis[i];
    select.op = NYIR_SELECT_I64;
    select.dst = selected_phis[i];
    select.scalar_class = NYIR_SCALAR_I64_RAW;
    select.a = condition;
    select.b = phis[i].true_value;
    select.c = phis[i].false_value;
    select.d = select.e = select.f = -1;
    select.imm = 0;
    select.phi_incoming = NULL;
    select.phi_incoming_len = 0;
    select.extra_args = NULL;
    select.extra_args_len = 0;
    select.arg_sizes = NULL;
    select.symbol = NULL;
    f->data[select_at++] = select;
  }
  f->data[select_at] = (nyr_inst_t){.op = NYIR_BR,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = join_label,
                                    .debug = old_branch.debug};
  if (!in_place) {
    if (trailing_br != SIZE_MAX)
      (void)nyr_erase_instruction(f, trailing_br + delta);
    for (size_t i = 0; i < false_arm->count; ++i) {
      size_t idx = false_arm->insts[i];
      (void)nyr_erase_instruction(f, idx > branch ? idx + delta : idx);
    }
    for (size_t i = 0; i < true_arm->count; ++i) {
      size_t idx = true_arm->insts[i];
      (void)nyr_erase_instruction(f, idx > branch ? idx + delta : idx);
    }
    if (false_arm->branch != SIZE_MAX) {
      size_t idx = false_arm->branch;
      (void)nyr_erase_instruction(f, idx > branch ? idx + delta : idx);
    }
    if (true_arm->branch != SIZE_MAX) {
      size_t idx = true_arm->branch;
      (void)nyr_erase_instruction(f, idx > branch ? idx + delta : idx);
    }
  }
  for (size_t i = 0; i < phi_count; ++i) {
    size_t pidx = phis[i].phi_index > branch ? phis[i].phi_index + delta
                                             : phis[i].phi_index;
    if (!multi_pred_join) {
      (void)nyr_erase_instruction(f, pidx);
    } else {
      nyr_inst_t *phi = &f->data[pidx];
      size_t out_k = 0;
      for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
        int64_t lbl = phi->phi_incoming[k].predecessor_label;
        if (lbl == true_arm->label)
          continue;
        if (lbl == false_arm->label) {
          phi->phi_incoming[out_k++] = (nyr_phi_incoming_t){
              .predecessor_label = header_label, .value = selected_phis[i]};
        } else {
          phi->phi_incoming[out_k++] = phi->phi_incoming[k];
        }
      }
      phi->phi_incoming_len = out_k;
    }
  }
  if (!in_place) {
    if (false_arm->label != header_label)
      ifc_erase_dead_arm_label(f, false_arm->label);
    if (true_arm->label != header_label)
      ifc_erase_dead_arm_label(f, true_arm->label);
  }
  if (refresh)
    nyr_refresh_metadata(f);
  return true;
}

static bool ifc_block_has_phi(const nyr_func_t *f, const nyr_cfg_t *cfg,
                              size_t block) {
  if (!f || !cfg || block >= cfg->block_count)
    return true;
  for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i)
    if (f->data[i].op == NYIR_PHI)
      return true;
  return false;
}

/*
 * A diamond whose arms assign the same mutable local has no join PHI: lowering
 * stores the slot on both arms. Speculate the same whitelisted arm operations
 * as the PHI form, then select the stored value and keep one store.
 */
static bool ifc_rewrite_store_only(nyr_func_t *f, size_t branch,
                                   size_t trailing_br,
                                   const ifc_arm_t *false_arm,
                                   const ifc_arm_t *true_arm,
                                   const ifc_store_pair_t *store_pairs,
                                   size_t store_pair_count, int64_t join_label,
                                   bool normalize_condition, bool refresh,
                                   size_t region_end) {
  if (!f || !false_arm || !true_arm || !store_pair_count)
    return false;
  size_t moved_count = 0;
  for (size_t i = 0; i < false_arm->count; ++i)
    moved_count += f->data[false_arm->insts[i]].op != NYIR_STORE_LOCAL;
  for (size_t i = 0; i < true_arm->count; ++i)
    moved_count += f->data[true_arm->insts[i]].op != NYIR_STORE_LOCAL;
  if (moved_count > 32)
    return false;
  size_t inserted =
      moved_count + 2 * store_pair_count + 1 + (normalize_condition ? 2 : 0);
  size_t delta = inserted - 1;
  nyr_inst_t moved[32];
  size_t n = 0;
  for (size_t i = 0; i < false_arm->count; ++i)
    if (f->data[false_arm->insts[i]].op != NYIR_STORE_LOCAL)
      moved[n++] = f->data[false_arm->insts[i]];
  for (size_t i = 0; i < true_arm->count; ++i)
    if (f->data[true_arm->insts[i]].op != NYIR_STORE_LOCAL)
      moved[n++] = f->data[true_arm->insts[i]];
  nyr_inst_t old_branch = f->data[branch];
  int condition = old_branch.a;
  int zero = -1;
  if (normalize_condition) {
    zero = f->next_value++;
    condition = f->next_value++;
  }
  int selected_stores[8];
  for (size_t i = 0; i < store_pair_count; ++i)
    selected_stores[i] = f->next_value++;
  bool in_place = region_end != SIZE_MAX && region_end <= f->len &&
                  region_end >= branch && region_end - branch >= inserted;
  if (in_place) {
    /*
     * Exclusive adjacent arms have no other entry and no join PHI. Their
     * vacated instruction slots hold the straight-line replacement.
     */
    for (size_t i = branch; i < region_end; ++i)
      (void)nyr_erase_instruction(f, i);
  } else {
    if (!nir_ensure_inst_space(f, delta))
      return false;
    memmove(&f->data[branch + inserted], &f->data[branch + 1],
            (f->len - branch - 1) * sizeof(*f->data));
    f->len += delta;
  }
  for (size_t i = 0; i < n; ++i)
    f->data[branch + i] = moved[i];
  size_t at = branch + n;
  if (normalize_condition) {
    f->data[at++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                 .dst = zero,
                                 .a = -1,
                                 .b = -1,
                                 .c = -1,
                                 .d = -1,
                                 .e = -1,
                                 .f = -1,
                                 .imm = 0};
    f->data[at++] = (nyr_inst_t){.op = NYIR_CMP_I64,
                                 .dst = condition,
                                 .a = old_branch.a,
                                 .b = zero,
                                 .c = -1,
                                 .d = -1,
                                 .e = -1,
                                 .f = -1,
                                 .cmp = NYIR_CMP_NE};
  }
  for (size_t i = 0; i < store_pair_count; ++i) {
    f->data[at++] = (nyr_inst_t){.op = NYIR_SELECT_I64,
                                 .dst = selected_stores[i],
                                 .a = condition,
                                 .b = store_pairs[i].true_value,
                                 .c = store_pairs[i].false_value,
                                 .d = -1,
                                 .e = -1,
                                 .f = -1,
                                 .scalar_class = NYIR_SCALAR_I64_RAW};
    f->data[at++] = (nyr_inst_t){.op = NYIR_STORE_LOCAL,
                                 .dst = -1,
                                 .a = selected_stores[i],
                                 .b = -1,
                                 .c = -1,
                                 .d = -1,
                                 .e = -1,
                                 .f = -1,
                                 .imm = store_pairs[i].slot,
                                 .scalar_class = NYIR_SCALAR_I64_RAW};
  }
  f->data[at] = (nyr_inst_t){.op = NYIR_BR,
                             .dst = -1,
                             .a = -1,
                             .b = -1,
                             .c = -1,
                             .d = -1,
                             .e = -1,
                             .f = -1,
                             .imm = join_label,
                             .debug = old_branch.debug};
  if (!in_place) {
    if (trailing_br != SIZE_MAX)
      (void)nyr_erase_instruction(f, trailing_br + delta);
    for (size_t i = 0; i < false_arm->count; ++i) {
      size_t idx = false_arm->insts[i];
      (void)nyr_erase_instruction(f, idx > branch ? idx + delta : idx);
    }
    for (size_t i = 0; i < true_arm->count; ++i) {
      size_t idx = true_arm->insts[i];
      (void)nyr_erase_instruction(f, idx > branch ? idx + delta : idx);
    }
    if (false_arm->branch != SIZE_MAX) {
      size_t idx = false_arm->branch;
      (void)nyr_erase_instruction(f, idx > branch ? idx + delta : idx);
    }
    if (true_arm->branch != SIZE_MAX) {
      size_t idx = true_arm->branch;
      (void)nyr_erase_instruction(f, idx > branch ? idx + delta : idx);
    }
  }
  if (refresh)
    nyr_refresh_metadata(f);
  return true;
}

/*
 * Raw-i64 provenance of an unclassified value: its definition is raw, or it
 * is a copy/PHI (a running max carried by the loop header PHI) whose every
 * source is raw. A cycle back to the PHI being converted is consistent.
 */
static bool ifc_value_raw_visited(const nyr_func_t *f, const int *defs, int v,
                                  int root, int *visited, unsigned depth) {
  /*
   * Only a cycle reached through another PHI may close on the root or an
   * enclosing loop PHI; an arm value that is the join PHI itself would make
   * the SELECT read its own result.
   */
  if (v == root)
    return depth > 0;
  for (unsigned k = 0; k < depth; ++k)
    if (visited[k] == v)
      return true;
  if (!f || !defs || v < 0 || v >= f->next_value || defs[v] < 0 || depth >= 64)
    return false;
  const nyr_inst_t *def = &f->data[(size_t)defs[v]];
  if (def->scalar_class == NYIR_SCALAR_I64_RAW)
    return true;
  if (def->scalar_class != NYIR_SCALAR_UNKNOWN ||
      ifc_no_phi_raw())
    return false;
  /*
   * An unclassified i64 immediate is a raw integer constant.
   */
  if (def->op == NYIR_CONST_I64 && !ifc_no_phi_raw())
    return true;
  visited[depth] = v;
  if (def->op == NYIR_COPY)
    return ifc_value_raw_visited(f, defs, def->a, root, visited, depth + 1);
  if (def->op == NYIR_SELECT_I64)
    return ifc_value_raw_visited(f, defs, def->b, root, visited, depth + 1) &&
           ifc_value_raw_visited(f, defs, def->c, root, visited, depth + 1);
  if (def->op != NYIR_PHI || !def->phi_incoming || !def->phi_incoming_len)
    return false;
  for (size_t k = 0; k < def->phi_incoming_len; ++k) {
    int in = def->phi_incoming[k].value;
    if (in != v &&
        !ifc_value_raw_visited(f, defs, in, root, visited, depth + 1))
      return false;
  }
  return true;
}

static bool ifc_value_raw(const nyr_func_t *f, const int *defs, int v, int root,
                          unsigned depth) {
  int visited[64];
  (void)depth;
  return ifc_value_raw_visited(f, defs, v, root, visited, 0);
}

static bool ifc_block_has_phi(const nyr_func_t *f, const nyr_cfg_t *cfg,
                              size_t block);

static size_t ifc_resolve_empty_bridges_pred(const nyr_func_t *f,
                                             const nyr_cfg_t *cfg,
                                             size_t prev_block, size_t block,
                                             size_t *out_pred) {
  size_t pred = prev_block;
  for (size_t hops = 0;
       f && cfg && block < cfg->block_count && hops < cfg->block_count;
       ++hops) {
    if (cfg->succ_offsets[block + 1] - cfg->succ_offsets[block] != 1)
      break;
    size_t branch = SIZE_MAX;
    bool empty = true;
    for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
      nyr_op_t op = f->data[i].op;
      if (op == NYIR_LABEL || op == NYIR_NOP)
        continue;
      if (op == NYIR_BR && branch == SIZE_MAX)
        branch = i;
      else
        empty = false;
    }
    if (!empty || branch == SIZE_MAX)
      break;
    size_t succ = cfg->succ_blocks[cfg->succ_offsets[block]];
    if (succ == block)
      break;
    pred = block;
    block = succ;
  }
  if (out_pred)
    *out_pred = pred;
  return block;
}

static bool ifc_phi_edges_agree(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                size_t join, size_t pred_a, size_t pred_b) {
  if (!ifc_block_has_phi(f, cfg, join))
    return true;
  if (pred_a == pred_b)
    return true;
  if (pred_a >= cfg->block_count || pred_b >= cfg->block_count)
    return false;
  int64_t lbl_a = cfg->block_label[pred_a];
  int64_t lbl_b = cfg->block_label[pred_b];
  if (lbl_a < 0 || lbl_b < 0)
    return false;
  for (size_t i = cfg->block_start[join]; i < cfg->block_end[join]; ++i) {
    const nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    if (!phi->phi_incoming)
      return false;
    int val_a = -1, val_b = -1;
    bool seen_a = false, seen_b = false;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      if (phi->phi_incoming[k].predecessor_label == lbl_a) {
        val_a = phi->phi_incoming[k].value;
        seen_a = true;
      }
      if (phi->phi_incoming[k].predecessor_label == lbl_b) {
        val_b = phi->phi_incoming[k].value;
        seen_b = true;
      }
    }
    if (!seen_a || !seen_b || val_a != val_b)
      return false;
  }
  return true;
}

/*
 * Flatten short-circuit boolean conjunctions (`if (c1 && c2)`) and
 * disjunctions (`if (c1 || c2)`) whose second test block B2 has header as its
 * sole predecessor, contains only pure non-trapping ops, and shares its
 * bypassed target `common` (PHI-free) with header. Moving B2's pure test into
 * header and combining with AND/OR eliminates the multi-predecessor bypass
 * edge so the next iteration of nyr_if_convert can convert the resulting
 * single-condition diamond.
 */
static bool ifc_try_flatten_short_circuit(nyr_func_t *f, const nyr_cfg_t *cfg,
                                          const int *defs, size_t header,
                                          size_t branch, size_t true_entry,
                                          size_t false_entry) {
  if (!f || !cfg || !defs || header >= cfg->block_count ||
      true_entry >= cfg->block_count || false_entry >= cfg->block_count)
    return false;
  const nyr_inst_t *hbr = &f->data[branch];
  if (hbr->op != NYIR_BR_IF || !ifc_boolean_condition(f, defs, hbr->a, 0))
    return false;
  int c1 = hbr->a;
  /*
   * Check header has no instructions after branch other than optional BR.
   */
  size_t h_end = cfg->block_end[header];
  while (h_end > cfg->block_start[header] && f->data[h_end - 1].op == NYIR_NOP)
    --h_end;
  size_t h_trail_br = SIZE_MAX;
  if (branch + 1 < h_end) {
    size_t nx = branch + 1;
    while (nx < h_end && f->data[nx].op == NYIR_NOP)
      ++nx;
    if (nx == h_end - 1 && f->data[nx].op == NYIR_BR)
      h_trail_br = nx;
    else if (nx < h_end)
      return false;
  }

  for (int is_or = 0; is_or < 2; ++is_or) {
    size_t b2 = is_or ? false_entry : true_entry;
    size_t common = is_or ? true_entry : false_entry;
    if (b2 == header || b2 == common || b2 >= cfg->block_count ||
        common >= cfg->block_count)
      continue;
    if (!ifc_single_predecessor(cfg, b2, header))
      continue;
    if (cfg->succ_offsets[b2 + 1] - cfg->succ_offsets[b2] != 2)
      continue;
    if (ifc_block_has_phi(f, cfg, b2))
      continue;
    int64_t b2_label = cfg->block_label[b2];
    if (b2_label < 0 && ifc_block_has_phi(f, cfg, common))
      continue;
    /*
     * Parse b2: LABEL, <= 8 pure non-local ops, BR_IF c2 -> t2, optional BR.
     */
    size_t b2_start = cfg->block_start[b2];
    size_t b2_end = cfg->block_end[b2];
    while (b2_end > b2_start && f->data[b2_end - 1].op == NYIR_NOP)
      --b2_end;
    size_t b2_br_if = SIZE_MAX;
    size_t b2_trail_br = SIZE_MAX;
    size_t pure_idx[8];
    size_t pure_count = 0;
    bool ok = true;
    for (size_t pc = b2_start; pc < b2_end; ++pc) {
      const nyr_inst_t *in = &f->data[pc];
      if (in->op == NYIR_NOP || (pc == b2_start && in->op == NYIR_LABEL))
        continue;
      if (in->op == NYIR_BR_IF && b2_br_if == SIZE_MAX) {
        b2_br_if = pc;
        continue;
      }
      if (b2_br_if != SIZE_MAX) {
        if (in->op == NYIR_BR && b2_trail_br == SIZE_MAX && pc + 1 == b2_end) {
          b2_trail_br = pc;
          continue;
        }
        ok = false;
        break;
      }
      if (in->op == NYIR_LOAD_LOCAL || in->op == NYIR_STORE_LOCAL ||
          !ifc_safe_arm_op(in) || pure_count >= 8) {
        ok = false;
        break;
      }
      pure_idx[pure_count++] = pc;
    }
    if (!ok || b2_br_if == SIZE_MAX)
      continue;
    int c2 = f->data[b2_br_if].a;
    if (!ifc_boolean_condition(f, defs, c2, 0))
      continue;
    size_t t2 = nyr_cfg_label_block(cfg, f->data[b2_br_if].imm);
    size_t f2 = SIZE_MAX;
    for (size_t e = cfg->succ_offsets[b2]; e < cfg->succ_offsets[b2 + 1]; ++e) {
      size_t succ = cfg->succ_blocks[e];
      if (succ != t2)
        f2 = succ;
    }
    if (t2 >= cfg->block_count || f2 >= cfg->block_count || t2 == f2)
      continue;
    /*
     * Resolve empty jump-only bridges (e.g. unlabeled `BR L49` after BR_IF).
     */
    size_t common_pred = header, f2_pred = b2, t2_pred = b2;
    size_t r_common =
        ifc_resolve_empty_bridges_pred(f, cfg, header, common, &common_pred);
    size_t r_f2 = ifc_resolve_empty_bridges_pred(f, cfg, b2, f2, &f2_pred);
    size_t r_t2 = ifc_resolve_empty_bridges_pred(f, cfg, b2, t2, &t2_pred);
    /*
     * Check shared target matches AND, OR, or inverted-c1 AND (!c1 && c2).
     */
    bool inv_and = false;
    if (!is_or && r_f2 != r_common)
      continue;
    if (is_or && r_t2 != r_common) {
      if (r_f2 == r_common)
        inv_and = true;
      else
        continue;
    }
    /*
     * Deleting b2 funnels the bypassed path (`c1 && !c2` for AND, `!c1 && c2`
     * for OR, `!c1 && !c2` for inverted-c1 AND) through `common -> r_common`.
     * Allow PHIs on `r_common` ONLY when `common`'s edge and b2's bypassed
     * edge supply identical values to every PHI on `r_common` (e.g. `if a { if
     * b { hits += 1 } }` where both miss paths carry `hits`, while rejecting
     * distinct values like `spectral` or `statemate`). When `common` IS
     * `r_common` and has PHIs, also allow direct `b2 -> r_common` edges by
     * removing `b2_label` from `r_common`'s PHIs.
     */
    size_t b2_common_pred = (is_or && !inv_and) ? t2_pred : f2_pred;
    if (ifc_block_has_phi(f, cfg, common) ||
        !ifc_phi_edges_agree(f, cfg, r_common, common_pred, b2_common_pred))
      continue;
    /*
     * Ensure no PHI anywhere references b2_label.
     */
    if (b2_label >= 0) {
      bool phi_ref = false;
      for (size_t k = 0; k < f->len && !phi_ref; ++k) {
        const nyr_inst_t *ki = &f->data[k];
        if (ki->op != NYIR_PHI || !ki->phi_incoming)
          continue;
        for (size_t pi = 0; pi < ki->phi_incoming_len; ++pi)
          if (ki->phi_incoming[pi].predecessor_label == b2_label)
            phi_ref = true;
      }
      if (phi_ref)
        continue;
    }
    size_t new_true = (is_or && !inv_and) ? common : t2;
    size_t new_false = (is_or && !inv_and) ? f2 : common;
    if (b2_label < 0 && (ifc_block_has_phi(f, cfg, new_true) ||
                         ifc_block_has_phi(f, cfg, new_false)))
      continue;
    int64_t new_true_label = cfg->block_label[new_true];
    int64_t new_false_label = cfg->block_label[new_false];
    if (new_true_label < 0 || (is_or && new_false_label < 0))
      continue;
    /*
     * For AND: header's fallthrough edge already goes to `common` (whose
     * bridge resolves to r_common), so we leave header's fallthrough intact
     * and only update header's BR_IF condition & target!
     * For OR / inv_and: header fell through to b2 (which we are deleting), so
     * we emit an explicit BR new_false_label right after header's BR_IF.
     */
    bool need_trail_br = is_or && (h_trail_br == SIZE_MAX);
    size_t pre_extra = pure_count + (inv_and ? 3u : 1u);
    size_t extra = pre_extra + (need_trail_br ? 1u : 0u);
    nyr_inst_t moved[8];
    for (size_t k = 0; k < pure_count; ++k)
      moved[k] = f->data[pure_idx[k]];
    if (!nir_ensure_inst_space(f, extra))
      return false;
    /*
     * Discard b2 instructions BEFORE shifting indices!
     */
    for (size_t pc = b2_start; pc < b2_end; ++pc)
      nyr_inst_discard(&f->data[pc]);
    /*
     * Insert pure_count + combine instructions right before `branch`.
     */
    memmove(&f->data[branch + pre_extra], &f->data[branch],
            (f->len - branch) * sizeof(*f->data));
    f->len += pre_extra;
    for (size_t k = 0; k < pure_count; ++k)
      f->data[branch + k] = moved[k];
    size_t ins = branch + pure_count;
    int lhs_c = c1;
    if (inv_and) {
      int one_v = f->next_value++;
      int not_v = f->next_value++;
      f->data[ins] = (nyr_inst_t){
          .op = NYIR_CONST_I64,
          .dst = one_v,
          .a = -1,
          .b = -1,
          .c = -1,
          .d = -1,
          .e = -1,
          .f = -1,
          .imm = 1,
          .scalar_class = NYIR_SCALAR_I64_RAW,
      };
      f->data[ins].effects = nyr_inst_effects(&f->data[ins]);
      ++ins;
      f->data[ins] = (nyr_inst_t){
          .op = NYIR_XOR_I64,
          .dst = not_v,
          .a = c1,
          .b = one_v,
          .c = -1,
          .d = -1,
          .e = -1,
          .f = -1,
          .scalar_class = NYIR_SCALAR_I64_RAW,
      };
      f->data[ins].effects = nyr_inst_effects(&f->data[ins]);
      ++ins;
      lhs_c = not_v;
    }
    int comb = f->next_value++;
    f->data[ins] = (nyr_inst_t){
        .op = (is_or && !inv_and) ? NYIR_OR_I64 : NYIR_AND_I64,
        .dst = comb,
        .a = lhs_c,
        .b = c2,
        .c = -1,
        .d = -1,
        .e = -1,
        .f = -1,
        .scalar_class = NYIR_SCALAR_I64_RAW,
    };
    f->data[ins].effects = nyr_inst_effects(&f->data[ins]);
    size_t new_br_if = branch + pre_extra;
    f->data[new_br_if].a = comb;
    f->data[new_br_if].imm = new_true_label;
    if (is_or && h_trail_br != SIZE_MAX) {
      f->data[h_trail_br + pre_extra].imm = new_false_label;
    } else if (need_trail_br) {
      size_t ins_at = new_br_if + 1;
      memmove(&f->data[ins_at + 1], &f->data[ins_at],
              (f->len - ins_at) * sizeof(*f->data));
      f->len += 1;
      f->data[ins_at] = (nyr_inst_t){
          .op = NYIR_BR,
          .dst = -1,
          .a = -1,
          .b = -1,
          .c = -1,
          .d = -1,
          .e = -1,
          .f = -1,
          .imm = new_false_label,
      };
      f->data[ins_at].effects = nyr_inst_effects(&f->data[ins_at]);
    }
    nyr_refresh_metadata(f);
    return true;
  }
  return false;
}

static bool ifc_eval_flag_cmp(nyr_cmp_t op, int64_t a, int64_t b) {
  switch (op) {
  case NYIR_CMP_EQ:
    return a == b;
  case NYIR_CMP_NE:
    return a != b;
  case NYIR_CMP_LT:
    return a < b;
  case NYIR_CMP_LE:
    return a <= b;
  case NYIR_CMP_GT:
    return a > b;
  case NYIR_CMP_GE:
    return a >= b;
  default:
    return false;
  }
}

/*
 * Avoid if-converting a diamond whose join PHI directly supplies a loop
 * header's exit-flag PHI with one constant loop-terminating value and one
 * continuing value (e.g. `while go == 1 { if ... { ... } else { go = 0 } }`).
 */
static bool ifc_and_leaf_sets_exit_flag(const nyr_func_t *f,
                                        const nyr_cfg_t *cfg, const int *defs,
                                        size_t header, int64_t prev_lbl,
                                        int cond_v, const ifc_phi_pair_t *phis,
                                        const int *tracked_vals,
                                        size_t phi_count, unsigned depth) {
  if (depth > 8 || cond_v < 0 || cond_v >= f->next_value || defs[cond_v] < 0)
    return false;
  const nyr_inst_t *cinst = &f->data[(size_t)defs[cond_v]];
  if (cinst->op == NYIR_COPY)
    return ifc_and_leaf_sets_exit_flag(f, cfg, defs, header, prev_lbl, cinst->a,
                                       phis, tracked_vals, phi_count,
                                       depth + 1);
  if (cinst->op == NYIR_AND_I64)
    return ifc_and_leaf_sets_exit_flag(f, cfg, defs, header, prev_lbl, cinst->a,
                                       phis, tracked_vals, phi_count,
                                       depth + 1) ||
           ifc_and_leaf_sets_exit_flag(f, cfg, defs, header, prev_lbl, cinst->b,
                                       phis, tracked_vals, phi_count,
                                       depth + 1);
  int flag_v = cond_v;
  bool has_cmp = false;
  bool phi_on_right = false;
  nyr_cmp_t cmp_op = NYIR_CMP_NE;
  int64_t cmp_rhs = 0;
  if (cinst->op == NYIR_CMP_I64 && cinst->a >= 0 && cinst->a < f->next_value &&
      cinst->b >= 0 && cinst->b < f->next_value) {
    int ca = cinst->a, cb = cinst->b;
    for (unsigned d = 0;
         d < 8 && ca >= 0 && ca < f->next_value && defs[ca] >= 0 &&
         f->data[(size_t)defs[ca]].op == NYIR_COPY;
         ++d)
      ca = f->data[(size_t)defs[ca]].a;
    for (unsigned d = 0;
         d < 8 && cb >= 0 && cb < f->next_value && defs[cb] >= 0 &&
         f->data[(size_t)defs[cb]].op == NYIR_COPY;
         ++d)
      cb = f->data[(size_t)defs[cb]].a;
    if (cinst->cmp == NYIR_CMP_NE && cb >= 0 && cb < f->next_value &&
        defs[cb] >= 0 && f->data[(size_t)defs[cb]].op == NYIR_CONST_I64 &&
        f->data[(size_t)defs[cb]].imm == 0 && ca >= 0 && ca < f->next_value &&
        defs[ca] >= 0 &&
        (f->data[(size_t)defs[ca]].op == NYIR_CMP_I64 ||
         f->data[(size_t)defs[ca]].op == NYIR_AND_I64))
      return ifc_and_leaf_sets_exit_flag(f, cfg, defs, header, prev_lbl, ca,
                                         phis, tracked_vals, phi_count,
                                         depth + 1);
    if (cinst->cmp == NYIR_CMP_NE && ca >= 0 && ca < f->next_value &&
        defs[ca] >= 0 && f->data[(size_t)defs[ca]].op == NYIR_CONST_I64 &&
        f->data[(size_t)defs[ca]].imm == 0 && cb >= 0 && cb < f->next_value &&
        defs[cb] >= 0 &&
        (f->data[(size_t)defs[cb]].op == NYIR_CMP_I64 ||
         f->data[(size_t)defs[cb]].op == NYIR_AND_I64))
      return ifc_and_leaf_sets_exit_flag(f, cfg, defs, header, prev_lbl, cb,
                                         phis, tracked_vals, phi_count,
                                         depth + 1);
    if (cb >= 0 && cb < f->next_value && defs[cb] >= 0 &&
        f->data[(size_t)defs[cb]].op == NYIR_CONST_I64) {
      flag_v = ca;
      cmp_op = cinst->cmp;
      cmp_rhs = f->data[(size_t)defs[cb]].imm;
      has_cmp = true;
    } else if (ca >= 0 && ca < f->next_value && defs[ca] >= 0 &&
               f->data[(size_t)defs[ca]].op == NYIR_CONST_I64) {
      flag_v = cb;
      cmp_op = cinst->cmp;
      cmp_rhs = f->data[(size_t)defs[ca]].imm;
      has_cmp = true;
      phi_on_right = true;
    }
  }
  for (unsigned d = 0;
       d < 8 && flag_v >= 0 && flag_v < f->next_value && defs[flag_v] >= 0 &&
       f->data[(size_t)defs[flag_v]].op == NYIR_COPY;
       ++d)
    flag_v = f->data[(size_t)defs[flag_v]].a;
  if (flag_v < 0 || flag_v >= f->next_value || defs[flag_v] < 0)
    return false;
  const nyr_inst_t *hphi = &f->data[(size_t)defs[flag_v]];
  if (hphi->op != NYIR_PHI || cfg->inst_block[(size_t)defs[flag_v]] != header)
    return false;
  int incoming_v = -1;
  for (size_t k = 0; k < hphi->phi_incoming_len; ++k) {
    if (hphi->phi_incoming[k].predecessor_label == prev_lbl) {
      incoming_v = hphi->phi_incoming[k].value;
      break;
    }
  }
  if (incoming_v < 0)
    return false;
  int incoming_base = incoming_v;
  int64_t incoming_delta = 0;
  if (incoming_v < f->next_value && defs[incoming_v] >= 0) {
    const nyr_inst_t *inc = &f->data[(size_t)defs[incoming_v]];
    if (inc->op == NYIR_ADD_I64 && inc->a >= 0 && inc->a < f->next_value &&
        inc->b >= 0 && inc->b < f->next_value) {
      if (defs[inc->b] >= 0 &&
          f->data[(size_t)defs[inc->b]].op == NYIR_CONST_I64) {
        incoming_base = inc->a;
        incoming_delta = f->data[(size_t)defs[inc->b]].imm;
      } else if (defs[inc->a] >= 0 &&
                 f->data[(size_t)defs[inc->a]].op == NYIR_CONST_I64) {
        incoming_base = inc->b;
        incoming_delta = f->data[(size_t)defs[inc->a]].imm;
      }
    } else if (inc->op == NYIR_SUB_I64 && inc->a >= 0 &&
               inc->a < f->next_value && inc->b >= 0 &&
               inc->b < f->next_value && defs[inc->b] >= 0 &&
               f->data[(size_t)defs[inc->b]].op == NYIR_CONST_I64) {
      incoming_base = inc->a;
      incoming_delta = -(int64_t)(uint64_t)f->data[(size_t)defs[inc->b]].imm;
    }
  }
  for (size_t i = 0; i < phi_count; ++i) {
    int64_t delta = 0;
    if (tracked_vals[i] == incoming_v)
      delta = 0;
    else if (tracked_vals[i] == incoming_base)
      delta = incoming_delta;
    else
      continue;
    int vals[2] = {phis[i].false_value, phis[i].true_value};
    bool has_const_exit = false, has_non_exit = false;
    for (int side = 0; side < 2; ++side) {
      int v = vals[side];
      if (v >= 0 && v < f->next_value && defs[v] >= 0 &&
          f->data[(size_t)defs[v]].op == NYIR_CONST_I64) {
        int64_t c = (int64_t)((uint64_t)f->data[(size_t)defs[v]].imm +
                              (uint64_t)delta);
        bool taken = has_cmp
                         ? (phi_on_right ? ifc_eval_flag_cmp(cmp_op, cmp_rhs, c)
                                         : ifc_eval_flag_cmp(cmp_op, c, cmp_rhs))
                         : (c != 0);
        if (!taken)
          has_const_exit = true;
        else
          has_non_exit = true;
      } else {
        has_non_exit = true;
      }
    }
    if (has_const_exit && has_non_exit)
      return true;
  }
  return false;
}

static bool ifc_store_pairs_set_loop_exit_flag(
    const nyr_func_t *f, const nyr_cfg_t *cfg, const int *defs, size_t join,
    const ifc_store_pair_t *store_pairs, size_t store_pair_count) {
  if (!f || !cfg || !defs || !store_pairs || store_pair_count == 0 ||
      join >= cfg->block_count)
    return false;
  size_t cur = join, header = SIZE_MAX;
  for (int hops = 0; hops < 6; ++hops) {
    size_t s0 = cfg->succ_offsets[cur], s1 = cfg->succ_offsets[cur + 1];
    if (s1 - s0 != 1)
      return false;
    size_t next = cfg->succ_blocks[s0];
    if (next <= cur) {
      header = next;
      break;
    }
    cur = next;
  }
  if (header == SIZE_MAX || header >= cfg->block_count)
    return false;
  size_t hend = cfg->block_end[header];
  while (hend > cfg->block_start[header] && f->data[hend - 1].op == NYIR_NOP)
    --hend;
  if (hend > cfg->block_start[header] && f->data[hend - 1].op == NYIR_BR) {
    size_t prev_end = hend - 1;
    while (prev_end > cfg->block_start[header] &&
           f->data[prev_end - 1].op == NYIR_NOP)
      --prev_end;
    if (prev_end > cfg->block_start[header] &&
        f->data[prev_end - 1].op == NYIR_BR_IF)
      hend = prev_end;
  }
  if (hend == cfg->block_start[header] || f->data[hend - 1].op != NYIR_BR_IF)
    return false;
  int cond_v = f->data[hend - 1].a;
  if (cond_v < 0 || cond_v >= f->next_value || defs[cond_v] < 0)
    return false;
  const nyr_inst_t *cinst = &f->data[(size_t)defs[cond_v]];
  if (cinst->op != NYIR_CMP_I64 || cinst->a < 0 || cinst->a >= f->next_value ||
      cinst->b < 0 || cinst->b >= f->next_value)
    return false;
  int lhs = cinst->a, rhs = cinst->b;
  bool on_right = false;
  int64_t cmp_rhs = 0;
  if (defs[rhs] >= 0 && f->data[(size_t)defs[rhs]].op == NYIR_CONST_I64) {
    cmp_rhs = f->data[(size_t)defs[rhs]].imm;
  } else if (defs[lhs] >= 0 &&
             f->data[(size_t)defs[lhs]].op == NYIR_CONST_I64) {
    cmp_rhs = f->data[(size_t)defs[lhs]].imm;
    lhs = rhs;
    on_right = true;
  } else {
    return false;
  }
  if (defs[lhs] < 0 || f->data[(size_t)defs[lhs]].op != NYIR_LOAD_LOCAL)
    return false;
  int64_t slot = f->data[(size_t)defs[lhs]].imm;
  int64_t delta = 0;
  for (size_t i = cfg->block_start[join]; i < cfg->block_end[join]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_STORE_LOCAL || in->imm != slot || in->a < 0 ||
        in->a >= f->next_value || defs[in->a] < 0)
      continue;
    const nyr_inst_t *upd = &f->data[(size_t)defs[in->a]];
    if (upd->op == NYIR_ADD_I64 && upd->a >= 0 && upd->a < f->next_value &&
        upd->b >= 0 && upd->b < f->next_value) {
      if (defs[upd->a] >= 0 &&
          f->data[(size_t)defs[upd->a]].op == NYIR_LOAD_LOCAL &&
          f->data[(size_t)defs[upd->a]].imm == slot && defs[upd->b] >= 0 &&
          f->data[(size_t)defs[upd->b]].op == NYIR_CONST_I64)
        delta = f->data[(size_t)defs[upd->b]].imm;
    } else if (upd->op == NYIR_SUB_I64 && upd->a >= 0 &&
               upd->a < f->next_value && upd->b >= 0 &&
               upd->b < f->next_value && defs[upd->a] >= 0 &&
               f->data[(size_t)defs[upd->a]].op == NYIR_LOAD_LOCAL &&
               f->data[(size_t)defs[upd->a]].imm == slot && defs[upd->b] >= 0 &&
               f->data[(size_t)defs[upd->b]].op == NYIR_CONST_I64) {
      delta = -(int64_t)(uint64_t)f->data[(size_t)defs[upd->b]].imm;
    }
  }
  for (size_t i = 0; i < store_pair_count; ++i) {
    if (store_pairs[i].slot != slot)
      continue;
    int vals[2] = {store_pairs[i].false_value, store_pairs[i].true_value};
    bool has_const_exit = false, has_non_exit = false;
    for (int side = 0; side < 2; ++side) {
      int v = vals[side];
      if (v >= 0 && v < f->next_value && defs[v] >= 0 &&
          f->data[(size_t)defs[v]].op == NYIR_CONST_I64) {
        int64_t c = (int64_t)((uint64_t)f->data[(size_t)defs[v]].imm +
                              (uint64_t)delta);
        bool taken = on_right ? ifc_eval_flag_cmp(cinst->cmp, cmp_rhs, c)
                              : ifc_eval_flag_cmp(cinst->cmp, c, cmp_rhs);
        if (!taken)
          has_const_exit = true;
        else
          has_non_exit = true;
      } else {
        has_non_exit = true;
      }
    }
    if (has_const_exit && has_non_exit)
      return true;
  }
  return false;
}

static bool ifc_sets_loop_exit_flag(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                    const int *defs, size_t join,
                                    const ifc_phi_pair_t *phis,
                                    size_t phi_count) {
  if (!f || !cfg || !defs || !phis || phi_count == 0 || phi_count > 8 ||
      join >= cfg->block_count)
    return false;
  int tracked[8];
  for (size_t i = 0; i < phi_count; ++i)
    tracked[i] = f->data[phis[i].phi_index].dst;
  size_t cur = join;
  size_t prev = SIZE_MAX;
  size_t header = SIZE_MAX;
  for (int hops = 0; hops < 6; ++hops) {
    size_t s0 = cfg->succ_offsets[cur], s1 = cfg->succ_offsets[cur + 1];
    if (s1 - s0 != 1)
      return false;
    size_t next = cfg->succ_blocks[s0];
    if (next <= cur) {
      prev = cur;
      header = next;
      break;
    }
    /*
     * Follow tracked PHI results across intermediate merge blocks.
     */
    int64_t cur_lbl = cfg->block_label[cur];
    if (cur_lbl >= 0) {
      for (size_t pi = cfg->block_start[next]; pi < cfg->block_end[next];
           ++pi) {
        const nyr_inst_t *nphi = &f->data[pi];
        if (nphi->op != NYIR_PHI || nphi->dst < 0)
          continue;
        for (size_t k = 0; k < nphi->phi_incoming_len; ++k) {
          if (nphi->phi_incoming[k].predecessor_label != cur_lbl)
            continue;
          for (size_t i = 0; i < phi_count; ++i) {
            if (tracked[i] == nphi->phi_incoming[k].value)
              tracked[i] = nphi->dst;
          }
        }
      }
    }
    cur = next;
  }
  if (header == SIZE_MAX || prev == SIZE_MAX || header >= cfg->block_count)
    return false;
  size_t hend = cfg->block_end[header];
  while (hend > cfg->block_start[header] && f->data[hend - 1].op == NYIR_NOP)
    --hend;
  if (hend > cfg->block_start[header] && f->data[hend - 1].op == NYIR_BR) {
    size_t prev_end = hend - 1;
    while (prev_end > cfg->block_start[header] &&
           f->data[prev_end - 1].op == NYIR_NOP)
      --prev_end;
    if (prev_end > cfg->block_start[header] &&
        f->data[prev_end - 1].op == NYIR_BR_IF)
      hend = prev_end;
  }
  if (hend == cfg->block_start[header] || f->data[hend - 1].op != NYIR_BR_IF)
    return false;
  return ifc_and_leaf_sets_exit_flag(f, cfg, defs, header, cfg->block_label[prev],
                                     f->data[hend - 1].a, phis, tracked,
                                     phi_count, 0);
}

/*
 * An `if (a) x; else if (b) y;` chain whose inner join was threaded into the
 * outer join leaves one PHI with three incoming edges, two of them the arms
 * of the inner diamond (fhourstones `evaluate`: score += 3 / -= 3 / keep).
 * The diamond matcher needs a two-predecessor join, so give the inner arms
 * their own join block (a PHI of the two arm values and a branch to the old
 * join). The inner diamond then converts to a SELECT, cfg_simplify folds the
 * block away, and the outer diamond becomes convertible on the next run.
 * Returns 1 after one split, 0 when none applies, -1 on allocation failure.
 * NYTRIX_NO_IFCONV_SPLIT_JOIN=1 disables it.
 */
static bool ifc_split_arm_ok(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             size_t arm, size_t join, size_t *header_out,
                             size_t *br_out) {
  if (cfg->succ_offsets[arm + 1] - cfg->succ_offsets[arm] != 1 ||
      cfg->succ_blocks[cfg->succ_offsets[arm]] != join ||
      cfg->pred_offsets[arm + 1] - cfg->pred_offsets[arm] != 1 ||
      cfg->block_label[arm] < 0 || !cfg->reachable[arm])
    return false;
  size_t header = cfg->pred_blocks[cfg->pred_offsets[arm]];
  /*
   * `br.if T; br F` puts the trailing BR in its own label-less block; the
   * real header is the block that falls into it.
   */
  if (header != arm && cfg->block_label[header] < 0 &&
      cfg->succ_offsets[header + 1] - cfg->succ_offsets[header] == 1 &&
      cfg->pred_offsets[header + 1] - cfg->pred_offsets[header] == 1) {
    bool only_br = true;
    for (size_t i = cfg->block_start[header];
         i < cfg->block_end[header] && only_br; ++i)
      only_br = f->data[i].op == NYIR_NOP || f->data[i].op == NYIR_BR;
    size_t up = cfg->pred_blocks[cfg->pred_offsets[header]];
    size_t uend = cfg->block_end[up];
    while (uend > cfg->block_start[up] && f->data[uend - 1].op == NYIR_NOP)
      --uend;
    if (only_br && up != header && uend > cfg->block_start[up] &&
        f->data[uend - 1].op == NYIR_BR_IF &&
        cfg->block_end[up] == cfg->block_start[header])
      header = up;
  }
  if (header == arm || header == join ||
      cfg->succ_offsets[header + 1] - cfg->succ_offsets[header] != 2)
    return false;
  size_t start = cfg->block_start[arm], end = cfg->block_end[arm];
  while (end > start && f->data[end - 1].op == NYIR_NOP)
    --end;
  if (end <= start || f->data[end - 1].op != NYIR_BR ||
      f->data[end - 1].imm != cfg->block_label[join])
    return false;
  size_t body = 0;
  for (size_t i = start; i + 1 < end; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL || in->op == NYIR_NOP)
      continue;
    if (!ifc_safe_arm_op(in) || ++body > 8)
      return false;
  }
  *header_out = header;
  *br_out = end - 1;
  return true;
}

static bool ifc_empty_bridge_block(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                   size_t b, size_t *br_out) {
  if (cfg->block_label[b] < 0 ||
      cfg->succ_offsets[b + 1] - cfg->succ_offsets[b] != 1)
    return false;
  size_t br = SIZE_MAX;
  for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
    nyr_op_t op = f->data[i].op;
    if (op == NYIR_LABEL || op == NYIR_NOP)
      continue;
    if (op != NYIR_BR || br != SIZE_MAX)
      return false;
    br = i;
  }
  if (br == SIZE_MAX)
    return false;
  *br_out = br;
  return true;
}

/*
 * `if (a && b < m) { m = b; ... }` leaves the inner test's false edge in an
 * empty bridge shared with the outer test's false edge, so the inner diamond
 * has no exclusive arm (dijkstra's argmin). Give the inner header X its own
 * bridge to the join when X's other successor is an exclusive arm T that
 * branches to the same join; the split below then isolates {T, bridge} and
 * the inner diamond converts to a SELECT. Returns 1/0/-1 like the split.
 */
static int ifc_unshare_bridge(nyr_func_t *f, const nyr_cfg_t *input) {
  const nyr_cfg_t cfg = *input;
  int result = 0;
  for (size_t e = 0; e < cfg.block_count && result == 0; ++e) {
    size_t ebr = 0;
    if (!cfg.reachable[e] || !ifc_empty_bridge_block(f, &cfg, e, &ebr) ||
        cfg.pred_offsets[e + 1] - cfg.pred_offsets[e] < 2)
      continue;
    size_t join = cfg.succ_blocks[cfg.succ_offsets[e]];
    if (join == e || cfg.block_label[join] < 0)
      continue;
    for (size_t pi = cfg.pred_offsets[e];
         pi < cfg.pred_offsets[e + 1] && result == 0; ++pi) {
      size_t x = cfg.pred_blocks[pi];
      if (x == e || cfg.succ_offsets[x + 1] - cfg.succ_offsets[x] != 2)
        continue;
      size_t t = cfg.succ_blocks[cfg.succ_offsets[x]] == e
                     ? cfg.succ_blocks[cfg.succ_offsets[x] + 1]
                     : cfg.succ_blocks[cfg.succ_offsets[x]];
      size_t hp = 0, tbr = 0;
      if (t == e || !ifc_split_arm_ok(f, &cfg, t, join, &hp, &tbr) || hp != x)
        continue;
      /*
       * X ends in BR_IF (to T or E) and then falls through or branches.
       */
      size_t xend = cfg.block_end[x];
      while (xend > cfg.block_start[x] && f->data[xend - 1].op == NYIR_NOP)
        --xend;
      if (xend == cfg.block_start[x])
        continue;
      nyr_inst_t *last = &f->data[xend - 1];
      int64_t el = cfg.block_label[e];
      bool fallthrough = last->op == NYIR_BR_IF && last->imm != el &&
                         xend == cfg.block_end[x] && cfg.block_end[x] ==
                         cfg.block_start[e];
      bool explicit_br = (last->op == NYIR_BR && last->imm == el) ||
                         (last->op == NYIR_BR_IF && last->imm == el);
      if (!fallthrough && !explicit_br)
        continue;
      /*
       * The join PHIs must name E exactly once.
       */
      size_t first = cfg.block_start[join];
      if (f->data[first].op == NYIR_LABEL)
        ++first;
      bool ok = true;
      for (size_t i = first; i < cfg.block_end[join] && ok; ++i) {
        const nyr_inst_t *phi = &f->data[i];
        if (phi->op == NYIR_NOP)
          continue;
        if (phi->op != NYIR_PHI)
          break;
        size_t seen = 0;
        for (size_t k = 0; k < phi->phi_incoming_len; ++k)
          seen += phi->phi_incoming[k].predecessor_label == el;
        ok = seen == 1;
      }
      if (!ok)
        continue;
      int64_t fresh = nyr_fresh_label(f);
      if (fresh < 0)
        continue;
      /*
       * Grow the join PHIs first (allocation can fail).
       */
      for (size_t i = first; i < cfg.block_end[join] && ok; ++i) {
        nyr_inst_t *phi = &f->data[i];
        if (phi->op == NYIR_NOP)
          continue;
        if (phi->op != NYIR_PHI)
          break;
        nyr_phi_incoming_t *grown =
            realloc(phi->phi_incoming,
                    (phi->phi_incoming_len + 1) * sizeof(*grown));
        if (!grown) {
          ok = false;
          break;
        }
        phi->phi_incoming = grown;
        int v = -1;
        for (size_t k = 0; k < phi->phi_incoming_len; ++k)
          if (grown[k].predecessor_label == el)
            v = grown[k].value;
        grown[phi->phi_incoming_len++] = (nyr_phi_incoming_t){fresh, v};
      }
      if (!ok || !nir_ensure_inst_space(f, 3)) {
        result = -1;
        break;
      }
      nyr_inst_t label = {.op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1,
                          .c = -1, .d = -1, .e = -1, .f = -1, .imm = fresh};
      nyr_inst_t to_join = label;
      to_join.op = NYIR_BR;
      to_join.imm = cfg.block_label[join];
      size_t at;
      size_t n = 0;
      nyr_inst_t seq[3];
      if (fallthrough) {
        /*
         * X: ...; br.if T  ->  ...; br.if T; Lnew: br J (X falls into Lnew;
         * an explicit `br Lnew` would form its own block after the BR_IF).
         */
        at = xend;
        seq[n++] = label;
        seq[n++] = to_join;
      } else {
        f->data[xend - 1].imm = fresh;
        at = ebr + 1; /* after E's unconditional branch */
        seq[n++] = label;
        seq[n++] = to_join;
      }
      memmove(&f->data[at + n], &f->data[at],
              (f->len - at) * sizeof(nyr_inst_t));
      memcpy(&f->data[at], seq, n * sizeof(nyr_inst_t));
      f->len += n;
      result = 1;
    }
  }
  return result;
}

static int ifc_split_shared_join(nyr_func_t *f, const nyr_cfg_t *input) {
  const nyr_cfg_t cfg = *input;
  int result = 0;
  for (size_t join = 0; join < cfg.block_count && result == 0; ++join) {
    size_t np = cfg.pred_offsets[join + 1] - cfg.pred_offsets[join];
    if (np < 3 || cfg.block_label[join] < 0 || !cfg.reachable[join])
      continue;
    size_t first = cfg.block_start[join];
    if (first < cfg.block_end[join] && f->data[first].op == NYIR_LABEL)
      ++first;
    size_t phi_end = first, phi_count = 0;
    while (phi_end < cfg.block_end[join] &&
           (f->data[phi_end].op == NYIR_PHI || f->data[phi_end].op == NYIR_NOP))
      phi_count += f->data[phi_end++].op == NYIR_PHI;
    if (phi_count == 0)
      continue;
    for (size_t pi = cfg.pred_offsets[join];
         pi < cfg.pred_offsets[join + 1] && result == 0; ++pi) {
      size_t p = cfg.pred_blocks[pi], hp = 0, brp = 0;
      if (!ifc_split_arm_ok(f, &cfg, p, join, &hp, &brp))
        continue;
      for (size_t qi = pi + 1; qi < cfg.pred_offsets[join + 1]; ++qi) {
        size_t q = cfg.pred_blocks[qi], hq = 0, brq = 0;
        if (q == p || !ifc_split_arm_ok(f, &cfg, q, join, &hq, &brq) ||
            hq != hp)
          continue;
        int64_t lp = cfg.block_label[p], lq = cfg.block_label[q];
        /*
         * Every join PHI must name both arms exactly once.
         */
        bool phis_ok = true;
        for (size_t i = first; i < phi_end && phis_ok; ++i) {
          const nyr_inst_t *phi = &f->data[i];
          if (phi->op != NYIR_PHI)
            continue;
          size_t seen_p = 0, seen_q = 0;
          for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
            seen_p += phi->phi_incoming[k].predecessor_label == lp;
            seen_q += phi->phi_incoming[k].predecessor_label == lq;
          }
          phis_ok = seen_p == 1 && seen_q == 1 && phi->phi_incoming_len == np;
        }
        /*
         * Only PHIs whose two arm values differ need a PHI in the new
         * join; the old join takes an identical value directly.
         */
        size_t differing = 0;
        for (size_t i = first; i < phi_end && phis_ok; ++i) {
          const nyr_inst_t *phi = &f->data[i];
          if (phi->op != NYIR_PHI)
            continue;
          int vp = -1, vq = -1;
          for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
            if (phi->phi_incoming[k].predecessor_label == lp)
              vp = phi->phi_incoming[k].value;
            if (phi->phi_incoming[k].predecessor_label == lq)
              vq = phi->phi_incoming[k].value;
          }
          differing += vp != vq;
        }
        if (!phis_ok || differing == 0)
          break;
        int64_t fresh = nyr_fresh_label(f);
        size_t nphi = differing;
        if (fresh < 0 || !nir_ensure_inst_space(f, nphi + 2)) {
          result = fresh < 0 ? 0 : -1;
          break;
        }
        size_t at = (brp > brq ? brp : brq) + 1;
        nyr_inst_t *block = calloc(nphi + 2, sizeof(*block));
        if (!block) {
          result = -1;
          break;
        }
        block[0] = (nyr_inst_t){.op = NYIR_LABEL, .dst = -1, .a = -1,
                                .b = -1, .c = -1, .d = -1, .e = -1, .f = -1,
                                .imm = fresh};
        bool alloc_ok = true;
        size_t made_phis = 0;
        for (size_t i = 0; i < phi_end - first && alloc_ok; ++i) {
          nyr_inst_t *old = &f->data[first + i];
          if (old->op != NYIR_PHI)
            continue;
          int same_p = -1, same_q = -1;
          for (size_t k = 0; k < old->phi_incoming_len; ++k) {
            if (old->phi_incoming[k].predecessor_label == lp)
              same_p = old->phi_incoming[k].value;
            if (old->phi_incoming[k].predecessor_label == lq)
              same_q = old->phi_incoming[k].value;
          }
          if (same_p == same_q) {
            size_t kept = 0;
            for (size_t k = 0; k < old->phi_incoming_len; ++k) {
              nyr_phi_incoming_t in = old->phi_incoming[k];
              if (in.predecessor_label != lp && in.predecessor_label != lq)
                old->phi_incoming[kept++] = in;
            }
            old->phi_incoming[kept++] = (nyr_phi_incoming_t){fresh, same_p};
            old->phi_incoming_len = kept;
            continue;
          }
          nyr_inst_t phi = *old;
          phi.dst = f->next_value++;
          nyr_clear_derived_facts(&phi);
          phi.phi_incoming = calloc(2, sizeof(*phi.phi_incoming));
          if (!phi.phi_incoming) {
            alloc_ok = false;
            break;
          }
          phi.phi_incoming_len = 2;
          size_t kept = 0;
          int vp = -1, vq = -1;
          for (size_t k = 0; k < old->phi_incoming_len; ++k) {
            nyr_phi_incoming_t in = old->phi_incoming[k];
            if (in.predecessor_label == lp)
              vp = in.value;
            else if (in.predecessor_label == lq)
              vq = in.value;
            else
              old->phi_incoming[kept++] = in;
          }
          phi.phi_incoming[0] = (nyr_phi_incoming_t){lp, vp};
          phi.phi_incoming[1] = (nyr_phi_incoming_t){lq, vq};
          old->phi_incoming[kept++] = (nyr_phi_incoming_t){fresh, phi.dst};
          old->phi_incoming_len = kept;
          nyr_clear_derived_facts(old);
          block[1 + made_phis++] = phi;
        }
        if (!alloc_ok) {
          for (size_t i = 0; i < nphi; ++i)
            free(block[1 + i].phi_incoming);
          free(block);
          result = -1;
          break;
        }
        block[nphi + 1] = (nyr_inst_t){.op = NYIR_BR, .dst = -1, .a = -1,
                                       .b = -1, .c = -1, .d = -1, .e = -1,
                                       .f = -1, .imm = cfg.block_label[join]};
        f->data[brp].imm = fresh;
        f->data[brq].imm = fresh;
        memmove(&f->data[at + nphi + 2], &f->data[at],
                (f->len - at) * sizeof(nyr_inst_t));
        memcpy(&f->data[at], block, (nphi + 2) * sizeof(nyr_inst_t));
        f->len += nphi + 2;
        free(block);
        result = 1;
        break;
      }
    }
  }
  return result;
}

/*
 * Both discovery passes only need topology, and a failed search does not
 * mutate the IR. Share that analysis until a rewrite actually commits.
 */
static int ifc_prepare_shared_join(nyr_func_t *f, nyr_cfg_t *retained) {
  static _Atomic int disabled = -1;
  if (!nyr_ifconv_late)
    return 0;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_IFCONV_SPLIT_JOIN");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  if (disabled)
    return 0;
  nyr_cfg_t cfg = {0};
  /*
   * Conversion needs dominance immediately after the final failed split.
   * Retain that graph rather than constructing the same topology twice.
   */
  if (!nyr_cfg_build(f, &cfg)) {
    nyr_cfg_free(&cfg);
    return 0;
  }
  int result = ifc_unshare_bridge(f, &cfg);
  if (result == 0)
    result = ifc_split_shared_join(f, &cfg);
  if (result == 0)
    *retained = cfg;
  else
    nyr_cfg_free(&cfg);
  return result;
}

/*
 * Bypass an empty forwarding block E (label, NOPs, `br X`) whose only
 * predecessor P reaches it through an unconditional branch: P branches to X,
 * X's PHIs name P instead of E, and E is erased. A converted split join is
 * exactly such a block; removing it exposes the outer diamond.
 */
static int ifc_thread_forwarders(nyr_func_t *f) {
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build_topology(f, &cfg)) {
    nyr_cfg_free(&cfg);
    return 0;
  }
  int done = 0;
  for (size_t e = 0; e < cfg.block_count; ++e) {
    if (cfg.block_label[e] < 0 ||
        cfg.pred_offsets[e + 1] - cfg.pred_offsets[e] != 1 ||
        cfg.succ_offsets[e + 1] - cfg.succ_offsets[e] != 1)
      continue;
    size_t p = cfg.pred_blocks[cfg.pred_offsets[e]];
    size_t x = cfg.succ_blocks[cfg.succ_offsets[e]];
    if (p == e || x == e || cfg.block_label[p] < 0 || cfg.block_label[x] < 0)
      continue;
    size_t start = cfg.block_start[e], end = cfg.block_end[e];
    if (f->data[start].op != NYIR_LABEL)
      continue;
    size_t br = SIZE_MAX;
    bool empty = true;
    for (size_t i = start + 1; i < end && empty; ++i) {
      if (f->data[i].op == NYIR_NOP)
        continue;
      if (f->data[i].op == NYIR_BR && br == SIZE_MAX)
        br = i;
      else
        empty = false;
    }
    if (!empty || br == SIZE_MAX)
      continue;
    size_t pend = cfg.block_end[p];
    while (pend > cfg.block_start[p] && f->data[pend - 1].op == NYIR_NOP)
      --pend;
    if (pend == cfg.block_start[p] || f->data[pend - 1].op != NYIR_BR ||
        f->data[pend - 1].imm != cfg.block_label[e])
      continue;
    /*
     * P must not already reach X (a PHI would name P twice).
     */
    bool p_to_x = false;
    for (size_t k = cfg.pred_offsets[x]; k < cfg.pred_offsets[x + 1]; ++k)
      p_to_x |= cfg.pred_blocks[k] == p;
    if (p_to_x)
      continue;
    /*
     * E's label must sit after an unconditional terminator.
     */
    size_t prev = start;
    while (prev > 0 && f->data[prev - 1].op == NYIR_NOP)
      --prev;
    if (prev == 0 || (f->data[prev - 1].op != NYIR_BR &&
                      f->data[prev - 1].op != NYIR_RET))
      continue;
    f->data[pend - 1].imm = cfg.block_label[x];
    for (size_t i = cfg.block_start[x]; i < cfg.block_end[x]; ++i) {
      nyr_inst_t *phi = &f->data[i];
      if (phi->op != NYIR_PHI)
        continue;
      for (size_t k = 0; k < phi->phi_incoming_len; ++k)
        if (phi->phi_incoming[k].predecessor_label == cfg.block_label[e])
          phi->phi_incoming[k].predecessor_label = cfg.block_label[p];
    }
    (void)nyr_erase_instruction(f, br);
    (void)nyr_erase_instruction(f, start);
    done = 1;
    break;
  }
  nyr_cfg_free(&cfg);
  return done;
}

static bool ifc_convert_all(nyr_func_t *f, bool *any_change,
                            nyr_cfg_t *retained);

/*
 * Experimental memory-aware short-circuit conversion.  Unlike the ordinary
 * diamond pass this creates a write on paths that originally had no write, so
 * it is legal only for an initialized, private, non-escaping stack object.
 * Keep the recognizer intentionally small; unknown extents and pointer
 * provenance must never be treated as evidence that speculation is safe.
 */
static bool ifc_private_memory_enabled(void) {
  const char *env = getenv("NYTRIX_IFCONV_PRIVATE_MEMORY");
  return env && strcmp(env, "1") == 0;
}

/*
 * Only copies and positive literal byte displacements may derive an address.
 * The alloca's extent, not an IN_BOUNDS_ADDR hint, proves the access.
 */
static bool ifc_private_fixed_address(const nyr_func_t *f, const int *defs,
                                      int value, unsigned depth, int *root,
                                      int64_t *offset) {
  if (!f || !defs || !root || !offset || value < 0 || value >= f->next_value ||
      defs[value] < 0 || depth >= 16)
    return false;
  const nyr_inst_t *in = &f->data[(size_t)defs[value]];
  if (in->op == NYIR_ALLOCA && in->imm >= 8) {
    *root = value;
    *offset = 0;
    return true;
  }
  if (in->op == NYIR_COPY && in->flags == 0)
    return ifc_private_fixed_address(f, defs, in->a, depth + 1, root, offset);
  if (in->op != NYIR_ADD_I64 || in->flags != 0)
    return false;
  int base = -1;
  int64_t displacement = -1;
  if (nyr_const_i64(f, defs, in->b, &displacement))
    base = in->a;
  else if (nyr_const_i64(f, defs, in->a, &displacement))
    base = in->b;
  if (base < 0 || displacement < 0 ||
      !ifc_private_fixed_address(f, defs, base, depth + 1, root, offset) ||
      *offset > INT64_MAX - displacement)
    return false;
  *offset += displacement;
  return true;
}

/*
 * Prove the private address cannot be observed through a call, return, local
 * spill, pointer-valued store, PHI, or any unknown use.  Every derived pointer
 * must be a copy or constant positive offset; other users can only be plain
 * unflagged memory accesses through that address.  Rebuild this fact from
 * actual SSA users rather than trusting a possibly stale alias annotation.
 */
static bool ifc_private_pointer_users(const nyr_func_t *f, const int *defs,
                                      const nyr_use_def_t *uses, int value,
                                      bool *visited, unsigned depth) {
  if (!f || !defs || !uses || !visited || value < 0 ||
      (size_t)value >= uses->value_count || depth >= 64)
    return false;
  if (visited[value])
    return true;
  visited[value] = true;
  for (size_t u = uses->offsets[value]; u < uses->offsets[value + 1]; ++u) {
    size_t pc = uses->users[u];
    if (pc >= f->len)
      return false;
    const nyr_inst_t *in = &f->data[pc];
    if (in->flags || in->symbol || in->extra_args || in->extra_args_len ||
        in->phi_incoming || in->phi_incoming_len || in->arg_sizes)
      return false;
    if (in->op == NYIR_COPY && in->a == value && in->dst >= 0) {
      if (!ifc_private_pointer_users(f, defs, uses, in->dst, visited,
                                     depth + 1))
        return false;
    } else if (in->op == NYIR_ADD_I64 && in->dst >= 0 &&
               ((in->a == value) != (in->b == value))) {
      int64_t displacement = -1;
      int other = in->a == value ? in->b : in->a;
      if (!nyr_const_i64(f, defs, other, &displacement) || displacement < 0 ||
          !ifc_private_pointer_users(f, defs, uses, in->dst, visited,
                                     depth + 1))
        return false;
    } else if ((in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) &&
               in->a == value && in->b != value && in->c != value &&
               in->d != value && in->e != value && in->f != value &&
               in->effects == nyr_inst_effects(in)) {
      /*
       * Only direct, nonvolatile address uses may observe the allocation.
       */
    } else {
      return false;
    }
  }
  return true;
}

static bool ifc_private_root_unescaped(const nyr_func_t *f, const int *defs,
                                       int root) {
  if (!f || !defs || root < 0 || root >= f->next_value)
    return false;
  nyr_use_def_t uses = {0};
  if (!nyr_build_use_def(f, &uses))
    return false;
  bool *visited = calloc(uses.value_count, sizeof(*visited));
  bool ok =
      visited && ifc_private_pointer_users(f, defs, &uses, root, visited, 0);
  free(visited);
  nyr_use_def_free(&uses);
  return ok;
}

static bool ifc_block_insts(const nyr_func_t *f, const nyr_cfg_t *cfg,
                            size_t block, size_t *out, size_t expected) {
  if (!f || !cfg || block >= cfg->block_count)
    return false;
  size_t count = 0;
  for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
    if (f->data[i].op == NYIR_LABEL || f->data[i].op == NYIR_NOP)
      continue;
    if (count == expected)
      return false;
    out[count++] = i;
  }
  return count == expected;
}

/*
 * A `BR_IF; BR` pair spans two CFG blocks: the BR is the sole instruction
 * in a fallthrough block reached only from the BR_IF block. Verify both the
 * linear adjacency and the CFG edge before absorbing it into a select.
 */
static bool ifc_private_fallthrough_br(const nyr_func_t *f,
                                       const nyr_cfg_t *cfg, size_t conditional,
                                       size_t conditional_block,
                                       size_t fallthrough, size_t join) {
  if (!f || !cfg || conditional_block >= cfg->block_count ||
      join >= cfg->block_count || fallthrough != conditional + 1 ||
      fallthrough >= f->len || f->data[fallthrough].op != NYIR_BR ||
      f->data[fallthrough].imm != cfg->block_label[join])
    return false;
  size_t fallthrough_block = cfg->inst_block[fallthrough];
  size_t only[1];
  return fallthrough_block < cfg->block_count &&
         ifc_single_predecessor(cfg, fallthrough_block, conditional_block) &&
         ifc_block_insts(f, cfg, fallthrough_block, only, 1) &&
         only[0] == fallthrough;
}

/*
 * Exact shape:
 *    H: ... initialized_private[p] ... BR_IF c1 -> test
 *    H-fallthrough: BR -> join
 *    test: old = LOAD_I64 p; c2 = CMP_I64(old, x); BR_IF c2 -> write
 *    test-fallthrough: BR -> join
 *    write: STORE_I64 p, value; BR -> join
 *    join: (no PHIs)
 * Both branch conditions are canonical booleans. Moving old's load and the
 * write into H is safe only when the private address proof holds.
 */
static bool ifc_try_private_short_circuit(nyr_func_t *f, const nyr_cfg_t *cfg,
                                          const int *defs, size_t header,
                                          size_t branch) {
  if (!ifc_private_memory_enabled() || !f || !cfg || !defs ||
      header >= cfg->block_count || branch + 1 >= f->len ||
      f->data[branch].op != NYIR_BR_IF || f->data[branch + 1].op != NYIR_BR ||
      !ifc_boolean_condition(f, defs, f->data[branch].a, 0) ||
      cfg->inst_block[branch] != header)
    return false;

  size_t test = nyr_cfg_label_block(cfg, f->data[branch].imm);
  size_t join = nyr_cfg_label_block(cfg, f->data[branch + 1].imm);
  if (test >= cfg->block_count || join >= cfg->block_count ||
      !ifc_private_fallthrough_br(f, cfg, branch, header, branch + 1, join) ||
      !ifc_single_predecessor(cfg, test, header) ||
      ifc_block_has_phi(f, cfg, join))
    return false;

  size_t t[3];
  if (!ifc_block_insts(f, cfg, test, t, 3) || t[2] + 1 >= f->len)
    return false;
  const nyr_inst_t *load = &f->data[t[0]];
  const nyr_inst_t *cmp = &f->data[t[1]];
  const nyr_inst_t *test_br = &f->data[t[2]];
  if (load->op != NYIR_LOAD_I64 || load->flags || load->dst < 0 ||
      load->scalar_class != NYIR_SCALAR_I64_RAW ||
      load->effects != nyr_inst_effects(load) || load->symbol ||
      load->extra_args || load->phi_incoming || load->extra_args_len ||
      load->phi_incoming_len || load->arg_sizes || cmp->op != NYIR_CMP_I64 ||
      cmp->flags || cmp->dst < 0 || cmp->effects != NYIR_EFFECT_NONE ||
      !ifc_safe_arm_op(cmp) || (cmp->a != load->dst && cmp->b != load->dst) ||
      test_br->op != NYIR_BR_IF || test_br->a != cmp->dst ||
      !ifc_private_fallthrough_br(f, cfg, t[2], test, t[2] + 1, join))
    return false;

  size_t write = nyr_cfg_label_block(cfg, test_br->imm);
  size_t w[2];
  if (write >= cfg->block_count || !ifc_single_predecessor(cfg, write, test) ||
      !ifc_block_insts(f, cfg, write, w, 2))
    return false;
  const nyr_inst_t *store = &f->data[w[0]];
  if (store->op != NYIR_STORE_I64 || store->flags ||
      store->scalar_class != NYIR_SCALAR_I64_RAW ||
      store->effects != nyr_inst_effects(store) || store->symbol ||
      store->extra_args || store->phi_incoming || store->extra_args_len ||
      store->phi_incoming_len || store->arg_sizes || store->a != load->a ||
      store->c < 0 || f->data[w[1]].op != NYIR_BR ||
      f->data[w[1]].imm != cfg->block_label[join] ||
      cfg->pred_offsets[join + 1] - cfg->pred_offsets[join] != 3 ||
      !ifc_has_predecessors(cfg, join, cfg->inst_block[branch + 1],
                            cfg->inst_block[t[2] + 1], NULL) ||
      !ifc_has_predecessors(cfg, join, cfg->inst_block[branch + 1], write,
                            NULL) ||
      !(branch < t[0] && t[2] + 1 < w[0] && w[1] < cfg->block_start[join]))
    return false;

  /*
   * The predicate's other operand and stored value must exist in H already.
   */
  int other = cmp->a == load->dst ? cmp->b : cmp->a;
  if (other < 0 || other >= f->next_value || defs[other] < 0 ||
      (size_t)defs[other] >= branch || store->c >= f->next_value ||
      defs[store->c] < 0 || (size_t)defs[store->c] >= branch || load->a < 0 ||
      load->a >= f->next_value || defs[load->a] < 0 ||
      (size_t)defs[load->a] >= branch ||
      !nyr_cfg_dominates(cfg, cfg->inst_block[(size_t)defs[other]], header) ||
      !nyr_cfg_dominates(cfg, cfg->inst_block[(size_t)defs[store->c]],
                         header) ||
      !nyr_cfg_dominates(cfg, cfg->inst_block[(size_t)defs[load->a]], header))
    return false;

  const nyr_inst_t *other_def = &f->data[(size_t)defs[other]];
  const nyr_inst_t *stored_def = &f->data[(size_t)defs[store->c]];
  if ((other_def->scalar_class != NYIR_SCALAR_I64_RAW &&
       other_def->op != NYIR_CONST_I64) ||
      (stored_def->scalar_class != NYIR_SCALAR_I64_RAW &&
       stored_def->op != NYIR_CONST_I64))
    return false;

  int root = -1;
  int64_t offset = -1;
  if (!ifc_private_fixed_address(f, defs, load->a, 0, &root, &offset) ||
      offset < 0 || offset % 8 != 0 || root < 0 ||
      f->data[(size_t)defs[root]].imm - offset < 8 ||
      (size_t)defs[root] >= branch ||
      !nyr_cfg_dominates(cfg, cfg->inst_block[(size_t)defs[root]], header) ||
      !ifc_private_root_unescaped(f, defs, root))
    return false;

  /*
   * An initialized full-width store in H dominates either short-circuit
   * edge; otherwise the false path could speculatively read undefined bytes.
   */
  bool initialized = false;
  for (size_t i = cfg->block_start[header]; i < branch; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_STORE_I64 && in->a == load->a && in->flags == 0 &&
        in->effects == nyr_inst_effects(in))
      initialized = true;
  }
  if (!initialized || !nir_ensure_inst_space(f, 5))
    return false;

  /*
   * The reserve can realloc f->data: do not dereference load/cmp/store
   * pointers after it. Transfer owned instruction data exactly once by
   * copying after the reserve and blanking the old slots without freeing.
   */
  nyr_inst_t moved_load = f->data[t[0]];
  nyr_inst_t moved_cmp = f->data[t[1]];
  nyr_inst_t moved_store = f->data[w[0]];
  nyr_clear_derived_facts(&moved_load);
  nyr_clear_derived_facts(&moved_cmp);
  nyr_debug_loc_t origin = f->data[branch].debug;
  int first_condition = f->data[branch].a;
  int64_t join_label = cfg->block_label[join];
  const nyr_inst_t nop = {.op = NYIR_NOP,
                          .dst = -1,
                          .a = -1,
                          .b = -1,
                          .c = -1,
                          .d = -1,
                          .e = -1,
                          .f = -1};
  f->data[t[0]] = nop;
  f->data[t[1]] = nop;
  f->data[w[0]] = nop;
  int combined = f->next_value++;
  int selected = f->next_value++;
  memmove(&f->data[branch + 6], &f->data[branch + 1],
          (f->len - branch - 1) * sizeof(*f->data));
  f->len += 5;
  f->data[branch] = moved_load;
  f->data[branch + 1] = moved_cmp;
  f->data[branch + 2] = (nyr_inst_t){.op = NYIR_AND_I64,
                                     .dst = combined,
                                     .a = first_condition,
                                     .b = moved_cmp.dst,
                                     .c = -1,
                                     .d = -1,
                                     .e = -1,
                                     .f = -1,
                                     .scalar_class = NYIR_SCALAR_I64_RAW};
  f->data[branch + 3] = (nyr_inst_t){.op = NYIR_SELECT_I64,
                                     .dst = selected,
                                     .a = combined,
                                     .b = moved_store.c,
                                     .c = moved_load.dst,
                                     .d = -1,
                                     .e = -1,
                                     .f = -1,
                                     .scalar_class = NYIR_SCALAR_I64_RAW};
  moved_store.c = selected;
  nyr_clear_derived_facts(&moved_store);
  f->data[branch + 4] = moved_store;
  f->data[branch + 5] = (nyr_inst_t){.op = NYIR_BR,
                                     .dst = -1,
                                     .a = -1,
                                     .b = -1,
                                     .c = -1,
                                     .d = -1,
                                     .e = -1,
                                     .f = -1,
                                     .imm = join_label,
                                     .debug = origin};
  const size_t erase[] = {branch + 1, t[0], t[1], t[2], t[2] + 1, w[0], w[1]};
  for (size_t i = 0; i < sizeof(erase) / sizeof(*erase); ++i)
    (void)nyr_erase_instruction(f, erase[i] + 5);
  nyr_refresh_metadata(f);
  return true;
}

bool nyr_if_convert_with_changes(nyr_func_t *f, bool *any_change) {
  *any_change = false;
  if (!f || f->next_value <= 0 || f->len < 3)
    return true;
  bool has_br_if = false;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_BR_IF) {
      has_br_if = true;
      break;
    }
  }
  if (!has_br_if)
    return true;
  /*
   * A split join becomes an empty bridge once its inner diamond converts;
   * the outer diamond is matched only after cfg_simplify removes it, and
   * after unrolling no later if_convert run would see it. Bounded rounds.
   */
  for (int round = 0; round < 8; ++round) {
    int splits = 0;
    nyr_cfg_t retained = {0};
    for (; splits < 256; ++splits) {
      int r = ifc_prepare_shared_join(f, &retained);
      if (r < 0)
        return false;
      if (r == 0)
        break;
      *any_change = true;
    }
    bool changed = false;
    bool ok = ifc_convert_all(f, &changed, &retained);
    nyr_cfg_free(&retained);
    *any_change |= changed;
    if (!ok)
      return false;
    if (!splits || !changed)
      return true;
    /*
     * Drop the dead arm blocks first: their stale branches keep labels
     * and predecessor edges alive and block the threading below.
     */
    if (!nyr_dce(f))
      return false;
    for (int t = 0; t < 512 && ifc_thread_forwarders(f); ++t) {
    }
    if (!nyr_cfg_simplify(f))
      return false;
  }
  return true;
}

/*
 * A forward diamond's entire interval is owned by its two exclusive arms
 * and optional empty bridges. This permits overwriting that region in place.
 * All join PHIs must have exactly the two arm predecessors. No labels with
 * indirect uses, backward branches, or unrelated intervening blocks.
 */
static bool ifc_batch_region(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             size_t header, size_t join, size_t false_arm,
                             size_t true_arm) {
  if (false_arm <= header || true_arm <= header || false_arm >= join ||
      true_arm >= join || join - header > 16)
    return false;
  for (size_t b = header + 1; b < join; ++b) {
    if (!cfg->reachable[b] || cfg->pred_offsets[b+1] - cfg->pred_offsets[b] != 1 ||
        cfg->succ_offsets[b+1] - cfg->succ_offsets[b] != 1)
      return false;
    size_t pred = cfg->pred_blocks[cfg->pred_offsets[b]];
    size_t succ = cfg->succ_blocks[cfg->succ_offsets[b]];
    if (pred < header || pred >= b || succ <= b || succ > join)
      return false;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_LABEL && (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN))
        return false;
      if (b != false_arm && b != true_arm && in->op != NYIR_LABEL &&
          in->op != NYIR_NOP && in->op != NYIR_BR)
        return false;
    }
  }
  return true;
}

typedef struct {
  size_t branch, trailing_br, count, phi_count, region_end;
  ifc_arm_t false_arm, true_arm;
  ifc_store_pair_t pairs[8];
  ifc_phi_pair_t phis[8];
  int64_t header_label, join_label;
  bool normalize;
} ifc_batch_item_t;

bool nyr_if_convert(nyr_func_t *f) {
  bool changed;
  return nyr_if_convert_with_changes(f, &changed);
}

static bool ifc_convert_all(nyr_func_t *f, bool *any_change,
                            nyr_cfg_t *retained) {
  for (;;) {
    bool has_conditional = false;
    for (size_t i = 0; i < f->len; ++i)
      if (f->data[i].op == NYIR_BR_IF) {
        has_conditional = true;
        break;
      }
    if (!has_conditional)
      return true;
    nyr_cfg_t cfg = *retained;
    *retained = (nyr_cfg_t){0};
    int *defs = nyr_build_defs(f);
    nyr_type_map_t types = {0};
    if (!defs || (!cfg.block_count && !nyr_cfg_build(f, &cfg)) ||
        !nyr_type_map_init(&types, f, nyr_max_local(f))) {
      free(defs);
      nyr_cfg_free(&cfg);
      nyr_type_map_free(&types);
      return false;
    }
    bool changed = false;
    size_t batch_count = 0;
    size_t batch_cap = f->len >= 512 && !ifc_no_batch()
                           ? cfg.block_count / 3 + 1 : 0;
    ifc_batch_item_t *batch = batch_cap ? calloc(batch_cap, sizeof(*batch)) : NULL;
    ifc_local_index_t local_index = {0};
    ifc_local_index_init(&local_index, f);
    bool *loop_cache = batch ? calloc(cfg.block_count, sizeof(*loop_cache)) : NULL;
    bool loop_cache_valid = false;
    for (size_t header = 0; header < cfg.block_count && !changed; ++header) {
      size_t end = cfg.block_end[header];
      while (end > cfg.block_start[header] && f->data[end - 1].op == NYIR_NOP)
        --end;
      if (!cfg.reachable[header])
        continue;
      if (end == cfg.block_start[header])
        continue;
      size_t trailing_br = SIZE_MAX;
      if (f->data[end - 1].op == NYIR_BR) {
        size_t prev_end = end - 1;
        while (prev_end > cfg.block_start[header] &&
               f->data[prev_end - 1].op == NYIR_NOP)
          --prev_end;
        if (prev_end > cfg.block_start[header] &&
            f->data[prev_end - 1].op == NYIR_BR_IF) {
          trailing_br = end - 1;
          end = prev_end;
        }
      }
      if (f->data[end - 1].op != NYIR_BR_IF)
        continue;
      if (cfg.succ_offsets[header + 1] - cfg.succ_offsets[header] != 2)
        continue;
      size_t branch = end - 1;
      const nyr_inst_t *br = &f->data[branch];
      size_t true_entry = nyr_cfg_label_block(&cfg, br->imm);
      size_t false_entry = SIZE_MAX;
      for (size_t edge = cfg.succ_offsets[header];
           edge < cfg.succ_offsets[header + 1]; ++edge) {
        size_t successor = cfg.succ_blocks[edge];
        if (successor == true_entry)
          continue;
        if (false_entry != SIZE_MAX) {
          false_entry = SIZE_MAX;
          break;
        }
        false_entry = successor;
      }
      size_t false_block = false_entry;
      size_t true_block = true_entry;
      if (!batch_count && ifc_try_private_short_circuit(f, &cfg, defs, header, branch)) {
        changed = true;
        break;
      }
      if (!batch_count && ifc_try_flatten_short_circuit(f, &cfg, defs, header, branch,
                                        true_entry, false_entry)) {
        changed = true;
        break;
      }
      if (false_block < cfg.block_count)
        false_block = ifc_resolve_empty_bridges(f, &cfg, false_block);
      if (true_block != SIZE_MAX)
        true_block = ifc_resolve_empty_bridges(f, &cfg, true_block);
      bool condition_is_boolean = ifc_boolean_condition(f, defs, br->a, 0);
      bool raw_condition =
          br->a >= 0 && br->a < f->next_value && defs[br->a] >= 0 &&
          f->data[(size_t)defs[br->a]].scalar_class == NYIR_SCALAR_I64_RAW;
      if (!condition_is_boolean && !raw_condition)
        continue;
      /*
       * Both arms empty (`if c { x = a }` lowered to two bridge blocks that
       * only branch to the join): bridge resolution lands both on the join.
       * The join PHI alone selects the value.
       */
      bool both_empty = false_block < cfg.block_count &&
                        true_block == false_block && true_block > header &&
                        false_entry != SIZE_MAX && true_entry != SIZE_MAX &&
                        true_entry != false_entry &&
                        !ifc_no_both_empty();
      if (!both_empty && (false_block >= cfg.block_count ||
                          true_block == SIZE_MAX || true_block == false_block ||
                          true_block <= header || false_entry == SIZE_MAX))
        continue;
      size_t false_count =
          cfg.succ_offsets[false_block + 1] - cfg.succ_offsets[false_block];
      size_t true_count =
          cfg.succ_offsets[true_block + 1] - cfg.succ_offsets[true_block];
      /*
       * An arm that only branches to the join is a legal empty arm.  Bridge
       * resolution walks such an entry straight into the join, so the join is
       * whatever the other arm branches to and the arm itself is the last
       * bridge block before it.
       */
      size_t false_arm_block = false_block;
      size_t true_arm_block = true_block;
      bool false_empty = false, true_empty = false;
      size_t join;
      if (both_empty) {
        join = true_block;
        false_empty = true_empty = true;
      } else if (true_count == 1 &&
                 cfg.succ_blocks[cfg.succ_offsets[true_block]] == false_block) {
        join = false_block;
        false_empty = true;
      } else if (false_count == 1 &&
                 cfg.succ_blocks[cfg.succ_offsets[false_block]] == true_block) {
        join = true_block;
        true_empty = true;
      } else if (false_count == 1 && true_count == 1 &&
                 cfg.succ_blocks[cfg.succ_offsets[false_block]] ==
                     cfg.succ_blocks[cfg.succ_offsets[true_block]]) {
        join = cfg.succ_blocks[cfg.succ_offsets[false_block]];
      } else {
        continue;
      }
      if (join >= cfg.block_count || join <= header)
        continue;
      if (false_empty) {
        if (false_entry == join) {
          false_arm_block = header;
        } else if (!ifc_exclusive_bridge(f, &cfg, header, false_entry, join,
                                         &false_arm_block)) {
          continue;
        }
      } else if (!ifc_exclusive_edge(f, &cfg, header, false_entry,
                                     false_block)) {
        continue;
      }
      if (true_empty) {
        if (true_entry == join) {
          true_arm_block = header;
        } else if (!ifc_exclusive_bridge(f, &cfg, header, true_entry, join,
                                         &true_arm_block)) {
          continue;
        }
      } else if (!ifc_exclusive_edge(f, &cfg, header, true_entry, true_block)) {
        continue;
      }
      if (false_arm_block == join || true_arm_block == join ||
          nyr_cfg_is_backedge(&cfg, false_arm_block, join) ||
          nyr_cfg_is_backedge(&cfg, true_arm_block, join))
        continue;
      int64_t join_label = cfg.block_label[join];
      int64_t header_label = cfg.block_label[header];
      size_t join_preds = 0;
      if (join_label < 0 ||
          !ifc_has_predecessors(&cfg, join, false_arm_block, true_arm_block,
                                &join_preds))
        continue;
      bool multi_pred_join = join_preds > 2;
      if ((multi_pred_join || false_arm_block == header ||
           true_arm_block == header) &&
          header_label < 0)
        continue;
      ifc_arm_t false_arm, true_arm;
      ifc_store_pair_t store_pairs[8];
      size_t store_pair_count = 0;
      ifc_phi_pair_t phis[8];
      size_t phi_count = 0;
      bool parsed_false =
          false_arm_block == header
              ? ((false_arm = (ifc_arm_t){.branch = SIZE_MAX,
                                          .value = -1,
                                          .label = header_label}),
                 true)
              : ifc_parse_arm(f, &cfg, defs, false_arm_block, header, branch,
                              join_label, &false_arm);
      bool parsed_true =
          true_arm_block == header
              ? ((true_arm = (ifc_arm_t){.branch = SIZE_MAX,
                                         .value = -1,
                                         .label = header_label}),
                 true)
              : ifc_parse_arm(f, &cfg, defs, true_arm_block, header, branch,
                              join_label, &true_arm);
      if (!parsed_false || !parsed_true ||
          !ifc_arm_store_pairs(f, &false_arm, &true_arm, store_pairs,
                               &store_pair_count, &local_index) ||
          !ifc_arms_have_stable_local_loads(f, &cfg, header, branch, &false_arm,
                                            &true_arm, &local_index))
        continue;
      bool have_phi = ifc_join_phis(f, &cfg, join, &false_arm, &true_arm,
                                    header_label, multi_pred_join, phis,
                                    &phi_count);
      for (size_t i = 0; have_phi && i < phi_count; ++i) {
        if (!ifc_arm_value_ok(f, &cfg, defs, &false_arm, header, branch,
                              phis[i].false_value) ||
            !ifc_arm_value_ok(f, &cfg, defs, &true_arm, header, branch,
                              phis[i].true_value)) {
          have_phi = false;
          break;
        }
        const nyr_inst_t *phi_inst = &f->data[phis[i].phi_index];
        /*
         * Loop collapsing can leave an unclassified PHI whose incoming
         * definitions still carry exact raw-i64 ABI facts. Recover only that
         * unambiguous class; tagged values and pointers remain excluded.
         */
        bool raw_phi = phi_inst->scalar_class == NYIR_SCALAR_I64_RAW;
        if (phi_inst->scalar_class == NYIR_SCALAR_UNKNOWN) {
          /*
           * One arm must be a proven raw-i64 definition; the other may reach
           * raw values through constants, copies and loop PHIs (a running
           * max). Two unclassified arms can be pointers carried through PHIs
           * and stay as branches.
           */
          int fv = phis[i].false_value, tv = phis[i].true_value;
          bool f_direct = defs[fv] >= 0 &&
                          f->data[defs[fv]].scalar_class == NYIR_SCALAR_I64_RAW;
          bool t_direct = defs[tv] >= 0 &&
                          f->data[defs[tv]].scalar_class == NYIR_SCALAR_I64_RAW;
          raw_phi = (f_direct || t_direct) &&
                    ifc_value_raw(f, defs, fv, phi_inst->dst, 0) &&
                    ifc_value_raw(f, defs, tv, phi_inst->dst, 0);
        }
        if (!raw_phi || types.value_f64[phis[i].false_value] ||
            types.value_f32[phis[i].false_value] ||
            types.value_f64[phis[i].true_value] ||
            types.value_f32[phis[i].true_value])
          have_phi = false;
      }
      bool store_only = !have_phi && store_pair_count > 0 &&
                        !ifc_block_has_phi(f, &cfg, join);
      if (!have_phi && !store_only)
        continue;
      if (have_phi &&
          ifc_sets_loop_exit_flag(f, &cfg, defs, join, phis, phi_count))
        continue;
      if (store_only &&
          ifc_store_pairs_set_loop_exit_flag(f, &cfg, defs, join, store_pairs,
                                             store_pair_count))
        continue;
      size_t cost = ifc_arm_cost(f, &false_arm) + ifc_arm_cost(f, &true_arm);
      size_t budget =
          cost > 4 && ifc_diamond_is_in_loop(&cfg, header, false_block,
                                             true_block, join, loop_cache,
                                             &loop_cache_valid)
              ? 20
              : 4;
      if (cost > budget)
        continue;
      /*
       * Avoid flattening wide multi-way match/switch chains into a single
       * speculative block: accumulating too many SELECT_I64 instructions blows
       * past the GPR file, adds stack spills, and executes every arm's compare
       * on every iteration.
       */
      {
        size_t new_selects = have_phi ? phi_count : store_pair_count;
        size_t arm_selects = 0;
        for (size_t ai = 0; ai < false_arm.count; ++ai)
          arm_selects += f->data[false_arm.insts[ai]].op == NYIR_SELECT_I64;
        for (size_t ai = 0; ai < true_arm.count; ++ai)
          arm_selects += f->data[true_arm.insts[ai]].op == NYIR_SELECT_I64;
        size_t hdr_selects = 0;
        for (size_t hi = cfg.block_start[header]; hi < branch; ++hi)
          hdr_selects += f->data[hi].op == NYIR_SELECT_I64;
        if (hdr_selects + arm_selects + new_selects > 6)
          continue;
        if (arm_selects > 0 && hdr_selects + arm_selects + new_selects >= 4) {
          size_t max_blk_phis = 0, cur_blk_phis = 0;
          for (size_t k = 0; k < f->len; ++k) {
            if (f->data[k].op == NYIR_LABEL) {
              if (cur_blk_phis > max_blk_phis)
                max_blk_phis = cur_blk_phis;
              cur_blk_phis = 0;
            } else if (f->data[k].op == NYIR_PHI) {
              ++cur_blk_phis;
            }
          }
          if (cur_blk_phis > max_blk_phis)
            max_blk_phis = cur_blk_phis;
          if (max_blk_phis >= 8)
            continue;
        }
      }
      if (batch && batch_count < batch_cap && join_preds == 2 &&
          ifc_batch_region(f, &cfg, header, join, false_arm_block, true_arm_block)) {
        size_t region_end = cfg.block_start[join];
        size_t need = false_arm.count + true_arm.count + (have_phi ? phi_count : 0) +
                      1 + (!condition_is_boolean ? 2 : 0);
        if (region_end >= branch && region_end - branch >= need) {
          ifc_batch_item_t *item = &batch[batch_count++];
          *item = (ifc_batch_item_t){.branch = branch, .trailing_br = trailing_br,
              .count = store_pair_count, .phi_count = have_phi ? phi_count : 0,
              .region_end = region_end, .false_arm = false_arm, .true_arm = true_arm,
              .header_label = header_label, .join_label = join_label,
              .normalize = !condition_is_boolean};
          memcpy(item->pairs, store_pairs, store_pair_count * sizeof(*store_pairs));
          if (have_phi) memcpy(item->phis, phis, phi_count * sizeof(*phis));
          header = join - 1;
          continue;
        }
      }
      if (batch_count)
        break;
      bool rewritten = false;
      if (have_phi && multi_pred_join) {
        nyr_func_t snapshot = {0};
        if (!nyr_ir_func_clone(f, &snapshot))
          continue;
        rewritten = ifc_rewrite(f, branch, trailing_br, &false_arm, &true_arm,
                                phis, phi_count, store_pairs, store_pair_count,
                                header_label, join_label, true,
                                !condition_is_boolean, true, SIZE_MAX);
        if (!rewritten || !ifc_join_phis_match_cfg(f, join_label)) {
          nyr_ir_func_free(f);
          *f = snapshot;
          continue;
        }
        nyr_ir_func_free(&snapshot);
      } else if (have_phi) {
        rewritten = ifc_rewrite(f, branch, trailing_br, &false_arm, &true_arm,
                                phis, phi_count, store_pairs, store_pair_count,
                                header_label, join_label, false,
                                !condition_is_boolean, true, SIZE_MAX);
      } else {
        rewritten = ifc_rewrite_store_only(
            f, branch, trailing_br, &false_arm, &true_arm, store_pairs,
            store_pair_count, join_label, !condition_is_boolean, true, SIZE_MAX);
      }
      if (!rewritten) {
        free(batch);
    free(loop_cache);
    ifc_local_index_free(&local_index);
        free(defs);
        nyr_cfg_free(&cfg);
        nyr_type_map_free(&types);
        return false;
      }
      changed = true;
    }
    if (batch_count) {
      if (ifc_trace_batch())
        fprintf(stderr, "[ifconv] batch=%zu\n", batch_count);
      for (size_t i = batch_count; i-- > 0;) {
        ifc_batch_item_t *item = &batch[i];
        bool rewritten = item->phi_count
            ? ifc_rewrite(f, item->branch, item->trailing_br,
                          &item->false_arm, &item->true_arm, item->phis,
                          item->phi_count, item->pairs, item->count,
                          item->header_label, item->join_label, false,
                          item->normalize, false, item->region_end)
            : ifc_rewrite_store_only(f, item->branch, item->trailing_br,
                          &item->false_arm, &item->true_arm, item->pairs,
                          item->count, item->join_label, item->normalize,
                          false, item->region_end);
        if (!rewritten) {
          free(batch);
          free(loop_cache);
          ifc_local_index_free(&local_index);
          free(defs);
          nyr_cfg_free(&cfg);
          nyr_type_map_free(&types);
          return false;
        }
      }
      nyr_refresh_metadata(f);
      changed = true;
    }
    free(batch);
    free(loop_cache);
    ifc_local_index_free(&local_index);
    free(defs);
    nyr_cfg_free(&cfg);
    nyr_type_map_free(&types);
    if (!changed)
      return true;
    *any_change = true;
  }
}
