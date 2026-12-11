/*
 * Driver for nyr_vrp: value range propagation.
 *
 * Regression guard for the worklist overflow fix: the old worklist was
 * sized to the block count, prefilled with every block, and then grew
 * through successor pushes without bound — a heap write past the end on
 * wide CFGs.  The chain below (64 guarded blocks plus 64 side exits)
 * produces far more pushes than blocks.  Run with `make ASAN=1 run` so
 * a regression is a hard ASan abort instead of silent corruption.
 */
#include "opt.h"
#include <limits.h>
#define CHAIN 64

static const nyr_inst_t *ny_find_def(const nyr_func_t *f, int value) {
  for (size_t i = 0; i < f->len; ++i)
    if (f->data[i].dst == value)
      return &f->data[i];
  return NULL;
}

static bool ny_exact_range(const nyr_inst_t *in, int64_t min, int64_t max) {
  return in && in->range.has_min && in->range.has_max && in->range.min == min &&
         in->range.max == max;
}

static bool ny_unknown_range(const nyr_inst_t *in) {
  return in && !in->range.has_min && !in->range.has_max;
}

static int ny_load_local(nyr_func_t *f, int64_t slot) {
  return nyr_opt_emit_imm(f, NYIR_LOAD_LOCAL, slot);
}

/*
 * The correlation must be derived from the actual arithmetic, not from an
 * assumed remainder opcode: a neighboring magic constant is not equivalent
 * to modulo 97 throughout the same domain.
 */
static bool check_magic_remainder_range(void) {
  const int64_t multipliers[] = {10811, 10810, 10812, INT64_MAX};
  for (size_t i = 0; i < sizeof(multipliers) / sizeof(multipliers[0]); ++i) {
    nyr_func_t f;
    nyr_opt_begin(&f);
    int raw = ny_load_local(&f, 0);
    int x = nyr_opt_binop(&f, NYIR_AND_I64, raw, nyr_opt_const(&f, 8191));
    int product = nyr_opt_binop(&f, NYIR_MUL_I64, x,
                                nyr_opt_const(&f, multipliers[i]));
    int q = nyr_opt_binop(&f, NYIR_SAR_I64, product, nyr_opt_const(&f, 20));
    int scaled = nyr_opt_binop(&f, NYIR_MUL_I64, q, nyr_opt_const(&f, 97));
    int r = nyr_opt_binop(&f, NYIR_SUB_I64, x, scaled);
    nyr_opt_ret(&f, r);
    if (!nyr_opt_verify(&f, "vrp/magic-before")) {
      nyr_ir_func_free(&f);
      return false;
    }
    nyr_vrp(&f);
    const nyr_inst_t *def = ny_find_def(&f, r);
    bool ok = nyr_opt_verify(&f, "vrp/magic-after") && def;
    if (ok && i == 3) {
      ok = ny_unknown_range(def); /* multiplication can wrap */
    } else if (ok) {
      ok = def->range.has_min && def->range.has_max;
      if (i == 0)
        ok &= ny_exact_range(def, 0, 96);
      for (int64_t n = 0; ok && n <= 8191; ++n) {
        int64_t actual = n - ((n * multipliers[i]) >> 20) * 97;
        ok = actual >= def->range.min && actual <= def->range.max;
      }
    }
    nyr_ir_func_free(&f);
    if (!ok) {
      fprintf(stderr, "[vrp] correlated remainder case %zu failed\n", i);
      return false;
    }
  }
  return true;
}

/*
 * Arithmetic right shift of negative values is implementation-defined in C.
 * VRP must still publish the same floor-shift interval on every host.
 */
static bool check_arithmetic_shift_ranges(void) {
  const struct {
    int64_t value, shift, expected;
  } cases[] = {{-9, 3, -2}, {INT64_MIN, 63, -1},
               {INT64_MAX, 63, 0}, {-1, 0, -1}};
  for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
    nyr_func_t f;
    nyr_opt_begin(&f);
    int input = nyr_opt_const(&f, cases[i].value);
    int amount = nyr_opt_const(&f, cases[i].shift);
    int result = nyr_opt_binop(&f, NYIR_SAR_I64, input, amount);
    nyr_opt_ret(&f, result);
    bool ok = nyr_opt_verify(&f, "vrp/sar-before");
    nyr_vrp(&f);
    const nyr_inst_t *def = ny_find_def(&f, result);
    ok = ok && nyr_opt_verify(&f, "vrp/sar-after") &&
         ny_exact_range(def, cases[i].expected, cases[i].expected);
    if (!ok)
      fprintf(stderr, "[vrp] arithmetic shift case %zu failed\n", i);
    nyr_ir_func_free(&f);
    if (!ok)
      return false;
  }
  return true;
}

static bool check_buffer_phi_range(int mode) {
  nyr_func_t f;nyr_opt_begin(&f);nyr_opt_label(&f,1);
  int n=nyr_opt_const(&f,2),width=nyr_opt_const(&f,8);
  nyr_inst_t al=nyr_opt_inst(NYIR_CALL);al.symbol="rt_tbuf_new_typed_raw";al.imm=2;
  al.a=n;al.b=width;al.scalar_class=NYIR_SCALAR_TYPED_BUFFER;
  int root=nyr_ir_emit(&f,al),other=mode==1?nyr_ir_emit(&f,al):root;
  int addr=nyr_opt_binop(&f,NYIR_ADD_I64,other,nyr_opt_const(&f,mode==2?16:8));
  nyr_inst_t st=nyr_opt_inst(NYIR_STORE_I64);st.scalar_class=NYIR_SCALAR_I64_RAW;
  st.a=root;st.c=nyr_opt_const(&f,3);nyr_ir_emit(&f,st);
  int cond=ny_load_local(&f,0);nyr_opt_br_if(&f,cond,3);nyr_opt_br(&f,2);
  nyr_opt_label(&f,2);nyr_opt_br(&f,4);nyr_opt_label(&f,3);nyr_opt_br(&f,4);
  nyr_opt_label(&f,4);int joined=f.next_value;nyr_opt_phi(&f,2,root,3,addr);
  nyr_inst_t ld=nyr_opt_inst(NYIR_LOAD_I64);ld.scalar_class=NYIR_SCALAR_I64_RAW;ld.a=joined;
  int value=nyr_ir_emit(&f,ld);nyr_opt_ret(&f,value);
  bool ok=nyr_opt_verify(&f,"buffer-phi-before");nyr_vrp(&f);
  const nyr_inst_t *def=ny_find_def(&f,value);
  ok=ok&&nyr_opt_verify(&f,"buffer-phi-after")&&
    (mode?ny_unknown_range(def):ny_exact_range(def,0,3));
  if(!ok)nyr_dump(stderr,&f,"buffer-phi");
  nyr_ir_func_free(&f);return ok;
}

static bool check_buffer_pointer_cycle(int mode) {
  nyr_func_t f;nyr_opt_begin(&f);nyr_opt_label(&f,1);
  int count=nyr_opt_const(&f,4),width=nyr_opt_const(&f,8);
  nyr_inst_t al=nyr_opt_inst(NYIR_CALL);al.symbol="rt_tbuf_new_typed_raw";al.imm=2;
  al.a=count;al.b=width;al.scalar_class=NYIR_SCALAR_TYPED_BUFFER;
  int root=nyr_ir_emit(&f,al),other=mode==2?nyr_ir_emit(&f,al):root;
  int zero=nyr_opt_const(&f,0),one=nyr_opt_const(&f,1),three=nyr_opt_const(&f,3);
  nyr_opt_br(&f,2);nyr_opt_label(&f,2);
  int i=f.next_value;size_t ip=f.len;nyr_opt_phi(&f,1,zero,3,zero);
  int ptr=f.next_value;size_t pp=f.len;nyr_opt_phi(&f,1,root,3,root);
  nyr_opt_br_if(&f,nyr_opt_cmp(&f,i,count,NYIR_CMP_LT),3);nyr_opt_br(&f,4);
  nyr_opt_label(&f,3);
  nyr_inst_t st=nyr_opt_inst(NYIR_STORE_I64);st.scalar_class=NYIR_SCALAR_I64_RAW;
  st.a=ptr;st.c=three;nyr_ir_emit(&f,st);
  int next=nyr_opt_binop(&f,NYIR_ADD_I64,mode==2?other:ptr,width);
  int ni=nyr_opt_binop(&f,NYIR_ADD_I64,i,one);nyr_opt_br(&f,2);
  f.data[ip].phi_incoming[1].value=ni;f.data[pp].phi_incoming[1].value=next;
  nyr_opt_label(&f,4);
  nyr_inst_t ld=nyr_opt_inst(NYIR_LOAD_I64);ld.scalar_class=NYIR_SCALAR_I64_RAW;
  ld.a=mode==1?ptr:root;int result=nyr_ir_emit(&f,ld);nyr_opt_ret(&f,result);
  bool ok=nyr_opt_verify(&f,"buffer-cycle-before") && nyr_vrp(&f);
  const nyr_inst_t *def=ny_find_def(&f,result);
  ok=ok&&nyr_opt_verify(&f,"buffer-cycle-after")&&
    (mode?ny_unknown_range(def):ny_exact_range(def,0,3));
  if(!ok)nyr_dump(stderr,&f,"buffer-cycle");
  nyr_ir_func_free(&f);return ok;
}

static bool check_signed_i32_store_range(void) {
  nyr_func_t f;nyr_opt_begin(&f);
  nyr_inst_t al=nyr_opt_inst(NYIR_CALL);al.symbol="rt_tbuf_new_typed_raw";al.imm=2;
  al.a=nyr_opt_const(&f,1);al.b=nyr_opt_const(&f,4);al.scalar_class=NYIR_SCALAR_TYPED_BUFFER;
  int root=nyr_ir_emit(&f,al);
  nyr_inst_t st=nyr_opt_inst(NYIR_STORE_I64);st.scalar_class=NYIR_SCALAR_I64_RAW;
  st.a=root;st.c=nyr_opt_const(&f,UINT32_MAX);st.flags=NYIR_INST_F_MEM_I32;nyr_ir_emit(&f,st);
  nyr_inst_t ld=nyr_opt_inst(NYIR_LOAD_I64);ld.scalar_class=NYIR_SCALAR_I64_RAW;
  ld.a=root;ld.flags=NYIR_INST_F_MEM_I32;int result=nyr_ir_emit(&f,ld);nyr_opt_ret(&f,result);
  bool ok=nyr_opt_verify(&f,"signed-i32-before");nyr_vrp(&f);
  const nyr_inst_t *def=ny_find_def(&f,result);
  ok=ok&&nyr_opt_verify(&f,"signed-i32-after")&&ny_exact_range(def,INT32_MIN,INT32_MAX);
  if(!ok)nyr_dump(stderr,&f,"signed-i32-range");
  nyr_ir_func_free(&f);return ok;
}

int main(void) {
  for (int mode=0;mode<3;++mode) if(!check_buffer_phi_range(mode)) return 1;
  for(int mode=0;mode<3;++mode) if(!check_buffer_pointer_cycle(mode))return 1;
  if(!check_signed_i32_store_range())return 1;
  if (!check_magic_remainder_range() || !check_arithmetic_shift_ranges())
    return 1;
  nyr_func_t f;
  nyr_opt_begin(&f);

  int zero = nyr_opt_const(&f, 0);
  int one = nyr_opt_const(&f, 1);
  int safe = nyr_opt_binop(&f, NYIR_ADD_I64, zero, one);
  int max = nyr_opt_const(&f, INT64_MAX);
  int overflow = nyr_opt_binop(&f, NYIR_ADD_I64, max, one);
  int cmp = nyr_opt_cmp(&f, safe, max, NYIR_CMP_LT);
  int unknown = ny_load_local(&f, 0);
  nyr_opt_ret(&f, safe);
  if (!nyr_opt_verify(&f, "vrp/bounds-before"))
    return 1;
  long long before = nyr_opt_eval(&f, "vrp/bounds-before");
  nyr_vrp(&f);
  if (!nyr_opt_verify(&f, "vrp/bounds-after"))
    return 1;
  if (!ny_exact_range(ny_find_def(&f, safe), 1, 1) ||
      !ny_exact_range(ny_find_def(&f, cmp), 1, 1) ||
      !ny_unknown_range(ny_find_def(&f, overflow)) ||
      !ny_unknown_range(ny_find_def(&f, unknown))) {
    fprintf(stderr, "[vrp] boundary lattice mismatch\n");
    return 1;
  }
  long long after = nyr_opt_eval(&f, "vrp/bounds-after");
  if (before != 1 || after != 1) {
    fprintf(stderr,
            "[vrp] boundary evaluation mismatch before=%lld after=%lld\n",
            before, after);
    return 1;
  }

  nyr_ir_func_free(&f);

  /*
   * rt_argc returns the tagged nonnegative host argc.  Propagating its ABI
   * range through untagging lets LICM prove argc()-derived divisors nonzero.
   */
  nyr_opt_begin(&f);
  int tagged_argc = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_CALL,
                                                .dst = -1,
                                                .a = -1,
                                                .b = -1,
                                                .c = -1,
                                                .d = -1,
                                                .e = -1,
                                                .f = -1,
                                                .symbol = "rt_argc",
                                                .effects = NYIR_EFFECT_CALL});
  int shift = nyr_opt_const(&f, 1);
  int argc_value = nyr_opt_binop(&f, NYIR_SAR_I64, tagged_argc, shift);
  nyr_opt_ret(&f, argc_value);
  if (!nyr_opt_verify(&f, "vrp/argc-before"))
    return 1;
  nyr_vrp(&f);
  if (!nyr_opt_verify(&f, "vrp/argc-after") ||
      !ny_exact_range(ny_find_def(&f, tagged_argc), 1, INT64_C(4294967295)) ||
      !ny_exact_range(ny_find_def(&f, argc_value), 0, INT32_MAX)) {
    fprintf(stderr, "[vrp] argc ABI range did not survive untagging\n");
    return 1;
  }
  nyr_ir_func_free(&f);

  nyr_opt_begin(&f);
  int acc = nyr_opt_const(&f, 0);
  for (int b = 0; b < CHAIN; ++b) {
    /*
     * always-false guard: VRP should prove the branch dead
     */
    int flag = nyr_opt_cmp(&f, acc, acc, NYIR_CMP_LT);
    nyr_opt_br_if(&f, flag, 100 + b); /* skipped side block */
    int bump = nyr_opt_const(&f, 1);
    acc = nyr_opt_binop(&f, NYIR_ADD_I64, acc, bump);
  }
  nyr_opt_ret(&f, acc);
  for (int b = 0; b < CHAIN; ++b) {
    nyr_opt_label(&f, 100 + b);
    nyr_opt_ret(&f, nyr_opt_const(&f, -1));
  }
  if (!nyr_opt_verify(&f, "vrp/verify-before"))
    return 1;
  before = nyr_opt_eval(&f, "vrp/before");
  nyr_vrp(&f);
  if (!nyr_opt_verify(&f, "vrp/verify-after"))
    return 1;
  after = nyr_opt_eval(&f, "vrp/after");
  if (nyr_opt_want_dump())
    nyr_dump(stdout, &f, "after-vrp");
  nyr_ir_func_free(&f);
  nyr_opt_check("vrp", before, after, CHAIN);
  return 0;
}
