/*
 * Finite-domain IPA regression: no benchmark-specific rules.
 */
#include "code/backend/core/nyr.h"
#include "opt.h"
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

/*
 * Recursive evaluation with a loop, simultaneous PHI swaps and a checked
 * remainder. If any enumerated tuple traps, keep the original call.
 */
static bool check_checked_loop(bool may_trap) {
  nyr_func_t callee={0}, caller={0}; params(&callee,2);
  int d=emit(&callee,NYIR_LOAD_LOCAL,-1,-1,0,0,0);
  int x=emit(&callee,NYIR_LOAD_LOCAL,-1,-1,1,0,0);
  int zero=emit(&callee,NYIR_CONST_I64,-1,-1,0,0,0);
  int one=emit(&callee,NYIR_CONST_I64,-1,-1,1,0,0);
  int three=emit(&callee,NYIR_CONST_I64,-1,-1,3,0,0);
  int base=emit(&callee,NYIR_CMP_I64,d,zero,0,NYIR_CMP_EQ,0);
  emit(&callee,NYIR_BR_IF,base,-1,7,0,0);
  emit(&callee,NYIR_LABEL,-1,-1,1,0,0);
  int next=emit(&callee,NYIR_ADD_I64,x,one,0,0,0);
  emit(&callee,NYIR_BR,-1,-1,2,0,0); emit(&callee,NYIR_LABEL,-1,-1,2,0,0);
  size_t ip=callee.len; int i=callee.next_value; nyr_opt_phi(&callee,1,zero,3,zero);
  size_t ap=callee.len; int a=callee.next_value; nyr_opt_phi(&callee,1,x,3,x);
  size_t bp=callee.len; int b=callee.next_value; nyr_opt_phi(&callee,1,next,3,next);
  int go=emit(&callee,NYIR_CMP_I64,i,three,0,NYIR_CMP_LT,0);
  emit(&callee,NYIR_BR_IF,go,-1,3,0,0); emit(&callee,NYIR_BR,-1,-1,4,0,0);
  emit(&callee,NYIR_LABEL,-1,-1,3,0,0);
  int in=emit(&callee,NYIR_ADD_I64,i,one,0,0,0);
  emit(&callee,NYIR_BR,-1,-1,2,0,0);
  callee.data[ip].phi_incoming[1].value=in;
  callee.data[ap].phi_incoming[1].value=b;
  callee.data[bp].phi_incoming[1].value=a;
  emit(&callee,NYIR_LABEL,-1,-1,4,0,0);
  int rem=emit(&callee,NYIR_MOD_I64,a,may_trap ? x : three,0,0,0);
  int dd=emit(&callee,NYIR_SUB_I64,d,one,0,0,0);
  int sub=invoke(&callee,dd,x);
  int result=emit(&callee,NYIR_ADD_I64,sub,rem,0,0,0);
  emit(&callee,NYIR_RET,result,-1,0,0,0);
  emit(&callee,NYIR_LABEL,-1,-1,7,0,0); emit(&callee,NYIR_RET,x,-1,0,0,0);
  nyr_refresh_metadata(&callee); make_caller(&caller,0,3,0);
  nyr_inline_callee_t entry={.name="finite_recur",.func=&callee};
  nyr_set_inline_callees(&entry,1);
  char err[256]={0};
  bool ok=nyr_ir_verify(&callee,err,sizeof(err)) && nyr_ir_verify(&caller,err,sizeof(err)) &&
      nyr_ipa_finite_specialize(&caller) && nyr_ir_verify(&caller,err,sizeof(err));
  size_t calls=0; for (size_t j=0;j<caller.len;++j) calls+=caller.data[j].op==NYIR_CALL;
  ok=ok && calls==(may_trap ? 1u : 0u);
  if (!may_trap) for (int64_t j=0;ok && j<4;++j) {
    nyr_eval_result_t out={0};
    ok=nyr_ir_eval(&caller,&j,1,1000,&out,err,sizeof(err)) && out.returned &&
        out.result==j+7*((j+1)%3);
    nyr_eval_result_free(&out);
  }
  if (!ok) fprintf(stderr,"checked-loop %d calls=%zu: %s\n",may_trap,calls,err);
  nyr_set_inline_callees(NULL,0); nyr_ir_func_free(&callee); nyr_ir_func_free(&caller);
  return ok;
}

/*
 * Changing recursive edges must remain generic, even within a clone.
 */
static bool check_recursive_formal(int mode) {
  nyr_func_t f={0}, clone={0}; params(&f,2);
  int d=emit(&f,NYIR_LOAD_LOCAL,-1,-1,0,0,0);
  int x=emit(&f,NYIR_LOAD_LOCAL,-1,-1,1,0,0);
  int z=emit(&f,NYIR_CONST_I64,-1,-1,0,0,0);
  int one=emit(&f,NYIR_CONST_I64,-1,-1,1,0,0);
  int cond=emit(&f,NYIR_CMP_I64,d,z,0,NYIR_CMP_LE,0);
  emit(&f,NYIR_BR_IF,cond,-1,7,0,0);
  int dd=emit(&f,NYIR_SUB_I64,d,one,0,0,0);
  int next=x;
  if (mode==1) next=emit(&f,NYIR_ADD_I64,x,one,0,0,0);
  if (mode==2) next=emit(&f,NYIR_ADD_I64,x,z,0,0,NYIR_INST_F_NARROW32);
  if (mode==3) emit(&f,NYIR_STORE_LOCAL,z,-1,1,0,0);
  int result=invoke(&f,dd,next);
  if (mode==4) {
    int changed=emit(&f,NYIR_ADD_I64,x,one,0,0,0);
    int generic=invoke(&f,dd,changed);
    result=emit(&f,NYIR_ADD_I64,result,generic,0,0,0);
  }
  emit(&f,NYIR_RET,result,-1,0,0,0);
  emit(&f,NYIR_LABEL,-1,-1,7,0,0); emit(&f,NYIR_RET,x,-1,0,0,0);
  nyr_refresh_metadata(&f);
  bool ok=nyr_ir_verify(&f,NULL,0);
  bool changed=nyr_specialize_recursive_formal(&f,"finite_recur",1,INT64_MIN,
                                                "private_clone",&clone);
  /*
   * Mode 3 stores the formal and must refuse. Modes 1 and 2 change the
   * recursive edge argument: cloning once cannot specialize later levels,
   * so no clone is profitable. Modes 0 and 4 preserve at least one edge.
   */
  ok=ok && changed==(mode==0 || mode==4);
  if (changed) {
    ok=ok && nyr_ir_verify(&clone,NULL,0) && clone.param_count==f.param_count &&
      f.data[1].op==NYIR_LOAD_LOCAL && clone.data[1].op==NYIR_CONST_I64 &&
      clone.data[1].imm==INT64_MIN;
    unsigned calls=0;
    /*
     * Mode 4's first edge preserves the specialized formal, and its
     * second edge changes the value and remains on the generic callee.
     */
    bool redirects = true;
    for (size_t j=0;j<clone.len;++j) if (clone.data[j].op==NYIR_CALL) {
      ++calls; ok=ok && !strcmp(clone.data[j].symbol,
        (redirects ? calls==1 : false) ? "private_clone" : "finite_recur");
    }
    ok=ok && calls==(mode==4?2u:1u);
  }
  printf("[recursive-formal/%d] %s\n",mode,ok?"ok":"FAIL");
  nyr_ir_func_free(&clone); nyr_ir_func_free(&f);
  return ok;
}

int main(void) {
  for (int mode=0;mode<5;++mode) if (!check_recursive_formal(mode)) return 1;
  if (!check_checked_loop(false) || !check_checked_loop(true)) return 1;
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
