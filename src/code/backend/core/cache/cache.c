/*
 * Compilation cache: keyed storage of compiled artifacts (IR, BC,
 * native objects) with invalidation based on source and flag hashes.
 */
#include "code/backend/core/cache/cache.h"
#include "base/common.h"
#include "base/hash.h"
#include "base/loader.h"
#include "base/time.h"
#include "base/util.h"
#include "code/lang/ny/pipeline/build.h"
#include <errno.h>
#include <llvm-c/Analysis.h>
#include <llvm-c/BitReader.h>
#include <llvm-c/BitWriter.h>
#include <llvm-c/Core.h>
#include <llvm-c/Comdat.h>
#include <llvm-c/DebugInfo.h>
#include <llvm-c/IRReader.h>
#include <llvm-c/Transforms/PassBuilder.h>
#include <llvm/Config/llvm-config.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#ifdef _WIN32
#include "base/dirent.h"
#include <direct.h>
#include <windows.h>
#define mkdir(p, m) _mkdir(p)
#define rmdir _rmdir
#else
#include <dirent.h>
#include <dlfcn.h>
#include <pthread.h>
#include <unistd.h>
#endif

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

uint64_t ny_cache_semantic_fingerprint(const char *source) {
  if (!source)
    return 0;
  return ny_hash64(source, strlen(source));
}

static bool ny_write_text_file_atomic(const char *path, const char *content,
                                      size_t len);
static bool ny_cache_dir_ready(const char *path);

static uint64_t ny_cache_source_tree_fingerprint(const char *path) {
  if (!path || !*path)
    return 0;
  struct stat st;
  if (stat(path, &st) != 0)
    return 0;
  uint64_t h = NY_FNV1A64_OFFSET_BASIS;
  h = ny_fnv1a64_cstr(path, h);
  if (!S_ISDIR(st.st_mode)) {
    FILE *f = fopen(path, "rb");
    if (!f) {
      h = ny_hash64_u64(h, (uint64_t)(unsigned)errno);
      return ny_hash64_u64(h, (uint64_t)st.st_size);
    }
    unsigned char buf[16384];
    for (;;) {
      size_t n = fread(buf, 1, sizeof(buf), f);
      if (n)
        h = ny_fnv1a64(buf, n, h);
      if (n < sizeof(buf)) {
        if (ferror(f))
          h = ny_hash64_u64(h, (uint64_t)(unsigned)(errno ? errno : EIO));
        break;
      }
    }
    fclose(f);
    return h;
  }

  DIR *d = opendir(path);
  if (!d)
    return h;
  uint64_t acc = NY_FNV1A64_OFFSET_BASIS;
  uint64_t count = 0;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0)
      continue;
    char child[PATH_MAX];
    snprintf(child, sizeof(child), "%s/%s", path, ent->d_name);
    struct stat cst;
    if (stat(child, &cst) != 0)
      continue;
    if (!S_ISDIR(cst.st_mode) && !S_ISREG(cst.st_mode))
      continue;
    uint64_t ch = ny_cache_source_tree_fingerprint(child);
    acc ^= ch + 0x9E3779B97F4A7C15ULL + (ch << 6) + (ch >> 2);
    count++;
  }
  closedir(d);
  h = ny_hash64_u64(h, count);
  h = ny_hash64_u64(h, acc);
  return h;
}

uint64_t ny_cache_compiler_source_fingerprint(void) {
  static int cached = 0;
  static uint64_t cached_hash = 0;
  if (cached)
    return cached_hash;
  const char *root = ny_src_root();
  uint64_t h = NY_FNV1A64_OFFSET_BASIS;
  h = ny_fnv1a64_cstr("compiler-source-v1", h);
  h = ny_fnv1a64_cstr(root ? root : "", h);
  if (root && *root) {
    const char *parts[] = {"CMakeLists.txt", "src/base", "src/code",
                           "src/cmd/ny", "src/sema"};
    for (size_t i = 0; i < sizeof(parts) / sizeof(parts[0]); ++i) {
      char path[PATH_MAX];
      snprintf(path, sizeof(path), "%s/%s", root, parts[i]);
      h = ny_hash64_u64(h, ny_cache_source_tree_fingerprint(path));
    }
  }
#ifdef NYTRIX_VERSION_COMMIT
  h = ny_fnv1a64_cstr(NYTRIX_VERSION_COMMIT, h);
#endif
#ifdef NYTRIX_VERSION_DIRTY
  h = ny_hash64_u64(h, (uint64_t)NYTRIX_VERSION_DIRTY);
#endif
#ifdef NYTRIX_BUILD_HASH
  h = ny_fnv1a64_cstr(NYTRIX_BUILD_HASH, h);
#endif
  cached_hash = h ? h : 1;
  cached = 1;
  return cached_hash;
}

static bool ny_write_text_file_atomic(const char *path, const char *content,
                                      size_t len) {
  if (!path || !*path || !content)
    return false;
#ifndef _WIN32
  char tmp_path[PATH_MAX];
  snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%ld.XXXXXX", path,
           (long)getpid());
  int fd = mkstemp(tmp_path);
  if (fd < 0)
    return false;
  FILE *f = fdopen(fd, "wb");
  if (!f) {
    close(fd);
    remove(tmp_path);
    return false;
  }
#else
  char tmp_path[1024];
  snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%lu.0", path,
           (unsigned long)GetCurrentProcessId());
  FILE *f = fopen(tmp_path, "wb");
  if (!f)
    return false;
#endif
  bool wrote = fwrite(content, 1, len, f) == len;
  bool closed = fclose(f) == 0;
  if (!wrote || !closed) {
    remove(tmp_path);
    return false;
  }
  if (!ny_cache_publish_file(tmp_path, path)) {
    remove(tmp_path);
    return false;
  }
  return true;
}

static bool ny_cache_dir_ready(const char *path) {
  if (!path || !*path)
    return false;
  ny_ensure_dir_recursive(path);
  char probe[1024];
  snprintf(probe, sizeof(probe), "%s/.nytrix_cache_probe_%ld", path,
           (long)getpid());
  FILE *f = fopen(probe, "wb");
  if (!f)
    return false;
  bool ok = fclose(f) == 0;
  remove(probe);
  return ok;
}

static bool ny_trace_cache_enabled(void) {
  return ny_env_enabled("NYTRIX_TRACE_CACHE");
}

bool ny_cache_path_is_ir(const char *cache_path) {
  if (!cache_path)
    return false;
  const char *ext = strrchr(cache_path, '.');
  if (!ext)
    return false;
  return strcmp(ext, ".ll") == 0 || strcmp(ext, ".ir") == 0 ||
         strcmp(ext, ".llvm") == 0;
}

static bool ny_jit_cache_use_ir(void) {
  const char *env = ny_env_str_nonempty("NYTRIX_JIT_CACHE_FORMAT");
  if (!env || !*env)
    return false;
  if (strcmp(env, "bc") == 0 || strcmp(env, "bitcode") == 0)
    return false;
  return strcmp(env, "ir") == 0 || strcmp(env, "ll") == 0 ||
         strcmp(env, "text") == 0 || strcmp(env, "llvm") == 0;
}

static char *ny_get_cache_dir(void) {
  static char path[1024];
  const char *root = ny_default_cache_root_dir();
  snprintf(path, sizeof(path), "%s/jit",
           root && *root ? root : ny_get_temp_dir());
  ny_cache_dir_ready(path);
  return path;
}

const char *ny_cache_root_dir(void) { return ny_default_cache_root_dir(); }

static int ny_cache_remove_tree(const char *path) {
  struct stat st;
#ifdef _WIN32
  if (!path || !*path || stat(path, &st) != 0)
#else
  if (!path || !*path || lstat(path, &st) != 0)
#endif
    return 0;
  if (S_ISDIR(st.st_mode)) {
    DIR *d = opendir(path);
    if (!d)
      return -1;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
      if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0)
        continue;
      char child[PATH_MAX];
      snprintf(child, sizeof(child), "%s/%s", path, ent->d_name);
      if (ny_cache_remove_tree(child) != 0) {
        closedir(d);
        return -1;
      }
    }
    closedir(d);
    return rmdir(path);
  }
  return remove(path);
}

static int ny_cache_remove_prefix(const char *dir, const char *prefix) {
  if (!dir || !*dir || !prefix || !*prefix)
    return 0;
  DIR *d = opendir(dir);
  if (!d)
    return 0;
  size_t prefix_len = strlen(prefix);
  int rc = 0;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    if (strncmp(ent->d_name, prefix, prefix_len) != 0)
      continue;
    char child[PATH_MAX];
    snprintf(child, sizeof(child), "%s/%s", dir, ent->d_name);
    if (ny_cache_remove_tree(child) != 0)
      rc = -1;
  }
  closedir(d);
  return rc;
}

int ny_cache_clean(void) {
  int rc = 0;
  const char *root = ny_cache_root_dir();
  if (root && *root && ny_cache_remove_tree(root) != 0)
    rc = -1;

  const char *tmp = ny_get_temp_dir();
  if (tmp && *tmp) {
    if (ny_cache_remove_prefix(tmp, "ny_aot_cache_") != 0)
      rc = -1;
    if (ny_cache_remove_prefix(tmp, "ny_aot_run_") != 0)
      rc = -1;
    if (ny_cache_remove_prefix(tmp, "ny_std_cache_") != 0)
      rc = -1;
  }

  const char *src = ny_cache_root_dir();
  if (src && *src) {
    char tiny[PATH_MAX];
    snprintf(tiny, sizeof(tiny), "%s/tiny-aot", src);
    if (ny_cache_remove_tree(tiny) != 0)
      rc = -1;
  }
  return rc;
}

bool ny_jit_cache_enabled(void) {
  if (!ny_env_enabled_default_on("NYTRIX_JIT_CACHE"))
    return false;
  /*
   * NYTRIX_TEST_CACHE=0 asks for a cold compile, and the explicit
   * NYTRIX_TEST_NO_NATIVE_CACHE=1 switch disables native-image reuse even
   * when the runner did not translate it into NYTRIX_JIT_CACHE=0 first.
   */
  if (!ny_env_enabled_default_on("NYTRIX_TEST_CACHE"))
    return false;
  if (ny_env_enabled("NYTRIX_TEST_NO_NATIVE_CACHE"))
    return false;
  return true;
}

/*
 * Bump when JIT artifact compatibility or cache identity changes.
 */
enum { NY_JIT_CACHE_VERSION = 33 };
/*
 * Bitcode cache entries are invalidated whenever the cache protocol changes.
 * Keep this independent from LLVM_VERSION_STRING: distributions can rebuild
 * the same LLVM patch release with incompatible bitcode producers/readers.
 */
enum { NY_STD_BC_CACHE_VERSION = 17 };

static bool ny_cache_strict_file_id_enabled(void) {
  return ny_env_enabled("NYTRIX_CACHE_STRICT_FILE_ID");
}

static bool ny_std_bc_path_is_generated_build_artifact(const char *path) {
  if (!path || !*path)
    return false;
  const char *root = ny_src_root();
  if (!root || !*root)
    return false;
  char prefix[PATH_MAX];
  int n = snprintf(prefix, sizeof(prefix), "%s/build/", root);
  if (n > 0 && (size_t)n < sizeof(prefix) &&
      strncmp(path, prefix, (size_t)n) == 0)
    return true;
#ifdef _WIN32
  n = snprintf(prefix, sizeof(prefix), "%s\\build\\", root);
  if (n > 0 && (size_t)n < sizeof(prefix) &&
      strncmp(path, prefix, (size_t)n) == 0)
    return true;
#endif
  return false;
}

char *ny_jit_cache_path(const char *source, const char *stdlib_path,
                        unsigned long std_src_hash, int opt_level, int opt_dce,
                        int opt_internalize, bool debug_symbols,
                        unsigned long std_latest_mtime,
                        uint64_t semantic_config_fingerprint) {
  if (!source)
    return NULL;
  char *dir = ny_get_cache_dir();
  if (!dir)
    return NULL;
  ny_ensure_dir_recursive(dir);
  uint64_t src_hash = ny_cache_semantic_fingerprint(source);
  uint64_t std_hash = 0;
  if (stdlib_path) {
    if (std_src_hash) {
      std_hash = std_src_hash;
    } else if (ny_env_enabled("NYTRIX_JIT_CACHE_STRICT_MTIME")) {
      struct stat st;
      if (stat(stdlib_path, &st) == 0) {
        std_hash = (unsigned long)st.st_mtime;
      }
    }
    std_hash ^= ny_cache_semantic_fingerprint(stdlib_path);
    /*
     * The pinned stdlib artifact (core.bc / --std-bc) is linked into the
     * cached module.  Its path alone is not an identity: rebuilding it in
     * place keeps the name while changing which globals it defines, so an
     * entry linked against the previous bytes can leave core data symbols
     * unresolved (observed as a null store at the top of _ny_top_entry).
     * Bind the entry to the artifact's current bytes and timestamp.
     */
    struct stat bc_st;
    if (stat(stdlib_path, &bc_st) == 0) {
      std_hash ^= (uint64_t)bc_st.st_size;
      std_hash ^= (uint64_t)bc_st.st_mtime;
      std_hash ^= ny_stat_mtime_nsec(&bc_st);
    }
  }

  if (std_latest_mtime && ny_env_enabled("NYTRIX_JIT_CACHE_STRICT_MTIME")) {
    std_hash ^= std_latest_mtime;
  }
#ifdef LLVM_VERSION_STRING
  std_hash ^= ny_cache_semantic_fingerprint(LLVM_VERSION_STRING);
#endif
  std_hash ^= ny_cache_semantic_fingerprint(VERSION);
#ifdef NYTRIX_VERSION_COMMIT
  std_hash ^= ny_cache_semantic_fingerprint(NYTRIX_VERSION_COMMIT);
#endif
#ifdef NYTRIX_VERSION_DIRTY
  std_hash ^= (unsigned long)NYTRIX_VERSION_DIRTY;
#endif
  std_hash ^= (unsigned long)opt_level;
  std_hash ^= (unsigned long)opt_dce;
  std_hash ^= (unsigned long)opt_internalize;
  std_hash ^= semantic_config_fingerprint;
  if (debug_symbols)
    std_hash ^= 0xDEADBEEF;
  if (ny_env_enabled("NYTRIX_FAST_MODE"))
    std_hash ^= 0xCAFEBABE;
  if (ny_env_enabled("NYTRIX_FAST_INT_BINOPS"))
    std_hash ^= 0x12345678;
  if (ny_env_enabled("NYTRIX_FAST_FLOAT_BINOPS"))
    std_hash ^= 0x87654321;
  if (ny_env_enabled("NYTRIX_ASSUME_INT"))
    std_hash ^= 0xA5A5A5A5;
  if (ny_env_enabled("NYTRIX_TRACE"))
    std_hash ^= 0x71726163655ULL;
  {
    const char *const envs[] = {"NYTRIX_COMPILER_ASSERTS",
                                "NYTRIX_DEBUG_LOCALS",
                                "NYTRIX_DWARF_VERSION",
                                "NYTRIX_DWARF_SPLIT_INLINING",
                                "NYTRIX_DWARF_PROFILE_INFO",
                                "NYTRIX_HOST_TRIPLE",
                                "NYTRIX_HOST_CFLAGS",
                                "NYTRIX_HOST_LDFLAGS",
                                "NYTRIX_ARM_FLOAT_ABI",
                                "NYTRIX_OWNERSHIP",
                                "NYTRIX_OWNERSHIP_STRICT",
                                NY_CACHE_ENV_CODEGEN_KNOBS
                                NY_CACHE_ENV_LOWERING_KNOBS};
    std_hash ^= (unsigned long)ny_hash_envv(NY_FNV1A64_OFFSET_BASIS, envs,
                                            sizeof(envs) / sizeof(envs[0]));
  }

  uint64_t compiler_hash = 0;
  const char *exe_path = ny_get_executable_path();
  if (exe_path) {
    struct stat st;
    if (stat(exe_path, &st) == 0) {
      uint64_t ch = NY_FNV1A64_OFFSET_BASIS;
      ch = ny_hash64_u64(ch, (uint64_t)st.st_mtime);
      ch = ny_hash64_u64(ch, (uint64_t)st.st_size);
      ch = ny_hash64_u64(ch, ny_stat_mtime_nsec(&st));
#ifdef NYTRIX_VERSION_COMMIT
      ch = ny_hash64_u64(ch,
                         ny_cache_semantic_fingerprint(NYTRIX_VERSION_COMMIT));
#endif
#ifdef NYTRIX_VERSION_DIRTY
      ch = ny_hash64_u64(ch, (uint64_t)NYTRIX_VERSION_DIRTY);
#endif
#ifdef NYTRIX_BUILD_HASH
      ch = ny_hash64_u64(ch, ny_cache_semantic_fingerprint(NYTRIX_BUILD_HASH));
#endif
      compiler_hash = ch;
    }
  }

  std_hash ^= compiler_hash;
  std_hash ^= (uint64_t)NY_JIT_CACHE_VERSION;
  static char path[1024];
  const char *ext = ny_jit_cache_use_ir() ? "ll" : "bc";
  snprintf(path, sizeof(path), "%s/%016llx_%016llx.%s", dir,
           (unsigned long long)src_hash, (unsigned long long)std_hash, ext);
  return strdup(path);
}

char *ny_std_bc_cache_path(const char *stdlib_path, const char *const *uses,
                           size_t use_count, int std_mode, bool debug_symbols,
                           unsigned long std_latest_mtime, const char *argv0) {
  char dir[1024];
  const char *root = ny_default_cache_root_dir();
  snprintf(dir, sizeof(dir), "%s/std",
           root && *root ? root : ny_get_temp_dir());
  ny_cache_dir_ready(dir);

  uint64_t h = NY_FNV1A64_OFFSET_BASIS;
  h = ny_fnv1a64_cstr("std-bc-cache-v8", h);
  h = ny_hash64_u64(h, (uint64_t)(unsigned)std_mode);
  h = ny_hash_cstrv(h, uses, use_count);
  h = ny_fnv1a64_cstr(stdlib_path, h);
  h = ny_hash64_u64(h, (uint64_t)std_latest_mtime);
  uint64_t source_fingerprint = ny_std_source_fingerprint();
  h = ny_hash64_u64(h, source_fingerprint);
  bool strict_file_id = ny_cache_strict_file_id_enabled();
  uint64_t stdlib_mtime = 0;
  uint64_t stdlib_mtime_nsec = 0;
  uint64_t stdlib_ctime = 0;
  uint64_t stdlib_ino = 0;
  uint64_t stdlib_dev = 0;
  uint64_t stdlib_size = 0;
  if (stdlib_path && *stdlib_path &&
      !ny_std_bc_path_is_generated_build_artifact(stdlib_path)) {
    struct stat st;
    if (stat(stdlib_path, &st) == 0) {
      stdlib_mtime = (uint64_t)st.st_mtime;
      stdlib_mtime_nsec = ny_stat_mtime_nsec(&st);
      stdlib_ctime = (uint64_t)st.st_ctime;
      stdlib_ino = (uint64_t)st.st_ino;
      stdlib_dev = (uint64_t)st.st_dev;
      stdlib_size = (uint64_t)st.st_size;
      h = ny_hash64_u64(h, stdlib_mtime);
      h = ny_hash64_u64(h, stdlib_mtime_nsec);
      h = ny_hash64_u64(h, stdlib_size);
      if (strict_file_id) {
        h = ny_hash64_u64(h, stdlib_ctime);
        h = ny_hash64_u64(h, stdlib_ino);
        h = ny_hash64_u64(h, stdlib_dev);
      }
    }
  }
  /*
   * Compiled cache validity follows the compiler that produced it. Reading
   * the entire unbuilt source tree on every invocation costs more than a
   * warm execution; retain that audit as an explicit strict-content mode.
   */
  uint64_t compiler_source_fingerprint =
      ny_env_enabled("NYTRIX_CACHE_STRICT_CONTENT")
          ? ny_cache_compiler_source_fingerprint()
          : 0;
  uint64_t argv0_mtime = 0;
  uint64_t argv0_mtime_nsec = 0;
  uint64_t argv0_ctime = 0;
  uint64_t argv0_size = 0;
  const char *exe_path = ny_get_executable_path();
  const char *compiler_path = exe_path && *exe_path ? exe_path : argv0;
  bool strict_compiler_id =
      ny_env_enabled("NYTRIX_STDBC_CACHE_STRICT_COMPILER");
  if (compiler_path) {
    struct stat st;
    if (stat(compiler_path, &st) == 0) {
      argv0_mtime = (uint64_t)st.st_mtime;
      argv0_mtime_nsec = ny_stat_mtime_nsec(&st);
      argv0_ctime = (uint64_t)st.st_ctime;
      argv0_size = (uint64_t)st.st_size;
    }
  }
#ifdef LLVM_VERSION_STRING
  h = ny_fnv1a64_cstr(LLVM_VERSION_STRING, h);
#endif
  h = ny_fnv1a64_cstr(VERSION, h);
#ifdef NYTRIX_VERSION_COMMIT
  h = ny_fnv1a64_cstr(NYTRIX_VERSION_COMMIT, h);
#endif
#ifdef NYTRIX_VERSION_DIRTY
  h = ny_hash64_u64(h, (uint64_t)NYTRIX_VERSION_DIRTY);
#endif
  if (debug_symbols)
    h = ny_hash64_u64(h, 0xD3B6D3B6ULL);
  if (ny_env_enabled("NYTRIX_TRACE"))
    h = ny_hash64_u64(h, 0x71726163655ULL);
  h = ny_hash64_u64(h, compiler_source_fingerprint);
  h = ny_hash64_u64(h, argv0_mtime);
  h = ny_hash64_u64(h, argv0_mtime_nsec);
  h = ny_hash64_u64(h, argv0_size);
  if (strict_file_id || strict_compiler_id)
    h = ny_hash64_u64(h, argv0_ctime);
#ifdef NYTRIX_BUILD_HASH
  h = ny_hash64_u64(h, ny_cache_semantic_fingerprint(NYTRIX_BUILD_HASH));
#endif
  {
    const char *const envs[] = {"NYTRIX_COMPTIME_FUEL",
                                "NYTRIX_COMPTIME_INTERP_ONLY",
                                "NYTRIX_TEST_MODE",
                                "NYTRIX_ASSUME_INT",
                                "NYTRIX_FAST_INT_BINOPS",
                                "NYTRIX_FAST_FLOAT_BINOPS",
                                "NYTRIX_FAST_MODE",
                                "NYTRIX_HOST_TRIPLE",
                                "NYTRIX_HOST_CFLAGS",
                                "NYTRIX_ARM_FLOAT_ABI",
                                "NYTRIX_COMPILER_ASSERTS",
                                "NYTRIX_DEBUG_LOCALS",
                                "NYTRIX_DWARF_VERSION",
                                "NYTRIX_DWARF_SPLIT_INLINING",
                                "NYTRIX_DWARF_PROFILE_INFO",
                                NY_CACHE_ENV_CODEGEN_KNOBS
                                NY_CACHE_ENV_LOWERING_KNOBS};
    h = ny_hash_envv(h, envs, sizeof(envs) / sizeof(envs[0]));
  }
  h = ny_hash64_u64(h, (uint64_t)NY_STD_BC_CACHE_VERSION);

  char path[1024];
  snprintf(path, sizeof(path), "%s/ny_std_%016llx.bc", dir,
           (unsigned long long)h);
  if (ny_trace_cache_enabled()) {
    fprintf(
        stderr,
        "[cache] std-bc path=%s std_mode=%d uses=%zu std_latest=%lu "
        "fingerprint=%016llx stdlib=%s "
        "stdlib_stat=%llu/%llu/%llu/%llu/%llu/%llu "
        "compiler=%s compiler_source=%016llx compiler_stat=%llu/%llu/%llu/%llu "
        "strict_compiler=%d strict_file_id=%d debug=%d\n",
        path, std_mode, use_count, std_latest_mtime,
        (unsigned long long)source_fingerprint,
        stdlib_path ? stdlib_path : "<null>", (unsigned long long)stdlib_mtime,
        (unsigned long long)stdlib_mtime_nsec, (unsigned long long)stdlib_ctime,
        (unsigned long long)stdlib_ino, (unsigned long long)stdlib_dev,
        (unsigned long long)stdlib_size,
        compiler_path ? compiler_path : "<null>",
        (unsigned long long)compiler_source_fingerprint,
        (unsigned long long)argv0_mtime, (unsigned long long)argv0_mtime_nsec,
        (unsigned long long)argv0_ctime, (unsigned long long)argv0_size,
        strict_compiler_id ? 1 : 0, strict_file_id ? 1 : 0,
        debug_symbols ? 1 : 0);
  }
  return strdup(path);
}

static bool ny_jit_cache_verify_enabled(void) {
  return ny_env_enabled("NYTRIX_JIT_CACHE_VERIFY");
}

static bool ny_cache_artifact_manifest_path(char *out, size_t out_len,
                                            const char *cache_path) {
  if (!out || out_len == 0 || !cache_path || !*cache_path)
    return false;
  int n = snprintf(out, out_len, "%s.manifest", cache_path);
  return n > 0 && (size_t)n < out_len;
}

static void ny_cache_remove_native_sibling(const char *cache_path) {
#ifndef _WIN32
  size_t len = cache_path ? strlen(cache_path) : 0;
  if (len < 4 || strcmp(cache_path + len - 3, ".bc") != 0)
    return;
  char native_path[PATH_MAX + 32];
  int n = snprintf(native_path, sizeof(native_path), "%.*s.so", (int)(len - 3),
                   cache_path);
  if (n > 0 && (size_t)n < sizeof(native_path))
    remove(native_path);
#else
  (void)cache_path;
#endif
}

bool ny_cache_artifact_manifest_valid(const char *cache_path,
                                      const char *source) {
  char path[PATH_MAX + 32];
  if (!ny_cache_artifact_manifest_path(path, sizeof(path), cache_path) ||
      !source)
    return false;
  FILE *in = fopen(path, "rb");
  if (!in)
    return false;
  unsigned long long fingerprint = 0;
  size_t bytes = 0;
  int fields =
      fscanf(in, "nytrix-artifact-manifest-v1 %llx %zu", &fingerprint, &bytes);
  fclose(in);
  /*
   * Do not let a bad sidecar turn into a soft cache hit. Removing both sides
   * makes the next compilation the single recovery path and keeps LLVM/native
   * loaders away from an artifact with unknown provenance.
   */
  if (fields != 2 ||
      (uint64_t)fingerprint != ny_cache_semantic_fingerprint(source) ||
      bytes != strlen(source)) {
    remove(cache_path);
    remove(path);
    /*
     * Native JIT images are derived from bitcode. They must not survive a
     * rejected bitcode manifest, otherwise a repaired sidecar could bless a
     * stale shared object without ever rebuilding it.
     */
    ny_cache_remove_native_sibling(cache_path);
    return false;
  }
  return true;
}

bool ny_cache_artifact_manifest_save(const char *cache_path,
                                     const char *source) {
  char path[PATH_MAX + 32];
  if (!ny_cache_artifact_manifest_path(path, sizeof(path), cache_path) ||
      !source)
    return false;
  char content[128];
  int n = snprintf(content, sizeof(content),
                   "nytrix-artifact-manifest-v1 %016llx %zu\n",
                   (unsigned long long)ny_cache_semantic_fingerprint(source),
                   strlen(source));
  /*
   * Publish after the artifact rename succeeds. A reader that sees an
   * artifact without this sidecar treats it as a miss instead of racing a
   * writer or accepting an entry produced by an older cache protocol.
   */
  return n > 0 && (size_t)n < sizeof(content) &&
         ny_write_text_file_atomic(path, content, (size_t)n);
}

bool ny_jit_cache_load(const char *cache_path, LLVMContextRef ctx,
                       LLVMModuleRef *out_module) {
  if (!cache_path || !ctx || !out_module)
    return false;
  LLVMMemoryBufferRef buf = NULL;
  if (ny_access(cache_path, R_OK) != 0)
    return false;
  if (LLVMCreateMemoryBufferWithContentsOfFile(cache_path, &buf, NULL) != 0) {
    remove(cache_path);
    return false;
  }
  bool parsed = false;
  /*
   * LLVMParseIRInContext ADOPTS the memory buffer unconditionally -- it is
   * released by LLVM on parse FAILURE just as on success. Disposing it here
   * as well was a guaranteed double free ("free(): invalid size") whenever a
   * stale/truncated text-format cache entry failed to parse. The bitcode
   * path (ParseBitcodeInContext2) does NOT take ownership, so its buffer is
   * always ours to dispose.
   */
  bool llvm_owns_buffer = false;
  if (ny_cache_path_is_ir(cache_path)) {
    char *err_msg = NULL;
    parsed = LLVMParseIRInContext(ctx, buf, out_module, &err_msg) == 0 &&
             *out_module != NULL;
    if (err_msg)
      LLVMDisposeMessage(err_msg);
    llvm_owns_buffer = true;
  } else {
    parsed = LLVMParseBitcodeInContext2(ctx, buf, out_module) == 0 &&
             *out_module != NULL;
  }
  if (!llvm_owns_buffer)
    LLVMDisposeMemoryBuffer(buf);
  if (!parsed) {
    remove(cache_path);
    return false;
  }
  if (ny_trace_cache_enabled()) {
    fprintf(stderr, "[cache] jit hit: %s\n", cache_path);
  }
  if (ny_jit_cache_verify_enabled()) {
    char *vmsg = NULL;
    if (LLVMVerifyModule(*out_module, LLVMReturnStatusAction, &vmsg) != 0) {
      if (vmsg)
        LLVMDisposeMessage(vmsg);
      LLVMDisposeModule(*out_module);
      *out_module = NULL;
      remove(cache_path);
      return false;
    }
  }
  return true;
}

bool ny_jit_cache_save(const char *cache_path, LLVMModuleRef module) {
  if (!cache_path || !module)
    return false;
  /*
   * Do not publish a module that LLVM itself cannot verify.  Some FFI-heavy
   * programs can execute through the live JIT despite an ABI-typed call that
   * cannot survive an LLVM bitcode round trip; caching that module turns a
   * working first run into an "Invalid record" failure on the next run.
   */
  char *verify_msg = NULL;
  if (LLVMVerifyModule(module, LLVMReturnStatusAction, &verify_msg) != 0) {
    if (ny_trace_cache_enabled())
      fprintf(stderr, "[cache] refusing invalid LLVM module: %s\n",
              verify_msg ? verify_msg : "verification failed");
    if (verify_msg)
      LLVMDisposeMessage(verify_msg);
    return false;
  }

  if (ny_cache_path_is_ir(cache_path)) {
    char *ir = LLVMPrintModuleToString(module);
    if (!ir)
      return false;
    bool ok = ny_write_text_file_atomic(cache_path, ir, strlen(ir));
    LLVMDisposeMessage(ir);
    return ok;
  }

  char tmp_path[1024];
  pid_t pid = getpid();
  snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%d.0", cache_path, (int)pid);
  bool ok = LLVMWriteBitcodeToFile(module, tmp_path) == 0 &&
            ny_cache_publish_file(tmp_path, cache_path);
  if (!ok)
    remove(tmp_path);
  return ok;
}

#ifndef _WIN32
static bool ny_jit_cache_use_native(void) {
  return ny_env_enabled_default_on("NYTRIX_JIT_NATIVE_CACHE");
}

char *ny_jit_native_cache_path(const char *bc_path) {
  if (!bc_path)
    return NULL;
  size_t len = strlen(bc_path);
  if (len > SIZE_MAX - 4)
    return NULL;
  char *path = malloc(len + 4);
  if (!path)
    return NULL;
  memcpy(path, bc_path, len);
  const char *ext = strrchr(bc_path, '.');
  if (ext) {
    size_t base = (size_t)(ext - bc_path);
    snprintf(path + base, len + 4 - base, ".so");
  } else {
    snprintf(path + len, 4, ".so");
  }
  return path;
}

static void ny_jit_native_load_libs(const char *so_path) {
  char libs_path[1024];
  snprintf(libs_path, sizeof(libs_path), "%s.libs", so_path);
  FILE *f = fopen(libs_path, "r");
  if (!f)
    return;
  extern void *ny_jit_load_library(const char *path);
  char line[256];
  while (fgets(line, sizeof(line), f)) {
    size_t len = strlen(line);
    while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r'))
      line[--len] = '\0';
    if (len > 0)
      ny_jit_load_library(line);
  }
  fclose(f);
}

bool ny_jit_native_cache_load(const char *so_path, void **out_handle,
                              void (**out_entry)(void)) {
  if (!so_path || !out_handle || !out_entry)
    return false;
  if (ny_access(so_path, R_OK) != 0)
    return false;
  dlopen(NULL, RTLD_NOW | RTLD_GLOBAL);
  ny_jit_native_load_libs(so_path);
  /*
   * A cached image may reference symbols supplied by the JIT-linked core
   * module. The early cache path runs before those symbols are available;
   * RTLD_LAZY would accept the image and defer the missing-symbol failure
   * until its first call, bypassing the normal bitcode fallback.
   */
  void *h = dlopen(so_path, RTLD_NOW | RTLD_GLOBAL);
  if (!h) {
    if (ny_env_enabled("NYTRIX_VERBOSE") || ny_env_enabled("NYTRIX_DEBUG"))
      fprintf(stderr, "[cache] native load failed: %s\n", dlerror());
    return false;
  }
  { extern void rt_literal_cache_note_loaded(void); rt_literal_cache_note_loaded(); }
  void (*entry)(void) = __extension__ (void (*)(void))dlsym(h, "_ny_top_entry");
  if (!entry) {
    dlclose(h);
    return false;
  }
  *out_handle = h;
  *out_entry = entry;
  return true;
}

#include "code/backend/mach/emit/llvm/bridge.h"

typedef struct ny_part_codegen_job_t {
  LLVMMemoryBufferRef bitcode;
  size_t part_idx;
  int opt_level;
  int opt_loops;
  const char *opt_pipeline;
  bool run_opt;
  char obj_path[4096];
  bool ok;
} ny_part_codegen_job_t;

static void ny_prune_unused_decls(LLVMModuleRef mod) {
  for (LLVMValueRef fn = LLVMGetFirstFunction(mod); fn;) {
    LLVMValueRef next_fn = LLVMGetNextFunction(fn);
    if (!LLVMGetFirstBasicBlock(fn) && !LLVMGetFirstUse(fn))
      LLVMDeleteFunction(fn);
    fn = next_fn;
  }
  for (LLVMValueRef gv = LLVMGetFirstGlobal(mod); gv;) {
    LLVMValueRef next_gv = LLVMGetNextGlobal(gv);
    if (LLVMIsDeclaration(gv) && !LLVMGetFirstUse(gv))
      LLVMDeleteGlobal(gv);
    gv = next_gv;
  }
}

static void *ny_part_codegen_worker(void *arg) {
  ny_part_codegen_job_t *job = (ny_part_codegen_job_t *)arg;
  job->ok = false;
  LLVMContextRef ctx = LLVMContextCreate();
  if (!ctx)
    return NULL;
  LLVMContextSetDiscardValueNames(ctx, 1);
  LLVMModuleRef mod = NULL;
  LLVMBool parse_err = LLVMParseBitcodeInContext2(ctx, job->bitcode, &mod);
  if (job->bitcode) {
    LLVMDisposeMemoryBuffer(job->bitcode);
    job->bitcode = NULL;
  }
  if (parse_err || !mod) {
    if (mod)
      LLVMDisposeModule(mod);
    LLVMContextDispose(ctx);
    return NULL;
  }

  if (job->part_idx > 0) {
    for (LLVMValueRef gv = LLVMGetFirstGlobal(mod); gv;) {
      LLVMValueRef next_gv = LLVMGetNextGlobal(gv);
      const char *gname = LLVMGetValueName(gv);
      if (gname && strncmp(gname, "llvm.", 5) == 0) {
        LLVMDeleteGlobal(gv);
      } else if (!LLVMIsDeclaration(gv)) {
        LLVMSetInitializer(gv, NULL);
        LLVMSetLinkage(gv, LLVMExternalLinkage);
      }
      gv = next_gv;
    }
  }
  ny_prune_unused_decls(mod);

  if (job->run_opt &&
      (job->opt_level > 0 || (job->opt_pipeline && *job->opt_pipeline))) {
    ny_llvm_optimize_module(mod, job->opt_level, job->opt_loops,
                            job->opt_pipeline);
  }
  job->ok = ny_llvm_emit_object(mod, job->obj_path, job->opt_level);
  LLVMDisposeModule(mod);
  LLVMContextDispose(ctx);
  return NULL;
}

static const char *ny_choose_fast_shared_linker(void) {
#ifdef __APPLE__
  const char *cc = getenv("CC");
  return (cc && *cc) ? cc : "cc";
#else
  if (access("/usr/bin/mold", X_OK) == 0)
    return "/usr/bin/mold";
  if (access("/usr/bin/ld.lld", X_OK) == 0)
    return "/usr/bin/ld.lld";
  return "ld";
#endif
}

typedef struct ny_fn_weight_t {
  size_t idx;
  uint64_t weight;
} ny_fn_weight_t;

static int ny_cmp_fn_weight_desc(const void *a, const void *b) {
  uint64_t wa = ((const ny_fn_weight_t *)a)->weight;
  uint64_t wb = ((const ny_fn_weight_t *)b)->weight;
  if (wa < wb)
    return 1;
  if (wa > wb)
    return -1;
  return 0;
}

/*
 * Keep the original module in one LLVM context. Write each partition with
 * only its own bodies attached, then restore the original block order. The
 * worker contexts never parse or destroy instructions owned by a peer.
 */
typedef struct {
  LLVMValueRef fn;
  size_t first_block;
  unsigned block_count;
} ny_part_body_t;

typedef struct ny_part_group_job_t {
  LLVMMemoryBufferRef bitcode;
  const uint8_t *sub_part_of_fn;
  size_t fn_count;
  size_t part_start;
  size_t part_end;
  ny_part_codegen_job_t *jobs;
  pthread_t *threads;
  const pthread_attr_t *thread_attr;
  size_t leaf_bitcode_bytes;
  bool ok;
} ny_part_group_job_t;

static size_t ny_choose_split_groups(size_t num_parts) {
  int env_groups = ny_env_int("NYTRIX_PARALLEL_CODEGEN_GROUPS", 0);
  size_t groups = 1;
  if (env_groups > 0) {
    groups = (size_t)env_groups;
  } else if (num_parts >= 40) {
    groups = 6;
  } else if (num_parts >= 20) {
    groups = 4;
  } else if (num_parts >= 12) {
    groups = 3;
  } else if (num_parts >= 6) {
    groups = 2;
  }
  if (groups > num_parts / 2)
    groups = num_parts / 2;
  return groups < 1 ? 1 : groups;
}

static void *ny_part_splitter_worker(void *arg) {
  ny_part_group_job_t *grp = (ny_part_group_job_t *)arg;
  grp->ok = false;
  grp->leaf_bitcode_bytes = 0;

  LLVMContextRef ctx = LLVMContextCreate();
  if (!ctx)
    return NULL;
  LLVMContextSetDiscardValueNames(ctx, 1);

  LLVMModuleRef mod = NULL;
  LLVMBool parse_err = LLVMParseBitcodeInContext2(ctx, grp->bitcode, &mod);
  if (grp->bitcode) {
    LLVMDisposeMemoryBuffer(grp->bitcode);
    grp->bitcode = NULL;
  }
  if (parse_err || !mod) {
    if (mod)
      LLVMDisposeModule(mod);
    LLVMContextDispose(ctx);
    return NULL;
  }

  if (grp->part_start > 0) {
    for (LLVMValueRef gv = LLVMGetFirstGlobal(mod); gv;) {
      LLVMValueRef next_gv = LLVMGetNextGlobal(gv);
      const char *gname = LLVMGetValueName(gv);
      if (gname && strncmp(gname, "llvm.", 5) == 0) {
        LLVMDeleteGlobal(gv);
      } else if (!LLVMIsDeclaration(gv)) {
        LLVMSetInitializer(gv, NULL);
        LLVMSetLinkage(gv, LLVMExternalLinkage);
      }
      gv = next_gv;
    }
  }
  ny_prune_unused_decls(mod);

  size_t fn_count = 0;
  size_t block_count = 0;
  for (LLVMValueRef fn = LLVMGetFirstFunction(mod); fn;
       fn = LLVMGetNextFunction(fn)) {
    unsigned count = LLVMCountBasicBlocks(fn);
    if (!count)
      continue;
    fn_count++;
    block_count += count;
  }
  if (fn_count != grp->fn_count) {
    LLVMDisposeModule(mod);
    LLVMContextDispose(ctx);
    return NULL;
  }

  ny_part_body_t *bodies = fn_count ? calloc(fn_count, sizeof(*bodies)) : NULL;
  LLVMBasicBlockRef *blocks =
      block_count ? calloc(block_count, sizeof(*blocks)) : NULL;
  if ((fn_count && !bodies) || (block_count && !blocks)) {
    free(bodies);
    free(blocks);
    LLVMDisposeModule(mod);
    LLVMContextDispose(ctx);
    return NULL;
  }

  size_t index = 0, offset = 0;
  for (LLVMValueRef fn = LLVMGetFirstFunction(mod); fn;
       fn = LLVMGetNextFunction(fn)) {
    unsigned count = LLVMCountBasicBlocks(fn);
    if (!count)
      continue;
    bodies[index++] = (ny_part_body_t){fn, offset, count};
    LLVMGetBasicBlocks(fn, blocks + offset);
    for (unsigned j = 0; j < count; ++j)
      LLVMRemoveBasicBlockFromParent(blocks[offset + j]);
    offset += count;
  }

  size_t spawned = 0;
  bool ok = true;
  for (size_t part = grp->part_start; ok && part < grp->part_end; ++part) {
    for (size_t i = 0; i < fn_count; ++i) {
      if (grp->sub_part_of_fn[i] != part)
        continue;
      ny_part_body_t *body = &bodies[i];
      for (unsigned j = 0; j < body->block_count; ++j)
        LLVMAppendExistingBasicBlock(body->fn, blocks[body->first_block + j]);
    }
    grp->jobs[part].bitcode = LLVMWriteBitcodeToMemoryBuffer(mod);
    if (grp->jobs[part].bitcode)
      grp->leaf_bitcode_bytes += LLVMGetBufferSize(grp->jobs[part].bitcode);
    if (part == 0) {
      for (LLVMValueRef gv = LLVMGetFirstGlobal(mod); gv;) {
        LLVMValueRef next_gv = LLVMGetNextGlobal(gv);
        const char *gname = LLVMGetValueName(gv);
        if (gname && strncmp(gname, "llvm.", 5) == 0) {
          LLVMDeleteGlobal(gv);
        } else if (!LLVMIsDeclaration(gv)) {
          LLVMSetInitializer(gv, NULL);
          LLVMSetLinkage(gv, LLVMExternalLinkage);
        }
        gv = next_gv;
      }
    }
    ok = grp->jobs[part].bitcode &&
         pthread_create(&grp->threads[part], grp->thread_attr,
                        ny_part_codegen_worker, &grp->jobs[part]) == 0;
    if (ok)
      ++spawned;
    for (size_t i = 0; i < fn_count; ++i) {
      if (grp->sub_part_of_fn[i] != part)
        continue;
      ny_part_body_t *body = &bodies[i];
      for (unsigned j = 0; j < body->block_count; ++j)
        LLVMRemoveBasicBlockFromParent(blocks[body->first_block + j]);
    }
  }

  for (size_t i = 0; i < fn_count; ++i) {
    ny_part_body_t *body = &bodies[i];
    for (unsigned j = 0; j < body->block_count; ++j)
      LLVMAppendExistingBasicBlock(body->fn, blocks[body->first_block + j]);
  }
  free(blocks);
  free(bodies);
  LLVMDisposeModule(mod);
  LLVMContextDispose(ctx);

  for (size_t k = 0; k < spawned; ++k) {
    size_t part = grp->part_start + k;
    pthread_join(grp->threads[part], NULL);
    if (!grp->jobs[part].ok)
      ok = false;
  }
  grp->ok = ok;
  return NULL;
}

static bool ny_emit_partitions(LLVMModuleRef mod, const uint8_t *part_of_fn,
                                size_t fn_count, size_t num_parts,
                                ny_part_codegen_job_t *jobs, pthread_t *threads) {
  size_t block_count = 0;
  for (LLVMValueRef fn = LLVMGetFirstFunction(mod); fn;
       fn = LLVMGetNextFunction(fn)) {
    unsigned count = LLVMCountBasicBlocks(fn);
    if (!count)
      continue;
    /*
     * Address-taken blocks must stay attached when writing their users.
     * Special definitions may carry properties invalid on declarations.
     */
    if (LLVMGetLinkage(fn) != LLVMExternalLinkage ||
        LLVMHasPersonalityFn(fn) || LLVMGetComdat(fn) ||
        count > SIZE_MAX - block_count)
      return false;
    for (LLVMUseRef use = LLVMGetFirstUse(fn); use; use = LLVMGetNextUse(use))
      if (LLVMIsABlockAddress(LLVMGetUser(use)))
        return false;
    block_count += count;
  }
  ny_part_body_t *bodies = calloc(fn_count, sizeof(*bodies));
  LLVMBasicBlockRef *blocks = calloc(block_count, sizeof(*blocks));
  if (!bodies || !blocks) {
    free(bodies);
    free(blocks);
    return false;
  }
  size_t index = 0, offset = 0;
  for (LLVMValueRef fn = LLVMGetFirstFunction(mod); fn;
       fn = LLVMGetNextFunction(fn)) {
    unsigned count = LLVMCountBasicBlocks(fn);
    if (!count)
      continue;
    bodies[index++] = (ny_part_body_t){fn, offset, count};
    LLVMGetBasicBlocks(fn, blocks + offset);
    for (unsigned j = 0; j < count; ++j)
      LLVMRemoveBasicBlockFromParent(blocks[offset + j]);
    offset += count;
  }
  /*
   * Non-first partitions drop global initializers right after parsing.
   * Clear the initializers once before serializing those partitions so the
   * bitcode writer does not copy every global payload into each partition.
   */
  typedef struct {
    LLVMValueRef gv;
    LLVMValueRef init;
    LLVMLinkage linkage;
  } ny_part_global_t;
  size_t global_count = 0;
  for (LLVMValueRef gv = LLVMGetFirstGlobal(mod); gv;
       gv = LLVMGetNextGlobal(gv)) {
    const char *gname = LLVMGetValueName(gv);
    if (!LLVMIsDeclaration(gv) && !(gname && strncmp(gname, "llvm.", 5) == 0))
      global_count++;
  }
  ny_part_global_t *saved_globals =
      global_count ? calloc(global_count, sizeof(*saved_globals)) : NULL;
  if (!saved_globals)
    global_count = 0;
  if (global_count) {
    size_t gi = 0;
    for (LLVMValueRef gv = LLVMGetFirstGlobal(mod); gv;
         gv = LLVMGetNextGlobal(gv)) {
      const char *gname = LLVMGetValueName(gv);
      if (LLVMIsDeclaration(gv) ||
          (gname && strncmp(gname, "llvm.", 5) == 0))
        continue;
      saved_globals[gi++] = (ny_part_global_t){
          gv, LLVMGetInitializer(gv), LLVMGetLinkage(gv)};
    }
  }
  /*
   * LLVM's bitcode reader and optimizer recurse deeply on large modules.
   * Default thread stacks follow RLIMIT_STACK, and glibc falls back to
   * 2 MiB when that limit is unlimited, which overflows; size them
   * explicitly.
   */
  pthread_attr_t attr;
  bool have_attr = pthread_attr_init(&attr) == 0;
  if (have_attr)
    (void)pthread_attr_setstacksize(&attr, (size_t)64 << 20);
  bool trace_parts = ny_env_enabled("NYTRIX_TRACE_NYIR_EMIT_TIMING");
  ny_tick_t parts_t0 = trace_parts ? ny_ticks_now() : 0;
  ny_tick_t serial_write_ns = 0;
  size_t total_bitcode_bytes = 0;
  size_t leaf_bitcode_bytes = 0;
  size_t spawned = 0;
  bool ok = true;

  size_t num_groups = ny_choose_split_groups(num_parts);
  ny_part_group_job_t *group_jobs = NULL;
  pthread_t *group_threads = NULL;
  uint8_t *group_of_part = NULL;
  uint8_t **group_sub_parts = NULL;
  size_t spawned_groups = 0;

  if (num_groups > 1) {
    group_jobs = calloc(num_groups, sizeof(*group_jobs));
    group_threads = calloc(num_groups, sizeof(*group_threads));
    group_of_part = calloc(num_parts, sizeof(*group_of_part));
    group_sub_parts = calloc(num_groups, sizeof(*group_sub_parts));
    if (!group_jobs || !group_threads || !group_of_part || !group_sub_parts) {
      free(group_jobs);
      free(group_threads);
      free(group_of_part);
      free(group_sub_parts);
      group_jobs = NULL;
      group_threads = NULL;
      group_of_part = NULL;
      group_sub_parts = NULL;
      num_groups = 1;
    }
  }

  if (num_groups > 1) {
    size_t base = num_parts / num_groups;
    size_t rem = num_parts % num_groups;
    size_t pcur = 0;
    for (size_t g = 0; g < num_groups; ++g) {
      size_t cnt = base + (g < rem ? 1 : 0);
      group_jobs[g].part_start = pcur;
      group_jobs[g].part_end = pcur + cnt;
      group_jobs[g].jobs = jobs;
      group_jobs[g].threads = threads;
      group_jobs[g].thread_attr = have_attr ? &attr : NULL;
      for (size_t p = pcur; p < pcur + cnt; ++p)
        group_of_part[p] = (uint8_t)g;
      pcur += cnt;
    }
    for (size_t i = 0; i < fn_count; ++i)
      group_jobs[group_of_part[part_of_fn[i]]].fn_count++;
    for (size_t g = 0; ok && g < num_groups; ++g) {
      if (group_jobs[g].fn_count) {
        group_sub_parts[g] = calloc(group_jobs[g].fn_count, sizeof(uint8_t));
        if (!group_sub_parts[g])
          ok = false;
        group_jobs[g].sub_part_of_fn = group_sub_parts[g];
      }
    }
    if (ok) {
      size_t *fill = calloc(num_groups, sizeof(*fill));
      if (!fill) {
        ok = false;
      } else {
        for (size_t i = 0; i < fn_count; ++i) {
          uint8_t g = group_of_part[part_of_fn[i]];
          group_sub_parts[g][fill[g]++] = part_of_fn[i];
        }
        free(fill);
      }
    }
    for (size_t g = 0; ok && g < num_groups; ++g) {
      for (size_t i = 0; i < fn_count; ++i) {
        if (group_of_part[part_of_fn[i]] != g)
          continue;
        ny_part_body_t *body = &bodies[i];
        for (unsigned j = 0; j < body->block_count; ++j)
          LLVMAppendExistingBasicBlock(body->fn, blocks[body->first_block + j]);
      }
      ny_tick_t write_t0 = trace_parts ? ny_ticks_now() : 0;
      group_jobs[g].bitcode = LLVMWriteBitcodeToMemoryBuffer(mod);
      if (trace_parts) {
        serial_write_ns += ny_ticks_now() - write_t0;
        if (group_jobs[g].bitcode)
          total_bitcode_bytes += LLVMGetBufferSize(group_jobs[g].bitcode);
      }
      if (g == 0) {
        for (size_t gi = 0; gi < global_count; ++gi) {
          LLVMSetInitializer(saved_globals[gi].gv, NULL);
          LLVMSetLinkage(saved_globals[gi].gv, LLVMExternalLinkage);
        }
      }
      ok = group_jobs[g].bitcode &&
           pthread_create(&group_threads[g], have_attr ? &attr : NULL,
                          ny_part_splitter_worker, &group_jobs[g]) == 0;
      if (ok)
        ++spawned_groups;
      for (size_t i = 0; i < fn_count; ++i) {
        if (group_of_part[part_of_fn[i]] != g)
          continue;
        ny_part_body_t *body = &bodies[i];
        for (unsigned j = 0; j < body->block_count; ++j)
          LLVMRemoveBasicBlockFromParent(blocks[body->first_block + j]);
      }
    }
  } else {
    for (size_t part = 0; ok && part < num_parts; ++part) {
      for (size_t i = 0; i < fn_count; ++i) {
        if (part_of_fn[i] != part)
          continue;
        ny_part_body_t *body = &bodies[i];
        for (unsigned j = 0; j < body->block_count; ++j)
          LLVMAppendExistingBasicBlock(body->fn, blocks[body->first_block + j]);
      }
      ny_tick_t write_t0 = trace_parts ? ny_ticks_now() : 0;
      jobs[part].bitcode = LLVMWriteBitcodeToMemoryBuffer(mod);
      if (trace_parts) {
        serial_write_ns += ny_ticks_now() - write_t0;
        if (jobs[part].bitcode)
          total_bitcode_bytes += LLVMGetBufferSize(jobs[part].bitcode);
      }
      if (part == 0) {
        for (size_t gi = 0; gi < global_count; ++gi) {
          LLVMSetInitializer(saved_globals[gi].gv, NULL);
          LLVMSetLinkage(saved_globals[gi].gv, LLVMExternalLinkage);
        }
      }
      ok = jobs[part].bitcode &&
           pthread_create(&threads[part], have_attr ? &attr : NULL,
                          ny_part_codegen_worker, &jobs[part]) == 0;
      if (ok)
        ++spawned;
      for (size_t i = 0; i < fn_count; ++i) {
        if (part_of_fn[i] != part)
          continue;
        ny_part_body_t *body = &bodies[i];
        for (unsigned j = 0; j < body->block_count; ++j)
          LLVMRemoveBasicBlockFromParent(blocks[body->first_block + j]);
      }
    }
  }
  for (size_t gi = 0; gi < global_count; ++gi) {
    LLVMSetInitializer(saved_globals[gi].gv, saved_globals[gi].init);
    LLVMSetLinkage(saved_globals[gi].gv, saved_globals[gi].linkage);
  }
  free(saved_globals);
  for (size_t i = 0; i < fn_count; ++i) {
    ny_part_body_t *body = &bodies[i];
    for (unsigned j = 0; j < body->block_count; ++j)
      LLVMAppendExistingBasicBlock(body->fn, blocks[body->first_block + j]);
  }
  free(blocks);
  free(bodies);
  for (size_t g = 0; g < spawned_groups; ++g) {
    pthread_join(group_threads[g], NULL);
    leaf_bitcode_bytes += group_jobs[g].leaf_bitcode_bytes;
    if (!group_jobs[g].ok)
      ok = false;
  }
  for (size_t i = 0; i < spawned; ++i) {
    pthread_join(threads[i], NULL);
    if (!jobs[i].ok)
      ok = false;
  }
  if (have_attr)
    pthread_attr_destroy(&attr);
  if (group_jobs) {
    for (size_t g = 0; g < num_groups; ++g) {
      if (group_jobs[g].bitcode)
        LLVMDisposeMemoryBuffer(group_jobs[g].bitcode);
      free(group_sub_parts[g]);
    }
    free(group_sub_parts);
    free(group_of_part);
    free(group_threads);
    free(group_jobs);
  }
  if (trace_parts) {
    ny_tick_t now = ny_ticks_now();
    fprintf(stderr,
            "[parallel-parts] serial_bitcode=%.3f total=%.3f parts=%zu "
            "groups=%zu functions=%zu bitcode_mb=%.1f leaf_bitcode_mb=%.1f\n",
            (double)serial_write_ns / 1000000000.0,
            ny_ticks_delta_sec(parts_t0, now), num_parts, num_groups, fn_count,
            (double)total_bitcode_bytes / (1024.0 * 1024.0),
            (double)leaf_bitcode_bytes / (1024.0 * 1024.0));
  }
  return ok;
}

static bool ny_jit_native_cache_emit_parallel(
    LLVMModuleRef emit_mod, const char *tmp_so, int opt_level, int opt_loops,
    const char *opt_pipeline, bool run_opt_in_partitions, size_t *out_parts,
    char (**out_obj_paths)[4096]) {
  *out_parts = 0;
  *out_obj_paths = NULL;
  if (!ny_env_enabled_default_on("NYTRIX_PARALLEL_CODEGEN"))
    return false;
  if (LLVMGetFirstGlobalAlias(emit_mod) != NULL)
    return false;
  long ncpu = sysconf(_SC_NPROCESSORS_ONLN);
  if (ncpu < 2)
    return false;

  size_t fn_count = 0;
  for (LLVMValueRef f = LLVMGetFirstFunction(emit_mod); f;
       f = LLVMGetNextFunction(f)) {
    if (LLVMGetFirstBasicBlock(f))
      fn_count++;
  }
  if (fn_count < 64)
    return false;

  size_t max_parts = (size_t)ncpu;
  int env_parts = ny_env_int("NYTRIX_PARALLEL_CODEGEN_PARTS", 32);
  if (env_parts < 2)
    env_parts = 2;
  if (env_parts > 64)
    env_parts = 64;
  if (max_parts > (size_t)env_parts)
    max_parts = (size_t)env_parts;
  size_t cap_by_fns = fn_count / 24;
  if (cap_by_fns < 2)
    return false;
  size_t num_parts = max_parts < cap_by_fns ? max_parts : cap_by_fns;

  ny_fn_weight_t *fweights =
      (ny_fn_weight_t *)calloc(fn_count, sizeof(ny_fn_weight_t));
  uint8_t *part_of_fn = (uint8_t *)calloc(fn_count, sizeof(uint8_t));
  uint64_t *part_load = (uint64_t *)calloc(num_parts, sizeof(uint64_t));
  if (!fweights || !part_of_fn || !part_load) {
    free(fweights);
    free(part_of_fn);
    free(part_load);
    return false;
  }
  size_t fi = 0;
  unsigned long anon_id = 0;
  for (LLVMValueRef f = LLVMGetFirstFunction(emit_mod); f;
       f = LLVMGetNextFunction(f)) {
    if (!LLVMGetFirstBasicBlock(f))
      continue;
    uint64_t w = (uint64_t)LLVMCountBasicBlocks(f) + 1;
    fweights[fi].idx = fi;
    fweights[fi].weight = w;
    fi++;
    LLVMLinkage lnk = LLVMGetLinkage(f);
    if (lnk == LLVMInternalLinkage || lnk == LLVMPrivateLinkage) {
      size_t nlen = 0;
      const char *nm = LLVMGetValueName2(f, &nlen);
      if (!nm || nlen == 0) {
        char buf[64];
        snprintf(buf, sizeof(buf), "__ny_pf_%lu", anon_id++);
        LLVMSetValueName2(f, buf, strlen(buf));
      }
      LLVMSetLinkage(f, LLVMExternalLinkage);
      LLVMSetVisibility(f, LLVMHiddenVisibility);
    }
  }
  for (LLVMValueRef gv = LLVMGetFirstGlobal(emit_mod); gv;
       gv = LLVMGetNextGlobal(gv)) {
    size_t nlen = 0;
    const char *nm = LLVMGetValueName2(gv, &nlen);
    if (nm && strncmp(nm, "llvm.", 5) == 0)
      continue;
    LLVMLinkage lnk = LLVMGetLinkage(gv);
    if (lnk == LLVMInternalLinkage || lnk == LLVMPrivateLinkage) {
      if (!nm || nlen == 0) {
        char buf[64];
        snprintf(buf, sizeof(buf), "__ny_pg_%lu", anon_id++);
        LLVMSetValueName2(gv, buf, strlen(buf));
      }
      LLVMSetLinkage(gv, LLVMExternalLinkage);
      LLVMSetVisibility(gv, LLVMHiddenVisibility);
    }
  }

  /*
   * LPT greedy bin-packing: eliminates straggler threads on large functions.
   */
  qsort(fweights, fn_count, sizeof(ny_fn_weight_t), ny_cmp_fn_weight_desc);
  for (size_t i = 0; i < fn_count; i++) {
    size_t best_p = 0;
    uint64_t best_load = part_load[0];
    for (size_t p = 1; p < num_parts; p++) {
      if (part_load[p] < best_load) {
        best_load = part_load[p];
        best_p = p;
      }
    }
    part_of_fn[fweights[i].idx] = (uint8_t)best_p;
    part_load[best_p] += fweights[i].weight;
  }
  free(fweights);
  free(part_load);

  ny_llvm_init_native();
  ny_part_codegen_job_t *jobs =
      (ny_part_codegen_job_t *)calloc(num_parts, sizeof(ny_part_codegen_job_t));
  pthread_t *threads = (pthread_t *)calloc(num_parts, sizeof(pthread_t));
  char(*obj_paths)[4096] = (char(*)[4096])calloc(num_parts, 4096);
  if (!jobs || !threads || !obj_paths) {
    free(part_of_fn);
    free(jobs);
    free(threads);
    free(obj_paths);
    return false;
  }

  for (size_t k = 0; k < num_parts; k++) {
    jobs[k].part_idx = k;
    jobs[k].opt_level = opt_level;
    jobs[k].opt_loops = opt_loops;
    jobs[k].opt_pipeline = opt_pipeline;
    jobs[k].run_opt = run_opt_in_partitions;
    snprintf(jobs[k].obj_path, sizeof(jobs[k].obj_path), "%s.p%zu.o", tmp_so,
             k);
    snprintf(obj_paths[k], 4096, "%s", jobs[k].obj_path);
  }

  bool all_ok = ny_emit_partitions(emit_mod, part_of_fn, fn_count, num_parts,
                                   jobs, threads);
  for (size_t k = 0; k < num_parts; ++k)
    if (jobs[k].bitcode)
      LLVMDisposeMemoryBuffer(jobs[k].bitcode);
  free(part_of_fn);
  free(threads);
  free(jobs);
  if (!all_ok) {
    for (size_t k = 0; k < num_parts; k++)
      remove(obj_paths[k]);
    free(obj_paths);
    return false;
  }
  *out_parts = num_parts;
  *out_obj_paths = obj_paths;
  return true;
}

bool ny_jit_native_cache_save_ex(const char *so_path, LLVMModuleRef module,
                                 int opt_level, int opt_loops,
                                 const char *opt_pipeline,
                                 bool run_opt_in_partitions,
                                 const char *const *link_libs,
                                 size_t link_count) {
  if (!so_path || !module)
    return false;
  const bool trace_save = ny_env_enabled("NYTRIX_TRACE_NYIR_EMIT_TIMING");
  ny_tick_t save_trace_start = trace_save ? ny_ticks_now() : 0;
  ny_tick_t save_trace_prep = save_trace_start;
  ny_tick_t save_trace_parts = 0;
  char obj_path[4096], tmp_so[4096];
  int n = snprintf(tmp_so, sizeof(tmp_so), "%s.tmp.%ld.XXXXXX", so_path,
                   (long)getpid());
  if (n <= 0 || (size_t)n >= sizeof(tmp_so))
    return false;
  int fd = mkstemp(tmp_so);
  if (fd < 0)
    return false;
  close(fd);
  n = snprintf(obj_path, sizeof(obj_path), "%s.o", tmp_so);
  if (n <= 0 || (size_t)n >= sizeof(obj_path)) {
    remove(tmp_so);
    return false;
  }
  bool owns_emit_mod = !run_opt_in_partitions;
  LLVMModuleRef emit_mod = owns_emit_mod ? LLVMCloneModule(module) : module;
  if (!emit_mod) {
    remove(tmp_so);
    return false;
  }
  LLVMStripModuleDebugInfo(emit_mod);
  for (LLVMValueRef f = LLVMGetFirstFunction(emit_mod); f;
       f = LLVMGetNextFunction(f)) {
    if (!LLVMGetFirstBasicBlock(f))
      continue;
    const char *fname = LLVMGetValueName(f);
    if (!fname || strcmp(fname, "_ny_top_entry") == 0 ||
        strcmp(fname, "main") == 0)
      continue;
    if (LLVMGetLinkage(f) == LLVMExternalLinkage)
      LLVMSetLinkage(f, LLVMInternalLinkage);
  }
  {
    LLVMPassBuilderOptionsRef popt = LLVMCreatePassBuilderOptions();
    if (popt) {
      LLVMErrorRef perr = LLVMRunPasses(emit_mod, "globaldce", NULL, popt);
      if (perr)
        LLVMConsumeError(perr);
      LLVMDisposePassBuilderOptions(popt);
    }
  }
  /*
   * Pruned stdlib helpers can leave bodyless `ny_fn_*` declarations referenced
   * by unreachable branches (e.g. type-name checks or terminal helpers). MCJIT
   * tolerates them lazily, whereas dlopen(RTLD_NOW) rejects the whole .so on
   * any undefined symbol. Give remaining bodyless `ny_fn_*` declarations a
   * minimal internal stub so real C/FFI/runtime symbols remain RTLD_NOW-checked.
   */
  for (LLVMValueRef f = LLVMGetFirstFunction(emit_mod); f;
       f = LLVMGetNextFunction(f)) {
    if (LLVMGetFirstBasicBlock(f) || !LLVMGetFirstUse(f))
      continue;
    const char *fname = LLVMGetValueName(f);
    if (!fname || strncmp(fname, "ny_fn_", 6) != 0)
      continue;
    LLVMTypeRef fty = LLVMGlobalGetValueType(f);
    if (!fty || LLVMGetTypeKind(fty) != LLVMFunctionTypeKind)
      continue;
    LLVMSetLinkage(f, LLVMInternalLinkage);
    LLVMBasicBlockRef bb = LLVMAppendBasicBlockInContext(
        LLVMGetModuleContext(emit_mod), f, "entry");
    LLVMBuilderRef b = LLVMCreateBuilderInContext(LLVMGetModuleContext(emit_mod));
    LLVMPositionBuilderAtEnd(b, bb);
    LLVMTypeRef rty = LLVMGetReturnType(fty);
    if (!rty || LLVMGetTypeKind(rty) == LLVMVoidTypeKind)
      LLVMBuildRetVoid(b);
    else
      LLVMBuildRet(b, LLVMConstNull(rty));
    LLVMDisposeBuilder(b);
  }

  size_t num_parts = 0;
  char(*part_objs)[4096] = NULL;
  save_trace_prep = trace_save ? ny_ticks_now() : 0;
  bool parallel_ok = ny_jit_native_cache_emit_parallel(
      emit_mod, tmp_so, opt_level, opt_loops, opt_pipeline,
      run_opt_in_partitions, &num_parts, &part_objs);
  save_trace_parts = trace_save ? ny_ticks_now() : 0;
  if (!parallel_ok) {
    if (run_opt_in_partitions &&
        (opt_level > 0 || (opt_pipeline && *opt_pipeline))) {
      ny_llvm_optimize_module(emit_mod, opt_level, opt_loops, opt_pipeline);
    }
    bool ok = ny_llvm_emit_object(emit_mod, obj_path, opt_level);
    if (owns_emit_mod)
      LLVMDisposeModule(emit_mod);
    if (!ok) {
      remove(obj_path);
      remove(tmp_so);
      return false;
    }
  } else {
    if (owns_emit_mod)
      LLVMDisposeModule(emit_mod);
  }

  const char *linker = ny_choose_fast_shared_linker();
  size_t obj_count = parallel_ok ? num_parts : 1;
  const char **ld_argv =
      (const char **)calloc(obj_count + 8, sizeof(const char *));
  if (!ld_argv) {
    if (parallel_ok) {
      for (size_t k = 0; k < num_parts; k++)
        remove(part_objs[k]);
      free(part_objs);
    } else {
      remove(obj_path);
    }
    remove(tmp_so);
    return false;
  }
  size_t ai = 0;
  ld_argv[ai++] = linker;
  ld_argv[ai++] = "-shared";
#ifdef __APPLE__
  ld_argv[ai++] = "-Wl,-undefined,dynamic_lookup";
#else
  ld_argv[ai++] = "--allow-shlib-undefined";
#endif
  ld_argv[ai++] = "-o";
  ld_argv[ai++] = tmp_so;
  if (parallel_ok) {
    for (size_t k = 0; k < num_parts; k++)
      ld_argv[ai++] = part_objs[k];
  } else {
    ld_argv[ai++] = obj_path;
  }
  ld_argv[ai] = NULL;

  int rc = ny_exec_spawn(ld_argv);
  free(ld_argv);
  if (parallel_ok) {
    for (size_t k = 0; k < num_parts; k++)
      remove(part_objs[k]);
    free(part_objs);
  } else {
    remove(obj_path);
  }
  if (rc != 0) {
    remove(tmp_so);
    return false;
  }
  if (!ny_cache_publish_file(tmp_so, so_path)) {
    remove(tmp_so);
    return false;
  }
  if (link_libs && link_count > 0) {
    char libs_path[1024];
    snprintf(libs_path, sizeof(libs_path), "%s.libs", so_path);
    char temporary[1080];
    snprintf(temporary, sizeof(temporary), "%s.tmp.%ld.0", libs_path,
             (long)getpid());
    FILE *f = fopen(temporary, "w");
    if (f) {
      for (size_t i = 0; i < link_count; i++) {
        if (link_libs[i])
          fprintf(f, "%s\n", link_libs[i]);
      }
      bool wrote = !ferror(f);
      if (fclose(f) != 0)
        wrote = false;
      if (!wrote || !ny_cache_publish_file(temporary, libs_path))
        remove(temporary);
    }
  }
  if (trace_save) {
    ny_tick_t now = ny_ticks_now();
    fprintf(stderr,
            "[parallel-emit-timing] prep=%.3f parts=%.3f link=%.3f "
            "total=%.3f parts_count=%zu parallel=%d\n",
            ny_ticks_delta_sec(save_trace_start, save_trace_prep),
            ny_ticks_delta_sec(save_trace_prep, save_trace_parts),
            ny_ticks_delta_sec(save_trace_parts, now),
            ny_ticks_delta_sec(save_trace_start, now), num_parts,
            parallel_ok ? 1 : 0);
  }
  return true;
}

bool ny_jit_native_cache_save(const char *so_path, LLVMModuleRef module,
                              int opt_level, const char *const *link_libs,
                              size_t link_count) {
  return ny_jit_native_cache_save_ex(so_path, module, opt_level, 0, NULL, false,
                                     link_libs, link_count);
}

bool ny_jit_native_cache_enabled(void) { return ny_jit_cache_use_native(); }

/*
 * Stencil-native cache: persist raw JIT code as a minimal ELF .so
 * using objcopy (binary→.o) + ld -shared, same pattern as the LLVM
 * native cache but without any LLVM dependency.
 */
char *ny_jit_stencil_cache_path(const char *source, int opt_level,
                                const char *backend, const char *tier,
                                uint64_t config_fingerprint) {
  if (!source || !*source)
    return NULL;
  uint64_t key = ny_hash64(source, strlen(source));
  key = ny_fnv1a64_cstr("ny-stencil-cache-v6", key);
  key = ny_hash64_u64(key, (uint64_t)(unsigned)opt_level);
  key = ny_fnv1a64_cstr(backend && *backend ? backend : "unknown", key);
  key = ny_fnv1a64_cstr(tier && *tier ? tier : "auto", key);
  key = ny_hash64_u64(key, config_fingerprint);
  /*
   * Code-generation controls grow over time. Bind all Nytrix settings,
   * excluding process-specific tool routing and nonsemantic test plumbing.
   */
  extern char **environ;
  uint64_t env_hash = 0, env_count = 0;
  for (char **item = environ; item && *item; ++item) {
    const char *value = *item;
    if (strncmp(value, "NYTRIX_", 7) != 0 ||
        (strncmp(value, "NYTRIX_TEST_", 12) == 0 &&
         strncmp(value, "NYTRIX_TEST_MODE=", 17) != 0) ||
        strncmp(value, "NYTRIX_MAKE_", 12) == 0 ||
        strncmp(value, "NYTRIX_NY_FULL_BIN=",
                sizeof("NYTRIX_NY_FULL_BIN=") - 1) == 0 ||
        strncmp(value, "NYTRIX_TRACE_CACHE=",
                sizeof("NYTRIX_TRACE_CACHE=") - 1) == 0 ||
        strncmp(value, "NYTRIX_TRACE_CACHE_TIMING=",
                sizeof("NYTRIX_TRACE_CACHE_TIMING=") - 1) == 0)
      continue;
    env_hash ^= ny_hash64(value, strlen(value));
    ++env_count;
  }
  key = ny_hash64_u64(key, env_hash);
  key = ny_hash64_u64(key, env_count);
#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
  __builtin_cpu_init();
  unsigned cpu_features = (__builtin_cpu_supports("avx2") ? 1u : 0u) |
                          (__builtin_cpu_supports("fma") ? 2u : 0u) |
                          (__builtin_cpu_supports("avx512f") ? 4u : 0u) |
                          (__builtin_cpu_supports("sse4.2") ? 8u : 0u);
  key = ny_hash64_u64(key, cpu_features);
#endif
  /*
   * The JIT backend is compiled into `ny` and changes with every compiler
   * rebuild.  A stale on-disk stencil (encoded machine code) from an older
   * code generator is observably wrong, so pin the cache key to the compiler
   * build identity: the executable's mtime/size plus the version string.  An
   * uncommitted rebuild changes the executable bytes and NYTRIX_VERSION_BUILD,
   * so a stale cached verdict can never outlive its compiler.
   */
  key = ny_fnv1a64_cstr("stencil-compiler-fingerprint-v1", key);
  {
    const char *exe = ny_get_executable_path();
    const char *p = exe ? exe : "";
    if (*p) {
      struct stat st;
      if (stat(p, &st) == 0) {
        key = ny_hash64_u64(key, (uint64_t)st.st_mtime);
        key = ny_hash64_u64(key, ny_stat_mtime_nsec(&st));
        key = ny_hash64_u64(key, (uint64_t)st.st_size);
      }
    }
  }
  /*
   * Cached stencils call directly into the runtime shared object shipped
   * next to the compiler.  When only the runtime is rebuilt, the compiler
   * executable above is untouched and stale stencils would keep referencing
   * runtime symbols the new object no longer provides (observed as ORC/MCJIT
   * "Failed to materialize symbols" until ~/.cache/nytrix/jit was cleared by
   * hand).  Fold the runtime object's identity into the key so a runtime
   * rebuild invalidates stencils on its own.
   */
  {
    char rt_path[PATH_MAX];
    const char *exe = ny_get_executable_path();
    const char *dir = exe ? strrchr(exe, '/') : NULL;
    if (dir) {
      snprintf(rt_path, sizeof(rt_path), "%.*s/libnytrixrt.so",
               (int)(dir - exe), exe);
      struct stat rst;
      if (stat(rt_path, &rst) == 0) {
        key = ny_hash64_u64(key, (uint64_t)rst.st_mtime);
        key = ny_hash64_u64(key, ny_stat_mtime_nsec(&rst));
        key = ny_hash64_u64(key, (uint64_t)rst.st_size);
      }
    }
  }
#ifdef NYTRIX_VERSION
  key = ny_fnv1a64_cstr(NYTRIX_VERSION, key);
#endif
  const char *root = ny_cache_root_dir();
  if (!root || !*root)
    return NULL;
  char path[1024];
  snprintf(path, sizeof(path), "%s/jit/stencil_%016llx.so", root,
           (unsigned long long)key);
  return strdup(path);
}

bool ny_jit_stencil_cache_load(const char *so_path, void **out_handle,
                               void (**out_entry)(void)) {
  if (!so_path || !out_handle || !out_entry)
    return false;
  if (ny_access(so_path, R_OK) != 0)
    return false;
  dlopen(NULL, RTLD_NOW | RTLD_GLOBAL);
  void *h = dlopen(so_path, RTLD_LAZY | RTLD_GLOBAL);
  if (!h)
    return false;
  { extern void rt_literal_cache_note_loaded(void); rt_literal_cache_note_loaded(); }
  void (*entry)(void) = __extension__ (void (*)(void))dlsym(h, "_ny_top_entry");
  if (!entry)
    entry = __extension__ (void (*)(void))dlsym(h, "rt_main");
  if (!entry) {
    dlclose(h);
    return false;
  }
  *out_handle = h;
  *out_entry = entry;
  return true;
}

#endif
