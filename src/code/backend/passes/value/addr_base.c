/*
 * Late address reassociation, base side.
 *
 * Unrolled loops address neighbours as (B + C_k) + x: every C_k gives its
 * own loop-invariant base, and each base takes a register (revcomp's
 * unrolled lane loop kept 16 bases and spilled 27 of them). When at least
 * four addresses in one block share (B, x), rewrite each as (B + x) + C_k: the shared
 * B + x is computed once and every access becomes [S + disp] through the
 * encoder's displacement fold. Wrapping i64 arithmetic makes it exact.
 * NYTRIX_NO_ADDR_BASE_REASSOC=1 disables it.
 */
#include "code/backend/passes/util.h"
#include <stdlib.h>
#include <string.h>

typedef struct {
  size_t at;
  int base, x;
  int64_t disp;
} ab_cand_t;

typedef struct {
  size_t at;
  nyr_inst_t inst;
} ab_insert_t;

static bool ab_const(const nyr_func_t *f, const int *defs, int v,
                     int64_t *out) {
  if (v < 0 || v >= f->next_value || defs[v] < 0)
    return false;
  const nyr_inst_t *d = &f->data[defs[v]];
  if (d->op != NYIR_CONST_I64)
    return false;
  *out = d->imm;
  return true;
}

bool nyr_addr_base_reassoc(nyr_func_t *f) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_ADDR_BASE_REASSOC");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  if (disabled || !f || f->next_value <= 0 || f->len < 4)
    return true;
  int *defs = nyr_build_defs(f);
  if (!defs)
    return false;
  /*
   * Only addresses: values used solely as load/store address operands.
   */
  size_t nv = (size_t)f->next_value;
  unsigned char *bad = calloc(nv, 1);
  unsigned char *used = calloc(nv, 1);
  ab_cand_t *cands = NULL;
  ab_insert_t *ins = NULL;
  int *group = NULL;
  nyr_cfg_t cfg = {0};
  bool cfg_ok = false;
  bool ok = bad && used;
  for (size_t i = 0; ok && i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    const int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (int s = 0; s < 6; ++s) {
      int v = ops[s];
      if (v < 0 || (size_t)v >= nv)
        continue;
      used[v] = 1;
      bool addr = s == 0 &&
                  (in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) &&
                  in->c != v && in->b != v;
      if (!addr)
        bad[v] = 1;
    }
    for (size_t k = 0; k < in->extra_args_len; ++k)
      if (in->extra_args[k] >= 0 && (size_t)in->extra_args[k] < nv)
        bad[in->extra_args[k]] = used[in->extra_args[k]] = 1;
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      int v = in->phi_incoming[k].value;
      if (v >= 0 && (size_t)v < nv)
        bad[v] = used[v] = 1;
    }
  }
  size_t n = 0, cap = 0;
  for (size_t i = 0; ok && i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_ADD_I64 || in->dst < 0 || in->a < 0 || in->b < 0 ||
        (size_t)in->dst >= nv || bad[in->dst] || !used[in->dst] ||
        in->a >= f->next_value || in->b >= f->next_value)
      continue;
    for (int side = 0; side < 2; ++side) {
      int bk = side ? in->b : in->a;
      int x = side ? in->a : in->b;
      int64_t tmp = 0;
      if (ab_const(f, defs, x, &tmp) || defs[bk] < 0)
        continue;
      const nyr_inst_t *bd = &f->data[defs[bk]];
      if (bd->op != NYIR_ADD_I64 || bd->a < 0 || bd->b < 0)
        continue;
      int64_t c = 0;
      int base = -1;
      if (ab_const(f, defs, bd->b, &c) && !ab_const(f, defs, bd->a, &tmp))
        base = bd->a;
      else if (ab_const(f, defs, bd->a, &c) && !ab_const(f, defs, bd->b, &tmp))
        base = bd->b;
      if (base < 0 || base == x || c > INT32_MAX || c < INT32_MIN)
        continue;
      /*
       * Frame bases already address as [rbp + x + slot] in the encoder.
       */
      if (defs[base] >= 0 && (f->data[defs[base]].op == NYIR_ALLOCA ||
                              f->data[defs[base]].op == NYIR_ADDR_LOCAL))
        continue;
      /*
       * The displacement folds only into the access right after the add;
       * anywhere else the rewrite costs an add.
       */
      const nyr_inst_t *next = i + 1 < f->len ? &f->data[i + 1] : NULL;
      if (!next ||
          (next->op != NYIR_LOAD_I64 && next->op != NYIR_STORE_I64) ||
          next->a != in->dst)
        continue;
      if (n == cap) {
        size_t nc = cap ? cap * 2 : 32;
        ab_cand_t *nd = realloc(cands, nc * sizeof(*nd));
        if (!nd) {
          ok = false;
          break;
        }
        cands = nd, cap = nc;
      }
      cands[n++] = (ab_cand_t){.at = i, .base = base, .x = x, .disp = c};
      break;
    }
  }
  if (ok && n >= 2) {
    group = malloc(n * sizeof(int));
    cfg_ok = group && nyr_cfg_build(f, &cfg);
    ok = group != NULL;
  }
  size_t ins_n = 0, ins_cap = 0;
  for (size_t i = 0; cfg_ok && ok && i < n; ++i) {
    group[i] = (int)i;
    for (size_t j = 0; j < i; ++j)
      if (cands[j].base == cands[i].base && cands[j].x == cands[i].x &&
          cfg.inst_block[cands[j].at] == cfg.inst_block[cands[i].at]) {
        group[i] = group[j];
        break;
      }
  }
  for (size_t g = 0; cfg_ok && ok && g < n; ++g) {
    if (group[g] != (int)g)
      continue;
    size_t members = 0;
    for (size_t i = g; i < n; ++i)
      members += group[i] == (int)g;
    /*
     * Only wide unrolled bodies run out of registers for their bases; a
     * couple of shared accesses gain nothing and perturb allocation
     * (expression-tree +28% cycles at 2-3 members).
     */
    if (members < 4)
      continue;
    const ab_cand_t *c = &cands[g];
    /*
     * S = B + x right before the first member: every member is in this
     * block, and B and x already reach the first one, so S lives only across
     * the block's own accesses.
     */
    size_t p = c->at;
    size_t need = ins_n + 1 + members;
    if (need > ins_cap) {
      size_t nc = ins_cap ? ins_cap : 16;
      while (nc < need)
        nc *= 2;
      ab_insert_t *nd = realloc(ins, nc * sizeof(*nd));
      if (!nd) {
        ok = false;
        break;
      }
      ins = nd, ins_cap = nc;
    }
    const nyr_inst_t *first = &f->data[c->at];
    int sv = f->next_value++;
    nyr_inst_t s = *first;
    s.dst = sv;
    s.a = c->base;
    s.b = c->x;
    s.c = s.d = s.e = s.f = -1;
    s.extra_args = NULL;
    s.extra_args_len = 0;
    s.arg_sizes = NULL;
    s.phi_incoming = NULL;
    s.phi_incoming_len = 0;
    nyr_clear_derived_facts(&s);
    ins[ins_n++] = (ab_insert_t){p, s};
    for (size_t i = g; i < n; ++i) {
      if (group[i] != (int)g)
        continue;
      nyr_inst_t *d = &f->data[cands[i].at];
      nyr_inst_t k = {.op = NYIR_CONST_I64,
                      .dst = f->next_value++,
                      .a = -1, .b = -1, .c = -1, .d = -1, .e = -1, .f = -1,
                      .imm = cands[i].disp,
                      .debug = d->debug};
      k.effects = nyr_inst_effects(&k);
      /*
       * The constant sits right before its user so the fold stays adjacent.
       */
      ins[ins_n++] = (ab_insert_t){cands[i].at, k};
      d->a = sv;
      d->b = k.dst;
      nyr_clear_derived_facts(d);
    }
  }
  if (ok && ins_n) {
    for (size_t i = 1; i < ins_n; ++i) {
      ab_insert_t t = ins[i];
      size_t j = i;
      while (j > 0 && ins[j - 1].at < t.at) {
        ins[j] = ins[j - 1];
        --j;
      }
      ins[j] = t;
    }
    if (!nir_ensure_inst_space(f, ins_n)) {
      ok = false;
    } else {
      for (size_t i = 0; i < ins_n; ++i) {
        size_t at = ins[i].at;
        memmove(&f->data[at + 1], &f->data[at],
                (f->len - at) * sizeof(*f->data));
        f->data[at] = ins[i].inst;
        ++f->len;
      }
    }
  }
  if (cfg_ok)
    nyr_cfg_free(&cfg);
  free(group);
  free(ins);
  free(cands);
  free(bad);
  free(used);
  free(defs);
  return ok;
}

/*
 * Constant sinking through an existing sum. An unrolled body addresses its
 * second chunk as ((B + C) + k) + c while the first chunk already computes
 * E = (B + k) + c; each chunk then holds its own base register (matmult-int
 * spilled one per chunk). For t = P + x with P = Q + C, when E = Q + x is
 * already computed in t's block, rewrite t = E + C: no instruction is added,
 * P may die, and a memory access through t takes C as a displacement.
 * Repeating the rule walks the constant out of nested sums. Wrapping i64
 * arithmetic makes it exact. NYTRIX_NO_ADDR_CONST_SINK=1 disables it.
 */
static bool acs_add_of(const nyr_inst_t *in, int p, int q) {
  return in->op == NYIR_ADD_I64 && in->dst >= 0 &&
         ((in->a == p && in->b == q) || (in->a == q && in->b == p));
}

static bool acs_frame(const nyr_func_t *f, const int *defs, int v) {
  return v >= 0 && v < f->next_value && defs[v] >= 0 &&
         (f->data[defs[v]].op == NYIR_ALLOCA ||
          f->data[defs[v]].op == NYIR_ADDR_LOCAL);
}

static bool acs_mem_addr_user(const nyr_inst_t *in, int v) {
  switch (in->op) {
  case NYIR_LOAD_I64:
  case NYIR_STORE_I64:
  case NYIR_VEC4_LOAD_F64:
  case NYIR_VEC4_STORE_F64:
  case NYIR_VEC8_LOAD_F32:
  case NYIR_VEC8_STORE_F32:
  case NYIR_VEC4_LOAD_I64:
  case NYIR_VEC4_STORE_I64:
  case NYIR_VEC8_LOAD_I64:
  case NYIR_VEC8_STORE_I64:
    return in->a == v;
  default:
    return false;
  }
}

/*
 * Late displacement split. The encoder folds `t = B + C` into [B + C] only
 * for the single access right after it. When t feeds several accesses (a
 * read-modify-write of one vector, say), each one gets its own `C; B + C`
 * pair right before it; the original add dies. Runs after every CSE so the
 * copies are not merged back. NYTRIX_NO_ADDR_DISP_SPLIT=1 disables it.
 */
bool nyr_addr_disp_split(nyr_func_t *f) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_ADDR_DISP_SPLIT");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  if (disabled || !f || f->next_value <= 0 || f->len < 4)
    return true;
  static int frame_split_disabled = -1;
  if (frame_split_disabled < 0) {
    const char *env = getenv("NYTRIX_NO_ADDR_FRAME_SPLIT");
    frame_split_disabled = env && *env && strcmp(env, "0") != 0;
  }
  const bool frame_split_enabled = !frame_split_disabled;
  int *defs = nyr_build_defs(f);
  if (!defs)
    return false;
  size_t nv = (size_t)f->next_value;
  /*
   * uses[v]: total references; addr_uses[v]: references as an access address.
   */
  uint32_t *uses = calloc(nv, sizeof(*uses));
  uint32_t *addr_uses = calloc(nv, sizeof(*addr_uses));
  ab_insert_t *ins = NULL;
  size_t ins_n = 0, ins_cap = 0;
  nyr_cfg_t cfg = {0};
  bool ok = uses && addr_uses;
  bool cfg_ok = ok && nyr_cfg_build(f, &cfg);
  for (size_t i = 0; cfg_ok && i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    const int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (int s = 0; s < 6; ++s)
      if (ops[s] >= 0 && (size_t)ops[s] < nv)
        uses[ops[s]]++;
    for (size_t k = 0; k < in->extra_args_len; ++k)
      if (in->extra_args[k] >= 0 && (size_t)in->extra_args[k] < nv)
        uses[in->extra_args[k]] += 2;
    for (size_t k = 0; k < in->phi_incoming_len; ++k) {
      int v = in->phi_incoming[k].value;
      if (v >= 0 && (size_t)v < nv)
        uses[v] += 2;
    }
    if (acs_mem_addr_user(in, in->a) && in->a >= 0 && (size_t)in->a < nv &&
        in->b != in->a && in->c != in->a)
      addr_uses[in->a]++;
  }
  for (size_t i = 0; cfg_ok && ok && i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (!acs_mem_addr_user(in, in->a) || in->a < 0 || (size_t)in->a >= nv ||
        defs[in->a] < 0)
      continue;
    int t = in->a;
    if (uses[t] < 2 || uses[t] != addr_uses[t])
      continue;
    const nyr_inst_t *td = &f->data[defs[t]];
    bool same_block = cfg.inst_block[defs[t]] == cfg.inst_block[i];
    /*
     * The frame split may also serve an access in a block the add's block
     * dominates (the store under `if nd < dist[w]`); its operands are
     * defined in that dominating block.
     */
    bool dominated = same_block ||
                     nyr_cfg_dominates(&cfg, cfg.inst_block[defs[t]],
                                       cfg.inst_block[i]);
    if (td->op != NYIR_ADD_I64 || td->a < 0 || td->b < 0 || !dominated)
      continue;
    int64_t c = 0, tmp = 0;
    int base = -1;
    if (ab_const(f, defs, td->b, &c) && !ab_const(f, defs, td->a, &tmp))
      base = td->a;
    else if (ab_const(f, defs, td->a, &c) && !ab_const(f, defs, td->b, &tmp))
      base = td->b;
    /*
     * Frame + index (NYTRIX_NO_ADDR_FRAME_SPLIT=1 disables): an indexed
     * stack-array element shared by a compare and a store (mcf's relax
     * `if nd < dist[w] { dist[w] = nd }`) kept one `alloca + w*8` value, so
     * the encoder materialized the frame base and the element address in
     * registers (two LEAs per iteration). Each access gets its own
     * `add(frame, X)` right before it; the encoder folds every copy into
     * [rbp + X + slot], and the shared index X is computed once.
     */
    if (!same_block && base >= 0)
      continue;
    if (base < 0 && frame_split_enabled && (size_t)defs[t] + 1 != i) {
      int frame = acs_frame(f, defs, td->a) ? td->a
                  : acs_frame(f, defs, td->b) ? td->b
                                              : -1;
      int index = frame == td->a ? td->b : td->a;
      if (frame >= 0 && index >= 0 && !acs_frame(f, defs, index) &&
          !ab_const(f, defs, index, &tmp)) {
        if (ins_n + 1 > ins_cap) {
          size_t nc = ins_cap ? ins_cap * 2 : 16;
          ab_insert_t *nd = realloc(ins, nc * sizeof(*nd));
          if (!nd) {
            ok = false;
            break;
          }
          ins = nd, ins_cap = nc;
        }
        nyr_inst_t s = *td;
        s.dst = f->next_value++;
        s.c = s.d = s.e = s.f = -1;
        s.extra_args = NULL;
        s.extra_args_len = 0;
        s.arg_sizes = NULL;
        s.phi_incoming = NULL;
        s.phi_incoming_len = 0;
        s.debug = in->debug;
        nyr_clear_derived_facts(&s);
        ins[ins_n++] = (ab_insert_t){i, s};
        f->data[i].a = s.dst;
        continue;
      }
    }
    if (base < 0 || c > INT32_MAX || c < INT32_MIN ||
        acs_frame(f, defs, base))
      continue;
    /*
     * The first access right after the add already folds; split the rest.
     */
    if ((size_t)defs[t] + 1 == i)
      continue;
    if (ins_n + 2 > ins_cap) {
      size_t nc = ins_cap ? ins_cap * 2 : 16;
      ab_insert_t *nd = realloc(ins, nc * sizeof(*nd));
      if (!nd) {
        ok = false;
        break;
      }
      ins = nd, ins_cap = nc;
    }
    nyr_inst_t k = {.op = NYIR_CONST_I64,
                    .dst = f->next_value++,
                    .a = -1, .b = -1, .c = -1, .d = -1, .e = -1, .f = -1,
                    .imm = c,
                    .debug = in->debug};
    k.effects = nyr_inst_effects(&k);
    nyr_inst_t s = *td;
    s.dst = f->next_value++;
    s.a = base;
    s.b = k.dst;
    s.c = s.d = s.e = s.f = -1;
    s.extra_args = NULL;
    s.extra_args_len = 0;
    s.arg_sizes = NULL;
    s.phi_incoming = NULL;
    s.phi_incoming_len = 0;
    nyr_clear_derived_facts(&s);
    ins[ins_n++] = (ab_insert_t){i, k};
    ins[ins_n++] = (ab_insert_t){i, s};
    f->data[i].a = s.dst;
  }
  if (ok && ins_n) {
    /*
     * Stable sort by position, descending; pairs for one position keep
     * their order (const, add).
     */
    for (size_t i = 1; i < ins_n; ++i) {
      ab_insert_t t = ins[i];
      size_t j = i;
      while (j > 0 && ins[j - 1].at < t.at) {
        ins[j] = ins[j - 1];
        --j;
      }
      ins[j] = t;
    }
    if (!nir_ensure_inst_space(f, ins_n)) {
      ok = false;
    } else {
      /*
       * Walk groups from the highest position; within a group insert the
       * last entry first so the final order is const, add, access.
       */
      for (size_t g = 0; g < ins_n;) {
        size_t e = g;
        while (e < ins_n && ins[e].at == ins[g].at)
          ++e;
        size_t at = ins[g].at, cnt = e - g;
        memmove(&f->data[at + cnt], &f->data[at],
                (f->len - at) * sizeof(*f->data));
        for (size_t q = 0; q < cnt; ++q)
          f->data[at + q] = ins[g + q].inst;
        f->len += cnt;
        g = e;
      }
    }
  }
  if (cfg_ok)
    nyr_cfg_free(&cfg);
  free(ins);
  free(uses);
  free(addr_uses);
  free(defs);
  return ok;
}

/*
 * Late compare sinking. A select whose condition was computed several
 * instructions earlier makes the encoder materialize the flag (setcc,
 * movzx) and re-test it (test, cmov). Move a single-use pure compare to
 * sit right before its select in the same block so the flags are live at
 * the cmov. Operands are SSA values already defined above the compare, so
 * moving it down never reads a value early. Measured: omnetpp 7.65 -> 6.80
 * ms, statemate's flattened select chain 1.44 -> 1.30 ms, no fixture slower.
 * NYTRIX_NO_CMP_SINK=1 (or NYTRIX_CMP_SINK=0) disables it.
 */
bool nyr_cmp_sink_to_select(nyr_func_t *f) {
  static int enabled = -1;
  if (enabled < 0) {
    const char *off = getenv("NYTRIX_NO_CMP_SINK");
    const char *env = getenv("NYTRIX_CMP_SINK");
    enabled = !(off && *off && strcmp(off, "0") != 0) &&
              !(env && strcmp(env, "0") == 0);
  }
  if (!enabled || !f || f->next_value <= 0 || f->len < 4)
    return true;
  size_t nv = (size_t)f->next_value;
  uint32_t *uses = calloc(nv, sizeof(*uses));
  int *defs = nyr_build_defs(f);
  nyr_cfg_t cfg = {0};
  bool ok = uses && defs && nyr_cfg_build(f, &cfg);
  if (!ok) {
    free(uses);
    free(defs);
    return uses && defs ? true : false;
  }
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    const int ops[6] = {in->a, in->b, in->c, in->d, in->e, in->f};
    for (int s = 0; s < 6; ++s)
      if (ops[s] >= 0 && (size_t)ops[s] < nv)
        uses[ops[s]]++;
    for (size_t k = 0; k < in->extra_args_len; ++k)
      if (in->extra_args[k] >= 0 && (size_t)in->extra_args[k] < nv)
        uses[in->extra_args[k]] += 2;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].value >= 0 &&
          (size_t)in->phi_incoming[k].value < nv)
        uses[in->phi_incoming[k].value] += 2;
  }
  /*
   * Walk backwards so moving one compare down never shifts a select that is
   * still to be visited.
   */
  for (size_t i = f->len; i-- > 0;) {
    const nyr_inst_t *sel = &f->data[i];
    if (sel->op != NYIR_SELECT_I64 || sel->a < 0 || (size_t)sel->a >= nv ||
        uses[sel->a] != 1 || defs[sel->a] < 0)
      continue;
    size_t c = (size_t)defs[sel->a];
    if (c + 1 >= i || f->data[c].op != NYIR_CMP_I64 ||
        f->data[c].dst != sel->a ||
        cfg.inst_block[c] != cfg.inst_block[i] || f->data[c].symbol ||
        f->data[c].extra_args_len || nyr_effective_effects(&f->data[c]) ||
        (f->data[c].flags & NYIR_INST_F_CONSTANT_TIME))
      continue;
    nyr_inst_t moved = f->data[c];
    memmove(&f->data[c], &f->data[c + 1], (i - 1 - c) * sizeof(*f->data));
    f->data[i - 1] = moved;
    /*
     * All moved instructions are in one block; its CFG and position-to-
     * block map are unchanged. Repair only the affected definition slots.
     */
    for (size_t k = c; k < i; ++k) {
      int v = f->data[k].dst;
      if (v >= 0 && (size_t)v < nv) defs[v] = (int)k;
    }
  }
  nyr_cfg_free(&cfg);
  free(uses);
  free(defs);
  return true;
}

bool nyr_addr_const_sink(nyr_func_t *f) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_ADDR_CONST_SINK");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  if (disabled || !f || f->next_value <= 0 || f->len < 4)
    return true;
  bool ok = true;
  /*
   * Each rewrite may hoist one instruction, so rebuild the maps after it.
   * Bound the work: real bodies need a handful of rewrites.
   */
  for (int round = 0; ok && round < 256; ++round) {
    int *defs = nyr_build_defs(f);
    if (!defs)
      return false;
    nyr_cfg_t cfg = {0};
    if (!nyr_cfg_build(f, &cfg)) {
      free(defs);
      return ok;
    }
    bool changed = false;
    for (size_t i = 0; i < f->len && !changed; ++i) {
      nyr_inst_t *t = &f->data[i];
      if (t->op != NYIR_ADD_I64 || t->dst < 0 || t->a < 0 || t->b < 0 ||
          t->a >= f->next_value || t->b >= f->next_value)
        continue;
      for (int side = 0; side < 2 && !changed; ++side) {
        int p = side ? t->b : t->a;
        int x = side ? t->a : t->b;
        int64_t tmp = 0;
        if (defs[p] < 0 || ab_const(f, defs, x, &tmp))
          continue;
        const nyr_inst_t *pd = &f->data[defs[p]];
        if (pd->op != NYIR_ADD_I64 || pd->a < 0 || pd->b < 0)
          continue;
        int q = -1, cv = -1;
        int64_t c = 0;
        if (ab_const(f, defs, pd->b, &c) && !ab_const(f, defs, pd->a, &tmp))
          q = pd->a, cv = pd->b;
        else if (ab_const(f, defs, pd->a, &c) &&
                 !ab_const(f, defs, pd->b, &tmp))
          q = pd->b, cv = pd->a;
        if (q < 0 || q == x || c == 0 || c > INT32_MAX || c < INT32_MIN)
          continue;
        /*
         * Only a hoisted `Q + C` (a per-chunk base computed outside t's
         * block) costs a register. An in-block `i + 1` already folds into a
         * [base + index] access; splitting it off forced the shared sum
         * into a register (string/knucleotide +25% time).
         */
        if (cfg.inst_block[defs[p]] == cfg.inst_block[i])
          continue;
        /*
         * A frame base already addresses as [rbp + x + slot + C]; splitting
         * the constant off would only force the frame address into a
         * register.
         */
        if (acs_frame(f, defs, q) && i + 1 < f->len &&
            acs_mem_addr_user(&f->data[i + 1], t->dst))
          continue;
        /*
         * E may sit before t where its block dominates t, or after t where
         * t's block dominates it. In the second case it moves up to sit
         * right before t: its operands Q and x both reach t (x is t's
         * operand; Q is P's, and P reaches t), and every use of E is
         * dominated by E's old block, hence by t.
         */
        size_t blk = cfg.inst_block[i];
        size_t e_at = SIZE_MAX;
        for (size_t j = 0; j < f->len; ++j) {
          if (j == i || !acs_add_of(&f->data[j], q, x))
            continue;
          size_t eb = cfg.inst_block[j];
          bool usable = eb == blk ||
                        (j < i ? nyr_cfg_dominates(&cfg, eb, blk)
                               : nyr_cfg_dominates(&cfg, blk, eb));
          if (usable) {
            e_at = j;
            break;
          }
        }
        if (e_at == SIZE_MAX)
          continue;
        if (e_at > i) {
          nyr_inst_t moved = f->data[e_at];
          memmove(&f->data[i + 1], &f->data[i], (e_at - i) * sizeof(*f->data));
          f->data[i] = moved;
          t = &f->data[i + 1];
        }
        int e_dst = f->data[e_at > i ? i : e_at].dst;
        t->a = e_dst;
        t->b = cv;
        nyr_clear_derived_facts(t);
        changed = true;
      }
    }
    nyr_cfg_free(&cfg);
    free(defs);
    if (!changed)
      break;
  }
  return ok;
}
