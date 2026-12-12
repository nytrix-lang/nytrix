/*
 * Native arithmetic and opcode-shape regression for BMI2 shifts, signed
 * power-of-two remainders and direct-LEA/direct-RAX lowering.
 */
#include "code/backend/lower/machine.h"
#include "code/backend/lower/native.h"
#include "code/backend/mach/object.h"
#include "opt.h"
#include <limits.h>

#if defined(__linux__) && defined(__x86_64__)
static bool has_bmi2_shift(const unsigned char *p, size_t n, unsigned pp) {
  for (size_t i = 0; i + 4 < n; ++i)
    if (p[i] == 0xc4 && (p[i + 1] & 31u) == 2u &&
        (p[i + 2] & 0x83u) == (0x80u | pp) && p[i + 3] == 0xf7 &&
        (p[i + 4] & 0xc0u) == 0xc0u)
      return true;
  return false;
}

static bool check_case(const ny_native_target_info_t *target, unsigned kind,
                       int64_t constant, unsigned pressure, bool keep) {
  nyr_func_t ir;
  nyr_opt_begin(&ir);
  ir.param_count = 2;
  ir.param_types = malloc(2 * sizeof(*ir.param_types));
  if (!ir.param_types) {
    nyr_ir_func_free(&ir);
    return false;
  }
  ir.param_types[0] = ir.param_types[1] = NYIR_PARAM_I64;
  int x = nyr_opt_emit_imm(&ir, NYIR_LOAD_LOCAL, 0);
  int y = nyr_opt_emit_imm(&ir, NYIR_LOAD_LOCAL, 1);
  int carry[16];
  for (unsigned j = 0; j < pressure; ++j)
    carry[j] = nyr_opt_binop(&ir, NYIR_XOR_I64, (j & 1u) ? x : y,
                             nyr_opt_const(&ir, (int64_t)j + 1));
  int z = -1;
  if (kind == 0)
    z = nyr_opt_binop(&ir, NYIR_SHL_I64, x, y);
  else if (kind == 1)
    z = nyr_opt_binop(&ir, NYIR_SAR_I64, x, y);
  else if (kind == 2) {
    nyr_inst_t shr = nyr_opt_inst(NYIR_INLINE_ASM);
    shr.symbol = "unsigned-shift-right";
    shr.imm = -23;
    shr.a = x;
    shr.b = y;
    z = nyr_ir_emit(&ir, shr);
  } else if (kind == 3)
    z = nyr_opt_binop(&ir, NYIR_MOD_I64, x, nyr_opt_const(&ir, constant));
  else if (kind == 4)
    z = nyr_opt_binop(&ir, NYIR_MUL_I64, x, nyr_opt_const(&ir, constant));
  else
    z = nyr_opt_binop(&ir, NYIR_SHL_I64, x, nyr_opt_const(&ir, constant));
  int result = keep ? nyr_opt_binop(&ir, NYIR_XOR_I64, z, x) : z;
  for (unsigned j = 0; j < pressure; ++j)
    result = nyr_opt_binop(&ir, NYIR_ADD_I64, result, carry[j]);
  nyr_opt_ret(&ir, result);

  nyr_mach_func_t mach = {0};
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[1] = {0};
  nyr_x64_obj_reloc_t relocs[1] = {0};
  size_t nd = 0, nr = 0;
  char err[256] = {0};
  bool ok =
      nyr_opt_verify(&ir, "x64-bmi2-mod-seed") &&
      nyr_mach_lower_nir(&ir, &mach, target->caps, err, sizeof(err)) &&
      nyr_x64_mach_append_function(&code, defs, &nd, relocs, &nr, &mach, target,
                                   "x64_fast_arith", false, err, sizeof(err));
  int sym = ok ? nyr_x64_obj_def_index(defs, nd, "x64_fast_arith") : -1;
  ok = ok && sym >= 0 && nr == 0;
  const char *optout = getenv("NYTRIX_NO_X64_BMI2_VAR_SHIFT");
  bool expect_bmi2 = kind < 3 && (target->caps & NY_NATIVE_CAP_MACH_BMI2) &&
                     !(optout && *optout && strcmp(optout, "0") != 0);
  if (ok && kind < 3) {
    bool found = has_bmi2_shift(code.data, code.len,
                                kind == 0   ? 1u
                                : kind == 1 ? 2u
                                            : 3u);
    ok = found == expect_bmi2;
  }
  void *mem = MAP_FAILED;
  if (ok) {
    mem = nyr_opt_execmem_alloc(code.len);
    ok = mem != MAP_FAILED;
  }
  if (ok) {
    memcpy(mem, code.data, code.len);
    ok = nyr_opt_execmem_protect(mem, code.len) == 0;
  }
  const int64_t inputs[] = {INT64_MIN, INT64_MIN + 1, -999,     -13, -1, 0, 1,
                            13,        999,           INT64_MAX};
  const int64_t counts[] = {0, 1, 7, 8, 15, 16, 31, 32, 63, 64, 65, -1};
  for (unsigned j = 0; ok && j < 72; ++j) {
    int64_t xval = inputs[j % (sizeof(inputs) / sizeof(*inputs))];
    int64_t yval = counts[j % (sizeof(counts) / sizeof(*counts))];
    unsigned shift = (unsigned)((uint64_t)yval & 63u);
    uint64_t expected = 0;
    if (kind == 0)
      expected = (uint64_t)xval << shift;
    else if (kind == 1)
      expected = (uint64_t)(xval >> shift);
    else if (kind == 2)
      expected = (uint64_t)xval >> shift;
    else if (kind == 3)
      expected = (uint64_t)(xval % constant);
    else if (kind == 4)
      expected = (uint64_t)xval * (uint64_t)constant;
    else
      expected = (uint64_t)xval << (unsigned)constant;
    if (keep)
      expected ^= (uint64_t)xval;
    for (unsigned k = 0; k < pressure; ++k)
      expected += ((uint64_t)((k & 1u) ? xval : yval) ^ (k + 1u));
    int64_t (*fn)(int64_t, int64_t) =
        (int64_t (*)(int64_t, int64_t))((unsigned char *)mem + defs[sym].off);
    ok = (uint64_t)fn(xval, yval) == expected;
  }
  if (!ok)
    fprintf(stderr,
            "[x64-bmi2-mod-seed] kind=%u c=%lld pressure=%u keep=%d: %s\n",
            kind, (long long)constant, pressure, (int)keep,
            err[0] ? err : "shape or native arithmetic mismatch");
  if (mem != MAP_FAILED)
    nyr_opt_execmem_free(mem, code.len);
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  nyr_ir_func_free(&ir);
  return ok;
}
#endif

int main(void) {
#if !defined(__linux__) || !defined(__x86_64__)
  return 0;
#else
  const nyr_target_request_t request = nyr_target_request_make(
      NY_NATIVE_BACKEND_X86_64, NY_NATIVE_ABI_SYSV, "x86_64-linux-gnu", false);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request))
    return 1;
  for (unsigned kind = 0; kind < 6; ++kind)
    for (unsigned pressure = 0; pressure <= 16; pressure += 8)
      for (unsigned keep = 0; keep < 2; ++keep) {
        const int64_t divisors[] = {
            2, 4, 8, 256, 65536, INT64_C(1) << 30, INT64_C(1) << 31};
        unsigned cases = kind == 3 ? 7 : kind >= 4 ? 3 : 1;
        for (unsigned k = 0; k < cases; ++k) {
          int64_t constant = kind == 3 ? divisors[k] : 1LL << (k + 1);
          if (!check_case(&target, kind, constant, pressure, keep))
            return 1;
        }
      }
  puts("[x64-bmi2-mod-seed] native arithmetic and BMI2 shapes passed");
  return 0;
#endif
}
