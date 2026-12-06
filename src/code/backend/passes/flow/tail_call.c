/*
 * Tail Call Optimization: converts SELF-recursive calls in true tail
 * position into argument rebinding plus a jump to the function entry,
 * reusing the current stack frame.
 *
 * References:
 *  Steele — "Debunking the 'Expensive Procedure Call' Myth"
 *   (ACM SIGPLAN Notices 1977). TCO as a compiler optimization.
 *  Clinger — "Proper Tail Recursion and Space Efficiency"
 *   (PLDI 1998). Formal definition and implementation.
 *  Cooper & Torczon — Engineering a Compiler, 2nd Ed., Ch.10 §10.2:
 *   tail call optimization and space efficiency.
 *
 * Correctness contract:
 *  - Self-recursion is only provable when the builder supplies the
 *    current function's name; NYIR instructions carry no callee
 *    identity beyond the symbol string. Without a name the pass does
 *    nothing — guessing "any symbol call" once turned every tail call
 *    into a jump into the wrong function.
 *  - Only TRUE tail positions convert: the trailing RET must return
 *    the call result itself (or both must be void). A call whose
 *    result is discarded before some other return is NOT a tail call.
 *  - Arguments are rebound through the ABI convention that parameters
 *    live in local slots 0..param_count-1 (the machine prologue spills
 *    argument registers there): the conversion stores each argument
 *    into its parameter slot before branching to the entry label.
 *  - Aggregate (SRET) returns and two-register captures never convert.
 */
#include "base/debug.h"
#include "code/backend/passes/util.h"
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static bool nyr_tco_trace_enabled(void) {
  return ny_dbg_is_enabled(NY_DBG_HEURISTIC) ||
         ny_trace_enabled("NY_TRACE_TCO");
}

static void nyr_tco_trace(const nyr_func_t *f, size_t at, const char *action,
                           const char *reason) {
  (void)f;
  if (!nyr_tco_trace_enabled())
    return;
  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event("TAIL_CALL", "%s @%zu: %s", action, at, reason);
  else
    ny_trace_line("TCO", "tco: %s @%zu: %s", action, at, reason);
}

/*
 * True tail position: the call is immediately followed (NOPs aside) by a
 * RET that returns exactly the call result, or by a void RET of a void
 * call. Anything else in between disqualifies the call.
 */
static bool is_true_tail_call(const nyr_func_t *f, size_t call_idx) {
  if (call_idx >= f->len)
    return false;
  const nyr_inst_t *call = &f->data[call_idx];
  if (call->op != NYIR_CALL)
    return false;

  for (size_t i = call_idx + 1; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_NOP)
      continue;
    if (in->op != NYIR_RET)
      return false;
    if (call->dst >= 0)
      return in->a == call->dst;
    return in->a < 0;
  }
  return false;
}

static const nyr_inst_t *rec_def(const nyr_func_t *f, const int *defs, int v) {
  return v >= 0 && v < f->next_value && defs[v] >= 0
             ? &f->data[defs[v]]
             : NULL;
}

static bool rec_param(const nyr_func_t *f, const int *defs, int v, int slot) {
  const nyr_inst_t *in = rec_def(f, defs, v);
  return in && in->op == NYIR_LOAD_LOCAL && in->imm == slot;
}

static bool rec_const(const nyr_func_t *f, const int *defs, int v, int64_t *k) {
  const nyr_inst_t *in = rec_def(f, defs, v);
  if (!in || in->op != NYIR_CONST_I64)
    return false;
  *k = in->imm;
  return true;
}

static bool rec_decrement(const nyr_func_t *f, const int *defs, int v,
                           int input) {
  const nyr_inst_t *in = rec_def(f, defs, v);
  int64_t k;
  return in && in->a == input &&
         rec_const(f, defs, in->b, &k) &&
         ((in->op == NYIR_SUB_I64 && k == 1) ||
          (in->op == NYIR_ADD_I64 && k == -1));
}

static bool rec_zero_branch(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             const int *defs, size_t block, int input,
                             size_t *zero, size_t *other) {
  if (block >= cfg->block_count || cfg->succ_offsets[block + 1] -
                                      cfg->succ_offsets[block] != 2)
    return false;
  const nyr_inst_t *br = &f->data[cfg->block_end[block] - 1];
  const nyr_inst_t *cmp = rec_def(f, defs, br->a);
  int64_t k;
  size_t taken;
  if (br->op != NYIR_BR_IF || !cmp || cmp->op != NYIR_CMP_I64 ||
      (cmp->cmp != NYIR_CMP_EQ && cmp->cmp != NYIR_CMP_NE) ||
      !((cmp->a == input &&
         rec_const(f, defs, cmp->b, &k)) ||
        (cmp->b == input &&
         rec_const(f, defs, cmp->a, &k))) ||
      k != 0 || !nyr_cfg_block_for_label(cfg, br->imm, &taken) ||
      block + 1 >= cfg->block_count)
    return false;
  *zero = cmp->cmp == NYIR_CMP_EQ ? taken : block + 1;
  *other = cmp->cmp == NYIR_CMP_EQ ? block + 1 : taken;
  return true;
}

static const nyr_inst_t *rec_result(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                    const int *defs, size_t block) {
  const nyr_inst_t *ret = &f->data[cfg->block_end[block] - 1];
  return ret->op == NYIR_RET ? rec_def(f, defs, ret->a) : NULL;
}

static bool rec_args(const nyr_func_t *f, const nyr_inst_t *call,
                      const char *name, int args[2]) {
  int count = 0;
  return call && call->op == NYIR_CALL && call->symbol &&
         strcmp(call->symbol, name) == 0 &&
         nyr_call_args(call, f->next_value, args, 2, &count, NULL, 0) &&
         count == 2;
}

/*
 * Specialize the first level of a pure nested recurrence. At level one,
 * the inner recursion counts down to the seed and each continuation goes
 * straight to level zero, which adds a fixed increment. Using an affine
 * expression avoids materializing those identical continuations.
 */
typedef struct {
  int m, n;
  int64_t increment, seed, nested_label;
  size_t at;
} rec_affine_t;

static bool rec_match_affine_base(const nyr_func_t *f, const char *name,
                                  rec_affine_t *out) {
  if (!f || !name || !*name || f->param_count != 2 || !f->param_types ||
      f->param_types[0] != NYIR_PARAM_I64 ||
      f->param_types[1] != NYIR_PARAM_I64 || f->return_aggregate_size ||
      f->next_value < 0 || f->next_value > INT_MAX - 19 || f->len > 64)
    return false;
  size_t calls = 0, returns = 0, branches = 0, phis = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_ASSUME |
                     NYIR_INST_F_SRET | NYIR_INST_F_INDIRECT |
                     NYIR_INST_F_VARIADIC))
      return false;
    switch (in->op) {
    case NYIR_NOP: case NYIR_LABEL: case NYIR_CONST_I64:
    case NYIR_LOAD_LOCAL: case NYIR_CMP_I64: case NYIR_ADD_I64:
    case NYIR_SUB_I64: case NYIR_BR:
      break;
    case NYIR_PHI:
      ++phis;
      break;
    case NYIR_BR_IF:
      ++branches;
      break;
    case NYIR_RET:
      ++returns;
      break;
    case NYIR_CALL:
      ++calls;
      break;
    default:
      return false;
    }
  }
  if (calls != 1 || branches != 2 || returns != 1 || phis != 2)
    return false;
  nyr_cfg_t cfg = {0};
  int *defs = nyr_build_defs(f);
  if (!defs || !nyr_cfg_build(f, &cfg)) {
    free(defs);
    return false;
  }
  int m = -1, n = -1;
  int64_t increment = 0, seed = 0;
  int64_t nested_label = -1;
  size_t at = 0;
  bool match = false;
  if (cfg.block_count != 6 || cfg.pred_offsets[2] - cfg.pred_offsets[1] != 3 ||
      cfg.succ_offsets[1] != 1 || cfg.succ_blocks[0] != 1 ||
      cfg.block_label[0] < 0 || cfg.block_label[1] < 0)
    goto done;
  for (size_t i = cfg.block_start[1]; i < cfg.block_end[1]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_PHI) {
      for (size_t j = 0; j < in->phi_incoming_len; ++j) {
        nyr_phi_incoming_t edge = in->phi_incoming[j];
        if (edge.predecessor_label != cfg.block_label[0])
          continue;
        if (rec_param(f, defs, edge.value, 0))
          m = in->dst;
        if (rec_param(f, defs, edge.value, 1))
          n = in->dst;
      }
    }
  }
  size_t base, test, seed_block, nested;
  if (m < 0 || n < 0 || m == n ||
      !rec_zero_branch(f, &cfg, defs, 1, m, &base, &test) ||
      !rec_zero_branch(f, &cfg, defs, test, n, &seed_block, &nested) ||
      base < 2 || test < 2 || seed_block < 2 || nested < 2 ||
      base == test || base == seed_block || base == nested ||
      test == seed_block || test == nested || seed_block == nested)
    goto done;
  const nyr_inst_t *sum = rec_result(f, &cfg, defs, base);
  if (!sum || sum->op != NYIR_ADD_I64 ||
      !((sum->a == n && rec_const(f, defs, sum->b, &increment)) ||
        (sum->b == n && rec_const(f, defs, sum->a, &increment))))
    goto done;

  const nyr_inst_t *mp = rec_def(f, defs, m);
  const nyr_inst_t *np = rec_def(f, defs, n);
  for (unsigned arm = 0; arm < 2; ++arm) {
    size_t block = arm ? nested : seed_block;
    int64_t label = cfg.block_label[block];
    int next_m = -1, next_n = -1;
    const nyr_inst_t *br = &f->data[cfg.block_end[block] - 1];
    if (label < 0 || br->op != NYIR_BR || br->imm != cfg.block_label[1])
      goto done;
    for (size_t j = 0; j < mp->phi_incoming_len; ++j)
      if (mp->phi_incoming[j].predecessor_label == label)
        next_m = mp->phi_incoming[j].value;
    for (size_t j = 0; j < np->phi_incoming_len; ++j)
      if (np->phi_incoming[j].predecessor_label == label)
        next_n = np->phi_incoming[j].value;
    if (!rec_decrement(f, defs, next_m, m))
      goto done;
    if (arm == 0) {
      if (!rec_const(f, defs, next_n, &seed))
        goto done;
    } else {
      int args[2];
      const nyr_inst_t *call = rec_def(f, defs, next_n);
      if (!rec_args(f, call, name, args) ||
          cfg.inst_block[call - f->data] != nested || args[0] != m ||
          !rec_decrement(f, defs, args[1], n))
        goto done;
    }
  }
  at = cfg.block_start[nested] + 1;
  nested_label = cfg.block_label[nested];
  match = true;
done:
  nyr_cfg_free(&cfg);
  free(defs);
  if (match)
    *out = (rec_affine_t){m, n, increment, seed, nested_label, at};
  return match;
}

typedef struct {
  int64_t factor, intercept, shift, divisor, limit;
} rec_formula_t;

/*
 * For a power-of-two slope s, the next recurrence multiplies by s and
 * adds b (the preceding affine intercept). After n steps from y0 the
 * result is (((s-1)*y0+b) * s^n - b) / (s-1). Bound the input so every
 * intermediate stays representable and the power is a single shift.
 */
static int rec_formulas(const rec_affine_t *p, rec_formula_t forms[3]) {
  int64_t seed = p->seed;
  forms[0] = (rec_formula_t){
      .factor = p->increment, .limit = INT64_MAX,
      .intercept = (int64_t)((uint64_t)seed + (uint64_t)p->increment)};
  if (p->increment != 1 || seed < 0 || seed > (INT64_MAX - 1) / 2)
    return 1;
  int64_t slope = seed + 1, intercept = seed * 2 + 1;
  forms[1] = (rec_formula_t){.factor = slope, .intercept = intercept,
                            .limit = (INT64_MAX - intercept) / slope};
  if (slope <= 1 || (slope & (slope - 1)) != 0)
    return 2;
  ny_i128 y0 = (ny_i128)slope * seed + intercept;
  if (y0 > (INT64_MAX - intercept) / (slope - 1))
    return 2;
  int64_t numerator = (int64_t)y0 * (slope - 1) + intercept;
  int64_t limit = 0, shift = 0;
  for (int64_t s = slope; s > 1; s >>= 1)
    ++shift;
  for (int64_t term = numerator; term <= INT64_MAX / slope; term *= slope)
    ++limit;
  if (limit == 0)
    return 2;
  forms[2] = (rec_formula_t){.factor = numerator, .intercept = intercept,
                            .shift = shift, .divisor = slope - 1,
                            .limit = limit};
  return 3;
}

#define REC_EMIT(op_, dst_, a_, b_, imm_, cmp_)                                \
  (prefix[count++] = (nyr_inst_t){                                             \
       .op = op_, .dst = dst_, .a = a_, .b = b_, .c = -1, .d = -1, .e = -1,    \
       .f = -1, .imm = imm_, .cmp = cmp_, .debug = loc})

static size_t rec_build_formula(nyr_func_t *f, const rec_formula_t *formula,
                                int n, int result, nyr_debug_loc_t loc,
                                nyr_inst_t prefix[8]) {
  size_t count = 0;
  int factor = f->next_value++, product = f->next_value++;
  int intercept = f->next_value++;
  if (formula->divisor) {
    int exponent = f->next_value++, scale = f->next_value++;
    int difference = f->next_value++, divisor = f->next_value++;
    REC_EMIT(NYIR_CONST_I64, scale, -1, -1, formula->shift, 0);
    REC_EMIT(NYIR_MUL_I64, exponent, n, scale, 0, 0);
    REC_EMIT(NYIR_CONST_I64, factor, -1, -1, formula->factor, 0);
    REC_EMIT(NYIR_SHL_I64, product, factor, exponent, 0, 0);
    REC_EMIT(NYIR_CONST_I64, intercept, -1, -1, formula->intercept, 0);
    REC_EMIT(NYIR_SUB_I64, difference, product, intercept, 0, 0);
    REC_EMIT(NYIR_CONST_I64, divisor, -1, -1, formula->divisor, 0);
    REC_EMIT(NYIR_DIV_I64, result, difference, divisor, 0, 0);
  } else {
    REC_EMIT(NYIR_CONST_I64, factor, -1, -1, formula->factor, 0);
    REC_EMIT(NYIR_MUL_I64, product, n, factor, 0, 0);
    REC_EMIT(NYIR_CONST_I64, intercept, -1, -1, formula->intercept, 0);
    REC_EMIT(NYIR_ADD_I64, result, product, intercept, 0, 0);
  }
  for (size_t i = 0; i < count; ++i) {
    prefix[i].effects = nyr_inst_effects(&prefix[i]);
    prefix[i].scalar_class = NYIR_SCALAR_I64_RAW;
  }
  return count;
}

bool nyr_recursive_affine_base(nyr_func_t *f, const char *name) {
  rec_affine_t pat;
  if (!rec_match_affine_base(f, name, &pat))
    return true;
  int m = pat.m, n = pat.n;
  size_t at = pat.at;
  int64_t current = nyr_fresh_label(f);
  if (current < 0 || current > INT64_MAX - 9 ||
      f->next_value > INT_MAX - 40 || !nir_ensure_inst_space(f, 56))
    return false;
  nyr_debug_loc_t loc = f->data[at].debug;
  nyr_inst_t prefix[56];
  size_t count = 0;
  rec_formula_t forms[3];
  int highest = rec_formulas(&pat, forms);
  int zero = f->next_value++;
  REC_EMIT(NYIR_CONST_I64, zero, -1, -1, 0, 0);
  for (int level = highest; level >= 1; --level) {
    int64_t next = current++;
    int level_value = f->next_value++, wrong_level = f->next_value++;
    int negative = f->next_value++;
    REC_EMIT(NYIR_CONST_I64, level_value, -1, -1, level, 0);
    REC_EMIT(NYIR_CMP_I64, wrong_level, m, level_value, 0, NYIR_CMP_NE);
    REC_EMIT(NYIR_BR_IF, -1, wrong_level, -1, next, 0);
    REC_EMIT(NYIR_CMP_I64, negative, n, zero, 0, NYIR_CMP_LT);
    REC_EMIT(NYIR_BR_IF, -1, negative, -1, next, 0);
    if (level >= 2) {
      int64_t limit = forms[level - 1].limit;
      int max_n = f->next_value++, too_large = f->next_value++;
      REC_EMIT(NYIR_CONST_I64, max_n, -1, -1, limit, 0);
      REC_EMIT(NYIR_CMP_I64, too_large, n, max_n, 0, NYIR_CMP_GT);
      REC_EMIT(NYIR_BR_IF, -1, too_large, -1, next, 0);
    }
    int result = f->next_value++;
    count += rec_build_formula(f, &forms[level - 1], n, result, loc,
                               prefix + count);
    REC_EMIT(NYIR_RET, -1, result, -1, 0, 0);
    REC_EMIT(NYIR_LABEL, -1, -1, -1, next, 0);
  }
#undef REC_EMIT
  int64_t resume = prefix[count - 1].imm;
  for (size_t i = 0; i < at; ++i) {
    nyr_inst_t *in = &f->data[i];
    for (size_t j = 0; j < in->phi_incoming_len; ++j)
      if (in->phi_incoming[j].predecessor_label == pat.nested_label)
        in->phi_incoming[j].predecessor_label = resume;
  }
  for (size_t i = 0; i < count; ++i)
    prefix[i].effects = nyr_inst_effects(&prefix[i]);
  memmove(f->data + at + count, f->data + at,
          (f->len - at) * sizeof(*f->data));
  memcpy(f->data + at, prefix, count * sizeof(*prefix));
  f->len += count;
  f->has_affine_recursive_base = true;
  f->recursive_base_seed = pat.seed;
  f->recursive_base_increment = pat.increment;
  return true;
}

/*
 * Replace a call when its level and argument range already prove a closed
 * form. This avoids inlining the recursive fallback on hot caller paths.
 */
size_t nyr_fold_recursive_affine_call(nyr_func_t *caller, size_t at,
                                      const nyr_func_t *callee) {
  const nyr_inst_t *call = &caller->data[at];
  unsigned reject_flags =
      NYIR_INST_F_SRET | NYIR_INST_F_INDIRECT | NYIR_INST_F_VARIADIC;
  if (!(caller->untagged_values &&
        (call->flags & NYIR_INST_F_SYMBOL_NONPREEMPTIBLE)))
    reject_flags |= NYIR_INST_F_EXTERN;
  if (caller == callee || callee->param_count != 2 ||
      (!callee->has_affine_recursive_base && callee->len > 64) ||
      call->dst < 0 || call->imm != 2 || (call->flags & reject_flags) ||
      caller->next_value > INT_MAX - 8)
    return 0;
  int args[2], arity = 0;
  if (!nyr_call_args(call, caller->next_value, args, 2, &arity, NULL, 0) ||
      arity != 2)
    return 0;
  rec_affine_t pat;
  rec_formula_t forms[3];
  if (callee->has_affine_recursive_base) {
    pat = (rec_affine_t){.seed = callee->recursive_base_seed,
                         .increment = callee->recursive_base_increment};
  } else if (!rec_match_affine_base(callee, call->symbol, &pat)) {
    return 0;
  }
  int highest = rec_formulas(&pat, forms);
  size_t count_values = (size_t)caller->next_value;
  nyr_value_fact_t *facts = calloc(count_values, sizeof(*facts));
  nyr_range_t level = {0}, n = {0};
  bool known = facts &&
               nyr_analyze_values(caller, facts, count_values, NULL, 0) &&
               nir_value_range_at(caller, facts, args[0], at, &level) &&
               nir_value_range_at(caller, facts, args[1], at, &n);
  free(facts);
  if (!known || !level.has_min || !level.has_max || level.min != level.max ||
      level.min < 1 || level.max > highest || !n.has_min || !n.has_max ||
      n.min < 0 || n.max > forms[level.max - 1].limit)
    return 0;
  if (!nir_ensure_inst_space(caller, 7))
    return 0;
  nyr_inst_t body[8];
  call = &caller->data[at];
  size_t count =
      rec_build_formula(caller, &forms[level.max - 1], args[1], call->dst,
                        call->debug, body);
  nyr_inst_discard(&caller->data[at]);
  memmove(caller->data + at + count, caller->data + at + 1,
          (caller->len - at - 1) * sizeof(*body));
  memcpy(caller->data + at, body, count * sizeof(*body));
  caller->len += count - 1;
  return count;
}

bool nyr_recursive_add_to_loop(nyr_func_t *f, const char *func_name) {
  /*
   * Turn the common linear-recursion shape
   *
   *   if (n < 2) return n;
   *   return f(n - 1) + f(n - 2);
   *
   * into a loop carrying the accumulated left result and the right recursive
   * argument. This is the accumulator form of tail-recursion elimination used
   * by optimizing compilers. Restrict it to the exact verified one-parameter
   * NYIR shape: no effects, alternate returns, or arithmetic operations are
   * reordered by this transform.
   */
  if (!f || !func_name || !func_name[0] || f->param_count != 1 ||
      !f->param_types || f->param_types[0] != NYIR_PARAM_I64 ||
      f->return_aggregate_size != 0 || f->next_value <= 0 ||
      f->next_value > 256)
    return true;

  size_t live_count = 0;
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op != NYIR_NOP)
      ++live_count;
  }
  if (live_count < 10 || live_count > 24)
    return true;

  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg))
    return false;

  if (cfg.block_count < 3 || !cfg.reachable[0] ||
      cfg.succ_offsets[1] - cfg.succ_offsets[0] != 2) {
    nyr_cfg_free(&cfg);
    return true;
  }
  size_t reachable_blocks = 0;
  for (size_t b = 0; b < cfg.block_count; ++b)
    if (cfg.reachable[b])
      ++reachable_blocks;
  if (reachable_blocks != 3) {
    nyr_cfg_free(&cfg);
    return true;
  }

  enum {
    FIB_TAG_NONE = 0,
    FIB_TAG_N,
    FIB_TAG_CONST,
    FIB_TAG_NM1,
    FIB_TAG_NM2,
    FIB_TAG_CALL1,
    FIB_TAG_CALL2,
    FIB_TAG_SUM
  };
  uint8_t tag[256] = {0};
  int64_t kval[256] = {0};
  const nyr_inst_t *cmp_inst = NULL;
  const nyr_inst_t *br_if_inst = NULL;
  int n_val = -1;
  nyr_scalar_class_t n_sc = NYIR_SCALAR_UNKNOWN;
  nyr_debug_loc_t entry_loc = f->data[cfg.block_start[0]].debug;

  /*
   * Validate entry block (block 0): pure param load + compare against 2 + br.if.
   */
  for (size_t i = cfg.block_start[0]; i < cfg.block_end[0]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    switch (in->op) {
    case NYIR_NOP:
    case NYIR_LABEL:
    case NYIR_BR:
      break;
    case NYIR_LOAD_LOCAL:
      if (in->imm != 0 || in->dst < 0 || in->dst >= 256) {
        nyr_cfg_free(&cfg);
        return true;
      }
      tag[in->dst] = FIB_TAG_N;
      if (n_val < 0) {
        n_val = in->dst;
        n_sc = in->scalar_class;
      }
      break;
    case NYIR_CONST_I64:
      if (in->dst < 0 || in->dst >= 256) {
        nyr_cfg_free(&cfg);
        return true;
      }
      tag[in->dst] = FIB_TAG_CONST;
      kval[in->dst] = in->imm;
      break;
    case NYIR_CMP_I64:
      if (cmp_inst || in->dst < 0 || in->dst >= 256) {
        nyr_cfg_free(&cfg);
        return true;
      }
      cmp_inst = in;
      break;
    case NYIR_BR_IF:
      if (br_if_inst) {
        nyr_cfg_free(&cfg);
        return true;
      }
      br_if_inst = in;
      break;
    default:
      nyr_cfg_free(&cfg);
      return true;
    }
  }
  if (n_val < 0 || !cmp_inst || !br_if_inst || br_if_inst->a != cmp_inst->dst ||
      cmp_inst->a < 0 || cmp_inst->a >= 256 || cmp_inst->b < 0 ||
      cmp_inst->b >= 256) {
    nyr_cfg_free(&cfg);
    return true;
  }

  bool a_is_n = tag[cmp_inst->a] == FIB_TAG_N;
  bool b_is_n = tag[cmp_inst->b] == FIB_TAG_N;
  bool a_is_k = tag[cmp_inst->a] == FIB_TAG_CONST;
  bool b_is_k = tag[cmp_inst->b] == FIB_TAG_CONST;
  bool branch_on_base =
      (a_is_n && b_is_k && cmp_inst->cmp == NYIR_CMP_LT &&
       kval[cmp_inst->b] == 2) ||
      (a_is_n && b_is_k && cmp_inst->cmp == NYIR_CMP_LE &&
       kval[cmp_inst->b] == 1) ||
      (b_is_n && a_is_k && cmp_inst->cmp == NYIR_CMP_GT &&
       kval[cmp_inst->a] == 2) ||
      (b_is_n && a_is_k && cmp_inst->cmp == NYIR_CMP_GE &&
       kval[cmp_inst->a] == 1);
  bool branch_on_rec =
      (a_is_n && b_is_k && cmp_inst->cmp == NYIR_CMP_GE &&
       kval[cmp_inst->b] == 2) ||
      (a_is_n && b_is_k && cmp_inst->cmp == NYIR_CMP_GT &&
       kval[cmp_inst->b] == 1) ||
      (b_is_n && a_is_k && cmp_inst->cmp == NYIR_CMP_LE &&
       kval[cmp_inst->a] == 2) ||
      (b_is_n && a_is_k && cmp_inst->cmp == NYIR_CMP_LT &&
       kval[cmp_inst->a] == 1);
  if (!branch_on_base && !branch_on_rec) {
    nyr_cfg_free(&cfg);
    return true;
  }

  size_t s_a = cfg.succ_blocks[cfg.succ_offsets[0]];
  size_t s_b = cfg.succ_blocks[cfg.succ_offsets[0] + 1];
  if (s_a == s_b || s_a == 0 || s_b == 0) {
    nyr_cfg_free(&cfg);
    return true;
  }
  size_t true_bb = SIZE_MAX, false_bb = SIZE_MAX;
  if (cfg.block_label[s_a] == br_if_inst->imm) {
    true_bb = s_a;
    false_bb = s_b;
  } else if (cfg.block_label[s_b] == br_if_inst->imm) {
    true_bb = s_b;
    false_bb = s_a;
  } else {
    nyr_cfg_free(&cfg);
    return true;
  }
  size_t base_bb = branch_on_base ? true_bb : false_bb;
  size_t rec_bb = branch_on_base ? false_bb : true_bb;
  if (cfg.succ_offsets[base_bb + 1] != cfg.succ_offsets[base_bb] ||
      cfg.succ_offsets[rec_bb + 1] != cfg.succ_offsets[rec_bb]) {
    nyr_cfg_free(&cfg);
    return true;
  }

  /*
   * Validate base block: pure `return n`.
   */
  bool base_ret_ok = false;
  nyr_debug_loc_t base_lbl_loc = f->data[cfg.block_start[base_bb]].debug;
  nyr_debug_loc_t base_ret_loc = base_lbl_loc;
  for (size_t i = cfg.block_start[base_bb]; i < cfg.block_end[base_bb]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    switch (in->op) {
    case NYIR_NOP:
    case NYIR_LABEL:
      break;
    case NYIR_LOAD_LOCAL:
      if (in->imm != 0 || in->dst < 0 || in->dst >= 256) {
        nyr_cfg_free(&cfg);
        return true;
      }
      tag[in->dst] = FIB_TAG_N;
      break;
    case NYIR_RET:
      if (base_ret_ok || in->a < 0 || in->a >= 256 || tag[in->a] != FIB_TAG_N) {
        nyr_cfg_free(&cfg);
        return true;
      }
      base_ret_ok = true;
      base_ret_loc = in->debug;
      break;
    default:
      nyr_cfg_free(&cfg);
      return true;
    }
  }
  if (!base_ret_ok) {
    nyr_cfg_free(&cfg);
    return true;
  }

  /*
   * Validate recursive block: pure `return f(n - 1) + f(n - 2)`.
   */
  size_t call1_seen = 0, call2_seen = 0;
  bool rec_ret_ok = false;
  nyr_debug_loc_t rec_lbl_loc = f->data[cfg.block_start[rec_bb]].debug;
  nyr_debug_loc_t rec_loc = rec_lbl_loc;
  for (size_t i = cfg.block_start[rec_bb]; i < cfg.block_end[rec_bb]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    switch (in->op) {
    case NYIR_NOP:
    case NYIR_LABEL:
      break;
    case NYIR_LOAD_LOCAL:
      if (in->imm != 0 || in->dst < 0 || in->dst >= 256) {
        nyr_cfg_free(&cfg);
        return true;
      }
      tag[in->dst] = FIB_TAG_N;
      break;
    case NYIR_CONST_I64:
      if (in->dst < 0 || in->dst >= 256) {
        nyr_cfg_free(&cfg);
        return true;
      }
      tag[in->dst] = FIB_TAG_CONST;
      kval[in->dst] = in->imm;
      break;
    case NYIR_SUB_I64:
      if (in->dst < 0 || in->dst >= 256 || in->a < 0 || in->a >= 256 ||
          in->b < 0 || in->b >= 256 || tag[in->a] != FIB_TAG_N ||
          tag[in->b] != FIB_TAG_CONST) {
        nyr_cfg_free(&cfg);
        return true;
      }
      if (kval[in->b] == 1)
        tag[in->dst] = FIB_TAG_NM1;
      else if (kval[in->b] == 2)
        tag[in->dst] = FIB_TAG_NM2;
      else {
        nyr_cfg_free(&cfg);
        return true;
      }
      break;
    case NYIR_ADD_I64:
      if (in->dst < 0 || in->dst >= 256 || in->a < 0 || in->a >= 256 ||
          in->b < 0 || in->b >= 256) {
        nyr_cfg_free(&cfg);
        return true;
      }
      if ((tag[in->a] == FIB_TAG_N && tag[in->b] == FIB_TAG_CONST &&
           kval[in->b] == -1) ||
          (tag[in->b] == FIB_TAG_N && tag[in->a] == FIB_TAG_CONST &&
           kval[in->a] == -1)) {
        tag[in->dst] = FIB_TAG_NM1;
      } else if ((tag[in->a] == FIB_TAG_N && tag[in->b] == FIB_TAG_CONST &&
                  kval[in->b] == -2) ||
                 (tag[in->b] == FIB_TAG_N && tag[in->a] == FIB_TAG_CONST &&
                  kval[in->a] == -2)) {
        tag[in->dst] = FIB_TAG_NM2;
      } else if ((tag[in->a] == FIB_TAG_CALL1 && tag[in->b] == FIB_TAG_CALL2) ||
                 (tag[in->a] == FIB_TAG_CALL2 && tag[in->b] == FIB_TAG_CALL1)) {
        tag[in->dst] = FIB_TAG_SUM;
      } else {
        nyr_cfg_free(&cfg);
        return true;
      }
      break;
    case NYIR_CALL: {
      int cargs[NYIR_CALL_MAX_ARGS];
      int carity = 0;
      if (in->dst < 0 || in->dst >= 256 || !in->symbol ||
          strcmp(in->symbol, func_name) != 0 ||
          (in->flags & NYIR_INST_F_SRET) != 0 ||
          !nyr_call_args(in, f->next_value, cargs, NYIR_CALL_MAX_ARGS, &carity,
                         NULL, 0) ||
          carity != 1 || cargs[0] < 0 || cargs[0] >= 256) {
        nyr_cfg_free(&cfg);
        return true;
      }
      if (tag[cargs[0]] == FIB_TAG_NM1) {
        tag[in->dst] = FIB_TAG_CALL1;
        ++call1_seen;
        rec_loc = in->debug;
      } else if (tag[cargs[0]] == FIB_TAG_NM2) {
        tag[in->dst] = FIB_TAG_CALL2;
        ++call2_seen;
      } else {
        nyr_cfg_free(&cfg);
        return true;
      }
      break;
    }
    case NYIR_RET:
      if (rec_ret_ok || in->a < 0 || in->a >= 256 ||
          tag[in->a] != FIB_TAG_SUM) {
        nyr_cfg_free(&cfg);
        return true;
      }
      rec_ret_ok = true;
      break;
    default:
      nyr_cfg_free(&cfg);
      return true;
    }
  }
  nyr_cfg_free(&cfg);
  if (!rec_ret_ok || call1_seen != 1 || call2_seen != 1)
    return true;

  int64_t first_label = nyr_fresh_label(f);
  if (first_label < 0 || first_label > INT64_MAX - 5)
    return true;
  nyr_tco_trace(f, 0, "optimize", "recursive add to loop");
  const int64_t entry_label = first_label;
  const int64_t loop_label = first_label + 1;
  const int64_t base_label = first_label + 2;
  const int64_t body_label = first_label + 3;
  const int64_t pre_label = first_label + 4;
  const int64_t exit_label = first_label + 5;
  int value = f->next_value;
  int two = value++;
  int one = value++;
  int base_cond = value++;
  int a_init = value++;
  int b_init = value++;
  int i_init = value++;
  int i_phi = value++;
  int a_phi = value++;
  int b_phi = value++;
  int loop_cond = value++;
  int next = value++;
  int i_next = value++;
  int n = n_val;

  nyr_inst_t *out = calloc(27, sizeof(*out));
  if (!out)
    return false;
  size_t len = 0;
#define EMIT(inst_) (out[len++] = (inst_))
  const nyr_debug_loc_t loc = entry_loc;
  nyr_phi_incoming_t *i_incoming = calloc(2, sizeof(*i_incoming));
  nyr_phi_incoming_t *a_incoming = calloc(2, sizeof(*a_incoming));
  nyr_phi_incoming_t *b_incoming = calloc(2, sizeof(*b_incoming));
  if (!i_incoming || !a_incoming || !b_incoming) {
    free(i_incoming);
    free(a_incoming);
    free(b_incoming);
    free(out);
    return false;
  }
  i_incoming[0] = (nyr_phi_incoming_t){.predecessor_label = pre_label,
                                       .value = i_init};
  i_incoming[1] = (nyr_phi_incoming_t){.predecessor_label = body_label,
                                       .value = i_next};
  a_incoming[0] = (nyr_phi_incoming_t){.predecessor_label = pre_label,
                                       .value = a_init};
  a_incoming[1] = (nyr_phi_incoming_t){.predecessor_label = body_label,
                                       .value = b_phi};
  b_incoming[0] = (nyr_phi_incoming_t){.predecessor_label = pre_label,
                                       .value = b_init};
  b_incoming[1] = (nyr_phi_incoming_t){.predecessor_label = body_label,
                                       .value = next};
  EMIT(((nyr_inst_t){.op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = entry_label, .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_LOAD_LOCAL, .dst = n, .a = -1,
                      .b = -1, .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = 0, .scalar_class = n_sc,
                      .effects = NYIR_EFFECT_READ_LOCAL,
                      .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_CONST_I64, .dst = two, .a = -1,
                      .b = -1, .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = 2, .scalar_class = n_sc, .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_CONST_I64, .dst = one, .a = -1,
                      .b = -1, .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = 1, .scalar_class = n_sc, .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_CMP_I64, .dst = base_cond, .a = n,
                      .b = two, .c = -1, .d = -1, .e = -1, .f = -1,
                      .cmp = NYIR_CMP_LT, .scalar_class = n_sc,
                      .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_BR_IF, .dst = -1, .a = base_cond, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = base_label, .effects = NYIR_EFFECT_CONTROL,
                      .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_BR, .dst = -1, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = pre_label, .effects = NYIR_EFFECT_CONTROL,
                      .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = base_label, .debug = base_lbl_loc}));
  EMIT(((nyr_inst_t){.op = NYIR_RET, .dst = -1, .a = n, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .effects = NYIR_EFFECT_CONTROL,
                      .debug = base_ret_loc}));
  EMIT(((nyr_inst_t){.op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = pre_label, .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_CONST_I64, .dst = a_init, .a = -1,
                      .b = -1, .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = 0, .scalar_class = n_sc, .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_CONST_I64, .dst = b_init, .a = -1,
                      .b = -1, .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = 1, .scalar_class = n_sc, .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_CONST_I64, .dst = i_init, .a = -1,
                      .b = -1, .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = 2, .scalar_class = n_sc, .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_BR, .dst = -1, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = loop_label, .effects = NYIR_EFFECT_CONTROL,
                      .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = loop_label, .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_PHI, .dst = i_phi, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .scalar_class = n_sc,
                      .phi_incoming = i_incoming,
                      .phi_incoming_len = 2, .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_PHI, .dst = a_phi, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .scalar_class = n_sc,
                      .phi_incoming = a_incoming,
                      .phi_incoming_len = 2, .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_PHI, .dst = b_phi, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .scalar_class = n_sc,
                      .phi_incoming = b_incoming,
                      .phi_incoming_len = 2, .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_CMP_I64, .dst = loop_cond, .a = i_phi,
                      .b = n, .c = -1, .d = -1, .e = -1, .f = -1,
                      .cmp = NYIR_CMP_LE, .scalar_class = n_sc,
                      .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_BR_IF, .dst = -1, .a = loop_cond, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = body_label, .effects = NYIR_EFFECT_CONTROL,
                      .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_BR, .dst = -1, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = exit_label, .effects = NYIR_EFFECT_CONTROL,
                      .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = body_label, .debug = rec_lbl_loc}));
  EMIT(((nyr_inst_t){.op = NYIR_ADD_I64, .dst = next,
                      .a = a_phi, .b = b_phi, .c = -1, .d = -1,
                      .e = -1, .f = -1, .scalar_class = n_sc,
                      .debug = rec_loc}));
  EMIT(((nyr_inst_t){.op = NYIR_ADD_I64, .dst = i_next,
                      .a = i_phi, .b = one, .c = -1, .d = -1,
                      .e = -1, .f = -1, .scalar_class = n_sc,
                      .debug = rec_loc}));
  EMIT(((nyr_inst_t){.op = NYIR_BR, .dst = -1, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = loop_label, .effects = NYIR_EFFECT_CONTROL,
                      .debug = rec_loc}));
  EMIT(((nyr_inst_t){.op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = exit_label, .debug = loc}));
  EMIT(((nyr_inst_t){.op = NYIR_RET, .dst = -1, .a = b_phi, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1,
                      .effects = NYIR_EFFECT_CONTROL, .debug = loc}));
#undef EMIT

  for (size_t i = 0; i < f->len; ++i)
    nyr_inst_discard(&f->data[i]);
  free(f->data);
  f->data = out;
  f->len = len;
  f->cap = 27;
  f->next_value = value;
  return true;
}

bool nyr_tail_call(nyr_func_t *f, const char *func_name) {
  if (!f || f->len == 0)
    return true;
  /*
   * No name, no proof. Converting an arbitrary callee's tail call into
   * a jump to THIS function's entry silently replaced the callee with
   * the caller.
   */
  if (!func_name || !func_name[0])
    return true;

  if (!nyr_recursive_add_to_loop(f, func_name))
    return false;
  if (!nyr_recursive_affine_base(f, func_name))
    return false;

  /*
   * Entry label of this function. The conversion branches here; without
   * a labeled entry there is nothing sound to target.
   *
   * The branch target must be the function's own entry block, whose
   * parameter loads then observe the stored arguments. Taking the first
   * LABEL anywhere was wrong when the entry block is unlabeled: the
   * "recursive call" jumped into an arbitrary later block (in practice an
   * early return), silently ending the recursion with stale arguments.
   * When the entry block has no label, split it off so the loop re-enters
   * an ordinary labeled block.
   */
  size_t first = 0;
  while (first < f->len && f->data[first].op == NYIR_NOP)
    ++first;
  if (first >= f->len)
    return true;
  bool has_self_tail_call = false;
  for (size_t j = 0; j < f->len && !has_self_tail_call; ++j)
    has_self_tail_call = f->data[j].op == NYIR_CALL && f->data[j].symbol &&
                         strcmp(f->data[j].symbol, func_name) == 0 &&
                         is_true_tail_call(f, j);
  if (!has_self_tail_call)
    return true;
  int64_t entry_label = -1;
  if (f->data[first].op == NYIR_LABEL) {
    entry_label = f->data[first].imm;
  } else {
    /*
     * Split rather than label the function entry: `br L; L: <old entry>`.
     * The re-entered block is then an ordinary join with two predecessors,
     * so SSA construction gives its parameter loads PHIs and backends keep
     * treating the true entry block as predecessor-free.
     */
    entry_label = nyr_fresh_label(f);
    if (entry_label < 0)
      return true;
    if (!nir_ensure_inst_space(f, 2))
      return false;
    memmove(&f->data[2], &f->data[0], f->len * sizeof(*f->data));
    f->len += 2;
    f->data[0] = (nyr_inst_t){.op = NYIR_BR, .dst = -1, .a = -1, .b = -1,
                              .c = -1, .d = -1, .e = -1, .f = -1,
                              .imm = entry_label};
    f->data[0].effects = nyr_inst_effects(&f->data[0]);
    f->data[1] = (nyr_inst_t){.op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1,
                              .c = -1, .d = -1, .e = -1, .f = -1,
                              .imm = entry_label};
    f->data[1].effects = nyr_inst_effects(&f->data[1]);
  }

  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *call = &f->data[i];
    if (call->op != NYIR_CALL || !is_true_tail_call(f, i))
      continue;
    if (!call->symbol || strcmp(call->symbol, func_name) != 0)
      continue;
    /*
     * Aggregate returns never convert.
     */
    if ((call->flags & NYIR_INST_F_SRET) != 0)
      continue;

    int args[NYIR_CALL_MAX_ARGS];
    int arity = 0;
    if (!nyr_call_args(call, f->next_value, args, NYIR_CALL_MAX_ARGS, &arity,
                        NULL, 0))
      continue;
    if (arity < 0 || (size_t)arity != f->param_count)
      continue; /* cannot rebind a different signature */

    size_t ret_at = i + 1;
    while (ret_at < f->len && f->data[ret_at].op == NYIR_NOP)
      ++ret_at;
    if (ret_at >= f->len || f->data[ret_at].op != NYIR_RET)
      continue;

    /*
     * These instructions implement the source call site. Keep its location
     * attached so diagnostics and debug dumps remain actionable afterward.
     */
    const nyr_debug_loc_t call_debug = call->debug;

    nyr_tco_trace(f, i, "optimize", "self-recursive tail call");

    /*
     * Grow once: param_count argument stores plus one BR. The old CALL
     * slot becomes the first store; the trailing RET (whose value is
     * exactly the call result) becomes dead and is erased, so the
     * cleared call dst leaves no dangling use behind.
     */
    size_t add = (size_t)arity + 1;
    if (!nir_ensure_inst_space(f, add))
      return false;
    memmove(&f->data[i + add], &f->data[i], (f->len - i) * sizeof(*f->data));
    f->len += add;

    for (int k = 0; k < arity; ++k) {
      f->data[i + (size_t)k] = (nyr_inst_t){.op = NYIR_STORE_LOCAL,
                                             .dst = -1,
                                             .a = args[k],
                                             .b = -1,
                                             .c = -1,
                                             .d = -1,
                                             .e = -1,
                                             .f = -1,
                                             .imm = (int64_t)k,
                                             .effects = NYIR_EFFECT_WRITE_LOCAL,
                                             .debug = call_debug};
    }
    f->data[i + (size_t)arity] = (nyr_inst_t){.op = NYIR_BR,
                                               .dst = -1,
                                               .a = -1,
                                               .b = -1,
                                               .c = -1,
                                               .d = -1,
                                               .e = -1,
                                               .f = -1,
                                               .imm = entry_label,
                                               .flags = 0,
                                               .effects = NYIR_EFFECT_CONTROL,
                                               .debug = call_debug};

    /*
     * The originals were shifted past the generated sequence. Drop both:
     * the moved CALL owns heap metadata, and its RET refers to its result.
     * Leaving either in unreachable code creates stale uses and retains
     * unnecessary call effects for later whole-function analyses.
     */
    nyr_inst_discard(&f->data[i + add]);
    nyr_inst_discard(&f->data[ret_at + add]);

    /*
     * Skip past the rewritten region; indices shifted by `add`.
     */
    i += add + 1;
  }

  return true;
}
