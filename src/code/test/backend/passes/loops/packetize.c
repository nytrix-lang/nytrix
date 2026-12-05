/*
 * Fixture for NYTRIX_PACKETIZE (masked search-loop packetization).
 *
 * The loop below is the shape the pass accepts, built by hand so the test does
 * not depend on frontend lowering:
 *
 *   10: px, py, step, hit = phi(...)
 *       if (step < bound) -> 20 else -> 30
 *   20: px' = px + 7; py' = py + 3
 *       c = (px'*px' + py'*py') < r2
 *       if c -> 50 else -> 40
 *   40: -> 60
 *   50: -> 60
 *   60: step' = phi(40:64, 50:step) + 1
 *       hit'  = phi(40:1, 50:hit)
 *       -> 10
 *   30: return hit
 *
 * `hitsIn(bound, r2)` is the closed form the scalar loop computes: whether any
 * step in [0, bound) has 10*k >= r2, where k = step + 1.  The driver checks
 * the scalar IR, runs the pass, verifies, and checks the same golden value —
 * including bounds that are not a multiple of four, which is the case the
 * lane-validity mask exists for.
 */
#include "opt.h"
#include <stdio.h>

extern bool nyr_packetize(nyr_func_t *f);

static void build(nyr_func_t *f, int64_t bound, int64_t r2) {
  nyr_opt_begin(f);
  int zero = nyr_opt_const(f, 0);
  int one = nyr_opt_const(f, 1);
  int lim = nyr_opt_const(f, bound);
  int r2c = nyr_opt_const(f, r2);
  int dx = nyr_opt_const(f, 7);
  int dy = nyr_opt_const(f, 3);
  int jump = nyr_opt_const(f, 64);
  nyr_opt_br(f, 10);

  nyr_opt_label(f, 10);
  int px_at = (int)f->len;
  int px = f->next_value;
  nyr_opt_phi(f, -1, zero, 60, -1);
  int py_at = (int)f->len;
  int py = f->next_value;
  nyr_opt_phi(f, -1, zero, 60, -1);
  int st_at = (int)f->len;
  int st = f->next_value;
  nyr_opt_phi(f, -1, zero, 60, -1);
  int hit_at = (int)f->len;
  int hit = f->next_value;
  nyr_opt_phi(f, -1, zero, 60, -1);
  int cc = nyr_opt_cmp(f, st, lim, NYIR_CMP_LT);
  nyr_opt_br_if(f, cc, 20);

  /*
   * The exit is the header branch's fallthrough block.
   */
  nyr_opt_label(f, 30);
  int after = nyr_opt_binop(f, NYIR_ADD_I64, hit, one);
  nyr_opt_ret(f, after);

  nyr_opt_label(f, 20);
  int pxp = nyr_opt_binop(f, NYIR_ADD_I64, px, dx);
  int pyp = nyr_opt_binop(f, NYIR_ADD_I64, py, dy);
  int t = nyr_opt_binop(f, NYIR_ADD_I64, pxp, pyp);
  int c = nyr_opt_cmp(f, t, r2c, NYIR_CMP_LT);
  nyr_opt_br_if(f, c, 50);
  nyr_opt_label(f, 40);
  nyr_opt_br(f, 60);
  nyr_opt_label(f, 50);
  nyr_opt_br(f, 60);
  nyr_opt_label(f, 60);
  int step_merge = f->next_value;
  nyr_opt_phi(f, 40, jump, 50, st);
  int hit_merge = f->next_value;
  nyr_opt_phi(f, 40, one, 50, hit);
  int stn = nyr_opt_binop(f, NYIR_ADD_I64, step_merge, one);
  nyr_opt_br(f, 10);

  f->data[px_at].phi_incoming[1].value = pxp;
  f->data[py_at].phi_incoming[1].value = pyp;
  f->data[st_at].phi_incoming[1].value = stn;
  f->data[hit_at].phi_incoming[1].value = hit_merge;
}

/*
 * Scalar reference: hit iff some step k in [1, bound] has 10*k >= r2.
 */
static int64_t hits_in(int64_t bound, int64_t r2) {
  for (int64_t step = 0; step < bound; ++step) {
    int64_t k = step + 1;
    if (10 * k >= r2)
      return 1;
  }
  return 0;
}

static int check(int64_t bound, int64_t r2) {
  nyr_func_t f;
  build(&f, bound, r2);
  char err[256] = {0};
  if (!nyr_ir_verify(&f, err, sizeof(err))) {
    fprintf(stderr, "[packetize] initial verify failed: %s\n", err);
    nyr_ir_func_free(&f);
    return 1;
  }
  int64_t locals[8] = {0};
  nyr_eval_result_t before = {0}, after = {0};
  if (!nyr_ir_eval(&f, locals, 8, 10000, &before, err, sizeof(err))) {
    fprintf(stderr, "[packetize] eval before failed: %s\n", err);
    nyr_ir_func_free(&f);
    return 1;
  }
  if (!nyr_packetize(&f) || !nyr_ir_verify(&f, err, sizeof(err))) {
    fprintf(stderr, "[packetize] transform/verify failed: %s\n", err);
    nyr_ir_func_free(&f);
    return 1;
  }
  if (!nyr_ir_eval(&f, locals, 8, 10000, &after, err, sizeof(err))) {
    fprintf(stderr, "[packetize] eval after failed: %s\n", err);
    nyr_ir_func_free(&f);
    return 1;
  }
  size_t vec8 = 0;
  bool early_exit = false;
  for (size_t i = 0; i < f.len; ++i)
    if (f.data[i].op == NYIR_VEC8_MUL_I64 ||
        f.data[i].op == NYIR_VEC8_LOAD_I64 ||
        f.data[i].op == NYIR_VEC8_REDUCE_ADD_I64)
      vec8++;
    else if (f.data[i].op == NYIR_SELECT_I64)
      early_exit = true;
  if (vec8 == 0) {
    fprintf(stderr,
            "[packetize] bound=%lld: the pass did not packetize the loop\n",
            (long long)bound);
    nyr_ir_func_free(&f);
    return 1;
  }
  if (!early_exit) {
    fprintf(stderr,
            "[packetize] bound=%lld: the packet loop has no early-stop state\n",
            (long long)bound);
    nyr_ir_func_free(&f);
    return 1;
  }
  int64_t golden = hits_in(bound, r2) + 1;
  if (before.result != golden || after.result != golden) {
    fprintf(stderr,
            "[packetize] bound=%lld r2=%lld: before=%lld after=%lld "
            "golden=%lld (post-loop continuation)\n",
            (long long)bound, (long long)r2, (long long)before.result,
            (long long)after.result, (long long)golden);
    nyr_dump(stderr, &f, "packetize-mismatch");
    nyr_ir_func_free(&f);
    return 1;
  }
  printf("[packetize] bound=%lld r2=%lld -> %lld (continuation preserved)\n",
         (long long)bound, (long long)r2, (long long)golden);
  nyr_ir_func_free(&f);
  return 0;
}

/*
 * A recurrence whose increment is another value from the loop is not affine
 * with an invariant stride. It must remain scalar, even if its CFG matches.
 */
static int check_varying_stride_rejected(void) {
  nyr_func_t f;
  build(&f, 8, 50);
  int px = -1, update = -1;
  for (size_t i = 0; i < f.len; ++i) {
    nyr_inst_t *in = &f.data[i];
    if (in->op == NYIR_PHI && in->phi_incoming_len == 2 && px < 0) {
      px = in->dst;
      update = in->phi_incoming[1].value;
    }
  }
  for (size_t i = 0; i < f.len; ++i)
    if (f.data[i].dst == update && f.data[i].op == NYIR_ADD_I64)
      f.data[i].b = px;
  bool ok = px >= 0 && update >= 0 && nyr_opt_verify(&f, "packet-varying") &&
            nyr_packetize(&f) && nyr_opt_verify(&f, "packet-varying-after");
  for (size_t i = 0; ok && i < f.len; ++i)
    if (f.data[i].op == NYIR_VEC8_LOAD_I64 ||
        f.data[i].op == NYIR_VEC8_MUL_I64 ||
        f.data[i].op == NYIR_VEC8_REDUCE_ADD_I64)
      ok = false;
  nyr_ir_func_free(&f);
  if (!ok)
    fputs("[packetize] varying stride was not rejected\n", stderr);
  return ok ? 0 : 1;
}

/*
 * A stop on the opposite edge may exit before any hit; replacing the loop
 * with an existential search would otherwise invent a hit.
 */
static int check_mismatched_stop_rejected(void) {
  nyr_func_t f;
  build(&f, 8, 50);
  for (size_t i = 0; i < f.len; ++i) {
    nyr_inst_t *in = &f.data[i];
    if (in->op != NYIR_PHI || in->phi_incoming_len != 2 ||
        in->phi_incoming[0].predecessor_label != 40 ||
        in->phi_incoming[1].predecessor_label != 50)
      continue;
    int a = in->phi_incoming[0].value;
    in->phi_incoming[0].value = in->phi_incoming[1].value;
    in->phi_incoming[1].value = a;
    break;
  }
  bool ok = nyr_opt_verify(&f, "packet-stop-edge") &&
            nyr_opt_eval(&f, "packet-stop-edge-before") == 1 &&
            nyr_packetize(&f) && nyr_opt_verify(&f, "packet-stop-edge-after") &&
            nyr_opt_eval(&f, "packet-stop-edge-after") == 1;
  for (size_t i = 0; ok && i < f.len; ++i)
    if (f.data[i].op == NYIR_VEC8_LOAD_I64 ||
        f.data[i].op == NYIR_VEC8_REDUCE_ADD_I64)
      ok = false;
  nyr_ir_func_free(&f);
  if (!ok)
    fputs("[packetize] mismatched stop edge was not rejected\n", stderr);
  return ok ? 0 : 1;
}

int main(void) {
  nyr_opt_setenv("NYTRIX_PACKETIZE", "1");
  int fail = 0;
  /*
   * 10*k crosses 50 at k=5, so a long bound hits and a short one does
   * not; 63 is not a multiple of four and exercises the lane mask.
   */
  fail |= check(63, 50);
  fail |= check(63, 620);
  fail |= check(63, 631);
  fail |= check(64, 50);
  fail |= check(4, 50);
  fail |= check(8, 0);
  fail |= check(1, 50);
  fail |= check(0, 50);
  fail |= check_varying_stride_rejected();
  fail |= check_mismatched_stop_rejected();
  if (fail) {
    fputs("[packetize] FAIL\n", stderr);
    return 1;
  }
  puts("[packetize] masked packetization preserves the reference");
  return 0;
}
