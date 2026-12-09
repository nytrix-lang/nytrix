/*
 * Regression driver for path-sensitive direct-local dead-store elimination.
 */
#include "opt.h"

static void ny_store_local(nyr_func_t *f, int value, int slot) {
  nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_STORE_LOCAL,
                              .dst = -1,
                              .a = value,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = slot});
}

static int ny_load_local(nyr_func_t *f, int slot) {
  return nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, slot);
}

static size_t ny_nops(const nyr_func_t *f) {
  size_t count = 0;
  for (size_t i = 0; i < f->len; ++i)
    count += f->data[i].op == NYIR_NOP;
  return count;
}

static void ny_build_overwritten_fork(nyr_func_t *f) {
  nyr_opt_begin(f);
  int dead = nyr_opt_const(f, 42);
  int live = nyr_opt_const(f, 7);
  int branch = nyr_opt_const(f, 1);
  ny_store_local(f, dead, 0);
  nyr_opt_br_if(f, branch, 20);
  nyr_opt_label(f, 10);
  ny_store_local(f, live, 0);
  nyr_opt_br(f, 30);
  nyr_opt_label(f, 20);
  ny_store_local(f, live, 0);
  nyr_opt_br(f, 30);
  nyr_opt_label(f, 30);
  nyr_opt_ret(f, ny_load_local(f, 0));
}

static void ny_build_observed_fork(nyr_func_t *f) {
  nyr_opt_begin(f);
  int live = nyr_opt_const(f, 42);
  int replacement = nyr_opt_const(f, 7);
  int branch = nyr_opt_const(f, 1);
  ny_store_local(f, live, 0);
  nyr_opt_br_if(f, branch, 20);
  nyr_opt_label(f, 10);
  ny_store_local(f, replacement, 0);
  nyr_opt_br(f, 30);
  nyr_opt_label(f, 20);
  nyr_opt_ret(f, ny_load_local(f, 0));
  nyr_opt_label(f, 30);
  nyr_opt_ret(f, ny_load_local(f, 0));
}

static int ny_check_overwritten_fork(void) {
  nyr_func_t f;
  ny_build_overwritten_fork(&f);
  if (!nyr_opt_verify(&f, "dse/overwritten-before"))
    return 1;
  long long before = nyr_opt_eval(&f, "dse/overwritten-before");
  size_t nops = ny_nops(&f);
  if (!nyr_dead_store_elim(&f) ||
      !nyr_opt_verify(&f, "dse/overwritten-after")) {
    nyr_ir_func_free(&f);
    return 1;
  }
  long long after = nyr_opt_eval(&f, "dse/overwritten-after");
  if (ny_nops(&f) != nops + 1) {
    fprintf(stderr, "[dse] expected the fork predecessor store to disappear\n");
    nyr_ir_func_free(&f);
    return 1;
  }
  nyr_ir_func_free(&f);
  nyr_opt_check("dse/overwritten", before, after, 7);
  return 0;
}

static int ny_check_observed_fork(void) {
  nyr_func_t f;
  ny_build_observed_fork(&f);
  if (!nyr_opt_verify(&f, "dse/observed-before"))
    return 1;
  long long before = nyr_opt_eval(&f, "dse/observed-before");
  size_t nops = ny_nops(&f);
  if (!nyr_dead_store_elim(&f) || !nyr_opt_verify(&f, "dse/observed-after")) {
    nyr_ir_func_free(&f);
    return 1;
  }
  long long after = nyr_opt_eval(&f, "dse/observed-after");
  if (ny_nops(&f) != nops) {
    fprintf(stderr, "[dse] eliminated a store with an observing successor\n");
    nyr_ir_func_free(&f);
    return 1;
  }
  nyr_ir_func_free(&f);
  nyr_opt_check("dse/observed", before, after, 42);
  return 0;
}

static int ny_check_expanded_call_argument_escape(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int zero = nyr_opt_const(&f, 0);
  int value = nyr_opt_const(&f, 73);
  ny_store_local(&f, zero,
                 0); /* Keep DSE's function-wide allocation pass on. */
  int count = nyr_opt_const(&f, 1);
  int width = nyr_opt_const(&f, 8);
  int allocation = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_CALL,
                                                .dst = -1,
                                                .a = count,
                                                .b = width,
                                                .c = -1,
                                                .d = -1,
                                                .e = -1,
                                                .f = -1,
                                                .imm = 2,
                                                .symbol = "rt_tbuf_new_raw"});
  size_t store_at = f.len;
  nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_STORE_I64,
                               .dst = -1,
                               .a = allocation,
                               .b = -1,
                               .c = value,
                               .d = -1,
                               .e = -1,
                               .f = -1,
                               .effects = NYIR_EFFECT_WRITE_MEMORY |
                                          NYIR_EFFECT_MAY_TRAP});
  int args[7] = {zero, zero, zero, zero, zero, zero, allocation};
  int *extra = malloc(sizeof(*extra));
  if (!extra) {
    nyr_ir_func_free(&f);
    return 1;
  }
  extra[0] = args[6];
  nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_CALL,
                               .dst = -1,
                               .a = args[0],
                               .b = args[1],
                               .c = args[2],
                               .d = args[3],
                               .e = args[4],
                               .f = args[5],
                               .imm = 7,
                               .symbol = "unknown_observer",
                               .extra_args = extra,
                               .extra_args_len = 1,
                               .effects = NYIR_EFFECT_CALL |
                                          NYIR_EFFECT_UNKNOWN_SIDE_EFFECT});
  nyr_opt_ret(&f, zero);
  if (!nyr_opt_verify(&f, "dse/expanded-escape-before")) {
    nyr_ir_func_free(&f);
    return 1;
  }
  if (!nyr_dead_store_elim(&f) ||
      !nyr_opt_verify(&f, "dse/expanded-escape-after") ||
      f.data[store_at].op != NYIR_STORE_I64) {
    fprintf(
        stderr,
        "[dse] removed a store to an allocation passed in expanded arg 7\n");
    nyr_dump(stderr, &f, "dse/expanded-escape");
    nyr_ir_func_free(&f);
    return 1;
  }
  nyr_ir_func_free(&f);
  return 0;
}

static int ny_check_global_pointer_escape(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int zero = nyr_opt_const(&f, 0);
  ny_store_local(&f, zero, 0); /* Enable allocation-store analysis. */
  int count = nyr_opt_const(&f, 1);
  int width = nyr_opt_const(&f, 8);
  int allocation = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_CALL,
                                                .dst = -1,
                                                .a = count,
                                                .b = width,
                                                .c = -1,
                                                .d = -1,
                                                .e = -1,
                                                .f = -1,
                                                .imm = 2,
                                                .symbol = "rt_tbuf_new_raw"});
  int value = nyr_opt_const(&f, 73);
  size_t payload_store_at = f.len;
  nyr_opt_emit_abc(&f, NYIR_STORE_I64, allocation, -1, value);
  int global =
      nyr_opt_emit_symbol(&f, NYIR_ADDR_SYMBOL, "published_allocation");
  nyr_opt_emit_abc(&f, NYIR_STORE_I64, global, -1, allocation);
  nyr_opt_ret(&f, zero);

  if (!nyr_opt_verify(&f, "dse/global-pointer-escape-before")) {
    nyr_ir_func_free(&f);
    return 1;
  }
  if (!nyr_dead_store_elim(&f) ||
      !nyr_opt_verify(&f, "dse/global-pointer-escape-after") ||
      f.data[payload_store_at].op != NYIR_STORE_I64) {
    fprintf(stderr, "[dse] removed initialization for an allocation published "
                    "through a global\n");
    nyr_dump(stderr, &f, "dse/global-pointer-escape");
    nyr_ir_func_free(&f);
    return 1;
  }
  nyr_ir_func_free(&f);
  return 0;
}

static size_t ny_count_op(const nyr_func_t *f, nyr_op_t op) {
  size_t count = 0;
  for (size_t i = 0; i < f->len; ++i)
    count += f->data[i].op == op;
  return count;
}

static int ny_make_allocation(nyr_func_t *f) {
  int count = nyr_opt_const(f, 1);
  int width = nyr_opt_const(f, 8);
  return nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_CALL,
                                     .dst = -1,
                                     .a = count,
                                     .b = width,
                                     .c = -1,
                                     .d = -1,
                                     .e = -1,
                                     .f = -1,
                                     .imm = 2,
                                     .symbol = "rt_tbuf_new_raw"});
}

/*
 * Packed i64 stores take part in the same proof: an overwriting store to a
 * buffer survives because an intervening read targets a different allocation.
 */
static int ny_check_vector_store_non_aliasing(nyr_op_t store, nyr_op_t load) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int zero = nyr_opt_const(&f, 0);
  ny_store_local(&f, zero, 0); /* Keep the allocation-store analysis on. */
  int target = ny_make_allocation(&f);
  int other = ny_make_allocation(&f);
  int value = nyr_opt_const(&f, 5);
  nyr_opt_emit_abc(&f, store, target, value, -1);
  int observed = nyr_opt_emit_abc(&f, load, other, -1, -1);
  nyr_opt_emit_abc(&f, store, target, observed, -1);
  nyr_opt_ret(&f, zero);
  size_t before = ny_count_op(&f, store);
  if (!nyr_opt_verify(&f, "dse/vector-disjoint-before") || before != 2) {
    nyr_ir_func_free(&f);
    return 1;
  }
  if (!nyr_mem_dse(&f) || !nyr_opt_verify(&f, "dse/vector-disjoint-after")) {
    nyr_ir_func_free(&f);
    return 1;
  }
  size_t after = ny_count_op(&f, store);
  nyr_ir_func_free(&f);
  if (after != 1) {
    fprintf(stderr, "[dse] expected one of two packed disjoint stores to go\n");
    return 1;
  }
  return 0;
}

/*
 * The same shape with the read targeting the stored object must keep the
 * overwritten store: the two addresses overlap.
 */
static int ny_check_vector_store_aliasing(nyr_op_t store, nyr_op_t load) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int zero = nyr_opt_const(&f, 0);
  ny_store_local(&f, zero, 0);
  int target = ny_make_allocation(&f);
  int value = nyr_opt_const(&f, 5);
  nyr_opt_emit_abc(&f, store, target, value, -1);
  int observed = nyr_opt_emit_abc(&f, load, target, -1, -1);
  nyr_opt_emit_abc(&f, store, target, observed, -1);
  nyr_opt_ret(&f, zero);
  size_t before = ny_count_op(&f, store);
  if (!nyr_opt_verify(&f, "dse/vector-alias-before") || before != 2) {
    nyr_ir_func_free(&f);
    return 1;
  }
  if (!nyr_mem_dse(&f) || !nyr_opt_verify(&f, "dse/vector-alias-after")) {
    nyr_ir_func_free(&f);
    return 1;
  }
  size_t after = ny_count_op(&f, store);
  nyr_ir_func_free(&f);
  if (after != 2) {
    fprintf(stderr, "[dse] removed a packed store whose value is read back\n");
    return 1;
  }
  return 0;
}

/*
 * Overwritten stores reached through a loop-carried pointer PHI: the PHI's
 * allocation root comes from its entry edge, the back edge is an in-object
 * `phi + stride`, and an intervening read of a second allocation is
 * disjoint, so the first store is dead.
 */
static int ny_check_phi_rooted_stores(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int zero = nyr_opt_const(&f, 0);
  int value = nyr_opt_const(&f, 5);
  int one = nyr_opt_const(&f, 1);
  ny_store_local(&f, zero, 0); /* Keep the allocation-store analysis on. */
  int target = ny_make_allocation(&f);
  int other = ny_make_allocation(&f);
  nyr_opt_label(&f, 10);
  nyr_opt_br(&f, 20);
  nyr_opt_label(&f, 20);
  int pointer = f.next_value;
  nyr_opt_phi(&f, 10, target, 0, target); /* Back edge patched below. */
  nyr_opt_emit_abc(&f, NYIR_VEC8_STORE_I64, pointer, value, -1);
  int observed = nyr_opt_emit_abc(&f, NYIR_VEC8_LOAD_I64, other, -1, -1);
  nyr_opt_emit_abc(&f, NYIR_VEC8_STORE_I64, pointer, observed, -1);
  int advanced = nyr_opt_binop(&f, NYIR_ADD_I64, pointer, one);
  int keep_going = nyr_opt_const(&f, 1);
  nyr_opt_br_if(&f, keep_going, 20);
  nyr_opt_label(&f, 30);
  nyr_opt_ret(&f, zero);
  size_t patched = 0;
  for (size_t i = 0; i < f.len; ++i) {
    if (f.data[i].op != NYIR_PHI)
      continue;
    f.data[i].phi_incoming[1] =
        (nyr_phi_incoming_t){.predecessor_label = 20, .value = advanced};
    ++patched;
  }
  size_t before = ny_count_op(&f, NYIR_VEC8_STORE_I64);
  if (patched != 1 || before != 2 ||
      !nyr_opt_verify(&f, "dse/phi-rooted-before")) {
    nyr_ir_func_free(&f);
    return 1;
  }
  if (!nyr_mem_dse(&f) || !nyr_opt_verify(&f, "dse/phi-rooted-after")) {
    nyr_ir_func_free(&f);
    return 1;
  }
  size_t after = ny_count_op(&f, NYIR_VEC8_STORE_I64);
  nyr_ir_func_free(&f);
  if (after != 1) {
    fprintf(stderr,
            "[dse] lost the allocation root of a loop-carried pointer PHI\n");
    return 1;
  }
  return 0;
}

int main(void) {
  return ny_check_overwritten_fork() || ny_check_observed_fork() ||
         ny_check_phi_rooted_stores() ||
         ny_check_expanded_call_argument_escape() ||
         ny_check_global_pointer_escape() ||
         ny_check_vector_store_non_aliasing(NYIR_VEC8_STORE_I64,
                                            NYIR_VEC8_LOAD_I64) ||
         ny_check_vector_store_aliasing(NYIR_VEC8_STORE_I64,
                                        NYIR_VEC8_LOAD_I64) ||
         ny_check_vector_store_non_aliasing(NYIR_VEC4_STORE_I64,
                                            NYIR_VEC4_LOAD_I64) ||
         ny_check_vector_store_aliasing(NYIR_VEC4_STORE_I64,
                                        NYIR_VEC4_LOAD_I64);
}
