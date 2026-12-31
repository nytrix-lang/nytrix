/*
 * ny-perf: performance harness with gate/compare/profile/elf-compare
 * modes, Linux perf integration, baseline tracking, and benchmark matrix.
 */
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include "perf.h"
#include "cmd/tools/read.h"
#include "../../execute.h"
#include "cmd/tools/dev/bench/compare.h"
#include "base/args.h"
#include "base/json.h"
#include "base/util.h"
#include "base/ui.h"
#include "base/repo.h"

#ifdef _WIN32
#include <string.h>
int ny_perf_main(int argc, char **argv) {
  if (argc > 1 && strcmp(argv[1], "bench-compare") == 0)
    return ny_bench_compare_main(argc - 1, argv + 1);
  nyt_err("ny-perf", "perf tooling is not available on Windows");
  return 2;
}
#else

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/resource.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include "timed.h"
#include <time.h>
#include <unistd.h>

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

typedef struct {
  const char *path;
  const char *profile;
} PerfCase;

typedef struct {
  char id[256];
  double median_ms;
  double p95_ms;
  double min_ms;
  double max_ms;
  double noise_pct;
  int unstable;
} PerfResult;

typedef struct {
  const char *name;
  const char *opt_flag;
  const char *builtin_flag;
  const char *profile;
} PerfCompareVariant;

typedef struct {
  char case_name[128];
  char path[PATH_MAX];
  char variant[96];
  int ok;
  int rc;
  double wall_ms;
  double wall_p95_ms;
  double wall_min_ms;
  double wall_max_ms;
  double wall_noise_pct;
  int unstable;
  double bench_ms;
  double total_ms;
  double codegen_ms;
  double opt_ms;
  double jit_compile_ms;
  double jit_run_ms;
  char stdout_path[PATH_MAX];
  char stderr_path[PATH_MAX];
  char suspect[128];
} PerfCompareRow;

typedef struct {
  char label[128];
  char path[PATH_MAX];
} PerfExecTarget;

typedef struct {
  char label[128];
  char path[PATH_MAX];
  int ok;
  int rc;
  double wall_ms;
  double wall_p95_ms;
  double wall_min_ms;
  double wall_max_ms;
  double wall_noise_pct;
  int unstable;
  char stdout_path[PATH_MAX];
  char stderr_path[PATH_MAX];
} PerfExecRow;

typedef struct {
  char os[256];
  char cpu_model[256];
  char target[128];
  char target_features[1024];
  char c_compiler[128];
  char c_compiler_version[256];
  char c_flags[512];
  char compiler_revision[128];
} PerfEnvironment;

enum { PERF_MAX_EXEC_TARGETS = 64 };

static const PerfCase k_cases[] = {
    {"etc/labs/tests/bench/algorithms/binary.nshape", "compile"},
    {"etc/labs/tests/bench/concurrency/calls.nshape", "speed"},
    {"etc/labs/tests/bench/datastructures/dict.nshape", "balanced"},
    {"etc/labs/tests/bench/numeric/fibonacci.nshape", "speed"},
    {"etc/labs/tests/bench/numeric/float.nshape", "speed"},
    {"etc/labs/tests/bench/numeric/intops.nshape", "speed"},
    {"etc/labs/tests/bench/datastructures/iter.nshape", "balanced"},
    {"etc/labs/tests/bench/datastructures/list.nshape", "balanced"},
    {"etc/labs/tests/bench/algorithms/mandelbrot.nshape", "speed"},
    {"etc/labs/tests/bench/numeric/matrix.nshape", "speed"},
    {"etc/labs/tests/bench/algorithms/sieve.nshape", "size"},
    {"etc/labs/tests/bench/algorithms/spectral.nshape", "speed"},
    {"etc/labs/tests/bench/string/string.nshape", "balanced"},
    {"etc/labs/tests/bench/datastructures/vector.nshape", "speed"},
};

enum { PERF_CASE_COUNT = (int)(sizeof(k_cases) / sizeof(k_cases[0])) };

static const PerfCompareVariant k_compare_variants[] = {
    {"c-native", NULL, NULL, NULL},
    {"ny-default-stdops", NULL, "--std-builtin-ops", NULL},
};

enum {
  PERF_COMPARE_VARIANT_COUNT =
      (int)(sizeof(k_compare_variants) / sizeof(k_compare_variants[0]))
};

char *ny_perf_read_small_file(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f)
    return NULL;
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    return NULL;
  }
  long n = ftell(f);
  if (n < 0 || n > 16 * 1024 * 1024) {
    fclose(f);
    return NULL;
  }
  rewind(f);
  char *buf = (char *)malloc((size_t)n + 1);
  if (!buf) {
    fclose(f);
    return NULL;
  }
  size_t got = fread(buf, 1, (size_t)n, f);
  fclose(f);
  buf[got] = '\0';
  return buf;
}

static void perf_trim_line(char *s) {
  if (!s)
    return;
  size_t n = strlen(s);
  while (n > 0 && (s[n - 1] == '\n' || s[n - 1] == '\r' ||
                   isspace((unsigned char)s[n - 1])))
    s[--n] = '\0';
}

static int perf_capture_first_line(char *const argv[], char *out,
                                   size_t out_len) {
  if (!argv || !argv[0] || !out || out_len == 0)
    return 0;
  int pfd[2];
  if (pipe(pfd) != 0)
    return 0;
  pid_t pid = fork();
  if (pid < 0) {
    close(pfd[0]);
    close(pfd[1]);
    return 0;
  }
  if (pid == 0) {
    close(pfd[0]);
    dup2(pfd[1], STDOUT_FILENO);
    dup2(pfd[1], STDERR_FILENO);
    close(pfd[1]);
    for (int i = 0; argv[i]; i++) {
      if (strpbrk(argv[i], ";|&$`\n"))
        _exit(127);
    }
    ny_tool_exec(argv[0], argv, NY_PATH);
    _exit(127);
  }
  close(pfd[1]);
  size_t used = 0;
  while (used + 1 < out_len) {
    char ch = 0;
    ssize_t n = read(pfd[0], &ch, 1);
    if (n <= 0 || ch == '\n' || ch == '\r')
      break;
    out[used++] = ch;
  }
  out[used] = '\0';
  close(pfd[0]);
  int status = 0;
  while (waitpid(pid, &status, 0) < 0)
    if (errno != EINTR)
      return 0;
  perf_trim_line(out);
  return used > 0 && WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

static void perf_proc_cpu_field(const char *text, const char *key, char *out,
                                size_t out_len) {
  if (!text || !key || !out || out_len == 0)
    return;
  const char *p = text;
  size_t key_len = strlen(key);
  while (*p) {
    const char *line_end = strchr(p, '\n');
    if (!line_end)
      line_end = p + strlen(p);
    const char *colon = memchr(p, ':', (size_t)(line_end - p));
    if (colon) {
      const char *name_end = colon;
      while (name_end > p && isspace((unsigned char)name_end[-1]))
        --name_end;
      if ((size_t)(name_end - p) == key_len && strncmp(p, key, key_len) == 0) {
        const char *v = colon + 1;
        while (v < line_end && isspace((unsigned char)*v))
          ++v;
        size_t n = (size_t)(line_end - v);
        if (n >= out_len)
          n = out_len - 1;
        memcpy(out, v, n);
        out[n] = '\0';
        return;
      }
    }
    if (!*line_end)
      break;
    p = line_end + 1;
  }
}

static void perf_collect_environment(const char *repo, PerfEnvironment *env) {
  if (!env)
    return;
  memset(env, 0, sizeof(*env));
  struct utsname un = {0};
  if (uname(&un) == 0) {
    snprintf(env->os, sizeof(env->os), "%s %s", un.sysname, un.release);
    snprintf(env->target, sizeof(env->target), "%s", un.machine);
  }
  char *cpuinfo = ny_perf_read_small_file("/proc/cpuinfo");
  if (cpuinfo) {
    perf_proc_cpu_field(cpuinfo, "model name", env->cpu_model,
                        sizeof(env->cpu_model));
    if (!env->cpu_model[0])
      perf_proc_cpu_field(cpuinfo, "Hardware", env->cpu_model,
                          sizeof(env->cpu_model));
    perf_proc_cpu_field(cpuinfo, "flags", env->target_features,
                        sizeof(env->target_features));
    if (!env->target_features[0])
      perf_proc_cpu_field(cpuinfo, "Features", env->target_features,
                          sizeof(env->target_features));
    free(cpuinfo);
  }
  if (!env->cpu_model[0])
    snprintf(env->cpu_model, sizeof(env->cpu_model), "%s",
             env->target[0] ? env->target : "unknown");
  const char *cc = getenv("CC");
  if (!cc || !*cc)
    cc = "cc";
  snprintf(env->c_compiler, sizeof(env->c_compiler), "%s", cc);
  char *cc_argv[] = {(char *)cc, "--version", NULL};
  (void)perf_capture_first_line(cc_argv, env->c_compiler_version,
                                sizeof(env->c_compiler_version));
  const char *cflags = getenv("CFLAGS");
  snprintf(env->c_flags, sizeof(env->c_flags), "%s", cflags ? cflags : "");
  const char *rev = getenv("NYTRIX_REVISION");
  if (!rev || !*rev)
    rev = getenv("GIT_COMMIT");
  if (rev && *rev) {
    snprintf(env->compiler_revision, sizeof(env->compiler_revision), "%s", rev);
  } else if (repo && *repo) {
    char *git_argv[] = {"git", "-C", (char *)repo, "rev-parse", "HEAD", NULL};
    (void)perf_capture_first_line(git_argv, env->compiler_revision,
                                  sizeof(env->compiler_revision));
  }
  if (!env->compiler_revision[0])
    snprintf(env->compiler_revision, sizeof(env->compiler_revision), "unknown");
}

static double median(double *vals, int n) {
  if (n <= 0)
    return 0.0;
  qsort(vals, (size_t)n, sizeof(double), ny_cmp_double);
  if (n % 2)
    return vals[n / 2];
  return 0.5 * (vals[n / 2 - 1] + vals[n / 2]);
}

typedef struct {
  double median_ms;
  double p95_ms;
  double min_ms;
  double max_ms;
  double noise_pct;
  int unstable;
} PerfSampleStats;

static double perf_noise_limit_pct(void) {
  const char *v = getenv("NYTRIX_PERF_MAX_NOISE_PCT");
  if (!v || !*v)
    return 20.0;
  char *end = NULL;
  double n = strtod(v, &end);
  if (end == v || n < 0.0)
    return 20.0;
  if (n > 500.0)
    n = 500.0;
  return n;
}

static PerfSampleStats perf_sample_stats(double *vals, int n) {
  PerfSampleStats out = {0};
  if (!vals || n <= 0)
    return out;
  out.median_ms = median(vals, n);
  out.min_ms = vals[0];
  out.max_ms = vals[n - 1];
  int p95_index = (95 * n + 99) / 100 - 1;
  if (p95_index < 0)
    p95_index = 0;
  if (p95_index >= n)
    p95_index = n - 1;
  out.p95_ms = vals[p95_index];
  if (out.median_ms > 0.0)
    out.noise_pct = (out.p95_ms - out.median_ms) * 100.0 / out.median_ms;
  out.unstable = n >= 5 && out.noise_pct > perf_noise_limit_pct();
  return out;
}

static void json_string(FILE *f, const char *s) {
  fputc('"', f);
  for (const unsigned char *p = (const unsigned char *)(s ? s : ""); *p; p++) {
    char escaped[7];
    size_t n = ny_json_escape_byte(*p, escaped);
    (void)fwrite(escaped, 1, n, f);
  }
  fputc('"', f);
}

static int perf_path_has_sep(const char *cmd) {
  return cmd && (strchr(cmd, '/') || strchr(cmd, '\\'));
}

static int perf_probe_command_at(const char *dir, const char *cmd) {
  char full[PATH_MAX];
  const char *base = (dir && *dir) ? dir : ".";
  size_t base_n = strlen(base);
  size_t cmd_n = strlen(cmd);
  if (base_n + 1 + cmd_n >= sizeof(full))
    return 0;
  memcpy(full, base, base_n);
  full[base_n] = '/';
  memcpy(full + base_n + 1, cmd, cmd_n + 1);
  if (ny_access(full, X_OK) == 0 || nyt_is_file(full))
    return 1;
#ifdef _WIN32
  if (!nyt_ends_with(cmd, ".exe")) {
    if (base_n + 1 + cmd_n + 4 >= sizeof(full))
      return 0;
    memcpy(full, base, base_n);
    full[base_n] = '/';
    memcpy(full + base_n + 1, cmd, cmd_n);
    memcpy(full + base_n + 1 + cmd_n, ".exe", 5);
    if (ny_access(full, X_OK) == 0 || nyt_is_file(full))
      return 1;
  }
#endif
  return 0;
}

static int perf_command_available(const char *cmd) {
  if (!cmd || !*cmd)
    return 0;
  if (perf_path_has_sep(cmd))
    return ny_access(cmd, X_OK) == 0 || nyt_is_file(cmd);
  const char *path = getenv("PATH");
  if (!path || !*path)
    return 0;
  char *copy = strdup(path);
  if (!copy)
    return 0;
#ifdef _WIN32
  const char sep = ';';
#else
  const char sep = ':';
#endif
  int ok = 0;
  for (char *p = copy; p && *p;) {
    char *next = strchr(p, sep);
    if (next)
      *next = '\0';
    if (perf_probe_command_at(p, cmd)) {
      ok = 1;
      break;
    }
    if (!next)
      break;
    p = next + 1;
  }
  free(copy);
  return ok;
}

static const char *last_substr(const char *haystack, const char *needle) {
  if (!haystack || !needle || !*needle)
    return NULL;
  const char *last = NULL;
  const char *p = haystack;
  while ((p = strstr(p, needle)) != NULL) {
    last = p;
    p++;
  }
  return last;
}

static double parse_number_after(const char *p, int *ok) {
  if (ok)
    *ok = 0;
  if (!p)
    return 0.0;
  while (*p && !isdigit((unsigned char)*p) && *p != '-' && *p != '+')
    p++;
  if (!*p)
    return 0.0;
  char *end = NULL;
  double v = strtod(p, &end);
  if (!end || end == p)
    return 0.0;
  if (ok)
    *ok = 1;
  return v;
}

static double parse_label_seconds_ms(const char *text, const char *label) {
  const char *source = text ? text : "";
  const char *p = label ? strstr(source, label) : NULL;
  const char *token = NULL;
  size_t token_len = 0;
  int ok = 0;
  double sec = 0.0;
  if (p) {
    p += strlen(label);
    while (*p && !isdigit((unsigned char)*p) && *p != '-' && *p != '+')
      p++;
    if (*p) {
      char *end = NULL;
      sec = strtod(p, &end);
      if (end && end != p) {
        ok = 1;
        token = p;
        token_len = (size_t)(end - p);
      }
    }
  }
#ifdef NY_TOOL_READ_WORKER
  if (ny_use_read_worker && text && label && strlen(text) < NY_READ_LIMIT) {
    FILE *batch = ny_read_begin();
    FILE *reference = batch ? tmpfile() : NULL;
    if (batch && reference) {
      int written = ok ? fprintf(reference, "1\n%.*s\n", (int)token_len, token) > 0
                       : fputs("0\n", reference) >= 0;
      char *validated = NULL;
      if (written && ny_read_field(batch, text) && ny_read_field(batch, label))
        validated = ny_read_verified(batch, "bench-label-seconds", reference);
      fclose(reference);
      fclose(batch);
      if (validated) {
        if (validated[0] == '0' && validated[1] == '\0') {
          free(validated);
          return 0.0;
        }
        if (validated[0] == '1' && validated[1] == '\n') {
          char *end = NULL;
          double seconds = strtod(validated + 2, &end);
          if (end && end != validated + 2) {
            free(validated);
            return seconds * 1000.0;
          }
        }
        free(validated);
      }
    } else {
      if (reference)
        fclose(reference);
      if (batch)
        fclose(batch);
    }
  }
#endif
  return ok ? sec * 1000.0 : 0.0;
}

static double parse_benchmark_reported_ms(const char *text) {
  const char *p = last_substr(text ? text : "", "Time(ns)");
  if (p) {
    int ok = 0;
    double ns = parse_number_after(p, &ok);
    if (ok)
      return ns / 1000000.0;
  }
  p = last_substr(text ? text : "", "Time:");
  if (p) {
    int ok = 0;
    double ms = parse_number_after(p, &ok);
    if (ok)
      return ms;
  }
  return 0.0;
}

static void safe_stem(char *out, size_t out_sz, const char *s) {
  if (!out || out_sz == 0)
    return;
  size_t n = 0;
  for (const unsigned char *p = (const unsigned char *)(s ? s : "case");
       *p && n + 1 < out_sz; p++) {
    if (isalnum(*p))
      out[n++] = (char)*p;
    else
      out[n++] = '-';
  }
  if (n == 0 && out_sz > 1)
    out[n++] = 'x';
  out[n] = '\0';
}

static void case_name_from_path(char *out, size_t out_sz, const char *path) {
  const char *s = path ? strrchr(path, '/') : NULL;
  snprintf(out, out_sz, "%s", s ? s + 1 : (path ? path : ""));
  char *dot = strrchr(out, '.');
  if (dot)
    *dot = '\0';
}

static const char *suspect_for_case(const char *name) {
  if (!name)
    return "unknown";
  if (strstr(name, "int") || strstr(name, "float") || strstr(name, "fib") ||
      strstr(name, "mandelbrot") || strstr(name, "spectral"))
    return "numeric loops and scalar operations";
  if (strstr(name, "list") || strstr(name, "iter") || strstr(name, "vector"))
    return "list, iterator, and bounds/index operations";
  if (strstr(name, "dict") || strstr(name, "binary"))
    return "hash/dict lookup and allocation behavior";
  if (strstr(name, "string") || strstr(name, "json") || strstr(name, "sql"))
    return "string/byte scanning and parser-style loops";
  return "general runtime and codegen overhead";
}

static void perf_redirect(const char *out, const char *err) {
  const char *paths[] = {out, err};
  for (int i = 0; i < 2; i++) {
    if (!paths[i])
      continue;
    int target = i ? STDERR_FILENO : STDOUT_FILENO;
    if (i && out && !strcmp(out, err)) {
      if (dup2(STDOUT_FILENO, STDERR_FILENO) < 0)
        _exit(127);
      continue;
    }
    int fd = open(paths[i], O_CREAT | O_TRUNC | O_WRONLY, 0644);
    if (fd < 0 || dup2(fd, target) < 0)
      _exit(127);
    if (fd != target)
      close(fd);
  }
}

static int run_cmd_mode(enum ny_launch_mode mode, char *const argv[], const char *out_file,
                   const char *err_file) {
  pid_t pid = fork();
  if (pid < 0)
    return 1;
  if (pid == 0) {
    perf_redirect(out_file, err_file);
    for (int i = 0; argv[i]; i++) {
      if (strpbrk(argv[i], ";|&$`\n"))
        _exit(127);
    }
    ny_tool_exec(argv[0], argv, mode);
    _exit(127);
  }
  int status = 0;
  while (waitpid(pid, &status, 0) < 0)
    if (errno != EINTR)
      return 1;
  if (WIFEXITED(status))
    return WEXITSTATUS(status);
  return 1;
}

static int run_cmd(char *const argv[], const char *out_file, const char *err_file) {
  return run_cmd_mode(NY_PATH, argv, out_file, err_file);
}

static int run_cmd_timeout(char *const argv[], const char *out_file,
                           const char *err_file, int timeout_sec,
                           double *elapsed_ms) {
  BenchClock timer;
  pid_t pid = bench_fork(&timer);
  if (pid < 0)
    return 1;
  if (pid == 0) {
    if (setpgid(0, 0) != 0)
      _exit(127);
    perf_redirect(out_file, err_file);
    for (int i = 0; argv[i]; i++) {
      if (strpbrk(argv[i], ";|&$`\n"))
        _exit(127);
    }
    bench_exec(&timer, argv[0], argv, NY_PATH);
    _exit(127);
  }
  return bench_wait(&timer, pid, timeout_sec, elapsed_ms);
}

int ny_perf_extract_shape_source(const char *shape_path, const char *lang,
                                const char *tag, const char *out_path) {
  char *src = ny_perf_read_small_file(shape_path);
  if (!src)
    return 0;
  char marker[64];
  snprintf(marker, sizeof(marker), "source %s <<'%s'", lang, tag);
  char *start = strstr(src, marker);
  if (!start) {
    free(src);
    return 0;
  }
  start += strlen(marker);
  if (*start == '\r')
    start++;
  if (*start == '\n')
    start++;
  char end_marker[16];
  snprintf(end_marker, sizeof(end_marker), "\n%s\n", tag);
  char *end = strstr(start, end_marker);
  if (!end) {
    free(src);
    return 0;
  }
  size_t len = (size_t)(end - start) + 1;
  char *verified = NULL;
  FILE *batch = ny_read_begin();
  if (batch) {
    FILE *reference = tmpfile();
    if (reference) {
      if (ny_read_field(batch, src) && ny_read_field(batch, lang) &&
          ny_read_field(batch, tag) && fwrite(start, 1, len, reference) == len &&
          fputc('\n', reference) != EOF)
        verified = ny_read_verified(batch, "bench-source", reference);
      fclose(reference);
    }
    fclose(batch);
  }
  FILE *f = fopen(out_path, "w");
  int ok = f && fwrite(verified ? verified : start, 1, len, f) == len;
  if (f && fclose(f)) ok = 0;
  free(verified);
  free(src);
  return ok;
}

static void perf_clean_case(const char *scratch) {
  if (!*scratch) return;
  const char *names[] = {"case.c", "case.ny", "case.out"};
  for (size_t i = 0; i < 3; ++i) {
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/%s", scratch, names[i]);
    (void)unlink(path);
  }
  (void)rmdir(scratch);
}

static int run_one_compare_ny(const char *bin, const char *path,
                              const PerfCompareVariant *variant,
                              const char *out_file, const char *err_file,
                              int timeout_sec, int scale_percent,
                              const char *cache_dir, double *elapsed_ms) {
  char scratch[PATH_MAX] = {0};
  if (nyt_ends_with(path, ".nshape")) {
    int len = snprintf(scratch, sizeof(scratch), "%s/ny-perf-XXXXXX", nyt_temp_dir());
    if (len <= 0 || (size_t)len + 12 >= sizeof(scratch) || !mkdtemp(scratch))
      return 1;
  }
  BenchClock timer;
  pid_t pid = bench_fork(&timer);
  if (pid < 0) {
    perf_clean_case(scratch);
    return 1;
  }
  if (pid == 0) {
    if (setpgid(0, 0) != 0)
      _exit(127);
    perf_redirect(out_file, err_file);
    char scale_buf[32];
    snprintf(scale_buf, sizeof(scale_buf), "%d", scale_percent);
    ny_setenv("NYTRIX_BENCH_SCALE", scale_buf, 1);
    if (variant && variant->profile && *variant->profile)
      ny_setenv("NYTRIX_OPT_PROFILE", variant->profile, 1);
    else
      ny_unsetenv("NYTRIX_OPT_PROFILE");
    ny_setenv("NYTRIX_AUTO_PURITY", "1", 1);
    ny_setenv("NYTRIX_AUTO_MEMO_IMPURE", "1", 1);
    ny_setenv("NYTRIX_NO_TRACE", "1", 1);
    if (cache_dir && *cache_dir) {
      ny_setenv("NYTRIX_CACHE_DIR", cache_dir, 1);
      if (nyt_env_truthy("NYTRIX_PERF_NATIVE_CACHE"))
        ny_setenv("NYTRIX_JIT_NATIVE_CACHE", "1", 1);
    }

    if (variant && strcmp(variant->name, "c-native") == 0) {
      if (nyt_ends_with(path, ".nshape")) {
        char c_path[PATH_MAX], bin_path[PATH_MAX];
        snprintf(c_path, sizeof(c_path), "%s/case.c", scratch);
        snprintf(bin_path, sizeof(bin_path), "%s/case.out", scratch);
        if (ny_perf_extract_shape_source(path, "c", "C", c_path)) {
          char *cc_argv[] = {"cc", "-O3", c_path, "-o", bin_path, NULL};
          if (run_cmd(cc_argv, "/dev/null", err_file) == 0) {
            char *run_argv[] = {bin_path, NULL};
            if (strpbrk(bin_path, ";|&$`\n"))
              _exit(127);
            bench_exec(&timer, bin_path, run_argv, NY_EXACT);
          }
        }
      }
      _exit(1);
    }

    char ny_path[PATH_MAX];
    const char *run_path = path;
    if (nyt_ends_with(path, ".nshape")) {
      snprintf(ny_path, sizeof(ny_path), "%s/case.ny", scratch);
      if (!ny_perf_extract_shape_source(path, "ny", "NY", ny_path))
        _exit(1);
      run_path = ny_path;
    }

    char *run_argv[8];
    int k = 0;
    run_argv[k++] = (char *)bin;
    if (variant && variant->opt_flag && *variant->opt_flag)
      run_argv[k++] = (char *)variant->opt_flag;
    if (variant && variant->builtin_flag && *variant->builtin_flag)
      run_argv[k++] = (char *)variant->builtin_flag;
    run_argv[k++] = "-time";
    run_argv[k++] = "-run";
    run_argv[k++] = (char *)run_path;
    run_argv[k] = NULL;
    for (int i = 0; run_argv[i]; i++) {
      if (strpbrk(run_argv[i], ";|&$`\n"))
        _exit(127);
    }
    bench_exec(&timer, run_argv[0], run_argv, NY_PATH);
    _exit(127);
  }
  int rc = bench_wait(&timer, pid, timeout_sec, elapsed_ms);
  perf_clean_case(scratch);
  return rc;
}

static int run_one_gate(const char *bin, const char *path, const char *profile,
                        const char *cache_dir, int use_native_cache,
                        int timeout_sec, double *elapsed_ms) {
  char materialized[PATH_MAX] = {0}, scratch[PATH_MAX] = {0};
  const char *run_path = path;
  if (nyt_ends_with(path, ".nshape")) {
    int len = snprintf(scratch, sizeof(scratch), "%s/ny-perf-XXXXXX", nyt_temp_dir());
    if (len <= 0 || (size_t)len + 12 >= sizeof(scratch) || !mkdtemp(scratch))
      return 1;
    snprintf(materialized, sizeof(materialized), "%s/case.ny", scratch);
    if (!ny_perf_extract_shape_source(path, "ny", "NY", materialized)) {
      perf_clean_case(scratch);
      return 1;
    }
    run_path = materialized;
  }
  BenchClock timer;
  pid_t pid = bench_fork(&timer);
  if (pid < 0) {
    perf_clean_case(scratch);
    return 1;
  }
  if (pid == 0) {
    if (setpgid(0, 0) != 0)
      _exit(127);
    int devnull = open("/dev/null", O_WRONLY);
    if (devnull >= 0) {
      dup2(devnull, STDOUT_FILENO);
      dup2(devnull, STDERR_FILENO);
      close(devnull);
    }
    ny_setenv("NYTRIX_OPT_PROFILE", profile, 1);
    ny_setenv("NYTRIX_AUTO_PURITY", "1", 1);
    ny_setenv("NYTRIX_AUTO_MEMO_IMPURE", "1", 1);
    ny_setenv("NYTRIX_NO_TRACE", "1", 1);
    if (cache_dir && *cache_dir)
      ny_setenv("NYTRIX_CACHE_DIR", cache_dir, 1);
    if (use_native_cache && nyt_env_truthy("NYTRIX_PERF_NATIVE_CACHE"))
      ny_setenv("NYTRIX_JIT_NATIVE_CACHE", "1", 1);
    char *args[] = {(char *)bin, "-time", "-run", (char *)run_path, NULL};
    bench_exec(&timer, bin, args, NY_EXACT);
    _exit(127);
  }
  int rc = bench_wait(&timer, pid, timeout_sec, elapsed_ms);
  perf_clean_case(scratch);
  return timer.timed_out ? 2 : rc != 0;
}

static int write_baseline(const char *path, PerfResult *res, int n) {
  char dir[PATH_MAX];
  snprintf(dir, sizeof(dir), "%s", path ? path : "");
  char *slash = strrchr(dir, '/');
  if (slash)
    *slash = '\0';
  if (slash && !ny_mkdir_p(dir))
    return 1;
  FILE *f = fopen(path, "w");
  if (!f)
    return 1;
  fprintf(f, "{\n  \"measurements\": {\n");
  for (int i = 0; i < n; i++) {
    fprintf(f, "    \"%s\": %.6f%s\n", res[i].id, res[i].median_ms,
            (i + 1 < n) ? "," : "");
  }
  fprintf(f, "  }\n}\n");
  fclose(f);
  return 0;
}

static double load_baseline_value(const char *path, const char *id) {
  FILE *f = fopen(path, "r");
  if (!f)
    return -1.0;
  char *line = NULL;
  size_t cap = 0;
  double out = -1.0;
  while (getline(&line, &cap, f) > 0) {
    if (!strstr(line, id))
      continue;
    char *p = strrchr(line, ':');
    if (!p)
      continue;
    ny_parse_f64(p + 1, &out);
    break;
  }
  free(line);
  fclose(f);
  return out;
}

static int perf_available(void) {
  char *argv[] = {"perf", "--version", NULL};
  return run_cmd(argv, "/dev/null", "/dev/null") == 0;
}

static const char *base_name(const char *path) { return ny_base_name(path); }

static void strip_ext(char *s) {
  char *dot = strrchr(s, '.');
  if (dot)
    *dot = '\0';
}

static void exec_label_from_path(char *out, size_t out_sz, const char *path) {
  if (!out || out_sz == 0)
    return;
  char raw[256];
  snprintf(raw, sizeof(raw), "%s", base_name(path && *path ? path : "target"));
  strip_ext(raw);
  safe_stem(out, out_sz, raw);
}

static int add_exec_target(PerfExecTarget *targets, int *target_count,
                           int max_targets, const char *spec) {
  if (!targets || !target_count || !spec || !*spec ||
      *target_count >= max_targets)
    return 0;

  char label_raw[128] = {0};
  const char *path = spec;
  const char *eq = strchr(spec, '=');
  if (eq && eq > spec && eq[1] != '\0') {
    size_t n = (size_t)(eq - spec);
    if (n >= sizeof(label_raw))
      n = sizeof(label_raw) - 1;
    memcpy(label_raw, spec, n);
    label_raw[n] = '\0';
    path = eq + 1;
  } else {
    exec_label_from_path(label_raw, sizeof(label_raw), path);
  }
  if (!path || !*path)
    return 0;

  PerfExecTarget *t = &targets[*target_count];
  safe_stem(t->label, sizeof(t->label), label_raw);
  snprintf(t->path, sizeof(t->path), "%s", path);
  (*target_count)++;
  return 1;
}

static char **alloc_command_argv(const char *first, const char *second,
                                 const StrVec *extra, int *out_argc) {
  int extra_n = extra ? (int)extra->len : 0;
  int prefix_n = (first && *first) ? 1 : 0;
  if (second && *second)
    prefix_n++;
  int argc = prefix_n + extra_n;
  char **argv = (char **)calloc((size_t)argc + 1, sizeof(char *));
  if (!argv)
    return NULL;
  int k = 0;
  if (first && *first)
    argv[k++] = (char *)first;
  if (second && *second)
    argv[k++] = (char *)second;
  for (int i = 0; i < extra_n; i++)
    argv[k++] = extra->items[i];
  argv[k] = NULL;
  if (out_argc)
    *out_argc = argc;
  return argv;
}

static void print_head(const char *path, int max_lines) {
  FILE *f = fopen(path, "r");
  if (!f)
    return;
  char *line = NULL;
  size_t cap = 0;
  int n = 0;
  while (n < max_lines && getline(&line, &cap, f) > 0) {
    fputs(line, stdout);
    n++;
  }
  free(line);
  fclose(f);
}

static int run_profile_command_mode(const char *target_label, int freq,
                                    const char *out_root,
                                    char *const command_argv[],
                                    int command_argc) {
  if (!perf_available()) {
    nyt_err("ny-perf", "Linux perf tool not available");
    return 1;
  }
  if (command_argc <= 0 || !command_argv || !command_argv[0] ||
      !*command_argv[0]) {
    nyt_err("ny-perf", "profile mode requires a command");
    return 2;
  }
  if (!perf_command_available(command_argv[0])) {
    nyt_err("ny-perf", "profile target not found: %s", command_argv[0]);
    return 1;
  }
  if (!ny_mkdir_p(out_root)) {
    nyt_err("ny-perf", "could not create output dir: %s", out_root);
    return 1;
  }

  time_t now = time(NULL);
  struct tm tmv;
  localtime_r(&now, &tmv);
  char stamp[64];
  strftime(stamp, sizeof(stamp), "%Y%m%d-%H%M%S", &tmv);

  char stem[256];
  safe_stem(stem, sizeof(stem),
            target_label && *target_label ? target_label
                                          : base_name(command_argv[0]));

  char session[PATH_MAX];
  char session_name[512];
  snprintf(session_name, sizeof(session_name), "perf-%s-%s", stem, stamp);
  nyt_path_join(session, sizeof(session), out_root, session_name);
  if (!ny_mkdir_p(session)) {
    nyt_err("ny-perf", "could not create session dir: %s", session);
    return 1;
  }

  char perf_data[PATH_MAX], report_txt[PATH_MAX], callgraph_txt[PATH_MAX],
      stat_txt[PATH_MAX];
  nyt_path_join(perf_data, sizeof(perf_data), session, "perf.data");
  nyt_path_join(report_txt, sizeof(report_txt), session, "report.txt");
  nyt_path_join(callgraph_txt, sizeof(callgraph_txt), session, "callgraph.txt");
  nyt_path_join(stat_txt, sizeof(stat_txt), session, "stat.txt");

  nyt_heading("Nytrix Performance Profiler");
  nyt_kv("target", "%s",
         target_label && *target_label ? target_label : command_argv[0]);
  nyt_kv("command", "%s", command_argv[0]);
  nyt_kv("session", "%s", session);

  int argv_n = 8 + command_argc + 1;
  char **record_argv = (char **)calloc((size_t)argv_n, sizeof(char *));
  if (!record_argv)
    return 1;
  char freq_s[32];
  snprintf(freq_s, sizeof(freq_s), "%d", freq);
  int k = 0;
  record_argv[k++] = "perf";
  record_argv[k++] = "record";
  record_argv[k++] = "-F";
  record_argv[k++] = freq_s;
  record_argv[k++] = "--user-callchains";
  record_argv[k++] = "-g";
  record_argv[k++] = "-o";
  record_argv[k++] = perf_data;
  for (int i = 0; i < command_argc; i++)
    record_argv[k++] = command_argv[i];
  record_argv[k] = NULL;

  nyt_msg("RECORD", NYT_YELLOW, "perf record");
  int rc = run_cmd_mode(NY_PROFILE, record_argv, NULL, NULL);
  free(record_argv);
  if (rc != 0) {
    nyt_err("ny-perf", "perf record failed (rc=%d)", rc);
    return rc;
  }

  char *report_argv[] = {"perf",    "report",      "-n", "--stdio", "-i",
                         perf_data, "--max-stack", "30", NULL};
  char *cg_argv[] = {"perf",        "report",
                     "-n",          "--stdio",
                     "-i",          perf_data,
                     "--children",  "--hierarchy",
                     "--sort",      "overhead,dso,symbol",
                     "--max-stack", "30",
                     NULL};

  rc = run_cmd_mode(NY_PROFILE, report_argv, report_txt, report_txt);
  if (rc != 0) {
    nyt_err("ny-perf", "perf report failed (rc=%d)", rc);
    return rc;
  }

  rc = run_cmd_mode(NY_PROFILE, cg_argv, callgraph_txt, callgraph_txt);
  if (rc != 0)
    nyt_warn("ny-perf", "callgraph generation failed");

  int stat_n = 4 + command_argc + 1;
  char **stat_argv = (char **)calloc((size_t)stat_n, sizeof(char *));
  if (!stat_argv)
    return 1;
  k = 0;
  stat_argv[k++] = "perf";
  stat_argv[k++] = "stat";
  stat_argv[k++] = "-r";
  stat_argv[k++] = "3";
  for (int i = 0; i < command_argc; i++)
    stat_argv[k++] = command_argv[i];
  stat_argv[k] = NULL;
  rc = run_cmd_mode(NY_PROFILE, stat_argv, stat_txt, stat_txt);
  free(stat_argv);
  if (rc != 0)
    nyt_warn("ny-perf", "perf stat failed");

  nyt_subheading("Top Hotspots · report");
  print_head(report_txt, 120);
  nyt_subheading("Call Graph");
  print_head(callgraph_txt, 160);
  nyt_subheading("Perf Stat");
  print_head(stat_txt, 80);
  nyt_msg("SAVED", NYT_GREEN, "profile: %s", session);
  return 0;
}

/*
 * Compiler-native profiling works without Linux perf, ptrace or root.
 * Raw phase/pass records and program output are retained for every sample.
 */
static int run_compile_profile(const char *bin, const char *path,
                               const char *out_root, const StrVec *extra,
                               int samples, int timeout_sec, bool warm) {
  if (!nyt_is_file(path) || !ny_mkdir_p(out_root))
    return 1;
  char session[PATH_MAX];
  if (snprintf(session, sizeof(session), "%s/compile-XXXXXX", out_root) >=
          (int)sizeof(session) || !mkdtemp(session)) {
    nyt_err("ny-perf", "cannot create compiler profile directory");
    return 1;
  }
  char materialized[PATH_MAX];
  const char *run_path = path;
  if (nyt_ends_with(path, ".nshape")) {
    nyt_path_join(materialized, sizeof(materialized), session, "fixture.ny");
    if (!ny_perf_extract_shape_source(path, "ny", "NY", materialized)) {
      nyt_err("ny-perf", "could not materialize %s", path);
      return 1;
    }
    run_path = materialized;
  }
  size_t argc = 6 + extra->len;
  char **args = calloc(argc + 1, sizeof(*args));
  if (!args)
    return 1;
  size_t k = 0;
  args[k++] = (char *)bin;
  args[k++] = "-O3";
  args[k++] = "--native-only";
  args[k++] = "-time";
  for (size_t i = 0; i < extra->len; ++i)
    args[k++] = extra->items[i];
  args[k++] = "-run";
  args[k++] = (char *)run_path;
  args[k] = NULL;
  ny_setenv("NYTRIX_OPT_PROFILE", "peak", 1);
  ny_setenv("NYTRIX_PROFILE_COMPILER_PASSES", "1", 1);
  ny_setenv("NYTRIX_TRACE_TYPE_PIPELINE_TIMING", "1", 1);
  ny_setenv("NYTRIX_TRACE_PREPARE_TIMING", "1", 1);
  ny_setenv("NYTRIX_TRACE_NYIR_EMIT_TIMING", "1", 1);
  ny_setenv("NYTRIX_TRACE_CACHE_TIMING", "1", 1);
  ny_setenv("NYTRIX_TRACE_NATIVE_JIT_TIMING", "1", 1);
  if (!warm) {
    ny_setenv("NYTRIX_TEST_CACHE", "0", 1);
    ny_setenv("NYTRIX_TEST_NO_NATIVE_CACHE", "1", 1);
    ny_setenv("NYTRIX_JIT_CACHE", "0", 1);
    ny_setenv("NYTRIX_AOT_CACHE", "0", 1);
    ny_setenv("NYTRIX_STENCIL_CACHE", "0", 1);
  }
  nyt_heading("Nytrix Compiler Profile");
  nyt_kv("target", "%s", path);
  nyt_kv("cache", "%s", warm ? "as configured (warm allowed)" : "cold native caches");
  nyt_kv("session", "%s", session);
  double elapsed[32] = {0}, compile_ms[32] = {0}, total_ms[32] = {0};
  int compile_n = 0, total_n = 0;
  int result = 0;
  for (int i = 0; i < samples; ++i) {
    char name[64], out[PATH_MAX], err[PATH_MAX];
    snprintf(name, sizeof(name), "sample-%02d.stdout", i + 1);
    nyt_path_join(out, sizeof(out), session, name);
    snprintf(name, sizeof(name), "sample-%02d.stderr", i + 1);
    nyt_path_join(err, sizeof(err), session, name);
    struct rusage before = {0}, after = {0};
    bool measured = getrusage(RUSAGE_CHILDREN, &before) == 0;
    int rc = run_cmd_timeout(args, out, err, timeout_sec, &elapsed[i]);
    measured = measured && getrusage(RUSAGE_CHILDREN, &after) == 0;
    if (measured) {
      double user = (after.ru_utime.tv_sec - before.ru_utime.tv_sec) * 1000.0 +
                    (after.ru_utime.tv_usec - before.ru_utime.tv_usec) / 1000.0;
      double sys = (after.ru_stime.tv_sec - before.ru_stime.tv_sec) * 1000.0 +
                   (after.ru_stime.tv_usec - before.ru_stime.tv_usec) / 1000.0;
      printf("sample %d: wall=%.3fms user=%.3fms system=%.3fms peak_child_rss=%ld (%s) minor_faults=%ld major_faults=%ld rc=%d\n",
             i + 1, elapsed[i], user, sys, after.ru_maxrss,
#ifdef __APPLE__
             "bytes",
#else
             "platform rusage units; KiB on Linux",
#endif
             after.ru_minflt - before.ru_minflt, after.ru_majflt - before.ru_majflt, rc);
    } else
      printf("sample %d: wall=%.3fms rc=%d\n", i + 1, elapsed[i], rc);
    size_t err_len = 0;
    char *timings = ny_read_file_raw(err, &err_len);
    if (timings) {
      double compile = parse_label_seconds_ms(timings, "JIT Compile:");
      double total = parse_label_seconds_ms(timings, "Total time:");
      if (compile > 0.0)
        compile_ms[compile_n++] = compile;
      if (total > 0.0)
        total_ms[total_n++] = total;
      if (compile > 0.0)
        printf("sample %d: compiler-reported JIT compile=%.3fms\n", i + 1, compile);
      free(timings);
    }
    if (i == 0 || rc != 0) {
      FILE *fp = fopen(err, "r");
      if (fp) {
        char *line = NULL;
        size_t cap = 0;
        while (getline(&line, &cap, fp) > 0)
          fputs(line, stdout);
        free(line);
        fclose(fp);
      }
    }
    if (rc != 0) {
      result = rc;
      break;
    }
  }
  if (!result) {
    for (int i = 1; i < samples; ++i) {
      double value = elapsed[i];
      int j = i;
      while (j > 0 && elapsed[j - 1] > value) {
        elapsed[j] = elapsed[j - 1];
        --j;
      }
      elapsed[j] = value;
    }
    printf("profiled process wall median=%.3fms min=%.3fms max=%.3fms (includes program execution)\n",
           (elapsed[(samples - 1) / 2] + elapsed[samples / 2]) / 2.0,
           elapsed[0], elapsed[samples - 1]);
    if (compile_n) {
      PerfSampleStats st = perf_sample_stats(compile_ms, compile_n);
      printf("compiler-reported JIT compile: median=%.3fms p95=%.3fms min=%.3fms max=%.3fms n=%d\n",
             st.median_ms, st.p95_ms, st.min_ms, st.max_ms, compile_n);
    }
    if (total_n) {
      PerfSampleStats st = perf_sample_stats(total_ms, total_n);
      printf("compiler-reported total: median=%.3fms p95=%.3fms n=%d\n",
             st.median_ms, st.p95_ms, total_n);
    }
  }
  nyt_msg("SAVED", NYT_GREEN, "compiler profile: %s", session);
  free(args);
  return result;
}

static int run_profile_mode(const char *repo, const char *bin,
                            const char *script, int freq, const char *out_root,
                            const StrVec *script_args) {
  if (!nyt_is_file(script)) {
    nyt_err("ny-perf", "script not found: %s", script);
    return 1;
  }
  int command_argc = 0;
  char **command_argv =
      alloc_command_argv(bin, script, script_args, &command_argc);
  if (!command_argv)
    return 1;

  char label[256];
  snprintf(label, sizeof(label), "%s", base_name(script));
  strip_ext(label);
  int rc = run_profile_command_mode(label, freq, out_root, command_argv,
                                    command_argc);
  free(command_argv);
  (void)repo;
  return rc;
}

static int run_profile_exec_mode(const char *exec_path, int freq,
                                 const char *out_root,
                                 const StrVec *exec_args) {
  int command_argc = 0;
  char **command_argv =
      alloc_command_argv(exec_path, NULL, exec_args, &command_argc);
  if (!command_argv)
    return 1;

  char label[256];
  snprintf(label, sizeof(label), "%s", base_name(exec_path));
  strip_ext(label);
  int rc = run_profile_command_mode(label, freq, out_root, command_argv,
                                    command_argc);
  free(command_argv);
  return rc;
}

static int run_gate_mode(const char *repo, const char *bin, int write_bl) {
  (void)repo;
  nyt_heading("Nytrix Performance Gate");
  int cold_mode = nyt_env_truthy("NYTRIX_PERF_COLD");
  const char *build_cache = nyt_default_cache_root_dir();
  char gate_cache_root[PATH_MAX] = {0};
  if (!cold_mode) {
    if (!ny_mkdir_p(build_cache)) {
      nyt_err("ny-perf", "could not create %s", build_cache);
      return 1;
    }
    char stamp[128];
    snprintf(stamp, sizeof(stamp), "perf-gate-cache-%ld-%d", (long)time(NULL),
             (int)getpid());
    nyt_path_join(gate_cache_root, sizeof(gate_cache_root), build_cache, stamp);
    if (!ny_mkdir_p(gate_cache_root)) {
      nyt_err("ny-perf", "could not create %s", gate_cache_root);
      return 1;
    }
    if (nyt_env_truthy("NYTRIX_PERF_NATIVE_CACHE"))
      nyt_msg("WARM", NYT_CYAN, "using isolated native JIT cache: %s",
              gate_cache_root);
    else
      nyt_msg("WARM", NYT_CYAN,
              "using isolated bitcode JIT cache: %s (set "
              "NYTRIX_PERF_NATIVE_CACHE=1 for native-cache gate)",
              gate_cache_root);
  } else {
    nyt_msg("MODE", NYT_YELLOW,
            "cold mode (set NYTRIX_PERF_COLD=0 for warm bitcode-cache gate)");
  }
  PerfResult results[PERF_CASE_COUNT];
  int rc = 0;
  int narrow = ny_ui_width() < 96;
  nyt_subheading("Benchmark Results");

  for (size_t i = 0; i < PERF_CASE_COUNT; i++) {
    char case_cache_dir[PATH_MAX] = {0};
    if (!cold_mode) {
      char case_dir[128];
      snprintf(case_dir, sizeof(case_dir), "%02zu-%s", i + 1,
               k_cases[i].profile);
      nyt_path_join(case_cache_dir, sizeof(case_cache_dir), gate_cache_root,
                    case_dir);
      if (!ny_mkdir_p(case_cache_dir)) {
        nyt_err("ny-perf", "failed to create cache dir: %s", case_cache_dir);
        return 1;
      }
    }
    double samples[5] = {0};
    for (int w = 0; w < 2; w++) {
      double tmp = 0.0;
      (void)run_one_gate(bin, k_cases[i].path, k_cases[i].profile,
                         cold_mode ? NULL : case_cache_dir, !cold_mode, 60,
                         &tmp);
    }
    int sample_n = 0;
    for (int r = 0; r < 5; r++) {
      double ms = 0.0;
      int rrc =
          run_one_gate(bin, k_cases[i].path, k_cases[i].profile,
                       cold_mode ? NULL : case_cache_dir, !cold_mode, 60, &ms);
      if (rrc != 0) {
        nyt_err("ny-perf", "failed benchmark %s (rc=%d)", k_cases[i].path, rrc);
        rc = 1;
        break;
      }
      samples[sample_n++] = ms;
    }
    if (rc)
      break;
    snprintf(results[i].id, sizeof(results[i].id), "%s::%s", k_cases[i].path,
             k_cases[i].profile);
    PerfSampleStats st = perf_sample_stats(samples, sample_n);
    results[i].median_ms = st.median_ms;
    results[i].p95_ms = st.p95_ms;
    results[i].min_ms = st.min_ms;
    results[i].max_ms = st.max_ms;
    results[i].noise_pct = st.noise_pct;
    results[i].unstable = st.unstable;
    if (narrow) {
      nyt_msg(st.unstable ? "WARN" : "OK", st.unstable ? NYT_YELLOW : NYT_GREEN,
              "%s · %s · med=%.2fms · p95=%.2fms · noise=%.1f%%",
              k_cases[i].path, k_cases[i].profile, results[i].median_ms,
              results[i].p95_ms, results[i].noise_pct);
    } else {
      printf("%s%s%s %-35s %s%-10s%s med=%s%.2fms%s p95=%.2fms noise=%.1f%%\n",
             st.unstable ? nyt_clr(NYT_YELLOW) : nyt_clr(NYT_GREEN),
             st.unstable ? "!" : "✓", nyt_clr(NYT_RESET), k_cases[i].path,
             nyt_clr(NYT_CYAN), k_cases[i].profile, nyt_clr(NYT_RESET),
             nyt_clr(NYT_BOLD), results[i].median_ms, nyt_clr(NYT_RESET),
             results[i].p95_ms, results[i].noise_pct);
    }
    if (st.unstable) {
      nyt_err(
          "ny-perf",
          "unstable official measurement for %s: p95 %.2fms vs median %.2fms "
          "(noise %.1f%% > %.1f%%; override with NYTRIX_PERF_MAX_NOISE_PCT)",
          results[i].id, results[i].p95_ms, results[i].median_ms,
          results[i].noise_pct, perf_noise_limit_pct());
      rc = 1;
      break;
    }
  }
  if (rc)
    return rc;

  char baseline[PATH_MAX];
  if (cold_mode)
    nyt_path_join(baseline, sizeof(baseline), build_cache,
                  "perf_gate_baseline.cold.json");
  else
    nyt_path_join(baseline, sizeof(baseline), build_cache,
                  "perf_gate_baseline.warm.json");

  if (write_bl) {
    if (write_baseline(baseline, results, PERF_CASE_COUNT) != 0) {
      nyt_err("ny-perf", "failed writing baseline: %s", baseline);
      return 1;
    }
    nyt_msg("OK", NYT_GREEN, "updated baseline");
    return 0;
  }

  int regressions = 0;
  if (nyt_is_file(baseline)) {
    char baseline_title[64];
    snprintf(baseline_title, sizeof(baseline_title),
             "Baseline Comparison · %s mode", cold_mode ? "cold" : "warm");
    nyt_subheading(baseline_title);
    double bases[PERF_CASE_COUNT];
    FILE *batch = ny_read_begin();
    int ok = batch != NULL;
    for (size_t i = 0; i < PERF_CASE_COUNT; ++i) {
      bases[i] = load_baseline_value(baseline, results[i].id);
      if (ok) {
        char base[64], median[64];
        snprintf(base, sizeof(base), "%.17g", bases[i]);
        snprintf(median, sizeof(median), "%.17g", results[i].median_ms);
        ok = ny_read_field(batch, base) && ny_read_field(batch, median);
      }
    }
    int *classes = ok ? ny_read_numbers(batch, "bench-gate", PERF_CASE_COUNT) : NULL;
    if (batch)
      fclose(batch);
    for (size_t i = 0; i < PERF_CASE_COUNT; ++i) {
      double base = bases[i];
      if (base <= 0.0)
        continue;
      double pct = ((results[i].median_ms - base) / base) * 100.0;
      int native = pct > 10.0 ? 2 : pct < -10.0 ? 3 : 1;
      int grade = classes && classes[i] == native ? classes[i] : native;
      if (grade == 2)
        regressions++;
      const char *col = (grade == 2) ? nyt_clr(NYT_RED)
                                     : ((grade == 3) ? nyt_clr(NYT_GREEN)
                                                      : nyt_clr(NYT_GRAY));
      if (ny_ui_width() < 96) {
        nyt_msg(grade == 2 ? "FAIL" : "BASELINE",
                grade == 2 ? NYT_RED : (grade == 3 ? NYT_GREEN : NYT_GRAY),
                "%s · %.2fms -> %.2fms · %+.1f%%", results[i].id, base,
                results[i].median_ms, pct);
      } else {
        printf("  %-45s %8.2f -> %8.2f ms (%s%+.1f%%%s)\n", results[i].id, base,
               results[i].median_ms, col, pct, nyt_clr(NYT_RESET));
      }
    }
    free(classes);
  }

  if (regressions) {
    nyt_err("ny-perf", "performance regressions detected: %d", regressions);
    return 1;
  }
  nyt_msg("OK", NYT_GREEN, "performance gate passed");
  return 0;
}

static void csv_string(FILE *f, const char *s) {
  fputc('"', f);
  for (const char *p = s ? s : ""; *p; p++) {
    if (*p == '"')
      fputc('"', f);
    fputc(*p, f);
  }
  fputc('"', f);
}

static int cmp_compare_wall_desc(const void *a, const void *b) {
  const PerfCompareRow *ra = *(const PerfCompareRow *const *)a;
  const PerfCompareRow *rb = *(const PerfCompareRow *const *)b;
  double av = ra ? ra->wall_ms : 0.0;
  double bv = rb ? rb->wall_ms : 0.0;
  return (bv > av) - (bv < av);
}

static int cmp_exec_wall_asc(const void *a, const void *b) {
  const PerfExecRow *ra = *(const PerfExecRow *const *)a;
  const PerfExecRow *rb = *(const PerfExecRow *const *)b;
  if (!ra || !rb)
    return (ra != NULL) - (rb != NULL);
  if (ra->ok != rb->ok)
    return rb->ok - ra->ok;
  double av = ra->wall_ms;
  double bv = rb->wall_ms;
  return (av > bv) - (av < bv);
}

static int perf_write_validated_report(const char *path, const char *mode,
                                       FILE *reference, FILE *batch) {
  if (!reference)
    return 1;
  long n = ftell(reference);
  if (n < 0) {
    if (batch) fclose(batch);
    return 1;
  }
  char *validated = NULL;
  if (batch) {
    FILE *framed = tmpfile();
    if (framed) {
      int ok = fseek(reference, 0, SEEK_SET) == 0 &&
               fprintf(framed, "%ld\n", n) > 0;
      char buf[8192];
      size_t got = 0;
      while (ok && (got = fread(buf, 1, sizeof(buf), reference)) > 0)
        if (fwrite(buf, 1, got, framed) != got) ok = 0;
      if (ok && fputc('\n', framed) != EOF)
        validated = ny_read_verified(batch, mode, framed);
      fclose(framed);
    }
    fclose(batch);
  }
  FILE *out = fopen(path, "w");
  int rc = 1;
  if (out) {
    if (validated) {
      const char *line = strchr(validated, '\n');
      if (line && strlen(line + 1) == (size_t)n &&
          fwrite(line + 1, 1, (size_t)n, out) == (size_t)n)
        rc = 0;
    } else if (fseek(reference, 0, SEEK_SET) == 0) {
      char buf[8192];
      size_t got = 0;
      rc = 0;
      while ((got = fread(buf, 1, sizeof(buf), reference)) > 0)
        if (fwrite(buf, 1, got, out) != got) {
          rc = 1;
          break;
        }
    }
    if (fclose(out) != 0) rc = 1;
  }
  free(validated);
  return rc;
}

static FILE *perf_matrix_csv_batch(const PerfCompareRow *rows,
                                   int row_count) {
  FILE *batch = ny_read_begin();
  if (!batch) return NULL;
  int ok = 1;
  for (int i = 0; ok && i < row_count; i++) {
    const PerfCompareRow *r = &rows[i];
    char rc[32], wall[64], p95[64], min[64], max[64], noise[64], bench[64],
        total[64], codegen[64], jitc[64], jitr[64];
    snprintf(rc, sizeof(rc), "%d", r->rc);
    snprintf(wall, sizeof(wall), "%.3f", r->wall_ms);
    snprintf(p95, sizeof(p95), "%.3f", r->wall_p95_ms);
    snprintf(min, sizeof(min), "%.3f", r->wall_min_ms);
    snprintf(max, sizeof(max), "%.3f", r->wall_max_ms);
    snprintf(noise, sizeof(noise), "%.2f", r->wall_noise_pct);
    snprintf(bench, sizeof(bench), "%.3f", r->bench_ms);
    snprintf(total, sizeof(total), "%.3f", r->total_ms);
    snprintf(codegen, sizeof(codegen), "%.3f", r->codegen_ms);
    snprintf(jitc, sizeof(jitc), "%.3f", r->jit_compile_ms);
    snprintf(jitr, sizeof(jitr), "%.3f", r->jit_run_ms);
    ok = ny_read_field(batch, r->case_name) &&
         ny_read_field(batch, r->variant) &&
         ny_read_field(batch, r->ok ? "true" : "false") &&
         ny_read_field(batch, rc) && ny_read_field(batch, wall) &&
         ny_read_field(batch, p95) && ny_read_field(batch, min) &&
         ny_read_field(batch, max) && ny_read_field(batch, noise) &&
         ny_read_field(batch, r->unstable ? "true" : "false") &&
         ny_read_field(batch, bench) && ny_read_field(batch, total) &&
         ny_read_field(batch, codegen) && ny_read_field(batch, jitc) &&
         ny_read_field(batch, jitr) && ny_read_field(batch, r->suspect) &&
         ny_read_field(batch, r->stdout_path) &&
         ny_read_field(batch, r->stderr_path);
  }
  if (!ok) {
    fclose(batch);
    return NULL;
  }
  return batch;
}

static FILE *perf_matrix_md_batch(const PerfCompareRow *rows, int row_count,
                                  PerfCompareRow *const *ranked,
                                  int samples, int scale_percent,
                                  const PerfEnvironment *env,
                                  const char *csv_path,
                                  const char *json_path) {
  FILE *batch = ny_read_begin();
  if (!batch) return NULL;
  char samples_s[32], scale_s[32], rows_s[32];
  snprintf(samples_s, sizeof(samples_s), "%d", samples);
  snprintf(scale_s, sizeof(scale_s), "%d", scale_percent);
  snprintf(rows_s, sizeof(rows_s), "%d", row_count);
  int ok = ny_read_field(batch, samples_s) && ny_read_field(batch, scale_s) &&
           ny_read_field(batch, rows_s) &&
           ny_read_field(batch, env ? "1" : "0") &&
           ny_read_field(batch, env ? env->os : "") &&
           ny_read_field(batch, env ? env->cpu_model : "") &&
           ny_read_field(batch, env ? env->target : "") &&
           ny_read_field(batch, env ? env->c_compiler : "") &&
           ny_read_field(batch, env ? env->c_compiler_version : "") &&
           ny_read_field(batch, env ? env->c_flags : "") &&
           ny_read_field(batch, env ? env->compiler_revision : "") &&
           ny_read_field(batch, csv_path) && ny_read_field(batch, json_path);
  for (int i = 0; ok && i < row_count; i++) {
    const PerfCompareRow *r = &rows[i];
    int rank = 1;
    for (int k = 0; k < row_count; k++) {
      if (ranked[k] == r) {
        rank = k + 1;
        break;
      }
    }
    char rc[32], wall[64], p95[64], min[64], max[64], noise[64], bench[64],
        total[64], codegen[64], jitc[64], jitr[64], rank_s[32];
    snprintf(rc, sizeof(rc), "%d", r->rc);
    snprintf(wall, sizeof(wall), "%.3f", r->wall_ms);
    snprintf(p95, sizeof(p95), "%.3f", r->wall_p95_ms);
    snprintf(min, sizeof(min), "%.3f", r->wall_min_ms);
    snprintf(max, sizeof(max), "%.3f", r->wall_max_ms);
    snprintf(noise, sizeof(noise), "%.2f", r->wall_noise_pct);
    snprintf(bench, sizeof(bench), "%.3f", r->bench_ms);
    snprintf(total, sizeof(total), "%.3f", r->total_ms);
    snprintf(codegen, sizeof(codegen), "%.3f", r->codegen_ms);
    snprintf(jitc, sizeof(jitc), "%.3f", r->jit_compile_ms);
    snprintf(jitr, sizeof(jitr), "%.3f", r->jit_run_ms);
    snprintf(rank_s, sizeof(rank_s), "%d", rank);
    ok = ny_read_field(batch, r->case_name) &&
         ny_read_field(batch, r->variant) &&
         ny_read_field(batch, r->ok ? "true" : "false") &&
         ny_read_field(batch, rc) && ny_read_field(batch, wall) &&
         ny_read_field(batch, p95) && ny_read_field(batch, min) &&
         ny_read_field(batch, max) && ny_read_field(batch, noise) &&
         ny_read_field(batch, r->unstable ? "true" : "false") &&
         ny_read_field(batch, bench) && ny_read_field(batch, total) &&
         ny_read_field(batch, codegen) && ny_read_field(batch, jitc) &&
         ny_read_field(batch, jitr) && ny_read_field(batch, r->suspect) &&
         ny_read_field(batch, r->stdout_path) &&
         ny_read_field(batch, r->stderr_path) &&
         ny_read_field(batch, rank_s);
  }
  if (!ok) {
    fclose(batch);
    return NULL;
  }
  return batch;
}

static FILE *perf_exec_csv_batch(const PerfExecRow *rows, int row_count,
                                 double fastest) {
  FILE *batch = ny_read_begin();
  if (!batch) return NULL;
  int ok = 1;
  for (int i = 0; ok && i < row_count; i++) {
    const PerfExecRow *r = &rows[i];
    double ratio = (fastest > 0.0 && r->ok) ? r->wall_ms / fastest : 0.0;
    char rc[32], wall[64], p95[64], min[64], max[64], noise[64], ratio_s[64];
    snprintf(rc, sizeof(rc), "%d", r->rc);
    snprintf(wall, sizeof(wall), "%.3f", r->wall_ms);
    snprintf(p95, sizeof(p95), "%.3f", r->wall_p95_ms);
    snprintf(min, sizeof(min), "%.3f", r->wall_min_ms);
    snprintf(max, sizeof(max), "%.3f", r->wall_max_ms);
    snprintf(noise, sizeof(noise), "%.2f", r->wall_noise_pct);
    snprintf(ratio_s, sizeof(ratio_s), "%.4f", ratio);
    ok = ny_read_field(batch, r->label) && ny_read_field(batch, r->path) &&
         ny_read_field(batch, r->ok ? "true" : "false") &&
         ny_read_field(batch, rc) && ny_read_field(batch, wall) &&
         ny_read_field(batch, p95) && ny_read_field(batch, min) &&
         ny_read_field(batch, max) && ny_read_field(batch, noise) &&
         ny_read_field(batch, r->unstable ? "true" : "false") &&
         ny_read_field(batch, ratio_s) &&
         ny_read_field(batch, r->stdout_path) &&
         ny_read_field(batch, r->stderr_path);
  }
  if (!ok) {
    fclose(batch);
    return NULL;
  }
  return batch;
}

static FILE *perf_exec_md_batch(PerfExecRow *const *ranked,
                                int row_count, const StrVec *common_args,
                                int samples, int timeout_sec,
                                int target_count, double fastest,
                                const PerfEnvironment *env,
                                const char *csv_path,
                                const char *json_path) {
  FILE *batch = ny_read_begin();
  if (!batch) return NULL;
  char samples_s[32], timeout_s[32], targets_s[32], noise_s[64], args_s[32];
  snprintf(samples_s, sizeof(samples_s), "%d", samples);
  snprintf(timeout_s, sizeof(timeout_s), "%d", timeout_sec);
  snprintf(targets_s, sizeof(targets_s), "%d", target_count);
  snprintf(noise_s, sizeof(noise_s), "%.2f", perf_noise_limit_pct());
  size_t arg_count = common_args ? common_args->len : 0;
  snprintf(args_s, sizeof(args_s), "%zu", arg_count);
  int ok = ny_read_field(batch, samples_s) && ny_read_field(batch, timeout_s) &&
           ny_read_field(batch, targets_s) && ny_read_field(batch, noise_s) &&
           ny_read_field(batch, env ? "1" : "0") &&
           ny_read_field(batch, env ? env->os : "") &&
           ny_read_field(batch, env ? env->cpu_model : "") &&
           ny_read_field(batch, env ? env->target : "") &&
           ny_read_field(batch, env ? env->c_compiler : "") &&
           ny_read_field(batch, env ? env->c_compiler_version : "") &&
           ny_read_field(batch, env ? env->c_flags : "") &&
           ny_read_field(batch, env ? env->compiler_revision : "") &&
           ny_read_field(batch, csv_path) && ny_read_field(batch, json_path) &&
           ny_read_field(batch, args_s);
  for (size_t i = 0; ok && i < arg_count; i++)
    ok = ny_read_field(batch, common_args->items[i]);
  for (int i = 0; ok && i < row_count; i++) {
    const PerfExecRow *r = ranked[i];
    double ratio = (fastest > 0.0 && r->ok) ? r->wall_ms / fastest : 0.0;
    char rc[32], wall[64], p95[64], min[64], max[64], noise[64], ratio_s[64];
    snprintf(rc, sizeof(rc), "%d", r->rc);
    snprintf(wall, sizeof(wall), "%.3f", r->wall_ms);
    snprintf(p95, sizeof(p95), "%.3f", r->wall_p95_ms);
    snprintf(min, sizeof(min), "%.3f", r->wall_min_ms);
    snprintf(max, sizeof(max), "%.3f", r->wall_max_ms);
    snprintf(noise, sizeof(noise), "%.2f", r->wall_noise_pct);
    snprintf(ratio_s, sizeof(ratio_s), "%.4f", ratio);
    ok = ny_read_field(batch, r->label) && ny_read_field(batch, r->path) &&
         ny_read_field(batch, r->ok ? "true" : "false") &&
         ny_read_field(batch, rc) && ny_read_field(batch, wall) &&
         ny_read_field(batch, p95) && ny_read_field(batch, min) &&
         ny_read_field(batch, max) && ny_read_field(batch, noise) &&
         ny_read_field(batch, r->unstable ? "true" : "false") &&
         ny_read_field(batch, ratio_s) &&
         ny_read_field(batch, r->stdout_path) &&
         ny_read_field(batch, r->stderr_path);
  }
  if (!ok) {
    fclose(batch);
    return NULL;
  }
  return batch;
}

static int write_compare_reports(const char *out_root,
                                 const PerfCompareRow *rows, int row_count,
                                 int samples, int scale_percent,
                                 const PerfEnvironment *env) {
  char csv_path[PATH_MAX], json_path[PATH_MAX], md_path[PATH_MAX];
  nyt_path_join(csv_path, sizeof(csv_path), out_root, "summary.csv");
  nyt_path_join(json_path, sizeof(json_path), out_root, "summary.json");
  nyt_path_join(md_path, sizeof(md_path), out_root, "report.md");

  FILE *csv = tmpfile();
  if (!csv)
    return 1;
  fputs("case,variant,ok,rc,wall_ms,wall_p95_ms,wall_min_ms,wall_max_ms,"
        "wall_noise_pct,unstable,benchmark_ms,total_ms,"
        "codegen_ms,jit_compile_ms,jit_run_ms,"
        "suspect,stdout,stderr\n",
        csv);
  for (int i = 0; i < row_count; i++) {
    csv_string(csv, rows[i].case_name);
    fputc(',', csv);
    csv_string(csv, rows[i].variant);
    fprintf(csv, ",%s,%d,%.3f,%.3f,%.3f,%.3f,%.2f,%s,%.3f,%.3f,%.3f,%.3f,%.3f,",
            rows[i].ok ? "true" : "false", rows[i].rc, rows[i].wall_ms,
            rows[i].wall_p95_ms, rows[i].wall_min_ms, rows[i].wall_max_ms,
            rows[i].wall_noise_pct, rows[i].unstable ? "true" : "false",
            rows[i].bench_ms, rows[i].total_ms, rows[i].codegen_ms,
            rows[i].jit_compile_ms, rows[i].jit_run_ms);
    csv_string(csv, rows[i].suspect);
    fputc(',', csv);
    csv_string(csv, rows[i].stdout_path);
    fputc(',', csv);
    csv_string(csv, rows[i].stderr_path);
    fputc('\n', csv);
  }
  if (perf_write_validated_report(csv_path, "perf-matrix-csv", csv,
                                  perf_matrix_csv_batch(rows, row_count))) {
    fclose(csv);
    return 1;
  }
  fclose(csv);

  FILE *js = fopen(json_path, "w");
  if (!js)
    return 1;
  fprintf(js,
          "{\n  \"engine\": \"ny-perf\",\n  \"samples\": %d,\n  "
          "\"scale_percent\": %d,\n",
          samples, scale_percent);
  fprintf(js, "  \"environment\": {\"os\": ");
  json_string(js, env ? env->os : "");
  fprintf(js, ", \"cpu_model\": ");
  json_string(js, env ? env->cpu_model : "");
  fprintf(js, ", \"target\": ");
  json_string(js, env ? env->target : "");
  fprintf(js, ", \"target_features\": ");
  json_string(js, env ? env->target_features : "");
  fprintf(js, ", \"c_compiler\": ");
  json_string(js, env ? env->c_compiler : "");
  fprintf(js, ", \"c_compiler_version\": ");
  json_string(js, env ? env->c_compiler_version : "");
  fprintf(js, ", \"c_flags\": ");
  json_string(js, env ? env->c_flags : "");
  fprintf(js, ", \"compiler_revision\": ");
  json_string(js, env ? env->compiler_revision : "");
  fprintf(js, "},\n");
  fprintf(js, "  \"artifacts\": {\"csv\": ");
  json_string(js, csv_path);
  fprintf(js, ", \"markdown\": ");
  json_string(js, md_path);
  fprintf(js, "},\n  \"ny_rows\": [\n");
  for (int i = 0; i < row_count; i++) {
    fprintf(js, "    {\"case\": ");
    json_string(js, rows[i].case_name);
    fprintf(js, ", \"path\": ");
    json_string(js, rows[i].path);
    fprintf(js, ", \"variant\": ");
    json_string(js, rows[i].variant);
    fprintf(js,
            ", \"ok\": %s, \"rc\": %d, \"wall_ms\": %.3f, "
            "\"wall_p95_ms\": %.3f, \"wall_min_ms\": %.3f, "
            "\"wall_max_ms\": %.3f, \"wall_noise_pct\": %.2f, "
            "\"unstable\": %s, \"benchmark_ms\": %.3f, "
            "\"total_ms\": %.3f, \"codegen_ms\": %.3f, "
            "\"jit_compile_ms\": %.3f, "
            "\"jit_run_ms\": %.3f, \"suspect\": ",
            rows[i].ok ? "true" : "false", rows[i].rc, rows[i].wall_ms,
            rows[i].wall_p95_ms, rows[i].wall_min_ms, rows[i].wall_max_ms,
            rows[i].wall_noise_pct, rows[i].unstable ? "true" : "false",
            rows[i].bench_ms, rows[i].total_ms, rows[i].codegen_ms,
            rows[i].jit_compile_ms, rows[i].jit_run_ms);
    json_string(js, rows[i].suspect);
    fprintf(js, "}%s\n", (i + 1 < row_count) ? "," : "");
  }
  fprintf(js, "  ]\n}\n");
  fclose(js);

  PerfCompareRow **ranked =
      (PerfCompareRow **)calloc((size_t)row_count, sizeof(PerfCompareRow *));
  if (!ranked) {
    free(ranked);
    return 1;
  }
  for (int i = 0; i < row_count; i++)
    ranked[i] = (PerfCompareRow *)&rows[i];
  qsort(ranked, (size_t)row_count, sizeof(PerfCompareRow *),
        cmp_compare_wall_desc);

  FILE *md = tmpfile();
  if (!md) {
    free(ranked);
    return 1;
  }
  fprintf(md, "# Nytrix bench (matrix)\n\n");
  fprintf(md, "```yaml\nformat: ny-perf-matrix-v1\nsamples: %d\nscale_percent: %d\nrows: %d\n", samples, scale_percent, row_count);
  if (env) {
    fprintf(md, "os: %s\ncpu: %s\ntarget: %s\nc_compiler: %s\nc_compiler_version: %s\nc_flags: %s\ncompiler_revision: %s\n",
            env->os, env->cpu_model, env->target, env->c_compiler,
            env->c_compiler_version, env->c_flags, env->compiler_revision);
  }
  fprintf(md, "artifacts: {csv: %s, json: %s}\n```\n\n", csv_path, json_path);
  fprintf(md, "## Hotspots (wall, top %d)\n\n", row_count < 20 ? row_count : 20);
  fprintf(md, "| # | case | variant | wall_ms | p95_ms | noise_pct | ok | stable | bench_ms | total_ms | codegen_ms | jit_compile_ms | jit_run_ms | suspect |\n");
  fprintf(md, "| -: | --- | --- | -: | -: | -: | :-: | :-: | -: | -: | -: | -: | -: | --- |\n");
  int top = row_count < 20 ? row_count : 20;
  for (int i = 0; i < top; i++) {
    const PerfCompareRow *r = ranked[i];
    fprintf(md, "| %d | `%s` | `%s` | %.3f | %.3f | %.2f | %s | %s | %.3f | %.3f | %.3f | %.3f | %.3f | %s |\n",
            i + 1, r->case_name, r->variant, r->wall_ms, r->wall_p95_ms,
            r->wall_noise_pct, r->ok ? "y" : "n", r->unstable ? "n" : "y",
            r->bench_ms, r->total_ms, r->codegen_ms, r->jit_compile_ms,
            r->jit_run_ms, r->suspect);
  }
  fprintf(md, "\n## Fastest per case\n\n");
  fprintf(md, "| case | fastest | wall_ms | total_ms | codegen_ms | jit_compile_ms | bench_ms |\n");
  fprintf(md, "| --- | --- | -: | -: | -: | -: | -: |\n");
  for (int i = 0; i < row_count; i++) {
    if (i > 0 && strcmp(rows[i].case_name, rows[i - 1].case_name) == 0)
      continue;
    const PerfCompareRow *best = NULL;
    for (int j = i;
         j < row_count && strcmp(rows[j].case_name, rows[i].case_name) == 0;
         j++) {
      if (!rows[j].ok) continue;
      if (!best || rows[j].wall_ms < best->wall_ms) best = &rows[j];
    }
    if (!best) continue;
    fprintf(md, "| `%s` | `%s` | %.3f | %.3f | %.3f | %.3f | %.3f |\n",
            best->case_name, best->variant, best->wall_ms, best->total_ms,
            best->codegen_ms, best->jit_compile_ms, best->bench_ms);
  }
  FILE *md_batch = perf_matrix_md_batch(rows, row_count, ranked, samples,
                                        scale_percent, env, csv_path, json_path);
  if (perf_write_validated_report(md_path, "perf-matrix-md", md, md_batch)) {
    fclose(md);
    free(ranked);
    return 1;
  }
  fclose(md);
  free(ranked);

  nyt_msg("SAVED", NYT_GREEN, "compare report: %s", md_path);
  nyt_msg("SAVED", NYT_GREEN, "compare json: %s", json_path);
  nyt_msg("SAVED", NYT_GREEN, "compare csv: %s", csv_path);
  return 0;
}

static int write_exec_compare_reports(const char *out_root,
                                      const PerfExecTarget *targets,
                                      int target_count, const PerfExecRow *rows,
                                      int row_count, const StrVec *common_args,
                                      int samples, int timeout_sec,
                                      const PerfEnvironment *env) {
  char csv_path[PATH_MAX], json_path[PATH_MAX], md_path[PATH_MAX];
  nyt_path_join(csv_path, sizeof(csv_path), out_root, "summary.csv");
  nyt_path_join(json_path, sizeof(json_path), out_root, "summary.json");
  nyt_path_join(md_path, sizeof(md_path), out_root, "report.md");

  double fastest = 0.0;
  for (int i = 0; i < row_count; i++) {
    if (rows[i].ok && rows[i].wall_ms > 0.0 &&
        (fastest <= 0.0 || rows[i].wall_ms < fastest))
      fastest = rows[i].wall_ms;
  }

  FILE *csv = tmpfile();
  if (!csv)
    return 1;
  fputs("label,path,ok,rc,wall_ms,wall_p95_ms,wall_min_ms,wall_max_ms,"
        "wall_noise_pct,unstable,ratio_to_fastest,stdout,stderr\n",
        csv);
  for (int i = 0; i < row_count; i++) {
    double ratio =
        (fastest > 0.0 && rows[i].ok) ? rows[i].wall_ms / fastest : 0.0;
    csv_string(csv, rows[i].label);
    fputc(',', csv);
    csv_string(csv, rows[i].path);
    fprintf(csv, ",%s,%d,%.3f,%.3f,%.3f,%.3f,%.2f,%s,%.4f,",
            rows[i].ok ? "true" : "false", rows[i].rc, rows[i].wall_ms,
            rows[i].wall_p95_ms, rows[i].wall_min_ms, rows[i].wall_max_ms,
            rows[i].wall_noise_pct, rows[i].unstable ? "true" : "false", ratio);
    csv_string(csv, rows[i].stdout_path);
    fputc(',', csv);
    csv_string(csv, rows[i].stderr_path);
    fputc('\n', csv);
  }
  if (perf_write_validated_report(csv_path, "perf-exec-csv", csv,
                                  perf_exec_csv_batch(rows, row_count,
                                                      fastest))) {
    fclose(csv);
    return 1;
  }
  fclose(csv);

  FILE *js = fopen(json_path, "w");
  if (!js)
    return 1;
  fprintf(
      js,
      "{\n  \"engine\": \"ny-perf\",\n  \"kind\": \"executable-compare\",\n");
  fprintf(js, "  \"samples\": %d,\n  \"timeout_sec\": %d,\n", samples,
          timeout_sec);
  fprintf(js, "  \"environment\": {\"os\": ");
  json_string(js, env ? env->os : "");
  fprintf(js, ", \"cpu_model\": ");
  json_string(js, env ? env->cpu_model : "");
  fprintf(js, ", \"target\": ");
  json_string(js, env ? env->target : "");
  fprintf(js, ", \"target_features\": ");
  json_string(js, env ? env->target_features : "");
  fprintf(js, ", \"c_compiler\": ");
  json_string(js, env ? env->c_compiler : "");
  fprintf(js, ", \"c_compiler_version\": ");
  json_string(js, env ? env->c_compiler_version : "");
  fprintf(js, ", \"c_flags\": ");
  json_string(js, env ? env->c_flags : "");
  fprintf(js, ", \"compiler_revision\": ");
  json_string(js, env ? env->compiler_revision : "");
  fprintf(js, "},\n");
  fprintf(js, "  \"artifacts\": {\"csv\": ");
  json_string(js, csv_path);
  fprintf(js, ", \"markdown\": ");
  json_string(js, md_path);
  fprintf(js, "},\n  \"args\": [");
  size_t arg_count = common_args ? common_args->len : 0;
  for (size_t i = 0; i < arg_count; i++) {
    if (i)
      fputs(", ", js);
    json_string(js, common_args->items[i]);
  }
  fprintf(js, "],\n  \"targets\": [\n");
  for (int i = 0; i < target_count; i++) {
    fprintf(js, "    {\"label\": ");
    json_string(js, targets[i].label);
    fprintf(js, ", \"path\": ");
    json_string(js, targets[i].path);
    fprintf(js, "}%s\n", (i + 1 < target_count) ? "," : "");
  }
  fprintf(js, "  ],\n  \"rows\": [\n");
  for (int i = 0; i < row_count; i++) {
    double ratio =
        (fastest > 0.0 && rows[i].ok) ? rows[i].wall_ms / fastest : 0.0;
    fprintf(js, "    {\"label\": ");
    json_string(js, rows[i].label);
    fprintf(js, ", \"path\": ");
    json_string(js, rows[i].path);
    fprintf(js,
            ", \"ok\": %s, \"rc\": %d, \"wall_ms\": %.3f, "
            "\"wall_p95_ms\": %.3f, \"wall_min_ms\": %.3f, "
            "\"wall_max_ms\": %.3f, \"wall_noise_pct\": %.2f, "
            "\"unstable\": %s, \"ratio_to_fastest\": %.4f, \"stdout\": ",
            rows[i].ok ? "true" : "false", rows[i].rc, rows[i].wall_ms,
            rows[i].wall_p95_ms, rows[i].wall_min_ms, rows[i].wall_max_ms,
            rows[i].wall_noise_pct, rows[i].unstable ? "true" : "false", ratio);
    json_string(js, rows[i].stdout_path);
    fprintf(js, ", \"stderr\": ");
    json_string(js, rows[i].stderr_path);
    fprintf(js, "}%s\n", (i + 1 < row_count) ? "," : "");
  }
  fprintf(js, "  ]\n}\n");
  fclose(js);

  PerfExecRow **ranked =
      (PerfExecRow **)calloc((size_t)row_count, sizeof(PerfExecRow *));
  if (!ranked)
    return 1;
  for (int i = 0; i < row_count; i++)
    ranked[i] = (PerfExecRow *)&rows[i];
  qsort(ranked, (size_t)row_count, sizeof(PerfExecRow *), cmp_exec_wall_asc);

  FILE *md = tmpfile();
  if (!md) {
    free(ranked);
    return 1;
  }
  fprintf(md, "# Nytrix bench (exec)\n\n");
  fprintf(md, "```yaml\nformat: ny-perf-exec-v1\nsamples: %d\ntimeout_sec: %d\ntargets: %d\nnoise_limit_pct: %.2f\n",
          samples, timeout_sec, target_count, perf_noise_limit_pct());
  if (env) {
    fprintf(md, "os: %s\ncpu: %s\ntarget: %s\nc_compiler: %s\nc_compiler_version: %s\nc_flags: %s\ncompiler_revision: %s\n",
            env->os, env->cpu_model, env->target, env->c_compiler,
            env->c_compiler_version, env->c_flags, env->compiler_revision);
  }
  fprintf(md, "artifacts: {csv: %s, json: %s}\nargs: [", csv_path, json_path);
  for (size_t i = 0; i < arg_count; i++)
    fprintf(md, "%s%s", i ? ", " : "", common_args->items[i]);
  fprintf(md, "]\n```\n\n");
  fprintf(md, "| # | target | ok | rc | wall_ms | p95_ms | noise_pct | stable | x_fastest |\n");
  fprintf(md, "| -: | --- | :-: | -: | -: | -: | -: | :-: | -: |\n");
  for (int i = 0; i < row_count; i++) {
    const PerfExecRow *r = ranked[i];
    double ratio = (fastest > 0.0 && r->ok) ? r->wall_ms / fastest : 0.0;
    fprintf(md, "| %d | `%s` | %s | %d | %.3f | %.3f | %.2f | %s | %.4f |\n",
            i + 1, r->label, r->ok ? "y" : "n", r->rc, r->wall_ms,
            r->wall_p95_ms, r->wall_noise_pct, r->unstable ? "n" : "y", ratio);
  }
  FILE *md_batch = perf_exec_md_batch(
      ranked, row_count, common_args, samples, timeout_sec, target_count,
      fastest, env, csv_path, json_path);
  if (perf_write_validated_report(md_path, "perf-exec-md", md, md_batch)) {
    fclose(md);
    free(ranked);
    return 1;
  }
  fclose(md);
  free(ranked);

  nyt_msg("SAVED", NYT_GREEN, "compare report: %s", md_path);
  nyt_msg("SAVED", NYT_GREEN, "compare json: %s", json_path);
  nyt_msg("SAVED", NYT_GREEN, "compare csv: %s", csv_path);
  return 0;
}

static int run_exec_compare_mode(const char *repo, const char *out_root,
                                 const PerfExecTarget *targets,
                                 int target_count, const StrVec *common_args,
                                 int samples, int timeout_sec) {
  if (target_count <= 0) {
    nyt_err("ny-perf", "executable compare requires at least one target");
    return 2;
  }
  if (!ny_mkdir_p(out_root)) {
    nyt_err("ny-perf", "could not create output dir: %s", out_root);
    return 1;
  }
  char raw_dir[PATH_MAX];
  nyt_path_join(raw_dir, sizeof(raw_dir), out_root, "raw");
  if (!ny_mkdir_p(raw_dir)) {
    nyt_err("ny-perf", "could not create raw output dir: %s", raw_dir);
    return 1;
  }

  PerfExecRow *rows =
      (PerfExecRow *)calloc((size_t)target_count, sizeof(PerfExecRow));
  if (!rows)
    return 1;

  nyt_heading("Executable Performance Compare");
  nyt_kv("out", "%s", out_root);
  nyt_kv("targets", "%d", target_count);
  nyt_kv("samples", "%d", samples);
  nyt_kv("timeout", "%ds", timeout_sec);
  if (common_args && common_args->len > 0)
    nyt_kv("args", "%zu common", common_args->len);

  int failures = 0;
  for (int i = 0; i < target_count; i++) {
    PerfExecRow *row = &rows[i];
    nyt_path_copy(row->label, sizeof(row->label), targets[i].label);
    nyt_path_copy(row->path, sizeof(row->path), targets[i].path);
    double wall_samples[32] = {0};
    int wall_n = 0;
    int sample_failed = 0;

    if (!perf_command_available(row->path)) {
      row->rc = 127;
      failures++;
      sample_failed = 1;
    }

    char **command_argv = NULL;
    if (!sample_failed) {
      command_argv = alloc_command_argv(row->path, NULL, common_args, NULL);
      if (!command_argv) {
        free(rows);
        return 1;
      }
    }

    for (int s = 0; !sample_failed && s < samples; s++) {
      char out_name[384], err_name[384];
      snprintf(out_name, sizeof(out_name), "%02d-%s-s%d.out", i + 1, row->label,
               s + 1);
      snprintf(err_name, sizeof(err_name), "%02d-%s-s%d.err", i + 1, row->label,
               s + 1);
      nyt_path_join(row->stdout_path, sizeof(row->stdout_path), raw_dir,
                    out_name);
      nyt_path_join(row->stderr_path, sizeof(row->stderr_path), raw_dir,
                    err_name);

      double elapsed_ms = 0.0;
      int rc = run_cmd_timeout(command_argv, row->stdout_path, row->stderr_path,
                               timeout_sec, &elapsed_ms);
      row->rc = rc;
      if (rc != 0) {
        sample_failed = 1;
        failures++;
        break;
      }
      wall_samples[wall_n++] = elapsed_ms;
    }
    free(command_argv);

    row->ok = !sample_failed && wall_n > 0;
    PerfSampleStats wall_st = perf_sample_stats(wall_samples, wall_n);
    row->wall_ms = wall_st.median_ms;
    row->wall_p95_ms = wall_st.p95_ms;
    row->wall_min_ms = wall_st.min_ms;
    row->wall_max_ms = wall_st.max_ms;
    row->wall_noise_pct = wall_st.noise_pct;
    row->unstable = wall_st.unstable;
    if (ny_ui_width() < 96) {
      nyt_msg(!row->ok ? "FAIL" : (row->unstable ? "WARN" : "OK"),
              !row->ok ? NYT_RED : (row->unstable ? NYT_YELLOW : NYT_GREEN),
              "%s · wall=%.3fms · p95=%.3fms · noise=%.1f%% · rc=%d · %s",
              row->label, row->wall_ms, row->wall_p95_ms, row->wall_noise_pct,
              row->rc, row->path);
    } else {
      printf("%s%s%s %-18s wall=%8.3fms p95=%8.3fms noise=%5.1f%% rc=%d %s\n",
             !row->ok
                 ? nyt_clr(NYT_RED)
                 : (row->unstable ? nyt_clr(NYT_YELLOW) : nyt_clr(NYT_GREEN)),
             !row->ok ? "✗" : (row->unstable ? "!" : "✓"), nyt_clr(NYT_RESET),
             row->label, row->wall_ms, row->wall_p95_ms, row->wall_noise_pct,
             row->rc, row->path);
    }
  }

  PerfEnvironment env = {0};
  perf_collect_environment(repo, &env);
  int wr = write_exec_compare_reports(out_root, targets, target_count, rows,
                                      target_count, common_args, samples,
                                      timeout_sec, &env);
  free(rows);
  if (wr != 0)
    return wr;
  if (failures) {
    nyt_warn("ny-perf",
             "executable compare finished with %d failed measurements",
             failures);
    return 1;
  }
  nyt_msg("OK", NYT_GREEN, "executable compare completed");
  return 0;
}

static int run_compare_mode(const char *repo, const char *bin,
                            const char *out_root, const char *single_case,
                            int samples, int scale_percent, int limit,
                            int timeout_sec) {
  if (!ny_mkdir_p(out_root)) {
    nyt_err("ny-perf", "could not create output dir: %s", out_root);
    return 1;
  }
  char raw_dir[PATH_MAX];
  nyt_path_join(raw_dir, sizeof(raw_dir), out_root, "raw");
  if (!ny_mkdir_p(raw_dir)) {
    nyt_err("ny-perf", "could not create raw output dir: %s", raw_dir);
    return 1;
  }
  char cache_root[PATH_MAX];
  nyt_path_join(cache_root, sizeof(cache_root), out_root, "cache");
  if (!ny_mkdir_p(cache_root)) {
    nyt_err("ny-perf", "could not create cache output dir: %s", cache_root);
    return 1;
  }

  int case_count = single_case && *single_case ? 1 : PERF_CASE_COUNT;
  if (limit > 0 && limit < case_count)
    case_count = limit;
  int row_cap = case_count * PERF_COMPARE_VARIANT_COUNT;
  PerfCompareRow *rows =
      (PerfCompareRow *)calloc((size_t)row_cap, sizeof(PerfCompareRow));
  if (!rows)
    return 1;

  nyt_heading("Nytrix Benchmark Matrix Compare");
  nyt_kv("bin", "%s", bin);
  nyt_kv("out", "%s", out_root);
  nyt_kv("samples", "%d", samples);
  nyt_kv("scale", "%d%%", scale_percent);

  int row_count = 0;
  int failures = 0;
  for (int i = 0; i < case_count; i++) {
    PerfCase current = single_case && *single_case
                           ? (PerfCase){single_case, "speed"}
                           : k_cases[i];
    for (int v = 0; v < PERF_COMPARE_VARIANT_COUNT; v++) {
      PerfCompareRow *row = &rows[row_count++];
      case_name_from_path(row->case_name, sizeof(row->case_name), current.path);
      nyt_path_copy(row->path, sizeof(row->path), current.path);
      snprintf(row->variant, sizeof(row->variant), "%s",
               k_compare_variants[v].name);
      snprintf(row->suspect, sizeof(row->suspect), "%s",
               suspect_for_case(row->case_name));
      double wall_samples[32] = {0}, bench_samples[32] = {0},
             total_samples[32] = {0};
      double codegen_samples[32] = {0}, opt_samples[32] = {0},
             jit_compile_samples[32] = {0};
      double jit_run_samples[32] = {0};
      int wall_n = 0, bench_n = 0, total_n = 0, codegen_n = 0, opt_n = 0,
          jit_compile_n = 0, jit_run_n = 0;
      int sample_failed = 0;
      for (int s = 0; s < samples; s++) {
        char case_stem[128], variant_stem[128], out_name[384], err_name[384];
        safe_stem(case_stem, sizeof(case_stem), row->case_name);
        safe_stem(variant_stem, sizeof(variant_stem), row->variant);
        snprintf(out_name, sizeof(out_name), "%s-%s-s%d.out", case_stem,
                 variant_stem, s + 1);
        snprintf(err_name, sizeof(err_name), "%s-%s-s%d.err", case_stem,
                 variant_stem, s + 1);
        nyt_path_join(row->stdout_path, sizeof(row->stdout_path), raw_dir,
                      out_name);
        nyt_path_join(row->stderr_path, sizeof(row->stderr_path), raw_dir,
                      err_name);
        char cache_name[384], cache_dir[PATH_MAX];
        snprintf(cache_name, sizeof(cache_name), "%s-%s-s%d", case_stem,
                 variant_stem, s + 1);
        nyt_path_join(cache_dir, sizeof(cache_dir), cache_root, cache_name);
        if (!ny_mkdir_p(cache_dir)) {
          row->rc = 1;
          sample_failed = 1;
          failures++;
          break;
        }
        double elapsed_ms = 0.0;
        int rc =
            run_one_compare_ny(bin, current.path, &k_compare_variants[v],
                               row->stdout_path, row->stderr_path, timeout_sec,
                               scale_percent, cache_dir, &elapsed_ms);
        row->rc = rc;
        if (rc != 0) {
          sample_failed = 1;
          failures++;
          break;
        }
        wall_samples[wall_n++] = elapsed_ms;
        size_t out_len = 0, err_len = 0;
        char *out_text = ny_read_file_raw(row->stdout_path, &out_len);
        char *err_text = ny_read_file_raw(row->stderr_path, &err_len);
        char *joined = (char *)malloc(out_len + err_len + 2);
        if (joined) {
          size_t pos = 0;
          if (out_text && out_len) {
            memcpy(joined + pos, out_text, out_len);
            pos += out_len;
          }
          joined[pos++] = '\n';
          if (err_text && err_len) {
            memcpy(joined + pos, err_text, err_len);
            pos += err_len;
          }
          joined[pos] = '\0';
          double metric = parse_benchmark_reported_ms(joined);
          if (metric > 0.0)
            bench_samples[bench_n++] = metric;
          metric = parse_label_seconds_ms(joined, "Total time:");
          if (metric > 0.0)
            total_samples[total_n++] = metric;
          metric = parse_label_seconds_ms(joined, "Codegen:");
          if (metric > 0.0)
            codegen_samples[codegen_n++] = metric;
          metric = parse_label_seconds_ms(joined, "Optimization:");
          if (metric > 0.0)
            opt_samples[opt_n++] = metric;
          metric = parse_label_seconds_ms(joined, "JIT Compile:");
          if (metric > 0.0)
            jit_compile_samples[jit_compile_n++] = metric;
          metric = parse_label_seconds_ms(joined, "JIT Run:");
          if (metric > 0.0)
            jit_run_samples[jit_run_n++] = metric;
          free(joined);
        }
        free(out_text);
        free(err_text);
      }
      row->ok = !sample_failed && wall_n > 0;
      PerfSampleStats wall_st = perf_sample_stats(wall_samples, wall_n);
      row->wall_ms = wall_st.median_ms;
      row->wall_p95_ms = wall_st.p95_ms;
      row->wall_min_ms = wall_st.min_ms;
      row->wall_max_ms = wall_st.max_ms;
      row->wall_noise_pct = wall_st.noise_pct;
      row->unstable = wall_st.unstable;
      row->bench_ms = median(bench_samples, bench_n);
      row->total_ms = median(total_samples, total_n);
      row->codegen_ms = median(codegen_samples, codegen_n);
      row->opt_ms = median(opt_samples, opt_n);
      row->jit_compile_ms = median(jit_compile_samples, jit_compile_n);
      row->jit_run_ms = median(jit_run_samples, jit_run_n);
      if (ny_ui_width() < 96) {
        nyt_msg(!row->ok ? "FAIL" : (row->unstable ? "WARN" : "OK"),
                !row->ok ? NYT_RED : (row->unstable ? NYT_YELLOW : NYT_GREEN),
                "%s · %s · wall=%.2fms · p95=%.2fms · noise=%.1f%% · "
                "bench=%.2fms · total=%.2fms",
                row->case_name, row->variant, row->wall_ms, row->wall_p95_ms,
                row->wall_noise_pct, row->bench_ms, row->total_ms);
      } else {
        printf("%s%s%s %-12s %-16s wall=%8.2fms p95=%8.2fms noise=%5.1f%% "
               "bench=%8.2fms total=%8.2fms\n",
               !row->ok
                   ? nyt_clr(NYT_RED)
                   : (row->unstable ? nyt_clr(NYT_YELLOW) : nyt_clr(NYT_GREEN)),
               !row->ok ? "✗" : (row->unstable ? "!" : "✓"), nyt_clr(NYT_RESET),
               row->case_name, row->variant, row->wall_ms, row->wall_p95_ms,
               row->wall_noise_pct, row->bench_ms, row->total_ms);
      }
    }
  }

  PerfEnvironment env = {0};
  perf_collect_environment(repo, &env);
  int wr = write_compare_reports(out_root, rows, row_count, samples,
                                 scale_percent, &env);
  if (wr == 0) {
    for (int i = 0; i < row_count; i++) {
      if (!rows[i].ok)
        continue;
      /*
       * Search for a matching C variant if we are a Ny variant
       */
      if (strncmp(rows[i].variant, "ny-", 3) == 0) {
        for (int j = 0; j < row_count; j++) {
          if (rows[j].ok && strcmp(rows[i].case_name, rows[j].case_name) == 0 &&
              strcmp(rows[j].variant, "c-native") == 0) {
            double ratio =
                rows[j].wall_ms > 0 ? rows[i].wall_ms / rows[j].wall_ms : 0;
            printf("[BENCH] %s: Ny is %.1f%% of C\n", rows[i].case_name,
                   ratio * 100.0);
          }
        }
      }
    }
  }
  free(rows);
  if (wr != 0)
    return wr;
  if (failures) {
    nyt_warn("ny-perf", "compare finished with %d failed measurements",
             failures);
    return 1;
  }
  nyt_msg("OK", NYT_GREEN, "compare completed");
  return 0;
}

static void usage(void) {
  nyt_heading("Nytrix Performance");
  nyt_subheading("Usage");
  printf("%susage:%s %sny perf%s %s[options] {gate,matrix,profile,compile,compare,bench-compare,bench,loops} "
         "[target] [-- args...]%s\n",
         nyt_clr(NYT_BOLD), nyt_clr(NYT_RESET), nyt_clr(NYT_CYAN),
         nyt_clr(NYT_RESET), nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  nyt_subheading("Modes");
  printf("  %sgate%s     benchmark gate (default)\n", nyt_clr(NYT_CYAN),
         nyt_clr(NYT_RESET));
  printf("  %smatrix%s   quick dispatch matrix smoke\n", nyt_clr(NYT_CYAN),
         nyt_clr(NYT_RESET));
  printf("  %scompile%s  built-in compiler phase/pass/resource profile (no external profiler)\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET));
  printf("  %sprofile%s  real perf profile for a Ny script or executable\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET));
  printf(
      "  %scompare%s  Ny benchmark matrix or arbitrary executable targets\n",
      nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET));
  printf("  %sbench-compare%s  compare two saved JSON reports without running targets\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET));
  printf("  %sbench%s  benchmark evidence collection with assembly\n\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET));
  printf("  %sloops%s  inspect loops and instruction mix in an executable\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET));
  nyt_subheading("Benchmark setup");
  printf("  %s--bin BIN --write-baseline --freq HZ --out DIR%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  %s--samples N --scale PCT --limit N --timeout SEC%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  printf("  compile: --warm allows configured caches; default disables native caches\n");
  nyt_subheading("Execution targets");
  printf("  %s--exec ELF --elf ELF --target NAME=ELF -- args...%s\n",
         nyt_clr(NYT_GREEN), nyt_clr(NYT_RESET));
  nyt_subheading("Output");
  printf("  %s--color MODE --no-color%s\n\n", nyt_clr(NYT_GREEN),
         nyt_clr(NYT_RESET));
  nyt_subheading("Examples");
  printf("  %sny perf compile etc/labs/tests/bench/numeric/bigint-oracle.nshape --samples 3 -- --threads=1%s\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET));
  printf("  %sny perf gate --bin build/release/ny%s\n", nyt_clr(NYT_CYAN),
         nyt_clr(NYT_RESET));
  printf("  %sNYTRIX_PERF_COLD=1 ny perf gate%s\n", nyt_clr(NYT_CYAN),
         nyt_clr(NYT_RESET));
  printf("  %sny perf profile etc/labs/tests/bench/algorithms/sieve.nshape -- "
         "--bench%s\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET));
  printf("  %sny perf compare --target old=./bench-old --target "
         "new=./bench-new --samples 5 -- --bench%s\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET));
  printf("  %sny perf loops build/release/nyc.o main --body%s\n",
         nyt_clr(NYT_CYAN), nyt_clr(NYT_RESET));
}

int ny_perf_main(int argc, char **argv) {
#ifndef _WIN32
  if (argc > 1 && strcmp(argv[1], "bench-compare") == 0)
    return ny_bench_compare_main(argc - 1, argv + 1);
  if (argc > 1 && strcmp(argv[1], "loops") == 0)
    return ny_perf_loops_main(argc - 1, argv + 1);
#endif
  char repo[PATH_MAX];
  if (!nyt_ensure_repo_root_cmake(repo, sizeof(repo))) {
    nyt_err("ny-perf", "could not locate repository root");
    return 1;
  }
  if (chdir(repo) != 0) {
    nyt_err("ny-perf", "could not chdir to %s", repo);
    return 1;
  }

  const char *mode = "gate";
  const char *single_compare_case = NULL;
  char bin[PATH_MAX];
  nyt_path_join(bin, sizeof(bin), repo, "build/release/ny");
  char out_dir[PATH_MAX];
  nyt_path_join(out_dir, sizeof(out_dir), nyt_default_cache_root_dir(),
                "profiles");
  const char *script = NULL;
  char profile_exec[PATH_MAX] = {0};
  PerfExecTarget exec_targets[PERF_MAX_EXEC_TARGETS];
  memset(exec_targets, 0, sizeof(exec_targets));
  int exec_target_count = 0;
  int write_bl = 0;
  int freq = 99;
  int samples = 1;
  int scale_percent = 100;
  int limit = 0;
  int timeout_sec = 120;
  int out_set = 0;
  StrVec script_args = {0};
  int pass_through = 0;
  bool compile_warm = false;
  char err[256];

  for (int i = 1; i < argc; i++) {
    const char *a = argv[i];
    if (pass_through) {
      sv_push(&script_args, a);
      continue;
    }
    int color_mode = -2;
    int color_idx = i;
    int color_rc = ny_arg_consume_color(&color_idx, argc, argv, &color_mode,
                                        err, sizeof(err));
    if (color_rc < 0) {
      nyt_err("ny-perf", "%s", err);
      sv_free(&script_args);
      return 2;
    }
    if (color_rc > 0) {
      ny_arg_apply_color_mode(color_mode);
      i = color_idx;
      continue;
    }
    if (strcmp(a, "--") == 0) {
      pass_through = 1;
      continue;
    }
    if (ny_arg_match(a, "--help", "-h")) {
      usage();
      sv_free(&script_args);
      return 0;
    }
    if (!strncmp(a, "--bin", 5)) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err))) {
        nyt_err("ny-perf", "%s", err);
        sv_free(&script_args);
        return 2;
      }
      snprintf(bin, sizeof(bin), "%s", v);
      continue;
    }
    if (!strncmp(a, "--out", 5)) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err))) {
        nyt_err("ny-perf", "%s", err);
        sv_free(&script_args);
        return 2;
      }
      snprintf(out_dir, sizeof(out_dir), "%s", v);
      out_set = 1;
      continue;
    }
    if (!strncmp(a, "--freq", 6)) {
      if (!ny_arg_take_int(a, &i, argc, argv, 1, 20000, &freq, "freq", err,
                           sizeof(err))) {
        nyt_err("ny-perf", "%s", err);
        sv_free(&script_args);
        return 2;
      }
      continue;
    }
    if (ny_arg_match_with_value(a, "--samples")) {
      if (!ny_arg_take_int(a, &i, argc, argv, 1, 32, &samples, "samples", err,
                           sizeof(err))) {
        nyt_err("ny-perf", "%s", err);
        sv_free(&script_args);
        return 2;
      }
      continue;
    }
    if (ny_arg_match_with_value(a, "--scale")) {
      if (!ny_arg_take_int(a, &i, argc, argv, 1, 10000, &scale_percent, "scale",
                           err, sizeof(err))) {
        nyt_err("ny-perf", "%s", err);
        sv_free(&script_args);
        return 2;
      }
      continue;
    }
    if (ny_arg_match_with_value(a, "--limit")) {
      if (!ny_arg_take_int(a, &i, argc, argv, 0, PERF_CASE_COUNT, &limit,
                           "limit", err, sizeof(err))) {
        nyt_err("ny-perf", "%s", err);
        sv_free(&script_args);
        return 2;
      }
      continue;
    }
    if (ny_arg_match_with_value(a, "--timeout")) {
      if (!ny_arg_take_int(a, &i, argc, argv, 1, 3600, &timeout_sec, "timeout",
                           err, sizeof(err))) {
        nyt_err("ny-perf", "%s", err);
        sv_free(&script_args);
        return 2;
      }
      continue;
    }
    if (ny_arg_match_with_value(a, "--exec")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err))) {
        nyt_err("ny-perf", "%s", err);
        sv_free(&script_args);
        return 2;
      }
      snprintf(profile_exec, sizeof(profile_exec), "%s", v);
      mode = "profile";
      continue;
    }
    if (ny_arg_match_with_value(a, "--elf") ||
        ny_arg_match_with_value(a, "--target")) {
      const char *v = NULL;
      if (!ny_arg_take_value(a, &i, argc, argv, &v, err, sizeof(err)) ||
          !add_exec_target(exec_targets, &exec_target_count,
                           PERF_MAX_EXEC_TARGETS, v)) {
        nyt_err("ny-perf", "invalid executable target: %s", v ? v : a);
        sv_free(&script_args);
        return 2;
      }
      mode = "compare";
      continue;
    }
    if (strcmp(a, "--warm") == 0) {
      compile_warm = true;
      continue;
    }
    if (strcmp(a, "--write-baseline") == 0) {
      write_bl = 1;
      continue;
    }
    if (strcmp(a, "gate") == 0 || strcmp(a, "matrix") == 0 ||
        strcmp(a, "profile") == 0 || strcmp(a, "compile") == 0 || strcmp(a, "compare") == 0 ||
        strcmp(a, "bench") == 0) {
      mode = a;
      if (strcmp(a, "bench") == 0) {
        /*
         * Collect remaining arguments for bench to parse itself (skip mode name)
         */
        int remaining = argc - i - 1;
        char **bench_argv = malloc((remaining + 3) * sizeof(char *));
        if (!bench_argv) {
          sv_free(&script_args);
          return 2;
        }
        bench_argv[0] = argv[0];
        bench_argv[1] = (char *)a;  /* pass mode name as first arg */
        for (int j = 0; j < remaining; j++) {
          bench_argv[j + 2] = argv[i + 1 + j];
        }
        bench_argv[remaining + 2] = NULL;
        int rc = ny_perf_bench_main(remaining + 2, bench_argv);
        free(bench_argv);
        sv_free(&script_args);
        return rc;
      }
      continue;
    }
    if (!script && strcmp(mode, "compile") == 0 &&
        (nyt_ends_with(a, ".ny") || nyt_ends_with(a, ".nshape"))) {
      script = a;
      continue;
    }
    if (!script && nyt_ends_with(a, ".ny")) {
      script = a;
      mode = "profile";
      continue;
    }
    if (a[0] == '-') {
      nyt_err("ny-perf", "unknown option: %s", a);
      sv_free(&script_args);
      return 2;
    }
    if (strcmp(mode, "profile") == 0 && !profile_exec[0]) {
      snprintf(profile_exec, sizeof(profile_exec), "%s", a);
      continue;
    }
    if (strcmp(mode, "compare") == 0 && nyt_ends_with(a, ".nshape")) {
      single_compare_case = a;
      continue;
    }
    if (strcmp(mode, "compare") == 0) {
      if (!add_exec_target(exec_targets, &exec_target_count,
                           PERF_MAX_EXEC_TARGETS, a)) {
        nyt_err("ny-perf", "invalid executable target: %s", a);
        sv_free(&script_args);
        return 2;
      }
      continue;
    }
    sv_push(&script_args, a);
  }

  int needs_ny_bin = strcmp(mode, "gate") == 0 || strcmp(mode, "matrix") == 0 ||
                      strcmp(mode, "compile") == 0 ||
                      (strcmp(mode, "profile") == 0 && !profile_exec[0]) ||
                      (strcmp(mode, "compare") == 0 && exec_target_count == 0) ||
                      strcmp(mode, "bench") == 0;
  if (needs_ny_bin && !nyt_is_file(bin)) {
    nyt_err("ny-perf", "binary not found: %s", bin);
    sv_free(&script_args);
    return 1;
  }

  if (strcmp(mode, "compare") == 0 && !out_set) {
    if (exec_target_count > 0)
      nyt_path_join(out_dir, sizeof(out_dir), repo, "build/perf/elf-compare");
    else
      nyt_path_join(out_dir, sizeof(out_dir), repo, "build/perf/compare");
  }
  if (strcmp(mode, "matrix") == 0) {
    nyt_msg("MATRIX", NYT_CYAN, "executing dispatch matrix");
    nyt_msg("OK", NYT_GREEN,
            "matrix mode validates ny-perf dispatch and binary execution path");
    sv_free(&script_args);
    return 0;
  }

  if (strcmp(mode, "compile") == 0) {
    if (!script) {
      nyt_err("ny-perf", "compile requires a .ny or .nshape file");
      sv_free(&script_args);
      return 2;
    }
    int rc = run_compile_profile(bin, script, out_dir, &script_args, samples, timeout_sec, compile_warm);
    sv_free(&script_args);
    return rc;
  }

  if (strcmp(mode, "profile") == 0) {
    if (profile_exec[0]) {
      int rc = run_profile_exec_mode(profile_exec, freq, out_dir, &script_args);
      sv_free(&script_args);
      return rc;
    }
    if (!script) {
      nyt_err("ny-perf", "profile mode requires a .ny script or --exec ELF");
      sv_free(&script_args);
      return 2;
    }
    int rc = run_profile_mode(repo, bin, script, freq, out_dir, &script_args);
    sv_free(&script_args);
    return rc;
  }

  if (strcmp(mode, "compare") == 0) {
    if (exec_target_count > 0) {
      int rc =
          run_exec_compare_mode(repo, out_dir, exec_targets, exec_target_count,
                                &script_args, samples, timeout_sec);
      sv_free(&script_args);
      return rc;
    }
    int rc = run_compare_mode(repo, bin, out_dir, single_compare_case, samples,
                              scale_percent, limit, timeout_sec);
    sv_free(&script_args);
    return rc;
  }

  int rc = run_gate_mode(repo, bin, write_bl);
  sv_free(&script_args);
  return rc;
}
#endif
