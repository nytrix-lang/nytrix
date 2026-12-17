/*
 * Exercise direct native ABI call placement, dead result elision and compact
 * outgoing stack adjustments, including the signed imm8 boundary.
 */
#if defined(__linux__) && defined(__x86_64__)
#include "code/backend/lower/machine.h"
#include "code/backend/mach/object.h"
#include "opt.h"
#include <inttypes.h>
#include <stdarg.h>

extern const char *nyr_internal_x64_disasm(const unsigned char *, int64_t,
                                           int64_t);

static unsigned calls;
static uint64_t sum_args(uint64_t n, ...) {
  ++calls;
  va_list ap;
  va_start(ap, n);
  uint64_t result = 0;
  for (uint64_t i = 1; i < n; ++i)
    result += va_arg(ap, uint64_t);
  va_end(ap);
  return result;
}

static nyr_mach_operand_t vr(nyr_mach_reg_t v) {
  return (nyr_mach_operand_t){.kind = NYR_MACH_OPERAND_VREG,
                              .reg_class = NYR_MACH_REGCLASS_GPR,
                              .as.reg = v};
}

static int64_t arg_value(size_t i, unsigned mode) {
  switch (mode) {
  case 1: return INT64_C(0x100000000) + (int64_t)i;
  case 2: return (int64_t)INT32_MIN + (int64_t)i - 6;
  case 3: return (int64_t)INT32_MAX + (int64_t)i - 6;
  default: return 1000 + (int64_t)i;
  }
}

static bool check(const ny_native_target_info_t *target, size_t argc,
                  bool live, unsigned mode) {
  nyr_mach_func_t mach = {0};
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t defs[2] = {0};
  nyr_x64_obj_reloc_t relocs[2] = {0};
  size_t nd = 0, nr = 0;
  uint32_t block = 0;
  char err[256] = {0};
  nyr_mach_operand_t *args = calloc(argc, sizeof(*args));
  bool ok = args && nyr_mach_begin_block(&mach, 0, &block);
  uint64_t expected = 0;
  for (size_t i = 0; ok && i < argc; ++i) {
    int64_t value = i == 0 ? (int64_t)argc :
        arg_value(i, mode);
    if (i)
      expected += (uint64_t)value;
    nyr_mach_operand_t imm = {.kind = NYR_MACH_OPERAND_IMM, .as.imm = value};
    nyr_mach_reg_t v;
    ok = nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &v);
    if (ok) {
      args[i] = vr(v);
      ok = nyr_mach_emit(&mach, (nyr_mach_inst_t){.opcode = NYR_MACH_COPY,
                                               .dst = args[i], .src0 = imm});
    }
  }
  nyr_mach_reg_t result = 0;
  ok = ok && nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &result);
  if (ok) {
    ok = nyr_mach_emit(&mach, (nyr_mach_inst_t){
        .opcode = NYR_MACH_CALL, .dst = vr(result),
        .src0 = {.kind = NYR_MACH_OPERAND_SYMBOL, .as.symbol = "audit_sum_args"},
        .args = args, .args_len = argc, .call_is_extern = true,
        .call_is_variadic = true, .effects = NYR_MACH_EFFECT_CALL});
    if (ok)
      args = NULL; /* machine instruction owns the argument array */
  }
  nyr_mach_operand_t ret = vr(result);
  if (!live) {
    nyr_mach_reg_t v;
    ok = ok && nyr_mach_alloc_typed_vreg(&mach, NYR_MACH_TYPE_I64, &v);
    if (ok) {
      ret = vr(v);
      ok = nyr_mach_emit(&mach, (nyr_mach_inst_t){.opcode = NYR_MACH_COPY,
          .dst = ret, .src0 = {.kind = NYR_MACH_OPERAND_IMM, .as.imm = 42}});
    }
  }
  ok = ok && nyr_mach_emit(&mach, (nyr_mach_inst_t){.opcode = NYR_MACH_RET,
      .src0 = ret, .effects = NYR_MACH_EFFECT_CONTROL}) &&
      nyr_mach_verify(&mach, 0, err, sizeof(err)) &&
      nyr_x64_mach_append_function(&code, defs, &nd, relocs, &nr, &mach,
                                   target, "audit_call", false, err, sizeof(err));
  int sym = ok ? nyr_x64_obj_def_index(defs, nd, "audit_call") : -1;
  ok = ok && sym >= 0 && nr == 1 && relocs[0].disp_off + 4 <= code.len;
  if (ok) {
    const unsigned char *p = code.data + relocs[0].disp_off + 4;
    size_t stack_bytes = ((argc - 6) * 8 + 15) & ~(size_t)15;
    /*
     * The first instruction after the call restores the outgoing stack.
     * A 128-byte adjustment cannot be represented by signed imm8.
     */
    if (stack_bytes <= 127)
      ok = p[0] == 0x48 && p[1] == 0x83 && p[2] == 0xc4 && p[3] == stack_bytes;
    else
      ok = p[0] == 0x48 && p[1] == 0x81 && p[2] == 0xc4 && p[3] == 128 &&
           p[4] == 0 && p[5] == 0 && p[6] == 0;
    if (!ok)
      fprintf(stderr, "[x64-call-cleanup] outgoing stack encoding: %zu\n",
              stack_bytes);
    if (ok && !live) {
      p += stack_bytes <= 127 ? 4 : 7;
      /*
       * The discarded return must not first be copied out of RAX. The next
       * instruction is the materialization of the real return constant.
       */
      ok = (p[0] == 0x31 && p[1] == 0xc0) || p[0] == 0xb8;
    }
    if (ok) {
      const char *listing = nyr_internal_x64_disasm(
          code.data + defs[sym].off, defs[sym].size, 0);
      /*
       * Each unique argument literal appears once, at its actual use.
       */
      for (size_t i = 1; ok && i < argc && mode < 2; ++i) {
        char needle[64];
        uint64_t value = (uint64_t)arg_value(i, mode);
        snprintf(needle, sizeof(needle), ", 0x%" PRIx64 "\t", value);
        const char *first = strstr(listing, needle);
        ok = first && !strstr(first + strlen(needle), needle);
      }
      /*
       * Every eligible stack argument is encoded directly as a sign-extending
       * MOV r/m64,imm32. Out-of-range values must use a full-width load.
       */
      for (size_t i = 6; ok && i < argc; ++i) {
        int64_t value = arg_value(i, mode);
        if (value < INT32_MIN || value > INT32_MAX || value == 0)
          continue;
        size_t off = (i - 6) * 8;
        unsigned char bytes[8] = {0x48, 0xc7, off ? 0x44 : 0x04, 0x24};
        size_t n = 4;
        if (off)
          bytes[n++] = (unsigned char)off;
        int32_t imm = (int32_t)value;
        /*
         * The nonzero displacement form has nine bytes.
         */
        bool found = false;
        for (size_t j = defs[sym].off; j + n + 4 <= code.len; ++j)
          if (!memcmp(code.data + j, bytes, n) &&
              !memcmp(code.data + j + n, &imm, 4)) {
            found = true;
            break;
          }
        ok = found;
      }
    }
  }
  /*
   * Resolve the emitted call locally to a trampoline to the C oracle.
   * This works independently of the address distance to the test binary.
   */
  unsigned char stub[] = {0x49, 0xbb, 0, 0, 0, 0, 0, 0, 0, 0,
                          0x41, 0xff, 0xe3};
  uintptr_t fn = (uintptr_t)&sum_args;
  memcpy(stub + 2, &fn, sizeof(fn));
  size_t total = code.len + sizeof(stub);
  void *mem = ok ? nyr_opt_execmem_alloc(total) : MAP_FAILED;
  ok = ok && mem != MAP_FAILED;
  if (ok) {
    memcpy(mem, code.data, code.len);
    memcpy((unsigned char *)mem + code.len, stub, sizeof(stub));
    int32_t displacement = (int32_t)(code.len - relocs[0].disp_off - 4);
    memcpy((unsigned char *)mem + relocs[0].disp_off, &displacement, 4);
    ok = nyr_opt_execmem_protect(mem, total) == 0;
  }
  if (ok) {
    uint64_t (*run)(void) =
        (uint64_t (*)(void))((unsigned char *)mem + defs[sym].off);
    unsigned before = calls;
    uint64_t got = run();
    ok = calls == before + 1 && got == (live ? expected : 42);
    if (!ok)
      fprintf(stderr, "[x64-call-cleanup] got=%" PRIu64
                      " expected=%" PRIu64 " calls=%u\n",
              got, live ? expected : UINT64_C(42), calls - before);
  }
  if (!ok) {
    fprintf(stderr, "[x64-call-cleanup] argc=%zu live=%d mode=%u: %s\n",
            argc, live, mode, err);
    if (sym >= 0)
      fputs(nyr_internal_x64_disasm(code.data + defs[sym].off,
                                    defs[sym].size, 0), stderr);
  }
  if (mem != MAP_FAILED)
    nyr_opt_execmem_free(mem, total);
  free(args);
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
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
  for (unsigned i = 0; i < 2; ++i)
    for (unsigned live = 0; live < 2; ++live)
      for (unsigned mode = 0; mode < 4; ++mode)
        if (!check(&target, i ? 22 : 7, live != 0, mode))
          return 1;
  puts("[x64-call-cleanup] sixteen direct-call ABI cases passed");
#endif
  return 0;
}
