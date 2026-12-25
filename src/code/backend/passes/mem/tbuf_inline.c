/*
 * Tbuf inline pass: replaces core.tbuf typed-buffer calls with direct memory
 * access.  Each rewrite mirrors the source helper in core/tbuf.ny: the index is
 * scaled by the element width, the buffer base is added, and the access keeps
 * the element width in its instruction flags/scalar class.  Store helpers
 * return the buffer, so a store rewrite publishes the base through a COPY when
 * the call result is used.
 */
#include "tbuf_inline.h"
#include "code/backend/passes/util.h"
#include "code/backend/core/nyr.h"
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef enum {
  TBUF_FN_NONE = 0,
  TBUF_FN_U8,
  TBUF_FN_I32,
  TBUF_FN_I64,
  TBUF_FN_F32,
  TBUF_FN_F64,
} tbuf_fn_t;

typedef struct {
  const char *name;
  tbuf_fn_t kind;
  bool store;
} tbuf_entry_t;

static const tbuf_entry_t TBUF_ENTRIES[] = {
    {"core.tbuf.u8buf_load", TBUF_FN_U8, false},
    {"core.tbuf.i32buf_load", TBUF_FN_I32, false},
    {"core.tbuf.i64buf_load", TBUF_FN_I64, false},
    {"core.tbuf.f32buf_load", TBUF_FN_F32, false},
    {"core.tbuf.f64buf_load", TBUF_FN_F64, false},
    {"core.tbuf.u8buf_store", TBUF_FN_U8, true},
    {"core.tbuf.i32buf_store", TBUF_FN_I32, true},
    {"core.tbuf.i64buf_store", TBUF_FN_I64, true},
    {"core.tbuf.f32buf_store", TBUF_FN_F32, true},
    {"core.tbuf.f64buf_store", TBUF_FN_F64, true},
};

static tbuf_fn_t tbuf_classify(const char *name, bool *store) {
  if (!name)
    return TBUF_FN_NONE;
  for (size_t i = 0; i < sizeof(TBUF_ENTRIES) / sizeof(TBUF_ENTRIES[0]); ++i) {
    if (strcmp(name, TBUF_ENTRIES[i].name) == 0) {
      if (store)
        *store = TBUF_ENTRIES[i].store;
      return TBUF_ENTRIES[i].kind;
    }
  }
  return TBUF_FN_NONE;
}

static unsigned tbuf_elem_size(tbuf_fn_t kind) {
  switch (kind) {
  case TBUF_FN_U8:
    return 1;
  case TBUF_FN_I32:
  case TBUF_FN_F32:
    return 4;
  case TBUF_FN_I64:
  case TBUF_FN_F64:
    return 8;
  default:
    return 0;
  }
}

static nyr_inst_t tbuf_make(nyr_op_t op, int dst, int a, int b, int c) {
  nyr_inst_t in = {0};
  in.op = op;
  in.dst = dst;
  in.a = a;
  in.b = b;
  in.c = c;
  in.d = -1;
  in.e = -1;
  in.f = -1;
  in.cmp = NYIR_CMP_EQ;
  in.effects = nyr_inst_effects(&in);
  return in;
}

static nyr_inst_t tbuf_make_const(int dst, int64_t value) {
  nyr_inst_t in = tbuf_make(NYIR_CONST_I64, dst, -1, -1, -1);
  in.imm = value;
  return in;
}

/*
 * Preserve unusual call ABI shapes. In particular, owned aggregate/extra-arg
 * payloads cannot be silently discarded by replacing a call with a load.
 */
static tbuf_fn_t tbuf_match(const nyr_func_t *f, const nyr_inst_t *in,
                            bool *store) {
  if (in->op != NYIR_CALL || !in->symbol)
    return TBUF_FN_NONE;
  tbuf_fn_t kind = tbuf_classify(in->symbol, store);
  if (kind == TBUF_FN_NONE ||
      (in->flags & ~(NYIR_INST_F_EXTERN | NYIR_INST_F_EFFECTS_KNOWN |
                     NYIR_INST_F_SYMBOL_NONPREEMPTIBLE | NYIR_INST_F_NOALIAS)) ||
      in->d != -1 || in->e != -1 || in->f != -1 || in->extra_args ||
      in->extra_args_len || in->arg_sizes || in->phi_incoming ||
      in->phi_incoming_len ||
      in->ret_aggregate_size || in->ret_aggregate_classes[0] ||
      in->ret_aggregate_classes[1] || in->i386_wide_args ||
      in->imm != (*store ? 3 : 2) || in->a < 0 || in->b < 0 ||
      in->a >= f->next_value || in->b >= f->next_value ||
      (!*store && (in->dst < 0 || in->dst >= f->next_value)) ||
      (*store && (in->c < 0 || in->c >= f->next_value ||
                  in->dst >= f->next_value)) ||
      (!*store && in->c != -1))
    return TBUF_FN_NONE;
  return kind;
}

/*
 * A cache entry describes a pure address calculation in one basic block.
 * buffer == -1 denotes a scaled offset; other entries denote full addresses.
 * Source-definition stamps protect against a value ID being redefined.
 */
typedef struct {
  size_t scope;
  size_t buffer_def;
  size_t index_def;
  int buffer;
  int index;
  unsigned elem;
  int result;
} tbuf_cached_t;

static size_t tbuf_hash(int buffer, int index, unsigned elem) {
  uint64_t x = (uint32_t)buffer;
  x = (x ^ ((uint64_t)(uint32_t)index << 32)) * UINT64_C(0x9e3779b97f4a7c15);
  x ^= (uint64_t)elem * UINT64_C(0xbf58476d1ce4e5b9);
  x ^= x >> 30;
  x *= UINT64_C(0xbf58476d1ce4e5b9);
  return (size_t)(x ^ (x >> 27));
}

static tbuf_cached_t *tbuf_cache_slot(tbuf_cached_t *table, size_t mask,
                                     size_t scope, int buffer, int index,
                                     unsigned elem) {
  size_t slot = tbuf_hash(buffer, index, elem) & mask;
  while (table[slot].scope == scope &&
         (table[slot].buffer != buffer || table[slot].index != index ||
          table[slot].elem != elem))
    slot = (slot + 1) & mask;
  return &table[slot];
}

static int tbuf_cache_get(tbuf_cached_t *table, size_t mask, size_t scope,
                          const size_t *defs, int buffer, int index,
                          unsigned elem) {
  tbuf_cached_t *slot =
      tbuf_cache_slot(table, mask, scope, buffer, index, elem);
  return slot->scope == scope &&
                 (buffer < 0 || slot->buffer_def == defs[buffer]) &&
                 slot->index_def == defs[index]
             ? slot->result
             : -1;
}

static void tbuf_cache_put(tbuf_cached_t *table, size_t mask, size_t scope,
                           const size_t *defs, int buffer, int index,
                           unsigned elem, int result) {
  tbuf_cached_t *slot =
      tbuf_cache_slot(table, mask, scope, buffer, index, elem);
  *slot = (tbuf_cached_t){.scope = scope,
                          .buffer_def = buffer < 0 ? 0 : defs[buffer],
                          .index_def = defs[index],
                          .buffer = buffer,
                          .index = index,
                          .elem = elem,
                          .result = result};
}

static void tbuf_append(nyr_inst_t *out, size_t *len, nyr_inst_t in,
                        nyr_debug_loc_t debug) {
  in.debug = debug;
  out[(*len)++] = in;
}

bool nyr_tbuf_inline(nyr_func_t *f) {
  if (!f || !f->len)
    return true;
  if (!f->data || f->next_value < 0)
    return false;

  /*
   * Preflight the worst case once. All allocations and overflow checks occur
   * before editing the function, so failure leaves every original payload
   * and instruction intact. The output builder runs in O(instruction count).
   */
  size_t extra = 0;
  size_t fresh = 0;
  size_t calls = 0;
  for (size_t i = 0; i < f->len; ++i) {
    bool store = false;
    tbuf_fn_t kind = tbuf_match(f, &f->data[i], &store);
    if (kind == TBUF_FN_NONE)
      continue;
    size_t growth = tbuf_elem_size(kind) == 1 ? 1 : 3;
    if (growth > SIZE_MAX - extra ||
        (store && f->data[i].dst >= 0 && growth + 1 > SIZE_MAX - extra) ||
        (size_t)(INT_MAX - f->next_value) < fresh + growth ||
        calls == SIZE_MAX)
      return false;
    extra += growth + (store && f->data[i].dst >= 0 ? 1 : 0);
    fresh += growth;
    ++calls;
  }
  if (!calls)
    return true;
  if (f->len > SIZE_MAX / sizeof(nyr_inst_t) ||
      extra > SIZE_MAX / sizeof(nyr_inst_t) - f->len)
    return false;

  size_t capacity = f->len + extra;
  nyr_inst_t *out = malloc(capacity * sizeof(*out));
  static int cse_cached = -1;
  if (cse_cached < 0) {
    const char *disabled = getenv("NYTRIX_NO_TBUF_INLINE_CSE");
    cse_cached = (!disabled || !*disabled || strcmp(disabled, "0") == 0 ||
                  strcmp(disabled, "false") == 0 || strcmp(disabled, "off") == 0)
                     ? 1
                     : 0;
  }
  bool cse = cse_cached != 0;
  size_t *defs = NULL;
  int64_t *constants = NULL;
  bool *known = NULL;
  tbuf_cached_t *cache = NULL;
  size_t cache_mask = 0;
  if (cse) {
    size_t values = (size_t)f->next_value;
    size_t slots = 16;
    if (calls > SIZE_MAX / 4) {
      free(out);
      return false;
    }
    while (slots < calls * 4) {
      if (slots > SIZE_MAX / 2) {
        free(out);
        return false;
      }
      slots *= 2;
    }
    if (slots > SIZE_MAX / sizeof(*cache) ||
        values > SIZE_MAX / sizeof(*defs) ||
        values > SIZE_MAX / sizeof(*constants) ||
        values > SIZE_MAX / sizeof(*known)) {
      free(out);
      return false;
    }
    cache = calloc(slots, sizeof(*cache));
    defs = calloc(values ? values : 1, sizeof(*defs));
    constants = malloc((values ? values : 1) * sizeof(*constants));
    known = calloc(values ? values : 1, sizeof(*known));
    cache_mask = slots - 1;
  }
  if (!out || (cse && (!defs || !constants || !known || !cache))) {
    free(out);
    free(defs);
    free(constants);
    free(known);
    free(cache);
    return false;
  }

  size_t len = 0;
  size_t scope = 1;
  int next_value = f->next_value;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_LABEL)
      ++scope;
    bool store = false;
    tbuf_fn_t kind = tbuf_match(f, in, &store);
    if (kind == TBUF_FN_NONE) {
      out[len++] = *in; /* move borrowed symbols/owned operand arrays */
    } else {
      unsigned elem = tbuf_elem_size(kind);
      int address = cse ? tbuf_cache_get(cache, cache_mask, scope, defs, in->a,
                                         in->b, elem)
                        : -1;
      if (address < 0) {
        int offset = in->b;
        /*
         * Zero offset is an identity for every element width, including u8.
         * Keep nonzero byte indices as their original modulo-64-bit ADD.
         */
        if (cse && known[in->b] && constants[in->b] == 0)
          address = in->a;
        if (address < 0 && elem != 1) {
          unsigned shift = elem == 4 ? 2 : 3;
          bool fold = false;
          int64_t scaled = 0;
          if (cse && known[in->b]) {
            int64_t index = constants[in->b];
            if (index >= INT64_MIN / (int64_t)elem &&
                index <= INT64_MAX / (int64_t)elem) {
              scaled = index * (int64_t)elem;
              fold = true;
            }
          }
          if (fold && scaled == 0) {
            address = in->a;
          } else {
            offset = cse ? tbuf_cache_get(cache, cache_mask, scope, defs, -1,
                                           in->b, elem)
                         : -1;
            if (offset < 0) {
              if (fold) {
                offset = next_value++;
                tbuf_append(out, &len, tbuf_make_const(offset, scaled), in->debug);
              } else {
                int amount = next_value++;
                offset = next_value++;
                tbuf_append(out, &len,
                            tbuf_make_const(amount, (int64_t)shift), in->debug);
                tbuf_append(out, &len,
                            tbuf_make(NYIR_SHL_I64, offset, in->b, amount, -1),
                            in->debug);
              }
              if (cse)
                tbuf_cache_put(cache, cache_mask, scope, defs, -1, in->b, elem,
                               offset);
            }
          }
        }
        if (address < 0) {
          address = next_value++;
          tbuf_append(out, &len,
                      tbuf_make(NYIR_ADD_I64, address, in->a, offset, -1),
                      in->debug);
        }
        if (cse)
          tbuf_cache_put(cache, cache_mask, scope, defs, in->a, in->b, elem,
                         address);
      }
      unsigned flags = kind == TBUF_FN_U8   ? NYIR_INST_F_MEM_BYTE
                       : kind == TBUF_FN_I32 ? NYIR_INST_F_MEM_I32
                                              : 0;
      nyr_inst_t repl = tbuf_make(store ? NYIR_STORE_I64 : NYIR_LOAD_I64,
                                  store ? -1 : in->dst, address, -1,
                                  store ? in->c : -1);
      repl.flags = flags;
      repl.scalar_class = kind == TBUF_FN_F32   ? NYIR_SCALAR_F32
                          : kind == TBUF_FN_F64 ? NYIR_SCALAR_F64
                                                : NYIR_SCALAR_I64_RAW;
      repl.effects = nyr_inst_effects(&repl);
      tbuf_append(out, &len, repl, in->debug);
      if (store && in->dst >= 0) {
        nyr_inst_t copy = tbuf_make(NYIR_COPY, in->dst, in->a, -1, -1);
        copy.scalar_class = in->scalar_class;
        copy.semantic_ownership = in->semantic_ownership;
        copy.semantic_mutable = in->semantic_mutable;
        tbuf_append(out, &len, copy, in->debug);
      }
    }
    if (cse && in->dst >= 0 && in->dst < f->next_value) {
      int dst = in->dst;
      bool copied = in->op == NYIR_COPY && in->a >= 0 &&
                    in->a < f->next_value && known[in->a];
      int64_t copied_value = copied ? constants[in->a] : 0;
      defs[dst] = i + 1;
      known[dst] = in->op == NYIR_CONST_I64 || copied;
      if (known[dst])
        constants[dst] = in->op == NYIR_CONST_I64 ? in->imm : copied_value;
    }
    if (in->op == NYIR_BR || in->op == NYIR_BR_IF || in->op == NYIR_RET ||
        in->op == NYIR_BR_INDIRECT)
      ++scope;
  }

  /*
   * Commit in one move. Unchanged instructions retain their owned payloads;
   * rewritten calls were screened to have none.
   */
  free(f->data);
  f->data = out;
  f->len = len;
  f->cap = capacity;
  f->next_value = next_value;
  free(defs);
  free(constants);
  free(known);
  free(cache);
  return true;
}
