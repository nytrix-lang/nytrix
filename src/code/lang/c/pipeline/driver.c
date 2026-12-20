/*
 * Command-line driver and option dispatch for the standalone C compiler.
 */
#include "base/compat.h"
#include "base/debug.h"
#include "code/lang/c/parser/parse.h"

#include "base/version.h"
#include "code/backend/core/api.h"
#include "code/backend/core/internal.h"
#include "code/backend/core/nyr.h"
#include "code/backend/lower/machine.h"
#include "code/backend/mach/verify.h"
#include "code/backend/mach/object.h"
#include "nyc_help.h"

#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <nyr/nyr.h>

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#if defined(__unix__) || defined(__APPLE__)
#include <sys/wait.h>
#include <unistd.h>
#endif

/*
 * NYC_TIME=1 prints one phase line per translation unit on stderr. Kbuild
 * runs one compiler process per unit, so the line is complete when printed
 * and no cross-process accounting is needed.
 */
static double nyc_phase_ms(unsigned long long ns) {
  return (double)ns / 1000000.0;
}

/*
 * NYC_TIME=1 also attributes optimizer time per pass. The pass names come
 * from the pipeline's own static control table, so the pointers stay valid
 * for the life of the process.
 */
#define NYC_MAX_PASS_BUCKETS 128

typedef struct {
  const char *name;
  double ms;
  unsigned long long calls;
  size_t insts_before;
  size_t insts_after;
} nyc_pass_bucket_t;

static nyc_pass_bucket_t nyc_pass_buckets[NYC_MAX_PASS_BUCKETS];
static size_t nyc_pass_bucket_count;

static void nyc_pass_accumulate(const nyr_opt_stats_t *stats) {
  for (size_t i = 0; stats && i < stats->pass_count; ++i) {
    const nyr_pass_stat_t *pass = &stats->passes[i];
    if (!pass->name)
      continue;
    size_t slot = 0;
    while (slot < nyc_pass_bucket_count &&
           strcmp(nyc_pass_buckets[slot].name, pass->name) != 0)
      ++slot;
    if (slot == nyc_pass_bucket_count) {
      if (nyc_pass_bucket_count == NYC_MAX_PASS_BUCKETS)
        continue;
      nyc_pass_buckets[slot].name = pass->name;
      ++nyc_pass_bucket_count;
    }
    nyc_pass_buckets[slot].ms += pass->time_ms;
    nyc_pass_buckets[slot].calls += 1;
    nyc_pass_buckets[slot].insts_before += pass->before_insts;
    nyc_pass_buckets[slot].insts_after += pass->after_insts;
  }
}

static int nyc_pass_bucket_compare(const void *a, const void *b) {
  const nyc_pass_bucket_t *left = a, *right = b;
  if (left->ms < right->ms)
    return 1;
  if (left->ms > right->ms)
    return -1;
  return 0;
}

static char *read_source(const char *path, size_t *length) {
  if (strcmp(path, "-") == 0) {
    size_t capacity = 4096, used = 0;
    char *source = malloc(capacity);
    if (!source)
      return NULL;
    for (;;) {
      size_t read = fread(source + used, 1, capacity - used - 1, stdin);
      used += read;
      if (ferror(stdin)) {
        free(source);
        return NULL;
      }
      if (feof(stdin))
        break;
      if (capacity > SIZE_MAX / 2) {
        free(source);
        return NULL;
      }
      capacity *= 2;
      char *grown = realloc(source, capacity);
      if (!grown) {
        free(source);
        return NULL;
      }
      source = grown;
    }
    source[used] = '\0';
    *length = used;
    return source;
  }
  FILE *file = fopen(path, "rb");
  if (!file)
    return NULL;
  if (fseek(file, 0, SEEK_END) != 0) {
    fclose(file);
    return NULL;
  }
  long size = ftell(file);
  if (size < 0 || (uintmax_t)size > SIZE_MAX - 1 ||
      fseek(file, 0, SEEK_SET) != 0) {
    fclose(file);
    return NULL;
  }
  size_t bytes = (size_t)size;
  char *source = malloc(bytes + 1);
  if (!source) {
    fclose(file);
    return NULL;
  }
  size_t read = fread(source, 1, bytes, file);
  bool ok = read == bytes && !ferror(file);
  fclose(file);
  if (!ok) {
    free(source);
    return NULL;
  }
  source[bytes] = '\0';
  *length = bytes;
  return source;
}

static int nyc_handle_probe_options(int argc, char **argv) {
  for (int i = 1; i < argc; ++i) {
    if (strcmp(argv[i], "-Wa,--version") == 0) {
#if defined(__unix__) || defined(__APPLE__)
      execlp("as", "as", "--version", (char *)NULL);
      perror("nyc: cannot execute assembler 'as'");
#else
      fputs("nyc: assembler version query is unavailable on this host\n",
            stderr);
#endif
      return 1;
    }
    if (strcmp(argv[i], "-dumpversion") == 0) {
      puts("12.0.0");
      return 0;
    }
    if (strcmp(argv[i], "-dumpmachine") == 0) {
      puts("x86_64-linux-gnu");
      return 0;
    }
  }
  return -1;
}

static nyc_abi_t nyc_abi_for_target(const char *triple) {
  if (!triple || !*triple)
    return NYC_ABI_UNSUPPORTED;
  if ((strncmp(triple, "x86_64", 6) == 0 || strncmp(triple, "amd64", 5) == 0) &&
      (strstr(triple, "windows") || strstr(triple, "mingw") ||
       strstr(triple, "msvc")))
    return NYC_ABI_WIN64;
  if ((strncmp(triple, "aarch64", 7) == 0 ||
       strncmp(triple, "arm64", 5) == 0) &&
      strstr(triple, "linux") && !strstr(triple, "windows") &&
      !strstr(triple, "msvc") && !strstr(triple, "mingw"))
    return NYC_ABI_AAPCS64;
  if ((strncmp(triple, "i386", 4) == 0 || strncmp(triple, "i486", 4) == 0 ||
       strncmp(triple, "i586", 4) == 0 || strncmp(triple, "i686", 4) == 0) &&
      !strstr(triple, "windows") && !strstr(triple, "mingw") &&
      !strstr(triple, "msvc"))
    return NYC_ABI_I386;
  if ((strncmp(triple, "x86_64", 6) == 0 || strncmp(triple, "amd64", 5) == 0) &&
      !strstr(triple, "windows") && !strstr(triple, "mingw") &&
      !strstr(triple, "msvc"))
    return NYC_ABI_SYSV_X86_64;
  return NYC_ABI_UNSUPPORTED;
}

static bool nyc_func_uses_fp_or_simd(const nyr_func_t *func);

static bool nyc_eliminate_pure_self_calls(nyc_unit_t *unit) {
  for (size_t f = 0; f < unit->count; ++f) {
    if (!unit->function_local[f] || nyc_func_uses_fp_or_simd(&unit->funcs[f]))
      continue;
    nyr_func_t *func = &unit->funcs[f];
    bool pure = true, recursive = false;
    for (size_t i = 0; i < func->len; ++i) {
      const nyr_inst_t *in = &func->data[i];
      if (in->op == NYIR_CALL) {
        if (!in->symbol || strcmp(in->symbol, unit->names[f]) != 0) {
          pure = false;
          break;
        }
        recursive = true;
      } else if (in->op == NYIR_INLINE_ASM ||
                 (nyr_effective_effects(in) &
                  ~(NYIR_EFFECT_READ_LOCAL | NYIR_EFFECT_WRITE_LOCAL |
                    NYIR_EFFECT_CONTROL | NYIR_EFFECT_MAY_TRAP))) {
        pure = false;
        break;
      }
    }
    if (!pure || !recursive)
      continue;
    for (size_t i = 0; i < func->len; ++i) {
      nyr_inst_t *in = &func->data[i];
      if (in->op == NYIR_CALL && in->symbol &&
          strcmp(in->symbol, unit->names[f]) == 0) {
        in->flags |= NYIR_INST_F_EFFECTS_KNOWN;
        in->effects = NYIR_EFFECT_CALL;
      }
    }
    if (!nyr_cse(func) || !nyr_copy_prop(func) || !nyr_dce(func) ||
        !nyr_compact(func))
      return false;
    nyr_refresh_metadata(func);
  }
  return true;
}

static bool nyc_func_uses_va_list(const nyr_func_t *func) {
  if (!func)
    return false;
  for (size_t i = 0; i < func->len; ++i) {
    nyr_op_t op = func->data[i].op;
    if (op == NYIR_VA_SAVE || op == NYIR_VA_START || op == NYIR_VA_ARG)
      return true;
  }
  return false;
}

static bool nyc_ipa_finite_specialize_unit(nyc_unit_t *unit,
                                           bool position_independent,
                                           char *err, size_t err_len) {
  if (!unit || !unit->count)
    return true;
  bool *pure_fn = calloc(unit->count, sizeof(*pure_fn));
  if (!pure_fn)
    return false;
  size_t pure_count = 0;
  for (size_t fn = 0; fn < unit->count; ++fn) {
    bool binds_locally =
        unit->function_local[fn] ||
        (!position_independent && !unit->function_weak[fn]);
    const nyr_func_t *func = &unit->funcs[fn];
    if (!binds_locally || !unit->names[fn] || !unit->names[fn][0] ||
        func->return_aggregate_size || nyc_func_uses_va_list(func) ||
        nyc_func_uses_fp_or_simd(func))
      continue;
    bool pure = true, recursive = false;
    for (size_t i = 0; i < func->len; ++i) {
      const nyr_inst_t *in = &func->data[i];
      if (in->op == NYIR_CALL) {
        if (!in->symbol || strcmp(in->symbol, unit->names[fn]) != 0) {
          pure = false;
          break;
        }
        recursive = true;
      } else if (in->op == NYIR_INLINE_ASM ||
                 (nyr_effective_effects(in) &
                  ~(NYIR_EFFECT_READ_LOCAL | NYIR_EFFECT_WRITE_LOCAL |
                    NYIR_EFFECT_CONTROL | NYIR_EFFECT_MAY_TRAP))) {
        pure = false;
        break;
      }
    }
    if (pure && recursive) {
      pure_fn[fn] = true;
      ++pure_count;
    }
  }
  if (!pure_count) {
    free(pure_fn);
    return true;
  }
  for (size_t c = 0; c < unit->count; ++c) {
    nyr_func_t *caller = &unit->funcs[c];
    if (nyc_func_uses_va_list(caller) || !caller->has_symbol_calls)
      continue;
    for (size_t i = 0; i < caller->len; ++i) {
      nyr_inst_t *in = &caller->data[i];
      if (in->op != NYIR_CALL || !in->symbol || in->arg_sizes ||
          in->ret_aggregate_size ||
          (in->flags & ~(NYIR_INST_F_EXTERN | NYIR_INST_F_EFFECTS_KNOWN |
                         NYIR_INST_F_SYMBOL_NONPREEMPTIBLE)))
        continue;
      for (size_t fn = 0; fn < unit->count; ++fn) {
        if (pure_fn[fn] && strcmp(in->symbol, unit->names[fn]) == 0) {
          in->flags |=
              NYIR_INST_F_EFFECTS_KNOWN | NYIR_INST_F_SYMBOL_NONPREEMPTIBLE;
          in->effects = NYIR_EFFECT_CALL;
          break;
        }
      }
    }
  }
  nyr_inline_callee_t *all_local = calloc(pure_count, sizeof(*all_local));
  if (!all_local) {
    free(pure_fn);
    return false;
  }
  size_t idx = 0;
  for (size_t fn = 0; fn < unit->count; ++fn) {
    if (pure_fn[fn])
      all_local[idx++] = (nyr_inline_callee_t){.name = unit->names[fn],
                                               .func = &unit->funcs[fn]};
  }
  nyr_inline_set_c_unit_abi(true);
  nyr_set_inline_callees(all_local, pure_count);
  bool ok = true;
  for (size_t c = 0; ok && c < unit->count; ++c) {
    nyr_func_t *func = &unit->funcs[c];
    if (nyc_func_uses_va_list(func) || !func->has_symbol_calls)
      continue;
    size_t len_before = func->len;
    int nv_before = func->next_value;
    ok = nyr_ipa_finite_specialize(func);
    if (ok && (func->len != len_before || func->next_value != nv_before)) {
      ok = nyr_const_fold(func) && nyr_copy_prop(func) && nyr_dce(func) &&
           nyr_cfg_simplify(func) && nyr_dce(func) && nyr_compact(func);
      if (ok) {
        nyr_refresh_metadata(func);
        ok = nyr_verify(func, err, err_len);
      }
    }
  }
  nyr_set_inline_callees(NULL, 0);
  nyr_inline_set_c_unit_abi(false);
  free(all_local);
  free(pure_fn);
  return ok;
}

/*
 * Keep the SysV va_list layout, but expose no vector argument slots when the
 * target disables SSE. Early kernel callers can execute with CR4.OSFXSR=0.
 */
static void nyc_use_integer_varargs(nyr_func_t *func) {
  for (size_t i = 0; i < func->len; ++i) {
    nyr_inst_t *in = &func->data[i];
    if (in->op == NYIR_VA_SAVE)
      in->imm = 48;
    else if (in->op == NYIR_VA_START)
      in->imm = (in->imm & ~INT64_C(0xffff0000)) | (INT64_C(176) << 16);
  }
}

/*
 * -fconserve-stack must not disable inlining of small leaves without
 * addressable frame objects or outgoing calls.
 */
static bool nyc_stackless_inline_candidate(const nyr_func_t *func) {
  if (func->len > 24 || func->return_aggregate_size || func->param_count > 6)
    return false;
  size_t returns = 0;
  for (size_t i = 0; i < func->len; ++i) {
    const nyr_inst_t *in = &func->data[i];
    switch (in->op) {
    case NYIR_LOAD_LOCAL:
    case NYIR_STORE_LOCAL:
      if (in->imm < 0 || (uint64_t)in->imm >= func->param_count)
        return false;
      break;
    case NYIR_INLINE_ASM:
      /*
       * This private NYIR form is the logical shift operator, not user asm.
       */
      if (in->imm != -23 || !in->symbol ||
          strcmp(in->symbol, "unsigned-shift-right") != 0)
        return false;
      break;
    case NYIR_RET:
      ++returns;
      break;
    case NYIR_NOP:
    case NYIR_LABEL:
    case NYIR_COPY:
    case NYIR_CONST_I64:
    case NYIR_LOAD_I64:
    case NYIR_STORE_I64:
    case NYIR_ADD_I64:
    case NYIR_SUB_I64:
    case NYIR_AND_I64:
    case NYIR_OR_I64:
    case NYIR_XOR_I64:
    case NYIR_SHL_I64:
    case NYIR_SAR_I64:
    case NYIR_CMP_I64:
    case NYIR_SELECT_I64:
      break;
    default:
      return false;
    }
  }
  return returns == 1;
}

/*
 * A `static inline` shim that forwards directly to one external function
 * should not survive as a separately allocated frame when -fconserve-stack
 * is active.  GCC inlines these tiny wrappers even when their target lives
 * in an __init section.  Leaving the wrapper in ordinary .text both adds a
 * redundant call and creates a real .text -> .init.text reference which
 * modpost diagnoses as a lifetime violation.  Only side-effect-free argument
 * preparation plus the one call and return is eligible; general inlining
 * still enforces the call's ABI and effect summary.
 */
static bool nyc_tiny_call_forwarder_candidate(const nyr_func_t *func) {
  if (!func || func->len > 24 || func->return_aggregate_size ||
      func->param_count > 6)
    return false;
  size_t calls = 0, returns = 0;
  for (size_t i = 0; i < func->len; ++i) {
    const nyr_inst_t *in = &func->data[i];
    switch (in->op) {
    case NYIR_CALL:
      if (!in->symbol || (in->flags & NYIR_INST_F_SRET) ||
          in->imm < 0 || in->imm > NYIR_CALL_MAX_ARGS)
        return false;
      ++calls;
      break;
    case NYIR_RET:
      ++returns;
      break;
    case NYIR_LOAD_LOCAL:
    case NYIR_STORE_LOCAL:
      if (in->imm < 0 || (uint64_t)in->imm >= func->param_count)
        return false;
      break;
    case NYIR_CONST_I64:
    case NYIR_COPY:
    case NYIR_NOP:
    case NYIR_ADD_I64:
    case NYIR_AND_I64:
    case NYIR_OR_I64:
    case NYIR_SHL_I64:
    case NYIR_SAR_I64:
      break;
    default:
      return false;
    }
  }
  return calls == 1 && returns == 1;
}

/*
 * VA_START owns the ABI-specific initialization sequence and VA_SAVE may
 * expose the register-save area. Keep those functions out of the generic
 * optimizer until its alias handling models that state precisely. A plain
 * VA_ARG consumer operates on an incoming va_list and can still benefit from
 * ordinary scalar optimization; the VA_ARG instruction itself remains
 * effectful in NYIR.
 */
static bool nyc_func_initializes_va_list(const nyr_func_t *func) {
  if (!func)
    return false;
  for (size_t i = 0; i < func->len; ++i) {
    nyr_op_t op = func->data[i].op;
    if (op == NYIR_VA_SAVE || op == NYIR_VA_START)
      return true;
  }
  return false;
}

/*
 * Before SSA promotion, C scalar parameters use ABI local slots 0..N-1,
 * just like the native frontend. Re-entering a frame is only safe when no
 * stack object can escape to a recursive invocation.
 */
static bool nyc_func_can_rebind_tail_args(const nyr_func_t *func) {
  if (func->return_aggregate_size || nyc_func_uses_va_list(func))
    return false;
  for (size_t i = 0; i < func->param_count; ++i)
    if (!func->param_types || func->param_types[i] != NYIR_PARAM_I64)
      return false;
  for (size_t i = 0; i < func->len; ++i)
    if (func->data[i].op == NYIR_ADDR_LOCAL || func->data[i].op == NYIR_ALLOCA)
      return false;
  return true;
}

static bool nyc_func_uses_fp_or_simd(const nyr_func_t *func) {
  if (!func)
    return false;
  for (size_t i = 0; i < func->param_count; ++i) {
    if (func->param_types[i] == NYIR_PARAM_F32 ||
        func->param_types[i] == NYIR_PARAM_F64)
      return true;
    if (func->param_types[i] == NYIR_PARAM_AGGREGATE && func->param_abi) {
      uint32_t abi = func->param_abi[i];
      if (NYIR_ARG_AGG_CLASS(abi, 0) == NYIR_ARG_CLASS_SSE ||
          NYIR_ARG_AGG_CLASS(abi, 1) == NYIR_ARG_CLASS_SSE)
        return true;
    }
  }
  if (func->return_aggregate_classes[0] == NYIR_ARG_CLASS_SSE ||
      func->return_aggregate_classes[1] == NYIR_ARG_CLASS_SSE)
    return true;
  for (size_t i = 0; i < func->len; ++i) {
    const nyr_inst_t *inst = &func->data[i];
    nyr_op_t op = inst->op;
    if (inst->scalar_class == NYIR_SCALAR_F32 ||
        inst->scalar_class == NYIR_SCALAR_F64 ||
        (op >= NYIR_CONST_F64 && op <= NYIR_SQRT_F64) ||
        (op >= NYIR_CONST_F32 && op <= NYIR_CMP_F32) ||
        (op >= NYIR_VEC4_LOAD_F64 && op <= NYIR_VEC8_REDUCE_ADD_I64) ||
        op == NYIR_VEC4_REDUCE_ADD_F64 || op == NYIR_VEC4_SET1_I64 ||
        op == NYIR_VEC8_SET1_I64 || op == NYIR_SIN_F64 || op == NYIR_COS_F64)
      return true;
    if (op == NYIR_CALL) {
      if (inst->ret_aggregate_classes[0] == NYIR_ARG_CLASS_SSE ||
          inst->ret_aggregate_classes[1] == NYIR_ARG_CLASS_SSE)
        return true;
      for (size_t arg = 0; arg < NYIR_CALL_MAX_ARGS; ++arg) {
        nyr_scalar_class_t cls = nyr_call_arg_class_get(inst, arg);
        if (cls == NYIR_SCALAR_F32 || cls == NYIR_SCALAR_F64)
          return true;
      }
      for (size_t arg = 0; inst->arg_sizes && arg < (size_t)inst->imm; ++arg) {
        uint32_t abi = inst->arg_sizes[arg];
        if (NYIR_ARG_AGG_CLASS(abi, 0) == NYIR_ARG_CLASS_SSE ||
            NYIR_ARG_AGG_CLASS(abi, 1) == NYIR_ARG_CLASS_SSE)
          return true;
      }
    }
  }
  return false;
}

typedef struct {
  const char *target;
  const char **include_dirs;
  size_t include_count;
  size_t include_capacity;
  const char **forced_includes;
  size_t forced_include_count;
  size_t forced_include_capacity;
  nyc_macro_option_t *macros;
  size_t macro_count;
  size_t macro_capacity;
  nyc_path_map_t *path_maps;
  size_t path_map_count;
  size_t path_map_capacity;
  const char *output;
  const char *dependency_file;
  /*
   * Object path a preprocessing-only step should name in its .d file.
   */
  const char *dependency_target;
  nyr_opt_level_t optimization;
  bool optimize_size;
  bool compile_unit;
  bool assembly_output;
  bool code16;
  unsigned i386_regparm;
  unsigned i386_stack_alignment;
  bool verbose_assembly;
  bool preprocess;
  /*
   * -mcmodel=kernel: kernel builds let GNU as complete unencodable asm.
   */
  bool kernel_model;
  bool line_markers;
  bool require_x86;
  bool require_x86_64;
  bool short_wchar;
  bool unsigned_char;
  bool no_builtin;
  bool no_zero_initialized_in_bss;
  bool ms_extensions;
  bool plan9_extensions;
  bool no_std_includes;
  bool threaded;
  bool disable_vectorization;
  bool disable_sse;
  bool conserve_stack;
  bool omit_frame_pointer;
  bool position_independent;
  bool position_independent_disabled;
  bool retpoline_indirect_calls;
  bool retpoline_inline_calls;
  bool function_return_thunk_extern;
  bool indirect_branch_cs_prefix;
  bool cf_protection_branch;
  bool profile_functions;   /* -pg: call the profiling entry hook. */
  bool fentry_calls;        /* -mfentry: use __fentry__ instead of mcount. */
  unsigned stack_protector; /* 0: off, 1: frame objects, 2: strong, 3: all. */
  bool stack_guard_global;
  bool stack_guard_gs;
  int64_t stack_guard_offset;
  const char *stack_guard_symbol;
  bool dump_macros;
  bool print_file_name_plugin;
  bool assembler_fatal_warnings;
  bool stats;
} nyc_driver_t;

static nyr_inst_t nyc_guard_inst(nyr_op_t op) {
  return (nyr_inst_t){.op = op,
                      .dst = -1,
                      .a = -1,
                      .b = -1,
                      .c = -1,
                      .d = -1,
                      .e = -1,
                      .f = -1,
                      .scalar_class = NYIR_SCALAR_I64_RAW};
}

static int nyc_guard_source(nyr_inst_t *data, size_t *len, int *next,
                            const nyc_driver_t *driver, const char *symbol) {
  int address = -1;
  if (driver->stack_guard_global || !symbol) {
    nyr_inst_t in = nyc_guard_inst(driver->stack_guard_global ? NYIR_ADDR_SYMBOL
                                                              : NYIR_CONST_I64);
    address = in.dst = (*next)++;
    in.symbol = driver->stack_guard_global ? symbol : NULL;
    in.imm = driver->stack_guard_global ? 0 : driver->stack_guard_offset;
    data[(*len)++] = in;
  }
  nyr_inst_t load = nyc_guard_inst(
      driver->stack_guard_global ? NYIR_LOAD_I64 : NYIR_INLINE_ASM);
  load.dst = (*next)++;
  load.a = address;
  if (driver->stack_guard_global)
    load.flags = NYIR_INST_F_MEM_VOLATILE;
  else {
    load.imm = driver->stack_guard_gs ? -185 : -184;
    load.symbol = symbol ? symbol : "";
  }
  data[(*len)++] = load;
  return load.dst;
}

static bool nyc_protect_stack(nyr_func_t *func, const nyc_driver_t *driver,
                              char *err, size_t err_len) {
  size_t returns = 0;
  bool eligible = driver->stack_protector == 3;
  int64_t label = -1;
  for (size_t i = 0; i < func->len; ++i) {
    const nyr_inst_t *in = &func->data[i];
    returns += in->op == NYIR_RET;
    eligible |= (in->op == NYIR_ALLOCA &&
                 (driver->stack_protector >= 2 || in->imm >= 8)) ||
                (driver->stack_protector >= 2 && in->op == NYIR_ADDR_LOCAL) ||
                (in->op == NYIR_INLINE_ASM && in->symbol &&
                 strcmp(in->symbol, "__nyc_builtin_alloca_dynamic") == 0);
    if (in->op == NYIR_LABEL && in->imm > label)
      label = in->imm;
  }
  if (!eligible || !returns)
    return true;
  const char *symbol = driver->stack_guard_symbol;
  if (driver->stack_guard_global) {
    if (!symbol)
      symbol = "__nyc_extern___stack_chk_guard";
    else {
      char reference[256];
      int length =
          snprintf(reference, sizeof(reference), "__nyc_extern_%s", symbol);
      if (length < 0 || (size_t)length >= sizeof(reference) ||
          !(symbol = nyr_func_own_symbol_copy(func, reference))) {
        snprintf(err, err_len, "cannot name stack guard object");
        return false;
      }
    }
  }
  if (returns > (SIZE_MAX - 6) / 5 || func->len > SIZE_MAX - 6 - returns * 5 ||
      func->len + 6 + returns * 5 > SIZE_MAX / sizeof(*func->data) ||
      func->next_value > INT_MAX - 2 ||
      returns > (size_t)(INT_MAX - func->next_value - 2) / 4 ||
      label == INT64_MAX) {
    snprintf(err, err_len, "stack protector exceeds native IR limits");
    return false;
  }
  size_t capacity = func->len + 6 + returns * 5, len = 0;
  nyr_inst_t *data = malloc(capacity * sizeof(*data));
  if (!data) {
    snprintf(err, err_len, "out of memory adding stack protection");
    return false;
  }
  ++label;
  int next = func->next_value;
  int guard = nyc_guard_source(data, &len, &next, driver, symbol);
  nyr_inst_t store = nyc_guard_inst(NYIR_STACK_GUARD_STORE);
  store.a = guard;
  data[len++] = store;
  for (size_t i = 0; i < func->len; ++i) {
    if (func->data[i].op == NYIR_RET) {
      /*
       * Read the fixed frame word here, never through a pointer spilled
       * before user code: a buffer overflow could replace that pointer.
       */
      nyr_inst_t saved = nyc_guard_inst(NYIR_STACK_GUARD_LOAD);
      saved.dst = next++;
      data[len++] = saved;
      int current = nyc_guard_source(data, &len, &next, driver, symbol);
      nyr_inst_t compare = nyc_guard_inst(NYIR_CMP_I64);
      compare.dst = next++;
      compare.a = saved.dst;
      compare.b = current;
      compare.cmp = NYIR_CMP_NE;
      data[len++] = compare;
      nyr_inst_t branch = nyc_guard_inst(NYIR_BR_IF);
      branch.a = compare.dst;
      branch.imm = label;
      data[len++] = branch;
    }
    data[len++] = func->data[i];
  }
  nyr_inst_t failure = nyc_guard_inst(NYIR_LABEL);
  failure.imm = label;
  data[len++] = failure;
  failure = nyc_guard_inst(NYIR_CALL);
  failure.symbol = "__stack_chk_fail";
  failure.flags = NYIR_INST_F_EXTERN;
  data[len++] = failure;
  /*
   * A returning failure hook must not fall through to a normal epilogue.
   */
  failure = nyc_guard_inst(NYIR_INLINE_ASM);
  failure.symbol = "ud2";
  failure.effects = NYIR_EFFECT_CONTROL | NYIR_EFFECT_MAY_TRAP;
  data[len++] = failure;
  free(func->data);
  func->data = data;
  func->len = len;
  func->cap = capacity;
  func->next_value = next;
  func->has_symbol_calls = true;
  nyr_refresh_metadata(func);
  return nyr_verify(func, err, err_len);
}

/*
 * Prepend the profiling entry hook. The call takes no operands and is emitted
 * before the body, so any incoming parameter still live across it is saved by
 * the allocator rather than destroyed by the callee.
 */
static bool nyc_instrument_entry(nyr_func_t *func, const char *symbol,
                                 char *err, size_t err_len) {
  if (!func->len)
    return true;
  if (func->len > SIZE_MAX / sizeof(*func->data) - 1) {
    snprintf(err, err_len, "function is too large for entry instrumentation");
    return false;
  }
  nyr_inst_t *data = malloc((func->len + 1) * sizeof(*data));
  if (!data) {
    snprintf(err, err_len, "out of memory adding entry instrumentation");
    return false;
  }
  nyr_inst_t call = nyc_guard_inst(NYIR_CALL);
  call.symbol = symbol;
  call.flags = NYIR_INST_F_EXTERN;
  data[0] = call;
  memcpy(data + 1, func->data, func->len * sizeof(*data));
  free(func->data);
  func->data = data;
  func->len += 1;
  func->cap = func->len;
  func->has_symbol_calls = true;
  nyr_refresh_metadata(func);
  return nyr_verify(func, err, err_len);
}

static bool add_macro_option(nyc_driver_t *driver, const char *text,
                             bool undefine) {
  if (driver->macro_count == driver->macro_capacity) {
    size_t capacity = driver->macro_capacity ? driver->macro_capacity * 2 : 8;
    if (capacity < driver->macro_capacity ||
        capacity > SIZE_MAX / sizeof(*driver->macros))
      return false;
    nyc_macro_option_t *macros =
        realloc(driver->macros, capacity * sizeof(*macros));
    if (!macros)
      return false;
    driver->macros = macros;
    driver->macro_capacity = capacity;
  }
  driver->macros[driver->macro_count++] =
      (nyc_macro_option_t){.text = text, .undefine = undefine};
  return true;
}

static bool nyc_setup_macro_enabled(const nyc_driver_t *driver) {
  bool enabled = false;
  for (size_t i = 0; i < driver->macro_count; ++i) {
    const nyc_macro_option_t *option = &driver->macros[i];
    const char *text = option->text;
    if (strncmp(text, "_SETUP", 6) != 0 || (text[6] != '\0' && text[6] != '='))
      continue;
    enabled = !option->undefine;
  }
  return enabled;
}

static void usage(FILE *file) {
  ny_help_heading(file, "C compiler (NYC)");
  ny_help_print(file, nyc_compiler_help,
                sizeof(nyc_compiler_help) / sizeof(nyc_compiler_help[0]));
}

static bool nyc_assemble_source(const char *source, const char *output,
                                const char *target,
                                const char *const *include_dirs,
                                size_t include_count, bool fatal_warnings) {
#if defined(__unix__) || defined(__APPLE__)
  nyr_target_t host = {0};
  char target_err[256] = {0};
  if (!target) {
    if (!nyr_host_target(&host, target_err, sizeof(target_err))) {
      fprintf(stderr, "%s\n",
              target_err[0] ? target_err : "cannot determine host target");
      return false;
    }
    target = host.target;
  }
  nyc_abi_t abi = nyc_abi_for_target(target);
  if (abi != NYC_ABI_SYSV_X86_64 && abi != NYC_ABI_I386) {
    fprintf(stderr, "nyc: assembly input currently requires x86 ELF\n");
    return false;
  }
  if (include_count > (SIZE_MAX - 7) / 2) {
    fputs("nyc: too many assembler include directories\n", stderr);
    return false;
  }
  size_t arg_count = 5 + fatal_warnings + include_count * 2;
  char **args = calloc(arg_count + 1, sizeof(*args));
  if (!args) {
    fputs("nyc: out of memory preparing assembler command\n", stderr);
    return false;
  }
  size_t at = 0;
  args[at++] = "as";
  args[at++] = abi == NYC_ABI_I386 ? "--32" : "--64";
  if (fatal_warnings)
    args[at++] = "--fatal-warnings";
  for (size_t i = 0; i < include_count; ++i) {
    args[at++] = "-I";
    args[at++] = (char *)include_dirs[i];
  }
  args[at++] = "-o";
  args[at++] = (char *)output;
  args[at++] = (char *)source;
  args[at] = NULL;

  pid_t child = fork();
  if (child == 0) {
    execvp(args[0], args);
    perror("nyc: as");
    _exit(127);
  }
  if (child < 0) {
    perror("nyc: cannot start assembler");
    free(args);
    return false;
  }
  int status = 0;
  pid_t waited;
  do {
    waited = waitpid(child, &status, 0);
  } while (waited < 0 && errno == EINTR);
  free(args);
  if (waited < 0) {
    perror("nyc: cannot wait for assembler");
    return false;
  }
  return WIFEXITED(status) && WEXITSTATUS(status) == 0;
#else
  (void)source;
  (void)output;
  (void)target;
  (void)include_dirs;
  (void)include_count;
  (void)fatal_warnings;
  fputs("nyc: assembly input is unsupported on this platform\n", stderr);
  return false;
#endif
}

/*
 * Kernel assembly (.S) and linker scripts (.lds.S) are assembler-with-cpp in
 * GNU as syntax. That dialect keeps gas macro bodies, `\@`, line
 * continuations and apostrophes verbatim, which C token preprocessing by
 * definition does not, so hand these inputs to the standard C preprocessor in
 * assembler mode before GNU as consumes them.
 */
static bool nyc_preprocess_assembly(const char *source, const char *output,
                                    const nyc_driver_t *driver,
                                    const char *dependency_target) {
#if defined(__unix__) || defined(__APPLE__)
  size_t capacity = 16 + (driver->include_count + driver->forced_include_count +
                          driver->macro_count) *
                             2;
  char **args = calloc(capacity + 1, sizeof(*args));
  if (!args) {
    fputs("nyc: out of memory preparing preprocessor command\n", stderr);
    return false;
  }
  size_t at = 0;
  args[at++] = "cpp";
  args[at++] = "-x";
  args[at++] = "assembler-with-cpp";
  if (driver->code16)
    args[at++] = "-m16";
  else if (driver->target && nyc_abi_for_target(driver->target) == NYC_ABI_I386)
    args[at++] = "-m32";
  else if (driver->require_x86_64)
    args[at++] = "-m64";
  if (output) {
    args[at++] = "-o";
    args[at++] = (char *)output;
  }
  if (driver->no_std_includes)
    args[at++] = "-nostdinc";
  /*
   * No line markers: gas accepts them as comments, but linker scripts do not,
   * and the preprocessed text is a build artifact rather than a C file.
   */
  args[at++] = "-P";
  if (driver->dependency_file && dependency_target) {
    args[at++] = "-MD";
    args[at++] = "-MF";
    args[at++] = (char *)driver->dependency_file;
    args[at++] = "-MT";
    args[at++] = (char *)dependency_target;
  }
  for (size_t i = 0; i < driver->include_count; ++i) {
    args[at++] = "-I";
    args[at++] = (char *)driver->include_dirs[i];
  }
  for (size_t i = 0; i < driver->forced_include_count; ++i) {
    args[at++] = "-include";
    args[at++] = (char *)driver->forced_includes[i];
  }
  for (size_t i = 0; i < driver->macro_count; ++i) {
    args[at++] = driver->macros[i].undefine ? "-U" : "-D";
    args[at++] = (char *)driver->macros[i].text;
  }
  args[at++] = (char *)source;
  args[at] = NULL;

  pid_t child = fork();
  if (child == 0) {
    execvp(args[0], args);
    perror("nyc: cpp");
    _exit(127);
  }
  if (child < 0) {
    perror("nyc: cannot start preprocessor");
    free(args);
    return false;
  }
  int status = 0;
  pid_t waited;
  do {
    waited = waitpid(child, &status, 0);
  } while (waited < 0 && errno == EINTR);
  free(args);
  if (waited < 0) {
    perror("nyc: cannot wait for preprocessor");
    return false;
  }
  return WIFEXITED(status) && WEXITSTATUS(status) == 0;
#else
  (void)source;
  (void)output;
  (void)driver;
  (void)dependency_target;
  fputs("nyc: assembly preprocessing is unsupported on this platform\n",
        stderr);
  return false;
#endif
}

static bool append_quoted_include(char *buffer, size_t capacity, size_t *used,
                                  const char *path) {
  static const char prefix[] = "#include \"";
  size_t path_len = strlen(path);
  if (path_len > (SIZE_MAX - sizeof(prefix) - 2) / 2)
    return false;
  size_t needed = sizeof(prefix) - 1 + path_len + 2;
  for (size_t i = 0; i < path_len; ++i)
    if (path[i] == '\\' || path[i] == '"')
      ++needed;
  if (*used > capacity || needed > capacity - *used)
    return false;
  memcpy(buffer + *used, prefix, sizeof(prefix) - 1);
  *used += sizeof(prefix) - 1;
  for (size_t i = 0; i < path_len; ++i) {
    if (path[i] == '\\' || path[i] == '"')
      buffer[(*used)++] = '\\';
    buffer[(*used)++] = path[i];
  }
  buffer[(*used)++] = '"';
  buffer[(*used)++] = '\n';
  return true;
}

static bool add_forced_include(nyc_driver_t *driver, const char *path) {
  if (driver->forced_include_count == driver->forced_include_capacity) {
    size_t capacity = driver->forced_include_capacity
                          ? driver->forced_include_capacity * 2
                          : 4;
    if (capacity < driver->forced_include_capacity ||
        capacity > SIZE_MAX / sizeof(*driver->forced_includes))
      return false;
    const char **includes =
        realloc(driver->forced_includes, capacity * sizeof(*includes));
    if (!includes)
      return false;
    driver->forced_includes = includes;
    driver->forced_include_capacity = capacity;
  }
  driver->forced_includes[driver->forced_include_count++] = path;
  return true;
}

static bool add_path_map(nyc_driver_t *driver, const char *argument) {
  const char *separator = strchr(argument, '=');
  if (!separator || separator == argument)
    return false;
  size_t from_len = (size_t)(separator - argument);
  char *from = strndup(argument, from_len);
  char *to = strdup(separator + 1);
  if (!from || !to) {
    free(from);
    free(to);
    return false;
  }
  if (driver->path_map_count == driver->path_map_capacity) {
    size_t capacity =
        driver->path_map_capacity ? driver->path_map_capacity * 2 : 4;
    if (capacity < driver->path_map_capacity ||
        capacity > SIZE_MAX / sizeof(*driver->path_maps)) {
      free(from);
      free(to);
      return false;
    }
    nyc_path_map_t *maps = realloc(driver->path_maps, capacity * sizeof(*maps));
    if (!maps) {
      free(from);
      free(to);
      return false;
    }
    driver->path_maps = maps;
    driver->path_map_capacity = capacity;
  }
  driver->path_maps[driver->path_map_count++] =
      (nyc_path_map_t){.from = from, .to = to};
  return true;
}

static bool supported_by_default_flag(const char *option) {
  /*
   * Each listed switch requests behavior already guaranteed by the current
   * frontend/backend defaults (for example, no unwind/stack-protector
   * metadata, and one shared text/data section).
   * Options that need a distinct code-generation mode must be handled in
   * main() instead of being added here.
   */
  static const char *const flags[] = {
      "-std=gnu11",
      "-ffreestanding",
      "-fno-common",
      "-fno-PIE",
      "-fno-strict-aliasing",
      "-fno-strict-overflow",
      "-fno-asynchronous-unwind-tables",
      "-fno-delete-null-pointer-checks",
      "-fno-stack-protector",
      "-fno-builtin-wcslen",
      "-fno-function-sections",
      "-fno-data-sections",
      "-fno-jump-tables",
      /*
       * An alignment of one byte imposes no additional constraint on the
       * native emitter; Kbuild uses these to disable loop/jump padding.
       */
      "-falign-jumps=1",
      "-falign-loops=1",
      "-fno-gcse",
      "-mtune=generic",
      "-mno-red-zone",
      "-fno-stack-check",
      "-mcmodel=small",
  };
  for (size_t i = 0; i < sizeof(flags) / sizeof(flags[0]); ++i)
    if (strcmp(option, flags[i]) == 0)
      return true;
  /*
   * Warning controls are accepted for GCC driver compatibility, but NYC
   * currently does not implement warning diagnostics.
   */
  return strncmp(option, "-W", 2) == 0;
}

static bool write_make_path(FILE *file, const char *path, size_t length) {
  for (size_t i = 0; i < length; ++i) {
    char c = path[i];
    if (c == '$') {
      if (fputs("$$", file) == EOF)
        return false;
    } else {
      if ((c == ' ' || c == '#' || c == ':' || c == '\\') &&
          fputc('\\', file) == EOF)
        return false;
      if (fputc(c, file) == EOF)
        return false;
    }
  }
  return true;
}

typedef struct {
  FILE *file;
  const char *main_path;
  bool first;
} nyc_dependency_output_t;

static int write_dependency_path(const char *path, void *context) {
  nyc_dependency_output_t *output = context;
  if (output->main_path && strcmp(path, output->main_path) == 0)
    return 1;
  if ((!output->first && fputs(" \\\n  ", output->file) == EOF) ||
      !write_make_path(output->file, path, strlen(path)))
    return 0;
  output->first = false;
  return 1;
}

static bool write_dependency_file(const nyc_source_t *source, nyc_abi_t abi,
                                  const char *target, const char *path,
                                  char *err, size_t err_len) {
  FILE *dependencies = fopen(path, "wb");
  if (!dependencies) {
    snprintf(err, err_len, "cannot open dependency output '%s'", path);
    return false;
  }
  bool ok = write_make_path(dependencies, target, strlen(target)) &&
            fputs(": ", dependencies) != EOF;
  const char *main_path = source->base_path ? source->base_path : source->path;
  if (main_path && main_path[0] == '<')
    main_path = NULL;
  if (ok && main_path)
    ok = write_make_path(dependencies, main_path, strlen(main_path));
  nyc_dependency_output_t output = {
      .file = dependencies, .main_path = main_path, .first = !main_path};
  if (ok)
    ok = nyc_frontend_visit_dependencies(source, abi, write_dependency_path,
                                         &output, err, err_len);
  if (ok && fputs("\n", dependencies) == EOF)
    ok = false;
  if (dependencies && fclose(dependencies) != 0)
    ok = false;
  if (!ok && !err[0])
    snprintf(err, err_len, "cannot write dependency output '%s'", path);
  return ok;
}

static bool write_assembly_quoted_string(nyr_writer_t *writer,
                                         const char *text) {
  if (!nyr_put(writer, "\""))
    return false;
  for (const unsigned char *at = (const unsigned char *)text; *at; ++at) {
    if (*at == '\\' || *at == '"') {
      if (!nyr_printf(writer, "\\%c", *at))
        return false;
    } else if (*at < 0x20 || *at >= 0x7f) {
      if (!nyr_printf(writer, "\\%03o", *at))
        return false;
    } else {
      if (!nyr_printf(writer, "%c", *at))
        return false;
    }
  }
  return nyr_put(writer, "\"");
}

static bool write_assembly_data_bytes(nyr_writer_t *writer,
                                      const unsigned char *bytes,
                                      size_t length) {
  for (size_t offset = 0; offset < length;) {
    size_t count = length - offset;
    if (count > 16)
      count = 16;
    if (!nyr_put(writer, "\t.byte "))
      return false;
    for (size_t i = 0; i < count; ++i) {
      if ((i && !nyr_put(writer, ",")) ||
          !nyr_printf(writer, "0x%02x", bytes[offset + i]))
        return false;
    }
    if (!nyr_put(writer, "\n"))
      return false;
    offset += count;
  }
  return true;
}

typedef struct {
  size_t function;
  bool eligible;
  uint64_t seen;
  uint64_t blocked;
  uint64_t rejected;
  uint64_t applied;
  int64_t values[64];
} nyc_parameter_facts_t;

static uint64_t nyc_symbol_hash(const char *symbol, size_t length) {
  uint64_t hash = UINT64_C(1469598103934665603);
  for (size_t i = 0; i < length; ++i)
    hash = (hash ^ (unsigned char)symbol[i]) * UINT64_C(1099511628211);
  return hash;
}

static nyc_parameter_facts_t *
nyc_parameter_symbol(const nyc_unit_t *unit, nyc_parameter_facts_t *facts,
                     size_t mask, const char *symbol, size_t length) {
  if (!symbol || !length)
    return NULL;
  static const char prefix[] = "__nyc_extern_";
  if (length >= sizeof(prefix) - 1 &&
      memcmp(symbol, prefix, sizeof(prefix) - 1) == 0) {
    symbol += sizeof(prefix) - 1;
    length -= sizeof(prefix) - 1;
  }
  size_t slot = (size_t)nyc_symbol_hash(symbol, length) & mask;
  while (facts[slot].function) {
    const char *name = unit->names[facts[slot].function - 1];
    if (strlen(name) == length && memcmp(name, symbol, length) == 0)
      return &facts[slot];
    slot = (slot + 1) & mask;
  }
  return NULL;
}

static void nyc_parameter_asm_escapes(const nyc_unit_t *unit,
                                      nyc_parameter_facts_t *facts, size_t mask,
                                      const char *assembly) {
  if (!assembly)
    return;
  for (const char *at = assembly; *at;) {
    if (!(isalnum((unsigned char)*at) || *at == '_' || *at == '.' ||
          *at == '$')) {
      ++at;
      continue;
    }
    const char *begin = at++;
    while (isalnum((unsigned char)*at) || *at == '_' || *at == '.' ||
           *at == '$')
      ++at;
    nyc_parameter_facts_t *entry =
        nyc_parameter_symbol(unit, facts, mask, begin, (size_t)(at - begin));
    if (entry)
      entry->eligible = false;
  }
}

/*
 * Keep signatures and calls intact. Only private, non-address-taken scalar
 * formals with the same constant at every direct call receive entry facts.
 */
static bool nyc_specialize_private_parameters(nyc_unit_t *unit,
                                              const nyc_driver_t *driver,
                                              unsigned opt_options, char *err,
                                              size_t err_len) {
  if (!unit->count || unit->count > SIZE_MAX / 2)
    return unit->count == 0;
  size_t capacity = 16;
  while (capacity < unit->count * 2) {
    if (capacity > SIZE_MAX / 2)
      return false;
    capacity *= 2;
  }
  nyc_parameter_facts_t *facts = calloc(capacity, sizeof(*facts));
  if (!facts)
    return false;
  size_t mask = capacity - 1;
  for (size_t f = 0; f < unit->count; ++f) {
    const char *name = unit->names[f];
    size_t slot = (size_t)nyc_symbol_hash(name, strlen(name)) & mask;
    while (facts[slot].function)
      slot = (slot + 1) & mask;
    facts[slot].function = f + 1;
    const nyr_func_t *func = &unit->funcs[f];
    facts[slot].eligible = unit->function_discardable[f] && func->param_count &&
                           func->param_count <= 64 &&
                           !func->return_aggregate_size &&
                           !nyc_func_uses_va_list(func);
    for (size_t p = 0; p < func->param_count && facts[slot].eligible; ++p)
      if (!func->param_types || func->param_types[p] != NYIR_PARAM_I64)
        facts[slot].blocked |= UINT64_C(1) << p;
    for (size_t i = 0; facts[slot].eligible && i < func->len; ++i)
      if (func->data[i].op == NYIR_ADDR_LOCAL && func->data[i].imm >= 0 &&
          (uint64_t)func->data[i].imm < func->param_count)
        facts[slot].blocked |= UINT64_C(1) << func->data[i].imm;
  }
  for (size_t d = 0; d < unit->data_count; ++d)
    for (size_t r = 0; r < unit->data[d].reloc_count; ++r) {
      const char *symbol = unit->data[d].relocs[r].symbol;
      nyc_parameter_facts_t *entry = nyc_parameter_symbol(
          unit, facts, mask, symbol, symbol ? strlen(symbol) : 0);
      if (entry)
        entry->eligible = false;
    }
  for (size_t a = 0; a < unit->alias_count; ++a) {
    const char *symbol = unit->aliases[a].target;
    nyc_parameter_facts_t *entry = nyc_parameter_symbol(
        unit, facts, mask, symbol, symbol ? strlen(symbol) : 0);
    if (entry)
      entry->eligible = false;
  }
  nyc_parameter_asm_escapes(unit, facts, mask, unit->raw_file_scope_asm);
  bool changed = true, ok = true;
  while (ok && changed) {
    changed = false;
    for (size_t s = 0; s < capacity; ++s) {
      facts[s].seen = 0;
      facts[s].rejected = facts[s].blocked;
    }
    for (size_t f = 0; ok && f < unit->count; ++f) {
      const nyr_func_t *func = &unit->funcs[f];
      if (func->next_value <= 0)
        continue;
      size_t values = (size_t)func->next_value;
      if (values > SIZE_MAX / (sizeof(int64_t) + 1)) {
        ok = false;
        break;
      }
      int64_t *constants = calloc(values, sizeof(*constants) + 1);
      if (!constants) {
        ok = false;
        break;
      }
      unsigned char *known = (unsigned char *)(constants + values);
      for (size_t i = 0; i < func->len; ++i) {
        const nyr_inst_t *in = &func->data[i];
        if (in->dst >= 0 && (size_t)in->dst < values) {
          if (in->op == NYIR_CONST_I64) {
            constants[in->dst] = in->imm;
            known[in->dst] = 1;
          } else if (in->op == NYIR_COPY && in->a >= 0 &&
                     (size_t)in->a < values && known[in->a]) {
            constants[in->dst] = constants[in->a];
            known[in->dst] = 1;
          }
        }
        if (in->op == NYIR_INLINE_ASM) {
          nyc_parameter_asm_escapes(unit, facts, mask, in->symbol);
          continue;
        }
        if (!in->symbol)
          continue;
        nyc_parameter_facts_t *entry = nyc_parameter_symbol(
            unit, facts, mask, in->symbol, strlen(in->symbol));
        if (!entry || !entry->eligible)
          continue;
        if (in->op == NYIR_ADDR_SYMBOL) {
          entry->eligible = false;
          continue;
        }
        if (in->op != NYIR_CALL)
          continue;
        const nyr_func_t *callee = &unit->funcs[entry->function - 1];
        int args[NYIR_CALL_MAX_ARGS], argc = 0;
        if (in->imm != (int64_t)callee->param_count ||
            !nyr_call_args(in, func->next_value, args, NYIR_CALL_MAX_ARGS,
                           &argc, NULL, 0)) {
          entry->eligible = false;
          continue;
        }
        for (int p = 0; p < argc; ++p) {
          uint64_t bit = UINT64_C(1) << p;
          int arg = args[p];
          if (arg < 0 || (size_t)arg >= values || !known[arg] ||
              ((entry->seen & bit) && entry->values[p] != constants[arg]))
            entry->rejected |= bit;
          else
            entry->values[p] = constants[arg];
          entry->seen |= bit;
        }
      }
      free(constants);
    }
    for (size_t s = 0; ok && s < capacity; ++s) {
      nyc_parameter_facts_t *entry = &facts[s];
      uint64_t apply = entry->seen & ~entry->rejected & ~entry->applied;
      if (!entry->eligible || !apply)
        continue;
      nyr_func_t *func = &unit->funcs[entry->function - 1];
      size_t count = (size_t)__builtin_popcountll(apply);
      if (count > (size_t)(INT_MAX - func->next_value) ||
          func->len > SIZE_MAX / sizeof(*func->data) - 2 * count) {
        ok = false;
        break;
      }
      nyr_inst_t *data = calloc(func->len + 2 * count, sizeof(*data));
      if (!data) {
        ok = false;
        break;
      }
      size_t at = 0;
      for (size_t p = 0; p < func->param_count; ++p) {
        if (!(apply & (UINT64_C(1) << p)))
          continue;
        int value = func->next_value++;
        nyr_inst_t constant = nyc_guard_inst(NYIR_CONST_I64);
        constant.dst = value;
        constant.imm = entry->values[p];
        data[at++] = constant;
        nyr_inst_t store = nyc_guard_inst(NYIR_STORE_LOCAL);
        store.a = value;
        store.imm = (int64_t)p;
        data[at++] = store;
      }
      memcpy(data + at, func->data, func->len * sizeof(*data));
      free(func->data);
      func->data = data;
      func->len += at;
      func->cap = func->len;
      entry->applied |= apply;
      changed = true;
      nyr_refresh_metadata(func);
      ok = nyr_optimize_with_options(func, driver->optimization, opt_options,
                                     err, err_len) &&
           nyr_verify(func, err, err_len);
    }
  }
  free(facts);
  if (!ok && !err[0])
    snprintf(err, err_len, "failed specializing private C parameter constants");
  return ok;
}

static bool write_assembly_data(nyr_writer_t *writer, const nyc_data_t *data,
                                const ny_native_target_info_t *target,
                                char *err, size_t err_len) {
  if (!data->name || !data->name[0] || (!data->bytes && data->len)) {
    snprintf(err, err_len, "NYC assembly output has invalid file-scope data");
    return false;
  }
  if (data->section) {
    bool zero_fill = strcmp(data->section, ".bss") == 0 ||
                     strncmp(data->section, ".bss.", 5) == 0;
    bool note = strncmp(data->section, ".note.", 6) == 0;
    if (zero_fill) {
      bool nonzero = data->reloc_count != 0;
      for (size_t i = 0; i < data->len && !nonzero; ++i)
        nonzero = data->bytes[i] != 0;
      if (nonzero) {
        snprintf(err, err_len, "nonzero initializer in BSS section `%s`",
                 data->section);
        return false;
      }
    }
    uint64_t flags = data->section_flags ? data->section_flags : 3;
    const bool no_flags = flags == UINT64_C(0x8000);
    if (no_flags)
      flags = 0;
    if (flags & ~(UINT64_C(1) | UINT64_C(2) | UINT64_C(4) | UINT64_C(0x10) |
                  UINT64_C(0x20) | UINT64_C(0x400))) {
      snprintf(err, err_len,
               "NYC assembly output does not support data-section flags "
               "0x%llx for `%s`",
               (unsigned long long)flags, data->section);
      return false;
    }
    if ((flags & 0x10) && !data->section_entsize) {
      snprintf(err, err_len,
               "NYC assembly output requires an entity size for merged "
               "section `%s`",
               data->section);
      return false;
    }
    char flag_text[8] = {0};
    size_t flag_len = 0;
    if (flags & 2)
      flag_text[flag_len++] = 'a';
    if (flags & 1)
      flag_text[flag_len++] = 'w';
    if (flags & 4)
      flag_text[flag_len++] = 'x';
    if (flags & 0x10)
      flag_text[flag_len++] = 'M';
    if (flags & 0x20)
      flag_text[flag_len++] = 'S';
    if (flags & 0x400)
      flag_text[flag_len++] = 'T';
    if (!nyr_put(writer, "\t.section ") ||
        !write_assembly_quoted_string(writer, data->section) ||
        !nyr_printf(writer, ",\"%s\",@%s", flag_text,
                    zero_fill ? "nobits"
                    : note    ? "note"
                              : "progbits") ||
        ((flags & 0x10) &&
         !nyr_printf(writer, ",%zu", data->section_entsize)) ||
        !nyr_put(writer, "\n"))
      return false;
  } else if (!nyr_put(writer,
                      /*
                       * A zero-length local object has nothing to put in
                       * .data; a symbol at the end of that section would
                       * share an address with the next object's first byte
                       * and modpost reports references from it by this name.
                       */
                      data->len == 0 && data->is_local && !data->reloc_count
                          ? "\t.bss\n"
                          : "\t.data\n")) {
    return false;
  }
  size_t alignment = data->alignment ? data->alignment : 1;
  if ((alignment & (alignment - 1)) || alignment > ((size_t)1 << 30)) {
    snprintf(err, err_len,
             "NYC assembly output has invalid data alignment %zu for `%s`",
             alignment, data->name ? data->name : "<unnamed>");
    return false;
  }
  if (!nyr_printf(writer, "\t.balign %zu\n", alignment))
    return false;
  if (data->is_local) {
    if (!nyr_printf(writer, "\t.local %s%s\n", target->symbol_prefix,
                    data->name))
      return false;
  } else if (data->is_weak) {
    if (!nyr_printf(writer, "\t.weak %s%s\n", target->symbol_prefix,
                    data->name))
      return false;
  } else if (!nyr_printf(writer, "\t.globl %s%s\n", target->symbol_prefix,
                         data->name)) {
    return false;
  }
  if (!nyr_printf(writer, "\t.type %s%s,%s\n%s%s:\n", target->symbol_prefix,
                  data->name, data->function_symbol ? "@function" : "@object",
                  target->symbol_prefix, data->name))
    return false;
  size_t cursor = 0;
  for (size_t emitted = 0; emitted < data->reloc_count; ++emitted) {
    const nyc_data_reloc_t *reloc = NULL;
    for (size_t i = 0; i < data->reloc_count; ++i) {
      if (data->relocs[i].offset >= cursor &&
          (!reloc || data->relocs[i].offset < reloc->offset))
        reloc = &data->relocs[i];
    }
    if (!reloc) {
      snprintf(err, err_len,
               "NYC assembly output has overlapping data relocations in `%s`",
               data->name);
      return false;
    }
    size_t width = reloc->width ? reloc->width : sizeof(uint64_t);
    bool absolute32 = reloc->type == NYC_DATA_RELOC_ABS32;
    bool absolute32s = reloc->type == NYC_DATA_RELOC_ABS32S;
    if (!reloc->symbol || !reloc->symbol[0] || reloc->offset > data->len ||
        width > data->len - reloc->offset ||
        (reloc->type == NYC_DATA_RELOC_PC32 && width != sizeof(uint32_t)) ||
        ((absolute32 || absolute32s) && width != sizeof(uint32_t)) ||
        (reloc->type != NYC_DATA_RELOC_PC32 &&
         reloc->type != NYC_DATA_RELOC_ABS64 && !absolute32 && !absolute32s)) {
      snprintf(err, err_len,
               "NYC assembly output has invalid data relocation in `%s` "
               "(type=%u width=%zu offset=%zu symbol=%s)",
               data->name, (unsigned)reloc->type, width, reloc->offset,
               reloc->symbol ? reloc->symbol : "(null)");
      return false;
    }
    if (!write_assembly_data_bytes(writer, data->bytes + cursor,
                                   reloc->offset - cursor))
      return false;
    if (reloc->type == NYC_DATA_RELOC_PC32) {
      if (!nyr_printf(writer, "\t.long %s", reloc->symbol))
        return false;
      if (reloc->addend && !nyr_printf(writer, "%+lld", reloc->addend))
        return false;
      if (!nyr_put(writer, "-.\n"))
        return false;
    } else if (absolute32s) {
      if (!nyr_printf(writer, "\t.reloc ., R_X86_64_32S, %s", reloc->symbol))
        return false;
      if (reloc->addend && !nyr_printf(writer, "%+lld", reloc->addend))
        return false;
      if (!nyr_put(writer, "\n\t.long 0\n"))
        return false;
    } else if (absolute32) {
      if (!nyr_printf(writer, "\t.long %s", reloc->symbol))
        return false;
      if (reloc->addend && !nyr_printf(writer, "%+lld", reloc->addend))
        return false;
      if (!nyr_put(writer, "\n"))
        return false;
    } else {
      if (!nyr_printf(writer, "\t.quad %s", reloc->symbol))
        return false;
      if (reloc->addend && !nyr_printf(writer, "%+lld", reloc->addend))
        return false;
      if (!nyr_put(writer, "\n"))
        return false;
    }
    cursor = reloc->offset + width;
  }
  if (!write_assembly_data_bytes(writer, data->bytes + cursor,
                                 data->len - cursor) ||
      !nyr_printf(writer, "\t.size %s%s,%zu\n", target->symbol_prefix,
                  data->name, data->len))
    return false;
  if (data->function_symbol)
    return true;
  if (data->section && strncmp(data->section, ".export_symbol", 14) == 0)
    return true;
  return nyr_printf(writer,
                    "\t.local %s__nyc_data_%s\n"
                    "\t.set %s__nyc_data_%s,%s%s\n",
                    target->symbol_prefix, data->name, target->symbol_prefix,
                    data->name, target->symbol_prefix, data->name);
}

/*
 * -fpatchable-function-entry=N[,M] and -mrecord-mcount shape the assembly text
 * of each function (NOP padding with a __patchable_function_entries record,
 * and a __mcount_loc record per profiling call). Set while parsing options.
 */
static unsigned nyc_patchable_total, nyc_patchable_before;
static unsigned nyc_min_function_alignment;
static bool nyc_record_mcount;
static size_t nyc_function_note_counter;

/*
 * Insert a formatted note into a malloc'd text at `at` (an offset).
 */
static char *nyc_text_insert(char *text, size_t at, const char *note) {
  size_t length = strlen(text), note_length = strlen(note);
  if (at > length || note_length > SIZE_MAX - length - 1) {
    free(text);
    return NULL;
  }
  char *grown = realloc(text, length + note_length + 1);
  if (!grown) {
    free(text);
    return NULL;
  }
  memmove(grown + at + note_length, grown + at, length - at + 1);
  memcpy(grown + at, note, note_length);
  return grown;
}

/*
 * Apply the patchable-entry padding and the mcount records to one function's
 * assembly. Returns a new malloc'd text, or NULL on allocation failure.
 */
static char *nyc_apply_entry_notes(const char *name, const char *text) {
  char *out = strdup(text);
  if (!out)
    return NULL;
  if (nyc_record_mcount) {
    static const char *const calls[] = {"\tcall\t__fentry__\n",
                                        "\tcall\tmcount\n"};
    for (size_t c = 0; c < 2; ++c) {
      size_t from = 0;
      char *at;
      while ((at = strstr(out + from, calls[c]))) {
        char note[256];
        size_t id = nyc_function_note_counter++;
        snprintf(note, sizeof(note),
                 ".Lnyc_mcount_%zu:\n", id);
        size_t offset = (size_t)(at - out);
        out = nyc_text_insert(out, offset, note);
        if (!out)
          return NULL;
        at = out + offset + strlen(note);
        size_t after = (size_t)(at - out) + strlen(calls[c]);
        snprintf(note, sizeof(note),
                 "\t.pushsection __mcount_loc,\"a\",@progbits\n"
                 "\t.quad .Lnyc_mcount_%zu\n\t.popsection\n",
                 id);
        out = nyc_text_insert(out, after, note);
        if (!out)
          return NULL;
        from = after + strlen(note);
      }
    }
  }
  if (nyc_patchable_total || nyc_min_function_alignment) {
    char label[512];
    int label_n = snprintf(label, sizeof(label), "\n%s:\n", name);
    if (label_n < 0 || (size_t)label_n >= sizeof(label)) {
      free(out);
      return NULL;
    }
    char *at = strstr(out, label);
    if (!at)
      return out;
    size_t label_offset = (size_t)(at - out) + 1;
    if (nyc_min_function_alignment) {
      char align[64];
      snprintf(align, sizeof(align), "\t.balign %u\n",
               nyc_min_function_alignment);
      out = nyc_text_insert(out, label_offset, align);
      if (!out || !nyc_patchable_total)
        return out;
      label_offset += strlen(align);
    }
    size_t id = nyc_function_note_counter++;
    /*
     * NOPs after the label (and after an endbr landing pad).
     */
    size_t body = label_offset + strlen(name) + 2;
    if (!strncmp(out + body, "\tendbr64\n", 10))
      body += 10;
    unsigned after_count = nyc_patchable_total - nyc_patchable_before;
    if (after_count) {
      size_t note_size = (size_t)after_count * 5 + 1;
      char *nops = malloc(note_size);
      if (!nops) {
        free(out);
        return NULL;
      }
      for (unsigned i = 0; i < after_count; ++i)
        memcpy(nops + (size_t)i * 5, "\tnop\n", 5);
      nops[note_size - 1] = '\0';
      out = nyc_text_insert(out, body, nops);
      free(nops);
      if (!out)
        return NULL;
    }
    /*
     * NOPs before the label, recorded in __patchable_function_entries.
     */
    size_t note_size = 256 + (size_t)nyc_patchable_before * 5 + strlen(name);
    char *prefix = malloc(note_size);
    if (!prefix) {
      free(out);
      return NULL;
    }
    int written = snprintf(prefix, note_size, ".Lnyc_pfe_%zu:\n", id);
    size_t padding = (size_t)nyc_patchable_before * 5;
    if (written < 0 || (size_t)written >= note_size ||
        padding >= note_size - (size_t)written) {
      free(prefix);
      free(out);
      return NULL;
    }
    size_t n = (size_t)written;
    for (unsigned i = 0; i < nyc_patchable_before; ++i) {
      memcpy(prefix + n, "\tnop\n", 5);
      n += 5;
    }
    prefix[n] = '\0';
    out = nyc_text_insert(out, label_offset, prefix);
    if (!out) {
      free(prefix);
      return NULL;
    }
    /*
     * The record follows the label: its section is link-ordered to the
     * function symbol, which LLVM's assembler requires to be defined (in a
     * section) already. GNU as accepts either order.
     */
    size_t after_label = label_offset + (size_t)n + strlen(name) + 2;
    snprintf(prefix, note_size,
             "\t.pushsection __patchable_function_entries,"
             "\"awo\",@progbits,%s\n\t.align 8\n"
             "\t.quad .Lnyc_pfe_%zu\n\t.popsection\n",
             name, id);
    out = nyc_text_insert(out, after_label, prefix);
    free(prefix);
  }
  return out;
}

static bool write_c_function_assembly_text(
    nyr_writer_t *assembly, const char *function_assembly, const char *name,
    const nyr_func_t *function, bool cf_protection_branch, bool is_x86_64);

/*
 * The marker that follows a noreturn call only steers the optimizer. Leave it
 * out of the assembly: GCC emits nothing behind such a call, and objtool
 * reports any instruction there as unreachable.
 */
static bool
write_c_function_assembly(nyr_writer_t *assembly, const char *function_assembly,
                          const char *name, const nyr_func_t *function,
                          bool cf_protection_branch, bool is_x86_64) {
  static const char marker[] = "\tud2 # noreturn\n";
  static const char *const epilogue_prefixes[] = {".Lny_mach_epilogue_",
                                                  ".Lnyir_epilogue_"};
  size_t length = strlen(function_assembly);
  char *stripped = malloc(length + 1);
  if (!stripped)
    return false;
  size_t out = 0;
  for (const char *at = function_assembly; *at;) {
    if (!strncmp(at, marker, sizeof(marker) - 1)) {
      at += sizeof(marker) - 1;
      /*
       * Inlining can leave straight-line instructions behind the marker
       * (the `jmp` that joins an inlined BUG() to its caller). Control never
       * reaches them before the next label, so leave them out too; keep
       * directives, which may switch sections for other output.
       */
      while (*at == '\t' && at[1] != '.' && at[1] != '\0') {
        const char *line_end = strchr(at, '\n');
        if (!line_end)
          break;
        at = line_end + 1;
      }
      continue;
    }
    stripped[out++] = *at++;
  }
  stripped[out] = '\0';
  /*
   * An epilogue nothing jumps to (every path ends in a noreturn call or
   * loops forever) is dead code; GCC does not emit it and objtool flags it.
   */
  size_t name_len = strlen(name);
  for (size_t k = 0; k < 2; ++k) {
    size_t prefix_len = strlen(epilogue_prefixes[k]);
    char *label = malloc(prefix_len + name_len + 3);
    if (!label) {
      free(stripped);
      return false;
    }
    memcpy(label, epilogue_prefixes[k], prefix_len);
    memcpy(label + prefix_len, name, name_len);
    label[prefix_len + name_len] = '\0';
    size_t uses = 0;
    for (const char *at = stripped; (at = strstr(at, label));
         at += prefix_len + name_len) {
      char after = at[prefix_len + name_len];
      if (after != '_' && after != '.' && !(after >= '0' && after <= '9') &&
          !(after >= 'a' && after <= 'z') && !(after >= 'A' && after <= 'Z'))
        ++uses;
    }
    if (uses == 1) {
      char *definition = malloc(prefix_len + name_len + 4);
      if (definition) {
        snprintf(definition, prefix_len + name_len + 4, "\n%s:\n", label);
        char *at = strstr(stripped, definition);
        if (at) {
          char *keep = at + 1;
          char *line = at + strlen(definition);
          /*
           * Drop the label and the instruction lines after it.
           */
          while (*line == '\t' && line[1] != '.' && line[1] != '\0') {
            char *line_end = strchr(line, '\n');
            if (!line_end)
              break;
            line = line_end + 1;
          }
          memmove(keep, line, strlen(line) + 1);
        }
        free(definition);
      }
    }
    free(label);
  }
  if (is_x86_64 && (nyc_patchable_total || nyc_record_mcount ||
                    nyc_min_function_alignment)) {
    char *noted = nyc_apply_entry_notes(name, stripped);
    free(stripped);
    if (!noted)
      return false;
    stripped = noted;
  }
  bool ok = write_c_function_assembly_text(assembly, stripped, name, function,
                                           cf_protection_branch, is_x86_64);
  free(stripped);
  return ok;
}

static bool write_c_function_assembly_text(
    nyr_writer_t *assembly, const char *function_assembly, const char *name,
    const nyr_func_t *function, bool cf_protection_branch, bool is_x86_64) {
  if (!cf_protection_branch)
    return nyr_put(assembly, function_assembly);
  size_t name_len = strlen(name);
  size_t addressed_count = 0, capacity = 1;
  int64_t max_label = -1;
  for (size_t i = 0; i < function->len; ++i)
    if (function->data[i].op == NYIR_LABEL &&
        (function->data[i].flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN)) {
      ++addressed_count;
      if (function->data[i].imm > max_label)
        max_label = function->data[i].imm;
    }
  if (addressed_count > SIZE_MAX / 2)
    return false;
  while (capacity < addressed_count * 2) {
    if (capacity > SIZE_MAX / 2)
      return false;
    capacity *= 2;
  }
  uint64_t *addressed =
      addressed_count ? calloc(capacity, sizeof(*addressed)) : NULL;
  if (addressed_count && !addressed)
    return false;
  for (size_t i = 0; i < function->len && addressed; ++i)
    if (function->data[i].op == NYIR_LABEL &&
        (function->data[i].flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN) &&
        function->data[i].imm >= 0) {
      uint64_t id = (uint64_t)function->data[i].imm;
      size_t slot = (size_t)id & (capacity - 1);
      while (addressed[slot] && addressed[slot] != id + 1)
        slot = (slot + 1) & (capacity - 1);
      addressed[slot] = id + 1;
    }
  bool found_entry = false, ok = true;
  const char *copied = function_assembly;
  const char *endbr = is_x86_64 ? "\tendbr64\n" : "\tendbr32\n";
  for (const char *line = function_assembly; *line;) {
    const char *end = strchr(line, '\n');
    if (!end)
      break;
    size_t line_len = (size_t)(end - line);
    bool landing = line_len == name_len + 1 &&
                   memcmp(line, name, name_len) == 0 && line[name_len] == ':';
    found_entry |= landing;
    if (!landing && addressed && line_len > name_len + 10 &&
        memcmp(line, ".Lnyir_", 7) == 0 &&
        memcmp(line + 7, name, name_len) == 0 &&
        memcmp(line + 7 + name_len, "_L", 2) == 0) {
      const char *digits = line + 9 + name_len;
      char *tail = NULL;
      uint64_t id = strtoull(digits, &tail, 10);
      if (*digits >= '0' && *digits <= '9' && tail == end - 1 && *tail == ':' &&
          max_label >= 0 && id <= (uint64_t)max_label) {
        size_t slot = (size_t)id & (capacity - 1);
        while (addressed[slot] && addressed[slot] != id + 1)
          slot = (slot + 1) & (capacity - 1);
        landing = addressed[slot] != 0;
      }
    }
    if (landing) {
      size_t count = (size_t)(end + 1 - copied);
      if (count > INT_MAX ||
          !nyr_printf(assembly, "%.*s%s", (int)count, copied, endbr)) {
        ok = false;
        break;
      }
      copied = end + 1;
    }
    line = end + 1;
  }
  if (ok && found_entry)
    ok = nyr_put(assembly, copied);
  free(addressed);
  return ok && found_entry;
}

/*
 * Text peephole for i386 function bodies: a `movl %reg, mem` that is
 * immediately followed by `movl mem, %reg` leaves the register already
 * holding the value. Adjacent lines only, so no label or branch target can
 * sit between them. Returns the new length of the NUL-terminated text.
 */
static size_t nyc_i386_text_peephole(char *text) {
  char *in = text, *out = text;
  char *prev_start = NULL;
  size_t prev_len = 0;
  while (*in) {
    char *eol = strchr(in, '\n');
    size_t len = eol ? (size_t)(eol - in) + 1 : strlen(in);
    bool drop = false;
    if (prev_start && prev_len > 8 && len > 8 &&
        memcmp(prev_start, "\tmovl\t%", 7) == 0 &&
        memcmp(in, "\tmovl\t", 6) == 0) {
      /*
       * prev: "\tmovl\t%R, M\n"; this: "\tmovl\tM, %R\n"
       */
      const char *r = prev_start + 6;
      const char *comma = memchr(r, ',', prev_len);
      if (comma && comma[1] == ' ') {
        size_t rlen = (size_t)(comma - r);
        const char *m = comma + 2;
        size_t mlen = prev_len - (size_t)(m - prev_start) - 1;
        const char *cur_m = in + 6;
        if (len >= 6 + mlen + 2 + rlen + 1 && memcmp(cur_m, m, mlen) == 0 &&
            cur_m[mlen] == ',' && cur_m[mlen + 1] == ' ' &&
            memcmp(cur_m + mlen + 2, r, rlen) == 0 &&
            cur_m[mlen + 2 + rlen] == '\n' &&
            (memchr(m, '(', mlen) || memchr(m, '$', mlen) == NULL))
          drop = true;
      }
    }
    /*
     * "movl $sym, %r" + "addl $imm, %r" -> "movl $sym+imm, %r".
     */
    if (!drop && prev_start && prev_len > 10 &&
        memcmp(prev_start, "\tmovl\t$", 7) == 0 &&
        memcmp(in, "\taddl\t$0x", 9) == 0) {
      char *pcomma = memchr(prev_start, ',', prev_len);
      char *icomma = memchr(in, ',', len);
      if (pcomma && icomma && pcomma[1] == ' ' && icomma[1] == ' ') {
        size_t sym_len = (size_t)(pcomma - (prev_start + 7));
        const char *pr = pcomma + 2, *ir = icomma + 2;
        size_t prlen = prev_len - (size_t)(pr - prev_start) - 1;
        size_t irlen = len - (size_t)(ir - in) - 1;
        char *end = NULL;
        unsigned long value = strtoul(in + 9, &end, 16);
        const char *sym = prev_start + 7;
        bool ident = sym_len > 0 && !(sym[0] >= '0' && sym[0] <= '9');
        for (size_t k = 0; ident && k < sym_len; ++k)
          ident = (sym[k] >= 'a' && sym[k] <= 'z') ||
                  (sym[k] >= 'A' && sym[k] <= 'Z') ||
                  (sym[k] >= '0' && sym[k] <= '9') || sym[k] == '_' ||
                  sym[k] == '.';
        if (ident && end == icomma && value < 0x7fffffffUL && prlen == irlen &&
            memcmp(pr, ir, prlen) == 0 && in[len - 1] == '\n') {
          char fused[256];
          int written = snprintf(fused, sizeof(fused),
                                 "\tmovl\t$%.*s+%lu, %.*s\n", (int)sym_len,
                                 sym, value, (int)prlen, pr);
          if (written > 0 && (size_t)written < sizeof(fused) &&
              (size_t)written <= prev_len + len) {
            memcpy(out - prev_len, fused, (size_t)written);
            out = out - prev_len + (size_t)written;
            prev_len = (size_t)written;
            in += len;
            continue;
          }
        }
      }
    }
    if (!drop) {
      memmove(out, in, len);
      prev_start = out;
      prev_len = len;
      out += len;
    }
    in += len;
  }
  *out = '\0';
  return (size_t)(out - text);
}

/*
 * The stack encoder gives every C local slot its own frame word, and the
 * frontend allocates one per declaration, temporary, and inlined formal. After
 * optimization many stay live only briefly. Give slots that are only ever
 * loaded and stored (never addressed, never named by an inline-asm template)
 * the same interval coloring the encoder applies to value homes, and renumber
 * the slots densely so the frame shrinks. Loops extend an interval to the
 * whole loop it touches because a slot can carry a value around a back edge.
 */
static void nyc_rewrite_slot_list(nyr_func_t *f, nyr_inst_t *in,
                                  const int *remap, int remap_len) {
  const char *sym = in->symbol;
  if (!sym)
    return;
  const char *tag = strstr(sym, "nyc_slots=");
  size_t tag_len = sizeof("nyc_slots=") - 1;
  if (!tag) {
    tag = strstr(sym, "nyc_slot=");
    tag_len = sizeof("nyc_slot=") - 1;
  }
  if (!tag)
    return;
  char out[512];
  size_t prefix = (size_t)(tag - sym) + tag_len;
  if (prefix >= sizeof(out))
    return;
  memcpy(out, sym, prefix);
  size_t n = prefix;
  const char *cur = sym + prefix;
  char *end = NULL;
  for (;;) {
    long v = strtol(cur, &end, 10);
    if (end == cur || v < 0 || v >= remap_len)
      return;
    int w = snprintf(out + n, sizeof(out) - n, "%d", remap[v]);
    if (w < 0 || (size_t)w >= sizeof(out) - n)
      return;
    n += (size_t)w;
    if (*end != ',')
      break;
    out[n++] = ',';
    cur = end + 1;
  }
  size_t rest = strlen(end);
  if (n + rest + 1 > sizeof(out))
    return;
  memcpy(out + n, end, rest + 1);
  const char *owned = nyr_func_own_symbol_copy(f, out);
  if (owned)
    in->symbol = owned;
}

static void nyc_compact_local_slots(nyr_func_t *f) {
  if (!f || !f->len)
    { if (getenv("NYC_FRAME_STATS")) fprintf(stderr, "SLOTCOLOR bail 1\n"); return; }
  int max_slot = -1;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    switch (in->op) {
    case NYIR_LOAD_LOCAL:
    case NYIR_STORE_LOCAL:
    case NYIR_ADDR_LOCAL:
      if (in->imm > max_slot)
        max_slot = (int)in->imm;
      break;
    case NYIR_VA_SAVE:
    case NYIR_VA_START:
    case NYIR_VA_ARG:
      { if (getenv("NYC_FRAME_STATS")) fprintf(stderr, "SLOTCOLOR bail 2\n"); return; }
    case NYIR_LABEL:
      if (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN)
        { if (getenv("NYC_FRAME_STATS")) fprintf(stderr, "SLOTCOLOR bail 3\n"); return; }
      break;
    case NYIR_ADDR_SYMBOL:
      if (in->symbol && strncmp(in->symbol, "__nyc_local_label_", 18) == 0)
        { if (getenv("NYC_FRAME_STATS")) fprintf(stderr, "SLOTCOLOR bail 4\n"); return; }
      break;
    case NYIR_INLINE_ASM:
      if (in->symbol && strstr(in->symbol, "kvm_vmmcall"))
        { if (getenv("NYC_FRAME_STATS")) fprintf(stderr, "SLOTCOLOR bail 5\n"); return; }
      if (in->imm > 0 && (int)in->imm - 1 > max_slot)
        max_slot = (int)in->imm - 1;
      break;
    default:
      break;
    }
  }
  if (max_slot < 0 || max_slot > 4000)
    { if (getenv("NYC_FRAME_STATS")) fprintf(stderr, "SLOTCOLOR bail 6\n"); return; }
  for (size_t i = 0; i < f->param_count; ++i)
    if (f->param_types && f->param_types[i] == NYIR_PARAM_AGGREGATE)
      { if (getenv("NYC_FRAME_STATS")) fprintf(stderr, "SLOTCOLOR bail 7\n"); return; }
  size_t slots = (size_t)max_slot + 1;
  size_t params = f->param_count < slots ? f->param_count : slots;
  size_t len = f->len;
  bool *fixed = calloc(slots, sizeof(bool));
  size_t *first = malloc(slots * sizeof(size_t));
  size_t *last = calloc(slots, sizeof(size_t));
  int *remap = malloc(slots * sizeof(int));
  size_t *loop_head = malloc((len + 1) * sizeof(size_t));
  size_t *loop_tail = malloc((len + 1) * sizeof(size_t));
  int64_t max_label = -1;
  for (size_t i = 0; i < len; ++i)
    if (f->data[i].op == NYIR_LABEL && f->data[i].imm > max_label)
      max_label = f->data[i].imm;
  size_t *label_at =
      max_label >= 0 && max_label < (int64_t)(len + 1) * 4
          ? malloc(((size_t)max_label + 1) * sizeof(size_t))
          : NULL;
  if (!fixed || !first || !last || !remap || !loop_head || !loop_tail ||
      !label_at) {
    free(fixed);
    free(first);
    free(last);
    free(remap);
    free(loop_head);
    free(loop_tail);
    free(label_at);
    { if (getenv("NYC_FRAME_STATS")) fprintf(stderr, "SLOTCOLOR bail 8\n"); return; }
  }
  for (size_t s = 0; s < slots; ++s) {
    first[s] = SIZE_MAX;
    fixed[s] = s < params;
  }
  for (int64_t l = 0; l <= max_label; ++l)
    label_at[l] = SIZE_MAX;
  for (size_t i = 0; i < len; ++i)
    if (f->data[i].op == NYIR_LABEL)
      label_at[f->data[i].imm] = i;
  size_t loops = 0;
  for (size_t i = 0; i < len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    {
      /*
       * asm goto transfers control to the label in operand c like a branch
       */
      int64_t target = -1;
      if (in->op == NYIR_BR || in->op == NYIR_BR_IF)
        target = in->imm;
      else if (in->op == NYIR_INLINE_ASM &&
               (in->imm == -14 || in->imm == -82 || in->imm == -83))
        target = in->c;
      if (target >= 0 && target <= max_label && label_at[target] != SIZE_MAX &&
          label_at[target] <= i) {
        loop_head[loops] = label_at[target];
        loop_tail[loops] = i;
        ++loops;
      }
    }
    int slot = -1;
    if (in->op == NYIR_LOAD_LOCAL || in->op == NYIR_STORE_LOCAL)
      slot = (int)in->imm;
    else if (in->op == NYIR_ADDR_LOCAL && in->imm >= 0 && in->imm < (int64_t)slots)
      fixed[in->imm] = true;
    else if (in->op == NYIR_INLINE_ASM && in->imm > 0)
      fixed[in->imm - 1] = true;
    if (in->op == NYIR_INLINE_ASM && in->symbol) {
      const char *tag = strstr(in->symbol, "nyc_slots=");
      size_t tl = sizeof("nyc_slots=") - 1;
      if (!tag) {
        tag = strstr(in->symbol, "nyc_slot=");
        tl = sizeof("nyc_slot=") - 1;
      }
      if (tag) {
        const char *cur = tag + tl;
        for (;;) {
          char *end = NULL;
          long v = strtol(cur, &end, 10);
          if (end == cur || v < 0 || v >= (long)slots)
            break;
          fixed[v] = true;
          if (*end != ',')
            break;
          cur = end + 1;
        }
      }
    }
    if (slot >= 0 && (size_t)slot < slots) {
      if (first[slot] == SIZE_MAX)
        first[slot] = i;
      last[slot] = i;
    }
  }
  /*
   * Intervals, widened over every loop they touch.
   */
  for (size_t s = params; s < slots; ++s) {
    if (fixed[s] || first[s] == SIZE_MAX)
      continue;
    size_t lo = first[s], hi = last[s];
    bool grew = true;
    while (grew) {
      grew = false;
      for (size_t k = 0; k < loops; ++k)
        if (loop_head[k] <= hi && loop_tail[k] >= lo &&
            (loop_head[k] < lo || loop_tail[k] > hi)) {
          if (loop_head[k] < lo)
            lo = loop_head[k];
          if (loop_tail[k] > hi)
            hi = loop_tail[k];
          grew = true;
        }
    }
    first[s] = lo;
    last[s] = hi;
  }
  /*
   * Renumber: params keep their ids, then fixed slots, then colors.
   */
  int next = (int)params;
  for (size_t s = 0; s < slots; ++s)
    remap[s] = -1;
  for (size_t s = 0; s < params; ++s)
    remap[s] = (int)s;
  for (size_t s = params; s < slots; ++s)
    if (fixed[s] || first[s] == SIZE_MAX)
      remap[s] = next++;
  int color_base = next;
  size_t *color_last = calloc(slots + 1, sizeof(size_t));
  size_t colors = 0;
  if (color_last) {
    /*
     * order eligible slots by first use (slots are few: simple selection)
     */
    bool *done = calloc(slots, sizeof(bool));
    if (done) {
      for (;;) {
        size_t best = SIZE_MAX;
        for (size_t s = params; s < slots; ++s)
          if (remap[s] < 0 && !done[s] &&
              (best == SIZE_MAX || first[s] < first[best]))
            best = s;
        if (best == SIZE_MAX)
          break;
        done[best] = true;
        size_t c = 0;
        while (c < colors && color_last[c] >= first[best])
          ++c;
        if (c == colors)
          ++colors;
        color_last[c] = last[best];
        remap[best] = color_base + (int)c;
      }
      free(done);
    }
    free(color_last);
  }
  bool complete = true;
  for (size_t s = 0; s < slots; ++s)
    if (remap[s] < 0)
      complete = false;
  if (complete && color_base + (int)colors < (int)slots) {
    for (size_t i = 0; i < len; ++i) {
      nyr_inst_t *in = &f->data[i];
      if ((in->op == NYIR_LOAD_LOCAL || in->op == NYIR_STORE_LOCAL ||
           in->op == NYIR_ADDR_LOCAL) &&
          in->imm >= 0 && (size_t)in->imm < slots)
        in->imm = remap[in->imm];
      else if (in->op == NYIR_INLINE_ASM) {
        if (in->imm > 0 && (size_t)in->imm - 1 < slots)
          in->imm = remap[in->imm - 1] + 1;
        nyc_rewrite_slot_list(f, in, remap, (int)slots);
      }
    }
  }
  free(fixed);
  free(first);
  free(last);
  free(remap);
  free(loop_head);
  free(loop_tail);
  free(label_at);
}

static uint64_t nyc_edge_key(int64_t from, int64_t to, size_t labels) {
  return (uint64_t)from * (uint64_t)labels + (uint64_t)to;
}

int nyc_edge_compare(const void *a, const void *b) {
  uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b;
  return x < y ? -1 : x > y;
}

/*
 * True when no RET can be reached in `f`, treating the noreturn marker and a
 * call to any function in `names` as the end of a path. Functions with
 * computed jumps or address-taken labels are assumed to return.
 */
static bool nyc_function_never_returns(const nyr_func_t *f,
                                       const char *const *names,
                                       size_t name_count) {
  if (!f || !f->len)
    return false;
  int64_t max_label = -1;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_INLINE_ASM) {
      if (in->imm == -157 || in->imm == -146)
        return false;
      if ((in->imm == -14 || in->imm == -82 || in->imm == -83) &&
          in->c > max_label)
        max_label = in->c;
    }
    if (in->op == NYIR_LABEL) {
      if (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN)
        return false;
      if (in->imm > max_label)
        max_label = in->imm;
    }
    if ((in->op == NYIR_BR || in->op == NYIR_BR_IF) && in->imm > max_label)
      max_label = in->imm;
  }
  if (max_label > (int64_t)f->len * 4)
    return false;
  size_t labels = max_label < 0 ? 1 : (size_t)max_label + 1;
  bool *label_reached = calloc(labels, sizeof(*label_reached));
  if (!label_reached)
    return false;
  bool returns = false;
  for (bool changed = true; changed && !returns;) {
    changed = false;
    bool live = true;
    for (size_t i = 0; i < f->len && !returns; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_LABEL && in->imm >= 0 && label_reached[in->imm])
        live = true;
      if (!live)
        continue;
      if (in->op == NYIR_RET) {
        returns = true;
        break;
      }
      int64_t targets[2] = {-1, -1};
      if ((in->op == NYIR_BR || in->op == NYIR_BR_IF) && in->imm >= 0)
        targets[0] = in->imm;
      if (in->op == NYIR_INLINE_ASM &&
          (in->imm == -14 || in->imm == -82 || in->imm == -83) && in->c >= 0)
        targets[1] = in->c;
      for (int t = 0; t < 2; ++t)
        if (targets[t] >= 0 && !label_reached[targets[t]]) {
          label_reached[targets[t]] = true;
          changed = true;
        }
      bool ends = in->op == NYIR_BR ||
                  (in->op == NYIR_INLINE_ASM && in->symbol &&
                   !strcmp(in->symbol, "ud2 # noreturn"));
      if (in->op == NYIR_CALL && in->symbol)
        for (size_t k = 0; k < name_count && !ends; ++k)
          ends = !strcmp(in->symbol, names[k]);
      if (ends)
        live = false;
    }
  }
  free(label_reached);
  return !returns;
}

/*
 * Follow every call to a function in `names` with the noreturn marker, the
 * way a call to a declared noreturn function is lowered. Returns false when
 * the instruction buffer could not be rebuilt (the function is unchanged).
 */
static bool nyc_mark_noreturn_calls(nyr_func_t *f, const char *const *names,
                                    size_t name_count) {
  size_t marks = 0;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_CALL || !in->symbol)
      continue;
    for (size_t k = 0; k < name_count; ++k)
      if (!strcmp(in->symbol, names[k])) {
        ++marks;
        break;
      }
  }
  if (!marks)
    return true;
  nyr_inst_t *data = malloc((f->len + marks) * sizeof(*data));
  if (!data)
    return false;
  size_t len = 0;
  for (size_t i = 0; i < f->len; ++i) {
    data[len++] = f->data[i];
    const nyr_inst_t *in = &f->data[i];
    bool noreturn_call = false;
    if (in->op == NYIR_CALL && in->symbol)
      for (size_t k = 0; k < name_count && !noreturn_call; ++k)
        noreturn_call = !strcmp(in->symbol, names[k]);
    if (!noreturn_call)
      continue;
    nyr_inst_t marker = {.op = NYIR_INLINE_ASM,
                         .dst = -1,
                         .a = -1,
                         .b = -1,
                         .c = -1,
                         .d = -1,
                         .e = -1,
                         .f = -1,
                         .symbol = "ud2 # noreturn",
                         /*
                          * What the verifier derives for inline assembly.
                          */
                         .effects = NYIR_EFFECT_CALL | NYIR_EFFECT_VOLATILE |
                                    NYIR_EFFECT_UNKNOWN_SIDE_EFFECT};
    bool already = i + 1 < f->len && f->data[i + 1].op == NYIR_INLINE_ASM &&
                   f->data[i + 1].symbol &&
                   !strcmp(f->data[i + 1].symbol, "ud2 # noreturn");
    if (already)
      continue;
    data[len - 1].dst = -1;
    data[len++] = marker;
  }
  free(f->data);
  f->data = data;
  f->len = len;
  f->cap = f->len + marks;
  return true;
}

/*
 * Calls to noreturn functions and `__builtin_unreachable()` are followed by a
 * `ud2 # noreturn` marker that ends the path. Remove every instruction that
 * no path reaches any more (the rest of the block, and blocks whose only
 * predecessors were removed), so the object carries no code objtool would
 * report as unreachable. This runs before SSA construction, where the only
 * edges are BR, BR_IF and fallthrough. A function with computed jumps or
 * asm goto is left alone, since its label edges are not all visible here.
 *
 * Jump threading can leave `br.if (const == const)`: the constant a threaded
 * edge used to take from a phi now sits next to the test. Decide those
 * branches here so the paths they never take stop being reachable.
 */
static void nyc_fold_constant_branches(nyr_func_t *f) {
  if (!f || !f->len || f->next_value <= 0)
    return;
  bool *known = calloc((size_t)f->next_value, sizeof(*known));
  int64_t *value = calloc((size_t)f->next_value, sizeof(*value));
  if (!known || !value) {
    free(known);
    free(value);
    return;
  }
  for (unsigned round = 0; round < 3; ++round)
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->dst < 0 || in->dst >= f->next_value)
        continue;
      if (in->op == NYIR_CONST_I64) {
        known[in->dst] = true;
        value[in->dst] = in->imm;
      } else if (in->op == NYIR_CMP_I64 && in->a >= 0 && in->b >= 0 &&
                 in->a < f->next_value && in->b < f->next_value &&
                 known[in->a] && known[in->b] &&
                 (in->cmp == NYIR_CMP_EQ || in->cmp == NYIR_CMP_NE)) {
        known[in->dst] = true;
        value[in->dst] = (value[in->a] == value[in->b]) == (in->cmp == NYIR_CMP_EQ);
      }
    }
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (in->op != NYIR_BR_IF || in->a < 0 || in->a >= f->next_value ||
        !known[in->a])
      continue;
    if (value[in->a] != 0) {
      nyr_inst_t branch = {.op = NYIR_BR, .dst = -1, .a = -1, .b = -1,
                           .c = -1, .d = -1, .e = -1, .f = -1,
                           .imm = in->imm, .effects = NYIR_EFFECT_CONTROL};
      *in = branch;
    } else {
      nyr_inst_t nop = {.op = NYIR_NOP, .dst = -1, .a = -1, .b = -1,
                        .c = -1, .d = -1, .e = -1, .f = -1};
      *in = nop;
    }
  }
  free(known);
  free(value);
}

static void nyc_drop_code_after_trap(nyr_func_t *f) {
  if (!f || !f->len)
    return;
  nyc_fold_constant_branches(f);
  bool has_marker = false;
  int64_t max_label = -1;
  for (size_t i = 0; i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if (in->op == NYIR_INLINE_ASM) {
      if (in->imm == -157 || in->imm == -146) {
        if (getenv("NYC_DEBUG_PRUNE"))
          fprintf(stderr, "prune: skipped (indirect jump asm %lld)\n",
                  (long long)in->imm);
        return;
      }
      if ((in->imm == -14 || in->imm == -82 || in->imm == -83) &&
          in->c > max_label)
        max_label = in->c;
      if (in->symbol && !strcmp(in->symbol, "ud2 # noreturn"))
        has_marker = true;
    }
    if (in->op == NYIR_LABEL) {
      if (in->flags & NYIR_INST_F_LABEL_ADDRESS_TAKEN) {
        if (getenv("NYC_DEBUG_PRUNE"))
          fprintf(stderr, "prune: skipped (address-taken label)\n");
        return;
      }
      if (in->imm > max_label)
        max_label = in->imm;
    }
    if ((in->op == NYIR_BR || in->op == NYIR_BR_IF) && in->imm > max_label)
      max_label = in->imm;
  }
  if (getenv("NYC_DEBUG_PRUNE"))
    fprintf(stderr, "prune: marker=%d labels=%lld len=%zu\n", has_marker,
            (long long)max_label, f->len);
  (void)has_marker;
  if (max_label < 0 || max_label > (int64_t)f->len * 4)
    return;
  size_t labels = (size_t)max_label + 1;
  bool *label_reached = calloc(labels, sizeof(*label_reached));
  bool *reachable = calloc(f->len, sizeof(*reachable));
  if (!label_reached || !reachable) {
    free(label_reached);
    free(reachable);
    return;
  }
  for (bool changed = true; changed;) {
    changed = false;
    bool live = true;
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_LABEL && in->imm >= 0 && label_reached[in->imm])
        live = true;
      if (!live)
        continue;
      if (!reachable[i]) {
        reachable[i] = true;
        changed = true;
      }
      if ((in->op == NYIR_BR || in->op == NYIR_BR_IF) && in->imm >= 0 &&
          !label_reached[in->imm]) {
        label_reached[in->imm] = true;
        changed = true;
      }
      /*
       * asm goto and faulting accesses may also transfer to label `c`.
       */
      if (in->op == NYIR_INLINE_ASM &&
          (in->imm == -14 || in->imm == -82 || in->imm == -83) &&
          in->c >= 0 && !label_reached[in->c]) {
        label_reached[in->c] = true;
        changed = true;
      }
      if (in->op == NYIR_BR || in->op == NYIR_RET ||
          (in->op == NYIR_INLINE_ASM && in->symbol &&
           !strcmp(in->symbol, "ud2 # noreturn")))
        live = false;
    }
  }
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *in = &f->data[i];
    if (reachable[i] || in->op == NYIR_LABEL || in->op == NYIR_NOP)
      continue;
    nyr_inst_t nop = {.op = NYIR_NOP, .dst = -1, .a = -1, .b = -1,
                      .c = -1, .d = -1, .e = -1, .f = -1};
    *in = nop;
  }
  /*
   * Phi incoming values name the predecessor block. An edge whose branch was
   * removed (or whose block is gone) no longer exists; drop those pairs.
   */
  bool has_phi = false;
  for (size_t i = 0; i < f->len && !has_phi; ++i)
    has_phi = f->data[i].op == NYIR_PHI;
  if (has_phi) {
    uint64_t *edges = malloc((f->len + 1) * sizeof(*edges));
    size_t edge_count = 0;
    bool *label_exists = calloc(labels, sizeof(*label_exists));
    if (!edges || !label_exists) {
      free(edges);
      free(label_exists);
      free(label_reached);
      free(reachable);
      return;
    }
    int64_t current = -2;
    bool falls = true;
    for (size_t i = 0; i < f->len; ++i) {
      const nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_LABEL && in->imm >= 0) {
        label_exists[in->imm] = true;
        if (reachable[i] && falls && current >= 0 && edge_count <= f->len)
          edges[edge_count++] = nyc_edge_key(current, in->imm, labels);
        current = in->imm;
        falls = reachable[i];
        continue;
      }
      if (!reachable[i] || in->op == NYIR_NOP)
        continue;
      if ((in->op == NYIR_BR || in->op == NYIR_BR_IF) && in->imm >= 0 &&
          current >= 0 && edge_count <= f->len)
        edges[edge_count++] = nyc_edge_key(current, in->imm, labels);
      if (in->op == NYIR_INLINE_ASM &&
          (in->imm == -14 || in->imm == -82 || in->imm == -83) &&
          in->c >= 0 && current >= 0 && edge_count <= f->len)
        edges[edge_count++] = nyc_edge_key(current, in->c, labels);
      if (in->op == NYIR_BR || in->op == NYIR_RET ||
          (in->op == NYIR_INLINE_ASM && in->symbol &&
           !strcmp(in->symbol, "ud2 # noreturn")))
        falls = false;
    }
    int nyc_edge_compare(const void *a, const void *b);
    qsort(edges, edge_count, sizeof(*edges), nyc_edge_compare);
    current = -2;
    for (size_t i = 0; i < f->len; ++i) {
      nyr_inst_t *in = &f->data[i];
      if (in->op == NYIR_LABEL && in->imm >= 0) {
        current = in->imm;
        continue;
      }
      if (in->op != NYIR_PHI || current < 0 || !in->phi_incoming)
        continue;
      size_t kept = 0;
      for (size_t k = 0; k < in->phi_incoming_len; ++k) {
        int64_t pred = in->phi_incoming[k].predecessor_label;
        bool drop = false;
        if (pred >= 0 && (size_t)pred < labels && label_exists[pred]) {
          uint64_t key = nyc_edge_key(pred, current, labels);
          drop = !bsearch(&key, edges, edge_count, sizeof(*edges),
                          nyc_edge_compare);
        }
        if (!drop)
          in->phi_incoming[kept++] = in->phi_incoming[k];
      }
      in->phi_incoming_len = kept;
    }
    free(edges);
    free(label_exists);
  }
  free(label_reached);
  free(reachable);
}

/*
 * `((T *)&function)(args)` reaches NYIR as an indirect call whose target is the
 * address of a named function (this is how static_call() in Linux is
 * written). GCC folds it to a direct call; do the same, so the call keeps its
 * symbol for objtool and loses its retpoline thunk. Only the plain case is
 * handled: a register-argument call without aggregate or i386 metadata.
 */
static bool nyc_fold_indirect_calls(nyr_func_t *f) {
  bool folded = false;
  if (!f || !f->len || f->next_value <= 0)
    return false;
  const nyr_inst_t **defs = NULL;
  for (size_t i = 0; i < f->len; ++i) {
    nyr_inst_t *call = &f->data[i];
    if (call->op != NYIR_CALL || !(call->flags & NYIR_INST_F_INDIRECT) ||
        (call->flags & NYIR_INST_F_SRET) || call->imm < 1 || call->imm > 7 ||
        call->extra_args_len || call->arg_sizes || call->a < 0)
      continue;
    if (!defs) {
      defs = calloc((size_t)f->next_value, sizeof(*defs));
      if (!defs)
        return false;
      for (size_t d = 0; d < f->len; ++d)
        if (f->data[d].dst >= 0 && f->data[d].dst < f->next_value)
          defs[f->data[d].dst] = &f->data[d];
    }
    const nyr_inst_t *def = call->a < f->next_value ? defs[call->a] : NULL;
    while (def && def->op == NYIR_COPY && def->a >= 0 && def->a < f->next_value)
      def = defs[def->a];
    if (!def || def->op != NYIR_ADDR_SYMBOL || !def->symbol)
      continue;
    static const char extern_prefix[] = "__nyc_extern_";
    bool is_extern =
        !strncmp(def->symbol, extern_prefix, sizeof(extern_prefix) - 1);
    /*
     * A function defined in this unit is addressed as ny_fn_NAME.
     */
    bool is_unit_function = !strncmp(def->symbol, "ny_fn_", 6);
    if (!is_extern && !is_unit_function && !strncmp(def->symbol, "__nyc_", 6))
      continue; /* data, string or label address */
    nyr_inst_t direct = *call;
    int args[7] = {call->a, call->b, call->c, call->d, call->e, call->f, -1};
    size_t argc = (size_t)call->imm;
    direct.symbol = is_extern         ? def->symbol + sizeof(extern_prefix) - 1
                    : is_unit_function ? def->symbol + 6
                                       : def->symbol;
    /*
     * C calls name their target directly; the EXTERN flag keeps the symbol
     * from being rewritten to an ny_fn_ label.
     */
    direct.flags = (call->flags & ~NYIR_INST_F_INDIRECT) |
                   NYIR_INST_F_EXTERN;
    direct.imm = (int64_t)(argc - 1);
    direct.a = args[1];
    direct.b = args[2];
    direct.c = args[3];
    direct.d = args[4];
    direct.e = args[5];
    direct.f = args[6];
    memset(direct.arg_scalar_classes, 0, sizeof(direct.arg_scalar_classes));
    for (size_t k = 1; k < argc; ++k)
      nyr_call_arg_class_set(direct.arg_scalar_classes, k - 1,
                             nyr_call_arg_class_get(call, k));
    *call = direct;
    folded = true;
    /*
     * The inliner skips functions that report no symbol calls.
     */
    f->has_symbol_calls = true;
  }
  free(defs);
  return folded;
}

static bool write_c_unit_assembly(
    const nyc_unit_t *unit, const ny_native_target_info_t *target,
    const char *path, bool verbose, bool code16, bool code16_low_stack,
    bool position_independent, unsigned i386_stack_alignment,
    bool retpoline_indirect_calls, bool retpoline_inline_calls,
    bool function_return_thunk_extern, bool cf_protection_branch, char *err,
    size_t err_len) {
  static const char *const float_helpers[] = {"__floatundidf", "__floatundisf"};
  unsigned float_helper_refs = 0, float_helper_defs = 0;
  nyr_writer_t assembly = {0};
  bool ok = !code16 || nyr_put(&assembly, "\t.code16gcc\n");
  if (ok && unit->raw_file_scope_asm)
    ok = nyr_put(&assembly, unit->raw_file_scope_asm);
  for (size_t i = 0; ok && i < unit->data_count; ++i) {
    ok = write_assembly_data(&assembly, &unit->data[i], target, err, err_len);
  }
  /*
   * Functions in this unit that cannot return (every path ends in a noreturn
   * call or an endless loop). GCC infers this for callers it can see, and
   * emits nothing behind such a call.
   */
  const char **never_names = NULL;
  size_t never_count = 0;
  if (ok && !getenv("NYC_NO_NORETURN_INFERENCE") && unit->count) {
    never_names = calloc(unit->count, sizeof(*never_names));
    bool *never_marked = calloc(unit->count, sizeof(*never_marked));
    if (never_names && never_marked) {
      for (unsigned round = 0; round < 8; ++round) {
        bool changed = false;
        for (size_t i = 0; i < unit->count; ++i) {
          bool binds_locally =
              (unit->function_local && unit->function_local[i]) ||
              (!position_independent &&
               !(unit->function_weak && unit->function_weak[i]));
          if (never_marked[i] || !binds_locally ||
              !nyc_function_never_returns(&unit->funcs[i], never_names,
                                          never_count))
            continue;
          never_marked[i] = true;
          never_names[never_count++] = unit->names[i];
          changed = true;
        }
        if (!changed)
          break;
      }
    }
    free(never_marked);
  }
  /*
   * Drop out-of-line copies nothing references, as GCC does. A dropped
   * function's own calls stop counting, so a chain of unused static inline
   * helpers disappears together (iterate to a fixed point).
   */
  bool *dropped = calloc(unit->count ? unit->count : 1, sizeof(*dropped));
  if (!dropped) {
    snprintf(err, err_len, "out of memory pruning unreferenced static functions");
    ok = false;
  }
  for (bool pruning = ok; pruning;) {
    pruning = false;
    for (size_t i = 0; i < unit->count; ++i) {
      bool is_local = unit->function_local && unit->function_local[i];
      bool is_inline = unit->function_inline && unit->function_inline[i];
      if (dropped[i] || !is_local)
        continue;
      bool has_jump_label_asm = false;
      bool has_unspecialized_alt_wrmsr = false;
      for (size_t inst = 0; inst < unit->funcs[i].len; ++inst)
        if (unit->funcs[i].data[inst].op == NYIR_INLINE_ASM) {
          has_jump_label_asm |= unit->funcs[i].data[inst].imm == -14;
          has_unspecialized_alt_wrmsr |= unit->funcs[i].data[inst].imm == -100;
        }
      /*
       * A static always_inline function that nothing references after
       * inlining needs no out-of-line copy, as with GCC. Emitting one puts
       * references to __init data into ordinary text (modpost reports them).
       */
      bool always_inline_local =
          unit->function_always_inline && unit->function_always_inline[i];
      /*
       * A `static inline` function nothing references is not emitted either
       * (GCC), unless a section attribute places it for some other reader.
       */
      bool unreferenced_static_inline =
          is_inline && !(unit->function_sections &&
                         unit->function_sections[i]);
      if (!((is_inline && has_jump_label_asm) || has_unspecialized_alt_wrmsr ||
            always_inline_local || unreferenced_static_inline))
        continue;
      bool referenced = false;
      for (size_t caller = 0; caller < unit->count && !referenced; ++caller) {
        if (dropped[caller])
          continue;
        for (size_t inst = 0; inst < unit->funcs[caller].len; ++inst) {
          const nyr_inst_t *call = &unit->funcs[caller].data[inst];
          referenced |=
              (call->op == NYIR_CALL || call->op == NYIR_ADDR_SYMBOL) &&
              call->symbol && strcmp(call->symbol, unit->names[i]) == 0;
        }
      }
      /*
       * A data initializer (`static const struct pv_irq_ops ops = {
       * .halt = native_halt }`) requires the out-of-line copy exactly
       * like a call does; dropping it leaves the table with an
       * undefined reference.
       */
      for (size_t data = 0; data < unit->data_count && !referenced; ++data)
        for (size_t reloc = 0; reloc < unit->data[data].reloc_count; ++reloc) {
          const char *symbol = unit->data[data].relocs[reloc].symbol;
          referenced |= symbol && strcmp(symbol, unit->names[i]) == 0;
        }
      if (!referenced) {
        dropped[i] = true;
        pruning = true;
      }
    }
  }
  for (size_t i = 0; ok && i < unit->count; ++i) {
    if (dropped && dropped[i])
      continue;
    /*
     * Inlining and the optimizer can leave code behind a noreturn marker
     * (an inlined BUG() followed by its caller's continuation); remove what
     * no path reaches before the code is emitted.
     */
    if (getenv("NYC_DUMP_FINAL") &&
        strcmp(getenv("NYC_DUMP_FINAL"), unit->names[i]) == 0)
      nyr_dump(stderr, &unit->funcs[i], unit->names[i]);
    {
      /*
       * Work on a copy: the pruned function must still verify (a removed
       * fallthrough can change dominance), otherwise the original stays.
       */
      nyr_func_t pruned;
      char prune_error[256] = {0};
      nyr_func_init(&pruned);
      if (nyr_func_clone(&unit->funcs[i], &pruned, prune_error,
                         sizeof(prune_error))) {
        if (never_count)
          (void)nyc_mark_noreturn_calls(&pruned, never_names, never_count);
        nyc_drop_code_after_trap(&pruned);
        if (nyr_verify(&pruned, prune_error, sizeof(prune_error))) {
          nyr_func_t original = unit->funcs[i];
          unit->funcs[i] = pruned;
          nyr_func_destroy(&original);
        } else {
          if (getenv("NYC_DEBUG_PRUNE"))
            fprintf(stderr, "prune: kept %s unpruned: %s\n", unit->names[i],
                    prune_error);
          nyr_func_destroy(&pruned);
        }
      } else {
        nyr_func_destroy(&pruned);
      }
    }
    const char *section =
        unit->function_sections ? unit->function_sections[i] : NULL;
    if (section) {
      ok = nyr_put(&assembly, "\t.section ") &&
           write_assembly_quoted_string(&assembly, section) &&
           nyr_put(&assembly, ",\"ax\",@progbits\n");
    } else {
      ok = nyr_put(&assembly, "\t.text\n");
    }
    if (verbose)
      ok = ok && nyr_printf(&assembly, "# NYC verbose assembly: %s\n",
                            unit->names[i]);
    if (ok) {
      bool is_local = unit->function_local && unit->function_local[i];
      if (target->target == NY_NATIVE_TARGET_X86_64) {
        bool emitted_machine = false;
        bool has_memory_access = false;
        bool has_indirect_branch = false;
        for (size_t h = 0; h < sizeof(float_helpers) / sizeof(*float_helpers);
             ++h)
          if (strcmp(unit->names[i], float_helpers[h]) == 0)
            float_helper_defs |= 1u << h;
        for (size_t inst = 0; inst < unit->funcs[i].len; ++inst) {
          const nyr_inst_t *in = &unit->funcs[i].data[inst];
          has_memory_access |=
              in->op == NYIR_ADDR_LOCAL || in->op == NYIR_LOAD_I64 ||
              in->op == NYIR_STORE_I64 || in->op == NYIR_ALLOCA ||
              in->op == NYIR_COPY_STRUCT;
          has_indirect_branch |= in->op == NYIR_BR_INDIRECT;
          if (in->op == NYIR_CALL && in->symbol)
            for (size_t h = 0;
                 h < sizeof(float_helpers) / sizeof(*float_helpers); ++h)
              if (strcmp(in->symbol, float_helpers[h]) == 0)
                float_helper_refs |= 1u << h;
        }
        if (!has_indirect_branch && strcmp(target->object_format, "elf") == 0 &&
            target->abi == NY_NATIVE_ABI_SYSV &&
            (!has_memory_access || !getenv("NYC_DISABLE_MACH_MEM_ASM"))) {
          nyr_mach_func_t machine = {0};
          nyr_writer_t native = {0};
          char machine_err[256] = {0};
          bool lowered =
              nyr_mach_lower_nir(&unit->funcs[i], &machine, target->caps,
                                 machine_err, sizeof(machine_err));
          if (lowered && getenv("NY_DUMP_MACH")) {
            fprintf(stderr, "C assembly machine form for %s:\n",
                    unit->names[i]);
            nyr_mach_dump(&machine, stderr);
          }
          if (lowered) {
            /*
             * C ABI: plain entry, no language runtime startup.
             */
            machine.c_abi = true;
            machine.x64_indirect_thunk = retpoline_indirect_calls;
            machine.x64_inline_thunk = retpoline_inline_calls;
            for (size_t ii = 0; ii < machine.inst_len; ++ii)
              if (machine.insts[ii].opcode == NYR_MACH_CALL)
                machine.insts[ii].call_is_extern = true;
          }
          if (lowered && nyr_x86_64_emit_mach_scalar_with_options(
                             &native, target, &machine, unit->names[i], false,
                             function_return_thunk_extern, position_independent,
                             machine_err, sizeof(machine_err))) {
            if (is_local && native.data) {
              char *global = strstr(native.data, "\t.globl\t");
              if (global)
                memcpy(global + 1, ".local", sizeof(".local") - 1);
            }
            ok = write_c_function_assembly(
                &assembly, native.data ? native.data : "", unit->names[i],
                &unit->funcs[i], cf_protection_branch,
                target->target == NY_NATIVE_TARGET_X86_64);
            emitted_machine = ok;
          }
          if (!emitted_machine && getenv("NYC_TRACE_MACHINE_FALLBACK"))
            fprintf(stderr, "NYC machine fallback: %s: %s\n", unit->names[i],
                    machine_err[0] ? machine_err
                                   : "emitter rejected machine IR");
          free(native.data);
          nyr_mach_func_free(&machine);
        }
        if (ok && !emitted_machine) {
          nyr_writer_t function_assembly = {0};
          if (!getenv("NYC_NO_SLOT_COLOR"))
            nyc_compact_local_slots(&unit->funcs[i]);
          ok = nyr_x86_64_emit_ir_with_options(
              &function_assembly, target, &unit->funcs[i], unit->names[i],
              false, is_local, retpoline_indirect_calls, retpoline_inline_calls,
              function_return_thunk_extern, position_independent, err, err_len);
          if (ok)
            ok = write_c_function_assembly(
                &assembly, function_assembly.data ? function_assembly.data : "",
                unit->names[i], &unit->funcs[i], cf_protection_branch,
                target->target == NY_NATIVE_TARGET_X86_64);
          free(function_assembly.data);
        }
        if (!ok && err && err_len && !err[0])
          snprintf(err, err_len,
                   "x86-64 assembly emission failed for C function %s",
                   unit->names[i]);
      } else {
        nyr_writer_t function_assembly = {0};
        ok = nyr_i386_emit_ir_with_linkage(
            &function_assembly, target, &unit->funcs[i], unit->names[i], false,
            is_local, position_independent, i386_stack_alignment,
            code16_low_stack, err, err_len);
        if (ok && function_assembly.data)
          function_assembly.len = nyc_i386_text_peephole(function_assembly.data);
        if (ok)
          ok = write_c_function_assembly(
              &assembly, function_assembly.data ? function_assembly.data : "",
              unit->names[i], &unit->funcs[i], cf_protection_branch, false);
        free(function_assembly.data);
        if (!ok && err && err_len && !err[0])
          snprintf(err, err_len,
                   "i386 assembly emission failed for C function %s",
                   unit->names[i]);
      }
    }
    if (ok && unit->function_weak && unit->function_weak[i])
      ok = nyr_printf(&assembly, "\t.weak %s%s\n", target->symbol_prefix,
                      unit->names[i]);
  }
  free(dropped);
  /*
   * Do not inject SSE into integer-only translation units.
   */
  unsigned missing_float_helpers = float_helper_refs & ~float_helper_defs;
  for (size_t h = 0; ok && missing_float_helpers;
       ++h, missing_float_helpers >>= 1) {
    if (!(missing_float_helpers & 1u))
      continue;
    const char *name = float_helpers[h];
    const char *width = h == 0 ? "sd" : "ss";
    const char *ret = function_return_thunk_extern
                          ? "\tjmp\t__x86_return_thunk\n"
                          : "\tret\n";
    ok = nyr_printf(
        &assembly,
        "\t.text\n\t.weak %s\n\t.type %s,@function\n%s:\n%s"
        "\ttestq %%rdi, %%rdi\n\tjs 1f\n\tcvtsi2%sq %%rdi, %%xmm0\n%s"
        "1:\n\tmovq %%rdi, %%rax\n\tmovq %%rdi, %%rcx\n\tandq $1, %%rcx\n"
        "\tshrq $1, %%rax\n\torq %%rcx, %%rax\n\tcvtsi2%sq %%rax, %%xmm0\n"
        "\tadd%s %%xmm0, %%xmm0\n%s\t.size %s, .-%s\n",
        name, name, name, cf_protection_branch ? "\tendbr64\n" : "", width, ret,
        width, width, ret, name, name);
  }
  for (size_t i = 0; ok && i < unit->alias_count; ++i) {
    const nyc_function_alias_t *alias = &unit->aliases[i];
    const char *binding = alias->is_weak ? ".weak" : ".globl";
    if (alias->target_local) {
      ok = nyr_printf(&assembly,
                      "\t%s %s%s\n"
                      "\t.type %s%s,@function\n"
                      "\t.set %s%s,%s\n"
                      "\t.globl %s__nyc_extern_%s\n"
                      "\t.set %s__nyc_extern_%s,%s\n"
                      "\t.globl %sny_fn_%s\n"
                      "\t.set %sny_fn_%s,%s\n",
                      binding, target->symbol_prefix, alias->name,
                      target->symbol_prefix, alias->name, target->symbol_prefix,
                      alias->name, alias->target, target->symbol_prefix,
                      alias->name, target->symbol_prefix, alias->name,
                      alias->target, target->symbol_prefix, alias->name,
                      target->symbol_prefix, alias->name, alias->target);
      continue;
    }
    ok = nyr_printf(&assembly,
                    "\t%s %s%s\n"
                    "\t.type %s%s,@function\n"
                    "\t.set %s%s,%s%s\n"
                    "\t.globl %s__nyc_extern_%s\n"
                    "\t.set %s__nyc_extern_%s,%s%s\n"
                    "\t.globl %sny_fn_%s\n"
                    "\t.set %sny_fn_%s,%s%s\n",
                    binding, target->symbol_prefix, alias->name,
                    target->symbol_prefix, alias->name, target->symbol_prefix,
                    alias->name, target->symbol_prefix, alias->target,
                    target->symbol_prefix, alias->name, target->symbol_prefix,
                    alias->name, target->symbol_prefix, alias->target,
                    target->symbol_prefix, alias->name, target->symbol_prefix,
                    alias->name, target->symbol_prefix, alias->target);
  }
  for (size_t i = 0; ok && i < unit->variable_alias_count; ++i) {
    const nyc_variable_alias_t *alias = &unit->variable_aliases[i];
    ok = nyr_printf(&assembly,
                    "\t.%s %s%s\n"
                    "\t.type %s%s,@object\n"
                    "\t.set %s%s,%s%s\n",
                    alias->is_local ? "local" : "globl", target->symbol_prefix,
                    alias->name, target->symbol_prefix, alias->name,
                    target->symbol_prefix, alias->name, target->symbol_prefix,
                    alias->target);
  }
  /*
   * GNU as writes no .symtab for a unit without symbols, which objtool and
   * other ELF consumers reject; a FILE symbol keeps the object well-formed.
   */
  if (ok && !target->symbol_prefix[0])
    ok = nyr_put(&assembly, "\t.file ") &&
         write_assembly_quoted_string(&assembly, "nyc") &&
         nyr_put(&assembly, "\n");
  if (ok)
    ok = nyr_put(&assembly, "\t.section .note.GNU-stack,\"\",@progbits\n");
  if (ok) {
    FILE *output = strcmp(path, "-") == 0 ? stdout : fopen(path, "wb");
    if (!output) {
      snprintf(err, err_len, "cannot open assembly output '%s'", path);
      ok = false;
    } else {
      ok = !assembly.len ||
           fwrite(assembly.data, 1, assembly.len, output) == assembly.len;
      if (output == stdout) {
        if (fflush(output) != 0)
          ok = false;
      } else if (fclose(output) != 0) {
        ok = false;
      }
      if (!ok)
        snprintf(err, err_len, "cannot write assembly output '%s'", path);
    }
  }
  free(never_names);
  free(assembly.data);
  return ok;
}

static int compile_source(int argc, char **argv, int source_arg,
                          const nyc_driver_t *driver) {
  const char *target = driver->target;
  bool compile_unit = driver->compile_unit;
  int expected_args = driver->preprocess ? 1 : compile_unit ? 2 : 3;
  if (!driver->preprocess && driver->output)
    --expected_args;
  if (argc != source_arg + expected_args) {
    usage(stderr);
    return 2;
  }
  /*
   * Phase clocks are read only when NYC_TIME is set; the environment is
   * sampled once so the reported columns share one measurement policy.
   */
  const bool nyc_time = getenv("NYC_TIME") != NULL;
  nyc_pass_bucket_count = 0;
  unsigned long long nyc_total_mark = nyc_time ? nyc_phase_now_ns() : 0;
  unsigned long long nyc_mark = nyc_total_mark;
  unsigned long long nyc_read_ns = 0, nyc_pp_ns = 0, nyc_front_ns = 0,
                     nyc_opt_ns = 0, nyc_emit_ns = 0;
  size_t nyc_funcs = 0, nyc_ir_insts = 0;
  size_t source_len = 0;
  char *source = read_source(argv[source_arg], &source_len);
  if (nyc_time) {
    nyc_read_ns = nyc_phase_now_ns() - nyc_mark;
    nyc_mark = nyc_phase_now_ns();
  }
  if (!source) {
    fprintf(stderr, "%s: cannot read C source\n", argv[source_arg]);
    return 1;
  }
  char err[512] = {0};
  nyr_target_t host;
  const char *triple = target;
  if (!triple) {
    if (!nyr_host_target(&host, err, sizeof(err))) {
      fprintf(stderr, "%s\n", err[0] ? err : "cannot determine host target");
      free(source);
      return 1;
    }
    triple = host.target;
  }
  nyc_abi_t abi = nyc_abi_for_target(triple);
  bool entry_notes = nyc_patchable_total || nyc_record_mcount ||
                     nyc_min_function_alignment;
  if (entry_notes && !driver->preprocess &&
      (abi != NYC_ABI_SYSV_X86_64 || !compile_unit)) {
    fputs("nyc: entry notes require whole-unit SysV x86-64 output\n", stderr);
    free(source);
    return 2;
  }
  if (driver->stack_protector && !driver->preprocess &&
      abi != NYC_ABI_SYSV_X86_64) {
    fprintf(stderr, "nyc: stack protection requires SysV x86-64\n");
    free(source);
    return 2;
  }
  if (driver->i386_regparm && abi != NYC_ABI_I386) {
    fprintf(stderr, "nyc: -mregparm requires an i386 target\n");
    free(source);
    return 2;
  }
  if (driver->require_x86 && abi != NYC_ABI_I386 &&
      abi != NYC_ABI_SYSV_X86_64 && abi != NYC_ABI_WIN64) {
    fprintf(stderr,
            "nyc: x86 instruction options require an x86 target, got '%s'\n",
            triple);
    free(source);
    return 1;
  }
  if (driver->require_x86_64 && abi != NYC_ABI_SYSV_X86_64 &&
      abi != NYC_ABI_WIN64) {
    fprintf(stderr, "nyc: -m64 requires an x86-64 target, got '%s'\n", triple);
    free(source);
    return 1;
  }
  char *forced_source = NULL;
  size_t forced_source_len = 0;
  if (driver->forced_include_count) {
    size_t capacity = 1;
    size_t include_count =
        driver->forced_include_count + (strcmp(argv[source_arg], "-") != 0);
    for (size_t i = 0; i < include_count; ++i) {
      const char *include = i == driver->forced_include_count
                                ? argv[source_arg]
                                : driver->forced_includes[i];
      size_t length = strlen(include);
      if (length > (SIZE_MAX - capacity - 16) / 2) {
        fprintf(stderr, "nyc: forced include path is too long\n");
        free(source);
        return 2;
      }
      capacity += 12 + length * 2;
    }
    if (strcmp(argv[source_arg], "-") == 0) {
      if (source_len > SIZE_MAX - capacity - 1) {
        fputs("nyc: standard input is too large with forced includes\n",
              stderr);
        free(source);
        return 2;
      }
      capacity += source_len + 1;
    }
    forced_source = malloc(capacity);
    if (!forced_source) {
      fputs("nyc: out of memory preparing forced includes\n", stderr);
      free(source);
      return 1;
    }
    bool included = true;
    for (size_t i = 0; included && i < include_count; ++i) {
      const char *include = i == driver->forced_include_count
                                ? argv[source_arg]
                                : driver->forced_includes[i];
      included = append_quoted_include(forced_source, capacity,
                                       &forced_source_len, include);
    }
    if (included && strcmp(argv[source_arg], "-") == 0) {
      memcpy(forced_source + forced_source_len, source, source_len);
      forced_source_len += source_len;
    }
    if (!included) {
      fputs("nyc: cannot prepare forced include list\n", stderr);
      free(forced_source);
      free(source);
      return 2;
    }
    forced_source[forced_source_len] = '\0';
    free(source);
    source = forced_source;
    source_len = forced_source_len;
  }
  char *size_disabled_passes = NULL;
  nyc_source_t input = {
      .text = source,
      .length = source_len,
      .path = driver->forced_include_count         ? "<nyc-driver-input>"
              : strcmp(argv[source_arg], "-") == 0 ? "<stdin>"
                                                   : argv[source_arg],
      .base_path =
          strcmp(argv[source_arg], "-") == 0 ? "<stdin>" : argv[source_arg],
      .include_dirs = driver->include_dirs,
      .include_dir_count = driver->include_count,
      .macros = driver->macros,
      .macro_count = driver->macro_count,
      .path_maps = driver->path_maps,
      .path_map_count = driver->path_map_count,
      .short_wchar = driver->short_wchar,
      .unsigned_char = driver->unsigned_char,
      .no_builtin = driver->no_builtin,
      .disable_sse = driver->disable_sse,
      .i386_regparm = driver->i386_regparm,
      .ms_extensions = driver->ms_extensions,
      .plan9_extensions = driver->plan9_extensions,
      .allow_raw_file_assembly = driver->kernel_model,
      .system_includes = !driver->no_std_includes && !driver->target};
  input.optimization = (unsigned)driver->optimization;
  const char *output_path = driver->output       ? driver->output
                            : driver->preprocess ? NULL
                                                 : argv[source_arg + 1];
  bool ok = false;
  if (driver->preprocess) {
    FILE *output = output_path ? fopen(output_path, "wb") : stdout;
    if (output) {
      nyc_mark = nyc_time ? nyc_phase_now_ns() : 0;
      ok =
          driver->dump_macros
              ? nyc_frontend_dump_macros(&input, abi, output, err, sizeof(err))
              : nyc_frontend_preprocess(&input, abi, output,
                                        driver->line_markers, err, sizeof(err));
      if (nyc_time)
        nyc_pp_ns = nyc_phase_now_ns() - nyc_mark;
      if ((output_path ? fclose(output) : fflush(output)) != 0) {
        snprintf(err, sizeof(err), "cannot finish preprocessed C output");
        ok = false;
      }
    } else {
      snprintf(err, sizeof(err), "cannot open preprocessed C output '%s'",
               output_path);
    }
  } else if (compile_unit) {
    nyc_unit_t unit = {0};
    ny_native_target_info_t target_info = {0};
    nyc_mark = nyc_time ? nyc_phase_now_ns() : 0;
    ok = nyc_frontend_compile_unit(&input, abi, &unit, err, sizeof(err));
    if (nyc_time) {
      nyc_front_ns = nyc_phase_now_ns() - nyc_mark;
      nyc_funcs = unit.count;
      for (size_t nyc_f = 0; nyc_f < unit.count; ++nyc_f)
        nyc_ir_insts += unit.funcs[nyc_f].len;
    }
    if (ok) {
      /*
       * The frontend has already removed data owned by unreferenced static
       * functions. Keep addressability anchors owned by surviving functions:
       * later optimization/inlining can erase their otherwise-unused IR
       * address, but objtool still requires the section relocation.
       */
      for (size_t data = 0; data < unit.data_count; ++data) {
        nyc_data_t *anchor = &unit.data[data];
        if (!anchor->owner_function || !anchor->section ||
            strcmp(anchor->section, ".discard.addressable") != 0)
          continue;
        free(anchor->owner_function);
        anchor->owner_function = NULL;
      }
    }
    /*
     * Both x86 ABIs have a complete assembly emitter. i386 reaches the object
     * through GNU as (see the object-mode branch below), so it is a valid
     * whole-unit target whether the user asked for -S or -c.
     */
    bool assembly_target = abi == NYC_ABI_SYSV_X86_64 || abi == NYC_ABI_I386;
    if (ok &&
        (!assembly_target ||
         !nyr_target_info_for_triple(triple, &target_info, err, sizeof(err)))) {
      if (!err[0])
        snprintf(err, sizeof(err),
                 "whole-unit output currently requires x86-64 ELF, or i386 "
                 "GNU assembly output");
      ok = false;
    }
    nyr_inline_callee_t *inline_callees = NULL;
    size_t inline_callee_count = 0;
    if (ok && unit.count) {
      inline_callees = calloc(unit.count, sizeof(*inline_callees));
      if (!inline_callees) {
        snprintf(err, sizeof(err), "out of memory preparing C inline callees");
        ok = false;
      } else {
        for (size_t i = 0; i < unit.count; ++i) {
          bool has_static_feature_asm = false;
          for (size_t inst = 0; inst < unit.funcs[i].len; ++inst)
            has_static_feature_asm |=
                unit.funcs[i].data[inst].op == NYIR_INLINE_ASM &&
                unit.funcs[i].data[inst].imm == -100;
          /*
           * Retention and inlining are independent. The selected optimizer
           * applies its own size limits to the optimized body, not the
           * unoptimized declaration. PIC global definitions can be interposed;
           * local definitions and non-weak non-PIC definitions bind here.
           */
          bool binds_locally =
              unit.function_local[i] ||
              (!driver->position_independent && !unit.function_weak[i]);
          bool auto_inline = driver->optimization >= 1 && binds_locally;
          if (unit.function_noinline[i] ||
              nyc_func_uses_va_list(&unit.funcs[i]) ||
              (driver->optimize_size && !has_static_feature_asm &&
               !(unit.function_always_inline &&
                 unit.function_always_inline[i])) ||
              (!unit.function_inline[i] && !has_static_feature_asm &&
               !auto_inline))
            continue;
          inline_callees[inline_callee_count++] = (nyr_inline_callee_t){
              .name = unit.names[i],
              .func = &unit.funcs[i],
              .force = unit.function_always_inline &&
                       unit.function_always_inline[i]};
        }
      }
    }
    if (ok && inline_callee_count) {
      nyr_inline_set_c_unit_abi(true);
      nyr_set_inline_callees(inline_callees, inline_callee_count);
    }
    if (ok && getenv("NYC_DISABLE_PASS"))
      nyr_set_pass_controls(getenv("NYC_DISABLE_PASS"), getenv("NYC_STOP_AFTER"));
    if (ok && driver->optimize_size) {
      static const char disabled[] =
          "loop_unroll,unroll_jam,loop_peel,loop_unswitch,loop_versioning,"
          "loop_predication,softpipe_rewrite,loop_vectorize,slp_vectorize,"
          /*
           * Unrolling is a size pessimization even when the loop body is
           * small: the SSA unroller replays the body once per trip and the
           * periodic unroller doubles it, so a size build must keep both out
           * of the schedule exactly like loop_unroll and unroll_jam above.
           */
          "loop_unroll_ssa,loop_periodic_unroll";
      /*
       * The i386 encoder keeps frame homes across branches. Setup can
       * promote locals that need no PHI copies, even within branching code.
       */
      bool setup = abi == NYC_ABI_I386 && driver->code16 &&
                   nyc_setup_macro_enabled(driver);
      if (setup)
        nyr_set_mem2reg_phi_enabled(false);
      const char *target_disabled = abi == NYC_ABI_I386 && !setup
                                        ? ",mem2reg"
                                        : "";
      const char *user = getenv("NYC_DISABLE_PASS");
      size_t bytes = sizeof(disabled) + strlen(target_disabled) +
                     (user ? strlen(user) : 0) + 1;
      size_disabled_passes = malloc(bytes);
      if (!size_disabled_passes) {
        snprintf(err, sizeof(err), "cannot prepare size optimization controls");
        ok = false;
      } else {
        snprintf(size_disabled_passes, bytes, "%s%s,%s", disabled,
                 target_disabled, user ? user : "");
        nyr_set_pass_controls(size_disabled_passes, NULL);
      }
    }
    /*
     * The object writer's register-allocating path resolves PHIs into edge
     * copies. Destroying them in the optimizer sends every merged value
     * through memory. Text assembly and fallback encoders still get them
     * destroyed further down.
     */
    if (nyc_time)
      nyc_mark = nyc_phase_now_ns();
    nyr_set_preserve_phis(true);
    unsigned opt_options =
        driver->disable_vectorization
            ? NYR_OPT_DISABLE_VECTORIZATION
            : ((!driver->disable_sse && abi == NYC_ABI_SYSV_X86_64 &&
                (target_info.caps & NY_NATIVE_CAP_MACH_AVX2))
                   ? NYR_OPT_AVX2_VECTORIZE
                   : 0u);
    bool unit_defines_alloc_builtin = false;
    for (size_t i = 0; i < unit.count && !unit_defines_alloc_builtin; ++i) {
      const char *fn = unit.names[i];
      if (!fn)
        continue;
      if (strcmp(fn, "malloc") == 0 || strcmp(fn, "calloc") == 0 ||
          strcmp(fn, "aligned_alloc") == 0 || strcmp(fn, "memset") == 0 ||
          strcmp(fn, "free") == 0)
        unit_defines_alloc_builtin = true;
    }
    for (size_t i = 0; ok && i < unit.count; i++) {
      const char *stage = "before optimization";
      if (abi != NYC_ABI_I386 && driver->disable_sse)
        nyc_use_integer_varargs(&unit.funcs[i]);
      /*
       * Before SSA construction: code behind a noreturn call has no edges
       * yet, so dropping it cannot leave a PHI naming a vanished predecessor.
       */
      nyc_drop_code_after_trap(&unit.funcs[i]);
      ok = nyr_verify(&unit.funcs[i], err, sizeof(err));
      if (ok && driver->disable_vectorization &&
          nyc_func_uses_fp_or_simd(&unit.funcs[i])) {
        snprintf(err, sizeof(err),
                 "floating-point or SIMD code is incompatible with "
                 "the selected no-SSE target");
        ok = false;
      }
      /*
       * C values are never tagged, so raw-class copies are plain aliases.
       */
      unit.funcs[i].untagged_values = true;
      unit.funcs[i].no_builtin = driver->no_builtin || unit_defines_alloc_builtin;
      if (ok && driver->optimization >= 2 &&
          nyc_func_can_rebind_tail_args(&unit.funcs[i])) {
        stage = "during tail-call optimization";
        ok = nyr_tail_call(&unit.funcs[i], unit.names[i]);
      }
      if (ok && nyc_func_initializes_va_list(&unit.funcs[i])) {
        /*
         * Fold constant dispatch before it can leave unreachable references
         * in ELF, without running passes that model va_list storage.
         */
        stage = "during variadic control-flow cleanup";
        ok = nyr_const_fold(&unit.funcs[i]) &&
             nyr_cfg_simplify(&unit.funcs[i]) && nyr_dce(&unit.funcs[i]) &&
             nyr_compact(&unit.funcs[i]);
        if (ok)
          nyr_refresh_metadata(&unit.funcs[i]);
      } else if (ok) {
        stage = "during optimization";
        if (getenv("NYC_DUMP_FUNC") &&
            strcmp(getenv("NYC_DUMP_FUNC"), unit.names[i]) == 0)
          nyr_dump(stderr, &unit.funcs[i], "pre-opt");
        if (getenv("NYC_DUMP_PASSES") &&
            strcmp(getenv("NYC_DUMP_PASSES"), unit.names[i]) == 0)
          ok = nyr_optimize_debug_with_options(&unit.funcs[i], stderr, NULL,
                                               driver->optimization,
                                               opt_options);
        else if (nyc_time) {
          nyr_opt_stats_t stats;
          ok = nyr_optimize_with_stats_options(&unit.funcs[i], &stats,
                                               driver->optimization,
                                               opt_options);
          nyc_pass_accumulate(&stats);
          if (!ok && !err[0])
            snprintf(err, sizeof(err),
                     "optimization failed for function %s", unit.names[i]);
        } else
          ok = nyr_optimize_with_options(&unit.funcs[i], driver->optimization,
                                         opt_options, err, sizeof(err));
        if (getenv("NYC_DUMP_FUNC") &&
            strcmp(getenv("NYC_DUMP_FUNC"), unit.names[i]) == 0)
          nyr_dump(stderr, &unit.funcs[i], "post-opt");
      }
      for (unsigned peel_round = 0;
           ok && peel_round < 4 && driver->optimization >= 2 &&
           !driver->optimize_size && !driver->conserve_stack &&
           !nyc_func_initializes_va_list(&unit.funcs[i]) &&
           unit.function_local[i] && unit.names[i] && unit.names[i][0];
           ++peel_round) {
        stage = "during self-recursive call peeling";
        size_t before_peel_len = unit.funcs[i].len;
        int before_peel_values = unit.funcs[i].next_value;
        ok = nyr_inline_self_recursive(&unit.funcs[i], unit.names[i]);
        if (!ok || (unit.funcs[i].len == before_peel_len &&
                    unit.funcs[i].next_value == before_peel_values))
          break;
        stage = "during self-recursive peel cleanup";
        unit.funcs[i].untagged_values = true;
        ok = nyr_optimize_with_options(&unit.funcs[i], driver->optimization,
                                       opt_options, err, sizeof(err));
      }
      /*
       * Keep NYC's whole-unit pipeline aligned with the native language
       * compiler for the verified integer-add recursion pattern. The general
       * tail-call rebinding runs above, before SSA replaces parameter slots.
       */
      if (ok && driver->optimization >= 2) {
        stage = "during recursive-add optimization";
        size_t before_tail_call = unit.funcs[i].len;
        ok = nyr_recursive_add_to_loop(&unit.funcs[i], unit.names[i]);
        if (ok && unit.funcs[i].len != before_tail_call) {
          stage = "during recursive-add cleanup";
          unit.funcs[i].untagged_values = true;
          ok = nyr_optimize_with_options(&unit.funcs[i], driver->optimization,
                                         opt_options, err, sizeof(err));
        }
      }
      if (ok && driver->disable_vectorization &&
          nyc_func_uses_fp_or_simd(&unit.funcs[i])) {
        snprintf(err, sizeof(err),
                 "optimizer introduced floating-point or SIMD code under "
                 "the selected no-SSE target");
        ok = false;
      }
      if (ok) {
        stage = "after optimization";
        ok = nyr_verify(&unit.funcs[i], err, sizeof(err));
      }
      if (ok && abi == NYC_ABI_SYSV_X86_64 && driver->optimization >= 1 &&
          !getenv("NYC_NO_FOLD_INDIRECT_CALLS"))
        nyc_fold_indirect_calls(&unit.funcs[i]);
      if (ok) {
        /*
         * A noreturn call produces no result; do not store the register
         * after it.
         */
        nyr_func_t *f = &unit.funcs[i];
        for (size_t at = 1; at < f->len; ++at)
          if (f->data[at].op == NYIR_INLINE_ASM && f->data[at].symbol &&
              !strcmp(f->data[at].symbol, "ud2 # noreturn") &&
              f->data[at - 1].op == NYIR_CALL)
            f->data[at - 1].dst = -1;
      }
      if (!ok) {
        char detail[sizeof(err)];
        memcpy(detail, err, sizeof(detail));
        detail[sizeof(detail) - 1] = '\0';
        snprintf(err, sizeof(err), "%s for function %s: %.360s", stage,
                 unit.names[i],
                 detail[0] ? detail : "NYIR verification failed");
      }
    }
    /*
     * Resolve always_inline and constant-dependent assembly before optional
     * stackless inlining can spend the per-function splice budget.
     */
    nyr_inline_callee_t *targeted_callees =
        ok && inline_callee_count
            ? ny_malloc_array(inline_callee_count, sizeof(*targeted_callees))
            : NULL;
    if (ok && inline_callee_count && !targeted_callees) {
      snprintf(err, sizeof(err),
               "out of memory preparing targeted C inline helpers");
      ok = false;
    }
    if (targeted_callees) {
      unsigned passes =
          driver->conserve_stack && driver->optimization >= 1 ? 2u : 1u;
      for (unsigned pass = 0; ok && pass < passes; ++pass) {
        size_t targeted_callee_count = 0;
        for (size_t c = 0; c < inline_callee_count; ++c) {
          const nyr_func_t *callee = inline_callees[c].func;
          size_t fn = (size_t)(callee - unit.funcs);
          bool required = unit.function_always_inline[fn];
          for (size_t inst = 0; !required && inst < callee->len; ++inst)
            required = callee->data[inst].op == NYIR_INLINE_ASM &&
                       callee->data[inst].imm == -100;
          bool tiny_forwarder =
              unit.function_local[fn] && unit.function_inline[fn] &&
              nyc_tiny_call_forwarder_candidate(callee);
          if (tiny_forwarder) {
            /*
             * Only force a tiny forwarding shim when ALL its call sites
             * live in init-only code.  The shim's ordinary .text section
             * would otherwise reference an __init callee after that memory
             * is released.  Forcing every ordinary wrapper inline instead
             * perturbs unrelated kernel noreturn/exception CFGs and creates
             * objtool false reachability and missing-noreturn diagnostics.
             */
            bool has_init_caller = false;
            for (size_t caller = 0; tiny_forwarder && caller < unit.count;
                 ++caller) {
              const nyr_func_t *body = &unit.funcs[caller];
              for (size_t pc = 0; pc < body->len; ++pc) {
                const nyr_inst_t *call = &body->data[pc];
                if (call->op != NYIR_CALL || !call->symbol ||
                    strcmp(call->symbol, unit.names[fn]) != 0)
                  continue;
                const char *section = unit.function_sections
                                          ? unit.function_sections[caller]
                                          : NULL;
                bool is_init = section &&
                               (strstr(section, ".init.text") != NULL ||
                                strstr(section, ".meminit.text") != NULL ||
                                strstr(section, ".ref.text") != NULL);
                has_init_caller |= is_init;
                if (!is_init) {
                  tiny_forwarder = false;
                  break;
                }
              }
            }
            tiny_forwarder &= has_init_caller;
            if (tiny_forwarder && getenv("NYC_TRACE_INIT_FORWARDER"))
              fprintf(stderr, "NYC inlined init-only forwarding shim: %s\n",
                      unit.names[fn]);
          }
          if (pass == 0 ? required
                        : !required && unit.function_local[fn] &&
                              unit.function_inline[fn] &&
                              (nyc_stackless_inline_candidate(callee) ||
                               tiny_forwarder))
          {
            targeted_callees[targeted_callee_count] = inline_callees[c];
            targeted_callees[targeted_callee_count++].force =
                unit.function_always_inline[fn] || tiny_forwarder;
          }
        }
        if (!targeted_callee_count)
          continue;
        nyr_set_inline_callees(targeted_callees, targeted_callee_count);
        for (size_t i = 0; ok && i < unit.count; ++i) {
          bool targeted = false;
          for (size_t inst = 0; inst < unit.funcs[i].len; ++inst) {
            const nyr_inst_t *call = &unit.funcs[i].data[inst];
            if (call->op != NYIR_CALL || !call->symbol)
              continue;
            for (size_t c = 0; c < targeted_callee_count; ++c)
              targeted |= strcmp(call->symbol, targeted_callees[c].name) == 0;
          }
          if (!targeted)
            continue;
          if (!nyr_inline_general(&unit.funcs[i])) {
            snprintf(err, sizeof(err), "failed targeted C inlining in %s",
                     unit.names[i]);
            ok = false;
            break;
          }
          unit.funcs[i].untagged_values = true;
          if (!nyr_optimize_with_options(&unit.funcs[i], driver->optimization,
                                         opt_options, err, sizeof(err)) ||
              !nyr_verify(&unit.funcs[i], err, sizeof(err))) {
            char detail[sizeof(err)];
            memcpy(detail, err, sizeof(detail));
            detail[sizeof(detail) - 1] = '\0';
            snprintf(err, sizeof(err),
                     "NYIR cleanup after targeted C inlining for %s: "
                     "%.360s",
                     unit.names[i], detail[0] ? detail : "optimization failed");
            ok = false;
          }
          /*
           * Inlining an always_inline caller such as bsearch() turns its
           * comparison callback into a call through a known function; make
           * it direct and give the targeted inliner a second look.
           */
          if (ok && abi == NYC_ABI_SYSV_X86_64 && driver->optimization >= 1 &&
              !getenv("NYC_NO_FOLD_INDIRECT_CALLS") &&
              nyc_fold_indirect_calls(&unit.funcs[i])) {
            if (!nyr_inline_general(&unit.funcs[i]) ||
                !nyr_optimize_with_options(&unit.funcs[i], driver->optimization,
                                           opt_options, err, sizeof(err)) ||
                !nyr_verify(&unit.funcs[i], err, sizeof(err))) {
              snprintf(err, sizeof(err),
                       "NYIR cleanup after folding indirect calls in %s",
                       unit.names[i]);
              ok = false;
            }
          }
        }
      }
      nyr_set_inline_callees(inline_callees, inline_callee_count);
    }
    free(targeted_callees);
    /*
     * Size builds can shrink a one-use helper by removing its call boundary,
     * including helpers with bounded control flow and fixed-size stack
     * objects. Tiny bodies also pay back their call boundary when used more
     * than once. Decide after optimization, so disabled-feature stubs that
     * return a single constant can eliminate their callers' dead paths.
     * A nontrivial externally visible body survives inlining, so only
     * local helpers qualify for the one-use size allowance.
     */
    if (ok && driver->optimize_size && !getenv("NYC_DISABLE_SIZE_INLINE")) {
      size_t original_count = inline_callee_count;
      /*
       * Real-mode calls favor smaller helpers because stack traffic and
       * wider instruction prefixes make larger clones more expensive.
       */
      bool code16 = abi == NYC_ABI_I386 && driver->code16;
      size_t work_limit = code16 ? 96 : 112;
      for (size_t i = 0; i < unit.count; ++i) {
        const nyr_func_t *callee = &unit.funcs[i];
        bool eligible =
            !unit.function_noinline[i] && !nyc_func_uses_va_list(callee) &&
            (unit.function_local[i] ||
             (!driver->position_independent && !unit.function_weak[i]));
        size_t work = 0;
        bool has_asm = false, has_call = false;
        for (size_t k = 0; eligible && k < callee->len; ++k) {
          const nyr_inst_t *in = &callee->data[k];
          has_asm |= in->op == NYIR_INLINE_ASM;
          has_call |= in->op == NYIR_CALL;
          switch (in->op) {
          case NYIR_ALLOCA:
            eligible &= in->imm > 0;
            work += 2;
            break;
          case NYIR_BR:
          case NYIR_BR_IF: {
            bool internal = false;
            for (size_t target = 0; target < callee->len; ++target)
              internal |= callee->data[target].op == NYIR_LABEL &&
                          callee->data[target].imm == in->imm;
            eligible &= internal;
            work += in->op == NYIR_BR_IF;
            break;
          }
          case NYIR_LABEL:
          case NYIR_NOP:
          case NYIR_RET:
          case NYIR_LOAD_LOCAL:
            break;
          default:
            ++work;
            break;
          }
        }
        /*
         * The isolated body contains the register constraints of inline
         * assembly and ordinary call boundaries in its own frame.
         */
        if (code16 && has_asm && has_call)
          continue;
        size_t call_sites = 0;
        for (size_t caller = 0; caller < unit.count; ++caller)
          for (size_t inst = 0; inst < unit.funcs[caller].len; ++inst) {
            const nyr_inst_t *call = &unit.funcs[caller].data[inst];
            if (call->op == NYIR_CALL && call->symbol &&
                strcmp(call->symbol, unit.names[i]) == 0)
              ++call_sites;
          }
        eligible &= (call_sites == 1 && unit.function_local[i]) ||
                    (call_sites > 0 && work <= 1 && callee->len <= 8);
        for (size_t c = 0; c < inline_callee_count; ++c)
          if (inline_callees[c].func == callee)
            eligible = false;
        if (eligible && work <= work_limit && callee->len <= 224)
          inline_callees[inline_callee_count++] =
              (nyr_inline_callee_t){.name = unit.names[i], .func = callee};
      }
      if (inline_callee_count > original_count) {
        nyr_inline_set_c_unit_abi(true);
        nyr_set_inline_callees(inline_callees, inline_callee_count);
        for (size_t i = 0; ok && i < unit.count; ++i) {
          nyr_func_t *func = &unit.funcs[i];
          if (!func->has_symbol_calls || nyc_func_initializes_va_list(func))
            continue;
          ok = nyr_inline_general(func) &&
               nyr_optimize_with_options(func, driver->optimization,
                                         opt_options, err, sizeof(err));
        }
        if (!ok && !err[0])
          snprintf(err, sizeof(err), "size-oriented C helper inlining failed");
      }
    }
    /*
     * A prototype can place a caller before its callee in the unit table.
     * Revisit small calls after every body has been optimized, so disabled
     * feature stubs do not depend on declaration order. Keep this bounded:
     * the small inliner does not introduce calls or clone arbitrary CFGs.
     */
    if (ok && driver->optimization >= 1 && inline_callee_count) {
      nyr_set_inline_callees(inline_callees, inline_callee_count);
      for (size_t i = 0; ok && i < unit.count; ++i) {
        nyr_func_t *func = &unit.funcs[i];
        if (!func->has_symbol_calls)
          continue;
        size_t length_before = func->len;
        size_t before = 0, after = 0;
        for (size_t k = 0; k < func->len; ++k)
          before += func->data[k].op == NYIR_CALL;
        ok = nyr_inline_small(func);
        if (!ok)
          break;
        for (size_t k = 0; k < func->len; ++k)
          after += func->data[k].op == NYIR_CALL;
        if (after == before && func->len == length_before)
          continue;
        ok = nyr_const_fold(func) && nyr_copy_prop(func) && nyr_dce(func) &&
             nyr_cfg_simplify(func) && nyr_dce(func) && nyr_compact(func);
        if (ok) {
          nyr_refresh_metadata(func);
          ok = nyr_verify(func, err, sizeof(err));
        }
      }
      if (!ok && !err[0])
        snprintf(err, sizeof(err), "late C small-call cleanup failed");
    }
    if (ok && driver->optimization >= 1)
      ok = nyc_specialize_private_parameters(&unit, driver, opt_options, err,
                                             sizeof(err));
    if (inline_callee_count) {
      nyr_set_inline_callees(NULL, 0);
      nyr_inline_set_c_unit_abi(false);
    }
    free(inline_callees);
    if (ok && driver->optimization >= 2 &&
        !nyc_ipa_finite_specialize_unit(&unit, driver->position_independent,
                                        err, sizeof(err))) {
      if (!err[0])
        snprintf(err, sizeof(err), "finite-domain IPA specialization failed");
      ok = false;
    }
    if (ok && driver->optimization >= 2 &&
        !nyc_eliminate_pure_self_calls(&unit)) {
      snprintf(err, sizeof(err), "pure recursive call CSE failed");
      ok = false;
    }
    if (ok)
      ok = nyc_unit_prune_static(&unit, err, sizeof(err));
    /*
     * Late inlining and C-unit specialization can introduce literal
     * predicates after the main optimization pipeline has finished.  A
     * branch known not to execute can then appear to escape a kernel SMAP
     * user-access region before its mandatory CLAC.  Clean up those regions
     * here, but NOT unrelated functions: re-running SCCP over arbitrary
     * late-stage noreturn/exception CFGs changes their objtool reachability
     * contracts, which the ordinary optimizer has already established.
     */
    for (size_t f = 0; ok && driver->optimization >= 1 && f < unit.count;
         ++f) {
      nyr_func_t *func = &unit.funcs[f];
      bool has_smap_asm = false;
      for (size_t ii = 0; ii < func->len && !has_smap_asm; ++ii) {
        const nyr_inst_t *in = &func->data[ii];
        has_smap_asm = in->op == NYIR_INLINE_ASM && in->symbol &&
                       (strstr(in->symbol, "stac") ||
                        strstr(in->symbol, "clac"));
      }
      if (!has_smap_asm)
        continue;
      if (getenv("NYC_TRACE_UACCESS_CLEANUP"))
        fprintf(stderr, "NYC SMAP CFG cleanup: %s\n", unit.names[f]);
      ok = nyr_sccp(func) && nyr_const_fold(func) &&
           nyr_cfg_simplify(func) &&
           nyr_dce(func) && nyr_compact(func);
      if (ok) {
        nyr_refresh_metadata(func);
        ok = nyr_verify(func, err, sizeof(err));
      }
      if (!ok && !err[0])
        snprintf(err, sizeof(err), "late C-unit CFG cleanup failed in %s",
                 unit.names[f]);
    }
    for (size_t f = 0; ok && f < unit.count; ++f) {
      nyr_func_t *func = &unit.funcs[f];
      const nyr_inst_t **defs = NULL;
      for (size_t i = 0; ok && i < func->len; ++i) {
        nyr_inst_t *in = &func->data[i];
        if (in->op != NYIR_INLINE_ASM || in->imm != -196)
          continue;
        if (!defs) {
          defs = calloc((size_t)func->next_value, sizeof(*defs));
          if (!defs) {
            snprintf(err, sizeof(err),
                     "cannot resolve RIP-relative operands in %s",
                     unit.names[f]);
            ok = false;
            break;
          }
          for (size_t d = 0; d < func->len; ++d)
            if (func->data[d].dst >= 0)
              defs[func->data[d].dst] = &func->data[d];
        }
        const nyr_inst_t *def = in->a < 0 ? NULL : defs[in->a];
        while (def && def->op == NYIR_COPY)
          def = def->a < 0 ? NULL : defs[def->a];
        if (!def || def->op != NYIR_ADDR_SYMBOL || !def->symbol) {
          snprintf(err, sizeof(err),
                   "RIP-relative inline assembly in %s requires a link-time "
                   "symbol address after inlining",
                   unit.names[f]);
          ok = false;
          break;
        }
        in->a = -1;
        in->symbol = def->symbol;
      }
      if (defs && ok)
        ok = nyr_dce(func) && nyr_compact(func) &&
             nyr_verify(func, err, sizeof(err));
      free(defs);
    }
    if (ok && strcmp(target_info.object_format, "elf") == 0) {
      for (size_t i = 0; ok && i < unit.data_count; ++i) {
        nyc_data_t *data = &unit.data[i];
        if (data->section || data->function_symbol || !data->len)
          continue;
        const char *section = NULL;
        if (data->section_flags == 2) {
          /*
           * The default link driver may produce PIE even without -fPIC.
           * Leave relocated const data writable until the loader applies its
           * relocations, unless the user explicitly disabled PIC and PIE.
           */
          if (data->reloc_count && !driver->position_independent_disabled) {
            section = ".data.rel.ro";
            data->section_flags = 3;
          } else {
            section = ".rodata";
          }
        } else if (!driver->no_zero_initialized_in_bss && !data->reloc_count &&
                   (!data->section_flags || (data->section_flags & 1))) {
          bool zero = true;
          for (size_t b = 0; zero && b < data->len; ++b)
            zero = data->bytes[b] == 0;
          if (zero)
            section = ".bss";
        }
        if (section) {
          data->section = strdup(section);
          if (!data->section) {
            snprintf(err, sizeof(err),
                     "out of memory selecting C data section");
            ok = false;
          }
        }
      }
    }
    if (ok && (driver->assembly_output || abi == NYC_ABI_I386)) {
      for (size_t i = 0; ok && i < unit.count; ++i) {
        if (!nyr_phi_elim(&unit.funcs[i])) {
          snprintf(err, sizeof(err), "phi elimination failed for %s",
                   unit.names[i]);
          ok = false;
        }
      }
    }
    for (size_t i = 0; ok && driver->profile_functions && i < unit.count; ++i)
      if (!unit.function_no_instrument_function[i])
        ok = nyc_instrument_entry(
            &unit.funcs[i], driver->fentry_calls ? "__fentry__" : "mcount", err,
            sizeof(err));
    for (size_t i = 0; ok && driver->stack_protector && i < unit.count; ++i)
      if (!unit.function_no_stack_protector[i])
        ok = nyc_protect_stack(&unit.funcs[i], driver, err, sizeof(err));
    /*
     * The kernel code model guarantees a signed 32-bit address range at
     * link time. Use absolute sign-extended symbol materialization for
     * objects in that model, as GCC does. With RIP-relative references,
     * Linux objtool treats computed-goto tables as suspect switch tables
     * and masks unreachable-instruction diagnostics for the entire object.
     */
    if (ok && driver->kernel_model && !driver->position_independent &&
        abi == NYC_ABI_SYSV_X86_64) {
      for (size_t f = 0; f < unit.count; ++f)
        for (size_t i = 0; i < unit.funcs[f].len; ++i)
          if (unit.funcs[f].data[i].op == NYIR_ADDR_SYMBOL)
            unit.funcs[f].data[i].flags |= NYIR_INST_F_KERNEL_ABS32S;
    }
    if (nyc_time) {
      nyc_opt_ns = nyc_phase_now_ns() - nyc_mark;
      nyc_mark = nyc_phase_now_ns();
    }
    if (ok && driver->assembly_output)
      ok = write_c_unit_assembly(
          &unit, &target_info, output_path, driver->verbose_assembly,
          driver->code16, driver->code16 && nyc_setup_macro_enabled(driver),
          driver->position_independent, driver->i386_stack_alignment,
          driver->retpoline_indirect_calls, driver->retpoline_inline_calls,
          driver->function_return_thunk_extern, driver->cf_protection_branch,
          err, sizeof(err));
    if (ok && !driver->assembly_output && abi == NYC_ABI_I386) {
      /*
       * i386 has a complete GNU assembly emitter but no direct i386 ELF
       * object encoder, so assemble the emitted text. vdso32 and other
       * -m32/-m16 C callers need real objects, not that limitation.
       */
      char i386_path[] = "/tmp/nyc-i386-XXXXXX";
      int fd = mkstemp(i386_path);
      if (fd < 0) {
        snprintf(err, sizeof(err), "cannot create temporary assembly file");
        ok = false;
      } else {
        close(fd);
        ok = write_c_unit_assembly(
            &unit, &target_info, i386_path, driver->verbose_assembly,
            driver->code16, driver->code16 && nyc_setup_macro_enabled(driver),
            driver->position_independent, driver->i386_stack_alignment,
            driver->retpoline_indirect_calls, driver->retpoline_inline_calls,
            driver->function_return_thunk_extern, driver->cf_protection_branch,
            err, sizeof(err));
        if (ok)
          ok = nyc_assemble_source(i386_path, output_path, target,
                                   driver->include_dirs, driver->include_count,
                                   driver->assembler_fatal_warnings);
        if (!ok && !err[0])
          snprintf(err, sizeof(err), "i386 assembly emission failed");
        unlink(i386_path);
      }
    } else if (ok && !driver->assembly_output) {
      bool raw_file_asm =
          unit.raw_file_scope_asm != NULL || unit.has_hidden_references;
      bool use_text_object = raw_file_asm || entry_notes;
      size_t function_alias_base = unit.data_count + unit.variable_alias_count;
      size_t data_count = function_alias_base + unit.alias_count;
      nyr_c_object_data_t *data = !use_text_object && data_count
                                      ? calloc(data_count, sizeof(*data))
                                      : NULL;
      nyr_c_object_data_reloc_t **data_relocs =
          !use_text_object && unit.data_count
              ? calloc(unit.data_count, sizeof(*data_relocs))
              : NULL;
      if (!use_text_object && data_count && !data) {
        snprintf(err, sizeof(err), "out of memory preparing C global data");
        ok = false;
      }
      if (ok && !use_text_object && unit.data_count && !data_relocs) {
        snprintf(err, sizeof(err),
                 "out of memory preparing C data relocations");
        ok = false;
      }
      for (size_t i = 0; ok && !use_text_object && i < unit.data_count; ++i) {
        if (unit.data[i].reloc_count) {
          data_relocs[i] =
              calloc(unit.data[i].reloc_count, sizeof(*data_relocs[i]));
          if (!data_relocs[i]) {
            snprintf(err, sizeof(err),
                     "out of memory preparing C data relocations");
            ok = false;
            break;
          }
          for (size_t r = 0; r < unit.data[i].reloc_count; ++r)
            data_relocs[i][r] = (nyr_c_object_data_reloc_t){
                .offset = unit.data[i].relocs[r].offset,
                .symbol = unit.data[i].relocs[r].symbol,
                .addend = unit.data[i].relocs[r].addend,
                .width = unit.data[i].relocs[r].width,
                .type = unit.data[i].relocs[r].type == NYC_DATA_RELOC_PC32
                            ? NY_RELOC_PC32
                        : unit.data[i].relocs[r].type == NYC_DATA_RELOC_ABS32S
                            ? NY_RELOC_X86_64_32S
                            : NY_RELOC_X86_64_64};
        }
        data[i] = (nyr_c_object_data_t){
            .name = unit.data[i].name,
            .bytes = unit.data[i].bytes,
            .len = unit.data[i].len,
            .section = unit.data[i].section,
            .section_flags = unit.data[i].section_flags,
            .alignment = unit.data[i].alignment,
            .section_entsize = unit.data[i].section_entsize,
            .function_symbol = unit.data[i].function_symbol,
            .is_local = unit.data[i].is_local,
            .is_weak = unit.data[i].is_weak,
            .relocs = data_relocs[i],
            .reloc_count = unit.data[i].reloc_count};
      }
      for (size_t i = 0; ok && !use_text_object && i < unit.variable_alias_count;
           ++i)
        data[unit.data_count + i] = (nyr_c_object_data_t){
            .name = unit.variable_aliases[i].name,
            .alias_target = unit.variable_aliases[i].target,
            .is_local = unit.variable_aliases[i].is_local};
      for (size_t i = 0; ok && !use_text_object && i < unit.alias_count; ++i)
        data[function_alias_base + i] =
            (nyr_c_object_data_t){.name = unit.aliases[i].name,
                                  .alias_target = unit.aliases[i].target,
                                  .function_symbol = true,
                                  .is_weak = unit.aliases[i].is_weak};
      if (ok && !use_text_object)
        ok = nyr_native_emit_elf64_c_object_from_nirs_with_data(
            unit.funcs, (const char *const *)unit.names, unit.count,
            (const char *const *)unit.function_sections, unit.function_local,
            unit.function_weak, driver->omit_frame_pointer,
            driver->position_independent, driver->retpoline_indirect_calls,
            driver->retpoline_inline_calls,
            driver->function_return_thunk_extern, driver->cf_protection_branch,
            data, data_count, &target_info, output_path, err, sizeof(err));
      bool asm_form =
          err[0] &&
          (strstr(err, "machine object needs assembly for ") != NULL ||
           strstr(err, "unsupported inline asm") != NULL ||
           strstr(err, "inline.asm") != NULL ||
           strstr(err, "segment-relative load requires assembly output") !=
               NULL ||
           strstr(err, "segment-relative store requires assembly output") !=
               NULL);
      /*
       * Section-bearing asm (annotations such as __bug_table or .discard.*)
       * changes sections the direct encoder cannot represent. GNU as
       * completes it, keeping the metadata, with the per-unit note below, as
       * for kernel builds; it is never dropped silently.
       */
      const char *strict = getenv("NYC_REQUIRE_MACH_OBJECT");
      if (strict && strict[0] == '1') {
        if (use_text_object) {
          ok = false;
          snprintf(err, sizeof(err), "machine object required but unit needs GNU as");
        }
      } else if (use_text_object || (!ok && asm_form)) {
        /*
         * The object writer encodes a fixed set of inline-asm forms. Kernel
         * asm macros (alternatives, bug tables, atomics) are open-ended, so
         * emit the unit with the machine text emitter and let GNU as produce
         * the object. This is loud and per-unit, never silent, and it keeps
         * the requested protections because the IR is already transformed.
         */
        ok = false;
        char asm_path[] = "/tmp/nyc-text-XXXXXX";
        char asm_err[512] = {0};
        int fd = mkstemp(asm_path);
        if (fd < 0) {
          snprintf(err, sizeof(err), "cannot create temporary assembly file");
        } else {
          close(fd);
          bool asm_ok = true;
          for (size_t i = 0; asm_ok && i < unit.count; ++i)
            asm_ok = nyr_phi_elim(&unit.funcs[i]);
          if (!asm_ok) {
            snprintf(err, sizeof(err),
                     "phi elimination failed for text assembly");
          } else if (!write_c_unit_assembly(
                         &unit, &target_info, asm_path,
                         driver->verbose_assembly, driver->code16,
                         driver->code16 && nyc_setup_macro_enabled(driver),
                         driver->position_independent,
                         driver->i386_stack_alignment,
                         driver->retpoline_indirect_calls,
                         driver->retpoline_inline_calls,
                         driver->function_return_thunk_extern,
                         driver->cf_protection_branch, asm_err,
                         sizeof(asm_err))) {
            snprintf(err, sizeof(err), "text assembly emission failed: %s",
                     asm_err[0] ? asm_err : "unknown error");
          } else if (!nyc_assemble_source(asm_path, output_path, target,
                                          driver->include_dirs,
                                          driver->include_count,
                                          driver->assembler_fatal_warnings)) {
            snprintf(err, sizeof(err),
                     "assembling emitted text assembly failed");
          } else {
            fprintf(stderr,
                    "nyc: note: %s: emitted through GNU as (object writer "
                    "has no encoding for %s)\n",
                    argv[source_arg],
                    entry_notes                ? "function entry notes"
                    : unit.has_hidden_references ? "ELF hidden symbol references"
                    : raw_file_asm              ? "file-scope assembly"
                                                : "an unsupported native instruction");
            ok = true;
            err[0] = '\0';
          }
          unlink(asm_path);
        }
      }
      free(data);
      if (data_relocs) {
        for (size_t i = 0; i < unit.data_count; ++i)
          free(data_relocs[i]);
        free(data_relocs);
      }
    }
    if (nyc_time)
      nyc_emit_ns = nyc_phase_now_ns() - nyc_mark;
    /*
     * Verify the actual ELF bytes, including objects assembled by GNU as.
     * IR checks alone cannot detect malformed section headers, stale symbol
     * indices, or out-of-bounds relocations introduced during serialization.
     */
    if (ok && !driver->assembly_output && abi == NYC_ABI_SYSV_X86_64 &&
        getenv("NYC_VERIFY") &&
        !nyr_elf64_verify_relocatable_file(output_path, err, sizeof(err)))
      ok = false;
    if (!ok && !err[0])
      snprintf(err, sizeof(err), "C translation-unit compilation failed");
    if (ok)
      fprintf(stderr, "compiled %s -> %s (%zu functions, %zu data symbols)\n",
              argv[source_arg], output_path, unit.count, unit.data_count);
    nyc_unit_destroy(&unit);
  } else {
    nyr_func_t ir;
    nyr_func_init(&ir);
    if (driver->profile_functions) {
      snprintf(err, sizeof(err),
               "-pg and -mfentry require whole-unit output, not "
               "single-symbol mode");
      ok = false;
    } else {
      ok = nyc_frontend_compile(&input, argv[argc - 1], abi, &ir, err,
                                sizeof(err)) &&
           nyr_verify(&ir, err, sizeof(err));
    }
    if (ok && abi != NYC_ABI_I386 && driver->disable_sse)
      nyc_use_integer_varargs(&ir);
    if (ok && driver->disable_vectorization && nyc_func_uses_fp_or_simd(&ir)) {
      snprintf(err, sizeof(err),
               "floating-point or SIMD code is incompatible with "
               "the selected no-SSE target");
      ok = false;
    }
    if (ok && getenv("NYC_DISABLE_PASS"))
      nyr_set_pass_controls(getenv("NYC_DISABLE_PASS"), getenv("NYC_STOP_AFTER"));
    if (ok && !nyc_func_uses_va_list(&ir))
      ok = nyr_optimize_with_options(
          &ir, driver->optimization,
          driver->disable_vectorization ? NYR_OPT_DISABLE_VECTORIZATION : 0,
          err, sizeof(err));
    if (ok && driver->disable_vectorization && nyc_func_uses_fp_or_simd(&ir)) {
      snprintf(err, sizeof(err),
               "optimizer introduced floating-point or SIMD code under "
               "the selected no-SSE target");
      ok = false;
    }
    ok = ok && nyr_verify(&ir, err, sizeof(err)) &&
         (target ? nyr_emit_object_for_target(&ir, output_path, argv[argc - 1],
                                              target, err, sizeof(err))
                 : nyr_emit_object(&ir, output_path, argv[argc - 1], err,
                                   sizeof(err)));
    if (ok)
      fprintf(stderr, "compiled %s -> %s (%s)\n", argv[source_arg], output_path,
              argv[argc - 1]);
    nyr_func_destroy(&ir);
  }
  if (!ok)
    fprintf(stderr, "%s: %s\n", argv[source_arg],
            err[0] ? err : "C compilation failed");
  if (ok && driver->dependency_file)
    ok = write_dependency_file(&input, abi,
                               driver->dependency_target
                                   ? driver->dependency_target
                               : output_path ? output_path
                                             : argv[source_arg],
                               driver->dependency_file, err, sizeof(err));
  if (!ok && err[0])
    fprintf(stderr, "%s: %s\n", argv[source_arg], err);
  if (size_disabled_passes) {
    nyr_set_pass_controls(NULL, NULL);
    free(size_disabled_passes);
  }
  nyr_set_mem2reg_phi_enabled(true);
  free(source);
  if (nyc_time) {
    nyc_frontend_phases_t frontend = {0};
    nyc_frontend_phases(&frontend);
    fprintf(stderr,
            "NYC_TIME tu=%s funcs=%zu ir=%zu total_ms=%.1f read_ms=%.1f "
            "pp_ms=%.1f parse_ms=%.1f lower_ms=%.1f opt_ms=%.1f "
            "emit_ms=%.1f frontend_ms=%.1f\n",
            input.path, nyc_funcs, nyc_ir_insts,
            nyc_phase_ms(nyc_phase_now_ns() - nyc_total_mark),
            nyc_phase_ms(nyc_read_ns),
            nyc_phase_ms(frontend.preprocess_ns + nyc_pp_ns),
            nyc_phase_ms(frontend.parse_ns), nyc_phase_ms(frontend.lower_ns),
            nyc_phase_ms(nyc_opt_ns), nyc_phase_ms(nyc_emit_ns),
            nyc_phase_ms(nyc_front_ns));
    if (nyc_pass_bucket_count) {
      qsort(nyc_pass_buckets, nyc_pass_bucket_count,
            sizeof(nyc_pass_buckets[0]), nyc_pass_bucket_compare);
      for (size_t nyc_b = 0; nyc_b < nyc_pass_bucket_count; ++nyc_b)
        fprintf(stderr,
                "NYC_PASS name=%s ms=%.1f calls=%llu in=%zu out=%zu\n",
                nyc_pass_buckets[nyc_b].name, nyc_pass_buckets[nyc_b].ms,
                nyc_pass_buckets[nyc_b].calls,
                nyc_pass_buckets[nyc_b].insts_before,
                nyc_pass_buckets[nyc_b].insts_after);
    }
  }
  return ok ? 0 : 1;
}

int main(int argc, char **argv) {
  int assembler_status = nyc_handle_probe_options(argc, argv);
  if (assembler_status >= 0)
    return assembler_status;
  nyc_driver_t driver = {.optimization =
                             getenv("NYC_OPT_O0") ? NYR_OPT_O0 : NYR_OPT_O2,
                         .line_markers = true,
                         .stack_guard_offset = 40};
  /*
   * NYC_VERIFY=1 (test and debug runs) verifies the IR after every pass, so
   * the first invalid boundary is the one reported. NYC_VERIFY=tv also
   * validates each pass against its input on random straight-line inputs,
   * which is slow (minutes for large functions).
   */
  const char *verify_env = getenv("NYC_VERIFY");
  if (verify_env && *verify_env && strcmp(verify_env, "0") != 0) {
    nyr_set_verify_each_pass(true);
    if (strcmp(verify_env, "tv") == 0)
      nyr_set_tv_seed(24);
  }
  int result = 2;
  char *operands[4] = {argv[0]};
  int operand_count = 1;
  bool end_options = false;
  bool object_mode = false;
  enum {
    NYC_LANG_AUTO,
    NYC_LANG_C,
    NYC_LANG_ASM,
    NYC_LANG_ASM_CPP
  } language = NYC_LANG_AUTO;
  for (int argument = 1; argument < argc; ++argument) {
    const char *option = argv[argument];
    if (end_options || option[0] != '-' || !option[1]) {
      if (operand_count == 4) {
        fputs("nyc: too many input/output operands\n", stderr);
        goto done;
      }
      operands[operand_count++] = argv[argument];
      continue;
    }
    if (strcmp(option, "--") == 0) {
      end_options = true;
      continue;
    }
    if (strncmp(option, "--verbosity=", 12) == 0) {
      ny_dbg_init_from_verbosity(atoi(option + 12));
      continue;
    }
    if (strcmp(option, "--mixed-disasm") == 0) {
      nyr_set_mixed_disasm(true, NULL);
      continue;
    }
    if (strncmp(option, "--mixed-disasm=", 15) == 0) {
      nyr_set_mixed_disasm(true, option + 15);
      continue;
    }
    if (strcmp(option, "--help") == 0 || strcmp(option, "-h") == 0) {
      usage(stdout);
      result = 0;
      goto done;
    }
    if (strcmp(option, "--version") == 0) {
      printf("NYC (Nytrix C frontend, NYR backend) %s\n", ny_version_id());
      result = 0;
      goto done;
    }
    if (strcmp(option, "--stats") == 0) {
      driver.stats = true;
      continue;
    }
    if (strcmp(option, "-E") == 0) {
      driver.preprocess = true;
      continue;
    }
    if (strcmp(option, "-nostdinc") == 0) {
      driver.no_std_includes = true;
      continue;
    }
    if (strcmp(option, "-dM") == 0) {
      driver.dump_macros = true;
      continue;
    }
    if (strcmp(option, "-print-file-name=plugin") == 0) {
      driver.print_file_name_plugin = true;
      continue;
    }
    if (strcmp(option, "-c") == 0) {
      object_mode = driver.compile_unit = true;
      continue;
    }
    if (strcmp(option, "-Wa,--fatal-warnings") == 0) {
      driver.assembler_fatal_warnings = true;
      continue;
    }
    if (strcmp(option, "-S") == 0) {
      driver.compile_unit = true;
      driver.assembly_output = true;
      continue;
    }
    if (strcmp(option, "-P") == 0) {
      driver.line_markers = false;
      continue;
    }
    if (strcmp(option, "-C") == 0) {
      /*
       * Preserve comments in preprocessed output; nothing to change.
       */
      continue;
    }
    if (option[0] == '-' && option[1] == 'O' && option[2] >= '0' &&
        option[2] <= '3' && !option[3]) {
      driver.optimization = (nyr_opt_level_t)(option[2] - '0');
      driver.optimize_size = false;
      continue;
    }
    if (strcmp(option, "-Os") == 0 || strcmp(option, "-Oz") == 0) {
      driver.optimization = NYR_OPT_O3;
      driver.optimize_size = true;
      continue;
    }
    if (strcmp(option, "-fconserve-stack") == 0) {
      driver.conserve_stack = true;
      continue;
    }
    if (strcmp(option, "-fno-stack-protector") == 0 ||
        strcmp(option, "-fstack-protector") == 0 ||
        strcmp(option, "-fstack-protector-strong") == 0 ||
        strcmp(option, "-fstack-protector-all") == 0) {
      driver.stack_protector = strcmp(option, "-fno-stack-protector") == 0 ? 0
                               : strcmp(option, "-fstack-protector") == 0  ? 1
                               : strcmp(option, "-fstack-protector-strong") == 0
                                   ? 2
                                   : 3;
      continue;
    }
    if (strncmp(option, "-mstack-protector-guard=", 24) == 0) {
      const char *kind = option + 24;
      if (strcmp(kind, "global") && strcmp(kind, "tls")) {
        fprintf(stderr, "nyc: unsupported stack guard kind '%s'\n", kind);
        goto done;
      }
      driver.stack_guard_global = strcmp(kind, "global") == 0;
      continue;
    }
    if (strncmp(option, "-mstack-protector-guard-reg=", 28) == 0) {
      const char *reg = option + 28;
      if (strcmp(reg, "fs") && strcmp(reg, "gs")) {
        fprintf(stderr, "nyc: unsupported stack guard register '%s'\n", reg);
        goto done;
      }
      driver.stack_guard_gs = strcmp(reg, "gs") == 0;
      continue;
    }
    if (strncmp(option, "-mstack-protector-guard-offset=", 31) == 0) {
      const char *number = option + 31;
      char *end = NULL;
      errno = 0;
      int64_t offset = strtoll(number, &end, 0);
      if (errno || !*number || *end || offset < INT32_MIN ||
          offset > INT32_MAX) {
        fprintf(stderr, "nyc: invalid stack guard offset '%s'\n", number);
        goto done;
      }
      driver.stack_guard_offset = offset;
      continue;
    }
    if (strncmp(option, "-mstack-protector-guard-symbol=", 31) == 0) {
      const char *symbol = option + 31;
      bool valid =
          *symbol && (isalpha((unsigned char)*symbol) || *symbol == '_');
      for (size_t i = 1; valid && symbol[i]; ++i)
        valid = isalnum((unsigned char)symbol[i]) || symbol[i] == '_';
      if (!valid) {
        fprintf(stderr, "nyc: invalid stack guard symbol '%s'\n", symbol);
        goto done;
      }
      driver.stack_guard_symbol = symbol;
      continue;
    }
    if (strncmp(option, "-fstack-protector", 17) == 0 ||
        strncmp(option, "-mstack-protector-", 18) == 0) {
      fprintf(stderr, "nyc: unsupported stack protection option '%s'\n",
              option);
      goto done;
    }
    if (strcmp(option, "-x") == 0 || strcmp(option, "-o") == 0 ||
        strcmp(option, "-include") == 0) {
      if (++argument == argc) {
        fprintf(stderr, "nyc: %s requires an argument\n", option);
        goto done;
      }
      if (option[1] == 'o')
        driver.output = argv[argument];
      else if (strcmp(option, "-include") == 0) {
        if (!add_forced_include(&driver, argv[argument])) {
          fputs("nyc: cannot store forced include path\n", stderr);
          result = 1;
          goto done;
        }
      } else if (strcmp(argv[argument], "c") == 0) {
        language = NYC_LANG_C;
      } else if (strcmp(argv[argument], "assembler") == 0) {
        language = NYC_LANG_ASM;
      } else if (strcmp(argv[argument], "assembler-with-cpp") == 0) {
        language = NYC_LANG_ASM_CPP;
      } else if (strcmp(argv[argument], "none") == 0) {
        language = NYC_LANG_AUTO;
      } else {
        fprintf(stderr, "nyc: unsupported input language '%s'\n",
                argv[argument]);
        goto done;
      }
      continue;
    }
    if (strcmp(option, "-pthread") == 0) {
      if (!driver.threaded) {
        if (!add_macro_option(&driver, "_REENTRANT=1", false)) {
          fputs("nyc: cannot store pthread feature macro\n", stderr);
          result = 1;
          goto done;
        }
        /*
         * Driver feature macros precede explicit -D/-U options, regardless
         * of where -pthread occurs on the command line.
         */
        nyc_macro_option_t feature = driver.macros[driver.macro_count - 1];
        memmove(driver.macros + 1, driver.macros,
                (driver.macro_count - 1) * sizeof(*driver.macros));
        driver.macros[0] = feature;
        driver.threaded = true;
      }
      continue;
    }
    if (option[0] == '-' && (option[1] == 'D' || option[1] == 'U')) {
      const char *text = option + 2;
      if (!*text) {
        if (++argument == argc) {
          fprintf(stderr, "nyc: -%c requires an argument\n", option[1]);
          goto done;
        }
        text = argv[argument];
      }
      if (!add_macro_option(&driver, text, option[1] == 'U')) {
        fputs("nyc: cannot store macro option\n", stderr);
        result = 1;
        goto done;
      }
      continue;
    }
    if (strcmp(option, "--all") == 0) {
      driver.compile_unit = true;
      continue;
    }
    if (strncmp(option, "--target=", 9) == 0 && option[9]) {
      driver.target = option + 9;
      continue;
    }
    if (strncmp(option, "-I", 2) == 0) {
      const char *directory = option + 2;
      if (!*directory) {
        if (++argument == argc) {
          fputs("nyc: -I requires a directory\n", stderr);
          goto done;
        }
        directory = argv[argument];
      }
      if (driver.include_count == driver.include_capacity) {
        size_t capacity =
            driver.include_capacity ? driver.include_capacity * 2 : 8;
        if (capacity < driver.include_capacity ||
            capacity > SIZE_MAX / sizeof(*driver.include_dirs)) {
          fputs("nyc: too many include directories\n", stderr);
          goto done;
        }
        const char **directories =
            realloc(driver.include_dirs, capacity * sizeof(*directories));
        if (!directories) {
          fputs("nyc: out of memory storing include directories\n", stderr);
          result = 1;
          goto done;
        }
        driver.include_dirs = directories;
        driver.include_capacity = capacity;
      }
      driver.include_dirs[driver.include_count++] = directory;
      continue;
    }
    if (strncmp(option, "-include", 8) == 0 && option[8]) {
      if (!add_forced_include(&driver, option + 8)) {
        fputs("nyc: cannot store forced include path\n", stderr);
        result = 1;
        goto done;
      }
      continue;
    }
    if (strncmp(option, "-Wp,-MMD,", 9) == 0 && option[9]) {
      driver.dependency_file = option + 9;
      continue;
    }
    if (strncmp(option, "-Wp,-MD,", 8) == 0 && option[8]) {
      driver.dependency_file = option + 8;
      continue;
    }
    if (strncmp(option, "-fmacro-prefix-map=", 19) == 0) {
      if (!add_path_map(&driver, option + 19)) {
        fprintf(stderr, "nyc: invalid -fmacro-prefix-map argument '%s'\n",
                option + 19);
        goto done;
      }
      continue;
    }
    if (strcmp(option, "-fshort-wchar") == 0) {
      driver.short_wchar = true;
      continue;
    }
    if (strcmp(option, "-fzero-initialized-in-bss") == 0 ||
        strcmp(option, "-fno-zero-initialized-in-bss") == 0) {
      driver.no_zero_initialized_in_bss = option[2] == 'n';
      continue;
    }
    if (strcmp(option, "-funsigned-char") == 0) {
      driver.unsigned_char = true;
      continue;
    }
    if (strcmp(option, "-fno-builtin") == 0 ||
        strcmp(option, "-ffreestanding") == 0) {
      driver.no_builtin = true;
      continue;
    }
    if (strcmp(option, "-fms-extensions") == 0) {
      driver.ms_extensions = true;
      continue;
    }
    if (strcmp(option, "-fplan9-extensions") == 0) {
      driver.plan9_extensions = true;
      continue;
    }
    if (strcmp(option, "-fms-extensions") == 0 ||
        strcmp(option, "-fms-anonymous-structs") == 0) {
      driver.ms_extensions = true;
      continue;
    }
    if (strcmp(option, "-fno-ms-extensions") == 0 ||
        strcmp(option, "-fno-ms-anonymous-structs") == 0) {
      driver.ms_extensions = false;
      continue;
    }
    if (strcmp(option, "-fomit-frame-pointer") == 0) {
      driver.omit_frame_pointer = true;
      continue;
    }
    if (strcmp(option, "-fno-omit-frame-pointer") == 0) {
      driver.omit_frame_pointer = false;
      continue;
    }
    if (strcmp(option, "-g") == 0)
      continue;
    if (strcmp(option, "-pg") == 0) {
      driver.profile_functions = true;
      continue;
    }
    if (strcmp(option, "-mfentry") == 0) {
      driver.fentry_calls = true;
      continue;
    }
    if (strcmp(option, "-mrecord-mcount") == 0) {
      nyc_record_mcount = true;
      continue;
    }
    if (strncmp(option, "-fpatchable-function-entry=", 27) == 0) {
      char *end = NULL;
      const char *total_arg = option + 27;
      unsigned long total = strtoul(total_arg, &end, 10);
      bool valid = total_arg[0] >= '0' && total_arg[0] <= '9';
      unsigned long before = 0;
      if (*end == ',') {
        const char *before_arg = end + 1;
        before = strtoul(before_arg, &end, 10);
        valid = valid && before_arg[0] >= '0' && before_arg[0] <= '9';
      }
      if (!valid || *end || before > total || total > 65535) {
        fprintf(stderr, "nyc: invalid option '%s'\n", option);
        return 2;
      }
      nyc_patchable_total = (unsigned)total;
      nyc_patchable_before = (unsigned)before;
      continue;
    }
    if (strcmp(option, "-foptimize-sibling-calls") == 0)
      continue;
    if (strcmp(option, "-fasynchronous-unwind-tables") == 0)
      continue;
    if (strcmp(option, "-fverbose-asm") == 0) {
      driver.verbose_assembly = true;
      continue;
    }
    if (strcmp(option, "-fPIC") == 0 || strcmp(option, "-fpic") == 0 ||
        strcmp(option, "-fPIE") == 0) {
      driver.position_independent = true;
      driver.position_independent_disabled = false;
      continue;
    }
    if (strcmp(option, "-fno-pic") == 0 || strcmp(option, "-fno-PIC") == 0 ||
        strcmp(option, "-fno-pie") == 0 || strcmp(option, "-fno-PIE") == 0) {
      driver.position_independent = false;
      driver.position_independent_disabled = true;
      continue;
    }
    if (strcmp(option, "-mindirect-branch=thunk-extern") == 0 ||
        strcmp(option, "-mindirect-branch=thunk-inline") == 0 ||
        strcmp(option, "-mindirect-branch=keep") == 0) {
      driver.retpoline_indirect_calls =
          strcmp(option, "-mindirect-branch=thunk-extern") == 0;
      driver.retpoline_inline_calls =
          strcmp(option, "-mindirect-branch=thunk-inline") == 0;
      continue;
    }
    if (strcmp(option, "-fcf-protection=branch") == 0) {
      driver.cf_protection_branch = true;
      continue;
    }
    if (strcmp(option, "-fcf-protection=none") == 0) {
      driver.cf_protection_branch = false;
      continue;
    }
    if (strncmp(option, "-fcf-protection=", 16) == 0) {
      fprintf(stderr, "nyc: unsupported control-flow protection mode '%s'\n",
              option + 16);
      goto done;
    }
    if (strcmp(option, "-mfunction-return=thunk-extern") == 0 ||
        strcmp(option, "-mfunction-return=keep") == 0) {
      driver.function_return_thunk_extern =
          strcmp(option, "-mfunction-return=thunk-extern") == 0;
      continue;
    }
    if (strcmp(option, "-mindirect-branch-register") == 0 ||
        strcmp(option, "-mindirect-branch-cs-prefix") == 0) {
      driver.indirect_branch_cs_prefix =
          strcmp(option, "-mindirect-branch-cs-prefix") == 0 ||
          driver.indirect_branch_cs_prefix;
      continue;
    }
    if (strncmp(option, "-mpreferred-stack-boundary=", 27) == 0 &&
        option[27] >= '2' && option[27] <= '4' && option[28] == '\0') {
      driver.i386_stack_alignment = 1u << (unsigned)(option[27] - '0');
      continue;
    }
    if (strncmp(option, "-mregparm=", 10) == 0 && option[10] >= '0' &&
        option[10] <= '3' && option[11] == '\0') {
      driver.i386_regparm = (unsigned)(option[10] - '0');
      continue;
    }
    if (strcmp(option, "-march=i386") == 0)
      continue;
    if (strcmp(option, "-m32") == 0) {
      if (!driver.target)
        driver.target = "i386-unknown-linux-gnu";
      driver.require_x86_64 = false;
      continue;
    }
    if (strcmp(option, "-m16") == 0) {
      if (!driver.target)
        driver.target = "i386-unknown-linux-gnu";
      driver.require_x86_64 = false;
      /*
       * -m16 selects 16-bit code generation; it is not a request for -S.
       * The i386 object route emits .code16 text and assembles it when the
       * caller asked for an object (realmode C files do exactly that).
       */
      driver.code16 = true;
      /*
       * Real-mode code has no use for 16-byte call alignment; GCC and Clang
       * keep the four-byte i386 stack there, and the realigning call
       * sequence costs about 16 bytes per call.
       */
      if (!driver.i386_stack_alignment)
        driver.i386_stack_alignment = 4;
      continue;
    }
    if (strcmp(option, "-m64") == 0) {
      driver.require_x86_64 = true;
      continue;
    }
    if (strcmp(option, "-mno-sse") == 0 || strcmp(option, "-mno-sse2") == 0 ||
        strcmp(option, "-mno-mmx") == 0 || strcmp(option, "-mno-3dnow") == 0 ||
        strcmp(option, "-mno-avx") == 0 || strcmp(option, "-mno-sse4a") == 0 ||
        strcmp(option, "-mno-80387") == 0 ||
        strcmp(option, "-mno-fp-ret-in-387") == 0) {
      driver.require_x86 = true;
      driver.disable_vectorization = true;
      driver.disable_sse |= strcmp(option, "-mno-sse") == 0;
      continue;
    }
    if (strcmp(option, "-march=x86-64") == 0) {
      driver.require_x86_64 = true;
      continue;
    }
    if (strcmp(option, "-mcmodel=kernel") == 0) {
      driver.require_x86_64 = true;
      driver.kernel_model = true;
      /*
       * The x86-64 emitter uses RIP-relative symbol references, leaving the
       * kernel model's signed 2 GiB range check to the final linker.
       */
      continue;
    }
    if (strncmp(option, "-fmin-function-alignment=", 25) == 0) {
      const char *value = option + 25;
      char *end;
      unsigned long alignment = strtoul(value, &end, 10);
      if (value[0] < '0' || value[0] > '9' || *end || !alignment ||
          alignment > 65536 || (alignment & (alignment - 1))) {
        fprintf(stderr, "nyc: invalid option '%s'\n", option);
        goto done;
      }
      nyc_min_function_alignment = (unsigned)alignment;
      continue;
    }
    if (strcmp(option, "-falign-functions=16") == 0) {
      /*
       * The x86-64 object emitter aligns function entries to 16 bytes. The
       * requested setting is therefore already the backend's enforced
       * function-alignment policy, not an ignored tuning option.
       */
      continue;
    }
    if (strcmp(option, "-mskip-rax-setup") == 0 && driver.disable_vectorization)
      continue;
    if (supported_by_default_flag(option))
      continue;
    if (option[0] == '-' && option[1]) {
      bool kernel_compat = getenv("NYC_KERNEL_COMPAT") != NULL;
      if (kernel_compat) {
        if (strncmp(option, "-mcmodel=", 9) == 0 &&
            strcmp(option, "-mcmodel=kernel") != 0 &&
            strcmp(option, "-mcmodel=small") != 0) {
          /*
           * Keep rejecting semantically unsupported code models.
           */
        } else if (strncmp(option, "-f", 2) == 0 ||
                   strncmp(option, "-m", 2) == 0 ||
                   strncmp(option, "--param=", 8) == 0 ||
                   strcmp(option, "-pipe") == 0 ||
                   strcmp(option, "-Qunused-arguments") == 0 ||
                   strncmp(option, "-fplugin", 8) == 0 ||
                   strncmp(option, "--param", 7) == 0)
          continue;
        if ((strcmp(option, "-isystem") == 0 ||
             strcmp(option, "-idirafter") == 0 ||
             strcmp(option, "-iquote") == 0) &&
            argument + 1 < argc) {
          ++argument;
          continue;
        }
        if (strncmp(option, "-isystem", 8) == 0 ||
            strncmp(option, "-idirafter", 10) == 0 ||
            strncmp(option, "-iquote", 7) == 0)
          continue;
      }
      fprintf(stderr, "nyc: unknown option '%s'\n", option);
      goto done;
    }
  }
  if (driver.print_file_name_plugin) {
    if (fputs("plugin\n", stdout) == EOF || fflush(stdout) != 0)
      result = 1;
    else
      result = 0;
    goto done;
  }
  if (driver.stack_protector) {
    const char *macro = driver.stack_protector == 3   ? "__SSP_ALL__=2"
                        : driver.stack_protector == 2 ? "__SSP_STRONG__=3"
                                                      : "__SSP__=1";
    if (!add_macro_option(&driver, macro, false)) {
      fputs("nyc: cannot store stack protector macro\n", stderr);
      result = 1;
      goto done;
    }
    nyc_macro_option_t builtin = driver.macros[driver.macro_count - 1];
    memmove(driver.macros + 1, driver.macros,
            (driver.macro_count - 1) * sizeof(*driver.macros));
    driver.macros[0] = builtin;
    if (!driver.compile_unit && !driver.preprocess) {
      fputs("nyc: stack protection requires whole-unit mode (-c or -S)\n",
            stderr);
      goto done;
    }
  }
  /*
   * Lower optimization pressure when Kbuild explicitly conserves stack.
   */
  if (driver.conserve_stack && driver.optimization > NYR_OPT_O1)
    driver.optimization = NYR_OPT_O1;
  if (object_mode && !driver.preprocess && !driver.output) {
    fputs("nyc: -c requires -o FILE\n", stderr);
    goto done;
  }
  if (driver.assembly_output && !driver.output) {
    fputs("nyc: -S requires -o FILE\n", stderr);
    goto done;
  }
  if (object_mode && driver.assembly_output) {
    fputs("nyc: -c and -S cannot be combined\n", stderr);
    goto done;
  }
  if (driver.omit_frame_pointer && !driver.compile_unit && !driver.preprocess) {
    fputs("nyc: -fomit-frame-pointer requires whole-unit object mode (-c)\n",
          stderr);
    goto done;
  }
  if (driver.position_independent && !driver.compile_unit &&
      !driver.preprocess) {
    fputs("nyc: -fPIC/-fPIE require whole-unit object mode (-c)\n", stderr);
    goto done;
  }
  if ((driver.retpoline_indirect_calls || driver.retpoline_inline_calls) &&
      !driver.compile_unit && !driver.preprocess) {
    fputs("nyc: retpoline options require whole-unit object mode (-c)\n",
          stderr);
    goto done;
  }
  if (operand_count == 2) {
    const char *input = operands[1];
    size_t input_len = strlen(input);
    if (language == NYC_LANG_AUTO && input_len >= 2 &&
        input[input_len - 2] == '.') {
      if (input[input_len - 1] == 's')
        language = NYC_LANG_ASM;
      else if (input[input_len - 1] == 'S')
        language = NYC_LANG_ASM_CPP;
    }
    bool plain_assembly = language == NYC_LANG_ASM;
    bool preprocessed_assembly = language == NYC_LANG_ASM_CPP;
    if (plain_assembly || preprocessed_assembly) {
      if (driver.preprocess && preprocessed_assembly) {
        result = nyc_preprocess_assembly(input, driver.output, &driver,
                                         driver.output ? driver.output : input)
                     ? 0
                     : 1;
        goto done;
      }
      if (!object_mode || driver.preprocess) {
        fputs("nyc: assembler input requires -c, or -E with preprocessing\n",
              stderr);
        goto done;
      }
      const char *assembly_input = input;
      char temp_path[] = "/tmp/nyc-assembly-XXXXXX";
      bool have_temp = false;
      if (preprocessed_assembly) {
        int fd = mkstemp(temp_path);
        if (fd < 0) {
          fputs("nyc: cannot create temporary assembly file\n", stderr);
          result = 1;
          goto done;
        }
        close(fd);
        have_temp = true;
        if (!nyc_preprocess_assembly(input, temp_path, &driver,
                                     driver.output)) {
          unlink(temp_path);
          result = 1;
          goto done;
        }
        assembly_input = temp_path;
      }
      result = nyc_assemble_source(assembly_input, driver.output, driver.target,
                                   driver.include_dirs, driver.include_count,
                                   driver.assembler_fatal_warnings)
                   ? 0
                   : 1;
      if (have_temp)
        unlink(temp_path);
      goto done;
    }
  }
  ny_tick_t stats_started = driver.stats ? ny_ticks_now() : 0;
  result = compile_source(operand_count, operands, 1, &driver);
  if (driver.stats)
    fprintf(stderr, "nyc stats: compile_total_ms=%.3f\n",
            ny_ticks_delta_ms(stats_started, ny_ticks_now()));
done:
  free(driver.include_dirs);
  free(driver.forced_includes);
  free(driver.macros);
  for (size_t i = 0; i < driver.path_map_count; ++i) {
    free((char *)driver.path_maps[i].from);
    free((char *)driver.path_maps[i].to);
  }
  free(driver.path_maps);
  return result;
}
