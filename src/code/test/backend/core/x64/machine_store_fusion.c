/*
 * Regression tests for machine-level store fusion and live pointer values.
 */
#include "code/backend/core/internal.h"
#include "code/backend/lower/machine.h"
#include "code/backend/lower/native.h"
#include "code/backend/mach/object.h"
#include "opt.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static nyr_mach_operand_t reg(nyr_mach_reg_t v) {
  return (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_VREG,
                              .reg_class = NYR_MACH_REGCLASS_GPR,
                              .as.reg = v};
}

static bool check_store(bool byte, bool pointer_live) {
  nyr_mach_func_t m = {0};
  nyr_mach_reg_t value, ptr;
  uint32_t block;
  char err[256] = {0};
  bool ok =
      nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_I64, &value) &&
      nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_I64, &ptr) &&
      nyr_mach_begin_block(&m, 0, &block) &&
      nyr_mach_emit(&m, (nyr_mach_inst_t){.opcode = NYR_MACH_COPY,
                                          .dst = reg(value),
                                          .src0 = {.kind = NYR_MACH_OPERAND_IMM,
                                                   .as.imm = 0x1234}}) &&
      nyr_mach_emit(&m,
                    (nyr_mach_inst_t){.opcode = NYR_MACH_LEA,
                                      .dst = reg(ptr),
                                      .src0 = {.kind = NYR_MACH_OPERAND_SYMBOL,
                                               .as.symbol = "fusion_cell"}}) &&
      nyr_mach_emit(
          &m, (nyr_mach_inst_t){.opcode = NYR_MACH_STORE,
                                .dst = reg(ptr),
                                .src0 = reg(value),
                                .byte_width = byte,
                                .effects = NYR_MACH_EFFECT_WRITE_MEMORY}) &&
      nyr_mach_emit(&m,
                    (nyr_mach_inst_t){.opcode = NYR_MACH_RET,
                                      .src0 = reg(pointer_live ? ptr : value),
                                      .effects = NYR_MACH_EFFECT_CONTROL});
  nyr_writer_t w = {0};
  const ny_native_target_info_t target = {.target = NY_NATIVE_TARGET_X86_64,
                                          .abi = NY_NATIVE_ABI_SYSV,
                                          .object_format = "elf",
                                          .symbol_prefix = ""};
  ok = ok && nyr_mach_verify(&m, 0, err, sizeof(err)) &&
       nyr_x86_64_emit_mach_scalar(&w, &target, &m, "store_fusion", false,
                                   false, err, sizeof(err));
  const char *direct =
      byte ? "\tmovb\t%cl, (%rax)\n" : "\tmovq\t%rcx, (%rax)\n";
  if (ok) {
    bool fused = strstr(w.data, direct) != NULL;
    ok = fused == !pointer_live;
  }
  if (!ok)
    fprintf(stderr, "[machine-store-fusion] byte=%d live=%d %s\n%s", byte,
            pointer_live, err, w.data ? w.data : "<no assembly>\n");
  free(w.data);
  nyr_mach_func_free(&m);
  return ok;
}

static bool check_forward(unsigned kind) {
  nyr_mach_func_t m = {0};
  nyr_mach_reg_t a, b, c, d;
  uint32_t block;
  char err[256] = {0};
  bool ok = nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_I64, &a) &&
            nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_I64, &b) &&
            nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_I64, &c) &&
            nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_I64, &d) &&
            nyr_mach_begin_block(&m, 0, &block);
  if (kind != 1)
    ok = ok && nyr_mach_emit(
                   &m, (nyr_mach_inst_t){.opcode = NYR_MACH_COPY,
                                         .dst = reg(d),
                                         .src0 = {.kind = NYR_MACH_OPERAND_IMM,
                                                  .as.imm = 1}});
  ok = ok && nyr_mach_emit(
                 &m, (nyr_mach_inst_t){
                         .opcode = NYR_MACH_COPY,
                         .dst = reg(a),
                         .src0 = {.kind = NYR_MACH_OPERAND_IMM, .as.imm = 41}});
  nyr_mach_reg_t result = b;
  if (kind == 0) {
    ok = ok && nyr_mach_emit(&m, (nyr_mach_inst_t){.opcode = NYR_MACH_ADD,
                                                   .dst = reg(b),
                                                   .src0 = reg(a),
                                                   .src1 = reg(d)});
  } else if (kind == 1) {
    ok = ok &&
         nyr_mach_emit(&m,
                       (nyr_mach_inst_t){.opcode = NYR_MACH_COPY,
                                         .dst = reg(b),
                                         .src0 = {.kind = NYR_MACH_OPERAND_IMM,
                                                  .as.imm = 42}}) &&
         nyr_mach_emit(&m, (nyr_mach_inst_t){.opcode = NYR_MACH_CMP,
                                             .dst = reg(c),
                                             .src0 = reg(a),
                                             .src1 = reg(b),
                                             .condition = NYR_MACH_COND_LT}) &&
         nyr_mach_emit(&m, (nyr_mach_inst_t){.opcode = NYR_MACH_SELECT,
                                             .dst = reg(d),
                                             .src0 = reg(c),
                                             .src1 = reg(a),
                                             .src2 = reg(b),
                                             .condition = NYR_MACH_COND_NE});
    result = d;
  } else {
    ok = ok &&
         nyr_mach_emit(&m, (nyr_mach_inst_t){.opcode = NYR_MACH_BSWAP64,
                                             .dst = reg(b),
                                             .src0 = reg(a)}) &&
         nyr_mach_emit(&m, (nyr_mach_inst_t){.opcode = NYR_MACH_ADD,
                                             .dst = reg(c),
                                             .src0 = reg(b),
                                             .src1 = reg(d)});
    result = c;
  }
  ok = ok &&
       nyr_mach_emit(&m, (nyr_mach_inst_t){.opcode = NYR_MACH_RET,
                                           .src0 = reg(result),
                                           .effects = NYR_MACH_EFFECT_CONTROL});
  nyr_writer_t w = {0};
  const ny_native_target_info_t target = {.target = NY_NATIVE_TARGET_X86_64,
                                          .abi = NY_NATIVE_ABI_SYSV,
                                          .object_format = "elf",
                                          .symbol_prefix = ""};
  ok = ok && nyr_mach_verify(&m, 0, err, sizeof(err)) &&
       nyr_x86_64_emit_mach_scalar(&w, &target, &m, "scalar_forward", false,
                                   false, err, sizeof(err));
  const char *pattern = kind == 0   ? "\taddq\t$1, %rax\n"
                        : kind == 1 ? "\tcmovl\t"
                                    : "\tbswapq\t%rax\n";
  if (ok)
    ok = strstr(w.data, pattern) != NULL;
  if (!ok)
    fprintf(stderr, "[machine-store-fusion] forward=%u %s\n%s", kind, err,
            w.data ? w.data : "<no assembly>\n");
  free(w.data);
  nyr_mach_func_free(&m);
  return ok;
}

/*
 * Preserve the order of stores and source live ranges when sinking an address
 * ADD over a store. Other uses of the address must prevent the move.
 */
static bool check_address_sink(bool shared, bool live_after) {
#if !defined(__x86_64__)
  (void)shared;
  (void)live_after;
  return true;
#else
  nyr_func_t f;
  nyr_opt_begin(&f);
  f.param_count = 3;
  f.param_types = malloc(3 * sizeof(*f.param_types));
  if (!f.param_types) { nyr_ir_func_free(&f); return false; }
  for (size_t k = 0; k < 3; ++k) f.param_types[k] = NYIR_PARAM_I64;
  int base = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 0);
  int index = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 1);
  int value = nyr_opt_emit_imm(&f, NYIR_LOAD_LOCAL, 2);
  int a = nyr_opt_binop(&f, NYIR_ADD_I64, base, index);
  int b = nyr_opt_binop(&f, NYIR_ADD_I64, base, nyr_opt_const(&f, 8));
  nyr_opt_emit_abc(&f, NYIR_STORE_I64, b, -1, shared ? a : value);
  int next = nyr_opt_binop(&f, NYIR_ADD_I64, value, nyr_opt_const(&f, 1));
  nyr_opt_emit_abc(&f, NYIR_STORE_I64, a, -1, next);
  nyr_opt_ret(&f, live_after ? a : next);
  const nyr_target_request_t request = nyr_target_request_make(
      NY_NATIVE_BACKEND_X86_64, NY_NATIVE_ABI_SYSV, "x86_64-linux-gnu", false);
  ny_native_target_info_t target = {0};
  nyr_mach_func_t mach = {0};
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[1] = {0};
  nyr_x64_obj_reloc_t relocs[1] = {0};
  size_t nd = 0, nr = 0;
  char err[256] = {0};
  bool ok = nyr_target_info_init(&target, &request) &&
      nyr_opt_verify(&f, "address-sink") &&
      nyr_mach_lower_nir(&f, &mach, target.caps, err, sizeof(err));
  size_t stores = 0;
  bool paired = false;
  for (size_t pc = 0; ok && pc < mach.inst_len; ++pc) {
    const nyr_mach_inst_t *st = &mach.insts[pc];
    if (st->opcode != NYR_MACH_STORE)
      continue;
    if (++stores != 2 || !pc) continue;
    const nyr_mach_inst_t *add = &mach.insts[pc - 1];
    paired = add->opcode == NYR_MACH_ADD && add->dst.kind == NYR_MACH_OPERAND_VREG &&
             st->dst.kind == NYR_MACH_OPERAND_VREG && add->dst.as.reg == st->dst.as.reg;
  }
  const char *no_pair = getenv("NYTRIX_NO_PAIR_ADDR_STORE");
  const char *no_sink = getenv("NYTRIX_NO_PAIR_ADDR_STORE_SINK");
  bool disabled = (no_pair && *no_pair && strcmp(no_pair, "0")) ||
                  (no_sink && *no_sink && strcmp(no_sink, "0"));
  ok = ok && stores == 2 && paired == (!shared && !live_after && !disabled) &&
       nyr_x64_mach_append_function(&code, defs, &nd, relocs, &nr, &mach,
                                     &target, "address_sink", false, err, sizeof(err));
  int sym = ok ? nyr_x64_obj_def_index(defs, nd, "address_sink") : -1;
  ok = ok && sym >= 0 && !nr;
  void *mem = MAP_FAILED;
  if (ok) { mem = nyr_opt_execmem_alloc(code.len); ok = mem != MAP_FAILED; }
  if (ok) { memcpy(mem, code.data, code.len); ok = nyr_opt_execmem_protect(mem, code.len) == 0; }
  for (int i = 0; i < 4 && ok; ++i) {
    int64_t cells[4] = {11, 22, 33, 44}, want[4] = {11, 22, 33, 44};
    want[1] = shared ? (int64_t)(uintptr_t)&cells[i] : 97;
    want[i] = 98;
    int64_t (*fn)(int64_t, int64_t, int64_t) =
        (int64_t (*)(int64_t, int64_t, int64_t))((unsigned char *)mem + defs[sym].off);
    int64_t result = fn((int64_t)(uintptr_t)cells, i * 8, 97);
    ok = result == (live_after ? (int64_t)(uintptr_t)&cells[i] : 98) &&
         !memcmp(cells, want, sizeof(cells));
  }
  if (!ok) nyr_mach_dump(&mach, stderr);
  if (!ok) fprintf(stderr, "[address-sink] shared=%d live_after=%d stores=%zu paired=%d disabled=%d: %s\n",
                   shared, live_after, stores, paired, disabled, err);
  if (mem != MAP_FAILED) nyr_opt_execmem_free(mem, code.len);
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  nyr_ir_func_free(&f);
  return ok;
#endif
}

int main(void) {
  bool ok = check_address_sink(false, false) &&
            check_address_sink(true, false) &&
            check_address_sink(false, true) &&
            check_address_sink(true, true) &&
            check_store(false, false) && check_store(true, false) &&
            check_store(false, true) && check_store(true, true) &&
            check_forward(0) && check_forward(1) && check_forward(2);
  if (ok)
    puts("[machine-store-fusion] single-use LEA stores fused; live pointers "
         "preserved");
  return ok ? 0 : 1;
}
