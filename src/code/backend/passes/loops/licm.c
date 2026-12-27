/*
 * Loop-invariant code motion over CFG-proven natural loops.
 */
#include "base/common.h"
#include "base/compat.h"
#include "base/debug.h"
#include "code/backend/passes/verify/loop.h"
#include "code/backend/passes/util.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool nyr_licm_trace_enabled(void) {
  return ny_dbg_is_enabled(NY_DBG_HEURISTIC) ||
         ny_trace_enabled("NY_TRACE_LICM");
}

static bool licm_readonly_len_call(const nyr_inst_t *in) {
  return in && in->op == NYIR_CALL && in->symbol &&
         (strcmp(in->symbol, "rt_len") == 0 ||
          strcmp(in->symbol, "rt_tbuf_len_raw") == 0);
}

static bool licm_readonly_tbuf_enabled(void) {
  const char *env = getenv("NYTRIX_NO_LICM_READONLY_TBUF");
  return !env || !*env || strcmp(env, "0") == 0;
}

typedef struct {
  size_t index;
  nyr_inst_t inst;
  bool erase_original;
  bool is_guard;
  bool is_continuation_label;
} nyr_licm_move_t;

static bool licm_next_label(const nyr_func_t *f, int64_t *out) {
  if (!f || !out)
    return false;
  int64_t next = 0;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op != NYIR_LABEL || f->data[i].imm < next)
      continue;
    if (f->data[i].imm == INT64_MAX)
      return false;
    next = f->data[i].imm + 1;
  }
  *out = next;
  return true;
}

static bool licm_find_preheader(const nyr_cfg_t *cfg, const bool *in_loop,
                                size_t header, size_t *out_preheader) {
  if (!cfg || !in_loop || !out_preheader || header >= cfg->block_count)
    return false;
  size_t preheader = SIZE_MAX;
  size_t outside = 0;
  for (size_t p = cfg->pred_offsets[header]; p < cfg->pred_offsets[header + 1];
       ++p) {
    size_t pred = cfg->pred_blocks[p];
    if (in_loop[pred])
      continue;
    /*
     * A second backedge to this header is another loop latch, not a
     * preheader. Treating it as one can hoist a value into a block reached
     * only by one arm while sibling latch paths still use the original
     * definition.
     */
    if (nyr_cfg_is_backedge(cfg, pred, header))
      return false;
    preheader = pred;
    outside++;
  }
  if (outside != 1 || preheader >= cfg->block_count)
    return false;
  /*
   * Hoisted definitions must precede their in-loop uses in instruction
   * order, which the NYIR verifier requires besides dominance. A transform
   * that appends code (the outer vectorizer's vector loop and exit block)
   * can leave a loop whose unique outside predecessor is laid out after the
   * loop body; hoisting into it would place definitions after their uses.
   */
  if (cfg->block_start[preheader] >= cfg->block_start[header])
    return false;
  /*
   * A dedicated single-successor preheader is unnecessary for instructions
   * that licm_candidate has already proven pure and non-trapping.  Hoisting
   * into the unique outside predecessor is safe even when it also has a
   * loop-bypass edge.
   */
  *out_preheader = preheader;
  return true;
}

static size_t licm_insert_position(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                   size_t preheader) {
  size_t start = cfg->block_start[preheader];
  size_t end = cfg->block_end[preheader];
  /*
   * Conditional blocks may contain BR_IF followed by a fallback BR.  Insert
   * before the first terminator, never between the two terminators.
   */
  for (size_t i = start; i < end; ++i) {
    nyr_op_t op = f->data[i].op;
    if (op == NYIR_BR || op == NYIR_BR_IF || op == NYIR_RET)
      return i;
  }
  while (end > start && f->data[end - 1u].op == NYIR_NOP)
    --end;
  return end;
}

static bool licm_operand_invariant(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                   const int *defs, size_t preheader,
                                   size_t insert_at, int value, int value_count,
                                   const bool *loop_defined,
                                   const bool *scheduled) {
  if (value < 0)
    return value == -1;
  if (value >= value_count)
    return false;
  if (loop_defined[value])
    return scheduled[value];
  int def = defs[value];
  if (def < 0 || (size_t)def >= f->len || !cfg->inst_block)
    return false;
  size_t def_block = cfg->inst_block[def];
  if (def_block == preheader)
    return (size_t)def < insert_at;
  return nyr_cfg_dominates(cfg, def_block, preheader);
}

/*
 * Extract independent range proofs for the divisor-zero and signed-overflow
 * traps. LICM may discharge the zero-divisor risk with an explicit guard.
 */
static bool licm_division_ranges(const nyr_func_t *f,
                                 const nyr_scev_info_t *scev, const int *defs,
                                 size_t at, const nyr_inst_t *in,
                                 const nyr_value_fact_t *facts, int value_count,
                                 bool *out_nonzero,
                                 bool *out_no_signed_overflow) {
  if (!in || !facts || value_count <= 0 || in->a < 0 || in->b < 0 ||
      in->a >= value_count || in->b >= value_count)
    return false;
  nyr_range_t numerator = facts[in->a].range;
  nyr_range_t denominator = facts[in->b].range;
  nyr_scev_affine_t affine = {0};
  if ((!numerator.has_min || !numerator.has_max) &&
      nyr_scev_affine_at(f, scev, defs, in->a, at, &affine) &&
      affine.range.has_min && affine.range.has_max)
    numerator = affine.range;
  memset(&affine, 0, sizeof(affine));
  if ((!denominator.has_min || !denominator.has_max) &&
      nyr_scev_affine_at(f, scev, defs, in->b, at, &affine) &&
      affine.range.has_min && affine.range.has_max)
    denominator = affine.range;
  bool nonzero = (denominator.has_min && denominator.min > 0) ||
                 (denominator.has_max && denominator.max < 0);
  bool no_signed_overflow = (numerator.has_min && numerator.min > INT64_MIN) ||
                            (denominator.has_min && denominator.min > -1) ||
                            (denominator.has_max && denominator.max < -1);
  if (out_nonzero)
    *out_nonzero = nonzero;
  if (out_no_signed_overflow)
    *out_no_signed_overflow = no_signed_overflow;
  return true;
}

static bool
licm_division_nontrapping(const nyr_func_t *f, const nyr_scev_info_t *scev,
                          const int *defs, size_t at, const nyr_inst_t *in,
                          const nyr_value_fact_t *facts, int value_count) {
  bool nonzero = false, no_signed_overflow = false;
  return licm_division_ranges(f, scev, defs, at, in, facts, value_count,
                              &nonzero, &no_signed_overflow) &&
         nonzero && no_signed_overflow;
}

static bool licm_is_terminal_exit(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                  const bool *in_loop, size_t block) {
  if (!f || !cfg || !in_loop || block >= cfg->block_count || in_loop[block] ||
      cfg->block_start[block] >= cfg->block_end[block])
    return false;
  size_t start = cfg->block_start[block];
  size_t end = cfg->block_end[block];
  if (f->data[end - 1u].op != NYIR_RET)
    return false;
  for (size_t i = start; i < end; ++i)
    if (f->data[i].op == NYIR_BR || f->data[i].op == NYIR_BR_IF)
      return false;
  return true;
}

/*
 * A zero-divisor check at the top of a loop makes an otherwise trapping
 * invariant division safe to hoist: clone the check into a dedicated
 * preheader, then label its fallthrough so header PHIs keep the right
 * predecessor after the preheader is split.
 */
static bool licm_find_zero_division_guard(
    const nyr_func_t *f, const nyr_cfg_t *cfg, const bool *in_loop,
    const int *defs, const nyr_value_fact_t *facts, int value_count,
    const bool *loop_defined, const bool *scheduled, size_t header,
    size_t preheader, size_t div_block, int divisor, size_t division_at,
    size_t insert_at, nyr_inst_t *out_guard, size_t *out_guard_index) {
  if (!f || !cfg || !in_loop || !defs || !facts || !loop_defined ||
      !scheduled || !out_guard || !out_guard_index ||
      header >= cfg->block_count || preheader >= cfg->block_count ||
      div_block >= cfg->block_count || !in_loop[header] ||
      !in_loop[div_block] || in_loop[preheader] || divisor < 0 ||
      divisor >= value_count)
    return false;
  size_t pred_start = cfg->pred_offsets[header];
  size_t pred_end = cfg->pred_offsets[header + 1u];
  size_t succ_start = cfg->succ_offsets[preheader];
  size_t succ_end = cfg->succ_offsets[preheader + 1u];
  if (pred_end - pred_start < 1u || succ_end - succ_start != 1u ||
      cfg->succ_blocks[succ_start] != header)
    return false;

  size_t block_start = cfg->block_start[header];
  size_t block_end = cfg->block_end[header];
  for (size_t i = block_start; i < block_end; ++i) {
    const nyr_inst_t *branch = &f->data[i];
    if (branch->op != NYIR_BR_IF)
      continue;
    if (branch->a < 0 || branch->a >= value_count)
      continue;
    int condition_def = defs[branch->a];
    if (condition_def < 0 || (size_t)condition_def >= f->len)
      continue;
    size_t condition_block = cfg->inst_block[condition_def];
    if (condition_block >= cfg->block_count)
      continue;

    const nyr_inst_t *comparison = &f->data[condition_def];
    if (comparison->op != NYIR_CMP_I64 || comparison->cmp != NYIR_CMP_EQ ||
        (comparison->a != divisor && comparison->b != divisor))
      continue;
    if (in_loop[condition_block]) {
      if (condition_block != header || !loop_defined[branch->a] ||
          !scheduled[branch->a] ||
          !licm_operand_invariant(f, cfg, defs, preheader, insert_at,
                                  comparison->a, value_count, loop_defined,
                                  scheduled) ||
          !licm_operand_invariant(f, cfg, defs, preheader, insert_at,
                                  comparison->b, value_count, loop_defined,
                                  scheduled))
        continue;
    } else if (condition_block == preheader
                   ? (size_t)condition_def >= insert_at
                   : !nyr_cfg_dominates(cfg, condition_block, preheader)) {
      continue;
    }
    int zero_value = comparison->a == divisor ? comparison->b : comparison->a;
    if (zero_value < 0 || zero_value >= value_count ||
        !facts[zero_value].known_const || facts[zero_value].const_value != 0)
      continue;

    size_t panic_block = nyr_cfg_label_block(cfg, branch->imm);
    if (!licm_is_terminal_exit(f, cfg, in_loop, panic_block))
      continue;
    size_t succ_begin = cfg->succ_offsets[header];
    size_t header_succ_end = cfg->succ_offsets[header + 1u];
    if (header_succ_end - succ_begin != 2u)
      continue;
    bool found_panic_edge = false, found_division_edge = false;
    for (size_t edge = succ_begin; edge < header_succ_end; ++edge) {
      size_t successor = cfg->succ_blocks[edge];
      if (successor == panic_block) {
        found_panic_edge = true;
        continue;
      }
      size_t successor_start = cfg->block_start[successor];
      size_t successor_end = cfg->block_end[successor];
      while (successor_start < successor_end &&
             f->data[successor_start].op == NYIR_NOP)
        ++successor_start;
      if (successor_start < successor_end &&
          f->data[successor_start].op == NYIR_BR &&
          nyr_cfg_label_block(cfg, f->data[successor_start].imm) == div_block)
        found_division_edge = true;
    }
    if (!found_panic_edge || !found_division_edge)
      continue;

    bool safe_prefix = true;
    for (size_t prefix = block_start; prefix < i; ++prefix) {
      const nyr_inst_t *in = &f->data[prefix];
      if (in->op == NYIR_NOP || nyr_effective_effects(in) == NYIR_EFFECT_NONE)
        continue;
      if (in->dst < 0 || in->dst >= value_count || !loop_defined[in->dst] ||
          !scheduled[in->dst]) {
        safe_prefix = false;
        break;
      }
    }
    for (size_t prefix = cfg->block_start[div_block];
         safe_prefix && prefix < division_at; ++prefix) {
      const nyr_inst_t *in = &f->data[prefix];
      if (in->op == NYIR_NOP || nyr_effective_effects(in) == NYIR_EFFECT_NONE)
        continue;
      if (in->dst < 0 || in->dst >= value_count || !loop_defined[in->dst] ||
          !scheduled[in->dst]) {
        safe_prefix = false;
        break;
      }
    }
    if (!safe_prefix)
      continue;

    *out_guard = *branch;
    *out_guard_index = i;
    return true;
  }
  return false;
}

/*
 * A direct symbol address denotes a linker-resolved global storage slot.
 * Reading that slot cannot fault merely because a loop takes zero trips.
 * Keep this proof deliberately narrow: computed pointers and byte payload
 * accesses retain the ordinary may-trap rule.
 */
static bool licm_direct_symbol_slot_address(const nyr_func_t *f,
                                            const int *defs, int value,
                                            unsigned depth) {
  if (!f || !defs || value < 0 || value >= f->next_value || depth > 8 ||
      defs[value] < 0 || (size_t)defs[value] >= f->len)
    return false;
  const nyr_inst_t *def = &f->data[defs[value]];
  if (def->op == NYIR_ADDR_SYMBOL)
    return def->symbol && *def->symbol;
  if (def->op == NYIR_COPY)
    return licm_direct_symbol_slot_address(f, defs, def->a, depth + 1);
  return false;
}

/*
 * Set while nyr_licm_post_vectorize runs: the vectorizers have already
 * rewritten their accesses, so the address-shape restriction below no longer
 * protects anything and invariant address arithmetic (row offsets such as
 * r * M) may leave the loop.
 */
static _Thread_local bool licm_allow_address_hoist = false;

/*
 * Keep memory address expressions in the loop that owns their access. A
 * later vectorization pass can rewrite scalar accesses while depending on
 * their loop-local address shape; hoisting the scalar arithmetic first can
 * invalidate native register-home tracking for the rewritten access.
 */
static bool licm_memory_address_component(const nyr_func_t *f,
                                          const nyr_use_def_t *uses, int value,
                                          unsigned depth) {
  if (!f || !uses || value < 0 ||
      (size_t)value >= uses->value_count || depth > 12)
    return false;
  for (size_t u = uses->offsets[value]; u < uses->offsets[value + 1]; ++u) {
    size_t i = uses->users[u];
    if (i >= f->len)
      continue;
    const nyr_inst_t *user = &f->data[i];
    if (user->op == NYIR_NOP ||
        (user->a != value && user->b != value && user->c != value &&
         user->d != value && user->e != value && user->f != value))
      continue;
    if (nyr_op_has_single_memory_address(user->op) && user->a == value)
      return true;
    if (user->dst >= 0 && user->dst != value &&
        (user->op == NYIR_ADD_I64 || user->op == NYIR_SUB_I64 ||
         user->op == NYIR_SHL_I64 || user->op == NYIR_MUL_I64 ||
         user->op == NYIR_COPY) &&
        licm_memory_address_component(f, uses, user->dst, depth + 1))
      return true;
  }
  return false;
}

static bool licm_float_memory_address_component(const nyr_func_t *f,
                                          const nyr_use_def_t *uses, int value,
                                                unsigned depth) {
  if (!f || !uses || value < 0 ||
      (size_t)value >= uses->value_count || depth > 12)
    return false;
  for (size_t u = uses->offsets[value]; u < uses->offsets[value + 1]; ++u) {
    size_t i = uses->users[u];
    if (i >= f->len)
      continue;
    const nyr_inst_t *user = &f->data[i];
    if (user->op == NYIR_NOP ||
        (user->a != value && user->b != value && user->c != value &&
         user->d != value && user->e != value && user->f != value))
      continue;
    if (((user->op == NYIR_LOAD_I64 || user->op == NYIR_STORE_I64) &&
         user->scalar_class == NYIR_SCALAR_F64 && user->a == value) ||
        ((user->op == NYIR_VEC4_LOAD_F64 || user->op == NYIR_VEC4_STORE_F64 ||
          user->op == NYIR_VEC8_LOAD_F32 || user->op == NYIR_VEC8_STORE_F32) &&
         user->a == value))
      return true;
    if (user->dst >= 0 && user->dst != value &&
        (user->op == NYIR_ADD_I64 || user->op == NYIR_SUB_I64 ||
         user->op == NYIR_SHL_I64 || user->op == NYIR_MUL_I64 ||
         user->op == NYIR_COPY) &&
        licm_float_memory_address_component(f, uses, user->dst, depth + 1))
      return true;
  }
  return false;
}

static bool licm_uses_stay_in_loop(const nyr_use_def_t *uses,
                                   const nyr_func_t *f, const nyr_cfg_t *cfg,
                                   const bool *in_loop, size_t preheader,
                                   size_t insert_at, int value) {
  if (!uses || !f || !cfg || !in_loop || value < 0 ||
      (size_t)value >= uses->value_count)
    return false;
  for (size_t use = uses->offsets[value]; use < uses->offsets[value + 1];
       ++use) {
    size_t user = uses->users[use];
    if (user >= f->len || !cfg->inst_block ||
        cfg->inst_block[user] >= cfg->block_count)
      return false;
    size_t user_block = cfg->inst_block[user];
    if (in_loop[user_block])
      continue;
    if (f->data[user].op == NYIR_PHI || user_block == preheader ||
        user < insert_at || !nyr_cfg_dominates(cfg, preheader, user_block))
      return false;
  }
  return true;
}

/*
 * A full-width load whose address is `buffer + offset`, where `buffer` comes
 * from rt_tbuf_new_typed_raw(count, size) with constant arguments and the
 * offset's proven range lies inside [0, (count - 1) * size], reads inside a
 * live allocation and cannot fault, so it may be hoisted out of a loop that
 * might run zero times (cd's `px[i]` inside the `j` loop).
 * NYTRIX_NO_LICM_INBOUNDS_LOAD=1 disables it.
 */
static int licm_strip_copies(const nyr_func_t *f, const int *defs, int v) {
  for (unsigned depth = 0; depth < 16 && v >= 0 && v < f->next_value &&
                           defs[v] >= 0 && (size_t)defs[v] < f->len;
       ++depth) {
    const nyr_inst_t *in = &f->data[defs[v]];
    if (in->op != NYIR_COPY)
      break;
    v = in->a;
  }
  return v;
}

static bool licm_const_value(const nyr_func_t *f, const int *defs, int v,
                             int64_t *out) {
  v = licm_strip_copies(f, defs, v);
  if (v < 0 || v >= f->next_value || defs[v] < 0 || (size_t)defs[v] >= f->len)
    return false;
  const nyr_inst_t *in = &f->data[defs[v]];
  if (in->op != NYIR_CONST_I64)
    return false;
  *out = in->imm;
  return true;
}

static bool licm_load_in_bounds(const nyr_func_t *f, const int *defs,
                                const nyr_value_fact_t *facts,
                                const nyr_scev_info_t *scev, size_t at,
                                const nyr_inst_t *load) {
  /*
   * A load of width w in {1, 2, 4, 8} at `base` (offset 0) or `base + off`
   * into a constant-sized allocation with proven offset in [0, total - w]
   * cannot fault even on zero-trip loops.
   * NYTRIX_NO_LICM_INBOUNDS_EXT=1 restores 8-byte add-only matching.
   */
  static int no_inbounds_ext = -1;
  if (no_inbounds_ext < 0) {
    const char *env = getenv("NYTRIX_NO_LICM_INBOUNDS_EXT");
    no_inbounds_ext = env && *env && strcmp(env, "0") != 0;
  }
  if (!f || !defs || !facts || !load || load->op != NYIR_LOAD_I64 ||
      getenv("NYTRIX_NO_LICM_INBOUNDS_LOAD"))
    return false;
  int64_t width = (load->flags & NYIR_INST_F_MEM_BYTE)  ? 1
                  : (load->flags & NYIR_INST_F_MEM_U16) ? 2
                  : (load->flags & NYIR_INST_F_MEM_I32) ? 4
                                                        : 8;
  if (no_inbounds_ext && width != 8)
    return false;
  int addr = licm_strip_copies(f, defs, load->a);
  if (addr < 0 || addr >= f->next_value || defs[addr] < 0 ||
      (size_t)defs[addr] >= f->len)
    return false;
  const nyr_inst_t *add = &f->data[defs[addr]];
  bool direct_zero = !no_inbounds_ext && add->op != NYIR_ADD_I64;
  if (add->op != NYIR_ADD_I64 && !direct_zero)
    return false;
  int side_limit = direct_zero ? 1 : 2;
  for (int side = 0; side < side_limit; ++side) {
    int base = direct_zero
                   ? addr
                   : licm_strip_copies(f, defs, side ? add->b : add->a);
    int off = direct_zero ? -1 : (side ? add->a : add->b);
    if (base < 0 || base >= f->next_value || defs[base] < 0 ||
        (size_t)defs[base] >= f->len ||
        (!direct_zero && (off < 0 || off >= f->next_value)))
      continue;
    const nyr_inst_t *alloc = &f->data[defs[base]];
    int64_t total_bytes = 0;
    if (alloc->op == NYIR_ALLOCA) {
      if (alloc->imm < width || alloc->imm > (INT64_C(1) << 31))
        continue;
      total_bytes = alloc->imm;
    } else if (alloc->op == NYIR_CALL && alloc->symbol) {
      if (strcmp(alloc->symbol, "rt_tbuf_new_typed_raw") == 0 ||
          strcmp(alloc->symbol, "calloc") == 0) {
        int64_t count = 0, size = 0;
        if (!licm_const_value(f, defs, alloc->a, &count) ||
            !licm_const_value(f, defs, alloc->b, &size) || count <= 0 ||
            size <= 0 || count > (INT64_C(1) << 31) / size)
          continue;
        total_bytes = count * size;
      } else if (strcmp(alloc->symbol, "malloc") == 0 ||
                 strcmp(alloc->symbol, "rt_tbuf_new_raw") == 0 ||
                 (!no_inbounds_ext &&
                  (strcmp(alloc->symbol, "rt_malloc_i64") == 0 ||
                   strcmp(alloc->symbol, "rt_malloc_raw_i64") == 0))) {
        if (!licm_const_value(f, defs, alloc->a, &total_bytes) ||
            total_bytes < width || total_bytes > (INT64_C(1) << 31))
          continue;
      } else {
        continue;
      }
    } else {
      continue;
    }
    if (total_bytes < width)
      continue;
    if (direct_zero)
      return true;
    nyr_range_t r = facts[off].range;
    nyr_scev_affine_t affine;
    if (scev && nyr_scev_affine_at(f, scev, defs, off, at, &affine)) {
      /*
       * Value facts can be loose across loop PHIs; SCEV is exact here.
       */
      const nyr_range_t *ar = &affine.range;
      if (ar->has_min && (!r.has_min || ar->min > r.min)) {
        r.has_min = true;
        r.min = ar->min;
      }
      if (ar->has_max && (!r.has_max || ar->max < r.max)) {
        r.has_max = true;
        r.max = ar->max;
      }
    }
    if (r.has_min && r.has_max && r.min >= 0 && r.max <= total_bytes - width)
      return true;
  }
  return false;
}

static int licm_find_alloca_root(const nyr_func_t *f, const int *defs, int v,
                                 int depth) {
  if (depth > 16 || v < 0 || v >= f->next_value || defs[v] < 0)
    return -1;
  const nyr_inst_t *d = &f->data[defs[v]];
  if (d->op == NYIR_ALLOCA)
    return v;
  if (d->op == NYIR_COPY || d->op == NYIR_SUB_I64)
    return licm_find_alloca_root(f, defs, d->a, depth + 1);
  if (d->op == NYIR_ADD_I64) {
    int la = licm_find_alloca_root(f, defs, d->a, depth + 1);
    int lb = licm_find_alloca_root(f, defs, d->b, depth + 1);
    if (la >= 0 && lb < 0)
      return la;
    if (lb >= 0 && la < 0)
      return lb;
  }
  return -1;
}

/*
 * A non-escaping local ALLOCA with zero in-loop stores/memsets is loop-invariant to loads.
 */
static bool licm_load_unwritten_local_alloca(const nyr_func_t *f,
                                             const nyr_cfg_t *cfg,
                                             const int *defs,
                                             const nyr_use_def_t *uses,
                                             const bool *in_loop,
                                             const nyr_inst_t *load) {
  if (!f || !cfg || !defs || !uses || !in_loop || !load ||
      load->op != NYIR_LOAD_I64 || load->a < 0)
    return false;
  int base = licm_find_alloca_root(f, defs, load->a, 0);
  if (base < 0 || base >= f->next_value || defs[base] < 0 ||
      in_loop[cfg->inst_block[(size_t)defs[base]]])
    return false;
  size_t nv = (size_t)f->next_value;
  if (nv == 0 || nv > 65536)
    return false;
  bool *visited = calloc(nv, sizeof(bool));
  int *queue = malloc(nv * sizeof(int));
  if (!visited || !queue) {
    free(visited);
    free(queue);
    return false;
  }
  size_t qh = 0, qt = 0;
  visited[base] = true;
  queue[qt++] = base;
  bool safe = true;
  while (qh < qt && safe) {
    int v = queue[qh++];
    if ((size_t)v >= uses->value_count) {
      safe = false;
      break;
    }
    for (size_t u = uses->offsets[v]; u < uses->offsets[v + 1]; ++u) {
      size_t idx = uses->users[u];
      if (idx >= f->len)
        continue;
      const nyr_inst_t *use = &f->data[idx];
      if (use->op == NYIR_NOP)
        continue;
      if (use->op == NYIR_COPY || use->op == NYIR_ADD_I64 ||
          (use->op == NYIR_SUB_I64 && use->a == v && use->b != v)) {
        if (use->dst < 0 || (size_t)use->dst >= nv) {
          safe = false;
          break;
        }
        if (!visited[use->dst]) {
          visited[use->dst] = true;
          queue[qt++] = use->dst;
        }
        continue;
      }
      if (use->op == NYIR_BOUNDS_CHECK && use->a == v && use->b != v &&
          use->c != v)
        continue;
      if ((use->op == NYIR_LOAD_I64 || use->op == NYIR_VEC4_LOAD_F64 ||
           use->op == NYIR_VEC8_LOAD_F32 || use->op == NYIR_VEC4_LOAD_I64 ||
           use->op == NYIR_VEC8_LOAD_I64) &&
          use->a == v && use->b != v)
        continue;
      if ((use->op == NYIR_STORE_I64 || use->op == NYIR_VEC4_STORE_F64 ||
           use->op == NYIR_VEC8_STORE_F32 || use->op == NYIR_VEC4_STORE_I64 ||
           use->op == NYIR_VEC8_STORE_I64) &&
          use->a == v && use->b != v) {
        if (in_loop[cfg->inst_block[idx]]) {
          safe = false;
          break;
        }
        continue;
      }
      if (use->op == NYIR_CALL && use->symbol &&
          (strcmp(use->symbol, "rt_memset") == 0 ||
           strcmp(use->symbol, "rt_memset_raw") == 0) &&
          use->a == v && use->b != v && use->c != v &&
          !in_loop[cfg->inst_block[idx]])
        continue;
      safe = false;
      break;
    }
  }
  free(visited);
  free(queue);
  return safe;
}

static bool licm_candidate(
    const nyr_func_t *f, const nyr_scev_info_t *scev, const int *defs,
    size_t at, const nyr_inst_t *in, bool loop_writes_memory,
    bool stable_managed_read, bool trap_equivalent_read,
    const nyr_value_fact_t *facts, const bool *stored_local, size_t local_count,
    const bool *addr_taken_local, int value_count, const bool *loop_defined,
    const bool *scheduled, const nyr_use_def_t *uses, const nyr_cfg_t *cfg,
    const bool *in_loop, size_t header, size_t preheader, size_t insert_at,
    nyr_inst_t *out_guard, size_t *out_guard_index) {
  if (!in)
    return false;
  if (out_guard)
    memset(out_guard, 0, sizeof(*out_guard));
  if (out_guard_index)
    *out_guard_index = SIZE_MAX;
  /*
   * Division can trap; require range proof or a cloned zero-divisor guard.
   */
  bool division_nontrapping =
      (in->op == NYIR_DIV_I64 || in->op == NYIR_MOD_I64) &&
      licm_division_nontrapping(f, scev, defs, at, in, facts, value_count);
  bool guarded_division = false;
  if ((in->op == NYIR_DIV_I64 || in->op == NYIR_MOD_I64) &&
      !division_nontrapping && out_guard && out_guard_index) {
    bool nonzero = false, no_signed_overflow = false;
    if (licm_division_ranges(f, scev, defs, at, in, facts, value_count,
                             &nonzero, &no_signed_overflow) &&
        !nonzero && no_signed_overflow) {
      size_t div_block = at < f->len ? cfg->inst_block[at] : SIZE_MAX;
      guarded_division = licm_find_zero_division_guard(
          f, cfg, in_loop, defs, facts, value_count, loop_defined, scheduled,
          header, preheader, div_block, in->b, at, insert_at, out_guard,
          out_guard_index);
    }
  }
  if ((in->op == NYIR_DIV_I64 || in->op == NYIR_MOD_I64) &&
      !division_nontrapping && !guarded_division) {
    if (nyr_licm_trace_enabled())
      ny_dbg_heuristic_event(
          "LICM",
          "reject invariant @%zu op=%d dst=v%d: divisor-zero or "
          "signed-overflow trap is not disproven",
          at, (int)in->op, in->dst);
    return false;
  }
  if (in->op == NYIR_BOUNDS_CHECK) {
    if (!trap_equivalent_read)
      return false;
    const int inputs[] = {in->a, in->b, in->c};
    for (size_t k = 0; k < sizeof(inputs) / sizeof(inputs[0]); ++k)
      if (!licm_operand_invariant(f, cfg, defs, preheader, insert_at, inputs[k],
                                  value_count, loop_defined, scheduled))
        return false;
    return true;
  }
  if (in->dst < 0)
    return false;
  /*
   * Hoisting a definition into the loop preheader is invalid when any use
   * remains on a path that reaches that preheader (for example, a dispatch
   * comparison before a loop selected as the hoist target).
   */
  if (!licm_uses_stay_in_loop(uses, f, cfg, in_loop, preheader, insert_at,
                              in->dst))
    return false;
  unsigned effects = nyr_effective_effects(in);
  bool direct_symbol_slot_read =
      in->op == NYIR_LOAD_I64 &&
      !(in->flags &
        (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 | NYIR_INST_F_MEM_I32)) &&
      licm_direct_symbol_slot_address(f, defs, in->a, 0);
  const unsigned forbidden =
      NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_WRITE_LOCAL | NYIR_EFFECT_CONTROL |
      NYIR_EFFECT_VOLATILE | NYIR_EFFECT_ALLOCATION |
      NYIR_EFFECT_UNKNOWN_SIDE_EFFECT | NYIR_EFFECT_IO | NYIR_EFFECT_THREAD |
      NYIR_EFFECT_FFI | NYIR_EFFECT_FENV;
  if (effects & forbidden)
    return false;
  if ((effects & NYIR_EFFECT_MAY_TRAP) && !trap_equivalent_read &&
      !division_nontrapping && !guarded_division && !direct_symbol_slot_read)
    return false;
  if (trap_equivalent_read && in->op == NYIR_CALL &&
      !(effects & NYIR_EFFECT_READ_MEMORY))
    return false;
  if ((effects & NYIR_EFFECT_READ_MEMORY) && loop_writes_memory &&
      !stable_managed_read)
    return false;
  if (in->op == NYIR_CALL) {
    unsigned allowed = NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY;
    if (trap_equivalent_read)
      allowed |= NYIR_EFFECT_MAY_TRAP;
    if ((effects & ~allowed) != 0)
      return false;
  }
  switch (in->op) {
  case NYIR_LABEL:
  case NYIR_PHI:
  case NYIR_BR:
  case NYIR_BR_IF:
  case NYIR_RET:
  case NYIR_STORE_I64:
  case NYIR_ADDR_LOCAL:
  case NYIR_STORE_LOCAL:
    return false;
  default:
    break;
  }
  if (in->op == NYIR_LOAD_LOCAL && in->imm >= 0 &&
      (size_t)in->imm < local_count &&
      ((stored_local && stored_local[in->imm]) ||
       (addr_taken_local && addr_taken_local[in->imm])))
    return false;
  if (!licm_allow_address_hoist && !getenv("NYTRIX_LICM_HOLD_ADDR") &&
      (((in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64) &&
        in->dst >= 0 &&
        licm_memory_address_component(f, uses, in->dst, 0) &&
        !(in->flags & NYIR_INST_F_AFFINE_ADDR_BASE)) ||
       (in->op == NYIR_SHL_I64 && in->dst >= 0 &&
        licm_float_memory_address_component(f, uses, in->dst, 0) &&
        !(in->flags & NYIR_INST_F_AFFINE_ADDR_BASE))))
    return false;
  const int inputs[] = {in->a, in->b, in->c, in->d, in->e, in->f};
  for (size_t k = 0; k < sizeof(inputs) / sizeof(inputs[0]); ++k)
    if (!licm_operand_invariant(f, cfg, defs, preheader, insert_at, inputs[k],
                                value_count, loop_defined, scheduled))
      return false;
  for (size_t k = 0; k < in->extra_args_len; ++k)
    if (!licm_operand_invariant(f, cfg, defs, preheader, insert_at,
                                in->extra_args[k], value_count, loop_defined,
                                scheduled))
      return false;
  return true;
}

/*
 * A read-only helper that may fault on an invalid raw pointer can be moved
 * into the preheader only when doing so is trap-equivalent. A call in the
 * header executes on initial entry even for a zero-trip loop, provided the
 * preheader has no bypass edge. Other in-loop reads require a statically
 * positive trip count and dominance of the latch and every non-header exit.
 */
static bool licm_trap_equivalent_read(const nyr_cfg_t *cfg, const bool *in_loop,
                                      size_t header, size_t latch,
                                      size_t preheader, size_t call_block,
                                      bool is_call, bool positive_trip) {
  if (!cfg || !in_loop || header >= cfg->block_count ||
      latch >= cfg->block_count || preheader >= cfg->block_count ||
      call_block >= cfg->block_count)
    return false;
  /*
   * A call in the header executes on initial entry even for a zero-trip
   * loop. Hoist it only through a dedicated preheader, so no bypass path
   * gains a new trapping operation.
   */
  if (is_call && call_block == header) {
    size_t begin = cfg->succ_offsets[preheader];
    size_t end = cfg->succ_offsets[preheader + 1u];
    return end == begin + 1u && cfg->succ_blocks[begin] == header;
  }
  if (!positive_trip || !nyr_cfg_dominates(cfg, call_block, latch))
    return false;
  for (size_t block = 0; block < cfg->block_count; ++block) {
    if (!in_loop[block] || block == header)
      continue;
    for (size_t e = cfg->succ_offsets[block]; e < cfg->succ_offsets[block + 1];
         ++e) {
      size_t succ = cfg->succ_blocks[e];
      if (!in_loop[succ] && !nyr_cfg_dominates(cfg, call_block, block))
        return false;
    }
  }
  return true;
}

/*
 * A typed allocation returns the payload immediately after its four-word
 * header: magic at -32, count at -24, stride at -16, capacity at -8.
 * Unlike a general tbuf handle, this pointer is not registered, and the
 * elem-8 direct-pointer/index helpers may take their fallback path.  They
 * are therefore NOT generic read-only LICM calls: index can trap, perform
 * dynamic conversions and read mutable elements, while direct pointer
 * lookup observes forwarding/registration state.  The only new read proof
 * here is the typed buffer's count word, guarded by its exact allocation.
 */
static bool licm_tbuf_typed_bytes(const nyr_func_t *f, const int *defs,
                                  int base, int64_t *bytes) {
  if (!f || !defs || !bytes)
    return false;
  base = licm_strip_copies(f, defs, base);
  if (base < 0 || base >= f->next_value || defs[base] < 0 ||
      (size_t)defs[base] >= f->len)
    return false;
  const nyr_inst_t *alloc = &f->data[defs[base]];
  if (alloc->op != NYIR_CALL || !alloc->symbol ||
      strcmp(alloc->symbol, "rt_tbuf_new_typed_raw") != 0)
    return false;
  int64_t count = 0, stride = 0;
  if (!licm_const_value(f, defs, alloc->a, &count) ||
      !licm_const_value(f, defs, alloc->b, &stride) || stride != 8 ||
      count <= 0 || count > (INT64_C(1) << 27))
    return false;
  *bytes = count * 8;
  return true;
}

static bool licm_tbuf_header_base(const nyr_func_t *f, const int *defs,
                                  const nyr_inst_t *load, int *base) {
  if (!f || !defs || !load || !base || load->op != NYIR_LOAD_I64 ||
      (load->flags & (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 |
                      NYIR_INST_F_MEM_I32 | NYIR_INST_F_MEM_VOLATILE |
                      NYIR_INST_F_MEM_SEG_FS | NYIR_INST_F_MEM_SEG_GS)))
    return false;
  int addr = licm_strip_copies(f, defs, load->a);
  if (addr < 0 || addr >= f->next_value || defs[addr] < 0 ||
      (size_t)defs[addr] >= f->len)
    return false;
  const nyr_inst_t *add = &f->data[defs[addr]];
  if (add->op != NYIR_ADD_I64)
    return false;
  for (int side = 0; side < 2; ++side) {
    int64_t offset = 0;
    int candidate = licm_strip_copies(f, defs, side ? add->b : add->a);
    if (licm_const_value(f, defs, side ? add->a : add->b, &offset) &&
        offset == -24) {
      int64_t bytes = 0;
      if (licm_tbuf_typed_bytes(f, defs, candidate, &bytes)) {
        *base = candidate;
        return true;
      }
    }
  }
  return false;
}

/*
 * Prove each allowed store stays within the payload.  A merely nonnegative
 * offset is not enough: a large/wrapping offset could reach data[-24], and
 * a store via another pointer might alias that header.  Require the exact
 * allocation root and a full in-bounds range for the store width.
 */
static bool licm_tbuf_payload_store(const nyr_func_t *f,
                                    const nyr_value_fact_t *facts,
                                    const int *defs, const nyr_inst_t *store,
                                    int base, int64_t bytes) {
  if (!f || !facts || !defs || !store || store->op != NYIR_STORE_I64 ||
      (store->flags & (NYIR_INST_F_MEM_VOLATILE |
                       NYIR_INST_F_MEM_SEG_FS | NYIR_INST_F_MEM_SEG_GS |
                       NYIR_INST_F_MEM_NONTEMPORAL)))
    return false;
  int64_t width = (store->flags & NYIR_INST_F_MEM_BYTE)  ? 1
                  : (store->flags & NYIR_INST_F_MEM_U16) ? 2
                  : (store->flags & NYIR_INST_F_MEM_I32) ? 4
                                                          : 8;
  if (bytes < width)
    return false;
  int addr = licm_strip_copies(f, defs, store->a);
  if (addr == base)
    return true;
  if (addr < 0 || addr >= f->next_value || defs[addr] < 0 ||
      (size_t)defs[addr] >= f->len)
    return false;
  const nyr_inst_t *add = &f->data[defs[addr]];
  if (add->op != NYIR_ADD_I64)
    return false;
  for (int side = 0; side < 2; ++side) {
    if (licm_strip_copies(f, defs, side ? add->b : add->a) != base)
      continue;
    int off = side ? add->a : add->b;
    if (off < 0 || off >= f->next_value)
      continue;
    int64_t constant = 0;
    if (licm_const_value(f, defs, off, &constant)) {
      if (constant >= 0 && constant <= bytes - width)
        return true;
    } else if (facts[off].range.has_min && facts[off].range.has_max &&
               facts[off].range.min >= 0 &&
               facts[off].range.max <= bytes - width) {
      return true;
    }
  }
  return false;
}

/*
 * Only permit a trapping header load to move earlier in its first block if
 * no earlier operation can trap, write, or otherwise be externally observed.
 */
static bool licm_tbuf_header_prefix_safe(const nyr_func_t *f,
                                         const nyr_cfg_t *cfg, size_t block,
                                         size_t at) {
  if (!f || !cfg || block >= cfg->block_count ||
      at >= cfg->block_end[block])
    return false;
  for (size_t i = cfg->block_start[block]; i < at; ++i) {
    if (f->data[i].op == NYIR_LABEL || f->data[i].op == NYIR_PHI)
      continue;
    unsigned effects = nyr_effective_effects(&f->data[i]);
    if (effects & ~(NYIR_EFFECT_READ_LOCAL))
      return false;
  }
  return true;
}

/*
 * The header count at data[-24] is stable across known payload stores.
 */
static bool licm_tbuf_len_header_stable(const nyr_func_t *f,
                                        const nyr_cfg_t *cfg,
                                        const bool *in_loop,
                                        const nyr_value_fact_t *facts,
                                        const int *defs, int base) {
  if (!f || !cfg || !in_loop || !facts || !defs || base < 0)
    return false;
  int64_t bytes = 0;
  base = licm_strip_copies(f, defs, base);
  if (!licm_tbuf_typed_bytes(f, defs, base, &bytes))
    return false;
  for (size_t block = 0; block < cfg->block_count; ++block) {
    if (!in_loop[block])
      continue;
    for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      unsigned effects = nyr_effective_effects(in);
      if (in->op == NYIR_CALL && licm_readonly_len_call(in))
        continue;
      if (effects & (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_IO |
                     NYIR_EFFECT_THREAD | NYIR_EFFECT_FFI |
                     NYIR_EFFECT_UNKNOWN_SIDE_EFFECT | NYIR_EFFECT_VOLATILE |
                     NYIR_EFFECT_ALLOCATION)) {
        if (in->op != NYIR_STORE_I64 ||
            !licm_tbuf_payload_store(f, facts, defs, in, base, bytes) ||
            (effects & ~(NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP)))
          return false;
      }
    }
  }
  return true;
}

static bool licm_grow_moves(nyr_licm_move_t **moves, size_t *cap, size_t need) {
  if (need <= *cap)
    return true;
  size_t next = *cap ? *cap * 2u : 16u;
  while (next < need) {
    if (next > SIZE_MAX / 2u)
      return false;
    next *= 2u;
  }
  if (next > SIZE_MAX / sizeof(**moves))
    return false;
  nyr_licm_move_t *grown = realloc(*moves, next * sizeof(*grown));
  if (!grown)
    return false;
  *moves = grown;
  *cap = next;
  return true;
}
/*
 * A loop instruction may be visited before its invariant operand when CFG
 * block order differs from dominance order. Emit selected instructions in
 * dependency order so moving them cannot invert an SSA definition and use.
 */
static bool licm_order_moves(nyr_licm_move_t *moves, size_t move_count) {
  if (!moves || move_count < 2)
    return true;
  if (move_count > SIZE_MAX / sizeof(bool) ||
      move_count > SIZE_MAX / sizeof(size_t) ||
      move_count > SIZE_MAX / sizeof(*moves)) {
    return false;
  }
  bool *done = calloc(move_count, sizeof(*done));
  size_t *order = malloc(move_count * sizeof(*order));
  nyr_licm_move_t *ordered = malloc(move_count * sizeof(*ordered));
  if (!done || !order || !ordered) {
    free(done);
    free(order);
    free(ordered);
    return false;
  }
  for (size_t out = 0; out < move_count; ++out) {
    size_t pick = SIZE_MAX;
    for (size_t i = 0; i < move_count; ++i) {
      if (done[i])
        continue;
      bool ready = true;
      if (moves[i].is_continuation_label) {
        for (size_t dep = 0; dep < i; ++dep)
          if (moves[dep].is_guard && !done[dep]) {
            ready = false;
            break;
          }
      }
      const int inputs[] = {moves[i].inst.a, moves[i].inst.b, moves[i].inst.c,
                            moves[i].inst.d, moves[i].inst.e, moves[i].inst.f};
      for (size_t k = 0; k < sizeof(inputs) / sizeof(inputs[0]); ++k) {
        if (inputs[k] < 0)
          continue;
        for (size_t dep = 0; dep < move_count; ++dep) {
          if (moves[dep].inst.dst == inputs[k] && !done[dep]) {
            ready = false;
            break;
          }
        }
        if (!ready)
          break;
      }
      if (ready) {
        for (size_t k = 0; k < moves[i].inst.extra_args_len; ++k) {
          int input = moves[i].inst.extra_args[k];
          for (size_t dep = 0; dep < move_count; ++dep) {
            if (moves[dep].inst.dst == input && !done[dep]) {
              ready = false;
              break;
            }
          }
          if (!ready)
            break;
        }
      }

      if (ready) {
        pick = i;
        break;
      }
    }
    if (pick == SIZE_MAX) {
      free(done);
      free(order);
      free(ordered);
      return false;
    }
    order[out] = pick;
    done[pick] = true;
  }
  for (size_t i = 0; i < move_count; ++i)
    ordered[i] = moves[order[i]];
  memcpy(moves, ordered, move_count * sizeof(*moves));
  free(done);
  free(order);
  free(ordered);
  return true;
}

/*
 * Stable topological ordering: the smallest original ready index wins, just
 * like the legacy scan. Guard batches retain the old ordering machinery.
 */
static bool licm_order_plain_moves(nyr_licm_move_t *moves, size_t count,
                                   size_t value_count) {
  if (count < 2)
    return true;
  size_t edges_cap = 0;
  for (size_t i = 0; i < count; ++i) {
    if (moves[i].is_guard || moves[i].is_continuation_label)
      return licm_order_moves(moves, count);
    if (moves[i].inst.extra_args_len > SIZE_MAX - 6 ||
        edges_cap > SIZE_MAX - 6 - moves[i].inst.extra_args_len)
      return false;
    edges_cap += 6 + moves[i].inst.extra_args_len;
  }
  if (count > SIZE_MAX / sizeof(*moves) ||
      count > SIZE_MAX / sizeof(size_t) ||
      value_count > SIZE_MAX / sizeof(size_t) ||
      edges_cap > SIZE_MAX / sizeof(size_t))
    return false;
  size_t *def = malloc(value_count * sizeof(*def));
  size_t *head = malloc(count * sizeof(*head));
  size_t *degree = calloc(count, sizeof(*degree));
  size_t *to = malloc(edges_cap * sizeof(*to));
  size_t *next = malloc(edges_cap * sizeof(*next));
  size_t *heap = malloc(count * sizeof(*heap));
  nyr_licm_move_t *ordered = malloc(count * sizeof(*ordered));
  bool ok = false;
  if (!def || !head || !degree || !to || !next || !heap || !ordered)
    goto out;
  for (size_t v = 0; v < value_count; ++v)
    def[v] = SIZE_MAX;
  for (size_t i = 0; i < count; ++i) {
    head[i] = SIZE_MAX;
    int v = moves[i].inst.dst;
    if (v < 0 || (size_t)v >= value_count || def[v] != SIZE_MAX) {
      ok = licm_order_moves(moves, count);
      goto out;
    }
    def[v] = i;
  }
  size_t edge_count = 0, ready = 0;
  for (size_t i = 0; i < count; ++i) {
    const nyr_inst_t *in = &moves[i].inst;
    const int args[] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < 6 + in->extra_args_len; ++k) {
      int v = k < 6 ? args[k] : in->extra_args[k - 6];
      if (v < 0 || (size_t)v >= value_count || def[v] == SIZE_MAX)
        continue;
      size_t d = def[v];
      to[edge_count] = i;
      next[edge_count] = head[d];
      head[d] = edge_count++;
      ++degree[i];
    }
    if (!degree[i])
      heap[ready++] = i; /* appended in sorted order: already a minheap */
  }
  size_t emitted = 0;
  while (ready) {
    size_t pick = heap[0], tail = heap[--ready], at = 0;
    while (at < ready / 2) {
      size_t child = 2 * at + 1;
      if (child + 1 < ready && heap[child + 1] < heap[child])
        ++child;
      if (tail <= heap[child])
        break;
      heap[at] = heap[child];
      at = child;
    }
    if (ready)
      heap[at] = tail;
    ordered[emitted++] = moves[pick];
    for (size_t e = head[pick]; e != SIZE_MAX; e = next[e]) {
      size_t v = to[e];
      if (--degree[v])
        continue;
      size_t k = ready++;
      while (k && heap[(k - 1) / 2] > v) {
        heap[k] = heap[(k - 1) / 2];
        k = (k - 1) / 2;
      }
      heap[k] = v;
    }
  }
  ok = emitted == count;
  if (ok)
    memcpy(moves, ordered, count * sizeof(*moves));
out:
  free(def);
  free(head);
  free(degree);
  free(to);
  free(next);
  free(heap);
  free(ordered);
  return ok;
}

/*
 * Hoist one natural loop's currently provable invariants.  Returning after a
 * single CFG mutation lets the caller rebuild dominance/topology before
 * considering another loop, so nested/adjacent loops never consume stale
 * block or instruction indices.
 *
 * Whole-function analyses LICM consults for every loop. They describe the
 * function as it stands, and licm_hoist_one mutates the function only right
 * before it returns, so one copy serves every loop of a call. Rebuilding
 * them per loop made LICM quadratic in the loop count (3 s of a large UI
 * compile).
 */
typedef struct licm_shared_t {
  bool ready, failed;
  nyr_use_def_t uses;
  nyr_value_fact_t *facts;
  int *defs;
  /*
   * Per-loop scratch flags, allocated once per round and kept all-false
   * between loops: every flag a loop sets is indexed from one of its own
   * instructions, so licm_scratch_reset clears exactly those. Allocating
   * and zeroing five function-sized arrays per loop was O(loops * size).
   */
  bool scratch_ready, scratch_failed;
  size_t local_count;
  bool *stored, *addr, *loop_def, *sched, *sel;
} licm_shared_t;

static bool licm_shared_get(nyr_func_t *f, licm_shared_t *sh) {
  if (sh->ready)
    return !sh->failed;
  sh->ready = true;
  sh->facts = calloc((size_t)f->next_value, sizeof(*sh->facts));
  sh->defs = malloc((size_t)f->next_value * sizeof(*sh->defs));
  if (!sh->facts || !sh->defs || !nyr_build_use_def(f, &sh->uses) ||
      !nyr_analyze_values(f, sh->facts, (size_t)f->next_value, NULL, 0)) {
    sh->failed = true;
    return false;
  }
  for (int v = 0; v < f->next_value; ++v)
    sh->defs[v] = -1;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].dst >= 0 && f->data[i].dst < f->next_value)
      sh->defs[f->data[i].dst] = (int)i;
  return true;
}

static bool licm_scratch_get(nyr_func_t *f, licm_shared_t *sh) {
  if (sh->scratch_ready)
    return !sh->scratch_failed;
  sh->scratch_ready = true;
  sh->local_count = nyr_max_local(f);
  size_t lc = sh->local_count ? sh->local_count : 1;
  size_t vc = f->next_value > 0 ? (size_t)f->next_value : 1;
  sh->stored = calloc(lc, sizeof(bool));
  sh->addr = calloc(lc, sizeof(bool));
  sh->loop_def = calloc(vc, sizeof(bool));
  sh->sched = calloc(vc, sizeof(bool));
  sh->sel = calloc(f->len ? f->len : 1, sizeof(bool));
  sh->scratch_failed =
      !sh->stored || !sh->addr || !sh->loop_def || !sh->sched || !sh->sel;
  return !sh->scratch_failed;
}

static void licm_scratch_reset(const nyr_func_t *f, const nyr_cfg_t *cfg,
                               const bool *in_loop, licm_shared_t *sh) {
  if (!sh->scratch_ready || sh->scratch_failed || !in_loop)
    return;
  for (size_t block = 0; block < cfg->block_count; ++block) {
    if (!in_loop[block])
      continue;
    for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if ((in->op == NYIR_STORE_LOCAL || in->op == NYIR_ADDR_LOCAL) &&
          in->imm >= 0 && (size_t)in->imm < sh->local_count) {
        sh->stored[in->imm] = false;
        sh->addr[in->imm] = false;
      }
      if (in->dst >= 0 && in->dst < f->next_value) {
        sh->loop_def[in->dst] = false;
        sh->sched[in->dst] = false;
      }
      sh->sel[i] = false;
    }
  }
}

static void licm_shared_free(licm_shared_t *sh) {
  free(sh->stored);
  free(sh->addr);
  free(sh->loop_def);
  free(sh->sched);
  free(sh->sel);
  free(sh->facts);
  free(sh->defs);
  nyr_use_def_free(&sh->uses);
  *sh = (licm_shared_t){0};
}

static bool licm_hoist_one(nyr_func_t *f, bool *changed) {
  if (changed)
    *changed = false;
  nyr_cfg_t cfg = {0};
  nyr_scev_info_t scev = {0};
  bool scev_ready = false;
  if (!nyr_cfg_build(f, &cfg)) {
    nyr_cfg_free(&cfg);
    nyr_scev_free(&scev);
    return false;
  }
  licm_shared_t shared = {0};
  bool *in_loop = calloc(cfg.block_count, sizeof(*in_loop));
  if (!in_loop) {
    licm_shared_free(&shared);
  nyr_cfg_free(&cfg);
    nyr_scev_free(&scev);
    return false;
  }

  for (size_t header = 0; header < cfg.block_count; ++header) {
    size_t latch = SIZE_MAX;
    size_t latch_count = 0;
    memset(in_loop, 0, cfg.block_count * sizeof(*in_loop));
    for (size_t p = cfg.pred_offsets[header]; p < cfg.pred_offsets[header + 1];
         ++p) {
      size_t lp = cfg.pred_blocks[p];
      if (!nyr_cfg_is_backedge(&cfg, lp, header))
        continue;
      if (latch_count == 0) {
        if (!nyr_cfg_natural_loop_blocks(&cfg, lp, header, in_loop,
                                         cfg.block_count))
          continue;
        latch = lp;
        latch_count = 1;
      } else {
        bool *tmp = calloc(cfg.block_count, sizeof(*tmp));
        if (!tmp) {
          free(in_loop);
          licm_shared_free(&shared);
          nyr_cfg_free(&cfg);
          nyr_scev_free(&scev);
          return false;
        }
        if (nyr_cfg_natural_loop_blocks(&cfg, lp, header, tmp,
                                        cfg.block_count)) {
          for (size_t b = 0; b < cfg.block_count; ++b)
            in_loop[b] |= tmp[b];
          latch_count++;
        }
        free(tmp);
      }
    }
    if (latch_count == 0)
      continue;
    {
      size_t preheader = SIZE_MAX;
      if (!licm_find_preheader(&cfg, in_loop, header, &preheader)) {
        if (nyr_licm_trace_enabled())
          ny_dbg_heuristic_event(
              "LICM",
              "reject loop header=b%zu latch=b%zu: expected exactly one "
              "outside predecessor for a safe hoist target",
              header, latch);
        continue;
      }
      size_t preheader_insert_at = licm_insert_position(f, &cfg, preheader);

      /*
       * Keep the call/raw-memory barrier unless the loop's only call is the
       * audited rt_len read and all explicit memory operations are loads.
       */
      bool loop_has_call = false, loop_has_memory_access = false;
      bool loop_has_memory_write = false, loop_calls_only_len = true;
      bool loop_calls_only_tbuf_len = true;
      bool loop_has_hot_poll = false;
      bool readonly_tbuf_enabled = licm_readonly_tbuf_enabled();
      for (size_t block = 0; block < cfg.block_count; ++block) {
        if (!in_loop[block])
          continue;
        for (size_t i = cfg.block_start[block]; i < cfg.block_end[block]; ++i) {
          const nyr_inst_t *in = &f->data[i];
          if (in->op == NYIR_CALL) {
            loop_has_call = true;
            loop_calls_only_len &= licm_readonly_len_call(in);
            loop_calls_only_tbuf_len &=
                in->symbol && strcmp(in->symbol, "rt_tbuf_len_raw") == 0;
            if (!loop_has_hot_poll && in->symbol) {
              const char *no_hb = getenv("NYTRIX_NO_HOT_LICM_BARRIER");
              if (!(no_hb && *no_hb && strcmp(no_hb, "0") != 0)) {
                const char *hs = strncmp(in->symbol, "ny_fn_", 6) == 0
                                     ? in->symbol + 6
                                     : in->symbol;
                if (strcmp(hs, "core.os.hot.step") == 0 ||
                    strcmp(hs, "core.os.hot.poll") == 0 ||
                    strcmp(hs, "rt_hot_poll") == 0)
                  loop_has_hot_poll = true;
              }
            }
          }
          switch (in->op) {
          case NYIR_LOAD_I64:
          case NYIR_VEC4_LOAD_I64:
          case NYIR_VEC8_LOAD_I64:
          case NYIR_VEC8_GATHER_I64:
          case NYIR_VEC4_LOAD_F64:
          case NYIR_VEC8_LOAD_F32:
            loop_has_memory_access = true;
            break;
          case NYIR_STORE_I64:
          case NYIR_VEC4_STORE_I64:
          case NYIR_VEC8_STORE_I64:
            loop_has_memory_access = true;
            loop_has_memory_write = true;
            break;
          default:
            break;
          }
        }
      }
      /*
       * Keep the whole-loop call/raw-memory barrier: pure invariants inside a
       * call-bearing loop measured no faster on gcbench (15.6 vs 15.5 ms) and
       * slower on one sample, so the conservative barrier stays.
       */
      if (loop_has_call && loop_has_memory_access &&
          (!loop_calls_only_len ||
           (loop_has_memory_write &&
            (!readonly_tbuf_enabled || !loop_calls_only_tbuf_len))))
        continue;

      if (!scev_ready) {
        if (!nyr_scev_analyze(f, &scev)) {
          free(in_loop);
          licm_shared_free(&shared);
          nyr_cfg_free(&cfg);
          nyr_scev_free(&scev);
          return false;
        }
        scev_ready = true;
      }
      bool positive_trip = false;
      if (latch_count == 1) {
        for (size_t si = 0; si < scev.count; ++si) {
          const nyr_scev_loop_t *sl = &scev.loops[si];
          if (sl->header_block == header && sl->latch_block == latch &&
              sl->trip_count_known && sl->trip_count > 0) {
            positive_trip = true;
            break;
          }
        }
      }
      if (nyr_licm_trace_enabled())
        ny_dbg_heuristic_event(
            "LICM",
            "loop header=b%zu latch=b%zu preheader=b%zu: positive-trip=%s; "
            "entry/trip proofs gate trap-equivalent reads",
            header, latch, preheader, positive_trip ? "yes" : "no");

      bool scratch_ok = licm_scratch_get(f, &shared);
      size_t local_count = scratch_ok ? shared.local_count : nyr_max_local(f);
      bool *stored_local = scratch_ok && local_count ? shared.stored : NULL;
      bool *addr_taken_local = scratch_ok && local_count ? shared.addr : NULL;
      bool *loop_defined = scratch_ok ? shared.loop_def : NULL;
      bool *scheduled = scratch_ok ? shared.sched : NULL;
      bool *selected_inst = scratch_ok ? shared.sel : NULL;
      bool shared_ok = licm_shared_get(f, &shared);
      const nyr_value_fact_t *facts = shared.facts;
      const int *defs = shared.defs;
      nyr_use_def_t uses = shared.uses;
      if ((local_count && (!stored_local || !addr_taken_local)) ||
          !loop_defined || !scheduled || !selected_inst || !shared_ok) {
        licm_scratch_reset(f, &cfg, in_loop, &shared);
                                free(in_loop);
        licm_shared_free(&shared);
  nyr_cfg_free(&cfg);
        nyr_scev_free(&scev);
        return false;
      }

      bool loop_writes_memory = false;
      for (size_t block = 0; block < cfg.block_count; ++block) {
        if (!in_loop[block])
          continue;
        for (size_t i = cfg.block_start[block]; i < cfg.block_end[block]; ++i) {
          const nyr_inst_t *in = &f->data[i];
          unsigned effects = nyr_effective_effects(in);
          /*
           * Calls and externally observable effects can mutate memory
           * reachable through globals or arguments. Their current summaries
           * do not identify every target, so require a no-clobber loop before
           * moving any read across its boundary.
           */
          const unsigned memory_clobbers =
              NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_IO | NYIR_EFFECT_THREAD |
              NYIR_EFFECT_FFI | NYIR_EFFECT_VOLATILE |
              NYIR_EFFECT_UNKNOWN_SIDE_EFFECT;
          if ((effects & memory_clobbers) ||
              (effects & NYIR_EFFECT_ALLOCATION) ||
              (in->op == NYIR_CALL && !licm_readonly_len_call(in))) {
            loop_writes_memory = true;
          }
          if (in->op == NYIR_STORE_LOCAL && in->imm >= 0 &&
              (size_t)in->imm < local_count)
            stored_local[in->imm] = true;
          if (in->op == NYIR_ADDR_LOCAL && in->imm >= 0 &&
              (size_t)in->imm < local_count)
            addr_taken_local[in->imm] = true;
          if (in->dst >= 0 && in->dst < f->next_value)
            loop_defined[in->dst] = true;
        }
      }

      nyr_licm_move_t *moves = NULL;
      size_t move_count = 0, move_cap = 0;
      bool progress;
      do {
        progress = false;
        for (size_t block = 0; block < cfg.block_count; ++block) {
          if (!in_loop[block])
            continue;
          for (size_t i = cfg.block_start[block]; i < cfg.block_end[block];
               ++i) {
            nyr_inst_t *in = &f->data[i];
            if (loop_has_hot_poll && in->op == NYIR_CALL)
              continue;
            unsigned effects = nyr_effective_effects(in);
            bool is_may_trap = (effects & NYIR_EFFECT_MAY_TRAP) != 0;
            bool trap_equivalent_read =
                is_may_trap &&
                licm_load_in_bounds(f, defs, facts, &scev, i, in);
            trap_equivalent_read =
                trap_equivalent_read ||
                (is_may_trap && latch_count == 1 &&
                 licm_trap_equivalent_read(&cfg, in_loop, header, latch,
                                           preheader, block,
                                           in->op == NYIR_CALL, positive_trip));
            bool stable_managed_read = false;
            if (readonly_tbuf_enabled &&
                (!loop_has_call || loop_calls_only_tbuf_len)) {
              int tbuf_base = -1;
              bool count_call = in->op == NYIR_CALL && in->symbol &&
                                strcmp(in->symbol, "rt_tbuf_len_raw") == 0 &&
                                in->a >= 0;
              bool header_load =
                  licm_tbuf_header_base(f, defs, in, &tbuf_base);
              if (count_call)
                tbuf_base = in->a;
              if ((count_call || header_load) &&
                  licm_tbuf_len_header_stable(f, &cfg, in_loop, facts, defs,
                                              tbuf_base)) {
                stable_managed_read = true;
                /*
                 * The raw load at -24 may fault when allocation returned
                 * null. It must execute on every initial loop entry, before
                 * any preceding observable/trapping header operation.
                 */
                if (header_load) {
                  trap_equivalent_read =
                      latch_count == 1 && block == header &&
                      licm_tbuf_header_prefix_safe(f, &cfg, block, i) &&
                      licm_trap_equivalent_read(
                          &cfg, in_loop, header, latch, preheader, block,
                          true, positive_trip);
                }
              }
            }
            if (!stable_managed_read && loop_writes_memory &&
                in->op == NYIR_LOAD_I64 && !getenv("NYTRIX_NO_LICM_ALLOCA_LOAD") &&
                licm_load_unwritten_local_alloca(f, &cfg, defs, &uses, in_loop,
                                                 in))
              stable_managed_read = true;
            nyr_inst_t zero_division_guard = {0};
            size_t zero_division_guard_index = SIZE_MAX;
            bool candidate = licm_candidate(
                f, &scev, defs, i, in, loop_writes_memory, stable_managed_read,
                trap_equivalent_read, facts, stored_local, local_count,
                addr_taken_local, f->next_value, loop_defined, scheduled, &uses,
                &cfg, in_loop, header, preheader, preheader_insert_at,
                &zero_division_guard, &zero_division_guard_index);
            if (candidate && !selected_inst[i] && nyr_licm_trace_enabled())
              ny_dbg_heuristic_event(
                  "LICM",
                  "accept invariant @%zu op=%d dst=v%d from b%zu: "
                  "effects=0x%x; "
                  "loop-writes-memory=%s stable-managed-read=%s "
                  "trap-equivalent=%s",
                  i, (int)in->op, in->dst, block, effects,
                  loop_writes_memory ? "yes" : "no",
                  stable_managed_read ? "yes" : "no",
                  trap_equivalent_read ? "yes" : "no");
            /*
             * Rejections are silent today, which made it impossible to tell a
             * refused candidate from one LICM never reached. Name the first
             * operand that is loop-defined or fails to dominate the
             * preheader; when every operand is invariant the rejection came
             * from an effect, trap or address-shape rule above.
             */
            if (!candidate && !selected_inst[i] && nyr_licm_trace_enabled()) {
              const int ops[6] = {in->a, in->b, in->c,
                                  in->d, in->e, in->f};
              int bad_operand = -1;
              for (size_t k = 0; k < 6; ++k)
                if (!licm_operand_invariant(f, &cfg, defs, preheader,
                                            preheader_insert_at, ops[k],
                                            f->next_value, loop_defined,
                                            scheduled)) {
                  bad_operand = ops[k];
                  break;
                }
              if (bad_operand >= 0)
                ny_dbg_heuristic_event(
                    "LICM",
                    "reject invariant @%zu op=%d dst=v%d from b%zu: operand "
                    "v%d is loop-defined or does not dominate the preheader",
                    i, (int)in->op, in->dst, block, bad_operand);
              else
                ny_dbg_heuristic_event(
                    "LICM",
                    "reject invariant @%zu op=%d dst=v%d from b%zu: effect, "
                    "trap or address-shape rule refused it",
                    i, (int)in->op, in->dst, block);
            }
            if (selected_inst[i] || !candidate)
              continue;
            bool guard_already_queued = false;
            bool continuation_label_queued = false;
            bool different_guard_queued = false;
            if (zero_division_guard_index != SIZE_MAX) {
              for (size_t k = 0; k < move_count; ++k)
                if (moves[k].is_guard) {
                  if (moves[k].index == zero_division_guard_index)
                    guard_already_queued = true;
                  else
                    different_guard_queued = true;
                } else if (moves[k].is_continuation_label) {
                  continuation_label_queued = true;
                }
            }
            if (different_guard_queued)
              continue;
            int64_t continuation_label = -1;
            bool needs_continuation_label =
                zero_division_guard_index != SIZE_MAX &&
                !continuation_label_queued;
            if (needs_continuation_label &&
                !licm_next_label(f, &continuation_label))
              continue;
            size_t required_moves =
                1u +
                (zero_division_guard_index != SIZE_MAX && !guard_already_queued
                     ? 1u
                     : 0u) +
                (needs_continuation_label ? 1u : 0u);
            if (required_moves > SIZE_MAX - move_count ||
                !licm_grow_moves(&moves, &move_cap,
                                 move_count + required_moves)) {
              free(moves);
              licm_scratch_reset(f, &cfg, in_loop, &shared);
                                                        free(in_loop);
              licm_shared_free(&shared);
  nyr_cfg_free(&cfg);
              nyr_scev_free(&scev);
              return false;
            }
            if (zero_division_guard_index != SIZE_MAX &&
                !guard_already_queued) {
              size_t guard_insert_at = 0;
              while (guard_insert_at < move_count &&
                     moves[guard_insert_at].is_guard)
                ++guard_insert_at;
              memmove(&moves[guard_insert_at + 1u], &moves[guard_insert_at],
                      (move_count - guard_insert_at) * sizeof(*moves));
              moves[guard_insert_at] =
                  (nyr_licm_move_t){.index = zero_division_guard_index,
                                    .inst = zero_division_guard,
                                    .erase_original = true,
                                    .is_guard = true};
              ++move_count;
            }
            if (needs_continuation_label) {
              size_t label_insert_at = 0;
              while (label_insert_at < move_count &&
                     moves[label_insert_at].is_guard)
                ++label_insert_at;
              memmove(&moves[label_insert_at + 1u], &moves[label_insert_at],
                      (move_count - label_insert_at) * sizeof(*moves));
              moves[label_insert_at] =
                  (nyr_licm_move_t){.index = SIZE_MAX,
                                    .inst = {.op = NYIR_LABEL,
                                             .dst = -1,
                                             .a = -1,
                                             .b = -1,
                                             .c = -1,
                                             .d = -1,
                                             .e = -1,
                                             .f = -1,
                                             .imm = continuation_label},
                                    .is_continuation_label = true};
              ++move_count;
            }
            nyr_inst_t moved = *in;
            moved.flags &= ~NYIR_INST_F_AFFINE_ADDR_BASE;
            moves[move_count++] = (nyr_licm_move_t){
                .index = i, .inst = moved, .erase_original = true};
            selected_inst[i] = true;
            if (in->dst >= 0)
              scheduled[in->dst] = true;
            progress = true;
          }
        }
      } while (progress);

      if (move_count == 0) {
        free(moves);
        licm_scratch_reset(f, &cfg, in_loop, &shared);
                                continue;
      }

      /*
       * May-trap moves (raw loads, bounds checks, audited read calls)
       * may only hoist into a DEDICATED preheader whose single successor
       * is the loop header. A preheader that also has a bypass edge
       * would execute the trapping op even when the loop is skipped.
       * IRCE's own hoister enforces exactly this discipline.
       */
      {
        bool dedicated = false;
        if (preheader < cfg.block_count) {
          size_t s0 = cfg.succ_offsets[preheader];
          size_t s1 = cfg.succ_offsets[preheader + 1];
          dedicated = (s1 - s0) == 1 && cfg.succ_blocks[s0] == header;
        }
        if (!dedicated) {
          size_t before = move_count;
          size_t w = 0;
          /*
           * Values whose defining move was rejected stay in the loop; any
           * move computing from one of them cannot leave the loop either.
           */
          size_t nvals = f->next_value > 0 ? (size_t)f->next_value : 0;
          bool *stays = nvals ? calloc(nvals, sizeof(*stays)) : NULL;
          for (size_t k = 0; k < move_count; ++k) {
            const nyr_inst_t *mi = &moves[k].inst;
            bool keep = !(nyr_effective_effects(mi) & NYIR_EFFECT_MAY_TRAP);
            if (keep && stays) {
              const int operands[] = {mi->a, mi->b, mi->c, mi->d, mi->e, mi->f};
              for (size_t o = 0; o < 6 && keep; ++o)
                if (operands[o] >= 0 && (size_t)operands[o] < nvals &&
                    stays[operands[o]])
                  keep = false;
              for (size_t o = 0; mi->extra_args && o < mi->extra_args_len && keep;
                   ++o)
                if (mi->extra_args[o] >= 0 && (size_t)mi->extra_args[o] < nvals &&
                    stays[mi->extra_args[o]])
                  keep = false;
            }
            if (keep)
              moves[w++] = moves[k];
            else if (stays && mi->dst >= 0 && (size_t)mi->dst < nvals)
              stays[mi->dst] = true;
          }
          free(stays);
          move_count = w;
          if (before != move_count && nyr_licm_trace_enabled())
            ny_dbg_heuristic_event(
                "LICM",
                "reject %zu may-trap hoists from b%zu: preheader is not "
                "dedicated to header b%zu, so a loop-bypass path could gain "
                "a trap",
                before - move_count, preheader, header);
        }
      }
      if (move_count == 0) {
        free(moves);
        licm_scratch_reset(f, &cfg, in_loop, &shared);
                        continue;
      }

      if (!licm_order_plain_moves(moves, move_count, (size_t)f->next_value)) {
        free(moves);
        licm_scratch_reset(f, &cfg, in_loop, &shared);
                                free(in_loop);
        licm_shared_free(&shared);
  nyr_cfg_free(&cfg);
        nyr_scev_free(&scev);
        return false;
      }

      size_t at = licm_insert_position(f, &cfg, preheader);
      if (nyr_licm_trace_enabled())
        ny_dbg_heuristic_event(
            "LICM",
            "insert %zu instruction(s) for loop header=b%zu into b%zu at "
            "instruction %zu",
            move_count, header, preheader, at);
      if (move_count > SIZE_MAX - f->len) {
        free(moves);
        licm_scratch_reset(f, &cfg, in_loop, &shared);
                                free(in_loop);
        licm_shared_free(&shared);
  nyr_cfg_free(&cfg);
        nyr_scev_free(&scev);
        return false;
      }
      size_t need = f->len + move_count;
      if (!nir_ensure_inst_space(f, move_count)) {
        free(moves);
        licm_scratch_reset(f, &cfg, in_loop, &shared);
                                free(in_loop);
        licm_shared_free(&shared);
  nyr_cfg_free(&cfg);
        nyr_scev_free(&scev);
        return false;
      }

      int64_t old_preheader_label = cfg.block_label[preheader];
      for (size_t k = 0; k < move_count; ++k) {
        if (!moves[k].is_continuation_label)
          continue;
        int64_t continuation = moves[k].inst.imm;
        for (size_t i = cfg.block_start[header]; i < cfg.block_end[header];
             ++i) {
          nyr_inst_t *in = &f->data[i];
          if (in->op != NYIR_PHI)
            continue;
          for (size_t edge = 0; edge < in->phi_incoming_len; ++edge)
            if (in->phi_incoming[edge].predecessor_label == old_preheader_label)
              in->phi_incoming[edge].predecessor_label = continuation;
        }
      }

      /*
       * Transfer ownership of instruction metadata to the preheader copies.
       */
      for (size_t k = 0; k < move_count; ++k) {
        if (!moves[k].erase_original)
          continue;
        size_t i = moves[k].index;
        f->data[i] = (nyr_inst_t){.op = NYIR_NOP,
                                  .dst = -1,
                                  .a = -1,
                                  .b = -1,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1};
      }
      memmove(&f->data[at + move_count], &f->data[at],
              (f->len - at) * sizeof(*f->data));
      for (size_t k = 0; k < move_count; ++k)
        f->data[at + k] = moves[k].inst;
      f->len = need;

      free(moves);
      licm_scratch_reset(f, &cfg, in_loop, &shared);
                        free(in_loop);
      licm_shared_free(&shared);
  nyr_cfg_free(&cfg);
      nyr_scev_free(&scev);
      if (changed)
        *changed = true;
      return true;
    }
  }

  free(in_loop);
  licm_shared_free(&shared);
  nyr_cfg_free(&cfg);
  nyr_scev_free(&scev);
  return true;
}

static bool licm_clear_affine_address_markers(nyr_func_t *f) {
  bool cleared = false;
  for (size_t i = 0; i < f->len; ++i)
    if ((f->data[i].op == NYIR_ADD_I64 || f->data[i].op == NYIR_SUB_I64 ||
         f->data[i].op == NYIR_SHL_I64) &&
        (f->data[i].flags & NYIR_INST_F_AFFINE_ADDR_BASE)) {
      f->data[i].flags &= ~NYIR_INST_F_AFFINE_ADDR_BASE;
      cleared = true;
    }
  return cleared;
}

bool nyr_licm_with_changes(nyr_func_t *f, bool *any_change) {
  if (any_change)
    *any_change = false;
  if (!f || f->len < 4 || f->next_value <= 0)
    return true;
  bool has_loop_branches = false;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_BR || f->data[i].op == NYIR_BR_IF) {
      has_loop_branches = true;
      break;
    }
  }
  if (!has_loop_branches) {
    bool c = licm_clear_affine_address_markers(f);
    if (any_change)
      *any_change = c;
    return true;
  }
  int64_t cur_label = -1;
  bool has_backedge_hint = false;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_LABEL)
      cur_label = f->data[i].imm;
    else if ((f->data[i].op == NYIR_BR || f->data[i].op == NYIR_BR_IF) &&
             cur_label >= 0 && f->data[i].imm <= cur_label) {
      has_backedge_hint = true;
      break;
    }
  }
  if (!has_backedge_hint) {
    bool c = licm_clear_affine_address_markers(f);
    if (any_change)
      *any_change = c;
    return true;
  }
  bool total_changed = false;
  for (int iter = 0; iter < 16; ++iter) {
    bool changed = false;
    if (!licm_hoist_one(f, &changed)) {
      licm_clear_affine_address_markers(f);
      if (any_change)
        *any_change = true;
      return false;
    }
    if (changed)
      total_changed = true;
    if (!changed) {
      if (licm_clear_affine_address_markers(f))
        total_changed = true;
      if (any_change)
        *any_change = total_changed;
      return true;
    }
  }
  if (licm_clear_affine_address_markers(f))
    total_changed = true;
  if (any_change)
    *any_change = total_changed;
  return true;
}

bool nyr_licm(nyr_func_t *f) {
  bool changed = false;
  return nyr_licm_with_changes(f, &changed);
}

static bool licm_inv_sub_reassoc_disabled(void) {
  static _Atomic int off = -1;
  if (off < 0) {
    const char *env = getenv("NYTRIX_NO_LICM_INV_SUB_REASSOC");
    off = env && *env && strcmp(env, "0") != 0;
  }
  return off;
}

static bool licm_reassoc_inv_operand(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                    const int *defs, const bool *in_loop,
                                    size_t header, int v) {
  if (v < 0 || (size_t)v >= (size_t)f->next_value)
    return false;
  int def_idx = defs[v];
  if (def_idx < 0)
    return v < (int)f->param_count;
  const nyr_inst_t *def = &f->data[def_idx];
  if (def->op == NYIR_ALLOCA || def->op == NYIR_ADDR_LOCAL)
    return false;
  size_t b = cfg->inst_block[(size_t)def_idx];
  return !in_loop[b] && nyr_cfg_dominates(cfg, b, header);
}

/*
 * Reassociate outer add(inv1, inner add(var, inv2)) into add(add(inv1, inv2), var) so post-vectorize LICM hoists the invariant base+offset addition.
 */
static bool licm_reassoc_invariant_adds(nyr_func_t *f) {
  const char *no_env = getenv("NYTRIX_NO_LICM_INV_ADD_REASSOC");
  if (no_env && *no_env && strcmp(no_env, "0") != 0)
    return true;
  if (!f || f->len < 4 || f->next_value <= 0)
    return true;
  bool any_changed = false;
  for (int round = 0; round < 2; ++round) {
    nyr_cfg_t cfg = {0};
    if (!nyr_cfg_build(f, &cfg))
      return false;
    int *defs = nyr_build_defs(f);
    nyr_use_def_t uses = {0};
    bool *in_loop = calloc(cfg.block_count ? cfg.block_count : 1, sizeof(bool));
    unsigned char *touched = calloc(f->len, 1);
    if (!defs || !in_loop || !touched || !nyr_build_use_def(f, &uses)) {
      free(defs);
      free(in_loop);
      free(touched);
      nyr_use_def_free(&uses);
      nyr_cfg_free(&cfg);
      return false;
    }
    size_t nv = (size_t)f->next_value;
    bool round_changed = false;
    for (size_t header = 0; header < cfg.block_count; ++header) {
      for (size_t p = cfg.pred_offsets[header];
           p < cfg.pred_offsets[header + 1]; ++p) {
        size_t latch = cfg.pred_blocks[p];
        if (!nyr_cfg_is_backedge(&cfg, latch, header) ||
            !nyr_cfg_natural_loop_blocks(&cfg, latch, header, in_loop,
                                         cfg.block_count))
          continue;
        for (size_t i = 0; i < f->len; ++i) {
          if (touched[i] || !in_loop[cfg.inst_block[i]])
            continue;
          nyr_inst_t *outer = &f->data[i];
          /*
           * Scalar and packed i64 adds (cd's vectorized `(px[i] - px[j]) +
           * bias`: the broadcast and the bias are both invariant).
           */
          bool vec_kind = outer->op == NYIR_VEC8_ADD_I64;
          if ((outer->op != NYIR_ADD_I64 &&
               !(vec_kind && !licm_inv_sub_reassoc_disabled())) ||
              outer->a < 0 || outer->b < 0 ||
              outer->a == outer->b || (size_t)outer->a >= nv ||
              (size_t)outer->b >= nv)
            continue;
          nyr_op_t add_op = vec_kind ? NYIR_VEC8_ADD_I64 : NYIR_ADD_I64;
          nyr_op_t sub_op = vec_kind ? NYIR_VEC8_SUB_I64 : NYIR_SUB_I64;
          for (int oside = 0; oside < 2; ++oside) {
            int op_inv1 = oside ? outer->b : outer->a;
            int op_inner = oside ? outer->a : outer->b;
            if (!licm_reassoc_inv_operand(f, &cfg, defs, in_loop, header,
                                          op_inv1))
              continue;
            int def_inner = defs[op_inner];
            if (def_inner < 0 || touched[def_inner] ||
                !in_loop[cfg.inst_block[(size_t)def_inner]])
              continue;
            if ((size_t)op_inner + 1 >= uses.value_count + 1 ||
                uses.offsets[op_inner + 1] - uses.offsets[op_inner] != 1)
              continue;
            nyr_inst_t *inner = &f->data[def_inner];
            /*
             * inv1 + (inv2 - var) == (inv1 + inv2) - var in wrapping i64;
             * only the minuend may be the invariant leaf.
             * NYTRIX_NO_LICM_INV_SUB_REASSOC=1 keeps the old ADD-only rule.
             */
            bool inner_sub = inner->op == sub_op && !licm_inv_sub_reassoc_disabled();
            if ((inner->op != add_op && !inner_sub) || inner->a < 0 ||
                inner->b < 0 || (size_t)inner->a >= nv ||
                (size_t)inner->b >= nv || inner->flags & ~NYIR_INST_F_NO_OVERFLOW)
              continue;
            bool matched = false;
            for (int iside = 0; iside < (inner_sub ? 1 : 2); ++iside) {
              int op_inv2 = iside ? inner->b : inner->a;
              int op_var = iside ? inner->a : inner->b;
              if (!licm_reassoc_inv_operand(f, &cfg, defs, in_loop, header,
                                            op_inv2))
                continue;
              if (defs[op_var] < 0 ||
                  !in_loop[cfg.inst_block[(size_t)defs[op_var]]])
                continue;
              inner->op = add_op;
              inner->a = op_inv1;
              inner->b = op_inv2;
              inner->effects = nyr_inst_effects(inner);
              nyr_clear_derived_facts(inner);
              inner->flags = 0;
              outer->op = inner_sub ? sub_op : add_op;
              outer->a = op_inner;
              outer->b = op_var;
              outer->effects = nyr_inst_effects(outer);
              outer->flags &= ~NYIR_INST_F_AFFINE_ADDR_BASE;
              touched[def_inner] = 1;
              touched[i] = 1;
              round_changed = true;
              any_changed = true;
              matched = true;
              break;
            }
            if (matched)
              break;
          }
        }
      }
    }
    free(defs);
    free(in_loop);
    free(touched);
    nyr_use_def_free(&uses);
    nyr_cfg_free(&cfg);
    if (!round_changed)
      break;
  }
  (void)any_changed;
  return true;
}

bool nyr_licm_post_vectorize(nyr_func_t *f) {
  if (!licm_reassoc_invariant_adds(f))
    return false;
  licm_allow_address_hoist = true;
  bool ok = nyr_licm(f);
  licm_allow_address_hoist = false;
  return ok;
}
