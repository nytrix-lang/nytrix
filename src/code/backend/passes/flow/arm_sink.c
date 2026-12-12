/*
 * Sink isomorphic arm computations below their select or join.
 *
 * A switch-shaped chain computes the same expression in every arm with one
 * leaf changed, for example a packed nibble table per state:
 *
 *   s == 0:  r = (0x5321 >> (ev << 2)) & 15
 *   s == 1:  r = (0x5021 >> (ev << 2)) & 15        ...
 *
 * Two rewrites move that shared shape to the merge point, leaving only the
 * differing leaves behind:
 *
 *   select(c, T(a), T(b))         ->  T(select(c, a, b))
 *   J: phi(P1: T(a1), P2: T(a2))  ->  J: phi(P1: a1, P2: a2); T(phi)
 *
 * Applied innermost join first, every arm of such a chain becomes empty, and
 * if-conversion then turns the remaining phis of constants into a branch-free
 * select chain. Nothing is speculated: both select operands were already
 * computed, and every path into J computed its own copy of T. Tree nodes must
 * be pure, single-use and (for a phi) defined in their own predecessor;
 * leaves shared by all arms must dominate the merge point. Loop headers are
 * skipped. NYTRIX_NO_ARM_SINK=1 disables the pass.
 */
#include "code/backend/passes/util.h"
#include <stdlib.h>
#include <string.h>

enum { AS_MAX_K = 8, AS_MAX_NODES = 16, AS_MAX_DIFF = 2, AS_MAX_DEPTH = 5 };

typedef struct {
  nyr_func_t *f;
  int *defs;
  uint32_t *uses;
  nyr_cfg_t cfg;
} as_ctx_t;

typedef struct {
  /*
   * kind: 0 same value, 1 node, 2 differing leaf
   */
  int kind;
  int vals[AS_MAX_K];
  int child[2]; /* node children (indices into the plan) */
  int out;      /* value produced at the merge point */
} as_item_t;

typedef struct {
  as_item_t items[AS_MAX_NODES * 2 + 4];
  int count, nodes, diffs, recomputes;
  int k;
  bool phi;          /* phi context (owned = defined in its predecessor) */
  size_t blocks[AS_MAX_K];
  size_t merge_block;
} as_plan_t;

static bool as_pure_op(nyr_op_t op) {
  switch (op) {
  case NYIR_ADD_I64: case NYIR_SUB_I64: case NYIR_MUL_I64: case NYIR_AND_I64:
  case NYIR_OR_I64:  case NYIR_XOR_I64: case NYIR_SHL_I64: case NYIR_SAR_I64:
  case NYIR_CMP_I64:
    return true;
  default:
    return false;
  }
}

static const nyr_inst_t *as_def(const as_ctx_t *c, int v) {
  if (v < 0 || v >= c->f->next_value || c->defs[v] < 0)
    return NULL;
  return &c->f->data[(size_t)c->defs[v]];
}

static bool as_same_shape(const nyr_inst_t *a, const nyr_inst_t *b) {
  return a->op == b->op && a->imm == b->imm && a->flags == b->flags &&
         a->cmp == b->cmp && a->scalar_class == b->scalar_class &&
         !a->symbol && !b->symbol && a->c < 0 && b->c < 0 &&
         !a->extra_args_len && !b->extra_args_len && !a->phi_incoming_len &&
         !b->phi_incoming_len;
}

static bool as_dominates_merge(const as_ctx_t *c, const as_plan_t *p, int v) {
  const nyr_inst_t *d = as_def(c, v);
  if (!d)
    return false;
  size_t blk = c->cfg.inst_block[(size_t)c->defs[v]];
  if (!p->phi)
    return true; /* select operands already dominate the select */
  return blk != p->merge_block && nyr_cfg_dominates(&c->cfg, blk, p->merge_block);
}

/*
 * A constant, or a select/phi choosing among constant-like values: the
 * table entries of a switch. Restricting differing leaves to these keeps the
 * pass on switch-shaped chains; sinking general expressions lengthens
 * dependency chains (expression-tree ran 3x slower) for no flattening.
 */
static bool as_constant_like(const as_ctx_t *c, int v, int depth) {
  const nyr_inst_t *d = as_def(c, v);
  if (!d || depth > 6)
    return false;
  if (d->op == NYIR_CONST_I64)
    return true;
  if (d->op == NYIR_SELECT_I64)
    return as_constant_like(c, d->b, depth + 1) &&
           as_constant_like(c, d->c, depth + 1);
  if (d->op == NYIR_PHI && d->phi_incoming_len >= 2) {
    for (size_t i = 0; i < d->phi_incoming_len; ++i)
      if (d->phi_incoming[i].value == d->dst ||
          !as_constant_like(c, d->phi_incoming[i].value, depth + 1))
        return false;
    return true;
  }
  return false;
}

static int as_classify(const as_ctx_t *c, as_plan_t *p, const int *vals,
                       int depth) {
  if (p->count >= (int)(sizeof(p->items) / sizeof(p->items[0])))
    return -1;
  bool same = true;
  for (int i = 1; i < p->k; ++i)
    same &= vals[i] == vals[0];
  if (same && as_dominates_merge(c, p, vals[0])) {
    as_item_t *it = &p->items[p->count];
    memset(it, 0, sizeof(*it));
    it->kind = 0;
    it->vals[0] = vals[0];
    it->out = vals[0];
    return p->count++;
  }
  /*
   * A recompute: every arm holds its own copy of one pure op over the same
   * operands, all of which dominate the merge point (`ev << 2` repeated per
   * arm). The copies may have other uses; it is simply evaluated again.
   */
  {
    const nyr_inst_t *r0 = as_def(c, vals[0]);
    bool rec = depth < AS_MAX_DEPTH && r0 && as_pure_op(r0->op) &&
               !nyr_effective_effects(r0) &&
               (r0->a < 0 || as_dominates_merge(c, p, r0->a)) &&
               (r0->b < 0 || as_dominates_merge(c, p, r0->b));
    for (int i = 1; rec && i < p->k; ++i) {
      const nyr_inst_t *ri = as_def(c, vals[i]);
      rec = ri && ri->dst == vals[i] && as_same_shape(r0, ri) &&
            ri->a == r0->a && ri->b == r0->b;
    }
    bool owned = true;
    for (int i = 0; rec && i < p->k; ++i)
      owned &= c->uses[vals[i]] == 1 &&
               (!p->phi || c->cfg.inst_block[(size_t)c->defs[vals[i]]] ==
                               p->blocks[i]);
    if (rec && !owned && p->count + 3 <= (int)(sizeof(p->items) / sizeof(p->items[0]))) {
      int idx = p->count++;
      as_item_t *it = &p->items[idx];
      memset(it, 0, sizeof(*it));
      it->kind = 1;
      memcpy(it->vals, vals, sizeof(int) * (size_t)p->k);
      p->recomputes++;
      for (int sd = 0; sd < 2; ++sd) {
        int v = sd ? r0->b : r0->a;
        if (v < 0) {
          p->items[idx].child[sd] = -2;
          continue;
        }
        as_item_t *leaf = &p->items[p->count];
        memset(leaf, 0, sizeof(*leaf));
        leaf->kind = 0;
        leaf->vals[0] = v;
        leaf->out = v;
        p->items[idx].child[sd] = p->count++;
      }
      return idx;
    }
  }
  /*
   * A node: every arm defines the same pure op, used only by its parent.
   */
  bool node = depth < AS_MAX_DEPTH && p->nodes < AS_MAX_NODES;
  const nyr_inst_t *d0 = node ? as_def(c, vals[0]) : NULL;
  node = node && d0 && as_pure_op(d0->op) && !nyr_effective_effects(d0);
  for (int i = 0; node && i < p->k; ++i) {
    const nyr_inst_t *di = as_def(c, vals[i]);
    node = di && di->dst == vals[i] && as_same_shape(d0, di) &&
           !nyr_effective_effects(di) && c->uses[vals[i]] == 1 &&
           (!p->phi || c->cfg.inst_block[(size_t)c->defs[vals[i]]] ==
                           p->blocks[i]);
  }
  if (node) {
    int idx = p->count++;
    as_item_t *it = &p->items[idx];
    memset(it, 0, sizeof(*it));
    it->kind = 1;
    memcpy(it->vals, vals, sizeof(int) * (size_t)p->k);
    p->nodes++;
    int ca[AS_MAX_K], cb[AS_MAX_K];
    for (int i = 0; i < p->k; ++i) {
      const nyr_inst_t *di = as_def(c, vals[i]);
      ca[i] = di->a;
      cb[i] = di->b;
    }
    int l = ca[0] >= 0 ? as_classify(c, p, ca, depth + 1) : -2;
    if (l == -1)
      return -1;
    int r = cb[0] >= 0 ? as_classify(c, p, cb, depth + 1) : -2;
    if (r == -1)
      return -1;
    for (int i = 0; i < p->k; ++i)
      if ((ca[i] < 0) != (ca[0] < 0) || (cb[i] < 0) != (cb[0] < 0))
        return -1;
    p->items[idx].child[0] = l;
    p->items[idx].child[1] = r;
    return idx;
  }
  if (++p->diffs > AS_MAX_DIFF)
    return -1;
  for (int i = 0; i < p->k; ++i)
    if (!as_def(c, vals[i]) || !as_constant_like(c, vals[i], 0))
      return -1;
  as_item_t *it = &p->items[p->count];
  memset(it, 0, sizeof(*it));
  it->kind = 2;
  memcpy(it->vals, vals, sizeof(int) * (size_t)p->k);
  return p->count++;
}

static bool as_build(as_ctx_t *c) {
  free(c->defs);
  free(c->uses);
  nyr_cfg_free(&c->cfg);
  memset(&c->cfg, 0, sizeof(c->cfg));
  nyr_func_t *f = c->f;
  size_t nv = (size_t)f->next_value;
  c->defs = nyr_build_defs(f);
  c->uses = calloc(nv ? nv : 1, sizeof(*c->uses));
  if (!c->defs || !c->uses || !nyr_cfg_build(f, &c->cfg))
    return false;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (int o = 0; o < 6; ++o)
      if (ops[o] >= 0 && (size_t)ops[o] < nv)
        c->uses[ops[o]]++;
    for (size_t k = 0; k < in->extra_args_len; ++k)
      if (in->extra_args[k] >= 0 && (size_t)in->extra_args[k] < nv)
        c->uses[in->extra_args[k]] += 2;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].value >= 0 &&
          (size_t)in->phi_incoming[k].value < nv)
        c->uses[in->phi_incoming[k].value]++;
  }
  /*
   * Multiply-defined values are never tree nodes or leaves.
   */
  for (size_t i = 0; i < f->len; ++i) {
    int v = f->data[i].dst;
    if (v >= 0 && (size_t)v < nv && c->defs[v] != (int)i)
      c->defs[v] = -1;
  }
  return true;
}

static nyr_inst_t as_inst(nyr_op_t op, int dst, int a, int b, int c) {
  nyr_inst_t in = {0};
  in.op = op;
  in.dst = dst;
  in.a = a;
  in.b = b;
  in.c = c;
  in.d = in.e = in.f = -1;
  in.scalar_class = NYIR_SCALAR_I64_RAW;
  return in;
}

/*
 * Emit plan nodes (post-order) into `out`, root last; return count or -1.
 */
static int as_emit_nodes(const as_ctx_t *c, as_plan_t *p, int idx, int root_dst,
                         nyr_inst_t *out, int n) {
  as_item_t *it = &p->items[idx];
  if (it->kind != 1)
    return n;
  for (int s = 0; s < 2; ++s)
    if (it->child[s] >= 0 &&
        (n = as_emit_nodes(c, p, it->child[s], -1, out, n)) < 0)
      return -1;
  const nyr_inst_t *proto = as_def(c, it->vals[0]);
  nyr_inst_t in = as_inst(proto->op, root_dst >= 0 ? root_dst
                                                    : c->f->next_value++,
                          it->child[0] >= 0 ? p->items[it->child[0]].out : -1,
                          it->child[1] >= 0 ? p->items[it->child[1]].out : -1,
                          -1);
  in.imm = proto->imm;
  in.flags = proto->flags;
  in.cmp = proto->cmp;
  in.scalar_class = proto->scalar_class;
  in.debug = proto->debug;
  in.effects = nyr_inst_effects(&in);
  it->out = in.dst;
  out[n++] = in;
  return n;
}

static bool as_insert(nyr_func_t *f, size_t at, const nyr_inst_t *ins,
                      size_t n) {
  if (!n)
    return true;
  if (!nir_ensure_inst_space(f, n))
    return false;
  memmove(&f->data[at + n], &f->data[at], (f->len - at) * sizeof(*f->data));
  memcpy(&f->data[at], ins, n * sizeof(*ins));
  f->len += n;
  return true;
}

static int as_leaf_class(const as_ctx_t *c, const int *vals, int k) {
  int cls = -1;
  for (int i = 0; i < k; ++i) {
    const nyr_inst_t *d = as_def(c, vals[i]);
    if (!d)
      return -1;
    if (d->op == NYIR_CONST_I64)
      continue;
    if (cls >= 0 && cls != (int)d->scalar_class)
      return -1;
    cls = (int)d->scalar_class;
  }
  return cls < 0 ? (int)NYIR_SCALAR_I64_RAW : cls;
}

/*
 * select(c, T(a), T(b)) -> T(select(c, a, b)).
 */
static int as_try_select(as_ctx_t *c, size_t si) {
  nyr_func_t *f = c->f;
  const nyr_inst_t *s = &f->data[si];
  if (s->op != NYIR_SELECT_I64 || s->dst < 0 || s->b < 0 || s->c < 0 ||
      s->b == s->c || s->scalar_class == NYIR_SCALAR_I64_TAGGED)
    return 0;
  as_plan_t p;
  memset(&p, 0, sizeof(p));
  p.k = 2;
  int vals[2] = {s->b, s->c};
  int root = as_classify(c, &p, vals, 0);
  if (root < 0 || p.items[root].kind != 1 || p.nodes < 1 ||
      p.nodes < p.diffs + p.recomputes)
    return 0;
  int cond = s->a, dst = s->dst;
  nyr_debug_loc_t debug = s->debug;
  nyr_inst_t buf[AS_MAX_NODES * 2 + 4];
  int n = 0;
  for (int i = 0; i < p.count; ++i) {
    as_item_t *it = &p.items[i];
    if (it->kind != 2)
      continue;
    int cls = as_leaf_class(c, it->vals, 2);
    if (cls < 0)
      return 0;
    nyr_inst_t sel = as_inst(NYIR_SELECT_I64, f->next_value++, cond,
                             it->vals[0], it->vals[1]);
    sel.scalar_class = (nyr_scalar_class_t)cls;
    sel.debug = debug;
    sel.effects = nyr_inst_effects(&sel);
    it->out = sel.dst;
    buf[n++] = sel;
  }
  n = as_emit_nodes(c, &p, root, dst, buf, n);
  if (n <= 0)
    return -1;
  /*
   * The root replaces the select in place; the rest goes before it.
   */
  nyr_inst_t root_inst = buf[n - 1];
  nyr_inst_payload_free(&f->data[si]);
  f->data[si] = root_inst;
  return as_insert(f, si, buf, (size_t)(n - 1)) ? 1 : -1;
}

static size_t as_block_of_label(const nyr_cfg_t *cfg, int64_t label) {
  for (size_t b = 0; b < cfg->block_count; ++b)
    if (cfg->block_label[b] == label)
      return b;
  return SIZE_MAX;
}

/*
 * J: phi(P_i: T(a_i)) -> J: phi(P_i: a_i); T(phi).
 */
static int as_try_phi(as_ctx_t *c, size_t pi) {
  nyr_func_t *f = c->f;
  const nyr_inst_t *phi = &f->data[pi];
  if (phi->op != NYIR_PHI || phi->dst < 0 || phi->phi_incoming_len < 2 ||
      phi->phi_incoming_len > AS_MAX_K ||
      phi->scalar_class == NYIR_SCALAR_I64_TAGGED)
    return 0;
  size_t j = c->cfg.inst_block[pi];
  size_t preds = c->cfg.pred_offsets[j + 1] - c->cfg.pred_offsets[j];
  if (preds != phi->phi_incoming_len)
    return 0;
  as_plan_t p;
  memset(&p, 0, sizeof(p));
  p.k = (int)phi->phi_incoming_len;
  p.phi = true;
  p.merge_block = j;
  int vals[AS_MAX_K];
  for (int i = 0; i < p.k; ++i) {
    size_t b = as_block_of_label(&c->cfg, phi->phi_incoming[i].predecessor_label);
    if (b == SIZE_MAX || b == j || nyr_cfg_dominates(&c->cfg, j, b))
      return 0; /* unknown edge or a loop backedge */
    for (int q = 0; q < i; ++q)
      if (p.blocks[q] == b)
        return 0;
    p.blocks[i] = b;
    vals[i] = phi->phi_incoming[i].value;
  }
  int root = as_classify(c, &p, vals, 0);
  if (root < 0 || p.items[root].kind != 1 || p.nodes < 1 ||
      p.nodes < p.diffs + p.recomputes)
    return 0;
  int dst = phi->dst;
  /*
   * Leaf phis, emitted where the old phi was.
   */
  nyr_inst_t phis[AS_MAX_DIFF];
  int np = 0;
  for (int i = 0; i < p.count; ++i) {
    as_item_t *it = &p.items[i];
    if (it->kind != 2)
      continue;
    int cls = as_leaf_class(c, it->vals, p.k);
    if (cls < 0)
      return 0;
    nyr_inst_t in = as_inst(NYIR_PHI, f->next_value++, -1, -1, -1);
    in.scalar_class = (nyr_scalar_class_t)cls;
    in.debug = phi->debug;
    in.phi_incoming = calloc((size_t)p.k, sizeof(*in.phi_incoming));
    if (!in.phi_incoming) {
      for (int q = 0; q < np; ++q)
        free(phis[q].phi_incoming);
      return -1;
    }
    in.phi_incoming_len = (size_t)p.k;
    for (int e = 0; e < p.k; ++e) {
      in.phi_incoming[e].predecessor_label = phi->phi_incoming[e].predecessor_label;
      in.phi_incoming[e].value = it->vals[e];
    }
    in.effects = nyr_inst_effects(&in);
    it->out = in.dst;
    phis[np++] = in;
  }
  nyr_inst_t nodes[AS_MAX_NODES * 2 + 4];
  int nn = as_emit_nodes(c, &p, root, dst, nodes, 0);
  if (nn <= 0) {
    for (int q = 0; q < np; ++q)
      free(phis[q].phi_incoming);
    return -1;
  }
  /*
   * Replace the old phi; the tree goes after J's last phi.
   */
  nyr_inst_payload_free(&f->data[pi]);
  if (np) {
    f->data[pi] = phis[0];
  } else {
    f->data[pi] = as_inst(NYIR_NOP, -1, -1, -1, -1);
  }
  if (np > 1 && !as_insert(f, pi + 1, &phis[1], (size_t)(np - 1)))
    return -1;
  size_t at = pi + (size_t)(np > 1 ? np : 1);
  while (at < f->len && (f->data[at].op == NYIR_PHI || f->data[at].op == NYIR_NOP))
    ++at;
  return as_insert(f, at, nodes, (size_t)nn) ? 1 : -1;
}

bool nyr_arm_sink(nyr_func_t *f) {
  static _Atomic int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_ARM_SINK");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  if (disabled || !f || f->len < 8 || f->len > 8192 || f->next_value <= 0 ||
      f->is_constant_time)
    return true;
  bool any = false;
  for (size_t i = 0; i < f->len && !any; ++i)
    any = f->data[i].op == NYIR_SELECT_I64 ||
          (f->data[i].op == NYIR_PHI && f->data[i].phi_incoming_len >= 2);
  if (!any)
    return true;
  as_ctx_t c = {.f = f};
  bool ok = true;
  unsigned changes = 0;
  bool progress = true;
  while (ok && progress && changes < 64) {
    progress = false;
    if (!as_build(&c)) {
      ok = false;
      break;
    }
    for (size_t i = 0; i < f->len; ++i) {
      int r = f->data[i].op == NYIR_SELECT_I64 ? as_try_select(&c, i)
              : f->data[i].op == NYIR_PHI      ? as_try_phi(&c, i)
                                               : 0;
      if (r < 0) {
        ok = false;
        break;
      }
      if (r > 0) {
        ++changes;
        progress = true;
        break; /* indices moved: rebuild the maps */
      }
    }
  }
  free(c.defs);
  free(c.uses);
  nyr_cfg_free(&c.cfg);
  if (changes)
    nyr_refresh_metadata(f);
  return ok;
}
