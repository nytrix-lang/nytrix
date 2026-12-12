/*
 * Indexed redundant-load elimination needs a real object extent and bounded
 * byte offset. Different SSA heap allocators can return the same address
 * after free/reuse, and unknown shifts can wrap into another allocation.
 */
#include "opt.h"

static int rle_test_call(nyr_func_t *f, const char *name, int first,
                         unsigned effects) {
  nyr_inst_t in = nyr_opt_inst(NYIR_CALL);
  in.symbol = name;
  in.a = first;
  in.imm = first < 0 ? 0 : 1;
  in.effects = effects;
  return nyr_ir_emit(f, in);
}

static int rle_test_offset(nyr_func_t *f, int index, int shift) {
  int sh = nyr_opt_const(f, shift);
  return nyr_opt_binop(f, NYIR_SHL_I64, index, sh);
}

static int rle_test_load(nyr_func_t *f, int address) {
  return nyr_opt_emit_abc(f, NYIR_LOAD_I64, address, -1, -1);
}

static void rle_test_store(nyr_func_t *f, int address, int value) {
  (void)nyr_opt_emit_abc(f, NYIR_STORE_I64, address, -1, value);
}

static bool rle_test_run(nyr_func_t *f, size_t load_pc, nyr_op_t expected,
                          const char *label) {
  char err[256] = {0};
  bool ok = nyr_alias_analysis(f) && nyr_ir_verify(f, err, sizeof(err)) &&
            nyr_redundant_load_elim(f) &&
            nyr_ir_verify(f, err, sizeof(err)) && load_pc < f->len &&
            f->data[load_pc].op == expected;
  if (!ok) {
    fprintf(stderr, "[rle-indexed] %s: expected %s at %zu: %s\n", label,
            nyr_op_name(expected), load_pc, err);
    nyr_dump(stderr, f, label);
  }
  nyr_ir_func_free(f);
  return ok;
}

/*
 * A bounded index has a whole 8-byte footprint inside each distinct ALLOCA.
 * An invalid range, an out-of-bounds maximum, a wrapping shift, and the
 * explicit opt-out must each prevent the different-object shortcut.
 */
static bool rle_test_distinct(int64_t min, int64_t max, bool has_range,
                              int64_t alloc_bytes, bool disable,
                              bool expect_forward, const char *label) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  if ((disable ? nyr_opt_setenv("NYTRIX_NO_RLE_INDEXED_DISJOINT", "1")
               : nyr_opt_unsetenv("NYTRIX_NO_RLE_INDEXED_DISJOINT")) != 0)
    return false;
  int left = nyr_opt_emit_imm(&f, NYIR_ALLOCA, alloc_bytes);
  int right = nyr_opt_emit_imm(&f, NYIR_ALLOCA, alloc_bytes);
  int index = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  if (has_range)
    f.data[f.len - 1].range = (nyr_range_t){.has_min = true,
                                             .has_max = true,
                                             .min = min,
                                             .max = max};
  int offset = rle_test_offset(&f, index, 3);
  int left_addr = nyr_opt_binop(&f, NYIR_ADD_I64, left, offset);
  int right_addr = nyr_opt_binop(&f, NYIR_ADD_I64, right, offset);
  int first = rle_test_load(&f, left_addr);
  int value = nyr_opt_const(&f, 93);
  rle_test_store(&f, right_addr, value);
  size_t reload_pc = f.len;
  int reload = rle_test_load(&f, left_addr);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, first, reload));
  bool ok = rle_test_run(&f, reload_pc,
                         expect_forward ? NYIR_COPY : NYIR_LOAD_I64, label);
  (void)nyr_opt_unsetenv("NYTRIX_NO_RLE_INDEXED_DISJOINT");
  return ok;
}

/*
 * Even when indexed-disjoint is disabled, an affine same-base constant
 * difference has exact circular-interval semantics and remains available.
 */
static bool rle_test_affine_optout(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  if (nyr_opt_setenv("NYTRIX_NO_RLE_INDEXED_DISJOINT", "1") != 0)
    return false;
  int base = nyr_opt_emit_imm(&f, NYIR_ALLOCA, 32);
  int index = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int offset = rle_test_offset(&f, index, 3);
  int addr = nyr_opt_binop(&f, NYIR_ADD_I64, base, offset);
  int eight = nyr_opt_const(&f, 8);
  int neighbor = nyr_opt_binop(&f, NYIR_ADD_I64, addr, eight);
  int first = rle_test_load(&f, addr);
  int value = nyr_opt_const(&f, 99);
  rle_test_store(&f, neighbor, value);
  size_t at = f.len;
  int last = rle_test_load(&f, addr);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, first, last));
  bool ok = rle_test_run(&f, at, NYIR_COPY, "affine-under-optout");
  (void)nyr_opt_unsetenv("NYTRIX_NO_RLE_INDEXED_DISJOINT");
  return ok;
}

/*
 * Two calls to malloc are not distinct roots once the first has been freed.
 * Keep the load even when the addresses have constant zero offsets.
 */
static bool rle_test_free_reuse(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int size = nyr_opt_const(&f, 32);
  int first_root = rle_test_call(&f, "malloc", size, NYIR_EFFECT_CALL |
                                NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_MAY_TRAP);
  (void)rle_test_call(&f, "free", first_root,
                      NYIR_EFFECT_CALL | NYIR_EFFECT_WRITE_MEMORY);
  int next_root = rle_test_call(&f, "malloc", size, NYIR_EFFECT_CALL |
                               NYIR_EFFECT_ALLOCATION | NYIR_EFFECT_MAY_TRAP);
  int read = rle_test_load(&f, first_root);
  int value = nyr_opt_const(&f, 73);
  rle_test_store(&f, next_root, value);
  size_t at = f.len;
  int last = rle_test_load(&f, first_root);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, read, last));
  return rle_test_run(&f, at, NYIR_LOAD_I64, "freed-heap-root-reuse");
}

/*
 * The unknown or volatile call must clear memory facts even if a bounded
 * index is available; no two allocas can establish a call's effect target.
 */
static bool rle_test_unknown_call(bool is_volatile) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int base = nyr_opt_emit_imm(&f, NYIR_ALLOCA, 32);
  int first = rle_test_load(&f, base);
  (void)rle_test_call(&f, "unknown_memory_effect", -1,
                      NYIR_EFFECT_CALL | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT |
                          (is_volatile ? NYIR_EFFECT_VOLATILE : 0));
  size_t at = f.len;
  int last = rle_test_load(&f, base);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, first, last));
  return rle_test_run(&f, at, NYIR_LOAD_I64,
                      is_volatile ? "volatile-unknown-call" : "unknown-call");
}

/*
 * Only locals whose address is never taken can survive an arbitrary call;
 * a hidden pointer to an address-taken slot can be used by that call.
 */
static bool rle_test_local_call(bool address_taken) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int value = nyr_opt_const(&f, 11);
  nyr_inst_t store = nyr_opt_inst(NYIR_STORE_LOCAL);
  store.imm = 0;
  store.a = value;
  (void)nyr_ir_emit(&f, store);
  if (address_taken)
    (void)nyr_opt_emit_imm(&f, NYIR_ADDR_LOCAL, 0);
  (void)rle_test_call(&f, "unknown_memory_effect", -1,
                      NYIR_EFFECT_CALL | NYIR_EFFECT_UNKNOWN_SIDE_EFFECT);
  size_t at = f.len;
  int result = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  nyr_opt_ret(&f, result);
  return rle_test_run(&f, at,
                      address_taken ? NYIR_LOAD_LOCAL : NYIR_COPY,
                      address_taken ? "address-taken-local-call"
                                    : "private-local-call");
}

typedef enum {
  RLE_RAW_MALLOC,
  RLE_RAW_CALLOC,
  RLE_TYPED_TBUF,
  RLE_HOST_MALLOC,
  RLE_HOST_CALLOC,
  RLE_MANAGED_MALLOC,
  RLE_MUTABLE_TBUF,
  RLE_STACK,
} rle_heap_kind_t;

/*
 * Allocator calls use actual raw argument counts; hosted C malloc/calloc are
 * tested only with untagged_values and the shared builtin contract enabled.
 */
static int rle_test_alloc(nyr_func_t *f, rle_heap_kind_t kind, int count,
                          int elem) {
  if (kind == RLE_STACK)
    return nyr_opt_emit_imm(f, NYIR_ALLOCA, 32);
  nyr_inst_t in = nyr_opt_inst(NYIR_CALL);
  in.symbol = kind == RLE_RAW_MALLOC      ? "rt_malloc_raw_i64"
              : kind == RLE_RAW_CALLOC    ? "rt_calloc_raw_i64"
              : kind == RLE_TYPED_TBUF    ? "rt_tbuf_new_typed_raw"
              : kind == RLE_HOST_MALLOC   ? "malloc"
              : kind == RLE_HOST_CALLOC   ? "calloc"
              : kind == RLE_MUTABLE_TBUF  ? "rt_tbuf_new_raw"
                                          : "rt_malloc_i64";
  bool two = kind == RLE_TYPED_TBUF || kind == RLE_HOST_CALLOC ||
             kind == RLE_MUTABLE_TBUF;
  in.a = count;
  in.b = two ? elem : -1;
  in.imm = two ? 2 : 1;
  in.scalar_class = NYIR_SCALAR_POINTER;
  in.effects = NYIR_EFFECT_CALL | NYIR_EFFECT_ALLOCATION |
               NYIR_EFFECT_MAY_TRAP;
  return nyr_ir_emit(f, in);
}

/*
 * A positive heap proof needs both object extents and actual non-null facts:
 * direct successful stores to both payload bases. Optional adversaries remove
 * a probe, publish a pointer, free/reuse storage, or cross an opaque call.
 * None of these cases relies on the spelling of two SSA roots alone.
 */
static bool rle_test_heap(rle_heap_kind_t left_kind,
                           rle_heap_kind_t right_kind, bool hosted_no_builtin,
                           bool omit_probe, bool publish_pointer,
                           bool lifetime_call, bool disable,
                           int64_t index_min, int64_t index_max,
                           bool expect_forward, const char *name) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  f.untagged_values = left_kind == RLE_HOST_MALLOC ||
                      left_kind == RLE_HOST_CALLOC ||
                      right_kind == RLE_HOST_MALLOC ||
                      right_kind == RLE_HOST_CALLOC;
  f.no_builtin = hosted_no_builtin;
  if ((disable ? nyr_opt_setenv("NYTRIX_NO_RLE_INDEXED_DISJOINT", "1")
               : nyr_opt_unsetenv("NYTRIX_NO_RLE_INDEXED_DISJOINT")) != 0)
    return false;
  int count = nyr_opt_const(&f, 4);
  int elem = nyr_opt_const(&f, 8);
  int size = nyr_opt_const(&f, 32);
  int left = rle_test_alloc(&f, left_kind,
                            left_kind == RLE_TYPED_TBUF ||
                                    left_kind == RLE_HOST_CALLOC ||
                                    left_kind == RLE_MUTABLE_TBUF
                                ? count : size,
                            elem);
  int right = rle_test_alloc(&f, right_kind,
                             right_kind == RLE_TYPED_TBUF ||
                                     right_kind == RLE_HOST_CALLOC ||
                                     right_kind == RLE_MUTABLE_TBUF
                                 ? count : size,
                             elem);
  int initialized = nyr_opt_const(&f, 13);
  if (!omit_probe && left_kind != RLE_STACK)
    rle_test_store(&f, left, initialized);
  if (right_kind != RLE_STACK)
    rle_test_store(&f, right, initialized);
  if (publish_pointer) {
    int captured = nyr_opt_emit_imm(&f, NYIR_ALLOCA, 8);
    rle_test_store(&f, captured, left);
  }
  if (lifetime_call)
    (void)rle_test_call(&f, "rt_free_raw", left,
                        NYIR_EFFECT_CALL | NYIR_EFFECT_WRITE_MEMORY);
  int index = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  f.data[f.len - 1].range = (nyr_range_t){.has_min = true,
                                           .has_max = true,
                                           .min = index_min,
                                           .max = index_max};
  int offset = rle_test_offset(&f, index, 3);
  int left_addr = nyr_opt_binop(&f, NYIR_ADD_I64, left, offset);
  int right_addr = nyr_opt_binop(&f, NYIR_ADD_I64, right, offset);
  int previous = rle_test_load(&f, left_addr);
  int overwritten = nyr_opt_const(&f, 19);
  rle_test_store(&f, right_addr, overwritten);
  size_t reload_pc = f.len;
  int reloaded = rle_test_load(&f, left_addr);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, previous, reloaded));
  bool ok = rle_test_run(&f, reload_pc,
                         expect_forward ? NYIR_COPY : NYIR_LOAD_I64, name);
  (void)nyr_opt_unsetenv("NYTRIX_NO_RLE_INDEXED_DISJOINT");
  return ok;
}

/*
 * A known rt_tbuf_len_raw read cannot free or resize its payload, whereas
 * an opaque read-looking call or a CFG edge offers no such lifetime proof.
 */
static bool rle_test_heap_observer(bool opaque, bool cross_edge) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  (void)nyr_opt_unsetenv("NYTRIX_NO_RLE_INDEXED_DISJOINT");
  int count = nyr_opt_const(&f, 4);
  int elem = nyr_opt_const(&f, 8);
  int left = rle_test_alloc(&f, RLE_TYPED_TBUF, count, elem);
  int right = rle_test_alloc(&f, RLE_TYPED_TBUF, count, elem);
  int initial = nyr_opt_const(&f, 9);
  rle_test_store(&f, left, initial);
  rle_test_store(&f, right, initial);
  if (cross_edge) {
    nyr_opt_br(&f, 89);
    nyr_opt_label(&f, 89);
  }
  int index = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  f.data[f.len - 1].range = (nyr_range_t){.has_min = true,
                                           .has_max = true,
                                           .min = 0,
                                           .max = 3};
  int offset = rle_test_offset(&f, index, 3);
  int addr1 = nyr_opt_binop(&f, NYIR_ADD_I64, left, offset);
  int addr2 = nyr_opt_binop(&f, NYIR_ADD_I64, right, offset);
  int first = rle_test_load(&f, addr1);
  (void)rle_test_call(&f, opaque ? "unknown_readonly" : "rt_tbuf_len_raw",
                      left, NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY |
                                NYIR_EFFECT_MAY_TRAP);
  int overwrite = nyr_opt_const(&f, 77);
  rle_test_store(&f, addr2, overwrite);
  size_t pc = f.len;
  int last = rle_test_load(&f, addr1);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, first, last));
  return rle_test_run(&f, pc,
                      !opaque && !cross_edge ? NYIR_COPY : NYIR_LOAD_I64,
                      cross_edge ? "heap-cross-cfg-edge"
                      : opaque  ? "heap-opaque-read-call"
                                : "typed-buffer-length-observer");
}

/*
 * A raw malloc may recycle the first allocation immediately after rt_free.
 * This is a true positive root match despite distinct CALL/SSA instructions,
 * so a reused address must not be certified disjoint.
 */
static bool rle_test_raw_free_reuse(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  (void)nyr_opt_unsetenv("NYTRIX_NO_RLE_INDEXED_DISJOINT");
  int bytes = nyr_opt_const(&f, 32);
  int first = rle_test_alloc(&f, RLE_RAW_MALLOC, bytes, -1);
  int value = nyr_opt_const(&f, 13);
  rle_test_store(&f, first, value);
  (void)rle_test_call(&f, "rt_free_raw", first,
                      NYIR_EFFECT_CALL | NYIR_EFFECT_WRITE_MEMORY);
  int second = rle_test_alloc(&f, RLE_RAW_MALLOC, bytes, -1);
  rle_test_store(&f, second, value);
  int index = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  f.data[f.len - 1].range = (nyr_range_t){.has_min = true,
                                           .has_max = true,
                                           .min = 0,
                                           .max = 3};
  int offset = rle_test_offset(&f, index, 3);
  int first_addr = nyr_opt_binop(&f, NYIR_ADD_I64, first, offset);
  int second_addr = nyr_opt_binop(&f, NYIR_ADD_I64, second, offset);
  int prior = rle_test_load(&f, first_addr);
  rle_test_store(&f, second_addr, value);
  size_t pc = f.len;
  int last = rle_test_load(&f, first_addr);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, prior, last));
  return rle_test_run(&f, pc, NYIR_LOAD_I64, "raw-free-and-address-reuse");
}

/*
 * A typed buffer can return null on overflow. A negative requested element
 * count also changes to zero at runtime, so neither is a proven logical
 * extent even if the implementation reserves spare capacity.
 */
static bool rle_test_tbuf_bad_extent(bool overflow) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  (void)nyr_opt_unsetenv("NYTRIX_NO_RLE_INDEXED_DISJOINT");
  int count = nyr_opt_const(&f, overflow ? INT64_MAX : -1);
  int elem = nyr_opt_const(&f, 8);
  int bad = rle_test_alloc(&f, RLE_TYPED_TBUF, count, elem);
  int good_count = nyr_opt_const(&f, 4);
  int good = rle_test_alloc(&f, RLE_TYPED_TBUF, good_count, elem);
  int value = nyr_opt_const(&f, 17);
  rle_test_store(&f, bad, value);
  rle_test_store(&f, good, value);
  int first = rle_test_load(&f, bad);
  rle_test_store(&f, good, value);
  size_t pc = f.len;
  int last = rle_test_load(&f, bad);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, first, last));
  return rle_test_run(&f, pc, NYIR_LOAD_I64,
                      overflow ? "tbuf-allocation-overflow"
                               : "tbuf-negative-logical-count");
}

/*
 * A forward edge can carry a memory fact through a proven read-only call
 * and a store to a private local, but not through an escaping local store.
 */
static bool rle_test_edge_barriers(bool address_taken, bool disable) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  if ((disable ? nyr_opt_setenv("NYTRIX_NO_RLE_INDEXED_DISJOINT", "1")
               : nyr_opt_unsetenv("NYTRIX_NO_RLE_INDEXED_DISJOINT")) != 0)
    return false;
  int base = nyr_opt_emit_imm(&f, NYIR_ALLOCA, 32);
  if (address_taken)
    (void)nyr_opt_emit_imm(&f, NYIR_ADDR_LOCAL, 0);
  int first = rle_test_load(&f, base);
  int value = nyr_opt_const(&f, 11);
  nyr_opt_br(&f, 42);
  nyr_opt_label(&f, 42);
  nyr_inst_t call = nyr_opt_inst(NYIR_CALL);
  call.symbol = "rt_tbuf_len_raw";
  call.a = base;
  call.imm = 1;
  call.flags = NYIR_INST_F_EFFECTS_KNOWN;
  call.effects = NYIR_EFFECT_CALL | NYIR_EFFECT_READ_MEMORY;
  (void)nyr_ir_emit(&f, call);
  nyr_inst_t store = nyr_opt_inst(NYIR_STORE_LOCAL);
  store.imm = 0;
  store.a = value;
  (void)nyr_ir_emit(&f, store);
  size_t at = f.len;
  int last = rle_test_load(&f, base);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, first, last));
  bool ok = rle_test_run(&f, at,
                         address_taken || disable ? NYIR_LOAD_I64 : NYIR_COPY,
                         "edge-readonly-private-local");
  (void)nyr_opt_unsetenv("NYTRIX_NO_RLE_INDEXED_DISJOINT");
  return ok;
}

int main(void) {
  bool ok = rle_test_distinct(0, 3, true, 32, false, true,
                              "bounded-distinct-stacks") &&
            rle_test_distinct(0, 3, true, 32, true, false,
                              "indexed-optout") &&
            rle_test_distinct(0, 0, false, 32, false, false,
                              "unbounded-dynamic-index") &&
            rle_test_distinct(0, 3, true, 24, false, false,
                              "out-of-extent-index") &&
            rle_test_distinct(0, INT64_MAX, true, 32, false, false,
                              "overflowing-dynamic-shift") &&
            rle_test_distinct(-1, 2, true, 32, false, false,
                              "negative-dynamic-index") &&
            rle_test_affine_optout() && rle_test_free_reuse() &&
            rle_test_unknown_call(false) && rle_test_unknown_call(true) &&
            rle_test_local_call(false) && rle_test_local_call(true) &&
            rle_test_edge_barriers(false, false) &&
            rle_test_edge_barriers(true, false) &&
            rle_test_edge_barriers(false, true) &&
            rle_test_heap(RLE_RAW_MALLOC, RLE_RAW_MALLOC, false, false,
                          false, false, false, 0, 3, true,
                          "raw-malloc-live-indexed") &&
            rle_test_heap(RLE_RAW_CALLOC, RLE_RAW_MALLOC, false, false,
                          false, false, false, 0, 3, true,
                          "raw-calloc-live-indexed") &&
            rle_test_heap(RLE_TYPED_TBUF, RLE_TYPED_TBUF, false, false,
                          false, false, false, 0, 3, true,
                          "typed-tbuf-live-indexed") &&
            rle_test_heap(RLE_TYPED_TBUF, RLE_RAW_MALLOC, false, false,
                          false, false, false, 0, 3, true,
                          "typed-vs-raw-live-indexed") &&
            rle_test_heap(RLE_TYPED_TBUF, RLE_STACK, false, false,
                          false, false, false, 0, 3, true,
                          "typed-vs-stack-live-indexed") &&
            rle_test_heap(RLE_HOST_MALLOC, RLE_HOST_CALLOC, false, false,
                          false, false, false, 0, 3, true,
                          "hosted-malloc-calloc") &&
            rle_test_heap(RLE_HOST_MALLOC, RLE_HOST_CALLOC, true, false,
                          false, false, false, 0, 3, false,
                          "hosted-no-builtin") &&
            rle_test_heap(RLE_RAW_MALLOC, RLE_TYPED_TBUF, false, true,
                          false, false, false, 0, 3, false,
                          "heap-null-unproven") &&
            rle_test_heap(RLE_RAW_MALLOC, RLE_TYPED_TBUF, false, false,
                          false, false, true, 0, 3, false,
                          "heap-proof-optout") &&
            rle_test_heap(RLE_RAW_MALLOC, RLE_TYPED_TBUF, false, false,
                          false, false, false, 0, 4, false,
                          "heap-outside-extent") &&
            rle_test_heap(RLE_RAW_MALLOC, RLE_TYPED_TBUF, false, false,
                          false, false, false, 0, INT64_MAX, false,
                          "heap-overflowing-offset") &&
            rle_test_heap(RLE_RAW_MALLOC, RLE_TYPED_TBUF, false, false,
                          true, false, false, 0, 3, false,
                          "heap-published-pointer") &&
            rle_test_heap(RLE_RAW_MALLOC, RLE_TYPED_TBUF, false, false,
                          false, true, false, 0, 3, false,
                          "heap-free-before-store") &&
            rle_test_heap(RLE_MANAGED_MALLOC, RLE_TYPED_TBUF, false, false,
                          false, false, false, 0, 3, false,
                          "managed-allocator-unproven") &&
            rle_test_heap(RLE_MUTABLE_TBUF, RLE_TYPED_TBUF, false, false,
                          false, false, false, 0, 3, false,
                          "mutable-tbuf-unproven") &&
            rle_test_heap_observer(false, false) &&
            rle_test_heap_observer(true, false) &&
            rle_test_heap_observer(false, true) &&
            rle_test_raw_free_reuse() &&
            rle_test_tbuf_bad_extent(false) &&
            rle_test_tbuf_bad_extent(true);
  (void)nyr_opt_unsetenv("NYTRIX_NO_RLE_INDEXED_DISJOINT");
  if (ok)
    puts("[rle-indexed] bounded objects, modular affine, and barriers ok");
  return ok ? 0 : 1;
}
