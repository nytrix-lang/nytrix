/*
 * Exercise direct compares through the x86-64 object machine encoder.
 */
#include "code/backend/lower/machine.h"
#include "code/backend/mach/object.h"
#include "opt.h"

typedef int64_t (*cmp_fn_t)(int64_t, int64_t);

static bool build_cmp(const ny_native_target_info_t *target, int64_t constant,
                      bool compare_params, nyr_obj_buf_t *code,
                      nyr_x64_obj_symbol_def_t *defs,
                      nyr_x64_obj_reloc_t *relocs, size_t *def_count,
                      size_t *reloc_count, char *err, size_t err_size) {
  nyr_func_t ir;
  nyr_mach_func_t mach = {0};
  nyr_opt_begin(&ir);
  ir.param_count = 2;
  ir.param_types = malloc(2 * sizeof(*ir.param_types));
  if (!ir.param_types)
    return false;
  ir.param_types[0] = ir.param_types[1] = NYIR_PARAM_I64;
  int lhs = nyr_opt_emit_imm(&ir, NYIR_LOAD_LOCAL, 0);
  int rhs = nyr_opt_emit_imm(&ir, NYIR_LOAD_LOCAL, 1);
  int bound = nyr_opt_const(&ir, constant);
  int result = nyr_opt_cmp(&ir, lhs, compare_params ? rhs : bound, NYIR_CMP_LT);
  nyr_opt_ret(&ir, result);
  bool ok = nyr_opt_verify(&ir, "machine-cmp-residency") &&
            nyr_mach_lower_nir(&ir, &mach, target->caps, err, err_size) &&
            nyr_x64_mach_append_function(code, defs, def_count, relocs,
                                         reloc_count, &mach, target,
                                         "cmp_residency", false, err, err_size);
  nyr_mach_func_free(&mach);
  nyr_ir_func_free(&ir);
  return ok;
}

/*
 * Exercise nonconstant compare/select operands under enough pressure to
 * spill, including a scheduled ALU operation between the compare and select.
 * Run native machine code, not just an assembly-string assertion.
 */
static bool check_minmax(const ny_native_target_info_t *target, nyr_cmp_t cc,
                         bool inverse, unsigned pressure) {
  nyr_func_t ir;
  nyr_mach_func_t mach = {0};
  nyr_opt_begin(&ir);
  ir.param_count = 2;
  ir.param_types = malloc(2 * sizeof(*ir.param_types));
  if (!ir.param_types) return false;
  ir.param_types[0] = ir.param_types[1] = NYIR_PARAM_I64;
  int a = nyr_opt_emit_imm(&ir, NYIR_LOAD_LOCAL, 0);
  int b = nyr_opt_emit_imm(&ir, NYIR_LOAD_LOCAL, 1);
  int values[24];
  for (unsigned i = 0; i < pressure; ++i)
    values[i] = nyr_opt_binop(&ir, NYIR_ADD_I64, i & 1 ? a : b,
                             nyr_opt_const(&ir, i + 1));
  int cond = nyr_opt_cmp(&ir, a, b, cc);
  int gap = nyr_opt_binop(&ir, NYIR_AND_I64, a, b);
  int v = nyr_opt_emit_abc(&ir, NYIR_SELECT_I64, cond,
                           inverse ? b : a, inverse ? a : b);
  v = nyr_opt_binop(&ir, NYIR_ADD_I64, v, gap);
  for (unsigned i = 0; i < pressure; ++i)
    v = nyr_opt_binop(&ir, NYIR_ADD_I64, v, values[i]);
  nyr_opt_ret(&ir, v);
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[1] = {0};
  nyr_x64_obj_reloc_t relocs[1] = {0};
  size_t def_count = 0, reloc_count = 0;
  char err[256] = {0};
  bool ok = nyr_opt_verify(&ir, "machine-minmax") &&
      nyr_mach_lower_nir(&ir, &mach, target->caps, err, sizeof(err)) &&
      nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
          &reloc_count, &mach, target, "minmax", false, err, sizeof(err));
  int symbol = ok ? nyr_x64_obj_def_index(defs, def_count, "minmax") : -1;
  ok = ok && symbol >= 0 && reloc_count == 0;
  void *mem = MAP_FAILED;
  if (ok) { mem = nyr_opt_execmem_alloc(code.len); ok = mem != MAP_FAILED; }
  if (ok) { memcpy(mem, code.data, code.len); ok = nyr_opt_execmem_protect(mem, code.len) == 0; }
  const int64_t inputs[] = {INT64_MIN, INT64_MIN + 1, -13, -1, 0, 1, 42, INT64_MAX};
  for (size_t i = 0; ok && i < sizeof(inputs)/sizeof(inputs[0]); ++i)
    for (size_t j = 0; ok && j < sizeof(inputs)/sizeof(inputs[0]); ++j) {
      int64_t x = inputs[i], y = inputs[j];
      bool pred = cc == NYIR_CMP_EQ ? x == y : cc == NYIR_CMP_NE ? x != y :
          cc == NYIR_CMP_LT ? x < y : cc == NYIR_CMP_LE ? x <= y :
          cc == NYIR_CMP_GT ? x > y : x >= y;
      uint64_t expected = (uint64_t)((pred != inverse) ? x : y) + ((uint64_t)x & (uint64_t)y);
      for (unsigned k = 0; k < pressure; ++k)
        expected += (uint64_t)(k & 1 ? x : y) + k + 1;
      cmp_fn_t fn = (cmp_fn_t)((unsigned char *)mem + defs[symbol].off);
      ok = (uint64_t)fn(x, y) == expected;
    }
  if (!ok) fprintf(stderr, "machine-minmax cc=%d inverse=%d pressure=%u: %s\n",
                   cc, inverse, pressure, err);
  if (mem != MAP_FAILED) nyr_opt_execmem_free(mem, code.len);
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  nyr_ir_func_free(&ir);
  return ok;
}

/*
 * A literal after CMP is flag-transparent in MIR, but XOR-zero is not.
 * Execute both branch directions with different allocation pressures.
 */
static bool check_branch_zero(const ny_native_target_info_t *target,
                              nyr_cmp_t cc, unsigned pressure) {
  nyr_func_t ir;
  nyr_mach_func_t mach = {0};
  nyr_opt_begin(&ir);
  ir.param_count = 2;
  ir.param_types = malloc(2 * sizeof(*ir.param_types));
  if (!ir.param_types) { nyr_ir_func_free(&ir); return false; }
  ir.param_types[0] = ir.param_types[1] = NYIR_PARAM_I64;
  int a = nyr_opt_emit_imm(&ir, NYIR_LOAD_LOCAL, 0);
  int b = nyr_opt_emit_imm(&ir, NYIR_LOAD_LOCAL, 1);
  int values[24];
  for (unsigned i = 0; i < pressure; ++i)
    values[i] = nyr_opt_binop(&ir, NYIR_XOR_I64, i & 1 ? a : b,
                             nyr_opt_const(&ir, i + 1));
  int cond = nyr_opt_cmp(&ir, a, b, cc);
  int zero = nyr_opt_const(&ir, 0);
  nyr_opt_br_if(&ir, cond, 1);
  nyr_opt_br(&ir, 2);
  nyr_opt_label(&ir, 1);
  int v = nyr_opt_binop(&ir, NYIR_ADD_I64, a, zero);
  for (unsigned i = 0; i < pressure; ++i)
    v = nyr_opt_binop(&ir, NYIR_ADD_I64, v, values[i]);
  nyr_opt_ret(&ir, v);
  nyr_opt_label(&ir, 2);
  v = nyr_opt_binop(&ir, NYIR_ADD_I64, b, zero);
  for (unsigned i = 0; i < pressure; ++i)
    v = nyr_opt_binop(&ir, NYIR_ADD_I64, v, values[i]);
  nyr_opt_ret(&ir, v);
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[1] = {0};
  nyr_x64_obj_reloc_t relocs[1] = {0};
  size_t def_count = 0, reloc_count = 0;
  char err[256] = {0};
  bool ok = nyr_opt_verify(&ir, "branch-zero") &&
      nyr_mach_lower_nir(&ir, &mach, target->caps, err, sizeof(err)) &&
      nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
          &reloc_count, &mach, target, "branch_zero", false, err, sizeof(err));
  int symbol = ok ? nyr_x64_obj_def_index(defs, def_count, "branch_zero") : -1;
  ok = ok && symbol >= 0 && reloc_count == 0;
  void *mem = MAP_FAILED;
  if (ok) { mem = nyr_opt_execmem_alloc(code.len); ok = mem != MAP_FAILED; }
  if (ok) { memcpy(mem, code.data, code.len); ok = nyr_opt_execmem_protect(mem, code.len) == 0; }
  const int64_t inputs[] = {INT64_MIN, INT64_MIN + 1, -13, -1, 0, 1, 42, INT64_MAX};
  for (size_t i = 0; ok && i < sizeof(inputs)/sizeof(inputs[0]); ++i)
    for (size_t j = 0; ok && j < sizeof(inputs)/sizeof(inputs[0]); ++j) {
      int64_t x = inputs[i], y = inputs[j];
      bool pred = cc == NYIR_CMP_EQ ? x == y : cc == NYIR_CMP_NE ? x != y :
          cc == NYIR_CMP_LT ? x < y : cc == NYIR_CMP_LE ? x <= y :
          cc == NYIR_CMP_GT ? x > y : x >= y;
      uint64_t expected = (uint64_t)(pred ? x : y);
      for (unsigned k = 0; k < pressure; ++k)
        expected += (uint64_t)(k & 1 ? x : y) ^ (k + 1);
      cmp_fn_t fn = (cmp_fn_t)((unsigned char *)mem + defs[symbol].off);
      ok = (uint64_t)fn(x, y) == expected;
    }
  if (!ok) fprintf(stderr, "branch-zero cc=%d pressure=%u: %s\n", cc, pressure, err);
  if (mem != MAP_FAILED) nyr_opt_execmem_free(mem, code.len);
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  nyr_ir_func_free(&ir);
  return ok;
}

int main(void) {
#if !defined(__x86_64__)
  return 0;
#else
  const nyr_target_request_t request = nyr_target_request_make(
      NY_NATIVE_BACKEND_X86_64, NY_NATIVE_ABI_SYSV, "x86_64-linux-gnu", false);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request))
    return 2;
  for (int cc = NYIR_CMP_EQ; cc <= NYIR_CMP_GE; ++cc)
    for (unsigned inv = 0; inv < 2; ++inv)
      for (unsigned p = 0; p <= 24; p += 8)
        if (!check_minmax(&target, (nyr_cmp_t)cc, inv != 0, p)) return 1;
  puts("[machine-minmax] 3072 signed comparison/selection cases passed");
  for (int cc = NYIR_CMP_EQ; cc <= NYIR_CMP_GE; ++cc)
    for (unsigned p = 0; p <= 24; p += 8)
      if (!check_branch_zero(&target, (nyr_cmp_t)cc, p)) return 1;
  puts("[machine-branch-zero] 1536 signed branch cases with intervening zero");

  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[1] = {0};
  nyr_x64_obj_reloc_t relocs[1] = {0};
  size_t def_count = 0, reloc_count = 0;
  char err[256] = {0};
  bool ok = build_cmp(&target, 200, false, &code, defs, relocs, &def_count,
                      &reloc_count, err, sizeof(err));
  int symbol =
      ok ? nyr_x64_obj_def_index(defs, def_count, "cmp_residency") : -1;
  ok = ok && symbol >= 0 && reloc_count == 0;
  size_t direct_imm32 = 0;
  if (ok) {
    const unsigned char *bytes = code.data + defs[symbol].off;
    for (size_t i = 0; i + 6 < defs[symbol].size; ++i)
      if ((bytes[i] & 0xf8) == 0x48 && bytes[i + 1] == 0x81 &&
          (bytes[i + 2] & 0xf8) == 0xf8 && bytes[i + 3] == 200 &&
          bytes[i + 4] == 0 && bytes[i + 5] == 0 && bytes[i + 6] == 0)
        ++direct_imm32;
    ok = direct_imm32 == 1;
  }

  void *mapping = MAP_FAILED;
  if (ok) {
    mapping = nyr_opt_execmem_alloc(code.len);
    ok = mapping != MAP_FAILED;
  }
  if (ok) {
    memcpy(mapping, code.data, code.len);
    ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
  }
  if (ok) {
    cmp_fn_t fn = (cmp_fn_t)((unsigned char *)mapping + defs[symbol].off);
    ok = fn(199, 0) == 1 && fn(200, 0) == 0 && fn(201, 0) == 0;
  }
  if (!ok)
    fprintf(stderr,
            "[machine-cmp-residency] failed: direct_imm32=%zu error=%s\n",
            direct_imm32, err[0] ? err : "runtime or assertion");
  if (mapping != MAP_FAILED)
    nyr_opt_execmem_free(mapping, code.len);
  nyr_obj_free(&code);
  return ok ? 0 : 1;
#endif
}
