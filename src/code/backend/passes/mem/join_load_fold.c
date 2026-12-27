/*
 * Join-load fold: a plain indexed load whose address index is a merge PHI is
 * rewritten into a PHI whose per-edge inputs are values that edge already
 * computed.
 *
 *   P0: i = x                 P1: i = x + c   (c is a 0/1 compare result)
 *       p = load(b + x*w)         q = load(b + x*w)
 *       br M                      r = load(b + (x+1)*w)
 *                                 br M
 *   M: j = phi(P0: i, P1: i)
 *      v = load(b + j*w)
 *
 * becomes
 *
 *   P1: ... s = select(c, r, q)
 *   M:  v = phi(P0: p, P1: s)
 *
 * An edge whose index has no matching read gets the original access cloned
 * into it.  Every folded predecessor must end in an unconditional branch to
 * the merge block, so a cloned access runs exactly where the merged one did
 * and no load is speculated onto a path that skipped it.
 *
 * References:
 *  Alpern, Wegman, Zadeck — "Detecting Equality of Variables in Programs"
 *   (POPL 1988) §3: value numbering across join points.
 *  Muchnick — Advanced Compiler Design and Implementation, Ch.12 §12.4:
 *   load forwarding and phi insertion at merge points.
 */
#include "base/debug.h"
#include "code/backend/passes/util.h"
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define JLF_MAX_EDGES 8
#define JLF_MAX_FOLDS 16
#define JLF_MAX_PLAN 6

static bool jlf_disabled(void) {
  static _Atomic int cached = -1;
  int v = atomic_load_explicit(&cached, memory_order_relaxed);
  if (v < 0) {
    const char *env = getenv("NYTRIX_NO_JOIN_LOAD_FOLD");
    v = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
    atomic_store_explicit(&cached, v, memory_order_relaxed);
  }
  return v != 0;
}

static bool jlf_trace_enabled(void) {
  return ny_dbg_is_enabled(NY_DBG_HEURISTIC) ||
         ny_trace_enabled("NY_TRACE_JOIN_LOAD_FOLD");
}

static void jlf_trace(int dst, size_t edges) {
  if (!jlf_trace_enabled())
    return;
  if (ny_dbg_is_enabled(NY_DBG_HEURISTIC))
    ny_dbg_heuristic_event("JOIN_LOAD",
                           "fold dst=v%d: %zu-edge indexed load becomes PHI",
                           dst, edges);
  else
    ny_trace_line("JOIN_LOAD", "join-load: fold dst=v%d over %zu edges", dst,
                  edges);
}

/*
 * root + (index << shift) + delta, with at most one base and one index.
 */
typedef struct {
  int root;
  int index;
  unsigned shift;
  int64_t delta;
} jlf_addr_t;

static jlf_addr_t jlf_addr_empty(void) {
  return (jlf_addr_t){.root = -1, .index = -1, .shift = 0, .delta = 0};
}

static bool jlf_const(const nyr_func_t *f, const int *defs, int v,
                      int64_t *out) {
  v = nyr_strip_copy_chain(f, defs, v, 16);
  const nyr_inst_t *def = nyr_value_def(f, defs, v);
  if (!def || def->op != NYIR_CONST_I64)
    return false;
  *out = def->imm;
  return true;
}

static bool jlf_merge(jlf_addr_t *a, const jlf_addr_t *b) {
  if ((a->index >= 0 && b->index >= 0) || (a->root >= 0 && b->root >= 0))
    return false;
  if (b->index >= 0) {
    a->index = b->index;
    a->shift = b->shift;
  }
  if (b->root >= 0)
    a->root = b->root;
  int64_t delta = 0;
  if (__builtin_add_overflow(a->delta, b->delta, &delta))
    return false;
  a->delta = delta;
  return true;
}

static bool jlf_flatten(const nyr_func_t *f, const int *defs, int v,
                        jlf_addr_t *out, unsigned depth) {
  if (depth > 10 || v < 0 || v >= f->next_value)
    return false;
  v = nyr_strip_copy_chain(f, defs, v, 16);
  const nyr_inst_t *def = nyr_value_def(f, defs, v);
  if (!def)
    return false;
  switch (def->op) {
  case NYIR_CONST_I64:
    *out = jlf_addr_empty();
    out->delta = def->imm;
    return true;
  case NYIR_ADD_I64: {
    jlf_addr_t left = jlf_addr_empty(), right = jlf_addr_empty();
    if (!jlf_flatten(f, defs, def->a, &left, depth + 1) ||
        !jlf_flatten(f, defs, def->b, &right, depth + 1) ||
        !jlf_merge(&left, &right))
      return false;
    *out = left;
    return true;
  }
  case NYIR_SHL_I64: {
    int64_t shift = 0;
    if (!jlf_const(f, defs, def->b, &shift) || shift < 0 || shift > 6)
      return false;
    int index = nyr_strip_copy_chain(f, defs, def->a, 16);
    /*
     * `(i + k) << s` is the same element group as `i << s` plus `k << s`.
     */
    int64_t delta = 0;
    const nyr_inst_t *inner = nyr_value_def(f, defs, index);
    if (inner && inner->op == NYIR_ADD_I64) {
      int64_t k = 0;
      if (jlf_const(f, defs, inner->b, &k)) {
        delta = k;
        index = nyr_strip_copy_chain(f, defs, inner->a, 16);
      } else if (jlf_const(f, defs, inner->a, &k)) {
        delta = k;
        index = nyr_strip_copy_chain(f, defs, inner->b, 16);
      }
    } else if (inner && inner->op == NYIR_SUB_I64) {
      int64_t k = 0;
      if (jlf_const(f, defs, inner->b, &k)) {
        delta = -k;
        index = nyr_strip_copy_chain(f, defs, inner->a, 16);
      }
    }
    if (index < 0 || index >= f->next_value || defs[index] < 0)
      return false;
    int64_t scaled = 0;
    if (__builtin_mul_overflow(delta, (int64_t)1 << shift, &scaled))
      return false;
    *out = jlf_addr_empty();
    out->index = index;
    out->shift = (unsigned)shift;
    out->delta = scaled;
    return true;
  }
  default:
    *out = jlf_addr_empty();
    out->root = v;
    return true;
  }
}

/*
 * A plain 8-byte read whose value can be forwarded: no flags, no extras.
 */
static bool jlf_plain_load(const nyr_inst_t *in) {
  if (in->op != NYIR_LOAD_I64 || in->dst < 0 || in->a < 0)
    return false;
  if (in->imm || in->symbol || in->extra_args_len || in->phi_incoming_len)
    return false;
  if (in->b >= 0 || in->c >= 0 || in->d >= 0 || in->e >= 0 || in->f >= 0)
    return false;
  if (nyr_mem_access_width(in) != 8)
    return false;
  if (nyr_effective_effects(in) &
      ~(unsigned)(NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP))
    return false;
  return in->scalar_class == NYIR_SCALAR_I64_RAW ||
         in->scalar_class == NYIR_SCALAR_UNKNOWN;
}

static bool jlf_addr_matches(const nyr_func_t *f, const int *defs, int address,
                             const jlf_addr_t *want) {
  jlf_addr_t addr = jlf_addr_empty();
  return jlf_flatten(f, defs, address, &addr, 0) && addr.index >= 0 &&
         addr.root == want->root && addr.index == want->index &&
         addr.shift == want->shift && addr.delta == want->delta;
}

/*
 * The first plain read in `block` with the wanted address, or SIZE_MAX.
 */
static size_t jlf_find_read(const nyr_func_t *f, const nyr_cfg_t *cfg,
                            const int *defs, size_t block,
                            const jlf_addr_t *want) {
  for (size_t i = cfg->block_start[block]; i < cfg->block_end[block]; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (jlf_plain_load(in) && jlf_addr_matches(f, defs, in->a, want))
      return i;
  }
  return SIZE_MAX;
}

/*
 * No memory write, call or opaque effect after a forwarded read.
 */
static bool jlf_quiet_after(const nyr_func_t *f, const nyr_cfg_t *cfg,
                            size_t block, size_t from) {
  size_t end = nyr_block_last_non_nop(f, cfg, block);
  for (size_t i = from + 1; i + 1 < end; ++i) {
    unsigned eff = nyr_effective_effects(&f->data[i]);
    if (eff & (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_CALL |
               NYIR_EFFECT_VOLATILE | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT |
               NYIR_EFFECT_THREAD | NYIR_EFFECT_FFI | NYIR_EFFECT_IO |
               NYIR_EFFECT_ALLOCATION))
      return false;
  }
  return true;
}

/*
 * A value known to be 0 or 1, i.e. a comparison result.
 */
static bool jlf_is_flag(const nyr_func_t *f, const int *defs, int v) {
  v = nyr_strip_copy_chain(f, defs, v, 16);
  const nyr_inst_t *def = nyr_value_def(f, defs, v);
  return def && def->op == NYIR_CMP_I64 && def->dst >= 0;
}

typedef struct {
  size_t block;
  int index;     /* index this edge reads at */
  int flag;      /* 0/1 selector when the edge reads at `index + flag` */
  int read;      /* existing read of `index`, or -1 */
  int read_next; /* existing read of `index + 1`, or -1 */
  /*
   * `index + flag` whose sole use is the index PHI edge: replace it with
   * `select(flag, index + 1, index)` so both selects share one compare.
   */
  bool step_only;
  int index_sel; /* select value that replaces the index PHI incoming */
} jlf_edge_t;

/*
 * New instructions to append at the end of one predecessor block.
 */
typedef struct {
  size_t block;
  nyr_inst_t insts[JLF_MAX_PLAN];
  size_t count;
} jlf_plan_t;

static void jlf_plan_push(jlf_plan_t *plan, nyr_inst_t in) {
  if (plan->count >= JLF_MAX_PLAN)
    return;
  in.effects = nyr_inst_effects(&in);
  plan->insts[plan->count++] = in;
}

/*
 * Decide, for one predecessor edge, where its index value comes from.
 * `read`/`read_next` report existing plain reads in that block.
 */
static bool jlf_edge_plan(const nyr_func_t *f, const nyr_cfg_t *cfg,
                          const int *defs, const jlf_addr_t *addr,
                          jlf_edge_t *edge, int *incoming) {
  jlf_addr_t want = *addr;
  if (edge->flag >= 0) {
    want.index = edge->index;
    size_t lo = jlf_find_read(f, cfg, defs, edge->block, &want);
    if (lo == SIZE_MAX)
      return false;
    jlf_addr_t plus = want;
    plus.delta += (int64_t)1 << want.shift;
    size_t hi = jlf_find_read(f, cfg, defs, edge->block, &plus);
    if (hi == SIZE_MAX)
      return false;
    if (!jlf_quiet_after(f, cfg, edge->block, lo) ||
        !jlf_quiet_after(f, cfg, edge->block, hi))
      return false;
    edge->read = (int)lo;
    edge->read_next = (int)hi;
    *incoming = -1;
    return true;
  }
  want.index = edge->index;
  size_t read = jlf_find_read(f, cfg, defs, edge->block, &want);
  if (read != SIZE_MAX && jlf_quiet_after(f, cfg, edge->block, read)) {
    edge->read = (int)read;
    *incoming = f->data[read].dst;
    return true;
  }
  edge->read = -1;
  *incoming = -1;
  return true;
}

/*
 * Append `load(root + (index << shift) + delta)` to the edge's block.
 */
static void jlf_clone_load(nyr_func_t *f, const jlf_addr_t *addr, int index,
                           jlf_plan_t *plan) {
  plan->count = 0;
  int address = addr->root;
  if (address < 0) {
    /*
     * Constant base: the whole base + delta is one immediate.
     */
    int c = f->next_value++;
    nyr_inst_t in = nyr_make_inst(NYIR_CONST_I64, c, -1, -1);
    in.imm = addr->delta;
    jlf_plan_push(plan, in);
    address = c;
  } else if (addr->delta != 0) {
    int c = f->next_value++;
    nyr_inst_t in = nyr_make_inst(NYIR_CONST_I64, c, -1, -1);
    in.imm = addr->delta;
    jlf_plan_push(plan, in);
    int sum = f->next_value++;
    jlf_plan_push(plan, nyr_make_inst(NYIR_ADD_I64, sum, address, c));
    address = sum;
  }
  if (addr->shift) {
    int c = f->next_value++;
    nyr_inst_t in = nyr_make_inst(NYIR_CONST_I64, c, -1, -1);
    in.imm = (int64_t)addr->shift;
    jlf_plan_push(plan, in);
    int scaled = f->next_value++;
    jlf_plan_push(plan, nyr_make_inst(NYIR_SHL_I64, scaled, index, c));
    int sum = f->next_value++;
    jlf_plan_push(plan, nyr_make_inst(NYIR_ADD_I64, sum, address, scaled));
    address = sum;
  } else if (index != address) {
    int sum = f->next_value++;
    jlf_plan_push(plan, nyr_make_inst(NYIR_ADD_I64, sum, address, index));
    address = sum;
  }
  int value = f->next_value++;
  nyr_inst_t load = nyr_make_inst(NYIR_LOAD_I64, value, address, -1);
  load.scalar_class = NYIR_SCALAR_I64_RAW;
  jlf_plan_push(plan, load);
}

static int jlf_incoming_for(const nyr_inst_t *phi, int64_t label) {
  for (size_t k = 0; k < phi->phi_incoming_len; ++k)
    if (phi->phi_incoming[k].predecessor_label == label)
      return phi->phi_incoming[k].value;
  return -1;
}

static bool jlf_index_select_disabled(void) {
  static _Atomic int cached = -1;
  int v = atomic_load_explicit(&cached, memory_order_relaxed);
  if (v < 0) {
    const char *env = getenv("NYTRIX_NO_JOIN_LOAD_INDEX_SELECT");
    v = (env && *env && strcmp(env, "0") != 0) ? 1 : 0;
    atomic_store_explicit(&cached, v, memory_order_relaxed);
  }
  return v != 0;
}

/*
 * True when `value` is only consumed by this PHI's incoming for `label`.
 */
static bool jlf_only_phi_use(const nyr_func_t *f, int value, int64_t label) {
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->a == value || in->b == value || in->c == value || in->d == value ||
        in->e == value || in->f == value)
      return false;
    for (size_t k = 0; k < in->extra_args_len; ++k)
      if (in->extra_args[k] == value)
        return false;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].value == value &&
          in->phi_incoming[k].predecessor_label != label)
        return false;
  }
  return true;
}

typedef struct {
  int64_t label;
  int value;
} jlf_patch_t;

/*
 * Values the clone or the select will read are hoisted onto the edge, so each
 * must already be live when that predecessor branches: an operand defined in
 * the merge block (the folded load's own base, for one) would otherwise be
 * used before its definition.
 */
static bool jlf_value_dominates(const nyr_cfg_t *cfg, const int *defs,
                                int value, size_t pred) {
  if (value < 0)
    return true;
  int def = defs[value];
  if (def < 0)
    return false;
  size_t blk = cfg->inst_block[(size_t)def];
  return blk < cfg->block_count && nyr_cfg_dominates(cfg, blk, pred);
}

/*
 * Try to fold the load at `load_at` in `block`.  On success the load becomes a
 * PHI and at most JLF_MAX_EDGES insertion plans are produced.
 */
#define JLF_REJECT(why) return false

static bool jlf_try_load(nyr_func_t *f, const nyr_cfg_t *cfg, const int *defs,
                         size_t block, size_t load_at, jlf_plan_t *plans,
                         size_t *plan_count, int *phi_dst,
                         nyr_scalar_class_t *phi_scalar_class,
                         nyr_debug_loc_t *phi_debug,
                         nyr_phi_incoming_t **phi_incoming_out,
                         size_t *phi_edges, int *index_phi_dst,
                         jlf_patch_t *patches, size_t *patch_count) {
  nyr_inst_t *load = &f->data[load_at];
  if (!jlf_plain_load(load))
    JLF_REJECT("not a plain 8-byte raw load");
  int dst = load->dst, address = load->a;
  nyr_scalar_class_t scalar_class = load->scalar_class;
  nyr_debug_loc_t debug = load->debug;
  jlf_addr_t addr = jlf_addr_empty();
  if (!jlf_flatten(f, defs, address, &addr, 0))
    JLF_REJECT("address does not flatten");
  if (addr.index < 0)
    JLF_REJECT("address is not base + index*scale");
  const nyr_inst_t *phi_def = nyr_value_def(f, defs, addr.index);
  if (!phi_def || phi_def->op != NYIR_PHI)
    JLF_REJECT("index is not a phi");
  if ((size_t)defs[addr.index] >= load_at ||
      cfg->inst_block[(size_t)defs[addr.index]] != block)
    JLF_REJECT("index phi is not in this block before the load");
  size_t first = cfg->pred_offsets[block], last = cfg->pred_offsets[block + 1];
  size_t preds = last - first;
  if (preds < 2)
    JLF_REJECT("single predecessor");
  if (preds > JLF_MAX_EDGES)
    JLF_REJECT("too many predecessors");
  if (phi_def->phi_incoming_len != preds)
    JLF_REJECT("phi edges do not match the predecessor count");

  jlf_edge_t edges[JLF_MAX_EDGES];
  memset(edges, 0, sizeof(edges));
  for (size_t p = first; p < last; ++p) {
    size_t pred = cfg->pred_blocks[p];
    if (pred >= block || !cfg->reachable[pred] || cfg->block_label[pred] < 0)
      JLF_REJECT("predecessor is not a labeled reachable block before the join");
    /*
     * A self-loop edge would put the per-edge values after the block's own
     * terminator, where nothing can consume them; the PHI incoming would then
     * name values no later pass can keep alive.
     */
    if (pred == block)
      JLF_REJECT("predecessor is the join block itself");
    /*
     * Single successor: a clone is never speculated onto another path.
     */
    if (cfg->succ_offsets[pred + 1] - cfg->succ_offsets[pred] != 1 ||
        cfg->succ_blocks[cfg->succ_offsets[pred]] != block)
      JLF_REJECT("predecessor has more than one successor");
    size_t term = nyr_block_last_non_nop(f, cfg, pred);
    if (term <= cfg->block_start[pred] || f->data[term - 1].op != NYIR_BR ||
        f->data[term - 1].imm != cfg->block_label[block])
      JLF_REJECT("predecessor does not fall through with an explicit branch");
    int incoming = jlf_incoming_for(phi_def, cfg->block_label[pred]);
    if (incoming < 0 || incoming >= f->next_value)
      JLF_REJECT("no phi incoming value for this edge");
    int index = nyr_strip_copy_chain(f, defs, incoming, 16);
    int flag = -1, step = -1;
    const nyr_inst_t *def = nyr_value_def(f, defs, index);
    if (def && def->op == NYIR_ADD_I64 && nyr_wrapping_arith(def)) {
      int left = nyr_strip_copy_chain(f, defs, def->a, 16);
      int right = nyr_strip_copy_chain(f, defs, def->b, 16);
      if (jlf_is_flag(f, defs, right)) {
        step = def->dst;
        index = left;
        flag = right;
      } else if (jlf_is_flag(f, defs, left)) {
        step = def->dst;
        index = right;
        flag = left;
      }
    }
    if (index < 0 || index >= f->next_value || defs[index] < 0)
      JLF_REJECT("edge index has no definition");
    if (!jlf_value_dominates(cfg, defs, addr.root, pred))
      JLF_REJECT("address base does not dominate the predecessor");
    edges[p - first] = (jlf_edge_t){
        .block = pred,
        .index = index,
        .flag = flag,
        .read = -1,
        .read_next = -1,
        /*
         * `index + flag` whose only consumer is the index PHI: replace the
         * step with a select so both selects share one comparison.
         */
        .step_only = step >= 0 && !jlf_index_select_disabled() &&
                     jlf_only_phi_use(f, step, cfg->block_label[pred]),
        .index_sel = -1,
    };
  }

  int incoming_values[JLF_MAX_EDGES];
  for (size_t p = 0; p < JLF_MAX_EDGES; ++p)
    incoming_values[p] = -1;
  for (size_t p = 0; p < preds; ++p) {
    if (!jlf_edge_plan(f, cfg, defs, &addr, &edges[p], &incoming_values[p]))
      JLF_REJECT("an edge lacks the reads it would need");
    if ((edges[p].read >= 0 &&
         !jlf_value_dominates(cfg, defs, f->data[edges[p].read].dst,
                              edges[p].block)) ||
        (edges[p].read_next >= 0 &&
         !jlf_value_dominates(cfg, defs, f->data[edges[p].read_next].dst,
                              edges[p].block)))
      JLF_REJECT("edge read does not dominate the predecessor");
    if (edges[p].read >= 0 &&
        f->data[edges[p].read].scalar_class != scalar_class)
      JLF_REJECT("read scalar class differs from the merged load");
    if (edges[p].read_next >= 0 &&
        f->data[edges[p].read_next].scalar_class != scalar_class)
      JLF_REJECT("adjacent read scalar class differs from the merged load");
  }

  /*
   * Emit per-edge values, then the PHI itself.
   */
  size_t planned = 0;
  for (size_t p = 0; p < preds; ++p) {
    jlf_edge_t *edge = &edges[p];
    if (edge->flag >= 0) {
      if (planned >= JLF_MAX_EDGES)
        return false;
      jlf_plan_t *plan = &plans[planned++];
      plan->block = edge->block;
      plan->count = 0;
      /*
       * Emit `one; stepped; index_sel; val_sel` so `edge->index` dies at
       * `index_sel`, freeing its register for `val_sel` to coalesce into the
       * join PHI with zero spills, while keeping both SELECTs consecutive so
       * x64 fuses `cmp; cmov; cmov` without materializing the boolean.
       */
      if (edge->step_only) {
        int one = f->next_value++;
        nyr_inst_t c = nyr_make_inst(NYIR_CONST_I64, one, -1, -1);
        c.imm = 1;
        jlf_plan_push(plan, c);
        int stepped = f->next_value++;
        jlf_plan_push(plan,
                      nyr_make_inst(NYIR_ADD_I64, stepped, edge->index, one));
        int index_sel = f->next_value++;
        nyr_inst_t isel =
            nyr_make_inst(NYIR_SELECT_I64, index_sel, edge->flag, -1);
        isel.b = stepped;
        isel.c = edge->index;
        jlf_plan_push(plan, isel);
        edge->index_sel = index_sel;
      }
      int value = f->next_value++;
      nyr_inst_t sel =
          nyr_make_inst(NYIR_SELECT_I64, value, edge->flag, -1);
      sel.b = f->data[edge->read_next].dst;
      sel.c = f->data[edge->read].dst;
      jlf_plan_push(plan, sel);
      incoming_values[p] = value;
      continue;
    }
    if (incoming_values[p] >= 0)
      continue;
    if (planned >= JLF_MAX_EDGES)
      return false;
    jlf_plan_t *plan = &plans[planned++];
    plan->block = edge->block;
    plan->count = 0;
    jlf_clone_load(f, &addr, edge->index, plan);
    incoming_values[p] = plan->insts[plan->count - 1].dst;
  }

  nyr_phi_incoming_t *incoming = malloc(preds * sizeof(*incoming));
  if (!incoming)
    return false;
  for (size_t p = 0; p < preds; ++p)
    incoming[p] = (nyr_phi_incoming_t){
        .predecessor_label =
            cfg->block_label[cfg->pred_blocks[first + p]],
        .value = incoming_values[p],
    };
  *plan_count = planned;
  *phi_dst = dst;
  *phi_scalar_class = scalar_class;
  *phi_debug = debug;
  *phi_incoming_out = incoming;
  *phi_edges = preds;
  *index_phi_dst = addr.index;
  *patch_count = 0;
  for (size_t p = 0; p < preds; ++p)
    if (edges[p].step_only && edges[p].index_sel >= 0)
      patches[(*patch_count)++] =
          (jlf_patch_t){.label = cfg->block_label[edges[p].block],
                        .value = edges[p].index_sel};
  jlf_trace(dst, preds);
  return true;
}

/*
 * Point the index PHI edge at the new index select.
 */
static void jlf_apply_patches(nyr_func_t *f, int index_phi,
                              const jlf_patch_t *patches, size_t count) {
  if (index_phi < 0 || !count)
    return;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *phi = &f->data[i];
    if (phi->dst != index_phi || phi->op != NYIR_PHI)
      continue;
    for (size_t k = 0; k < phi->phi_incoming_len; ++k)
      for (size_t p = 0; p < count; ++p)
        if (phi->phi_incoming[k].predecessor_label == patches[p].label)
          phi->phi_incoming[k].value = patches[p].value;
    return;
  }
}

/*
 * Land the PHI in the merge block's PHI prefix and drop the merged load.
 * The load keeps its value number in `dst`, so every use still resolves.
 */
static bool jlf_commit_phi(nyr_func_t *f, int dst,
                           nyr_scalar_class_t scalar_class,
                           nyr_debug_loc_t debug,
                           nyr_phi_incoming_t *incoming, size_t edges) {
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg)) {
    free(incoming);
    return false;
  }
  size_t block = SIZE_MAX, load_at = SIZE_MAX;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_LOAD_I64 && f->data[i].dst == dst) {
      load_at = i;
      block = cfg.inst_block[i];
      break;
    }
  if (block == SIZE_MAX || block >= cfg.block_count) {
    nyr_cfg_free(&cfg);
    free(incoming);
    return false;
  }
  size_t phi_at = nyr_block_insert_head(f, &cfg, block);
  nyr_cfg_free(&cfg);
  nyr_inst_t phi = {
      .op = NYIR_PHI,
      .dst = dst,
      .a = -1,
      .b = -1,
      .c = -1,
      .d = -1,
      .e = -1,
      .f = -1,
      .scalar_class = scalar_class,
      .debug = debug,
      .phi_incoming = incoming,
      .phi_incoming_len = edges,
  };
  phi.effects = nyr_inst_effects(&phi);
  if (!nyr_insert_inst(f, phi_at, phi)) {
    free(incoming);
    return false;
  }
  for (size_t i = load_at; i < f->len; ++i)
    if (f->data[i].op == NYIR_LOAD_I64 && f->data[i].dst == dst) {
      nyr_inst_discard(&f->data[i]);
      return true;
    }
  return true;
}

/*
 * One fold; returns true through *changed when the IR was rewritten.
 */
static bool jlf_run(nyr_func_t *f, bool *changed) {
  int *defs = nyr_build_defs(f);
  if (!defs)
    return false;
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg)) {
    free(defs);
    return false;
  }
  bool ok = true;
  for (size_t block = 0; block < cfg.block_count && !*changed; ++block) {
    if (!cfg.reachable[block] || cfg.block_label[block] < 0)
      continue;
    for (size_t i = cfg.block_start[block]; i < cfg.block_end[block]; ++i) {
      if (f->data[i].op != NYIR_LOAD_I64)
        continue;
      jlf_plan_t plans[JLF_MAX_EDGES];
      size_t plan_count = 0;
      int phi_dst = -1;
      nyr_scalar_class_t phi_class = NYIR_SCALAR_UNKNOWN;
      nyr_debug_loc_t phi_debug = {0};
      nyr_phi_incoming_t *incoming = NULL;
      size_t phi_edges = 0;
      int index_phi = -1;
      jlf_patch_t patches[JLF_MAX_EDGES];
      size_t patch_count = 0;
      if (!jlf_try_load(f, &cfg, defs, block, i, plans, &plan_count, &phi_dst,
                        &phi_class, &phi_debug, &incoming, &phi_edges,
                        &index_phi, patches, &patch_count))
        continue;
      /*
       * Insert from the highest block down so indices recorded for lower
       * blocks stay valid; within a block the tail order is preserved.
       */
      for (size_t a = 0; a < plan_count; ++a)
        for (size_t b = a + 1; b < plan_count; ++b)
          if (plans[b].block > plans[a].block) {
            jlf_plan_t tmp = plans[a];
            plans[a] = plans[b];
            plans[b] = tmp;
          }
      for (size_t a = 0; a < plan_count; ++a) {
        size_t at = nyr_block_insert_tail(f, &cfg, plans[a].block);
        for (size_t k = 0; k < plans[a].count; ++k)
          if (!nyr_insert_inst(f, at + k, plans[a].insts[k])) {
            ok = false;
            break;
          }
        if (!ok)
          break;
      }
      if (ok && !jlf_commit_phi(f, phi_dst, phi_class, phi_debug, incoming,
                                phi_edges)) {
        free(incoming);
        ok = false;
      }
      if (ok)
        jlf_apply_patches(f, index_phi, patches, patch_count);
      *changed = ok;
      break;
    }
  }
  nyr_cfg_free(&cfg);
  free(defs);
  return ok;
}

static bool jlf_addrs_equal(const jlf_addr_t *a, const jlf_addr_t *b) {
  return a->root == b->root && a->index == b->index && a->shift == b->shift &&
         a->delta == b->delta;
}

static bool jlf_fold_select_index_loads(nyr_func_t *f, bool *changed) {
  nyr_cfg_t cfg = {0};
  int *defs = nyr_build_defs(f);
  if (!defs || !nyr_cfg_build(f, &cfg)) {
    free(defs);
    nyr_cfg_free(&cfg);
    return false;
  }
  for (size_t block = 0; block < cfg.block_count; ++block) {
    if (!cfg.reachable[block])
      continue;
    size_t start = cfg.block_start[block];
    size_t end = cfg.block_end[block];
    for (size_t i = start; i < end; ++i) {
      nyr_inst_t *ld = &f->data[i];
      if (!jlf_plain_load(ld))
        continue;
      int addr_v = nyr_strip_copy_chain(f, defs, ld->a, 16);
      const nyr_inst_t *add = nyr_value_def(f, defs, addr_v);
      if (!add || add->op != NYIR_ADD_I64)
        continue;
      int base = -1;
      int sel_v = -1;
      unsigned shift = 0;
      for (int side = 0; side < 2; ++side) {
        int cand_base =
            nyr_strip_copy_chain(f, defs, side ? add->b : add->a, 16);
        int cand_idx =
            nyr_strip_copy_chain(f, defs, side ? add->a : add->b, 16);
        const nyr_inst_t *sh = nyr_value_def(f, defs, cand_idx);
        if (!sh || sh->op != NYIR_SHL_I64)
          continue;
        int64_t sh_imm = 0;
        if (!jlf_const(f, defs, sh->b, &sh_imm) || sh_imm < 0 || sh_imm > 6)
          continue;
        int s = nyr_strip_copy_chain(f, defs, sh->a, 16);
        const nyr_inst_t *sel = nyr_value_def(f, defs, s);
        if (sel && sel->op == NYIR_SELECT_I64 && sel->a >= 0 && sel->b >= 0 &&
            sel->c >= 0) {
          base = cand_base;
          sel_v = s;
          shift = (unsigned)sh_imm;
          break;
        }
      }
      if (base < 0 || sel_v < 0)
        continue;
      const nyr_inst_t *sel = nyr_value_def(f, defs, sel_v);
      if (!sel)
        continue;
      jlf_addr_t want_t = jlf_addr_empty();
      jlf_addr_t want_f = jlf_addr_empty();
      jlf_addr_t idx_t = jlf_addr_empty();
      jlf_addr_t idx_f = jlf_addr_empty();
      if (!jlf_flatten(f, defs, base, &want_t, 0) ||
          !jlf_flatten(f, defs, base, &want_f, 0))
        continue;
      {
        int raw_t = nyr_strip_copy_chain(f, defs, sel->b, 16);
        const nyr_inst_t *dt = nyr_value_def(f, defs, raw_t);
        int64_t dt_k = 0;
        if (dt && dt->op == NYIR_ADD_I64) {
          if (jlf_const(f, defs, dt->b, &dt_k)) {
            idx_t.index = nyr_strip_copy_chain(f, defs, dt->a, 16);
            idx_t.delta = dt_k;
          } else if (jlf_const(f, defs, dt->a, &dt_k)) {
            idx_t.index = nyr_strip_copy_chain(f, defs, dt->b, 16);
            idx_t.delta = dt_k;
          } else {
            idx_t.index = raw_t;
          }
        } else if (dt && dt->op == NYIR_SUB_I64 &&
                   jlf_const(f, defs, dt->b, &dt_k)) {
          idx_t.index = nyr_strip_copy_chain(f, defs, dt->a, 16);
          idx_t.delta = -dt_k;
        } else {
          idx_t.index = raw_t;
        }
        int64_t scaled = 0;
        if (__builtin_mul_overflow(idx_t.delta, (int64_t)1 << shift, &scaled))
          continue;
        idx_t.shift = shift;
        idx_t.delta = scaled;
        if (!jlf_merge(&want_t, &idx_t))
          continue;
      }
      {
        int raw_f = nyr_strip_copy_chain(f, defs, sel->c, 16);
        const nyr_inst_t *df = nyr_value_def(f, defs, raw_f);
        int64_t df_k = 0;
        if (df && df->op == NYIR_ADD_I64) {
          if (jlf_const(f, defs, df->b, &df_k)) {
            idx_f.index = nyr_strip_copy_chain(f, defs, df->a, 16);
            idx_f.delta = df_k;
          } else if (jlf_const(f, defs, df->a, &df_k)) {
            idx_f.index = nyr_strip_copy_chain(f, defs, df->b, 16);
            idx_f.delta = df_k;
          } else {
            idx_f.index = raw_f;
          }
        } else if (df && df->op == NYIR_SUB_I64 &&
                   jlf_const(f, defs, df->b, &df_k)) {
          idx_f.index = nyr_strip_copy_chain(f, defs, df->a, 16);
          idx_f.delta = -df_k;
        } else {
          idx_f.index = raw_f;
        }
        int64_t scaled = 0;
        if (__builtin_mul_overflow(idx_f.delta, (int64_t)1 << shift, &scaled))
          continue;
        idx_f.shift = shift;
        idx_f.delta = scaled;
        if (!jlf_merge(&want_f, &idx_f))
          continue;
      }
      int ld_t = -1;
      int ld_f = -1;
      for (size_t j = i; j-- > start;) {
        const nyr_inst_t *prev = &f->data[j];
        if (prev->op == NYIR_CALL || prev->op == NYIR_INLINE_ASM ||
            (nyr_effective_effects(prev) &
             (NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_IO | NYIR_EFFECT_FFI |
              NYIR_EFFECT_THREAD | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT)))
          break;
        if (!jlf_plain_load(prev) || prev->scalar_class != ld->scalar_class)
          continue;
        jlf_addr_t pa = jlf_addr_empty();
        if (!jlf_flatten(f, defs, prev->a, &pa, 0))
          continue;
        if (ld_t < 0 && jlf_addrs_equal(&pa, &want_t))
          ld_t = prev->dst;
        if (ld_f < 0 && jlf_addrs_equal(&pa, &want_f))
          ld_f = prev->dst;
        if (ld_t >= 0 && ld_f >= 0)
          break;
      }
      if (ld_t < 0 || ld_f < 0)
        continue;
      /*
       * Check that sel->a dominates i (same block check: sel_def < i).
       */
      int cond_v = sel->a;
      if (cond_v < 0 || cond_v >= f->next_value || defs[cond_v] < 0)
        continue;
      if (cfg.inst_block[defs[cond_v]] == block && (size_t)defs[cond_v] >= i)
        continue;
      int dst = ld->dst;
      nyr_scalar_class_t sc = ld->scalar_class;
      nyr_debug_loc_t dbg = ld->debug;
      nyr_inst_discard(ld);
      *ld = nyr_make_inst(NYIR_SELECT_I64, dst, cond_v, ld_t);
      ld->c = ld_f;
      ld->scalar_class = sc;
      ld->debug = dbg;
      *changed = true;
    }
  }
  nyr_cfg_free(&cfg);
  free(defs);
  return true;
}

bool nyr_join_load_fold_with_changes(nyr_func_t *f, bool *any_change) {
  if (any_change)
    *any_change = false;
  if (!f || f->next_value <= 0 || f->is_constant_time || jlf_disabled())
    return true;
  if (!nyr_has_control_flow(f) || f->len > 65536)
    return true;
  if (jlf_trace_enabled())
    ny_trace_line("JOIN_LOAD", "run: len=%zu values=%d", f->len,
                  f->next_value);
  bool sel_changed = false;
  bool any = false;
  (void)jlf_fold_select_index_loads(f, &sel_changed);
  if (sel_changed)
    any = true;
  for (unsigned round = 0; round < JLF_MAX_FOLDS; ++round) {
    bool changed = false;
    if (!jlf_run(f, &changed))
      return false;
    if (!changed)
      break;
    any = true;
  }
  if (any_change)
    *any_change = any;
  return true;
}

bool nyr_join_load_fold(nyr_func_t *f) {
  bool changed = false;
  return nyr_join_load_fold_with_changes(f, &changed);
}
