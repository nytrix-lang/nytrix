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
#include "code/backend/passes/value/loop_packetize.h"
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
        /*
         * Invariant: on hit, advance = stop + 1 >= bound exits header iv < bound
         * immediately; NYTRIX_NO_LOOP_PACKET_COUNTER=1 restricts stop >= bound.
         */
        lv_packet_counter_t counter = {0};
        const char *no_edge_stop = getenv("NYTRIX_NO_LOOP_PACKET_COUNTER");
        bool strict_stop = no_edge_stop && *no_edge_stop &&
                           strcmp(no_edge_stop, "0") != 0;
        if (nyr_lv_packet_counter(p->f, p->defs, cmp, in, p->ll, &counter) &&
            init <= counter.bound &&
            (!strict_stop || counter.stop >= counter.bound) &&
            p->cfg.inst_block[(size_t)p->defs[counter.merge]] == p->l &&
            p->cfg.inst_block[(size_t)p->defs[counter.advance]] == p->l) {
          iv = counter.induction;
          iv_step = 1;
          bound = cmp->b;
          pred = bt ? bt->a : sel_pred;
          stop_label = counter.hit_predecessor;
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
 * An early-exit, backwards i64 copy-and-search loop.  The packet path is
 * guarded at runtime for both the shift offset and the allocated extent;
 * otherwise it immediately resumes the original scalar loop.
 */
typedef struct {
  size_t header, latch, pre, body, phi_at, ptr_phi_at;
  int iv, init, ptr_iv, ptr_init, lower, source_base, dest_base, key, allocation;
  nyr_cmp_t stop_cmp;
  bool bias_source, bias_key;
  bool strict_bound, heap, pointer_iv, narrow_iv, shifted_index;
  bool has_ptr_phi, ptr_is_dest;
  int64_t allocation_size;
} pk_shift_t;

static bool pk_shift_invariant(const pk_t *p, size_t pre, int value) {
  if (value < 0 || value >= p->f->next_value || p->defs[value] < 0)
    return false;
  size_t block = p->cfg.inst_block[(size_t)p->defs[value]];
  return block < p->cfg.block_count && nyr_cfg_dominates(&p->cfg, block, pre);
}

static bool pk_shift_derived(const bool *derived, int count, int value) {
  return value >= 0 && value < count && derived[value];
}

/*
 * Speculative reads are allowed only while the allocated object is private.
 * Follow address arithmetic through SSA, allowing uses as addresses and
 * comparisons, but reject publication, calls, and unmodelled consumers.
 */
static bool pk_shift_private_heap(const nyr_func_t *f, int root, int address) {
  int count = f->next_value;
  bool *derived = calloc((size_t)count, sizeof(*derived));
  if (!derived)
    return false;
  derived[root] = true;
  bool changed;
  do {
    changed = false;
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->dst < 0 || in->dst >= count || derived[in->dst])
        continue;
      bool flows = false;
      if (in->op == NYIR_COPY || in->op == NYIR_ADD_I64 ||
          in->op == NYIR_SUB_I64)
        flows = pk_shift_derived(derived, count, in->a) ||
                pk_shift_derived(derived, count, in->b);
      if (in->op == NYIR_PHI)
        for (size_t k = 0; k < in->phi_incoming_len; ++k)
          flows |= pk_shift_derived(derived, count, in->phi_incoming[k].value);
      if (flows)
        derived[in->dst] = changed = true;
    }
  } while (changed);
  bool safe = pk_shift_derived(derived, count, address);
  for (size_t i = 0; safe && i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    bool a = pk_shift_derived(derived, count, in->a);
    bool b = pk_shift_derived(derived, count, in->b);
    const int rest[] = {in->c, in->d, in->e, in->f};
    for (size_t k = 0; k < sizeof(rest) / sizeof(rest[0]); ++k)
      safe &= !pk_shift_derived(derived, count, rest[k]);
    for (size_t k = 0; k < in->extra_args_len; ++k)
      safe &= !pk_shift_derived(derived, count, in->extra_args[k]);
    if (!a && !b)
      continue;
    switch (in->op) {
    case NYIR_COPY:
    case NYIR_SUB_I64:
    case NYIR_LOAD_I64:
    case NYIR_STORE_I64:
    case NYIR_VEC4_LOAD_I64:
    case NYIR_VEC4_STORE_I64:
    case NYIR_VEC8_LOAD_I64:
    case NYIR_VEC8_STORE_I64:
      safe &= a && !b;
      break;
    case NYIR_ADD_I64:
      safe &= a != b;
      break;
    case NYIR_CMP_I64:
      break;
    default:
      safe = false;
      break;
    }
  }
  free(derived);
  return safe;
}

static int pk_shift_index(const pk_t *p, int value, int iv, bool *narrow_iv) {
  const nyr_inst_t *right = pk_def(p, value);
  int64_t amount = 0;
  if (right && right->op == NYIR_SAR_I64 &&
      pk_const(p, right->b, &amount) && amount == 32) {
    const nyr_inst_t *left = pk_def(p, right->a);
    if (!left || left->op != NYIR_SHL_I64 ||
        !pk_const(p, left->b, &amount) || amount != 32)
      return -1;
    value = left->a;
    *narrow_iv = true;
  }
  if (value == iv)
    return 0;
  const nyr_inst_t *add = pk_def(p, value);
  if (add && add->op == NYIR_ADD_I64 &&
      ((add->a == iv && pk_const(p, add->b, &amount)) ||
       (add->b == iv && pk_const(p, add->a, &amount))) && amount == 1)
    return 1;
  return -1;
}

static int pk_shift_address_base(const pk_t *p, int value, int iv,
                                  bool *narrow_iv, int *index_delta) {
  const nyr_inst_t *add = pk_def(p, value);
  if (!add || add->op != NYIR_ADD_I64)
    return -1;
  int operands[2] = {add->a, add->b};
  for (int n = 0; n < 2; ++n) {
    const nyr_inst_t *shift = pk_def(p, operands[n]);
    int64_t amount = -1;
    if (shift && shift->op == NYIR_SHL_I64 &&
        pk_const(p, shift->b, &amount) && amount == 3 &&
        (*index_delta = pk_shift_index(p, shift->a, iv, narrow_iv)) >= 0)
      return operands[1 - n];
  }
  return -1;
}

/*
 * Full-width unsigned compares are represented by signed comparison after
 * XORing each operand with the sign bit. Return the underlying operand.
 */
static int pk_shift_sign_bias(const pk_t *p, int value) {
  const nyr_inst_t *in = pk_def(p, value);
  int64_t constant = 0;
  if (!in || in->op != NYIR_XOR_I64)
    return -1;
  if (pk_const(p, in->a, &constant) && constant == INT64_MIN)
    return in->b;
  if (pk_const(p, in->b, &constant) && constant == INT64_MIN)
    return in->a;
  return -1;
}

static const nyr_inst_t *pk_shift_test_load(const pk_t *p, int value,
                                             bool *biased) {
  const nyr_inst_t *in = pk_def(p, value);
  *biased = false;
  if (in && in->op == NYIR_LOAD_I64)
    return in;
  int raw = pk_shift_sign_bias(p, value);
  in = pk_def(p, raw);
  if (in && in->op == NYIR_LOAD_I64) {
    *biased = true;
    return in;
  }
  return NULL;
}

static bool pk_shift_step_const(const pk_t *p, int value, int base,
                                int64_t *delta_out) {
  const nyr_inst_t *in = pk_def(p, value);
  int64_t k = 0;
  if (!in || (in->flags & NYIR_INST_F_NARROW32))
    return false;
  if (in->op == NYIR_SUB_I64 && in->a == base && pk_const(p, in->b, &k) &&
      k != INT64_MIN) {
    *delta_out = -k;
    return true;
  }
  if (in->op == NYIR_ADD_I64 &&
      ((in->a == base && pk_const(p, in->b, &k)) ||
       (in->b == base && pk_const(p, in->a, &k)))) {
    *delta_out = k;
    return true;
  }
  return false;
}

static bool pk_shift_match_candidate(pk_t *p, size_t h, size_t l,
                                     pk_shift_t *m) {
  const nyr_cfg_t *cfg = &p->cfg;
  if (h >= cfg->block_count || l >= cfg->block_count || h == l ||
      cfg->block_label[h] < 0 || cfg->block_label[l] < 0 ||
      cfg->pred_offsets[h + 1] - cfg->pred_offsets[h] != 2)
    return false;
  size_t pre = SIZE_MAX;
  for (size_t e = cfg->pred_offsets[h]; e < cfg->pred_offsets[h + 1]; ++e)
    if (cfg->pred_blocks[e] != l)
      pre = cfg->pred_blocks[e];
  if (pre == SIZE_MAX || pre + 1 != h || cfg->block_label[pre] < 0 ||
      cfg->pred_offsets[pre + 1] - cfg->pred_offsets[pre] > 1 ||
      cfg->succ_offsets[pre + 1] - cfg->succ_offsets[pre] != 1 ||
      cfg->succ_blocks[cfg->succ_offsets[pre]] != h)
    return false;
  const nyr_inst_t *pt = pk_term(p, pre);
  if (pt && (pt->op != NYIR_BR || pt->imm != cfg->block_label[h]))
    return false;
  const nyr_inst_t *lt = pk_term(p, l);
  const nyr_inst_t *ht = pk_term(p, h);
  if (!lt || lt->op != NYIR_BR || lt->imm != cfg->block_label[h] ||
      !ht || ht->op != NYIR_BR_IF)
    return false;
  size_t body = SIZE_MAX;
  if (!nyr_cfg_block_for_label(cfg, ht->imm, &body) || body + 1 != l ||
      h + 1 >= cfg->block_count || body == h + 1)
    return false;
  const nyr_inst_t *bridge = pk_term(p, h + 1);
  const nyr_inst_t *bt = pk_term(p, body);
  if (!bridge || bridge->op != NYIR_BR || !bt || bt->op != NYIR_BR_IF ||
      bridge->imm != bt->imm ||
      cfg->succ_offsets[body + 1] - cfg->succ_offsets[body] != 2)
    return false;
  for (size_t i = cfg->block_start[h + 1]; i < cfg->block_end[h + 1]; ++i)
    if (p->f->data[i].op != NYIR_BR && p->f->data[i].op != NYIR_NOP &&
        p->f->data[i].op != NYIR_LABEL)
      return false;
  const nyr_inst_t *phis[2] = {NULL, NULL};
  size_t phi_ats[2] = {SIZE_MAX, SIZE_MAX};
  size_t phi_count = 0;
  for (size_t i = cfg->block_start[h]; i < cfg->block_end[h]; ++i)
    if (p->f->data[i].op == NYIR_PHI) {
      if (phi_count >= 2)
        return false;
      phis[phi_count] = &p->f->data[i];
      phi_ats[phi_count] = i;
      ++phi_count;
    }
  if (phi_count == 0)
    return false;
  const nyr_inst_t *bound = pk_def(p, ht->a);
  if (!bound || bound->op != NYIR_CMP_I64 ||
      (bound->cmp != NYIR_CMP_GE && bound->cmp != NYIR_CMP_GT) ||
      !pk_shift_invariant(p, pre, bound->b) ||
      (bound->flags & NYIR_INST_F_ASSUME))
    return false;
  size_t iv_slot = SIZE_MAX;
  for (size_t i = 0; i < phi_count; ++i)
    if (phis[i]->dst == bound->a)
      iv_slot = i;
  if (iv_slot == SIZE_MAX)
    return false;
  const nyr_inst_t *phi = phis[iv_slot];
  size_t phi_at = phi_ats[iv_slot];
  const nyr_inst_t *ptr_phi = phi_count == 2 ? phis[1 - iv_slot] : NULL;
  size_t ptr_phi_at = phi_count == 2 ? phi_ats[1 - iv_slot] : SIZE_MAX;
  if (phi->phi_incoming_len != 2 ||
      (ptr_phi && ptr_phi->phi_incoming_len != 2))
    return false;
  int init = -1, next = -1;
  for (size_t i = 0; i < 2; ++i) {
    if (phi->phi_incoming[i].predecessor_label == cfg->block_label[pre])
      init = phi->phi_incoming[i].value;
    if (phi->phi_incoming[i].predecessor_label == cfg->block_label[l])
      next = phi->phi_incoming[i].value;
  }
  int64_t delta = 0;
  if (init < 0 || !pk_shift_step_const(p, next, phi->dst, &delta) ||
      (ptr_phi ? delta != -1 : (delta != -1 && delta != -8)))
    return false;
  int ptr_init = -1, ptr_next = -1;
  if (ptr_phi) {
    for (size_t i = 0; i < 2; ++i) {
      if (ptr_phi->phi_incoming[i].predecessor_label == cfg->block_label[pre])
        ptr_init = ptr_phi->phi_incoming[i].value;
      if (ptr_phi->phi_incoming[i].predecessor_label == cfg->block_label[l])
        ptr_next = ptr_phi->phi_incoming[i].value;
    }
    int64_t ptr_delta = 0;
    if (ptr_init < 0 || !pk_shift_invariant(p, pre, ptr_init) ||
        !pk_shift_step_const(p, ptr_next, ptr_phi->dst, &ptr_delta) ||
        ptr_delta != -8)
      return false;
  }
  bool pointer_iv = !ptr_phi && delta == -8;
  bool narrow_iv = false;
  const nyr_inst_t *test = pk_def(p, bt->a);
  if (!test || test->op != NYIR_CMP_I64 ||
      (test->flags & NYIR_INST_F_ASSUME))
    return false;
  bool bias_source = false;
  const nyr_inst_t *load = pk_shift_test_load(p, test->a, &bias_source);
  nyr_cmp_t stop_cmp = test->cmp;
  int key = test->b;
  if (!load) {
    load = pk_shift_test_load(p, test->b, &bias_source);
    key = test->a;
    stop_cmp = nyr_cmp_swap_operands(stop_cmp);
  }
  if (stop_cmp != NYIR_CMP_LE && stop_cmp != NYIR_CMP_LT)
    return false;
  bool bias_key = false;
  if (!pk_shift_invariant(p, pre, key)) {
    int raw_key = bias_source ? pk_shift_sign_bias(p, key) : -1;
    if (!pk_shift_invariant(p, pre, raw_key))
      return false;
    key = raw_key;
    bias_key = true;
  }
  const unsigned invalid_memory_flags =
      NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_I32 | NYIR_INST_F_MEM_U16 |
      NYIR_INST_F_MEM_VOLATILE | NYIR_INST_F_MEM_SEG_FS |
      NYIR_INST_F_MEM_SEG_GS | NYIR_INST_F_MEM_NONTEMPORAL;
  if (!load || load->op != NYIR_LOAD_I64 ||
      (load->flags & invalid_memory_flags))
    return false;
  const nyr_inst_t *store = NULL;
  size_t blocks[] = {h, body, l};
  for (size_t b = 0; b < 3; ++b)
    for (size_t i = cfg->block_start[blocks[b]];
         i < cfg->block_end[blocks[b]]; ++i) {
      const nyr_inst_t *in = &p->f->data[i];
      const unsigned blockers = NYIR_EFFECT_WRITE_LOCAL | NYIR_EFFECT_CALL |
                                NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_IO |
                                NYIR_EFFECT_THREAD | NYIR_EFFECT_FFI |
                                NYIR_EFFECT_FENV | NYIR_EFFECT_VOLATILE |
                                NYIR_EFFECT_UNKNOWN_SIDE_EFFECT;
      if (nyr_effective_effects(in) & blockers)
        return false;
      unsigned allowed_effects = NYIR_EFFECT_CONTROL;
      if (in->op == NYIR_LOAD_I64)
        allowed_effects |= NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP;
      if (in->op == NYIR_STORE_I64)
        allowed_effects |= NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP;
      if (nyr_effective_effects(in) & ~allowed_effects)
        return false;
      if ((in->op == NYIR_ADD_I64 || in->op == NYIR_SUB_I64 ||
           in->op == NYIR_SHL_I64) &&
          (in->flags & NYIR_INST_F_NARROW32))
        return false;
      switch (in->op) {
      case NYIR_LABEL: case NYIR_NOP: case NYIR_PHI: case NYIR_CONST_I64:
      case NYIR_ADD_I64: case NYIR_SUB_I64: case NYIR_SHL_I64:
      case NYIR_XOR_I64: case NYIR_SAR_I64:
      case NYIR_CMP_I64: case NYIR_BR: case NYIR_BR_IF:
        break;
      case NYIR_LOAD_I64:
        if (in != load)
          return false;
        break;
      case NYIR_STORE_I64:
        if (store || in->c != load->dst || (in->flags & invalid_memory_flags))
          return false;
        store = in;
        break;
      default:
        return false;
      }
    }
  if (!store || p->cfg.inst_block[(size_t)(store - p->f->data)] != l ||
      p->cfg.inst_block[(size_t)(load - p->f->data)] != body)
    return false;
  int sb = bound->b, db = -1;
  int source_delta = 0, dest_delta = 0;
  bool ptr_is_dest = false;
  if (ptr_phi) {
    int64_t offset = 0;
    if (store->a == ptr_phi->dst &&
        pk_shift_step_const(p, load->a, ptr_phi->dst, &offset) &&
        offset == -8) {
      ptr_is_dest = true;
    } else if (load->a == ptr_phi->dst &&
               pk_shift_step_const(p, store->a, ptr_phi->dst, &offset) &&
               offset == 8) {
      ptr_is_dest = false;
    } else {
      return false;
    }
    sb = ptr_init;
  } else if (pointer_iv) {
    int64_t offset = 0;
    if (load->a != phi->dst ||
        !pk_shift_step_const(p, store->a, phi->dst, &offset) || offset != 8)
      return false;
  } else {
    sb = pk_shift_address_base(p, load->a, phi->dst, &narrow_iv, &source_delta);
    db = pk_shift_address_base(p, store->a, phi->dst, &narrow_iv, &dest_delta);
    if (source_delta != 0 || !pk_shift_invariant(p, pre, sb) ||
        !pk_shift_invariant(p, pre, db))
      return false;
  }
  /*
   * Values besides the induction phis cannot escape the skipped iterations.
   */
  for (size_t i = 0; i < p->f->len; ++i) {
    size_t use_block = cfg->inst_block[i];
    if (use_block == h || use_block == body || use_block == l)
      continue;
    const nyr_inst_t *in = &p->f->data[i];
    int args[] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (size_t j = 0; j < sizeof(args) / sizeof(args[0]); ++j) {
      int v = args[j];
      if (v < 0 || v == phi->dst || (ptr_phi && v == ptr_phi->dst) ||
          v >= p->f->next_value || p->defs[v] < 0)
        continue;
      size_t def_block = cfg->inst_block[(size_t)p->defs[v]];
      if (def_block == h || def_block == body || def_block == l)
        return false;
    }
    for (size_t j = 0; j < in->phi_incoming_len; ++j) {
      int v = in->phi_incoming[j].value;
      if (v < 0 || v == phi->dst || (ptr_phi && v == ptr_phi->dst) ||
          v >= p->f->next_value || p->defs[v] < 0)
        continue;
      size_t def_block = cfg->inst_block[(size_t)p->defs[v]];
      if (def_block == h || def_block == body || def_block == l)
        return false;
    }
    for (size_t j = 0; j < in->extra_args_len; ++j) {
      int v = in->extra_args[j];
      if (v < 0 || v == phi->dst || (ptr_phi && v == ptr_phi->dst) ||
          v >= p->f->next_value || p->defs[v] < 0)
        continue;
      size_t def_block = cfg->inst_block[(size_t)p->defs[v]];
      if (def_block == h || def_block == body || def_block == l)
        return false;
    }
  }
  int allocation = -1;
  int64_t allocation_size = 0;
  bool heap = false;
  for (size_t i = 0; i < p->f->len; ++i) {
    const nyr_inst_t *in = &p->f->data[i];
    if (in->op == NYIR_ALLOCA && in->imm >= 72 &&
        pk_shift_invariant(p, pre, in->dst)) {
      allocation = in->dst;
      allocation_size = in->imm;
      break;
    }
  }
  if (allocation < 0 && p->f->untagged_values && !p->f->no_builtin) {
    for (size_t i = 0; i < p->f->len; ++i) {
      const nyr_inst_t *in = &p->f->data[i];
      int64_t bytes = 0;
      if (in->op != NYIR_CALL || !in->symbol ||
          strcmp(in->symbol, "malloc") != 0 ||
          !(in->flags & NYIR_INST_F_LIBC_ALLOC) ||
          (in->flags & (NYIR_INST_F_INDIRECT | NYIR_INST_F_VARIADIC)) ||
          !pk_shift_invariant(p, pre, in->dst) ||
          !pk_const(p, in->a, &bytes) || bytes < 72 ||
          !pk_shift_private_heap(p->f, in->dst, sb))
        continue;
      allocation = in->dst;
      allocation_size = bytes;
      heap = true;
      break;
    }
  }
  if (allocation < 0)
    return false;
  *m = (pk_shift_t){.header = h, .latch = l, .pre = pre, .body = body,
                    .phi_at = phi_at, .ptr_phi_at = ptr_phi_at,
                    .iv = phi->dst, .init = init,
                    .ptr_iv = ptr_phi ? ptr_phi->dst : -1,
                    .ptr_init = ptr_init,
                    .lower = bound->b, .source_base = sb, .dest_base = db,
                    .key = key, .allocation = allocation,
                    .stop_cmp = stop_cmp, .bias_source = bias_source,
                    .bias_key = bias_key,
                    .strict_bound = bound->cmp == NYIR_CMP_GT,
                    .heap = heap,
                    .pointer_iv = pointer_iv, .narrow_iv = narrow_iv,
                    .shifted_index = dest_delta == 1,
                    .has_ptr_phi = ptr_phi != NULL,
                    .ptr_is_dest = ptr_is_dest,
                    .allocation_size = allocation_size};
  return true;
}

static bool pk_shift_transform(pk_t *p, const pk_shift_t *m) {
  nyr_func_t *f = p->f;
  int64_t label_max = 0;
  for (size_t i = 0; i < f->len; ++i)
    if ((f->data[i].op == NYIR_LABEL || f->data[i].op == NYIR_BR ||
         f->data[i].op == NYIR_BR_IF) && f->data[i].imm > label_max)
      label_max = f->data[i].imm;
  if (label_max > INT64_MAX - 6)
    return false;
  int64_t prep = label_max + 1, header = label_max + 2;
  int64_t window = label_max + 3, compare = label_max + 4;
  int64_t store = label_max + 5, fallback = label_max + 6;
  size_t start = f->len;
  if (!pk_label(p, prep))
    return false;
  int zero = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 0, NYIR_CMP_EQ);
  int three = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 3, NYIR_CMP_EQ);
  int seven = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 7, NYIR_CMP_EQ);
  int eight = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 8, NYIR_CMP_EQ);
  int first_delta = m->pointer_iv
                    ? pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 56, NYIR_CMP_EQ)
                    : seven;
  int packet_step = m->pointer_iv
                    ? pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 64, NYIR_CMP_EQ)
                    : eight;
  int bound_delta = (m->pointer_iv && m->strict_bound)
                    ? pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 57, NYIR_CMP_EQ)
                    : m->strict_bound ? eight : first_delta;
  int thirty_two = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 32, NYIR_CMP_EQ);
  int max_lower = pk_emit(p, NYIR_CONST_I64, -1, -1, -1,
                         INT64_MAX - (m->pointer_iv ? 57 : 8), NYIR_CMP_EQ);
  int max_index = pk_emit(p, NYIR_CONST_I64, -1, -1, -1,
                          m->pointer_iv ? INT64_MAX
                          : m->narrow_iv ? INT32_MAX - m->shifted_index
                                         : INT64_MAX / 8,
                          NYIR_CMP_EQ);
  int limit = pk_emit(p, NYIR_CONST_I64, -1, -1, -1,
                      INT64_MAX - m->allocation_size, NYIR_CMP_EQ);
  int extent = pk_emit(p, NYIR_CONST_I64, -1, -1, -1,
                       m->allocation_size - 72, NYIR_CMP_EQ);
  int last = pk_emit(p, NYIR_ADD_I64, m->allocation, extent, -1, 0,
                     NYIR_CMP_EQ);
  int minimum = pk_emit(p, NYIR_ADD_I64, m->lower, bound_delta, -1, 0,
                        NYIR_CMP_EQ);
  int ptr_first_delta = m->has_ptr_phi
                        ? pk_emit(p, NYIR_CONST_I64, -1, -1, -1,
                                  m->ptr_is_dest ? 64 : 56, NYIR_CMP_EQ)
                        : -1;
  int ptr_step = (m->has_ptr_phi && !m->ptr_is_dest)
                 ? pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 64, NYIR_CMP_EQ)
                 : -1;
  int same;
  if (m->has_ptr_phi) {
    same = pk_emit(p, NYIR_CMP_I64, m->init, minimum, -1, NYIR_CMP_GE,
                   NYIR_CMP_GE);
  } else if (m->pointer_iv) {
    same = pk_emit(p, NYIR_CMP_I64, m->init, zero, -1, NYIR_CMP_GE,
                    NYIR_CMP_GE);
  } else {
    int dest_expected =
        m->shifted_index ? m->source_base :
        pk_emit(p, NYIR_ADD_I64, m->source_base, eight, -1, 0, NYIR_CMP_EQ);
    if (dest_expected < 0)
      return false;
    same = pk_emit(p, NYIR_CMP_I64, dest_expected, m->dest_base, -1,
                    NYIR_CMP_EQ, NYIR_CMP_EQ);
  }
  int low_ok = pk_emit(p, NYIR_CMP_I64, m->allocation, zero, -1,
                       m->heap ? NYIR_CMP_GT : NYIR_CMP_GE,
                       m->heap ? NYIR_CMP_GT : NYIR_CMP_GE);
  int high_ok = pk_emit(p, NYIR_CMP_I64, m->allocation, limit, -1,
                        NYIR_CMP_LE, NYIR_CMP_LE);
  int safe = pk_emit(p, NYIR_AND_I64, low_ok, high_ok, -1, 0, NYIR_CMP_EQ);
  int lower_ok = pk_emit(p, NYIR_CMP_I64, m->lower, max_lower, -1,
                         NYIR_CMP_LE, NYIR_CMP_LE);
  int lower_nonnegative = pk_emit(p, NYIR_CMP_I64, m->lower, zero, -1,
                                  NYIR_CMP_GE, NYIR_CMP_GE);
  int index_ok = pk_emit(p, NYIR_CMP_I64, m->init, max_index, -1,
                         NYIR_CMP_LE, NYIR_CMP_LE);
  int base_ok, initial_first = 0, initial_address, initial_low;
  if (m->has_ptr_phi) {
    int ptr_ge_alloc = pk_emit(p, NYIR_CMP_I64, m->ptr_init, m->allocation, -1,
                               NYIR_CMP_GE, NYIR_CMP_GE);
    initial_address = pk_emit(p, NYIR_SUB_I64, m->ptr_init, ptr_first_delta, -1,
                              0, NYIR_CMP_EQ);
    int span_iters = pk_emit(p, NYIR_SUB_I64, m->init, minimum, -1, 0,
                             NYIR_CMP_EQ);
    int span_bytes = pk_emit(p, NYIR_SHL_I64, span_iters, three, -1, 0,
                             NYIR_CMP_EQ);
    int min_address = pk_emit(p, NYIR_SUB_I64, initial_address, span_bytes, -1,
                              0, NYIR_CMP_EQ);
    int min_ok = pk_emit(p, NYIR_CMP_I64, min_address, m->allocation, -1,
                         NYIR_CMP_GE, NYIR_CMP_GE);
    if (ptr_ge_alloc < 0 || span_iters < 0 || span_bytes < 0 ||
        min_address < 0 || min_ok < 0)
      return false;
    base_ok = pk_emit(p, NYIR_AND_I64, ptr_ge_alloc, min_ok, -1, 0,
                      NYIR_CMP_EQ);
    initial_low = pk_emit(p, NYIR_CMP_I64, initial_address, m->allocation, -1,
                          NYIR_CMP_GE, NYIR_CMP_GE);
  } else {
    base_ok = pk_emit(p, NYIR_CMP_I64, m->source_base, m->allocation, -1,
                      NYIR_CMP_GE, NYIR_CMP_GE);
    initial_first = pk_emit(p, NYIR_SUB_I64, m->init, first_delta, -1, 0,
                            NYIR_CMP_EQ);
    initial_address = initial_first;
    if (!m->pointer_iv) {
      int initial_offset = pk_emit(p, NYIR_SHL_I64, initial_first, three, -1, 0,
                                   NYIR_CMP_EQ);
      if (initial_offset < 0)
        return false;
      initial_address = pk_emit(p, NYIR_ADD_I64, m->source_base, initial_offset,
                                -1, 0, NYIR_CMP_EQ);
    }
    initial_low = pk_emit(p, NYIR_CMP_I64, initial_address, m->source_base,
                          -1, NYIR_CMP_GE, NYIR_CMP_GE);
  }
  int initial_high = pk_emit(p, NYIR_CMP_I64, initial_address, last, -1,
                             NYIR_CMP_LE, NYIR_CMP_LE);
  int safe_lower = pk_emit(p, NYIR_AND_I64, safe, lower_ok, -1, 0,
                           NYIR_CMP_EQ);
  safe_lower = pk_emit(p, NYIR_AND_I64, safe_lower, lower_nonnegative, -1, 0,
                       NYIR_CMP_EQ);
  int safe_source = pk_emit(p, NYIR_AND_I64, index_ok, base_ok, -1, 0,
                            NYIR_CMP_EQ);
  int safe_initial = pk_emit(p, NYIR_AND_I64, initial_low, initial_high, -1,
                              0, NYIR_CMP_EQ);
  safe_source = pk_emit(p, NYIR_AND_I64, safe_source, safe_initial, -1, 0,
                        NYIR_CMP_EQ);
  int enabled = pk_emit(p, NYIR_AND_I64, safe_lower, same, -1, 0, NYIR_CMP_EQ);
  enabled = pk_emit(p, NYIR_AND_I64, enabled, safe_source, -1, 0, NYIR_CMP_EQ);
  int sign = -1, vector_sign = -1, key_value = m->key;
  if (m->bias_source) {
    sign = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, INT64_MIN, NYIR_CMP_EQ);
    vector_sign = pk_emit(p, NYIR_VEC8_SET1_I64, sign, -1, -1, 0,
                          NYIR_CMP_EQ);
    if (m->bias_key)
      key_value = pk_emit(p, NYIR_XOR_I64, m->key, sign, -1, 0, NYIR_CMP_EQ);
  }
  int key = pk_emit(p, NYIR_VEC8_SET1_I64, key_value, -1, -1, 0, NYIR_CMP_EQ);
  if (zero < 0 || three < 0 || seven < 0 || eight < 0 || thirty_two < 0 ||
      first_delta < 0 || packet_step < 0 || bound_delta < 0 ||
      max_lower < 0 || max_index < 0 || minimum < 0 || lower_ok < 0 ||
      lower_nonnegative < 0 || index_ok < 0 || base_ok < 0 ||
      initial_first < 0 || initial_address < 0 ||
      initial_low < 0 || initial_high < 0 || safe_source < 0 || safe_initial < 0 ||
      safe_lower < 0 || limit < 0 ||
      extent < 0 || last < 0 || same < 0 || low_ok < 0 ||
      high_ok < 0 || safe < 0 || enabled < 0 || key_value < 0 || key < 0 ||
      (m->has_ptr_phi &&
       (ptr_first_delta < 0 || (!m->ptr_is_dest && ptr_step < 0))) ||
      (m->bias_source && (sign < 0 || vector_sign < 0)) || !pk_br(p, header) ||
      !pk_label(p, header))
    return false;
  int phi_at = pk_phi2(p, prep, m->init);
  if (phi_at < 0)
    return false;
  int iv = f->data[phi_at].dst;
  int ptr_phi_new_at = -1, ptr_iv = -1;
  if (m->has_ptr_phi) {
    ptr_phi_new_at = pk_phi2(p, prep, m->ptr_init);
    if (ptr_phi_new_at < 0)
      return false;
    ptr_iv = f->data[ptr_phi_new_at].dst;
  }
  int enough = pk_emit(p, NYIR_CMP_I64, iv, minimum, -1, NYIR_CMP_GE,
                       NYIR_CMP_GE);
  int run = pk_emit(p, NYIR_AND_I64, enabled, enough, -1, 0, NYIR_CMP_EQ);
  if (enough < 0 || run < 0 || !pk_br_if(p, run, window) ||
      !pk_br(p, fallback) || !pk_label(p, window))
    return false;
  int first = 0, source = -1;
  if (m->has_ptr_phi) {
    source = pk_emit(p, NYIR_SUB_I64, ptr_iv, ptr_first_delta, -1, 0,
                     NYIR_CMP_EQ);
  } else {
    first = pk_emit(p, NYIR_SUB_I64, iv, first_delta, -1, 0, NYIR_CMP_EQ);
    source = first;
    if (!m->pointer_iv) {
      int offset = pk_emit(p, NYIR_SHL_I64, first, three, -1, 0, NYIR_CMP_EQ);
      if (offset < 0)
        return false;
      source = pk_emit(p, NYIR_ADD_I64, m->source_base, offset, -1, 0,
                       NYIR_CMP_EQ);
    }
  }
  /*
   * The first packet is in the allocation, source_base is at or above its
   * start, and the nonnegative induction value only decreases.  Every later
   * packet therefore stays between those already checked addresses.
   */
  if (first < 0 || source < 0 || !pk_br(p, compare) ||
      !pk_label(p, compare))
    return false;
  int high_source = pk_emit(p, NYIR_ADD_I64, source, thirty_two, -1, 0,
                            NYIR_CMP_EQ);
  int values = pk_emit(p, NYIR_VEC8_LOAD_I64, source, -1, -1, 0, NYIR_CMP_EQ);
  int high_values = pk_emit(p, NYIR_VEC8_LOAD_I64, high_source, -1, -1, 0,
                            NYIR_CMP_EQ);
  int compare_values = values, compare_high_values = high_values;
  if (m->bias_source) {
    compare_values = pk_emit(p, NYIR_VEC8_XOR_I64, values, vector_sign, -1, 0,
                             NYIR_CMP_EQ);
    compare_high_values = pk_emit(p, NYIR_VEC8_XOR_I64, high_values, vector_sign,
                                  -1, 0, NYIR_CMP_EQ);
  }
  int mismatch = pk_emit(p, NYIR_VEC8_CMP_I64, compare_values, key, -1,
                         m->stop_cmp, m->stop_cmp);
  int high_mismatch = pk_emit(p, NYIR_VEC8_CMP_I64, compare_high_values, key, -1,
                              m->stop_cmp, m->stop_cmp);
  int either = pk_emit(p, NYIR_VEC8_OR_I64, mismatch, high_mismatch, -1, 0,
                       NYIR_CMP_EQ);
  int sum = pk_emit(p, NYIR_VEC8_REDUCE_ADD_I64, zero, either, -1, 0,
                    NYIR_CMP_EQ);
  int any = pk_emit(p, NYIR_CMP_I64, sum, zero, -1, NYIR_CMP_NE, NYIR_CMP_NE);
  if (high_source < 0 || values < 0 || high_values < 0 || compare_values < 0 ||
      compare_high_values < 0 || mismatch < 0 ||
      high_mismatch < 0 || either < 0 || sum < 0 || any < 0 ||
      !pk_br_if(p, any, fallback) || !pk_label(p, store))
    return false;
  int destination = pk_emit(p, NYIR_ADD_I64, source, eight, -1, 0, NYIR_CMP_EQ);
  nyr_inst_t st = {.op = NYIR_VEC8_STORE_I64, .dst = -1, .a = destination,
                   .b = values, .c = -1, .d = -1, .e = -1, .f = -1};
  int high_destination = pk_emit(p, NYIR_ADD_I64, destination, thirty_two, -1,
                                 0, NYIR_CMP_EQ);
  nyr_inst_t high_st = {.op = NYIR_VEC8_STORE_I64, .dst = -1,
                        .a = high_destination, .b = high_values, .c = -1,
                        .d = -1, .e = -1, .f = -1};
  size_t before_store = f->len;
  nyr_ir_emit(f, high_st);
  if (f->len != before_store + 1)
    return false;
  before_store = f->len;
  nyr_ir_emit(f, st);
  if (f->len != before_store + 1)
    return false;
  int next = pk_emit(p, NYIR_SUB_I64, iv, packet_step, -1, 0, NYIR_CMP_EQ);
  int ptr_next = m->has_ptr_phi
                 ? (m->ptr_is_dest
                    ? source
                    : pk_emit(p, NYIR_SUB_I64, ptr_iv, ptr_step, -1, 0,
                              NYIR_CMP_EQ))
                 : -1;
  if (destination < 0 || high_destination < 0 || next < 0 ||
      (m->has_ptr_phi && ptr_next < 0) || !pk_br(p, header) ||
      !pk_label(p, fallback) || !pk_br(p, p->cfg.block_label[m->header]))
    return false;
  f->data[phi_at].phi_incoming[1] = (nyr_phi_incoming_t){store, next};
  if (m->has_ptr_phi)
    f->data[ptr_phi_new_at].phi_incoming[1] =
        (nyr_phi_incoming_t){store, ptr_next};
  nyr_inst_t *scalar_phi = &f->data[m->phi_at];
  bool changed = false;
  for (size_t i = 0; i < scalar_phi->phi_incoming_len; ++i)
    if (scalar_phi->phi_incoming[i].predecessor_label ==
        p->cfg.block_label[m->pre]) {
      scalar_phi->phi_incoming[i] = (nyr_phi_incoming_t){fallback, iv};
      changed = true;
    }
  if (!changed)
    return false;
  if (m->has_ptr_phi) {
    nyr_inst_t *scalar_ptr_phi = &f->data[m->ptr_phi_at];
    bool ptr_changed = false;
    for (size_t i = 0; i < scalar_ptr_phi->phi_incoming_len; ++i)
      if (scalar_ptr_phi->phi_incoming[i].predecessor_label ==
          p->cfg.block_label[m->pre]) {
        scalar_ptr_phi->phi_incoming[i] =
            (nyr_phi_incoming_t){fallback, ptr_iv};
        ptr_changed = true;
      }
    if (!ptr_changed)
      return false;
  }
  const nyr_inst_t *preterm = pk_term(p, m->pre);
  if (preterm && preterm->op == NYIR_BR)
    f->data[(size_t)(preterm - f->data)].imm = prep;
  size_t at = p->cfg.block_start[m->header];
  size_t n = f->len - start;
  nyr_inst_t *generated = malloc(n * sizeof(*generated));
  if (!generated)
    return false;
  memcpy(generated, &f->data[start], n * sizeof(*generated));
  memmove(&f->data[at + n], &f->data[at], (start - at) * sizeof(*generated));
  memcpy(&f->data[at], generated, n * sizeof(*generated));
  free(generated);
  return true;
}

static int pk_shift_try(nyr_func_t *f, const nyr_cfg_t *cfg, int *defs) {
  pk_t p = {.f = f, .cfg = *cfg, .defs = defs};
  pk_shift_t match = {0};
  bool found = false;
  for (size_t b = 0; b < p.cfg.block_count && !found; ++b)
    for (size_t e = p.cfg.succ_offsets[b]; e < p.cfg.succ_offsets[b + 1]; ++e)
      if (p.cfg.backedge_edges[e] &&
          pk_shift_match_candidate(&p, p.cfg.succ_blocks[e], b, &match)) {
        found = true;
        break;
      }
  int result = 0;
  if (found) {
    nyr_func_t work = {0};
    if (!nyr_ir_func_clone(f, &work)) {
      result = -1;
    } else {
      p.f = &work;
      char err[256] = {0};
      if (pk_shift_transform(&p, &match) && nyr_ir_verify(&work, err, sizeof(err))) {
        nyr_func_replace(f, &work);
        result = 1;
      } else {
        if (getenv("NYTRIX_PACKETIZE_TRACE"))
          fprintf(stderr, "packetize shift: rejected: %s\n", err);
        nyr_ir_func_free(&work);
      }
    }
  }
  return result;
}

static int pk_remap_operand(int v, const int *map, int count) {
  return v >= 0 && v < count && map[v] >= 0 ? map[v] : v;
}

static int pk_max_other(const pk_t *p, const nyr_inst_t *sel, int v) {
  if (!sel || sel->op != NYIR_SELECT_I64)
    return -1;
  const nyr_inst_t *cmp = pk_def(p, sel->a);
  if (!cmp || cmp->op != NYIR_CMP_I64)
    return -1;
  int hi = sel->b, lo = sel->c;
  if (cmp->cmp == NYIR_CMP_LT || cmp->cmp == NYIR_CMP_LE) {
    hi = sel->c;
    lo = sel->b;
  } else if (cmp->cmp != NYIR_CMP_GT && cmp->cmp != NYIR_CMP_GE) {
    return -1;
  }
  if (cmp->a != hi || cmp->b != lo)
    return -1;
  return hi == v ? lo : lo == v ? hi : -1;
}

static bool pk_nonnegative_max(const pk_t *p, int v, unsigned *budget,
                               unsigned depth) {
  int64_t k;
  if (pk_const(p, v, &k))
    return k >= 0;
  if (!*budget || !depth)
    return false;
  --*budget;
  const nyr_inst_t *in = pk_def(p, v);
  if (!in)
    return false;
  if (in->op == NYIR_PHI && in->phi_incoming_len > 0) {
    for (size_t i = 0; i < in->phi_incoming_len; ++i)
      if (!pk_nonnegative_max(p, in->phi_incoming[i].value, budget, depth - 1))
        return false;
    return true;
  }
  return pk_max_other(p, in, in->b) >= 0 &&
         (pk_nonnegative_max(p, in->c, budget, depth - 1) ||
          pk_nonnegative_max(p, in->b, budget, depth - 1));
}

/*
 * A zero-length mismatch does not change a nonnegative running maximum.
 * If the scalar exit only updates that maximum, route the peeled mismatch
 * directly to its continuation and add the old maximum to its PHI.
 */
static bool pk_probe_max_exit(pk_t *p, size_t exit, int iv, int64_t mismatch,
                               int64_t *target) {
  const nyr_cfg_t *cfg = &p->cfg;
  nyr_func_t *f = p->f;
  const nyr_inst_t *sel = NULL, *term = pk_term(p, exit);
  size_t next;
  if (!term || term->op != NYIR_BR ||
      !nyr_cfg_block_for_label(cfg, term->imm, &next) || next != exit + 1)
    return false;
  for (size_t i = cfg->block_start[exit]; i < cfg->block_end[exit]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_SELECT_I64 && !sel)
      sel = in;
    else if (in->op != NYIR_LABEL && in->op != NYIR_NOP && in != term &&
             (in->op != NYIR_CMP_I64 || nyr_effective_effects(in)))
      return false;
  }
  int old_max = pk_max_other(p, sel, iv);
  unsigned budget = 8192;
  if (old_max < 0 || !pk_nonnegative_max(p, old_max, &budget, 32))
    return false;
  int64_t exit_label = cfg->block_label[exit];
  size_t count = 0;
  for (size_t i = cfg->block_start[next]; i < cfg->block_end[next]; ++i) {
    nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    bool found = false;
    for (size_t j = 0; j < phi->phi_incoming_len; ++j)
      if (phi->phi_incoming[j].predecessor_label == exit_label) {
        int v = phi->phi_incoming[j].value;
        if (v != sel->dst)
          return false;
        found = true;
      }
    if (!found)
      return false;
    ++count;
  }
  if (count != 1)
    return false;
  for (size_t i = cfg->block_start[next]; i < cfg->block_end[next]; ++i) {
    nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI)
      continue;
    nyr_phi_incoming_t *inc = realloc(
        phi->phi_incoming, (phi->phi_incoming_len + 1) * sizeof(*inc));
    if (!inc)
      return false;
    phi->phi_incoming = inc;
    inc[phi->phi_incoming_len++] = (nyr_phi_incoming_t){mismatch, old_max};
    *target = term->imm;
    return true;
  }
  return false;
}

/*
 * Peel the first probe of a bounded equality scan. All checks precede the
 * same accesses as in the original loop. Constant folding removes address
 * arithmetic and the constant part of the bound, and the first probe of
 * adjacent scans can share loads. Continued matches start at index one.
 */
static bool pk_peel_probe(pk_t *p, size_t h, size_t l, int64_t stop_label) {
  nyr_func_t *f = p->f;
  const nyr_cfg_t *cfg = &p->cfg;
  int64_t header = cfg->block_label[h], latch = cfg->block_label[l];
  if (header < 0 || latch < 0 || l <= h || l - h > 7 ||
      cfg->pred_offsets[h + 1] - cfg->pred_offsets[h] != 2)
    return false;
  size_t end_block;
  if (!nyr_cfg_block_for_label(cfg, stop_label, &end_block) ||
      end_block != l + 1)
    return false;
  size_t pre = SIZE_MAX;
  for (size_t e = cfg->pred_offsets[h]; e < cfg->pred_offsets[h + 1]; ++e)
    if (cfg->pred_blocks[e] != l)
      pre = cfg->pred_blocks[e];
  if (pre == SIZE_MAX || pre + 1 != h || cfg->block_label[pre] < 0 ||
      cfg->succ_offsets[pre + 1] - cfg->succ_offsets[pre] != 1)
    return false;
  const nyr_inst_t *preterm = pk_term(p, pre);
  if (preterm && (preterm->op != NYIR_BR || preterm->imm != header))
    return false;
  size_t entry = cfg->block_start[h];
  size_t end = cfg->block_start[end_block];
  if (end - entry > 28 || f->data[end].op != NYIR_LABEL ||
      (end + 1 < f->len && f->data[end + 1].op == NYIR_PHI))
    return false;
  size_t phi_at = SIZE_MAX;
  int init = -1, step = -1, iv = -1, loads[2] = {-1, -1};
  unsigned load_count = 0, bounds = 0;
  size_t data_branch = SIZE_MAX;
  for (size_t i = entry; i < end; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->symbol || in->extra_args || in->arg_sizes ||
        (in->phi_incoming && in->op != NYIR_PHI))
      return false;
    switch (in->op) {
    case NYIR_LABEL:
      break;
    case NYIR_PHI:
      if (phi_at != SIZE_MAX || cfg->inst_block[i] != h ||
          in->phi_incoming_len != 2)
        return false;
      phi_at = i;
      iv = in->dst;
      for (size_t k = 0; k < 2; ++k) {
        nyr_phi_incoming_t edge = in->phi_incoming[k];
        if (edge.predecessor_label == cfg->block_label[pre])
          init = edge.value;
        if (edge.predecessor_label == latch)
          step = edge.value;
      }
      break;
    case NYIR_BR:
      if (in->imm != stop_label && in->imm != latch &&
          (in->imm != header || cfg->inst_block[i] != l)) {
        size_t next = cfg->inst_block[i] + 1;
        if (next > l || in->imm != cfg->block_label[next])
          return false;
      }
      break;
    case NYIR_BR_IF: {
      const nyr_inst_t *cmp = pk_def(p, in->a);
      if (!cmp || cmp->op != NYIR_CMP_I64 ||
          (in->imm != stop_label && in->imm != latch))
        return false;
      if (load_count == 0 && in->imm == stop_label) {
        ++bounds;
      } else if (load_count == 2 && data_branch == SIZE_MAX &&
                 (cmp->cmp == NYIR_CMP_EQ || cmp->cmp == NYIR_CMP_NE) &&
                 ((cmp->a == loads[0] && cmp->b == loads[1]) ||
                  (cmp->a == loads[1] && cmp->b == loads[0]))) {
        data_branch = i;
      } else {
        return false;
      }
      break;
    }
    case NYIR_LOAD_I64:
      if (load_count == 2 ||
          (nyr_effective_effects(in) &
           ~(NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP)))
        return false;
      loads[load_count++] = in->dst;
      break;
    case NYIR_NOP: case NYIR_CONST_I64: case NYIR_COPY: case NYIR_ADD_I64:
    case NYIR_SUB_I64: case NYIR_SHL_I64: case NYIR_CMP_I64:
      if (nyr_effective_effects(in))
        return false;
      break;
    default:
      return false;
    }
  }
  int64_t k;
  const nyr_inst_t *advance = pk_def(p, step);
  if (data_branch == SIZE_MAX || bounds < 2 || phi_at == SIZE_MAX ||
      !pk_const(p, init, &k) || k != 0 || !advance ||
      advance->op != NYIR_ADD_I64 ||
      !((advance->a == iv && pk_const(p, advance->b, &k)) ||
        (advance->b == iv && pk_const(p, advance->a, &k))) || k != 1)
    return false;
  for (size_t e = cfg->pred_offsets[end_block];
       e < cfg->pred_offsets[end_block + 1]; ++e)
    if (cfg->pred_blocks[e] < h || cfg->pred_blocks[e] > l)
      return false;

  int64_t first = nyr_fresh_label(f);
  int count = f->next_value;
  const nyr_inst_t *last = pk_term(p, cfg->block_count - 1);
  if (first < 0 || first > INT64_MAX - 10 || count > INT_MAX - 30 ||
      !last || (last->op != NYIR_RET && last->op != NYIR_BR))
    return false;
  int64_t slow_label = first + (int64_t)(l - h);
  int64_t mismatch = slow_label + 1, mismatch_target = -1;
  if (!pk_probe_max_exit(p, end_block, iv, mismatch, &mismatch_target))
    return false;
  int *map = malloc((size_t)count * sizeof(*map));
  if (!map)
    return false;
  for (int i = 0; i < count; ++i)
    map[i] = -1;
  map[iv] = init;

  size_t original_len = f->len;
  size_t preterm_at = preterm ? (size_t)(preterm - f->data) : SIZE_MAX;
  for (size_t i = entry; i < data_branch; ++i) {
    nyr_inst_t in = f->data[i];
    if (in.op == NYIR_PHI || in.op == NYIR_NOP)
      continue;
    if (in.op == NYIR_LABEL)
      in.imm = first + (int64_t)(cfg->inst_block[i] - h);
    if (in.op == NYIR_BR || in.op == NYIR_BR_IF) {
      size_t target;
      if (in.imm == stop_label) {
        in.imm = mismatch;
      } else {
        if (!nyr_cfg_block_for_label(cfg, in.imm, &target) ||
            target <= h || target > l)
          goto fail_map;
        in.imm = first + (int64_t)(target - h);
      }
    }
    in.a = pk_remap_operand(in.a, map, count);
    in.b = pk_remap_operand(in.b, map, count);
    in.c = pk_remap_operand(in.c, map, count);
    in.d = pk_remap_operand(in.d, map, count);
    in.e = pk_remap_operand(in.e, map, count);
    in.f = pk_remap_operand(in.f, map, count);
    int old = in.dst;
    if (old >= 0)
      map[old] = in.dst = f->next_value++;
    size_t before = f->len;
    nyr_ir_emit(f, in);
    if (f->len != before + 1)
      goto fail_map;
  }
  const nyr_inst_t *branch = &f->data[data_branch];
  int pred = map[branch->a];
  if (pred < 0)
    goto fail_map;
  if (branch->imm == stop_label) {
    for (size_t i = f->len; i > original_len; --i) {
      nyr_inst_t *cmp = &f->data[i - 1];
      if (cmp->dst == pred) {
        cmp->cmp = cmp->cmp == NYIR_CMP_EQ ? NYIR_CMP_NE : NYIR_CMP_EQ;
        break;
      }
    }
  }
  free(map);
  if (!pk_br_if(p, pred, slow_label) || !pk_label(p, mismatch) ||
      !pk_br(p, mismatch_target))
    return false;
  size_t hot_len = f->len - original_len;
  if (!pk_label(p, slow_label))
    return false;
  int one = pk_emit(p, NYIR_CONST_I64, -1, -1, -1, 1, NYIR_CMP_EQ);
  if (one < 0 || !pk_br(p, header))
    return false;
  nyr_inst_t *phi = &f->data[phi_at];
  for (size_t i = 0; i < phi->phi_incoming_len; ++i)
    if (phi->phi_incoming[i].predecessor_label == cfg->block_label[pre])
      phi->phi_incoming[i] = (nyr_phi_incoming_t){slow_label, one};
  if (preterm_at != SIZE_MAX)
    f->data[preterm_at].imm = first;

  /*
   * Move the scan and its scalar exit after the final terminator. Keep the
   * mismatch and the next probe adjacent so they can share a fallthrough.
   */
  size_t slow_end = cfg->block_end[end_block];
  size_t slow_len = slow_end - entry;
  size_t added = f->len - original_len;
  nyr_inst_t moved[80];
  if (added + slow_len > sizeof(moved) / sizeof(*moved))
    return false;
  memcpy(moved, f->data + original_len, added * sizeof(*moved));
  memcpy(moved + added, f->data + entry, slow_len * sizeof(*moved));
  memmove(f->data + entry + hot_len, f->data + slow_end,
          (original_len - slow_end) * sizeof(*moved));
  memcpy(f->data + entry, moved, hot_len * sizeof(*moved));
  memcpy(f->data + original_len - slow_len + hot_len, moved + hot_len,
         (added - hot_len + slow_len) * sizeof(*moved));
  return true;

fail_map:
  free(map);
  return false;
}

static int pk_peel_probes(nyr_func_t *f, const nyr_cfg_t *cfg, int *defs) {
  pk_t p = {.f = f, .cfg = *cfg, .defs = defs};
  if (p.cfg.block_count < 2)
    return 0;
  int changed = 0;
  for (size_t l = 0; p.defs && l + 1 < p.cfg.block_count && !changed; ++l) {
    if (p.cfg.block_label[l + 1] < 0)
      continue;
    for (size_t e = p.cfg.succ_offsets[l]; e < p.cfg.succ_offsets[l + 1]; ++e) {
      if (!p.cfg.backedge_edges[e])
        continue;
      size_t h = p.cfg.succ_blocks[e];
      if (l <= h || l - h > 7 ||
          p.cfg.block_start[l + 1] - p.cfg.block_start[h] > 28)
        continue;
      nyr_func_t work = {0};
      if (!nyr_ir_func_clone(f, &work))
        break;
      p.f = &work;
      char err[256] = {0};
      if (pk_peel_probe(&p, h, l, p.cfg.block_label[l + 1]) &&
          nyr_ir_verify(&work, err, sizeof(err))) {
        nyr_func_replace(f, &work);
        changed = 1;
        break;
      }
      nyr_ir_func_free(&work);
      p.f = f;
      if (err[0] && getenv("NYTRIX_PACKETIZE_TRACE"))
        fprintf(stderr, "peel probe: %s\n", err);
    }
  }
  return changed;
}

/*
 * Standard cleanup, used to drop the retired scalar loop before verification:
 * its blocks are unreachable once the preheader edge is redirected, but their
 * phis no longer match their remaining predecessors.
 */
extern bool nyr_cfg_simplify(nyr_func_t *f);
extern bool nyr_dce(nyr_func_t *f);

static int pk_try(nyr_func_t *f, const nyr_cfg_t *cfg, int *defs) {
  pk_t p = {.f = f, .cfg = *cfg, .defs = defs};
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
  free(p.state);
  return result;
}

static bool pk_switch_off(const char *name) {
  const char *v = getenv(name);
  return v && (strcmp(v, "0") == 0 || strcmp(v, "off") == 0 ||
               strcmp(v, "false") == 0);
}

static bool pk_switch_no(const char *name) {
  const char *v = getenv(name);
  return v && *v && strcmp(v, "0") != 0 && strcmp(v, "off") != 0 &&
         strcmp(v, "false") != 0;
}

static int pk_ensure_analysis(nyr_func_t *f, nyr_cfg_t *cfg, int **defs,
                              bool *valid) {
  if (*valid)
    return 1;
  free(*defs);
  *defs = NULL;
  nyr_cfg_free(cfg);
  memset(cfg, 0, sizeof(*cfg));
  if (!nyr_cfg_build(f, cfg))
    return 0;
  *defs = nyr_build_defs(f);
  if (!*defs) {
    nyr_cfg_free(cfg);
    memset(cfg, 0, sizeof(*cfg));
    return -1;
  }
  *valid = true;
  return 1;
}

bool nyr_packetize(nyr_func_t *f) {
  /*
   * This pass runs in the AVX2 optimization pipeline. Its transform is
   * isolated on a clone and installed only after verification; keep an
   * explicit opt-out for diagnostics and A/B comparisons.
   */
  /* Invariant: NYTRIX_PACKETIZE=0 or NYTRIX_NO_PACKETIZE=1 skips masked/shift/probe packetization without changing scalar semantics. */
  if (pk_switch_off("NYTRIX_PACKETIZE") || pk_switch_no("NYTRIX_NO_PACKETIZE"))
    return true;
  if (!f || f->len == 0 || f->next_value <= 0 || !nyr_has_loop(f))
    return true;
  nyr_cfg_t cfg = {0};
  int *defs = NULL;
  bool valid = false;
  bool ret = true;
  for (int n = 0; n < 4; ++n) {
    int ready = pk_ensure_analysis(f, &cfg, &defs, &valid);
    if (ready < 0) {
      ret = false;
      goto out;
    }
    if (ready == 0)
      break;
    int shifted = pk_shift_try(f, &cfg, defs);
    if (shifted < 0) {
      ret = false;
      goto out;
    }
    if (shifted == 0)
      break;
    valid = false;
  }
  for (int n = 0; n < 4; ++n) {
    int ready = pk_ensure_analysis(f, &cfg, &defs, &valid);
    if (ready < 0) {
      ret = false;
      goto out;
    }
    if (ready == 0)
      break;
    int r = pk_try(f, &cfg, defs);
    if (r < 0) {
      ret = false;
      goto out;
    }
    if (r == 0)
      break;
    valid = false;
    if (getenv("NYTRIX_PACKETIZE_TRACE"))
      fprintf(stderr, "packetize: packetized a search loop (len=%zu)\n",
              f->len);
  }
  bool probes_changed = false;
  for (int n = 0; n < 16; ++n) {
    int ready = pk_ensure_analysis(f, &cfg, &defs, &valid);
    if (ready < 0) {
      ret = false;
      goto out;
    }
    if (ready == 0)
      break;
    int peeled = pk_peel_probes(f, &cfg, defs);
    if (peeled <= 0)
      break;
    probes_changed = true;
    valid = false;
  }
out:
  free(defs);
  nyr_cfg_free(&cfg);
  if (!ret)
    return false;
  if (probes_changed &&
      (!nyr_const_fold(f) || !nyr_sccp(f) || !nyr_peephole(f) || !nyr_cse(f) ||
       !nyr_vrp(f) || !nyr_redundant_load_elim(f) ||
       !nyr_cfg_simplify(f) || !nyr_jump_thread(f) ||
       !nyr_cfg_simplify(f) || !nyr_block_layout(f) || !nyr_dce(f)))
    return false;
  return true;
}
