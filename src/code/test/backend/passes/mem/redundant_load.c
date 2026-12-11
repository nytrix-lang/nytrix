/*
 * Redundant-load elimination must reuse a value only while the memory fact
 * remains valid. In particular, unknown calls and unknown alias classes are
 * conservative barriers.
 */
#include "opt.h"

#include <stdint.h>

static int64_t rle_cell_a = 17;
static int64_t rle_cell_b = 29;

static int emit_address(nyr_func_t *f, const void *address) {
  return nyr_opt_const(f, (int64_t)(intptr_t)address);
}

static int emit_symbol_address(nyr_func_t *f, const char *symbol) {
  return nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_ADDR_SYMBOL,
                                     .dst = -1,
                                     .a = -1,
                                     .b = -1,
                                     .c = -1,
                                     .d = -1,
                                     .e = -1,
                                     .f = -1,
                                     .symbol = symbol,
                                     .scalar_class = NYIR_SCALAR_POINTER});
}

static void add_local_anchor(nyr_func_t *f) {
  int zero = nyr_opt_const(f, 0);
  nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_STORE_LOCAL,
                              .dst = -1,
                              .a = zero,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = 0});
}

static int emit_load(nyr_func_t *f, int address) {
  return nyr_opt_emit_abc(f, NYIR_LOAD_I64, address, -1, -1);
}

static void emit_store(nyr_func_t *f, int address, int value) {
  nyr_opt_emit_abc(f, NYIR_STORE_I64, address, -1, value);
}

static int emit_vec4_load_f64(nyr_func_t *f, int address) {
  return nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_VEC4_LOAD_F64,
                                     .dst = -1,
                                     .a = address,
                                     .b = -1,
                                     .c = -1,
                                     .d = -1,
                                     .e = -1,
                                     .f = -1,
                                     .scalar_class = NYIR_SCALAR_F64,
                                     .effects = NYIR_EFFECT_READ_MEMORY |
                                                NYIR_EFFECT_MAY_TRAP});
}

static void emit_vec4_store_f64(nyr_func_t *f, int address, int value) {
  nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_VEC4_STORE_F64,
                              .dst = -1,
                              .a = address,
                              .b = value,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .scalar_class = NYIR_SCALAR_F64,
                              .effects = NYIR_EFFECT_WRITE_MEMORY |
                                         NYIR_EFFECT_MAY_TRAP});
}

static void emit_copy_struct(nyr_func_t *f, int destination, int source) {
  nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_COPY_STRUCT,
                              .dst = -1,
                              .a = destination,
                              .b = source,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = 8,
                              .effects = NYIR_EFFECT_READ_MEMORY |
                                         NYIR_EFFECT_WRITE_MEMORY |
                                         NYIR_EFFECT_MAY_TRAP});
}

static void emit_unknown_call(nyr_func_t *f) {
  nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_CALL,
                              .dst = -1,
                              .a = -1,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .symbol = "unknown_memory_effect",
                              .effects = NYIR_EFFECT_UNKNOWN_SIDE_EFFECT});
}

static bool prepare(nyr_func_t *f, const char *name) {
  char err[256] = {0};
  if (!nyr_alias_analysis(f) || !nyr_ir_verify(f, err, sizeof(err))) {
    fprintf(stderr, "[%s] setup failed: %s\n", name, err);
    return false;
  }
  return true;
}

static int count_loads(const nyr_func_t *f) {
  int count = 0;
  for (size_t i = 0; i < f->len; ++i)
    count += f->data[i].op == NYIR_LOAD_I64;
  return count;
}

static int count_vec4_loads_f64(const nyr_func_t *f) {
  int count = 0;
  for (size_t i = 0; i < f->len; ++i)
    count += f->data[i].op == NYIR_VEC4_LOAD_F64;
  return count;
}

static bool run_positive(void) {
  const char *name = "rle-identical-address";
  nyr_func_t f;
  nyr_opt_begin(&f);
  add_local_anchor(&f);
  int address = emit_address(&f, &rle_cell_a);
  int first = emit_load(&f, address);
  int second = emit_load(&f, address);
  int sum = nyr_opt_binop(&f, NYIR_ADD_I64, first, second);
  nyr_opt_ret(&f, sum);
  if (!prepare(&f, name)) {
    nyr_ir_func_free(&f);
    return false;
  }
  long long before = nyr_opt_eval(&f, name);
  bool ok = nyr_redundant_load_elim(&f) && nyr_opt_verify(&f, name) &&
            count_loads(&f) == 1;
  long long after = ok ? nyr_opt_eval(&f, name) : 0;
  if (!ok) {
    fprintf(stderr, "[%s] expected one load after forwarding\n", name);
    nyr_dump(stderr, &f, name);
  } else {
    nyr_opt_check(name, before, after, (long long)rle_cell_a * 2);
  }
  nyr_ir_func_free(&f);
  return ok && before == after;
}

static bool run_structural_store_load_forwarding(void) {
  const char *name = "rle-equivalent-indexed-address";
  nyr_func_t f;
  nyr_opt_begin(&f);
  int base = emit_address(&f, &rle_cell_a);
  int index = nyr_opt_const(&f, 0);
  int scale = nyr_opt_const(&f, 8);
  int write_offset = nyr_opt_binop(&f, NYIR_MUL_I64, index, scale);
  int read_offset = nyr_opt_binop(&f, NYIR_MUL_I64, scale, index);
  int write_address = nyr_opt_binop(&f, NYIR_ADD_I64, base, write_offset);
  int read_address = nyr_opt_binop(&f, NYIR_ADD_I64, read_offset, base);
  int value = nyr_opt_const(&f, 41);
  nyr_opt_emit_abc(&f, NYIR_STORE_I64, write_address, -1, value);
  size_t load_at = f.len;
  int loaded = nyr_opt_emit_abc(&f, NYIR_LOAD_I64, read_address, -1, -1);
  nyr_opt_ret(&f, loaded);
  if (!prepare(&f, name)) {
    nyr_ir_func_free(&f);
    return false;
  }
  bool ok = nyr_redundant_load_elim(&f) && nyr_opt_verify(&f, name) &&
            f.data[load_at].op == NYIR_COPY && f.data[load_at].a == value;
  if (!ok) {
    fprintf(stderr, "[%s] equivalent indexed load was not forwarded\n", name);
    nyr_dump(stderr, &f, name);
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_vector_store_forwarding(bool call_barrier) {
  const char *name = call_barrier ? "rle-vector-store-call-barrier"
                                  : "rle-vector-store-forward";
  static double vector_memory[4] = {3.0, 5.0, 7.0, 11.0};
  nyr_func_t f;
  nyr_opt_begin(&f);
  int base = emit_address(&f, vector_memory);
  int first_address, store_address, second_address;
  if (call_barrier) {
    int zero = nyr_opt_const(&f, 0);
    first_address = nyr_opt_binop(&f, NYIR_ADD_I64, base, zero);
    store_address = nyr_opt_binop(&f, NYIR_ADD_I64, base, zero);
    second_address = nyr_opt_binop(&f, NYIR_ADD_I64, base, zero);
  } else {
    int index = nyr_opt_const(&f, 3);
    int scale = nyr_opt_const(&f, 8);
    int first_offset = nyr_opt_binop(&f, NYIR_MUL_I64, index, scale);
    int store_offset = nyr_opt_binop(&f, NYIR_MUL_I64, scale, index);
    int second_offset = nyr_opt_binop(&f, NYIR_MUL_I64, index, scale);
    first_address = nyr_opt_binop(&f, NYIR_ADD_I64, base, first_offset);
    store_address = nyr_opt_binop(&f, NYIR_ADD_I64, store_offset, base);
    second_address = nyr_opt_binop(&f, NYIR_ADD_I64, base, second_offset);
  }
  int first = emit_vec4_load_f64(&f, first_address);
  emit_vec4_store_f64(&f, store_address, first);
  if (call_barrier)
    emit_unknown_call(&f);
  size_t second_load_at = f.len;
  int second = emit_vec4_load_f64(&f, second_address);
  int result = nyr_opt_const(&f, 0);
  nyr_opt_ret(&f, result);
  if (!prepare(&f, name)) {
    nyr_ir_func_free(&f);
    return false;
  }
  int expected_loads = call_barrier ? 2 : 1;
  bool ok = nyr_redundant_load_elim(&f) && nyr_opt_verify(&f, name) &&
            count_vec4_loads_f64(&f) == expected_loads &&
            (call_barrier || (f.data[second_load_at].op == NYIR_COPY &&
                              f.data[second_load_at].a == first)) &&
            second >= 0;
  if (!ok) {
    fprintf(stderr, "[%s] vector store forwarding/barrier was incorrect\n",
            name);
    nyr_dump(stderr, &f, name);
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_unknown_call_barrier(void) {
  const char *name = "rle-unknown-call-barrier";
  nyr_func_t f;
  nyr_opt_begin(&f);
  add_local_anchor(&f);
  int address = emit_address(&f, &rle_cell_a);
  int first = emit_load(&f, address);
  emit_unknown_call(&f);
  int second = emit_load(&f, address);
  int sum = nyr_opt_binop(&f, NYIR_ADD_I64, first, second);
  nyr_opt_ret(&f, sum);
  if (!prepare(&f, name)) {
    nyr_ir_func_free(&f);
    return false;
  }
  bool ok = nyr_redundant_load_elim(&f) && nyr_opt_verify(&f, name) &&
            count_loads(&f) == 2;
  if (!ok)
    fprintf(stderr, "[%s] unknown call failed to invalidate load fact\n", name);
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_raw_memset_call_barrier(void) {
  const char *name = "rle-raw-memset-call-barrier";
  nyr_func_t f;
  nyr_opt_begin(&f);
  add_local_anchor(&f);
  int tracked = emit_symbol_address(&f, "rle.memset.tracked");
  int other = emit_symbol_address(&f, "rle.memset.other");
  int fill = nyr_opt_const(&f, 0x5a);
  int length = nyr_opt_const(&f, 8);
  int first = emit_load(&f, tracked);
  nyr_ir_emit(&f, (nyr_inst_t){
                      .op = NYIR_CALL,
                      .dst = -1,
                      .a = other,
                      .b = fill,
                      .c = length,
                      .d = -1,
                      .e = -1,
                      .f = -1,
                      .imm = 3,
                      .symbol = "rt_memset_raw",
                  });
  size_t call_at = f.len - 1;
  int second = emit_load(&f, tracked);
  int sum = nyr_opt_binop(&f, NYIR_ADD_I64, first, second);
  nyr_opt_ret(&f, sum);
  if (!prepare(&f, name)) {
    nyr_ir_func_free(&f);
    return false;
  }
  bool ok = tracked >= 0 && other >= 0 && fill >= 0 && length >= 0 &&
            first >= 0 && second >= 0 &&
            nyr_call_effect_summary(&f.data[call_at]) ==
                (NYIR_EFFECT_CALL | NYIR_EFFECT_WRITE_MEMORY |
                 NYIR_EFFECT_MAY_TRAP) &&
            nyr_redundant_load_elim(&f) && nyr_opt_verify(&f, name) &&
            count_loads(&f) == 2;
  if (!ok)
    fprintf(stderr,
            "[%s] bounded-looking raw write reused a possibly aliased load\n",
            name);
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_unknown_alias_store_barrier(void) {
  const char *name = "rle-unknown-alias-store-barrier";
  nyr_func_t f;
  nyr_opt_begin(&f);
  add_local_anchor(&f);
  int address_a = emit_address(&f, &rle_cell_a);
  int address_b = emit_address(&f, &rle_cell_b);
  int first = emit_load(&f, address_a);
  int replacement = nyr_opt_const(&f, 41);
  emit_store(&f, address_b, replacement);
  int second = emit_load(&f, address_a);
  int sum = nyr_opt_binop(&f, NYIR_ADD_I64, first, second);
  nyr_opt_ret(&f, sum);
  if (!prepare(&f, name)) {
    nyr_ir_func_free(&f);
    return false;
  }
  bool ok = nyr_redundant_load_elim(&f) && nyr_opt_verify(&f, name) &&
            count_loads(&f) == 2;
  if (!ok)
    fprintf(stderr, "[%s] unknown alias store reused a stale load\n", name);
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_copy_struct_alias_barrier(const char *name,
                                          bool unknown_destination,
                                          bool destination_aliases_cached) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  add_local_anchor(&f);
  int tracked = emit_symbol_address(&f, "rle.copy.tracked");
  int other = emit_symbol_address(&f, "rle.copy.other");
  int same_symbol = emit_symbol_address(&f, "rle.copy.tracked");
  int unknown = nyr_opt_const(&f, (int64_t)(intptr_t)&rle_cell_b);
  int destination = unknown_destination          ? unknown
                    : destination_aliases_cached ? same_symbol
                                                 : other;
  int source = destination_aliases_cached ? other : tracked;
  int stored = nyr_opt_const(&f, 71);
  emit_store(&f, tracked, stored);
  emit_copy_struct(&f, destination, source);
  int loaded = emit_load(&f, tracked);
  nyr_opt_ret(&f, loaded);
  if (!prepare(&f, name)) {
    nyr_ir_func_free(&f);
    return false;
  }
  bool should_forward = !unknown_destination && !destination_aliases_cached;
  bool ok = nyr_redundant_load_elim(&f) && nyr_opt_verify(&f, name) &&
            count_loads(&f) == (should_forward ? 0 : 1);
  if (!ok) {
    fprintf(
        stderr,
        "[%s] wrong destination alias invalidation: unknown=%d aliases=%d\n",
        name, unknown_destination, destination_aliases_cached);
    nyr_dump(stderr, &f, name);
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_loaded_pointer_has_unknown_value_provenance(void) {
  const char *name = "rle-loaded-pointer-value-provenance-unknown";
  nyr_func_t f;
  nyr_opt_begin(&f);
  add_local_anchor(&f);
  int loaded_from = emit_symbol_address(&f, "rle.copy.other");
  int tracked = emit_symbol_address(&f, "rle.copy.tracked");
  int loaded_pointer = emit_load(&f, loaded_from);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_POINTER;
  int stored = nyr_opt_const(&f, 83);
  emit_store(&f, tracked, stored);
  /*
   * The load's alias class describes loaded_from, not the pointer value in
   * loaded_pointer. Treating those as the same fact would wrongly preserve
   * the cached tracked value across this potentially aliasing copy.
   */
  emit_copy_struct(&f, loaded_pointer, loaded_from);
  int reloaded = emit_load(&f, tracked);
  nyr_opt_ret(&f, reloaded);
  if (!prepare(&f, name)) {
    nyr_ir_func_free(&f);
    return false;
  }
  bool ok = nyr_redundant_load_elim(&f) && nyr_opt_verify(&f, name) &&
            count_loads(&f) == 2;
  if (!ok) {
    fprintf(
        stderr,
        "[%s] load-address provenance was reused as loaded-value provenance\n",
        name);
    nyr_dump(stderr, &f, name);
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_local_forward_uses_source_value_provenance(void) {
  const char *name = "rle-local-forward-source-value-provenance";
  nyr_func_t f;
  nyr_opt_begin(&f);
  int pointer = emit_symbol_address(&f, "rle.local.pointer");
  nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_STORE_LOCAL,
                               .dst = -1,
                               .a = pointer,
                               .b = -1,
                               .c = -1,
                               .d = -1,
                               .e = -1,
                               .f = -1,
                               .imm = 0});
  size_t load_at = f.len;
  int loaded =
      nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                   .dst = -1,
                                   .a = -1,
                                   .b = -1,
                                   .c = -1,
                                   .d = -1,
                                   .e = -1,
                                   .f = -1,
                                   .imm = 0,
                                   .scalar_class = NYIR_SCALAR_POINTER});
  nyr_opt_ret(&f, loaded);
  if (!prepare(&f, name)) {
    nyr_ir_func_free(&f);
    return false;
  }
  uint32_t source_alias = f.data[(size_t)pointer].alias_class;
  /*
   * Simulate stale slot-access metadata left on the old load.
   */
  f.data[load_at].alias_class = source_alias + 1;
  bool ok = source_alias != 0 && nyr_redundant_load_elim(&f) &&
            nyr_opt_verify(&f, name) && f.data[load_at].op == NYIR_COPY &&
            f.data[load_at].a == pointer &&
            f.data[load_at].alias_class == source_alias;
  if (!ok) {
    fprintf(stderr,
            "[%s] copy did not carry source provenance (source=%u op=%s "
            "alias=%u)\n",
            name, source_alias, nyr_op_name(f.data[load_at].op),
            f.data[load_at].alias_class);
    nyr_dump(stderr, &f, name);
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_single_predecessor_forwarding(bool with_store) {
  const char *name = with_store ? "rle-single-pred-store-barrier"
                                : "rle-single-pred-load-forward";
  nyr_func_t f;
  nyr_opt_begin(&f);
  int addr = emit_address(&f, &rle_cell_a);
  int first = emit_load(&f, addr);
  nyr_opt_br(&f, 42);
  nyr_opt_label(&f, 42);
  int stored = -1;
  if (with_store) {
    stored = nyr_opt_const(&f, 63);
    emit_store(&f, addr, stored);
  }
  size_t load_at = f.len;
  int second = emit_load(&f, addr);
  nyr_opt_ret(&f, second);
  if (!prepare(&f, name)) {
    nyr_ir_func_free(&f);
    return false;
  }
  bool ok = nyr_redundant_load_elim(&f) && nyr_opt_verify(&f, name) &&
            f.data[load_at].op == NYIR_COPY &&
            f.data[load_at].a == (with_store ? stored : first);
  if (!ok)
    nyr_dump(stderr, &f, name);
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_join_does_not_forward(void) {
  const char *name = "rle-join-does-not-forward";
  nyr_func_t f;
  nyr_opt_begin(&f);
  int addr = emit_address(&f, &rle_cell_a);
  int cond = nyr_opt_const(&f, 1);
  nyr_opt_br_if(&f, cond, 71);
  nyr_opt_label(&f, 70);
  emit_load(&f, addr);
  nyr_opt_br(&f, 72);
  nyr_opt_label(&f, 71);
  nyr_opt_br(&f, 72);
  nyr_opt_label(&f, 72);
  size_t load_at = f.len;
  int second = emit_load(&f, addr);
  nyr_opt_ret(&f, second);
  if (!prepare(&f, name)) {
    nyr_ir_func_free(&f);
    return false;
  }
  bool ok = nyr_redundant_load_elim(&f) && nyr_opt_verify(&f, name) &&
            f.data[load_at].op == NYIR_LOAD_I64;
  if (!ok)
    nyr_dump(stderr, &f, name);
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * A runtime index appears in two equivalent scaled address trees. A store
 * to the adjacent (or overlapping) slot must preserve (or kill) the fact.
 */
static bool run_affine_indexed(unsigned distance, bool segmented) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int base = emit_symbol_address(&f, "rle.indexed");
  int i = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int shift = nyr_opt_const(&f, 3);
  int one = nyr_opt_const(&f, 1);
  int eight = nyr_opt_const(&f, 8);
  int index = nyr_opt_binop(&f, NYIR_ADD_I64, i, one);
  int first = nyr_opt_binop(&f, NYIR_ADD_I64, base,
                            nyr_opt_binop(&f, NYIR_SHL_I64, index, shift));
  int row = nyr_opt_binop(&f, NYIR_ADD_I64, base, eight);
  int equivalent = nyr_opt_binop(&f, NYIR_ADD_I64, row,
                                 nyr_opt_binop(&f, NYIR_SHL_I64, i, shift));
  int off = nyr_opt_const(&f, distance);
  int adjacent = nyr_opt_binop(&f, NYIR_ADD_I64, equivalent, off);
  int initial = emit_load(&f, first);
  int stored = nyr_opt_const(&f, 97);
  emit_store(&f, adjacent, stored);
  if (segmented)
    f.data[f.len - 1].flags |= NYIR_INST_F_MEM_SEG_FS;
  size_t pc = f.len;
  int last = emit_load(&f, equivalent);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, initial, last));
  bool forward = distance >= 8 && !segmented;
  bool ok = prepare(&f, "rle-affine-index") && nyr_redundant_load_elim(&f) &&
            nyr_opt_verify(&f, "rle-affine-index") &&
            f.data[pc].op == (forward ? NYIR_COPY : NYIR_LOAD_I64);
  if (!ok)
    nyr_dump(stderr, &f, "rle-affine-index");
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * A value loaded before a diamond remains available at its join only
 * when every path preserves it. Keep the existing path-local rejection.
 */
static bool run_join_common_fact(int mode) {
  nyr_func_t f; nyr_opt_begin(&f); nyr_opt_label(&f,1);
  int addr=emit_address(&f,&rle_cell_a);
  int cond=nyr_opt_emit_imm(&f,NYIR_LOAD_LOCAL,0);
  int first=emit_load(&f,addr);
  nyr_opt_br_if(&f,cond,3); nyr_opt_br(&f,2);
  nyr_opt_label(&f,2);
  if (mode==1) emit_store(&f,addr,nyr_opt_const(&f,97));
  if (mode==2) emit_unknown_call(&f);
  if (mode==3) {
    emit_store(&f,addr,nyr_opt_const(&f,0x1234));
    f.data[f.len-1].flags|=NYIR_INST_F_MEM_BYTE;
  }
  nyr_opt_br(&f,4); nyr_opt_label(&f,3); nyr_opt_br(&f,4);
  nyr_opt_label(&f,4); size_t at=f.len;
  int result=emit_load(&f,addr); nyr_opt_ret(&f,result);
  bool ok=prepare(&f,"rle-common-join") && nyr_redundant_load_elim(&f) &&
    nyr_opt_verify(&f,"rle-common-join") &&
    f.data[at].op==(mode==1?NYIR_PHI:mode?NYIR_LOAD_I64:NYIR_COPY) && (mode || f.data[at].a==first);
  if (ok && mode == 1) {
    for (int64_t arg = 0; ok && arg < 2; ++arg) {
      int64_t locals[1] = {arg}, got = 0;
      rle_cell_a = 17;
      ok = nyr_opt_eval_locals(&f, "rle-memory-phi", locals, 1, &got) &&
           got == (arg ? 17 : 97);
    }
    rle_cell_a = 17;
  }
  if (!ok) nyr_dump(stderr,&f,"rle-common-join");
  nyr_ir_func_free(&f);return ok;
}

int main(void) {
  for (int mode=0;mode<4;++mode) if (!run_join_common_fact(mode)) return 1;
  return run_affine_indexed(8, false) && run_affine_indexed(4, false) &&
                 run_affine_indexed(8, true) && run_positive() && run_structural_store_load_forwarding() &&
                 run_vector_store_forwarding(false) &&
                 run_vector_store_forwarding(true) &&
                 run_unknown_call_barrier() && run_raw_memset_call_barrier() &&
                 run_unknown_alias_store_barrier() &&
                 run_copy_struct_alias_barrier("copy-struct-disjoint-dst",
                                               false, false) &&
                 run_copy_struct_alias_barrier("copy-struct-aliasing-dst",
                                               false, true) &&
                 run_copy_struct_alias_barrier("copy-struct-unknown-dst", true,
                                               false) &&
                 run_loaded_pointer_has_unknown_value_provenance() &&
                 run_local_forward_uses_source_value_provenance() &&
                 run_single_predecessor_forwarding(false) &&
                 run_single_predecessor_forwarding(true) &&
                 run_join_does_not_forward()
             ? 0
             : 1;
}
