/*
 * NYIR init: bootstraps the NYIR subsystem by amalgamating core,
 * binary, eval, verify, ssa, regalloc, machine, and isle sources.
 */
#include "base/common.h"
#include "base/compat.h"
#include "base/debug.h"
#include "base/util.h"
#include "code/backend/core/internal.h"
#include "code/backend/core/nyr.h"
#include "code/backend/mach/object.h"
#include <inttypes.h>
#include <nyr/ir.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifndef _WIN32
#include <pthread.h>
#endif

const char *nyr_scalar_class_name(nyr_scalar_class_t scalar_class) {
  switch (scalar_class) {
  case NYIR_SCALAR_I64_RAW:
    return "i64-raw";
  case NYIR_SCALAR_F32:
    return "f32";
  case NYIR_SCALAR_F64:
    return "f64";
  case NYIR_SCALAR_I64_TAGGED:
    return "i64-tagged";
  case NYIR_SCALAR_STRING:
    return "string";
  case NYIR_SCALAR_TYPED_BUFFER:
    return "typed-buffer";
  case NYIR_SCALAR_OBJECT:
    return "object";
  case NYIR_SCALAR_POINTER:
    return "pointer";
  case NYIR_SCALAR_CLOSURE:
    return "closure";
  case NYIR_SCALAR_AGGREGATE:
    return "aggregate";
  case NYIR_SCALAR_UNKNOWN:
  default:
    return "unknown";
  }
}

bool nyr_call_args(const nyr_inst_t *in, int value_count, int *args,
                   size_t args_cap, int *argc_out, char *err, size_t err_len) {
  if (!in || in->op != NYIR_CALL || !args || !argc_out) {
    if (err && err_len)
      snprintf(err, err_len, "native NYIR call: invalid input");
    return false;
  }
  if (in->imm < 0 || in->imm > NYIR_CALL_MAX_ARGS ||
      (uint64_t)in->imm > args_cap) {
    if (err && err_len)
      snprintf(err, err_len,
               "native NYIR call: argument count %lld exceeds capacity %zu", (long long)in->imm,
               args_cap);
    return false;
  }
  int argc = (int)in->imm;
  const int inline_args[] = {in->a, in->b, in->c, in->d, in->e, in->f};
  for (int i = 0; i < argc; ++i) {
    int value = i < 6 ? inline_args[i]
                : in->extra_args && (size_t)(i - 6) < in->extra_args_len
                    ? in->extra_args[i - 6]
                    : -1;
    if (value < 0 || value >= value_count) {
      if (err && err_len)
        snprintf(err, err_len,
                 "native NYIR call: invalid argument %d value v%d", i, value);
      return false;
    }
    args[i] = value;
  }
  *argc_out = argc;
  return true;
}

/*
 * A single opcode fact table serves both full and incremental inference.
 * Most instructions are integer-only: one indexed load replaces repeated
 * opcode-class predicates and avoids walking roots for zero facts.
 */
typedef struct {
  unsigned char dst, a, b, c, stored;
  /*
   * Make the immutable opcode record a single zero-testable word.
   */
  unsigned char reserved[3];
} nyr_type_facts_t;
_Static_assert(sizeof(nyr_type_facts_t) == sizeof(uint64_t),
               "opcode facts must fit one word");
#define TYPE_RESULT(op, t) [op] = {.dst = (t)}
#define TYPE_BINARY(op, t) [op] = {.dst = (t), .a = (t), .b = (t)}
#define TYPE_TERNARY(op, t) [op] = {.dst = (t), .a = (t), .b = (t), .c = (t)}
#define TYPE_STORE(op, t) [op] = {.stored = (t)}
static const nyr_type_facts_t nyr_type_op_facts[NYIR_OP_COUNT] = {
    TYPE_RESULT(NYIR_CONST_F64, 1),
    TYPE_RESULT(NYIR_I64_TO_F64, 1),
    TYPE_BINARY(NYIR_ADD_F64, 1), TYPE_BINARY(NYIR_SUB_F64, 1),
    TYPE_BINARY(NYIR_MUL_F64, 1), TYPE_BINARY(NYIR_DIV_F64, 1),
    TYPE_BINARY(NYIR_SQRT_F64, 1), TYPE_BINARY(NYIR_SIN_F64, 1),
    TYPE_BINARY(NYIR_COS_F64, 1),
    [NYIR_CMP_F64] = {.a = 1, .b = 1},
    [NYIR_F32_TO_F64] = {.dst = 1, .a = 2, .b = 2},
    TYPE_RESULT(NYIR_CONST_F32, 2),
    TYPE_RESULT(NYIR_I64_TO_F32, 2),
    TYPE_BINARY(NYIR_ADD_F32, 2), TYPE_BINARY(NYIR_SUB_F32, 2),
    TYPE_BINARY(NYIR_MUL_F32, 2), TYPE_BINARY(NYIR_DIV_F32, 2),
    [NYIR_CMP_F32] = {.a = 2, .b = 2},
    [NYIR_F64_TO_F32] = {.dst = 2, .a = 1, .b = 1},
    TYPE_RESULT(NYIR_VEC4_LOAD_I64, 4), TYPE_RESULT(NYIR_VEC4_SET1_I64, 4),
    TYPE_BINARY(NYIR_VEC4_ADD_I64, 4), TYPE_BINARY(NYIR_VEC4_SUB_I64, 4),
    TYPE_BINARY(NYIR_VEC4_AND_I64, 4), TYPE_BINARY(NYIR_VEC4_OR_I64, 4),
    TYPE_BINARY(NYIR_VEC4_XOR_I64, 4), TYPE_BINARY(NYIR_VEC4_SHL_I64, 4),
    TYPE_BINARY(NYIR_VEC4_SAR_I64, 4),
    [NYIR_VEC4_REDUCE_ADD_I64] = {.b = 4}, TYPE_STORE(NYIR_VEC4_STORE_I64, 4),
    TYPE_RESULT(NYIR_VEC8_LOAD_I64, 36), TYPE_RESULT(NYIR_VEC8_SET1_I64, 36),
    [NYIR_VEC8_GATHER_I64] = {.dst = 36, .b = 36},
    TYPE_BINARY(NYIR_VEC8_ADD_I64, 36), TYPE_BINARY(NYIR_VEC8_SUB_I64, 36),
    TYPE_BINARY(NYIR_VEC8_AND_I64, 36), TYPE_BINARY(NYIR_VEC8_OR_I64, 36),
    TYPE_BINARY(NYIR_VEC8_XOR_I64, 36), TYPE_BINARY(NYIR_VEC8_MUL_I64, 36),
    TYPE_BINARY(NYIR_VEC8_SAR_I64, 36), TYPE_BINARY(NYIR_VEC8_SHR_I64, 36),
    TYPE_BINARY(NYIR_VEC8_SHL_I64, 36), TYPE_BINARY(NYIR_VEC8_CMP_I64, 36),
    TYPE_TERNARY(NYIR_VEC8_SELECT_I64, 36), TYPE_BINARY(NYIR_VEC8_DIV_CONST_I64, 36),
    [NYIR_VEC8_REDUCE_ADD_I64] = {.b = 36}, TYPE_STORE(NYIR_VEC8_STORE_I64, 36),
    TYPE_RESULT(NYIR_VEC4_LOAD_F64, 64), TYPE_RESULT(NYIR_VEC4_SET1_F64, 64),
    TYPE_BINARY(NYIR_VEC4_ADD_F64, 64), TYPE_BINARY(NYIR_VEC4_SUB_F64, 64),
    TYPE_BINARY(NYIR_VEC4_MUL_F64, 64), TYPE_BINARY(NYIR_VEC4_DIV_F64, 64),
    TYPE_TERNARY(NYIR_VEC4_FMA_F64, 64), TYPE_BINARY(NYIR_VEC4_SHUFFLE_F64, 64),
    [NYIR_VEC4_REDUCE_ADD_F64] = {.dst = 1, .a = 1, .b = 64},
    TYPE_STORE(NYIR_VEC4_STORE_F64, 64),
    [NYIR_VEC4_I64_TO_F64] = {.dst = 64, .a = 36},
    TYPE_RESULT(NYIR_VEC8_LOAD_F32, 16), TYPE_RESULT(NYIR_VEC8_SET1_F32, 16),
    TYPE_BINARY(NYIR_VEC8_ADD_F32, 16), TYPE_BINARY(NYIR_VEC8_SUB_F32, 16),
    TYPE_BINARY(NYIR_VEC8_MUL_F32, 16), TYPE_BINARY(NYIR_VEC8_DIV_F32, 16),
    TYPE_TERNARY(NYIR_VEC8_FMA_F32, 16), TYPE_BINARY(NYIR_VEC8_SHUFFLE_F32, 16),
    TYPE_STORE(NYIR_VEC8_STORE_F32, 16),
};
#undef TYPE_RESULT
#undef TYPE_BINARY
#undef TYPE_TERNARY
#undef TYPE_STORE

static inline unsigned char nyr_scalar_type_bits(nyr_scalar_class_t c) {
  return c == NYIR_SCALAR_F64 ? 1u : c == NYIR_SCALAR_F32 ? 2u : 0u;
}

static inline nyr_type_facts_t nyr_type_facts(const nyr_inst_t *in) {
  nyr_type_facts_t facts = (unsigned)in->op < NYIR_OP_COUNT
                              ? nyr_type_op_facts[in->op]
                              : (nyr_type_facts_t){0};
  facts.dst |= nyr_scalar_type_bits(in->scalar_class);
  if (in->op == NYIR_CAPTURE_RET && in->imm >= 10 && in->imm <= 13)
    facts.dst |= 4u;
  return facts;
}

static size_t nyr_type_root(size_t *parents, size_t node) {
  size_t root = node;
  while (parents[root] != root)
    root = parents[root];
  while (parents[node] != node) {
    size_t next = parents[node];
    parents[node] = root;
    node = next;
  }
  return root;
}

static void nyr_type_union(size_t *parents, size_t left, size_t right) {
  left = nyr_type_root(parents, left);
  right = nyr_type_root(parents, right);
  if (left != right)
    parents[right] = left;
}

void nyr_type_map_free(nyr_type_map_t *map) {
  if (!map)
    return;
  free(map->storage);
  *map = (nyr_type_map_t){0};
}

static bool nyr_type_has_typed_values(const nyr_func_t *nyir,
                                      size_t param_count) {
  for (size_t i = 0; i < param_count; ++i)
    if (nyir->param_types[i] == NYIR_PARAM_F64 ||
        nyir->param_types[i] == NYIR_PARAM_F32)
      return true;
  for (size_t i = 0; i < nyir->len; ++i) {
    const nyr_inst_t *in = &nyir->data[i];
    if (nyr_scalar_type_bits(in->scalar_class) ||
        (in->op == NYIR_CAPTURE_RET && in->imm >= 10 && in->imm <= 13))
      return true;
    if ((unsigned)in->op < NYIR_OP_COUNT) {
      uint64_t bits;
      memcpy(&bits, &nyr_type_op_facts[in->op], sizeof(bits));
      if (bits)
        return true;
    }
  }
  return false;
}

/*
 * Union-find over value/local nodes plus the class bits of every root: the
 * part of the type map that answers a query. nyr_type_map_init scatters it
 * into flag arrays; nyr_type_roots_* answer single values from it directly.
 */
static bool nyr_type_roots_fill(size_t value_count, const nyr_func_t *nyir,
                                size_t local_count, size_t param_count,
                                size_t *parents, unsigned char *root_types) {
  const nyr_inst_t *data = nyir->data;
  size_t len = nyir->len;
  /*
   * Copies and unclassified local loads/stores preserve type. An explicit
   * scalar_class on a local access is the representation contract for that
   * value; do not let a different store on another control-flow path widen
   * that value through the shared slot. Collapse compatible constraints once
   * so long chains remain near-linear instead of rescanning the function.
   */
  for (size_t i = 0; i < len; ++i) {
    const nyr_inst_t *in = &data[i];
    switch (in->op) {
    case NYIR_COPY:
      if (in->dst >= 0 && in->a >= 0 && in->dst != in->a &&
          (size_t)in->dst < value_count && (size_t)in->a < value_count)
        nyr_type_union(parents, (size_t)in->dst, (size_t)in->a);
      break;
    case NYIR_PHI:
      if (in->phi_incoming_len && !in->phi_incoming)
        return false;
      if (in->dst >= 0 && (size_t)in->dst < value_count) {
        for (size_t k = 0; k < in->phi_incoming_len; ++k) {
          int incoming = in->phi_incoming[k].value;
          if (incoming >= 0 && (size_t)incoming < value_count &&
              incoming != in->dst)
            nyr_type_union(parents, (size_t)in->dst, (size_t)incoming);
        }
      }
      break;
    case NYIR_LOAD_LOCAL:
      if (in->scalar_class == NYIR_SCALAR_UNKNOWN && in->dst >= 0 &&
          in->imm >= 0 && (size_t)in->dst < value_count &&
          (uint64_t)in->imm < local_count)
        nyr_type_union(parents, (size_t)in->dst, value_count + (size_t)in->imm);
      break;
    case NYIR_STORE_LOCAL:
      if (in->scalar_class == NYIR_SCALAR_UNKNOWN && in->a >= 0 &&
          in->imm >= 0 && (size_t)in->a < value_count &&
          (uint64_t)in->imm < local_count)
        nyr_type_union(parents, (size_t)in->a, value_count + (size_t)in->imm);
      break;
    default:
      break;
    }
  }

  for (size_t i = 0; i < param_count; ++i) {
    if (nyir->param_types[i] == NYIR_PARAM_F64)
      root_types[nyr_type_root(parents, value_count + i)] |= 1u;
    else if (nyir->param_types[i] == NYIR_PARAM_F32)
      root_types[nyr_type_root(parents, value_count + i)] |= 2u;
  }

  for (size_t i = 0; i < len; ++i) {
    const nyr_inst_t *in = &data[i];
    nyr_op_t op = in->op;
    /*
     * A classified store declares the slot's carrier on that path. Seed the
     * local root with it so an unclassified load in a merge block (where the
     * reaching store lives in a predecessor) still observes the float fact.
     */
    if (op == NYIR_STORE_LOCAL) {
      if (in->a >= 0 && in->imm >= 0 && (uint64_t)in->imm < local_count) {
        if (in->scalar_class == NYIR_SCALAR_F64)
          root_types[nyr_type_root(parents, value_count + (size_t)in->imm)] |=
              1u;
        else if (in->scalar_class == NYIR_SCALAR_F32)
          root_types[nyr_type_root(parents, value_count + (size_t)in->imm)] |=
              2u;
      }
      continue;
    }
    nyr_type_facts_t facts = nyr_type_facts(in);
    if ((facts.dst | facts.a | facts.b | facts.c | facts.stored) == 0)
      continue;
#define ADD_FACT(v, bits)                                                        \
    do {                                                                         \
      if ((bits) && (v) >= 0 && (size_t)(v) < value_count)                       \
        root_types[nyr_type_root(parents, (size_t)(v))] |= (bits);               \
    } while (0)
    ADD_FACT(in->dst, facts.dst);
    ADD_FACT(in->a, facts.a);
    ADD_FACT(in->b, facts.b);
    ADD_FACT(in->c, facts.c);
    if (facts.stored) {
      int stored = in->b >= 0 ? in->b : in->c;
      ADD_FACT(stored, facts.stored);
    }
#undef ADD_FACT
  }
  return true;
}

bool nyr_type_map_init(nyr_type_map_t *map, const nyr_func_t *nyir,
                       size_t local_count) {
  if (!map || !nyir)
    return false;
  if (nyir->next_value < 0 || (nyir->len && !nyir->data) ||
      (nyir->param_count && !nyir->param_types))
    return false;
  *map = (nyr_type_map_t){.value_count = (size_t)nyir->next_value,
                          .local_count = local_count};
  size_t flag_count = map->value_count + local_count;
  if (flag_count < map->value_count ||
      flag_count > SIZE_MAX / (14 * sizeof(bool))) {
    nyr_type_map_free(map);
    return false;
  }

  size_t param_count =
      nyir->param_count < local_count ? nyir->param_count : local_count;
  bool has_typed_values = nyr_type_has_typed_values(nyir, param_count);
  if (!has_typed_values) {
    if (!flag_count)
      return true;
    map->storage = calloc(flag_count, sizeof(bool));
    if (!map->storage) {
      nyr_type_map_free(map);
      return false;
    }
    /*
     * Untyped maps contain no set bits. Keep every indexed view valid while
     * sharing one zeroed value/local region instead of allocating and clearing
     * fourteen independent flag arrays for every ordinary scalar function.
     */
    bool *value_flags = map->storage;
    bool *local_flags = map->storage + map->value_count;
    map->value_f64 = map->value_f32 = map->value_v128_i64 =
        map->value_v256_i64 = map->value_v128_f64 = map->value_v128_f32 =
            map->value_v256_f64 = value_flags;
    map->local_f64 = map->local_f32 = map->local_v128_i64 =
        map->local_v256_i64 = map->local_v128_f64 = map->local_v128_f32 =
            map->local_v256_f64 = local_flags;
    return true;
  }

  size_t node_count = flag_count;
  if (node_count > SIZE_MAX / (sizeof(size_t) + sizeof(unsigned char))) {
    nyr_type_map_free(map);
    return false;
  }
  void *workspace =
      node_count ? malloc(node_count * (sizeof(size_t) + sizeof(unsigned char)))
                 : NULL;
  if (node_count && !workspace) {
    nyr_type_map_free(map);
    return false;
  }
  size_t *parents = workspace;
  unsigned char *root_types =
      node_count ? (unsigned char *)(parents + node_count) : NULL;
  if (node_count)
    memset(root_types, 0, node_count * sizeof(*root_types));
  for (size_t i = 0; i < node_count; ++i)
    parents[i] = i;

  if (!nyr_type_roots_fill(map->value_count, nyir, local_count, param_count,
                           parents, root_types)) {
    free(workspace);
    nyr_type_map_free(map);
    return false;
  }

  /*
   * A function usually carries only one or two scalar or vector classes. Give
   * each class that actually occurs its own flag region and let every unused
   * class share one zeroed region, instead of always zeroing 14 full-size
   * arrays. The scatter below skips unused classes entirely.
   */
  unsigned used_classes = 0;
  for (size_t i = 0; i < node_count; ++i)
    used_classes |= root_types[i];
  used_classes &= 0x7Fu;
  /*
   * The class bits above (1 f64, 2 f32, 4 v128.i64, 8 v128.f64, 16 v128.f32,
   * 32 v256.i64, 64 v256.f64) are not in the order of the flag arrays below,
   * so index the used mask through this table. Indexing it by array position
   * gave a used class the shared "unused" region, and a later class's false
   * store overwrote it: a 256-bit vector value then read back as 128-bit and
   * failed machine lowering (the `binary` benchmark's vectorized `x / 2`).
   */
  static const unsigned class_bit[7] = {1u, 2u, 4u, 32u, 8u, 16u, 64u};
  bool **value_flags[] = {&map->value_f64,      &map->value_f32,
                          &map->value_v128_i64, &map->value_v256_i64,
                          &map->value_v128_f64, &map->value_v128_f32,
                          &map->value_v256_f64};
  bool **local_flags[] = {&map->local_f64,      &map->local_f32,
                          &map->local_v128_i64, &map->local_v256_i64,
                          &map->local_v128_f64, &map->local_v128_f32,
                          &map->local_v256_f64};
  if (flag_count) {
    size_t class_slots = 0;
    for (unsigned c = 0; c < 7; ++c)
      class_slots += (used_classes & class_bit[c]) ? 1u : 0u;
    size_t regions = class_slots + (class_slots < 7 ? 1 : 0);
    if (regions > SIZE_MAX / flag_count) {
      free(workspace);
      nyr_type_map_free(map);
      return false;
    }
    map->storage = malloc(regions * flag_count * sizeof(bool));
    if (!map->storage) {
      free(workspace);
      nyr_type_map_free(map);
      return false;
    }
    bool *unused_region =
        class_slots < 7 ? map->storage + class_slots * flag_count : NULL;
    if (unused_region)
      memset(unused_region, 0, flag_count * sizeof(bool));
    size_t next_region = 0;
    for (unsigned c = 0; c < 7; ++c) {
      bool *region = (used_classes & class_bit[c])
                         ? map->storage + next_region++ * flag_count
                         : unused_region;
      *value_flags[c] = region;
      *local_flags[c] = region + map->value_count;
    }
  }
  if ((map->value_count &&
       (!map->value_f64 || !map->value_f32 || !map->value_v128_i64 ||
        !map->value_v256_i64 || !map->value_v128_f64 || !map->value_v128_f32 ||
        !map->value_v256_f64)) ||
      (local_count &&
       (!map->local_f64 || !map->local_f32 || !map->local_v128_i64 ||
        !map->local_v256_i64 || !map->local_v128_f64 || !map->local_v128_f32 ||
        !map->local_v256_f64))) {
    free(workspace);
    nyr_type_map_free(map);
    return false;
  }

  /*
   * Flatten once, then scatter only the classes actually used. Root nodes
   * retain their original bits, so filling non-root entries is safe. The
   * contiguous flag stores are amenable to host compiler auto-vectorization.
   */
  for (size_t i = 0; i < node_count; ++i)
    root_types[i] = root_types[nyr_type_root(parents, i)];
  for (unsigned c = 0; c < 7; ++c) {
    unsigned mask = class_bit[c];
    if (!(used_classes & mask))
      continue;
    bool *region = *value_flags[c];
    for (size_t i = 0; i < node_count; ++i)
      region[i] = (root_types[i] & mask) != 0;
  }
  free(workspace);
  return true;
}

/*
 * Per-thread workspace reused across queries: lowering asks the class of one
 * value at a time, hundreds of thousands of times per large program, and
 * building, scattering and freeing a whole flag map per question dominated
 * the serial lowering stage.
 */

/*
 * Incremental single-value class query for code that asks while it is still
 * appending instructions (the Nytrix lowerer asks hundreds of thousands of
 * times per program; recomputing the union-find for each question was 14%
 * of a large serial compile). The per-thread state covers a prefix of the
 * function. Every query re-validates that prefix against a compact snapshot
 * of the fields the analysis reads, since callers rewrite earlier
 * instructions in place (PHI incoming lists, stamped classes). Any change
 * rebuilds from scratch; otherwise only the new tail is folded in. Unions
 * merge class bits, so the result equals nyr_type_map_init's value flags.
 * Nodes interleave values (2v) and locals (2l+1) so either side can grow.
 */
#define TI_V(v) (2u * (v))
#define TI_L(l) (2u * (l) + 1u)
#define TI_SNAP_WORDS 9u
typedef struct {
  size_t *roots_ws;
  size_t roots_ws_nodes;
  uint32_t *parent;
  /*
   * Low byte: class bits. High byte: union-by-rank depth bound.
   */
  uint16_t *state;
  size_t node_cap;
  uint32_t *snap;
  size_t snap_cap;
  size_t len;
  nyr_param_type_t *param_types;
  size_t param_count, param_cap, value_count;
  int *phi_values;
  size_t phi_len, phi_cap;
  const nyr_func_t *owner;
  uint64_t owner_epoch;
  bool valid;
  size_t node_used; /* nodes [0, node_used) may differ from identity */
  /*
   * Temporary folding of the unstable tail: no path compression, every
   * write logged for rollback.
   */
  bool temp, undo_failed;
  uint32_t *undo; /* triples: node, old parent, old rank/class state */
  size_t undo_len, undo_cap;
} nyr_type_workspace_t;

static _Thread_local nyr_type_workspace_t *nyr_type_ws;
#define g_ti (*nyr_type_ws)
#define nyr_type_roots_ws (nyr_type_ws->roots_ws)
#define nyr_type_roots_ws_nodes (nyr_type_ws->roots_ws_nodes)

/*
 * The key owns the actual workspace, including on Windows fiber switches.
 * Destruction must not depend on whichever fiber happens to be current.
 */
static void nyr_type_workspace_release(nyr_type_workspace_t *ws) {
  if (!ws)
    return;
  if (nyr_type_ws == ws)
    nyr_type_ws = NULL;
  free(ws->roots_ws);
  free(ws->parent);
  free(ws->state);
  free(ws->snap);
  free(ws->param_types);
  free(ws->phi_values);
  free(ws->undo);
  free(ws);
}

#ifndef _WIN32
static pthread_key_t nyr_type_cleanup_key;
static pthread_once_t nyr_type_cleanup_once = PTHREAD_ONCE_INIT;
static bool nyr_type_cleanup_key_ready;
static void nyr_type_thread_destructor(void *value) {
  nyr_type_workspace_release(value);
}
static void nyr_type_make_cleanup_key(void) {
  nyr_type_cleanup_key_ready =
      pthread_key_create(&nyr_type_cleanup_key, nyr_type_thread_destructor) == 0;
}
static bool nyr_type_register_cleanup(void) {
  if (nyr_type_ws)
    return true;
  if (pthread_once(&nyr_type_cleanup_once, nyr_type_make_cleanup_key) != 0 ||
      !nyr_type_cleanup_key_ready)
    return false;
  nyr_type_workspace_t *ws = calloc(1, sizeof(*ws));
  if (!ws)
    return false;
  if (pthread_setspecific(nyr_type_cleanup_key, ws) != 0) {
    free(ws);
    return false;
  }
  nyr_type_ws = ws;
  return true;
}
#else
static INIT_ONCE nyr_type_cleanup_once = INIT_ONCE_STATIC_INIT;
static DWORD nyr_type_cleanup_key = FLS_OUT_OF_INDEXES;
static VOID CALLBACK nyr_type_thread_destructor(PVOID value) {
  nyr_type_workspace_release(value);
}
static BOOL CALLBACK nyr_type_make_cleanup_key(PINIT_ONCE once, PVOID param,
                                               PVOID *context) {
  (void)once;
  (void)param;
  (void)context;
  nyr_type_cleanup_key = FlsAlloc(nyr_type_thread_destructor);
  return nyr_type_cleanup_key != FLS_OUT_OF_INDEXES;
}
static bool nyr_type_register_cleanup(void) {
  if (!InitOnceExecuteOnce(&nyr_type_cleanup_once, nyr_type_make_cleanup_key,
                           NULL, NULL))
    return false;
  nyr_type_workspace_t *ws = FlsGetValue(nyr_type_cleanup_key);
  if (!ws) {
    ws = calloc(1, sizeof(*ws));
    if (!ws)
      return false;
    if (!FlsSetValue(nyr_type_cleanup_key, ws)) {
      free(ws);
      return false;
    }
  }
  nyr_type_ws = ws;
  return true;
}
#endif

static bool ti_log(uint32_t node) {
  if (g_ti.undo_failed)
    return false;
  if (g_ti.undo_len + 3 > g_ti.undo_cap) {
    if (g_ti.undo_cap > SIZE_MAX / (2 * sizeof(uint32_t))) {
      g_ti.undo_failed = true;
      return false;
    }
    size_t cap = g_ti.undo_cap ? g_ti.undo_cap * 2 : 768;
    uint32_t *u = realloc(g_ti.undo, cap * sizeof(*u));
    if (!u) {
      g_ti.undo_failed = true;
      return false;
    }
    g_ti.undo = u;
    g_ti.undo_cap = cap;
  }
  g_ti.undo[g_ti.undo_len++] = node;
  g_ti.undo[g_ti.undo_len++] = g_ti.parent[node];
  g_ti.undo[g_ti.undo_len++] = g_ti.state[node];
  return true;
}

static void ti_rollback(void) {
  while (g_ti.undo_len >= 3) {
    g_ti.undo_len -= 3;
    uint32_t node = g_ti.undo[g_ti.undo_len];
    g_ti.parent[node] = g_ti.undo[g_ti.undo_len + 1];
    g_ti.state[node] = (uint16_t)g_ti.undo[g_ti.undo_len + 2];
  }
  g_ti.undo_len = 0;
}

static uint32_t ti_root(size_t node) {
  uint32_t r = (uint32_t)node;
  while (g_ti.parent[r] != r)
    r = g_ti.parent[r];
  if (g_ti.temp)
    return r;
  uint32_t x = (uint32_t)node;
  while (g_ti.parent[x] != r) {
    uint32_t next = g_ti.parent[x];
    g_ti.parent[x] = r;
    x = next;
  }
  return r;
}

static void ti_union(size_t a, size_t b) {
  uint32_t ra = ti_root(a), rb = ti_root(b);
  if (ra == rb)
    return;
  /*
   * Without rank balancing, an append-only COPY chain repeatedly makes
   * the newest value its root. Temporary queries cannot compress those
   * paths without logging writes, so old values can cost linear time.
   */
  unsigned rank_a = g_ti.state[ra] >> 8, rank_b = g_ti.state[rb] >> 8;
  if (rank_a < rank_b) {
    uint32_t swap = ra;
    ra = rb;
    rb = swap;
    unsigned rank = rank_a;
    rank_a = rank_b;
    rank_b = rank;
  }
  if (g_ti.temp && (!ti_log(rb) || !ti_log(ra)))
    return;
  g_ti.parent[rb] = ra;
  g_ti.state[ra] = (uint16_t)(((rank_a + (rank_a == rank_b)) << 8) |
                            ((g_ti.state[ra] | g_ti.state[rb]) & 0xffu));
}

static void ti_or(size_t node, unsigned bits) {
  if (g_ti.temp && (g_ti.state[node] | bits) != g_ti.state[node] &&
      !ti_log((uint32_t)node))
    return;
  g_ti.state[node] |= (uint16_t)bits;
}

static bool ti_reserve_nodes(size_t need) {
  if (need > UINT32_MAX || need > SIZE_MAX / sizeof(uint32_t))
    return false;
  if (need > g_ti.node_used)
    g_ti.node_used = need;
  if (need <= g_ti.node_cap)
    return true;
  size_t cap = g_ti.node_cap ? g_ti.node_cap : 1024;
  while (cap < need) {
    if (cap > UINT32_MAX / 2u || cap > SIZE_MAX / (2 * sizeof(uint32_t))) {
      cap = need;
      break;
    }
    cap *= 2;
  }
  uint32_t *parent = realloc(g_ti.parent, cap * sizeof(*parent));
  if (!parent)
    return false;
  g_ti.parent = parent;
  uint16_t *state = realloc(g_ti.state, cap * sizeof(*state));
  if (!state)
    return false;
  g_ti.state = state;
  for (size_t i = g_ti.node_cap; i < cap; ++i) {
    g_ti.parent[i] = (uint32_t)i;
    g_ti.state[i] = 0;
  }
  g_ti.node_cap = cap;
  return true;
}

static void ti_pack(const nyr_inst_t *in, uint32_t *w) {
  w[0] = (uint32_t)in->op;
  w[1] = (uint32_t)in->dst;
  w[2] = (uint32_t)in->a;
  w[3] = (uint32_t)in->b;
  w[4] = (uint32_t)in->c;
  w[5] = (uint32_t)in->scalar_class;
  w[6] = (uint32_t)(uint64_t)in->imm;
  w[7] = (uint32_t)((uint64_t)in->imm >> 32);
  w[8] = in->op == NYIR_PHI ? (uint32_t)in->phi_incoming_len : 0;
}

static inline bool ti_snap_matches(const nyr_inst_t *in, const uint32_t *w) {
  uint64_t imm = (uint64_t)in->imm;
  uint32_t phi_len = in->op == NYIR_PHI ? (uint32_t)in->phi_incoming_len : 0u;
  uint32_t diff = (w[0] ^ (uint32_t)in->op) | (w[1] ^ (uint32_t)in->dst) |
                  (w[2] ^ (uint32_t)in->a) | (w[3] ^ (uint32_t)in->b) |
                  (w[4] ^ (uint32_t)in->c) |
                  (w[5] ^ (uint32_t)in->scalar_class) |
                  (w[6] ^ (uint32_t)imm) | (w[7] ^ (uint32_t)(imm >> 32)) |
                  (w[8] ^ phi_len);
  return diff == 0u;
}

static void ti_reset(void) {
  for (size_t i = 0; i < g_ti.node_used && i < g_ti.node_cap; ++i) {
    g_ti.parent[i] = (uint32_t)i;
    g_ti.state[i] = 0;
  }
  g_ti.len = 0;
  g_ti.phi_len = 0;
  g_ti.owner = NULL;
  g_ti.owner_epoch = 0;
  g_ti.undo_failed = false;
  g_ti.node_used = 0;
  g_ti.valid = false;
}

/*
 * Returns false when an operand is outside [0, value_count): the caller then
 * uses the full map, which ignores such operands.
 */
static bool ti_fold(const nyr_inst_t *in, size_t value_count) {
  int ops[4] = {in->dst, in->a, in->b, in->c};
  for (int k = 0; k < 4; ++k)
    if (ops[k] >= 0 && (size_t)ops[k] >= value_count)
      return false;
  if (in->op == NYIR_PHI &&
      (in->phi_incoming_len > UINT32_MAX ||
       (in->phi_incoming_len && !in->phi_incoming)))
    return false;
  if (in->op == NYIR_PHI)
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].value >= 0 &&
          (size_t)in->phi_incoming[k].value >= value_count)
        return false;
  size_t need = TI_V(value_count) + 2u;
  if ((in->op == NYIR_LOAD_LOCAL || in->op == NYIR_STORE_LOCAL ||
       in->op == NYIR_ADDR_LOCAL) && in->imm >= 0) {
    if ((uint64_t)in->imm >= UINT32_MAX / 2u)
      return false;
    if (TI_L((size_t)in->imm) + 1u > need)
      need = TI_L((size_t)in->imm) + 1u;
  }
  if (!ti_reserve_nodes(need))
    return false;
  if (in->op == NYIR_COPY && in->dst >= 0 && in->a >= 0)
    ti_union(TI_V((size_t)in->dst), TI_V((size_t)in->a));
  if (in->op == NYIR_PHI && in->dst >= 0)
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].value >= 0)
        ti_union(TI_V((size_t)in->dst),
                 TI_V((size_t)in->phi_incoming[k].value));
  if (in->op == NYIR_LOAD_LOCAL && in->scalar_class == NYIR_SCALAR_UNKNOWN &&
      in->dst >= 0 && in->imm >= 0)
    ti_union(TI_V((size_t)in->dst), TI_L((size_t)in->imm));
  if (in->op == NYIR_STORE_LOCAL && in->scalar_class == NYIR_SCALAR_UNKNOWN &&
      in->a >= 0 && in->imm >= 0)
    ti_union(TI_V((size_t)in->a), TI_L((size_t)in->imm));
  if (in->op == NYIR_STORE_LOCAL) {
    if (in->a >= 0 && in->imm >= 0) {
      unsigned bits = nyr_scalar_type_bits(in->scalar_class);
      if (bits)
        ti_or(ti_root(TI_L((size_t)in->imm)), bits);
    }
    return !g_ti.undo_failed;
  }
  nyr_type_facts_t facts = nyr_type_facts(in);
#define TI_ADD_FACT(v, bits)                                                     \
  do {                                                                           \
    if ((bits) && (v) >= 0)                                                      \
      ti_or(ti_root(TI_V((size_t)(v))), (bits));                                 \
  } while (0)
  TI_ADD_FACT(in->dst, facts.dst);
  TI_ADD_FACT(in->a, facts.a);
  TI_ADD_FACT(in->b, facts.b);
  TI_ADD_FACT(in->c, facts.c);
  int stored = in->b >= 0 ? in->b : in->c;
  TI_ADD_FACT(stored, facts.stored);
#undef TI_ADD_FACT
  return !g_ti.undo_failed;
}

/*
 * Exact PHI values and parameter types are part of the cache identity.
 */
static bool ti_grow(void **ptr, size_t *capacity, size_t need, size_t width) {
  if (need <= *capacity)
    return true;
  if (need > SIZE_MAX / width)
    return false;
  size_t cap = *capacity ? *capacity : 32;
  while (cap < need) {
    if (cap > SIZE_MAX / width / 2) {
      cap = need;
      break;
    }
    cap *= 2;
  }
  void *next = realloc(*ptr, cap * width);
  if (!next)
    return false;
  *ptr = next;
  *capacity = cap;
  return true;
}

/*
 * Replace nyr_type_value_bits_incremental (lines 831-937)
 */
int nyr_type_value_bits_incremental(const nyr_func_t *nyir, int value) {
  if (!nyir || value < 0 || value >= nyir->next_value)
    return 0;
  if ((nyir->param_count && !nyir->param_types) ||
      (nyir->len && !nyir->data) ||
      nyir->param_count >= UINT32_MAX / 2u ||
      nyir->param_count > SIZE_MAX / sizeof(*nyir->param_types) ||
      (size_t)nyir->next_value >= UINT32_MAX / 2u)
    return -1;
  if (!nyr_type_register_cleanup())
    return -1;
  size_t value_count = (size_t)nyir->next_value;
  const nyr_inst_t *data = nyir->data;
  size_t len = nyir->len;
  bool reuse = g_ti.valid && g_ti.owner == NULL && g_ti.len <= len &&
               value_count >= g_ti.value_count &&
               g_ti.param_count == nyir->param_count &&
               (!nyir->param_count ||
                memcmp(g_ti.param_types, nyir->param_types,
                       nyir->param_count * sizeof(*nyir->param_types)) == 0);
  if (reuse) {
    size_t snap_len = g_ti.len;
    const uint32_t *snap = g_ti.snap;
    if (snap_len > 0 &&
        !ti_snap_matches(&data[snap_len - 1],
                         &snap[(snap_len - 1) * TI_SNAP_WORDS])) {
      reuse = false;
    } else {
      const nyr_inst_t *in = data;
      const uint32_t *w = snap;
      const int *phi_values = g_ti.phi_values;
      size_t phi_len = g_ti.phi_len;
      size_t phi_pos = 0;
      for (size_t i = 0; i < snap_len; ++i, ++in, w += TI_SNAP_WORDS) {
        if (!ti_snap_matches(in, w)) {
          reuse = false;
          break;
        }
        if (in->op == NYIR_PHI) {
          size_t phi_n = in->phi_incoming_len;
          if (phi_n) {
            if (phi_n > phi_len - phi_pos || !in->phi_incoming) {
              reuse = false;
              break;
            }
            for (size_t k = 0; k < phi_n; ++k) {
              if (phi_values[phi_pos + k] != in->phi_incoming[k].value) {
                reuse = false;
                break;
              }
            }
            if (!reuse)
              break;
            phi_pos += phi_n;
          }
        }
      }
    }
  }
  if (!reuse) {
    ti_reset();
    if (nyir->param_count > g_ti.param_cap) {
      void *params = g_ti.param_types;
      if (!ti_grow(&params, &g_ti.param_cap, nyir->param_count,
                   sizeof(*g_ti.param_types)))
        return -1;
      g_ti.param_types = params;
    }
    g_ti.param_count = nyir->param_count;
    if (nyir->param_count)
      memcpy(g_ti.param_types, nyir->param_types,
             nyir->param_count * sizeof(*g_ti.param_types));
    if (!ti_reserve_nodes(TI_L((size_t)nyir->param_count) + 1u))
      return -1;
    for (size_t i = 0; i < nyir->param_count; ++i) {
      if (nyir->param_types[i] == NYIR_PARAM_F64)
        ti_or(ti_root(TI_L(i)), 1u);
      else if (nyir->param_types[i] == NYIR_PARAM_F32)
        ti_or(ti_root(TI_L(i)), 2u);
    }
    g_ti.valid = true;
  }
  g_ti.value_count = value_count;
  /*
   * Callers rewrite the newest few instructions (stamping a class, filling a
   * PHI) far more often than older ones: fold those only temporarily.
   */
  size_t stable = len > 16 ? len - 16 : 0;
  if (g_ti.len < stable) {
    if (len > g_ti.snap_cap) {
      void *snap_buf = g_ti.snap;
      if (!ti_grow(&snap_buf, &g_ti.snap_cap, len,
                   TI_SNAP_WORDS * sizeof(*g_ti.snap))) {
        g_ti.valid = false;
        return -1;
      }
      g_ti.snap = snap_buf;
    }
    uint32_t *w = &g_ti.snap[g_ti.len * TI_SNAP_WORDS];
    for (size_t i = g_ti.len; i < stable; ++i, w += TI_SNAP_WORDS) {
      const nyr_inst_t *in = &data[i];
      if (!ti_fold(in, value_count)) {
        g_ti.valid = false;
        return -1;
      }
      if (in->op == NYIR_PHI) {
        size_t phi_n = in->phi_incoming_len;
        if (phi_n) {
          if (phi_n > SIZE_MAX - g_ti.phi_len) {
            g_ti.valid = false;
            return -1;
          }
          size_t need_phi = g_ti.phi_len + phi_n;
          if (need_phi > g_ti.phi_cap) {
            void *values = g_ti.phi_values;
            if (!ti_grow(&values, &g_ti.phi_cap, need_phi, sizeof(int))) {
              g_ti.valid = false;
              return -1;
            }
            g_ti.phi_values = values;
          }
          int *dst_phi = &g_ti.phi_values[g_ti.phi_len];
          for (size_t k = 0; k < phi_n; ++k)
            dst_phi[k] = in->phi_incoming[k].value;
          g_ti.phi_len = need_phi;
        }
      }
      ti_pack(in, w);
    }
    g_ti.len = stable;
  }
  g_ti.temp = true;
  g_ti.undo_len = 0;
  g_ti.undo_failed = false;
  int result = -1;
  bool ok = true;
  for (size_t i = g_ti.len; i < len; ++i) {
    if (!ti_fold(&data[i], value_count)) {
      ok = false;
      break;
    }
  }
  if (ok && ti_reserve_nodes(TI_V((size_t)value) + 1u))
    result = g_ti.state[ti_root(TI_V((size_t)value))] & 0xffu;
  ti_rollback();
  g_ti.temp = false;
  g_ti.undo_failed = false;
  return result;
}
int nyr_type_value_bits_builder(const nyr_func_t *nyir, int value,
                                uint64_t epoch) {
  if (!epoch)
    return nyr_type_value_bits_incremental(nyir, value);
  if (!nyir || value < 0 || value >= nyir->next_value)
    return 0;
  if ((nyir->param_count && !nyir->param_types) ||
      (nyir->len && !nyir->data) ||
      nyir->param_count >= UINT32_MAX / 2u ||
      nyir->param_count > SIZE_MAX / sizeof(*nyir->param_types) ||
      (size_t)nyir->next_value >= UINT32_MAX / 2u)
    return -1;
  if (!nyr_type_register_cleanup())
    return -1;
  size_t value_count = (size_t)nyir->next_value;
  const nyr_inst_t *data = nyir->data;
  size_t len = nyir->len;
  bool reuse = g_ti.valid && g_ti.owner == nyir && g_ti.owner_epoch == epoch &&
               g_ti.len <= len && value_count >= g_ti.value_count &&
               g_ti.param_count == nyir->param_count &&
               (!nyir->param_count ||
                memcmp(g_ti.param_types, nyir->param_types,
                       nyir->param_count * sizeof(*nyir->param_types)) == 0);
  if (!reuse) {
    ti_reset();
    if (nyir->param_count > g_ti.param_cap) {
      void *params = g_ti.param_types;
      if (!ti_grow(&params, &g_ti.param_cap, nyir->param_count,
                   sizeof(*g_ti.param_types)))
        return -1;
      g_ti.param_types = params;
    }
    g_ti.param_count = nyir->param_count;
    if (nyir->param_count)
      memcpy(g_ti.param_types, nyir->param_types,
             nyir->param_count * sizeof(*nyir->param_types));
    if (!ti_reserve_nodes(TI_L((size_t)nyir->param_count) + 1u))
      return -1;
    for (size_t i = 0; i < nyir->param_count; ++i) {
      if (nyir->param_types[i] == NYIR_PARAM_F64)
        ti_or(ti_root(TI_L(i)), 1u);
      else if (nyir->param_types[i] == NYIR_PARAM_F32)
        ti_or(ti_root(TI_L(i)), 2u);
    }
    g_ti.owner = nyir;
    g_ti.owner_epoch = epoch;
    g_ti.valid = true;
  }
  g_ti.value_count = value_count;
  size_t stable = len > 16 ? len - 16 : 0;
  if (g_ti.len < stable) {
    for (size_t i = g_ti.len; i < stable; ++i) {
      if (!ti_fold(&data[i], value_count)) {
        g_ti.valid = false;
        return -1;
      }
    }
    g_ti.len = stable;
  }
  g_ti.temp = true;
  g_ti.undo_len = 0;
  g_ti.undo_failed = false;
  int result = -1;
  bool ok = true;
  for (size_t i = g_ti.len; i < len; ++i) {
    if (!ti_fold(&data[i], value_count)) {
      ok = false;
      break;
    }
  }
  if (ok && ti_reserve_nodes(TI_V((size_t)value) + 1u))
    result = g_ti.state[ti_root(TI_V((size_t)value))] & 0xffu;
  ti_rollback();
  g_ti.temp = false;
  g_ti.undo_failed = false;
  return result;
}
bool nyr_type_roots_init(nyr_type_roots_t *roots, const nyr_func_t *nyir,
                         size_t local_count) {
  if (!roots || !nyir)
    return false;
  if (nyir->next_value < 0 || (nyir->len && !nyir->data) ||
      (nyir->param_count && !nyir->param_types))
    return false;
  *roots = (nyr_type_roots_t){.value_count = (size_t)nyir->next_value};
  size_t node_count = roots->value_count + local_count;
  if (node_count < roots->value_count ||
      node_count > SIZE_MAX / (14 * sizeof(bool)))
    return false;
  size_t param_count =
      nyir->param_count < local_count ? nyir->param_count : local_count;
  if (!nyr_type_has_typed_values(nyir, param_count))
    return true;
  size_t tail_words = node_count / sizeof(size_t) +
                      (node_count % sizeof(size_t) != 0);
  if (node_count > SIZE_MAX / sizeof(size_t) - tail_words)
    return false;
  size_t words = node_count + tail_words;
  if (!nyr_type_register_cleanup())
    return false;
  if (node_count && words > nyr_type_roots_ws_nodes) {
    size_t want = words <= SIZE_MAX / sizeof(size_t) / 2 ? words * 2 : words;
    size_t *grown = realloc(nyr_type_roots_ws, want * sizeof(size_t));
    if (!grown)
      return false;
    nyr_type_roots_ws = grown;
    nyr_type_roots_ws_nodes = want;
  }
  size_t *parents = nyr_type_roots_ws;
  unsigned char *root_types =
      node_count ? (unsigned char *)(parents + node_count) : NULL;
  if (node_count)
    memset(root_types, 0, node_count);
  for (size_t i = 0; i < node_count; ++i)
    parents[i] = i;
  if (!nyr_type_roots_fill(roots->value_count, nyir, local_count, param_count,
                           parents, root_types))
    return false;
  roots->parents = parents;
  roots->root_types = root_types;
  return true;
}

unsigned nyr_type_roots_value_bits(const nyr_type_roots_t *roots, int value) {
  if (roots && roots->incremental) {
    const nyr_func_t *f = roots->incremental;
    int bits = roots->builder_epoch
                   ? nyr_type_value_bits_builder(f, value, roots->builder_epoch)
                   : nyr_type_value_bits_incremental(f, value);
    if (bits >= 0)
      return (unsigned)bits;
    nyr_type_roots_t full = {0};
    if (!nyr_type_roots_init(&full, f, nyr_max_local(f)))
      return 0;
    return nyr_type_roots_value_bits(&full, value);
  }
  if (!roots || !roots->parents || value < 0 ||
      (size_t)value >= roots->value_count)
    return 0;
  return roots->root_types[nyr_type_root(roots->parents, (size_t)value)];
}

int64_t nyr_f64_to_bits(double v) {
  int64_t bits = 0;
  memcpy(&bits, &v, sizeof(bits));
  return bits;
}

double nyr_bits_to_f64(int64_t bits) {
  double v = 0;
  memcpy(&v, &bits, sizeof(v));
  return v;
}

int64_t nyr_f32_to_bits(float v) {
  int32_t bits = 0;
  memcpy(&bits, &v, sizeof(bits));
  return (int64_t)(uint32_t)bits;
}

float nyr_bits_to_f32(int64_t bits) {
  int32_t b32 = (int32_t)(uint32_t)bits;
  float v = 0;
  memcpy(&v, &b32, sizeof(v));
  return v;
}

static bool nyr_next_capacity(size_t current, size_t initial,
                              size_t element_size, size_t *next) {
  if (!next || !element_size)
    return false;
  size_t max_capacity = SIZE_MAX / element_size;
  if (current >= max_capacity)
    return false;
  if (!current) {
    if (!initial || initial > max_capacity)
      return false;
    *next = initial;
    return true;
  }
  *next = current > max_capacity / 2 ? max_capacity : current * 2;
  return *next > current;
}

const char *nyr_func_own_symbol_copy(nyr_func_t *f, const char *symbol) {
  if (!f)
    return NULL;
  if (!symbol)
    return NULL;
  if (f->owned_symbols_len > f->owned_symbols_cap ||
      f->owned_symbols_cap > SIZE_MAX / sizeof(*f->owned_symbols) ||
      (f->owned_symbols_cap && !f->owned_symbols))
    return NULL;
  char *copy = ny_strndup(symbol, strlen(symbol));
  if (!copy)
    return NULL;
  if (f->owned_symbols_len >= f->owned_symbols_cap) {
    size_t cap = 0;
    if (!nyr_next_capacity(f->owned_symbols_cap, 16, sizeof(*f->owned_symbols),
                           &cap)) {
      free(copy);
      return NULL;
    }
    char **data =
        (char **)realloc(f->owned_symbols, cap * sizeof(*f->owned_symbols));
    if (!data) {
      free(copy);
      return NULL;
    }
    f->owned_symbols = data;
    f->owned_symbols_cap = cap;
  }
  f->owned_symbols[f->owned_symbols_len++] = copy;
  return copy;
}

bool nyr_debug_locals_enabled(void) {
  static int cached = -1;
  if (cached >= 0)
    return cached != 0;
  const char *v = getenv("NYTRIX_DEBUG_LOCALS");
  cached = (v && *v && strcmp(v, "0") != 0 && strcmp(v, "false") != 0 &&
            strcmp(v, "no") != 0 && strcmp(v, "off") != 0)
               ? 1
               : 0;
  return cached != 0;
}

bool nyr_ir_func_debug_slot(const nyr_func_t *f, int slot) {
  if (!f || slot < 0 || !nyr_debug_locals_enabled())
    return false;
  for (size_t i = 0; i < f->debug_var_count; ++i)
    if (f->debug_vars[i].is_param != 2 && f->debug_vars[i].slot == slot)
      return true;
  return false;
}

bool nyr_ir_func_debug_var(nyr_func_t *f, const char *name,
                           const char *type_name, int slot, bool is_param,
                           int decl_line) {
  if (!f || !name || !*name || slot < 0 || !nyr_debug_locals_enabled())
    return false;
  if (f->debug_var_count >= f->debug_var_cap) {
    size_t cap = f->debug_var_cap ? f->debug_var_cap * 2 : 16;
    if (cap < f->debug_var_cap || cap > SIZE_MAX / sizeof(*f->debug_vars))
      return false;
    nyr_debug_var_t *grown =
        realloc(f->debug_vars, cap * sizeof(*f->debug_vars));
    if (!grown)
      return false;
    f->debug_vars = grown;
    f->debug_var_cap = cap;
  }
  const char *owned = nyr_func_own_symbol_copy(f, name);
  if (!owned)
    return false;
  const char *owned_type =
      type_name ? nyr_func_own_symbol_copy(f, type_name) : NULL;
  f->debug_vars[f->debug_var_count++] =
      (nyr_debug_var_t){owned, owned_type, slot, is_param ? 1 : 0, decl_line};
  return true;
}

/*
 * Bind sites record the variable before the declaration's line is known, so
 * the lowering site fills it in. The declaration line decides both DW_AT_decl_line
 * and which lexical block owns the DIE.
 */
bool nyr_ir_func_debug_var_line(nyr_func_t *f, int slot, int decl_line) {
  if (!f || slot < 0 || decl_line <= 0 || !nyr_debug_locals_enabled())
    return false;
  for (size_t i = 0; i < f->debug_var_count; ++i) {
    nyr_debug_var_t *dv = &f->debug_vars[i];
    if (dv->slot == slot && dv->is_param != 2) {
      dv->decl_line = decl_line;
      return true;
    }
  }
  return false;
}

bool nyr_ir_func_debug_var_type(nyr_func_t *f, int slot,
                                const char *type_name) {
  if (!f || !type_name || !*type_name || slot < 0 ||
      !nyr_debug_locals_enabled())
    return false;
  for (size_t i = 0; i < f->debug_var_count; ++i) {
    nyr_debug_var_t *dv = &f->debug_vars[i];
    if (dv->slot != slot || dv->is_param == 2)
      continue;
    const char *owned = nyr_func_own_symbol_copy(f, type_name);
    if (!owned)
      return false;
    dv->type_name = owned;
    return true;
  }
  return false;
}

bool nyr_ir_func_debug_scope(nyr_func_t *f, int depth, int start_line,
                             int end_line) {
  if (!f || depth <= 0 || start_line <= 0 || end_line < start_line ||
      !nyr_debug_locals_enabled())
    return false;
  if (f->debug_scope_count >= f->debug_scope_cap) {
    size_t cap = f->debug_scope_cap ? f->debug_scope_cap * 2 : 16;
    if (cap < f->debug_scope_cap || cap > SIZE_MAX / sizeof(*f->debug_scopes))
      return false;
    nyr_debug_scope_t *grown =
        realloc(f->debug_scopes, cap * sizeof(*f->debug_scopes));
    if (!grown)
      return false;
    f->debug_scopes = grown;
    f->debug_scope_cap = cap;
  }
  f->debug_scopes[f->debug_scope_count++] =
      (nyr_debug_scope_t){depth, start_line, end_line};
  return true;
}

void nyr_ir_func_free(nyr_func_t *f) {
  if (!f)
    return;
  for (size_t i = 0; i < f->owned_symbols_len; ++i)
    free(f->owned_symbols[i]);
  free(f->owned_symbols);
  free(f->debug_vars);
  free(f->debug_scopes);
  free(f->param_types);
  free(f->param_abi);
  free(f->source_param_widths);
  for (size_t i = 0; i < f->len; ++i) {
    free(f->data[i].extra_args);
    free(f->data[i].arg_sizes);
    free(f->data[i].phi_incoming);
  }
  free(f->data);
  memset(f, 0, sizeof(*f));
}

bool nyr_ir_func_clone(const nyr_func_t *src, nyr_func_t *dst) {
  if (!src || !dst || src == dst)
    return false;
  if (dst->next_value || dst->data || dst->len || dst->cap ||
      dst->owned_symbols || dst->owned_symbols_len || dst->owned_symbols_cap ||
      dst->param_types || dst->param_abi || dst->param_count ||
      dst->source_param_widths || dst->source_param_count ||
      dst->debug_vars || dst->debug_var_count || dst->debug_var_cap ||
      dst->debug_scopes || dst->debug_scope_count || dst->debug_scope_cap ||
      dst->has_symbol_calls || dst->return_aggregate_size ||
      dst->return_aggregate_classes[0] || dst->return_aggregate_classes[1] ||
      dst->i386_regparm || dst->i386_wide_params ||
      dst->vectorize_attempted_loops || dst->vectorize_rejected_loops ||
      dst->vectorized_loops)
    return false;
  if (src->len > src->cap || src->cap > SIZE_MAX / sizeof(*src->data) ||
      (src->cap && !src->data) ||
      src->param_count > SIZE_MAX / sizeof(*src->param_types) ||
      (src->param_count && !src->param_types) ||
      (src->param_abi && !src->param_count) ||
      (src->source_param_count && !src->source_param_widths) ||
      src->debug_var_count > src->debug_var_cap ||
      src->debug_var_cap > SIZE_MAX / sizeof(*src->debug_vars) ||
      (src->debug_var_cap && !src->debug_vars) ||
      src->debug_scope_count > src->debug_scope_cap ||
      src->debug_scope_cap > SIZE_MAX / sizeof(*src->debug_scopes) ||
      (src->debug_scope_cap && !src->debug_scopes) ||
      src->owned_symbols_len > src->owned_symbols_cap ||
      src->owned_symbols_cap > SIZE_MAX / sizeof(*src->owned_symbols) ||
      (src->owned_symbols_cap && !src->owned_symbols))
    return false;
  memset(dst, 0, sizeof(*dst));
  dst->next_value = src->next_value;
  dst->has_symbol_calls = src->has_symbol_calls;
  dst->has_affine_recursive_base = src->has_affine_recursive_base;
  dst->recursive_base_seed = src->recursive_base_seed;
  dst->recursive_base_increment = src->recursive_base_increment;
  dst->vectorize_attempted_loops = src->vectorize_attempted_loops;
  dst->vectorize_rejected_loops = src->vectorize_rejected_loops;
  dst->vectorized_loops = src->vectorized_loops;
  if (src->param_count) {
    dst->param_types = malloc(src->param_count * sizeof(*dst->param_types));
    if (!dst->param_types) {
      nyr_ir_func_free(dst);
      return false;
    }
    memcpy(dst->param_types, src->param_types,
           src->param_count * sizeof(*dst->param_types));
    dst->param_count = src->param_count;
  }
  if (src->param_abi) {
    if (src->param_count > SIZE_MAX / sizeof(*dst->param_abi)) {
      nyr_ir_func_free(dst);
      return false;
    }
    dst->param_abi = malloc(src->param_count * sizeof(*dst->param_abi));
    if (!dst->param_abi) {
      nyr_ir_func_free(dst);
      return false;
    }
    memcpy(dst->param_abi, src->param_abi,
           src->param_count * sizeof(*dst->param_abi));
  }
  dst->return_aggregate_size = src->return_aggregate_size;
  dst->untagged_values = src->untagged_values;
  dst->no_builtin = src->no_builtin;
  dst->is_constant_time = src->is_constant_time;
  dst->return_aggregate_classes[0] = src->return_aggregate_classes[0];
  dst->return_aggregate_classes[1] = src->return_aggregate_classes[1];
  dst->i386_regparm = src->i386_regparm;
  dst->i386_wide_params = src->i386_wide_params;
  if (src->debug_var_count) {
    dst->debug_vars = calloc(src->debug_var_count, sizeof(*dst->debug_vars));
    if (!dst->debug_vars) {
      nyr_ir_func_free(dst);
      return false;
    }
    dst->debug_var_cap = src->debug_var_count;
    for (size_t i = 0; i < src->debug_var_count; ++i) {
      dst->debug_vars[i] = src->debug_vars[i];
      if (src->debug_vars[i].name) {
        dst->debug_vars[i].name =
            nyr_func_own_symbol_copy(dst, src->debug_vars[i].name);
        if (!dst->debug_vars[i].name) {
          dst->debug_var_count = i;
          nyr_ir_func_free(dst);
          return false;
        }
      }
      if (src->debug_vars[i].type_name) {
        dst->debug_vars[i].type_name =
            nyr_func_own_symbol_copy(dst, src->debug_vars[i].type_name);
        if (!dst->debug_vars[i].type_name) {
          dst->debug_var_count = i + 1;
          nyr_ir_func_free(dst);
          return false;
        }
      }
      dst->debug_var_count = i + 1;
    }
  }
  if (src->debug_scope_count) {
    dst->debug_scopes = malloc(src->debug_scope_count * sizeof(*dst->debug_scopes));
    if (!dst->debug_scopes) {
      nyr_ir_func_free(dst);
      return false;
    }
    memcpy(dst->debug_scopes, src->debug_scopes,
           src->debug_scope_count * sizeof(*dst->debug_scopes));
    dst->debug_scope_count = src->debug_scope_count;
    dst->debug_scope_cap = src->debug_scope_count;
  }
  if (src->source_param_count) {
    if (!src->source_param_widths) {
      nyr_ir_func_free(dst);
      return false;
    }
    dst->source_param_widths = malloc(src->source_param_count);
    if (!dst->source_param_widths) {
      nyr_ir_func_free(dst);
      return false;
    }
    memcpy(dst->source_param_widths, src->source_param_widths,
           src->source_param_count);
    dst->source_param_count = src->source_param_count;
  }
  if (src->len == 0)
    return true;
  if (src->len > SIZE_MAX / sizeof(*dst->data)) {
    nyr_ir_func_free(dst);
    return false;
  }
  dst->data = malloc(src->len * sizeof(*dst->data));
  if (!dst->data) {
    nyr_ir_func_free(dst);
    return false;
  }
  dst->cap = src->len;
  const char *last_src_file = NULL;
  const char *last_dst_file = NULL;
  const char *last_src_sym = NULL;
  const char *last_dst_sym = NULL;
  /*
   * Reuse nonconsecutive immutable strings within this clone. Collisions
   * only lose reuse; dst owns its strings independently of src.
   */
  struct { const char *src, *dst; } strings[64] = {{0}};
  for (size_t i = 0; i < src->len; ++i) {
    const nyr_inst_t *s = &src->data[i];
    /*
     * Validate before copying; only initialized slots count in len.
     */
    if ((s->extra_args_len && !s->extra_args) ||
        (s->phi_incoming_len && !s->phi_incoming) ||
        s->extra_args_len > SIZE_MAX / sizeof(*s->extra_args) ||
        s->phi_incoming_len > SIZE_MAX / sizeof(*s->phi_incoming) ||
        (s->arg_sizes &&
         (s->imm <= 0 || s->imm > NYIR_CALL_MAX_ARGS ||
          (uint64_t)s->imm > SIZE_MAX / sizeof(*s->arg_sizes)))) {
      nyr_ir_func_free(dst);
      return false;
    }
    nyr_inst_t d = *s;
    d.extra_args = NULL;
    d.extra_args_len = 0;
    d.arg_sizes = NULL;
    d.phi_incoming = NULL;
    d.phi_incoming_len = 0;
    d.symbol = NULL;
    d.debug.file = NULL;
    if (s->symbol) {
      if (last_src_sym &&
          (s->symbol == last_src_sym || strcmp(s->symbol, last_src_sym) == 0)) {
        d.symbol = last_dst_sym;
      } else {
        size_t slot = ((uintptr_t)s->symbol >> 3) & 63u;
        d.symbol = strings[slot].src == s->symbol
                       ? strings[slot].dst
                       : nyr_func_own_symbol_copy(dst, s->symbol);
        if (!d.symbol) {
          nyr_ir_func_free(dst);
          return false;
        }
        strings[slot].src = s->symbol;
        strings[slot].dst = d.symbol;
        last_src_sym = s->symbol;
        last_dst_sym = d.symbol;
      }
    }
    if (s->debug.file && s->debug.file[0]) {
      if (last_src_file && (s->debug.file == last_src_file ||
                            strcmp(s->debug.file, last_src_file) == 0)) {
        d.debug.file = last_dst_file;
      } else {
        size_t slot = ((uintptr_t)s->debug.file >> 3) & 63u;
        d.debug.file = strings[slot].src == s->debug.file
                       ? strings[slot].dst
                       : nyr_func_own_symbol_copy(dst, s->debug.file);
        if (!d.debug.file) {
          nyr_ir_func_free(dst);
          return false;
        }
        strings[slot].src = s->debug.file;
        strings[slot].dst = d.debug.file;
        last_src_file = s->debug.file;
        last_dst_file = d.debug.file;
      }
    }
    if (s->extra_args && s->extra_args_len > 0) {
      if (s->extra_args_len > SIZE_MAX / sizeof(*d.extra_args)) {
        nyr_ir_func_free(dst);
        return false;
      }
      d.extra_args = (int *)malloc(s->extra_args_len * sizeof(*d.extra_args));
      if (!d.extra_args) {
        nyr_ir_func_free(dst);
        return false;
      }
      memcpy(d.extra_args, s->extra_args,
             s->extra_args_len * sizeof(*d.extra_args));
      d.extra_args_len = s->extra_args_len;
    }
    if (s->arg_sizes && s->imm > 0) {
      size_t arg_count = (size_t)s->imm;
      if (arg_count > SIZE_MAX / sizeof(*d.arg_sizes)) {
        free(d.extra_args);
        nyr_ir_func_free(dst);
        return false;
      }
      d.arg_sizes = (uint32_t *)malloc(arg_count * sizeof(*d.arg_sizes));
      if (!d.arg_sizes) {
        free(d.extra_args);
        nyr_ir_func_free(dst);
        return false;
      }
      memcpy(d.arg_sizes, s->arg_sizes, arg_count * sizeof(*d.arg_sizes));
    }
    if (s->phi_incoming && s->phi_incoming_len > 0) {
      if (s->phi_incoming_len > SIZE_MAX / sizeof(*d.phi_incoming)) {
        free(d.extra_args);
        free(d.arg_sizes);
        nyr_ir_func_free(dst);
        return false;
      }
      d.phi_incoming = (nyr_phi_incoming_t *)malloc(s->phi_incoming_len *
                                                    sizeof(*d.phi_incoming));
      if (!d.phi_incoming) {
        free(d.extra_args);
        free(d.arg_sizes);
        nyr_ir_func_free(dst);
        return false;
      }
      memcpy(d.phi_incoming, s->phi_incoming,
             s->phi_incoming_len * sizeof(*d.phi_incoming));
      d.phi_incoming_len = s->phi_incoming_len;
    }
    dst->data[dst->len++] = d;
  }
  return true;
}

void nyr_func_replace(nyr_func_t *dst, nyr_func_t *src) {
  if (!dst || !src || dst == src)
    return;
  nyr_param_type_t *param_types = dst->param_types;
  uint32_t *param_abi = dst->param_abi;
  uint32_t return_size = dst->return_aggregate_size;
  uint8_t i386_regparm = dst->i386_regparm;
  uint64_t i386_wide_params = dst->i386_wide_params;
  uint8_t return_classes[2] = {dst->return_aggregate_classes[0],
                               dst->return_aggregate_classes[1]};
  size_t param_count = dst->param_count;
  uint8_t *source_widths = dst->source_param_widths;
  size_t source_count = dst->source_param_count;
  bool is_ct = dst->is_constant_time;
  bool keep_param_types = !src->param_types || src->param_types == param_types;
  bool keep_param_abi = !src->param_abi || src->param_abi == param_abi;
  bool keep_return_abi = src->return_aggregate_size == 0 && return_size != 0;
  bool keep_source_widths =
      !src->source_param_widths || src->source_param_widths == source_widths;
  /*
   * Detach only dst-owned buffers so nyr_ir_func_free below cannot release
   * metadata that must survive the replacement.  src is memset() whole at
   * the end, so src-side field zeroing here is both unnecessary and
   * harmful: *dst = *src would copy a zeroed param_count over the live
   * function's signature and every later pass would treat parameter slots
   * as uninitialized locals.
   */
  if (keep_param_types) {
    dst->param_types = NULL;
    if (src->param_types == param_types)
      src->param_types = NULL;
  }
  if (keep_param_abi) {
    dst->param_abi = NULL;
    if (src->param_abi == param_abi)
      src->param_abi = NULL;
  }
  if (keep_source_widths) {
    dst->source_param_widths = NULL;
    if (src->source_param_widths == source_widths)
      src->source_param_widths = NULL;
  }
  nyr_ir_func_free(dst);
  *dst = *src;
  dst->is_constant_time = dst->is_constant_time || is_ct;
  dst->i386_regparm = i386_regparm;
  dst->i386_wide_params = i386_wide_params;
  if (keep_param_types) {
    dst->param_types = param_types;
    dst->param_count = param_count;
  }
  if (keep_param_abi)
    dst->param_abi = param_abi;
  if (keep_return_abi) {
    dst->return_aggregate_size = return_size;
    dst->return_aggregate_classes[0] = return_classes[0];
    dst->return_aggregate_classes[1] = return_classes[1];
  }
  if (keep_source_widths) {
    dst->source_param_widths = source_widths;
    dst->source_param_count = source_count;
  }
  memset(src, 0, sizeof(*src));
}

bool nyr_is_hosted_fresh_alloc_call(const nyr_func_t *f, const nyr_inst_t *in) {
  if (!f || !in || in->op != NYIR_CALL || !in->symbol ||
      !f->untagged_values || f->no_builtin)
    return false;
  return strcmp(in->symbol, "malloc") == 0 ||
         strcmp(in->symbol, "calloc") == 0 ||
         strcmp(in->symbol, "aligned_alloc") == 0;
}

void nyr_inst_discard(nyr_inst_t *in) {
  if (!in)
    return;
  free(in->extra_args);
  free(in->arg_sizes);
  free(in->phi_incoming);
  *in = (nyr_inst_t){.op = NYIR_NOP,
                     .dst = -1,
                     .a = -1,
                     .b = -1,
                     .c = -1,
                     .d = -1,
                     .e = -1,
                     .f = -1};
}

static bool nyr_inst_c_is_label(const nyr_inst_t *in) {
  return in->op == NYIR_INLINE_ASM &&
         (in->imm == -14 || in->imm == -82 || in->imm == -83);
}

bool nyr_replace_all_uses(nyr_func_t *f, int old_value, int new_value) {
  if (!f || old_value < 0 || new_value < 0 || old_value >= f->next_value ||
      new_value >= f->next_value)
    return false;
  if (old_value == new_value)
    return true;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    int *operands[] = {&in->a, &in->b, nyr_inst_c_is_label(in) ? NULL : &in->c,
                       &in->d, &in->e, &in->f};
    for (size_t k = 0; k < sizeof(operands) / sizeof(operands[0]); ++k)
      if (operands[k] && *operands[k] == old_value)
        *operands[k] = new_value;
    for (size_t k = 0; k < in->extra_args_len; ++k)
      if (in->extra_args[k] == old_value)
        in->extra_args[k] = new_value;
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      if (in->phi_incoming[k].value == old_value)
        in->phi_incoming[k].value = new_value;
  }
  return true;
}

bool nyr_erase_instruction(nyr_func_t *f, size_t index) {
  if (!f || index >= f->len)
    return false;
  nyr_inst_discard(&f->data[index]);
  return true;
}

void nyr_use_def_free(nyr_use_def_t *uses) {
  if (!uses)
    return;
  free(uses->offsets);
  free(uses->users);
  *uses = (nyr_use_def_t){0};
}

bool nyr_build_use_def(const nyr_func_t *f, nyr_use_def_t *out) {
  if (!f || !out || f->next_value < 0 || (f->len && !f->data))
    return false;
  *out = (nyr_use_def_t){0};
  size_t values = (size_t)f->next_value;
  if (values >= SIZE_MAX / sizeof(size_t))
    return false;
  size_t *offsets = calloc(values + 1, sizeof(*offsets));
  if (!offsets)
    return false;
#define NIR_COUNT_USE(v)                                                       \
  do {                                                                         \
    if ((v) >= 0) {                                                            \
      if ((size_t)(v) >= values || offsets[(size_t)(v) + 1] == SIZE_MAX)       \
        goto fail;                                                             \
      ++offsets[(size_t)(v) + 1];                                              \
    }                                                                          \
  } while (0)
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if ((in->extra_args_len && !in->extra_args) ||
        (in->phi_incoming_len && !in->phi_incoming))
      goto fail;
    NIR_COUNT_USE(in->a);
    NIR_COUNT_USE(in->b);
    if (!nyr_inst_c_is_label(in))
      NIR_COUNT_USE(in->c);
    NIR_COUNT_USE(in->d);
    NIR_COUNT_USE(in->e);
    NIR_COUNT_USE(in->f);
    for (size_t k = 0; k < in->extra_args_len; ++k)
      NIR_COUNT_USE(in->extra_args[k]);
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      NIR_COUNT_USE(in->phi_incoming[k].value);
  }
  for (size_t v = 1; v <= values; ++v) {
    if (offsets[v] > SIZE_MAX - offsets[v - 1])
      goto fail;
    offsets[v] += offsets[v - 1];
  }
  size_t total = offsets[values];
  if (total > SIZE_MAX / sizeof(size_t))
    goto fail;
  size_t *users = total ? malloc(total * sizeof(*users)) : NULL;
  size_t *cursor = values ? malloc(values * sizeof(*cursor)) : NULL;
  if ((total && !users) || (values && !cursor)) {
    free(users);
    free(cursor);
    goto fail;
  }
  if (values)
    memcpy(cursor, offsets, values * sizeof(*cursor));
#define NIR_ADD_USE(v)                                                         \
  do {                                                                         \
    if ((v) >= 0)                                                              \
      users[cursor[(size_t)(v)]++] = i;                                        \
  } while (0)
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    NIR_ADD_USE(in->a);
    NIR_ADD_USE(in->b);
    if (!nyr_inst_c_is_label(in))
      NIR_ADD_USE(in->c);
    NIR_ADD_USE(in->d);
    NIR_ADD_USE(in->e);
    NIR_ADD_USE(in->f);
    for (size_t k = 0; k < in->extra_args_len; ++k)
      NIR_ADD_USE(in->extra_args[k]);
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      NIR_ADD_USE(in->phi_incoming[k].value);
  }
#undef NIR_ADD_USE
#undef NIR_COUNT_USE
  free(cursor);
  out->value_count = values;
  out->use_count = total;
  out->offsets = offsets;
  out->users = users;
  return true;
fail:
#undef NIR_COUNT_USE
  free(offsets);
  return false;
}

const char *nyr_op_name(nyr_op_t op) {
  switch (op) {
  case NYIR_NOP:
    return "nop";
  case NYIR_BOUNDS_CHECK:
    return "bounds.check";
  case NYIR_CONST_I64:
    return "const.i64";
  case NYIR_COPY:
    return "copy";
  case NYIR_PHI:
    return "phi";
  case NYIR_ADD_I64:
    return "add.i64";
  case NYIR_SUB_I64:
    return "sub.i64";
  case NYIR_MUL_I64:
    return "mul.i64";
  case NYIR_DIV_I64:
    return "div.i64";
  case NYIR_MOD_I64:
    return "mod.i64";
  case NYIR_AND_I64:
    return "and.i64";
  case NYIR_OR_I64:
    return "or.i64";
  case NYIR_XOR_I64:
    return "xor.i64";
  case NYIR_SHL_I64:
    return "shl.i64";
  case NYIR_SAR_I64:
    return "sar.i64";
  case NYIR_ROR_I64:
    return "ror.i64";
  case NYIR_ROR32_I64:
    return "ror32.i64";
  case NYIR_BSWAP_I64:
    return "bswap.i64";
  case NYIR_BSWAP32_I64:
    return "bswap32.i64";
  case NYIR_VA_SAVE:
    return "va.save";
  case NYIR_VA_START:
    return "va.start";
  case NYIR_VA_ARG:
    return "va.arg";
  case NYIR_CMP_I64:
    return "cmp.i64";
  case NYIR_LABEL:
    return "label";
  case NYIR_LOAD_LOCAL:
    return "load.local";
  case NYIR_STORE_LOCAL:
    return "store.local";
  case NYIR_CALL:
    return "call";
  case NYIR_INLINE_ASM:
    return "inline.asm";
  case NYIR_READ_X86_RSP:
    return "read.x86.rsp";
  case NYIR_RET:
    return "ret";
  case NYIR_BR:
    return "br";
  case NYIR_BR_IF:
    return "br.if";
  case NYIR_BR_INDIRECT:
    return "br.indirect";
  case NYIR_CONST_F64:
    return "const.f64";
  case NYIR_ADD_F64:
    return "add.f64";
  case NYIR_SUB_F64:
    return "sub.f64";
  case NYIR_MUL_F64:
    return "mul.f64";
  case NYIR_DIV_F64:
    return "div.f64";
  case NYIR_I64_TO_F64:
    return "i64.to.f64";
  case NYIR_F64_TO_I64:
    return "f64.to.i64";
  case NYIR_F32_TO_I64:
    return "f32.to.i64";
  case NYIR_CMP_F64:
    return "cmp.f64";
  case NYIR_SQRT_F64:
    return "sqrt.f64";
  case NYIR_SIN_F64:
    return "sin.f64";
  case NYIR_COS_F64:
    return "cos.f64";
  case NYIR_CONST_F32:
    return "const.f32";
  case NYIR_ADD_F32:
    return "add.f32";
  case NYIR_SUB_F32:
    return "sub.f32";
  case NYIR_MUL_F32:
    return "mul.f32";
  case NYIR_DIV_F32:
    return "div.f32";
  case NYIR_I64_TO_F32:
    return "i64.to.f32";
  case NYIR_F64_TO_F32:
    return "f64.to.f32";
  case NYIR_F32_TO_F64:
    return "f32.to.f64";
  case NYIR_CMP_F32:
    return "cmp.f32";
  case NYIR_ADDR_LOCAL:
    return "addr.local";
  case NYIR_STACK_GUARD_LOAD:
    return "stack.guard.load";
  case NYIR_STACK_GUARD_STORE:
    return "stack.guard.store";
  case NYIR_LOAD_I64:
    return "load.i64";
  case NYIR_STORE_I64:
    return "store.i64";
  case NYIR_ADDR_SYMBOL:
    return "addr.symbol";
  case NYIR_ALLOCA:
    return "alloca";
  case NYIR_COPY_STRUCT:
    return "copy.struct";
  case NYIR_CAPTURE_RET:
    return "capture.ret";
  case NYIR_VEC4_LOAD_F64:
    return "vec4.load.f64";
  case NYIR_VEC4_STORE_F64:
    return "vec4.store.f64";
  case NYIR_SFENCE:
    return "sfence";
  case NYIR_VEC4_ADD_F64:
    return "vec4.add.f64";
  case NYIR_VEC4_SUB_F64:
    return "vec4.sub.f64";
  case NYIR_VEC4_MUL_F64:
    return "vec4.mul.f64";
  case NYIR_VEC4_DIV_F64:
    return "vec4.div.f64";
  case NYIR_VEC4_I64_TO_F64:
    return "vec4.i64.to.f64";
  case NYIR_VEC4_FMA_F64:
    return "vec4.fma.f64";
  case NYIR_VEC4_SET1_F64:
    return "vec4.set1.f64";
  case NYIR_VEC4_SHUFFLE_F64:
    return "vec4.shuffle.f64";
  case NYIR_VEC4_REDUCE_ADD_F64:
    return "vec4.reduce_add.f64";
  case NYIR_VEC8_LOAD_F32:
    return "vec8.load.f32";
  case NYIR_VEC8_STORE_F32:
    return "vec8.store.f32";
  case NYIR_VEC8_ADD_F32:
    return "vec8.add.f32";
  case NYIR_VEC8_SUB_F32:
    return "vec8.sub.f32";
  case NYIR_VEC8_MUL_F32:
    return "vec8.mul.f32";
  case NYIR_VEC8_DIV_F32:
    return "vec8.div.f32";
  case NYIR_VEC8_FMA_F32:
    return "vec8.fma.f32";
  case NYIR_VEC8_SET1_F32:
    return "vec8.set1.f32";
  case NYIR_VEC8_SHUFFLE_F32:
    return "vec8.shuffle.f32";
  case NYIR_VEC4_LOAD_I64:
    return "vec4.load.i64";
  case NYIR_VEC4_SET1_I64:
    return "vec4.set1.i64";
  case NYIR_VEC8_SAR_I64:
    return "vec8.sar.i64";
  case NYIR_VEC8_SHR_I64:
    return "vec8.shr.i64";
  case NYIR_VEC8_SHL_I64:
    return "vec8.shl.i64";
  case NYIR_VEC8_CMP_I64:
    return "vec8.cmp.i64";
  case NYIR_VEC8_SELECT_I64:
    return "vec8.select.i64";
  case NYIR_VEC8_DIV_CONST_I64:
    return "vec8.div.const.i64";
  case NYIR_VEC8_SET1_I64:
    return "vec8.set1.i64";
  case NYIR_VEC4_STORE_I64:
    return "vec4.store.i64";
  case NYIR_VEC4_ADD_I64:
    return "vec4.add.i64";
  case NYIR_VEC4_SUB_I64:
    return "vec4.sub.i64";
  case NYIR_VEC4_AND_I64:
    return "vec4.and.i64";
  case NYIR_VEC4_OR_I64:
    return "vec4.or.i64";
  case NYIR_VEC4_XOR_I64:
    return "vec4.xor.i64";
  case NYIR_VEC4_SHL_I64:
    return "vec4.shl.i64";
  case NYIR_VEC4_SAR_I64:
    return "vec4.sar.i64";
  case NYIR_VEC4_REDUCE_ADD_I64:
    return "vec4.reduce_add.i64";
  case NYIR_VEC8_LOAD_I64:
    return "vec8.load.i64";
  case NYIR_VEC8_GATHER_I64:
    return "vec8.gather.i64";
  case NYIR_VEC8_STORE_I64:
    return "vec8.store.i64";
  case NYIR_VEC8_ADD_I64:
    return "vec8.add.i64";
  case NYIR_VEC8_SUB_I64:
    return "vec8.sub.i64";
  case NYIR_VEC8_AND_I64:
    return "vec8.and.i64";
  case NYIR_VEC8_OR_I64:
    return "vec8.or.i64";
  case NYIR_VEC8_XOR_I64:
    return "vec8.xor.i64";
  case NYIR_VEC8_MUL_I64:
    return "vec8.mul.i64";
  case NYIR_VEC8_REDUCE_ADD_I64:
    return "vec8.reduce_add.i64";
  case NYIR_SELECT_I64:
    return "select.i64";
  case NYIR_OP_COUNT:
    break;
  }
  return "unknown";
}

static const uint32_t k_nyr_op_effects[NYIR_OP_COUNT] = {
    [NYIR_VA_SAVE] = NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_WRITE_MEMORY,
    [NYIR_VA_START] = NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
                      NYIR_EFFECT_MAY_TRAP,
    [NYIR_VA_ARG] = NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
                    NYIR_EFFECT_MAY_TRAP,
    [NYIR_LOAD_LOCAL] = NYIR_EFFECT_READ_LOCAL,
    [NYIR_STORE_LOCAL] = NYIR_EFFECT_WRITE_LOCAL,
    [NYIR_STACK_GUARD_LOAD] = NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_VOLATILE,
    [NYIR_STACK_GUARD_STORE] = NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_VOLATILE,
    [NYIR_VEC4_LOAD_I64] = NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP,
    [NYIR_VEC8_LOAD_I64] = NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP,
    [NYIR_VEC8_GATHER_I64] = NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP,
    [NYIR_VEC4_LOAD_F64] = NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP,
    [NYIR_VEC8_LOAD_F32] = NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP,
    [NYIR_VEC4_STORE_I64] = NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP,
    [NYIR_VEC8_STORE_I64] = NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP,
    [NYIR_VEC4_STORE_F64] = NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP,
    [NYIR_VEC8_STORE_F32] = NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP,
    [NYIR_SFENCE] = NYIR_EFFECT_CONTROL | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT,
    [NYIR_BOUNDS_CHECK] = NYIR_EFFECT_CONTROL | NYIR_EFFECT_MAY_TRAP,
    [NYIR_DIV_I64] = NYIR_EFFECT_MAY_TRAP,
    [NYIR_MOD_I64] = NYIR_EFFECT_MAY_TRAP,
    [NYIR_COPY_STRUCT] = NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_WRITE_MEMORY |
                         NYIR_EFFECT_MAY_TRAP,
    [NYIR_ALLOCA] = NYIR_EFFECT_ALLOCATION,
    [NYIR_CALL] = NYIR_EFFECT_CALL | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT,
    [NYIR_READ_X86_RSP] = NYIR_EFFECT_VOLATILE,
    [NYIR_RET] = NYIR_EFFECT_CONTROL,
    [NYIR_BR] = NYIR_EFFECT_CONTROL,
    [NYIR_BR_IF] = NYIR_EFFECT_CONTROL,
    [NYIR_BR_INDIRECT] = NYIR_EFFECT_CONTROL,
};

unsigned nyr_inst_effects(const nyr_inst_t *inst) {
  if (!inst)
    return NYIR_EFFECT_NONE;
  if ((unsigned)inst->op >= (unsigned)NYIR_OP_COUNT)
    return NYIR_EFFECT_UNKNOWN_SIDE_EFFECT;
  if (inst->op == NYIR_LOAD_I64)
    return NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP |
           (inst->flags & NYIR_INST_F_MEM_VOLATILE ? NYIR_EFFECT_VOLATILE : 0);
  if (inst->op == NYIR_STORE_I64)
    return NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP |
           (inst->flags & NYIR_INST_F_MEM_VOLATILE ? NYIR_EFFECT_VOLATILE : 0);
  if (inst->op == NYIR_INLINE_ASM) {
    if (inst->imm == -196)
      return NYIR_EFFECT_NONE;
    return NYIR_EFFECT_CALL | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT |
           NYIR_EFFECT_VOLATILE | (inst->imm == -186 ? NYIR_EFFECT_IO : 0) |
           (inst->imm > 0 ? NYIR_EFFECT_WRITE_LOCAL : NYIR_EFFECT_NONE);
  }
  return k_nyr_op_effects[inst->op];
}

static void nyr_init_inst_metadata(nyr_inst_t *inst) {
  if (!inst)
    return;
  /*
   * A caller that supplies an explicit, verified interprocedural call
   * summary must not lose it while the instruction is appended. All other
   * instructions start with the opcode's conservative effect classification.
   */
  if (!(inst->op == NYIR_CALL && (inst->flags & NYIR_INST_F_EFFECTS_KNOWN)))
    inst->effects = nyr_inst_effects(inst);
  if (inst->op == NYIR_CONST_I64 && !inst->range.has_min &&
      !inst->range.has_max) {
    inst->range.has_min = true;
    inst->range.has_max = true;
    inst->range.min = inst->imm;
    inst->range.max = inst->imm;
  } else if ((inst->op == NYIR_CMP_I64 || inst->op == NYIR_CMP_F64 ||
              inst->op == NYIR_CMP_F32) &&
             !inst->range.has_min && !inst->range.has_max) {
    inst->range.has_min = true;
    inst->range.has_max = true;
    inst->range.min = 0;
    inst->range.max = 1;
  }
}

enum {
  NYR_NORM_NONE = 0,
  NYR_NORM_C_TO_F,
  NYR_NORM_B_TO_F,
  NYR_NORM_A_TO_F,
  NYR_NORM_D_TO_F,
  NYR_NORM_DST_B_TO_F,
  NYR_NORM_DST_C_TO_F,
  NYR_NORM_DST_A_TO_F,
  NYR_NORM_STORE_I64,
  NYR_NORM_COPY_STRUCT,
  NYR_NORM_CALL,
  NYR_NORM_INLINE_ASM,
};

static const uint8_t k_nyr_op_norm_class[NYIR_OP_COUNT] = {
    [NYIR_NOP] = NYR_NORM_A_TO_F,
    [NYIR_CONST_I64] = NYR_NORM_A_TO_F,
    [NYIR_COPY] = NYR_NORM_B_TO_F,
    [NYIR_PHI] = NYR_NORM_A_TO_F,
    [NYIR_ADD_I64] = NYR_NORM_C_TO_F,
    [NYIR_SUB_I64] = NYR_NORM_C_TO_F,
    [NYIR_MUL_I64] = NYR_NORM_C_TO_F,
    [NYIR_DIV_I64] = NYR_NORM_C_TO_F,
    [NYIR_MOD_I64] = NYR_NORM_C_TO_F,
    [NYIR_AND_I64] = NYR_NORM_C_TO_F,
    [NYIR_OR_I64] = NYR_NORM_C_TO_F,
    [NYIR_XOR_I64] = NYR_NORM_C_TO_F,
    [NYIR_SHL_I64] = NYR_NORM_C_TO_F,
    [NYIR_SAR_I64] = NYR_NORM_C_TO_F,
    [NYIR_ROR_I64] = NYR_NORM_C_TO_F,
    [NYIR_CMP_I64] = NYR_NORM_C_TO_F,
    [NYIR_LABEL] = NYR_NORM_A_TO_F,
    [NYIR_LOAD_LOCAL] = NYR_NORM_A_TO_F,
    [NYIR_STORE_LOCAL] = NYR_NORM_DST_B_TO_F,
    [NYIR_CALL] = NYR_NORM_CALL,
    [NYIR_RET] = NYR_NORM_C_TO_F,
    [NYIR_BR] = NYR_NORM_A_TO_F,
    [NYIR_BR_IF] = NYR_NORM_B_TO_F,
    [NYIR_CONST_F64] = NYR_NORM_A_TO_F,
    [NYIR_ADD_F64] = NYR_NORM_C_TO_F,
    [NYIR_SUB_F64] = NYR_NORM_C_TO_F,
    [NYIR_MUL_F64] = NYR_NORM_C_TO_F,
    [NYIR_DIV_F64] = NYR_NORM_C_TO_F,
    [NYIR_I64_TO_F64] = NYR_NORM_B_TO_F,
    [NYIR_F64_TO_I64] = NYR_NORM_B_TO_F,
    [NYIR_F32_TO_I64] = NYR_NORM_B_TO_F,
    [NYIR_CMP_F64] = NYR_NORM_C_TO_F,
    [NYIR_SQRT_F64] = NYR_NORM_B_TO_F,
    [NYIR_CONST_F32] = NYR_NORM_A_TO_F,
    [NYIR_ADD_F32] = NYR_NORM_C_TO_F,
    [NYIR_SUB_F32] = NYR_NORM_C_TO_F,
    [NYIR_MUL_F32] = NYR_NORM_C_TO_F,
    [NYIR_DIV_F32] = NYR_NORM_C_TO_F,
    [NYIR_I64_TO_F32] = NYR_NORM_B_TO_F,
    [NYIR_F64_TO_F32] = NYR_NORM_B_TO_F,
    [NYIR_F32_TO_F64] = NYR_NORM_B_TO_F,
    [NYIR_CMP_F32] = NYR_NORM_C_TO_F,
    [NYIR_ADDR_LOCAL] = NYR_NORM_A_TO_F,
    [NYIR_LOAD_I64] = NYR_NORM_B_TO_F,
    [NYIR_STORE_I64] = NYR_NORM_STORE_I64,
    [NYIR_ADDR_SYMBOL] = NYR_NORM_A_TO_F,
    [NYIR_ALLOCA] = NYR_NORM_A_TO_F,
    [NYIR_COPY_STRUCT] = NYR_NORM_COPY_STRUCT,
    [NYIR_CAPTURE_RET] = NYR_NORM_A_TO_F,
    [NYIR_VEC4_LOAD_F64] = NYR_NORM_B_TO_F,
    [NYIR_VEC4_STORE_F64] = NYR_NORM_DST_C_TO_F,
    [NYIR_VEC4_ADD_F64] = NYR_NORM_C_TO_F,
    [NYIR_VEC4_SUB_F64] = NYR_NORM_C_TO_F,
    [NYIR_VEC4_MUL_F64] = NYR_NORM_C_TO_F,
    [NYIR_VEC4_DIV_F64] = NYR_NORM_C_TO_F,
    [NYIR_VEC4_FMA_F64] = NYR_NORM_D_TO_F,
    [NYIR_VEC4_SET1_F64] = NYR_NORM_B_TO_F,
    [NYIR_VEC4_SHUFFLE_F64] = NYR_NORM_B_TO_F,
    [NYIR_VEC8_LOAD_F32] = NYR_NORM_B_TO_F,
    [NYIR_VEC8_STORE_F32] = NYR_NORM_DST_C_TO_F,
    [NYIR_VEC8_ADD_F32] = NYR_NORM_C_TO_F,
    [NYIR_VEC8_SUB_F32] = NYR_NORM_C_TO_F,
    [NYIR_VEC8_MUL_F32] = NYR_NORM_C_TO_F,
    [NYIR_VEC8_DIV_F32] = NYR_NORM_C_TO_F,
    [NYIR_VEC8_FMA_F32] = NYR_NORM_D_TO_F,
    [NYIR_VEC8_SET1_F32] = NYR_NORM_B_TO_F,
    [NYIR_VEC8_SHUFFLE_F32] = NYR_NORM_B_TO_F,
    [NYIR_VEC4_LOAD_I64] = NYR_NORM_B_TO_F,
    [NYIR_VEC4_STORE_I64] = NYR_NORM_DST_C_TO_F,
    [NYIR_VEC4_ADD_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC4_SUB_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC4_AND_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC4_OR_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC4_XOR_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC4_SHL_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC4_SAR_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC4_REDUCE_ADD_I64] = NYR_NORM_NONE,
    [NYIR_VEC8_LOAD_I64] = NYR_NORM_B_TO_F,
    [NYIR_VEC8_GATHER_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC8_STORE_I64] = NYR_NORM_DST_C_TO_F,
    [NYIR_VEC8_ADD_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC8_SUB_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC8_AND_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC8_OR_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC8_XOR_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC8_MUL_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC8_REDUCE_ADD_I64] = NYR_NORM_NONE,
    [NYIR_BOUNDS_CHECK] = NYR_NORM_NONE,
    [NYIR_SIN_F64] = NYR_NORM_B_TO_F,
    [NYIR_COS_F64] = NYR_NORM_B_TO_F,
    [NYIR_VEC4_REDUCE_ADD_F64] = NYR_NORM_NONE,
    [NYIR_VEC4_SET1_I64] = NYR_NORM_B_TO_F,
    [NYIR_SELECT_I64] = NYR_NORM_D_TO_F,
    [NYIR_ROR32_I64] = NYR_NORM_C_TO_F,
    [NYIR_BSWAP_I64] = NYR_NORM_B_TO_F,
    [NYIR_BSWAP32_I64] = NYR_NORM_B_TO_F,
    [NYIR_VA_SAVE] = NYR_NORM_A_TO_F,
    [NYIR_VA_START] = NYR_NORM_NONE,
    [NYIR_VA_ARG] = NYR_NORM_B_TO_F,
    [NYIR_INLINE_ASM] = NYR_NORM_INLINE_ASM,
    [NYIR_READ_X86_RSP] = NYR_NORM_A_TO_F,
    [NYIR_VEC8_SET1_I64] = NYR_NORM_B_TO_F,
    [NYIR_VEC8_SAR_I64] = NYR_NORM_B_TO_F,
    [NYIR_VEC8_SHR_I64] = NYR_NORM_B_TO_F,
    [NYIR_STACK_GUARD_LOAD] = NYR_NORM_A_TO_F,
    [NYIR_STACK_GUARD_STORE] = NYR_NORM_DST_B_TO_F,
    [NYIR_VEC8_SHL_I64] = NYR_NORM_B_TO_F,
    [NYIR_VEC8_CMP_I64] = NYR_NORM_C_TO_F,
    [NYIR_VEC8_SELECT_I64] = NYR_NORM_D_TO_F,
    [NYIR_VEC8_DIV_CONST_I64] = NYR_NORM_B_TO_F,
    [NYIR_BR_INDIRECT] = NYR_NORM_B_TO_F,
    [NYIR_VEC4_I64_TO_F64] = NYR_NORM_B_TO_F,
    [NYIR_SFENCE] = NYR_NORM_DST_A_TO_F,
};

static void nyr_normalize_inline_asm(nyr_inst_t *inst) {
  int64_t imm = inst->imm;
  if (imm == -193) {
    inst->c = inst->d = inst->e = inst->f = -1;
    return;
  }
  if (imm == -192 || imm == -194) {
    inst->b = inst->c = inst->d = inst->e = inst->f = -1;
    return;
  }
  if (imm == -191 || imm == -195)
    return;
  if (imm == -190) {
    inst->f = -1;
    return;
  }
  if (imm == -189)
    return;
  if (imm == -187 || imm == -188 || imm == -186) {
    inst->d = inst->e = inst->f = -1;
    return;
  }
  if (imm == -184 || imm == -185) {
    inst->b = inst->c = inst->d = inst->e = inst->f = -1;
    return;
  }
  if (imm == -182 || imm == -183) {
    inst->e = -1;
    inst->f = -1;
    return;
  }
  if (imm == -140 || imm == -141 || imm == -142 || imm == -177 ||
      imm == -178 || imm == -179 || imm == -180)
    return;
  if (imm != -3 && imm != -5 && imm != -6 && imm != -157 && imm != -181 &&
      imm != -154 && imm != -7 && imm != -8 && imm != -10 && imm != -11 &&
      imm != -12 && imm != -155 && imm != -146 && imm != -147 && imm != -14 &&
      imm != -145 && imm != -16 && imm != -20 && imm != -21 && imm != -22 &&
      imm != -23 && imm != -25 && imm != -106 && imm != -111 && imm != -153 &&
      imm != -116 && imm != -118 && imm != -119 && imm != -125 && imm != -126 &&
      imm != -127 && imm != -130 && imm != -131 && imm != -135 && imm != -136 &&
      imm != -138 && imm != -27 && imm != -28 && imm != -29 && imm != -100 &&
      imm != -30 && imm != -31 && imm != -33 && imm != -34 && imm != -47 &&
      imm != -50 && imm != -77 && imm != -156 && imm != -160 && imm != -162 &&
      imm != -164 && imm != -165 && imm != -166 && imm != -168 && imm != -81 &&
      imm != -82 && imm != -84 && imm != -176 && imm != -180 &&
      (imm < -46 || imm > -40))
    inst->b = -1;
  if (imm != -5 && imm != -11 && imm != -12 && imm != -145 && imm != -155 &&
      imm != -160 && imm != -162 && imm != -164 && imm != -165 && imm != -166 &&
      imm != -14 && imm != -16 && imm != -20 && imm != -29 && imm != -31 &&
      imm != -82 && imm != -83 && imm != -84 && imm != -106 && imm != -111 &&
      imm != -153 && imm != -116 && imm != -119 && imm != -125 && imm != -126 &&
      imm != -127 && imm != -130 && imm != -131 && imm != -135 && imm != -136 &&
      imm != -138 && imm != -100 && (imm < -54 || imm > -52))
    inst->c = -1;
  if (imm != -11 && imm != -12 && imm != -20 && imm != -24 && imm != -27 &&
      imm != -28 && imm != -29 && imm != -30 && imm != -31 && imm != -100 &&
      imm != -34 && imm != -116 && imm != -126 && imm != -153 && imm != -130 &&
      imm != -131 && imm != -135 && imm != -136 && imm != -138 && imm != -162 &&
      imm != -164 && imm != -165 && imm != -166)
    inst->d = -1;
  if (imm != -24 && imm != -27 && imm != -28 && imm != -30 && imm != -31 &&
      imm != -135 && imm != -136 && imm != -138 && imm != -162)
    inst->e = -1;
  if (imm != -31 && imm != -135 && imm != -138)
    inst->f = -1;
}

static void nyr_normalize_operands(nyr_inst_t *inst) {
  if (!inst || (unsigned)inst->op >= (unsigned)NYIR_OP_COUNT)
    return;
  switch (k_nyr_op_norm_class[inst->op]) {
  case NYR_NORM_NONE:
    return;
  case NYR_NORM_C_TO_F:
    if ((inst->c & inst->d & inst->e & inst->f) != -1) {
      inst->c = -1;
      inst->d = -1;
      inst->e = -1;
      inst->f = -1;
    }
    return;
  case NYR_NORM_B_TO_F:
    if ((inst->b & inst->c & inst->d & inst->e & inst->f) != -1) {
      inst->b = -1;
      inst->c = -1;
      inst->d = -1;
      inst->e = -1;
      inst->f = -1;
    }
    return;
  case NYR_NORM_A_TO_F:
    if ((inst->a & inst->b & inst->c & inst->d & inst->e & inst->f) != -1) {
      inst->a = -1;
      inst->b = -1;
      inst->c = -1;
      inst->d = -1;
      inst->e = -1;
      inst->f = -1;
    }
    return;
  case NYR_NORM_D_TO_F:
    if ((inst->d & inst->e & inst->f) != -1) {
      inst->d = -1;
      inst->e = -1;
      inst->f = -1;
    }
    return;
  case NYR_NORM_DST_B_TO_F:
    if ((inst->dst & inst->b & inst->c & inst->d & inst->e & inst->f) != -1) {
      inst->dst = -1;
      inst->b = -1;
      inst->c = -1;
      inst->d = -1;
      inst->e = -1;
      inst->f = -1;
    }
    return;
  case NYR_NORM_DST_C_TO_F:
    if ((inst->dst & inst->c & inst->d & inst->e & inst->f) != -1) {
      inst->dst = -1;
      inst->c = -1;
      inst->d = -1;
      inst->e = -1;
      inst->f = -1;
    }
    return;
  case NYR_NORM_DST_A_TO_F:
    if ((inst->dst & inst->a & inst->b & inst->c & inst->d & inst->e &
         inst->f) != -1) {
      inst->dst = -1;
      inst->a = -1;
      inst->b = -1;
      inst->c = -1;
      inst->d = -1;
      inst->e = -1;
      inst->f = -1;
    }
    return;
  case NYR_NORM_STORE_I64:
    if ((inst->dst & inst->b & inst->d & inst->e & inst->f) != -1) {
      inst->dst = -1;
      inst->b = -1;
      inst->d = -1;
      inst->e = -1;
      inst->f = -1;
    }
    return;
  case NYR_NORM_COPY_STRUCT:
    if ((inst->dst & inst->d & inst->e & inst->f) != -1) {
      inst->dst = -1;
      inst->d = -1;
      inst->e = -1;
      inst->f = -1;
    }
    if (inst->imm >= 0 && inst->c != -1)
      inst->c = -1;
    return;
  case NYR_NORM_CALL:
    if (inst->imm <= 0 && inst->a != -1)
      inst->a = -1;
    if (inst->imm <= 1 && inst->b != -1)
      inst->b = -1;
    if (inst->imm <= 2 && inst->c != -1)
      inst->c = -1;
    if (inst->imm <= 3 && inst->d != -1)
      inst->d = -1;
    if (inst->imm <= 4 && inst->e != -1)
      inst->e = -1;
    if (inst->imm <= 5 && inst->f != -1)
      inst->f = -1;
    if (inst->imm <= 6) {
      if (inst->extra_args) {
        free(inst->extra_args);
        inst->extra_args = NULL;
      }
      if (inst->extra_args_len != 0)
        inst->extra_args_len = 0;
    } else {
      size_t want = (size_t)(inst->imm - 6);
      if (inst->extra_args_len != want)
        inst->extra_args_len = want;
    }
    return;
  case NYR_NORM_INLINE_ASM:
    nyr_normalize_inline_asm(inst);
    return;
  }
}

void nyr_refresh_metadata(nyr_func_t *f) {
  if (!f)
    return;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    unsigned op = (unsigned)in->op;
    if (op < (unsigned)NYIR_OP_COUNT) {
      uint8_t nc = k_nyr_op_norm_class[op];
      if (nc != NYR_NORM_NONE)
        nyr_normalize_operands(in);
      /*
       * Calls tagged with NYIR_INST_F_EFFECTS_KNOWN carry a builder-inferred
       * interprocedural summary in in->effects; keep it instead of restoring
       * the static CALL|UNKNOWN_SIDE_EFFECT default.
       */
      if (!(op == NYIR_CALL && (in->flags & NYIR_INST_F_EFFECTS_KNOWN))) {
        unsigned eff;
        if (op == NYIR_LOAD_I64)
          eff = NYIR_EFFECT_READ_MEMORY | NYIR_EFFECT_MAY_TRAP |
                (in->flags & NYIR_INST_F_MEM_VOLATILE ? NYIR_EFFECT_VOLATILE
                                                      : 0);
        else if (op == NYIR_STORE_I64)
          eff = NYIR_EFFECT_WRITE_MEMORY | NYIR_EFFECT_MAY_TRAP |
                (in->flags & NYIR_INST_F_MEM_VOLATILE ? NYIR_EFFECT_VOLATILE
                                                      : 0);
        else if (op == NYIR_INLINE_ASM)
          eff = (in->imm == -196)
                    ? NYIR_EFFECT_NONE
                    : (NYIR_EFFECT_CALL | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT |
                       NYIR_EFFECT_VOLATILE |
                       (in->imm == -186 ? NYIR_EFFECT_IO : 0) |
                       (in->imm > 0 ? NYIR_EFFECT_WRITE_LOCAL
                                    : NYIR_EFFECT_NONE));
        else
          eff = k_nyr_op_effects[op];
        if (in->effects != eff)
          in->effects = eff;
      }
    } else {
      unsigned eff = NYIR_EFFECT_UNKNOWN_SIDE_EFFECT;
      if (in->effects != eff)
        in->effects = eff;
    }
    if (in->op == NYIR_CONST_I64) {
      if (!in->range.has_min || !in->range.has_max ||
          in->range.min != in->imm || in->range.max != in->imm)
        in->range = (nyr_range_t){
            .has_min = true, .has_max = true, .min = in->imm, .max = in->imm};
    } else if (in->op == NYIR_CMP_I64 || in->op == NYIR_CMP_F64 ||
               in->op == NYIR_CMP_F32) {
      if (!in->range.has_min || !in->range.has_max || in->range.min != 0 ||
          in->range.max != 1)
        in->range =
            (nyr_range_t){.has_min = true, .has_max = true, .min = 0, .max = 1};
    }
  }
}

int nyr_ir_emit(nyr_func_t *f, nyr_inst_t inst) {
  if (!f)
    return -1;
  if (f->len > f->cap || f->cap > SIZE_MAX / sizeof(*f->data) ||
      (f->cap && !f->data))
    return -1;
  NY_INVARIANT_ASSERT(inst.op >= 0 && inst.op < NYIR_OP_COUNT,
                      "valid nyir opcode", inst.debug.file, inst.debug.line,
                      inst.debug.column, "nyr_ir_emit",
                      "instruction construction",
                      "invalid opcode %d emitted in nyir", (int)inst.op);
  if (inst.op < 0 || inst.op >= NYIR_OP_COUNT)
    return -1;
  nyr_normalize_operands(&inst);
  if (f->len >= f->cap) {
    size_t cap = 0;
    if (!nyr_next_capacity(f->cap, 64, sizeof(*f->data), &cap))
      return -1;
    nyr_inst_t *data = (nyr_inst_t *)realloc(f->data, cap * sizeof(*data));
    if (!data)
      return -1;
    f->data = data;
    f->cap = cap;
  }
  if (inst.symbol) {
    inst.symbol = nyr_func_own_symbol_copy(f, inst.symbol);
    if (!inst.symbol)
      return -1;
  }
  if (inst.dst < 0 && inst.op != NYIR_STACK_GUARD_STORE &&
      inst.op != NYIR_STORE_LOCAL && inst.op != NYIR_STORE_I64 &&
      inst.op != NYIR_RET && inst.op != NYIR_BR && inst.op != NYIR_BR_IF &&
      inst.op != NYIR_BR_INDIRECT &&
      inst.op != NYIR_LABEL && inst.op != NYIR_NOP &&
      inst.op != NYIR_VA_START && inst.op != NYIR_COPY_STRUCT &&
      (inst.op != NYIR_INLINE_ASM || inst.imm == -156 || inst.imm == -196 ||
       (inst.symbol &&
        (strcmp(inst.symbol, "__nyc_builtin_return_address_0") == 0 ||
         strcmp(inst.symbol, "__nyc_builtin_frame_address_0") == 0 ||
         strcmp(inst.symbol, "__nyc_builtin_alloca_dynamic") == 0 ||
         inst.imm == -1 || inst.imm == -4 || inst.imm == -7 || inst.imm == -9 ||
         inst.imm == -10 || inst.imm == -11 || inst.imm == -12 ||
         inst.imm == -8 || inst.imm == -13 || inst.imm == -155 ||
         inst.imm == -145 || inst.imm == -147 || inst.imm == -16 ||
         inst.imm == -17 || inst.imm == -18 || inst.imm == -19 ||
         inst.imm == -20 || inst.imm == -21 || inst.imm == -22 ||
         inst.imm == -23 || inst.imm == -25 || inst.imm == -47 ||
         inst.imm == -107 || inst.imm == -110 || inst.imm == -123 ||
         inst.imm == -124 || inst.imm == -129 || inst.imm == -130 ||
         inst.imm == -131 || inst.imm == -132 || inst.imm == -101 ||
         inst.imm == -108 || inst.imm == -50 || inst.imm == -80 ||
         inst.imm == -81 || inst.imm == -83 || inst.imm == -105 ||
         inst.imm == -106 || inst.imm == -84 || inst.imm == -150 ||
         inst.imm == -149 || inst.imm == -151 || inst.imm == -156 ||
         inst.imm == -160 || inst.imm == -162 || inst.imm == -163 ||
         inst.imm == -164 || inst.imm == -165 || inst.imm == -166 ||
         inst.imm == -167 || inst.imm == -176 || inst.imm == -180 ||
         inst.imm == -184 || inst.imm == -185 || inst.imm == -189 ||
         (inst.imm >= -69 && inst.imm <= -65) ||
         (inst.imm >= -58 && inst.imm <= -55) ||
         (inst.imm >= -46 && inst.imm <= -40)))))
    inst.dst = f->next_value++;
  nyr_init_inst_metadata(&inst);
  f->data[f->len++] = inst;
  if (inst.op == NYIR_CALL && inst.symbol)
    f->has_symbol_calls = true;
  return inst.dst;
}

bool nyr_err(char *err, size_t err_len, const char *fmt, ...) {
  if (err && err_len > 0) {
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, err_len, fmt, ap);
    va_end(ap);
  }
  return false;
}

static const char *nyr_loc_short(const char *path) {
  if (!path || !path[0])
    return "<source>";
  const char *slash = strrchr(path, '/');
  return slash && slash[1] ? slash + 1 : path;
}

bool nyr_inst_err(char *err, size_t err_len, const nyr_inst_t *in, size_t index,
                  const char *reason) {
  const char *why = reason ? reason : "invalid instruction";
  if (!in)
    return nyr_err(err, err_len, "native NYIR verify: inst %zu <null>: %s",
                   index, why);
  char dst[32];
  dst[0] = '\0';
  if (in->dst >= 0)
    snprintf(dst, sizeof(dst), " v%d", in->dst);
  if (in->debug.line) {
    const char *file = nyr_loc_short(in->debug.file);
    if (in->debug.column > 1)
      return nyr_err(err, err_len,
                     "native NYIR verify: inst %zu %s%s @%s:%u:%u: %s",
                     index, nyr_op_name(in->op), dst, file, in->debug.line,
                     in->debug.column, why);
    return nyr_err(err, err_len, "native NYIR verify: inst %zu %s%s @%s:%u: %s",
                   index, nyr_op_name(in->op), dst, file, in->debug.line, why);
  }
  return nyr_err(err, err_len, "native NYIR verify: inst %zu %s%s: %s", index,
                 nyr_op_name(in->op), dst, why);
}

static const char *nyr_dump_color(FILE *out, const char *code) {
  return color_enabled() && (out == stderr || out == stdout) ? code : "";
}

static const char *nyr_cmp_i64_name(nyr_cmp_t cmp) {
  switch (cmp) {
  case NYIR_CMP_EQ:
    return "eq";
  case NYIR_CMP_NE:
    return "ne";
  case NYIR_CMP_LT:
    return "slt";
  case NYIR_CMP_LE:
    return "sle";
  case NYIR_CMP_GT:
    return "sgt";
  case NYIR_CMP_GE:
    return "sge";
  }
  return "invalid";
}

/*
 * Compact TUI-like dump helpers (not a real TUI): short ops, pack many
 * insts per line, elide nops, skip verbose effects/range spam.
 */

static const char *nyr_op_short(const nyr_inst_t *in) {
  if (!in)
    return "?";
  switch (in->op) {
  case NYIR_NOP:
    return "nop";
  case NYIR_CONST_I64:
    return "i64";
  case NYIR_CONST_F64:
    return "f64";
  case NYIR_CONST_F32:
    return "f32";
  case NYIR_COPY:
    return "mov";
  case NYIR_PHI:
    return "phi";
  case NYIR_ADD_I64:
    return "add";
  case NYIR_SUB_I64:
    return "sub";
  case NYIR_MUL_I64:
    return "mul";
  case NYIR_DIV_I64:
    return "div";
  case NYIR_MOD_I64:
    return "mod";
  case NYIR_AND_I64:
    return "and";
  case NYIR_OR_I64:
    return "or";
  case NYIR_XOR_I64:
    return "xor";
  case NYIR_SHL_I64:
    return "shl";
  case NYIR_SAR_I64:
    return "sar";
  case NYIR_ROR_I64:
    return "ror";
  case NYIR_ROR32_I64:
    return "ror32";
  case NYIR_BSWAP_I64:
    return "bswap";
  case NYIR_BSWAP32_I64:
    return "bswap32";
  case NYIR_VA_SAVE:
    return "vasave";
  case NYIR_VA_START:
    return "vastart";
  case NYIR_VA_ARG:
    return "vaarg";
  case NYIR_SELECT_I64:
    return "select";
  case NYIR_CMP_I64:
    return nyr_cmp_i64_name(in->cmp);
  case NYIR_LABEL:
    return "L";
  case NYIR_LOAD_LOCAL:
    return "ld";
  case NYIR_STORE_LOCAL:
    return "st";
  case NYIR_CALL:
    return "call";
  case NYIR_RET:
    return "ret";
  case NYIR_BR:
    return "br";
  case NYIR_BR_IF:
    return "br.if";
  case NYIR_BR_INDIRECT:
    return "br.indirect";
  case NYIR_ADD_F64:
    return "fadd";
  case NYIR_SUB_F64:
    return "fsub";
  case NYIR_MUL_F64:
    return "fmul";
  case NYIR_DIV_F64:
    return "fdiv";
  case NYIR_CMP_F64:
    return "fcmp";
  case NYIR_SQRT_F64:
    return "sqrt.f64";
  case NYIR_SIN_F64:
    return "sin.f64";
  case NYIR_COS_F64:
    return "cos.f64";
  case NYIR_ADDR_LOCAL:
    return "lea";
  case NYIR_LOAD_I64:
    return "ld.i64";
  case NYIR_STORE_I64:
    return "st.i64";
  case NYIR_ADDR_SYMBOL:
    return "sym";
  case NYIR_ALLOCA:
    return "alloca";
  case NYIR_COPY_STRUCT:
    return "memcpy";
  case NYIR_CAPTURE_RET:
    return "cap.ret";
  default:
    return nyr_op_name(in->op);
  }
}

/*
 * Format one inst into buf; returns false for pure nops (callers elide).
 */
bool nyr_fmt_inst(const nyr_inst_t *in, char *buf, size_t n) {
  if (!in || !buf || n == 0)
    return false;
  if (in->op == NYIR_NOP) {
    buf[0] = '\0';
    return false;
  }
  size_t used = 0;
#define APP(...)                                                               \
  do {                                                                         \
    int _w = snprintf(buf + used, n > used ? n - used : 0, __VA_ARGS__);       \
    if (_w > 0)                                                                \
      used += (size_t)_w < (n > used ? n - used : 0)                           \
                  ? (size_t)_w                                                 \
                  : (n > used ? n - used : 0);                                 \
  } while (0)

  if (in->op == NYIR_LABEL) {
    APP("L%" PRId64 ":", in->imm);
    return true;
  }
  if (in->dst >= 0)
    APP("v%d=", in->dst);
  if (in->op == NYIR_CONST_I64) {
    APP("%" PRId64, in->imm);
    return true;
  }
  if (in->op == NYIR_CONST_F64) {
    APP("%.6g", nyr_bits_to_f64(in->imm));
    return true;
  }
  if (in->op == NYIR_CONST_F32) {
    APP("%.6g", (double)nyr_bits_to_f32(in->imm));
    return true;
  }
  APP("%s", nyr_op_short(in));
  if ((in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) &&
      (in->flags & NYIR_INST_F_MEM_BYTE))
    APP(".byte");
  if ((in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) &&
      (in->flags & NYIR_INST_F_MEM_U16))
    APP(".u16");

  if ((in->op == NYIR_LOAD_I64 || in->op == NYIR_STORE_I64) &&
      (in->flags & NYIR_INST_F_MEM_I32))
    APP(".i32");
  if (in->op == NYIR_LOAD_LOCAL || in->op == NYIR_STORE_LOCAL ||
      in->op == NYIR_ADDR_LOCAL) {
    APP(" #%" PRId64, in->imm);
    if (in->symbol && in->symbol[0])
      APP("(%s)", in->symbol);
    if (in->a >= 0)
      APP(" v%d", in->a);
  } else if (in->op == NYIR_BR) {
    APP("→L%" PRId64, in->imm);
  } else if (in->op == NYIR_BR_IF) {
    if (in->a >= 0)
      APP(" v%d", in->a);
    APP("→L%" PRId64, in->imm);
  } else if (in->op == NYIR_CALL) {
    APP(" %s", in->symbol ? in->symbol : "?");
    if (in->a >= 0)
      APP(" v%d", in->a);
    if (in->b >= 0)
      APP(" v%d", in->b);
    if (in->c >= 0)
      APP(" v%d", in->c);
    if (in->d >= 0)
      APP(" v%d", in->d);
    if (in->e >= 0)
      APP(" v%d", in->e);
    if (in->f >= 0)
      APP(" v%d", in->f);
    for (size_t k = 0; k < in->extra_args_len; ++k)
      APP(" v%d", in->extra_args[k]);
  } else if (in->op == NYIR_PHI) {
    for (size_t k = 0; k < in->phi_incoming_len; ++k)
      APP("%sL%" PRId64 ":v%d", k ? "," : " ",
          in->phi_incoming[k].predecessor_label, in->phi_incoming[k].value);
  } else if (in->op == NYIR_ADDR_SYMBOL) {
    APP(" %s", in->symbol ? in->symbol : "?");
  } else {
    if (in->op == NYIR_VEC8_CMP_I64)
      APP(".%s", nyr_cmp_i64_name(in->cmp));
    if (in->a >= 0)
      APP(" v%d", in->a);
    if (in->b >= 0)
      APP(" v%d", in->b);
    if ((in->op == NYIR_SELECT_I64 || in->op == NYIR_VEC8_SELECT_I64) &&
        in->c >= 0)
      APP(" v%d", in->c);
    if (in->imm && in->op != NYIR_RET)
      APP(" #%" PRId64, in->imm);
  }
#undef APP
  return true;
}

static bool nyr_inst_same(const nyr_inst_t *a, const nyr_inst_t *b) {
  if (!a || !b)
    return a == b;
  if (a->op != b->op || a->dst != b->dst || a->a != b->a || a->b != b->b ||
      a->c != b->c || a->d != b->d || a->e != b->e || a->f != b->f ||
      a->imm != b->imm || a->cmp != b->cmp ||
      a->ret_aggregate_size != b->ret_aggregate_size ||
      a->ret_aggregate_classes[0] != b->ret_aggregate_classes[0] ||
      a->ret_aggregate_classes[1] != b->ret_aggregate_classes[1] ||
      a->extra_args_len != b->extra_args_len ||
      a->phi_incoming_len != b->phi_incoming_len)
    return false;
  if (a->symbol != b->symbol) {
    if (!a->symbol || !b->symbol || strcmp(a->symbol, b->symbol) != 0)
      return false;
  }
  for (size_t i = 0; i < a->extra_args_len; ++i)
    if (a->extra_args[i] != b->extra_args[i])
      return false;
  for (size_t i = 0; i < a->phi_incoming_len; ++i)
    if (a->phi_incoming[i].predecessor_label !=
            b->phi_incoming[i].predecessor_label ||
        a->phi_incoming[i].value != b->phi_incoming[i].value)
      return false;
  return true;
}

static const char *nyr_dump_scalar_class(nyr_scalar_class_t cls) {
  switch (cls) {
  case NYIR_SCALAR_I64_RAW:
    return "i64-raw";
  case NYIR_SCALAR_F32:
    return "f32";
  case NYIR_SCALAR_F64:
    return "f64";
  case NYIR_SCALAR_I64_TAGGED:
    return "i64-tagged";
  case NYIR_SCALAR_STRING:
    return "str";
  case NYIR_SCALAR_TYPED_BUFFER:
    return "tbuf";
  case NYIR_SCALAR_OBJECT:
    return "object";
  case NYIR_SCALAR_POINTER:
    return "ptr";
  case NYIR_SCALAR_CLOSURE:
    return "closure";
  case NYIR_SCALAR_AGGREGATE:
    return "aggregate";
  case NYIR_SCALAR_UNKNOWN:
  default:
    return "?";
  }
}

static const char *nyr_dump_arg_contract(uint8_t contract) {
  switch (contract) {
  case NYIR_ARG_CONTRACT_BORROWS:
    return "borrow";
  case NYIR_ARG_CONTRACT_CONSUMES:
    return "consume";
  case NYIR_ARG_CONTRACT_RETURNS_BORROW:
    return "returns-borrow";
  case NYIR_ARG_CONTRACT_UNKNOWN:
  default:
    return NULL;
  }
}

/*
 * Detailed report mode streams variable-length operands directly instead of
 * clipping large PHIs, calls, or symbol names into the console buffer.
 */
static void nyr_dump_full_inst(FILE *out, const nyr_inst_t *in) {
  if (in->op == NYIR_LABEL) {
    fprintf(out, "L%" PRId64 ":", in->imm);
  } else {
    if (in->dst >= 0) fprintf(out, "v%d = ", in->dst);
    fprintf(out, "%s", nyr_op_short(in));
    if (in->op == NYIR_CONST_I64) fprintf(out, " %" PRId64, in->imm);
    else if (in->op == NYIR_CONST_F64)
      fprintf(out, " %.17g [bits=0x%016" PRIx64 "]", nyr_bits_to_f64(in->imm), (uint64_t)in->imm);
    else if (in->op == NYIR_CONST_F32)
      fprintf(out, " %.9g [bits=0x%08" PRIx32 "]", (double)nyr_bits_to_f32(in->imm), (uint32_t)in->imm);
    else {
      if (in->symbol) fprintf(out, " %s", in->symbol);
      const int args[] = {in->a, in->b, in->c, in->d, in->e, in->f};
      for (size_t k = 0; k < sizeof(args)/sizeof(args[0]); ++k)
        if (args[k] >= 0) fprintf(out, " %c=v%d", (int)('a'+k), args[k]);
      for (size_t k = 0; k < in->extra_args_len; ++k)
        fprintf(out, " arg%zu=v%d", k+6, in->extra_args[k]);
      for (size_t k = 0; k < in->phi_incoming_len; ++k)
        fprintf(out, "%sL%" PRId64 ":v%d", k ? ", " : " ",
                in->phi_incoming[k].predecessor_label, in->phi_incoming[k].value);
      if (in->op == NYIR_BR || in->op == NYIR_BR_IF) fprintf(out, " -> L%" PRId64, in->imm);
      else if (in->imm || in->op == NYIR_LOAD_LOCAL || in->op == NYIR_STORE_LOCAL ||
               in->op == NYIR_ADDR_LOCAL) fprintf(out, " #%" PRId64, in->imm);
      if (in->op == NYIR_VEC8_CMP_I64) fprintf(out, " [%s]", nyr_cmp_i64_name(in->cmp));
    }
  }
  if (in->scalar_class != NYIR_SCALAR_UNKNOWN)
    fprintf(out, " [abi=%s]", nyr_dump_scalar_class(in->scalar_class));
  if (in->flags) fprintf(out, " [flags=0x%x]", in->flags);
  if (in->effects) fprintf(out, " [effects=0x%x]", in->effects);
  if (in->alias_class) fprintf(out, " [alias=%u]", (unsigned)in->alias_class);
  if (in->semantic_ownership) fprintf(out, " [ownership=%u]", (unsigned)in->semantic_ownership);
  if (in->semantic_mutable) fputs(" [mutable]", out);
  if (in->range.has_min) fprintf(out, " [min=%" PRId64 "]", in->range.min);
  if (in->range.has_max) fprintf(out, " [max=%" PRId64 "]", in->range.max);
  if (in->op == NYIR_CALL && in->imm > 0) {
    size_t argc = (size_t)in->imm;
    if (argc > NYIR_CALL_MAX_ARGS) argc = NYIR_CALL_MAX_ARGS;
    for (size_t k = 0; k < argc; ++k) {
      nyr_scalar_class_t cls = nyr_call_arg_class_get(in, k);
      const char *contract = nyr_dump_arg_contract(nyr_call_arg_contract_get(in, k));
      if (cls != NYIR_SCALAR_UNKNOWN || contract || (in->arg_sizes && in->arg_sizes[k]))
        fprintf(out, " [arg%zu=%s%s%s,size=0x%x]", k, nyr_dump_scalar_class(cls),
                contract ? "/" : "", contract ? contract : "", in->arg_sizes ? in->arg_sizes[k] : 0);
    }
  }
  if (in->ret_aggregate_size)
    fprintf(out, " [aggregate=%u,classes=%u/%u]", (unsigned)in->ret_aggregate_size,
            (unsigned)in->ret_aggregate_classes[0], (unsigned)in->ret_aggregate_classes[1]);
  if (in->debug.line) fprintf(out, " @%s:%u:%u", nyr_loc_short(in->debug.file),
                              in->debug.line, in->debug.column ? in->debug.column : 1);
}

void nyr_dump(FILE *out, const nyr_func_t *f, const char *name) {
  if (!out)
    out = stderr;
  const char *reset = nyr_dump_color(out, NY_CLR_RESET);
  const char *heading = nyr_dump_color(out, NY_CLR_BRIGHT_CYAN NY_CLR_BOLD);
  const char *muted = nyr_dump_color(out, NY_CLR_BRIGHT_BLACK);
  const char *value = nyr_dump_color(out, NY_CLR_BRIGHT_MAGENTA);
  const char *opcode = nyr_dump_color(out, NY_CLR_BRIGHT_GREEN);

  size_t nops = 0;
  if (f) {
    for (size_t i = 0; i < f->len; ++i) {
      if (f->data[i].op == NYIR_NOP)
        ++nops;
    }
  }
  fprintf(out, "%snyr%s %s%s%s  %s%dv %zui%s", heading, reset, value,
          name && name[0] ? name : "<anon>", reset, muted,
          f ? f->next_value : 0, f ? f->len : 0, reset);
  if (nops)
    fprintf(out, " %s(%zu nop)%s", muted, nops, reset);
  fputc('\n', out);
  if (!f || !f->len)
    return;

  /*
   * Pack several live insts per line; elide nops with a run count.
   */
  if (getenv("NYTRIX_FULL_NYIR_DUMP")) {
    for (size_t i = 0; i < f->len; ++i) {
      if (f->data[i].op == NYIR_NOP) continue;
      fprintf(out, "  %5zu ", i);
      nyr_dump_full_inst(out, &f->data[i]);
      fputc('\n', out);
    }
    return;
  }
  const size_t line_target = 160;
  int on_line = 0;
  size_t line_len = 0;
  size_t nop_run = 0;
  char ibuf[1024];
  for (size_t i = 0; i <= f->len; ++i) {
    bool end = i == f->len;
    bool is_nop = !end && f->data[i].op == NYIR_NOP;
    if (is_nop) {
      ++nop_run;
      continue;
    }
    if (nop_run) {
      char nbuf[32];
      int nn = snprintf(nbuf, sizeof(nbuf), "---%zunop", nop_run);
      if (on_line > 0 && line_len + (size_t)nn + 2 > line_target) {
        fputc('\n', out);
        on_line = 0;
        line_len = 0;
      }
      if (on_line == 0)
        fprintf(out, "  %s%3zu%s ", muted, i - nop_run, reset);
      else
        fputs("  ", out);
      fprintf(out, "%s%s%s", muted, nbuf, reset);
      ++on_line;
      line_len += (size_t)nn + 2;
      nop_run = 0;
    }
    if (end)
      break;
    if (!nyr_fmt_inst(&f->data[i], ibuf, sizeof(ibuf)))
      continue;
    if (f->data[i].scalar_class != NYIR_SCALAR_UNKNOWN) {
      size_t used = strlen(ibuf);
      const char *cls = nyr_dump_scalar_class(f->data[i].scalar_class);
      if (used + strlen(cls) + 8 < sizeof(ibuf))
        snprintf(ibuf + used, sizeof(ibuf) - used, " [abi=%s]", cls);
    }
    if (f->data[i].flags & NYIR_INST_F_NOALIAS) {
      size_t used = strlen(ibuf);
      if (used + sizeof(" [noalias]") < sizeof(ibuf))
        memcpy(ibuf + used, " [noalias]", sizeof(" [noalias]"));
      used = strlen(ibuf);
      if (used + sizeof(" [ownership=255]") < sizeof(ibuf))
        snprintf(ibuf + used, sizeof(ibuf) - used, " [ownership=%u]",
                 (unsigned)f->data[i].semantic_ownership);
    }
    if (f->data[i].op == NYIR_CALL && f->data[i].imm > 0) {
      size_t argc = (size_t)f->data[i].imm;
      if (argc > NYIR_CALL_MAX_ARGS)
        argc = NYIR_CALL_MAX_ARGS;
      size_t used = strlen(ibuf);
      bool opened = false;
      for (size_t arg = 0; arg < argc; ++arg) {
        nyr_scalar_class_t cls = nyr_call_arg_class_get(&f->data[i], arg);
        const char *contract =
            nyr_dump_arg_contract(nyr_call_arg_contract_get(&f->data[i], arg));
        const char *cls_name =
            cls == NYIR_SCALAR_UNKNOWN ? NULL : nyr_dump_scalar_class(cls);
        if (cls == NYIR_SCALAR_UNKNOWN && !contract)
          continue;
        int wrote =
            snprintf(ibuf + used, sizeof(ibuf) - used, "%s%zu:%s%s%s",
                     opened ? " " : " [arg-abi ", arg, cls_name ? cls_name : "",
                     cls_name && contract ? "/" : "", contract ? contract : "");
        if (wrote < 0 || (size_t)wrote >= sizeof(ibuf) - used) {
          used = sizeof(ibuf) - 1;
          break;
        }
        used += (size_t)wrote;
        opened = true;
      }
      if (opened && used + 2 < sizeof(ibuf)) {
        ibuf[used++] = ']';
        ibuf[used] = '\0';
      }
    }
    if (f->data[i].debug.line) {
      size_t used = strlen(ibuf);
      if (used + 16 < sizeof(ibuf))
        snprintf(ibuf + used, sizeof(ibuf) - used, " @%s:%u",
                 nyr_loc_short(f->data[i].debug.file),
                 f->data[i].debug.line);
    }
    size_t item_len = strlen(ibuf);
    if (on_line > 0 && line_len + item_len + 2 > line_target) {
      fputc('\n', out);
      on_line = 0;
      line_len = 0;
    }
    if (on_line == 0)
      fprintf(out, "  %s%3zu%s ", muted, i, reset);
    else
      fputs("  ", out);
    fprintf(out, "%s%s%s", opcode, ibuf, reset);
    ++on_line;
    line_len += item_len + 2;
    if (f->data[i].op == NYIR_LABEL || f->data[i].op == NYIR_BR ||
        f->data[i].op == NYIR_BR_IF || f->data[i].op == NYIR_RET) {
      fputc('\n', out);
      on_line = 0;
      line_len = 0;
    }
  }
  if (on_line)
    fputc('\n', out);
}

typedef struct {
  const char *name;
  const nyr_func_t *func;
  bool entry;
} nyr_instruction_dump_item_t;

static int nyr_instruction_dump_item_compare(const void *left,
                                             const void *right) {
  const nyr_instruction_dump_item_t *a = left;
  const nyr_instruction_dump_item_t *b = right;
  return strcmp(a->name, b->name);
}

static void nyr_dump_instruction_line(FILE *out, const nyr_inst_t *inst,
                                      size_t index) {
  const char *reset = nyr_dump_color(out, NY_CLR_RESET);
  const char *opcode = nyr_dump_color(out, NY_CLR_BRIGHT_GREEN);
  char buffer[1024];
  if (inst->op == NYIR_NOP)
    snprintf(buffer, sizeof(buffer), "nop");
  else if (!nyr_fmt_inst(inst, buffer, sizeof(buffer)))
    return;
  size_t used = strlen(buffer);
  if (inst->scalar_class != NYIR_SCALAR_UNKNOWN) {
    const char *cls = nyr_dump_scalar_class(inst->scalar_class);
    if (used + strlen(cls) + 8 < sizeof(buffer)) {
      snprintf(buffer + used, sizeof(buffer) - used, " [abi=%s]", cls);
      used = strlen(buffer);
    }
  }
  if (inst->flags & NYIR_INST_F_NOALIAS) {
    if (used + sizeof(" [noalias]") < sizeof(buffer)) {
      memcpy(buffer + used, " [noalias]", sizeof(" [noalias]"));
      used = strlen(buffer);
    }
    if (used + sizeof(" [ownership=255]") < sizeof(buffer)) {
      snprintf(buffer + used, sizeof(buffer) - used, " [ownership=%u]",
               (unsigned)inst->semantic_ownership);
      used = strlen(buffer);
    }
  }
  if (inst->op == NYIR_CALL && inst->imm > 0) {
    size_t argc = (size_t)inst->imm;
    if (argc > NYIR_CALL_MAX_ARGS)
      argc = NYIR_CALL_MAX_ARGS;
    bool opened = false;
    for (size_t arg = 0; arg < argc; ++arg) {
      nyr_scalar_class_t cls = nyr_call_arg_class_get(inst, arg);
      const char *contract =
          nyr_dump_arg_contract(nyr_call_arg_contract_get(inst, arg));
      const char *cls_name =
          cls == NYIR_SCALAR_UNKNOWN ? NULL : nyr_dump_scalar_class(cls);
      if (cls == NYIR_SCALAR_UNKNOWN && !contract)
        continue;
      int wrote =
          snprintf(buffer + used, sizeof(buffer) - used, "%s%zu:%s%s%s",
                   opened ? " " : " [arg-abi ", arg, cls_name ? cls_name : "",
                   cls_name && contract ? "/" : "", contract ? contract : "");
      if (wrote < 0 || (size_t)wrote >= sizeof(buffer) - used) {
        used = sizeof(buffer) - 1;
        break;
      }
      used += (size_t)wrote;
      opened = true;
    }
    if (opened && used + 2 < sizeof(buffer)) {
      buffer[used++] = ']';
      buffer[used] = '\0';
    }
  }
  if (inst->debug.line && used + 16 < sizeof(buffer))
    snprintf(buffer + used, sizeof(buffer) - used, " @%s:%u:%u",
             nyr_loc_short(inst->debug.file), inst->debug.line,
             inst->debug.column ? inst->debug.column : 1);
  fprintf(out, "  %04zu  %s%s%s\n", index, opcode, buffer, reset);
}

static void nyr_dump_instructions(FILE *out, const nyr_func_t *func,
                                  const char *name) {
  const char *reset = nyr_dump_color(out, NY_CLR_RESET);
  const char *heading = nyr_dump_color(out, NY_CLR_BRIGHT_CYAN NY_CLR_BOLD);
  const char *bold = nyr_dump_color(out, NY_CLR_BOLD);
  const char *muted = nyr_dump_color(out, NY_CLR_BRIGHT_BLACK);
  fprintf(out, "%snyr-vm%s %s%s%s %s%zui%s\n", heading, reset, bold,
          name && name[0] ? name : "<anon>", reset, muted, func ? func->len : 0,
          reset);
  if (!func)
    return;
  for (size_t i = 0; i < func->len; ++i)
    nyr_dump_instruction_line(out, &func->data[i], i);
}

bool nyr_dump_program_instructions(FILE *out, const nyr_func_t *entry,
                                   const char *entry_name,
                                   const nyr_func_t *functions,
                                   const char *const *function_names,
                                   size_t function_count,
                                   const char *name_filter) {
  if (!out)
    out = stderr;
  if (!entry || (function_count && (!functions || !function_names)) ||
      function_count == SIZE_MAX)
    return false;
  size_t item_count = function_count + 1;
  if (item_count > SIZE_MAX / sizeof(nyr_instruction_dump_item_t))
    return false;
  nyr_instruction_dump_item_t *items = malloc(item_count * sizeof(*items));
  if (!items)
    return false;
  const char *main_name = entry_name && entry_name[0] ? entry_name : "rt_main";
  items[0] = (nyr_instruction_dump_item_t){main_name, entry, true};
  for (size_t i = 0; i < function_count; ++i) {
    if (!function_names[i] || !function_names[i][0]) {
      free(items);
      return false;
    }
    items[i + 1] =
        (nyr_instruction_dump_item_t){function_names[i], &functions[i], false};
  }
  qsort(items, item_count, sizeof(*items), nyr_instruction_dump_item_compare);
  fprintf(out, "NYR VM instruction listing%s%s\n",
          name_filter && *name_filter ? " filter=" : "",
          name_filter && *name_filter ? name_filter : "");
  for (size_t i = 0; i < item_count; ++i) {
    if (name_filter && *name_filter && !strstr(items[i].name, name_filter))
      continue;
    fprintf(out, "function %s%s\n", items[i].name,
            items[i].entry ? " [entry]" : "");
    nyr_dump_instructions(out, items[i].func, items[i].name);
  }
  free(items);
  return !ferror(out);
}

void nyr_dump_compact_at(FILE *out, const nyr_func_t *f, const char *name,
                         size_t focus) {
  if (!out)
    out = stderr;
  if (!f) {
    fprintf(out, "nyir %s unavailable\n", name && name[0] ? name : "<anon>");
    return;
  }
  bool has_focus = focus < f->len;
  fprintf(out, "nyir %s %dv/%zu", name && name[0] ? name : "<anon>",
          f->next_value, f->len);
  if (has_focus)
    fprintf(out, " @%zu", focus);
  fputc(' ', out);
  char ibuf[256];
  size_t shown = 0;
  size_t shown_cap = 12;
  const char *limit_env = getenv("NY_DUMP_COMPACT_LIMIT");
  if (limit_env && *limit_env) {
    long v = strtol(limit_env, NULL, 10);
    if (v >= 0)
      shown_cap = (size_t)v;
  }
  if (shown_cap == 0) {
    fputs("<empty>\n", out);
    return;
  }
  size_t start = 0;
  if (has_focus)
    start = focus > shown_cap / 2 ? focus - shown_cap / 2 : 0;
  if (start > 0)
    fputs("... | ", out);
  for (size_t i = start; i < f->len; ++i) {
    if (f->data[i].op == NYIR_NOP)
      continue;
    if (shown == shown_cap) {
      fputs(" ...", out);
      break;
    }
    if (!nyr_fmt_inst(&f->data[i], ibuf, sizeof(ibuf)))
      continue;
    if (f->data[i].flags & NYIR_INST_F_NOALIAS) {
      size_t used = strlen(ibuf);
      if (used + sizeof(" [noalias own=255]") < sizeof(ibuf))
        snprintf(ibuf + used, sizeof(ibuf) - used, " [noalias own=%u]",
                 (unsigned)f->data[i].semantic_ownership);
    }
    fprintf(out, "%s%zu:%s", shown ? " | " : "", i, ibuf);
    ++shown;
  }
  if (shown == 0)
    fputs("<empty>", out);
  fputc('\n', out);
}

void nyr_dump_compact(FILE *out, const nyr_func_t *f, const char *name) {
  nyr_dump_compact_at(out, f, name, (size_t)-1);
}

void nyr_dump_diff(FILE *out, const nyr_func_t *before, const nyr_func_t *after,
                   const char *pass_tag) {
  if (!out)
    out = stderr;
  if (!after)
    return;
  const char *reset = nyr_dump_color(out, NY_CLR_RESET);
  const char *muted = nyr_dump_color(out, NY_CLR_BRIGHT_BLACK);
  const char *addc = nyr_dump_color(out, NY_CLR_BRIGHT_GREEN);
  const char *delc = nyr_dump_color(out, NY_CLR_BRIGHT_RED);
  const char *chgc = nyr_dump_color(out, NY_CLR_BRIGHT_YELLOW);

  size_t blen = before ? before->len : 0;
  size_t alen = after->len;
  size_t n = blen > alen ? blen : alen;
  char abuf[4096], bbuf[4096];
  size_t shown = 0;
  bool full = getenv("NYTRIX_FULL_NYIR_DUMP") != NULL;
  size_t limit = full ? SIZE_MAX : 5;
  int per_line = full ? 1 : 5;
  size_t total_changes = 0;
  for (size_t i = 0; i < n; ++i) {
    const nyr_inst_t *bi = before && i < blen ? &before->data[i] : NULL;
    const nyr_inst_t *ai = i < alen ? &after->data[i] : NULL;
    bool bnop = !bi || bi->op == NYIR_NOP;
    bool anop = !ai || ai->op == NYIR_NOP;
    if (bnop && anop)
      continue;
    if (bi && ai && nyr_inst_same(bi, ai))
      continue;
    ++total_changes;
  }

  /*
   * Packed changes under the -- <pass> status line: ~i:new  -i  +i:new
   */
  (void)pass_tag;
  fprintf(out, "    ");
  int on_line = 0;
  for (size_t i = 0; i < n && shown < limit; ++i) {
    const nyr_inst_t *bi = before && i < blen ? &before->data[i] : NULL;
    const nyr_inst_t *ai = i < alen ? &after->data[i] : NULL;
    bool bnop = !bi || bi->op == NYIR_NOP;
    bool anop = !ai || ai->op == NYIR_NOP;
    if (bnop && anop)
      continue;
    if (bi && ai && nyr_inst_same(bi, ai))
      continue;

    if (on_line >= per_line) {
      fputc('\n', out);
      fprintf(out, "    ");
      on_line = 0;
    } else if (on_line)
      fputs("  ", out);

    if (full) {
      fprintf(out, "%c%zu:", bnop ? '+' : anop ? '-' : '~', i);
      nyr_dump_full_inst(out, anop ? bi : ai);
    } else if (bnop && !anop) {
      nyr_fmt_inst(ai, abuf, sizeof(abuf));
      fprintf(out, "%s+%zu:%s%s", addc, i, abuf, reset);
    } else if (!bnop && anop) {
      nyr_fmt_inst(bi, bbuf, sizeof(bbuf));
      fprintf(out, "%s-%zu:%s%s", delc, i, bbuf, reset);
    } else {
      nyr_fmt_inst(ai, abuf, sizeof(abuf));
      fprintf(out, "%s~%zu:%s%s", chgc, i, abuf, reset);
    }
    ++on_line;
    ++shown;
  }
  if (shown == 0)
    fprintf(out, "%s(unchanged)%s", muted, reset);
  else if (total_changes > shown)
    fprintf(out, "  %s--- +%zu more%s", muted, total_changes - shown, reset);
  fputc('\n', out);
}

bool nyr_diff_is_empty(const nyr_func_t *before, const nyr_func_t *after) {
  size_t blen = before ? before->len : 0;
  size_t alen = after ? after->len : 0;
  size_t n = blen > alen ? blen : alen;
  for (size_t i = 0; i < n; ++i) {
    const nyr_inst_t *bi = before && i < blen ? &before->data[i] : NULL;
    const nyr_inst_t *ai = after && i < alen ? &after->data[i] : NULL;
    bool bnop = !bi || bi->op == NYIR_NOP;
    bool anop = !ai || ai->op == NYIR_NOP;
    if (bnop && anop)
      continue;
    if (bi && ai && nyr_inst_same(bi, ai))
      continue;
    return false;
  }
  return true;
}

void nyr_dump_cfg(FILE *out, const nyr_func_t *f, const char *name) {
  if (!out)
    out = stderr;
  if (!f) {
    fprintf(out, "nyir cfg function %s unavailable\n",
            name && name[0] ? name : "<anon>");
    return;
  }
  nyr_cfg_t cfg = {0};
  if (!nyr_cfg_build(f, &cfg)) {
    fprintf(out, "nyir cfg function %s unavailable (build failed)\n",
            name && name[0] ? name : "<anon>");
    return;
  }
  fprintf(out, "nyir cfg function %s blocks=%zu\n",
          name && name[0] ? name : "<anon>", cfg.block_count);
  size_t *rpo = NULL;
  size_t rpo_len = 0;
  if (nyr_cfg_reverse_postorder(&cfg, &rpo, &rpo_len)) {
    fputs("  rpo=[", out);
    for (size_t i = 0; i < rpo_len; ++i)
      fprintf(out, "%sB%zu", i ? ", " : "", rpo[i]);
    fputs("]\n", out);
  }
  free(rpo);
  for (size_t block = 0; block < cfg.block_count; ++block) {
    fprintf(out, "  block B%zu%s insts=%zu..%zu preds=[", block,
            block == 0 ? " entry" : "", cfg.block_start[block],
            cfg.block_end[block]);
    bool first = true;
    for (size_t edge = cfg.pred_offsets[block];
         edge < cfg.pred_offsets[block + 1]; ++edge) {
      size_t pred = cfg.pred_blocks[edge];
      fprintf(out, "%sB%zu", first ? "" : ", ", pred);
      first = false;
    }
    fputs("] succs=[", out);
    first = true;
    for (size_t edge = cfg.succ_offsets[block];
         edge < cfg.succ_offsets[block + 1]; ++edge) {
      size_t succ = cfg.succ_blocks[edge];
      fprintf(out, "%sB%zu", first ? "" : ", ", succ);
      first = false;
    }
    fprintf(out, "]%s%s\n", cfg.block_label[block] >= 0 ? " label" : "",
            cfg.reachable && !cfg.reachable[block] ? " unreachable" : "");
  }
  nyr_cfg_free(&cfg);
}

void nyr_eval_result_dump(FILE *out, const char *name,
                          const nyr_eval_result_t *result) {
  if (!out)
    out = stderr;
  const char *reset = nyr_dump_color(out, NY_CLR_RESET);
  const char *heading = nyr_dump_color(out, NY_CLR_BRIGHT_CYAN NY_CLR_BOLD);
  const char *value = nyr_dump_color(out, NY_CLR_BRIGHT_MAGENTA);
  fprintf(
      out,
      "%snyr vm profile%s function=%s%s%s returned=%s result=%" PRId64
      " steps=%zu branches_taken=%zu branches_not_taken=%zu calls=%zu "
      "max_pc=%zu max_value=%zu max_local=%zu\n",
      heading, reset, value, name && name[0] ? name : "rt_main", reset,
      result && result->returned ? "yes" : "no", result ? result->result : 0,
      result ? result->steps : 0, result ? result->branch_taken : 0,
      result ? result->branch_not_taken : 0, result ? result->call_count : 0,
      result ? result->max_pc : 0, result ? result->max_value_index : 0,
      result ? result->max_local_index : 0);
  if (!result)
    return;
  fprintf(out, "NYP2 function=%s steps=%zu\n",
          name && name[0] ? name : "rt_main", result->steps);
  for (size_t i = 0; i < result->pc_count_len; ++i)
    if (result->pc_counts && result->pc_counts[i])
      fprintf(out, "pc %zu count=%" PRIu64 "\n", i, result->pc_counts[i]);
  for (size_t i = 0; i < result->edge_count; ++i)
    fprintf(out, "edge %zu %zu count=%" PRIu64 "\n", result->edges[i].from_pc,
            result->edges[i].to_pc, result->edges[i].count);
  for (size_t i = 0; i < (size_t)NYIR_OP_COUNT; ++i) {
    if (result->op_counts[i] == 0)
      continue;
    fprintf(out, "  op %s%-14s%s %zu\n",
            nyr_dump_color(out, NY_CLR_BRIGHT_GREEN), nyr_op_name((nyr_op_t)i),
            reset, result->op_counts[i]);
  }
}

void nyr_collect_stats(const nyr_func_t *f, size_t *insts, int *values,
                       size_t *ops, size_t op_count) {
  if (insts)
    *insts = f ? f->len : 0;
  if (values)
    *values = f ? f->next_value : 0;
  if (ops && op_count > 0) {
    memset(ops, 0, op_count * sizeof(*ops));
    for (size_t i = 0; f && i < f->len; ++i) {
      if ((size_t)f->data[i].op < op_count)
        ops[f->data[i].op]++;
    }
  }
}

void nyr_dump_stats(FILE *out, const nyr_opt_stats_t *stats) {
  if (!out)
    out = stderr;
  if (!stats)
    return;
  if (ny_dbg_json_enabled()) {
    for (size_t i = 0; i < stats->pass_count; ++i) {
      const nyr_pass_stat_t *r = &stats->passes[i];
      ny_dbg_heuristic_event(
          "NYIR_PASS_STATS",
          "pass=%s time_ms=%.3f instructions=%zu->%zu values=%d->%d "
          "blocks=%zu->%zu",
          r->name ? r->name : "?", r->time_ms, r->before_insts, r->after_insts,
          r->before_values, r->after_values, r->before_blocks, r->after_blocks);
    }
    ny_dbg_heuristic_event("NYIR_PASS_STATS", "total_time_ms=%.3f",
                           stats->total_time_ms);
    return;
  }
  size_t removed = stats->before_insts > stats->after_insts
                       ? stats->before_insts - stats->after_insts
                       : 0;
  /*
   * One compact summary line: instruction and value deltas plus the
   * safety-sensitive key metrics, instead of two or three separate lines.
   */
  fprintf(out, "%snyr optimize%s %zu→%zu inst (-%zu) v%d→%d",
          nyr_dump_color(out, NY_CLR_BRIGHT_CYAN NY_CLR_BOLD),
          nyr_dump_color(out, NY_CLR_RESET), stats->before_insts,
          stats->after_insts, removed, stats->before_values,
          stats->after_values);
  /*
   * Highlight key optimization metrics so reviewers can quickly gauge
   * the safety and quality of an optimization change.
   *
   * Bounds-check eliminations, allocation count changes, and indirect-call
   * eliminations are the most safety-sensitive transformations in the
   * pipeline and must always show clear before→after deltas.
   */
  size_t bce_before = stats->before_ops[NYIR_BOUNDS_CHECK];
  size_t bce_after = stats->after_ops[NYIR_BOUNDS_CHECK];
  size_t alloc_before = stats->before_ops[NYIR_ALLOCA];
  size_t alloc_after = stats->after_ops[NYIR_ALLOCA];
  size_t call_before = stats->before_ops[NYIR_CALL];
  size_t call_after = stats->after_ops[NYIR_CALL];
  if (bce_before != bce_after || alloc_before != alloc_after ||
      call_before != call_after) {
    fprintf(out, "%s | bce %zu→%zu alloc %zu→%zu calls %zu→%zu%s",
            nyr_dump_color(out, NY_CLR_BRIGHT_YELLOW NY_CLR_BOLD), bce_before,
            bce_after, alloc_before, alloc_after, call_before, call_after,
            nyr_dump_color(out, NY_CLR_RESET));
  }
  fprintf(out, "\n");
  bool op_counts_changed = false;
  for (size_t op = 0; op < (size_t)NYIR_OP_COUNT; ++op) {
    if (stats->before_ops[op] != stats->after_ops[op]) {
      op_counts_changed = true;
      break;
    }
  }
  if (op_counts_changed)
    fprintf(out, "%snyr optimize ops%s",
            nyr_dump_color(out, NY_CLR_BRIGHT_CYAN NY_CLR_BOLD),
            nyr_dump_color(out, NY_CLR_RESET));
  for (size_t op = 0; op < (size_t)NYIR_OP_COUNT; ++op) {
    size_t before = stats->before_ops[op];
    size_t after = stats->after_ops[op];
    if (!op_counts_changed || before == after)
      continue;
    fprintf(out, " %s%s%s:%zu->%zu", nyr_dump_color(out, NY_CLR_BRIGHT_GREEN),
            nyr_op_name((nyr_op_t)op), nyr_dump_color(out, NY_CLR_RESET),
            before, after);
  }
  if (op_counts_changed)
    fputc('\n', out);
  if (stats->pass_count) {
    /*
     * Aggregate repeated passes by name (the pipeline runs e.g. cfg-simplify
     * many times), so the 40-row `· <pass> · 0.00ms` flood collapses.  Rows
     * that moved instructions or took measurable time print once with a `*`
     * repeat marker; everything else folds into one brace-grouped quiet line
     * (e.g. `tbuf-{private-object,promote-alloca}` for consecutive pairs).
     */
    typedef struct {
      const char *name;
      size_t count;
      double time_ms;
      size_t before_insts;
      size_t after_insts;
      size_t max_delta;
    } dump_agg_t;
    dump_agg_t agg[NYIR_MAX_PASS_STATS] = {{0}};
    size_t agg_count = 0;
    const char *quiet_seq[NYIR_MAX_PASS_STATS] = {0};
    size_t quiet_len = 0;
    size_t quiet_rows = 0;
    double quiet_ms = 0.0;
    for (size_t i = 0; i < stats->pass_count; ++i) {
      const nyr_pass_stat_t *r = &stats->passes[i];
      const char *name = r->name ? r->name : "unknown";
      size_t delta = r->before_insts > r->after_insts
                         ? r->before_insts - r->after_insts
                         : r->after_insts - r->before_insts;
      bool informative = delta != 0 || r->time_ms >= 0.005;
      if (!informative) {
        quiet_rows++;
        quiet_ms += r->time_ms;
        if (quiet_len < NYIR_MAX_PASS_STATS)
          quiet_seq[quiet_len++] = name;
        continue;
      }
      size_t slot = agg_count;
      for (size_t j = 0; j < agg_count; ++j) {
        if (strcmp(agg[j].name, name) == 0) {
          slot = j;
          break;
        }
      }
      if (slot == agg_count && agg_count < NYIR_MAX_PASS_STATS) {
        agg[agg_count++] = (dump_agg_t){.name = name,
                                        .count = 0,
                                        .time_ms = 0.0,
                                        .before_insts = 0,
                                        .after_insts = 0,
                                        .max_delta = 0};
      }
      if (slot >= NYIR_MAX_PASS_STATS)
        continue;
      if (agg[slot].count == 0)
        agg[slot].before_insts = r->before_insts;
      agg[slot].count++;
      agg[slot].time_ms += r->time_ms;
      agg[slot].after_insts = r->after_insts;
      size_t d = agg[slot].before_insts > agg[slot].after_insts
                     ? agg[slot].before_insts - agg[slot].after_insts
                     : agg[slot].after_insts - agg[slot].before_insts;
      if (d > agg[slot].max_delta)
        agg[slot].max_delta = d;
    }
    if (agg_count + quiet_rows > 12 && !getenv("NYTRIX_PASS_STATS_FULL") &&
        !getenv("NYTRIX_VERBOSE_RAW")) {
      size_t listed = 0, moved = 0;
      for (size_t i = 0; i < agg_count; ++i)
        if (agg[i].max_delta > 0)
          moved++;
      fprintf(out, "  passes: %zu rows, %.2fms; ", stats->pass_count,
              stats->total_time_ms);
      for (size_t i = 0; i < agg_count && listed < 6; ++i) {
        if (agg[i].max_delta == 0)
          continue;
        fprintf(out, "%s%s×%zu(-%zu)", listed ? ", " : "moved: ", agg[i].name,
                agg[i].count, agg[i].max_delta);
        listed++;
      }
      if (moved > listed)
        fprintf(out, " +%zu", moved - listed);
      if (moved == 0)
        fputs("no net instruction changes", out);
      if (quiet_rows)
        fprintf(out, "; quiet %zu rows %.2fms", quiet_rows, quiet_ms);
      fputc('\n', out);
      return;
    }
    size_t max_delta = 0;
    for (size_t i = 0; i < agg_count; ++i)
      if (agg[i].max_delta > max_delta)
        max_delta = agg[i].max_delta;
    fprintf(out, "nyr passes  time_ms  inst Δ  change\n");
    for (size_t i = 0; i < agg_count; ++i) {
      size_t delta = agg[i].max_delta;
      char spark[9] = "--------";
      if (max_delta && delta) {
        size_t bars = (delta * 8 + max_delta - 1) / max_delta;
        if (bars > 8)
          bars = 8;
        memset(spark, '#', bars);
        memset(spark + bars, '-', 8 - bars);
      }
      char label[32];
      snprintf(label, sizeof(label), "%s%s", agg[i].name,
               agg[i].count > 1 ? "*" : "");
      /*
       * Show per-name info even when aggregated: total time + net change.
       */
      fprintf(out, "  %-20s %7.2f  %c%-5zu %s  (×%zu)\n", label, agg[i].time_ms,
              agg[i].after_insts < agg[i].before_insts   ? '-'
              : agg[i].after_insts > agg[i].before_insts ? '+'
                                                         : '=',
              delta, spark, agg[i].count);
    }
    if (quiet_rows) {
      /*
       * Brace-group consecutive same-family quiet passes for one line.
       */
      char grouped[1024] = {0};
      size_t glen = 0;
      size_t shown = 0;
      /*
       * First compress to ordered distinct runs with counts.
       */
      const char *runs[NYIR_MAX_PASS_STATS] = {0};
      size_t rcounts[NYIR_MAX_PASS_STATS] = {0};
      size_t rlen = 0;
      for (size_t i = 0; i < quiet_len; ++i) {
        if (rlen && strcmp(runs[rlen - 1], quiet_seq[i]) == 0) {
          rcounts[rlen - 1]++;
        } else if (rlen < NYIR_MAX_PASS_STATS) {
          runs[rlen] = quiet_seq[i];
          rcounts[rlen] = 1;
          rlen++;
        }
      }
      /*
       * Group consecutive tbuf_/loop_/inline_/etc. pairs with braces.
       */
      for (size_t i = 0; i < rlen && shown < 10;) {
        char token[256] = {0};
        size_t next = i + 1;
        /*
         * Common-prefix check (mirrors pipeline.c grouping).
         */
        size_t prefix = 0;
        if (i + 1 < rlen) {
          const char *a = runs[i];
          const char *b = runs[i + 1];
          size_t k = 0;
          size_t last_sep = 0;
          while (a[k] && b[k] && a[k] == b[k]) {
            if (a[k] == '_' || a[k] == '-')
              last_sep = k + 1;
            k++;
          }
          if (last_sep >= 2 && a[last_sep] && b[last_sep])
            prefix = last_sep;
        }
        if (prefix) {
          size_t ge = i + 1;
          while (ge + 1 < rlen) {
            const char *a = runs[ge];
            const char *b = runs[ge + 1];
            size_t k = 0;
            size_t ls = 0;
            while (a[k] && b[k] && a[k] == b[k]) {
              if (a[k] == '_' || a[k] == '-')
                ls = k + 1;
              k++;
            }
            if (ls != prefix || strncmp(runs[i], runs[ge + 1], prefix) != 0)
              break;
            ge++;
          }
          /*
           * Render prefix-{suf1,suf2}.
           */
          char pfx[64] = {0};
          size_t pl = prefix < sizeof(pfx) - 1 ? prefix : sizeof(pfx) - 1;
          for (size_t k = 0; k < pl; ++k)
            pfx[k] = runs[i][k] == '_' ? '-' : runs[i][k];
          size_t pos = snprintf(token, sizeof(token), "%s{", pfx);
          for (size_t k = i; k <= ge && pos < sizeof(token) - 1; ++k) {
            char suf[64] = {0};
            size_t sl = 0;
            for (const char *p = runs[k] + prefix; *p && sl + 1 < sizeof(suf);
                 ++p, ++sl)
              suf[sl] = *p == '_' ? '-' : *p;
            suf[sl] = '\0';
            pos += snprintf(token + pos, sizeof(token) - pos, "%s%s",
                            k > i ? "," : "", suf);
            if (rcounts[k] > 1)
              pos += snprintf(token + pos, sizeof(token) - pos, "×%zu",
                              rcounts[k]);
          }
          snprintf(token + strlen(token), sizeof(token) - strlen(token), "}");
          next = ge + 1;
        } else {
          /*
           * Suffix check for *-sroa / *-elim families.
           */
          size_t slen = 0;
          if (i + 1 < rlen) {
            const char *a = runs[i];
            const char *b = runs[i + 1];
            size_t al = strlen(a);
            size_t bl = strlen(b);
            size_t k = 0;
            while (k < al && k < bl && a[al - 1 - k] == b[bl - 1 - k])
              k++;
            if (k >= 4) {
              size_t as = al - k;
              size_t bs = bl - k;
              if (as > 1 && bs > 1 && (a[as] == '_' || a[as] == '-') &&
                  (b[bs] == '_' || b[bs] == '-'))
                slen = k;
            }
          }
          if (slen) {
            size_t al = strlen(runs[i]);
            const char *suf = runs[i] + al - slen;
            char dsuf[64] = {0};
            size_t dl = 0;
            for (const char *p = suf; *p && dl + 1 < sizeof(dsuf); ++p, ++dl)
              dsuf[dl] = *p == '_' ? '-' : *p;
            dsuf[dl] = '\0';
            size_t ge = i + 1;
            while (ge + 1 < rlen) {
              const char *nxt = runs[ge + 1];
              size_t nl = strlen(nxt);
              if (nl < slen || strcmp(nxt + nl - slen, suf) != 0)
                break;
              /*
               * Require same suffix length via shared separator.
               */
              size_t a2l = strlen(runs[ge]);
              size_t b2l = nl;
              size_t kk = 0;
              while (kk < a2l && kk < b2l &&
                     runs[ge][a2l - 1 - kk] == nxt[b2l - 1 - kk])
                kk++;
              if (kk != slen)
                break;
              ge++;
            }
            size_t pos = snprintf(token, sizeof(token), "{");
            for (size_t k = i; k <= ge && pos < sizeof(token) - 1; ++k) {
              size_t kl = strlen(runs[k]);
              char stem[64] = {0};
              size_t stl = kl > slen ? kl - slen : 0;
              if (stl >= sizeof(stem))
                stl = sizeof(stem) - 1;
              for (size_t s = 0; s < stl; ++s)
                stem[s] = runs[k][s] == '_' ? '-' : runs[k][s];
              stem[stl] = '\0';
              pos += snprintf(token + pos, sizeof(token) - pos, "%s%s",
                              k > i ? "," : "", stem);
              if (rcounts[k] > 1)
                pos += snprintf(token + pos, sizeof(token) - pos, "×%zu",
                                rcounts[k]);
            }
            snprintf(token + strlen(token), sizeof(token) - strlen(token),
                     "}%s", dsuf);
            next = ge + 1;
          } else {
            char disp[64] = {0};
            size_t dl = 0;
            for (const char *p = runs[i]; *p && dl + 1 < sizeof(disp);
                 ++p, ++dl)
              disp[dl] = *p == '_' ? '-' : *p;
            disp[dl] = '\0';
            if (rcounts[i] > 1)
              snprintf(token, sizeof(token), "%s×%zu", disp, rcounts[i]);
            else
              snprintf(token, sizeof(token), "%s", disp);
          }
        }
        size_t need = strlen(token) + (shown ? 2 : 1) + 1;
        if (glen + need >= sizeof(grouped))
          break;
        glen += (size_t)snprintf(grouped + glen, sizeof(grouped) - glen, "%s%s",
                                 shown ? ", " : " ", token);
        shown++;
        i = next;
      }
      size_t hidden = rlen > shown ? rlen - shown : 0;
      /*
       * Truncate long quiet lists to one line.
       */
      char short_grouped[72] = {0};
      snprintf(short_grouped, sizeof(short_grouped), "%.60s%s", grouped,
               strlen(grouped) > 60 ? "…" : "");
      if (hidden)
        fprintf(out, "  (quiet: %zu row%s, %.2fms:%s, +%zu more)\n", quiet_rows,
                quiet_rows == 1 ? "" : "s", quiet_ms, short_grouped, hidden);
      else
        fprintf(out, "  (quiet: %zu row%s, %.2fms:%s)\n", quiet_rows,
                quiet_rows == 1 ? "" : "s", quiet_ms, short_grouped);
    }
    fprintf(out, "  total                %7.2f ms\n", stats->total_time_ms);
  }
}

size_t nyr_max_local(const nyr_func_t *f) {
  if (!f || (f->len && !f->data))
    return 0;
  int64_t mx = -1;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if ((in->op == NYIR_LOAD_LOCAL || in->op == NYIR_STORE_LOCAL ||
         in->op == NYIR_ADDR_LOCAL) &&
        in->imm > mx)
      mx = in->imm;
  }
  return mx < 0 ? 0 : (uint64_t)mx >= SIZE_MAX ? SIZE_MAX : (size_t)mx + 1;
}
