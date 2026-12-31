/*
 * ny compiler main: unified entry point routing to sub-tools (test, fmt,
 * perf, doc, make, pkg, new), option parsing, signal handling, hot-reload
 * loop, and the interactive REPL when no subcommand is given.
 */
#include "base/args.h"
#if defined(__GLIBC__)
#include <malloc.h>
#endif
#include "base/common.h"
#include "base/debug.h"
#include "base/elevate.h"
#include "base/intern.h"
#include "base/loader.h"
#include "base/options.h"
#include "base/util.h"
#include "base/subprocess.h"
#include "cmd/ny/pkg.h"
#include "code/lang/ny/pipeline/embedding.h"
#include "code/backend/lower/native.h"
#include "code/backend/runtime/runtime.h"
#include "code/backend/runtime/shared.h"
#include "code/backend/core/cache/incremental.h"
#include "code/lang/ny/gen/llvm/jit.h"
#include "code/lang/ny/parser/parser.h"
#include "code/lang/ny/pipeline/pipeline.h"
#include "code/lang/ny/pipeline/native.h"
#include "code/lang/ny/gen/internal.h"
#include "code/lang/ny/semantics/typerunner.h"
#include <nytrix/nytrix.h>
#ifndef _WIN32
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/utsname.h>
#include <unistd.h>
#endif
#include <errno.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <ctype.h>
#include <string.h>
#ifdef _WIN32
#include <direct.h>
#include <process.h>
#else
#include <sys/select.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/inotify.h>
#endif
#ifdef __APPLE__
#include <fcntl.h>
#include <sys/event.h>
#endif
#endif
#ifdef _WIN32
#include <windows.h>
#endif

extern int64_t rt_trace_dump(int64_t n);
extern int64_t rt_trace_get_call_stack(int64_t *fn, int64_t *f, int64_t *l,
                                       int count);
extern int64_t rt_trace_get_frames(int64_t *f, int64_t *l, int64_t *c,
                                   int64_t *fn, int count);
extern int g_trace_requested;
#ifdef _WIN32
extern int64_t rt_enable_vt(void);
#endif

#ifndef _WIN32
extern char **environ;
#endif

#if defined(__has_feature)
#if __has_feature(address_sanitizer) || defined(__SANITIZE_ADDRESS__)
#define NY_HAS_ASAN 1
#endif
#if __has_feature(undefined_behavior_sanitizer)
#define NY_HAS_UBSAN 1
#endif
#endif
#if defined(__SANITIZE_ADDRESS__) && !defined(NY_HAS_ASAN)
#define NY_HAS_ASAN 1
#endif
#if defined(__SANITIZE_UNDEFINED__)
#define NY_HAS_UBSAN 1
#endif

#ifdef NY_HAS_ASAN
const char *__asan_default_options(void) { return "abort_on_error=1"; }

const char *__lsan_default_suppressions() {
  return "leak:rt_malloc\n"
         "leak:rt_to_str\n"
         "leak:ny_strdup\n"
         "leak:vec_push_impl\n"
         "leak:LLVM\n"
         "leak:update_column_bound_callback\n"
         "leak:libnytrixrt.so\n"
         "leak:^rt_malloc$\n"
         "leak:^__flt_box_val$\n"
         "leak:^__add$\n";
}
#endif

#ifdef NY_HAS_UBSAN
const char *__ubsan_default_options(void) { return "abort_on_error=1"; }
#endif

static void write_str(const char *s) {
  if (s)
    ny_write_all(STDERR_FILENO, s, strlen(s));
}

static void write_dec(int64_t v) {
  if (v == 0) {
    write_str("0");
    return;
  }
  if (v < 0) {
    write_str("-");
    v = -v;
  }
  char buf[24];
  int i = 22;
  buf[23] = '\0';
  while (v > 0 && i >= 0) {
    buf[i--] = (char)('0' + (v % 10));
    v /= 10;
  }
  write_str(&buf[i + 1]);
}

#ifndef _WIN32
static void handle_timeout(int sig);
#endif

static void write_ny_signal_frame(int64_t file, int64_t line, int64_t col,
                                  int64_t func) {
  const char *file_ptr = (const char *)(uintptr_t)file;
  const char *func_ptr = (const char *)(uintptr_t)func;
  if (!file_ptr || !*file_ptr)
    return;
  write_str("  at ");
  write_str(file_ptr);
  write_str(":");
  write_dec(is_int(line) ? rt_untag_v(line) : 0);
  if (is_int(col)) {
    write_str(":");
    write_dec(rt_untag_v(col));
  }
  if (func_ptr && *func_ptr) {
    write_str(" in ");
    write_str(func_ptr);
  }
  write_str("\n");
}

static void write_ny_signal_repeat(int count) {
  if (count <= 0)
    return;
  write_str(clr(NY_CLR_GRAY));
  write_str("  ... previous frame repeated ");
  write_dec(count);
  write_str(count == 1 ? " more time\n" : " more times\n");
  write_str(clr(NY_CLR_RESET));
}

static void write_ny_signal_debug_help(void) {
  write_str(clr(NY_CLR_GRAY));
  write_str("\nDebug help:");
  write_str(clr(NY_CLR_RESET));
  write_str(" rerun with -trace, or set NYTRIX_TRACE=1 NYTRIX_TRACE_CALLS=1 "
            "NYTRIX_TRACE_VALUES=1 NYTRIX_TRACE_VERBOSE=1.\n");
  write_str(clr(NY_CLR_GRAY));
  write_str("Debug filter:");
  write_str(clr(NY_CLR_RESET));
  write_str(" set NYTRIX_TRACE_FILTER=module_or_function_tail to reduce trace "
            "noise.\n");
  write_str(clr(NY_CLR_GRAY));
  write_str("Import/debug help:");
  write_str(clr(NY_CLR_RESET));
  write_str(" set NYTRIX_DIAG_UNDEF=1, NYTRIX_TRACE_IMPORTS=1, or "
            "NYTRIX_STD_CACHE=0.\n");
}

static void handle_segv(int sig) {
  signal(sig, SIG_DFL);
  ny_dbg_crash_flush(sig, NULL);

  const char *name = (sig == SIGSEGV)   ? "SegmentationFault"
                     : (sig == SIGABRT) ? "AbortError"
                     : (sig == SIGFPE)  ? "FloatingPointError"
#ifdef SIGBUS
                     : (sig == SIGBUS) ? "BusError"
#endif
                     : (sig == SIGILL) ? "IllegalInstructionError"
                                       : "SignalError";

  int64_t files[32], lines[32], cols[32], funcs[32];
  int count = rt_trace_get_frames(files, lines, cols, funcs, 16);
  write_str("\nNytrix trace (most recent call last):\n");
  if (count == 0) {
    write_str(clr(NY_CLR_GRAY));
    write_str("  <trace unavailable; run with -trace for frames>\n");
    write_str(clr(NY_CLR_RESET));
  }
  int64_t last_file = 0, last_line = 0, last_func = 0;
  int repeats = 0;
  int have_last = 0;
  for (int i = count - 1; i >= 0; i--) {
    if (have_last && files[i] == last_file && lines[i] == last_line &&
        funcs[i] == last_func) {
      repeats++;
      continue;
    }
    write_ny_signal_repeat(repeats);
    repeats = 0;
    write_ny_signal_frame(files[i], lines[i], cols[i], funcs[i]);
    last_file = files[i];
    last_line = lines[i];
    last_func = funcs[i];
    have_last = 1;
  }
  write_ny_signal_repeat(repeats);
  write_ny_signal_debug_help();
  write_str(clr(NY_CLR_RED));
  write_str(name);
  write_str(clr(NY_CLR_RESET));
  write_str(": signal ");
  write_dec(sig);
  write_str("\n");
  _exit(128 + sig);
}

#if defined(NY_HAS_ASAN) || defined(NY_HAS_UBSAN)
/*
 * Death callback registered with __sanitizer_set_death_callback.
 * Runs before the sanitizer calls abort(), so the Nytrix trace appears
 * after the sanitizer report but before our SIGABRT handler fires.
 */
static void ny_sanitizer_death_callback(void) {
  write_str("\nNytrix trace (most recent call last):\n");
  int64_t files[32], lines[32], cols[32], funcs[32];
  int count = rt_trace_get_frames(files, lines, cols, funcs, 16);
  if (count == 0) {
    write_str(clr(NY_CLR_GRAY));
    write_str("  <trace unavailable; run with -trace for frames>\n");
    write_str(clr(NY_CLR_RESET));
  }
  int64_t last_file = 0, last_line = 0, last_func = 0;
  int repeats = 0;
  int have_last = 0;
  for (int i = count - 1; i >= 0; i--) {
    if (have_last && files[i] == last_file && lines[i] == last_line &&
        funcs[i] == last_func) {
      repeats++;
      continue;
    }
    write_ny_signal_repeat(repeats);
    repeats = 0;
    write_ny_signal_frame(files[i], lines[i], cols[i], funcs[i]);
    last_file = files[i];
    last_line = lines[i];
    last_func = funcs[i];
    have_last = 1;
  }
  write_ny_signal_repeat(repeats);
}
#endif

static void ny_install_signal_handlers(void) {
  /*
   * ASan owns its alternate stack and fatal-signal reporting. Replacing
   * either hides the fault address/backtrace and confuses its stack tracking.
   */
#ifdef NY_HAS_ASAN
  const bool install_fatal_handlers = false;
#else
  const bool install_fatal_handlers = true;
#endif
#ifndef _WIN32

  (void)signal(SIGPIPE, SIG_IGN);
  (void)signal(SIGALRM, handle_timeout);
  if (install_fatal_handlers) {
    static char g_sigstack[65536];
    stack_t ss = {
        .ss_sp = g_sigstack, .ss_size = sizeof(g_sigstack), .ss_flags = 0};
    (void)sigaltstack(&ss, NULL);

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = handle_segv;
    sa.sa_flags = SA_ONSTACK | SA_RESETHAND;
    sigfillset(&sa.sa_mask);
    (void)sigaction(SIGSEGV, &sa, NULL);
    (void)sigaction(SIGABRT, &sa, NULL);
    (void)sigaction(SIGFPE, &sa, NULL);
#ifdef SIGBUS
    (void)sigaction(SIGBUS, &sa, NULL);
#endif
    (void)sigaction(SIGILL, &sa, NULL);
  }
#else
  if (install_fatal_handlers) {
    signal(SIGSEGV, handle_segv);
    signal(SIGABRT, handle_segv);
    signal(SIGFPE, handle_segv);
    signal(SIGILL, handle_segv);
  }
#endif

#if defined(NY_HAS_ASAN) || defined(NY_HAS_UBSAN)
  {
    extern void __sanitizer_set_death_callback(void (*callback)(void));
    __sanitizer_set_death_callback(ny_sanitizer_death_callback);
  }
#endif
}

static void ny_setenv_force(const char *key, const char *value) {
  if (!key || !*key || !value)
    return;
#ifdef _WIN32
  (void)_putenv_s(key, value);
#else
  (void)ny_setenv(key, value, 1);
#endif
}

static void ny_setenv_default(const char *key, const char *value) {
  if (!key || !*key || !value)
    return;
  const char *cur = getenv(key);
  if (!cur || !*cur)
    ny_setenv_force(key, value);
}

static void ny_setenv_force_many(const char *key, ...) {
  va_list ap;
  va_start(ap, key);
  while (key) {
    const char *value = va_arg(ap, const char *);
    if (!value)
      break;
    ny_setenv_force(key, value);
    key = va_arg(ap, const char *);
  }
  va_end(ap);
}

static void ny_setenv_default_many(const char *key, ...) {
  va_list ap;
  va_start(ap, key);
  while (key) {
    const char *value = va_arg(ap, const char *);
    if (!value)
      break;
    ny_setenv_default(key, value);
    key = va_arg(ap, const char *);
  }
  va_end(ap);
}

static void ny_env_append_unique(const char *name, const char *extra) {
  if (!name || !*name || !extra || !*extra)
    return;
  const char *cur = getenv(name);
  if (!cur || !*cur) {
    ny_setenv_force(name, extra);
    return;
  }
  if (strstr(cur, extra) != NULL)
    return;
  size_t ncur = strlen(cur);
  size_t nextra = strlen(extra);
  char *buf = (char *)malloc(ncur + 1 + nextra + 1);
  if (!buf)
    return;
  memcpy(buf, cur, ncur);
  buf[ncur] = ' ';
  memcpy(buf + ncur + 1, extra, nextra);
  buf[ncur + 1 + nextra] = '\0';
  ny_setenv_force(name, buf);
  free(buf);
}

static void ny_env_append_semicolon_unique(const char *name,
                                           const char *extra) {
  if (!name || !*name || !extra || !*extra)
    return;
  const char *cur = getenv(name);
  if (!cur || !*cur) {
    ny_setenv_force(name, extra);
    return;
  }
  if (strstr(cur, extra) != NULL)
    return;
  size_t ncur = strlen(cur);
  size_t nextra = strlen(extra);
  char *buf = (char *)malloc(ncur + 1 + nextra + 1);
  if (!buf)
    return;
  memcpy(buf, cur, ncur);
  buf[ncur] = ';';
  memcpy(buf + ncur + 1, extra, nextra);
  buf[ncur + 1 + nextra] = '\0';
  ny_setenv_force(name, buf);
  free(buf);
}

static bool ny_config_key_ok(const char *s, size_t n) {
  if (!s || n == 0)
    return false;
  unsigned char c0 = (unsigned char)s[0];
  if (!(isalpha(c0) || c0 == '_'))
    return false;
  for (size_t i = 1; i < n; ++i) {
    unsigned char c = (unsigned char)s[i];
    if (!(isalnum(c) || c == '_'))
      return false;
  }
  return true;
}

static char *ny_trim_span_dup(const char *s, size_t n) {
  while (n > 0 && isspace((unsigned char)*s)) {
    s++;
    n--;
  }
  while (n > 0 && isspace((unsigned char)s[n - 1]))
    n--;
  char *out = (char *)malloc(n + 1);
  if (!out)
    return NULL;
  memcpy(out, s, n);
  out[n] = '\0';
  return out;
}

static void ny_strip_matching_quotes(char *s) {
  if (!s)
    return;
  size_t n = strlen(s);
  if (n < 2)
    return;
  if ((s[0] == '"' && s[n - 1] == '"') || (s[0] == '\'' && s[n - 1] == '\'')) {
    memmove(s, s + 1, n - 2);
    s[n - 2] = '\0';
  }
}

static char *ny_config_expand_value(const char *value) {
  if (!value)
    return NULL;
  if (value[0] != '~' ||
      (value[1] != '/' && value[1] != '\\' && value[1] != '\0'))
    return ny_strdup(value);
#ifdef _WIN32
  const char *home = getenv("USERPROFILE");
  if (!home || !*home)
    home = getenv("APPDATA");
#else
  const char *home = getenv("HOME");
#endif
  if (!home || !*home)
    return ny_strdup(value);
  size_t nh = strlen(home);
  size_t nv = strlen(value);
  char *out = (char *)malloc(nh + nv);
  if (!out)
    return NULL;
  memcpy(out, home, nh);
  memcpy(out + nh, value + 1, nv);
  out[nh + nv - 1] = '\0';
  return out;
}

static void ny_config_path_join(char *out, size_t out_sz, const char *a,
                                const char *b) {
  if (!out || out_sz == 0)
    return;
  if (!a || !*a) {
    snprintf(out, out_sz, "%s", b ? b : "");
    return;
  }
  size_t n = strlen(a);
  const char sep =
#ifdef _WIN32
      '\\';
#else
      '/';
#endif
  if (n > 0 && (a[n - 1] == '/' || a[n - 1] == '\\'))
    snprintf(out, out_sz, "%s%s", a, b ? b : "");
  else
    snprintf(out, out_sz, "%s%c%s", a, sep, b ? b : "");
}

static void ny_config_home(char *out, size_t out_sz) {
  const char *xdg = getenv("XDG_CONFIG_HOME");
  if (xdg && *xdg) {
    snprintf(out, out_sz, "%s", xdg);
    return;
  }
#ifdef _WIN32
  const char *home = getenv("USERPROFILE");
  if (!home || !*home)
    home = getenv("APPDATA");
#else
  const char *home = getenv("HOME");
#endif
  if (home && *home)
    ny_config_path_join(out, out_sz, home, ".config");
  else
    out[0] = '\0';
}

static void ny_config_candidate(int idx, char *out, size_t out_sz) {
  out[0] = '\0';
  if (idx == 0) {
    const char *explicit_path = getenv("NYTRIX_CONFIG");
    if (!explicit_path || !*explicit_path)
      explicit_path = getenv("NY_CONFIG");
    snprintf(out, out_sz, "%s",
             explicit_path && *explicit_path ? explicit_path : "");
    return;
  }
  if (idx == 1) {
    char cwd[4096];
    if (getcwd(cwd, sizeof(cwd))) {
      char dir[4096];
      ny_config_path_join(dir, sizeof(dir), cwd, ".nytrix");
      ny_config_path_join(out, out_sz, dir, "config");
    }
    return;
  }
  if (idx == 2) {
    char cwd[4096];
    if (getcwd(cwd, sizeof(cwd)))
      ny_config_path_join(out, out_sz, cwd, "nytrix.config");
    return;
  }
  char base[4096];
  ny_config_home(base, sizeof(base));
  if (!base[0])
    return;
  if (idx == 3) {
    char dir[4096];
    ny_config_path_join(dir, sizeof(dir), base, "nytrix");
    ny_config_path_join(out, out_sz, dir, "config");
  } else if (idx == 4) {
    char dir[4096];
    ny_config_path_join(dir, sizeof(dir), base, "ny");
    ny_config_path_join(out, out_sz, dir, "config");
  }
}

static void ny_load_config_file(const char *path) {
  if (!path || !*path)
    return;
  char *txt = ny_read_file(path);
  if (!txt)
    return;
  bool loaded = false;
  char *p = txt;
  while (*p) {
    char *line = p;
    while (*p && *p != '\n')
      p++;
    size_t n = (size_t)(p - line);
    if (*p == '\n')
      p++;
    char *s = ny_trim_span_dup(line, n);
    if (!s)
      continue;
    if (!*s || *s == '#' || *s == ';') {
      free(s);
      continue;
    }
    loaded = true;
    if (strncmp(s, "export ", 7) == 0) {
      char *trimmed = ny_trim_span_dup(s + 7, strlen(s + 7));
      free(s);
      s = trimmed;
      if (!s)
        continue;
    }
    char *eq = strchr(s, '=');
    if (!eq) {
      free(s);
      continue;
    }
    char *key = ny_trim_span_dup(s, (size_t)(eq - s));
    char *val = ny_trim_span_dup(eq + 1, strlen(eq + 1));
    if (key && val && ny_config_key_ok(key, strlen(key))) {
      ny_strip_matching_quotes(val);
      char *expanded = ny_config_expand_value(val);
      ny_setenv_default(key, expanded ? expanded : val);
      free(expanded);
    }
    free(key);
    free(val);
    free(s);
  }
  if (loaded)
    ny_env_append_semicolon_unique("NYTRIX_CONFIG_LOADED", path);
  free(txt);
}

static void ny_load_default_config(void) {
  for (int i = 0; i < 5; ++i) {
    char path[4096];
    ny_config_candidate(i, path, sizeof(path));
    if (path[0])
      ny_load_config_file(path);
  }
}

static void ny_global_cleanup(void) {
  /*
   * The process is exiting; the OS reclaims all memory.  Skipping cleanup
   * avoids crashing on corrupted heap metadata (observed with very large
   * stdlib compilations where glibc detects a corrupted double-linked list
   * during free).
   */
}

static void ny_unsetenv_force(const char *key) {
  if (!key || !*key)
    return;
#ifdef _WIN32
  (void)_putenv_s(key, "");
#else
  (void)ny_unsetenv(key);
#endif
}

static void ny_unsetenv_keys(const char *const *keys) {
  for (size_t i = 0; keys && keys[i]; ++i)
    ny_unsetenv_force(keys[i]);
}

typedef struct {
  int writes;
} ny_env_config_t;

static void ny_env_config_set(ny_env_config_t *cfg, const char *key,
                              const char *value) {
  ny_setenv_force(key, value);
  if (cfg && key && *key && value)
    cfg->writes++;
}

static void ny_env_config_set_bool(ny_env_config_t *cfg, const char *key,
                                   bool value) {
  ny_env_config_set(cfg, key, value ? "1" : "0");
}

static void ny_env_config_set_int(ny_env_config_t *cfg, const char *key,
                                  int value) {
  char buf[32];
  snprintf(buf, sizeof(buf), "%d", value);
  ny_env_config_set(cfg, key, buf);
}

static void ny_clear_policy_env_overrides(void) {
  static const char *const keys[] = {"NYTRIX_EFFECT_REQUIRE_KNOWN",
                                     "NYTRIX_ALIAS_REQUIRE_KNOWN",
                                     "NYTRIX_ALIAS_REQUIRE_NO_ESCAPE",
                                     "NYTRIX_GPU_MODE",
                                     "NYTRIX_GPU_BACKEND",
                                     "NYTRIX_GPU_OFFLOAD",
                                     "NYTRIX_GPU_MIN_WORK",
                                     "NYTRIX_GPU_ASYNC",
                                     "NYTRIX_GPU_FAST_MATH",
                                     "NYTRIX_ACCEL_TARGET",
                                     "NYTRIX_ACCEL_OBJECT",
                                     "NYTRIX_PARALLEL_MODE",
                                     "NYTRIX_PARALLEL_THREADS",
                                     "NYTRIX_PARALLEL_MIN_WORK",
                                     "NYTRIX_GPROF",
                                     "NYTRIX_STD_BUILTIN_OPS",
                                     "NYTRIX_GC",
                                     "NYTRIX_HEAP_POLICY",
                                     "NYTRIX_RC_GC",
                                     "NYTRIX_OWNERSHIP",
                                     "NYTRIX_OWNERSHIP_CLEANUP",
                                     "NYTRIX_OWNERSHIP_STRICT",
                                     "NYTRIX_DEBUG_LOCALS",
                                     "NYTRIX_DWARF_VERSION",
                                     "NYTRIX_DWARF_SPLIT_INLINING",
                                     "NYTRIX_DWARF_PROFILE_INFO",
                                     "NYTRIX_FAST_MATH",
                                     NULL};
  ny_unsetenv_keys(keys);
}

static char **ny_current_envp(char **fallback_envp) {
#ifdef _WIN32
  return _environ ? _environ : fallback_envp;
#else
  return environ ? environ : fallback_envp;
#endif
}

static bool ny_input_file_is_editor(const char *path) {
  if (!path || !*path)
    return false;
  const char *base = path;
  for (const char *p = path; *p; ++p) {
    if (*p == '/' || *p == '\\')
      base = p + 1;
  }
  return strcmp(base, "editor.ny") == 0;
}

static char *ny_join_path_file(const char *dir, const char *file) {
  if (!dir || !*dir || !file || !*file)
    return NULL;
  size_t nd = strlen(dir);
  size_t nf = strlen(file);
  bool need_sep = nd > 0 && dir[nd - 1] != '/' && dir[nd - 1] != '\\';
  char *out = (char *)malloc(nd + (need_sep ? 1 : 0) + nf + 1);
  if (!out)
    return NULL;
  memcpy(out, dir, nd);
  size_t pos = nd;
  if (need_sep)
    out[pos++] = '/';
  memcpy(out + pos, file, nf);
  out[pos + nf] = '\0';
  return out;
}

static char *ny_commas_to_pipes(const char *raw) {
  if (!raw || !*raw)
    return NULL;
  size_t n = strlen(raw);
  char *out = (char *)malloc(n + 1);
  if (!out)
    return NULL;
  for (size_t i = 0; i < n; ++i)
    out[i] = raw[i] == ',' ? '|' : raw[i];
  out[n] = '\0';
  return out;
}

static char *ny_ui_default_gui_dump_path(const char *shot) {
  const char *prefix = "fb/ui_gui_";
  const char *suffix = ".png";
  if (!shot || !*shot)
    shot = "shot";
  size_t np = strlen(prefix);
  size_t ns = strlen(shot);
  size_t nx = strlen(suffix);
  char *out = (char *)malloc(np + ns + nx + 1);
  if (!out)
    return NULL;
  memcpy(out, prefix, np);
  for (size_t i = 0; i < ns; ++i) {
    char c = shot[i];
    out[np + i] = (c == '/' || c == '\\' || c == ':' || c == ' ') ? '_' : c;
  }
  memcpy(out + np + ns, suffix, nx);
  out[np + ns + nx] = '\0';
  char *path = ny_join_path_file(ny_default_cache_root_dir(), out);
  free(out);
  return path;
}

static char *ny_ui_default_profile_dir(void) {
  char buf[160];
#ifdef _WIN32
  int pid = _getpid();
#else
  int pid = (int)getpid();
#endif
  snprintf(buf, sizeof(buf), "profiles/native_%d", pid);
  return ny_join_path_file(ny_default_cache_root_dir(), buf);
}

static int ny_mkdir_one(const char *path) {
  if (!path || !*path)
    return 0;
#ifdef _WIN32
  if (_mkdir(path) == 0 || errno == EEXIST)
    return 1;
#else
  if (mkdir(path, 0775) == 0 || errno == EEXIST)
    return 1;
#endif
  return 0;
}

static void ny_ui_mkdir_p(const char *path) {
  if (!path || !*path)
    return;
  char *buf = strdup(path);
  if (!buf)
    return;
  size_t n = strlen(buf);
  while (n > 1 && (buf[n - 1] == '/' || buf[n - 1] == '\\'))
    buf[--n] = '\0';
  char *p = buf;
  if (p[0] == '/' || p[0] == '\\')
    p++;
#ifdef _WIN32
  if (n >= 3 && buf[1] == ':' && (buf[2] == '/' || buf[2] == '\\'))
    p = buf + 3;
#endif
  for (; *p; ++p) {
    if (*p != '/' && *p != '\\')
      continue;
    char sep = *p;
    *p = '\0';
    if (buf[0] != '\0')
      (void)ny_mkdir_one(buf);
    *p = sep;
  }
  (void)ny_mkdir_one(buf);
  free(buf);
}

static void ny_mkdir_p_parent(const char *path) {
  if (!path || !*path)
    return;
  char *buf = strdup(path);
  if (!buf)
    return;
  char *last = NULL;
  for (char *p = buf; *p; ++p) {
    if (*p == '/' || *p == '\\')
      last = p;
  }
  if (last && last != buf) {
    *last = '\0';
    ny_ui_mkdir_p(buf);
  }
  free(buf);
}

static void ny_setenv_keyval(const char *raw) {
  if (!raw || !*raw)
    return;
  const char *eq = strchr(raw, '=');
  if (!eq || eq == raw)
    return;
  size_t nk = (size_t)(eq - raw);
  char *key = (char *)malloc(nk + 1);
  if (!key)
    return;
  memcpy(key, raw, nk);
  key[nk] = '\0';
  ny_setenv_force(key, eq + 1);
  free(key);
}

static void ny_enable_ui_auto_dump_env(bool immediate) {
  ny_setenv_force_many("NYTRIX_AUTO_DUMP", "1", "NYTRIX_AUTO_DUMP_EXIT", "1",
                       "NYTRIX_FAST", "0", NULL);
  if (immediate)
    ny_setenv_force("NYTRIX_AUTO_DUMP_IMMEDIATE", "1");
  ny_setenv_default_many("NYTRIX_AUTO_DUMP_MIN_ELAPSED_SEC", "0",
                         "NY_PNG_ENCODE_LEVEL", "1", NULL);
}

static void ny_enable_ui_profile_env(const char *profile_dir,
                                     bool render_trace) {
  ny_setenv_force_many("NY_SCENE_PROFILE_TRACE", "1", "NY_UI_PROFILE_TRACE",
                       "1", "NY_UI_PROFILE_DEEP", "1", "NY_UI_PROFILE_DUMP",
                       "1", "NY_VK_PROFILE_TRACE", "1", "NY_VK_PROFILE_DUMP",
                       "1", NULL);
  if (profile_dir && *profile_dir) {
    char *ui_path = ny_join_path_file(profile_dir, "ui_profile.jsonl");
    char *vk_path = ny_join_path_file(profile_dir, "vk_profile.jsonl");
    if (ui_path) {
      ny_setenv_force("NY_UI_PROFILE_DUMP_PATH", ui_path);
      free(ui_path);
    }
    if (vk_path) {
      ny_setenv_force("NY_VK_PROFILE_DUMP_PATH", vk_path);
      free(vk_path);
    }
  }
  if (render_trace) {
    ny_setenv_force("NYTRIX_VK_MARKERS", "1");
    ny_setenv_default_many("NY_UI_FRAME_PRINT_EVERY", "1",
                           "NY_VK_PROFILE_EVERY", "1", NULL);
  } else {
    ny_setenv_default_many("NY_UI_FRAME_PRINT_EVERY", "120",
                           "NY_VK_PROFILE_EVERY", "120", NULL);
  }
}

static void ny_enable_ui_nosurface_headless_env(void) {
  static const char *const unset[] = {"DISPLAY", "WAYLAND_DISPLAY", NULL};
  ny_setenv_force_many("NY_UI_HEADLESS", "1", "NY_UI_BACKEND", "none",
                       "NYTRIX_VK_ALLOW_HEADLESS", "1", NULL);
  ny_unsetenv_keys(unset);
}

static void ny_enable_ui_surface_headless_env(void) {
  ny_setenv_force_many("NY_UI_HEADLESS", "1", "NYTRIX_VK_ALLOW_HEADLESS", "0",
                       NULL);
  ny_setenv_default_many("NY_UI_HEADLESS_GUI", "1",
                         "NY_UI_HEADLESS_MATCH_WINDOW", "1", NULL);
}

static void ny_enable_ui_nosurface_bench_env(bool profile) {
  ny_enable_ui_nosurface_headless_env();
  ny_setenv_force_many("NY_UI_REAL_HEADLESS_SIM", "1", "NY_UI_BENCH", "1",
                       "NY_UI_FPS_LOG", profile ? "0" : "1", NULL);
  if (profile)
    ny_setenv_force("NY_UI_BENCH_PROFILE", "1");
  ny_setenv_default_many("NY_UI_MSAA", "4", "NYTRIX_VK_NOSURFACE_LOAD_PASS",
                         "1", "NYTRIX_VK_NOSURFACE_REPLAY", "1", NULL);
}

typedef struct {
  const char *dump_path;
  const char *dump_dir;
  const char *dump_models;
  const char *gui_shot;
  const char *profile_dir;
  bool want_dump;
  bool frame_hash;
  bool frame_hash_no_skybox;
  bool dump_all;
  bool dump_missing;
  bool ms_profile;
  bool render_trace;
  bool nosurface_profile;
  bool post_autofit;
  bool post_lookat;
  char *default_dump_path;
  char *default_dump_dir;
  char *default_profile_dir;
} ny_ui_bridge_state_t;

static int ny_ui_bridge_take_value(const char *a, int *i, int argc, char **argv,
                                   const char **out,
                                   const char *fallback_error) {
  char err[160];
  err[0] = '\0';
  if (ny_arg_take_value(a, i, argc, argv, out, err, sizeof(err)))
    return 0;
  fprintf(stderr, "ny: %s\n", err[0] ? err : fallback_error);
  return 2;
}

static bool ny_ui_bridge_handle_toggle(ny_ui_bridge_state_t *st,
                                       const char *a) {
  if (ny_arg_match(a, "--dump", NULL)) {
    st->want_dump = true;
    return true;
  }
  if (ny_arg_match(a, "--frame-hash", NULL) ||
      ny_arg_match(a, "--fbhash", NULL)) {
    st->want_dump = true;
    st->frame_hash = true;
    return true;
  }
  if (ny_arg_match(a, "--frame-hash-no-skybox", NULL)) {
    st->frame_hash_no_skybox = true;
    return true;
  }
  if (ny_arg_match(a, "--dump-all", NULL)) {
    st->dump_all = true;
    return true;
  }
  if (ny_arg_match(a, "--dump-missing", NULL)) {
    st->dump_missing = true;
    return true;
  }
  if (ny_arg_match(a, "--fb", NULL)) {
    st->dump_all = true;
    ny_enable_ui_surface_headless_env();
    return true;
  }
  if (ny_arg_match(a, "--ms-profile", NULL) ||
      ny_arg_match(a, "--msprofile", NULL) ||
      ny_arg_match(a, "--profile-ms", NULL)) {
    st->ms_profile = true;
    return true;
  }
  if (ny_arg_match(a, "--render-trace", NULL)) {
    st->render_trace = true;
    return true;
  }
  if (ny_arg_match(a, "--frame-trace", NULL)) {
    ny_setenv_force("NY_GFX_FRAME_TRACE", "1");
    return true;
  }
  if (ny_arg_match(a, "--autofit", NULL)) {
    st->post_autofit = true;
    return true;
  }
  if (ny_arg_match(a, "--lookat", NULL)) {
    st->post_lookat = true;
    return true;
  }
  if (ny_arg_match(a, "--validation", NULL)) {
    ny_setenv_force("NY_VK_VALIDATION", "1");
    return true;
  }
  if (ny_arg_match(a, "--headless", NULL)) {
    ny_enable_ui_nosurface_headless_env();
    return true;
  }
  if (ny_arg_match(a, "--headless-sim", NULL) ||
      ny_arg_match(a, "--real-headless", NULL)) {
    ny_enable_ui_nosurface_bench_env(false);
    return true;
  }
  if (ny_arg_match(a, "--nosurface-profile", NULL)) {
    ny_enable_ui_nosurface_bench_env(true);
    st->nosurface_profile = true;
    return true;
  }
  if (ny_arg_match(a, "--compare-headless", NULL) ||
      ny_arg_match(a, "--surfaced-headless", NULL)) {
    ny_enable_ui_surface_headless_env();
    return true;
  }
  if (ny_arg_match(a, "--fast-material-batch", NULL) ||
      ny_arg_match(a, "--fast-batch", NULL)) {
    ny_setenv_force("NY_UI_VERTEX_MATERIAL_BATCH", "1");
    return true;
  }
  return false;
}

static int ny_ui_bridge_handle_value(ny_ui_bridge_state_t *st, const char *a,
                                     int *i, int argc, char **argv,
                                     bool *handled) {
  const char *v = NULL;
  *handled = false;
  if (ny_arg_match_with_value(a, "--set")) {
    *handled = true;
    int rc = ny_ui_bridge_take_value(a, i, argc, argv, &v,
                                     "missing value for --set");
    if (rc != 0)
      return rc;
    ny_setenv_keyval(v);
    return 0;
  }
  if (ny_arg_match_with_value(a, "--timeout")) {
    *handled = true;
    int rc = ny_ui_bridge_take_value(a, i, argc, argv, &v,
                                     "missing value for --timeout");
    if (rc != 0)
      return rc;
    ny_setenv_force("NY_UI_TIMEOUT", v);
    return 0;
  }
  if (ny_arg_match_with_value(a, "--dump-path")) {
    *handled = true;
    int rc = ny_ui_bridge_take_value(a, i, argc, argv, &v,
                                     "missing value for --dump-path");
    if (rc != 0)
      return rc;
    st->dump_path = v;
    st->want_dump = true;
    return 0;
  }
  if (ny_arg_match_with_value(a, "--dump-dir")) {
    *handled = true;
    int rc = ny_ui_bridge_take_value(a, i, argc, argv, &v,
                                     "missing value for --dump-dir");
    if (rc != 0)
      return rc;
    st->dump_dir = v;
    return 0;
  }
  if (ny_arg_match_with_value(a, "--dump-models")) {
    *handled = true;
    int rc = ny_ui_bridge_take_value(a, i, argc, argv, &v,
                                     "missing value for --dump-models");
    if (rc != 0)
      return rc;
    st->dump_models = v;
    st->dump_all = true;
    return 0;
  }
  if (ny_arg_match_with_value(a, "--dump-settle-frames")) {
    *handled = true;
    int rc = ny_ui_bridge_take_value(a, i, argc, argv, &v,
                                     "missing value for --dump-settle-frames");
    if (rc != 0)
      return rc;
    ny_setenv_force("NYTRIX_AUTO_DUMP_DELAY_FRAMES", v);
    ny_setenv_force("NY_UI_BATCH_DUMP_SETTLE_FRAMES", v);
    return 0;
  }
  if (ny_arg_match_with_value(a, "--dump-png-level")) {
    *handled = true;
    int rc = ny_ui_bridge_take_value(a, i, argc, argv, &v,
                                     "missing value for --dump-png-level");
    if (rc != 0)
      return rc;
    ny_setenv_force("NY_PNG_ENCODE_LEVEL", v);
    return 0;
  }
  if (ny_arg_match_with_value(a, "--gui-shot")) {
    *handled = true;
    int rc = ny_ui_bridge_take_value(a, i, argc, argv, &v,
                                     "missing value for --gui-shot");
    if (rc != 0)
      return rc;
    st->gui_shot = v;
    st->want_dump = true;
    return 0;
  }
  if (ny_arg_match_with_value(a, "--gui-layout")) {
    *handled = true;
    int rc = ny_ui_bridge_take_value(a, i, argc, argv, &v,
                                     "missing value for --gui-layout");
    if (rc != 0)
      return rc;
    ny_setenv_force("NY_UI_GUI_LAYOUT", v);
    return 0;
  }
  if (ny_arg_match_with_value(a, "--profile-dir")) {
    *handled = true;
    int rc = ny_ui_bridge_take_value(a, i, argc, argv, &v,
                                     "missing value for --profile-dir");
    if (rc != 0)
      return rc;
    st->profile_dir = v;
    return 0;
  }
  if (ny_arg_match_with_value(a, "--expect-frame-hash") ||
      ny_arg_match_with_value(a, "--expect-fb-hash") ||
      ny_arg_match_with_value(a, "--check-frame-hash")) {
    *handled = true;
    int rc = ny_ui_bridge_take_value(a, i, argc, argv, &v,
                                     "missing value for frame hash");
    if (rc != 0)
      return rc;
    ny_setenv_force("NY_UI_EXPECT_FRAME_HASH", v);
    st->want_dump = true;
    st->frame_hash = true;
    return 0;
  }
  return 0;
}

static void ny_ui_bridge_resolve_defaults(ny_ui_bridge_state_t *st) {
  if ((!st->dump_path || !*st->dump_path) && st->frame_hash) {
    st->default_dump_path =
        ny_join_path_file(ny_default_cache_root_dir(), "fb_hash/frame.png");
    if (st->default_dump_path)
      st->dump_path = st->default_dump_path;
  } else if ((!st->dump_path || !*st->dump_path) && st->gui_shot &&
             *st->gui_shot) {
    st->default_dump_path = ny_ui_default_gui_dump_path(st->gui_shot);
    if (st->default_dump_path)
      st->dump_path = st->default_dump_path;
  } else if ((!st->dump_path || !*st->dump_path) && st->want_dump) {
    st->default_dump_path =
        ny_join_path_file(ny_default_cache_root_dir(), "fb/fb_dump.png");
    if (st->default_dump_path)
      st->dump_path = st->default_dump_path;
  }
  if ((!st->dump_dir || !*st->dump_dir) && st->dump_all) {
    st->default_dump_dir = ny_join_path_file(ny_default_cache_root_dir(), "fb");
    if (st->default_dump_dir)
      st->dump_dir = st->default_dump_dir;
  }
  if ((st->ms_profile || st->render_trace || st->nosurface_profile) &&
      (!st->profile_dir || !*st->profile_dir)) {
    st->default_profile_dir = ny_ui_default_profile_dir();
    if (st->default_profile_dir)
      st->profile_dir = st->default_profile_dir;
  }
}

static void ny_ui_bridge_apply_env(ny_ui_bridge_state_t *st) {
  if (st->want_dump || st->frame_hash) {
    ny_enable_ui_auto_dump_env(!st->frame_hash);
    if (st->dump_path && *st->dump_path) {
      ny_mkdir_p_parent(st->dump_path);
      ny_setenv_force("NYTRIX_AUTO_DUMP_PATH", st->dump_path);
    }
  }
  if (st->frame_hash) {
    ny_setenv_force("NY_UI_PRINT_FRAME_HASH", "1");
    ny_setenv_default("NY_UI_MSAA", "1");
    ny_setenv_default("NY_UI_FRAME_HASH_LOCK", "1");
    if (st->frame_hash_no_skybox)
      ny_setenv_force("NY_UI_PROOF_SKYBOX", "0");
  }
  if (st->dump_dir && *st->dump_dir) {
    ny_ui_mkdir_p(st->dump_dir);
    ny_setenv_force("NY_UI_DUMP_DIR", st->dump_dir);
    if (st->dump_all)
      ny_setenv_force("NY_UI_BATCH_DUMP_DIR", st->dump_dir);
  }
  if (st->dump_all) {
    ny_setenv_force("NY_UI_BATCH_DUMP_ALL", "1");
    ny_setenv_default("NY_UI_BATCH_FAST_ENV", "1");
    ny_setenv_default("NY_TEX_DISABLE_WRITE", "1");
    ny_setenv_default("NY_GLTF_PREDECODE_BATCH", "0");
    ny_setenv_default("NY_GLTF_LOAD_ANIM_FIT", "0");
    ny_setenv_default("NY_UI_DUMP_FOV", "70");
    ny_setenv_default("NY_UI_DUMP_FIT_FILL", "0.92");
    ny_setenv_default("NY_UI_DUMP_FIT_DIST_SCALE", "0.88");
  }
  if (st->dump_missing)
    ny_setenv_force("NY_UI_BATCH_DUMP_MISSING", "1");
  if (st->dump_models && *st->dump_models) {
    char *models = ny_commas_to_pipes(st->dump_models);
    if (models) {
      ny_setenv_force("NY_UI_BATCH_DUMP_LIST", models);
      free(models);
    }
  }
  if (st->gui_shot && *st->gui_shot) {
    ny_setenv_force("NY_UI_GUI_PROBE", "1");
    ny_setenv_force("NY_UI_GUI_SHOT", st->gui_shot);
    ny_setenv_force("NY_UI_GUI_AUTO_DUMP_EXIT", "1");
    if (st->dump_path && *st->dump_path)
      ny_setenv_force("NY_UI_GUI_AUTO_DUMP", st->dump_path);
  }
  if (st->profile_dir && *st->profile_dir)
    ny_ui_mkdir_p(st->profile_dir);
  if (st->ms_profile || st->render_trace)
    ny_enable_ui_profile_env(st->profile_dir, st->render_trace);
  if (st->nosurface_profile && st->profile_dir && *st->profile_dir) {
    char *bench_path =
        ny_join_path_file(st->profile_dir, "bench_profile.jsonl");
    if (bench_path) {
      ny_setenv_force("NY_UI_BENCH_PROFILE_DUMP_PATH", bench_path);
      free(bench_path);
    }
  }
  if (st->post_autofit)
    ny_env_append_semicolon_unique("NY_UI_POST_LOAD_CMD", "autofit");
  if (st->post_lookat)
    ny_env_append_semicolon_unique("NY_UI_POST_LOAD_CMD", "lookat");

  ny_setenv_force("NYTRIX_RUN_ARG_BRIDGE", "1");
}

static int ny_bridge_ui_script_args_to_env(const ny_options *opt, int argc,
                                           char **argv) {
  if (!opt || !opt->input_file ||
      !ny_input_file_is_editor(opt->input_file))
    return 0;

  bool scene = false;
  for (int i = opt->file_arg_idx + 1; i < argc; ++i) {
    if (argv[i] && strcmp(argv[i], "--engine") == 0) {
      scene = true;
      break;
    }
  }
  if (!scene)
    return 0;

  ny_ui_bridge_state_t st = {0};
  for (int i = opt->file_arg_idx + 1; i < argc; ++i) {
    const char *a = argv[i];
    if (!a || !*a)
      continue;
    if (ny_ui_bridge_handle_toggle(&st, a))
      continue;
    bool handled = false;
    int rc = ny_ui_bridge_handle_value(&st, a, &i, argc, argv, &handled);
    if (rc != 0)
      return rc;
    if (handled)
      continue;
  }

  ny_ui_bridge_resolve_defaults(&st);
  ny_ui_bridge_apply_env(&st);
  free(st.default_dump_path);
  free(st.default_dump_dir);
  free(st.default_profile_dir);
  return 0;
}

static void ny_apply_cli_env_config(ny_env_config_t *env, ny_options *opt,
                                    bool trace_requested) {
  if (opt->safe_mode) {
    opt->verify_module = true;
    ny_env_config_set(env, "NYTRIX_STRICT_DIAGNOSTICS", "1");
    if (opt->strict_types)
      ny_env_config_set(env, "NYTRIX_STRICT_TYPES", "1");
    ny_env_config_set(env, "NYTRIX_AUTO_PURITY", "1");
    ny_env_config_set(env, "NYTRIX_EFFECT_REQUIRE_KNOWN", "1");
    ny_env_config_set(env, "NYTRIX_ALIAS_REQUIRE_KNOWN", "1");
    ny_env_config_set(env, "NYTRIX_ALIAS_REQUIRE_NO_ESCAPE", "1");
  }

  if (opt->trace_exec || trace_requested || opt->debug_everything) {
    ny_env_config_set(env, "NYTRIX_TRACE", "1");
    g_trace_requested = 1;
    if (opt->verbose)
      fprintf(stderr, "NYTRIX: tracing active\n");
  }
  if (opt->effect_require_known)
    ny_env_config_set(env, "NYTRIX_EFFECT_REQUIRE_KNOWN", "1");
  if (opt->alias_require_known)
    ny_env_config_set(env, "NYTRIX_ALIAS_REQUIRE_KNOWN", "1");
  if (opt->alias_require_no_escape)
    ny_env_config_set(env, "NYTRIX_ALIAS_REQUIRE_NO_ESCAPE", "1");
  if (opt->strict_types)
    ny_env_config_set(env, "NYTRIX_STRICT_TYPES", "1");
  else if (opt->strict_types_explicit)
    ny_env_config_set(env, "NYTRIX_STRICT_TYPES", "0");
  if (opt->gprof >= 0)
    ny_env_config_set_bool(env, "NYTRIX_GPROF", opt->gprof != 0);
  if (opt->opt_profile)
    ny_env_config_set(env, "NYTRIX_OPT_PROFILE", opt->opt_profile);
  if (opt->opt_profile && strcmp(opt->opt_profile, "peak") == 0) {
    ny_env_append_unique("NYTRIX_HOST_CFLAGS",
                         "-O3 -ffast-math -fno-finite-math-only "
                         "-march=native -mtune=native "
                         "-fno-math-errno -fno-trapping-math -funroll-loops");
    ny_env_append_unique("NYTRIX_HOST_LDFLAGS", "-march=native -mtune=native");
#if !(defined(__APPLE__) && (defined(__aarch64__) || defined(__arm64__)))
    {
      const char *peak_fast_isel = getenv("NYTRIX_PEAK_FAST_ISEL");
      if (peak_fast_isel && *peak_fast_isel && strcmp(peak_fast_isel, "0") != 0)
        ny_env_config_set(env, "NYTRIX_JIT_FAST_ISEL", "1");
    }
#endif
    ny_env_config_set(env, "NYTRIX_JIT_CODEGEN_OPT", "aggressive");
    ny_env_config_set(env, "NYTRIX_OPT_DCE", "1");
    ny_env_config_set(env, "NYTRIX_UNSAFE_FIXNUM", "1");
    ny_env_config_set(env, "NYTRIX_RAW_INT_SLOT_EXPR_FAST", "1");
    ny_env_config_set(env, "NYTRIX_AUTO_VECTORIZE_LOOPS", "1");
  }
  if (opt->profiler_mode) {
    ny_env_config_set(env, "NYTRIX_PROFILER", "1");
    if (opt->profiler_output_mode)
      ny_env_config_set(env, "NYTRIX_PROFILE_MODE", opt->profiler_output_mode);
    ny_env_config_set(env, "NYTRIX_MEM_STATS", "1");
  }
  if (opt->emit_report_path)
    ny_env_config_set(env, "NYTRIX_EMIT_REPORT", opt->emit_report_path);
  if (opt->profiler_mode || opt->jit_perf_map)
    ny_env_config_set(env, "NYTRIX_JIT_PERF_MAP", "1");
  if (opt->jit_fast_isel)
    ny_env_config_set(env, "NYTRIX_JIT_FAST_ISEL", "1");
  if (opt->jit_opt_level > 0)
    ny_env_config_set_int(env, "NYTRIX_JIT_OPT_LEVEL", opt->jit_opt_level);
  if (opt->jit_code_model)
    ny_env_config_set(env, "NYTRIX_JIT_CODE_MODEL", opt->jit_code_model);
  if (opt->std_builtin_ops >= 0)
    ny_env_config_set_bool(env, "NYTRIX_STD_BUILTIN_OPS",
                           opt->std_builtin_ops != 0);
  if (opt->compiler_asserts >= 0)
    ny_env_config_set_bool(env, "NYTRIX_COMPILER_ASSERTS",
                           opt->compiler_asserts != 0);
  if (opt->debug_locals >= 0)
    ny_env_config_set_bool(env, "NYTRIX_DEBUG_LOCALS", opt->debug_locals != 0);
  if (opt->dwarf_version >= 2 && opt->dwarf_version <= 5)
    ny_env_config_set_int(env, "NYTRIX_DWARF_VERSION", opt->dwarf_version);
  if (opt->dwarf_split_inlining >= 0)
    ny_env_config_set_bool(env, "NYTRIX_DWARF_SPLIT_INLINING",
                           opt->dwarf_split_inlining != 0);
  if (opt->dwarf_profile_info >= 0)
    ny_env_config_set_bool(env, "NYTRIX_DWARF_PROFILE_INFO",
                           opt->dwarf_profile_info != 0);
  if (opt->host_cflags)
    ny_env_config_set(env, "NYTRIX_HOST_CFLAGS", opt->host_cflags);
  if (opt->host_ldflags)
    ny_env_config_set(env, "NYTRIX_HOST_LDFLAGS", opt->host_ldflags);
#if !defined(_WIN32)
  if (opt->llvm_lto) {
    /*
     * The native runtime is a host-compiled archive linked beside Nytrix's
     * generated object. Enable host LTO on both sides of that archive link;
     * the source-level LLVM/NYIR optimization remains controlled separately.
     */
    ny_env_append_unique("NYTRIX_HOST_CFLAGS", "-flto");
    ny_env_append_unique("NYTRIX_HOST_LDFLAGS", "-flto");
  }
#endif
  if (opt->host_triple)
    ny_env_config_set(env, "NYTRIX_HOST_TRIPLE", opt->host_triple);
  if (opt->arm_float_abi)
    ny_env_config_set(env, "NYTRIX_ARM_FLOAT_ABI", opt->arm_float_abi);
  if (opt->gpu_mode)
    ny_env_config_set(env, "NYTRIX_GPU_MODE", opt->gpu_mode);
  if (opt->gpu_backend)
    ny_env_config_set(env, "NYTRIX_GPU_BACKEND", opt->gpu_backend);
  if (opt->gpu_offload)
    ny_env_config_set(env, "NYTRIX_GPU_OFFLOAD", opt->gpu_offload);
  if (opt->gpu_min_work > 0)
    ny_env_config_set_int(env, "NYTRIX_GPU_MIN_WORK", opt->gpu_min_work);
  if (opt->gpu_async >= 0)
    ny_env_config_set_bool(env, "NYTRIX_GPU_ASYNC", opt->gpu_async != 0);
  if (opt->gpu_fast_math >= 0)
    ny_env_config_set_bool(env, "NYTRIX_GPU_FAST_MATH",
                           opt->gpu_fast_math != 0);
  if (opt->fast_math >= 0)
    ny_env_config_set_bool(env, "NYTRIX_FAST_MATH", opt->fast_math != 0);
  if (opt->accel_target)
    ny_env_config_set(env, "NYTRIX_ACCEL_TARGET", opt->accel_target);
  if (opt->accel_object)
    ny_env_config_set(env, "NYTRIX_ACCEL_OBJECT", opt->accel_object);
  if (opt->parallel_mode)
    ny_env_config_set(env, "NYTRIX_PARALLEL_MODE", opt->parallel_mode);
  if (opt->thread_count > 0)
    ny_env_config_set_int(env, "NYTRIX_PARALLEL_THREADS", opt->thread_count);
  if (opt->parallel_min_work > 0)
    ny_env_config_set_int(env, "NYTRIX_PARALLEL_MIN_WORK",
                          opt->parallel_min_work);

  ny_env_config_set_bool(env, "NYTRIX_GC", opt->enable_gc);
  ny_env_config_set(env, "NYTRIX_HEAP_POLICY",
                    ny_heap_policy_name(opt->heap_policy));
  ny_env_config_set_bool(env, "NYTRIX_RC_GC", opt->heap_policy == NY_HEAP_RC);
  rt_rc_set_enabled(opt->heap_policy == NY_HEAP_RC);
  /*
   * Advisory borrow checking is independent from RAII cleanup.
   */
  ny_env_config_set_bool(env, "NYTRIX_OWNERSHIP",
                         opt->ownership || opt->borrow_check);
  ny_env_config_set_bool(env, "NYTRIX_OWNERSHIP_CLEANUP", opt->ownership);
  ny_env_config_set_bool(env, "NYTRIX_OWNERSHIP_STRICT", opt->ownership_strict);
  ny_env_config_set_bool(env, "NYTRIX_ZERO_INIT", opt->zero_init);
}

static bool ny_argv_has_flag(int argc, char **argv, const char *flag) {
  if (!flag || !*flag)
    return false;
  static const char *const value_options[] = {"--cross",
                                              "--cross-runner",
                                              "--core-bc",
                                              "--core-path",
                                              "--std-bc",
                                              "--std-path",
                                              "--profile",
                                              "--runs",
                                              "--mode",
                                              "--native-backend",
                                              "--native-abi",
                                              "--heap",
                                              "--run",
                                              "--gpu",
                                              "--gpu-backend",
                                              "--gpu-offload",
                                              "--gpu-target",
                                              "--gpu-min-work",
                                              "--host-triple",
                                              "--host-cflags",
                                              "--host-ldflags",
                                              "--timeout",
                                              "--output",
                                              "-o",
                                              "-std",
                                              "--sanitize",
                                              "--safe-run",
                                              "--threads",
                                              "--parallel-min-work",
                                              "--opt-level",
                                              "--opt-profile",
                                              "--target",
                                              "--completions"};
  for (int i = 1; i < argc;) {
    const char *a = argv[i];
    if (!a)
      break;
    if (strcmp(a, "--") == 0)
      break;
    if (strcmp(a, "-c") == 0) {
      i += i + 1 < argc ? 2 : 1;
      continue;
    }
    if (a[0] != '-' && a[0] != '\0')
      break;
    if (ny_arg_match(a, flag, NULL))
      return true;
    bool takes_value = false;
    for (size_t j = 0; j < sizeof(value_options) / sizeof(value_options[0]);
         ++j) {
      if (strcmp(a, value_options[j]) == 0) {
        takes_value = true;
        break;
      }
    }
    bool has_value = i + 1 < argc &&
                     (argv[i + 1][0] != '-' || strcmp(argv[i + 1], "-") == 0);
    i += takes_value && has_value ? 2 : 1;
  }
  return false;
}

static bool ny_cli_takes_value(const char *arg) {
  static const char *const options[] = {"--cross",
                                        "--cross-runner",
                                        "--core-bc",
                                        "--core-path",
                                        "--std-bc",
                                        "--std-path",
                                        "--profile",
                                        "--runs",
                                        "--mode",
                                        "--native-backend",
                                        "--native-abi",
                                        "--heap",
                                        "--run",
                                        "--gpu",
                                        "--gpu-backend",
                                        "--gpu-offload",
                                        "--gpu-target",
                                        "--gpu-min-work",
                                        "--host-triple",
                                        "--host-cflags",
                                        "--host-ldflags",
                                        "--timeout",
                                        "--output",
                                        "-o",
                                        "-std",
                                        "--sanitize",
                                        "--safe-run",
                                        "--threads",
                                        "--parallel-min-work",
                                        "--opt-level",
                                        "--opt-profile",
                                        "--target",
                                        "--completions"};
  for (size_t i = 0; i < sizeof(options) / sizeof(options[0]); ++i)
    if (strcmp(arg, options[i]) == 0)
      return true;
  return false;
}

static int ny_cli_program_boundary(int argc, char **argv) {
  bool command_source = false;
  for (int i = 1; i < argc;) {
    const char *arg = argv[i] ? argv[i] : "";
    if (strcmp(arg, "--") == 0)
      return i;
    if (strcmp(arg, "-c") == 0) {
      command_source = true;
      i += i + 1 < argc ? 2 : 1;
      continue;
    }
    if ((!command_source && (arg[0] != '-' || strcmp(arg, "-") == 0)) ||
        (command_source && (arg[0] != '-' || strcmp(arg, "-") == 0)))
      return i;
    if (ny_cli_takes_value(arg) && i + 1 < argc &&
        (argv[i + 1][0] != '-' || strcmp(argv[i + 1], "-") == 0))
      i += 2;
    else
      i++;
  }
  return argc;
}

static int ny_apply_unified_color_options(int argc, char **argv, int scan_end,
                                          int *out_rc) {
  for (int i = 1; i < scan_end; ++i) {
    int color_mode = -2;
    int color_idx = i;
    char err[256] = {0};
    int color_rc = ny_arg_consume_color(&color_idx, argc, argv, &color_mode,
                                        err, sizeof(err));
    if (color_rc < 0) {
      fprintf(stderr, "%sny:%s %s\n", clr(NY_CLR_RED), clr(NY_CLR_RESET),
              err[0] ? err : "invalid color option");
      if (out_rc)
        *out_rc = 2;
      return 0;
    }
    if (color_rc > 0) {
      ny_arg_apply_color_mode(color_mode);
      i = color_idx;
    }
  }
  return 1;
}

static int ny_exec_standalone_tool(int argc, char **argv, int cmd_i,
                                   const char *tool_name, int *out_rc) {
  if (!argv || cmd_i < 1 || cmd_i >= argc || !tool_name || !out_rc)
    return 0;
  char path[PATH_MAX];
  const char *self = argv[0] ? argv[0] : "";
  const char *slash = strrchr(self, '/');
#ifdef _WIN32
  const char *backslash = strrchr(self, '\\');
  if (!slash || (backslash && backslash > slash))
    slash = backslash;
#endif
  if (slash) {
    size_t prefix = (size_t)(slash - self) + 1;
    int n =
        snprintf(path, sizeof(path), "%.*s%s%s", (int)prefix, self, tool_name,
#ifdef _WIN32
                 ".exe"
#else
                 ""
#endif
        );
    if (n < 0 || (size_t)n >= sizeof(path)) {
      *out_rc = 127;
      return 1;
    }
  } else {
    snprintf(path, sizeof(path), "%s%s", tool_name,
#ifdef _WIN32
             ".exe"
#else
             ""
#endif
    );
  }
  char **tool_argv =
      (char **)calloc((size_t)(argc - cmd_i) + 1, sizeof(char *));
  if (!tool_argv) {
    fprintf(stderr, "%sny:%s out of memory dispatching %s\n", clr(NY_CLR_RED),
            clr(NY_CLR_RESET), tool_name);
    *out_rc = 1;
    return 1;
  }
  tool_argv[0] = path;
  int count = 1;
  for (int i = cmd_i + 1; i < argc; ++i)
    tool_argv[count++] = argv[i];
  tool_argv[count] = NULL;
#ifndef _WIN32
  execv(path, tool_argv);
  fprintf(stderr, "%sny:%s could not start %s: %s\n", clr(NY_CLR_RED),
          clr(NY_CLR_RESET), path, strerror(errno));
  free(tool_argv);
  *out_rc = 127;
#else
  intptr_t rc = _spawnv(_P_WAIT, path, (const char *const *)tool_argv);
  free(tool_argv);
  *out_rc = rc < 0 ? 127 : (int)rc;
#endif
  return 1;
}

static int ny_unified_route(const char *command, bool after_leading_args) {
  if (strcmp(command, "fmt") == 0 || strcmp(command, "format") == 0)
    return 1;
  if (strcmp(command, "test") == 0 || strcmp(command, "tests") == 0)
    return 2;
  if (strcmp(command, "perf") == 0 || strcmp(command, "bench") == 0)
    return 3;
  if (strcmp(command, "doc") == 0 || strcmp(command, "docs") == 0 ||
      strcmp(command, "web") == 0)
    return 4;
  if (strcmp(command, "make") == 0 || strcmp(command, "build") == 0)
    return 5;
  if (strcmp(command, "pkg") == 0)
    return 6;
  if (strcmp(command, "new") == 0)
    return 7;
  if (strcmp(command, "get") == 0 || strcmp(command, "install") == 0)
    return after_leading_args ? 8 : 10;
  if (strcmp(command, "lsp") == 0)
    return 9;
  if (strcmp(command, "nyc") == 0)
    return 11;
  return 0;
}

/*
 * Keep command recognition in the native launcher path.  This used to
 * synthesize and execute a Ny program for every invocation, which booted the
 * core library before native C tools could even print help or start a build.
 */
static int ny_select_unified_command(int argc, char **argv, int *out_cmd_i,
                                     int *out_route, int *out_scan_end) {
  if (argc < 1 || !argv || !out_cmd_i || !out_route || !out_scan_end)
    return 0;
  int command_i = 0;
  int scan_end = 1;
  bool skip_next = false;
  for (int i = 1; i < argc; ++i) {
    const char *arg = argv[i] ? argv[i] : "";
    if (skip_next) {
      skip_next = false;
      scan_end = i + 1;
      continue;
    }
    if (!*arg) {
      scan_end = i + 1;
      continue;
    }
    if (strcmp(arg, "--color") == 0 || strcmp(arg, "--color=") == 0 ||
        strcmp(arg, "--no-color") == 0 || strncmp(arg, "--color=", 8) == 0) {
      if (strcmp(arg, "--color") == 0 || strcmp(arg, "--color=") == 0)
        skip_next = true;
      scan_end = i + 1;
      continue;
    }
    if (strcmp(arg, "--") == 0 || arg[0] == '-') {
      scan_end = i;
      break;
    }
    command_i = i;
    scan_end = i;
    break;
  }
  *out_cmd_i = command_i;
  *out_route =
      command_i > 0 ? ny_unified_route(argv[command_i], command_i != 1) : 0;
  *out_scan_end = scan_end;
  return 1;
}

/*
 * Compiler options are not command names. Avoid starting the embedded Ny
 * command classifier for these invocations; the compiler must remain
 * bootstrappable while its stdlib bundle and tool dispatcher are rebuilt.
 * The classifier still owns command-first invocations and the shared color
 * options that may precede them.
 */
static bool ny_args_may_select_unified_command(int argc, char **argv) {
  for (int i = 1; i < argc; ++i) {
    const char *arg = argv[i];
    if (!arg || !*arg)
      continue;
    if (strcmp(arg, "--color") == 0) {
      if (i + 1 < argc)
        ++i;
      continue;
    }
    if (strcmp(arg, "--no-color") == 0 || strncmp(arg, "--color=", 8) == 0)
      continue;
    return arg[0] != '-';
  }
  return false;
}

static int ny_dispatch_pkg_alias(int argc, char **argv, int cmd_i) {
  int sub_argc = argc - cmd_i + 1;
  char **sub_argv = (char **)calloc((size_t)sub_argc + 1, sizeof(char *));
  if (!sub_argv) {
    fprintf(stderr, "%sny:%s oom\n", clr(NY_CLR_RED), clr(NY_CLR_RESET));
    return 1;
  }
  sub_argv[0] = argv[0];
  for (int i = cmd_i; i < argc; ++i)
    sub_argv[i - cmd_i + 1] = argv[i];
  int rc = ny_pkg_main(sub_argc, sub_argv);
  free(sub_argv);
  return rc;
}

static bool ny_try_unified_tool(int argc, char **argv, int *out_rc) {
  if (argc < 2 || !argv || !ny_args_may_select_unified_command(argc, argv))
    return false;
  int cmd_i = 0, route = 0, scan_end = 0;
  int selected =
      ny_select_unified_command(argc, argv, &cmd_i, &route, &scan_end);
  if (selected <= 0) {
    /*
     * Compiler invocations and ordinary options reach the compiler parser.
     * Explicit subcommands remain fail-closed so bad dispatch is visible.
     */
    const char *first = argv[1];
    size_t first_len = first ? strlen(first) : 0;
    bool compiler_invocation =
        first &&
        (first[0] == '-' ||
         (first_len >= 3 && strcmp(first + first_len - 3, ".ny") == 0));
    if (compiler_invocation)
      return false;
    fprintf(stderr, "%sny:%s command dispatch failed\n", clr(NY_CLR_RED),
            clr(NY_CLR_RESET));
    *out_rc = 2;
    return true;
  }
  if (!ny_apply_unified_color_options(argc, argv, scan_end, out_rc))
    return true;
  if (cmd_i == 0)
    return false;
  if (route == 1) {
    return ny_exec_standalone_tool(argc, argv, cmd_i, "ny-fmt", out_rc) != 0;
  }
  if (route == 2) {
    return ny_exec_standalone_tool(argc, argv, cmd_i, "ny-test", out_rc) != 0;
  }
  if (route == 3) {
    return ny_exec_standalone_tool(argc, argv, cmd_i, "ny-perf", out_rc) != 0;
  }
  if (route == 4) {
    return ny_exec_standalone_tool(argc, argv, cmd_i, "ny-doc", out_rc) != 0;
  }
  if (route == 5) {
    return ny_exec_standalone_tool(argc, argv, cmd_i, "ny-make", out_rc) != 0;
  }
  if (route == 6) {
    *out_rc = ny_pkg_main(argc - cmd_i, argv + cmd_i);
    return true;
  }
  if (route == 7) {
    *out_rc = ny_new_main(argc - cmd_i, argv + cmd_i);
    return true;
  }
  if (route == 8) {
    *out_rc = ny_dispatch_pkg_alias(argc, argv, cmd_i);
    return true;
  }
  if (route == 9) {
    fprintf(stderr, "%sny:%s LSP remains a separate binary; run `ny-lsp`.\n",
            clr(NY_CLR_YELLOW), clr(NY_CLR_RESET));
    *out_rc = 2;
    return true;
  }
  if (route == 11) {
    return ny_exec_standalone_tool(argc, argv, cmd_i, "nyc", out_rc) != 0;
  }
  if (route == 10) {
    *out_rc = ny_pkg_main(argc, argv);
    return true;
  }
  return false;
}

#ifndef _WIN32
static double g_timeout = 0;
static void write_timeout(double v) {
  if (v < 0) {
    write_str("-");
    v = -v;
  }
  int64_t whole = (int64_t)v;
  int64_t frac = (int64_t)((v - (double)whole) * 100.0 + 0.5);
  if (frac >= 100) {
    whole++;
    frac = 0;
  }
  write_dec(whole);
  write_str(".");
  if (frac < 10)
    write_str("0");
  write_dec(frac);
}
static void handle_timeout(int sig) {
  (void)sig;
  write_str("\n");
  write_str(clr(NY_CLR_RED));
  write_str("ERROR: Execution timed out after ");
  write_timeout(g_timeout);
  write_str(" seconds");
  write_str(clr(NY_CLR_RESET));
  write_str("\n");
  _exit(124);
}
#endif

static int ny_incremental_selftest(void) {
  /*
   * Self-contained regression test for the incremental compilation driver:
   * stable fingerprints, dependency graph + transitive dependents, and a
   * save/load round-trip. Uses only the incremental C API over temp files.
   */
  char dir[PATH_MAX];
  snprintf(dir, sizeof(dir), "%s/ny-inc-self-%ld", ny_get_temp_dir(),
           (long)getpid());
  ny_ensure_dir_recursive(dir);
  char path_leaf[PATH_MAX], path_mid[PATH_MAX], path_root[PATH_MAX];
  snprintf(path_root, sizeof(path_root), "%s/a.ny", dir); /* depends on b */
  snprintf(path_mid, sizeof(path_mid), "%s/b.ny", dir);   /* depends on c */
  snprintf(path_leaf, sizeof(path_leaf), "%s/c.ny", dir);
  const char *fails = NULL;
#define SELFCHECK(cond) \
  do {                  \
    if (!(cond)) {      \
      fails = #cond;    \
      goto cleanup;     \
    }                   \
  } while (0)

  FILE *f = fopen(path_root, "w");
  SELFCHECK(f != NULL);
  fprintf(f, "module root(root)\nuse \"./b.ny\"\nfn x() int { 1 }\n");
  fclose(f);
  f = fopen(path_mid, "w");
  SELFCHECK(f != NULL);
  fprintf(f, "module mid(mid)\nuse \"./c.ny\"\nfn y() int { 2 }\n");
  fclose(f);
  f = fopen(path_leaf, "w");
  SELFCHECK(f != NULL);
  fprintf(f, "module leaf(leaf)\nfn z() int { 3 }\n");
  fclose(f);

  const char *files[3] = {path_root, path_mid, path_leaf};

  /*
   * stable fingerprint: identical bytes -> identical fingerprint
   */
  ny_file_fingerprint_t fp1 = {0}, fp2 = {0};
  SELFCHECK(ny_incremental_file_fingerprint(path_leaf, &fp1));
  SELFCHECK(ny_incremental_file_fingerprint(path_leaf, &fp2));
  SELFCHECK(fp1.content_hash == fp2.content_hash);

  /*
   * graph build: root -> mid -> leaf, so mid&leaf are transitive dependents
   */
  ny_dep_graph_t g = {0};
  SELFCHECK(ny_incremental_build_graph(files, 3, &g));
  SELFCHECK(g.node_count == 3);
  for (ny_dep_node_t *node = g.nodes; node; node = node->next)
    SELFCHECK(node->fingerprint_valid);

  /*
   * simulate a change to the leaf c.ny, then require root+mid to recompile
   */
  f = fopen(path_leaf, "w");
  SELFCHECK(f != NULL);
  fprintf(f, "module leaf(leaf)\nuse \"./extra.ny\"\nfn z() int { 4 }\n");
  fclose(f);
  char **changed = NULL;
  size_t changed_count = 0;
  SELFCHECK(ny_incremental_check_changes(&g, &changed, &changed_count));
  SELFCHECK(changed_count == 1);
  char **rset = NULL;
  size_t rset_count = 0;
  SELFCHECK(ny_incremental_compute_recompile_set(
      &g, (const char **)changed, changed_count, &rset, &rset_count));
  SELFCHECK(rset_count == 3); /* leaf + mid + root */

  /*
   * save/load round-trip preserves node count and closure shape
   */
  char graph_path[PATH_MAX];
  snprintf(graph_path, sizeof(graph_path), "%s/incgraph.bin", dir);
  SELFCHECK(ny_incremental_save_graph(&g, graph_path));
  ny_dep_graph_t loaded = {0};
  SELFCHECK(ny_incremental_load_graph(graph_path, &loaded));
  SELFCHECK(loaded.node_count == 3);
  for (ny_dep_node_t *node = loaded.nodes; node; node = node->next)
    SELFCHECK(node->fingerprint_valid);

  puts("incremental selftest: fingerprints, dependency graph, transitive "
       "recompile set, and graph persistence passed");
  ny_incremental_free_graph(&loaded);
  ny_incremental_free_graph(&g);
  {
    size_t i;
    for (i = 0; i < rset_count; i++)
      free(rset[i]);
    free(rset);
    for (i = 0; i < changed_count; i++)
      free(changed[i]);
    free(changed);
  }
  remove(graph_path);
  remove(path_root);
  remove(path_mid);
  remove(path_leaf);
  rmdir(dir);
  return 0;

cleanup:
  if (fails) {
    fprintf(stderr, "incremental file selftest: FAILED at %s\n", fails);
    return 1;
  }
  return 0;
}

static char *ny_doctor_which(const char *name) {
  const char *args[] = {
#ifdef _WIN32
    "where", name,
#else
    "which", "--", name,
#endif
    NULL};
  char *out = NULL;
  if (ny_process_capture(args, &out, true) != 0 || !out) { free(out); return NULL; }
  out[strcspn(out, "\r\n")] = '\0';
  if (!*out) { free(out); return NULL; }
  return out;
}

static void ny_cli_rule(void) {
  const char *rule = ny_ui_glyph("─", "-");
  int width = ny_ui_width();
  for (int i = 0; i < width; ++i)
    fputs(rule, stdout);
  fputc('\n', stdout);
}

static void ny_cli_header(const char *title, const char *subtitle) {
  printf("%s%s%s Nytrix %s%s%s %s%s%s\n", clr(NY_CLR_MAGENTA),
         ny_ui_mark("brand"), clr(NY_CLR_RESET), clr(NY_CLR_GRAY),
         ny_ui_glyph("·", "/"), clr(NY_CLR_RESET), clr(NY_CLR_CYAN),
         title ? title : "", clr(NY_CLR_RESET));
  if (subtitle && *subtitle)
    printf("  %s%s%s\n", clr(NY_CLR_GRAY), subtitle, clr(NY_CLR_RESET));
  ny_cli_rule();
}

static void ny_cli_section(const char *title) {
  const char *mark = ny_ui_mark("section");
  const char *rule = ny_ui_glyph("─", "-");
  const char *icon_name = ny_ui_section_icon(title);
  const char *icon = icon_name ? ny_ui_icon(icon_name) : "";
  int prefix = 1 + 1 + (int)strlen(icon) + (int)strlen(title ? title : "") + 1 +
               (icon_name ? 1 : 0);
  printf("%s%s %s%s %s%s%s%s ", clr(NY_CLR_MAGENTA), mark,
         icon_name ? clr(NY_CLR_CYAN) : "", icon, clr(NY_CLR_BOLD),
         title ? title : "", clr(NY_CLR_RESET),
         icon_name ? clr(NY_CLR_RESET) : "");
  for (int i = prefix; i < ny_ui_width(); ++i)
    fputs(rule, stdout);
  fputc('\n', stdout);
}

static void ny_doctor_check(bool required, const char *label, const char *tool,
                            const char *fallback) {
  char *path = ny_doctor_which(tool);
  if (!path && fallback)
    path = ny_doctor_which(fallback);
  printf("  %s%s%s %-18s %-10s %s\n", clr(path ? NY_CLR_GREEN : NY_CLR_RED),
         ny_ui_mark(path ? "success" : "error"), clr(NY_CLR_RESET), label,
         required ? "[required]" : "[optional]", path ? path : "(not found)");
  free(path);
}

static void ny_doctor_file_check(bool required, const char *label,
                                 const char *path) {
  int ok = access(path, F_OK) == 0;
  printf("  %s%s%s %-18s %-10s %s\n", clr(ok ? NY_CLR_GREEN : NY_CLR_RED),
         ny_ui_mark(ok ? "success" : "error"), clr(NY_CLR_RESET), label,
         required ? "[required]" : "[optional]", ok ? path : "(not found)");
}

static void ny_run_doctor(void) {
  ny_cli_header("Doctor", "system toolchain diagnostics");
  ny_cli_section("Core tools");
  ny_doctor_check(true, "cmake", "cmake", NULL);
  ny_doctor_check(true, "clang", "clang", NULL);
  ny_doctor_check(true, "ninja", "ninja", NULL);
  ny_doctor_check(true, "pkg-config", "pkg-config", "pkgconf");
  ny_doctor_check(true, "llvm-config", "llvm-config", NULL);
  fputc('\n', stdout);
  ny_cli_section("WASM / web tooling");
  ny_doctor_check(false, "wasm-ld", "wasm-ld", NULL);
  ny_doctor_check(false, "wasm-opt", "wasm-opt", NULL);
  ny_doctor_check(false, "wasm-objdump", "wasm-objdump", NULL);
  ny_doctor_check(false, "emcc", "emcc", NULL);
  /*
   * Check if clang actually supports wasm32 target (compile test)
   */
  {
    char *clang = ny_doctor_which("clang");
    if (clang) {
      int ok = system("clang --target=wasm32-unknown-unknown -x c -c -o "
                      "/dev/null - </dev/null 2>/dev/null") == 0;
      printf("  %s%s%s %-18s %s\n", clr(ok ? NY_CLR_GREEN : NY_CLR_RED),
             ny_ui_mark(ok ? "success" : "error"), clr(NY_CLR_RESET),
             "clang+wasm32",
             ok ? "[optional] clang wasm32 backend OK"
                : "[optional] clang lacks wasm32 target");
      free(clang);
    }
  }
  fputc('\n', stdout);
  ny_cli_section("Cross-compilation");
  ny_doctor_check(false, "qemu-aarch64", "qemu-aarch64", NULL);
  ny_doctor_check(false, "qemu-arm", "qemu-arm", NULL);
  ny_doctor_check(false, "qemu-riscv64", "qemu-riscv64", NULL);
  ny_doctor_check(false, "qemu-x86_64", "qemu-x86_64", NULL);
  ny_doctor_check(false, "wine", "wine", NULL);
  ny_doctor_check(false, "aarch64-linux-gnu-gcc", "aarch64-linux-gnu-gcc",
                  NULL);
  ny_doctor_check(false, "arm-linux-gnueabihf-gcc", "arm-linux-gnueabihf-gcc",
                  NULL);
  ny_doctor_check(false, "riscv64-linux-gnu-gcc", "riscv64-linux-gnu-gcc",
                  NULL);
  ny_doctor_check(false, "x86_64-w64-mingw32-gcc", "x86_64-w64-mingw32-gcc",
                  NULL);
#ifdef __linux__
  fputc('\n', stdout);
  ny_cli_section("Display");
  {
    int ok = getenv("DISPLAY") || getenv("WAYLAND_DISPLAY");
    printf("  %s%s%s display server\n", clr(ok ? NY_CLR_GREEN : NY_CLR_RED),
           ny_ui_mark(ok ? "success" : "error"), clr(NY_CLR_RESET));
  }
#endif
  fputc('\n', stdout);
  ny_cli_section("Graphics debugging");
  /*
   * Lavapipe runs Vulkan on the CPU: a shader that hangs or writes out of
   * bounds crashes only the test process, never the GPU or the desktop
   * compositor. Run with VK_ICD_FILENAMES set to its ICD file.
   */
  {
    const char *lvp = access("/usr/share/vulkan/icd.d/lvp_icd.x86_64.json", F_OK) == 0
                          ? "/usr/share/vulkan/icd.d/lvp_icd.x86_64.json"
                          : "/usr/share/vulkan/icd.d/lvp_icd.json";
    ny_doctor_file_check(false, "lavapipe (CPU)", lvp);
  }
  ny_doctor_file_check(false, "vk validation",
                       "/usr/share/vulkan/explicit_layer.d/VkLayer_khronos_validation.json");
  ny_doctor_check(false, "glslangValidator", "glslangValidator", NULL);
  ny_doctor_check(false, "glslc", "glslc", NULL);
  ny_doctor_check(false, "spirv-val", "spirv-val", NULL);
  ny_doctor_check(false, "vulkaninfo", "vulkaninfo", NULL);
  printf("  %s  CPU Vulkan: VK_ICD_FILENAMES=/usr/share/vulkan/icd.d/lvp_icd.json (package\n"
         "     vulkan-swrast / mesa-vulkan-drivers); validation: VK_INSTANCE_LAYERS=\n"
         "     VK_LAYER_KHRONOS_validation (vulkan-validation-layers)%s\n",
         clr(NY_CLR_GRAY), clr(NY_CLR_RESET));
  fputc('\n', stdout);
  ny_cli_section("Built tools");
  ny_doctor_file_check(false, "ny", "build/release/ny");
  ny_doctor_file_check(false, "ny-fmt", "build/release/ny-fmt");
  ny_doctor_file_check(false, "ny-test", "build/release/ny-test");
  ny_doctor_file_check(false, "core.ny", "build/core.ny");
  fputc('\n', stdout);
  ny_cli_section("Quick reference");
  printf("  ny --wasm file.ny               # compile to WebAssembly\n");
  printf("  ny --host-triple=aarch64-linux-gnu file.ny  # cross-compile\n");
  printf(
      "  ny --profile-time --runs=N file.ny       # benchmark compilation\n");
  printf("\n%s%s%s Doctor complete.\n", clr(NY_CLR_GREEN),
         ny_ui_mark("success"), clr(NY_CLR_RESET));
}

static void ny_run_env(void) {
  ny_cli_header("Environment", "resolved host, toolchain, and overrides");
  /*
   * Root / host
   */
  const char *root = getenv("NYTRIX_ROOT");
  if (!root || !*root)
    root = ny_src_root();
  printf("  root:                %s\n", root ? root : "(unknown)");
#ifdef __linux__
  {
    struct utsname u;
    if (uname(&u) == 0)
      printf("  host:                %s %s\n", u.sysname, u.machine);
  }
#elif defined(__APPLE__)
  {
    struct utsname u;
    if (uname(&u) == 0)
      printf("  host:                %s %s\n", u.sysname, u.machine);
  }
#elif defined(_WIN32)
  printf("  host:                windows\n");
#endif
  /*
   * Toolchain
   */
  fputc('\n', stdout);
  ny_cli_section("Toolchain");
  ny_doctor_check(false, "cmake", "cmake", NULL);
  ny_doctor_check(false, "ninja", "ninja", NULL);
  ny_doctor_check(false, "clang", "clang", NULL);
  ny_doctor_check(false, "llvm-config", "llvm-config", NULL);
  ny_doctor_check(false, "pkg-config", "pkg-config", "pkgconf");
  /*
   * Key overrides
   */
  fputc('\n', stdout);
  ny_cli_section("Overrides (set)");
  static const char *keys[] = {"NYTRIX_CC",
                               "CC",
                               "CXX",
                               "NYTRIX_HOST_TRIPLE",
                               "NYTRIX_HOST_CFLAGS",
                               "NYTRIX_HOST_LDFLAGS",
                               "NYTRIX_CORE_PATH",
                               "NYTRIX_STD_PATH",
                               "NYTRIX_BUILD_STD_PATH",
                               "NYTRIX_BUILD_JOBS",
                               "NYTRIX_CONFIG",
                               "NY_CONFIG",
                               "NYTRIX_PKG_HOME",
                               "NYTRIX_PKG_PATH",
                               "NYTRIX_CROSS_RUNNER",
                               NULL};
  for (int i = 0; keys[i]; i++) {
    const char *v = getenv(keys[i]);
    if (v && *v)
      printf("  %-22s %s\n", keys[i], v);
  }
  printf("\n%s%s%s Environment complete.\n", clr(NY_CLR_GREEN),
         ny_ui_mark("success"), clr(NY_CLR_RESET));
}

static void ny_run_targets(void) {
  ny_cli_header("Targets",
                "cross-compilation presets; use with --cross=<name>");
  static const char *presets[][3] = {
      {"linux-x64", "x86_64-linux-gnu", "qemu-x86_64"},
      {"linux-x86_64", "x86_64-linux-gnu", "qemu-x86_64"},
      {"linux-arm64", "aarch64-linux-gnu", "qemu-aarch64"},
      {"linux-aarch64", "aarch64-linux-gnu", "qemu-aarch64"},
      {"linux-armhf", "arm-linux-gnueabihf", "qemu-arm"},
      {"linux-arm", "arm-linux-gnueabihf", "qemu-arm"},
      {"linux-riscv64", "riscv64-linux-gnu", "qemu-riscv64"},
      {"windows-x64", "x86_64-w64-windows-gnu", "wine"},
  };
  int np = sizeof(presets) / sizeof(presets[0]);
  ny_cli_section("Presets");
  printf("  %s%-20s %-30s %s%s\n", clr(NY_CLR_BOLD), "PRESET", "TRIPLE",
         "RUNNER", clr(NY_CLR_RESET));
  for (int i = 0; i < np; i++) {
    char *runner_path = ny_doctor_which(presets[i][2]);
    printf("  %-20s %-30s %s\n", presets[i][0], presets[i][1],
           runner_path ? runner_path : presets[i][2]);
    free(runner_path);
  }
  printf("\n  Usage: ny --cross=<preset> [--cross-run] file.ny\n");
  printf("  Raw triples also accepted: ny --cross=aarch64-linux-gnu file.ny\n");
  printf("\n%s%s%s Targets complete.\n", clr(NY_CLR_GREEN),
         ny_ui_mark("success"), clr(NY_CLR_RESET));
}

static int ny_wasm_name_cmp(const void *a, const void *b) {
  return strcmp(*(char *const *)a, *(char *const *)b);
}

/*
 * Wasm function values are table slots 1, 2, 3...: an odd slot reads as a
 * tagged integer and every slot fails the runtime's "< 0x1000 is not a
 * pointer" checks. Before clang sees the IR, rewrite each value use of a
 * defined function, `ptrtoint (ptr @f to i64)`, into an even address above
 * linear memory, 2*slot + NY_WASM_FN_BASE. The browser host decodes it in
 * rt_call*. Calls never go through these values (they use rt_call*), and
 * LLVM still folds the add/add constant expressions.
 */
#define NY_WASM_FN_BASE "1610612736" /* 0x60000000, above the 1 GiB cap */
static char *ny_wasm_read_file(const char *path, size_t *len_out) {
  FILE *f = fopen(path, "rb");
  if (!f)
    return NULL;
  fseek(f, 0, SEEK_END);
  long n = ftell(f);
  fseek(f, 0, SEEK_SET);
  char *buf = n >= 0 ? malloc((size_t)n + 1) : NULL;
  if (buf && fread(buf, 1, (size_t)n, f) != (size_t)n) {
    free(buf);
    buf = NULL;
  }
  fclose(f);
  if (buf) {
    buf[n] = 0;
    *len_out = (size_t)n;
  }
  return buf;
}

static bool ny_wasm_symbol_end(const char *p, const char **end) {
  if (*p == '"') {
    const char *q = strchr(p + 1, '"');
    if (!q)
      return false;
    *end = q + 1;
    return true;
  }
  const char *q = p;
  while (*q && (isalnum((unsigned char)*q) || *q == '_' || *q == '.' ||
                *q == '$' || *q == '-'))
    q++;
  *end = q;
  return q > p;
}

/*
 * Pure scalar runtime helpers defined inside the wasm module. Imported from
 * JS they cost a wasm-to-JS call each (rt_store32_idx ran 50M times for one
 * CPU-rendered Museum frame); defined here clang inlines them. Each body
 * matches the native runtime fast path (src/code/backend/runtime). A helper
 * is replaced only when its declaration has exactly this signature.
 */
typedef struct {
  const char *decl;
  const char *body;
  const char *needs;
} ny_wasm_prelude_fn;

static const ny_wasm_prelude_fn ny_wasm_prelude[] = {
    {"declare i64 @rt_store8_idx(i64, i64, i64)",
     "define internal i64 @rt_store8_idx(i64 %a, i64 %i, i64 %v) {\n"
     "  %io = and i64 %i, 1\n  %is = ashr i64 %i, 1\n"
     "  %iodd = icmp ne i64 %io, 0\n"
     "  %off = select i1 %iodd, i64 %is, i64 %i\n"
     "  %vo = and i64 %v, 1\n  %vs = ashr i64 %v, 1\n"
     "  %vodd = icmp ne i64 %vo, 0\n"
     "  %v1 = select i1 %vodd, i64 %vs, i64 %v\n"
     "  %p = add i64 %a, %off\n  %pp = inttoptr i64 %p to ptr\n"
     "  %b = trunc i64 %v1 to i8\n  store i8 %b, ptr %pp, align 1\n"
     "  ret i64 %v\n}",
     NULL},
    {"declare i64 @rt_load8_idx(i64, i64)",
     "define internal i64 @rt_load8_idx(i64 %a, i64 %i) {\n"
     "  %io = and i64 %i, 1\n  %is = ashr i64 %i, 1\n"
     "  %iodd = icmp ne i64 %io, 0\n"
     "  %off = select i1 %iodd, i64 %is, i64 %i\n"
     "  %p = add i64 %a, %off\n  %pp = inttoptr i64 %p to ptr\n"
     "  %b = load i8, ptr %pp, align 1\n"
     "  %z = zext i8 %b to i64\n"
     "  %s = shl i64 %z, 1\n  %r = or i64 %s, 1\n  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_load32_idx(i64, i64)",
     "define internal i64 @rt_load32_idx(i64 %a, i64 %i) {\n"
     "  %io = and i64 %i, 1\n  %is = ashr i64 %i, 1\n"
     "  %iodd = icmp ne i64 %io, 0\n"
     "  %off = select i1 %iodd, i64 %is, i64 %i\n"
     "  %p = add i64 %a, %off\n  %pp = inttoptr i64 %p to ptr\n"
     "  %w = load i32, ptr %pp, align 1\n"
     "  %z = zext i32 %w to i64\n"
     "  %s = shl i64 %z, 1\n  %r = or i64 %s, 1\n  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_load64_idx(i64, i64)",
     "define internal i64 @rt_load64_idx(i64 %a, i64 %i) {\n"
     "  %io = and i64 %i, 1\n  %is = ashr i64 %i, 1\n"
     "  %iodd = icmp ne i64 %io, 0\n"
     "  %off = select i1 %iodd, i64 %is, i64 %i\n"
     "  %p = add i64 %a, %off\n  %pp = inttoptr i64 %p to ptr\n"
     "  %r = load i64, ptr %pp, align 1\n  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_store32_idx(i64, i64, i64)",
     "define internal i64 @rt_store32_idx(i64 %a, i64 %i, i64 %v) {\n"
     "  %io = and i64 %i, 1\n  %is = ashr i64 %i, 1\n"
     "  %iodd = icmp ne i64 %io, 0\n"
     "  %off = select i1 %iodd, i64 %is, i64 %i\n"
     "  %vo = and i64 %v, 1\n  %vs = ashr i64 %v, 1\n"
     "  %vodd = icmp ne i64 %vo, 0\n"
     "  %v1 = select i1 %vodd, i64 %vs, i64 %v\n"
     "  %vf = icmp eq i64 %v, 2\n  %v2 = select i1 %vf, i64 0, i64 %v1\n"
     "  %vt = icmp eq i64 %v, 8\n  %v3 = select i1 %vt, i64 1, i64 %v2\n"
     "  %p = add i64 %a, %off\n  %pp = inttoptr i64 %p to ptr\n"
     "  %w = trunc i64 %v3 to i32\n  store i32 %w, ptr %pp, align 1\n"
     "  ret i64 %v\n}",
     NULL},
    {"declare i64 @rt_store64_idx(i64, i64, i64)",
     "define internal i64 @rt_store64_idx(i64 %a, i64 %i, i64 %v) {\n"
     "  %io = and i64 %i, 1\n  %is = ashr i64 %i, 1\n"
     "  %iodd = icmp ne i64 %io, 0\n"
     "  %off = select i1 %iodd, i64 %is, i64 %i\n"
     "  %p = add i64 %a, %off\n  %pp = inttoptr i64 %p to ptr\n"
     "  store i64 %v, ptr %pp, align 1\n  ret i64 %v\n}",
     NULL},
    {"declare i64 @rt_memcpy_raw(i64, i64, i64)",
     "define internal i64 @rt_memcpy_raw(i64 %dst, i64 %src, i64 %n) {\n"
     "  %pos = icmp sgt i64 %n, 0\n  %dok = icmp ne i64 %dst, 0\n  %sok = icmp ne i64 %src, 0\n"
     "  %ok1 = and i1 %pos, %dok\n  %ok = and i1 %ok1, %sok\n"
     "  br i1 %ok, label %do, label %done\n"
     "do:\n"
     "  %dp = inttoptr i64 %dst to ptr\n  %sp = inttoptr i64 %src to ptr\n"
     "  call void @llvm.memcpy.p0.p0.i64(ptr %dp, ptr %sp, i64 %n, i1 false)\n"
     "  br label %done\n"
     "done:\n  ret i64 %dst\n}",
     "declare void @llvm.memcpy.p0.p0.i64(ptr noalias writeonly, ptr noalias readonly, i64, i1 immarg)"},
    {"declare i64 @rt_memmove_raw(i64, i64, i64)",
     "define internal i64 @rt_memmove_raw(i64 %dst, i64 %src, i64 %n) {\n"
     "  %pos = icmp sgt i64 %n, 0\n  %dok = icmp ne i64 %dst, 0\n  %sok = icmp ne i64 %src, 0\n"
     "  %ok1 = and i1 %pos, %dok\n  %ok = and i1 %ok1, %sok\n"
     "  br i1 %ok, label %do, label %done\n"
     "do:\n"
     "  %dp = inttoptr i64 %dst to ptr\n  %sp = inttoptr i64 %src to ptr\n"
     "  call void @llvm.memmove.p0.p0.i64(ptr %dp, ptr %sp, i64 %n, i1 false)\n"
     "  br label %done\n"
     "done:\n  ret i64 %dst\n}",
     "declare void @llvm.memmove.p0.p0.i64(ptr, ptr readonly, i64, i1 immarg)"},
    {"declare i64 @rt_memset_raw(i64, i64, i64)",
     "define internal i64 @rt_memset_raw(i64 %dst, i64 %v, i64 %n) {\n"
     "  %pos = icmp sgt i64 %n, 0\n  %dok = icmp ne i64 %dst, 0\n"
     "  %ok = and i1 %pos, %dok\n"
     "  br i1 %ok, label %do, label %done\n"
     "do:\n"
     "  %dp = inttoptr i64 %dst to ptr\n  %b = trunc i64 %v to i8\n"
     "  call void @llvm.memset.p0.i64(ptr %dp, i8 %b, i64 %n, i1 false)\n"
     "  br label %done\n"
     "done:\n  ret i64 %dst\n}",
     "declare void @llvm.memset.p0.i64(ptr writeonly, i8, i64, i1 immarg)"},
    {"declare i64 @rt_f64_bits(double)",
     "define internal i64 @rt_f64_bits(double %x) {\n"
     "  %b = bitcast double %x to i64\n  ret i64 %b\n}",
     NULL},
    {"declare double @rt_f64_from_bits(i64)",
     "define internal double @rt_f64_from_bits(i64 %x) {\n"
     "  %b = bitcast i64 %x to double\n  ret double %b\n}",
     NULL},
    {"declare i64 @rt_bool_not(i64)",
     "define internal i64 @rt_bool_not(i64 %v) {\n"
     "  %z = icmp eq i64 %v, 0\n  %f = icmp eq i64 %v, 2\n"
     "  %o = or i1 %z, %f\n  %r = zext i1 %o to i64\n  ret i64 %r\n}",
     NULL},
    {"declare double @rt_f64_max(double, double)",
     "define internal double @rt_f64_max(double %a, double %b) {\n"
     "  %c = fcmp ogt double %a, %b\n"
     "  %r = select i1 %c, double %a, double %b\n  ret double %r\n}",
     NULL},
    {"declare double @rt_f64_min(double, double)",
     "define internal double @rt_f64_min(double %a, double %b) {\n"
     "  %c = fcmp olt double %a, %b\n"
     "  %r = select i1 %c, double %a, double %b\n  ret double %r\n}",
     NULL},
    {"declare double @rt_f64_abs(double)",
     "define internal double @rt_f64_abs(double %x) {\n"
     "  %r = call double @llvm.fabs.f64(double %x)\n  ret double %r\n}",
     "declare double @llvm.fabs.f64(double)"},
    {"declare double @rt_f64_floor(double)",
     "define internal double @rt_f64_floor(double %x) {\n"
     "  %r = call double @llvm.floor.f64(double %x)\n  ret double %r\n}",
     "declare double @llvm.floor.f64(double)"},
    {"declare double @rt_f64_ceil(double)",
     "define internal double @rt_f64_ceil(double %x) {\n"
     "  %r = call double @llvm.ceil.f64(double %x)\n  ret double %r\n}",
     "declare double @llvm.ceil.f64(double)"},
    {"declare double @rt_f64_trunc(double)",
     "define internal double @rt_f64_trunc(double %x) {\n"
     "  %r = call double @llvm.trunc.f64(double %x)\n  ret double %r\n}",
     "declare double @llvm.trunc.f64(double)"},
    {"declare double @rt_sqrt_f64(double)",
     "define internal double @rt_sqrt_f64(double %x) {\n"
     "  %r = call double @llvm.sqrt.f64(double %x)\n  ret double %r\n}",
     "declare double @llvm.sqrt.f64(double)"},
    /*
     * Native casts with (int64_t)v; wasm traps on NaN or out-of-range
     * truncation, so saturate instead (NaN gives 0).
     */
    {"declare i64 @rt_f64_to_i64(double)",
     "define internal i64 @rt_f64_to_i64(double %x) {\n"
     "  %r = call i64 @llvm.fptosi.sat.i64.f64(double %x)\n  ret i64 %r\n}",
     "declare i64 @llvm.fptosi.sat.i64.f64(double)"},
    {"declare i64 @rt_box_i64(i64)",
     "define internal i64 @rt_box_i64(i64 %v) {\n"
     "  %s = shl i64 %v, 1\n  %r = or i64 %s, 1\n  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_unbox_i64(i64)",
     "define internal i64 @rt_unbox_i64(i64 %v) {\n"
     "  %o = and i64 %v, 1\n  %odd = icmp ne i64 %o, 0\n"
     "  %s = ashr i64 %v, 1\n  %r = select i1 %odd, i64 %s, i64 %v\n  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_tag_i64(i64)",
     "define internal i64 @rt_tag_i64(i64 %v) {\n"
     "  %s = shl i64 %v, 1\n  %r = or i64 %s, 1\n  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_tag(i64)",
     "define internal i64 @rt_tag(i64 %v) {\n"
     "  %s = shl i64 %v, 1\n  %r = or i64 %s, 1\n  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_ffi_untag_ptr(i64)",
     "define internal i64 @rt_ffi_untag_ptr(i64 %v) {\n"
     "  %o = and i64 %v, 1\n  %odd = icmp ne i64 %o, 0\n"
     "  %s = ashr i64 %v, 1\n  %r = select i1 %odd, i64 %s, i64 %v\n  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_is_bool_obj(i64)",
     "define internal i64 @rt_is_bool_obj(i64 %v) {\n"
     "  %f = icmp eq i64 %v, 2\n  %t = icmp eq i64 %v, 4\n"
     "  %b = or i1 %f, %t\n  %r = select i1 %b, i64 4, i64 2\n  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_ptr_add_i64(i64, i64)",
     "define internal i64 @rt_ptr_add_i64(i64 %p, i64 %off) {\n"
     "  %r = add i64 %p, %off\n  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_tbuf_len_raw(i64)",
     "define internal i64 @rt_tbuf_len_raw(i64 %b) {\n"
     "  %ge = icmp uge i64 %b, 4096\n"
     "  %al = and i64 %b, 7\n  %ok_al = icmp eq i64 %al, 0\n"
     "  %pg = call i32 @llvm.wasm.memory.size.i32(i32 0)\n"
     "  %pg64 = zext i32 %pg to i64\n  %lim = shl i64 %pg64, 16\n"
     "  %lt = icmp ule i64 %b, %lim\n"
     "  %ok1 = and i1 %ge, %ok_al\n  %ok = and i1 %ok1, %lt\n"
     "  br i1 %ok, label %chk, label %zero\n"
     "chk:\n"
     "  %mp = add i64 %b, -32\n  %mptr = inttoptr i64 %mp to ptr\n"
     "  %magic = load i64, ptr %mptr, align 8\n"
     "  %ism = icmp eq i64 %magic, 5645636251760872775\n"
     "  br i1 %ism, label %rd, label %zero\n"
     "rd:\n"
     "  %cp = add i64 %b, -24\n  %cptr = inttoptr i64 %cp to ptr\n"
     "  %cnt = load i64, ptr %cptr, align 8\n  ret i64 %cnt\n"
     "zero:\n  ret i64 0\n}",
     "declare i32 @llvm.wasm.memory.size.i32(i32)"},
    {"declare i64 @rt_any_to_i64(i64)",
     "define internal i64 @rt_any_to_i64(i64 %v) {\n"
     "  %o = and i64 %v, 1\n  %odd = icmp ne i64 %o, 0\n"
     "  br i1 %odd, label %untag, label %even\n"
     "untag:\n"
     "  %s = ashr i64 %v, 1\n  ret i64 %s\n"
     "even:\n"
     "  %is_t = icmp eq i64 %v, 4\n  br i1 %is_t, label %ret1, label %not_t\n"
     "ret1:\n  ret i64 1\n"
     "not_t:\n"
     "  %is_z = icmp eq i64 %v, 0\n  %is_f = icmp eq i64 %v, 2\n"
     "  %is_zf = or i1 %is_z, %is_f\n  br i1 %is_zf, label %ret0, label %chk_ptr\n"
     "ret0:\n  ret i64 0\n"
     "chk_ptr:\n"
     "  %ge = icmp uge i64 %v, 4096\n"
     "  %al = and i64 %v, 7\n  %ok_al = icmp eq i64 %al, 0\n"
     "  %pg = call i32 @llvm.wasm.memory.size.i32(i32 0)\n"
     "  %pg64 = zext i32 %pg to i64\n  %lim = shl i64 %pg64, 16\n"
     "  %end = add i64 %v, 8\n  %lt = icmp ule i64 %end, %lim\n"
     "  %ok1 = and i1 %ge, %ok_al\n  %ok = and i1 %ok1, %lt\n"
     "  br i1 %ok, label %chk_tag, label %ret_v\n"
     "chk_tag:\n"
     "  %tp = add i64 %v, -8\n  %tptr = inttoptr i64 %tp to ptr\n"
     "  %tag = load i64, ptr %tptr, align 8\n"
     "  %is_flt = icmp eq i64 %tag, 110\n  br i1 %is_flt, label %unflt, label %ret_v\n"
     "unflt:\n"
     "  %fptr = inttoptr i64 %v to ptr\n"
     "  %fv = load double, ptr %fptr, align 8\n"
     "  %iv = call i64 @llvm.fptosi.sat.i64.f64(double %fv)\n  ret i64 %iv\n"
     "ret_v:\n  ret i64 %v\n}",
     "declare i32 @llvm.wasm.memory.size.i32(i32)"},
    {"declare i64 @rt_free_local(i64)",
     "define internal i64 @rt_free_local(i64 %v) {\n  ret i64 0\n}", NULL},
    {"declare i64 @rt_free_local_str(i64)",
     "define internal i64 @rt_free_local_str(i64 %v) {\n  ret i64 0\n}", NULL},
    {"declare i64 @rt_wasm_heap_base()",
     "define internal i64 @rt_wasm_heap_base() {\n"
     "  %p = ptrtoint ptr @__heap_base to i32\n"
     "  %r = zext i32 %p to i64\n  ret i64 %r\n}",
     "@__heap_base = external global i8"},
    {"declare i64 @rt_wasm_memory_size()",
     "define internal i64 @rt_wasm_memory_size() {\n"
     "  %n = call i32 @llvm.wasm.memory.size.i32(i32 0)\n"
     "  %r = zext i32 %n to i64\n  ret i64 %r\n}",
     "declare i32 @llvm.wasm.memory.size.i32(i32)"},
    {"declare i64 @rt_wasm_memory_grow(i64)",
     "define internal i64 @rt_wasm_memory_grow(i64 %pages) {\n"
     "  %p = trunc i64 %pages to i32\n"
     "  %n = call i32 @llvm.wasm.memory.grow.i32(i32 0, i32 %p)\n"
     "  %r = sext i32 %n to i64\n  ret i64 %r\n}",
     "declare i32 @llvm.wasm.memory.grow.i32(i32, i32)"},
    {"declare i64 @rt_wasm_black_box(i64)",
     "define internal i64 @rt_wasm_black_box(i64 %x) {\n"
     "  %r = tail call i64 asm sideeffect \"\", \"=r,0,~{memory}\"(i64 %x)\n"
     "  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_wasm_load8(i64, i64)",
     "define internal i64 @rt_wasm_load8(i64 %a, i64 %i) {\n"
     "  %p = add i64 %a, %i\n  %pp = inttoptr i64 %p to ptr\n"
     "  %b = load i8, ptr %pp, align 1\n"
     "  %r = zext i8 %b to i64\n  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_wasm_load32_le(i64, i64)",
     "define internal i64 @rt_wasm_load32_le(i64 %a, i64 %i) {\n"
     "  %p = add i64 %a, %i\n  %pp = inttoptr i64 %p to ptr\n"
     "  %w = load i32, ptr %pp, align 1\n"
     "  %r = zext i32 %w to i64\n  ret i64 %r\n}",
     NULL},
    {"declare i64 @rt_wasm_store32_le(i64, i64, i64)",
     "define internal i64 @rt_wasm_store32_le(i64 %a, i64 %i, i64 %v) {\n"
     "  %p = add i64 %a, %i\n  %pp = inttoptr i64 %p to ptr\n"
     "  %w = trunc i64 %v to i32\n  store i32 %w, ptr %pp, align 1\n"
     "  ret i64 %v\n}",
     NULL},
    {"declare i64 @rt_wasm_store64_le(i64, i64, i64)",
     "define internal i64 @rt_wasm_store64_le(i64 %a, i64 %i, i64 %v) {\n"
     "  %p = add i64 %a, %i\n  %pp = inttoptr i64 %p to ptr\n"
     "  store i64 %v, ptr %pp, align 1\n  ret i64 %v\n}",
     NULL},
};

/*
 * Replaces matching declaration lines in IR with the prelude bodies.
 * Collect exact declaration matches in source order. Copy the IR once,
 * even when a large NYR module uses every helper. Shared LLVM intrinsics
 * must be declared once, including declarations later in the input.
 */
static char *ny_wasm_apply_prelude(char *ir, size_t *len) {
  enum { N = sizeof(ny_wasm_prelude) / sizeof(ny_wasm_prelude[0]) };
  struct {
    const char *start, *end;
    size_t index;
  } edits[N];
  bool found[N] = {false}, declared[N] = {false};
  size_t decl_len[N], prefix_len[N], count = 0;
  for (size_t k = 0; k < N; k++) {
    const char *need = ny_wasm_prelude[k].needs;
    const char *paren = need ? strchr(need, '(') : NULL;
    prefix_len[k] = paren ? (size_t)(paren - need) + 1 : 0;
    decl_len[k] = strlen(ny_wasm_prelude[k].decl);
  }

  for (const char *p = ir; (p = strstr(p, "declare ")); p += 8) {
    if (p != ir && p[-1] != '\n')
      continue;
    for (size_t k = 0; k < N; k++) {
      const ny_wasm_prelude_fn *fn = &ny_wasm_prelude[k];
      if (prefix_len[k] && !strncmp(p, fn->needs, prefix_len[k]))
        declared[k] = true;
      if (found[k] || strncmp(p, fn->decl, decl_len[k]))
        continue;
      if (p[decl_len[k]] != ' ' && p[decl_len[k]] != '\n')
        continue;
      const char *end = strchr(p, '\n');
      edits[count].start = p;
      edits[count].end = end ? end : ir + *len;
      edits[count++].index = k;
      found[k] = true;
    }
  }
  if (!count)
    return ir;

  size_t cap = *len + 1;
  for (size_t i = 0; i < count; i++) {
    const ny_wasm_prelude_fn *fn = &ny_wasm_prelude[edits[i].index];
    cap += strlen(fn->body) + (fn->needs ? strlen(fn->needs) + 1 : 0);
  }
  char *out = malloc(cap);
  if (!out) {
    free(ir);
    return NULL;
  }
  char *dst = out;
  const char *src = ir;
  for (size_t i = 0; i < count; i++) {
    size_t k = edits[i].index;
    const ny_wasm_prelude_fn *fn = &ny_wasm_prelude[k];
    size_t n = (size_t)(edits[i].start - src);
    memcpy(dst, src, n);
    dst += n;
    if (fn->needs && !declared[k]) {
      dst += sprintf(dst, "%s\n", fn->needs);
      for (size_t j = 0; j < N; j++)
        if (ny_wasm_prelude[j].needs &&
            !strcmp(fn->needs, ny_wasm_prelude[j].needs))
          declared[j] = true;
    }
    n = strlen(fn->body);
    memcpy(dst, fn->body, n);
    dst += n;
    src = edits[i].end;
  }
  size_t tail = *len - (size_t)(src - ir);
  memcpy(dst, src, tail + 1);
  *len = (size_t)(dst - out) + tail;
  free(ir);
  return out;
}

static int ny_wasm_encode_function_values(const char *path) {
  size_t len = 0;
  char *ir = ny_wasm_read_file(path, &len);
  if (!ir)
    return -1;
  /*
   * Defined function names, as written after "define ... @".
   */
  size_t cap = 1024, count = 0;
  char **names = malloc(cap * sizeof(char *));
  for (const char *line = ir; line && *line;) {
    if (strncmp(line, "define ", 7) == 0) {
      const char *at = strchr(line, '@');
      const char *nl = strchr(line, '\n');
      const char *end = NULL;
      if (at && (!nl || at < nl) && ny_wasm_symbol_end(at + 1, &end)) {
        if (count == cap)
          names = realloc(names, (cap *= 2) * sizeof(char *));
        names[count++] = strndup(at + 1, (size_t)(end - at - 1));
      }
    }
    const char *nl = strchr(line, '\n');
    line = nl ? nl + 1 : NULL;
  }
  /*
   * A sorted list keeps the membership test cheap on 100k functions.
   */
  qsort(names, count, sizeof(char *),
        ny_wasm_name_cmp);
  static const char pat[] = "ptrtoint (ptr @";
  size_t out_cap = len + len / 4 + 1024, out_len = 0, rewritten = 0;
  char *out = malloc(out_cap);
  const char *p = ir;
  while (*p) {
    const char *hit = strstr(p, pat);
    if (!hit)
      hit = p + strlen(p);
    size_t chunk = (size_t)(hit - p);
    if (out_len + chunk + 1 >= out_cap)
      out = realloc(out, out_cap = (out_len + chunk) * 2 + 1024);
    memcpy(out + out_len, p, chunk);
    out_len += chunk;
    if (!*hit)
      break;
    const char *sym = hit + sizeof(pat) - 1, *end = NULL;
    bool done = false;
    if (ny_wasm_symbol_end(sym, &end) && strncmp(end, " to i64)", 8) == 0) {
      char *name = strndup(sym, (size_t)(end - sym));
      bool is_fn = bsearch(&name, names, count, sizeof(char *),
                           ny_wasm_name_cmp) != NULL;
      if (is_fn) {
        size_t sl = (size_t)(end - sym);
        size_t need = 3 * sl + 160;
        if (out_len + need >= out_cap)
          out = realloc(out, out_cap = (out_len + need) * 2);
        out_len += (size_t)sprintf(
            out + out_len,
            "add (i64 add (i64 ptrtoint (ptr @%s to i64), i64 ptrtoint (ptr @%s to i64)), i64 " NY_WASM_FN_BASE ")",
            name, name);
        p = end + 8;
        done = true;
        rewritten++;
      }
      free(name);
    }
    if (!done) {
      if (out_len + sizeof(pat) >= out_cap)
        out = realloc(out, out_cap = out_cap * 2);
      memcpy(out + out_len, hit, sizeof(pat) - 1);
      out_len += sizeof(pat) - 1;
      p = hit + sizeof(pat) - 1;
    }
  }
  for (size_t i = 0; i < count; i++)
    free(names[i]);
  free(names);
  free(ir);
  out[out_len] = '\0';
  out = ny_wasm_apply_prelude(out, &out_len);
  if (!out)
    return -1;
  FILE *f = fopen(path, "wb");
  int rc = f && fwrite(out, 1, out_len, f) == out_len ? (int)rewritten : -1;
  if (f)
    fclose(f);
  free(out);
  return rc;
}

static int ny_run_wasm_info(const char *path) {
  if (!path || !*path) {
    fprintf(stderr, "ny: --wasm-info requires a .wasm file path\n");
    return 1;
  }
  char *objdump = ny_doctor_which("wasm-objdump");
  if (!objdump) {
    fprintf(stderr, "ny: --wasm-info requires wasm-objdump (install wabt)\n");
    return 1;
  }
  const char *args[] = {objdump, "-x", "--", path, NULL};
  char *listing = NULL;
  int status = ny_process_capture(args, &listing, false);
  free(objdump);
  if (status != 0 || !listing) {
    free(listing);
    fprintf(stderr, "ny: wasm-objdump failed with status %d\n", status);
    return 1;
  }
  printf("Wasm info: %s\n\n", path);
  int in_import = 0, in_export = 0;
  for (char *line = listing; *line;) {
    char *end = strchr(line, '\n');
    if (end) *end = '\0';
    if (strstr(line, "Import[")) in_import = 1;
    else if (strstr(line, "Export[")) { in_import = 0; in_export = 1; }
    else {
      if (line[0] != ' ' && line[0] != '\t') in_import = in_export = 0;
      if (in_import || in_export) puts(line);
    }
    if (!end) break;
    line = end + 1;
  }
  free(listing);
  return 0;
}

static void ny_report_peak_rss(const ny_options *opt) {
  if (!opt || !opt->report_peak_rss)
    return;
#ifdef _WIN32
  if (opt->verbosity >= 6)
    ny_dbg_heuristic_event(
        "RESOURCE", "process CPU/RSS metrics unavailable on this platform");
  else
    fprintf(stderr, "peak-rss: unavailable on this platform\n");
#else
  struct rusage usage;
  if (getrusage(RUSAGE_SELF, &usage) != 0) {
    if (opt->verbosity >= 6)
      ny_dbg_heuristic_event("RESOURCE", "getrusage failed: %s",
                             strerror(errno));
    else
      perror("getrusage");
    return;
  }
  /*
   * Linux reports KiB; macOS reports bytes.
   */
#ifdef __APPLE__
  unsigned long long bytes = (unsigned long long)usage.ru_maxrss;
#else
  unsigned long long bytes = (unsigned long long)usage.ru_maxrss * 1024ULL;
#endif
  if (opt->verbosity >= 6) {
    double user_ms = (double)usage.ru_utime.tv_sec * 1000.0 +
                     (double)usage.ru_utime.tv_usec / 1000.0;
    double system_ms = (double)usage.ru_stime.tv_sec * 1000.0 +
                       (double)usage.ru_stime.tv_usec / 1000.0;
    ny_dbg_heuristic_event(
        "RESOURCE",
        "process user_cpu=%.1fms system_cpu=%.1fms peak_rss=%.1fMiB (%llu "
        "bytes) context_switches=%ld voluntary/%ld involuntary",
        user_ms, system_ms, (double)bytes / (1024.0 * 1024.0), bytes,
        usage.ru_nvcsw, usage.ru_nivcsw);
  } else {
    fprintf(stderr, "peak-rss: %llu bytes (%.1f MiB)\n", bytes,
            (double)bytes / (1024.0 * 1024.0));
  }
#endif
}

/*
 * Run the in-process backend regression drivers, which live in the sibling
 * ny-backend-test binary so routine compiler builds skip them.
 */
static int ny_exec_backend_test_tool(const char *group) {
#ifndef _WIN32
  char self[PATH_MAX];
  ssize_t n = readlink("/proc/self/exe", self, sizeof(self) - 1);
  if (n > 0) {
    self[n] = '\0';
    char *slash = strrchr(self, '/');
    char tool[PATH_MAX];
    if (slash) {
      *slash = '\0';
      if (snprintf(tool, sizeof(tool), "%s/ny-backend-test", self) <
              (int)sizeof(tool) &&
          access(tool, X_OK) == 0) {
        char *tool_argv[] = {tool, (char *)group, NULL};
        execv(tool, tool_argv);
        perror("ny: exec ny-backend-test");
        return 127;
      }
    }
  }
#endif
  (void)group;
  fprintf(stderr,
          "ny: backend tests are built on demand: run `cmake --build <build-dir> "
          "--target ny-backend-test` (./make check --with-preflight does it), "
          "then <build-dir>/ny-backend-test [GROUP]\n");
  return 2;
}

int main(int argc, char **argv, char **envp) {
  /*
   * Elevation support (--elevate): snapshot the pristine invocation before
   * anything below can rewrite argv or mutate the environment, and, in the
   * re-exec'd privileged child, restore that snapshot.  Both hooks must
   * stay at the very top of main.
   */
  ny_elevate_capture(argc, argv, envp);
  (void)ny_elevate_after_exec(argc, argv);
#if defined(__GLIBC__)
  /*
   * A large compile allocates and frees gigabytes in many threads. glibc's
   * defaults return freed heap to the kernel eagerly and serve big blocks with
   * mmap, so the same pages are faulted in again and again (~25% of suite CPU
   * was system time). Keep freed memory and pad heap growth. An explicit
   * GLIBC_TUNABLES setting from the user wins.
   */
  if (!getenv("GLIBC_TUNABLES")) {
    mallopt(M_TRIM_THRESHOLD, 1 << 30);
    mallopt(M_MMAP_THRESHOLD, 32 << 20);
    mallopt(M_TOP_PAD, 256 << 20);
  }
#endif
#ifndef _WIN32
  /*
   * increase stack for large frames in clang_import for complex headers
   */
  struct rlimit rl;
  if (getrlimit(RLIMIT_STACK, &rl) == 0) {
    /*
     * Limitless: request infinite stack like real compilers (no artificial
     * cap). OS will enforce practical limits.
     */
    rlim_t want = RLIM_INFINITY;
    if (rl.rlim_cur != RLIM_INFINITY) {
      rl.rlim_cur = want;
      if (rl.rlim_max != RLIM_INFINITY)
        rl.rlim_max = want;
      (void)setrlimit(RLIMIT_STACK, &rl);
    }
  }
#endif
  ny_load_default_config();
  uint64_t check_identity = 0;
  if (argc > 1 && !strcmp(argv[1], "check")) {
    int first = 2;
    while (first < argc && argv[first][0] == '-') {
      const char *a = argv[first++];
      if (!strcmp(a, "--help") || !strcmp(a, "-h")) {
        puts("ny check [--strict] [--check=...] [--target=...] PATH...\n"
             "Validate through ABI checking without executing. See ny --help check.");
        return 0;
      }
      if (strcmp(a, "--strict") && strcmp(a, "-no-std") &&
          strncmp(a, "--target=", 9) && strncmp(a, "--check=", 8) &&
          strncmp(a, "--type-solver=", 14) && strncmp(a, "--warn=", 7) &&
          strncmp(a, "--proof-solver=", 15) && strncmp(a, "--native-backend=", 17)) {
        fprintf(stderr, "ny check: unsupported option %s\n", a);
        return 2;
      }
    }
    if (first == argc) {
      fputs("usage: ny check [flags] PATH...\n", stderr);
      return 2;
    }
    for (int i = first; i < argc; ++i) {
      struct stat st;
      if (*argv[i] == '-' || *argv[i] == '@' || stat(argv[i], &st) ||
          !S_ISREG(st.st_mode)) {
        fprintf(stderr, "ny check: expected source file: %s\n", argv[i]);
        return 2;
      }
    }
    if (first + 1 < argc) {
      /*
       * Registries and arenas are per compilation. Isolate independent roots.
       */
      const char **args = calloc(first + 2, sizeof(*args));
      if (!args) return 2;
      for (int i = 0; i < first; ++i) args[i] = argv[i];
      args[0] = ny_get_executable_path();
      int failed = 0;
      for (int i = first; i < argc; ++i) {
        args[first] = argv[i];
        if (ny_exec_spawn(args)) failed = 1;
      }
      free(args);
      return failed;
    }
    check_identity = 1;
    for (int i = 1; i < argc; ++i)
      check_identity = ny_hash64_u64(check_identity, ny_hash64_cstr(argv[i]));
    if (!check_identity) check_identity = 1;
    argv[1] = "--stop-after=abi";
  }
  int unified_rc = 0;
  if (ny_try_unified_tool(argc, argv, &unified_rc))
    return unified_rc;
  if (ny_argv_has_flag(argc, argv, "--native-vector-selftest")) {
    char selftest_err[256] = {0};
    if (!nyr_vector_selftest(selftest_err, sizeof(selftest_err))) {
      fprintf(stderr, "native vector selftest: %s\n",
              selftest_err[0] ? selftest_err : "failed");
      return 1;
    }
    puts("native register selftest: x86-64 XMM and AArch64 scalar FP/NEON "
         "allocation and encoding passed");
    return 0;
  }
  if (ny_argv_has_flag(argc, argv, "--incremental-selftest")) {
    return ny_incremental_selftest();
  }
  if (ny_argv_has_flag(argc, argv, "--proof-solver-selftest"))
    return ny_proof_solver_differential_selftest();
  if (ny_argv_has_flag(argc, argv, "--proof-policy-selftest"))
    return ny_proof_policy_differential_selftest();
  if (ny_argv_has_flag(argc, argv, "--type-row-test"))
    return ny_type_row_algebra_test();
  if (ny_argv_has_flag(argc, argv, "--nytrix-embed-test"))
    return nytrix_embedding_test();
  for (int i = 1; i < argc; ++i) {
    /*
     * The backend drivers are a separate, on-demand binary (see
     * src/code/test/backend/run.cmake); forward to it.
     */
    static const char option[] = "--backend-test";
    static const char option_prefix[] = "--backend-test=";
    static const char legacy_option[] = "--ir-opt-test";
    static const char legacy_option_prefix[] = "--ir-opt-test=";
    if (strcmp(argv[i], option) == 0 ||
        strcmp(argv[i], legacy_option) == 0) {
      const char *name =
          i + 1 < argc && argv[i + 1][0] != '-' ? argv[i + 1] : NULL;
      return ny_exec_backend_test_tool(name);
    }
    if (strncmp(argv[i], option_prefix, sizeof(option_prefix) - 1) == 0)
      return ny_exec_backend_test_tool(argv[i] + sizeof(option_prefix) - 1);
    if (strncmp(argv[i], legacy_option_prefix,
                sizeof(legacy_option_prefix) - 1) == 0)
      return ny_exec_backend_test_tool(argv[i] + sizeof(legacy_option_prefix) - 1);
  }

  bool trace_requested = ny_argv_has_flag(argc, argv, "-trace") ||
                         ny_argv_has_flag(argc, argv, "--trace");
  bool execution_trace_requested =
      ny_argv_has_flag(argc, argv, "-trace") ||
      ny_options_cli_list_has_item(argc, argv, "--trace", "exec");
  static const char *const trace_items[] = {
      "tokens", "parse", "scope",    "hm",   "unify",
      "trait",  "llvm",  "regalloc", "exec", "meta"};
  for (size_t i = 0;
       !trace_requested && i < sizeof(trace_items) / sizeof(trace_items[0]);
       ++i)
    trace_requested =
        ny_options_cli_list_has_item(argc, argv, "--trace", trace_items[i]);
  if (ny_argv_has_flag(argc, argv, "--doctor")) {
    ny_run_doctor();
    return 0;
  }
  if (ny_argv_has_flag(argc, argv, "--env")) {
    ny_run_env();
    return 0;
  }
  if (ny_argv_has_flag(argc, argv, "--targets")) {
    ny_run_targets();
    return 0;
  }
  int info_boundary = ny_cli_program_boundary(argc, argv);
  for (int i = 1; i < info_boundary; i++) {
    if (strncmp(argv[i], "--wasm-info=", 12) == 0) {
      return ny_run_wasm_info(argv[i] + 12);
    }
  }
  ny_options_validate_conflicts(argc, argv);
  /*
   * --wasm is a convenience shorthand for wasm32 target compilation
   */
  if (ny_argv_has_flag(argc, argv, "--wasm")) {
    static char *filtered_argv[256];
    static char *expanded_argv[256];
    int dst = 1;
    int program_boundary = ny_cli_program_boundary(argc, argv);
    int shifted_boundary = program_boundary;
    filtered_argv[0] = argv[0];
    for (int i = 1; i < argc; i++) {
      if (i < program_boundary && strcmp(argv[i], "--wasm") == 0) {
        shifted_boundary--;
        continue;
      }
      filtered_argv[dst++] = argv[i];
    }
    int filtered_argc = dst;
    dst = 1;
    expanded_argv[0] = filtered_argv[0];
    for (int i = 1; i < shifted_boundary; ++i)
      expanded_argv[dst++] = filtered_argv[i];
    expanded_argv[dst++] = (char *)"--native-backend=wasm";
    expanded_argv[dst++] = (char *)"--host-triple=wasm32-unknown-unknown";
    for (int i = shifted_boundary; i < filtered_argc; ++i)
      expanded_argv[dst++] = filtered_argv[i];
    expanded_argv[dst] = NULL;
    argv = expanded_argv;
    argc = dst;
  }
  /*
   * Parse --dbg-baseline[=PATH] early and strip it from argv: it records this
   * run's wall time + peak RSS into PATH (default .ny-baseline.json) as JSON,
   * or compares against an existing record and reports regressions. The
   * comparison is wall-clock advisory (±20% tolerance); CI can treat the
   * exit hint as a gate.
   */
  const char *dbg_baseline_path = NULL;
  {
    static char *baseline_argv[256];
    int program_boundary = ny_cli_program_boundary(argc, argv);
    int dst = 1;
    baseline_argv[0] = argv[0];
    for (int i = 1; i < program_boundary; i++) {
      if (strncmp(argv[i], "--dbg-baseline", 14) == 0 &&
          (argv[i][14] == '\0' || argv[i][14] == '=')) {
        dbg_baseline_path =
            argv[i][14] == '=' ? argv[i] + 15 : ".ny-baseline.json";
      }
    }
    for (int i = 1; i < argc; i++) {
      if (i < program_boundary && strncmp(argv[i], "--dbg-baseline", 14) == 0 &&
          (argv[i][14] == '\0' || argv[i][14] == '=')) {
        continue;
      }
      if (dst < 255)
        baseline_argv[dst++] = argv[i];
    }
    baseline_argv[dst] = NULL;
    if (dbg_baseline_path) {
      argv = baseline_argv;
      argc = dst;
    }
  }
  /*
   * Parse --profile-time and --runs=N early, then strip them from argv so
   * ny_options_parse doesn't choke on them. The actual timing loop runs after
   * all initialization is complete.
   */
  int profile_runs = 0;
  if (ny_argv_has_flag(argc, argv, "--profile-time")) {
    int program_boundary = ny_cli_program_boundary(argc, argv);
    profile_runs = 3;
    for (int i = 1; i < program_boundary; i++) {
      if (strncmp(argv[i], "--runs=", 7) == 0) {
        profile_runs = atoi(argv[i] + 7);
        if (profile_runs < 1)
          profile_runs = 1;
        break;
      }
    }
    /*
     * Strip --profile-time and --runs=N from argv
     */
    int dst = 1;
    for (int i = 1; i < argc; i++) {
      if (i < program_boundary && strcmp(argv[i], "--profile-time") == 0)
        continue;
      if (i < program_boundary && strncmp(argv[i], "--runs=", 7) == 0)
        continue;
      argv[dst++] = argv[i];
    }
    argc = dst;
  }
  /*
   * --cross=<triple> [--cross-run]: cross-compile with auto-detected toolchain
   */
  bool cross_run = false;
  const char *cross_triple = NULL;
  const char *cross_qemu = NULL;
  int program_boundary = ny_cli_program_boundary(argc, argv);
  for (int i = 1; i < program_boundary; i++) {
    if (strncmp(argv[i], "--cross=", 8) == 0) {
      cross_triple = argv[i] + 8;
      break;
    }
  }
  if (cross_triple && *cross_triple) {
    /*
     * Resolve preset names (e.g. "linux-arm64" → "aarch64-linux-gnu")
     */
    static const char *presets[][3] = {
        {"linux-x64", "x86_64-linux-gnu", "qemu-x86_64"},
        {"linux-x86_64", "x86_64-linux-gnu", "qemu-x86_64"},
        {"x86_64-linux", "x86_64-linux-gnu", "qemu-x86_64"},
        {"linux-arm64", "aarch64-linux-gnu", "qemu-aarch64"},
        {"linux-aarch64", "aarch64-linux-gnu", "qemu-aarch64"},
        {"aarch64-linux", "aarch64-linux-gnu", "qemu-aarch64"},
        {"linux-armhf", "arm-linux-gnueabihf", "qemu-arm"},
        {"linux-arm", "arm-linux-gnueabihf", "qemu-arm"},
        {"linux-riscv64", "riscv64-linux-gnu", "qemu-riscv64"},
        {"riscv64-linux", "riscv64-linux-gnu", "qemu-riscv64"},
        {"windows-x64", "x86_64-w64-windows-gnu", "wine"},
        {"windows-x86_64", "x86_64-w64-windows-gnu", "wine"},
    };
    int np = sizeof(presets) / sizeof(presets[0]);
    for (int p = 0; p < np; p++) {
      if (strcmp(cross_triple, presets[p][0]) == 0) {
        cross_triple = presets[p][1];
        cross_qemu = presets[p][2];
        break;
      }
    }
  }
  if (ny_argv_has_flag(argc, argv, "--cross-run")) {
    if (!cross_triple) {
      fprintf(stderr, "ny: --cross-run requires --cross=<triple>\n");
      return 2;
    }
    cross_run = true;
    int dst = 1;
    int shifted_boundary = program_boundary;
    for (int i = 1; i < argc; i++) {
      if (i < program_boundary && strcmp(argv[i], "--cross-run") == 0) {
        shifted_boundary--;
        continue;
      }
      argv[dst++] = argv[i];
    }
    argc = dst;
    program_boundary = shifted_boundary;
  }
  if (cross_triple) {
    if (!cross_triple || !*cross_triple) {
      fprintf(stderr, "ny: --cross requires a target triple (e.g. "
                      "--cross=aarch64-linux-gnu)\n");
      return 2;
    }
    /*
     * Auto-detect cross-compiler: try <triple>-gcc, then <triple>-clang
     */
    char cc_name[256];
    snprintf(cc_name, sizeof(cc_name), "%s-gcc", cross_triple);
    const char *configured_cc = getenv("NYTRIX_CC");
    if (!configured_cc || !*configured_cc) {
      char *cc_path = ny_doctor_which(cc_name);
      if (!cc_path && strcmp(cross_triple, "x86_64-w64-windows-gnu") == 0)
        cc_path = ny_doctor_which("x86_64-w64-mingw32-gcc");
      if (!cc_path) {
        snprintf(cc_name, sizeof(cc_name), "%s-clang", cross_triple);
        cc_path = ny_doctor_which(cc_name);
      }
      if (cc_path) {
        ny_setenv_force("NYTRIX_CC", cc_path);
        free(cc_path);
      }
    }
    /*
     * If cross-run, find QEMU/Wine.  Use preset runner if available, else
     * probe.
     */
    const char *configured_runner = getenv("NYTRIX_CROSS_RUNNER");
    if (cross_run && (!configured_runner || !*configured_runner)) {
      const char *runner = cross_qemu;
      if (!runner) {
        if (strstr(cross_triple, "windows") ||
            strstr(cross_triple, "mingw"))
          runner = "wine";
        else if (strstr(cross_triple, "aarch64") || strstr(cross_triple, "arm64"))
          runner = "qemu-aarch64";
        else if (strstr(cross_triple, "arm"))
          runner = "qemu-arm";
        else if (strstr(cross_triple, "riscv64"))
          runner = "qemu-riscv64";
        else if (strstr(cross_triple, "x86_64") ||
                 strstr(cross_triple, "amd64"))
          runner = "qemu-x86_64";
      }
      char *runner_path = runner ? ny_doctor_which(runner) : NULL;
      if (!runner_path) {
        fprintf(stderr, "ny: no cross runner found for %s\n", cross_triple);
        return 2;
      }
      ny_setenv_force("NYTRIX_CROSS_RUNNER", runner_path);
      free(runner_path);
    }
    /*
     * Strip --cross=... and insert --host-triple=...
     */
    static char *filtered_argv[256];
    static char *xargv[256];
    int dst = 1;
    filtered_argv[0] = argv[0];
    int shifted_boundary = program_boundary;
    for (int j = 1; j < argc; j++) {
      if (j < program_boundary && strncmp(argv[j], "--cross=", 8) == 0) {
        shifted_boundary--;
        continue;
      }
      filtered_argv[dst++] = argv[j];
    }
    argc = dst;
    program_boundary = shifted_boundary;
    dst = 1;
    xargv[0] = filtered_argv[0];
    for (int j = 1; j < program_boundary; ++j)
      xargv[dst++] = filtered_argv[j];
    xargv[dst++] = (char *)"--host-triple";
    xargv[dst++] = (char *)cross_triple;
    for (int j = program_boundary; j < argc; ++j)
      xargv[dst++] = filtered_argv[j];
    xargv[dst] = NULL;
    argv = xargv;
    argc = dst;
  }
  if (!getenv("NYTRIX_SHARE_ROOT") || !*getenv("NYTRIX_SHARE_ROOT")) {
    const char *share_root = ny_src_root();
    if (share_root && *share_root)
      ny_setenv_force("NYTRIX_SHARE_ROOT", share_root);
  }

  if (trace_requested) {
    ny_setenv_force("NYTRIX_TRACE", "1");
    g_trace_requested = 1;
    rt_trace_refresh_env();
  }
  if (execution_trace_requested)
    ny_setenv_force("NYTRIX_TRACE_CALLS", "1");
  ny_intern_init();
  atexit(ny_global_cleanup);
  if (g_trace_requested) {
    ny_jit_init_native_once();
  }
  ny_install_signal_handlers();

  /*
   * NYTRIX_TRACE is the single trace control: -trace forces it on, a
   * deliberate user value (e.g. NYTRIX_TRACE=all) survives, and nothing is
   * force-cleared behind the user's back.
   */
  if (trace_requested) {
    ny_setenv_force("NYTRIX_TRACE", "1");
  }
  if (execution_trace_requested)
    ny_setenv_force("NYTRIX_TRACE_CALLS", "1");
  rt_trace_refresh_env();

  ny_options opt;
  ny_options_init(&opt);
  ny_options_parse(&opt, argc, argv);
  if (check_identity) {
    opt.check_identity = check_identity;
    opt.native_only = opt.run_jit = opt.run_aot = false;
    opt.no_progress = opt.emit_only = true;
    opt.stop_after = NY_STOP_AFTER_ABI;
    ny_setenv("NYTRIX_STD_CACHE", "0", 1);
    ny_setenv("NYTRIX_STD_BC_CACHE_AUTO", "0", 1);
    ny_unsetenv("NYTRIX_STD_BC_CACHE");
    opt.std_bc_path = NULL;
  }
  if (cross_run) {
    opt.cross_runner = getenv("NYTRIX_CROSS_RUNNER");
    opt.run_aot = true;
    opt.run_jit = false;
    opt.emit_only = false;
  }
  /*
   * --elevate: when the invocation actually executes user code, re-exec the
   * whole ny process through pkexec/sudo.  Compile-only invocations (artifact
   * emission, --emit-only, bundle/clean-cache, help/version) stay with the
   * ordinary user so compiler outputs are never root-owned without a run.
   */
  {
    bool elevate_compile_only = opt.emit_only || opt.output_file != NULL;
    bool elevate_runs_user_code =
        opt.mode == NY_MODE_REPL ||
        (opt.mode == NY_MODE_RUN &&
         (((opt.input_file || opt.command_string) && !elevate_compile_only) ||
          (opt.nyr_run_bin_path && !opt.nyr_dump_bin) ||
          (!opt.input_file && !opt.command_string && !opt.nyr_run_bin_path &&
           !opt.native_from_nyir_path && !elevate_compile_only)));
    int elevated_rc = ny_elevate_maybe_launch(
        ny_elevate_resolve_mode(opt.elevate), elevate_runs_user_code);
    if (elevated_rc >= 0) {
      ny_options_free(&opt);
      return elevated_rc;
    }
  }
  bool gpu_backend_arg_seen = false;
  for (int i = 1; i < argc; ++i) {
    if (strcmp(argv[i], "--gpu-backend") == 0 ||
        strncmp(argv[i], "--gpu-backend=", 14) == 0) {
      gpu_backend_arg_seen = true;
      break;
    }
  }
  if (!gpu_backend_arg_seen)
    opt.gpu_backend = NULL;
  /*
   * Counted -v forms and the legacy --verbose=N option populate separate
   * fields.  Use the stronger level everywhere, including diagnostics that
   * run before native lowering reinitializes the debug subsystem.
   */
  if (opt.verbosity > opt.verbose)
    opt.verbose = opt.verbosity;
  /*
   * Level six is the source-focused investigation profile: keep the normal
   * compiler path, but collect timings and one process resource summary. A
   * bounded call graph gives context without dumping the linked stdlib graph.
   * Explicit callgraph depth/output choices remain untouched.
   */
  if (opt.verbose >= 6) {
    /*
     * Activate every centralized compiler trace by default. Individual
     * NY_TRACE_<FEATURE>=0 settings remain authoritative and can quiet a
     * noisy subsystem during a focused investigation. The legacy import
     * tracer logs every stdlib alias (often thousands); keep it quiet unless
     * the user explicitly requests it, while the loader still reports cache
     * and dependency summaries.
     */
    ny_setenv_force("NY_TRACE_DEEP", "1");
    ny_setenv("NYTRIX_TRACE_IMPORTS", "0", 0);
    opt.do_timing = true;
    opt.report_peak_rss = true;
    if (!opt.callgraph) {
      opt.callgraph = true;
      opt.callgraph_depth = 3;
    }
    if (opt.strip_override != 1)
      opt.debug_symbols = true;
    /*
     * Retain a reproducible source/IR bundle only when this compile fails.
     */
    opt.dump_on_error = true;
  }
  /*
   * At the highest verbosity include the per-pass NYIR report.  This is
   * opt-in-by-verbosity and does not request persistent debug artifacts.
   */
  if (opt.verbose >= 5 && !opt.dbg_format_json)
    opt.nyr_pass_stats = true;
  verbose_enabled = opt.verbose;
  ny_dbg_init_from_verbosity(opt.verbose);
  ny_dbg_set_filter(opt.dbg_filter);
  ny_dbg_set_delta_only(opt.dbg_delta_only);
  ny_dbg_set_json(opt.dbg_format_json);
  if (opt.nyr_bisect) {
    ny_setenv_force("NY_TRACE_BISECT", "1");
    ny_dbg_set_flag(NY_DBG_PASS, true);
    ny_dbg_set_flag(NY_DBG_VERIFY, true);
  }
  if (opt.nyr_fingerprint) {
    ny_setenv_force("NY_TRACE_FINGERPRINT", "1");
    /*
     * Default on with --nyr-fingerprint: execution profiling validates
     * growth candidates before they are called regressions.
     */
    ny_setenv_force("NYTRIX_FINGERPRINT_PROFILE", "1");
    ny_dbg_set_flag(NY_DBG_PASS, true);
  }
  if (opt.nyr_flaky_check) {
    ny_setenv_force("NY_TRACE_FLAKY_PASS", "1");
    ny_dbg_set_flag(NY_DBG_PASS, true);
  }
  if (opt.dbg_unify_trace)
    ny_dbg_set_flag(NY_DBG_TYPE_DETAIL, true);
  if (opt.dbg_trait_resolve)
    ny_dbg_set_flag(NY_DBG_TRAIT, true);
  if (opt.dbg_abi)
    ny_dbg_set_flag(NY_DBG_ABI, true);
  if (opt.dbg_elf_dump)
    ny_dbg_set_flag(NY_DBG_ELF, true);
  if (opt.dbg_regalloc_heat)
    ny_dbg_set_flag(NY_DBG_REGALLOC, true);
  if (opt.dbg_stack_layout)
    ny_dbg_set_flag(NY_DBG_MEM, true);
  color_mode = opt.color_mode;

  if (opt.mode == NY_MODE_REPL && !opt.safe_mode) {
    bool effect_policy_explicit =
        ny_argv_has_flag(argc, argv, "--effect-require-known") ||
        ny_argv_has_flag(argc, argv, "--no-effect-require-known");
    bool alias_policy_explicit =
        ny_argv_has_flag(argc, argv, "--alias-require-known") ||
        ny_argv_has_flag(argc, argv, "--no-alias-require-known");
    bool alias_escape_explicit =
        ny_argv_has_flag(argc, argv, "--alias-require-no-escape");
    if (!effect_policy_explicit)
      opt.effect_require_known = false;
    if (!alias_policy_explicit)
      opt.alias_require_known = false;
    if (!alias_escape_explicit)
      opt.alias_require_no_escape = false;
  }
  ny_clear_policy_env_overrides();
  ny_env_config_t cli_env = {0};
  ny_apply_cli_env_config(&cli_env, &opt, trace_requested);
  rt_trace_refresh_env();
#ifdef _WIN32
  if (opt.color_mode != 0)
    (void)rt_enable_vt();
#endif
  int ui_arg_bridge_rc = ny_bridge_ui_script_args_to_env(&opt, argc, argv);
  if (ui_arg_bridge_rc != 0) {
    ny_options_free(&opt);
    return ui_arg_bridge_rc;
  }

  /*
   * A NYIR binary is a validated, pointer-free execution artifact. Running
   * one directly must not fall through to the REPL/default source pipeline:
   * that would recreate the AST boundary this option is intended to bypass.
   */
  if (opt.mode == NY_MODE_RUN && opt.nyr_run_bin_path && !opt.nyr_dump_bin &&
      !opt.command_string && !opt.input_file) {
    char nyr_err[512] = {0};
    if (!ny_pipeline_eval_ir_binary_file(opt.nyr_run_bin_path, &opt, nyr_err,
                                         sizeof(nyr_err))) {
      fprintf(stderr, "Error: NYIR binary run failed: %s\n",
              nyr_err[0] ? nyr_err : "unknown error");
      ny_options_free(&opt);
      return 1;
    }
    ny_options_free(&opt);
    return 0;
  }
  if (opt.native_from_nyir_path && (opt.command_string || opt.input_file)) {
    fprintf(stderr,
            "Error: --native-from-nyr cannot be combined with source input\n");
    ny_options_free(&opt);
    return 1;
  }
  if (opt.native_from_nyir_path) {
    char nyr_err[512] = {0};
    const char *output_path =
        opt.output_file && opt.output_file[0] ? opt.output_file : "a.out";
    if (!ny_pipeline_emit_ir_binary_file(opt.native_from_nyir_path, output_path,
                                         &opt, nyr_err, sizeof(nyr_err))) {
      fprintf(stderr, "Error: native NYIR emission failed: %s\n",
              nyr_err[0] ? nyr_err : "unknown error");
      ny_options_free(&opt);
      return 1;
    }
    ny_options_free(&opt);
    return 0;
  }

  if (!opt.command_string && !opt.input_file && opt.mode != NY_MODE_REPL &&
      opt.mode != NY_MODE_HELP && opt.mode != NY_MODE_VERSION &&
      opt.mode != NY_MODE_VERSION_ID && opt.mode != NY_MODE_BUNDLE &&
      opt.mode != NY_MODE_CLEAN_CACHE) {
    opt.mode = NY_MODE_REPL;
  }

  /*
   * Live hot reload is off unless asked for: `--hot` or `-hot` anywhere on
   * the line (before the source file or among the program's own
   * arguments), or NY_HOT=1. `--no-hot` still wins.
   */
  bool hot_on = false;
  {
    const char *env = getenv("NY_HOT");
    if (env && (strcmp(env, "1") == 0 || strcmp(env, "true") == 0 || strcmp(env, "on") == 0))
      hot_on = true;
    for (int k = 1; k < argc; k++) {
      if (!argv[k])
        continue;
      if (strcmp(argv[k], "--hot") == 0 || strcmp(argv[k], "-hot") == 0)
        hot_on = true;
      if (strcmp(argv[k], "--no-hot") == 0 || strcmp(argv[k], "--no-hot-reload") == 0)
        opt.no_hot = true;
    }
  }
  if (opt.no_hot || !hot_on) {
    ny_setenv_force("NYTRIX_HOT_OFF", "1");
    ny_setenv_force("NY_HOT", "0");
    opt.watch_files = false;
    opt.hot_reload = false;
  } else {
    ny_setenv_force("NY_HOT", "1");
    unsetenv("NYTRIX_HOT_OFF");
  }

  char **runtime_envp = ny_current_envp(envp);
  if (opt.input_file || opt.command_string) {
    rt_set_args_raw(opt.argc, opt.args, runtime_envp);
  } else if (opt.mode == NY_MODE_REPL) {
    if (opt.args) {
      rt_set_args_raw(opt.argc, opt.args, runtime_envp);
    } else if (opt.file_arg_idx > 0 && opt.file_arg_idx < argc) {
      int r_argc = argc - opt.file_arg_idx;
      char **r_argv = &argv[opt.file_arg_idx];
      rt_set_args_raw(r_argc, r_argv, runtime_envp);
    } else {
      static char *repl_argv[] = {(char *)"nytrix", NULL};
      rt_set_args_raw(1, repl_argv, runtime_envp);
    }
  } else {
    rt_set_args_raw(argc, argv, runtime_envp);
  }
  if (opt.timeout > 0) {
#ifndef _WIN32
    g_timeout = opt.timeout;
    alarm((unsigned int)opt.timeout);
#endif
  }

  bool watching = opt.watch_files || opt.hot_reload;
  int exit_code = 0;
  char watched_path[4096] = {0};
  if (opt.input_file) {
    strncpy(watched_path, opt.input_file, sizeof(watched_path) - 1);
  } else if (opt.command_string) {
    watching = false; // no file to watch for -e
  }

  long long last_mtime = 0;
  if (watching && watched_path[0]) {
    struct stat st0;
    if (stat(watched_path, &st0) == 0)
      last_mtime = (long long)st0.st_mtime;
  }

  /*
   * --emit-wasm: auto-generate IR path so the pipeline emits .ll for clang
   */
  char tmp_ir[4096] = {0};
  if (opt.emit_wasm_path && !opt.emit_ir_path) {
#ifdef _WIN32
    if (!GetTempFileNameA(ny_get_temp_dir(), "nyw", 0, tmp_ir)) {
#else
    int n = snprintf(tmp_ir, sizeof(tmp_ir), "%s/ny-wasm-XXXXXX", ny_get_temp_dir());
    int fd = n > 0 && (size_t)n < sizeof(tmp_ir) ? mkstemp(tmp_ir) : -1;
    if (fd < 0) {
#endif
      fprintf(stderr, "ny: cannot create temporary IR file\n");
      ny_options_free(&opt);
      return 1;
    }
#ifndef _WIN32
    close(fd);
#endif
    opt.emit_ir_path = tmp_ir;
  }

  ny_tick_t dbg_t0 = ny_ticks_now();
  do {
    if (profile_runs > 0) {
      double min_t = 1e99, max_t = 0.0, sum_t = 0.0;
      fprintf(stderr, "profile-time: %d run(s)\n", profile_runs);
      for (int r = 1; r <= profile_runs; r++) {
        fprintf(stderr, "  run %d/%d ... ", r, profile_runs);
        fflush(stderr);
        ny_tick_t t0 = ny_ticks_now();
        exit_code = ny_pipeline_run(&opt);
        double elapsed = ny_ticks_elapsed_sec(t0);
        fprintf(stderr, "%.3fs%s\n", elapsed,
                exit_code != 0 ? " (FAILED)" : "");
        if (elapsed < min_t)
          min_t = elapsed;
        if (elapsed > max_t)
          max_t = elapsed;
        sum_t += elapsed;
      }
      fprintf(
          stderr,
          "profile-time summary: min=%.3fs  mean=%.3fs  max=%.3fs  runs=%d\n",
          min_t, sum_t / profile_runs, max_t, profile_runs);
      ny_report_peak_rss(&opt);
      break;
    }
    ny_pipeline_exit_after_run = !watching;
    exit_code = ny_pipeline_run(&opt);
    ny_report_peak_rss(&opt);
    if (dbg_baseline_path) {
      double elapsed = ny_ticks_elapsed_sec(dbg_t0);
      size_t rss = 0;
      {
        FILE *sm = fopen("/proc/self/status", "r");
        if (sm) {
          char l[256];
          while (fgets(l, sizeof(l), sm))
            if (strncmp(l, "VmHWM:", 6) == 0)
              rss = (size_t)strtoull(l + 6, NULL, 10);
          fclose(sm);
        }
      }
      const char *bench_src = opt.input_file ? opt.input_file : "<inline>";
      unsigned long long src_hash = 1469598103934665603ULL;
      {
        FILE *sf = opt.input_file ? fopen(opt.input_file, "rb") : NULL;
        if (sf) {
          int ch;
          while ((ch = fgetc(sf)) != EOF) {
            src_hash ^= (unsigned char)ch;
            src_hash *= 1099511628211ULL;
          }
          fclose(sf);
        }
      }
      char rec[512];
      snprintf(rec, sizeof(rec),
               "{\"source\":\"%s\",\"source_hash\":\"%016llx\","
               "\"wall_sec\":%.3f,\"rss_kb\":%zu}\n",
               bench_src, src_hash, elapsed, rss);
      FILE *old = fopen(dbg_baseline_path, "r");
      if (old) {
        char ob[512] = {0};
        size_t n = fread(ob, 1, sizeof(ob) - 1, old);
        fclose(old);
        ob[n] = '\0';
        const char *hashp = strstr(ob, "\"source_hash\":\"");
        const char *wallp = strstr(ob, "\"wall_sec\":");
        if (!hashp || !wallp ||
            strncmp(hashp + 15,
                    rec + (strstr(rec, "\"source_hash\":\"") - rec) + 15,
                    16) != 0) {
          fprintf(stderr, "dbg-baseline: source changed since baseline; "
                          "rewriting baseline\n");
        } else if (wallp) {
          double base_wall = strtod(wallp + 11, NULL);
          double ratio = base_wall > 0 ? elapsed / base_wall : 1.0;
          if (ratio > 1.20) {
            fprintf(stderr,
                    "dbg-baseline: REGRESSION %.3fs vs baseline %.3fs "
                    "(%.0f%% of baseline, tolerance 120%%)\n",
                    elapsed, base_wall, ratio * 100.0);
            if (exit_code == 0)
              exit_code = 3;
          } else {
            fprintf(stderr,
                    "dbg-baseline: ok %.3fs vs baseline %.3fs "
                    "(%.0f%%)\n",
                    elapsed, base_wall, ratio * 100.0);
          }
        }
      }
      FILE *nf = fopen(dbg_baseline_path, "w");
      if (nf) {
        fputs(rec, nf);
        fclose(nf);
      } else {
        fprintf(stderr, "dbg-baseline: cannot write %s\n", dbg_baseline_path);
      }
    }
    if (!watching)
      break;

    /*
     * Real file watcher + mtime fallback for --watch / --hot-reload
     * Linux: inotify, macOS: kqueue, Windows: change notification, else: mtime
     * poll
     */
    const char *watcher_label =
#if defined(__linux__)
        "inotify";
#elif defined(__APPLE__)
        "kqueue";
#elif defined(_WIN32)
        "win32+mtime";
#else
        "poll";
#endif
    fprintf(stderr,
            "[hot] watching for changes to '%s' (poll=%dms, watcher=%s). Press "
            "Ctrl-C to exit.\n",
            watched_path[0] ? watched_path : "<stdin>", opt.watch_poll_ms,
            watcher_label);
    fflush(stderr);

    bool changed = false;
    int poll_ms = opt.watch_poll_ms > 0 ? opt.watch_poll_ms : 250;

#if defined(__linux__)
    /*
     * Linux real inotify
     */
    {
      int ifd = -1, iwd = -1;
      const char *wt = watched_path[0] ? watched_path : ".";
      char wdir[4096];
      strncpy(wdir, wt, sizeof(wdir) - 1);
      wdir[sizeof(wdir) - 1] = '\0';
      char *sl = strrchr(wdir, '/');
      if (sl && sl != wdir)
        *sl = '\0';
      else {
        strncpy(wdir, ".", sizeof(wdir) - 1);
        wdir[sizeof(wdir) - 1] = '\0';
      }
      ifd = inotify_init1(IN_NONBLOCK | IN_CLOEXEC);
      if (ifd < 0)
        ifd = inotify_init();
      if (ifd >= 0)
        iwd = inotify_add_watch(ifd, wdir[0] ? wdir : ".",
                                IN_MODIFY | IN_CREATE | IN_DELETE |
                                    IN_MOVED_TO | IN_CLOSE_WRITE | IN_ATTRIB);
      if (ifd >= 0 && iwd >= 0) {
        char ebuf[4096];
        long long t0 = (long long)time(NULL);
        while (!changed) {
          fd_set r;
          FD_ZERO(&r);
          FD_SET(ifd, &r);
          struct timeval tv = {0, poll_ms * 1000};
          if (select(ifd + 1, &r, 0, 0, &tv) > 0) {
            int n = (int)read(ifd, ebuf, sizeof(ebuf));
            int off = 0;
            while (off + 16 <= n) {
              uint32_t m = *(uint32_t *)(ebuf + off + 4),
                       nl = *(uint32_t *)(ebuf + off + 12);
              const char *nm = (nl > 0 && off + 16 + nl <= (uint32_t)n)
                                   ? (ebuf + off + 16)
                                   : "";
              if (strstr(nm, ".ny") ||
                  (watched_path[0] && strstr(watched_path, nm)) ||
                  (m & (IN_MODIFY | IN_CREATE | IN_CLOSE_WRITE))) {
                struct stat st;
                if (watched_path[0] && stat(watched_path, &st) == 0 &&
                    (long long)st.st_mtime != last_mtime) {
                  changed = true;
                  last_mtime = (long long)st.st_mtime;
                } else if (watched_path[0] == 0)
                  changed = true;
              }
              off += 16 + (int)nl;
            }
          }
          if (!changed && watched_path[0]) {
            struct stat st;
            if (stat(watched_path, &st) == 0 &&
                (long long)st.st_mtime != last_mtime) {
              changed = true;
              last_mtime = (long long)st.st_mtime;
            }
          }
          if (!changed)
            usleep((useconds_t)(poll_ms * 500));
          if ((long long)time(NULL) - t0 > 30)
            break;
        }
        if (iwd >= 0)
          inotify_rm_watch(ifd, iwd);
        if (ifd >= 0)
          close(ifd);
      }
    }
#elif defined(__APPLE__)
    /*
     * macOS real kqueue (EVFILT_VNODE)
     */
    {
      int kq = kqueue();
      int vfd = -1;
      if (kq >= 0 && watched_path[0]) {
        vfd = open(watched_path, O_EVTONLY | O_CLOEXEC);
        if (vfd < 0)
          vfd = open(watched_path, O_EVTONLY);
        if (vfd >= 0) {
          struct kevent ev;
          EV_SET(&ev, vfd, EVFILT_VNODE, EV_ADD | EV_CLEAR,
                 NOTE_WRITE | NOTE_DELETE | NOTE_RENAME | NOTE_ATTRIB |
                     NOTE_EXTEND,
                 0, NULL);
          kevent(kq, &ev, 1, NULL, 0, NULL);
          struct kevent out[4];
          long long t0 = (long long)time(NULL);
          struct timespec ts = {0, poll_ms * 1000000L};
          while (!changed) {
            int n = kevent(kq, NULL, 0, out, 4, &ts);
            if (n > 0) {
              for (int i = 0; i < n; i++) {
                if (out[i].fflags &
                    (NOTE_WRITE | NOTE_DELETE | NOTE_RENAME | NOTE_ATTRIB)) {
                  struct stat st;
                  if (watched_path[0] && stat(watched_path, &st) == 0) {
                    if ((long long)st.st_mtime != last_mtime) {
                      changed = true;
                      last_mtime = (long long)st.st_mtime;
                    }
                  } else {
                    changed = true;
                  }
                }
              }
            }
            if (!changed && watched_path[0]) {
              struct stat st;
              if (stat(watched_path, &st) == 0 &&
                  (long long)st.st_mtime != last_mtime) {
                changed = true;
                last_mtime = (long long)st.st_mtime;
              }
            }
            if (!changed)
              usleep((useconds_t)(poll_ms * 500));
            if ((long long)time(NULL) - t0 > 30)
              break;
          }
        }
      }
      if (vfd >= 0)
        close(vfd);
      if (kq >= 0)
        close(kq);
    }
#elif defined(_WIN32)
    /*
     * Windows: use FindFirstChangeNotification when possible
     */
    {
      HANDLE h = INVALID_HANDLE_VALUE;
      if (watched_path[0]) {
        char dir[4096];
        strncpy(dir, watched_path, sizeof(dir) - 1);
        dir[sizeof(dir) - 1] = '\0';
        char *sl = strrchr(dir, '\\');
        if (!sl)
          sl = strrchr(dir, '/');
        if (sl)
          *sl = 0;
        else {
          strncpy(dir, ".", sizeof(dir) - 1);
          dir[sizeof(dir) - 1] = '\0';
        }
        h = FindFirstChangeNotificationA(dir, FALSE,
                                         FILE_NOTIFY_CHANGE_LAST_WRITE |
                                             FILE_NOTIFY_CHANGE_FILE_NAME |
                                             FILE_NOTIFY_CHANGE_DIR_NAME);
      }
      long long t0 = (long long)time(NULL);
      while (!changed) {
        if (h != INVALID_HANDLE_VALUE) {
          if (WaitForSingleObject(h, poll_ms) == WAIT_OBJECT_0) {
            struct stat st;
            if (watched_path[0] && stat(watched_path, &st) == 0 &&
                (long long)st.st_mtime != last_mtime) {
              changed = true;
              last_mtime = (long long)st.st_mtime;
            } else {
              changed = true;
            }
            FindNextChangeNotification(h);
          }
        }
        if (!changed && watched_path[0]) {
          struct stat st;
          if (stat(watched_path, &st) == 0 &&
              (long long)st.st_mtime != last_mtime) {
            changed = true;
            last_mtime = (long long)st.st_mtime;
          }
        }
        if (!changed)
          Sleep(poll_ms / 2);
        if ((long long)time(NULL) - t0 > 30)
          break;
      }
      if (h != INVALID_HANDLE_VALUE)
        FindCloseChangeNotification(h);
    }
#else
    /*
     * Generic mtime poll
     */
    (void)0;
#endif

    /*
     * universal mtime poll fallback
     */
    if (!changed) {
      while (!changed) {
#ifndef _WIN32
        usleep((useconds_t)(poll_ms * 1000));
#else
        Sleep(poll_ms);
#endif
        if (watched_path[0]) {
          struct stat st;
          if (stat(watched_path, &st) == 0) {
            if ((long long)st.st_mtime != last_mtime) {
              changed = true;
              last_mtime = (long long)st.st_mtime;
            }
          }
        }
      }
    }
    if (changed) {
      fprintf(stderr, "[hot] change detected, reloading...\n");
    }
    /*
     * loop will recompile + rerun
     */
  } while (watching);

  /*
   * --emit-wasm: after successful compilation, invoke clang to produce .wasm
   */
  if (opt.emit_wasm_path && exit_code == 0) {
    const char *ir = opt.emit_ir_path;
    char *clang = ny_doctor_which("clang");
    if (!clang) {
      fprintf(stderr, "ny: --emit-wasm requires clang (not found)\n");
      exit_code = 1;
    } else if (!ir || !*ir) {
      fprintf(stderr, "ny: --emit-wasm: no IR file available\n");
      exit_code = 1;
      free(clang);
    } else {
      /*
       * clang's driver would run `wasm-opt -O2` itself, and Binaryen then
       * inlines every once-called function: the whole std init and main
       * loop became one 235 KB _ny_top_entry that Asyncify flattened past
       * V8's 50000-local limit ("local count too large"). Link without it
       * and run wasm-opt here with a cap on one-caller inlining. The 1 GiB
       * cap keeps every address below 2^31 for the browser host.
       */
      int fn_values_rewritten = ny_wasm_encode_function_values(ir);
      if (fn_values_rewritten < 0)
        fprintf(stderr, "ny: --emit-wasm: cannot encode function values in %s\n", ir);

      const char *opt_flag = "-O2";
      const char *lto_flag = "-Wl,--lto-O2";
      const char *wopt_flag = "-O2";
      if (opt.opt_size && opt.opt_level == 0) {
        opt_flag = "-Oz";
        lto_flag = "-Wl,--lto-O2";
        wopt_flag = "-Oz";
      } else if (opt.opt_size) {
        opt_flag = "-Os";
        lto_flag = "-Wl,--lto-O2";
        wopt_flag = "-Os";
      } else if (opt.opt_level >= 3) {
        opt_flag = "-O3";
        lto_flag = "-Wl,--lto-O3";
        wopt_flag = "-O3";
      } else if (opt.opt_level == 2) {
        opt_flag = "-O2";
        lto_flag = "-Wl,--lto-O2";
        wopt_flag = "-O2";
      } else if (opt.opt_level == 1) {
        opt_flag = "-O1";
        lto_flag = "-Wl,--lto-O1";
        wopt_flag = "-O1";
      } else {
        opt_flag = "-O0";
        lto_flag = "-Wl,--lto-O0";
        wopt_flag = NULL;
      }

      uint64_t stack_sz = opt.wasm_stack_size >= 4096u ? opt.wasm_stack_size : 1048576u;
      uint64_t init_mem = opt.wasm_initial_memory
                              ? opt.wasm_initial_memory
                              : (opt.wasm_freestanding ? 2097152u : 16777216u);
      if (init_mem < stack_sz + 65536u)
        init_mem = ((stack_sz + 65536u + 65535u) & ~65535ull);
      init_mem = ((init_mem + 65535u) & ~65535ull);

      uint64_t max_mem = opt.wasm_max_memory ? opt.wasm_max_memory : 1073741824ull;
      if (init_mem > max_mem) {
        fprintf(stderr, "ny: initial memory and stack exceed --wasm-max-memory\n");
        return 2;
      }
      char stack_arg[64], init_mem_arg[64], max_mem_arg[64];
      snprintf(max_mem_arg, sizeof(max_mem_arg), "-Wl,--max-memory=%llu",
               (unsigned long long)max_mem);
      snprintf(stack_arg, sizeof(stack_arg), "-Wl,-z,stack-size=%llu",
               (unsigned long long)stack_sz);
      snprintf(init_mem_arg, sizeof(init_mem_arg), "-Wl,--initial-memory=%llu",
               (unsigned long long)init_mem);

      /*
       * Collect defined C-ABI functions in the emitted IR for --export-if-defined.
       */
      size_t auto_exp_cap = 32, auto_exp_cnt = 0;
      char **auto_exp = malloc(auto_exp_cap * sizeof(char *));
      size_t ir_len = 0;
      char *ir_buf = ny_wasm_read_file(ir, &ir_len);
      if (ir_buf && auto_exp) {
        for (const char *ln = ir_buf; ln && *ln;) {
          if (strncmp(ln, "define ", 7) == 0 && strncmp(ln, "define internal ", 16) != 0 &&
              strncmp(ln, "define private ", 15) != 0) {
            const char *at = strchr(ln, '@');
            const char *nl = strchr(ln, '\n');
            const char *end = NULL;
            if (at && (!nl || at < nl) && ny_wasm_symbol_end(at + 1, &end)) {
              size_t slen = (size_t)(end - at - 1);
              if (slen > 0 && slen < 128) {
                char tmp_name[128];
                memcpy(tmp_name, at + 1, slen);
                tmp_name[slen] = '\0';
                if (tmp_name[0] != '"' && strncmp(tmp_name, "_ny_", 4) != 0 &&
                    strncmp(tmp_name, "ny_fn_", 6) != 0 &&
                    strncmp(tmp_name, "rt_", 3) != 0 &&
                    strncmp(tmp_name, "__", 2) != 0 &&
                    strcmp(tmp_name, "main") != 0 &&
                    strcmp(tmp_name, "ny_web_init") != 0 &&
                    strcmp(tmp_name, "ny_web_main") != 0 &&
                    strcmp(tmp_name, "ny_web_frame") != 0 &&
                    strcmp(tmp_name, "ny_web_render") != 0) {
                  if (auto_exp_cnt == auto_exp_cap)
                    auto_exp = realloc(auto_exp, (auto_exp_cap *= 2) * sizeof(char *));
                  if (auto_exp)
                    auto_exp[auto_exp_cnt++] = strdup(tmp_name);
                }
              }
            }
          }
          const char *nl = strchr(ln, '\n');
          ln = nl ? nl + 1 : NULL;
        }
      }
      free(ir_buf);

      size_t max_args = 48 + opt.wasm_export_count + auto_exp_cnt;
      const char **args = calloc(max_args, sizeof(const char *));
      char **owned = calloc(opt.wasm_export_count + auto_exp_cnt + 1, sizeof(char *));
      size_t an = 0, on = 0;
      args[an++] = clang;
      args[an++] = "--target=wasm32-unknown-unknown";
      args[an++] = opt_flag;
      args[an++] = (opt.wasm_simd == 0) ? "-mno-simd128" : "-msimd128";
      args[an++] = "-mbulk-memory";
      if (opt.wasm_threads) {
        args[an++] = "-matomics";
        args[an++] = "-Wl,--shared-memory";
      }
      args[an++] = "-mnontrapping-fptoint";
      args[an++] = "-msign-ext";
      args[an++] = "-mmutable-globals";
      args[an++] = "--no-wasm-opt";
      args[an++] = "-nostdlib";
      args[an++] = lto_flag;
      args[an++] = "-Wl,--no-entry";
      args[an++] = "-Wl,--gc-sections";
      args[an++] = "-Wl,--merge-data-segments";
      args[an++] = "-Wl,--stack-first";
      args[an++] = stack_arg;
      args[an++] = "-Wl,--export-memory";
      if (!opt.debug_symbols)
        args[an++] = "-Wl,--strip-all";
      if (!opt.wasm_freestanding) {
        args[an++] = "-Wl,--export-table";
        args[an++] = "-Wl,--allow-undefined";
        args[an++] = "-Wl,--export-if-defined=_ny_top_entry";
        args[an++] = "-Wl,--export-if-defined=__heap_base";
        args[an++] = "-Wl,--export-if-defined=main";
        args[an++] = "-Wl,--export-if-defined=ny_web_init";
        args[an++] = "-Wl,--export-if-defined=ny_web_main";
        args[an++] = "-Wl,--export-if-defined=ny_web_frame";
        args[an++] = "-Wl,--export-if-defined=ny_web_render";
      } else if (fn_values_rewritten > 0) {
        args[an++] = "-Wl,--export-table";
      }
      for (size_t k = 0; k < opt.wasm_export_count; k++) {
        size_t l = strlen(opt.wasm_exports[k]) + 16;
        char *buf = malloc(l);
        snprintf(buf, l, "-Wl,--export=%s", opt.wasm_exports[k]);
        owned[on++] = buf;
        args[an++] = buf;
      }
      for (size_t k = 0; k < auto_exp_cnt; k++) {
        size_t l = strlen(auto_exp[k]) + 28;
        char *buf = malloc(l);
        snprintf(buf, l, "-Wl,--export-if-defined=%s", auto_exp[k]);
        owned[on++] = buf;
        args[an++] = buf;
      }
      args[an++] = init_mem_arg;
      args[an++] = max_mem_arg;
      /*
       * The web packager supplies the companion to its browser host.
       * Standalone and threaded targets do not share that ABI.
       */
      const char *web_runtime = getenv("NYTRIX_WASM_BROWSER_RUNTIME");
      if (!opt.wasm_freestanding && !opt.wasm_threads && web_runtime &&
          *web_runtime && web_runtime[0] != '-') {
        args[an++] = "-ffreestanding";
        args[an++] = "-x";
        args[an++] = "c";
        args[an++] = web_runtime;
      }
      args[an++] = "-x";
      args[an++] = "ir";
      args[an++] = "-o";
      args[an++] = opt.emit_wasm_path;
      args[an++] = "--";
      args[an++] = ir;
      args[an] = NULL;

      int rc = ny_exec_spawn(args);
      for (size_t k = 0; k < on; k++)
        free(owned[k]);
      free(owned);
      free(args);
      if (auto_exp) {
        for (size_t k = 0; k < auto_exp_cnt; k++)
          free(auto_exp[k]);
        free(auto_exp);
      }
      free(clang);
      char *wasm_opt = (rc == 0 && !opt.wasm_no_opt && wopt_flag) ? ny_doctor_which("wasm-opt") : NULL;
      if (wasm_opt) {
        const char *simd_flag = (opt.wasm_simd == 0) ? "--disable-simd" : "--enable-simd";
        const char *opt_args[] = {wasm_opt, opt.emit_wasm_path, wopt_flag,
            simd_flag, opt.wasm_threads ? "--enable-threads" : "--disable-threads",
            "--enable-bulk-memory", "--enable-nontrapping-float-to-int",
            "--enable-sign-ext", "--enable-mutable-globals", "--enable-multivalue",
            "--enable-reference-types",
            "--one-caller-inline-max-function-size", "1500",
            opt.debug_symbols ? "-g" : "--strip-debug",
            "-o", opt.emit_wasm_path, NULL};
        if (ny_exec_spawn(opt_args) != 0)
          fprintf(stderr, "ny: --emit-wasm: wasm-opt failed; keeping the unoptimized module\n");
        free(wasm_opt);
      }
      if (rc != 0) {
        fprintf(stderr, "ny: --emit-wasm: clang failed (exit %d)\n", rc);
        exit_code = 1;
      } else {
        fprintf(stderr, "ny: emitted %s\n", opt.emit_wasm_path);
      }
    }
  }

  if (tmp_ir[0]) remove(tmp_ir);
  ny_options_free(&opt);
  ny_std_free_modules();
  rt_runtime_cleanup();
  return exit_code;
}
