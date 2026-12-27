/*
 * Redundant-load elimination: removes memory loads when the same
 * location was recently loaded and no intervening store can alias it.
 *
 * References:
 *  Cooper & Torczon — Engineering a Compiler, 2nd Ed., Ch.10 §10.3.
 *  Muchnick — Advanced Compiler Design and Implementation, Ch.13 §13.3.
 */
#include "base/common.h"
#include "base/compat.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include <stdatomic.h>

static unsigned rle_mem_width(unsigned flags) {
  return (flags & NYIR_INST_F_MEM_BYTE)  ? 1u
         : (flags & NYIR_INST_F_MEM_U16) ? 2u
         : (flags & NYIR_INST_F_MEM_I32) ? 4u
                                         : 8u;
}

/*
 * Single-predecessor blocks inherit dominating memory facts. On a non-volatile
 * store, keep facts proven disjoint by rle_addrs_disjoint and record the
 * stored value when rle_store_value_fits proves its width matches.
 * NYTRIX_NO_RLE_EDGE_STORE_FWD=1 restores the full kill on NYIR_STORE_I64.
 */
static bool rle_edge_store_fwd_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_RLE_EDGE_STORE_FWD");
    disabled = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
  }
  return disabled != 0;
}

static bool rle_join_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_RLE_JOIN");
    disabled = env != NULL ? 1 : 0;
  }
  return disabled != 0;
}

static bool rle_const_value(const nyr_func_t *f, const int *definition, int v,
                            int64_t *out, unsigned depth) {
  if (!f || !definition || v < 0 || v >= f->next_value || depth > 16)
    return false;
  int di = definition[v];
  if (di < 0 || (size_t)di >= f->len)
    return false;
  const nyr_inst_t *in = &f->data[di];
  if (in->op == NYIR_CONST_I64 && nyr_wrapping_arith(in)) {
    *out = in->imm;
    return true;
  }
  if (in->op == NYIR_COPY && nyr_wrapping_arith(in))
    return rle_const_value(f, definition, in->a, out, depth + 1);
  return false;
}

/*
 * A sub-word store writes only the low bytes of its value, and the matching
 * load zero- or sign-extends them.  Forwarding the full register value to
 * that load is only correct when the value already fits the stored width.
 */
static bool rle_store_value_fits(const nyr_func_t *f, const int *definition,
                                 int v, unsigned flags) {
  unsigned w = rle_mem_width(flags);
  if (w >= 8u)
    return true;
  int64_t c = 0;
  if (rle_const_value(f, definition, v, &c, 0)) {
    if (w == 1u)
      return c >= 0 && c <= 0xff;
    if (w == 2u)
      return c >= 0 && c <= 0xffff;
    return c >= INT32_MIN && c <= INT32_MAX;
  }
  if (!f || !definition || v < 0 || v >= f->next_value)
    return false;
  int di = definition[v];
  if (di < 0 || (size_t)di >= f->len)
    return false;
  const nyr_inst_t *def = &f->data[di];
  unsigned mask = NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 |
                  NYIR_INST_F_MEM_I32;
  return def->op == NYIR_LOAD_I64 && (def->flags & mask) == (flags & mask);
}

/*
 * Decompose an address expression into `(base_vreg, byte_offset)` across COPY
 * and constant ADD/SUB chains. This is used only for the same-base modular
 * difference proof; different objects require actual bounded extents below.
 */
static void rle_addr_base_off(const nyr_func_t *f, const int *definition,
                              int addr, int *base_out, int64_t *off_out) {
  int cur = addr;
  uint64_t off = 0;
  for (unsigned depth = 0; depth < 32 && cur >= 0 && cur < f->next_value;
       ++depth) {
    int di = definition[cur];
    if (di < 0 || (size_t)di >= f->len)
      break;
    const nyr_inst_t *in = &f->data[di];
    if (!nyr_wrapping_arith(in))
      break;
    if (in->op == NYIR_COPY && in->a >= 0) {
      cur = in->a;
      continue;
    }
    if (in->op == NYIR_ADD_I64) {
      int64_t c = 0;
      if (rle_const_value(f, definition, in->b, &c, 0)) {
        off += (uint64_t)c;
        cur = in->a;
        continue;
      }
      if (rle_const_value(f, definition, in->a, &c, 0)) {
        off += (uint64_t)c;
        cur = in->b;
        continue;
      }
    } else if (in->op == NYIR_SUB_I64) {
      int64_t c = 0;
      if (rle_const_value(f, definition, in->b, &c, 0)) {
        off -= (uint64_t)c;
        cur = in->a;
        continue;
      }
    }
    break;
  }
  *base_out = cur;
  *off_out = (int64_t)off;
}

/*
 * A canonical sum of up to two opaque SSA values, with modular coefficients.
 * Do not infer distinct allocation identities from indexed expressions.  An
 * unknown, narrow or non-arithmetic definition is an opaque leaf.
 */
typedef struct {
  int value[2];
  uint64_t coefficient[2], offset;
  unsigned len;
} rle_affine_addr_t;

static bool rle_affine_collect(const nyr_func_t *f, const int *defs, int v,
                                uint64_t scale, rle_affine_addr_t *a,
                                unsigned *budget, unsigned depth) {
  if (!*budget || depth > 16 || v < 0 || v >= f->next_value || defs[v] < 0 ||
      (size_t)defs[v] >= f->len)
    return false;
  --*budget;
  const nyr_inst_t *in = &f->data[defs[v]];
  if (nyr_wrapping_arith(in)) {
    if (in->op == NYIR_CONST_I64) {
      a->offset += scale * (uint64_t)in->imm;
      return true;
    }
    if (in->op == NYIR_COPY)
      return rle_affine_collect(f, defs, in->a, scale, a, budget, depth + 1);
    if (in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64)
      return rle_affine_collect(f, defs, in->a, scale, a, budget, depth + 1) &&
             rle_affine_collect(f, defs, in->b,
                                in->op == NYIR_SUB_I64 ? 0 - scale : scale,
                                a, budget, depth + 1);
    int64_t sh;
    if (in->op == NYIR_SHL_I64 &&
        rle_const_value(f, defs, in->b, &sh, 0) && sh >= 0 && sh <= 3)
      return rle_affine_collect(f, defs, in->a, scale << sh, a, budget,
                                depth + 1);
  }
  if (!scale)
    return true;
  for (unsigned i = 0; i < a->len; ++i) {
    if (a->value[i] != v)
      continue;
    a->coefficient[i] += scale;
    if (!a->coefficient[i]) {
      --a->len;
      a->value[i] = a->value[a->len];
      a->coefficient[i] = a->coefficient[a->len];
    }
    return true;
  }
  if (a->len == 2)
    return false;
  unsigned i = a->len++;
  a->value[i] = v;
  a->coefficient[i] = scale;
  return true;
}

static bool rle_affine_key(const nyr_func_t *f, const int *defs, int v,
                            rle_affine_addr_t *a) {
  *a = (rle_affine_addr_t){0};
  unsigned budget = 32;
  if (!rle_affine_collect(f, defs, v, 1, a, &budget, 0))
    return false;
  if (a->len == 2 && a->value[0] > a->value[1]) {
    int t = a->value[0];
    a->value[0] = a->value[1];
    a->value[1] = t;
    uint64_t c = a->coefficient[0];
    a->coefficient[0] = a->coefficient[1];
    a->coefficient[1] = c;
  }
  return true;
}

static bool rle_affine_delta(const nyr_func_t *f, const int *defs, int lhs,
                              int rhs, uint64_t *delta) {
  rle_affine_addr_t a, b;
  if (!rle_affine_key(f, defs, lhs, &a) ||
      !rle_affine_key(f, defs, rhs, &b) || !a.len || a.len != b.len)
    return false;
  for (unsigned i = 0; i < a.len; ++i)
    if (a.value[i] != b.value[i] || a.coefficient[i] != b.coefficient[i])
      return false;
  *delta = b.offset - a.offset;
  return true;
}

/*
 * Circular intervals: both distances must exceed the preceding footprint.
 * This remains exact even for offsets crossing INT64_MAX or wrapping at 2^64.
 */
static bool rle_delta_disjoint(uint64_t delta, unsigned w1, unsigned w2) {
  return delta >= w1 && (0 - delta) >= w2;
}

/*
 * A different allocation call is not a permanent object identity: free and
 * allocator reuse can make a stale address numerically equal to a later one.
 * Nor does a distinct alias class prove that a wrapping dynamic offset stays
 * within its allocation. Stack ALLOCAs have stable frame storage; raw heap
 * and typed-buffer roots require a further local lifetime/non-null proof.
 * Do not infer cloned buffers are fresh from COPY or unknown call results.
 *
 * This optional proof uses only actual bounded signed offsets. When a scale
 * or addition could overflow, its result is unknown (even when it happens to
 * wrap into another root). The existing same-base modular affine difference
 * remains independently valid and is deliberately not gated by this option.
 */
static bool rle_indexed_disjoint_disabled(void) {
  static _Atomic int cached = -1;
  int v = atomic_load_explicit(&cached, memory_order_relaxed);
  if (v < 0) {
    const char *env = getenv("NYTRIX_NO_RLE_INDEXED_DISJOINT");
    v = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
    atomic_store_explicit(&cached, v, memory_order_relaxed);
  }
  return v != 0;
}

static bool rle_checked_bounds(ny_i128 low, ny_i128 high,
                               int64_t *min, int64_t *max) {
  if (low < INT64_MIN || high > INT64_MAX || low > high)
    return false;
  *min = (int64_t)low;
  *max = (int64_t)high;
  return true;
}

/*
 * The Ny runtime's rt_malloc_raw_i64 allocates max(size, 1) bytes and can
 * return 0 on OOM; rt_tbuf_new_typed_raw returns a payload after its 32-byte
 * header, allocating at least 8 elements, or returns 0 on overflow/OOM.
 * Use only the requested logical extent, never spare capacity or the header.
 * Plain C malloc/calloc are usable only under the backend's shared hosted
 * builtin predicate (untagged_values && !no_builtin). Managed rt_malloc_i64
 * and mutable rt_tbuf_new_raw lack the same simple lifetime contract here.
 */
static bool rle_heap_extent(const nyr_func_t *f, const int *defs,
                            int root, int64_t *extent) {
  if (!f || !defs || !extent || f->no_builtin || root < 0 ||
      root >= f->next_value || defs[root] < 0 ||
      (size_t)defs[root] >= f->len)
    return false;
  const nyr_inst_t *in = &f->data[defs[root]];
  if (in->op != NYIR_CALL || !in->symbol ||
      (in->flags & (NYIR_INST_F_INDIRECT | NYIR_INST_F_SRET)) ||
      in->extra_args_len || in->a < 0 || in->c >= 0 || in->d >= 0 ||
      in->e >= 0 || in->f >= 0)
    return false;
  int64_t size = 0;
  if (in->imm == 1 && in->b < 0 &&
      rle_const_value(f, defs, in->a, &size, 0) && size > 0 &&
      size <= (INT64_C(1) << 31) &&
      (strcmp(in->symbol, "rt_malloc_raw_i64") == 0 ||
       strcmp(in->symbol, "rt_calloc_raw_i64") == 0 ||
       (strcmp(in->symbol, "malloc") == 0 &&
        nyr_is_hosted_fresh_alloc_call(f, in)))) {
    *extent = size;
    return true;
  }
  int64_t count = 0, elem = 0;
  if (in->imm != 2 || in->b < 0 ||
      !rle_const_value(f, defs, in->a, &count, 0) ||
      !rle_const_value(f, defs, in->b, &elem, 0) ||
      count <= 0 || elem <= 0 ||
      count > (INT64_C(1) << 31) / elem)
    return false;
  if (strcmp(in->symbol, "rt_tbuf_new_typed_raw") != 0 &&
      !(strcmp(in->symbol, "calloc") == 0 &&
        nyr_is_hosted_fresh_alloc_call(f, in)))
    return false;
  if (strcmp(in->symbol, "rt_tbuf_new_typed_raw") == 0) {
    /*
     * A typed buffer reserves max(count, 8) elements plus a 32-byte header,
     * with overflow checks against PTRDIFF_MAX and SIZE_MAX.
     */
    uint64_t cap = (uint64_t)(count < 8 ? 8 : count);
    if (cap > (uint64_t)PTRDIFF_MAX / (uint64_t)elem ||
        cap > (SIZE_MAX - 32u) / (uint64_t)elem)
      return false;
  }
  *extent = count * elem;
  return true;
}

/*
 * Compute a byte offset, never an address. Each opaque index needs a proven
 * range fact; arbitrary LOAD_LOCAL/PHI values are otherwise unbounded.
 */
static bool rle_indexed_offset(const nyr_func_t *f, const int *defs, int value,
                               int64_t *min, int64_t *max, unsigned depth) {
  if (depth > 16 || value < 0 || value >= f->next_value || defs[value] < 0 ||
      (size_t)defs[value] >= f->len)
    return false;
  const nyr_inst_t *in = &f->data[defs[value]];
  if (!nyr_wrapping_arith(in))
    return false;
  if (in->op == NYIR_CONST_I64) {
    *min = *max = in->imm;
    return true;
  }
  if (in->op == NYIR_COPY)
    return rle_indexed_offset(f, defs, in->a, min, max, depth + 1);
  if (in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64) {
    int64_t a_min, a_max, b_min, b_max;
    if (!rle_indexed_offset(f, defs, in->a, &a_min, &a_max, depth + 1) ||
        !rle_indexed_offset(f, defs, in->b, &b_min, &b_max, depth + 1))
      return false;
    return in->op == NYIR_ADD_I64
               ? rle_checked_bounds((ny_i128)a_min + b_min,
                                    (ny_i128)a_max + b_max, min, max)
               : rle_checked_bounds((ny_i128)a_min - b_max,
                                    (ny_i128)a_max - b_min, min, max);
  }
  if (in->op == NYIR_SHL_I64 || in->op == NYIR_MUL_I64) {
    int source = in->a;
    int64_t factor = 0;
    if (in->op == NYIR_SHL_I64) {
      int64_t sh;
      if (!rle_const_value(f, defs, in->b, &sh, 0) || sh < 0 || sh > 3)
        return false;
      factor = INT64_C(1) << sh;
    } else if (!rle_const_value(f, defs, in->b, &factor, 0)) {
      if (!rle_const_value(f, defs, in->a, &factor, 0))
        return false;
      source = in->b;
    }
    /*
     * Reject negative/giant multipliers and all potentially wrapping shifts.
     */
    if (factor < 1 || factor > 8)
      return false;
    int64_t a_min, a_max;
    if (!rle_indexed_offset(f, defs, source, &a_min, &a_max, depth + 1) ||
        (in->op == NYIR_SHL_I64 && a_min < 0))
      return false;
    return rle_checked_bounds((ny_i128)a_min * factor,
                              (ny_i128)a_max * factor, min, max);
  }
  /*
   * Metadata bounds are trusted only on scalar definitions. Pointer-valued
   * leaves and unbounded runtime indices cannot be offsets into an ALLOCA.
   */
  if ((in->op == NYIR_LOAD_LOCAL || in->op == NYIR_PHI) &&
      in->range.has_min && in->range.has_max)
    return rle_checked_bounds(in->range.min, in->range.max, min, max);
  return false;
}

static bool rle_indexed_alloc_address(const nyr_func_t *f, const int *defs,
                                      int value, int *root, int64_t *min,
                                      int64_t *max, unsigned depth) {
  if (depth > 16 || value < 0 || value >= f->next_value || defs[value] < 0 ||
      (size_t)defs[value] >= f->len)
    return false;
  const nyr_inst_t *in = &f->data[defs[value]];
  if (in->op == NYIR_ALLOCA && in->imm > 0) {
    *root = value;
    *min = *max = 0;
    return true;
  }
  int64_t heap_extent = 0;
  if (in->op == NYIR_CALL && rle_heap_extent(f, defs, value, &heap_extent)) {
    *root = value;
    *min = *max = 0;
    return true;
  }
  if (!nyr_wrapping_arith(in))
    return false;
  if (in->op == NYIR_COPY)
    return rle_indexed_alloc_address(f, defs, in->a, root, min, max,
                                     depth + 1);
  if (in->op != NYIR_ADD_I64 && in->op != NYIR_SUB_I64)
    return false;
  for (int side = 0; side < (in->op == NYIR_ADD_I64 ? 2 : 1); ++side) {
    int pointer = side ? in->b : in->a;
    int offset = side ? in->a : in->b;
    int r;
    int64_t ptr_min, ptr_max, off_min, off_max;
    if (!rle_indexed_alloc_address(f, defs, pointer, &r, &ptr_min, &ptr_max,
                                   depth + 1) ||
        !rle_indexed_offset(f, defs, offset, &off_min, &off_max, 0))
      continue;
    bool ok = in->op == NYIR_ADD_I64
                  ? rle_checked_bounds((ny_i128)ptr_min + off_min,
                                       (ny_i128)ptr_max + off_max, min, max)
                  : rle_checked_bounds((ny_i128)ptr_min - off_max,
                                       (ny_i128)ptr_max - off_min, min, max);
    if (ok) {
      *root = r;
      return true;
    }
  }
  return false;
}

static bool rle_indexed_stack_disjoint(const nyr_func_t *f, const int *defs,
                                       int addr1, unsigned width1, int addr2,
                                       unsigned width2) {
  int root1, root2;
  int64_t min1, max1, min2, max2;
  if (!rle_indexed_alloc_address(f, defs, addr1, &root1, &min1, &max1, 0) ||
      !rle_indexed_alloc_address(f, defs, addr2, &root2, &min2, &max2, 0) ||
      root1 == root2)
    return false;
  const nyr_inst_t *a = &f->data[defs[root1]];
  const nyr_inst_t *b = &f->data[defs[root2]];
  if (a->op != NYIR_ALLOCA || b->op != NYIR_ALLOCA || a->imm <= 0 ||
      b->imm <= 0 || width1 > (uint64_t)a->imm ||
      width2 > (uint64_t)b->imm)
    return false;
  return min1 >= 0 && min2 >= 0 && max1 <= a->imm - (int64_t)width1 &&
         max2 <= b->imm - (int64_t)width2;
}

static bool rle_special_memory(const nyr_inst_t *in);

/*
 * A raw allocator may fail. A preceding successful LOAD/STORE through the
 * exact payload base proves it was non-null on the path reaching this store;
 * an indexed access alone does not (null plus an offset could be non-null).
 * No dereference is moved or added by this proof.
 */
static bool rle_heap_nonnull_probe(const nyr_func_t *f, const int *defs,
                                   int root, int64_t extent, size_t store_pc) {
  for (size_t pc = (size_t)defs[root] + 1; pc < store_pc; ++pc) {
    const nyr_inst_t *in = &f->data[pc];
    if ((in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) &&
        in->a == root && !rle_special_memory(in) &&
        rle_mem_width(in->flags) <= (uint64_t)extent)
      return true;
  }
  return false;
}

/*
 * Are any of the bytes of a root pointer (or an arithmetic/COPY derivative)
 * being published into memory? Reject on uncertainty or a cyclic definition.
 * A LOAD_LOCAL cannot manufacture the root without an earlier STORE_LOCAL,
 * which the lifetime check rejects when its source derives from that root.
 */
static bool rle_heap_value_derived(const nyr_func_t *f, const int *defs,
                                   int value, int root1, int root2,
                                   unsigned depth) {
  if (value == root1 || value == root2)
    return true;
  if (value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  int from = defs[root1] < defs[root2] ? defs[root1] : defs[root2];
  if (defs[value] < from)
    return false;
  if (depth >= 16)
    return true;
  const nyr_inst_t *in = &f->data[defs[value]];
  if (in->op == NYIR_CALL || in->op == NYIR_LOAD_LOCAL ||
      in->op == NYIR_LOAD_I64 || in->op == NYIR_CONST_I64 ||
      in->op == NYIR_CONST_F64 || in->op == NYIR_ALLOCA ||
      in->op == NYIR_ADDR_SYMBOL || in->op == NYIR_ADDR_LOCAL)
    return false;
  int operands[] = {in->a, in->b, in->c, in->d, in->e, in->f};
  for (unsigned k = 0; k < sizeof(operands) / sizeof(*operands); ++k)
    if (rle_heap_value_derived(f, defs, operands[k], root1, root2,
                               depth + 1))
      return true;
  if (in->extra_args_len && !in->extra_args)
    return true;
  for (size_t k = 0; k < in->extra_args_len; ++k)
    if (rle_heap_value_derived(f, defs, in->extra_args[k], root1, root2,
                               depth + 1))
      return true;
  if (in->phi_incoming_len && !in->phi_incoming)
    return true;
  for (size_t k = 0; k < in->phi_incoming_len; ++k)
    if (rle_heap_value_derived(f, defs, in->phi_incoming[k].value, root1,
                               root2, depth + 1))
      return true;
  return false;
}

/*
 * A length query reads the typed buffer header and does not move/free a live
 * payload or capture its pointer. Other calls may free/reuse storage or run
 * a callback, even when their effect mask looks read-only.
 */
static bool rle_heap_readonly_observer(const nyr_inst_t *in) {
  if (!in || in->op != NYIR_CALL || !in->symbol ||
      strcmp(in->symbol, "rt_tbuf_len_raw") != 0 || in->imm != 1 ||
      in->a < 0 || in->b >= 0 || in->c >= 0 || in->d >= 0 ||
      in->e >= 0 || in->f >= 0 || in->extra_args_len ||
      (in->flags & (NYIR_INST_F_INDIRECT | NYIR_INST_F_SRET)))
    return false;
  return !(nyr_effective_effects(in) &
           ~(NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY |
             NYIR_EFFECT_MAY_TRAP));
}

/*
 * Only one straight-line lifetime window is proven. From the first allocator
 * through the store, only the constructors and a verified read-only observer
 * may run, so no free, realloc, GC callback or unknown capture can recycle it.
 * Pointer-valued stores cannot publish either root for concurrent freeing.
 * Control-flow joins/loop iterations and opaque memory effects are barriers.
 */
static bool rle_heap_straight_lifetime(const nyr_func_t *f, const int *defs,
                                       int root1, int root2, size_t store_pc) {
  size_t d1 = (size_t)defs[root1], d2 = (size_t)defs[root2];
  size_t first = d1 < d2 ? d1 : d2;
  if (first >= store_pc || d1 >= store_pc || d2 >= store_pc ||
      store_pc - first > 256)
    return false;
  for (size_t pc = first; pc <= store_pc; ++pc) {
    const nyr_inst_t *in = &f->data[pc];
    if (in->op == NYIR_CALL) {
      if (pc != d1 && pc != d2 && !rle_heap_readonly_observer(in))
        return false;
      continue;
    }
    if (in->op == NYIR_LABEL || in->op == NYIR_BR ||
        in->op == NYIR_BR_IF || in->op == NYIR_BR_INDIRECT ||
        in->op == NYIR_RET || in->op == NYIR_INLINE_ASM)
      return false;
    if (in->op == NYIR_STORE_I64 || in->op == NYIR_STORE_LOCAL) {
      int stored = in->op == NYIR_STORE_I64 ? in->c : in->a;
      if (rle_heap_value_derived(f, defs, stored, root1, root2, 0) ||
          (nyr_effective_effects(in) &
           ~(NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_WRITE_LOCAL |
             NYIR_EFFECT_MAY_TRAP)))
        return false;
      continue;
    }
    if (nyr_effective_effects(in) &
        (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT |
         NYIR_EFFECT_THREAD | NYIR_EFFECT_FFI | NYIR_EFFECT_IO |
         NYIR_EFFECT_VOLATILE))
      return false;
  }
  return true;
}

static bool rle_indexed_heap_disjoint(const nyr_func_t *f, const int *defs,
                                      int addr1, unsigned width1, int addr2,
                                      unsigned width2, size_t store_pc) {
  int root1, root2;
  int64_t min1, max1, min2, max2;
  if (!rle_indexed_alloc_address(f, defs, addr1, &root1, &min1, &max1, 0) ||
      !rle_indexed_alloc_address(f, defs, addr2, &root2, &min2, &max2, 0) ||
      root1 == root2)
    return false;
  int64_t extent1 = 0, extent2 = 0;
  bool heap1 = rle_heap_extent(f, defs, root1, &extent1);
  bool heap2 = rle_heap_extent(f, defs, root2, &extent2);
  if (!heap1 && !heap2)
    return false;
  if ((!heap1 && (f->data[defs[root1]].op != NYIR_ALLOCA ||
                  (extent1 = f->data[defs[root1]].imm) <= 0)) ||
      (!heap2 && (f->data[defs[root2]].op != NYIR_ALLOCA ||
                  (extent2 = f->data[defs[root2]].imm) <= 0)) ||
      min1 < 0 || min2 < 0 || width1 > (uint64_t)extent1 ||
      width2 > (uint64_t)extent2 ||
      max1 > extent1 - (int64_t)width1 ||
      max2 > extent2 - (int64_t)width2)
    return false;
  return rle_heap_straight_lifetime(f, defs, root1, root2, store_pc) &&
         (!heap1 ||
          rle_heap_nonnull_probe(f, defs, root1, extent1, store_pc)) &&
         (!heap2 ||
          rle_heap_nonnull_probe(f, defs, root2, extent2, store_pc));
}

/*
 * Preserve the pre-existing distinct-global-symbol COPY_STRUCT case without
 * extending the proof to an arbitrary indexed address carrying its class.
 */
static bool rle_direct_distinct_symbols(const nyr_func_t *f, const int *defs,
                                         int a, int b) {
  if (!f || !defs || a < 0 || b < 0 || a >= f->next_value ||
      b >= f->next_value || defs[a] < 0 || defs[b] < 0)
    return false;
  const nyr_inst_t *first = &f->data[defs[a]];
  const nyr_inst_t *second = &f->data[defs[b]];
  return first->op == NYIR_ADDR_SYMBOL && second->op == NYIR_ADDR_SYMBOL &&
         first->symbol && second->symbol &&
         strcmp(first->symbol, second->symbol) != 0;
}

static bool rle_addrs_disjoint(const nyr_func_t *f, const int *definition,
                               int a1, unsigned flags1, int a2,
                               unsigned flags2, bool indexed_enabled,
                               size_t store_pc) {
  if (!f || !definition || a1 < 0 || a2 < 0)
    return false;
  uint64_t delta;
  if (rle_affine_delta(f, definition, a1, a2, &delta))
    return rle_delta_disjoint(delta, rle_mem_width(flags1), rle_mem_width(flags2));
  /*
   * Preserve the pre-existing distinct named-object proof for direct
   * references. Do not extend it to an ADD with an unknown index, whose
   * arithmetic could escape the symbol's physical extent.
   */
  if (rle_direct_distinct_symbols(f, definition, a1, a2))
    return true;
  int b1 = -1, b2 = -1;
  int64_t o1 = 0, o2 = 0;
  rle_addr_base_off(f, definition, a1, &b1, &o1);
  rle_addr_base_off(f, definition, a2, &b2, &o2);
  if (b1 < 0 || b2 < 0)
    return false;
  if (b1 == b2) {
    int64_t w1 = (int64_t)rle_mem_width(flags1);
    int64_t w2 = (int64_t)rle_mem_width(flags2);
    return rle_delta_disjoint((uint64_t)o2 - (uint64_t)o1,
                              (unsigned)w1, (unsigned)w2);
  }
  /*
   * Distinct SSA allocation sites are not sufficient: heap sites may reuse
   * freed addresses, and pointer offsets may wrap into unrelated storage.
   */
  if (!indexed_enabled)
    return false;
  return rle_indexed_stack_disjoint(f, definition, a1, rle_mem_width(flags1),
                                    a2, rle_mem_width(flags2)) ||
         rle_indexed_heap_disjoint(f, definition, a1, rle_mem_width(flags1),
                                    a2, rle_mem_width(flags2), store_pc);
}

static bool rle_same_address(const nyr_func_t *f, const int *definition,
                             int lhs, int rhs, unsigned depth,
                             unsigned *budget) {
  if (lhs == rhs)
    return f && lhs >= 0 && lhs < f->next_value;
  if (!f || !definition || !budget || !*budget || lhs < 0 || rhs < 0 ||
      depth >= 32 ||
      lhs >= f->next_value || rhs >= f->next_value)
    return false;
  if (depth == 0) {
    uint64_t delta;
    if (rle_affine_delta(f, definition, lhs, rhs, &delta))
      return delta == 0;
    int b1 = -1, b2 = -1;
    int64_t o1 = 0, o2 = 0;
    rle_addr_base_off(f, definition, lhs, &b1, &o1);
    rle_addr_base_off(f, definition, rhs, &b2, &o2);
    if (b1 >= 0 && b1 == b2 && o1 == o2)
      return true;
  }
  --*budget;
  int li = definition[lhs];
  int ri = definition[rhs];
  if (li < 0 || ri < 0)
    return false;
  const nyr_inst_t *l = &f->data[li];
  const nyr_inst_t *r = &f->data[ri];
  if (l->op != r->op || l->scalar_class != r->scalar_class ||
      ((l->flags ^ r->flags) & NYIR_INST_F_NARROW32))
    return false;
  if (l->op == NYIR_LOAD_LOCAL) {
    if (l->imm != r->imm || l->scalar_class != r->scalar_class)
      return false;
    size_t begin = li < ri ? (size_t)li : (size_t)ri;
    size_t end = li < ri ? (size_t)ri : (size_t)li;
    for (size_t i = begin + 1; i < end; ++i)
      if (f->data[i].op == NYIR_STORE_LOCAL && f->data[i].imm == l->imm)
        return false;
    return true;
  }
  if (l->op == NYIR_CONST_I64)
    return l->imm == r->imm;
  if (l->op == NYIR_ADDR_SYMBOL)
    return l->symbol && r->symbol && strcmp(l->symbol, r->symbol) == 0;
  if (l->op == NYIR_COPY && nyr_wrapping_arith(l) && nyr_wrapping_arith(r))
    return rle_same_address(f, definition, l->a, r->a, depth + 1, budget);
  if (!nyr_wrapping_arith(l) || !nyr_wrapping_arith(r))
    return false;
  switch (l->op) {
  case NYIR_ADD_I64:
  case NYIR_MUL_I64:
    /*
     * Integer add/multiply are commutative, and frontends can build the
     * same indexed address with operands in either order.
     */
    return (rle_same_address(f, definition, l->a, r->a, depth + 1, budget) &&
            rle_same_address(f, definition, l->b, r->b, depth + 1, budget)) ||
           (rle_same_address(f, definition, l->a, r->b, depth + 1, budget) &&
            rle_same_address(f, definition, l->b, r->a, depth + 1, budget));
  case NYIR_SUB_I64:
  case NYIR_SHL_I64:
    return rle_same_address(f, definition, l->a, r->a, depth + 1, budget) &&
           rle_same_address(f, definition, l->b, r->b, depth + 1, budget);
  default:
    return false;
  }
}

/*
 * Redundant Load Elimination: after a STORE_LOCAL to slot S, if the
 * next LOAD_LOCAL from S has no intervening side effects, replace
 * with a COPY from the stored value.
 *
 * Carry the candidate store forward to every alias-safe load instead
 * of rescanning from every store. This gives a block-local mem2reg
 * win while keeping generated store-heavy code linear.
 */

static bool rle_special_memory(const nyr_inst_t *in) {
  return (in->flags & (NYIR_INST_F_MEM_VOLATILE | NYIR_INST_F_MEM_SEG_FS |
                        NYIR_INST_F_MEM_SEG_GS | NYIR_INST_F_MEM_NONTEMPORAL |
                        NYIR_INST_F_CONSTANT_TIME)) ||
         (nyr_effective_effects(in) & NYIR_EFFECT_VOLATILE);
}

#define NY_RLE_EDGE_CACHE 32

typedef struct {
  int address;
  int value;
  unsigned flags;
  nyr_scalar_class_t scalar_class;
} ny_rle_edge_fact_t;

typedef struct {
  size_t len;
  ny_rle_edge_fact_t facts[NY_RLE_EDGE_CACHE];
} ny_rle_edge_state_t;

/*
 * Intersect must-available facts across forward edges. A fact is retained
 * only when every predecessor carries the same SSA address, value and
 * representation. A loop backedge or unprocessed predecessor is a barrier.
 * Do not substitute path-local values (a memory PHI would be needed).
 */
static void rle_intersect_edges(ny_rle_edge_state_t *state,
                                const ny_rle_edge_state_t *other) {
  size_t w = 0;
  for (size_t i = 0; i < state->len; ++i) {
    const ny_rle_edge_fact_t *a = &state->facts[i];
    for (size_t j = 0; j < other->len; ++j) {
      const ny_rle_edge_fact_t *b = &other->facts[j];
      if (a->address == b->address && a->value == b->value &&
          a->flags == b->flags && a->scalar_class == b->scalar_class) {
        state->facts[w++] = *a;
        break;
      }
    }
  }
  state->len = w;
}

/*
 * A join-head read can be replaced by an edge-indexed SSA value, even
 * when its reaching stores differ. Require all forward, labeled edges and
 * an exact common address/representation. The original memory operations
 * remain in place, so this never speculates a potentially trapping access.
 * Limit to the PHI prefix: no movement or index invalidation is necessary.
 */
static bool rle_join_phi(nyr_func_t *f, const nyr_cfg_t *cfg,
                         const ny_rle_edge_state_t *out, size_t block,
                         nyr_inst_t *load) {
  size_t first = cfg->pred_offsets[block], last = cfg->pred_offsets[block + 1];
  if (last - first < 2 || last - first > 8 || cfg->block_label[block] < 0 ||
      (nyr_effective_effects(load) & ~(NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP)) ||
      load->imm || load->flags || load->symbol || load->extra_args_len ||
      load->phi_incoming_len || load->b >= 0 || load->c >= 0 ||
      load->d >= 0 || load->e >= 0 || load->f >= 0 ||
      (load->scalar_class != NYIR_SCALAR_I64_RAW &&
       load->scalar_class != NYIR_SCALAR_UNKNOWN)) return false;
  nyr_phi_incoming_t incoming[8];
  bool different = false;
  for (size_t p = first; p < last; ++p) {
    size_t pred = cfg->pred_blocks[p];
    if (pred >= block || !cfg->reachable[pred] || cfg->block_label[pred] < 0)
      return false;
    int v = -1;
    for (size_t j = 0; j < out[pred].len; ++j) {
      const ny_rle_edge_fact_t *fact = &out[pred].facts[j];
      if (fact->address == load->a && !fact->flags &&
          fact->scalar_class == load->scalar_class) { v = fact->value; break; }
    }
    if (v < 0 || v >= f->next_value || v == load->dst) return false;
    for (size_t j = 0; j < p - first; ++j)
      if (incoming[j].predecessor_label == cfg->block_label[pred]) return false;
    incoming[p-first] = (nyr_phi_incoming_t){cfg->block_label[pred], v};
    different |= p != first && v != incoming[0].value;
  }
  if (!different) return false;
  nyr_phi_incoming_t *edges = malloc((last-first) * sizeof(*edges));
  if (!edges) return false;
  memcpy(edges, incoming, (last-first) * sizeof(*edges));
  nyr_inst_t phi = {.op = NYIR_PHI, .dst = load->dst,
    .a = -1, .b = -1, .c = -1, .d = -1, .e = -1, .f = -1,
    .scalar_class = load->scalar_class, .debug = load->debug,
    .phi_incoming = edges, .phi_incoming_len = last-first};
  nyr_inst_payload_free(load);
  *load = phi;
  return true;
}

static bool ny_rle_single_pred_edges(nyr_func_t *f, const int *definition,
                                      bool indexed_enabled, const bool *escaped,
                                      size_t local_count, bool *any_change) {
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build_topology(f, &cfg))
    return false;
  if (!cfg.block_count) {
    nyr_cfg_free(&cfg);
    return true;
  }
  ny_rle_edge_state_t *out = calloc(cfg.block_count, sizeof(*out));
  if (!out) {
    nyr_cfg_free(&cfg);
    return false;
  }
  bool ordinary_cfg = true;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_BR_INDIRECT ||
        (f->data[i].op == NYIR_LABEL &&
         (f->data[i].flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN))) ordinary_cfg = false;
  for (size_t block = 0; block < cfg.block_count; ++block) {
    if (!cfg.reachable[block])
      continue;
    ny_rle_edge_state_t state = {0};
    size_t p0 = cfg.pred_offsets[block];
    if (block && cfg.pred_offsets[block + 1] > p0) {
      size_t p1 = cfg.pred_offsets[block + 1];
      size_t pred = cfg.pred_blocks[p0];
      if (pred < block && cfg.reachable[pred]) {
        state = out[pred];
        /*
         * The existing one-edge path is also used for functions with
         * address-taken labels. Require ordinary SSA control flow for joins.
         */
        if (p1 > p0 + 1 && (!ordinary_cfg || f->is_constant_time ||
            rle_join_disabled())) state.len = 0;
        for (size_t p = p0 + 1; state.len && p < p1; ++p) {
          pred = cfg.pred_blocks[p];
          if (pred >= block || !cfg.reachable[pred]) {
            state.len = 0;
            break;
          }
          rle_intersect_edges(&state, &out[pred]);
        }
      }
    }
    bool phi_prefix = ordinary_cfg && !f->is_constant_time &&
        !rle_join_disabled() && !rle_edge_store_fwd_disabled();
    for (size_t pc = cfg.block_start[block]; pc < cfg.block_end[block]; ++pc) {
      nyr_inst_t *in = &f->data[pc];
      if (phi_prefix && in->op == NYIR_LOAD_I64 && in->dst >= 0 && in->a >= 0 &&
          !rle_special_memory(in)) {
        int address = in->a;
        if (rle_join_phi(f, &cfg, out, block, in)) {
          if (any_change)
            *any_change = true;
          if (state.len < NY_RLE_EDGE_CACHE)
            state.facts[state.len++] = (ny_rle_edge_fact_t){address, in->dst, 0,
                                                         in->scalar_class};
          continue;
        }
      }
      if (in->op != NYIR_LABEL && in->op != NYIR_NOP && in->op != NYIR_PHI)
        phi_prefix = false;
      if ((in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) &&
          (rle_special_memory(in) || in->imm || in->symbol ||
           in->extra_args_len || in->phi_incoming_len || in->b >= 0 ||
           in->d >= 0 || in->e >= 0 || in->f >= 0 ||
           (in->op == NYIR_LOAD_I64 && in->c >= 0))) {
        state.len = 0;
        continue;
      }
      if (!rle_edge_store_fwd_disabled() && in->op == NYIR_STORE_I64 &&
          !(in->effects & NYIR_EFFECT_VOLATILE)) {
        unsigned sflags = in->flags & (NYIR_INST_F_MEM_BYTE |
                                       NYIR_INST_F_MEM_U16 |
                                       NYIR_INST_F_MEM_I32);
        size_t w = 0;
        if (definition && in->a >= 0) {
          for (size_t i = 0; i < state.len; ++i) {
            if (rle_addrs_disjoint(f, definition, in->a, sflags,
                                   state.facts[i].address,
                                   state.facts[i].flags, indexed_enabled, pc))
              state.facts[w++] = state.facts[i];
          }
        }
        state.len = w;
        if (definition && in->a >= 0 && in->c >= 0 &&
            rle_store_value_fits(f, definition, in->c, sflags)) {
          if (state.len == NY_RLE_EDGE_CACHE) {
            memmove(state.facts, state.facts + 1,
                    (NY_RLE_EDGE_CACHE - 1) * sizeof(state.facts[0]));
            --state.len;
          }
          state.facts[state.len++] =
              (ny_rle_edge_fact_t){in->a, in->c, sflags, in->scalar_class};
        }
        continue;
      }
      bool private_local_store = indexed_enabled &&
          in->op == NYIR_STORE_LOCAL && escaped && in->imm >= 0 &&
          (size_t)in->imm < local_count && !escaped[in->imm];
      if (in->op == NYIR_STORE_I64 ||
          (in->op == NYIR_STORE_LOCAL && !private_local_store) ||
          in->op == NYIR_COPY_STRUCT ||
          (in->op == NYIR_CALL && !indexed_enabled) ||
          in->op == NYIR_INLINE_ASM ||
          (nyr_effective_effects(in) &
           (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_ALLOCATION |
            NYIR_EFFECT_UNKNOWN_SIDE_EFFECT | NYIR_EFFECT_IO |
            NYIR_EFFECT_FFI | NYIR_EFFECT_THREAD | NYIR_EFFECT_VOLATILE))) {
        state.len = 0;
        continue;
      }
      if (in->op != NYIR_LOAD_I64 || in->dst < 0 || in->a < 0 ||
          (in->effects & NYIR_EFFECT_VOLATILE))
        continue;
      unsigned flags = in->flags & (NYIR_INST_F_MEM_BYTE |
                                    NYIR_INST_F_MEM_U16 |
                                    NYIR_INST_F_MEM_I32);
      bool matched = false;
      for (size_t i = 0; i < state.len; ++i) {
        const ny_rle_edge_fact_t *fact = &state.facts[i];
        bool class_ok = fact->scalar_class == in->scalar_class ||
                        (!rle_edge_store_fwd_disabled() &&
                         in->scalar_class == NYIR_SCALAR_I64_RAW &&
                         fact->scalar_class != NYIR_SCALAR_F64 &&
                         fact->scalar_class != NYIR_SCALAR_F32);
        if (fact->flags != flags || !class_ok)
          continue;
        if (fact->address != in->a &&
            (!definition ||
             !rle_same_address(f, definition, in->a, fact->address, 0,
                               &(unsigned){128})))
          continue;
        nir_make_copy(in, fact->value);
        in->alias_class = 0;
        matched = true;
        if (any_change)
          *any_change = true;
        break;
      }
      if (!matched) {
        if (state.len == NY_RLE_EDGE_CACHE) {
          memmove(state.facts, state.facts + 1,
                  (NY_RLE_EDGE_CACHE - 1) * sizeof(state.facts[0]));
          --state.len;
        }
        state.facts[state.len++] =
            (ny_rle_edge_fact_t){in->a, in->dst, flags, in->scalar_class};
      }
    }
    out[block] = state;
  }
  free(out);
  nyr_cfg_free(&cfg);
  return true;
}

static bool rle_small_memcpy_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_NYIR_SMALL_MEMCPY");
    disabled = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
  }
  return disabled != 0;
}

static unsigned rle_width_flag(unsigned w) {
  if (w == 1u)
    return NYIR_INST_F_MEM_BYTE;
  if (w == 2u)
    return NYIR_INST_F_MEM_U16;
  if (w == 4u)
    return NYIR_INST_F_MEM_I32;
  return 0u;
}

static nyr_inst_t rle_make_inst(nyr_op_t op, int dst, int a, int b, int c,
                                int64_t imm, unsigned flags,
                                nyr_scalar_class_t sc, nyr_debug_loc_t debug) {
  nyr_inst_t in = {.op = op,
                   .dst = dst,
                   .a = a,
                   .b = b,
                   .c = c,
                   .d = -1,
                   .e = -1,
                   .f = -1,
                   .imm = imm,
                   .flags = flags,
                   .scalar_class = sc,
                   .debug = debug};
  in.effects = nyr_inst_effects(&in);
  return in;
}

static bool rle_is_direct_memcpy(const nyr_inst_t *in) {
  return in && in->op == NYIR_CALL && in->symbol &&
         strcmp(in->symbol, "memcpy") == 0 && in->imm == 3 &&
         !(in->flags & (NYIR_INST_F_INDIRECT | NYIR_INST_F_SRET |
                        NYIR_INST_F_SYMBOL_NONPREEMPTIBLE)) &&
         !(in->effects & NYIR_EFFECT_VOLATILE);
}

static bool rle_inst_uses_derived(const nyr_inst_t *in, int next_value,
                                  const bool *derived) {
  int ops[] = {in->a, in->b, in->c, in->d, in->e, in->f};
  for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
    if (ops[k] >= 0 && ops[k] < next_value && derived[ops[k]])
      return true;
  for (size_t k = 0; k < in->extra_args_len; ++k)
    if (in->extra_args[k] >= 0 && in->extra_args[k] < next_value &&
        derived[in->extra_args[k]])
      return true;
  for (size_t k = 0; k < in->phi_incoming_len; ++k)
    if (in->phi_incoming[k].value >= 0 &&
        in->phi_incoming[k].value < next_value &&
        derived[in->phi_incoming[k].value])
      return true;
  return false;
}

/*
 * Recover known little-endian byte values for [src .. src + size) when `src`
 * points into a non-escaping NYIR_ALLOCA populated solely by dominating
 * constant stores in one basic block.
 */
static bool rle_const_alloca_bytes(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                   const int *defs, size_t pc, int src,
                                   int64_t size, uint8_t bytes[8]) {
  if (!f || !cfg || !defs || size < 1 || size > 8 || pc >= f->len)
    return false;
  int src_base = -1;
  int64_t src_off = 0;
  rle_addr_base_off(f, defs, src, &src_base, &src_off);
  if (src_base < 0 || src_base >= f->next_value || defs[src_base] < 0)
    return false;
  const nyr_inst_t *base_inst = &f->data[defs[src_base]];
  if (base_inst->op != NYIR_ALLOCA || src_off < 0 || base_inst->imm < size ||
      src_off > base_inst->imm - size)
    return false;

  bool *derived = calloc((size_t)f->next_value, sizeof(*derived));
  if (!derived)
    return false;
  derived[src_base] = true;
  bool changed = true;
  while (changed) {
    changed = false;
    for (size_t k = 0; k < f->len; ++k) {
      const nyr_inst_t *in = &f->data[k];
      if (in->op == NYIR_NOP || in->dst < 0 || in->dst >= f->next_value ||
          derived[in->dst])
        continue;
      int64_t c = 0;
      if (in->op == NYIR_COPY && in->a >= 0 && in->a < f->next_value &&
          derived[in->a]) {
        derived[in->dst] = true;
        changed = true;
      } else if (in->op == NYIR_ADD_I64 && in->a >= 0 && in->b >= 0 &&
                 in->a < f->next_value && in->b < f->next_value &&
                 ((derived[in->a] && !derived[in->b] &&
                   rle_const_value(f, defs, in->b, &c, 0)) ||
                  (derived[in->b] && !derived[in->a] &&
                   rle_const_value(f, defs, in->a, &c, 0)))) {
        derived[in->dst] = true;
        changed = true;
      } else if (in->op == NYIR_SUB_I64 && in->a >= 0 && in->b >= 0 &&
                 in->a < f->next_value && in->b < f->next_value &&
                 derived[in->a] && !derived[in->b] &&
                 rle_const_value(f, defs, in->b, &c, 0)) {
        derived[in->dst] = true;
        changed = true;
      }
    }
  }

  size_t pc_blk = cfg->inst_block[pc];
  size_t store_blk = SIZE_MAX;
  bool safe = true;
  for (size_t k = 0; k < f->len && safe; ++k) {
    const nyr_inst_t *in = &f->data[k];
    if (in->op == NYIR_NOP || !rle_inst_uses_derived(in, f->next_value, derived))
      continue;
    if (in->op == NYIR_COPY || in->op == NYIR_ADD_I64 ||
        in->op == NYIR_SUB_I64) {
      if (in->dst < 0 || in->dst >= f->next_value || !derived[in->dst] ||
          in->extra_args_len != 0 || in->phi_incoming_len != 0 ||
          in->c >= 0 || in->d >= 0 || in->e >= 0 || in->f >= 0)
        safe = false;
      continue;
    }
    if (in->op == NYIR_LOAD_I64) {
      if (in->a < 0 || in->a >= f->next_value || !derived[in->a] ||
          in->b >= 0 || in->c >= 0 || in->d >= 0 || in->e >= 0 ||
          in->f >= 0 || in->extra_args_len != 0 || in->phi_incoming_len != 0)
        safe = false;
      continue;
    }
    if (in->op == NYIR_COPY_STRUCT) {
      if (in->b < 0 || in->b >= f->next_value || !derived[in->b] ||
          (in->a >= 0 && in->a < f->next_value && derived[in->a]) ||
          in->c >= 0 || in->d >= 0 || in->e >= 0 || in->f >= 0 ||
          in->extra_args_len != 0 || in->phi_incoming_len != 0)
        safe = false;
      continue;
    }
    if (rle_is_direct_memcpy(in)) {
      int args[3] = {0};
      int argc = 0;
      if (in->phi_incoming_len != 0 ||
          !nyr_call_args(in, f->next_value, args, 3, &argc, NULL, 0) ||
          argc != 3 || args[0] < 0 || args[2] < 0 ||
          (args[0] < f->next_value && derived[args[0]]) ||
          (args[2] < f->next_value && derived[args[2]]))
        safe = false;
      continue;
    }
    if (in->op == NYIR_STORE_I64 && !rle_special_memory(in) &&
        in->a >= 0 && in->a < f->next_value && derived[in->a] &&
        !(in->c >= 0 && in->c < f->next_value && derived[in->c]) &&
        in->b < 0 && in->d < 0 && in->e < 0 && in->f < 0 &&
        in->extra_args_len == 0 && in->phi_incoming_len == 0) {
      int st_base = -1;
      int64_t st_off = 0;
      int64_t st_val = 0;
      rle_addr_base_off(f, defs, in->a, &st_base, &st_off);
      unsigned w = rle_mem_width(in->flags);
      if (st_base != src_base || st_off < 0 ||
          base_inst->imm < (int64_t)w ||
          st_off > base_inst->imm - (int64_t)w ||
          !rle_const_value(f, defs, in->c, &st_val, 0)) {
        safe = false;
        break;
      }
      size_t sblk = cfg->inst_block[k];
      if (sblk == pc_blk) {
        if (k >= pc) {
          safe = false;
          break;
        }
      } else if (!nyr_cfg_dominates(cfg, sblk, pc_blk)) {
        safe = false;
        break;
      }
      if (store_blk == SIZE_MAX)
        store_blk = sblk;
      else if (store_blk != sblk) {
        safe = false;
        break;
      }
      continue;
    }
    safe = false;
  }

  if (!safe || store_blk == SIZE_MAX) {
    free(derived);
    return false;
  }

  bool valid[8] = {false};
  memset(bytes, 0, 8);
  size_t end = (store_blk == pc_blk) ? pc : cfg->block_end[store_blk];
  for (size_t k = cfg->block_start[store_blk]; k < end; ++k) {
    const nyr_inst_t *in = &f->data[k];
    if (in->op != NYIR_STORE_I64 || in->a < 0 || in->a >= f->next_value ||
        !derived[in->a])
      continue;
    int st_base = -1;
    int64_t st_off = 0;
    int64_t st_val = 0;
    rle_addr_base_off(f, defs, in->a, &st_base, &st_off);
    if (!rle_const_value(f, defs, in->c, &st_val, 0)) {
      free(derived);
      return false;
    }
    unsigned w = rle_mem_width(in->flags);
    uint64_t uv = (uint64_t)st_val;
    for (unsigned b = 0; b < w; ++b) {
      int64_t pos = st_off + (int64_t)b;
      if (pos >= src_off && pos < src_off + size) {
        size_t rel = (size_t)(pos - src_off);
        bytes[rel] = (uint8_t)((uv >> (b * 8u)) & 0xffu);
        valid[rel] = true;
      }
    }
  }
  free(derived);
  for (int64_t i = 0; i < size; ++i)
    if (!valid[i])
      return false;
  return true;
}

typedef struct {
  size_t pc;
  int dst;
  int src;
  int64_t size;
  int ret_dst;
  nyr_scalar_class_t ret_sc;
  nyr_debug_loc_t debug;
  nyr_inst_t rep[24];
  size_t rep_len;
} rle_memcpy_plan_t;

static int rle_emit_ptr_offset(nyr_inst_t *rep, size_t *n, nyr_func_t *cand,
                               int base, int64_t off, nyr_debug_loc_t debug) {
  if (off == 0)
    return base;
  int off_v = cand->next_value++;
  rep[(*n)++] = rle_make_inst(NYIR_CONST_I64, off_v, -1, -1, -1, off, 0,
                              NYIR_SCALAR_I64_RAW, debug);
  int addr_v = cand->next_value++;
  rep[(*n)++] = rle_make_inst(NYIR_ADD_I64, addr_v, base, off_v, -1, 0, 0,
                              NYIR_SCALAR_I64_RAW, debug);
  return addr_v;
}

static bool rle_expand_small_memcpy(nyr_func_t *f, bool *any_change) {
  bool any_cand = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if ((in->op == NYIR_COPY_STRUCT && !(in->effects & NYIR_EFFECT_VOLATILE) &&
         in->a >= 0 && in->b >= 0 && in->c < 0 && in->dst < 0 &&
         in->imm >= 1 && in->imm <= 8) ||
        rle_is_direct_memcpy(in)) {
      any_cand = true;
      break;
    }
  }
  if (!any_cand)
    return true;

  nyr_func_t cand = {0};
  if (!nyr_ir_func_clone(f, &cand))
    return false;
  int *defs = nyr_build_defs(&cand);
  nyr_cfg_t cfg = {0};
  if (!defs || !nyr_cfg_build(&cand, &cfg)) {
    free(defs);
    nyr_cfg_free(&cfg);
    nyr_ir_func_free(&cand);
    return false;
  }

  rle_memcpy_plan_t plans[64];
  size_t plan_count = 0;
  for (size_t i = 0; i < cand.len && plan_count < 64; ++i) {
    const nyr_inst_t *in = &cand.data[i];
    if (in->op == NYIR_COPY_STRUCT && !(in->effects & NYIR_EFFECT_VOLATILE) &&
        in->a >= 0 && in->b >= 0 && in->c < 0 && in->dst < 0 &&
        in->imm >= 1 && in->imm <= 8 && in->a < cand.next_value &&
        in->b < cand.next_value) {
      plans[plan_count++] = (rle_memcpy_plan_t){.pc = i,
                                                .dst = in->a,
                                                .src = in->b,
                                                .size = in->imm,
                                                .ret_dst = -1,
                                                .ret_sc = NYIR_SCALAR_UNKNOWN,
                                                .debug = in->debug};
    } else if (rle_is_direct_memcpy(in)) {
      int args[3] = {0};
      int argc = 0;
      int64_t sz = 0;
      if (nyr_call_args(in, cand.next_value, args, 3, &argc, NULL, 0) &&
          argc == 3 && args[0] >= 0 && args[0] < cand.next_value &&
          args[1] >= 0 && args[1] < cand.next_value &&
          rle_const_value(&cand, defs, args[2], &sz, 0) && sz >= 1 &&
          sz <= 8) {
        plans[plan_count++] = (rle_memcpy_plan_t){
            .pc = i,
            .dst = args[0],
            .src = args[1],
            .size = sz,
            .ret_dst = in->dst,
            .ret_sc = in->scalar_class,
            .debug = in->debug,
        };
      }
    }
  }

  if (plan_count == 0) {
    free(defs);
    nyr_cfg_free(&cfg);
    nyr_ir_func_free(&cand);
    return true;
  }

  size_t total_extra = 0;
  for (size_t p = 0; p < plan_count; ++p) {
    rle_memcpy_plan_t *pl = &plans[p];
    int64_t chunk_off[4] = {0};
    unsigned chunk_w[4] = {0};
    unsigned nchunks = 0;
    for (int64_t off = 0, rem = pl->size; rem > 0;) {
      unsigned w = rem >= 8 ? 8u : rem >= 4 ? 4u : rem >= 2 ? 2u : 1u;
      chunk_off[nchunks] = off;
      chunk_w[nchunks] = w;
      ++nchunks;
      off += (int64_t)w;
      rem -= (int64_t)w;
    }

    uint8_t cbytes[8] = {0};
    size_t n = 0;
    if (rle_const_alloca_bytes(&cand, &cfg, defs, pl->pc, pl->src, pl->size,
                               cbytes)) {
      for (unsigned ci = 0; ci < nchunks; ++ci) {
        int64_t off = chunk_off[ci];
        unsigned w = chunk_w[ci];
        uint64_t packed = 0;
        for (unsigned b = 0; b < w; ++b)
          packed |= ((uint64_t)cbytes[off + b]) << (b * 8u);
        int addr_v =
            rle_emit_ptr_offset(pl->rep, &n, &cand, pl->dst, off, pl->debug);
        int val_v = cand.next_value++;
        pl->rep[n++] =
            rle_make_inst(NYIR_CONST_I64, val_v, -1, -1, -1, (int64_t)packed, 0,
                          NYIR_SCALAR_I64_RAW, pl->debug);
        pl->rep[n++] =
            rle_make_inst(NYIR_STORE_I64, -1, addr_v, -1, val_v, 0,
                          rle_width_flag(w), NYIR_SCALAR_I64_RAW, pl->debug);
      }
    } else {
      int tmps[4] = {-1, -1, -1, -1};
      for (unsigned ci = 0; ci < nchunks; ++ci) {
        int src_v = rle_emit_ptr_offset(pl->rep, &n, &cand, pl->src,
                                        chunk_off[ci], pl->debug);
        tmps[ci] = cand.next_value++;
        pl->rep[n++] = rle_make_inst(NYIR_LOAD_I64, tmps[ci], src_v, -1, -1, 0,
                                     rle_width_flag(chunk_w[ci]),
                                     NYIR_SCALAR_I64_RAW, pl->debug);
      }
      for (unsigned ci = 0; ci < nchunks; ++ci) {
        int dst_v = rle_emit_ptr_offset(pl->rep, &n, &cand, pl->dst,
                                        chunk_off[ci], pl->debug);
        pl->rep[n++] = rle_make_inst(NYIR_STORE_I64, -1, dst_v, -1, tmps[ci], 0,
                                     rle_width_flag(chunk_w[ci]),
                                     NYIR_SCALAR_UNKNOWN, pl->debug);
      }
    }
    if (pl->ret_dst >= 0) {
      pl->rep[n++] = rle_make_inst(NYIR_COPY, pl->ret_dst, pl->dst, -1, -1, 0,
                                   0, pl->ret_sc, pl->debug);
    }
    pl->rep_len = n;
    if (n > 1)
      total_extra += n - 1;
  }

  free(defs);
  nyr_cfg_free(&cfg);

  if (total_extra > 0 && !nir_ensure_inst_space(&cand, total_extra)) {
    nyr_ir_func_free(&cand);
    return false;
  }

  for (size_t p = plan_count; p > 0; --p) {
    const rle_memcpy_plan_t *pl = &plans[p - 1];
    size_t pc = pl->pc;
    nyr_inst_discard(&cand.data[pc]);
    if (pl->rep_len > 1) {
      memmove(&cand.data[pc + pl->rep_len], &cand.data[pc + 1],
              (cand.len - (pc + 1)) * sizeof(*cand.data));
      cand.len += pl->rep_len - 1;
    }
    for (size_t k = 0; k < pl->rep_len; ++k)
      cand.data[pc + k] = pl->rep[k];
  }

  char err[256] = {0};
  if (!nyr_ir_verify(&cand, err, sizeof(err))) {
    nyr_ir_func_free(&cand);
    return true;
  }
  nyr_func_replace(f, &cand);
  if (any_change)
    *any_change = true;
  return true;
}

bool nyr_redundant_load_elim_with_changes(nyr_func_t *f, bool *any_change) {
  if (any_change)
    *any_change = false;
  if (!f || f->next_value <= 0)
    return true;
  bool rewrote = false;
  bool indexed_enabled = !rle_indexed_disjoint_disabled();
  if (!rle_small_memcpy_disabled() && !rle_expand_small_memcpy(f, &rewrote))
    return false;
  size_t count = nyr_max_local(f);
  bool has_memory_address = false;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_op_t op = f->data[i].op;
    if (op == NYIR_LOAD_I64 || op == NYIR_STORE_I64 ||
        op == NYIR_VEC4_LOAD_F64 || op == NYIR_VEC8_LOAD_F32 ||
        op == NYIR_VEC4_LOAD_I64 || op == NYIR_VEC8_LOAD_I64 ||
        op == NYIR_VEC4_STORE_F64 || op == NYIR_VEC8_STORE_F32 ||
        op == NYIR_VEC4_STORE_I64 || op == NYIR_VEC8_STORE_I64) {
      has_memory_address = true;
      break;
    }
  }

  int *available_value =
      count ? (int *)malloc(count * sizeof(*available_value)) : NULL;
  unsigned *available_epoch =
      count ? (unsigned *)calloc(count, sizeof(*available_epoch)) : NULL;
  bool *escaped = count ? (bool *)calloc(count, sizeof(*escaped)) : NULL;
  uint32_t *value_alias =
      (uint32_t *)calloc((size_t)f->next_value, sizeof(*value_alias));
  int *definition =
      has_memory_address
          ? (int *)malloc((size_t)f->next_value * sizeof(*definition))
          : NULL;
  if ((count && (!available_value || !available_epoch || !escaped)) ||
      !value_alias || (has_memory_address && !definition)) {
    free(available_value);
    free(available_epoch);
    free(escaped);
    free(value_alias);
    free(definition);
    return false;
  }
  if (definition)
    for (int v = 0; v < f->next_value; ++v)
      definition[v] = -1;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->dst < 0 || in->dst >= f->next_value)
      continue;
    if (definition)
      definition[in->dst] = (int)i;
    switch (in->op) {
    case NYIR_ADDR_LOCAL:
    case NYIR_ADDR_SYMBOL:
    case NYIR_ALLOCA:
    case NYIR_ADD_I64:
    case NYIR_SUB_I64:
      value_alias[in->dst] = in->alias_class;
      break;
    case NYIR_COPY:
      /*
       * COPY carries value provenance. A load's alias_class describes the
       * address it reads, not a pointer value stored at that address.
       */
      if (in->a >= 0 && in->a < f->next_value)
        value_alias[in->dst] = value_alias[in->a];
      break;
    default:
      /*
       * Loaded pointers, call results, PHIs, and unknown producers remain
       * may-alias-anything until a dedicated value-provenance fact exists.
       */
      break;
    }
  }
  /*
   * A local whose address is never materialized cannot be observed or
   * clobbered by a call.  Compute this once for the whole function instead
   * of treating every call as a blanket local-memory barrier.  Conversely,
   * never forward an address-taken local here: generic pointer loads/stores
   * may alias it even without a call.
   */
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_ADDR_LOCAL && in->imm >= 0 && (size_t)in->imm < count)
      escaped[in->imm] = true;
  }
#define NY_MEM_FORWARD_MAX 64
  typedef struct {
    int addr;
    int value;
    unsigned flags;
    nyr_scalar_class_t scalar_class;
  } ny_mem_avail_t;
  ny_mem_avail_t mem_avail[NY_MEM_FORWARD_MAX];
  size_t mem_avail_count = 0;
  int vector_addr = -1;
  int vector_value = -1;
  nyr_op_t vector_store_op = NYIR_NOP;

  unsigned epoch = 1;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL || in->op == NYIR_BR || in->op == NYIR_BR_IF ||
        in->op == NYIR_RET) {
      mem_avail_count = 0;
      vector_addr = vector_value = -1;
      vector_store_op = NYIR_NOP;
      if (++epoch == 0) {
        if (count)
          memset(available_epoch, 0, count * sizeof(*available_epoch));
        epoch = 1;
      }
      continue;
    }
    if (in->op == NYIR_CALL) {
      unsigned eff = nyr_effective_effects(in);
      if (eff & (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_ALLOCATION |
                 NYIR_EFFECT_UNKNOWN_SIDE_EFFECT | NYIR_EFFECT_IO |
                 NYIR_EFFECT_FFI | NYIR_EFFECT_THREAD | NYIR_EFFECT_VOLATILE)) {
        mem_avail_count = 0;
        vector_addr = vector_value = -1;
        vector_store_op = NYIR_NOP;
      }
      /*
       * An address-taken local can be changed through a pointer captured by
       * an earlier call, even if this call has no explicit pointer argument.
       * A local whose address is never taken remains private to this frame.
       */
      for (size_t slot = 0; slot < count; ++slot)
        if (escaped[slot])
          available_epoch[slot] = 0;
      continue;
    }
    if ((in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) &&
        rle_special_memory(in)) {
      mem_avail_count = 0;
      vector_addr = vector_value = -1;
      vector_store_op = NYIR_NOP;
      if (count)
        memset(available_epoch, 0, count * sizeof(*available_epoch));
      continue;
    }
    if (in->op == NYIR_STORE_I64) {
      vector_addr = vector_value = -1;
      vector_store_op = NYIR_NOP;
      int addr = in->a;
      int val = in->c;
      unsigned flags = in->flags & (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 |
                                    NYIR_INST_F_MEM_I32);
      if (val >= 0 && !rle_store_value_fits(f, definition, val, flags))
        val = -1; /* narrowing store: the cached value would be wrong */
      /*
       * Keep only entries proven disjoint from this store. Distinct SSA
       * values and alias classes alone cannot rule out wrapping addresses.
       */
      size_t w = 0;
      bool stored_entry = false;
      for (size_t m = 0; m < mem_avail_count; ++m) {
        if (addr >= 0 && val >= 0 &&
            (mem_avail[m].addr == addr ||
             rle_same_address(f, definition, addr, mem_avail[m].addr, 0,
                              &(unsigned){128})) &&
            mem_avail[m].flags == flags &&
            mem_avail[m].scalar_class == in->scalar_class) {
          mem_avail[w].addr = addr;
          mem_avail[w].value = val;
          mem_avail[w].flags = flags;
          mem_avail[w].scalar_class = in->scalar_class;
          ++w;
          stored_entry = true;
          continue;
        }
        /*
         * An alias class cannot prove two computed pointers disjoint: an
         * unbounded offset may wrap into another allocation's address.
         */
        if (rle_addrs_disjoint(f, definition, addr, flags, mem_avail[m].addr,
                               mem_avail[m].flags, indexed_enabled, i))
          mem_avail[w++] = mem_avail[m];
      }
      mem_avail_count = w;
      if (!stored_entry && addr >= 0 && val >= 0 &&
          mem_avail_count < NY_MEM_FORWARD_MAX)
        mem_avail[mem_avail_count++] =
            (ny_mem_avail_t){addr, val, flags, in->scalar_class};
      continue;
    }
    /*
     * Aggregate copy has a destination in .a and a read-only source in .b.
     * Keep facts only for direct distinct symbols or byte-bounded separate
     * stack objects; a class for an indexed address is insufficient.
     */
    if (in->op == NYIR_COPY_STRUCT) {
      vector_addr = vector_value = -1;
      vector_store_op = NYIR_NOP;
      if (in->a < 0 || in->imm <= 0 || in->imm > UINT32_MAX) {
        mem_avail_count = 0;
      } else {
        size_t w = 0;
        for (size_t m = 0; m < mem_avail_count; ++m) {
          if (rle_direct_distinct_symbols(f, definition, in->a,
                                          mem_avail[m].addr) ||
              (indexed_enabled &&
               rle_indexed_stack_disjoint(f, definition, in->a,
                                          (unsigned)in->imm,
                                          mem_avail[m].addr,
                                          rle_mem_width(mem_avail[m].flags))))
            mem_avail[w++] = mem_avail[m];
        }
        mem_avail_count = w;
      }
      continue;
    }
    if (in->op == NYIR_VEC4_STORE_F64 || in->op == NYIR_VEC8_STORE_F32 ||
        in->op == NYIR_VEC4_STORE_I64 || in->op == NYIR_VEC8_STORE_I64) {
      mem_avail_count = 0;
      vector_addr = in->a;
      vector_value = in->b >= 0 ? in->b : in->c;
      vector_store_op = in->op;
      continue;
    }
    if (in->op == NYIR_VEC4_LOAD_F64 || in->op == NYIR_VEC8_LOAD_F32 ||
        in->op == NYIR_VEC4_LOAD_I64 || in->op == NYIR_VEC8_LOAD_I64) {
      bool matching_type = (in->op == NYIR_VEC4_LOAD_F64 &&
                            vector_store_op == NYIR_VEC4_STORE_F64) ||
                           (in->op == NYIR_VEC8_LOAD_F32 &&
                            vector_store_op == NYIR_VEC8_STORE_F32) ||
                           (in->op == NYIR_VEC4_LOAD_I64 &&
                            vector_store_op == NYIR_VEC4_STORE_I64) ||
                           (in->op == NYIR_VEC8_LOAD_I64 &&
                            vector_store_op == NYIR_VEC8_STORE_I64);
      if (matching_type && vector_value >= 0 && in->dst >= 0 && definition &&
          rle_same_address(f, definition, in->a, vector_addr, 0,
                           &(unsigned){128})) {
        nir_make_copy(in, vector_value);
        in->alias_class =
            vector_value < f->next_value ? value_alias[vector_value] : 0;
        rewrote = true;
      }
      continue;
    }
    if (vector_value >= 0 &&
        (nyr_effective_effects(in) &
         (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_ALLOCATION |
          NYIR_EFFECT_UNKNOWN_SIDE_EFFECT | NYIR_EFFECT_IO |
          NYIR_EFFECT_FFI | NYIR_EFFECT_THREAD | NYIR_EFFECT_VOLATILE))) {
      vector_addr = vector_value = -1;
      vector_store_op = NYIR_NOP;
    }
    if (in->op == NYIR_LOAD_I64 && in->dst >= 0 &&
        !(in->effects & NYIR_EFFECT_VOLATILE)) {
      int addr = in->a;
      unsigned flags = in->flags & (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_U16 |
                                    NYIR_INST_F_MEM_I32);
      if (addr >= 0) {
        bool forwarded = false;
        for (size_t m = 0; m < mem_avail_count; ++m) {
          if (mem_avail[m].flags == flags &&
              rle_same_address(f, definition, addr, mem_avail[m].addr, 0,
                               &(unsigned){128}) &&
              (mem_avail[m].scalar_class == in->scalar_class ||
               /*
                * A raw load of a stored float is a bit reinterpretation, not
                * a copy of the float value.
                */
               (in->scalar_class == NYIR_SCALAR_I64_RAW &&
                mem_avail[m].scalar_class != NYIR_SCALAR_F64 &&
                mem_avail[m].scalar_class != NYIR_SCALAR_F32))) {
            /*
             * Replace the load through the shared shape constructor so
             * metadata derived from the old memory read (notably range and
             * alias facts) cannot survive as facts about the copied value.
             */
            nir_make_copy(in, mem_avail[m].value);
            rewrote = true;
            in->alias_class =
                mem_avail[m].value >= 0 && mem_avail[m].value < f->next_value
                    ? value_alias[mem_avail[m].value]
                    : 0;
            forwarded = true;
            break;
          }
        }
        if (!forwarded) {
          bool found = false;
          for (size_t m = 0; m < mem_avail_count; ++m) {
            if (mem_avail[m].addr == addr) {
              mem_avail[m].value = in->dst;
              mem_avail[m].flags = flags;
              found = true;
              break;
            }
          }
          if (!found && mem_avail_count < NY_MEM_FORWARD_MAX) {
            mem_avail[mem_avail_count++] =
                (ny_mem_avail_t){addr, in->dst, flags, in->scalar_class};
          }
        }
      }
      continue;
    }
    bool private_local_store = indexed_enabled &&
        in->op == NYIR_STORE_LOCAL && escaped && in->imm >= 0 &&
        (size_t)in->imm < count && !escaped[in->imm];
    if (in->op == NYIR_INLINE_ASM ||
        (in->op == NYIR_STORE_LOCAL && !private_local_store) ||
        (nyr_effective_effects(in) &
         (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_ALLOCATION |
          NYIR_EFFECT_UNKNOWN_SIDE_EFFECT | NYIR_EFFECT_IO |
          NYIR_EFFECT_FFI | NYIR_EFFECT_THREAD | NYIR_EFFECT_VOLATILE))) {
      mem_avail_count = 0;
      vector_addr = vector_value = -1;
      vector_store_op = NYIR_NOP;
    }
    if (in->imm < 0 || (size_t)in->imm >= count)
      continue;
    size_t slot = (size_t)in->imm;

    if (in->op == NYIR_ADDR_LOCAL || escaped[slot]) {
      available_epoch[slot] = 0;
      continue;
    }
    if (in->op == NYIR_STORE_LOCAL) {
      available_value[slot] = in->a;
      available_epoch[slot] = epoch;
      continue;
    }
    if (in->op == NYIR_LOAD_LOCAL && in->dst >= 0) {
      if (available_epoch[slot] == epoch) {
        int source = available_value[slot];
        uint32_t source_alias =
            source >= 0 && source < f->next_value ? value_alias[source] : 0;
        nir_make_copy(in, source);
        rewrote = true;
        /*
         * The source fact was computed from value provenance above; the old
         * LOAD_LOCAL alias class described the slot access, not this value.
         */
        in->alias_class = source_alias;
      } else {
        available_value[slot] = in->dst;
        available_epoch[slot] = epoch;
      }
    }
  }
#undef NY_MEM_FORWARD_MAX
  free(available_value);
  free(available_epoch);
  free(value_alias);
  bool edge_ok = ny_rle_single_pred_edges(f, definition, indexed_enabled,
                                         escaped, count, &rewrote);
  free(escaped);
  free(definition);
  if (any_change)
    *any_change = rewrote;
  return edge_ok;
}

bool nyr_redundant_load_elim(nyr_func_t *f) {
  bool changed = false;
  return nyr_redundant_load_elim_with_changes(f, &changed);
}
