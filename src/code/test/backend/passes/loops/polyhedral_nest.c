/*
 * Driver for nyr_affine_nest: adjacent counted-loop fusion.
 *
 * Uses the shared two-loop fixture (util.h).  Golden 209: both
 * accumulators start at 100, loop1 adds its index three times
 * (100+0+1+2 = 103), loop2 adds twice its index (100+0+2+4 = 106), and
 * the exit sums the two header phis.
 */
#include "code/backend/passes/verify/loop.h"
#include "opt.h"

static int64_t multi_exit_cells[16];

/*
 * A natural loop with a header PHI and two distinct conditional exits. The
 * header only branches to the guard, so single-exit SCEV cannot analyze it.
 * Copies around the IV, index, shift result and address exercise the bounded
 * affine extraction used by the count-zero fallback.
 */
static void build_multi_exit_address(nyr_func_t *f, bool second_exit,
                                     bool early_return, bool unsafe_shift,
                                     bool non_unit_step, bool descending,
                                     bool weak_guard, bool deep_copy,
                                     bool body_local_constants) {
  nyr_opt_begin(f);
  int base = nyr_opt_const(f, (int64_t)(intptr_t)multi_exit_cells);
  int row = body_local_constants ? -1 : nyr_opt_const(f, 2);
  int shift = body_local_constants ? -1 : nyr_opt_const(f, 3);
  int zero = nyr_opt_const(f, 0);
  int initial = descending ? nyr_opt_const(f, 3) : zero;
  int one = nyr_opt_const(f, non_unit_step ? 2 : 1);
  int limit = descending ? zero : nyr_opt_const(f, 4);
  int stop = nyr_opt_const(f, 2);
  nyr_opt_label(f, 9);
  nyr_opt_br(f, 10);
  nyr_opt_label(f, 10);
  size_t phi_at = f->len;
  int iv = f->next_value;
  nyr_opt_phi(f, 9, initial, 15, initial);
  nyr_opt_br(f, 11);
  nyr_opt_label(f, 11);
  int within = nyr_opt_cmp(f, iv, limit, weak_guard ? NYIR_CMP_NE
                                           : descending ? NYIR_CMP_GE
                                                        : NYIR_CMP_LT);
  nyr_opt_br_if(f, within, 12);
  nyr_opt_label(f, 20);
  nyr_opt_br(f, 30);
  nyr_opt_label(f, 12);
  if (second_exit) {
    int done = nyr_opt_cmp(f, iv, stop, NYIR_CMP_EQ);
    nyr_opt_br_if(f, done, 21);
  }
  nyr_opt_label(f, 13);
  if (body_local_constants) {
    row = nyr_opt_const(f, 2);
    shift = nyr_opt_const(f, 3);
  }
  int iv_copy = nyr_opt_emit_abc(f, NYIR_COPY, iv, -1, -1);
  int index = nyr_opt_binop(f, NYIR_ADD_I64, row, iv_copy);
  int index_copy = nyr_opt_emit_abc(f, NYIR_COPY, index, -1, -1);
  if (deep_copy)
    for (int c = 0; c < 40; ++c)
      index_copy = nyr_opt_emit_abc(f, NYIR_COPY, index_copy, -1, -1);
  int bytes = nyr_opt_binop(f, NYIR_SHL_I64, index_copy, shift);
  if (unsafe_shift)
    f->data[f->len - 1].flags |= NYIR_INST_F_NARROW32;
  int byte_copy = nyr_opt_emit_abc(f, NYIR_COPY, bytes, -1, -1);
  int address = nyr_opt_binop(f, NYIR_ADD_I64, base, byte_copy);
  int address_copy = nyr_opt_emit_abc(f, NYIR_COPY, address, -1, -1);
  nyr_opt_emit_abc(f, NYIR_STORE_I64, address_copy, -1, iv);
  nyr_opt_br(f, 15);
  nyr_opt_label(f, 15);
  int next = nyr_opt_binop(f, descending ? NYIR_SUB_I64 : NYIR_ADD_I64,
                            iv, one);
  nyr_opt_br(f, 10);
  nyr_opt_label(f, 21);
  if (early_return)
    nyr_opt_ret(f, zero);
  else
    nyr_opt_br(f, 30);
  nyr_opt_label(f, 30);
  int result_address = nyr_opt_binop(
      f, NYIR_ADD_I64, base, nyr_opt_const(f, descending ? 40 : 24));
  int result = nyr_opt_emit_abc(f, NYIR_LOAD_I64, result_address, -1, -1);
  nyr_opt_ret(f, result);
  f->data[phi_at].phi_incoming[1].value = next;
}

static bool affine_multi_exit_regression(bool second_exit, bool early_return,
                                         bool unsafe_shift, bool non_unit_step,
                                         bool descending, bool weak_guard,
                                         bool deep_copy, bool body_local_constants,
                                         const char *optout,
                                         bool expect_split) {
  nyr_func_t f;
  nyr_opt_unsetenv("NYTRIX_NO_AFFINE_MULTI_EXIT_ONLY");
  nyr_opt_unsetenv("NYTRIX_NO_AFFINE_MULTI_EXIT_SPLIT");
  if (optout)
    nyr_opt_setenv(optout, "1");
  build_multi_exit_address(&f, second_exit, early_return, unsafe_shift,
                           non_unit_step, descending, weak_guard, deep_copy,
                           body_local_constants);
  const char *case_name = optout ? optout
                          : !second_exit ? "one-exit"
                          : early_return ? "early-return"
                          : unsafe_shift ? "narrow32-shift"
                          : non_unit_step ? "unproven-step"
                          : weak_guard ? "unproven-exit-test"
                          : deep_copy ? "deep-copy"
                          : body_local_constants ? "body-local-constants"
                          : descending ? "descending-multi-exit"
                                          : "multi-exit-only";
  bool ok = nyr_opt_verify(&f, case_name);
  nyr_scev_info_t info = {0};
  if (ok)
    ok = nyr_scev_analyze(&f, &info) && info.count == 0;
  nyr_scev_free(&info);
  long long before = 0;
  if (ok && !unsafe_shift && !non_unit_step)
    before = nyr_opt_eval(&f, case_name);
  if (ok)
    ok = nyr_affine_nest(&f) && nyr_opt_verify(&f, case_name);
  size_t marked = 0;
  for (size_t i = 0; i < f.len; ++i)
    marked += (f.data[i].flags & NYIR_INST_F_AFFINE_ADDR_BASE) != 0;
  ok = ok && (marked > 0) == expect_split;
  if (ok && !unsafe_shift && !non_unit_step)
    ok = nyr_opt_eval(&f, case_name) == before &&
         (early_return || before == (descending ? 3 : 1));
  if (ok && expect_split)
    ok = nyr_licm(&f) && nyr_opt_verify(&f, "multi-exit/after-licm") &&
         nyr_opt_eval(&f, "multi-exit/after-licm") == before;
  if (!ok) {
    fprintf(stderr, "[multi-exit-affine] regression failed: %s "
                    "(marked=%zu expected=%d)\n",
            case_name, marked, expect_split);
    nyr_dump(stderr, &f, case_name);
  }
  nyr_ir_func_free(&f);
  nyr_opt_unsetenv("NYTRIX_NO_AFFINE_MULTI_EXIT_ONLY");
  nyr_opt_unsetenv("NYTRIX_NO_AFFINE_MULTI_EXIT_SPLIT");
  return ok;
}

static int root_copy(const nyr_func_t *f, const int *defs, int value) {
  for (int depth = 0; f && defs && value >= 0 && value < f->next_value &&
                      defs[value] >= 0 && depth < 16;
       ++depth) {
    const nyr_inst_t *in = &f->data[(size_t)defs[value]];
    if (in->op != NYIR_COPY)
      break;
    value = in->a;
  }
  return value;
}

static int *build_defs(const nyr_func_t *f) {
  if (!f || f->next_value < 0)
    return NULL;
  size_t count = f->next_value > 0 ? (size_t)f->next_value : 1;
  int *defs = malloc(count * sizeof(*defs));
  if (!defs)
    return NULL;
  for (size_t i = 0; i < count; ++i)
    defs[i] = -1;
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].dst >= 0 && f->data[i].dst < f->next_value)
      defs[f->data[i].dst] = (int)i;
  return defs;
}

static bool affine_address_regression(int iv_scale, int form) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int base = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_ALLOCA,
                                          .dst = -1,
                                          .a = -1,
                                          .b = -1,
                                          .c = -1,
                                          .d = -1,
                                          .e = -1,
                                          .f = -1,
                                          .imm = 128,
                                          .scalar_class = NYIR_SCALAR_POINTER});
  int zero = nyr_opt_const(&f, 0);
  int one = nyr_opt_const(&f, 1);
  int row = nyr_opt_const(&f, form == 1 ? -2 : form == 2 ? 3 : 2);
  int column = nyr_opt_const(&f, 5);
  int neg_bytes = nyr_opt_const(&f, -16);
  int scale = nyr_opt_const(&f, 3);
  int limit = nyr_opt_const(&f, 4);
  nyr_opt_label(&f, 9);
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 10);
  size_t phi_at = f.len;
  int iv = f.next_value;
  nyr_opt_phi(&f, 9, zero, 11, zero);
  int cond = nyr_opt_cmp(&f, iv, limit, NYIR_CMP_LT);
  nyr_opt_br_if(&f, cond, 11);
  nyr_opt_br(&f, 13);
  nyr_opt_label(&f, 11);
  int index_iv = iv;
  if (iv_scale != 1) {
    int factor = nyr_opt_const(&f, iv_scale);
    index_iv = nyr_opt_binop(&f, NYIR_MUL_I64, iv, factor);
  }
  int index = index_iv;
  if (form == 1 || form == 2) {
    index = nyr_opt_binop(&f, NYIR_SUB_I64, index, row);
    if (form == 2)
      index = nyr_opt_binop(&f, NYIR_ADD_I64, index, column);
  } else if (form != 3) {
    index = nyr_opt_binop(&f, NYIR_ADD_I64, row, index);
  }
  int byte_offset = nyr_opt_binop(&f, NYIR_SHL_I64, index, scale);
  if (form == 3)
    byte_offset = nyr_opt_binop(&f, NYIR_SUB_I64, byte_offset, neg_bytes);
  int address = nyr_opt_binop(&f, NYIR_ADD_I64, base, byte_offset);
  nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_STORE_I64,
                               .dst = -1,
                               .a = address,
                               .b = -1,
                               .c = iv,
                               .d = -1,
                               .e = -1,
                               .f = -1,
                               .effects = NYIR_EFFECT_WRITE_MEMORY |
                                          NYIR_EFFECT_MAY_TRAP,
                               .scalar_class = NYIR_SCALAR_I64_RAW});
  int next = nyr_opt_binop(&f, NYIR_ADD_I64, iv, one);
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 13);
  int result_offset = nyr_opt_const(&f, 8 * (2 + 2 * iv_scale));
  int result_address = nyr_opt_binop(&f, NYIR_ADD_I64, base, result_offset);
  int result =
      nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_LOAD_I64,
                                   .dst = -1,
                                   .a = result_address,
                                   .b = -1,
                                   .c = -1,
                                   .d = -1,
                                   .e = -1,
                                   .f = -1,
                                   .effects = NYIR_EFFECT_READ_MEMORY |
                                              NYIR_EFFECT_MAY_TRAP,
                                   .scalar_class = NYIR_SCALAR_I64_RAW});
  nyr_opt_ret(&f, result);
  f.data[phi_at].phi_incoming[1].value = next;
  bool ok = nyr_opt_verify(&f, "affine-address/before");
  long long before = ok ? nyr_opt_eval(&f, "affine-address/before") : 0;
  ok = ok && before == 2 && nyr_affine_nest(&f) &&
       nyr_opt_verify(&f, "affine-address/split") && nyr_licm(&f) &&
       nyr_opt_verify(&f, "affine-address/after") &&
       nyr_opt_eval(&f, "affine-address/after") == before;

  int *defs = ok ? build_defs(&f) : NULL;
  nyr_cfg_t cfg = {0};
  nyr_scev_info_t info = {0};
  bool shape_ok = defs && nyr_cfg_build(&f, &cfg) &&
                  nyr_scev_analyze(&f, &info) && info.count == 1;
  bool *members = shape_ok ? calloc(cfg.block_count, sizeof(*members)) : NULL;
  shape_ok = shape_ok && members &&
             nyr_cfg_natural_loop_blocks(&cfg, info.loops[0].latch_block,
                                         info.loops[0].header_block, members,
                                         cfg.block_count);
  size_t store_at = SIZE_MAX;
  for (size_t i = 0; shape_ok && i < f.len; ++i)
    if (f.data[i].op == NYIR_STORE_I64) {
      store_at = i;
      break;
    }
  shape_ok = shape_ok && store_at != SIZE_MAX;
  if (shape_ok && iv_scale == 1) {
    int new_address = f.data[store_at].a;
    int address_def =
        new_address >= 0 && new_address < f.next_value ? defs[new_address] : -1;
    const nyr_inst_t *split = address_def >= 0 ? &f.data[address_def] : NULL;
    int iv_bytes = split ? root_copy(&f, defs, split->b) : -1;
    int iv_scale_def =
        iv_bytes >= 0 && iv_bytes < f.next_value ? defs[iv_bytes] : -1;
    const nyr_inst_t *iv_scale =
        iv_scale_def >= 0 ? &f.data[iv_scale_def] : NULL;
    int iv_root = iv_scale ? root_copy(&f, defs, iv_scale->a) : -1;
    int row_base = split ? root_copy(&f, defs, split->a) : -1;
    int row_base_def =
        row_base >= 0 && row_base < f.next_value ? defs[row_base] : -1;
    shape_ok = split && split->op == NYIR_ADD_I64 && iv_scale &&
               iv_scale->op == NYIR_SHL_I64 && iv_root == info.loops[0].iv &&
               row_base_def >= 0 &&
               !members[cfg.inst_block[(size_t)row_base_def]];
  } else if (shape_ok) {
    bool unexpected_split = false;
    for (size_t i = 0; i < f.len; ++i) {
      const nyr_inst_t *in = &f.data[i];
      if (in->op != NYIR_SHL_I64 || in->a < 0 || in->a >= f.next_value)
        continue;
      unexpected_split |= root_copy(&f, defs, in->a) == info.loops[0].iv;
    }
    shape_ok = !unexpected_split;
  }
  free(members);
  free(defs);
  nyr_scev_free(&info);
  nyr_cfg_free(&cfg);
  nyr_ir_func_free(&f);
  if (!shape_ok)
    fputs("[affine-address] invariant row base was not hoisted away from "
          "the column loop\n",
          stderr);
  else if (iv_scale == 1)
    puts("[affine-address] row base hoisted; scaled IV remains in the "
         "memory address");
  else
    puts("[affine-address] non-unit IV coefficient stays unchanged");
  return shape_ok;
}

int main(void) {
  if (!affine_multi_exit_regression(true, false, false, false, false, false,
                                     false, false, NULL, true) ||
      !affine_multi_exit_regression(true, false, false, false, true, false,
                                     false, false, NULL, true) ||
      !affine_multi_exit_regression(true, false, false, false, true, false,
                                     false, true, NULL, true) ||
      !affine_multi_exit_regression(true, true, false, false, false, false,
                                     false, false, NULL, true) ||
      !affine_multi_exit_regression(false, false, false, false, false, false,
                                     false, false, NULL, false) ||
      !affine_multi_exit_regression(true, false, true, false, false, false,
                                     false, false, NULL, false) ||
      !affine_multi_exit_regression(true, false, false, true, false, false,
                                     false, false, NULL, false) ||
      !affine_multi_exit_regression(true, false, false, false, false, true,
                                     false, false, NULL, false) ||
      !affine_multi_exit_regression(true, false, false, false, false, false,
                                     true, false, NULL, false) ||
      !affine_multi_exit_regression(true, false, false, false, false, false,
                                     false, false,
                                     "NYTRIX_NO_AFFINE_MULTI_EXIT_ONLY", false) ||
      !affine_multi_exit_regression(true, false, false, false, false, false,
                                     false, false,
                                     "NYTRIX_NO_AFFINE_MULTI_EXIT_SPLIT", false))
    return 1;
  if (!affine_address_regression(1, 0) || !affine_address_regression(2, 0) ||
      !affine_address_regression(1, 1) || !affine_address_regression(1, 2) ||
      !affine_address_regression(1, 3))
    return 1;
  /*
   * Positive: equal trip counts fuse and keep the program intact.
   */
  nyr_func_t f;
  nyr_opt_build_two_loops(&f, 3, 3);
  if (!nyr_opt_verify(&f, "fuse/verify-before"))
    return 1;
  long long before = nyr_opt_eval(&f, "fuse/before");
  if (nyr_opt_want_dump())
    nyr_dump(stdout, &f, "before-fuse");
  if (!nyr_affine_nest(&f)) {
    fprintf(stderr, "[fuse] pass reported failure\n");
    return 1;
  }
  if (!nyr_opt_verify(&f, "fuse/verify-after"))
    return 1;
  long long after = nyr_opt_eval(&f, "fuse/after");
  if (nyr_opt_want_dump())
    nyr_dump(stdout, &f, "after-fuse");
  nyr_ir_func_free(&f);
  nyr_opt_check("fuse", before, after, 209);

  /*
   * Negative: mismatched trip counts must not fuse (and must not
   * corrupt anything on the way out).
   */
  nyr_func_t g;
  nyr_opt_build_two_loops(&g, 3, 5);
  if (!nyr_opt_verify(&g, "nofuse/verify-before"))
    return 1;
  before = nyr_opt_eval(&g, "nofuse/before");
  if (!nyr_affine_nest(&g)) {
    fprintf(stderr, "[nofuse] pass reported failure\n");
    return 1;
  }
  if (!nyr_opt_verify(&g, "nofuse/verify-after"))
    return 1;
  after = nyr_opt_eval(&g, "nofuse/after");
  nyr_ir_func_free(&g);
  /*
   * m=5: s1 stays 103, s2 becomes 100+0+2+4+6+8 = 120
   */
  nyr_opt_check("nofuse", before, after, 223);
  return 0;
}
