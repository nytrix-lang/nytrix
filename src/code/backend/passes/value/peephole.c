/*
 * Peephole optimizer: local instruction-sequence rewriting for
 * common patterns — algebraic identities, bitwise simplifications,
 * branchless selects, and two-level cancellations (e.g. (x+y)-y → x,
 * (x^y)^y → x, (x-y)+y → x). Run at O1+, re-run after IRCE.
 *
 * References:
 *  Warren — Hacker's Delight, 2nd Ed. (2012).
 *   Ch.2: bit manipulation identities, branchless abs/min/max/sign.
 *   Ch.10: division by constants (Granlund-Montgomery algorithm).
 *  Granlund & Montgomery — "Division by Invariant Integers using
 *   Multiplication" (PLDI 1994). §3 unsigned, §4 signed, §5 modulo.
 *  Bansal & Aiken — "Automatic Generation of Peephole Superoptimizers"
 *   (ASPLOS 2006). Exhaustive enumeration, Alive2-style validation.
 */
#include "base/common.h"
#include "base/compat.h"
#include "base/debug.h"
#include "base/parallel.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include "nyr/target.h"
#include <limits.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  nyr_func_t *f;
  const bool *known;
  const int64_t *value;
  const unsigned char *kind;
  _Atomic bool *changed;
} nir_peephole_parallel_ctx_t;

/*
 * Every use of v is a branch condition, directly or through one COPY. A
 * value read as data (tagged-bool decoding, selects) keeps its exact form.
 */
static bool nir_only_branch_uses(const nyr_func_t *f, int v) {
  if (!f || v < 0)
    return false;
  bool any = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_NOP)
      continue;
    bool uses = in->a == v || in->b == v || in->c == v || in->d == v ||
                in->e == v || in->f == v;
    for (size_t k = 0; !uses && k < in->extra_args_len; ++k)
      uses = in->extra_args[k] == v;
    for (size_t k = 0; !uses && k < in->phi_incoming_len; ++k)
      uses = in->phi_incoming[k].value == v;
    if (!uses)
      continue;
    any = true;
    if (in->op == NYIR_BR_IF && in->a == v && in->b != v)
      continue;
    if (in->op == NYIR_COPY && in->a == v && in->dst >= 0) {
      for (size_t j = 0; j < f->len; ++j) {
        const nyr_inst_t *u = &f->data[j];
        if (u->op == NYIR_NOP)
          continue;
        bool u_uses = u->a == in->dst || u->b == in->dst || u->c == in->dst ||
                      u->d == in->dst || u->e == in->dst || u->f == in->dst;
        for (size_t k = 0; !u_uses && k < u->extra_args_len; ++k)
          u_uses = u->extra_args[k] == in->dst;
        for (size_t k = 0; !u_uses && k < u->phi_incoming_len; ++k)
          u_uses = u->phi_incoming[k].value == in->dst;
        if (u_uses && !(u->op == NYIR_BR_IF && u->a == in->dst &&
                        u->b != in->dst))
          return false;
      }
      continue;
    }
    return false;
  }
  return any;
}

/*
 * A def-map entry is only trusted while it still points at the instruction
 * that defines the value.  Inserting rewrites (nir_rewrite_shl/neg) shift
 * later indices and make cached entries stale; matching on a stale entry
 * turned algebraic identities into unsound cancellations (sha256 schedule
 * corruption).  Re-derive validity at each use instead.
 */
static const nyr_inst_t *nir_def_inst(const nyr_func_t *f, const int *defs,
                                      int value) {
  if (!defs || value < 0 || value >= f->next_value)
    return NULL;
  int idx = defs[value];
  if (idx < 0 || (size_t)idx >= f->len)
    return NULL;
  const nyr_inst_t *def = &f->data[idx];
  return def->dst == value ? def : NULL;
}

static bool nir_is_const_value(const nyr_func_t *f, const int *defs, int value,
                               int64_t expected) {
  const nyr_inst_t *def = nir_def_inst(f, defs, value);
  return def && def->op == NYIR_CONST_I64 && def->imm == expected;
}

static const nyr_inst_t *nir_boolean_compare_root(const nyr_func_t *f,
                                                  const int *defs, int value,
                                                  unsigned depth) {
  if (!f || !defs || depth > 16)
    return NULL;
  const nyr_inst_t *def = nir_def_inst(f, defs, value);
  if (!def)
    return NULL;
  if (def->op == NYIR_CMP_I64 || def->op == NYIR_CMP_F64 ||
      def->op == NYIR_CMP_F32)
    return def;
  if (def->op == NYIR_COPY)
    return nir_boolean_compare_root(f, defs, def->a, depth + 1);
  if (def->op == NYIR_AND_I64) {
    int other = -1;
    if (nir_is_const_value(f, defs, def->a, 1))
      other = def->b;
    else if (nir_is_const_value(f, defs, def->b, 1))
      other = def->a;
    if (other >= 0)
      return nir_boolean_compare_root(f, defs, other, depth + 1);
  }
  return NULL;
}

/*
 * Prove copy/PHI cycles boolean without assuming an unresolved backedge is
 * boolean. Every reachable definition must preserve {0,1}, and every node
 * must reach a real boolean producer. In particular, a closed undef cycle
 * cannot borrow a proof from an unrelated constant input of the root PHI.
 * The fixed cap bounds the local peephole cost; larger graphs stay unchanged.
 */
static bool nir_boolean_phi_value(const nyr_func_t *f, const int *defs,
                                  int value) {
  enum { MAX_BOOLEAN_VALUES = 64 };
  int values[MAX_BOOLEAN_VALUES] = {value};
  const nyr_inst_t *nodes[MAX_BOOLEAN_VALUES] = {0};
  bool grounded[MAX_BOOLEAN_VALUES] = {0};
  size_t count = 1;
  for (size_t i = 0; i < count; ++i) {
    const nyr_inst_t *in = nir_def_inst(f, defs, values[i]);
    if (!in)
      return false;
    nodes[i] = in;
    if ((in->op == NYIR_CONST_I64 && (in->imm == 0 || in->imm == 1)) ||
        nir_boolean_compare_root(f, defs, values[i], 0)) {
      grounded[i] = true;
      continue;
    }
    if (in->op != NYIR_COPY && in->op != NYIR_PHI)
      return false;
    size_t inputs = in->op == NYIR_COPY ? 1 : in->phi_incoming_len;
    if (!inputs)
      return false;
    for (size_t k = 0; k < inputs; ++k) {
      int input = in->op == NYIR_COPY ? in->a : in->phi_incoming[k].value;
      if (input < 0 || input >= f->next_value)
        return false;
      size_t n = 0;
      while (n < count && values[n] != input)
        ++n;
      if (n == count) {
        if (count == MAX_BOOLEAN_VALUES)
          return false;
        values[count++] = input;
      }
    }
  }
  bool changed;
  do {
    changed = false;
    for (size_t i = 0; i < count; ++i) {
      if (grounded[i])
        continue;
      const nyr_inst_t *in = nodes[i];
      size_t inputs = in->op == NYIR_COPY ? 1 : in->phi_incoming_len;
      for (size_t k = 0; k < inputs; ++k) {
        int input = in->op == NYIR_COPY ? in->a : in->phi_incoming[k].value;
        for (size_t n = 0; n < count; ++n) {
          if (values[n] == input && grounded[n]) {
            grounded[i] = true;
            changed = true;
            break;
          }
        }
        if (grounded[i])
          break;
      }
    }
  } while (changed);
  for (size_t i = 0; i < count; ++i)
    if (!grounded[i])
      return false;
  return true;
}

static bool nir_boolean_value(const nyr_func_t *f, const int *defs, int value,
                              unsigned depth) {
  if (!f || !defs || depth > 16)
    return false;
  if (nir_is_const_value(f, defs, value, 0) ||
      nir_is_const_value(f, defs, value, 1))
    return true;
  const nyr_inst_t *def = nir_def_inst(f, defs, value);
  if (def && def->op == NYIR_COPY)
    return nir_boolean_value(f, defs, def->a, depth + 1);
  if (def && def->op == NYIR_PHI)
    return nir_boolean_phi_value(f, defs, value);
  return nir_boolean_compare_root(f, defs, value, depth) != NULL;
}

static bool nir_simplify_boolean_compare(nyr_func_t *f, const int *defs,
                                         nyr_inst_t *in) {
  if (!f || !defs || !in || in->op != NYIR_CMP_I64 ||
      (in->cmp != NYIR_CMP_EQ && in->cmp != NYIR_CMP_NE))
    return false;
  int boolean = -1;
  int64_t constant = -1;
  const nyr_inst_t *a_def = nir_def_inst(f, defs, in->a);
  const nyr_inst_t *b_def = nir_def_inst(f, defs, in->b);
  if (b_def && b_def->op == NYIR_CONST_I64) {
    boolean = in->a;
    constant = b_def->imm;
  } else if (a_def && a_def->op == NYIR_CONST_I64) {
    boolean = in->b;
    constant = a_def->imm;
  }
  /*
   * AND with one produces an exact raw 0/1 even when its input is not a
   * boolean. In the positive polarity the comparison adds no information.
   */
  const nyr_inst_t *masked = nir_def_inst(f, defs, boolean);
  for (unsigned depth = 0; masked && masked->op == NYIR_COPY && depth < 16;
       ++depth)
    masked = nir_def_inst(f, defs, masked->a);
  /*
   * Unwrap Nytrix tagged-boolean encoding:
   *   t = add(mul(and(b, 1), C_nz), C_base)   (e.g. (b & 1) * 6 + 2)
   * Comparing `t != C_base` or `t == C_base + C_nz` tests the raw low bit.
   */
  if (masked && masked->op == NYIR_ADD_I64) {
    int mul_v = -1;
    int64_t c_base = 0;
    const nyr_inst_t *aa = nir_def_inst(f, defs, masked->a);
    const nyr_inst_t *ab = nir_def_inst(f, defs, masked->b);
    if (ab && ab->op == NYIR_CONST_I64) {
      mul_v = masked->a;
      c_base = ab->imm;
    } else if (aa && aa->op == NYIR_CONST_I64) {
      mul_v = masked->b;
      c_base = aa->imm;
    }
    const nyr_inst_t *mul_in = nir_def_inst(f, defs, mul_v);
    for (unsigned d = 0; mul_in && mul_in->op == NYIR_COPY && d < 16; ++d)
      mul_in = nir_def_inst(f, defs, mul_in->a);
    if (mul_in && mul_in->op == NYIR_MUL_I64) {
      int and_v = -1;
      int64_t c_nz = 0;
      const nyr_inst_t *ma = nir_def_inst(f, defs, mul_in->a);
      const nyr_inst_t *mb = nir_def_inst(f, defs, mul_in->b);
      if (mb && mb->op == NYIR_CONST_I64 && mb->imm != 0) {
        and_v = mul_in->a;
        c_nz = mb->imm;
      } else if (ma && ma->op == NYIR_CONST_I64 && ma->imm != 0) {
        and_v = mul_in->b;
        c_nz = ma->imm;
      }
      const nyr_inst_t *and_in = nir_def_inst(f, defs, and_v);
      for (unsigned d = 0; and_in && and_in->op == NYIR_COPY && d < 16; ++d)
        and_in = nir_def_inst(f, defs, and_in->a);
      int raw_bit = -1;
      if (and_in && and_in->op == NYIR_AND_I64) {
        if (nir_is_const_value(f, defs, and_in->b, 1))
          raw_bit = and_in->a;
        else if (nir_is_const_value(f, defs, and_in->a, 1))
          raw_bit = and_in->b;
      }
      if (raw_bit >= 0 &&
          ((in->cmp == NYIR_CMP_NE && constant == c_base) ||
           (in->cmp == NYIR_CMP_EQ &&
            (ny_i128)c_base + (ny_i128)c_nz == (ny_i128)constant))) {
        int repl = nir_boolean_value(f, defs, raw_bit, 0) ? raw_bit : and_v;
        nir_make_copy(in, repl);
        return true;
      }
    }
  }
  if (masked && masked->op == NYIR_AND_I64 &&
      (nir_is_const_value(f, defs, masked->a, 1) ||
       nir_is_const_value(f, defs, masked->b, 1)) &&
      ((constant == 1 && in->cmp == NYIR_CMP_EQ) ||
       (constant == 0 && in->cmp == NYIR_CMP_NE))) {
    nir_make_copy(in, boolean);
    return true;
  }
  if (boolean < 0 || !nir_boolean_value(f, defs, boolean, 0))
    return false;
  if (constant != 0 && constant != 1) {
    nir_make_const(in, in->cmp == NYIR_CMP_NE ? 1 : 0);
    return true;
  }
  /*
   * A zero test of an already canonical boolean is just the boolean itself.
   * Keep the inverse form explicit: in particular, inverting an unordered
   * floating comparison is not equivalent to swapping its ordered predicate.
   */
  if (constant == 0 && in->cmp == NYIR_CMP_NE &&
      nir_boolean_compare_root(f, defs, boolean, 0)) {
    nir_make_copy(in, boolean);
    return true;
  }
  /*
   * Keep inverse and nonzero-constant forms explicit: broader rewrites have
   * caused a wrong checksum in the optimized native PBKDF2 fixture.
   */
  return false;
}

static uint32_t *nir_count_value_uses(const nyr_func_t *f) {
  if (!f || f->next_value <= 0)
    return NULL;
  uint32_t *counts = calloc((size_t)f->next_value, sizeof(*counts));
  if (!counts)
    return NULL;
  int nv = f->next_value;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_NOP)
      continue;
    if (in->a >= 0 && in->a < nv)
      counts[in->a]++;
    if (in->b >= 0 && in->b < nv)
      counts[in->b]++;
    if (in->c >= 0 && in->c < nv)
      counts[in->c]++;
    if (in->d >= 0 && in->d < nv)
      counts[in->d]++;
    if (in->e >= 0 && in->e < nv)
      counts[in->e]++;
    if (in->f >= 0 && in->f < nv)
      counts[in->f]++;
    for (size_t n = 0; n < in->extra_args_len; ++n) {
      int v = in->extra_args[n];
      if (v >= 0 && v < nv)
        counts[v]++;
    }
    for (size_t n = 0; n < in->phi_incoming_len; ++n) {
      int v = in->phi_incoming[n].value;
      if (v >= 0 && v < nv)
        counts[v]++;
    }
  }
  return counts;
}

static bool nir_value_single_user(const nyr_func_t *f, int value,
                                  size_t *user) {
  size_t count = 0;
  if (!f || value < 0)
    return false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    const int operands[] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t n = 0; n < sizeof(operands) / sizeof(operands[0]); ++n) {
      if (operands[n] == value) {
        if (++count > 1)
          return false;
        if (user)
          *user = i;
      }
    }
    for (size_t n = 0; n < in->extra_args_len; ++n) {
      if (in->extra_args[n] == value) {
        if (++count > 1)
          return false;
        if (user)
          *user = i;
      }
    }
    for (size_t n = 0; n < in->phi_incoming_len; ++n) {
      if (in->phi_incoming[n].value == value) {
        if (++count > 1)
          return false;
        if (user)
          *user = i;
      }
    }
  }
  return count == 1;
}

static bool nir_factor_select_common_add(nyr_func_t *f, const int *defs,
                                         bool *changed) {
  if (!f || !defs || !changed)
    return false;
  *changed = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *select = &f->data[i];
    /*
     * If-conversion may leave the result class unknown even when both arms
     * are proven raw i64 additions. The arm checks below establish that the
     * rewritten SELECT result is raw; retain the guard against tagged values.
     */
    if (select->op != NYIR_SELECT_I64 ||
        (select->scalar_class != NYIR_SCALAR_I64_RAW &&
         select->scalar_class != NYIR_SCALAR_UNKNOWN))
      continue;
    int arms[2] = {select->b, select->c};
    const nyr_inst_t *add[2] = {NULL, NULL};
    for (unsigned n = 0; n < 2; ++n) {
      if (arms[n] < 0 || arms[n] >= f->next_value || defs[arms[n]] < 0)
        break;
      add[n] = nir_def_inst(f, defs, arms[n]);
      if (!add[n] || add[n]->op != NYIR_ADD_I64 ||
          add[n]->scalar_class != NYIR_SCALAR_I64_RAW) {
        add[n] = NULL;
        break;
      }
    }
    if (!add[0] || !add[1])
      continue;
    int common = -1, arm_value[2] = {-1, -1};
    const int lhs[2] = {add[0]->a, add[1]->a};
    const int rhs[2] = {add[0]->b, add[1]->b};
    if (lhs[0] == lhs[1]) {
      common = lhs[0];
      arm_value[0] = rhs[0];
      arm_value[1] = rhs[1];
    } else if (lhs[0] == rhs[1]) {
      common = lhs[0];
      arm_value[0] = rhs[0];
      arm_value[1] = lhs[1];
    } else if (rhs[0] == lhs[1]) {
      common = rhs[0];
      arm_value[0] = lhs[0];
      arm_value[1] = rhs[1];
    } else if (rhs[0] == rhs[1]) {
      common = rhs[0];
      arm_value[0] = lhs[0];
      arm_value[1] = lhs[1];
    }
    if (common < 0 || arm_value[0] < 0 || arm_value[1] < 0)
      continue;

    nyr_inst_t folded_select = *select;
    if (f->next_value < 0 || f->next_value > INT_MAX - 2)
      continue;
    if (!nir_ensure_inst_space(f, 2))
      return false;
    const nyr_debug_loc_t select_debug = folded_select.debug;
    const uint8_t semantic_ownership = folded_select.semantic_ownership;
    const bool semantic_mutable = folded_select.semantic_mutable;
    const int selected = f->next_value++;
    const int sum = f->next_value++;
    memmove(&f->data[i + 2], &f->data[i], (f->len - i) * sizeof(*f->data));
    f->len += 2;
    folded_select.dst = selected;
    folded_select.b = arm_value[0];
    folded_select.c = arm_value[1];
    folded_select.scalar_class = NYIR_SCALAR_I64_RAW;
    folded_select.semantic_ownership = NY_SEM_OWN_UNKNOWN;
    folded_select.semantic_mutable = false;
    nyr_clear_derived_facts(&folded_select);
    f->data[i] = folded_select;
    f->data[i + 1] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                  .dst = sum,
                                  .a = selected,
                                  .b = common,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .effects = NYIR_EFFECT_NONE,
                                  .scalar_class = NYIR_SCALAR_I64_RAW,
                                  .debug = select_debug};
    nyr_inst_t *copy = &f->data[i + 2];
    const nyr_debug_loc_t debug = copy->debug;
    const int dst = copy->dst;
    *copy = (nyr_inst_t){.op = NYIR_COPY,
                         .dst = dst,
                         .a = sum,
                         .b = -1,
                         .c = -1,
                         .d = -1,
                         .e = -1,
                         .f = -1,
                         .effects = NYIR_EFFECT_NONE,
                         .scalar_class = NYIR_SCALAR_I64_RAW,
                         .semantic_ownership = semantic_ownership,
                         .semantic_mutable = semantic_mutable,
                         .debug = debug};
    nyr_clear_derived_facts(copy);
    nyr_refresh_metadata(f);
    *changed = true;
    return true;
  }
  return true;
}

/*
 * `x % 2 != 0` is exactly `(x & 1) != 0` for every two's-complement i64,
 * including negative values.  Only rewrite a private modulo result whose
 * entire use chain is copies ending at this predicate; the modulo value
 * itself differs for negative odd inputs, so replacing it more broadly would
 * be incorrect.  Insert the mask constant in the modulo's own block to make
 * its dominance unconditional.
 */
static bool nir_simplify_mod_parity_compare(nyr_func_t *f, const int *defs,
                                            const nyr_inst_t *cmp,
                                            size_t cmp_idx) {
  if (!f || !defs || !cmp || cmp->op != NYIR_CMP_I64 || cmp->cmp != NYIR_CMP_NE)
    return false;
  int value = -1;
  if (nir_is_const_value(f, defs, cmp->a, 0))
    value = cmp->b;
  else if (nir_is_const_value(f, defs, cmp->b, 0))
    value = cmp->a;
  if (value < 0)
    return false;

  /*
   * Pre-verify the COPY chain actually terminates at `x % (+/-2)` before doing
   * any whole-function single-user scans. Virtually every `!= 0` comparison on
   * a COPY exits here in O(1).
   */
  {
    int probe = value;
    bool reaches_mod2 = false;
    for (unsigned depth = 0; depth < 16; ++depth) {
      const nyr_inst_t *def = nir_def_inst(f, defs, probe);
      if (!def)
        break;
      if (def->op == NYIR_COPY) {
        probe = def->a;
        continue;
      }
      if (def->op == NYIR_MOD_I64 && def->a >= 0 && def->b >= 0 &&
          (nir_is_const_value(f, defs, def->b, 2) ||
           nir_is_const_value(f, defs, def->b, -2)))
        reaches_mod2 = true;
      break;
    }
    if (!reaches_mod2)
      return false;
  }

  size_t mod_idx = SIZE_MAX;
  size_t expected_user = cmp_idx;
  for (unsigned depth = 0; depth < 16; ++depth) {
    const nyr_inst_t *def = nir_def_inst(f, defs, value);
    if (!def)
      return false;
    /*
     * Reject unrelated definitions before the whole-function use scan.
     */
    if (def->op != NYIR_COPY &&
        (def->op != NYIR_MOD_I64 || def->a < 0 || def->b < 0 ||
         !(nir_is_const_value(f, defs, def->b, 2) ||
           nir_is_const_value(f, defs, def->b, -2))))
      return false;
    size_t user_idx = SIZE_MAX;
    if (!nir_value_single_user(f, value, &user_idx) ||
        user_idx != expected_user)
      return false;
    if (def->op == NYIR_COPY) {
      if (f->data[user_idx].op == NYIR_PHI)
        return false;
      expected_user = (size_t)(def - f->data);
      value = def->a;
      continue;
    }
    mod_idx = (size_t)(def - f->data);
    break;
  }
  if (mod_idx == SIZE_MAX || mod_idx >= cmp_idx)
    return false;

  int dividend = f->data[mod_idx].a;
  int mask = f->next_value++;
  if (!nir_ensure_inst_space(f, 1)) {
    --f->next_value;
    return false;
  }
  memmove(&f->data[mod_idx + 1], &f->data[mod_idx],
          (f->len - mod_idx) * sizeof(*f->data));
  ++f->len;
  f->data[mod_idx] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                  .dst = mask,
                                  .a = -1,
                                  .b = -1,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .imm = 1};
  nyr_inst_t *mod = &f->data[mod_idx + 1];
  mod->op = NYIR_AND_I64;
  mod->a = dividend;
  mod->b = mask;
  mod->effects = NYIR_EFFECT_NONE;
  nyr_clear_derived_facts(mod);
  return true;
}

static bool nir_is_ror32_count(const nyr_func_t *f, const int *defs,
                               const bool *known, const int64_t *value,
                               int count) {
  if (count < 0 || count >= f->next_value)
    return false;
  if (known[count])
    return value[count] >= 0 && value[count] < 32;
  const nyr_inst_t *def = nir_def_inst(f, defs, count);
  return def && def->op == NYIR_AND_I64 &&
         (nir_is_const_value(f, defs, def->a, 31) ||
          nir_is_const_value(f, defs, def->b, 31));
}

static bool nir_peephole_parallel_task(size_t i, void *opaque) {
  nir_peephole_parallel_ctx_t *ctx = (nir_peephole_parallel_ctx_t *)opaque;
  nyr_inst_t *in = &ctx->f->data[i];
  if (in->dst < 0 || in->a < 0 || in->b < 0)
    return true;
  nyr_inst_t pbefore = *in;
  /*
   * Word-mode awareness: integer identity folds (ADD 0, AND -1, MUL 1,
   * etc.) must only fire on i64 constants (kind==1).  A float bit pattern
   * that happens to equal 0/-1/1.0-bits must not fold an integer op, and
   * an integer 0 must not fold a float op.  kind==2 is f64 bits, 3 is f32.
   */
  unsigned char akind = ctx->kind ? ctx->kind[in->a] : 0;
  unsigned char bkind = ctx->kind ? ctx->kind[in->b] : 0;
  bool ak = ctx->known[in->a] && (!ctx->kind || akind == 1);
  bool bk = ctx->known[in->b] && (!ctx->kind || bkind == 1);
  bool akf64 = ctx->known[in->a] && ctx->kind && akind == 2;
  bool bkf64 = ctx->known[in->b] && ctx->kind && bkind == 2;
  bool akf32 = ctx->known[in->a] && ctx->kind && akind == 3;
  bool bkf32 = ctx->known[in->b] && ctx->kind && bkind == 3;
  /*
   * When kind tracking is absent (legacy), fall back to untyped known.
   */
  if (!ctx->kind) {
    akf64 = ak;
    bkf64 = bk;
    akf32 = ak;
    bkf32 = bk;
  }
  int64_t av = ak ? ctx->value[in->a] : 0;
  int64_t bv = bk ? ctx->value[in->b] : 0;
  int64_t avf64 = akf64 ? ctx->value[in->a] : 0;
  int64_t bvf64 = bkf64 ? ctx->value[in->b] : 0;
  int64_t avf32 = akf32 ? ctx->value[in->a] : 0;
  int64_t bvf32 = bkf32 ? ctx->value[in->b] : 0;
  switch (in->op) {
  case NYIR_ADD_I64:
    if (bk && bv == 0)
      nir_make_copy(in, in->a);
    else if (ak && av == 0)
      nir_make_copy(in, in->b);
    break;
  case NYIR_SUB_I64:
    if (in->a == in->b)
      nir_make_const(in, 0);
    else if (bk && bv == 0)
      nir_make_copy(in, in->a);
    break;
  case NYIR_MUL_I64:
    if ((bk && bv == 0) || (ak && av == 0))
      nir_make_const(in, 0);
    else if (bk && bv == 1)
      nir_make_copy(in, in->a);
    else if (ak && av == 1)
      nir_make_copy(in, in->b);
    break;
  case NYIR_DIV_I64: {
    if (bk && bv == 1) {
      nir_make_copy(in, in->a);
    } else if (ak && av == 0 && bk && bv != 0) {
      nir_make_const(in, 0);
    } else if (in->a == in->b) {
      /*
       * This worker rewrites f->data in parallel with its peers. Range
       * queries rebuild CFG/definition data from that same mutable array,
       * so defer nonconstant proofs to the serial pass below.
       */
      if (ak && av != 0)
        nir_make_const(in, 1);
    }
    break;
  }
  case NYIR_MOD_I64: {
    if (bk && bv == 1) {
      nir_make_const(in, 0);
    } else if (bk && bv == -1) {
      bool safe = ak && av != INT64_MIN;
      if (safe)
        nir_make_const(in, 0);
    } else if (ak && av == 0 && bk && bv != 0) {
      nir_make_const(in, 0);
    } else if (in->a == in->b) {
      if (ak && av != 0)
        nir_make_const(in, 0);
    }
    break;
  }
  case NYIR_AND_I64:
    if (in->a == in->b)
      nir_make_copy(in, in->a);
    else if ((bk && bv == 0) || (ak && av == 0))
      nir_make_const(in, 0);
    else if (bk && bv == -1)
      nir_make_copy(in, in->a);
    else if (ak && av == -1)
      nir_make_copy(in, in->b);
    break;
  case NYIR_OR_I64:
    if (in->a == in->b)
      nir_make_copy(in, in->a);
    else if ((bk && bv == -1) || (ak && av == -1))
      nir_make_const(in, -1);
    else if (bk && bv == 0)
      nir_make_copy(in, in->a);
    else if (ak && av == 0)
      nir_make_copy(in, in->b);
    break;
  case NYIR_XOR_I64:
    if (in->a == in->b)
      nir_make_const(in, 0);
    else if (bk && bv == 0)
      nir_make_copy(in, in->a);
    else if (ak && av == 0)
      nir_make_copy(in, in->b);
    break;
  case NYIR_SHL_I64:
  case NYIR_SAR_I64:
    if (bk && bv == 0)
      nir_make_copy(in, in->a);
    else if (ak && av == 0)
      nir_make_const(in, 0);
    break;
  case NYIR_ADD_F64:
  case NYIR_SUB_F64:
    /*
     * x - (+0.0) == x exactly, including x = -0.0/NaN/Inf. Adding
     * (+0.0) preserves x only when signed zeros agree (-0.0 + +0.0 is
     * +0.0), so the add forms are fast-math only.
     */
    if (in->op == NYIR_SUB_F64) {
      if (bkf64 && bvf64 == INT64_C(0))
        nir_make_copy(in, in->a);
    } else if ((bkf64 && bvf64 == INT64_C(0)) ||
               (akf64 && avf64 == INT64_C(0))) {
      if (nyr_fast_math())
        nir_make_copy(in, bkf64 ? in->a : in->b);
    }
    break;
  case NYIR_MUL_F64:
    /*
     * x * (+0.0) is +0.0 only for finite nonzero x; NaN/Inf/-signs differ.
     */
    if (((bkf64 && bvf64 == INT64_C(0)) || (akf64 && avf64 == INT64_C(0))) &&
        nyr_fast_math())
      nir_make_f64_const(in, INT64_C(0));
    else if (bkf64 && bvf64 == INT64_C(4607182418800017408))
      nir_make_copy(in, in->a);
    else if (akf64 && avf64 == INT64_C(4607182418800017408))
      nir_make_copy(in, in->b);
    break;
  case NYIR_DIV_F64:
    if (bkf64 && bvf64 == INT64_C(4607182418800017408))
      nir_make_copy(in, in->a);
    break;
  case NYIR_ADD_F32:
  case NYIR_SUB_F32:
    /*
     * See the f64 note: sub is exact, add is fast-math only.
     */
    if (in->op == NYIR_SUB_F32) {
      if (bkf32 && bvf32 == 0)
        nir_make_copy(in, in->a);
    } else if ((bkf32 && bvf32 == 0) || (akf32 && avf32 == 0)) {
      if (nyr_fast_math())
        nir_make_copy(in, bkf32 ? in->a : in->b);
    }
    break;
  case NYIR_MUL_F32:
    if (((bkf32 && bvf32 == 0) || (akf32 && avf32 == 0)) && nyr_fast_math())
      nir_make_f32_const(in, 0);
    else if (bkf32 && bvf32 == INT64_C(1065353216))
      nir_make_copy(in, in->a);
    else if (akf32 && avf32 == INT64_C(1065353216))
      nir_make_copy(in, in->b);
    break;
  case NYIR_DIV_F32:
    if (bkf32 && bvf32 == INT64_C(1065353216))
      nir_make_copy(in, in->a);
    break;
  default:
    break;
  }
  if (ctx->changed && memcmp(&pbefore, in, sizeof(pbefore)) != 0)
    atomic_store_explicit(ctx->changed, true, memory_order_relaxed);
  return true;
}

/*
 * Rewrite inst *i into `op x, imm`.  The combined constant is inserted
 * immediately before the binop, and *i is left on that binop so the
 * caller's loop increment does not fold it again (known[] was not grown).
 * The opcode is part of the rewrite: (x + c1) - c2 must become an add.
 * Leaving NYIR_SUB_I64 in place computes x - (c1 - c2), which turned
 * sor's `i * N + N - 1` into `i * N - 99`.
 */
static bool nir_peep_reassoc_const(nyr_func_t *f, size_t *i, int x, int64_t imm,
                                   nyr_op_t op) {
  if (!f || !i || *i >= f->len || x < 0)
    return false;
  nyr_inst_t saved = f->data[*i];
  if (saved.dst < 0)
    return false;
  int cst = f->next_value++;
  if (!nir_ensure_inst_space(f, 1)) {
    --f->next_value;
    return false;
  }
  memmove(&f->data[*i + 1], &f->data[*i], (f->len - *i) * sizeof(nyr_inst_t));
  ++f->len;
  f->data[*i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                             .dst = cst,
                             .a = -1,
                             .b = -1,
                             .c = -1,
                             .d = -1,
                             .e = -1,
                             .f = -1,
                             .imm = imm,
                             .scalar_class = NYIR_SCALAR_I64_RAW};
  f->data[*i + 1] = saved;
  f->data[*i + 1].op = op;
  f->data[*i + 1].a = x;
  f->data[*i + 1].b = cst;
  f->data[*i + 1].effects = NYIR_EFFECT_NONE;
  nyr_clear_derived_facts(&f->data[*i + 1]);
  ++*i;
  return true;
}

/*
 * Uses of v as an operand anywhere in f (operands, call args, phi inputs).
 */
static size_t nir_value_use_count(const nyr_func_t *f, int v) {
  size_t n = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    n += (in->a == v) + (in->b == v) + (in->c == v) + (in->d == v) +
         (in->e == v) + (in->f == v);
    for (size_t k = 0; k < in->extra_args_len; ++k)
      n += in->extra_args[k] == v;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      n += in->phi_incoming[k].value == v;
  }
  return n;
}

static bool peep_mul_cmp_select_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_MUL_CMP_SELECT");
    disabled = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
  }
  return disabled != 0;
}

static const nyr_inst_t *nir_unwrap_copy_def(const nyr_func_t *f,
                                             const int *defs, int v) {
  for (unsigned depth = 0; depth < 8; ++depth) {
    if (!f || !defs || v < 0 || v >= f->next_value || defs[v] < 0)
      return NULL;
    const nyr_inst_t *d = &f->data[defs[v]];
    if (d->op != NYIR_COPY)
      return d;
    v = d->a;
  }
  return NULL;
}

static int nir_extract_raw_cmp_bool(const nyr_func_t *f, const int *defs,
                                    int v) {
  const nyr_inst_t *d = nir_unwrap_copy_def(f, defs, v);
  if (!d)
    return -1;
  if (d->op == NYIR_CMP_I64 && d->scalar_class == NYIR_SCALAR_I64_RAW)
    return d->dst;
  if (d->op == NYIR_AND_I64) {
    for (int side = 0; side < 2; ++side) {
      int lhs = side ? d->a : d->b;
      int rhs = side ? d->b : d->a;
      const nyr_inst_t *kc = nir_unwrap_copy_def(f, defs, lhs);
      if (!kc || kc->op != NYIR_CONST_I64 || kc->imm != 1)
        continue;
      const nyr_inst_t *cmp = nir_unwrap_copy_def(f, defs, rhs);
      if (cmp && cmp->op == NYIR_CMP_I64 &&
          cmp->scalar_class == NYIR_SCALAR_I64_RAW)
        return cmp->dst;
    }
  }
  return -1;
}

typedef struct {
  size_t pc;
  int cmp_v;
  int val;
} peep_mul_cmp_match_t;

/*
 * Canonicalize `mul(cmp, x)` and `mul(cmp & 1, x)` to `select(cmp, x, 0)` so
 * vectorization recognizes conditional masking without scalarizing `and.i64`.
 */
static bool nir_fold_mul_cmp_select(nyr_func_t *f, bool *any_change) {
  bool any_mul = false;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_MUL_I64) {
      any_mul = true;
      break;
    }
  }
  if (!any_mul)
    return true;

  int *defs = nyr_build_defs(f);
  peep_mul_cmp_match_t *matches =
      (peep_mul_cmp_match_t *)malloc(f->len * sizeof(*matches));
  if (!defs || !matches) {
    free(defs);
    free(matches);
    return false;
  }

  size_t mcount = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_MUL_I64 || in->dst < 0 || in->a < 0 || in->b < 0 ||
        in->scalar_class != NYIR_SCALAR_I64_RAW)
      continue;
    int cmp_v = nir_extract_raw_cmp_bool(f, defs, in->a);
    int val = in->b;
    if (cmp_v < 0) {
      cmp_v = nir_extract_raw_cmp_bool(f, defs, in->b);
      val = in->a;
    }
    if (cmp_v >= 0)
      matches[mcount++] = (peep_mul_cmp_match_t){i, cmp_v, val};
  }
  free(defs);

  if (mcount == 0) {
    free(matches);
    return true;
  }

  /*
   * Discovery is read-only. Most multiply instructions are not masks, so
   * do not duplicate an entire function until a match actually exists.
   */
  nyr_func_t cand = {0};
  if (!nyr_ir_func_clone(f, &cand)) {
    free(matches);
    return false;
  }
  if (!nir_ensure_inst_space(&cand, mcount)) {
    free(matches);
    nyr_ir_func_free(&cand);
    return false;
  }

  /*
   * Merge matches into the expanded array in one backwards traversal.
   * Assign new ids in the original reverse-match order.
   */
  size_t m = mcount, out = cand.len + mcount;
  for (size_t pc = cand.len; pc-- > 0;) {
    if (!m || matches[m - 1].pc != pc) {
      --out;
      if (out != pc) cand.data[out] = cand.data[pc];
      continue;
    }
    const peep_mul_cmp_match_t mt = matches[--m];
    nyr_inst_t orig = cand.data[pc];
    int zero = cand.next_value++;
    nyr_inst_t zero_in = {.op = NYIR_CONST_I64,
                          .dst = zero,
                          .a = -1,
                          .b = -1,
                          .c = -1,
                          .d = -1,
                          .e = -1,
                          .f = -1,
                          .imm = 0,
                          .scalar_class = NYIR_SCALAR_I64_RAW,
                          .debug = orig.debug};
    zero_in.effects = nyr_inst_effects(&zero_in);
    nyr_inst_t sel = {.op = NYIR_SELECT_I64,
                      .dst = orig.dst,
                      .a = mt.cmp_v,
                      .b = mt.val,
                      .c = zero,
                      .d = -1,
                      .e = -1,
                      .f = -1,
                      .scalar_class = NYIR_SCALAR_I64_RAW,
                      .debug = orig.debug};
    nyr_clear_derived_facts(&sel);
    sel.effects = nyr_inst_effects(&sel);
    cand.data[--out] = sel;
    cand.data[--out] = zero_in;
  }
  cand.len += mcount;
  free(matches);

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

/*
 * `(x & M) | K` with `(M & K) == 0` sets bits that x provably cannot hold, so
 * the OR is an addition. Address selection folds additive constants into a
 * displacement but keeps a second value live for an OR, so the additive form
 * is what lets `table[(i & 0xfffff) | 0x100000]` become base + i*8 + disp with
 * no extra index register.
 */
static void nir_disjoint_or_to_add(nyr_func_t *f, const int *defs,
                                   bool *any_change) {
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_OR_I64 || in->dst < 0 || in->a < 0 || in->b < 0 ||
        in->c >= 0 || in->flags != 0)
      continue;
    const nyr_inst_t *ad = nir_def_inst(f, defs, in->a);
    const nyr_inst_t *bd = nir_def_inst(f, defs, in->b);
    int x = -1, k_value = -1;
    if (bd && bd->op == NYIR_CONST_I64) {
      x = in->a;
      k_value = in->b;
    } else if (ad && ad->op == NYIR_CONST_I64) {
      x = in->b;
      k_value = in->a;
    }
    if (x < 0 || k_value < 0)
      continue;
    const nyr_inst_t *mask_def = nir_def_inst(f, defs, x);
    if (!mask_def || mask_def->op != NYIR_AND_I64 || mask_def->dst != x ||
        mask_def->a < 0 || mask_def->b < 0)
      continue;
    const nyr_inst_t *ma = nir_def_inst(f, defs, mask_def->a);
    const nyr_inst_t *mb = nir_def_inst(f, defs, mask_def->b);
    int64_t mask = 0;
    if (ma && ma->op == NYIR_CONST_I64)
      mask = ma->imm;
    else if (mb && mb->op == NYIR_CONST_I64)
      mask = mb->imm;
    else
      continue;
    if ((mask & (int64_t)f->data[(size_t)defs[k_value]].imm) != 0)
      continue;
    in->op = NYIR_ADD_I64;
    in->a = x;
    in->b = k_value;
    if (any_change)
      *any_change = true;
  }
}

/*
 * `x % d == k` for 0 < k < d becomes a divisibility test on `x - k`, which
 * matches truncated `%` only for non-negative `x`: for `x < 0` the truncated
 * remainder is negative and can never equal `k`. The value analysis proves the
 * lower bound when the loop bound is a constant, but loses it behind a
 * parameter bound, so recover it from the induction variable itself:
 *
 *   iv = phi(pre: C, latch: iv + 1) with constant C >= 0, and the loop
 *   header that owns the PHI rejects the body when `iv < t`.
 *
 * Entering the body from that header proves `iv <= INT64_MAX - 1`, so the unit
 * step cannot wrap, and induction from the non-negative start keeps every
 * value of `iv` non-negative everywhere the body can reach. Nothing else may
 * define `iv`: its only incoming values are the constants and the step above.
 *
 * The header's true successor must dominate the use, so every path to the
 * remainder test executes the guard first.
 */
static bool peep_mod_x_nonneg_iv(const nyr_func_t *f, const int *defs,
                                 int defs_count, int x, size_t use_at) {
  if (!f || !defs || x < 0 || x >= defs_count || defs[x] < 0 ||
      (size_t)defs[x] >= f->len)
    return false;
  size_t phi_at = (size_t)defs[x];
  const nyr_inst_t *phi = &f->data[phi_at];
  if (phi->op != NYIR_PHI || phi->phi_incoming_len != 2)
    return false;
  bool have_init = false;
  int next = -1;
  for (size_t k = 0; k < 2; ++k) {
    int v = phi->phi_incoming[k].value;
    if (v < 0 || v >= defs_count || defs[v] < 0 || (size_t)defs[v] >= f->len)
      return false;
    const nyr_inst_t *d = &f->data[defs[v]];
    if (d->op == NYIR_CONST_I64) {
      if (have_init || d->imm < 0)
        return false;
      have_init = true;
      continue;
    }
    if (next >= 0)
      return false;
    next = v;
  }
  if (!have_init || next < 0)
    return false;
  const nyr_inst_t *inc = &f->data[defs[next]];
  if (inc->op != NYIR_ADD_I64 || inc->a == inc->b || inc->extra_args_len)
    return false;
  int step = inc->a == x ? inc->b : inc->b == x ? inc->a : -1;
  if (step < 0 || step >= defs_count || defs[step] < 0 ||
      (size_t)defs[step] >= f->len)
    return false;
  const nyr_inst_t *one = &f->data[defs[step]];
  if (one->op != NYIR_CONST_I64 || one->imm != 1)
    return false;

  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg))
    return false;
  bool ok = false;
  if (use_at < f->len) {
    size_t header = cfg.inst_block[phi_at];
    size_t use_block = cfg.inst_block[use_at];
    size_t end = header < cfg.block_count
                     ? nyr_block_last_non_nop(f, &cfg, header)
                     : 0;
    if (header < cfg.block_count && use_block < cfg.block_count &&
        cfg.reachable[header] && cfg.reachable[use_block] &&
        end > cfg.block_start[header] && end <= f->len) {
      const nyr_inst_t *br = &f->data[end - 1];
      if (br->op == NYIR_BR_IF && br->a >= 0 && br->a < defs_count &&
          defs[br->a] >= 0 && (size_t)defs[br->a] < f->len) {
        const nyr_inst_t *guard = &f->data[defs[br->a]];
        size_t body = SIZE_MAX;
        if (guard->op == NYIR_CMP_I64 && guard->cmp == NYIR_CMP_LT &&
            guard->a == x &&
            nyr_cfg_block_for_label(&cfg, br->imm, &body) &&
            body < cfg.block_count &&
            nyr_cfg_dominates(&cfg, body, use_block))
          ok = true;
      }
    }
  }
  nyr_cfg_free(&cfg);
  return ok;
}

static bool peep_float_roundtrip_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_FLOAT_ROUNDTRIP_FOLD");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  return disabled != 0;
}

static int peep_strip_copies(const nyr_func_t *f, const int *defs, int v) {
  for (int depth = 0; depth < 16 && v >= 0 && v < f->next_value; ++depth) {
    const nyr_inst_t *d = nir_def_inst(f, defs, v);
    if (!d || d->op != NYIR_COPY || d->a < 0)
      break;
    v = d->a;
  }
  return v;
}

static bool peep_is_call(const nyr_inst_t *in, const char *sym) {
  return in && in->op == NYIR_CALL && in->symbol &&
         strcmp(in->symbol, sym) == 0 && in->extra_args_len == 0;
}

/*
 * Eliminate redundant f64 -> rt_f64_bits -> rt_flt_box_val ->
 * rt_any_to_f64 / rt_flt_unbox_double roundtrips (2,951 sites in Museum,
 * ~75% of all rt_flt_intern CPU on the audio thread).  Also removes the
 * unused rt_flt_box_val / rt_f64_bits calls once their last use drops.
 */
static bool nir_fold_float_roundtrips(nyr_func_t *f, bool *any_change) {
  if (!f || !f->data || f->len == 0 || f->next_value <= 0)
    return true;
  bool any = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (peep_is_call(in, "rt_any_to_f64") ||
        peep_is_call(in, "rt_flt_unbox_double")) {
      any = true;
      break;
    }
  }
  if (!any)
    return true;
  int *defs = nyr_build_defs(f);
  if (!defs)
    return false;
  int nv = f->next_value;
  int *uses = calloc((size_t)nv, sizeof(*uses));
  if (!uses) {
    free(defs);
    return false;
  }
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_NOP)
      continue;
    int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (int k = 0; k < 6; ++k)
      if (ops[k] >= 0 && ops[k] < nv)
        uses[ops[k]]++;
    for (size_t k = 0; k < in->extra_args_len; ++k)
      if (in->extra_args[k] >= 0 && in->extra_args[k] < nv)
        uses[in->extra_args[k]]++;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].value >= 0 && in->phi_incoming[k].value < nv)
        uses[in->phi_incoming[k].value]++;
  }
  bool changed = false;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (!peep_is_call(in, "rt_any_to_f64") &&
        !peep_is_call(in, "rt_flt_unbox_double"))
      continue;
    if (in->a < 0 || in->a >= nv)
      continue;
    int box_v = peep_strip_copies(f, defs, in->a);
    const nyr_inst_t *box_def = nir_def_inst(f, defs, box_v);
    if (!peep_is_call(box_def, "rt_flt_box_val") || box_def->a < 0 ||
        box_def->a >= nv)
      continue;
    int bits_v = peep_strip_copies(f, defs, box_def->a);
    const nyr_inst_t *bits_def = nir_def_inst(f, defs, bits_v);
    if (!peep_is_call(bits_def, "rt_f64_bits") || bits_def->a < 0 ||
        bits_def->a >= nv)
      continue;
    int src_f64 = bits_def->a;
    int old_arg = in->a;
    int dst = in->dst;
    nyr_debug_loc_t debug = in->debug;
    uint8_t own = in->semantic_ownership;
    bool mut_flag = in->semantic_mutable;
    /*
     * Release old operand use count before rewriting.
     */
    if (old_arg >= 0 && old_arg < nv)
      uses[old_arg]--;
    uses[src_f64]++;
    nir_make_const(in, 0);
    in->op = NYIR_COPY;
    in->dst = dst;
    in->a = src_f64;
    in->imm = 0;
    in->scalar_class = NYIR_SCALAR_F64;
    in->semantic_ownership = own;
    in->semantic_mutable = mut_flag;
    in->debug = debug;
    in->range = (nyr_range_t){0};
    in->effects = nyr_inst_effects(in);
    changed = true;
  }
  /*
   * Drop now-dead copy -> rt_flt_box_val -> rt_f64_bits chains bottom-up.
   */
  while (changed) {
    changed = false;
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_NOP || in->dst < 0 || in->dst >= nv ||
          uses[in->dst] != 0)
        continue;
      if (in->op == NYIR_COPY || peep_is_call(in, "rt_flt_box_val") ||
          peep_is_call(in, "rt_f64_bits")) {
        if (in->a >= 0 && in->a < nv)
          uses[in->a]--;
        nir_make_const(in, 0);
        nyr_inst_discard(in);
        changed = true;
        if (any_change)
          *any_change = true;
      }
    }
  }
  free(uses);
  free(defs);
  return true;
}

static bool peep_env_truthy_cached(_Atomic int *slot, const char *name) {
  int v = atomic_load_explicit(slot, memory_order_relaxed);
  if (v < 0) {
    const char *env = getenv(name);
    v = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
    atomic_store_explicit(slot, v, memory_order_relaxed);
  }
  return v != 0;
}

static bool peep_env_present_cached(_Atomic int *slot, const char *name) {
  int v = atomic_load_explicit(slot, memory_order_relaxed);
  if (v < 0) {
    v = getenv(name) != NULL ? 1 : 0;
    atomic_store_explicit(slot, v, memory_order_relaxed);
  }
  return v != 0;
}

static _Atomic int s_peep_skip_int = -1;
static _Atomic int s_peep_no_vec_mask = -1;
static _Atomic int s_peep_no_mod_odd_zero = -1;
static _Atomic int s_peep_no_print_i64 = -1;

static nyr_value_fact_t *peep_ensure_facts(const nyr_func_t *f, size_t nv,
                                           nyr_value_fact_t *stk_facts,
                                           nyr_value_fact_t **facts_ptr,
                                           bool *facts_heap,
                                           int *facts_state) {
  if (*facts_state == 1)
    return *facts_ptr;
  if (*facts_state < 0)
    return NULL;
  nyr_value_fact_t *buf =
      nv <= 256 ? stk_facts : (nyr_value_fact_t *)calloc(nv, sizeof(*buf));
  if (!buf) {
    *facts_state = -1;
    return NULL;
  }
  if (nv <= 256)
    memset(buf, 0, nv * sizeof(*buf));
  if (!nyr_analyze_values(f, buf, nv, NULL, 0)) {
    if (nv > 256)
      free(buf);
    *facts_state = -1;
    return NULL;
  }
  *facts_ptr = buf;
  *facts_heap = (nv > 256);
  *facts_state = 1;
  return buf;
}

static bool nyr_peephole_impl(nyr_func_t *f, bool *any_change) {
  if (any_change)
    *any_change = false;
  if (!f || f->next_value <= 0)
    return true;
  bool mutated = false;
  if (!peep_float_roundtrip_disabled() &&
      !nir_fold_float_roundtrips(f, &mutated))
    return false;
  if (!peep_mul_cmp_select_disabled() &&
      !nir_fold_mul_cmp_select(f, &mutated))
    return false;
  const size_t peep_nv = (size_t)f->next_value;
  bool stk_known[256];
  int64_t stk_value[256];
  unsigned char stk_kind[256];
  nyr_value_fact_t stk_facts[256];
  bool heap_scratch = peep_nv > 256;
  bool *known = heap_scratch ? (bool *)calloc(peep_nv, sizeof(bool)) : stk_known;
  int64_t *value = heap_scratch ? (int64_t *)calloc(peep_nv, sizeof(int64_t)) : stk_value;
  unsigned char *kind = heap_scratch ? (unsigned char *)calloc(peep_nv, 1) : stk_kind;
  nyr_value_fact_t *facts = NULL;
  bool facts_heap = false;
  int facts_state = 0; /* 0 uncomputed, 1 ready, -1 failed */
  if (!known || !value || !kind) {
    if (heap_scratch) {
      free(known);
      free(value);
      free(kind);
    }
    return false;
  }
  if (!heap_scratch) {
    memset(known, 0, peep_nv * sizeof(bool));
    memset(value, 0, peep_nv * sizeof(int64_t));
    memset(kind, 0, peep_nv);
  }
  if (!nir_collect_consts_kind(f, known, value, kind)) {
    fprintf(stderr, "DBG PEEPHOLE fail: collect/analyze\n");
    if (heap_scratch) {
      free(known);
      free(value);
      free(kind);
    }
    return false;
  }
  _Atomic bool par_changed = false;
  nir_peephole_parallel_ctx_t parallel_ctx = {f, known, value, kind,
                                              any_change ? &par_changed : NULL};
  if (!ny_parallel_for(f->len, f->len, nir_peephole_parallel_task,
                       &parallel_ctx)) {
    fprintf(stderr, "DBG PEEPHOLE fail: parallel_for\n");
    if (heap_scratch) {
      free(known);
      free(value);
      free(kind);
    }
    return false;
  }
  if (any_change && atomic_load_explicit(&par_changed, memory_order_relaxed))
    mutated = true;
  const size_t defs_count = (size_t)f->next_value, defs_len = f->len;
  int *defs = nyr_build_defs(f);
  if (defs)
    nir_disjoint_or_to_add(f, defs, &mutated);
  nir_range_query_cache_t range_cache = {.manual_invalidation = true};
  bool skip_integer_ops = peep_env_truthy_cached(
      &s_peep_skip_int, "NYTRIX_PEEPHOLE_SKIP_SERIAL_INTEGER");
  const size_t loop_start_len = f->len;
  const int loop_start_nv = f->next_value;
  /*
   * This loop preserves branch/label topology and existing destinations.
   * Inserting rewrites change length/value count and invalidate the cache.
   */
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->dst < 0 || in->a < 0 || in->b < 0)
      continue;
    nyr_inst_t before = *in;
    bool ak = known[in->a] && kind[in->a] == 1;
    bool bk = known[in->b] && kind[in->b] == 1;
    bool akf64 = known[in->a] && kind[in->a] == 2;
    bool bkf64 = known[in->b] && kind[in->b] == 2;
    bool akf32 = known[in->a] && kind[in->a] == 3;
    bool bkf32 = known[in->b] && kind[in->b] == 3;
    int64_t av = ak ? value[in->a] : 0;
    int64_t bv = bk ? value[in->b] : 0;
    int64_t avf64 = akf64 ? value[in->a] : 0;
    int64_t bvf64 = bkf64 ? value[in->b] : 0;
    int64_t avf32 = akf32 ? value[in->a] : 0;
    int64_t bvf32 = bkf32 ? value[in->b] : 0;
    if (skip_integer_ops && in->op >= NYIR_ADD_I64 && in->op <= NYIR_CMP_I64)
      continue;
    switch (in->op) {
    case NYIR_ADD_I64:
      if (bk && bv == 0)
        nir_make_copy(in, in->a);
      else if (ak && av == 0)
        nir_make_copy(in, in->b);
      else if (defs && in->a >= 0 && in->a < f->next_value && in->b >= 0 &&
               in->b < f->next_value) {
        const nyr_inst_t *da = nir_def_inst(f, defs, in->a);
        const nyr_inst_t *db = nir_def_inst(f, defs, in->b);
        /*
         * NEW: (x + c1) + c2 -> x + (c1 + c2)
         */
        if (da && da->op == NYIR_ADD_I64 && bk && kind[in->b] == 1) {
          int c1_idx = -1, x_idx = -1;
          if (known[da->a] && kind[da->a] == 1) {
            c1_idx = da->a;
            x_idx = da->b;
          } else if (known[da->b] && kind[da->b] == 1) {
            c1_idx = da->b;
            x_idx = da->a;
          }
          if (c1_idx >= 0 && x_idx >= 0) {
            int64_t sum = (int64_t)((uint64_t)value[c1_idx] + (uint64_t)bv);
            if (!nir_peep_reassoc_const(f, &i, x_idx, sum, NYIR_ADD_I64)) {
              fprintf(stderr, "DBG PE fail:763 op=%d inst=%zu\n", in->op, i);
              goto peep_oom;
            }
            continue;
          }
        }
        /*
         * NEW: (x - c1) + c2 -> x + (c2 - c1)
         */
        if (da && da->op == NYIR_SUB_I64 && known[da->b] && kind[da->b] == 1 &&
            bk && kind[in->b] == 1) {
          int x_idx = da->a;
          int64_t diff = (int64_t)((uint64_t)bv - (uint64_t)value[da->b]);
          if (!nir_peep_reassoc_const(f, &i, x_idx, diff, NYIR_ADD_I64)) {
            fprintf(stderr, "DBG PE fail:782 op=%d inst=%zu\n", in->op, i);
            goto peep_oom;
          }
          continue;
        }
        if (da && da->op == NYIR_SUB_I64 && da->b == in->b) {
          nir_make_copy(in, da->a);
          break;
        }
        if (db && db->op == NYIR_SUB_I64 && db->b == in->a) {
          nir_make_copy(in, db->a);
          break;
        }
        /*
         * (a - b) + (b << k) -> a + (b * ((1 << k) - 1)) for 1 <= k <= 30.
         * Exact mod 2^64 and avoids interval-analysis cancellation loss.
         */
        for (int side = 0; side < 2; ++side) {
          const nyr_inst_t *sub_i = side ? db : da;
          const nyr_inst_t *shl_i = side ? da : db;
          if (!sub_i || !shl_i || sub_i->op != NYIR_SUB_I64 ||
              shl_i->op != NYIR_SHL_I64 || sub_i->b != shl_i->a)
            continue;
          if (shl_i->b < 0 || shl_i->b >= f->next_value ||
              !known[shl_i->b] || kind[shl_i->b] != 1)
            continue;
          int64_t sh = value[shl_i->b];
          if (sh < 1 || sh > 30)
            continue;
          if (sub_i->a < 0 || sub_i->b < 0 ||
              sub_i->a >= f->next_value || sub_i->b >= f->next_value)
            continue;
          if (!nyr_wrapping_arith(in) || !nyr_wrapping_arith(sub_i) ||
              !nyr_wrapping_arith(shl_i))
            continue;
          nyr_inst_t saved = *in;
          int base_a = sub_i->a;
          int var_b = sub_i->b;
          int64_t mult = (INT64_C(1) << sh) - 1;
          nyr_scalar_class_t sc = saved.scalar_class;
          int cst = f->next_value++;
          int prod = f->next_value++;
          if (!nir_ensure_inst_space(f, 2)) {
            f->next_value -= 2;
            break;
          }
          memmove(&f->data[i + 2], &f->data[i],
                  (f->len - i) * sizeof(nyr_inst_t));
          f->len += 2;
          f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                    .dst = cst,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1,
                                    .imm = mult,
                                    .scalar_class = NYIR_SCALAR_I64_RAW};
          f->data[i + 1] = (nyr_inst_t){.op = NYIR_MUL_I64,
                                        .dst = prod,
                                        .a = var_b,
                                        .b = cst,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1,
                                        .scalar_class = sc};
          f->data[i + 2] = saved;
          f->data[i + 2].op = NYIR_ADD_I64;
          f->data[i + 2].a = base_a;
          f->data[i + 2].b = prod;
          f->data[i + 2].effects = NYIR_EFFECT_NONE;
          nyr_clear_derived_facts(&f->data[i + 2]);
          i += 2;
          /*
           * Insertion can relocate the array. The change check below
           * must compare the original instruction at its new position.
           */
          in = &f->data[i];
          break;
        }
      }
      break;
    case NYIR_SUB_I64:
      if (nir_operands_same_value_defs(f, in->a, in->b, i,
                                      f->len == defs_len ? defs : NULL, defs_count))
        nir_make_const(in, 0);
      else if (bk && bv == 0)
        nir_make_copy(in, in->a);
      else if (defs && in->a >= 0 && in->a < f->next_value && in->b >= 0 &&
               in->b < f->next_value) {
        const nyr_inst_t *da = nir_def_inst(f, defs, in->a);
        const nyr_inst_t *db = nir_def_inst(f, defs, in->b);
        if (da && da->op == NYIR_ADD_I64) {
          if (da->a == in->b) {
            nir_make_copy(in, da->b);
            break;
          }
          if (da->b == in->b) {
            nir_make_copy(in, da->a);
            break;
          }
        }
        /*
         * NEW: (x + c1) - c2 -> x + (c1 - c2)
         */
        if (da && da->op == NYIR_ADD_I64 && bk && kind[in->b] == 1) {
          int c1_idx = -1, x_idx = -1;
          if (known[da->a] && kind[da->a] == 1) {
            c1_idx = da->a;
            x_idx = da->b;
          } else if (known[da->b] && kind[da->b] == 1) {
            c1_idx = da->b;
            x_idx = da->a;
          }
          if (c1_idx >= 0 && x_idx >= 0) {
            int64_t diff = (int64_t)((uint64_t)value[c1_idx] - (uint64_t)bv);
            if (!nir_peep_reassoc_const(f, &i, x_idx, diff, NYIR_ADD_I64)) {
              goto peep_oom;
            }
            continue;
          }
        }
        /*
         * (x - c1) - c2 wraps like x + (-c1 - c2).
         */
        if (da && da->op == NYIR_SUB_I64 && da->b >= 0 &&
            da->b < f->next_value && known[da->b] && kind[da->b] == 1 &&
            bk && kind[in->b] == 1) {
          int64_t offset = (int64_t)(UINT64_C(0) - (uint64_t)value[da->b] -
                                     (uint64_t)bv);
          if (!nir_peep_reassoc_const(f, &i, da->a, offset, NYIR_ADD_I64)) {
            goto peep_oom;
          }
          continue;
        }
        if (db && db->op == NYIR_SUB_I64 && db->a == in->a) {
          nir_make_copy(in, db->b);
          break;
        }
      }
      break;
    case NYIR_MUL_I64:
      if ((bk && bv == 0) || (ak && av == 0))
        nir_make_const(in, 0);
      else if (bk && bv == 1)
        nir_make_copy(in, in->a);
      else if (ak && av == 1)
        nir_make_copy(in, in->b);
      else if (bk && bv == -1) {
        /*
         * x * -1 == 0 - x under Nytrix's wrapping i64 mul.
         */
        if (!nir_rewrite_neg(f, &i, in->a)) {
          fprintf(stderr, "DBG PE fail:859 op=%d inst=%zu\n", in->op, i);
          goto peep_oom;
        }
        continue;
      } else if (ak && av == -1) {
        if (!nir_rewrite_neg(f, &i, in->b)) {
          fprintf(stderr, "DBG PE fail:868 op=%d inst=%zu\n", in->op, i);
          goto peep_oom;
        }
        continue;
      } else if (bk && bv > 1 && (bv & (bv - 1)) == 0) {
        /*
         * x * power_of_2 == x << log2(power_of_2).
         * Only for shift amounts in [1, 62] to stay within defined i64
         * shift behavior.
         */
        int shift = 0;
        int64_t v = bv;
        while (v > 1) {
          v >>= 1;
          shift++;
        }
        if (shift >= 1 && shift <= 62) {
          if (!nir_rewrite_shl(f, &i, in->a, shift)) {
            fprintf(stderr, "DBG PE fail:889 op=%d inst=%zu\n", in->op, i);
            goto peep_oom;
          }
          continue;
        }
      } else if (ak && av > 1 && (av & (av - 1)) == 0) {
        int shift = 0;
        int64_t v = av;
        while (v > 1) {
          v >>= 1;
          shift++;
        }
        if (shift >= 1 && shift <= 62) {
          if (!nir_rewrite_shl(f, &i, in->b, shift)) {
            fprintf(stderr, "DBG PE fail:906 op=%d inst=%zu\n", in->op, i);
            goto peep_oom;
          }
          continue;
        }
      } else if (defs &&
                 ((bk && kind[in->b] == 1) || (ak && kind[in->a] == 1))) {
        /*
         * (x * c1) * c2 -> x * (c1 * c2), wrapping like i64 mul.
         * A power-of-two factor is already a shift, above.
         */
        int const_op = bk && kind[in->b] == 1 ? in->b : in->a;
        int other = const_op == in->b ? in->a : in->b;
        int64_t cv = const_op == in->b ? bv : av;
        if (other >= 0 && other < f->next_value) {
          const nyr_inst_t *dm = nir_def_inst(f, defs, other);
          int c1_idx = -1, x_idx = -1;
          if (dm && dm->op == NYIR_MUL_I64 && dm->a >= 0 && dm->b >= 0 &&
              dm->a < f->next_value && dm->b < f->next_value) {
            if (known[dm->a] && kind[dm->a] == 1) {
              c1_idx = dm->a;
              x_idx = dm->b;
            } else if (known[dm->b] && kind[dm->b] == 1) {
              c1_idx = dm->b;
              x_idx = dm->a;
            }
          }
          if (c1_idx >= 0 && x_idx >= 0) {
            int64_t prod = (int64_t)((uint64_t)value[c1_idx] * (uint64_t)cv);
            if (!nir_peep_reassoc_const(f, &i, x_idx, prod, NYIR_MUL_I64)) {
              fprintf(stderr, "DBG PE fail:939 op=%d inst=%zu\n", in->op, i);
              goto peep_oom;
            }
            continue;
          }
        }
      }
      break;
    case NYIR_DIV_I64: {
      if (bk && bv == 1)
        nir_make_copy(in, in->a);
      else if (ak && av == 0 && bk && bv != 0)
        nir_make_const(in, 0);
      else if (nir_operands_same_value_defs(f, in->a, in->b, i,
                                      f->len == defs_len ? defs : NULL, defs_count)) {
        nyr_range_t range = {0};
        nyr_value_fact_t *lf = (ak && av != 0) ? NULL
            : peep_ensure_facts(f, peep_nv, stk_facts, &facts, &facts_heap, &facts_state);
        if ((ak && av != 0) || (lf && nir_value_range_at_cached(
                                    f, lf, in->a, i, &range, &range_cache) &&
                                nir_range_excludes_zero(&range)))
          nir_make_const(in, 1);
      } else if (bk && bv == -1) {
        /*
         * x / -1 == 0 - x only when INT64_MIN is impossible (trap case).
         */
        nyr_range_t range = {0};
        bool safe = ak && av != INT64_MIN;
        if (!safe) {
          nyr_value_fact_t *lf = peep_ensure_facts(f, peep_nv, stk_facts, &facts, &facts_heap, &facts_state);
          if (lf && nir_value_range_at_cached(f, lf, in->a, i, &range, &range_cache))
            safe = nir_range_excludes_int64_min(&range);
        }
        if (safe) {
          if (!nir_rewrite_neg(f, &i, in->a)) {
            goto peep_oom;
          }
          continue;
        }
      } else if (defs && bk && bv > 1 && in->a >= 0 && in->a < f->next_value) {
        /*
         * (x / c1) / c2 -> x / (c1 * c2) for positive divisors whose product
         * fits in i64. Toward-zero division reassociates in that range;
         * a non-positive divisor can trap on INT64_MIN / -1.
         */
        const nyr_inst_t *dd = nir_def_inst(f, defs, in->a);
        if (dd && dd->op == NYIR_DIV_I64 && dd->a >= 0 && dd->b >= 0 &&
            dd->b < f->next_value && known[dd->b] && kind[dd->b] == 1 &&
            value[dd->b] > 1 && value[dd->b] <= INT64_MAX / bv) {
          int x_idx = dd->a;
          int64_t prod = value[dd->b] * bv;
          if (!nir_peep_reassoc_const(f, &i, x_idx, prod, NYIR_DIV_I64)) {
            goto peep_oom;
          }
          continue;
        }
      }
      break;
    }
    case NYIR_MOD_I64: {
      if (bk && bv == 1)
        nir_make_const(in, 0);
      else if (bk && bv == -1) {
        nyr_range_t range = {0};
        bool safe = ak && av != INT64_MIN;
        if (!safe) {
          nyr_value_fact_t *lf = peep_ensure_facts(f, peep_nv, stk_facts, &facts, &facts_heap, &facts_state);
          if (lf && nir_value_range_at_cached(f, lf, in->a, i, &range, &range_cache))
            safe = nir_range_excludes_int64_min(&range);
        }
        if (safe)
          nir_make_const(in, 0);
      } else if (ak && av == 0 && bk && bv != 0)
        nir_make_const(in, 0);
      else if (nir_operands_same_value_defs(f, in->a, in->b, i,
                                      f->len == defs_len ? defs : NULL, defs_count)) {
        nyr_range_t range = {0};
        nyr_value_fact_t *lf = (ak && av != 0) ? NULL
            : peep_ensure_facts(f, peep_nv, stk_facts, &facts, &facts_heap, &facts_state);
        if ((ak && av != 0) || (lf && nir_value_range_at_cached(
                                    f, lf, in->a, i, &range, &range_cache) &&
                                nir_range_excludes_zero(&range)))
          nir_make_const(in, 0);
      }
      break;
    }
    case NYIR_AND_I64:
      /*
       * Demanded bits: in `(mul(x & M, y)) & M` with M = 2^k - 1 the low k
       * bits of the product depend only on the low k bits of its operands, so
       * the inner mask is dead (mont64's `(t & 0xffff) * n0inv & 0xffff`
       * paid a movzx and a copy for it every Montgomery round). The multiply
       * must have this AND as its only use: dropping the mask changes its
       * high bits. NYTRIX_NO_AND_MUL_DEMANDED=1 disables it.
       */
      if (defs && f->len == defs_len && ((ak && av > 0) || (bk && bv > 0))) {
        static int no_and_mul = -1;
        if (no_and_mul < 0) {
          const char *env = getenv("NYTRIX_NO_AND_MUL_DEMANDED");
          no_and_mul = env && *env && strcmp(env, "0") != 0;
        }
        int64_t mask = (ak && av > 0) ? av : bv;
        int prod = (ak && av > 0) ? in->b : in->a;
        nyr_inst_t *m = (!no_and_mul && ((uint64_t)mask & ((uint64_t)mask + 1)) == 0 &&
                         prod >= 0 && prod < (int)defs_count && defs[prod] >= 0)
                            ? &f->data[defs[prod]]
                            : NULL;
        if (m && m->op == NYIR_MUL_I64 && !m->extra_args_len &&
            nir_value_use_count(f, prod) == 1) {
          for (int side = 0; side < 2; ++side) {
            int *opnd = side ? &m->b : &m->a;
            if (*opnd < 0 || *opnd >= (int)defs_count || defs[*opnd] < 0)
              continue;
            const nyr_inst_t *mk = &f->data[defs[*opnd]];
            if (mk->op != NYIR_AND_I64 || mk->extra_args_len)
              continue;
            int inner = -1;
            if (mk->b >= 0 && mk->b < f->next_value && known[mk->b] &&
                kind[mk->b] == 1 && value[mk->b] == mask)
              inner = mk->a;
            else if (mk->a >= 0 && mk->a < f->next_value && known[mk->a] &&
                     kind[mk->a] == 1 && value[mk->a] == mask)
              inner = mk->b;
            if (inner >= 0) {
              *opnd = inner;
              nyr_clear_derived_facts(m);
              mutated = true;
            }
          }
        }
      }
      /*
       * `1 & c` where c is directly a raw CMP_I64 result: the compare itself
       * writes exactly 0 or 1, so the mask is the identity. Unlike the
       * chain-based proof rejected below, this reads one definition. Keeping
       * the AND blocked compare/branch fusion (`setl; movzx; and; test; je`
       * for every list bounds check). NYTRIX_NO_CMP_AND1=1 disables it.
       */
      if (defs && ((ak && av == 1) || (bk && bv == 1))) {
        static int no_cmp_and1 = -1;
        if (no_cmp_and1 < 0) {
          const char *env = getenv("NYTRIX_NO_CMP_AND1");
          no_cmp_and1 = env && *env && strcmp(env, "0") != 0;
        }
        int other = (ak && av == 1) ? in->b : in->a;
        const nyr_inst_t *c = nir_def_inst(f, defs, other);
        if (!no_cmp_and1 && c && c->op == NYIR_CMP_I64 &&
            c->scalar_class == NYIR_SCALAR_I64_RAW &&
            nir_only_branch_uses(f, in->dst)) {
          nir_make_copy(in, other);
          break;
        }
      }
      /*
       * `x & 1` is deliberately kept. It is the canonical low-bit test that
       * the x86-64 emitter fuses into `testq $1`, and replacing it with `x`
       * turns that bit test into a whole-word nonzero test. The boolean
       * proof used here is a property of the definition chain, not of the
       * runtime word, so the two forms are not interchangeable for every
       * value it accepts: svg-icon-pixels decoded every pixel as transparent
       * at native -O3 when this fold ran. Positive-polarity comparisons of
       * an exact `x & 1` value are still simplified by the CMP case below.
       *
       * A 32-bit rotate is sound only when both the input and complete result
       * are explicitly governed by the low-32 mask.  The count is either a
       * proven in-range constant or normalized with & 31; any partial or
       * cast-dependent shape remains ordinary i64 shifts and OR.
       */
      if (defs) {
        int or_value = -1;
        if (bk && bv == 0xffffffffLL)
          or_value = in->a;
        else if (ak && av == 0xffffffffLL)
          or_value = in->b;
        const nyr_inst_t *or_inst = nir_def_inst(f, defs, or_value);
        if (or_inst && or_inst->op == NYIR_OR_I64) {
          const nyr_inst_t *left = nir_def_inst(f, defs, or_inst->a);
          const nyr_inst_t *right = nir_def_inst(f, defs, or_inst->b);
          const nyr_inst_t *shr = left && left->op == NYIR_SAR_I64     ? left
                                  : right && right->op == NYIR_SAR_I64 ? right
                                                                       : NULL;
          const nyr_inst_t *shl = left && left->op == NYIR_SHL_I64     ? left
                                  : right && right->op == NYIR_SHL_I64 ? right
                                                                       : NULL;
          const nyr_inst_t *complement =
              shl ? nir_def_inst(f, defs, shl->b) : NULL;
          bool constant_complement =
              shr && shl && shr->b >= 0 && shr->b < f->next_value &&
              shl->b >= 0 && shl->b < f->next_value && known[shr->b] &&
              known[shl->b] && value[shr->b] >= 0 && value[shr->b] < 32 &&
              value[shl->b] == 32 - value[shr->b];
          /*
           * Every dereference below needs shr non-NULL: complement is
           * derived from shl alone, so an OR of SHL with a non-SAR operand
           * reaches the `complement->b == shr->b` test with shr == NULL
           * (sha256's rotr crashed exactly there).
           */
          bool symbolic_complement =
              shr && complement && complement->op == NYIR_SUB_I64 &&
              nir_is_const_value(f, defs, complement->a, 32) &&
              complement->b == shr->b;
          if (shr && shl && nir_operands_same_value_defs(f, shr->a, shl->a, i,
                                      f->len == defs_len ? defs : NULL, defs_count) &&
              nir_is_ror32_count(f, defs, known, value, shr->b) &&
              (constant_complement || symbolic_complement)) {
            in->op = NYIR_ROR32_I64;
            in->a = shr->a;
            in->b = shr->b;
            in->flags &= ~NYIR_INST_F_NARROW32;
            in->effects = NYIR_EFFECT_NONE;
            nyr_clear_derived_facts(in);
            break;
          }
        }
      }
      if (nir_operands_same_value_defs(f, in->a, in->b, i,
                                      f->len == defs_len ? defs : NULL, defs_count))
        nir_make_copy(in, in->a);
      else if ((bk && bv == 0) || (ak && av == 0))
        nir_make_const(in, 0);
      else if (bk && bv == -1)
        nir_make_copy(in, in->a);
      else if (ak && av == -1)
        nir_make_copy(in, in->b);
      else if (defs) {
        /*
         * `and(and(x, M), M)` is `and(x, M)`: the inner mask already clears
         * every bit the outer one would.  Lowering that re-masks a value
         * already reduced modulo a power of two (count walks, bucket indices,
         * bit assembly) otherwise keeps a duplicate AND and its two-address
         * copy in the loop.  Require the same word width and scalar class so a
         * narrow 32-bit mask is never replaced by a full-width one.
         */
        int mask_operand = (bk && kind[in->b] == 1)
                               ? in->b
                               : ((ak && kind[in->a] == 1) ? in->a : -1);
        int value_operand =
            mask_operand == in->a ? in->b : (mask_operand >= 0 ? in->a : -1);
        const nyr_inst_t *inner = nir_def_inst(f, defs, value_operand);
        if (mask_operand >= 0 && inner && inner->op == NYIR_AND_I64 &&
            (inner->flags & NYIR_INST_F_NARROW32) ==
                (in->flags & NYIR_INST_F_NARROW32) &&
            (in->scalar_class == NYIR_SCALAR_UNKNOWN ||
             inner->scalar_class == in->scalar_class)) {
          bool same_mask =
              (nir_is_const_value(f, defs, inner->a, value[mask_operand]) ||
               nir_is_const_value(f, defs, inner->b, value[mask_operand]));
          if (same_mask) {
            nir_make_copy(in, value_operand);
            break;
          }
        }
      }
      break;
    case NYIR_VEC8_AND_I64:
      /*
       * Idempotent vector bitwise AND ((x & y) & y -> x & y); gated by
       * NYTRIX_NO_VEC_REDUNDANT_MASK=1.
       */
      if (!peep_env_present_cached(&s_peep_no_vec_mask,
                                   "NYTRIX_NO_VEC_REDUNDANT_MASK") &&
          defs) {
        const nyr_inst_t *da = nir_def_inst(f, defs, in->a);
        const nyr_inst_t *db = nir_def_inst(f, defs, in->b);
        if (da && da->op == NYIR_VEC8_AND_I64 &&
            (da->a == in->b || da->b == in->b)) {
          nir_make_copy(in, in->a);
          break;
        }
        if (db && db->op == NYIR_VEC8_AND_I64 &&
            (db->a == in->a || db->b == in->a)) {
          nir_make_copy(in, in->b);
          break;
        }
      }
      break;
    case NYIR_OR_I64:
    case NYIR_XOR_I64:
      if (nir_operands_same_value_defs(f, in->a, in->b, i,
                                      f->len == defs_len ? defs : NULL, defs_count)) {
        if (in->op == NYIR_OR_I64)
          nir_make_copy(in, in->a);
        else
          nir_make_const(in, 0);
        break;
      }
      if (bk && bv == 0) {
        nir_make_copy(in, in->a);
        break;
      }
      if (ak && av == 0) {
        nir_make_copy(in, in->b);
        break;
      }
      if (in->op == NYIR_OR_I64 && ((bk && bv == -1) || (ak && av == -1))) {
        nir_make_const(in, -1);
        break;
      }
      if (in->op == NYIR_XOR_I64 && defs && in->a >= 0 &&
          in->a < f->next_value && in->b >= 0 && in->b < f->next_value) {
        const nyr_inst_t *da = nir_def_inst(f, defs, in->a);
        const nyr_inst_t *db = nir_def_inst(f, defs, in->b);
        if (da && da->op == NYIR_XOR_I64) {
          if (da->b == in->b) {
            nir_make_copy(in, da->a);
            break;
          }
          if (da->a == in->b) {
            nir_make_copy(in, da->b);
            break;
          }
        }
        if (db && db->op == NYIR_XOR_I64) {
          if (db->b == in->a) {
            nir_make_copy(in, db->a);
            break;
          }
          if (db->a == in->a) {
            nir_make_copy(in, db->b);
            break;
          }
        }
      }
      if (defs && in->a >= 0 && in->a < f->next_value && in->b >= 0 &&
          in->b < f->next_value) {
        const nyr_inst_t *da = nir_def_inst(f, defs, in->a);
        const nyr_inst_t *db = nir_def_inst(f, defs, in->b);
        if (da && db) {
          if (((da->op == NYIR_SAR_I64 && db->op == NYIR_SHL_I64) ||
               (da->op == NYIR_SHL_I64 && db->op == NYIR_SAR_I64))) {
            const nyr_inst_t *shr = da->op == NYIR_SAR_I64 ? da : db;
            const nyr_inst_t *shl = da->op == NYIR_SHL_I64 ? da : db;
            int shr_src = shr->a;
            int shl_src = shl->a;
            int64_t shr_amt = shr->b >= 0 && known[shr->b] ? value[shr->b] : -1;
            int64_t shl_amt = shl->b >= 0 && known[shl->b] ? value[shl->b] : -1;
            /*
             * Only fuse a full-width rotate: shr_amt + shl_amt must equal
             * the 64-bit register width.  A 32-bit pair (e.g. x>>7|x<<25)
             * leaves its high contributions above bit 31, which the
             * following & 0xFFFFFFFF relies on seeing — folding it into a
             * single rorq silently drops the wrapped bits and changes the
             * result (broke sha256's message schedule).
             *
             * SAR sign-fills, so (x SAR s) | (x SHL (64-s)) is only a true
             * rotate when x is provably non-negative; for negative sources
             * the OR cannot clear the propagated sign bits.
             */
            bool src_nonneg = false;
            if (shr_src >= 0 && shr_src < f->next_value) {
              nyr_value_fact_t *lf = peep_ensure_facts(f, peep_nv, stk_facts, &facts, &facts_heap, &facts_state);
              if (lf) {
                nyr_range_t rr = lf[shr_src].range;
                if (!rr.has_min || !rr.has_max)
                  (void)nir_value_range_at_cached(f, lf, shr_src, i, &rr,
                                                  &range_cache);
                src_nonneg = rr.has_min && rr.min >= 0;
              }
            }
            if (src_nonneg && nir_operands_same_value_defs(f, shr_src, shl_src, i,
                                      f->len == defs_len ? defs : NULL, defs_count) &&
                shr_amt > 0 && shl_amt > 0 && shr_amt + shl_amt == 64) {
              in->op = NYIR_ROR_I64;
              in->a = shr_src;
              in->b = shr->b;
              nyr_clear_derived_facts(in);
              /*
               * No F_NARROW32 here: the verifier only allows that flag on
               * ADD/SUB/MUL/AND/OR/XOR/DIV/MOD, and no backend consumes it
               * for rotates — annotating made verify reject the function.
               */
              in->effects = NYIR_EFFECT_NONE;
              break;
            }
          }
        }
      }
      break;
    case NYIR_SHL_I64:
    case NYIR_SAR_I64:
      if (bk && bv == 0)
        nir_make_copy(in, in->a);
      else if (ak && av == 0)
        nir_make_const(in, 0);
      else if (in->op == NYIR_SAR_I64 && bk && bv > 0 && bv < 64) {
        const nyr_inst_t *left = nir_def_inst(f, defs, in->a);
        if (left && left->op == NYIR_SHL_I64 &&
            nir_is_const_value(f, defs, left->b, bv)) {
          bool folded = false;
          if (bv == 32 && left->a >= 0 && left->a < f->next_value) {
            bool fits32 = known[left->a] && kind[left->a] == 1 &&
                          value[left->a] >= INT32_MIN &&
                          value[left->a] <= INT32_MAX;
            if (!fits32) {
              const nyr_inst_t *src = nir_def_inst(f, defs, left->a);
              if (src && src->range.has_min && src->range.has_max &&
                  src->range.min >= INT32_MIN && src->range.max <= INT32_MAX) {
                fits32 = true;
              } else {
                nyr_range_t rr = {0};
                nyr_value_fact_t *lf = peep_ensure_facts(f, peep_nv, stk_facts, &facts, &facts_heap, &facts_state);
                if (lf && nir_value_range_at_cached(f, lf, left->a, i, &rr,
                                              &range_cache) &&
                    rr.has_min && rr.has_max && rr.min >= INT32_MIN &&
                    rr.max <= INT32_MAX)
                  fits32 = true;
              }
            }
            if (fits32) {
              nir_make_copy(in, left->a);
              folded = true;
            }
          }
          if (!folded) {
            const nyr_inst_t *inner = nir_def_inst(f, defs, left->a);
            if (!inner || inner->op != NYIR_SAR_I64)
              break;
            const nyr_inst_t *count = nir_def_inst(f, defs, inner->b);
            const nyr_inst_t *inner_left = nir_def_inst(f, defs, inner->a);
            /*
             * Sign extending an already sign-extended value to the same or a
             * wider width is an identity. A narrower outer width must still
             * truncate, including when the input's high bits are nonzero.
             */
            if (count && count->op == NYIR_CONST_I64 && count->imm >= bv &&
                count->imm < 64 && inner_left &&
                inner_left->op == NYIR_SHL_I64 &&
                nir_is_const_value(f, defs, inner_left->b, count->imm))
              nir_make_copy(in, left->a);
          }
        }
      }
      break;
    case NYIR_SELECT_I64:
      /*
       * A constant condition selects one arm outright. Unrolled loops leave
       * these behind whenever the predicate depends only on the induction
       * value of the expanded copy, and the surviving select costs a compare,
       * a conditional move, and a home for the dead arm.
       */
      if (ak)
        nir_make_copy(in, av != 0 ? in->b : in->c);
      else if (in->b == in->c)
        nir_make_copy(in, in->b);
      break;
    case NYIR_CMP_I64: {
      if (nir_simplify_mod_parity_compare(f, defs, in, i)) {
        /*
         * The inserted mask moved the comparison to i + 1, possibly in new
         * storage. Visit it again through a fresh pointer. The length check
         * after this loop accounts for the change.
         */
        continue;
      }
      if (nir_simplify_boolean_compare(f, defs, in))
        break;
      int64_t folded = 0;
      if (nir_operands_same_value_defs(f, in->a, in->b, i,
                                      f->len == defs_len ? defs : NULL, defs_count)) {
        if (nir_cmp_same_value(in->cmp, &folded))
          nir_make_const(in, folded);
      } else if (in->a >= 0 && in->b >= 0) {
        nyr_value_fact_t *lf = peep_ensure_facts(f, peep_nv, stk_facts, &facts, &facts_heap, &facts_state);
        if (lf) {
          nyr_range_t ra = {0};
          nyr_range_t rb = {0};
          const nyr_range_t *pa = &lf[in->a].range;
          const nyr_range_t *pb = &lf[in->b].range;
          /*
           * A global interval can be broader than the interval on this CFG
           * path. Always ask for the instruction-local range so branch guards
           * can narrow known (but imprecise) values as well as unknown ones.
           */
          if (nir_value_range_at_cached(f, lf, in->a, i, &ra, &range_cache))
            pa = &ra;
          if (nir_value_range_at_cached(f, lf, in->b, i, &rb, &range_cache))
            pb = &rb;
          if (nir_cmp_range_fold(in->cmp, pa, pb, &folded))
            nir_make_const(in, folded);
        }
      }
      break;
    }
    /*
     * Float identity folds.  Constants are stored as int64 bitcasts.
     */
#define NY_F64_BITCAST_0 INT64_C(0)
#define NY_F64_BITCAST_1 INT64_C(4607182418800017408)
#define NY_F64_BITCAST_N1 INT64_C(-4616189618054758400)
    case NYIR_ADD_F64:
      /*
       * x + (+0.0) is x only for non-negative-zero x; fast-math only.
       */
      if (nyr_fast_math() && ((bkf64 && bvf64 == NY_F64_BITCAST_0) ||
                              (akf64 && avf64 == NY_F64_BITCAST_0)))
        nir_make_copy(in, bkf64 ? in->a : in->b);
      break;
    case NYIR_SUB_F64:
      /*
       * x - x is +0.0 only for finite x (NaN/Inf give NaN): fast-math.
       */
      if (nir_operands_same_value_defs(f, in->a, in->b, i,
                                      f->len == defs_len ? defs : NULL, defs_count)) {
        if (nyr_fast_math())
          nir_make_f64_const(in, NY_F64_BITCAST_0);
      } else if (bkf64 && bvf64 == NY_F64_BITCAST_0)
        nir_make_copy(in, in->a);
      break;
    case NYIR_MUL_F64:
      /*
       * x * (+0.0) is +0.0 only for finite nonzero x: fast-math.
       */
      if (((bkf64 && bvf64 == NY_F64_BITCAST_0) ||
           (akf64 && avf64 == NY_F64_BITCAST_0)) &&
          nyr_fast_math())
        nir_make_f64_const(in, NY_F64_BITCAST_0);
      else if (bkf64 && bvf64 == NY_F64_BITCAST_1)
        nir_make_copy(in, in->a);
      else if (akf64 && avf64 == NY_F64_BITCAST_1)
        nir_make_copy(in, in->b);
      break;
    case NYIR_DIV_F64:
      if (bkf64 && bvf64 == NY_F64_BITCAST_1)
        nir_make_copy(in, in->a);
      else if (nyr_fast_math() && akf64 && avf64 == NY_F64_BITCAST_0 && bkf64 &&
               bvf64 != NY_F64_BITCAST_0)
        nir_make_f64_const(in, NY_F64_BITCAST_0);
      else if (nir_operands_same_value_defs(f, in->a, in->b, i,
                                      f->len == defs_len ? defs : NULL, defs_count)) {
        /*
         * 0/0 and Inf/Inf are NaN: fast-math only.
         */
        if (nyr_fast_math())
          nir_make_f64_const(in, NY_F64_BITCAST_1);
      }
      break;
      /*
       * Float32 identity folds.
       */
#define NY_F32_BITCAST_0 INT64_C(0)
#define NY_F32_BITCAST_1 INT64_C(1065353216)
    case NYIR_ADD_F32:
      /*
       * See the f64 note: fast-math only.
       */
      if (nyr_fast_math() && ((bkf32 && bvf32 == NY_F32_BITCAST_0) ||
                              (akf32 && avf32 == NY_F32_BITCAST_0)))
        nir_make_copy(in, bkf32 ? in->a : in->b);
      break;
    case NYIR_SUB_F32:
      if (nir_operands_same_value_defs(f, in->a, in->b, i,
                                      f->len == defs_len ? defs : NULL, defs_count)) {
        if (nyr_fast_math())
          nir_make_f32_const(in, NY_F32_BITCAST_0);
      } else if (bkf32 && bvf32 == NY_F32_BITCAST_0)
        nir_make_copy(in, in->a);
      break;
    case NYIR_MUL_F32:
      if (((bkf32 && bvf32 == NY_F32_BITCAST_0) ||
           (akf32 && avf32 == NY_F32_BITCAST_0)) &&
          nyr_fast_math())
        nir_make_f32_const(in, NY_F32_BITCAST_0);
      else if (bkf32 && bvf32 == NY_F32_BITCAST_1)
        nir_make_copy(in, in->a);
      else if (akf32 && avf32 == NY_F32_BITCAST_1)
        nir_make_copy(in, in->b);
      break;
    case NYIR_DIV_F32:
      if (bkf32 && bvf32 == NY_F32_BITCAST_1)
        nir_make_copy(in, in->a);
      else if (nyr_fast_math() && akf32 && avf32 == NY_F32_BITCAST_0 && bkf32 &&
               bvf32 != NY_F32_BITCAST_0)
        nir_make_f32_const(in, NY_F32_BITCAST_0);
      else if (nir_operands_same_value_defs(f, in->a, in->b, i,
                                      f->len == defs_len ? defs : NULL, defs_count)) {
        if (nyr_fast_math())
          nir_make_f32_const(in, NY_F32_BITCAST_1);
      }
      break;
    default:
      break;
    }
    /*
     * This loop only rewrites instructions in-place (preserving CFG topology
     * and destinations; inserting helpers change f->len which the cache key
     * already detects). Only invalidate if an instruction's dst changed.
     */
    if (!mutated && memcmp(&before, in, sizeof(before)) != 0)
      mutated = true;
    if (in->dst != before.dst)
      nir_range_query_cache_invalidate(&range_cache);
  }
  if (f->len != loop_start_len || f->next_value != loop_start_nv)
    mutated = true;
  nir_range_query_cache_free(&range_cache);
  free(defs);
  if (heap_scratch) {
    free(known);
    free(value);
    free(kind);
  }
  if (facts_heap)
    free(facts);
  if (0) {
  peep_oom:
    nir_range_query_cache_free(&range_cache);
    free(defs);
    if (heap_scratch) {
      free(known);
      free(value);
      free(kind);
    }
    if (facts_heap)
      free(facts);
    return false;
  }

  /*
   * Pre-scan once so trailing whole-function def/use passes run only when
   * candidate instructions exist in this function.
   */
  bool has_select_op = false;
  bool has_xor_or_op = false;
  bool has_cmp_eq_ne = false;
  bool has_i64_cstr_call = false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    nyr_op_t op = in->op;
    if (op == NYIR_SELECT_I64)
      has_select_op = true;
    else if (op == NYIR_XOR_I64 || op == NYIR_OR_I64)
      has_xor_or_op = true;
    else if (op == NYIR_CMP_I64 &&
             (in->cmp == NYIR_CMP_EQ || in->cmp == NYIR_CMP_NE))
      has_cmp_eq_ne = true;
    else if (op == NYIR_CALL && in->symbol &&
             strcmp(in->symbol, "rt_i64_to_cstr_raw") == 0)
      has_i64_cstr_call = true;
  }

  /*
   * Select-arm rewrites can expose new SSA definitions, so rebuild the def
   * map after each rewrite instead of using the earlier peephole map.
   */
  for (; has_select_op;) {
    int *select_defs = nyr_build_defs(f);
    if (!select_defs)
      return false;
    bool changed = false;
    bool ok = nir_factor_select_common_add(f, select_defs, &changed);
    free(select_defs);
    if (!ok)
      return false;
    if (!changed)
      break;
    mutated = true;
  }

  /*
   * Reciprocal division pass: transforms multiple divisions by the same
   * divisor within a basic block into one reciprocal division +
   * multiplications. fl(x * fl(1/d)) double-rounds, so this is only equivalent
   * to x/d under fast-math semantics. Replacing x / d with x * (1 / d) changes
   * IEEE rounding and exceptional behavior. Keep reciprocal factoring behind
   * the same explicit opt-in as the other reassociating floating-point
   * rewrites.
   */
  if (nyr_fast_math()) {
    for (size_t bb_start = 0; bb_start < f->len;) {
      size_t bb_end = f->len;
      for (size_t j = bb_start; j < f->len; ++j) {
        nyr_op_t op = f->data[j].op;
        if (j > bb_start && (op == NYIR_LABEL || op == NYIR_BR ||
                             op == NYIR_BR_IF || op == NYIR_RET)) {
          bb_end = j;
          break;
        }
        if (op == NYIR_BR || op == NYIR_BR_IF || op == NYIR_RET) {
          bb_end = j + 1;
          break;
        }
      }

      for (size_t j = bb_start; j < bb_end; ++j) {
        if (f->data[j].op != NYIR_DIV_F64 || f->data[j].b < 0)
          continue;
        int divisor = f->data[j].b;

        size_t count = 0;
        for (size_t k = j; k < bb_end; ++k) {
          if (f->data[k].op == NYIR_DIV_F64 && f->data[k].b == divisor)
            count++;
        }

        if (count >= 2) {
          const nyr_debug_loc_t origin_debug = f->data[j].debug;
          if (f->len + 2 > f->cap) {
            size_t new_cap = f->cap ? f->cap * 2 : 64;
            while (new_cap < f->len + 2)
              new_cap *= 2;
            nyr_inst_t *new_data =
                (nyr_inst_t *)realloc(f->data, new_cap * sizeof(nyr_inst_t));
            if (!new_data)
              return false;
            f->data = new_data;
            f->cap = new_cap;
          }

          int v_one = f->next_value++;
          int v_inv = f->next_value++;

          memmove(&f->data[j + 2], &f->data[j],
                  (f->len - j) * sizeof(nyr_inst_t));
          f->len += 2;
          bb_end += 2;

          f->data[j] = (nyr_inst_t){.op = NYIR_CONST_F64,
                                    .dst = v_one,
                                    .a = -1,
                                    .b = -1,
                                    .imm = INT64_C(4607182418800017408),
                                    .scalar_class = NYIR_SCALAR_F64,
                                    .debug = origin_debug};
          f->data[j + 1] = (nyr_inst_t){.op = NYIR_DIV_F64,
                                        .dst = v_inv,
                                        .a = v_one,
                                        .b = divisor,
                                        .effects = NYIR_EFFECT_NONE,
                                        .scalar_class = NYIR_SCALAR_F64,
                                        .debug = origin_debug};

          for (size_t k = j + 2; k < bb_end; ++k) {
            if (f->data[k].op == NYIR_DIV_F64 && f->data[k].b == divisor) {
              f->data[k].op = NYIR_MUL_F64;
              f->data[k].b = v_inv;
              nyr_clear_derived_facts(&f->data[k]);
              f->data[k].effects = nyr_inst_effects(&f->data[k]);
            }
          }
          mutated = true;
          j += 1;
        }
      }

      bb_start = bb_end;
    }
  }
  /*
   * Bitwise distributive & mux reductions (in-place, same basic block):
   *   (a & b) ^ (a & c)          ->  a & (b ^ c)
   *   (a & b) | (a & c)          ->  a & (b | c)
   *   (e & f) ^ ((~e) & g)       ->  ((f ^ g) & e) ^ g
   *   (e & f) | ((~e) & g)       ->  ((f ^ g) & e) ^ g
   * Cuts instruction count and live temporary pressure in SHA-256 Ch/Maj.
   */
  if (has_xor_or_op && f->len >= 3) {
    int *bdefs = nyr_build_defs(f);
    uint32_t *buse = bdefs ? nir_count_value_uses(f) : NULL;
    if (bdefs) {
      int bdefs_len = f->next_value;
      size_t bb_start = 0;
      for (size_t i = 0; i < f->len; ++i) {
        nyr_inst_t *in = &f->data[i];
        if (in->op == NYIR_LABEL) {
          bb_start = i;
          continue;
        }
        if (in->op == NYIR_BR || in->op == NYIR_BR_IF || in->op == NYIR_RET) {
          bb_start = i + 1;
          continue;
        }
        if ((in->op != NYIR_XOR_I64 && in->op != NYIR_OR_I64) || in->dst < 0 ||
            in->a < 0 || in->b < 0 || in->a >= bdefs_len || in->b >= bdefs_len)
          continue;
        int dpa = bdefs[in->a], dpb = bdefs[in->b];
        if (dpa < 0 || dpb < 0 || (size_t)dpa < bb_start ||
            (size_t)dpb < bb_start || (size_t)dpa >= i || (size_t)dpb >= i ||
            dpa == dpb)
          continue;
        size_t pa = (size_t)dpa, pb = (size_t)dpb;
        nyr_inst_t *ia = &f->data[pa], *ib = &f->data[pb];
        if (ia->op != NYIR_AND_I64 || ib->op != NYIR_AND_I64 || ia->a < 0 ||
            ia->b < 0 || ib->a < 0 || ib->b < 0)
          continue;
        if (buse ? (buse[in->a] != 1 || buse[in->b] != 1)
                 : (!nir_value_single_user(f, in->a, NULL) ||
                    !nir_value_single_user(f, in->b, NULL)))
          continue;
        /*
         * Case 1: (common & x) op (common & y) -> common & (x op y)
         */
        int common = -1, x = -1, y = -1;
        if (ia->a == ib->a) {
          common = ia->a;
          x = ia->b;
          y = ib->b;
        } else if (ia->a == ib->b) {
          common = ia->a;
          x = ia->b;
          y = ib->a;
        } else if (ia->b == ib->a) {
          common = ia->b;
          x = ia->a;
          y = ib->b;
        } else if (ia->b == ib->b) {
          common = ia->b;
          x = ia->a;
          y = ib->a;
        }
        if (common >= 0 && x >= 0 && y >= 0) {
          size_t slot_hi = pa > pb ? pa : pb;
          size_t slot_lo = pa > pb ? pb : pa;
          nyr_op_t combine_op = in->op;
          int t_dst = f->data[slot_hi].dst;
          nyr_debug_loc_t dbg = f->data[slot_hi].debug;
          nyr_scalar_class_t sc = f->data[slot_hi].scalar_class;
          if (buse) {
            if (common < bdefs_len && buse[common] > 0)
              buse[common]--;
            buse[in->a] = 0;
            buse[in->b] = 0;
            if (t_dst >= 0 && t_dst < bdefs_len)
              buse[t_dst] = 1;
          }
          f->data[slot_lo] = (nyr_inst_t){.op = NYIR_NOP,
                                          .dst = -1,
                                          .a = -1,
                                          .b = -1,
                                          .c = -1,
                                          .d = -1,
                                          .e = -1,
                                          .f = -1};
          f->data[slot_hi] = (nyr_inst_t){.op = combine_op,
                                          .dst = t_dst,
                                          .a = x,
                                          .b = y,
                                          .c = -1,
                                          .d = -1,
                                          .e = -1,
                                          .f = -1,
                                          .scalar_class = sc,
                                          .debug = dbg,
                                          .effects = NYIR_EFFECT_NONE};
          in->op = NYIR_AND_I64;
          in->a = common;
          in->b = t_dst;
          nyr_clear_derived_facts(in);
          in->effects = NYIR_EFFECT_NONE;
          mutated = true;
          continue;
        }
        /*
         * Case 2: (e & f) ^/| ((~e) & g) -> ((f ^ g) & e) ^ g
         */
        int e_v = -1, f_v = -1, g_v = -1;
        size_t pc_not = SIZE_MAX;
        for (int side = 0; side < 2 && pc_not == SIZE_MAX; ++side) {
          nyr_inst_t *cand = side == 0 ? ia : ib;
          nyr_inst_t *other = side == 0 ? ib : ia;
          for (int k = 0; k < 2 && pc_not == SIZE_MAX; ++k) {
            int nv = k == 0 ? cand->a : cand->b;
            int gv = k == 0 ? cand->b : cand->a;
            if (nv < 0 || nv >= bdefs_len || bdefs[nv] < 0)
              continue;
            size_t np = (size_t)bdefs[nv];
            if (np < bb_start || np >= i)
              continue;
            nyr_inst_t *ni = &f->data[np];
            if (ni->op != NYIR_XOR_I64 || ni->a < 0 || ni->b < 0)
              continue;
            int ev = -1;
            if (nir_is_const_value(f, bdefs, ni->b, -1))
              ev = ni->a;
            else if (nir_is_const_value(f, bdefs, ni->a, -1))
              ev = ni->b;
            if (ev < 0)
              continue;
            int fv = -1;
            if (other->a == ev)
              fv = other->b;
            else if (other->b == ev)
              fv = other->a;
            if (fv < 0)
              continue;
            if (buse ? (buse[nv] != 1) : !nir_value_single_user(f, nv, NULL))
              continue;
            e_v = ev;
            f_v = fv;
            g_v = gv;
            pc_not = np;
          }
        }
        if (pc_not != SIZE_MAX && e_v >= 0 && f_v >= 0 && g_v >= 0) {
          size_t s[3] = {pa, pb, pc_not};
          if (s[0] > s[1]) {
            size_t t = s[0];
            s[0] = s[1];
            s[1] = t;
          }
          if (s[1] > s[2]) {
            size_t t = s[1];
            s[1] = s[2];
            s[2] = t;
          }
          if (s[0] > s[1]) {
            size_t t = s[0];
            s[0] = s[1];
            s[1] = t;
          }
          if (s[0] < s[1] && s[1] < s[2] && s[2] < i &&
              (f_v >= bdefs_len || bdefs[f_v] < (int)s[1]) &&
              (g_v >= bdefs_len || bdefs[g_v] < (int)s[1]) &&
              (e_v >= bdefs_len || bdefs[e_v] < (int)s[2])) {
            int v_mid = f->data[s[1]].dst;
            int v_hi = f->data[s[2]].dst;
            nyr_debug_loc_t dbg = in->debug;
            nyr_scalar_class_t sc = in->scalar_class;
            if (buse) {
              int nv_dead = f->data[pc_not].dst;
              if (nv_dead >= 0 && nv_dead < bdefs_len)
                buse[nv_dead] = 0;
              buse[in->a] = 0;
              buse[in->b] = 0;
              if (e_v < bdefs_len && buse[e_v] > 0)
                buse[e_v]--;
              if (g_v < bdefs_len)
                buse[g_v]++;
              if (v_mid >= 0 && v_mid < bdefs_len)
                buse[v_mid] = 1;
              if (v_hi >= 0 && v_hi < bdefs_len)
                buse[v_hi] = 1;
            }
            f->data[s[0]] = (nyr_inst_t){.op = NYIR_NOP,
                                         .dst = -1,
                                         .a = -1,
                                         .b = -1,
                                         .c = -1,
                                         .d = -1,
                                         .e = -1,
                                         .f = -1};
            f->data[s[1]] = (nyr_inst_t){.op = NYIR_XOR_I64,
                                         .dst = v_mid,
                                         .a = f_v,
                                         .b = g_v,
                                         .c = -1,
                                         .d = -1,
                                         .e = -1,
                                         .f = -1,
                                         .scalar_class = sc,
                                         .debug = dbg,
                                         .effects = NYIR_EFFECT_NONE};
            f->data[s[2]] = (nyr_inst_t){.op = NYIR_AND_I64,
                                         .dst = v_hi,
                                         .a = v_mid,
                                         .b = e_v,
                                         .c = -1,
                                         .d = -1,
                                         .e = -1,
                                         .f = -1,
                                         .scalar_class = sc,
                                         .debug = dbg,
                                         .effects = NYIR_EFFECT_NONE};
            in->op = NYIR_XOR_I64;
            in->a = v_hi;
            in->b = g_v;
            nyr_clear_derived_facts(in);
            in->effects = NYIR_EFFECT_NONE;
            mutated = true;
          }
        }
      }
      free(buse);
      free(bdefs);
    }
  }
  /*
   * Exact signed divisibility test for odd constant divisor d >= 3:
   *   (x % d == 0)  <==>  (int64_t)(x * inv(d) + (INT64_MIN + q)) <= (INT64_MIN + 2*q)
   * where inv(d) * d == 1 (mod 2^64) and q = INT64_MAX / d.
   * Eliminates 128-bit mul+shift+sub+mul remainder sequences on hot modulo tests.
   */
  if (has_cmp_eq_ne && f->len >= 2 &&
      !peep_env_present_cached(&s_peep_no_mod_odd_zero,
                               "NYTRIX_NO_MOD_ODD_ZERO")) {
    nyr_value_fact_t *residue_facts = NULL;
    size_t residue_count = 0;
    /*
     * A host can change these switches between compilations. Read them
     * once, only when we encounter a nonzero residue in this pass.
     */
    bool disable_residue = false, disable_iv = false;
    bool checked_residue_switches = false;
    bool attempted_facts = false;
    int *mdefs = nyr_build_defs(f);
    uint32_t *muse = mdefs ? nir_count_value_uses(f) : NULL;
    if (mdefs) {
      int mdefs_len = f->next_value;
      for (size_t i = 0; i < f->len; ++i) {
        nyr_inst_t *in = &f->data[i];
        if (in->op != NYIR_CMP_I64 ||
            (in->cmp != NYIR_CMP_EQ && in->cmp != NYIR_CMP_NE) ||
            in->dst < 0 || in->a < 0 || in->b < 0 || in->a >= mdefs_len ||
            in->b >= mdefs_len)
          continue;
        int other = -1;
        int64_t cmp_const = 0;
        if (nir_is_const_value(f, mdefs, in->b, 0)) {
          other = in->a;
        } else if (nir_is_const_value(f, mdefs, in->a, 0)) {
          other = in->b;
        } else {
          int const_value = -1;
          if (in->b < mdefs_len && mdefs[in->b] >= 0 &&
              f->data[(size_t)mdefs[in->b]].op == NYIR_CONST_I64) {
            const_value = in->b;
            other = in->a;
          } else if (in->a < mdefs_len && mdefs[in->a] >= 0 &&
                     f->data[(size_t)mdefs[in->a]].op == NYIR_CONST_I64) {
            const_value = in->a;
            other = in->b;
          } else {
            continue;
          }
          cmp_const = f->data[(size_t)mdefs[const_value]].imm;
          if (cmp_const <= 0)
            continue;
        }
        if (other < 0 || other >= mdefs_len || mdefs[other] < 0)
          continue;
        size_t mod_pc = (size_t)mdefs[other];
        if (mod_pc >= f->len || f->data[mod_pc].op != NYIR_MOD_I64)
          continue;
        const nyr_inst_t *mod_in = &f->data[mod_pc];
        if (mod_in->a < 0 || mod_in->b < 0 || mod_in->b >= mdefs_len ||
            mdefs[mod_in->b] < 0)
          continue;
        const nyr_inst_t *div_in = &f->data[(size_t)mdefs[mod_in->b]];
        if (div_in->op != NYIR_CONST_I64 || div_in->imm < 3 ||
            (div_in->imm & 1) == 0)
          continue;
        if (muse ? (muse[other] != 1) : !nir_value_single_user(f, other, NULL))
          continue;
        uint64_t d = (uint64_t)div_in->imm;
        uint64_t inv = 1;
        for (int iter = 0; iter < 6; ++iter)
          inv *= 2ULL - d * inv;
        uint64_t q = (uint64_t)INT64_MAX / d;
        int64_t bias = (int64_t)((uint64_t)INT64_MIN + q);
        int64_t limit = (int64_t)((uint64_t)INT64_MIN + 2ULL * q);
        int x_val = mod_in->a;
        if (cmp_const != 0) {
          if (!checked_residue_switches) {
            disable_residue = getenv("NYTRIX_NO_MOD_ODD_RESIDUE") != NULL;
            disable_iv = getenv("NYTRIX_NO_MOD_ODD_RESIDUE_IV") != NULL;
            checked_residue_switches = true;
          }
          if (disable_residue || (uint64_t)cmp_const >= d)
            continue;
          if (!attempted_facts) {
            attempted_facts = true;
            residue_count = (size_t)f->next_value;
            residue_facts = calloc(residue_count, sizeof(*residue_facts));
            if (residue_facts && !nyr_analyze_values(f, residue_facts,
                                                    residue_count, NULL, 0)) {
              free(residue_facts);
              residue_facts = NULL;
            }
          }
          const nyr_range_t *xr = residue_facts && x_val >= 0 &&
                                  (size_t)x_val < residue_count
                                      ? &residue_facts[x_val].range : NULL;
          /*
           * `x % d == k` for 0 < k < d is the same divisibility test on x - k:
           * (x-k)*inv + bias == x*inv + (bias - k*inv), so only the bias
           * constant changes and the emitted sequence keeps its shape.
           *
           * The x64 encoder now prefers a resident source register and
           * rejects an assigned source that is not resident, so this fold is
           * enabled by default. NYTRIX_NO_MOD_ODD_RESIDUE=1 disables it.
           */
          bool nonneg = xr && xr->has_min && xr->min >= 0;
          /*
           * The divisibility test on `x - k` needs `x >= 0`. The range
           * analysis loses that lower bound when the loop bound is a
           * parameter, so fall back to the induction-variable shape.
           * NYTRIX_NO_MOD_ODD_RESIDUE_IV=1 disables only that fallback.
           */
          if (!nonneg && !disable_iv &&
              peep_mod_x_nonneg_iv(f, mdefs, mdefs_len, x_val, i))
            nonneg = true;
          if (!nonneg)
            continue;
          bias = (int64_t)((uint64_t)bias - (uint64_t)cmp_const * inv);
        }
        nyr_cmp_t new_cmp =
            in->cmp == NYIR_CMP_EQ ? NYIR_CMP_LE : NYIR_CMP_GT;
        nyr_debug_loc_t dbg = in->debug;
        int cmp_dst = in->dst;
        nyr_inst_discard(&f->data[mod_pc]);
        mutated = true;
        if (muse)
          muse[other] = 0;
        if (!nir_ensure_inst_space(f, 5)) {
          free(muse);
          free(mdefs);
          free(residue_facts);
          return false;
        }
        int v_inv = f->next_value++;
        int v_prod = f->next_value++;
        int v_bias = f->next_value++;
        int v_shift = f->next_value++;
        int v_lim = f->next_value++;
        memmove(&f->data[i + 5], &f->data[i], (f->len - i) * sizeof(*f->data));
        f->len += 5;
        f->data[i] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                  .dst = v_inv,
                                  .a = -1,
                                  .b = -1,
                                  .c = -1,
                                  .d = -1,
                                  .e = -1,
                                  .f = -1,
                                  .imm = (int64_t)inv,
                                  .scalar_class = NYIR_SCALAR_I64_RAW,
                                  .debug = dbg};
        f->data[i + 1] = (nyr_inst_t){.op = NYIR_MUL_I64,
                                      .dst = v_prod,
                                      .a = x_val,
                                      .b = v_inv,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .scalar_class = NYIR_SCALAR_I64_RAW,
                                      .debug = dbg};
        f->data[i + 2] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                      .dst = v_bias,
                                      .a = -1,
                                      .b = -1,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .imm = bias,
                                      .scalar_class = NYIR_SCALAR_I64_RAW,
                                      .debug = dbg};
        f->data[i + 3] = (nyr_inst_t){.op = NYIR_ADD_I64,
                                      .dst = v_shift,
                                      .a = v_prod,
                                      .b = v_bias,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .scalar_class = NYIR_SCALAR_I64_RAW,
                                      .debug = dbg};
        f->data[i + 4] = (nyr_inst_t){.op = NYIR_CONST_I64,
                                      .dst = v_lim,
                                      .a = -1,
                                      .b = -1,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .imm = limit,
                                      .scalar_class = NYIR_SCALAR_I64_RAW,
                                      .debug = dbg};
        f->data[i + 5] = (nyr_inst_t){.op = NYIR_CMP_I64,
                                      .dst = cmp_dst,
                                      .a = v_shift,
                                      .b = v_lim,
                                      .c = -1,
                                      .d = -1,
                                      .e = -1,
                                      .f = -1,
                                      .cmp = new_cmp,
                                      .scalar_class = NYIR_SCALAR_I64_RAW,
                                      .debug = dbg};
        for (size_t k = 0; k < 6; ++k)
          f->data[i + k].effects = nyr_inst_effects(&f->data[i + k]);
        /*
         * Indices after i shifted by +5; rebuild defs lazily only if more
         * instructions remain after i + 5.
         */
        i += 5;
        free(muse);
        free(mdefs);
        mdefs = nyr_build_defs(f);
        if (!mdefs) {
          muse = NULL;
          break;
        }
        muse = nir_count_value_uses(f);
        mdefs_len = f->next_value;
      }
      free(muse);
      free(mdefs);
    }
    free(residue_facts);
  }
  /*
   * Raw i64-proven rt_i64_to_cstr_raw feeding adjacent single-use rt_print_cstr folds to zero-alloc rt_print_i64_raw.
   */
  if (has_i64_cstr_call && f->len >= 2 && f->has_symbol_calls &&
      !peep_env_present_cached(&s_peep_no_print_i64,
                               "NYTRIX_NO_PRINT_I64_FOLD")) {
    int *pdefs = nyr_build_defs(f);
    uint32_t *puse = pdefs ? nir_count_value_uses(f) : NULL;
    if (pdefs && puse) {
      int nvals = f->next_value;
      for (size_t i = 0; i < f->len; ++i) {
        nyr_inst_t *conv = &f->data[i];
        if (conv->op != NYIR_CALL || !conv->symbol || conv->dst < 0 ||
            conv->dst >= nvals || conv->a < 0 || conv->a >= nvals ||
            conv->imm != 1 || strcmp(conv->symbol, "rt_i64_to_cstr_raw") != 0 ||
            puse[conv->dst] != 1)
          continue;
        int def_idx = pdefs[conv->a];
        if (def_idx < 0 || (size_t)def_idx >= f->len)
          continue;
        const nyr_inst_t *arg_def = &f->data[(size_t)def_idx];
        if (arg_def->scalar_class != NYIR_SCALAR_I64_RAW &&
            arg_def->op != NYIR_CONST_I64)
          continue;
        size_t j = i + 1;
        while (j < f->len && f->data[j].op == NYIR_NOP)
          ++j;
        if (j >= f->len)
          continue;
        nyr_inst_t *pr = &f->data[j];
        if (pr->op != NYIR_CALL || !pr->symbol || pr->a != conv->dst ||
            pr->imm != 1 || strcmp(pr->symbol, "rt_print_cstr") != 0 ||
            (pr->dst >= 0 && (pr->dst >= nvals || puse[pr->dst] != 0)))
          continue;
        int raw_val = conv->a;
        nyr_inst_discard(conv);
        pr->symbol = "rt_print_i64_raw";
        pr->a = raw_val;
        pr->dst = -1;
        pr->scalar_class = NYIR_SCALAR_UNKNOWN;
        memset(pr->arg_contracts, 0, sizeof(pr->arg_contracts));
        nyr_clear_derived_facts(pr);
        pr->effects = nyr_inst_effects(pr);
        mutated = true;
        i = j;
      }
    }
    free(puse);
    free(pdefs);
  }
  if (any_change)
    *any_change = mutated;
  return true;
}

bool nyr_peephole(nyr_func_t *f) {
  return nyr_peephole_impl(f, NULL);
}

bool nyr_peephole_with_changes(nyr_func_t *f, bool *any_change) {
  return nyr_peephole_impl(f, any_change);
}

/*
 * Fuse same-block single-use VEC4_MUL_F64 feeds into NYIR_VEC4_FMA_F64:
 *   add(mul(a, b), c) -> fma(a, b, c)      (imm = 0)
 *   sub(c, mul(a, b)) -> fma(-a, b, c)     (imm = 1)
 * Only runs when the host supports FMA3 and NYTRIX_NO_VEC_FMA is unset.
 */
bool nyr_vec_fma_fuse(nyr_func_t *f) {
  static _Atomic int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_VEC_FMA");
    disabled = (env && env[0] && strcmp(env, "0") != 0) ? 1 : 0;
  }
  if (disabled || !nyr_native_host_has_fma() || !f || f->len < 2 ||
      f->next_value <= 0)
    return true;
  bool has_vec_mul = false;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op == NYIR_VEC4_MUL_F64) {
      has_vec_mul = true;
      break;
    }
  }
  if (!has_vec_mul)
    return true;
  int nv = f->next_value;
  uint32_t *use_count = ny_calloc_array((size_t)nv, sizeof(*use_count));
  int *def_idx = ny_malloc_array((size_t)nv, sizeof(*def_idx));
  uint32_t *block_id = ny_malloc_array(f->len, sizeof(*block_id));
  if (!use_count || !def_idx || !block_id) {
    free(use_count);
    free(def_idx);
    free(block_id);
    return false;
  }
  for (int v = 0; v < nv; ++v)
    def_idx[v] = -1;
  uint32_t cur_blk = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL && i > 0)
      cur_blk++;
    block_id[i] = cur_blk;
    if (in->op == NYIR_NOP)
      continue;
    if (in->dst >= 0 && in->dst < nv)
      def_idx[in->dst] = (int)i;
    int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (int k = 0; k < 6; ++k) {
      if (ops[k] >= 0 && ops[k] < nv)
        use_count[ops[k]]++;
    }
    if (in->op == NYIR_PHI && in->phi_incoming) {
      for (size_t p = 0; p < in->phi_incoming_len; ++p) {
        int pv = in->phi_incoming[p].value;
        if (pv >= 0 && pv < nv)
          use_count[pv]++;
      }
    }
    if (in->extra_args && in->extra_args_len) {
      for (size_t k = 0; k < in->extra_args_len; ++k) {
        int ev = in->extra_args[k];
        if (ev >= 0 && ev < nv)
          use_count[ev]++;
      }
    }
    if (in->op == NYIR_BR || in->op == NYIR_BR_IF || in->op == NYIR_RET)
      cur_blk++;
  }
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_VEC4_ADD_F64 && in->op != NYIR_VEC4_SUB_F64)
      continue;
    int64_t fma_imm = -1;
    int mul_v = -1;
    int addend_v = -1;
    if (in->op == NYIR_VEC4_ADD_F64) {
      if (in->a >= 0 && in->a < nv && use_count[in->a] == 1 &&
          def_idx[in->a] >= 0 && block_id[(size_t)def_idx[in->a]] == block_id[i] &&
          f->data[def_idx[in->a]].op == NYIR_VEC4_MUL_F64) {
        mul_v = in->a;
        addend_v = in->b;
        fma_imm = 0;
      } else if (in->b >= 0 && in->b < nv && use_count[in->b] == 1 &&
                 def_idx[in->b] >= 0 &&
                 block_id[(size_t)def_idx[in->b]] == block_id[i] &&
                 f->data[def_idx[in->b]].op == NYIR_VEC4_MUL_F64) {
        mul_v = in->b;
        addend_v = in->a;
        fma_imm = 0;
      }
    } else if (in->op == NYIR_VEC4_SUB_F64) {
      if (in->b >= 0 && in->b < nv && use_count[in->b] == 1 &&
          def_idx[in->b] >= 0 && block_id[(size_t)def_idx[in->b]] == block_id[i] &&
          f->data[def_idx[in->b]].op == NYIR_VEC4_MUL_F64) {
        mul_v = in->b;
        addend_v = in->a;
        fma_imm = 1;
      }
    }
    if (mul_v < 0 || addend_v < 0 || addend_v >= nv)
      continue;
    nyr_inst_t *mul = &f->data[def_idx[mul_v]];
    if (mul->a < 0 || mul->b < 0 || mul->a >= nv || mul->b >= nv)
      continue;
    int ma = mul->a;
    int mb = mul->b;
    nyr_inst_discard(mul);
    in->op = NYIR_VEC4_FMA_F64;
    in->a = ma;
    in->b = mb;
    in->c = addend_v;
    in->imm = fma_imm;
    in->effects = nyr_inst_effects(in);
    nyr_clear_derived_facts(in);
  }
  free(use_count);
  free(def_idx);
  free(block_id);
  return true;
}
