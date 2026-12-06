/*
 * An associative sum over sixteen adjacent i64 loads should use four AVX2
 * vector loads and a horizontal reduction, even when the scalar tree was
 * accumulated through interleaved streams.
 */
#include "code/backend/passes/util.h"
#include "opt.h"
#include <string.h>

static int emit_offset(nyr_func_t *f, int base, int offset) {
  return nyr_opt_binop(f, NYIR_ADD_I64, base, offset);
}

int main(void) {
  nyr_func_t f;
  nyr_opt_begin(&f);
  int base = nyr_opt_emit_symbol(&f, NYIR_ADDR_SYMBOL, "source");
  int iv = nyr_opt_const(&f, 3);
  int three = nyr_opt_const(&f, 3);
  int iv_bytes = nyr_opt_binop(&f, NYIR_SHL_I64, iv, three);
  int start = nyr_opt_binop(&f, NYIR_ADD_I64, base, iv_bytes);
  int loads[16];
  for (int i = 0; i < 16; ++i) {
    int byte_offset = nyr_opt_const(&f, (int64_t)i * 8);
    int addr = emit_offset(&f, start, byte_offset);
    loads[i] = nyr_ir_emit(&f, (nyr_inst_t){.op = NYIR_LOAD_I64,
                                            .dst = -1,
                                            .a = addr,
                                            .b = -1,
                                            .c = -1,
                                            .d = -1,
                                            .e = -1,
                                            .f = -1});
  }
  int accum[4] = {loads[0], loads[1], loads[2], loads[3]};
  for (size_t group = 1; group < 4; ++group)
    for (size_t lane = 0; lane < 4; ++lane)
      accum[lane] = nyr_opt_binop(&f, NYIR_ADD_I64, accum[lane],
                                  loads[group * 4 + lane]);
  int left = nyr_opt_binop(&f, NYIR_ADD_I64, accum[0], accum[1]);
  int right = nyr_opt_binop(&f, NYIR_ADD_I64, accum[2], accum[3]);
  int sum = nyr_opt_binop(&f, NYIR_ADD_I64, left, right);
  nyr_opt_ret(&f, sum);

  bool ok = nyr_opt_verify(&f, "slp-reduce16/before") &&
            nyr_slp_vectorize(&f) &&
            nyr_opt_verify(&f, "slp-reduce16/after");
  unsigned vector_loads = 0, vector_adds = 0, reductions = 0;
  for (size_t i = 0; ok && i < f.len; ++i) {
    vector_loads += f.data[i].op == NYIR_VEC8_LOAD_I64;
    vector_adds += f.data[i].op == NYIR_VEC8_ADD_I64;
    reductions += f.data[i].op == NYIR_VEC8_REDUCE_ADD_I64;
  }
  ok = ok && vector_loads == 4 && vector_adds == 3 && reductions == 1;
  if (!ok) {
    fprintf(stderr,
            "[slp-reduce16-i64] vector loads=%u adds=%u reductions=%u\n",
            vector_loads, vector_adds, reductions);
    nyr_dump(stderr, &f, "slp-reduce16/failure");
  } else {
    puts("[slp-reduce16-i64] sixteen contiguous words reduce as AVX2");
  }
  nyr_ir_func_free(&f);
  return ok ? 0 : 1;
}
