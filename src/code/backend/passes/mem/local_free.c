/*
 * Free lists that never leave the function that built them.
 *
 * A list made by a constructor call (rt_tbuf_new_raw) whose every use is a
 * borrow (a runtime call that declares the argument borrowed, a load or store
 * through the list's own address, a compare or branch) and that is never
 * stored, returned, passed to Ny code or captured, is dead after its last
 * use. This pass inserts rt_free_local_list there, so such a list no longer
 * waits for the frame collector.
 *
 * Placement is conservative. The free goes into one block B after the last
 * use, and only when every path from the constructor reaches B before any
 * loop back edge or return, every use lies on those paths, and B cannot run
 * again without the constructor running first. Merges are allowed only with
 * values that are not heap objects (rt_tag of a constant, constants); the
 * runtime ignores those. Runs after inlining, at -O2, next to temp_recycle.
 *
 * NYTRIX_NO_LOCAL_FREE=1 disables the pass; NYTRIX_TRACE_LOCAL_FREE=1 prints
 * each inserted free.
 */
#include "code/backend/core/nyr.h"
#include "code/backend/passes/util.h"
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int lf_env_flag(_Atomic int *cache, const char *name) {
  int v = atomic_load_explicit(cache, memory_order_relaxed);
  if (__builtin_expect(v < 0, 0)) {
    const char *e = getenv(name);
    v = (e && *e && strcmp(e, "0") != 0) ? 1 : 0;
    atomic_store_explicit(cache, v, memory_order_relaxed);
  }
  return v;
}

static bool lf_disabled(void) {
  static _Atomic int c = -1;
  return lf_env_flag(&c, "NYTRIX_NO_LOCAL_FREE") != 0;
}

static bool lf_trace(void) {
  static _Atomic int c = -1;
  return lf_env_flag(&c, "NYTRIX_TRACE_LOCAL_FREE") != 0;
}

struct nyr_local_free_ctx {
  /*
   * Sorted names of functions that return a fresh list (or no heap
   * object) on every path. Borrowed from the caller's name table.
   */
  const char **fresh;
  size_t nfresh;
  /*
   * Program functions that never keep some arguments past the call:
   * sorted by name, bit k of mask = argument k is only borrowed.
   */
  struct lf_borrow {
    const char *name;
    uint64_t mask;
  } *borrow;
  size_t nborrow;
  /*
   * Program functions that never keep some arguments past the call except by
   * possibly returning them: bit k = argument k is borrowed or passed through.
   */
  struct lf_borrow *passthrough;
  size_t npassthrough;
};

static bool lf_returns_fresh_str(const nyr_func_t *f,
                                 const nyr_local_free_ctx_t *ctx);

/*
 * Context of the function being analyzed, for borrowing-callee lookups.
 */
static _Thread_local const nyr_local_free_ctx_t *lf_cur_ctx;

/*
 * Facts of functions outside the analysed set (a live-reload build analyses
 * part of a program; the rest keeps the facts its live code was built with).
 * Consulted only for names the set does not hold.
 */
static nyr_local_free_external_fn lf_external;

void nyr_local_free_set_external(nyr_local_free_external_fn fn) {
  lf_external = fn;
}

static bool lf_external_facts(const char *sym, bool *fresh, uint64_t *borrow,
                              uint64_t *passthrough) {
  bool f = false;
  uint64_t b = 0, p = 0;
  if (!lf_external || !sym || !lf_external(sym, &f, &b, &p))
    return false;
  if (fresh)
    *fresh = f;
  if (borrow)
    *borrow = b;
  if (passthrough)
    *passthrough = p;
  return true;
}

static int lf_borrow_cmp(const void *a, const void *b) {
  return strcmp(((const struct lf_borrow *)a)->name,
                ((const struct lf_borrow *)b)->name);
}

static uint64_t lf_borrow_mask(const char *sym) {
  const nyr_local_free_ctx_t *ctx = lf_cur_ctx;
  if (!ctx || !sym)
    return 0;
  if (!ctx->nborrow) {
    uint64_t ext = 0;
    return lf_external_facts(sym, NULL, &ext, NULL) ? ext : 0;
  }
  struct lf_borrow key = {sym, 0};
  const struct lf_borrow *hit = bsearch(&key, ctx->borrow, ctx->nborrow,
                                        sizeof(key), lf_borrow_cmp);
  uint64_t ext = 0;
  if (!hit && lf_external_facts(sym, NULL, &ext, NULL))
    return ext;
  return hit ? hit->mask : 0;
}

static uint64_t lf_passthrough_mask(const char *sym) {
  static _Atomic int no_pt = -1;
  if (lf_env_flag(&no_pt, "NYTRIX_NO_LOCAL_FREE_PASSTHROUGH"))
    return 0;
  const nyr_local_free_ctx_t *ctx = lf_cur_ctx;
  if (!ctx || !sym)
    return 0;
  const struct lf_borrow *hit = NULL;
  if (ctx->npassthrough) {
    struct lf_borrow key = {sym, 0};
    hit = bsearch(&key, ctx->passthrough, ctx->npassthrough, sizeof(key),
                  lf_borrow_cmp);
  }
  uint64_t ext = 0;
  if (!hit && lf_external_facts(sym, NULL, NULL, &ext))
    return ext;
  return hit ? hit->mask : 0;
}

static int lf_name_cmp(const void *a, const void *b) {
  return strcmp(*(const char *const *)a, *(const char *const *)b);
}

static bool lf_fresh_fn(const nyr_local_free_ctx_t *ctx, const char *sym) {
  if (!ctx || !sym)
    return false;
  if (ctx->nfresh && bsearch(&sym, ctx->fresh, ctx->nfresh,
                             sizeof(const char *), lf_name_cmp) != NULL)
    return true;
  bool ext = false;
  return lf_external_facts(sym, &ext, NULL, NULL) && ext;
}

bool nyr_local_free_ctx_facts(const nyr_local_free_ctx_t *ctx,
                              const char *name, bool *fresh, uint64_t *borrow,
                              uint64_t *passthrough) {
  if (fresh)
    *fresh = false;
  if (borrow)
    *borrow = 0;
  if (passthrough)
    *passthrough = 0;
  if (!ctx || !name)
    return false;
  if (fresh && ctx->nfresh)
    *fresh = bsearch(&name, ctx->fresh, ctx->nfresh, sizeof(const char *),
                     lf_name_cmp) != NULL;
  struct lf_borrow key = {name, 0};
  const struct lf_borrow *hit =
      borrow && ctx->nborrow ? bsearch(&key, ctx->borrow, ctx->nborrow,
                                       sizeof(key), lf_borrow_cmp)
                             : NULL;
  if (hit)
    *borrow = hit->mask;
  hit = passthrough && ctx->npassthrough
            ? bsearch(&key, ctx->passthrough, ctx->npassthrough, sizeof(key),
                      lf_borrow_cmp)
            : NULL;
  if (hit)
    *passthrough = hit->mask;
  return true;
}

/*
 * Concatenation always allocates its result (never returns an operand);
 * the runtime frees only long, never-interned ones.
 */
static bool lf_is_str_producer(const char *sym) {
  static _Atomic int no_str = -1;
  return (strcmp(sym, "rt_cstr_concat") == 0 ||
          strcmp(sym, "rt_str_concat") == 0) &&
         !lf_env_flag(&no_str, "NYTRIX_NO_LOCAL_FREE_STR");
}

static bool lf_is_managed_producer(const char *sym) {
  static _Atomic int no_managed = -1;
  if (lf_env_flag(&no_managed, "NYTRIX_NO_LOCAL_FREE_MANAGED"))
    return false;
  return strcmp(sym, "rt_range_new_raw") == 0 ||
         strcmp(sym, "rt_range_new") == 0 ||
         strcmp(sym, "rt_bytes_new_raw") == 0 ||
         strcmp(sym, "rt_bytes_new") == 0 ||
         strcmp(sym, "rt_result_ok") == 0 ||
         strcmp(sym, "rt_result_err") == 0;
}

static bool lf_is_list_producer(const nyr_inst_t *in,
                                const nyr_local_free_ctx_t *ctx) {
  if (!in || in->op != NYIR_CALL || in->dst < 0 || !in->symbol ||
      (in->flags & NYIR_INST_F_INDIRECT))
    return false;
  return strcmp(in->symbol, "rt_tbuf_new_raw") == 0 ||
         strcmp(in->symbol, "rt_tbuf_clone_raw") == 0 ||
         strcmp(in->symbol, "rt_dict_new_raw") == 0 ||
         strcmp(in->symbol, "rt_dict_clone_raw") == 0 ||
         lf_is_managed_producer(in->symbol) ||
         lf_is_str_producer(in->symbol) || lf_fresh_fn(ctx, in->symbol);
}

static size_t lf_call_argc(const nyr_inst_t *in) {
  return in->imm > 0 ? (size_t)in->imm : 0;
}

static int lf_call_arg(const nyr_inst_t *in, size_t k) {
  switch (k) {
  case 0:
    return in->a;
  case 1:
    return in->b;
  case 2:
    return in->c;
  case 3:
    return in->d;
  case 4:
    return in->e;
  case 5:
    return in->f;
  default:
    return (in->extra_args && k - 6 < in->extra_args_len)
               ? in->extra_args[k - 6]
               : -1;
  }
}

/*
 * A value rt_free_local never releases: a constant, the tag of one, or a
 * string literal.
 */
static bool lf_non_heap(const nyr_func_t *f, const int *defs, int v) {
  if (v < 0 || v >= f->next_value || defs[v] < 0)
    return false;
  const nyr_inst_t *d = &f->data[defs[v]];
  if (d->op == NYIR_CONST_I64)
    return true;
  if (d->op == NYIR_COPY)
    return lf_non_heap(f, defs, d->a);
  if (d->op == NYIR_CALL && d->symbol && lf_call_argc(d) == 1 &&
      (strcmp(d->symbol, "rt_tag") == 0 ||
       strcmp(d->symbol, "rt_box_i64") == 0)) {
    int a = d->a;
    return a >= 0 && a < f->next_value && defs[a] >= 0 &&
           f->data[defs[a]].op == NYIR_CONST_I64;
  }
  /*
   * A string literal: shared, but never carries the concatenation mark, so
   * rt_free_local leaves it alone. Merging one with a list or string made
   * here is therefore harmless (`mut out = ""` then `out += x`).
   */
  if (d->op == NYIR_CALL && d->symbol && lf_call_argc(d) == 1 &&
      strcmp(d->symbol, "rt_cstr_to_str") == 0) {
    int a = d->a;
    return a >= 0 && a < f->next_value && defs[a] >= 0 &&
           f->data[defs[a]].op == NYIR_ADDR_SYMBOL;
  }
  return false;
}

static _Thread_local const nyr_inst_t *lf_reject_inst;
static _Thread_local const char *lf_reject_why;
#define LF_REJECT(in, why)                                                     \
  do {                                                                         \
    lf_reject_inst = (in);                                                     \
    lf_reject_why = (why);                                                     \
    return false;                                                              \
  } while (0)

/*
 * Runtime calls that take the container as their first argument and never
 * keep the container itself. Getters return an element or a fresh value,
 * never the container. Mutators may return the container (or a grown
 * replacement, or the stored value), so their result is tracked as a
 * possible alias and never used as the name to free. Matched by prefix.
 */
typedef enum { LF_RECV_NONE, LF_RECV_GETTER, LF_RECV_MUTATOR } lf_recv_t;

static lf_recv_t lf_receiver_call(const char *sym) {
  static const char *const GETTER[] = {
      "rt_tbuf_get",      "rt_tbuf_len",       "rt_tbuf_contains",
      "rt_tbuf_clone",    "rt_tbuf_index",     "rt_tbuf_data",
      "rt_value_get",     "rt_len",            "rt_contains",
      "rt_native_has_tag","rt_value_tag",
      "rt_dict_get",      "rt_dict_has",       "rt_dict_len",
      "rt_dict_keys",     "rt_dict_values",    "rt_dict_items",
      "rt_dict_clone",    "rt_native_dict_get","rt_native_dict_has",
      "rt_native_dict_len",
      "rt_bytes_get",     "rt_bytes_len",      "rt_bytes_index",
      "rt_bytes_data",    "rt_bytes_ptr",      "rt_bytes_slice",
      "rt_range_",        "rt_is_ok",          "rt_is_err",
      "rt_unwrap",        "rt_str_len",        "rt_cstr_len",
  };
  static const char *const MUTATOR[] = {
      "rt_tbuf_set",   "rt_tbuf_append",     "rt_tbuf_pop",
      "rt_tbuf_extend", "rt_append",
      "rt_value_set",  "rt_dict_set",        "rt_native_dict_set",
      "rt_dict_delete", "rt_dict_clear",     "rt_dict_reserve",
      "rt_bytes_set",  "rt_bytes_fill",      "rt_bytes_copy",
  };
  for (size_t i = 0; i < sizeof(GETTER) / sizeof(GETTER[0]); ++i)
    if (strncmp(sym, GETTER[i], strlen(GETTER[i])) == 0)
      return LF_RECV_GETTER;
  for (size_t i = 0; i < sizeof(MUTATOR) / sizeof(MUTATOR[0]); ++i)
    if (strncmp(sym, MUTATOR[i], strlen(MUTATOR[i])) == 0)
      return LF_RECV_MUTATOR;
  return LF_RECV_NONE;
}

/*
 * Getters whose third argument is a default they hand back unchanged when
 * the key is missing (and never store): `d.get(k, [])`. Their result may be
 * the list, so it is tracked, but it is never the name that gets freed.
 */
static bool lf_default_slot_call(const char *sym, size_t argc, size_t pos) {
  if (argc != 3 || pos != 2)
    return false;
  return strcmp(sym, "rt_dict_get_str_raw") == 0 ||
         strcmp(sym, "rt_dict_get_i64_str_raw") == 0 ||
         strcmp(sym, "rt_dict_get_raw") == 0 ||
         strcmp(sym, "rt_value_get_index_raw") == 0;
}

#define LF_MAX_VALS 64
#define LF_MAX_USES 256

typedef struct {
  int vals[LF_MAX_VALS];
  /*
   * exact[i]: vals[i] is certainly this list (or not a heap object). A value
   * that may be some other object as well is tracked for escapes only.
   */
  bool exact[LF_MAX_VALS];
  size_t nvals;
  size_t uses[LF_MAX_USES];
  size_t nuses;
} lf_set_t;

static int lf_val_index(const lf_set_t *s, int v) {
  for (size_t i = 0; i < s->nvals; ++i)
    if (s->vals[i] == v)
      return (int)i;
  return -1;
}

static bool lf_add_val(lf_set_t *s, int v, bool exact) {
  int i = lf_val_index(s, v);
  if (i >= 0) {
    s->exact[i] = s->exact[i] && exact;
    return true;
  }
  if (s->nvals >= LF_MAX_VALS)
    return false;
  s->exact[s->nvals] = exact;
  s->vals[s->nvals++] = v;
  return true;
}

static bool lf_add_use(lf_set_t *s, size_t ui) {
  for (size_t i = 0; i < s->nuses; ++i)
    if (s->uses[i] == ui)
      return true;
  if (s->nuses >= LF_MAX_USES)
    return false;
  s->uses[s->nuses++] = ui;
  return true;
}

/*
 * Address arithmetic `cur + x` (x is not the list) whose result, possibly
 * offset once more, only addresses loads and stores and is never stored.
 */
static bool lf_address_users_ok(const nyr_func_t *f, const nyr_use_def_t *ud,
                                int d, int depth, const lf_set_t *s_ro,
                                lf_set_t *s) {
  if (d < 0 || (size_t)d >= ud->value_count)
    return false;
  for (size_t k = ud->offsets[d]; k < ud->offsets[d + 1]; ++k) {
    const nyr_inst_t *u = &f->data[ud->users[k]];
    bool ok = (u->op == NYIR_LOAD_I64 && u->a == d && u->b != d) ||
              (u->op == NYIR_STORE_I64 && u->a == d && u->b != d &&
               u->c != d);
    if (!ok && depth > 0 && u->op == NYIR_ADD_I64 && u->dst >= 0 &&
        (u->a == d) != (u->b == d)) {
      int other = u->a == d ? u->b : u->a;
      ok = lf_val_index(s_ro, other) < 0 &&
           lf_address_users_ok(f, ud, u->dst, depth - 1, s_ro, s);
    }
    if (!ok || !lf_add_use(s, ud->users[k]))
      return false;
  }
  return true;
}

static bool lf_derived_address_ok(const nyr_func_t *f, const int *defs,
                                  const nyr_use_def_t *ud, const nyr_inst_t *in,
                                  int cur, lf_set_t *s) {
  (void)defs;
  if (in->op != NYIR_ADD_I64 || in->dst < 0)
    return false;
  if ((in->a == cur) == (in->b == cur))
    return false;
  int other = in->a == cur ? in->b : in->a;
  if (other < 0 || lf_val_index(s, other) >= 0)
    return false;
  return lf_address_users_ok(f, ud, in->dst, 1, s, s);
}

/*
 * Collect every alias of root and every use; false when any use may let the
 * list escape.
 * rt_* calls whose result is their receiver list or its grown replacement.
 */
static bool lf_is_growth(const char *sym) {
  return strncmp(sym, "rt_tbuf_append", 14) == 0 ||
         strncmp(sym, "rt_tbuf_extend", 14) == 0 || strcmp(sym, "rt_append") == 0;
}

/*
 * rt_* calls that hand their (single) operand back unchanged when it is
 * already a heap value: another name for the same object.
 */
static bool lf_is_alias_call(const char *sym) {
  return strcmp(sym, "rt_any_to_i64") == 0 ||
         strcmp(sym, "rt_untag_i64") == 0 || strcmp(sym, "rt_cstr_to_str") == 0;
}

/*
 * rt_* calls that read or copy every operand and keep none of them.
 */
static bool lf_is_reader_call(const char *sym) {
  return strcmp(sym, "rt_cstr_concat") == 0 ||
         strcmp(sym, "rt_str_concat") == 0 || strcmp(sym, "rt_any_eq") == 0 ||
         strcmp(sym, "rt_any_ne") == 0 || strcmp(sym, "rt_cstr_eq") == 0 ||
         strcmp(sym, "rt_str_eq") == 0 || strcmp(sym, "rt_str_cmp") == 0 ||
         strcmp(sym, "rt_cstr_cmp") == 0 || strcmp(sym, "rt_is_dict") == 0 ||
         strcmp(sym, "rt_is_list") == 0 || strcmp(sym, "rt_is_str") == 0 ||
         strcmp(sym, "rt_is_bytes") == 0 || strcmp(sym, "rt_len_strict") == 0 ||
         strcmp(sym, "rt_bytes_to_str") == 0 ||
         strcmp(sym, "rt_print_str_raw") == 0 ||
         strcmp(sym, "rt_print_cstr") == 0 ||
         strcmp(sym, "rt_print_value") == 0;
}

static bool lf_collect_roots(const nyr_func_t *f, const int *defs,
                             const nyr_use_def_t *ud, const int *roots,
                             size_t nroots, lf_set_t *s, bool allow_ret,
                             bool allow_ret_nonexact) {
  s->nvals = 0;
  s->nuses = 0;
  for (size_t r = 0; r < nroots; ++r)
    if (!lf_add_val(s, roots[r], true))
      return false;
  for (size_t qi = 0; qi < s->nvals; ++qi) {
    int cur = s->vals[qi];
    bool cur_exact = s->exact[qi];
    if (cur < 0 || (size_t)cur >= ud->value_count)
      return false;
    for (size_t k = ud->offsets[cur]; k < ud->offsets[cur + 1]; ++k) {
      size_t ui = ud->users[k];
      const nyr_inst_t *u = &f->data[ui];
      if (!lf_add_use(s, ui))
        return false;
      switch (u->op) {
      case NYIR_COPY:
        if (!lf_add_val(s, u->dst, cur_exact))
          return false;
        continue;
      case NYIR_PHI:
        /*
         * Inputs may be discovered later (a loop's latch value); checked
         * once collection is complete.
         */
        if (!lf_add_val(s, u->dst, cur_exact))
          return false;
        continue;
      case NYIR_LOAD_I64:
        if (u->a != cur || u->b == cur)
          LF_REJECT(u, "load operand");
        continue;
      case NYIR_STORE_I64:
        if (u->a != cur || u->b == cur || u->c == cur)
          LF_REJECT(u, "stored");
        continue;
      case NYIR_ADD_I64:
        if (!lf_derived_address_ok(f, defs, ud, u, cur, s))
          LF_REJECT(u, "address arithmetic");
        continue;
      case NYIR_CMP_I64:
      case NYIR_BR_IF:
        continue;
      case NYIR_RET:
        /*
         * Summary mode: returning the list itself makes the function a
         * producer. A value that may be another object never qualifies for
         * fresh-return summaries, but DOES qualify for passthrough summaries.
         */
        if (allow_ret && (cur_exact || allow_ret_nonexact) && u->a == cur)
          continue;
        LF_REJECT(u, "returned");
      case NYIR_CALL: {
        if (!(u->flags & NYIR_INST_F_INDIRECT) && u->symbol &&
            strncmp(u->symbol, "rt_", 3) != 0) {
          /*
           * A program function that only borrows these arguments: the
           * list outlives the call unchanged in ownership, and the result
           * is never the list (borrowed parameters are never returned).
           */
          uint64_t mask = lf_borrow_mask(u->symbol);
          size_t argc = lf_call_argc(u);
          bool ok = mask != 0 && argc <= 64;
          for (size_t a = 0; ok && a < argc; ++a)
            if (lf_call_arg(u, a) == cur && !(mask >> a & 1u))
              ok = false;
          if (ok)
            continue;
          /*
           * Passthrough callee: every slot carrying `cur` is either borrowed
           * or may only be returned unchanged (never stored or captured).
           * Track the call result as a possible alias (non-exact).
           */
          uint64_t pmask = lf_passthrough_mask(u->symbol);
          if (pmask != 0 && argc <= 64) {
            uint64_t both = mask | pmask;
            bool pok = true;
            for (size_t a = 0; pok && a < argc; ++a)
              if (lf_call_arg(u, a) == cur && !(both >> a & 1u))
                pok = false;
            if (pok) {
              if (u->dst >= 0 && !lf_add_val(s, u->dst, false))
                return false;
              continue;
            }
          }
        }
        if ((u->flags & NYIR_INST_F_INDIRECT) || !u->symbol ||
            strncmp(u->symbol, "rt_", 3) != 0)
          LF_REJECT(u, "call to non-runtime");
        size_t argc = lf_call_argc(u);
        /*
         * Decoders that hand a heap pointer back unchanged.
         */
        if (argc == 1 && u->a == cur && u->dst >= 0 &&
            lf_is_alias_call(u->symbol)) {
          if (!lf_add_val(s, u->dst, cur_exact))
            return false;
          continue;
        }
        /*
         * Copy or only read their operands, in any position; the result is
         * a new value (concatenation always allocates).
         */
        if (lf_is_reader_call(u->symbol))
          continue;
        bool seen = false;
        for (size_t a = 0; a < argc; ++a) {
          if (lf_call_arg(u, a) != cur)
            continue;
          seen = true;
          /*
           * Formal contracts say who owns a value, not whether the callee
           * keeps it: rt_tbuf_append_tagged "borrows" the item it stores.
           * Only the receiver slot of container accessors is trusted.
           */
          uint8_t c = nyr_call_arg_contract_get(u, a);
          if (lf_default_slot_call(u->symbol, argc, a) && u->dst >= 0) {
            if (!lf_add_val(s, u->dst, false))
              return false;
            continue;
          }
          lf_recv_t kind = a == 0 ? lf_receiver_call(u->symbol) : LF_RECV_NONE;
          if (kind == LF_RECV_NONE)
            LF_REJECT(u, "list passed in a non-receiver slot");
          /*
           * "returns-borrow" on a getter means the result is borrowed
           * from the container (an element), not the container: elements
           * outlive the free, so a getter result is not tracked.
           */
          (void)c;
          if (kind == LF_RECV_GETTER)
            continue;
          /*
           * Growth returns the same list or its grown replacement (the old
           * block forwards to it): another name for this list.
           */
          bool grows = lf_is_growth(u->symbol);
          if (u->dst >= 0 && !lf_add_val(s, u->dst, grows && cur_exact))
            return false;
          continue;
          LF_REJECT(u, "runtime arg not borrowed");
        }
        if (!seen)
          return false;
        continue;
      }
      default:
        LF_REJECT(u, "other op");
      }
    }
  }
  /*
   * Every merge input must be this list (or one of its names) or no heap
   * object; a merge is exact only when all its list inputs are.
   */
  for (bool changed = true; changed;) {
    changed = false;
    for (size_t i = 0; i < s->nvals; ++i) {
      int v = s->vals[i];
      if (v < 0 || v >= f->next_value || defs[v] < 0 ||
          f->data[defs[v]].op != NYIR_PHI)
        continue;
      const nyr_inst_t *phi = &f->data[defs[v]];
      bool ex = true;
      for (size_t p = 0; p < phi->phi_incoming_len; ++p) {
        int iv = phi->phi_incoming[p].value;
        if (lf_non_heap(f, defs, iv))
          continue;
        int vi = lf_val_index(s, iv);
        if (vi < 0)
          LF_REJECT(phi, "phi with heap input");
        ex = ex && s->exact[vi];
      }
      if (s->exact[i] != ex) {
        s->exact[i] = ex;
        changed = true;
      }
    }
    /*
     * Names derived from a merge inherit its exactness.
     */
    for (size_t i = 0; i < s->nvals; ++i) {
      int v = s->vals[i];
      if (v < 0 || v >= f->next_value || defs[v] < 0)
        continue;
      const nyr_inst_t *d = &f->data[defs[v]];
      int src = -1;
      if (d->op == NYIR_COPY)
        src = d->a;
      else if (d->op == NYIR_CALL && d->symbol && lf_call_argc(d) == 1 &&
               lf_is_alias_call(d->symbol))
        src = d->a;
      else if (d->op == NYIR_CALL && d->symbol && lf_is_growth(d->symbol))
        src = d->a;
      else
        continue;
      int si = lf_val_index(s, src);
      if (si >= 0 && s->exact[i] && !s->exact[si]) {
        s->exact[i] = false;
        changed = true;
      }
    }
  }
  return true;
}

static bool lf_collect(const nyr_func_t *f, const int *defs,
                       const nyr_use_def_t *ud, int root, lf_set_t *s,
                       bool allow_ret) {
  return lf_collect_roots(f, defs, ud, &root, 1, s, allow_ret, false);
}

static bool lf_collect_passthrough(const nyr_func_t *f, const int *defs,
                                   const nyr_use_def_t *ud, int root,
                                   lf_set_t *s) {
  return lf_collect_roots(f, defs, ud, &root, 1, s, true, true);
}

/*
 * Lists that meet in a merge (an inlined function's returns, `c ? [a] :
 * [b]`): when every heap input of the phi is a list made here, the lists are
 * one object for escape purposes and the merged name is freed. Returns the
 * number of roots, 0 when the merge does not qualify.
 */
static size_t lf_merge_roots(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             const int *defs, const nyr_inst_t *phi,
                             const nyr_local_free_ctx_t *ctx, int *roots,
                             size_t *blocks, size_t max) {
  size_t n = 0;
  for (size_t p = 0; p < phi->phi_incoming_len; ++p) {
    int v = phi->phi_incoming[p].value;
    if (lf_non_heap(f, defs, v))
      continue;
    for (unsigned hop = 0; hop < 16 && v >= 0 && v < f->next_value &&
                           defs[v] >= 0 && f->data[defs[v]].op == NYIR_COPY;
         ++hop)
      v = f->data[defs[v]].a;
    if (v < 0 || v >= f->next_value || defs[v] < 0)
      return 0;
    const nyr_inst_t *d = &f->data[defs[v]];
    if (!lf_is_list_producer(d, ctx) || !cfg->reachable ||
        !cfg->reachable[cfg->inst_block[defs[v]]])
      return 0;
    bool dup = false;
    for (size_t k = 0; k < n; ++k)
      dup |= roots[k] == v;
    if (dup)
      continue;
    if (n >= max)
      return 0;
    blocks[n] = cfg->inst_block[defs[v]];
    roots[n++] = v;
  }
  return n >= 2 ? n : 0;
}

/*
 * Nearest block dominating all of blocks[0..n).
 */
static bool lf_common_dominator(const nyr_cfg_t *cfg, const size_t *blocks,
                                size_t n, size_t *out) {
  if (!cfg->idom || n == 0)
    return false;
  size_t d = blocks[0];
  for (unsigned guard = 0; guard < 4096; ++guard) {
    bool all = true;
    for (size_t k = 0; k < n && all; ++k)
      all = nyr_cfg_dominates(cfg, d, blocks[k]);
    if (all) {
      *out = d;
      return true;
    }
    int up = cfg->idom[d];
    if (up < 0 || (size_t)up == d)
      return false;
    d = (size_t)up;
  }
  return false;
}

static bool lf_block_returns(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             size_t blk) {
  if (cfg->succ_offsets[blk] != cfg->succ_offsets[blk + 1])
    return false;
  (void)f;
  return true;
}

/*
 * Every path from P's end reaches B before a back edge or an exit. Marks the
 * blocks strictly between them in `between`.
 */
static bool lf_region(const nyr_func_t *f, const nyr_cfg_t *cfg, size_t P,
                      size_t B, bool *between, size_t *stack) {
  size_t nb = cfg->block_count;
  memset(between, 0, nb * sizeof(bool));
  size_t sp = 0;
  stack[sp++] = P;
  bool first = true;
  while (sp) {
    size_t u = stack[--sp];
    if (!first && lf_block_returns(f, cfg, u))
      return false;
    if (first && P != B && lf_block_returns(f, cfg, u))
      return false;
    first = false;
    for (size_t e = cfg->succ_offsets[u]; e < cfg->succ_offsets[u + 1]; ++e) {
      size_t v = cfg->succ_blocks[e];
      if (nyr_cfg_is_backedge(cfg, u, v)) {
        /*
         * A loop wholly after P (its header does not dominate P and was
         * already entered from P) runs between P and B; any other back edge
         * could run P or B again.
         */
        if (v == B || v == P || nyr_cfg_dominates(cfg, v, P) || !between[v])
          return false;
        continue;
      }
      if (v == B)
        continue;
      if (v == P)
        return false;
      if (!between[v]) {
        between[v] = true;
        if (sp >= nb)
          return false;
        stack[sp++] = v;
      }
    }
  }
  return true;
}

/*
 * Can B run again without passing P? 0: no. 1: yes, but only by entering B
 * from blocks outside the region (P and `between`). 2: a cycle through B
 * reaches the region without P; never safe.
 */
static int lf_reenters(const nyr_cfg_t *cfg, size_t P, size_t B,
                       const bool *between, bool *seen, size_t *stack) {
  size_t nb = cfg->block_count;
  memset(seen, 0, nb * sizeof(bool));
  size_t sp = 0;
  int result = 0;
  stack[sp++] = B;
  while (sp) {
    size_t u = stack[--sp];
    for (size_t e = cfg->succ_offsets[u]; e < cfg->succ_offsets[u + 1]; ++e) {
      size_t v = cfg->succ_blocks[e];
      if (v == B) {
        if (u == B || between[u])
          return 2;
        result = 1;
        continue;
      }
      if (v == P)
        continue;
      if (between[v])
        return 2;
      if (seen[v])
        continue;
      seen[v] = true;
      if (sp >= nb)
        return 2;
      stack[sp++] = v;
    }
  }
  return result;
}

/*
 * Every incoming value of phi from a predecessor outside the region is not a
 * heap object.
 */
static bool lf_phi_outside_inputs_non_heap(const nyr_func_t *f,
                                           const nyr_cfg_t *cfg,
                                           const int *defs,
                                           const nyr_inst_t *phi, size_t P,
                                           const bool *between) {
  for (size_t k = 0; k < phi->phi_incoming_len; ++k) {
    size_t pb = SIZE_MAX;
    if (!nyr_cfg_block_for_label(cfg, phi->phi_incoming[k].predecessor_label,
                                 &pb))
      return false;
    if (pb == P || between[pb])
      continue;
    if (!lf_non_heap(f, defs, phi->phi_incoming[k].value))
      return false;
  }
  return true;
}

typedef struct {
  size_t pos;
  int value;
  int keep;      /* valid iff has_keep: rt_free_local_if_ne(value, keep) */
  bool has_keep;
  nyr_debug_loc_t loc;
  bool str; /* a string web: rt_free_local_str */
} lf_edit_t;

static int lf_edit_cmp_desc(const void *pa, const void *pb) {
  const lf_edit_t *a = pa, *b = pb;
  return a->pos < b->pos ? 1 : (a->pos > b->pos ? -1 : 0);
}

static nyr_inst_t lf_make_free(nyr_func_t *f, int v, bool str, bool has_keep,
                               int keep) {
  nyr_inst_t in;
  memset(&in, 0, sizeof(in));
  in.op = NYIR_CALL;
  in.dst = f->next_value++;
  in.a = v;
  in.b = has_keep ? keep : -1;
  in.c = in.d = in.e = in.f = -1;
  in.imm = has_keep ? 2 : 1;
  in.flags = NYIR_INST_F_EXTERN | NYIR_INST_F_EFFECTS_KNOWN;
  in.effects =
      NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY;
  in.symbol = nyr_func_own_symbol_copy(
      f, has_keep ? "rt_free_local_if_ne"
                  : (str ? "rt_free_local_str" : "rt_free_local"));
  in.scalar_class = NYIR_SCALAR_I64_RAW;
  nyr_call_arg_contract_set(&in, 0, NYIR_ARG_CONTRACT_CONSUMES);
  if (has_keep)
    nyr_call_arg_contract_set(&in, 1, NYIR_ARG_CONTRACT_BORROWS);
  return in;
}

/*
 * Find B and the insertion point for one producer; false to skip it.
 */
static bool lf_place(const nyr_func_t *f, const nyr_cfg_t *cfg,
                     const int *defs, size_t ri, const lf_set_t *s,
                     bool *between, bool *seen, size_t *stack,
                     lf_edit_t *out) {
  size_t P = cfg->inst_block[ri];
  /*
   * Candidate B: the block of the last use on the forward order. Try each
   * use block (and P) and keep the first that satisfies every rule.
   */
  size_t cands[LF_MAX_USES + 1];
  size_t nc = 0;
  cands[nc++] = P;
  for (size_t i = 0; i < s->nuses; ++i) {
    size_t b = cfg->inst_block[s->uses[i]];
    bool dup = false;
    for (size_t j = 0; j < nc; ++j)
      if (cands[j] == b)
        dup = true;
    if (!dup)
      cands[nc++] = b;
  }
  /*
   * Joins after the uses (the block after an `if` that reads the list) have
   * no use of their own: add blocks reachable from P along forward edges,
   * nearest first.
   */
  for (size_t qi = 0; qi < nc && nc < LF_MAX_USES; ++qi) {
    size_t u = cands[qi];
    if (qi > 0 && u == P)
      continue;
    for (size_t e = cfg->succ_offsets[u];
         e < cfg->succ_offsets[u + 1] && nc < LF_MAX_USES; ++e) {
      size_t v = cfg->succ_blocks[e];
      if (nyr_cfg_is_backedge(cfg, u, v))
        continue;
      bool dup = false;
      for (size_t j = 0; j < nc; ++j)
        if (cands[j] == v)
          dup = true;
      if (!dup)
        cands[nc++] = v;
    }
  }
  for (size_t ci = 0; ci < nc; ++ci) {
    size_t B = cands[ci];
    size_t last = SIZE_MAX;
    bool ok = true;
    int reenter = 0;
    if (B == P) {
      /*
       * Every use in P, after the producer.
       */
      for (size_t i = 0; i < s->nuses && ok; ++i) {
        size_t ui = s->uses[i];
        if (cfg->inst_block[ui] != P || ui < ri)
          ok = false;
        else if (last == SIZE_MAX || ui > last)
          last = ui;
      }
      if (!ok)
        continue;
      if (last == SIZE_MAX)
        last = ri;
    } else {
      if (!lf_region(f, cfg, P, B, between, stack))
        continue;
      reenter = lf_reenters(cfg, P, B, between, seen, stack);
      if (reenter == 2)
        continue;
      for (size_t i = 0; i < s->nuses && ok; ++i) {
        size_t ui = s->uses[i];
        size_t ub = cfg->inst_block[ui];
        if (ub == B) {
          if (last == SIZE_MAX || ui > last)
            last = ui;
        } else if (ub == P) {
          if (ui < ri)
            ok = false;
        } else if (!between[ub]) {
          ok = false;
        }
      }
      if (!ok)
        continue;
      if (last == SIZE_MAX) {
        /*
         * No use in B: free at its head, after the phis.
         */
        last = cfg->block_start[B];
        while (last < cfg->block_end[B] &&
               (f->data[last].op == NYIR_PHI || f->data[last].op == NYIR_NOP ||
                f->data[last].op == NYIR_LABEL))
          ++last;
        if (last == cfg->block_start[B])
          last = SIZE_MAX;
        else
          --last;
      }
    }
    if (last == SIZE_MAX)
      continue;
    const nyr_inst_t *li = &f->data[last];
    if (li->op == NYIR_BR || li->op == NYIR_BR_IF || li->op == NYIR_RET)
      continue;
    /*
     * The value to free must be defined at the insertion point. Prefer
     * the newest version: a merge in B, else the exact value whose
     * definition every other candidate dominates (a grown list's latest
     * handle; the runtime then releases the older versions).
     */
    int fv = -1;
    size_t fv_block = 0, fv_index = 0;
    for (size_t i = 0; i < s->nvals; ++i) {
      int v = s->vals[i];
      if (!s->exact[i] || v < 0 || v >= f->next_value || defs[v] < 0)
        continue;
      size_t di = (size_t)defs[v];
      size_t db = cfg->inst_block[di];
      if (!(db == B ? di <= last : nyr_cfg_dominates(cfg, db, B)))
        continue;
      /*
       * Copies and pointer decoders rename a version; they are never a
       * newer one.
       */
      const nyr_inst_t *dv = &f->data[di];
      if (dv->op == NYIR_COPY ||
          (dv->op == NYIR_CALL && dv->symbol && lf_is_alias_call(dv->symbol)))
        continue;
      if (fv < 0) {
        fv = v;
        fv_block = db;
        fv_index = di;
        continue;
      }
      bool newer = db == fv_block ? di > fv_index
                                  : nyr_cfg_dominates(cfg, fv_block, db);
      if (newer) {
        fv = v;
        fv_block = db;
        fv_index = di;
      }
    }
    if (fv < 0)
      continue;
    /*
     * Without a merge in B, the producer's block must dominate B, so the
     * freed name is the list on every path.
     */
    if (B != P && f->data[defs[fv]].op != NYIR_PHI &&
        !nyr_cfg_dominates(cfg, P, B))
      continue;
    /*
     * Re-entry into B is safe only through a merge whose outside inputs are
     * never heap objects.
     */
    if (reenter) {
      const nyr_inst_t *phi = &f->data[defs[fv]];
      if (phi->op != NYIR_PHI ||
          !lf_phi_outside_inputs_non_heap(f, cfg, defs, phi, P, between))
        continue;
    }
    if (B != P && f->data[defs[fv]].op == NYIR_PHI &&
        !lf_phi_outside_inputs_non_heap(f, cfg, defs, &f->data[defs[fv]], P,
                                        between))
      continue;
    out->pos = last + 1;
    out->value = fv;
    return true;
  }
  return false;
}

/*
 * Fallback placement: free once at the end of every path leaving P's
 * forward region (a return, or a jump back to an enclosing loop), when no
 * single block lies on all of them. Every region block must be dominated by
 * P, every use must lie in the region, and the list never merges with
 * another value (no phi), so each path frees exactly the list it made. The
 * runtime follows growth forwarders from the produced name.
 */
static size_t lf_place_multi(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             size_t ri, const lf_set_t *s, bool *inr,
                             size_t *stack, lf_edit_t *out, size_t max) {
  size_t P = cfg->inst_block[ri];
  size_t nb = cfg->block_count;
  int root = f->data[ri].dst;
  if (root < 0)
    return 0;
  for (size_t i = 0; i < s->nvals; ++i) {
    int v = s->vals[i];
    for (size_t k = 0; k < s->nuses; ++k)
      if (f->data[s->uses[k]].op == NYIR_PHI && f->data[s->uses[k]].dst == v)
        return 0;
  }
  /*
   * A path ends where it leaves the blocks P dominates (the list is not
   * defined on every path into them) or jumps back to a loop header.
   */
  bool *again = NULL;
  size_t sp = 0;
  memset(inr, 0, nb * sizeof(bool));
  sp = 0;
  stack[sp++] = P;
  inr[P] = true;
  size_t sinks[8];
  size_t nsinks = 0;
#define LF_MULTI_FAIL()                                                        \
  do {                                                                         \
    free(again);                                                               \
    return 0;                                                                  \
  } while (0)
  while (sp) {
    size_t u = stack[--sp];
    if (!nyr_cfg_dominates(cfg, P, u))
      LF_MULTI_FAIL();
    size_t nsucc = cfg->succ_offsets[u + 1] - cfg->succ_offsets[u];
    size_t nback = 0;
    for (size_t e = cfg->succ_offsets[u]; e < cfg->succ_offsets[u + 1]; ++e) {
      size_t v = cfg->succ_blocks[e];
      if (nyr_cfg_is_backedge(cfg, u, v)) {
        /*
         * Only the loop around P may continue; P runs again there.
         */
        if (inr[v] || !nyr_cfg_dominates(cfg, v, P))
          LF_MULTI_FAIL();
        ++nback;
        continue;
      }
      if (!nyr_cfg_dominates(cfg, P, v)) {
        ++nback;
        continue;
      }
      if (!inr[v]) {
        inr[v] = true;
        if (sp >= nb)
          LF_MULTI_FAIL();
        stack[sp++] = v;
      }
    }
    if (nback && nback != nsucc)
      LF_MULTI_FAIL();
    if (nsucc == 0 || nback == nsucc) {
      if (nsinks >= 8)
        LF_MULTI_FAIL();
      sinks[nsinks++] = u;
    }
  }
#undef LF_MULTI_FAIL
  free(again);
  if (nsinks < 2 || nsinks > max)
    return 0;
  for (size_t k = 0; k < s->nuses; ++k) {
    size_t ui = s->uses[k];
    size_t ub = cfg->inst_block[ui];
    if (!inr[ub] || (ub == P && ui < ri))
      return 0;
  }
  for (size_t k = 0; k < nsinks; ++k) {
    size_t u = sinks[k];
    size_t t = cfg->block_end[u];
    while (t > cfg->block_start[u] && f->data[t - 1].op == NYIR_NOP)
      --t;
    if (t == cfg->block_start[u])
      return 0;
    const nyr_inst_t *term = &f->data[t - 1];
    if (term->op != NYIR_BR && term->op != NYIR_BR_IF && term->op != NYIR_RET)
      return 0;
    /*
     * The terminator itself must not read the list.
     */
    for (size_t j = 0; j < s->nuses; ++j)
      if (s->uses[j] == t - 1)
        return 0;
    if (u == P && t - 1 <= ri)
      return 0;
    out[k].pos = t - 1;
    out[k].value = root;
  }
  return nsinks;
}

/*
 * Does f return a fresh list, or no heap object, on every return? True when
 * each returned value is a constant/tag of one, or an exact alias of a list
 * made in f (by a constructor or a call to a function already known fresh)
 * that does not escape in any other way.
 */
static bool lf_returns_fresh(const nyr_func_t *f,
                             const nyr_local_free_ctx_t *ctx, lf_set_t *s) {
  bool has_ret = false, has_producer = false;
  for (size_t i = 0; i < f->len; ++i) {
    has_ret |= f->data[i].op == NYIR_RET;
    has_producer |= lf_is_list_producer(&f->data[i], ctx);
  }
  if (!has_ret || !has_producer)
    return false;
  int *defs = nyr_build_defs(f);
  nyr_use_def_t ud = {0};
  bool *ok_val = NULL;
  bool result = false;
  if (!defs || !nyr_build_use_def(f, &ud))
    goto out;
  ok_val = calloc((size_t)(f->next_value > 0 ? f->next_value : 1), 1);
  if (!ok_val)
    goto out;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (!lf_is_list_producer(in, ctx))
      continue;
    if (!lf_collect(f, defs, &ud, in->dst, s, true))
      continue;
    for (size_t k = 0; k < s->nvals; ++k)
      if (s->exact[k] && s->vals[k] >= 0 && s->vals[k] < f->next_value)
        ok_val[s->vals[k]] = true;
  }
  result = true;
  for (size_t i = 0; i < f->len && result; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_RET)
      continue;
    int v = in->a;
    if (v < 0)
      continue;
    if (v >= f->next_value || (!ok_val[v] && !lf_non_heap(f, defs, v)))
      result = false;
  }
out:
  free(ok_val);
  nyr_use_def_free(&ud);
  free(defs);
  return result;
}

static bool lf_is_constructor(const char *sym) {
  return strcmp(sym, "rt_tbuf_new_raw") == 0 ||
         strcmp(sym, "rt_tbuf_clone_raw") == 0 ||
         strcmp(sym, "rt_dict_new_raw") == 0 ||
         strcmp(sym, "rt_dict_clone_raw") == 0 ||
         lf_is_managed_producer(sym) || lf_is_str_producer(sym);
}

typedef struct {
  const char *name;
  size_t index;
} lf_name_ix_t;

static int lf_name_ix_cmp(const void *a, const void *b) {
  return strcmp(((const lf_name_ix_t *)a)->name,
                ((const lf_name_ix_t *)b)->name);
}

/*
 * Cheap pre-check with defs only: every returned value reaches, through
 * copies, merges and pointer decoders, a constant or a direct call. Appends
 * the called symbols that are not constructors to deps (may repeat).
 * False: the function can never be fresh.
 */
static bool lf_return_deps(const nyr_func_t *f, const int *defs,
                           const char ***deps, size_t *ndeps, size_t *cap,
                           int *stack, bool *seen) {
  size_t sp = 0;
  bool has_ret = false;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].op == NYIR_RET && f->data[i].a >= 0) {
      has_ret = true;
      int v = f->data[i].a;
      if (v >= f->next_value)
        return false;
      if (!seen[v]) {
        seen[v] = true;
        stack[sp++] = v;
      }
    }
  if (!has_ret)
    return false;
  bool producer = false;
  while (sp) {
    int v = stack[--sp];
    if (defs[v] < 0)
      return false;
    const nyr_inst_t *d = &f->data[defs[v]];
    int next[64];
    size_t nn = 0;
    if (d->op == NYIR_CONST_I64)
      continue;
    if (d->op == NYIR_COPY) {
      next[nn++] = d->a;
    } else if (d->op == NYIR_PHI) {
      if (d->phi_incoming_len > 64)
        return false;
      for (size_t k = 0; k < d->phi_incoming_len; ++k)
        next[nn++] = d->phi_incoming[k].value;
    } else if (d->op == NYIR_CALL && d->symbol &&
               !(d->flags & NYIR_INST_F_INDIRECT)) {
      if (lf_call_argc(d) == 1 && (strcmp(d->symbol, "rt_any_to_i64") == 0 ||
                                   strcmp(d->symbol, "rt_untag_i64") == 0)) {
        next[nn++] = d->a;
      } else if (lf_is_growth(d->symbol)) {
        /*
         * Grown list: the same list as its receiver.
         */
        next[nn++] = d->a;
      } else if (lf_non_heap(f, defs, v)) {
        continue;
      } else {
        producer = true;
        if (!lf_is_constructor(d->symbol)) {
          if (*ndeps >= *cap) {
            size_t nc = *cap ? *cap * 2 : 16;
            const char **grown = realloc(*deps, nc * sizeof(*grown));
            if (!grown)
              return false;
            *deps = grown;
            *cap = nc;
          }
          (*deps)[(*ndeps)++] = d->symbol;
        }
        continue;
      }
    } else {
      return false;
    }
    for (size_t k = 0; k < nn; ++k) {
      int w = next[k];
      if (w < 0 || w >= f->next_value)
        return false;
      if (!seen[w]) {
        seen[w] = true;
        stack[sp++] = w;
      }
    }
  }
  return producer;
}

/*
 * Arguments a function only borrows: every load of the parameter's home slot
 * (call argument k is homed in frame slot k) passes the escape check without
 * being returned. Functions that take a slot's address are skipped, since
 * the slot may be read through it. Rounds start from "borrows nothing" and
 * only grow, so a mask is always a proven fact.
 */
static uint64_t lf_param_borrows(const nyr_func_t *f, lf_set_t *s,
                                 bool *retry, uint64_t *pass_out) {
  *retry = false;
  if (pass_out)
    *pass_out = 0;
  uint64_t cand = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_ADDR_LOCAL || in->op == NYIR_VA_ARG)
      return 0;
    if (in->op == NYIR_LOAD_LOCAL && in->imm >= 0 && in->imm < 64 &&
        (in->scalar_class == NYIR_SCALAR_TYPED_BUFFER ||
         in->scalar_class == NYIR_SCALAR_OBJECT ||
         in->scalar_class == NYIR_SCALAR_I64_TAGGED ||
         in->scalar_class == NYIR_SCALAR_STRING ||
         in->scalar_class == NYIR_SCALAR_UNKNOWN))
      cand |= (uint64_t)1 << in->imm;
  }
  if (!cand)
    return 0;
  int *defs = nyr_build_defs(f);
  nyr_use_def_t ud = {0};
  uint64_t mask = 0;
  uint64_t pmask = 0;
  if (defs && nyr_build_use_def(f, &ud)) {
    mask = cand;
    pmask = cand;
    for (size_t i = 0; (mask || pmask) && i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op != NYIR_LOAD_LOCAL || in->imm < 0 || in->imm >= 64 ||
          in->dst < 0)
        continue;
      uint64_t bit = (uint64_t)1 << in->imm;
      if (!(mask & bit) && !(pmask & bit))
        continue;
      if (mask & bit) {
        lf_reject_why = NULL;
        if (!lf_collect(f, defs, &ud, in->dst, s, false)) {
          mask &= ~bit;
          if (lf_reject_why && strcmp(lf_reject_why, "call to non-runtime") == 0)
            *retry = true;
        }
      }
      if ((pmask & bit) && !(mask & bit)) {
        lf_reject_why = NULL;
        if (!lf_collect_passthrough(f, defs, &ud, in->dst, s)) {
          pmask &= ~bit;
          if (lf_reject_why && strcmp(lf_reject_why, "call to non-runtime") == 0)
            *retry = true;
        }
      }
    }
    nyr_use_def_free(&ud);
  }
  free(defs);
  if (pass_out)
    *pass_out = pmask;
  return mask;
}

typedef struct {
  const nyr_func_t *funcs;
  const char **names;
  const nyr_local_free_ctx_t *ctx;
  uint64_t *masks;
  uint64_t *pmasks;
  bool *again;
  bool *changed;
  unsigned round;
} lf_borrow_round_t;

static bool lf_borrow_task(size_t i, void *arg) {
  lf_borrow_round_t *r = arg;
  const nyr_func_t *f = &r->funcs[i];
  if (!r->names[i] || f->len == 0 || f->next_value <= 0)
    return true;
  if (r->round > 0 && !r->again[i])
    return true;
  lf_set_t *s = malloc(sizeof(*s));
  if (!s)
    return false;
  lf_cur_ctx = r->ctx;
  uint64_t pm = 0;
  uint64_t m = lf_param_borrows(f, s, &r->again[i], &pm);
  lf_cur_ctx = NULL;
  free(s);
  if ((m | r->masks[i]) != r->masks[i] || (pm | r->pmasks[i]) != r->pmasks[i]) {
    r->masks[i] |= m;
    r->pmasks[i] |= pm;
    r->changed[i] = true;
  }
  return true;
}

nyr_local_free_ctx_t *nyr_local_free_ctx_build(const nyr_func_t *funcs,
                                               const char **names,
                                               size_t count,
                                               nyr_local_free_par_fn par,
                                               void *par_ctx) {
  if (lf_disabled() || !funcs || !names || count == 0)
    return NULL;
  static _Atomic int no_ipa = -1;
  lf_cur_ctx = NULL;
  if (lf_env_flag(&no_ipa, "NYTRIX_NO_LOCAL_FREE_IPA"))
    return NULL;
  nyr_local_free_ctx_t *ctx = calloc(1, sizeof(*ctx));
  lf_set_t *s = malloc(sizeof(*s));
  lf_name_ix_t *by_name = calloc(count, sizeof(*by_name));
  size_t *pending = calloc(count, sizeof(size_t));
  /*
   * Reverse edges: (callee name, dependent function) pairs, sorted.
   */
  lf_name_ix_t *edges = NULL;
  size_t nedges = 0, edge_cap = 0;
  size_t *queue = calloc(count, sizeof(size_t));
  const char **deps = NULL;
  size_t dep_cap = 0;
  bool ok = ctx && s && by_name && pending && queue;
  if (ok)
    ctx->fresh = calloc(count, sizeof(const char *));
  ok = ok && ctx->fresh;
  size_t nb = 0, qh = 0, qt = 0;
  for (size_t i = 0; ok && i < count; ++i)
    if (names[i])
      by_name[nb++] = (lf_name_ix_t){names[i], i};
  if (ok)
    qsort(by_name, nb, sizeof(*by_name), lf_name_ix_cmp);
  for (size_t i = 0; ok && i < count; ++i) {
    const nyr_func_t *f = &funcs[i];
    pending[i] = SIZE_MAX; /* not a candidate */
    if (!names[i] || f->len == 0 || f->next_value <= 0)
      continue;
    int *defs = nyr_build_defs(f);
    int *stack = calloc((size_t)f->next_value, sizeof(int));
    bool *seen = calloc((size_t)f->next_value, sizeof(bool));
    size_t ndeps = 0;
    bool cand = defs && stack && seen &&
                lf_return_deps(f, defs, &deps, &ndeps, &dep_cap, stack, seen);
    free(defs);
    free(stack);
    free(seen);
    if (!cand)
      continue;
    size_t unresolved = 0;
    for (size_t k = 0; k < ndeps && cand; ++k) {
      lf_name_ix_t key = {deps[k], 0};
      if (!bsearch(&key, by_name, nb, sizeof(*by_name), lf_name_ix_cmp)) {
        bool ext_fresh = false;
        if (lf_external_facts(deps[k], &ext_fresh, NULL, NULL) && ext_fresh)
          continue; /* outside the set, known fresh by its live build */
        cand = false; /* outside the program: never known fresh */
        break;
      }
      if (nedges >= edge_cap) {
        size_t nc = edge_cap ? edge_cap * 2 : 256;
        lf_name_ix_t *grown = realloc(edges, nc * sizeof(*grown));
        if (!grown) {
          ok = false;
          break;
        }
        edges = grown;
        edge_cap = nc;
      }
      edges[nedges++] = (lf_name_ix_t){deps[k], i};
      ++unresolved;
    }
    if (!cand) {
      /*
       * Drop the edges just added for this function.
       */
      while (nedges && edges[nedges - 1].index == i)
        --nedges;
      continue;
    }
    pending[i] = unresolved;
    if (unresolved == 0)
      queue[qt++] = i;
  }
  if (ok)
    qsort(edges, nedges, sizeof(*edges), lf_name_ix_cmp);
  /*
   * Each candidate is analyzed once, when every callee its returns depend
   * on is known fresh; the answer cannot change after that.
   */
  while (ok && qh < qt) {
    size_t i = queue[qh++];
    if (!lf_returns_fresh(&funcs[i], ctx, s) &&
        !lf_returns_fresh_str(&funcs[i], ctx))
      continue;
    {
      size_t lo = 0, hi = ctx->nfresh;
      while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (strcmp(ctx->fresh[mid], names[i]) < 0)
          lo = mid + 1;
        else
          hi = mid;
      }
      memmove(&ctx->fresh[lo + 1], &ctx->fresh[lo],
              (ctx->nfresh - lo) * sizeof(const char *));
      ctx->fresh[lo] = names[i];
      ++ctx->nfresh;
    }
    lf_name_ix_t key = {names[i], 0};
    lf_name_ix_t *hit =
        bsearch(&key, edges, nedges, sizeof(*edges), lf_name_ix_cmp);
    if (!hit)
      continue;
    while (hit > edges && strcmp(hit[-1].name, names[i]) == 0)
      --hit;
    for (; hit < edges + nedges && strcmp(hit->name, names[i]) == 0; ++hit) {
      size_t d = hit->index;
      if (pending[d] != SIZE_MAX && pending[d] > 0 && --pending[d] == 0 &&
          qt < count)
        queue[qt++] = d;
    }
  }
  /*
   * Borrowed arguments, a few rounds: each round may use the facts of the
   * previous ones (a function passing its parameter on to a borrower).
   */
  static _Atomic int no_borrow = -1;
  if (ok && !lf_env_flag(&no_borrow, "NYTRIX_NO_LOCAL_FREE_BORROW")) {
    uint64_t *masks = calloc(count, sizeof(uint64_t));
    uint64_t *pmasks = calloc(count, sizeof(uint64_t));
    bool *again = calloc(count, sizeof(bool));
    bool *changed_at = calloc(count, sizeof(bool));
    ctx->borrow = calloc(count, sizeof(*ctx->borrow));
    ctx->passthrough = calloc(count, sizeof(*ctx->passthrough));
    if (masks && pmasks && again && changed_at && ctx->borrow &&
        ctx->passthrough) {
      for (unsigned round = 0; round < 8; ++round) {
        memset(changed_at, 0, count * sizeof(bool));
        lf_borrow_round_t r = {funcs, names, ctx, masks, pmasks, again,
                               changed_at, round};
        /*
         * A round reads only the facts published by earlier rounds.
         */
        if (!par || !par(count, lf_borrow_task, &r, par_ctx))
          for (size_t i = 0; i < count; ++i)
            (void)lf_borrow_task(i, &r);
        bool changed = false;
        for (size_t i = 0; i < count && !changed; ++i)
          changed = changed_at[i];
        /*
         * Publish this round's facts, sorted.
         */
        size_t n = 0;
        size_t np = 0;
        for (size_t i = 0; i < count; ++i) {
          if (names[i] && masks[i])
            ctx->borrow[n++] = (struct lf_borrow){names[i], masks[i]};
          if (names[i] && (pmasks[i] & ~masks[i]))
            ctx->passthrough[np++] =
                (struct lf_borrow){names[i], pmasks[i] & ~masks[i]};
        }
        qsort(ctx->borrow, n, sizeof(*ctx->borrow), lf_borrow_cmp);
        ctx->nborrow = n;
        qsort(ctx->passthrough, np, sizeof(*ctx->passthrough), lf_borrow_cmp);
        ctx->npassthrough = np;
        if (!changed)
          break;
      }
    }
    free(masks);
    free(pmasks);
    free(again);
    free(changed_at);
  }
  if (ok && lf_trace())
    fprintf(stderr,
            "[local-free] %zu of %zu functions return fresh lists, %zu "
            "borrow arguments, %zu passthrough\n",
            ctx->nfresh, count, ctx->nborrow, ctx->npassthrough);
  free(s);
  free(by_name);
  free(pending);
  free(edges);
  free(queue);
  free(deps);
  if (!ok) {
    if (ctx) {
      free(ctx->fresh);
      free(ctx->borrow);
      free(ctx->passthrough);
    }
    free(ctx);
    return NULL;
  }
  return ctx;
}

void nyr_local_free_ctx_free(nyr_local_free_ctx_t *ctx) {
  if (!ctx)
    return;
  free(ctx->fresh);
  free(ctx->borrow);
  free(ctx->passthrough);
  free(ctx);
}

/*
 * Strings made by concatenation, followed through copies and merges.
 *
 * A web is the set of names connected by copies, pointer-preserving calls
 * and phis, rooted at concatenation results (and results of program
 * functions known to return a fresh object). Every use must read, copy or
 * merge the string, hand it to a borrowing callee, or return it; a phi may
 * otherwise merge only literals and constants. Holders (roots and phis) are
 * freed after a reading use when SSA liveness shows no name of the holder's
 * group is live afterwards. A phi input counts as a use on its edge, so a
 * string that moves on into a merge is freed later under the merge's name,
 * never twice. rt_free_local releases only marked concatenation results, so
 * a merge that holds a literal is left alone at run time.
 */
typedef struct {
  const nyr_func_t *f;
  const nyr_cfg_t *cfg;
  const int *defs;
  const nyr_use_def_t *ud;
  int *uf;        /* union-find over webs */
  int *groot;     /* holder of a name (itself for holders), -1 outside */
  bool *bad;      /* per union-find root */
  uint32_t *mark; /* per block, generation-stamped visit set */
  uint32_t gen;
  size_t *stack;
} lf_web_t;

static int lf_uf_find(int *uf, int v) {
  while (uf[v] != v) {
    uf[v] = uf[uf[v]];
    v = uf[v];
  }
  return v;
}

static void lf_uf_union(int *uf, int a, int b) {
  a = lf_uf_find(uf, a);
  b = lf_uf_find(uf, b);
  if (a != b)
    uf[b] = a;
}

static bool lf_web_reader(const nyr_inst_t *u, int v) {
  if (u->op != NYIR_CALL || (u->flags & NYIR_INST_F_INDIRECT) || !u->symbol)
    return false;
  if (strncmp(u->symbol, "rt_", 3) == 0)
    return lf_is_reader_call(u->symbol) ||
           strcmp(u->symbol, "rt_cstr_len") == 0 ||
           strcmp(u->symbol, "rt_str_len") == 0 ||
           strcmp(u->symbol, "rt_len") == 0;
  uint64_t mask = lf_borrow_mask(u->symbol);
  size_t argc = lf_call_argc(u);
  if (!mask || argc > 64)
    return false;
  for (size_t a = 0; a < argc; ++a)
    if (lf_call_arg(u, a) == v && !(mask >> a & 1u))
      return false;
  return true;
}

/*
 * Is any name of holder h's group live right after instruction ui?
 */
static bool lf_web_live_after(lf_web_t *w, int h, size_t ui) {
  const nyr_func_t *f = w->f;
  const nyr_cfg_t *cfg = w->cfg;
  size_t B = cfg->inst_block[ui];
  size_t hb = cfg->inst_block[(size_t)w->defs[h]];
  if (++w->gen == 0) {
    memset(w->mark, 0, cfg->block_count * sizeof(uint32_t));
    w->gen = 1;
  }
  /*
   * Blocks entered after ui, stopping where h is defined again.
   */
  size_t sp = 0;
  for (size_t e = cfg->succ_offsets[B]; e < cfg->succ_offsets[B + 1]; ++e) {
    size_t x = cfg->succ_blocks[e];
    if (x != hb && w->mark[x] != w->gen) {
      w->mark[x] = w->gen;
      w->stack[sp++] = x;
    }
  }
  while (sp) {
    size_t x = w->stack[--sp];
    for (size_t e = cfg->succ_offsets[x]; e < cfg->succ_offsets[x + 1]; ++e) {
      size_t y = cfg->succ_blocks[e];
      if (y != hb && w->mark[y] != w->gen) {
        w->mark[y] = w->gen;
        w->stack[sp++] = y;
      }
    }
  }
  for (int v = 0; v < f->next_value; ++v) {
    if (w->groot[v] != h)
      continue;
    for (size_t k = w->ud->offsets[v]; k < w->ud->offsets[v + 1]; ++k) {
      size_t ui2 = w->ud->users[k];
      const nyr_inst_t *u = &f->data[ui2];
      size_t ub = cfg->inst_block[ui2];
      if (u->op == NYIR_PHI) {
        for (size_t p = 0; p < u->phi_incoming_len; ++p) {
          if (u->phi_incoming[p].value != v)
            continue;
          size_t pb = SIZE_MAX;
          if (!nyr_cfg_block_for_label(cfg, u->phi_incoming[p].predecessor_label,
                                       &pb))
            return true;
          if (pb == B || w->mark[pb] == w->gen)
            return true;
        }
        continue;
      }
      if (ub == B ? ui2 > ui || w->mark[B] == w->gen : w->mark[ub] == w->gen)
        return true;
    }
  }
  return false;
}

/*
 * Web roots: concatenation results, and string results of program
 * functions known to return a fresh object.
 */
static bool lf_web_root(const nyr_inst_t *in, const nyr_local_free_ctx_t *ctx) {
  if (in->op != NYIR_CALL || !in->symbol || in->dst < 0 ||
      (in->flags & NYIR_INST_F_INDIRECT))
    return false;
  if (lf_is_str_producer(in->symbol))
    return true;
  return in->scalar_class == NYIR_SCALAR_STRING &&
         strncmp(in->symbol, "rt_", 3) != 0 && lf_fresh_fn(ctx, in->symbol);
}

static void lf_web_release(lf_web_t *w) {
  free(w->uf);
  free(w->groot);
  free(w->bad);
  free(w->mark);
  free(w->stack);
}

/*
 * Builds the webs of f into w; false when there are none (w released).
 */
static bool lf_web_build(lf_web_t *w, const nyr_func_t *f,
                         const nyr_cfg_t *cfg, const int *defs,
                         const nyr_use_def_t *ud,
                         const nyr_local_free_ctx_t *ctx) {
  static _Atomic int no_str = -1;
  memset(w, 0, sizeof(*w));
  if (lf_env_flag(&no_str, "NYTRIX_NO_LOCAL_FREE_STR") || f->next_value <= 0)
    return false;
  bool any = false;
  for (size_t i = 0; i < f->len && !any; ++i)
    any = lf_web_root(&f->data[i], ctx);
  if (!any)
    return false;
  size_t nv = (size_t)f->next_value;
  size_t nb = cfg && cfg->block_count ? cfg->block_count : 1;
  w->f = f;
  w->cfg = cfg;
  w->defs = defs;
  w->ud = ud;
  w->uf = malloc(nv * sizeof(int));
  w->groot = malloc(nv * sizeof(int));
  w->bad = calloc(nv, sizeof(bool));
  w->mark = calloc(nb, sizeof(uint32_t));
  w->stack = malloc((nb + 1) * sizeof(size_t));
  int *queue = malloc(nv * sizeof(int));
  bool ok = w->uf && w->groot && w->bad && w->mark && w->stack && queue;
  if (!ok) {
    free(queue);
    lf_web_release(w);
    return false;
  }
  lf_web_t ww = *w;
#define w ww
  for (size_t v = 0; v < nv; ++v) {
    w.uf[v] = (int)v;
    w.groot[v] = -1;
  }
  size_t qh = 0, qt = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (!lf_web_root(in, ctx))
      continue;
    if (cfg && (!cfg->reachable || !cfg->reachable[cfg->inst_block[i]]))
      continue;
    if (w.groot[in->dst] < 0) {
      w.groot[in->dst] = in->dst;
      queue[qt++] = in->dst;
    }
  }
  while (qh < qt) {
    int cur = queue[qh++];
    for (size_t k = ud->offsets[cur]; k < ud->offsets[cur + 1]; ++k) {
      const nyr_inst_t *u = &f->data[ud->users[k]];
      int nd = -1, ng = -1;
      if (u->op == NYIR_COPY) {
        nd = u->dst;
        ng = w.groot[cur];
      } else if (u->op == NYIR_CALL && u->symbol && lf_call_argc(u) == 1 &&
                 u->a == cur && u->dst >= 0 && lf_is_alias_call(u->symbol)) {
        nd = u->dst;
        ng = w.groot[cur];
      } else if (u->op == NYIR_PHI) {
        nd = u->dst;
        ng = u->dst;
      } else if (u->op == NYIR_RET || u->op == NYIR_CMP_I64 ||
                 u->op == NYIR_BR_IF || lf_web_reader(u, cur)) {
        continue;
      } else {
        w.bad[cur] = true;
        continue;
      }
      if (nd < 0)
        continue;
      lf_uf_union(w.uf, cur, nd);
      if (w.groot[nd] < 0) {
        w.groot[nd] = ng;
        queue[qt++] = nd;
      } else if (w.groot[nd] != ng && u->op != NYIR_PHI) {
        w.bad[cur] = true; /* one name, two holders */
      }
    }
  }
  /*
   * Merges take only web strings, literals or constants.
   */
  for (size_t v = 0; v < nv; ++v) {
    if (w.groot[v] != (int)v || defs[v] < 0 || f->data[defs[v]].op != NYIR_PHI)
      continue;
    const nyr_inst_t *phi = &f->data[defs[v]];
    for (size_t p = 0; p < phi->phi_incoming_len; ++p) {
      int iv = phi->phi_incoming[p].value;
      if (iv >= 0 && (size_t)iv < nv && w.groot[iv] >= 0)
        continue;
      if (!lf_non_heap(f, defs, iv))
        w.bad[v] = true;
    }
  }
  for (size_t v = 0; v < nv; ++v)
    if (w.bad[v])
      w.bad[lf_uf_find(w.uf, (int)v)] = true;
#undef w
  free(queue);
  return true;
}

static size_t lf_string_webs(const nyr_func_t *f, const nyr_cfg_t *cfg,
                             const int *defs, const nyr_use_def_t *ud,
                             const nyr_local_free_ctx_t *ctx, lf_edit_t *edits,
                             size_t nedits, size_t cap) {
  if (!cfg->block_count)
    return nedits;
  lf_web_t w;
  if (!lf_web_build(&w, f, cfg, defs, ud, ctx))
    return nedits;
  size_t nv = (size_t)f->next_value;
  for (size_t v = 0; v < nv && nedits < cap; ++v) {
    int h = (int)v;
    if (w.groot[h] != h || defs[h] < 0 || w.bad[lf_uf_find(w.uf, h)])
      continue;
    bool any_use = false;
    for (size_t g = 0; g < nv && nedits < cap; ++g) {
      if (w.groot[g] != h)
        continue;
      for (size_t k = ud->offsets[g]; k < ud->offsets[g + 1] && nedits < cap;
           ++k) {
        size_t ui = ud->users[k];
        const nyr_inst_t *u = &f->data[ui];
        if (u->op == NYIR_COPY || u->op == NYIR_PHI ||
            (u->op == NYIR_CALL && u->symbol && lf_is_alias_call(u->symbol) &&
             lf_call_argc(u) == 1))
          continue;
        any_use = true;
        if (u->op != NYIR_CALL || !lf_web_reader(u, (int)g))
          continue;
        if (lf_web_live_after(&w, h, ui))
          continue;
        bool dup = false;
        for (size_t e = 0; e < nedits && !dup; ++e)
          dup = edits[e].pos == ui + 1 && edits[e].value == h;
        if (dup)
          continue;
        edits[nedits].pos = ui + 1;
        edits[nedits].value = h;
        edits[nedits].str = true;
        edits[nedits].loc = f->data[defs[h]].debug;
        ++nedits;
        if (lf_trace())
          fprintf(stderr, "[local-free] free string v%d after %zu (%s:%u)\n", h,
                  ui, f->data[defs[h]].debug.file ? f->data[defs[h]].debug.file
                                                  : "?",
                  f->data[defs[h]].debug.line);
      }
    }
    (void)any_use;
  }
  lf_web_release(&w);
  return nedits;
}

/*
 * Does f return, on every return, a string of one of its webs (made in f
 * and kept nowhere else) or a literal or constant?
 */
static bool lf_returns_fresh_str(const nyr_func_t *f,
                                 const nyr_local_free_ctx_t *ctx) {
  bool has_ret = false;
  for (size_t i = 0; i < f->len; ++i)
    has_ret |= f->data[i].op == NYIR_RET && f->data[i].a >= 0;
  if (!has_ret)
    return false;
  int *defs = nyr_build_defs(f);
  nyr_use_def_t ud = {0};
  bool result = false;
  lf_web_t w;
  if (defs && nyr_build_use_def(f, &ud) &&
      lf_web_build(&w, f, NULL, defs, &ud, ctx)) {
    result = true;
    bool any_web = false;
    for (size_t i = 0; i < f->len && result; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op != NYIR_RET || in->a < 0)
        continue;
      int v = in->a;
      if (v < f->next_value && w.groot[v] >= 0 &&
          !w.bad[lf_uf_find(w.uf, v)]) {
        any_web = true;
        continue;
      }
      if (!lf_non_heap(f, defs, v))
        result = false;
    }
    result = result && any_web;
    lf_web_release(&w);
  }
  nyr_use_def_free(&ud);
  free(defs);
  return result;
}

/*
 * Conditional free for a fresh container passed only as the fallback/default
 * argument of a single lookup or passthrough call in the same block:
 *   res = lookup(k, tmp)  ->  rt_free_local_if_ne(tmp, res)
 * Frees 100% of default-arg cache hits even when `res` escapes or is returned.
 */
static bool lf_try_conditional_default_free(const nyr_func_t *f,
                                            const nyr_cfg_t *cfg,
                                            const int *defs,
                                            const nyr_use_def_t *ud,
                                            size_t ri, lf_edit_t *out) {
  static _Atomic int no_cond = -1;
  if (lf_env_flag(&no_cond, "NYTRIX_NO_LOCAL_FREE_PASSTHROUGH"))
    return false;
  (void)defs;
  int root = f->data[ri].dst;
  if (root < 0)
    return false;
  size_t P = cfg->inst_block[ri];
  int vals[16];
  size_t nvals = 0;
  vals[nvals++] = root;
  size_t dc_ui = SIZE_MAX;
  int dc_dst = -1;
  for (size_t qi = 0; qi < nvals; ++qi) {
    int cur = vals[qi];
    if (cur < 0 || (size_t)cur >= ud->value_count)
      return false;
    for (size_t k = ud->offsets[cur]; k < ud->offsets[cur + 1]; ++k) {
      size_t ui = ud->users[k];
      if (cfg->inst_block[ui] != P || ui <= ri)
        return false;
      const nyr_inst_t *u = &f->data[ui];
      if (u->op == NYIR_COPY) {
        if (nvals >= 16)
          return false;
        vals[nvals++] = u->dst;
        continue;
      }
      if (u->op == NYIR_CALL && !(u->flags & NYIR_INST_F_INDIRECT) &&
          u->symbol) {
        size_t argc = lf_call_argc(u);
        if (argc == 1 && u->a == cur && u->dst >= 0 &&
            lf_is_alias_call(u->symbol)) {
          if (nvals >= 16)
            return false;
          vals[nvals++] = u->dst;
          continue;
        }
        if (strncmp(u->symbol, "rt_", 3) == 0) {
          if (lf_is_reader_call(u->symbol))
            continue;
          bool matched_default = false;
          bool ok = true;
          for (size_t a = 0; a < argc && ok; ++a) {
            if (lf_call_arg(u, a) != cur)
              continue;
            if (lf_default_slot_call(u->symbol, argc, a)) {
              if (dc_ui != SIZE_MAX && dc_ui != ui)
                return false;
              dc_ui = ui;
              dc_dst = u->dst;
              matched_default = true;
            } else {
              lf_recv_t kind =
                  a == 0 ? lf_receiver_call(u->symbol) : LF_RECV_NONE;
              if (kind == LF_RECV_NONE || lf_is_growth(u->symbol))
                ok = false;
            }
          }
          if (!ok || (matched_default && dc_dst < 0))
            return false;
          continue;
        }
        uint64_t bmask = lf_borrow_mask(u->symbol);
        uint64_t pmask = lf_passthrough_mask(u->symbol);
        if (argc > 64)
          return false;
        bool need_pt = false;
        for (size_t a = 0; a < argc; ++a) {
          if (lf_call_arg(u, a) != cur)
            continue;
          if ((bmask >> a) & 1u)
            continue;
          if ((pmask >> a) & 1u) {
            need_pt = true;
            continue;
          }
          return false;
        }
        if (need_pt) {
          if (dc_ui != SIZE_MAX && dc_ui != ui)
            return false;
          if (u->dst < 0)
            return false;
          dc_ui = ui;
          dc_dst = u->dst;
        }
        continue;
      }
      if (u->op == NYIR_CMP_I64 || u->op == NYIR_BR_IF)
        continue;
      return false;
    }
  }
  if (dc_ui == SIZE_MAX || dc_dst < 0 || dc_dst == root)
    return false;
  /*
   * Ensure no other use occurs after the default/passthrough call.
   */
  for (size_t qi = 0; qi < nvals; ++qi) {
    int cur = vals[qi];
    if (vals[qi] == dc_dst)
      return false;
    for (size_t k = ud->offsets[cur]; k < ud->offsets[cur + 1]; ++k) {
      if (ud->users[k] > dc_ui)
        return false;
    }
  }
  const nyr_inst_t *dc = &f->data[dc_ui];
  if (dc->op == NYIR_BR || dc->op == NYIR_BR_IF || dc->op == NYIR_RET)
    return false;
  memset(out, 0, sizeof(*out));
  out->pos = dc_ui + 1;
  out->value = root;
  out->has_keep = true;
  out->keep = dc_dst;
  return true;
}

typedef struct {
  size_t ri;
  int root;
  size_t pos;       /* insertion pos where this container is freed */
  bool safe_parent; /* true iff elements never escape */
  bool freed;
  lf_set_t set;
} lf_parent_rec_t;

static bool lf_is_meta_getter(const char *sym) {
  return strncmp(sym, "rt_tbuf_len", 11) == 0 ||
         strncmp(sym, "rt_tbuf_contains", 16) == 0 ||
         strncmp(sym, "rt_dict_len", 11) == 0 ||
         strncmp(sym, "rt_dict_has", 11) == 0 ||
         strncmp(sym, "rt_native_dict_len", 18) == 0 ||
         strncmp(sym, "rt_native_dict_has", 18) == 0 ||
         strcmp(sym, "rt_len") == 0 || strcmp(sym, "rt_value_tag") == 0 ||
         strcmp(sym, "rt_native_has_tag") == 0 ||
         strcmp(sym, "rt_contains") == 0;
}

static bool lf_is_child_store_call(const char *sym) {
  return strncmp(sym, "rt_tbuf_append", 14) == 0 ||
         strncmp(sym, "rt_tbuf_set", 11) == 0 ||
         strncmp(sym, "rt_dict_set", 11) == 0 ||
         strncmp(sym, "rt_native_dict_set", 18) == 0 ||
         strncmp(sym, "rt_value_set", 12) == 0 ||
         strcmp(sym, "rt_append") == 0;
}

static __attribute__((unused)) bool
lf_elem_value_non_escaping(const nyr_func_t *f,
                                       const nyr_use_def_t *ud, int v,
                                       int depth) {
  if (v < 0 || (size_t)v >= ud->value_count)
    return false;
  for (size_t k = ud->offsets[v]; k < ud->offsets[v + 1]; ++k) {
    const nyr_inst_t *u = &f->data[ud->users[k]];
    if (u->op == NYIR_CMP_I64 || u->op == NYIR_BR_IF ||
        u->op == NYIR_ADD_I64 || u->op == NYIR_SUB_I64 ||
        u->op == NYIR_MUL_I64 || u->op == NYIR_DIV_I64 ||
        u->op == NYIR_MOD_I64 || u->op == NYIR_AND_I64 ||
        u->op == NYIR_OR_I64 || u->op == NYIR_XOR_I64 ||
        u->op == NYIR_SHL_I64 || u->op == NYIR_SAR_I64 ||
        u->op == NYIR_ADD_F64 || u->op == NYIR_SUB_F64 ||
        u->op == NYIR_MUL_F64 || u->op == NYIR_DIV_F64 ||
        u->op == NYIR_CMP_F64)
      continue;
    if (u->op == NYIR_COPY && depth > 0) {
      if (!lf_elem_value_non_escaping(f, ud, u->dst, depth - 1))
        return false;
      continue;
    }
    if (u->op == NYIR_CALL && !(u->flags & NYIR_INST_F_INDIRECT) && u->symbol) {
      if (strcmp(u->symbol, "rt_any_to_i64") == 0 ||
          strcmp(u->symbol, "rt_any_to_f64") == 0 ||
          strcmp(u->symbol, "rt_untag_i64") == 0 ||
          strcmp(u->symbol, "rt_len") == 0 ||
          strcmp(u->symbol, "rt_len_strict") == 0 ||
          lf_is_reader_call(u->symbol) || lf_is_meta_getter(u->symbol))
        continue;
      uint64_t bmask = lf_borrow_mask(u->symbol);
      size_t argc = lf_call_argc(u);
      if (bmask && argc <= 64) {
        bool ok = true;
        for (size_t a = 0; a < argc && ok; ++a)
          if (lf_call_arg(u, a) == v && !(bmask >> a & 1u))
            ok = false;
        if (ok)
          continue;
      }
    }
    return false;
  }
  return true;
}

static bool lf_parent_elements_safe(const nyr_func_t *f,
                                    const nyr_use_def_t *ud,
                                    const lf_set_t *pset) {
  for (size_t i = 0; i < pset->nvals; ++i) {
    int cur = pset->vals[i];
    if (cur < 0 || (size_t)cur >= ud->value_count)
      return false;
    for (size_t k = ud->offsets[cur]; k < ud->offsets[cur + 1]; ++k) {
      const nyr_inst_t *u = &f->data[ud->users[k]];
      /*
       * Only scalar element reads are safe. A heap element read out of the
       * parent can be the owned child itself, and the drop is placed after
       * the parent's last use, not after the last use of that element:
       * `rec().get("items", 0)` then `is_list(items)` read the freed list.
       * lf_elem_value_non_escaping proves the element stays local, not that
       * it is dead at the drop point.
       */
      if (u->op == NYIR_LOAD_I64 && u->dst >= 0) {
        if (u->scalar_class != NYIR_SCALAR_I64_RAW &&
            u->scalar_class != NYIR_SCALAR_F64 &&
            u->scalar_class != NYIR_SCALAR_F32)
          return false;
        continue;
      }
      /*
       * A borrowed container can still publish its elements. For example,
       * a callee can copy nodes from its second list argument into a graph.
       * The borrow summary proves only that the list itself stays local.
       * Check all argument positions before considering receiver getters.
       */
      if (u->op == NYIR_CALL &&
          ((u->flags & NYIR_INST_F_INDIRECT) || !u->symbol ||
           strncmp(u->symbol, "rt_", 3) != 0))
        return false;
      if (u->op == NYIR_CALL && !(u->flags & NYIR_INST_F_INDIRECT) &&
          u->symbol && u->a == cur) {
        if (strncmp(u->symbol, "rt_tbuf_clone", 13) == 0 ||
            strncmp(u->symbol, "rt_dict_clone", 13) == 0 ||
            strncmp(u->symbol, "rt_dict_keys", 12) == 0 ||
            strncmp(u->symbol, "rt_dict_values", 14) == 0 ||
            strncmp(u->symbol, "rt_dict_items", 13) == 0)
          return false;
        if (lf_is_meta_getter(u->symbol))
          continue;
        if (lf_receiver_call(u->symbol) == LF_RECV_GETTER && u->dst >= 0) {
          if (u->scalar_class != NYIR_SCALAR_I64_RAW &&
              u->scalar_class != NYIR_SCALAR_F64 &&
              u->scalar_class != NYIR_SCALAR_F32)
            return false;
        }
      }
    }
  }
  return true;
}

static size_t lf_owned_child_drops(const nyr_func_t *f, const nyr_cfg_t *cfg,
                                   const int *defs, const nyr_use_def_t *ud,
                                   lf_parent_rec_t *recs, size_t nrecs,
                                   bool *between, size_t *stack,
                                   lf_edit_t *edits, size_t nedits,
                                   size_t edits_cap) {
  static _Atomic int no_oc = -1;
  if (lf_env_flag(&no_oc, "NYTRIX_NO_LOCAL_FREE_OWNED_CHILD") || nrecs < 2)
    return nedits;
  for (int pass = 0; pass < 3; ++pass) {
    bool progress = false;
    for (size_t ci = 0; ci < nrecs && nedits < edits_cap; ++ci) {
      if (recs[ci].freed)
        continue;
      int root = recs[ci].root;
      size_t c_ri = recs[ci].ri;
      size_t P_c = cfg->inst_block[c_ri];
      lf_set_t *cs = &recs[ci].set;
      cs->nvals = 0;
      cs->nuses = 0;
      if (!lf_add_val(cs, root, true))
        continue;
      size_t owner = SIZE_MAX;
      bool ok = true;
      for (size_t qi = 0; qi < cs->nvals && ok; ++qi) {
        int cur = cs->vals[qi];
        bool cur_exact = cs->exact[qi];
        if (cur < 0 || (size_t)cur >= ud->value_count) {
          ok = false;
          break;
        }
        for (size_t k = ud->offsets[cur]; k < ud->offsets[cur + 1] && ok; ++k) {
          size_t ui = ud->users[k];
          const nyr_inst_t *u = &f->data[ui];
          switch (u->op) {
          case NYIR_COPY:
            if (!lf_add_val(cs, u->dst, cur_exact))
              ok = false;
            continue;
          case NYIR_LOAD_I64:
            if (u->a != cur || u->b == cur)
              ok = false;
            continue;
          case NYIR_STORE_I64:
            if (u->a == cur && u->b != cur && u->c != cur)
              continue;
            /*
             * Child stored directly into a safe parent list slot:
             * `st.i64 base, offset, child` or `st.i64 (parent+off), child`.
             */
            if (u->b == cur && u->a != cur && u->c != cur) {
              int base = u->a;
              if (base >= 0 && base < f->next_value && defs[base] >= 0 &&
                  f->data[defs[base]].op == NYIR_ADD_I64) {
                int oa = f->data[defs[base]].a;
                int ob = f->data[defs[base]].b;
                size_t found = SIZE_MAX;
                for (size_t pi = 0; pi < nrecs; ++pi) {
                  if (pi == ci || !recs[pi].freed || !recs[pi].safe_parent)
                    continue;
                  if (lf_val_index(&recs[pi].set, oa) >= 0 ||
                      lf_val_index(&recs[pi].set, ob) >= 0) {
                    found = pi;
                    break;
                  }
                }
                if (found != SIZE_MAX &&
                    (owner == SIZE_MAX || owner == found)) {
                  owner = found;
                  continue;
                }
              }
              size_t found = SIZE_MAX;
              for (size_t pi = 0; pi < nrecs; ++pi) {
                if (pi == ci || !recs[pi].freed || !recs[pi].safe_parent)
                  continue;
                if (lf_val_index(&recs[pi].set, base) >= 0) {
                  found = pi;
                  break;
                }
              }
              if (found != SIZE_MAX &&
                  (owner == SIZE_MAX || owner == found)) {
                owner = found;
                continue;
              }
            }
            ok = false;
            continue;
          case NYIR_CMP_I64:
          case NYIR_BR_IF:
            continue;
          case NYIR_CALL: {
            if ((u->flags & NYIR_INST_F_INDIRECT) || !u->symbol) {
              ok = false;
              break;
            }
            size_t argc = lf_call_argc(u);
            if (strncmp(u->symbol, "rt_", 3) != 0) {
              uint64_t bmask = lf_borrow_mask(u->symbol);
              if (!bmask || argc > 64) {
                ok = false;
                break;
              }
              for (size_t a = 0; a < argc; ++a)
                if (lf_call_arg(u, a) == cur && !(bmask >> a & 1u)) {
                  ok = false;
                  break;
                }
              continue;
            }
            if (argc == 1 && u->a == cur && u->dst >= 0 &&
                lf_is_alias_call(u->symbol)) {
              if (!lf_add_val(cs, u->dst, cur_exact))
                ok = false;
              continue;
            }
            if (lf_is_reader_call(u->symbol))
              continue;
            for (size_t a = 0; a < argc && ok; ++a) {
              if (lf_call_arg(u, a) != cur)
                continue;
              if (a == 0 && lf_receiver_call(u->symbol) != LF_RECV_NONE) {
                if (lf_receiver_call(u->symbol) == LF_RECV_MUTATOR &&
                    u->dst >= 0) {
                  bool grows = lf_is_growth(u->symbol);
                  if (!lf_add_val(cs, u->dst, grows && cur_exact))
                    ok = false;
                }
                continue;
              }
              if (a >= 1 && lf_is_child_store_call(u->symbol) && argc >= 2) {
                int recv = u->a;
                size_t found = SIZE_MAX;
                for (size_t pi = 0; pi < nrecs; ++pi) {
                  if (pi == ci || !recs[pi].freed || !recs[pi].safe_parent)
                    continue;
                  if (lf_val_index(&recs[pi].set, recv) >= 0) {
                    found = pi;
                    break;
                  }
                }
                if (found == SIZE_MAX ||
                    (owner != SIZE_MAX && owner != found)) {
                  ok = false;
                  break;
                }
                owner = found;
                continue;
              }
              ok = false;
            }
            continue;
          }
          default:
            ok = false;
            break;
          }
        }
      }
      if (!ok || owner == SIZE_MAX)
        continue;
      size_t pos_p = recs[owner].pos;
      if (pos_p == 0 || pos_p > f->len)
        continue;
      size_t B_p = cfg->inst_block[pos_p - 1];
      if (P_c == B_p) {
        if (c_ri >= pos_p)
          continue;
      } else {
        if (!nyr_cfg_dominates(cfg, P_c, B_p))
          continue;
        if (!lf_region(f, cfg, P_c, B_p, between, stack))
          continue;
      }
      /*
       * Pick the newest exact dominating value of the child (handles growth).
       */
      int fv = -1;
      size_t fv_block = 0, fv_index = 0;
      for (size_t i = 0; i < cs->nvals; ++i) {
        int v = cs->vals[i];
        if (!cs->exact[i] || v < 0 || v >= f->next_value || defs[v] < 0)
          continue;
        size_t di = (size_t)defs[v];
        size_t db = cfg->inst_block[di];
        if (!(db == B_p ? di < pos_p : nyr_cfg_dominates(cfg, db, B_p)))
          continue;
        const nyr_inst_t *dv = &f->data[di];
        if (dv->op == NYIR_COPY ||
            (dv->op == NYIR_CALL && dv->symbol && lf_is_alias_call(dv->symbol)))
          continue;
        if (fv < 0 ||
            (db == fv_block ? di > fv_index
                            : nyr_cfg_dominates(cfg, fv_block, db))) {
          fv = v;
          fv_block = db;
          fv_index = di;
        }
      }
      if (fv < 0)
        continue;
      lf_edit_t e = {0};
      e.pos = pos_p;
      e.value = fv;
      e.loc = f->data[c_ri].debug;
      edits[nedits++] = e;
      recs[ci].freed = true;
      recs[ci].pos = pos_p;
      recs[ci].safe_parent = lf_parent_elements_safe(f, ud, cs);
      progress = true;
      if (lf_trace())
        fprintf(stderr,
                "[local-free] free owned-child v%d at %zu (parent v%d, from "
                "%s:%u)\n",
                fv, pos_p, recs[owner].root,
                e.loc.file ? e.loc.file : "?", e.loc.line);
    }
    if (!progress)
      break;
  }
  return nedits;
}

/*
 * Perceus ASAP loop-reassigned local drop:
 * For a 2-incoming loop-header PHI `phi = phi [pre: v_init, latch: v_next]`
 * where `v_init` is non-heap (or a fresh producer used only to feed the loop),
 * `v_next` is a fresh non-string producer (or growth call on `phi`), and `phi`
 * never escapes, free the replaced previous-iteration value at the latch
 * (`rt_free_local_if_ne(phi, v_next)`) and free the final value on every
 * single-predecessor-group loop exit.
 */
static size_t lf_loop_reassigned_drops(const nyr_func_t *f,
                                       const nyr_cfg_t *cfg, const int *defs,
                                       const nyr_use_def_t *ud,
                                       const nyr_local_free_ctx_t *ctx,
                                       lf_edit_t *edits, size_t nedits,
                                       size_t edits_cap) {
  static _Atomic int no_ld = -1;
  if (lf_env_flag(&no_ld, "NYTRIX_NO_LOCAL_FREE_LOOP_DROP") ||
      !cfg->block_count)
    return nedits;
  lf_set_t *s = malloc(sizeof(*s));
  if (!s)
    return nedits;
  for (size_t i = 0; i < f->len && nedits + 4 <= edits_cap; ++i) {
    const nyr_inst_t *phi = &f->data[i];
    if (phi->op != NYIR_PHI || phi->dst < 0 || phi->phi_incoming_len != 2)
      continue;
    if (phi->scalar_class == NYIR_SCALAR_STRING)
      continue;
    size_t hdr = cfg->inst_block[i];
    size_t pb0 = SIZE_MAX, pb1 = SIZE_MAX;
    if (!nyr_cfg_block_for_label(cfg, phi->phi_incoming[0].predecessor_label,
                                 &pb0) ||
        !nyr_cfg_block_for_label(cfg, phi->phi_incoming[1].predecessor_label,
                                 &pb1))
      continue;
    bool b0 = nyr_cfg_is_backedge(cfg, pb0, hdr);
    bool b1 = nyr_cfg_is_backedge(cfg, pb1, hdr);
    if (b0 == b1)
      continue;
    size_t pre_blk = b0 ? pb1 : pb0;
    size_t latch_blk = b0 ? pb0 : pb1;
    int v_init =
        b0 ? phi->phi_incoming[1].value : phi->phi_incoming[0].value;
    int v_next =
        b0 ? phi->phi_incoming[0].value : phi->phi_incoming[1].value;
    if (v_next < 0 || v_next >= f->next_value || defs[v_next] < 0)
      continue;
    /*
     * v_init must be non-heap or a fresh producer (never a string).
     */
    bool init_non_heap = lf_non_heap(f, defs, v_init);
    bool init_fresh = false;
    if (!init_non_heap && v_init >= 0 && v_init < f->next_value &&
        defs[v_init] >= 0) {
      const nyr_inst_t *di = &f->data[defs[v_init]];
      init_fresh = lf_is_list_producer(di, ctx) &&
                   !lf_is_str_producer(di->symbol) &&
                   (lf_is_managed_producer(di->symbol) ||
                    di->scalar_class != NYIR_SCALAR_STRING);
    }
    if (!init_non_heap && !init_fresh)
      continue;
    /*
     * If v_init is a fresh heap object, ensure phi is its only user so the
     * latch drop cannot free an object still read elsewhere.
     */
    if (!init_non_heap) {
      size_t n_init_uses =
          ud->offsets[v_init + 1] - ud->offsets[v_init];
      if (n_init_uses != 1 || &f->data[ud->users[ud->offsets[v_init]]] != phi)
        continue;
    }
    /*
     * v_next must be a completely fresh producer (never a growth call, since
     * rt_free_local follows growth forwarders old->new and would free the
     * still-live grown replacement).
     */
    const nyr_inst_t *dn = &f->data[defs[v_next]];
    bool next_fresh = lf_is_list_producer(dn, ctx) &&
                      !lf_is_str_producer(dn->symbol) &&
                      (lf_is_managed_producer(dn->symbol) ||
                       dn->scalar_class != NYIR_SCALAR_STRING);
    if (!next_fresh)
      continue;
    /*
     * Ensure no alias of phi escapes (excluding feeding back into phi itself
     * and the latch's v_next).
     */
    s->nvals = 0;
    s->nuses = 0;
    if (!lf_add_val(s, phi->dst, true))
      continue;
    bool ok = true;
    for (size_t qi = 0; qi < s->nvals && ok; ++qi) {
      int cur = s->vals[qi];
      if (cur < 0 || (size_t)cur >= ud->value_count) {
        ok = false;
        break;
      }
      for (size_t k = ud->offsets[cur]; k < ud->offsets[cur + 1] && ok; ++k) {
        size_t ui = ud->users[k];
        const nyr_inst_t *u = &f->data[ui];
        if (u == phi)
          continue;
        switch (u->op) {
        case NYIR_COPY:
          if (!lf_add_val(s, u->dst, true))
            ok = false;
          continue;
        case NYIR_LOAD_I64:
          if (u->a != cur || u->b == cur)
            ok = false;
          continue;
        case NYIR_STORE_I64:
          if (u->a != cur || u->b == cur || u->c == cur)
            ok = false;
          continue;
        case NYIR_CMP_I64:
        case NYIR_BR_IF:
          continue;
        case NYIR_CALL: {
          if ((u->flags & NYIR_INST_F_INDIRECT) || !u->symbol) {
            ok = false;
            break;
          }
          size_t argc = lf_call_argc(u);
          if (strncmp(u->symbol, "rt_", 3) != 0) {
            uint64_t bmask = lf_borrow_mask(u->symbol);
            if (!bmask || argc > 64) {
              ok = false;
              break;
            }
            for (size_t a = 0; a < argc; ++a)
              if (lf_call_arg(u, a) == cur && !(bmask >> a & 1u)) {
                ok = false;
                break;
              }
            continue;
          }
          if (argc == 1 && u->a == cur && u->dst >= 0 &&
              lf_is_alias_call(u->symbol)) {
            if (!lf_add_val(s, u->dst, true))
              ok = false;
            continue;
          }
          if (lf_is_reader_call(u->symbol))
            continue;
          if (argc >= 1 && u->a == cur &&
              lf_receiver_call(u->symbol) != LF_RECV_NONE) {
            if (lf_is_growth(u->symbol) ||
                (lf_receiver_call(u->symbol) == LF_RECV_MUTATOR && u->dst >= 0))
              ok = false;
            continue;
          }
          ok = false;
          continue;
        }
        default:
          ok = false;
          break;
        }
      }
    }
    if (!ok)
      continue;
    /*
     * Find the latch terminator; v_next must dominate it (same block or dom).
     */
    size_t lt = cfg->block_end[latch_blk];
    while (lt > cfg->block_start[latch_blk] && f->data[lt - 1].op == NYIR_NOP)
      --lt;
    if (lt == cfg->block_start[latch_blk])
      continue;
    const nyr_inst_t *term = &f->data[lt - 1];
    if (term->op != NYIR_BR && term->op != NYIR_BR_IF)
      continue;
    if (term->op == NYIR_BR_IF && lf_val_index(s, term->a) >= 0)
      continue;
    size_t nb_next = cfg->inst_block[(size_t)defs[v_next]];
    if (!(nb_next == latch_blk ? (size_t)defs[v_next] < lt - 1
                               : nyr_cfg_dominates(cfg, nb_next, latch_blk)))
      continue;
    /*
     * Ensure every use of phi outside pre_blk stays inside blocks dominated
     * by hdr (Wait: allow exit free only at hdr's direct non-loop successors
     * that have hdr as their sole predecessor!).
     */
    (void)pre_blk;
    if (cfg->succ_offsets[hdr + 1] - cfg->succ_offsets[hdr] != 2)
      continue;
    size_t exit_blk = SIZE_MAX;
    for (size_t e = cfg->succ_offsets[hdr]; e < cfg->succ_offsets[hdr + 1];
         ++e) {
      size_t succ = cfg->succ_blocks[e];
      if (!nyr_cfg_dominates(cfg, hdr, succ) ||
          cfg->pred_offsets[succ + 1] - cfg->pred_offsets[succ] == 1) {
        if (!nyr_cfg_dominates(cfg, succ, latch_blk))
          exit_blk = succ;
      }
    }
    if (exit_blk == SIZE_MAX ||
        cfg->pred_offsets[exit_blk + 1] - cfg->pred_offsets[exit_blk] != 1)
      continue;
    /*
     * Make sure no use of phi happens in exit_blk or outside hdr-dominated
     * loop body blocks.
     */
    bool uses_ok = true;
    for (size_t k = 0; k < s->nvals && uses_ok; ++k) {
      int cur = s->vals[k];
      for (size_t j = ud->offsets[cur]; j < ud->offsets[cur + 1] && uses_ok;
           ++j) {
        size_t ui = ud->users[j];
        if (&f->data[ui] == phi)
          continue;
        size_t ub = cfg->inst_block[ui];
        if (ub == exit_blk || !nyr_cfg_dominates(cfg, hdr, ub))
          uses_ok = false;
      }
    }
    if (!uses_ok)
      continue;
    /*
     * Avoid double-free if a normal free already targets v_init/v_next.
     */
    bool dup = false;
    for (size_t e = 0; e < nedits && !dup; ++e)
      dup = (edits[e].value == phi->dst || edits[e].value == v_next ||
             (!init_non_heap && edits[e].value == v_init));
    if (dup)
      continue;
    size_t ex_pos = cfg->block_start[exit_blk];
    while (ex_pos < cfg->block_end[exit_blk] &&
           (f->data[ex_pos].op == NYIR_LABEL ||
            f->data[ex_pos].op == NYIR_PHI || f->data[ex_pos].op == NYIR_NOP))
      ++ex_pos;
    if (ex_pos >= cfg->block_end[exit_blk])
      continue;
    /*
     * 1. At latch: free previous iteration's phi if replaced by v_next.
     */
    lf_edit_t e_latch = {0};
    e_latch.pos = lt - 1;
    e_latch.value = phi->dst;
    e_latch.has_keep = true;
    e_latch.keep = v_next;
    e_latch.loc = phi->debug;
    edits[nedits++] = e_latch;
    /*
     * 2. At loop exit: free final surviving phi.
     */
    lf_edit_t e_exit = {0};
    e_exit.pos = ex_pos;
    e_exit.value = phi->dst;
    e_exit.loc = phi->debug;
    edits[nedits++] = e_exit;
    if (lf_trace())
      fprintf(stderr,
              "[local-free] loop-drop phi v%d (latch if-ne v%d at %zu, exit "
              "at %zu)\n",
              phi->dst, v_next, lt - 1, ex_pos);
  }
  free(s);
  return nedits;
}

bool nyr_local_free(nyr_func_t *f, const nyr_local_free_ctx_t *ctx) {
  if (!f || f->len == 0 || lf_disabled())
    return false;
  bool any = false;
  for (size_t i = 0; i < f->len && !any; ++i)
    any = lf_is_list_producer(&f->data[i], ctx);
  if (!any)
    return false;
  nyr_func_t work = {0};
  if (!nyr_ir_func_clone(f, &work))
    return false;
  /*
   * Cleared at `done`: the context dies with this build.
   */
  lf_cur_ctx = ctx;
  nyr_cfg_t cfg = {0};
  int *defs = NULL;
  nyr_use_def_t ud = {0};
  lf_edit_t *edits = NULL;
  size_t nedits = 0;
  bool *between = NULL, *seen = NULL, *merge_tried = NULL;
  size_t *stack = NULL;
  lf_set_t *s = NULL;
  lf_parent_rec_t *recs = NULL;
  size_t nrecs = 0, recs_cap = 0;
  bool applied = false;

  if (!nyr_cfg_build(&work, &cfg) || !(defs = nyr_build_defs(&work)) ||
      !nyr_build_use_def(&work, &ud))
    goto done;
  size_t nb = cfg.block_count ? cfg.block_count : 1;
  between = calloc(nb, sizeof(bool));
  seen = calloc(nb, sizeof(bool));
  stack = calloc(nb + 1, sizeof(size_t));
  s = malloc(sizeof(*s));
  size_t edits_cap = work.len + 16;
  edits = calloc(edits_cap, sizeof(lf_edit_t));
  merge_tried = calloc(work.len, sizeof(bool));
  recs_cap = 16;
  recs = calloc(recs_cap, sizeof(lf_parent_rec_t));
  if (!between || !seen || !stack || !s || !edits || !merge_tried || !recs)
    goto done;

  for (size_t i = 0; i < work.len; ++i) {
    const nyr_inst_t *in = &work.data[i];
    if (!lf_is_list_producer(in, ctx))
      continue;
    /*
     * Strings are handled as webs below.
     */
    if (lf_is_str_producer(in->symbol) ||
        (!lf_is_managed_producer(in->symbol) &&
         in->scalar_class == NYIR_SCALAR_STRING))
      continue;
    if (!cfg.reachable || !cfg.reachable[cfg.inst_block[i]])
      continue;
    lf_reject_inst = NULL;
    lf_reject_why = NULL;
    if (!lf_collect(&work, defs, &ud, in->dst, s, false)) {
      lf_edit_t ce = {0};
      if (nedits < edits_cap &&
          lf_try_conditional_default_free(&work, &cfg, defs, &ud, i, &ce)) {
        ce.loc = in->debug;
        edits[nedits++] = ce;
        if (lf_trace())
          fprintf(stderr,
                  "[local-free] free-if-ne v%d keep v%d at %zu (%s:%u)\n",
                  ce.value, ce.keep, ce.pos,
                  in->debug.file ? in->debug.file : "?", in->debug.line);
        continue;
      }
      static _Atomic int no_merge = -1;
      const nyr_inst_t *phi = lf_reject_inst;
      if (phi && phi->op == NYIR_PHI && lf_reject_why &&
          strcmp(lf_reject_why, "phi with heap input") == 0 &&
          !lf_env_flag(&no_merge, "NYTRIX_NO_LOCAL_FREE_MERGE")) {
        size_t pi = (size_t)(phi - work.data);
        int roots[8];
        size_t rblocks[8], dom = 0;
        size_t nr = merge_tried[pi]
                        ? 0
                        : lf_merge_roots(&work, &cfg, defs, phi, ctx, roots,
                                         rblocks, 8);
        merge_tried[pi] = true;
        lf_edit_t me = {0};
        bool placed = false;
        if (nr && lf_common_dominator(&cfg, rblocks, nr, &dom) &&
            lf_collect_roots(&work, defs, &ud, roots, nr, s, false, false)) {
          /*
           * From the nearest common dominator outward: a dominator inside
           * a loop that the merge leaves cannot hold the region.
           */
          for (unsigned up = 0; up < 4 && !placed; ++up) {
            placed = lf_place(&work, &cfg, defs, cfg.block_start[dom], s,
                              between, seen, stack, &me) &&
                     work.data[defs[me.value]].op == NYIR_PHI;
            if (!cfg.idom || cfg.idom[dom] < 0 || (size_t)cfg.idom[dom] == dom)
              break;
            dom = (size_t)cfg.idom[dom];
          }
        }
        if (placed && nedits < edits_cap) {
          me.loc = in->debug;
          edits[nedits++] = me;
          if (lf_trace())
            fprintf(stderr,
                    "[local-free] free v%d at %zu (merge of %zu lists, from "
                    "%s:%u)\n",
                    me.value, me.pos, nr,
                    in->debug.file ? in->debug.file : "?", in->debug.line);
          continue;
        }
      }
      if (nrecs == recs_cap && recs_cap < 256) {
        size_t nc = recs_cap * 2;
        lf_parent_rec_t *gr = realloc(recs, nc * sizeof(*recs));
        if (gr) {
          recs = gr;
          recs_cap = nc;
        }
      }
      if (nrecs < recs_cap) {
        recs[nrecs].ri = i;
        recs[nrecs].root = in->dst;
        recs[nrecs].freed = false;
        recs[nrecs].safe_parent = false;
        recs[nrecs].pos = 0;
        nrecs++;
      }
      if (lf_trace() && lf_reject_why) {
        char buf[256] = {0};
        if (lf_reject_inst)
          nyr_fmt_inst(lf_reject_inst, buf, sizeof(buf));
        fprintf(stderr, "[local-free] keep %s:%u: %s: %s\n",
                in->debug.file ? in->debug.file : "?", in->debug.line,
                lf_reject_why, buf);
      }
      continue;
    }
    lf_edit_t e = {0};
    if (!lf_place(&work, &cfg, defs, i, s, between, seen, stack, &e)) {
      static _Atomic int no_multi = -1;
      size_t nm = 0;
      if (!lf_env_flag(&no_multi, "NYTRIX_NO_LOCAL_FREE_MULTI") &&
          nedits + 8 <= edits_cap)
        nm = lf_place_multi(&work, &cfg, i, s, between, stack, &edits[nedits],
                            8);
      if (nm) {
        for (size_t k = 0; k < nm; ++k) {
          edits[nedits + k].loc = in->debug;
          if (lf_trace())
            fprintf(stderr,
                    "[local-free] free v%d at %zu (path %zu of %zu, list "
                    "from %s:%u)\n",
                    edits[nedits + k].value, edits[nedits + k].pos, k + 1, nm,
                    in->debug.file ? in->debug.file : "?", in->debug.line);
        }
        nedits += nm;
        continue;
      }
      if (lf_trace())
        fprintf(stderr, "[local-free] keep %s:%u: no safe free point\n",
                in->debug.file ? in->debug.file : "?", in->debug.line);
      continue;
    }
    if (nedits >= edits_cap)
      continue;
    e.loc = in->debug;
    edits[nedits++] = e;
    if (nrecs == recs_cap && recs_cap < 256) {
      size_t nc = recs_cap * 2;
      lf_parent_rec_t *gr = realloc(recs, nc * sizeof(*recs));
      if (gr) {
        recs = gr;
        recs_cap = nc;
      }
    }
    if (nrecs < recs_cap) {
      recs[nrecs].ri = i;
      recs[nrecs].root = in->dst;
      recs[nrecs].freed = true;
      recs[nrecs].pos = e.pos;
      recs[nrecs].set = *s;
      recs[nrecs].safe_parent = lf_parent_elements_safe(&work, &ud, s);
      nrecs++;
    }
  }
  nedits = lf_owned_child_drops(&work, &cfg, defs, &ud, recs, nrecs, between,
                                stack, edits, nedits, edits_cap);
  nedits = lf_loop_reassigned_drops(&work, &cfg, defs, &ud, ctx, edits, nedits,
                                    edits_cap);
  nedits = lf_string_webs(&work, &cfg, defs, &ud, ctx, edits, nedits, edits_cap);
  if (nedits == 0)
    goto done;

  nyr_use_def_free(&ud);
  free(defs);
  defs = NULL;
  nyr_cfg_free(&cfg);

  qsort(edits, nedits, sizeof(lf_edit_t), lf_edit_cmp_desc);
  for (size_t k = 0; k < nedits; ++k) {
    if (k > 0 && edits[k].pos == edits[k - 1].pos &&
        edits[k].value == edits[k - 1].value &&
        edits[k].has_keep == edits[k - 1].has_keep &&
        edits[k].keep == edits[k - 1].keep)
      continue;
    nyr_inst_t call = lf_make_free(&work, edits[k].value, edits[k].str,
                                   edits[k].has_keep, edits[k].keep);
    if (!nyr_insert_inst(&work, edits[k].pos, call))
      goto done;
    if (lf_trace())
      fprintf(stderr, "[local-free] free v%d at %zu (list from %s:%u)\n",
              edits[k].value, edits[k].pos,
              edits[k].loc.file ? edits[k].loc.file : "?", edits[k].loc.line);
  }
  {
    char verr[256] = {0};
    if (!nyr_ir_verify(&work, verr, sizeof(verr))) {
      if (lf_trace())
        fprintf(stderr, "[local-free] verify failed: %s\n", verr);
      goto done;
    }
  }
  nyr_func_replace(f, &work);
  applied = true;

done:
  nyr_use_def_free(&ud);
  free(defs);
  nyr_cfg_free(&cfg);
  free(between);
  free(seen);
  free(stack);
  free(s);
  free(recs);
  free(edits);
  free(merge_tried);
  if (!applied)
    nyr_ir_func_free(&work);
  lf_cur_ctx = NULL;
  return applied;
}
