/*
 * Focused repro: a vectorized reduction loop (VEC8_LOAD_I64 +
 * VEC8_REDUCE_ADD_I64 over a loop-carried scalar accumulator) executed
 * through the x86-64 machine form. The VM evaluates the same NYIR
 * correctly; this checks whether the machine lowering agrees.
 */
#if defined(__linux__) && defined(__x86_64__)

#include "code/backend/core/internal.h"
#include "code/backend/mach/object.h"
#include "opt.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

static nyr_mach_operand_t m_vreg(nyr_mach_reg_t reg,
                                 nyr_mach_reg_class_t cls) {
  return (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_VREG,
                              .reg_class = cls,
                              .as.reg = reg};
}

static nyr_mach_operand_t m_imm(int64_t value) {
  return (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_IMM, .as.imm = value};
}

static nyr_mach_operand_t m_block(uint32_t index) {
  return (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_BLOCK,
                              .as.block_index = index};
}

static bool m_emit(nyr_mach_func_t *mach, nyr_mach_opcode_t opcode,
                   nyr_mach_operand_t dst, nyr_mach_operand_t src0,
                   nyr_mach_operand_t src1) {
  return nyr_mach_emit(mach, (nyr_mach_inst_t){.opcode = opcode,
                                               .dst = dst,
                                               .src0 = src0,
                                               .src1 = src1});
}

static bool check_vec8_set1_machine(void) {
  nyr_func_t ir;
  nyr_opt_begin(&ir);
  int scalar = nyr_opt_const(&ir, 9);
  int zero = nyr_opt_const(&ir, 0);
  int splat = emit(&ir, NYIR_VEC8_SET1_I64, scalar, -1, -1, 0);
  int sum = emit(&ir, NYIR_VEC8_REDUCE_ADD_I64, zero, splat, -1, 0);
  nyr_opt_ret(&ir, sum);
  bool ok = nyr_opt_verify(&ir, "vec8-set1-machine");

  nyr_mach_func_t mach = {0};
  char err[256] = {0};
  ny_options opt;
  ny_options_init(&opt);
  opt.native_backend = NY_NATIVE_BACKEND_X86_64;
  const nyr_target_request_t request = nyr_target_request_make(
      opt.native_backend, opt.native_abi, opt.host_triple, opt.opt_size);
  ny_native_target_info_t target = {0};
  ok = ok && nyr_target_info_init(&target, &request) &&
       nyr_mach_lower_nir(&ir, &mach, target.caps, err, sizeof(err));

  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[2] = {0};
  nyr_x64_obj_reloc_t relocs[2] = {0};
  size_t def_count = 0, reloc_count = 0;
  ny_native_target_info_t avx_only = target;
  avx_only.caps &= ~NY_NATIVE_CAP_MACH_AVX2;
  ok = ok && nyr_x64_mach_append_function(
                 &code, defs, &def_count, relocs, &reloc_count, &mach,
                 &avx_only, "vec8_set1_machine", false, err, sizeof(err));
  int symbol = ok ? nyr_x64_obj_def_index(defs, def_count,
                                           "vec8_set1_machine")
                  : -1;
  ok = ok && symbol >= 0 && reloc_count == 0;
  void *mapping = MAP_FAILED;
  if (ok) {
    mapping = nyr_opt_execmem_alloc(code.len);
    ok = mapping != MAP_FAILED;
  }
  if (ok) {
    memcpy(mapping, code.data, code.len);
    ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
  }
  int64_t result = -1;
  if (ok) {
    typedef int64_t (*fn_t)(void);
    fn_t fn = (fn_t)((unsigned char *)mapping + defs[symbol].off);
    result = fn();
    ok = result == 36;
  }
  if (!ok)
    fprintf(stderr, "[vec8-set1-machine] result=%lld (%s)\n",
            (long long)result, err[0] ? err : "expected 36");
  if (mapping != MAP_FAILED)
    nyr_opt_execmem_free(mapping, code.len);
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  nyr_ir_func_free(&ir);
  if (ok)
    puts("[vec8-set1-machine] AVX-only splat and reduction execute correctly");
  return ok;
}

static bool check_vec8_bitwise_avx_machine(void) {
  ny_options opt;
  ny_options_init(&opt);
  opt.native_backend = NY_NATIVE_BACKEND_X86_64;
  const nyr_target_request_t request = nyr_target_request_make(
      opt.native_backend, opt.native_abi, opt.host_triple, opt.opt_size);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request) ||
      !(target.caps & NY_NATIVE_CAP_MACH_AVX)) {
    puts("[vec8-bitwise-avx] skipped: host has no AVX");
    return true;
  }

  nyr_func_t ir;
  nyr_opt_begin(&ir);
  int nine = nyr_opt_const(&ir, 9);
  int three = nyr_opt_const(&ir, 3);
  int zero = nyr_opt_const(&ir, 0);
  int a = emit(&ir, NYIR_VEC8_SET1_I64, nine, -1, -1, 0);
  int b = emit(&ir, NYIR_VEC8_SET1_I64, three, -1, -1, 0);
  int and_v = emit(&ir, NYIR_VEC8_AND_I64, a, b, -1, 0);
  int or_v = emit(&ir, NYIR_VEC8_OR_I64, a, b, -1, 0);
  int xor_v = emit(&ir, NYIR_VEC8_XOR_I64, a, b, -1, 0);
  int and_sum = emit(&ir, NYIR_VEC8_REDUCE_ADD_I64, zero, and_v, -1, 0);
  int or_sum = emit(&ir, NYIR_VEC8_REDUCE_ADD_I64, and_sum, or_v, -1, 0);
  int result = emit(&ir, NYIR_VEC8_REDUCE_ADD_I64, or_sum, xor_v, -1, 0);
  nyr_opt_ret(&ir, result);

  char err[256] = {0};
  nyr_mach_func_t mach = {0};
  bool ok = nyr_opt_verify(&ir, "vec8-bitwise-avx") &&
            nyr_mach_lower_nir(&ir, &mach, target.caps, err, sizeof(err));
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[2] = {0};
  nyr_x64_obj_reloc_t relocs[2] = {0};
  size_t def_count = 0, reloc_count = 0;
  ny_native_target_info_t avx_only = target;
  avx_only.caps &= ~NY_NATIVE_CAP_MACH_AVX2;
  ok = ok && nyr_x64_mach_append_function(
                 &code, defs, &def_count, relocs, &reloc_count, &mach,
                 &avx_only, "vec8_bitwise_avx", false, err, sizeof(err));
  int symbol = ok ? nyr_x64_obj_def_index(defs, def_count,
                                           "vec8_bitwise_avx")
                  : -1;
  void *mapping = MAP_FAILED;
  if (ok && symbol >= 0 && reloc_count == 0) {
    mapping = nyr_opt_execmem_alloc(code.len);
    ok = mapping != MAP_FAILED;
  } else {
    ok = false;
  }
  if (ok) {
    memcpy(mapping, code.data, code.len);
    ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
  }
  int64_t actual = -1;
  if (ok) {
    typedef int64_t (*fn_t)(void);
    fn_t fn = (fn_t)((unsigned char *)mapping + defs[symbol].off);
    actual = fn();
    ok = actual == 88;
  }
  if (!ok)
    fprintf(stderr, "[vec8-bitwise-avx] result=%lld (%s)\n",
            (long long)actual, err[0] ? err : "expected 88");
  if (!ok)
    nyr_mach_dump(&mach, stderr);
  if (mapping != MAP_FAILED)
    nyr_opt_execmem_free(mapping, code.len);
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  nyr_ir_func_free(&ir);
  if (ok)
    puts("[vec8-bitwise-avx] AVX1 bitwise ops preserve all i64 lane bits");
  return ok;
}

static bool check_vec8_add_avx1_fallback(void) {
  ny_options opt;
  ny_options_init(&opt);
  opt.native_backend = NY_NATIVE_BACKEND_X86_64;
  const nyr_target_request_t request = nyr_target_request_make(
      opt.native_backend, opt.native_abi, opt.host_triple, opt.opt_size);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request) ||
      !(target.caps & NY_NATIVE_CAP_MACH_AVX)) {
    puts("[vec8-avx1-add] skipped: host has no AVX");
    return true;
  }

  nyr_func_t ir;
  nyr_opt_begin(&ir);
  int scalar = nyr_opt_const(&ir, 1);
  int other_scalar = nyr_opt_const(&ir, 2);
  int zero = nyr_opt_const(&ir, 0);
  int a = emit(&ir, NYIR_VEC8_SET1_I64, scalar, -1, -1, 0);
  int b = emit(&ir, NYIR_VEC8_SET1_I64, other_scalar, -1, -1, 0);
  int sum = emit(&ir, NYIR_VEC8_ADD_I64, a, b, -1, 0);
  int diff = emit(&ir, NYIR_VEC8_SUB_I64, b, a, -1, 0);
  int reduced = emit(&ir, NYIR_VEC8_REDUCE_ADD_I64, zero, sum, -1, 0);
  int diff_reduced =
      emit(&ir, NYIR_VEC8_REDUCE_ADD_I64, zero, diff, -1, 0);
  int result = emit(&ir, NYIR_ADD_I64, reduced, diff_reduced, -1, 0);
  nyr_opt_ret(&ir, result);

  char err[256] = {0};
  nyr_mach_func_t mach = {0};
  bool lowered = nyr_opt_verify(&ir, "vec8-avx1-add") &&
                 nyr_mach_lower_nir(&ir, &mach, target.caps, err,
                                    sizeof(err));
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[2] = {0};
  nyr_x64_obj_reloc_t relocs[2] = {0};
  size_t def_count = 0, reloc_count = 0;
  ny_native_target_info_t avx_only = target;
  avx_only.caps &= ~NY_NATIVE_CAP_MACH_AVX2;
  bool ok = lowered && nyr_x64_mach_append_function(
      &code, defs, &def_count, relocs, &reloc_count, &mach, &avx_only,
      "vec8_add_avx1_fallback", false, err, sizeof(err));
  int symbol = ok ? nyr_x64_obj_def_index(defs, def_count,
                                           "vec8_add_avx1_fallback")
                  : -1;
  void *mapping = MAP_FAILED;
  if (ok && symbol >= 0 && reloc_count == 0) {
    mapping = nyr_opt_execmem_alloc(code.len);
    ok = mapping != MAP_FAILED;
  } else {
    ok = false;
  }
  if (ok) {
    memcpy(mapping, code.data, code.len);
    ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
  }
  int64_t actual = -1;
  if (ok) {
    typedef int64_t (*fn_t)(void);
    fn_t fn = (fn_t)((unsigned char *)mapping + defs[symbol].off);
    actual = fn();
    ok = actual == 16;
  }
  if (!ok)
    fprintf(stderr, "[vec8-avx1-add] result=%lld (%s)\n",
            (long long)actual, err[0] ? err : "expected 16");
  if (!ok && lowered)
    nyr_mach_dump(&mach, stderr);
  if (mapping != MAP_FAILED)
    nyr_opt_execmem_free(mapping, code.len);
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  nyr_ir_func_free(&ir);
  if (ok)
    puts("[vec8-avx1-add] AVX1 plus SSE2 add/sub fallback executes correctly");
  return ok;
}

static bool check_v256_f64_requires_avx(void) {
  ny_options opt;
  ny_options_init(&opt);
  opt.native_backend = NY_NATIVE_BACKEND_X86_64;
  const nyr_target_request_t request = nyr_target_request_make(
      opt.native_backend, opt.native_abi, opt.host_triple, opt.opt_size);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request))
    return false;

  nyr_mach_func_t mach = {0};
  nyr_mach_reg_t address, vector;
  uint32_t block;
  char err[256] = {0};
  bool ok = nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_PTR, &address) &&
            nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_V256_F64, &vector) &&
            nyr_mach_begin_block(&mach, 0, &block) && block == 0 &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_COPY,
                                      .dst = {.kind = NYR_MACH_OPERAND_VREG,
                                              .reg_class = NYR_MACH_REGCLASS_GPR,
                                              .as.reg = address},
                                      .src0 = {.kind = NYR_MACH_OPERAND_IMM,
                                               .as.imm = 0},
                                  }) &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_LOAD,
                                      .dst = {.kind = NYR_MACH_OPERAND_VREG,
                                              .reg_class = NYR_MACH_REGCLASS_VECTOR,
                                              .as.reg = vector},
                                      .src0 = {.kind = NYR_MACH_OPERAND_VREG,
                                               .reg_class = NYR_MACH_REGCLASS_GPR,
                                               .as.reg = address},
                                  }) &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_RET,
                                      .src0 = {.kind = NYR_MACH_OPERAND_IMM,
                                               .as.imm = 0},
                                      .effects = NYR_MACH_EFFECT_CONTROL,
                                  });
  if (!ok) {
    nyr_mach_func_free(&mach);
    return false;
  }
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[2] = {0};
  nyr_x64_obj_reloc_t relocs[2] = {0};
  size_t def_count = 0, reloc_count = 0;
  ny_native_target_info_t sse_only = target;
  sse_only.caps &= ~(NY_NATIVE_CAP_MACH_AVX | NY_NATIVE_CAP_MACH_AVX2);
  bool accepted = nyr_x64_mach_append_function(
      &code, defs, &def_count, relocs, &reloc_count, &mach, &sse_only,
      "v256_f64_without_avx", false, err, sizeof(err));
  ok = !accepted && strstr(err, "requires AVX") != NULL;
  if (!ok)
    fprintf(stderr, "[vec8-avx-gate] V256_F64 accepted without AVX (%s)\n",
            err[0] ? err : "no diagnostic");
  else
    puts("[vec8-avx-gate] V256_F64 rejected without AVX");
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  return ok;
}

static bool check_v256_fma_requires_fma(void) {
  ny_options opt;
  ny_options_init(&opt);
  opt.native_backend = NY_NATIVE_BACKEND_X86_64;
  const nyr_target_request_t request = nyr_target_request_make(
      opt.native_backend, opt.native_abi, opt.host_triple, opt.opt_size);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request))
    return false;

  nyr_mach_func_t mach = {0};
  nyr_mach_reg_t a, b, c, result;
  uint32_t block;
  char err[256] = {0};
  bool ok =
      nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_V256_F64, &a) &&
      nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_V256_F64, &b) &&
      nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_V256_F64, &c) &&
      nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_V256_F64, &result) &&
      nyr_mach_begin_block(&mach, 0, &block) && block == 0 &&
      nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                .opcode = NYR_MACH_FMA,
                                .dst = {.kind = NYR_MACH_OPERAND_VREG,
                                        .reg_class = NYR_MACH_REGCLASS_VECTOR,
                                        .as.reg = result},
                                .src0 = {.kind = NYR_MACH_OPERAND_VREG,
                                         .reg_class = NYR_MACH_REGCLASS_VECTOR,
                                         .as.reg = a},
                                .src1 = {.kind = NYR_MACH_OPERAND_VREG,
                                         .reg_class = NYR_MACH_REGCLASS_VECTOR,
                                         .as.reg = b},
                                .src2 = {.kind = NYR_MACH_OPERAND_VREG,
                                         .reg_class = NYR_MACH_REGCLASS_VECTOR,
                                         .as.reg = c},
                            }) &&
      nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                .opcode = NYR_MACH_RET,
                                .src0 = {.kind = NYR_MACH_OPERAND_IMM,
                                         .as.imm = 0},
                                .effects = NYR_MACH_EFFECT_CONTROL,
                            });
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[2] = {0};
  nyr_x64_obj_reloc_t relocs[2] = {0};
  size_t def_count = 0, reloc_count = 0;
  ny_native_target_info_t no_fma = target;
  no_fma.caps |= NY_NATIVE_CAP_MACH_AVX;
  no_fma.caps &= ~NY_NATIVE_CAP_MACH_FMA;
  bool accepted = ok && nyr_x64_mach_append_function(
                            &code, defs, &def_count, relocs, &reloc_count,
                            &mach, &no_fma, "v256_fma_without_fma", false,
                            err, sizeof(err));
  ok = ok && !accepted && strstr(err, "requires FMA") != NULL;
  if (!ok)
    fprintf(stderr, "[vec8-fma-gate] V256_F64 FMA accepted without FMA (%s)\n",
            err[0] ? err : "no diagnostic");
  else
    puts("[vec8-fma-gate] V256_F64 FMA rejected without FMA");
  nyr_obj_free(&code);
  memset(&code, 0, sizeof(code));
  ny_native_target_info_t no_avx = target;
  no_avx.caps &= ~(NY_NATIVE_CAP_MACH_AVX | NY_NATIVE_CAP_MACH_AVX2);
  no_avx.caps |= NY_NATIVE_CAP_MACH_FMA;
  err[0] = '\0';
  accepted = ok && nyr_x64_mach_append_function(
                        &code, defs, &def_count, relocs, &reloc_count, &mach,
                        &no_avx, "v256_fma_without_avx", false, err,
                        sizeof(err));
  ok = ok && !accepted && strstr(err, "requires AVX") != NULL;
  if (!ok)
    fprintf(stderr, "[vec8-fma-gate] vector FMA accepted without AVX (%s)\n",
            err[0] ? err : "no diagnostic");
  else
    puts("[vec8-fma-gate] vector FMA rejected without AVX");
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  return ok;
}

/*
 * Preserve every lane of a vector PHI across a real loop backedge. The four
 * distinct input lanes make a low-lane-only carry visibly incorrect.
 */
static bool check_vector_phi_carry(void) {
  nyr_mach_func_t mach = {0};
  nyr_mach_regalloc_t alloc = {0};
  nyr_mach_reg_t pointer, initial, phi, iv, next_vec, next_iv, one, limit;
  nyr_mach_reg_t condition, result, zero;
  uint32_t entry, header, body, latch, exit;
  char err[256] = {0};
  nyr_mach_operand_t lanes_operand;
  int64_t lanes[4] = {1, 2, 3, 4};
  lanes_operand = (nyr_mach_operand_t){
      .kind = NYR_MACH_OPERAND_IMM,
      .as.imm = (int64_t)(intptr_t)lanes,
  };
  bool ok = nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_PTR, &pointer) &&
            nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_V256_I64, &initial) &&
            nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_V256_I64, &phi) &&
            nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &iv) &&
            nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_V256_I64, &next_vec) &&
            nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &next_iv) &&
            nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &one) &&
            nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &limit) &&
            nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &condition) &&
            nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &result) &&
            nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &zero) &&
            nyr_mach_begin_block(&mach, 0, &entry) && entry == 0 &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_COPY,
                                      .dst = m_vreg(pointer, NYR_MACH_REGCLASS_GPR),
                                      .src0 = lanes_operand,
                                  }) &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_LOAD,
                                      .dst = {.kind = NYR_MACH_OPERAND_VREG,
                                              .reg_class = NYR_MACH_REGCLASS_VECTOR,
                                              .as.reg = initial},
                                      .src0 = m_vreg(pointer, NYR_MACH_REGCLASS_GPR),
                                      .effects = NYR_MACH_EFFECT_READ_MEMORY,
                                  }) &&
            m_emit(&mach, NYR_MACH_COPY, m_vreg(iv, NYR_MACH_REGCLASS_GPR),
                   m_imm(0), (nyr_mach_operand_t){0}) &&
            m_emit(&mach, NYR_MACH_COPY, m_vreg(one, NYR_MACH_REGCLASS_GPR),
                   m_imm(1), (nyr_mach_operand_t){0}) &&
            m_emit(&mach, NYR_MACH_COPY, m_vreg(limit, NYR_MACH_REGCLASS_GPR),
                   m_imm(5), (nyr_mach_operand_t){0}) &&
            m_emit(&mach, NYR_MACH_COPY, m_vreg(zero, NYR_MACH_REGCLASS_GPR),
                   m_imm(0), (nyr_mach_operand_t){0}) &&
            m_emit(&mach, NYR_MACH_COPY,
                   m_vreg(phi, NYR_MACH_REGCLASS_VECTOR),
                   m_vreg(initial, NYR_MACH_REGCLASS_VECTOR),
                   (nyr_mach_operand_t){0}) &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_BR,
                                      .src1 = m_block(1),
                                      .effects = NYR_MACH_EFFECT_CONTROL,
                                  }) &&
            nyr_mach_begin_block(&mach, 1, &header) && header == 1 &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_CMP,
                                      .dst = m_vreg(condition, NYR_MACH_REGCLASS_GPR),
                                      .src0 = m_vreg(iv, NYR_MACH_REGCLASS_GPR),
                                      .src1 = m_vreg(limit, NYR_MACH_REGCLASS_GPR),
                                      .condition = NYR_MACH_COND_LT,
                                  }) &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_BR_IF,
                                      .src0 = m_vreg(condition, NYR_MACH_REGCLASS_GPR),
                                      .src1 = m_block(2),
                                      .effects = NYR_MACH_EFFECT_CONTROL,
                                  }) &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_BR,
                                      .src1 = m_block(4),
                                      .effects = NYR_MACH_EFFECT_CONTROL,
                                  }) &&
            nyr_mach_begin_block(&mach, 2, &body) && body == 2 &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_ADD,
                                      .dst = {.kind = NYR_MACH_OPERAND_VREG,
                                              .reg_class = NYR_MACH_REGCLASS_VECTOR,
                                              .as.reg = next_vec},
                                      .src0 = {.kind = NYR_MACH_OPERAND_VREG,
                                               .reg_class = NYR_MACH_REGCLASS_VECTOR,
                                               .as.reg = phi},
                                      .src1 = {.kind = NYR_MACH_OPERAND_VREG,
                                               .reg_class = NYR_MACH_REGCLASS_VECTOR,
                                               .as.reg = initial},
                                  }) &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_ADD,
                                      .dst = m_vreg(next_iv, NYR_MACH_REGCLASS_GPR),
                                      .src0 = m_vreg(iv, NYR_MACH_REGCLASS_GPR),
                                      .src1 = m_vreg(one, NYR_MACH_REGCLASS_GPR),
                                  }) &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_BR,
                                      .src1 = m_block(3),
                                      .effects = NYR_MACH_EFFECT_CONTROL,
                                  }) &&
            nyr_mach_begin_block(&mach, 3, &latch) && latch == 3 &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_COPY,
                                      .dst = {.kind = NYR_MACH_OPERAND_VREG,
                                              .reg_class = NYR_MACH_REGCLASS_VECTOR,
                                              .as.reg = phi},
                                      .src0 = {.kind = NYR_MACH_OPERAND_VREG,
                                               .reg_class = NYR_MACH_REGCLASS_VECTOR,
                                               .as.reg = next_vec},
                                  }) &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_COPY,
                                      .dst = m_vreg(iv, NYR_MACH_REGCLASS_GPR),
                                      .src0 = m_vreg(next_iv, NYR_MACH_REGCLASS_GPR),
                                  }) &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_BR,
                                      .src1 = m_block(1),
                                      .effects = NYR_MACH_EFFECT_CONTROL,
                                  }) &&
            nyr_mach_begin_block(&mach, 4, &exit) && exit == 4 &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_REDUCE_ADD,
                                      .dst = m_vreg(result, NYR_MACH_REGCLASS_GPR),
                                      .src0 = m_vreg(zero, NYR_MACH_REGCLASS_GPR),
                                      .src1 = {.kind = NYR_MACH_OPERAND_VREG,
                                               .reg_class = NYR_MACH_REGCLASS_VECTOR,
                                               .as.reg = phi},
                                  }) &&
            nyr_mach_emit(&mach, (nyr_mach_inst_t){
                                      .opcode = NYR_MACH_RET,
                                      .src0 = m_vreg(result, NYR_MACH_REGCLASS_GPR),
                                      .effects = NYR_MACH_EFFECT_CONTROL,
                                  }) &&
            nyr_mach_verify(&mach, 0, err, sizeof(err));
  ny_options opt;
  ny_options_init(&opt);
  opt.native_backend = NY_NATIVE_BACKEND_X86_64;
  const nyr_target_request_t request = nyr_target_request_make(
      opt.native_backend, opt.native_abi, opt.host_triple, opt.opt_size);
  ny_native_target_info_t target = {0};
  ok = ok && nyr_target_info_init(&target, &request);
  if (ok && !(target.caps & NY_NATIVE_CAP_MACH_AVX)) {
    puts("[vec8-vector-phi-carry] skipped: host has no AVX");
    nyr_mach_func_free(&mach);
    return true;
  }

  const char *prior = getenv("NYTRIX_VECTOR_LOOP_CARRY");
  char *saved = prior ? strdup(prior) : NULL;
  bool had_prior = prior != NULL;
  ok = ok && (!had_prior || saved) &&
       nyr_opt_unsetenv("NYTRIX_VECTOR_LOOP_CARRY") == 0 &&
       nyr_mach_regalloc_build_class(&mach, NYR_MACH_REGCLASS_VECTOR, 14,
                                     &alloc);
  const nyr_mach_live_segment_t *carry = NULL;
  for (uint32_t v = 0; ok && v < mach.vreg_len; ++v) {
    if (mach.vreg_types[v] != NYR_MACH_TYPE_V256_I64 || v != phi)
      continue;
    const nyr_mach_live_segment_t *candidate =
        nyr_mach_regalloc_segment_at(&alloc, v, mach.blocks[1].first_inst);
    if (candidate && candidate->carried) {
      carry = candidate;
      break;
    }
  }
  ok = ok && carry && carry->carried && carry->color >= 0;

  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[2] = {0};
  nyr_x64_obj_reloc_t relocs[2] = {0};
  size_t def_count = 0, reloc_count = 0;
  ok = ok && nyr_x64_mach_append_function(
                 &code, defs, &def_count, relocs, &reloc_count, &mach,
                 &target, "vec8_vector_phi_carry", false, err, sizeof(err));
  int symbol = ok ? nyr_x64_obj_def_index(defs, def_count,
                                           "vec8_vector_phi_carry")
                  : -1;
  void *mapping = MAP_FAILED;
  if (ok && symbol >= 0 && reloc_count == 0) {
    mapping = nyr_opt_execmem_alloc(code.len);
    ok = mapping != MAP_FAILED;
  } else {
    ok = false;
  }
  if (ok) {
    memcpy(mapping, code.data, code.len);
    ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
  }
  int64_t actual = -1;
  if (ok) {
    typedef int64_t (*fn_t)(void);
    fn_t fn = (fn_t)((unsigned char *)mapping + defs[symbol].off);
    actual = fn();
    ok = actual == 60;
  }
  if (had_prior)
    nyr_opt_setenv("NYTRIX_VECTOR_LOOP_CARRY", saved);
  else
    nyr_opt_unsetenv("NYTRIX_VECTOR_LOOP_CARRY");
  if (!ok)
    fprintf(stderr,
            "[vec8-vector-phi-carry] result=%lld carry=%p/%d/%d (%s)\n",
            (long long)actual, (const void *)carry,
            carry ? carry->carried : -1, carry ? carry->spill : -1,
            err[0] ? err : "expected all four lanes preserved (sum 60)");
  if (!ok) {
    nyr_mach_dump(&mach, stderr);
    for (size_t i = 0; i < alloc.segment_len; ++i) {
      const nyr_mach_live_segment_t *seg = &alloc.segments[i];
      fprintf(stderr, "  alloc v%u type=%d b%u [%zu,%zu] c%d carried=%d "
                      "spill=%d reload=%d\n",
              seg->vreg, mach.vreg_types[seg->vreg], seg->block, seg->start,
              seg->end, seg->color, seg->carried, seg->spill, seg->reload);
    }
  }
  else
    puts("[vec8-vector-phi-carry] all four lanes survive five loop backedges");
  free(saved);
  if (mapping != MAP_FAILED)
    nyr_opt_execmem_free(mapping, code.len);
  nyr_obj_free(&code);
  nyr_mach_regalloc_free(&alloc);
  nyr_mach_func_free(&mach);
  return ok;
}

/*
 * Check each lane independently: a reduction could hide lane swaps or
 * compensating errors. Unsigned C multiplication defines wrapping exactly.
 */
static bool check_vec8_uniform_mul(void) {
  const nyr_target_request_t request = nyr_target_request_make(
      NY_NATIVE_BACKEND_X86_64, NY_NATIVE_ABI_SYSV, "x86_64-linux-gnu", false);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request))
    return false;
  if (!(target.caps & NY_NATIVE_CAP_MACH_AVX2)) {
    puts("[vec8-uniform-mul] skipped: host has no AVX2");
    return true;
  }
  const int64_t constants[] = {0, 1, 2, 3, 5, 7, 8, 9, 17, 31, 33, 11,
                              6, 10, 12, 14, 24, 28, 40, 56, 72, 96, 120,
                              -1, -2, -3, -6, -40, INT64_MIN, INT64_MAX};
  const uint64_t lanes[4] = {UINT64_MAX, UINT64_C(0x8000000000000001),
                             UINT64_C(0x123456789abcdef0), 7};
  const uint64_t other[4] = {3, 5, UINT64_MAX, UINT64_C(0x100000001)};
  const uint64_t signed_lanes[4] = {(uint64_t)(int64_t)INT32_MIN,
                                    (uint64_t)(int64_t)-1, 0, INT32_MAX};
  const uint64_t signed_other[4] = {(uint64_t)(int64_t)-1, INT32_MAX,
                                    (uint64_t)(int64_t)INT32_MIN, INT32_MAX};
  for (size_t k = 0; k <= sizeof(constants) / sizeof(constants[0]) + 1; ++k) {
    bool uniform = k < sizeof(constants) / sizeof(constants[0]);
    bool signed_i32 = k == sizeof(constants) / sizeof(constants[0]) + 1;
    for (unsigned reverse = 0; reverse < 2; ++reverse) {
      nyr_func_t ir;
      nyr_opt_begin(&ir);
      ir.param_count = 3;
      ir.param_types = calloc(3, sizeof(*ir.param_types));
      if (!ir.param_types) {
        nyr_ir_func_free(&ir);
        return false;
      }
      for (unsigned i = 0; i < 3; ++i)
        ir.param_types[i] = NYIR_PARAM_I64;
      int src = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 0);
      int rhs = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 1);
      int dst = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 2);
      int a = emit(&ir, NYIR_VEC8_LOAD_I64, src, -1, -1, 0);
      int b = uniform ? emit(&ir, NYIR_VEC8_SET1_I64,
                             nyr_opt_const(&ir, constants[k]), -1, -1, 0)
                      : emit(&ir, NYIR_VEC8_LOAD_I64, rhs, -1, -1, 0);
      int product = emit(&ir, NYIR_VEC8_MUL_I64, reverse ? b : a,
                         reverse ? a : b, -1, signed_i32 ? 2 : 0);
      emit(&ir, NYIR_VEC8_STORE_I64, dst, product, -1, 0);
      nyr_opt_ret(&ir, nyr_opt_const(&ir, 0));
      nyr_mach_func_t mach = {0};
      nyr_obj_buf_t code = {0};
      nyr_x64_obj_symbol_def_t defs[2] = {0};
      nyr_x64_obj_reloc_t relocs[2] = {0};
      size_t def_count = 0, reloc_count = 0;
      char err[256] = {0};
      bool ok = nyr_opt_verify(&ir, "vec8-uniform-mul") &&
                nyr_mach_lower_nir(&ir, &mach, target.caps, err, sizeof(err)) &&
                nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
                    &reloc_count, &mach, &target, "vec8_uniform_mul", false,
                    err, sizeof(err));
      int symbol = ok ? nyr_x64_obj_def_index(defs, def_count,
                                             "vec8_uniform_mul") : -1;
      void *mapping = MAP_FAILED;
      if (ok && symbol >= 0 && reloc_count == 0)
        mapping = nyr_opt_execmem_alloc(code.len);
      ok = ok && mapping != MAP_FAILED;
      if (ok) {
        memcpy(mapping, code.data, code.len);
        ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
      }
      if (ok) {
        uint64_t output[6] = {42, 0, 0, 0, 0, 43};
        typedef int64_t (*fn_t)(const uint64_t *, const uint64_t *, uint64_t *);
        fn_t fn = (fn_t)((unsigned char *)mapping + defs[symbol].off);
        const uint64_t *lhs = signed_i32 ? signed_lanes : lanes;
        const uint64_t *rhs_values = signed_i32 ? signed_other : other;
        ok = fn(lhs, rhs_values, output + 1) == 0 &&
             output[0] == 42 && output[5] == 43;
        for (unsigned i = 0; i < 4; ++i) {
          uint64_t expected = lhs[i] * (uniform ? (uint64_t)constants[k]
                                                : rhs_values[i]);
          if (output[i + 1] != expected) {
            fprintf(stderr, "[vec8-uniform-mul] case=%zu reverse=%u lane=%u "
                    "actual=%llx expected=%llx\n", k, reverse, i,
                    (unsigned long long)output[i + 1],
                    (unsigned long long)expected);
            ok = false;
          }
        }
      }
      if (!ok)
        fprintf(stderr, "[vec8-uniform-mul] case=%zu reverse=%u (%s)\n",
                k, reverse, err);
      if (mapping != MAP_FAILED)
        nyr_opt_execmem_free(mapping, code.len);
      nyr_obj_free(&code);
      nyr_mach_func_free(&mach);
      nyr_ir_func_free(&ir);
      if (!ok)
        return false;
    }
  }
  puts("[vec8-uniform-mul] wrapping products preserve all lanes in both orders");
  return true;
}

/*
 * Check both operand orders and reject a mask that permits byte carries.
 * Keeping an intermediate live must also prevent the destructive fusion.
 */
static bool check_vec8_byte_sum(void) {
  const nyr_target_request_t request = nyr_target_request_make(
      NY_NATIVE_BACKEND_X86_64, NY_NATIVE_ABI_SYSV, "x86_64-linux-gnu", false);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request))
    return false;
  if (!(target.caps & NY_NATIVE_CAP_MACH_AVX2))
    return true;
  uint64_t lanes[4] = {UINT64_MAX, UINT64_C(0x123456789abcdef0),
                             UINT64_C(0x8000000080808080), 0};
  for (unsigned mode = 0; mode < 9; ++mode) {
    nyr_func_t ir;
    nyr_opt_begin(&ir);
    ir.param_count = 2;
    ir.param_types = calloc(2, sizeof(*ir.param_types));
    if (!ir.param_types) {
      nyr_ir_func_free(&ir);
      return false;
    }
    ir.param_types[0] = ir.param_types[1] = NYIR_PARAM_I64;
    int src = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 0);
    int dst = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 1);
    if (mode == 8) {
      /*
       * A four-lane f64 shuffle makes vector register residency ineligible.
       * Keep the integer population count on its spill-home path, without
       * changing the final output or requiring a special encoder option.
       */
      int fv = emit(&ir, NYIR_VEC4_LOAD_F64, src, -1, -1, 0);
      int sh = emit(&ir, NYIR_VEC4_SHUFFLE_F64, fv, -1, -1, 0x1b);
      emit(&ir, NYIR_VEC4_STORE_F64, dst, sh, -1, 0);
    }
    int v = emit(&ir, NYIR_VEC8_LOAD_I64, src, -1, -1, 0);
    uint64_t mask = mode == 2 ? UINT64_C(0xffffffff) : UINT64_C(0x0f0f0f0f);
    int m = emit(&ir, NYIR_VEC8_SET1_I64, nyr_opt_const(&ir, mask), -1, -1, 0);
    int k = emit(&ir, NYIR_VEC8_SET1_I64, nyr_opt_const(&ir, 0x01010101), -1, -1, 0);
    int lo = emit(&ir, NYIR_VEC8_SET1_I64, nyr_opt_const(&ir, UINT64_C(0xffffffff)), -1, -1, 0);
    if (mode >= 4) {
      int m55 = emit(&ir, NYIR_VEC8_SET1_I64, nyr_opt_const(&ir, 0x55555555), -1, -1, 0);
      int m33 = emit(&ir, NYIR_VEC8_SET1_I64, nyr_opt_const(&ir, 0x33333333), -1, -1, 0);
      int initial = mode == 7 ? emit(&ir, NYIR_VEC8_SET1_I64,
          nyr_opt_const(&ir, UINT64_C(0x1ffffffff)), -1, -1, 0) : lo;
      v = emit(&ir, NYIR_VEC8_AND_I64, v, initial, -1, 0);
      int shift = emit(&ir, NYIR_VEC8_SHR_I64, v, -1, -1, 1);
      int rhs = emit(&ir, NYIR_VEC8_AND_I64, shift, m55, -1, 0);
      v = emit(&ir, NYIR_VEC8_SUB_I64, v, rhs, -1, 0);
      if (mode == 6)
        emit(&ir, NYIR_VEC8_STORE_I64, dst, v, -1, 0);
      int left = emit(&ir, NYIR_VEC8_AND_I64, v, m33, -1, 0);
      shift = emit(&ir, NYIR_VEC8_SHR_I64, v, -1, -1, 2);
      int right = emit(&ir, NYIR_VEC8_AND_I64, m33, shift, -1, 0);
      v = emit(&ir, NYIR_VEC8_ADD_I64, mode == 5 ? right : left,
               mode == 5 ? left : right, -1, 0);
      shift = emit(&ir, NYIR_VEC8_SHR_I64, v, -1, -1, 4);
      v = emit(&ir, NYIR_VEC8_ADD_I64, v, shift, -1, 0);
    }
    int bytes = emit(&ir, NYIR_VEC8_AND_I64, v, m, -1, 0);
    int product = emit(&ir, NYIR_VEC8_MUL_I64, mode == 1 ? k : bytes,
                       mode == 1 ? bytes : k, -1, 0);
    int masked = emit(&ir, NYIR_VEC8_AND_I64, product, lo, -1, 0);
    int sum = emit(&ir, NYIR_VEC8_SHR_I64, masked, -1, -1, 24);
    if (mode == 3)
      emit(&ir, NYIR_VEC8_STORE_I64, dst, product, -1, 0);
    emit(&ir, NYIR_VEC8_STORE_I64, dst, sum, -1, 0);
    nyr_opt_ret(&ir, nyr_opt_const(&ir, 0));
    nyr_mach_func_t mach = {0};
    nyr_obj_buf_t code = {0};
    nyr_x64_obj_symbol_def_t defs[2] = {0};
    nyr_x64_obj_reloc_t relocs[2] = {0};
    size_t def_count = 0, reloc_count = 0;
    char err[256] = {0};
    bool ok = nyr_opt_verify(&ir, "vec8-byte-sum") &&
              nyr_mach_lower_nir(&ir, &mach, target.caps, err, sizeof(err));
    bool fused = false, full = false;
    if (ok)
      for (size_t i = 0; i < mach.inst_len; ++i) {
        fused |= mach.insts[i].opcode == NYR_MACH_VBYTE_SUM;
        full |= mach.insts[i].opcode == NYR_MACH_VPOPCOUNT32;
      }
    ok = ok && full == (mode == 4 || mode == 5 || mode == 8) &&
         fused == (mode < 2 || mode == 6 || mode == 7) &&
         nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
             &reloc_count, &mach, &target, "vec8_byte_sum", false, err, sizeof(err));
    if (ok && full) {
      ny_native_target_info_t avx_only = target;
      avx_only.caps &= ~NY_NATIVE_CAP_MACH_AVX2;
      nyr_obj_buf_t rejected = {0};
      nyr_x64_obj_symbol_def_t rejected_defs[2] = {0};
      nyr_x64_obj_reloc_t rejected_relocs[2] = {0};
      size_t rejected_dc = 0, rejected_rc = 0;
      char rejected_err[256] = {0};
      ok = !nyr_x64_mach_append_function(
          &rejected, rejected_defs, &rejected_dc, rejected_relocs, &rejected_rc,
          &mach, &avx_only, "rejected_popcount32", false, rejected_err,
          sizeof(rejected_err)) && strstr(rejected_err, "AVX2") != NULL;
      nyr_obj_free(&rejected);
    }
    int symbol = ok ? nyr_x64_obj_def_index(defs, def_count, "vec8_byte_sum") : -1;
    void *mapping = MAP_FAILED;
    if (ok && symbol >= 0 && reloc_count == 0)
      mapping = nyr_opt_execmem_alloc(code.len);
    ok = ok && mapping != MAP_FAILED;
    if (ok) {
      memcpy(mapping, code.data, code.len);
      ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
    }
    if (ok) {
      uint64_t output[6] = {42, 0, 0, 0, 0, 43};
      typedef int64_t (*fn_t)(const uint64_t *, uint64_t *);
      fn_t fn = (fn_t)((unsigned char *)mapping + defs[symbol].off);
      for (unsigned trial = 0; ok && trial < 128; ++trial) {
        ok = fn(lanes, output + 1) == 0 && output[0] == 42 && output[5] == 43;
        for (unsigned i = 0; i < 4; ++i) {
          uint64_t v = lanes[i];
          if (mode >= 4) {
            v &= mode == 7 ? UINT64_C(0x1ffffffff) : UINT64_C(0xffffffff);
            v -= (v >> 1) & UINT64_C(0x55555555);
            v = (v & UINT64_C(0x33333333)) +
                ((v >> 2) & UINT64_C(0x33333333));
            v += v >> 4;
          }
          uint64_t want = (((v & mask) * UINT64_C(0x01010101)) &
                           UINT64_C(0xffffffff)) >> 24;
          ok = ok && output[i + 1] == want;
          lanes[i] = lanes[i] * UINT64_C(6364136223846793005) +
                     UINT64_C(1442695040888963407);
        }
      }
    }
    if (!ok)
      fprintf(stderr, "[vec8-byte-sum] mode=%u fused=%d full=%d (%s)\n", mode, fused, full, err);
    if (mapping != MAP_FAILED)
      nyr_opt_execmem_free(mapping, code.len);
    nyr_obj_free(&code);
    nyr_mach_func_free(&mach);
    nyr_ir_func_free(&ir);
    if (!ok)
      return false;
  }
  puts("[vec8-byte-sum] exact lane sums and non-fusion controls passed");
  return true;
}

/*
 * An OR of comparison masks may use VTEST for a zero-sum test. An OR of
 * arbitrary vectors may not: nonzero positive and negative lanes can cancel.
 */
static bool check_combined_mask_zero_test(bool masks) {
  ny_options opt;
  ny_options_init(&opt);
  opt.native_backend = NY_NATIVE_BACKEND_X86_64;
  const nyr_target_request_t request = nyr_target_request_make(
      opt.native_backend, opt.native_abi, opt.host_triple, opt.opt_size);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request) ||
      !(target.caps & NY_NATIVE_CAP_MACH_AVX2))
    return true;
  nyr_func_t ir;
  nyr_opt_begin(&ir);
  ir.param_count = 1;
  ir.param_types = malloc(sizeof(*ir.param_types));
  if (!ir.param_types) {
    nyr_ir_func_free(&ir);
    return false;
  }
  ir.param_types[0] = NYIR_PARAM_I64;
  int ptr = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 0);
  int zero = nyr_opt_const(&ir, 0);
  int stride = nyr_opt_const(&ir, 32);
  int second = nyr_opt_binop(&ir, NYIR_ADD_I64, ptr, stride);
  int a = emit(&ir, NYIR_VEC8_LOAD_I64, ptr, -1, -1, 0);
  int b = emit(&ir, NYIR_VEC8_LOAD_I64, second, -1, -1, 0);
  if (masks) {
    int key = emit(&ir, NYIR_VEC8_SET1_I64, zero, -1, -1, 0);
    nyr_inst_t cmp = nyr_opt_inst(NYIR_VEC8_CMP_I64);
    cmp.a = a;
    cmp.b = key;
    cmp.cmp = NYIR_CMP_LT;
    a = nyr_ir_emit(&ir, cmp);
    cmp.a = b;
    b = nyr_ir_emit(&ir, cmp);
  }
  int combined = emit(&ir, NYIR_VEC8_OR_I64, a, b, -1, 0);
  int sum = emit(&ir, NYIR_VEC8_REDUCE_ADD_I64, zero, combined, -1, 0);
  int nonzero = nyr_opt_cmp(&ir, sum, zero, NYIR_CMP_NE);
  nyr_opt_ret(&ir, nonzero);
  char err[256] = {0};
  nyr_mach_func_t mach = {0};
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[2] = {0};
  nyr_x64_obj_reloc_t relocs[2] = {0};
  size_t def_count = 0, reloc_count = 0;
  bool ok = nyr_opt_verify(&ir, "combined-mask-zero-test") &&
            nyr_mach_lower_nir(&ir, &mach, target.caps, err, sizeof(err)) &&
            nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
                                         &reloc_count, &mach, &target,
                                         "combined_mask", false, err,
                                         sizeof(err));
  bool has_vptest = false;
  for (size_t i = 0; i + 4 < code.len; ++i)
    if (code.data[i] == 0xc4 && (code.data[i + 1] & 0x1f) == 2 &&
        code.data[i + 3] == 0x17)
      has_vptest = true;
  int symbol = ok ? nyr_x64_obj_def_index(defs, def_count, "combined_mask") : -1;
  ok = ok && symbol >= 0 && reloc_count == 0 && has_vptest == masks;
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
    typedef int64_t (*fn_t)(int64_t);
    fn_t fn = (fn_t)((unsigned char *)mapping + defs[symbol].off);
    int64_t values[8] = {0};
    if (masks) {
      ok = fn((int64_t)(intptr_t)values) == 0;
      for (int i = 0; i < 8 && ok; ++i) {
        values[i] = -1;
        ok = fn((int64_t)(intptr_t)values) == 1;
        values[i] = 0;
      }
    } else {
      values[0] = 1;
      values[1] = -1;
      ok = fn((int64_t)(intptr_t)values) == 0;
    }
  }
  if (!ok)
    fprintf(stderr, "[combined-mask-zero-test] masks=%d vptest=%d: %s\n",
            masks, has_vptest, err);
  if (mapping != MAP_FAILED)
    nyr_opt_execmem_free(mapping, code.len);
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  nyr_ir_func_free(&ir);
  return ok;
}

/*
 * A fully unrolled 32-element reduction has an address temporary that
 * dies at a folded load (not at the following vpaddq). Exercise a range of offsets, with live scalar values to force
 * the allocator to reuse address colors.
 */
static bool check_ymm_last_use_rhs(void) {
  const nyr_target_request_t request = nyr_target_request_make(
      NY_NATIVE_BACKEND_X86_64, NY_NATIVE_ABI_SYSV, "x86_64-linux-gnu", false);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request))
    return false;
  if (!(target.caps & NY_NATIVE_CAP_MACH_AVX2))
    return true;
  for (unsigned pressure = 0; pressure <= 12; ++pressure) {
    nyr_func_t ir;
    nyr_opt_begin(&ir);
    ir.param_count = 2;
    ir.param_types = calloc(2, sizeof(*ir.param_types));
    if (!ir.param_types) { nyr_ir_func_free(&ir); return false; }
    ir.param_types[0] = ir.param_types[1] = NYIR_PARAM_I64;
    int base = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 0);
    int seed = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 1);
    int live[12];
    for (unsigned i = 0; i < pressure; ++i)
      live[i] = nyr_opt_binop(&ir, NYIR_XOR_I64, seed,
                             nyr_opt_const(&ir, 19 + i));
    int zero = nyr_opt_const(&ir, 0);
    int sum = emit(&ir, NYIR_VEC8_SET1_I64, zero, -1, -1, 0);
    for (unsigned i = 0; i < 8; ++i) {
      int addr = i ? nyr_opt_binop(&ir, NYIR_ADD_I64, base,
                                   nyr_opt_const(&ir, 32 * i)) : base;
      int load = emit(&ir, NYIR_VEC8_LOAD_I64, addr, -1, -1, 0);
      sum = emit(&ir, NYIR_VEC8_ADD_I64, sum, load, -1, 0);
    }
    int result = emit(&ir, NYIR_VEC8_REDUCE_ADD_I64, zero, sum, -1, 0);
    for (unsigned i = 0; i < pressure; ++i)
      result = nyr_opt_binop(&ir, NYIR_ADD_I64, result, live[i]);
    nyr_opt_ret(&ir, result);
    nyr_mach_func_t mach = {0};
    nyr_obj_buf_t code = {0};
    nyr_x64_obj_symbol_def_t defs[2] = {0};
    nyr_x64_obj_reloc_t relocs[2] = {0};
    size_t def_count = 0, reloc_count = 0;
    char err[256] = {0};
    bool ok = nyr_opt_verify(&ir, "ymm-last-use-rhs") &&
              nyr_mach_lower_nir(&ir, &mach, target.caps, err, sizeof(err)) &&
              nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
                  &reloc_count, &mach, &target, "ymm_last_use_rhs", false,
                  err, sizeof(err));
    int symbol = ok ? nyr_x64_obj_def_index(defs, def_count, "ymm_last_use_rhs") : -1;
    void *mapping = MAP_FAILED;
    if (ok && symbol >= 0 && !reloc_count)
      mapping = nyr_opt_execmem_alloc(code.len);
    ok = ok && mapping != MAP_FAILED;
    if (ok) {
      memcpy(mapping, code.data, code.len);
      ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
    }
    if (ok) {
      typedef uint64_t (*fn_t)(const uint64_t *, uint64_t);
      fn_t fn = (fn_t)((unsigned char *)mapping + defs[symbol].off);
      uint64_t state = UINT64_C(0x7f17a731);
      for (unsigned trial = 0; ok && trial < 64; ++trial) {
        uint64_t data[32], want = 0, arg = state;
        for (unsigned i = 0; i < 32; ++i) {
          state = state * UINT64_C(6364136223846793005) + 1;
          data[i] = state;
          want += state;
        }
        for (unsigned i = 0; i < pressure; ++i)
          want += arg ^ (19 + i);
        uint64_t got = fn(data, arg);
        ok = got == want;
        if (!ok) fprintf(stderr, "[ymm-last-use-rhs] pressure=%u trial=%u got=%llu expected=%llu\n",
                         pressure, trial, (unsigned long long)got, (unsigned long long)want);
      }
    }
    if (mapping != MAP_FAILED) nyr_opt_execmem_free(mapping, code.len);
    nyr_obj_free(&code);
    nyr_mach_func_free(&mach);
    nyr_ir_func_free(&ir);
    if (!ok) { fprintf(stderr, "[ymm-last-use-rhs] %s\n", err); return false; }
  }
  puts("[ymm-last-use-rhs] 832 exact wrapping sums across register pressure");
  return true;
}

/*
 * VEC4 and VEC8 describe 128 and 256 bits, not i64 lane counts.
 * Two adjacent loads/stores must cover exactly 4 or 8 words.
 */
static bool check_i64_vector_footprints(void) {
  const nyr_target_request_t request = nyr_target_request_make(
      NY_NATIVE_BACKEND_X86_64, NY_NATIVE_ABI_SYSV, "x86_64-linux-gnu", false);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request)) return false;
  for (unsigned lanes = 2; lanes <= 4; lanes *= 2) {
    nyr_func_t ir;
    nyr_opt_begin(&ir);
    ir.param_count = 2;
    ir.param_types = calloc(2, sizeof(*ir.param_types));
    if (!ir.param_types) { nyr_ir_func_free(&ir); return false; }
    ir.param_types[0] = ir.param_types[1] = NYIR_PARAM_I64;
    int src = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 0);
    int dst = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 1);
    int stride = nyr_opt_const(&ir, 8 * lanes);
    int src2 = nyr_opt_binop(&ir, NYIR_ADD_I64, src, stride);
    int dst2 = nyr_opt_binop(&ir, NYIR_ADD_I64, dst, stride);
    nyr_op_t load = lanes == 2 ? NYIR_VEC4_LOAD_I64 : NYIR_VEC8_LOAD_I64;
    nyr_op_t store = lanes == 2 ? NYIR_VEC4_STORE_I64 : NYIR_VEC8_STORE_I64;
    int v = emit(&ir, load, src, -1, -1, 0);
    emit(&ir, store, dst, v, -1, 0);
    v = emit(&ir, load, src2, -1, -1, 0);
    emit(&ir, store, dst2, v, -1, 0);
    nyr_opt_ret(&ir, nyr_opt_const(&ir, 0));
    nyr_mach_func_t mach = {0};
    nyr_obj_buf_t code = {0};
    nyr_x64_obj_symbol_def_t defs[2] = {0};
    nyr_x64_obj_reloc_t relocs[2] = {0};
    size_t def_count = 0, reloc_count = 0;
    char err[256] = {0};
    bool ok = nyr_opt_verify(&ir, "vector-footprint") &&
              nyr_mach_lower_nir(&ir, &mach, target.caps, err, sizeof(err)) &&
              nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
                  &reloc_count, &mach, &target, "vector_footprint", false,
                  err, sizeof(err));
    int symbol = ok ? nyr_x64_obj_def_index(defs, def_count, "vector_footprint") : -1;
    void *mapping = MAP_FAILED;
    if (ok && symbol >= 0 && !reloc_count)
      mapping = nyr_opt_execmem_alloc(code.len);
    ok = ok && mapping != MAP_FAILED;
    if (ok) {
      memcpy(mapping, code.data, code.len);
      ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
    }
    if (ok) {
      typedef int64_t (*fn_t)(const uint64_t *, uint64_t *);
      fn_t fn = (fn_t)((unsigned char *)mapping + defs[symbol].off);
      uint64_t input[12], output[12];
      for (unsigned i = 0; i < 12; ++i) {
        input[i] = UINT64_C(0x8000000000000001) * (i + 1);
        output[i] = UINT64_C(0xdeadbeef12345678);
      }
      ok = fn(input + 1, output + 1) == 0;
      for (unsigned i = 0; ok && i < 12; ++i)
        ok = output[i] == (i >= 1 && i <= 2 * lanes ? input[i] :
                            UINT64_C(0xdeadbeef12345678));
    }
    if (mapping != MAP_FAILED) nyr_opt_execmem_free(mapping, code.len);
    nyr_obj_free(&code);
    nyr_mach_func_free(&mach);
    nyr_ir_func_free(&ir);
    if (!ok) { fprintf(stderr, "[vector-footprint] lanes=%u %s\n", lanes, err); return false; }
  }
  puts("[vector-footprint] adjacent i64 vector loads/stores preserve canaries");
  return true;
}

/*
 * Split a wrapping vector sum into independent PHIs and reduce once.
 * Runtime trip counts include zero, odd and even numbers of iterations.
 */
static bool check_split_vector_accumulators(void) {
  const nyr_target_request_t request = nyr_target_request_make(
      NY_NATIVE_BACKEND_X86_64, NY_NATIVE_ABI_SYSV, "x86_64-linux-gnu", false);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request)) return false;
  for (unsigned lanes = 2; lanes <= 4; lanes *= 2) {
    nyr_func_t ir;
    nyr_opt_begin(&ir);
    ir.param_count = 2;
    ir.param_types = calloc(2, sizeof(*ir.param_types));
    if (!ir.param_types) { nyr_ir_func_free(&ir); return false; }
    ir.param_types[0] = ir.param_types[1] = NYIR_PARAM_I64;
    nyr_op_t set = lanes == 2 ? NYIR_VEC4_SET1_I64 : NYIR_VEC8_SET1_I64;
    nyr_op_t load = lanes == 2 ? NYIR_VEC4_LOAD_I64 : NYIR_VEC8_LOAD_I64;
    nyr_op_t add = lanes == 2 ? NYIR_VEC4_ADD_I64 : NYIR_VEC8_ADD_I64;
    nyr_op_t reduce = lanes == 2 ? NYIR_VEC4_REDUCE_ADD_I64 : NYIR_VEC8_REDUCE_ADD_I64;
    nyr_opt_label(&ir, 1);
    int src = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 0);
    int limit = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 1);
    int zero = nyr_opt_const(&ir, 0), one = nyr_opt_const(&ir, 1);
    int seed = emit(&ir, set, zero, -1, -1, 0);
    int stride = nyr_opt_const(&ir, 8 * lanes);
    int shift = nyr_opt_const(&ir, lanes == 2 ? 5 : 6);
    nyr_opt_br(&ir, 2);
    nyr_opt_label(&ir, 2);
    size_t ip = ir.len, ap;
    int iv = ir.next_value;
    nyr_opt_phi(&ir, 1, zero, 3, zero);
    ap = ir.len;
    int acc = ir.next_value;
    nyr_opt_phi(&ir, 1, seed, 3, seed);
    nyr_opt_br_if(&ir, nyr_opt_cmp(&ir, iv, limit, NYIR_CMP_LT), 3);
    nyr_opt_br(&ir, 4);
    nyr_opt_label(&ir, 3);
    int off = nyr_opt_binop(&ir, NYIR_SHL_I64, iv, shift);
    int addr = nyr_opt_binop(&ir, NYIR_ADD_I64, src, off);
    int a = emit(&ir, load, addr, -1, -1, 0);
    int addr2 = nyr_opt_binop(&ir, NYIR_ADD_I64, addr, stride);
    int b = emit(&ir, load, addr2, -1, -1, 0);
    int first = emit(&ir, add, acc, a, -1, 0);
    int second = emit(&ir, add, first, b, -1, 0);
    int next = nyr_opt_binop(&ir, NYIR_ADD_I64, iv, one);
    nyr_opt_br(&ir, 2);
    nyr_opt_label(&ir, 4);
    nyr_opt_ret(&ir, emit(&ir, reduce, zero, acc, -1, 0));
    ir.data[ip].phi_incoming[1].value = next;
    ir.data[ap].phi_incoming[1].value = second;
    bool ok = nyr_opt_verify(&ir, "split-vector-before") &&
              nyr_ilp_reassociate(&ir) && nyr_opt_verify(&ir, "split-vector-after");
    size_t phis = 0, adds = 0;
    for (size_t j = 0; j < ir.len; ++j) {
      phis += ir.data[j].op == NYIR_PHI;
      adds += ir.data[j].op == add;
    }
    ok = ok && phis == 3 && adds == 3;
    nyr_mach_func_t mach = {0};
    nyr_obj_buf_t code = {0};
    nyr_x64_obj_symbol_def_t defs[2] = {0};
    nyr_x64_obj_reloc_t relocs[2] = {0};
    size_t def_count = 0, reloc_count = 0;
    char err[256] = {0};
    ok = ok && nyr_mach_lower_nir(&ir, &mach, target.caps, err, sizeof(err)) &&
              nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
                  &reloc_count, &mach, &target, "split_vector_acc", false,
                  err, sizeof(err));
    int symbol = ok ? nyr_x64_obj_def_index(defs, def_count, "split_vector_acc") : -1;
    void *mapping = MAP_FAILED;
    if (ok && symbol >= 0 && !reloc_count)
      mapping = nyr_opt_execmem_alloc(code.len);
    ok = ok && mapping != MAP_FAILED;
    if (ok) {
      memcpy(mapping, code.data, code.len);
      ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
    }
    if (ok) {
      typedef uint64_t (*fn_t)(const uint64_t *, int64_t);
      fn_t fn = (fn_t)((unsigned char *)mapping + defs[symbol].off);
      uint64_t input[56], state = UINT64_C(0xe5a83373b64281e1);
      for (unsigned k = 0; ok && k < 32; ++k) {
        for (unsigned j = 0; j < 56; ++j) {
          state = state * UINT64_C(6364136223846793005) + 1;
          input[j] = state;
        }
        uint64_t expected = 0;
        for (unsigned n = 0; ok && n <= 7; ++n) {
          if (n) for (unsigned j = 0; j < 2 * lanes; ++j)
            expected += input[(n - 1) * 2 * lanes + j];
          ok = fn(input, n) == expected;
        }
      }
    }
    if (mapping != MAP_FAILED) nyr_opt_execmem_free(mapping, code.len);
    nyr_obj_free(&code);
    nyr_mach_func_free(&mach);
    nyr_ir_func_free(&ir);
    if (!ok) {
      fprintf(stderr, "[split-vector] lanes=%u phis=%zu adds=%zu %s\n", lanes, phis, adds, err);
      return false;
    }
  }
  puts("[split-vector] 512 wrapping sums match scalar reference");
  return true;
}

int main(void) {
  if (!check_v256_f64_requires_avx() || !check_v256_fma_requires_fma() ||
      !check_vector_phi_carry())
    return 1;
  {
    ny_options opt;
    ny_options_init(&opt);
    opt.native_backend = NY_NATIVE_BACKEND_X86_64;
    const nyr_target_request_t request = nyr_target_request_make(
        opt.native_backend, opt.native_abi, opt.host_triple, opt.opt_size);
    ny_native_target_info_t target = {0};
    if (!nyr_target_info_init(&target, &request) ||
        !(target.caps & NY_NATIVE_CAP_MACH_AVX)) {
      puts("[vec8-reduce-loop] skipped: host has no AVX");
      return 0;
    }
  }
  if (!check_combined_mask_zero_test(true) ||
      !check_combined_mask_zero_test(false))
    return 1;
  if (!check_vec8_set1_machine() || !check_vec8_bitwise_avx_machine() ||
      !check_vec8_add_avx1_fallback() || !check_vec8_uniform_mul() ||
      !check_vec8_byte_sum() || !check_ymm_last_use_rhs() ||
      !check_i64_vector_footprints() || !check_split_vector_accumulators())
    return 1;
  nyr_func_t ir;
  nyr_opt_begin(&ir);
  ir.param_count = 1;
  ir.param_types = malloc(sizeof(*ir.param_types));
  if (ir.param_types)
    ir.param_types[0] = NYIR_PARAM_I64;

  /*
   * L0 (label 0):
   *   v_ck = phi [0, entry], [red, latch]
   *   v_i  = phi [0, entry], [next, latch]   ; step 4
   *   if v_i < 32 goto L1 else goto L2
   * L1 (label 1):
   *   addr = dk + (v_i << 3)
   *   vec  = vec8.load.i64 addr
   *   red  = vec8.reduce_add.i64 v_ck, vec
   *   next = v_i + 4
   *   goto L0
   * L2 (label 2): ret v_ck
   */
  int zero = nyr_opt_const(&ir, 0);
  int limit = nyr_opt_const(&ir, 32);
  int three = nyr_opt_const(&ir, 3);
  int four = nyr_opt_const(&ir, 4);
  int dk = emit(&ir, NYIR_LOAD_LOCAL, -1, -1, -1, 0);
  nyr_opt_br(&ir, 10);
  /*
   * Header with the accumulator and step-4 induction PHIs.
   */
  nyr_opt_label(&ir, 10);
  int iv = ir.next_value;
  nyr_opt_phi(&ir, -1, zero, 0, zero); /* backedge patched below */
  int acc = ir.next_value;
  nyr_opt_phi(&ir, -1, zero, 0, zero); /* backedge patched below */
  int c = nyr_opt_cmp(&ir, iv, limit, NYIR_CMP_LT);
  nyr_opt_br_if(&ir, c, 11);
  nyr_opt_br(&ir, 12);
  /*
   * Vector latch: one four-lane load and reduce per iteration.
   */
  nyr_opt_label(&ir, 11);
  int scaled = nyr_opt_binop(&ir, NYIR_SHL_I64, iv, three);
  int addr = nyr_opt_binop(&ir, NYIR_ADD_I64, dk, scaled);
  int vec = emit(&ir, NYIR_VEC8_LOAD_I64, addr, -1, -1, 0);
  int red = emit(&ir, NYIR_VEC8_REDUCE_ADD_I64, acc, vec, -1, 0);
  int next_i = nyr_opt_binop(&ir, NYIR_ADD_I64, iv, four);
  nyr_opt_br(&ir, 10);
  nyr_opt_label(&ir, 12);
  nyr_opt_ret(&ir, acc);

  /*
   * Backpatch the latch inputs now that the body values exist.
   */
  for (size_t k = 0; k < ir.len; ++k) {
    if (ir.data[k].op != NYIR_PHI)
      continue;
    ir.data[k].phi_incoming[1].predecessor_label = 11;
    ir.data[k].phi_incoming[1].value = ir.data[k].dst == iv ? next_i : red;
  }

  char err[256] = {0};
  bool ok = nyr_opt_verify(&ir, "vec8-reduce-loop");
  if (!ok)
    return 1;

  nyr_mach_func_t mach = {0};
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[2] = {0};
  nyr_x64_obj_reloc_t relocs[2] = {0};
  size_t def_count = 0, reloc_count = 0;
  ny_options opt;
  ny_options_init(&opt);
  opt.native_backend = NY_NATIVE_BACKEND_X86_64;
  const nyr_target_request_t target_request = nyr_target_request_make(
      opt.native_backend, opt.native_abi, opt.host_triple, opt.opt_size);
  ny_native_target_info_t target = {0};
  bool target_ok = nyr_target_info_init(&target, &target_request);
  bool lowered = target_ok &&
                 nyr_mach_lower_nir(&ir, &mach, target.caps, err, sizeof(err));
  bool appended =
      lowered && nyr_x64_mach_append_function(
                     &code, defs, &def_count, relocs, &reloc_count, &mach,
                     &target, "vec8_reduce_loop", false, err, sizeof(err));
  ok = appended;
  /*
   * The load/reduction subset uses AVX moves/extract plus SSE2 reduction and
   * must remain available to AVX-only targets.
   */
  nyr_obj_buf_t avx_only_code = {0};
  nyr_x64_obj_symbol_def_t avx_only_defs[2] = {0};
  nyr_x64_obj_reloc_t avx_only_relocs[2] = {0};
  size_t avx_only_def_count = 0, avx_only_reloc_count = 0;
  ny_native_target_info_t avx_only_target = target;
  avx_only_target.caps &= ~NY_NATIVE_CAP_MACH_AVX2;
  char avx_only_err[256] = {0};
  bool avx_only_appended =
      appended && nyr_x64_mach_append_function(
                      &avx_only_code, avx_only_defs, &avx_only_def_count,
                      avx_only_relocs, &avx_only_reloc_count, &mach,
                      &avx_only_target, "vec8_reduce_loop", false,
                      avx_only_err, sizeof(avx_only_err));
  int avx_only_symbol =
      avx_only_appended
          ? nyr_x64_obj_def_index(avx_only_defs, avx_only_def_count,
                                  "vec8_reduce_loop")
          : -1;
  void *avx_only_mapping = MAP_FAILED;
  if (avx_only_appended && avx_only_symbol >= 0 &&
      avx_only_reloc_count == 0) {
    avx_only_mapping = nyr_opt_execmem_alloc(avx_only_code.len);
    avx_only_appended = avx_only_mapping != MAP_FAILED;
  } else {
    avx_only_appended = false;
  }
  if (avx_only_appended) {
    memcpy(avx_only_mapping, avx_only_code.data, avx_only_code.len);
    avx_only_appended =
        nyr_opt_execmem_protect(avx_only_mapping, avx_only_code.len) == 0;
  }
  int64_t avx_only_result = -1;
  if (avx_only_appended) {
    int64_t cells[32];
    for (int i = 0; i < 32; ++i)
      cells[i] = i;
    typedef int64_t (*fn_t)(int64_t);
    fn_t fn = (fn_t)((unsigned char *)avx_only_mapping +
                     avx_only_defs[avx_only_symbol].off);
    avx_only_result = fn((int64_t)(intptr_t)cells);
    avx_only_appended = avx_only_result == 496;
  }
  if (!avx_only_appended) {
    fprintf(stderr, "[vec8-reduce-loop] AVX-only result=%lld (%s)\n",
            (long long)avx_only_result,
            avx_only_err[0] ? avx_only_err : "runtime mismatch");
    ok = false;
  }
  if (avx_only_mapping != MAP_FAILED)
    nyr_opt_execmem_free(avx_only_mapping, avx_only_code.len);
  nyr_obj_free(&avx_only_code);
  int symbol =
      ok ? nyr_x64_obj_def_index(defs, def_count, "vec8_reduce_loop") : -1;
  ok = ok && symbol >= 0 && reloc_count == 0;
  void *mapping = MAP_FAILED;
  if (ok) {
    mapping = nyr_opt_execmem_alloc(code.len);
    ok = mapping != MAP_FAILED;
  }
  if (ok) {
    memcpy(mapping, code.data, code.len);
    ok = nyr_opt_execmem_protect(mapping, code.len) == 0;
  }
  int64_t machine_result = -1;
  if (ok) {
    int64_t cells[32];
    for (int i = 0; i < 32; ++i)
      cells[i] = i;
    typedef int64_t (*fn_t)(int64_t);
    fn_t fn = (fn_t)((unsigned char *)mapping + defs[symbol].off);
    machine_result = fn((int64_t)(intptr_t)cells);
    ok = machine_result == 496;
  }
  if (!ok)
    fprintf(stderr, "[vec8-reduce-loop] machine=%lld expected=496 (%s)\n",
            (long long)machine_result, err[0] ? err : "runtime mismatch");
  if (mapping != MAP_FAILED)
    nyr_opt_execmem_free(mapping, code.len);
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  nyr_ir_func_free(&ir);
  return ok ? 0 : 1;
}

#else

#include <stdio.h>

int main(void) {
  puts("[vec8-reduce-loop] skipped outside Linux x86-64");
  return 0;
}

#endif
