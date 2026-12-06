/*
 * NYTRIX_PACKETIZE: masked packetization of search loops (AVX2, four lanes).
 *
 * Candidate (the shape the frontend and if-conversion actually produce):
 *
 *   H: px, py, ... = phi(...)          affine carried state
 *      step = phi(init, select(c, K, step + 1))
 *      hit  = phi(0,    select(c, hit, 1))
 *      if (iv < bound && c) -> B else -> X
 *   B: <pure arithmetic over the phis and loop-invariant values>
 *      c = cmp(expr, K2)
 *      -> H
 *
 * Every carried value other than `hit` must be dead outside the loop and the
 * loop must not touch memory or call. Under those rules the loop is an
 * existential search: evaluate four steps per packet and retire as soon as a
 * matching packet is found.
 *
 * Lane vectors are built as broadcast(base) + broadcast(stride) * iota.
 * The reusable {0,1,2,3} iota is initialized once at function entry, avoiding
 * per-packet scalar stores and vector reloads while preserving the affine
 * lane values v, v+s, v+2s, v+3s.
 *
 * The O3 AVX2 loop pipeline invokes this after scalar loop cleanup.  Setting
 * NYTRIX_PACKETIZE=0 disables it for diagnostics.  The rewrite is built on a
 * clone and installed only when the verifier accepts it, so a rejected or
 * malformed transform leaves the function untouched.
 */
#include "code/backend/passes/util.h"
#include "code/backend/passes/value/packetize.h"
#include "code/backend/passes/verify/loop.h"
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define PK_REJECT(why)                                                         \
  do {                                                                         \
    if (getenv("NYTRIX_PACKETIZE_TRACE"))                                      \
      fprintf(stderr, "packetize: reject %s (line %d)\n", why, __LINE__);      \
    return false;                                                              \
  } while (0)

enum { PK_LANES = 4, PK_HOME = 32 };

typedef struct {
  nyr_func_t *f;
  nyr_cfg_t cfg;
  int *defs;
  size_t h, l, body, exit; /* header, latch, body, and continuation blocks */
  size_t retired[8];
  size_t retired_count;
  int64_t hl, ll;   /* their labels */
  int64_t xl;       /* loop exit label */
  bool exit_needs_label;
  int iv;           /* induction phi */
  int64_t iv_init;
  int64_t iv_step;
  int bound;        /* bound operand of the header compare */
  int pred;         /* i64 value that decides the early exit */
  int hit;          /* monotone search predicate carried by the loop */
  bool early_break_exit;
  int exit_hit_phi;
  size_t exit_hit_phi_idx;
  bool invert;      /* hit fires on !pred rather than pred */
  bool quadratic_distance;
  int quad_state[3];
  int quad_stride[3];
  int quad_coordinate[3];
  int64_t quad_bias[3];
  bool quad_after_update[3];
  int quad_limit;
  int *state;       /* affine carried values */
  size_t nstate;
  int iota_dbg;     /* diagnostic copy of the lane-index vector */
  int lane_iota;    /* function-entry vector {0, 1, 2, 3} */
  int *vmap;        /* cloned value -> vector register */
  int *bcast;       /* invariant value -> hoisted broadcast */
  size_t value_cap;
  int64_t label_base;
} pk_t;

static int pk_emit(pk_t *p, nyr_op_t op, int a, int b, int c, int64_t imm,
                   nyr_cmp_t cmp) {
  nyr_inst_t in = {.op = op, .dst = -1, .a = a, .b = b, .c = c, .d = -1,
                   .e = -1, .f = -1, .imm = imm, .cmp = cmp};
  if (op == NYIR_ADD_I64 || op == NYIR_SUB_I64 || op == NYIR_CMP_I64 ||
      op == NYIR_AND_I64 || op == NYIR_CONST_I64)
    in.scalar_class = NYIR_SCALAR_I64_RAW;
  return nyr_ir_emit(p->f, in);
}

static bool pk_label(pk_t *p, int64_t label) {
  nyr_inst_t in = {.op = NYIR_LABEL, .dst = -1, .a = -1, .b = -1, .c = -1,
                   .d = -1, .e = -1, .f = -1, .imm = label};
  size_t before = p->f->len;
  nyr_ir_emit(p->f, in);
  return p->f->len == before + 1;
}

static bool pk_insert(pk_t *p, size_t at, nyr_inst_t in) {
  nyr_func_t *f = p->f;
  if (!f || at > f->len || f->len == SIZE_MAX)
    return false;
  if (f->len + 1 > f->cap) {
    size_t cap = f->cap ? f->cap * 2 : 64;
    if (cap < f->cap || cap < f->len + 1 ||
        cap > SIZE_MAX / sizeof(*f->data))
      return false;
    nyr_inst_t *data = realloc(f->data, cap * sizeof(*data));
    if (!data)
      return false;
    f->data = data;
    f->cap = cap;
  }
  memmove(&f->data[at + 1], &f->data[at], (f->len - at) * sizeof(*f->data));
  f->data[at] = in;
  f->len++;
  return true;
}

/*
 * Move a generated, side-effect-safe initialization range to function entry.
 * The lane-index vector is immutable for the function invocation, so doing
 * this once avoids rebuilding it in an enclosing loop for every packet.
 */
static bool pk_move_range_to_entry(nyr_func_t *f, size_t start, size_t end) {
  if (!f || start >= end || end > f->len)
    return false;
  size_t count = end - start;
  nyr_inst_t *tmp = malloc(count * sizeof(*tmp));
  if (!tmp)
    return false;
  memcpy(tmp, &f->data[start], count * sizeof(*tmp));
  memmove(&f->data[count], &f->data[0], start * sizeof(*f->data));
  memcpy(&f->data[0], tmp, count * sizeof(*tmp));
  free(tmp);
  return true;
}

static bool pk_br(pk_t *p, int64_t label) {
  nyr_inst_t in = {.op = NYIR_BR, .dst = -1, .a = -1, .b = -1, .c = -1,
                   .d = -1, .e = -1, .f = -1, .imm = label};
  size_t before = p->f->len;
  nyr_ir_emit(p->f, in);
  return p->f->len == before + 1;
}

static bool pk_br_if(pk_t *p, int cond, int64_t label) {
  nyr_inst_t in = {.op = NYIR_BR_IF, .dst = -1, .a = cond, .b = -1, .c = -1,
                   .d = -1, .e = -1, .f = -1, .imm = label};
  size_t before = p->f->len;
  nyr_ir_emit(p->f, in);
  return p->f->len == before + 1;
}

/*
 * Emit a two-incoming phi; returns its instruction index or -1.
 */
static int pk_phi2(pk_t *p, int64_t pred0, int v0) {
  nyr_inst_t in = {.op = NYIR_PHI, .dst = -1, .a = -1, .b = -1, .c = -1,
                   .d = -1, .e = -1, .f = -1};
  in.phi_incoming = calloc(2, sizeof(*in.phi_incoming));
  if (!in.phi_incoming)
    return -1;
  in.phi_incoming_len = 2;
  in.phi_incoming[0].predecessor_label = pred0;
  in.phi_incoming[0].value = v0;
  in.phi_incoming[1].predecessor_label = 0;
  in.phi_incoming[1].value = -1;
  int idx = nyr_ir_emit(p->f, in);
  if (idx < 0) {
    free(in.phi_incoming);
    return -1;
  }
  for (size_t at = p->f->len; at > 0; --at)
    if (p->f->data[at - 1].dst == idx)
      return (int)(at - 1);
  return -1;
}

static bool pk_is_term(const nyr_inst_t *in) {
  return in->op == NYIR_BR || in->op == NYIR_BR_IF || in->op == NYIR_RET ||
         in->op == NYIR_BR_INDIRECT;
}

static const nyr_inst_t *pk_def(const pk_t *p, int v) {
  if (v < 0 || v >= p->f->next_value || p->defs[v] < 0)
    return NULL;
  return &p->f->data[p->defs[v]];
}

static bool pk_const(const pk_t *p, int v, int64_t *out) {
  const nyr_inst_t *d = pk_def(p, v);
  if (!d || d->op != NYIR_CONST_I64)
    return false;
  *out = d->imm;
  return true;
}

static bool pk_quadratic_match(pk_t *p);

static size_t pk_block_of_inst(const pk_t *p, size_t inst) {
  for (size_t b = 0; b < p->cfg.block_count; ++b)
    if (inst >= p->cfg.block_start[b] && inst < p->cfg.block_end[b])
      return b;
  return (size_t)-1;
}

static const nyr_inst_t *pk_term(const pk_t *p, size_t b) {
  for (size_t i = p->cfg.block_end[b]; i > p->cfg.block_start[b]; --i)
    if (pk_is_term(&p->f->data[i - 1]))
      return &p->f->data[i - 1];
  return NULL;
}

/*
 * Matching
 */

/*
 * The i64 compare `iv < bound` inside the header condition.  Accept it either
 * directly or as one arm of `select(c, cmp, 0)`.
 */
static bool pk_header_pred(pk_t *p, int cond, int *cmp_out, int *sel_pred,
                           int64_t *bound_out) {
  const nyr_inst_t *d = pk_def(p, cond);
  if (!d)
    return false;
  if (d->op == NYIR_CMP_I64) {
    if (d->cmp != NYIR_CMP_LT)
      return false;
    *cmp_out = cond;
    *sel_pred = -1;
    *bound_out = d->b;
    return true;
  }
  if (d->op == NYIR_SELECT_I64) {
    int arms[2] = {d->b, d->c};
    for (int k = 0; k < 2; ++k) {
      const nyr_inst_t *c = pk_def(p, arms[k]);
      int64_t z = 0;
      if (c && c->op == NYIR_CMP_I64 &&
          c->cmp == NYIR_CMP_LT &&
          pk_const(p, arms[1 - k], &z) && z == 0) {
        *cmp_out = arms[k];
        *sel_pred = d->a;
        *bound_out = c->b;
        return true;
      }
    }
  }
  return false;
}

static bool pk_block_is_pure_bridge(const pk_t *p, size_t block, size_t *target) {
  if (!p || block >= p->cfg.block_count)
    return false;
  if (p->cfg.succ_offsets[block + 1] - p->cfg.succ_offsets[block] != 1)
    return false;
  const nyr_inst_t *term = pk_term(p, block);
  if (!term || term->op != NYIR_BR)
    return false;
  for (size_t i = p->cfg.block_start[block]; i < p->cfg.block_end[block]; ++i) {
    const nyr_inst_t *in = &p->f->data[i];
    if (in->op != NYIR_LABEL && in->op != NYIR_NOP && in->op != NYIR_BR)
      return false;
  }
  if (target)
    *target = p->cfg.succ_blocks[p->cfg.succ_offsets[block]];
  return true;
}

static bool pk_block_is_retired(const pk_t *p, size_t block) {
  for (size_t k = 0; k < p->retired_count; ++k)
    if (p->retired[k] == block)
      return true;
  return false;
}

static bool pk_match_candidate(pk_t *p, size_t header, size_t latch) {
  p->h = header;
  p->l = latch;
  if (getenv("NYTRIX_PACKETIZE_TRACE"))
    fprintf(stderr, "packetize: candidate header=%lld latch=%lld\n",
            (long long)p->cfg.block_label[p->h],
            (long long)p->cfg.block_label[p->l]);
  /*
   * The counted search body may branch once to set its hit state.
   */
  const nyr_inst_t *lt = pk_term(p, p->l);
  if (!lt || lt->op != NYIR_BR || lt->imm != p->cfg.block_label[p->h])
    PK_REJECT("loop is not a single-block search loop");
  p->hl = p->cfg.block_label[p->h];
  p->ll = p->cfg.block_label[p->l];
  size_t outside_preds = 0;
  for (size_t e = p->cfg.pred_offsets[p->h];
       e < p->cfg.pred_offsets[p->h + 1]; ++e)
    if (p->cfg.pred_blocks[e] != p->l)
      outside_preds++;
  if (outside_preds != 1)
    PK_REJECT("search loop must have one preheader");

  const nyr_inst_t *ht = pk_term(p, p->h);
  if (!ht || ht->op != NYIR_BR_IF)
    PK_REJECT("header does not end in a conditional branch");
  if (p->cfg.succ_offsets[p->h + 1] - p->cfg.succ_offsets[p->h] != 2)
    PK_REJECT("header does not have exactly two successors");
  size_t s0 = p->cfg.succ_blocks[p->cfg.succ_offsets[p->h]];
  size_t s1 = p->cfg.succ_blocks[p->cfg.succ_offsets[p->h] + 1];
  if (getenv("NYTRIX_PACKETIZE_TRACE"))
    fprintf(stderr, "packetize: header succ %zu:L%lld %zu:L%lld target=L%lld\n",
            s0, (long long)p->cfg.block_label[s0], s1,
            (long long)p->cfg.block_label[s1], (long long)ht->imm);
  size_t exit_block = s0, body = s1;
  bool split_hit = s0 != p->l && s1 != p->l;
  const nyr_inst_t *bt = NULL;
  size_t branch0 = (size_t)-1, branch1 = (size_t)-1;
  size_t miss_bridge = SIZE_MAX, hit_bridge = SIZE_MAX;
  bool early_invert = false;
  if (!split_hit) {
    body = p->l;
    exit_block = s0 == p->l ? s1 : s0;
  } else {
    if (p->cfg.succ_offsets[body + 1] - p->cfg.succ_offsets[body] != 2) {
      body = s0;
      exit_block = s1;
    }
    if (body == p->l || body == p->h || exit_block == p->l ||
        p->cfg.succ_offsets[body + 1] - p->cfg.succ_offsets[body] != 2)
      PK_REJECT("header does not select a conditional body");
    bt = pk_term(p, body);
    if (!bt || bt->op != NYIR_BR_IF)
      PK_REJECT("search body has no hit branch");
    branch0 = p->cfg.succ_blocks[p->cfg.succ_offsets[body]];
    branch1 = p->cfg.succ_blocks[p->cfg.succ_offsets[body] + 1];
    const nyr_inst_t *b0t = pk_term(p, branch0);
    const nyr_inst_t *b1t = pk_term(p, branch1);
    bool merge_at_latch = b0t && b1t && b0t->op == NYIR_BR &&
                          b1t->op == NYIR_BR && b0t->imm == p->ll &&
                          b1t->imm == p->ll;
    if (merge_at_latch) {
      const size_t branch_blocks[] = {branch0, branch1};
      for (size_t branch = 0; branch < 2; ++branch)
        for (size_t i = p->cfg.block_start[branch_blocks[branch]];
             i < p->cfg.block_end[branch_blocks[branch]]; ++i) {
          const nyr_inst_t *in = &p->f->data[i];
          if (in->op != NYIR_LABEL && in->op != NYIR_NOP &&
              in->op != NYIR_PHI && in->op != NYIR_BR)
            PK_REJECT("conditional hit branches have side effects");
        }
    } else if ((branch0 == p->l || branch1 == p->l) &&
               pk_block_is_pure_bridge(p, p->l, NULL)) {
      /*
       * Support structured two-exit early-break loops where header miss and
       * body hit jump (directly or through empty bridge blocks) to an exit
       * block holding `hit = phi(miss: 0, hit: 1)`.
       */
      size_t miss_arm = exit_block;
      size_t hit_arm = branch0 == p->l ? branch1 : branch0;
      size_t miss_to = SIZE_MAX, hit_to = SIZE_MAX;
      bool miss_pure = miss_arm != p->h && miss_arm != body &&
                       miss_arm != p->l &&
                       pk_block_is_pure_bridge(p, miss_arm, &miss_to);
      bool hit_pure = hit_arm != p->h && hit_arm != body &&
                      hit_arm != p->l &&
                      pk_block_is_pure_bridge(p, hit_arm, &hit_to);
      size_t resolved_exit = SIZE_MAX;
      int64_t miss_src_lbl = -1, hit_src_lbl = -1;
      if (miss_pure && hit_pure && miss_to == hit_to) {
        resolved_exit = miss_to;
        miss_bridge = miss_arm;
        hit_bridge = hit_arm;
        miss_src_lbl = p->cfg.block_label[miss_arm];
        hit_src_lbl = p->cfg.block_label[hit_arm];
      } else if (miss_pure && miss_to == hit_arm) {
        resolved_exit = hit_arm;
        miss_bridge = miss_arm;
        miss_src_lbl = p->cfg.block_label[miss_arm];
        hit_src_lbl = p->cfg.block_label[body];
      } else if (hit_pure && hit_to == miss_arm) {
        resolved_exit = miss_arm;
        hit_bridge = hit_arm;
        miss_src_lbl = p->hl;
        hit_src_lbl = p->cfg.block_label[hit_arm];
      } else if (miss_arm == hit_arm) {
        resolved_exit = miss_arm;
        miss_src_lbl = p->hl;
        hit_src_lbl = p->cfg.block_label[body];
      }
      if (resolved_exit >= p->cfg.block_count || resolved_exit == p->h ||
          resolved_exit == body || resolved_exit == p->l ||
          miss_src_lbl < 0 || hit_src_lbl < 0 ||
          miss_src_lbl == hit_src_lbl)
        PK_REJECT("early-break exits do not converge at a common block");
      if (p->cfg.pred_offsets[resolved_exit + 1] -
              p->cfg.pred_offsets[resolved_exit] != 2)
        PK_REJECT("early-break exit has unexpected predecessors");
      int ephi = -1;
      size_t ephi_idx = SIZE_MAX;
      size_t phi_cnt = 0;
      for (size_t i = p->cfg.block_start[resolved_exit];
           i < p->cfg.block_end[resolved_exit]; ++i) {
        const nyr_inst_t *in = &p->f->data[i];
        if (in->op != NYIR_PHI)
          continue;
        ++phi_cnt;
        if (in->phi_incoming_len == 2) {
          int64_t mval = -1, hval = -1;
          for (size_t k = 0; k < 2; ++k) {
            int64_t cv = -1;
            if (!pk_const(p, in->phi_incoming[k].value, &cv))
              continue;
            if (in->phi_incoming[k].predecessor_label == miss_src_lbl)
              mval = cv;
            else if (in->phi_incoming[k].predecessor_label == hit_src_lbl)
              hval = cv;
          }
          if (mval == 0 && hval == 1) {
            ephi = in->dst;
            ephi_idx = i;
          }
        }
      }
      if (phi_cnt != 1 || ephi < 0)
        PK_REJECT("early-break exit phi must be hit=phi(miss:0, hit:1)");
      exit_block = resolved_exit;
      p->early_break_exit = true;
      p->exit_hit_phi = ephi;
      p->exit_hit_phi_idx = ephi_idx;
      early_invert = p->cfg.block_label[hit_arm] != bt->imm;
    } else {
      PK_REJECT("hit branches do not rejoin at the latch");
    }
  }

  /*
   * Packed i64 multiply is legal here even when AVX2 must synthesize it from
   * 32-bit partial products.  Keep cost modeling separate from legality: a
   * target with a profitable range proof can select VPMULDQ, while generic
   * targets retain the exact wrapping-i64 lowering.
   */
  p->body = body;
  p->exit = exit_block;
  p->retired[p->retired_count++] = p->h;
  if (split_hit && !p->early_break_exit) {
    p->retired[p->retired_count++] = body;
    p->retired[p->retired_count++] = branch0;
    p->retired[p->retired_count++] = branch1;
    p->retired[p->retired_count++] = p->l;
  } else if (split_hit && p->early_break_exit) {
    p->retired[p->retired_count++] = body;
    p->retired[p->retired_count++] = p->l;
    if (miss_bridge != SIZE_MAX)
      p->retired[p->retired_count++] = miss_bridge;
    if (hit_bridge != SIZE_MAX)
      p->retired[p->retired_count++] = hit_bridge;
  } else {
    p->retired[p->retired_count++] = body;
  }
  p->xl = p->cfg.block_label[exit_block];
  p->exit_needs_label = p->xl < 0;
  if (!p->early_break_exit) {
    if (p->cfg.pred_offsets[exit_block + 1] -
            p->cfg.pred_offsets[exit_block] !=
        1 || p->cfg.pred_blocks[p->cfg.pred_offsets[exit_block]] != p->h)
      PK_REJECT("exit continuation must have only the loop-header predecessor");
    for (size_t i = p->cfg.block_start[exit_block];
         i < p->cfg.block_end[exit_block]; ++i)
      if (p->f->data[i].op == NYIR_PHI)
        PK_REJECT("exit continuation with existing phis is unsupported");
  }

  int cmp_value = -1, sel_pred = -1;
  if (!pk_header_pred(p, ht->a, &cmp_value, &sel_pred, &(int64_t){0}))
    PK_REJECT("header condition is not a bound compare");

  /*
   * Match the induction update, including a branch-merged stop value.
   */
  int iv = -1, pred = -1;
  int64_t init = 0, iv_step = 1;
  bool have_init = false;
  int64_t stop_label = -1;
  int stop_pred = -1;
  bool stop_on_true = false;
  int bound = -1;
  const nyr_inst_t *cmp = pk_def(p, cmp_value);
  for (size_t i = p->cfg.block_start[p->h]; i < p->cfg.block_end[p->h]; ++i) {
    const nyr_inst_t *in = &p->f->data[i];
    if (in->op != NYIR_PHI || in->dst != cmp->a)
      continue;
    /*
     * Resolve the incoming initial value before examining the latch. PHI
     * incoming order is not required to put the preheader first.
     */
    int64_t phi_init = 0;
    bool phi_have_init = false;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].predecessor_label != p->ll)
        phi_have_init = pk_const(p, in->phi_incoming[k].value, &phi_init);
    if (!phi_have_init)
      continue;
    init = phi_init;
    have_init = true;
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      int64_t pl = in->phi_incoming[k].predecessor_label;
      int val = in->phi_incoming[k].value;
      if (pl != p->ll) {
        continue;
      }
      const nyr_inst_t *up = pk_def(p, val);
      int64_t c0 = 0;
      if (up && up->op == NYIR_ADD_I64 &&
          (up->a == in->dst || up->b == in->dst)) {
        int other = up->a == in->dst ? up->b : up->a;
        if (pk_const(p, other, &c0) && c0 > 0 && in->dst == cmp->a) {
          iv = in->dst;
          iv_step = c0;
          bound = cmp->b;
          pred = p->early_break_exit && bt ? bt->a : sel_pred;
        }
      } else if (up && up->op == NYIR_SELECT_I64) {
        int arms[2] = {up->b, up->c};
        for (int a = 0; a < 2; ++a) {
          const nyr_inst_t *ad = pk_def(p, arms[a]);
          if (!ad || ad->op != NYIR_ADD_I64 ||
              (ad->a != in->dst && ad->b != in->dst))
            continue;
          int other = ad->a == in->dst ? ad->b : ad->a;
          if (!pk_const(p, other, &c0) || c0 <= 0)
            continue;
          if (in->dst != cmp->a)
            continue;
          int64_t k0 = 0;
          int64_t bound_value = 0;
          if (!pk_const(p, arms[1 - a], &k0) ||
              !pk_const(p, cmp->b, &bound_value) || k0 < bound_value)
            continue;
          iv = in->dst;
          iv_step = c0;
          bound = cmp->b;
          pred = up->a;
          stop_pred = up->a;
          stop_on_true = a == 1;
        }
      } else if (up && up->op == NYIR_ADD_I64) {
        int64_t one = 0;
        int merge_value = up->a == in->dst ? up->b : up->a;
        if (pk_const(p, up->b, &one) && one == 1 && up->a != in->dst)
          merge_value = up->a;
        else if (!pk_const(p, up->a, &one) || one != 1 || up->b == in->dst)
          continue;
        const nyr_inst_t *merge = pk_def(p, merge_value);
        if (!merge || merge->op != NYIR_PHI ||
            merge->phi_incoming_len != 2 || in->dst != cmp->a)
          continue;
        int64_t stop = 0, bound_value = 0, candidate_label = -1;
        bool has_iv = false, has_stop = false;
        for (size_t m = 0; m < merge->phi_incoming_len; ++m) {
          int64_t stop_candidate = 0;
          if (merge->phi_incoming[m].value == in->dst)
            has_iv = true;
          if (pk_const(p, merge->phi_incoming[m].value, &stop_candidate) &&
              stop_candidate >= 0 && stop_candidate >= init) {
            stop = stop_candidate;
            candidate_label = merge->phi_incoming[m].predecessor_label;
            has_stop = true;
          }
        }
        if (has_iv && has_stop && pk_const(p, cmp->b, &bound_value) &&
            stop >= bound_value && stop < INT64_MAX && init <= bound_value) {
          iv = in->dst;
          iv_step = 1;
          bound = cmp->b;
          pred = bt ? bt->a : sel_pred;
          stop_label = candidate_label;
        }
      }
    }
  }
  if (p->cfg.block_label[body] < 0 || ht->imm != p->cfg.block_label[body])
    PK_REJECT("the true header edge does not enter the search body");
  if (iv < 0 || bound < 0 || !have_init || pred < 0 || iv_step <= 0)
    PK_REJECT("induction is not a counted search");
  int64_t bound_constant = 0;
  if (!pk_const(p, bound, &bound_constant) || init < 0 ||
      bound_constant < init ||
      (bound_constant - init) % iv_step != 0 ||
      (bound_constant - init) / iv_step > INT64_MAX - PK_LANES)
    PK_REJECT("packet trip count can overflow");
  if (sel_pred >= 0 && sel_pred != pred)
    PK_REJECT("header guard and induction use different predicates");
  /*
   * A constant bound is the ideal case; only a bound computed inside the
   * loop disqualifies the transform.
   */
  if (!pk_const(p, bound, &(int64_t){0}) &&
      (bound == iv || (bound >= 0 && p->defs[bound] >= 0))) {
    size_t bb = pk_block_of_inst(p, (size_t)p->defs[bound]);
    if (pk_block_is_retired(p, bb) || bb == p->body)
      PK_REJECT("bound is not loop-invariant");
  }
  if (pk_def(p, pred) &&
      pk_block_of_inst(p, (size_t)p->defs[pred]) != p->body)
    PK_REJECT("early-exit predicate is not computed in the body");
  p->iv = iv;
  p->iv_init = init;
  p->iv_step = iv_step;
  p->bound = bound;
  p->pred = pred;

  /*
   * Carried state: affine recurrences only; exactly one monotone hit phi.
   */
  size_t cap = p->cfg.block_end[p->h] - p->cfg.block_start[p->h] + 1;
  p->state = calloc(cap, sizeof(int));
  if (!p->state)
    return false;
  p->nstate = 0;
  int hit = p->early_break_exit ? p->exit_hit_phi : -1;
  if (p->early_break_exit) {
    p->hit = hit;
    p->invert = early_invert;
  }
  for (size_t i = p->cfg.block_start[p->h]; i < p->cfg.block_end[p->h]; ++i) {
    const nyr_inst_t *in = &p->f->data[i];
    if (in->op != NYIR_PHI)
      continue;
    if (in->dst == iv) {
      int iv_upd = -1;
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        if (in->phi_incoming[k].predecessor_label == p->ll)
          iv_upd = in->phi_incoming[k].value;
      bool body_uses_iv = false;
      for (size_t j = p->cfg.block_start[p->body];
           j < p->cfg.block_end[p->body]; ++j) {
        const nyr_inst_t *bi = &p->f->data[j];
        if ((iv_upd >= 0 && (int)j == p->defs[iv_upd]) || pk_is_term(bi))
          continue;
        if (bi->a == iv || bi->b == iv || bi->c == iv ||
            bi->d == iv || bi->e == iv || bi->f == iv) {
          body_uses_iv = true;
          break;
        }
      }
      if (body_uses_iv)
        p->state[p->nstate++] = in->dst;
      continue;
    }
    int val = -1;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].predecessor_label == p->ll)
        val = in->phi_incoming[k].value;
    const nyr_inst_t *up = pk_def(p, val);
    if (!up)
      PK_REJECT("carried value has no update");
    if (up->op == NYIR_ADD_I64 && (up->a == in->dst || up->b == in->dst)) {
      int s = up->a == in->dst ? up->b : up->a;
      const nyr_inst_t *sd = pk_def(p, s);
      if (sd) {
        size_t stride_block = pk_block_of_inst(p, (size_t)p->defs[s]);
        for (size_t k = 0; k < p->retired_count; ++k)
          if (stride_block == p->retired[k])
            PK_REJECT("carried stride is not loop-invariant");
      }
      p->state[p->nstate++] = in->dst;
      continue;
    }
    if (up->op == NYIR_SELECT_I64 && (up->b == in->dst || up->c == in->dst)) {
      bool self_true = up->b == in->dst;
      int karm = self_true ? up->c : up->b;
      int64_t k0 = 0;
      if (!pk_const(p, karm, &k0) || k0 != 1)
        PK_REJECT("hit predicate does not become one");
      if (up->a != pred ||
          (stop_pred >= 0 && (stop_pred != up->a || stop_on_true == self_true)) ||
          (stop_label >= 0 &&
           (!bt || ((stop_label == bt->imm) == self_true))))
        PK_REJECT("hit and stop predicates disagree");
      if (hit >= 0)
        PK_REJECT("loop carries two hit predicates");
      int64_t h0 = 0;
      int initial = -1;
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        if (in->phi_incoming[k].predecessor_label != p->ll)
          initial = in->phi_incoming[k].value;
      if (!pk_const(p, initial, &h0) || h0 != 0)
        PK_REJECT("hit predicate does not start at zero");
      hit = in->dst;
      p->hit = hit;
      p->invert = self_true; /* becomes 1 when the predicate is false */
      continue;
    }
    if (up->op == NYIR_PHI && up->phi_incoming_len == 2) {
      int64_t hit_value = 0, initial_hit = 0;
      bool found_hit = false, found_self = false;
      int64_t hit_label = -1;
      for (size_t k = 0; k < up->phi_incoming_len; ++k) {
        int64_t c0 = 0;
        int value = up->phi_incoming[k].value;
        if (value == in->dst) {
          found_self = true;
          continue;
        }
        if (pk_const(p, value, &c0) && c0 == 1) {
          found_hit = true;
          hit_value = c0;
          hit_label = up->phi_incoming[k].predecessor_label;
        }
      }
      (void)hit_value;
      int initial = -1;
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        if (in->phi_incoming[k].predecessor_label != p->ll)
          initial = in->phi_incoming[k].value;
      if (found_self && found_hit &&
          pk_const(p, initial, &initial_hit) &&
          initial_hit == 0) {
        if (hit >= 0)
          PK_REJECT("loop carries two hit predicates");
        hit = in->dst;
        p->hit = hit;
        if (!bt)
          PK_REJECT("merged hit state has no conditional body");
        if (stop_label >= 0 && stop_label != hit_label)
          PK_REJECT("hit and stop edges disagree");
        p->invert = hit_label != bt->imm;
        if (hit_label != p->cfg.block_label[branch0] &&
            hit_label != p->cfg.block_label[branch1])
          PK_REJECT("hit update is not controlled by the body branch");
        continue;
      }
    }
    PK_REJECT("carried value is neither affine nor the hit predicate");
  }
  if (p->nstate == 0 || hit < 0)
    PK_REJECT("loop has no affine state or no hit predicate");

  p->quadratic_distance = pk_quadratic_match(p);
  if (p->quadratic_distance && getenv("NYTRIX_PACKETIZE_TRACE"))
    fprintf(stderr, "packetize: affine squared-distance recurrence enabled\n");

  /*
   * Nothing but `hit` may escape the loop, and no phi outside may consume a
   * loop value: the packet exit becomes the only edge into the exit block.
   */
  for (size_t i = 0; i < p->f->len; ++i) {
    const nyr_inst_t *in = &p->f->data[i];
    if (pk_is_term(in))
      continue;
    int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (int k = 0; k < 6; ++k) {
      int v = ops[k];
      if (v < 0 || v >= p->f->next_value || p->defs[v] < 0)
        continue;
      if (v == hit)
        continue;
      size_t db = pk_block_of_inst(p, (size_t)p->defs[v]);
      if (!pk_block_is_retired(p, db) && db != p->body)
        continue;
      size_t ub = pk_block_of_inst(p, i);
      if (!pk_block_is_retired(p, ub) && ub != p->body)
        PK_REJECT("loop value escapes to the exit");
    }
    if (in->op == NYIR_PHI) {
      if (p->early_break_exit && i == p->exit_hit_phi_idx)
        continue;
      size_t pb = pk_block_of_inst(p, i);
      if (pk_block_is_retired(p, pb) || pb == p->body)
        continue; /* the loop's own phis are expected to be fed from it */
      for (size_t k = 0; k < in->phi_incoming_len; ++k) {
        int v = in->phi_incoming[k].value;
        if (v < 0 || v >= p->f->next_value || p->defs[v] < 0)
          continue;
        size_t db = pk_block_of_inst(p, (size_t)p->defs[v]);
        if (pk_block_is_retired(p, db) || db == p->body)
          PK_REJECT("exit phi is fed from inside the loop");
      }
    }
  }
  return true;
}

static bool pk_match(pk_t *p) {
  for (size_t b = 0; b < p->cfg.block_count; ++b)
    for (size_t e = p->cfg.succ_offsets[b]; e < p->cfg.succ_offsets[b + 1];
         ++e) {
      if (!p->cfg.backedge_edges[e])
        continue;
      /*
       * A rejected loop can have already populated the retired-block list.
       */
      free(p->state);
      p->state = NULL;
      p->nstate = 0;
      p->retired_count = 0;
      p->h = p->l = p->body = p->exit = SIZE_MAX;
      p->hl = p->ll = p->xl = -1;
      p->exit_needs_label = false;
      p->iv = p->bound = p->pred = p->hit = -1;
      p->iv_init = 0;
      p->iv_step = 1;
      p->early_break_exit = false;
      p->exit_hit_phi = -1;
      p->exit_hit_phi_idx = SIZE_MAX;
      p->invert = false;
      if (pk_match_candidate(p, p->cfg.succ_blocks[e], b))
        return true;
      free(p->state);
      p->state = NULL;
    }
  return false;
}

/*
 * Transform
 */

/*
 * An operand is mappable when it is already vectorized, defined outside the
 * loop, or a parameter/constant.  In-loop values that were never mapped are
 * loop machinery the packet loop recomputes.
 */
static bool pk_ready(pk_t *p, int v) {
  if (v < 0)
    return true;
  if (v < (int)p->value_cap && (p->vmap[v] >= 0 || p->bcast[v] >= 0))
    return true;
  if (v >= p->f->next_value || p->defs[v] < 0)
    return true;
  size_t b = pk_block_of_inst(p, (size_t)p->defs[v]);
  return b != p->h && b != p->l && b != p->body;
}

/*
 * Recover a conservative signed interval for packetized arithmetic.  The
 * important case is a loop-carried affine value whose stride is invariant
 * but not constant (for example a ray coordinate stepped by a bounded outer
 * induction variable).  Such a value may use VPMULDQ only after this proves
 * every scalar lane value fits signed i32; otherwise the exact wrapping-i64
 * AVX2 lowering remains in use.
 */
static bool pk_range(pk_t *p, int value, unsigned depth, nyr_range_t *out);

static bool pk_range_phi(pk_t *p, int value, size_t use_pc, unsigned depth,
                         nyr_range_t *out) {
  if (value == p->iv) {
    int64_t bound = 0;
    if (!pk_const(p, p->bound, &bound) || bound <= p->iv_init ||
        p->iv_step <= 0)
      return false;
    *out = (nyr_range_t){.has_min = true, .has_max = true,
                         .min = p->iv_init, .max = bound - p->iv_step};
    return true;
  }
  for (size_t k = 0; k < p->nstate; ++k) {
    if (p->state[k] != value)
      continue;
    const nyr_inst_t *phi = pk_def(p, value);
    if (!phi || phi->op != NYIR_PHI)
      return false;
    int initial = -1, stride = -1;
    for (size_t e = 0; e < phi->phi_incoming_len; ++e) {
      int incoming = phi->phi_incoming[e].value;
      if (phi->phi_incoming[e].predecessor_label == p->ll) {
        const nyr_inst_t *up = pk_def(p, incoming);
        if (!up || up->op != NYIR_ADD_I64)
          return false;
        if (up->a == value)
          stride = up->b;
        else if (up->b == value)
          stride = up->a;
        else
          return false;
      } else {
        initial = incoming;
      }
    }
    nyr_range_t first = {0}, delta = {0};
    int64_t bound = 0;
    if (initial < 0 || stride < 0 ||
        !pk_range(p, initial, depth + 1, &first) ||
        !pk_range(p, stride, depth + 1, &delta) ||
        !first.has_min || !first.has_max || !delta.has_min ||
        !delta.has_max || !pk_const(p, p->bound, &bound) ||
        bound < p->iv_init || p->iv_step <= 0)
      return false;
    /*
     * Include the final body update and a conservative packet boundary.
     */
    ny_i128 count = ((ny_i128)bound - p->iv_init) / p->iv_step + 2;
    ny_i128 lo = (ny_i128)first.min +
                 (delta.min < 0 ? count * delta.min : 0);
    ny_i128 hi = (ny_i128)first.max +
                 (delta.max > 0 ? count * delta.max : 0);
    if (lo < INT64_MIN || hi > INT64_MAX)
      return false;
    *out = (nyr_range_t){.has_min = true, .has_max = true,
                         .min = (int64_t)lo, .max = (int64_t)hi};
    return true;
  }

  int di = value >= 0 && value < p->f->next_value ? p->defs[value] : -1;
  if (di < 0 || (size_t)di >= p->f->len)
    return false;
  const nyr_inst_t *phi = &p->f->data[(size_t)di];
  size_t header = pk_block_of_inst(p, (size_t)di);
  if (phi->op != NYIR_PHI || header >= p->cfg.block_count ||
      phi->phi_incoming_len != 2 ||
      phi->phi_incoming_len != p->cfg.pred_offsets[header + 1] -
                                   p->cfg.pred_offsets[header])
    return false;

  int initial = -1, stride = -1;
  size_t preheader = (size_t)-1;
  for (size_t e = 0; e < phi->phi_incoming_len; ++e) {
    size_t pred = (size_t)-1;
    if (!nyr_cfg_block_for_label(&p->cfg,
                                 phi->phi_incoming[e].predecessor_label,
                                 &pred))
      return false;
    if (nyr_cfg_is_backedge(&p->cfg, pred, header)) {
      const nyr_inst_t *up = pk_def(p, phi->phi_incoming[e].value);
      if (!up || up->op != NYIR_ADD_I64)
        return false;
      if (up->a == value)
        stride = up->b;
      else if (up->b == value)
        stride = up->a;
      else
        return false;
    } else {
      initial = phi->phi_incoming[e].value;
      preheader = pred;
    }
  }
  if (initial < 0 || stride < 0 || preheader >= p->cfg.block_count)
    return false;
  nyr_range_t first = {0}, delta = {0};
  if (!pk_range(p, initial, depth + 1, &first) ||
      !pk_range(p, stride, depth + 1, &delta) || !first.has_min ||
      !first.has_max || !delta.has_min || !delta.has_max)
    return false;

  const nyr_inst_t *term = pk_term(p, header);
  if (!term || term->op != NYIR_BR_IF || term->a < 0 ||
      !nyr_cfg_dominates(&p->cfg, header, p->cfg.inst_block[use_pc]))
    return false;
  const nyr_inst_t *cond = pk_def(p, term->a);
  if (!cond || cond->op != NYIR_CMP_I64)
    return false;
  size_t true_block = (size_t)-1, false_block = (size_t)-1;
  if (!nyr_cfg_block_for_label(&p->cfg, term->imm, &true_block))
    return false;
  for (size_t e = p->cfg.succ_offsets[header];
       e < p->cfg.succ_offsets[header + 1]; ++e) {
    size_t succ = p->cfg.succ_blocks[e];
    if (succ != true_block)
      false_block = succ;
  }
  if (false_block >= p->cfg.block_count)
    return false;
  bool take_true = nyr_cfg_dominates(&p->cfg, true_block,
                                     p->cfg.inst_block[use_pc]);
  bool take_false = nyr_cfg_dominates(&p->cfg, false_block,
                                      p->cfg.inst_block[use_pc]);
  if (take_true == take_false)
    return false;
  int64_t limit = 0;
  nyr_cmp_t cmp = cond->cmp;
  if (cond->a != value || !pk_const(p, cond->b, &limit))
    return false;
  if (take_false) {
    if (cmp == NYIR_CMP_LT) cmp = NYIR_CMP_GE;
    else if (cmp == NYIR_CMP_LE) cmp = NYIR_CMP_GT;
    else if (cmp == NYIR_CMP_GT) cmp = NYIR_CMP_LE;
    else if (cmp == NYIR_CMP_GE) cmp = NYIR_CMP_LT;
    else return false;
  }
  ny_i128 lo, hi;
  if (cmp == NYIR_CMP_LT && delta.min > 0) {
    lo = first.min;
    hi = limit - 1;
  } else if (cmp == NYIR_CMP_LE && delta.min > 0) {
    lo = first.min;
    hi = limit;
  } else if (cmp == NYIR_CMP_GT && delta.max < 0) {
    lo = limit + 1;
    hi = first.max;
  } else if (cmp == NYIR_CMP_GE && delta.max < 0) {
    lo = limit;
    hi = first.max;
  } else {
    return false;
  }
  if (lo < INT64_MIN || hi > INT64_MAX || lo > hi)
    return false;
  *out = (nyr_range_t){.has_min = true, .has_max = true,
                       .min = (int64_t)lo, .max = (int64_t)hi};
  return true;
}

static bool pk_range(pk_t *p, int value, unsigned depth, nyr_range_t *out) {
  if (!p || !out || value < 0 || value >= p->f->next_value || depth > 24)
    return false;
  int64_t constant = 0;
  if (pk_const(p, value, &constant)) {
    *out = (nyr_range_t){.has_min = true, .has_max = true,
                         .min = constant, .max = constant};
    return true;
  }
  int di = p->defs[value];
  if (di < 0 || (size_t)di >= p->f->len)
    return false;
  const nyr_inst_t *in = &p->f->data[(size_t)di];
  if (in->op == NYIR_COPY)
    return pk_range(p, in->a, depth + 1, out);
  if (in->op == NYIR_PHI)
    return pk_range_phi(p, value, (size_t)di, depth + 1, out);
  nyr_range_t a = {0}, b = {0};
  if (!pk_range(p, in->a, depth + 1, &a) || !a.has_min || !a.has_max)
    return in->range.has_min && in->range.has_max
               ? (*out = in->range, true)
               : false;
  if (in->op == NYIR_SAR_I64 || in->op == NYIR_SHL_I64) {
    if (!pk_range(p, in->b, depth + 1, &b) || !b.has_min || !b.has_max ||
        b.min != b.max || b.min < 0 || b.min > 62)
      return false;
    if (in->op == NYIR_SAR_I64) {
      if (a.min < 0)
        return false; /* logical and arithmetic shifts agree on this range */
      out->min = a.min >> (unsigned)b.min;
      out->max = a.max >> (unsigned)b.min;
    } else {
      ny_i128 scale = (ny_i128)1 << (unsigned)b.min;
      ny_i128 lo = (ny_i128)a.min * scale;
      ny_i128 hi = (ny_i128)a.max * scale;
      if (lo < INT64_MIN || hi > INT64_MAX)
        return false;
      out->min = (int64_t)lo;
      out->max = (int64_t)hi;
    }
    out->has_min = out->has_max = true;
    return true;
  }
  if (in->op == NYIR_SELECT_I64) {
    if (!pk_range(p, in->c, depth + 1, &b) || !b.has_min || !b.has_max)
      return false;
    *out = (nyr_range_t){.has_min = true, .has_max = true,
                         .min = a.min < b.min ? a.min : b.min,
                         .max = a.max > b.max ? a.max : b.max};
    return true;
  }
  if (!pk_range(p, in->b, depth + 1, &b) || !b.has_min || !b.has_max)
    return in->range.has_min && in->range.has_max
               ? (*out = in->range, true)
               : false;
  ny_i128 lo = 0, hi = 0;
  switch (in->op) {
  case NYIR_ADD_I64:
    lo = (ny_i128)a.min + b.min; hi = (ny_i128)a.max + b.max; break;
  case NYIR_SUB_I64:
    lo = (ny_i128)a.min - b.max; hi = (ny_i128)a.max - b.min; break;
  case NYIR_MUL_I64: {
    ny_i128 products[4] = {(ny_i128)a.min * b.min,
                            (ny_i128)a.min * b.max,
                            (ny_i128)a.max * b.min,
                            (ny_i128)a.max * b.max};
    lo = hi = products[0];
    for (size_t k = 1; k < 4; ++k) {
      if (products[k] < lo) lo = products[k];
      if (products[k] > hi) hi = products[k];
    }
    break;
  }
  default:
    return in->range.has_min && in->range.has_max
               ? (*out = in->range, true)
               : false;
  }
  if (lo < INT64_MIN || hi > INT64_MAX)
    return false;
  *out = (nyr_range_t){.has_min = true, .has_max = true,
                       .min = (int64_t)lo, .max = (int64_t)hi};
  return true;
}

static bool pk_square_terms(pk_t *p, int value, int terms[3], size_t *count,
                            unsigned depth) {
  if (depth > 8)
    return false;
  const nyr_inst_t *in = pk_def(p, value);
  if (!in)
    return false;
  if (in->op == NYIR_ADD_I64)
    return pk_square_terms(p, in->a, terms, count, depth + 1) &&
           pk_square_terms(p, in->b, terms, count, depth + 1);
  if (in->op != NYIR_MUL_I64 || in->a != in->b || *count >= 3)
    return false;
  terms[(*count)++] = in->a;
  return true;
}

static bool pk_square_axis(pk_t *p, int coordinate, size_t *axis,
                           int64_t *bias, bool *after_update) {
  const nyr_inst_t *expr = pk_def(p, coordinate);
  int base = coordinate;
  int64_t addend = 0;
  if (expr && (expr->op == NYIR_ADD_I64 || expr->op == NYIR_SUB_I64)) {
    if (expr->op == NYIR_ADD_I64 && pk_const(p, expr->a, &addend)) {
      base = expr->b;
    } else if (pk_const(p, expr->b, &addend)) {
      base = expr->a;
      if (expr->op == NYIR_SUB_I64) {
        if (addend == INT64_MIN)
          return false;
        addend = -addend;
      }
    }
  }
  for (size_t k = 0; k < p->nstate; ++k) {
    const nyr_inst_t *phi = pk_def(p, p->state[k]);
    int update = -1;
    if (!phi || phi->op != NYIR_PHI)
      continue;
    for (size_t e = 0; e < phi->phi_incoming_len; ++e)
      if (phi->phi_incoming[e].predecessor_label == p->ll)
        update = phi->phi_incoming[e].value;
    if (base == update || base == p->state[k]) {
      *axis = k;
      *bias = addend;
      *after_update = base == update;
      return true;
    }
  }
  return false;
}

/*
 * Recognize an exact sum of squares over three affine loop-carried values.
 * For such a search, q(t) = A*t*t + B*t + C, so the vector of adjacent
 * distances can advance by its first difference and the first difference by
 * the constant second difference. Require conservative range proofs before
 * replacing the original modular i64 arithmetic with this recurrence.
 */
static bool pk_quadratic_match(pk_t *p) {
  const nyr_inst_t *cmp = pk_def(p, p->pred);
  int64_t limit = 0;
  if (getenv("NYTRIX_PACKETIZE_TRACE"))
    fprintf(stderr, "packetize: quadratic probe pred=%d states=%zu op=%d cmp=%d\n",
            p->pred, p->nstate, cmp ? (int)cmp->op : -1,
            cmp ? (int)cmp->cmp : -1);
  if (!cmp || cmp->op != NYIR_CMP_I64 ||
      !((cmp->cmp == NYIR_CMP_LT && !p->invert) ||
        (cmp->cmp == NYIR_CMP_GE && p->invert)) ||
      !pk_const(p, cmp->b, &limit) || limit < 0)
    return false;

  int *stride = calloc(p->nstate, sizeof(*stride));
  if (!stride) {
    free(stride);
    return false;
  }
  for (size_t k = 0; k < p->nstate; ++k) {
    const nyr_inst_t *phi = pk_def(p, p->state[k]);
    int update = -1;
    if (!phi || phi->op != NYIR_PHI)
      return false;
    for (size_t e = 0; e < phi->phi_incoming_len; ++e)
      if (phi->phi_incoming[e].predecessor_label == p->ll)
        update = phi->phi_incoming[e].value;
    const nyr_inst_t *up = pk_def(p, update);
    if (!up || up->op != NYIR_ADD_I64 ||
        (up->a != p->state[k] && up->b != p->state[k]))
      goto reject;
    stride[k] = up->a == p->state[k] ? up->b : up->a;
  }
  int terms[3] = {-1, -1, -1};
  size_t count = 0;
  if (!pk_square_terms(p, cmp->a, terms, &count, 0) || count != 3)
    goto reject;

  ny_i128 sum_squares_max = 0;
  ny_i128 slope_max = 0;
  bool axis_seen[3] = {false, false, false};
  for (size_t term = 0; term < 3; ++term) {
    size_t axis = 0;
    int64_t bias = 0;
    bool after_update = false;
    if (!pk_square_axis(p, terms[term], &axis, &bias, &after_update) ||
        axis >= p->nstate || axis >= 3 || axis_seen[axis])
      goto reject;
    axis_seen[axis] = true;
    nyr_range_t coord = {0}, step = {0};
    if (!pk_range(p, terms[term], 0, &coord) ||
        !pk_range(p, stride[axis], 0, &step) || !coord.has_min ||
        !coord.has_max || !step.has_min || !step.has_max)
      goto reject;
    ny_i128 cabs = coord.min < 0 ? -(ny_i128)coord.min : coord.min;
    ny_i128 cmax = coord.max < 0 ? -(ny_i128)coord.max : coord.max;
    if (cmax > cabs)
      cabs = cmax;
    ny_i128 sabs = step.min < 0 ? -(ny_i128)step.min : step.min;
    ny_i128 smax = step.max < 0 ? -(ny_i128)step.max : step.max;
    if (smax > sabs)
      sabs = smax;
    if (sabs > INT32_MAX)
      return false;
    /*
     * Packet lanes plus the final dead recurrence update reach seven strides
     * beyond the scalar loop's last executed value.
     */
    cabs += 7 * sabs;
    if (cabs > INT32_MAX || cabs * cabs > INT64_MAX)
      goto reject;
    sum_squares_max += cabs * cabs;
    slope_max += 2 * cabs * sabs + sabs * sabs;
    p->quad_state[term] = (int)axis;
    p->quad_stride[term] = stride[axis];
    p->quad_coordinate[term] = terms[term];
    p->quad_bias[term] = bias;
    p->quad_after_update[term] = after_update;
  }
  if (sum_squares_max > INT64_MAX || slope_max > INT64_MAX)
    goto reject;
  ny_i128 accel_max = 0;
  for (size_t k = 0; k < 3; ++k) {
    nyr_range_t step = {0};
    if (!pk_range(p, p->quad_stride[k], 0, &step) || !step.has_min ||
        !step.has_max)
      goto reject;
    ny_i128 lo = step.min < 0 ? -(ny_i128)step.min : step.min;
    ny_i128 hi = step.max < 0 ? -(ny_i128)step.max : step.max;
    if (hi > lo)
      lo = hi;
    accel_max += lo * lo;
  }
  if (12 * accel_max > INT64_MAX)
    goto reject;
  p->quad_limit = cmp->b;
  free(stride);
  return true;
reject:
  free(stride);
  return false;
}

static int pk_vec(pk_t *p, int v) {
  if (v < 0 || v >= (int)p->value_cap)
    return -1;
  if (p->vmap[v] >= 0)
    return p->vmap[v];
  if (p->bcast[v] >= 0)
    return p->bcast[v];
  return p->bcast[v] = pk_emit(p, NYIR_VEC8_SET1_I64, v, -1, -1, 0, NYIR_CMP_EQ);
}

static int pk_addk(pk_t *p, int v, int64_t k) {
  int c = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, k, NYIR_CMP_EQ);
  return c < 0 ? -1 : pk_emit(p, NYIR_ADD_I64, v, c, -1, 0, NYIR_CMP_EQ);
}

static void pk_free_scratch(pk_t *p, int *a, int *b) {
  free(a);
  free(b);
  free(p->vmap);
  free(p->bcast);
  p->vmap = p->bcast = NULL;
}

static bool pk_fail(int line) {
  if (getenv("NYTRIX_PACKETIZE_TRACE"))
    fprintf(stderr, "packetize: transform failed at line %d\n", line);
  return false;
}

static bool pk_transform(pk_t *p) {
  int64_t label_max = 0;
  for (size_t b = 0; b < p->cfg.block_count; ++b)
    if (p->cfg.block_label[b] > label_max)
      label_max = p->cfg.block_label[b];
  for (size_t i = 0; i < p->f->len; ++i) {
    const nyr_inst_t *in = &p->f->data[i];
    if ((in->op == NYIR_BR || in->op == NYIR_BR_IF || in->op == NYIR_LABEL) &&
        in->imm > label_max)
      label_max = in->imm;
  }
  p->label_base = label_max + 1;
  if (p->exit_needs_label)
    p->xl = p->label_base++;
  if (getenv("NYTRIX_PACKETIZE_TRACE")) {
    fprintf(stderr, "packetize: xl=%lld hl=%lld ll=%lld blocks=%zu\n",
            (long long)p->xl, (long long)p->hl, (long long)p->ll,
            p->cfg.block_count);
    for (size_t b = 0; b < p->cfg.block_count; ++b)
      fprintf(stderr, "  block %zu label=%lld succs=", b,
              (long long)p->cfg.block_label[b]);
    fputc('\n', stderr);
  }
  int64_t pl = p->label_base, phl = p->label_base + 1;
  int64_t pbl = p->label_base + 2, pel = p->label_base + 3;

  /*
   * The same lane index vector is used by every execution of a packetized
   * loop.  Emit its stack constant and load here, then move the whole range to
   * the function entry after CFG surgery is complete.
   */
  int iota_home = pk_emit(p, NYIR_ALLOCA, -1, -1, -1, PK_HOME,
                          NYIR_CMP_EQ);
  bool iota_ok = iota_home >= 0;
  for (int lane = 0; lane < PK_LANES && iota_ok; ++lane) {
    int addr = pk_addk(p, iota_home, (int64_t)lane * 8);
    int cst = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, lane, NYIR_CMP_EQ);
    nyr_inst_t st = {.op = NYIR_STORE_I64, .dst = -1, .a = addr, .b = -1,
                     .c = cst, .d = -1, .e = -1, .f = -1};
    if (addr >= 0 && cst >= 0)
      nyr_ir_emit(p->f, st);
    iota_ok = addr >= 0 && cst >= 0;
  }
  p->lane_iota = iota_ok ? pk_emit(p, NYIR_VEC8_LOAD_I64, iota_home, -1, -1,
                                    0, NYIR_CMP_EQ)
                         : -1;
  if (p->lane_iota < 0)
    return pk_fail(__LINE__);
  size_t packet_start = p->f->len;

  p->value_cap = (size_t)p->f->next_value + 4096;
  p->vmap = malloc(p->value_cap * sizeof(int));
  p->bcast = malloc(p->value_cap * sizeof(int));
  if (!p->vmap || !p->bcast) {
    pk_free_scratch(p, NULL, NULL);
    return false;
  }
  for (size_t i = 0; i < p->value_cap; ++i)
    p->vmap[i] = p->bcast[i] = -1;

  int *lane0 = calloc(p->nstate + 1, sizeof(int));
  int *state_idx = calloc(p->nstate + 1, sizeof(int));
  int *next_state = calloc(p->nstate + 1, sizeof(int));
  if (!lane0 || !state_idx || !next_state) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }

  /*
   * P: lane construction.
   */
  if (!pk_label(p, pl)) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }
  int zero = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 0, NYIR_CMP_EQ);
  if (zero < 0) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }
  bool ok = true;
  for (size_t k = 0; k < p->nstate && ok; ++k) {
    const nyr_inst_t *phi = pk_def(p, p->state[k]);
    int st = -1, initial = -1;
    for (size_t e = 0; e < phi->phi_incoming_len; ++e) {
      if (phi->phi_incoming[e].predecessor_label == p->ll) {
        const nyr_inst_t *up = pk_def(p, phi->phi_incoming[e].value);
        st = up->a == p->state[k] ? up->b : up->a;
      } else {
        /*
         * The value the phi holds on entry; the phi itself is defined in the
         * block that the packet loop retires.
         */
        initial = phi->phi_incoming[e].value;
      }
    }
    /*
     * The vector state contains four consecutive scalar iterations.  After
     * evaluating their updates, advance each lane by three more strides so
     * the next packet begins at iterations i+4..i+7 rather than overlapping
     * the previous packet at i+1..i+4.
     */
    int twice_stride =
        pk_emit(p, NYIR_ADD_I64, st, st, -1, 0, NYIR_CMP_EQ);
    int three_stride = twice_stride >= 0
                           ? pk_emit(p, NYIR_ADD_I64, twice_stride, st, -1, 0,
                                     NYIR_CMP_EQ)
                           : -1;
    next_state[k] = three_stride >= 0
                        ? pk_emit(p, NYIR_VEC8_SET1_I64, three_stride, -1, -1,
                                  0, NYIR_CMP_EQ)
                        : -1;
    if (next_state[k] < 0) {
      ok = false;
      break;
    }
    int base_vec = pk_emit(p, NYIR_VEC8_SET1_I64, initial, -1, -1, 0,
                           NYIR_CMP_EQ);
    int stride_vec = pk_emit(p, NYIR_VEC8_SET1_I64, st, -1, -1, 0,
                             NYIR_CMP_EQ);
    int offsets = base_vec >= 0 && stride_vec >= 0
                      ? pk_emit(p, NYIR_VEC8_MUL_I64, p->lane_iota, stride_vec,
                                -1, 0, NYIR_CMP_EQ)
                      : -1;
    lane0[k] = offsets >= 0
                   ? pk_emit(p, NYIR_VEC8_ADD_I64, base_vec, offsets, -1, 0,
                             NYIR_CMP_EQ)
                   : -1;
    ok = lane0[k] >= 0;
  }
  int q_dist_init = -1, q_slope_init = -1;
  int q_dist_delta = -1, q_slope_delta = -1;
  if (ok && p->quadratic_distance) {
    int s2[3] = {-1, -1, -1};
    int qdist[3] = {-1, -1, -1};
    int qslope[3] = {-1, -1, -1};
    for (size_t k = 0; k < 3 && ok; ++k) {
      int state = p->quad_state[k];
      int stride = p->quad_stride[k];
      int stride_vec = pk_vec(p, stride);
      int64_t bias = p->quad_bias[k];
      int base_delta = stride;
      if (!p->quad_after_update[k]) {
        base_delta = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, bias,
                             NYIR_CMP_EQ);
      } else if (bias != 0) {
        int bias_value = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, bias,
                                 NYIR_CMP_EQ);
        base_delta = bias_value >= 0
                         ? pk_emit(p, NYIR_ADD_I64, stride, bias_value, -1, 0,
                                   NYIR_CMP_EQ)
                         : -1;
      }
      int base_delta_vec = base_delta >= 0 ? pk_vec(p, base_delta) : -1;
      int first = base_delta_vec >= 0
                      ? pk_emit(p, NYIR_VEC8_ADD_I64, lane0[state],
                                base_delta_vec, -1, 0, NYIR_CMP_EQ)
                      : -1;
      qdist[k] = first >= 0
                     ? pk_emit(p, NYIR_VEC8_MUL_I64, first, first, -1, 2,
                               NYIR_CMP_EQ)
                     : -1;
      int product = first >= 0 && stride_vec >= 0
                        ? pk_emit(p, NYIR_VEC8_MUL_I64, first, stride_vec, -1,
                                  2, NYIR_CMP_EQ)
                        : -1;
      int twice = product >= 0
                      ? pk_emit(p, NYIR_VEC8_ADD_I64, product, product, -1, 0,
                                NYIR_CMP_EQ)
                      : -1;
      s2[k] = pk_emit(p, NYIR_MUL_I64, stride, stride, -1, 0, NYIR_CMP_EQ);
      int s2_vec = s2[k] >= 0 ? pk_vec(p, s2[k]) : -1;
      qslope[k] = twice >= 0 && s2_vec >= 0
                      ? pk_emit(p, NYIR_VEC8_ADD_I64, twice, s2_vec, -1, 0,
                                NYIR_CMP_EQ)
                      : -1;
      ok = qdist[k] >= 0 && qslope[k] >= 0 && s2[k] >= 0;
    }
    int qdist01 = ok ? pk_emit(p, NYIR_VEC8_ADD_I64, qdist[0], qdist[1], -1,
                               0, NYIR_CMP_EQ)
                     : -1;
    q_dist_init = qdist01 >= 0
                      ? pk_emit(p, NYIR_VEC8_ADD_I64, qdist01, qdist[2], -1, 0,
                                NYIR_CMP_EQ)
                      : -1;
    int qslope01 = q_dist_init >= 0
                       ? pk_emit(p, NYIR_VEC8_ADD_I64, qslope[0], qslope[1],
                                 -1, 0, NYIR_CMP_EQ)
                       : -1;
    q_slope_init = qslope01 >= 0
                       ? pk_emit(p, NYIR_VEC8_ADD_I64, qslope01, qslope[2],
                                 -1, 0, NYIR_CMP_EQ)
                       : -1;
    int accel01 = ok ? pk_emit(p, NYIR_ADD_I64, s2[0], s2[1], -1, 0,
                               NYIR_CMP_EQ)
                     : -1;
    int accel = accel01 >= 0
                    ? pk_emit(p, NYIR_ADD_I64, accel01, s2[2], -1, 0,
                              NYIR_CMP_EQ)
                    : -1;
    int eight = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 8, NYIR_CMP_EQ);
    int twelve = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 12, NYIR_CMP_EQ);
    int dmul = accel >= 0 && twelve >= 0
                   ? pk_emit(p, NYIR_MUL_I64, accel, twelve, -1, 0,
                             NYIR_CMP_EQ)
                   : -1;
    int smul = accel >= 0 && eight >= 0
                   ? pk_emit(p, NYIR_MUL_I64, accel, eight, -1, 0,
                             NYIR_CMP_EQ)
                   : -1;
    q_dist_delta = dmul >= 0 ? pk_vec(p, dmul) : -1;
    q_slope_delta = smul >= 0 ? pk_vec(p, smul) : -1;
    ok = ok && q_dist_init >= 0 && q_slope_init >= 0 &&
         q_dist_delta >= 0 && q_slope_delta >= 0;
  }
  /*
   * Lane indices {0,1,2,3} are needed only when the trip count has a scalar
   * remainder. Exact packet counts avoid a per-packet validity comparison.
   */
  int iota_vec = p->lane_iota;
  int init_c = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, p->iv_init, NYIR_CMP_EQ);
  int64_t bound_init = 0;
  bool have_bound = pk_const(p, p->bound, &bound_init);
  ny_i128 span = have_bound ? (ny_i128)bound_init - p->iv_init : -1;
  ny_i128 trip_count = span >= 0 && p->iv_step > 0 && span % p->iv_step == 0
                           ? span / p->iv_step
                           : -1;
  bool exact_packets = trip_count >= 0 && trip_count <= INT64_MAX &&
                       trip_count % PK_LANES == 0;
  ok = ok && (exact_packets || iota_vec >= 0);
  p->iota_dbg = iota_vec;
  int rem0 = init_c >= 0 && have_bound && trip_count <= INT64_MAX
                 ? pk_emit(p, NYIR_CONST_I64, -1, -1, -1,
                           (int64_t)trip_count, NYIR_CMP_EQ)
                 : -1;
  if (!ok || rem0 < 0) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }
  if (!pk_br(p, phl)) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }

  /*
   * PH: packet header.
   */
  if (!pk_label(p, phl)) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }
  /*
   * A match terminates the packet loop after this group.
   */
  int hit_idx = pk_phi2(p, pl, zero);
  int rem_idx = pk_phi2(p, pl, rem0);
  if (hit_idx < 0 || rem_idx < 0) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }
  int rem = p->f->data[rem_idx].dst;
  int q_dist_phi_idx = -1, q_slope_phi_idx = -1;
  int q_dist_value = -1, q_slope_value = -1;
  if (p->quadratic_distance) {
    q_dist_phi_idx = pk_phi2(p, pl, q_dist_init);
    q_slope_phi_idx = pk_phi2(p, pl, q_slope_init);
    if (q_dist_phi_idx < 0 || q_slope_phi_idx < 0) {
      pk_free_scratch(p, lane0, state_idx);
      free(next_state);
      return pk_fail(__LINE__);
    }
    q_dist_value = p->f->data[q_dist_phi_idx].dst;
    q_slope_value = p->f->data[q_slope_phi_idx].dst;
  }
  for (size_t k = 0; !p->quadratic_distance && k < p->nstate; ++k) {
    state_idx[k] = pk_phi2(p, pl, lane0[k]);
    if (state_idx[k] < 0) {
      pk_free_scratch(p, lane0, state_idx);
      free(next_state);
      return false;
    }
    p->vmap[p->state[k]] = p->f->data[state_idx[k]].dst;
    p->bcast[p->state[k]] = -1;
  }
  /*
   * Keep the trip test canonical so the fixed packet loop can be unrolled.
   */
  int cond = pk_emit(p, NYIR_CMP_I64, rem, zero, -1, NYIR_CMP_GT, NYIR_CMP_GT);
  if (cond < 0 || !pk_br_if(p, cond, pbl) || !pk_br(p, pel)) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }

  /*
   * PB: one packet.
   */
  if (!pk_label(p, pbl)) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }
  for (size_t i = p->cfg.block_start[p->body];
       !p->quadratic_distance && i < p->cfg.block_end[p->body]; ++i) {
    const nyr_inst_t *in = &p->f->data[i];
    if (pk_is_term(in))
      break;
    /*
     * Values that mention the induction or the hit phi are loop machinery:
     * the packet loop recomputes their effect (trip count, OR accumulation)
     * and must not broadcast a value defined in the retired header.
     */
    bool skip_iv = (p->iv >= 0 && p->iv < (int)p->value_cap &&
                    p->vmap[p->iv] < 0) &&
                   (in->a == p->iv || in->b == p->iv || in->c == p->iv);
    bool skip_hit = !p->early_break_exit &&
                    (in->a == p->hit || in->b == p->hit || in->c == p->hit);
    if (skip_iv || skip_hit)
      continue;
    if (!pk_ready(p, in->a) || !pk_ready(p, in->b) || !pk_ready(p, in->c))
      continue;
    int a = in->a >= 0 ? pk_vec(p, in->a) : -1;
    int b = in->b >= 0 ? pk_vec(p, in->b) : -1;
    int cval = in->c >= 0 ? pk_vec(p, in->c) : -1;
    nyr_op_t vop;
    switch (in->op) {
    case NYIR_LABEL:
    case NYIR_NOP:
      continue;
    case NYIR_CONST_I64: vop = NYIR_VEC8_SET1_I64; break;
    case NYIR_ADD_I64: vop = NYIR_VEC8_ADD_I64; break;
    case NYIR_SUB_I64: vop = NYIR_VEC8_SUB_I64; break;
    case NYIR_MUL_I64: vop = NYIR_VEC8_MUL_I64; break;
    case NYIR_AND_I64: vop = NYIR_VEC8_AND_I64; break;
    case NYIR_OR_I64: vop = NYIR_VEC8_OR_I64; break;
    case NYIR_XOR_I64: vop = NYIR_VEC8_XOR_I64; break;
    case NYIR_CMP_I64: vop = NYIR_VEC8_CMP_I64; break;
    case NYIR_SELECT_I64: vop = NYIR_VEC8_SELECT_I64; break;
    default: ok = false; break;
    }
    if (!ok)
      break;
    int64_t imm = 0;
    if (in->op == NYIR_MUL_I64) {
      nyr_range_t ra = {0}, rb = {0};
      if (pk_range(p, in->a, 0, &ra) && pk_range(p, in->b, 0, &rb) &&
          ra.has_min && ra.has_max && rb.has_min && rb.has_max &&
          ra.min >= INT32_MIN && ra.max <= INT32_MAX &&
          rb.min >= INT32_MIN && rb.max <= INT32_MAX) {
        imm = 2; /* exact signed dword x dword -> qword product */
        if (getenv("NYTRIX_PACKETIZE_TRACE"))
          fprintf(stderr, "packetize: narrow packed multiply v%d [%lld,%lld] "
                          "x v%d [%lld,%lld]\n",
                  in->a, (long long)ra.min, (long long)ra.max, in->b,
                  (long long)rb.min, (long long)rb.max);
      }
    }
    int dst = pk_emit(p, vop, a, b, cval, imm, in->cmp);
    if (dst < 0) {
      ok = false;
      break;
    }
    p->vmap[in->dst] = dst;
  }
  int mask = -1;
  if (ok && p->quadratic_distance) {
    int limit = pk_vec(p, p->quad_limit);
    mask = limit >= 0
               ? pk_emit(p, NYIR_VEC8_CMP_I64, q_dist_value, limit, -1, 0,
                         NYIR_CMP_LT)
               : -1;
  } else if (ok) {
    mask = p->vmap[p->pred];
  }
  if (ok && p->invert && !p->quadratic_distance) {
    int all = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, -1, NYIR_CMP_EQ);
    int ones = all >= 0 ? pk_emit(p, NYIR_VEC8_SET1_I64, all, -1, -1, 0,
                                  NYIR_CMP_EQ)
                        : -1;
    mask = ones >= 0 ? pk_emit(p, NYIR_VEC8_XOR_I64, mask, ones, -1, 0,
                               NYIR_CMP_EQ)
                     : -1;
  }
  if (ok && mask >= 0) {
    if (!exact_packets) {
      int rv = pk_emit(p, NYIR_VEC8_SET1_I64, rem, -1, -1, 0, NYIR_CMP_EQ);
      int valid = rv >= 0 ? pk_emit(p, NYIR_VEC8_CMP_I64, iota_vec, rv, -1,
                                   NYIR_CMP_LT, NYIR_CMP_LT)
                          : -1;
      mask = valid >= 0 ? pk_emit(p, NYIR_VEC8_AND_I64, mask, valid, -1, 0,
                                  NYIR_CMP_EQ)
                        : -1;
      ok = mask >= 0;
    }
  }
  if (!ok || mask < 0) {
    if (getenv("NYTRIX_PACKETIZE_TRACE"))
      fprintf(stderr,
              "packetize: mask=%d pred=%d vpred=%d iota=%d ok=%d len=%zu\n",
              mask, p->pred, p->pred >= 0 && p->pred < (int)p->value_cap
                                 ? p->vmap[p->pred]
                                 : -2,
              p->iota_dbg, (int)ok, p->f->len);
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }
  int found_sum = pk_emit(p, NYIR_VEC8_REDUCE_ADD_I64, zero, mask, -1, 0,
                          NYIR_CMP_EQ);
  int found = found_sum >= 0
                  ? pk_emit(p, NYIR_CMP_I64, found_sum, zero, -1, NYIR_CMP_NE,
                            NYIR_CMP_NE)
                  : -1;
  if (found < 0) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }
  for (size_t k = 0; !p->quadratic_distance && k < p->nstate; ++k) {
    const nyr_inst_t *phi = pk_def(p, p->state[k]);
    int val = -1;
    for (size_t e = 0; e < phi->phi_incoming_len; ++e)
      if (phi->phi_incoming[e].predecessor_label == p->ll)
        val = phi->phi_incoming[e].value;
    int updated =
        val >= 0 && val < (int)p->value_cap ? p->vmap[val] : -1;
    next_state[k] = updated >= 0 && next_state[k] >= 0
                        ? pk_emit(p, NYIR_VEC8_ADD_I64, updated, next_state[k], -1,
                                  0, NYIR_CMP_EQ)
                        : -1;
    if (next_state[k] < 0) {
      pk_free_scratch(p, lane0, state_idx);
      free(next_state);
      return false;
    }
  }
  int q_dist_next = -1, q_slope_next = -1;
  if (p->quadratic_distance) {
    int four_slope = pk_emit(p, NYIR_VEC8_SHL_I64, q_slope_value, -1, -1, 2,
                             NYIR_CMP_EQ);
    int distance_step = four_slope >= 0
                            ? pk_emit(p, NYIR_VEC8_ADD_I64, four_slope,
                                      q_dist_delta, -1, 0, NYIR_CMP_EQ)
                            : -1;
    q_dist_next = distance_step >= 0
                      ? pk_emit(p, NYIR_VEC8_ADD_I64, q_dist_value,
                                distance_step, -1, 0, NYIR_CMP_EQ)
                      : -1;
    q_slope_next = pk_emit(p, NYIR_VEC8_ADD_I64, q_slope_value,
                           q_slope_delta, -1, 0, NYIR_CMP_EQ);
    ok = q_dist_next >= 0 && q_slope_next >= 0;
    if (ok) {
      nyr_inst_t *dphi = &p->f->data[q_dist_phi_idx];
      nyr_inst_t *sphi = &p->f->data[q_slope_phi_idx];
      dphi->phi_incoming[1].predecessor_label = pbl;
      dphi->phi_incoming[1].value = q_dist_next;
      sphi->phi_incoming[1].predecessor_label = pbl;
      sphi->phi_incoming[1].value = q_slope_next;
    }
  }
  int four = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 4, NYIR_CMP_EQ);
  int decremented_rem =
      four >= 0 ? pk_emit(p, NYIR_SUB_I64, rem, four, -1, 0, NYIR_CMP_EQ)
                : -1;
  int next_rem = found >= 0
                     ? pk_emit(p, NYIR_SELECT_I64, found, zero, decremented_rem,
                               0, NYIR_CMP_EQ)
                     : -1;
  if (next_rem < 0 || !pk_br(p, phl)) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }
  p->f->data[hit_idx].phi_incoming[1] = (nyr_phi_incoming_t){pbl, found};
  p->f->data[rem_idx].phi_incoming[1] = (nyr_phi_incoming_t){pbl, next_rem};
  for (size_t k = 0; !p->quadratic_distance && k < p->nstate; ++k) {
    p->f->data[state_idx[k]].phi_incoming[1] =
        (nyr_phi_incoming_t){pbl, next_state[k]};
  }

  /*
   * PE: reduce to the hit predicate.
   */
  if (!pk_label(p, pel)) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }
  int hitv = p->f->data[hit_idx].dst;
  if (hitv < 0 || !pk_br(p, p->xl)) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }

  /*
   * Rewire the preheader edge and the hit value.
   */
  bool rewired = false;
  size_t fallthrough_at = (size_t)-1;
  for (size_t b = 0; b < p->cfg.block_count && !rewired; ++b) {
    if (pk_block_is_retired(p, b))
      continue;
    nyr_inst_t *t = &p->f->data[p->cfg.block_end[b] - 1];
    if (t->op == NYIR_BR && t->imm == p->hl) {
      t->imm = pl;
      rewired = true;
    } else if (t->op == NYIR_BR_IF) {
      size_t nxt = b + 1 < p->cfg.block_count ? b + 1 : b;
      if (t->imm == p->hl) {
        t->imm = pl;
        rewired = true;
      } else if (p->cfg.block_label[nxt] == p->hl) {
        fallthrough_at = p->cfg.block_end[b];
        rewired = true;
      }
    } else if (b + 1 < p->cfg.block_count &&
               p->cfg.block_label[b + 1] == p->hl) {
      fallthrough_at = p->cfg.block_end[b];
      rewired = true;
    }
  }
  if (!rewired) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }
  for (size_t i = 0; i < p->f->len; ++i) {
    nyr_inst_t *in = &p->f->data[i];
    size_t b = pk_block_of_inst(p, i);
    if (b < p->cfg.block_count && pk_block_is_retired(p, b))
      continue;
    if (p->early_break_exit && i == p->exit_hit_phi_idx)
      continue;
    if (in->a == p->hit)
      in->a = hitv;
    if (in->b == p->hit)
      in->b = hitv;
    if (in->c == p->hit)
      in->c = hitv;
    if (in->d == p->hit)
      in->d = hitv;
    if (in->e == p->hit)
      in->e = hitv;
    if (in->f == p->hit)
      in->f = hitv;
    if (in->op == NYIR_PHI) {
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        if (in->phi_incoming[k].value == p->hit)
          in->phi_incoming[k].value = hitv;
    }
  }
  if (p->early_break_exit && p->exit_hit_phi_idx < p->f->len) {
    nyr_inst_t *ehp = &p->f->data[p->exit_hit_phi_idx];
    free(ehp->phi_incoming);
    ehp->phi_incoming = NULL;
    ehp->phi_incoming_len = 0;
    ehp->op = NYIR_NOP;
    ehp->dst = -1;
    ehp->a = ehp->b = ehp->c = ehp->d = ehp->e = ehp->f = -1;
    ehp->effects = NYIR_EFFECT_NONE;
  }

  size_t exit_at = p->cfg.block_start[p->exit];
  size_t retired_order[8];
  for (size_t i = 0; i < p->retired_count; ++i)
    retired_order[i] = p->retired[i];
  for (size_t i = 0; i < p->retired_count; ++i)
    for (size_t j = i + 1; j < p->retired_count; ++j)
      if (p->cfg.block_start[retired_order[j]] >
          p->cfg.block_start[retired_order[i]]) {
        size_t tmp = retired_order[i];
        retired_order[i] = retired_order[j];
        retired_order[j] = tmp;
      }
  for (size_t i = 0; i < p->retired_count; ++i) {
    size_t block = retired_order[i];
    size_t start = p->cfg.block_start[block];
    size_t end = p->cfg.block_end[block];
    size_t count = end - start;
    if (start < exit_at)
      exit_at -= count;
    if (fallthrough_at != (size_t)-1 && start < fallthrough_at)
      fallthrough_at -= count;
    if (start < packet_start)
      packet_start -= count;
    for (size_t at = start; at < end; ++at)
      free(p->f->data[at].phi_incoming);
    memmove(&p->f->data[start], &p->f->data[end],
            (p->f->len - end) * sizeof(*p->f->data));
    p->f->len -= count;
  }
  if (fallthrough_at != (size_t)-1) {
    nyr_inst_t branch = {.op = NYIR_BR, .dst = -1, .a = -1, .b = -1,
                         .c = -1, .d = -1, .e = -1, .f = -1, .imm = pl,
                         .effects = NYIR_EFFECT_CONTROL};
    if (!pk_insert(p, fallthrough_at, branch)) {
      pk_free_scratch(p, lane0, state_idx);
      free(next_state);
      return pk_fail(__LINE__);
    }
    if (fallthrough_at <= packet_start)
      packet_start++;
    if (fallthrough_at <= exit_at)
      exit_at++;
  }
  if (p->exit_needs_label) {
    nyr_inst_t label = {.op = NYIR_LABEL,
                        .dst = -1,
                        .a = -1,
                        .b = -1,
                        .c = -1,
                        .d = -1,
                        .e = -1,
                        .f = -1,
                        .imm = p->xl};
    if (!pk_insert(p, exit_at, label)) {
      pk_free_scratch(p, lane0, state_idx);
      free(next_state);
      return pk_fail(__LINE__);
    }
    if (exit_at <= packet_start)
      packet_start++;
  }

  /*
   * Place the packet loop before its continuation in instruction order.  NYIR
   * validation and some lowering clients require ordinary uses to follow
   * their definitions even when CFG dominance would permit a backward edge.
   */
  if (packet_start > exit_at && packet_start <= p->f->len) {
    size_t packet_len = p->f->len - packet_start;
    size_t moved_count = packet_start - exit_at;
    nyr_inst_t *packet = malloc(packet_len * sizeof(*packet));
    if (!packet) {
      pk_free_scratch(p, lane0, state_idx);
      free(next_state);
      return pk_fail(__LINE__);
    }
    memcpy(packet, &p->f->data[packet_start],
           packet_len * sizeof(*packet));
    memmove(&p->f->data[exit_at + packet_len], &p->f->data[exit_at],
            moved_count * sizeof(*p->f->data));
    memcpy(&p->f->data[exit_at], packet, packet_len * sizeof(*packet));
    free(packet);
  }
  size_t iota_begin = p->f->len, iota_end = p->f->len;
  for (size_t i = 0; i < p->f->len; ++i) {
    if (p->f->data[i].dst == iota_home)
      iota_begin = i;
    if (p->f->data[i].dst == p->lane_iota) {
      iota_end = i + 1;
      break;
    }
  }
  if (iota_begin == p->f->len || iota_end <= iota_begin ||
      !pk_move_range_to_entry(p->f, iota_begin, iota_end)) {
    pk_free_scratch(p, lane0, state_idx);
    free(next_state);
    return pk_fail(__LINE__);
  }
  pk_free_scratch(p, lane0, state_idx);
  free(next_state);
  return true;
}

/*
 * Standard cleanup, used to drop the retired scalar loop before verification:
 * its blocks are unreachable once the preheader edge is redirected, but their
 * phis no longer match their remaining predecessors.
 */
extern bool nyr_cfg_simplify(nyr_func_t *f);
extern bool nyr_dce(nyr_func_t *f);

static int pk_try(nyr_func_t *f) {
  pk_t p = {0};
  p.f = f;
  if (!nyr_cfg_build(f, &p.cfg))
    return 0;
  p.defs = nyr_build_defs(f);
  if (!p.defs) {
    nyr_cfg_free(&p.cfg);
    return -1;
  }
  int result = 0;
  if (pk_match(&p)) {
    nyr_func_t work = {0};
    if (!nyr_ir_func_clone(f, &work)) {
      result = -1;
    } else {
      nyr_func_t *saved = p.f;
      p.f = &work;
      bool done = pk_transform(&p);
      if (done) {
        nyr_cfg_simplify(&work);
        nyr_dce(&work);
        /*
         * The packet loop is a small, pure fixed-trip SIMD loop.  Unrolling
         * it removes the loop-carried vector homes and lets the native emitter
         * keep lane state live in YMM registers across packet groups.
         */
        size_t before_unroll = work.len;
        if (!nyr_loop_unroll_ssa(&work))
          done = false;
        else if (getenv("NYTRIX_PACKETIZE_TRACE"))
          fprintf(stderr, "packetize: SIMD loop unroll len %zu -> %zu\n",
                  before_unroll, work.len);
        if (done) {
          nyr_cfg_simplify(&work);
          nyr_dce(&work);
        }
      }
      p.f = saved;
      if (done) {
        char err[256] = {0};
        if (nyr_ir_verify(&work, err, sizeof(err))) {
          nyr_func_replace(f, &work);
          result = 1;
        } else {
          if (getenv("NYTRIX_PACKETIZE_TRACE")) {
            fprintf(stderr, "packetize: rejected by verifier: %s\n", err);
            nyr_dump(stderr, &work, "packetize-rejected");
          }
          nyr_ir_func_free(&work);
        }
      } else {
        nyr_ir_func_free(&work);
      }
    }
  }
  free(p.defs);
  free(p.state);
  nyr_cfg_free(&p.cfg);
  return result;
}

bool nyr_packetize(nyr_func_t *f) {
  /*
   * This pass runs in the AVX2 optimization pipeline. Its transform is
   * isolated on a clone and installed only after verification; keep an
   * explicit opt-out for diagnostics and A/B comparisons.
   */
  const char *on = getenv("NYTRIX_PACKETIZE");
  if (on && (strcmp(on, "0") == 0 || strcmp(on, "off") == 0 ||
             strcmp(on, "false") == 0))
    return true;
  if (!f || f->len == 0 || !nyr_has_loop(f))
    return true;
  for (int n = 0; n < 4; ++n) {
    int r = pk_try(f);
    if (r < 0)
      return false;
    if (r == 0)
      break;
    if (getenv("NYTRIX_PACKETIZE_TRACE"))
      fprintf(stderr, "packetize: packetized a search loop (len=%zu)\n",
              f->len);
  }
  return true;
}
