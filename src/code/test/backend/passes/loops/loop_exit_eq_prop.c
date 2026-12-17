/*
 * Regression tests for indexed, edge-dominated equality propagation.
 */
#include "opt.h"

extern bool nyr_loop_exit_eq_prop(nyr_func_t *f);

static bool evaluate(nyr_func_t *f, int64_t x, int64_t expected) {
  int64_t locals[8] = {x};
  nyr_eval_result_t r = {0};
  char err[256] = {0};
  bool ok = nyr_ir_eval(f, locals, 8, 500, &r, err, sizeof(err)) &&
            r.result == expected;
  if (!ok)
    fprintf(stderr, "[exit-eq] x=%lld expected=%lld got=%lld: %s\n",
            (long long)x, (long long)expected, (long long)r.result, err);
  nyr_eval_result_free(&r);
  return ok;
}

/*
 * The join is not dominated by the equality arm, but its incoming edge is.
 * Also exercise duplicate operands and a copy chain, and keep the unequal
 * arm and the join's ordinary use of x untouched.
 */
static bool check_diamond(bool ne) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  f.param_count = 1;
  f.param_types = malloc(sizeof(*f.param_types));
  if (!f.param_types)
    return false;
  f.param_types[0] = NYIR_PARAM_I64;
  nyr_opt_label(&f, 1000);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int copy = nyr_opt_emit_abc(&f, NYIR_COPY, x, -1, -1);
  int seven = nyr_opt_const(&f, 7);
  int cond = nyr_opt_cmp(&f, copy, seven, ne ? NYIR_CMP_NE : NYIR_CMP_EQ);
  int64_t equal = ne ? 10 : 30;
  int64_t unequal = ne ? 30 : 10;
  nyr_opt_br_if(&f, cond, 30);
  nyr_opt_label(&f, 10);
  size_t fall = f.len;
  nyr_opt_binop(&f, NYIR_ADD_I64, x, x);
  nyr_opt_br(&f, 100);
  nyr_opt_label(&f, 30);
  size_t taken = f.len;
  nyr_opt_binop(&f, NYIR_ADD_I64, x, x);
  nyr_opt_br(&f, 100);
  nyr_opt_label(&f, 100);
  size_t phi_at = f.len;
  int phi = f.next_value;
  nyr_opt_phi(&f, equal, copy, unequal, copy);
  size_t join = f.len;
  int result = nyr_opt_binop(&f, NYIR_ADD_I64, phi, x);
  nyr_opt_ret(&f, result);

  bool ok = nyr_opt_verify(&f, "exit-eq-before") &&
            evaluate(&f, 7, 14) && evaluate(&f, 8, 16) &&
            nyr_loop_exit_eq_prop(&f) &&
            nyr_opt_verify(&f, "exit-eq-after") &&
            evaluate(&f, 7, 14) && evaluate(&f, 8, 16);
  if (ok) {
    size_t eq_at = ne ? fall : taken;
    size_t other_at = ne ? taken : fall;
    ok = f.data[eq_at].a == seven && f.data[eq_at].b == seven &&
         f.data[other_at].a == x && f.data[other_at].b == x &&
         f.data[phi_at].phi_incoming[0].value == seven &&
         f.data[phi_at].phi_incoming[1].value == copy &&
         f.data[join].b == x;
  }
  if (!ok)
    nyr_dump(stderr, &f, "exit-eq-diamond");
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * A rewrite that makes a checked division statically invalid must be
 * rolled back, not accepted or optimized into different trap behavior.
 */
static bool check_trap_rollback(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  f.param_count = 1;
  f.param_types = malloc(sizeof(*f.param_types));
  if (!f.param_types)
    return false;
  f.param_types[0] = NYIR_PARAM_I64;
  nyr_opt_label(&f, 1000);
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int zero = nyr_opt_const(&f, 0);
  int one = nyr_opt_const(&f, 1);
  int cond = nyr_opt_cmp(&f, x, zero, NYIR_CMP_EQ);
  nyr_opt_br_if(&f, cond, 30);
  nyr_opt_label(&f, 10);
  nyr_opt_ret(&f, one);
  nyr_opt_label(&f, 30);
  size_t div_at = f.len;
  int quotient = nyr_opt_binop(&f, NYIR_DIV_I64, one, x);
  nyr_opt_ret(&f, quotient);
  nyr_inst_t *original = f.data;
  bool ok = nyr_opt_verify(&f, "exit-eq-trap-before") &&
            nyr_loop_exit_eq_prop(&f) &&
            nyr_opt_verify(&f, "exit-eq-trap-after") &&
            f.data == original && f.data[div_at].b == x && evaluate(&f, 2, 1);
  if (!ok)
    nyr_dump(stderr, &f, "exit-eq-trap-rollback");
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * No dominated uses means no transactional copy is needed.
 */
static bool check_no_rewrite(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  f.param_count = 1;
  f.param_types = malloc(sizeof(*f.param_types));
  if (!f.param_types)
    return false;
  f.param_types[0] = NYIR_PARAM_I64;
  int x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int seven = nyr_opt_const(&f, 7);
  int cond = nyr_opt_cmp(&f, x, seven, NYIR_CMP_EQ);
  nyr_opt_br_if(&f, cond, 30);
  nyr_opt_ret(&f, x);
  nyr_opt_label(&f, 30);
  nyr_opt_ret(&f, seven);
  nyr_inst_t *original = f.data;
  bool ok = nyr_opt_verify(&f, "exit-eq-noop-before") &&
            nyr_loop_exit_eq_prop(&f) && f.data == original &&
            nyr_opt_verify(&f, "exit-eq-noop-after") &&
            evaluate(&f, 7, 7) && evaluate(&f, 8, 8);
  if (!ok)
    nyr_dump(stderr, &f, "exit-eq-noop");
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  return check_diamond(false) && check_diamond(true) && check_trap_rollback() &&
                 check_no_rewrite()
             ? 0
             : 1;
}
