/*
 * Driver for nyr_phiopt: constant folding, duplicate PHI coalescing, and
 * conservative empty-diamond CMP -> SELECT.
 *
 * The positive diamond folds its join PHI without changing CFG edges.  The
 * negative cases keep the PHI for an unknown condition and for a trapping arm.
 */
#include "opt.h"

static void build_diamond(nyr_func_t *f, int mode) {
  nyr_opt_begin(f);
  int cond;
  if (mode == 0) {
    cond = nyr_opt_const(f, 1);
  } else {
    int a = nyr_opt_const(f, 0);
    int b = nyr_opt_const(f, 1);
    cond = nyr_opt_binop(f, NYIR_ADD_I64, a, b);
  }
  int no = nyr_opt_const(f, 0);
  int yes = nyr_opt_const(f, 1);
  nyr_opt_label(f, 10);
  nyr_opt_br_if(f, cond, 20);
  nyr_opt_label(f, 30);
  if (mode == 2) {
    int zero = nyr_opt_const(f, 0);
    int divisor = nyr_opt_binop(f, NYIR_ADD_I64, zero, zero);
    (void)nyr_opt_binop(f, NYIR_DIV_I64, yes, divisor);
  }
  nyr_opt_br(f, 40);
  nyr_opt_label(f, 20);
  nyr_opt_br(f, 40);
  nyr_opt_label(f, 40);
  nyr_opt_phi(f, 20, yes, 30, no);
  int result = f->next_value - 1;
  nyr_opt_ret(f, result);
}

static size_t phi_count(const nyr_func_t *f) {
  size_t count = 0;
  for (size_t i = 0; i < f->len; ++i)
    count += f->data[i].op == NYIR_PHI;
  return count;
}

static size_t op_count(const nyr_func_t *f, nyr_op_t op) {
  size_t count = 0;
  for (size_t i = 0; i < f->len; ++i)
    count += f->data[i].op == op;
  return count;
}

static int raw_local(nyr_func_t *f, int slot) {
  int value = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, slot);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  return value;
}

static int raw_const(nyr_func_t *f, int64_t value) {
  int v = nyr_opt_const(f, value);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  return v;
}

/*
 * Both PHIs name the same pairs, with the incoming order reversed.
 */
static void build_duplicate(nyr_func_t *f, bool unequal) {
  nyr_opt_begin(f);
  int cond = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, 0);
  int yes = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, 1);
  int no = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, 2);
  nyr_opt_label(f, 10);
  nyr_opt_br_if(f, cond, 20);
  nyr_opt_label(f, 30);
  nyr_opt_br(f, 40);
  nyr_opt_label(f, 20);
  nyr_opt_br(f, 40);
  nyr_opt_label(f, 40);
  nyr_opt_phi(f, 20, yes, 30, no);
  int first = f->next_value - 1;
  nyr_opt_phi(f, 30, unequal ? yes : no, 20, unequal ? no : yes);
  int second = f->next_value - 1;
  nyr_opt_ret(f, nyr_opt_binop(f, NYIR_ADD_I64, first, second));
}

/*
 * `external` adds a predecessor to the true arm which bypasses the CMP;
 * `late_value` defines a PHI input within the false arm. Neither may become
 * a SELECT operand in the join. `extra_phi` checks PHI-run ordering.
 */
static void build_select(nyr_func_t *f, bool late_value, bool trapping,
                         bool nonraw, bool external, bool extra_phi) {
  nyr_opt_begin(f);
  int x = raw_local(f, 0);
  int zero = raw_const(f, 0);
  int yes = raw_local(f, 1);
  int no = late_value ? -1 : raw_local(f, 2);
  if (nonraw && !late_value)
    f->data[f->len - 1].scalar_class = NYIR_SCALAR_UNKNOWN;
  int other_yes = -1, other_no = -1;
  if (extra_phi) {
    other_yes = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, 3);
    other_no = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, 4);
  }
  if (external) {
    int entrance = raw_local(f, 5);
    nyr_opt_br_if(f, entrance, 50);
  }
  nyr_opt_label(f, 10);
  int cond = nyr_opt_cmp(f, x, zero, NYIR_CMP_EQ);
  nyr_opt_br_if(f, cond, 20);
  nyr_opt_label(f, 30);
  if (late_value)
    no = raw_local(f, 2);
  if (trapping) {
    int divisor = nyr_opt_binop(f, NYIR_ADD_I64, zero, zero);
    (void)nyr_opt_binop(f, NYIR_DIV_I64, yes, divisor);
  }
  nyr_opt_br(f, 40);
  nyr_opt_label(f, 20);
  nyr_opt_br(f, 40);
  nyr_opt_label(f, 40);
  nyr_opt_phi(f, 20, yes, 30, no);
  f->data[f->len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int first = f->next_value - 1;
  if (extra_phi) {
    nyr_opt_phi(f, 20, other_yes, 30, other_no);
    first = nyr_opt_binop(f, NYIR_ADD_I64, first, f->next_value - 1);
  }
  nyr_opt_ret(f, first);
  if (external) {
    nyr_opt_label(f, 50);
    nyr_opt_br(f, 20);
  }
}

static bool check_samples(nyr_func_t *f, const char *tag, bool extra_phi,
                          bool external) {
  int64_t locals[6] = {0, 91, 23, 7, 5, 0};
  for (int taken = 0; taken < 2; ++taken) {
    locals[0] = taken ? 4 : 0;
    locals[5] = 0;
    int64_t value = -1;
    int64_t expected = taken ? 23 : 91;
    if (extra_phi)
      expected += taken ? 5 : 7;
    if (!nyr_opt_eval_locals(f, tag, locals, 6, &value) || value != expected)
      return false;
  }
  if (external) {
    locals[5] = 1;
    locals[0] = 4;
    int64_t value = -1;
    if (!nyr_opt_eval_locals(f, tag, locals, 6, &value) || value != 91)
      return false;
  }
  return true;
}

static bool test_duplicates(bool unequal) {
  nyr_func_t f;
  build_duplicate(&f, unequal);
  bool ok = nyr_opt_verify(&f, "phiopt/duplicate-before");
  int64_t locals[3] = {0, 7, 12};
  for (int i = 0; ok && i < 2; ++i) {
    locals[0] = i;
    int64_t result = -1;
    ok = nyr_opt_eval_locals(&f, "phiopt/duplicate-before", locals, 3,
                             &result) &&
         result == (unequal ? 19 : (i ? 14 : 24));
  }
  ok = ok && nyr_phiopt(&f) &&
       phi_count(&f) == (unequal ? 2u : 1u) &&
       op_count(&f, NYIR_COPY) == (unequal ? 0u : 1u) &&
       nyr_opt_verify(&f, "phiopt/duplicate-after");
  for (int i = 0; ok && i < 2; ++i) {
    locals[0] = i;
    int64_t result = -1;
    ok = nyr_opt_eval_locals(&f, "phiopt/duplicate-after", locals, 3,
                             &result) &&
         result == (unequal ? 19 : (i ? 14 : 24));
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_select(bool late_value, bool trapping, bool nonraw,
                        bool external, bool extra_phi, const char *optout) {
  nyr_func_t f;
  build_select(&f, late_value, trapping, nonraw, external, extra_phi);
  bool disabled = optout && *optout && strcmp(optout, "0") != 0;
  bool positive = !late_value && !trapping && !nonraw && !external && !disabled;
  bool ok = nyr_opt_verify(&f, "phiopt/select-before");
  if (ok && !trapping)
    ok = check_samples(&f, "phiopt/select-before", extra_phi, external);
  if ((optout ? nyr_opt_setenv("NYTRIX_NO_PHIOPT_SELECT", optout)
              : nyr_opt_unsetenv("NYTRIX_NO_PHIOPT_SELECT")) != 0)
    ok = false;
  if (ok)
    ok = nyr_phiopt(&f);
  if (optout)
    nyr_opt_unsetenv("NYTRIX_NO_PHIOPT_SELECT");
  if (ok)
    ok = phi_count(&f) == (positive ? (extra_phi ? 1u : 0u)
                                    : (extra_phi ? 2u : 1u)) &&
         op_count(&f, NYIR_SELECT_I64) == (positive ? 1u : 0u) &&
         nyr_opt_verify(&f, "phiopt/select-after");
  if (ok && !trapping)
    ok = check_samples(&f, "phiopt/select-after", extra_phi, external);
  nyr_ir_func_free(&f);
  return ok;
}

static bool test_flagged_cmp(void) {
  nyr_func_t f;
  build_select(&f, false, false, false, false, false);
  for (size_t i = 0; i < f.len; ++i)
    if (f.data[i].op == NYIR_CMP_I64)
      f.data[i].flags |= NYIR_INST_F_ASSUME;
  bool ok = nyr_opt_verify(&f, "phiopt/flagged-before") &&
            nyr_phiopt(&f) && phi_count(&f) == 1 &&
            op_count(&f, NYIR_SELECT_I64) == 0 &&
            nyr_opt_verify(&f, "phiopt/flagged-after");
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * A ray-march-style loop uses a diamond PHI to choose its next induction
 * increment. Replacing that PHI with SELECT hides the loop-carried/early-exit
 * shape from later loop passes and caused povray to execute >3x as many
 * instructions. A second, otherwise-identical diamond after the loop must
 * still become SELECT, proving that the guard is per-block rather than a
 * blanket ban on functions containing any loop.
 */
static bool test_loop_select_guard(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int limit = raw_local(&f, 0);
  int first = raw_const(&f, 2);
  int other = raw_const(&f, 1);
  int zero = raw_const(&f, 0);
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 10);
  size_t iv_phi = f.len;
  nyr_opt_phi(&f, -1, zero, 40, zero);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int iv = f.next_value - 1;
  int running = nyr_opt_cmp(&f, iv, limit, NYIR_CMP_LT);
  nyr_opt_br_if(&f, running, 20);

  /*
   * Loop exit: this diamond is not a member of the loop.
   */
  nyr_opt_label(&f, 90);
  int finish_cond = nyr_opt_cmp(&f, limit, zero, NYIR_CMP_EQ);
  nyr_opt_br_if(&f, finish_cond, 91);
  nyr_opt_label(&f, 92);
  nyr_opt_br(&f, 93);
  nyr_opt_label(&f, 91);
  nyr_opt_br(&f, 93);
  nyr_opt_label(&f, 93);
  nyr_opt_phi(&f, 91, first, 92, other);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int finish = f.next_value - 1;
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, iv, finish));

  /*
   * Loop body: preserve this PHI for IV/side-exit recognition.
   */
  nyr_opt_label(&f, 20);
  int step_cond = nyr_opt_cmp(&f, iv, zero, NYIR_CMP_EQ);
  nyr_opt_br_if(&f, step_cond, 31);
  nyr_opt_label(&f, 32);
  nyr_opt_br(&f, 40);
  nyr_opt_label(&f, 31);
  nyr_opt_br(&f, 40);
  nyr_opt_label(&f, 40);
  nyr_opt_phi(&f, 31, first, 32, other);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_I64_RAW;
  int chosen_step = f.next_value - 1;
  int next = nyr_opt_binop(&f, NYIR_ADD_I64, iv, chosen_step);
  nyr_opt_br(&f, 10);
  f.data[iv_phi].phi_incoming[1].value = next;

  int64_t inputs[] = {0, 1, 5, 7};
  int64_t expected[] = {2, 3, 6, 8};
  bool ok = nyr_opt_verify(&f, "phiopt/loop-guard-before");
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(*inputs); ++i) {
    int64_t locals[] = {inputs[i]}, got = 0;
    ok = nyr_opt_eval_locals(&f, "phiopt/loop-guard-before", locals, 1,
                             &got) && got == expected[i];
  }
  ok = ok && nyr_phiopt(&f) &&
       phi_count(&f) == 2 && op_count(&f, NYIR_SELECT_I64) == 1 &&
       nyr_opt_verify(&f, "phiopt/loop-guard-after");
  for (size_t i = 0; ok && i < sizeof(inputs) / sizeof(*inputs); ++i) {
    int64_t locals[] = {inputs[i]}, got = 0;
    ok = nyr_opt_eval_locals(&f, "phiopt/loop-guard-after", locals, 1,
                             &got) && got == expected[i];
  }
  if (!ok) {
    fputs("[phiopt] loop SELECT guard broke IV/exit or outside-loop diamond\n",
          stderr);
    nyr_dump(stderr, &f, "phiopt/loop-select-guard");
  }
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  nyr_func_t f;
  /*
   * The driver sets the opt-out explicitly for its negative cases. Keep
   * the default positive cases independent of a caller's environment.
   */
  if (nyr_opt_unsetenv("NYTRIX_NO_PHIOPT_SELECT") != 0)
    return 1;

  build_diamond(&f, 0);
  if (!nyr_opt_verify(&f, "phiopt/positive-before"))
    return 1;
  long long before = nyr_opt_eval(&f, "phiopt/positive-before");
  if (!nyr_phiopt(&f) || phi_count(&f) != 0 ||
      !nyr_opt_verify(&f, "phiopt/positive-after"))
    return 1;
  long long after = nyr_opt_eval(&f, "phiopt/positive-after");
  nyr_ir_func_free(&f);
  nyr_opt_check("phiopt-positive", before, after, 1);

  build_diamond(&f, 1);
  if (!nyr_phiopt(&f) || phi_count(&f) != 1 ||
      !nyr_opt_verify(&f, "phiopt/unknown"))
    return 1;
  nyr_ir_func_free(&f);

  build_diamond(&f, 2);
  if (!nyr_phiopt(&f) || phi_count(&f) != 1 ||
      !nyr_opt_verify(&f, "phiopt/trapping"))
    return 1;
  nyr_ir_func_free(&f);
  if (!test_duplicates(false) || !test_duplicates(true) ||
      !test_select(false, false, false, false, false, NULL) ||
      !test_select(false, false, false, false, true, NULL) ||
      !test_select(false, false, false, false, false, "0") ||
      !test_select(false, false, false, false, false, "1") ||
      !test_select(true, false, false, false, false, NULL) ||
      !test_select(false, false, true, false, false, NULL) ||
      !test_select(false, false, false, true, false, NULL) ||
      !test_select(false, true, false, false, false, NULL) ||
      !test_flagged_cmp() || !test_loop_select_guard())
    return 1;
  return 0;
}
