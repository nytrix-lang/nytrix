/*
 * Build system wire: orchestrates the compilation pipeline from
 * source to artifact, managing phases, caching, and incremental builds.
 */
#include "code/lang/ny/pipeline/build.h"
#include "base/common.h"
#include "base/parallel.h"
#include "base/subprocess.h"
#include "base/util.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#ifndef _WIN32
#include <sys/wait.h>
#include <unistd.h>
#else
#include "base/compat.h"
#endif

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

static int ny_builder_dwarf_version(void) {
#ifdef _WIN32
  return 0;
#else
  const char *v = getenv("NYTRIX_DWARF_VERSION");
  if (!v || !*v)
    return 5;
  char *end = NULL;
  long parsed = strtol(v, &end, 10);
  if (end == v || (end && *end != '\0') || parsed < 2 || parsed > 5)
    return 5;
  return (int)parsed;
#endif
}

static void ny_builder_dwarf_flag(char *buf, size_t buf_len, bool debug) {
  if (!buf || buf_len == 0)
    return;
#ifdef _WIN32
  (void)debug;
  snprintf(buf, buf_len, "-g0");
#else
  if (!debug) {
    snprintf(buf, buf_len, "-g0");
    return;
  }
  snprintf(buf, buf_len, "-gdwarf-%d", ny_builder_dwarf_version());
#endif
}

#if !defined(__APPLE__) && !defined(_WIN32)
static bool ny_linker_tool_exists(const char *name) {
  if (!name || !*name)
    return false;
  char candidate[PATH_MAX];
  int n = snprintf(candidate, sizeof(candidate), "/usr/bin/%s", name);
  if (n > 0 && (size_t)n < sizeof(candidate) && access(candidate, X_OK) == 0)
    return true;
  const char *path_env = getenv("PATH");
  if (!path_env || !*path_env)
    return false;
  const char *p = path_env;
  while (*p) {
    const char *colon = strchr(p, ':');
    size_t dir_len = colon ? (size_t)(colon - p) : strlen(p);
    if (dir_len > 0 && dir_len + 1 + strlen(name) < sizeof(candidate)) {
      memcpy(candidate, p, dir_len);
      candidate[dir_len] = '/';
      strcpy(candidate + dir_len + 1, name);
      if (access(candidate, X_OK) == 0)
        return true;
    }
    if (!colon)
      break;
    p = colon + 1;
  }
  return false;
}

static const char *ny_auto_linker_flag(void) {
  /*
   * 0 = unknown, 1 = mold, 2 = lld, 3 = system
   */
  static _Atomic int cached = 0;
  int v = atomic_load_explicit(&cached, memory_order_relaxed);
  if (v == 0) {
    if (ny_linker_tool_exists("mold"))
      v = 1;
    else if (ny_linker_tool_exists("ld.lld"))
      v = 2;
    else
      v = 3;
    atomic_store_explicit(&cached, v, memory_order_relaxed);
  }
  if (v == 1)
    return "-fuse-ld=mold";
  if (v == 2)
    return "-fuse-ld=lld";
  return NULL;
}
#endif

static void ny_free_host_pool(char *pool[], size_t pool_len) {
  if (!pool)
    return;
  for (size_t i = 0; i < pool_len; ++i)
    free(pool[i]);
}

#if defined(__arm__) && !defined(__aarch64__)
static const char *ny_builder_arm_float_abi_flag(void) {
  const char *abi = getenv("NYTRIX_ARM_FLOAT_ABI");
  if (abi && *abi) {
    if (strcmp(abi, "hard") == 0)
      return "-mfloat-abi=hard";
    if (strcmp(abi, "softfp") == 0)
      return "-mfloat-abi=softfp";
    if (strcmp(abi, "soft") == 0)
      return "-mfloat-abi=soft";
  }
  const char *env = getenv("NYTRIX_HOST_CFLAGS");
  if (env && *env) {
    if (strstr(env, "-mfloat-abi=hard"))
      return "-mfloat-abi=hard";
    if (strstr(env, "-mfloat-abi=softfp"))
      return "-mfloat-abi=softfp";
    if (strstr(env, "-mfloat-abi=soft"))
      return "-mfloat-abi=soft";
  }
  return "-mfloat-abi=hard";
}
#endif

static int ny_file_mtime(const char *path, time_t *out_mtime) {
  if (!path || !*path || !out_mtime)
    return -1;
  struct stat st;
  if (stat(path, &st) != 0)
    return -1;
  *out_mtime = st.st_mtime;
  return 0;
}

#if !defined(_WIN32)
static bool ny_check_path_for_tool(const char *tool) {
  const char *path = getenv("PATH");
  if (!path || !*path)
    return false;
  char *buf = ny_strdup(path);
  if (!buf)
    return false;
  const char delim[2] = ":";
  bool found = false;
  char *save = NULL;
  for (char *tok = strtok_r(buf, delim, &save); tok;
       tok = strtok_r(NULL, delim, &save)) {
    if (!*tok)
      continue;
    char full[PATH_MAX];
    snprintf(full, sizeof(full), "%s/%s", tok, tool);
    if (ny_access(full, X_OK) == 0 || ny_access(full, F_OK) == 0) {
      found = true;
      break;
    }
  }
  free(buf);
  return found;
}

static bool ny_tool_in_path(const char *tool) {
  if (!tool || !*tool)
    return false;
  if (strcmp(tool, "ld.lld") == 0) {
    static int cached_ld_lld = -1;
    if (cached_ld_lld >= 0)
      return cached_ld_lld == 1;
    bool found = ny_check_path_for_tool(tool);
    cached_ld_lld = found ? 1 : 0;
    return found;
  }
  if (strcmp(tool, "ccache") == 0) {
    static int cached_ccache = -1;
    if (cached_ccache >= 0)
      return cached_ccache == 1;
    bool found = ny_check_path_for_tool(tool);
    cached_ccache = found ? 1 : 0;
    return found;
  }
  return ny_check_path_for_tool(tool);
}
#else
static bool ny_tool_in_path(const char *tool) {
  (void)tool;
  return false;
}
#endif

/*
 * A discovered ccache is not necessarily usable: sandboxed runners and
 * read-only home mounts commonly leave the executable visible while its
 * cache directory cannot be created.  Falling back to the real compiler is
 * deterministic and avoids turning a runtime test into a tool-cache error.
 */
static bool ny_builder_ccache_usable(void) {
  /*
   * The internal runtime object cache is the default path. ccache is an
   * explicit oracle/comparison opt-in so builds never silently depend on an
   * external cache.
   */
  const char *opt_in = getenv("NYTRIX_USE_CCACHE");
  if (!opt_in || !*opt_in || strcmp(opt_in, "0") == 0 ||
      strcmp(opt_in, "off") == 0 || strcmp(opt_in, "false") == 0)
    return false;
  if (!ny_tool_in_path("ccache"))
    return false;
#ifdef _WIN32
  return true;
#else
  const char *dir = getenv("CCACHE_DIR");
  char fallback[PATH_MAX];
  if (!dir || !*dir) {
    const char *xdg = getenv("XDG_CACHE_HOME");
    const char *home = getenv("HOME");
    if (xdg && *xdg)
      snprintf(fallback, sizeof(fallback), "%s/ccache", xdg);
    else if (home && *home)
      snprintf(fallback, sizeof(fallback), "%s/.cache/ccache", home);
    else
      return false;
    dir = fallback;
  }
  if (access(dir, W_OK) == 0)
    return true;
  /*
   * ccache can create a missing cache directory when its parent is writable.
   */
  char parent[PATH_MAX];
  snprintf(parent, sizeof(parent), "%s", dir);
  char *slash = strrchr(parent, '/');
  if (!slash)
    return false;
  if (slash == parent)
    slash[1] = '\0';
  else
    *slash = '\0';
  return access(parent, W_OK) == 0;
#endif
}

#ifdef _WIN32
static bool ny_win_file_exists(const char *path) {
  if (!path || !*path)
    return false;
  FILE *f = fopen(path, "rb");
  if (!f)
    return false;
  fclose(f);
  return true;
}

static bool ny_win_path_dirname(const char *path, char *out, size_t out_len) {
  if (!path || !*path || !out || out_len == 0)
    return false;
  const char *slash = strrchr(path, '/');
  const char *backslash = strrchr(path, '\\');
  const char *sep = slash > backslash ? slash : backslash;
  if (!sep || sep == path)
    return false;
  size_t len = (size_t)(sep - path);
  if (len >= out_len)
    len = out_len - 1;
  memcpy(out, path, len);
  out[len] = '\0';
  return true;
}

static void ny_win_copy_aot_runtime_dlls(const char *output_path) {
  if (!output_path || !*output_path)
    return;
  char out_dir[PATH_MAX];
  if (!ny_win_path_dirname(output_path, out_dir, sizeof(out_dir)))
    snprintf(out_dir, sizeof(out_dir), ".");
  const char *root = ny_src_root();
  if (!root || !*root)
    return;
  static const char *const dlls[] = {
      "zlib1.dll",
      "libwinpthread-1.dll",
      "libgcc_s_seh-1.dll",
      NULL,
  };
  for (size_t i = 0; dlls[i]; ++i) {
    char src[PATH_MAX];
    char dst[PATH_MAX];
    snprintf(src, sizeof(src), "%s/build/release/%s", root, dlls[i]);
    if (!ny_win_file_exists(src))
      continue;
    snprintf(dst, sizeof(dst), "%s/%s", out_dir, dlls[i]);
    if (strcmp(src, dst) != 0)
      (void)ny_copy_file(src, dst);
  }
}
#endif

#ifndef _WIN32
static const char *normalize_cc_posix(const char *cc) {
  static char buf[PATH_MAX];
  if (!cc)
    return NULL;
  while (*cc == ' ' || *cc == '\t')
    cc++;
  if (!*cc)
    return NULL;
  size_t len = strlen(cc);
  while (len > 0 && isspace((unsigned char)cc[len - 1]))
    len--;
  if (len == 0)
    return NULL;
  if (len >= sizeof(buf))
    len = sizeof(buf) - 1;
  memcpy(buf, cc, len);
  buf[len] = '\0';

  char *p = buf;
  while (*p == ' ' || *p == '\t')
    p++;
  char *first = p;
  if (*p == '"' || *p == '\'') {
    char q = *p++;
    first = p;
    while (*p && *p != q)
      p++;
    if (*p)
      *p++ = '\0';
  } else {
    while (*p && !isspace((unsigned char)*p))
      p++;
    if (*p)
      *p++ = '\0';
  }
  while (*p && isspace((unsigned char)*p))
    p++;
  if ((strcmp(first, "ccache") == 0 || strcmp(first, "sccache") == 0) && *p) {
    if (*p == '"' || *p == '\'') {
      char q = *p++;
      char *second = p;
      while (*p && *p != q)
        p++;
      if (*p)
        *p = '\0';
      return *second ? second : first;
    }
    char *second = p;
    while (*p && !isspace((unsigned char)*p))
      p++;
    *p = '\0';
    return *second ? second : first;
  }
  if (strcmp(first, "ccache") == 0 || strcmp(first, "sccache") == 0)
    return NULL;
  return *first ? first : NULL;
}
#endif

static time_t ny_runtime_latest_dep_mtime(const char *root) {
  static char cached_root[PATH_MAX];
  static time_t cached_latest = 0;
  static int cached_valid = 0;
  if (root && *root && cached_valid && strcmp(cached_root, root) == 0)
    return cached_latest;
  static const char *const deps[] = {
      "src/code/backend/runtime/init.c",
      "src/code/backend/runtime/ast.c",
      "src/code/backend/runtime/bigint.c",
      "src/code/backend/runtime/lazym.c",
      "src/code/backend/runtime/core.c",
      "src/code/backend/runtime/ffi.c",
      "src/code/backend/runtime/ffigates.c",
      "src/code/backend/runtime/gc.c",
      "src/code/backend/runtime/hot.c",
      "src/code/backend/runtime/math.c",
      "src/code/backend/runtime/memory.c",
      "src/code/backend/runtime/os.c",
      "src/code/backend/runtime/proof.c",
      "src/code/backend/runtime/simmd.c",
      "src/code/backend/runtime/string.c",
      "src/code/backend/runtime/bigfloat.c",
      "src/code/backend/runtime/shared.h",
      "src/code/backend/runtime/runtime.h",
      "src/code/backend/runtime/defs.h",
      "src/code/lang/ny/parser/ast.h",
      "src/include/nyr/ir.h",
      "src/code/lang/ny/parser/json.h",
      "src/code/lang/ny/parser/parser.h",
      "src/code/lang/ny/parser/lexer.h",
      "src/code/lang/ny/parser/ast.c",
      "src/code/lang/ny/parser/lexer.c",
      "src/code/lang/ny/parser/unicode.c",
      "src/code/lang/ny/parser/unicode.h",
      "src/code/lang/ny/parser/visitor.c",
      "src/code/lang/ny/parser/visitor.h",
      "src/code/lang/ny/parser/diagnostics.c",
      "src/code/lang/ny/parser/internal.h",
      "src/code/lang/ny/parser/amalgam.c",
      "src/code/lang/ny/parser/core.c",
      "src/code/lang/ny/parser/expr.c",
      "src/code/lang/ny/parser/match.c",
      "src/code/lang/ny/parser/proof.c",
      "src/code/lang/ny/parser/stmt/init.c",
      "src/code/lang/ny/parser/stmtflow.c",
      "src/code/lang/ny/semantics/proof.c",
      "src/code/lang/ny/semantics/policy.c",
      "src/code/lang/ny/semantics/policy/check.c",
      "src/code/lang/ny/semantics/types.h",
      "src/base/common.h",
      "src/base/compat.h",
      "src/base/util.c",
      "src/base/debug.c",
      "src/base/intern.c",
      "src/base/loader.c",
      "src/base/progress.c",
      "src/base/options.c",
      "src/code/lang/ny/pipeline/build.c",
  };
  time_t latest = 0;
  char full[PATH_MAX];
  for (size_t i = 0; i < sizeof(deps) / sizeof(deps[0]); ++i) {
    snprintf(full, sizeof(full), "%s/%s", root, deps[i]);
    time_t mt = 0;
    if (ny_file_mtime(full, &mt) == 0 && mt > latest)
      latest = mt;
  }
  if (root && *root) {
    snprintf(cached_root, sizeof(cached_root), "%s", root);
    cached_latest = latest;
    cached_valid = 1;
  }
  return latest;
}

/*
 * NYTRIX_RUNTIME_FRAME_POINTERS=1 keeps frame pointers in an optimized
 * runtime so `perf --call-graph=fp` can attribute runtime samples to the
 * Nytrix functions that call them. Without it every runtime sample is a
 * single leaf frame.
 */
static bool ny_runtime_frame_pointers(bool debug) {
  if (debug)
    return true;
  const char *env = getenv("NYTRIX_RUNTIME_FRAME_POINTERS");
  return env && *env && strcmp(env, "0") != 0;
}

static void ny_runtime_cache_path(char *out, size_t out_len, const char *cc,
                                  const char *root, bool debug, int speed_level,
                                  bool native_tune,
                                  const char *llvm_include_arg,
                                  const char *sanitize_kind) {
  const char *tmp = ny_get_temp_dir();
  const char *host_flags = getenv("NYTRIX_HOST_CFLAGS");
  const char *host_triple = getenv("NYTRIX_HOST_TRIPLE");
  const char *arm_float_abi = getenv("NYTRIX_ARM_FLOAT_ABI");
  /*
   * v7 invalidates objects written before sanitized runtime builds were
   * isolated from the ordinary cache.  Such objects carry unresolved ASan or
   * UBSan symbols and must never be restored for an unsanitized link.
   */
  const char *cache_rev = ny_runtime_frame_pointers(debug) && !debug
                              ? "rtcache-v18-runtime-archive-fp"
                              : "rtcache-v18-runtime-archive";
  char dwarf_key[16];
  if (debug)
    snprintf(dwarf_key, sizeof(dwarf_key), "d%d", ny_builder_dwarf_version());
  else
    snprintf(dwarf_key, sizeof(dwarf_key), "d0");
  char key[PATH_MAX * 2];
  /*
   * Sanitized runtimes are cached under their own key (the sanitizer kind is
   * part of it), so an instrumented object can never be restored for an
   * unsanitized link; rebuilding the runtime under ASan cost ~12 s per link.
   */
  const char *sanitize_key =
      sanitize_kind && *sanitize_kind ? sanitize_kind : "";
  snprintf(key, sizeof(key), "%s|%s|%d|%d|%d|%s|%s|%s|%s|%s|%s|san=%s",
           cc ? cc : "", root ? root : "", debug ? 1 : 0, speed_level,
           native_tune ? 1 : 0, llvm_include_arg ? llvm_include_arg : "",
           host_flags ? host_flags : "", host_triple ? host_triple : "",
           arm_float_abi ? arm_float_abi : "", dwarf_key, cache_rev,
           sanitize_key);
  uint64_t h = ny_hash64(key, strlen(key));
#ifdef _WIN32
  snprintf(out, out_len, "%s/ny_rt_cache_%016llx_%s.obj", tmp,
           (unsigned long long)h, debug ? "dbg" : "rel");
#else
  snprintf(out, out_len, "%s/ny_rt_cache_%016llx_%s%s%s.o", tmp,
           (unsigned long long)h, debug ? "dbg" : "rel",
           *sanitize_key ? "_" : "", sanitize_key);
#endif
}

static bool ny_try_restore_runtime_cache(const char *cache_obj,
                                         const char *out_runtime,
                                         const char *root) {
  if (!cache_obj || !*cache_obj || !out_runtime || !*out_runtime || !root ||
      !*root)
    return false;
  if (ny_access(cache_obj, R_OK) != 0)
    return false;
  time_t cache_mt = 0;
  if (ny_file_mtime(cache_obj, &cache_mt) != 0)
    return false;
  time_t dep_mt = ny_runtime_latest_dep_mtime(root);
  if (dep_mt > 0 && cache_mt < dep_mt)
    return false;
  return ny_copy_file(cache_obj, out_runtime) == 0;
}

static void ny_update_runtime_cache(const char *cache_obj,
                                    const char *out_runtime) {
  if (!cache_obj || !*cache_obj || !out_runtime || !*out_runtime)
    return;
  (void)ny_copy_file(out_runtime, cache_obj);
}

static int has_llvm_c_core(const char *inc) {
  if (!inc || !*inc)
    return 0;
  char probe[PATH_MAX];
  snprintf(probe, sizeof(probe), "%s/llvm-c/Core.h", inc);
  if (ny_access(probe, F_OK) == 0)
    return 1;
#ifdef _WIN32
  snprintf(probe, sizeof(probe), "%s\\llvm-c\\Core.h", inc);
  if (ny_access(probe, F_OK) == 0)
    return 1;
#endif
  return 0;
}

static const char *find_llvm_include_dir(void) {
  static char buf[PATH_MAX];
  const char *env = getenv("NYTRIX_LLVM_HEADERS");
  if (env && *env && has_llvm_c_core(env))
    return env;
  env = getenv("NYTRIX_LLVM_INCLUDE");
  if (env && *env && has_llvm_c_core(env))
    return env;
  env = getenv("LLVM_ROOT");
  if (env && *env) {
#ifdef _WIN32
    snprintf(buf, sizeof(buf), "%s\\include", env);
#else
    snprintf(buf, sizeof(buf), "%s/include", env);
#endif
    if (has_llvm_c_core(buf))
      return buf;
  }
  const char *root = ny_src_root();
  if (root && *root) {
    snprintf(buf, sizeof(buf), "%s/build/third_party/llvm/headers/include",
             root);
    if (has_llvm_c_core(buf))
      return buf;
  }
#ifdef _WIN32
  static const char *const defaults[] = {
      "C:\\PROGRA~1\\LLVM\\include",
      "C:\\PROGRA~2\\LLVM\\include",
      "C:\\Program Files\\LLVM\\include",
      "C:\\Program Files (x86)\\LLVM\\include",
  };
  for (size_t i = 0; i < sizeof(defaults) / sizeof(defaults[0]); ++i) {
    if (has_llvm_c_core(defaults[i]))
      return defaults[i];
  }
#endif
  return NULL;
}

#ifdef _WIN32
static int is_msvc_cc(const char *cc) {
  if (!cc || !*cc)
    return 0;
  const char *base = strrchr(cc, '/');
  if (!base)
    base = strrchr(cc, '\\');
  base = base ? base + 1 : cc;
  if (strcasecmp(base, "cl") == 0 || strcasecmp(base, "cl.exe") == 0)
    return 1;
  if (strcasecmp(base, "clang-cl") == 0 ||
      strcasecmp(base, "clang-cl.exe") == 0)
    return 1;
  return 0;
}

static int is_clang_cc(const char *cc) {
  if (!cc || !*cc)
    return 0;
  const char *base = strrchr(cc, '/');
  if (!base)
    base = strrchr(cc, '\\');
  base = base ? base + 1 : cc;
  return strcasecmp(base, "clang") == 0 || strcasecmp(base, "clang.exe") == 0;
}

static const char *ny_win_clang_target_arg(const char *cc) {
  static char buf[128];
  if (!is_clang_cc(cc))
    return NULL;
  const char *triple = getenv("NYTRIX_HOST_TRIPLE");
  if (!triple || !*triple)
    triple = "x86_64-w64-windows-gnu";
  snprintf(buf, sizeof(buf), "--target=%s", triple);
  return buf;
}

static const char *normalize_cc(const char *cc) {
  static char buf[PATH_MAX];
  if (!cc)
    return NULL;
  while (*cc == ' ' || *cc == '\t')
    cc++;
  if (!*cc)
    return NULL;
  size_t len = strlen(cc);
  while (len > 0 && isspace((unsigned char)cc[len - 1]))
    len--;
  if (len == 0)
    return NULL;
  if (len >= sizeof(buf))
    len = sizeof(buf) - 1;
  memcpy(buf, cc, len);
  buf[len] = '\0';
  if (buf[0] == '"' || buf[0] == '\'') {
    char quote = buf[0];
    size_t i = 1, out = 0;
    while (i < len && buf[i] != quote && out + 1 < sizeof(buf))
      buf[out++] = buf[i++];
    buf[out] = '\0';
    return out ? buf : NULL;
  }
  if (ny_access(buf, F_OK) == 0)
    return buf;
  if ((strchr(buf, '\\') || strchr(buf, '/') ||
       (isalpha((unsigned char)buf[0]) && buf[1] == ':'))) {
    for (size_t j = 0; buf[j]; ++j) {
      if (buf[j] == '.' && tolower((unsigned char)buf[j + 1]) == 'e' &&
          tolower((unsigned char)buf[j + 2]) == 'x' &&
          tolower((unsigned char)buf[j + 3]) == 'e') {
        size_t end = j + 4;
        if (buf[end] == '\0' || isspace((unsigned char)buf[end]) ||
            buf[end] == '"' || buf[end] == '\'' || buf[end] == ';' ||
            buf[end] == ',') {
          char saved = buf[end];
          buf[end] = '\0';
          if (ny_access(buf, F_OK) == 0)
            return buf;
          buf[end] = saved;
        }
      }
    }
  }
  size_t i = 0;
  while (buf[i] && !isspace((unsigned char)buf[i]))
    i++;
  buf[i] = '\0';
  return i ? buf : NULL;
}

static int has_ext(const char *s, const char *ext) {
  if (!s || !ext)
    return 0;
  size_t sl = strlen(s);
  size_t el = strlen(ext);
  if (sl < el)
    return 0;
  return strcasecmp(s + sl - el, ext) == 0;
}

static int spawn_with_host_flags(const char *const base[], const char *env,
                                 char *pool[], size_t *pool_len) {
  const size_t max = 128;
  const char *argv[128];
  size_t idx = 0;
  if (base[0] && idx + 1 < max) {
    argv[idx++] = base[0];
  }
  if (env && *env && idx + 1 < max) {
    char *copy = ny_strdup(env);
    if (copy) {
      char *p = copy;
      while (*p && idx + 1 < max) {
        while (*p == ' ' || *p == '\t')
          ++p;
        if (!*p)
          break;
        argv[idx++] = p;
        while (*p && *p != ' ' && *p != '\t')
          ++p;
        if (*p)
          *p++ = '\0';
      }
      if (*pool_len < 16)
        pool[(*pool_len)++] = copy;
      else
        free(copy);
    }
  }
  size_t base_idx = 1;
  while (base[base_idx] && idx + 1 < max) {
    argv[idx++] = base[base_idx++];
  }
  argv[idx] = NULL;
  return ny_exec_spawn(argv);
}
#else
static void append_host_flags(const char *env, const char *argv[], size_t *idx,
                              size_t max, char *pool[], size_t *pool_len) {
  if (env && *env) {
    char *copy = ny_strdup(env);
    if (copy) {
      char *p = copy;
      while (*p && *idx + 1 < max) {
        while (*p == ' ' || *p == '\t')
          ++p;
        if (!*p)
          break;
        argv[(*idx)++] = p;
        while (*p && *p != ' ' && *p != '\t')
          ++p;
        if (*p)
          *p++ = '\0';
      }
      if (*pool_len < 16)
        pool[(*pool_len)++] = copy;
      else
        free(copy);
    }
  }
#if !defined(__APPLE__) && !defined(_WIN32)
  if (ny_env_enabled("NYTRIX_GPROF") && *idx + 1 < max) {
    bool seen_pg = false;
    for (size_t i = 0; i < *idx; ++i) {
      if (argv[i] && strcmp(argv[i], "-pg") != 0)
        continue;
      seen_pg = true;
      break;
    }
    if (!seen_pg)
      argv[(*idx)++] = "-pg";
  }
#endif
}

static int spawn_with_host_flags(const char *const base[], const char *env,
                                 char *pool[], size_t *pool_len) {
  const size_t max = 128;
  const char *argv[128];
  size_t idx = 0;
  size_t base_idx = 0;
  if (base[0] && idx + 1 < max) {
    argv[idx++] = base[0];
    base_idx = 1;

    if ((strcmp(base[0], "ccache") == 0 || strcmp(base[0], "sccache") == 0) &&
        base[1] && idx + 1 < max) {
      argv[idx++] = base[1];
      base_idx = 2;
    }
  }
  append_host_flags(env, argv, &idx, max, pool, pool_len);
  while (base[base_idx] && idx + 1 < max) {
    argv[idx++] = base[base_idx++];
  }
  argv[idx] = NULL;
  return ny_exec_spawn(argv);
}
#endif

/*
 * A requested generated-code sanitizer owns the sanitizer runtime at link
 * time.  In particular, the build's ASan host flags must not be combined with
 * a fixture's explicit MSan or TSan mode.
 */
static int spawn_with_host_flags_for_sanitizer(const char *const base[],
                                               const char *env,
                                               const char *sanitize_kind,
                                               char *pool[], size_t *pool_len) {
  if (!sanitize_kind || !*sanitize_kind || !env || !*env)
    return spawn_with_host_flags(base, env, pool, pool_len);

  char *copy = ny_strdup(env);
  if (!copy)
    return 127;
  char *read = copy;
  char *write = copy;
  bool kept_any = false;
  while (*read) {
    while (*read == ' ' || *read == '\t' || *read == '\n' || *read == '\r')
      read++;
    if (!*read)
      break;
    char *token = read;
    while (*read && *read != ' ' && *read != '\t' && *read != '\n' &&
           *read != '\r')
      read++;
    size_t len = (size_t)(read - token);
    if (len >= sizeof("-fsanitize=") - 1 &&
        memcmp(token, "-fsanitize=", sizeof("-fsanitize=") - 1) == 0)
      continue;
    if (kept_any)
      *write++ = ' ';
    memmove(write, token, len);
    write += len;
    kept_any = true;
  }
  *write = '\0';
  int rc = spawn_with_host_flags(base, kept_any ? copy : NULL, pool, pool_len);
  free(copy);
  return rc;
}

static bool ny_builder_target_is_windows(void) {
  const char *triple = getenv("NYTRIX_HOST_TRIPLE");
  if (!triple || !*triple)
    return false;
  return strstr(triple, "windows") || strstr(triple, "mingw") ||
         strstr(triple, "w64");
}

static void append_link_arg_preserving_custom(const char *arg,
                                              const char *argv[], size_t *idx,
                                              size_t max, char *pool[],
                                              size_t *pool_len,
                                              size_t pool_max) {
  if (!arg || !*arg || *idx + 1 >= max)
    return;
  if (arg[0] == '-' && strpbrk(arg, " \t") != NULL) {
    char *copy = ny_strdup(arg);
    if (!copy)
      return;
    char *tok = strtok(copy, " \t");
    while (tok && *idx + 1 < max) {
      argv[(*idx)++] = tok;
      tok = strtok(NULL, " \t");
    }
    if (*pool_len < pool_max) {
      pool[(*pool_len)++] = copy;
    } else {
      free(copy);
    }
    return;
  }
  argv[(*idx)++] = arg;
}

const char *ny_builder_choose_cc(void) {
#ifdef _WIN32
  const char *cc = normalize_cc(getenv("NYTRIX_CC"));
  if (!cc)
    cc = normalize_cc(getenv("CC"));
#else
  const char *cc = normalize_cc_posix(getenv("NYTRIX_CC"));
  if (!cc)
    cc = normalize_cc_posix(getenv("CC"));
#endif
  if (cc && *cc) {
#ifdef _WIN32
    int valid_cc = 0;
    if (!strstr(cc, "WindowsApps") && !strstr(cc, "windowsapps")) {
      if (!ny_path_like(cc) || ny_access(cc, F_OK) == 0)
        valid_cc = 1;
    }
    if (valid_cc)
      return cc;
    cc = NULL;
#else
    return cc;
#endif
  }
  if (!cc) {
#ifdef _WIN32
    static const char *const win_clang_candidates[] = {
        "C:\\msys64\\ucrt64\\bin\\clang.exe",
        "C:\\msys64\\clang64\\bin\\clang.exe",
        "C:\\msys64\\mingw64\\bin\\clang.exe",
        "C:\\tools\\msys64\\ucrt64\\bin\\clang.exe",
        "C:\\tools\\msys64\\clang64\\bin\\clang.exe",
        "C:\\tools\\msys64\\mingw64\\bin\\clang.exe",
        "C:\\PROGRA~1\\LLVM\\bin\\clang.exe",
        "C:\\PROGRA~2\\LLVM\\bin\\clang.exe",
        "C:\\PROGRA~1\\LLVM\\bin\\clang-cl.exe",
        "C:\\PROGRA~2\\LLVM\\bin\\clang-cl.exe",
        "C:\\Program Files\\LLVM\\bin\\clang.exe",
        "C:\\Program Files (x86)\\LLVM\\bin\\clang.exe",
        "C:\\Program Files\\LLVM\\bin\\clang-cl.exe",
        "C:\\Program Files (x86)\\LLVM\\bin\\clang-cl.exe",
    };
    const char *llvm_root = getenv("LLVM_ROOT");
    static char llvm_root_candidates[2][PATH_MAX];
    size_t llvm_root_count = 0;
    if (llvm_root && *llvm_root) {
      snprintf(llvm_root_candidates[llvm_root_count++], PATH_MAX,
               "%s\\bin\\clang.exe", llvm_root);
      snprintf(llvm_root_candidates[llvm_root_count++], PATH_MAX,
               "%s\\bin\\clang-cl.exe", llvm_root);
    }
    for (size_t i = 0; i < llvm_root_count; ++i) {
      if (ny_access(llvm_root_candidates[i], F_OK) == 0)
        return llvm_root_candidates[i];
    }
    for (size_t i = 0;
         i < sizeof(win_clang_candidates) / sizeof(win_clang_candidates[0]);
         ++i) {
      if (ny_access(win_clang_candidates[i], F_OK) == 0)
        return win_clang_candidates[i];
    }
    cc = "clang";
#else
    cc = "clang";
#endif
  }
  return cc;
}

typedef struct {
  const char *cc;
  const char *include_arg;
  const char *public_include_arg;
  const char *llvm_include_arg;
  const char *dwarf_flag;
  const char *sanitize_kind;
  const char *host_cflags;
  bool has_ccache;
  const char (*src)[PATH_MAX];
  const char (*obj)[PATH_MAX];
  int *status;
  bool debug;
  bool profile;
  int speed_level;
  bool native_tune;
  bool target_windows;
} ny_runtime_unit_compile_ctx_t;

static bool ny_runtime_compile_unit(size_t u, void *opaque) {
  ny_runtime_unit_compile_ctx_t *ctx = opaque;
  const char *args[64];
  size_t n = 0;
  if (ctx->has_ccache)
    args[n++] = "ccache";
  args[n++] = ctx->cc;
  args[n++] = "-std=gnu11";
  args[n++] = ctx->debug ? "-g3" : (ctx->speed_level >= 2 ? "-O3" : "-Os");
  args[n++] = ctx->dwarf_flag;
  if (!ctx->debug && ctx->speed_level < 0) {
    args[n++] = "-fno-unwind-tables";
    args[n++] = "-fno-asynchronous-unwind-tables";
    args[n++] = "-fno-ident";
  }
  bool frame_pointers = ny_runtime_frame_pointers(ctx->debug);
  args[n++] =
      frame_pointers ? "-fno-omit-frame-pointer" : "-fomit-frame-pointer";
#if defined(__x86_64__) || defined(__aarch64__)
  if (frame_pointers && !ctx->debug)
    args[n++] = "-mno-omit-leaf-frame-pointer";
#endif
  args[n++] = frame_pointers ? "-fno-optimize-sibling-calls"
                             : "-foptimize-sibling-calls";
#if !defined(_WIN32)
  if (!ctx->debug && ctx->native_tune && !ctx->target_windows)
    args[n++] = "-march=native";
#if defined(__arm__) && !defined(__aarch64__)
  args[n++] = ny_builder_arm_float_abi_flag();
#endif
#if defined(__APPLE__)
  if (!ctx->target_windows)
    args[n++] = "-fPIC";
#else
  if (!ctx->target_windows)
    args[n++] = ny_env_enabled("NYTRIX_NO_PIE") ? "-fno-pie" : "-fPIE";
#endif
#endif
  args[n++] = "-fvisibility=hidden";
  args[n++] = "-ffunction-sections";
  args[n++] = "-fdata-sections";
  args[n++] = "-DNYTRIX_RUNTIME_ONLY";
#ifdef _WIN32
  args[n++] = "-D_CRT_SECURE_NO_WARNINGS";
  args[n++] = "-D_CRT_NONSTDC_NO_WARNINGS";
#endif
  if (!ctx->debug)
    args[n++] = "-DNDEBUG";
  args[n++] = ctx->include_arg;
  args[n++] = ctx->public_include_arg;
  args[n++] = ctx->llvm_include_arg;
  char sanitize_flag[64];
  if (ctx->sanitize_kind && *ctx->sanitize_kind) {
    snprintf(sanitize_flag, sizeof(sanitize_flag), "-fsanitize=%s",
             ctx->sanitize_kind);
    args[n++] = sanitize_flag;
  }
  if (ctx->profile)
    args[n++] = "-pg";
  args[n++] = "-c";
  args[n++] = ctx->src[u];
  args[n++] = "-o";
  args[n++] = ctx->obj[u];
  args[n] = NULL;
  char *pool[16];
  size_t pool_len = 0;
  int rc = spawn_with_host_flags(args, ctx->host_cflags, pool, &pool_len);
  ny_free_host_pool(pool, pool_len);
  ctx->status[u] = rc;
  return rc == 0;
}

static bool ny_builder_compile_runtime_archive(
    const char *cc, const char *root, const char *out_runtime,
    const char *include_arg, const char *public_include_arg,
    const char *llvm_include_arg, const char *dwarf_flag, bool debug,
    bool profile, int speed_level, bool native_tune, bool target_windows,
    const char *sanitize_kind, bool has_ccache) {
  static const char *const units[] = {
      "ast",          "bigint",        "core",         "simmd",
      "lazym",        "ffi",           "ffigates",     "gc",
      "hot",
      "math",         "bigfloat",      "memory",       "os",
      "proof",        "string",        "parse_ast",    "parse_lexer",
      "parse_shared", "parse_unicode", "parse_visitor",
      "parse_diagnostics", "base_util", "base_debug", "base_intern",
      "base_loader",  "base_progress", "base_options", "type_proof",
      "type_policy",  "policy_check",
  };
  char dir[PATH_MAX];
  snprintf(dir, sizeof(dir), "%s/ny_rt_units_%ld", ny_get_temp_dir(),
           (long)getpid());
  ny_ensure_dir(dir);
  char src[sizeof(units) / sizeof(units[0])][PATH_MAX];
  char obj[sizeof(units) / sizeof(units[0])][PATH_MAX];
  size_t unit_count = sizeof(units) / sizeof(units[0]);
  bool ok = true;
  for (size_t u = 0; u < sizeof(units) / sizeof(units[0]); ++u) {
    const char *unit_path = units[u];
    if (strcmp(unit_path, "parse_ast") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/code/lang/ny/parser/ast.c",
               root);
    else if (strcmp(unit_path, "parse_lexer") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/code/lang/ny/parser/lexer.c",
               root);
    else if (strcmp(unit_path, "parse_shared") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/code/lang/ny/parser/amalgam.c",
               root);
    else if (strcmp(unit_path, "parse_unicode") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/code/lang/ny/parser/unicode.c",
               root);
    else if (strcmp(unit_path, "parse_visitor") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/code/lang/ny/parser/visitor.c",
               root);
    else if (strcmp(unit_path, "parse_diagnostics") == 0)
      snprintf(src[u], sizeof(src[u]),
               "%s/src/code/lang/ny/parser/diagnostics.c", root);
    else if (strcmp(unit_path, "base_util") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/base/util.c", root);
    else if (strcmp(unit_path, "base_debug") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/base/debug.c", root);
    else if (strcmp(unit_path, "base_intern") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/base/intern.c", root);
    else if (strcmp(unit_path, "base_loader") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/base/loader.c", root);
    else if (strcmp(unit_path, "base_progress") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/base/progress.c", root);
    else if (strcmp(unit_path, "base_options") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/base/options.c", root);
    else if (strcmp(unit_path, "type_proof") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/code/lang/ny/semantics/proof.c",
               root);
    else if (strcmp(unit_path, "type_policy") == 0)
      snprintf(src[u], sizeof(src[u]), "%s/src/code/lang/ny/semantics/policy.c",
               root);
    else if (strcmp(unit_path, "policy_check") == 0)
      snprintf(src[u], sizeof(src[u]),
               "%s/src/code/lang/ny/semantics/policy/check.c", root);
    else
      snprintf(src[u], sizeof(src[u]), "%s/src/code/backend/runtime/%s.c", root,
               unit_path);
    snprintf(obj[u], sizeof(obj[u]), "%s/%s.o", dir, units[u]);
  }
  int *statuses = calloc(unit_count, sizeof(*statuses));
  if (!statuses)
    ok = false;
  size_t work = 0;
  for (size_t u = 0; ok && u < unit_count; ++u) {
    struct stat st;
    if (stat(src[u], &st) == 0 && st.st_size > 0 &&
        work <= SIZE_MAX - (size_t)st.st_size)
      work += (size_t)st.st_size;
  }
  ny_runtime_unit_compile_ctx_t compile_ctx = {
      .cc = cc,
      .include_arg = include_arg,
      .public_include_arg = public_include_arg,
      .llvm_include_arg = llvm_include_arg,
      .dwarf_flag = dwarf_flag,
      .sanitize_kind = sanitize_kind,
      .host_cflags = getenv("NYTRIX_HOST_CFLAGS"),
      .has_ccache = has_ccache,
      .src = (const char(*)[PATH_MAX])src,
      .obj = (const char(*)[PATH_MAX])obj,
      .status = statuses,
      .debug = debug,
      .profile = profile,
      .speed_level = speed_level,
      .native_tune = native_tune,
      .target_windows = target_windows,
  };
  if (ok)
    ok = ny_parallel_for(unit_count, work, ny_runtime_compile_unit,
                         &compile_ctx);
  if (statuses) {
    for (size_t u = 0; u < unit_count; ++u) {
      if (statuses[u] == 0)
        continue;
      NY_LOG_ERR("Runtime unit compilation failed for %s (exit=%d)\n", units[u],
                 statuses[u]);
      ok = false;
      break;
    }
    free(statuses);
  }
  if (ok) {
    const char *ar_args[64];
    size_t n = 0;
    ar_args[n++] = ny_tool_in_path("llvm-ar") ? "llvm-ar" : "ar";
    ar_args[n++] = "rcs";
    ar_args[n++] = out_runtime;
    for (size_t u = 0; u < sizeof(units) / sizeof(units[0]); ++u)
      ar_args[n++] = obj[u];
    ar_args[n] = NULL;
    ok = ny_exec_spawn(ar_args) == 0;
    if (!ok)
      NY_LOG_ERR("Runtime archive creation failed\n");
  }
  for (size_t u = 0; u < sizeof(units) / sizeof(units[0]); ++u)
    remove(obj[u]);
#ifdef _WIN32
  _rmdir(dir);
#else
  rmdir(dir);
#endif
  return ok;
}

bool ny_builder_compile_runtime(const char *cc, const char *out_runtime,
                                const char *out_ast, bool debug, bool profile,
                                int speed_level, bool native_tune,
                                const char *sanitize_kind) {
  const char *root = ny_src_root();
  static char include_arg[PATH_MAX + 12];
  static char public_include_arg[PATH_MAX + 12];
  static char llvm_include_arg[PATH_MAX + 12];
#ifdef _WIN32
#endif
  static char runtime_src[PATH_MAX];
  static char ast_src[PATH_MAX];
  char dwarf_flag[16];
  char cache_obj[PATH_MAX];
  bool target_windows = ny_builder_target_is_windows();
  if (speed_level > 3)
    speed_level = 3;
  snprintf(runtime_src, sizeof(runtime_src),
           "%s/src/code/backend/runtime/init.c", root);
  snprintf(ast_src, sizeof(ast_src), "%s/src/code/backend/runtime/ast.c", root);
  ny_builder_dwarf_flag(dwarf_flag, sizeof(dwarf_flag), debug);
#if defined(__arm__) && !defined(__aarch64__)
  const char *arm_float_abi_flag = ny_builder_arm_float_abi_flag();
#endif
#ifdef _WIN32
  bool msvc = is_msvc_cc(cc);
  const char *clang_target_arg = ny_win_clang_target_arg(cc);
  if (msvc) {

    snprintf(include_arg, sizeof(include_arg), "/I%s/src", root);
    snprintf(public_include_arg, sizeof(public_include_arg), "/I%s/src/include",
             root);
    const char *llvm_inc = find_llvm_include_dir();
    if (llvm_inc && *llvm_inc)
      snprintf(llvm_include_arg, sizeof(llvm_include_arg), "/I%s", llvm_inc);
    else
      snprintf(llvm_include_arg, sizeof(llvm_include_arg), "%s", include_arg);
    ny_runtime_cache_path(cache_obj, sizeof(cache_obj), cc, root, debug,
                          speed_level, native_tune, llvm_include_arg,
                          sanitize_kind);
    if (!out_ast &&
        ny_try_restore_runtime_cache(cache_obj, out_runtime, root))
      return true;
    static char out_arg[PATH_MAX + 8];
    snprintf(out_arg, sizeof(out_arg), "/Fo%s", out_runtime);
    const char *const runtime_args[] = {cc,
                                        "/nologo",
                                        "/std:c11",
                                        debug ? "/Od" : "/Os",
                                        "/MD",
                                        "/Gy",
                                        "/Gw",
                                        "/D_CRT_SECURE_NO_WARNINGS",
                                        "/D_CRT_NONSTDC_NO_WARNINGS",
                                        "/DNYTRIX_RUNTIME_ONLY",
                                        include_arg,
                                        public_include_arg,
                                        llvm_include_arg,
                                        "/c",
                                        runtime_src,
                                        out_arg,
                                        profile ? "/Gh" : NULL,
                                        NULL};
    if (verbose_enabled >= 2) {
      fprintf(stderr, "[**] Spawning runtime build:");
      for (int j = 0; runtime_args[j]; j++)
        fprintf(stderr, " %s", runtime_args[j]);
      fprintf(stderr, "\n");
    }
    int rc = ny_exec_spawn(runtime_args);
    if (rc != 0) {
      NY_LOG_ERR("Runtime compilation failed (exit=%d)\n", rc);
      return false;
    }
    if (!out_ast)
      ny_update_runtime_cache(cache_obj, out_runtime);
    if (out_ast) {
      static char out_ast_arg[PATH_MAX + 8];
      snprintf(out_ast_arg, sizeof(out_ast_arg), "/Fo%s", out_ast);
      const char *const ast_args[] = {cc,
                                      "/nologo",
                                      "/std:c11",
                                      debug ? "/Od" : "/Os",
                                      "/MD",
                                      "/Gy",
                                      "/Gw",
                                      "/D_CRT_SECURE_NO_WARNINGS",
                                      "/D_CRT_NONSTDC_NO_WARNINGS",
                                      include_arg,
                                      public_include_arg,
                                      llvm_include_arg,
                                      "/c",
                                      ast_src,
                                      out_ast_arg,
                                      NULL};
      rc = ny_exec_spawn(ast_args);
      if (rc != 0) {
        NY_LOG_ERR("Runtime AST compilation failed (exit=%d)\n", rc);
        return false;
      }
    }
    return true;
  }
#endif
  snprintf(include_arg, sizeof(include_arg), "-I%s/src", root);
  snprintf(public_include_arg, sizeof(public_include_arg), "-I%s/src/include",
           root);
#ifdef _WIN32
  {
    const char *llvm_inc = find_llvm_include_dir();
    if (llvm_inc && *llvm_inc)
      snprintf(llvm_include_arg, sizeof(llvm_include_arg), "-I%s", llvm_inc);
    else
      snprintf(llvm_include_arg, sizeof(llvm_include_arg), "%s", include_arg);
  }
#else
  {
    const char *llvm_inc = find_llvm_include_dir();
    if (llvm_inc && *llvm_inc)
      snprintf(llvm_include_arg, sizeof(llvm_include_arg), "-I%s", llvm_inc);
    else
      snprintf(llvm_include_arg, sizeof(llvm_include_arg), "%s", include_arg);
  }
#endif
  ny_runtime_cache_path(cache_obj, sizeof(cache_obj), cc, root, debug,
                        speed_level, native_tune, llvm_include_arg,
                        sanitize_kind);
  if (!out_ast &&
      ny_try_restore_runtime_cache(cache_obj, out_runtime, root))
    return true;
  bool has_ccache = ny_builder_ccache_usable();
#if !defined(_WIN32)
  if (!out_ast) {
#else
  if (!msvc && !out_ast) {
#endif
    bool ok = ny_builder_compile_runtime_archive(
        cc, root, out_runtime, include_arg, public_include_arg,
        llvm_include_arg, dwarf_flag, debug, profile, speed_level, native_tune,
        target_windows, sanitize_kind, has_ccache);
    if (ok)
      ny_update_runtime_cache(cache_obj, out_runtime);
    return ok;
  }
#if defined(__APPLE__) || defined(_WIN32)
  const char *runtime_args[128];
  size_t ra_i = 0;
  if (has_ccache)
    runtime_args[ra_i++] = "ccache";
  runtime_args[ra_i++] = cc;
#ifdef _WIN32
  if (clang_target_arg)
    runtime_args[ra_i++] = clang_target_arg;
#endif
  runtime_args[ra_i++] = "-std=gnu11";
  runtime_args[ra_i++] = debug ? "-g3" : (speed_level >= 2 ? "-O3" : "-Os");
  runtime_args[ra_i++] = dwarf_flag;
  if (!debug && speed_level < 0) {
    runtime_args[ra_i++] = "-fno-unwind-tables";
    runtime_args[ra_i++] = "-fno-asynchronous-unwind-tables";
    runtime_args[ra_i++] = "-fno-ident";
  }
  runtime_args[ra_i++] = ny_runtime_frame_pointers(debug)
                              ? "-fno-omit-frame-pointer"
                              : "-fomit-frame-pointer";
  runtime_args[ra_i++] = ny_runtime_frame_pointers(debug)
                              ? "-fno-optimize-sibling-calls"
                              : "-foptimize-sibling-calls";
#if !defined(_WIN32)
  if (!debug && native_tune && !target_windows)
    runtime_args[ra_i++] = "-march=native";
#endif
#if defined(__arm__) && !defined(__aarch64__)
  runtime_args[ra_i++] = arm_float_abi_flag;
#endif
#if !defined(_WIN32)
  if (!target_windows)
    runtime_args[ra_i++] = "-fPIC";
#endif
  runtime_args[ra_i++] = "-fvisibility=hidden";
  runtime_args[ra_i++] = "-ffunction-sections";
  runtime_args[ra_i++] = "-fdata-sections";
#ifdef _WIN32
  runtime_args[ra_i++] = "-D_CRT_SECURE_NO_WARNINGS";
  runtime_args[ra_i++] = "-D_CRT_NONSTDC_NO_WARNINGS";
#endif
  runtime_args[ra_i++] = "-DNYTRIX_RUNTIME_ONLY";
  runtime_args[ra_i++] = include_arg;
  runtime_args[ra_i++] = public_include_arg;
  runtime_args[ra_i++] = llvm_include_arg;
#ifdef _WIN32
#endif
  if (sanitize_kind && *sanitize_kind) {
    static char sanitize_flag[64];
    snprintf(sanitize_flag, sizeof(sanitize_flag), "-fsanitize=%s",
             sanitize_kind);
    runtime_args[ra_i++] = sanitize_flag;
  }
  runtime_args[ra_i++] = "-c";
  runtime_args[ra_i++] = runtime_src;
  runtime_args[ra_i++] = "-o";
  runtime_args[ra_i++] = out_runtime;
  if (profile)
    runtime_args[ra_i++] = "-pg";
  runtime_args[ra_i] = NULL;
#else
  const char *runtime_args[128];
  size_t ra_i = 0;
  if (has_ccache)
    runtime_args[ra_i++] = "ccache";
  runtime_args[ra_i++] = cc;
  runtime_args[ra_i++] = "-std=gnu11";
  runtime_args[ra_i++] = debug ? "-g3" : (speed_level >= 2 ? "-O3" : "-Os");
  runtime_args[ra_i++] = dwarf_flag;
  if (!debug && speed_level < 0) {
    runtime_args[ra_i++] = "-fno-unwind-tables";
    runtime_args[ra_i++] = "-fno-asynchronous-unwind-tables";
    runtime_args[ra_i++] = "-fno-ident";
  }
  runtime_args[ra_i++] = ny_runtime_frame_pointers(debug)
                              ? "-fno-omit-frame-pointer"
                              : "-fomit-frame-pointer";
  runtime_args[ra_i++] = ny_runtime_frame_pointers(debug)
                              ? "-fno-optimize-sibling-calls"
                              : "-foptimize-sibling-calls";
  if (!debug && native_tune && !target_windows)
    runtime_args[ra_i++] = "-march=native";
#if defined(__arm__) && !defined(__aarch64__)
  runtime_args[ra_i++] = arm_float_abi_flag;
#endif
  if (!target_windows)
    runtime_args[ra_i++] =
        ny_env_enabled("NYTRIX_NO_PIE") ? "-fno-pie" : "-fPIE";
  runtime_args[ra_i++] = "-fvisibility=hidden";
  runtime_args[ra_i++] = "-ffunction-sections";
  runtime_args[ra_i++] = "-fdata-sections";
  runtime_args[ra_i++] = "-DNYTRIX_RUNTIME_ONLY";
  runtime_args[ra_i++] = include_arg;
  runtime_args[ra_i++] = public_include_arg;
  runtime_args[ra_i++] = llvm_include_arg;
  if (sanitize_kind && *sanitize_kind) {
    static char sanitize_flag[64];
    snprintf(sanitize_flag, sizeof(sanitize_flag), "-fsanitize=%s",
             sanitize_kind);
    runtime_args[ra_i++] = sanitize_flag;
  }
  runtime_args[ra_i++] = "-c";
  runtime_args[ra_i++] = runtime_src;
  runtime_args[ra_i++] = "-o";
  runtime_args[ra_i++] = out_runtime;
  if (profile)
    runtime_args[ra_i++] = "-pg";
  runtime_args[ra_i] = NULL;
#endif
  if (verbose_enabled >= 2) {
    fprintf(stderr, "[**] Spawning runtime build:");
    for (int j = 0; runtime_args[j]; j++)
      fprintf(stderr, " %s", runtime_args[j]);
    fprintf(stderr, "\n");
  }
  char *host_pool[16];
  size_t pool_len = 0;
  int rc = spawn_with_host_flags(runtime_args, getenv("NYTRIX_HOST_CFLAGS"),
                                 host_pool, &pool_len);
  ny_free_host_pool(host_pool, pool_len);
  if (rc != 0) {
    NY_LOG_ERR("Runtime compilation failed (exit=%d)\n", rc);
    return false;
  }
  if (!out_ast)
    ny_update_runtime_cache(cache_obj, out_runtime);
  if (out_ast) {
    const char *ast_args[128];
    size_t aa_i = 0;
    if (has_ccache)
      ast_args[aa_i++] = "ccache";
    ast_args[aa_i++] = cc;
#ifdef _WIN32
    if (clang_target_arg)
      ast_args[aa_i++] = clang_target_arg;
#endif
    ast_args[aa_i++] = "-std=gnu11";
    ast_args[aa_i++] = debug ? "-g3" : (speed_level >= 2 ? "-O3" : "-Os");
    ast_args[aa_i++] = dwarf_flag;
    if (!debug && speed_level < 0) {
      ast_args[aa_i++] = "-fno-unwind-tables";
      ast_args[aa_i++] = "-fno-asynchronous-unwind-tables";
      ast_args[aa_i++] = "-fno-ident";
    }
    ast_args[aa_i++] =
        debug ? "-fno-omit-frame-pointer" : "-fomit-frame-pointer";
    ast_args[aa_i++] =
        debug ? "-fno-optimize-sibling-calls" : "-foptimize-sibling-calls";
    if (!debug && native_tune && !target_windows)
      ast_args[aa_i++] = "-march=native";
#if defined(__arm__) && !defined(__aarch64__)
    ast_args[aa_i++] = arm_float_abi_flag;
#endif
#if !defined(_WIN32)
    if (!target_windows)
      ast_args[aa_i++] = "-fPIC";
#endif
    ast_args[aa_i++] = "-fvisibility=hidden";
    ast_args[aa_i++] = "-ffunction-sections";
    ast_args[aa_i++] = "-fdata-sections";
#ifdef _WIN32
    ast_args[aa_i++] = "-D_CRT_SECURE_NO_WARNINGS";
    ast_args[aa_i++] = "-D_CRT_NONSTDC_NO_WARNINGS";
#endif
    ast_args[aa_i++] = include_arg;
    ast_args[aa_i++] = public_include_arg;
    ast_args[aa_i++] = llvm_include_arg;
#ifdef _WIN32
#endif
    ast_args[aa_i++] = "-c";
    ast_args[aa_i++] = ast_src;
    ast_args[aa_i++] = "-o";
    ast_args[aa_i++] = out_ast;
    ast_args[aa_i] = NULL;
    char *ast_pool[16];
    size_t ast_pool_len = 0;
    rc = spawn_with_host_flags(ast_args, getenv("NYTRIX_HOST_CFLAGS"), ast_pool,
                               &ast_pool_len);
    ny_free_host_pool(ast_pool, ast_pool_len);
    if (rc != 0) {
      NY_LOG_ERR("Runtime AST compilation failed (exit=%d)\n", rc);
      return false;
    }
  }
  return true;
}

#if !defined(_WIN32) && !defined(__APPLE__)
/*
 * Optional foreign libraries at AOT link time.
 *
 * A module binds its C libraries with `#link` (GL, Vulkan, X11, Wayland,
 * FreeType, ...). On a host without one of them installed (a CI image, a
 * headless server) the whole link used to fail, although most programs that
 * import the UI stack never reach those calls. Like the JIT's missing-symbol
 * trap, drop the libraries the linker cannot find and define every symbol
 * left unresolved as a stub that names itself and aborts when called.
 * NYTRIX_LINK_STRICT_LIBS=1 restores the hard failure.
 */
static char **ny_link_search_dirs;
static size_t ny_link_search_dir_count;
static bool ny_link_search_dirs_ready;

static void ny_link_add_search_dir(const char *dir, size_t len) {
  if (!dir || len == 0)
    return;
  char **grown = realloc(ny_link_search_dirs,
                         (ny_link_search_dir_count + 1) * sizeof(*grown));
  if (!grown)
    return;
  ny_link_search_dirs = grown;
  char *copy = malloc(len + 1);
  if (!copy)
    return;
  memcpy(copy, dir, len);
  copy[len] = '\0';
  ny_link_search_dirs[ny_link_search_dir_count++] = copy;
}

static void ny_link_add_search_path_list(const char *list) {
  for (const char *p = list; p && *p;) {
    const char *end = strchr(p, ':');
    size_t len = end ? (size_t)(end - p) : strlen(p);
    /*
     * gcc prints "=/usr/lib" for sysroot-relative entries.
     */
    if (len > 0 && p[0] == '=') {
      ++p;
      --len;
    }
    ny_link_add_search_dir(p, len);
    p = end ? end + 1 : NULL;
  }
}

static void ny_link_load_search_dirs(const char *cc) {
  if (ny_link_search_dirs_ready)
    return;
  ny_link_search_dirs_ready = true;
  const char *const argv[] = {cc, "-print-search-dirs", NULL};
  char *out = NULL;
  if (ny_process_capture(argv, &out, true) == 0 && out) {
    for (char *line = out; line && *line;) {
      char *next = strchr(line, '\n');
      if (next)
        *next++ = '\0';
      if (strncmp(line, "libraries: ", 11) == 0)
        ny_link_add_search_path_list(line + 11);
      line = next;
    }
  }
  free(out);
  ny_link_add_search_path_list(getenv("LIBRARY_PATH"));
  static const char *const fallback[] = {
      "/usr/lib", "/usr/lib64", "/lib", "/lib64", "/usr/local/lib",
      "/usr/lib/x86_64-linux-gnu", "/usr/lib/aarch64-linux-gnu"};
  for (size_t i = 0; i < sizeof(fallback) / sizeof(fallback[0]); ++i)
    ny_link_add_search_dir(fallback[i], strlen(fallback[i]));
}

static bool ny_link_lib_in_dir(const char *dir, const char *name) {
  char path[PATH_MAX];
  static const char *const suffixes[] = {".so", ".a"};
  for (size_t i = 0; i < sizeof(suffixes) / sizeof(suffixes[0]); ++i) {
    int n = snprintf(path, sizeof(path), "%s/lib%s%s", dir, name, suffixes[i]);
    if (n > 0 && (size_t)n < sizeof(path) && ny_access(path, F_OK) == 0)
      return true;
  }
  return false;
}

/*
 * Library name of a `-lNAME`, bare `NAME` or `libNAME.so[.N]` entry, copied
 * into `out`; false for anything else (paths, other flags), which is kept
 * untouched.
 */
static bool ny_link_entry_lib_name(const char *lib, char *out, size_t cap) {
  if (!lib || !*lib || strchr(lib, '/') || strchr(lib, '\\') ||
      strchr(lib, ' ') || strchr(lib, ':'))
    return false;
  const char *name = lib;
  size_t len = 0;
  if (strncmp(lib, "-l", 2) == 0) {
    name = lib + 2;
    len = strlen(name);
    if (strchr(name, '.'))
      return false;
  } else if (lib[0] == '-') {
    return false;
  } else if (strncmp(lib, "lib", 3) == 0 && strstr(lib, ".so")) {
    name = lib + 3;
    len = (size_t)(strstr(lib, ".so") - name);
  } else if (!strchr(lib, '.')) {
    len = strlen(name);
  } else {
    return false;
  }
  if (len == 0 || len >= cap)
    return false;
  memcpy(out, name, len);
  out[len] = '\0';
  return true;
}

static bool ny_link_lib_available(const char *cc, const char *name,
                                  const char *const link_dirs[],
                                  size_t link_dir_count) {
  /*
   * The C runtime itself is never optional.
   */
  static const char *const system_libs[] = {"c", "m", "dl", "pthread", "rt",
                                            "util", "gcc", "gcc_s"};
  for (size_t i = 0; i < sizeof(system_libs) / sizeof(system_libs[0]); ++i)
    if (strcmp(name, system_libs[i]) == 0)
      return true;
  for (size_t i = 0; i < link_dir_count; ++i) {
    const char *dir = link_dirs[i];
    if (dir && strncmp(dir, "-L", 2) == 0)
      dir += 2;
    if (dir && *dir && ny_link_lib_in_dir(dir, name))
      return true;
  }
  ny_link_load_search_dirs(cc);
  for (size_t i = 0; i < ny_link_search_dir_count; ++i)
    if (ny_link_lib_in_dir(ny_link_search_dirs[i], name))
      return true;
  return false;
}

/*
 * A linker symbol the stub file can define through an asm label: letters,
 * digits and `_ . $` (module-qualified externs look like `mod.fn`).
 */
static bool ny_link_symbol_is_plain(const char *s, size_t len) {
  if (len == 0 || len > 200)
    return false;
  for (size_t i = 0; i < len; ++i) {
    char c = s[i];
    if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
          (c >= '0' && c <= '9') || c == '_' || c == '.' || c == '$'))
      return false;
  }
  return true;
}

static bool ny_link_symbol_is_internal(const char *s, size_t len) {
  static const char *const prefixes[] = {"ny_", "rt_", "__ny", "_ny", "__rt",
                                         "core."};
  for (size_t i = 0; i < sizeof(prefixes) / sizeof(prefixes[0]); ++i) {
    size_t n = strlen(prefixes[i]);
    if (len >= n && strncmp(s, prefixes[i], n) == 0)
      return true;
  }
  return false;
}

/*
 * Collect unresolved symbol names from GNU ld ("undefined reference to
 * `sym'") and lld ("undefined symbol: sym") diagnostics, deduplicated.
 */
static size_t ny_link_collect_undefined(const char *text, char ***out) {
  char **names = NULL;
  size_t count = 0;
  for (const char *p = text; p && *p;) {
    const char *start = NULL;
    const char *end = NULL;
    const char *gnu = strstr(p, "undefined reference to `");
    const char *lld = strstr(p, "undefined symbol: ");
    if (gnu && (!lld || gnu < lld)) {
      start = gnu + strlen("undefined reference to `");
      end = strchr(start, '\'');
    } else if (lld) {
      start = lld + strlen("undefined symbol: ");
      end = start;
      while (*end && *end != '\n' && *end != '\r' && *end != ' ')
        ++end;
    }
    if (!start || !end) {
      break;
    }
    size_t len = (size_t)(end - start);
    if (ny_link_symbol_is_plain(start, len) &&
        !ny_link_symbol_is_internal(start, len)) {
      bool seen = false;
      for (size_t i = 0; i < count && !seen; ++i)
        seen = strlen(names[i]) == len && strncmp(names[i], start, len) == 0;
      if (!seen) {
        char **grown = realloc(names, (count + 1) * sizeof(*grown));
        char *copy = grown ? malloc(len + 1) : NULL;
        if (grown)
          names = grown;
        if (copy) {
          memcpy(copy, start, len);
          copy[len] = '\0';
          names[count++] = copy;
        }
      }
    }
    p = *end ? end + 1 : end;
  }
  *out = names;
  return count;
}

static char *ny_link_read_file(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f)
    return NULL;
  size_t cap = 4096, len = 0;
  char *buf = malloc(cap);
  while (buf) {
    if (len + 1024 > cap) {
      char *grown = realloc(buf, cap * 2);
      if (!grown) {
        free(buf);
        buf = NULL;
        break;
      }
      buf = grown;
      cap *= 2;
    }
    size_t n = fread(buf + len, 1, cap - len - 1, f);
    if (n == 0)
      break;
    len += n;
  }
  fclose(f);
  if (buf)
    buf[len] = '\0';
  return buf;
}
#endif

static bool ny_builder_link_impl(
    const char *cc, const char *obj_path, const char *runtime_obj,
    const char *runtime_ast_obj, const char *const extra_objs[],
    size_t extra_count, const char *const link_dirs[], size_t link_dir_count,
    const char *const link_libs[], size_t link_lib_count,
    const char *output_path, bool link_strip, bool strip_unwind, bool debug,
    bool profile, const char *sanitize_kind) {
#define NY_MAX_LINK_ARGS 128
  const char *argv[NY_MAX_LINK_ARGS];
  size_t idx = 0;
  bool target_windows = ny_builder_target_is_windows();
#if defined(__arm__) && !defined(__aarch64__)
  const char *arm_float_abi_flag = ny_builder_arm_float_abi_flag();
#endif
#ifdef _WIN32
  (void)target_windows;
  (void)link_strip;
  bool msvc = is_msvc_cc(cc);
  if (msvc) {
    char *dyn_args[NY_MAX_LINK_ARGS];
    size_t dyn_count = 0;
    static char out_arg[PATH_MAX + 8];
    snprintf(out_arg, sizeof(out_arg), "/Fe:%s", output_path);
    argv[idx++] = cc;
    argv[idx++] = "/nologo";
    if (debug)
      argv[idx++] = "/DEBUG";
    argv[idx++] = obj_path;
    if (runtime_obj)
      argv[idx++] = runtime_obj;
    if (runtime_ast_obj)
      argv[idx++] = runtime_ast_obj;
    for (size_t i = 0; i < extra_count && idx + 8 < NY_MAX_LINK_ARGS; ++i) {
      argv[idx++] = extra_objs[i];
    }
    argv[idx++] = out_arg;
    argv[idx++] = "/link";
    argv[idx++] = "/OPT:REF";
    argv[idx++] = "/OPT:ICF";
    for (size_t i = 0; i < link_dir_count && idx + 2 < NY_MAX_LINK_ARGS; ++i) {
      const char *ld = link_dirs[i];
      if (!ld)
        continue;
      if (strncmp(ld, "/LIBPATH:", 9) == 0) {
        argv[idx++] = ld;
      } else if (ld[0] == '-' && ld[1] == 'L') {
        if (dyn_count >= sizeof(dyn_args) / sizeof(dyn_args[0]))
          break;
        char tmp[PATH_MAX + 16];
        snprintf(tmp, sizeof(tmp), "/LIBPATH:%s", ld + 2);
        dyn_args[dyn_count] = ny_strdup(tmp);
        argv[idx++] = dyn_args[dyn_count++];
      } else if (ny_path_like(ld)) {
        if (dyn_count >= sizeof(dyn_args) / sizeof(dyn_args[0]))
          break;
        char tmp[PATH_MAX + 16];
        snprintf(tmp, sizeof(tmp), "/LIBPATH:%s", ld);
        dyn_args[dyn_count] = ny_strdup(tmp);
        argv[idx++] = dyn_args[dyn_count++];
      } else {
        argv[idx++] = ld;
      }
    }
    for (size_t i = 0; i < link_lib_count && idx + 2 < NY_MAX_LINK_ARGS; ++i) {
      const char *lib = link_libs[i];
      if (!lib)
        continue;
      if (strncmp(lib, "/DEFAULTLIB:", 12) == 0) {
        argv[idx++] = lib;
      } else if (lib[0] == '-' && lib[1] != 'l') {
        argv[idx++] = lib;
      } else if (lib[0] == '-' && lib[1] == 'l') {
        if (dyn_count >= sizeof(dyn_args) / sizeof(dyn_args[0]))
          break;
        char tmp[PATH_MAX];
        snprintf(tmp, sizeof(tmp), "%s.lib", lib + 2);
        dyn_args[dyn_count] = ny_strdup(tmp);
        argv[idx++] = dyn_args[dyn_count++];
      } else if (has_ext(lib, ".lib") || has_ext(lib, ".obj") ||
                 has_ext(lib, ".dll") || ny_path_like(lib)) {
        argv[idx++] = lib;
      } else {
        if (dyn_count >= sizeof(dyn_args) / sizeof(dyn_args[0]))
          break;
        char tmp[PATH_MAX];
        snprintf(tmp, sizeof(tmp), "%s.lib", lib);
        dyn_args[dyn_count] = ny_strdup(tmp);
        argv[idx++] = dyn_args[dyn_count++];
      }
    }
    argv[idx++] = "ws2_32.lib";
    argv[idx++] = "libcurl.lib";
    argv[idx] = NULL;
    int rc = ny_exec_spawn(argv);
    for (size_t i = 0; i < dyn_count; i++)
      free(dyn_args[i]);
    if (rc != 0) {
      NY_LOG_ERR("Linking failed (exit=%d)\n", rc);
      return false;
    }
    return true;
  }
#endif
  argv[idx++] = cc;
#ifdef _WIN32
  const char *clang_target_arg = ny_win_clang_target_arg(cc);
  if (clang_target_arg && idx + 1 < NY_MAX_LINK_ARGS)
    argv[idx++] = clang_target_arg;
#endif
  if (debug)
    argv[idx++] = "-g3";
  if (profile)
    argv[idx++] = "-pg";
#if !defined(__APPLE__) && !defined(_WIN32)
  if (!target_windows) {
    const char *linker = getenv("NYTRIX_LINKER");
    if (linker && strcmp(linker, "mold") == 0) {
      argv[idx++] = "-fuse-ld=mold";
    } else if (linker && strcmp(linker, "lld") == 0) {
      argv[idx++] = "-fuse-ld=lld";
    } else if (linker && strcmp(linker, "system") == 0) {
      if (verbose_enabled >= 2)
        NY_LOG_V2("Using default system linker.\n");
    } else if (linker && *linker) {
      NY_LOG_ERR("NYTRIX_LINKER must be system, lld, or mold (got '%s')\n",
                 linker);
      return false;
    } else {
      const char *auto_ld = ny_auto_linker_flag();
      if (auto_ld) {
        argv[idx++] = auto_ld;
      } else if (verbose_enabled >= 2) {
        NY_LOG_V2("Using default system linker.\n");
      }
    }
  }
#endif
#if !defined(_WIN32)
  if (!target_windows) {
    /*
     * The emitted Ny object carries PC32 relocations against libc symbols
     * from .text (the NYIR encoders are not PIE-aware), which previously
     * linked only by producing a fragile DT_TEXTREL PIE.  Generated-code
     * executables therefore link as non-PIE by default; NYTRIX_PIE opts
     * back in and NYTRIX_NO_PIE remains accepted for compatibility.
     */
    if (ny_env_enabled("NYTRIX_PIE") ||
        (sanitize_kind && (strcmp(sanitize_kind, "memory") == 0 ||
                           strcmp(sanitize_kind, "thread") == 0))) {
      argv[idx++] = "-fPIE";
      argv[idx++] = "-Wl,-pie";
    } else {
      argv[idx++] = "-no-pie";
    }
  }
#endif
  argv[idx++] = obj_path;
#if defined(__arm__) && !defined(__aarch64__)
  argv[idx++] = arm_float_abi_flag;
#endif
  if (runtime_obj)
    argv[idx++] = runtime_obj;
  if (runtime_ast_obj)
    argv[idx++] = runtime_ast_obj;
  const char *shared_rt_path = NULL;

  if (runtime_obj) {
    const char *dot = strrchr(runtime_obj, '.');
    if (dot && strcmp(dot, ".so") == 0) {
      shared_rt_path = runtime_obj;
    }
  }
  for (size_t i = 0; i < extra_count; ++i) {
    if (idx + 12 >= NY_MAX_LINK_ARGS)
      break;
    argv[idx++] = extra_objs[i];
    if (!shared_rt_path) {
      const char *p = extra_objs[i];
      const char *dot = strrchr(p, '.');
      if (dot && strcmp(dot, ".so") == 0) {
        shared_rt_path = p;
      }
    }
  }
  for (size_t i = 0; i < link_dir_count; ++i) {
    if (idx + 1 >= NY_MAX_LINK_ARGS)
      break;
    argv[idx++] = link_dirs[i];
  }
#if !defined(__APPLE__) && !defined(_WIN32)
  if (!target_windows)
    argv[idx++] = debug ? "-Wl,--build-id" : "-Wl,--build-id=none";
  argv[idx++] = "-Wl,--gc-sections";
  /*
   * `use core` transitively #links libcurl (and its ~25 dependencies) even
   * for programs that never call it. Dropping unreferenced DT_NEEDED entries
   * cuts startup from ~7M instructions / 300 syscalls to ~0.5M / 65.
   * NYTRIX_NO_AS_NEEDED restores the old behavior for dlsym-only consumers.
   */
  if (!target_windows && !ny_env_enabled("NYTRIX_NO_AS_NEEDED"))
    argv[idx++] = "-Wl,--as-needed";
  if (link_strip)
    argv[idx++] = "-Wl,--strip-all";
#elif defined(__APPLE__)
  argv[idx++] = "-Wl,-dead_strip";
  if (link_strip)
    argv[idx++] = "-Wl,-x";
#elif defined(_WIN32)
  argv[idx++] = "-Wl,--gc-sections";
#endif
  if (shared_rt_path) {
#ifndef _WIN32
    if (!target_windows) {
      static char rpath_buf[PATH_MAX];
      const char *slash = strrchr(shared_rt_path, '/');
      if (slash) {
        size_t len = (size_t)(slash - shared_rt_path);
        if (len >= sizeof(rpath_buf))
          len = sizeof(rpath_buf) - 1;
        memcpy(rpath_buf, shared_rt_path, len);
        rpath_buf[len] = '\0';
        static char rpath_arg[PATH_MAX + 16];
#ifdef __APPLE__
        snprintf(rpath_arg, sizeof(rpath_arg), "-Wl,-rpath,%s", rpath_buf);
#else
        snprintf(rpath_arg, sizeof(rpath_arg), "-Wl,-rpath,%s", rpath_buf);
#endif
        argv[idx++] = rpath_arg;
      }
    }
#endif
  }
  if (sanitize_kind && *sanitize_kind && idx + 1 < NY_MAX_LINK_ARGS) {
    static char sanitize_flag[64];
    snprintf(sanitize_flag, sizeof(sanitize_flag), "-fsanitize=%s",
             sanitize_kind);
    argv[idx++] = sanitize_flag;
  }
  argv[idx++] = "-o";
  argv[idx++] = output_path;
#ifndef _WIN32

#endif
#ifdef _WIN32

#endif
  char *shared_buf = NULL;
  char *shared_lib_copies[16] = {NULL};
  size_t shared_lib_copy_count = 0;
  char *custom_link_arg_copies[16] = {NULL};
  size_t custom_link_arg_copy_count = 0;
  const char *shared_env = getenv("NYTRIX_SHARED_LIBS");
  const char *shared_libs[16];
  size_t shared_count = 0;
  if (shared_env) {
    shared_buf = ny_strdup(shared_env);
    if (shared_buf) {
      char *token_t = strtok(shared_buf, ":, ");
      while (token_t && shared_count < 16) {
        shared_libs[shared_count++] = token_t;
        token_t = strtok(NULL, ":, ");
      }
    }
  }
  for (size_t i = 0; i < shared_count; ++i) {
    const char *lib = shared_libs[i];

    if (lib[0] == '-' && lib[1] == 'l') {
      argv[idx++] = lib;
    } else if (strchr(lib, '/')) {
      argv[idx++] = lib;
    } else {
      char buf[64];
      snprintf(buf, sizeof(buf), "-l%s", lib);
      char *copy = ny_strdup(buf);
      argv[idx++] = copy;
      shared_lib_copies[shared_lib_copy_count++] = copy;
    }
  }

  char link_buf_storage[64][64];
  size_t link_buf_idx = 0;
  char *ensured_libs[64] = {NULL};
  size_t ensured_lib_count = 0;
  for (size_t i = 0; i < link_lib_count; ++i) {
    if (idx + 1 >= NY_MAX_LINK_ARGS)
      break;
    const char *lib = link_libs[i];
    if (lib &&
        ensured_lib_count < sizeof(ensured_libs) / sizeof(ensured_libs[0])) {
      char *resolved = ny_ensure_shared_lib(lib);
      if (resolved) {
        ensured_libs[ensured_lib_count++] = resolved;
        lib = resolved;
      }
    }
    bool use_gnu_link_names = target_windows;
#ifdef _WIN32
    use_gnu_link_names = !is_msvc_cc(cc);
#endif
    if (use_gnu_link_names && lib && !strchr(lib, '/') &&
        !strchr(lib, '\\') &&
        !(isalpha((unsigned char)lib[0]) && lib[1] == ':')) {
      const char *name = lib;
      if (name[0] == '-' && name[1] == 'l')
        name += 2;
      size_t full_name_len = strlen(name);
      if (full_name_len >= 4 && name[full_name_len - 4] == '.' &&
          tolower((unsigned char)name[full_name_len - 3]) == 'l' &&
          tolower((unsigned char)name[full_name_len - 2]) == 'i' &&
          tolower((unsigned char)name[full_name_len - 1]) == 'b') {
        size_t name_len = full_name_len - 4;
        if (name_len >= 3 && strncmp(name, "lib", 3) == 0) {
          name += 3;
          name_len -= 3;
        }
        if (name_len > 0 && name_len < 64 &&
            link_buf_idx <
                sizeof(link_buf_storage) / sizeof(link_buf_storage[0])) {
          snprintf(link_buf_storage[link_buf_idx], 64, "-l%.*s",
                   (int)name_len, name);
          argv[idx++] = link_buf_storage[link_buf_idx++];
          continue;
        }
      }
    }
    if (lib && strncmp(lib, "-llib", 5) == 0) {
      const char *base = lib + 5;
      size_t blen = strlen(base);
      const char *dot = strstr(base, ".so");
#ifdef __APPLE__
      const char *dylib = strstr(base, ".dylib");
      if (dylib && dylib > base && (!dot || dylib < dot))
        dot = dylib;
#endif
      if (dot && dot > base)
        blen = (size_t)(dot - base);
      if (blen > 0 && blen < 64 &&
          link_buf_idx <
              sizeof(link_buf_storage) / sizeof(link_buf_storage[0])) {
        snprintf(link_buf_storage[link_buf_idx], 64, "-l%.*s", (int)blen, base);
        argv[idx++] = link_buf_storage[link_buf_idx++];
        continue;
      }
    }
    if (lib && lib[0] == '-' && strpbrk(lib, " \t") != NULL) {
      append_link_arg_preserving_custom(
          lib, argv, &idx, NY_MAX_LINK_ARGS, custom_link_arg_copies,
          &custom_link_arg_copy_count,
          sizeof(custom_link_arg_copies) / sizeof(custom_link_arg_copies[0]));
      continue;
    }
    if (lib && strncmp(lib, "lib", 3) == 0) {
      const char *base = lib + 3;
      size_t blen = strlen(base);
      const char *dot = strstr(base, ".so");
#ifdef __APPLE__
      const char *dylib = strstr(base, ".dylib");
      if (dylib && dylib > base && (!dot || dylib < dot))
        dot = dylib;
#endif
      if (dot && dot > base)
        blen = (size_t)(dot - base);
      if (blen > 0 && blen < 64 &&
          link_buf_idx <
              sizeof(link_buf_storage) / sizeof(link_buf_storage[0])) {
        snprintf(link_buf_storage[link_buf_idx], 64, "-l%.*s", (int)blen, base);
        argv[idx++] = link_buf_storage[link_buf_idx++];
        continue;
      }
    }
    if (lib && lib[0] != '-' && !strchr(lib, '/') && !strchr(lib, '\\') &&
        !(isalpha((unsigned char)lib[0]) && lib[1] == ':') &&
        link_buf_idx < sizeof(link_buf_storage) / sizeof(link_buf_storage[0])) {
      snprintf(link_buf_storage[link_buf_idx], 64, "-l%s", lib);
      argv[idx++] = link_buf_storage[link_buf_idx++];
      continue;
    }
#if !defined(_WIN32) && !defined(__APPLE__)
    /*
     * A shared object linked by path (`#link "../x/libfoo.so"`) is recorded
     * by soname only; give the executable an rpath to its directory or it
     * fails to start outside that directory.
     */
    if (lib && lib[0] != '-' && strchr(lib, '/') && strstr(lib, ".so") &&
        idx + 2 < NY_MAX_LINK_ARGS &&
        custom_link_arg_copy_count <
            sizeof(custom_link_arg_copies) / sizeof(custom_link_arg_copies[0])) {
      char resolved[PATH_MAX];
      const char *full = realpath(lib, resolved) ? resolved : lib;
      const char *slash = strrchr(full, '/');
      size_t dir_len = slash ? (size_t)(slash - full) : 0;
      char *rpath = dir_len ? (char *)malloc(dir_len + 16) : NULL;
      if (rpath) {
        snprintf(rpath, dir_len + 16, "-Wl,-rpath,%.*s", (int)dir_len, full);
        custom_link_arg_copies[custom_link_arg_copy_count++] = rpath;
        argv[idx++] = rpath;
      }
    }
#endif
    append_link_arg_preserving_custom(
        lib, argv, &idx, NY_MAX_LINK_ARGS, custom_link_arg_copies,
        &custom_link_arg_copy_count,
        sizeof(custom_link_arg_copies) / sizeof(custom_link_arg_copies[0]));
  }
#if !defined(_WIN32)
  bool has_z = false;
#if !defined(__APPLE__)
  bool has_dl = false;
#endif
  bool has_pthread = false;
#if !defined(__APPLE__)
  bool has_util = false;
#endif
  for (size_t i = 0; i < link_lib_count; ++i) {
    const char *lib = link_libs[i];
    if (!lib)
      continue;
    if (strcmp(lib, "-lz") == 0 || strcmp(lib, "z") == 0 ||
        strstr(lib, "/libz.") != NULL)
      has_z = true;
    else if (strcmp(lib, "-ldl") == 0 || strcmp(lib, "dl") == 0 ||
             strstr(lib, "/libdl.") != NULL) {
#if !defined(__APPLE__)
      has_dl = true;
#endif
    } else if (strcmp(lib, "-lpthread") == 0 || strcmp(lib, "pthread") == 0 ||
               strstr(lib, "/libpthread.") != NULL)
      has_pthread = true;
#if !defined(__APPLE__)
    else if (strcmp(lib, "-lutil") == 0 || strcmp(lib, "util") == 0 ||
             strstr(lib, "/libutil.") != NULL)
      has_util = true;
#endif
  }
#endif

#if defined(_WIN32)
  if (idx + 1 < NY_MAX_LINK_ARGS)
    argv[idx++] = "-lz";
  if (idx + 1 < NY_MAX_LINK_ARGS)
    argv[idx++] = "-lws2_32";
#endif
#if !defined(_WIN32)
  if (target_windows) {
    if (!has_z && idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-lz";
    if (idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-lws2_32";
  } else {
    if (!has_z && idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-lz";
    /*
     * No -lm fallback: the runtime binds libm on first use (lazym.c), so an
     * integer-only program has nothing left to resolve against it. Explicit
     * libm requests were already preserved in link_libs. Passing -lm here put
     * libm.so.6 in DT_NEEDED of every AOT binary.
     */
#if !defined(__APPLE__)
    if (!has_dl && idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-ldl";
    if (!has_util && idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-lutil";
#endif
    if (!has_pthread && idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-lpthread";
  }
  if (!target_windows && ny_env_enabled("NYTRIX_LINK_UI_DEFAULTS")) {
    bool has_x11 = false;
    bool has_wayland_client = false;
    bool has_wayland_cursor = false;
    bool has_xkbcommon = false;
    bool has_xrandr = false;
    bool has_xi = false;
    bool has_xext = false;
    for (size_t i = 0; i < link_lib_count; ++i) {
      const char *lib = link_libs[i];
      if (!lib)
        continue;
      if (strstr(lib, "X11") != NULL || strcmp(lib, "-lX11") == 0)
        has_x11 = true;
      if (strstr(lib, "wayland-client") != NULL)
        has_wayland_client = true;
      if (strstr(lib, "wayland-cursor") != NULL)
        has_wayland_cursor = true;
      if (strstr(lib, "xkbcommon") != NULL)
        has_xkbcommon = true;
      if (strstr(lib, "Xrandr") != NULL || strcmp(lib, "-lXrandr") == 0)
        has_xrandr = true;
      if (strstr(lib, "Xi") != NULL || strcmp(lib, "-lXi") == 0)
        has_xi = true;
      if (strstr(lib, "Xext") != NULL || strcmp(lib, "-lXext") == 0)
        has_xext = true;
    }
    if (!has_x11 && idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-lX11";
    if (!has_wayland_client && idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-lwayland-client";
    if (!has_wayland_cursor && idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-lwayland-cursor";
    if (!has_xkbcommon && idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-lxkbcommon";
    if (!has_xrandr && idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-lXrandr";
    if (!has_xi && idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-lXi";
    if (!has_xext && idx + 1 < NY_MAX_LINK_ARGS)
      argv[idx++] = "-lXext";
  }
#endif
  argv[idx] = NULL;
  char *host_pool[16];
  size_t pool_len = 0;
  int rc = spawn_with_host_flags_for_sanitizer(
      argv, getenv("NYTRIX_HOST_LDFLAGS"), sanitize_kind, host_pool, &pool_len);
  ny_free_host_pool(host_pool, pool_len);
  for (size_t i = 0; i < shared_lib_copy_count; i++)
    free(shared_lib_copies[i]);
  for (size_t i = 0; i < custom_link_arg_copy_count; i++)
    free(custom_link_arg_copies[i]);
  for (size_t i = 0; i < ensured_lib_count; i++)
    free(ensured_libs[i]);
  if (shared_buf)
    free(shared_buf);
  if (rc != 0) {
    NY_LOG_ERR("Linking failed (exit=%d)\n", rc);
    return false;
  }
#if !defined(_WIN32) && !defined(__APPLE__)
  if (strip_unwind && !target_windows) {
    const char *const strip_argv[] = {"strip",
                                      "--remove-section=.eh_frame",
                                      "--remove-section=.eh_frame_hdr",
                                      "--remove-section=.sframe",
                                      "--remove-section=.comment",
                                      output_path,
                                      NULL};
    rc = ny_exec_spawn(strip_argv);
    if (rc != 0) {
      NY_LOG_ERR("Removing release unwind metadata from %s failed (exit=%d)\n",
                 output_path, rc);
      return false;
    }
  }
#else
  (void)strip_unwind;
#endif
#ifdef _WIN32
  ny_win_copy_aot_runtime_dlls(output_path);
#endif
  return true;
}

#if !defined(_WIN32) && !defined(__APPLE__)
static bool ny_builder_link_optional(
    const char *cc, const char *obj_path, const char *runtime_obj,
    const char *runtime_ast_obj, const char *const extra_objs[],
    size_t extra_count, const char *const link_dirs[], size_t link_dir_count,
    const char *const kept_libs[], size_t kept_count, const char *dropped,
    const char *output_path, bool link_strip, bool strip_unwind, bool debug,
    bool profile, const char *sanitize_kind) {
  char probe_out[PATH_MAX], log_path[PATH_MAX], stub_c[PATH_MAX],
      stub_o[PATH_MAX];
  if (snprintf(probe_out, sizeof(probe_out), "%s.nyprobe", output_path) >=
          (int)sizeof(probe_out) ||
      snprintf(log_path, sizeof(log_path), "%s.nyprobe.log", output_path) >=
          (int)sizeof(log_path) ||
      snprintf(stub_c, sizeof(stub_c), "%s.nystub.c", output_path) >=
          (int)sizeof(stub_c) ||
      snprintf(stub_o, sizeof(stub_o), "%s.nystub.o", output_path) >=
          (int)sizeof(stub_o))
    return false;

  /*
   * Probe link: the linker lists what the dropped libraries would have
   * provided. Its diagnostics go to a log, not the user's terminal.
   */
  const char **probe_libs = malloc((kept_count + 1) * sizeof(*probe_libs));
  if (!probe_libs)
    return false;
  for (size_t i = 0; i < kept_count; ++i)
    probe_libs[i] = kept_libs[i];
  probe_libs[kept_count] = "-Wl,--warn-unresolved-symbols";
  fflush(stderr);
  int saved_stderr = dup(STDERR_FILENO);
  int log_fd = open(log_path, O_WRONLY | O_CREAT | O_TRUNC, 0600);
  if (saved_stderr >= 0 && log_fd >= 0)
    dup2(log_fd, STDERR_FILENO);
  if (log_fd >= 0)
    close(log_fd);
  bool probe_ok = ny_builder_link_impl(
      cc, obj_path, runtime_obj, runtime_ast_obj, extra_objs, extra_count,
      link_dirs, link_dir_count, probe_libs, kept_count + 1, probe_out, false,
      false, false, false, sanitize_kind);
  fflush(stderr);
  if (saved_stderr >= 0) {
    dup2(saved_stderr, STDERR_FILENO);
    close(saved_stderr);
  }
  free(probe_libs);
  remove(probe_out);
  char *log = ny_link_read_file(log_path);
  remove(log_path);
  char **symbols = NULL;
  size_t symbol_count = log ? ny_link_collect_undefined(log, &symbols) : 0;
  if (symbol_count == 0) {
    /*
     * Nothing came from the dropped libraries: link as is, or report the
     * probe's real failure.
     */
    if (!probe_ok && log)
      fputs(log, stderr);
    free(log);
    free(symbols);
    return probe_ok && ny_builder_link_impl(
                           cc, obj_path, runtime_obj, runtime_ast_obj,
                           extra_objs, extra_count, link_dirs, link_dir_count,
                           kept_libs, kept_count, output_path, link_strip,
                           strip_unwind, debug, profile, sanitize_kind);
  }
  free(log);

  bool ok = false;
  FILE *stub = fopen(stub_c, "wb");
  if (stub) {
    fprintf(stub,
            "#include <stdio.h>\n#include <stdlib.h>\n"
            "static void ny_missing_foreign(const char *name) {\n"
            "  fprintf(stderr, \"%%s: called %%s, but its library (%s) was "
            "not installed when this program was built\\n\", "
            "\"nytrix\", name);\n"
            "  fflush(stderr);\n  abort();\n}\n",
            dropped);
    /*
     * asm labels name each stub exactly as the linker spells it.
     */
    for (size_t i = 0; i < symbol_count; ++i)
      fprintf(stub,
              "void ny_missing_stub_%zu(void) __asm__(\"%s\");\n"
              "void ny_missing_stub_%zu(void) { "
              "ny_missing_foreign(\"%s\"); }\n",
              i, symbols[i], i, symbols[i]);
    ok = fclose(stub) == 0;
  }
  if (ok) {
    const char *const cc_argv[] = {cc,     "-c", "-fPIC", "-O1", "-w",
                                   stub_c, "-o", stub_o,  NULL};
    ok = ny_exec_spawn(cc_argv) == 0;
  }
  if (ok) {
    const char **objs = malloc((extra_count + 1) * sizeof(*objs));
    ok = objs != NULL;
    if (ok) {
      for (size_t i = 0; i < extra_count; ++i)
        objs[i] = extra_objs[i];
      objs[extra_count] = stub_o;
      ok = ny_builder_link_impl(cc, obj_path, runtime_obj, runtime_ast_obj,
                                objs, extra_count + 1, link_dirs,
                                link_dir_count, kept_libs, kept_count,
                                output_path, link_strip, strip_unwind, debug,
                                profile, sanitize_kind);
      free(objs);
    }
  }
  if (ok && ny_env_enabled("NYTRIX_TRACE_LINK"))
    fprintf(stderr,
            "link: optional libraries not installed (%s); %zu foreign "
            "symbols abort when called\n",
            dropped, symbol_count);
  remove(stub_c);
  remove(stub_o);
  for (size_t i = 0; i < symbol_count; ++i)
    free(symbols[i]);
  free(symbols);
  return ok;
}
#endif

bool ny_builder_link(const char *cc, const char *obj_path,
                     const char *runtime_obj, const char *runtime_ast_obj,
                     const char *const extra_objs[], size_t extra_count,
                     const char *const link_dirs[], size_t link_dir_count,
                     const char *const link_libs[], size_t link_lib_count,
                     const char *output_path, bool link_strip,
                     bool strip_unwind, bool debug, bool profile,
                     const char *sanitize_kind) {
#if !defined(_WIN32) && !defined(__APPLE__)
  if (link_lib_count > 0 && cc && !ny_builder_target_is_windows() &&
      !ny_env_enabled("NYTRIX_LINK_STRICT_LIBS")) {
    const char **kept = malloc(link_lib_count * sizeof(*kept));
    if (kept) {
      size_t kept_count = 0;
      char dropped[512] = {0};
      size_t dropped_len = 0;
      for (size_t i = 0; i < link_lib_count; ++i) {
        char name[128];
        if (ny_link_entry_lib_name(link_libs[i], name, sizeof(name)) &&
            !ny_link_lib_available(cc, name, link_dirs, link_dir_count)) {
          int n = snprintf(dropped + dropped_len, sizeof(dropped) - dropped_len,
                           "%s%s", dropped_len ? " " : "", name);
          if (n > 0 && (size_t)n < sizeof(dropped) - dropped_len)
            dropped_len += (size_t)n;
          continue;
        }
        kept[kept_count++] = link_libs[i];
      }
      if (dropped_len > 0) {
        bool ok = ny_builder_link_optional(
            cc, obj_path, runtime_obj, runtime_ast_obj, extra_objs,
            extra_count, link_dirs, link_dir_count, kept, kept_count, dropped,
            output_path, link_strip, strip_unwind, debug, profile,
            sanitize_kind);
        free(kept);
        return ok;
      }
      free(kept);
    }
  }
#endif
  return ny_builder_link_impl(cc, obj_path, runtime_obj, runtime_ast_obj,
                              extra_objs, extra_count, link_dirs,
                              link_dir_count, link_libs, link_lib_count,
                              output_path, link_strip, strip_unwind, debug,
                              profile, sanitize_kind);
}

bool ny_builder_strip(const char *path) {
  if (!path)
    return false;
#ifdef _WIN32
  (void)path;
  return true;
#else
  const char *const argv[] = {"strip", "-s", path, NULL};
  int rc = ny_exec_spawn(argv);
  if (rc != 0) {
    NY_LOG_ERR("strip %s failed (exit=%d)\n", path, rc);
    return false;
  }
  return true;
#endif
}
