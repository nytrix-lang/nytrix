/*
 * ny-make entry point: project scaffolding, build graph construction,
 * and CMake/Ninja invocation wrapper bundled under `ny make`.
 */
#ifndef _POSIX_C_SOURCE
#define _POSIX_C_SOURCE 200809L
#endif

#include "make.h"
#include "base/args.h"
#include "base/util.h"
#include "base/ui.h"
#include "base/repo.h"
#include "code/backend/mach/bare/generate.h"
#include "unicode.h"

#include <dirent.h>
#include <errno.h>
#include <limits.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/types.h>
#ifdef _WIN32
#include <direct.h>
#include <io.h>
#include <process.h>
#else
#include <sys/wait.h>
#include <unistd.h>
#endif

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

#define NY_MAKE_TEST_WORKER_MEMORY_GIB 0.75
#define NY_MAKE_TEST_MAX_AUTO_JOBS 48

typedef struct {
  const char *cmds[64];
  int cmd_count;
  const char *unknown[512];
  int unknown_count;
  int had_unknown_nonflag;
  int jobs;
  int verbose;
  int help;
  const char *help_target;
  int version;
  int profile;
  int is_debug;
} MakeArgs;

typedef struct {
  const char *name;
  const char *value;
  int overwrite;
} EnvPair;

static void apply_child_env(const EnvPair *envs, int env_count) {
  for (int i = 0; i < env_count; ++i) {
    if (envs[i].name && envs[i].value)
      ny_setenv(envs[i].name, envs[i].value, envs[i].overwrite);
  }
}

static int run_cmd_env(char *const argv[], const EnvPair *envs, int env_count) {
  fflush(stdout);
  fflush(stderr);
#ifdef _WIN32
  apply_child_env(envs, env_count);
  intptr_t rc = _spawnvp(_P_WAIT, argv[0], (const char *const *)argv);
  return rc < 0 ? 127 : (int)rc;
#else
  pid_t pid = fork();
  if (pid == 0) {
    apply_child_env(envs, env_count);
    execvp(argv[0], argv);
    _exit(127);
  }
  if (pid < 0)
    return 127;
  int st = 0;
  if (waitpid(pid, &st, 0) < 0)
    return 127;
  if (WIFEXITED(st))
    return WEXITSTATUS(st);
  if (WIFSIGNALED(st))
    return 128 + WTERMSIG(st);
  return 1;
#endif
}

static int run_cmd(char *const argv[]) { return run_cmd_env(argv, NULL, 0); }

static int make_lstat(const char *path, struct stat *st) {
#ifdef _WIN32
  return stat(path, st);
#else
  return lstat(path, st);
#endif
}

#ifndef _WIN32
static void make_enable_executable(const char *path) {
  struct stat st;
  if (stat(path, &st) != 0 || !S_ISREG(st.st_mode) ||
      (st.st_mode & 0111) == 0111)
    return;
  (void)chmod(path, st.st_mode | 0111);
}

static void make_enable_project_ny_scripts(const char *dir) {
  DIR *d = opendir(dir);
  if (!d)
    return;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0)
      continue;
    char path[PATH_MAX];
    if (snprintf(path, sizeof(path), "%s/%s", dir, ent->d_name) >=
        (int)sizeof(path))
      continue;
    struct stat st;
    if (lstat(path, &st) != 0)
      continue;
    if (S_ISDIR(st.st_mode)) {
      make_enable_project_ny_scripts(path);
    } else if (S_ISREG(st.st_mode) && strrchr(ent->d_name, '.') &&
               strcmp(strrchr(ent->d_name, '.'), ".ny") == 0) {
      make_enable_executable(path);
    }
  }
  closedir(d);
}

static void make_prepare_project_scripts(const char *root) {
  DIR *d = opendir(root);
  if (d) {
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
      if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0)
        continue;
      char path[PATH_MAX];
      if (snprintf(path, sizeof(path), "%s/%s", root, ent->d_name) >=
          (int)sizeof(path))
        continue;
      struct stat st;
      if (stat(path, &st) != 0 || !S_ISREG(st.st_mode))
        continue;
      FILE *f = fopen(path, "rb");
      if (!f)
        continue;
      int has_shebang = fgetc(f) == '#' && fgetc(f) == '!';
      fclose(f);
      if (has_shebang)
        make_enable_executable(path);
    }
    closedir(d);
  }
  char projects[PATH_MAX];
  if (snprintf(projects, sizeof(projects), "%s/etc/labs", root) <
      (int)sizeof(projects))
    make_enable_project_ny_scripts(projects);
}
#else
static void make_prepare_project_scripts(const char *root) { (void)root; }
#endif

static int make_install_hooks(const char *root) {
  static const char *names[] = {"pre-commit", "commit-msg", "pre-merge-commit",
                                "pre-applypatch", "pre-push"};
  char missing[512] = "";
  size_t used = 0;
  for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
    char path[PATH_MAX];
    struct stat st;
    if (snprintf(path, sizeof(path), "%s/.githooks/%s", root, names[i]) >=
            (int)sizeof(path) ||
        stat(path, &st) != 0 || !S_ISREG(st.st_mode)) {
      int n = snprintf(missing + used, sizeof(missing) - used, "%s%s",
                       used ? ", " : "", names[i]);
      if (n > 0 && (size_t)n < sizeof(missing) - used)
        used += (size_t)n;
    }
#ifndef _WIN32
    else {
      make_enable_executable(path);
    }
#endif
  }
  if (missing[0]) {
    nyt_err("make hooks", "missing %s", missing);
    return 1;
  }
  char *argv[] = {"git",       "config", "--local", "core.hooksPath",
                  ".githooks", NULL};
  int rc = run_cmd(argv);
  if (rc != 0)
    return rc;
  nyt_msg("OK", NYT_GREEN, "Git hooks installed: core.hooksPath=.githooks");
  return 0;
}

static const char *default_fuzz_shape_dir(void) {
  struct stat st;
  if (stat("build/cache/tests/shapes", &st) == 0)
    return "build/cache/tests/shapes";
  if (stat("etc/labs/tests/code/probes", &st) == 0)
    return "etc/labs/tests/code/probes";
  if (stat("etc/labs/tests", &st) == 0)
    return "etc/labs/tests";
  return "build/cache/tests/fuzz/shapes";
}

static int build_line_progress(const char *line, const char **rest) {
  if (!line || line[0] != '[')
    return 0;
  const char *slash = strchr(line, '/');
  const char *end = strchr(line, ']');
  if (!slash || !end || slash > end)
    return 0;
  if (rest) {
    *rest = end + 1;
    while (**rest == ' ')
      (*rest)++;
  }
  return 1;
}

static const char *build_line_color(const char *rest) {
  if (!rest)
    return NYT_RESET;
  if (strncmp(rest, "FAILED", 6) == 0 || strstr(rest, " error:") ||
      strstr(rest, " Error:"))
    return NYT_RED;
  if (strncmp(rest, "Linking", 7) == 0)
    return NYT_GREEN;
  if (strncmp(rest, "Building", 8) == 0)
    return NYT_CYAN;
  if (strncmp(rest, "Bundling", 8) == 0 || strncmp(rest, "Generating", 10) == 0)
    return NYT_MAGENTA;
  if (strncmp(rest, "Re-checking", 11) == 0 || strncmp(rest, "ninja:", 6) == 0)
    return NYT_YELLOW;
  return NYT_RESET;
}

static void __attribute__((unused)) print_build_output_line(const char *line) {
  if (!line) {
    return;
  }
  char buf[8192];
  snprintf(buf, sizeof(buf), "%s", line);
  size_t n = strlen(buf);
  int had_newline = 0;
  while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r')) {
    buf[--n] = '\0';
    had_newline = 1;
  }
  if (!nyt_color_enabled()) {
    fputs(buf, stdout);
    if (had_newline)
      fputc('\n', stdout);
    return;
  }

  const char *rest = buf;
  if (build_line_progress(buf, &rest)) {
    const char *slash = strchr(buf, '/');
    const char *end = strchr(buf, ']');
    fprintf(stdout, "%s[%s%.*s%s/%s%.*s%s]%s ", nyt_clr(NYT_GRAY),
            nyt_clr(NYT_CYAN), (int)(slash - buf - 1), buf + 1,
            nyt_clr(NYT_GRAY), nyt_clr(NYT_BOLD), (int)(end - slash - 1),
            slash + 1, nyt_clr(NYT_GRAY), nyt_clr(NYT_RESET));
  }
  fprintf(stdout, "%s%s%s", nyt_clr(build_line_color(rest)), rest,
          nyt_clr(NYT_RESET));
  if (had_newline)
    fputc('\n', stdout);
}

static int run_cmd_build_output(char *const argv[]) {
  fflush(stdout);
  fflush(stderr);
#ifdef _WIN32
  return run_cmd(argv);
#else
  int pipefd[2];
  if (pipe(pipefd) != 0)
    return run_cmd(argv);

  pid_t pid = fork();
  if (pid == 0) {
    close(pipefd[0]);
    dup2(pipefd[1], STDOUT_FILENO);
    dup2(pipefd[1], STDERR_FILENO);
    close(pipefd[1]);
    execvp(argv[0], argv);
    _exit(127);
  }
  close(pipefd[1]);
  if (pid < 0) {
    close(pipefd[0]);
    return 127;
  }

  FILE *stream = fdopen(pipefd[0], "r");
  if (stream) {
    char line[8192];
    while (fgets(line, sizeof(line), stream))
      print_build_output_line(line);
    fclose(stream);
  } else {
    close(pipefd[0]);
  }

  int st = 0;
  if (waitpid(pid, &st, 0) < 0)
    return 127;
  if (WIFEXITED(st))
    return WEXITSTATUS(st);
  if (WIFSIGNALED(st))
    return 128 + WTERMSIG(st);
  return 1;
#endif
}

static void build_root_dir(char *out, size_t out_sz, const char *root) {
  const char *configured = getenv("BUILD_DIR");
  if (configured && *configured) {
    if (configured[0] == '/' || (configured[0] && configured[1] == ':')) {
      snprintf(out, out_sz, "%s", configured);
    } else {
      nyt_path_join(out, out_sz, root, configured);
    }
    return;
  }
  nyt_path_join(out, out_sz, root, "build");
}

static void build_kind_dir(char *out, size_t out_sz, const char *root,
                           const char *kind) {
  char build_root[PATH_MAX];
  build_root_dir(build_root, sizeof(build_root), root);
  nyt_path_join(out, out_sz, build_root, kind);
}

static int path_has_entry(const char *path, const char *entry, char separator) {
  if (!path || !entry || !*entry)
    return 0;
  size_t entry_len = strlen(entry);
  for (const char *p = path; *p;) {
    const char *end = strchr(p, separator);
    size_t len = end ? (size_t)(end - p) : strlen(p);
    if (len == entry_len && memcmp(p, entry, len) == 0)
      return 1;
    if (!end)
      break;
    p = end + 1;
  }
  return 0;
}

static void prepend_env_path(const char *name, const char *entry,
                             char separator) {
  const char *current = getenv(name);
  if (path_has_entry(current, entry, separator))
    return;
  char value[PATH_MAX * 2];
  int n = snprintf(value, sizeof(value), "%s%c%s", entry, separator,
                   current ? current : "");
  if (n >= 0 && (size_t)n < sizeof(value))
    ny_setenv(name, value, 1);
}

#ifndef _WIN32
static int directory_has_shared_library(const char *path) {
  DIR *dir = opendir(path);
  if (!dir)
    return 0;
  int found = 0;
  struct dirent *ent;
  while ((ent = readdir(dir)) != NULL) {
    const char *dot = strrchr(ent->d_name, '.');
    if (dot && strcmp(dot, ".so") == 0) {
      found = 1;
      break;
    }
    if (dot && strncmp(dot, ".so.", 4) == 0) {
      found = 1;
      break;
    }
  }
  closedir(dir);
  return found;
}
#endif

static int rm_rf(const char *path) {
  struct stat st;
  if (!path || make_lstat(path, &st) != 0)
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
      if (rm_rf(child) != 0) {
        closedir(d);
        return -1;
      }
    }
    closedir(d);
    return rmdir(path);
  }
  return unlink(path);
}

static double linux_mem_total_gib(void) {
  FILE *f = fopen("/proc/meminfo", "r");
  if (!f)
    return 0.0;
  char line[256];
  while (fgets(line, sizeof(line), f)) {
    if (strncmp(line, "MemTotal:", 9) == 0) {
      long kib = 0;
      if (sscanf(line + 9, "%ld", &kib) == 1) {
        fclose(f);
        return (double)kib / (1024.0 * 1024.0);
      }
    }
  }
  fclose(f);
  return 0.0;
}

static double linux_mem_available_gib(void) {
  FILE *f = fopen("/proc/meminfo", "r");
  if (!f)
    return 0.0;
  char line[256];
  double gib = 0.0;
  while (fgets(line, sizeof(line), f)) {
    unsigned long long kib = 0;
    if (sscanf(line, "MemAvailable: %llu kB", &kib) == 1) {
      gib = (double)kib / (1024.0 * 1024.0);
      break;
    }
  }
  fclose(f);
  return gib;
}

static int resolve_jobs(int requested, int *out_jobs, char *note,
                        size_t note_sz) {
  if (requested > 0) {
    *out_jobs = requested;
    snprintf(note, note_sz, "user-specified");
    return 1;
  }
  long logical = ny_cpu_count();
  if (logical <= 0)
    logical = 1;
  double mem_gib = linux_mem_total_gib();
  int jobs = (int)(logical * 0.75);
  if (jobs < 1)
    jobs = 1;
  int mem_cap = mem_gib > 0.0 ? (int)(mem_gib / 1.5) : 999;
  if (mem_cap < 1)
    mem_cap = 1;
  if (jobs > mem_cap && mem_cap < 999) {
    jobs = mem_cap;
    snprintf(note, note_sz,
             "auto jobs=%d capped by RAM (%.1f GiB); override with -j or "
             "NYTRIX_BUILD_JOBS",
             jobs, mem_gib);
  } else {
    snprintf(note, note_sz,
             "auto jobs=%d using 75%% of %ld cores (RAM=%.1f GiB); override "
             "with -j or NYTRIX_BUILD_JOBS",
             jobs, logical, mem_gib);
  }
  const char *env_jobs = getenv("NYTRIX_BUILD_JOBS");
  if (env_jobs && *env_jobs) {
    int v = 0;
    if (ny_parse_int(env_jobs, &v) && v > 0) {
      jobs = v;
      snprintf(note, note_sz, "jobs=%d from NYTRIX_BUILD_JOBS", jobs);
    }
  }
  *out_jobs = jobs;
  return 1;
}

static int is_known_command(const char *s) {
  static const char *cmds[] = {
      "all",     "bin",      "fmt",     "std",          "std_bc",  "test",
      "repl",    "fuzz",     "bench",   "docs",         "install", "uninstall",
      "clean",   "debug",    "tidy",    "perf",         "gprof",   "asan",
      "ubsan",   "optcheck", "analyze", "check",        "ny",      "run",
      "release", "audit",    "c2ny",    "py2ny",        "wasm",    "env",
      "targets", "doctor",   "deps",    "profile",      "cross",   "cross-run",
      "prepare", "hooks",    "nyc",     "bare-payload", "unicode",
  };
  for (size_t i = 0; i < sizeof(cmds) / sizeof(cmds[0]); i++) {
    if (strcmp(s, cmds[i]) == 0)
      return 1;
  }
  return 0;
}

static int command_uses_tool_help(const char *s) {
  static const char *cmds[] = {"fmt",      "analyze", "check", "tidy", "audit",
                               "test",     "bench",   "fuzz",  "asan", "ubsan",
                               "coverage", "perf",    "gprof", "docs", "wasm",
                               "ny",       "repl",    "run",   "c2ny", "py2ny"};
  for (size_t i = 0; i < sizeof(cmds) / sizeof(cmds[0]); i++) {
    if (strcmp(s, cmds[i]) == 0)
      return 1;
  }
  return 0;
}

static int parse_args(int argc, char **argv, MakeArgs *o) {
  memset(o, 0, sizeof(*o));
  o->jobs = 0;
  char err[256];
  for (int i = 1; i < argc; i++) {
    const char *a = argv[i];
    if ((size_t)o->cmd_count >= sizeof(o->cmds) / sizeof(o->cmds[0]) ||
        (size_t)o->unknown_count >= sizeof(o->unknown) / sizeof(o->unknown[0])) {
      nyt_err("ny-make", "too many command line arguments");
      return 0;
    }
    int color_mode = -2;
    int color_idx = i;
    int color_rc = ny_arg_consume_color(&color_idx, argc, argv, &color_mode,
                                        err, sizeof(err));
    if (color_rc < 0) {
      nyt_err("ny-make", "%s", err);
      return 0;
    }
    if (color_rc > 0) {
      ny_arg_apply_color_mode(color_mode);
      i = color_idx;
      continue;
    }
    if (strcmp(a, "help") == 0) {
      o->help = 1;
      if (i + 1 < argc && argv[i + 1][0] != '-')
        o->help_target = argv[++i];
      continue;
    }
    if (ny_arg_match(a, "--help", "-h")) {
      if (o->cmd_count > 0 &&
          command_uses_tool_help(o->cmds[o->cmd_count - 1])) {
        o->unknown[o->unknown_count++] = a;
      } else {
        o->help = 1;
        if (o->cmd_count > 0)
          o->help_target = o->cmds[o->cmd_count - 1];
        else if (o->unknown_count > 0 &&
                 o->unknown[o->unknown_count - 1][0] != '-')
          o->help_target = o->unknown[o->unknown_count - 1];
      }
      continue;
    }
    if (strcmp(a, "--version") == 0) {
      o->version = 1;
      continue;
    }
    if (strcmp(a, "--debug") == 0) {
      o->is_debug = 1;
      continue;
    }
    if (strcmp(a, "--profile") == 0) {
      o->profile = 1;
      continue;
    }
    if (ny_arg_match_with_value(a, "--jobs") || ny_arg_match(a, NULL, "-j")) {
      if (!ny_arg_take_int(a, &i, argc, argv, 0, 4096, &o->jobs, "jobs", err,
                           sizeof(err))) {
        nyt_err("ny-make", "%s", err);
        return 0;
      }
      continue;
    }
    if (strcmp(a, "--verbose") == 0 || strcmp(a, "-v") == 0) {
      o->verbose++;
      continue;
    }
    if (a[0] == '-' && a[1] == 'v' && a[2] == 'v') {
      int stacked = 1;
      for (int j = 2; a[j]; j++) {
        if (a[j] != 'v') {
          stacked = 0;
          break;
        }
      }
      if (stacked) {
        o->verbose += (int)strlen(a) - 1;
        continue;
      }
    }
    if (strcmp(a, "ny") == 0 || strcmp(a, "fuzz") == 0) {
      if ((size_t)(argc - i - 1) >
          sizeof(o->unknown) / sizeof(o->unknown[0]) - (size_t)o->unknown_count) {
        nyt_err("ny-make", "too many command line arguments");
        return 0;
      }
      o->cmds[o->cmd_count++] = a;
      for (int k = i + 1; k < argc; k++)
        o->unknown[o->unknown_count++] = argv[k];
      break;
    }
    if (is_known_command(a)) {
      if (strcmp(a, "debug") == 0) {
        o->is_debug = 1;
      } else if (strcmp(a, "release") == 0) {
        o->is_debug = 0;
      } else if (strcmp(a, "run") == 0) {
        o->cmds[o->cmd_count++] = "ny";
      } else {
        o->cmds[o->cmd_count++] = a;
      }
      continue;
    }
    o->unknown[o->unknown_count++] = a;
    if (a[0] != '-')
      o->had_unknown_nonflag = 1;
  }

  if (o->cmd_count == 0) {
    if (o->unknown_count > 0 && !o->had_unknown_nonflag)
      o->cmds[o->cmd_count++] = "ny";
    else if (o->unknown_count == 0)
      o->cmds[o->cmd_count++] = "all";
  }
  return 1;
}

static int ensure_cmake_configure(const char *root, const char *kind) {
  char bdir[PATH_MAX];
  build_kind_dir(bdir, sizeof(bdir), root, kind);
  if (!ny_mkdir_p_mode(bdir, 0777)) {
    nyt_err("ny-make", "failed to create build dir: %s", bdir);
    return 1;
  }
  char cache[PATH_MAX];
  nyt_path_join(cache, sizeof(cache), bdir, "CMakeCache.txt");
  if (nyt_is_file(cache))
    return 0;

  nyt_msg("CONFIG", NYT_CYAN, "cmake configure (%s)", kind);
  char cfg[16];
  snprintf(cfg, sizeof(cfg), "%s",
           strcmp(kind, "debug") == 0 ? "Debug" : "Release");
  char *argv[] = {"cmake", "-S",    (char *)root,         "-B", bdir,
                  "-G",    "Ninja", "-DCMAKE_BUILD_TYPE", cfg,  NULL};
  int rc = run_cmd_build_output(argv);
  if (rc != 0)
    return rc;
  nyt_msg("OK", NYT_GREEN, "cmake (%s) complete", kind);
  return 0;
}

static int cmake_build(const char *root, const char *kind, const char **targets,
                       int target_count, int jobs, int verbose) {
  char bdir[PATH_MAX];
  build_kind_dir(bdir, sizeof(bdir), root, kind);
  if (ensure_cmake_configure(root, kind) != 0)
    return 1;
  printf("%s%sBUILD%s build %s:", nyt_clr(NYT_CYAN), nyt_clr(NYT_BOLD),
         nyt_clr(NYT_RESET), kind);
  for (int i = 0; i < target_count; i++)
    printf(" %s", targets[i]);
  printf("\n");
  char jobs_s[32];
  snprintf(jobs_s, sizeof(jobs_s), "%d", jobs > 0 ? jobs : 1);
  char *argv[128];
  int k = 0;
  argv[k++] = "cmake";
  argv[k++] = "--build";
  argv[k++] = bdir;
  argv[k++] = "--target";
  for (int i = 0; i < target_count; i++)
    argv[k++] = (char *)targets[i];
  argv[k++] = "-j";
  argv[k++] = jobs_s;
  if (verbose > 0)
    argv[k++] = "--verbose";
  argv[k] = NULL;
  int rc = run_cmd_build_output(argv);
  if (rc == 0) {
    nyt_msg("OK", NYT_GREEN, "build %s complete", kind);
  }
  return rc;
}

#ifndef _WIN32
static int cmake_cache_value(const char *bdir, const char *key, char *out,
                             size_t out_sz) {
  if (!bdir || !key || !out || out_sz == 0)
    return 0;
  out[0] = '\0';
  char cache[PATH_MAX];
  nyt_path_join(cache, sizeof(cache), bdir, "CMakeCache.txt");
  FILE *f = fopen(cache, "r");
  if (!f)
    return 0;
  char line[PATH_MAX * 2];
  size_t key_len = strlen(key);
  int ok = 0;
  while (fgets(line, sizeof(line), f)) {
    if (strncmp(line, key, key_len) != 0 || line[key_len] != ':')
      continue;
    char *eq = strchr(line, '=');
    if (!eq)
      continue;
    eq++;
    eq[strcspn(eq, "\r\n")] = '\0';
    snprintf(out, out_sz, "%s", eq);
    ok = 1;
    break;
  }
  fclose(f);
  return ok;
}

static int path_tree_writable(const char *path) {
  if (!path || !*path)
    return 0;
  char cur[PATH_MAX];
  snprintf(cur, sizeof(cur), "%s", path);
  for (;;) {
    struct stat st;
    if (stat(cur, &st) == 0)
      return access(cur, W_OK | X_OK) == 0;
    char *slash = strrchr(cur, '/');
    if (!slash)
      return 0;
    if (slash == cur)
      slash[1] = '\0';
    else
      *slash = '\0';
    if (strcmp(cur, "/") == 0)
      return access(cur, W_OK | X_OK) == 0;
  }
}

static int install_prefix_writable(const char *prefix) {
  const char *p = (prefix && *prefix) ? prefix : "/usr/local";
  const char *leaves[] = {"bin", "lib", "share"};
  for (size_t i = 0; i < sizeof(leaves) / sizeof(leaves[0]); i++) {
    char dest[PATH_MAX];
    nyt_path_join(dest, sizeof(dest), p, leaves[i]);
    if (!path_tree_writable(dest))
      return 0;
  }
  return 1;
}

static int sudo_noninteractive_ok(void) {
  char *argv[] = {"sudo", "-n", "true", NULL};
  return run_cmd(argv) == 0;
}
#endif

static int resolve_tool_bin(const char *root, const char *kind,
                            const char *name, char *out, size_t out_sz) {
  if (out && out_sz)
    out[0] = '\0';
  char bdir[PATH_MAX], release_dir[PATH_MAX];
  char p1[PATH_MAX], p2[PATH_MAX];
  build_kind_dir(bdir, sizeof(bdir), root, kind);
  build_kind_dir(release_dir, sizeof(release_dir), root, "release");
  nyt_path_join(p1, sizeof(p1), bdir, name);
  nyt_path_join(p2, sizeof(p2), release_dir, name);
  if (ny_access(p1, X_OK) == 0) {
    snprintf(out, out_sz, "%s", p1);
    return 1;
  }
  if (ny_access(p2, X_OK) == 0) {
    snprintf(out, out_sz, "%s", p2);
    return 1;
  }
  return 0;
}

static const char *unified_tool_name(const char *name) {
  if (!name)
    return "";
  if (strcmp(name, "ny-fmt") == 0)
    return "fmt";
  if (strcmp(name, "ny-perf") == 0)
    return "perf";
  if (strcmp(name, "ny-test") == 0)
    return "test";
  if (strcmp(name, "ny-doc") == 0)
    return "doc";
  if (strcmp(name, "ny-make") == 0)
    return "make";
  return name;
}

static void tool_launch_path(const char *root, const char *bin, char *out,
                             size_t out_sz) {
  if (!root || !*root || !bin || !*bin) {
    snprintf(out, out_sz, "%s", bin ? bin : "");
    return;
  }
  size_t root_len = strlen(root);
  if (strncmp(bin, root, root_len) == 0 &&
      (bin[root_len] == '/' || bin[root_len] == '\0')) {
    snprintf(out, out_sz, ".%s", bin + root_len);
    return;
  }
  snprintf(out, out_sz, "%s", bin);
}

static int prepare_ny_tool_argv(const char *root, const char *kind,
                                const char *name, const char *fixed_arg,
                                const char **unknown, int unknown_count,
                                char *launch, size_t launch_sz,
                                char *argv[640]) {
  char bin[PATH_MAX];
  int unified = 0;
  if (!resolve_tool_bin(root, kind, name, bin, sizeof(bin))) {
    if (strcmp(name, "ny") != 0 &&
        resolve_tool_bin(root, kind, "ny", bin, sizeof(bin)))
      unified = 1;
  }
  if (!bin[0]) {
    nyt_err("ny-make", "tool not found: %s", name);
    return 0;
  }
  tool_launch_path(root, bin, launch, launch_sz);
  int k = 0;
  argv[k++] = launch;
  if (unified)
    argv[k++] = (char *)unified_tool_name(name);
  if (fixed_arg && *fixed_arg)
    argv[k++] = (char *)fixed_arg;
  for (int i = 0; i < unknown_count; i++)
    argv[k++] = (char *)unknown[i];
  argv[k] = NULL;
  return 1;
}

/*
 * Build the argv[] and apply envs for launching a ny tool, then fork+exec it.
 * Used when ny-make needs to wait for the result (build pipeline, tests, etc).
 */
static int run_ny_tool(const char *root, const char *kind, const char *name,
                       const char *fixed_arg, const char **unknown,
                       int unknown_count) {
  char launch[PATH_MAX];
  char *argv[640];
  if (!prepare_ny_tool_argv(root, kind, name, fixed_arg, unknown, unknown_count,
                            launch, sizeof(launch), argv))
    return 1;
  EnvPair envs[6];
  int envc = 0;
  if (strcmp(name, "ny") == 0) {
    int interactive = (fixed_arg && strcmp(fixed_arg, "-i") == 0) ||
                      (unknown_count > 0 && strcmp(unknown[0], "-i") == 0);
    if (!interactive && nyt_env_truthy("NYTRIX_MAKE_USE_PREBUILT_STD")) {
      char bdir[PATH_MAX], std_path[PATH_MAX];
      build_kind_dir(bdir, sizeof(bdir), root, kind);
      nyt_path_join(std_path, sizeof(std_path), bdir, "core.ny");
      if (ny_access(std_path, R_OK) == 0) {
        envs[envc++] = (EnvPair){"NYTRIX_CORE_PATH", std_path, 0};
        envs[envc++] = (EnvPair){"NYTRIX_BUILD_STD_PATH", std_path, 0};
        envs[envc++] = (EnvPair){"NYTRIX_STD_PREBUILT", std_path, 0};
      }
    }
    envs[envc++] = (EnvPair){"NYTRIX_STD_CACHE", "1", 0};
    envs[envc++] = (EnvPair){"NYTRIX_STD_BC_CACHE_AUTO", "1", 0};
    envs[envc++] = (EnvPair){"NYTRIX_JIT_CACHE", "1", 0};
  }
  return run_cmd_env(argv, envs, envc);
}

/*
 * Exec-replace: for terminal pass-through commands where ny-make has nothing
 * left to do — replace the current process with the tool directly.
 * On Windows, falls back to fork+exec (_spawnvp) since execvp replaces the
 * console host, which is fine there too.
 */
static int run_ny_tool_exec(const char *root, const char *kind,
                            const char *name, const char *fixed_arg,
                            const char **unknown, int unknown_count) {
  char launch[PATH_MAX];
  char *argv[640];
  if (!prepare_ny_tool_argv(root, kind, name, fixed_arg, unknown, unknown_count,
                            launch, sizeof(launch), argv))
    return 1;
  fflush(stdout);
  fflush(stderr);
#ifdef _WIN32
  intptr_t rc = _spawnvp(_P_WAIT, argv[0], (const char *const *)argv);
  return rc < 0 ? 127 : (int)rc;
#else
  execvp(argv[0], argv);
  /*
   * execvp only returns on error
   */
  nyt_err("ny-make", "exec failed: %s: %s", argv[0], strerror(errno));
  return 127;
#endif
}

static int shared_core_bc_cache_is_current(const char *root, const char *kind,
                                           const char *bitcode,
                                           const char *core_source) {
  struct stat bitcode_st;
  if (!bitcode || stat(bitcode, &bitcode_st) != 0 || bitcode_st.st_size <= 0)
    return 0;
  char checker[PATH_MAX], signature[PATH_MAX], inputs[PATH_MAX];
  if (!resolve_tool_bin(root, kind, "ny-core-bc-check", checker,
                        sizeof(checker)))
    return 0;
  snprintf(signature, sizeof(signature), "%s.signature", bitcode);
  snprintf(inputs, sizeof(inputs), "%s.inputs", bitcode);
  char *argv[] = {checker,   (char *)bitcode, (char *)core_source,
                  signature, inputs,          NULL};
  return run_cmd(argv) == 0;
}

static int run_test_tool(const char *root, const char *kind, int jobs,
                         const char **unknown, int unknown_count) {
  char ny_bin[PATH_MAX];
  if (!resolve_tool_bin(root, kind, "ny", ny_bin, sizeof(ny_bin))) {
    nyt_err("ny-make", "ny binary not found");
    return 1;
  }

  char trace_root[PATH_MAX];
  char trace_dir[PATH_MAX];
  nyt_path_join(trace_root, sizeof(trace_root), nyt_default_cache_root_dir(),
                "test-trace");
#ifdef _WIN32
  snprintf(trace_dir, sizeof(trace_dir), "%s/run-%d", trace_root,
           (int)_getpid());
#else
  snprintf(trace_dir, sizeof(trace_dir), "%s/run-%ld", trace_root,
           (long)getpid());
#endif
  (void)rm_rf(trace_dir);
  (void)ny_mkdir_p(trace_dir);
  char profile_json[PATH_MAX];
  nyt_path_join(profile_json, sizeof(profile_json), trace_dir, "profile.json");
  ny_setenv("NYTRIX_TEST_TRACE_DIR", trace_dir, 1);
  ny_setenv("NYTRIX_TEST_PROFILE_JSON", profile_json, 1);
  ny_setenv("NYTRIX_TEST_INCLUDE_BENCHMARK", "1", 1);
  /*
   * Keep benchmark fixtures on their declared executor by default.  The
   * extra native-only pass recompiles the stdlib for every benchmark; opt in
   * with NYTRIX_TEST_BENCHMARK_NATIVE=1 when measuring native performance.
   */
  if (!getenv("NYTRIX_TEST_BENCHMARK_NATIVE"))
    ny_setenv("NYTRIX_TEST_BENCHMARK_NATIVE", "0", 1);
  /*
   * Keep normal fixtures on their declared executor.  An implicit
   * native-only run for every fixture multiplied compilation cost across
   * large flags_matrix probes; developers can request that extra sweep with
   * NYTRIX_TEST_RUNTIME_NATIVE=1 / NYTRIX_TEST_STD_NATIVE=1.
   */
  if (!getenv("NYTRIX_TEST_RUNTIME_NATIVE"))
    ny_setenv("NYTRIX_TEST_RUNTIME_NATIVE", "0", 1);
  if (!getenv("NYTRIX_TEST_STD_NATIVE"))
    ny_setenv("NYTRIX_TEST_STD_NATIVE", "0", 1);
  ny_setenv("NYTRIX_TEST_BENCHMARK_REPL", "1", 1);
  ny_setenv("NYTRIX_TEST_RUNTIME_REPL", "1", 1);
  ny_setenv("NYTRIX_TEST_STD_REPL", "1", 1);
  int cold = nyt_env_truthy("NYTRIX_TEST_COLD");
  const char *exec_cache_env = getenv("NYTRIX_TEST_EXEC_CACHE");
  int exec_cache =
      !cold && (!exec_cache_env || nyt_env_truthy("NYTRIX_TEST_EXEC_CACHE"));
  ny_setenv("NYTRIX_TEST_CACHE", cold ? "0" : "1", 1);
  ny_setenv("NYTRIX_TEST_NO_NATIVE_CACHE", (cold || !exec_cache) ? "1" : "0",
            1);
  ny_setenv("NYTRIX_AOT_CACHE", (!cold && exec_cache) ? "1" : "0", 1);
  ny_setenv("NYTRIX_JIT_CACHE", (!cold && exec_cache) ? "1" : "0", 1);
  if (cold)
    ny_setenv("NYTRIX_STD_CACHE", "0", 1);
  else if (!getenv("NYTRIX_STD_CACHE"))
    ny_setenv("NYTRIX_STD_CACHE", "1", 1);

  nyt_msg(
      "TEST", NYT_MAGENTA,
      "make test: fixture-flag matrix with runtime/repl/error/bench "
      "suites; result_cache %s, "
      "exec_cache %s, std_cache %s (set NYTRIX_TEST_EXEC_CACHE=0 to disable "
      "binary caches)",
      cold ? "off" : "on", (!cold && exec_cache) ? "on" : "off",
      (getenv("NYTRIX_STD_CACHE") &&
       strcmp(getenv("NYTRIX_STD_CACHE"), "0") == 0)
          ? "off"
          : "on");
  if (jobs > 0) {
    nyt_msg("RUN", NYT_CYAN, "tests: bin=ny jobs=%d timeout=auto", jobs);
  } else {
    nyt_msg("RUN", NYT_CYAN, "tests: bin=ny jobs=auto timeout=auto");
  }

  char jobs_s[32];
  snprintf(jobs_s, sizeof(jobs_s), "%d", jobs);
  char ny_test_bin[PATH_MAX];
  int unified_test = 0;
  if (!resolve_tool_bin(root, kind, "ny-test", ny_test_bin,
                        sizeof(ny_test_bin))) {
    snprintf(ny_test_bin, sizeof(ny_test_bin), "%s", ny_bin);
    unified_test = 1;
  }
  char *argv[900];
  int k = 0;
  argv[k++] = ny_test_bin;
  if (unified_test)
    argv[k++] = "test";
  argv[k++] = "--bin";
  argv[k++] = ny_bin;
  argv[k++] = "--jobs";
  argv[k++] = jobs_s;
  bool explicit_std_bc = false;
  bool no_std = false;
  for (int i = 0; i < unknown_count; i++) {
    if (strcmp(unknown[i], "--no-stdlib") == 0)
      no_std = true;
    if (strcmp(unknown[i], "--core-bc") == 0 ||
        strncmp(unknown[i], "--core-bc=", 10) == 0 ||
        strcmp(unknown[i], "--std-bc") == 0 ||
        strncmp(unknown[i], "--std-bc=", 9) == 0)
      explicit_std_bc = true;
  }
  const char *shared_std_env = getenv("NYTRIX_TEST_USE_STD_BC");
  bool allow_shared_std =
      shared_std_env && nyt_env_truthy("NYTRIX_TEST_USE_STD_BC");
  char std_bc[PATH_MAX];
  if (!no_std && allow_shared_std && !explicit_std_bc) {
    char bdir[PATH_MAX], std_ny[PATH_MAX];
    build_kind_dir(bdir, sizeof(bdir), root, kind);
    nyt_path_join(std_bc, sizeof(std_bc), bdir, "core.bc");
    nyt_path_join(std_ny, sizeof(std_ny), bdir, "core.ny");
    if (shared_core_bc_cache_is_current(root, kind, std_bc, std_ny)) {
      argv[k++] = "--core-bc";
      argv[k++] = std_bc;
    }
  }
  for (int i = 0; i < unknown_count; i++)
    argv[k++] = (char *)unknown[i];
  argv[k] = NULL;
  return run_cmd(argv);
}

static int resolve_test_jobs(int cli_jobs) {
  const char *env_jobs = getenv("NYTRIX_TEST_JOBS");
  if (env_jobs && *env_jobs) {
    int v = 0;
    if (ny_parse_int(env_jobs, &v) && v >= 0)
      return v;
  }
  if (cli_jobs > 0)
    return cli_jobs;
  long logical = ny_cpu_count();
  if (logical <= 0)
    logical = 1;
  /*
   * Scale automatic test workers across available cores while reserving host
   * headroom for interactive responsiveness and memory safety.
   */
  int jobs = (int)(logical * 0.6);
  if (jobs < 1)
    jobs = 1;
  double mem_gib = linux_mem_available_gib();
  if (mem_gib > 0.0) {
    int mem_cap = (int)((mem_gib - 10.0) / NY_MAKE_TEST_WORKER_MEMORY_GIB);
    if (mem_cap < 1)
      mem_cap = 1;
    if (jobs > mem_cap)
      jobs = mem_cap;
  }
  if (jobs > NY_MAKE_TEST_MAX_AUTO_JOBS)
    jobs = NY_MAKE_TEST_MAX_AUTO_JOBS;
  return jobs;
}

static int run_self_subcommand(const char *root, const char *kind,
                               const char *cmd, int jobs, const char **unknown,
                               int unknown_count) {
  char self_bin[PATH_MAX];
  int unified_make = 0;
  if (!resolve_tool_bin(root, kind, "ny-make", self_bin, sizeof(self_bin))) {
    if (!resolve_tool_bin(root, kind, "ny", self_bin, sizeof(self_bin))) {
      nyt_err("ny-make", "ny binary not found");
      return 1;
    }
    unified_make = 1;
  }
  char jobs_s[32];
  snprintf(jobs_s, sizeof(jobs_s), "%d", jobs);
  char *argv[900];
  int k = 0;
  argv[k++] = self_bin;
  if (unified_make)
    argv[k++] = "make";
  argv[k++] = (char *)cmd;
  if (jobs > 0) {
    argv[k++] = "-j";
    argv[k++] = jobs_s;
  }
  for (int i = 0; i < unknown_count; i++)
    argv[k++] = (char *)unknown[i];
  argv[k] = NULL;
  return run_cmd(argv);
}

static void append_env_flag(const char *name, const char *extra) {
  const char *cur = getenv(name);
  char merged[2048];
  if (cur && *cur)
    snprintf(merged, sizeof(merged), "%s %s", cur, extra);
  else
    snprintf(merged, sizeof(merged), "%s", extra);
  ny_setenv(name, merged, 1);
}

static int run_uninstall_manifest(const char *root, const char *kind) {
  char manifest[PATH_MAX];
  char bdir[PATH_MAX];
  build_kind_dir(bdir, sizeof(bdir), root, kind);
  nyt_path_join(manifest, sizeof(manifest), bdir, "install_manifest.txt");
  FILE *f = fopen(manifest, "r");
  if (!f) {
    nyt_err("ny-make", "install manifest not found: %s", manifest);
    return 1;
  }
  int removed = 0;
  int failed = 0;
  char line[PATH_MAX * 2];
  while (fgets(line, sizeof(line), f)) {
    size_t n = strlen(line);
    while (n > 0 && (line[n - 1] == '\n' || line[n - 1] == '\r'))
      line[--n] = '\0';
    if (n == 0)
      continue;
    if (rm_rf(line) == 0)
      removed++;
    else
      failed++;
  }
  fclose(f);
  nyt_msg(failed ? "WARN" : "OK", failed ? NYT_YELLOW : NYT_GREEN,
          "uninstalled (%d removed, %d failed)", removed, failed);
  return failed ? 1 : 0;
}

static int cmd_needs_build(const char *cmd) {
  static const char *no_build[] = {
      "clean",  "uninstall", "deps",  "env",          "targets",
      "doctor", "prepare",   "hooks", "bare-payload", "unicode",
  };
  for (size_t i = 0; i < sizeof(no_build) / sizeof(no_build[0]); i++) {
    if (strcmp(cmd, no_build[i]) == 0)
      return 0;
  }
  return 1;
}

static int run_sanitizer_tests(const char *root, const char *kind,
                               const char *name, const char *cflags,
                               const char *ldflags, int jobs,
                               const char **unknown, int unknown_count) {
  append_env_flag("NYTRIX_HOST_CFLAGS", cflags);
  append_env_flag("NYTRIX_HOST_LDFLAGS", ldflags);
  ny_setenv("NYTRIX_SKIP_OPTIONAL_GATES", "1", 1);
  ny_setenv("NYTRIX_TEST_CACHE", "0", 1);
  char bdir[PATH_MAX];
  char build_name[64];
  snprintf(build_name, sizeof(build_name), "build/%s", name);
  nyt_path_join(bdir, sizeof(bdir), root, build_name);
  ny_setenv("BUILD_DIR", bdir, 1);
  return run_self_subcommand(root, kind, "test", jobs, unknown, unknown_count);
}

static const char *fmt_flag_for_cmd(const char *cmd) {
  if (strcmp(cmd, "analyze") == 0)
    return "--analyze";
  if (strcmp(cmd, "check") == 0)
    return "--check";
  if (strcmp(cmd, "tidy") == 0)
    return "--tidy";
  return NULL;
}

static void build_targets_for_cmd(const char *cmd, const char **unknown,
                                  int unknown_count, const char ***targets,
                                  int *target_count) {
  static const char *all[] = {"ny",      "std",    "ny-fmt",  "ny-perf",
                              "ny-test", "ny-doc", "ny-make", "ny-lsp"};
  static const char *test[] = {"ny", "ny-full", "ny-test"};
  static const char *test_shared_std[] = {"ny", "ny-full", "ny-test", "std",
                                          "std_bc"};
  static const char *bench[] = {"ny", "ny-full", "nyc", "ny-test"};
  static const char *bench_shared_std[] = {"ny",  "ny-full", "nyc",
                                           "ny-test", "std", "std_bc"};
  static const char *user_fuzz[] = {"ny-full", "ny-test"};
  static const char *fmt[] = {"ny-fmt"};
  static const char *docs[] = {"ny", "std", "ny-doc"};
  static const char *wasm[] = {"ny", "std"};
  static const char *std[] = {"std"};
  static const char *std_bc[] = {"std_bc"};
  static const char *perf[] = {"ny", "ny-perf"};
  static const char *ny[] = {"ny"};
  static const char *nyc[] = {"nyc"};
  static const char *profgprof[] = {"ny", "ny-perf", "ny-test"};
#ifdef _WIN32
  static const char *install[] = {"ny",      "ny-lsp",  "std",    "ny-fmt",
                                  "ny-perf", "ny-test", "ny-doc", "ny-make"};
#else
  static const char *install[] = {"ny",     "ny-lsp",  "std",
                                  "ny-fmt", "ny-perf", "ny-test",
                                  "ny-doc", "ny-make", "nytrixrt"};
#endif

  if (strcmp(cmd, "all") == 0 || strcmp(cmd, "bin") == 0) {
    *targets = all;
    *target_count = (int)(sizeof(all) / sizeof(all[0]));
  } else if (strcmp(cmd, "nyc") == 0) {
    *targets = nyc;
    *target_count = (int)(sizeof(nyc) / sizeof(nyc[0]));
  } else if (strcmp(cmd, "test") == 0 || strcmp(cmd, "optcheck") == 0 ||
             strcmp(cmd, "asan") == 0 || strcmp(cmd, "ubsan") == 0) {
    const char *shared_std_env = getenv("NYTRIX_TEST_USE_STD_BC");
    bool use_shared_std =
        strcmp(cmd, "test") == 0 && shared_std_env &&
        nyt_env_truthy("NYTRIX_TEST_USE_STD_BC");
    for (int i = 0; use_shared_std && i < unknown_count; i++) {
      if (strcmp(unknown[i], "--no-stdlib") == 0 ||
          strcmp(unknown[i], "--core-bc") == 0 ||
          strncmp(unknown[i], "--core-bc=", 10) == 0 ||
          strcmp(unknown[i], "--std-bc") == 0 ||
          strncmp(unknown[i], "--std-bc=", 9) == 0)
        use_shared_std = false;
    }
    *targets = use_shared_std ? test_shared_std : test;
    *target_count =
        use_shared_std
            ? (int)(sizeof(test_shared_std) / sizeof(test_shared_std[0]))
            : (int)(sizeof(test) / sizeof(test[0]));
  } else if (strcmp(cmd, "bench") == 0) {
    const char *shared_std_env = getenv("NYTRIX_TEST_USE_STD_BC");
    bool use_shared_std =
        shared_std_env && nyt_env_truthy("NYTRIX_TEST_USE_STD_BC");
    for (int i = 0; use_shared_std && i < unknown_count; i++) {
      if (strcmp(unknown[i], "--no-stdlib") == 0 ||
          strcmp(unknown[i], "--core-bc") == 0 ||
          strncmp(unknown[i], "--core-bc=", 10) == 0 ||
          strcmp(unknown[i], "--std-bc") == 0 ||
          strncmp(unknown[i], "--std-bc=", 9) == 0)
        use_shared_std = false;
    }
    *targets = use_shared_std ? bench_shared_std : bench;
    *target_count =
        use_shared_std
            ? (int)(sizeof(bench_shared_std) / sizeof(bench_shared_std[0]))
            : (int)(sizeof(bench) / sizeof(bench[0]));
  } else if (strcmp(cmd, "fuzz") == 0) {
    *targets = user_fuzz;
    *target_count = (int)(sizeof(user_fuzz) / sizeof(user_fuzz[0]));
  } else if (strcmp(cmd, "fmt") == 0 || strcmp(cmd, "analyze") == 0 ||
             strcmp(cmd, "check") == 0 || strcmp(cmd, "tidy") == 0 ||
             strcmp(cmd, "audit") == 0 || strcmp(cmd, "c2ny") == 0 ||
             strcmp(cmd, "py2ny") == 0) {
    *targets = fmt;
    *target_count = (int)(sizeof(fmt) / sizeof(fmt[0]));
  } else if (strcmp(cmd, "docs") == 0) {
    *targets = docs;
    *target_count = (int)(sizeof(docs) / sizeof(docs[0]));
  } else if (strcmp(cmd, "wasm") == 0) {
    *targets = wasm;
    *target_count = (int)(sizeof(wasm) / sizeof(wasm[0]));
  } else if (strcmp(cmd, "std") == 0) {
    *targets = std;
    *target_count = (int)(sizeof(std) / sizeof(std[0]));
  } else if (strcmp(cmd, "std_bc") == 0) {
    *targets = std_bc;
    *target_count = (int)(sizeof(std_bc) / sizeof(std_bc[0]));
  } else if (strcmp(cmd, "install") == 0) {
    *targets = install;
    *target_count = (int)(sizeof(install) / sizeof(install[0]));
  } else if (strcmp(cmd, "perf") == 0) {
    *targets = perf;
    *target_count = (int)(sizeof(perf) / sizeof(perf[0]));
  } else if (strcmp(cmd, "profile") == 0 || strcmp(cmd, "gprof") == 0) {
    /*
     * profile gprof-mode needs ny-perf and ny-test (which owns fuzz commands);
     * time-mode only needs ny.
     */
    *targets = profgprof;
    *target_count = (int)(sizeof(profgprof) / sizeof(profgprof[0]));
  } else {
    /*
     * audit/c2ny/py2ny use ny-fmt; cross/cross-run/wasm/env/targets/doctor use
     * ny
     */
    *targets = ny;
    *target_count = (int)(sizeof(ny) / sizeof(ny[0]));
  }
}

static void ny_make_load_config_file(const char *path) {
  FILE *f = fopen(path, "r");
  if (!f)
    return;
  char line[1024];
  while (fgets(line, sizeof(line), f)) {
    char *s = line;
    while (*s == ' ' || *s == '\t')
      s++;
    if (*s == '\0' || *s == '#' || *s == ';')
      continue;
    if (strncmp(s, "export ", 7) == 0)
      s += 7;
    char *eq = strchr(s, '=');
    if (!eq)
      continue;
    *eq = '\0';
    char *key = s;
    char *val = eq + 1;
    size_t klen = strlen(key);
    while (klen > 0 && (key[klen - 1] == ' ' || key[klen - 1] == '\t' ||
                        key[klen - 1] == '\n' || key[klen - 1] == '\r'))
      key[--klen] = '\0';
    size_t vlen = strlen(val);
    while (vlen > 0 && (val[vlen - 1] == ' ' || val[vlen - 1] == '\t' ||
                        val[vlen - 1] == '\n' || val[vlen - 1] == '\r'))
      val[--vlen] = '\0';
    if (vlen >= 2 && ((val[0] == '"' && val[vlen - 1] == '"') ||
                      (val[0] == '\'' && val[vlen - 1] == '\''))) {
      val[vlen - 1] = '\0';
      val++;
    }
    if (key[0] != '\0')
      ny_setenv(key, val, 0);
  }
  fclose(f);
}

static void ny_make_load_default_configs(const char *root) {
  char buf[PATH_MAX];
  snprintf(buf, sizeof(buf), "%s/.nytrix/config", root);
  ny_make_load_config_file(buf);
  snprintf(buf, sizeof(buf), "%s/nytrix.config", root);
  ny_make_load_config_file(buf);
  const char *home = getenv("HOME");
  if (home) {
    snprintf(buf, sizeof(buf), "%s/.config/nytrix/config", home);
    ny_make_load_config_file(buf);
  }
}

#ifndef _WIN32
static int make_find_executable(const char *name, char *out, size_t out_sz) {
  const char *path = getenv("PATH");
  if (!path)
    return 0;
  for (const char *entry = path;;) {
    const char *end = strchr(entry, ':');
    size_t dir_len = end ? (size_t)(end - entry) : strlen(entry);
    char candidate[PATH_MAX];
    if (dir_len + strlen(name) + 2 < sizeof(candidate)) {
      if (dir_len == 0)
        snprintf(candidate, sizeof(candidate), "./%s", name);
      else
        snprintf(candidate, sizeof(candidate), "%.*s/%s", (int)dir_len, entry,
                 name);
      if (access(candidate, X_OK) == 0) {
        snprintf(out, out_sz, "%s", candidate);
        return 1;
      }
    }
    if (!end)
      break;
    entry = end + 1;
  }
  return 0;
}
#endif

static void ny_make_init_env_defaults(const char *root) {
  if (!getenv("NYTRIX_ROOT"))
    ny_setenv("NYTRIX_ROOT", root, 0);
  char rt_path[PATH_MAX];
  snprintf(rt_path, sizeof(rt_path), "%s/src/code/backend/runtime/init.c",
           root);
  struct stat st;
  if (stat(rt_path, &st) == 0)
    ny_setenv("NYTRIX_RT_SRC", rt_path, 0);

  char build_root[PATH_MAX], vendor_bin[PATH_MAX], llvm_config[PATH_MAX];
  char vendor_include[PATH_MAX], vendor_lib[PATH_MAX];
  build_root_dir(build_root, sizeof(build_root), root);
  nyt_path_join(vendor_bin, sizeof(vendor_bin), build_root, "vendor/bin");
  nyt_path_join(llvm_config, sizeof(llvm_config), vendor_bin, "llvm-config");
  nyt_path_join(vendor_include, sizeof(vendor_include), build_root,
                "vendor/include");
  nyt_path_join(vendor_lib, sizeof(vendor_lib), build_root, "vendor/lib/host");
  if (stat(llvm_config, &st) == 0) {
#ifdef _WIN32
    prepend_env_path("PATH", vendor_bin, ';');
#else
    prepend_env_path("PATH", vendor_bin, ':');
#endif
    ny_setenv("LLVM_CONFIG", llvm_config, 0);
    if (stat(vendor_include, &st) == 0)
      ny_setenv("NYTRIX_LLVM_INCLUDE", vendor_include, 0);
  }
#ifndef _WIN32
  if (directory_has_shared_library(vendor_lib)) {
    prepend_env_path("LD_LIBRARY_PATH", vendor_lib, ':');
  }
#endif
#ifndef _WIN32
  if (!getenv("CC")) {
    static const char *candidates[] = {"clang-20", "clang-19", "clang-18",
                                       "clang",    "cc",       "gcc"};
    char compiler[PATH_MAX];
    for (size_t i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
      if (make_find_executable(candidates[i], compiler, sizeof(compiler))) {
        ny_setenv("CC", compiler, 0);
        break;
      }
    }
  }
#endif
}

int ny_make_main(int argc, char **argv) {
  MakeArgs a;
  if (!parse_args(argc, argv, &a))
    return 2;
  if (a.help)
    return ny_make_print_help(a.help_target);
  if (a.cmd_count == 0 && a.had_unknown_nonflag) {
    nyt_err("ny-make", "unknown command or target");
    for (int i = 0; i < a.unknown_count; i++)
      fprintf(stderr, "  %s\n", a.unknown[i]);
    nyt_warn("ny-make", "run `ny make --help` for supported commands");
    return 2;
  }
  if (a.version) {
    puts("Nytrix Build Tool");
    return 0;
  }
  if (a.cmd_count == 0) {
    return ny_make_print_help(NULL);
  }

  char root[PATH_MAX];
  if (!nyt_ensure_repo_root_cmake(root, sizeof(root))) {
    nyt_err("ny-make", "could not locate repository root");
    return 1;
  }
  if (chdir(root) != 0) {
    nyt_err("ny-make", "could not chdir to %s", root);
    return 1;
  }

  make_prepare_project_scripts(root);
  ny_make_load_default_configs(root);
  ny_make_init_env_defaults(root);
  if (a.cmd_count == 1 && strcmp(a.cmds[0], "prepare") == 0)
    return 0;

  int jobs = 0;
  char jobs_note[256];
  resolve_jobs(a.jobs, &jobs, jobs_note, sizeof(jobs_note));
  if (jobs_note[0])
    nyt_msg("HOST", NYT_MAGENTA, "%s", jobs_note);

  const char *kind = a.is_debug ? "debug" : "release";

  for (int i = 0; i < a.cmd_count; i++) {
    const char *cmd = a.cmds[i];

    if (strcmp(cmd, "clean") == 0) {
      char bdir[PATH_MAX];
      build_root_dir(bdir, sizeof(bdir), root);
      (void)rm_rf(bdir);
      nyt_msg("CLEAN", NYT_MAGENTA, "removed %s", bdir);
      continue;
    }

    if (strcmp(cmd, "prepare") == 0)
      continue;
    if (strcmp(cmd, "bare-payload") == 0) {
      int rc = ny_bare_generate_main(root, a.unknown_count, (char **)a.unknown);
      if (rc != 0)
        return rc;
      continue;
    }
    if (strcmp(cmd, "unicode") == 0) {
      int rc = ny_unicode_generate_main(root, a.unknown_count, (char **)a.unknown);
      if (rc != 0)
        return rc;
      continue;
    }
    if (strcmp(cmd, "hooks") == 0) {
      int rc = make_install_hooks(root);
      if (rc != 0)
        return rc;
      continue;
    }

    if (cmd_needs_build(cmd)) {
      const char **targets = NULL;
      int target_count = 0;
      build_targets_for_cmd(cmd, a.unknown, a.unknown_count, &targets,
                            &target_count);
      int rc = cmake_build(root, kind, targets, target_count, jobs, a.verbose);
      if (rc != 0)
        return rc;
    }

    if (strcmp(cmd, "all") == 0 || strcmp(cmd, "bin") == 0 ||
        strcmp(cmd, "nyc") == 0) {
      continue;
    } else if (strcmp(cmd, "test") == 0) {
      int test_jobs = resolve_test_jobs(a.jobs);
      int rc = run_test_tool(root, kind, test_jobs, a.unknown, a.unknown_count);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "fmt") == 0 || strcmp(cmd, "analyze") == 0 ||
               strcmp(cmd, "check") == 0 || strcmp(cmd, "tidy") == 0) {
      int rc = run_ny_tool(root, kind, "ny-fmt", fmt_flag_for_cmd(cmd),
                           a.unknown, a.unknown_count);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "perf") == 0) {
      int rc =
          run_ny_tool(root, kind, "ny-perf", NULL, a.unknown, a.unknown_count);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "docs") == 0) {
      char std_path[PATH_MAX];
      char bdir[PATH_MAX];
      build_kind_dir(bdir, sizeof(bdir), root, kind);
      nyt_path_join(std_path, sizeof(std_path), bdir, "core.ny");
      char build_root[PATH_MAX];
      char out_dir[PATH_MAX];
      build_root_dir(build_root, sizeof(build_root), root);
      nyt_path_join(out_dir, sizeof(out_dir), build_root, "docs");
      const char *docs_args[640];
      int docs_argc = 0;
      docs_args[docs_argc++] = std_path;
      docs_args[docs_argc++] = "-o";
      docs_args[docs_argc++] = out_dir;
      for (int i = 0; i < a.unknown_count && docs_argc < 639; i++)
        docs_args[docs_argc++] = a.unknown[i];
      docs_args[docs_argc] = NULL;
      int rc = run_ny_tool(root, kind, "ny-doc", NULL, docs_args, docs_argc);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "install") == 0) {
      char bdir[PATH_MAX];
      build_kind_dir(bdir, sizeof(bdir), root, kind);
#ifndef _WIN32
      char prefix[PATH_MAX] = "/usr/local";
      (void)cmake_cache_value(bdir, "CMAKE_INSTALL_PREFIX", prefix,
                              sizeof(prefix));
      if (geteuid() != 0 && !install_prefix_writable(prefix)) {
        if (isatty(STDIN_FILENO)) {
          nyt_msg("INSTALL", NYT_YELLOW,
                  "install prefix %s needs root; running sudo cmake --install",
                  prefix);
          char *sudo_argv[] = {"sudo", "cmake", "--install", bdir, NULL};
          return run_cmd_build_output(sudo_argv);
        }
        if (sudo_noninteractive_ok()) {
          nyt_msg(
              "INSTALL", NYT_YELLOW,
              "install prefix %s needs root; running sudo -n cmake --install",
              prefix);
          char *sudo_argv[] = {"sudo", "-n", "cmake", "--install", bdir, NULL};
          return run_cmd_build_output(sudo_argv);
        }
        nyt_err("ny-make",
                "install prefix %s is not writable; run: sudo ny make install",
                prefix);
        return 1;
      }
#endif
      char *argv2[] = {"cmake", "--install", bdir, NULL};
      int rc = run_cmd_build_output(argv2);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "uninstall") == 0) {
      int rc = run_uninstall_manifest(root, kind);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "repl") == 0) {
      int rc = run_ny_tool(root, kind, "ny", "-i", a.unknown, a.unknown_count);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "std") == 0 || strcmp(cmd, "std_bc") == 0) {
      continue;
    } else if (strcmp(cmd, "ny") == 0) {
      int rc =
          a.unknown_count == 0
              ? run_ny_tool(root, kind, "ny", "-i", NULL, 0)
              : run_ny_tool(root, kind, "ny", NULL, a.unknown, a.unknown_count);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "gprof") == 0) {
      int rc = run_ny_tool(root, kind, "ny-perf", "profile", a.unknown,
                           a.unknown_count);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "asan") == 0) {
      int rc = run_sanitizer_tests(
          root, kind, "asan", "-fsanitize=address -fno-omit-frame-pointer -g3",
          "-fsanitize=address", jobs, a.unknown, a.unknown_count);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "ubsan") == 0) {
      int rc = run_sanitizer_tests(
          root, kind, "ubsan",
          "-fsanitize=undefined -fno-omit-frame-pointer -g3 "
          "-fno-sanitize-recover=undefined",
          "-fsanitize=undefined", jobs, a.unknown, a.unknown_count);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "fuzz") == 0) {
      const char *default_args[] = {"fuzz", "validate-shapes",
                                    default_fuzz_shape_dir(), NULL};
      int rc = a.unknown_count == 0
                   ? run_ny_tool(root, kind, "ny-test", NULL, default_args, 3)
                   : run_ny_tool(root, kind, "ny-test", "fuzz", a.unknown,
                                 a.unknown_count);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "bench") == 0) {
      const char *bench_args[515]; /* forwarded args, core option/value, NULL */
      int bench_argc = 0;
      bool explicit_core_bc = false;
      bool no_std = false;
      for (int j = 0; j < a.unknown_count; j++) {
        if (strcmp(a.unknown[j], "--no-stdlib") == 0)
          no_std = true;
        if (strcmp(a.unknown[j], "--core-bc") == 0 ||
            strncmp(a.unknown[j], "--core-bc=", 10) == 0 ||
            strcmp(a.unknown[j], "--std-bc") == 0 ||
            strncmp(a.unknown[j], "--std-bc=", 9) == 0)
          explicit_core_bc = true;
      }
      const char *shared_std_env = getenv("NYTRIX_TEST_USE_STD_BC");
      bool allow_shared_std =
          shared_std_env && nyt_env_truthy("NYTRIX_TEST_USE_STD_BC");
      char core_bc[PATH_MAX];
      if (!no_std && allow_shared_std && !explicit_core_bc) {
        char bdir[PATH_MAX], core_ny[PATH_MAX];
        build_kind_dir(bdir, sizeof(bdir), root, kind);
        nyt_path_join(core_bc, sizeof(core_bc), bdir, "core.bc");
        nyt_path_join(core_ny, sizeof(core_ny), bdir, "core.ny");
        if (shared_core_bc_cache_is_current(root, kind, core_bc, core_ny)) {
          bench_args[bench_argc++] = "--core-bc";
          bench_args[bench_argc++] = core_bc;
        }
      }
      for (int j = 0; j < a.unknown_count; j++)
        bench_args[bench_argc++] = a.unknown[j];
      bench_args[bench_argc] = NULL;
      int rc =
          run_ny_tool(root, kind, "ny-test", "--bench", bench_args, bench_argc);
      if (rc != 0)
        return rc;
    } else if (strcmp(cmd, "optcheck") == 0) {
      char opt_dir[PATH_MAX];
      nyt_path_join(opt_dir, sizeof(opt_dir), root,
                    "etc/labs/tests/code/intermediate/opt");
      if (ny_access(opt_dir, R_OK) != 0) {
        nyt_err("ny-make", "optcheck: missing fixture directory %s", opt_dir);
        return 2;
      }
      int had_std_cache = getenv("NYTRIX_STD_CACHE") != NULL;
      int had_std_bc = getenv("NYTRIX_STD_BC_CACHE_AUTO") != NULL;
      if (!had_std_cache)
        ny_setenv("NYTRIX_STD_CACHE", "0", 1);
      if (!had_std_bc)
        ny_setenv("NYTRIX_STD_BC_CACHE_AUTO", "0", 1);
      const char *opt_args[] = {"--with-stdlib", "--color=never", opt_dir};
      int rc = run_ny_tool(root, kind, "ny-test", NULL, opt_args, 3);
      if (!had_std_cache)
        ny_unsetenv("NYTRIX_STD_CACHE");
      if (!had_std_bc)
        ny_unsetenv("NYTRIX_STD_BC_CACHE_AUTO");
      if (rc != 0)
        return rc;
      nyt_msg("OK", NYT_GREEN,
              "optcheck: ny-test completed native oracle directory");

    } else if (strcmp(cmd, "audit") == 0) {
      const char *audit_args[514];
      int audit_argc = 0;
      audit_args[audit_argc++] = "--audit";
      for (int j = 0; j < a.unknown_count && audit_argc < 513; j++)
        audit_args[audit_argc++] = a.unknown[j];
      audit_args[audit_argc] = NULL;
      return run_ny_tool_exec(root, kind, "ny-fmt", NULL, audit_args,
                              audit_argc);

    } else if (strcmp(cmd, "c2ny") == 0) {
      if (a.unknown_count == 0) {
        nyt_err("c2ny", "usage: ny make c2ny <file.c> [-o <out.ny>]");
        return 1;
      }
      const char *c2ny_args[514];
      int c2ny_argc = 0;
      c2ny_args[c2ny_argc++] = "--c2ny";
      for (int j = 0; j < a.unknown_count && c2ny_argc < 513; j++)
        c2ny_args[c2ny_argc++] = a.unknown[j];
      c2ny_args[c2ny_argc] = NULL;
      return run_ny_tool_exec(root, kind, "ny-fmt", NULL, c2ny_args, c2ny_argc);

    } else if (strcmp(cmd, "py2ny") == 0) {
      if (a.unknown_count == 0) {
        nyt_err("py2ny", "usage: ny make py2ny <file.py> [-o <out.ny>]");
        return 1;
      }
      const char *py2ny_args[514];
      int py2ny_argc = 0;
      py2ny_args[py2ny_argc++] = "--py2ny";
      for (int j = 0; j < a.unknown_count && py2ny_argc < 513; j++)
        py2ny_args[py2ny_argc++] = a.unknown[j];
      py2ny_args[py2ny_argc] = NULL;
      return run_ny_tool_exec(root, kind, "ny-fmt", NULL, py2ny_args,
                              py2ny_argc);

    } else if (strcmp(cmd, "wasm") == 0) {
      const char *wasm_args[514];
      int wasm_argc = 0;
      wasm_args[wasm_argc++] = "--wasm";
      for (int j = 0; j < a.unknown_count && wasm_argc < 513; j++)
        wasm_args[wasm_argc++] = a.unknown[j];
      wasm_args[wasm_argc] = NULL;
      return run_ny_tool_exec(root, kind, "ny", NULL, wasm_args, wasm_argc);

    } else if (strcmp(cmd, "env") == 0) {
      return run_ny_tool_exec(root, kind, "ny", "--env", NULL, 0);

    } else if (strcmp(cmd, "targets") == 0) {
      return run_ny_tool_exec(root, kind, "ny", "--targets", NULL, 0);

    } else if (strcmp(cmd, "doctor") == 0) {
      return run_ny_tool_exec(root, kind, "ny", "--doctor", a.unknown,
                              a.unknown_count);

    } else if (strcmp(cmd, "deps") == 0) {
      /*
       * Dependency checks run before ny-make is invoked; nothing to do here.
       */
      continue;

    } else if (strcmp(cmd, "cross") == 0 || strcmp(cmd, "cross-run") == 0) {
      if (a.unknown_count == 0) {
        nyt_err("ny-make",
                "usage: ny make %s <triple-or-preset> [file.ny] [-- flags]",
                cmd);
        return 1;
      }
      char cross_flag[512];
      snprintf(cross_flag, sizeof(cross_flag), "--cross=%s", a.unknown[0]);
      const char *cross_args[514];
      int cross_argc = 0;
      cross_args[cross_argc++] = cross_flag;
      if (strcmp(cmd, "cross-run") == 0)
        cross_args[cross_argc++] = "--cross-run";
      for (int j = 1; j < a.unknown_count && cross_argc < 513; j++)
        cross_args[cross_argc++] = a.unknown[j];
      cross_args[cross_argc] = NULL;
      return run_ny_tool_exec(root, kind, "ny", NULL, cross_args, cross_argc);

    } else if (strcmp(cmd, "profile") == 0) {
      if (a.unknown_count == 0) {
        printf("Usage: ny make profile <mode> [args]\n");
        printf("Modes: time/bench -> ny --profile-time; gprof -> ny-perf "
               "profile\n");
        continue;
      }
      const char *mode = a.unknown[0];
      const char **rest = (const char **)a.unknown + 1;
      int rest_count = a.unknown_count - 1;
      if (strcmp(mode, "time") == 0 || strcmp(mode, "bench") == 0) {
        const char *pt_args[514];
        int pt_argc = 0;
        pt_args[pt_argc++] = "--profile-time";
        for (int j = 0; j < rest_count && pt_argc < 513; j++)
          pt_args[pt_argc++] = rest[j];
        pt_args[pt_argc] = NULL;
        return run_ny_tool_exec(root, kind, "ny", NULL, pt_args, pt_argc);
      } else if (strcmp(mode, "gprof") == 0 || strcmp(mode, "fuzz") == 0) {
        return run_ny_tool_exec(root, kind, "ny-perf", "profile", rest,
                                rest_count);
      } else {
        nyt_err("ny-make", "profile: unknown mode '%s' (try: time, gprof)",
                mode);
        return 1;
      }

    } else {
      nyt_err("ny-make", "unsupported command: %s", cmd);
      return 2;
    }
  }

  return 0;
}
