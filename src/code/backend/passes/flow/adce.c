/*
 * ADCE: Aggressive Dead Code Elimination using control dependence.
 * Removes instructions whose results are not live, including those
 * in dead control flow not reachable from side-effecting operations.
 *
 * References:
 *  Cytron, Ferrante, Rosen, Wegman, Zadeck — "Efficiently Computing
 *   SSA Form and the Control Dependence Graph" (TOPLAS 1991). §5:
 *   control dependence and the CDG; §6: dead code via CDG.
 *  Wegman & Zadeck — "Constant Propagation with Conditional
 *   Branches" (TOPLAS 1991). SCCP unifies constant propagation
 *   + unreachable elimination. ADCE extends with post-dominator
 *   control-dependence pruning for side-effect-free ops.
 */
#include "base/debug.h"
#include "code/backend/passes/util.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/*
 * Trace support.
 */
static bool nyr_adce_trace_enabled(void) {
  return ny_dbg_is_enabled(NY_DBG_HEURISTIC) ||
         ny_trace_enabled("NY_TRACE_ADCE");
}

static void nyr_adce_trace(const nyr_func_t *f, size_t at, const char *action,
                           const char *reason) {
  (void)f;
  if (!nyr_adce_trace_enabled())
    return;
  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event("ADCE", "%s @%zu: %s", action, at, reason);
  else
    ny_trace_line("ADCE", "adce: %s @%zu: %s", action, at, reason);
}

/*
 * Check if an instruction has side effects that must be preserved.
 */
static bool inst_has_side_effects(const nyr_func_t *f, const nyr_inst_t *in) {
  switch (in->op) {
  case NYIR_STORE_LOCAL:
  case NYIR_STORE_I64:
  case NYIR_BR:
  case NYIR_BR_IF:
  case NYIR_BR_INDIRECT:
  case NYIR_RET:
  case NYIR_ALLOCA:
  case NYIR_BOUNDS_CHECK:
  case NYIR_VEC4_STORE_F64:
  case NYIR_VEC8_STORE_F32:
  case NYIR_VEC4_STORE_I64:
  case NYIR_VEC8_STORE_I64:
  case NYIR_COPY_STRUCT:
    return true;
  case NYIR_CALL: {
    if (in->flags & NYIR_INST_F_ABI_META)
      return false;
    unsigned effects = nyr_effective_effects(in);
    return (effects & ~(NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY |
                        NYIR_EFFECT_READ_LOCAL)) != NYIR_EFFECT_NONE;
  }
  default: {
    /*
     * Stored effect annotations (VOLATILE/IO on loads etc.) are honored
     * by the caller via nyr_inst_effects().
     */
    unsigned effects = nyr_inst_effects(in);
    if (f->untagged_values && in->op == NYIR_LOAD_I64 &&
        !(in->flags & NYIR_INST_F_MEM_VOLATILE) &&
        !(effects & (NYIR_EFFECT_VOLATILE | NYIR_EFFECT_IO)))
      effects &= ~NYIR_EFFECT_MAY_TRAP;
    return (effects & (NYIR_EFFECT_MAY_TRAP | NYIR_EFFECT_VOLATILE |
                       NYIR_EFFECT_IO)) != 0;
  }
  }
}

/*
 * Check if an instruction is a control flow instruction.
 */
static bool is_control_flow(const nyr_inst_t *in) {
  return in->op == NYIR_BR || in->op == NYIR_BR_IF ||
         in->op == NYIR_BR_INDIRECT || in->op == NYIR_RET;
}

/*
 * Mark all values that are live (used by side-effecting instructions or
 * return).
 */
static void mark_live_values(const nyr_func_t *f, bool *live) {
  int *defs = nyr_build_defs(f);
  if (!defs)
    return;

  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg)) {
    free(defs);
    return;
  }

  bool *block_reachable = calloc(cfg.block_count, sizeof(*block_reachable));
  if (!block_reachable) {
    free(defs);
    nyr_cfg_free(&cfg);
    return;
  }

  /*
   * Mark entry block as reachable.
   */
  size_t entry_block = cfg.inst_block[0];
  block_reachable[entry_block] = true;

  /*
   * Forward propagation of reachability.
   */
  bool changed = true;
  while (changed) {
    changed = false;
    for (size_t b = 0; b < cfg.block_count; ++b) {
      if (!block_reachable[b])
        continue;
      for (size_t e = cfg.succ_offsets[b]; e < cfg.succ_offsets[b + 1]; ++e) {
        size_t succ = cfg.succ_blocks[e];
        if (!block_reachable[succ]) {
          block_reachable[succ] = true;
          changed = true;
        }
      }
    }
  }

  /*
   * Second pass: mark values used in live blocks.
   */
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    /*
     * PHIs are never eliminated by this pass, so their incoming values must
     * be marked live even when the PHI sits in an unreachable block;
     * otherwise sweeping would leave dangling PHI operands behind.
     */
    if (in->op == NYIR_PHI && in->phi_incoming) {
      for (size_t k = 0; k < in->phi_incoming_len; ++k) {
        int v = in->phi_incoming[k].value;
        if (v >= 0 && v < f->next_value)
          live[v] = true;
      }
    }
    size_t block = cfg.inst_block[i];
    /*
     * Uses inside unreachable blocks do not keep pure definitions
     * alive, but every control-flow and side-effecting instruction is
     * retained unconditionally by the sweep below — so its operands
     * must be marked even when the block itself is unreachable, or the
     * sweep leaves dangling references behind.
     */
    if (!block_reachable[block] && !is_control_flow(in) &&
        !inst_has_side_effects(f, in))
      continue;

    if (is_control_flow(in) || inst_has_side_effects(f, in)) {
      /*
       * Calls keep up to six arguments in a..f; stopping at d leaves
       * args 5-6 dangling once the sweep NOPs their producers.
       */
      if (in->a >= 0 && in->a < f->next_value)
        live[in->a] = true;
      if (in->b >= 0 && in->b < f->next_value)
        live[in->b] = true;
      if (in->c >= 0 && in->c < f->next_value)
        live[in->c] = true;
      if (in->d >= 0 && in->d < f->next_value)
        live[in->d] = true;
      if (in->e >= 0 && in->e < f->next_value)
        live[in->e] = true;
      if (in->f >= 0 && in->f < f->next_value)
        live[in->f] = true;
      /*
       * Arguments past the six register slots ride in extra_args; their
       * producers must survive the sweep as well.
       */
      if (in->op == NYIR_CALL && in->extra_args) {
        int want = in->imm > 6 ? in->imm - 6 : 0;
        for (int k = 0; k < want; ++k)
          if (in->extra_args[k] >= 0 && in->extra_args[k] < f->next_value)
            live[in->extra_args[k]] = true;
      }
    }
  }

  /*
   * Third pass: propagate liveness backwards through definitions.
   */
  changed = true;
  while (changed) {
    changed = false;
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->dst < 0 || in->dst >= f->next_value)
        continue;
      if (live[in->dst]) {
        if (in->a >= 0 && in->a < f->next_value && !live[in->a]) {
          live[in->a] = true;
          changed = true;
        }
        if (in->b >= 0 && in->b < f->next_value && !live[in->b]) {
          live[in->b] = true;
          changed = true;
        }
        if (in->c >= 0 && in->c < f->next_value && !live[in->c]) {
          live[in->c] = true;
          changed = true;
        }
        if (in->d >= 0 && in->d < f->next_value && !live[in->d]) {
          live[in->d] = true;
          changed = true;
        }
        if (in->e >= 0 && in->e < f->next_value && !live[in->e]) {
          live[in->e] = true;
          changed = true;
        }
        if (in->f >= 0 && in->f < f->next_value && !live[in->f]) {
          live[in->f] = true;
          changed = true;
        }
        if (in->op == NYIR_CALL && in->extra_args) {
          int want = in->imm > 6 ? in->imm - 6 : 0;
          for (int k = 0; k < want; ++k) {
            int v = in->extra_args[k];
            if (v >= 0 && v < f->next_value && !live[v]) {
              live[v] = true;
              changed = true;
            }
          }
        }
        if (in->op == NYIR_PHI && in->phi_incoming) {
          for (size_t k = 0; k < in->phi_incoming_len; ++k) {
            int v = in->phi_incoming[k].value;
            if (v >= 0 && v < f->next_value && !live[v]) {
              live[v] = true;
              changed = true;
            }
          }
        }
      }
    }
  }

  free(block_reachable);
  free(defs);
  nyr_cfg_free(&cfg);
}

/*
 * Main ADCE pass.
 * Removes instructions whose results are not live.
 */
bool nyr_adce(nyr_func_t *f) {
  if (!f || f->next_value <= 0)
    return true;

  bool *live = calloc((size_t)f->next_value, sizeof(*live));

  if (!live)
    return false;

  mark_live_values(f, live);

  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->dst < 0 || in->dst >= f->next_value)
      continue;

    if (inst_has_side_effects(f, in) || is_control_flow(in)) {
      nyr_adce_trace(f, i, "keep",
                     "side effect or control-flow dependency is observable");
      continue;
    }

    if (in->op == NYIR_PHI) {
      nyr_adce_trace(f, i, "keep",
                     "PHI nodes preserve control-flow merge structure");
      continue;
    }

    if (!live[in->dst]) {
      nyr_adce_trace(f, i, "eliminate", "result not live");
      nyr_inst_discard(in);
    } else {
      nyr_adce_trace(f, i, "keep", "result is live through a reachable use");
    }
  }

  free(live);
  return true;
}
