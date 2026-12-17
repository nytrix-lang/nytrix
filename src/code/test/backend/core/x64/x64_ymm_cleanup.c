/*
 * AVX cleanup must follow executed CFG edges, not block layout.
 */
#if defined(__linux__) && defined(__x86_64__)
#include "code/backend/lower/machine.h"
#include "code/backend/mach/object.h"
#include "opt.h"

extern const char *nyr_internal_x64_disasm(const unsigned char *, int64_t,
                                           int64_t);

static unsigned calls, branch_flag;
static uint64_t lanes[4] = {3, 5, 11, 17};

static uint64_t audit_stub(void) {
  ++calls;
  return branch_flag;
}

static nyr_mach_operand_t reg(nyr_mach_reg_t v, bool vector) {
  return (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_VREG,
      .reg_class = vector ? NYR_MACH_REGCLASS_VECTOR : NYR_MACH_REGCLASS_GPR,
      .as.reg = v};
}

static nyr_mach_operand_t imm(int64_t v) {
  return (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_IMM, .as.imm = v};
}

static bool copy(nyr_mach_func_t *m, nyr_mach_reg_t v, int64_t value) {
  return nyr_mach_emit(m, (nyr_mach_inst_t){.opcode = NYR_MACH_COPY,
      .dst = reg(v, false), .src0 = imm(value)});
}

static bool call(nyr_mach_func_t *m, nyr_mach_reg_t v, const char *symbol) {
  return nyr_mach_emit(m, (nyr_mach_inst_t){.opcode = NYR_MACH_CALL,
      .dst = reg(v, false),
      .src0 = {.kind = NYR_MACH_OPERAND_SYMBOL, .as.symbol = symbol},
      .call_is_extern = true, .effects = NYR_MACH_EFFECT_CALL});
}

static bool branch(nyr_mach_func_t *m, bool conditional, nyr_mach_reg_t cond,
                   unsigned block) {
  return nyr_mach_emit(m, (nyr_mach_inst_t){
      .opcode = conditional ? NYR_MACH_BR_IF : NYR_MACH_BR,
      .src0 = conditional ? reg(cond, false) : (nyr_mach_operand_t){0},
      .src1 = {.kind = NYR_MACH_OPERAND_BLOCK, .as.block_index = block},
      .effects = NYR_MACH_EFFECT_CONTROL});
}

static bool check(const ny_native_target_info_t *target, bool opaque,
                  bool strict) {
  nyr_mach_func_t m = {0};
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[2] = {0};
  nyr_x64_obj_reloc_t relocs[8] = {0};
  size_t nd = 0, nr = 0;
  uint32_t b;
  char err[256] = {0};
  nyr_mach_reg_t cond, ptr, vec, zero, result, unused1, unused2;
  const char *known = "rt_monotonic_ns_raw";
  bool ok = nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_I64, &cond) &&
      nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_PTR, &ptr) &&
      nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_V256_I64, &vec) &&
      nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_I64, &zero) &&
      nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_I64, &result) &&
      nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_I64, &unused1) &&
      nyr_mach_alloc_typed_vreg(&m, NYR_MACH_TYPE_I64, &unused2) &&
      nyr_mach_begin_block(&m, 0, &b) &&
      call(&m, cond, known) && copy(&m, result, 42) &&
      branch(&m, true, cond, 2) && branch(&m, false, 0, 1) &&
      nyr_mach_begin_block(&m, 1, &b) &&
      copy(&m, ptr, (int64_t)(intptr_t)lanes) &&
      nyr_mach_emit(&m, (nyr_mach_inst_t){.opcode = NYR_MACH_LOAD,
          .dst = reg(vec, true), .src0 = reg(ptr, false),
          .effects = NYR_MACH_EFFECT_READ_MEMORY}) &&
      copy(&m, zero, 0) &&
      nyr_mach_emit(&m, (nyr_mach_inst_t){.opcode = NYR_MACH_REDUCE_ADD,
          .dst = reg(result, false), .src0 = reg(zero, false),
          .src1 = reg(vec, true)}) && branch(&m, false, 0, 2) &&
      nyr_mach_begin_block(&m, 2, &b) &&
      call(&m, unused1, opaque ? "foreign_audit" : known) &&
      call(&m, unused2, known) &&
      nyr_mach_emit(&m, (nyr_mach_inst_t){.opcode = NYR_MACH_RET,
          .src0 = reg(result, false), .effects = NYR_MACH_EFFECT_CONTROL}) &&
      nyr_mach_verify(&m, 0, err, sizeof(err));
  if (strict)
    setenv("NYTRIX_X64_STRICT_VZEROUPPER", "1", 1);
  else
    unsetenv("NYTRIX_X64_STRICT_VZEROUPPER");
  ok = ok && nyr_x64_mach_append_function(&code, defs, &nd, relocs, &nr, &m,
      target, "audit_ymm", false, err, sizeof(err));
  int sym = ok ? nyr_x64_obj_def_index(defs, nd, "audit_ymm") : -1;
  ok = ok && sym >= 0 && nr == 3;
  size_t count = 0, expected = strict ? 4 : opaque ? 2 : 1;
  if (ok) {
    const char *p = nyr_internal_x64_disasm(code.data + defs[sym].off,
                                          defs[sym].size, 0);
    while ((p = strstr(p, "vzeroupper"))) {
      ++count;
      p += sizeof("vzeroupper") - 1;
    }
    ok = count == expected;
  }
  unsigned char stub[] = {0x49, 0xbb, 0, 0, 0, 0, 0, 0, 0, 0,
                          0x41, 0xff, 0xe3};
  uintptr_t fn = (uintptr_t)&audit_stub;
  memcpy(stub + 2, &fn, sizeof(fn));
  size_t total = code.len + sizeof(stub);
  void *mem = ok ? nyr_opt_execmem_alloc(total) : MAP_FAILED;
  ok = ok && mem != MAP_FAILED;
  if (ok) {
    memcpy(mem, code.data, code.len);
    memcpy((unsigned char *)mem + code.len, stub, sizeof(stub));
    for (size_t i = 0; i < nr; ++i) {
      int32_t disp = (int32_t)(code.len - relocs[i].disp_off - 4);
      memcpy((unsigned char *)mem + relocs[i].disp_off, &disp, 4);
    }
    ok = nyr_opt_execmem_protect(mem, total) == 0;
  }
  for (branch_flag = 0; ok && branch_flag < 2; ++branch_flag) {
    uint64_t (*run)(void) = (uint64_t (*)(void))
        ((unsigned char *)mem + defs[sym].off);
    unsigned before = calls;
    uint64_t got = run();
    ok = got == (branch_flag ? 42u : 36u) && calls == before + 3;
    if (!ok)
      fprintf(stderr, "[ymm-cleanup] branch=%u got=%llu calls=%u\n",
              branch_flag, (unsigned long long)got, calls - before);
  }
  if (!ok) {
    fprintf(stderr, "[ymm-cleanup] opaque=%d strict=%d count=%zu expected=%zu: %s\n",
            opaque, strict, count, expected, err);
    if (sym >= 0)
      fputs(nyr_internal_x64_disasm(code.data + defs[sym].off,
                                    defs[sym].size, 0), stderr);
  }
  if (mem != MAP_FAILED)
    nyr_opt_execmem_free(mem, total);
  nyr_obj_free(&code);
  nyr_mach_func_free(&m);
  return ok;
}
#endif

int main(void) {
#if defined(__linux__) && defined(__x86_64__)
  const nyr_target_request_t request = nyr_target_request_make(
      NY_NATIVE_BACKEND_X86_64, NY_NATIVE_ABI_SYSV, "x86_64-linux-gnu", false);
  ny_native_target_info_t target = {0};
  if (!nyr_target_info_init(&target, &request))
    return 1;
  if (!(target.caps & NY_NATIVE_CAP_MACH_AVX2)) {
    puts("[ymm-cleanup] skipped: host has no AVX2");
    return 0;
  }
  const char *old = getenv("NYTRIX_X64_STRICT_VZEROUPPER");
  char *saved = old ? strdup(old) : NULL;
  bool ok = (!old || saved) && check(&target, false, false) &&
      check(&target, true, false) && check(&target, false, true) &&
      check(&target, true, true);
  if (saved) {
    setenv("NYTRIX_X64_STRICT_VZEROUPPER", saved, 1);
    free(saved);
  } else {
    unsetenv("NYTRIX_X64_STRICT_VZEROUPPER");
  }
  if (!ok)
    return 1;
  puts("[ymm-cleanup] eight paths: known/foreign call, clean/dirty join, strict/default");
#endif
  return 0;
}
