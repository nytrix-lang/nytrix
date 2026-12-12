/*
 * The direct x86-64 ELF object writer must convert all four signed i64
 * lanes into f64, including rounded values outside f64's exact integer
 * range. This exercises the object encoder rather than machine/text codegen.
 */
#include "code/backend/mach/object.h"
#include "opt.h"

#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#if defined(__linux__) && defined(__x86_64__)

static int emit(nyr_func_t *f, nyr_op_t op, int a, int b, int64_t imm) {
  return nyr_ir_emit(f, (nyr_inst_t){.op = op,
                                     .dst = -1,
                                     .a = a,
                                     .b = b,
                                     .c = -1,
                                     .d = -1,
                                     .e = -1,
                                     .f = -1,
                                     .imm = imm});
}

static bool run_case(int64_t mode, bool omit_frame_pointer, bool copies,
                     const int64_t input[4], const uint64_t expected[4]) {
  nyr_func_t ir;
  nyr_opt_begin(&ir);
  ir.param_count = 2;
  ir.param_types = calloc(2, sizeof(*ir.param_types));
  if (!ir.param_types) {
    nyr_ir_func_free(&ir);
    return false;
  }
  int source = nyr_opt_emit_imm(&ir, NYIR_LOAD_LOCAL, 0);
  int dest = nyr_opt_emit_imm(&ir, NYIR_LOAD_LOCAL, 1);
  int vec = emit(&ir, NYIR_VEC8_LOAD_I64, source, -1, 0);
  if (copies)
    vec = emit(&ir, NYIR_COPY, vec, -1, 0);
  int converted = emit(&ir, NYIR_VEC4_I64_TO_F64, vec, -1, mode);
  if (copies)
    converted = emit(&ir, NYIR_COPY, converted, -1, 0);
  (void)emit(&ir, NYIR_VEC4_STORE_F64, dest, converted, 0);
  (void)emit(&ir, NYIR_SFENCE, -1, -1, 0);
  nyr_opt_ret(&ir, nyr_opt_const(&ir, 0));

  nyr_target_request_t request = nyr_target_request_make(
      NY_NATIVE_BACKEND_X86_64, NY_NATIVE_ABI_SYSV, "x86_64-linux-gnu", false);
  ny_native_target_info_t target = {0};
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[2] = {0};
  nyr_x64_obj_reloc_t relocs[2] = {0};
  size_t def_count = 0, reloc_count = 0;
  char err[256] = {0};
  bool ok = nyr_opt_verify(&ir, "x64-obj-vec4-i64-to-f64") &&
            nyr_target_info_init(&target, &request) &&
            nyr_x64_obj_append_function_with_frame(
                &code, defs, &def_count, relocs, &reloc_count, &ir, &target,
                "convert_i64_lanes", omit_frame_pointer, true, false, false,
                false, false, err, sizeof(err));
  int symbol = ok ? nyr_x64_obj_def_index(defs, def_count, "convert_i64_lanes")
                  : -1;
  bool fence = false;
  for (size_t i = 0; ok && i + 2 < code.len; ++i)
    if (code.data[i] == 0x0f && code.data[i + 1] == 0xae &&
        code.data[i + 2] == 0xf8)
      fence = true;
  ok &= fence;
  void *mapping = MAP_FAILED;
  if (ok && symbol >= 0 && reloc_count == 0)
    mapping = nyr_opt_execmem_alloc(code.len);
  ok &= mapping != MAP_FAILED;
  if (ok) {
    memcpy(mapping, code.data, code.len);
    ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
  }
  if (ok) {
    int64_t src[4];
    const uint64_t guard = UINT64_C(0x5ca1ab1e5ca1ab1e);
    struct {
      uint64_t before;
      double lanes[4];
      uint64_t after;
    } output = {.before = guard, .after = guard};
    memcpy(src, input, sizeof(src));
    typedef int64_t (*convert_fn_t)(const int64_t *, double *);
    convert_fn_t fn =
        (convert_fn_t)((unsigned char *)mapping + defs[symbol].off);
    ok = fn(src, output.lanes) == 0;
    for (unsigned lane = 0; ok && lane < 4; ++lane) {
      /*
       * Both the independently specified rounding cases and host C casts
       * must agree with the emitted cvtsi2sdq result bit for bit.
       */
      double reference = (double)src[lane];
      uint64_t ref_bits = 0, actual_bits = 0;
      memcpy(&ref_bits, &reference, sizeof(ref_bits));
      memcpy(&actual_bits, &output.lanes[lane], sizeof(actual_bits));
      ok = actual_bits == expected[lane] && actual_bits == ref_bits;
      if (!ok)
        fprintf(stderr,
                "[x64-obj-vec4-i64-to-f64] mode=%lld frame=%d copies=%d "
                "lane=%u input=%lld actual=0x%016llx expected=0x%016llx\n",
                (long long)mode, omit_frame_pointer, copies, lane,
                (long long)src[lane], (unsigned long long)actual_bits,
                (unsigned long long)expected[lane]);
    }
    ok &= output.before == guard && output.after == guard;
  }
  if (!ok)
    fprintf(stderr, "[x64-obj-vec4-i64-to-f64] encode: %s\n", err);
  if (mapping != MAP_FAILED)
    nyr_opt_execmem_free(mapping, code.len);
  nyr_obj_free(&code);
  nyr_ir_func_free(&ir);
  return ok;
}

int main(void) {
  /*
   * Exact signed extrema, including an out-of-range positive result which
   * correctly rounds INT64_MAX to +2^63, not a negative bit pattern.
   */
  static const int64_t signed_extremes[4] = {INT64_MIN, INT64_MAX,
                                            INT64_MIN + 1, 0};
  static const uint64_t extreme_bits[4] = {
      UINT64_C(0xc3e0000000000000), UINT64_C(0x43e0000000000000),
      UINT64_C(0xc3e0000000000000), UINT64_C(0x0000000000000000)};
  /*
   * 2^53 + 1 is halfway and rounds to even 2^53; +3 rounds to 2^53+4.
   */
  static const int64_t positive_ties[4] = {
      INT64_C(9007199254740991), INT64_C(9007199254740992),
      INT64_C(9007199254740993), INT64_C(9007199254740995)};
  static const uint64_t positive_bits[4] = {
      UINT64_C(0x433fffffffffffff), UINT64_C(0x4340000000000000),
      UINT64_C(0x4340000000000000), UINT64_C(0x4340000000000002)};
  static const int64_t negative_ties[4] = {
      -INT64_C(9007199254740991), -INT64_C(9007199254740992),
      -INT64_C(9007199254740993), -INT64_C(9007199254740995)};
  static const uint64_t negative_bits[4] = {
      UINT64_C(0xc33fffffffffffff), UINT64_C(0xc340000000000000),
      UINT64_C(0xc340000000000000), UINT64_C(0xc340000000000002)};
  /*
   * Vectorizer imm=1 (nonnegative u52) and imm=2 (signed 32-bit) still use
   * numerically identical signed qword conversion for their proven ranges.
   */
  static const int64_t u52[4] = {0, 1, INT64_C(4503599627370495),
                                 INT64_C(4503599627370496)};
  static const uint64_t u52_bits[4] = {
      UINT64_C(0x0000000000000000), UINT64_C(0x3ff0000000000000),
      UINT64_C(0x432ffffffffffffe), UINT64_C(0x4330000000000000)};
  static const int64_t i32[4] = {INT32_MIN, INT32_MAX, -1, 0};
  static const uint64_t i32_bits[4] = {
      UINT64_C(0xc1e0000000000000), UINT64_C(0x41dfffffffc00000),
      UINT64_C(0xbff0000000000000), UINT64_C(0x0000000000000000)};

  bool ok = true;
  for (int omit = 0; omit < 2; ++omit) {
    ok &= run_case(0, omit != 0, false, signed_extremes, extreme_bits);
    ok &= run_case(0, omit != 0, true, positive_ties, positive_bits);
    ok &= run_case(0, omit != 0, true, negative_ties, negative_bits);
    ok &= run_case(1, omit != 0, false, u52, u52_bits);
    ok &= run_case(2, omit != 0, true, i32, i32_bits);
  }
  if (ok)
    puts("[x64-obj-vec4-i64-to-f64] all four lanes, signed limits, rounding, "
         "copies and both stack-frame modes passed");
  return ok ? 0 : 1;
}

#else
int main(void) { return 0; }
#endif
