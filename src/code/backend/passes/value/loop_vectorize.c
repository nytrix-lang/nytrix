/*
 * Loop vectorization: widens scalar loop operations into SIMD
 * vector operations when memory-access patterns are stride-1 aligned.
 *
 * VF selection considers VF=4 (VEC8, 4×i64=256-bit) and VF=2
 * (VEC4, 2×i64=128-bit) when both are legal, using setup/tail/pressure
 * estimates rather than unconditionally preferring the widest form.
 * Variable-trip loops use a scalar tail, so bounds
 * smaller than VF remain correct without speculative memory accesses.
 * VEC8_I64 opcodes are fully wired in the IR/verifier/type-map,
 * machine form, and x86-64 object encoder (native ymm AVX2 path).
 *
 * Candidate memory roots must be private stack objects or compile-time-known
 * allocator results. Alias checks reject shifted accesses to the same root,
 * side effects, and escaping scalar values. Constant-trip reductions are
 * widened through reduction PHIs; variable-trip reductions remain scalar
 * until a guarded reduction lowering exists.
 *
 * See also: slp_vectorize.c (bottom-up SLP), ivelim.c (IV elimination).
 */
#include "base/common.h"
#include "base/compat.h"
#include "base/debug.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include "code/backend/passes/verify/depend.h"
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool nyr_vector_trace_enabled(void) {
  return ny_dbg_is_enabled(NY_DBG_HEURISTIC) ||
         ny_trace_enabled("NY_TRACE_VECTORIZE");
}

static bool lv_dedup_const_bcast_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_VEC_DEDUP_CONST_BCAST");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  return disabled != 0;
}

typedef struct {
  char reason[256];
  size_t count;
  const char *source;
} nyr_vector_reject_count_t;

typedef struct {
  nyr_vector_reject_count_t entries[64];
  size_t len;
  size_t omitted;
} nyr_vector_reject_counts_t;

static _Thread_local nyr_vector_reject_counts_t *nyr_active_reject_counts;

/*
 * Set while the vectorizer re-scans a function it has already widened. Later
 * rounds cannot widen those loops again, so their rejections are not missed
 * opportunities: counting or printing them made every reject table read far
 * worse than the pass is. Round 0 sees each original loop exactly once.
 */
static _Thread_local bool nyr_vector_suppress_reject_report;

/*
 * Reject probes answer the same question as the [vrej] lines, so they obey the
 * same round-0-only rule. A later round re-scans loops this pass already
 * widened; their induction now steps by the lane count and their addresses are
 * vector PHIs, so an ungated probe reports a shape the source loop never had.
 */
static bool nyr_vector_reject_debug(void) {
  return getenv("NYTRIX_VECTOR_REJECT_DEBUG") != NULL &&
         !nyr_vector_suppress_reject_report;
}

static void nyr_vector_count_reject(const char *reason, const char *source) {
  nyr_vector_reject_counts_t *counts = nyr_active_reject_counts;
  if (!reason || nyr_vector_suppress_reject_report)
    return;
  if (getenv("NYTRIX_VECTOR_REJECT_DEBUG"))
    fprintf(stderr, "[vrej] %s | %s\n", reason, source ? source : "-");
  if (!counts)
    return;
  for (size_t i = 0; i < counts->len; ++i) {
    const char *entry_source = counts->entries[i].source;
    if (strcmp(counts->entries[i].reason, reason) == 0 &&
        ((!entry_source && !source) ||
         (entry_source && source && strcmp(entry_source, source) == 0))) {
      ++counts->entries[i].count;
      return;
    }
  }
  if (counts->len == sizeof(counts->entries) / sizeof(counts->entries[0])) {
    ++counts->omitted;
    return;
  }
  nyr_vector_reject_count_t *entry = &counts->entries[counts->len++];
  snprintf(entry->reason, sizeof(entry->reason), "%s", reason);
  entry->count = 1;
  entry->source = source;
}

static void nyr_vector_report_reject_counts(
    const nyr_vector_reject_counts_t *counts) {
  if (!counts || !nyr_vector_trace_enabled())
    return;
  for (size_t i = 0; i < counts->len; ++i)
    ny_trace_line("VECTORIZE",
                  "nyir vectorize: reject-count source=%s count=%zu reason=%s",
                  counts->entries[i].source ? counts->entries[i].source
                                            : "<unknown>",
                  counts->entries[i].count, counts->entries[i].reason);
  if (counts->omitted)
    ny_trace_line("VECTORIZE", "nyir vectorize: reject-count omitted=%zu",
                  counts->omitted);
}

static void nyr_vector_trace(const nyr_func_t *f, size_t pc, const char *status,
                             const char *reason, int vf) {
  /*
   * The reason alone cannot say whether a fixture's own code or the slice of
   * `core` it links is being rejected: the pass counters are module-wide and
   * nyr_func_t carries no name. Report the source site and pc instead, so a
   * reject distribution can be attributed without a second instrumented
   * build.
   */
  if (getenv("NYTRIX_VECTOR_REJECT_DEBUG") &&
      !nyr_vector_suppress_reject_report && status &&
      strcmp(status, "reject") == 0) {
    const char *loc = "<unknown>";
    unsigned line = 0;
    if (f && pc < f->len) {
      const nyr_inst_t *site = &f->data[pc];
      if (!site->debug.file || site->debug.line == 0) {
        for (size_t i = pc + 1; i < f->len && f->data[i].op != NYIR_LABEL; ++i) {
          if (f->data[i].debug.file && f->data[i].debug.line != 0) {
            site = &f->data[i];
            break;
          }
        }
      }
      if (site->debug.file) {
        loc = site->debug.file;
        line = site->debug.line;
      }
    }
    fprintf(stderr, "[vrej] %s | %s:%u pc=%zu op=%s\n", reason ? reason : "-",
            loc, line, pc,
            f && pc < f->len ? nyr_op_name(f->data[pc].op) : "-");
  }
  if (!nyr_vector_trace_enabled())
    return;
  const nyr_inst_t *in = f && pc < f->len ? &f->data[pc] : NULL;
  const nyr_inst_t *site = in;
  if (f && in && (!in->debug.file || in->debug.line == 0)) {
    for (size_t i = pc + 1; i < f->len && f->data[i].op != NYIR_LABEL; ++i) {
      if (f->data[i].debug.file && f->data[i].debug.line != 0) {
        site = &f->data[i];
        break;
      }
    }
  }
  if (status && strcmp(status, "reject") == 0)
    nyr_vector_count_reject(reason ? reason : "none",
                            site ? site->debug.file : NULL);
  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event(
        "LOOP_VECTORIZE", "%s pc=%zu op=%s vf=%d at %s:%u:%u reason=%s",
        status ? status : "remark", pc, in ? nyr_op_name(in->op) : "<none>", vf,
        site && site->debug.file ? site->debug.file : "<unknown>",
        site ? site->debug.line : 0, site ? site->debug.column : 0,
        reason ? reason : "none");
  const char *file = site && site->debug.file ? site->debug.file : "<unknown>";
  unsigned line = site ? site->debug.line : 0;
  unsigned column = site ? site->debug.column : 0;
  ny_trace_line("VECTORIZE",
                "nyir vectorize: %s pc=%zu op=%s vf=%d at %s:%u:%u reason=%s",
                status ? status : "remark", pc,
                in ? nyr_op_name(in->op) : "<none>", vf, file, line, column,
                reason ? reason : "none");
}

/*
 * Resolve a value through MOV/COPY chains to find its root definition.
 * Returns the root value, or -1 if not a simple MOV/COPY chain.
 */
static int nyr_vectorize_resolve_value(const nyr_func_t *f, const int *defs,
                                       int value) {
  int current = value;
  for (int depth = 0; depth < 64; ++depth) {
    if (current < 0 || current >= f->next_value)
      break;
    int def_idx = defs[current];
    if (def_idx < 0 || def_idx >= (int)f->len)
      break;
    const nyr_inst_t *def = &f->data[def_idx];
    if (def->op != NYIR_COPY)
      break;
    current = def->a;
  }
  return current;
}

static bool nyr_vectorize_is_typed_buffer(const nyr_func_t *f, const int *defs,
                                          int value) {
  value = nyr_vectorize_resolve_value(f, defs, value);
  if (!f || !defs || value < 0 || value >= f->next_value || defs[value] < 0 ||
      (size_t)defs[value] >= f->len)
    return false;
  return f->data[defs[value]].scalar_class == NYIR_SCALAR_TYPED_BUFFER;
}

/*
 * Calls emitted for the language's raw malloc/free builtins can use the
 * runtime's width-specific entry points instead of the source builtin name.
 * They still return fresh private allocations and carry a byte count in their
 * single argument. Keep this list exact: allocation provenance is used to
 * prove both non-aliasing and access bounds before vectorizing memory ops.
 */
static bool tbuf_is_single_size_allocator(const char *symbol) {
  if (!symbol)
    return false;
  if (strcmp(symbol, "rt_malloc") == 0 ||
      strcmp(symbol, "rt_malloc_i64") == 0 ||
      strcmp(symbol, "rt_malloc_raw") == 0 ||
      strcmp(symbol, "rt_malloc_raw_i64") == 0 ||
      strcmp(symbol, "rt_malloc_uninit") == 0 ||
      strcmp(symbol, "rt_calloc_raw") == 0 ||
      strcmp(symbol, "rt_calloc_raw_i64") == 0 ||
      strcmp(symbol, "rt_zalloc_raw") == 0)
    return true;
  ny_builtin_alloc_kind_t kind = ny_builtin_alloc_kind(symbol);
  return kind == NY_BUILTIN_ALLOC_MALLOC || kind == NY_BUILTIN_ALLOC_ZALLOC;
}

static bool tbuf_is_private_allocator(const char *symbol) {
  if (tbuf_is_single_size_allocator(symbol))
    return true;
  return ny_builtin_alloc_kind(symbol) == NY_BUILTIN_ALLOC_CALLOC;
}

/*
 * V128/V256 i64 loop vectorization.
 *
 * VEC4_I64 opcodes represent 128-bit vectors (2×i64 lanes).
 * VEC8_I64 opcodes represent 256-bit vectors (4×i64 lanes).
 * Candidate loops have stride-1 induction, 8-byte affine accesses, and no
 * side effects.  Constant-trip loops use a vector body for the largest
 * aligned prefix and a scalar epilogue for the remaining iterations.
 * Variable-trip loops use a runtime peel:
 * the vector loop processes `init` to `vec_end = init + ((limit-init) &
 * ~(VF-1))`, then a scalar tail covers `vec_end` to `limit` at stride 1.
 * The root must be a private stack object or a compile-time-known allocator
 * call; unknown heap aliases remain scalar.
 */

#define NYIR_I64_VF_MIN 2
#define NYIR_I64_VF_MAX 4

/*
 * Most control-flow-heavy functions contain only forward branches. Prove
 * that case with a linear scan so we can avoid constructing the full CFG and
 * def map just to discover there are no loops. Label IDs must increase in
 * lexical order; unusual IR falls back to the full analysis.
 */
static bool nyr_vectorizer_no_lexical_backedge(const nyr_func_t *f) {
  int64_t first = -1, previous = -1;
  bool saw_branch = false, forward_only = true;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL) {
      if (in->imm < 0)
        return false;
      if (first < 0)
        first = in->imm;
      else if (in->imm <= previous)
        return false;
      previous = in->imm;
    } else if (in->op == NYIR_BR || in->op == NYIR_BR_IF) {
      saw_branch = true;
      if (in->imm < 0 || (previous >= 0 && in->imm <= previous))
        forward_only = false;
    }
  }
  if (!saw_branch || first < 0)
    return !saw_branch;
  return forward_only;
}

typedef struct {
  bool ok;
  int root;
  int64_t offset;
  int64_t stride;
  bool has_dynamic_key;
  int dynamic_key;
  bool has_byte_range;
  int64_t byte_begin;
  int64_t byte_end;
} affine_t;

static bool op_is_vec_i64_bin(nyr_op_t op) {
  return op == NYIR_ADD_I64 || op == NYIR_SUB_I64 || op == NYIR_AND_I64 ||
         op == NYIR_OR_I64 || op == NYIR_XOR_I64 || op == NYIR_MUL_I64;
}

static bool lv_value_is_u32(const nyr_func_t *f, const int *defs, int v,
                            unsigned depth) {
  if (!f || !defs || v < 0 || v >= f->next_value || depth > 16 || defs[v] < 0)
    return false;
  const nyr_inst_t *in = &f->data[(size_t)defs[v]];
  if (in->op == NYIR_COPY)
    return lv_value_is_u32(f, defs, in->a, depth + 1);
  if (in->op == NYIR_CONST_I64)
    return in->imm >= 0 && (uint64_t)in->imm <= UINT32_MAX;
  if (in->range.has_min && in->range.min >= 0 && in->range.has_max &&
      (uint64_t)in->range.max <= UINT32_MAX)
    return true;
  if (in->op == NYIR_AND_I64) {
    int64_t c = 0;
    if ((nyr_const_i64(f, defs, in->a, &c) && c >= 0 &&
         (uint64_t)c <= UINT32_MAX) ||
        (nyr_const_i64(f, defs, in->b, &c) && c >= 0 &&
         (uint64_t)c <= UINT32_MAX))
      return true;
  }
  return false;
}

static bool lv_value_is_i32(const nyr_func_t *f, const int *defs, int v,
                            unsigned depth) {
  if (!f || !defs || v < 0 || v >= f->next_value || depth > 16 || defs[v] < 0)
    return false;
  const nyr_inst_t *in = &f->data[(size_t)defs[v]];
  if (in->op == NYIR_COPY)
    return lv_value_is_i32(f, defs, in->a, depth + 1);
  if (in->op == NYIR_CONST_I64)
    return in->imm >= INT32_MIN && in->imm <= INT32_MAX;
  return in->range.has_min && in->range.has_max &&
         in->range.min >= INT32_MIN && in->range.max <= INT32_MAX;
}

static bool op_is_vec_f64_bin(nyr_op_t op) {
  return op == NYIR_ADD_F64 || op == NYIR_SUB_F64 || op == NYIR_MUL_F64 ||
         op == NYIR_DIV_F64;
}

static nyr_op_t vec_i64_bin(nyr_op_t op, int vf) {
  if (vf == 4) {
    switch (op) {
    case NYIR_ADD_I64:
      return NYIR_VEC8_ADD_I64;
    case NYIR_SUB_I64:
      return NYIR_VEC8_SUB_I64;
    case NYIR_AND_I64:
      return NYIR_VEC8_AND_I64;
    case NYIR_OR_I64:
      return NYIR_VEC8_OR_I64;
    case NYIR_XOR_I64:
      return NYIR_VEC8_XOR_I64;
    case NYIR_MUL_I64:
      return NYIR_VEC8_MUL_I64;
    default:
      return NYIR_NOP;
    }
  }
  switch (op) {
  case NYIR_ADD_I64:
    return NYIR_VEC4_ADD_I64;
  case NYIR_SUB_I64:
    return NYIR_VEC4_SUB_I64;
  case NYIR_AND_I64:
    return NYIR_VEC4_AND_I64;
  case NYIR_OR_I64:
    return NYIR_VEC4_OR_I64;
  case NYIR_XOR_I64:
    return NYIR_VEC4_XOR_I64;
  default:
    return NYIR_NOP;
  }
}

static nyr_op_t vec_f64_bin(nyr_op_t op) {
  switch (op) {
  case NYIR_ADD_F64:
    return NYIR_VEC4_ADD_F64;
  case NYIR_SUB_F64:
    return NYIR_VEC4_SUB_F64;
  case NYIR_MUL_F64:
    return NYIR_VEC4_MUL_F64;
  case NYIR_DIV_F64:
    return NYIR_VEC4_DIV_F64;
  default:
    return NYIR_NOP;
  }
}

static bool tbuf_alloc_bytes(const nyr_func_t *f, const int *defs, int value,
                             int64_t *bytes) {
  if (!f || !defs || value < 0 || value >= f->next_value || !bytes ||
      defs[value] < 0)
    return false;
  const nyr_inst_t *def = &f->data[(size_t)defs[value]];
  if (def->op != NYIR_CALL || !def->symbol)
    return false;
  bool typed_buffer = strcmp(def->symbol, "rt_tbuf_new_raw") == 0 ||
                      strcmp(def->symbol, "rt_tbuf_new_typed_raw") == 0;
  ny_builtin_alloc_kind_t kind = ny_builtin_alloc_kind(def->symbol);
  bool one_size = !typed_buffer && tbuf_is_single_size_allocator(def->symbol);
  bool two_size = !typed_buffer && !one_size && kind == NY_BUILTIN_ALLOC_CALLOC;
  if (!typed_buffer && !one_size && !two_size)
    return false;
  int args[2] = {-1, -1};
  int argc = 0;
  int64_t count = 0, elem = 1;
  if (!nyr_call_args(def, f->next_value, args, 2, &argc, NULL, 0) ||
      argc != ((typed_buffer || two_size) ? 2 : 1) ||
      !nyr_const_i64(f, defs, args[0], &count) ||
      ((typed_buffer || two_size) && !nyr_const_i64(f, defs, args[1], &elem)) ||
      count <= 0 || elem <= 0 || count > INT64_MAX / elem)
    return false;
  *bytes = count * elem;
  return true;
}

/*
 * A loop may exchange two private buffers at the latch:
 *
 *   a = phi(initial_a, b)
 *   b = phi(initial_b, a)
 *
 * If the initial values are distinct allocator calls on the same incoming
 * edge, the two PHIs remain disjoint for every iteration.  This relational
 * proof is deliberately exact; independent may-alias PHIs are not accepted.
 */
static bool tbuf_swap_phi_pair(const nyr_func_t *f, const int *defs,
                               int a_value, int b_value, int64_t *bytes_out) {
  if (!f || !defs || a_value < 0 || b_value < 0 || a_value >= f->next_value ||
      b_value >= f->next_value || a_value == b_value || defs[a_value] < 0 ||
      defs[b_value] < 0)
    return false;
  const nyr_inst_t *a = &f->data[(size_t)defs[a_value]];
  const nyr_inst_t *b = &f->data[(size_t)defs[b_value]];
  if (a->op != NYIR_PHI || b->op != NYIR_PHI || a->phi_incoming_len != 2 ||
      b->phi_incoming_len != 2)
    return false;
  int64_t a_init_label = -1, b_init_label = -1;
  int64_t a_latch_label = -1, b_latch_label = -1;
  int a_init = -1, b_init = -1;
  for (size_t i = 0; i < 2; ++i) {
    int v = nyr_vectorize_resolve_value(f, defs, a->phi_incoming[i].value);
    if (v == b_value)
      a_latch_label = a->phi_incoming[i].predecessor_label;
    else {
      a_init = v;
      a_init_label = a->phi_incoming[i].predecessor_label;
    }
  }
  for (size_t i = 0; i < 2; ++i) {
    int v = nyr_vectorize_resolve_value(f, defs, b->phi_incoming[i].value);
    if (v == a_value)
      b_latch_label = b->phi_incoming[i].predecessor_label;
    else {
      b_init = v;
      b_init_label = b->phi_incoming[i].predecessor_label;
    }
  }
  int64_t a_bytes = 0, b_bytes = 0;
  if (a_init < 0 || b_init < 0 || a_init == b_init || a_latch_label < 0 ||
      a_latch_label != b_latch_label || a_init_label < 0 ||
      a_init_label != b_init_label || a_init_label == a_latch_label ||
      !tbuf_alloc_bytes(f, defs, a_init, &a_bytes) ||
      !tbuf_alloc_bytes(f, defs, b_init, &b_bytes) || a_bytes != b_bytes)
    return false;
  if (bytes_out)
    *bytes_out = a_bytes;
  return true;
}

/*
 * Buffers chosen by a branch rather than swapped at a latch:
 *
 *   a = phi(L1: x, L2: y)
 *   b = phi(L1: y, L2: x)
 *
 * Two PHIs of one block are disjoint when every incoming edge gives them
 * different allocation calls. All the allocations must have one known size.
 */
static bool tbuf_branch_phi_pair(const nyr_func_t *f, const int *defs,
                                 int a_value, int b_value, int64_t *bytes_out) {
  if (a_value < 0 || b_value < 0 || a_value >= f->next_value ||
      b_value >= f->next_value || a_value == b_value || defs[a_value] < 0 ||
      defs[b_value] < 0)
    return false;
  size_t first =
      (size_t)(defs[a_value] < defs[b_value] ? defs[a_value] : defs[b_value]);
  size_t last =
      (size_t)(defs[a_value] < defs[b_value] ? defs[b_value] : defs[a_value]);
  for (size_t i = first; i <= last; ++i)
    if (f->data[i].op != NYIR_PHI && f->data[i].op != NYIR_NOP)
      return false;
  const nyr_inst_t *a = &f->data[(size_t)defs[a_value]];
  const nyr_inst_t *b = &f->data[(size_t)defs[b_value]];
  if (a->op != NYIR_PHI || b->op != NYIR_PHI ||
      a->phi_incoming_len != b->phi_incoming_len || !a->phi_incoming_len)
    return false;
  int64_t size = -1;
  for (size_t i = 0; i < a->phi_incoming_len; ++i) {
    int va = nyr_vectorize_resolve_value(f, defs, a->phi_incoming[i].value);
    int vb = -1;
    for (size_t k = 0; k < b->phi_incoming_len; ++k)
      if (b->phi_incoming[k].predecessor_label ==
          a->phi_incoming[i].predecessor_label)
        vb = nyr_vectorize_resolve_value(f, defs, b->phi_incoming[k].value);
    int64_t size_a = 0, size_b = 0;
    if (vb < 0 || va == vb || !tbuf_alloc_bytes(f, defs, va, &size_a) ||
        !tbuf_alloc_bytes(f, defs, vb, &size_b) || size_a != size_b ||
        (size >= 0 && size != size_a))
      return false;
    size = size_a;
  }
  if (bytes_out)
    *bytes_out = size;
  return size > 0;
}

/*
 * A PHI whose incoming values are all allocations of one known size.
 */
static bool tbuf_branch_phi_bytes(const nyr_func_t *f, const int *defs,
                                  const nyr_inst_t *phi, int64_t *bytes) {
  int64_t size = -1;
  for (size_t i = 0; i < phi->phi_incoming_len; ++i) {
    int value =
        nyr_vectorize_resolve_value(f, defs, phi->phi_incoming[i].value);
    int64_t edge = 0;
    if (!tbuf_alloc_bytes(f, defs, value, &edge) || (size >= 0 && size != edge))
      return false;
    size = edge;
  }
  *bytes = size;
  return size > 0;
}

static bool tbuf_select_pair(const nyr_func_t *f, const int *defs,
                             int a_value, int b_value, int64_t *bytes_out) {
  if (!f || !defs || a_value < 0 || b_value < 0 || a_value >= f->next_value ||
      b_value >= f->next_value || a_value == b_value || defs[a_value] < 0 ||
      defs[b_value] < 0)
    return false;
  const nyr_inst_t *a = &f->data[(size_t)defs[a_value]];
  const nyr_inst_t *b = &f->data[(size_t)defs[b_value]];
  if (a->op != NYIR_SELECT_I64 || b->op != NYIR_SELECT_I64)
    return false;
  int ca = nyr_vectorize_resolve_value(f, defs, a->a);
  int cb = nyr_vectorize_resolve_value(f, defs, b->a);
  if (ca < 0 || ca != cb)
    return false;
  int ab = nyr_vectorize_resolve_value(f, defs, a->b);
  int ac = nyr_vectorize_resolve_value(f, defs, a->c);
  int bb = nyr_vectorize_resolve_value(f, defs, b->b);
  int bc = nyr_vectorize_resolve_value(f, defs, b->c);
  int64_t sab = 0, sac = 0, sbb = 0, sbc = 0;
  if (ab == bb || ac == bc || !tbuf_alloc_bytes(f, defs, ab, &sab) ||
      !tbuf_alloc_bytes(f, defs, ac, &sac) ||
      !tbuf_alloc_bytes(f, defs, bb, &sbb) ||
      !tbuf_alloc_bytes(f, defs, bc, &sbc) || sab != sac || sab != sbb ||
      sab != sbc || sab <= 0)
    return false;
  if (bytes_out)
    *bytes_out = sab;
  return true;
}

static bool tbuf_select_bytes(const nyr_func_t *f, const int *defs, int value,
                              int64_t *bytes) {
  if (!f || !defs || value < 0 || value >= f->next_value || defs[value] < 0 ||
      !bytes)
    return false;
  const nyr_inst_t *def = &f->data[(size_t)defs[value]];
  if (def->op != NYIR_SELECT_I64)
    return false;
  int vb = nyr_vectorize_resolve_value(f, defs, def->b);
  int vc = nyr_vectorize_resolve_value(f, defs, def->c);
  int64_t sb = 0, sc = 0;
  if (!tbuf_alloc_bytes(f, defs, vb, &sb) ||
      !tbuf_alloc_bytes(f, defs, vc, &sc) || sb != sc || sb <= 0)
    return false;
  *bytes = sb;
  return true;
}

static bool tbuf_phi_bytes(const nyr_func_t *f, const int *defs, int value,
                           int64_t *bytes) {
  if (!f || !defs || value < 0 || value >= f->next_value || defs[value] < 0 ||
      !bytes)
    return false;
  const nyr_inst_t *def = &f->data[(size_t)defs[value]];
  if (def->op != NYIR_PHI || def->phi_incoming_len != 2)
    return false;
  for (size_t i = 0; i < 2; ++i) {
    int other =
        nyr_vectorize_resolve_value(f, defs, def->phi_incoming[i].value);
    if (other >= 0 && other < f->next_value && other != value &&
        defs[other] >= 0 && f->data[(size_t)defs[other]].op == NYIR_PHI &&
        tbuf_swap_phi_pair(f, defs, value, other, bytes))
      return true;
  }
  return tbuf_branch_phi_bytes(f, defs, def, bytes);
}

static bool affine_add(affine_t a, affine_t b, bool subtract, affine_t *out) {
  if (!a.ok || !b.ok || !out)
    return false;
  if (subtract && b.root >= 0)
    return false;
  if (a.root >= 0 && b.root >= 0)
    return false;
  ny_i128 off =
      (ny_i128)a.offset + (subtract ? -(ny_i128)b.offset : b.offset);
  ny_i128 stride =
      (ny_i128)a.stride + (subtract ? -(ny_i128)b.stride : b.stride);
  if (off < INT64_MIN || off > INT64_MAX || stride < INT64_MIN ||
      stride > INT64_MAX)
    return false;
  *out = (affine_t){.ok = true,
                    .root = a.root >= 0 ? a.root : b.root,
                    .offset = (int64_t)off,
                    .stride = (int64_t)stride};
  return true;
}

static bool value_defined_in_loop(const nyr_func_t *f, const int *defs,
                                  const nyr_cfg_t *cfg, const bool *in_loop,
                                  int value) {
  if (!f || !defs || !cfg || !in_loop || value < 0 || value >= f->next_value)
    return false;
  int di = defs[value];
  if (di < 0 || (size_t)di >= f->len)
    return false;
  size_t block = cfg->inst_block[(size_t)di];
  return block < cfg->block_count && in_loop[block];
}

static bool lv_const_div_enabled(void) {
  static int on = -1;
  if (on < 0) {
    const char *env = getenv("NYTRIX_NO_VEC_CONST_DIV");
    on = !(env && *env && strcmp(env, "0") != 0);
  }
  return on != 0;
}

static bool lv_const_div_use_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_VEC_CONST_DIV_USE");
    disabled = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
  }
  return disabled != 0;
}

static bool lv_const_mod_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_VEC_CONST_MOD");
    disabled = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
  }
  return disabled != 0;
}

static bool lv_red_copy_use_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_VEC_RED_COPY_USE");
    disabled = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
  }
  return disabled != 0;
}

static bool lv_unroll_wide_sum_disabled(void) {
  static _Atomic int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_VEC_UNROLL_WIDE_SUM");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  return disabled != 0;
}

static bool lv_two_level_iv_enabled(void) {
  static int on = -1;
  if (on < 0) {
    const char *env = getenv("NYTRIX_NO_VEC_TWO_LEVEL_IV");
    on = !(env && *env && strcmp(env, "0") != 0);
  }
  return on != 0;
}

/*
 * Enable bounded indexed reads on the supported four-lane AVX2 path.
 * Retain an explicit scalar fallback for differential testing.
 */
static bool lv_indexed_reads_enabled(void) {
  const char *env = getenv("NYTRIX_VEC_INDEXED_READS");
  return !(env && *env &&
           (strcmp(env, "0") == 0 || strcmp(env, "off") == 0 ||
            strcmp(env, "false") == 0));
}

static affine_t affine_value(const nyr_func_t *f, const int *defs,
                             const nyr_cfg_t *cfg, const bool *in_loop,
                             int value, int iv, unsigned depth) {
  affine_t bad = {0};
  if (!f || !defs || value < 0 || value >= f->next_value || depth > 24)
    return bad;
  if (value == iv)
    return (affine_t){.ok = true, .root = -1, .offset = 0, .stride = 1};
  int di = defs[value];
  if (di < 0)
    return (affine_t){.ok = true, .root = value, .offset = 0, .stride = 0};
  const nyr_inst_t *in = &f->data[(size_t)di];
  if (in->op == NYIR_CONST_I64)
    return (affine_t){.ok = true, .root = -1, .offset = in->imm, .stride = 0};
  if (in->op == NYIR_COPY)
    return affine_value(f, defs, cfg, in_loop, in->a, iv, depth + 1);
  if (in->op == NYIR_ALLOCA || in->op == NYIR_ADDR_SYMBOL ||
      in->op == NYIR_ADDR_LOCAL)
    return (affine_t){.ok = true, .root = value, .offset = 0, .stride = 0};
  if (!value_defined_in_loop(f, defs, cfg, in_loop, value))
    return (affine_t){.ok = true, .root = value, .offset = 0, .stride = 0};
  if (in->op == NYIR_PHI && in->phi_incoming_len == 2) {
    int pre = -1;
    int back = -1;
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      int incoming = in->phi_incoming[k].value;
      if (incoming < 0 || incoming >= f->next_value)
        continue;
      int incoming_def = defs[incoming];
      if (incoming_def < 0 ||
          !value_defined_in_loop(f, defs, cfg, in_loop, incoming))
        pre = incoming;
      else
        back = incoming;
    }
    if (pre >= 0 && back >= 0 && defs[back] >= 0) {
      const nyr_inst_t *update = &f->data[(size_t)defs[back]];
      if (update->op == NYIR_ADD_I64) {
        int64_t init_value = 0;
        int64_t step_value = 0;
        int step_operand = -1;
        if (nyr_vectorize_resolve_value(f, defs, update->a) == value)
          step_operand = update->b;
        else if (nyr_vectorize_resolve_value(f, defs, update->b) == value)
          step_operand = update->a;
        if (step_operand >= 0 && nyr_const_i64(f, defs, step_operand, &step_value)) {
          if (nyr_const_i64(f, defs, pre, &init_value))
            return (affine_t){.ok = true,
                              .root = -1,
                              .offset = init_value,
                              .stride = step_value};
          if (lv_two_level_iv_enabled())
            return (affine_t){
                .ok = true,
                .root = nyr_vectorize_resolve_value(f, defs, pre),
                .offset = 0,
                .stride = step_value};
        }
      }
    }
  }
  if (in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64) {
    affine_t a = affine_value(f, defs, cfg, in_loop, in->a, iv, depth + 1);
    affine_t b = affine_value(f, defs, cfg, in_loop, in->b, iv, depth + 1);
    affine_t out = {0};
    if (affine_add(a, b, in->op == NYIR_SUB_I64, &out))
      return out;
    return bad;
  }
  if (in->op == NYIR_MUL_I64) {
    int64_t k = 0;
    int other = -1;
    if (nyr_const_i64(f, defs, in->a, &k))
      other = in->b;
    else if (nyr_const_i64(f, defs, in->b, &k))
      other = in->a;
    else
      return bad;
    affine_t a = affine_value(f, defs, cfg, in_loop, other, iv, depth + 1);
    if (!a.ok || a.root >= 0 || (ny_i128)a.offset * k < INT64_MIN ||
        (ny_i128)a.offset * k > INT64_MAX ||
        (ny_i128)a.stride * k < INT64_MIN ||
        (ny_i128)a.stride * k > INT64_MAX)
      return bad;
    a.offset *= k;
    a.stride *= k;
    return a;
  }
  if (in->op == NYIR_SHL_I64) {
    int64_t shift = 0;
    if (!nyr_const_i64(f, defs, in->b, &shift) || shift < 0 || shift > 62)
      return bad;
    affine_t a = affine_value(f, defs, cfg, in_loop, in->a, iv, depth + 1);
    if (!a.ok || a.root >= 0)
      return bad;
    ny_i128 scale = (ny_i128)1 << shift;
    if ((ny_i128)a.offset * scale < INT64_MIN ||
        (ny_i128)a.offset * scale > INT64_MAX ||
        (ny_i128)a.stride * scale < INT64_MIN ||
        (ny_i128)a.stride * scale > INT64_MAX)
      return bad;
    a.offset *= (int64_t)scale;
    a.stride *= (int64_t)scale;
    return a;
  }
  return bad;
}

static bool known_alloc_bytes(const nyr_func_t *f, const int *defs, int root,
                              int64_t *out);

static bool root_is_private_memory(const nyr_func_t *f, const int *defs,
                                   int root) {
  if (!f || !defs || root < 0 || root >= f->next_value || defs[root] < 0)
    return false;
  const nyr_inst_t *def = &f->data[(size_t)defs[root]];
  if (def->op == NYIR_ALLOCA || def->op == NYIR_ADDR_LOCAL)
    return true;
  int64_t bytes = 0;
  if (def->op == NYIR_PHI)
    return tbuf_phi_bytes(f, defs, root, &bytes);
  if (def->op == NYIR_SELECT_I64)
    return tbuf_select_bytes(f, defs, root, &bytes);
  if (def->op != NYIR_CALL || !def->symbol)
    return false;
  if (strcmp(def->symbol, "rt_tbuf_new_raw") == 0 ||
      strcmp(def->symbol, "rt_tbuf_new_typed_raw") == 0)
    return true;
  return tbuf_is_private_allocator(def->symbol);
}

static bool known_alloc_bytes(const nyr_func_t *f, const int *defs, int root,
                              int64_t *out) {
  const nyr_inst_t *def = &f->data[(size_t)defs[root]];
  if (def->op == NYIR_PHI && tbuf_phi_bytes(f, defs, root, out))
    return true;
  if (def->op == NYIR_SELECT_I64 && tbuf_select_bytes(f, defs, root, out))
    return true;
  if (def->op == NYIR_ALLOCA) {
    if (def->imm <= 0)
      return false;
    *out = def->imm;
    return true;
  }
  return tbuf_alloc_bytes(f, defs, root, out);
}

/*
 * Native tbuf indexing is lowered as a payload pointer plus a byte offset.
 * The offset can include an outer-loop row term, so treating every
 * loop-invariant value as a competing pointer root rejects matrix kernels.
 * Keep provenance and scalar offset analysis separate: only a direct tbuf
 * payload (through copies) may supply the base, while the other addend must
 * still be an affine byte offset for this loop.
 */
typedef struct {
  bool ok;
  bool dynamic;
  bool has_dynamic_key;
  int dynamic_key;
  bool has_range;
  int64_t offset;
  int64_t stride;
  int64_t min;
  int64_t max;
} tbuf_offset_t;

static bool tbuf_merge_dynamic_key(tbuf_offset_t a, tbuf_offset_t b,
                                   bool *has_key, int *key) {
  if (!has_key || !key ||
      (a.has_dynamic_key && b.has_dynamic_key &&
       a.dynamic_key != b.dynamic_key))
    return false;
  *has_key = a.has_dynamic_key || b.has_dynamic_key;
  *key = a.has_dynamic_key ? a.dynamic_key : b.dynamic_key;
  return true;
}

static int tbuf_payload_root(const nyr_func_t *f, const int *defs, int value,
                             unsigned depth) {
  if (!f || !defs || value < 0 || value >= f->next_value || depth > 16 ||
      defs[value] < 0)
    return -1;
  const nyr_inst_t *in = &f->data[(size_t)defs[value]];
  if (in->op == NYIR_CALL && nyr_vector_reject_debug())
    fprintf(stderr, "[vroot] call symbol=%s\n",
            in->symbol ? in->symbol : "(null)");
  if (in->op == NYIR_CALL && in->symbol &&
      (strcmp(in->symbol, "rt_tbuf_new_raw") == 0 ||
       strcmp(in->symbol, "rt_tbuf_new_typed_raw") == 0))
    return value;
  if (in->op == NYIR_CALL && tbuf_is_private_allocator(in->symbol))
    return value;
  if (in->op == NYIR_ALLOCA && in->imm > 0)
    return value;
  if (in->op == NYIR_COPY)
    return tbuf_payload_root(f, defs, in->a, depth + 1);
  int64_t bytes = 0;
  if (in->op == NYIR_PHI && tbuf_phi_bytes(f, defs, value, &bytes))
    return value;
  if (in->op == NYIR_SELECT_I64 && tbuf_select_bytes(f, defs, value, &bytes))
    return value;
  return -1;
}

static tbuf_offset_t tbuf_offset_value(const nyr_func_t *f, const int *defs,
                                       const nyr_cfg_t *cfg,
                                       const bool *in_loop, int value, int iv,
                                       unsigned depth) {
  tbuf_offset_t bad = {0};
  if (!f || !defs || !cfg || !in_loop || value < 0 || value >= f->next_value ||
      depth > 24 || defs[value] < 0)
    return bad;
  if (value == iv)
    return (tbuf_offset_t){.ok = true, .stride = 1};
  const nyr_inst_t *in = &f->data[(size_t)defs[value]];
  if (in->op == NYIR_CONST_I64)
    return (tbuf_offset_t){.ok = true, .offset = in->imm};
  if (in->op == NYIR_COPY)
    return tbuf_offset_value(f, defs, cfg, in_loop, in->a, iv, depth + 1);
  if (!value_defined_in_loop(f, defs, cfg, in_loop, value)) {
    if (in->op == NYIR_CALL || in->op == NYIR_ALLOCA ||
        in->op == NYIR_ADDR_LOCAL || in->op == NYIR_ADDR_SYMBOL)
      return bad;
    return (tbuf_offset_t){.ok = true,
                           .dynamic = true,
                           .has_dynamic_key = true,
                           .dynamic_key = value};
  }
  if (in->op == NYIR_PHI) {
    affine_t extra = affine_value(f, defs, cfg, in_loop, value, iv, 0);
    if (extra.ok && extra.root < 0)
      return (tbuf_offset_t){
          .ok = true, .offset = extra.offset, .stride = extra.stride};
    if (in->phi_incoming_len == 2 && in->phi_incoming) {
      int pre = -1, back = -1;
      for (size_t k = 0; k < in->phi_incoming_len; ++k) {
        int incoming = in->phi_incoming[k].value;
        if (incoming < 0 || incoming >= f->next_value)
          continue;
        if (defs[incoming] < 0 ||
            !value_defined_in_loop(f, defs, cfg, in_loop, incoming))
          pre = incoming;
        else
          back = incoming;
      }
      if (pre >= 0 && back >= 0 && defs[back] >= 0) {
        const nyr_inst_t *upd = &f->data[(size_t)defs[back]];
        int step_op = -1;
        if (upd->op == NYIR_ADD_I64 && upd->a == value)
          step_op = upd->b;
        else if (upd->op == NYIR_ADD_I64 && upd->b == value)
          step_op = upd->a;
        int64_t step_val = 0;
        tbuf_offset_t init_off =
            tbuf_offset_value(f, defs, cfg, in_loop, pre, iv, depth + 1);
        if (step_op >= 0 && init_off.ok && init_off.stride == 0 &&
            nyr_const_i64(f, defs, step_op, &step_val)) {
          init_off.stride = step_val;
          return init_off;
        }
      }
    }
    return bad;
  }
  tbuf_offset_t a = {0}, b = {0}, out = {0};
  if (in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64) {
    a = tbuf_offset_value(f, defs, cfg, in_loop, in->a, iv, depth + 1);
    b = tbuf_offset_value(f, defs, cfg, in_loop, in->b, iv, depth + 1);
    ny_i128 off = (ny_i128)a.offset +
                   (in->op == NYIR_SUB_I64 ? -(ny_i128)b.offset : b.offset);
    ny_i128 stride = (ny_i128)a.stride +
                      (in->op == NYIR_SUB_I64 ? -(ny_i128)b.stride : b.stride);
    if (!a.ok || !b.ok || off < INT64_MIN || off > INT64_MAX ||
        stride < INT64_MIN || stride > INT64_MAX) {
      if (nyr_vector_reject_debug() && depth < 4)
        fprintf(stderr, "[voff] add fails a_ok=%d b_ok=%d depth=%u\n", a.ok,
                b.ok, depth);
      return bad;
    }
    bool has_dynamic_key = false;
    int dynamic_key = -1;
    if (!tbuf_merge_dynamic_key(a, b, &has_dynamic_key, &dynamic_key)) {
      if (nyr_vector_reject_debug() && depth < 4)
        fprintf(stderr, "[voff] key merge fails a_dyn=%d b_dyn=%d ka=%d kb=%d\n",
                a.dynamic, b.dynamic, a.dynamic_key, b.dynamic_key);
      return bad;
    }
    out = (tbuf_offset_t){.ok = true,
                          .dynamic = a.dynamic || b.dynamic,
                          .has_dynamic_key = has_dynamic_key,
                          .dynamic_key = dynamic_key,
                          .offset = (int64_t)off,
                          .stride = (int64_t)stride};
    return out;
  }
  int64_t scale = 0;
  int operand = -1;
  if (in->op == NYIR_MUL_I64) {
    if (nyr_const_i64(f, defs, in->a, &scale))
      operand = in->b;
    else if (nyr_const_i64(f, defs, in->b, &scale))
      operand = in->a;
  } else if (in->op == NYIR_SHL_I64 && nyr_const_i64(f, defs, in->b, &scale) &&
             scale >= 0 && scale <= 62) {
    operand = in->a;
    scale = (int64_t)(UINT64_C(1) << (unsigned)scale);
  }
  if (operand < 0)
    return bad;
  a = tbuf_offset_value(f, defs, cfg, in_loop, operand, iv, depth + 1);
  ny_i128 off = (ny_i128)a.offset * scale;
  ny_i128 stride = (ny_i128)a.stride * scale;
  if (!a.ok || off < INT64_MIN || off > INT64_MAX || stride < INT64_MIN ||
      stride > INT64_MAX)
    return bad;
  return (tbuf_offset_t){.ok = true,
                         .dynamic = a.dynamic,
                         .has_dynamic_key = a.has_dynamic_key,
                         .dynamic_key = a.dynamic_key,
                         .offset = (int64_t)off,
                         .stride = (int64_t)stride};
}

static bool value_range_under_guards(const nyr_func_t *f, const int *defs,
                                     const nyr_cfg_t *cfg, size_t use_pc,
                                     int value, int loop_iv, int64_t init,
                                     int64_t trip, unsigned depth,
                                     nyr_range_t *out);

/*
 * Split a typed-buffer byte address into its allocation root and affine
 * offset. Lowering commonly builds matrix addresses as
 *   (payload + row_bytes) + column_bytes
 * rather than one add with a direct payload operand. Peel only ADD/COPY nodes
 * that lead to a recognized private allocation; every remaining term still
 * passes the same affine/range and overflow checks as a flat address.
 * Debug-only shape dump for address-chain rejections.
 */
static void tbuf_debug_value(const nyr_func_t *f, const int *defs, int v,
                             char *out, size_t cap, unsigned depth) {
  if (v < 0 || v >= f->next_value || defs[v] < 0) {
    snprintf(out, cap, "?");
    return;
  }
  const nyr_inst_t *in = &f->data[(size_t)defs[v]];
  if (in->op == NYIR_CONST_I64) {
    snprintf(out, cap, "const(%lld)", (long long)in->imm);
    return;
  }
  if (depth == 0) {
    snprintf(out, cap, "%s", nyr_op_name(in->op));
    return;
  }
  char a[128], b[96];
  tbuf_debug_value(f, defs, in->a, a, sizeof(a), depth - 1);
  tbuf_debug_value(f, defs, in->b, b, sizeof(b), depth - 1);
  snprintf(out, cap, "%s(%s, %s)", nyr_op_name(in->op), a, b);
}

static bool tbuf_address_parts(const nyr_func_t *f, const int *defs,
                               const nyr_cfg_t *cfg, const bool *in_loop,
                               int address, int iv, int64_t init, int64_t trip,
                               size_t use_pc, unsigned depth, int *root_out,
                               tbuf_offset_t *offset_out, const char **why) {
  if (!f || !defs || !cfg || !in_loop || !root_out || !offset_out ||
      address < 0 || address >= f->next_value || depth > 16 ||
      defs[address] < 0) {
    if (why)
      *why = "access address has no definition";
    return false;
  }
  const nyr_inst_t *in = &f->data[(size_t)defs[address]];
  if (in->op == NYIR_COPY)
    return tbuf_address_parts(f, defs, cfg, in_loop, in->a, iv, init, trip,
                              use_pc, depth + 1, root_out, offset_out, why);
  /*
   * A row-major inner loop may carry its current element address in a PHI:
   *
   *   p = phi(preheader: row_base, latch: p + 8)
   *   value = load_i64(p)
   *
   * Treat this as the same affine stream as row_base + iv * 8, but only when
   * the PHI has exactly one outside-loop seed and one dominated in-loop
   * constant-step update. The seed still has to resolve to a private typed
   * buffer with a complete byte-range proof; pointer-shaped PHIs alone are
   * never evidence of bounds or provenance.
   */
  if (in->op == NYIR_PHI && in->phi_incoming_len == 2 &&
      in->phi_incoming) {
    int seed = -1;
    int update = -1;
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      int incoming = in->phi_incoming[k].value;
      if (incoming < 0 || incoming >= f->next_value)
        return false;
      if (value_defined_in_loop(f, defs, cfg, in_loop, incoming)) {
        if (update >= 0)
          return false;
        update = incoming;
      } else {
        if (seed >= 0)
          return false;
        seed = incoming;
      }
    }
    if (seed >= 0 && update >= 0 && defs[update] >= 0) {
      const nyr_inst_t *step_inst = &f->data[(size_t)defs[update]];
      int64_t step = 0;
      bool step_ok = false;
      if (step_inst->op == NYIR_ADD_I64) {
        int lhs = nyr_vectorize_resolve_value(f, defs, step_inst->a);
        int rhs = nyr_vectorize_resolve_value(f, defs, step_inst->b);
        int phi_value = nyr_vectorize_resolve_value(f, defs, address);
        if (lhs == phi_value)
          step_ok = nyr_const_i64(f, defs, step_inst->b, &step);
        else if (rhs == phi_value)
          step_ok = nyr_const_i64(f, defs, step_inst->a, &step);
      }
      int root = -1;
      tbuf_offset_t base = {0};
      if (step_ok && step > 0 && trip > 0 &&
          tbuf_address_parts(f, defs, cfg, in_loop, seed, iv, init, trip,
                             use_pc, depth + 1, &root, &base, why) &&
          root >= 0 && base.ok && base.has_range && base.min <= base.max &&
          base.stride == 0) {
        ny_i128 offset = (ny_i128)base.offset - (ny_i128)step * init;
        ny_i128 max = (ny_i128)base.max + (ny_i128)step * (trip - 1);
        if (offset >= INT64_MIN && offset <= INT64_MAX &&
            base.min >= INT64_MIN && max <= INT64_MAX) {
          *root_out = root;
          *offset_out = (tbuf_offset_t){
              .ok = true,
              .dynamic = base.dynamic,
              .has_dynamic_key = base.has_dynamic_key,
              .dynamic_key = base.dynamic_key,
              .has_range = true,
              .offset = (int64_t)offset,
              .stride = step,
              .min = base.min,
              .max = (int64_t)max};
          return true;
        }
      }
    }
    if (why && !*why)
      *why = "pointer PHI lacks a private bounded constant-step stream";
    return false;
  }
  if (in->op != NYIR_ADD_I64) {
    if (nyr_vector_reject_debug()) {
      char d1[256];
      tbuf_debug_value(f, defs, in->a, d1, sizeof(d1), 2);
      char d2[256];
      tbuf_debug_value(f, defs, in->b, d2, sizeof(d2), 1);
      const char *use_op = "-";
      int use_a = -1;
      if (use_pc < f->len) {
        use_op = nyr_op_name(f->data[use_pc].op);
        use_a = f->data[use_pc].a;
      }
      char raw[256];
      tbuf_debug_value(f, defs, use_a, raw, sizeof(raw), 3);
      fprintf(stderr,
              "[vop] use=%s a_is_addr=%d raw=%s :: %s(%s, %s)\n", use_op,
              use_a == address, raw, nyr_op_name(in->op), d1, d2);
    }
    if (why)
      *why = "address is not a payload+offset add chain";
    return false;
  }

  int direct_root[2] = {tbuf_payload_root(f, defs, in->a, depth + 1),
                        tbuf_payload_root(f, defs, in->b, depth + 1)};
  int values[2] = {in->a, in->b};
  for (unsigned side = 0; side < 2; ++side) {
    int root = direct_root[side];
    tbuf_offset_t base = {.ok = true, .has_range = true};
    if (root < 0 &&
        !tbuf_address_parts(f, defs, cfg, in_loop, values[side], iv, init, trip,
                            use_pc, depth + 1, &root, &base, why))
      continue;
    int other = values[1u - side];
    tbuf_offset_t term =
        tbuf_offset_value(f, defs, cfg, in_loop, other, iv, depth + 1);
    if (term.ok && (term.dynamic || term.stride != 0)) {
      nyr_range_t range = {0};
      if (!value_range_under_guards(f, defs, cfg, use_pc, other, iv, init, trip,
                                    0, &range) &&
          defs[other] >= 0 && f->data[(size_t)defs[other]].range.has_min &&
          f->data[(size_t)defs[other]].range.has_max)
        range = f->data[(size_t)defs[other]].range;
      if (!range.has_min || !range.has_max)
        term.ok = false;
      else {
        term.has_range = true;
        term.min = range.min;
        term.max = range.max;
      }
    } else if (term.ok) {
      term.has_range = true;
      term.min = term.max = term.offset;
    }
    bool has_dynamic_key = false;
    int dynamic_key = -1;
    if (!tbuf_merge_dynamic_key(base, term, &has_dynamic_key, &dynamic_key))
      continue;
    ny_i128 offset = (ny_i128)base.offset + term.offset;
    ny_i128 stride = (ny_i128)base.stride + term.stride;
    ny_i128 min = (ny_i128)base.min + term.min;
    ny_i128 max = (ny_i128)base.max + term.max;
    if (nyr_vector_reject_debug())
      fprintf(stderr,
              "[vside] side=%u root=%d base_ok=%d term_ok=%d dyn=%d off=%lld "
              "stride=%lld range=%d\n",
              side, root, base.ok, term.ok, term.dynamic,
              (long long)term.offset, (long long)term.stride, term.has_range);
    if (root < 0 || !base.ok || !term.ok || offset < INT64_MIN ||
        offset > INT64_MAX || stride < INT64_MIN || stride > INT64_MAX ||
        !base.has_range || !term.has_range || min < INT64_MIN ||
        max > INT64_MAX) {
      if (why)
        *why = "affine offset has no proven range or overflows i64";
      continue;
    }
    *root_out = root;
    *offset_out = (tbuf_offset_t){.ok = true,
                                  .dynamic = base.dynamic || term.dynamic,
                                  .has_dynamic_key = has_dynamic_key,
                                  .dynamic_key = dynamic_key,
                                  .has_range = true,
                                  .offset = (int64_t)offset,
                                  .stride = (int64_t)stride,
                                  .min = (int64_t)min,
                                  .max = (int64_t)max};
    return true;
  }
  if (why && !*why)
    *why = "no private typed-buffer root on either addend";
  return false;
}

static _Thread_local char vector_mixed_operand_buf[192];

/*
 * Name the operand the mixed-width check refused, together with the opcode of
 * its definition. Without this the reject only says "not loop-invariant",
 * which cannot distinguish an address computation that LICM should have
 * hoisted from a load or call the loop genuinely varies.
 */
static const char *vector_mixed_operand_reason(const nyr_func_t *f,
                                               const int *defs, int value,
                                               const char *kind) {
  const nyr_inst_t *d = NULL;
  if (f && defs && value >= 0 && value < f->next_value && defs[value] >= 0 &&
      (size_t)defs[value] < f->len)
    d = &f->data[(size_t)defs[value]];
  snprintf(vector_mixed_operand_buf, sizeof(vector_mixed_operand_buf),
           "mixed %s operand v%d (def op=%s) is not loop-invariant", kind,
           value, d ? nyr_op_name(d->op) : "none");
  return vector_mixed_operand_buf;
}

/*
 * True when `header` lies inside another natural loop, so a fill there runs
 * once per outer iteration. A one-off fill in straight-line setup code is not
 * worth vectorizing: it gains nothing measurable and switches the whole
 * function to the vector register mode (sssp, stringsearch measured slower).
 */
static bool lv_loop_is_nested(const nyr_cfg_t *cfg, size_t header) {
  if (!cfg || header >= cfg->block_count)
    return false;
  bool *member = calloc(cfg->block_count, sizeof(*member));
  if (!member)
    return false;
  bool nested = false;
  for (size_t b = 0; b < cfg->block_count && !nested; ++b) {
    for (size_t k = cfg->succ_offsets[b]; k < cfg->succ_offsets[b + 1]; ++k) {
      size_t h = cfg->succ_blocks[k];
      if (h == header || !nyr_cfg_dominates(cfg, h, b))
        continue;
      memset(member, 0, cfg->block_count * sizeof(*member));
      if (nyr_cfg_natural_loop_blocks(cfg, b, h, member, cfg->block_count) &&
          member[header]) {
        nested = true;
        break;
      }
    }
  }
  free(member);
  return nested;
}

static bool lv_invariant_store_disabled(void) {
  static _Atomic int off = -1;
  if (off < 0) {
    const char *env = getenv("NYTRIX_NO_VEC_INVARIANT_STORE");
    off = env && *env && strcmp(env, "0") != 0;
  }
  return off;
}

static bool tbuf_affine_memory_safe(const nyr_func_t *f, const int *defs,
                                    const nyr_cfg_t *cfg, const bool *in_loop,
                                    int address, int iv, int64_t init,
                                    int64_t trip, size_t use_pc,
                                    int64_t expected_stride, affine_t *out,
                                    bool *dynamic_offset, const char **why) {
  if (!f || !defs || !cfg || !in_loop || !out || !dynamic_offset || trip <= 0 ||
      address < 0 || address >= f->next_value || defs[address] < 0) {
    if (why)
      *why = "iteration window is unknown or empty";
    return false;
  }
  int root = -1;
  tbuf_offset_t access = {0};
  bool address_ok = tbuf_address_parts(f, defs, cfg, in_loop, address, iv, init,
                                       trip, use_pc, 0, &root, &access, why);
  if (!address_ok || root < 0 || !access.ok) {
    if (why && !*why)
      *why = "not a proven typed-buffer access";
    if (nyr_vector_trace_enabled()) {
      const nyr_inst_t *addr = &f->data[(size_t)defs[address]];
      const nyr_inst_t *a = addr->op == NYIR_ADD_I64 && addr->a >= 0 &&
                                    addr->a < f->next_value &&
                                    defs[addr->a] >= 0
                                ? &f->data[(size_t)defs[addr->a]]
                                : NULL;
      const nyr_inst_t *b = addr->op == NYIR_ADD_I64 && addr->b >= 0 &&
                                    addr->b < f->next_value &&
                                    defs[addr->b] >= 0
                                ? &f->data[(size_t)defs[addr->b]]
                                : NULL;
      ny_trace_line("VECTORIZE",
                    "tbuf affine: missing root/address v%d root=%d offset=%lld "
                    "op=%s addends=v%d(%s)/v%d(%s) incoming=%zu",
                    address, root, (long long)access.offset,
                    nyr_op_name(addr->op), addr->a,
                    a ? nyr_op_name(a->op) : "none", addr->b,
                    b ? nyr_op_name(b->op) : "none", addr->phi_incoming_len);
    }
    return false;
  }
  if (access.stride != expected_stride) {
    if (why)
      *why = expected_stride == 0
                 ? "address is not loop-invariant"
                 : "access stride is not 8 bytes per lane";
    return false;
  }
  /*
   * A loop-invariant dynamic base combined with this loop's induction is a
   * common row-major address shape (payload + row_bytes + column * 8).  The
   * dynamic base is identical for every lane of one widened access because
   * the lane address is (dynamic base) + (induction + lane) * stride, and
   * dependence between distinct accesses stays governed by
   * track_root_access: distinct streams sharing one root must have disjoint
   * byte ranges, and cross-root independence still requires a PHI proof.
   * Widening may therefore keep these row/column accesses vector when the
   * bounds proof covers the full lane window; treating the accesses as
   * offset-independent without that proof previously lost native SOR
   * updates, so the stride-8 lane extension below is the only shape allowed
   * past the flat dynamic rule.
   */
  int64_t bytes = 0;
  if (!known_alloc_bytes(f, defs, root, &bytes)) {
    if (why)
      *why = "allocation extent unknown";
    if (nyr_vector_trace_enabled())
      ny_trace_line("VECTORIZE",
                    "tbuf affine: unknown allocation bytes root=v%d", root);
    return false;
  }
  /*
   * Widened lanes never extend past the scalar induction range: the vector
   * body runs lane-0 addresses only up to vec_end - VF and a scalar tail
   * covers the remainder, so every lane address (cc_vec + lane) is an
   * address the scalar loop itself could take.  The single-element bound
   * below covers every access in the original iteration window.
   */
  if (!access.has_range || access.min < 0 || access.max < access.min ||
      access.max > bytes - 8) {
    if (why)
      *why = "affine byte range exceeds the allocation";
    if (nyr_vector_trace_enabled())
      ny_trace_line("VECTORIZE",
                    "tbuf affine: address=v%d offsets=[%lld,%lld] bytes=%lld",
                    address, (long long)access.min, (long long)access.max,
                    (long long)bytes);
    return false;
  }
  *out = (affine_t){.ok = true,
                    .root = root,
                    .offset = access.offset,
                    .stride = access.stride,
                    .has_dynamic_key = access.has_dynamic_key,
                    .dynamic_key = access.dynamic_key,
                    .has_byte_range = true,
                    .byte_begin = access.min,
                    .byte_end = access.max + 8};
  *dynamic_offset = access.dynamic;
  return true;
}

static bool affine_memory_range(const nyr_func_t *f, const int *defs,
                                affine_t *access, int64_t init, int64_t trip) {
  if (trip <= 0)
    return false;
  int64_t bytes = 0;
  if (!known_alloc_bytes(f, defs, access->root, &bytes))
    return false;
  ny_i128 first = (ny_i128)access->offset + (ny_i128)access->stride * init;
  ny_i128 end = first + (ny_i128)access->stride * (trip - 1) + 8;
  if (first < 0 || end > bytes)
    return false;
  access->has_byte_range = true;
  access->byte_begin = (int64_t)first;
  access->byte_end = (int64_t)end;
  return true;
}

static bool vector_memory_affine(const nyr_func_t *f, const int *defs,
                                 const nyr_cfg_t *cfg, const bool *in_loop,
                                 int address, int iv, int64_t init,
                                 bool variable_trip, int64_t trip,
                                 int64_t window_init, int64_t window_trip,
                                 size_t use_pc, affine_t *out,
                                 bool *dynamic_offset, const char **why) {
  affine_t access = affine_value(f, defs, cfg, in_loop, address, iv, 0);
  *dynamic_offset = false;
  if (why)
    *why = NULL;
  if (access.ok && access.stride == 8 &&
      root_is_private_memory(f, defs, access.root)) {
    bool proven = affine_memory_range(f, defs, &access,
                                      variable_trip ? window_init : init,
                                      variable_trip ? window_trip : trip);
    if (proven || variable_trip) {
      *out = access;
      return true;
    }
  }
  if (!variable_trip)
    return tbuf_affine_memory_safe(f, defs, cfg, in_loop, address, iv, init,
                                   trip, use_pc, 8, out, dynamic_offset, why);
  /*
   * Variable-trip loop: every vector lane is a scalar iteration, so bounding
   * the whole iteration window [window_init, window_init + window_trip) with
   * range facts on the start and limit covers all lanes and the tail.
   */
  if (window_trip <= 0) {
    if (why)
      *why = "variable trip count has no provable iteration window";
    return false;
  }
  return tbuf_affine_memory_safe(f, defs, cfg, in_loop, address, iv,
                                 window_init, window_trip, use_pc, 8, out,
                                 dynamic_offset, why);
}

/*
 * Prove that a loop-invariant typed-buffer address stays inside its private
 * allocation for every iteration of the loop window (stride 0).  The proof is
 * the same bounds proof that guards widened accesses, so a load of this
 * address cannot trap even when it is executed in the preheader of a loop
 * that runs zero times.
 */
static bool vector_invariant_memory_in_bounds(
    const nyr_func_t *f, const int *defs, const nyr_cfg_t *cfg,
    const bool *in_loop, int address, int iv, int64_t init, bool variable_trip,
    int64_t trip, int64_t window_init, int64_t window_trip, size_t use_pc,
    const char **why) {
  affine_t proof = {0};
  bool dynamic_offset = false;
  int64_t proof_init = variable_trip ? window_init : init;
  int64_t proof_trip = variable_trip ? window_trip : trip;
  if (proof_trip <= 0) {
    if (why)
      *why = "iteration window is unknown or empty";
    return false;
  }
  return tbuf_affine_memory_safe(f, defs, cfg, in_loop, address, iv,
                                 proof_init, proof_trip, use_pc, 0, &proof,
                                 &dynamic_offset, why);
}

/*
 * BCE may remove a typed-buffer check after proving the scalar access. In a
 * read-only loop, widening that access is safe when the checked address is an
 * invariant base plus an affine byte offset: each vector lane is one of the
 * scalar iterations already covered by the check, and no write can introduce
 * an alias dependence. Keep this fallback unavailable to stores and to loops
 * with calls or other memory effects.
 */
static bool vector_checked_read_affine(const nyr_func_t *f, const int *defs,
                                       const nyr_cfg_t *cfg,
                                       const bool *in_loop, int address, int iv,
                                       affine_t *out) {
  if (!f || !defs || !cfg || !in_loop || !out || address < 0 ||
      address >= f->next_value || defs[address] < 0)
    return false;
  const nyr_inst_t *addr = &f->data[(size_t)defs[address]];
  if (addr->op != NYIR_ADD_I64 ||
      (addr->flags & NYIR_INST_F_IN_BOUNDS_ADDR) == 0 ||
      value_defined_in_loop(f, defs, cfg, in_loop, addr->a))
    return false;
  tbuf_offset_t offset =
      tbuf_offset_value(f, defs, cfg, in_loop, addr->b, iv, 0);
  if (!offset.ok || offset.stride != 8)
    return false;
  *out = (affine_t){
      .ok = true, .root = -1, .offset = offset.offset, .stride = offset.stride};
  return true;
}

static bool value_is_scaled_loop_limit(const nyr_func_t *f, const int *defs,
                                       int value, int limit_v, int64_t scale) {
  if (!f || !defs || value < 0 || limit_v < 0 || scale <= 0)
    return false;
  value = nyr_vectorize_resolve_value(f, defs, value);
  limit_v = nyr_vectorize_resolve_value(f, defs, limit_v);
  if (value == limit_v)
    return scale == 1;
  if (value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  const nyr_inst_t *def = &f->data[(size_t)defs[value]];
  int64_t k = 0;
  if (def->op == NYIR_MUL_I64) {
    int other = -1;
    if (nyr_const_i64(f, defs, def->a, &k))
      other = nyr_vectorize_resolve_value(f, defs, def->b);
    else if (nyr_const_i64(f, defs, def->b, &k))
      other = nyr_vectorize_resolve_value(f, defs, def->a);
    return other == limit_v && k == scale;
  }
  if (def->op == NYIR_SHL_I64 &&
      nyr_vectorize_resolve_value(f, defs, def->a) == limit_v &&
      nyr_const_i64(f, defs, def->b, &k) && k >= 0 && k < 63) {
    uint64_t widened = UINT64_C(1) << (unsigned)k;
    return widened <= INT64_MAX && (int64_t)widened == scale;
  }
  return false;
}

/*
 * A variable-trip loop guarded by `iv < limit` can vectorize its ordinary
 * element bounds check when the check is exactly
 *
 *     iv * element_size < limit * element_size
 *
 * and the byte offset has no extra displacement.  The vector loop's end is
 * rounded down to a multiple of VF, so every lane of every vector chunk still
 * corresponds to a scalar iteration with iv < limit; the scalar tail handles
 * the remainder.  This is the common managed-tbuf indexing shape emitted by
 * lower.c for a retained list-length fact.
 */
static bool bounds_check_safe_variable(const nyr_func_t *f, const int *defs,
                                       const nyr_cfg_t *cfg,
                                       const bool *in_loop,
                                       const nyr_inst_t *check, int iv,
                                       int limit_v, int64_t init) {
  if (!check || check->op != NYIR_BOUNDS_CHECK || check->b < 0 ||
      check->c < 0 || limit_v < 0 || init < 0)
    return false;
  affine_t offset = affine_value(f, defs, cfg, in_loop, check->b, iv, 0);
  if (!offset.ok || offset.root >= 0 || offset.offset != 0 ||
      offset.stride <= 0)
    return false;
  return value_is_scaled_loop_limit(f, defs, check->c, limit_v, offset.stride);
}

static bool bounds_check_safe(const nyr_func_t *f, const int *defs,
                              const nyr_cfg_t *cfg, const bool *in_loop,
                              const nyr_inst_t *check, int iv, int64_t trip) {
  if (!check || check->op != NYIR_BOUNDS_CHECK || check->c >= 0 || trip <= 0)
    return false;
  affine_t base = affine_value(f, defs, cfg, in_loop, check->a, iv, 0);
  affine_t offset = affine_value(f, defs, cfg, in_loop, check->b, iv, 0);
  affine_t access = {0};
  if (!affine_add(base, offset, false, &access) || access.root < 0 ||
      access.offset < 0 || access.stride < 0)
    return false;
  int64_t bytes = 0;
  if (!known_alloc_bytes(f, defs, access.root, &bytes))
    return false;
  ny_i128 last =
      (ny_i128)access.offset + (ny_i128)access.stride * (trip - 1);
  bool ok = last >= 0 && last + 8 <= bytes;
  return ok;
}

/*
 * Range proofs traverse SSA graphs, not trees. A depth limit alone does not
 * bound the work: mutually recursive PHIs and shared expression DAGs can
 * revisit the same failed subproof exponentially. Share a finite work budget
 * across all recursive induction and SELECT/PHI queries for one address
 * proof. Exhaustion merely loses a proof, never establishes a range.
 */
enum { LV_RANGE_WORK_LIMIT = 1024 };
typedef struct {
  unsigned remaining;
} lv_range_work_t;

static bool value_range_under_guards_rec(
    const nyr_func_t *f, const int *defs, const nyr_cfg_t *cfg, size_t use_pc,
    int value, int loop_iv, int64_t init, int64_t trip, unsigned depth,
    nyr_range_t *out, lv_range_work_t *work);

/*
 * A dominating `if (value < 0) ... else ...` proves value >= 0 in its false
 * successor. Keep this deliberately narrow: one direct signed comparison,
 * one distinct false edge, and that edge must dominate the memory use.
 */
static bool value_guarded_nonnegative(const nyr_func_t *f, const int *defs,
                                      const nyr_cfg_t *cfg, int value,
                                      size_t use_pc) {
  if (!f || !defs || !cfg || value < 0 || value >= f->next_value ||
      use_pc >= f->len)
    return false;
  size_t use_block = cfg->inst_block[use_pc];
  value = nyr_vectorize_resolve_value(f, defs, value);
  if (value < 0)
    return false;
  for (size_t block = 0; block < cfg->block_count; ++block) {
    if (!nyr_cfg_dominates(cfg, block, use_block))
      continue;
    size_t branch_pc = SIZE_MAX;
    for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i)
      if (f->data[i].op == NYIR_BR_IF)
        branch_pc = i;
    if (branch_pc == SIZE_MAX)
      continue;
    const nyr_inst_t *br = &f->data[branch_pc];
    int condition = nyr_vectorize_resolve_value(f, defs, br->a);
    if (condition < 0 || condition >= f->next_value || defs[condition] < 0)
      continue;
    const nyr_inst_t *cmp = &f->data[(size_t)defs[condition]];
    int64_t zero = 1;
    if (cmp->op != NYIR_CMP_I64 ||
        (cmp->cmp != NYIR_CMP_LT && cmp->cmp != NYIR_CMP_GE) ||
        nyr_vectorize_resolve_value(f, defs, cmp->a) != value ||
        !nyr_const_i64(f, defs, cmp->b, &zero) || zero != 0)
      continue;
    size_t target = SIZE_MAX;
    if (!nyr_cfg_block_for_label(cfg, br->imm, &target))
      continue;
    /*
     * The branch must actually split the CFG into two distinct successors,
     * and its terminator must be in a block before the use. Block dominance
     * alone is insufficient when the use is in the guard block itself: the
     * branch is the block terminator, so an earlier load is not guarded by it.
     */
    size_t succ_begin = cfg->succ_offsets[block];
    size_t succ_end = cfg->succ_offsets[block + 1];
    if (block == use_block || succ_end - succ_begin != 2)
      continue;
    size_t false_block = SIZE_MAX;
    bool has_target = false;
    for (size_t e = succ_begin; e < succ_end; ++e) {
      size_t succ = cfg->succ_blocks[e];
      if (succ == target) {
        if (has_target) {
          false_block = SIZE_MAX;
          break;
        }
        has_target = true;
      } else if (false_block == SIZE_MAX) {
        false_block = succ;
      } else {
        false_block = SIZE_MAX;
        break;
      }
    }
    if (!has_target || false_block == SIZE_MAX || false_block == target)
      continue;
    if (cmp->cmp == NYIR_CMP_GE) {
      /*
       * A self-successor is the guard's loop-back edge, not its true arm.
       */
      if (target != block &&
          cfg->pred_offsets[target + 1] - cfg->pred_offsets[target] == 1 &&
          cfg->pred_blocks[cfg->pred_offsets[target]] == block &&
          nyr_cfg_dominates(cfg, target, use_block))
        return true;
      continue;
    }
    if (false_block == block ||
        cfg->pred_offsets[false_block + 1] -
                cfg->pred_offsets[false_block] !=
            1 ||
        cfg->pred_blocks[cfg->pred_offsets[false_block]] != block ||
        !nyr_cfg_dominates(cfg, false_block, use_block))
      continue;
    return true;
  }
  return false;
}

/*
 * Refine an outer induction PHI at a use dominated by its loop body edge.
 */
static bool guarded_induction_range(const nyr_func_t *f, const int *defs,
                                    const nyr_cfg_t *cfg, size_t use_pc,
                                    int value, nyr_range_t *out,
                                    unsigned depth, lv_range_work_t *work) {
  if (!f || !defs || !cfg || !out || use_pc >= f->len || value < 0 ||
      value >= f->next_value || defs[value] < 0)
    return false;
  size_t use_block = cfg->inst_block[use_pc];
  size_t p = (size_t)defs[value];
  const nyr_inst_t *phi = &f->data[p];
  size_t h = cfg->inst_block[p];
  if (phi->op != NYIR_PHI || phi->phi_incoming_len < 2 ||
      phi->phi_incoming_len != cfg->pred_offsets[h + 1] - cfg->pred_offsets[h])
    return false;
  int pre = -1;
  int64_t step = 0;
  size_t pre_block = SIZE_MAX;
  size_t latch_count = 0;
  bool valid = true;
  for (size_t k = 0; k < phi->phi_incoming_len && valid; ++k) {
    size_t pred = SIZE_MAX;
    if (!nyr_cfg_block_for_label(cfg, phi->phi_incoming[k].predecessor_label, &pred)) {
      valid = false;
      break;
    }
    for (size_t j = 0; j < k; ++j) {
      size_t prior = SIZE_MAX;
      if (!nyr_cfg_block_for_label(cfg, phi->phi_incoming[j].predecessor_label,
                           &prior) ||
          prior == pred) {
        valid = false;
        break;
      }
    }
    if (!valid)
      break;
    if (!nyr_cfg_is_backedge(cfg, pred, h)) {
      if (pre_block != SIZE_MAX) {
        valid = false;
        break;
      }
      pre_block = pred;
      pre = nyr_vectorize_resolve_value(f, defs, phi->phi_incoming[k].value);
      if (pre < 0)
        valid = false;
      continue;
    }

    int back = nyr_vectorize_resolve_value(f, defs, phi->phi_incoming[k].value);
    if (back < 0 || back >= f->next_value || defs[back] < 0) {
      valid = false;
      break;
    }
    const nyr_inst_t *update = &f->data[(size_t)defs[back]];
    size_t update_block = cfg->inst_block[(size_t)defs[back]];
    if (update->op != NYIR_ADD_I64 ||
        !nyr_cfg_dominates(cfg, h, update_block) ||
        !nyr_cfg_dominates(cfg, update_block, pred)) {
      valid = false;
      break;
    }
    int step_v = -1;
    if (nyr_vectorize_resolve_value(f, defs, update->a) == value)
      step_v = update->b;
    else if (nyr_vectorize_resolve_value(f, defs, update->b) == value)
      step_v = update->a;
    int64_t latch_step = 0;
    if (step_v < 0 || !nyr_const_i64(f, defs, step_v, &latch_step) ||
        latch_step <= 0 || (latch_count && latch_step != step)) {
      valid = false;
      break;
    }
    step = latch_step;
    ++latch_count;
  }
  /*
   * Every incoming edge must name one distinct CFG predecessor. Accept
   * multiple backedges only when each carries the same positive update;
   * an ambiguous edge or recurrence cannot borrow the simple range.
   */
  if (!valid || pre < 0 || pre_block == SIZE_MAX || latch_count == 0)
    return false;
  bool preds_match = true;
  for (size_t e = cfg->pred_offsets[h]; e < cfg->pred_offsets[h + 1]; ++e) {
    size_t pred = cfg->pred_blocks[e];
    size_t occurrences = 0;
    size_t matches = 0;
    for (size_t prior = cfg->pred_offsets[h]; prior < cfg->pred_offsets[h + 1];
         ++prior)
      occurrences += cfg->pred_blocks[prior] == pred;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
      size_t incoming = SIZE_MAX;
      if (nyr_cfg_block_for_label(cfg, phi->phi_incoming[k].predecessor_label,
                          &incoming) &&
          incoming == pred)
        ++matches;
    }
    if (occurrences != 1 || matches != 1) {
      preds_match = false;
      break;
    }
  }
  if (!preds_match || defs[pre] < 0)
    return false;
  int64_t init = 0;
  /*
   * A runtime start (for example `c = k + 1` under an outer guarded `k`)
   * contributes its own lower bound; the body-edge guard still caps the
   * value below the limit.
   */
  bool init_is_bound = false;
  if (!nyr_const_i64(f, defs, pre, &init)) {
    nyr_range_t start_range = {0};
    bool have = value_range_under_guards_rec(
        f, defs, cfg, use_pc, pre, -1, 0, 0, depth + 1, &start_range, work);
    if (!have || !start_range.has_min)
      return false;
    init = start_range.min;
    init_is_bound = true;
  }
  size_t branch = SIZE_MAX;
  for (size_t i = cfg->block_end[h]; i > cfg->block_start[h]; --i)
    if (f->data[i - 1].op == NYIR_BR_IF) {
      branch = i - 1;
      break;
    }
  if (branch == SIZE_MAX)
    return false;
  const nyr_inst_t *br = &f->data[branch];
  size_t body = SIZE_MAX;
  if (!nyr_cfg_block_for_label(cfg, br->imm, &body) ||
      !nyr_cfg_dominates(cfg, body, use_block) ||
      cfg->pred_offsets[body + 1] - cfg->pred_offsets[body] != 1 ||
      cfg->pred_blocks[cfg->pred_offsets[body]] != h || br->a < 0 ||
      br->a >= f->next_value || defs[br->a] < 0)
    return false;
  int cmp_v = nyr_vectorize_resolve_value(f, defs, br->a);
  const nyr_inst_t *cmp = &f->data[(size_t)defs[cmp_v]];
  /*
   * Loop headers often test a materialized boolean, `(k < n) != 0`;
   * look through the zero test to the compare that bounds `k`.
   */
  int64_t zero = -1;
  if (cmp->op == NYIR_CMP_I64 && cmp->cmp == NYIR_CMP_NE &&
      nyr_const_i64(f, defs, cmp->b, &zero) && zero == 0) {
    int inner = nyr_vectorize_resolve_value(f, defs, cmp->a);
    if (inner >= 0 && inner < f->next_value && defs[inner] >= 0 &&
        f->data[(size_t)defs[inner]].op == NYIR_CMP_I64)
      cmp = &f->data[(size_t)defs[inner]];
  }
  int64_t limit = 0;
  bool inclusive = cmp->cmp == NYIR_CMP_LE;
  if (cmp->op != NYIR_CMP_I64 || (cmp->cmp != NYIR_CMP_LT && !inclusive) ||
      nyr_vectorize_resolve_value(f, defs, cmp->a) != value ||
      !nyr_const_i64(f, defs, cmp->b, &limit) ||
      (inclusive ? init > limit : init >= limit))
    return false;
  ny_i128 distance = (ny_i128)limit - init - (inclusive ? 0 : 1);
  if (distance < 0)
    return false;
  ny_i128 n = distance / step;
  ny_i128 max = (ny_i128)init + n * step;
  if (init_is_bound) {
    /*
     * Unknown exact start: only the guard bounds the value.
     */
    max = (ny_i128)limit - (inclusive ? 0 : 1);
  }
  if (max < INT64_MIN || max > INT64_MAX || max + step > INT64_MAX)
    return false;
  *out = (nyr_range_t){
      .has_min = true, .has_max = true, .min = init, .max = (int64_t)max};
  return true;
}

/*
 * A two-edge PHI of a constant start and `phi + positive constant`.
 */
static bool linear_phi_any_start(const nyr_func_t *f, const int *defs,
                                 int value, int *init_value, int64_t *step,
                                 int64_t *latch_label) {
  if (value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  const nyr_inst_t *phi = &f->data[(size_t)defs[value]];
  if (phi->op != NYIR_PHI || phi->phi_incoming_len != 2)
    return false;
  for (size_t k = 0; k < 2; ++k) {
    int update =
        nyr_vectorize_resolve_value(f, defs, phi->phi_incoming[k].value);
    if (update < 0 || update >= f->next_value || defs[update] < 0)
      continue;
    const nyr_inst_t *add = &f->data[(size_t)defs[update]];
    if (add->op != NYIR_ADD_I64)
      continue;
    int other = nyr_vectorize_resolve_value(f, defs, add->a) == value   ? add->b
                : nyr_vectorize_resolve_value(f, defs, add->b) == value ? add->a
                                                                        : -1;
    if (other >= 0 && nyr_const_i64(f, defs, other, step) && *step > 0) {
      *init_value = phi->phi_incoming[1 - k].value;
      *latch_label = phi->phi_incoming[k].predecessor_label;
      return true;
    }
  }
  return false;
}

static bool linear_phi(const nyr_func_t *f, const int *defs, int value,
                       int64_t *start, int64_t *step, int64_t *latch_label) {
  int init_value = -1;
  return linear_phi_any_start(f, defs, value, &init_value, step, latch_label) &&
         nyr_const_i64(f, defs, init_value, start);
}

/*
 * Strength reduction turns `row * n` into its own counter beside the guarded
 * `row`. Both step once per iteration of the same back edge, so the guarded
 * counter's iteration count bounds the derived one.
 */
static bool derived_induction_range(const nyr_func_t *f, const int *defs,
                                    const nyr_cfg_t *cfg, size_t use_pc,
                                    int value, nyr_range_t *out,
                                    unsigned depth, lv_range_work_t *work) {
  int init_value = -1;
  int64_t step = 0, latch = -1;
  if (!linear_phi_any_start(f, defs, value, &init_value, &step, &latch))
    return false;
  nyr_range_t init_range = {0};
  int64_t start = 0;
  if (nyr_const_i64(f, defs, init_value, &start)) {
    init_range = (nyr_range_t){
        .has_min = true, .has_max = true, .min = start, .max = start};
  } else if (lv_two_level_iv_enabled()) {
    bool have_init = value_range_under_guards_rec(
        f, defs, cfg, (size_t)defs[value], init_value, -1, 0, 0, depth + 1,
        &init_range, work);
    if (!have_init || !init_range.has_min || !init_range.has_max)
      return false;
  } else {
    return false;
  }
  size_t header = cfg->inst_block[(size_t)defs[value]];
  for (size_t i = cfg->block_start[header]; i < cfg->block_end[header]; ++i) {
    const nyr_inst_t *other = &f->data[i];
    int64_t other_start = 0, other_step = 0, other_latch = -1;
    nyr_range_t guarded = {0};
    if (other->op != NYIR_PHI || other->dst < 0 || other->dst == value ||
        !linear_phi(f, defs, other->dst, &other_start, &other_step,
                    &other_latch) ||
        other_latch != latch ||
        !guarded_induction_range(f, defs, cfg, use_pc, other->dst, &guarded,
                                 depth + 1, work))
      continue;
    ny_i128 steps = ((ny_i128)guarded.max - guarded.min) / other_step;
    ny_i128 max = (ny_i128)init_range.max + steps * step;
    if (steps < 0 || max > INT64_MAX)
      return false;
    *out = (nyr_range_t){.has_min = true,
                         .has_max = true,
                         .min = init_range.min,
                         .max = (int64_t)max};
    return true;
  }
  return false;
}

/*
 * Range the non-self leaves of a loop-carried SELECT/PHI update. This covers
 * argmin-style state such as `best = select(better, candidate, best)`, where
 * control-flow lowering may wrap the SELECT in a merge PHI before feeding the
 * loop-header PHI. A self edge contributes no new values; every other leaf
 * must have an independently proven range at the update's program point.
 */
static bool value_range_from_select_update(
    const nyr_func_t *f, const int *defs, const nyr_cfg_t *cfg,
    size_t use_pc, int value, int loop_phi, int loop_iv, int64_t init,
    int64_t trip, unsigned depth, nyr_range_t *out, lv_range_work_t *work) {
  if (!f || !defs || !cfg || !out || value < 0 || value >= f->next_value ||
      depth > 24 || defs[value] < 0 || !work->remaining)
    return false;
  --work->remaining;
  value = nyr_vectorize_resolve_value(f, defs, value);
  if (value < 0 || value == loop_phi || defs[value] < 0)
    return false;
  const nyr_inst_t *in = &f->data[(size_t)defs[value]];
  if (in->op == NYIR_COPY)
    return value_range_from_select_update(
        f, defs, cfg, use_pc, in->a, loop_phi, loop_iv, init, trip,
        depth + 1, out, work);
  if (in->op == NYIR_PHI) {
    nyr_range_t induction = {0};
    /*
     * A merge PHI is handled by the leaf walk below. Do not start a second
     * general SELECT/PHI search on every node of that same walk.
     */
    if ((guarded_induction_range(f, defs, cfg, use_pc, value, &induction,
                                  depth + 1, work) ||
         derived_induction_range(f, defs, cfg, use_pc, value, &induction,
                                  depth + 1, work)) &&
        induction.has_min && induction.has_max &&
        induction.min <= induction.max) {
      *out = induction;
      return true;
    }
  }
  if (in->op == NYIR_PHI || in->op == NYIR_SELECT_I64) {
    size_t count = in->op == NYIR_PHI ? in->phi_incoming_len : 2;
    if (in->op == NYIR_PHI && (!count || !in->phi_incoming))
      return false;
    bool have = false;
    nyr_range_t combined = {0};
    for (size_t k = 0; k < count; ++k) {
      int incoming = in->op == NYIR_PHI
                         ? in->phi_incoming[k].value
                         : (k == 0 ? in->b : in->c);
      incoming = nyr_vectorize_resolve_value(f, defs, incoming);
      if (incoming == loop_phi)
        continue;
      nyr_range_t part = {0};
      if (!value_range_from_select_update(
              f, defs, cfg, use_pc, incoming, loop_phi, loop_iv, init, trip,
              depth + 1, &part, work) ||
          !part.has_min || !part.has_max || part.min > part.max)
        return false;
      if (!have) {
        combined = part;
        have = true;
      } else {
        if (part.min < combined.min)
          combined.min = part.min;
        if (part.max > combined.max)
          combined.max = part.max;
      }
    }
    if (have) {
      *out = combined;
      return true;
    }
    return false;
  }
  return value_range_under_guards_rec(f, defs, cfg, use_pc, value, loop_iv,
                                      init, trip, depth + 1, out, work);
}

static bool value_range_under_guards_rec(
    const nyr_func_t *f, const int *defs, const nyr_cfg_t *cfg, size_t use_pc,
    int value, int loop_iv, int64_t init, int64_t trip, unsigned depth,
    nyr_range_t *out, lv_range_work_t *work) {
  if (!f || !defs || !cfg || !out || value < 0 || value >= f->next_value ||
      depth > 32 || !work->remaining)
    return false;
  --work->remaining;
  if (value == loop_iv) {
    ny_i128 max = (ny_i128)init + trip - 1;
    if (trip <= 0 || max > INT64_MAX)
      return false;
    *out = (nyr_range_t){
        .has_min = true, .has_max = true, .min = init, .max = (int64_t)max};
    return true;
  }
  int di = defs[value];
  if (di < 0)
    return false;
  const nyr_inst_t *in = &f->data[(size_t)di];
  if (in->op == NYIR_CONST_I64) {
    *out = (nyr_range_t){
        .has_min = true, .has_max = true, .min = in->imm, .max = in->imm};
    return true;
  }
  if (in->op == NYIR_COPY)
    return value_range_under_guards_rec(
        f, defs, cfg, use_pc, in->a, loop_iv, init, trip, depth + 1, out, work);
  if (in->op == NYIR_PHI) {
    if (guarded_induction_range(f, defs, cfg, use_pc, value, out, depth, work) ||
        derived_induction_range(f, defs, cfg, use_pc, value, out, depth, work))
      return true;
    /*
     * Selection reductions commonly carry a bounded index through
     * `best = select(better, candidate, best)`. This is not an affine IV,
     * but its range is the union of the preheader seed and the non-self
     * select arm. Prove that arm at the select's own program point so an
     * outer loop guard (for example `candidate < n`) is available.
     */
    size_t header = cfg->inst_block[(size_t)di];
    if (in->phi_incoming_len == 2 && in->phi_incoming &&
        cfg->pred_offsets[header + 1] - cfg->pred_offsets[header] == 2) {
      int seed = -1;
      int update = -1;
      for (size_t k = 0; k < in->phi_incoming_len; ++k) {
        size_t pred = SIZE_MAX;
        if (!nyr_cfg_block_for_label(cfg, in->phi_incoming[k].predecessor_label,
                             &pred)) {
          seed = update = -1;
          break;
        }
        if (nyr_cfg_is_backedge(cfg, pred, header)) {
          if (update >= 0) {
            seed = update = -1;
            break;
          }
          update = in->phi_incoming[k].value;
        } else {
          if (seed >= 0) {
            seed = update = -1;
            break;
          }
          seed = in->phi_incoming[k].value;
        }
      }
      update = nyr_vectorize_resolve_value(f, defs, update);
      if (seed >= 0 && update >= 0 && update < f->next_value &&
          defs[update] >= 0) {
        nyr_range_t seed_range = {0}, update_range = {0};
        bool seed_ok = value_range_under_guards_rec(
            f, defs, cfg, (size_t)di, seed, loop_iv, init, trip, depth + 1,
            &seed_range, work);
        bool update_ok =
            seed_ok && seed_range.has_min && seed_range.has_max &&
            seed_range.min <= seed_range.max &&
            value_range_from_select_update(
                f, defs, cfg, (size_t)defs[update], update, value, loop_iv,
                init, trip, depth + 1, &update_range, work);
        if (seed_ok && update_ok && seed_range.has_min &&
            seed_range.has_max && update_range.has_min &&
            update_range.has_max && update_range.min <= update_range.max) {
          *out = (nyr_range_t){
              .has_min = true,
              .has_max = true,
              .min = seed_range.min < update_range.min ? seed_range.min
                                                       : update_range.min,
              .max = seed_range.max > update_range.max ? seed_range.max
                                                       : update_range.max};
          if (out->min < 0 &&
              value_guarded_nonnegative(f, defs, cfg, value, use_pc)) {
            if (out->max < 0)
              return false;
            out->min = 0;
          }
          return true;
        }
      }
    }
  }
  /*
   * C's `int` normalization, (x << 32) >> 32, is an identity on any value
   * already proven to fit in 32 bits.
   */
  int64_t shift = 0;
  if (in->op == NYIR_SAR_I64 && in->a >= 0 && defs[in->a] >= 0 &&
      nyr_const_i64(f, defs, in->b, &shift) && shift == 32 &&
      f->data[(size_t)defs[in->a]].op == NYIR_SHL_I64 &&
      nyr_const_i64(f, defs, f->data[(size_t)defs[in->a]].b, &shift) &&
      shift == 32) {
    nyr_range_t inner = {0};
    if (value_range_under_guards_rec(
            f, defs, cfg, use_pc, f->data[(size_t)defs[in->a]].a, loop_iv,
            init, trip, depth + 1, &inner, work) &&
        inner.has_min && inner.has_max && inner.min >= INT32_MIN &&
        inner.max <= INT32_MAX) {
      *out = inner;
      return true;
    }
  }
  /*
   * Do not traverse operands of operations for which we have no interval
   * transfer function (notably loads, calls and PHIs).
   */
  bool arithmetic = in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64 ||
                    in->op == NYIR_MUL_I64 || in->op == NYIR_SAR_I64 ||
                    in->op == NYIR_SHL_I64;
  nyr_range_t a = {0}, b = {0};
  bool have_a = arithmetic && value_range_under_guards_rec(
      f, defs, cfg, use_pc, in->a, loop_iv, init, trip, depth + 1, &a, work);
  bool have_b = have_a && a.has_min && a.has_max && a.min <= a.max &&
                value_range_under_guards_rec(
                    f, defs, cfg, use_pc, in->b, loop_iv, init, trip,
                    depth + 1, &b, work);
  if (have_b && b.has_min && b.has_max && b.min <= b.max) {
    ny_i128 lo = 0, hi = 0;
    if (in->op == NYIR_ADD_I64) {
      lo = (ny_i128)a.min + b.min;
      hi = (ny_i128)a.max + b.max;
    } else if (in->op == NYIR_SUB_I64) {
      lo = (ny_i128)a.min - b.max;
      hi = (ny_i128)a.max - b.min;
    } else if (in->op == NYIR_MUL_I64) {
      ny_i128 products[4] = {(ny_i128)a.min * b.min, (ny_i128)a.min * b.max,
                              (ny_i128)a.max * b.min, (ny_i128)a.max * b.max};
      lo = hi = products[0];
      for (size_t k = 1; k < 4; ++k) {
        if (products[k] < lo)
          lo = products[k];
        if (products[k] > hi)
          hi = products[k];
      }
    } else if (in->op == NYIR_SAR_I64 && a.min >= 0 && b.min == b.max &&
               b.min >= 0 && b.min <= 63) {
      lo = (uint64_t)a.min >> (unsigned)b.min;
      hi = (uint64_t)a.max >> (unsigned)b.min;
    } else if (in->op == NYIR_SHL_I64 && b.min == b.max && b.min >= 0 &&
               b.min <= 62) {
      ny_i128 scale = (ny_i128)1 << (unsigned)b.min;
      lo = (ny_i128)a.min * scale;
      hi = (ny_i128)a.max * scale;
    } else {
      lo = (ny_i128)INT64_MAX + 1;
      hi = (ny_i128)INT64_MIN - 1;
    }
    if (lo >= INT64_MIN && lo <= hi && hi <= INT64_MAX) {
      *out = (nyr_range_t){.has_min = true,
                           .has_max = true,
                           .min = (int64_t)lo,
                           .max = (int64_t)hi};
      return true;
    }
    return false;
  }
  if (in->range.has_min && in->range.has_max &&
      in->range.min <= in->range.max) {
    *out = in->range;
    return true;
  }
  return false;
}

static bool value_range_under_guards(const nyr_func_t *f, const int *defs,
                                     const nyr_cfg_t *cfg, size_t use_pc,
                                     int value, int loop_iv, int64_t init,
                                     int64_t trip, unsigned depth,
                                     nyr_range_t *out) {
  lv_range_work_t work = {.remaining = LV_RANGE_WORK_LIMIT};
  return value_range_under_guards_rec(f, defs, cfg, use_pc, value, loop_iv,
                                      init, trip, depth, out, &work);
}

static bool unique_loop_preheader(const nyr_cfg_t *cfg, const bool *in_loop,
                                  size_t header, size_t *out_preheader) {
  if (!cfg || !in_loop || !out_preheader || header >= cfg->block_count)
    return false;
  size_t preheader = SIZE_MAX;
  size_t outside = 0;
  for (size_t e = cfg->pred_offsets[header]; e < cfg->pred_offsets[header + 1];
       ++e) {
    size_t pred = cfg->pred_blocks[e];
    if (in_loop[pred])
      continue;
    preheader = pred;
    ++outside;
  }
  if (outside != 1 || preheader >= cfg->block_count)
    return false;
  size_t sb = cfg->succ_offsets[preheader];
  size_t se = cfg->succ_offsets[preheader + 1];
  if (se - sb != 1 || cfg->succ_blocks[sb] != header)
    return false;
  *out_preheader = preheader;
  return true;
}

static size_t block_insert_before_terminator(const nyr_func_t *f,
                                             const nyr_cfg_t *cfg,
                                             size_t block) {
  size_t at = cfg->block_end[block];
  while (at > cfg->block_start[block] && f->data[at - 1].op == NYIR_NOP)
    --at;
  if (at > cfg->block_start[block]) {
    nyr_op_t op = f->data[at - 1].op;
    if (op == NYIR_BR || op == NYIR_BR_IF || op == NYIR_RET)
      --at;
  }
  return at;
}

static bool fresh_labels(const nyr_func_t *f, int64_t *a, int64_t *b,
                         int64_t *c) {
  int64_t max_label = -1;
  for (size_t i = 0; f && i < f->len; ++i)
    if (f->data[i].op == NYIR_LABEL && f->data[i].imm > max_label)
      max_label = f->data[i].imm;
  if (max_label > INT64_MAX - 3)
    return false;
  *a = max_label + 1;
  *b = max_label + 2;
  *c = max_label + 3;
  return true;
}
enum {
  VEC_RED_NONE = 0,
  VEC_RED_ADD = 1,
  VEC_RED_SMAX = 2,
  VEC_RED_SMIN = 3
};

#define VEC_MAX_EXTRA_PHIS 8

typedef struct {
  int phi_dst;
  int phi_init;
  int64_t preheader_label;
  size_t phi_idx;
  size_t update_idx;
  int64_t step;
  bool update_has_phi_on_left;
  bool vec_arith;
  bool const_init;
  int64_t const_init_val;
  int step4_v;
  int init_v;
} vec_extra_phi_t;

typedef struct {
  bool valid;
  size_t load_pc;
  size_t address_pc;
  size_t address_len;
  size_t address_chain[64];
  int base;
  int offset;
} lv_indexed_read_t;

static void lv_shift_tracked_indices(size_t at, size_t delta, size_t *cmp_idx,
                                     size_t *control_idx, size_t *update_idx,
                                     size_t *phi_idx,
                                     size_t *preheader_insert_at,
                                     vec_extra_phi_t *extra_phis,
                                     size_t extra_phi_count) {
  if (cmp_idx && at <= *cmp_idx)
    *cmp_idx += delta;
  if (control_idx && at <= *control_idx)
    *control_idx += delta;
  if (update_idx && at <= *update_idx)
    *update_idx += delta;
  if (phi_idx && at <= *phi_idx)
    *phi_idx += delta;
  if (preheader_insert_at && *preheader_insert_at != SIZE_MAX &&
      at <= *preheader_insert_at)
    *preheader_insert_at += delta;
  for (size_t e = 0; e < extra_phi_count; ++e) {
    if (at <= extra_phis[e].phi_idx)
      extra_phis[e].phi_idx += delta;
    if (extra_phis[e].update_idx != SIZE_MAX && at <= extra_phis[e].update_idx)
      extra_phis[e].update_idx += delta;
  }
}

static nyr_inst_t lv_make_inst(nyr_op_t op, int dst, int a, int b, int c,
                               int64_t imm, nyr_cmp_t cmp,
                               nyr_scalar_class_t sc) {
  nyr_inst_t in = {.op = op,
                   .dst = dst,
                   .a = a,
                   .b = b,
                   .c = c,
                   .d = -1,
                   .e = -1,
                   .f = -1,
                   .imm = imm,
                   .cmp = cmp,
                   .scalar_class = sc};
  in.effects = nyr_inst_effects(&in);
  return in;
}

static int vec_resolve_copy(const nyr_func_t *f, const int *defs,
                            size_t val_count, int v);

static bool use_allowed(const nyr_func_t *f, const nyr_cfg_t *cfg,
                        const int *defs, size_t val_count,
                        const bool *in_loop, const bool *vec_value,
                        const bool *mask_value, const bool *rewritten,
                        const bool *use_iv_vec,
                        const unsigned char *broadcast_value, size_t user,
                        size_t reduction_update_idx, size_t reduction_cmp_idx,
                        int reduction_kind, int reduction_term,
                        const lv_indexed_read_t *indexed) {
  if (!f || !cfg || !in_loop || user >= f->len ||
      !in_loop[cfg->inst_block[user]])
    return false;
  const nyr_inst_t *in = &f->data[user];
  /*
   * The scalar base+offset address is discarded after gather rewriting. It
   * is the one permitted scalar consumer of the widened byte offset.
   */
  if (indexed && indexed->valid && user == indexed->address_pc)
    return in->op == NYIR_ADD_I64 &&
           (in->a == indexed->offset || in->b == indexed->offset);
  if (user == reduction_cmp_idx)
    return (reduction_kind == VEC_RED_SMAX || reduction_kind == VEC_RED_SMIN) &&
           in->op == NYIR_CMP_I64 && reduction_term >= 0 &&
           vec_value[reduction_term];
  if (user == reduction_update_idx) {
    if (reduction_kind == VEC_RED_SMAX || reduction_kind == VEC_RED_SMIN)
      return in->op == NYIR_SELECT_I64 && reduction_term >= 0 &&
             vec_value[reduction_term];
    int lhs = (!lv_red_copy_use_disabled() && defs && in->a >= 0)
                  ? vec_resolve_copy(f, defs, val_count, in->a)
                  : in->a;
    int rhs = (!lv_red_copy_use_disabled() && defs && in->b >= 0)
                  ? vec_resolve_copy(f, defs, val_count, in->b)
                  : in->b;
    int red = (!lv_red_copy_use_disabled() && defs && reduction_term >= 0)
                  ? vec_resolve_copy(f, defs, val_count, reduction_term)
                  : reduction_term;
    return (in->op == NYIR_ADD_I64 || in->op == NYIR_ADD_F64) &&
           reduction_term >= 0 &&
           ((lhs == red && in->b >= 0) || (rhs == red && in->a >= 0)) &&
           vec_value[reduction_term];
  }
  if (in->op == NYIR_STORE_I64)
    return in->c >= 0 && vec_value[in->c] &&
           !(mask_value && mask_value[in->c]);
  if (in->op == NYIR_COPY)
    return in->a >= 0 && vec_value[in->a];
  /*
   * Shifts, compares and selects were fully validated (operand widths,
   * masks, invariant splats) when the analysis marked them for rewriting.
   */
  if ((in->op == NYIR_SHL_I64 || in->op == NYIR_SAR_I64 ||
       in->op == NYIR_CMP_I64 || in->op == NYIR_SELECT_I64 ||
       in->op == NYIR_I64_TO_F64 ||
       (op_is_vec_i64_bin(in->op) && use_iv_vec && use_iv_vec[user]) ||
       (in->op == NYIR_DIV_I64 && !lv_const_div_use_disabled()) ||
       (in->op == NYIR_MOD_I64 && !lv_const_mod_disabled())) &&
      rewritten && rewritten[user])
    return true;
  if (!op_is_vec_i64_bin(in->op) && !op_is_vec_f64_bin(in->op))
    return false;
  if (in->a < 0 || in->b < 0)
    return false;
  if (broadcast_value)
    return (vec_value[in->a] || broadcast_value[in->a]) &&
           (vec_value[in->b] || broadcast_value[in->b]) &&
           (vec_value[in->a] || vec_value[in->b]);
  return vec_value[in->a] && vec_value[in->b];
}

static void replace_uses_outside_loop(nyr_func_t *f, const nyr_cfg_t *cfg,
                                      const bool *in_loop, int old_value,
                                      int new_value) {
  if (!f || !cfg || !in_loop || old_value < 0 || new_value < 0 ||
      old_value == new_value)
    return;
  for (size_t i = 0; i < f->len; ++i) {
    size_t block = cfg->inst_block[i];
    if (in_loop[block])
      continue;
    nyr_inst_t *in = &f->data[i];
    int *ops[] = {&in->a, &in->b, &in->c, &in->d, &in->e, &in->f};
    for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
      if (*ops[k] == old_value)
        *ops[k] = new_value;
    for (size_t k = 0; k < in->extra_args_len; ++k)
      if (in->extra_args[k] == old_value)
        in->extra_args[k] = new_value;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].value == old_value)
        in->phi_incoming[k].value = new_value;
  }
}

static bool value_used_outside_loop(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                    const bool *in_loop, int value) {
  for (size_t i = 0; i < f->len; ++i) {
    if (in_loop[cfg->inst_block[i]])
      continue;
    const nyr_inst_t *in = &f->data[i];
    const int ops[] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
      if (ops[k] == value)
        return true;
    for (size_t k = 0; k < in->extra_args_len; ++k)
      if (in->extra_args[k] == value)
        return true;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].value == value)
        return true;
  }
  return false;
}

static int vec_resolve_copy(const nyr_func_t *f, const int *defs,
                            size_t val_count, int v) {
  for (unsigned steps = 0; steps < 8; ++steps) {
    if (v < 0 || (size_t)v >= val_count || defs[v] < 0)
      return v;
    const nyr_inst_t *in = &f->data[(size_t)defs[v]];
    if (in->op != NYIR_COPY)
      return v;
    v = in->a;
  }
  return v;
}

static bool vec_value_nonnegative(const nyr_func_t *f, const int *defs,
                                  size_t val_count, int v, unsigned depth,
                                  bool *bounded_low);

static bool vec_sub_self_shr(const nyr_func_t *f, const int *defs,
                             size_t val_count, int lhs, int rhs) {
  int a = vec_resolve_copy(f, defs, val_count, lhs);
  int b = vec_resolve_copy(f, defs, val_count, rhs);
  if (b < 0 || (size_t)b >= val_count || defs[b] < 0)
    return false;
  const nyr_inst_t *bin = &f->data[(size_t)defs[b]];
  if (bin->op == NYIR_AND_I64) {
    int64_t m = 0;
    int inner = -1;
    if (nyr_const_i64(f, defs, bin->b, &m) && m >= 0)
      inner = bin->a;
    else if (nyr_const_i64(f, defs, bin->a, &m) && m >= 0)
      inner = bin->b;
    else
      return false;
    b = vec_resolve_copy(f, defs, val_count, inner);
    if (b < 0 || (size_t)b >= val_count || defs[b] < 0)
      return false;
    bin = &f->data[(size_t)defs[b]];
  }
  if (bin->op != NYIR_SAR_I64)
    return false;
  int64_t sh = 0;
  if (!nyr_const_i64(f, defs, bin->b, &sh) || sh < 1 || sh > 62)
    return false;
  return vec_resolve_copy(f, defs, val_count, bin->a) == a;
}

static bool vec_value_nonnegative(const nyr_func_t *f, const int *defs,
                                  size_t val_count, int v, unsigned depth,
                                  bool *bounded_low) {
  if (bounded_low)
    *bounded_low = false;
  v = vec_resolve_copy(f, defs, val_count, v);
  if (v < 0 || (size_t)v >= val_count || depth > 8 || defs[v] < 0)
    return false;
  const nyr_inst_t *in = &f->data[(size_t)defs[v]];
  if (in->range.has_min && in->range.min >= 0) {
    if (bounded_low && in->range.has_max && in->range.max <= (1LL << 61))
      *bounded_low = true;
    return true;
  }
  if (in->op == NYIR_CONST_I64) {
    if (in->imm < 0)
      return false;
    if (bounded_low && in->imm <= (1LL << 61))
      *bounded_low = true;
    return true;
  }
  if (in->op == NYIR_AND_I64) {
    int64_t ma = 0, mb = 0;
    if (nyr_const_i64(f, defs, in->a, &ma) && ma >= 0) {
      if (bounded_low && ma <= (1LL << 61))
        *bounded_low = true;
      return true;
    }
    if (nyr_const_i64(f, defs, in->b, &mb) && mb >= 0) {
      if (bounded_low && mb <= (1LL << 61))
        *bounded_low = true;
      return true;
    }
    bool ba = false, bb = false;
    if (vec_value_nonnegative(f, defs, val_count, in->a, depth + 1, &ba)) {
      if (bounded_low)
        *bounded_low = ba;
      return true;
    }
    if (vec_value_nonnegative(f, defs, val_count, in->b, depth + 1, &bb)) {
      if (bounded_low)
        *bounded_low = bb;
      return true;
    }
    return false;
  }
  if (in->op == NYIR_SAR_I64)
    return vec_value_nonnegative(f, defs, val_count, in->a, depth + 1,
                                 bounded_low);
  if (in->op == NYIR_ADD_I64) {
    bool ba = false, bb = false;
    return vec_value_nonnegative(f, defs, val_count, in->a, depth + 1, &ba) &&
           vec_value_nonnegative(f, defs, val_count, in->b, depth + 1, &bb) &&
           ba && bb;
  }
  if (in->op == NYIR_SUB_I64) {
    bool ba = false;
    if (vec_value_nonnegative(f, defs, val_count, in->a, depth + 1, &ba) &&
        vec_sub_self_shr(f, defs, val_count, in->a, in->b)) {
      if (bounded_low)
        *bounded_low = ba;
      return true;
    }
  }
  return false;
}

static bool lv_const_bcast_key(const nyr_func_t *f, const int *defs,
                               size_t val_count, int v, nyr_op_t *out_op,
                               int64_t *out_imm) {
  if (!f || !defs || v < 0)
    return false;
  int rv = vec_resolve_copy(f, defs, val_count, v);
  if (rv < 0 || (size_t)rv >= val_count || defs[rv] < 0 ||
      (size_t)defs[rv] >= f->len)
    return false;
  const nyr_inst_t *d = &f->data[(size_t)defs[rv]];
  if (d->op != NYIR_CONST_I64 && d->op != NYIR_CONST_F64)
    return false;
  *out_op = d->op;
  *out_imm = d->imm;
  return true;
}

static bool emit_i64_vector_accumulator(
    nyr_func_t *f, int vf, const bool *in_loop, int scalar_phi, int scalar_init,
    int vector_phi, int vector_update, int scalar_result,
    int64_t preheader_label, int64_t header_label, int64_t latch_label,
    int64_t dispatch_label, int invariant_term, int64_t trip,
    int reduction_kind, int shared_zero_vec) {
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg))
    return false;
  size_t preheader, header, exit = SIZE_MAX;
  if (!nyr_cfg_block_for_label(&cfg, preheader_label, &preheader) ||
      !nyr_cfg_block_for_label(&cfg, header_label, &header)) {
    nyr_cfg_free(&cfg);
    return false;
  }
  if (dispatch_label >= 0) {
    /*
     * The scalar tail already owns every use outside the vector loop.
     * Its entry PHI takes the horizontal sum from the named dispatch edge.
     */
    if (!nyr_cfg_block_for_label(&cfg, dispatch_label, &exit) ||
        cfg.pred_offsets[exit + 1] - cfg.pred_offsets[exit] != 1 ||
        cfg.pred_blocks[cfg.pred_offsets[exit]] != header) {
      nyr_cfg_free(&cfg);
      return false;
    }
  } else {
    for (size_t e = cfg.succ_offsets[header]; e < cfg.succ_offsets[header + 1];
         ++e) {
      size_t succ = cfg.succ_blocks[e];
      if (!in_loop[succ]) {
        if (exit != SIZE_MAX) {
          nyr_cfg_free(&cfg);
          return false;
        }
        exit = succ;
      }
    }
    if (exit != SIZE_MAX)
      replace_uses_outside_loop(f, &cfg, in_loop, scalar_phi, scalar_result);
  }
  if (exit == SIZE_MAX) {
    nyr_cfg_free(&cfg);
    return false;
  }

  bool is_minmax =
      reduction_kind == VEC_RED_SMAX || reduction_kind == VEC_RED_SMIN;
  int vector_zero = (!is_minmax && shared_zero_vec >= 0 && vf == 4)
                        ? shared_zero_vec
                        : f->next_value++;
  if (is_minmax) {
    size_t at = block_insert_before_terminator(f, &cfg, preheader);
    if (!nir_ensure_inst_space(f, 1)) {
      nyr_cfg_free(&cfg);
      return false;
    }
    memmove(&f->data[at + 1], &f->data[at], (f->len - at) * sizeof(*f->data));
    f->data[at] = lv_make_inst(NYIR_VEC8_SET1_I64, vector_zero, scalar_init,
                               -1, -1, 0, NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
    f->len += 1;
  } else if (shared_zero_vec < 0 || vf != 4) {
    size_t at = block_insert_before_terminator(f, &cfg, preheader);
    int zero = f->next_value++;
    if (!nir_ensure_inst_space(f, 2)) {
      nyr_cfg_free(&cfg);
      return false;
    }
    memmove(&f->data[at + 2], &f->data[at], (f->len - at) * sizeof(*f->data));
    f->data[at] = (nyr_inst_t){.op = NYIR_CONST_I64, .dst = zero, .imm = 0};
    f->data[at + 1] =
        (nyr_inst_t){.op = vf == 4 ? NYIR_VEC8_SET1_I64 : NYIR_VEC4_SET1_I64,
                     .dst = vector_zero,
                     .a = zero};
    f->data[at].effects = nyr_inst_effects(&f->data[at]);
    f->data[at + 1].effects = nyr_inst_effects(&f->data[at + 1]);
    f->len += 2;
  }
  nyr_cfg_free(&cfg);

  if (!nyr_cfg_build(f, &cfg))
    return false;
  if (!nyr_cfg_block_for_label(&cfg, header_label, &header)) {
    nyr_cfg_free(&cfg);
    return false;
  }
  size_t phi_at = cfg.block_start[header];
  while (phi_at < cfg.block_end[header] &&
         (f->data[phi_at].op == NYIR_LABEL || f->data[phi_at].op == NYIR_PHI))
    ++phi_at;
  if (!nir_ensure_inst_space(f, 1)) {
    nyr_cfg_free(&cfg);
    return false;
  }
  memmove(&f->data[phi_at + 1], &f->data[phi_at],
          (f->len - phi_at) * sizeof(*f->data));
  nyr_inst_t phi = {.op = NYIR_PHI, .dst = vector_phi};
  phi.phi_incoming = calloc(2, sizeof(*phi.phi_incoming));
  if (!phi.phi_incoming) {
    nyr_cfg_free(&cfg);
    return false;
  }
  phi.phi_incoming_len = 2;
  phi.phi_incoming[0] = (nyr_phi_incoming_t){
      .predecessor_label = preheader_label, .value = vector_zero};
  phi.phi_incoming[1] = (nyr_phi_incoming_t){.predecessor_label = latch_label,
                                             .value = vector_update};
  f->data[phi_at] = phi;
  ++f->len;
  for (size_t i = cfg.block_start[header]; i < cfg.block_end[header]; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_PHI || in->dst != scalar_phi)
      continue;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].predecessor_label == latch_label)
        in->phi_incoming[k].value = scalar_init;
    break;
  }
  nyr_cfg_free(&cfg);

  if (!nyr_cfg_build(f, &cfg))
    return false;
  /*
   * Insertions above add no control-flow edges or blocks. Keep the actual
   * exit, including an unlabeled fallthrough that observes the result before
   * branching to a named block.
   */
  if (exit >= cfg.block_count) {
    nyr_cfg_free(&cfg);
    return false;
  }
  size_t result_at = cfg.block_start[exit];
  while (result_at < cfg.block_end[exit] &&
         (f->data[result_at].op == NYIR_LABEL ||
          f->data[result_at].op == NYIR_PHI))
    ++result_at;
  if (is_minmax) {
    /*
     * Spill vector_phi into a 32-byte alloca and fold all 4 lanes plus
     * scalar_init using scalar signed compares and selects.
     */
    const size_t mm_len = 20;
    if (!nir_ensure_inst_space(f, mm_len)) {
      nyr_cfg_free(&cfg);
      return false;
    }
    memmove(&f->data[result_at + mm_len], &f->data[result_at],
            (f->len - result_at) * sizeof(*f->data));
    f->len += mm_len;
    nyr_cmp_t cmp_op =
        reduction_kind == VEC_RED_SMAX ? NYIR_CMP_GT : NYIR_CMP_LT;
    int slot = f->next_value++;
    int l0 = f->next_value++, l1 = f->next_value++, l2 = f->next_value++,
        l3 = f->next_value++;
    int o8 = f->next_value++, p1 = f->next_value++;
    int o16 = f->next_value++, p2 = f->next_value++;
    int o24 = f->next_value++, p3 = f->next_value++;
    int c1 = f->next_value++, m01 = f->next_value++;
    int c2 = f->next_value++, m23 = f->next_value++;
    int c3 = f->next_value++, mall = f->next_value++;
    int c4 = f->next_value++;
    size_t k = 0;
    f->data[result_at + k++] = lv_make_inst(NYIR_ALLOCA, slot, -1, -1, -1, 32,
                                            NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] =
        lv_make_inst(NYIR_VEC8_STORE_I64, -1, slot, vector_phi, -1, 0,
                     NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
    f->data[result_at + k++] = lv_make_inst(NYIR_LOAD_I64, l0, slot, -1, -1, 0,
                                            NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(NYIR_CONST_I64, o8, -1, -1, -1, 8,
                                            NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(NYIR_ADD_I64, p1, slot, o8, -1, 0,
                                            NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(NYIR_LOAD_I64, l1, p1, -1, -1, 0,
                                            NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(NYIR_CONST_I64, o16, -1, -1, -1, 16,
                                            NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(NYIR_ADD_I64, p2, slot, o16, -1, 0,
                                            NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(NYIR_LOAD_I64, l2, p2, -1, -1, 0,
                                            NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(NYIR_CONST_I64, o24, -1, -1, -1, 24,
                                            NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(NYIR_ADD_I64, p3, slot, o24, -1, 0,
                                            NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(NYIR_LOAD_I64, l3, p3, -1, -1, 0,
                                            NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(NYIR_CMP_I64, c1, l1, l0, -1, 0,
                                            cmp_op, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(
        NYIR_SELECT_I64, m01, c1, l1, l0, 0, NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(NYIR_CMP_I64, c2, l3, l2, -1, 0,
                                            cmp_op, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(
        NYIR_SELECT_I64, m23, c2, l3, l2, 0, NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(NYIR_CMP_I64, c3, m23, m01, -1, 0,
                                            cmp_op, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(
        NYIR_SELECT_I64, mall, c3, m23, m01, 0, NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] = lv_make_inst(
        NYIR_CMP_I64, c4, mall, scalar_init, -1, 0, cmp_op, NYIR_SCALAR_I64_RAW);
    f->data[result_at + k++] =
        lv_make_inst(NYIR_SELECT_I64, scalar_result, c4, mall, scalar_init, 0,
                     NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    nyr_cfg_free(&cfg);
    return true;
  }
  const size_t result_len = invariant_term >= 0 ? 4 : 1;
  if (!nir_ensure_inst_space(f, result_len)) {
    nyr_cfg_free(&cfg);
    return false;
  }
  memmove(&f->data[result_at + result_len], &f->data[result_at],
          (f->len - result_at) * sizeof(*f->data));
  f->len += result_len;
  if (invariant_term >= 0) {
    int count = f->next_value++, total = f->next_value++;
    int seed = f->next_value++;
    nyr_inst_t adjustment[] = {
        {.op = NYIR_CONST_I64,
         .dst = count,
         .imm = trip,
         .a = -1,
         .b = -1,
         .c = -1,
         .d = -1,
         .e = -1,
         .f = -1},
        {.op = NYIR_MUL_I64,
         .dst = total,
         .a = invariant_term,
         .b = count,
         .c = -1,
         .d = -1,
         .e = -1,
         .f = -1},
        {.op = NYIR_ADD_I64,
         .dst = seed,
         .a = scalar_init,
         .b = total,
         .c = -1,
         .d = -1,
         .e = -1,
         .f = -1},
    };
    for (size_t i = 0; i < 3; ++i) {
      adjustment[i].scalar_class = NYIR_SCALAR_I64_RAW;
      adjustment[i].effects = nyr_inst_effects(&adjustment[i]);
      f->data[result_at++] = adjustment[i];
    }
    scalar_init = seed;
  }
  f->data[result_at] = (nyr_inst_t){.op = vf == 4 ? NYIR_VEC8_REDUCE_ADD_I64
                                                  : NYIR_VEC4_REDUCE_ADD_I64,
                                    .dst = scalar_result,
                                    .a = scalar_init,
                                    .b = vector_phi,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1};
  f->data[result_at].effects = nyr_inst_effects(&f->data[result_at]);
  nyr_cfg_free(&cfg);
  return true;
}

static bool value_uses_pure_i64_arith(
    const nyr_func_t *f, const nyr_cfg_t *cfg, const bool *in_loop,
    const nyr_use_def_t *uses, size_t val_count, int root_val, size_t skip_idx0,
    size_t skip_idx1, size_t reduction_update_idx, size_t reduction_cmp_idx,
    const lv_indexed_read_t *indexed) {
  if (!f || !cfg || !in_loop || !uses || root_val < 0 ||
      (size_t)root_val >= val_count || (size_t)root_val >= uses->value_count)
    return false;
  bool *vis = calloc(val_count, sizeof(*vis));
  int *queue = malloc(val_count * sizeof(*queue));
  if (!vis || !queue) {
    free(vis);
    free(queue);
    return false;
  }
  size_t qh = 0, qt = 0;
  vis[root_val] = true;
  queue[qt++] = root_val;
  bool saw_arith = false;
  bool ok = true;
  while (qh < qt && ok) {
    int cur = queue[qh++];
    if (cur < 0 || (size_t)cur >= uses->value_count) {
      ok = false;
      break;
    }
    for (size_t u = uses->offsets[cur]; u < uses->offsets[cur + 1]; ++u) {
      size_t user = uses->users[u];
      if (cur == root_val && (user == skip_idx0 || user == skip_idx1))
        continue;
      if (user >= f->len || !in_loop[cfg->inst_block[user]]) {
        ok = false;
        break;
      }
      if (user == reduction_update_idx || user == reduction_cmp_idx) {
        saw_arith = true;
        continue;
      }
      const nyr_inst_t *uin = &f->data[user];
      if (indexed && indexed->valid && user == indexed->address_pc &&
          uin->op == NYIR_ADD_I64 &&
          (uin->a == cur || uin->b == cur) && cur == indexed->offset) {
        saw_arith = true;
        continue;
      }
      if (uin->op == NYIR_STORE_I64) {
        if (uin->c == cur && uin->a != cur && uin->b != cur) {
          saw_arith = true;
          continue;
        }
        ok = false;
        break;
      }
      if (uin->op == NYIR_I64_TO_F64 && uin->a == cur) {
        saw_arith = true;
        continue;
      }
      if (uin->op == NYIR_COPY || op_is_vec_i64_bin(uin->op) ||
          uin->op == NYIR_SHL_I64 || uin->op == NYIR_SAR_I64 ||
          uin->op == NYIR_CMP_I64 || uin->op == NYIR_SELECT_I64 ||
          (uin->op == NYIR_DIV_I64 && lv_const_div_enabled()) ||
          (uin->op == NYIR_MOD_I64 && !lv_const_mod_disabled())) {
        if ((uin->op == NYIR_SHL_I64 || uin->op == NYIR_SAR_I64 ||
             uin->op == NYIR_DIV_I64 || uin->op == NYIR_MOD_I64) &&
            (uin->a != cur || uin->b == cur)) {
          ok = false;
          break;
        }
        if (uin->op == NYIR_SELECT_I64 && uin->a == cur) {
          ok = false;
          break;
        }
        saw_arith = true;
        if (uin->dst >= 0 && (size_t)uin->dst < val_count && !vis[uin->dst]) {
          vis[uin->dst] = true;
          queue[qt++] = uin->dst;
        }
        continue;
      }
      ok = false;
      break;
    }
  }
  free(vis);
  free(queue);
  return ok && saw_arith;
}

static bool emit_vec8_iv_init(nyr_func_t *f, size_t at, bool const_init,
                              int64_t const_init_val, int init_val,
                              int64_t step, int init_v, int step4_v,
                              size_t *inserted_out) {
  if (!f || step == 0 || at > f->len)
    return false;
  ny_i128 s4 = (ny_i128)4 * step;
  if (s4 < INT64_MIN || s4 > INT64_MAX)
    return false;
  int64_t steps[3] = {0, 0, 0};
  for (int k = 1; k <= 3; ++k) {
    ny_i128 ks = (ny_i128)k * step;
    if (ks < INT64_MIN || ks > INT64_MAX)
      return false;
    steps[k - 1] = (int64_t)ks;
  }
  int64_t cvals[4] = {0, 0, 0, 0};
  if (const_init) {
    for (int k = 0; k < 4; ++k) {
      ny_i128 v = (ny_i128)const_init_val + (ny_i128)k * step;
      if (v < INT64_MIN || v > INT64_MAX)
        return false;
      cvals[k] = (int64_t)v;
    }
  } else if (init_val < 0) {
    return false;
  }
  size_t ins_len = const_init ? 18u : 20u;
  if (!nir_ensure_inst_space(f, ins_len))
    return false;
  memmove(&f->data[at + ins_len], &f->data[at],
          (f->len - at) * sizeof(*f->data));
  size_t w = 0;
  int slot = f->next_value++;
  f->data[at + w++] = lv_make_inst(NYIR_ALLOCA, slot, -1, -1, -1, 32,
                                   NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
  if (const_init) {
    int c0 = f->next_value++;
    f->data[at + w++] = lv_make_inst(NYIR_CONST_I64, c0, -1, -1, -1, cvals[0],
                                     NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
    f->data[at + w++] = lv_make_inst(NYIR_STORE_I64, -1, slot, -1, c0, 0,
                                     NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
    for (int k = 1; k <= 3; ++k) {
      int ok = f->next_value++, pk = f->next_value++, ck = f->next_value++;
      f->data[at + w++] =
          lv_make_inst(NYIR_CONST_I64, ok, -1, -1, -1, (int64_t)k * 8,
                       NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
      f->data[at + w++] = lv_make_inst(NYIR_ADD_I64, pk, slot, ok, -1, 0,
                                       NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
      f->data[at + w++] =
          lv_make_inst(NYIR_CONST_I64, ck, -1, -1, -1, cvals[k], NYIR_CMP_EQ,
                       NYIR_SCALAR_I64_RAW);
      f->data[at + w++] = lv_make_inst(NYIR_STORE_I64, -1, pk, -1, ck, 0,
                                       NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
    }
  } else {
    f->data[at + w++] = lv_make_inst(NYIR_STORE_I64, -1, slot, -1, init_val, 0,
                                     NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
    for (int k = 1; k <= 3; ++k) {
      int ok = f->next_value++, pk = f->next_value++;
      int sk = f->next_value++, vk = f->next_value++;
      f->data[at + w++] =
          lv_make_inst(NYIR_CONST_I64, ok, -1, -1, -1, (int64_t)k * 8,
                       NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
      f->data[at + w++] = lv_make_inst(NYIR_ADD_I64, pk, slot, ok, -1, 0,
                                       NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
      f->data[at + w++] =
          lv_make_inst(NYIR_CONST_I64, sk, -1, -1, -1, steps[k - 1],
                       NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
      f->data[at + w++] = lv_make_inst(NYIR_ADD_I64, vk, init_val, sk, -1, 0,
                                       NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
      f->data[at + w++] = lv_make_inst(NYIR_STORE_I64, -1, pk, -1, vk, 0,
                                       NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
    }
  }
  f->data[at + w++] = lv_make_inst(NYIR_VEC8_LOAD_I64, init_v, slot, -1, -1, 0,
                                   NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
  int cs4 = f->next_value++;
  f->data[at + w++] = lv_make_inst(NYIR_CONST_I64, cs4, -1, -1, -1, (int64_t)s4,
                                   NYIR_CMP_EQ, NYIR_SCALAR_I64_RAW);
  f->data[at + w++] = lv_make_inst(NYIR_VEC8_SET1_I64, step4_v, cs4, -1, -1, 0,
                                   NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
  f->len += ins_len;
  if (inserted_out)
    *inserted_out = ins_len;
  return w == ins_len;
}

/*
 * variable-trip helpers
 */

/*
 * Emit a guarded vector bound:
 *   in_range = limit > init
 *   d = limit - init
 *   d = d & -in_range
 *   vec_end = init + (d & ~(VF-1))
 *
 * The predicate is deliberately computed from the original operands, before
 * the subtraction.  Testing the potentially wrapped difference would turn an
 * overflowing positive range into a zero-trip loop (or a reversed range into
 * work).  NyIR integer arithmetic is wrapping, so masking the wrapped value is
 * safe after the original-order predicate has proved the range non-empty.
 */
#define NYIR_VEC_END_PREHEADER_LEN 8
static int emit_vec_end(nyr_func_t *f, size_t insert_at, int limit_v,
                        int init_v, int vf) {
  if (vf <= 0 || (vf & (vf - 1)) != 0)
    return -1;
  int trip = f->next_value++;
  int zero_v = f->next_value++;
  int in_range = f->next_value++;
  int range_mask = f->next_value++;
  int clamped = f->next_value++;
  int mask_v = f->next_value++;
  int vec_trip = f->next_value++;
  int vec_end = f->next_value++;
  int64_t mask = (int64_t)(~((uint64_t)(vf - 1)));

  nyr_inst_t preheader[] = {
      {.op = NYIR_SUB_I64,
       .dst = trip,
       .a = limit_v,
       .b = init_v,
       .c = -1,
       .d = -1,
       .e = -1,
       .f = -1},
      {.op = NYIR_CONST_I64,
       .dst = zero_v,
       .a = -1,
       .b = -1,
       .c = -1,
       .d = -1,
       .e = -1,
       .f = -1,
       .imm = 0},
      {.op = NYIR_CMP_I64,
       .dst = in_range,
       .a = limit_v,
       .b = init_v,
       .c = -1,
       .d = -1,
       .e = -1,
       .f = -1,
       .cmp = NYIR_CMP_GT},
      {.op = NYIR_SUB_I64,
       .dst = range_mask,
       .a = zero_v,
       .b = in_range,
       .c = -1,
       .d = -1,
       .e = -1,
       .f = -1},
      {.op = NYIR_AND_I64,
       .dst = clamped,
       .a = trip,
       .b = range_mask,
       .c = -1,
       .d = -1,
       .e = -1,
       .f = -1},
      {.op = NYIR_CONST_I64,
       .dst = mask_v,
       .a = -1,
       .b = -1,
       .c = -1,
       .d = -1,
       .e = -1,
       .f = -1,
       .imm = mask},
      {.op = NYIR_AND_I64,
       .dst = vec_trip,
       .a = clamped,
       .b = mask_v,
       .c = -1,
       .d = -1,
       .e = -1,
       .f = -1},
      {.op = NYIR_ADD_I64,
       .dst = vec_end,
       .a = init_v,
       .b = vec_trip,
       .c = -1,
       .d = -1,
       .e = -1,
       .f = -1},
  };

  size_t n = sizeof(preheader) / sizeof(preheader[0]);
  if (!nir_ensure_inst_space(f, n))
    return -1;
  memmove(&f->data[insert_at + n], &f->data[insert_at],
          (f->len - insert_at) * sizeof(*f->data));
  memcpy(&f->data[insert_at], preheader, n * sizeof(*preheader));
  f->len += n;
  for (size_t k = 0; k < n; ++k)
    f->data[insert_at + k].effects = nyr_inst_effects(&f->data[insert_at + k]);

  return vec_end;
}

/*
 * Save the scalar loop body (instructions between header CMP and latch BR)
 * into a heap-allocated buffer.  Excludes PHIs, the IV update, the header
 * CMP/BR_IF, labels, and branches.  Returns the count of saved instructions
 * or -1 on OOM.
 */
static int save_loop_body(const nyr_func_t *f, const nyr_cfg_t *cfg,
                          const bool *in_loop, size_t head_idx, size_t back,
                          size_t phi_idx, size_t update_idx, size_t cmp_idx,
                          size_t control_idx, nyr_inst_t **out_body) {
  size_t cap = 64;
  *out_body = malloc(cap * sizeof(nyr_inst_t));
  if (!*out_body)
    return -1;
  size_t count = 0;
  for (size_t i = head_idx + 1; i < back; ++i) {
    if (!cfg || !in_loop || !in_loop[cfg->inst_block[i]])
      continue;
    if (i == phi_idx || i == update_idx || i == cmp_idx || i == control_idx)
      continue;
    nyr_op_t op = f->data[i].op;
    if (op == NYIR_LABEL || op == NYIR_BR || op == NYIR_PHI || op == NYIR_BR_IF)
      continue;
    if (count >= cap) {
      cap *= 2;
      nyr_inst_t *n = realloc(*out_body, cap * sizeof(nyr_inst_t));
      if (!n) {
        free(*out_body);
        *out_body = NULL;
        return -1;
      }
      *out_body = n;
    }
    /*
     * Shallow copy — no phi/extra/arg owned metadata in body ops.
     */
    (*out_body)[count++] = f->data[i];
  }
  return (int)count;
}

/*
 * Duplicate one already-vectorized, straight-line loop body so each backedge
 * processes adjacent vector chunks. This is intentionally limited to a single
 * body/latch block and loops without reductions or non-IV recurrences: every
 * copy is independent and uses iv + chunk*vf, while scalar cleanup handles
 * any remainder after the widened step.
 */
static bool vector_unroll_shape(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                size_t body_block, size_t update_idx) {
  if (!f || !cfg || body_block >= cfg->block_count ||
      cfg->block_label[body_block] < 0 ||
      update_idx < cfg->block_start[body_block] ||
      update_idx >= cfg->block_end[body_block])
    return false;
  size_t end = cfg->block_end[body_block];
  while (end > cfg->block_start[body_block] && f->data[end - 1].op == NYIR_NOP)
    --end;
  if (end <= cfg->block_start[body_block] || f->data[end - 1].op != NYIR_BR)
    return false;
  for (size_t i = cfg->block_start[body_block]; i + 1 < end; ++i) {
    nyr_op_t op = f->data[i].op;
    if (op == NYIR_PHI || op == NYIR_BR || op == NYIR_BR_IF || op == NYIR_RET ||
        f->data[i].phi_incoming_len != 0 || f->data[i].extra_args_len != 0)
      return false;
    /*
     * Only instructions before the induction update are copied, while the
     * step still grows by the unroll factor. A load or store left after the
     * update would run once per unrolled iteration and skip the rest.
     */
    if (i > update_idx && (nyr_effective_effects(&f->data[i]) &
                           (NYIR_EFFECT_READ_MEMORY |
                            NYIR_EFFECT_WRITE_MEMORY)))
      return false;
  }
  return true;
}

static bool vector_unroll_body(nyr_func_t *f, int64_t body_label,
                               size_t update_idx, int iv, int vf, int factor,
                               int reduction_phi_dst, int reduction_update_dst,
                               int *pending_phi_update,
                               int vector_iv_phi, int vector_iv_update,
                               size_t *inserted_count) {
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg))
    return false;
  size_t body_block = SIZE_MAX;
  for (size_t b = 0; b < cfg.block_count; ++b)
    if (cfg.block_label[b] == body_label) {
      body_block = b;
      break;
    }
  if (body_block == SIZE_MAX) {
    nyr_cfg_free(&cfg);
    return false;
  }
  size_t begin = cfg.block_start[body_block];
  size_t end = cfg.block_end[body_block];
  while (end > begin && f->data[end - 1].op == NYIR_NOP)
    --end;
  if (!vector_unroll_shape(f, &cfg, body_block, update_idx) || iv < 0 ||
      iv >= f->next_value || vf <= 0 || factor < 2 || factor > 32 ||
      update_idx >= end) {
    nyr_cfg_free(&cfg);
    return false;
  }

  size_t clone_count = 0;
  for (size_t i = begin; i < update_idx; ++i)
    if (f->data[i].op != NYIR_LABEL && f->data[i].op != NYIR_NOP &&
        !(vector_iv_phi >= 0 && f->data[i].dst == vector_iv_update))
      ++clone_count;
  size_t chunk_setup = vector_iv_phi >= 0 ? 4u : 2u;
  if (clone_count > SIZE_MAX - chunk_setup ||
      (size_t)(factor - 1) > SIZE_MAX / (clone_count + chunk_setup)) {
    nyr_cfg_free(&cfg);
    return false;
  }
  size_t per_chunk = clone_count + chunk_setup;
  size_t total_insert = (size_t)(factor - 1) * per_chunk;
  if (!nir_ensure_inst_space(f, total_insert)) {
    nyr_cfg_free(&cfg);
    return false;
  }
  int original_value_count = f->next_value;
  nyr_inst_t *clones = calloc(total_insert, sizeof(*clones));
  int *remap = malloc((size_t)original_value_count * sizeof(*remap));
  int *defs = nyr_build_defs(f);
  if (!clones || !remap || !defs) {
    free(clones);
    free(remap);
    free(defs);
    nyr_cfg_free(&cfg);
    return false;
  }
  size_t vector_step_const_pc = SIZE_MAX;
  int64_t vector_step_scaled = 0;
  if (vector_iv_phi >= 0) {
    if (vector_iv_phi >= original_value_count || vector_iv_update < 0 ||
        vector_iv_update >= f->next_value ||
        defs[vector_iv_update] < 0) {
      free(clones);
      free(remap);
      free(defs);
      nyr_cfg_free(&cfg);
      return false;
    }
    const nyr_inst_t *iv_update = &f->data[(size_t)defs[vector_iv_update]];
    int step_vec = iv_update->op == NYIR_VEC8_ADD_I64 ? iv_update->b : -1;
    int set1_pc = step_vec >= 0 && step_vec < f->next_value ? defs[step_vec] : -1;
    int step_scalar = set1_pc >= 0 && f->data[(size_t)set1_pc].op == NYIR_VEC8_SET1_I64
                          ? f->data[(size_t)set1_pc].a
                          : -1;
    int step_pc = step_scalar >= 0 && step_scalar < f->next_value
                      ? defs[step_scalar]
                      : -1;
    if (step_pc < 0 || f->data[(size_t)step_pc].op != NYIR_CONST_I64 ||
        (size_t)step_pc >= update_idx) {
      free(clones);
      free(remap);
      free(defs);
      nyr_cfg_free(&cfg);
      return false;
    }
    ny_i128 scaled = (ny_i128)f->data[(size_t)step_pc].imm * factor;
    if (scaled < INT64_MIN || scaled > INT64_MAX) {
      free(clones);
      free(remap);
      free(defs);
      nyr_cfg_free(&cfg);
      return false;
    }
    vector_step_const_pc = (size_t)step_pc;
    vector_step_scaled = (int64_t)scaled;
  }
  size_t out = 0;
  int previous_reduction = reduction_update_dst;
  for (int chunk = 1; chunk < factor; ++chunk) {
    for (int v = 0; v < original_value_count; ++v)
      remap[v] = -1;
    if (reduction_phi_dst >= 0) {
      if (reduction_phi_dst >= original_value_count || previous_reduction < 0 ||
          previous_reduction >= f->next_value) {
        if (nyr_vector_trace_enabled())
          ny_trace_line("VECTORIZE",
                        "unroll: invalid reduction chain phi=%d previous=%d "
                        "values=%d",
                        reduction_phi_dst, previous_reduction,
                        original_value_count);
        free(clones);
        free(remap);
        free(defs);
        nyr_cfg_free(&cfg);
        return false;
      }
      remap[reduction_phi_dst] = previous_reduction;
    }
    int offset_v = f->next_value++;
    int chunk_iv = f->next_value++;
    clones[out] = (nyr_inst_t){.op = NYIR_CONST_I64,
                               .dst = offset_v,
                               .a = -1,
                               .b = -1,
                               .c = -1,
                               .d = -1,
                               .e = -1,
                               .f = -1,
                               .imm = (int64_t)vf * chunk};
    clones[out].effects = nyr_inst_effects(&clones[out]);
    ++out;
    clones[out] = (nyr_inst_t){.op = NYIR_ADD_I64,
                               .dst = chunk_iv,
                               .a = iv,
                               .b = offset_v,
                               .c = -1,
                               .d = -1,
                               .e = -1,
                               .f = -1};
    clones[out].effects = nyr_inst_effects(&clones[out]);
    ++out;
    remap[iv] = chunk_iv;
    if (vector_iv_phi >= 0) {
      int vector_offset = f->next_value++;
      int chunk_vector_iv = f->next_value++;
      clones[out] = lv_make_inst(NYIR_VEC8_SET1_I64, vector_offset, offset_v,
                                 -1, -1, 0, NYIR_CMP_EQ,
                                 NYIR_SCALAR_UNKNOWN);
      clones[out].effects = nyr_inst_effects(&clones[out]);
      ++out;
      clones[out] = lv_make_inst(NYIR_VEC8_ADD_I64, chunk_vector_iv,
                                 vector_iv_phi, vector_offset, -1, 0,
                                 NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
      clones[out].effects = nyr_inst_effects(&clones[out]);
      ++out;
      remap[vector_iv_phi] = chunk_vector_iv;
    }

    for (size_t i = begin; i < update_idx; ++i) {
      nyr_inst_t in = f->data[i];
      if (in.op == NYIR_LABEL || in.op == NYIR_NOP ||
          (vector_iv_phi >= 0 && in.dst == vector_iv_update))
        continue;
      if (in.dst >= 0) {
        if (in.dst >= original_value_count) {
          free(clones);
          free(remap);
          free(defs);
          nyr_cfg_free(&cfg);
          return false;
        }
        remap[in.dst] = f->next_value++;
        in.dst = remap[in.dst];
      }
      int *operands[] = {&in.a, &in.b, &in.c, &in.d, &in.e, &in.f};
      for (size_t k = 0; k < sizeof(operands) / sizeof(operands[0]); ++k) {
        int v = *operands[k];
        if (v < 0 || v >= original_value_count)
          continue;
        if (remap[v] >= 0)
          *operands[k] = remap[v];
        else if (nyr_vectorize_resolve_value(f, defs, v) == iv)
          /*
           * The loop body can refer to a COPY alias of the IV that was
           * defined in the header rather than in this cloned block.  Remap
           * that alias too, otherwise cloned address calculations keep
           * loading/storing the first vector chunk's addresses.
           */
          *operands[k] = chunk_iv;
      }
      in.effects = nyr_inst_effects(&in);
      nyr_clear_derived_facts(&in);
      clones[out++] = in;
    }
    if (reduction_phi_dst >= 0) {
      if (reduction_update_dst >= original_value_count ||
          remap[reduction_update_dst] < 0) {
        if (nyr_vector_trace_enabled())
          ny_trace_line("VECTORIZE",
                        "unroll: missing cloned reduction update=%d remap=%d",
                        reduction_update_dst,
                        reduction_update_dst < original_value_count
                            ? remap[reduction_update_dst]
                            : -1);
        free(clones);
        free(remap);
        free(defs);
        nyr_cfg_free(&cfg);
        return false;
      }
      previous_reduction = remap[reduction_update_dst];
    }
  }
  if (out != total_insert) {
    free(clones);
    free(remap);
    free(defs);
    nyr_cfg_free(&cfg);
    return false;
  }
  if (pending_phi_update) {
    /*
     * The vector PHI is inserted after the loop body is widened.
     */
    *pending_phi_update = previous_reduction;
  } else if (reduction_phi_dst >= 0) {
    bool chained = false;
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *in = &f->data[i];
      if (in->op != NYIR_PHI || in->dst != reduction_phi_dst)
        continue;
      for (size_t k = 0; k < in->phi_incoming_len; ++k) {
        if (in->phi_incoming[k].predecessor_label == body_label &&
            in->phi_incoming[k].value == reduction_update_dst) {
          in->phi_incoming[k].value = previous_reduction;
          chained = true;
        }
      }
      break;
    }
    if (!chained) {
      if (nyr_vector_trace_enabled())
        ny_trace_line("VECTORIZE",
                      "unroll: reduction phi edge not found phi=%d update=%d "
                      "body=%lld previous=%d",
                      reduction_phi_dst, reduction_update_dst,
                      (long long)body_label, previous_reduction);
      free(clones);
      free(remap);
      free(defs);
      nyr_cfg_free(&cfg);
      return false;
    }
  }
  if (vector_step_const_pc != SIZE_MAX)
    f->data[vector_step_const_pc].imm = vector_step_scaled;
  memmove(&f->data[update_idx + total_insert], &f->data[update_idx],
          (f->len - update_idx) * sizeof(*f->data));
  memcpy(&f->data[update_idx], clones, total_insert * sizeof(*clones));
  f->len += total_insert;
  if (inserted_count)
    *inserted_count = total_insert;
  free(clones);
  free(remap);
  free(defs);
  nyr_cfg_free(&cfg);
  return true;
}

/*
 * Emit a scalar cleanup loop from `vec_end` to `limit` with stride 1.
 * The body is remapped from `saved_body` — each `dst` gets a new value ID
 * and operands are updated.  Loop-invariant operands keep their original
 * IDs.  The cleanup is appended at the end of `f`.
 */
static bool emit_scalar_tail(nyr_func_t *f, const nyr_inst_t *saved_body,
                             int saved_count, int old_iv, int vec_end_v,
                             int limit_v, int64_t exit_label,
                             int64_t dispatch_label, int64_t scalar_label,
                             int64_t scalar_latch_label, int old_reduction_phi,
                             int vector_reduction_v, int old_reduction_update,
                             int tail_acc_v, int tail_iv_v) {
  /*
   * Allocate remap: old value ID → new value ID.  Size to f->next_value
   * before we start allocating new values.  A variable-trip reduction uses a
   * reserved tail_acc_v so outside-loop consumers can already point at the
   * scalar-tail PHI before this appended cleanup block is materialized.
   */
  int old_max = f->next_value;
  int remap_cap = old_max + saved_count * 2 + 16;
  int *remap = calloc((size_t)remap_cap, sizeof(*remap));
  if (!remap)
    return false;
  for (int v = 0; v < remap_cap; ++v)
    remap[v] = -1;

  int siv = tail_iv_v >= 0 ? tail_iv_v : f->next_value++; /* scalar IV */
  int siv_next_v = f->next_value++; /* scalar IV + 1 */
  int scmp = f->next_value++;       /* scalar cmp */
  if (old_iv >= 0 && old_iv < old_max)
    remap[old_iv] = siv;
  if (old_reduction_phi >= 0) {
    if (tail_acc_v < 0 || tail_acc_v >= old_max || vector_reduction_v < 0 ||
        old_reduction_update < 0 || old_reduction_update >= old_max) {
      free(remap);
      return false;
    }
    remap[old_reduction_phi] = tail_acc_v;
  }

  /*
   * Pre-allocate value IDs for each saved instruction.
   */
  for (int k = 0; k < saved_count; ++k) {
    if (saved_body[k].dst >= 0) {
      if (saved_body[k].dst >= remap_cap) {
        free(remap);
        return false;
      }
      remap[saved_body[k].dst] = f->next_value++;
    }
  }

  /*
   * Emit scalar header: LABEL, IV PHI, optional reduction PHI, CMP, BR_IF.
   */
  size_t header_at = f->len;
  size_t hdr_n = old_reduction_phi >= 0 ? 5u : 4u;
  if (!nir_ensure_inst_space(f, hdr_n)) {
    free(remap);
    return false;
  }
  f->data[f->len++] = (nyr_inst_t){.op = NYIR_LABEL,
                                   .dst = -1,
                                   .imm = scalar_label,
                                   .a = -1,
                                   .b = -1,
                                   .c = -1,
                                   .d = -1,
                                   .e = -1,
                                   .f = -1};
  f->data[f->len++] = (nyr_inst_t){.op = NYIR_PHI,
                                   .dst = siv,
                                   .a = -1,
                                   .b = -1,
                                   .c = -1,
                                   .d = -1,
                                   .e = -1,
                                   .f = -1};
  size_t acc_phi_at = SIZE_MAX;
  if (old_reduction_phi >= 0) {
    acc_phi_at = f->len;
    f->data[f->len++] = (nyr_inst_t){.op = NYIR_PHI,
                                     .dst = tail_acc_v,
                                     .a = -1,
                                     .b = -1,
                                     .c = -1,
                                     .d = -1,
                                     .e = -1,
                                     .f = -1};
  }
  f->data[f->len++] = (nyr_inst_t){.op = NYIR_CMP_I64,
                                   .dst = scmp,
                                   .a = siv,
                                   .b = limit_v,
                                   .cmp = NYIR_CMP_GE,
                                   .c = -1,
                                   .d = -1,
                                   .e = -1,
                                   .f = -1};
  f->data[f->len++] = (nyr_inst_t){.op = NYIR_BR_IF,
                                   .dst = -1,
                                   .a = scmp,
                                   .imm = exit_label,
                                   .b = -1,
                                   .c = -1,
                                   .d = -1,
                                   .e = -1,
                                   .f = -1};
  for (size_t i = header_at; i < f->len; ++i)
    f->data[i].effects = nyr_inst_effects(&f->data[i]);

  for (int k = 0; k < saved_count; ++k) {
    nyr_inst_t inst = saved_body[k];
    if (inst.dst >= 0 && inst.dst < remap_cap && remap[inst.dst] >= 0)
      inst.dst = remap[inst.dst];
    if (inst.a >= 0 && inst.a < remap_cap && remap[inst.a] >= 0)
      inst.a = remap[inst.a];
    if (inst.b >= 0 && inst.b < remap_cap && remap[inst.b] >= 0)
      inst.b = remap[inst.b];
    if (inst.c >= 0 && inst.c < remap_cap && remap[inst.c] >= 0)
      inst.c = remap[inst.c];
    if (inst.d >= 0 && inst.d < remap_cap && remap[inst.d] >= 0)
      inst.d = remap[inst.d];
    if (inst.e >= 0 && inst.e < remap_cap && remap[inst.e] >= 0)
      inst.e = remap[inst.e];
    if (inst.f >= 0 && inst.f < remap_cap && remap[inst.f] >= 0)
      inst.f = remap[inst.f];
    if (inst.extra_args) {
      /*
       * Saved variable-trip loop bodies currently exclude CALLs, but keep
       * this defensive path correct if that legality rule changes later.
       */
      for (size_t a = 0; a < inst.extra_args_len; ++a) {
        int v = inst.extra_args[a];
        if (v >= 0 && v < remap_cap && remap[v] >= 0)
          inst.extra_args[a] = remap[v];
      }
    }

    if (!nir_ensure_inst_space(f, 1)) {
      free(remap);
      return false;
    }
    inst.effects = nyr_inst_effects(&inst);
    f->data[f->len++] = inst;
  }

  /*
   * Emit scalar latch: constant one, label, ADD, BR.
   */
  int one_v = f->next_value++;
  if (!nir_ensure_inst_space(f, 4)) {
    free(remap);
    return false;
  }
  f->data[f->len++] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                   .dst = one_v,
                                   .a = -1,
                                   .b = -1,
                                   .c = -1,
                                   .d = -1,
                                   .e = -1,
                                   .f = -1,
                                   .imm = 1};
  f->data[f->len++] = (nyr_inst_t){.op = NYIR_LABEL,
                                   .dst = -1,
                                   .imm = scalar_latch_label,
                                   .a = -1,
                                   .b = -1,
                                   .c = -1,
                                   .d = -1,
                                   .e = -1,
                                   .f = -1};
  f->data[f->len++] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                   .dst = siv_next_v,
                                   .a = siv,
                                   .b = one_v,
                                   .c = -1,
                                   .d = -1,
                                   .e = -1,
                                   .f = -1};
  f->data[f->len++] = (nyr_inst_t){.op = NYIR_BR,
                                   .dst = -1,
                                   .imm = scalar_label,
                                   .a = -1,
                                   .b = -1,
                                   .c = -1,
                                   .d = -1,
                                   .e = -1,
                                   .f = -1};
  for (size_t i = f->len - 4; i < f->len; ++i)
    f->data[i].effects = nyr_inst_effects(&f->data[i]);

  nyr_inst_t *iv_phi = &f->data[header_at + 1];
  iv_phi->phi_incoming = malloc(2 * sizeof(*iv_phi->phi_incoming));
  if (!iv_phi->phi_incoming) {
    free(remap);
    return false;
  }
  iv_phi->phi_incoming_len = 2;
  iv_phi->phi_incoming[0].predecessor_label = dispatch_label;
  iv_phi->phi_incoming[0].value = vec_end_v;
  iv_phi->phi_incoming[1].predecessor_label = scalar_latch_label;
  iv_phi->phi_incoming[1].value = siv_next_v;

  if (old_reduction_phi >= 0) {
    int tail_next = remap[old_reduction_update];
    if (tail_next < 0 || acc_phi_at == SIZE_MAX) {
      free(remap);
      return false;
    }
    nyr_inst_t *acc_phi = &f->data[acc_phi_at];
    acc_phi->phi_incoming = malloc(2 * sizeof(*acc_phi->phi_incoming));
    if (!acc_phi->phi_incoming) {
      free(remap);
      return false;
    }
    acc_phi->phi_incoming_len = 2;
    acc_phi->phi_incoming[0].predecessor_label = dispatch_label;
    acc_phi->phi_incoming[0].value = vector_reduction_v;
    acc_phi->phi_incoming[1].predecessor_label = scalar_latch_label;
    acc_phi->phi_incoming[1].value = tail_next;
  }

  /*
   * Keep SSA definitions before the original exit block in linear NYIR order.
   * The verifier intentionally rejects a RET/use that appears textually before
   * its definition even when CFG dominance would make it valid.  The cleanup
   * was easiest to build at the end; move that complete instruction range to
   * immediately before the named exit once all owned PHI metadata is filled.
   */
  size_t tail_end = f->len;
  size_t exit_at = SIZE_MAX;
  for (size_t i = 0; i < header_at; ++i) {
    if (f->data[i].op == NYIR_LABEL && f->data[i].imm == exit_label) {
      exit_at = i;
      break;
    }
  }
  if (exit_at == SIZE_MAX || exit_at >= header_at) {
    free(remap);
    return false;
  }
  size_t tail_n = tail_end - header_at;
  nyr_inst_t *tail = malloc(tail_n * sizeof(*tail));
  if (!tail) {
    free(remap);
    return false;
  }
  memcpy(tail, &f->data[header_at], tail_n * sizeof(*tail));
  memmove(&f->data[exit_at + tail_n], &f->data[exit_at],
          (header_at - exit_at) * sizeof(*f->data));
  memcpy(&f->data[exit_at], tail, tail_n * sizeof(*tail));
  free(tail);

  free(remap);
  return true;
}

/*
 * Return 1 when one loop was transformed, 0 when no candidate exists, -1 OOM.
 *
 * A small target-independent cost model.  Costs are relative scalar issue
 * slots rather than target cycles: memory operations dominate, vector integer
 * operations cost one slot, and loop-control/setup are charged explicitly.
 * Requiring a positive saving prevents widening tiny bodies where the vector
 * setup and scalar cleanup are more expensive than the work removed.
 */
static uint64_t vector_trip_estimate(const nyr_func_t *f, const int *defs,
                                     int limit_v, int64_t init, int vf) {
  uint64_t fallback = (uint64_t)vf * 4u;
  if (!f || !defs || limit_v < 0 || limit_v >= f->next_value ||
      defs[limit_v] < 0 || (size_t)defs[limit_v] >= f->len)
    return fallback;
  const nyr_range_t *range = &f->data[(size_t)defs[limit_v]].range;
  bool have_min = range->has_min && range->min > init;
  bool have_max = range->has_max && range->max > init;
  uint64_t min_trip = 0, max_trip = 0;
  if (have_min) {
    ny_i128 d = (ny_i128)range->min - (ny_i128)init;
    min_trip = d > UINT64_MAX ? UINT64_MAX : (uint64_t)d;
  }
  if (have_max) {
    ny_i128 d = (ny_i128)range->max - (ny_i128)init;
    max_trip = d > UINT64_MAX ? UINT64_MAX : (uint64_t)d;
  } else if (range->has_max) {
    /*
     * The loop is known never to execute.
     */
    return 0;
  }
  if (have_min && have_max)
    return min_trip + (max_trip - min_trip) / 2u;
  if (have_min)
    return min_trip > fallback ? min_trip : fallback;
  if (have_max)
    return max_trip < fallback ? max_trip : fallback;
  return fallback;
}

static uint64_t vectorization_cost(size_t loads, size_t stores,
                                   size_t vector_ops, size_t indexed_loads, int vf,
                                   bool variable_trip, uint64_t iterations) {
  if (vf < NYIR_I64_VF_MIN || iterations < (uint64_t)vf)
    return UINT64_MAX;
  uint64_t body = (uint64_t)(loads + stores) * 2u + vector_ops;
  uint64_t setup = variable_trip ? 12u : 2u;
  uint64_t chunks = iterations / (uint64_t)vf;
  uint64_t tail = iterations % (uint64_t)vf;
  uint64_t chunk_cost = body + 2u;

  /*
   * Four independent addresses and loads plus lane packing cost materially
   * more than one contiguous vector load. Price these separately so merely
   * finding a bounded indexed stream is not treated as a speedup.
   */
  if (indexed_loads) {
    if (vf != 4 || indexed_loads > (UINT64_MAX - chunk_cost) / 14u)
      return UINT64_MAX;
    chunk_cost += indexed_loads * 14u;
  }

  /*
   * Wider vectors are not free: large packed expression trees increase
   * register pressure and can make a 128-bit pack preferable. This is still a
   * target-independent estimate; target calibration remains a separate task.
   */
  uint64_t pressure = loads + vector_ops;
  if (pressure > 8u)
    chunk_cost += (pressure - 8u + 3u) / 4u;
  if (vf >= 4 && pressure > 4u)
    chunk_cost += (pressure - 4u + 3u) / 4u;

  if (chunks > (UINT64_MAX - setup) / (chunk_cost ? chunk_cost : 1u))
    return UINT64_MAX;
  uint64_t cost = setup + chunks * chunk_cost;
  uint64_t scalar_iter_cost = body + 2u;
  if (tail && tail > (UINT64_MAX - cost) / scalar_iter_cost)
    return UINT64_MAX;
  return cost + tail * scalar_iter_cost;
}

static bool vectorization_profitable(size_t loads, size_t stores,
                                     size_t vector_ops, size_t indexed_loads,
                                     int vf,
                                     bool variable_trip, uint64_t trip) {
  if (vf < NYIR_I64_VF_MIN || (loads + stores == 0 && vector_ops < 3))
    return false;
  uint64_t body = (uint64_t)(loads + stores) * 2u + vector_ops;
  if (trip < (uint64_t)vf || body + 2u == 0)
    return false;
  if (trip > UINT64_MAX / (body + 2u))
    return true;
  uint64_t scalar_cost = trip * (body + 2u);
  return vectorization_cost(loads, stores, vector_ops, indexed_loads, vf,
                            variable_trip, trip) < scalar_cost;
}

/*
 * Keep every affine access so a later write is checked against all prior
 * reads, not just the first access seen for its allocation.
 */
typedef struct {
  affine_t access;
  bool dynamic_offset;
  bool written;
} root_access_t;

/*
 * The vector memory operations here have 64-bit lanes and use flat addresses.
 */
static const unsigned vector_unsupported_mem_flags =
    NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 | NYIR_INST_F_MEM_I32 |
    NYIR_INST_F_MEM_VOLATILE | NYIR_INST_F_MEM_SEG_FS | NYIR_INST_F_MEM_SEG_GS;

/*
 * Two SSA values denote the same runtime value when they are the same value,
 * equal constants, copies of equal values, or the same pure integer operation
 * over equal operands (add/mul commute). Lowering often rebuilds the same row
 * offset (`r * N * 8`) from separate constants for each access; comparing the
 * expressions keeps those accesses in one dependence stream.
 */
static bool values_structurally_equal(const nyr_func_t *f, const int *defs,
                                      int a, int b, unsigned depth) {
  if (a == b)
    return a >= 0;
  if (!f || !defs || depth > 8 || a < 0 || b < 0 || a >= f->next_value ||
      b >= f->next_value || defs[a] < 0 || defs[b] < 0)
    return false;
  const nyr_inst_t *x = &f->data[(size_t)defs[a]];
  const nyr_inst_t *y = &f->data[(size_t)defs[b]];
  if (x->op == NYIR_COPY)
    return values_structurally_equal(f, defs, x->a, b, depth + 1);
  if (y->op == NYIR_COPY)
    return values_structurally_equal(f, defs, a, y->a, depth + 1);
  if (x->op == NYIR_CONST_I64 && y->op == NYIR_CONST_I64)
    return x->imm == y->imm;
  if (x->op != y->op)
    return false;
  switch (x->op) {
  case NYIR_ADD_I64:
  case NYIR_MUL_I64:
    return (values_structurally_equal(f, defs, x->a, y->a, depth + 1) &&
            values_structurally_equal(f, defs, x->b, y->b, depth + 1)) ||
           (values_structurally_equal(f, defs, x->a, y->b, depth + 1) &&
            values_structurally_equal(f, defs, x->b, y->a, depth + 1));
  case NYIR_SUB_I64:
  case NYIR_SHL_I64:
  case NYIR_SAR_I64:
    return values_structurally_equal(f, defs, x->a, y->a, depth + 1) &&
           values_structurally_equal(f, defs, x->b, y->b, depth + 1);
  default:
    return false;
  }
}

/*
 * Two byte-based affine streams that were rejected for differing offsets can
 * still be proven disjoint. Only equal strides qualify: offsets are relative
 * to the induction value, whose start cancels out only then. Each iteration
 * touches at most 8 bytes per stream (byte_begin/byte_end span the whole loop
 * and are not an access width). Unknown trip or a dynamic offset stays
 * dependent: the test must be a proof, never a guess.
 */
static bool access_proves_independent(const affine_t *prior,
                                      const affine_t *access, int64_t trip) {
  if (trip <= 0 || !getenv("NYTRIX_DEPTEST"))
    return false;
  if (!prior->ok || !access->ok || prior->has_dynamic_key ||
      access->has_dynamic_key || prior->stride != access->stride)
    return false;
  nyr_depend_acc_t a = {prior->offset, prior->stride, 8, 1};
  nyr_depend_acc_t b = {access->offset, access->stride, 8, 1};
  return nyr_depend_pair_1d(&a, &b, trip) == NYR_DEPEND_INDEPENDENT;
}

static bool track_root_access(const nyr_func_t *f, const int *defs,
                              root_access_t *seen, size_t *seen_count,
                              size_t seen_cap, affine_t access,
                              bool dynamic_offset, bool is_store,
                              int64_t trip) {
  for (size_t r = 0; r < *seen_count; ++r) {
    affine_t prior_access = seen[r].access;
    int root = access.root;
    if (prior_access.root != root) {
      bool root_is_choice = root >= 0 && root < f->next_value &&
                            defs[root] >= 0 &&
                            (f->data[(size_t)defs[root]].op == NYIR_PHI ||
                             f->data[(size_t)defs[root]].op == NYIR_SELECT_I64);
      int prior = prior_access.root;
      bool prior_is_choice =
          prior >= 0 && prior < f->next_value && defs[prior] >= 0 &&
          (f->data[(size_t)defs[prior]].op == NYIR_PHI ||
           f->data[(size_t)defs[prior]].op == NYIR_SELECT_I64);
      if ((root_is_choice || prior_is_choice) &&
          !tbuf_swap_phi_pair(f, defs, root, prior, NULL) &&
          !tbuf_branch_phi_pair(f, defs, root, prior, NULL) &&
          !tbuf_select_pair(f, defs, root, prior, NULL))
        return false;
      continue;
    }
    if (!seen[r].written && !is_store)
      continue;
    if (prior_access.has_byte_range && access.has_byte_range &&
        (prior_access.byte_end <= access.byte_begin ||
         access.byte_end <= prior_access.byte_begin))
      continue;
    bool same_stream = prior_access.offset == access.offset &&
                       prior_access.stride == access.stride;
    if (seen[r].dynamic_offset || dynamic_offset)
      same_stream = same_stream && seen[r].dynamic_offset && dynamic_offset &&
                    prior_access.has_dynamic_key && access.has_dynamic_key &&
                    values_structurally_equal(f, defs, prior_access.dynamic_key,
                                              access.dynamic_key, 0) &&
                    access.stride == 8;
    if (!same_stream) {
      /*
       * a proven-disjoint stream is not a dependence, even though its
       * offset or stride differs from the one already recorded
       */
      if (access_proves_independent(&prior_access, &access, trip))
        continue;
      return false;
    }
  }
  if (*seen_count >= seen_cap)
    return false;
  seen[(*seen_count)++] = (root_access_t){
      .access = access, .dynamic_offset = dynamic_offset, .written = is_store};
  return true;
}

/*
 * Expose a wrapping-i64 reduction hidden in (acc + x) + y. Only move
 * an unshared inner add within the same block, with y already available.
 * IEEE floating-point additions deliberately keep their original order.
 */
static bool vectorize_reassociate_reduction(nyr_func_t *f, const int *defs,
                                            const nyr_cfg_t *cfg, int phi,
                                            size_t update) {
  nyr_inst_t *outer = &f->data[update];
  if (outer->op != NYIR_ADD_I64 || outer->scalar_class != NYIR_SCALAR_I64_RAW)
    return false;
  const int operands[] = {outer->a, outer->b};
  for (size_t side = 0; side < 2; ++side) {
    int value = operands[side];
    int other = operands[1 - side];
    if (value < 0 || value >= f->next_value || other < 0 ||
        other >= f->next_value || defs[value] < 0 || defs[other] < 0)
      continue;
    size_t inner_at = (size_t)defs[value];
    size_t other_at = (size_t)defs[other];
    nyr_inst_t *inner = &f->data[inner_at];
    if (inner_at >= update || other_at >= inner_at ||
        cfg->inst_block[inner_at] != cfg->inst_block[update] ||
        !nyr_cfg_dominates(cfg, cfg->inst_block[other_at],
                           cfg->inst_block[inner_at]) ||
        inner->op != NYIR_ADD_I64 || inner->scalar_class != NYIR_SCALAR_I64_RAW)
      continue;
    int left = nyr_vectorize_resolve_value(f, defs, inner->a);
    int right = nyr_vectorize_resolve_value(f, defs, inner->b);
    int term = left == phi ? inner->b : right == phi ? inner->a : -1;
    if (term < 0)
      continue;
    nyr_use_def_t uses = {0};
    if (!nyr_build_use_def(f, &uses))
      return false;
    bool unshared = (size_t)value < uses.value_count &&
                    uses.offsets[value + 1] - uses.offsets[value] == 1 &&
                    uses.users[uses.offsets[value]] == update;
    nyr_use_def_free(&uses);
    if (!unshared)
      continue;
    inner->a = term;
    inner->b = other;
    outer->a = phi;
    outer->b = value;
    inner->flags &= ~(NYIR_INST_F_NARROW32 | NYIR_INST_F_NO_OVERFLOW);
    outer->flags &= ~(NYIR_INST_F_NARROW32 | NYIR_INST_F_NO_OVERFLOW);
    nyr_clear_derived_facts(inner);
    nyr_clear_derived_facts(outer);
    return true;
  }
  return false;
}

/*
 * Strip COPYs from an address value and name its ADDR_SYMBOL, or NULL when the
 * address is anything else.
 */
static const char *vector_symbol_of_address(const nyr_func_t *f,
                                            const int *defs, int value) {
  for (unsigned depth = 0; value >= 0 && value < f->next_value && depth < 8;
       ++depth) {
    if (defs[value] < 0)
      return NULL;
    const nyr_inst_t *d = &f->data[(size_t)defs[value]];
    if (d->op == NYIR_ADDR_SYMBOL)
      return d->symbol;
    if (d->op != NYIR_COPY)
      return NULL;
    value = d->a;
  }
  return NULL;
}

/*
 * Find the last full-width store on every path into the entry load. A join
 * may have one dominating store or different stores of the same constant.
 * A backedge can reach the load block again, in which case the whole block
 * must be scanned as a predecessor, separately from the prefix before load.
 */
static bool vector_slot_entry_const(const nyr_func_t *f, const int *defs,
                                    const nyr_cfg_t *cfg, int load_pc,
                                    int64_t *out) {
  if (!f || !defs || !cfg || !out || load_pc < 0 || (size_t)load_pc >= f->len)
    return false;
  const nyr_inst_t *load = &f->data[(size_t)load_pc];
  if (load->op != NYIR_LOAD_I64 ||
      (load->flags & vector_unsupported_mem_flags) ||
      !cfg->reachable[cfg->inst_block[load_pc]])
    return false;
  const char *symbol = vector_symbol_of_address(f, defs, load->a);
  if (!symbol)
    return false;
  /*
   * Bound the amount of CFG work per candidate, without allocating scratch
   * space for the common same-block case. Entry zero is always a path root.
   */
  size_t blocks[64] = {cfg->inst_block[load_pc]};
  size_t count = 1;
  bool found = false;
  int64_t value = 0;
  for (size_t b = 0; b < count; ++b) {
    size_t block = blocks[b];
    size_t end = b == 0 ? (size_t)load_pc : cfg->block_end[block];
    bool has_store = false;
    for (size_t i = end; i > cfg->block_start[block]; --i) {
      const nyr_inst_t *in = &f->data[i - 1];
      unsigned effects = in->effects | nyr_inst_effects(in);
      if (effects & (NYIR_EFFECT_CALL | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT |
                     NYIR_EFFECT_VOLATILE))
        return false;
      if (!(effects & NYIR_EFFECT_WRITE_MEMORY))
        continue;
      if (in->op != NYIR_STORE_I64)
        return false;
      const char *dst = vector_symbol_of_address(f, defs, in->a);
      if (!dst)
        return false;
      if (strcmp(dst, symbol) != 0)
        continue;
      int64_t stored;
      if ((in->flags & vector_unsupported_mem_flags) ||
          !nyr_const_i64(f, defs, in->c, &stored) || (found && value != stored))
        return false;
      value = stored;
      found = has_store = true;
      break;
    }
    if (has_store)
      continue;
    if (block == 0)
      return false;
    for (size_t e = cfg->pred_offsets[block]; e < cfg->pred_offsets[block + 1];
         ++e) {
      size_t pred = cfg->pred_blocks[e];
      if (!cfg->reachable[pred])
        continue;
      size_t j = 1;
      while (j < count && blocks[j] != pred)
        ++j;
      if (j < count)
        continue;
      if (count == sizeof(blocks) / sizeof(*blocks))
        return false;
      blocks[count++] = pred;
    }
  }
  if (found)
    *out = value;
  return found;
}

/*
 * Longest chain of loop-defined instructions that is cloned into the vector
 * preheader to materialize one invariant broadcast operand.
 */
#define VEC_HOIST_CHAIN_MAX 16

static bool vec_hoist_pure_op(nyr_op_t op) {
  switch (op) {
  case NYIR_COPY:
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_MUL_I64:
  case NYIR_SHL_I64:
  case NYIR_AND_I64:
  case NYIR_OR_I64:
  case NYIR_XOR_I64:
    return true;
  default:
    return false;
  }
}

/*
 * Collect, in dependency order, the loop-defined instructions whose clones
 * reproduce value `v` in the preheader. Leaves must be defined outside the
 * loop (so they dominate the preheader) or be constants. Interior nodes are
 * wrapping integer arithmetic, which cannot trap and has no operand outside
 * the chain, or a load the analysis proved invariant, in bounds and
 * unaliased (`hoist_load`). Anything else fails and the value is not
 * broadcastable.
 */
static bool vec_hoist_chain_collect(const nyr_func_t *f, const int *defs,
                                    const nyr_cfg_t *cfg, const bool *in_loop,
                                    const bool *hoist_load, int v,
                                    size_t *order, size_t *count,
                                    unsigned depth) {
  if (v < 0 || v >= f->next_value || depth > VEC_HOIST_CHAIN_MAX)
    return false;
  if (!value_defined_in_loop(f, defs, cfg, in_loop, v))
    return true;
  if (defs[v] < 0 || (size_t)defs[v] >= f->len)
    return false;
  size_t at = (size_t)defs[v];
  for (size_t k = 0; k < *count; ++k)
    if (order[k] == at)
      return true;
  const nyr_inst_t *in = &f->data[at];
  if (in->op == NYIR_CONST_I64 || in->op == NYIR_CONST_F64) {
    /*
     * a literal has no operands
     */
  } else if (in->op == NYIR_LOAD_I64) {
    if (!hoist_load || !hoist_load[v] || in->c >= 0 ||
        !vec_hoist_chain_collect(f, defs, cfg, in_loop, hoist_load, in->a,
                                 order, count, depth + 1))
      return false;
  } else if (vec_hoist_pure_op(in->op)) {
    /*
     * Speculating the clone is only sound for an instruction the IR itself
     * summarizes as having no trap, memory, call or other side effect.
     */
    if (nyr_inst_effects(in) != 0 || in->c >= 0 || in->d >= 0 || in->e >= 0 ||
        in->f >= 0 ||
        !vec_hoist_chain_collect(f, defs, cfg, in_loop, hoist_load, in->a,
                                 order, count, depth + 1) ||
        (in->b >= 0 && !vec_hoist_chain_collect(f, defs, cfg, in_loop,
                                                hoist_load, in->b, order,
                                                count, depth + 1)))
      return false;
  } else {
    return false;
  }
  if (*count >= VEC_HOIST_CHAIN_MAX)
    return false;
  order[(*count)++] = at;
  return true;
}

/*
 * Check whether an invariant scalar operand can be materialized in the vector
 * preheader for splatting. External SSA values are already defined before the
 * preheader; in-loop literals (introduced by late passes like strength_reduce)
 * and invariant pure expressions or proven-safe invariant loads built only
 * from such values are cloned right before SET1. Other in-loop definitions are
 * rejected so SET1 never uses an out-of-dominance operand.
 */
static bool broadcast_operand_hoistable(const nyr_func_t *f, const int *defs,
                                        const nyr_cfg_t *cfg,
                                        const bool *in_loop,
                                        size_t scalar_value_count,
                                        const bool *hoist_load, int v) {
  if (v < 0 || (size_t)v >= scalar_value_count)
    return false;
  if (!value_defined_in_loop(f, defs, cfg, in_loop, v))
    return true;
  if (defs[v] < 0 || (size_t)defs[v] >= f->len)
    return false;
  size_t order[VEC_HOIST_CHAIN_MAX];
  size_t count = 0;
  return vec_hoist_chain_collect(f, defs, cfg, in_loop, hoist_load, v, order,
                                 &count, 0);
}

/*
 * Only integer operations that the existing four-lane vectorizer can widen
 * may produce a gather offset. In-loop leaves must ultimately depend on the
 * canonical IV; invariant operands are handled by the existing splat path.
 * Never accept a pointer expression as an arithmetic vector operand.
 */
static bool lv_indexed_offset_shape(const nyr_func_t *f, const int *defs,
                                    const nyr_cfg_t *cfg, const bool *in_loop,
                                    int v, int iv, size_t load_pc,
                                    unsigned depth, bool *has_iv) {
  if (v == iv) {
    *has_iv = true;
    return true;
  }
  if (v < 0 || v >= f->next_value || defs[v] < 0 || depth >= 32)
    return false;
  size_t pc = (size_t)defs[v];
  const nyr_inst_t *in = &f->data[pc];
  if (in->scalar_class != NYIR_SCALAR_UNKNOWN &&
      in->scalar_class != NYIR_SCALAR_I64_RAW)
    return false;
  if (in->op == NYIR_CONST_I64)
    return true;
  if (!value_defined_in_loop(f, defs, cfg, in_loop, v))
    return true;
  if (pc >= load_pc ||
      !nyr_cfg_dominates(cfg, cfg->inst_block[pc],
                         cfg->inst_block[load_pc]))
    return false;
  nyr_effect_t effects = (nyr_effect_t)(in->effects | nyr_inst_effects(in));
  if (effects & (NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
                 NYIR_EFFECT_READ_LOCAL | NYIR_EFFECT_WRITE_LOCAL |
                 NYIR_EFFECT_CALL | NYIR_EFFECT_VOLATILE |
                 NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT |
                 NYIR_EFFECT_MAY_TRAP))
    return false;
  if (in->op == NYIR_COPY)
    return lv_indexed_offset_shape(f, defs, cfg, in_loop, in->a, iv,
                                   load_pc, depth + 1, has_iv);
  if (!op_is_vec_i64_bin(in->op) && in->op != NYIR_SHL_I64 &&
      in->op != NYIR_SAR_I64)
    return false;
  if (in->op == NYIR_SHL_I64 || in->op == NYIR_SAR_I64) {
    int64_t shift = -1;
    if (!nyr_const_i64(f, defs, in->b, &shift) || shift < 0 || shift > 63)
      return false;
  }
  return lv_indexed_offset_shape(f, defs, cfg, in_loop, in->a, iv,
                                 load_pc, depth + 1, has_iv) &&
         lv_indexed_offset_shape(f, defs, cfg, in_loop, in->b, iv,
                                 load_pc, depth + 1, has_iv);
}

/*
 * Bound the *byte* offset in signed i64, not just its element index. A
 * nonnegative constant mask bounds its result regardless of wrapping in the
 * producer: this proves `(arbitrary_i64 & mask) << 3` without assuming that
 * the earlier multiplication did not overflow. Other operations require a
 * mathematical interval with no signed wrap.
 */
static bool lv_indexed_offset_range(const nyr_func_t *f, const int *defs,
                                    int v, int iv, int64_t init, int64_t trip,
                                    unsigned depth, int64_t *min_out,
                                    int64_t *max_out) {
  if (v == iv) {
    ny_i128 last = (ny_i128)init + trip - 1;
    if (trip <= 0 || last > INT64_MAX)
      return false;
    *min_out = init;
    *max_out = (int64_t)last;
    return true;
  }
  if (v < 0 || v >= f->next_value || defs[v] < 0 || depth >= 32)
    return false;
  const nyr_inst_t *in = &f->data[(size_t)defs[v]];
  if (in->op == NYIR_CONST_I64) {
    *min_out = *max_out = in->imm;
    return true;
  }
  if (in->op == NYIR_COPY)
    return lv_indexed_offset_range(f, defs, in->a, iv, init, trip,
                                   depth + 1, min_out, max_out);
  if (in->op == NYIR_AND_I64) {
    int64_t mask = -1;
    if ((nyr_const_i64(f, defs, in->a, &mask) ||
         nyr_const_i64(f, defs, in->b, &mask)) &&
        mask >= 0) {
      *min_out = 0;
      *max_out = mask;
      return true;
    }
  }
  /*
   * Do not trust a stale range fact on an unknown arithmetic operation.
   * Compose only intervals established recursively from IVs and constants.
   */
  int64_t amin = 0, amax = 0, bmin = 0, bmax = 0;
  if (!lv_indexed_offset_range(f, defs, in->a, iv, init, trip, depth + 1,
                               &amin, &amax) ||
      !lv_indexed_offset_range(f, defs, in->b, iv, init, trip, depth + 1,
                               &bmin, &bmax))
    return false;
  ny_i128 low = 0, high = 0;
  if (in->op == NYIR_ADD_I64) {
    low = (ny_i128)amin + bmin;
    high = (ny_i128)amax + bmax;
  } else if (in->op == NYIR_SUB_I64) {
    low = (ny_i128)amin - bmax;
    high = (ny_i128)amax - bmin;
  } else if (in->op == NYIR_MUL_I64) {
    ny_i128 products[4] = {(ny_i128)amin * bmin, (ny_i128)amin * bmax,
                            (ny_i128)amax * bmin, (ny_i128)amax * bmax};
    low = high = products[0];
    for (size_t k = 1; k < 4; ++k) {
      if (products[k] < low)
        low = products[k];
      if (products[k] > high)
        high = products[k];
    }
  } else if (in->op == NYIR_SHL_I64 && bmin == bmax && bmin >= 0 &&
             bmin <= 62 && amin >= 0) {
    low = (ny_i128)amin << (unsigned)bmin;
    high = (ny_i128)amax << (unsigned)bmin;
  } else if (in->op == NYIR_SAR_I64 && bmin == bmax && bmin >= 0 &&
             bmin <= 63 && amin >= 0) {
    low = (uint64_t)amin >> (unsigned)bmin;
    high = (uint64_t)amax >> (unsigned)bmin;
  } else {
    return false;
  }
  if (low < INT64_MIN || high > INT64_MAX)
    return false;
  *min_out = (int64_t)low;
  *max_out = (int64_t)high;
  return true;
}

/*
 * A known allocator is private only while its pointer has not been published.
 * Follow copies and pointer additions, admitting their results solely as
 * memory addresses. Reject calls, returns, local spills, stores of the
 * pointer as data and any other consumer that could expose an alias.
 */
static bool lv_indexed_base_unescaped(const nyr_func_t *f,
                                      const nyr_use_def_t *uses, int v,
                                      bool *visited, unsigned depth) {
  if (v < 0 || (size_t)v >= uses->value_count || depth >= 64)
    return false;
  if (visited[v])
    return true;
  visited[v] = true;
  for (size_t u = uses->offsets[v]; u < uses->offsets[v + 1]; ++u) {
    size_t pc = uses->users[u];
    if (pc >= f->len)
      return false;
    const nyr_inst_t *in = &f->data[pc];
    if (in->op == NYIR_COPY && in->a == v && in->dst >= 0) {
      if (!lv_indexed_base_unescaped(f, uses, in->dst, visited, depth + 1))
        return false;
    } else if (in->op == NYIR_ADD_I64 &&
               (in->a == v || in->b == v) && in->dst >= 0) {
      if (!lv_indexed_base_unescaped(f, uses, in->dst, visited, depth + 1))
        return false;
    } else if (((in->op == NYIR_LOAD_I64 ||
                 in->op == NYIR_STORE_I64 ||
                 in->op == NYIR_VEC4_LOAD_I64 ||
                 in->op == NYIR_VEC8_LOAD_I64 ||
                 in->op == NYIR_VEC4_STORE_I64 ||
                 in->op == NYIR_VEC8_STORE_I64 ||
                 in->op == NYIR_BOUNDS_CHECK) &&
                in->a == v && in->b != v && in->c != v && in->d != v &&
                in->e != v && in->f != v)) {
      continue;
    } else {
      return false;
    }
  }
  return true;
}

/*
 * Why the last indexed-read attempt failed. The prover has eight independent
 * preconditions and a bare `false` cannot say which one a fixture misses, so
 * debug builds name it. Costs nothing when the env switch is unset.
 */
static _Thread_local const char *lv_idx_why;

static bool lv_prove_indexed_read(const nyr_func_t *f, const int *defs,
                                  const nyr_cfg_t *cfg, const bool *in_loop,
                                  const nyr_use_def_t *uses, size_t load_pc,
                                  size_t header, size_t latch, int iv,
                                  int64_t init, int64_t trip,
                                  lv_indexed_read_t *out) {
#define LV_IDX_FAIL(msg)                                                       \
  do {                                                                         \
    lv_idx_why = (msg);                                                        \
    return false;                                                              \
  } while (0)
  lv_idx_why = "ok";
  const nyr_inst_t *load = &f->data[load_pc];
  if (load->op != NYIR_LOAD_I64)
    LV_IDX_FAIL("not an i64 load");
  if (load->a < 0 || load->dst < 0)
    LV_IDX_FAIL("load has no address or destination");
  if (load->scalar_class != NYIR_SCALAR_I64_RAW)
    LV_IDX_FAIL("load is not a raw i64 lane");
  if (load->flags)
    LV_IDX_FAIL("load carries flags");
  if (!nyr_cfg_dominates(cfg, cfg->inst_block[load_pc], latch))
    LV_IDX_FAIL("load does not dominate the latch");
  lv_indexed_read_t candidate = {.load_pc = load_pc};
  int address = load->a;
  size_t next_use = load_pc;
  for (;;) {
    if (candidate.address_len >= 64)
      LV_IDX_FAIL("address chain too deep");
    if (address < 0 || address >= f->next_value || defs[address] < 0)
      LV_IDX_FAIL("address value has no definition");
    if (uses->offsets[address + 1] != uses->offsets[address] + 1 ||
        uses->users[uses->offsets[address]] != next_use)
      LV_IDX_FAIL("address value is shared or reused");
    size_t pc = (size_t)defs[address];
    const nyr_inst_t *in = &f->data[pc];
    if (pc >= next_use || !in_loop[cfg->inst_block[pc]])
      LV_IDX_FAIL("address is computed outside the loop");
    candidate.address_chain[candidate.address_len++] = pc;
    if (in->op == NYIR_ADD_I64) {
      candidate.address_pc = pc;
      break;
    }
    if (in->op != NYIR_COPY)
      LV_IDX_FAIL("address chain has a non-add, non-copy node");
    next_use = pc;
    address = in->a;
  }
  const nyr_inst_t *add = &f->data[candidate.address_pc];
  int bases[2] = {add->a, add->b};
  int offsets[2] = {add->b, add->a};
  for (size_t k = 0; k < 2; ++k) {
    int root = nyr_vectorize_resolve_value(f, defs, bases[k]);
    int64_t bytes = 0, min = 0, max = 0;
    bool has_iv = false;
    if (root < 0 || root >= f->next_value || defs[root] < 0) {
      lv_idx_why = "addend is not a value";
      continue;
    }
    const nyr_inst_t *origin = &f->data[(size_t)defs[root]];
    bool direct_private = origin->op == NYIR_ALLOCA ||
                          (origin->op == NYIR_CALL && origin->symbol &&
                           (strcmp(origin->symbol, "rt_tbuf_new_typed_raw") == 0 ||
                            strcmp(origin->symbol, "rt_tbuf_new_raw") == 0));
    if (!direct_private) {
      lv_idx_why = "base is not a direct private allocation";
      continue;
    }
    if (value_defined_in_loop(f, defs, cfg, in_loop, root)) {
      lv_idx_why = "base is defined in the loop";
      continue;
    }
    if (!nyr_cfg_dominates(cfg, cfg->inst_block[(size_t)defs[root]], header)) {
      lv_idx_why = "base does not dominate the header";
      continue;
    }
    if (!root_is_private_memory(f, defs, root)) {
      lv_idx_why = "base is not private memory";
      continue;
    }
    if (!known_alloc_bytes(f, defs, root, &bytes) || bytes < 8) {
      lv_idx_why = "allocation extent unknown";
      continue;
    }
    if (!lv_indexed_offset_shape(f, defs, cfg, in_loop, offsets[k], iv,
                                 load_pc, 0, &has_iv)) {
      lv_idx_why = "offset is not a pure arithmetic DAG";
      continue;
    }
    if (!has_iv) {
      lv_idx_why = "offset does not depend on the induction";
      continue;
    }
    if (!lv_indexed_offset_range(f, defs, offsets[k], iv, init, trip, 0,
                                 &min, &max)) {
      lv_idx_why = "offset range is unprovable";
      continue;
    }
    if (min < 0 || (ny_i128)max + 8 > bytes) {
      lv_idx_why = "offset range exceeds the allocation";
      continue;
    }
    bool *visited = calloc(uses->value_count, sizeof(*visited));
    if (!visited)
      return false;
    bool unescaped = lv_indexed_base_unescaped(f, uses, root, visited, 0);
    free(visited);
    if (!unescaped) {
      lv_idx_why = "base escapes its allocation";
      continue;
    }
    candidate.valid = true;
    candidate.base = bases[k];
    candidate.offset = offsets[k];
          *out = candidate;
    return true;
  }
  if (!lv_idx_why)
    lv_idx_why = "no addend resolved to a private bounded stream";
  return false;
#undef LV_IDX_FAIL
}

/*
 * Decide whether the scalar load at `load_pc` returns the same value in every
 * iteration and may be read once in the vector preheader.  All of these hold:
 *   - the loop has no store, call, volatile or allocation effect (the caller
 *     passes `read_only_loop`), so no write inside the loop can reach it;
 *   - its address is an invariant expression whose loop-defined parts can be
 *     cloned into the preheader (`vec_hoist_chain_collect`);
 *   - the load executes on every iteration, i.e. its block dominates the
 *     latch, so any guard the bounds proof relies on is not loop-conditional;
 *   - the address is inside a known private allocation for the whole iteration
 *     window, so reading it before the loop (which may run zero times) cannot
 *     trap.
 * A loop with stores is left scalar rather than guessed at.
 */
static bool vec_invariant_load_hoistable(
    const nyr_func_t *f, const int *defs, const nyr_cfg_t *cfg,
    const bool *in_loop, const bool *hoist_load, size_t load_pc, int iv,
    int64_t init, bool variable_trip, int64_t fixed_trip, int64_t window_init,
    int64_t window_trip, int64_t latch_label, const char **why) {
  const nyr_inst_t *in = &f->data[load_pc];
  size_t latch_block = 0;
  if (in->op != NYIR_LOAD_I64 || in->dst < 0 || in->a < 0 ||
      !nyr_cfg_block_for_label(cfg, latch_label, &latch_block) ||
      !nyr_cfg_dominates(cfg, cfg->inst_block[load_pc], latch_block)) {
    if (why)
      *why = "invariant load is not executed on every iteration";
    return false;
  }
  size_t order[VEC_HOIST_CHAIN_MAX];
  size_t count = 0;
  if (!vec_hoist_chain_collect(f, defs, cfg, in_loop, hoist_load, in->a, order,
                               &count, 0)) {
    if (why)
      *why = "invariant load address cannot be rebuilt in the preheader";
    return false;
  }
  return vector_invariant_memory_in_bounds(f, defs, cfg, in_loop, in->a, iv,
                                           init, variable_trip, fixed_trip,
                                           window_init, window_trip, load_pc,
                                           why);
}

/*
 * Any op that only exists after a widening.
 */
static bool lv_op_is_vector(nyr_op_t op) {
  switch (op) {
  case NYIR_VEC4_LOAD_F64:
  case NYIR_VEC4_STORE_F64:
  case NYIR_VEC4_ADD_F64:
  case NYIR_VEC4_SUB_F64:
  case NYIR_VEC4_MUL_F64:
  case NYIR_VEC4_DIV_F64:
  case NYIR_VEC4_FMA_F64:
  case NYIR_VEC4_SET1_F64:
  case NYIR_VEC4_SHUFFLE_F64:
  case NYIR_VEC4_REDUCE_ADD_F64:
  case NYIR_VEC8_LOAD_F32:
  case NYIR_VEC8_STORE_F32:
  case NYIR_VEC8_ADD_F32:
  case NYIR_VEC8_SUB_F32:
  case NYIR_VEC8_MUL_F32:
  case NYIR_VEC8_DIV_F32:
  case NYIR_VEC8_FMA_F32:
  case NYIR_VEC8_SET1_F32:
  case NYIR_VEC8_SHUFFLE_F32:
  case NYIR_VEC4_LOAD_I64:
  case NYIR_VEC4_STORE_I64:
  case NYIR_VEC4_ADD_I64:
  case NYIR_VEC4_SUB_I64:
  case NYIR_VEC4_AND_I64:
  case NYIR_VEC4_OR_I64:
  case NYIR_VEC4_XOR_I64:
  case NYIR_VEC4_SHL_I64:
  case NYIR_VEC4_SAR_I64:
  case NYIR_VEC4_REDUCE_ADD_I64:
  case NYIR_VEC4_SET1_I64:
  case NYIR_VEC4_I64_TO_F64:
  case NYIR_VEC8_LOAD_I64:
  case NYIR_VEC8_STORE_I64:
  case NYIR_VEC8_ADD_I64:
  case NYIR_VEC8_SUB_I64:
  case NYIR_VEC8_AND_I64:
  case NYIR_VEC8_OR_I64:
  case NYIR_VEC8_XOR_I64:
  case NYIR_VEC8_MUL_I64:
  case NYIR_VEC8_REDUCE_ADD_I64:
  case NYIR_VEC8_SET1_I64:
  case NYIR_VEC8_SAR_I64:
  case NYIR_VEC8_SHR_I64:
  case NYIR_VEC8_SHL_I64:
  case NYIR_VEC8_CMP_I64:
  case NYIR_VEC8_SELECT_I64:
  case NYIR_VEC8_DIV_CONST_I64:
  case NYIR_VEC8_GATHER_I64:
    return true;
  default:
    return false;
  }
}

/*
 * True when any block of the natural loop already holds a vector op.
 */
static bool lv_loop_has_vector_op(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                  const bool *in_loop) {
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!in_loop[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i)
      if (lv_op_is_vector(f->data[i].op))
        return true;
  }
  return false;
}

static int vectorize_once(nyr_func_t *f, bool supports_vec8_i64_broadcast) {
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg))
    return -1;
  int *defs = nyr_build_defs(f);
  if (!defs) {
    nyr_cfg_free(&cfg);
    return -1;
  }

  /*
   * Widening appends blocks, so `f->len` grows while this loop runs and a late
   * `back` reaches a loop this same call already created. Such a loop cannot be
   * widened again (its induction now steps by the lane count), so scanning it
   * only re-rejects this pass's own output: it inflated the [vrej]/[vphi] trace
   * with headers that hold vec8 PHIs, which made a widened loop look like a
   * source loop with no induction PHI. Bound the scan at the entry length.
   */
  size_t scan_len = f->len;
  for (size_t back = 0; back < scan_len; ++back) {
    nyr_inst_t *br = &f->data[back];
    if (br->op != NYIR_BR || br->imm < 0)
      continue;
    size_t latch = cfg.inst_block[back];
    size_t header = SIZE_MAX;
    size_t head_idx = SIZE_MAX;
    for (size_t b = 0; b < cfg.block_count; ++b) {
      if (cfg.block_label[b] == br->imm) {
        header = b;
        head_idx = cfg.block_start[b];
        break;
      }
    }
    if (header == SIZE_MAX || head_idx >= back ||
        !nyr_cfg_is_backedge(&cfg, latch, header))
      continue;
    bool *in_loop = calloc(cfg.block_count, sizeof(*in_loop));
    if (!in_loop) {
      free(defs);
      nyr_cfg_free(&cfg);
      return -1;
    }
    if (!nyr_cfg_natural_loop_blocks(&cfg, latch, header, in_loop,
                                     cfg.block_count)) {
      free(in_loop);
      free(defs);
      nyr_cfg_free(&cfg);
      return -1;
    }
    /*
     * A loop that already contains vector ops was widened by an earlier
     * invocation of this pass on the same function (a function can be optimized
     * twice per run, and the later invocation starts at round 0 again). It
     * cannot be widened a second time, so counting or tracing it reports this
     * pass's own output as a missed opportunity: the header's PHIs then step by
     * the lane count, the induction test fails, and the trace reads as "no
     * canonical +1 induction PHI" on a loop that was in fact widened. Counts
     * stay per source loop; `vectorized` still accumulates across rounds.
     */
    if (lv_loop_has_vector_op(f, &cfg, in_loop)) {
      free(in_loop);
      continue;
    }
    int64_t latch_label = cfg.block_label[latch];

    int iv = -1, init_v = -1, update_v = -1;
    size_t phi_idx = SIZE_MAX;
    for (size_t i = cfg.block_start[header]; i < cfg.block_end[header]; ++i) {
      const nyr_inst_t *phi = &f->data[i];
      if (phi->op != NYIR_PHI || phi->dst < 0 || phi->phi_incoming_len != 2)
        continue;
      int back_in = -1, pre_in = -1;
      for (size_t k = 0; k < 2; ++k) {
        if (phi->phi_incoming[k].predecessor_label == latch_label)
          back_in = phi->phi_incoming[k].value;
        else
          pre_in = phi->phi_incoming[k].value;
      }
      if (back_in < 0 || pre_in < 0 || defs[back_in] < 0)
        continue;
      const nyr_inst_t *update = &f->data[(size_t)defs[back_in]];
      int step_v = -1;
      if (update->op == NYIR_ADD_I64) {
        int update_a = nyr_vectorize_resolve_value(f, defs, update->a);
        int update_b = nyr_vectorize_resolve_value(f, defs, update->b);
        if (update_a == phi->dst)
          step_v = update->b;
        else if (update_b == phi->dst)
          step_v = update->a;
      }
      int64_t step_value = 0;
      if (step_v < 0 || !nyr_const_i64(f, defs, step_v, &step_value) ||
          step_value != 1) {
        if (nyr_vector_reject_debug())
          fprintf(stderr,
                  "[vphi] pc=%zu dst=v%d back=v%d pre=v%d upd=%s step_v=%d "
                  "step=%lld latch=%lld\n",
                  i, phi->dst, back_in, pre_in, nyr_op_name(update->op), step_v,
                  (long long)step_value, (long long)latch_label);
        continue;
      }
      iv = phi->dst;
      init_v = pre_in;
      update_v = back_in;
      phi_idx = i;
      break;
    }
    if (iv < 0 || update_v < 0 || defs[update_v] < 0) {
      nyr_vector_trace(f, head_idx, "reject", "no canonical +1 induction PHI",
                       0);
      free(in_loop);
      continue;
    }
    size_t update_idx = (size_t)defs[update_v];
    if (update_idx <= phi_idx || update_idx >= back ||
        !in_loop[cfg.inst_block[update_idx]]) {
      free(in_loop);
      continue;
    }
    nyr_inst_t *update = &f->data[update_idx];
    if (update->op != NYIR_ADD_I64 || update->dst != update_v) {
      free(in_loop);
      continue;
    }
    int update_a = nyr_vectorize_resolve_value(f, defs, update->a);
    int update_b = nyr_vectorize_resolve_value(f, defs, update->b);
    bool iv_update_has_iv_on_left = update_a == iv;
    int step_v = update_a == iv ? update->b : update_b == iv ? update->a : -1;
    int64_t step = 0, init = 0;
    if (step_v < 0 || !nyr_const_i64(f, defs, step_v, &step) || step != 1) {
      free(in_loop);
      continue;
    }
    /*
     * A loop whose first index is a runtime value (for example `c = k + 1`)
     * is handled as a variable-trip loop. The numeric `init` is then only a
     * placeholder: INT64_MIN makes every proof that needs a known
     * non-negative start (bounds-check elision) fail closed, and only
     * inflates the profitability estimate. Emission uses the SSA start
     * value, and the runtime peel computes the trip count from it.
     */
    bool init_unknown = !nyr_const_i64(f, defs, init_v, &init);
    if (init_unknown) {
      if (init_v < 0 || init_v >= f->next_value) {
        free(in_loop);
        continue;
      }
      /*
       * A memory-carried IV still has a known entry value when its slot is
       * stored a constant in the loop's entry block, which is the shape
       * `i = 0` immediately above the loop lowers to.
       */
      int64_t entry = 0;
      if (defs[init_v] >= 0 &&
          vector_slot_entry_const(f, defs, &cfg, defs[init_v], &entry)) {
        init = entry;
        init_unknown = false;
      } else {
        init = INT64_MIN;
      }
    }

    /*
     * Only transform the canonical header-controlled form.  Merely finding an
     * unrelated iv < constant comparison somewhere in the lexical loop range
     * is not enough to justify changing the recurrence step.
     */
    if (cfg.block_end[header] <= cfg.block_start[header]) {
      free(in_loop);
      continue;
    }
    /*
     * Find the conditional branch in the header block.  The header may have
     * multiple terminators (e.g., br.if followed by br for loop exit).
     * Scan backwards from the end of the header block to find the br.if.
     */
    size_t control_idx = SIZE_MAX;
    const nyr_inst_t *control = NULL;
    for (size_t i = cfg.block_end[header]; i > cfg.block_start[header]; --i) {
      size_t idx = i - 1;
      const nyr_inst_t *inst = &f->data[idx];
      if (inst->op == NYIR_BR_IF) {
        control_idx = idx;
        control = inst;
        break;
      }
    }
    if (!control || control->op != NYIR_BR_IF || control->a < 0 ||
        control->a >= f->next_value || defs[control->a] < 0) {
      nyr_vector_trace(f, head_idx, "reject",
                       "header has no usable conditional branch", 0);
      free(in_loop);
      continue;
    }
    size_t cmp_idx = (size_t)defs[control->a];
    const nyr_inst_t *cmp = &f->data[cmp_idx];
    /*
     * Frontends and earlier lowering can materialize a boolean comparison as
     * `NE(comparison, 0)`.  A true branch on that form has exactly the same
     * direction as the inner comparison.  Unwrap only this explicit NE-zero
     * shape; EQ-zero reverses the branch condition and is not equivalent.
     */
    if (cmp->op == NYIR_CMP_I64 && cmp->cmp == NYIR_CMP_NE) {
      int64_t zero = 1;
      int inner = nyr_vectorize_resolve_value(f, defs, cmp->a);
      int other = nyr_vectorize_resolve_value(f, defs, cmp->b);
      if (inner >= 0 && other >= 0 && nyr_const_i64(f, defs, other, &zero) &&
          zero == 0 && defs[inner] >= 0) {
        size_t inner_idx = (size_t)defs[inner];
        const nyr_inst_t *inner_cmp = &f->data[inner_idx];
        if (inner_cmp->op == NYIR_CMP_I64 && inner_cmp->cmp == NYIR_CMP_LT) {
          cmp_idx = inner_idx;
          cmp = inner_cmp;
        }
      }
    }
    bool is_var_trip = false;
    int64_t limit = 0;
    int limit_v = -1;
    if (cmp_idx < cfg.block_start[header] || cmp_idx >= control_idx ||
        cmp->op != NYIR_CMP_I64 || cmp->cmp != NYIR_CMP_LT) {
      nyr_vector_trace(f, control_idx, "reject",
                       "loop guard is not canonical i64 < bound", 0);
      free(in_loop);
      continue;
    }
    int cmp_a_root = nyr_vectorize_resolve_value(f, defs, cmp->a);
    if (cmp_a_root != iv) {
      free(in_loop);
      continue;
    }
    limit_v = cmp->b;
    if (nyr_const_i64(f, defs, cmp->b, &limit) && !init_unknown) {
      if (limit <= init) {
        free(in_loop);
        continue;
      }
    } else {
      /*
       * Variable bound: use VF=4 (256-bit).  Safe for any runtime count.
       */
      is_var_trip = true;
    }
    size_t body_target = SIZE_MAX;
    if (!nyr_cfg_block_for_label(&cfg, control->imm, &body_target) ||
        body_target == header || !in_loop[body_target]) {
      free(in_loop);
      continue;
    }
    f->vectorize_attempted_loops++;
    /*
     * Largest iteration window a variable-trip loop can cover: from the
     * smallest possible start to the largest possible limit, from range
     * facts. Zero means unknown, and then no windowed proof is attempted.
     */
    int64_t window_init = 0, window_trip = 0;
    if (is_var_trip) {
      bool have_lo = false, have_hi = false;
      int64_t w_lo = 0, w_hi = 0;
      if (!init_unknown) {
        w_lo = init;
        have_lo = true;
      } else if (init_v >= 0 && init_v < f->next_value && defs[init_v] >= 0) {
        nyr_range_t range = f->data[(size_t)defs[init_v]].range;
        /*
         * The entering value can be affine in an enclosing induction.
         * Reuse the address proof's guard analysis at the body edge.
         */
        if (range.has_min || (value_range_under_guards(
                                  f, defs, &cfg, cfg.block_start[body_target],
                                  init_v, -1, 0, 0, 0, &range) &&
                              range.has_min)) {
          w_lo = range.min;
          have_lo = true;
        }
      }
      int64_t const_limit = 0;
      if (nyr_const_i64(f, defs, limit_v, &const_limit)) {
        w_hi = const_limit;
        have_hi = true;
      } else if (limit_v >= 0 && limit_v < f->next_value &&
                 defs[limit_v] >= 0) {
        nyr_range_t range = f->data[(size_t)defs[limit_v]].range;
        if (range.has_max || (value_range_under_guards(
                                  f, defs, &cfg, cfg.block_start[body_target],
                                  limit_v, -1, 0, 0, 0, &range) &&
                              range.has_max)) {
          w_hi = range.max;
          have_hi = true;
        }
      }
      if (have_lo && have_hi && w_hi > w_lo &&
          (ny_i128)w_hi - (ny_i128)w_lo <= (ny_i128)INT64_MAX) {
        window_init = w_lo;
        window_trip = w_hi - w_lo;
      }
    }
    int vf = 0;
    int64_t fixed_trip = 0;
    uint64_t estimated_trip = 0;
    bool is_f64 = false;
    bool converts_lanes = false;
    bool has_integer_memory = false;
    bool is_i64 = false;
    /*
     * i64 multiply only exists in the four-lane VEC8 form, so a loop body
     * that uses it must not be narrowed to the two-lane VEC4 width later.
     */
    bool has_i64_mul = false;
    nyr_op_t vload_op = NYIR_NOP, vstore_op = NYIR_NOP;
    if (is_var_trip) {
      /*
       * Start with VF=4 for variable bounds, then compare VF=2 after the
       * body cost is known. When the trip is smaller than the selected VF,
       * the vector body is skipped and the scalar tail remains correct.
       * Bounds checks remain scalar-only in this mode until a runtime
       * capacity guard is available.
       */
      vf = 4;
      vload_op = NYIR_VEC8_LOAD_I64;
      vstore_op = NYIR_VEC8_STORE_I64;
    } else {
      uint64_t trip = (uint64_t)limit - (uint64_t)init;
      if (trip > (uint64_t)INT64_MAX) {
        free(in_loop);
        continue;
      }
      fixed_trip = (int64_t)trip;
      if (trip >= 8) {
        vf = 4;
        vload_op = NYIR_VEC8_LOAD_I64;
        vstore_op = NYIR_VEC8_STORE_I64;
      } else if (trip >= 4) {
        vf = 2;
        vload_op = NYIR_VEC4_LOAD_I64;
        vstore_op = NYIR_VEC4_STORE_I64;
      }
    }
    if (vf != 0)
      estimated_trip = is_var_trip
                           ? vector_trip_estimate(f, defs, limit_v, init, vf)
                           : (uint64_t)fixed_trip;
    if (vf == 0 || estimated_trip < (uint64_t)vf) {
      f->vectorize_rejected_loops++;
      nyr_vector_trace(
          f, cmp_idx, "reject",
          vf == 0 ? "trip count has no supported profitable vector width"
                  : "range facts prove fewer than one vector chunk",
          vf);
      free(in_loop);
      continue;
    }
    /*
     * Address IVs introduced by earlier loop passes are legal when they are
     * affine recurrences.  They must advance by VF×step in the vector body.
     * A single scalar reduction PHI is widened by reducing each vector chunk
     * back into the scalar accumulator.
     */
    bool extra_phi = false;
    vec_extra_phi_t extra_phis[VEC_MAX_EXTRA_PHIS];
    memset(extra_phis, 0, sizeof(extra_phis));
    size_t extra_phi_count = 0;
    size_t vec_arith_count = 0;
    int reduction_phi_dst = -1;
    int reduction_phi_init = -1;
    int64_t reduction_preheader_label = -1;
    size_t reduction_update_idx = SIZE_MAX;
    int reduction_update_value = -1;
    int reduction_term = -1;
    int reduction_kind = VEC_RED_NONE;
    size_t reduction_cmp_idx = SIZE_MAX;
    int reduction_cmp_dst = -1;
    bool reduction_f64 = false;
    for (size_t i = cfg.block_start[header]; i < cfg.block_end[header]; ++i) {
      if (f->data[i].op != NYIR_PHI || f->data[i].dst == iv)
        continue;
      nyr_inst_t *phi = &f->data[i];
      int back_in = -1;
      int pre_in = -1;
      int64_t pre_lbl = -1;
      for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
        if (phi->phi_incoming[k].predecessor_label == latch_label)
          back_in = phi->phi_incoming[k].value;
        else {
          pre_in = phi->phi_incoming[k].value;
          pre_lbl = phi->phi_incoming[k].predecessor_label;
        }
      }
      if (back_in < 0 || defs[back_in] < 0 || phi->phi_incoming_len != 2) {
        extra_phi = true;
        break;
      }
      /*
       * Reassociating a variable-trip reduction keeps its scalar
       * accumulator live across the loop backedge alongside vector values.
       * Defer that shape until the vector accumulator can span this CFG.
       */
      if (!is_var_trip && vectorize_reassociate_reduction(
                              f, defs, &cfg, phi->dst, (size_t)defs[back_in])) {
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return 1;
      }
      const nyr_inst_t *back_def = &f->data[(size_t)defs[back_in]];
      int back_a = nyr_vectorize_resolve_value(f, defs, back_def->a);
      int back_b = nyr_vectorize_resolve_value(f, defs, back_def->b);
      int term = -1;
      int this_red_kind = VEC_RED_NONE;
      size_t this_cmp_idx = SIZE_MAX;
      int this_cmp_dst = -1;
      bool this_reduction_f64 = false;
      /*
       * The f64 vector reduction extracts and adds lanes in ascending order,
       * starting from the scalar accumulator. That preserves the original
       * left-to-right IEEE addition sequence, so it does not require
       * fast-math. Integer wrapping add remains unconditional as well.
       */
      if (back_def->op == NYIR_ADD_I64 || back_def->op == NYIR_ADD_F64) {
        if (back_a == phi->dst)
          term = back_b;
        else if (back_b == phi->dst)
          term = back_a;
        if (term >= 0)
          this_red_kind = VEC_RED_ADD;
        this_reduction_f64 = back_def->op == NYIR_ADD_F64;
      } else if (back_def->op == NYIR_SELECT_I64) {
        int cond_v = nyr_vectorize_resolve_value(f, defs, back_def->a);
        int t_v = back_b;
        int f_v = nyr_vectorize_resolve_value(f, defs, back_def->c);
        if (cond_v >= 0 && defs[cond_v] >= 0 &&
            (size_t)defs[cond_v] < f->len &&
            in_loop[cfg.inst_block[(size_t)defs[cond_v]]] &&
            f->data[(size_t)defs[cond_v]].op == NYIR_CMP_I64) {
          size_t cmp_pc = (size_t)defs[cond_v];
          const nyr_inst_t *cmp_in = &f->data[cmp_pc];
          int la = nyr_vectorize_resolve_value(f, defs, cmp_in->a);
          int lb = nyr_vectorize_resolve_value(f, defs, cmp_in->b);
          nyr_cmp_t cc = cmp_in->cmp;
          if (f_v == phi->dst && t_v >= 0 && t_v != phi->dst) {
            if ((la == t_v && lb == phi->dst &&
                 (cc == NYIR_CMP_GT || cc == NYIR_CMP_GE)) ||
                (la == phi->dst && lb == t_v &&
                 (cc == NYIR_CMP_LT || cc == NYIR_CMP_LE)))
              this_red_kind = VEC_RED_SMAX;
            else if ((la == t_v && lb == phi->dst &&
                      (cc == NYIR_CMP_LT || cc == NYIR_CMP_LE)) ||
                     (la == phi->dst && lb == t_v &&
                      (cc == NYIR_CMP_GT || cc == NYIR_CMP_GE)))
              this_red_kind = VEC_RED_SMIN;
            if (this_red_kind != VEC_RED_NONE) {
              term = t_v;
              this_cmp_idx = cmp_pc;
              this_cmp_dst = cmp_in->dst;
            }
          } else if (t_v == phi->dst && f_v >= 0 && f_v != phi->dst) {
            if ((la == phi->dst && lb == f_v &&
                 (cc == NYIR_CMP_GT || cc == NYIR_CMP_GE)) ||
                (la == f_v && lb == phi->dst &&
                 (cc == NYIR_CMP_LT || cc == NYIR_CMP_LE)))
              this_red_kind = VEC_RED_SMAX;
            else if ((la == phi->dst && lb == f_v &&
                      (cc == NYIR_CMP_LT || cc == NYIR_CMP_LE)) ||
                     (la == f_v && lb == phi->dst &&
                      (cc == NYIR_CMP_GT || cc == NYIR_CMP_GE)))
              this_red_kind = VEC_RED_SMIN;
            if (this_red_kind != VEC_RED_NONE) {
              term = f_v;
              this_cmp_idx = cmp_pc;
              this_cmp_dst = cmp_in->dst;
            }
          }
        }
      }
      /*
       * An affine recurrence with a constant stride is an address IV, not a
       * reduction, even though `phi + constant` also matches the reduction
       * shape.  Earlier loop passes materialize byte offsets such as
       * `off = off + 8`; reducing those back to a scalar would sum every
       * lane of the vector register and poison the next iteration's
       * address.  Prefer the affine interpretation first: a genuine
       * reduction accumulates a loop-varying term, which affine_value
       * rejects, and `sum += constant` remains correct when advanced by
       * vf * stride in the scalar latch.
       */
      affine_t extra = affine_value(f, defs, &cfg, in_loop, phi->dst, iv, 0);
      bool affine_extra =
          extra.ok && extra.stride != 0 && pre_in >= 0 && back_in >= 0 &&
          defs[back_in] >= 0 &&
          (extra.root < 0 ||
           (lv_two_level_iv_enabled() &&
            extra.root == nyr_vectorize_resolve_value(f, defs, pre_in)));
      if (affine_extra) {
        if (extra_phi_count >= VEC_MAX_EXTRA_PHIS) {
          extra_phi = true;
          break;
        }
        int64_t civ = 0;
        bool has_cinit = nyr_const_i64(f, defs, pre_in, &civ);
        extra_phis[extra_phi_count++] = (vec_extra_phi_t){
            .phi_dst = phi->dst,
            .phi_init = pre_in,
            .preheader_label = pre_lbl,
            .phi_idx = i,
            .update_idx = (size_t)defs[back_in],
            .step = extra.stride,
            .update_has_phi_on_left =
                nyr_vectorize_resolve_value(f, defs, back_a) == phi->dst,
            .vec_arith = false,
            .const_init = has_cinit,
            .const_init_val = civ,
            .step4_v = -1,
            .init_v = -1};
        continue;
      }
      /*
       * The vector reduction takes the original scalar PHI as its seed, so
       * the seed may be loop-invariant state carried from an enclosing loop.
       * Requiring a literal initializer unnecessarily blocked reductions in
       * nested loops even though the scalar seed is preserved exactly.
       */
      if (term >= 0 && this_red_kind != VEC_RED_NONE && reduction_phi_dst < 0 &&
          pre_in >= 0) {
        reduction_phi_dst = phi->dst;
        reduction_phi_init = pre_in;
        reduction_preheader_label = pre_lbl;
        reduction_update_idx = (size_t)defs[back_in];
        reduction_update_value = back_in;
        reduction_term = term;
        reduction_kind = this_red_kind;
        reduction_cmp_idx = this_cmp_idx;
        reduction_cmp_dst = this_cmp_dst;
        reduction_f64 = this_reduction_f64;
        continue;
      }
      extra_phi = true;
      break;
    }
    if (extra_phi) {
      f->vectorize_rejected_loops++;
      nyr_vector_trace(f, phi_idx, "reject", "unsupported loop-carried PHI",
                       vf);
      free(in_loop);
      continue;
    }

    size_t scalar_value_count = (size_t)f->next_value;
    /*
     * One allocation holds three maps: vec[v] (value is widened), right
     * after it vmask[v] (the widened value is a -1/0 lane mask produced by a
     * vector compare rather than the scalar 0/1 boolean), and hoist_load[v]
     * (the scalar load is loop-invariant and may be hoisted to the preheader).
     */
    bool *vec = calloc(scalar_value_count * 3 + 1, sizeof(*vec));
    bool *vmask = vec ? vec + scalar_value_count : NULL;
    /*
     * hoist_load[v]: v is a load proven invariant, in bounds and unaliased.
     */
    bool *hoist_load = vec ? vec + scalar_value_count * 2 : NULL;
    bool *rewrite = calloc(f->len, sizeof(*rewrite));
    bool *use_iv_vec = calloc(f->len, sizeof(*use_iv_vec));
    unsigned char *broadcast_value =
        calloc(scalar_value_count, sizeof(*broadcast_value));
    int *broadcast_map = malloc(scalar_value_count * sizeof(*broadcast_map));
    if (!vec || !rewrite || !use_iv_vec || !broadcast_value ||
        !broadcast_map) {
      free(vec);
      free(rewrite);
      free(use_iv_vec);
      free(broadcast_value);
      free(broadcast_map);
      free(in_loop);
      free(defs);
      nyr_cfg_free(&cfg);
      return -1;
    }
    for (size_t v = 0; v < scalar_value_count; ++v)
      broadcast_map[v] = -1;
    nyr_use_def_t uses = {0};
    bool bad = !nyr_build_use_def(f, &uses);
    const char *reject_reason = bad ? "failed to build use-def map" : NULL;
    size_t reject_pc = head_idx;
    if (!bad && vf == 4 && supports_vec8_i64_broadcast) {
      for (size_t e = 0; e < extra_phi_count; ++e) {
        int initv = extra_phis[e].phi_init;
        int up_val = f->data[extra_phis[e].update_idx].dst;
        bool back_private =
            up_val >= 0 && (size_t)up_val < uses.value_count &&
            uses.offsets[up_val + 1] == uses.offsets[up_val] + 1 &&
            uses.users[uses.offsets[up_val]] == extra_phis[e].phi_idx;
        ny_i128 s4 = (ny_i128)4 * extra_phis[e].step;
        bool step_ok = s4 >= INT64_MIN && s4 <= INT64_MAX;
        if (step_ok && extra_phis[e].const_init) {
          ny_i128 c3 = (ny_i128)extra_phis[e].const_init_val +
                        (ny_i128)3 * extra_phis[e].step;
          if (c3 < INT64_MIN || c3 > INT64_MAX)
            step_ok = false;
        }
        if (back_private && step_ok && initv >= 0 &&
            broadcast_operand_hoistable(f, defs, &cfg, in_loop,
                                        scalar_value_count,
                                            hoist_load, initv) &&
            value_uses_pure_i64_arith(
                f, &cfg, in_loop, &uses, scalar_value_count,
                extra_phis[e].phi_dst, extra_phis[e].phi_idx,
                extra_phis[e].update_idx, reduction_update_idx,
                reduction_cmp_idx, NULL)) {
          extra_phis[e].vec_arith = true;
          vec[extra_phis[e].phi_dst] = true;
          vec_arith_count++;
        }
      }
    }
    bool need_iv_vec = false;
    bool need_iv_vec_plus1 = false;
    size_t vec_loads = 0;
    size_t vec_stores = 0;
    size_t vec_ops = 0;
    if (vec_arith_count > 0)
      is_i64 = true;
    /*
     * Track affine accesses per private root.  Reads at distinct offsets are
     * safe; streams involving a write must match or be disjoint.
     */
    root_access_t seen_roots[64];
    size_t seen_count = 0;
    bool read_only_loop = true;
    for (size_t i = 0; i < f->len; ++i) {
      if (!in_loop[cfg.inst_block[i]])
        continue;
      const nyr_inst_t *in = &f->data[i];
      nyr_effect_t effects = (nyr_effect_t)(in->effects | nyr_inst_effects(in));
      if (in->op == NYIR_STORE_I64 ||
          (effects &
           (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_CALL | NYIR_EFFECT_VOLATILE |
            NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT))) {
        read_only_loop = false;
        break;
      }
    }

    lv_indexed_read_t indexed = {0};
    if (!bad && read_only_loop && lv_indexed_reads_enabled() &&
        supports_vec8_i64_broadcast && vf == 4 && !is_var_trip &&
        !init_unknown && init >= 0 && fixed_trip >= 4 &&
        fixed_trip % 4 == 0 && extra_phi_count == 0) {
      for (size_t i = head_idx + 1; i < back; ++i) {
        if (!in_loop[cfg.inst_block[i]] || f->data[i].op != NYIR_LOAD_I64)
          continue;
        /*
         * Leave already-contiguous streams to the normal vector load path.
         */
        affine_t affine = {0};
        bool dynamic_offset = false;
        if (vector_memory_affine(f, defs, &cfg, in_loop, f->data[i].a,
                                 iv, init, false, fixed_trip, 0, 0, i,
                                 &affine, &dynamic_offset, NULL)) {
          if (nyr_vector_reject_debug())
            fprintf(stderr, "[vidx] pc=%zu contiguous stride=%lld\n", i,
                    (long long)affine.stride);
          continue;
        }
        bool indexed_ok = lv_prove_indexed_read(
            f, defs, &cfg, in_loop, &uses, i, header, latch, iv, init,
            fixed_trip, &indexed);
        if (nyr_vector_reject_debug())
          fprintf(stderr, "[vidx] pc=%zu %s:%s\n", i,
                  indexed_ok ? "proved" : "refused",
                  lv_idx_why ? lv_idx_why : "?");
        if (indexed_ok) {
          need_iv_vec = true;
          has_i64_mul = true; /* Preserve the four-lane vector width. */
          nyr_vector_trace(f, i, "note", "bounded private indexed read", vf);
          break;
        }
      }
    }

    for (size_t i = head_idx + 1; i < back && !bad; ++i) {
      if (!in_loop[cfg.inst_block[i]])
        continue;
      nyr_inst_t *in = &f->data[i];
      bool indexed_address = false;
      for (size_t k = 0; indexed.valid && k < indexed.address_len; ++k)
        if (indexed.address_chain[k] == i) {
          indexed_address = true;
          break;
        }
      if (indexed_address)
        continue;
      nyr_effect_t effects = (nyr_effect_t)(in->effects | nyr_inst_effects(in));
      bool is_extra_update = false;
      for (size_t e = 0; e < extra_phi_count; ++e)
        if (i == extra_phis[e].update_idx) {
          is_extra_update = true;
          break;
        }
      if (i == phi_idx || i == update_idx || i == reduction_update_idx ||
          i == reduction_cmp_idx || is_extra_update || i == cmp_idx ||
          i == control_idx || in->op == NYIR_LABEL || in->op == NYIR_BR)
        continue;
      if (in->op == NYIR_PHI && cfg.inst_block[i] == header)
        continue;
      if (in->op == NYIR_BOUNDS_CHECK) {
        /*
         * Keep checked typed-buffer reductions scalar. The native encoder
         * preserves the vector loop's guarded memory semantics, but LLVM's
         * O2 pipeline can fold the resulting managed-buffer reduction away
         * after the check is hoisted. The scalar check remains the portable
         * fallback until LLVM retains the same provenance through vector IR.
         */
        if (nyr_vectorize_is_typed_buffer(f, defs, in->a)) {
          /*
           * Managed typed buffers used to reject the loop wholesale. Count
           * the shape and let the bounds proof below decide instead; the
           * the per-fixture checksum sweep gates the change.
           */
          if (nyr_vector_trace_enabled())
            ny_trace_line("VECTORIZE",
                          "typed-buffer bounds guard: deferred to proof pc=%zu", i);
        }
        bool safe =
            is_var_trip
                ? bounds_check_safe_variable(f, defs, &cfg, in_loop, in, iv,
                                             limit_v, init)
                : bounds_check_safe(f, defs, &cfg, in_loop, in, iv, fixed_trip);
        if (!safe) {
          bad = true;
          reject_reason = "bounds check is not proven safe for vector body";
          reject_pc = i;
          break;
        }
        /*
         * The legality proof covers every vector lane and the scalar tail, so
         * retaining a per-chunk scalar check only adds hot-loop overhead.
         */
        rewrite[i] = true;
        continue;
      }
      if (in->op == NYIR_PHI || in->op == NYIR_BR_IF || in->op == NYIR_RET ||
          (effects &
           (NYIR_EFFECT_READ_LOCAL | NYIR_EFFECT_WRITE_LOCAL |
            NYIR_EFFECT_CALL | NYIR_EFFECT_VOLATILE | NYIR_EFFECT_ALLOCATION |
            NYIR_EFFECT_UNKNOWN_SIDE_EFFECT))) {
        bad = true;
        reject_reason = "control/local/call/volatile/allocation effect blocks "
                        "vectorization";
        reject_pc = i;
        break;
      }
      if ((in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) &&
          (in->flags & vector_unsupported_mem_flags)) {
        bad = true;
        reject_reason = "memory access is not a flat 64-bit lane";
        reject_pc = i;
        break;
      }
      if (indexed.valid && i == indexed.load_pc) {
        int offset_root = vec_resolve_copy(f, defs, scalar_value_count,
                                           indexed.offset);
        if ((indexed.offset < 0 ||
             (size_t)indexed.offset >= scalar_value_count ||
             !vec[indexed.offset]) && offset_root != iv) {
          bad = true;
          reject_reason = "indexed byte-offset DAG was not widened";
          reject_pc = i;
          break;
        }
        vec[in->dst] = true;
        rewrite[i] = true;
        is_i64 = true;
        has_integer_memory = true;
        ++vec_loads;
        continue;
      }
      if (in->op == NYIR_LOAD_I64 && in->dst >= 0) {
        bool mem_f64 = in->scalar_class == NYIR_SCALAR_F64;
        has_integer_memory |= !mem_f64;
        affine_t a = {0};
        bool dynamic_offset = false;
        const char *mem_why = NULL;
        bool access_ok = vector_memory_affine(
            f, defs, &cfg, in_loop, in->a, iv, init, is_var_trip, fixed_trip,
            window_init, window_trip, i, &a, &dynamic_offset, &mem_why);
        if (!access_ok && read_only_loop)
          access_ok =
              vector_checked_read_affine(f, defs, &cfg, in_loop, in->a, iv, &a);
        if (!access_ok && !mem_f64 && read_only_loop &&
            vec_invariant_load_hoistable(f, defs, &cfg, in_loop, hoist_load,
                                         i, iv, init, is_var_trip, fixed_trip,
                                         window_init, window_trip, latch_label,
                                         &mem_why)) {
          /*
           * The address does not change across iterations, nothing in the
           * loop writes memory, and the address is proven inside its private
           * allocation, so the value is the same in every iteration and
           * reading it once in the preheader cannot trap. The scalar load
           * stays in the loop; widened users take a splat of the hoisted copy.
           */
          hoist_load[in->dst] = true;
          nyr_vector_trace(f, i, "note", "invariant load hoisted to preheader",
                           vf);
          continue;
        }
        if (access_ok && !read_only_loop &&
            !track_root_access(f, defs, seen_roots, &seen_count, 64, a,
                               dynamic_offset, false,
                               fixed_trip > 0 ? fixed_trip : window_trip)) {
          access_ok = false;
          mem_why = "load has an unproven dependence on another stream";
        }
        if (!access_ok) {
          bad = true;
          reject_reason = mem_why ? mem_why
                                  : "load address is non-affine, aliasing, "
                                    "escaping, or out of proven bounds";
          reject_pc = i;
          break;
        }
        if (mem_f64)
          is_f64 = true;
        else
          is_i64 = true;
        vec[in->dst] = true;
        rewrite[i] = true;
        vec_loads++;
        continue;
      }
      if (in->op == NYIR_COPY && in->dst >= 0 && in->a >= 0 && vec[in->a]) {
        vec[in->dst] = true;
        vmask[in->dst] = vmask[in->a];
        rewrite[i] = true;
        continue;
      }
      /*
       * AVX2 four-lane forms: constant shifts, signed compares producing
       * -1/0 lane masks, and mask-driven selects (if-converted diamonds,
       * abs/clamp, conditional counts). They need the VEC8 width.
       */
      {
        bool lva =
            in->a >= 0 && (size_t)in->a < scalar_value_count && vec[in->a];
        bool lvb =
            in->b >= 0 && (size_t)in->b < scalar_value_count && vec[in->b];
        bool lvc =
            in->c >= 0 && (size_t)in->c < scalar_value_count && vec[in->c];
        bool iv_lane_ok = vf == 4 && supports_vec8_i64_broadcast && !is_f64 &&
                          in->dst >= 0 &&
                          value_uses_pure_i64_arith(
                              f, &cfg, in_loop, &uses, scalar_value_count,
                              in->dst, SIZE_MAX, SIZE_MAX, reduction_update_idx,
                              reduction_cmp_idx, &indexed);
        bool lva_iv =
            !lva && iv_lane_ok && in->a >= 0 &&
            (in->op == NYIR_SHL_I64 || in->op == NYIR_SAR_I64 ||
             in->op == NYIR_CMP_I64) &&
            vec_resolve_copy(f, defs, scalar_value_count, in->a) == iv;
        bool lvb_iv =
            !lvb && iv_lane_ok && in->b >= 0 && in->op == NYIR_CMP_I64 &&
            vec_resolve_copy(f, defs, scalar_value_count, in->b) == iv;
        if (lva_iv || lvb_iv) {
          if (lva_iv)
            lva = true;
          if (lvb_iv)
            lvb = true;
          need_iv_vec = true;
          use_iv_vec[i] = true;
        }
        bool lane_shift =
            (in->op == NYIR_SHL_I64 || in->op == NYIR_SAR_I64) && lva;
        bool lane_cmp = in->op == NYIR_CMP_I64 && (lva || lvb);
        bool lane_select = in->op == NYIR_SELECT_I64 && (lva || lvb || lvc);
        /*
         * Boolean control flow lowers `if mask` to `mask != 0`. A widened
         * compare already produces canonical -1/0 lanes, and AND/OR of lane
         * masks preserves that representation, so `mask != 0` is exactly
         * the mask itself. Keep it as a vector copy instead of rejecting a
         * redundant scalar-style compare of a lane mask.
         */
        int mask_test_source = -1;
        int64_t mask_test_zero = 1;
        if (in->op == NYIR_CMP_I64 && in->dst >= 0 &&
            in->cmp == NYIR_CMP_NE && !in->flags) {
          if (lva && vmask[in->a] && !lvb &&
              nyr_const_i64(f, defs, in->b, &mask_test_zero) &&
              mask_test_zero == 0)
            mask_test_source = in->a;
          else if (lvb && vmask[in->b] && !lva &&
                   nyr_const_i64(f, defs, in->a, &mask_test_zero) &&
                   mask_test_zero == 0)
            mask_test_source = in->b;
        }
        if (mask_test_source >= 0) {
          in->op = NYIR_COPY;
          in->a = mask_test_source;
          in->b = in->c = in->d = in->e = in->f = -1;
          in->imm = 0;
          in->cmp = 0;
          in->flags = 0;
          in->effects = 0;
          vec[in->dst] = true;
          vmask[in->dst] = true;
          rewrite[i] = true;
          is_i64 = true;
          continue;
        }
        if ((lane_shift || lane_cmp || lane_select) && in->dst >= 0) {
          const char *why = NULL;
          if (vf != 4 || !supports_vec8_i64_broadcast ||
              getenv("NYTRIX_NO_VEC_LANE_OPS"))
            why = "lane shift/compare/select needs the four-lane AVX2 form";
          int64_t k = -1;
          if (!why && lane_shift &&
              ((!lva_iv && vmask[in->a]) || !nyr_const_i64(f, defs, in->b, &k) ||
               k < 0 || k > 63))
            why = "vector shift count is not a constant 0..63";
          if (!why && lane_cmp &&
              ((lva && !lva_iv && vmask[in->a]) ||
               (lvb && !lvb_iv && vmask[in->b])))
            why = "vector compare of a lane mask";
          if (!why && lane_select && (!lva || !vmask[in->a]))
            why = "select condition is not a vector lane mask";
          bool result_mask = lane_cmp;
          if (!why && lane_select) {
            bool mb = lvb && vmask[in->b], mc = lvc && vmask[in->c];
            int64_t z = 1;
            if (mb || mc) {
              bool b_ok = mb || (!lvb && nyr_const_i64(f, defs, in->b, &z) &&
                                 z == 0);
              z = 1;
              bool c_ok = mc || (!lvc && nyr_const_i64(f, defs, in->c, &z) &&
                                 z == 0);
              if (!b_ok || !c_ok)
                why = "select mixes a lane mask with a non-mask value";
              result_mask = true;
            }
          }
          /*
           * Non-widened operands must be preheader-available: they become splats.
           */
          int arms[3] = {lane_cmp || lane_select ? in->a : -1,
                         lane_cmp || lane_select ? in->b : -1,
                         lane_select ? in->c : -1};
          bool arm_vec[3] = {lva, lvb, lvc};
          for (int k2 = 0; !why && k2 < 3; ++k2) {
            int v = arms[k2];
            if (v < 0 || arm_vec[k2])
              continue;
            if (!broadcast_operand_hoistable(f, defs, &cfg, in_loop,
                                             scalar_value_count,
                                            hoist_load, v))
              why = vector_mixed_operand_reason(f, defs, v, "i64");
          }
          if (why) {
            bad = true;
            reject_reason = why;
            reject_pc = i;
            break;
          }
          for (int k2 = 0; k2 < 3; ++k2)
            if (arms[k2] >= 0 && !arm_vec[k2])
              broadcast_value[arms[k2]] = true;
          vec[in->dst] = true;
          vmask[in->dst] = result_mask;
          rewrite[i] = true;
          is_i64 = true;
          /*
           * Like the packed multiply, these forms exist only at four lanes;
           * the flag keeps later width heuristics from narrowing to VF=2.
           */
          has_i64_mul = true;
          vec_ops++;
          continue;
        }
      }
      if (op_is_vec_i64_bin(in->op) && in->dst >= 0) {
        bool va =
            in->a >= 0 && (size_t)in->a < scalar_value_count && vec[in->a];
        bool vb =
            in->b >= 0 && (size_t)in->b < scalar_value_count && vec[in->b];
        bool ma = va && vmask[in->a], mb = vb && vmask[in->b];
        if (!ma && !mb && vf == 4 && supports_vec8_i64_broadcast &&
            (!va || !vb)) {
          int ra = !va && in->a >= 0
                       ? vec_resolve_copy(f, defs, scalar_value_count, in->a)
                       : -1;
          int rb = !vb && in->b >= 0
                       ? vec_resolve_copy(f, defs, scalar_value_count, in->b)
                       : -1;
          bool a_iv = ra == iv;
          bool b_iv = rb == iv;
          bool a_iv1 = !a_iv && update_v >= 0 && ra == update_v;
          bool b_iv1 = !b_iv && update_v >= 0 && rb == update_v;
          if ((a_iv || b_iv || a_iv1 || b_iv1) &&
              value_uses_pure_i64_arith(
                  f, &cfg, in_loop, &uses, scalar_value_count, in->dst,
                  SIZE_MAX, SIZE_MAX, reduction_update_idx, reduction_cmp_idx,
                  &indexed)) {
            if (a_iv || a_iv1)
              va = true;
            if (b_iv || b_iv1)
              vb = true;
            if (a_iv1 || b_iv1)
              need_iv_vec_plus1 = true;
            need_iv_vec = true;
            use_iv_vec[i] = true;
          }
        }
        bool result_mask = false;
        if (ma || mb) {
          /*
           * Lane masks stay -1/0 through AND/OR/XOR with another mask;
           * `x + bool` and `x - bool` become `x - mask` and `x + mask`.
           */
          bool logic = (in->op == NYIR_AND_I64 || in->op == NYIR_OR_I64 ||
                        in->op == NYIR_XOR_I64) &&
                       ma && mb;
          bool add_bool = in->op == NYIR_ADD_I64 && ma != mb;
          bool sub_bool = in->op == NYIR_SUB_I64 && mb && !ma;
          if (!logic && !add_bool && !sub_bool) {
            bad = true;
            reject_reason = "lane mask has an unsupported arithmetic consumer";
            reject_pc = i;
            break;
          }
          result_mask = logic;
        }
        if (va || vb) {
          vmask[in->dst] = result_mask;
          /*
           * Packed i64 multiply exists only as the four-lane VEC8 form (an
           * AVX2 VPMULUDQ sequence, or per-lane imul in the fallbacks).
           * Only reject if the multiply would actually be vectorized.
           */
          if (in->op == NYIR_MUL_I64 &&
              (vf != 4 || getenv("NYTRIX_NO_VEC_MUL_I64"))) {
            bad = true;
            reject_reason = "i64 multiply needs the four-lane vector form";
            reject_pc = i;
            break;
          }
          if (!va) {
            if (!broadcast_operand_hoistable(f, defs, &cfg, in_loop,
                                             scalar_value_count,
                                            hoist_load, in->a)) {
              bad = true;
              reject_reason =
                  vector_mixed_operand_reason(f, defs, in->a, "i64");
              reject_pc = i;
              break;
            }
            broadcast_value[in->a] = true;
          }
          if (!vb) {
            if (!broadcast_operand_hoistable(f, defs, &cfg, in_loop,
                                             scalar_value_count,
                                            hoist_load, in->b)) {
              bad = true;
              reject_reason =
                  vector_mixed_operand_reason(f, defs, in->b, "i64");
              reject_pc = i;
              break;
            }
            broadcast_value[in->b] = true;
          }
          vec[in->dst] = true;
          rewrite[i] = true;
          is_i64 = true;
          if (in->op == NYIR_MUL_I64)
            has_i64_mul = true;
          vec_ops++;
        }
        continue;
      }

      if (lv_const_div_enabled() && in->op == NYIR_DIV_I64 && in->dst >= 0 &&
          vf == 4 && supports_vec8_i64_broadcast) {
        bool va =
            in->a >= 0 && (size_t)in->a < scalar_value_count && vec[in->a];
        bool vb =
            in->b >= 0 && (size_t)in->b < scalar_value_count && vec[in->b];
        bool ma =
            in->a >= 0 && (size_t)in->a < scalar_value_count && vmask[in->a];
        int64_t div_c = 0;
        if (va && !vb && !ma && nyr_const_i64(f, defs, in->b, &div_c) &&
            div_c != 0 && div_c != -1 && div_c != INT64_MIN) {
          vec[in->dst] = true;
          rewrite[i] = true;
          is_i64 = true;
          has_i64_mul = true;
          vec_ops += 4;
          continue;
        }
      }

      size_t mods_before = 0;
      if (in->op == NYIR_MOD_I64)
        for (size_t k = head_idx + 1; k < i; ++k)
          mods_before += rewrite[k] && f->data[k].op == NYIR_MOD_I64;
      /*
       * The expansion below records each remainder in a 16-slot table.
       */
      if (!lv_const_mod_disabled() && in->op == NYIR_MOD_I64 && in->dst >= 0 &&
          mods_before < 16 && vf == 4 && supports_vec8_i64_broadcast) {
        bool va =
            in->a >= 0 && (size_t)in->a < scalar_value_count && vec[in->a];
        bool vb =
            in->b >= 0 && (size_t)in->b < scalar_value_count && vec[in->b];
        bool ma =
            in->a >= 0 && (size_t)in->a < scalar_value_count && vmask[in->a];
        int64_t mod_c = 0;
        if (!vb && !ma && nyr_const_i64(f, defs, in->b, &mod_c) &&
            mod_c != 0 && mod_c != -1 && mod_c != INT64_MIN) {
          if (!va && in->a >= 0) {
            int ra = vec_resolve_copy(f, defs, scalar_value_count, in->a);
            bool a_iv = ra == iv;
            bool a_iv1 = !a_iv && update_v >= 0 && ra == update_v;
            if ((a_iv || a_iv1) &&
                value_uses_pure_i64_arith(
                    f, &cfg, in_loop, &uses, scalar_value_count, in->dst,
                    SIZE_MAX, SIZE_MAX, reduction_update_idx, reduction_cmp_idx,
                    &indexed)) {
              va = true;
              if (a_iv1)
                need_iv_vec_plus1 = true;
              need_iv_vec = true;
              use_iv_vec[i] = true;
            }
          }
          if (va && (mod_c == 1 ||
                     broadcast_operand_hoistable(f, defs, &cfg, in_loop,
                                                 scalar_value_count, hoist_load,
                                                 in->b))) {
            if (mod_c != 1)
              broadcast_value[in->b] = true;
            vec[in->dst] = true;
            rewrite[i] = true;
            is_i64 = true;
            has_i64_mul = true;
            vec_ops += 5;
            continue;
          }
        }
      }

      /*
       * f64 vector arithmetic
       */
      int conv_root =
          in->a >= 0 && (size_t)in->a < scalar_value_count && !vec[in->a]
              ? vec_resolve_copy(f, defs, scalar_value_count, in->a)
              : -1;
      bool conv_iv = conv_root == iv;
      bool conv_iv1 = !conv_iv && update_v >= 0 && conv_root == update_v;
      if (in->op == NYIR_I64_TO_F64 && in->dst >= 0 && in->a >= 0 &&
          (size_t)in->a < scalar_value_count &&
          (vec[in->a] || conv_iv || conv_iv1)) {
        if (vf != 4 || !supports_vec8_i64_broadcast || vmask[in->a]) {
          bad = true;
          reject_pc = i;
          reject_reason = "packed signed conversion requires four i64 lanes";
          break;
        }
        vec[in->dst] = true;
        rewrite[i] = true;
        if (!vec[in->a]) {
          need_iv_vec = true;
          if (conv_iv1)
            need_iv_vec_plus1 = true;
          use_iv_vec[i] = true;
        }
        converts_lanes = true;
        is_f64 = true;
        vec_ops += 4;
        continue;
      }
      if (op_is_vec_f64_bin(in->op) && in->dst >= 0) {
        bool va =
            in->a >= 0 && (size_t)in->a < scalar_value_count && vec[in->a];
        bool vb =
            in->b >= 0 && (size_t)in->b < scalar_value_count && vec[in->b];
        if (va || vb) {
          if (!va) {
            if (!broadcast_operand_hoistable(f, defs, &cfg, in_loop,
                                             scalar_value_count,
                                            hoist_load, in->a)) {
              bad = true;
              reject_reason = "mixed f64 operand is not loop-invariant";
              reject_pc = i;
              break;
            }
            broadcast_value[in->a] = 2;
          }
          if (!vb) {
            if (!broadcast_operand_hoistable(f, defs, &cfg, in_loop,
                                             scalar_value_count,
                                            hoist_load, in->b)) {
              bad = true;
              reject_reason = "mixed f64 operand is not loop-invariant";
              reject_pc = i;
              break;
            }
            broadcast_value[in->b] = 2;
          }
          vec[in->dst] = true;
          rewrite[i] = true;
          is_f64 = true;
          vec_ops++;
        }
        continue;
      }
      /*
       * A store of a loop-invariant value (a fill repeated by an outer loop:
       * page-rank's `newrank[j] = (1 - d) / N`, dgemm's row zeroing) stores
       * its splat. The value is hoisted and broadcast like a mixed binary
       * operand. NYTRIX_NO_VEC_INVARIANT_STORE=1 keeps such loops scalar.
       */
      bool invariant_store = false;
      if (in->op == NYIR_STORE_I64 && in->c >= 0 &&
          (size_t)in->c < scalar_value_count && !vec[in->c] &&
          !lv_invariant_store_disabled() &&
          vec_resolve_copy(f, defs, scalar_value_count, in->c) != iv &&
          lv_loop_is_nested(&cfg, header) &&
          (in->scalar_class == NYIR_SCALAR_F64
               ? !is_i64
               : (vf == 4 && supports_vec8_i64_broadcast && !is_f64)) &&
          broadcast_operand_hoistable(f, defs, &cfg, in_loop,
                                      scalar_value_count, hoist_load, in->c)) {
        invariant_store = true;
        broadcast_value[in->c] = in->scalar_class == NYIR_SCALAR_F64 ? 2 : 1;
      }
      if (in->op == NYIR_STORE_I64 && in->c >= 0 &&
          (vec[in->c] || invariant_store ||
           (vf == 4 && supports_vec8_i64_broadcast && !is_f64 &&
            in->scalar_class != NYIR_SCALAR_F64 &&
            vec_resolve_copy(f, defs, scalar_value_count, in->c) == iv))) {
        if (!invariant_store && !vec[in->c]) {
          need_iv_vec = true;
          use_iv_vec[i] = true;
        }
        bool mem_f64 = in->scalar_class == NYIR_SCALAR_F64;
        has_integer_memory |= !mem_f64;
        affine_t a = {0};
        bool dynamic_offset = false;
        const char *mem_why = NULL;
        bool access_ok = vector_memory_affine(
            f, defs, &cfg, in_loop, in->a, iv, init, is_var_trip, fixed_trip,
            window_init, window_trip, i, &a, &dynamic_offset, &mem_why);
        if (access_ok && !track_root_access(f, defs, seen_roots, &seen_count,
                                            64, a, dynamic_offset, true,
                                            fixed_trip > 0 ? fixed_trip
                                                           : window_trip)) {
          access_ok = false;
          mem_why = "store has an unproven dependence on another stream";
        }
        if (!access_ok) {
          bad = true;
          reject_reason = mem_why ? mem_why
                                  : "store address is non-affine, aliasing, "
                                    "escaping, or out of proven bounds";
          reject_pc = i;
          break;
        }
        if (mem_f64)
          is_f64 = true;
        else
          is_i64 = true;
        rewrite[i] = true;
        vec_stores++;
        continue;
      }
      /*
       * A division or remainder whose divisor is a non-zero constant cannot
       * trap, so the generic MAY_TRAP label on the div/mod opcode is only a
       * conservative summary here. Excluding the loop for it refused bodies
       * whose only "unsafe" operation was `x % 1024`. Only the trap bit is
       * cleared: the op must still be vectorized by another rule, so this
       * cannot widen a division the loop does not represent.
       */
      bool trap_ruled_out = false;
      if ((in->op == NYIR_MOD_I64 || in->op == NYIR_DIV_I64) && in->b >= 0 &&
          in->b < f->next_value && defs[in->b] >= 0) {
        const nyr_inst_t *divisor = &f->data[(size_t)defs[in->b]];
        trap_ruled_out =
            divisor->op == NYIR_CONST_I64 && divisor->imm != 0 && divisor->imm != -1;
      }
      unsigned blocking_effects =
          trap_ruled_out ? (effects & ~(unsigned)NYIR_EFFECT_MAY_TRAP)
                         : effects;
      if (in->op == NYIR_STORE_I64 ||
          (blocking_effects &
           (NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
            NYIR_EFFECT_MAY_TRAP))) {
        bad = true;
        reject_reason = "unmodeled memory/trap effect remains in loop body";
        reject_pc = i;
        break;
      }
    }

    bool needs_vec8_only = reduction_kind == VEC_RED_SMAX ||
                           reduction_kind == VEC_RED_SMIN ||
                           vec_arith_count > 0 || need_iv_vec;
    if (!bad && needs_vec8_only &&
        ((is_f64 && !converts_lanes) || vf != 4 ||
         !supports_vec8_i64_broadcast)) {
      bad = true;
      reject_reason = "min/max or vector-IV requires four-lane AVX2 i64";
      reject_pc = head_idx;
    }
    if (needs_vec8_only)
      has_i64_mul = true;

    if (!bad && is_f64) {
      /*
       * Read-only integer streams can feed signed i64-to-f64 conversions:
       * both vector representations have four lanes on this target.
       */
      if (is_i64 &&
          (!converts_lanes || (has_integer_memory &&
                               (!read_only_loop ||
                                !supports_vec8_i64_broadcast)))) {
        bad = true;
        reject_reason = "mixed i64/f64 vector body with incompatible lanes";
        reject_pc = head_idx;
      } else if (estimated_trip < 4) {
        bad = true;
        reject_reason = "f64 loop has fewer than four iterations";
        reject_pc = head_idx;
      } else {
        /*
         * VEC4_F64 is four lanes. Keep its iteration step, memory width,
         * scalar tail, and reduction width in lockstep even when the generic
         * integer cost model initially selected VF=2.
         */
        vf = 4;
        vload_op = NYIR_VEC4_LOAD_F64;
        vstore_op = NYIR_VEC4_STORE_F64;
      }
    }

    bool needs_broadcast = false;
    if (!bad && is_i64 && !is_f64 && vf == 4) {
      for (size_t v = 0; v < scalar_value_count; ++v)
        if (broadcast_value[v]) {
          needs_broadcast = true;
          break;
        }
      if (needs_broadcast && !supports_vec8_i64_broadcast && has_i64_mul) {
        /*
         * There is no two-lane i64 multiply to pair with the portable
         * 128-bit broadcast, so leave this loop scalar instead of emitting
         * an opcode the vectorizer cannot lower.
         */
        bad = true;
        reject_reason =
            "i64 multiply needs the four-lane vector form, which this "
            "target's i64 broadcast does not support";
        reject_pc = head_idx;
      } else if (needs_broadcast && !supports_vec8_i64_broadcast) {
        /*
         * NYIR currently has a portable 128-bit i64 broadcast.  Prefer a
         * legal two-lane vector over rejecting the loop entirely; the wider
         * broadcast can be added independently when all targets support it.
         */
        vf = 2;
        vload_op = NYIR_VEC4_LOAD_I64;
        vstore_op = NYIR_VEC4_STORE_I64;
        nyr_vector_trace(f, head_idx, "width",
                         "invariant i64 broadcast selects 128-bit width", vf);
      } else if (needs_broadcast && supports_vec8_i64_broadcast) {
        nyr_vector_trace(f, head_idx, "width",
                         "target supports four-lane i64 broadcast", vf);
      }
    }

    if (!bad && is_i64 && !is_f64 && vf == 4 && estimated_trip >= 4) {
      uint64_t cost4 = vectorization_cost(vec_loads, vec_stores, vec_ops,
                                          indexed.valid ? 1u : 0u, 4,
                                          is_var_trip, estimated_trip);
      uint64_t cost2 = vectorization_cost(vec_loads, vec_stores, vec_ops,
                                          indexed.valid ? 1u : 0u, 2,
                                          is_var_trip, estimated_trip);
      if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
        ny_dbg_heuristic_event(
            "LOOP_VECTORIZE",
            "width model pc=%zu trip=%llu variable=%s streams=%zu load/%zu "
            "store ops=%zu cost(vf=4)=%llu cost(vf=2)=%llu",
            head_idx, (unsigned long long)estimated_trip,
            is_var_trip ? "yes" : "no", vec_loads, vec_stores, vec_ops,
            (unsigned long long)cost4, (unsigned long long)cost2);
      if (cost2 < cost4 && !has_i64_mul) {
        vf = 2;
        vload_op = NYIR_VEC4_LOAD_I64;
        vstore_op = NYIR_VEC4_STORE_I64;
        nyr_vector_trace(
            f, head_idx, "width",
            "128-bit width wins estimated setup/tail/pressure cost", vf);
      }
    }

    /*
     * Accumulate fixed-trip integer reductions in vector lanes. Reducing each
     * vector chunk to a scalar keeps a serial dependency in the hot loop.
     */
    bool keep_four_lane_reduction = needs_broadcast &&
                                    supports_vec8_i64_broadcast && vf == 4 &&
                                    reduction_phi_dst < 0;
    /*
     * With a loop-carried vector accumulator (below) a four-lane reduction
     * no longer reduces each chunk to a scalar, so keep the full AVX2 width
     * instead of narrowing integer reductions to two lanes.
     */
    bool wide_accumulator = !getenv("NYTRIX_NO_VECTOR_ACCUMULATOR") &&
                            vf == 4 && supports_vec8_i64_broadcast &&
                            fixed_trip >= 4 && fixed_trip % 4 == 0;
    if (!bad && reduction_phi_dst >= 0 && !reduction_f64 && !is_var_trip &&
        fixed_trip >= 2 && fixed_trip % 2 == 0 && !keep_four_lane_reduction &&
        !wide_accumulator && !has_i64_mul) {
      vf = 2;
      vload_op = NYIR_VEC4_LOAD_I64;
      vstore_op = NYIR_VEC4_STORE_I64;
    }

    /*
     * Loop-carried vector accumulators for integer reductions. A scalar tail
     * takes the final horizontal sum instead of observing every chunk.
     */
    bool is_minmax_red =
        reduction_kind == VEC_RED_SMAX || reduction_kind == VEC_RED_SMIN;
    bool vector_accumulator_safe = !getenv("NYTRIX_NO_VECTOR_ACCUMULATOR") &&
                                   reduction_phi_dst >= 0 && !reduction_f64;
    if (vector_accumulator_safe && is_minmax_red)
      vector_accumulator_safe = !is_var_trip && fixed_trip >= 4 &&
                                fixed_trip % 4 == 0 && vf == 4 &&
                                supports_vec8_i64_broadcast;
    else if (vector_accumulator_safe && (is_var_trip || fixed_trip % vf != 0))
      vector_accumulator_safe =
          estimated_trip >= (uint64_t)(2 * vf) &&
          (vf == 2 || supports_vec8_i64_broadcast) &&
          !(f->data[reduction_update_idx].flags & NYIR_INST_F_NARROW32);
    /*
     * The reduction update is excluded from the body scan above. This
     * transformation emits one vector add/select per chunk in place of one
     * scalar op per element, so include it in both sides of the cost comparison.
     */
    if (vector_accumulator_safe)
      vec_ops += is_minmax_red ? 2u : 1u;
    if (!vector_accumulator_safe && nyr_vector_trace_enabled())
      ny_trace_line("VECTORIZE",
                    "vector accumulator ineligible: reduction=%d init=%d "
                    "preheader=%lld f64=%s variable=%s trip=%lld vf=%d "
                    "extra_phis=%zu body_is_latch=%s",
                    reduction_phi_dst, reduction_phi_init,
                    (long long)reduction_preheader_label,
                    reduction_f64 ? "yes" : "no", is_var_trip ? "yes" : "no",
                    (long long)fixed_trip, vf, extra_phi_count,
                    body_target == latch ? "yes" : "no");
    if (!bad && vector_accumulator_safe) {
      size_t exit_block = SIZE_MAX;
      for (size_t e = cfg.succ_offsets[header];
           e < cfg.succ_offsets[header + 1]; ++e) {
        size_t succ = cfg.succ_blocks[e];
        if (succ != body_target && !in_loop[succ]) {
          if (exit_block != SIZE_MAX) {
            vector_accumulator_safe = false;
            break;
          }
          exit_block = succ;
        }
      }
      size_t vector_preheader = SIZE_MAX;
      bool has_preheader =
          unique_loop_preheader(&cfg, in_loop, header, &vector_preheader);
      bool single_exit =
          exit_block < cfg.block_count &&
          cfg.pred_offsets[exit_block + 1] - cfg.pred_offsets[exit_block] ==
              1 &&
          cfg.pred_blocks[cfg.pred_offsets[exit_block]] == header;
      int64_t exit_target =
          exit_block < cfg.block_count ? cfg.block_label[exit_block] : -1;
      if (nyr_vector_trace_enabled())
        ny_trace_line("VECTORIZE",
                      "vector accumulator CFG: header=%lld body=%lld "
                      "latch=%lld exit=%lld exit_label=%lld single_exit=%s "
                      "preheader=%zu has_preheader=%s",
                      (long long)cfg.block_label[header],
                      (long long)cfg.block_label[body_target],
                      (long long)latch_label,
                      (long long)(exit_block < cfg.block_count
                                      ? cfg.block_label[exit_block]
                                      : -1),
                      (long long)exit_target, single_exit ? "yes" : "no",
                      vector_preheader, has_preheader ? "yes" : "no");
      vector_accumulator_safe =
          vector_accumulator_safe && exit_block < cfg.block_count &&
          single_exit && has_preheader && reduction_preheader_label >= 0 &&
          cfg.block_label[vector_preheader] == reduction_preheader_label;
    }
    if (!bad && vector_accumulator_safe) {
      for (size_t u = uses.offsets[reduction_phi_dst];
           u < uses.offsets[reduction_phi_dst + 1]; ++u) {
        size_t user = uses.users[u];
        if (user >= f->len || !in_loop[cfg.inst_block[user]] ||
            user == reduction_update_idx || user == reduction_cmp_idx)
          continue;
        /*
         * A loop-carried scalar accumulator is also used by its own PHI
         * incoming edge. This is the expected backedge, not an observable
         * in-loop scalar use.
         */
        if (f->data[user].op == NYIR_PHI &&
            f->data[user].dst == reduction_phi_dst)
          continue;
        const nyr_inst_t *copy = &f->data[user];
        const nyr_inst_t *reduction_update = &f->data[reduction_update_idx];
        bool accumulator_copy = false;
        if (copy->op == NYIR_COPY && copy->dst >= 0 &&
            copy->dst < f->next_value && copy->a == reduction_phi_dst) {
          accumulator_copy = true;
          for (size_t cu = uses.offsets[copy->dst];
               cu < uses.offsets[copy->dst + 1]; ++cu) {
            size_t cuser = uses.users[cu];
            if (cuser == reduction_update_idx &&
                ((!is_minmax_red && reduction_update->a == copy->dst) ||
                 reduction_update->b == copy->dst ||
                 reduction_update->c == copy->dst))
              continue;
            if (is_minmax_red && cuser == reduction_cmp_idx)
              continue;
            accumulator_copy = false;
            break;
          }
        }
        if (accumulator_copy)
          continue;
        vector_accumulator_safe = false;
        break;
      }
      if (vector_accumulator_safe && is_minmax_red && reduction_cmp_dst >= 0 &&
          (size_t)reduction_cmp_dst < uses.value_count) {
        for (size_t u = uses.offsets[reduction_cmp_dst];
             u < uses.offsets[reduction_cmp_dst + 1]; ++u) {
          if (uses.users[u] != reduction_update_idx) {
            vector_accumulator_safe = false;
            break;
          }
        }
      }
      if (vector_accumulator_safe && is_minmax_red &&
          reduction_update_value >= 0 &&
          (size_t)reduction_update_value < uses.value_count) {
        for (size_t u = uses.offsets[reduction_update_value];
             u < uses.offsets[reduction_update_value + 1]; ++u) {
          size_t user = uses.users[u];
          if (user >= f->len || f->data[user].op != NYIR_PHI ||
              f->data[user].dst != reduction_phi_dst) {
            vector_accumulator_safe = false;
            break;
          }
        }
      }
    }
    if (!bad && is_minmax_red && !vector_accumulator_safe) {
      bad = true;
      reject_reason = "min/max reduction requires a vector accumulator";
      reject_pc = reduction_update_idx != SIZE_MAX ? reduction_update_idx
                                                   : head_idx;
    }
    if (reduction_phi_dst >= 0 && !vector_accumulator_safe &&
        nyr_vector_trace_enabled())
      ny_trace_line("VECTORIZE",
                    "vector accumulator rejected after CFG checks: "
                    "reduction=%d init=%d preheader=%lld vf=%d "
                    "trip=%lld variable=%s",
                    reduction_phi_dst, reduction_phi_init,
                    (long long)reduction_preheader_label, vf,
                    (long long)fixed_trip, is_var_trip ? "yes" : "no");
    if (!bad && reduction_term >= 0 &&
        (size_t)reduction_term < scalar_value_count && vmask[reduction_term] &&
        !vector_accumulator_safe) {
      bad = true;
      reject_reason = "lane-mask reduction requires a vector accumulator";
      reject_pc = reduction_update_idx;
    }
    if (!bad) {
      for (int v = 0; v < f->next_value && !bad; ++v) {
        if (!vec[v])
          continue;
        for (size_t u = uses.offsets[v]; u < uses.offsets[v + 1]; ++u) {
          size_t user = uses.users[u];
          bool skip_vec_extra = false;
          for (size_t e = 0; e < extra_phi_count; ++e)
            if (extra_phis[e].vec_arith &&
                ((v == extra_phis[e].phi_dst &&
                  user == extra_phis[e].update_idx) ||
                 user == extra_phis[e].phi_idx)) {
              skip_vec_extra = true;
              break;
            }
          if (skip_vec_extra)
            continue;
          if (!use_allowed(f, &cfg, defs, scalar_value_count, in_loop, vec,
                           vmask, rewrite, use_iv_vec, broadcast_value, user,
                           reduction_update_idx, reduction_cmp_idx,
                           reduction_kind, reduction_term, &indexed)) {
            bad = true;
            reject_reason =
                "vector value has an unsupported scalar/out-of-loop consumer";
            reject_pc = user;
            break;
          }
        }
      }
    }
    /*
     * A scalar value computed per original iteration must not escape the loop;
     * halving its dynamic execution count would otherwise change observable
     * results even if the memory stream itself vectorizes.
     */
    if (!bad) {
      for (size_t i = head_idx + 1; i < back && !bad; ++i) {
        if (!in_loop[cfg.inst_block[i]])
          continue;
        int v = f->data[i].dst;
        if (v < 0 || v == iv || v == update_v || v == control->a ||
            v == reduction_phi_dst || v == reduction_term ||
            (v < f->next_value && vec[v]))
          continue;
        for (size_t u = uses.offsets[v]; u < uses.offsets[v + 1]; ++u) {
          size_t user = uses.users[u];
          if (user >= f->len || !in_loop[cfg.inst_block[user]]) {
            bad = true;
            reject_reason = "scalar per-iteration value escapes the loop";
            reject_pc = user;
            break;
          }
        }
      }
    }
    /*
     * The loop counter's update (`i + 1`) becomes `i + vf`. Any other reader
     * of that value (the same sum used as an `a[i + 1]` index, because the
     * two were merged) would silently read `i + vf`, so only readers that
     * are rewritten for the vector form may remain.
     * NYTRIX_NO_VEC_IV_UPDATE_USES=1 skips this check.
     */
    if (!bad && update_v >= 0 && (size_t)update_v < uses.value_count) {
      const char *env_iu = getenv("NYTRIX_NO_VEC_IV_UPDATE_USES");
      if (!(env_iu && *env_iu && strcmp(env_iu, "0") != 0)) {
        for (size_t u = uses.offsets[update_v]; u < uses.offsets[update_v + 1];
             ++u) {
          size_t user = uses.users[u];
          if (user >= f->len || !in_loop[cfg.inst_block[user]] ||
              f->data[user].op == NYIR_PHI || user == reduction_cmp_idx ||
              (user < f->len && use_iv_vec[user]))
            continue;
          const nyr_inst_t *ui = &f->data[user];
          /*
           * The loop-control compare reads the updated counter by design.
           */
          if (ui->op == NYIR_CMP_I64 && control && ui->dst == control->a)
            continue;
          bad = true;
          reject_reason = "induction update is also read by the loop body";
          reject_pc = user;
          break;
        }
      }
    }
    int invariant_reduction_term = -1;
    size_t drop_reduction_add = SIZE_MAX;
    if (!bad && reduction_kind == VEC_RED_ADD && vector_accumulator_safe &&
        !is_var_trip && fixed_trip % vf == 0 && reduction_term >= 0 &&
        ((size_t)reduction_term >= scalar_value_count ||
         !vmask[reduction_term]) &&
        defs[reduction_term] >= 0 &&
        uses.offsets[reduction_term + 1] == uses.offsets[reduction_term] + 1 &&
        uses.users[uses.offsets[reduction_term]] == reduction_update_idx) {
      size_t pc = (size_t)defs[reduction_term];
      const nyr_inst_t *add = &f->data[pc];
      const nyr_inst_t *sum = &f->data[reduction_update_idx];
      /*
       * In a tail-free wrapping sum, (value + invariant) contributes the
       * invariant exactly trip times. Remove only a private, widened add.
       */
      if (rewrite[pc] && add->op == NYIR_ADD_I64 &&
          add->scalar_class == NYIR_SCALAR_I64_RAW &&
          sum->scalar_class == NYIR_SCALAR_I64_RAW &&
          !((add->flags | sum->flags) & NYIR_INST_F_NARROW32) && add->a >= 0 &&
          (size_t)add->a < scalar_value_count && add->b >= 0 &&
          (size_t)add->b < scalar_value_count && vec[add->a] != vec[add->b]) {
        int varying = vec[add->a] ? add->a : add->b;
        int invariant = vec[add->a] ? add->b : add->a;
        if (defs[invariant] >= 0) {
          size_t def_block = cfg.inst_block[(size_t)defs[invariant]];
          if (!in_loop[def_block] &&
              nyr_cfg_dominates(&cfg, def_block, header)) {
            invariant_reduction_term = invariant;
            reduction_term = varying;
            drop_reduction_add = pc;
            if (uses.offsets[invariant + 1] == uses.offsets[invariant] + 1)
              broadcast_value[invariant] = false;
          }
        }
      }
    }
    nyr_use_def_free(&uses);
    /*
     * Preserve scalar forwarding across short copies between stack objects.
     * Full unrolling exposes each slot to memory SSA and machine lowering.
     * A packed load/store pair would keep the slots materialized in memory.
     */
    if (!bad && !is_var_trip && fixed_trip <= 4 && vec_ops == 0 &&
        vec_loads == 1 && vec_stores == 1 && seen_count == 2) {
      int src = seen_roots[0].access.root;
      int dst = seen_roots[1].access.root;
      if (src >= 0 && dst >= 0 && defs[src] >= 0 && defs[dst] >= 0 &&
          f->data[(size_t)defs[src]].op == NYIR_ALLOCA &&
          f->data[(size_t)defs[dst]].op == NYIR_ALLOCA) {
        bad = true;
        reject_reason = "short stack copy can forward scalar slots after unrolling";
        reject_pc = head_idx;
      }
    }
    bool pure_vec_reduction =
        vec_stores == 0 && vec_loads == 0 && reduction_kind != VEC_RED_NONE &&
        vector_accumulator_safe && vec_ops >= 3 &&
        estimated_trip >= (uint64_t)vf * 4u;
    if (bad || (vec_stores == 0 && vec_loads == 0 && !pure_vec_reduction) ||
        !vectorization_profitable(vec_loads, vec_stores, vec_ops,
                                  indexed.valid ? 1u : 0u, vf,
                                  is_var_trip, estimated_trip)) {
      f->vectorize_rejected_loops++;
      if (bad)
        nyr_vector_trace(
            f, reject_pc, "reject",
            reject_reason ? reject_reason : "legality check failed", vf);
      else if (vec_stores == 0 && vec_loads == 0)
        nyr_vector_trace(f, head_idx, "reject",
                         "loop has no vectorizable memory stream", vf);
      else {
        if (vec_stores || vec_loads) {
          uint64_t vector_cost = vectorization_cost(
              vec_loads, vec_stores, vec_ops, indexed.valid ? 1u : 0u, vf,
              is_var_trip, estimated_trip);
          uint64_t body_cost =
              (uint64_t)(vec_loads + vec_stores) * 2u + vec_ops + 2u;
          uint64_t scalar_cost =
              body_cost && estimated_trip <= UINT64_MAX / body_cost
                  ? estimated_trip * body_cost
                  : UINT64_MAX;
          if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
            ny_dbg_heuristic_event(
                "LOOP_VECTORIZE",
                "cost model pc=%zu decision=reject trip=%llu vf=%d variable=%s "
                "streams=%zu load/%zu store ops=%zu scalar-cost=%llu "
                "vector-cost=%llu",
                head_idx, (unsigned long long)estimated_trip, vf,
                is_var_trip ? "yes" : "no", vec_loads, vec_stores, vec_ops,
                (unsigned long long)scalar_cost,
                (unsigned long long)vector_cost);
        }
        nyr_vector_trace(f, head_idx, "reject", "cost model predicts no saving",
                         vf);
      }
      free(vec);
      free(rewrite);
      free(use_iv_vec);
      free(broadcast_value);
      free(broadcast_map);
      free(in_loop);
      continue;
    }
    if (ny_dbg_is_enabled(NY_DBG_HEURISTIC)) {
      uint64_t vector_cost = vectorization_cost(
          vec_loads, vec_stores, vec_ops, indexed.valid ? 1u : 0u, vf,
          is_var_trip, estimated_trip);
      uint64_t body_cost =
          (uint64_t)(vec_loads + vec_stores) * 2u + vec_ops + 2u;
      uint64_t scalar_cost =
          body_cost && estimated_trip <= UINT64_MAX / body_cost
              ? estimated_trip * body_cost
              : UINT64_MAX;
      ny_dbg_heuristic_event(
          "LOOP_VECTORIZE",
          "cost model decision=accept pc=%zu trip=%llu vf=%d variable=%s "
          "streams=%zu load/%zu store ops=%zu scalar-cost=%llu "
          "vector-cost=%llu saving=%llu",
          head_idx, (unsigned long long)estimated_trip, vf,
          is_var_trip ? "yes" : "no", vec_loads, vec_stores, vec_ops,
          (unsigned long long)scalar_cost, (unsigned long long)vector_cost,
          (unsigned long long)(scalar_cost >= vector_cost
                                   ? scalar_cost - vector_cost
                                   : 0));
    }
    nyr_vector_trace(f, head_idx, "accept", "legal and profitable", vf);
    size_t broadcast_preheader = SIZE_MAX;
    size_t broadcast_count = 0;
    for (size_t v = 0; v < scalar_value_count; ++v)
      broadcast_count += broadcast_value[v];
    /*
     * A splat inserted in the unique predecessor does not create a PHI
     * edge. An unlabeled entry block is a valid insertion point; only new
     * vector recurrence PHIs require a named predecessor.
     */
    if ((broadcast_count || vec_arith_count || need_iv_vec) &&
        (!unique_loop_preheader(&cfg, in_loop, header, &broadcast_preheader) ||
         ((vec_arith_count || need_iv_vec) &&
          cfg.block_label[broadcast_preheader] < 0))) {
      free(vec);
      free(rewrite);
      free(use_iv_vec);
      free(broadcast_value);
      free(broadcast_map);
      free(in_loop);
      continue;
    }
    if (vec_arith_count || need_iv_vec) {
      int64_t ph_lbl = cfg.block_label[broadcast_preheader];
      bool pre_ok = true;
      for (size_t e = 0; e < extra_phi_count; ++e)
        if (extra_phis[e].vec_arith && extra_phis[e].preheader_label != ph_lbl)
          pre_ok = false;
      if (need_iv_vec && init_unknown &&
          value_defined_in_loop(f, defs, &cfg, in_loop, init_v))
        pre_ok = false;
      if (!pre_ok) {
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        continue;
      }
    }
    /*
     * Save the scalar body before widening it when a runtime tail is needed.
     * Fixed-trip tails are admitted only after the selected VF is known.
     */
    nyr_inst_t *saved_body = NULL;
    int saved_count = 0;
    int64_t dispatch_label = -1;
    int64_t scalar_label = -1;
    int64_t scalar_latch_label = -1;
    int64_t exit_label = -1;
    size_t preheader_insert_at = SIZE_MAX;
    int vec_end_v = -1;
    int tail_acc_v = -1;
    int tail_iv_v = -1;
    int vector_unroll_factor = 1;
    bool vector_accumulator = false;
    bool unroll_reduction = !vector_accumulator_safe && !is_var_trip &&
                            reduction_phi_dst >= 0 &&
                            reduction_kind == VEC_RED_ADD &&
                            extra_phi_count == 0 &&
                            (!need_iv_vec ||
                             fixed_trip % (int64_t)(2 * vf) == 0) &&
                            reduction_update_idx < update_idx &&
                            fixed_trip >= (int64_t)(4 * vf);
    bool unroll_fixed_body = !is_var_trip && fixed_trip >= (int64_t)(2 * vf) &&
                             reduction_phi_dst < 0 && extra_phi_count == 0 &&
                             !need_iv_vec;
    bool unroll_var_body = is_var_trip && reduction_phi_dst < 0 &&
                           extra_phi_count == 0 && !need_iv_vec &&
                           vec_ops <= 4;
    bool unroll_accumulator = vector_accumulator_safe && extra_phi_count == 0 &&
                              !need_iv_vec && reduction_kind == VEC_RED_ADD &&
                              reduction_update_idx < update_idx &&
                              fixed_trip >= 8 * vf && vec_ops <= 4;
    /*
     * A longer sum body still pays for one extra copy when the trip count
     * splits evenly; 2x keeps the added register pressure small.
     */
    bool unroll_wide_sum =
        !lv_unroll_wide_sum_disabled() && vector_accumulator_safe &&
        extra_phi_count == 0 && !need_iv_vec && !need_iv_vec_plus1 &&
        reduction_kind == VEC_RED_ADD &&
        reduction_update_idx >= cfg.block_start[latch] &&
        reduction_update_idx < update_idx && fixed_trip >= 8 * vf &&
        fixed_trip % (2 * vf) == 0 && vec_ops > 4 && vec_ops <= 16;
    /*
     * Keep multi-store vector bodies looped: cloning currently drops later
     * store streams, which changes program data.
     */
    if (vec_stores <= 1 &&
        (unroll_fixed_body || unroll_var_body || unroll_reduction ||
         unroll_accumulator || unroll_wide_sum) &&
        body_target == latch &&
        vector_unroll_shape(f, &cfg, latch, update_idx)) {
      uint64_t chunks = unroll_var_body
                            ? 4
                            : (unroll_reduction
                                   ? estimated_trip / (uint64_t)vf
                                   : (uint64_t)fixed_trip / (uint64_t)vf);
      size_t body_inst_count = cfg.block_end[latch] - cfg.block_start[latch];
      if (chunks >= 2) {
        /*
         * Only clone small vector bodies: register pressure grows with the
         * number of simultaneously live vector results, and an extra copy of
         * a dense body can turn loop overhead savings into spills. Chain
         * each cloned reduction to the preceding chunk, leaving the
         * horizontal reduction at the exit when using a vector accumulator.
         * The scalar-tail bound rounds by a bit mask, so vector_step must
         * remain a power of two.
         * Variable-trip loops keep two chunks to limit register pressure.
         */
        uint64_t factor = 2;
        /*
         * A short fixed-trip body (one 32-lane matrix row, say) unrolls
         * completely, as LLVM does: with displacement-folded addresses
         * (addr_const_sink / addr_disp_split) every chunk shares one base,
         * so no loop overhead is left per row. Power-of-two chunk counts
         * keep vector_step a power of two for the tail mask.
         * NYTRIX_NO_FULL_VECTOR_UNROLL=1 restores the 2x factor.
         */
        static int no_full_unroll = -1;
        if (no_full_unroll < 0) {
          const char *env = getenv("NYTRIX_NO_FULL_VECTOR_UNROLL");
          no_full_unroll = env && *env && strcmp(env, "0") != 0;
        }
        if (!no_full_unroll && unroll_fixed_body && !unroll_reduction &&
            !unroll_accumulator && vec_ops <= 4 && chunks <= 8 &&
            (chunks & (chunks - 1)) == 0 && body_inst_count * chunks <= 256)
          factor = chunks;
        else if (unroll_fixed_body && !unroll_reduction &&
                 !unroll_accumulator && chunks >= 4 && vf >= 4 &&
                 vec_ops <= 2 && body_inst_count <= 24)
          factor = 4;
        if (unroll_accumulator) {
          /*
           * Keep the vector PHI live only in loops with no scalar tail.
           */
          factor = fixed_trip % (4 * vf) == 0   ? 4
                   : fixed_trip % (2 * vf) == 0 ? 2
                                                : 1;
        } else if (unroll_wide_sum) {
          factor = 2;
        }
        if ((unroll_reduction || unroll_wide_sum || vec_ops <= 4) &&
            body_inst_count <= 2048 / (size_t)factor)
          vector_unroll_factor = (int)factor;
      }
    }
    int vector_step = vector_unroll_factor * vf;
    bool needs_scalar_tail =
        is_var_trip || ((uint64_t)fixed_trip % (uint64_t)vector_step != 0);
    /*
     * The scalar tail restarts only the induction variable and the reduction.
     * Any other loop PHI (a strength-reduced address, a second counter) would
     * stay at its vector-exit value for every tail iteration.
     */
    if (needs_scalar_tail &&
        (extra_phi_count > 0 || vec_arith_count > 0 || need_iv_vec ||
         is_minmax_red)) {
      f->vectorize_rejected_loops++;
      nyr_vector_trace(f, head_idx, "reject",
                       "scalar tail unsupported with vector-IV or min/max", vf);
      free(vec);
      free(rewrite);
      free(use_iv_vec);
      free(broadcast_value);
      free(broadcast_map);
      free(in_loop);
      continue;
    }
    vector_accumulator = vector_accumulator_safe;
    int vector_acc_phi = -1;
    int vector_acc_update = -1;
    int vector_acc_result = -1;
    if (vector_accumulator) {
      vector_acc_phi = f->next_value++;
      vector_acc_update = f->next_value++;
      vector_acc_result = f->next_value++;
    }
    if (needs_scalar_tail) {
      size_t preheader = SIZE_MAX;
      if (!unique_loop_preheader(&cfg, in_loop, header, &preheader) ||
          !fresh_labels(f, &dispatch_label, &scalar_label,
                        &scalar_latch_label)) {
        f->vectorize_rejected_loops++;
        nyr_vector_trace(
            f, head_idx, "reject",
            "scalar-tail loop needs a unique preheader and fresh labels", vf);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        continue;
      }
      preheader_insert_at = block_insert_before_terminator(f, &cfg, preheader);
      saved_count =
          save_loop_body(f, &cfg, in_loop, head_idx, back, phi_idx, update_idx,
                         cmp_idx, control_idx, &saved_body);
      if (saved_count < 0) {
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }

      /*
       * Resolve the original scalar exit while CFG instruction indices are
       * still valid.  Later broadcast/IV insertions shift the instruction
       * array, so consulting cfg.block_start/end after mutation is unsafe.
       */
      size_t false_block = SIZE_MAX;
      for (size_t e = cfg.succ_offsets[header];
           e < cfg.succ_offsets[header + 1]; ++e) {
        size_t succ = cfg.succ_blocks[e];
        if (succ != body_target) {
          false_block = succ;
          break;
        }
      }
      if (false_block < cfg.block_count) {
        if (cfg.block_label[false_block] >= 0) {
          exit_label = cfg.block_label[false_block];
        } else {
          size_t start = cfg.block_start[false_block];
          size_t end = cfg.block_end[false_block];
          while (end > start && f->data[end - 1].op == NYIR_NOP)
            --end;
          if (end == start + 1 && f->data[start].op == NYIR_BR)
            exit_label = f->data[start].imm;
        }
      }
      if (exit_label < 0) {
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        continue;
      }
      if (reduction_phi_dst >= 0) {
        /*
         * The tail accumulator directly dominates the original exit only when
         * the loop header was its sole predecessor. More complex join exits
         * need an explicit exit PHI and remain scalar for now.
         */
        if (false_block >= cfg.block_count ||
            cfg.pred_offsets[false_block + 1] - cfg.pred_offsets[false_block] !=
                1) {
          free(saved_body);
          free(vec);
          free(rewrite);
          free(use_iv_vec);
          free(broadcast_value);
          free(broadcast_map);
          free(in_loop);
          f->vectorize_rejected_loops++;
          nyr_vector_trace(
              f, head_idx, "reject",
              "scalar-tail reduction exit is not single-predecessor", vf);
          continue;
        }
        tail_acc_v = f->next_value++;
        replace_uses_outside_loop(f, &cfg, in_loop, reduction_phi_dst,
                                  tail_acc_v);
      }
      /*
       * Uses of the induction variable after the loop must see where the
       * scalar tail stopped, not where the vector loop did.
       */
      if (value_used_outside_loop(f, &cfg, in_loop, iv)) {
        if (false_block >= cfg.block_count ||
            cfg.pred_offsets[false_block + 1] - cfg.pred_offsets[false_block] !=
                1) {
          free(saved_body);
          free(vec);
          free(rewrite);
          free(use_iv_vec);
          free(broadcast_value);
          free(broadcast_map);
          free(in_loop);
          f->vectorize_rejected_loops++;
          nyr_vector_trace(f, head_idx, "reject",
                           "scalar-tail induction exit is not "
                           "single-predecessor",
                           vf);
          continue;
        }
        tail_iv_v = f->next_value++;
        replace_uses_outside_loop(f, &cfg, in_loop, iv, tail_iv_v);
      }
    }

    int bcast_zero_i64 = -1;
    for (size_t v = 0; v < scalar_value_count; ++v) {
      if (!broadcast_value[v])
        continue;
      if (!lv_dedup_const_bcast_disabled()) {
        nyr_op_t op = NYIR_NOP;
        int64_t imm = 0;
        if (lv_const_bcast_key(f, defs, scalar_value_count, (int)v, &op,
                               &imm)) {
          int reuse = -1;
          for (size_t u = 0; u < v; ++u) {
            nyr_op_t uop = NYIR_NOP;
            int64_t uimm = 0;
            if (broadcast_map[u] >= 0 &&
                lv_const_bcast_key(f, defs, scalar_value_count, (int)u, &uop,
                                   &uimm) &&
                uop == op && uimm == imm) {
              reuse = broadcast_map[u];
              break;
            }
          }
          if (reuse >= 0) {
            broadcast_map[v] = reuse;
            continue;
          }
        }
      }
      broadcast_map[v] = f->next_value++;
      if (!is_f64 && vf == 4 && !lv_dedup_const_bcast_disabled() &&
          bcast_zero_i64 < 0) {
        nyr_op_t op = NYIR_NOP;
        int64_t imm = 0;
        if (lv_const_bcast_key(f, defs, scalar_value_count, (int)v, &op,
                               &imm) &&
            op == NYIR_CONST_I64 && imm == 0)
          bcast_zero_i64 = broadcast_map[v];
      }
    }
    for (size_t e = 0; e < extra_phi_count; ++e) {
      if (!extra_phis[e].vec_arith)
        continue;
      extra_phis[e].init_v = f->next_value++;
      extra_phis[e].step4_v = f->next_value++;
    }
    int iv_vec_phi = -1, iv_vec_next = -1, iv_vec_init = -1, iv_step4_v = -1;
    int iv_vec_plus1 = -1;
    if (need_iv_vec) {
      iv_vec_phi = f->next_value++;
      iv_vec_next = f->next_value++;
      iv_vec_init = f->next_value++;
      iv_step4_v = f->next_value++;
      if (need_iv_vec_plus1)
        iv_vec_plus1 = f->next_value++;
    }

    bool *sar_logical = calloc(back - head_idx, sizeof(bool));
    uint8_t *mul_kind = vf == 4 ? calloc(back - head_idx, sizeof(uint8_t)) : NULL;
    bool *convert_u52 =
        converts_lanes ? calloc(back - head_idx, sizeof(bool)) : NULL;
    bool *convert_i32 =
        converts_lanes ? calloc(back - head_idx, sizeof(bool)) : NULL;
    if (sar_logical || mul_kind || convert_u52 || convert_i32) {
      for (size_t i = head_idx + 1; i < back; ++i) {
        if (!in_loop[cfg.inst_block[i]] || !rewrite[i])
          continue;
        const nyr_inst_t *orig = &f->data[i];
        if (sar_logical && orig->op == NYIR_SAR_I64 &&
            vec_value_nonnegative(f, defs, scalar_value_count, orig->a, 0,
                                  NULL))
          sar_logical[i - head_idx] = true;
        if (mul_kind && orig->op == NYIR_MUL_I64) {
          if (lv_value_is_i32(f, defs, orig->a, 0) &&
              lv_value_is_i32(f, defs, orig->b, 0))
            mul_kind[i - head_idx] = 2;
          else if (lv_value_is_u32(f, defs, orig->a, 0) &&
                   lv_value_is_u32(f, defs, orig->b, 0))
            mul_kind[i - head_idx] = 1;
          else {
            /*
             * Range facts on the definition do not always include the
             * dominating loop guard. Prove the original scalar operands at
             * this use before rewriting any values into vector lanes.
             */
            nyr_range_t a = {0}, b = {0};
            int64_t trip = !is_var_trip && !init_unknown ? fixed_trip : 0;
            bool have_a = value_range_under_guards(
                f, defs, &cfg, i, orig->a, iv, init, trip, 0, &a);
            bool have_b = value_range_under_guards(
                f, defs, &cfg, i, orig->b, iv, init, trip, 0, &b);
            if (have_a && have_b &&
                a.has_min && a.has_max && b.has_min && b.has_max) {
              if (a.min >= INT32_MIN && a.max <= INT32_MAX &&
                  b.min >= INT32_MIN && b.max <= INT32_MAX)
                mul_kind[i - head_idx] = 2;
              else if (a.min >= 0 && b.min >= 0 &&
                       (uint64_t)a.max <= UINT32_MAX &&
                       (uint64_t)b.max <= UINT32_MAX)
                mul_kind[i - head_idx] = 1;
            }
          }
        }
        if ((convert_u52 || convert_i32) && orig->op == NYIR_I64_TO_F64) {
          nyr_range_t r = {0};
          if (value_range_under_guards(
                  f, defs, &cfg, i, orig->a, iv, init,
                  !is_var_trip && !init_unknown ? fixed_trip : 0, 0, &r) &&
              r.has_min && r.has_max) {
            if (convert_i32 && r.min >= INT32_MIN && r.max <= INT32_MAX)
              convert_i32[i - head_idx] = true;
            else if (convert_u52 && r.min >= 0 && r.max < (INT64_C(1) << 52))
              convert_u52[i - head_idx] = true;
          }
        }
      }
    }

    typedef struct {
      int dst;
      int x;
      int q_v;
      int p_v;
      int bcast_d;
      int64_t div_c;
    } lv_mod_expand_t;
    lv_mod_expand_t mod_expands[16];
    size_t mod_expand_count = 0;
    for (size_t i = head_idx + 1; i < back; ++i) {
      if (!in_loop[cfg.inst_block[i]])
        continue;
      nyr_inst_t *in = &f->data[i];
      bool indexed_address = false;
      for (size_t k = 0; indexed.valid && k < indexed.address_len; ++k)
        if (indexed.address_chain[k] == i) {
          indexed_address = true;
          break;
        }
      if (indexed_address) {
        /*
         * The complete single-use scalar address chain is dead. Leaving it
         * behind would feed a packed offset to a scalar pointer ADD.
         */
        nyr_inst_discard(in);
        continue;
      }
      if (i == reduction_cmp_idx && is_minmax_red && vector_accumulator) {
        int lhs_term = reduction_term;
        if (use_iv_vec && use_iv_vec[i] && lhs_term >= 0 &&
            vec_resolve_copy(f, defs, scalar_value_count, lhs_term) == iv)
          lhs_term = iv_vec_phi;
        in->op = NYIR_VEC8_CMP_I64;
        in->cmp =
            reduction_kind == VEC_RED_SMAX ? NYIR_CMP_GT : NYIR_CMP_LT;
        in->a = lhs_term;
        in->b = vector_acc_phi;
        in->c = in->d = in->e = in->f = -1;
        in->flags = 0;
        in->effects = nyr_inst_effects(in);
        nyr_clear_derived_facts(in);
        continue;
      }
      if (i == reduction_update_idx) {
        if (vector_accumulator && is_minmax_red) {
          in->op = NYIR_VEC8_SELECT_I64;
          in->dst = vector_acc_update;
          in->a = reduction_cmp_dst;
          in->b = reduction_term;
          in->c = vector_acc_phi;
          in->d = in->e = in->f = -1;
          in->flags = 0;
          in->effects = nyr_inst_effects(in);
          nyr_clear_derived_facts(in);
          continue;
        }
        if (vector_accumulator) {
          bool mask_term = reduction_term >= 0 &&
                           (size_t)reduction_term < scalar_value_count &&
                           vmask[reduction_term];
          in->op = mask_term ? NYIR_VEC8_SUB_I64
                             : (vf == 4 ? NYIR_VEC8_ADD_I64
                                        : NYIR_VEC4_ADD_I64);
          in->dst = vector_acc_update;
          in->a = vector_acc_phi;
          in->b = reduction_term;
          in->c = in->d = in->e = in->f = -1;
          in->flags = 0;
          in->effects = nyr_inst_effects(in);
          nyr_clear_derived_facts(in);
          continue;
        }
        in->op = reduction_f64 ? NYIR_VEC4_REDUCE_ADD_F64
                               : (vf == 4 ? NYIR_VEC8_REDUCE_ADD_I64
                                          : NYIR_VEC4_REDUCE_ADD_I64);
        in->a = reduction_phi_dst;
        in->b = reduction_term;
        in->c = in->d = in->e = in->f = -1;
        in->flags = 0;
        in->effects = nyr_inst_effects(in);
        nyr_clear_derived_facts(in);
        continue;
      }
      bool handled_extra_arith = false;
      for (size_t e = 0; e < extra_phi_count; ++e) {
        if (extra_phis[e].vec_arith && i == extra_phis[e].update_idx) {
          in->op = NYIR_VEC8_ADD_I64;
          in->a = extra_phis[e].phi_dst;
          in->b = extra_phis[e].step4_v;
          in->c = in->d = in->e = in->f = -1;
          in->flags = 0;
          in->effects = nyr_inst_effects(in);
          nyr_clear_derived_facts(in);
          handled_extra_arith = true;
          break;
        }
      }
      if (handled_extra_arith)
        continue;
      if (!rewrite[i])
        continue;
      if (i == drop_reduction_add) {
        nyr_inst_discard(in);
        continue;
      }
      if (use_iv_vec && use_iv_vec[i]) {
        int ra = in->a >= 0
                     ? vec_resolve_copy(f, defs, scalar_value_count, in->a)
                     : -1;
        int rb = in->b >= 0
                     ? vec_resolve_copy(f, defs, scalar_value_count, in->b)
                     : -1;
        if (ra == iv)
          in->a = iv_vec_phi;
        else if (update_v >= 0 && ra == update_v && iv_vec_plus1 >= 0)
          in->a = iv_vec_plus1;
        if (rb == iv)
          in->b = iv_vec_phi;
        else if (update_v >= 0 && rb == update_v && iv_vec_plus1 >= 0)
          in->b = iv_vec_plus1;
        if (in->op == NYIR_STORE_I64 && in->c >= 0) {
          int rc = vec_resolve_copy(f, defs, scalar_value_count, in->c);
          if (rc == iv)
            in->c = iv_vec_phi;
          else if (update_v >= 0 && rc == update_v && iv_vec_plus1 >= 0)
            in->c = iv_vec_plus1;
        }
      }
      if (in->op == NYIR_BOUNDS_CHECK) {
        nyr_inst_discard(in);
      } else if (indexed.valid && i == indexed.load_pc) {
        /*
         * A gather consumes four byte offsets but one scalar allocation
         * base. Do not vectorize the pointer or interpret it as a contiguous
         * load. Its four addresses were proven live and in bounds above.
         */
        int offset_root = vec_resolve_copy(f, defs, scalar_value_count,
                                           indexed.offset);
        in->op = NYIR_VEC8_GATHER_I64;
        in->a = indexed.base;
        in->b = offset_root == iv ? iv_vec_phi : indexed.offset;
        in->c = in->d = in->e = in->f = -1;
        in->flags = 0;
        in->effects = nyr_inst_effects(in);
        nyr_clear_derived_facts(in);
      } else if (in->op == NYIR_LOAD_I64) {
        in->op = is_f64 && in->scalar_class != NYIR_SCALAR_F64
                     ? NYIR_VEC8_LOAD_I64
                     : vload_op;
        in->effects = nyr_inst_effects(in);
        nyr_clear_derived_facts(in);
      } else if (in->op == NYIR_COPY) {
        /*
         * Vector copies keep the same opcode; the type map carries the
         * widened value class from the defining vector operation.
         */
        nyr_clear_derived_facts(in);
      } else if (in->op == NYIR_STORE_I64) {
        in->op = vstore_op;
        if (in->c >= 0 && (size_t)in->c < scalar_value_count &&
            broadcast_map[in->c] >= 0)
          in->c = broadcast_map[in->c];
        in->b = in->c;
        in->c = -1;
        in->effects = nyr_inst_effects(in);
        nyr_clear_derived_facts(in);
      } else if (in->op == NYIR_SHL_I64 || in->op == NYIR_SAR_I64) {
        int64_t k = 0;
        (void)nyr_const_i64(f, defs, in->b, &k);
        if (in->op == NYIR_SHL_I64)
          in->op = NYIR_VEC8_SHL_I64;
        else if (sar_logical && sar_logical[i - head_idx])
          in->op = NYIR_VEC8_SHR_I64;
        else
          in->op = NYIR_VEC8_SAR_I64;
        in->imm = k;
        in->b = -1;
        in->flags = 0;
        in->effects = nyr_inst_effects(in);
        nyr_clear_derived_facts(in);
      } else if (in->op == NYIR_CMP_I64) {
        if (in->a >= 0 && (size_t)in->a < scalar_value_count &&
            broadcast_map[in->a] >= 0)
          in->a = broadcast_map[in->a];
        if (in->b >= 0 && (size_t)in->b < scalar_value_count &&
            broadcast_map[in->b] >= 0)
          in->b = broadcast_map[in->b];
        in->op = NYIR_VEC8_CMP_I64;
        in->flags = 0;
        in->effects = nyr_inst_effects(in);
        nyr_clear_derived_facts(in);
      } else if (in->op == NYIR_SELECT_I64) {
        if (in->a >= 0 && (size_t)in->a < scalar_value_count &&
            broadcast_map[in->a] >= 0)
          in->a = broadcast_map[in->a];
        if (in->b >= 0 && (size_t)in->b < scalar_value_count &&
            broadcast_map[in->b] >= 0)
          in->b = broadcast_map[in->b];
        if (in->c >= 0 && (size_t)in->c < scalar_value_count &&
            broadcast_map[in->c] >= 0)
          in->c = broadcast_map[in->c];
        in->op = NYIR_VEC8_SELECT_I64;
        in->flags = 0;
        in->effects = nyr_inst_effects(in);
        nyr_clear_derived_facts(in);
      } else if (in->op == NYIR_I64_TO_F64) {
        in->op = NYIR_VEC4_I64_TO_F64;
        in->imm = convert_i32 && convert_i32[i - head_idx]
                      ? 2
                      : (convert_u52 && convert_u52[i - head_idx]);
        in->flags = 0;
        in->effects = nyr_inst_effects(in);
        nyr_clear_derived_facts(in);
      } else if (in->op == NYIR_DIV_I64) {
        int64_t div_c = 0;
        (void)nyr_const_i64(f, defs, in->b, &div_c);
        if (div_c == 1) {
          in->op = NYIR_COPY;
        } else {
          in->op = NYIR_VEC8_DIV_CONST_I64;
          in->imm = div_c;
        }
        in->b = -1;
        in->c = in->d = in->e = in->f = -1;
        in->flags = 0;
        in->effects = nyr_inst_effects(in);
        nyr_clear_derived_facts(in);
      } else if (in->op == NYIR_MOD_I64) {
        int64_t mod_c = 0;
        (void)nyr_const_i64(f, defs, in->b, &mod_c);
        if (mod_c == 1) {
          in->op = NYIR_VEC8_SUB_I64;
          in->b = in->a;
        } else if (mod_expand_count <
                       sizeof(mod_expands) / sizeof(mod_expands[0]) &&
                   in->b >= 0 && (size_t)in->b < scalar_value_count &&
                   broadcast_map[in->b] >= 0) {
          int q_v = f->next_value++;
          int p_v = f->next_value++;
          mod_expands[mod_expand_count++] = (lv_mod_expand_t){
              .dst = in->dst,
              .x = in->a,
              .q_v = q_v,
              .p_v = p_v,
              .bcast_d = broadcast_map[in->b],
              .div_c = mod_c};
          in->op = NYIR_VEC8_SUB_I64;
          in->b = p_v;
        }
        in->imm = 0;
        in->c = in->d = in->e = in->f = -1;
        in->flags = 0;
        in->effects = nyr_inst_effects(in);
        nyr_clear_derived_facts(in);
      } else {
        bool ma = in->a >= 0 && (size_t)in->a < scalar_value_count &&
                  vmask[in->a];
        bool mb = in->b >= 0 && (size_t)in->b < scalar_value_count &&
                  vmask[in->b];
        if (in->a >= 0 && (size_t)in->a < scalar_value_count &&
            broadcast_map[in->a] >= 0)
          in->a = broadcast_map[in->a];
        if (in->b >= 0 && (size_t)in->b < scalar_value_count &&
            broadcast_map[in->b] >= 0)
          in->b = broadcast_map[in->b];
        if (in->op == NYIR_ADD_I64 && ma != mb) {
          if (ma) {
            int tmp = in->a;
            in->a = in->b;
            in->b = tmp;
          }
          in->op = NYIR_VEC8_SUB_I64;
        } else if (in->op == NYIR_SUB_I64 && mb && !ma) {
          in->op = NYIR_VEC8_ADD_I64;
        } else if (op_is_vec_f64_bin(in->op)) {
          in->op = vec_f64_bin(in->op);
        } else {
          in->op = vec_i64_bin(in->op, vf);
        }
        in->flags = 0;
        in->effects = nyr_inst_effects(in);
        nyr_clear_derived_facts(in);
        if (in->op == NYIR_VEC8_MUL_I64 && mul_kind)
          in->imm = mul_kind[i - head_idx];
      }
    }
    free(mul_kind);
    free(sar_logical);
    free(convert_u52);
    free(convert_i32);

    /*
     * Materialize loop-invariant scalar splats once in the preheader, cloning
     * any in-loop literal first so SET1 never references an un-dominated value.
     */
    size_t ph_insert_at = SIZE_MAX;
    if (broadcast_count > 0 || vec_arith_count > 0 || need_iv_vec)
      ph_insert_at = block_insert_before_terminator(f, &cfg, broadcast_preheader);
    if (broadcast_count > 0) {
      size_t emit_count = 0;
      size_t extra_consts = 0;
      /*
       * Dependency chains of loop-defined broadcast values are collected once,
       * before the preheader grows: instruction indices stay valid only until
       * the block below is shifted, and the count here must equal what the
       * emission loop writes.
       */
      size_t hoist_slots = 0;
      for (size_t v = 0; v < scalar_value_count; ++v)
        if (broadcast_map[v] >= 0 &&
            value_defined_in_loop(f, defs, &cfg, in_loop, (int)v))
          ++hoist_slots;
      size_t(*hoist_chain)[VEC_HOIST_CHAIN_MAX] =
          hoist_slots ? malloc(hoist_slots * sizeof(*hoist_chain)) : NULL;
      size_t *hoist_len = hoist_slots ? calloc(hoist_slots, sizeof(*hoist_len))
                                      : NULL;
      int *hoist_of = hoist_slots
                          ? malloc(scalar_value_count * sizeof(*hoist_of))
                          : NULL;
      if (hoist_slots && (!hoist_chain || !hoist_len || !hoist_of)) {
        free(hoist_chain);
        free(hoist_len);
        free(hoist_of);
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
      size_t next_slot = 0;
      for (size_t v = 0; v < scalar_value_count; ++v) {
        if (hoist_of)
          hoist_of[v] = -1;
        if (broadcast_map[v] < 0 ||
            !value_defined_in_loop(f, defs, &cfg, in_loop, (int)v))
          continue;
        if (!vec_hoist_chain_collect(f, defs, &cfg, in_loop, hoist_load,
                                     (int)v, hoist_chain[next_slot],
                                     &hoist_len[next_slot], 0)) {
          free(hoist_chain);
          free(hoist_len);
          free(hoist_of);
          free(saved_body);
          free(vec);
          free(rewrite);
          free(use_iv_vec);
          free(broadcast_value);
          free(broadcast_map);
          free(in_loop);
          free(defs);
          nyr_cfg_free(&cfg);
          return -1;
        }
        hoist_of[v] = (int)next_slot++;
      }
      for (size_t v = 0; v < scalar_value_count; ++v) {
        if (broadcast_map[v] < 0)
          continue;
        if (!lv_dedup_const_bcast_disabled()) {
          bool dup = false;
          for (size_t u = 0; u < v; ++u)
            if (broadcast_map[u] == broadcast_map[v]) {
              dup = true;
              break;
            }
          if (dup)
            continue;
        }
        ++emit_count;
        if (hoist_of && hoist_of[v] >= 0)
          extra_consts += hoist_len[hoist_of[v]];
      }
      size_t inserted = emit_count + extra_consts;
      size_t at = ph_insert_at;
      if (!nir_ensure_inst_space(f, inserted)) {
        free(hoist_chain);
        free(hoist_len);
        free(hoist_of);
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
      memmove(&f->data[at + inserted], &f->data[at],
              (f->len - at) * sizeof(*f->data));
      size_t w = 0;
      for (size_t v = 0; v < scalar_value_count; ++v) {
        if (broadcast_map[v] < 0)
          continue;
        if (!lv_dedup_const_bcast_disabled()) {
          bool dup = false;
          for (size_t u = 0; u < v; ++u)
            if (broadcast_map[u] == broadcast_map[v]) {
              dup = true;
              break;
            }
          if (dup)
            continue;
        }
        int splat_src = (int)v;
        if (value_defined_in_loop(f, defs, &cfg, in_loop, (int)v)) {
          /*
           * Rebuild the invariant value in the preheader: clone its defining
           * chain in dependency order, renaming each clone's operands to the
           * clones of loop-defined inputs. Chain indices were taken before the
           * block was shifted by the insertion.
           */
          const size_t *chain = hoist_chain[hoist_of[v]];
          size_t chain_len = hoist_len[hoist_of[v]];
          int old_dst[VEC_HOIST_CHAIN_MAX];
          int new_dst[VEC_HOIST_CHAIN_MAX];
          for (size_t k = 0; k < chain_len; ++k) {
            size_t def_idx = chain[k];
            if (def_idx >= at)
              def_idx += inserted;
            nyr_inst_t c = f->data[def_idx];
            old_dst[k] = c.dst;
            for (size_t m = 0; m < k; ++m) {
              if (c.a == old_dst[m])
                c.a = new_dst[m];
              if (c.b == old_dst[m])
                c.b = new_dst[m];
            }
            new_dst[k] = f->next_value++;
            c.dst = new_dst[k];
            c.effects = nyr_inst_effects(&c);
            nyr_clear_derived_facts(&c);
            f->data[at + w++] = c;
          }
          if (chain_len > 0)
            splat_src = new_dst[chain_len - 1];
        }
        f->data[at + w] = (nyr_inst_t){
            .op = broadcast_value[v] == 2 ? NYIR_VEC4_SET1_F64
                         : (vf == 4 ? NYIR_VEC8_SET1_I64 : NYIR_VEC4_SET1_I64),
            .dst = broadcast_map[v],
            .a = splat_src,
            .b = -1,
            .c = -1,
            .d = -1,
            .e = -1,
            .f = -1};
        f->data[at + w].effects = nyr_inst_effects(&f->data[at + w]);
        ++w;
      }
      f->len += inserted;
      lv_shift_tracked_indices(at, inserted, &cmp_idx, &control_idx,
                               &update_idx, &phi_idx,
                               needs_scalar_tail ? &preheader_insert_at : NULL,
                               extra_phis, extra_phi_count);
      ph_insert_at += inserted;
      free(hoist_chain);
      free(hoist_len);
      free(hoist_of);
    }

    for (size_t e = 0; e < extra_phi_count; ++e) {
      if (!extra_phis[e].vec_arith)
        continue;
      size_t ins = 0;
      if (!emit_vec8_iv_init(f, ph_insert_at, extra_phis[e].const_init,
                             extra_phis[e].const_init_val,
                             extra_phis[e].phi_init, extra_phis[e].step,
                             extra_phis[e].init_v, extra_phis[e].step4_v, &ins)) {
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
      lv_shift_tracked_indices(ph_insert_at, ins, &cmp_idx, &control_idx,
                               &update_idx, &phi_idx,
                               needs_scalar_tail ? &preheader_insert_at : NULL,
                               extra_phis, extra_phi_count);
      ph_insert_at += ins;
      nyr_inst_t *ephi = &f->data[extra_phis[e].phi_idx];
      for (size_t k = 0; k < ephi->phi_incoming_len; ++k)
        if (ephi->phi_incoming[k].predecessor_label != latch_label)
          ephi->phi_incoming[k].value = extra_phis[e].init_v;
      nyr_clear_derived_facts(ephi);
    }

    if (need_iv_vec) {
      size_t ins = 0;
      if (!emit_vec8_iv_init(f, ph_insert_at, !init_unknown,
                             init_unknown ? 0 : init, init_v, 1, iv_vec_init,
                             iv_step4_v, &ins)) {
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
      lv_shift_tracked_indices(ph_insert_at, ins, &cmp_idx, &control_idx,
                               &update_idx, &phi_idx,
                               needs_scalar_tail ? &preheader_insert_at : NULL,
                               extra_phis, extra_phi_count);
      ph_insert_at += ins;

      int iv_step1_v = -1;
      if (need_iv_vec_plus1 && iv_vec_plus1 >= 0) {
        if (!nir_ensure_inst_space(f, 2)) {
          free(saved_body);
          free(vec);
          free(rewrite);
          free(use_iv_vec);
          free(broadcast_value);
          free(broadcast_map);
          free(in_loop);
          free(defs);
          nyr_cfg_free(&cfg);
          return -1;
        }
        int iv_one_v = f->next_value++;
        iv_step1_v = f->next_value++;
        memmove(&f->data[ph_insert_at + 2], &f->data[ph_insert_at],
                (f->len - ph_insert_at) * sizeof(*f->data));
        f->data[ph_insert_at] = lv_make_inst(
            NYIR_CONST_I64, iv_one_v, -1, -1, -1, 1, NYIR_CMP_EQ,
            NYIR_SCALAR_I64_RAW);
        f->data[ph_insert_at + 1] = lv_make_inst(
            NYIR_VEC8_SET1_I64, iv_step1_v, iv_one_v, -1, -1, 0, NYIR_CMP_EQ,
            NYIR_SCALAR_UNKNOWN);
        f->len += 2;
        lv_shift_tracked_indices(ph_insert_at, 2, &cmp_idx, &control_idx,
                                 &update_idx, &phi_idx,
                                 needs_scalar_tail ? &preheader_insert_at : NULL,
                                 extra_phis, extra_phi_count);
        ph_insert_at += 2;
      }

      size_t phi_at = phi_idx + 1;
      nyr_inst_t ivp = {.op = NYIR_PHI, .dst = iv_vec_phi};
      ivp.phi_incoming = calloc(2, sizeof(*ivp.phi_incoming));
      if (!ivp.phi_incoming || !nir_ensure_inst_space(f, 1)) {
        free(ivp.phi_incoming);
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
      ivp.phi_incoming_len = 2;
      ivp.phi_incoming[0] = (nyr_phi_incoming_t){
          .predecessor_label = cfg.block_label[broadcast_preheader],
          .value = iv_vec_init};
      ivp.phi_incoming[1] = (nyr_phi_incoming_t){
          .predecessor_label = latch_label, .value = iv_vec_next};
      memmove(&f->data[phi_at + 1], &f->data[phi_at],
              (f->len - phi_at) * sizeof(*f->data));
      f->data[phi_at] = ivp;
      f->len++;
      lv_shift_tracked_indices(phi_at, 1, &cmp_idx, &control_idx, &update_idx,
                               &phi_idx,
                               needs_scalar_tail ? &preheader_insert_at : NULL,
                               extra_phis, extra_phi_count);

      size_t upd_at = update_idx;
      if (!nir_ensure_inst_space(f, 1)) {
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
      memmove(&f->data[upd_at + 1], &f->data[upd_at],
              (f->len - upd_at) * sizeof(*f->data));
      f->data[upd_at] = lv_make_inst(NYIR_VEC8_ADD_I64, iv_vec_next, iv_vec_phi,
                                     iv_step4_v, -1, 0, NYIR_CMP_EQ,
                                     NYIR_SCALAR_UNKNOWN);
      f->len++;
      lv_shift_tracked_indices(upd_at, 1, &cmp_idx, &control_idx, &update_idx,
                               &phi_idx,
                               needs_scalar_tail ? &preheader_insert_at : NULL,
                               extra_phis, extra_phi_count);

      if (need_iv_vec_plus1 && iv_vec_plus1 >= 0 && iv_step1_v >= 0) {
        size_t body_first = SIZE_MAX;
        int64_t body_lbl = cfg.block_label[body_target];
        for (size_t k = phi_at + 1; k < f->len; ++k) {
          if (f->data[k].op == NYIR_LABEL && f->data[k].imm == body_lbl) {
            body_first = k + 1;
            while (body_first < f->len &&
                   (f->data[body_first].op == NYIR_LABEL ||
                    f->data[body_first].op == NYIR_PHI))
              ++body_first;
            break;
          }
        }
        if (body_first == SIZE_MAX || !nir_ensure_inst_space(f, 1)) {
          free(saved_body);
          free(vec);
          free(rewrite);
          free(use_iv_vec);
          free(broadcast_value);
          free(broadcast_map);
          free(in_loop);
          free(defs);
          nyr_cfg_free(&cfg);
          return -1;
        }
        memmove(&f->data[body_first + 1], &f->data[body_first],
                (f->len - body_first) * sizeof(*f->data));
        f->data[body_first] = lv_make_inst(
            NYIR_VEC8_ADD_I64, iv_vec_plus1, iv_vec_phi, iv_step1_v, -1, 0,
            NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
        f->data[body_first].effects = nyr_inst_effects(&f->data[body_first]);
        f->len++;
        lv_shift_tracked_indices(body_first, 1, &cmp_idx, &control_idx,
                                 &update_idx, &phi_idx,
                                 needs_scalar_tail ? &preheader_insert_at
                                                   : NULL,
                                 extra_phis, extra_phi_count);
      }
    }

    for (size_t m = 0; m < mod_expand_count; ++m) {
      size_t at = SIZE_MAX;
      for (size_t k = 0; k < f->len; ++k) {
        if (f->data[k].dst == mod_expands[m].dst) {
          at = k;
          break;
        }
      }
      if (at == SIZE_MAX || !nir_ensure_inst_space(f, 2)) {
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
      memmove(&f->data[at + 2], &f->data[at], (f->len - at) * sizeof(*f->data));
      f->data[at] = lv_make_inst(NYIR_VEC8_DIV_CONST_I64, mod_expands[m].q_v,
                                 mod_expands[m].x, -1, -1, mod_expands[m].div_c,
                                 NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
      f->data[at + 1] = lv_make_inst(NYIR_VEC8_MUL_I64, mod_expands[m].p_v,
                                     mod_expands[m].q_v, mod_expands[m].bcast_d,
                                     -1, 0, NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
      f->len += 2;
      lv_shift_tracked_indices(at, 2, &cmp_idx, &control_idx, &update_idx,
                               &phi_idx,
                               needs_scalar_tail ? &preheader_insert_at : NULL,
                               extra_phis, extra_phi_count);
    }

    size_t vector_clone_count = 0;
    if (vector_unroll_factor > 1) {
      if (!vector_unroll_body(
              f, latch_label, update_idx, iv, vf, vector_unroll_factor,
              vector_accumulator ? vector_acc_phi : reduction_phi_dst,
              vector_accumulator ? vector_acc_update : reduction_update_value,
              vector_accumulator ? &vector_acc_update : NULL,
              need_iv_vec ? iv_vec_phi : -1,
              need_iv_vec ? iv_vec_next : -1,
              &vector_clone_count)) {
        if (nyr_vector_trace_enabled())
          ny_trace_line("VECTORIZE",
                        "vectorize: failed to clone unrolled loop body");
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
      lv_shift_tracked_indices(update_idx, vector_clone_count, &cmp_idx,
                               &control_idx, &update_idx, &phi_idx,
                               needs_scalar_tail ? &preheader_insert_at : NULL,
                               extra_phis, extra_phi_count);
      nyr_vector_trace(f, head_idx, "unroll",
                       "unroll straight-line vector body",
                       vector_unroll_factor);
    }

    /*
     * Advance the scalar address IV by the vector width.  Insert the new
     * constant immediately before the recurrence so dominance is obvious and
     * no unrelated constant users are perturbed.
     */
    int two = f->next_value++;
    if (!nir_ensure_inst_space(f, 1)) {
      free(saved_body);
      free(vec);
      free(rewrite);
      free(use_iv_vec);
      free(broadcast_value);
      free(broadcast_map);
      free(in_loop);
      free(defs);
      nyr_cfg_free(&cfg);
      return -1;
    }
    size_t iv_ins_at = update_idx;
    memmove(&f->data[iv_ins_at + 1], &f->data[iv_ins_at],
            (f->len - iv_ins_at) * sizeof(*f->data));
    f->len++;
    f->data[iv_ins_at] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                       .dst = two,
                                       .a = -1,
                                       .b = -1,
                                       .c = -1,
                                       .d = -1,
                                       .e = -1,
                                       .f = -1,
                                       .imm = vector_step};
    nyr_inst_t *moved_update = &f->data[iv_ins_at + 1];
    /*
     * Recognition accepts copy chains around the induction value.  Mirror
     * that proof when replacing the scalar step: testing the raw operand
     * against `iv` rewrote `copy(iv) + 1` into `vf + 1`, dropping the loop
     * recurrence and causing vectorized loops to repeat or run incorrectly.
     */
    if (iv_update_has_iv_on_left)
      moved_update->b = two;
    else
      moved_update->a = two;
    nyr_clear_derived_facts(moved_update);
    for (size_t i = 0; i < f->len; ++i)
      if (f->data[i].op == NYIR_PHI && f->data[i].dst == iv)
        nyr_clear_derived_facts(&f->data[i]);
    lv_shift_tracked_indices(iv_ins_at, 1, &cmp_idx, &control_idx, &update_idx,
                             &phi_idx,
                             needs_scalar_tail ? &preheader_insert_at : NULL,
                             extra_phis, extra_phi_count);

    for (size_t e = 0; e < extra_phi_count; ++e) {
      if (extra_phis[e].vec_arith)
        continue;
      size_t eu = extra_phis[e].update_idx;
      int wide_step = f->next_value++;
      ny_i128 scaled = (ny_i128)extra_phis[e].step * vector_step;
      if (scaled < INT64_MIN || scaled > INT64_MAX) {
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
      if (!nir_ensure_inst_space(f, 1)) {
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
      memmove(&f->data[eu + 1], &f->data[eu], (f->len - eu) * sizeof(*f->data));
      f->len++;
      f->data[eu] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                 .dst = wide_step,
                                 .a = -1,
                                 .b = -1,
                                 .c = -1,
                                 .d = -1,
                                 .e = -1,
                                 .f = -1,
                                 .imm = (int64_t)scaled};
      nyr_inst_t *wide_update = &f->data[eu + 1];
      if (extra_phis[e].update_has_phi_on_left)
        wide_update->b = wide_step;
      else
        wide_update->a = wide_step;
      nyr_clear_derived_facts(wide_update);
      lv_shift_tracked_indices(eu, 1, &cmp_idx, &control_idx, &update_idx,
                               &phi_idx,
                               needs_scalar_tail ? &preheader_insert_at : NULL,
                               extra_phis, extra_phi_count);
    }

    if (needs_scalar_tail) {
      /*
       * All CFG-indexed rewrites above used the original instruction map.
       * Only now insert the guarded vector end into the real preheader, then
       * adjust indices that lie after the insertion point.
       */
      vec_end_v =
          emit_vec_end(f, preheader_insert_at, limit_v, init_v, vector_step);
      if (vec_end_v < 0) {
        if (nyr_vector_trace_enabled())
          ny_trace_line("VECTORIZE", "vectorize: failed to emit vector end");
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
      size_t shift = NYIR_VEC_END_PREHEADER_LEN;
      lv_shift_tracked_indices(preheader_insert_at, shift, &cmp_idx,
                               &control_idx, &update_idx, &phi_idx, NULL,
                               extra_phis, extra_phi_count);
      f->data[cmp_idx].b = vec_end_v;
      nyr_clear_derived_facts(&f->data[cmp_idx]);

      /*
       * Redirect the vector-header false edge through a named dispatch block
       * so the scalar PHI predecessor is an actual CFG label.
       */
      if (!nir_ensure_inst_space(f, 2)) {
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
      memmove(&f->data[control_idx + 3], &f->data[control_idx + 1],
              (f->len - control_idx - 1) * sizeof(*f->data));
      f->len += 2;
      f->data[control_idx + 1] = (nyr_inst_t){.op = NYIR_LABEL,
                                              .dst = -1,
                                              .imm = dispatch_label,
                                              .a = -1,
                                              .b = -1,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1};
      f->data[control_idx + 1].effects =
          nyr_inst_effects(&f->data[control_idx + 1]);
      f->data[control_idx + 2] = (nyr_inst_t){.op = NYIR_BR,
                                              .dst = -1,
                                              .imm = scalar_label,
                                              .a = -1,
                                              .b = -1,
                                              .c = -1,
                                              .d = -1,
                                              .e = -1,
                                              .f = -1};
      f->data[control_idx + 2].effects =
          nyr_inst_effects(&f->data[control_idx + 2]);

      if (!emit_scalar_tail(f, saved_body, saved_count, iv, vec_end_v, limit_v,
                            exit_label, dispatch_label, scalar_label,
                            scalar_latch_label, reduction_phi_dst,
                            vector_accumulator ? vector_acc_result
                                               : reduction_phi_dst,
                            reduction_update_value, tail_acc_v,
                            tail_iv_v)) {
        if (nyr_vector_trace_enabled())
          ny_trace_line("VECTORIZE", "vectorize: failed to emit scalar tail");
        free(saved_body);
        free(vec);
        free(rewrite);
        free(use_iv_vec);
        free(broadcast_value);
        free(broadcast_map);
        free(in_loop);
        free(defs);
        nyr_cfg_free(&cfg);
        return -1;
      }
    }
    if (!needs_scalar_tail)
      nyr_clear_derived_facts(&f->data[cmp_idx]);
    int shared_acc_zero =
        (broadcast_preheader < cfg.block_count &&
         cfg.block_label[broadcast_preheader] == reduction_preheader_label)
            ? bcast_zero_i64
            : -1;
    if (vector_accumulator &&
        !emit_i64_vector_accumulator(
            f, vf, in_loop, reduction_phi_dst, reduction_phi_init,
            vector_acc_phi, vector_acc_update, vector_acc_result,
            reduction_preheader_label, cfg.block_label[header], latch_label,
            dispatch_label, invariant_reduction_term, fixed_trip,
            reduction_kind, shared_acc_zero)) {
      free(saved_body);
      free(vec);
      free(rewrite);
      free(use_iv_vec);
      free(broadcast_value);
      free(broadcast_map);
      free(in_loop);
      free(defs);
      nyr_cfg_free(&cfg);
      return -1;
    }
    free(saved_body);

    f->vectorized_loops++;
    free(vec);
    free(rewrite);
    free(use_iv_vec);
    free(broadcast_value);
    free(broadcast_map);
    free(in_loop);
    free(defs);
    nyr_cfg_free(&cfg);
    return 1;
  }

  free(defs);
  nyr_cfg_free(&cfg);
  return 0;
}

/*
 * Element-wise f64 update vectorization with a runtime dependence guard.
 *
 * Candidate: an innermost two-block loop
 *   header: i = phi(pre: lo, latch: i + 1); if (i < hi) goto latch else exit
 *   latch:  x_k = load.f64 (q_k + i * 8); t = fadd/fsub/fmul ...; store.f64 (p + i * 8), t
 * where p, q_k, lo, and hi are loop-invariant. Emits a runtime alias/trip
 * guard (|p - q_k| >= 32 or p == q_k, n > 3) and falls back to the scalar
 * remainder loop.
 */
enum { FU_MAX_LOADS = 8, FU_MAX_OPS = 32 };

typedef struct {
  nyr_func_t *f;
  nyr_cfg_t cfg;
  int *defs;
  size_t header, latch, preheader;
  int iv, lo, hi, iv_next;
  int store_base, store_value;
  size_t store_at;
  int load_dst[FU_MAX_LOADS], load_base[FU_MAX_LOADS];
  size_t load_count;
  size_t op_at[FU_MAX_OPS];
  size_t op_count;
  int inv[FU_MAX_OPS * 2];
  size_t inv_count;
  /*
   * Distinct loop-invariant address bases, in load-then-store order, plus the
   * slot each load/store stream uses. The widened loop keeps one pointer-form
   * induction value per slot so a stream addresses memory as base + disp
   * instead of recomputing base + i * 8 on every step.
   */
  int addr_base[FU_MAX_LOADS + 1];
  size_t addr_base_count;
  int load_slot[FU_MAX_LOADS], store_slot;
  /*
   * The stored array is never loaded by the loop (write-only stream).
   */
  bool store_write_only;
  const int64_t *done_headers;
  size_t done_count;
} fu_ctx_t;

static bool fu_trace(void) { return getenv("NYTRIX_TRACE_F64_UPDATE_VEC"); }

#define FU_REJECT(why)                                                         \
  do {                                                                         \
    if (fu_trace())                                                            \
      fprintf(stderr, "f64-update-vectorize: reject header=b%zu: %s\n",        \
              c->header, why);                                                 \
    return false;                                                              \
  } while (0)

static bool fu_in_loop(const fu_ctx_t *c, int v) {
  if (v < 0 || v >= c->f->next_value || c->defs[v] < 0)
    return false; /* parameters and entry values are invariant */
  size_t b = c->cfg.inst_block[(size_t)c->defs[v]];
  return b == c->header || b == c->latch;
}

static int fu_resolve(const fu_ctx_t *c, int v) {
  for (int depth = 0; depth < 16; ++depth) {
    const nyr_inst_t *d = nyr_value_def(c->f, c->defs, v);
    if (!d || d->op != NYIR_COPY || d->a < 0)
      return v;
    v = d->a;
  }
  return v;
}

static bool fu_const(const fu_ctx_t *c, int v, int64_t *out) {
  const nyr_inst_t *d = nyr_value_def(c->f, c->defs, fu_resolve(c, v));
  if (!d || d->op != NYIR_CONST_I64)
    return false;
  *out = d->imm;
  return true;
}

static bool fu_is_iv_bytes(const fu_ctx_t *c, int v) {
  const nyr_inst_t *d = nyr_value_def(c->f, c->defs, fu_resolve(c, v));
  int64_t k = 0;
  if (!d)
    return false;
  if (d->op == NYIR_SHL_I64)
    return fu_resolve(c, d->a) == c->iv && fu_const(c, d->b, &k) && k == 3;
  if (d->op == NYIR_MUL_I64)
    return (fu_resolve(c, d->a) == c->iv && fu_const(c, d->b, &k) && k == 8) ||
           (fu_resolve(c, d->b) == c->iv && fu_const(c, d->a, &k) && k == 8);
  return false;
}

static int fu_address_base(const fu_ctx_t *c, int v) {
  const nyr_inst_t *d = nyr_value_def(c->f, c->defs, fu_resolve(c, v));
  if (!d || d->op != NYIR_ADD_I64)
    return -1;
  if (fu_is_iv_bytes(c, d->b) && !fu_in_loop(c, d->a))
    return d->a;
  if (fu_is_iv_bytes(c, d->a) && !fu_in_loop(c, d->b))
    return d->b;
  return -1;
}

static bool fu_plain_f64_memory(const nyr_inst_t *in) {
  return in->scalar_class == NYIR_SCALAR_F64 &&
         !(in->flags & (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 |
                        NYIR_INST_F_MEM_I32 | NYIR_INST_F_MEM_VOLATILE));
}

static int fu_load_index(const fu_ctx_t *c, int v) {
  for (size_t k = 0; k < c->load_count; ++k)
    if (c->load_dst[k] == v)
      return (int)k;
  return -1;
}

static bool fu_is_op_value(const fu_ctx_t *c, int v) {
  for (size_t k = 0; k < c->op_count; ++k)
    if (c->f->data[c->op_at[k]].dst == v)
      return true;
  return false;
}

static bool fu_operand_ok(fu_ctx_t *c, int v) {
  v = fu_resolve(c, v);
  if (fu_load_index(c, v) >= 0 || fu_is_op_value(c, v))
    return true;
  if (fu_in_loop(c, v))
    return false;
  const nyr_inst_t *d = nyr_value_def(c->f, c->defs, v);
  if (d && d->scalar_class != NYIR_SCALAR_F64 && d->op != NYIR_CONST_F64)
    return false;
  if (!d)
    return false;
  for (size_t k = 0; k < c->inv_count; ++k)
    if (c->inv[k] == v)
      return true;
  if (c->inv_count >= sizeof(c->inv) / sizeof(c->inv[0]))
    return false;
  c->inv[c->inv_count++] = v;
  return true;
}

static bool fu_analyse(fu_ctx_t *c, size_t latch, size_t header) {
  nyr_func_t *f = c->f;
  const nyr_cfg_t *cfg = &c->cfg;
  c->header = header;
  c->latch = latch;
  c->load_count = c->op_count = c->inv_count = 0;
  c->store_base = c->store_value = -1;
  c->store_at = SIZE_MAX;
  if (latch == header)
    FU_REJECT("single-block loop");
  if (cfg->block_label[header] >= 0) {
    for (size_t d = 0; d < c->done_count; ++d)
      if (c->done_headers[d] == cfg->block_label[header])
        FU_REJECT("already transformed header");
  }
  if (cfg->succ_offsets[latch + 1] - cfg->succ_offsets[latch] != 1 ||
      cfg->succ_blocks[cfg->succ_offsets[latch]] != header)
    FU_REJECT("latch is not a single backedge block");
  if (cfg->pred_offsets[latch + 1] - cfg->pred_offsets[latch] != 1 ||
      cfg->pred_blocks[cfg->pred_offsets[latch]] != header)
    FU_REJECT("latch has another predecessor");
  size_t preheader = SIZE_MAX;
  for (size_t e = cfg->pred_offsets[header]; e < cfg->pred_offsets[header + 1];
       ++e) {
    size_t p = cfg->pred_blocks[e];
    if (p == latch)
      continue;
    if (preheader != SIZE_MAX)
      FU_REJECT("several outside predecessors");
    preheader = p;
  }
  if (preheader == SIZE_MAX || cfg->block_label[preheader] < 0 ||
      cfg->block_label[header] < 0 || cfg->block_label[latch] < 0)
    FU_REJECT("unlabeled preheader/header/latch");
  c->preheader = preheader;

  c->iv = -1;
  int cond = -1;
  bool branch_to_latch = false;
  for (size_t i = cfg->block_start[header]; i < cfg->block_end[header]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    switch (in->op) {
    case NYIR_LABEL:
    case NYIR_NOP:
      break;
    case NYIR_PHI: {
      if (c->iv >= 0 || in->phi_incoming_len != 2)
        FU_REJECT("header PHI is not a lone induction");
      c->iv = in->dst;
      for (size_t k = 0; k < 2; ++k) {
        if (in->phi_incoming[k].predecessor_label == cfg->block_label[latch])
          c->iv_next = in->phi_incoming[k].value;
        else if (in->phi_incoming[k].predecessor_label ==
                 cfg->block_label[preheader])
          c->lo = in->phi_incoming[k].value;
        else
          FU_REJECT("induction PHI edge mismatch");
      }
      break;
    }
    case NYIR_COPY:
      if (fu_resolve(c, in->a) != c->iv)
        FU_REJECT("header copy of a non-induction value");
      break;
    case NYIR_CMP_I64:
      if (cond >= 0 || in->cmp != NYIR_CMP_LT ||
          fu_resolve(c, in->a) != c->iv || fu_in_loop(c, in->b))
        FU_REJECT("header compare is not i < invariant");
      cond = in->dst;
      c->hi = in->b;
      break;
    case NYIR_BR_IF:
      if (cond < 0 || fu_resolve(c, in->a) != cond ||
          in->imm != cfg->block_label[latch])
        FU_REJECT("header branch does not enter the latch");
      branch_to_latch = true;
      break;
    case NYIR_BR:
      if (!branch_to_latch)
        FU_REJECT("header branch shape");
      break;
    default:
      FU_REJECT("header has other work");
    }
  }
  if (c->iv < 0 || !branch_to_latch || c->lo < 0 || c->hi < 0)
    FU_REJECT("no canonical header");
  {
    int lo_r = fu_resolve(c, c->lo);
    const nyr_inst_t *lod = nyr_value_def(c->f, c->defs, lo_r);
    if (lod && lod->op == NYIR_PHI &&
        c->cfg.inst_block[(size_t)c->defs[lo_r]] == preheader)
      FU_REJECT("preheader resume phi");
  }
  const nyr_inst_t *next = nyr_value_def(c->f, c->defs, c->iv_next);
  int64_t step = 0;
  if (!next || next->op != NYIR_ADD_I64 ||
      c->cfg.inst_block[(size_t)c->defs[c->iv_next]] != latch ||
      !((fu_resolve(c, next->a) == c->iv && fu_const(c, next->b, &step)) ||
        (fu_resolve(c, next->b) == c->iv && fu_const(c, next->a, &step))) ||
      step != 1)
    FU_REJECT("induction step is not +1");

  for (size_t i = cfg->block_start[latch]; i < cfg->block_end[latch]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    switch (in->op) {
    case NYIR_LABEL:
    case NYIR_NOP:
    case NYIR_CONST_I64:
      break;
    case NYIR_COPY:
    case NYIR_SHL_I64:
    case NYIR_MUL_I64:
      if (in->op == NYIR_COPY && fu_resolve(c, in->a) != c->iv)
        FU_REJECT("latch copy of a non-induction value");
      if (in->op != NYIR_COPY && !fu_is_iv_bytes(c, in->dst))
        FU_REJECT("latch arithmetic is not an induction byte offset");
      break;
    case NYIR_ADD_I64:
      if (in->dst == c->iv_next)
        break;
      if (fu_address_base(c, in->dst) < 0)
        FU_REJECT("latch add is not base + i * 8");
      break;
    case NYIR_LOAD_I64:
      if (!fu_plain_f64_memory(in) || c->load_count >= FU_MAX_LOADS)
        FU_REJECT("load is not a plain f64 load");
      c->load_base[c->load_count] = fu_address_base(c, in->a);
      if (c->load_base[c->load_count] < 0)
        FU_REJECT("load address is not invariant base + i * 8");
      c->load_dst[c->load_count++] = in->dst;
      break;
    case NYIR_ADD_F64:
    case NYIR_SUB_F64:
    case NYIR_MUL_F64:
      if (c->op_count >= FU_MAX_OPS || !fu_operand_ok(c, in->a) ||
          !fu_operand_ok(c, in->b))
        FU_REJECT("f64 op operand is not vectorizable");
      c->op_at[c->op_count++] = i;
      break;
    case NYIR_STORE_I64:
      if (c->store_at != SIZE_MAX || !fu_plain_f64_memory(in))
        FU_REJECT("store is not the lone plain f64 store");
      c->store_base = fu_address_base(c, in->a);
      if (c->store_base < 0 || !fu_operand_ok(c, in->c))
        FU_REJECT("store address/value shape");
      c->store_value = fu_resolve(c, in->c);
      c->store_at = i;
      break;
    case NYIR_BR:
      if (in->imm != cfg->block_label[header])
        FU_REJECT("latch branch target");
      break;
    default:
      FU_REJECT("latch has unsupported work");
    }
  }
  if (c->store_at == SIZE_MAX || c->load_count == 0)
    FU_REJECT("no load/store stream");
  /*
   * Streaming stores bypass the cache, so they only pay off when the result is
   * never read back by this loop. A destination that is also loaded stays on
   * the cached path.
   */
  c->store_write_only = true;
  for (size_t k = 0; k < c->load_count; ++k)
    if (fu_resolve(c, c->load_base[k]) == fu_resolve(c, c->store_base))
      c->store_write_only = false;
  c->addr_base_count = 0;
  for (size_t k = 0; k < c->load_count; ++k) {
    int q = fu_resolve(c, c->load_base[k]);
    int slot = -1;
    for (size_t j = 0; j < c->addr_base_count; ++j)
      if (c->addr_base[j] == q)
        slot = (int)j;
    if (slot < 0)
      c->addr_base[c->addr_base_count++] = q;
    c->load_slot[k] = slot < 0 ? (int)c->addr_base_count - 1 : slot;
  }
  c->store_slot = -1;
  for (size_t j = 0; j < c->addr_base_count; ++j)
    if (c->addr_base[j] == fu_resolve(c, c->store_base))
      c->store_slot = (int)j;
  if (c->store_slot < 0)
    c->store_slot = (int)c->addr_base_count++;
  c->addr_base[c->store_slot] = fu_resolve(c, c->store_base);
  for (size_t i = 0; i < f->len; ++i) {
    size_t b = cfg->inst_block[i];
    if (b == c->latch)
      continue;
    const nyr_inst_t *in = &f->data[i];
    const int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < 6; ++k)
      if (ops[k] >= 0 && ops[k] < f->next_value && c->defs[ops[k]] >= 0 &&
          cfg->inst_block[(size_t)c->defs[ops[k]]] == c->latch &&
          ops[k] != c->iv_next)
        FU_REJECT("latch value escapes");
  }
  return true;
}

static int fu_emit(nyr_func_t *f, nyr_op_t op, int a, int b, int c2,
                   int64_t imm, nyr_cmp_t cmp, nyr_scalar_class_t cls) {
  nyr_inst_t in = {.op = op, .dst = -1, .a = a, .b = b, .c = c2, .d = -1,
                   .e = -1, .f = -1, .imm = imm, .cmp = cmp,
                   .scalar_class = cls};
  return nyr_ir_emit(f, in);
}

static int fu_i64(nyr_func_t *f, nyr_op_t op, int a, int b, nyr_cmp_t cmp) {
  return fu_emit(f, op, a, b, -1, 0, cmp, NYIR_SCALAR_I64_RAW);
}

static int fu_const_value(nyr_func_t *f, int64_t k) {
  return fu_emit(f, NYIR_CONST_I64, -1, -1, -1, k, NYIR_CMP_EQ,
                 NYIR_SCALAR_I64_RAW);
}

static int fu_phi(nyr_func_t *f, int64_t l0, int v0, int64_t l1, int v1,
                  size_t *at) {
  nyr_phi_incoming_t *inc = malloc(2 * sizeof(*inc));
  if (!inc)
    return -1;
  inc[0] = (nyr_phi_incoming_t){.predecessor_label = l0, .value = v0};
  inc[1] = (nyr_phi_incoming_t){.predecessor_label = l1, .value = v1};
  nyr_inst_t phi = {.op = NYIR_PHI, .dst = -1, .a = -1, .b = -1, .c = -1,
                    .d = -1, .e = -1, .f = -1, .phi_incoming = inc,
                    .phi_incoming_len = 2,
                    .scalar_class = NYIR_SCALAR_I64_RAW};
  if (at)
    *at = f->len;
  return nyr_ir_emit(f, phi);
}

static nyr_op_t fu_vec_op(nyr_op_t op) {
  return op == NYIR_ADD_F64   ? NYIR_VEC4_ADD_F64
         : op == NYIR_SUB_F64 ? NYIR_VEC4_SUB_F64
                              : NYIR_VEC4_MUL_F64;
}

static int fu_phi3(nyr_func_t *f, int64_t l0, int v0, int64_t l1, int v1,
                   int64_t l2, int v2) {
  nyr_phi_incoming_t *inc = malloc(3 * sizeof(*inc));
  if (!inc)
    return -1;
  inc[0] = (nyr_phi_incoming_t){.predecessor_label = l0, .value = v0};
  inc[1] = (nyr_phi_incoming_t){.predecessor_label = l1, .value = v1};
  inc[2] = (nyr_phi_incoming_t){.predecessor_label = l2, .value = v2};
  nyr_inst_t phi = {.op = NYIR_PHI, .dst = -1, .a = -1, .b = -1, .c = -1,
                    .d = -1, .e = -1, .f = -1, .phi_incoming = inc,
                    .phi_incoming_len = 3,
                    .scalar_class = NYIR_SCALAR_I64_RAW};
  return nyr_ir_emit(f, phi);
}

static bool fu_emit_store(nyr_func_t *f, int addr, int value,
                          bool nontemporal) {
  nyr_inst_t st = {.op = NYIR_VEC4_STORE_F64, .dst = -1, .a = addr,
                   .b = value, .c = -1, .d = -1, .e = -1, .f = -1,
                   .flags = nontemporal ? NYIR_INST_F_MEM_NONTEMPORAL : 0u,
                   .scalar_class = NYIR_SCALAR_F64};
  size_t before = f->len;
  nyr_ir_emit(f, st);
  if (f->len != before + 1)
    return false;
  f->data[f->len - 1].dst = -1;
  return true;
}

/*
 * Emit one 4-lane step.  `addrs` holds one address value per distinct
 * loop-invariant base (c->addr_base order); the caller keeps those in
 * pointer form, so a load and a store that share a base also share the address
 * value and the emitter can use a single base register with a small
 * displacement.
 */
static bool fu_emit_vec4_step(fu_ctx_t *c, nyr_func_t *f, int orig_values,
                              int *vmap, const int *addrs, int nt_cond,
                              int64_t nt_label) {
  bool ok = addrs != NULL;
  for (size_t k = 0; ok && k < c->load_count; ++k) {
    int addr = addrs[c->load_slot[k]];
    vmap[c->load_dst[k]] = fu_emit(f, NYIR_VEC4_LOAD_F64, addr, -1, -1, 0,
                                   NYIR_CMP_EQ, NYIR_SCALAR_F64);
    ok = addr >= 0 && vmap[c->load_dst[k]] >= 0;
  }
  for (size_t k = 0; ok && k < c->op_count; ++k) {
    nyr_inst_t in = f->data[c->op_at[k]];
    int a = fu_resolve(c, in.a), b = fu_resolve(c, in.b);
    if (a >= orig_values || b >= orig_values || vmap[a] < 0 || vmap[b] < 0) {
      ok = false;
      break;
    }
    vmap[in.dst] = fu_emit(f, fu_vec_op(in.op), vmap[a], vmap[b], -1, 0,
                           NYIR_CMP_EQ, NYIR_SCALAR_F64);
    ok = vmap[in.dst] >= 0;
  }
  if (ok) {
    int addr = addrs[c->store_slot];
    int value = c->store_value < orig_values ? vmap[c->store_value] : -1;
    ok = addr >= 0 && value >= 0;
    if (ok && nt_cond >= 0) {
      /*
       * Both paths store the same value to the same address; the run-time
       * guard only chooses whether the store allocates a cache line. The
       * branch is perfectly predicted and amortized over eight lanes.
       */
      int64_t nt = nt_label;
      ok = nt >= 0 && nyr_emit_ctl(f, NYIR_BR_IF, nt_cond, nt) &&
           nyr_emit_ctl(f, NYIR_BR, -1, nt + 1) &&
           nyr_emit_ctl(f, NYIR_LABEL, -1, nt) &&
           fu_emit_store(f, addr, value, true) &&
           nyr_emit_ctl(f, NYIR_BR, -1, nt + 2) &&
           nyr_emit_ctl(f, NYIR_LABEL, -1, nt + 1) &&
           fu_emit_store(f, addr, value, false) &&
           nyr_emit_ctl(f, NYIR_BR, -1, nt + 2) &&
           nyr_emit_ctl(f, NYIR_LABEL, -1, nt + 2);
    } else if (ok) {
      ok = fu_emit_store(f, addr, value, false);
    }
  }
  return ok;
}

static bool fu_transform(fu_ctx_t *c) {
  nyr_func_t *f = c->f;
  const nyr_cfg_t *cfg = &c->cfg;
  int64_t base = nyr_fresh_label(f);
  if (base < 0)
    return false;
  const int64_t vp = base, vb8 = base + 1, v8x = base + 2, vx = base + 3,
                vps = base + 4, v4_entry = base + 5, v4_chk = base + 6,
                v4_skip = base + 7, v4_body = base + 8, vp_ok = base + 9;
  const int64_t pre_label = cfg->block_label[c->preheader];
  const int64_t header_label = cfg->block_label[c->header];
  int orig_values = f->next_value;
  int *vmap = malloc((size_t)orig_values * sizeof(*vmap));
  if (!vmap)
    return false;
  for (int v = 0; v < orig_values; ++v)
    vmap[v] = -1;
  bool ok = true;

  ok = nyr_emit_ctl(f, NYIR_LABEL, -1, vp);
  int n = fu_i64(f, NYIR_SUB_I64, c->hi, c->lo, NYIR_CMP_EQ);
  /*
   * Streaming stores pay off only once the destination no longer fits in
   * cache and starts on a cache-line boundary. vmovntpd faults below 32-byte
   * alignment, but a 32-byte-aligned store that straddles a line offset
   * measured about three times slower than the cached path; require 64 bytes
   * so the whole 4-lane store covers one line. Elements are eight bytes, so
   * 2 MiB is 262144 iterations.
   */
  int nt_cond = -1;
  if (c->store_write_only) {
    int big =
        fu_i64(f, NYIR_CMP_I64, n, fu_const_value(f, 262144), NYIR_CMP_GE);
    int bytes_lo =
        fu_i64(f, NYIR_SHL_I64, c->lo, fu_const_value(f, 3), NYIR_CMP_EQ);
    int first_addr = fu_i64(f, NYIR_ADD_I64, fu_resolve(c, c->store_base),
                            bytes_lo, NYIR_CMP_EQ);
    int low_bits = fu_i64(f, NYIR_AND_I64, first_addr, fu_const_value(f, 63),
                          NYIR_CMP_EQ);
    int aligned =
        fu_i64(f, NYIR_CMP_I64, low_bits, fu_const_value(f, 0), NYIR_CMP_EQ);
    nt_cond = fu_i64(f, NYIR_AND_I64, big, aligned, NYIR_CMP_EQ);
    if (big < 0 || bytes_lo < 0 || first_addr < 0 || low_bits < 0 ||
        aligned < 0 || nt_cond < 0)
      ok = false;
  }
  int guard = fu_i64(f, NYIR_CMP_I64, n, fu_const_value(f, 3), NYIR_CMP_GT);
  int store_base = fu_resolve(c, c->store_base);
  for (size_t k = 0; ok && k < c->load_count; ++k) {
    int q = fu_resolve(c, c->load_base[k]);
    if (q == store_base)
      continue;
    int d = fu_i64(f, NYIR_SUB_I64, store_base, q, NYIR_CMP_EQ);
    int same = fu_i64(f, NYIR_CMP_I64, d, fu_const_value(f, 0), NYIR_CMP_EQ);
    int far_up =
        fu_i64(f, NYIR_CMP_I64, d, fu_const_value(f, 31), NYIR_CMP_GT);
    int far_down =
        fu_i64(f, NYIR_CMP_I64, d, fu_const_value(f, -31), NYIR_CMP_LT);
    int any = fu_i64(f, NYIR_OR_I64,
                     fu_i64(f, NYIR_OR_I64, same, far_up, NYIR_CMP_EQ),
                     far_down, NYIR_CMP_EQ);
    guard = fu_i64(f, NYIR_AND_I64, guard, any, NYIR_CMP_EQ);
  }
  ok = ok && nyr_emit_ctl(f, NYIR_BR_IF, guard, vp_ok) && nyr_emit_ctl(f, NYIR_BR, -1, vps);
  ok = ok && nyr_emit_ctl(f, NYIR_LABEL, -1, vps) && nyr_emit_ctl(f, NYIR_BR, -1, vx);

  /*
   * Emit a rotated 2x-unrolled AVX2 do-while loop (8 f64 lanes per branch)
   * followed by an optional single 4-lane vector cleanup block before the
   * scalar remainder. Each 4-lane store completes before the next 4-lane load,
   * preserving exact |d| >= 32 alias safety.
   */
  ok = ok && nyr_emit_ctl(f, NYIR_LABEL, -1, vp_ok);
  int vend4 = fu_i64(f, NYIR_ADD_I64, c->lo,
                     fu_i64(f, NYIR_AND_I64, n, fu_const_value(f, -4),
                            NYIR_CMP_EQ),
                     NYIR_CMP_EQ);
  int vend8 = fu_i64(f, NYIR_ADD_I64, c->lo,
                     fu_i64(f, NYIR_AND_I64, n, fu_const_value(f, -8),
                            NYIR_CMP_EQ),
                     NYIR_CMP_EQ);
  int guard8 = fu_i64(f, NYIR_CMP_I64, n, fu_const_value(f, 7), NYIR_CMP_GT);
  for (size_t k = 0; ok && k < c->inv_count; ++k) {
    int v = c->inv[k];
    if (v >= orig_values)
      continue;
    vmap[v] = fu_emit(f, NYIR_VEC4_SET1_F64, v, -1, -1, 0, NYIR_CMP_EQ,
                      NYIR_SCALAR_UNKNOWN);
    ok = vmap[v] >= 0;
  }
  /*
   * Prime the pointer-form induction values: one base + lo * 8 address per
   * distinct stream base. These dominate both the 8-lane and the 4-lane loop
   * entry, and the 4-lane loop can resume directly from the 8-lane pointers.
   */
  int lo_bytes =
      fu_i64(f, NYIR_SHL_I64, c->lo, fu_const_value(f, 3), NYIR_CMP_EQ);
  int init_addr[FU_MAX_LOADS + 1];
  for (size_t j = 0; ok && j < c->addr_base_count; ++j) {
    init_addr[j] =
        fu_i64(f, NYIR_ADD_I64, c->addr_base[j], lo_bytes, NYIR_CMP_EQ);
    ok = lo_bytes >= 0 && init_addr[j] >= 0;
  }
  ok = ok && nyr_emit_ctl(f, NYIR_BR_IF, guard8, vb8) &&
       nyr_emit_ctl(f, NYIR_BR, -1, v4_entry);
  ok = ok && nyr_emit_ctl(f, NYIR_LABEL, -1, v4_entry) &&
       nyr_emit_ctl(f, NYIR_BR, -1, v4_chk);

  ok = ok && nyr_emit_ctl(f, NYIR_LABEL, -1, vb8);
  size_t viv8_at = SIZE_MAX;
  /*
   * The streaming-store branches end the body in a different block than the
   * loop label, so the PHI's latch predecessor names that block (the join
   * label reserved for the second store site) rather than vb8 itself.
   */
  int viv8 = ok ? fu_phi(f, vp_ok, c->lo, base + 15, -1, &viv8_at) : -1;
  int p8[FU_MAX_LOADS + 1];
  size_t p8_at[FU_MAX_LOADS + 1];
  int addr0[FU_MAX_LOADS + 1], addr1[FU_MAX_LOADS + 1];
  for (size_t j = 0; ok && j < c->addr_base_count; ++j) {
    p8[j] = fu_phi(f, vp_ok, init_addr[j], base + 15, -1, &p8_at[j]);
    ok = p8[j] >= 0;
  }
  for (size_t j = 0; ok && j < c->addr_base_count; ++j) {
    addr0[j] = p8[j];
    addr1[j] =
        fu_i64(f, NYIR_ADD_I64, p8[j], fu_const_value(f, 32), NYIR_CMP_EQ);
    ok = addr1[j] >= 0;
  }
  ok = ok && viv8 >= 0 &&
       fu_emit_vec4_step(c, f, orig_values, vmap, addr0, nt_cond, base + 10);
  ok = ok && fu_emit_vec4_step(c, f, orig_values, vmap, addr1, nt_cond,
                               base + 13);
  int p8_next[FU_MAX_LOADS + 1];
  for (size_t j = 0; ok && j < c->addr_base_count; ++j) {
    p8_next[j] =
        fu_i64(f, NYIR_ADD_I64, p8[j], fu_const_value(f, 64), NYIR_CMP_EQ);
    ok = p8_next[j] >= 0;
  }
  int viv8_next =
      fu_i64(f, NYIR_ADD_I64, viv8, fu_const_value(f, 8), NYIR_CMP_EQ);
  int vcond8 = fu_i64(f, NYIR_CMP_I64, viv8_next, vend8, NYIR_CMP_LT);
  ok = ok && viv8_next >= 0 && vcond8 >= 0 &&
       nyr_emit_ctl(f, NYIR_BR_IF, vcond8, vb8) && nyr_emit_ctl(f, NYIR_BR, -1, v8x);
  if (ok) {
    f->data[viv8_at].phi_incoming[1].value = viv8_next;
    for (size_t j = 0; j < c->addr_base_count; ++j)
      f->data[p8_at[j]].phi_incoming[1].value = p8_next[j];
  }
  ok = ok && nyr_emit_ctl(f, NYIR_LABEL, -1, v8x) && nyr_emit_ctl(f, NYIR_BR, -1, v4_chk);

  ok = ok && nyr_emit_ctl(f, NYIR_LABEL, -1, v4_chk);
  int v4_iv = ok ? fu_phi(f, v4_entry, c->lo, v8x, viv8_next, NULL) : -1;
  int p4[FU_MAX_LOADS + 1];
  for (size_t j = 0; ok && j < c->addr_base_count; ++j) {
    p4[j] = fu_phi(f, v4_entry, init_addr[j], v8x, p8_next[j], NULL);
    ok = p4[j] >= 0;
  }
  int has4 = fu_i64(f, NYIR_CMP_I64, v4_iv, vend4, NYIR_CMP_LT);
  ok = ok && v4_iv >= 0 && has4 >= 0 && nyr_emit_ctl(f, NYIR_BR_IF, has4, v4_body) &&
       nyr_emit_ctl(f, NYIR_BR, -1, v4_skip);
  ok = ok && nyr_emit_ctl(f, NYIR_LABEL, -1, v4_skip) && nyr_emit_ctl(f, NYIR_BR, -1, vx);

  ok = ok && nyr_emit_ctl(f, NYIR_LABEL, -1, v4_body);
  ok = ok && fu_emit_vec4_step(c, f, orig_values, vmap, p4, nt_cond, base + 16);
  int v4_next =
      fu_i64(f, NYIR_ADD_I64, v4_iv, fu_const_value(f, 4), NYIR_CMP_EQ);
  ok = ok && v4_next >= 0 && nyr_emit_ctl(f, NYIR_BR, -1, vx);

  ok = ok && nyr_emit_ctl(f, NYIR_LABEL, -1, vx);
  int resume = ok ? fu_phi3(f, vps, c->lo, v4_skip, v4_iv, base + 18, v4_next)
                  : -1;
  if (ok && nt_cond >= 0) {
    /*
     * One fence after the vector loops drains the write-combining buffers.
     */
    nyr_inst_t fence = {.op = NYIR_SFENCE, .dst = -1, .a = -1, .b = -1,
                        .c = -1, .d = -1, .e = -1, .f = -1};
    size_t before = f->len;
    nyr_ir_emit(f, fence);
    ok = f->len == before + 1;
    if (ok)
      f->data[f->len - 1].effects =
          nyr_inst_effects(&f->data[f->len - 1]);
  }
  ok = ok && resume >= 0 && nyr_emit_ctl(f, NYIR_BR, -1, header_label);
  free(vmap);
  if (!ok)
    return false;

  for (size_t i = cfg->block_start[c->header]; i < cfg->block_end[c->header];
       ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_PHI)
      continue;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].predecessor_label == pre_label) {
        in->phi_incoming[k].predecessor_label = vx;
        in->phi_incoming[k].value = resume;
      }
  }
  bool retargeted = false, explicit_branch = false;
  for (size_t i = cfg->block_start[c->preheader];
       i < cfg->block_end[c->preheader]; ++i) {
    nyr_inst_t *in = &f->data[i];
    if ((in->op == NYIR_BR || in->op == NYIR_BR_IF) &&
        in->imm == header_label) {
      in->imm = vp;
      retargeted = true;
    }
    if (in->op == NYIR_BR)
      explicit_branch = true;
  }
  if (!explicit_branch) {
    size_t at = cfg->block_end[c->preheader];
    if (!nir_ensure_inst_space(f, 1))
      return false;
    memmove(&f->data[at + 1], &f->data[at], (f->len - at) * sizeof(*f->data));
    f->len += 1;
    f->data[at] = (nyr_inst_t){.op = NYIR_BR, .dst = -1, .a = -1, .b = -1,
                               .c = -1, .d = -1, .e = -1, .f = -1, .imm = vp};
    f->data[at].effects = nyr_inst_effects(&f->data[at]);
    retargeted = true;
  }
  return retargeted;
}

static int fu_try(nyr_func_t *f, int64_t *done_headers, size_t *done_count,
                  size_t done_cap) {
  fu_ctx_t c = {.f = f, .done_headers = done_headers, .done_count = *done_count};
  if (f->next_value <= 0 || !nyr_cfg_build(f, &c.cfg))
    return 0;
  c.defs = nyr_build_defs(f);
  if (!c.defs) {
    nyr_cfg_free(&c.cfg);
    return -1;
  }
  int result = 0;
  for (size_t latch = 0; latch < c.cfg.block_count && result == 0; ++latch) {
    for (size_t e = c.cfg.succ_offsets[latch];
         e < c.cfg.succ_offsets[latch + 1] && result == 0; ++e) {
      if (!c.cfg.backedge_edges[e] ||
          !fu_analyse(&c, latch, c.cfg.succ_blocks[e]))
        continue;
      int64_t hdr_label = c.cfg.block_label[c.header];
      nyr_func_t work = {0};
      if (!nyr_ir_func_clone(f, &work)) {
        result = -1;
        break;
      }
      c.f = &work;
      bool done = fu_transform(&c);
      c.f = f;
      char err[256] = {0};
      if (done && nyr_ir_verify(&work, err, sizeof(err))) {
        work.vectorized_loops++;
        nyr_func_replace(f, &work);
        if (hdr_label >= 0 && *done_count < done_cap)
          done_headers[(*done_count)++] = hdr_label;
        result = 1;
      } else {
        if (fu_trace()) {
          fprintf(stderr, "f64-update-vectorize: rejected (%s)\n",
                  done ? err : "transform");
          if (getenv("NYTRIX_TRACE_F64_UPDATE_VEC_DUMP"))
            nyr_dump(stderr, &work, "f64-update-rejected");
        }
        nyr_ir_func_free(&work);
      }
    }
  }
  free(c.defs);
  nyr_cfg_free(&c.cfg);
  return result;
}

static bool nyr_loop_vectorize_f64_update(nyr_func_t *f) {
  const char *on = getenv("NYTRIX_F64_UPDATE_VECTORIZE");
  if (on && (strcmp(on, "0") == 0 || strcmp(on, "off") == 0))
    return true;
  if (!f || f->len == 0 || !nyr_has_loop(f))
    return true;
  int64_t done_headers[8];
  size_t done_count = 0;
  for (int n = 0; n < 8; ++n) {
    int r = fu_try(f, done_headers, &done_count, 8);
    if (r < 0)
      return false;
    if (r == 0)
      break;
    if (fu_trace())
      fprintf(stderr, "f64-update-vectorize: widened a loop (len=%zu)\n",
              f->len);
  }
  return true;
}
#undef FU_REJECT

/*
 * Guarded-scan AVX2 vectorization for Dijkstra-style inner loops:
 *   1. Argmin selection scan:
 *      for (v = lo; v < hi; ++v)
 *        if (done[v] == 0 && dist[v] < bd) { bd = dist[v]; best = v; }
 *   2. Conditional-store relaxation scan:
 *      for (u = lo; u < hi; ++u)
 *        if (done[u] == 0 && (bd + w[row + u]) < dist[u]) dist[u] = bd + w[row + u];
 *
 * Soundness invariants:
 *   - Speculative vector loads of `dist[i..i+3]` under `done[i] != 0` never trap
 *     because `gs_ptr_proven_mapped` requires either a known-extent private
 *     allocation covering [lo, hi) or a dominating unconditional loop in the
 *     same function (with no intervening calls/deallocations) that already
 *     accessed every element of `dist[lo..hi)`.
 *   - Conditional-store loops additionally require `gs_ptr_proven_mapped(...,
 *     need_writable=true)` on the store base, emit a runtime non-aliasing
 *     guard proving the stored [lo, hi) slice is disjoint from every read
 *     slice (plus `n >= 4 && n < (1 << 30)` so byte spans never overflow), and
 *     use `VEC8_SELECT_I64` blend + `VEC8_STORE_I64` inside the single-block
 *     vector body (leaving non-matching lanes bitwise unchanged; sound because
 *     [lo, hi) is already proven mapped/writable with no intervening calls or
 *     shared concurrency).
 *   - Argmin reduces 4 vector lanes with exact smaller-index tie-breaking
 *     `(dk < cur_bd) || (dk == cur_bd && bk < cur_best)`, matching scalar
 *     strict-`<` order for arbitrary i64 values.
 *   - Every transform runs on a cloned function and commits only after
 *     `const_fold` + `nyr_ir_verify` succeed on a probe copy.
 *   - NYTRIX_NO_VEC_GUARDED_SCAN=1 disables this transform.
 */
extern bool nyr_const_fold(nyr_func_t *f);

static bool gs_disabled(void) {
  static _Atomic int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_VEC_GUARDED_SCAN");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  return disabled != 0;
}

static bool gs_trace(void) {
  return getenv("NYTRIX_TRACE_GUARDED_SCAN") || nyr_vector_trace_enabled();
}

enum {
  GS_MAX_PTR_PHIS = 2,
  GS_MAX_GUARDS = 4,
  GS_MAX_LOADS = 8,
  GS_MAX_BODY_OPS = 64,
  GS_MAX_ALIAS = 8
};

typedef struct {
  bool ok;
  int base;
  int row_elems;
  int ptr_phi;
  int ptr_init;
  int ptr_next;
} gs_addr_t;

typedef struct {
  int phi_dst;
  int init_val;
  int next_val;
} gs_ptr_phi_t;

typedef struct {
  nyr_func_t *f;
  nyr_cfg_t cfg;
  int *defs;
  bool *in_loop;
  size_t header, latch, preheader, body_entry, exit_block;
  int iv, lo, hi, iv_next;
  bool is_argmin;
  /*
   * Argmin fields
   */
  int bd_phi, bd_init, best_phi, best_init;
  gs_addr_t argmin_guard_addr, argmin_cand_addr;
  /*
   * Conditional-store fields
   */
  gs_ptr_phi_t ptr_phis[GS_MAX_PTR_PHIS];
  size_t ptr_phi_count;
  size_t chain_blocks[GS_MAX_GUARDS + 2];
  size_t chain_len;
  int guard_conds[GS_MAX_GUARDS];
  bool guard_invert[GS_MAX_GUARDS];
  size_t guard_count;
  gs_addr_t store_addr;
  int store_val;
  gs_addr_t alias_addrs[GS_MAX_ALIAS];
  size_t alias_count;
  const int64_t *done_headers;
  size_t done_count;
} gs_ctx_t;

static void gs_free(gs_ctx_t *c) {
  free(c->in_loop);
  c->in_loop = NULL;
  free(c->defs);
  c->defs = NULL;
  nyr_cfg_free(&c->cfg);
}

static int gs_resolve(const gs_ctx_t *c, int v) {
  return nyr_vectorize_resolve_value(c->f, c->defs, v);
}

static bool gs_in_loop(const gs_ctx_t *c, int v) {
  if (v < 0 || v >= c->f->next_value || c->defs[v] < 0)
    return false;
  return c->in_loop[c->cfg.inst_block[(size_t)c->defs[v]]];
}

static nyr_cmp_t gs_invert_cmp(nyr_cmp_t cmp) {
  switch (cmp) {
  case NYIR_CMP_EQ:
    return NYIR_CMP_NE;
  case NYIR_CMP_NE:
    return NYIR_CMP_EQ;
  case NYIR_CMP_LT:
    return NYIR_CMP_GE;
  case NYIR_CMP_GE:
    return NYIR_CMP_LT;
  case NYIR_CMP_LE:
    return NYIR_CMP_GT;
  case NYIR_CMP_GT:
    return NYIR_CMP_LE;
  default:
    return cmp;
  }
}

static bool gs_same_value(const nyr_func_t *f, const int *defs, int a, int b) {
  a = nyr_vectorize_resolve_value(f, defs, a);
  b = nyr_vectorize_resolve_value(f, defs, b);
  if (a >= 0 && a == b)
    return true;
  int64_t ca = 0, cb = 0;
  return nyr_const_i64(f, defs, a, &ca) && nyr_const_i64(f, defs, b, &cb) &&
         ca == cb;
}

static bool gs_is_plain_mem64(const nyr_inst_t *in) {
  return in && (in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) &&
         in->scalar_class != NYIR_SCALAR_F64 &&
         in->scalar_class != NYIR_SCALAR_F32 &&
         !(in->flags & (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 |
                        NYIR_INST_F_MEM_I32 | NYIR_INST_F_MEM_VOLATILE |
                        NYIR_INST_F_MEM_SEG_FS | NYIR_INST_F_MEM_SEG_GS));
}

static bool gs_is_ptr_phi(const nyr_func_t *f, const int *defs,
                          const nyr_cfg_t *cfg, const bool *in_loop,
                          size_t header, size_t preheader, size_t latch,
                          int value, int *init_out, int *next_out) {
  value = nyr_vectorize_resolve_value(f, defs, value);
  if (value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  if (cfg->inst_block[(size_t)defs[value]] != header)
    return false;
  const nyr_inst_t *phi = &f->data[(size_t)defs[value]];
  if (phi->op != NYIR_PHI || phi->phi_incoming_len != 2)
    return false;
  int pre_v = -1, back_v = -1;
  for (size_t k = 0; k < 2; ++k) {
    if (phi->phi_incoming[k].predecessor_label == cfg->block_label[preheader])
      pre_v = phi->phi_incoming[k].value;
    else if (phi->phi_incoming[k].predecessor_label == cfg->block_label[latch])
      back_v = phi->phi_incoming[k].value;
  }
  if (pre_v < 0 || back_v < 0 || defs[back_v] < 0)
    return false;
  size_t pre_b =
      defs[pre_v] >= 0 ? cfg->inst_block[(size_t)defs[pre_v]] : SIZE_MAX;
  if (pre_b < cfg->block_count && in_loop[pre_b])
    return false;
  const nyr_inst_t *upd = &f->data[(size_t)defs[back_v]];
  if (upd->op != NYIR_ADD_I64 || !in_loop[cfg->inst_block[(size_t)defs[back_v]]])
    return false;
  int step_op = -1;
  if (nyr_vectorize_resolve_value(f, defs, upd->a) == value)
    step_op = upd->b;
  else if (nyr_vectorize_resolve_value(f, defs, upd->b) == value)
    step_op = upd->a;
  int64_t step = 0;
  if (step_op < 0 || !nyr_const_i64(f, defs, step_op, &step) || step != 8)
    return false;
  if (init_out)
    *init_out = pre_v;
  if (next_out)
    *next_out = back_v;
  return true;
}

static bool gs_is_scaled8_idx(const nyr_func_t *f, const int *defs,
                              const nyr_cfg_t *cfg, const bool *in_loop,
                              int val, int iv, int *row_elems_out) {
  val = nyr_vectorize_resolve_value(f, defs, val);
  if (val < 0 || val >= f->next_value || defs[val] < 0)
    return false;
  const nyr_inst_t *in = &f->data[(size_t)defs[val]];
  int idx = -1;
  int64_t k = 0;
  if (in->op == NYIR_SHL_I64 && nyr_const_i64(f, defs, in->b, &k) && k == 3)
    idx = in->a;
  else if (in->op == NYIR_MUL_I64) {
    if (nyr_const_i64(f, defs, in->b, &k) && k == 8)
      idx = in->a;
    else if (nyr_const_i64(f, defs, in->a, &k) && k == 8)
      idx = in->b;
  }
  if (idx < 0)
    return false;
  idx = nyr_vectorize_resolve_value(f, defs, idx);
  if (idx == iv) {
    *row_elems_out = -1;
    return true;
  }
  if (idx < 0 || idx >= f->next_value || defs[idx] < 0)
    return false;
  const nyr_inst_t *add = &f->data[(size_t)defs[idx]];
  if (add->op != NYIR_ADD_I64)
    return false;
  int a = nyr_vectorize_resolve_value(f, defs, add->a);
  int b = nyr_vectorize_resolve_value(f, defs, add->b);
  if (a == iv && (defs[b] < 0 || !in_loop[cfg->inst_block[(size_t)defs[b]]])) {
    *row_elems_out = b;
    return true;
  }
  if (b == iv && (defs[a] < 0 || !in_loop[cfg->inst_block[(size_t)defs[a]]])) {
    *row_elems_out = a;
    return true;
  }
  return false;
}

static bool gs_decompose_addr(const nyr_func_t *f, const int *defs,
                              const nyr_cfg_t *cfg, const bool *in_loop,
                              size_t header, size_t preheader, size_t latch,
                              int addr, int iv, gs_addr_t *out) {
  memset(out, 0, sizeof(*out));
  out->base = -1;
  out->row_elems = -1;
  out->ptr_phi = -1;
  out->ptr_init = -1;
  out->ptr_next = -1;
  addr = nyr_vectorize_resolve_value(f, defs, addr);
  if (addr < 0 || addr >= f->next_value || defs[addr] < 0)
    return false;
  int p_init = -1, p_next = -1;
  if (gs_is_ptr_phi(f, defs, cfg, in_loop, header, preheader, latch, addr,
                    &p_init, &p_next)) {
    out->ok = true;
    out->base = p_init;
    out->ptr_phi = addr;
    out->ptr_init = p_init;
    out->ptr_next = p_next;
    return true;
  }
  const nyr_inst_t *in = &f->data[(size_t)defs[addr]];
  if (in->op != NYIR_ADD_I64)
    return false;
  int a = nyr_vectorize_resolve_value(f, defs, in->a);
  int b = nyr_vectorize_resolve_value(f, defs, in->b);
  int row = -1;
  if ((defs[a] < 0 || !in_loop[cfg->inst_block[(size_t)defs[a]]]) &&
      gs_is_scaled8_idx(f, defs, cfg, in_loop, b, iv, &row)) {
    out->ok = true;
    out->base = a;
    out->row_elems = row;
    return true;
  }
  if ((defs[b] < 0 || !in_loop[cfg->inst_block[(size_t)defs[b]]]) &&
      gs_is_scaled8_idx(f, defs, cfg, in_loop, a, iv, &row)) {
    out->ok = true;
    out->base = b;
    out->row_elems = row;
    return true;
  }
  return false;
}

static bool gs_same_addr(const nyr_func_t *f, const int *defs, gs_addr_t a,
                         gs_addr_t b) {
  if (!a.ok || !b.ok)
    return false;
  if (a.ptr_phi >= 0 || b.ptr_phi >= 0)
    return a.ptr_phi >= 0 && a.ptr_phi == b.ptr_phi;
  if (!gs_same_value(f, defs, a.base, b.base))
    return false;
  if (a.row_elems < 0 && b.row_elems < 0)
    return true;
  return a.row_elems >= 0 && b.row_elems >= 0 &&
         gs_same_value(f, defs, a.row_elems, b.row_elems);
}

static bool gs_has_intervening_unsafe_effect(const nyr_func_t *f,
                                             const nyr_cfg_t *cfg,
                                             size_t from_block,
                                             size_t to_block) {
  if (from_block >= cfg->block_count || to_block >= cfg->block_count)
    return true;
  bool *from_dom = calloc(cfg->block_count, sizeof(*from_dom));
  bool *can_reach = calloc(cfg->block_count, sizeof(*can_reach));
  size_t *stack = malloc(cfg->block_count * sizeof(*stack));
  if (!from_dom || !can_reach || !stack) {
    free(from_dom);
    free(can_reach);
    free(stack);
    return true;
  }
  size_t sp = 0;
  can_reach[to_block] = true;
  stack[sp++] = to_block;
  while (sp) {
    size_t b = stack[--sp];
    for (size_t e = cfg->pred_offsets[b]; e < cfg->pred_offsets[b + 1]; ++e) {
      size_t p = cfg->pred_blocks[e];
      if (p == from_block || !nyr_cfg_dominates(cfg, from_block, p) ||
          can_reach[p])
        continue;
      can_reach[p] = true;
      stack[sp++] = p;
    }
  }
  bool unsafe = false;
  for (size_t b = 0; b < cfg->block_count && !unsafe; ++b) {
    if (b != from_block && !can_reach[b])
      continue;
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      nyr_effect_t eff = (nyr_effect_t)(in->effects | nyr_inst_effects(in));
      if (in->op != NYIR_ALLOCA &&
          (in->op == NYIR_CALL ||
           (eff & (NYIR_EFFECT_CALL | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT)))) {
        unsafe = true;
        break;
      }
    }
  }
  free(from_dom);
  free(can_reach);
  free(stack);
  return unsafe;
}

static bool gs_match_header_iv(const nyr_func_t *f, const int *defs,
                               const nyr_cfg_t *cfg, const bool *in_loop,
                               size_t header, size_t preheader, size_t latch,
                               int *iv_out, int *lo_out, int *hi_out,
                               int *iv_next_out, size_t *body_entry_out,
                               size_t *exit_block_out) {
  int iv = -1, lo = -1, iv_next = -1;
  for (size_t i = cfg->block_start[header]; i < cfg->block_end[header]; ++i) {
    const nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI || phi->dst < 0 || phi->phi_incoming_len != 2)
      continue;
    int pre_in = -1, back_in = -1;
    for (size_t k = 0; k < 2; ++k) {
      if (phi->phi_incoming[k].predecessor_label == cfg->block_label[preheader])
        pre_in = phi->phi_incoming[k].value;
      else if (phi->phi_incoming[k].predecessor_label == cfg->block_label[latch])
        back_in = phi->phi_incoming[k].value;
    }
    if (pre_in < 0 || back_in < 0 || defs[back_in] < 0)
      continue;
    const nyr_inst_t *upd = &f->data[(size_t)defs[back_in]];
    if (upd->op != NYIR_ADD_I64 ||
        !in_loop[cfg->inst_block[(size_t)defs[back_in]]])
      continue;
    int step_v = -1;
    if (nyr_vectorize_resolve_value(f, defs, upd->a) == phi->dst)
      step_v = upd->b;
    else if (nyr_vectorize_resolve_value(f, defs, upd->b) == phi->dst)
      step_v = upd->a;
    int64_t step = 0;
    if (step_v >= 0 && nyr_const_i64(f, defs, step_v, &step) && step == 1) {
      iv = phi->dst;
      lo = pre_in;
      iv_next = back_in;
      break;
    }
  }
  if (iv < 0)
    return false;
  size_t ctrl_pc = SIZE_MAX;
  for (size_t i = cfg->block_end[header]; i > cfg->block_start[header]; --i) {
    if (f->data[i - 1].op == NYIR_BR_IF) {
      ctrl_pc = i - 1;
      break;
    }
  }
  if (ctrl_pc == SIZE_MAX)
    return false;
  const nyr_inst_t *br = &f->data[ctrl_pc];
  if (br->a < 0 || br->a >= f->next_value || defs[br->a] < 0)
    return false;
  size_t cmp_pc = (size_t)defs[br->a];
  const nyr_inst_t *cmp = &f->data[cmp_pc];
  if (cmp->op == NYIR_CMP_I64 && cmp->cmp == NYIR_CMP_NE) {
    int64_t zero = 1;
    int inner = nyr_vectorize_resolve_value(f, defs, cmp->a);
    int other = nyr_vectorize_resolve_value(f, defs, cmp->b);
    if (inner >= 0 && other >= 0 && nyr_const_i64(f, defs, other, &zero) &&
        zero == 0 && defs[inner] >= 0) {
      cmp_pc = (size_t)defs[inner];
      cmp = &f->data[cmp_pc];
    }
  }
  if (cmp_pc < cfg->block_start[header] || cmp_pc >= ctrl_pc ||
      cmp->op != NYIR_CMP_I64 || cmp->cmp != NYIR_CMP_LT ||
      nyr_vectorize_resolve_value(f, defs, cmp->a) != iv)
    return false;
  int hi = cmp->b;
  if (hi < 0 || hi >= f->next_value ||
      (defs[hi] >= 0 && in_loop[cfg->inst_block[(size_t)defs[hi]]]))
    return false;
  size_t body_entry = SIZE_MAX, exit_block = SIZE_MAX;
  if (!nyr_cfg_block_for_label(cfg, br->imm, &body_entry) ||
      body_entry == header || !in_loop[body_entry])
    return false;
  if (cfg->succ_offsets[header + 1] - cfg->succ_offsets[header] != 2)
    return false;
  for (size_t e = cfg->succ_offsets[header]; e < cfg->succ_offsets[header + 1];
       ++e) {
    size_t succ = cfg->succ_blocks[e];
    if (succ != body_entry)
      exit_block = succ;
  }
  if (exit_block >= cfg->block_count || in_loop[exit_block])
    return false;
  *iv_out = iv;
  *lo_out = lo;
  *hi_out = hi;
  *iv_next_out = iv_next;
  *body_entry_out = body_entry;
  *exit_block_out = exit_block;
  return true;
}

static bool gs_ptr_proven_mapped(const nyr_func_t *f, const int *defs,
                                 const nyr_cfg_t *cfg, int ptr_base, int lo,
                                 int hi, size_t target_block,
                                 bool need_writable) {
  ptr_base = nyr_vectorize_resolve_value(f, defs, ptr_base);
  if (ptr_base < 0 || ptr_base >= f->next_value)
    return false;
  int64_t lo_c = 0, hi_c = 0;
  bool lo_nonneg =
      (nyr_const_i64(f, defs, lo, &lo_c) && lo_c >= 0) ||
      (defs[lo] >= 0 && f->data[(size_t)defs[lo]].range.has_min &&
       f->data[(size_t)defs[lo]].range.min >= 0);
  if (!lo_nonneg)
    return false;
  int64_t bytes = 0;
  if (known_alloc_bytes(f, defs, ptr_base, &bytes)) {
    if (nyr_const_i64(f, defs, hi, &hi_c) && hi_c >= 0 &&
        hi_c <= bytes / 8)
      return true;
    if (defs[hi] >= 0 && f->data[(size_t)defs[hi]].range.has_max &&
        f->data[(size_t)defs[hi]].range.max >= 0 &&
        f->data[(size_t)defs[hi]].range.max <= bytes / 8)
      return true;
  }
  bool *d_in_loop = calloc(cfg->block_count, sizeof(*d_in_loop));
  if (!d_in_loop)
    return false;
  for (size_t d_latch = 0; d_latch < cfg->block_count; ++d_latch) {
    for (size_t e = cfg->succ_offsets[d_latch];
         e < cfg->succ_offsets[d_latch + 1]; ++e) {
      if (!cfg->backedge_edges[e])
        continue;
      size_t d_hdr = cfg->succ_blocks[e];
      if (d_hdr == d_latch || d_hdr == target_block)
        continue;
      memset(d_in_loop, 0, cfg->block_count * sizeof(*d_in_loop));
      if (!nyr_cfg_natural_loop_blocks(cfg, d_latch, d_hdr, d_in_loop,
                                       cfg->block_count))
        continue;
      size_t d_pre = SIZE_MAX;
      if (!unique_loop_preheader(cfg, d_in_loop, d_hdr, &d_pre))
        continue;
      int d_iv = -1, d_lo = -1, d_hi = -1, d_iv_next = -1;
      size_t d_body = SIZE_MAX, d_exit = SIZE_MAX;
      if (!gs_match_header_iv(f, defs, cfg, d_in_loop, d_hdr, d_pre, d_latch,
                              &d_iv, &d_lo, &d_hi, &d_iv_next, &d_body,
                              &d_exit))
        continue;
      if (!nyr_cfg_dominates(cfg, d_exit, target_block) ||
          !gs_same_value(f, defs, d_lo, lo) ||
          !gs_same_value(f, defs, d_hi, hi))
        continue;
      /*
       * Check that every exit of d_in_loop goes to d_exit and body runs unconditionally
       */
      bool single_exit = true;
      for (size_t b = 0; b < cfg->block_count && single_exit; ++b) {
        if (!d_in_loop[b])
          continue;
        for (size_t se = cfg->succ_offsets[b]; se < cfg->succ_offsets[b + 1];
             ++se) {
          size_t s = cfg->succ_blocks[se];
          if (!d_in_loop[s] && s != d_exit)
            single_exit = false;
        }
      }
      if (!single_exit)
        continue;
      /*
       * Walk unconditional single-path from d_body to d_latch
       */
      bool found_access = false;
      size_t cur = d_body;
      for (size_t steps = 0; steps < cfg->block_count; ++steps) {
        for (size_t i = cfg->block_start[cur]; i < cfg->block_end[cur]; ++i) {
          const nyr_inst_t *in = &f->data[i];
          if (in->op != NYIR_STORE_I64 &&
              (need_writable || in->op != NYIR_LOAD_I64))
            continue;
          if (!gs_is_plain_mem64(in))
            continue;
          gs_addr_t acc = {0};
          if (gs_decompose_addr(f, defs, cfg, d_in_loop, d_hdr, d_pre, d_latch,
                                in->a, d_iv, &acc) &&
              acc.row_elems < 0 && acc.ptr_phi < 0 &&
              gs_same_value(f, defs, acc.base, ptr_base)) {
            found_access = true;
            break;
          }
        }
        if (cur == d_latch)
          break;
        if (cfg->succ_offsets[cur + 1] - cfg->succ_offsets[cur] != 1) {
          found_access = false;
          break;
        }
        cur = cfg->succ_blocks[cfg->succ_offsets[cur]];
        if (!d_in_loop[cur] || cur == d_hdr) {
          found_access = false;
          break;
        }
      }
      if (found_access &&
          !gs_has_intervening_unsafe_effect(f, cfg, d_exit, target_block)) {
        free(d_in_loop);
        return true;
      }
    }
  }
  free(d_in_loop);
  return false;
}

static bool gs_block_pure_no_uses_outside(const gs_ctx_t *c) {
  for (size_t i = 0; i < c->f->len; ++i) {
    size_t b = c->cfg.inst_block[i];
    if (c->in_loop[b])
      continue;
    const nyr_inst_t *in = &c->f->data[i];
    int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (int k = 0; k < 6; ++k) {
      int v = ops[k];
      if (v >= 0 && gs_in_loop(c, v)) {
        if (!c->is_argmin || (v != c->bd_phi && v != c->best_phi))
          return false;
      }
    }
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      int v = in->phi_incoming[k].value;
      if (v >= 0 && gs_in_loop(c, v)) {
        if (!c->is_argmin || (v != c->bd_phi && v != c->best_phi))
          return false;
      }
    }
  }
  return true;
}

static bool gs_match_argmin(gs_ctx_t *c) {
  const nyr_func_t *f = c->f;
  const nyr_cfg_t *cfg = &c->cfg;
  c->is_argmin = true;
  c->bd_phi = c->bd_init = c->best_phi = c->best_init = -1;
  int other_phis[2] = {-1, -1};
  int other_inits[2] = {-1, -1};
  int other_backs[2] = {-1, -1};
  size_t n_other = 0;
  for (size_t i = cfg->block_start[c->header]; i < cfg->block_end[c->header];
       ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_PHI)
      continue;
    if (in->dst == c->iv)
      continue;
    if (in->phi_incoming_len != 2 || n_other >= 2)
      return false;
    int pre_v = -1, back_v = -1;
    for (size_t k = 0; k < 2; ++k) {
      if (in->phi_incoming[k].predecessor_label == cfg->block_label[c->preheader])
        pre_v = in->phi_incoming[k].value;
      else if (in->phi_incoming[k].predecessor_label ==
               cfg->block_label[c->latch])
        back_v = in->phi_incoming[k].value;
    }
    if (pre_v < 0 || back_v < 0 || gs_in_loop(c, pre_v))
      return false;
    other_phis[n_other] = in->dst;
    other_inits[n_other] = pre_v;
    other_backs[n_other] = back_v;
    ++n_other;
  }
  if (n_other != 2)
    return false;
  /*
   * body_entry -> cmp_block / skip_block -> latch
   */
  size_t b0 = c->body_entry;
  if (b0 == c->latch || cfg->succ_offsets[b0 + 1] - cfg->succ_offsets[b0] != 2)
    return false;
  size_t br0_pc = SIZE_MAX;
  for (size_t i = cfg->block_end[b0]; i > cfg->block_start[b0]; --i) {
    if (f->data[i - 1].op == NYIR_BR_IF) {
      br0_pc = i - 1;
      break;
    }
  }
  if (br0_pc == SIZE_MAX)
    return false;
  const nyr_inst_t *br0 = &f->data[br0_pc];
  int gcond_v = gs_resolve(c, br0->a);
  if (gcond_v < 0 || c->defs[gcond_v] < 0)
    return false;
  const nyr_inst_t *gcmp = &f->data[(size_t)c->defs[gcond_v]];
  int64_t zero = 1;
  int g_val = -1;
  bool g_is_eq = false;
  if (gcmp->op == NYIR_CMP_I64 &&
      (gcmp->cmp == NYIR_CMP_EQ || gcmp->cmp == NYIR_CMP_NE)) {
    if (nyr_const_i64(f, c->defs, gcmp->b, &zero) && zero == 0) {
      g_val = gs_resolve(c, gcmp->a);
      g_is_eq = gcmp->cmp == NYIR_CMP_EQ;
    } else if (nyr_const_i64(f, c->defs, gcmp->a, &zero) && zero == 0) {
      g_val = gs_resolve(c, gcmp->b);
      g_is_eq = gcmp->cmp == NYIR_CMP_EQ;
    }
  }
  if (g_val < 0 || c->defs[g_val] < 0 ||
      cfg->inst_block[(size_t)c->defs[g_val]] != b0)
    return false;
  const nyr_inst_t *gload = &f->data[(size_t)c->defs[g_val]];
  if (gload->op != NYIR_LOAD_I64 || !gs_is_plain_mem64(gload) ||
      !gs_decompose_addr(f, c->defs, cfg, c->in_loop, c->header, c->preheader,
                         c->latch, gload->a, c->iv, &c->argmin_guard_addr) ||
      c->argmin_guard_addr.ptr_phi >= 0)
    return false;
  /*
   * Check b0 has no other memory ops or side effects
   */
  for (size_t i = cfg->block_start[b0]; i < cfg->block_end[b0]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL || in->op == NYIR_NOP || in->op == NYIR_BR ||
        in->op == NYIR_BR_IF || in->op == NYIR_COPY || in->op == NYIR_SHL_I64 ||
        in->op == NYIR_MUL_I64 || in->op == NYIR_ADD_I64 ||
        in->dst == gcond_v || in->dst == g_val)
      continue;
    return false;
  }
  size_t t_blk = SIZE_MAX, f_blk = SIZE_MAX;
  if (!nyr_cfg_block_for_label(cfg, br0->imm, &t_blk))
    return false;
  for (size_t e = cfg->succ_offsets[b0]; e < cfg->succ_offsets[b0 + 1]; ++e)
    if (cfg->succ_blocks[e] != t_blk)
      f_blk = cfg->succ_blocks[e];
  size_t cmp_blk = g_is_eq ? t_blk : f_blk;
  size_t skip_blk = g_is_eq ? f_blk : t_blk;
  if (cmp_blk >= cfg->block_count || skip_blk >= cfg->block_count ||
      !c->in_loop[cmp_blk] || !c->in_loop[skip_blk] || cmp_blk == c->latch ||
      cmp_blk == skip_blk)
    return false;
  if (skip_blk != c->latch) {
    if (cfg->succ_offsets[skip_blk + 1] - cfg->succ_offsets[skip_blk] != 1 ||
        cfg->succ_blocks[cfg->succ_offsets[skip_blk]] != c->latch)
      return false;
    for (size_t i = cfg->block_start[skip_blk]; i < cfg->block_end[skip_blk];
         ++i) {
      nyr_op_t op = f->data[i].op;
      if (op != NYIR_LABEL && op != NYIR_NOP && op != NYIR_BR && op != NYIR_COPY)
        return false;
    }
  }
  if (cfg->succ_offsets[cmp_blk + 1] - cfg->succ_offsets[cmp_blk] != 1 ||
      cfg->succ_blocks[cfg->succ_offsets[cmp_blk]] != c->latch)
    return false;
  /*
   * Identify cand load, lt compare, and two selects in cmp_blk
   */
  int cand_val = -1, lt_cond = -1;
  int sel_bd = -1, sel_best = -1;
  int bd_idx = -1;
  for (size_t i = cfg->block_start[cmp_blk]; i < cfg->block_end[cmp_blk]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LOAD_I64) {
      if (cand_val >= 0 || !gs_is_plain_mem64(in) ||
          !gs_decompose_addr(f, c->defs, cfg, c->in_loop, c->header,
                             c->preheader, c->latch, in->a, c->iv,
                             &c->argmin_cand_addr) ||
          c->argmin_cand_addr.ptr_phi >= 0)
        return false;
      cand_val = in->dst;
    } else if (in->op == NYIR_CMP_I64) {
      int a = gs_resolve(c, in->a), b = gs_resolve(c, in->b);
      if (lt_cond >= 0 || cand_val < 0)
        return false;
      for (int k = 0; k < 2; ++k) {
        if ((in->cmp == NYIR_CMP_LT && a == cand_val &&
             b == other_phis[k]) ||
            (in->cmp == NYIR_CMP_GT && a == other_phis[k] &&
             b == cand_val)) {
          bd_idx = k;
          lt_cond = in->dst;
        }
      }
      if (lt_cond < 0)
        return false;
    } else if (in->op == NYIR_SELECT_I64) {
      if (lt_cond < 0 || gs_resolve(c, in->a) != lt_cond)
        return false;
      int tv = gs_resolve(c, in->b), fv = gs_resolve(c, in->c);
      if (tv == cand_val && fv == other_phis[bd_idx])
        sel_bd = in->dst;
      else if (tv == c->iv && fv == other_phis[1 - bd_idx])
        sel_best = in->dst;
      else
        return false;
    } else if (in->op == NYIR_LABEL || in->op == NYIR_NOP ||
               in->op == NYIR_COPY || in->op == NYIR_SHL_I64 ||
               in->op == NYIR_MUL_I64 || in->op == NYIR_ADD_I64 ||
               in->op == NYIR_BR) {
      continue;
    } else {
      return false;
    }
  }
  if (cand_val < 0 || lt_cond < 0 || sel_bd < 0 || sel_best < 0 || bd_idx < 0)
    return false;
  c->bd_phi = other_phis[bd_idx];
  c->bd_init = other_inits[bd_idx];
  c->best_phi = other_phis[1 - bd_idx];
  c->best_init = other_inits[1 - bd_idx];
  int bd_back = other_backs[bd_idx];
  int best_back = other_backs[1 - bd_idx];
  if (c->defs[bd_back] < 0 || c->defs[best_back] < 0 ||
      cfg->inst_block[(size_t)c->defs[bd_back]] != c->latch ||
      cfg->inst_block[(size_t)c->defs[best_back]] != c->latch)
    return false;
  const nyr_inst_t *phi_bd_next = &f->data[(size_t)c->defs[bd_back]];
  const nyr_inst_t *phi_best_next = &f->data[(size_t)c->defs[best_back]];
  if (phi_bd_next->op != NYIR_PHI || phi_bd_next->phi_incoming_len != 2 ||
      phi_best_next->op != NYIR_PHI || phi_best_next->phi_incoming_len != 2)
    return false;
  int64_t cmp_lbl = cfg->block_label[cmp_blk];
  int64_t skip_lbl = cfg->block_label[skip_blk];
  bool bd_ok = false, best_ok = false;
  for (size_t k = 0; k < 2; ++k) {
    int64_t l0 = phi_bd_next->phi_incoming[k].predecessor_label;
    int64_t l1 = phi_bd_next->phi_incoming[1 - k].predecessor_label;
    if (l0 == cmp_lbl &&
        gs_resolve(c, phi_bd_next->phi_incoming[k].value) == sel_bd &&
        l1 == skip_lbl &&
        gs_resolve(c, phi_bd_next->phi_incoming[1 - k].value) == c->bd_phi)
      bd_ok = true;
  }
  for (size_t k = 0; k < 2; ++k) {
    int64_t l0 = phi_best_next->phi_incoming[k].predecessor_label;
    int64_t l1 = phi_best_next->phi_incoming[1 - k].predecessor_label;
    if (l0 == cmp_lbl &&
        gs_resolve(c, phi_best_next->phi_incoming[k].value) == sel_best &&
        l1 == skip_lbl &&
        gs_resolve(c, phi_best_next->phi_incoming[1 - k].value) == c->best_phi)
      best_ok = true;
  }
  if (!bd_ok || !best_ok)
    return false;
  /*
   * Check latch has only those two PHIs, iv_next, and BR header
   */
  for (size_t i = cfg->block_start[c->latch]; i < cfg->block_end[c->latch];
       ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL || in->op == NYIR_NOP || in->op == NYIR_BR ||
        in->dst == c->iv_next || in->dst == bd_back || in->dst == best_back)
      continue;
    return false;
  }
  /*
   * Check no other loop blocks and no unsafe escaping uses
   */
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!c->in_loop[b])
      continue;
    if (b != c->header && b != b0 && b != cmp_blk && b != skip_blk &&
        b != c->latch)
      return false;
  }
  if (!gs_block_pure_no_uses_outside(c))
    return false;
  if (c->argmin_cand_addr.row_elems >= 0 ||
      !gs_ptr_proven_mapped(f, c->defs, cfg, c->argmin_cand_addr.base, c->lo,
                            c->hi, c->header, false))
    return false;
  return true;
}

static bool gs_vec_op_supported(const gs_ctx_t *c, const nyr_inst_t *in,
                                bool *allow_addr_only) {
  if (allow_addr_only)
    *allow_addr_only = false;
  switch (in->op) {
  case NYIR_LABEL:
  case NYIR_NOP:
  case NYIR_CONST_I64:
  case NYIR_COPY:
  case NYIR_BR:
  case NYIR_BR_IF:
  case NYIR_ADD_I64:
  case NYIR_SUB_I64:
  case NYIR_AND_I64:
  case NYIR_OR_I64:
  case NYIR_XOR_I64:
  case NYIR_MUL_I64:
  case NYIR_CMP_I64:
    return true;
  case NYIR_SHL_I64: {
    int64_t sh = -1;
    return nyr_const_i64(c->f, c->defs, in->b, &sh) && sh >= 0 && sh <= 63;
  }
  case NYIR_LOAD_I64:
  case NYIR_STORE_I64:
    return gs_is_plain_mem64(in);
  default:
    return false;
  }
}

static bool gs_match_cond_store(gs_ctx_t *c) {
  const nyr_func_t *f = c->f;
  const nyr_cfg_t *cfg = &c->cfg;
  c->is_argmin = false;
  c->ptr_phi_count = 0;
  c->chain_len = 0;
  c->guard_count = 0;
  c->alias_count = 0;
  c->store_val = -1;
  for (size_t i = cfg->block_start[c->header]; i < cfg->block_end[c->header];
       ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_PHI || in->dst == c->iv)
      continue;
    int p_init = -1, p_next = -1;
    if (c->ptr_phi_count >= GS_MAX_PTR_PHIS ||
        !gs_is_ptr_phi(f, c->defs, cfg, c->in_loop, c->header, c->preheader,
                       c->latch, in->dst, &p_init, &p_next))
      return false;
    c->ptr_phis[c->ptr_phi_count++] = (gs_ptr_phi_t){
        .phi_dst = in->dst, .init_val = p_init, .next_val = p_next};
  }
  /*
   * Latch must have no PHIs and only update iv + ptr_phis
   */
  for (size_t i = cfg->block_start[c->latch]; i < cfg->block_end[c->latch];
       ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL || in->op == NYIR_NOP || in->op == NYIR_BR ||
        in->dst == c->iv_next)
      continue;
    bool is_p = false;
    for (size_t k = 0; k < c->ptr_phi_count; ++k)
      if (in->dst == c->ptr_phis[k].next_val)
        is_p = true;
    if (is_p)
      continue;
    return false;
  }
  /*
   * Walk guard chain body_entry -> ... -> store_block -> latch
   */
  size_t cur = c->body_entry;
  bool *visited = calloc(cfg->block_count, sizeof(*visited));
  if (!visited)
    return false;
  while (cur != c->latch) {
    if (cur >= cfg->block_count || !c->in_loop[cur] || cur == c->header ||
        visited[cur] || c->chain_len >= GS_MAX_GUARDS + 1) {
      free(visited);
      return false;
    }
    visited[cur] = true;
    c->chain_blocks[c->chain_len++] = cur;
    size_t sb = cfg->succ_offsets[cur], se = cfg->succ_offsets[cur + 1];
    if (se - sb == 1) {
      if (cfg->succ_blocks[sb] != c->latch) {
        free(visited);
        return false;
      }
      break;
    }
    if (se - sb != 2 || c->guard_count >= GS_MAX_GUARDS) {
      free(visited);
      return false;
    }
    size_t br_pc = SIZE_MAX;
    for (size_t i = cfg->block_end[cur]; i > cfg->block_start[cur]; --i) {
      if (f->data[i - 1].op == NYIR_BR_IF) {
        br_pc = i - 1;
        break;
      }
    }
    size_t t_blk = SIZE_MAX, f_blk = SIZE_MAX;
    if (br_pc == SIZE_MAX ||
        !nyr_cfg_block_for_label(cfg, f->data[br_pc].imm, &t_blk)) {
      free(visited);
      return false;
    }
    for (size_t e = sb; e < se; ++e)
      if (cfg->succ_blocks[e] != t_blk)
        f_blk = cfg->succ_blocks[e];
    int cond_v = gs_resolve(c, f->data[br_pc].a);
    if (cond_v < 0 || c->defs[cond_v] < 0 ||
        f->data[(size_t)c->defs[cond_v]].op != NYIR_CMP_I64) {
      free(visited);
      return false;
    }
    if (t_blk == c->latch && f_blk != c->latch) {
      c->guard_conds[c->guard_count] = cond_v;
      c->guard_invert[c->guard_count] = true;
      c->guard_count++;
      cur = f_blk;
    } else if (f_blk == c->latch && t_blk != c->latch) {
      c->guard_conds[c->guard_count] = cond_v;
      c->guard_invert[c->guard_count] = false;
      c->guard_count++;
      cur = t_blk;
    } else {
      free(visited);
      return false;
    }
  }
  /*
   * Ensure no stray blocks inside loop
   */
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (c->in_loop[b] && b != c->header && b != c->latch && !visited[b]) {
      free(visited);
      return false;
    }
  }
  free(visited);
  if (c->guard_count == 0 || c->chain_len < 2)
    return false;
  /*
   * Validate all instructions in chain_blocks; store only in final block
   */
  size_t store_blk = c->chain_blocks[c->chain_len - 1];
  bool saw_store = false;
  bool *is_addr_val = calloc((size_t)f->next_value + 1, sizeof(*is_addr_val));
  if (!is_addr_val)
    return false;
  for (size_t bi = 0; bi < c->chain_len; ++bi) {
    size_t b = c->chain_blocks[bi];
    for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (!gs_vec_op_supported(c, in, NULL)) {
        free(is_addr_val);
        return false;
      }
      if (in->op == NYIR_LOAD_I64) {
        gs_addr_t acc = {0};
        if (!gs_decompose_addr(f, c->defs, cfg, c->in_loop, c->header,
                               c->preheader, c->latch, in->a, c->iv, &acc)) {
          free(is_addr_val);
          return false;
        }
        if (in->a >= 0 && in->a < f->next_value)
          is_addr_val[in->a] = true;
        if (bi > 0) {
          /*
           * Conditional load must be proven mapped
           */
          if (acc.row_elems >= 0 || acc.ptr_phi >= 0 ||
              !gs_ptr_proven_mapped(f, c->defs, cfg, acc.base, c->lo, c->hi,
                                    c->header, false)) {
            free(is_addr_val);
            return false;
          }
        }
        bool dup = false;
        for (size_t k = 0; k < c->alias_count; ++k)
          if (gs_same_addr(f, c->defs, c->alias_addrs[k], acc))
            dup = true;
        if (!dup) {
          if (c->alias_count >= GS_MAX_ALIAS) {
            free(is_addr_val);
            return false;
          }
          c->alias_addrs[c->alias_count++] = acc;
        }
      } else if (in->op == NYIR_STORE_I64) {
        if (b != store_blk || saw_store) {
          free(is_addr_val);
          return false;
        }
        if (!gs_decompose_addr(f, c->defs, cfg, c->in_loop, c->header,
                               c->preheader, c->latch, in->a, c->iv,
                               &c->store_addr)) {
          free(is_addr_val);
          return false;
        }
        if (in->a >= 0 && in->a < f->next_value)
          is_addr_val[in->a] = true;
        c->store_val = in->c;
        saw_store = true;
      }
    }
  }
  free(is_addr_val);
  if (!saw_store || c->store_val < 0)
    return false;
  if (c->store_addr.row_elems >= 0 || c->store_addr.ptr_phi >= 0 ||
      !gs_ptr_proven_mapped(f, c->defs, cfg, c->store_addr.base, c->lo, c->hi,
                            c->header, true))
    return false;
  if (!gs_block_pure_no_uses_outside(c))
    return false;
  return true;
}

static bool gs_analyse(gs_ctx_t *c, size_t latch, size_t header) {
  const nyr_func_t *f = c->f;
  const nyr_cfg_t *cfg = &c->cfg;
  c->header = header;
  c->latch = latch;
  free(c->in_loop);
  c->in_loop = NULL;
  if (latch == header || cfg->block_label[header] < 0 ||
      cfg->block_label[latch] < 0)
    return false;
  for (size_t d = 0; d < c->done_count; ++d)
    if (c->done_headers[d] == cfg->block_label[header])
      return false;
  if (cfg->succ_offsets[latch + 1] - cfg->succ_offsets[latch] != 1 ||
      cfg->succ_blocks[cfg->succ_offsets[latch]] != header)
    return false;
  c->in_loop = calloc(cfg->block_count, sizeof(*c->in_loop));
  if (!c->in_loop || !nyr_cfg_natural_loop_blocks(cfg, latch, header, c->in_loop,
                                                  cfg->block_count))
    return false;
  if (!unique_loop_preheader(cfg, c->in_loop, header, &c->preheader) ||
      cfg->block_label[c->preheader] < 0)
    return false;
  if (!gs_match_header_iv(f, c->defs, cfg, c->in_loop, header, c->preheader,
                          latch, &c->iv, &c->lo, &c->hi, &c->iv_next,
                          &c->body_entry, &c->exit_block))
    return false;
  /*
   * Never re-vectorize the scalar remainder of an already-vectorized loop
   */
  int lo_r = gs_resolve(c, c->lo);
  const nyr_inst_t *lod = nyr_value_def(f, c->defs, lo_r);
  if (lod && lod->op == NYIR_PHI &&
      cfg->inst_block[(size_t)c->defs[lo_r]] == c->preheader)
    return false;
  int64_t lo_c = 0, hi_c = 0;
  if (nyr_const_i64(f, c->defs, c->lo, &lo_c) &&
      nyr_const_i64(f, c->defs, c->hi, &hi_c) && hi_c - lo_c < 4)
    return false;
  for (size_t b = 0; b < cfg->block_count; ++b) {
    if (!c->in_loop[b] || b == header)
      continue;
    for (size_t e = cfg->succ_offsets[b]; e < cfg->succ_offsets[b + 1]; ++e)
      if (!c->in_loop[cfg->succ_blocks[e]])
        return false;
  }
  return gs_match_argmin(c) || gs_match_cond_store(c);
}

static int gs_emit_eff_base(nyr_func_t *f, gs_addr_t addr) {
  if (addr.ptr_phi >= 0 || addr.row_elems < 0)
    return addr.base;
  int row_bytes = fu_i64(f, NYIR_SHL_I64, addr.row_elems,
                         fu_const_value(f, 3), NYIR_CMP_EQ);
  if (row_bytes < 0)
    return -1;
  return fu_i64(f, NYIR_ADD_I64, addr.base, row_bytes, NYIR_CMP_EQ);
}

static int gs_emit_slice_start(nyr_func_t *f, const int *defs, gs_addr_t addr,
                               int lo) {
  if (addr.ptr_phi >= 0)
    return addr.ptr_init;
  int eff = gs_emit_eff_base(f, addr);
  if (eff < 0)
    return -1;
  int64_t lo_c = 0;
  if (nyr_const_i64(f, defs, lo, &lo_c) && lo_c == 0)
    return eff;
  int lo_bytes = fu_i64(f, NYIR_SHL_I64, lo, fu_const_value(f, 3), NYIR_CMP_EQ);
  if (lo_bytes < 0)
    return -1;
  return fu_i64(f, NYIR_ADD_I64, eff, lo_bytes, NYIR_CMP_EQ);
}

static bool gs_retarget_header_and_preheader(gs_ctx_t *c, int64_t vp,
                                             int64_t vx, const int *phi_dsts,
                                             const int *resumes,
                                             size_t phi_count) {
  nyr_func_t *f = c->f;
  const nyr_cfg_t *cfg = &c->cfg;
  const int64_t pre_label = cfg->block_label[c->preheader];
  const int64_t header_label = cfg->block_label[c->header];
  for (size_t i = cfg->block_start[c->header]; i < cfg->block_end[c->header];
       ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_PHI)
      continue;
    int new_v = -1;
    for (size_t k = 0; k < phi_count; ++k)
      if (in->dst == phi_dsts[k])
        new_v = resumes[k];
    if (new_v < 0)
      continue;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].predecessor_label == pre_label) {
        in->phi_incoming[k].predecessor_label = vx;
        in->phi_incoming[k].value = new_v;
      }
    nyr_clear_derived_facts(in);
  }
  bool retargeted = false, explicit_branch = false;
  for (size_t i = cfg->block_start[c->preheader];
       i < cfg->block_end[c->preheader]; ++i) {
    nyr_inst_t *in = &f->data[i];
    if ((in->op == NYIR_BR || in->op == NYIR_BR_IF) &&
        in->imm == header_label) {
      in->imm = vp;
      retargeted = true;
    }
    if (in->op == NYIR_BR)
      explicit_branch = true;
  }
  if (!explicit_branch) {
    size_t at = cfg->block_end[c->preheader];
    if (!nir_ensure_inst_space(f, 1))
      return false;
    memmove(&f->data[at + 1], &f->data[at], (f->len - at) * sizeof(*f->data));
    f->len += 1;
    f->data[at] = (nyr_inst_t){.op = NYIR_BR,
                               .dst = -1,
                               .a = -1,
                               .b = -1,
                               .c = -1,
                               .d = -1,
                               .e = -1,
                               .f = -1,
                               .imm = vp};
    f->data[at].effects = nyr_inst_effects(&f->data[at]);
    retargeted = true;
  }
  return retargeted;
}

static bool gs_emit_argmin(gs_ctx_t *c) {
  nyr_func_t *f = c->f;
  int64_t base = nyr_fresh_label(f);
  if (base < 0)
    return false;
  const int64_t vp = base, vps = base + 1, vp_ok = base + 2,
                v_hdr = base + 3, v_body = base + 4, v_red = base + 5,
                vx = base + 6;
  bool ok = nyr_emit_ctl(f, NYIR_LABEL, -1, vp);
  int n = fu_i64(f, NYIR_SUB_I64, c->hi, c->lo, NYIR_CMP_EQ);
  int guard = fu_i64(f, NYIR_CMP_I64, n, fu_const_value(f, 3), NYIR_CMP_GT);
  ok = ok && n >= 0 && guard >= 0 &&
       nyr_emit_ctl(f, NYIR_BR_IF, guard, vp_ok) &&
       nyr_emit_ctl(f, NYIR_BR, -1, vps) && nyr_emit_ctl(f, NYIR_LABEL, -1, vps) &&
       nyr_emit_ctl(f, NYIR_BR, -1, vx) && nyr_emit_ctl(f, NYIR_LABEL, -1, vp_ok);
  if (!ok)
    return false;
  int vend = fu_i64(f, NYIR_ADD_I64, c->lo,
                    fu_i64(f, NYIR_AND_I64, n, fu_const_value(f, -4),
                           NYIR_CMP_EQ),
                    NYIR_CMP_EQ);
  int zero_s = fu_const_value(f, 0);
  int zero_v = fu_emit(f, NYIR_VEC8_SET1_I64, zero_s, -1, -1, 0, NYIR_CMP_EQ,
                       NYIR_SCALAR_UNKNOWN);
  int bd_init_v = fu_emit(f, NYIR_VEC8_SET1_I64, c->bd_init, -1, -1, 0,
                          NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
  int best_init_v = fu_emit(f, NYIR_VEC8_SET1_I64, c->best_init, -1, -1, 0,
                            NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
  int guard_base = gs_emit_eff_base(f, c->argmin_guard_addr);
  int cand_base = gs_emit_eff_base(f, c->argmin_cand_addr);
  int iv_init_v = f->next_value++;
  int step4_v = f->next_value++;
  int64_t lo_c = 0;
  bool lo_const = nyr_const_i64(f, c->defs, c->lo, &lo_c);
  size_t ins = 0;
  if (vend < 0 || zero_s < 0 || zero_v < 0 || bd_init_v < 0 ||
      best_init_v < 0 || guard_base < 0 || cand_base < 0 ||
      !emit_vec8_iv_init(f, f->len, lo_const, lo_c, c->lo, 1, iv_init_v,
                         step4_v, &ins))
    return false;
  /*
   * Top-tested header avoids critical backedge spills on vector PHIs
   */
  if (!nyr_emit_ctl(f, NYIR_BR, -1, v_hdr) ||
      !nyr_emit_ctl(f, NYIR_LABEL, -1, v_hdr))
    return false;
  size_t vu_at = SIZE_MAX, viv_at = SIZE_MAX, vbd_at = SIZE_MAX,
         vbest_at = SIZE_MAX;
  int vu = fu_phi(f, vp_ok, c->lo, v_body, -1, &vu_at);
  int viv = fu_phi(f, vp_ok, iv_init_v, v_body, -1, &viv_at);
  int vbd = fu_phi(f, vp_ok, bd_init_v, v_body, -1, &vbd_at);
  int vbest = fu_phi(f, vp_ok, best_init_v, v_body, -1, &vbest_at);
  int cont = fu_i64(f, NYIR_CMP_I64, vu, vend, NYIR_CMP_LT);
  if (vu < 0 || viv < 0 || vbd < 0 || vbest < 0 || cont < 0 ||
      !nyr_emit_ctl(f, NYIR_BR_IF, cont, v_body) ||
      !nyr_emit_ctl(f, NYIR_BR, -1, v_red) ||
      !nyr_emit_ctl(f, NYIR_LABEL, -1, v_body))
    return false;
  int u_bytes = fu_i64(f, NYIR_SHL_I64, vu, fu_const_value(f, 3), NYIR_CMP_EQ);
  int g_addr = fu_i64(f, NYIR_ADD_I64, guard_base, u_bytes, NYIR_CMP_EQ);
  int g_v = fu_emit(f, NYIR_VEC8_LOAD_I64, g_addr, -1, -1, 0, NYIR_CMP_EQ,
                    NYIR_SCALAR_UNKNOWN);
  int m_undone = fu_emit(f, NYIR_VEC8_CMP_I64, g_v, zero_v, -1, 0, NYIR_CMP_EQ,
                         NYIR_SCALAR_UNKNOWN);
  int c_addr = fu_i64(f, NYIR_ADD_I64, cand_base, u_bytes, NYIR_CMP_EQ);
  int c_v = fu_emit(f, NYIR_VEC8_LOAD_I64, c_addr, -1, -1, 0, NYIR_CMP_EQ,
                    NYIR_SCALAR_UNKNOWN);
  int m_lt = fu_emit(f, NYIR_VEC8_CMP_I64, c_v, vbd, -1, 0, NYIR_CMP_LT,
                     NYIR_SCALAR_UNKNOWN);
  int m_take = fu_emit(f, NYIR_VEC8_AND_I64, m_undone, m_lt, -1, 0, NYIR_CMP_EQ,
                       NYIR_SCALAR_UNKNOWN);
  int vbd_next = fu_emit(f, NYIR_VEC8_SELECT_I64, m_take, c_v, vbd, 0,
                         NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
  int vbest_next = fu_emit(f, NYIR_VEC8_SELECT_I64, m_take, viv, vbest, 0,
                           NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
  int viv_next = fu_emit(f, NYIR_VEC8_ADD_I64, viv, step4_v, -1, 0, NYIR_CMP_EQ,
                         NYIR_SCALAR_UNKNOWN);
  int vu_next = fu_i64(f, NYIR_ADD_I64, vu, fu_const_value(f, 4), NYIR_CMP_EQ);
  if (u_bytes < 0 || g_addr < 0 || g_v < 0 || m_undone < 0 || c_addr < 0 ||
      c_v < 0 || m_lt < 0 || m_take < 0 || vbd_next < 0 || vbest_next < 0 ||
      viv_next < 0 || vu_next < 0 || !nyr_emit_ctl(f, NYIR_BR, -1, v_hdr))
    return false;
  f->data[vu_at].phi_incoming[1].value = vu_next;
  f->data[viv_at].phi_incoming[1].value = viv_next;
  f->data[vbd_at].phi_incoming[1].value = vbd_next;
  f->data[vbest_at].phi_incoming[1].value = vbest_next;

  if (!nyr_emit_ctl(f, NYIR_LABEL, -1, v_red))
    return false;
  int slot_bd = fu_emit(f, NYIR_ALLOCA, -1, -1, -1, 32, NYIR_CMP_EQ,
                        NYIR_SCALAR_POINTER);
  int slot_best = fu_emit(f, NYIR_ALLOCA, -1, -1, -1, 32, NYIR_CMP_EQ,
                          NYIR_SCALAR_POINTER);
  int st0 = fu_emit(f, NYIR_VEC8_STORE_I64, slot_bd, vbd, -1, 0,
                    NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
  if (st0 >= 0)
    f->data[f->len - 1].dst = -1;
  int st1 = fu_emit(f, NYIR_VEC8_STORE_I64, slot_best, vbest, -1, 0,
                    NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN);
  if (st1 >= 0)
    f->data[f->len - 1].dst = -1;
  if (slot_bd < 0 || slot_best < 0)
    return false;
  int cur_bd = c->bd_init, cur_best = c->best_init;
  for (int lane = 0; lane < 4; ++lane) {
    int p_bd = slot_bd, p_best = slot_best;
    if (lane > 0) {
      int off = fu_const_value(f, (int64_t)lane * 8);
      p_bd = fu_i64(f, NYIR_ADD_I64, slot_bd, off, NYIR_CMP_EQ);
      p_best = fu_i64(f, NYIR_ADD_I64, slot_best, off, NYIR_CMP_EQ);
    }
    int dk = fu_i64(f, NYIR_LOAD_I64, p_bd, -1, NYIR_CMP_EQ);
    int bk = fu_i64(f, NYIR_LOAD_I64, p_best, -1, NYIR_CMP_EQ);
    int lt = fu_i64(f, NYIR_CMP_I64, dk, cur_bd, NYIR_CMP_LT);
    int eq = fu_i64(f, NYIR_CMP_I64, dk, cur_bd, NYIR_CMP_EQ);
    int blt = fu_i64(f, NYIR_CMP_I64, bk, cur_best, NYIR_CMP_LT);
    int tied = fu_i64(f, NYIR_AND_I64, eq, blt, NYIR_CMP_EQ);
    int take = fu_i64(f, NYIR_OR_I64, lt, tied, NYIR_CMP_EQ);
    cur_bd = fu_emit(f, NYIR_SELECT_I64, take, dk, cur_bd, 0, NYIR_CMP_EQ,
                     NYIR_SCALAR_I64_RAW);
    cur_best = fu_emit(f, NYIR_SELECT_I64, take, bk, cur_best, 0, NYIR_CMP_EQ,
                       NYIR_SCALAR_I64_RAW);
    if (cur_bd < 0 || cur_best < 0)
      return false;
  }
  if (!nyr_emit_ctl(f, NYIR_BR, -1, vx) ||
      !nyr_emit_ctl(f, NYIR_LABEL, -1, vx))
    return false;
  int res_iv = fu_phi(f, vps, c->lo, v_red, vend, NULL);
  int res_bd = fu_phi(f, vps, c->bd_init, v_red, cur_bd, NULL);
  int res_best = fu_phi(f, vps, c->best_init, v_red, cur_best, NULL);
  if (res_iv < 0 || res_bd < 0 || res_best < 0 ||
      !nyr_emit_ctl(f, NYIR_BR, -1, c->cfg.block_label[c->header]))
    return false;
  int phi_dsts[3] = {c->iv, c->bd_phi, c->best_phi};
  int resumes[3] = {res_iv, res_bd, res_best};
  return gs_retarget_header_and_preheader(c, vp, vx, phi_dsts, resumes, 3);
}

static int gs_vec_operand(gs_ctx_t *c, int *vmap, int *bcast, int orig_values,
                          int v) {
  v = gs_resolve(c, v);
  if (v < 0 || v >= orig_values)
    return -1;
  if (vmap[v] >= 0)
    return vmap[v];
  if (gs_in_loop(c, v))
    return -1;
  if (bcast[v] < 0)
    bcast[v] = fu_emit(c->f, NYIR_VEC8_SET1_I64, v, -1, -1, 0, NYIR_CMP_EQ,
                       NYIR_SCALAR_UNKNOWN);
  return bcast[v];
}

static int gs_emit_vec_addr(nyr_func_t *f, gs_addr_t acc, int eff_base,
                            int u_bytes, const int *vp_phi,
                            const gs_ptr_phi_t *ptr_phis, size_t ptr_phi_count) {
  if (acc.ptr_phi >= 0) {
    for (size_t k = 0; k < ptr_phi_count; ++k)
      if (ptr_phis[k].phi_dst == acc.ptr_phi)
        return vp_phi[k];
    return -1;
  }
  return fu_i64(f, NYIR_ADD_I64, eff_base, u_bytes, NYIR_CMP_EQ);
}

static bool gs_emit_vec_slice(gs_ctx_t *c, const int *roots, size_t nroots,
                              int orig_values, int u_bytes, const int *vp_phi,
                              const int *alias_eff, int *vmap, int *bcast,
                              int *loaded_store_vec) {
  nyr_func_t *f = c->f;
  for (int v = 0; v < orig_values; ++v)
    vmap[v] = -1;
  if (loaded_store_vec)
    *loaded_store_vec = -1;
  bool *need_vec = calloc((size_t)orig_values + 1, sizeof(*need_vec));
  if (!need_vec)
    return false;
  for (size_t r = 0; r < nroots; ++r) {
    int rr = gs_resolve(c, roots[r]);
    if (rr >= 0 && rr < orig_values && gs_in_loop(c, rr))
      need_vec[rr] = true;
  }
  for (size_t bi = c->chain_len; bi > 0; --bi) {
    size_t b = c->chain_blocks[bi - 1];
    for (size_t i = c->cfg.block_end[b]; i > c->cfg.block_start[b]; --i) {
      const nyr_inst_t *in = &f->data[i - 1];
      if (in->dst < 0 || in->dst >= orig_values || !need_vec[in->dst])
        continue;
      if (in->op == NYIR_LOAD_I64 || in->op == NYIR_CONST_I64)
        continue;
      if (in->op == NYIR_COPY) {
        int ra = gs_resolve(c, in->a);
        if (ra >= 0 && ra < orig_values && gs_in_loop(c, ra))
          need_vec[ra] = true;
        continue;
      }
      int ra = gs_resolve(c, in->a);
      int rb = in->op == NYIR_SHL_I64 ? -1 : gs_resolve(c, in->b);
      if (ra >= 0 && ra < orig_values && gs_in_loop(c, ra))
        need_vec[ra] = true;
      if (rb >= 0 && rb < orig_values && gs_in_loop(c, rb))
        need_vec[rb] = true;
    }
  }

  bool ok = true;
  for (size_t bi = 0; bi < c->chain_len && ok; ++bi) {
    size_t b = c->chain_blocks[bi];
    for (size_t i = c->cfg.block_start[b]; i < c->cfg.block_end[b] && ok; ++i) {
      /*
       * Every emit below appends to f and can move its storage, so read the
       * instruction from a copy.
       */
      const nyr_inst_t source = f->data[i];
      const nyr_inst_t *in = &source;
      if (in->dst < 0 || in->dst >= orig_values || !need_vec[in->dst])
        continue;
      if (in->op == NYIR_COPY) {
        int rv = gs_resolve(c, in->a);
        if (rv == c->iv || !gs_in_loop(c, rv))
          continue;
        vmap[in->dst] = vmap[rv];
        continue;
      }
      if (in->op == NYIR_LOAD_I64) {
        gs_addr_t acc = {0};
        if (!gs_decompose_addr(f, c->defs, &c->cfg, c->in_loop, c->header,
                               c->preheader, c->latch, in->a, c->iv, &acc)) {
          ok = false;
          break;
        }
        int eff = -1;
        if (acc.ptr_phi < 0) {
          for (size_t k = 0; k < c->alias_count; ++k)
            if (gs_same_addr(f, c->defs, c->alias_addrs[k], acc))
              eff = alias_eff[k];
        }
        int vaddr = gs_emit_vec_addr(f, acc, eff, u_bytes, vp_phi, c->ptr_phis,
                                     c->ptr_phi_count);
        int ldv = vaddr >= 0 ? fu_emit(f, NYIR_VEC8_LOAD_I64, vaddr, -1, -1, 0,
                                       NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN)
                             : -1;
        if (ldv < 0) {
          ok = false;
          break;
        }
        vmap[in->dst] = ldv;
        if (loaded_store_vec && gs_same_addr(f, c->defs, acc, c->store_addr))
          *loaded_store_vec = ldv;
        continue;
      }
      if (in->op == NYIR_SHL_I64) {
        int64_t sh = 0;
        (void)nyr_const_i64(f, c->defs, in->b, &sh);
        int va = gs_vec_operand(c, vmap, bcast, orig_values, in->a);
        vmap[in->dst] = va >= 0 ? fu_emit(f, NYIR_VEC8_SHL_I64, va, -1, -1, sh,
                                          NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN)
                                : -1;
        if (vmap[in->dst] < 0)
          ok = false;
        continue;
      }
      if (in->op == NYIR_CMP_I64) {
        int va = gs_vec_operand(c, vmap, bcast, orig_values, in->a);
        int vb = gs_vec_operand(c, vmap, bcast, orig_values, in->b);
        nyr_cmp_t cmp_op = in->cmp;
        for (size_t g = 0; g < c->guard_count; ++g)
          if (c->guard_conds[g] == in->dst && c->guard_invert[g])
            cmp_op = gs_invert_cmp(cmp_op);
        vmap[in->dst] = (va >= 0 && vb >= 0)
                            ? fu_emit(f, NYIR_VEC8_CMP_I64, va, vb, -1, 0,
                                      cmp_op, NYIR_SCALAR_UNKNOWN)
                            : -1;
        if (vmap[in->dst] < 0)
          ok = false;
        continue;
      }
      nyr_op_t vop = vec_i64_bin(in->op, 4);
      int va = gs_vec_operand(c, vmap, bcast, orig_values, in->a);
      int vb = gs_vec_operand(c, vmap, bcast, orig_values, in->b);
      vmap[in->dst] = (vop != NYIR_NOP && va >= 0 && vb >= 0)
                          ? fu_emit(f, vop, va, vb, -1, 0, NYIR_CMP_EQ,
                                    NYIR_SCALAR_UNKNOWN)
                          : -1;
      if (vmap[in->dst] < 0)
        ok = false;
    }
  }
  free(need_vec);
  return ok;
}

static bool gs_emit_cond_store(gs_ctx_t *c) {
  nyr_func_t *f = c->f;
  int64_t base = nyr_fresh_label(f);
  if (base < 0)
    return false;
  const int64_t vp = base, vps = base + 1, vp_ok = base + 2,
                v_hdr = base + 3, v_body = base + 4, vx = base + 5;
  int orig_values = f->next_value;
  int *vmap = malloc((size_t)orig_values * sizeof(*vmap));
  int *bcast = malloc((size_t)orig_values * sizeof(*bcast));
  if (!vmap || !bcast) {
    free(vmap);
    free(bcast);
    return false;
  }
  for (int v = 0; v < orig_values; ++v)
    vmap[v] = bcast[v] = -1;

  bool ok = nyr_emit_ctl(f, NYIR_LABEL, -1, vp);
  int n = fu_i64(f, NYIR_SUB_I64, c->hi, c->lo, NYIR_CMP_EQ);
  int guard = fu_i64(
      f, NYIR_AND_I64,
      fu_i64(f, NYIR_CMP_I64, n, fu_const_value(f, 3), NYIR_CMP_GT),
      fu_i64(f, NYIR_CMP_I64, n, fu_const_value(f, 1LL << 30), NYIR_CMP_LT),
      NYIR_CMP_EQ);
  int span = fu_i64(f, NYIR_SHL_I64, n, fu_const_value(f, 3), NYIR_CMP_EQ);
  int s_start = gs_emit_slice_start(f, c->defs, c->store_addr, c->lo);
  int ptr_hi = fu_const_value(f, 1LL << 60);
  int zero_c = fu_const_value(f, 0);
  int s_ok = fu_i64(f, NYIR_AND_I64,
                    fu_i64(f, NYIR_CMP_I64, s_start, zero_c, NYIR_CMP_GE),
                    fu_i64(f, NYIR_CMP_I64, s_start, ptr_hi, NYIR_CMP_LT),
                    NYIR_CMP_EQ);
  guard = fu_i64(f, NYIR_AND_I64, guard, s_ok, NYIR_CMP_EQ);
  int s_end = fu_i64(f, NYIR_ADD_I64, s_start, span, NYIR_CMP_EQ);
  for (size_t k = 0; ok && k < c->alias_count; ++k) {
    if (gs_same_addr(f, c->defs, c->alias_addrs[k], c->store_addr))
      continue;
    int q_start = gs_emit_slice_start(f, c->defs, c->alias_addrs[k], c->lo);
    int q_ok = fu_i64(f, NYIR_AND_I64,
                      fu_i64(f, NYIR_CMP_I64, q_start, zero_c, NYIR_CMP_GE),
                      fu_i64(f, NYIR_CMP_I64, q_start, ptr_hi, NYIR_CMP_LT),
                      NYIR_CMP_EQ);
    int q_end = fu_i64(f, NYIR_ADD_I64, q_start, span, NYIR_CMP_EQ);
    int dis = fu_i64(f, NYIR_OR_I64,
                     fu_i64(f, NYIR_CMP_I64, s_end, q_start, NYIR_CMP_LE),
                     fu_i64(f, NYIR_CMP_I64, q_end, s_start, NYIR_CMP_LE),
                     NYIR_CMP_EQ);
    guard = fu_i64(f, NYIR_AND_I64, guard,
                   fu_i64(f, NYIR_AND_I64, q_ok, dis, NYIR_CMP_EQ),
                   NYIR_CMP_EQ);
    if (q_start < 0 || q_ok < 0 || q_end < 0 || dis < 0 || guard < 0)
      ok = false;
  }
  ok = ok && guard >= 0 && span >= 0 && s_start >= 0 && s_end >= 0 &&
       nyr_emit_ctl(f, NYIR_BR_IF, guard, vp_ok) &&
       nyr_emit_ctl(f, NYIR_BR, -1, vps) &&
       nyr_emit_ctl(f, NYIR_LABEL, -1, vps) && nyr_emit_ctl(f, NYIR_BR, -1, vx) &&
       nyr_emit_ctl(f, NYIR_LABEL, -1, vp_ok);
  if (!ok) {
    free(vmap);
    free(bcast);
    return false;
  }
  int vend = fu_i64(f, NYIR_ADD_I64, c->lo,
                    fu_i64(f, NYIR_AND_I64, n, fu_const_value(f, -4),
                           NYIR_CMP_EQ),
                    NYIR_CMP_EQ);
  int store_eff_base = gs_emit_eff_base(f, c->store_addr);
  int alias_eff[GS_MAX_ALIAS];
  for (size_t k = 0; k < c->alias_count; ++k) {
    alias_eff[k] = gs_emit_eff_base(f, c->alias_addrs[k]);
    if (alias_eff[k] < 0)
      ok = false;
  }
  if (!ok || vend < 0 || store_eff_base < 0 ||
      !nyr_emit_ctl(f, NYIR_BR, -1, v_hdr) ||
      !nyr_emit_ctl(f, NYIR_LABEL, -1, v_hdr)) {
    free(vmap);
    free(bcast);
    return false;
  }
  size_t vu_at = SIZE_MAX, vp_at[GS_MAX_PTR_PHIS];
  int vu = fu_phi(f, vp_ok, c->lo, v_body, -1, &vu_at);
  int vp_phi[GS_MAX_PTR_PHIS], vp_next[GS_MAX_PTR_PHIS];
  for (size_t k = 0; k < c->ptr_phi_count; ++k) {
    vp_phi[k] =
        fu_phi(f, vp_ok, c->ptr_phis[k].init_val, v_body, -1, &vp_at[k]);
    if (vp_phi[k] < 0)
      ok = false;
  }
  int done = vu >= 0 ? fu_i64(f, NYIR_CMP_I64, vu, vend, NYIR_CMP_GE) : -1;
  if (!ok || vu < 0 || done < 0 ||
      !nyr_emit_ctl(f, NYIR_BR_IF, done, vx) ||
      !nyr_emit_ctl(f, NYIR_BR, -1, v_body) ||
      !nyr_emit_ctl(f, NYIR_LABEL, -1, v_body)) {
    free(vmap);
    free(bcast);
    return false;
  }
  int u_bytes = fu_i64(f, NYIR_SHL_I64, vu, fu_const_value(f, 3), NYIR_CMP_EQ);
  if (u_bytes < 0) {
    free(vmap);
    free(bcast);
    return false;
  }

  /*
   * store_addr is already proven mapped & writable over [lo, hi) and
   * runtime-disjoint from all other loop arrays, so branchless blend+store
   * inside v_body keeps all vectors in YMM registers with zero block-edge spills.
   */
  int roots[GS_MAX_GUARDS + 1];
  size_t nroots = 0;
  for (size_t g = 0; g < c->guard_count; ++g)
    roots[nroots++] = c->guard_conds[g];
  roots[nroots++] = c->store_val;
  int loaded_store_vec = -1;
  ok = gs_emit_vec_slice(c, roots, nroots, orig_values, u_bytes, vp_phi,
                         alias_eff, vmap, bcast, &loaded_store_vec);
  int m_store = ok && c->guard_conds[0] < orig_values
                    ? vmap[c->guard_conds[0]]
                    : -1;
  for (size_t g = 1; ok && g < c->guard_count; ++g) {
    int mg = c->guard_conds[g] < orig_values ? vmap[c->guard_conds[g]] : -1;
    if (m_store < 0 || mg < 0) {
      ok = false;
      break;
    }
    m_store = fu_emit(f, NYIR_VEC8_AND_I64, m_store, mg, -1, 0, NYIR_CMP_EQ,
                      NYIR_SCALAR_UNKNOWN);
  }
  int store_val_vec = ok ? gs_vec_operand(c, vmap, bcast, orig_values,
                                          c->store_val)
                         : -1;
  int store_vaddr = gs_emit_vec_addr(f, c->store_addr, store_eff_base, u_bytes,
                                     vp_phi, c->ptr_phis, c->ptr_phi_count);
  int old_vec = loaded_store_vec >= 0
                    ? loaded_store_vec
                    : (store_vaddr >= 0
                           ? fu_emit(f, NYIR_VEC8_LOAD_I64, store_vaddr, -1, -1,
                                     0, NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN)
                           : -1);
  int merged = (m_store >= 0 && store_val_vec >= 0 && old_vec >= 0)
                   ? fu_emit(f, NYIR_VEC8_SELECT_I64, m_store, store_val_vec,
                             old_vec, 0, NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN)
                   : -1;
  int vst = (store_vaddr >= 0 && merged >= 0)
                ? fu_emit(f, NYIR_VEC8_STORE_I64, store_vaddr, merged, -1, 0,
                          NYIR_CMP_EQ, NYIR_SCALAR_UNKNOWN)
                : -1;
  if (vst >= 0)
    f->data[f->len - 1].dst = -1;
  if (!ok || store_vaddr < 0 || old_vec < 0 || merged < 0 || vst < 0) {
    free(vmap);
    free(bcast);
    return false;
  }
  int vu_next = fu_i64(f, NYIR_ADD_I64, vu, fu_const_value(f, 4), NYIR_CMP_EQ);
  for (size_t k = 0; k < c->ptr_phi_count; ++k) {
    vp_next[k] = fu_i64(f, NYIR_ADD_I64, vp_phi[k], fu_const_value(f, 32),
                        NYIR_CMP_EQ);
    if (vp_next[k] < 0)
      ok = false;
  }
  if (!ok || vu_next < 0 ||
      !nyr_emit_ctl(f, NYIR_BR, -1, v_hdr) ||
      !nyr_emit_ctl(f, NYIR_LABEL, -1, vx)) {
    free(vmap);
    free(bcast);
    return false;
  }
  f->data[vu_at].phi_incoming[1].value = vu_next;
  for (size_t k = 0; k < c->ptr_phi_count; ++k)
    f->data[vp_at[k]].phi_incoming[1].value = vp_next[k];

  int phi_dsts[1 + GS_MAX_PTR_PHIS];
  int resumes[1 + GS_MAX_PTR_PHIS];
  phi_dsts[0] = c->iv;
  resumes[0] = fu_phi(f, vps, c->lo, v_hdr, vend, NULL);
  if (resumes[0] < 0) {
    free(vmap);
    free(bcast);
    return false;
  }
  for (size_t k = 0; k < c->ptr_phi_count; ++k) {
    phi_dsts[1 + k] = c->ptr_phis[k].phi_dst;
    resumes[1 + k] =
        fu_phi(f, vps, c->ptr_phis[k].init_val, v_hdr, vp_phi[k], NULL);
    if (resumes[1 + k] < 0) {
      free(vmap);
      free(bcast);
      return false;
    }
  }
  ok = nyr_emit_ctl(f, NYIR_BR, -1, c->cfg.block_label[c->header]) &&
       gs_retarget_header_and_preheader(c, vp, vx, phi_dsts, resumes,
                                        1 + c->ptr_phi_count);
  free(vmap);
  free(bcast);
  return ok;
}

static bool gs_probe_fold_and_verify(const nyr_func_t *f, char *err,
                                     size_t err_len) {
  if (!nyr_ir_verify(f, err, err_len))
    return false;
  nyr_func_t probe = {0};
  if (!nyr_ir_func_clone(f, &probe))
    return false;
  bool ok = nyr_const_fold(&probe) && nyr_ir_verify(&probe, err, err_len);
  nyr_ir_func_free(&probe);
  return ok;
}

static int gs_try(nyr_func_t *f, int64_t *done_headers, size_t *done_count,
                  size_t done_cap) {
  gs_ctx_t c = {.f = f, .done_headers = done_headers, .done_count = *done_count};
  if (f->next_value <= 0 || !nyr_cfg_build(f, &c.cfg))
    return 0;
  c.defs = nyr_build_defs(f);
  if (!c.defs) {
    nyr_cfg_free(&c.cfg);
    return -1;
  }
  int result = 0;
  for (size_t latch = 0; latch < c.cfg.block_count && result == 0; ++latch) {
    for (size_t e = c.cfg.succ_offsets[latch];
         e < c.cfg.succ_offsets[latch + 1] && result == 0; ++e) {
      if (!c.cfg.backedge_edges[e] ||
          !gs_analyse(&c, latch, c.cfg.succ_blocks[e]))
        continue;
      int64_t hdr_label = c.cfg.block_label[c.header];
      nyr_func_t work = {0};
      if (!nyr_ir_func_clone(f, &work)) {
        result = -1;
        break;
      }
      c.f = &work;
      bool done = c.is_argmin ? gs_emit_argmin(&c) : gs_emit_cond_store(&c);
      c.f = f;
      char err[256] = {0};
      if (done && gs_probe_fold_and_verify(&work, err, sizeof(err))) {
        work.vectorized_loops++;
        nyr_func_replace(f, &work);
        if (hdr_label >= 0 && *done_count < done_cap)
          done_headers[(*done_count)++] = hdr_label;
        result = 1;
      } else {
        if (gs_trace())
          fprintf(stderr, "guarded-scan-vectorize: rejected %s (%s)\n",
                  c.is_argmin ? "argmin" : "cond-store",
                  done ? err : "transform");
        nyr_ir_func_free(&work);
      }
    }
  }
  gs_free(&c);
  return result;
}

static bool lv_hoist_const_iv_inits(nyr_func_t *f);

static bool nyr_loop_vectorize_guarded_scan(nyr_func_t *f) {
  if (gs_disabled() || !f || f->len == 0 || !nyr_has_loop(f))
    return true;
  int64_t done_headers[8];
  size_t done_count = 0;
  bool any = false;
  for (int n = 0; n < 8; ++n) {
    int r = gs_try(f, done_headers, &done_count, 8);
    if (r < 0)
      return false;
    if (r == 0)
      break;
    any = true;
    if (gs_trace())
      fprintf(stderr, "guarded-scan-vectorize: widened a loop (len=%zu)\n",
              f->len);
  }
  if (any)
    lv_hoist_const_iv_inits(f);
  return true;
}

/*
 * A constant-start IV vector ({c, c+s, c+2s, c+3s}) is built in the loop's
 * preheader as four stack stores and a vector load. When that preheader sits
 * in an outer loop, every outer iteration rebuilds it and the 32-byte load
 * cannot forward from the 8-byte stores. The slot and its stores depend on
 * nothing but constants, so move them to function entry, where they run
 * once; the load stays put so the vector's live range stays inside the loop
 * nest (an entry-defined vector would be spilled across calls).
 * NYTRIX_NO_VEC_INIT_HOIST=1 disables this.
 */
static bool lv_is_const_def(const nyr_func_t *f, size_t i, int *dst) {
  if (f->data[i].op != NYIR_CONST_I64 || f->data[i].dst < 0)
    return false;
  *dst = f->data[i].dst;
  return true;
}

static bool lv_hoist_const_iv_inits(nyr_func_t *f) {
  static _Atomic int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_VEC_INIT_HOIST");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  if (disabled || !f)
    return true;
  enum { LEN = 16 };
  size_t entry_end = 0; /* first control-flow instruction */
  while (entry_end < f->len && f->data[entry_end].op != NYIR_LABEL &&
         f->data[entry_end].op != NYIR_BR && f->data[entry_end].op != NYIR_BR_IF &&
         f->data[entry_end].op != NYIR_RET)
    ++entry_end;
  for (size_t i = entry_end; i + LEN <= f->len; ++i) {
    const nyr_inst_t *d = &f->data[i];
    if (d->op != NYIR_ALLOCA || d->imm != 32 || d->dst < 0)
      continue;
    int slot = d->dst, c0 = -1, ok = -1, ck = -1;
    bool shape = lv_is_const_def(f, i + 1, &c0) &&
                 f->data[i + 2].op == NYIR_STORE_I64 &&
                 f->data[i + 2].a == slot && f->data[i + 2].c == c0;
    for (int k = 0; k < 3 && shape; ++k) {
      size_t b = i + 3 + (size_t)k * 4;
      const nyr_inst_t *add = &f->data[b + 1], *st = &f->data[b + 3];
      shape = lv_is_const_def(f, b, &ok) && add->op == NYIR_ADD_I64 &&
              add->a == slot && add->b == ok && add->dst >= 0 &&
              lv_is_const_def(f, b + 2, &ck) && st->op == NYIR_STORE_I64 &&
              st->a == add->dst && st->c == ck;
    }
    const nyr_inst_t *ld = &f->data[i + LEN - 1];
    shape = shape && ld->op == NYIR_VEC8_LOAD_I64 && ld->a == slot &&
            ld->dst >= 0;
    if (!shape)
      continue;
    /*
     * The slot and its lane addresses must be private to the range.
     */
    bool private_slot = true;
    for (size_t j = 0; j < f->len && private_slot; ++j) {
      if (j >= i && j < i + LEN)
        continue;
      const nyr_inst_t *u = &f->data[j];
      int ops[6] = {u->a, u->b, u->c, u->d, u->e, u->f};
      for (int o = 0; o < 6; ++o)
        for (size_t r = i; r < i + LEN - 1; ++r)
          if (ops[o] >= 0 && ops[o] == f->data[r].dst)
            private_slot = false;
      for (size_t q = 0; q < u->phi_incoming_len && private_slot; ++q)
        for (size_t r = i; r < i + LEN - 1; ++r)
          if (u->phi_incoming[q].value == f->data[r].dst)
            private_slot = false;
    }
    if (!private_slot)
      continue;
    enum { MOVE = LEN - 1 }; /* everything but the load */
    nyr_inst_t tmp[MOVE];
    memcpy(tmp, &f->data[i], sizeof(tmp));
    memmove(&f->data[entry_end + MOVE], &f->data[entry_end],
            (i - entry_end) * sizeof(*f->data));
    memcpy(&f->data[entry_end], tmp, sizeof(tmp));
    entry_end += MOVE;
    i += LEN - 1;
  }
  return true;
}

static bool nyr_loop_vectorize_impl(nyr_func_t *f,
                                    bool supports_vec8_i64_broadcast) {
  if (!f || f->len < 8 || f->next_value <= 0)
    return true;
  /*
   * Bound whole-function vectorizer pressure.  Large branch-heavy functions
   * can produce a valid vector IR that the current x64 live-range allocator
   * cannot allocate; the legacy in-memory object writer is not a vector
   * fallback.  Keep those functions scalar rather than turning a profitable
   * local promotion into a JIT compilation failure.  Smaller hot kernels still
   * go through the normal legality and profitability checks below.
   */
  if (f->len > 4096)
    return true;
  if (nyr_vectorizer_no_lexical_backedge(f))
    return true;
  nyr_func_t work = {0};
  if (!nyr_ir_func_clone(f, &work))
    return false;
  nyr_vector_reject_counts_t reject_counts = {0};
  nyr_vector_reject_counts_t *previous_reject_counts =
      nyr_active_reject_counts;
  nyr_active_reject_counts = &reject_counts;
  bool changed = false;
  /*
   * Every round re-scans the whole function, including the loops the previous
   * round widened. Those loops cannot be widened again (their induction now
   * steps by the lane count), so each round re-rejected them and
   * `vector_rejected` grew with the pass's own output instead of with missed
   * opportunities. Round 0 sees every original loop exactly once, so it is the
   * only round whose attempt/reject counts mean anything; `vectorized` still
   * accumulates because a loop may first be widened in a later round.
   */
  unsigned first_attempted = 0;
  unsigned first_rejected = 0;
  for (unsigned round = 0; round < 32; ++round) {
    nyr_vector_suppress_reject_report = round > 0;
    int rc = vectorize_once(&work, supports_vec8_i64_broadcast);
    if (round == 0) {
      first_attempted = work.vectorize_attempted_loops;
      first_rejected = work.vectorize_rejected_loops;
    } else {
      work.vectorize_attempted_loops = first_attempted;
      work.vectorize_rejected_loops = first_rejected;
    }
    if (rc < 0) {
      nyr_vector_suppress_reject_report = false;
      nyr_active_reject_counts = previous_reject_counts;
      nyr_ir_func_free(&work);
      return false;
    }
    if (rc == 0)
      break;
    changed = true;
  }
  nyr_vector_suppress_reject_report = false;
  nyr_active_reject_counts = previous_reject_counts;
  nyr_vector_report_reject_counts(&reject_counts);
  if (!changed) {
    f->vectorize_attempted_loops = work.vectorize_attempted_loops;
    f->vectorize_rejected_loops = work.vectorize_rejected_loops;
    f->vectorized_loops = work.vectorized_loops;
    nyr_ir_func_free(&work);
    if (supports_vec8_i64_broadcast && f->len <= 4096)
      return nyr_loop_vectorize_f64_update(f) &&
             nyr_loop_vectorize_guarded_scan(f);
    return true;
  }
  lv_hoist_const_iv_inits(&work);
  char err[256] = {0};
  if (!nyr_ir_verify(&work, err, sizeof(err))) {
    if (nyr_vector_trace_enabled())
      ny_trace_line("VECTORIZE",
                    "vectorize: rollback; verifier rejected transform: %s",
                    err[0] ? err : "unknown verifier failure");
    nyr_ir_func_free(&work);
    return true; /* reject the speculative transform, preserve input */
  }
  nyr_func_replace(f, &work);
  if (supports_vec8_i64_broadcast && f->len <= 4096 &&
      (!nyr_loop_vectorize_f64_update(f) ||
       !nyr_loop_vectorize_guarded_scan(f)))
    return false;
  const char *dump_env = getenv("NY_TRACE_VECTORIZE_DUMP");
  if (dump_env && dump_env[0] && ny_dbg_function_selected(NULL))
    nyr_dump(stderr, f, "post-loop-vectorize");
  return true;
}

bool nyr_loop_vectorize(nyr_func_t *f) {
  return nyr_loop_vectorize_impl(f, false);
}

bool nyr_loop_vectorize_avx2(nyr_func_t *f) {
  return nyr_loop_vectorize_impl(f, true);
}
