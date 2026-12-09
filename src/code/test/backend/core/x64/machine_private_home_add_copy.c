/*
 * Verified machine-form private-home update: an adjacent one-use ADD + COPY
 * updating an uncolored scalar home can be performed directly through RAX.
 * A temporary with another user must retain its ordinary definition/copy.
 */
#include "code/backend/lower/machine.h"
#include "code/backend/mach/object.h"
#include "opt.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__linux__) && defined(__x86_64__)
typedef int64_t (*loop_fn_t)(int64_t);

static nyr_mach_operand_t reg(nyr_mach_reg_t v) {
  return (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_VREG,
                              .reg_class = NYR_MACH_REGCLASS_GPR,
                              .as.reg = v};
}
static nyr_mach_operand_t imm(int64_t v) {
  return (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_IMM, .as.imm = v};
}
static nyr_mach_operand_t blk(uint32_t v) {
  return (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_BLOCK,
                              .as.block_index = v};
}

static bool make_loop(nyr_mach_func_t *m, bool extra_use) {
  uint32_t p, b;
  nyr_mach_reg_t limit, counter, one, condition, temp, extra;
  bool ok = nyr_mach_alloc_typed_frame_slot(m, 8, 8, NYR_MACH_TYPE_I64,
                                             false, &p) &&
            nyr_mach_alloc_typed_vreg(m, NYR_MACH_TYPE_I64, &limit) &&
            nyr_mach_alloc_typed_vreg(m, NYR_MACH_TYPE_I64, &counter) &&
            nyr_mach_alloc_typed_vreg(m, NYR_MACH_TYPE_I64, &one) &&
            nyr_mach_alloc_typed_vreg(m, NYR_MACH_TYPE_I64, &condition) &&
            nyr_mach_alloc_typed_vreg(m, NYR_MACH_TYPE_I64, &temp) &&
            nyr_mach_alloc_typed_vreg(m, NYR_MACH_TYPE_I64, &extra);
  m->param_count = 1;
  m->c_abi = true;
  ok = ok && nyr_mach_begin_block(m, 0, &b) &&
       nyr_mach_emit(m, (nyr_mach_inst_t){
                             .opcode = NYR_MACH_LOAD,
                             .dst = reg(limit),
                             .src0 = {.kind = NYR_MACH_OPERAND_FRAME,
                                      .as.frame_index = p},
                             .effects = NYR_MACH_EFFECT_READ_MEMORY}) &&
       nyr_mach_emit(m, (nyr_mach_inst_t){.opcode = NYR_MACH_COPY,
                                         .dst = reg(counter),
                                         .src0 = imm(0)}) &&
       nyr_mach_emit(m, (nyr_mach_inst_t){.opcode = NYR_MACH_COPY,
                                         .dst = reg(one),
                                         .src0 = imm(1)}) &&
       nyr_mach_emit(m, (nyr_mach_inst_t){.opcode = NYR_MACH_BR,
                                         .src1 = blk(1),
                                         .effects = NYR_MACH_EFFECT_CONTROL}) &&
       nyr_mach_begin_block(m, 1, &b) &&
       nyr_mach_emit(m, (nyr_mach_inst_t){
                             .opcode = NYR_MACH_CMP,
                             .dst = reg(condition),
                             .src0 = reg(counter),
                             .src1 = reg(limit),
                             .condition = NYR_MACH_COND_LT}) &&
       nyr_mach_emit(m, (nyr_mach_inst_t){.opcode = NYR_MACH_BR_IF,
                                         .src0 = reg(condition),
                                         .src1 = blk(2),
                                         .effects = NYR_MACH_EFFECT_CONTROL}) &&
       nyr_mach_emit(m, (nyr_mach_inst_t){.opcode = NYR_MACH_BR,
                                         .src1 = blk(3),
                                         .effects = NYR_MACH_EFFECT_CONTROL}) &&
       nyr_mach_begin_block(m, 2, &b) &&
       nyr_mach_emit(m, (nyr_mach_inst_t){.opcode = NYR_MACH_ADD,
                                         .dst = reg(temp),
                                         .src0 = reg(counter),
                                         .src1 = reg(one)}) &&
       nyr_mach_emit(m, (nyr_mach_inst_t){.opcode = NYR_MACH_COPY,
                                         .dst = reg(counter),
                                         .src0 = reg(temp)});
  if (extra_use)
    ok = ok && nyr_mach_emit(m, (nyr_mach_inst_t){.opcode = NYR_MACH_ADD,
                                                   .dst = reg(extra),
                                                   .src0 = reg(temp),
                                                   .src1 = reg(one)});
  return ok &&
         nyr_mach_emit(m, (nyr_mach_inst_t){.opcode = NYR_MACH_BR,
                                           .src1 = blk(1),
                                           .effects = NYR_MACH_EFFECT_CONTROL}) &&
         nyr_mach_begin_block(m, 3, &b) &&
         nyr_mach_emit(m, (nyr_mach_inst_t){
                              .opcode = NYR_MACH_RET,
                              .src0 = reg(counter),
                              .effects = NYR_MACH_EFFECT_CONTROL});
}

static bool check(const ny_native_target_info_t *target, bool enabled,
                  bool extra_use, size_t *bytes) {
  if (setenv("NYTRIX_PRIVATE_HOME_ADD_COPY", enabled ? "1" : "", 1) != 0)
    return false;
  nyr_mach_func_t m = {0};
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[1] = {0};
  nyr_x64_obj_reloc_t relocs[1] = {0};
  size_t def_count = 0, reloc_count = 0;
  char err[256] = {0};
  bool ok = make_loop(&m, extra_use) &&
            nyr_mach_verify(&m, target->caps, err, sizeof(err)) &&
            nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
                                         &reloc_count, &m, target,
                                         "private_home_add_copy", false, err,
                                         sizeof(err));
  int symbol = ok ? nyr_x64_obj_def_index(defs, def_count, "private_home_add_copy")
                  : -1;
  ok = ok && symbol >= 0 && !reloc_count;
  if (ok && bytes)
    *bytes = defs[symbol].size;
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
    loop_fn_t fn = (loop_fn_t)((unsigned char *)mapping + defs[symbol].off);
    ok = fn(0) == 0 && fn(1) == 1 && fn(17) == 17 && fn(256) == 256;
  }
  if (!ok)
    fprintf(stderr,
            "[private-home-add-copy] enabled=%d extra-use=%d: %s\n",
            enabled, extra_use, err[0] ? err : "execution or emission mismatch");
  if (mapping != MAP_FAILED)
    nyr_opt_execmem_free(mapping, code.len);
  nyr_obj_free(&code);
  nyr_mach_func_free(&m);
  return ok;
}
#endif

int main(void) {
#if !defined(__linux__) || !defined(__x86_64__)
  return 0;
#else
  const char *old_force = getenv("NYTRIX_FORCE_STACK_GPR");
  const char *old_fold = getenv("NYTRIX_PRIVATE_HOME_ADD_COPY");
  char *save_force = old_force ? strdup(old_force) : NULL;
  char *save_fold = old_fold ? strdup(old_fold) : NULL;
  if ((old_force && !save_force) || (old_fold && !save_fold)) {
    free(save_force);
    free(save_fold);
    return 2;
  }
  bool ok = setenv("NYTRIX_FORCE_STACK_GPR", "1", 1) == 0;
  const nyr_target_request_t request = nyr_target_request_make(
      NY_NATIVE_BACKEND_X86_64, NY_NATIVE_ABI_SYSV, "x86_64-linux-gnu", false);
  ny_native_target_info_t target = {0};
  size_t normal_off = 0, normal_on = 0, extra_off = 0, extra_on = 0;
  ok = ok && nyr_target_info_init(&target, &request) &&
       check(&target, false, false, &normal_off) &&
       check(&target, true, false, &normal_on) &&
       check(&target, false, true, &extra_off) &&
       check(&target, true, true, &extra_on);
  if (ok)
    ok = normal_on < normal_off && extra_on == extra_off;
  if (!ok)
    fprintf(stderr,
            "[private-home-add-copy] bytes normal=%zu/%zu extra=%zu/%zu\n",
            normal_on, normal_off, extra_on, extra_off);
  if (save_force)
    setenv("NYTRIX_FORCE_STACK_GPR", save_force, 1);
  else
    unsetenv("NYTRIX_FORCE_STACK_GPR");
  if (save_fold)
    setenv("NYTRIX_PRIVATE_HOME_ADD_COPY", save_fold, 1);
  else
    unsetenv("NYTRIX_PRIVATE_HOME_ADD_COPY");
  free(save_force);
  free(save_fold);
  if (ok)
    puts("[private-home-add-copy] single-use fold and extra-use guard verified");
  return ok ? 0 : 1;
#endif
}
