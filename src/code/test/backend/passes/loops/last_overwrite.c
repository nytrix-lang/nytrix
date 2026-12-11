/*
 * Loop optimizer tests for last-overwrite elimination and reduction cases.
 */
#include "code/backend/passes/util.h"
#include "opt.h"

extern bool nyr_loop_last_overwrite(nyr_func_t *f);

typedef enum {
  TEST_OVERWRITE,
  TEST_REDUCTION,
  TEST_TRAPPING,
  TEST_EARLY_EXIT,
} test_loop_kind_t;

static int load_local(nyr_func_t *f, int slot) {
  return nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, slot);
}

static void build_loop(nyr_func_t *f, int64_t trip, test_loop_kind_t kind,
                       bool fallthrough_preheader, bool variable_trip,
                       int64_t initial_iv, bool inclusive_condition) {
  nyr_opt_begin(f);
  nyr_opt_label(f, 1);
  int limit = variable_trip ? load_local(f, 1) : nyr_opt_const(f, trip);
  int zero_iv = nyr_opt_const(f, initial_iv);
  int zero_state = nyr_opt_const(f, 0);
  int one = nyr_opt_const(f, 1);
  int two = nyr_opt_const(f, 2);
  if (!fallthrough_preheader)
    nyr_opt_br(f, 10);

  nyr_opt_label(f, 10);
  size_t iv_phi_index = f->len;
  int iv = f->next_value;
  nyr_opt_phi(f, 1, zero_iv, 14, zero_iv);
  size_t state_phi_index = f->len;
  int state = f->next_value;
  nyr_opt_phi(f, 1, zero_state, 14, zero_state);
  int cond = nyr_opt_cmp(f, iv, limit,
                         inclusive_condition ? NYIR_CMP_LE : NYIR_CMP_LT);
  nyr_opt_br_if(f, cond, 11);
  nyr_opt_br(f, 20);

  int next_state = -1;
  nyr_opt_label(f, 11);
  if (kind == TEST_EARLY_EXIT) {
    int stop = load_local(f, 2);
    nyr_opt_br_if(f, stop, 30);
  }
  if (kind == TEST_OVERWRITE || kind == TEST_EARLY_EXIT) {
    int flag = load_local(f, 0);
    nyr_opt_br_if(f, flag, 12);
    nyr_opt_br(f, 13);
    nyr_opt_label(f, 12);
    int plus = nyr_opt_binop(f, NYIR_ADD_I64, iv, one);
    nyr_opt_br(f, 14);
    nyr_opt_label(f, 13);
    int times = nyr_opt_binop(f, NYIR_MUL_I64, iv, two);
    nyr_opt_br(f, 14);
    nyr_opt_label(f, 14);
    next_state = f->next_value;
    nyr_opt_phi(f, 12, plus, 13, times);
  } else if (kind == TEST_REDUCTION) {
    next_state = nyr_opt_binop(f, NYIR_ADD_I64, state, iv);
    nyr_opt_br(f, 14);
    nyr_opt_label(f, 14);
  } else {
    next_state = nyr_opt_binop(f, NYIR_DIV_I64, one, iv);
    nyr_opt_br(f, 14);
    nyr_opt_label(f, 14);
  }
  int next_iv = nyr_opt_binop(f, NYIR_ADD_I64, iv, one);
  nyr_opt_br(f, 10);
  nyr_opt_label(f, 20);
  nyr_opt_ret(f, state);
  if (kind == TEST_EARLY_EXIT) {
    nyr_opt_label(f, 30);
    nyr_opt_ret(f, state);
  }
  f->data[iv_phi_index].phi_incoming[1].value = next_iv;
  f->data[state_phi_index].phi_incoming[1].value = next_state;
}

static bool evaluate(nyr_func_t *f, int64_t flag, bool *ok, int64_t *value,
                     size_t *comparisons) {
  int64_t locals[8] = {0};
  locals[0] = flag;
  locals[1] = 4;
  nyr_eval_result_t result = {0};
  char err[256] = {0};
  *ok = nyr_ir_eval(f, locals, 8, 500, &result, err, sizeof(err));
  if (*ok) {
    *value = result.result;
    if (comparisons)
      *comparisons = result.op_counts[NYIR_CMP_I64];
  }
  nyr_eval_result_free(&result);
  return true;
}

static bool check_overwrite(void) {
  for (int fallthrough = 0; fallthrough < 2; ++fallthrough) {
    nyr_func_t f;
    build_loop(&f, 4, TEST_OVERWRITE, fallthrough != 0, false, 0, false);
    if (!nyr_opt_verify(&f, "last-overwrite-before")) {
      nyr_ir_func_free(&f);
      return false;
    }
    int64_t before_true = 0, before_false = 0;
    bool eval_ok = false;
    evaluate(&f, 1, &eval_ok, &before_true, NULL);
    if (!eval_ok) {
      nyr_ir_func_free(&f);
      return false;
    }
    evaluate(&f, 0, &eval_ok, &before_false, NULL);
    if (!eval_ok || before_true != 4 || before_false != 6 ||
        !nyr_loop_last_overwrite(&f) ||
        !nyr_opt_verify(&f, "last-overwrite-after")) {
      nyr_ir_func_free(&f);
      return false;
    }
    int64_t after_true = 0, after_false = 0;
    size_t comparisons = 0;
    evaluate(&f, 1, &eval_ok, &after_true, &comparisons);
    if (!eval_ok || after_true != before_true || comparisons != 0) {
      fprintf(stderr,
              "[last-overwrite] fallthrough=%d flag=true result=%lld "
              "comparisons=%zu\n",
              fallthrough, (long long)after_true, comparisons);
      nyr_ir_func_free(&f);
      return false;
    }
    evaluate(&f, 0, &eval_ok, &after_false, NULL);
    bool pass = eval_ok && after_false == before_false;
    nyr_ir_func_free(&f);
    if (!pass) {
      fprintf(stderr, "[last-overwrite] fallthrough=%d flag=false mismatch\n",
              fallthrough);
      return false;
    }
  }
  printf("[last-overwrite] ok explicit/fallthrough preheaders outputs=4,6 "
         "comparisons=0\n");
  return true;
}

static bool check_unchanged(test_loop_kind_t kind, int64_t trip,
                            const char *tag, int64_t expected,
                            bool expect_trap) {
  nyr_func_t f;
  build_loop(&f, trip, kind, false, false, 0, false);
  if (!nyr_opt_verify(&f, tag)) {
    nyr_ir_func_free(&f);
    return false;
  }
  uint64_t before = nyr_debug_fingerprint(&f);
  int64_t result = 0;
  bool eval_ok = false;
  evaluate(&f, 0, &eval_ok, &result, NULL);
  bool before_matches = expect_trap ? !eval_ok : eval_ok && result == expected;
  bool pass_ok = nyr_loop_last_overwrite(&f) && nyr_opt_verify(&f, tag);
  uint64_t after = nyr_debug_fingerprint(&f);
  evaluate(&f, 0, &eval_ok, &result, NULL);
  bool after_matches = expect_trap ? !eval_ok : eval_ok && result == expected;
  bool pass = before_matches && pass_ok && after_matches && before == after;
  if (!pass)
    fprintf(stderr, "[%s] unsafe transform or behavior change\n", tag);
  else
    printf("[%s] unchanged and verified\n", tag);
  nyr_ir_func_free(&f);
  return pass;
}

static bool check_rejected_candidate(test_loop_kind_t kind, int64_t trip,
                                     bool variable_trip, int64_t initial_iv,
                                     bool inclusive_condition,
                                     const char *tag) {
  nyr_func_t f;
  build_loop(&f, trip, kind, false, variable_trip, initial_iv,
             inclusive_condition);
  if (!nyr_opt_verify(&f, tag)) {
    nyr_ir_func_free(&f);
    return false;
  }
  uint64_t before = nyr_debug_fingerprint(&f);
  if (!nyr_loop_last_overwrite(&f) || !nyr_opt_verify(&f, tag)) {
    nyr_ir_func_free(&f);
    return false;
  }
  uint64_t after = nyr_debug_fingerprint(&f);
  bool unchanged = before == after;
  if (!unchanged)
    fprintf(stderr, "[%s] unsupported loop was rewritten\n", tag);
  else
    printf("[%s] rejected without changing IR\n", tag);
  nyr_ir_func_free(&f);
  return unchanged;
}

/*
 * One sweep is sufficient only for a write-only, outer-invariant footprint.
 */
static bool check_private_sweep(int kind) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  nyr_opt_label(&f, 1);
  nyr_inst_t alloc = nyr_opt_inst(NYIR_ALLOCA);
  alloc.imm = 128;
  alloc.scalar_class = NYIR_SCALAR_POINTER;
  int base = nyr_ir_emit(&f, alloc);
  int zero = nyr_opt_const(&f, 0), one = nyr_opt_const(&f, 1);
  int outer_limit = nyr_opt_const(&f, 8), inner_limit = nyr_opt_const(&f, 8);
  int shift = nyr_opt_const(&f, 3);
  nyr_inst_t store = nyr_opt_inst(NYIR_STORE_I64);
  store.a = base;
  store.c = zero;
  store.scalar_class = NYIR_SCALAR_I64_RAW;
  nyr_ir_emit(&f, store);
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 10);
  size_t outer_phi = f.len;
  int i = f.next_value;
  nyr_opt_phi(&f, 1, zero, 20, zero);
  nyr_opt_br_if(&f, nyr_opt_cmp(&f, i, outer_limit, NYIR_CMP_LT), 11);
  nyr_opt_br(&f, 30);
  nyr_opt_label(&f, 11);
  nyr_opt_br(&f, 12);
  nyr_opt_label(&f, 12);
  size_t inner_phi = f.len;
  int j = f.next_value;
  nyr_opt_phi(&f, 11, zero, 13, zero);
  nyr_opt_br_if(&f, nyr_opt_cmp(&f, j, inner_limit, NYIR_CMP_LT), 13);
  nyr_opt_br(&f, 20);
  nyr_opt_label(&f, 13);
  int index = kind >= 4 ? zero : kind == 2 ? nyr_opt_binop(&f, NYIR_ADD_I64, i, j) : j;
  int off = nyr_opt_binop(&f, NYIR_SHL_I64, index, shift);
  int addr = nyr_opt_binop(&f, NYIR_ADD_I64, base, off);
  int val = kind == 6 ? nyr_opt_binop(&f, NYIR_MUL_I64, j, outer_limit) :
            kind == 4 ? nyr_opt_binop(&f, NYIR_ADD_I64, j, one) :
                        nyr_opt_binop(&f, NYIR_ADD_I64, i, j);
  if (kind == 6) f.data[f.len-1].scalar_class = NYIR_SCALAR_I64_RAW;
  nyr_inst_t load = nyr_opt_inst(NYIR_LOAD_I64);
  load.a = base;
  load.scalar_class = NYIR_SCALAR_I64_RAW;
  if (kind == 1 || kind >= 4) {
    if (kind >= 4) {
      int offset2 = nyr_opt_binop(&f, NYIR_SHL_I64, index, shift);
      load.a = nyr_opt_binop(&f, NYIR_ADD_I64, base, offset2);
    }
    int prev = nyr_ir_emit(&f, load);
    val = nyr_opt_binop(&f, NYIR_ADD_I64, val, prev);
    f.data[f.len-1].scalar_class = NYIR_SCALAR_I64_RAW;
  }
  store.a = addr;
  store.c = val;
  if (kind == 3)
    store.flags = NYIR_INST_F_MEM_VOLATILE;
  nyr_ir_emit(&f, store);
  int jnext = nyr_opt_binop(&f, NYIR_ADD_I64, j, one);
  nyr_opt_br(&f, 12);
  nyr_opt_label(&f, 20);
  int inext = nyr_opt_binop(&f, NYIR_ADD_I64, i, one);
  nyr_opt_br(&f, 10);
  nyr_opt_label(&f, 30);
  load.a = base;
  int result = nyr_ir_emit(&f, load);
  nyr_opt_ret(&f, result);
  f.data[outer_phi].phi_incoming[1].value = inext;
  f.data[inner_phi].phi_incoming[1].value = jnext;
  nyr_eval_result_t before = {0}, after = {0};
  char err[256] = {0};
  int64_t locals[1] = {0};
  bool ok = nyr_opt_verify(&f, "private-sweep-before") &&
            nyr_ir_eval(&f, locals, 1, 2000, &before, err, sizeof(err));
  uint64_t fp = nyr_debug_fingerprint(&f);
  ok = ok && nyr_loop_last_overwrite(&f) &&
       nyr_opt_verify(&f, "private-sweep-after") &&
       nyr_ir_eval(&f, locals, 1, 2000, &after, err, sizeof(err));
  ok = ok && before.result == after.result &&
       before.op_counts[NYIR_STORE_I64] == 65 &&
       after.op_counts[NYIR_STORE_I64] == ((kind == 0 || kind == 4 || kind == 6) ? 9 : 65) &&
       (kind == 0 ? after.result == 7 : kind == 4 ? after.result == 288 : kind == 6 ? after.result == 1792 :
        fp == nyr_debug_fingerprint(&f));
  printf("[private-sweep/%d] %s stores=%zu->%zu result=%lld %s\n", kind,
         ok ? "ok" : "FAIL", before.op_counts[NYIR_STORE_I64],
         after.op_counts[NYIR_STORE_I64], (long long)after.result, err);
  nyr_eval_result_free(&before);
  nyr_eval_result_free(&after);
  nyr_ir_func_free(&f);
  return ok;
}

extern bool nyr_loop_forward_window(nyr_func_t *f);

static bool check_window(int mode) {
  nyr_func_t f; nyr_opt_begin(&f); nyr_opt_label(&f,1);
  nyr_inst_t alloc=nyr_opt_inst(NYIR_ALLOCA); alloc.imm=128;
  alloc.scalar_class=NYIR_SCALAR_POINTER;
  int base=nyr_ir_emit(&f,alloc), other=nyr_ir_emit(&f,alloc);
  int zero=nyr_opt_const(&f,0),one=nyr_opt_const(&f,1),shift=nyr_opt_const(&f,3);
  int limit=nyr_opt_const(&f,mode==2?0:15);
  nyr_inst_t st=nyr_opt_inst(NYIR_STORE_I64); st.scalar_class=NYIR_SCALAR_I64_RAW;
  for (int j=0;j<16;++j) {
    int off=nyr_opt_const(&f,j*8);
    st.a=nyr_opt_binop(&f,NYIR_ADD_I64,base,off);
    st.c=nyr_opt_const(&f,j*j-21); nyr_ir_emit(&f,st);
  }
  nyr_opt_br(&f,2); nyr_opt_label(&f,2);
  size_t ip=f.len; int i=f.next_value; nyr_opt_phi(&f,1,zero,3,zero);
  size_t ap=f.len; int acc=f.next_value; nyr_opt_phi(&f,1,zero,3,zero);
  nyr_opt_br_if(&f,nyr_opt_cmp(&f,i,limit,NYIR_CMP_LT),3); nyr_opt_br(&f,4);
  nyr_opt_label(&f,3);
  int off=nyr_opt_binop(&f,NYIR_SHL_I64,i,shift);
  nyr_inst_t ld=nyr_opt_inst(NYIR_LOAD_I64); ld.scalar_class=NYIR_SCALAR_I64_RAW;
  ld.a=nyr_opt_binop(&f,NYIR_ADD_I64,base,off);
  if (mode==3) ld.flags=NYIR_INST_F_MEM_VOLATILE;
  int a=nyr_ir_emit(&f,ld);
  int next=nyr_opt_binop(&f,NYIR_ADD_I64,i,one);
  if (mode==5) f.data[f.len-1].flags|=NYIR_INST_F_NARROW32;
  int off2=nyr_opt_binop(&f,NYIR_SHL_I64,next,shift);
  if (mode==4) f.data[f.len-1].flags|=NYIR_INST_F_NARROW32;
  ld.a=nyr_opt_binop(&f,NYIR_ADD_I64,base,off2);
  int b=nyr_ir_emit(&f,ld);
  int sum=nyr_opt_binop(&f,NYIR_ADD_I64,a,b);
  if (mode==6) f.data[f.len-1].flags|=NYIR_INST_F_NARROW32;
  int add=nyr_opt_binop(&f,NYIR_ADD_I64,acc,sum);
  st.a=nyr_opt_binop(&f,NYIR_ADD_I64,mode==1?base:other,off2);
  st.c=sum; nyr_ir_emit(&f,st);
  nyr_opt_br(&f,2); nyr_opt_label(&f,4); nyr_opt_ret(&f,acc);
  f.data[ip].phi_incoming[1].value=next; f.data[ap].phi_incoming[1].value=add;
  nyr_eval_result_t before={0},after={0}; char err[256]={0};
  int64_t locals[1]={0};
  bool ok=nyr_opt_verify(&f,"window-before") &&
    nyr_ir_eval(&f,locals,1,3000,&before,err,sizeof(err));
  uint64_t fp=nyr_debug_fingerprint(&f);
  ok=ok && nyr_loop_forward_window(&f) && nyr_opt_verify(&f,"window-after") &&
    nyr_ir_eval(&f,locals,1,3000,&after,err,sizeof(err)) && before.result==after.result;
  if (mode==0 || mode==5 || mode==6) ok=ok && before.op_counts[NYIR_LOAD_I64]==30 && after.op_counts[NYIR_LOAD_I64]==16;
  else ok=ok && fp==nyr_debug_fingerprint(&f);
  printf("[window/%d] %s loads=%zu->%zu %s\n",mode,ok?"ok":"FAIL",
         before.op_counts[NYIR_LOAD_I64],after.op_counts[NYIR_LOAD_I64],err);
  nyr_eval_result_free(&before); nyr_eval_result_free(&after); nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  for (int mode=0;mode<7;++mode) if (!check_window(mode)) return 1;
  return check_private_sweep(0) && check_private_sweep(1) &&
                 check_private_sweep(2) && check_private_sweep(3) &&
                 check_private_sweep(4) && check_private_sweep(5) &&
                 check_private_sweep(6) &&
                 check_overwrite() &&
                 check_unchanged(TEST_OVERWRITE, 0, "last-overwrite-zero", 0,
                                 false) &&
                 check_unchanged(TEST_REDUCTION, 4, "last-overwrite-reduction",
                                 6, false) &&
                 check_unchanged(TEST_TRAPPING, 4, "last-overwrite-trapping", 0,
                                 true) &&
                 check_rejected_candidate(TEST_OVERWRITE, 4, true, 0, false,
                                          "last-overwrite-variable-trip") &&
                 check_rejected_candidate(TEST_OVERWRITE, INT64_MAX, false,
                                          INT64_MAX - 1, true,
                                          "last-overwrite-exit-overflow") &&
                 check_rejected_candidate(TEST_EARLY_EXIT, 4, false, 0, false,
                                          "last-overwrite-multiple-exits")
             ? 0
             : 1;
}
