/*
 * Native emit: converts NYIR to the target-specific machine-form
 * representation, dispatching to per-backend encoder pipelines.
 */
#include "base/common.h"
#include "base/debug.h"
#include "base/time.h"
#include "base/trace.h"
#include "base/util.h"
#include "code/backend/core/internal.h"
#include "code/backend/core/module.h"
#include "code/backend/mach/object.h"
#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

/*
 * Native emission orchestration: target dispatch, assembly output, internal
 * object selection, and the explicit external-assembler fallback.
 */
size_t nyr_local_count(const nyr_func_t *f) {
  int64_t max_slot = -1;
  for (size_t i = 0; f && i < f->len; ++i) {
    const nyr_inst_t *in = &f->data[i];
    if ((in->op == NYIR_LOAD_LOCAL || in->op == NYIR_STORE_LOCAL ||
         in->op == NYIR_ADDR_LOCAL) &&
        in->imm > max_slot)
      max_slot = in->imm;
  }
  size_t inferred = max_slot >= 0 ? (size_t)max_slot + 1 : 0;
  return f && f->param_count > inferred ? f->param_count : inferred;
}

bool nyr_ensure_parent_dir_for_path(const char *path) {
  if (!path || !*path)
    return true;
  char tmp[4096];
  snprintf(tmp, sizeof(tmp), "%s", path);
  char *slash = strrchr(tmp, '/');
#ifdef _WIN32
  char *bslash = strrchr(tmp, '\\');
  if (!slash || (bslash && bslash > slash))
    slash = bslash;
#endif
  if (!slash || slash == tmp)
    return true;
  *slash = '\0';
  ny_ensure_dir_recursive(tmp);
  return true;
}

#include "code/backend/core/interface.h"
static const nyr_backend_emitter_t g_backend_emitters[] = {
    {"x86-64", NY_NATIVE_TARGET_X86_64, nyr_x86_64_emit_ir,
     nyr_x86_64_emit_mach_scalar},
    {"aarch64", NY_NATIVE_TARGET_AARCH64, nyr_aarch64_emit_ir, NULL},
    {"i386", NY_NATIVE_TARGET_X86, nyr_i386_emit_ir, NULL},
    {"arm", NY_NATIVE_TARGET_ARM, nyr_arm_emit_ir, NULL},
    {"riscv", NY_NATIVE_TARGET_RISCV, nyr_riscv_emit_ir, NULL},
    {"bpf", NY_NATIVE_TARGET_BPF, nyr_bpf_emit_ir, NULL},
    {"mips", NY_NATIVE_TARGET_MIPS, nyr_mips_emit_ir, NULL},
    {"powerpc", NY_NATIVE_TARGET_POWERPC, nyr_powerpc_emit_ir, NULL},
    {"avr", NY_NATIVE_TARGET_AVR, nyr_avr_emit_ir, NULL},
    {"wasm", NY_NATIVE_TARGET_WASM, nyr_wasm_emit_ir, NULL},
};
#define NUM_BACKEND_EMITTERS                                   \
  (sizeof(g_backend_emitters) / sizeof(g_backend_emitters[0]))

const nyr_backend_emitter_t *
nyr_backend_find_emitter(nyr_backend_target_t target) {
  for (size_t i = 0; i < NUM_BACKEND_EMITTERS; i++) {
    if (g_backend_emitters[i].target == target)
      return &g_backend_emitters[i];
  }
  return NULL;
}

static bool nyr_nir_has_vec4_f64(const nyr_func_t *nyir) {
  if (!nyir)
    return false;
  for (size_t i = 0; i < nyir->len; ++i) {
    switch (nyir->data[i].op) {
    case NYIR_VEC4_LOAD_F64:
    case NYIR_VEC4_STORE_F64:
    case NYIR_VEC4_ADD_F64:
    case NYIR_VEC4_SUB_F64:
    case NYIR_VEC4_MUL_F64:
    case NYIR_VEC4_DIV_F64:
    case NYIR_VEC4_FMA_F64:
    case NYIR_VEC4_SET1_F64:
    case NYIR_VEC4_SHUFFLE_F64:
    case NYIR_VEC4_REDUCE_ADD_F64:
      return true;
    default:
      break;
    }
  }
  return false;
}
/*
 * Real-code assembly rendering.
 *
 * The machine-form text renderer (machine64.c) is an independent, simpler
 * lowering: it runs no register allocation, compare/branch fusion, or
 * addressing-mode folding, so its output does not describe what the object
 * writer actually emits.  For x86-64 the assembly artifact is therefore
 * produced by encoding with the object encoder and printing those bytes.
 * Relocations are expressed as `.long`/`.quad` directives so the artifact
 * stays assemblable and linkable, and the same bytes are repeated as a
 * disassembly comment for readability.
 */
extern const char *nyr_internal_x64_disasm(const unsigned char *b, int64_t n,
                                          int64_t base);

static bool nyr_x64_asm_reloc_at(const nyr_x64_obj_reloc_t *relocs,
                                 size_t reloc_count, size_t off, size_t *index) {
  for (size_t r = 0; r < reloc_count; ++r) {
    if (relocs[r].disp_off != off)
      continue;
    if (index)
      *index = r;
    return true;
  }
  return false;
}

static bool nyr_x64_asm_emit_bytes(nyr_writer_t *w, const nyr_obj_buf_t *code,
                                   size_t off, size_t size,
                                   const nyr_x64_obj_reloc_t *relocs,
                                   size_t reloc_count) {
  if (!w || !code || !code->data || off > code->len ||
      size > code->len - off)
    return false;
  const unsigned char *base = code->data + off;
  size_t i = 0;
  while (i < size) {
    size_t ri = 0;
    if (nyr_x64_asm_reloc_at(relocs, reloc_count, off + i, &ri)) {
      const nyr_x64_obj_reloc_t *rl = &relocs[ri];
      /*
       * PC-relative and absolute-width forms differ: a PC32/PLT32
       * displacement is resolved against the field's own address, while
       * R_X86_64_64/32S add the place-independent addend.
       */
      if (rl->type == NY_RELOC_X86_64_64) {
        if (!nyr_printf(w, "\t.quad\t%s + %lld\n", rl->symbol,
                        (long long)rl->addend))
          return false;
        i += 8;
      } else if (rl->type == NY_RELOC_PC32 || rl->type == NY_RELOC_PLT32) {
        if (!nyr_printf(w, "\t.long\t%s + %lld - .\n", rl->symbol,
                        (long long)rl->addend))
          return false;
        i += 4;
      } else {
        if (!nyr_printf(w, "\t.long\t%s + %lld\n", rl->symbol,
                        (long long)rl->addend))
          return false;
        i += 4;
      }
      if (i > size)
        return false;
      continue;
    }
    /*
     * Batch fixed bytes on one line, stopping at the next relocation.
     */
    size_t n = 0;
    while (i < size && n < 12 &&
           !nyr_x64_asm_reloc_at(relocs, reloc_count, off + i, NULL)) {
      if (!nyr_printf(w, n ? ",0x%02x" : "\t.byte\t0x%02x", base[i]))
        return false;
      ++i;
      ++n;
    }
    if (!n || !nyr_put(w, "\n"))
      return false;
  }
  return true;
}

static bool nyr_emit_func_x64_real(nyr_writer_t *w,
                                   const ny_native_target_info_t *target,
                                   const nyr_func_t *nyir, const char *label,
                                   bool tag_return, char *err,
                                   size_t err_len) {
  if (!w || !target || !nyir || !label)
    return false;
  nyr_mach_func_t mach = {0};
  char why[256] = {0};
  if (!nyr_mach_lower_nir(nyir, &mach, target->caps, why, sizeof(why)))
    return false;
  if (!nyr_mach_verify(&mach, 0, why, sizeof(why))) {
    nyr_mach_func_free(&mach);
    return false;
  }
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t *defs = calloc(4, sizeof(*defs));
  nyr_x64_obj_reloc_t *relocs =
      calloc(NY_X64_OBJ_MAX_RELOCS, sizeof(*relocs));
  size_t def_count = 0;
  size_t reloc_count = 0;
  bool ok = defs && relocs &&
            nyr_x64_mach_append_function(&code, defs, &def_count, relocs,
                                         &reloc_count, &mach, target, label,
                                         tag_return, why, sizeof(why));
  if (ok && def_count > 0) {
    const nyr_x64_obj_symbol_def_t *def = &defs[0];
    ok = nyr_printf(w,
                    "\t.type\t%s,@function\n\t.globl\t%s\n%s:\n", label,
                    label, label) &&
         nyr_x64_asm_emit_bytes(w, &code, def->off, def->size, relocs,
                                reloc_count) &&
         nyr_printf(w, "\t.size\t%s, .-%s\n", label, label);
  } else {
    ok = false;
  }
  if (ok) {
    const char *listing =
        nyr_internal_x64_disasm(code.data + defs[0].off,
                                (int64_t)defs[0].size, (int64_t)0);
    if (listing && *listing) {
      ok = nyr_put(w, "# --- encoder disassembly ---\n");
      for (const char *p = listing; ok && *p;) {
        const char *eol = strchr(p, '\n');
        size_t len = eol ? (size_t)(eol - p) : strlen(p);
        ok = len ? nyr_printf(w, "# %.*s\n", (int)len, p) && nyr_put(w, "")
                 : nyr_put(w, "");
        if (!eol)
          break;
        p = eol + 1;
      }
    }
  }
  free(defs);
  free(relocs);
  nyr_obj_free(&code);
  nyr_mach_func_free(&mach);
  if (!ok && err && err_len > 0)
    nyr_set_error(err, err_len, "%s",
                  why[0] ? why : "x86-64 assembly encoding failed");
  return ok;
}

bool nyr_emit_func(nyr_writer_t *w, const ny_native_target_info_t *target,
                   const nyr_func_t *nyir, const char *label, bool tag_return,
                   char *err, size_t err_len) {
  if (!target)
    return false;

  /*
   * The assembly artifact must show the code the object writer emits.  The
   * machine-form text renderer stays available via NYTRIX_ASM_STACK_RENDER
   * and is the fallback when a shape cannot go through the object encoder.
   */
  if (target->target == NY_NATIVE_TARGET_X86_64 &&
      !getenv("NYTRIX_ASM_STACK_RENDER") &&
      nyr_emit_func_x64_real(w, target, nyir, label, tag_return, err, err_len))
    return true;

  const nyr_backend_emitter_t *emitter =
      nyr_backend_find_emitter(target->target);

  /*
   * The scalar machine form path is intentionally tried first when supported.
   * It writes into a temporary buffer, so an unsupported shape or allocation
   * failure cannot leave a partial function before the established NYIR
   * fallback is selected.
   * The current x86 machine form carries only two f64 lanes per value.
   */
  bool use_machine = !(target->target == NY_NATIVE_TARGET_X86_64 &&
                       nyr_nir_has_vec4_f64(nyir));
  if (getenv("NY_FORCE_NIR"))
    use_machine = false;
  if (emitter && emitter->emit_mach_scalar && use_machine) {
    nyr_mach_func_t machine = {0};
    char machine_err[256] = {0};
    bool machine_lowered = nyr_mach_lower_nir(nyir, &machine, target->caps,
                                              machine_err, sizeof(machine_err));
    if (machine_lowered && getenv("NY_DUMP_MACH")) {
      fprintf(stderr, "native machine form before scalar emission for %s:\n",
              label ? label : "<entry>");
      nyr_mach_dump(&machine, stderr);
    }
    if (machine_lowered) {
      nyr_writer_t machine_out = {0};
      if (emitter->emit_mach_scalar(&machine_out, target, &machine, label,
                                    tag_return, false, machine_err,
                                    sizeof(machine_err))) {
        bool appended = nyr_put(w, machine_out.data ? machine_out.data : "");
        free(machine_out.data);
        nyr_mach_func_free(&machine);
        if (!appended)
          nyr_set_error(err, err_len,
                        "native machine form emitter: out of memory");
        return appended;
      }
      free(machine_out.data);
    }
    if (getenv("NY_DUMP_MACH"))
      fprintf(stderr, "native machine form %s for %s: %s\n",
              machine_lowered ? "emission failed" : "lowering failed",
              label ? label : "<entry>",
              machine_err[0] ? machine_err : "<no diagnostic>");
    nyr_mach_func_free(&machine);
  }

  if (emitter && emitter->emit_nir) {
    nyr_phi_elim((nyr_func_t *)nyir);
    bool ok =
        emitter->emit_nir(w, target, nyir, label, tag_return, err, err_len);
    if (!ok && getenv("NY_DUMP_MACH"))
      fprintf(stderr, "native NIR emitter failed for %s: %s\n",
              label ? label : "<entry>", err && err[0] ? err : "<no detail>");
    return ok;
  }

  nyr_set_error(err, err_len, "native backend target '%s' has no NYIR emitter",
                target->target_name ? target->target_name : "unknown");
  return false;
}
