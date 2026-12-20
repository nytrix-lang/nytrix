/*
 * Recycle non-escaping BigInt/BigFloat temporaries and loop accumulators by
 * inserting guarded rt_free_temp* calls in post-inline NYIR before backend
 * lowering (shared by NYR x86 and LLVM). Gated by NYTRIX_NO_TEMP_RECYCLE=1.
 */
#include "base/trace.h"
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static _Atomic int g_tr_disabled = -1;
static _Atomic int g_tr_trace = -1;

static inline bool tr_disabled(void) {
  int v = atomic_load_explicit(&g_tr_disabled, memory_order_relaxed);
  if (__builtin_expect(v < 0, 0)) {
    const char *e = getenv("NYTRIX_NO_TEMP_RECYCLE");
    v = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
    atomic_store_explicit(&g_tr_disabled, v, memory_order_relaxed);
  }
  return v != 0;
}

static inline bool tr_trace_enabled(void) {
  int v = atomic_load_explicit(&g_tr_trace, memory_order_relaxed);
  if (__builtin_expect(v < 0, 0)) {
    const char *e = getenv("NYTRIX_TRACE_TEMP_RECYCLE");
    v = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
    atomic_store_explicit(&g_tr_trace, v, memory_order_relaxed);
  }
  return v != 0;
}

static bool tr_into_ext_disabled(void) {
  static _Atomic int disabled = -1;
  int v = atomic_load_explicit(&disabled, memory_order_relaxed);
  if (__builtin_expect(v < 0, 0)) {
    const char *e = getenv("NYTRIX_NO_BIGINT_INTO_EXT");
    v = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
    atomic_store_explicit(&disabled, v, memory_order_relaxed);
  }
  return v != 0;
}

static bool tr_is_fresh_producer(const nyr_inst_t *in) {
  if (!in || in->op != NYIR_CALL || in->dst < 0 || !in->symbol)
    return false;
  static const char *const PRODUCERS[] = {
      "rt_bigint_add",         "rt_bigint_sub",
      "rt_bigint_mul",         "rt_bigint_div",
      "rt_bigint_mod",         "rt_bigint_pow",
      "rt_bigint_neg_raw",     "rt_bigint_neg",
      "rt_bigint_abs",         "rt_bigint_and",
      "rt_bigint_or",          "rt_bigint_xor",
      "rt_bigint_shl",         "rt_bigint_shr",
      "rt_bigint_gcd",         "rt_bigint_mul_div_small",
      "rt_bigint_from_i64_raw","rt_bigint_from_int",
      "rt_bigint_from_str",    "rt_bigfloat_add",
      "rt_bigfloat_sub",       "rt_bigfloat_mul",
      "rt_bigfloat_div",       "rt_bigfloat_sqrt",
      "rt_bigfloat_neg",       "rt_bigfloat_abs",
      "rt_bigfloat_pow_int",   "rt_bigfloat_pow_int_raw",
      "rt_bigfloat_from_value","rt_bigfloat_from_value_raw",
  };
  for (size_t i = 0; i < sizeof(PRODUCERS) / sizeof(PRODUCERS[0]); ++i) {
    if (strcmp(in->symbol, PRODUCERS[i]) == 0)
      return true;
  }
  return false;
}

static bool tr_is_alias_forwarder(const nyr_inst_t *in) {
  if (!in || in->dst < 0)
    return false;
  if (in->op == NYIR_COPY)
    return in->a >= 0;
  if (in->op != NYIR_CALL || (in->flags & NYIR_INST_F_INDIRECT) ||
      !in->symbol || in->imm < 1 || in->a < 0)
    return false;
  return strcmp(in->symbol, "rt_any_to_i64") == 0 ||
         strcmp(in->symbol, "rt_untag_i64") == 0 ||
         strcmp(in->symbol, "rt_box_i64") == 0 ||
         strcmp(in->symbol, "rt_tag") == 0;
}

static bool tr_is_safe_rt_symbol(const char *sym) {
  if (!sym)
    return false;
  if (strncmp(sym, "rt_bigint_", 10) == 0 ||
      strncmp(sym, "rt_bigfloat_", 12) == 0 ||
      strncmp(sym, "rt_free_temp", 12) == 0)
    return true;
  static const char *const EXTRA[] = {
      "rt_len", "rt_value_tag", "rt_native_has_tag", "rt_f64_to_i64",
  };
  for (size_t i = 0; i < sizeof(EXTRA) / sizeof(EXTRA[0]); ++i) {
    if (strcmp(sym, EXTRA[i]) == 0)
      return true;
  }
  return false;
}

static bool tr_is_borrowing_use(const nyr_inst_t *in, int v) {
  if (!in)
    return false;
  switch (in->op) {
  case NYIR_CMP_I64:
  case NYIR_AND_I64:
  case NYIR_OR_I64:
  case NYIR_XOR_I64:
  case NYIR_BR_IF:
    return true;
  case NYIR_CALL:
    if ((in->flags & NYIR_INST_F_INDIRECT) || !in->symbol)
      return false;
    (void)v;
    return tr_is_safe_rt_symbol(in->symbol) || tr_is_alias_forwarder(in);
  default:
    return false;
  }
}

static inline bool tr_is_terminator(nyr_op_t op) {
  return op == NYIR_BR || op == NYIR_BR_IF || op == NYIR_RET;
}

static size_t tr_block_tail_pos(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                size_t block) {
  size_t s = cfg->block_start[block];
  size_t e = cfg->block_end[block];
  for (size_t i = s; i < e; ++i) {
    if (tr_is_terminator(f->data[i].op))
      return i;
  }
  return e;
}

static size_t tr_block_phi_pos(const nyr_func_t *f, const nyr_cfg_t *cfg,
                               size_t block) {
  size_t s = cfg->block_start[block];
  size_t e = cfg->block_end[block];
  if (s < e && f->data[s].op == NYIR_LABEL)
    return s + 1;
  return s;
}

typedef struct {
  size_t pos;
  uint32_t seq;
  nyr_inst_t inst;
} tr_edit_t;

typedef struct {
  tr_edit_t *items;
  size_t len;
  size_t cap;
  uint32_t next_seq;
} tr_edit_vec_t;

static void tr_edits_free(tr_edit_vec_t *v, bool free_owned_payloads) {
  if (!v)
    return;
  if (free_owned_payloads) {
    for (size_t i = 0; i < v->len; ++i)
      free(v->items[i].inst.phi_incoming);
  }
  free(v->items);
  v->items = NULL;
  v->len = v->cap = 0;
}

static bool tr_edits_push(tr_edit_vec_t *v, size_t pos, nyr_inst_t inst) {
  if (v->len == v->cap) {
    size_t ncap = v->cap ? v->cap * 2u : 32u;
    tr_edit_t *next = (tr_edit_t *)realloc(v->items, ncap * sizeof(*next));
    if (!next)
      return false;
    v->items = next;
    v->cap = ncap;
  }
  v->items[v->len++] = (tr_edit_t){.pos = pos, .seq = v->next_seq++, .inst = inst};
  return true;
}

static int tr_edit_cmp_desc(const void *pa, const void *pb) {
  const tr_edit_t *a = (const tr_edit_t *)pa;
  const tr_edit_t *b = (const tr_edit_t *)pb;
  if (a->pos != b->pos)
    return a->pos > b->pos ? -1 : 1;
  if (a->seq != b->seq)
    return a->seq > b->seq ? -1 : 1;
  return 0;
}

static bool tr_apply_edits(nyr_func_t *f, tr_edit_vec_t *v) {
  if (!v || v->len == 0)
    return true;
  if (!nir_ensure_inst_space(f, v->len))
    return false;
  qsort(v->items, v->len, sizeof(v->items[0]), tr_edit_cmp_desc);
  for (size_t i = 0; i < v->len; ++i) {
    size_t pos = v->items[i].pos;
    if (pos > f->len)
      return false;
    memmove(&f->data[pos + 1], &f->data[pos],
            (f->len - pos) * sizeof(f->data[0]));
    f->data[pos] = v->items[i].inst;
    f->len++;
  }
  return true;
}

static nyr_inst_t tr_make_base(nyr_op_t op, int dst) {
  nyr_inst_t in = {0};
  in.op = op;
  in.dst = dst;
  in.a = in.b = in.c = in.d = in.e = in.f = -1;
  in.cmp = NYIR_CMP_EQ;
  in.effects = nyr_inst_effects(&in);
  return in;
}

static nyr_inst_t tr_make_const(nyr_func_t *f, int64_t val, int *out_v) {
  int dst = f->next_value++;
  nyr_inst_t in = tr_make_base(NYIR_CONST_I64, dst);
  in.imm = val;
  in.scalar_class = NYIR_SCALAR_I64_RAW;
  *out_v = dst;
  return in;
}

static nyr_inst_t tr_make_phi2(nyr_func_t *f, int64_t l0, int v0, int64_t l1,
                               int v1, int *out_v) {
  nyr_phi_incoming_t *inc =
      (nyr_phi_incoming_t *)malloc(2u * sizeof(nyr_phi_incoming_t));
  if (!inc) {
    *out_v = -1;
    return tr_make_base(NYIR_NOP, -1);
  }
  inc[0] = (nyr_phi_incoming_t){.predecessor_label = l0, .value = v0};
  inc[1] = (nyr_phi_incoming_t){.predecessor_label = l1, .value = v1};
  int dst = f->next_value++;
  nyr_inst_t in = tr_make_base(NYIR_PHI, dst);
  in.phi_incoming = inc;
  in.phi_incoming_len = 2;
  in.scalar_class = NYIR_SCALAR_I64_RAW;
  *out_v = dst;
  return in;
}

static nyr_inst_t tr_make_free_call(nyr_func_t *f, const int *guards,
                                    size_t guard_count, int ptr_v, bool is_loop,
                                    int owned_v) {
  const char *name = "rt_free_temp";
  int argc = 1;
  int args[4] = {ptr_v, -1, -1, -1};
  if (is_loop) {
    name = "rt_free_temp_loop";
    argc = 4;
    args[1] = guards[0];
    args[2] = guards[1];
    args[3] = owned_v;
  } else if (guard_count == 1) {
    name = "rt_free_temp_guard1";
    argc = 2;
    args[1] = guards[0];
  } else if (guard_count == 2) {
    name = "rt_free_temp_guard2";
    argc = 3;
    args[1] = guards[0];
    args[2] = guards[1];
  } else if (guard_count >= 3) {
    name = "rt_free_temp_guard3";
    argc = 4;
    args[1] = guards[0];
    args[2] = guards[1];
    args[3] = guards[2];
  }
  int dst = f->next_value++;
  nyr_inst_t in = tr_make_base(NYIR_CALL, dst);
  in.flags = NYIR_INST_F_EXTERN | NYIR_INST_F_EFFECTS_KNOWN;
  in.effects =
      NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY;
  in.symbol = nyr_func_own_symbol_copy(f, name);
  in.imm = argc;
  in.a = args[0];
  in.b = args[1];
  in.c = args[2];
  in.d = args[3];
  in.scalar_class = NYIR_SCALAR_I64_RAW;
  return in;
}

#define TR_MAX_CLOSURE 64

typedef struct {
  int vals[TR_MAX_CLOSURE];
  size_t val_count;
  size_t users[TR_MAX_CLOSURE * 2u];
  size_t user_count;
} tr_closure_t;

static bool tr_collect_closure(const nyr_func_t *f, const nyr_use_def_t *ud,
                               int root, tr_closure_t *out) {
  if (!f || !ud || root < 0 || (size_t)root >= ud->value_count)
    return false;
  out->val_count = 0;
  out->user_count = 0;
  out->vals[out->val_count++] = root;
  for (size_t qi = 0; qi < out->val_count; ++qi) {
    int cur = out->vals[qi];
    if (cur < 0 || (size_t)cur >= ud->value_count)
      return false;
    size_t u0 = ud->offsets[cur];
    size_t u1 = ud->offsets[cur + 1];
    for (size_t k = u0; k < u1; ++k) {
      size_t ui = ud->users[k];
      if (ui >= f->len)
        return false;
      const nyr_inst_t *u = &f->data[ui];
      if (tr_is_alias_forwarder(u) && u->a == cur) {
        bool seen = false;
        for (size_t p = 0; p < out->val_count; ++p)
          if (out->vals[p] == u->dst) {
            seen = true;
            break;
          }
        if (!seen) {
          if (out->val_count >= TR_MAX_CLOSURE)
            return false;
          out->vals[out->val_count++] = u->dst;
        }
        if (u->op == NYIR_COPY)
          continue;
      }
      bool seen_u = false;
      for (size_t p = 0; p < out->user_count; ++p)
        if (out->users[p] == ui) {
          seen_u = true;
          break;
        }
      if (!seen_u) {
        if (out->user_count >= TR_MAX_CLOSURE * 2u)
          return false;
        out->users[out->user_count++] = ui;
      }
    }
  }
  return true;
}

static bool tr_closure_contains(const tr_closure_t *cl, int val) {
  for (size_t i = 0; i < cl->val_count; ++i)
    if (cl->vals[i] == val)
      return true;
  return false;
}

static void tr_add_guard(int *guards, size_t *count, int val, int exclude) {
  if (val < 0 || val == exclude || *count >= 4)
    return;
  for (size_t i = 0; i < *count; ++i)
    if (guards[i] == val)
      return;
  guards[(*count)++] = val;
}

static bool tr_value_dominates_point(const nyr_cfg_t *cfg, const int *defs,
                                     int v, size_t blk, size_t before_pos) {
  if (v < 0 || defs[v] < 0)
    return false;
  size_t di = (size_t)defs[v];
  size_t dblk = cfg->inst_block[di];
  if (dblk == blk)
    return di < before_pos;
  return nyr_cfg_dominates(cfg, dblk, blk);
}

/*
 * Verify whether `src_blk` precedes `target_blk` on all acyclic paths inside
 * the loop body `member` (with header `header` cut off so backedges don't loop).
 */
static bool tr_block_precedes_in_loop(const nyr_cfg_t *cfg, size_t header,
                                      const bool *member, size_t use_blk,
                                      size_t cut_blk, size_t cut_pos,
                                      size_t use_pos) {
  if (use_blk == cut_blk)
    return use_pos < cut_pos;
  /*
   * Start DFS/BFS from cut_blk's successors inside member \ {header}:
   * if use_blk is NOT reachable after cut_blk, then use_blk always runs
   * strictly before cut_blk along iteration flow.
   */
  bool visited[256];
  size_t stack[256];
  if (cfg->block_count > 256)
    return nyr_cfg_dominates(cfg, use_blk, cut_blk);
  memset(visited, 0, cfg->block_count * sizeof(bool));
  size_t sp = 0;
  for (size_t si = cfg->succ_offsets[cut_blk]; si < cfg->succ_offsets[cut_blk + 1];
       ++si) {
    size_t sb = cfg->succ_blocks[si];
    if (sb != header && member[sb] && !visited[sb]) {
      visited[sb] = true;
      stack[sp++] = sb;
    }
  }
  while (sp > 0) {
    size_t cur = stack[--sp];
    if (cur == use_blk)
      return false;
    for (size_t si = cfg->succ_offsets[cur]; si < cfg->succ_offsets[cur + 1];
         ++si) {
      size_t sb = cfg->succ_blocks[si];
      if (sb != header && member[sb] && !visited[sb]) {
        visited[sb] = true;
        stack[sp++] = sb;
      }
    }
  }
  return nyr_cfg_dominates(cfg, use_blk, cut_blk) || !visited[use_blk];
}

static bool tr_find_header_preds(const nyr_cfg_t *cfg, size_t header,
                                 const bool *member, size_t *out_pre,
                                 size_t *out_latch) {
  size_t p0 = cfg->pred_offsets[header];
  size_t p1 = cfg->pred_offsets[header + 1];
  if (p1 - p0 != 2)
    return false;
  size_t a = cfg->pred_blocks[p0];
  size_t b = cfg->pred_blocks[p0 + 1];
  bool a_in = member[a];
  bool b_in = member[b];
  if (a_in == b_in)
    return false;
  size_t pre = a_in ? b : a;
  size_t latch = a_in ? a : b;
  if (!nyr_cfg_dominates(cfg, header, latch) ||
      !nyr_cfg_dominates(cfg, pre, header))
    return false;
  if (cfg->succ_offsets[latch + 1] - cfg->succ_offsets[latch] != 1)
    return false;
  *out_pre = pre;
  *out_latch = latch;
  return true;
}

static bool tr_match_phi2_labels(const nyr_inst_t *phi, int64_t l0, int64_t l1,
                                 int *v0, int *v1) {
  if (!phi || phi->op != NYIR_PHI || phi->phi_incoming_len != 2)
    return false;
  if (phi->phi_incoming[0].predecessor_label == l0 &&
      phi->phi_incoming[1].predecessor_label == l1) {
    *v0 = phi->phi_incoming[0].value;
    *v1 = phi->phi_incoming[1].value;
    return true;
  }
  if (phi->phi_incoming[0].predecessor_label == l1 &&
      phi->phi_incoming[1].predecessor_label == l0) {
    *v0 = phi->phi_incoming[1].value;
    *v1 = phi->phi_incoming[0].value;
    return true;
  }
  return false;
}

static bool tr_global_sym_safe_in_func(const nyr_func_t *f,
                                       const nyr_use_def_t *ud, const int *defs,
                                       const char *sym) {
  if (!sym || !sym[0])
    return false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_ADDR_SYMBOL || !in->symbol ||
        strcmp(in->symbol, sym) != 0 || in->dst < 0)
      continue;
    int v = in->dst;
    size_t u0 = ud->offsets[v];
    size_t u1 = ud->offsets[v + 1];
    for (size_t k = u0; k < u1; ++k) {
      size_t ui = ud->users[k];
      const nyr_inst_t *u = &f->data[ui];
      if (u->op == NYIR_LOAD_I64 && u->a == v)
        continue;
      if (u->op == NYIR_STORE_I64 && u->a == v && u->c != v)
        continue;
      return false;
    }
  }
  (void)defs;
  return true;
}

static bool tr_collect_cases(nyr_func_t *f, const nyr_cfg_t *cfg,
                             const int *defs, const nyr_use_def_t *ud,
                             tr_edit_vec_t *edits) {
  size_t c1_cnt = 0, c2_cnt = 0, c3_cnt = 0;
  bool *claimed_def = (bool *)calloc(f->len ? f->len : 1, sizeof(bool));
  bool *member =
      cfg->block_count ? (bool *)calloc(cfg->block_count, sizeof(bool)) : NULL;
  if (!claimed_def || (cfg->block_count && !member)) {
    free(claimed_def);
    free(member);
    return false;
  }

  /*
   * Case 2 (loop accumulator PHIs) & Case 3 (overwritten loop globals):
   * Inspect each unique natural loop header with a single backedge latch.
   */
  for (size_t h = 0; h < cfg->block_count; ++h) {
    size_t latch_found = SIZE_MAX;
    size_t latch_edges = 0;
    for (size_t pi = cfg->pred_offsets[h]; pi < cfg->pred_offsets[h + 1];
         ++pi) {
      size_t p = cfg->pred_blocks[pi];
      if (nyr_cfg_is_backedge(cfg, p, h)) {
        latch_found = p;
        latch_edges++;
      }
    }
    if (latch_edges != 1 || latch_found == SIZE_MAX)
      continue;
    if (!nyr_cfg_natural_loop_blocks(cfg, latch_found, h, member,
                                     cfg->block_count))
      continue;
    size_t pre = SIZE_MAX, latch = SIZE_MAX;
    if (!tr_find_header_preds(cfg, h, member, &pre, &latch))
      continue;
    int64_t pre_lbl = cfg->block_label[pre];
    int64_t latch_lbl = cfg->block_label[latch];
    size_t phi_pos = tr_block_phi_pos(f, cfg, h);
    size_t pre_tail = tr_block_tail_pos(f, cfg, pre);
    size_t latch_tail = tr_block_tail_pos(f, cfg, latch);

    /*
     * Case 2: scan PHIs in loop header `h`.
     */
    for (size_t i = cfg->block_start[h]; i < cfg->block_end[h]; ++i) {
      const nyr_inst_t *phi = &f->data[i];
      if (phi->op != NYIR_PHI || phi->dst < 0)
        continue;
      int init_v = -1, next_v = -1;
      if (!tr_match_phi2_labels(phi, pre_lbl, latch_lbl, &init_v, &next_v))
        continue;
      if (init_v < 0 || next_v < 0)
        continue;

      int next_root = nyr_strip_copy_chain(f, defs, next_v, 0);
      if (next_root < 0 || defs[next_root] < 0)
        continue;
      const nyr_inst_t *next_def = &f->data[defs[next_root]];
      size_t next_blk = cfg->inst_block[defs[next_root]];
      if (!member[next_blk])
        continue;

      bool unconditional = tr_is_fresh_producer(next_def);
      bool conditional = false;
      int merge_unch_val = -1, merge_upd_val = -1;
      int64_t upd_lbl = -1;
      size_t upd_blk = SIZE_MAX, merge_blk = SIZE_MAX;
      if (!unconditional && next_def->op == NYIR_PHI &&
          next_def->phi_incoming_len == 2) {
        merge_blk = next_blk;
        int64_t ml0 = next_def->phi_incoming[0].predecessor_label;
        int mv0 = next_def->phi_incoming[0].value;
        int64_t ml1 = next_def->phi_incoming[1].predecessor_label;
        int mv1 = next_def->phi_incoming[1].value;
        int r0 = nyr_strip_copy_chain(f, defs, mv0, 0);
        int r1 = nyr_strip_copy_chain(f, defs, mv1, 0);
        if (r0 == phi->dst && r1 >= 0 && defs[r1] >= 0 &&
            member[cfg->inst_block[defs[r1]]] &&
            tr_is_fresh_producer(&f->data[defs[r1]]) &&
            nyr_cfg_block_for_label(cfg, ml1, &upd_blk) && member[upd_blk] &&
            merge_blk == latch) {
          conditional = true;
          merge_unch_val = mv0;
          merge_upd_val = mv1;
          upd_lbl = ml1;
          (void)ml0;
        } else if (r1 == phi->dst && r0 >= 0 && defs[r0] >= 0 &&
                   member[cfg->inst_block[defs[r0]]] &&
                   tr_is_fresh_producer(&f->data[defs[r0]]) &&
                   nyr_cfg_block_for_label(cfg, ml0, &upd_blk) &&
                   member[upd_blk] && merge_blk == latch) {
          conditional = true;
          merge_unch_val = mv1;
          merge_upd_val = mv0;
          upd_lbl = ml0;
          (void)ml1;
        }
      }
      if (!unconditional && !conditional)
        continue;

      /*
       * Verify all in-loop uses of phi (via copy closure) borrow and precede
       * latch_tail.
       */
      tr_closure_t cl;
      if (!tr_collect_closure(f, ud, phi->dst, &cl))
        continue;
      bool uses_ok = true;
      for (size_t u = 0; u < cl.user_count; ++u) {
        size_t ui = cl.users[u];
        size_t ublk = cfg->inst_block[ui];
        if (!member[ublk])
          continue; /* live exit use outside loop is valid! */
        const nyr_inst_t *uinst = &f->data[ui];
        if (conditional && ui == (size_t)defs[next_root] &&
            (merge_unch_val == phi->dst || tr_closure_contains(&cl, merge_unch_val)))
          continue;
        if (!tr_is_borrowing_use(uinst, phi->dst)) {
          uses_ok = false;
          break;
        }
        if (!tr_block_precedes_in_loop(cfg, h, member, ublk, latch, latch_tail,
                                       ui)) {
          uses_ok = false;
          break;
        }
      }
      if (!uses_ok)
        continue;

      /*
       * Verify init_v and next_v dominate latch_tail.
       */
      if (!tr_value_dominates_point(cfg, defs, init_v, latch, latch_tail) ||
          !tr_value_dominates_point(cfg, defs, next_v, latch, latch_tail))
        continue;

      if (unconditional) {
        int c0 = -1, c1 = -1, owned_phi = -1;
        tr_edits_push(edits, pre_tail, tr_make_const(f, 0, &c0));
        tr_edits_push(edits, latch_tail, tr_make_const(f, 1, &c1));
        tr_edits_push(edits, phi_pos,
                      tr_make_phi2(f, pre_lbl, c0, latch_lbl, c1, &owned_phi));
        int guards[2] = {init_v, next_v};
        tr_edits_push(edits, latch_tail,
                      tr_make_free_call(f, guards, 2, phi->dst, true, owned_phi));
        c2_cnt++;
      } else {
        int c0 = -1, c1 = -1, owned_phi = -1, owned_merge = -1;
        int upd_tail = (int)tr_block_tail_pos(f, cfg, upd_blk);
        size_t merge_phi_pos = tr_block_phi_pos(f, cfg, merge_blk);
        int64_t unch_lbl = (upd_lbl == next_def->phi_incoming[0].predecessor_label)
                               ? next_def->phi_incoming[1].predecessor_label
                               : next_def->phi_incoming[0].predecessor_label;
        /*
         * Allocate owned_phi dst upfront to break circularity with owned_merge
         */
        owned_phi = f->next_value++;
        owned_merge = f->next_value++;
        (void)merge_upd_val;
        tr_edits_push(edits, pre_tail, tr_make_const(f, 0, &c0));
        tr_edits_push(edits, (size_t)upd_tail, tr_make_const(f, 1, &c1));

        nyr_phi_incoming_t *h_inc =
            (nyr_phi_incoming_t *)malloc(2u * sizeof(nyr_phi_incoming_t));
        nyr_phi_incoming_t *m_inc =
            (nyr_phi_incoming_t *)malloc(2u * sizeof(nyr_phi_incoming_t));
        if (!h_inc || !m_inc) {
          free(h_inc);
          free(m_inc);
          free(claimed_def);
          free(member);
          return false;
        }
        h_inc[0] = (nyr_phi_incoming_t){pre_lbl, c0};
        h_inc[1] = (nyr_phi_incoming_t){latch_lbl, owned_merge};
        nyr_inst_t h_phi = tr_make_base(NYIR_PHI, owned_phi);
        h_phi.phi_incoming = h_inc;
        h_phi.phi_incoming_len = 2;
        h_phi.scalar_class = NYIR_SCALAR_I64_RAW;

        m_inc[0] = (nyr_phi_incoming_t){unch_lbl, owned_phi};
        m_inc[1] = (nyr_phi_incoming_t){upd_lbl, c1};
        nyr_inst_t m_phi = tr_make_base(NYIR_PHI, owned_merge);
        m_phi.phi_incoming = m_inc;
        m_phi.phi_incoming_len = 2;
        m_phi.scalar_class = NYIR_SCALAR_I64_RAW;

        tr_edits_push(edits, phi_pos, h_phi);
        tr_edits_push(edits, merge_phi_pos, m_phi);
        int guards[2] = {init_v, next_v};
        tr_edits_push(edits, latch_tail,
                      tr_make_free_call(f, guards, 2, phi->dst, true, owned_phi));
        c2_cnt++;
      }
    }

    /*
     * Case 3: overwritten global store st.i64 sym, fresh_prod inside loop L
     */
    bool loop_calls_safe = true;
    for (size_t b = 0; b < cfg->block_count && loop_calls_safe; ++b) {
      if (!member[b])
        continue;
      for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
        const nyr_inst_t *in = &f->data[i];
        if (in->op == NYIR_CALL &&
            ((in->flags & NYIR_INST_F_INDIRECT) ||
             !(in->flags & NYIR_INST_F_EXTERN) ||
             !(tr_is_safe_rt_symbol(in->symbol) ||
               (!tr_into_ext_disabled() && tr_is_alias_forwarder(in))))) {
          loop_calls_safe = false;
          break;
        }
      }
    }
    if (!loop_calls_safe)
      continue;

    const char *seen_syms[16];
    size_t seen_sym_n = 0;
    for (size_t b = 0; b < cfg->block_count; ++b) {
      if (!member[b] || !nyr_cfg_dominates(cfg, b, latch))
        continue;
      for (size_t i = cfg->block_start[b]; i < cfg->block_end[b]; ++i) {
        const nyr_inst_t *st = &f->data[i];
        if (st->op != NYIR_STORE_I64 || st->a < 0 || st->c < 0 ||
            defs[st->a] < 0)
          continue;
        const nyr_inst_t *addr_def = &f->data[defs[st->a]];
        if (addr_def->op != NYIR_ADDR_SYMBOL || !addr_def->symbol)
          continue;
        const char *sym = addr_def->symbol;
        bool already = false;
        for (size_t k = 0; k < seen_sym_n; ++k)
          if (strcmp(seen_syms[k], sym) == 0) {
            already = true;
            break;
          }
        if (already)
          continue;
        int prod_v = nyr_strip_copy_chain(f, defs, st->c, 0);
        if (prod_v < 0 || defs[prod_v] < 0)
          continue;
        size_t prod_idx = (size_t)defs[prod_v];
        if (!member[cfg->inst_block[prod_idx]] || claimed_def[prod_idx])
          continue;
        const nyr_inst_t *prod = &f->data[prod_idx];
        if (!tr_is_fresh_producer(prod))
          continue;
        if (!tr_value_dominates_point(cfg, defs, prod_v, latch, latch_tail))
          continue;

        /*
         * Ensure sym is only loaded/stored safely across function AND has 0
         * loads and only this store inside loop L.
         */
        if (!tr_global_sym_safe_in_func(f, ud, defs, sym))
          continue;
        size_t sym_stores = 0, sym_loads = 0;
        for (size_t lb = 0; lb < cfg->block_count; ++lb) {
          if (!member[lb])
            continue;
          for (size_t li = cfg->block_start[lb]; li < cfg->block_end[lb]; ++li) {
            const nyr_inst_t *lin = &f->data[li];
            if ((lin->op == NYIR_LOAD_I64 || lin->op == NYIR_STORE_I64) &&
                lin->a >= 0 && defs[lin->a] >= 0) {
              const nyr_inst_t *la = &f->data[defs[lin->a]];
              if (la->op == NYIR_ADDR_SYMBOL && la->symbol &&
                  strcmp(la->symbol, sym) == 0) {
                if (lin->op == NYIR_LOAD_I64)
                  sym_loads++;
                else
                  sym_stores++;
              }
            }
          }
        }
        if (sym_loads != 0 || sym_stores != 1)
          continue;

        /*
         * Verify every use of prod only feeds `st` or borrows inside `b` < i.
         */
        tr_closure_t cl;
        if (!tr_collect_closure(f, ud, prod_v, &cl))
          continue;
        bool prod_ok = true;
        for (size_t u = 0; u < cl.user_count; ++u) {
          size_t ui = cl.users[u];
          if (ui == i)
            continue;
          if (cfg->inst_block[ui] != b || ui >= i ||
              !tr_is_borrowing_use(&f->data[ui], prod_v)) {
            prod_ok = false;
            break;
          }
        }
        if (!prod_ok)
          continue;

        /*
         * Build guards against prod (and up to 2 dominating inputs if any)
         */
        int guards[4];
        size_t gc = 0;
        tr_add_guard(guards, &gc, prod_v, -1);
        if (prod->imm >= 1 && prod->a >= 0 &&
            tr_value_dominates_point(cfg, defs, prod->a, b, i + 1))
          tr_add_guard(guards, &gc, prod->a, -1);
        if (prod->imm >= 2 && prod->b >= 0 &&
            tr_value_dominates_point(cfg, defs, prod->b, b, i + 1))
          tr_add_guard(guards, &gc, prod->b, -1);
        if (gc > 3)
          continue;

        if (seen_sym_n < 16)
          seen_syms[seen_sym_n++] = sym;
        int c0 = -1, prev_phi = -1;
        tr_edits_push(edits, pre_tail, tr_make_const(f, 0, &c0));
        tr_edits_push(edits, phi_pos,
                      tr_make_phi2(f, pre_lbl, c0, latch_lbl, prod_v, &prev_phi));
        tr_edits_push(edits, i + 1,
                      tr_make_free_call(f, guards, gc, prev_phi, false, -1));
        c3_cnt++;
      }
    }
  }

  /*
   * Case 1: single-block non-escaping dead BigInt/BigFloat temps.
   */
  for (size_t b = 0; b < cfg->block_count; ++b) {
    size_t tail = tr_block_tail_pos(f, cfg, b);
    for (size_t i = cfg->block_start[b]; i < tail; ++i) {
      if (claimed_def[i])
        continue;
      const nyr_inst_t *def = &f->data[i];
      if (!tr_is_fresh_producer(def))
        continue;
      tr_closure_t cl;
      if (!tr_collect_closure(f, ud, def->dst, &cl) || cl.user_count == 0)
        continue;
      bool ok = true;
      size_t last_use = i;
      for (size_t u = 0; u < cl.user_count; ++u) {
        size_t ui = cl.users[u];
        if (cfg->inst_block[ui] != b || ui <= i || ui >= tail ||
            !tr_is_borrowing_use(&f->data[ui], def->dst)) {
          ok = false;
          break;
        }
        if (ui > last_use)
          last_use = ui;
      }
      if (!ok || last_use <= i)
        continue;
      int guards[4];
      size_t gc = 0;
      if (def->imm >= 1 && def->a >= 0)
        tr_add_guard(guards, &gc, def->a, def->dst);
      if (def->imm >= 2 && def->b >= 0)
        tr_add_guard(guards, &gc, def->b, def->dst);
      const nyr_inst_t *lu = &f->data[last_use];
      if (lu->op == NYIR_CALL && lu->dst >= 0 && lu->symbol &&
          (strncmp(lu->symbol, "rt_bigint_", 10) == 0 ||
           strncmp(lu->symbol, "rt_bigfloat_", 12) == 0))
        tr_add_guard(guards, &gc, lu->dst, def->dst);
      if (gc > 3)
        continue;
      tr_edits_push(edits, last_use + 1,
                    tr_make_free_call(f, guards, gc, def->dst, false, -1));
      claimed_def[i] = true;
      c1_cnt++;
    }
  }

  free(claimed_def);
  free(member);
  if (tr_trace_enabled() && (c1_cnt || c2_cnt || c3_cnt)) {
    fprintf(stderr, "[temp-recycle] case1=%zu case2=%zu case3=%zu\n", c1_cnt,
            c2_cnt, c3_cnt);
  }
  return true;
}

static bool tr_into_disabled(void) {
  static int disabled = -1;
  if (__builtin_expect(disabled < 0, 0)) {
    const char *e = getenv("NYTRIX_NO_TEMP_INTO");
    disabled = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
  }
  return disabled != 0;
}

static bool tr_newton_disabled(void) {
  static int disabled = -1;
  if (__builtin_expect(disabled < 0, 0)) {
    const char *e = getenv("NYTRIX_NO_BIGINT_NEWTON_FUSE");
    disabled = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
  }
  return disabled != 0;
}

static bool tr_fam_contains(const int *fam, size_t n, int v) {
  for (size_t i = 0; i < n; ++i)
    if (fam[i] == v)
      return true;
  return false;
}

static bool tr_inst_uses(const nyr_inst_t *in, int v);

/*
 * Fold a loop-carried Newton step
 *
 *   q = rt_bigint_div(temp, r)
 *   s = rt_bigint_add(r, q)
 *   old = rt_bigint_div_into_loop(old, owned, init, s, d)
 *
 * into rt_bigint_newton_into_loop(old, owned, init, temp, r, d). The
 * quotient and sum temporaries, their copies and recycle guards disappear;
 * the runtime kernel keeps both intermediates in stack limbs.
 */
static size_t tr_fuse_newton(nyr_func_t *f, int *defs) {
  if (tr_newton_disabled())
    return 0;
  size_t fused = 0;
  for (size_t oi = 0; oi < f->len; ++oi) {
    nyr_inst_t *out = &f->data[oi];
    if (out->op != NYIR_CALL || !out->symbol ||
        strcmp(out->symbol, "rt_bigint_div_into_loop") != 0)
      continue;
    if ((out->flags & NYIR_INST_F_INDIRECT) || out->imm != 5 ||
        out->extra_args || out->arg_sizes || out->a < 0 || out->b < 0 ||
        out->c < 0 || out->d < 0 || out->e < 0)
      continue;
    int old_v = out->a, owned_v = out->b, init_v = out->c;
    int sum_v = out->d, div_v = out->e;
    int sum_root = nyr_strip_copy_chain(f, defs, sum_v, 0);
    if (sum_root < 0 || sum_root >= f->next_value || defs[sum_root] < 0)
      continue;
    size_t ai = (size_t)defs[sum_root];
    if (ai >= oi || ai >= f->len)
      continue;
    nyr_inst_t *add = &f->data[ai];
    if (add->op != NYIR_CALL || !add->symbol || add->imm != 2 ||
        (add->flags & NYIR_INST_F_INDIRECT) || add->extra_args ||
        add->arg_sizes || strcmp(add->symbol, "rt_bigint_add") != 0 ||
        add->a < 0 || add->b < 0)
      continue;
    int opnd[2] = {add->a, add->b};
    int qsel = -1, qroot = -1, rroot = -1, r_v = -1;
    for (int s = 0; s < 2; ++s) {
      int root = nyr_strip_copy_chain(f, defs, opnd[s], 0);
      if (root < 0 || root >= f->next_value || defs[root] < 0 ||
          (size_t)defs[root] >= ai)
        continue;
      nyr_inst_t *cand = &f->data[defs[root]];
      if (cand->op == NYIR_CALL && cand->symbol &&
          strcmp(cand->symbol, "rt_bigint_div") == 0 && cand->imm == 2) {
        qsel = s;
        qroot = root;
        rroot = nyr_strip_copy_chain(f, defs, opnd[1 - s], 0);
        r_v = opnd[1 - s];
      }
    }
    if (qsel < 0 || qroot < 0 || rroot < 0 || rroot >= f->next_value ||
        defs[rroot] < 0 || (size_t)defs[rroot] >= ai)
      continue;
    size_t qi = (size_t)defs[qroot];
    if (qi >= ai || qi >= f->len)
      continue;
    nyr_inst_t *qcall = &f->data[qi];
    if (qcall->op != NYIR_CALL || !qcall->symbol || qcall->imm != 2 ||
        (qcall->flags & NYIR_INST_F_INDIRECT) || qcall->extra_args ||
        qcall->arg_sizes || strcmp(qcall->symbol, "rt_bigint_div") != 0 ||
        qcall->a < 0 || qcall->b < 0)
      continue;
    int den_root = nyr_strip_copy_chain(f, defs, qcall->b, 0);
    if (den_root != rroot)
      continue;
    int temp_v = qcall->a;
    if (old_v == sum_root || owned_v == sum_root || init_v == sum_root ||
        div_v == sum_root || qroot == sum_root || temp_v == sum_root ||
        r_v == sum_root || temp_v == qroot || r_v == qroot || div_v == qroot)
      continue;
    /*
     * Collect the q/sum value family through copies, then require every use
     * outside the fused calls to be a copy or a recycle guard.
     */
    int fam[64];
    size_t famn = 0;
    fam[famn++] = qroot;
    fam[famn++] = sum_root;
    bool grew = true;
    while (grew) {
      grew = false;
      for (size_t i = 0; i < f->len; ++i) {
        const nyr_inst_t *in = &f->data[i];
        if (in->op != NYIR_COPY || in->dst < 0 || in->a < 0)
          continue;
        if (!tr_fam_contains(fam, famn, in->a) ||
            tr_fam_contains(fam, famn, in->dst))
          continue;
        if (famn >= sizeof(fam) / sizeof(fam[0])) {
          famn = 0;
          break;
        }
        fam[famn++] = in->dst;
        grew = true;
      }
    }
    if (famn == 0)
      continue;
    bool ok = true;
    for (size_t i = 0; i < f->len && ok; ++i) {
      const nyr_inst_t *in = &f->data[i];
      bool uses = false;
      for (size_t k = 0; k < famn; ++k)
        if (tr_inst_uses(in, fam[k])) {
          uses = true;
          break;
        }
      if (!uses)
        continue;
      if (i == qi || i == ai || i == oi)
        continue;
      if (in->op == NYIR_COPY && in->dst >= 0 &&
          tr_fam_contains(fam, famn, in->dst))
        continue;
      bool guard = in->op == NYIR_CALL && in->symbol && in->imm >= 2 &&
                   in->imm <= 4 && !(in->flags & NYIR_INST_F_INDIRECT) &&
                   strncmp(in->symbol, "rt_free_temp_guard", 18) == 0;
      if (!guard)
        ok = false;
    }
    if (!ok)
      continue;
    int d_root = nyr_strip_copy_chain(f, defs, div_v, 0);
    bool div_two = false;
    int fi_idx = -1, box_idx = -1;
    int fam2[64];
    size_t fam2n = 0;
    if (d_root >= 0 && d_root < f->next_value && defs[d_root] >= 0 &&
        (size_t)defs[d_root] < oi) {
      size_t fi = (size_t)defs[d_root];
      nyr_inst_t *fic = &f->data[fi];
      if (fi != qi && fi != ai && fic->op == NYIR_CALL && fic->symbol &&
          strcmp(fic->symbol, "rt_bigint_from_int") == 0 && fic->imm == 1 &&
          !(fic->flags & NYIR_INST_F_INDIRECT) && !fic->extra_args &&
          !fic->arg_sizes && fic->a >= 0) {
        int broot = nyr_strip_copy_chain(f, defs, fic->a, 0);
        if (broot >= 0 && broot < f->next_value && defs[broot] >= 0 &&
            (size_t)defs[broot] < fi) {
          size_t bi = (size_t)defs[broot];
          nyr_inst_t *bc = &f->data[bi];
          if (bi != qi && bi != ai && bc->op == NYIR_CALL && bc->symbol &&
              strcmp(bc->symbol, "rt_box_i64") == 0 && bc->imm == 1 &&
              !(bc->flags & NYIR_INST_F_INDIRECT) && !bc->extra_args &&
              !bc->arg_sizes && bc->a >= 0) {
            int croot = nyr_strip_copy_chain(f, defs, bc->a, 0);
            if (croot >= 0 && croot < f->next_value && defs[croot] >= 0) {
              const nyr_inst_t *ci = &f->data[defs[croot]];
              if (ci->op == NYIR_CONST_I64 && ci->imm == 2) {
                fam2[fam2n++] = d_root;
                fam2[fam2n++] = broot;
                bool g2 = true;
                while (g2) {
                  g2 = false;
                  for (size_t i = 0; i < f->len; ++i) {
                    const nyr_inst_t *in = &f->data[i];
                    if (in->op != NYIR_COPY || in->dst < 0 || in->a < 0)
                      continue;
                    if (!tr_fam_contains(fam2, fam2n, in->a) ||
                        tr_fam_contains(fam2, fam2n, in->dst))
                      continue;
                    if (fam2n >= sizeof(fam2) / sizeof(fam2[0])) {
                      fam2n = 0;
                      break;
                    }
                    fam2[fam2n++] = in->dst;
                    g2 = true;
                  }
                }
                bool ok2 = fam2n > 0 && out->dst >= 0;
                int keep_vs[5] = {old_v, owned_v, init_v, sum_v, temp_v};
                for (int k = 0; k < 5 && ok2; ++k)
                  if (tr_fam_contains(fam2, fam2n, keep_vs[k]))
                    ok2 = false;
                if (ok2 && tr_fam_contains(fam2, fam2n, r_v))
                  ok2 = false;
                if (ok2)
                  for (size_t k = 0; k < famn && ok2; ++k)
                    if (tr_fam_contains(fam2, fam2n, fam[k]))
                      ok2 = false;
                for (size_t i = 0; i < f->len && ok2; ++i) {
                  const nyr_inst_t *in = &f->data[i];
                  bool uses2 = false;
                  for (size_t k = 0; k < fam2n; ++k)
                    if (tr_inst_uses(in, fam2[k])) {
                      uses2 = true;
                      break;
                    }
                  if (!uses2)
                    continue;
                  if (i == fi || i == bi || i == oi)
                    continue;
                  if (in->op == NYIR_COPY && in->dst >= 0 &&
                      tr_fam_contains(fam2, fam2n, in->dst))
                    continue;
                  bool guard = in->op == NYIR_CALL && in->symbol &&
                               in->imm >= 2 && in->imm <= 4 &&
                               !(in->flags & NYIR_INST_F_INDIRECT) &&
                               strncmp(in->symbol, "rt_free_temp_guard", 18) ==
                                   0;
                  if (!guard)
                    ok2 = false;
                }
                if (ok2) {
                  div_two = true;
                  fi_idx = (int)fi;
                  box_idx = (int)bi;
                }
              }
            }
          }
        }
      }
    }
    const char *sym = nyr_func_own_symbol_copy(
        f, div_two ? "rt_bigint_newton2_into_loop"
                   : "rt_bigint_newton_into_loop");
    if (!sym)
      continue;
    nyr_scalar_class_t c0 = nyr_call_arg_class_get(out, 0);
    nyr_scalar_class_t c1 = nyr_call_arg_class_get(out, 1);
    nyr_scalar_class_t c2 = nyr_call_arg_class_get(out, 2);
    nyr_scalar_class_t c3 = nyr_call_arg_class_get(qcall, 0);
    nyr_scalar_class_t c4 = nyr_call_arg_class_get(qcall, 1);
    nyr_scalar_class_t c5 = nyr_call_arg_class_get(out, 4);
    int result_v = out->dst;
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *in = &f->data[i];
      if (i == qi || i == ai ||
          (div_two && ((int)i == fi_idx || (int)i == box_idx))) {
        *in = tr_make_base(NYIR_NOP, -1);
        continue;
      }
      if (in->op == NYIR_COPY && in->dst >= 0 &&
          (tr_fam_contains(fam, famn, in->dst) ||
           (div_two && tr_fam_contains(fam2, fam2n, in->dst)))) {
        *in = tr_make_base(NYIR_NOP, -1);
        continue;
      }
      if (in->op != NYIR_CALL || !in->symbol || in->imm < 2 || in->imm > 4 ||
          (in->flags & NYIR_INST_F_INDIRECT) ||
          strncmp(in->symbol, "rt_free_temp_guard", 18) != 0)
        continue;
      if (in->a >= 0 &&
          (tr_fam_contains(fam, famn, in->a) ||
           (div_two && tr_fam_contains(fam2, fam2n, in->a)))) {
        *in = tr_make_base(NYIR_NOP, -1);
        continue;
      }
      if (tr_fam_contains(fam, famn, in->b) ||
          (div_two && tr_fam_contains(fam2, fam2n, in->b)))
        in->b = result_v;
      if (in->imm >= 3 &&
          (tr_fam_contains(fam, famn, in->c) ||
           (div_two && tr_fam_contains(fam2, fam2n, in->c))))
        in->c = result_v;
      if (in->imm >= 4 &&
          (tr_fam_contains(fam, famn, in->d) ||
           (div_two && tr_fam_contains(fam2, fam2n, in->d))))
        in->d = result_v;
    }
    out = &f->data[oi];
    out->symbol = sym;
    out->imm = div_two ? 5 : 6;
    out->a = old_v;
    out->b = owned_v;
    out->c = init_v;
    out->d = temp_v;
    out->e = r_v;
    out->f = div_two ? -1 : div_v;
    nyr_call_arg_class_set(out->arg_scalar_classes, 0, c0);
    nyr_call_arg_class_set(out->arg_scalar_classes, 1, c1);
    nyr_call_arg_class_set(out->arg_scalar_classes, 2, c2);
    nyr_call_arg_class_set(out->arg_scalar_classes, 3, c3);
    nyr_call_arg_class_set(out->arg_scalar_classes, 4, c4);
    if (!div_two)
      nyr_call_arg_class_set(out->arg_scalar_classes, 5, c5);
    memset(out->arg_contracts, 0, sizeof(out->arg_contracts));
    out->effects = nyr_inst_effects(out);
    fused++;
  }
  return fused;
}

static bool tr_inst_uses(const nyr_inst_t *in, int v) {
  if (in->a == v || in->b == v || in->c == v || in->d == v || in->e == v ||
      in->f == v)
    return true;
  for (size_t k = 0; k < in->phi_incoming_len; ++k)
    if (in->phi_incoming[k].value == v)
      return true;
  for (size_t k = 0; in->extra_args && k < in->extra_args_len; ++k)
    if (in->extra_args[k] == v)
      return true;
  return false;
}

/*
 * p plus every value that copies or forwards it, transitively.
 */
static size_t tr_alias_set(const nyr_func_t *f, int p, int *set, size_t cap) {
  size_t n = 0;
  set[n++] = p;
  bool grew = true;
  while (grew) {
    grew = false;
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->dst < 0 || !tr_is_alias_forwarder(in))
        continue;
      bool src_in = false, dst_in = false;
      for (size_t k = 0; k < n; ++k) {
        src_in |= set[k] == in->a;
        dst_in |= set[k] == in->dst;
      }
      if (src_in && !dst_in) {
        if (n == cap)
          return 0;
        set[n++] = in->dst;
        grew = true;
      }
    }
  }
  return n;
}

/*
 * Fuse a BigInt add/sub/div or BigFloat add/sub/mul/div with the recycle of
 * the value it replaces:
 *
 *   n = call rt_bigint_add(a, b) ; ... ; call rt_free_temp_guardN(p, n, a, b)
 *   ->  n = call rt_bigint_add_into(p, a, b)
 *
 * and the loop form rt_free_temp_loop(p, init, n, owned) into the
 * _into_loop entry. The free proves p dead from the free on. Moving that
 * point up to the producer is sound when nothing in between can observe p
 * or a copy of it: same block, no use, no memory read and no call other than
 * the recycle of another temporary. The _into entries keep the guard or loop
 * semantics (p equal to an operand is neither reused nor freed) and write
 * the result into p's storage when it fits, saving the allocation and the
 * free. NYTRIX_NO_TEMP_INTO=1 disables it.
 *
 * Fold div(mul(a, b), d) into rt_bigint_mul_div(a, b, d): the product is
 * computed into stack scratch instead of becoming a heap temporary. The
 * multiply's result and the copy feeding the divide must be adjacent and
 * single-use, so no other effect can observe the product.
 */
static size_t tr_fuse_mul_div(nyr_func_t *f, int *defs) {
  size_t fused = 0;
  for (size_t j = 0; j < f->len; ++j) {
    nyr_inst_t *dv = &f->data[j];
    if (dv->op != NYIR_CALL || !dv->symbol ||
        strcmp(dv->symbol, "rt_bigint_div") != 0)
      continue;
    if ((dv->flags & NYIR_INST_F_INDIRECT) || dv->imm != 2 ||
        dv->a < 0 || dv->b < 0 || dv->extra_args || dv->arg_sizes)
      continue;
    int root = nyr_strip_copy_chain(f, defs, dv->a, 0);
    if (root < 0 || root == dv->a || root >= f->next_value ||
        defs[root] < 0 || (size_t)defs[root] >= j)
      continue;
    nyr_inst_t *mul = &f->data[defs[root]];
    if (mul->op != NYIR_CALL || !mul->symbol || !mul->symbol[0] ||
        (mul->flags & NYIR_INST_F_INDIRECT) || mul->imm != 2 ||
        mul->a < 0 || mul->b < 0 || mul->extra_args || mul->arg_sizes ||
        mul->dst != root || strcmp(mul->symbol, "rt_bigint_mul") != 0)
      continue;
    if (root == dv->b || mul->a == dv->b || mul->b == dv->b)
      continue;
    int head = dv->a;
    int copy_idx = defs[head];
    if (copy_idx < 0 || (size_t)copy_idx >= j)
      continue;
    nyr_inst_t *cp = &f->data[copy_idx];
    if (cp->dst != head || cp->a != root || cp->op == NYIR_CALL ||
        (cp->flags & NYIR_INST_F_INDIRECT))
      continue;
    size_t uses_head = 0, uses_root = 0;
    size_t free_idx = (size_t)-1;
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      bool is_guard = in->op == NYIR_CALL && in->symbol &&
                      !(in->flags & NYIR_INST_F_INDIRECT) && in->imm >= 2 &&
                      in->imm <= 4 &&
                      strncmp(in->symbol, "rt_free_temp_guard", 18) == 0;
      /*
       * A guard only compares its arguments by identity. Other value guards
       * referring to the removed product or its copy are replaced by the
       * divide result below; they are not semantic uses.
       */
      if (is_guard && in->a != head && in->a != root &&
          tr_inst_uses(in, head)) {
        /*
         * counted by the root scan below as well
         */
      } else if (tr_inst_uses(in, head)) {
        ++uses_head;
      }
      if (!tr_inst_uses(in, root))
        continue;
      if (is_guard && in->a != root && in->a != head)
        continue; /* guard arg on the root; patched after the fold */
      /*
       * The free of the product is not a semantic use: the fold removes it.
       * It must be the victim (first argument) and not a guard.
       */
      if (free_idx == (size_t)-1 && i > j && in->op == NYIR_CALL &&
          in->symbol && in->imm >= 2 &&
          strncmp(in->symbol, "rt_free_temp", 12) == 0 && in->a == root &&
          in->b != root && in->c != root && in->d != root && in->e != root &&
          in->f != root) {
        free_idx = i;
        continue;
      }
      ++uses_root;
    }
    if (uses_head != 1 || uses_root != 1)
      continue;
    bool clean = true;
    for (size_t i = (size_t)defs[root] + 1; i < j && clean; ++i) {
      if (i == (size_t)copy_idx)
        continue;
      const nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_LABEL || in->op == NYIR_PHI ||
          in->op == NYIR_CALL || tr_is_terminator(in->op) ||
          (nyr_inst_effects(in) &
           (NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY)))
        clean = false;
    }
    if (!clean)
      continue;
    int ra = mul->a, rb = mul->b, rd = dv->b;
    int result_v = dv->dst;
    nyr_scalar_class_t ac = nyr_call_arg_class_get(mul, 0);
    nyr_scalar_class_t bc = nyr_call_arg_class_get(mul, 1);
    nyr_scalar_class_t dc = nyr_call_arg_class_get(dv, 1);
    const char *sym = nyr_func_own_symbol_copy(f, "rt_bigint_mul_div");
    if (!sym)
      continue;
    dv->symbol = sym;
    dv->imm = 3;
    dv->a = ra;
    dv->b = rb;
    dv->c = rd;
    nyr_call_arg_class_set(dv->arg_scalar_classes, 0, ac);
    nyr_call_arg_class_set(dv->arg_scalar_classes, 1, bc);
    nyr_call_arg_class_set(dv->arg_scalar_classes, 2, dc);
    memset(dv->arg_contracts, 0, sizeof(dv->arg_contracts));
    dv->effects = nyr_inst_effects(dv);
    *cp = tr_make_base(NYIR_NOP, -1);
    *mul = tr_make_base(NYIR_NOP, -1);
    if (free_idx != (size_t)-1)
      f->data[free_idx] = tr_make_base(NYIR_NOP, -1);
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *in = &f->data[i];
      if (in->op != NYIR_CALL || !in->symbol || in->imm < 2 ||
          in->imm > 4 ||
          strncmp(in->symbol, "rt_free_temp_guard", 18) != 0)
        continue;
      if (in->b == root || in->b == head)
        in->b = result_v;
      if (in->imm >= 3 && (in->c == root || in->c == head))
        in->c = result_v;
      if (in->imm >= 4 && (in->d == root || in->d == head))
        in->d = result_v;
    }
    fused++;
  }
  return fused;
}

/*
 * Loop-carried `x = rt_bigint_mul_div(a, b, d)` (the fused div(mul(a, b), d))
 * reuses x's dead previous buffer through rt_bigint_mul_div_into_loop, like
 * the binary ops below; without it every iteration allocated the quotient and
 * freed the old one. NYTRIX_NO_BIGINT_MUL_DIV_INTO=1 keeps the plain call.
 */
static bool tr_mul_div_into_disabled(void) {
  static int cached = -1;
  if (cached < 0) {
    const char *v = getenv("NYTRIX_NO_BIGINT_MUL_DIV_INTO");
    cached = (v && v[0] && strcmp(v, "0") != 0) ? 1 : 0;
  }
  return cached != 0;
}

static size_t tr_fuse_into(nyr_func_t *f) {
  if (tr_into_disabled())
    return 0;
  bool ext = !tr_into_ext_disabled();
  int *defs = nyr_build_defs(f);
  if (!defs)
    return 0;
  size_t fused = tr_fuse_mul_div(f, defs);
  for (size_t j = 0; j < f->len; ++j) {
    nyr_inst_t *fr = &f->data[j];
    if (fr->op != NYIR_CALL || !fr->symbol ||
        (fr->flags & NYIR_INST_F_INDIRECT))
      continue;
    bool loop = strcmp(fr->symbol, "rt_free_temp_loop") == 0 && fr->imm == 4;
    if (!loop && (strncmp(fr->symbol, "rt_free_temp_guard", 18) != 0 ||
                  fr->imm < 2 || fr->imm > 4))
      continue;
    int p = fr->a, n = loop ? fr->c : fr->b;
    if (p < 0 || n < 0 || n >= f->next_value || defs[n] < 0)
      continue;
    int root = loop ? nyr_strip_copy_chain(f, defs, n, 0) : n;
    if (root < 0 || root >= f->next_value || defs[root] < 0 ||
        (size_t)defs[root] >= j)
      continue;
    size_t k = (size_t)defs[root];
    nyr_inst_t *pr = &f->data[k];
    if (pr->op != NYIR_CALL || !pr->symbol || pr->extra_args || pr->arg_sizes ||
        (pr->flags & NYIR_INST_F_INDIRECT))
      continue;
    bool unary = pr->imm == 1;
    bool binary = pr->imm == 2;
    bool ternary = pr->imm == 3 && !tr_mul_div_into_disabled() &&
                   strcmp(pr->symbol, "rt_bigint_mul_div") == 0;
    if ((!binary && !ternary && !(ext && unary)) || pr->a < 0 ||
        ((binary || ternary) && pr->b < 0) || (ternary && pr->c < 0))
      continue;
    bool self_alias = pr->a == p || ((binary || ternary) && pr->b == p) ||
                      (ternary && pr->c == p);
    if (self_alias && !(loop && ext))
      continue;
    const char *into = NULL;
    if (ternary) {
      into = loop ? "rt_bigint_mul_div_into_loop" : "rt_bigint_mul_div_into";
    } else if (unary) {
      if (strcmp(pr->symbol, "rt_bigfloat_sqrt") == 0)
        into = loop ? "rt_bigfloat_sqrt_into_loop" : "rt_bigfloat_sqrt_into";
    } else if (strcmp(pr->symbol, "rt_bigint_add") == 0)
      into = loop ? "rt_bigint_add_into_loop" : "rt_bigint_add_into";
    else if (strcmp(pr->symbol, "rt_bigint_sub") == 0)
      into = loop ? "rt_bigint_sub_into_loop" : "rt_bigint_sub_into";
    else if (ext && strcmp(pr->symbol, "rt_bigint_mul") == 0)
      into = loop ? "rt_bigint_mul_into_loop" : "rt_bigint_mul_into";
    else if (strcmp(pr->symbol, "rt_bigint_div") == 0)
      into = loop ? "rt_bigint_div_into_loop" : "rt_bigint_div_into";
    else if (strcmp(pr->symbol, "rt_bigfloat_add") == 0)
      into = loop ? "rt_bigfloat_add_into_loop" : "rt_bigfloat_add_into";
    else if (strcmp(pr->symbol, "rt_bigfloat_sub") == 0)
      into = loop ? "rt_bigfloat_sub_into_loop" : "rt_bigfloat_sub_into";
    else if (strcmp(pr->symbol, "rt_bigfloat_mul") == 0)
      into = loop ? "rt_bigfloat_mul_into_loop" : "rt_bigfloat_mul_into";
    else if (strcmp(pr->symbol, "rt_bigfloat_div") == 0)
      into = loop ? "rt_bigfloat_div_into_loop" : "rt_bigfloat_div_into";
    else if (ext && strcmp(pr->symbol, "rt_bigfloat_pow_int") == 0)
      into =
          loop ? "rt_bigfloat_pow_int_into_loop" : "rt_bigfloat_pow_int_into";
    else if (ext && strcmp(pr->symbol, "rt_bigfloat_pow_int_raw") == 0)
      into = loop ? "rt_bigfloat_pow_int_raw_into_loop"
                  : "rt_bigfloat_pow_int_raw_into";
    if (!into)
      continue;
    if (!loop) {
      int g[3] = {fr->b, fr->imm >= 3 ? fr->c : fr->b,
                  fr->imm >= 4 ? fr->d : fr->b};
      if (ternary) {
        /*
         * The guard may mention the result and any subset of the operands;
         * the runtime _into entry rechecks old against all inputs before it
         * reuses or recycles old.
         */
        bool same = true, saw_n = false;
        for (int y = 0; y < 3 && same; ++y) {
          saw_n |= g[y] == n;
          same = g[y] == n || g[y] == pr->a || g[y] == pr->b ||
                 g[y] == pr->c;
        }
        if (!same || !saw_n)
          continue;
      } else {
        /*
         * The guards must be exactly {n, a[, b]}.
         */
        int want[3] = {n, pr->a, binary ? pr->b : pr->a};
        bool same = true;
        for (int x = 0; x < 3 && same; ++x) {
          bool hit = false;
          for (int y = 0; y < 3; ++y)
            hit |= g[y] == want[x];
          same = hit;
        }
        for (int y = 0; y < 3 && same; ++y)
          same = g[y] == n || g[y] == pr->a || (binary && g[y] == pr->b);
        if (!same)
          continue;
      }
    } else if (fr->b < 0 || fr->d < 0) {
      continue;
    }
    int alias[16];
    size_t alias_n = tr_alias_set(f, p, alias, 16);
    if (!alias_n)
      continue;
    bool clean = true;
    for (size_t i = k + 1; i < j && clean; ++i) {
      const nyr_inst_t *in = &f->data[i];
      /*
       * Recycling another temporary cannot observe p: its guard arguments
       * are compared by identity only, so p may appear among them.
       */
      bool other_free = in->op == NYIR_CALL && in->symbol &&
                        !(in->flags & NYIR_INST_F_INDIRECT) &&
                        strncmp(in->symbol, "rt_free_temp", 12) == 0;
      for (size_t x = 0; x < alias_n && clean; ++x) {
        if (in->dst == alias[x] || (other_free && in->a == alias[x]))
          clean = false;
        else if (!other_free && tr_inst_uses(in, alias[x]))
          clean = false;
      }
      if (!other_free && (in->op == NYIR_LABEL || in->op == NYIR_PHI ||
                          in->op == NYIR_CALL || tr_is_terminator(in->op) ||
                          (nyr_inst_effects(in) & NYIR_EFFECT_READ_MEMORY)))
        clean = false;
    }
    if (!clean)
      continue;
    bool dst_used = false;
    if (fr->dst >= 0)
      for (size_t i = 0; i < f->len && !dst_used; ++i)
        dst_used = i != j && tr_inst_uses(&f->data[i], fr->dst);
    if (dst_used)
      continue;
    const char *sym = nyr_func_own_symbol_copy(f, into);
    if (!sym)
      continue;
    int a = pr->a, b = (binary || ternary) ? pr->b : -1;
    int dv = ternary ? pr->c : -1;
    nyr_scalar_class_t pc = nyr_call_arg_class_get(fr, 0);
    nyr_scalar_class_t ac = nyr_call_arg_class_get(pr, 0);
    nyr_scalar_class_t bc = (binary || ternary) ? nyr_call_arg_class_get(pr, 1)
                                                : NYIR_SCALAR_UNKNOWN;
    nyr_scalar_class_t dc =
        ternary ? nyr_call_arg_class_get(pr, 2) : NYIR_SCALAR_UNKNOWN;
    if (loop && ternary) {
      nyr_scalar_class_t oc = nyr_call_arg_class_get(fr, 3);
      nyr_scalar_class_t ic = nyr_call_arg_class_get(fr, 1);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 0, pc);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 1, oc);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 2, ic);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 3, ac);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 4, bc);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 5, dc);
      pr->imm = 6;
      pr->a = p;
      pr->b = fr->d;
      pr->c = fr->b;
      pr->d = a;
      pr->e = b;
      pr->f = dv;
    } else if (loop) {
      nyr_scalar_class_t oc = nyr_call_arg_class_get(fr, 3);
      nyr_scalar_class_t ic = nyr_call_arg_class_get(fr, 1);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 0, pc);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 1, oc);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 2, ic);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 3, ac);
      if (binary)
        nyr_call_arg_class_set(pr->arg_scalar_classes, 4, bc);
      pr->imm = binary ? 5 : 4;
      pr->a = p;
      pr->b = fr->d;
      pr->c = fr->b;
      pr->d = a;
      pr->e = b;
    } else if (ternary) {
      nyr_call_arg_class_set(pr->arg_scalar_classes, 0, pc);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 1, ac);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 2, bc);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 3, dc);
      pr->imm = 4;
      pr->a = p;
      pr->b = a;
      pr->c = b;
      pr->d = dv;
    } else {
      nyr_call_arg_class_set(pr->arg_scalar_classes, 0, pc);
      nyr_call_arg_class_set(pr->arg_scalar_classes, 1, ac);
      if (binary)
        nyr_call_arg_class_set(pr->arg_scalar_classes, 2, bc);
      pr->imm = binary ? 3 : 2;
      pr->a = p;
      pr->b = a;
      pr->c = b;
    }
    pr->symbol = sym;
    memset(pr->arg_contracts, 0, sizeof(pr->arg_contracts));
    pr->effects = nyr_inst_effects(pr);
    *fr = tr_make_base(NYIR_NOP, -1);
    fused++;
  }
  fused += tr_fuse_newton(f, defs);
  free(defs);
  return fused;
}

bool nyr_temp_recycle(nyr_func_t *f) {
  if (!f || f->len == 0 || tr_disabled())
    return false;
  bool has_candidate = false;
  for (size_t i = 0; i < f->len; ++i) {
    if (tr_is_fresh_producer(&f->data[i])) {
      has_candidate = true;
      break;
    }
  }
  if (!has_candidate)
    return false;

  nyr_func_t work = {0};
  if (!nyr_ir_func_clone(f, &work))
    return false;
  nyr_cfg_t cfg = {0};
  int *defs = NULL;
  nyr_use_def_t ud = {0};
  tr_edit_vec_t edits = {0};
  bool applied = false;

  if (!nyr_cfg_build(&work, &cfg) || !(defs = nyr_build_defs(&work)) ||
      !nyr_build_use_def(&work, &ud))
    goto fail;

  if (!tr_collect_cases(&work, &cfg, defs, &ud, &edits)) {
    tr_edits_free(&edits, true);
    goto fail;
  }
  size_t fused = 0;
  if (edits.len == 0) {
    /*
     * No free site to recycle, but div(mul(a, b), d) may still fold.
     */
    fused = tr_fuse_into(&work);
    tr_edits_free(&edits, false);
    nyr_use_def_free(&ud);
    free(defs);
    defs = NULL;
    nyr_cfg_free(&cfg);
    if (!fused)
      goto fail;
  } else {
    nyr_use_def_free(&ud);
    free(defs);
    defs = NULL;
    nyr_cfg_free(&cfg);

    if (!tr_apply_edits(&work, &edits)) {
      tr_edits_free(&edits, true);
      goto fail;
    }
    tr_edits_free(&edits, false);
    fused = tr_fuse_into(&work);
  }
  if (fused && tr_trace_enabled())
    fprintf(stderr, "[temp-recycle] into=%zu\n", fused);

  char verr[256] = {0};
  if (!nyr_ir_verify(&work, verr, sizeof(verr))) {
    if (tr_trace_enabled())
      fprintf(stderr, "[temp-recycle] verify failed: %s\n", verr);
    goto fail;
  }
  nyr_func_replace(f, &work);
  applied = true;
  return true;

fail:
  nyr_use_def_free(&ud);
  free(defs);
  nyr_cfg_free(&cfg);
  if (!applied)
    nyr_ir_func_free(&work);
  return false;
}
