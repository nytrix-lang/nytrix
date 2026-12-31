/*
 * NYIR opt utilities: shared helpers for pass registration, IR
 * traversal, dead-block removal, and value-replacement bookkeeping.
 *
 * References:
 *  Cytron, Ferrante, Rosen, Wegman, Zadeck — "Efficiently Computing
 *   Static Single Assignment Form and the Control Dependence Graph"
 *   (TOPLAS 1991). §3–5: dominance frontiers, φ-node placement,
 *   renaming pass for SSA construction.
 *  Cooper & Torczon — Engineering a Compiler, 2nd Ed., Ch.8 §8.5.
 */
#include "code/backend/passes/util.h"
#include "base/common.h"
#include "base/compat.h"
#include "code/backend/core/nyr.h"
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

size_t nyr_local_slot_count(const nyr_func_t *f) {
  if (!f)
    return 0;
  size_t max_slot = 0;
  bool have_slot = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if ((in->op != NYIR_ADDR_LOCAL && in->op != NYIR_LOAD_LOCAL &&
         in->op != NYIR_STORE_LOCAL) ||
        in->imm < 0)
      continue;
    size_t slot = (size_t)in->imm;
    if (!have_slot || slot > max_slot)
      max_slot = slot;
    have_slot = true;
  }
  return have_slot ? max_slot + 1u : 0u;
}

static int nyr_local_slot_from_value(const nyr_func_t *f, const int *defs,
                                     int value) {
  if (!f || !defs)
    return -1;
  for (unsigned depth = 0; depth < 16 && value >= 0 && value < f->next_value;
       ++depth) {
    int di = defs[value];
    if (di < 0 || (size_t)di >= f->len)
      return -1;
    const nyr_inst_t *def = &f->data[(size_t)di];
    if (def->op == NYIR_ADDR_LOCAL)
      return def->imm >= 0 && def->imm <= INT_MAX ? (int)def->imm : -1;
    if (def->op != NYIR_COPY)
      return -1;
    value = def->a;
  }
  return -1;
}

static void nyr_mark_local_escape(nyr_local_escape_info_t *info,
                                  size_t slot_count, int slot, size_t pc,
                                  bool from_call, bool returned, bool stored) {
  if (!info || slot < 0 || (size_t)slot >= slot_count)
    return;
  nyr_local_escape_info_t *e = &info[slot];
  if (from_call) {
    e->passed_to_call = true;
    /*
     * Only mark as escaping if the call has effects that could capture
     * the argument. The flags ffi_escape, thread_escape, and
     * unknown_call_escape are set by the caller based on effective effects.
     */
    if (e->ffi_escape) {
      e->escapes = true;
    }
    if (e->thread_escape) {
      e->escapes = true;
    }
    if (e->unknown_call_escape) {
      e->escapes = true;
    }
  } else {
    e->address_taken = true;
    e->escapes = true;
  }
  e->returned |= returned;
  e->stored_to_memory |= stored;
  if (returned || stored) {
    e->escapes = true;
  }
  if (e->escapes && e->first_escape_pc == SIZE_MAX)
    e->first_escape_pc = pc;
}

bool nyr_analyze_local_escapes(const nyr_func_t *f,
                               nyr_local_escape_info_t *info,
                               size_t slot_count) {
  if (!f || (!info && slot_count))
    return false;
  for (size_t i = 0; i < slot_count; ++i) {
    info[i] = (nyr_local_escape_info_t){0};
    info[i].first_escape_pc = SIZE_MAX;
  }
  if (!slot_count)
    return true;
  int *defs = nyr_build_defs(f);
  if (f->next_value > 0 && !defs)
    return false;
  for (size_t pc = 0; pc < f->len; ++pc) {
    const nyr_inst_t *in = &f->data[pc];
    if (in->op == NYIR_ADDR_LOCAL && in->imm >= 0 &&
        (size_t)in->imm < slot_count) {
      nyr_local_escape_info_t *e = &info[in->imm];
      e->address_taken = true;
      e->escapes = true;
      if (e->first_escape_pc == SIZE_MAX)
        e->first_escape_pc = pc;
    }
    if (in->op == NYIR_INLINE_ASM && in->imm > 0 &&
        (size_t)(in->imm - 1) < slot_count) {
      nyr_local_escape_info_t *e = &info[in->imm - 1];
      e->address_taken = true;
      e->escapes = true;
      if (e->first_escape_pc == SIZE_MAX)
        e->first_escape_pc = pc;
    }

    if (in->op == NYIR_CALL) {
      unsigned effects = nyr_effective_effects(in);
      int args[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
      for (size_t k = 0; k < 6; ++k) {
        int slot = nyr_local_slot_from_value(f, defs, args[k]);
        if (slot >= 0 && (size_t)slot < slot_count) {
          info[slot].ffi_escape |= (effects & NYIR_EFFECT_FFI) != 0;
          info[slot].thread_escape |= (effects & NYIR_EFFECT_THREAD) != 0;
          info[slot].unknown_call_escape |=
              (effects & NYIR_EFFECT_UNKNOWN_SIDE_EFFECT) != 0;
        }
        nyr_mark_local_escape(info, slot_count, slot, pc, true, false, false);
      }
      for (size_t k = 0; k < in->extra_args_len; ++k) {
        int slot = nyr_local_slot_from_value(f, defs, in->extra_args[k]);
        if (slot >= 0 && (size_t)slot < slot_count) {
          info[slot].ffi_escape |= (effects & NYIR_EFFECT_FFI) != 0;
          info[slot].thread_escape |= (effects & NYIR_EFFECT_THREAD) != 0;
          info[slot].unknown_call_escape |=
              (effects & NYIR_EFFECT_UNKNOWN_SIDE_EFFECT) != 0;
        }
        nyr_mark_local_escape(info, slot_count, slot, pc, true, false, false);
      }
    } else if (in->op == NYIR_RET) {
      int slot = nyr_local_slot_from_value(f, defs, in->a);
      nyr_mark_local_escape(info, slot_count, slot, pc, false, true, false);
    } else if (in->op == NYIR_STORE_I64) {
      /*
       * Storing a local address as the value publishes it through memory.
       */
      int slot = nyr_local_slot_from_value(f, defs, in->c);
      nyr_mark_local_escape(info, slot_count, slot, pc, false, false, true);
    }
  }
  free(defs);
  return true;
}

bool nir_collect_consts_kind(const nyr_func_t *f, bool *known, int64_t *value,
                             unsigned char *kind) {
  if (!f || !known || !value || !kind)
    return false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->dst < 0)
      continue;
    if (in->op == NYIR_CONST_I64) {
      known[in->dst] = true;
      value[in->dst] = in->imm;
      kind[in->dst] = 1;
    } else if (in->op == NYIR_CONST_F64) {
      known[in->dst] = true;
      value[in->dst] = in->imm;
      kind[in->dst] = 2;
    } else if (in->op == NYIR_CONST_F32) {
      known[in->dst] = true;
      value[in->dst] = in->imm;
      kind[in->dst] = 3;
    } else if (in->op == NYIR_COPY && in->a >= 0 && known[in->a]) {
      known[in->dst] = true;
      value[in->dst] = value[in->a];
      kind[in->dst] = kind[in->a];
    } else {
      known[in->dst] = false;
      kind[in->dst] = 0;
    }
  }
  return true;
}

bool nir_collect_consts(const nyr_func_t *f, bool *known, int64_t *value) {
  if (!f || !known || !value)
    return false;
  /*
   * Integer-only view: CONST_F64/F32 immediates are IEEE bit patterns, not
   * integer values.  Treating them as integers let ADD_I64 x+0 / AND -1
   * folds fire on float bits (word-type confusion).  Callers needing float
   * bits must use nir_collect_consts_kind and check kind==2/3.
   */
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_CONST_I64 && in->dst >= 0) {
      known[in->dst] = true;
      value[in->dst] = in->imm;
    } else if (in->op == NYIR_COPY && in->dst >= 0 && in->a >= 0 &&
               known[in->a]) {
      known[in->dst] = true;
      value[in->dst] = value[in->a];
    } else if (in->dst >= 0) {
      known[in->dst] = false;
    }
  }
  return true;
}

static void nir_free_inst_metadata(nyr_inst_t *in) {
  if (in->extra_args)
    free(in->extra_args);
  if (in->arg_sizes)
    free(in->arg_sizes);
  if (in->phi_incoming)
    free(in->phi_incoming);
}

void nir_make_copy(nyr_inst_t *in, int src) {
  int dst = in->dst;
  nyr_debug_loc_t debug = in->debug;
  nyr_scalar_class_t scalar_class = in->scalar_class;
  uint8_t semantic_ownership = in->semantic_ownership;
  bool semantic_mutable = in->semantic_mutable;
  nir_free_inst_metadata(in);
  /*
   * Range and alias classes describe the old producer and its operands. The
   * helper cannot prove they hold for `src`, so leave both unknown until their
   * analyses recompute facts for the rewritten instruction.
   */
  *in = (nyr_inst_t){.op = NYIR_COPY,
                     .dst = dst,
                     .a = src,
                     .b = -1,
                     .c = -1,
                     .d = -1,
                     .e = -1,
                     .f = -1,
                     .scalar_class = scalar_class,
                     .semantic_ownership = semantic_ownership,
                     .semantic_mutable = semantic_mutable,
                     .debug = debug};
}

void nir_make_const(nyr_inst_t *in, int64_t value) {
  int dst = in->dst;
  nyr_debug_loc_t debug = in->debug;
  /*
   * Preserve the metadata trio alongside range: CSE hashes ownership and
   * consumers read scalar_class off the defining instruction, so folding an
   * ADD of owned/scalar-typed operands into a bare constant silently
   * created a different entity than the unfolded twin.
   */
  nyr_scalar_class_t scalar_class = in->scalar_class;
  uint8_t semantic_ownership = in->semantic_ownership;
  bool semantic_mutable = in->semantic_mutable;
  nir_free_inst_metadata(in);
  *in = (nyr_inst_t){
      .op = NYIR_CONST_I64,
      .dst = dst,
      .a = -1,
      .b = -1,
      .c = -1,
      .d = -1,
      .e = -1,
      .f = -1,
      .imm = value,
      .scalar_class = scalar_class,
      .semantic_ownership = semantic_ownership,
      .semantic_mutable = semantic_mutable,
      .debug = debug,
      .range = {.has_min = true, .has_max = true, .min = value, .max = value}};
}

void nir_make_f64_const(nyr_inst_t *in, int64_t bitcast) {
  int dst = in->dst;
  nyr_debug_loc_t debug = in->debug;
  nyr_scalar_class_t scalar_class = in->scalar_class;
  uint8_t semantic_ownership = in->semantic_ownership;
  bool semantic_mutable = in->semantic_mutable;
  nir_free_inst_metadata(in);
  *in = (nyr_inst_t){.op = NYIR_CONST_F64,
                     .dst = dst,
                     .a = -1,
                     .b = -1,
                     .c = -1,
                     .d = -1,
                     .e = -1,
                     .f = -1,
                     .imm = bitcast,
                     .scalar_class = scalar_class,
                     .semantic_ownership = semantic_ownership,
                     .semantic_mutable = semantic_mutable,
                     .debug = debug};
}

void nir_make_f32_const(nyr_inst_t *in, int64_t bitcast) {
  int dst = in->dst;
  nyr_debug_loc_t debug = in->debug;
  nyr_scalar_class_t scalar_class = in->scalar_class;
  uint8_t semantic_ownership = in->semantic_ownership;
  bool semantic_mutable = in->semantic_mutable;
  nir_free_inst_metadata(in);
  *in = (nyr_inst_t){.op = NYIR_CONST_F32,
                     .dst = dst,
                     .a = -1,
                     .b = -1,
                     .c = -1,
                     .d = -1,
                     .e = -1,
                     .f = -1,
                     .imm = bitcast,
                     .scalar_class = scalar_class,
                     .semantic_ownership = semantic_ownership,
                     .semantic_mutable = semantic_mutable,
                     .debug = debug};
}

void nyr_clear_derived_facts(nyr_inst_t *in) {
  if (!in)
    return;
  in->range = (nyr_range_t){0};
  in->alias_class = 0;
}

bool nir_cmp_same_value(nyr_cmp_t cmp, int64_t *out) {
  if (!out)
    return false;
  switch (cmp) {
  case NYIR_CMP_EQ:
  case NYIR_CMP_LE:
  case NYIR_CMP_GE:
    *out = 1;
    return true;
  case NYIR_CMP_NE:
  case NYIR_CMP_LT:
  case NYIR_CMP_GT:
    *out = 0;
    return true;
  }
  return false;
}

bool nir_cmp_range_fold(nyr_cmp_t cmp, const nyr_range_t *a,
                        const nyr_range_t *b, int64_t *out) {
  if (!a || !b || !out)
    return false;
  switch (cmp) {
  case NYIR_CMP_EQ:
    if ((a->has_max && b->has_min && a->max < b->min) ||
        (b->has_max && a->has_min && b->max < a->min)) {
      *out = 0;
      return true;
    }
    return false;
  case NYIR_CMP_NE:
    if ((a->has_max && b->has_min && a->max < b->min) ||
        (b->has_max && a->has_min && b->max < a->min)) {
      *out = 1;
      return true;
    }
    return false;
  case NYIR_CMP_LT:
    if (a->has_max && b->has_min && a->max < b->min) {
      *out = 1;
      return true;
    }
    if (a->has_min && b->has_max && a->min >= b->max) {
      *out = 0;
      return true;
    }
    return false;
  case NYIR_CMP_LE:
    if (a->has_max && b->has_min && a->max <= b->min) {
      *out = 1;
      return true;
    }
    if (a->has_min && b->has_max && a->min > b->max) {
      *out = 0;
      return true;
    }
    return false;
  case NYIR_CMP_GT:
    if (a->has_min && b->has_max && a->min > b->max) {
      *out = 1;
      return true;
    }
    if (a->has_max && b->has_min && a->max <= b->min) {
      *out = 0;
      return true;
    }
    return false;
  case NYIR_CMP_GE:
    if (a->has_min && b->has_max && a->min >= b->max) {
      *out = 1;
      return true;
    }
    if (a->has_max && b->has_min && a->max < b->min) {
      *out = 0;
      return true;
    }
    return false;
  }
  return false;
}

bool nir_range_excludes_zero(const nyr_range_t *r) {
  if (!r)
    return false;
  if (r->has_min && r->min > 0)
    return true;
  if (r->has_max && r->max < 0)
    return true;
  return false;
}

static bool nir_local_address_taken(const nyr_func_t *f, int64_t local) {
  if (!f || local < 0)
    return true;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_ADDR_LOCAL && in->imm == local)
      return true;
  }
  return false;
}

static bool nir_inst_may_clobber_escaped_local(const nyr_inst_t *in) {
  unsigned effects = nyr_effective_effects(in);
  return (effects &
          (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT |
           NYIR_EFFECT_FFI | NYIR_EFFECT_THREAD | NYIR_EFFECT_VOLATILE)) != 0;
}

bool nir_recover_load_local_range(const nyr_func_t *f,
                                  const nyr_value_fact_t *facts, int value,
                                  size_t at, nyr_range_t *out) {
  if (!f || !facts || !out || value < 0 || value >= f->next_value)
    return false;
  for (size_t j = at; j > 0; --j) {
    const nyr_inst_t *def = &f->data[j - 1];
    if (def->dst != value)
      continue;
    if (def->op != NYIR_LOAD_LOCAL)
      return false;
    bool known_unescaped = false;
    for (size_t k = j - 1; k > 0; --k) {
      const nyr_inst_t *store = &f->data[k - 1];
      if (store->op == NYIR_STORE_LOCAL && store->imm == def->imm) {
        if (store->a >= 0 && store->a < f->next_value &&
            (facts[store->a].range.has_min || facts[store->a].range.has_max)) {
          *out = facts[store->a].range;
          return true;
        }
        return false;
      }
      if (store->op == NYIR_LABEL || store->op == NYIR_BR ||
          store->op == NYIR_BR_IF)
        return false;
      if (!known_unescaped && nir_inst_may_clobber_escaped_local(store)) {
        if (nir_local_address_taken(f, def->imm))
          return false;
        known_unescaped = true;
      }
    }
    return false;
  }
  return false;
}

static nyr_cmp_t nir_cmp_invert(nyr_cmp_t cmp) {
  switch (cmp) {
  case NYIR_CMP_EQ:
    return NYIR_CMP_NE;
  case NYIR_CMP_NE:
    return NYIR_CMP_EQ;
  case NYIR_CMP_LT:
    return NYIR_CMP_GE;
  case NYIR_CMP_LE:
    return NYIR_CMP_GT;
  case NYIR_CMP_GT:
    return NYIR_CMP_LE;
  case NYIR_CMP_GE:
    return NYIR_CMP_LT;
  }
  return cmp;
}

nyr_cmp_t nyr_cmp_swap_operands(nyr_cmp_t cmp) {
  switch (cmp) {
  case NYIR_CMP_LT:
    return NYIR_CMP_GT;
  case NYIR_CMP_LE:
    return NYIR_CMP_GE;
  case NYIR_CMP_GT:
    return NYIR_CMP_LT;
  case NYIR_CMP_GE:
    return NYIR_CMP_LE;
  default:
    return cmp;
  }
}

static int nir_strip_copy_value(const nyr_func_t *f, const int *defs,
                                int value) {
  return nyr_strip_copy_chain(f, defs, value, 16);
}

bool nyr_value_fact_singleton(const nyr_value_fact_t *fact, int64_t *value) {
  if (!fact || !value)
    return false;
  if (fact->known_const) {
    *value = fact->const_value;
    return true;
  }
  if (fact->range.has_min && fact->range.has_max &&
      fact->range.min == fact->range.max) {
    *value = fact->range.min;
    return true;
  }
  return false;
}

bool nyr_inst_payload_free(const nyr_inst_t *in) {
  return in && !in->symbol && !in->debug.file && !in->extra_args &&
         !in->arg_sizes && !in->phi_incoming;
}

bool nyr_const_i64(const nyr_func_t *f, const int *defs, int value,
                   int64_t *out) {
  if (!f || !defs || value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  const nyr_inst_t *in = &f->data[(size_t)defs[value]];
  if (in->op != NYIR_CONST_I64)
    return false;
  if (out)
    *out = in->imm;
  return true;
}

static bool nir_fact_singleton(const nyr_value_fact_t *facts, size_t count,
                               int value, int64_t *out) {
  if (!facts || !out || value < 0 || (size_t)value >= count)
    return false;
  return nyr_value_fact_singleton(&facts[value], out);
}

static bool nir_intersect_cmp_bound(nyr_range_t *r, nyr_cmp_t cmp, int64_t c) {
  if (!r)
    return false;
  nyr_range_t next = *r;
  switch (cmp) {
  case NYIR_CMP_EQ:
    if ((next.has_min && c < next.min) || (next.has_max && c > next.max))
      return false;
    next = (nyr_range_t){.has_min = true, .has_max = true, .min = c, .max = c};
    break;
  case NYIR_CMP_NE:
    return false; /* a hole is not representable by one interval */
  case NYIR_CMP_LT:
    if (c == INT64_MIN)
      return false;
    if (!next.has_max || c - 1 < next.max) {
      next.has_max = true;
      next.max = c - 1;
    }
    break;
  case NYIR_CMP_LE:
    if (!next.has_max || c < next.max) {
      next.has_max = true;
      next.max = c;
    }
    break;
  case NYIR_CMP_GT:
    if (c == INT64_MAX)
      return false;
    if (!next.has_min || c + 1 > next.min) {
      next.has_min = true;
      next.min = c + 1;
    }
    break;
  case NYIR_CMP_GE:
    if (!next.has_min || c > next.min) {
      next.has_min = true;
      next.min = c;
    }
    break;
  }
  if (next.has_min && next.has_max && next.min > next.max)
    return false;
  *r = next;
  return true;
}

void nir_range_query_cache_free(nir_range_query_cache_t *cache) {
  if (!cache)
    return;
  nyr_cfg_free(&cache->cfg);
  free(cache->defs);
  free(cache->snapshot);
  *cache = (nir_range_query_cache_t){0};
}

void nir_range_query_cache_invalidate(nir_range_query_cache_t *cache) {
  if (!cache)
    return;
  bool manual_invalidation = cache->manual_invalidation;
  nir_range_query_cache_free(cache);
  cache->manual_invalidation = manual_invalidation;
}

static bool nir_range_query_prepare(const nyr_func_t *f,
                                    nir_range_query_cache_t *cache) {
  if (cache->func == f && cache->data == f->data && cache->len == f->len &&
      cache->next_value == f->next_value && cache->defs &&
      (cache->manual_invalidation ||
       (cache->snapshot &&
        memcmp(cache->snapshot, f->data, f->len * sizeof(*f->data)) == 0)))
    return true;
  nir_range_query_cache_invalidate(cache);
  if (!cache->manual_invalidation &&
      f->len > SIZE_MAX / sizeof(*cache->snapshot))
    return false;
  if (!nyr_cfg_build_topology(f, &cache->cfg) || !cache->cfg.block_count ||
      !(cache->defs = nyr_build_defs(f))) {
    nir_range_query_cache_free(cache);
    return false;
  }
  if (!cache->manual_invalidation) {
    cache->snapshot = malloc((f->len ? f->len : 1) * sizeof(*cache->snapshot));
    if (!cache->snapshot) {
      nir_range_query_cache_free(cache);
      return false;
    }
    if (f->len)
      memcpy(cache->snapshot, f->data, f->len * sizeof(*cache->snapshot));
  }
  cache->func = f;
  cache->data = f->data;
  cache->len = f->len;
  cache->next_value = f->next_value;
  cache->has_addr_local = false;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_ADDR_LOCAL) {
      cache->has_addr_local = true;
      break;
    }
  }
  return true;
}

/*
 * Refine an interval along a chain of unique-predecessor CFG edges.  This is
 * intentionally local: joins retain the globally merged interval, while a
 * dominated true/false edge can recover the comparison bound that is valid
 * only on that path.  It lets BCE/peepholes consume branch facts without
 * making branch-local assumptions global metadata.
 */
static void nir_refine_range_from_edges_impl(const nyr_func_t *f,
                                             const nyr_value_fact_t *facts,
                                             const nyr_cfg_t *cfg,
                                             const int *defs, int value,
                                             size_t at, nyr_range_t *range) {
  if (!f || !facts || !cfg || !defs || !range || at >= f->len || value < 0 ||
      value >= f->next_value || !cfg->block_count)
    return;
  int root_value = nir_strip_copy_value(f, defs, value);
  size_t child = cfg->inst_block[at];
  /*
   * Block zero has an implicit incoming edge from function entry. Its
   * only explicit predecessor may be a backedge, not an entry guard.
   */
  for (unsigned depth = 0; depth < 8 && child && child < cfg->block_count;
       ++depth) {
    size_t pb = cfg->pred_offsets[child], pe = cfg->pred_offsets[child + 1];
    if (pe - pb != 1)
      break;
    size_t pred = cfg->pred_blocks[pb];
    if (pred >= cfg->block_count || pred == child)
      break;
    size_t start = cfg->block_start[pred];
    size_t end = nyr_block_last_non_nop(f, cfg, pred);
    const nyr_inst_t *cond = end > start ? &f->data[end - 1] : NULL;
    if (cond && cond->op == NYIR_BR_IF && cond->a >= 0 &&
        cond->a < f->next_value && defs[cond->a] >= 0) {
      int cdef = defs[cond->a];
      const nyr_inst_t *cmp = &f->data[(size_t)cdef];
      if (cmp->op == NYIR_CMP_I64) {
        bool true_edge = cfg->block_label[child] == cond->imm;
        bool false_edge = pred + 1 == child;
        /*
         * When BOTH arms of the guard land in the same block (the CFG
         * builder dedups the identical edge, leaving a single
         * predecessor), the predicate is valid on only one path and is
         * not a block-wide fact -- refining here would delete guards
         * that fail on the other path.
         */
        if (true_edge != false_edge) {
          int lhs = nir_strip_copy_value(f, defs, cmp->a);
          int rhs = nir_strip_copy_value(f, defs, cmp->b);
          nyr_cmp_t relation = cmp->cmp;
          int other = -1;
          if (lhs == root_value) {
            other = rhs;
          } else if (rhs == root_value) {
            other = lhs;
            relation = nyr_cmp_swap_operands(relation);
          }
          if (!true_edge)
            relation = nir_cmp_invert(relation);
          int64_t constant = 0;
          if (other >= 0 && nir_fact_singleton(facts, (size_t)f->next_value,
                                               other, &constant))
            (void)nir_intersect_cmp_bound(range, relation, constant);
        }
      }
    }
    child = pred;
  }
}

static void nir_refine_range_from_edges(const nyr_func_t *f,
                                        const nyr_value_fact_t *facts,
                                        int value, size_t at,
                                        nyr_range_t *range,
                                        nir_range_query_cache_t *cache) {
  if (!f || !facts || !range || at >= f->len || value < 0 ||
      value >= f->next_value)
    return;
  if (!nir_range_query_prepare(f, cache))
    return;
  nir_refine_range_from_edges_impl(f, facts, &cache->cfg, cache->defs, value,
                                   at, range);
}

bool nir_value_range_at_with_cfg(const nyr_func_t *f,
                                 const nyr_value_fact_t *facts,
                                 const nyr_cfg_t *cfg, const int *defs,
                                 int value, size_t at, nyr_range_t *out) {
  if (!f || !facts || !out || value < 0 || value >= f->next_value)
    return false;
  if (!cfg || !defs || !cfg->block_count)
    return nir_value_range_at(f, facts, value, at, out);
  bool have = false;
  if (facts[value].range.has_min || facts[value].range.has_max) {
    *out = facts[value].range;
    have = true;
  } else {
    int def_idx = defs[value];
    if (def_idx >= 0 && (size_t)def_idx < at && (size_t)def_idx < f->len &&
        f->data[(size_t)def_idx].op == NYIR_LOAD_LOCAL) {
      int64_t local = f->data[(size_t)def_idx].imm;
      bool known_unescaped = false;
      for (size_t k = (size_t)def_idx; k > 0; --k) {
        const nyr_inst_t *store = &f->data[k - 1];
        if (store->op == NYIR_STORE_LOCAL && store->imm == local) {
          if (store->a >= 0 && store->a < f->next_value &&
              (facts[store->a].range.has_min ||
               facts[store->a].range.has_max)) {
            *out = facts[store->a].range;
            have = true;
          }
          break;
        }
        if (store->op == NYIR_LABEL || store->op == NYIR_BR ||
            store->op == NYIR_BR_IF)
          break;
        if (!known_unescaped && nir_inst_may_clobber_escaped_local(store)) {
          if (nir_local_address_taken(f, local))
            break;
          known_unescaped = true;
        }
      }
    }
  }
  if (!have)
    *out = (nyr_range_t){0};
  if (out->has_min && out->has_max && out->min == out->max)
    return true;
  if (at < f->len)
    nir_refine_range_from_edges_impl(f, facts, cfg, defs, value, at, out);
  return out->has_min || out->has_max;
}

bool nir_value_range_at_cached(const nyr_func_t *f,
                               const nyr_value_fact_t *facts, int value,
                               size_t at, nyr_range_t *out,
                               nir_range_query_cache_t *cache) {
  if (!cache)
    return nir_value_range_at(f, facts, value, at, out);
  if (!f || !facts || !out || value < 0 || value >= f->next_value)
    return false;
  bool have = false;
  if (facts[value].range.has_min || facts[value].range.has_max) {
    *out = facts[value].range;
    have = true;
  } else {
    /*
     * Fast path: use cached defs (which we need below for edge refinement
     * anyway) so non-LOAD_LOCAL values skip the backward scan completely, and
     * LOAD_LOCAL values jump directly to their def and skip the full-function
     * ADDR_LOCAL scan when no local has its address taken.
     */
    if (nir_range_query_prepare(f, cache) && cache->defs) {
      int def_idx = cache->defs[value];
      if (def_idx >= 0 && (size_t)def_idx < at && (size_t)def_idx < f->len &&
          f->data[(size_t)def_idx].op == NYIR_LOAD_LOCAL) {
        int64_t local = f->data[(size_t)def_idx].imm;
        bool known_unescaped = !cache->has_addr_local;
        for (size_t k = (size_t)def_idx; k > 0; --k) {
          const nyr_inst_t *store = &f->data[k - 1];
          if (store->op == NYIR_STORE_LOCAL && store->imm == local) {
            if (store->a >= 0 && store->a < f->next_value &&
                (facts[store->a].range.has_min ||
                 facts[store->a].range.has_max)) {
              *out = facts[store->a].range;
              have = true;
            }
            break;
          }
          if (store->op == NYIR_LABEL || store->op == NYIR_BR ||
              store->op == NYIR_BR_IF)
            break;
          if (!known_unescaped && nir_inst_may_clobber_escaped_local(store)) {
            if (nir_local_address_taken(f, local))
              break;
            known_unescaped = true;
          }
        }
      }
    } else {
      have = nir_recover_load_local_range(f, facts, value, at, out);
    }
  }
  if (!have)
    *out = (nyr_range_t){0};
  /*
   * Intersecting edge bounds cannot narrow a singleton. Contradictory
   * bounds are ignored by nir_intersect_cmp_bound, so they cannot change it
   * either. Avoid rebuilding the CFG and definition map for this common case.
   */
  if (out->has_min && out->has_max && out->min == out->max)
    return true;
  if (at < f->len)
    nir_refine_range_from_edges(f, facts, value, at, out, cache);
  return out->has_min || out->has_max;
}

bool nir_value_range_at(const nyr_func_t *f, const nyr_value_fact_t *facts,
                        int value, size_t at, nyr_range_t *out) {
  nir_range_query_cache_t cache = {.manual_invalidation = true};
  bool result = nir_value_range_at_cached(f, facts, value, at, out, &cache);
  nir_range_query_cache_free(&cache);
  return result;
}

bool nir_operands_same_value_defs(const nyr_func_t *f, int a, int b,
                                 size_t at, const int *defs, size_t ndefs) {
  if (a >= 0 && a == b)
    return true;
  if (!f || a < 0 || b < 0 || at > f->len)
    return false;
  size_t ia = 0;
  size_t ib = 0;
  bool have_a = false;
  bool have_b = false;
  /*
   * The caller can supply a definition map for the unchanged instruction
   * layout. Only use entries strictly before the querying instruction.
   */
  if (defs && (size_t)a < ndefs && (size_t)b < ndefs) {
    int pa = defs[a], pb = defs[b];
    if (pa >= 0 && (size_t)pa < at && f->data[pa].dst == a) {
      ia = (size_t)pa;
      have_a = true;
    }
    if (pb >= 0 && (size_t)pb < at && f->data[pb].dst == b) {
      ib = (size_t)pb;
      have_b = true;
    }
  }
  for (size_t j = at; j > 0 && (!have_a || !have_b); --j) {
    const nyr_inst_t *def = &f->data[j - 1];
    if (!have_a && def->dst == a) {
      ia = j - 1;
      have_a = true;
    }
    if (!have_b && def->dst == b) {
      ib = j - 1;
      have_b = true;
    }
  }
  if (!have_a || !have_b)
    return false;
  const nyr_inst_t *da = &f->data[ia];
  const nyr_inst_t *db = &f->data[ib];
  if (da->op == NYIR_COPY && da->a == b)
    return true;
  if (db->op == NYIR_COPY && db->a == a)
    return true;
  if (da->op == NYIR_COPY && db->op == NYIR_COPY && da->a >= 0 &&
      da->a == db->a)
    return true;
  if (da->op == NYIR_LOAD_LOCAL && db->op == NYIR_LOAD_LOCAL &&
      da->imm == db->imm) {
    size_t lo = ia < ib ? ia : ib;
    size_t hi = ia < ib ? ib : ia;
    int64_t local = da->imm;
    /*
     * Most adjacent loads have no intervening clobber. Only scan for an
     * escaping address when that information can change the answer.
     */
    bool known_unescaped = false;
    for (size_t k = lo + 1; k < hi; ++k) {
      const nyr_inst_t *mid = &f->data[k];
      if (mid->op == NYIR_STORE_LOCAL && mid->imm == local)
        return false;
      if (mid->op == NYIR_LABEL || mid->op == NYIR_BR || mid->op == NYIR_BR_IF)
        return false;
      if (!known_unescaped && nir_inst_may_clobber_escaped_local(mid)) {
        if (nir_local_address_taken(f, local))
          return false;
        known_unescaped = true;
      }
    }
    return true;
  }
  return false;
}

bool nir_operands_same_value(const nyr_func_t *f, int a, int b, size_t at) {
  return nir_operands_same_value_defs(f, a, b, at, NULL, 0);
}

bool nir_range_excludes_int64_min(const nyr_range_t *r) {
  return r && r->has_min && r->min > INT64_MIN;
}

int nir_find_block_const0(const nyr_func_t *f, size_t at) {
  if (!f)
    return -1;
  int found = -1;
  for (size_t j = 0; j < at; ++j) {
    const nyr_inst_t *in = &f->data[j];
    if (in->op == NYIR_LABEL) {
      found = -1;
      continue;
    }
    if (in->op == NYIR_CONST_I64 && in->dst >= 0 && in->imm == 0)
      found = in->dst;
  }
  return found;
}

bool nir_rewrite_shl(nyr_func_t *f, size_t *i, int src, int shift) {
  if (!f || !i || *i >= f->len || src < 0 || shift <= 0 || shift >= 63)
    return false;
  int dst = f->data[*i].dst;
  if (dst < 0)
    return false;
  int shift_val = f->next_value++;
  if (f->len + 1 > f->cap) {
    size_t new_cap = f->cap ? f->cap * 2 : 64;
    if (new_cap < f->cap || new_cap > SIZE_MAX / sizeof(nyr_inst_t))
      return false;
    nyr_inst_t *new_data =
        (nyr_inst_t *)realloc(f->data, new_cap * sizeof(nyr_inst_t));
    if (!new_data)
      return false;
    f->data = new_data;
    f->cap = new_cap;
  }
  memmove(&f->data[*i + 1], &f->data[*i], (f->len - *i) * sizeof(nyr_inst_t));
  f->len++;
  f->data[*i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                             .dst = shift_val,
                             .a = -1,
                             .b = -1,
                             .imm = (int64_t)shift};
  (*i)++;
  f->data[*i] = (nyr_inst_t){.op = NYIR_SHL_I64,
                             .dst = dst,
                             .a = src,
                             .b = shift_val,
                             .effects = NYIR_EFFECT_NONE};
  return true;
}

bool nir_rewrite_neg(nyr_func_t *f, size_t *i, int src) {
  if (!f || !i || *i >= f->len || src < 0)
    return false;
  int dst = f->data[*i].dst;
  if (dst < 0)
    return false;
  int zero = nir_find_block_const0(f, *i);
  if (zero < 0) {
    zero = f->next_value++;
    if (f->len + 1 > f->cap) {
      size_t new_cap = f->cap ? f->cap * 2 : 64;
      if (new_cap < f->cap || new_cap > SIZE_MAX / sizeof(nyr_inst_t))
        return false;
      nyr_inst_t *new_data =
          (nyr_inst_t *)realloc(f->data, new_cap * sizeof(nyr_inst_t));
      if (!new_data)
        return false;
      f->data = new_data;
      f->cap = new_cap;
    }
    memmove(&f->data[*i + 1], &f->data[*i], (f->len - *i) * sizeof(nyr_inst_t));
    f->len++;
    f->data[*i] = (nyr_inst_t){
        .op = NYIR_CONST_I64, .dst = zero, .a = -1, .b = -1, .imm = 0};
    (*i)++;
  }
  f->data[*i] = (nyr_inst_t){.op = NYIR_SUB_I64,
                             .dst = dst,
                             .a = zero,
                             .b = src,
                             .effects = NYIR_EFFECT_NONE};
  return true;
}

size_t nir_next_non_nop(const nyr_func_t *f, size_t start) {
  if (!f)
    return 0;
  for (size_t i = start; i < f->len; ++i) {
    if (f->data[i].op != NYIR_NOP)
      return i;
  }
  return f->len;
}

bool nir_remap_value(const int *map, int map_len, int value, int *out) {
  if (!out)
    return false;
  if (value < 0) {
    *out = value;
    return true;
  }
  if (!map || value >= map_len || map[value] < 0)
    return false;
  *out = map[value];
  return true;
}

bool nir_ensure_inst_space(nyr_func_t *f, size_t extra) {
  if (!f)
    return false;
  if (f->len + extra <= f->cap)
    return true;
  size_t new_cap = f->cap ? f->cap : 64;
  while (new_cap < f->len + extra)
    new_cap *= 2;
  nyr_inst_t *new_data =
      (nyr_inst_t *)realloc(f->data, new_cap * sizeof(nyr_inst_t));
  if (!new_data)
    return false;
  f->data = new_data;
  f->cap = new_cap;
  return true;
}

bool nyr_has_control_flow(const nyr_func_t *f) {
  if (!f)
    return false;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_op_t op = f->data[i].op;
    if (op == NYIR_LABEL || op == NYIR_BR || op == NYIR_BR_IF)
      return true;
  }
  return false;
}

bool nyr_may_have_loop(const nyr_func_t *f) {
  if (!f || f->len == 0)
    return false;
  /*
   * A cycle needs at least one edge to an earlier block (or itself).
   * Most functions have only forward branches. A small conservative label
   * filter avoids building a CFG and dominator tree just to reject them.
   * Collisions only trigger the existing exact analysis. Indirect branches
   * and asm-goto also take that path.
   */
  uint64_t seen_labels = 0;
  bool possible_loop = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL) {
      seen_labels |= UINT64_C(1) << ((uint64_t)in->imm & 63u);
    } else if ((in->op == NYIR_BR || in->op == NYIR_BR_IF) &&
               (seen_labels & (UINT64_C(1) << ((uint64_t)in->imm & 63u)))) {
      possible_loop = true;
      break;
    } else if (in->op == NYIR_BR_INDIRECT ||
               (in->op == NYIR_INLINE_ASM &&
                (in->imm == -14 || in->imm == -82 || in->imm == -83))) {
      possible_loop = true;
      break;
    }
  }
  return possible_loop;
}

bool nyr_has_loop(const nyr_func_t *f) {
  if (!nyr_may_have_loop(f))
    return false;
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg))
    return false;
  bool has = false;
  if (cfg.backedge_edges) {
    for (size_t p = 0; p < cfg.block_count && !has; ++p) {
      for (size_t e = cfg.succ_offsets[p]; e < cfg.succ_offsets[p + 1]; ++e) {
        if (cfg.backedge_edges[e]) {
          has = true;
          break;
        }
      }
    }
  }
  nyr_cfg_free(&cfg);
  return has;
}

bool nyr_has_local_mem(const nyr_func_t *f) {
  if (!f)
    return false;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_op_t op = f->data[i].op;
    if (op == NYIR_LOAD_LOCAL || op == NYIR_STORE_LOCAL ||
        op == NYIR_ADDR_LOCAL)
      return true;
  }
  return false;
}

/*
 * SSA def index: defs[v] = instruction index of the definition of value v,
 * or -1 when v has no in-function definition (parameter, undef, unseen call
 * result).  Returns NULL on allocation failure; callers free() the result.
 */
int *nyr_build_defs(const nyr_func_t *f) {
  if (!f || f->next_value <= 0)
    return NULL;
  int *defs = malloc((size_t)f->next_value * sizeof(*defs));
  if (!defs)
    return NULL;
  for (int v = 0; v < f->next_value; ++v)
    defs[v] = -1;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].dst >= 0 && f->data[i].dst < f->next_value)
      defs[f->data[i].dst] = (int)i;
  return defs;
}

size_t nyr_count_nops(const nyr_func_t *f) {
  size_t n = 0;
  if (!f)
    return 0;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_NOP)
      n++;
  return n;
}

/*
 * Compaction threshold: compact when at least this fraction of the
 * instruction array is dead NOPs.  One eighth of the array.
 */
#define NYIR_COMPACT_SPARSE_DIVISOR 8u

bool nyr_compact_if_sparse_with_changes(nyr_func_t *f, bool *any_change) {
  if (any_change)
    *any_change = false;
  if (!f || f->len == 0)
    return true;
  size_t nops = nyr_count_nops(f);
  size_t min_nops = f->len / NYIR_COMPACT_SPARSE_DIVISOR +
                    (f->len % NYIR_COMPACT_SPARSE_DIVISOR != 0);
  if (nops >= 2 && nops >= min_nops)
    return nyr_compact_with_changes(f, any_change);
  return true;
}

bool nyr_compact_if_sparse(nyr_func_t *f) {
  bool changed = false;
  return nyr_compact_if_sparse_with_changes(f, &changed);
}

size_t nyr_block_last_non_nop(const nyr_func_t *f, const nyr_cfg_t *cfg,
                              size_t block) {
  if (!f || !cfg || block >= cfg->block_count)
    return 0;
  size_t start = cfg->block_start[block];
  size_t end = cfg->block_end[block];
  if (end > f->len)
    end = f->len;
  while (end > start && f->data[end - 1].op == NYIR_NOP)
    --end;
  return end;
}

bool nyr_post_inline_global_promote_disabled(void) {
  static _Atomic int disabled = -1;
  return ny_env_flag_cached(&disabled, "NYTRIX_NO_POST_INLINE_GLOBAL_PROMOTE",
                            false);
}

bool nyr_emit_ctl(nyr_func_t *f, nyr_op_t op, int a, int64_t label) {
  nyr_inst_t in = {.op = op, .dst = -1, .a = a, .b = -1, .c = -1, .d = -1,
                   .e = -1, .f = -1, .imm = label};
  size_t before = f->len;
  nyr_ir_emit(f, in);
  return f->len == before + 1;
}

void nyr_inst_buf_free(nyr_inst_buf_t *b) {
  for (size_t i = 0; i < b->len; ++i)
    nyr_inst_discard(&b->data[i]);
  free(b->data);
  b->data = NULL;
  b->len = b->cap = 0;
}

bool nyr_insert_insts(nyr_func_t *f, size_t at, const nyr_inst_t *ins,
                      size_t n) {
  if (!n)
    return true;
  if (!nir_ensure_inst_space(f, n))
    return false;
  memmove(&f->data[at + n], &f->data[at], (f->len - at) * sizeof(*f->data));
  memcpy(&f->data[at], ins, n * sizeof(*ins));
  f->len += n;
  return true;
}

bool nyr_insert_inst(nyr_func_t *f, size_t at, nyr_inst_t in) {
  return nyr_insert_insts(f, at, &in, 1);
}

size_t nyr_block_insert_tail(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             size_t block) {
  size_t end = nyr_block_last_non_nop(f, cfg, block);
  if (end > cfg->block_start[block]) {
    nyr_op_t op = f->data[end - 1].op;
    if (op == NYIR_BR || op == NYIR_BR_IF || op == NYIR_RET)
      return end - 1;
  }
  return end;
}

size_t nyr_block_insert_head(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             size_t block) {
  size_t at = cfg->block_start[block];
  size_t end = cfg->block_end[block];
  while (at < end && (f->data[at].op == NYIR_LABEL ||
                      f->data[at].op == NYIR_PHI || f->data[at].op == NYIR_NOP))
    ++at;
  return at;
}

int64_t nyr_fresh_label(const nyr_func_t *f) {
  if (!f)
    return -1;
  int64_t max_label = -1;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if ((in->op == NYIR_LABEL || in->op == NYIR_BR || in->op == NYIR_BR_IF) &&
        in->imm > max_label)
      max_label = in->imm;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].predecessor_label > max_label)
        max_label = in->phi_incoming[k].predecessor_label;
  }
  return max_label == INT64_MAX ? -1 : max_label + 1;
}

size_t nyr_block_count(const nyr_func_t *f) {
  if (!f || f->len == 0)
    return 0;
  size_t count = 1;
  for (size_t i = 1; i < f->len; ++i) {
    nyr_op_t prev = f->data[i - 1].op;
    if (f->data[i].op == NYIR_LABEL || prev == NYIR_BR || prev == NYIR_BR_IF ||
        prev == NYIR_RET)
      ++count;
  }
  return count;
}

static inline uint64_t nyr_fp_mix(uint64_t h) {
  h ^= h >> 30;
  h *= UINT64_C(0xbf58476d1ce4e5b9);
  h ^= h >> 27;
  h *= UINT64_C(0x94d049bb133111eb);
  return h ^ (h >> 31);
}

static inline uint64_t nyr_fp_step(uint64_t h, uint64_t v) {
  return (h ^ v) * UINT64_C(0x9e3779b97f4a7c15);
}

uint64_t nyr_debug_fingerprint(const nyr_func_t *f) {
  uint64_t h0 = UINT64_C(1469598103934665603);
  uint64_t h1 = UINT64_C(0x9e3779b97f4a7c15);
  if (!f)
    return h0;
  h0 = nyr_fp_step(h0, (uint64_t)f->len);
  h1 = nyr_fp_step(h1, (uint64_t)f->next_value);
  h0 = nyr_fp_step(h0, (uint64_t)f->param_count);
  for (size_t i = 0; i < f->param_count; ++i)
    h0 = nyr_fp_step(h0, (uint64_t)(f->param_types ? f->param_types[i] : NYIR_PARAM_I64));
  for (size_t i = 0; i < f->param_count; ++i)
    h1 = nyr_fp_step(h1, (uint64_t)(f->param_abi ? f->param_abi[i] : 0));
  h0 = nyr_fp_step(h0, (uint64_t)f->return_aggregate_size ^
                           ((uint64_t)f->i386_regparm << 32) ^
                           ((uint64_t)f->i386_wide_params << 40));
  h1 = nyr_fp_step(h1, (uint64_t)f->return_aggregate_classes[0] ^
                           ((uint64_t)f->return_aggregate_classes[1] << 32));
  h0 = nyr_fp_step(h0, (uint64_t)f->source_param_count);
  for (size_t i = 0; i < f->source_param_count; ++i)
    h1 = nyr_fp_step(h1, (uint64_t)(f->source_param_widths ? f->source_param_widths[i] : 0));
  const char *last_dbg_file = NULL;
  uint64_t last_dbg_file_hash = 0;
  const char *last_sym = NULL;
  uint64_t last_sym_hash = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    /*
     * Two independent multiply-xor lanes avoid ~36 serial FNV-1a multiplies
     * per instruction while covering every semantic and diagnostic field.
     */
    uint64_t p0 = ((uint64_t)(uint32_t)in->op) |
                  ((uint64_t)(uint32_t)in->cmp << 16) |
                  ((uint64_t)(uint32_t)in->scalar_class << 24) |
                  ((uint64_t)(uint32_t)in->dst << 32);
    uint64_t p1 = ((uint64_t)(uint32_t)in->a) |
                  ((uint64_t)(uint32_t)in->b << 32);
    uint64_t p2 = ((uint64_t)(uint32_t)in->c) |
                  ((uint64_t)(uint32_t)in->d << 32);
    uint64_t p3 = ((uint64_t)(uint32_t)in->e) |
                  ((uint64_t)(uint32_t)in->f << 32);
    uint64_t p4 = ((uint64_t)in->flags) ^ ((uint64_t)in->effects << 17) ^
                  ((uint64_t)in->i386_wide_args << 33) ^
                  ((uint64_t)in->semantic_ownership << 41) ^
                  ((uint64_t)in->semantic_mutable << 45) ^
                  ((uint64_t)in->alias_class << 49);
    uint64_t p5 = ((uint64_t)in->ret_aggregate_size) ^
                  ((uint64_t)in->ret_aggregate_classes[0] << 24) ^
                  ((uint64_t)in->ret_aggregate_classes[1] << 40);
    h0 = (h0 ^ p0 ^ (p2 * UINT64_C(0x517cc1b727220a95)) ^ (uint64_t)in->imm) *
         UINT64_C(0x9e3779b97f4a7c15);
    h1 = (h1 ^ p1 ^ (p3 * UINT64_C(0x94d049bb133111eb)) ^ p4 ^ p5) *
         UINT64_C(0xbf58476d1ce4e5b9);
    if (in->range.has_min || in->range.has_max) {
      h0 = nyr_fp_step(h0, ((uint64_t)in->range.has_min) |
                               ((uint64_t)in->range.has_max << 1) |
                               ((uint64_t)in->range.min << 2));
      h1 = nyr_fp_step(h1, (uint64_t)in->range.max ^ ((uint64_t)in->range.has_max << 63));
    }
    if (in->debug.file || in->debug.line || in->debug.column) {
      if (in->debug.file && in->debug.file != last_dbg_file) {
        uint64_t fh = UINT64_C(1469598103934665603);
        for (const unsigned char *p = (const unsigned char *)in->debug.file; *p;
             ++p) {
          fh = (fh ^ (uint64_t)(*p)) * UINT64_C(1099511628211);
        }
        last_dbg_file = in->debug.file;
        last_dbg_file_hash = fh;
      }
      uint64_t dpos = ((uint64_t)(uint32_t)in->debug.line << 32) |
                      (uint64_t)(uint32_t)in->debug.column;
      h0 = nyr_fp_step(h0, (in->debug.file ? last_dbg_file_hash : 0u) ^ dpos);
    }
    if (in->op == NYIR_CALL) {
      const size_t sc_bytes = sizeof(in->arg_scalar_classes);
      for (size_t k = 0; k + 8 <= sc_bytes; k += 8) {
        uint64_t w;
        memcpy(&w, (const uint8_t *)in->arg_scalar_classes + k, 8);
        h1 = nyr_fp_step(h1, w);
      }
      for (size_t k = (sc_bytes & ~(size_t)7); k < sc_bytes; ++k)
        h1 = nyr_fp_step(h1, (uint64_t)in->arg_scalar_classes[k]);
      for (size_t k = 0; k < NYIR_CALL_MAX_ARGS / 32; ++k) {
        h0 = nyr_fp_step(h0, (uint64_t)in->arg_ownership[k]);
        h1 = nyr_fp_step(h1, (uint64_t)in->arg_contracts[k]);
      }
      if (in->arg_sizes && in->imm >= 0 && in->imm <= NYIR_CALL_MAX_ARGS) {
        for (size_t k = 0; k < (size_t)in->imm; ++k)
          h0 = nyr_fp_step(h0, (uint64_t)in->arg_sizes[k]);
      }
    }
    if (in->symbol) {
      if (in->symbol != last_sym) {
        uint64_t sh = UINT64_C(1469598103934665603);
        for (const unsigned char *p = (const unsigned char *)in->symbol; *p;
             ++p) {
          sh = (sh ^ (uint64_t)(*p)) * UINT64_C(1099511628211);
        }
        last_sym = in->symbol;
        last_sym_hash = sh;
      }
      h0 = nyr_fp_step(h0, last_sym_hash ^ 0xffu);
    }
    if (in->extra_args_len || in->phi_incoming_len) {
      h1 = nyr_fp_step(h1, ((uint64_t)in->extra_args_len << 32) |
                               (uint64_t)in->phi_incoming_len);
      for (size_t k = 0; k < in->extra_args_len; ++k)
        h0 = nyr_fp_step(h0, (uint64_t)in->extra_args[k]);
      for (size_t k = 0; k < in->phi_incoming_len; ++k) {
        h1 = nyr_fp_step(h1, (uint64_t)in->phi_incoming[k].predecessor_label ^
                                 ((uint64_t)(uint32_t)in->phi_incoming[k].value << 32));
      }
    }
  }
  return nyr_fp_mix(h0 ^ (h1 * UINT64_C(0x517cc1b727220a95)));
}

static int nyr_debug_value_id(const int *value_map, size_t value_count,
                              int value) {
  return value >= 0 && (size_t)value < value_count &&
                 value_map[value] >= 0
             ? value_map[value]
             : value;
}

static int64_t nyr_debug_label_id(const int64_t *old_labels,
                                  const int64_t *new_labels,
                                  size_t label_count, int64_t label) {
  for (size_t i = 0; i < label_count; ++i)
    if (old_labels[i] == label)
      return new_labels[i];
  return label;
}

uint64_t nyr_debug_semantic_fingerprint(const nyr_func_t *f) {
  if (!f)
    return nyr_debug_fingerprint(NULL);
  nyr_func_t normalized = {0};
  if (!nyr_ir_func_clone(f, &normalized))
    return nyr_debug_fingerprint(f);

  size_t value_count = f->next_value > 0 ? (size_t)f->next_value : 0;
  int *value_map =
      value_count ? ny_malloc_array(value_count, sizeof(*value_map)) : NULL;
  size_t label_count = 0;
  for (size_t i = 0; i < f->len; ++i)
    label_count += f->data[i].op == NYIR_LABEL;
  int64_t *old_labels =
      label_count ? ny_malloc_array(label_count, sizeof(*old_labels)) : NULL;
  int64_t *new_labels =
      label_count ? ny_malloc_array(label_count, sizeof(*new_labels)) : NULL;
  if ((value_count && !value_map) ||
      (label_count && (!old_labels || !new_labels))) {
    free(value_map);
    free(old_labels);
    free(new_labels);
    nyr_ir_func_free(&normalized);
    return nyr_debug_fingerprint(f);
  }

  for (size_t i = 0; i < value_count; ++i)
    value_map[i] = -1;
  size_t next_value = 0;
  for (size_t i = 0; i < f->len; ++i) {
    int dst = f->data[i].dst;
    if (dst >= 0 && (size_t)dst < value_count && value_map[dst] < 0)
      value_map[dst] = (int)next_value++;
  }
  size_t next_label = 0;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op != NYIR_LABEL)
      continue;
    int64_t label = f->data[i].imm;
    bool seen = false;
    for (size_t j = 0; j < next_label; ++j)
      seen |= old_labels[j] == label;
    if (!seen) {
      old_labels[next_label] = label;
      new_labels[next_label] = (int64_t)next_label;
      ++next_label;
    }
  }

  for (size_t i = 0; i < normalized.len; ++i) {
    nyr_inst_t *in = &normalized.data[i];
    in->dst = nyr_debug_value_id(value_map, value_count, in->dst);
    in->a = nyr_debug_value_id(value_map, value_count, in->a);
    in->b = nyr_debug_value_id(value_map, value_count, in->b);
    if (in->op == NYIR_INLINE_ASM &&
        (in->imm == -14 || in->imm == -82 || in->imm == -83))
      in->c = (int)nyr_debug_label_id(old_labels, new_labels, next_label,
                                      in->c);
    else
      in->c = nyr_debug_value_id(value_map, value_count, in->c);
    in->d = nyr_debug_value_id(value_map, value_count, in->d);
    in->e = nyr_debug_value_id(value_map, value_count, in->e);
    in->f = nyr_debug_value_id(value_map, value_count, in->f);
    if (in->op == NYIR_LABEL || in->op == NYIR_BR ||
        in->op == NYIR_BR_IF)
      in->imm = nyr_debug_label_id(old_labels, new_labels, next_label,
                                   in->imm);
    for (size_t j = 0; j < in->extra_args_len; ++j)
      in->extra_args[j] =
          nyr_debug_value_id(value_map, value_count, in->extra_args[j]);
    for (size_t j = 0; j < in->phi_incoming_len; ++j) {
      in->phi_incoming[j].predecessor_label = nyr_debug_label_id(
          old_labels, new_labels, next_label,
          in->phi_incoming[j].predecessor_label);
      in->phi_incoming[j].value = nyr_debug_value_id(
          value_map, value_count, in->phi_incoming[j].value);
    }
  }
  normalized.next_value = (int)next_value;
  uint64_t hash = nyr_debug_fingerprint(&normalized);
  free(value_map);
  free(old_labels);
  free(new_labels);
  nyr_ir_func_free(&normalized);
  return hash;
}

void nyr_pass_tag(char *buf, size_t n, const char *pass_name) {
  if (!buf || n < 4) {
    if (buf && n)
      buf[0] = '\0';
    return;
  }
  size_t j = 0;
  buf[j++] = '<';
  for (size_t i = 0; pass_name && pass_name[i] && j + 2 < n; ++i) {
    char c = pass_name[i];
    if (c == '_' || c == ' ')
      c = '-';
    else if (c == '(' || c == ')')
      continue;
    buf[j++] = c;
  }
  buf[j++] = '>';
  buf[j] = '\0';
}

/*
 * Fold a float binary operation when both operands are constant.  Returns true
 * and writes the bit-pattern result into *out_imm and *out_kind when the fold
 * is valid (no div-by-zero).
 */
bool nyr_float_fold_binary(nyr_op_t op, int64_t a_imm, int64_t b_imm,
                           unsigned char kind, int64_t *out_imm,
                           unsigned char *out_kind) {
  if (kind != 2 && kind != 3)
    return false;
  bool is_f32 = kind == 3;
  double av, bv, r = 0.0;
  if (is_f32) {
    uint32_t au = (uint32_t)(unsigned)a_imm;
    uint32_t bu = (uint32_t)(unsigned)b_imm;
    float af, bf;
    memcpy(&af, &au, sizeof(af));
    memcpy(&bf, &bu, sizeof(bf));
    av = (double)af;
    bv = (double)bf;
  } else {
    memcpy(&av, &a_imm, sizeof(av));
    memcpy(&bv, &b_imm, sizeof(bv));
  }
  bool ok = false;
  switch (op) {
  case NYIR_ADD_F64:
  case NYIR_ADD_F32:
    r = av + bv;
    ok = true;
    break;
  case NYIR_SUB_F64:
  case NYIR_SUB_F32:
    r = av - bv;
    ok = true;
    break;
  case NYIR_MUL_F64:
  case NYIR_MUL_F32:
    r = av * bv;
    ok = true;
    break;
  case NYIR_DIV_F64:
    if (bv != 0.0) {
      r = av / bv;
      ok = true;
    }
    break;
  case NYIR_DIV_F32:
    if ((float)bv != 0.0f) {
      r = (double)((float)av / (float)bv);
      ok = true;
    }
    break;
  default:
    break;
  }
  if (!ok)
    return false;
  if (is_f32) {
    float rf = (float)r;
    uint32_t bits = 0;
    memcpy(&bits, &rf, sizeof(bits));
    *out_imm = (int64_t)bits;
    *out_kind = 3;
  } else {
    memcpy(out_imm, &r, sizeof(*out_imm));
    *out_kind = 2;
  }
  return true;
}
