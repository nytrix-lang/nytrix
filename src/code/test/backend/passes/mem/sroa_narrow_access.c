/*
 * SROA must preserve the width of loads and stores through a local address.
 */
#include "code/backend/passes/util.h"
#include "opt.h"
#include <inttypes.h>

static bool check_narrow_local_access(bool store) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int original = nyr_opt_const(&f, INT64_C(0x1122334455667788));
  nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_STORE_LOCAL,
                              .dst = -1,
                              .a = original,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = 0});
  int address = nyr_opt_emit_imm(&f, NYIR_ADDR_LOCAL, 0);
  int result;
  int64_t expected;
  if (store) {
    int byte = nyr_opt_const(&f, 0x5a);
    nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_STORE_I64,
                                .dst = -1,
                                .a = address,
                                .b = -1,
                                .c = byte,
                                .d = -1,
                                .e = -1,
                                .f = -1,
                                .flags = NYIR_INST_F_MEM_BYTE});
    result = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
    expected = INT64_C(0x112233445566775a);
  } else {
    result = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_LOAD_I64,
                                          .dst = -1,
                                          .a = address,
                                          .b = -1,
                                          .c = -1,
                                          .d = -1,
                                          .e = -1,
                                          .f = -1,
                                          .flags = NYIR_INST_F_MEM_BYTE,
                                          .scalar_class = NYIR_SCALAR_I64_RAW});
    expected = 0x88;
  }
  nyr_opt_ret(&f, result);

  bool before_ok = nyr_opt_verify(&f, "sroa-narrow/before") &&
                   nyr_opt_eval(&f, "sroa-narrow/before") == expected;
  bool pass_ok = before_ok && nyr_sroa_scalar(&f);
  bool after_ok = pass_ok && nyr_opt_verify(&f, "sroa-narrow/after") &&
                  nyr_opt_eval(&f, "sroa-narrow/after") == expected;
  if (!after_ok)
    fprintf(stderr, "[sroa-narrow] %s: before=%d pass=%d after=%d\n",
            store ? "byte store" : "byte load", before_ok, pass_ok, after_ok);
  nyr_ir_func_free(&f);
  return after_ok;
}

/*
 * A raw address load can return a typed/tagged value.  LOAD_LOCAL is only
 * interchangeable once the scalar ABI is proven to be a raw i64.
 */
static bool check_nonraw_local_load(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int original = nyr_opt_const(&f, 7);
  nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_STORE_LOCAL,
                              .dst = -1,
                              .a = original,
                              .b = -1,
                              .c = -1,
                              .d = -1,
                              .e = -1,
                              .f = -1,
                              .imm = 0});
  int address = nyr_opt_emit_imm(&f, NYIR_ADDR_LOCAL, 0);
  int result = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_LOAD_I64,
                                           .dst = -1,
                                           .a = address,
                                           .b = -1,
                                           .c = -1,
                                           .d = -1,
                                           .e = -1,
                                           .f = -1,
                                           .scalar_class = NYIR_SCALAR_I64_TAGGED});
  nyr_opt_ret(&f, result);
  bool ok = nyr_opt_verify(&f, "sroa-nonraw/before") &&
            nyr_opt_eval(&f, "sroa-nonraw/before") == 7 &&
            nyr_sroa_scalar(&f) &&
            nyr_opt_verify(&f, "sroa-nonraw/after") &&
            nyr_opt_eval(&f, "sroa-nonraw/after") == 7;
  bool retained = false;
  for (size_t i = 0; i < f.len; ++i)
    if (f.data[i].dst == result && f.data[i].op == NYIR_LOAD_I64)
      retained = true;
  if (!ok || !retained)
    fprintf(stderr,
            "[sroa-nonraw] tagged pointer load was promoted without raw ABI proof\n");
  nyr_ir_func_free(&f);
  return ok && retained;
}

int main(void) {
  bool load_ok = check_narrow_local_access(false);
  bool store_ok = check_narrow_local_access(true);
  bool nonraw_ok = check_nonraw_local_load();
  return load_ok && store_ok && nonraw_ok ? 0 : 1;
}
