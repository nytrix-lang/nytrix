/*
 * NYIR JIT: compiles NYIR to native code in-process, manages
 * writable-executable code pages, and provides a native call trampoline.
 */
#include "base/debug.h"
#include "base/env.h"
#include "base/trace.h"
#include "base/util.h"
#include "code/backend/core/abi.h"
#include "code/backend/lower/machine.h"
#include "code/backend/lower/jit.h"
#include "code/backend/core/module.h"
#include "code/backend/lower/native.h"
#include "code/backend/lower/hot.h"
#include "code/backend/mach/object.h"
#include <nyr/nyr.h>

#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#ifndef MAP_ANONYMOUS
#ifdef MAP_ANON
#define MAP_ANONYMOUS MAP_ANON
#endif
#endif
#endif

#if defined(__APPLE__) && defined(__aarch64__)
#include <pthread.h>
#ifndef MAP_JIT
#define MAP_JIT 0x800
#endif
#endif

#if defined(__APPLE__)
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach/vm_region.h>
#endif

/*
 * Optional foreign libraries (FreeType, EGL, ...) are declared as
 * plain externs. When such a library is not installed, refusing the whole JIT
 * image made every program that merely imported the module fail, even when
 * the program never called into the library. Like lazy dynamic binding,
 * resolve an unresolved foreign *call* to a trap that names the missing
 * symbols and aborts only if it is actually reached. Ny and runtime symbols
 * (and every data reference) still fail at link time; set
 * NYTRIX_JIT_STRICT_SYMBOLS=1 to fail on missing foreign calls too.
 */
#define NYR_JIT_MISSING_FOREIGN_MAX 64
static char nyr_jit_missing_foreign[NYR_JIT_MISSING_FOREIGN_MAX][64];
static size_t nyr_jit_missing_foreign_count;

/*
 * Large JIT scratch pools (defs/relocs) are mostly sparse. Anonymous mmap
 * gives lazily-zeroed pages without touching the whole reservation, unlike a
 * heap calloc that may memset hundreds of megabytes from the main arena.
 */
static bool nyr_jit_pool_mmap_enabled(void) {
  static _Atomic int disabled = -1;
  return !ny_env_flag_cached(&disabled, "NYTRIX_NO_JIT_POOL_MMAP", false);
}

static void *nyr_jit_pool_alloc(size_t count, size_t size) {
#if !defined(_WIN32) && defined(MAP_ANONYMOUS)
  if (nyr_jit_pool_mmap_enabled()) {
    if (size && count > (SIZE_MAX - 4096u) / size)
      return NULL;
    size_t bytes = count * size;
    size_t total = bytes + 4096u;
    void *base = mmap(NULL, total, PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (base == MAP_FAILED)
      return NULL;
    *(size_t *)base = total;
    return (char *)base + 4096u;
  }
#endif
  return calloc(count, size);
}

static void nyr_jit_pool_free(void *ptr) {
  if (!ptr)
    return;
#if !defined(_WIN32) && defined(MAP_ANONYMOUS)
  if (nyr_jit_pool_mmap_enabled()) {
    char *base = (char *)ptr - 4096u;
    size_t total = *(size_t *)base;
    munmap(base, total);
    return;
  }
#endif
  free(ptr);
}

#ifndef NYR_NO_EVAL
typedef struct {
  ny_tick_t wall;
  clock_t cpu;
} nyr_jit_phase_clock_t;

static bool nyr_jit_phase_profile(void) {
  static int enabled = -1;
  if (enabled < 0) {
    const char *value = getenv("NYTRIX_TRACE_NATIVE_JIT_TIMING");
    enabled = value && value[0] && strcmp(value, "0") != 0 ? 1 : 0;
  }
  return enabled != 0;
}

static nyr_jit_phase_clock_t nyr_jit_phase_begin(bool enabled) {
  return enabled ? (nyr_jit_phase_clock_t){ny_ticks_now(), clock()}
                 : (nyr_jit_phase_clock_t){0};
}

static void nyr_jit_phase_end(bool enabled, const char *name,
                              nyr_jit_phase_clock_t *phase) {
  if (!enabled || !phase)
    return;
  double wall = ny_ticks_elapsed_sec(phase->wall);
  clock_t cpu_end = clock();
  double cpu = cpu_end >= phase->cpu
                   ? (double)(cpu_end - phase->cpu) / CLOCKS_PER_SEC
                   : 0.0;
  fprintf(stderr,
          "[native-jit-timing] stage=%s wall=%.6fs cpu=%.6fs workers=%.2f\n",
          name, wall, cpu, wall > 0.0 ? cpu / wall : 0.0);
  *phase = nyr_jit_phase_begin(true);
}
#endif

static void nyr_jit_missing_foreign_call(void) {
  fprintf(stderr,
          "JIT: called a foreign function whose library is not "
          "available on this host:");
  for (size_t i = 0; i < nyr_jit_missing_foreign_count; ++i)
    fprintf(stderr, " %s", nyr_jit_missing_foreign[i]);
  fputc('\n', stderr);
  fflush(stderr);
  abort();
}

static bool nyr_jit_symbol_is_foreign(const char *symbol) {
  if (!symbol || !*symbol)
    return false;
  static const char *const internal_prefixes[] = {"ny_", "rt_", "__ny", "_ny",
                                                  "core.", "__rt"};
  for (size_t i = 0;
       i < sizeof(internal_prefixes) / sizeof(internal_prefixes[0]); ++i)
    if (strncmp(symbol, internal_prefixes[i], strlen(internal_prefixes[i])) ==
        0)
      return false;
  return true;
}

void *nyr_jit_missing_trap_address(void) {
  return (void *)(uintptr_t)nyr_jit_missing_foreign_call;
}

void *nyr_jit_missing_call_target(const char *symbol) {
  if (!nyr_jit_symbol_is_foreign(symbol) ||
      ny_env_enabled("NYTRIX_JIT_STRICT_SYMBOLS"))
    return NULL;
  bool seen = false;
  for (size_t i = 0; i < nyr_jit_missing_foreign_count && !seen; ++i)
    seen = strcmp(nyr_jit_missing_foreign[i], symbol) == 0;
  if (!seen && nyr_jit_missing_foreign_count < NYR_JIT_MISSING_FOREIGN_MAX) {
    snprintf(nyr_jit_missing_foreign[nyr_jit_missing_foreign_count],
             sizeof(nyr_jit_missing_foreign[0]), "%s", symbol);
    nyr_jit_missing_foreign_count++;
  }
  if (ny_env_enabled("NYTRIX_TRACE_JIT_SYMBOLS"))
    fprintf(stderr, "native JIT: '%s' is unavailable; calls trap\n", symbol);
  return (void *)(uintptr_t)nyr_jit_missing_foreign_call;
}

/*
 * Linux perf's JIT map format lets perf attribute anonymous executable pages
 * to generated Nytrix functions. Keep this best-effort and opt-in: profiling
 * metadata must never make compilation fail.
 */
static void nyr_native_jit_write_perf_map(const nyr_x64_obj_symbol_def_t *defs,
                                          size_t def_count,
                                          const unsigned char *memory) {
#ifndef _WIN32
  const char *enabled = getenv("NYTRIX_JIT_PERF_MAP");
  if (!enabled || !*enabled || strcmp(enabled, "0") == 0 || !defs || !memory)
    return;
  char path[4096];
  snprintf(path, sizeof(path), "%s/perf-%ld.map", ny_get_temp_dir(),
           (long)getpid());
  FILE *map = fopen(path, "a");
  if (!map)
    return;
  for (size_t i = 0; i < def_count; ++i) {
    if (defs[i].is_data || defs[i].size == 0 || !defs[i].name[0])
      continue;
    fprintf(map, "%lx %lx %s\n",
            (unsigned long)(uintptr_t)(memory + defs[i].off),
            (unsigned long)defs[i].size, defs[i].name);
  }
  fclose(map);
#else
  (void)defs;
  (void)def_count;
  (void)memory;
#endif
}

/*
 * Save the exact relocated JIT image for offline disassembly. Perf's text map
 * resolves samples to generated symbols, but perf annotate needs an ELF
 * object. This opt-in raw image plus sidecar preserves the bytes and address
 * ranges for objdump without adding work to ordinary compilation.
 */
static void nyr_native_jit_dump_code_image(const nyr_x64_obj_symbol_def_t *defs,
                                           size_t def_count,
                                           const unsigned char *memory,
                                           size_t image_size) {
#ifndef _WIN32
  const char *enabled = getenv("NYTRIX_JIT_CODE_DUMP");
  if (!enabled || !*enabled || strcmp(enabled, "0") == 0 || !defs || !memory ||
      !image_size)
    return;

  char path[4096];
  char map_path[4096];
  unsigned long pid = (unsigned long)getpid();
  unsigned long base = (unsigned long)(uintptr_t)memory;
  int path_len = snprintf(path, sizeof(path), "%s/ny-jit-%lu-%lx.bin",
                          ny_get_temp_dir(), pid, base);
  if (path_len <= 0 || (size_t)path_len >= sizeof(path))
    return;
  int map_len = snprintf(map_path, sizeof(map_path), "%s.map", path);
  if (map_len <= 0 || (size_t)map_len >= sizeof(map_path))
    return;

  FILE *image = fopen(path, "wb");
  if (!image)
    return;
  bool image_ok = fwrite(memory, 1, image_size, image) == image_size;
  if (fclose(image) != 0)
    image_ok = false;
  if (!image_ok) {
    remove(path);
    return;
  }

  FILE *map = fopen(map_path, "w");
  if (!map) {
    remove(path);
    return;
  }
  fprintf(map, "# raw relocated JIT image: %s\n# base=%lx size=%zu\n", path,
          base, image_size);
  for (size_t i = 0; i < def_count; ++i) {
    if (defs[i].is_data || defs[i].size == 0 || !defs[i].name[0])
      continue;
    fprintf(map, "%lx %lx %zx %s\n", base + defs[i].off,
            (unsigned long)defs[i].size, defs[i].off, defs[i].name);
  }
  fclose(map);
#else
  (void)defs;
  (void)def_count;
  (void)memory;
  (void)image_size;
#endif
}

static void *nyr_native_jit_alloc(size_t size) {
#ifdef _WIN32
  return VirtualAlloc(NULL, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
#else
  int flags = MAP_PRIVATE | MAP_ANONYMOUS;
#if defined(__APPLE__) && defined(__aarch64__)
  flags |= MAP_JIT;
#endif
  void *p = mmap(NULL, size, PROT_READ | PROT_WRITE, flags, -1, 0);
#if defined(__APPLE__) && defined(__aarch64__)
  if (p != MAP_FAILED)
    pthread_jit_write_protect_np(0);
#endif
  return p == MAP_FAILED ? NULL : p;
#endif
}

#ifndef NYR_NO_EVAL
/*
 * Data pool placed next to the code image so AArch64 ADRP (+-4 GiB) reaches
 * it.  The hint is advisory; callers must verify the distance.
 */
static void *nyr_native_jit_alloc_data_near(const void *hint, size_t size) {
#ifdef _WIN32
  (void)hint;
  return VirtualAlloc(NULL, size, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
#else
  uintptr_t want = ((uintptr_t)hint + 4095u) & ~(uintptr_t)4095u;
  void *p = mmap((void *)want, size, PROT_READ | PROT_WRITE,
                 MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  return p == MAP_FAILED ? NULL : p;
#endif
}

#endif

static void nyr_native_jit_release(void *memory, size_t size) {
  if (!memory || !size)
    return;
#ifdef _WIN32
  (void)size;
  VirtualFree(memory, 0, MEM_RELEASE);
#else
  munmap(memory, size);
#endif
}

/*
 * A PC32 relocation materializes a symbol address with `leaq sym(%rip), reg`.
 * When the target is farther than 2 GiB away, a function can be reached
 * through a nearby movabs/jmp thunk, but a data symbol must keep its real
 * address: redirecting it to a thunk would silently hand out the stub address
 * instead of the datum.  Classify the resolved target by the permissions of
 * the mapping that contains it.
 */
static bool nyr_native_jit_target_is_code(const void *target) {
  uintptr_t p = (uintptr_t)target;
  if (p < 0x1000)
    return false;
#ifdef _WIN32
  MEMORY_BASIC_INFORMATION mbi = {0};
  if (!VirtualQuery(target, &mbi, sizeof(mbi)) || mbi.State != MEM_COMMIT)
    return false;
  DWORD protect = mbi.Protect & 0xff;
  return protect == PAGE_EXECUTE || protect == PAGE_EXECUTE_READ ||
         protect == PAGE_EXECUTE_READWRITE ||
         protect == PAGE_EXECUTE_WRITECOPY;
#elif defined(__APPLE__)
  mach_vm_address_t region = (mach_vm_address_t)p;
  mach_vm_size_t region_size = 0;
  vm_region_basic_info_data_64_t info;
  mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
  mach_port_t object_name = MACH_PORT_NULL;
  kern_return_t kr = mach_vm_region(
      mach_task_self(), &region, &region_size, VM_REGION_BASIC_INFO_64,
      (vm_region_info_t)&info, &count, &object_name);
  if (object_name != MACH_PORT_NULL)
    mach_port_deallocate(mach_task_self(), object_name);
  if (kr != KERN_SUCCESS || region_size == 0 || p < region ||
      p - region >= region_size)
    return false;
  return (info.protection & VM_PROT_EXECUTE) != 0;
#else
  FILE *maps = fopen("/proc/self/maps", "r");
  if (!maps)
    return false;
  char line[512];
  bool code = false;
  while (fgets(line, sizeof(line), maps)) {
    unsigned long start = 0, end = 0;
    char perms[8] = {0};
    if (sscanf(line, "%lx-%lx %7s", &start, &end, perms) != 3)
      continue;
    if (p >= (uintptr_t)start && p < (uintptr_t)end) {
      code = perms[2] == 'x';
      break;
    }
  }
  fclose(maps);
  return code;
#endif
}

static bool nyr_native_jit_def_is_data(const char *name) {
  return name &&
         (strncmp(name, ".Lnyarr.", 8) == 0 || nyr_globaltab_has(name) ||
          /*
           * Object writers give unnamed root globals a private nyg. prefix;
           * the registration table still holds their original source names.
           */
          (strncmp(name, "nyg.", 4) == 0 && nyr_globaltab_has(name + 4)) ||
          /*
           * String literals are emitted by the native object
           * builder into the same trailing data pool as arrays and
           * globals.  Keep their relocations in that RW mapping;
           * resolving them against the executable text mapping
           * loses the literal's actual address (and commonly turns
           * `"err"` into `"e"`).
           */
          nyr_strtab_get(name, NULL) != NULL);
}

static bool nyr_native_jit_seal(void *memory, size_t size) {
#ifdef _WIN32
  DWORD old_protect = 0;
  return VirtualProtect(memory, size, PAGE_EXECUTE_READ, &old_protect) != 0;
#else
  __builtin___clear_cache((char *)memory, (char *)memory + size);
#if defined(__APPLE__) && defined(__aarch64__)
  pthread_jit_write_protect_np(1);
  return true;
#else
  return mprotect(memory, size, PROT_READ | PROT_EXEC) == 0;
#endif
#endif
}

void nyr_jit_image_free(nyr_jit_image_t *image) {
  if (!image)
    return;
  uintptr_t base = (uintptr_t)image->memory;
  uintptr_t data = (uintptr_t)image->data_memory;
  bool shared_mapping = image->memory && data >= base &&
                        data - base < image->size;
  if (image->data_memory && image->data_size && !shared_mapping) {
    nyr_native_jit_release(image->data_memory, image->data_size);
  }
  if (image->memory)
    nyr_native_jit_release(image->memory, image->size);
#if defined(__APPLE__) && defined(__aarch64__)
  pthread_jit_write_protect_np(1);
#endif
  *image = (nyr_jit_image_t){0};
}

static void *nyr_native_jit_symbol(unsigned char *base,
                                   const nyr_x64_obj_symbol_def_t *defs,
                                   size_t def_count, int index,
                                   const char *name,
                                   const nyr_runtime_services_t *services) {
  if (index >= 0) {
    return base + defs[index].off;
  }
  /*
   * Re-export alias resolution: a caller may reference a function by its
   * imported module alias (`str.utf8_slice`) while the definition is
   * registered under its canonical module name
   * (`core.str.utf8_slice`). Resolve suffix aliases only when unique.
   */
  if (name && strncmp(name, "ny_fn_", 6) == 0) {
    const char *fully = name + 6;
    int match = -1;
    size_t matches = 0;
    for (size_t z = 0; z < def_count; ++z) {
      const char *cand = defs[z].name;
      if (strncmp(cand, "ny_fn_", 6) != 0)
        continue;
      cand += 6;
      if (strcmp(cand, fully) == 0) {
        match = (int)z;
        matches++;
        continue;
      }
      bool matched_mod_alias = false;
      const char *last_dot = strrchr(cand, '.');
      if (last_dot && last_dot != cand) {
        const char *seg_start = last_dot;
        while (seg_start > cand && seg_start[-1] != '.')
          --seg_start;
        size_t seg_len = (size_t)(last_dot - seg_start);
        if (seg_len >= 4 && strncmp(seg_start + seg_len - 4, "_mod", 4) == 0) {
          size_t prefix_len = (size_t)(seg_start - cand);
          if (prefix_len >= 1 && prefix_len < 256) {
            char munged[256];
            size_t k = 0;
            if (prefix_len > 1) {
              memcpy(munged, cand, prefix_len - 1);
              k = prefix_len - 1;
            }
            munged[k] = '\0';
            if (strcmp(munged, fully) == 0) {
              match = (int)z;
              matches++;
              matched_mod_alias = true;
            }
          }
        }
      }
      /*
       * Module imports commonly expose a short alias (`str.foo`) for a
       * canonical stdlib function (`core.str.foo`). Resolve that alias
       * only when it names a unique definition in the whole JIT bundle.
       */
      size_t cand_len = strlen(cand);
      size_t fully_len = strlen(fully);
      if (!matched_mod_alias && cand_len > fully_len &&
          cand[cand_len - fully_len - 1] == '.' &&
          strcmp(cand + cand_len - fully_len, fully) == 0) {
        match = (int)z;
        matches++;
      }
      /*
       * Mirror of the above: a caller may carry a doubly module-qualified
       * spelling (`core.str.str.strip`) while the definition pool indexes
       * the short impl-owner spelling (`str.strip`). Resolve when the
       * wanted name ends with '.' + candidate, only on a unique match, so
       * genuinely ambiguous or missing symbols still fail closed.
       */
      if (!matched_mod_alias && fully_len > cand_len &&
          fully[fully_len - cand_len - 1] == '.' &&
          strcmp(fully + fully_len - cand_len, cand) == 0) {
        match = (int)z;
        matches++;
      }
    }
    if (matches == 1 && match >= 0)
      return base + defs[match].off;
  }
  return services && services->resolve_symbol
             ? services->resolve_symbol(services->userdata, name)
             : NULL;
}

#ifndef NYR_NO_EVAL
static bool nyr_native_jit_compile_aarch64_bundle(
    const nyr_func_t *top, const nyr_func_t *funcs, const char *const *names,
    size_t func_count, const ny_native_target_info_t *target,
    const nyr_runtime_services_t *services, nyr_jit_image_t *image, char *err,
    size_t err_len) {
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t *defs =
      nyr_jit_pool_alloc(NY_NATIVE_MAX_DEFS, sizeof(*defs));
  nyr_x64_obj_reloc_t *relocs =
      nyr_jit_pool_alloc(NY_X64_OBJ_MAX_RELOCS, sizeof(*relocs));
  size_t def_count = 0, reloc_count = 0;
  if (!defs || !relocs) {
    nyr_jit_pool_free(defs);
    nyr_jit_pool_free(relocs);
    defs = NULL;
    relocs = NULL;
    nyr_set_error(err, err_len,
                  "native AArch64 JIT definition allocation failed");
    return false;
  }
  if (!nyr_a64_obj_build_bundle(top, funcs, names, func_count, target,
                                "rt_main", false, &code, defs, &def_count,
                                relocs, &reloc_count, err, err_len)) {
    nyr_obj_free(&code);
    nyr_jit_pool_free(defs);
    nyr_jit_pool_free(relocs);
    return false;
  }
  const size_t stub_size = 16;
  size_t data_start = code.len, data_end = code.len;
  bool have_data = false;
  for (size_t i = 0; i < def_count; ++i) {
    if (!memchr(defs[i].name, 0, sizeof(defs[i].name)) ||
        !nyr_jit_range(code.len, defs[i].off, defs[i].size)) {
      nyr_set_error(err, err_len, "native AArch64 JIT: invalid symbol range");
      nyr_obj_free(&code);
      nyr_jit_pool_free(defs);
      nyr_jit_pool_free(relocs);
      return false;
    }
    if (!nyr_native_jit_def_is_data(defs[i].name))
      continue;
    if (!have_data || defs[i].off < data_start)
      data_start = defs[i].off;
    size_t end = defs[i].off + defs[i].size;
    if (!have_data || end > data_end)
      data_end = end;
    have_data = true;
  }
  size_t text_len = have_data ? data_start : code.len;
  nyr_jit_layout_t layout;
  if (!nyr_jit_layout_init(text_len, reloc_count, stub_size,
                           have_data ? data_end - data_start : 0, false,
                           &layout)) {
    nyr_set_error(err, err_len, "native AArch64 JIT: image size overflow");
    nyr_obj_free(&code);
    nyr_jit_pool_free(defs);
    nyr_jit_pool_free(relocs);
    return false;
  }
  for (size_t i = 0; i < reloc_count; ++i) {
    if (!memchr(relocs[i].symbol, 0, sizeof(relocs[i].symbol)) ||
        (relocs[i].type != NY_RELOC_AARCH64_CALL26 &&
         relocs[i].type != NY_RELOC_AARCH64_ADR_PREL_PG_HI21 &&
         relocs[i].type != NY_RELOC_AARCH64_ADD_ABS_LO12_NC) ||
        !nyr_jit_range(text_len, relocs[i].disp_off, 4) ||
        (relocs[i].disp_off & 3)) {
      nyr_set_error(err, err_len, "native AArch64 JIT: invalid relocation");
      nyr_obj_free(&code);
      nyr_jit_pool_free(defs);
      nyr_jit_pool_free(relocs);
      return false;
    }
  }
  size_t used = layout.stub_offset;
  size_t data_len = layout.data_size;
  size_t alloc_size = layout.code_size;
  unsigned char *memory = (unsigned char *)nyr_native_jit_alloc(alloc_size);
  if (!memory) {
    nyr_set_error(err, err_len,
                  "native AArch64 JIT: executable allocation failed");
    nyr_obj_free(&code);
    nyr_jit_pool_free(defs);
    nyr_jit_pool_free(relocs);
    return false;
  }
  memset(memory, 0, alloc_size);
  memcpy(memory, code.data, text_len);

  unsigned char *data_memory = NULL;
  if (data_len > 0) {
    data_memory = (unsigned char *)nyr_native_jit_alloc_data_near(
        memory + alloc_size, data_len);
    if (!data_memory) {
      nyr_set_error(err, err_len,
                    "native AArch64 JIT: data pool allocation failed");
      nyr_obj_free(&code);
      image->memory = memory;
      image->size = alloc_size;
      nyr_jit_image_free(image);
      *image = (nyr_jit_image_t){0};
      nyr_jit_pool_free(defs);
      nyr_jit_pool_free(relocs);
      return false;
    }
    memset(data_memory, 0, data_len);
    memcpy(data_memory, code.data + data_start, data_end - data_start);
    if (services && services->register_mapping)
      services->register_mapping(services->userdata, (uintptr_t)data_memory,
                                 data_len);
    image->data_memory = data_memory;
    image->data_size = data_len;
  }
  nyr_obj_free(&code);
  for (size_t i = 0; i < reloc_count; ++i) {
    void *resolved;
    int index = nyr_x64_obj_def_index(defs, def_count, relocs[i].symbol);
    if (data_memory && nyr_native_jit_def_is_data(relocs[i].symbol)) {
      resolved = index >= 0 && defs[index].off >= data_start &&
                         defs[index].off < data_end
                     ? data_memory + (defs[index].off - data_start)
                     : index >= 0 ? NULL
                     : (services && services->resolve_symbol
                            ? services->resolve_symbol(services->userdata,
                                                       relocs[i].symbol)
                            : NULL);
    } else {
      resolved = nyr_native_jit_symbol(memory, defs, def_count, index,
                                       relocs[i].symbol, services);
    }
    if (!resolved && relocs[i].type == NY_RELOC_AARCH64_CALL26 && index < 0)
      resolved = nyr_jit_missing_call_target(relocs[i].symbol);
    if (!resolved) {
      nyr_set_error(err, err_len, "native AArch64 JIT: unresolved symbol '%s'",
                    relocs[i].symbol);
      image->memory = memory;
      image->size = alloc_size;
      nyr_jit_image_free(image);
      *image = (nyr_jit_image_t){0};
      nyr_jit_pool_free(defs);
      nyr_jit_pool_free(relocs);
      return false;
    }
    unsigned char *branch_target = (unsigned char *)resolved;
    unsigned char *patch = memory + relocs[i].disp_off;
    uint32_t imm;
    if (relocs[i].type == NY_RELOC_AARCH64_ADR_PREL_PG_HI21 ||
        relocs[i].type == NY_RELOC_AARCH64_ADD_ABS_LO12_NC) {
      uint64_t target_addr = (uint64_t)(uintptr_t)resolved + (uint64_t)relocs[i].addend;
      uint32_t insn_word = 0;
      memcpy(&insn_word, patch, sizeof(insn_word));
      if (relocs[i].type == NY_RELOC_AARCH64_ADD_ABS_LO12_NC) {
        insn_word = (insn_word & ~(0xfffu << 10)) |
                    (((uint32_t)target_addr & 0xfffu) << 10);
      } else {
        int64_t pages = (int64_t)(target_addr >> 12) -
                        (int64_t)((uint64_t)(uintptr_t)patch >> 12);
        if (pages < -(int64_t)(1 << 20) || pages >= (int64_t)(1 << 20)) {
          nyr_set_error(err, err_len,
                        "native AArch64 JIT: ADRP relocation for '%s' is out "
                        "of range",
                        relocs[i].symbol);
          image->memory = memory;
          image->size = alloc_size;
          nyr_jit_image_free(image);
          *image = (nyr_jit_image_t){0};
          nyr_jit_pool_free(defs);
          nyr_jit_pool_free(relocs);
          return false;
        }
        uint32_t page_imm = (uint32_t)pages & 0x1fffffu;
        insn_word = (insn_word & 0x9f00001fu) | ((page_imm & 3u) << 29) |
                    (((page_imm >> 2) & 0x7ffffu) << 5);
      }
      memcpy(patch, &insn_word, sizeof(insn_word));
      continue;
    }
    if (index < 0 &&
        !nyr_jit_call26((uintptr_t)resolved, (uintptr_t)patch, &imm)) {
      size_t offset;
      if (!nyr_jit_take_stub(&layout, &used, &offset)) {
        nyr_set_error(err, err_len, "native AArch64 JIT: stub capacity exceeded");
        image->memory = memory;
        image->size = alloc_size;
        nyr_jit_image_free(image);
        *image = (nyr_jit_image_t){0};
        nyr_jit_pool_free(defs);
        nyr_jit_pool_free(relocs);
        return false;
      }
      unsigned char *stub = memory + offset;
      const uint32_t load_x16 = 0x58000050u;
      const uint32_t branch_x16 = 0xd61f0200u;
      uint64_t absolute = (uint64_t)(uintptr_t)resolved;
      memcpy(stub, &load_x16, sizeof(load_x16));
      memcpy(stub + 4, &branch_x16, sizeof(branch_x16));
      memcpy(stub + 8, &absolute, sizeof(absolute));
      branch_target = stub;
    }
    if (!nyr_jit_call26((uintptr_t)branch_target, (uintptr_t)patch, &imm)) {
      nyr_set_error(
          err, err_len,
          "native AArch64 JIT: CALL26 relocation for '%s' is out of range",
          relocs[i].symbol);
      image->memory = memory;
      image->size = alloc_size;
      nyr_jit_image_free(image);
      *image = (nyr_jit_image_t){0};
      nyr_jit_pool_free(defs);
      nyr_jit_pool_free(relocs);
      return false;
    }
    uint32_t insn = 0;
    memcpy(&insn, patch, sizeof(insn));
    insn = (insn & 0xfc000000u) | imm;
    memcpy(patch, &insn, sizeof(insn));
  }
  int entry_index = nyr_x64_obj_def_index(
      defs, def_count, target->symbol_prefix[0] ? "_rt_main" : "rt_main");
  if (entry_index < 0 || defs[entry_index].off >= text_len ||
      !nyr_native_jit_seal(memory, alloc_size)) {
    nyr_set_error(err, err_len,
                  "native AArch64 JIT: executable finalization failed");
    image->memory = memory;
    image->size = alloc_size;
    nyr_jit_image_free(image);
    *image = (nyr_jit_image_t){0};
    nyr_jit_pool_free(defs);
    nyr_jit_pool_free(relocs);
    return false;
  }
  image->memory = memory;
  image->size = alloc_size;
  image->entry = memory + defs[entry_index].off;
  nyr_native_jit_write_perf_map(defs, def_count, memory);
  nyr_native_jit_dump_code_image(defs, def_count, memory, alloc_size);
  nyr_jit_pool_free(defs);
  nyr_jit_pool_free(relocs);
  return true;
}
#endif

/*
 * Compiler-keyed, pointer-free cache. Atomic publication prevents readers
 * from accepting a partial image when fixture processes finish together.
 */
#if !defined(_WIN32) && defined(__x86_64__)
typedef struct {
  uint64_t magic, code_len, def_count, reloc_count, strtab_len, flags,
      diag_meta_hash, diag_len, checksum;
} nyr_jit_cache_header_t;

typedef struct {
  uint32_t name_off;
  uint32_t is_data;
  uint64_t off;
  uint64_t size;
} nyr_jit_cache_def_t;

typedef struct {
  uint32_t sym_off;
  uint32_t type;
  uint64_t disp_off;
} nyr_jit_cache_reloc_t;

#define NYR_JIT_CACHE_MAGIC_V2 UINT64_C(0x4e594a49544f4234)
#define NYR_JIT_CACHE_BEFORE_PARSE UINT64_C(1)
#define NYR_JIT_CACHE_MAX_DIAG (64u * 1024u)
#define NYR_JIT_CACHE_MAX_STRTAB (64u * 1024u * 1024u)

#ifndef NYR_NO_EVAL
typedef struct {
  char *buf;
  size_t len;
  size_t cap;
  uint32_t *slots; /* offset + 1; 0 means empty */
  size_t slot_cap;
  size_t count;
} nyr_jit_strtab_t;

static void nyr_jit_strtab_free(nyr_jit_strtab_t *st) {
  free(st->buf);
  free(st->slots);
  *st = (nyr_jit_strtab_t){0};
}

static bool nyr_jit_strtab_init(nyr_jit_strtab_t *st, size_t expected_unique) {
  *st = (nyr_jit_strtab_t){0};
  size_t scap = 128;
  while (scap < expected_unique * 2u && scap < ((size_t)1 << 28))
    scap <<= 1;
  st->cap = expected_unique > 0 ? expected_unique * 24u : 4096u;
  if (st->cap < 4096u)
    st->cap = 4096u;
  if (st->cap > NYR_JIT_CACHE_MAX_STRTAB)
    st->cap = NYR_JIT_CACHE_MAX_STRTAB;
  st->buf = malloc(st->cap);
  st->slots = calloc(scap, sizeof(*st->slots));
  st->slot_cap = scap;
  return st->buf && st->slots;
}

static inline uint64_t nyr_jit_cstr_hash_len(const char *s, size_t *out_len) {
  uint64_t h = UINT64_C(1469598103934665603);
  const unsigned char *p = (const unsigned char *)s;
  while (*p) {
    h = (h ^ *p++) * UINT64_C(1099511628211);
  }
  *out_len = (size_t)((const char *)p - s);
  return h;
}

static bool nyr_jit_strtab_rehash(nyr_jit_strtab_t *st) {
  size_t new_cap = st->slot_cap << 1;
  if (new_cap < st->slot_cap || new_cap > ((size_t)1 << 29))
    return false;
  uint32_t *ns = calloc(new_cap, sizeof(*ns));
  if (!ns)
    return false;
  size_t mask = new_cap - 1u;
  for (size_t i = 0; i < st->slot_cap; ++i) {
    uint32_t v = st->slots[i];
    if (!v)
      continue;
    size_t dummy = 0;
    uint64_t h = nyr_jit_cstr_hash_len(st->buf + (v - 1u), &dummy);
    size_t k = (size_t)h & mask;
    while (ns[k])
      k = (k + 1u) & mask;
    ns[k] = v;
  }
  free(st->slots);
  st->slots = ns;
  st->slot_cap = new_cap;
  return true;
}

static bool nyr_jit_strtab_intern(nyr_jit_strtab_t *st, const char *s,
                                  uint32_t *out_off) {
  size_t slen = 0;
  uint64_t h = nyr_jit_cstr_hash_len(s, &slen);
  size_t mask = st->slot_cap - 1u;
  size_t k = (size_t)h & mask;
  while (st->slots[k]) {
    uint32_t off = st->slots[k] - 1u;
    if (strcmp(st->buf + off, s) == 0) {
      *out_off = off;
      return true;
    }
    k = (k + 1u) & mask;
  }
  if ((st->count + 1u) * 2u > st->slot_cap) {
    if (!nyr_jit_strtab_rehash(st))
      return false;
    mask = st->slot_cap - 1u;
    k = (size_t)h & mask;
    while (st->slots[k])
      k = (k + 1u) & mask;
  }
  if (slen + 1u > NYR_JIT_CACHE_MAX_STRTAB - st->len)
    return false;
  if (st->len + slen + 1u > st->cap) {
    size_t ncap = st->cap * 2u;
    while (ncap < st->len + slen + 1u)
      ncap *= 2u;
    if (ncap > NYR_JIT_CACHE_MAX_STRTAB)
      ncap = NYR_JIT_CACHE_MAX_STRTAB;
    char *nb = realloc(st->buf, ncap);
    if (!nb)
      return false;
    st->buf = nb;
    st->cap = ncap;
  }
  uint32_t off = (uint32_t)st->len;
  memcpy(st->buf + off, s, slen + 1u);
  st->len += slen + 1u;
  st->slots[k] = off + 1u;
  st->count++;
  *out_off = off;
  return true;
}
#endif

static uint64_t nyr_native_jit_cache_checksum(
    const nyr_obj_buf_t *code, const nyr_jit_cache_def_t *defs,
    size_t def_count, const nyr_jit_cache_reloc_t *relocs, size_t reloc_count,
    const char *strtab, size_t strtab_len, uint64_t flags,
    uint64_t diag_meta_hash, const char *diag_bytes, size_t diag_len) {
  uint64_t h = ny_hash64(code->data, code->len);
  h ^= ny_hash64(defs, def_count * sizeof(*defs));
  h ^= ny_hash64(relocs, reloc_count * sizeof(*relocs));
  if (strtab_len && strtab)
    h ^= ny_hash64(strtab, strtab_len);
  if (diag_len && diag_bytes)
    h ^= ny_hash64(diag_bytes, diag_len);
  h = ny_hash64_u64(h, flags);
  h = ny_hash64_u64(h, diag_meta_hash);
  return ny_hash64_u64(h, (uint64_t)diag_len);
}

#endif

#ifndef NYR_NO_EVAL
static void nyr_native_jit_cache_save(
    const char *path, bool load_before_parse, const nyr_obj_buf_t *code,
    const nyr_x64_obj_symbol_def_t *defs, size_t def_count,
    const nyr_x64_obj_reloc_t *relocs, size_t reloc_count,
    const char *diag_bytes, size_t diag_len, uint64_t diag_meta_hash) {
#if !defined(_WIN32) && defined(__x86_64__)
  if (!path || !*path || !code || !code->len)
    return;
  if (diag_len > NYR_JIT_CACHE_MAX_DIAG || (diag_len > 0 && !diag_bytes)) {
    diag_len = 0;
    diag_bytes = NULL;
    diag_meta_hash = 0;
  }
  nyr_jit_strtab_t strtab = {0};
  nyr_jit_cache_def_t *pdefs = calloc(def_count ? def_count : 1, sizeof(*pdefs));
  nyr_jit_cache_reloc_t *prelocs =
      calloc(reloc_count ? reloc_count : 1, sizeof(*prelocs));
  if (!pdefs || !prelocs || !nyr_jit_strtab_init(&strtab, def_count + 64u)) {
    nyr_jit_strtab_free(&strtab);
    free(pdefs);
    free(prelocs);
    return;
  }
  bool pack_ok = true;
  for (size_t i = 0; i < def_count; ++i) {
    uint32_t off = 0;
    if (!nyr_jit_strtab_intern(&strtab, defs[i].name, &off)) {
      pack_ok = false;
      break;
    }
    pdefs[i].name_off = off;
    pdefs[i].is_data = defs[i].is_data ? 1u : 0u;
    pdefs[i].off = (uint64_t)defs[i].off;
    pdefs[i].size = (uint64_t)defs[i].size;
  }
  for (size_t i = 0; pack_ok && i < reloc_count; ++i) {
    uint32_t off = 0;
    if (!nyr_jit_strtab_intern(&strtab, relocs[i].symbol, &off)) {
      pack_ok = false;
      break;
    }
    prelocs[i].sym_off = off;
    prelocs[i].type = (uint32_t)relocs[i].type;
    prelocs[i].disp_off = (uint64_t)relocs[i].disp_off;
  }
  if (!pack_ok || strtab.len == 0) {
    nyr_jit_strtab_free(&strtab);
    free(pdefs);
    free(prelocs);
    return;
  }
  char object_path[4096], tmp[4096], dir[4096];
  int n = snprintf(object_path, sizeof(object_path), "%s.obj", path);
  if (n <= 0 || (size_t)n >= sizeof(object_path)) {
    nyr_jit_strtab_free(&strtab);
    free(pdefs);
    free(prelocs);
    return;
  }
  snprintf(dir, sizeof(dir), "%s", object_path);
  char *slash = strrchr(dir, '/');
  if (slash) {
    *slash = '\0';
    ny_ensure_dir_recursive(dir);
  }
  n = snprintf(tmp, sizeof(tmp), "%s.tmp.%ld.XXXXXX", object_path,
               (long)getpid());
  if (n <= 0 || (size_t)n >= sizeof(tmp)) {
    nyr_jit_strtab_free(&strtab);
    free(pdefs);
    free(prelocs);
    return;
  }
  int fd = mkstemp(tmp);
  if (fd < 0) {
    nyr_jit_strtab_free(&strtab);
    free(pdefs);
    free(prelocs);
    return;
  }
  FILE *f = fdopen(fd, "wb");
  if (!f) {
    close(fd);
    unlink(tmp);
    nyr_jit_strtab_free(&strtab);
    free(pdefs);
    free(prelocs);
    return;
  }
  uint64_t flags = load_before_parse ? NYR_JIT_CACHE_BEFORE_PARSE : 0;
  nyr_jit_cache_header_t header = {
      NYR_JIT_CACHE_MAGIC_V2,
      code->len,
      def_count,
      reloc_count,
      strtab.len,
      flags,
      diag_meta_hash,
      (uint64_t)diag_len,
      nyr_native_jit_cache_checksum(code, pdefs, def_count, prelocs,
                                    reloc_count, strtab.buf, strtab.len, flags,
                                    diag_meta_hash, diag_bytes, diag_len)};
  bool ok = fwrite(&header, sizeof(header), 1, f) == 1 &&
            fwrite(code->data, 1, code->len, f) == code->len &&
            fwrite(pdefs, sizeof(*pdefs), def_count, f) == def_count &&
            (!reloc_count ||
             fwrite(prelocs, sizeof(*prelocs), reloc_count, f) == reloc_count) &&
            fwrite(strtab.buf, 1, strtab.len, f) == strtab.len &&
            (!diag_len || fwrite(diag_bytes, 1, diag_len, f) == diag_len);
  nyr_jit_strtab_free(&strtab);
  free(pdefs);
  free(prelocs);
  if (fclose(f) != 0)
    ok = false;
  if (!ok || !ny_cache_publish_file(tmp, object_path))
    unlink(tmp);
#else
  (void)path;
  (void)load_before_parse;
  (void)code;
  (void)defs;
  (void)def_count;
  (void)relocs;
  (void)reloc_count;
  (void)diag_bytes;
  (void)diag_len;
  (void)diag_meta_hash;
#endif
}
#endif

/*
 * The same relocation path handles newly encoded and cached code. The
 * serialized image contains symbols and bytes, never process addresses.
 *
 * In-process hot swap of native images (the dynamic linking trick, done by
 * the JIT's own linker). The first image the program runs is recorded: every
 * function and every module state cell (an 8-byte data symbol named after
 * its module, `core.x.y.var` or a root `nyg.var`; literals are `ny_str_*`
 * and `.Lnyarr*`). A reload materializes a freshly compiled image next to
 * the live one (within the +-2 GiB PC32 reach), binds its state cells to
 * the live cells so every value, handle and dict the program holds is kept,
 * then overwrites the entry of every live function with a jump to its new
 * version. Frames already running finish in the old code; the next call
 * runs the new. Module initialisers do not rerun: a module value keeps its
 * live value, and a new state cell refuses the swap (restart to add one).
 */
#if !defined(_WIN32) && defined(__x86_64__)
#ifndef MAP_FIXED_NOREPLACE
#define MAP_FIXED_NOREPLACE 0x100000
#endif
typedef struct {
  char *name;
  uintptr_t addr;
  uintptr_t *entries; /* every entry this function has had, oldest first */
  uint32_t entry_count, entry_cap;
  uint32_t size; /* bytes of the current version */
  bool is_data;
} nyr_hot_sym_t;

static nyr_hot_sym_t *g_nyr_hot_syms;
static size_t g_nyr_hot_cap, g_nyr_hot_count;
static bool g_nyr_hot_linking;
static uintptr_t g_nyr_hot_near;
static char g_nyr_hot_error[512];
/*
 * Text extents of every linked image: a page that also holds the image's
 * writable data must stay writable after a patch.
 */
static struct { uintptr_t start, end; } g_nyr_hot_text[64];
static size_t g_nyr_hot_text_count;

static int nyr_hot_page_prot(uintptr_t page) {
  for (size_t i = 0; i < g_nyr_hot_text_count; ++i)
    if (page >= (g_nyr_hot_text[i].start & ~(uintptr_t)4095u) &&
        page < g_nyr_hot_text[i].end)
      return page + 4096 > g_nyr_hot_text[i].end
                 ? PROT_READ | PROT_WRITE | PROT_EXEC
                 : PROT_READ | PROT_EXEC;
  /*
   * Past every text range: the image's writable data.
   */
  return PROT_READ | PROT_WRITE;
}
static size_t g_nyr_hot_patched;
static size_t g_nyr_hot_added __attribute__((unused));

static bool nyr_hot_recording(void) {
  static _Atomic int off = -1;
  return !ny_env_flag_cached(&off, "NYTRIX_HOT_OFF", false);
}

static bool nyr_hot_is_state(const char *name, size_t size) {
  return size == 8 && strncmp(name, "ny_str_", 7) != 0 && name[0] != '.';
}

static uint64_t nyr_hot_hash(const char *s) {
  uint64_t h = UINT64_C(1469598103934665603);
  for (; *s; ++s)
    h = (h ^ (unsigned char)*s) * UINT64_C(1099511628211);
  return h;
}

static nyr_hot_sym_t *nyr_hot_find(const char *name, bool create) {
  if (create && (g_nyr_hot_count + 1) * 2 > g_nyr_hot_cap) {
    size_t cap = g_nyr_hot_cap ? g_nyr_hot_cap * 2 : 65536;
    nyr_hot_sym_t *grown = calloc(cap, sizeof(*grown));
    if (!grown)
      return NULL;
    for (size_t i = 0; i < g_nyr_hot_cap; ++i) {
      if (!g_nyr_hot_syms[i].name)
        continue;
      size_t k = (size_t)nyr_hot_hash(g_nyr_hot_syms[i].name) & (cap - 1);
      while (grown[k].name)
        k = (k + 1) & (cap - 1);
      grown[k] = g_nyr_hot_syms[i];
    }
    free(g_nyr_hot_syms);
    g_nyr_hot_syms = grown;
    g_nyr_hot_cap = cap;
  }
  if (!g_nyr_hot_cap)
    return NULL;
  size_t k = (size_t)nyr_hot_hash(name) & (g_nyr_hot_cap - 1);
  while (g_nyr_hot_syms[k].name) {
    if (strcmp(g_nyr_hot_syms[k].name, name) == 0)
      return &g_nyr_hot_syms[k];
    k = (k + 1) & (g_nyr_hot_cap - 1);
  }
  if (!create)
    return NULL;
  g_nyr_hot_syms[k].name = strdup(name);
  if (!g_nyr_hot_syms[k].name)
    return NULL;
  ++g_nyr_hot_count;
  return &g_nyr_hot_syms[k];
}

bool nyr_hot_live(void) { return g_nyr_hot_count > 0; }

void nyr_hot_each_function(void (*fn)(const char *name, void *userdata),
                           void *userdata) {
  for (size_t i = 0; i < g_nyr_hot_cap; ++i)
    if (g_nyr_hot_syms[i].name && !g_nyr_hot_syms[i].is_data)
      fn(g_nyr_hot_syms[i].name, userdata);
}

const char *nyr_hot_error(void) { return g_nyr_hot_error; }

size_t nyr_hot_patched(void) { return g_nyr_hot_patched; }

/*
 * The live address of a state cell a reloaded image must share, or NULL.
 */
static void *nyr_hot_state_cell(const char *name, size_t size) {
  if (!g_nyr_hot_linking || !nyr_hot_is_state(name, size))
    return NULL;
  nyr_hot_sym_t *sym = nyr_hot_find(name, false);
  return sym && sym->is_data ? (void *)sym->addr : NULL;
}

/*
 * A mapping within PC32 reach of the live image, so new code reaches the
 * live state cells with the same rip-relative accesses.
 */
static void *nyr_hot_alloc_near(size_t size) {
  uintptr_t live = g_nyr_hot_near;
  size_t step = (size_t)64 << 20;
  for (size_t i = 1; i < 28; ++i) {
    for (int dir = 1; dir >= -1; dir -= 2) {
      uintptr_t want = dir > 0 ? live + step * i : live - step * i - size;
      want &= ~(uintptr_t)0xfff;
      void *p = mmap((void *)want, size, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0);
      if (p == MAP_FAILED)
        continue;
      intptr_t far = (intptr_t)((uintptr_t)p > live ? (uintptr_t)p + size - live
                                                    : live - (uintptr_t)p);
      if (far < ((intptr_t)1 << 31) - ((intptr_t)1 << 26))
        return p;
      munmap(p, size);
    }
  }
  return NULL;
}

static bool nyr_hot_write_jump(uintptr_t from, uintptr_t to) {
  int32_t disp;
  if (!nyr_jit_rel32(to, from + 5, &disp))
    return false;
  uintptr_t page = from & ~(uintptr_t)4095u;
  size_t span = (from + 8 > page + 4096) ? 8192 : 4096;
  if (mprotect((void *)page, span, PROT_READ | PROT_WRITE | PROT_EXEC) != 0)
    return false;
  unsigned char jump[5] = {0xe9};
  memcpy(jump + 1, &disp, 4);
  if ((from & 7u) <= 3u) {
    /*
     * One aligned 8-byte store: a thread entering the function sees the old
     * or the new instruction, never half of each.
     */
    uint64_t *word = (uint64_t *)(from & ~(uintptr_t)7u);
    uint64_t value = __atomic_load_n(word, __ATOMIC_RELAXED);
    memcpy((unsigned char *)&value + (from & 7u), jump, 5);
    __atomic_store_n(word, value, __ATOMIC_RELEASE);
  } else {
    memcpy((void *)from, jump, 5);
  }
  __builtin___clear_cache((char *)from, (char *)from + 5);
  mprotect((void *)page, 4096, nyr_hot_page_prot(page));
  if (span > 4096)
    mprotect((void *)(page + 4096), 4096, nyr_hot_page_prot(page + 4096));
  return true;
}

/*
 * Called once an image is linked: record the program's first image, or
 * check and patch the live one toward a reloaded image.
 */
static bool nyr_hot_after_materialize(const nyr_x64_obj_symbol_def_t *defs,
                                      size_t def_count, unsigned char *memory,
                                      size_t text_size,
                                      unsigned char *data_memory,
                                      size_t data_start) {
  if (g_nyr_hot_text_count < 64 && (g_nyr_hot_linking || !g_nyr_hot_count)) {
    g_nyr_hot_text[g_nyr_hot_text_count].start = (uintptr_t)memory;
    g_nyr_hot_text[g_nyr_hot_text_count].end = (uintptr_t)memory + text_size;
    ++g_nyr_hot_text_count;
    if (getenv("NYTRIX_HOT_TRACE"))
      fprintf(stderr, "[hot] image %p text %zx data %p (%s)\n", (void *)memory,
              text_size, (void *)data_memory,
              g_nyr_hot_linking ? "reload" : "live");
  }
  if (!g_nyr_hot_linking) {
    if (g_nyr_hot_count || !nyr_hot_recording())
      return true;
    for (size_t i = 0; i < def_count; ++i) {
      bool data = defs[i].is_data;
      if (data && !nyr_hot_is_state(defs[i].name, defs[i].size))
        continue;
      nyr_hot_sym_t *sym = nyr_hot_find(defs[i].name, true);
      if (!sym)
        return true;
      sym->is_data = data;
      sym->size = (uint32_t)defs[i].size;
      sym->addr = data ? (uintptr_t)(data_memory + (defs[i].off - data_start))
                       : (uintptr_t)(memory + defs[i].off);
    }
    g_nyr_hot_near = (uintptr_t)memory;
    return true;
  }
  /*
   * A state cell the live program never had would read as zero: its module
   * initialiser has not run. Refuse instead of running on a broken value.
   */
  for (size_t i = 0; i < def_count; ++i) {
    if (!defs[i].is_data || !nyr_hot_is_state(defs[i].name, defs[i].size))
      continue;
    nyr_hot_sym_t *sym = nyr_hot_find(defs[i].name, false);
    if (!sym || !sym->is_data) {
      snprintf(g_nyr_hot_error, sizeof(g_nyr_hot_error),
               "new module state '%s': restart to add a module variable",
               defs[i].name);
      return false;
    }
  }
  size_t patched = 0, added = 0;
  for (size_t i = 0; i < def_count; ++i) {
    if (defs[i].is_data)
      continue;
    if (strcmp(defs[i].name, "main") == 0 ||
        strcmp(defs[i].name, "rt_main") == 0)
      continue;
    uintptr_t now = (uintptr_t)(memory + defs[i].off);
    nyr_hot_sym_t *sym = nyr_hot_find(defs[i].name, true);
    if (!sym)
      continue;
    if (!sym->addr) {
      sym->addr = now;
      sym->size = (uint32_t)defs[i].size;
      ++added;
      continue;
    }
    if (sym->size < 5) {
      /*
       * Too short to hold a jump: callers keep the old body.
       */
      sym->addr = now;
      sym->size = (uint32_t)defs[i].size;
      continue;
    }
    if (sym->entry_count == sym->entry_cap) {
      uint32_t cap = sym->entry_cap ? sym->entry_cap * 2 : 2;
      uintptr_t *grown = realloc(sym->entries, cap * sizeof(*grown));
      if (!grown)
        continue;
      sym->entries = grown;
      sym->entry_cap = cap;
    }
    sym->entries[sym->entry_count++] = sym->addr;
    /*
     * Every earlier version jumps straight to the newest, no chains.
     */
    for (uint32_t k = 0; k < sym->entry_count; ++k)
      patched += nyr_hot_write_jump(sym->entries[k], now) ? 1u : 0u;
    sym->addr = now;
    sym->size = (uint32_t)defs[i].size;
  }
  g_nyr_hot_patched = patched;
  g_nyr_hot_added = added;
  return true;
}

/*
 * Link a compiled image (`path`.obj, as the JIT cache writes it) into the
 * running program. False leaves the program untouched; nyr_hot_error says
 * why. The new image's memory is never released: old frames may still run
 * old code, and old code jumps here.
 */
bool nyr_hot_swap(const char *path,
                  const nyr_runtime_services_t *runtime_services) {
  g_nyr_hot_error[0] = '\0';
  if (!g_nyr_hot_count) {
    snprintf(g_nyr_hot_error, sizeof(g_nyr_hot_error),
             "no live native image to patch");
    return false;
  }
  nyr_jit_image_t image = {0};
  char err[256] = {0};
  g_nyr_hot_linking = true;
  bool ok = nyr_jit_cache_load(path, false, runtime_services, 0, NULL, NULL,
                               &image, err, sizeof(err));
  g_nyr_hot_linking = false;
  if (!ok && !g_nyr_hot_error[0])
    snprintf(g_nyr_hot_error, sizeof(g_nyr_hot_error), "%s",
             err[0] ? err : "could not load the new image");
  return ok;
}
#endif

static bool nyr_native_jit_materialize_x64(
    nyr_obj_buf_t code, nyr_x64_obj_symbol_def_t *defs, size_t def_count,
    nyr_x64_obj_reloc_t *relocs, size_t reloc_count,
    const nyr_runtime_services_t *runtime_services, nyr_jit_image_t *image,
    char *err, size_t err_len) {
  const size_t stub_size = 16;
  size_t data_start = code.len, data_end = code.len;
  bool have_data = false;
  for (size_t i = 0; i < def_count; ++i) {
    if (!memchr(defs[i].name, 0, sizeof(defs[i].name)) ||
        !nyr_jit_range(code.len, defs[i].off, defs[i].size)) {
      nyr_set_error(err, err_len, "native JIT: invalid symbol range");
      goto fail_nir;
    }
    if (!defs[i].is_data)
      continue;
    if (!have_data || defs[i].off < data_start)
      data_start = defs[i].off;
    size_t end = defs[i].off + defs[i].size;
    if (!have_data || end > data_end)
      data_end = end;
    have_data = true;
  }
  size_t text_len = have_data ? data_start : code.len;
  nyr_jit_layout_t layout;
  if (!nyr_jit_layout_init(text_len, reloc_count, stub_size,
                           have_data ? data_end - data_start : 0, true,
                           &layout)) {
    nyr_set_error(err, err_len, "native JIT: image size overflow/PC32 range");
    goto fail_nir;
  }
  for (size_t i = 0; i < reloc_count; ++i) {
    if (!memchr(relocs[i].symbol, 0, sizeof(relocs[i].symbol)) ||
        (relocs[i].type != NY_RELOC_PC32 && relocs[i].type != NY_RELOC_PLT32) ||
        !nyr_jit_range(text_len, relocs[i].disp_off, 4)) {
      nyr_set_error(err, err_len, "native JIT: invalid relocation");
      goto fail_nir;
    }
  }
  size_t used = layout.stub_offset;
  size_t alloc_size = layout.code_size;
  size_t data_len = layout.data_size;
  size_t mapping_size = layout.mapping_size;
  unsigned char *memory =
#if !defined(_WIN32) && defined(__x86_64__)
      g_nyr_hot_linking ? (unsigned char *)nyr_hot_alloc_near(mapping_size) :
#endif
      (unsigned char *)nyr_native_jit_alloc(mapping_size);
  if (!memory) {
    nyr_set_error(err, err_len, "native JIT: executable allocation failed");
    nyr_obj_free(&code);
    goto fail_nir;
  }
  memset(memory, 0x90, alloc_size);
  memcpy(memory, code.data, text_len);
  const char *jit_dump_path = getenv("NY_DUMP_JIT");
  if (jit_dump_path && jit_dump_path[0]) {
    FILE *jit_dump = fopen(jit_dump_path, "wb");
    if (jit_dump) {
      fwrite(memory, 1, text_len, jit_dump);
      fclose(jit_dump);
      fprintf(stderr, "[jit-dump] %zu text bytes -> %s\n", (size_t)text_len,
              jit_dump_path);
    }
  }

  unsigned char *data_memory = NULL;
  if (have_data && data_len > 0) {
    data_memory = memory + alloc_size;
    memset(data_memory, 0, data_len);
    memcpy(data_memory, code.data + data_start, data_end - data_start);
    if (runtime_services && runtime_services->register_mapping)
      runtime_services->register_mapping(runtime_services->userdata,
                                         (uintptr_t)data_memory, data_len);
    image->data_memory = data_memory;
    image->data_size = data_len;
  }
  nyr_obj_free(&code);

  /*
   * Large images repeat a few thousand symbols across tens of thousands of
   * relocations. Resolve each (symbol, call-ness) once and share one far
   * stub per target instead of a linear definition search, a runtime lookup
   * and a /proc/self/maps scan per relocation.
   */
  typedef struct {
    const char *symbol;
    bool plt;
    void *target;
    bool have_stub;
    size_t stub;
  } nyr_jit_reloc_memo_t;
  size_t memo_cap = 64;
  while (memo_cap < reloc_count * 2 && memo_cap < ((size_t)1 << 30))
    memo_cap <<= 1;
  nyr_jit_reloc_memo_t *memo = calloc(memo_cap, sizeof(*memo));
  for (size_t i = 0; i < reloc_count; ++i) {
    void *target_ptr = NULL;
    bool plt = relocs[i].type == NY_RELOC_PLT32;
    nyr_jit_reloc_memo_t *slot = NULL;
    if (memo && relocs[i].symbol[0]) {
      uint64_t h = UINT64_C(1469598103934665603) ^ (uint64_t)plt;
      for (const char *c = relocs[i].symbol; *c; ++c)
        h = (h ^ (unsigned char)*c) * UINT64_C(1099511628211);
      for (size_t k = (size_t)h & (memo_cap - 1);;
           k = (k + 1) & (memo_cap - 1)) {
        if (!memo[k].symbol ||
            (memo[k].plt == plt && strcmp(memo[k].symbol, relocs[i].symbol) == 0)) {
          slot = &memo[k];
          break;
        }
      }
      if (slot->symbol)
        target_ptr = slot->target;
    }
    if (!target_ptr) {
    int def_index = nyr_x64_obj_def_index(defs, def_count, relocs[i].symbol);
    /*
     * A call relocation never targets a data cell. A Ny global named like a
     * C function (`mut dup = ""` beside an extern bound `as "dup"`) shares
     * the symbol; resolve the call to the external function, not the cell.
     */
    if (def_index >= 0 && defs[def_index].is_data &&
        relocs[i].type == NY_RELOC_PLT32) {
      target_ptr = runtime_services && runtime_services->resolve_symbol
                       ? runtime_services->resolve_symbol(runtime_services->userdata,
                                                          relocs[i].symbol)
                       : NULL;
    } else if (data_memory && def_index >= 0 && defs[def_index].is_data) {
      target_ptr = data_memory + (defs[def_index].off - data_start);
#if !defined(_WIN32) && defined(__x86_64__)
      void *live = nyr_hot_state_cell(defs[def_index].name, defs[def_index].size);
      if (live)
        target_ptr = live;
#endif
    } else {
#if !defined(_WIN32) && defined(__x86_64__)
      if (def_index < 0 && g_nyr_hot_linking) {
        nyr_hot_sym_t *live_sym = nyr_hot_find(relocs[i].symbol, false);
        if (live_sym && live_sym->addr)
          target_ptr = (void *)live_sym->addr;
      }
      if (!target_ptr)
#endif
      target_ptr = nyr_native_jit_symbol(memory, defs, def_count, def_index,
                                         relocs[i].symbol, runtime_services);
    }
    if (slot && target_ptr) {
      slot->symbol = relocs[i].symbol;
      slot->plt = plt;
      slot->target = target_ptr;
    }
    }
    if (!target_ptr && relocs[i].type == NY_RELOC_PLT32 &&
        nyr_x64_obj_def_index(defs, def_count, relocs[i].symbol) < 0) {
      target_ptr = nyr_jit_missing_call_target(relocs[i].symbol);
      if (slot && target_ptr) {
        slot->symbol = relocs[i].symbol;
        slot->plt = plt;
        slot->target = target_ptr;
      }
    }
    if (!target_ptr) {
      free(memo);
      nyr_set_error(err, err_len, "native JIT: unresolved symbol '%s'",
                    relocs[i].symbol);
      image->memory = memory;
      image->size = mapping_size;
      nyr_jit_image_free(image);
      goto fail_nir;
    }
    unsigned char *patch_at = memory + relocs[i].disp_off;
    uintptr_t after = (uintptr_t)(patch_at + 4);
    int32_t disp;
    if (!nyr_jit_rel32((uintptr_t)target_ptr, after, &disp) && slot &&
        slot->have_stub &&
        nyr_jit_rel32((uintptr_t)(memory + slot->stub), after, &disp)) {
      memcpy(patch_at, &disp, sizeof(disp));
      continue;
    }
    if (!nyr_jit_rel32((uintptr_t)target_ptr, after, &disp)) {
      if (relocs[i].type == NY_RELOC_PC32 &&
          !nyr_native_jit_target_is_code(target_ptr)) {
        nyr_set_error(err, err_len,
                      "native JIT: PC32 data relocation '%s' out of range",
                      relocs[i].symbol);
        free(memo);
        image->memory = memory;
        image->size = mapping_size;
        nyr_jit_image_free(image);
        goto fail_nir;
      }
      size_t offset;
      if (!nyr_jit_take_stub(&layout, &used, &offset) ||
          !nyr_jit_rel32((uintptr_t)(memory + offset), after, &disp)) {
        nyr_set_error(err, err_len,
                      "native JIT: relocation '%s' out of range",
                      relocs[i].symbol);
        free(memo);
        image->memory = memory;
        image->size = mapping_size;
        nyr_jit_image_free(image);
        goto fail_nir;
      }
      unsigned char *stub = memory + offset;
      stub[0] = 0x48;
      stub[1] = 0xb8;
      uint64_t absolute = (uint64_t)(uintptr_t)target_ptr;
      memcpy(stub + 2, &absolute, sizeof(absolute));
      stub[10] = 0xff;
      stub[11] = 0xe0;
      if (slot) {
        slot->have_stub = true;
        slot->stub = offset;
      }
    }
    memcpy(patch_at, &disp, sizeof(disp));
  }
  free(memo);

  int entry_index = nyr_x64_obj_def_index(defs, def_count, "rt_main");
  /*
   * A hot image may hold part of a program: it has no entry of its own.
   */
  bool partial_ok = false;
#if !defined(_WIN32) && defined(__x86_64__)
  partial_ok = g_nyr_hot_linking && entry_index < 0;
#endif
  if ((!partial_ok && (entry_index < 0 || defs[entry_index].off >= text_len)) ||
      !nyr_native_jit_seal(memory, alloc_size)) {
    nyr_set_error(err, err_len, "native JIT: executable finalization failed");
    image->memory = memory;
    image->size = mapping_size;
    nyr_jit_image_free(image);
    goto fail_nir;
  }
  image->memory = memory;
  image->size = mapping_size;
  image->entry = entry_index >= 0 ? memory + defs[entry_index].off : memory;
#if !defined(_WIN32) && defined(__x86_64__)
  if (!nyr_hot_after_materialize(defs, def_count, memory, alloc_size,
                                 data_memory, data_start)) {
    nyr_set_error(err, err_len, "hot swap: %s", g_nyr_hot_error);
    nyr_jit_image_free(image);
    goto fail_nir;
  }
#endif
  nyr_native_jit_write_perf_map(defs, def_count, memory);
  nyr_native_jit_dump_code_image(defs, def_count, memory, alloc_size);
  nyr_jit_pool_free(defs);
  nyr_jit_pool_free(relocs);
  return true;

fail_nir:
  nyr_obj_free(&code);
  nyr_jit_pool_free(defs);
  nyr_jit_pool_free(relocs);
  *image = (nyr_jit_image_t){0};
  return false;
}

bool nyr_jit_cache_load(const char *path, bool before_parse,
                        const nyr_runtime_services_t *runtime_services,
                        uint64_t expected_diag_meta_hash, char **out_diag,
                        size_t *out_diag_len, nyr_jit_image_t *image, char *err,
                        size_t err_len) {
  if (out_diag)
    *out_diag = NULL;
  if (out_diag_len)
    *out_diag_len = 0;
#if !defined(_WIN32) && defined(__x86_64__)
  if (!path || !image)
    return false;
  *image = (nyr_jit_image_t){0};
  char object_path[4096];
  int n = snprintf(object_path, sizeof(object_path), "%s.obj", path);
  if (n <= 0 || (size_t)n >= sizeof(object_path))
    return false;
  FILE *f = fopen(object_path, "rb");
  if (!f)
    return false;
  nyr_jit_cache_header_t header;
  struct stat st;
  bool valid = fstat(fileno(f), &st) == 0 &&
               fread(&header, sizeof(header), 1, f) == 1 &&
               header.magic == NYR_JIT_CACHE_MAGIC_V2 &&
               (header.flags & ~NYR_JIT_CACHE_BEFORE_PARSE) == 0 &&
               (!before_parse || (header.flags & NYR_JIT_CACHE_BEFORE_PARSE)) &&
               header.code_len > 0 && header.code_len <= 64 * 1024 * 1024 &&
               header.def_count > 0 && header.def_count <= NY_NATIVE_MAX_DEFS &&
               header.reloc_count <= NY_X64_OBJ_MAX_RELOCS &&
               header.strtab_len > 0 &&
               header.strtab_len <= NYR_JIT_CACHE_MAX_STRTAB &&
               header.diag_len <= NYR_JIT_CACHE_MAX_DIAG;
  if (!valid ||
      (uint64_t)st.st_size !=
          sizeof(header) + header.code_len +
              header.def_count * sizeof(nyr_jit_cache_def_t) +
              header.reloc_count * sizeof(nyr_jit_cache_reloc_t) +
              header.strtab_len + header.diag_len) {
    fclose(f);
    return false;
  }
  if (header.diag_len > 0 && header.diag_meta_hash != expected_diag_meta_hash
#if !defined(_WIN32) && defined(__x86_64__)
      && !g_nyr_hot_linking
#endif
  ) {
    fclose(f);
    return false;
  }
  nyr_obj_buf_t code = {0};
  code.len = code.cap = (size_t)header.code_len;
  code.data = malloc(code.len);
  size_t def_count = (size_t)header.def_count;
  size_t reloc_count = (size_t)header.reloc_count;
  size_t strtab_len = (size_t)header.strtab_len;
  size_t diag_len = (size_t)header.diag_len;
  nyr_jit_cache_def_t *pdefs = malloc(def_count * sizeof(*pdefs));
  nyr_jit_cache_reloc_t *prelocs =
      malloc((reloc_count ? reloc_count : 1) * sizeof(*prelocs));
  char *strtab = malloc(strtab_len);
  char *diag = diag_len ? malloc(diag_len + 1u) : NULL;
  valid = code.data && pdefs && prelocs && strtab && (!diag_len || diag) &&
          fread(code.data, 1, code.len, f) == code.len &&
          fread(pdefs, sizeof(*pdefs), def_count, f) == def_count &&
          (!reloc_count ||
           fread(prelocs, sizeof(*prelocs), reloc_count, f) == reloc_count) &&
          fread(strtab, 1, strtab_len, f) == strtab_len &&
          (!diag_len || fread(diag, 1, diag_len, f) == diag_len);
  fclose(f);
  if (diag)
    diag[diag_len] = '\0';
  if (valid)
    valid = strtab[strtab_len - 1u] == '\0' &&
            nyr_native_jit_cache_checksum(
                &code, pdefs, def_count, prelocs, reloc_count, strtab,
                strtab_len, header.flags, header.diag_meta_hash, diag,
                diag_len) == header.checksum;
  nyr_x64_obj_symbol_def_t *defs = NULL;
  nyr_x64_obj_reloc_t *relocs = NULL;
  if (valid) {
    defs = nyr_jit_pool_alloc(def_count, sizeof(*defs));
    relocs = nyr_jit_pool_alloc(reloc_count ? reloc_count : 1, sizeof(*relocs));
    valid = defs && relocs;
  }
  for (size_t i = 0; valid && i < def_count; ++i) {
    uint32_t noff = pdefs[i].name_off;
    if (noff >= strtab_len || pdefs[i].is_data > 1u ||
        pdefs[i].off >= code.len || pdefs[i].size > code.len - pdefs[i].off) {
      valid = false;
      break;
    }
    const char *nm = strtab + noff;
    size_t nlen = strnlen(nm, sizeof(defs[i].name));
    if (nlen >= sizeof(defs[i].name)) {
      valid = false;
      break;
    }
    memset(&defs[i], 0, sizeof(defs[i]));
    memcpy(defs[i].name, nm, nlen + 1u);
    defs[i].off = (size_t)pdefs[i].off;
    defs[i].size = (size_t)pdefs[i].size;
    defs[i].is_data = pdefs[i].is_data != 0;
  }
  for (size_t i = 0; valid && i < reloc_count; ++i) {
    uint32_t soff = prelocs[i].sym_off;
    if (soff >= strtab_len || code.len < 4 ||
        prelocs[i].disp_off > code.len - 4 ||
        (prelocs[i].type != (uint32_t)NY_RELOC_PC32 &&
         prelocs[i].type != (uint32_t)NY_RELOC_PLT32)) {
      valid = false;
      break;
    }
    const char *sym = strtab + soff;
    size_t slen = strnlen(sym, sizeof(relocs[i].symbol));
    if (slen >= sizeof(relocs[i].symbol)) {
      valid = false;
      break;
    }
    memset(&relocs[i], 0, sizeof(relocs[i]));
    memcpy(relocs[i].symbol, sym, slen + 1u);
    relocs[i].disp_off = (size_t)prelocs[i].disp_off;
    relocs[i].type = (int)prelocs[i].type;
  }
  free(pdefs);
  free(prelocs);
  free(strtab);
  if (!valid) {
    nyr_obj_free(&code);
    nyr_jit_pool_free(defs);
    nyr_jit_pool_free(relocs);
    free(diag);
    return false;
  }
  if (!nyr_native_jit_materialize_x64(code, defs, def_count, relocs,
                                      reloc_count, runtime_services, image, err,
                                      err_len)) {
    free(diag);
    return false;
  }
  if (!g_nyr_hot_linking) {
    const char *emit = getenv("NYTRIX_HOT_EMIT");
    if (emit && *emit) {
      /*
       * A hot rebuild child found the image already compiled.
       */
      char target[4200];
      snprintf(target, sizeof(target), "%s.obj", emit);
      bool copied = false;
      FILE *in = fopen(object_path, "rb"), *out = in ? fopen(target, "wb") : NULL;
      if (in && out) {
        char chunk[65536];
        size_t got;
        copied = true;
        while ((got = fread(chunk, 1, sizeof(chunk), in)) > 0)
          copied = copied && fwrite(chunk, 1, got, out) == got;
      }
      if (out && fclose(out) != 0)
        copied = false;
      if (in)
        fclose(in);
      fflush(NULL);
      _exit(copied ? 0 : 1);
    }
    nyr_hot_arm(path);
  }
  if (out_diag && diag && diag_len > 0) {
    *out_diag = diag;
    if (out_diag_len)
      *out_diag_len = diag_len;
  } else {
    free(diag);
  }
  return true;
#else
  (void)path;
  (void)before_parse;
  (void)runtime_services;
  (void)expected_diag_meta_hash;
  (void)image;
  (void)err;
  (void)err_len;
  return false;
#endif
}

bool nyr_jit_cache_object_is_preparse(const char *path) {
#if !defined(_WIN32) && defined(__x86_64__)
  if (!path || !*path)
    return false;
  char object_path[4096];
  int n = snprintf(object_path, sizeof(object_path), "%s.obj", path);
  if (n <= 0 || (size_t)n >= sizeof(object_path))
    return false;
  FILE *f = fopen(object_path, "rb");
  if (!f)
    return false;
  nyr_jit_cache_header_t header;
  bool ok = fread(&header, sizeof(header), 1, f) == 1 &&
            header.magic == NYR_JIT_CACHE_MAGIC_V2 &&
            (header.flags & ~NYR_JIT_CACHE_BEFORE_PARSE) == 0 &&
            (header.flags & NYR_JIT_CACHE_BEFORE_PARSE) != 0;
  fclose(f);
  return ok;
#else
  (void)path;
  return false;
#endif
}

static nyr_abi_t nyr_native_jit_abi(nyr_abi_t abi, const char *triple) {
  /*
   * A live JIT without a target override calls the host C runtime.
   */
#if defined(_WIN32) && (defined(__x86_64__) || defined(_M_X64))
  if (abi == NY_NATIVE_ABI_AUTO && (!triple || !*triple))
    return NY_NATIVE_ABI_WIN64;
#else
  (void)triple;
#endif
  return abi;
}

#ifndef NYR_NO_EVAL
bool nyr_jit_compile(nyr_backend_module_t *module, const ny_options *opt,
                     const char *stencil_cache_path, bool load_before_parse,
                     const char *diag_bytes, size_t diag_len,
                     uint64_t diag_meta_hash, nyr_jit_image_t *image, char *err,
                     size_t err_len) {
  bool profile_phases = nyr_jit_phase_profile();
  nyr_jit_phase_clock_t phase = nyr_jit_phase_begin(profile_phases);
  nyr_obj_buf_t code = {0};
  nyr_x64_obj_symbol_def_t *defs = NULL;
  nyr_x64_obj_reloc_t *relocs = NULL;
  nyr_set_cf_mem2reg_enabled(!opt || opt->native_enable_cf_mem2reg);
  nyr_set_pass_controls(opt ? opt->nyr_disable_pass : NULL,
                        opt ? opt->nyr_stop_after : NULL);
  nyr_set_verify_each_pass(opt && opt->nyr_ir_verify);
  nyr_set_rollback_on_verify_fail(opt && opt->nyr_rollback_on_verify_fail);
  nyr_set_global_inst_cap(opt ? opt->nyr_global_inst_cap : 0);
  nyr_set_pass_growth_factor(opt ? opt->nyr_pass_growth_factor : 0.0);
  nyr_set_track_value(opt ? opt->nyr_track_value : -1);
  ny_dbg_init_from_verbosity(opt ? opt->verbosity : 0);
  nyr_set_tv_seed(opt ? opt->native_tv_seed_trials : 0);
  if (image)
    *image = (nyr_jit_image_t){0};
  if (!module || !module->entry || !opt || !image) {
    nyr_set_error(err, err_len, "native JIT: missing input");
    return false;
  }
  const nyr_target_request_t target_request = nyr_target_request_make(
      opt->native_backend,
      nyr_native_jit_abi(opt->native_abi, opt->host_triple), opt->host_triple,
      opt->opt_size);
  ny_native_target_info_t target;
  if (!nyr_target_info_init(&target, &target_request)) {
    nyr_set_error(err, err_len, "native JIT: backend is disabled");
    return false;
  }
  if ((target.caps & (unsigned)NY_NATIVE_CAP_LIVE_JIT) == 0) {
    nyr_set_error(err, err_len,
                  "native JIT is not available for target '%s'; this "
                  "target supports NYIR text/VM paths only",
                  target.target_name ? target.target_name : "unknown");
    return false;
  }
  nyr_jit_phase_end(profile_phases, "target-setup", &phase);
#if defined(__aarch64__) || defined(_M_ARM64)
  if (target.target != NY_NATIVE_TARGET_AARCH64) {
    nyr_set_error(err, err_len,
                  "native JIT: host AArch64 requires the AArch64 backend");
    return false;
  }
#elif defined(__x86_64__) || defined(_M_X64)
  if (target.target != NY_NATIVE_TARGET_X86_64) {
    nyr_set_error(err, err_len,
                  "native JIT: host x86-64 requires the x86-64 backend");
    return false;
  }
#else
  nyr_set_error(err, err_len,
                "native JIT: this host architecture has no in-memory encoder");
  return false;
#endif

  nyr_func_t *top = module->entry;
  nyr_func_t *funcs = module->functions;
  const char **names = (const char **)module->function_names;
  size_t func_count = module->function_count;
  if ((func_count && (!funcs || !names)) || top->len == 0) {
    nyr_set_error(err, err_len, "native JIT: incomplete NYIR module");
    return false;
  }
  if (opt->dump_funcs) {
    /*
     * Compact compiled-function listing: name, NYIR size, per-fn code bytes
     * once the machine form exists. Names are the qualified module views.
     */
    fprintf(stderr, "compiled functions (%zu):\n", func_count);
    for (size_t fi = 0; fi < func_count; ++fi)
      fprintf(stderr, "  %s  %zu insts\n", names[fi] ? names[fi] : "unknown_fn",
              funcs[fi].len);
    fprintf(stderr, "  rt_main  %zu insts\n", top->len);
  }
  if (opt->callgraph) {
    char callgraph_err[512] = {0};
    ny_dbg_enter_context("callgraph from compiled NYIR");
    const nyr_backend_module_t module_view = {
        .entry = top,
        .functions = funcs,
        .function_names = names,
        .function_count = func_count,
        .runtime_services = module->runtime_services,
    };
    const nyr_callgraph_options_t callgraph_options = {opt->callgraph_json,
                                                       opt->callgraph_depth};
    bool callgraph_ok = nyr_write_callgraph_for_ir(
        &module_view, &callgraph_options, callgraph_err, sizeof(callgraph_err));
    ny_dbg_exit_context("callgraph from compiled NYIR");
    if (!callgraph_ok) {
      nyr_set_error(err, err_len, "native JIT callgraph failed: %s",
                    callgraph_err[0] ? callgraph_err : "unknown error");
      goto fail_nir;
    }
  }
  /*
   * The AArch64 emitter has no parallel mixed-bundle verifier yet.
   */
  if (target.target != NY_NATIVE_TARGET_X86_64) {
    char mach_err[256] = {0};
    nyr_mach_func_t mach = {0};
    if (!nyr_mach_lower_nir(top, &mach, target.caps, mach_err,
                            sizeof(mach_err)) ||
        !nyr_mach_verify(&mach, 0, mach_err, sizeof(mach_err))) {
      if (ny_trace_enabled("NY_TRACE_MACHINE_FAIL")) {
        ny_trace_line("MACHINE_FAIL", "machine form rejected for rt_main: %s",
                      mach_err[0] ? mach_err : "unknown error");
        nyr_mach_dump(&mach, stderr);
      }
      nyr_set_error(err, err_len,
                    "native JIT: machine form gate failed for rt_main: %s",
                    mach_err[0] ? mach_err : "verify");
      nyr_mach_func_free(&mach);
      goto fail_nir;
    }
    if (getenv("NY_DUMP_MACH")) {
      fprintf(stderr, "native JIT machine form for rt_main:\n");
      nyr_mach_dump(&mach, stderr);
    }
    nyr_mach_func_free(&mach);
    for (size_t i = 0; i < func_count; ++i) {
      mach = (nyr_mach_func_t){0};
      ny_dbg_lower_fn(names && names[i] ? names[i] : "unknown_fn");
      ny_dbg_scope_stdlib(names && names[i] && strchr(names[i], '.') != NULL);
      bool lowered = nyr_mach_lower_nir(&funcs[i], &mach, target.caps,
                                        mach_err, sizeof(mach_err));
      /*
       * An unsupported shape may fall back to the NYIR object encoder, but a
       * machine verifier rejection after successful lowering is a compiler
       * bug: fail closed instead of shipping a form the verifier rejected.
       */
      if (lowered && !nyr_mach_verify(&mach, 0, mach_err, sizeof(mach_err))) {
        if (ny_trace_enabled("NY_TRACE_MACHINE_FAIL")) {
          ny_trace_line("MACHINE_FAIL",
                        "machine form verification failed for function "
                        "%zu: %s",
                        i, mach_err[0] ? mach_err : "unknown error");
          nyr_mach_dump(&mach, stderr);
        }
        nyr_set_error(err, err_len,
                      "native JIT: machine form verification failed for "
                      "function %zu: %s",
                      i, mach_err[0] ? mach_err : "verify");
        nyr_mach_func_free(&mach);
        goto fail_nir;
      }
      if (!lowered) {
        if (ny_trace_enabled("NY_TRACE_MACHINE_FAIL")) {
          ny_trace_line("MACHINE_FAIL",
                        "machine form unsupported for function %zu: %s", i,
                        mach_err[0] ? mach_err : "unknown error");
          nyr_mach_dump(&mach, stderr);
        }
        nyr_mach_func_free(&mach);
        mach = (nyr_mach_func_t){0};
      } else if (getenv("NY_DUMP_MACH")) {
        fprintf(stderr, "native JIT machine form for %s:\n",
                names && names[i] ? names[i] : "unknown_fn");
        nyr_mach_dump(&mach, stderr);
      }
      nyr_mach_func_free(&mach);
    }
  }
  nyr_jit_phase_end(profile_phases, "machine-form-precheck", &phase);
  defs = nyr_jit_pool_alloc(NY_NATIVE_MAX_DEFS, sizeof(*defs));
  relocs = nyr_jit_pool_alloc(NY_X64_OBJ_MAX_RELOCS, sizeof(*relocs));
  size_t def_count = 0, reloc_count = 0;
  if (!defs || !relocs) {
    nyr_jit_pool_free(defs);
    nyr_jit_pool_free(relocs);
    nyr_set_error(err, err_len, "native JIT definition allocation failed");
    goto fail_nir;
  }

  if (target.target == NY_NATIVE_TARGET_AARCH64) {
    (void)diag_bytes;
    (void)diag_len;
    (void)diag_meta_hash;
    if (!nyr_native_jit_compile_aarch64_bundle(
            top, funcs, names, func_count, &target, module->runtime_services,
            image, err, err_len))
      goto fail_nir;
    nyr_jit_pool_free(defs);
    nyr_jit_pool_free(relocs);
    return true;
  }

  /*
   * Primary independence path: machine form → bytes. Fall back to the legacy
   * NYIR object encoder only when machine form encode rejects the shape.
   */
  bool used_mir = false;
  /*
   * Tier-0 stencil: const/local shell; also fold pure helper calls.
   * Skip during NYTRIX_HOT_ONLY emits: rt_main is a stub and the stencil
   * shortcut would emit only rt_main while dropping the hot module functions.
   */
  const char *hot_only_jit = getenv("NYTRIX_HOT_ONLY");
  bool skip_stencil_for_hot =
      hot_only_jit && *hot_only_jit && getenv("NYTRIX_HOT_EMIT");
  if (!skip_stencil_for_hot && func_count == 0 &&
      nyr_x64_try_stencil_bundle(top, &target, &code, defs, &def_count, relocs,
                                 &reloc_count, err, err_len)) {
    used_mir = true;
  } else if (!skip_stencil_for_hot && func_count > 0 &&
             nyr_x64_try_stencil_bundle_calls(
                 top, funcs, names, func_count, &target, &code, defs,
                 &def_count, relocs, &reloc_count, err, err_len)) {
    used_mir = true;
  }
  if (!used_mir) {
    /*
     * Primary path: machine form per function with per-function NYIR-object
     * fallback.  A single machine-form incompatibility (for example the
     * i64->f64 CONVERT of an uncolored immediate) must not sink the whole
     * image, so encode each function through the mixed bundle and only
     * reject when even the legacy NYIR writer cannot emit it.
     */
    char mach_err[256] = {0};
    if (nyr_native_x64_build_mixed_bundle(
            top, funcs, names, func_count, &target, "rt_main", false, &code,
            defs, &def_count, relocs, &reloc_count, mach_err,
            sizeof(mach_err))) {
      used_mir = true;
    } else {
      nyr_obj_free(&code);
      code = (nyr_obj_buf_t){0};
      def_count = reloc_count = 0;
      snprintf(mach_err, sizeof(mach_err), "native JIT: mixed bundle failed");
    }
  }
  if (!used_mir &&
      !nyr_x64_obj_build_bundle(top, funcs, names, func_count, &target,
                                "rt_main", false, &code, defs, &def_count,
                                relocs, &reloc_count, err, err_len)) {
    nyr_obj_free(&code);
    goto fail_nir;
  }
  nyr_jit_phase_end(profile_phases, "machine-code-encode-and-bundle", &phase);
  /*
   * A top-level mutable binding can survive optimization as an address
   * symbol even when the early global-registration walk did not see the
   * synthetic binding node.  Give unresolved data relocations a private
   * eight-byte cell; call relocations and named externals still fail normally.
   */
  {
    size_t seen_cap = 128;
    while (seen_cap < def_count * 4u && seen_cap < ((size_t)1 << 24))
      seen_cap <<= 1;
    const char **seen_syms = calloc(seen_cap, sizeof(*seen_syms));
    size_t seen_count = 0;
    size_t seen_mask = seen_cap - 1u;
    for (size_t i = 0; i < reloc_count; ++i) {
      const char *symbol = relocs[i].symbol;
      if (relocs[i].type != NY_RELOC_PC32 || !symbol || !symbol[0] ||
          symbol[0] == '.' || strncmp(symbol, "ny_fn_", 6) == 0)
        continue;
      if (seen_syms) {
        size_t dummy = 0;
        uint64_t h = nyr_jit_cstr_hash_len(symbol, &dummy);
        size_t k = (size_t)h & seen_mask;
        bool already_seen = false;
        while (seen_syms[k]) {
          if (strcmp(seen_syms[k], symbol) == 0) {
            already_seen = true;
            break;
          }
          k = (k + 1u) & seen_mask;
        }
        if (already_seen)
          continue;
        if ((seen_count + 1u) * 2u > seen_cap && seen_cap < ((size_t)1 << 24)) {
          size_t ncap = seen_cap << 1;
          const char **ns = calloc(ncap, sizeof(*ns));
          if (ns) {
            size_t nmask = ncap - 1u;
            for (size_t j = 0; j < seen_cap; ++j) {
              if (!seen_syms[j])
                continue;
              uint64_t jh = nyr_jit_cstr_hash_len(seen_syms[j], &dummy);
              size_t jk = (size_t)jh & nmask;
              while (ns[jk])
                jk = (jk + 1u) & nmask;
              ns[jk] = seen_syms[j];
            }
            free(seen_syms);
            seen_syms = ns;
            seen_cap = ncap;
            seen_mask = nmask;
            k = (size_t)h & seen_mask;
            while (seen_syms[k])
              k = (k + 1u) & seen_mask;
          }
        }
        if (!seen_syms[k]) {
          seen_syms[k] = symbol;
          seen_count++;
        }
      }
      if (ny_native_runtime_abi_decl(symbol) != NULL ||
          nyr_x64_obj_def_index(defs, def_count, symbol) >= 0 ||
          (module->runtime_services && module->runtime_services->resolve_symbol &&
           module->runtime_services->resolve_symbol(
               module->runtime_services->userdata, symbol)))
        continue;
      if (def_count >= NY_NATIVE_MAX_DEFS)
        break;
      while (code.len & 7u)
        if (!nyr_obj_u8(&code, 0))
          break;
      size_t off = code.len;
      if (!nyr_obj_u64(&code, 0))
        break;
      snprintf(defs[def_count].name, sizeof(defs[def_count].name), "%s", symbol);
      defs[def_count].off = off;
      defs[def_count].size = 8;
      defs[def_count].is_data = true;
      ++def_count;
    }
    free(seen_syms);
  }
  for (size_t i = 0; i < def_count; ++i)
    /*
     * The JIT writable pool is narrower than ELF's data classification:
     * floating constants can remain among executable code bytes.
     */
    defs[i].is_data = nyr_native_jit_def_is_data(defs[i].name);
  const char *hot_emit_path = getenv("NYTRIX_HOT_EMIT");
  const char *hot_only_modules = getenv("NYTRIX_HOT_ONLY");
  /*
   * A partial live-reload image is not the program: never cache it.
   */
  bool hot_partial_image = hot_emit_path && *hot_emit_path &&
                           hot_only_modules && *hot_only_modules;
  if (!hot_partial_image)
    nyr_native_jit_cache_save(stencil_cache_path, load_before_parse, &code,
                              defs, def_count, relocs, reloc_count, diag_bytes,
                              diag_len, diag_meta_hash);
#if !defined(_WIN32) && defined(__x86_64__)
  {
    /*
     * A hot rebuild child (backend/lower/hot.c): hand the image to the
     * running program and stop before running anything.
     */
    const char *emit = hot_emit_path;
    if (emit && *emit) {
      /*
       * The live linker binds image functions and 8-byte state cells to the
       * live ones by name and patches the live entries of the functions.
       * Constants the encoder placed among the code (`core.math.PI`) are no
       * functions: give them image-private names so no live constant is
       * patched. A partial image also keeps only the data its code refers
       * to, carries no entry (rt_main), and its lambdas (numbered in build
       * order, which differs from the live build's) get private names too.
       */
      size_t ref_cap = 64;
      while (ref_cap < reloc_count * 2 + 2)
        ref_cap <<= 1;
      const char **refs = calloc(ref_cap, sizeof(*refs));
      size_t renamed = 0, dropped = 0;
      if (refs) {
        for (size_t i = 0; i < reloc_count; ++i) {
          uint64_t h = UINT64_C(1469598103934665603);
          for (const char *c = relocs[i].symbol; *c; ++c)
            h = (h ^ (unsigned char)*c) * UINT64_C(1099511628211);
          size_t k = (size_t)h & (ref_cap - 1);
          while (refs[k] && strcmp(refs[k], relocs[i].symbol) != 0)
            k = (k + 1) & (ref_cap - 1);
          refs[k] = relocs[i].symbol;
        }
        char suffix[32];
        snprintf(suffix, sizeof(suffix), "@hot%ld", (long)getpid());
        size_t kept = 0;
        for (size_t i = 0; i < def_count; ++i) {
          const char *name = defs[i].name;
          bool is_fn = strncmp(name, "ny_fn_", 6) == 0;
          bool lambda = is_fn && strncmp(name + 6, "__ny_lambda_", 12) == 0;
          bool referenced = false;
          {
            uint64_t h = UINT64_C(1469598103934665603);
            for (const char *c = name; *c; ++c)
              h = (h ^ (unsigned char)*c) * UINT64_C(1099511628211);
            size_t k = (size_t)h & (ref_cap - 1);
            while (refs[k] && !referenced) {
              referenced = strcmp(refs[k], name) == 0;
              k = (k + 1) & (ref_cap - 1);
            }
          }
          if (hot_partial_image &&
              (strcmp(name, "rt_main") == 0 || (!is_fn && !referenced))) {
            ++dropped;
            continue;
          }
          bool rename = (!is_fn && !defs[i].is_data &&
                         strcmp(name, "rt_main") != 0) ||
                        (hot_partial_image && lambda);
          if (rename && strlen(name) + strlen(suffix) < sizeof(defs[i].name)) {
            /*
             * Mark: renamed below with the relocations that use it.
             */
            defs[i].name[sizeof(defs[i].name) - 1] = '\1';
            ++renamed;
          }
          if (kept != i)
            defs[kept] = defs[i];
          ++kept;
        }
        def_count = kept;
        /*
         * Reuse the table for the renamed names.
         */
        memset(refs, 0, ref_cap * sizeof(*refs));
        size_t ren_cap = 64;
        while (ren_cap < renamed * 2 + 2)
          ren_cap <<= 1;
        const char **ren = renamed ? calloc(ren_cap, sizeof(*ren)) : NULL;
        for (size_t i = 0; ren && i < def_count; ++i) {
          if (defs[i].name[sizeof(defs[i].name) - 1] != '\1')
            continue;
          uint64_t h = UINT64_C(1469598103934665603);
          for (const char *c = defs[i].name; *c; ++c)
            h = (h ^ (unsigned char)*c) * UINT64_C(1099511628211);
          size_t k = (size_t)h & (ren_cap - 1);
          while (ren[k])
            k = (k + 1) & (ren_cap - 1);
          ren[k] = defs[i].name;
        }
        for (size_t r = 0; ren && r < reloc_count; ++r) {
          uint64_t h = UINT64_C(1469598103934665603);
          for (const char *c = relocs[r].symbol; *c; ++c)
            h = (h ^ (unsigned char)*c) * UINT64_C(1099511628211);
          size_t k = (size_t)h & (ren_cap - 1);
          while (ren[k] && strcmp(ren[k], relocs[r].symbol) != 0)
            k = (k + 1) & (ren_cap - 1);
          if (ren[k] && strlen(relocs[r].symbol) + strlen(suffix) <
                            sizeof(relocs[r].symbol))
            strcat(relocs[r].symbol, suffix);
        }
        for (size_t i = 0; i < def_count; ++i) {
          if (defs[i].name[sizeof(defs[i].name) - 1] != '\1')
            continue;
          defs[i].name[sizeof(defs[i].name) - 1] = '\0';
          if (ren)
            strcat(defs[i].name, suffix);
        }
        free(ren);
        free(refs);
      }
      if (getenv("NYTRIX_HOT_TRACE"))
        fprintf(stderr,
                "[hot] %s image: %zu symbols (%zu private, %zu dropped)\n",
                hot_partial_image ? "partial" : "whole", def_count, renamed,
                dropped);
      nyr_native_jit_cache_save(emit, false, &code, defs, def_count, relocs,
                                reloc_count, diag_bytes, diag_len,
                                diag_meta_hash);
      fflush(NULL);
      _exit(0);
    }
  }
#endif
  nyr_jit_phase_end(profile_phases, "symbol-resolution-and-cache", &phase);
  nyr_jit_phase_clock_t materialize_phase = phase;
  bool materialized = nyr_native_jit_materialize_x64(
      code, defs, def_count, relocs, reloc_count, module->runtime_services,
      image, err, err_len);
#if !defined(_WIN32) && defined(__x86_64__)
  if (materialized)
    nyr_hot_arm(stencil_cache_path);
#endif
  nyr_jit_phase_end(profile_phases, "materialize", &materialize_phase);
  return materialized;

fail_nir:
  nyr_jit_pool_free(defs);
  nyr_jit_pool_free(relocs);
  return false;
}
#endif

static void *nyr_api_jit_resolve_symbol(void *userdata, const char *symbol) {
  (void)userdata;
#ifdef _WIN32
  HMODULE process = GetModuleHandleA(NULL);
  return process && symbol ? (void *)GetProcAddress(process, symbol) : NULL;
#else
  /*
   * JIT code is the user's own program; it may call any process export, as
   * the AOT-linked program could (Brainfuck's generated code calls calloc).
   */
  if (!symbol)
    return NULL;
  void *address = dlsym(RTLD_DEFAULT, symbol);
#ifdef __APPLE__
  /*
   * Mach-O symbol names carry a leading underscore; dlsym() adds its own.
   */
  if (!address && symbol[0] == '_' && symbol[1])
    address = dlsym(RTLD_DEFAULT, symbol + 1);
#endif
  return address;
#endif
}

typedef int64_t (*nyr_entry_fn_t)(void);
#if defined(__clang__)
/*
 * UBSan's function-type check expects compiler metadata before the entry.
 */
__attribute__((no_sanitize("function")))
#elif defined(__GNUC__)
__attribute__((no_sanitize_undefined))
#endif
static int64_t nyr_call_jit_entry(nyr_entry_fn_t entry) { return entry(); }

bool nyr_jit_run(const nyr_func_t *func, int64_t *result, char *err,
                 size_t err_len) {
  if (!func || !result) {
    nyr_set_error(err, err_len, "native JIT requires a function and result");
    return false;
  }
  if (!nyr_verify(func, err, err_len))
    return false;

  nyr_target_t host;
  if (!nyr_host_target(&host, err, err_len))
    return false;
  nyr_target_request_t request = nyr_target_request_make(
      NY_NATIVE_BACKEND_X86_64, nyr_native_jit_abi(NY_NATIVE_ABI_AUTO, NULL),
      host.target, false);
  ny_native_target_info_t target;
  if (!nyr_target_info_init(&target, &request) ||
      target.target != NY_NATIVE_TARGET_X86_64 ||
      !(target.caps & NY_NATIVE_CAP_LIVE_JIT)) {
    nyr_set_error(err, err_len,
                  "native JIT API currently requires a host x86-64 backend");
    return false;
  }

  nyr_func_t copy;
  nyr_func_init(&copy);
  if (!nyr_func_clone(func, &copy, err, err_len))
    return false;

  nyr_obj_buf_t code = {0};
  size_t def_count = 0, reloc_count = 0;
  nyr_x64_obj_symbol_def_t *defs =
      nyr_jit_pool_alloc(NY_NATIVE_MAX_DEFS, sizeof(*defs));
  nyr_x64_obj_reloc_t *relocs =
      nyr_jit_pool_alloc(NY_X64_OBJ_MAX_RELOCS, sizeof(*relocs));
  if (!defs || !relocs) {
    nyr_jit_pool_free(defs);
    nyr_jit_pool_free(relocs);
    nyr_func_destroy(&copy);
    nyr_set_error(err, err_len, "native JIT work allocation failed");
    return false;
  }

  bool built = nyr_x64_obj_build_bundle(
      &copy, NULL, NULL, 0, &target, "rt_main", false, &code, defs, &def_count,
      relocs, &reloc_count, err, err_len);
  nyr_func_destroy(&copy);
  if (!built) {
    nyr_obj_free(&code);
    nyr_jit_pool_free(defs);
    nyr_jit_pool_free(relocs);
    return false;
  }
  for (size_t i = 0; i < def_count; ++i)
    defs[i].is_data = nyr_native_jit_def_is_data(defs[i].name);

  const nyr_runtime_services_t services = {
      .resolve_symbol = nyr_api_jit_resolve_symbol,
  };
  nyr_jit_image_t image = {0};
  if (!nyr_native_jit_materialize_x64(code, defs, def_count, relocs,
                                      reloc_count, &services, &image, err,
                                      err_len))
    return false;
  if (!image.entry) {
    nyr_jit_image_free(&image);
    nyr_set_error(err, err_len, "native JIT produced no entry point");
    return false;
  }

  /*
   * Generated machine code has no compiler-emitted UBSan type descriptor.
   */
  int64_t value =
      nyr_call_jit_entry((__extension__ (nyr_entry_fn_t)image.entry));
  nyr_jit_image_free(&image);
  *result = value;
  if (err && err_len)
    err[0] = '\0';
  return true;
}
