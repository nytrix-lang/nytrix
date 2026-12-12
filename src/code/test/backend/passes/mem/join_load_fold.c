/*
 * A merge-block load indexed by a PHI folds into a PHI of per-edge values only
 * when every predecessor already holds the element it would read:
 *
 *   j' = j + (a[j] < a[j+1])  on one edge, j on the other
 *   v  = a[j']                at the join
 *
 * One edge supplies a select of the two reads it already made, the other gets
 * the access cloned, and the merged load disappears.  The opt-out switch must
 * leave the load in place.
 */
#include "opt.h"

static int64_t jlf_cell[4];

static int jlf_base(nyr_func_t *f) {
  return nyr_opt_const(f, (int64_t)(intptr_t)&jlf_cell[0]);
}

static int jlf_load(nyr_func_t *f, int base, int index) {
  int shift = nyr_opt_const(f, 3);
  int offset = nyr_opt_binop(f, NYIR_SHL_I64, index, shift);
  int address = nyr_opt_binop(f, NYIR_ADD_I64, base, offset);
  return nyr_opt_emit_abc(f, NYIR_LOAD_I64, address, -1, -1);
}

/*
 * cond picks the edge: 0 keeps the index, 1 selects `j + (a[j] < a[j+1])`.
 * Returns the slot of the merged load.
 */
static int jlf_build(nyr_func_t *f) {
  nyr_opt_begin(f);
  int cond = nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, 0);
  int base = jlf_base(f);
  int index = nyr_opt_const(f, 1);
  nyr_opt_br_if(f, cond, 2);
  nyr_opt_br(f, 1);

  nyr_opt_label(f, 1);
  (void)jlf_load(f, base, index);
  nyr_opt_br(f, 3);

  nyr_opt_label(f, 2);
  int low = jlf_load(f, base, index);
  int one = nyr_opt_const(f, 1);
  int next_index = nyr_opt_binop(f, NYIR_ADD_I64, index, one);
  int high = jlf_load(f, base, next_index);
  int less = nyr_opt_cmp(f, low, high, NYIR_CMP_LT);
  int stepped = nyr_opt_binop(f, NYIR_ADD_I64, index, less);
  nyr_opt_br(f, 3);

  nyr_opt_label(f, 3);
  nyr_opt_phi(f, 1, index, 2, stepped);
  int joined = f->data[f->len - 1].dst;
  int merged = jlf_load(f, base, joined);
  nyr_opt_ret(f, merged);
  return merged;
}

static bool jlf_check_result(nyr_func_t *f, const char *tag) {
  jlf_cell[1] = 3;
  jlf_cell[2] = 9;
  int64_t locals[1] = {0}, got = 0;
  if (!nyr_opt_eval_locals(f, tag, locals, 1, &got) || got != 3) {
    fprintf(stderr, "[%s] keep edge: got %lld, want 3\n", tag,
            (long long)got);
    return false;
  }
  locals[0] = 1;
  if (!nyr_opt_eval_locals(f, tag, locals, 1, &got) || got != 9) {
    fprintf(stderr, "[%s] stepped edge: got %lld, want 9\n", tag,
            (long long)got);
    return false;
  }
  /*
   * Descending pair: the increment predicate is false, so the read stays.
   */
  jlf_cell[1] = 9;
  jlf_cell[2] = 3;
  if (!nyr_opt_eval_locals(f, tag, locals, 1, &got) || got != 9) {
    fprintf(stderr, "[%s] descending edge: got %lld, want 9\n", tag,
            (long long)got);
    return false;
  }
  jlf_cell[1] = 3;
  jlf_cell[2] = 9;
  return true;
}

static bool jlf_run(bool disable) {
  nyr_func_t f;
  int merged = jlf_build(&f);
  if (!nyr_opt_verify(&f, "join-load-before"))
    return false;
  if ((disable ? nyr_opt_setenv("NYTRIX_NO_JOIN_LOAD_FOLD", "1")
               : nyr_opt_unsetenv("NYTRIX_NO_JOIN_LOAD_FOLD")) != 0)
    return false;
  if (!jlf_check_result(&f, "join-load-before"))
    return false;
  bool ok = nyr_join_load_fold(&f) &&
            nyr_opt_verify(&f, "join-load-after");
  nyr_opt_unsetenv("NYTRIX_NO_JOIN_LOAD_FOLD");
  if (!ok) {
    nyr_ir_func_free(&f);
    return false;
  }
  bool folded = false, kept_load = false;
  for (size_t i = 0; i < f.len; ++i) {
    if (f.data[i].dst != merged)
      continue;
    folded |= f.data[i].op == NYIR_PHI && f.data[i].phi_incoming_len == 2;
    kept_load |= f.data[i].op == NYIR_LOAD_I64;
  }
  if (disable ? !kept_load || folded : !folded) {
    fprintf(stderr, "[join-load] dst=v%d folded=%d kept_load=%d\n", merged,
            (int)folded, (int)kept_load);
    nyr_dump(stderr, &f, "join-load-after");
    nyr_ir_func_free(&f);
    return false;
  }
  bool same = jlf_check_result(&f, disable ? "join-load-disabled"
                                           : "join-load-after");
  nyr_ir_func_free(&f);
  return same;
}

int main(void) {
  return jlf_run(false) && jlf_run(true) ? 0 : 1;
}
