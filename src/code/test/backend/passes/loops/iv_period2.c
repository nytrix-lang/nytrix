/*
 * Closed-form reduction for an even counted loop alternating by IV parity.
 */
#include "opt.h"

bool nyr_iv_elim(nyr_func_t *f);

static size_t count_op(const nyr_func_t *f, nyr_op_t op) {
  size_t n = 0;
  for (size_t i = 0; i < f->len; ++i)
    n += f->data[i].op == op;
  return n;
}

static bool build_periodic_sum(nyr_func_t *f, int64_t trips, int64_t step,
                               int64_t offset, bool inverted_guard) {
  nyr_opt_begin(f);
  int trip_limit = nyr_opt_const(f, trips * step);
  int zero = nyr_opt_const(f, 0);
  int mask = nyr_opt_const(f, 1);
  int offset_value = nyr_opt_const(f, offset);
  int when_odd = nyr_opt_const(f, 100);
  int when_even = nyr_opt_const(f, 198);
  nyr_opt_br(f, 10);
  nyr_opt_label(f, 10);
  int iv = f->next_value;
  nyr_opt_phi(f, -1, zero, 11, zero);
  int accumulator = f->next_value;
  nyr_opt_phi(f, -1, zero, 11, zero);
  int source_guard = nyr_opt_cmp(f, iv, trip_limit, NYIR_CMP_LT);
  /*
   * Exercise the front-end form cmp(i, bound) != 0 used by counted loops.
   */
  int keep_going = nyr_opt_cmp(f, source_guard, zero,
                               inverted_guard ? NYIR_CMP_EQ : NYIR_CMP_NE);
  nyr_opt_br_if(f, keep_going, inverted_guard ? 12 : 11);
  nyr_opt_br(f, inverted_guard ? 11 : 12);
  nyr_opt_label(f, 11);
  int sum = nyr_opt_binop(f, NYIR_ADD_I64, iv, offset_value);
  int parity = nyr_opt_binop(f, NYIR_AND_I64, sum, mask);
  int is_odd = nyr_opt_cmp(f, parity, zero, NYIR_CMP_NE);
  int selected =
      nyr_opt_emit_abc(f, NYIR_SELECT_I64, is_odd, when_odd, when_even);
  int next_accumulator = nyr_opt_binop(f, NYIR_ADD_I64, accumulator, selected);
  int step_value = nyr_opt_const(f, step);
  int next_iv = nyr_opt_binop(f, NYIR_ADD_I64, iv, step_value);
  nyr_opt_br(f, 10);
  nyr_opt_label(f, 12);
  nyr_opt_ret(f, accumulator);

  /*
   * Patch both header PHIs to use their actual latch-produced SSA values.
   */
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_PHI || in->phi_incoming_len != 2)
      continue;
    if (in->dst == iv)
      in->phi_incoming[1].value = next_iv;
    else if (in->dst == accumulator)
      in->phi_incoming[1].value = next_accumulator;
  }
  return nyr_opt_verify(f, "iv-period2/before");
}

static bool build_periodic_sum_with_early_exit(nyr_func_t *f) {
  nyr_opt_begin(f);
  int trip_limit = nyr_opt_const(f, 6);
  int zero = nyr_opt_const(f, 0);
  int mask = nyr_opt_const(f, 1);
  int stop_at = nyr_opt_const(f, 2);
  int when_odd = nyr_opt_const(f, 100);
  int when_even = nyr_opt_const(f, 198);
  nyr_opt_br(f, 10);
  nyr_opt_label(f, 10);
  int iv = f->next_value;
  nyr_opt_phi(f, -1, zero, 14, zero);
  int accumulator = f->next_value;
  nyr_opt_phi(f, -1, zero, 14, zero);
  int keep_going = nyr_opt_cmp(f, iv, trip_limit, NYIR_CMP_LT);
  nyr_opt_br_if(f, keep_going, 11);
  nyr_opt_br(f, 12);
  nyr_opt_label(f, 11);
  int should_stop = nyr_opt_cmp(f, iv, stop_at, NYIR_CMP_EQ);
  nyr_opt_br_if(f, should_stop, 13);
  nyr_opt_label(f, 14);
  int parity = nyr_opt_binop(f, NYIR_AND_I64, iv, mask);
  int is_odd = nyr_opt_cmp(f, parity, zero, NYIR_CMP_NE);
  int selected =
      nyr_opt_emit_abc(f, NYIR_SELECT_I64, is_odd, when_odd, when_even);
  int next_accumulator = nyr_opt_binop(f, NYIR_ADD_I64, accumulator, selected);
  int one = nyr_opt_const(f, 1);
  int next_iv = nyr_opt_binop(f, NYIR_ADD_I64, iv, one);
  nyr_opt_br(f, 10);
  nyr_opt_label(f, 12);
  nyr_opt_ret(f, accumulator);
  nyr_opt_label(f, 13);
  nyr_opt_ret(f, accumulator);

  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_PHI || in->phi_incoming_len != 2)
      continue;
    if (in->dst == iv)
      in->phi_incoming[1].value = next_iv;
    else if (in->dst == accumulator)
      in->phi_incoming[1].value = next_accumulator;
  }
  return nyr_opt_verify(f, "iv-period2/early-exit-before");
}

static int append_shift_strength_loop(nyr_func_t *f, int64_t preheader) {
  int64_t header = preheader + 1;
  int64_t latch = preheader + 2;
  int64_t exit = preheader + 3;
  nyr_opt_br(f, preheader);
  nyr_opt_label(f, preheader);
  int zero = nyr_opt_const(f, 0);
  int one = nyr_opt_const(f, 1);
  int bound = nyr_opt_const(f, 5);
  int shift = nyr_opt_const(f, 3);
  nyr_opt_br(f, header);
  nyr_opt_label(f, header);
  size_t iv_at = f->len;
  int iv = f->next_value;
  nyr_opt_phi(f, preheader, zero, latch, zero);
  size_t sum_at = f->len;
  int sum = f->next_value;
  nyr_opt_phi(f, preheader, zero, latch, zero);
  int keep_going = nyr_opt_cmp(f, iv, bound, NYIR_CMP_LT);
  nyr_opt_br_if(f, keep_going, latch);
  nyr_opt_br(f, exit);
  nyr_opt_label(f, latch);
  int scaled = nyr_opt_binop(f, NYIR_SHL_I64, iv, shift);
  int next_sum = nyr_opt_binop(f, NYIR_ADD_I64, sum, scaled);
  int next_iv = nyr_opt_binop(f, NYIR_ADD_I64, iv, one);
  nyr_opt_br(f, header);
  f->data[iv_at].phi_incoming[1].value = next_iv;
  f->data[sum_at].phi_incoming[1].value = next_sum;
  nyr_opt_label(f, exit);
  return sum;
}

static bool run_shift_strength_case(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int first = append_shift_strength_loop(&f, 10);
  int second = append_shift_strength_loop(&f, 20);
  nyr_opt_ret(&f, nyr_opt_binop(&f, NYIR_ADD_I64, first, second));

  bool ok = nyr_opt_verify(&f, "iv-shift-strength/before");
  int64_t before = ok ? nyr_opt_eval(&f, "iv-shift-strength/before") : 0;
  ok = ok && before == 160 && nyr_iv_elim(&f) &&
       nyr_opt_verify(&f, "iv-shift-strength/after") &&
       nyr_opt_eval(&f, "iv-shift-strength/after") == before &&
       count_op(&f, NYIR_SHL_I64) == 0;
  if (!ok)
    nyr_dump(stderr, &f, "iv-shift-strength/failed");
  else
    puts("[iv-shift-strength] both rewrites preserve the result");
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_case(const char *name, int64_t trips, int64_t step,
                     int64_t offset, int64_t expected, bool should_fold,
                     bool inverted_guard) {
  nyr_func_t f;
  if (!build_periodic_sum(&f, trips, step, offset, inverted_guard)) {
    nyr_ir_func_free(&f);
    return false;
  }
  int64_t before = nyr_opt_eval(&f, name);
  bool ok = before == expected && nyr_iv_elim(&f) && nyr_opt_verify(&f, name) &&
            nyr_opt_eval(&f, name) == before;
  if (should_fold)
    ok = ok && count_op(&f, NYIR_BR_IF) == 0;
  else
    ok = ok && count_op(&f, NYIR_BR_IF) == 1;
  if (!ok) {
    fprintf(stderr, "[%s] unexpected periodic reduction result\n", name);
    nyr_dump(stderr, &f, name);
  } else {
    printf("[%s] ok result=%lld folded=%s\n", name, (long long)before,
           should_fold ? "yes" : "no");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_early_exit_case(void) {
  nyr_func_t f;
  if (!build_periodic_sum_with_early_exit(&f)) {
    nyr_ir_func_free(&f);
    return false;
  }
  int64_t before = nyr_opt_eval(&f, "iv-period2/early-exit-before");
  bool ok = before == 298 && nyr_iv_elim(&f) &&
            nyr_opt_verify(&f, "iv-period2/early-exit-after") &&
            nyr_opt_eval(&f, "iv-period2/early-exit-after") == before &&
            count_op(&f, NYIR_BR_IF) == 2;
  if (!ok)
    fprintf(stderr,
            "[iv-period2/early-exit] closed form changed loop result\n");
  else
    printf("[iv-period2/early-exit] ok result=%lld folded=no\n",
           (long long)before);
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_runtime_triangular_cases(void) {
  const int64_t bounds[] = {-7,       0, 1, 2, 99, 100, 101, 104, INT64_MAX - 1,
                            INT64_MAX};
  for (size_t k = 0; k < sizeof(bounds) / sizeof(bounds[0]); ++k) {
    nyr_func_t f;
    nyr_opt_begin(&f);
    int bound_constant = nyr_opt_const(&f, bounds[k]);
    nyr_opt_emit_imm(&f, NYIR_STORE_LOCAL, 0);
    f.data[f.len - 1].a = bound_constant;
    int bound = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
    int zero = nyr_opt_const(&f, 0);
    int one = nyr_opt_const(&f, 1);
    nyr_opt_br(&f, 10);
    nyr_opt_label(&f, 10);
    size_t iv_at = f.len;
    int iv = f.next_value;
    nyr_opt_phi(&f, -1, zero, 11, zero);
    size_t sum_at = f.len;
    int sum = f.next_value;
    nyr_opt_phi(&f, -1, zero, 11, zero);
    int condition = nyr_opt_cmp(&f, iv, bound, NYIR_CMP_LT);
    nyr_opt_br_if(&f, condition, 11);
    nyr_opt_br(&f, 12);
    nyr_opt_label(&f, 11);
    int next_sum = nyr_opt_binop(&f, NYIR_ADD_I64, sum, iv);
    int next_iv = nyr_opt_binop(&f, NYIR_ADD_I64, iv, one);
    nyr_opt_br(&f, 10);
    f.data[iv_at].phi_incoming[1].value = next_iv;
    f.data[sum_at].phi_incoming[1].value = next_sum;
    nyr_opt_label(&f, 12);
    nyr_opt_ret(&f, sum);
    uint64_t trips = bounds[k] > 0 ? (uint64_t)bounds[k] : 0;
    uint64_t expected =
        (uint64_t)((unsigned __int128)trips * (trips ? trips - 1 : 0) / 2);
    bool ok =
        nyr_opt_verify(&f, "iv-runtime-triangular/before") && nyr_iv_elim(&f) &&
        nyr_opt_verify(&f, "iv-runtime-triangular/after") &&
        count_op(&f, NYIR_BR_IF) == 0 && count_op(&f, NYIR_MUL_I64) == 3 &&
        count_op(&f, NYIR_SAR_I64) == 1 &&
        (uint64_t)nyr_opt_eval(&f, "iv-runtime-triangular") == expected;
    if (!ok)
      nyr_dump(stderr, &f, "iv-runtime-triangular/failed");
    nyr_ir_func_free(&f);
    if (!ok)
      return false;
  }
  puts("[iv-runtime-triangular] zero, parity, and wrapping limits pass");
  return true;
}

/*
 * Exercise non-power-of-two periods, nonzero initial sums, runtime-affine
 * terms, wraparound, and the conservative fallback for non-affine terms,
 * unknown seeds, extra live-outs and a non-repeating state.
 */
static bool run_state_cycle_case(const char *name, int64_t trips,
                                 int64_t period, int64_t input,
                                 bool symbolic, bool nonlinear,
                                 bool dynamic_seed, bool liveout,
                                 bool no_cycle, bool should_fold) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int limit = nyr_opt_const(&f, trips);
  int zero = nyr_opt_const(&f, 0);
  int one = nyr_opt_const(&f, 1);
  int three = nyr_opt_const(&f, 3);
  int mod = nyr_opt_const(&f, period);
  int seed = nyr_opt_const(&f, 2);
  int initial = nyr_opt_const(&f, INT64_MAX - 10);
  int x = nyr_opt_const(&f, input);
  nyr_opt_emit_imm(&f, NYIR_STORE_LOCAL, 0);
  f.data[f.len - 1].a = x;
  x = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 10);
  size_t iv_at = f.len;
  int iv = f.next_value;
  nyr_opt_phi(&f, -1, zero, 11, zero);
  size_t sum_at = f.len;
  int sum = f.next_value;
  nyr_opt_phi(&f, -1, initial, 11, initial);
  size_t state_at = f.len;
  int state = f.next_value;
  nyr_opt_phi(&f, -1, dynamic_seed ? x : seed, 11, seed);
  int condition = nyr_opt_cmp(&f, iv, limit, NYIR_CMP_LT);
  nyr_opt_br_if(&f, condition, 11);
  nyr_opt_br(&f, 12);
  nyr_opt_label(&f, 11);
  int term = nyr_opt_binop(&f, NYIR_MUL_I64, state, state);
  if (symbolic) {
    int factor = nonlinear ? nyr_opt_binop(&f, NYIR_MUL_I64, x, x) : x;
    int scaled = nyr_opt_binop(&f, NYIR_MUL_I64, state, factor);
    term = nyr_opt_binop(&f, NYIR_ADD_I64, term, scaled);
  }
  term = nyr_opt_binop(&f, NYIR_ADD_I64, term, three);
  int next_sum = nyr_opt_binop(&f, NYIR_ADD_I64, sum, term);
  int next_iv = nyr_opt_binop(&f, NYIR_ADD_I64, iv, one);
  int next_state = nyr_opt_binop(&f, NYIR_ADD_I64, state, three);
  if (!no_cycle) {
    int wrap = nyr_opt_binop(&f, NYIR_SUB_I64, next_state, mod);
    int overflow = nyr_opt_cmp(&f, next_state, mod, NYIR_CMP_GE);
    next_state = nyr_opt_emit_abc(&f, NYIR_SELECT_I64, overflow, wrap, next_state);
  }
  nyr_opt_br(&f, 10);
  f.data[iv_at].phi_incoming[1].value = next_iv;
  f.data[sum_at].phi_incoming[1].value = next_sum;
  f.data[state_at].phi_incoming[1].value = next_state;
  nyr_opt_label(&f, 12);
  nyr_opt_ret(&f, liveout ? nyr_opt_binop(&f, NYIR_ADD_I64, sum, state) : sum);

  uint64_t expected = (uint64_t)(INT64_MAX - 10);
  int64_t current = dynamic_seed ? input : 2;
  for (int64_t j = 0; j < trips; ++j) {
    expected += (uint64_t)current * (uint64_t)current + 3;
    if (symbolic)
      expected += (uint64_t)current * (uint64_t)input *
                  (nonlinear ? (uint64_t)input : 1);
    current += 3;
    if (!no_cycle && current >= period)
      current -= period;
  }
  if (liveout)
    expected += (uint64_t)current;
  int64_t locals[8] = {0}, before = 0, after = 0;
  char err[256] = {0};
  size_t budget = (size_t)trips * 32 + 100;
  bool ok = nyr_opt_verify(&f, name) &&
            nyr_opt_eval_outcome(&f, locals, 8, budget, &before, err, sizeof(err)) &&
            (uint64_t)before == expected && nyr_iv_elim(&f) &&
            nyr_opt_verify(&f, name) &&
            nyr_opt_eval_outcome(&f, locals, 8, budget, &after, err, sizeof(err)) &&
            (uint64_t)after == expected &&
            count_op(&f, NYIR_BR_IF) == (should_fold ? 0u : 1u);
  if (!ok) {
    fprintf(stderr, "[%s] before=%lld after=%lld expected=%lld %s\n",
            name, (long long)before, (long long)after, (long long)expected, err);
    nyr_dump(stderr, &f, name);
  } else {
    printf("[%s] ok folded=%s\n", name, should_fold ? "yes" : "no");
  }
  nyr_ir_func_free(&f);
  return ok;
}

static bool run_state_cycles(void) {
  return run_state_cycle_case("iv-cycle/exact", 98, 7, 0, false, false,
                              false, false, false, true) &&
         run_state_cycle_case("iv-cycle/remainder", 103, 7, 0, false, false,
                              false, false, false, true) &&
         run_state_cycle_case("iv-cycle/runtime-affine-negative", 103, 7, -13,
                              true, false, false, false, false, true) &&
         run_state_cycle_case("iv-cycle/runtime-affine-wrap", 103, 7, INT64_MAX,
                              true, false, false, false, false, true) &&
         run_state_cycle_case("iv-cycle/nonlinear-input", 103, 7, 13, true,
                              true, false, false, false, false) &&
         run_state_cycle_case("iv-cycle/dynamic-seed", 103, 7, 2, false,
                              false, true, false, false, false) &&
         run_state_cycle_case("iv-cycle/state-liveout", 103, 7, 0, false,
                              false, false, true, false, false) &&
         run_state_cycle_case("iv-cycle/no-cycle", 103, 7, 0, false, false,
                              false, false, true, false) &&
         run_state_cycle_case("iv-cycle/period-budget", 5000, 4099, 0, false,
                              false, false, false, false, false);
}

/*
 * A coupled state machine has a non-periodic prefix and a partial final
 * cycle. A state live-out must still prevent whole-loop elimination.
 */
static bool run_coupled_cycle(bool liveout) {
  nyr_func_t f; nyr_opt_begin(&f);
  int zero=nyr_opt_const(&f,0), one=nyr_opt_const(&f,1);
  int four=nyr_opt_const(&f,4), mask=nyr_opt_const(&f,3);
  int limit=nyr_opt_const(&f,103), sa=nyr_opt_const(&f,17), sb=nyr_opt_const(&f,9);
  nyr_opt_label(&f,1); nyr_opt_br(&f,10); nyr_opt_label(&f,10);
  size_t ip=f.len; int i=f.next_value; nyr_opt_phi(&f,1,zero,11,zero);
  size_t ap=f.len; int a=f.next_value; nyr_opt_phi(&f,1,sa,11,sa);
  size_t bp=f.len; int b=f.next_value; nyr_opt_phi(&f,1,sb,11,sb);
  size_t sp=f.len; int sum=f.next_value; nyr_opt_phi(&f,1,zero,11,zero);
  nyr_opt_br_if(&f,nyr_opt_cmp(&f,i,limit,NYIR_CMP_LT),11); nyr_opt_br(&f,12);
  nyr_opt_label(&f,11);
  int term=nyr_opt_binop(&f,NYIR_ADD_I64,nyr_opt_binop(&f,NYIR_MUL_I64,a,four),b);
  int accum=nyr_opt_binop(&f,NYIR_ADD_I64,sum,term);
  accum=nyr_opt_binop(&f,NYIR_ADD_I64,accum,one);
  int an=nyr_opt_binop(&f,NYIR_AND_I64,nyr_opt_binop(&f,NYIR_ADD_I64,a,one),mask);
  int bn=nyr_opt_binop(&f,NYIR_AND_I64,a,mask);
  int in=nyr_opt_binop(&f,NYIR_ADD_I64,i,one); nyr_opt_br(&f,10);
  f.data[ip].phi_incoming[1].value=in; f.data[ap].phi_incoming[1].value=an;
  f.data[bp].phi_incoming[1].value=bn; f.data[sp].phi_incoming[1].value=accum;
  nyr_opt_label(&f,12); nyr_opt_ret(&f,liveout ? nyr_opt_binop(&f,NYIR_ADD_I64,sum,a) : sum);
  int64_t locals[8]={0}, before=0, after=0; char err[256]={0};
  bool ok=nyr_opt_verify(&f,"coupled/before") &&
    nyr_opt_eval_outcome(&f,locals,8,5000,&before,err,sizeof(err));
  ok=ok && nyr_iv_elim(&f) && nyr_opt_verify(&f,"coupled/after") &&
     nyr_opt_eval_outcome(&f,locals,8,5000,&after,err,sizeof(err)) &&
     after==before && count_op(&f,NYIR_BR_IF)==(liveout ? 1u : 0u);
  if (!ok) nyr_dump(stderr,&f,"coupled/failed");
  nyr_ir_func_free(&f); return ok;
}

static bool run_pointer_latch_offset_case(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  f.param_count = 1;
  f.param_types = malloc(sizeof(*f.param_types));
  if (!f.param_types)
    return false;
  f.param_types[0] = NYIR_PARAM_I64;
  int base = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_POINTER;
  int zero = nyr_opt_const(&f, 0);
  int stride = nyr_opt_const(&f, 8);
  int limit = nyr_opt_const(&f, 24);
  nyr_opt_label(&f, 1);
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 10);
  size_t phi = f.len;
  int offset = f.next_value;
  nyr_opt_phi(&f, 1, zero, 11, zero);
  int address = nyr_opt_binop(&f, NYIR_ADD_I64, base, offset);
  f.data[f.len - 1].scalar_class = NYIR_SCALAR_POINTER;
  /*
   * The latch update is also a byte offset used by the store and exit test.
   */
  int next = nyr_opt_binop(&f, NYIR_ADD_I64, offset, stride);
  nyr_opt_emit_abc(&f, NYIR_STORE_I64, address, -1, next);
  int done = nyr_opt_cmp(&f, next, limit, NYIR_CMP_GE);
  nyr_opt_br_if(&f, done, 12);
  nyr_opt_label(&f, 11);
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 12);
  nyr_opt_ret(&f, next);
  f.data[phi].phi_incoming[1].value = next;

  int64_t output[3] = {0};
  int64_t locals[] = {(int64_t)(uintptr_t)output};
  int64_t result = 0;
  bool ok = nyr_opt_verify(&f, "latch-offset-before") &&
            nyr_iv_elim(&f) &&
            nyr_opt_verify(&f, "latch-offset-after") &&
            nyr_opt_eval_locals(&f, "latch-offset", locals, 1, &result);
  ok = ok && result == 24 && output[0] == 8 && output[1] == 16 &&
       output[2] == 24;
  if (!ok)
    fprintf(stderr, "[latch-offset] result=%lld writes=%lld,%lld,%lld\n",
            (long long)result, (long long)output[0], (long long)output[1],
            (long long)output[2]);
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  return run_pointer_latch_offset_case() &&
         run_case("iv-period2/even-offset-even-trip", 6, 1, 0, 894, true,
                  false) &&
                 run_case("iv-period2/odd-offset-even-trip", 6, 1, 1, 894, true,
                          true) &&
                 run_case("iv-period2/odd-trip-rejected", 5, 1, 0, 794, false,
                          false) &&
                 run_case("iv-period2/even-step-rejected", 6, 2, 1, 600, false,
                          false) &&
                 run_early_exit_case() && run_shift_strength_case() &&
                 run_runtime_triangular_cases() && run_state_cycles() &&
                 run_coupled_cycle(false) && run_coupled_cycle(true)
             ? 0
             : 1;
}
