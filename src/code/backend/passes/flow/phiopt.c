/*
 * Conservative PHI coalescing and empty-diamond selection.
 *
 * Keep the CFG intact: selecting values from a diamond is valid only when
 * both arms are empty and both inputs were already available at the branch.
 * PHI storage is released by nir_make_copy before changing the opcode.
 */
#include "base/debug.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include <stdlib.h>
#include <string.h>

/*
 * An arm must contain only LABEL/NOP and a single BR to the join.
 */
static bool phiopt_empty_arm(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             size_t block, int64_t join) {
  if (!cfg || block >= cfg->block_count || cfg->block_label[block] < 0)
    return false;
  bool saw_branch = false;
  for (size_t pc = cfg->block_start[block]; pc < cfg->block_end[block];
       ++pc) {
    const nyr_inst_t *in = &f->data[pc];
    if (in->op == NYIR_NOP || in->op == NYIR_LABEL)
      continue;
    if (in->op != NYIR_BR || saw_branch || in->imm != join)
      return false;
    saw_branch = true;
  }
  return saw_branch;
}

static bool phiopt_bool_const(const nyr_func_t *f, const int *defs,
                              const bool *known, const int64_t *values,
                              int value) {
  if (!f || !defs || !known || !values || value < 0 || value >= f->next_value ||
      !known[value])
    return false;
  for (unsigned depth = 0; depth < 16; ++depth) {
    int def_pc = defs[value];
    if (def_pc < 0 || (size_t)def_pc >= f->len)
      return false;
    const nyr_inst_t *def = &f->data[def_pc];
    if (def->op == NYIR_CONST_I64)
      return values[value] == 0 || values[value] == 1;
    if (def->op != NYIR_COPY || def->a < 0 || def->a >= f->next_value ||
        !known[def->a])
      return false;
    value = def->a;
  }
  return false;
}

typedef struct {
  int condition;
  int64_t true_arm;
  size_t header;
  size_t branch;
} phiopt_diamond_t;

/*
 * Verify the *actual* predecessor edges, including the BR_IF fallthrough.
 * Merely finding a BR_IF with matching label numbers is not sufficient: an
 * arm with another predecessor can observe a different condition.
 */
static bool phiopt_find_diamond(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                size_t phi_pc, int64_t arm0, int64_t arm1,
                                phiopt_diamond_t *out) {
  if (!f || !cfg || !out || phi_pc >= f->len || arm0 < 0 || arm1 < 0 ||
      arm0 == arm1)
    return false;
  size_t join = cfg->inst_block[phi_pc], b0 = SIZE_MAX, b1 = SIZE_MAX;
  if (join >= cfg->block_count || cfg->block_label[join] < 0 ||
      !nyr_cfg_block_for_label(cfg, arm0, &b0) ||
      !nyr_cfg_block_for_label(cfg, arm1, &b1) || b0 == b1)
    return false;
  if (cfg->pred_offsets[join + 1] - cfg->pred_offsets[join] != 2 ||
      cfg->pred_offsets[b0 + 1] - cfg->pred_offsets[b0] != 1 ||
      cfg->pred_offsets[b1 + 1] - cfg->pred_offsets[b1] != 1 ||
      cfg->succ_offsets[b0 + 1] - cfg->succ_offsets[b0] != 1 ||
      cfg->succ_offsets[b1 + 1] - cfg->succ_offsets[b1] != 1)
    return false;
  size_t header = cfg->pred_blocks[cfg->pred_offsets[b0]];
  if (cfg->pred_blocks[cfg->pred_offsets[b1]] != header ||
      !cfg->reachable[header] ||
      cfg->succ_blocks[cfg->succ_offsets[b0]] != join ||
      cfg->succ_blocks[cfg->succ_offsets[b1]] != join ||
      cfg->succ_offsets[header + 1] - cfg->succ_offsets[header] != 2)
    return false;
  bool saw_b0 = false, saw_b1 = false;
  for (size_t e = cfg->pred_offsets[join]; e < cfg->pred_offsets[join + 1];
       ++e) {
    saw_b0 |= cfg->pred_blocks[e] == b0;
    saw_b1 |= cfg->pred_blocks[e] == b1;
  }
  if (!saw_b0 || !saw_b1)
    return false;
  saw_b0 = saw_b1 = false;
  for (size_t e = cfg->succ_offsets[header];
       e < cfg->succ_offsets[header + 1]; ++e) {
    saw_b0 |= cfg->succ_blocks[e] == b0;
    saw_b1 |= cfg->succ_blocks[e] == b1;
  }
  if (!saw_b0 || !saw_b1 ||
      !phiopt_empty_arm(f, cfg, b0, cfg->block_label[join]) ||
      !phiopt_empty_arm(f, cfg, b1, cfg->block_label[join]))
    return false;
  size_t end = cfg->block_end[header];
  while (end > cfg->block_start[header] && f->data[end - 1].op == NYIR_NOP)
    --end;
  if (end == cfg->block_start[header] ||
      f->data[end - 1].op != NYIR_BR_IF)
    return false;
  size_t branch = end - 1;
  const nyr_inst_t *br = &f->data[branch];
  if (br->imm != arm0 && br->imm != arm1)
    return false;
  size_t next = branch + 1;
  while (next < f->len && f->data[next].op == NYIR_NOP)
    ++next;
  int64_t fallthrough = br->imm == arm0 ? arm1 : arm0;
  if (next >= f->len || f->data[next].op != NYIR_LABEL ||
      f->data[next].imm != fallthrough ||
      cfg->inst_block[next] != (br->imm == arm0 ? b1 : b0))
    return false;
  *out = (phiopt_diamond_t){.condition = br->a,
                            .true_arm = br->imm,
                            .header = header,
                            .branch = branch};
  return true;
}

static int phiopt_resolve_copy(const nyr_func_t *f, const int *defs, int v) {
  for (unsigned steps = 0; steps < 8; ++steps) {
    if (v < 0 || v >= f->next_value || defs[v] < 0)
      return v;
    const nyr_inst_t *in = &f->data[(size_t)defs[v]];
    if (in->op != NYIR_COPY)
      return v;
    v = in->a;
  }
  return v;
}

/*
 * Equal predecessor/value pairs are enough even if PHIs list the incoming
 * edges in different orders. Keep the semantic type/ownership contract of the
 * two destinations identical before replacing the later PHI with a COPY.
 */
static bool phiopt_duplicate(const nyr_inst_t *first,
                             const nyr_inst_t *second) {
  if (!first || !second || first->op != NYIR_PHI ||
      second->op != NYIR_PHI || first->dst < 0 || second->dst < 0 ||
      !first->phi_incoming || !second->phi_incoming ||
      !first->phi_incoming_len ||
      first->phi_incoming_len != second->phi_incoming_len ||
      first->scalar_class != second->scalar_class ||
      first->semantic_ownership != second->semantic_ownership ||
      first->semantic_mutable != second->semantic_mutable ||
      first->flags != second->flags || first->effects != second->effects ||
      first->symbol || second->symbol)
    return false;
  for (size_t i = 0; i < first->phi_incoming_len; ++i) {
    nyr_phi_incoming_t edge = first->phi_incoming[i];
    /*
     * Avoid introducing a PHI -> COPY -> PHI cycle through the replaced dst.
     */
    if (edge.value == second->dst)
      return false;
    bool found = false;
    for (size_t j = 0; j < second->phi_incoming_len; ++j)
      if (edge.predecessor_label ==
              second->phi_incoming[j].predecessor_label &&
          edge.value == second->phi_incoming[j].value) {
        found = true;
        break;
      }
    if (!found)
      return false;
  }
  return true;
}

static bool phiopt_phi_edges_match(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                   size_t pc,
                                   const nyr_inst_t *phi) {
  if (!f || !cfg || !phi || phi->op != NYIR_PHI || !phi->phi_incoming ||
      pc >= f->len)
    return false;
  size_t block = cfg->inst_block[pc];
  if (block >= cfg->block_count ||
      cfg->pred_offsets[block + 1] - cfg->pred_offsets[block] !=
          phi->phi_incoming_len)
    return false;
  for (size_t i = 0; i < phi->phi_incoming_len; ++i) {
    int64_t label = phi->phi_incoming[i].predecessor_label;
    for (size_t j = 0; j < i; ++j)
      if (phi->phi_incoming[j].predecessor_label == label)
        return false;
    bool found = false;
    for (size_t edge = cfg->pred_offsets[block];
         edge < cfg->pred_offsets[block + 1]; ++edge)
      if (cfg->block_label[cfg->pred_blocks[edge]] == label) {
        found = true;
        break;
      }
    if (!found)
      return false;
  }
  return true;
}

/*
 * SELECT evaluates both inputs as ordinary SSA operands. Require each value
 * to be a raw i64 already defined before the split, not in either arm or in
 * the join (where a PHI edge use would have been legal).
 */
static bool phiopt_raw_before_branch(const nyr_func_t *f,
                                     const nyr_cfg_t *cfg, const int *defs,
                                     int value, size_t header, size_t branch) {
  if (value < 0 || value >= f->next_value || defs[value] < 0 ||
      (size_t)defs[value] >= f->len)
    return false;
  size_t def_pc = (size_t)defs[value];
  const nyr_inst_t *def = &f->data[def_pc];
  if (def->scalar_class != NYIR_SCALAR_I64_RAW ||
      def->semantic_ownership || def->semantic_mutable)
    return false;
  size_t def_block = cfg->inst_block[def_pc];
  return def_block == header
             ? def_pc < branch
             : nyr_cfg_dominates(cfg, def_block, header);
}

static bool phiopt_select_safe(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                const int *defs, const nyr_inst_t *phi,
                                const phiopt_diamond_t *diamond) {
  int cond = diamond->condition;
  if (cond < 0 || cond >= f->next_value || defs[cond] < 0 ||
      (size_t)defs[cond] >= f->len ||
      phi->scalar_class != NYIR_SCALAR_I64_RAW ||
      phi->semantic_ownership || phi->semantic_mutable || phi->flags)
    return false;
  const nyr_inst_t *cmp = &f->data[(size_t)defs[cond]];
  if (cmp->op != NYIR_CMP_I64 || cmp->flags ||
      nyr_inst_effects(cmp) != NYIR_EFFECT_NONE ||
      !phiopt_raw_before_branch(f, cfg, defs, cmp->a, diamond->header,
                                diamond->branch) ||
      !phiopt_raw_before_branch(f, cfg, defs, cmp->b, diamond->header,
                                diamond->branch))
    return false;
  size_t cmp_pc = (size_t)defs[cond];
  size_t cmp_block = cfg->inst_block[cmp_pc];
  if (!(cmp_block == diamond->header
            ? cmp_pc < diamond->branch
            : nyr_cfg_dominates(cfg, cmp_block, diamond->header)))
    return false;
  for (size_t i = 0; i < phi->phi_incoming_len; ++i)
    if (!phiopt_raw_before_branch(f, cfg, defs,
                                  phi->phi_incoming[i].value, diamond->header,
                                  diamond->branch))
      return false;
  return true;
}

/*
 * A PHI on an empty diamond is still a control-flow fact. Turning a loop
 * body's PHI into SELECT obscures the loop-carried value/side-exit structure
 * from the later IV and unroll passes. povray's ray-march loop lost its early
 * exit optimization and executed ~3.3x as many instructions despite a smaller
 * object. Preserve these PHIs in natural loops; loop-free diamonds retain the
 * conversion. Use a reusable reverse-predecessor walk for all dominance
 * backedges, rather than rebuilding the natural-loop set for each candidate.
 */
static bool phiopt_mark_loop_blocks(const nyr_cfg_t *cfg, bool *in_loop) {
  if (!cfg || !in_loop || cfg->block_count > SIZE_MAX / sizeof(size_t))
    return false;
  size_t *work = malloc(cfg->block_count * sizeof(*work));
  size_t *visited = calloc(cfg->block_count, sizeof(*visited));
  if (!work || !visited) {
    free(work);
    free(visited);
    return false;
  }
  size_t stamp = 0;
  for (size_t latch = 0; latch < cfg->block_count; ++latch) {
    for (size_t e = cfg->succ_offsets[latch];
         e < cfg->succ_offsets[latch + 1]; ++e) {
      if (!cfg->backedge_edges[e])
        continue;
      size_t header = cfg->succ_blocks[e];
      if (++stamp == 0) {
        memset(visited, 0, cfg->block_count * sizeof(*visited));
        stamp = 1;
      }
      visited[header] = stamp;
      in_loop[header] = true;
      size_t length = 0;
      if (latch != header) {
        visited[latch] = stamp;
        in_loop[latch] = true;
        work[length++] = latch;
      }
      while (length) {
        size_t block = work[--length];
        for (size_t p = cfg->pred_offsets[block];
             p < cfg->pred_offsets[block + 1]; ++p) {
          size_t pred = cfg->pred_blocks[p];
          if (visited[pred] == stamp ||
              !nyr_cfg_dominates(cfg, header, pred))
            continue;
          visited[pred] = stamp;
          in_loop[pred] = true;
          if (pred != header)
            work[length++] = pred;
        }
      }
    }
  }
  free(visited);
  free(work);
  return true;
}

bool nyr_phiopt(nyr_func_t *f) {
  if (!f || f->next_value <= 0)
    return true;
  bool trace = ny_dbg_is_enabled(NY_DBG_HEURISTIC);
  size_t candidates = 0, malformed = 0, nonconstant_values = 0;
  size_t missing_condition = 0, nonconstant_condition = 0;
  size_t invalid_selection = 0, rewritten = 0, coalesced = 0, selects = 0;
  bool *known = calloc((size_t)f->next_value, sizeof(*known));
  int64_t *values = calloc((size_t)f->next_value, sizeof(*values));
  int *defs = nyr_build_defs(f);
  nyr_cfg_t cfg = {0};
  if (!known || !values || !defs || !nyr_cfg_build(f, &cfg)) {
    free(known);
    free(values);
    free(defs);
    nyr_cfg_free(&cfg);
    return false;
  }
  bool *made = calloc(f->len ? f->len : 1, sizeof(*made));
  if (!made) {
    free(known);
    free(values);
    free(defs);
    nyr_cfg_free(&cfg);
    return false;
  }
  bool any_made = false;
  bool any_trivial = false;
  for (bool fold_again = true; fold_again;) {
    fold_again = false;
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *phi = &f->data[i];
      if (phi->op != NYIR_PHI || phi->dst < 0 || !phi->phi_incoming ||
          phi->phi_incoming_len == 0 ||
          !phiopt_phi_edges_match(f, &cfg, i, phi))
        continue;
      int unique_v = -1;
      bool uniform = true;
      for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
        int v = phiopt_resolve_copy(f, defs, phi->phi_incoming[k].value);
        if (v < 0 || v == phi->dst)
          continue;
        if (unique_v < 0)
          unique_v = v;
        else if (v != unique_v) {
          uniform = false;
          break;
        }
      }
      if (!uniform || unique_v < 0 || unique_v >= f->next_value ||
          defs[unique_v] < 0)
        continue;
      size_t def_idx = (size_t)defs[unique_v];
      size_t def_block = cfg.inst_block[def_idx];
      size_t phi_block = cfg.inst_block[i];
      bool dominates = def_block == phi_block
                           ? def_idx < i
                           : nyr_cfg_dominates(&cfg, def_block, phi_block);
      /*
       * A COPY must also follow its source in program order, which dominance
       * does not give: the vectorizer appends its blocks at the end.
       * NYTRIX_NO_PHIOPT_TEXT_ORDER=1 restores the old check.
       */
      static int no_order_c = -1;
      if (no_order_c < 0) {
        const char *no_order = getenv("NYTRIX_NO_PHIOPT_TEXT_ORDER");
        no_order_c = (no_order && *no_order && strcmp(no_order, "0")) ? 1 : 0;
      }
      if (!dominates || (def_idx >= i && !no_order_c))
        continue;
      nir_make_copy(phi, unique_v);
      made[i] = true;
      any_made = true;
      fold_again = true;
      any_trivial = true;
      if (trace)
        rewritten++;
    }
  }
  if (any_trivial) {
    free(defs);
    defs = nyr_build_defs(f);
    if (!defs) {
      free(known);
      free(values);
      free(made);
      nyr_cfg_free(&cfg);
      return false;
    }
  }
  /*
   * Coalesce later PHIs with exactly the same incoming edge mapping.  The
   * prior PHI dominates this one within the join block, so its value is a
   * legal COPY source once the COPY is sunk below any remaining PHIs.
   */
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI || !phiopt_phi_edges_match(f, &cfg, i, phi))
      continue;
    size_t block = cfg.inst_block[i];
    for (size_t j = cfg.block_start[block]; j < i; ++j) {
      const nyr_inst_t *previous = &f->data[j];
      if (!phiopt_duplicate(previous, phi))
        continue;
      nir_make_copy(phi, previous->dst);
      made[i] = true;
      any_made = true;
      if (trace) {
        rewritten++;
        coalesced++;
      }
      break;
    }
  }
  if (!nir_collect_consts(f, known, values)) {
    free(known);
    free(values);
    free(defs);
    free(made);
    nyr_cfg_free(&cfg);
    return false;
  }

  static int allow_select_c = -1;
  if (allow_select_c < 0) {
    const char *no_select = getenv("NYTRIX_NO_PHIOPT_SELECT");
    allow_select_c = (!no_select || !*no_select ||
                      strcmp(no_select, "0") == 0) ? 1 : 0;
  }
  bool allow_select = allow_select_c != 0;
  bool *in_loop = NULL;
  if (allow_select) {
    bool has_backedge = false;
    for (size_t b = 0; b < cfg.block_count && !has_backedge; ++b)
      for (size_t e = cfg.succ_offsets[b]; e < cfg.succ_offsets[b + 1]; ++e)
        has_backedge |= cfg.backedge_edges[e];
    if (has_backedge) {
      in_loop = calloc(cfg.block_count, sizeof(*in_loop));
      if (!in_loop || !phiopt_mark_loop_blocks(&cfg, in_loop))
        allow_select = false; /* OOM: decline optional SELECT conversion. */
    }
  }
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    if (trace)
      candidates++;
    if (phi->dst < 0 || phi->phi_incoming_len != 2 || !phi->phi_incoming) {
      if (trace)
        malformed++;
      continue;
    }
    nyr_phi_incoming_t p0 = phi->phi_incoming[0];
    nyr_phi_incoming_t p1 = phi->phi_incoming[1];
    phiopt_diamond_t diamond;
    if (!phiopt_find_diamond(f, &cfg, i, p0.predecessor_label,
                             p1.predecessor_label, &diamond)) {
      if (trace)
        missing_condition++;
      continue;
    }
    bool constant_values =
        phiopt_bool_const(f, defs, known, values, p0.value) &&
        phiopt_bool_const(f, defs, known, values, p1.value);
    if (constant_values &&
        phiopt_bool_const(f, defs, known, values, diamond.condition)) {
      int64_t selected_label =
          values[diamond.condition]
              ? diamond.true_arm
              : (diamond.true_arm == p0.predecessor_label
                     ? p1.predecessor_label
                     : p0.predecessor_label);
      int selected = selected_label == p0.predecessor_label   ? p0.value
                     : selected_label == p1.predecessor_label ? p1.value
                                                              : -1;
      if (selected < 0) {
        if (trace)
          invalid_selection++;
        continue;
      }
      /*
       * Both CFG paths remain in place. The selected constant's definition
       * must dominate the join even though only one arm executes at runtime;
       * otherwise a COPY in the join would read an arm-local SSA value.
       */
      if (selected >= f->next_value || defs[selected] < 0 ||
          (size_t)defs[selected] >= f->len) {
        if (trace)
          invalid_selection++;
        continue;
      }
      size_t def_pc = (size_t)defs[selected];
      size_t def_block = cfg.inst_block[def_pc];
      size_t phi_block = cfg.inst_block[i];
      if (!(def_block == phi_block
                ? def_pc < i
                : nyr_cfg_dominates(&cfg, def_block, phi_block))) {
        if (trace)
          invalid_selection++;
        continue;
      }
      nir_make_copy(phi, selected);
    } else if (allow_select &&
               (!in_loop ||
                (!in_loop[diamond.header] && !in_loop[cfg.inst_block[i]])) &&
               phiopt_select_safe(f, &cfg, defs, phi, &diamond)) {
      int true_value = diamond.true_arm == p0.predecessor_label ? p0.value
                                                               : p1.value;
      int false_value = diamond.true_arm == p0.predecessor_label ? p1.value
                                                                : p0.value;
      /*
       * COPY releases the owned PHI edge array and preserves the destination's
       * semantic class/ownership/debug identity. SELECT has no extra payload.
       */
      nir_make_copy(phi, diamond.condition);
      phi->op = NYIR_SELECT_I64;
      phi->b = true_value;
      phi->c = false_value;
      if (trace)
        selects++;
    } else {
      if (trace) {
        nonconstant_values += !constant_values;
        nonconstant_condition += constant_values;
      }
      continue;
    }
    made[i] = true;
    any_made = true;
    if (trace)
      rewritten++;
  }
  free(in_loop);

  /*
   * COPY and SELECT must follow all remaining PHIs in their block. Move the
   * complete instruction structs so their owned/debug pointers stay unique,
   * and keep the original relative order of copies/selects and NOPs.
   */
  for (size_t i = 0; any_made && i < f->len; ++i) {
    if (!made[i])
      continue;
    size_t end = i + 1;
    while (end < f->len &&
           (f->data[end].op == NYIR_PHI || f->data[end].op == NYIR_NOP ||
            made[end]))
      ++end;
    size_t first_phi = i;
    for (size_t k = i; k < end; ++k) {
      if (f->data[k].op != NYIR_PHI)
        continue;
      nyr_inst_t saved = f->data[k];
      memmove(&f->data[first_phi + 1], &f->data[first_phi],
              (k - first_phi) * sizeof(saved));
      f->data[first_phi++] = saved;
    }
    for (size_t k = i; k < end; ++k)
      made[k] = false;
    i = end - 1;
  }
  free(made);
  nyr_cfg_free(&cfg);

  if (trace)
    ny_dbg_heuristic_event(
        "PHIOPT",
        "candidates=%zu rewritten=%zu coalesced=%zu selects=%zu "
        "malformed=%zu nonconstant-values=%zu "
        "missing-branch-condition=%zu nonconstant-condition=%zu "
        "invalid-selection=%zu",
        candidates, rewritten, coalesced, selects, malformed,
        nonconstant_values, missing_condition, nonconstant_condition,
        invalid_selection);

  free(known);
  free(values);
  free(defs);
  return true;
}
