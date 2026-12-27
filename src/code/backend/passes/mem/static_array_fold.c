/*
 * Static-array load fold: a literal list whose elements are all constants is
 * interned as a read-only `.Lnyarr.N` table, and each use site receives a
 * private copy:
 *
 *   h = call rt_tbuf_register_static_handle(sym .Lnyarr.N)
 *   p = call rt_tbuf_clone_raw(h)
 *   ...   x = ld.i64 (p + 8*k)
 *
 * When the copy never escapes and is never written, every load of it at a
 * constant offset reads a compile-time-known word.  Such a load becomes that
 * constant, which is what lets the loop passes that expose constant offsets
 * (periodic unroll, full unroll) collapse the arithmetic fed by the table.
 * A copy left without any load afterwards is dropped with its handle.
 *
 * Only 8-byte-stride tables are folded (scalar lists).  A 24-byte-stride
 * table holds payload-relative string descriptors that are not link-time
 * constants.
 *
 * References:
 *  Muchnick — Advanced Compiler Design and Implementation, Ch.12 §12.3:
 *   constant propagation through memory of read-only aggregates.
 */
#include "code/backend/core/internal.h"
#include "code/backend/passes/util.h"
#include <stdlib.h>
#include <string.h>

/*
 * tbuf data pointer minus RT_NATIVE_TBUF_HEADER (32) plus hdr[1].
 */
#define SAF_HDR_COUNT_OFF (-24)

static bool saf_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_STATIC_ARRAY_FOLD");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  return disabled != 0;
}

static bool saf_noclone_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_STATIC_ARRAY_NOCLONE");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  return disabled != 0;
}

static bool saf_direct_disabled(void) {
  static int disabled = -1;
  if (disabled < 0) {
    const char *env = getenv("NYTRIX_NO_STATIC_ARRAY_DIRECT");
    disabled = env && *env && strcmp(env, "0") != 0;
  }
  return disabled != 0;
}

static bool saf_is_readonly_tbuf_call(const nyr_inst_t *in) {
  if (!in || in->op != NYIR_CALL || !in->symbol)
    return false;
  const char *s = in->symbol;
  return strcmp(s, "rt_tbuf_index_read_raw") == 0 ||
         strcmp(s, "rt_tbuf_index_any_raw") == 0 ||
         strcmp(s, "rt_tbuf_index_any_f64") == 0 ||
         strcmp(s, "rt_tbuf_index_f64") == 0 ||
         strcmp(s, "rt_tbuf_get") == 0 ||
         strcmp(s, "rt_tbuf_get_raw") == 0 ||
         strncmp(s, "rt_tbuf_get_", 12) == 0 ||
         strcmp(s, "rt_value_get_f64") == 0 ||
         strncmp(s, "rt_value_get_", 13) == 0 ||
         strcmp(s, "rt_tbuf_len_raw") == 0 ||
         strcmp(s, "rt_tbuf_count") == 0 ||
         strcmp(s, "rt_magic_tbuf_elem_size") == 0 ||
         strcmp(s, "rt_is_list") == 0 ||
         strcmp(s, "rt_len") == 0 ||
         strcmp(s, "rt_len_strict") == 0 ||
         strcmp(s, "rt_list_len") == 0 ||
         strcmp(s, "rt_tbuf_tag") == 0 ||
         strcmp(s, "rt_tbuf_contains") == 0 ||
         strcmp(s, "rt_tbuf_contains_raw") == 0 ||
         strcmp(s, "rt_value_tag") == 0 ||
         strcmp(s, "rt_native_has_tag") == 0 ||
         strcmp(s, "rt_any_to_i64") == 0 ||
         strcmp(s, "rt_any_to_f64") == 0;
}

static bool saf_plain_i64_load(const nyr_inst_t *in) {
  return in->op == NYIR_LOAD_I64 &&
         !(in->flags & (NYIR_INST_F_MEM_BYTE | NYIR_INST_F_MEM_I32 |
                        NYIR_INST_F_MEM_U16 | NYIR_INST_F_MEM_VOLATILE));
}

static bool saf_is_sym_call(const nyr_inst_t *in, const char *name) {
  return in->op == NYIR_CALL && in->symbol && strcmp(in->symbol, name) == 0;
}

/*
 * The `.Lnyarr` table behind a clone call or a direct static handle
 * registration, or NULL when it is not a read-only static scalar table.
 */
static const nyr_array_elem_t *saf_table_of_root(const nyr_func_t *f,
                                                 const int *defs,
                                                 const nyr_inst_t *inst,
                                                 size_t *count,
                                                 bool *is_clone) {
  const nyr_inst_t *reg = NULL;
  if (saf_is_sym_call(inst, "rt_tbuf_clone_raw")) {
    int h = nyr_strip_copy_chain(f, defs, inst->a, 16);
    reg = nyr_value_def(f, defs, h);
    if (!reg || !saf_is_sym_call(reg, "rt_tbuf_register_static_handle"))
      return NULL;
    if (is_clone)
      *is_clone = true;
  } else if (saf_is_sym_call(inst, "rt_tbuf_register_static_handle")) {
    reg = inst;
    if (is_clone)
      *is_clone = false;
  } else {
    return NULL;
  }
  int s = nyr_strip_copy_chain(f, defs, reg->a, 16);
  const nyr_inst_t *sym = nyr_value_def(f, defs, s);
  if (!sym || sym->op != NYIR_ADDR_SYMBOL || !sym->symbol ||
      strncmp(sym->symbol, ".Lnyarr.", 8) != 0)
    return NULL;
  const nyr_array_elem_t *elems = NULL;
  size_t n = 0, stride = 0;
  if (!nyr_arraytab_get(sym->symbol, &elems, &n, &stride) || stride != 8 ||
      !elems || n == 0)
    return NULL;
  *count = n;
  return elems;
}

/*
 * A PHI whose every incoming value is one value (or the PHI itself) is that
 * value; returns it, or -1.
 */
static int saf_phi_unique(const nyr_func_t *f, const int *defs,
                          const nyr_inst_t *phi) {
  int uniq = -1;
  for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
    int v = nyr_strip_copy_chain(f, defs, phi->phi_incoming[k].value, 16);
    if (v == phi->dst)
      continue;
    if (uniq >= 0 && uniq != v)
      return -1;
    uniq = v;
  }
  return uniq;
}

/*
 * Values provably equal to `root`: copies of it and loop-carried PHIs whose
 * every incoming value is such a value (or the PHI itself).  Computed as a
 * greatest fixed point so cyclic PHI/copy webs are accepted.
 */
static bool *saf_equal_values(const nyr_func_t *f, const int *defs, int root) {
  bool *eq = calloc((size_t)f->next_value, sizeof(*eq));
  if (!eq)
    return NULL;
  eq[root] = true;
  /*
   * Candidates: any copy/phi that mentions an equal value.
   */
  bool changed = true;
  while (changed) {
    changed = false;
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->dst < 0 || in->dst >= f->next_value || eq[in->dst])
        continue;
      if (in->op == NYIR_COPY && in->a >= 0 && in->a < f->next_value &&
          eq[in->a]) {
        eq[in->dst] = changed = true;
      } else if (in->op == NYIR_PHI) {
        for (size_t k = 0; k < in->phi_incoming_len; ++k) {
          int v = in->phi_incoming[k].value;
          if (v >= 0 && v < f->next_value && eq[v]) {
            eq[in->dst] = changed = true;
            break;
          }
        }
      }
    }
  }
  /*
   * Retract candidates that merge anything else.
   */
  changed = true;
  while (changed) {
    changed = false;
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->dst < 0 || in->dst >= f->next_value || !eq[in->dst] ||
          in->dst == root)
        continue;
      bool good = true;
      if (in->op == NYIR_COPY) {
        good = in->a >= 0 && in->a < f->next_value && eq[in->a];
      } else if (in->op == NYIR_PHI) {
        for (size_t k = 0; k < in->phi_incoming_len && good; ++k) {
          int v = in->phi_incoming[k].value;
          good = v == in->dst || (v >= 0 && v < f->next_value && eq[v]);
        }
      } else {
        good = false;
      }
      if (!good) {
        eq[in->dst] = false;
        changed = true;
      }
    }
  }
  (void)defs;
  return eq;
}

static bool saf_uses(const nyr_inst_t *in, int next_value, const bool *set,
                     bool *in_a, bool *elsewhere) {
  *in_a = false;
  *elsewhere = false;
  int ops[] = {in->a, in->b, in->c, in->d, in->e, in->f};
  for (size_t k = 0; k < 6; ++k) {
    if (ops[k] < 0 || ops[k] >= next_value || !set[ops[k]])
      continue;
    if (k == 0)
      *in_a = true;
    else
      *elsewhere = true;
  }
  for (size_t k = 0; k < in->extra_args_len; ++k)
    if (in->extra_args[k] >= 0 && in->extra_args[k] < next_value &&
        set[in->extra_args[k]])
      *elsewhere = true;
  for (size_t k = 0; k < in->phi_incoming_len; ++k)
    if (in->phi_incoming[k].value >= 0 &&
        in->phi_incoming[k].value < next_value &&
        set[in->phi_incoming[k].value])
      *elsewhere = true;
  return *in_a || *elsewhere;
}

/*
 * root + constant offset, through copies and constant adds.
 */
static bool saf_flatten(const nyr_func_t *f, const int *defs, const bool *set,
                        const bool *eq, int root, int v, int64_t *off,
                        unsigned depth) {
  if (depth > 12)
    return false;
  v = nyr_strip_copy_chain(f, defs, v, 16);
  if (v == root || (v >= 0 && v < f->next_value && eq[v])) {
    *off = 0;
    return true;
  }
  if (v < 0 || v >= f->next_value || !set[v])
    return false;
  const nyr_inst_t *def = nyr_value_def(f, defs, v);
  if (def && def->op == NYIR_PHI) {
    int u = saf_phi_unique(f, defs, def);
    return u >= 0 && saf_flatten(f, defs, set, eq, root, u, off, depth + 1);
  }
  if (!def || def->op != NYIR_ADD_I64)
    return false;
  int64_t k = 0, base = 0;
  int ba = nyr_strip_copy_chain(f, defs, def->a, 16);
  int bb = nyr_strip_copy_chain(f, defs, def->b, 16);
  int var = -1;
  if (nyr_const_i64(f, defs, bb, &k) && ba >= 0 && ba < f->next_value &&
      set[ba])
    var = ba;
  else if (nyr_const_i64(f, defs, ba, &k) && bb >= 0 && bb < f->next_value &&
           set[bb])
    var = bb;
  if (var < 0 || !saf_flatten(f, defs, set, eq, root, var, &base, depth + 1))
    return false;
  return !__builtin_add_overflow(base, k, off);
}

static bool saf_fold_root(nyr_func_t *f, const int *defs, size_t root_idx,
                          const nyr_array_elem_t *elems, size_t count,
                          bool is_clone) {
  const int root = f->data[root_idx].dst;
  if (root < 0 || root >= f->next_value)
    return false;
  bool *set = calloc((size_t)f->next_value, sizeof(*set));
  if (!set)
    return false;
  bool *eq = saf_equal_values(f, defs, root);
  if (!eq) {
    free(set);
    return false;
  }
  for (int v = 0; v < f->next_value; ++v)
    if (eq[v])
      set[v] = true;
  const bool allow_direct = !saf_direct_disabled();
  /*
   * Grow the set of values derived from the copy; every other use disqualifies
   * it (stores, mutating calls, returns and escaping phis all let the table
   * escape or be written).
   */
  bool grew = true;
  bool ok = true;
  while (grew && ok) {
    grew = false;
    for (size_t i = 0; i < f->len && ok; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_NOP || i == root_idx ||
          (in->dst >= 0 && in->dst < f->next_value && eq[in->dst]))
        continue;
      bool in_a = false, elsewhere = false;
      if (!saf_uses(in, f->next_value, set, &in_a, &elsewhere))
        continue;
      if (in->op == NYIR_COPY && in->a >= 0 && set[in->a] && !elsewhere) {
        if (in->dst >= 0 && in->dst < f->next_value && !set[in->dst]) {
          set[in->dst] = true;
          grew = true;
        }
      } else if (in->op == NYIR_PHI) {
        int u = saf_phi_unique(f, defs, in);
        if (u < 0 || u >= f->next_value || !set[u]) {
          ok = false;
        } else if (in->dst >= 0 && in->dst < f->next_value && !set[in->dst]) {
          set[in->dst] = true;
          grew = true;
        }
      } else if (in->op == NYIR_ADD_I64) {
        /*
         * Either operand may be the table; the other must not be.
         */
        bool a_in = in->a >= 0 && in->a < f->next_value && set[in->a];
        bool b_in = in->b >= 0 && in->b < f->next_value && set[in->b];
        if (a_in && b_in) {
          ok = false;
        } else if (in->dst >= 0 && in->dst < f->next_value && !set[in->dst]) {
          set[in->dst] = true;
          grew = true;
        }
      } else if (saf_plain_i64_load(in)) {
        if (elsewhere || !in_a) {
          ok = false;
        }
      } else if (allow_direct &&
                 saf_is_sym_call(in, "rt_tbuf_direct_elem8_ptr_raw") && in_a &&
                 !elsewhere && in->a >= 0 && in->a < f->next_value &&
                 eq[in->a]) {
        if (in->dst >= 0 && in->dst < f->next_value && !eq[in->dst]) {
          eq[in->dst] = true;
          set[in->dst] = true;
          grew = true;
        }
      } else if (allow_direct &&
                 (in->op == NYIR_BOUNDS_CHECK || in->op == NYIR_CMP_I64 ||
                  in->op == NYIR_BR_IF)) {
        continue;
      } else if (allow_direct && saf_is_readonly_tbuf_call(in) && in_a &&
                 !elsewhere && in->a >= 0 && in->a < f->next_value &&
                 eq[in->a]) {
        continue;
      } else {
        ok = false;
      }
    }
  }
  if (!ok) {
    free(eq);
    free(set);
    return false;
  }
  bool changed = false;
  bool remaining_load = false;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (allow_direct && saf_is_sym_call(in, "rt_tbuf_direct_elem8_ptr_raw") &&
        in->a >= 0 && in->a < f->next_value && eq[in->a]) {
      nir_make_copy(in, in->a);
      changed = true;
      continue;
    }
    if (allow_direct && !is_clone && in->op == NYIR_CMP_I64 &&
        (in->cmp == NYIR_CMP_EQ || in->cmp == NYIR_CMP_NE)) {
      int64_t rhs = 0, lhs = 0;
      bool a_eq = in->a >= 0 && in->a < f->next_value && eq[in->a];
      bool b_eq = in->b >= 0 && in->b < f->next_value && eq[in->b];
      if ((a_eq && nyr_const_i64(f, defs, in->b, &rhs) && rhs == 0) ||
          (b_eq && nyr_const_i64(f, defs, in->a, &lhs) && lhs == 0)) {
        nir_make_const(in, in->cmp == NYIR_CMP_NE ? 1 : 0);
        changed = true;
        continue;
      }
    }
    if (allow_direct &&
        (in->op == NYIR_BOUNDS_CHECK || in->op == NYIR_CMP_I64 ||
         in->op == NYIR_BR_IF || saf_is_readonly_tbuf_call(in))) {
      bool in_a = false, elsewhere = false;
      if (saf_uses(in, f->next_value, set, &in_a, &elsewhere))
        remaining_load = true;
      continue;
    }
    if (!saf_plain_i64_load(in) || in->a < 0 || in->a >= f->next_value ||
        !set[nyr_strip_copy_chain(f, defs, in->a, 16)])
      continue;
    int64_t off = 0;
    if (saf_flatten(f, defs, set, eq, root, in->a, &off, 0) && off >= 0 &&
        (off & 7) == 0 && (uint64_t)(off >> 3) < count) {
      nir_make_const(in, elems[off >> 3].value);
      changed = true;
    } else if (saf_flatten(f, defs, set, eq, root, in->a, &off, 0) &&
               off == SAF_HDR_COUNT_OFF) {
      /*
       * tbuf header element count: the clone is never resized (any call that
       * could append would have made the root escape), so the checked-index
       * guard `idx < count` sees the literal's length.
       */
      nir_make_const(in, (int64_t)count);
      changed = true;
    } else {
      remaining_load = true;
    }
  }
  if (changed && !remaining_load) {
    /*
     * Nothing reads the copy any more: retire the address arithmetic, the
     * clone and its registered handle (all are side-effect free).
     */
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *in = &f->data[i];
      if (in->dst >= 0 && in->dst < f->next_value && set[in->dst] &&
          i != root_idx && (in->op == NYIR_ADD_I64 || in->op == NYIR_COPY))
        nir_make_const(in, 0);
    }
    nyr_inst_t *reg = NULL;
    if (is_clone) {
      int h = nyr_strip_copy_chain(f, defs, f->data[root_idx].a, 16);
      reg = h >= 0 && h < f->next_value && defs[h] >= 0
                ? &f->data[(size_t)defs[h]]
                : NULL;
    }
    nir_make_const(&f->data[root_idx], 0);
    if (is_clone && reg &&
        saf_is_sym_call(reg, "rt_tbuf_register_static_handle")) {
      /*
       * The handle may feed another clone; only retire it when unique.
       */
      size_t users = 0;
      for (size_t i = 0; i < f->len; ++i) {
        const nyr_inst_t *u = &f->data[i];
        if (u->op == NYIR_NOP)
          continue;
        int ops[] = {u->a, u->b, u->c, u->d, u->e, u->f};
        for (size_t k = 0; k < 6; ++k)
          if (ops[k] == reg->dst)
            ++users;
        for (size_t k = 0; k < u->phi_incoming_len; ++k)
          if (u->phi_incoming[k].value == reg->dst)
            ++users;
        for (size_t k = 0; k < u->extra_args_len; ++k)
          if (u->extra_args[k] == reg->dst)
            ++users;
      }
      if (users == 0)
        nir_make_const(reg, 0);
    }
  }
  free(eq);
  free(set);
  return changed;
}

static bool saf_elide_readonly_clone(nyr_func_t *f, const int *defs,
                                     size_t clone_idx) {
  const nyr_inst_t *clone = &f->data[clone_idx];
  if (!saf_is_sym_call(clone, "rt_tbuf_clone_raw") || clone->dst < 0 ||
      clone->dst >= f->next_value)
    return false;
  int h = nyr_strip_copy_chain(f, defs, clone->a, 16);
  const nyr_inst_t *reg = nyr_value_def(f, defs, h);
  if (!reg || !saf_is_sym_call(reg, "rt_tbuf_register_static_handle"))
    return false;
  int s = nyr_strip_copy_chain(f, defs, reg->a, 16);
  const nyr_inst_t *sym = nyr_value_def(f, defs, s);
  if (!sym || sym->op != NYIR_ADDR_SYMBOL || !sym->symbol ||
      strncmp(sym->symbol, ".Lnyarr.", 8) != 0)
    return false;
  const nyr_array_elem_t *elems = NULL;
  size_t n = 0, stride = 0;
  if (!nyr_arraytab_get(sym->symbol, &elems, &n, &stride) ||
      (stride != 8 && stride != 24))
    return false;
  const int root = clone->dst;
  bool *set = calloc((size_t)f->next_value, sizeof(*set));
  if (!set)
    return false;
  bool *eq = saf_equal_values(f, defs, root);
  if (!eq) {
    free(set);
    return false;
  }
  for (int v = 0; v < f->next_value; ++v)
    if (eq[v])
      set[v] = true;
  size_t *free_sites = NULL;
  size_t free_count = 0, free_cap = 0;
  bool grew = true;
  bool ok = true;
  const bool allow_direct = stride == 8 && !saf_direct_disabled();
  while (grew && ok) {
    grew = false;
    free_count = 0;
    for (size_t i = 0; i < f->len && ok; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_NOP || i == clone_idx ||
          (in->dst >= 0 && in->dst < f->next_value && eq[in->dst]))
        continue;
      bool in_a = false, elsewhere = false;
      if (!saf_uses(in, f->next_value, set, &in_a, &elsewhere))
        continue;
      if (in->op == NYIR_COPY && in->a >= 0 && set[in->a] && !elsewhere) {
        if (in->dst >= 0 && in->dst < f->next_value && !set[in->dst]) {
          set[in->dst] = true;
          grew = true;
        }
      } else if (in->op == NYIR_PHI) {
        int u = saf_phi_unique(f, defs, in);
        if (u < 0 || u >= f->next_value || !set[u]) {
          ok = false;
        } else if (in->dst >= 0 && in->dst < f->next_value && !set[in->dst]) {
          set[in->dst] = true;
          grew = true;
        }
      } else if (in->op == NYIR_ADD_I64) {
        bool a_in = in->a >= 0 && in->a < f->next_value && set[in->a];
        bool b_in = in->b >= 0 && in->b < f->next_value && set[in->b];
        if (a_in && b_in) {
          ok = false;
        } else if (in->dst >= 0 && in->dst < f->next_value && !set[in->dst]) {
          set[in->dst] = true;
          grew = true;
        }
      } else if (in->op == NYIR_LOAD_I64) {
        if (elsewhere || !in_a)
          ok = false;
      } else if (allow_direct &&
                 saf_is_sym_call(in, "rt_tbuf_direct_elem8_ptr_raw") && in_a &&
                 !elsewhere && in->a >= 0 && in->a < f->next_value &&
                 eq[in->a]) {
        if (in->dst >= 0 && in->dst < f->next_value && !eq[in->dst]) {
          eq[in->dst] = true;
          set[in->dst] = true;
          grew = true;
        }
      } else if (in->op == NYIR_BOUNDS_CHECK || in->op == NYIR_CMP_I64 ||
                 in->op == NYIR_BR_IF) {
        /*
         * Read-only bounds/null/tag checks never mutate or escape the table.
         */
        continue;
      } else if ((saf_is_sym_call(in, "rt_free_local") ||
                  saf_is_sym_call(in, "rt_free_local_if_ne")) &&
                 in_a && !elsewhere && in->a >= 0 && in->a < f->next_value &&
                 eq[in->a]) {
        /*
         * Remember local-free sites so they become 0 when the clone is elided.
         */
        if (free_count == free_cap) {
          size_t ncap = free_cap ? free_cap * 2 : 4;
          size_t *grown = realloc(free_sites, ncap * sizeof(*grown));
          if (!grown) {
            ok = false;
          } else {
            free_sites = grown;
            free_cap = ncap;
          }
        }
        if (ok)
          free_sites[free_count++] = i;
      } else if (saf_is_readonly_tbuf_call(in)) {
        if (elsewhere || !in_a || !eq[in->a])
          ok = false;
      } else {
        ok = false;
      }
    }
  }
  free(eq);
  free(set);
  if (!ok) {
    free(free_sites);
    return false;
  }
  for (size_t k = 0; k < free_count; ++k)
    nir_make_const(&f->data[free_sites[k]], 0);
  free(free_sites);
  nyr_inst_t *mut_clone = &f->data[clone_idx];
  int handle_val = mut_clone->a;
  nir_make_const(mut_clone, 0);
  mut_clone->op = NYIR_COPY;
  mut_clone->a = handle_val;
  mut_clone->imm = 0;
  mut_clone->range = (nyr_range_t){0};
  return true;
}

bool nyr_static_array_fold_with_changes(nyr_func_t *f, bool *any_change) {
  if (any_change)
    *any_change = false;
  if (!f || !f->data || f->len == 0 ||
      (saf_disabled() && saf_noclone_disabled()) || nyr_arraytab_len == 0)
    return true;
  bool any = false;
  for (size_t i = 0; i < f->len && !any; ++i)
    any = saf_is_sym_call(&f->data[i], "rt_tbuf_clone_raw") ||
          saf_is_sym_call(&f->data[i], "rt_tbuf_register_static_handle");
  if (!any)
    return true;
  int *defs = nyr_build_defs(f);
  if (!defs)
    return true;
  bool rewrote = false;
  const bool do_fold = !saf_disabled();
  const bool do_noclone = !saf_noclone_disabled();
  for (size_t i = 0; i < f->len; ++i) {
    if (do_fold) {
      size_t count = 0;
      bool is_clone = false;
      const nyr_array_elem_t *elems =
          saf_table_of_root(f, defs, &f->data[i], &count, &is_clone);
      if (elems && saf_fold_root(f, defs, i, elems, count, is_clone)) {
        rewrote = true;
        if (f->data[i].op != NYIR_CALL)
          continue;
      }
    }
    if (do_noclone && saf_elide_readonly_clone(f, defs, i))
      rewrote = true;
  }
  free(defs);
  if (any_change)
    *any_change = rewrote;
  return true;
}

bool nyr_static_array_fold(nyr_func_t *f) {
  bool changed = false;
  return nyr_static_array_fold_with_changes(f, &changed);
}
