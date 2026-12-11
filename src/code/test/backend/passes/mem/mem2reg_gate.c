/*
 * Nested joins promote locals and preserve evaluation across repeated runs.
 */
#include "code/backend/passes/util.h"
#include "opt.h"

static void store(nyr_func_t *f, int slot, int value) {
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
static int load(nyr_func_t *f, int slot) {
  int value = f->next_value++;
  nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                             .dst = value,
                             .a = -1,
                             .b = -1,
                             .c = -1,
                             .d = -1,
                             .e = -1,
                             .f = -1,
                             .imm = slot});
  return value;
}
static int less(nyr_func_t *f, int a, int b) {
  int v = f->next_value++;
  nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_CMP_I64,
                             .dst = v,
                             .a = a,
                             .b = b,
                             .c = -1,
                             .d = -1,
                             .e = -1,
                             .f = -1,
                             .cmp = NYIR_CMP_LT});
  return v;
}
static bool check_loop(int trips) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int zero = nyr_opt_const(&f, 0), one = nyr_opt_const(&f, 1);
  int three = nyr_opt_const(&f, 3), ten = nyr_opt_const(&f, 10);
  int bound = nyr_opt_const(&f, trips);
  store(&f, 0, zero);
  store(&f, 1, zero);
  nyr_opt_label(&f, 10);
  int i = load(&f, 0);
  nyr_opt_br_if(&f, less(&f, i, bound), 20);
  nyr_opt_br(&f, 50);
  nyr_opt_label(&f, 20);
  nyr_opt_br_if(&f, less(&f, i, three), 30);
  nyr_opt_br(&f, 40);
  nyr_opt_label(&f, 30);
  store(&f, 1, nyr_opt_binop(&f, NYIR_ADD_I64, load(&f, 1), one));
  nyr_opt_br(&f, 45);
  nyr_opt_label(&f, 40);
  store(&f, 1, nyr_opt_binop(&f, NYIR_ADD_I64, load(&f, 1), ten));
  nyr_opt_br(&f, 45);
  nyr_opt_label(&f, 45);
  store(&f, 0, nyr_opt_binop(&f, NYIR_ADD_I64, i, one));
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 50);
  nyr_opt_ret(&f, load(&f, 1));
  long long expected = trips < 3 ? trips : 3 + (trips - 3) * 10;
  bool ok = nyr_opt_verify(&f, "mem2reg-loop/before") &&
            nyr_opt_eval(&f, "mem2reg-loop/before") == expected &&
            nyr_mem2reg(&f) && nyr_opt_verify(&f, "mem2reg-loop/after") &&
            nyr_opt_eval(&f, "mem2reg-loop/after") == expected;
  for (size_t k = 0; k < f.len; ++k)
    if (f.data[k].op == NYIR_STORE_LOCAL || f.data[k].op == NYIR_LOAD_LOCAL)
      ok = false;
  if (!ok) {
    fprintf(stderr, "nested loop trips=%d expected=%lld\n", trips, expected);
    nyr_dump(stderr, &f, "nested-loop-failure");
  }
  nyr_ir_func_free(&f);
  return ok;
}

/*
 * A fallback zero must dominate every edge that can consume it. The first
 * source zero here lives only on L10; L20 reads the still-uninitialized local
 * before storing it, then both paths join at L30.
 */
static bool check_non_dominating_zero_fallback(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int yes = nyr_opt_const(&f, 1);
  nyr_opt_br_if(&f, yes, 10);
  nyr_opt_br(&f, 20);
  nyr_opt_label(&f, 10);
  int branch_zero = nyr_opt_const(&f, 0);
  store(&f, 0, branch_zero);
  nyr_opt_br(&f, 30);
  nyr_opt_label(&f, 20);
  int undef = load(&f, 0);
  store(&f, 0, undef);
  nyr_opt_br(&f, 30);
  nyr_opt_label(&f, 30);
  nyr_opt_ret(&f, load(&f, 0));

  bool ok = nyr_opt_verify(&f, "mem2reg-zero-dominance/before") &&
            nyr_opt_eval(&f, "mem2reg-zero-dominance/before") == 0 &&
            nyr_mem2reg(&f) &&
            nyr_opt_verify(&f, "mem2reg-zero-dominance/after") &&
            nyr_opt_eval(&f, "mem2reg-zero-dominance/after") == 0;
  for (size_t i = 0; i < f.len; ++i)
    if (f.data[i].op == NYIR_LOAD_LOCAL || f.data[i].op == NYIR_STORE_LOCAL)
      ok = false;
  if (!ok) {
    fprintf(stderr, "non-dominating mem2reg zero fallback\n");
    nyr_dump(stderr, &f, "mem2reg-zero-dominance-failure");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool check_address_taken_nested_join(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int zero = nyr_opt_const(&f, 0), one = nyr_opt_const(&f, 1),
      seven = nyr_opt_const(&f, 7);
  store(&f, 0, zero);
  int addr = f.next_value++;
  nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_ADDR_LOCAL,
                              .dst = addr,
                              .a = -1,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = 0});
  nyr_opt_br_if(&f, one, 10);
  nyr_opt_br(&f, 20);
  nyr_opt_label(&f, 10);
  nyr_opt_br_if(&f, one, 30);
  nyr_opt_br(&f, 20);
  nyr_opt_label(&f, 30);
  nyr_opt_emit_abc(&f, NYIR_STORE_I64, addr, -1, seven);
  nyr_opt_br(&f, 40);
  nyr_opt_label(&f, 20);
  nyr_opt_br(&f, 40);
  nyr_opt_label(&f, 40);
  nyr_opt_ret(&f, load(&f, 0));

  bool ok = nyr_opt_verify(&f, "mem2reg-address/before") &&
            nyr_opt_eval(&f, "mem2reg-address/before") == 7 &&
            nyr_mem2reg(&f) && nyr_opt_verify(&f, "mem2reg-address/after") &&
            nyr_opt_eval(&f, "mem2reg-address/after") == 7;
  bool kept_local_memory = false;
  for (size_t i = 0; i < f.len; ++i) {
    const nyr_inst_t *in = &f.data[i];
    if ((in->op == NYIR_LOAD_LOCAL || in->op == NYIR_STORE_LOCAL) &&
        in->imm == 0)
      kept_local_memory = true;
  }
  ok = ok && kept_local_memory;
  if (!ok) {
    fprintf(stderr, "address-taken nested join was not preserved\n");
    nyr_dump(stderr, &f, "mem2reg-address-failure");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool check_irreducible_join(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int zero = nyr_opt_const(&f, 0), one = nyr_opt_const(&f, 1);
  int nine = nyr_opt_const(&f, 9), eleven = nyr_opt_const(&f, 11);
  store(&f, 0, zero);
  nyr_opt_br_if(&f, one, 10);
  nyr_opt_br(&f, 20);
  nyr_opt_label(&f, 10);
  nyr_opt_br_if(&f, one, 30);
  nyr_opt_br(&f, 20);
  nyr_opt_label(&f, 20);
  store(&f, 0, nine);
  nyr_opt_br_if(&f, zero, 30);
  nyr_opt_br(&f, 40);
  nyr_opt_label(&f, 30);
  store(&f, 0, eleven);
  nyr_opt_br_if(&f, zero, 20);
  nyr_opt_br(&f, 40);
  nyr_opt_label(&f, 40);
  nyr_opt_ret(&f, load(&f, 0));

  bool ok = nyr_opt_verify(&f, "mem2reg-irreducible/before") &&
            nyr_opt_eval(&f, "mem2reg-irreducible/before") == 11 &&
            nyr_mem2reg(&f) &&
            nyr_opt_verify(&f, "mem2reg-irreducible/after") &&
            nyr_opt_eval(&f, "mem2reg-irreducible/after") == 11;
  if (!ok) {
    fprintf(stderr, "irreducible nested join changed behavior\n");
    nyr_dump(stderr, &f, "mem2reg-irreducible-failure");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool check_uninitialized_and_dead_locals(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int value = nyr_opt_const(&f, 73);
  store(&f, 0, value); /* No read: the definition is dead. */
  int result = load(&f, 1); /* Uninitialized locals have typed zero values. */
  nyr_opt_ret(&f, result);
  bool ok = nyr_opt_verify(&f, "mem2reg-dead/before") &&
            nyr_opt_eval(&f, "mem2reg-dead/before") == 0 &&
            nyr_mem2reg(&f) &&
            nyr_opt_verify(&f, "mem2reg-dead/after") &&
            nyr_opt_eval(&f, "mem2reg-dead/after") == 0;
  for (size_t i = 0; i < f.len; ++i)
    if (f.data[i].op == NYIR_LOAD_LOCAL || f.data[i].op == NYIR_STORE_LOCAL)
      ok = false;
  if (!ok) {
    fprintf(stderr, "uninitialized/dead scalar locals were not promoted\n");
    nyr_dump(stderr, &f, "mem2reg-dead-failure");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool check_unreachable_local_cleanup(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int zero = nyr_opt_const(&f, 0), nine = nyr_opt_const(&f, 9);
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 20); /* Dead tail, unreachable from entry. */
  store(&f, 0, nine);
  nyr_opt_ret(&f, load(&f, 0));
  nyr_opt_label(&f, 10);
  nyr_opt_ret(&f, zero);
  bool ok = nyr_opt_verify(&f, "mem2reg-unreachable/before") &&
            nyr_opt_eval(&f, "mem2reg-unreachable/before") == 0 &&
            nyr_mem2reg(&f) &&
            nyr_opt_verify(&f, "mem2reg-unreachable/after") &&
            nyr_opt_eval(&f, "mem2reg-unreachable/after") == 0;
  for (size_t i = 0; i < f.len; ++i)
    if (f.data[i].op == NYIR_LOAD_LOCAL || f.data[i].op == NYIR_STORE_LOCAL)
      ok = false;
  if (!ok) {
    fprintf(stderr, "unreachable local state survived promotion\n");
    nyr_dump(stderr, &f, "mem2reg-unreachable-failure");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool check_phi_free_promotion(bool take_branch) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int choice = nyr_opt_const(&f, take_branch);
  int fixed = nyr_opt_const(&f, 12);
  int one = nyr_opt_const(&f, 1);
  int two = nyr_opt_const(&f, 2);
  store(&f, 0, fixed);
  store(&f, 1, one);
  nyr_opt_br_if(&f, choice, 10);
  nyr_opt_br(&f, 20);
  nyr_opt_label(&f, 10);
  store(&f, 1, two);
  nyr_opt_br(&f, 20);
  nyr_opt_label(&f, 20);
  int a = load(&f, 0);
  int b = load(&f, 1);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, a, b));

  nyr_set_mem2reg_phi_enabled(false);
  bool ok = nyr_mem2reg(&f);
  nyr_set_mem2reg_phi_enabled(true);
  ok = ok && nyr_opt_verify(&f, "mem2reg-phi-free") &&
       nyr_opt_eval(&f, "mem2reg-phi-free") == (take_branch ? 14 : 13);
  bool kept_join_load = false;
  for (size_t i = 0; i < f.len; ++i) {
    const nyr_inst_t *in = &f.data[i];
    if (in->op == NYIR_PHI ||
        ((in->op == NYIR_LOAD_LOCAL || in->op == NYIR_STORE_LOCAL) &&
         in->imm == 0))
      ok = false;
    if (in->op == NYIR_LOAD_LOCAL && in->imm == 1)
      kept_join_load = true;
  }
  nyr_ir_func_free(&f);
  return ok && kept_join_load;
}

/*
 * Many live locals at the same join exercise the batched PHI splice.
 */
static bool check_wide_join(void) {
  enum { N = 128 };
  nyr_func_t f;
  nyr_opt_begin(&f);
  f.param_count = 1;
  f.param_types = malloc(sizeof(*f.param_types));
  if (!f.param_types) return false;
  f.param_types[0] = NYIR_PARAM_I64;
  int cond = load(&f, 0), zero = nyr_opt_const(&f, 0);
  nyr_opt_br_if(&f, cond, 10);
  nyr_opt_br(&f, 20);
  for (int branch = 0; branch < 2; ++branch) {
    nyr_opt_label(&f, branch ? 20 : 10);
    for (int l = 1; l <= N; ++l)
      store(&f, l, nyr_opt_const(&f, branch ? -l : l * 3));
    nyr_opt_br(&f, 30);
  }
  nyr_opt_label(&f, 30);
  int sum = zero;
  for (int l = 1; l <= N; ++l)
    sum = nyr_opt_binop(&f, NYIR_ADD_I64, sum, load(&f, l));
  nyr_opt_ret(&f, sum);
  bool ok = nyr_opt_verify(&f, "wide-join/before");
  for (int phase = 0; ok && phase < 2; ++phase) {
    if (phase)
      ok = nyr_mem2reg(&f) && nyr_opt_verify(&f, "wide-join/after");
    for (int x = 0; ok && x < 2; ++x) {
      int64_t locals[N + 1] = {0}, out = 0;
      locals[0] = x;
      ok = nyr_opt_eval_locals(&f, "wide-join", locals, N + 1, &out) &&
           out == (int64_t)(x ? 3 : -1) * N * (N + 1) / 2;
    }
  }
  size_t phis = 0;
  for (size_t j = 0; j < f.len; ++j) {
    phis += f.data[j].op == NYIR_PHI;
    if (f.data[j].op == NYIR_STORE_LOCAL ||
        (f.data[j].op == NYIR_LOAD_LOCAL && f.data[j].imm != 0))
      ok = false;
  }
  ok = ok && phis == N;
  if (!ok) fprintf(stderr, "wide-join: expected %d PHIs, got %zu\n", N, phis);
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  if (!check_wide_join()) return 1;
  nyr_func_t no_locals;
  nyr_opt_begin(&no_locals);
  nyr_opt_ret(&no_locals, nyr_opt_const(&no_locals, 5));
  uint64_t untouched = nyr_debug_fingerprint(&no_locals);
  if (!nyr_mem2reg(&no_locals) ||
      nyr_debug_fingerprint(&no_locals) != untouched ||
      !nyr_opt_verify(&no_locals, "mem2reg-no-locals"))
    return 1;
  nyr_ir_func_free(&no_locals);
  /*
   * Default promotion must already handle loop locals in nested CFGs.
   */
  if (!check_loop(0) || !check_loop(1) || !check_loop(3) || !check_loop(6) ||
      !check_non_dominating_zero_fallback() ||
      !check_address_taken_nested_join() || !check_irreducible_join() ||
      !check_uninitialized_and_dead_locals() ||
      !check_unreachable_local_cleanup() ||
      !check_phi_free_promotion(false) || !check_phi_free_promotion(true))
    return 1;
  nyr_func_t f;
  nyr_opt_begin(&f);
  int yes = nyr_opt_const(&f, 1);
  int answer = nyr_opt_const(&f, 42);
  nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_STORE_LOCAL,
                              .dst = -1,
                              .a = answer,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = 0});
  nyr_opt_br_if(&f, yes, 10);
  nyr_opt_br(&f, 30);
  nyr_opt_label(&f, 10);
  nyr_opt_br_if(&f, yes, 20);
  nyr_opt_br(&f, 30);
  nyr_opt_label(&f, 20);
  nyr_opt_br(&f, 30);
  nyr_opt_label(&f, 30);
  int loaded = f.next_value++;
  nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_LOAD_LOCAL,
                              .dst = loaded,
                              .a = -1,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = 0});
  nyr_opt_ret(&f, loaded);
  if (!nyr_opt_verify(&f, "mem2reg-gate/before"))
    return 1;
  if (!nyr_mem2reg(&f) || !nyr_opt_verify(&f, "mem2reg-nested/after") ||
      nyr_opt_eval(&f, "mem2reg-nested") != 42)
    return 1;
  for (size_t i = 0; i < f.len; ++i)
    if (f.data[i].op == NYIR_LOAD_LOCAL || f.data[i].op == NYIR_STORE_LOCAL)
      return 1;
  uint64_t promoted = nyr_debug_fingerprint(&f);
  for (int i = 0; i < 3; ++i)
    if (!nyr_mem2reg(&f) || !nyr_opt_verify(&f, "mem2reg-nested/repeated") ||
        nyr_debug_fingerprint(&f) != promoted ||
        nyr_opt_eval(&f, "mem2reg-nested") != 42)
      return 1;
  nyr_ir_func_free(&f);
  return 0;
}
