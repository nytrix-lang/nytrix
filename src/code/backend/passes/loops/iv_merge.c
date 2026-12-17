/*
 * Merge induction variables that advance in lockstep.
 *
 * Strength reduction gives every address stream of a loop its own induction
 * variable: `buf[i]`, `buf[i + 1]`, `buf[i + 2]` become three PHIs stepping
 * by the same constant. For two header PHIs
 *
 *   p1 = phi(preheader: i1, latch: p1 + c)
 *   p2 = phi(preheader: i2, latch: p2 + c)
 *
 * p2 == p1 + (i2 - i1) at every point the loop can observe, exactly, under
 * wrapping i64 arithmetic. Each use of p2 is rewritten to p1:
 *
 *   - `B + p2` with B loop-invariant becomes `B' + p1`, with B' = B + D
 *     computed once in the preheader (a new address base, no per-iteration
 *     work);
 *   - any other use reads t = p1 + D, defined after the header PHIs. When D
 *     is a constant the encoder folds it into the addressing displacement.
 *
 * p2 and its latch increment then die. That removes one register and one add
 * per merged stream per iteration (cmov-sort, revcomp lane loops).
 *
 * Legality: one outside predecessor (a preheader) and one latch; every PHI
 * involved has exactly those two incomings; the increment is ADD_I64 by a
 * constant and feeds only its own PHI. Each loop is rewritten on a clone and
 * kept only if the verifier accepts it. NYTRIX_NO_IV_MERGE=1 disables it.
 */
#include "base/debug.h"
#include "code/backend/passes/util.h"
#include <limits.h>
#include <stdlib.h>
#include <string.h>

enum { IVM_MAX_ROUNDS = 16, IVM_MAX_PHIS = 32, IVM_MAX_BASES = 32 };

static bool ivm_scaled_enabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *e = getenv("NYTRIX_NO_IV_MERGE_SCALED");
    disabled = (e && e[0] && e[0] != '0') ? 1 : 0;
  }
  return !disabled;
}

/*
 * Constant offsets stay displacements. Unrolled loops address neighbours
 * through invariant bases B_k = B0 + C_k (C_k constant), one per unrolled
 * access, and the rewrite below kept each B_k: sssp's four edges over two
 * arrays held eight base registers and spilled the last one every iteration
 * (2.80 ms; 2.28 ms with iv_merge off). When B_k = B0 + C_k with a 32-bit
 * C_k, the use becomes (B0 + idx) + C_k: the streams of one array share
 * B0 + idx after GVN and the encoder folds C_k into the displacement, which
 * is LLVM's [B0 + i*s + 8k]. NYTRIX_NO_IV_MERGE_DISP=1 keeps the B_k bases.
 */
static bool ivm_disp_enabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *e = getenv("NYTRIX_NO_IV_MERGE_DISP");
    disabled = (e && e[0] && e[0] != '0') ? 1 : 0;
  }
  return !disabled;
}

/*
 * Register-pressure gate for the displacement rewrite: the number of
 * distinct invariant `B + constant` bases the loop's address adds read.
 */
static size_t ivm_b0_streams(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             const int *defs, const bool *member, int defs_count,
                             int b0);

typedef struct {
  size_t at; /* phi instruction index */
  int phi;
  int init;
  int next;
  size_t next_at;
  int64_t step;
} ivm_iv_t;

typedef struct {
  size_t at;
  nyr_inst_t inst;
} ivm_insert_t;

static bool ivm_const(const nyr_func_t *f, const int *defs, int defs_count, int v,
                      int64_t *out) {
  for (int depth = 0; depth < 16 && v >= 0 && v < defs_count; ++depth) {
    int at = defs[v];
    if (at < 0)
      return false;
    const nyr_inst_t *d = &f->data[at];
    if (d->op == NYIR_CONST_I64) {
      *out = d->imm;
      return true;
    }
    if (d->op != NYIR_COPY || d->a < 0)
      return false;
    v = d->a;
  }
  return false;
}

/*
 * Number of operand uses of v across the function (PHI incomings included).
 */
static size_t ivm_use_count(const nyr_func_t *f, int v) {
  size_t n = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_NOP)
      continue;
    const int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (int s = 0; s < 6; ++s)
      n += ops[s] == v;
    for (size_t k = 0; k < in->extra_args_len; ++k)
      n += in->extra_args[k] == v;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      n += in->phi_incoming[k].value == v;
  }
  return n;
}

static bool ivm_invariant(const nyr_cfg_t *cfg, const int *defs,
                          const bool *member, int defs_count, int v) {
  /*
   * Staged insertions have fresh SSA IDs, but defs describes the old CFG.
   */
  if (v < 0 || v >= defs_count)
    return false;
  if (defs[v] < 0)
    return true; /* parameter / entry value */
  return !member[cfg->inst_block[(size_t)defs[v]]];
}

/*
 * Every use of p2 (other than its own PHI and increment) is `B + p2` with a
 * loop-invariant B inside the loop.
 */
static bool ivm_all_rebaseable(const nyr_func_t *f, const nyr_cfg_t *cfg,
                               const int *defs, const bool *member, int defs_count,
                               const ivm_iv_t *p2) {
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_NOP || i == p2->at || i == p2->next_at)
      continue;
    bool uses = in->c == p2->phi || in->d == p2->phi || in->e == p2->phi ||
                in->f == p2->phi;
    for (size_t k = 0; !uses && k < in->extra_args_len; ++k)
      uses = in->extra_args[k] == p2->phi;
    for (size_t k = 0; !uses && k < in->phi_incoming_len; ++k)
      uses = in->phi_incoming[k].value == p2->phi;
    if (uses)
      return false;
    if (in->a != p2->phi && in->b != p2->phi)
      continue;
    if (in->op != NYIR_ADD_I64 || in->a == in->b || in->extra_args_len ||
        !member[cfg->inst_block[i]])
      return false;
    int other = in->a == p2->phi ? in->b : in->a;
    if (!ivm_invariant(cfg, defs, member, defs_count, other))
      return false;
  }
  return true;
}

/*
 * Decompose `v = scale * root + offset` (mod 2^64) through small integer
 * arithmetic chains so scaled loop inits like `(i << 3)` vs `i - 1` resolve to
 * a constant offset instead of per-outer-iteration materialization.
 */
static bool ivm_linear_of(const nyr_func_t *f, const int *defs, int defs_count, int v,
                          int *root_out, int64_t *scale_out,
                          int64_t *off_out) {
  int cur = v;
  int64_t scale = 1;
  int64_t off = 0;
  for (int depth = 0; depth < 8 && cur >= 0 && cur < defs_count; ++depth) {
    int at = defs[cur];
    if (at < 0)
      break;
    const nyr_inst_t *d = &f->data[at];
    int64_t c = 0;
    if (d->op == NYIR_COPY && d->a >= 0) {
      cur = d->a;
      continue;
    }
    if (d->op == NYIR_ADD_I64 && d->a >= 0 && d->b >= 0) {
      if (ivm_const(f, defs, defs_count, d->b, &c)) {
        off = (int64_t)((uint64_t)off + (uint64_t)scale * (uint64_t)c);
        cur = d->a;
        continue;
      }
      if (ivm_const(f, defs, defs_count, d->a, &c)) {
        off = (int64_t)((uint64_t)off + (uint64_t)scale * (uint64_t)c);
        cur = d->b;
        continue;
      }
    } else if (d->op == NYIR_SUB_I64 && d->a >= 0 && d->b >= 0 &&
               ivm_const(f, defs, defs_count, d->b, &c)) {
      off = (int64_t)((uint64_t)off - (uint64_t)scale * (uint64_t)c);
      cur = d->a;
      continue;
    } else if (d->op == NYIR_SHL_I64 && d->a >= 0 &&
               ivm_const(f, defs, defs_count, d->b, &c) && c >= 0 && c <= 62) {
      scale = (int64_t)((uint64_t)scale * (UINT64_C(1) << (unsigned)c));
      cur = d->a;
      continue;
    } else if (d->op == NYIR_MUL_I64 && d->a >= 0 && d->b >= 0) {
      if (ivm_const(f, defs, defs_count, d->b, &c)) {
        scale = (int64_t)((uint64_t)scale * (uint64_t)c);
        cur = d->a;
        continue;
      }
      if (ivm_const(f, defs, defs_count, d->a, &c)) {
        scale = (int64_t)((uint64_t)scale * (uint64_t)c);
        cur = d->b;
        continue;
      }
    }
    break;
  }
  *root_out = cur;
  *scale_out = scale;
  *off_out = off;
  return cur >= 0 && cur < defs_count;
}

static bool ivm_init_diff(const nyr_func_t *f, const int *defs, int defs_count, int init1,
                          int64_t scale, int init2, int64_t *diff_out) {
  int64_t c1 = 0, c2 = 0;
  if (ivm_const(f, defs, defs_count, init1, &c1) && ivm_const(f, defs, defs_count, init2, &c2)) {
    *diff_out = (int64_t)((uint64_t)c2 - (uint64_t)scale * (uint64_t)c1);
    return true;
  }
  int r1 = -1, r2 = -1;
  int64_t s1 = 0, s2 = 0, o1 = 0, o2 = 0;
  if (ivm_linear_of(f, defs, defs_count, init1, &r1, &s1, &o1) &&
      ivm_linear_of(f, defs, defs_count, init2, &r2, &s2, &o2) && r1 == r2 &&
      (uint64_t)s2 == (uint64_t)scale * (uint64_t)s1) {
    *diff_out = (int64_t)((uint64_t)o2 - (uint64_t)scale * (uint64_t)o1);
    return true;
  }
  return false;
}

/*
 * Collect the merge-eligible header PHIs of one loop.
 */
static size_t ivm_collect(const nyr_func_t *f, const nyr_cfg_t *cfg,
                          const int *defs, const bool *member, size_t header,
                          int64_t pre_label, int64_t latch_label,
                          ivm_iv_t *out) {
  size_t n = 0;
  int defs_count=f->next_value;
  bool allow_sub = ivm_scaled_enabled();
  for (size_t i = cfg->block_start[header];
       i < cfg->block_end[header] && n < IVM_MAX_PHIS; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL || in->op == NYIR_NOP)
      continue;
    if (in->op != NYIR_PHI)
      break;
    if (in->dst < 0 || in->phi_incoming_len != 2)
      continue;
    int init = -1, next = -1;
    for (size_t k = 0; k < 2; ++k) {
      if (in->phi_incoming[k].predecessor_label == pre_label)
        init = in->phi_incoming[k].value;
      else if (in->phi_incoming[k].predecessor_label == latch_label)
        next = in->phi_incoming[k].value;
    }
    if (init < 0 || next < 0 || next >= f->next_value || defs[next] < 0)
      continue;
    const nyr_inst_t *inc = &f->data[defs[next]];
    if ((inc->op != NYIR_ADD_I64 &&
         !(allow_sub && inc->op == NYIR_SUB_I64)) ||
        !member[cfg->inst_block[defs[next]]] || inc->extra_args_len)
      continue;
    int64_t step = 0;
    if (inc->op == NYIR_ADD_I64) {
      int other = inc->a == in->dst ? inc->b : inc->b == in->dst ? inc->a : -2;
      if (other == -2 || other == in->dst || !ivm_const(f, defs, defs_count, other, &step))
        continue;
    } else {
      if (inc->a != in->dst || inc->b == in->dst ||
          !ivm_const(f, defs, defs_count, inc->b, &step) || step == INT64_MIN)
        continue;
      step = -step;
    }
    out[n++] = (ivm_iv_t){.at = i,
                          .phi = in->dst,
                          .init = init,
                          .next = next,
                          .next_at = (size_t)defs[next],
                          .step = step};
  }
  return n;
}

/*
 * Two private control IVs converging from 0 and H can use one signed
 * countdown: (lo < hi) iff (distance > 0). For H <= 0 the body is
 * never entered. For H > 0, distance decreases by two until 0 or -1;
 * neither original IV nor the replacement can overflow. Do not apply
 * when either original value (including the backedge value) is observed
 * anywhere else. This is a control-IV rewrite, not a memory transformation.
 */
static bool ivm_control_raw(const nyr_inst_t *in) {
  return (in->scalar_class == NYIR_SCALAR_UNKNOWN ||
          in->scalar_class == NYIR_SCALAR_I64_RAW) &&
         !(in->flags & (NYIR_INST_F_NARROW32 | NYIR_INST_F_CONSTANT_TIME |
                        NYIR_INST_F_ASSUME)) && !nyr_effective_effects(in);
}

static int ivm_converging_control(nyr_func_t *f, const nyr_cfg_t *cfg,
                                  const int *defs, const bool *member,
                                  size_t header, size_t pre,
                                  const ivm_iv_t *ivs, size_t n,
                                  int64_t latch_label) {
  size_t end = nyr_block_last_non_nop(f, cfg, header), target, latch;
  if (end <= cfg->block_start[header] ||
      f->data[end - 1].op != NYIR_BR_IF ||
      !nyr_cfg_block_for_label(cfg, f->data[end - 1].imm, &target) ||
      !member[target] || !nyr_cfg_block_for_label(cfg, latch_label, &latch) ||
      cfg->succ_offsets[header + 1] - cfg->succ_offsets[header] != 2 ||
      cfg->succ_offsets[pre + 1] - cfg->succ_offsets[pre] != 1)
    return 0;
  for (size_t e = cfg->succ_offsets[header]; e < cfg->succ_offsets[header + 1]; ++e)
    if (cfg->succ_blocks[e] != target && member[cfg->succ_blocks[e]])
      return 0;
  int cond = f->data[end - 1].a;
  if (cond < 0 || cond >= f->next_value || defs[cond] < 0)
    return 0;
  size_t cmp_at = (size_t)defs[cond];
  nyr_inst_t *cmp = &f->data[cmp_at];
  if (cfg->inst_block[cmp_at] != header || cmp->op != NYIR_CMP_I64 ||
      !ivm_control_raw(cmp) || ivm_use_count(f, cond) != 1 ||
      (cmp->cmp != NYIR_CMP_LT && cmp->cmp != NYIR_CMP_GT))
    return 0;
  int lo = cmp->cmp == NYIR_CMP_LT ? cmp->a : cmp->b;
  int hi = cmp->cmp == NYIR_CMP_LT ? cmp->b : cmp->a;
  const ivm_iv_t *up = NULL, *down = NULL;
  for (size_t i = 0; i < n; ++i) {
    if (ivs[i].phi == lo && ivs[i].step == 1) up = &ivs[i];
    if (ivs[i].phi == hi && ivs[i].step == -1) down = &ivs[i];
  }
  if (!up || !down || up->init < 0 || up->init >= f->next_value ||
      defs[up->init] < 0 || cfg->inst_block[up->next_at] != latch ||
      cfg->inst_block[down->next_at] != latch ||
      ivm_use_count(f, lo) != 2 || ivm_use_count(f, hi) != 2 ||
      ivm_use_count(f, up->next) != 1 || ivm_use_count(f, down->next) != 1)
    return 0;
  const nyr_inst_t *zero = &f->data[defs[up->init]];
  if (zero->op != NYIR_CONST_I64 || zero->imm != 0 ||
      !ivm_control_raw(zero) ||
      !nyr_cfg_dominates(cfg, cfg->inst_block[defs[up->init]], pre) ||
      !ivm_control_raw(&f->data[up->at]) || !ivm_control_raw(&f->data[down->at]) ||
      !ivm_control_raw(&f->data[up->next_at]) ||
      !ivm_control_raw(&f->data[down->next_at]))
    return 0;
  /*
   * Require direct full-width step constants, not a narrowed COPY chain.
   */
  const ivm_iv_t *pair[2] = {up, down};
  for (size_t i = 0; i < 2; ++i) {
    const nyr_inst_t *inc = &f->data[pair[i]->next_at];
    int v = inc->a == pair[i]->phi ? inc->b : inc->a;
    if (v < 0 || v >= f->next_value || defs[v] < 0 ||
        f->data[defs[v]].op != NYIR_CONST_I64 ||
        !ivm_control_raw(&f->data[defs[v]]))
      return 0;
  }
  for (size_t i = 0; i < f->len; ++i)
    if (member[cfg->inst_block[i]] &&
        ((f->data[i].flags & NYIR_INST_F_CONSTANT_TIME) ||
         f->data[i].op == NYIR_INLINE_ASM ||
         (f->data[i].op == NYIR_LABEL &&
          (f->data[i].flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN))))
      return 0;
  if (f->next_value == INT_MAX || !nir_ensure_inst_space(f, 1))
    return -1;
  int two = f->next_value++;
  nyr_inst_t c = nyr_make_inst(NYIR_CONST_I64, two, -1, -1);
  c.imm = 2;
  c.scalar_class = NYIR_SCALAR_I64_RAW;
  cmp = &f->data[cmp_at];
  cmp->a = hi;
  cmp->b = up->init;
  cmp->cmp = NYIR_CMP_GT;
  nyr_clear_derived_facts(cmp);
  nyr_inst_t *inc = &f->data[down->next_at];
  inc->op = NYIR_SUB_I64;
  inc->a = hi;
  inc->b = two;
  inc->flags &= ~(NYIR_INST_F_NO_OVERFLOW | NYIR_INST_F_IN_BOUNDS_ADDR |
                  NYIR_INST_F_AFFINE_ADDR_BASE);
  nyr_clear_derived_facts(inc);
  nyr_inst_t *phi = &f->data[down->at];
  phi->flags &= ~(NYIR_INST_F_NO_OVERFLOW | NYIR_INST_F_IN_BOUNDS_ADDR |
                  NYIR_INST_F_AFFINE_ADDR_BASE);
  nyr_clear_derived_facts(phi);
  nyr_inst_discard(&f->data[up->at]);
  nyr_inst_discard(&f->data[up->next_at]);
  size_t at = nyr_block_insert_tail(f, cfg, pre);
  memmove(&f->data[at + 1], &f->data[at], (f->len - at) * sizeof(*f->data));
  f->data[at] = c;
  ++f->len;
  return 1;
}

/*
 * Rewrite one loop on `f` (a clone). Returns 1 when something merged.
 */
static int ivm_rewrite_loop(nyr_func_t *f, const nyr_cfg_t *cfg,
                            const int *defs, const bool *member, size_t header,
                            size_t pre, int64_t latch_label,
                            ivm_iv_t *ivs, size_t n) {
  const int defs_count=f->next_value;
  int control = ivm_converging_control(f, cfg, defs, member, header, pre, ivs, n,
                                       latch_label);
  if (control)
    return control;
  bool allow_scaled = ivm_scaled_enabled();
  /*
   * Counted before this loop is rewritten: rewriting consumes the bases.
   */
  const size_t loop_bases =
      ivm_disp_enabled() ? ivm_b0_streams(f, cfg, defs, member, defs_count, -1) : 0;
  bool merged_any = false;
  bool dead[IVM_MAX_PHIS] = {false};
  ivm_insert_t ins[IVM_MAX_PHIS * (IVM_MAX_BASES * 3 + 8)];
  const size_t ins_cap = sizeof(ins) / sizeof(ins[0]);
  size_t nins = 0;
  size_t pre_at = nyr_block_insert_tail(f, cfg, pre);
  size_t head_at = nyr_block_insert_head(f, cfg, header);
  for (size_t a = 0; a < n; ++a) {
    if (dead[a])
      continue;
    for (size_t b = 0; b < n; ++b) {
      if (a == b || dead[b])
        continue;
      int shift = -1;
      int64_t scale = 1;
      if (ivs[b].step == ivs[a].step) {
        if (b < a)
          continue;
        shift = 0;
        scale = 1;
      } else if (allow_scaled && ivs[a].step != 0) {
        for (int s = 1; s <= 3; ++s) {
          int64_t cand_scale = INT64_C(1) << s;
          if ((ny_i128)ivs[a].step * cand_scale == (ny_i128)ivs[b].step) {
            shift = s;
            scale = cand_scale;
            break;
          }
        }
      }
      if (shift < 0)
        continue;
      const ivm_iv_t *p1 = &ivs[a], *p2 = &ivs[b];
      /*
       * The increment of p2 must feed only p2.
       */
      if (ivm_use_count(f, p2->next) != 1)
        continue;
      if (nins + IVM_MAX_BASES * 3 + 8 > ins_cap)
        break;
      int64_t c1 = 0, const_diff = 0;
      bool k1 = ivm_const(f, defs, defs_count, p1->init, &c1);
      bool has_const_diff =
          ivm_init_diff(f, defs, defs_count, p1->init, scale, p2->init, &const_diff);
      bool zero_diff = (shift == 0 && p1->init == p2->init) ||
                       (has_const_diff && const_diff == 0);
      size_t saved_nins = nins;
      int dval = -1;
      if (zero_diff) {
        /*
         * p2 == p1 << shift; no preheader offset difference to materialize.
         */
      } else if (has_const_diff) {
        dval = f->next_value++;
        nyr_inst_t c = nyr_make_inst(NYIR_CONST_I64, dval, -1, -1);
        c.imm = const_diff;
        ins[nins++] = (ivm_insert_t){pre_at, c};
      } else if (k1 && c1 == 0) {
        dval = p2->init;
      } else if (shift == 0) {
        dval = f->next_value++;
        ins[nins++] = (ivm_insert_t){
            pre_at, nyr_make_inst(NYIR_SUB_I64, dval, p2->init, p1->init)};
      } else {
        int kc = f->next_value++;
        int sc = f->next_value++;
        dval = f->next_value++;
        nyr_inst_t kci = nyr_make_inst(NYIR_CONST_I64, kc, -1, -1);
        kci.imm = shift;
        ins[nins++] = (ivm_insert_t){pre_at, kci};
        ins[nins++] =
            (ivm_insert_t){pre_at, nyr_make_inst(NYIR_SHL_I64, sc, p1->init, kc)};
        ins[nins++] =
            (ivm_insert_t){pre_at, nyr_make_inst(NYIR_SUB_I64, dval, p2->init, sc)};
      }
      /*
       * A scaled IV with nonzero difference (or any non-constant difference)
       * is only profitable when every use rebases onto an invariant address
       * base in the preheader so the loop body folds into x86 SIB [B'+i*s].
       */
      if (!zero_diff && (shift > 0 || !has_const_diff) &&
          !ivm_all_rebaseable(f, cfg, defs, member, defs_count, p2)) {
        nins = saved_nins;
        continue;
      }
      int tval = -1;
      int base_of[IVM_MAX_BASES], base_new[IVM_MAX_BASES];
      size_t nbase = 0;
      bool ok = true;
      for (size_t i = 0; i < f->len && ok; ++i) {
        nyr_inst_t *in = &f->data[i];
        if (in->op == NYIR_NOP || i == p2->at || i == p2->next_at)
          continue;
        bool uses = in->a == p2->phi || in->b == p2->phi ||
                    in->c == p2->phi || in->d == p2->phi ||
                    in->e == p2->phi || in->f == p2->phi;
        for (size_t k = 0; !uses && k < in->extra_args_len; ++k)
          uses = in->extra_args[k] == p2->phi;
        for (size_t k = 0; !uses && k < in->phi_incoming_len; ++k)
          uses = in->phi_incoming[k].value == p2->phi;
        if (!uses)
          continue;
        /*
         * `B + p2` with an invariant B: rebase onto (p1 << shift).
         */
        if ((shift > 0 || !zero_diff) && in->op == NYIR_ADD_I64 &&
            in->a != in->b && !in->extra_args_len &&
            member[cfg->inst_block[i]]) {
          int other = in->a == p2->phi ? in->b : in->a;
          if (ivm_invariant(cfg, defs, member, defs_count, other)) {
            int new_base = other;
            if (!zero_diff) {
              size_t k = 0;
              while (k < nbase && base_of[k] != other)
                ++k;
              if (k == nbase) {
                if (nbase == IVM_MAX_BASES || nins + 1 > ins_cap) {
                  ok = false;
                  break;
                }
                base_of[k] = other;
                base_new[k] = f->next_value++;
                nyr_inst_t add =
                    nyr_make_inst(NYIR_ADD_I64, base_new[k], other, dval);
                add.scalar_class = in->scalar_class;
                ins[nins++] = (ivm_insert_t){pre_at, add};
                ++nbase;
              }
              new_base = base_new[k];
            }
            int repl_idx = p1->phi;
            if (shift > 0) {
              if (nins + 2 > ins_cap) {
                ok = false;
                break;
              }
              int kc = f->next_value++;
              repl_idx = f->next_value++;
              nyr_inst_t kci = nyr_make_inst(NYIR_CONST_I64, kc, -1, -1);
              kci.imm = shift;
              /*
               * Emit const+shl immediately before `in` for x86 SIB folding.
               */
              ins[nins++] = (ivm_insert_t){i, kci};
              ins[nins++] = (ivm_insert_t){
                  i, nyr_make_inst(NYIR_SHL_I64, repl_idx, p1->phi, kc)};
            }
            /*
             * new_base = B0 + C (C a 32-bit constant): (B0 + idx) + C.
             */
            const nyr_inst_t *bdef =
                new_base >= 0 && new_base < (int)defs_count && defs[new_base] >= 0
                    ? &f->data[defs[new_base]]
                    : NULL;
            if (ivm_disp_enabled() && bdef && bdef->op == NYIR_ADD_I64 &&
                bdef->a != bdef->b && !bdef->extra_args_len) {
              int b0 = -1, cv = -1;
              int64_t cimm = 0;
              if (ivm_const(f, defs, defs_count, bdef->b, &cimm)) {
                b0 = bdef->a;
                cv = bdef->b;
              } else if (ivm_const(f, defs, defs_count, bdef->a, &cimm)) {
                b0 = bdef->b;
                cv = bdef->a;
              }
              if (b0 >= 0 && cimm >= INT32_MIN && cimm <= INT32_MAX &&
                  ivm_invariant(cfg, defs, member, defs_count, b0) &&
                  loop_bases >= 6 &&
                  nins + 1 <= ins_cap) {
                int t = f->next_value++;
                nyr_inst_t add = nyr_make_inst(NYIR_ADD_I64, t, b0, repl_idx);
                add.scalar_class = in->scalar_class;
                ins[nins++] = (ivm_insert_t){i, add};
                in->a = t;
                in->b = cv;
                nyr_clear_derived_facts(in);
                continue;
              }
            }
            if (in->a == p2->phi) {
              in->a = repl_idx;
              in->b = new_base;
            } else {
              in->b = repl_idx;
              in->a = new_base;
            }
            nyr_clear_derived_facts(in);
            continue;
          }
        }
        if (zero_diff && shift == 0) {
          tval = p1->phi;
        } else if (tval < 0) {
          if (shift > 0) {
            if (nins + 2 > ins_cap) {
              ok = false;
              break;
            }
            int kc = f->next_value++;
            tval = f->next_value++;
            nyr_inst_t kci = nyr_make_inst(NYIR_CONST_I64, kc, -1, -1);
            kci.imm = shift;
            ins[nins++] = (ivm_insert_t){head_at, kci};
            nyr_inst_t sh = nyr_make_inst(NYIR_SHL_I64, tval, p1->phi, kc);
            sh.scalar_class = f->data[p2->at].scalar_class;
            ins[nins++] = (ivm_insert_t){head_at, sh};
          } else {
            if (nins + 1 > ins_cap) {
              ok = false;
              break;
            }
            tval = f->next_value++;
            nyr_inst_t add = nyr_make_inst(NYIR_ADD_I64, tval, p1->phi, dval);
            add.scalar_class = f->data[p2->at].scalar_class;
            ins[nins++] = (ivm_insert_t){head_at, add};
          }
        }
        int *slots[6] = {&in->a, &in->b, &in->c, &in->d, &in->e, &in->f};
        for (int s = 0; s < 6; ++s)
          if (*slots[s] == p2->phi)
            *slots[s] = tval;
        for (size_t k = 0; k < in->extra_args_len; ++k)
          if (in->extra_args[k] == p2->phi)
            in->extra_args[k] = tval;
        for (size_t k = 0; k < in->phi_incoming_len; ++k)
          if (in->phi_incoming[k].value == p2->phi)
            in->phi_incoming[k].value = tval;
        nyr_clear_derived_facts(in);
      }
      if (!ok)
        return -1;
      /*
       * p2 and its increment are dead now.
       */
      nyr_inst_discard(&f->data[p2->at]);
      nyr_inst_discard(&f->data[p2->next_at]);
      dead[b] = true;
      merged_any = true;
    }
  }
  if (!merged_any)
    return 0;
  /*
   * Insert back to front; same-position groups keep program order.
   */
  for (size_t i = 0; i < nins / 2; ++i) {
    ivm_insert_t t = ins[i];
    ins[i] = ins[nins - 1 - i];
    ins[nins - 1 - i] = t;
  }
  for (size_t i = 1; i < nins; ++i) {
    ivm_insert_t t = ins[i];
    size_t j = i;
    while (j > 0 && ins[j - 1].at < t.at) {
      ins[j] = ins[j - 1];
      --j;
    }
    ins[j] = t;
  }
  if (!nir_ensure_inst_space(f, nins))
    return -1;
  for (size_t i = 0; i < nins; ++i) {
    size_t at = ins[i].at;
    memmove(&f->data[at + 1], &f->data[at], (f->len - at) * sizeof(*f->data));
    f->data[at] = ins[i].inst;
    ++f->len;
  }
  return 1;
}

/*
 * Find one loop that merges, rewrite it on a clone, keep it if it verifies.
 * Returns 1 on a kept rewrite, 0 when no loop changed, -1 on failure.
 */
static int ivm_round(nyr_func_t *f, size_t *skip) {
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg))
    return 0;
  int *defs = nyr_build_defs(f);
  bool *member = calloc(cfg.block_count ? cfg.block_count : 1, sizeof(*member));
  int result = 0;
  size_t seen = 0;
  for (size_t latch = 0; defs && member && latch < cfg.block_count && !result;
       ++latch) {
    if (!cfg.reachable[latch])
      continue;
    for (size_t e = cfg.succ_offsets[latch];
         e < cfg.succ_offsets[latch + 1] && !result; ++e) {
      if (!cfg.backedge_edges[e])
        continue;
      size_t header = cfg.succ_blocks[e];
      if (!nyr_cfg_natural_loop_blocks(&cfg, latch, header, member,
                                       cfg.block_count))
        continue;
      if (seen++ < *skip)
        continue;
      /*
       * Exactly one outside predecessor and this single latch.
       */
      size_t pre = SIZE_MAX, preds = 0;
      bool single_latch = true;
      for (size_t k = cfg.pred_offsets[header]; k < cfg.pred_offsets[header + 1];
           ++k) {
        size_t p = cfg.pred_blocks[k];
        ++preds;
        if (member[p]) {
          if (p != latch)
            single_latch = false;
        } else {
          pre = p;
        }
      }
      if (preds != 2 || pre == SIZE_MAX || !single_latch) {
        ++*skip;
        continue;
      }
      /*
       * Collect candidates before cloning: most loops have fewer than two
       * compatible induction PHIs and can never be rewritten.
       */
      ivm_iv_t ivs[IVM_MAX_PHIS];
      size_t n = ivm_collect(f, &cfg, defs, member, header,
                             cfg.block_label[pre], cfg.block_label[latch], ivs);
      if (n < 2) {
        ++*skip;
        continue;
      }
      nyr_func_t cand = {0};
      if (!nyr_ir_func_clone(f, &cand)) {
        result = -1;
        break;
      }
      int r = ivm_rewrite_loop(&cand, &cfg, defs, member, header, pre,
                               cfg.block_label[latch], ivs, n);
      char err[256] = {0};
      if (r == 1 && nyr_ir_verify(&cand, err, sizeof(err))) {
        if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
          ny_dbg_heuristic_event("IV_MERGE", "header=L%lld merged",
                                 (long long)cfg.block_label[header]);
        nyr_func_replace(f, &cand);
        result = 1;
      } else {
        if (r == 1 && ny_dbg_is_enabled(NY_DBG_HEURISTIC))
          ny_dbg_heuristic_event("IV_MERGE", "header=L%lld rejected: %s",
                                 (long long)cfg.block_label[header], err);
        nyr_ir_func_free(&cand);
        ++*skip;
      }
    }
  }
  free(member);
  free(defs);
  nyr_cfg_free(&cfg);
  return result;
}

bool nyr_iv_merge(nyr_func_t *f) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_IV_MERGE");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  if (disabled || !f || !f->len || f->next_value <= 0 || !nyr_may_have_loop(f))
    return true;
  size_t skip = 0;
  for (int round = 0; round < IVM_MAX_ROUNDS; ++round) {
    int r = ivm_round(f, &skip);
    if (r < 0)
      return false;
    if (r == 0)
      break;
  }
  return true;
}

static size_t ivm_b0_streams(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             const int *defs, const bool *member, int defs_count,
                             int b0) {
  (void)b0;
  /*
   * Distinct invariant bases of the form B + constant that loop address adds
   * read. Each one is a register for the whole loop; the displacement
   * rewrite pays only when they crowd the register file (sssp: eight, the
   * eighth spilled). With few bases a folded [B_k + i*s] beats the extra add
   * the rewrite introduces (xz, cmov-sort).
   */
  enum { IVM_BASE_SEEN = 64 };
  int seen[IVM_BASE_SEEN];
  size_t n = 0;
  for (size_t i = 0; i < f->len && n < IVM_BASE_SEEN; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_ADD_I64 || cfg->inst_block[i] >= cfg->block_count ||
        !member[cfg->inst_block[i]])
      continue;
    for (int side = 0; side < 2; ++side) {
      int x = side ? in->b : in->a;
      if (x < 0 || x >= defs_count || defs[x] < 0 ||
          !ivm_invariant(cfg, defs, member, defs_count, x))
        continue;
      const nyr_inst_t *d = &f->data[defs[x]];
      int64_t c = 0;
      if (d->op != NYIR_ADD_I64 ||
          !(ivm_const(f, defs, defs_count, d->b, &c) ||
            ivm_const(f, defs, defs_count, d->a, &c)))
        continue;
      size_t k = 0;
      while (k < n && seen[k] != x)
        ++k;
      if (k == n)
        seen[n++] = x;
    }
  }
  return n;
}
