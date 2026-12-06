/*
 * Regression for debug metadata through self-recursive tail-call lowering.
 */
#include "opt.h"
#include "code/backend/core/nyr.h"

static bool test_unlabeled_entry(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  f.param_count = 1;
  f.param_types = calloc(1, sizeof(*f.param_types));
  if (!f.param_types) {
    nyr_ir_func_free(&f);
    return false;
  }
  f.param_types[0] = NYIR_PARAM_I64;

  int arg = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                         .dst = -1,
                                         .a = -1,
                                         .b = -1,
                                         .c = -1,
                                         .d = -1,
                                         .e = -1,
                                         .f = -1,
                                         .imm = 0});
  if (arg < 0) {
    nyr_ir_func_free(&f);
    return false;
  }
  nyr_opt_label(&f, 7);
  int call = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_CALL,
                                           .dst = -1,
                                           .a = arg,
                                           .b = -1,
                                           .c = -1,
                                           .d = -1,
                                           .e = -1,
                                           .f = -1,
                                           .imm = 1,
                                           .symbol = "recur"});
  if (call < 0) {
    nyr_ir_func_free(&f);
    return false;
  }
  nyr_opt_ret(&f, call);

  bool ok = nyr_opt_verify(&f, "tco/entry-before") &&
            nyr_tail_call(&f, "recur") &&
            nyr_opt_verify(&f, "tco/entry-after") && f.len > 1;
  /*
   * The function entry is either labeled directly or split off as
   * `br L; L: <old entry>`; the recursive branch must target that label,
   * never the unrelated later block L7.
   */
  int64_t entry = -1;
  if (ok && f.data[0].op == NYIR_LABEL)
    entry = f.data[0].imm;
  else if (ok && f.data[0].op == NYIR_BR && f.data[1].op == NYIR_LABEL &&
           f.data[1].imm == f.data[0].imm)
    entry = f.data[1].imm;
  ok = ok && entry >= 0 && entry != 7;
  bool branches_to_entry = false;
  for (size_t i = 1; ok && i < f.len; ++i) {
    if (f.data[i].op == NYIR_BR && f.data[i].imm == entry)
      branches_to_entry = true;
  }
  ok = ok && branches_to_entry;
  if (!ok) {
    fprintf(stderr, "[tail-call] recursive branch skipped the function entry\n");
    nyr_dump(stderr, &f, "tco/entry-failure");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_parallel_args_and_nop(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  f.param_count = 2;
  f.param_types = calloc(2, sizeof(*f.param_types));
  if (!f.param_types)
    return false;
  f.param_types[0] = f.param_types[1] = NYIR_PARAM_I64;
  int args[2];
  for (int i = 0; i < 2; ++i)
    args[i] = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                                            .dst = -1, .a = -1, .b = -1,
                                            .imm = i});
  int call = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_CALL, .dst = -1,
                                          .a = args[1], .b = args[0],
                                          .c = -1, .d = -1, .e = -1,
                                          .f = -1, .imm = 2,
                                          .symbol = "swap"});
  nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_NOP, .dst = -1});
  nyr_opt_ret(&f, call);
  bool ok = nyr_opt_verify(&f, "tco/swap-before") &&
            nyr_tail_call(&f, "swap") &&
            nyr_opt_verify(&f, "tco/swap-after");
  size_t stores = 0;
  for (size_t i = 0; ok && i < f.len; ++i) {
    const nyr_inst_t *in = &f.data[i];
    if (in->op == NYIR_CALL || in->op == NYIR_RET)
      ok = false;
    if (in->op == NYIR_STORE_LOCAL) {
      ok = stores < 2 && in->imm == (int64_t)stores &&
           in->a == args[1 - stores];
      ++stores;
    }
  }
  ok = ok && stores == 2;
  if (!ok)
    nyr_dump(stderr, &f, "tco/swap-failure");
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_value_range_analysis_soundness(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  f.untagged_values = true;
  f.param_count = 1;
  f.param_types = calloc(1, sizeof(*f.param_types));
  if (!f.param_types) {
    nyr_ir_func_free(&f);
    return false;
  }
  f.param_types[0] = NYIR_PARAM_I64;

  int unk =
      nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_LOAD_LOCAL, .dst = -1, .imm = 0});
  int c0 = nyr_opt_const(&f, 0);
  int c1 = nyr_opt_const(&f, 1);
  int c2 = nyr_opt_const(&f, 2);
  int c10 = nyr_opt_const(&f, 10);
  int c20 = nyr_opt_const(&f, 20);
  int c30 = nyr_opt_const(&f, 30);
  int c40 = nyr_opt_const(&f, 40);

  int masked = nyr_opt_binop(&f, NYIR_AND_I64, unk, c1);
  int cond0 = nyr_opt_cmp(&f, unk, c0, NYIR_CMP_EQ);
  int cond2 = nyr_opt_cmp(&f, unk, c2, NYIR_CMP_EQ);
  int b02 = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_SELECT_I64,
                                          .dst = -1,
                                          .a = cond0,
                                          .b = c2,
                                          .c = c0});
  int or03 = nyr_opt_binop(&f, NYIR_OR_I64, b02, b02);
  int xor03 = nyr_opt_binop(&f, NYIR_XOR_I64, b02, b02);

  int arm_lo = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_SELECT_I64,
                                            .dst = -1,
                                            .a = cond0,
                                            .b = c10,
                                            .c = c20});
  int arm_hi = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_SELECT_I64,
                                            .dst = -1,
                                            .a = cond2,
                                            .b = c30,
                                            .c = c40});
  int sel_union = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_SELECT_I64,
                                               .dst = -1,
                                               .a = cond0,
                                               .b = arm_lo,
                                               .c = arm_hi});
  int sel_const_t = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_SELECT_I64,
                                                 .dst = -1,
                                                 .a = c1,
                                                 .b = arm_lo,
                                                 .c = arm_hi});
  int sel_const_f = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_SELECT_I64,
                                                 .dst = -1,
                                                 .a = c0,
                                                 .b = arm_lo,
                                                 .c = arm_hi});
  nyr_opt_ret(&f, sel_union);

  nyr_value_fact_t *facts = calloc((size_t)f.next_value, sizeof(*facts));
  bool ok =
      facts && nyr_analyze_values(&f, facts, (size_t)f.next_value, NULL, 0);
  ok = ok && facts[masked].range.has_min && facts[masked].range.has_max &&
       facts[masked].range.min == 0 && facts[masked].range.max == 1;
  ok = ok && facts[b02].range.has_min && facts[b02].range.has_max &&
       facts[b02].range.min == 0 && facts[b02].range.max == 2;
  ok = ok && facts[or03].range.has_min && facts[or03].range.has_max &&
       facts[or03].range.min == 0 && facts[or03].range.max == 3;
  ok = ok && facts[xor03].range.has_min && facts[xor03].range.has_max &&
       facts[xor03].range.min == 0 && facts[xor03].range.max == 3;
  ok = ok && facts[sel_union].range.has_min && facts[sel_union].range.has_max &&
       facts[sel_union].range.min == 10 && facts[sel_union].range.max == 40;
  ok = ok && facts[sel_const_t].range.has_min &&
       facts[sel_const_t].range.has_max && facts[sel_const_t].range.min == 10 &&
       facts[sel_const_t].range.max == 20;
  ok = ok && facts[sel_const_f].range.has_min &&
       facts[sel_const_f].range.has_max && facts[sel_const_f].range.min == 30 &&
       facts[sel_const_f].range.max == 40;
  ok = ok && facts[arm_hi].use_count == 3;

  /*
   * Contradicting range metadata must return false without freeing caller
   * facts.
   */
  f.data[or03].range =
      (nyr_range_t){.has_min = true, .has_max = true, .min = 10, .max = 20};
  char verr[256] = {0};
  ok = ok &&
       !nyr_analyze_values(&f, facts, (size_t)f.next_value, verr, sizeof(verr));
  free(facts);
  nyr_ir_func_free(&f);
  return ok;
}

static bool init_affine_test_caller(nyr_func_t *caller, bool untagged,
                                    unsigned call_flags, size_t *call_at_out) {
  nyr_opt_begin(caller);
  caller->untagged_values = untagged;
  caller->param_count = 1;
  caller->param_types = calloc(1, sizeof(*caller->param_types));
  if (!caller->param_types) {
    nyr_ir_func_free(caller);
    return false;
  }
  caller->param_types[0] = NYIR_PARAM_I64;
  int lvl = nyr_opt_const(caller, 3);
  int one = nyr_opt_const(caller, 1);
  int x = nyr_ir_emit(
      caller, (nyr_inst_t){.op = NYIR_LOAD_LOCAL, .dst = -1, .imm = 0});
  int n_masked = nyr_opt_binop(caller, NYIR_AND_I64, x, one);
  size_t call_at = caller->len;
  int res = nyr_ir_emit(caller, (nyr_inst_t){.op = NYIR_CALL,
                                             .dst = -1,
                                             .a = lvl,
                                             .b = n_masked,
                                             .c = -1,
                                             .d = -1,
                                             .e = -1,
                                             .f = -1,
                                             .imm = 2,
                                             .flags = call_flags,
                                             .symbol = "ack_extern"});
  nyr_opt_ret(caller, res);
  *call_at_out = call_at;
  return lvl >= 0 && one >= 0 && x >= 0 && n_masked >= 0 && res >= 0;
}

static bool test_affine_extern_nonpreemptible_folding(void) {
  nyr_func_t callee = {0};
  nyr_opt_begin(&callee);
  callee.untagged_values = true;
  callee.param_count = 2;
  callee.has_affine_recursive_base = true;
  callee.recursive_base_seed = 1;
  callee.recursive_base_increment = 1;

  nyr_func_t c_fold, c_preempt, c_tagged;
  size_t at_fold = 0, at_preempt = 0, at_tagged = 0;
  bool ok = init_affine_test_caller(&c_fold, true,
                                    NYIR_INST_F_EXTERN |
                                        NYIR_INST_F_SYMBOL_NONPREEMPTIBLE,
                                    &at_fold) &&
            init_affine_test_caller(&c_preempt, true, NYIR_INST_F_EXTERN,
                                    &at_preempt) &&
            init_affine_test_caller(&c_tagged, false,
                                    NYIR_INST_F_EXTERN |
                                        NYIR_INST_F_SYMBOL_NONPREEMPTIBLE,
                                    &at_tagged);

  ok = ok && nyr_fold_recursive_affine_call(&c_fold, at_fold, &callee) > 0 &&
       nyr_opt_verify(&c_fold, "tco/affine-extern-fold");
  ok = ok &&
       nyr_fold_recursive_affine_call(&c_preempt, at_preempt, &callee) == 0;
  ok = ok && nyr_fold_recursive_affine_call(&c_tagged, at_tagged, &callee) == 0;

  nyr_ir_func_free(&c_fold);
  nyr_ir_func_free(&c_preempt);
  nyr_ir_func_free(&c_tagged);
  nyr_ir_func_free(&callee);
  return ok;
}

int main(void) {
  static const char source[] = "tail-call-origin.ny";
  nyr_func_t f;
  nyr_opt_begin(&f);
  f.param_count = 1;
  f.param_types = calloc(1, sizeof(*f.param_types));
  if (!f.param_types)
    return 2;
  f.param_types[0] = NYIR_PARAM_I64;

  nyr_opt_label(&f, 7);
  int arg = nyr_opt_const(&f, 9);
  size_t call_at = f.len;
  nyr_ir_emit(&f,
            (nyr_inst_t){.op = NYIR_CALL,
                          .dst = -1,
                          .a = arg,
                          .b = -1,
                          .c = -1,
                          .d = -1,
                          .e = -1,
                          .f = -1,
                          .imm = 1,
                          .symbol = "recur",
                          .debug = {.file = source, .line = 12, .column = 5}});
  nyr_opt_ret(&f, f.data[call_at].dst);

  bool ok = nyr_opt_verify(&f, "tco/debug-before") &&
            nyr_tail_call(&f, "recur") &&
            nyr_opt_verify(&f, "tco/debug-after");
  size_t generated = call_at;
  if (ok) {
    ok = f.data[generated].op == NYIR_STORE_LOCAL &&
         f.data[generated + 1].op == NYIR_BR &&
         f.data[generated].debug.file == source &&
         f.data[generated].debug.line == 12 &&
         f.data[generated].debug.column == 5 &&
         f.data[generated + 1].debug.file == source &&
         f.data[generated + 1].debug.line == 12 &&
         f.data[generated + 1].debug.column == 5;
  }
  if (!ok) {
    fprintf(stderr, "[tail-call] generated instructions lost debug location\n");
    nyr_dump(stderr, &f, "tco/debug-failure");
  }
  nyr_ir_func_free(&f);
  return ok && test_unlabeled_entry() && test_parallel_args_and_nop() &&
                 test_value_range_analysis_soundness() &&
                 test_affine_extern_nonpreemptible_folding()
             ? 0
             : 1;
}
