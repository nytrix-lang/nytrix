/*
 * Block-local dead-store elimination for heap and vector stores.
 *
 * A store S1 is dead when a later store S2 in the same block writes the same
 * address with the same opcode (same width) and nothing between them can
 * observe S1:
 *
 *   - no call or instruction with unknown, volatile, I/O, thread or FFI
 *     effects (they may read any memory);
 *   - every memory read in between provably addresses a different object.
 *
 * Object identity comes from provenance: an address that reaches, through
 * COPY and base-pointer ADD/SUB, the result of a typed-buffer constructor
 * call or an ALLOCA names that fresh allocation; anything else is unknown
 * and blocks the proof. Addresses are compared structurally through copies,
 * constants, and pure integer arithmetic.
 *
 * The motivating shape is an unrolled `C[i] = C[i] + a_k * B[k][i]` update,
 * which stores the running sum after every term although only the last
 * store is observable when `B` and `C` are distinct buffers.
 */
#include "code/backend/passes/util.h"
#include <stdlib.h>
#include <string.h>

static const nyr_inst_t *md_def(const nyr_func_t *f, const int *defs, int v) {
  if (v < 0 || v >= f->next_value || defs[v] < 0)
    return NULL;
  return &f->data[defs[v]];
}

static int md_strip(const nyr_func_t *f, const int *defs, int v) {
  for (int depth = 0; depth < 32; ++depth) {
    const nyr_inst_t *d = md_def(f, defs, v);
    if (!d || d->op != NYIR_COPY || d->a < 0)
      return v;
    v = d->a;
  }
  return v;
}

/*
 * Allocation root of an address, or -1 when unknown.
 */
static int md_root_depth(const nyr_func_t *f, const int *defs, int v,
                         int depth);

/*
 * Allocation root of a loop-carried pointer. A PHI keeps the identity of the
 * object when every incoming edge either passes the PHI itself along (an
 * in-object recurrence through `phi + k`) or names the same allocation; edges
 * that name different allocations leave the root unknown.
 */
static int md_phi_root(const nyr_func_t *f, const int *defs,
                       const nyr_inst_t *phi, int depth) {
  if (!phi->phi_incoming || phi->phi_incoming_len == 0 || depth > 8)
    return -1;
  int root = -1;
  for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
    int in = md_strip(f, defs, phi->phi_incoming[k].value);
    const nyr_inst_t *d = md_def(f, defs, in);
    if (d && (d->op == NYIR_ADD_I64 || d->op == NYIR_SUB_I64) && d->a >= 0 &&
        md_strip(f, defs, d->a) == phi->dst)
      continue; /* stays inside the object this PHI already names */
    if (d && phi->phi_incoming[k].value == phi->dst)
      continue;
    int r = md_root_depth(f, defs, in, depth + 1);
    if (r < 0)
      return -1;
    if (root < 0)
      root = r;
    else if (root != r)
      return -1;
  }
  return root;
}

static int md_root_depth(const nyr_func_t *f, const int *defs, int v,
                         int depth) {
  if (depth > 8)
    return -1;
  for (int step = 0; step < 64; ++step) {
    v = md_strip(f, defs, v);
    const nyr_inst_t *d = md_def(f, defs, v);
    if (!d)
      return -1;
    if (d->op == NYIR_PHI && d->dst == v)
      return md_phi_root(f, defs, d, depth + 1);
    if (d->op == NYIR_ALLOCA)
      return v;
    if (d->op == NYIR_CALL && d->symbol &&
        (strcmp(d->symbol, "rt_tbuf_new_typed_raw") == 0 ||
         strcmp(d->symbol, "rt_tbuf_new_raw") == 0 ||
         strcmp(d->symbol, "malloc") == 0 ||
         strcmp(d->symbol, "calloc") == 0))
      return v;
    if ((d->op == NYIR_ADD_I64 || d->op == NYIR_SUB_I64) && d->a >= 0) {
      v = d->a;
      continue;
    }
    return -1;
  }
  return -1;
}

static int md_root(const nyr_func_t *f, const int *defs, int v) {
  return md_root_depth(f, defs, v, 0);
}

static bool md_const(const nyr_func_t *f, const int *defs, int v,
                     int64_t *out) {
  v = md_strip(f, defs, v);
  const nyr_inst_t *d = md_def(f, defs, v);
  if (!d || d->op != NYIR_CONST_I64)
    return false;
  *out = d->imm;
  return true;
}

static void md_base_off(const nyr_func_t *f, const int *defs, int v,
                        int *base_out, int64_t *off_out) {
  int cur = v;
  int64_t off = 0;
  for (int depth = 0; depth < 32; ++depth) {
    cur = md_strip(f, defs, cur);
    const nyr_inst_t *d = md_def(f, defs, cur);
    if (!d)
      break;
    if (d->op == NYIR_ADD_I64) {
      int64_t c = 0;
      if (md_const(f, defs, d->b, &c)) {
        off += c;
        cur = d->a;
        continue;
      }
      if (md_const(f, defs, d->a, &c)) {
        off += c;
        cur = d->b;
        continue;
      }
    } else if (d->op == NYIR_SUB_I64) {
      int64_t c = 0;
      if (md_const(f, defs, d->b, &c)) {
        off -= c;
        cur = d->a;
        continue;
      }
    }
    break;
  }
  *base_out = cur;
  *off_out = off;
}

static int64_t md_op_width(const nyr_inst_t *in) {
  if (in->op == NYIR_VEC4_LOAD_F64 || in->op == NYIR_VEC4_STORE_F64 ||
      in->op == NYIR_VEC8_LOAD_F32 || in->op == NYIR_VEC8_STORE_F32 ||
      in->op == NYIR_VEC8_LOAD_I64 || in->op == NYIR_VEC8_STORE_I64)
    return 32;
  if (in->op == NYIR_VEC4_LOAD_I64 || in->op == NYIR_VEC4_STORE_I64)
    return 16;
  if (in->flags & NYIR_INST_F_MEM_BYTE)
    return 1;
  if (in->flags & NYIR_INST_F_MEM_U16)
    return 2;
  if (in->flags & NYIR_INST_F_MEM_I32)
    return 4;
  return 8;
}

static bool md_disjoint(const nyr_func_t *f, const int *defs,
                        const nyr_inst_t *a, const nyr_inst_t *b) {
  int ra = md_root(f, defs, a->a);
  int rb = md_root(f, defs, b->a);
  if (ra >= 0 && rb >= 0 && ra != rb)
    return true;
  int ba = -1, bb = -1;
  int64_t oa = 0, ob = 0;
  md_base_off(f, defs, a->a, &ba, &oa);
  md_base_off(f, defs, b->a, &bb, &ob);
  if (ba >= 0 && ba == bb) {
    int64_t wa = md_op_width(a), wb = md_op_width(b);
    return (oa + wa <= ob) || (ob + wb <= oa);
  }
  return false;
}

static bool md_same(const nyr_func_t *f, const int *defs, int x, int y,
                    int depth) {
  if (depth > 16)
    return false;
  x = md_strip(f, defs, x);
  y = md_strip(f, defs, y);
  if (x == y)
    return x >= 0;
  const nyr_inst_t *a = md_def(f, defs, x), *b = md_def(f, defs, y);
  if (!a || !b || a->op != b->op)
    return false;
  switch (a->op) {
  case NYIR_CONST_I64:
    return a->imm == b->imm;
  case NYIR_ADD_I64:
  case NYIR_MUL_I64:
    return (md_same(f, defs, a->a, b->a, depth + 1) &&
            md_same(f, defs, a->b, b->b, depth + 1)) ||
           (md_same(f, defs, a->a, b->b, depth + 1) &&
            md_same(f, defs, a->b, b->a, depth + 1));
  case NYIR_SUB_I64:
  case NYIR_SHL_I64:
    return md_same(f, defs, a->a, b->a, depth + 1) &&
           md_same(f, defs, a->b, b->b, depth + 1);
  default:
    return false;
  }
}

static bool md_is_store(nyr_op_t op) {
  return op == NYIR_STORE_I64 || op == NYIR_VEC4_STORE_F64 ||
         op == NYIR_VEC8_STORE_F32 || op == NYIR_VEC8_STORE_I64 ||
         op == NYIR_VEC4_STORE_I64;
}

static bool md_is_load(nyr_op_t op) {
  return op == NYIR_LOAD_I64 || op == NYIR_VEC4_LOAD_F64 ||
         op == NYIR_VEC8_LOAD_F32 || op == NYIR_VEC4_LOAD_I64 ||
         op == NYIR_VEC8_LOAD_I64;
}

static const unsigned MD_BARRIER = NYIR_EFFECT_CALL | NYIR_EFFECT_VOLATILE |
                                   NYIR_EFFECT_IO | NYIR_EFFECT_THREAD |
                                   NYIR_EFFECT_UNKNOWN_SIDE_EFFECT |
                                   NYIR_EFFECT_ALLOCATION;

static bool md_uses_derived(const nyr_inst_t *in, const bool *derived,
                            int limit) {
  const int ops[] = {in->a, in->b, in->c, in->d, in->e, in->f};
  for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k) {
    int v = ops[k];
    if (v >= 0 && v < limit && derived[v])
      return true;
  }
  for (size_t k = 0; k < in->extra_args_len; ++k) {
    int v = in->extra_args[k];
    if (v >= 0 && v < limit && derived[v])
      return true;
  }
  if (in->op == NYIR_PHI) {
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      int v = in->phi_incoming[k].value;
      if (v >= 0 && v < limit && derived[v])
        return true;
    }
  }
  return false;
}

static bool md_non_addr_uses_derived(const nyr_inst_t *in, const bool *derived,
                                     int limit) {
  const int ops[] = {in->b, in->c, in->d, in->e, in->f};
  for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k) {
    int v = ops[k];
    if (v >= 0 && v < limit && derived[v])
      return true;
  }
  for (size_t k = 0; k < in->extra_args_len; ++k) {
    int v = in->extra_args[k];
    if (v >= 0 && v < limit && derived[v])
      return true;
  }
  return false;
}

/*
 * Stores to a local ALLOCA whose derived pointers never escape or get read
 * (only pointer arithmetic/copies/PHIs and non-escaping stores) are dead.
 */
static void md_elim_writeonly_allocas(nyr_func_t *f) {
  static int no_woa = -1;
  if (no_woa < 0)
    no_woa = getenv("NYTRIX_NO_DSE_WRITEONLY_ALLOCA") != NULL ? 1 : 0;
  if (no_woa || f->next_value <= 0)
    return;
  int limit = f->next_value;
  bool *derived = calloc((size_t)limit, sizeof(bool));
  if (!derived)
    return;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *al = &f->data[i];
    if (al->op != NYIR_ALLOCA || al->dst < 0 || al->dst >= limit ||
        (al->flags & NYIR_INST_F_CONSTANT_TIME) ||
        (nyr_effective_effects(al) & NYIR_EFFECT_VOLATILE))
      continue;
    memset(derived, 0, (size_t)limit * sizeof(bool));
    derived[al->dst] = true;
    bool observed = false;
    bool progress = true;
    while (progress && !observed) {
      progress = false;
      for (size_t j = 0; j < f->len; ++j) {
        const nyr_inst_t *in = &f->data[j];
        if (in->op == NYIR_NOP || !md_uses_derived(in, derived, limit))
          continue;
        unsigned eff = nyr_effective_effects(in);
        if (in->op == NYIR_COPY && in->dst >= 0 && in->dst < limit &&
            in->a >= 0 && in->a < limit && derived[in->a] &&
            !md_non_addr_uses_derived(in, derived, limit) && !(eff & MD_BARRIER)) {
          if (!derived[in->dst]) {
            derived[in->dst] = true;
            progress = true;
          }
          continue;
        }
        if ((in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64) &&
            in->dst >= 0 && in->dst < limit && !(eff & MD_BARRIER)) {
          bool a_der = in->a >= 0 && in->a < limit && derived[in->a];
          bool b_der = in->b >= 0 && in->b < limit && derived[in->b];
          bool other = false;
          const int rest[] = {in->c, in->d, in->e, in->f};
          for (size_t k = 0; k < 4; ++k)
            if (rest[k] >= 0 && rest[k] < limit && derived[rest[k]])
              other = true;
          bool ok = !other && in->extra_args_len == 0 &&
                    ((in->op == NYIR_ADD_I64 && (a_der ^ b_der)) ||
                     (in->op == NYIR_SUB_I64 && a_der && !b_der));
          if (ok) {
            if (!derived[in->dst]) {
              derived[in->dst] = true;
              progress = true;
            }
            continue;
          }
        }
        if (in->op == NYIR_PHI && in->dst >= 0 && in->dst < limit &&
            in->a < 0 && in->b < 0 && in->c < 0 && in->extra_args_len == 0) {
          if (!derived[in->dst]) {
            derived[in->dst] = true;
            progress = true;
          }
          continue;
        }
        if (md_is_store(in->op) && in->a >= 0 && in->a < limit &&
            derived[in->a] && !md_non_addr_uses_derived(in, derived, limit) &&
            !(eff & MD_BARRIER) && !(in->flags & NYIR_INST_F_CONSTANT_TIME)) {
          continue;
        }
        observed = true;
        break;
      }
    }
    if (observed)
      continue;
    for (size_t j = 0; j < f->len; ++j) {
      nyr_inst_t *in = &f->data[j];
      if (md_is_store(in->op) && in->a >= 0 && in->a < limit &&
          derived[in->a] && !md_non_addr_uses_derived(in, derived, limit) &&
          !(nyr_effective_effects(in) & MD_BARRIER) &&
          !(in->flags & NYIR_INST_F_CONSTANT_TIME)) {
        nyr_inst_discard(in);
      }
    }
  }
  free(derived);
}

bool nyr_mem_dse(nyr_func_t *f) {
  static int no_dse = -1;
  if (no_dse < 0)
    no_dse = getenv("NYTRIX_NO_MEM_DSE") != NULL ? 1 : 0;
  if (!f || f->next_value == 0 || !f->len || no_dse)
    return true;
  md_elim_writeonly_allocas(f);
  int *defs = nyr_build_defs(f);
  if (!defs)
    return false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *s1 = &f->data[i];
    if (!md_is_store(s1->op) || s1->a < 0 || s1->flags != 0 ||
        (nyr_effective_effects(s1) & MD_BARRIER))
      continue;
    int root = md_root(f, defs, s1->a);
    if (root < 0)
      continue;
    for (size_t j = i + 1; j < f->len; ++j) {
      const nyr_inst_t *in = &f->data[j];
      if (in->op == NYIR_NOP)
        continue;
      if (in->op == NYIR_LABEL || in->op == NYIR_BR || in->op == NYIR_BR_IF ||
          in->op == NYIR_RET || in->op == NYIR_PHI)
        break; /* block boundary */
      if (in->op == s1->op && in->flags == 0) {
        int b1 = -1, b2 = -1;
        int64_t o1 = 0, o2 = 0;
        md_base_off(f, defs, s1->a, &b1, &o1);
        md_base_off(f, defs, in->a, &b2, &o2);
        if ((b1 >= 0 && b1 == b2 && o1 == o2) ||
            md_same(f, defs, in->a, s1->a, 0)) {
          nyr_inst_discard(&f->data[i]);
          break;
        }
      }
      unsigned eff = nyr_effective_effects(in);
      if ((eff & MD_BARRIER) || in->op == NYIR_CALL)
        break;
      bool reads = md_is_load(in->op) || (eff & NYIR_EFFECT_READ_MEMORY);
      if (reads) {
        if (!md_is_load(in->op) || in->a < 0)
          break;
        if (!md_disjoint(f, defs, s1, in))
          break;
      }
    }
  }
  free(defs);
  return true;
}
