/*
 * Finite-domain IPA regression: no benchmark-specific rules.
 */
#include "code/backend/core/nyr.h"
#include <nyr/ir.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static int emit(nyr_func_t *f, nyr_op_t op, int a, int b, int64_t imm,
                nyr_cmp_t cmp, unsigned flags) {
  return nyr_ir_emit(f, (nyr_inst_t){.op=op, .dst=-1, .a=a, .b=b,
      .c=-1, .d=-1, .e=-1, .f=-1, .imm=imm, .cmp=cmp, .flags=flags,
      .scalar_class=NYIR_SCALAR_I64_RAW});
}

static void params(nyr_func_t *f, size_t n) {
  f->param_count=n;
  f->param_types=calloc(n,sizeof(*f->param_types));
  if (!f->param_types)
    abort();
  for (size_t k=0;k<n;++k)
    f->param_types[k]=NYIR_PARAM_I64;
}

static int invoke(nyr_func_t *f, int d, int x) {
  nyr_inst_t in={.op=NYIR_CALL, .dst=-1, .a=d, .b=x,
      .c=-1, .d=-1, .e=-1, .f=-1, .imm=2, .symbol="finite_recur",
      .flags=NYIR_INST_F_EFFECTS_KNOWN, .effects=NYIR_EFFECT_CALL,
      .scalar_class=NYIR_SCALAR_I64_RAW};
  nyr_call_arg_class_set(in.arg_scalar_classes,0,NYIR_SCALAR_I64_RAW);
  nyr_call_arg_class_set(in.arg_scalar_classes,1,NYIR_SCALAR_I64_RAW);
  int result=nyr_ir_emit(f,in);
  f->data[f->len-1].effects=NYIR_EFFECT_CALL;
  return result;
}

/*
 * R(d,x)=R(d-1,x)+R(d-1,x+1), R(0,x)=x.
 */
static void make_recur(nyr_func_t *f, bool infinite, bool narrow) {
  params(f,2);
  int d=emit(f,NYIR_LOAD_LOCAL,-1,-1,0,0,0);
  int x=emit(f,NYIR_LOAD_LOCAL,-1,-1,1,0,0);
  if (infinite) {
    int r=invoke(f,d,x);
    emit(f,NYIR_RET,r,-1,0,0,0);
  } else {
    int z=emit(f,NYIR_CONST_I64,-1,-1,0,0,0);
    int cond=emit(f,NYIR_CMP_I64,d,z,0,NYIR_CMP_EQ,0);
    emit(f,NYIR_BR_IF,cond,-1,7,0,0);
    int one=emit(f,NYIR_CONST_I64,-1,-1,1,0,0);
    int dd=emit(f,NYIR_SUB_I64,d,one,0,0,0);
    int xx=emit(f,NYIR_ADD_I64,x,one,0,0,
                narrow ? NYIR_INST_F_NARROW32 : 0);
    int a=invoke(f,dd,x), b=invoke(f,dd,xx);
    int r=emit(f,NYIR_ADD_I64,a,b,0,0,0);
    emit(f,NYIR_RET,r,-1,0,0,0);
    emit(f,NYIR_LABEL,-1,-1,7,0,0);
    emit(f,NYIR_RET,x,-1,0,0,0);
  }
  nyr_refresh_metadata(f);
}

static void make_caller(nyr_func_t *f, int64_t offset, int64_t mask,
                        int mode) {
  params(f,mode==6 ? 2 : 1);
  int raw=emit(f,NYIR_LOAD_LOCAL,-1,-1,0,0,0);
  int d=emit(f,NYIR_CONST_I64,-1,-1,7,0,0);
  int m=emit(f,NYIR_CONST_I64,-1,-1,mask,0,0);
  int lo=emit(f,NYIR_CONST_I64,-1,-1,offset,0,0);
  int x=emit(f,NYIR_AND_I64,raw,m,0,0,NYIR_INST_F_NARROW32);
  x=emit(f,NYIR_ADD_I64,x,lo,0,0,0);
  if (mode==6) {
    int depth_raw=emit(f,NYIR_LOAD_LOCAL,-1,-1,1,0,0);
    int one=emit(f,NYIR_CONST_I64,-1,-1,1,0,0);
    int digit=emit(f,NYIR_AND_I64,depth_raw,one,0,0,0);
    d=emit(f,NYIR_ADD_I64,d,digit,0,0,0);
  }
  int result=invoke(f,mode==4 ? x : d,mode==3 ? raw : x);
  nyr_inst_t *call=&f->data[f->len-1];
  if (mode==1) call->flags|=NYIR_INST_F_EXTERN;
  if (mode==2) call->effects|=NYIR_EFFECT_WRITE_MEMORY;
  if (mode==5) f->untagged_values=true;
  emit(f,NYIR_RET,result,-1,0,0,0);
  nyr_refresh_metadata(f);
}

static bool check(nyr_func_t *callee, int64_t offset, int64_t mask,
                  int mode, bool expect) {
  nyr_func_t f={0};
  make_caller(&f,offset,mask,mode);
  nyr_inline_callee_t entry={.name="finite_recur",.func=callee};
  nyr_set_inline_callees(&entry,1);
  char err[256]={0};
  bool ok=nyr_ir_verify(&f,err,sizeof(err)) &&
          nyr_ipa_finite_specialize(&f) &&
          nyr_ir_verify(&f,err,sizeof(err));
  size_t calls=0;
  for (size_t i=0;i<f.len;++i)
    calls+=f.data[i].op==NYIR_CALL;
  ok=ok && calls==(expect ? 0u : 1u);
  if (ok && expect) {
    const int64_t args[]={INT64_MIN,-9,-1,0,1,2,3,4,7,8,INT64_MAX};
    for (size_t i=0;ok && i<sizeof(args)/sizeof(args[0]);++i) {
      for (int bit=0;ok && bit<(mode==6 ? 2 : 1);++bit) {
        int64_t inputs[2]={args[i],bit};
        uint64_t x=(uint64_t)offset+((uint64_t)inputs[0]&(uint64_t)mask);
        /*
         * Closed form, modulo 2^64.
         */
        unsigned depth=mode==4 ? (unsigned)x : 7u+(unsigned)bit;
        int64_t want=(int64_t)((x<<depth)+
            (depth ? ((uint64_t)depth<<(depth-1)) : 0));
        nyr_eval_result_t out={0};
        ok=nyr_ir_eval(&f,inputs,mode==6 ? 2 : 1,1000,&out,err,sizeof(err)) &&
           out.returned && out.result==want;
        nyr_eval_result_free(&out);
      }
    }
  }
  if (!ok)
    fprintf(stderr,"finite IPA: offset=%lld mask=%lld mode=%d calls=%zu: %s\n",
            (long long)offset,(long long)mask,mode,calls,err);
  nyr_set_inline_callees(NULL,0);
  nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  nyr_func_t normal={0}, infinite={0}, narrow={0};
  make_recur(&normal,false,false);
  make_recur(&infinite,true,false);
  make_recur(&narrow,false,true);
  char err[256]={0};
  bool ok=nyr_ir_verify(&normal,err,sizeof(err)) &&
          nyr_ir_verify(&infinite,err,sizeof(err)) &&
          nyr_ir_verify(&narrow,err,sizeof(err));
  for (int lo=-8;ok && lo<=8;++lo)
    for (int mask=1;ok && mask<=3;++mask)
      ok=check(&normal,lo,mask,0,true);
  if (ok) ok=check(&normal,INT64_C(1)<<40,3,0,true);
  if (ok) ok=check(&normal,INT64_MIN,3,0,true);
  if (ok) ok=check(&normal,INT64_MAX,3,0,false);
  if (ok) ok=check(&normal,0,15,0,true);
  if (ok) ok=check(&normal,0,63,0,true);
  if (ok) ok=check(&normal,0,127,0,false);
  for (int mode=1;ok && mode<=5;++mode)
    ok=check(&normal,mode==4 ? 7 : 2,mode==4 ? 1 : 3,mode,mode==4);
  if (ok) ok=check(&normal,2,1,6,true);
  if (ok) ok=check(&normal,-4,3,6,true);
  if (ok) ok=check(&normal,2,15,6,true);
  if (ok) ok=check(&normal,2,31,6,true);
  if (ok) ok=check(&normal,2,63,6,false);
  if (ok) ok=check(&infinite,2,3,0,false);
  if (ok) ok=check(&narrow,2,3,0,false);
  nyr_ir_func_free(&normal);
  nyr_ir_func_free(&infinite);
  nyr_ir_func_free(&narrow);
  return ok ? 0 : 1;
}
