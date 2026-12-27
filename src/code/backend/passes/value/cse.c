/*
 * Common-subexpression elimination: detects and deduplicates
 * repeated computations with identical operands within a basic block.
 */
#include "base/common.h"
#include "base/compat.h"
#include "base/debug.h"
#include "base/parallel.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/*
 * CSE: Common Subexpression Elimination (single linear scan)
 *
 * In SSA form, two pure scalar instructions computing the same operation on
 * the same SSA inputs produce the same result. The key includes all six
 * inline operands, predicate, immediate, ABI flags, and symbol, so audited
 * pure calls can participate without conflating helpers or return classes.
 * Unknown calls and memory barriers split the scan because they may observe
 * or invalidate state.
 */
typedef struct {
  nyr_op_t op;
  int a, b, c, d, e, f;
  nyr_cmp_t cmp;
  int64_t imm;
  unsigned flags;
  unsigned effects;
  nyr_scalar_class_t scalar_class;
  uint8_t semantic_ownership;
  bool semantic_mutable;
  uint32_t alias_class;
  nyr_range_t range;
  uint64_t arg_scalar_classes[NYIR_CALL_MAX_ARGS / 16];
  uint64_t arg_ownership[NYIR_CALL_MAX_ARGS / 32];
  uint64_t arg_contracts[NYIR_CALL_MAX_ARGS / 32];
  const char *symbol;
  const int *extra_args;
  size_t extra_args_len;
  const uint32_t *arg_sizes;
  uint32_t ret_aggregate_size;
  uint8_t ret_aggregate_classes[2];
  int dst;
} cse_entry_t;

#define CSE_STACK_TABLE_SIZE 256

static uint64_t cse_hash_symbol(const char *symbol) {
  uint64_t h = UINT64_C(1469598103934665603);
  if (!symbol)
    return h;
  for (const unsigned char *p = (const unsigned char *)symbol; *p; ++p) {
    h ^= *p;
    h *= UINT64_C(1099511628211);
  }
  return h;
}

static bool cse_is_commutative(nyr_op_t op) {
  return op == NYIR_ADD_I64 || op == NYIR_MUL_I64 || op == NYIR_AND_I64 ||
         op == NYIR_OR_I64 || op == NYIR_XOR_I64 || op == NYIR_ADD_F64 ||
         op == NYIR_MUL_F64 || op == NYIR_ADD_F32 || op == NYIR_MUL_F32;
}

static size_t cse_hash(const nyr_inst_t *in, size_t cap) {
  uint64_t h = (uint64_t)(unsigned)in->op * UINT64_C(2654435761);
  int a = in->a, b = in->b;
  if (cse_is_commutative(in->op) && a > b) {
    int tmp = a;
    a = b;
    b = tmp;
  }
#define CSE_MIX(v, k) h ^= (uint64_t)(unsigned)((v) + 1) * UINT64_C(k)
  CSE_MIX(a, 1610612741);
  CSE_MIX(b, 805306457);
  CSE_MIX(in->c, 122949829);
  CSE_MIX(in->d, 433494437);
  CSE_MIX(in->e, 2971215073);
  CSE_MIX(in->f, 2777789003);
#undef CSE_MIX
  h ^= (uint64_t)in->cmp * UINT64_C(402653189);
  h ^= (uint64_t)(uint32_t)(in->imm >> 32) * UINT64_C(2246822519);
  h ^= (uint64_t)(uint32_t)in->imm * UINT64_C(3266489917);
  h ^= (uint64_t)in->flags * UINT64_C(668265263);
  h ^= (uint64_t)in->effects * UINT64_C(374761393);
  h ^= (uint64_t)in->scalar_class * UINT64_C(2246822519);
  h ^= (uint64_t)in->semantic_ownership * UINT64_C(3266489917);
  h ^= (uint64_t)in->semantic_mutable * UINT64_C(668265263);
  h ^= (uint64_t)in->alias_class * UINT64_C(2971215073);
  h ^= (uint64_t)in->range.has_min * UINT64_C(2777789003);
  h ^= (uint64_t)in->range.has_max * UINT64_C(2246822519);
  h ^= (uint64_t)in->range.min * UINT64_C(3266489917);
  h ^= (uint64_t)in->range.max * UINT64_C(668265263);
  for (size_t k = 0; k < NYIR_CALL_MAX_ARGS / 16; ++k)
    h ^= in->arg_scalar_classes[k] *
         (UINT64_C(374761393) + (uint64_t)k * UINT64_C(2971215073));
  for (size_t k = 0; k < NYIR_CALL_MAX_ARGS / 32; ++k)
    h ^= (uint64_t)in->arg_ownership[k] *
         (UINT64_C(3266489917) + (uint64_t)k * UINT64_C(668265263));
  for (size_t k = 0; k < NYIR_CALL_MAX_ARGS / 32; ++k)
    h ^= in->arg_contracts[k] *
         (UINT64_C(2246822519) + (uint64_t)k * UINT64_C(374761393));
  h ^= (uint64_t)in->ret_aggregate_size * UINT64_C(374761393);
  h ^= (uint64_t)in->ret_aggregate_classes[0] * UINT64_C(2246822519);
  h ^= (uint64_t)in->ret_aggregate_classes[1] * UINT64_C(3266489917);
  h ^= cse_hash_symbol(in->symbol);
  h ^= (uint64_t)in->extra_args_len * UINT64_C(374761393);
  for (size_t k = 0; k < in->extra_args_len; ++k)
    h ^= (uint64_t)(unsigned)(in->extra_args[k] + 1) *
         (UINT64_C(668265263) + (uint64_t)k * UINT64_C(2246822519));
  if (in->op == NYIR_CALL && in->imm > 0) {
    for (int64_t k = 0; k < in->imm; ++k) {
      uint32_t arg_size = in->arg_sizes ? in->arg_sizes[k] : 0u;
      h ^= (uint64_t)arg_size *
           (UINT64_C(374761393) + (uint64_t)k * UINT64_C(668265263));
    }
  }
  return (size_t)(h % cap);
}

static bool cse_symbol_equal(const char *a, const char *b) {
  if (a == b)
    return true;
  return a && b && strcmp(a, b) == 0;
}

static bool cse_same_key(const cse_entry_t *e, const nyr_inst_t *in) {
  if (!e || !in || e->op != in->op || e->c != in->c || e->d != in->d ||
      e->e != in->e || e->f != in->f || e->cmp != in->cmp ||
      e->imm != in->imm || e->flags != in->flags || e->effects != in->effects ||
      e->scalar_class != in->scalar_class ||
      e->semantic_ownership != in->semantic_ownership ||
      e->semantic_mutable != in->semantic_mutable ||
      e->alias_class != in->alias_class ||
      e->range.has_min != in->range.has_min ||
      e->range.has_max != in->range.has_max || e->range.min != in->range.min ||
      e->range.max != in->range.max ||
      e->ret_aggregate_size != in->ret_aggregate_size ||
      e->ret_aggregate_classes[0] != in->ret_aggregate_classes[0] ||
      e->ret_aggregate_classes[1] != in->ret_aggregate_classes[1] ||
      !cse_symbol_equal(e->symbol, in->symbol) ||
      e->extra_args_len != in->extra_args_len)
    return false;
  for (size_t k = 0; k < NYIR_CALL_MAX_ARGS / 16; ++k)
    if (e->arg_scalar_classes[k] != in->arg_scalar_classes[k])
      return false;
  if (memcmp(e->arg_ownership, in->arg_ownership, sizeof(e->arg_ownership)) !=
      0)
    return false;
  if (memcmp(e->arg_contracts, in->arg_contracts, sizeof(e->arg_contracts)) !=
      0)
    return false;

  bool op_match =
      (e->a == in->a && e->b == in->b) ||
      (cse_is_commutative(in->op) && e->a == in->b && e->b == in->a);
  if (!op_match)
    return false;
  for (size_t k = 0; k < in->extra_args_len; ++k)
    if (!e->extra_args || e->extra_args[k] != in->extra_args[k])
      return false;
  if (in->op == NYIR_CALL && in->imm > 0) {
    for (int64_t k = 0; k < in->imm; ++k) {
      uint32_t left = e->arg_sizes ? e->arg_sizes[k] : 0u;
      uint32_t right = in->arg_sizes ? in->arg_sizes[k] : 0u;
      if (left != right)
        return false;
    }
  }
  return true;
}

static bool cse_lookup(const cse_entry_t *table, const nyr_inst_t *in,
                       size_t cap, int *out_dst) {
  size_t idx = cse_hash(in, cap);
  for (size_t probe = 0; probe < cap; ++probe) {
    const cse_entry_t *e = &table[idx];
    if (e->dst < 0)
      return false;
    if (cse_same_key(e, in)) {
      *out_dst = e->dst;
      return true;
    }
    idx = (idx + 1) % cap;
  }
  return false;
}

static void cse_insert(cse_entry_t *table, const nyr_inst_t *in, size_t cap,
                       int dst) {
  size_t idx = cse_hash(in, cap);
  for (size_t probe = 0; probe < cap; ++probe) {
    cse_entry_t *e = &table[idx];
    if (e->dst < 0) {
      e->op = in->op;
      e->a = in->a;
      e->b = in->b;
      e->c = in->c;
      e->d = in->d;
      e->e = in->e;
      e->f = in->f;
      e->cmp = in->cmp;
      e->imm = in->imm;
      e->flags = in->flags;
      e->effects = in->effects;
      e->scalar_class = in->scalar_class;
      e->semantic_ownership = in->semantic_ownership;
      e->semantic_mutable = in->semantic_mutable;
      e->alias_class = in->alias_class;
      e->range = in->range;
      memcpy(e->arg_scalar_classes, in->arg_scalar_classes,
             sizeof(e->arg_scalar_classes));
      memcpy(e->arg_ownership, in->arg_ownership, sizeof(e->arg_ownership));
      memcpy(e->arg_contracts, in->arg_contracts, sizeof(e->arg_contracts));
      e->symbol = in->symbol;
      e->extra_args = in->extra_args;
      e->extra_args_len = in->extra_args_len;
      e->arg_sizes = in->arg_sizes;
      e->ret_aggregate_size = in->ret_aggregate_size;
      e->ret_aggregate_classes[0] = in->ret_aggregate_classes[0];
      e->ret_aggregate_classes[1] = in->ret_aggregate_classes[1];
      e->dst = dst;
      return;
    }
    if (cse_same_key(e, in)) {
      e->dst = dst;
      return;
    }
    idx = (idx + 1) % cap;
  }
}

static void cse_clear(cse_entry_t *table, size_t cap) {
  for (size_t i = 0; i < cap; ++i)
    table[i].dst = -1;
}

typedef struct {
  size_t begin;
  size_t end;
} cse_range_t;
static bool cse_is_foldable(const nyr_inst_t *in) {
  if (!in)
    return false;
  if (in->op == NYIR_CALL) {
    /*
     * Only CSE calls whose trusted summaries prove they cannot observe or
     * change ambient state.  In particular, READ_MEMORY is excluded because
     * summaries do not identify argument-reachable locations.
     */
    const unsigned safe_effects = NYIR_EFFECT_CALL | NYIR_EFFECT_READ_LOCAL |
                                  NYIR_EFFECT_CONTROL | NYIR_EFFECT_MAY_TRAP;
    return (in->flags & NYIR_INST_F_EFFECTS_KNOWN) != 0 &&
           (nyr_effective_effects(in) & ~safe_effects) == 0;
  }
  /*
   * A class-refining pointer copy (`mov v [abi=ptr]` of a typed buffer) is
   * emitted once per access. Identical refinements of the same source are
   * the same value; merging them lets copy propagation collapse the rest and
   * keeps one base pointer live instead of one per access.
   */
  if (in->op == NYIR_COPY)
    return in->scalar_class == NYIR_SCALAR_POINTER;
  /*
   * Vectorizers emit one splat per use of an invariant (five copies of
   * `set1 1` in one preheader); each holds a scarce YMM register, and
   * the spilled ones are rebuilt inside the loop. A splat is pure.
   * NYTRIX_NO_CSE_VEC_SPLAT=1 keeps the copies.
   */
  if (in->op == NYIR_VEC8_SET1_I64 || in->op == NYIR_VEC8_SET1_F32) {
    static _Atomic int no_splat = -1;
    if (no_splat < 0) {
      const char *env = getenv("NYTRIX_NO_CSE_VEC_SPLAT");
      no_splat = env && *env && strcmp(env, "0") != 0;
    }
    return !no_splat;
  }
  switch (in->op) {
  case NYIR_LOAD_LOCAL:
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
  case NYIR_CMP_I64:
  case NYIR_I64_TO_F64:
  case NYIR_I64_TO_F32:
  case NYIR_F64_TO_F32:
  case NYIR_F32_TO_F64:
  case NYIR_ADD_F64:
  case NYIR_SUB_F64:
  case NYIR_MUL_F64:
  case NYIR_DIV_F64:
  case NYIR_CMP_F64:
  case NYIR_ADD_F32:
  case NYIR_SUB_F32:
  case NYIR_MUL_F32:
  case NYIR_DIV_F32:
  case NYIR_CMP_F32:
  case NYIR_SQRT_F64:
    return true;
  default:
    return false;
  }
}

typedef struct {
  nyr_func_t *f;
  const cse_range_t *ranges;
  const int *defs;
  int *representatives;
  size_t value_len;
  _Atomic int *changed;
} cse_parallel_ctx_t;

/*
 * Resolve values rewritten by CSE in this basic block. Each SSA definition
 * belongs to exactly one range; checking its definition index before reading
 * the shared representative table keeps parallel block scans independent.
 */
static int cse_resolve_value(const int *defs, const int *representatives,
                             const nyr_func_t *f, size_t value_len,
                             size_t begin, size_t end, int value) {
  /*
   * Mem2reg can leave a representation-preserving copy between equivalent
   * scalar expressions. Follow only same-block raw-i64 copies: tagged,
   * pointer, aggregate, and ownership-changing copies retain their distinct
   * contracts and are never canonicalized here.
   */
  for (size_t hops = 0; hops < end - begin; ++hops) {
    if (value < 0 || (size_t)value >= value_len)
      return value;
    int def = defs[value];
    if (def < 0 || (size_t)def < begin || (size_t)def >= end)
      return value;
    int representative = representatives[value];
    if (representative != value) {
      value = representative;
      continue;
    }
    const nyr_inst_t *copy = &f->data[def];
    if (copy->op != NYIR_COPY || copy->a < 0 ||
        copy->scalar_class != NYIR_SCALAR_I64_RAW ||
        (size_t)copy->a >= value_len)
      return value;
    int source_def = defs[copy->a];
    if (source_def < 0 || (size_t)source_def < begin ||
        (size_t)source_def >= end)
      return value;
    const nyr_inst_t *source = &f->data[source_def];
    if (source->scalar_class != copy->scalar_class ||
        source->semantic_ownership != copy->semantic_ownership ||
        source->semantic_mutable != copy->semantic_mutable ||
        source->alias_class != copy->alias_class)
      return value;
    value = copy->a;
  }
  return value;
}

static bool cse_rewrite_operand(const int *defs, const int *representatives,
                                const nyr_func_t *f, size_t value_len,
                                size_t begin, size_t end, int *operand) {
  if (operand && *operand >= 0) {
    int prev = *operand;
    int next = cse_resolve_value(defs, representatives, f, value_len, begin,
                                 end, prev);
    *operand = next;
    return next != prev;
  }
  return false;
}

static bool cse_run_range(nyr_func_t *f, size_t begin, size_t end,
                          const int *defs, int *representatives,
                          size_t value_len, _Atomic int *any_change) {
  size_t len = end > begin ? end - begin : 0;
  if (!len)
    return true;
  cse_entry_t stack_table[CSE_STACK_TABLE_SIZE];
  cse_entry_t *table = stack_table;
  size_t cap = CSE_STACK_TABLE_SIZE;
  while (cap < len && cap <= SIZE_MAX / 2)
    cap *= 2;
  if (cap < len || cap > SIZE_MAX / sizeof(*table))
    return true;
  if (cap > CSE_STACK_TABLE_SIZE) {
    table = calloc(cap, sizeof(*table));
    if (!table)
      return true;
  }
  cse_clear(table, cap);
  bool changed = false;
  for (size_t i = begin; i < end; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->dst < 0)
      continue;
    if (!cse_is_foldable(in)) {
      continue;
    }
    changed |= cse_rewrite_operand(defs, representatives, f, value_len, begin,
                                   end, &in->a);
    changed |= cse_rewrite_operand(defs, representatives, f, value_len, begin,
                                   end, &in->b);
    changed |= cse_rewrite_operand(defs, representatives, f, value_len, begin,
                                   end, &in->c);
    changed |= cse_rewrite_operand(defs, representatives, f, value_len, begin,
                                   end, &in->d);
    changed |= cse_rewrite_operand(defs, representatives, f, value_len, begin,
                                   end, &in->e);
    changed |= cse_rewrite_operand(defs, representatives, f, value_len, begin,
                                   end, &in->f);
    for (size_t k = 0; k < in->extra_args_len; ++k)
      changed |= cse_rewrite_operand(defs, representatives, f, value_len, begin,
                                     end, &in->extra_args[k]);
    int existing = -1;
    if (cse_lookup(table, in, cap, &existing)) {
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event("cse",
                               "eliminate inst=%zu op=%s dst=v%d reuse=v%d "
                               "reason=identical-key-in-effect-stable-block",
                               i, nyr_op_name(in->op), in->dst, existing);
      nir_make_copy(in, existing);
      representatives[in->dst] = existing;
      changed = true;
    } else {
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event("cse",
                               "retain inst=%zu op=%s dst=v%d "
                               "reason=first-key-in-effect-stable-block",
                               i, nyr_op_name(in->op), in->dst);
      cse_insert(table, in, cap, in->dst);
    }
  }
  if (changed && any_change)
    atomic_store_explicit(any_change, 1, memory_order_relaxed);
  if (table != stack_table)
    free(table);
  return true;
}

static bool cse_parallel_task(size_t index, void *opaque) {
  cse_parallel_ctx_t *ctx = (cse_parallel_ctx_t *)opaque;
  return cse_run_range(ctx->f, ctx->ranges[index].begin, ctx->ranges[index].end,
                       ctx->defs, ctx->representatives, ctx->value_len,
                       ctx->changed);
}

/*
 * Equal constants in different blocks are distinct SSA names, so the same
 * expression written against each looks different to the scan below. Point
 * every use at one dominating definition; the shadowed constants die in DCE.
 * Compare literal representations, not frontend identity. Raw and unknown
 * values are never merged with a different scalar class or semantic contract.
 */
typedef struct {
  int64_t imm;
  int value;
  size_t block, pc;
  int next;
} cse_const_t;

static inline void cse_const_rewrite(int *operand, const int *replace,
                                     size_t value_len) {
  if (*operand >= 0 && (size_t)*operand < value_len)
    *operand = replace[*operand];
}

static void cse_unify_constants(nyr_func_t *f, bool *any_change) {
  size_t value_len = (size_t)f->next_value;
  size_t literals = 0;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_INLINE_ASM)
      return;
    if (f->data[i].op == NYIR_CONST_I64)
      ++literals;
  }
  if (literals < 2)
    return;
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg)) {
    nyr_cfg_free(&cfg);
    return;
  }
  enum { BUCKETS = 256 };
  int buckets[BUCKETS];
  memset(buckets, -1, sizeof(buckets));
  cse_const_t *table = malloc(literals * sizeof(*table));
  int *replace = malloc(value_len * sizeof(*replace));
  if (!table || !replace) {
    free(table);
    free(replace);
    nyr_cfg_free(&cfg);
    return;
  }
  for (size_t i = 0; i < value_len; ++i)
    replace[i] = (int)i;
  int count = 0;
  bool changed = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_CONST_I64 || in->dst < 0 ||
        (size_t)in->dst >= value_len ||
        (in->scalar_class != NYIR_SCALAR_UNKNOWN &&
         in->scalar_class != NYIR_SCALAR_I64_RAW) ||
        (in->flags & (NYIR_INST_F_CONSTANT_TIME | NYIR_INST_F_ASSUME)) ||
        nyr_effective_effects(in))
      continue;
    size_t block = cfg.inst_block[i];
    unsigned slot = (unsigned)((uint64_t)in->imm * UINT64_C(0x9E3779B97F4A7C15) >>
                               56);
    bool found = false;
    for (int e = buckets[slot]; e >= 0; e = table[e].next) {
      const nyr_inst_t *old = &f->data[table[e].pc];
      if (table[e].imm == in->imm && old->scalar_class == in->scalar_class &&
          old->flags == in->flags && old->effects == in->effects &&
          old->semantic_ownership == in->semantic_ownership &&
          old->semantic_mutable == in->semantic_mutable &&
          old->alias_class == in->alias_class &&
          old->range.has_min == in->range.has_min &&
          old->range.has_max == in->range.has_max &&
          (!in->range.has_min || old->range.min == in->range.min) &&
          (!in->range.has_max || old->range.max == in->range.max) &&
          nyr_cfg_dominates(&cfg, table[e].block, block)) {
        replace[in->dst] = table[e].value;
        changed = true;
        found = true;
        break;
      }
    }
    if (!found) {
      table[count] = (cse_const_t){in->imm, in->dst, block, i, buckets[slot]};
      buckets[slot] = count++;
    }
  }
  if (changed) {
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *in = &f->data[i];
      bool asm_goto = in->op == NYIR_INLINE_ASM &&
                      (in->imm == -14 || in->imm == -82 || in->imm == -83);
      cse_const_rewrite(&in->a, replace, value_len);
      cse_const_rewrite(&in->b, replace, value_len);
      if (!asm_goto)
        cse_const_rewrite(&in->c, replace, value_len);
      cse_const_rewrite(&in->d, replace, value_len);
      cse_const_rewrite(&in->e, replace, value_len);
      cse_const_rewrite(&in->f, replace, value_len);
      for (size_t k = 0; k < in->extra_args_len; ++k)
        cse_const_rewrite(&in->extra_args[k], replace, value_len);
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        cse_const_rewrite(&in->phi_incoming[k].value, replace, value_len);
    }
    if (any_change)
      *any_change = true;
  }
  free(table);
  free(replace);
  nyr_cfg_free(&cfg);
}

static bool cse_all_values_proven_raw(const nyr_func_t *f) {
  if (!f || !f->len)
    return false;
  bool saw_value = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->dst < 0)
      continue;
    saw_value = true;
    if (in->scalar_class != NYIR_SCALAR_I64_RAW)
      return false;
  }
  return saw_value;
}

/*
 * Unrolled array walks compute each element as `B + (X + C)` with a fresh
 * constant C per copy. When `S = B + X` already exists and dominates, the
 * address is `S + C`: the copies then share S and the x64 encoder folds
 * the constant into the load or store displacement instead of computing,
 * and often spilling, a separate address per copy. Only in-bounds address
 * adds are rewritten, no value is created, and the replaced inner add is
 * left for DCE. NYTRIX_NO_ADDR_REASSOC=1 disables it.
 */
static int cse_reassoc_root(const nyr_func_t *f, const int *defs, int v) {
  for (unsigned d = 0; d < 8 && v >= 0 && v < f->next_value && defs[v] >= 0; ++d) {
    const nyr_inst_t *in = &f->data[(size_t)defs[v]];
    if (in->op != NYIR_COPY || in->a < 0)
      break;
    v = in->a;
  }
  return v;
}

static bool cse_address_reassociate(nyr_func_t *f, bool *any_change) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_ADDR_REASSOC");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  if (disabled || !f || f->len < 4 || f->next_value <= 0)
    return true;
  bool any = false;
  for (size_t i = 0; i < f->len && !any; ++i)
    any = f->data[i].op == NYIR_ADD_I64 && (f->data[i].flags & NYIR_INST_F_IN_BOUNDS_ADDR);
  if (!any)
    return true;
  int *defs = nyr_build_defs(f);
  nyr_cfg_t cfg = {0};
  if (!defs || !nyr_cfg_build(f, &cfg)) {
    free(defs);
    nyr_cfg_free(&cfg);
    return true; /* An optimization only: never fail the pipeline. */
  }
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_ADD_I64 || in->dst < 0 || !(in->flags & NYIR_INST_F_IN_BOUNDS_ADDR))
      continue;
    for (int side = 0; side < 2; ++side) {
      int base = cse_reassoc_root(f, defs, side ? in->b : in->a);
      int inner = cse_reassoc_root(f, defs, side ? in->a : in->b);
      if (base < 0 || inner < 0 || defs[inner] < 0)
        continue;
      const nyr_inst_t *t = &f->data[(size_t)defs[inner]];
      if (t->op != NYIR_ADD_I64 || t->a < 0 || t->b < 0)
        continue;
      int x = -1, c = -1;
      int64_t k = 0;
      if (nyr_const_i64(f, defs, t->b, &k)) { x = cse_reassoc_root(f, defs, t->a); c = t->b; }
      else if (nyr_const_i64(f, defs, t->a, &k)) { x = cse_reassoc_root(f, defs, t->b); c = t->a; }
      if (x < 0 || c < 0 || x == base)
        continue;
      /*
       * Find a dominating S = B + X (either operand order).
       */
      int found = -1;
      size_t lo = i > 512 ? i - 512 : 0;
      for (size_t j = i; j-- > lo && found < 0;) {
        const nyr_inst_t *s = &f->data[j];
        if (s->op != NYIR_ADD_I64 || s->dst < 0 || s->dst == in->dst)
          continue;
        int sa = cse_reassoc_root(f, defs, s->a), sb = cse_reassoc_root(f, defs, s->b);
        if (!((sa == base && sb == x) || (sa == x && sb == base)))
          continue;
        size_t sbk = cfg.inst_block[j], ibk = cfg.inst_block[i];
        if (sbk == ibk || nyr_cfg_dominates(&cfg, sbk, ibk))
          found = s->dst;
      }
      if (found < 0)
        continue;
      in->a = found;
      in->b = c;
      if (any_change)
        *any_change = true;
      break;
    }
  }
  free(defs);
  nyr_cfg_free(&cfg);
  return true;
}

static bool cse_gvn_is_pure_op(nyr_op_t op) {
  switch (op) {
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_MUL_I64:
  case NYIR_SHL_I64:
  case NYIR_SAR_I64:
  case NYIR_AND_I64:
  case NYIR_OR_I64:
  case NYIR_XOR_I64:
  case NYIR_CMP_I64:
  case NYIR_ADD_F64:
  case NYIR_SUB_F64:
  case NYIR_MUL_F64:
  case NYIR_CMP_F64:
    return true;
  default:
    return false;
  }
}

static bool cse_gvn_is_comm(const nyr_inst_t *in) {
  if (cse_is_commutative(in->op))
    return true;
  return (in->op == NYIR_CMP_I64 || in->op == NYIR_CMP_F64) &&
         (in->cmp == NYIR_CMP_EQ || in->cmp == NYIR_CMP_NE);
}

static bool cse_dom_call_free(const nyr_cfg_t *cfg, const bool *block_has_call,
                              size_t dom, size_t cur) {
  if (!cfg->idom || !nyr_cfg_dominates(cfg, dom, cur))
    return false;
  size_t b = cur;
  for (size_t step = 0; step < cfg->block_count; ++step) {
    if (block_has_call[b])
      return false;
    if (b == dom)
      return true;
    int id = cfg->idom[b];
    if (id < 0 || (size_t)id == b || (size_t)id >= cfg->block_count)
      return false;
    b = (size_t)id;
  }
  return false;
}

static bool cse_is_const_shift3(const nyr_func_t *f, const nyr_inst_t *in) {
  if (in->op != NYIR_SHL_I64 || in->b < 0)
    return false;
  for (size_t k = f->len; k-- > 0;) {
    const nyr_inst_t *d = &f->data[k];
    if (d->dst == in->b)
      return d->op == NYIR_CONST_I64 && d->imm == 3;
  }
  return false;
}

static int cse_gvn_root(const int *replace, size_t value_len, int v) {
  for (unsigned step = 0; step < 32 && v >= 0 && (size_t)v < value_len; ++step) {
    int next = replace[v];
    if (next == v)
      break;
    v = next;
  }
  return v;
}

typedef struct {
  nyr_op_t op;
  nyr_cmp_t cmp;
  int a, b;
  int value;
  size_t block, pc, call_epoch;
  int next;
} cse_gvn_entry_t;

static void cse_dominator_pure_gvn(nyr_func_t *f, bool *any_change) {
  if (!f || f->len < 4 || f->next_value <= 0 || f->len > 65536)
    return;
  size_t value_len = (size_t)f->next_value;
  size_t candidate_count = 0;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_INLINE_ASM)
      return;
    if (cse_gvn_is_pure_op(f->data[i].op))
      ++candidate_count;
  }
  if (candidate_count < 2)
    return;
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg) || !cfg.block_count) {
    nyr_cfg_free(&cfg);
    return;
  }
  bool *block_has_call = calloc(cfg.block_count, sizeof(*block_has_call));
  if (!block_has_call) {
    nyr_cfg_free(&cfg);
    return;
  }
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_CALL ||
        (nyr_effective_effects(in) &
         (NYIR_EFFECT_IO | NYIR_EFFECT_FFI | NYIR_EFFECT_THREAD |
          NYIR_EFFECT_UNKNOWN_SIDE_EFFECT))) {
      size_t blk = cfg.inst_block[i];
      if (blk < cfg.block_count)
        block_has_call[blk] = true;
    }
  }
  size_t bucket_count = 64;
  while (bucket_count < candidate_count * 2 && bucket_count < 16384)
    bucket_count <<= 1;
  int *buckets = malloc(bucket_count * sizeof(*buckets));
  cse_gvn_entry_t *table = malloc(candidate_count * sizeof(*table));
  int *replace = malloc(value_len * sizeof(*replace));
  if (!buckets || !table || !replace) {
    free(buckets);
    free(table);
    free(replace);
    free(block_has_call);
    nyr_cfg_free(&cfg);
    return;
  }
  for (size_t i = 0; i < bucket_count; ++i)
    buckets[i] = -1;
  for (size_t i = 0; i < value_len; ++i)
    replace[i] = (int)i;

  size_t count = 0;
  bool changed = false;
  size_t prev_block = SIZE_MAX;
  size_t call_epoch = 0;
  const size_t mask = bucket_count - 1;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    size_t block = cfg.inst_block[i];
    if (block != prev_block) {
      prev_block = block;
      call_epoch = 0;
    }
    if (in->op == NYIR_CALL ||
        (nyr_effective_effects(in) &
         (NYIR_EFFECT_IO | NYIR_EFFECT_FFI | NYIR_EFFECT_THREAD |
          NYIR_EFFECT_UNKNOWN_SIDE_EFFECT))) {
      ++call_epoch;
      continue;
    }
    if (!cse_gvn_is_pure_op(in->op) || in->dst < 0 ||
        (size_t)in->dst >= value_len || in->a < 0 || in->b < 0 ||
        in->c >= 0 || in->d >= 0 || in->e >= 0 || in->f >= 0 ||
        in->imm != 0 || in->symbol || in->extra_args_len != 0 ||
        (in->flags & (NYIR_INST_F_CONSTANT_TIME | NYIR_INST_F_ASSUME)) ||
        nyr_effective_effects(in))
      continue;
    int a = cse_gvn_root(replace, value_len, in->a);
    int b = cse_gvn_root(replace, value_len, in->b);
    if (cse_gvn_is_comm(in) && a > b) {
      int tmp = a;
      a = b;
      b = tmp;
    }
    uint64_t h = (uint64_t)(unsigned)in->op * UINT64_C(2654435761);
    h ^= (uint64_t)(unsigned)in->cmp * UINT64_C(402653189);
    h ^= (uint64_t)(unsigned)(a + 1) * UINT64_C(1610612741);
    h ^= (uint64_t)(unsigned)(b + 1) * UINT64_C(805306457);
    h ^= (uint64_t)(unsigned)in->scalar_class * UINT64_C(2246822519);
    h ^= (uint64_t)(in->flags & ~NYIR_INST_F_IN_BOUNDS_ADDR) *
         UINT64_C(668265263);
    size_t slot = (size_t)((h * UINT64_C(0x9E3779B97F4A7C15)) >> 32) & mask;
    bool found = false;
    for (int e = buckets[slot]; e >= 0; e = table[e].next) {
      const cse_gvn_entry_t *ent = &table[e];
      if (ent->op != in->op || ent->cmp != in->cmp || ent->a != a ||
          ent->b != b)
        continue;
      const nyr_inst_t *old = &f->data[ent->pc];
      unsigned flag_mask =
          in->op == NYIR_ADD_I64 ? ~NYIR_INST_F_IN_BOUNDS_ADDR : ~0u;
      if (old->scalar_class != in->scalar_class ||
          (old->flags & flag_mask) != (in->flags & flag_mask) ||
          old->effects != in->effects ||
          old->semantic_ownership != in->semantic_ownership ||
          old->semantic_mutable != in->semantic_mutable ||
          old->alias_class != in->alias_class ||
          old->range.has_min != in->range.has_min ||
          old->range.has_max != in->range.has_max ||
          (!in->range.has_min || old->range.min == in->range.min) == false ||
          (!in->range.has_max || old->range.max == in->range.max) == false)
        continue;
      bool valid_dom =
          (ent->block == block)
              ? (ent->call_epoch == call_epoch)
              : (f->len <= 128 && cse_is_const_shift3(f, in) &&
                 cse_dom_call_free(&cfg, block_has_call, ent->block, block));
      if (!valid_dom)
        continue;
      int root = cse_gvn_root(replace, value_len, ent->value);
      if (root != in->dst) {
        replace[in->dst] = root;
        changed = true;
        found = true;
        break;
      }
    }
    if (!found) {
      table[count] = (cse_gvn_entry_t){in->op, in->cmp, a, b, in->dst,
                                       block, i, call_epoch, buckets[slot]};
      buckets[slot] = (int)count++;
    }
  }
  if (changed) {
    for (size_t i = 0; i < value_len; ++i)
      replace[i] = cse_gvn_root(replace, value_len, (int)i);
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *in = &f->data[i];
      bool asm_goto = in->op == NYIR_INLINE_ASM &&
                      (in->imm == -14 || in->imm == -82 || in->imm == -83);
      cse_const_rewrite(&in->a, replace, value_len);
      cse_const_rewrite(&in->b, replace, value_len);
      if (!asm_goto)
        cse_const_rewrite(&in->c, replace, value_len);
      cse_const_rewrite(&in->d, replace, value_len);
      cse_const_rewrite(&in->e, replace, value_len);
      cse_const_rewrite(&in->f, replace, value_len);
      for (size_t k = 0; k < in->extra_args_len; ++k)
        cse_const_rewrite(&in->extra_args[k], replace, value_len);
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        cse_const_rewrite(&in->phi_incoming[k].value, replace, value_len);
    }
    if (any_change)
      *any_change = true;
  }
  free(buckets);
  free(table);
  free(replace);
  free(block_has_call);
  nyr_cfg_free(&cfg);
}

bool nyr_cse_with_changes(nyr_func_t *f, bool *any_change) {
  if (any_change)
    *any_change = false;
  if (!f || f->next_value <= 0 || f->len == 0)
    return true;
  bool rewrote = false;
  if (f->untagged_values || cse_all_values_proven_raw(f)) {
    nyr_bits_simplify(f);
    rewrote = true;
  }
  cse_unify_constants(f, &rewrote);
  cse_dominator_pure_gvn(f, &rewrote);
  size_t value_len = (size_t)f->next_value;
  if (value_len > SIZE_MAX / (2 * sizeof(int)))
    return false;
  int value_maps_stack[CSE_STACK_TABLE_SIZE * 2];
  int *value_maps = value_maps_stack;
  if (value_len > CSE_STACK_TABLE_SIZE) {
    value_maps = malloc(value_len * 2 * sizeof(*value_maps));
    if (!value_maps)
      return false;
  }
  int *defs = value_maps;
  int *representatives = value_maps + value_len;
  for (size_t i = 0; i < value_len; ++i) {
    defs[i] = -1;
    representatives[i] = (int)i;
  }
  for (size_t i = 0; i < f->len; ++i) {
    int dst = f->data[i].dst;
    if (dst >= 0 && (size_t)dst < value_len)
      defs[dst] = (int)i;
  }
  cse_range_t *ranges = calloc(f->len + 1, sizeof(*ranges));
  if (!ranges) {
    if (value_maps != value_maps_stack)
      free(value_maps);
    return false;
  }
  size_t count = 0;
  size_t begin = 0;
  for (size_t i = 0; i <= f->len; ++i) {
    bool boundary = i == f->len;
    if (!boundary) {
      nyr_op_t op = f->data[i].op;
      boundary = op == NYIR_LABEL || op == NYIR_BR || op == NYIR_BR_IF;
      if (!boundary) {
        unsigned effects = nyr_effective_effects(&f->data[i]);
        const unsigned invalidates =
            NYIR_EFFECT_WRITE_LOCAL | NYIR_EFFECT_WRITE_MEMORY |
            NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_IO | NYIR_EFFECT_THREAD |
            NYIR_EFFECT_FFI | NYIR_EFFECT_FENV |
            NYIR_EFFECT_UNKNOWN_SIDE_EFFECT;
        boundary = (effects & invalidates) != 0;
      }
    }
    if (!boundary)
      continue;
    if (i > begin)
      ranges[count++] = (cse_range_t){begin, i};
    begin = i + 1;
  }
  _Atomic int par_changed = 0;
  cse_parallel_ctx_t ctx = {f, ranges, defs, representatives, value_len,
                            &par_changed};
  bool ok = ny_parallel_for(count, f->len, cse_parallel_task, &ctx);
  if (atomic_load_explicit(&par_changed, memory_order_relaxed))
    rewrote = true;
  free(ranges);
  if (value_maps != value_maps_stack)
    free(value_maps);
  ok = ok && cse_address_reassociate(f, &rewrote);
  if (any_change)
    *any_change = rewrote;
  return ok;
}

bool nyr_cse(nyr_func_t *f) {
  bool changed = false;
  return nyr_cse_with_changes(f, &changed);
}
