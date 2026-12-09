/*
 * Internal x86-64 disassembler coverage for NYR's own vector encoder output.
 *
 * A listing that hits an undecoded byte prints `unsupported` and resyncs one
 * byte later, so the rest of the listing is wrong too. That is how the
 * VEX 0F38/0F3A holes (VPBLENDD, VPCMPGTQ, VPCMPEQQ) stayed invisible while
 * whole fixtures were being read: nothing decoded real emitted bytes and
 * checked the result. Each family below emits the vector opcodes its encoder
 * path can produce, encodes the function, and requires the listing to be
 * complete.
 */
#if defined(__linux__) && defined(__x86_64__)

#include "base/util.h"
#include "code/backend/core/internal.h"
#include "code/backend/mach/object.h"
#include "opt.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

extern const char *nyr_internal_x64_disasm(const unsigned char *bytes,
                                           int64_t length, int64_t address);

static int emit(nyr_func_t *f, nyr_op_t op, int a, int b, int c, int64_t imm) {
  return nyr_ir_emit(f, (nyr_inst_t){.op = op,
                                     .dst = -1,
                                     .a = a,
                                     .b = b,
                                     .c = c,
                                     .d = -1,
                                     .e = -1,
                                     .f = -1,
                                     .imm = imm});
}

static bool begin(nyr_func_t *f) {
  memset(f, 0, sizeof(*f));
  f->param_count = 2;
  f->param_types = calloc(f->param_count, sizeof(*f->param_types));
  if (!f->param_types)
    return false;
  for (size_t i = 0; i < f->param_count; ++i)
    f->param_types[i] = NYIR_PARAM_I64;
  return true;
}

static bool finish(nyr_func_t *f, bool ok) {
  if (!ok)
    return false;
  (void)nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_RET,
                                    .dst = -1,
                                    .a = -1,
                                    .b = -1,
                                    .c = -1,
                                    .d = -1,
                                    .e = -1,
                                    .f = -1});
  char err[256] = {0};
  bool verified = nyr_ir_verify(f, err, sizeof(err));
  if (!verified)
    fprintf(stderr, "[disasm-vex] NYIR verification: %s\n", err);
  return verified;
}

/*
 * Four-lane f64 arithmetic, shuffle, splat, and reduction.
 */
static bool build_f64(nyr_func_t *f) {
  if (!begin(f))
    return false;
  int a_ptr = emit(f, NYIR_LOAD_LOCAL, -1, -1, -1, 0);
  int o_ptr = emit(f, NYIR_LOAD_LOCAL, -1, -1, -1, 1);
  int a = emit(f, NYIR_VEC4_LOAD_F64, a_ptr, -1, -1, 0);
  int b = emit(f, NYIR_VEC4_LOAD_F64, o_ptr, -1, -1, 0);
  int add = emit(f, NYIR_VEC4_ADD_F64, a, b, -1, 0);
  int sub = emit(f, NYIR_VEC4_SUB_F64, a, b, -1, 0);
  int mul = emit(f, NYIR_VEC4_MUL_F64, a, b, -1, 0);
  int div = emit(f, NYIR_VEC4_DIV_F64, a, b, -1, 0);
  int fma = emit(f, NYIR_VEC4_FMA_F64, a, b, add, 0);
  int shuf = emit(f, NYIR_VEC4_SHUFFLE_F64, a, -1, -1, 0x1b);
  int scalar = nyr_opt_const_f64(f, 2.5);
  int splat = emit(f, NYIR_VEC4_SET1_F64, scalar, -1, -1, 0);
  int start = nyr_opt_const_f64(f, 0.5);
  int reduce = emit(f, NYIR_VEC4_REDUCE_ADD_F64, start, a, -1, 0);
  bool ok = a_ptr >= 0 && o_ptr >= 0 && a >= 0 && b >= 0 && add >= 0 &&
            sub >= 0 && mul >= 0 && div >= 0 && fma >= 0 && shuf >= 0 &&
            scalar >= 0 && splat >= 0 && reduce >= 0;
  int outs[] = {add, sub, mul, div, fma, shuf, splat};
  for (size_t i = 0; ok && i < sizeof(outs) / sizeof(outs[0]); ++i)
    ok = emit(f, NYIR_VEC4_STORE_F64, o_ptr, outs[i], -1, (int64_t)i * 32) >= 0;
  return finish(f, ok);
}

/*
 * Four-lane i64 arithmetic: add/sub/and/or/xor, the AVX2 multiply and shift
 * sequences, divide by a power of two, compare plus select, splat, reduce.
 */
static bool build_i64(nyr_func_t *f) {
  if (!begin(f))
    return false;
  int a_ptr = emit(f, NYIR_LOAD_LOCAL, -1, -1, -1, 0);
  int o_ptr = emit(f, NYIR_LOAD_LOCAL, -1, -1, -1, 1);
  int a = emit(f, NYIR_VEC8_LOAD_I64, a_ptr, -1, -1, 0);
  int b = emit(f, NYIR_VEC8_LOAD_I64, o_ptr, -1, -1, 0);
  int add = emit(f, NYIR_VEC8_ADD_I64, a, b, -1, 0);
  int sub = emit(f, NYIR_VEC8_SUB_I64, a, b, -1, 0);
  int and_v = emit(f, NYIR_VEC8_AND_I64, a, b, -1, 0);
  int or_v = emit(f, NYIR_VEC8_OR_I64, a, b, -1, 0);
  int xor_v = emit(f, NYIR_VEC8_XOR_I64, a, b, -1, 0);
  int mul = emit(f, NYIR_VEC8_MUL_I64, a, b, -1, 0);
  int sar = emit(f, NYIR_VEC8_SAR_I64, a, -1, -1, 3);
  int sar1 = emit(f, NYIR_VEC8_SAR_I64, a, -1, -1, 1);
  int shr = emit(f, NYIR_VEC8_SHR_I64, a, -1, -1, 5);
  int shl = emit(f, NYIR_VEC8_SHL_I64, a, -1, -1, 2);
  int div8 = emit(f, NYIR_VEC8_DIV_CONST_I64, a, -1, -1, 8);
  int cmp = nyr_ir_emit(f, (nyr_inst_t){.op = NYIR_VEC8_CMP_I64,
                                        .dst = -1,
                                        .a = a,
                                        .b = b,
                                        .c = -1,
                                        .d = -1,
                                        .e = -1,
                                        .f = -1,
                                        .cmp = NYIR_CMP_GT,
                                        .imm = 0});
  int sel = emit(f, NYIR_VEC8_SELECT_I64, cmp, a, b, 0);
  int scalar = nyr_opt_const(f, 7);
  int splat = emit(f, NYIR_VEC8_SET1_I64, scalar, -1, -1, 0);
  int start = nyr_opt_const(f, 0);
  int reduce = emit(f, NYIR_VEC8_REDUCE_ADD_I64, start, a, -1, 0);
  bool ok = a_ptr >= 0 && o_ptr >= 0 && a >= 0 && b >= 0 && add >= 0 &&
            sub >= 0 && and_v >= 0 && or_v >= 0 && xor_v >= 0 && mul >= 0 &&
            sar >= 0 && sar1 >= 0 && shr >= 0 && shl >= 0 && div8 >= 0 &&
            cmp >= 0 && sel >= 0 && scalar >= 0 && splat >= 0 && reduce >= 0;
  int outs[] = {add, sub, and_v, or_v, xor_v, mul, sar, sar1,
                shr, shl, div8,  sel, splat};
  for (size_t i = 0; ok && i < sizeof(outs) / sizeof(outs[0]); ++i)
    ok = emit(f, NYIR_VEC8_STORE_I64, o_ptr, outs[i], -1, (int64_t)i * 32) >= 0;
  return finish(f, ok);
}

/*
 * Eight-lane f32 arithmetic plus the i64 -> f64 conversion (VPERMQ).
 */
static bool build_f32_and_convert(nyr_func_t *f) {
  if (!begin(f))
    return false;
  int a_ptr = emit(f, NYIR_LOAD_LOCAL, -1, -1, -1, 0);
  int o_ptr = emit(f, NYIR_LOAD_LOCAL, -1, -1, -1, 1);
  int a = emit(f, NYIR_VEC8_LOAD_F32, a_ptr, -1, -1, 0);
  int b = emit(f, NYIR_VEC8_LOAD_F32, o_ptr, -1, -1, 0);
  int add = emit(f, NYIR_VEC8_ADD_F32, a, b, -1, 0);
  int sub = emit(f, NYIR_VEC8_SUB_F32, a, b, -1, 0);
  int mul = emit(f, NYIR_VEC8_MUL_F32, a, b, -1, 0);
  int div = emit(f, NYIR_VEC8_DIV_F32, a, b, -1, 0);
  int fma = emit(f, NYIR_VEC8_FMA_F32, a, b, add, 0);
  int shuf = emit(f, NYIR_VEC8_SHUFFLE_F32, a, -1, -1, 0x1b);
  int i64v = emit(f, NYIR_VEC8_LOAD_I64, a_ptr, -1, -1, 0);
  int conv = emit(f, NYIR_VEC4_I64_TO_F64, i64v, -1, -1, 0);
  bool ok = a_ptr >= 0 && o_ptr >= 0 && a >= 0 && b >= 0 && add >= 0 &&
            sub >= 0 && mul >= 0 && div >= 0 && fma >= 0 && shuf >= 0 &&
            i64v >= 0 && conv >= 0;
  int outs[] = {add, sub, mul, div, fma, shuf};
  for (size_t i = 0; ok && i < sizeof(outs) / sizeof(outs[0]); ++i)
    ok = emit(f, NYIR_VEC8_STORE_F32, o_ptr, outs[i], -1, (int64_t)i * 32) >= 0;
  if (ok)
    ok = emit(f, NYIR_VEC4_STORE_F64, o_ptr, conv, -1, 256) >= 0;
  return finish(f, ok);
}

static bool check_case(const nyr_func_t *f,
                       const ny_native_target_info_t *target,
                       const char *label) {
  nyr_mach_func_t machine = {0};
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[4] = {0};
  nyr_x64_obj_reloc_t relocs[4] = {0};
  size_t def_count = 0, reloc_count = 0;
  char err[256] = {0};
  bool ok = nyr_mach_lower_nir(f, &machine, target->caps, err, sizeof(err));
  if (!ok) {
    fprintf(stderr, "[disasm-vex] %s: machine lower failed: %s\n", label, err);
    goto done;
  }
  ok = nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
                                    &reloc_count, &machine, target, label,
                                    false, err, sizeof(err));
  if (!ok) {
    fprintf(stderr, "[disasm-vex] %s: encode failed: %s\n", label, err);
    goto done;
  }
  {
    int symbol = nyr_x64_obj_def_index(defs, def_count, label);
    ok = symbol >= 0 && defs[symbol].off <= code.len &&
         defs[symbol].size <= code.len - defs[symbol].off;
    if (!ok) {
      fprintf(stderr, "[disasm-vex] %s: no encoded body\n", label);
      goto done;
    }
    const char *listing = nyr_internal_x64_disasm(
        code.data + defs[symbol].off, defs[symbol].size, 0);
    if (!listing) {
      fprintf(stderr, "[disasm-vex] %s: no listing\n", label);
      ok = false;
      goto done;
    }
    /*
     * The function body is followed by the constant pool, which is data and
     * not decodable as instructions, so stop at the padding marker NYR places
     * after the final return.
     */
    char *text = strdup(listing);
    if (!text) {
      ok = false;
      goto done;
    }
    char *padding = strstr(text, "\tud2\t");
    if (padding)
      *padding = '\0';
    if (strstr(text, "\tunsupported\t") || strstr(text, "(bad)") ||
        strstr(text, "vex-unknown")) {
      fprintf(stderr, "[disasm-vex] %s: listing has undecoded bytes:\n%s\n",
              label, text);
      free(text);
      ok = false;
      goto done;
    }
    free(text);
    if (!strstr(listing, "ymm")) {
      fprintf(stderr, "[disasm-vex] %s: listing shows no ymm operation:\n%s\n",
              label, listing);
      ok = false;
    }
  }
done:
  nyr_obj_free(&code);
  nyr_mach_func_free(&machine);
  return ok;
}

int main(void) {
  ny_options opt;
  ny_options_init(&opt);
  opt.native_backend = NY_NATIVE_BACKEND_X86_64;
  const nyr_target_request_t request = nyr_target_request_make(
      opt.native_backend, opt.native_abi, opt.host_triple, opt.opt_size);
  ny_native_target_info_t target;
  if (!nyr_target_info_init(&target, &request)) {
    fprintf(stderr, "[disasm-vex] target init failed\n");
    ny_options_free(&opt);
    return 1;
  }
  bool avx2 = (target.caps & NY_NATIVE_CAP_MACH_AVX2) != 0;
  bool ok = true;
  if (!avx2) {
    puts("[disasm-vex] skipped without AVX2");
    ny_options_free(&opt);
    return 0;
  }
  {
    struct {
      const char *label;
      bool (*build)(nyr_func_t *);
    } cases[] = {
        {"ny_vex_f64", build_f64},
        {"ny_vex_i64", build_i64},
        {"ny_vex_f32_convert", build_f32_and_convert},
    };
    for (size_t i = 0; ok && i < sizeof(cases) / sizeof(cases[0]); ++i) {
      nyr_func_t f = {0};
      ok = cases[i].build(&f) && check_case(&f, &target, cases[i].label);
      nyr_ir_func_free(&f);
    }
  }
  if (!ok)
    fprintf(stderr, "[disasm-vex] internal disassembler is missing decodes\n");
  else
    puts("[disasm-vex] every emitted vector sequence decodes completely");
  ny_options_free(&opt);
  return ok ? 0 : 1;
}

#else

#include <stdio.h>

int main(void) {
  puts("[disasm-vex] skipped outside Linux x86-64");
  return 0;
}

#endif
