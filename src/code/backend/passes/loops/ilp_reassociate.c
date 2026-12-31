/*
 * Critical-path reassociation for innermost loop recurrences.
 *
 * Earlier scalar passes minimise instruction count, which can put an
 * operation on a loop-carried dependency chain that did not need to be
 * there. Two common shapes are:
 *
 *   select(c, a, b) + k   -> select(c, a + k, b + k)
 *   (late +/- early) +/- r -> (early +/- r) +/- late
 *
 * The first is the inverse of peephole's shared-addend factoring and costs
 * one extra ADD; the second is free. Both are exact for wrapping i64 ADD.
 *
 * Each innermost natural loop is simulated for a few iterations with a
 * small latency model, so loop-carried PHIs take the ready time of their
 * backedge value and loop-invariant inputs stay at zero. A rewrite is kept
 * only when it strictly shortens the modelled ready time of its result.
 * Every rewrite rebuilds the analysis, and the total number of rewrites per
 * function is bounded.
 */
#include "code/backend/passes/util.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

enum {
  ILP_ROUNDS = 4,
  ILP_MAX_REWRITES = 64,
  ILP_MAX_LOOP_INSTS = 4096,
};

typedef struct {
  nyr_cfg_t cfg;
  int *defs;
  int *uses;
  int *time;
  bool *member;
  bool cfg_ok;
} ilp_state_t;

static void ilp_state_free(ilp_state_t *s) {
  if (s->cfg_ok)
    nyr_cfg_free(&s->cfg);
  free(s->defs);
  free(s->uses);
  free(s->time);
  free(s->member);
  memset(s, 0, sizeof(*s));
}

static void ilp_count_use(int *uses, int limit, int value) {
  if (value >= 0 && value < limit)
    uses[value]++;
}

static bool ilp_state_init(ilp_state_t *s, const nyr_func_t *f) {
  memset(s, 0, sizeof(*s));
  if (f->next_value <= 0)
    return false;
  size_t values = (size_t)f->next_value;
  s->defs = nyr_build_defs(f);
  s->uses = calloc(values, sizeof(*s->uses));
  s->time = calloc(values, sizeof(*s->time));
  if (!s->defs || !s->uses || !s->time || !nyr_cfg_build(f, &s->cfg))
    return false;
  s->cfg_ok = true;
  s->member = calloc(s->cfg.block_count ? s->cfg.block_count : 1,
                     sizeof(*s->member));
  if (!s->member)
    return false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    const int ops[] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k)
      ilp_count_use(s->uses, f->next_value, ops[k]);
    for (size_t k = 0; k < in->extra_args_len; ++k)
      ilp_count_use(s->uses, f->next_value, in->extra_args[k]);
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      ilp_count_use(s->uses, f->next_value, in->phi_incoming[k].value);
  }
  return true;
}

static bool ilp_const(const nyr_func_t *f, const int *defs, int value,
                      int64_t *out) {
  if (value < 0 || value >= f->next_value || defs[value] < 0)
    return false;
  const nyr_inst_t *def = &f->data[defs[value]];
  if (def->op != NYIR_CONST_I64)
    return false;
  *out = def->imm;
  return true;
}

/*
 * Approximate x86-64/AArch64 result latency in cycles.
 */
static int ilp_latency(const nyr_func_t *f, const int *defs,
                       const nyr_inst_t *in) {
  int64_t k = 0;
  switch (in->op) {
  case NYIR_NOP:
  case NYIR_LABEL:
  case NYIR_CONST_I64:
  case NYIR_COPY:
    return 0;
  case NYIR_MUL_I64:
    /*
     * Small multipliers lower to one shift or scaled LEA (2 cycles on
     * Zen and on the slow-LEA Intel cores).
     */
    if ((ilp_const(f, defs, in->b, &k) || ilp_const(f, defs, in->a, &k)) &&
        (k == 2 || k == 4 || k == 8))
      return 1;
    if ((ilp_const(f, defs, in->b, &k) || ilp_const(f, defs, in->a, &k)) &&
        (k == 3 || k == 5 || k == 9))
      return 2;
    return 3;
  case NYIR_DIV_I64:
  case NYIR_MOD_I64:
    if (ilp_const(f, defs, in->b, &k) && k > 1 && (k & (k - 1)) == 0)
      return 3;
    return 25;
  case NYIR_LOAD_I64:
  case NYIR_LOAD_LOCAL:
    return 4;
  case NYIR_CALL:
    return 20;
  default:
    return 1;
  }
}

static int ilp_time(const ilp_state_t *s, const nyr_func_t *f, int value) {
  return value >= 0 && value < f->next_value ? s->time[value] : 0;
}

/*
 * Simulate ILP_ROUNDS iterations of the loop whose blocks are marked in
 * s->member. Header PHIs take the ready time their latch value had in the
 * previous round; everything defined outside the loop stays at zero.
 */
static void ilp_simulate(ilp_state_t *s, const nyr_func_t *f, size_t header,
                         int64_t latch_label) {
  const nyr_cfg_t *cfg = &s->cfg;
  for (int round = 0; round < ILP_ROUNDS; ++round) {
    for (size_t block = 0; block < cfg->block_count; ++block) {
      if (!s->member[block])
        continue;
      for (size_t i = cfg->block_start[block]; i < cfg->block_end[block];
           ++i) {
        const nyr_inst_t *in = &f->data[i];
        if (in->dst < 0 || in->dst >= f->next_value)
          continue;
        if (in->op == NYIR_PHI) {
          int t = 0;
          if (block == header && round > 0)
            for (size_t k = 0; k < in->phi_incoming_len; ++k)
              if (in->phi_incoming[k].predecessor_label == latch_label)
                t = ilp_time(s, f, in->phi_incoming[k].value);
          s->time[in->dst] = t;
          continue;
        }
        int t = 0;
        const int ops[] = {in->a, in->b, in->c, in->d, in->e, in->f};
        for (size_t k = 0; k < sizeof(ops) / sizeof(ops[0]); ++k) {
          int u = ilp_time(s, f, ops[k]);
          if (u > t)
            t = u;
        }
        s->time[in->dst] = t + ilp_latency(f, s->defs, in);
      }
    }
  }
}

/*
 * A pure, unflagged wrapping i64 ADD/SUB whose operands are both values.
 *
 * NO_OVERFLOW is a derived range proof, not semantics: a reassociated add is
 * still exact in wrapping i64, and the rewrite drops the proof (its new
 * intermediate sum has none). licm-math's `acc*33 + inv + i` carries it.
 * NYTRIX_NO_ILP_NO_OVERFLOW=1 leaves flagged adds alone.
 */
static bool ilp_plain_addsub(const nyr_inst_t *in) {
  static _Atomic int strict = -1; /* NYTRIX_NO_ILP_NO_OVERFLOW=1 */
  if (strict < 0) {
    const char *env = getenv("NYTRIX_NO_ILP_NO_OVERFLOW");
    strict = env && *env && strcmp(env, "0") != 0;
  }
  unsigned allowed = strict ? 0u : (unsigned)NYIR_INST_F_NO_OVERFLOW;
  return (in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64) && in->dst >= 0 && in->a >= 0 && in->b >= 0 &&
         (in->flags & ~allowed) == 0 &&
         in->extra_args_len == 0 &&
         nyr_effective_effects(in) == NYIR_EFFECT_NONE &&
         (in->scalar_class == NYIR_SCALAR_I64_RAW ||
          in->scalar_class == NYIR_SCALAR_UNKNOWN);
}

static const nyr_inst_t *ilp_def(const ilp_state_t *s, const nyr_func_t *f,
                                 int value, size_t *index) {
  if (value < 0 || value >= f->next_value || s->defs[value] < 0)
    return NULL;
  *index = (size_t)s->defs[value];
  return &f->data[*index];
}

static int ilp_max(int a, int b) { return a > b ? a : b; }

static nyr_inst_t ilp_make_add(int dst, int a, int b,
                               nyr_scalar_class_t scalar_class,
                               nyr_debug_loc_t debug) {
  return (nyr_inst_t){.op = NYIR_ADD_I64,
                      .dst = dst,
                      .a = a,
                      .b = b,
                      .c = -1,
                      .d = -1,
                      .e = -1,
                      .f = -1,
                      .effects = NYIR_EFFECT_NONE,
                      .scalar_class = scalar_class,
                      .debug = debug};
}

/*
 * select(c, a, b) + k -> select(c, a + k, b + k).
 */
static int ilp_try_select_add(ilp_state_t *s, nyr_func_t *f, size_t at) {
  const nyr_inst_t *w = &f->data[at];
  if (w->op != NYIR_ADD_I64 || !ilp_plain_addsub(w))
    return 0;
  size_t block = s->cfg.inst_block[at];
  for (int side = 0; side < 2; ++side) {
    int sel_value = side ? w->b : w->a;
    int k = side ? w->a : w->b;
    size_t sel_at = 0;
    const nyr_inst_t *sel = ilp_def(s, f, sel_value, &sel_at);
    if (!sel || sel->op != NYIR_SELECT_I64 || sel_at >= at ||
        s->cfg.inst_block[sel_at] != block || s->uses[sel_value] != 1 ||
        sel->flags != 0 || sel->a < 0 || sel->b < 0 || sel->c < 0 ||
        nyr_effective_effects(sel) != NYIR_EFFECT_NONE ||
        (sel->scalar_class != NYIR_SCALAR_I64_RAW &&
         sel->scalar_class != NYIR_SCALAR_UNKNOWN))
      continue;
    int tc = ilp_time(s, f, sel->a), ta = ilp_time(s, f, sel->b),
        tb = ilp_time(s, f, sel->c), tk = ilp_time(s, f, k);
    int old_time = ilp_max(ilp_max(ilp_max(tc, ta), tb) + 1, tk) + 1;
    int new_time =
        ilp_max(tc, ilp_max(ilp_max(ta, tk), ilp_max(tb, tk)) + 1) + 1;
    if (new_time >= old_time)
      continue;
    if (f->next_value > INT32_MAX - 2 || !nir_ensure_inst_space(f, 2))
      return -1;
    /*
     * nir_ensure_inst_space may move f->data.
     */
    w = &f->data[at];
    sel = &f->data[sel_at];
    const int yes = sel->b, no = sel->c, dst = w->dst;
    const nyr_scalar_class_t cls = w->scalar_class;
    const nyr_debug_loc_t debug = w->debug;
    nyr_inst_t new_sel = *sel;
    new_sel.dst = dst;
    nyr_clear_derived_facts(&new_sel);
    new_sel.scalar_class = w->scalar_class;
    new_sel.semantic_ownership = w->semantic_ownership;
    new_sel.semantic_mutable = w->semantic_mutable;
    const int yes_sum = f->next_value++;
    const int no_sum = f->next_value++;
    new_sel.b = yes_sum;
    new_sel.c = no_sum;
    /*
     * The SELECT's only user is w, so it can be dropped outright.
     */
    nyr_inst_discard(&f->data[sel_at]);
    memmove(&f->data[at + 2], &f->data[at], (f->len - at) * sizeof(*f->data));
    f->len += 2;
    f->data[at] = ilp_make_add(yes_sum, yes, k, cls, debug);
    f->data[at + 1] = ilp_make_add(no_sum, no, k, cls, debug);
    f->data[at + 2] = new_sel;
    return 1;
  }
  return 0;
}

/*
 * Reassociate a two-level ADD/SUB tree so its latest leaf is combined last:
 *
 *   u = t op_u r,  t = p op_t q   (t has no other user)
 *
 * Each leaf carries a sign. When p or q is the latest leaf, the two earlier
 * leaves form the new inner node and the latest joins at the root. The sign
 * algebra is exact for wrapping i64 arithmetic.
 */
static int ilp_try_add_chain(ilp_state_t *s, nyr_func_t *f, size_t at) {
  nyr_inst_t *u = &f->data[at];
  if (!ilp_plain_addsub(u))
    return 0;
  size_t block = s->cfg.inst_block[at];
  for (int side = 0; side < 2; ++side) {
    /*
     * SUB is only reassociable through its left operand.
     */
    if (side == 1 && u->op == NYIR_SUB_I64)
      break;
    int t_value = side ? u->b : u->a;
    int r = side ? u->a : u->b;
    size_t t_at = 0;
    const nyr_inst_t *t = ilp_def(s, f, t_value, &t_at);
    if (!t || !ilp_plain_addsub(t) || t_at >= at ||
        s->cfg.inst_block[t_at] != block || s->uses[t_value] != 1)
      continue;
    int leaf[3] = {t->a, t->b, r};
    int sign[3] = {1, t->op == NYIR_SUB_I64 ? -1 : 1,
                   u->op == NYIR_SUB_I64 ? -1 : 1};
    int tl[3] = {ilp_time(s, f, leaf[0]), ilp_time(s, f, leaf[1]),
                 ilp_time(s, f, leaf[2])};
    int late = tl[0] >= tl[1] ? 0 : 1;
    if (tl[late] <= tl[2])
      continue;
    int e0 = late == 0 ? 1 : 0, e1 = 2;
    int old_time = ilp_max(ilp_max(tl[0], tl[1]) + 1, tl[2]) + 1;
    int new_time = ilp_max(ilp_max(tl[e0], tl[e1]) + 1, tl[late]) + 1;
    if (new_time >= old_time)
      continue;
    /*
     * Inner node: +a+b -> add, +a-b -> sub(a,b), -a-b -> add with the
     * negation folded into the root (then the late leaf must be +).
     */
    nyr_op_t inner_op;
    int ia, ib, inner_sign;
    if (sign[e0] > 0 && sign[e1] > 0) {
      inner_op = NYIR_ADD_I64, ia = leaf[e0], ib = leaf[e1], inner_sign = 1;
    } else if (sign[e0] > 0) {
      inner_op = NYIR_SUB_I64, ia = leaf[e0], ib = leaf[e1], inner_sign = 1;
    } else if (sign[e1] > 0) {
      inner_op = NYIR_SUB_I64, ia = leaf[e1], ib = leaf[e0], inner_sign = 1;
    } else {
      inner_op = NYIR_ADD_I64, ia = leaf[e0], ib = leaf[e1], inner_sign = -1;
    }
    nyr_op_t root_op;
    int ra, rb;
    if (inner_sign > 0) {
      root_op = sign[late] > 0 ? NYIR_ADD_I64 : NYIR_SUB_I64;
      ra = t_value, rb = leaf[late];
    } else {
      if (sign[late] < 0)
        continue; /* -(a + b) - late is not two plain ops. */
      root_op = NYIR_SUB_I64, ra = leaf[late], rb = t_value;
    }
    /*
     * Rewrite t in place and u as the root. When r is defined after t,
     * sink t to just before u first; t has no other user and its remaining
     * operands are already defined, so the move is legal.
     */
    size_t r_at = 0;
    bool sink = ilp_def(s, f, r, &r_at) && r_at > t_at;
    nyr_inst_t moved = f->data[t_at];
    moved.op = inner_op;
    moved.a = ia;
    moved.b = ib;
    moved.flags = 0;
    nyr_clear_derived_facts(&moved);
    if (sink) {
      memmove(&f->data[t_at], &f->data[t_at + 1],
              (at - 1 - t_at) * sizeof(*f->data));
      f->data[at - 1] = moved;
    } else {
      f->data[t_at] = moved;
    }
    u = &f->data[at];
    u->op = root_op;
    u->a = ra;
    u->b = rb;
    u->flags = 0;
    nyr_clear_derived_facts(u);
    return 1;
  }
  return 0;
}

/*
 * A pure, unflagged wrapping i64 SHL by a constant in [0, 63].
 */
static bool ilp_plain_shl(const ilp_state_t *s, const nyr_func_t *f,
                          const nyr_inst_t *in, int64_t *k) {
  return in->op == NYIR_SHL_I64 && in->dst >= 0 && in->a >= 0 && in->b >= 0 &&
         in->flags == 0 && in->extra_args_len == 0 &&
         nyr_effective_effects(in) == NYIR_EFFECT_NONE &&
         (in->scalar_class == NYIR_SCALAR_I64_RAW ||
          in->scalar_class == NYIR_SCALAR_UNKNOWN) &&
         ilp_const(f, s->defs, in->b, k) && *k >= 0 && *k < 64;
}

static bool ilp_shl_add_disabled(void) {
  static _Atomic int off = -1; /* NYTRIX_NO_ILP_SHL_ADD=1 */
  if (off < 0) {
    const char *env = getenv("NYTRIX_NO_ILP_SHL_ADD");
    off = env && *env && strcmp(env, "0") != 0;
  }
  return off;
}

/*
 * Distribute a shift over a sum whose late leaf is a loop-carried value:
 *
 *   w = (u << k) + c,  u = x + b   ->   w = (x << k) + ((b << k) + c)
 *
 * and fold `x = y << j` (single use) into `y << (j + k)`. Exact for
 * wrapping i64 (a shift by k is a multiply by 2^k). Repeated, it turns a
 * Horner-style bit-packing chain `acc = (acc << 1) + bit` (float-cmp-oracle,
 * six steps per iteration) into `acc << 6` plus a tree of the bits, so the
 * loop-carried path is one shift and one add instead of six scaled LEAs.
 */
static int ilp_try_shl_add(ilp_state_t *s, nyr_func_t *f, size_t at) {
  if (ilp_shl_add_disabled())
    return 0;
  const nyr_inst_t *w = &f->data[at];
  if (w->op != NYIR_ADD_I64 || !ilp_plain_addsub(w))
    return 0;
  size_t block = s->cfg.inst_block[at];
  for (int side = 0; side < 2; ++side) {
    int sh_value = side ? w->b : w->a, c = side ? w->a : w->b;
    size_t sh_at = 0, u_at = 0;
    int64_t k = 0;
    const nyr_inst_t *sh = ilp_def(s, f, sh_value, &sh_at);
    if (!sh || sh_at >= at || s->cfg.inst_block[sh_at] != block ||
        s->uses[sh_value] != 1 || !ilp_plain_shl(s, f, sh, &k))
      continue;
    const nyr_inst_t *u = ilp_def(s, f, sh->a, &u_at);
    if (!u || u->op != NYIR_ADD_I64 || !ilp_plain_addsub(u) || u_at >= sh_at ||
        s->cfg.inst_block[u_at] != block || s->uses[sh->a] != 1)
      continue;
    for (int us = 0; us < 2; ++us) {
      int x = us ? u->b : u->a, b = us ? u->a : u->b;
      int tx = ilp_time(s, f, x), tb = ilp_time(s, f, b),
          tc = ilp_time(s, f, c);
      /*
       * x must be the late leaf for the rewrite to shorten its path.
       */
      if (tx <= tb || tx <= tc)
        continue;
      /*
       * Fold a single-use constant shift feeding x.
       */
      int base = x;
      int64_t total = k, j = 0;
      size_t x_at = 0;
      const nyr_inst_t *xd = ilp_def(s, f, x, &x_at);
      if (xd && x_at < at && s->cfg.inst_block[x_at] == block &&
          s->uses[x] == 1 && ilp_plain_shl(s, f, xd, &j) && j + k < 64) {
        base = xd->a;
        total = j + k;
      }
      int tbase = ilp_time(s, f, base);
      int old_time = ilp_max(ilp_max(tx, tb) + 1 + 1, tc) + 1;
      int new_time = ilp_max(tbase + 1, ilp_max(tb + 1, tc) + 1) + 1;
      if (new_time >= old_time)
        continue;
      if (f->next_value > INT32_MAX - 4 || !nir_ensure_inst_space(f, 4))
        return -1;
      w = &f->data[at];
      const nyr_scalar_class_t cls = w->scalar_class;
      const nyr_debug_loc_t debug = w->debug;
      const int dst = w->dst, kv = f->data[(size_t)s->defs[sh_value]].b;
      int tk = f->next_value++, bk = f->next_value++, rest = f->next_value++,
          xk = f->next_value++;
      nyr_inst_t ins[4];
      ins[0] = (nyr_inst_t){.op = NYIR_CONST_I64, .dst = tk, .a = -1, .b = -1,
                            .c = -1, .d = -1, .e = -1, .f = -1,
                            .imm = total, .effects = NYIR_EFFECT_NONE,
                            .scalar_class = NYIR_SCALAR_I64_RAW,
                            .debug = debug};
      ins[1] = ilp_make_add(xk, base, tk, cls, debug);
      ins[1].op = NYIR_SHL_I64;
      ins[2] = ilp_make_add(bk, b, kv, cls, debug);
      ins[2].op = NYIR_SHL_I64;
      ins[3] = ilp_make_add(rest, bk, c, cls, debug);
      /*
       * The SHL and its ADD source (and a folded inner SHL) have w as their
       * only transitive user; discard them before inserting.
       */
      nyr_inst_discard(&f->data[sh_at]);
      nyr_inst_discard(&f->data[u_at]);
      if (base != x)
        nyr_inst_discard(&f->data[x_at]);
      memmove(&f->data[at + 4], &f->data[at], (f->len - at) * sizeof(*f->data));
      f->len += 4;
      memcpy(&f->data[at], ins, sizeof(ins));
      nyr_inst_t *root = &f->data[at + 4];
      *root = ilp_make_add(dst, xk, rest, cls, debug);
      return 1;
    }
  }
  return 0;
}

/*
 * Run one rewrite on an innermost loop. Returns 1 on change, 0 if none,
 * -1 on allocation failure.
 */
static int ilp_rewrite_once(nyr_func_t *f) {
  ilp_state_t s;
  if (!ilp_state_init(&s, f)) {
    ilp_state_free(&s);
    return 0;
  }
  const nyr_cfg_t *cfg = &s.cfg;
  int result = 0;
  for (size_t latch = 0; latch < cfg->block_count && result == 0; ++latch) {
    for (size_t e = cfg->succ_offsets[latch];
         e < cfg->succ_offsets[latch + 1] && result == 0; ++e) {
      if (!cfg->backedge_edges[e])
        continue;
      size_t header = cfg->succ_blocks[e];
      if (!nyr_cfg_natural_loop_blocks(cfg, latch, header, s.member,
                                       cfg->block_count))
        continue;
      /*
       * Innermost only: no other backedge targets a member block.
       */
      bool innermost = true;
      size_t insts = 0;
      for (size_t b = 0; b < cfg->block_count && innermost; ++b) {
        if (!s.member[b])
          continue;
        insts += cfg->block_end[b] - cfg->block_start[b];
        for (size_t x = cfg->succ_offsets[b]; x < cfg->succ_offsets[b + 1];
             ++x)
          if (cfg->backedge_edges[x] && cfg->succ_blocks[x] != header &&
              s.member[cfg->succ_blocks[x]])
            innermost = false;
      }
      if (!innermost || insts > ILP_MAX_LOOP_INSTS)
        continue;
      memset(s.time, 0, (size_t)f->next_value * sizeof(*s.time));
      ilp_simulate(&s, f, header, cfg->block_label[latch]);
      for (size_t b = 0; b < cfg->block_count && result == 0; ++b) {
        if (!s.member[b])
          continue;
        for (size_t i = cfg->block_start[b];
             i < cfg->block_end[b] && result == 0; ++i) {
          result = ilp_try_select_add(&s, f, i);
          if (result == 0)
            result = ilp_try_add_chain(&s, f, i);
          if (result == 0)
            result = ilp_try_shl_add(&s, f, i);
        }
      }
    }
  }
  ilp_state_free(&s);
  return result;
}

/*
 * Split a chained packed integer reduction into two independent recurrence
 * lanes. Reassociation is modulo 2^64 per element; FP reductions, observed
 * intermediate accumulators, and loop-carried non-add operations are not
 * eligible. Reuse the zero vector, and combine once at the existing exit
 * reduction (also correct on the zero-trip path and before a scalar tail).
 */
static bool ilp_split_vector_acc_once(nyr_func_t *f) {
  static _Atomic int no_split_cached = -1;
  int no_split = atomic_load_explicit(&no_split_cached, memory_order_relaxed);
  if (no_split < 0) {
    no_split = getenv("NYTRIX_NO_SPLIT_VECTOR_ACC") != NULL ? 1 : 0;
    atomic_store_explicit(&no_split_cached, no_split, memory_order_relaxed);
  }
  if (f->is_constant_time || f->len > 4096 || f->next_value > INT32_MAX - 2 ||
      no_split) return false;
  size_t adds = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    adds += in->op == NYIR_VEC4_ADD_I64 || in->op == NYIR_VEC8_ADD_I64;
    if (in->op == NYIR_BR_INDIRECT ||
        (in->op == NYIR_LABEL && (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN)))
      return false;
  }
  if (adds < 2) return false;
  nyr_cfg_t cfg = {0};
  nyr_use_def_t uses = {0};
  int *defs = NULL;
  bool *member = NULL;
  bool changed = false;
  if (!nyr_cfg_build(f, &cfg) || !nyr_build_use_def(f, &uses)) goto done;
  defs = nyr_build_defs(f);
  member = calloc(cfg.block_count, sizeof(*member));
  if (!defs || !member) goto done;
  for (size_t pc = 0; pc < f->len; ++pc) {
    const nyr_inst_t *phi = &f->data[pc];
    if (phi->op != NYIR_PHI || phi->dst < 0 || phi->phi_incoming_len != 2 ||
        (phi->flags & (NYIR_INST_F_CONSTANT_TIME | NYIR_INST_F_NARROW32 |
                       NYIR_INST_F_ASSUME))) continue;
    int acc = phi->dst;
    if (uses.offsets[acc+1] - uses.offsets[acc] != 2) continue;
    size_t header = cfg.inst_block[pc], latch = SIZE_MAX, pre = SIZE_MAX;
    size_t backedge = SIZE_MAX, initial = SIZE_MAX;
    if (cfg.pred_offsets[header+1] - cfg.pred_offsets[header] != 2) continue;
    for (size_t p = cfg.pred_offsets[header]; p < cfg.pred_offsets[header+1]; ++p) {
      size_t pred = cfg.pred_blocks[p];
      if (pred != header && nyr_cfg_dominates(&cfg, header, pred)) latch = pred;
      else pre = pred;
    }
    if (latch == SIZE_MAX || pre == SIZE_MAX || pre == header ||
        cfg.block_label[latch] < 0 || cfg.block_label[pre] < 0 ||
        !nyr_cfg_natural_loop_blocks(&cfg,latch,header,member,cfg.block_count)) continue;
    for (size_t j=0;j<2;++j) {
      if (phi->phi_incoming[j].predecessor_label == cfg.block_label[latch]) backedge=j;
      if (phi->phi_incoming[j].predecessor_label == cfg.block_label[pre]) initial=j;
    }
    if (backedge == SIZE_MAX || initial == SIZE_MAX) continue;
    bool safe = true;
    for (size_t b=0;b<cfg.block_count;++b) {
      if (!member[b]) continue;
      if (b!=header && b!=latch) {safe=false;break;}
      for (size_t i=cfg.block_start[b];i<cfg.block_end[b];++i)
        if (f->data[i].op==NYIR_CALL || f->data[i].op==NYIR_INLINE_ASM ||
            (f->data[i].flags & NYIR_INST_F_CONSTANT_TIME)) safe=false;
    }
    if (!safe) continue;
    int seed=phi->phi_incoming[initial].value;
    if (seed<0 || seed>=f->next_value || defs[seed]<0) continue;
    const nyr_inst_t *zero=&f->data[defs[seed]];
    bool wide=zero->op==NYIR_VEC8_SET1_I64;
    if (!wide && zero->op!=NYIR_VEC4_SET1_I64) continue;
    int64_t k;
    if (!ilp_const(f,defs,zero->a,&k) || k!=0) continue;
    nyr_op_t add=wide?NYIR_VEC8_ADD_I64:NYIR_VEC4_ADD_I64;
    nyr_op_t reduce=wide?NYIR_VEC8_REDUCE_ADD_I64:NYIR_VEC4_REDUCE_ADD_I64;
    size_t chain[8], n=0, merge=SIZE_MAX;
    int cur=acc, update=phi->phi_incoming[backedge].value;
    /*
     * The only external observer must be the final horizontal reduction.
     */
    for (size_t u=uses.offsets[acc];u<uses.offsets[acc+1];++u) {
      size_t i=uses.users[u];
      if (!member[cfg.inst_block[i]] && f->data[i].op==reduce &&
          f->data[i].b==acc && f->data[i].a!=acc && !f->data[i].flags) merge=i;
    }
    if (merge==SIZE_MAX || merge<=pc) continue;
    while (n<8 && cur!=update) {
      size_t next=SIZE_MAX;
      for (size_t u=uses.offsets[cur];u<uses.offsets[cur+1];++u) {
        size_t i=uses.users[u];
        if (cur==acc && i==merge) continue;
        const nyr_inst_t *in=&f->data[i];
        if (next!=SIZE_MAX || cfg.inst_block[i]!=latch || in->op!=add ||
            in->flags || in->dst<0 || (in->a==cur)==(in->b==cur)) {next=SIZE_MAX;break;}
        next=i;
      }
      if (next==SIZE_MAX || (n && next<=chain[n-1])) break;
      chain[n++]=next;
      cur=f->data[next].dst;
    }
    if (n<2 || cur!=update || uses.offsets[cur+1]-uses.offsets[cur]!=1 ||
        uses.users[uses.offsets[cur]]!=pc) continue;
    nyr_func_t work={0};
    if (!nyr_ir_func_clone(f,&work)) break;
    if (!nir_ensure_inst_space(&work,2)) {nyr_ir_func_free(&work);break;}
    int other=work.next_value++, combined=work.next_value++;
    nyr_inst_t newphi={.op=NYIR_PHI,.dst=other,.a=-1,.b=-1,.c=-1,.d=-1,.e=-1,.f=-1,
      .scalar_class=phi->scalar_class,.debug=work.data[pc].debug,.phi_incoming_len=2};
    newphi.phi_incoming=calloc(2,sizeof(*newphi.phi_incoming));
    if (!newphi.phi_incoming) {nyr_ir_func_free(&work);break;}
    memcpy(newphi.phi_incoming,phi->phi_incoming,2*sizeof(*newphi.phi_incoming));
    int lane[2]={acc,other};
    cur=acc;
    for (size_t j=0;j<n;++j) {
      nyr_inst_t *in=&work.data[chain[j]];
      if (in->a==cur) in->a=lane[j&1]; else in->b=lane[j&1];
      cur=lane[j&1]=in->dst;
      nyr_clear_derived_facts(in);
    }
    work.data[pc].phi_incoming[backedge].value=lane[0];
    nyr_clear_derived_facts(&work.data[pc]);
    newphi.phi_incoming[backedge].value=lane[1];
    work.data[merge].b=combined;
    nyr_clear_derived_facts(&work.data[merge]);
    nyr_inst_t combine={.op=add,.dst=combined,.a=acc,.b=other,.c=-1,.d=-1,.e=-1,.f=-1,
      .debug=work.data[merge].debug};
    memmove(work.data+merge+1,work.data+merge,(work.len-merge)*sizeof(*work.data));
    work.data[merge]=combine; ++work.len;
    memmove(work.data+pc+2,work.data+pc+1,(work.len-pc-1)*sizeof(*work.data));
    work.data[pc+1]=newphi; ++work.len;
    nyr_refresh_metadata(&work);
    if (!nyr_ir_verify(&work,NULL,0)) {nyr_ir_func_free(&work);continue;}
    nyr_func_replace(f,&work);
    changed=true;
    break;
  }
done:
  free(defs);free(member);nyr_use_def_free(&uses);nyr_cfg_free(&cfg);
  return changed;
}

bool nyr_ilp_reassociate(nyr_func_t *f) {
  if (!f || f->len == 0 || !nyr_has_loop(f))
    return true;
  for (int n = 0; n < ILP_MAX_REWRITES; ++n) {
    int r = ilp_rewrite_once(f);
    if (r < 0)
      return false;
    if (r == 0)
      break;
  }
  for (unsigned n=0;n<4 && ilp_split_vector_acc_once(f);++n) {}
  return true;
}
