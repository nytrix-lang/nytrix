/*
 * `x % d == k` (0 < k < d) folds to a divisibility test on `x - k`, which is
 * only equivalent to truncated `%` for non-negative `x`. With a constant loop
 * bound the value analysis proves `x >= 0`; with a parameter bound it cannot,
 * so the fold must recover the bound from the induction variable itself: the
 * PHI starts at a non-negative constant, steps by one, and the loop header
 * rejects the body when `x < t`. A guard over some other value proves nothing
 * and the remainder must survive.
 */
#include "opt.h"

enum {
  L_HEADER = 10,
  L_BODY = 11,
  L_EXIT = 12,
  L_ARM0 = 13,
  L_SECOND = 14,
  L_ARM1 = 15,
  L_LATCH = 20,
};

static bool build_loop(nyr_func_t *f, bool guard_iv) {
  nyr_opt_begin(f);
  int bound = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, 0);
  int zero = nyr_opt_const(f, 0);
  int one = nyr_opt_const(f, 1);
  int three = nyr_opt_const(f, 3);
  nyr_opt_br(f, L_HEADER);
  nyr_opt_label(f, L_HEADER);
  int iv = f->next_value;
  nyr_opt_phi(f, -1, zero, L_LATCH, zero); /* backedge patched below */
  /*
   * `while (i < bound)` for the induction-variable case; an unrelated test
   * (`bound < 1`) for the case that must not prove anything about `i`.
   */
  int guard = guard_iv ? nyr_opt_cmp(f, iv, bound, NYIR_CMP_LT)
                       : nyr_opt_cmp(f, bound, one, NYIR_CMP_LT);
  nyr_opt_br_if(f, guard, L_BODY);
  nyr_opt_br(f, L_EXIT);
  nyr_opt_label(f, L_BODY);
  int mod0 = nyr_opt_binop(f, NYIR_MOD_I64, iv, three);
  int eq0 = nyr_opt_cmp(f, mod0, zero, NYIR_CMP_EQ);
  nyr_opt_br_if(f, eq0, L_ARM0);
  nyr_opt_br(f, L_SECOND);
  nyr_opt_label(f, L_ARM0);
  nyr_opt_br(f, L_LATCH);
  nyr_opt_label(f, L_SECOND);
  int mod1 = nyr_opt_binop(f, NYIR_MOD_I64, iv, three);
  int eq1 = nyr_opt_cmp(f, mod1, one, NYIR_CMP_EQ);
  nyr_opt_br_if(f, eq1, L_ARM1);
  nyr_opt_br(f, L_LATCH);
  nyr_opt_label(f, L_ARM1);
  nyr_opt_br(f, L_LATCH);
  nyr_opt_label(f, L_LATCH);
  int next = nyr_opt_binop(f, NYIR_ADD_I64, iv, one);
  nyr_opt_br(f, L_HEADER);
  nyr_opt_label(f, L_EXIT);
  nyr_opt_ret(f, iv);
  for (size_t i = 0; i < f->len; ++i) {
    if (f->data[i].op != NYIR_PHI)
      continue;
    for (size_t k = 0; k < f->data[i].phi_incoming_len; ++k)
      if (f->data[i].phi_incoming[k].predecessor_label == L_LATCH)
        f->data[i].phi_incoming[k].value = next;
  }
  return nyr_opt_verify(f, "peephole-mod-residue-iv-before");
}

static int count_op(const nyr_func_t *f, nyr_op_t op) {
  int n = 0;
  for (size_t i = 0; i < f->len; ++i)
    n += f->data[i].op == op;
  return n;
}

/*
 * Every folded equality becomes the `<=` limit comparison.
 */
static int count_residue_limits(const nyr_func_t *f) {
  int n = 0;
  for (size_t i = 0; i < f->len; ++i)
    n += f->data[i].op == NYIR_CMP_I64 && f->data[i].cmp == NYIR_CMP_LE;
  return n;
}

int main(void) {
  unsetenv("NYTRIX_NO_MOD_ODD_RESIDUE_IV");
  static const struct {
    bool guard_iv;
    const char *label;
    bool expect_mods_gone;
  } cases[2] = {
      {true, "peephole-mod-residue-iv", true},
      {false, "peephole-mod-residue-iv-unguarded", false},
  };
  bool ok = true;
  int report_mods[2] = {-1, -1};
  int report_limits[2] = {-1, -1};
  for (size_t c = 0; c < 2; ++c) {
    nyr_func_t f;
    if (!build_loop(&f, cases[c].guard_iv)) {
      nyr_ir_func_free(&f);
      return 1;
    }
    for (size_t passes = 0; passes < 2; ++passes)
      ok = ok && nyr_peephole(&f) && nyr_opt_verify(&f, cases[c].label);
    int mods = count_op(&f, NYIR_MOD_I64);
    int limits = count_residue_limits(&f);
    report_mods[c] = mods;
    report_limits[c] = limits;
    if (cases[c].expect_mods_gone) {
      /*
       * Both `i % 3` tests fold.
       */
      ok = ok && mods == 0 && limits == 2;
    } else {
      /*
       * Only `i % 3 == 0` folds; `i % 3 == 1` cannot prove `i >= 0`.
       */
      ok = ok && mods == 1 && limits == 1;
    }
    nyr_ir_func_free(&f);
  }

  /*
   * Kill switch: the induction-variable fallback is off, so only the
   * remainder that needs no lower bound (`i % 3 == 0`) folds.
   */
  setenv("NYTRIX_NO_MOD_ODD_RESIDUE_IV", "1", 1);
  nyr_func_t off;
  bool switch_ok = build_loop(&off, true);
  switch_ok = switch_ok && nyr_peephole(&off) &&
              nyr_opt_verify(&off, "peephole-mod-residue-iv-disabled");
  int off_mods = switch_ok ? count_op(&off, NYIR_MOD_I64) : -1;
  int off_limits = switch_ok ? count_residue_limits(&off) : -1;
  switch_ok = switch_ok && off_mods == 1 && off_limits == 1;
  nyr_ir_func_free(&off);
  unsetenv("NYTRIX_NO_MOD_ODD_RESIDUE_IV");
  ok = ok && switch_ok;

  if (!ok)
    fprintf(stderr,
            "[peephole-mod-residue-iv] induction-variable residue fold or "
            "kill switch misbehaved (guarded mods=%d limits=%d, unguarded "
            "mods=%d limits=%d, switch-off mods=%d limits=%d)\n",
            report_mods[0], report_limits[0], report_mods[1], report_limits[1],
            off_mods, off_limits);
  else
    puts("[peephole-mod-residue-iv] parameter-bounded loop counter folds to "
         "the mult-inverse residue test; guarded and switch-off cases keep "
         "the remainder");
  return ok ? 0 : 1;
}
