/* Common instruction, memory, copy, tracing, and CFG helpers for NYIR passes.
 */
#ifndef NYIR_OPT_UTIL_H
#define NYIR_OPT_UTIL_H

#include "base/common.h"
#include "base/compat.h"
#include "base/trace.h"
#include "code/backend/core/nyr.h"
#include <nyr/ir.h>

/* True when an instruction carries one address in operand a. */
static inline bool nyr_op_has_single_memory_address(nyr_op_t op) {
  switch (op) {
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
    return true;
  default:
    return false;
  }
}

/* Indexed label -> block lookup shared by analysis passes. Returns false for
 * unknown labels or a null config and stores the block through out_block
 * when one is requested. */
bool nyr_cfg_block_for_label(const nyr_cfg_t *cfg, int64_t label,
                             size_t *out_block);

/* nyr_cfg_block_for_label as a value: SIZE_MAX when the label is absent. */
static inline size_t nyr_cfg_label_block(const nyr_cfg_t *cfg, int64_t label) {
  size_t b = 0;
  return nyr_cfg_block_for_label(cfg, label, &b) ? b : SIZE_MAX;
}

/* The same as an int index for int-indexed callers: -1 when absent. */
static inline int nyr_cfg_label_block_index(const nyr_cfg_t *cfg,
                                            int64_t label) {
  size_t b = 0;
  return nyr_cfg_block_for_label(cfg, label, &b) && b <= (size_t)INT32_MAX
             ? (int)b
             : -1;
}

/* Float folding helpers used by const_fold and sccp. */
bool nyr_float_fold_binary(nyr_op_t op, int64_t a_imm, int64_t b_imm,
                           unsigned char kind, int64_t *out_imm,
                           unsigned char *out_kind);

/* Constant collection used by peephole and cfg_simplify. */
bool nir_collect_consts(const nyr_func_t *f, bool *known, int64_t *value);
/* Kind-aware variant: kind[v] is 1=i64, 2=f64, 3=f32, 0=unknown. */
bool nir_collect_consts_kind(const nyr_func_t *f, bool *known, int64_t *value,
                             unsigned char *kind);

/* In-place rewrites release owned operand metadata and preserve semantic/debug
 * identity. Callers must not free the replaced payload themselves. */
void nir_make_copy(nyr_inst_t *in, int src);
void nyr_bits_simplify(nyr_func_t *f);
void nir_make_const(nyr_inst_t *in, int64_t value);
void nir_make_f64_const(nyr_inst_t *in, int64_t bitcast);
void nir_make_f32_const(nyr_inst_t *in, int64_t bitcast);

/* Drop analysis-derived facts when a rewrite changes an instruction's
 * operation or operands. Semantic/debug metadata is preserved. */
void nyr_clear_derived_facts(nyr_inst_t *in);
bool nyr_inst_payload_free(const nyr_inst_t *in);

/* Compare/range helpers used by peephole. */
bool nir_cmp_same_value(nyr_cmp_t cmp, int64_t *out);
nyr_cmp_t nyr_cmp_swap_operands(nyr_cmp_t cmp);
bool nir_cmp_range_fold(nyr_cmp_t cmp, const nyr_range_t *a,
                        const nyr_range_t *b, int64_t *out);
bool nir_range_excludes_zero(const nyr_range_t *r);
bool nir_range_excludes_int64_min(const nyr_range_t *r);
bool nyr_value_fact_singleton(const nyr_value_fact_t *fact, int64_t *value);
bool nyr_const_i64(const nyr_func_t *f, const int *defs, int value,
                   int64_t *out);

/* Strip NYIR_COPY aliases. A zero depth limit follows the full valid chain. */
static inline int nyr_strip_copy_chain(const nyr_func_t *f, const int *defs,
                                       int value, unsigned depth_limit) {
  if (!f || !defs)
    return value;
  for (unsigned depth = 0; (!depth_limit || depth < depth_limit) &&
                           value >= 0 && value < f->next_value;
       ++depth) {
    int di = defs[value];
    if (di < 0 || (size_t)di >= f->len || f->data[(size_t)di].op != NYIR_COPY)
      break;
    value = f->data[(size_t)di].a;
  }
  return value;
}

/* Value range recovery used by peephole and strength_reduce. */
bool nir_recover_load_local_range(const nyr_func_t *f,
                                  const nyr_value_fact_t *facts, int value,
                                  size_t at, nyr_range_t *out);
bool nir_value_range_at(const nyr_func_t *f, const nyr_value_fact_t *facts,
                        int value, size_t at, nyr_range_t *out);
bool nir_value_range_at_with_cfg(const nyr_func_t *f,
                                 const nyr_value_fact_t *facts,
                                 const nyr_cfg_t *cfg, const int *defs,
                                 int value, size_t at, nyr_range_t *out);
/* Zero-initialize and free at the end of a query scope. Reuse across queries;
 * cached snapshots detect arbitrary in-place mutations. Hot ordered passes may
 * opt into manual invalidation and notify the cache after each rewrite. */
typedef struct {
  const nyr_func_t *func;
  const nyr_inst_t *data;
  nyr_inst_t *snapshot;
  size_t len;
  int next_value;
  nyr_cfg_t cfg;
  int *defs;
  bool has_addr_local;
  bool manual_invalidation;
} nir_range_query_cache_t;
void nir_range_query_cache_free(nir_range_query_cache_t *cache);
void nir_range_query_cache_invalidate(nir_range_query_cache_t *cache);
bool nir_value_range_at_cached(const nyr_func_t *f,
                               const nyr_value_fact_t *facts, int value,
                               size_t at, nyr_range_t *out,
                               nir_range_query_cache_t *cache);
bool nir_operands_same_value(const nyr_func_t *f, int a, int b, size_t at);
bool nir_operands_same_value_defs(const nyr_func_t *f, int a, int b,
                                 size_t at, const int *defs, size_t ndefs);

/* Rewriting helpers used by peephole and strength_reduce. */
int nir_find_block_const0(const nyr_func_t *f, size_t at);
bool nir_rewrite_neg(nyr_func_t *f, size_t *i, int src);
bool nir_rewrite_shl(nyr_func_t *f, size_t *i, int src, int shift);
bool nir_ensure_inst_space(nyr_func_t *f, size_t extra);
size_t nir_next_non_nop(const nyr_func_t *f, size_t start);

/* Value remapping used by compact. */
bool nir_remap_value(const int *map, int map_len, int value, int *out);

typedef struct {
  bool address_taken;
  bool passed_to_call;
  bool returned;
  bool stored_to_memory;
  bool ffi_escape;
  bool thread_escape;
  bool unknown_call_escape;
  bool escapes;
  size_t first_escape_pc;
} nyr_local_escape_info_t;

/* Shared local-slot escape classification for SROA/alias/reporting passes. */
size_t nyr_local_slot_count(const nyr_func_t *f);
bool nyr_analyze_local_escapes(const nyr_func_t *f,
                               nyr_local_escape_info_t *info,
                               size_t slot_count);

/* Fold constant-offset loads of a never-escaping clone of a static scalar
 * list into immediates (mem/static_array_fold.c). */
bool nyr_static_array_fold(nyr_func_t *f);

/* Function-level queries used by the optimization pipeline. */
bool nyr_has_control_flow(const nyr_func_t *f);
/* Conservative prefilter; callers requiring proof must use nyr_has_loop. */
bool nyr_may_have_loop(const nyr_func_t *f);
bool nyr_has_loop(const nyr_func_t *f);
bool nyr_has_local_mem(const nyr_func_t *f);
/* SSA def index shared by loop/vectorizer passes. */
int *nyr_build_defs(const nyr_func_t *f);
size_t nyr_count_nops(const nyr_func_t *f);
bool nyr_compact_if_sparse(nyr_func_t *f);
size_t nyr_block_count(const nyr_func_t *f);
/* One-past-the-last non-NOP instruction index in a CFG block. */
size_t nyr_block_last_non_nop(const nyr_func_t *f, const nyr_cfg_t *cfg,
                              size_t block);
/* Insertion index before a block's terminator, or its end on fallthrough. */
size_t nyr_block_insert_tail(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             size_t block);
/* First index after a block's label, PHIs and NOPs. */
size_t nyr_block_insert_head(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             size_t block);

/* Splice `n` instructions (or one) at `at`, shifting the rest down. */
bool nyr_insert_insts(nyr_func_t *f, size_t at, const nyr_inst_t *ins,
                      size_t n);
bool nyr_insert_inst(nyr_func_t *f, size_t at, nyr_inst_t in);

/* The defining instruction of `v` from a defs map, or NULL. */
static inline const nyr_inst_t *nyr_value_def(const nyr_func_t *f,
                                              const int *defs, int v) {
  if (v < 0 || v >= f->next_value || defs[v] < 0)
    return NULL;
  return &f->data[(size_t)defs[v]];
}

/* Bytes a load/store touches: 1, 2, 4 or 8 from its MEM_* width flag. */
static inline unsigned nyr_mem_access_width(const nyr_inst_t *in) {
  return in->flags & NYIR_INST_F_MEM_BYTE  ? 1
         : in->flags & NYIR_INST_F_MEM_U16 ? 2
         : in->flags & NYIR_INST_F_MEM_I32 ? 4
                                           : 8;
}

/* Plain wrapping i64/pointer arithmetic: no narrow, constant-time or
 * assume semantics, raw/unknown/pointer class. */
static inline bool nyr_wrapping_arith(const nyr_inst_t *in) {
  return !(in->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME |
                        NYIR_INST_F_ASSUME)) &&
         (in->scalar_class == NYIR_SCALAR_UNKNOWN ||
          in->scalar_class == NYIR_SCALAR_I64_RAW ||
          in->scalar_class == NYIR_SCALAR_POINTER);
}

/* The four-lane VEC8 i64 form of a scalar add/sub/and/or/xor, else NOP. */
static inline nyr_op_t nyr_vec8_i64_binop(nyr_op_t op) {
  switch (op) {
  case NYIR_ADD_I64: return NYIR_VEC8_ADD_I64;
  case NYIR_SUB_I64: return NYIR_VEC8_SUB_I64;
  case NYIR_AND_I64: return NYIR_VEC8_AND_I64;
  case NYIR_OR_I64: return NYIR_VEC8_OR_I64;
  case NYIR_XOR_I64: return NYIR_VEC8_XOR_I64;
  default: return NYIR_NOP;
  }
}

/* Append a control instruction (label/br/br.if); false when emit failed. */
bool nyr_emit_ctl(nyr_func_t *f, nyr_op_t op, int a, int64_t label);

/* A growable instruction buffer that owns its instructions' payloads. */
typedef struct {
  nyr_inst_t *data;
  size_t len, cap;
} nyr_inst_buf_t;
void nyr_inst_buf_free(nyr_inst_buf_t *b);

/* NYTRIX_NO_POST_INLINE_GLOBAL_PROMOTE=1 (cached; pipeline and the pass). */
bool nyr_post_inline_global_promote_disabled(void);

/* A pure instruction: unused operands -1, cmp EQ, effects computed. */
static inline nyr_inst_t nyr_make_inst(nyr_op_t op, int dst, int a, int b) {
  nyr_inst_t in = {0};
  in.op = op;
  in.dst = dst;
  in.a = a;
  in.b = b;
  in.c = in.d = in.e = in.f = -1;
  in.cmp = NYIR_CMP_EQ;
  in.effects = nyr_inst_effects(&in);
  return in;
}
int64_t nyr_fresh_label(const nyr_func_t *f);
uint64_t nyr_debug_fingerprint(const nyr_func_t *f);
uint64_t nyr_debug_semantic_fingerprint(const nyr_func_t *f);
void nyr_pass_tag(char *buf, size_t n, const char *pass_name);
bool nyr_sroa_unified(nyr_func_t *f);

#endif /* NYIR_OPT_UTIL_H */
